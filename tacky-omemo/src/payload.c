/* Payload cipher.
 *
 * OMEMO encrypts the body once under a random key and then wraps that key per
 * recipient device. Both profiles do that, but with different ciphers and
 * different ideas about where the IV lives -- see tacky_omemo.h.
 *
 * The :2 construction is spelled out in XEP-0384 §4.4: HKDF-SHA-256 with a
 * zero salt and the info string "OMEMO Payload" expands a 32-byte key into
 * 80 bytes -- AES-256 key, HMAC key, IV -- then AES-256-CBC with PKCS#7 and an
 * HMAC-SHA-256 over the ciphertext truncated to 16 bytes. Getting any constant
 * here wrong produces messages no other client can open, silently.
 */

#include <limits.h>
#include <stdlib.h>
#include <string.h>

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/kdf.h>
#include <openssl/rand.h>

#include "tacky_omemo.h"
#include "internal.h"

#define GCM_IV_LEN  12
#define GCM_TAG_LEN 16
#define LEGACY_KEY_LEN 16   /* AES-128 */

#define V2_KEY_LEN  32
#define V2_TAG_LEN  16
#define V2_IV_LEN   16
#define V2_HKDF_LEN (V2_KEY_LEN + 32 + V2_IV_LEN)   /* enc key | mac key | iv */
static const char V2_HKDF_INFO[] = "OMEMO Payload";

size_t ao_payload_key_len(ao_profile p) {
    /* Both profiles hand the recipient key||tag: that is what is actually
     * unwrapped, and sizing it at the bare key is the classic way to produce a
     * message nobody can open. */
    return p == AO_PROFILE_V2 ? V2_KEY_LEN + V2_TAG_LEN : LEGACY_KEY_LEN + GCM_TAG_LEN;
}

size_t ao_payload_iv_len(ao_profile p) {
    return p == AO_PROFILE_V2 ? 0 : GCM_IV_LEN;
}

/* ---- legacy: AES-GCM ------------------------------------------------------ */

static const EVP_CIPHER *gcm_for(size_t key_len) {
    switch (key_len) {
    case 16: return EVP_aes_128_gcm();
    case 32: return EVP_aes_256_gcm();
    default: return NULL;
    }
}

static ao_status gcm_seal(const uint8_t *key, size_t key_len,
                          const uint8_t *iv, size_t iv_len,
                          const uint8_t *pt, size_t pt_len,
                          uint8_t *ct, uint8_t *tag) {
    const EVP_CIPHER *c = gcm_for(key_len);
    if (!c) return AO_E_ARG;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return AO_E_NOMEM;

    ao_status st = AO_E_CRYPTO;
    int n = 0;
    if (EVP_EncryptInit_ex(ctx, c, NULL, NULL, NULL) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, (int)iv_len, NULL) != 1) goto done;
    if (EVP_EncryptInit_ex(ctx, NULL, NULL, key, iv) != 1) goto done;
    if (pt_len && EVP_EncryptUpdate(ctx, ct, &n, pt, (int)pt_len) != 1) goto done;
    int n2 = 0;
    if (EVP_EncryptFinal_ex(ctx, ct + n, &n2) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, GCM_TAG_LEN, tag) != 1) goto done;
    st = AO_OK;
done:
    EVP_CIPHER_CTX_free(ctx);
    return st;
}

static ao_status gcm_open(const uint8_t *key, size_t key_len,
                          const uint8_t *iv, size_t iv_len,
                          const uint8_t *ct, size_t ct_len,
                          const uint8_t *tag, uint8_t *pt) {
    const EVP_CIPHER *c = gcm_for(key_len);
    if (!c) return AO_E_ARG;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return AO_E_NOMEM;

    ao_status st = AO_E_CRYPTO;
    int n = 0, n2 = 0;
    if (EVP_DecryptInit_ex(ctx, c, NULL, NULL, NULL) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, (int)iv_len, NULL) != 1) goto done;
    if (EVP_DecryptInit_ex(ctx, NULL, NULL, key, iv) != 1) goto done;
    if (ct_len && EVP_DecryptUpdate(ctx, pt, &n, ct, (int)ct_len) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, GCM_TAG_LEN, (void *)tag) != 1) goto done;
    /* Returns failure when the tag does not verify. Nothing is written back to
     * the caller in that case: an unauthenticated plaintext is worse than none. */
    if (EVP_DecryptFinal_ex(ctx, pt + n, &n2) != 1) goto done;
    st = AO_OK;
done:
    EVP_CIPHER_CTX_free(ctx);
    return st;
}

static ao_status legacy_encrypt(const uint8_t *plaintext, size_t len,
                                uint8_t **key, size_t *key_len,
                                uint8_t **iv, size_t *iv_len,
                                uint8_t **ciphertext, size_t *ct_len) {
    uint8_t raw_key[LEGACY_KEY_LEN], raw_iv[GCM_IV_LEN], tag[GCM_TAG_LEN];
    if (RAND_bytes(raw_key, sizeof raw_key) != 1) return AO_E_CRYPTO;
    if (RAND_bytes(raw_iv, sizeof raw_iv) != 1) return AO_E_CRYPTO;

    uint8_t *ct = malloc(len ? len : 1);
    uint8_t *k = malloc(LEGACY_KEY_LEN + GCM_TAG_LEN);
    uint8_t *ivout = malloc(GCM_IV_LEN);
    if (!ct || !k || !ivout) { free(ct); free(k); free(ivout); return AO_E_NOMEM; }

    ao_status st = gcm_seal(raw_key, sizeof raw_key, raw_iv, sizeof raw_iv,
                            plaintext, len, ct, tag);
    if (st != AO_OK) { free(ct); free(k); free(ivout); return st; }

    /* The recipient unwraps key||tag; the tag is not on the wire. */
    memcpy(k, raw_key, LEGACY_KEY_LEN);
    memcpy(k + LEGACY_KEY_LEN, tag, GCM_TAG_LEN);
    memcpy(ivout, raw_iv, GCM_IV_LEN);

    *key = k;         *key_len = LEGACY_KEY_LEN + GCM_TAG_LEN;
    *iv = ivout;      *iv_len = GCM_IV_LEN;
    *ciphertext = ct; *ct_len = len;
    return AO_OK;
}

static ao_status legacy_decrypt(const uint8_t *key, size_t key_len,
                                const uint8_t *iv, size_t iv_len,
                                const uint8_t *ciphertext, size_t ct_len,
                                uint8_t **plaintext, size_t *len) {
    /* The tag rides with the key. Some clients send a longer tag, so the split
     * is taken from the end rather than assumed to be at 16. Older clients also
     * used a 16-byte IV; GCM accepts either. */
    if (key_len < LEGACY_KEY_LEN + GCM_TAG_LEN) return AO_E_ARG;
    if (!iv || (iv_len != GCM_IV_LEN && iv_len != 16)) return AO_E_ARG;
    size_t klen = key_len - GCM_TAG_LEN;
    if (klen != 16 && klen != 32) return AO_E_ARG;

    uint8_t *pt = malloc(ct_len ? ct_len : 1);
    if (!pt) return AO_E_NOMEM;
    ao_status st = gcm_open(key, klen, iv, iv_len, ciphertext, ct_len, key + klen, pt);
    if (st != AO_OK) { free(pt); return st; }
    *plaintext = pt;
    *len = ct_len;
    return AO_OK;
}

/* ---- :2 -- HKDF, AES-256-CBC, HMAC-SHA-256 ------------------------------- */

ao_status ao_hkdf_sha256(const uint8_t *ikm, size_t ikm_len,
                         const uint8_t *info, size_t info_len,
                         uint8_t *out, size_t out_len) {
    static const uint8_t salt[32] = {0};
    if (!ikm || !ikm_len || !out || !out_len || ikm_len > INT_MAX || info_len > INT_MAX) return AO_E_ARG;
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, NULL);
    if (!ctx) return AO_E_NOMEM;
    ao_status st = AO_E_CRYPTO;
    size_t n = out_len;
    if (EVP_PKEY_derive_init(ctx) != 1) goto done;
    if (EVP_PKEY_CTX_set_hkdf_md(ctx, EVP_sha256()) != 1) goto done;
    if (EVP_PKEY_CTX_set1_hkdf_salt(ctx, salt, (int)sizeof salt) != 1) goto done;
    if (EVP_PKEY_CTX_set1_hkdf_key(ctx, ikm, (int)ikm_len) != 1) goto done;
    if (info_len && EVP_PKEY_CTX_add1_hkdf_info(ctx, info, (int)info_len) != 1) goto done;
    if (EVP_PKEY_derive(ctx, out, &n) != 1 || n != out_len) goto done;
    st = AO_OK;
done:
    EVP_PKEY_CTX_free(ctx);
    return st;
}

static ao_status v2_expand(const uint8_t key[V2_KEY_LEN], uint8_t out[V2_HKDF_LEN]) {
    return ao_hkdf_sha256(key, V2_KEY_LEN, (const uint8_t *)V2_HKDF_INFO,
                          sizeof V2_HKDF_INFO - 1, out, V2_HKDF_LEN);
}

static ao_status v2_hmac(const uint8_t *mac_key, const uint8_t *data, size_t len,
                         uint8_t out[32]) {
    /* The one-shot HMAC(), the API LibreSSL and OpenSSL share (crypto.c says
     * why not EVP_MAC). A NULL data pointer with len 0 is fine to it. */
    unsigned int n = 0;
    if (!HMAC(EVP_sha256(), mac_key, 32, data, len, out, &n) || n != 32)
        return AO_E_CRYPTO;
    return AO_OK;
}

/* Runs the cipher in either direction. `out` must hold `in_len + 16` bytes on
 * encrypt (padding) and `in_len` on decrypt. */
static ao_status v2_cbc(int encrypt, const uint8_t *key, const uint8_t *iv,
                        const uint8_t *in, size_t in_len, uint8_t *out, size_t *out_len) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return AO_E_NOMEM;
    ao_status st = AO_E_CRYPTO;
    int n = 0, n2 = 0;
    if (EVP_CipherInit_ex(ctx, EVP_aes_256_cbc(), NULL, key, iv, encrypt) != 1) goto done;
    if (in_len && EVP_CipherUpdate(ctx, out, &n, in, (int)in_len) != 1) goto done;
    /* On decrypt this is where a bad padding byte fails. The HMAC has already
     * been checked by then, so this can only mean a bug on the sender's side. */
    if (EVP_CipherFinal_ex(ctx, out + n, &n2) != 1) goto done;
    *out_len = (size_t)n + (size_t)n2;
    st = AO_OK;
done:
    EVP_CIPHER_CTX_free(ctx);
    return st;
}

static ao_status v2_encrypt(const uint8_t *plaintext, size_t len,
                            uint8_t **key, size_t *key_len,
                            uint8_t **ciphertext, size_t *ct_len) {
    uint8_t raw_key[V2_KEY_LEN], material[V2_HKDF_LEN], mac[32];
    if (RAND_bytes(raw_key, sizeof raw_key) != 1) return AO_E_CRYPTO;
    ao_status st = v2_expand(raw_key, material);
    if (st != AO_OK) return st;
    const uint8_t *enc_key = material, *mac_key = material + 32, *iv = material + 64;

    uint8_t *ct = malloc(len + 16);
    uint8_t *k = malloc(V2_KEY_LEN + V2_TAG_LEN);
    if (!ct || !k) { free(ct); free(k); return AO_E_NOMEM; }

    size_t n = 0;
    st = v2_cbc(1, enc_key, iv, plaintext, len, ct, &n);
    if (st == AO_OK) st = v2_hmac(mac_key, ct, n, mac);
    if (st != AO_OK) { free(ct); free(k); return st; }

    memcpy(k, raw_key, V2_KEY_LEN);
    memcpy(k + V2_KEY_LEN, mac, V2_TAG_LEN);
    *key = k;         *key_len = V2_KEY_LEN + V2_TAG_LEN;
    *ciphertext = ct; *ct_len = n;
    return AO_OK;
}

static ao_status v2_decrypt(const uint8_t *key, size_t key_len,
                            const uint8_t *ciphertext, size_t ct_len,
                            uint8_t **plaintext, size_t *len) {
    if (key_len != V2_KEY_LEN + V2_TAG_LEN) return AO_E_ARG;
    if (ct_len == 0 || ct_len % 16 != 0) return AO_E_PARSE;

    uint8_t material[V2_HKDF_LEN], mac[32];
    ao_status st = v2_expand(key, material);
    if (st != AO_OK) return st;
    const uint8_t *enc_key = material, *mac_key = material + 32, *iv = material + 64;

    st = v2_hmac(mac_key, ciphertext, ct_len, mac);
    if (st != AO_OK) return st;
    /* Authenticate before decrypting, in constant time: a padding oracle on
     * CBC is exactly the attack this HMAC exists to prevent. */
    if (CRYPTO_memcmp(mac, key + V2_KEY_LEN, V2_TAG_LEN) != 0) return AO_E_CRYPTO;

    uint8_t *pt = malloc(ct_len);
    if (!pt) return AO_E_NOMEM;
    size_t n = 0;
    st = v2_cbc(0, enc_key, iv, ciphertext, ct_len, pt, &n);
    if (st != AO_OK) { free(pt); return st; }
    *plaintext = pt;
    *len = n;
    return AO_OK;
}

/* ---- public -------------------------------------------------------------- */

ao_status ao_payload_encrypt(ao_profile p, const uint8_t *plaintext, size_t len,
                             uint8_t **key, size_t *key_len,
                             uint8_t **iv, size_t *iv_len,
                             uint8_t **ciphertext, size_t *ct_len) {
    if (!plaintext || !key || !key_len || !iv || !iv_len || !ciphertext || !ct_len) {
        return AO_E_ARG;
    }
    if (len > AO_FIELD_MAX) return AO_E_RANGE;

    if (p == AO_PROFILE_V2) {
        *iv = NULL;
        *iv_len = 0;
        return v2_encrypt(plaintext, len, key, key_len, ciphertext, ct_len);
    }
    return legacy_encrypt(plaintext, len, key, key_len, iv, iv_len, ciphertext, ct_len);
}

ao_status ao_payload_decrypt(ao_profile p,
                             const uint8_t *key, size_t key_len,
                             const uint8_t *iv, size_t iv_len,
                             const uint8_t *ciphertext, size_t ct_len,
                             uint8_t **plaintext, size_t *len) {
    if (!key || !ciphertext || !plaintext || !len) return AO_E_ARG;
    if (ct_len > AO_FIELD_MAX) return AO_E_RANGE;

    if (p == AO_PROFILE_V2) {
        return v2_decrypt(key, key_len, ciphertext, ct_len, plaintext, len);
    }
    return legacy_decrypt(key, key_len, iv, iv_len, ciphertext, ct_len, plaintext, len);
}

/* ---- randomness and media ------------------------------------------------- */

ao_status ao_random_bytes(uint8_t *out, size_t len) {
    if (!out && len) return AO_E_ARG;
    if (len == 0) return AO_OK;
    if (len > INT_MAX) return AO_E_RANGE;
    return RAND_bytes(out, (int)len) == 1 ? AO_OK : AO_E_CRYPTO;
}

ao_status ao_media_encrypt(const uint8_t *plaintext, size_t len,
                           uint8_t key[AO_MEDIA_KEY_LEN], uint8_t iv[AO_MEDIA_IV_LEN],
                           uint8_t **ciphertext, size_t *ct_len) {
    if ((!plaintext && len) || !key || !iv || !ciphertext || !ct_len) return AO_E_ARG;
    if (len > INT_MAX - GCM_TAG_LEN) return AO_E_RANGE;
    if (RAND_bytes(key, AO_MEDIA_KEY_LEN) != 1) return AO_E_CRYPTO;
    if (RAND_bytes(iv, AO_MEDIA_IV_LEN) != 1) return AO_E_CRYPTO;

    uint8_t *ct = malloc(len + GCM_TAG_LEN);
    if (!ct) return AO_E_NOMEM;
    /* XEP-0454 puts the tag after the ciphertext, unlike the message payload
     * where it rides with the key. */
    ao_status st = gcm_seal(key, AO_MEDIA_KEY_LEN, iv, AO_MEDIA_IV_LEN,
                            plaintext, len, ct, ct + len);
    if (st != AO_OK) { free(ct); return st; }
    *ciphertext = ct;
    *ct_len = len + GCM_TAG_LEN;
    return AO_OK;
}

void ao_sha256(const uint8_t *data, size_t len, uint8_t out[32]) {
    unsigned int n = 32;
    /* EVP_Digest cannot fail for a fixed, always-present digest with a valid
     * output buffer; a NULL data pointer with len 0 is the empty message. */
    if (EVP_Digest(len ? data : (const uint8_t *)"", len, out, &n, EVP_sha256(), NULL) != 1) {
        memset(out, 0, 32);
    }
}

ao_status ao_media_encrypt_with(const uint8_t *key, size_t key_len,
                                const uint8_t *iv, size_t iv_len,
                                const uint8_t *plaintext, size_t len,
                                uint8_t **ciphertext, size_t *ct_len) {
    if ((!plaintext && len) || !key || !iv || !ciphertext || !ct_len) return AO_E_ARG;
    if (!gcm_for(key_len)) return AO_E_ARG;
    /* The 16-byte IV older XEP-0454 senders used, as ao_media_decrypt
     * accepts it: a cached file is sealed again under its url's own key and
     * iv, whichever length the url carries. */
    if (iv_len != AO_MEDIA_IV_LEN && iv_len != 16) return AO_E_ARG;
    if (len > INT_MAX - GCM_TAG_LEN) return AO_E_RANGE;

    uint8_t *ct = malloc(len + GCM_TAG_LEN);
    if (!ct) return AO_E_NOMEM;
    ao_status st = gcm_seal(key, key_len, iv, iv_len, plaintext, len, ct, ct + len);
    if (st != AO_OK) { free(ct); return st; }
    *ciphertext = ct;
    *ct_len = len + GCM_TAG_LEN;
    return AO_OK;
}

ao_status ao_media_decrypt(const uint8_t *key, size_t key_len,
                           const uint8_t *iv, size_t iv_len,
                           const uint8_t *ciphertext, size_t ct_len,
                           uint8_t **plaintext, size_t *len) {
    if (!key || !iv || !ciphertext || !plaintext || !len) return AO_E_ARG;
    /* 32 bytes for XEP-0454, 16 for a JET transfer's aes-128-gcm-nopadding. */
    if (!gcm_for(key_len)) return AO_E_ARG;
    if (iv_len != AO_MEDIA_IV_LEN && iv_len != 16) return AO_E_ARG;
    if (ct_len < GCM_TAG_LEN) return AO_E_PARSE;
    if (ct_len > INT_MAX) return AO_E_RANGE;

    size_t n = ct_len - GCM_TAG_LEN;
    uint8_t *pt = malloc(n ? n : 1);
    if (!pt) return AO_E_NOMEM;
    ao_status st = gcm_open(key, key_len, iv, iv_len, ciphertext, n,
                            ciphertext + n, pt);
    if (st != AO_OK) { free(pt); return st; }
    *plaintext = pt;
    *len = n;
    return AO_OK;
}
