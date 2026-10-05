/* LibreSSL backing for libomemo-c's crypto provider.
 *
 * libomemo-c ships the curve25519 and the ratchet but leaves the primitives to
 * the caller: randomness, HMAC-SHA256, SHA-512 and AES. Supplying them here
 * means one crypto implementation for the whole library rather than two. The
 * API used is the libcrypto surface LibreSSL and OpenSSL 1.1+ share -- EVP for
 * digests and ciphers, HMAC_CTX for the MAC -- so either builds it; the tree
 * builds it over LibreSSL (ROBOTS.md 10.41).
 *
 * Every callback returns SG_SUCCESS (0) or a negative SG_ERR_*; libomemo-c
 * treats any non-zero as fatal and unwinds, so returning a partial buffer on
 * failure is not an option.
 */

#include <stdlib.h>
#include <string.h>

#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>

#include "signal_protocol.h"

#include "crypto.h"

static int ao_random(uint8_t *data, size_t len, void *user_data) {
    (void)user_data;
    /* RAND_bytes returns 1 only on success. Anything else means the RNG could
     * not be seeded, and proceeding would generate predictable keys. */
    return RAND_bytes(data, (int)len) == 1 ? SG_SUCCESS : SG_ERR_UNKNOWN;
}

/* ---- HMAC-SHA256 --------------------------------------------------------- */

static int ao_hmac_init(void **ctx, const uint8_t *key, size_t key_len, void *ud) {
    (void)ud;
    /* NULL until it is a context: libomemo-c's hkdf_extract and hkdf_expand
     * call the cleanup on their own uninitialised pointer when this fails,
     * and the cleanup skips a NULL one. */
    *ctx = NULL;
    /* HMAC_CTX, not OpenSSL 3's EVP_MAC: LibreSSL has no provider layer, and
     * this is the HMAC API it and every OpenSSL since 1.1 share. */
    HMAC_CTX *c = HMAC_CTX_new();
    if (!c) return SG_ERR_NOMEM;
    if (HMAC_Init_ex(c, key, (int)key_len, EVP_sha256(), NULL) != 1) {
        HMAC_CTX_free(c);
        return SG_ERR_UNKNOWN;
    }
    *ctx = c;
    return SG_SUCCESS;
}

static int ao_hmac_update(void *ctx, const uint8_t *data, size_t len, void *ud) {
    (void)ud;
    return HMAC_Update(ctx, data, len) == 1 ? SG_SUCCESS : SG_ERR_UNKNOWN;
}

static int ao_hmac_final(void *ctx, signal_buffer **output, void *ud) {
    (void)ud;
    unsigned char md[EVP_MAX_MD_SIZE];
    unsigned int len = 0;
    if (HMAC_Final(ctx, md, &len) != 1) return SG_ERR_UNKNOWN;
    signal_buffer *b = signal_buffer_create(md, len);
    if (!b) return SG_ERR_NOMEM;
    *output = b;
    return SG_SUCCESS;
}

static void ao_hmac_cleanup(void *ctx, void *ud) {
    (void)ud;
    if (ctx) HMAC_CTX_free(ctx);
}

/* ---- SHA-512 ------------------------------------------------------------- */

static int ao_sha512_init(void **ctx, void *ud) {
    (void)ud;
    *ctx = NULL;   /* as for HMAC: what a failed init leaves for the cleanup */
    EVP_MD_CTX *c = EVP_MD_CTX_new();
    if (!c) return SG_ERR_NOMEM;
    if (EVP_DigestInit_ex(c, EVP_sha512(), NULL) != 1) {
        EVP_MD_CTX_free(c);
        return SG_ERR_UNKNOWN;
    }
    *ctx = c;
    return SG_SUCCESS;
}

static int ao_sha512_update(void *ctx, const uint8_t *data, size_t len, void *ud) {
    (void)ud;
    return EVP_DigestUpdate(ctx, data, len) == 1 ? SG_SUCCESS : SG_ERR_UNKNOWN;
}

static int ao_sha512_final(void *ctx, signal_buffer **output, void *ud) {
    (void)ud;
    unsigned char md[EVP_MAX_MD_SIZE];
    unsigned int len = 0;
    if (EVP_DigestFinal_ex(ctx, md, &len) != 1) return SG_ERR_UNKNOWN;
    signal_buffer *b = signal_buffer_create(md, len);
    if (!b) return SG_ERR_NOMEM;
    /* libomemo-c reuses the context after final, so it must be reinitialised
     * rather than left in a finalised state. The digest is handed over only
     * once that has worked: a caller frees what it was given on failure, and
     * a buffer already freed here would be freed twice. */
    if (EVP_DigestInit_ex(ctx, EVP_sha512(), NULL) != 1) {
        signal_buffer_free(b);
        return SG_ERR_UNKNOWN;
    }
    *output = b;
    return SG_SUCCESS;
}

static void ao_sha512_cleanup(void *ctx, void *ud) {
    (void)ud;
    if (ctx) EVP_MD_CTX_free(ctx);
}

/* ---- AES ----------------------------------------------------------------- */

static const EVP_CIPHER *ao_cipher(int cipher, size_t key_len) {
    if (cipher == SG_CIPHER_AES_CTR_NOPADDING) {
        switch (key_len) {
        case 16: return EVP_aes_128_ctr();
        case 24: return EVP_aes_192_ctr();
        case 32: return EVP_aes_256_ctr();
        default: return NULL;
        }
    }
    if (cipher == SG_CIPHER_AES_CBC_PKCS5) {
        switch (key_len) {
        case 16: return EVP_aes_128_cbc();
        case 24: return EVP_aes_192_cbc();
        case 32: return EVP_aes_256_cbc();
        default: return NULL;
        }
    }
    return NULL;
}

static int ao_crypt(signal_buffer **output, int cipher, int enc,
                    const uint8_t *key, size_t key_len,
                    const uint8_t *iv, size_t iv_len,
                    const uint8_t *in, size_t in_len) {
    const EVP_CIPHER *evp = ao_cipher(cipher, key_len);
    if (!evp) return SG_ERR_INVAL;
    if (iv_len != (size_t)EVP_CIPHER_iv_length(evp)) return SG_ERR_INVAL;

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return SG_ERR_NOMEM;

    int rc = SG_ERR_UNKNOWN;
    uint8_t *buf = NULL;
    /* CBC may add up to one block of padding on encrypt. */
    size_t cap = in_len + (size_t)EVP_CIPHER_block_size(evp);

    if (EVP_CipherInit_ex(ctx, evp, NULL, key, iv, enc) != 1) goto done;
    if (cipher == SG_CIPHER_AES_CBC_PKCS5) {
        if (EVP_CIPHER_CTX_set_padding(ctx, 1) != 1) goto done;
    } else {
        if (EVP_CIPHER_CTX_set_padding(ctx, 0) != 1) goto done;
    }

    buf = malloc(cap ? cap : 1);
    if (!buf) { rc = SG_ERR_NOMEM; goto done; }

    int n1 = 0, n2 = 0;
    if (EVP_CipherUpdate(ctx, buf, &n1, in, (int)in_len) != 1) goto done;
    /* On decrypt this is where a bad PKCS#5 pad surfaces. It is reported as a
     * plain failure: distinguishing pad errors from others is a padding oracle. */
    if (EVP_CipherFinal_ex(ctx, buf + n1, &n2) != 1) goto done;

    signal_buffer *out = signal_buffer_create(buf, (size_t)(n1 + n2));
    if (!out) { rc = SG_ERR_NOMEM; goto done; }
    *output = out;
    rc = SG_SUCCESS;

done:
    free(buf);
    EVP_CIPHER_CTX_free(ctx);
    return rc;
}

static int ao_encrypt(signal_buffer **output, int cipher,
                      const uint8_t *key, size_t key_len,
                      const uint8_t *iv, size_t iv_len,
                      const uint8_t *pt, size_t pt_len, void *ud) {
    (void)ud;
    return ao_crypt(output, cipher, 1, key, key_len, iv, iv_len, pt, pt_len);
}

static int ao_decrypt(signal_buffer **output, int cipher,
                      const uint8_t *key, size_t key_len,
                      const uint8_t *iv, size_t iv_len,
                      const uint8_t *ct, size_t ct_len, void *ud) {
    (void)ud;
    return ao_crypt(output, cipher, 0, key, key_len, iv, iv_len, ct, ct_len);
}

/* ---- provider ------------------------------------------------------------ */

signal_crypto_provider ao_crypto_provider(void) {
    signal_crypto_provider p;
    memset(&p, 0, sizeof p);
    p.random_func = ao_random;
    p.hmac_sha256_init_func = ao_hmac_init;
    p.hmac_sha256_update_func = ao_hmac_update;
    p.hmac_sha256_final_func = ao_hmac_final;
    p.hmac_sha256_cleanup_func = ao_hmac_cleanup;
    p.sha512_digest_init_func = ao_sha512_init;
    p.sha512_digest_update_func = ao_sha512_update;
    p.sha512_digest_final_func = ao_sha512_final;
    p.sha512_digest_cleanup_func = ao_sha512_cleanup;
    p.encrypt_func = ao_encrypt;
    p.decrypt_func = ao_decrypt;
    p.user_data = NULL;
    return p;
}

/* ---- Ed25519 to Curve25519 ------------------------------------------------
 *
 * The two curves are birationally equivalent, so an Ed25519 public key names
 * exactly one Montgomery point: u = (1 + y) / (1 - y). Both encodings are
 * little-endian, and Ed25519 keeps the x-coordinate's sign in the top bit of
 * the last byte -- which has to be cleared before y is read, or every key with
 * a negative x converts to nonsense.
 *
 * This is why one device shows one fingerprint whichever generation it was
 * learned from: OMEMO 2 publishes the Ed25519 form, legacy publishes the
 * Montgomery form, and fingerprints are defined on the latter in both.
 */
ao_status ao_ed25519_to_curve25519(const uint8_t ed[32], uint8_t out[32]) {
    if (!ed || !out) return AO_E_ARG;

    ao_status status = AO_E_CRYPTO;
    BN_CTX *ctx = BN_CTX_new();
    BIGNUM *p = BN_new(), *y = BN_new(), *num = BN_new(), *den = BN_new(), *u = BN_new();
    if (!ctx || !p || !y || !num || !den || !u) { status = AO_E_NOMEM; goto done; }

    /* p = 2^255 - 19 */
    if (!BN_lshift(p, BN_value_one(), 255)) goto done;
    if (!BN_sub_word(p, 19)) goto done;

    uint8_t be[32];
    for (size_t i = 0; i < 32; i++) be[i] = ed[31 - i];
    be[0] &= 0x7f;   /* the sign bit is not part of y */
    if (!BN_bin2bn(be, 32, y)) goto done;

    /* A y at or above the field order is not a point; reject rather than
     * reducing it, because the only way to produce one is corruption. */
    if (BN_cmp(y, p) >= 0) { status = AO_E_RANGE; goto done; }

    if (!BN_mod_add(num, y, BN_value_one(), p, ctx)) goto done;
    if (!BN_mod_sub(den, p, y, p, ctx)) goto done;          /* -y mod p */
    if (!BN_mod_add(den, den, BN_value_one(), p, ctx)) goto done;  /* 1 - y */
    /* y == 1 is the identity element, which has no Montgomery image. */
    if (BN_is_zero(den)) { status = AO_E_RANGE; goto done; }
    if (!BN_mod_inverse(den, den, p, ctx)) goto done;
    if (!BN_mod_mul(u, num, den, p, ctx)) goto done;

    if (BN_bn2binpad(u, be, 32) != 32) goto done;
    for (size_t i = 0; i < 32; i++) out[i] = be[31 - i];
    status = AO_OK;

done:
    BN_free(u); BN_free(den); BN_free(num); BN_free(y); BN_free(p);
    BN_CTX_free(ctx);
    return status;
}
