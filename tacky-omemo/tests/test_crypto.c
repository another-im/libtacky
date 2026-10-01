/* Known-answer tests for the crypto provider.
 *
 * These matter more than they look. A subtly wrong HMAC or AES still produces a
 * ratchet that agrees with itself perfectly -- two instances of this library
 * would interoperate, and every real client would reject the output. Published
 * vectors are the only thing that catches that.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "crypto.h"
#include "internal.h"

static int failed = 0;

static void check(const char *name, int cond) {
    printf("  %-4s %s\n", cond ? "ok" : "FAIL", name);
    if (!cond) failed++;
}

static void hex(const uint8_t *d, size_t n, char *out) {
    for (size_t i = 0; i < n; i++) sprintf(out + i * 2, "%02x", d[i]);
    out[n * 2] = '\0';
}

static size_t unhex(const char *s, uint8_t *out) {
    size_t n = strlen(s) / 2;
    for (size_t i = 0; i < n; i++) {
        unsigned v;
        sscanf(s + i * 2, "%2x", &v);
        out[i] = (uint8_t)v;
    }
    return n;
}

int main(void) {
    signal_crypto_provider p = ao_crypto_provider();
    char got[256];

    /* RFC 4231, test case 2. */
    puts("HMAC-SHA256 (RFC 4231 #2)");
    void *ctx = NULL;
    check("init", p.hmac_sha256_init_func(&ctx, (const uint8_t *)"Jefe", 4, NULL) == 0);
    check("update", p.hmac_sha256_update_func(
              ctx, (const uint8_t *)"what do ya want for nothing?", 28, NULL) == 0);
    signal_buffer *out = NULL;
    check("final", p.hmac_sha256_final_func(ctx, &out, NULL) == 0);
    hex(signal_buffer_data(out), signal_buffer_len(out), got);
    check("matches the published vector",
          !strcmp(got, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"));
    signal_buffer_free(out);
    p.hmac_sha256_cleanup_func(ctx, NULL);

    /* FIPS 180-4 / NIST: SHA-512("abc"). */
    puts("SHA-512 (NIST \"abc\")");
    ctx = NULL;
    check("init", p.sha512_digest_init_func(&ctx, NULL) == 0);
    check("update", p.sha512_digest_update_func(ctx, (const uint8_t *)"abc", 3, NULL) == 0);
    out = NULL;
    check("final", p.sha512_digest_final_func(ctx, &out, NULL) == 0);
    hex(signal_buffer_data(out), signal_buffer_len(out), got);
    check("matches the published vector",
          !strcmp(got, "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
                       "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"));
    signal_buffer_free(out);

    /* libomemo-c reuses a digest context after final; if the provider does not
     * reinitialise it, the second digest silently continues the first. */
    check("update after final", p.sha512_digest_update_func(ctx, (const uint8_t *)"abc", 3, NULL) == 0);
    out = NULL;
    p.sha512_digest_final_func(ctx, &out, NULL);
    hex(signal_buffer_data(out), signal_buffer_len(out), got);
    check("context is reusable, not continuing the previous digest",
          !strcmp(got, "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
                       "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"));
    signal_buffer_free(out);
    p.sha512_digest_cleanup_func(ctx, NULL);

    /* NIST SP 800-38A F.5.1, AES-128-CTR. */
    puts("AES-128-CTR (NIST SP 800-38A F.5.1)");
    uint8_t key[32], iv[16], pt[16];
    size_t kn = unhex("2b7e151628aed2a6abf7158809cf4f3c", key);
    size_t ivn = unhex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", iv);
    size_t ptn = unhex("6bc1bee22e409f96e93d7e117393172a", pt);
    out = NULL;
    check("encrypt", p.encrypt_func(&out, SG_CIPHER_AES_CTR_NOPADDING,
                                    key, kn, iv, ivn, pt, ptn, NULL) == 0);
    hex(signal_buffer_data(out), signal_buffer_len(out), got);
    check("matches the published vector", !strcmp(got, "874d6191b620e3261bef6864990db6ce"));
    signal_buffer_free(out);

    /* NIST SP 800-38A F.2.1, AES-128-CBC. PKCS#5 appends a full padding block
     * to a block-aligned input, so only the first block matches the vector. */
    puts("AES-128-CBC (NIST SP 800-38A F.2.1)");
    ivn = unhex("000102030405060708090a0b0c0d0e0f", iv);
    out = NULL;
    check("encrypt", p.encrypt_func(&out, SG_CIPHER_AES_CBC_PKCS5,
                                    key, kn, iv, ivn, pt, ptn, NULL) == 0);
    hex(signal_buffer_data(out), 16, got);
    check("first block matches the published vector",
          !strcmp(got, "7649abac8119b246cee98e9b12e9197d"));
    check("pkcs5 pads a block-aligned input", signal_buffer_len(out) == 32);

    signal_buffer *back = NULL;
    check("decrypt", p.decrypt_func(&back, SG_CIPHER_AES_CBC_PKCS5, key, kn, iv, ivn,
                                    signal_buffer_data(out), signal_buffer_len(out), NULL) == 0);
    check("round trip", signal_buffer_len(back) == ptn &&
                        !memcmp(signal_buffer_data(back), pt, ptn));
    signal_buffer_free(out);
    signal_buffer_free(back);

    /* The same vectors at the other two key sizes: the provider picks the
     * cipher by key length, and libomemo-c only ever asks for 256 bits. */
    puts("AES-192 and AES-256, CTR and CBC (NIST SP 800-38A F.5.3, F.5.5, F.2.3, F.2.5)");
    {
        static const struct {
            const char *what; int cipher; const char *key, *iv, *first_block;
        } v[] = {
            { "AES-192-CTR", SG_CIPHER_AES_CTR_NOPADDING,
              "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
              "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", "1abc932417521ca24f2b0459fe7e6e0b" },
            { "AES-256-CTR", SG_CIPHER_AES_CTR_NOPADDING,
              "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
              "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", "601ec313775789a5b7a7f504bbf3d228" },
            { "AES-192-CBC", SG_CIPHER_AES_CBC_PKCS5,
              "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
              "000102030405060708090a0b0c0d0e0f", "4f021db243bc633d7178183a9fa071e8" },
            { "AES-256-CBC", SG_CIPHER_AES_CBC_PKCS5,
              "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
              "000102030405060708090a0b0c0d0e0f", "f58c4c04d6e5f1ba779eabfb5f7bfbd6" },
        };
        for (size_t i = 0; i < sizeof v / sizeof *v; i++) {
            uint8_t k[32], vi[16];
            size_t kl = unhex(v[i].key, k), vl = unhex(v[i].iv, vi);
            char name[96];
            out = NULL;
            int ok = p.encrypt_func(&out, v[i].cipher, k, kl, vi, vl, pt, ptn, NULL) == 0;
            if (ok) hex(signal_buffer_data(out), 16, got);
            snprintf(name, sizeof name, "%s first block matches the published vector", v[i].what);
            check(name, ok && !strcmp(got, v[i].first_block));
            back = NULL;
            ok = ok && p.decrypt_func(&back, v[i].cipher, k, kl, vi, vl,
                                      signal_buffer_data(out), signal_buffer_len(out), NULL) == 0;
            snprintf(name, sizeof name, "%s round trip", v[i].what);
            check(name, ok && signal_buffer_len(back) == ptn &&
                        !memcmp(signal_buffer_data(back), pt, ptn));
            signal_buffer_free(out);
            signal_buffer_free(back);
        }
        out = NULL;
        check("a CTR key of no AES size is refused",
              p.encrypt_func(&out, SG_CIPHER_AES_CTR_NOPADDING, key, 20, iv, 16, pt, ptn, NULL)
                  == SG_ERR_INVAL && out == NULL);
        check("a cipher the provider does not know is refused",
              p.encrypt_func(&out, 99, key, kn, iv, 16, pt, ptn, NULL) == SG_ERR_INVAL && out == NULL);
    }

    /* A wrong key must fail, not return garbage. */
    puts("failure modes");
    uint8_t badkey[32];
    memcpy(badkey, key, kn);
    badkey[0] ^= 0xff;
    out = NULL;
    p.encrypt_func(&out, SG_CIPHER_AES_CBC_PKCS5, key, kn, iv, ivn, pt, ptn, NULL);
    back = NULL;
    int rc = p.decrypt_func(&back, SG_CIPHER_AES_CBC_PKCS5, badkey, kn, iv, ivn,
                            signal_buffer_data(out), signal_buffer_len(out), NULL);
    check("wrong key is rejected by the pad check", rc != 0);
    signal_buffer_free(out);
    if (back) signal_buffer_free(back);

    out = NULL;
    check("unsupported key length refused",
          p.encrypt_func(&out, SG_CIPHER_AES_CBC_PKCS5, key, 7, iv, ivn, pt, ptn, NULL) != 0);
    out = NULL;
    check("wrong iv length refused",
          p.encrypt_func(&out, SG_CIPHER_AES_CBC_PKCS5, key, kn, iv, 8, pt, ptn, NULL) != 0);

    uint8_t r1[32], r2[32];
    check("random succeeds", p.random_func(r1, sizeof r1, NULL) == 0);
    p.random_func(r2, sizeof r2, NULL);
    check("random differs between calls", memcmp(r1, r2, sizeof r1) != 0);

    /* XEP-0454 media: a round trip, a tampered tag, the old 16-byte IV. */
    puts("media (XEP-0454)");
    {
        static const uint8_t file[] = "not a real JPEG, but the cipher does not care";
        uint8_t mkey[AO_MEDIA_KEY_LEN], miv[AO_MEDIA_IV_LEN];
        uint8_t *mct = NULL; size_t mctn = 0;
        check("encrypt", ao_media_encrypt(file, sizeof file, mkey, miv, &mct, &mctn) == AO_OK);
        check("ciphertext is plaintext plus a 16-byte tag", mctn == sizeof file + 16);
        uint8_t *mpt = NULL; size_t mptn = 0;
        check("decrypt", ao_media_decrypt(mkey, sizeof mkey, miv, sizeof miv, mct, mctn,
                                          &mpt, &mptn) == AO_OK);
        check("round trip", mptn == sizeof file && !memcmp(mpt, file, mptn));
        free(mpt); mpt = NULL;
        mct[mctn - 1] ^= 1;
        check("tampered tag is refused",
              ao_media_decrypt(mkey, sizeof mkey, miv, sizeof miv, mct, mctn, &mpt, &mptn)
                  == AO_E_CRYPTO && mpt == NULL);
        mct[mctn - 1] ^= 1;
        check("short input is a parse error",
              ao_media_decrypt(mkey, sizeof mkey, miv, sizeof miv, mct, 5, &mpt, &mptn)
                  == AO_E_PARSE);
        check("a 16-byte key against a 32-byte-key ciphertext fails on the tag",
              ao_media_decrypt(mkey, 16, miv, sizeof miv, mct, mctn, &mpt, &mptn) == AO_E_CRYPTO);
        check("a 24-byte key is refused",
              ao_media_decrypt(mkey, 24, miv, sizeof miv, mct, mctn, &mpt, &mptn) == AO_E_ARG);
        uint8_t iv16[16] = {0};
        check("16-byte iv is accepted (and fails only on the tag)",
              ao_media_decrypt(mkey, sizeof mkey, iv16, 16, mct, mctn, &mpt, &mptn) == AO_E_CRYPTO);
        free(mct);

        uint8_t *empty_ct = NULL; size_t empty_n = 0;
        check("empty file encrypts", ao_media_encrypt(NULL, 0, mkey, miv, &empty_ct, &empty_n) == AO_OK
                                      && empty_n == 16);
        check("empty file decrypts",
              ao_media_decrypt(mkey, sizeof mkey, miv, sizeof miv, empty_ct, empty_n, &mpt, &mptn)
                  == AO_OK && mptn == 0);
        free(mpt); free(empty_ct);

        /* A caller's own key and IV (JET): AES-128 and AES-256 both, the
         * ciphertext readable by the plain decrypt, and only 12-byte IVs. */
        {
            uint8_t k16[16], k32[32], iv12[12];
            memset(k16, 0x11, sizeof k16); memset(k32, 0x22, sizeof k32);
            memset(iv12, 0x33, sizeof iv12);
            uint8_t *c16 = NULL, *c32 = NULL; size_t n16 = 0, n32 = 0;
            check("encrypt_with a 16-byte key",
                  ao_media_encrypt_with(k16, 16, iv12, 12, file, sizeof file, &c16, &n16) == AO_OK
                  && n16 == sizeof file + 16);
            check("encrypt_with a 32-byte key",
                  ao_media_encrypt_with(k32, 32, iv12, 12, file, sizeof file, &c32, &n32) == AO_OK
                  && n32 == sizeof file + 16);
            check("the two differ", memcmp(c16, c32, n16) != 0);
            check("16-byte key round trip",
                  ao_media_decrypt(k16, 16, iv12, 12, c16, n16, &mpt, &mptn) == AO_OK
                  && mptn == sizeof file && !memcmp(mpt, file, mptn));
            free(mpt); mpt = NULL;
            check("32-byte key round trip",
                  ao_media_decrypt(k32, 32, iv12, 12, c32, n32, &mpt, &mptn) == AO_OK
                  && mptn == sizeof file && !memcmp(mpt, file, mptn));
            free(mpt); mpt = NULL;
            check("the same input under the same key and iv is deterministic",
                  ao_media_encrypt_with(k16, 16, iv12, 12, file, sizeof file, &mct, &mctn) == AO_OK
                  && mctn == n16 && !memcmp(mct, c16, n16));
            free(mct);
            uint8_t iv16b[16] = {0};
            /* The 16-byte IV older XEP-0454 senders used: what media_decrypt
             * opens, encrypt_with seals (a cached file sealed again under its
             * url's own key and iv, file.tcl's Seal). */
            check("encrypt_with takes a 16-byte iv",
                  ao_media_encrypt_with(k32, 32, iv16b, 16, file, sizeof file, &mct, &mctn) == AO_OK
                  && mctn == sizeof file + 16);
            check("and the 16-byte iv round trips",
                  ao_media_decrypt(k32, 32, iv16b, 16, mct, mctn, &mpt, &mptn) == AO_OK
                  && mptn == sizeof file && !memcmp(mpt, file, mptn));
            free(mpt); mpt = NULL;
            free(mct); mct = NULL;
            check("encrypt_with refuses an 8-byte iv",
                  ao_media_encrypt_with(k32, 32, iv16b, 8, file, sizeof file, &mct, &mctn) == AO_E_ARG);
            check("encrypt_with refuses a 24-byte key",
                  ao_media_encrypt_with(k32, 24, iv12, 12, file, sizeof file, &mct, &mctn) == AO_E_ARG);
            free(c16); free(c32);
        }

        uint8_t ra[16], rb[16];
        check("random bytes", ao_random_bytes(ra, sizeof ra) == AO_OK
                              && ao_random_bytes(rb, sizeof rb) == AO_OK
                              && memcmp(ra, rb, sizeof ra) != 0);
        check("zero-length random is fine", ao_random_bytes(NULL, 0) == AO_OK);
    }

    /* FIPS 180-4 / NIST: SHA-256("abc") and SHA-256(""), the digest the
     * binding hands the host for a file's hash. */
    puts("SHA-256 (NIST \"abc\", empty)");
    {
        uint8_t d[32];
        ao_sha256((const uint8_t *)"abc", 3, d);
        hex(d, sizeof d, got);
        check("matches the published vector",
              !strcmp(got, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
        ao_sha256(NULL, 0, d);
        hex(d, sizeof d, got);
        check("the empty input needs no buffer",
              !strcmp(got, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"));
    }

    puts("HKDF-SHA-256 (internal.h)");
    {
        static const char info[] = "another-im test info";
        uint8_t ikm[32], a[32], b[32], c[32];
        for (size_t i = 0; i < sizeof ikm; i++) ikm[i] = (uint8_t)(i * 7 + 1);
        check("HKDF derives", ao_hkdf_sha256(ikm, sizeof ikm, (const uint8_t *)info, sizeof info - 1, a, sizeof a) == AO_OK);
        check("and is deterministic", ao_hkdf_sha256(ikm, sizeof ikm, (const uint8_t *)info, sizeof info - 1, b, sizeof b) == AO_OK
                                      && memcmp(a, b, sizeof a) == 0);
        check("another info is another key", ao_hkdf_sha256(ikm, sizeof ikm, (const uint8_t *)"other", 5, c, sizeof c) == AO_OK
                                             && memcmp(a, c, sizeof a) != 0);
    }

    printf("%s\n", failed ? "FAILED" : "all passed");
    return failed ? 1 : 0;
}
