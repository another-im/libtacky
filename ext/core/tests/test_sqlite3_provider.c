/* The SQLCipher crypto provider (tacky-crypto/sqlcipher/sqlcipher_tacky.c) called
 * through its table, the way SQLCipher calls it, with known answers from the
 * standards and with the inputs SQLCipher never passes -- an unknown digest,
 * a NULL buffer, a negative length, a length that is not whole blocks --
 * which must come back as SQLITE_ERROR and not as bytes. test_sqlite3.tcl
 * reaches the provider only through SQL, where SQLCipher has already
 * validated everything.
 *
 * And with tacky-crypto failing where it never fails on its own -- the
 * generator out of entropy, an HMAC that cannot start or finish, a PBKDF2 or
 * a cipher call that says no -- each of which must come back as
 * SQLITE_ERROR: the link wraps those calls (-Wl,--wrap, below), and
 * fail_next() makes the Nth call of one fail once, every other call going
 * to the real function.
 *
 * Linked with the provider's object, the amalgamation's (sqlcipher_log
 * lives there) and libtacky_crypto.a, by deps.mk's test-sqlite3 and
 * coverage.mk's coverage-embed:
 *
 *     cc -I<sqlcipher-src> -I<tacky-crypto>/include -o test_sqlite3_provider test_sqlite3_provider.c \
 *        sqlcipher_tacky.o sqlite3.o libtacky_crypto.a -lpthread -lm -ldl \
 *        -Wl,--wrap=tacky_crypto_random,--wrap=tacky_crypto_hmac_new,--wrap=tacky_crypto_hmac_finish \
 *        -Wl,--wrap=tacky_crypto_pbkdf2,--wrap=tacky_crypto_aes_encrypt,--wrap=tacky_crypto_aes_decrypt
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <sqlite3.h>

#include "tacky_crypto.h"

/* ---- tacky-crypto, failing on demand ---------------------------------------- */

static const char *fail_fn = NULL;
static int fail_nth = 0;

/* The nth call of fn from now (1 the next) fails, once. */
static void fail_next(const char *fn, int nth) {
    fail_fn = fn;
    fail_nth = nth;
}

static int failing(const char *fn) {
    if (fail_fn == NULL || strcmp(fn, fail_fn) != 0) return 0;
    if (--fail_nth > 0) return 0;
    fail_fn = NULL;
    return 1;
}

int __real_tacky_crypto_random(uint8_t *buf, size_t len);
int __wrap_tacky_crypto_random(uint8_t *buf, size_t len);
int __wrap_tacky_crypto_random(uint8_t *buf, size_t len) {
    return failing("random") ? TACKY_CRYPTO_E_RANDOM : __real_tacky_crypto_random(buf, len);
}
tacky_crypto_hmac_t *__real_tacky_crypto_hmac_new(int hash, const uint8_t *key, size_t key_len);
tacky_crypto_hmac_t *__wrap_tacky_crypto_hmac_new(int hash, const uint8_t *key, size_t key_len);
tacky_crypto_hmac_t *__wrap_tacky_crypto_hmac_new(int hash, const uint8_t *key, size_t key_len) {
    return failing("hmac_new") ? NULL : __real_tacky_crypto_hmac_new(hash, key, key_len);
}
/* A refused finish still frees the context, as the real one does. */
int __real_tacky_crypto_hmac_finish(tacky_crypto_hmac_t *ctx, uint8_t *out, size_t out_len);
int __wrap_tacky_crypto_hmac_finish(tacky_crypto_hmac_t *ctx, uint8_t *out, size_t out_len);
int __wrap_tacky_crypto_hmac_finish(tacky_crypto_hmac_t *ctx, uint8_t *out, size_t out_len) {
    if (!failing("hmac_finish")) return __real_tacky_crypto_hmac_finish(ctx, out, out_len);
    tacky_crypto_hmac_free(ctx);
    return TACKY_CRYPTO_E_INVALID;
}
int __real_tacky_crypto_pbkdf2(int hash, const uint8_t *password, size_t password_len,
                               const uint8_t *salt, size_t salt_len, uint32_t rounds,
                               uint8_t *out, size_t out_len);
int __wrap_tacky_crypto_pbkdf2(int hash, const uint8_t *password, size_t password_len,
                               const uint8_t *salt, size_t salt_len, uint32_t rounds,
                               uint8_t *out, size_t out_len);
int __wrap_tacky_crypto_pbkdf2(int hash, const uint8_t *password, size_t password_len,
                               const uint8_t *salt, size_t salt_len, uint32_t rounds,
                               uint8_t *out, size_t out_len) {
    return failing("pbkdf2") ? TACKY_CRYPTO_E_INVALID
        : __real_tacky_crypto_pbkdf2(hash, password, password_len, salt, salt_len, rounds, out, out_len);
}
int __real_tacky_crypto_aes_encrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len);
int __wrap_tacky_crypto_aes_encrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len);
int __wrap_tacky_crypto_aes_encrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len) {
    return failing("aes") ? TACKY_CRYPTO_E_INVALID
        : __real_tacky_crypto_aes_encrypt(mode, key, key_len, iv, in, in_len, out, out_cap, out_len);
}
int __real_tacky_crypto_aes_decrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len);
int __wrap_tacky_crypto_aes_decrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len);
int __wrap_tacky_crypto_aes_decrypt(int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
                                    const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len) {
    return failing("aes") ? TACKY_CRYPTO_E_INVALID
        : __real_tacky_crypto_aes_decrypt(mode, key, key_len, iv, in, in_len, out, out_cap, out_len);
}

/* SQLCipher 4.20.0's provider table (crypto.h), as the provider copies it;
 * deps.mk pins the release, and a layout that drifted would show here as
 * the first check failing. */
typedef struct sqlcipher_provider sqlcipher_provider;
struct sqlcipher_provider {
    int (*init)(void);
    void (*shutdown)(void);
    const char *(*get_provider_name)(void *ctx);
    int (*add_random)(void *ctx, const void *buffer, int length);
    int (*random)(void *ctx, void *buffer, int length);
    int (*hmac)(void *ctx, int algorithm, const unsigned char *hmac_key, int key_sz,
                const unsigned char *in, int in_sz, const unsigned char *in2, int in2_sz,
                unsigned char *out);
    int (*kdf)(void *ctx, int algorithm, const unsigned char *pass, int pass_sz,
               const unsigned char *salt, int salt_sz, int workfactor, int key_sz, unsigned char *key);
    int (*cipher)(void *ctx, int mode, const unsigned char *key, int key_sz, const unsigned char *iv,
                  const unsigned char *in, int in_sz, unsigned char *out);
    const char *(*get_cipher)(void *ctx);
    int (*get_key_sz)(void *ctx);
    int (*get_iv_sz)(void *ctx);
    int (*get_block_sz)(void *ctx);
    int (*get_hmac_sz)(void *ctx, int algorithm);
    int (*ctx_init)(void **ctx);
    int (*ctx_free)(void **ctx);
    int (*fips_status)(void *ctx);
    const char *(*get_provider_version)(void *ctx);
    sqlcipher_provider *next;
};

int sqlcipher_tacky_setup(sqlcipher_provider *p);

#define SHA1   0
#define SHA256 1
#define SHA512 2
#define ENCRYPT 1
#define DECRYPT 0

static int passes = 0, fails = 0;

static void check(const char *name, int ok) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", name);
    if (ok) passes++; else fails++;
}

static void unhex(const char *hex, unsigned char *out) {
    for (size_t i = 0; hex[2 * i]; i++) {
        unsigned v;
        sscanf(hex + 2 * i, "%2x", &v);
        out[i] = (unsigned char)v;
    }
}

static int equals_hex(const unsigned char *got, const char *hex) {
    unsigned char want[128];
    size_t n = strlen(hex) / 2;
    unhex(hex, want);
    return memcmp(got, want, n) == 0;
}

int main(void) {
    sqlcipher_provider p;
    unsigned char out[128], out2[128];
    void *ctx = NULL;

    setvbuf(stdout, NULL, _IONBF, 0);  /* a crash still shows the last check */
    /* SQLCipher's extra init, which runs before any provider call in SQLite too. */
    if (sqlite3_initialize() != SQLITE_OK) {
        printf("FAIL sqlite3_initialize\n");
        return 1;
    }
    memset(&p, 0xa5, sizeof p);
    check("setup fills the table and answers SQLITE_OK", sqlcipher_tacky_setup(&p) == SQLITE_OK);
    check("... with no init or shutdown hook (tacky-crypto needs none)", p.init == NULL && p.shutdown == NULL);
    check("... and every entry SQLCipher calls",
          p.get_provider_name && p.add_random && p.random && p.hmac && p.kdf && p.cipher &&
          p.get_cipher && p.get_key_sz && p.get_iv_sz && p.get_block_sz && p.get_hmac_sz &&
          p.ctx_init && p.ctx_free && p.fips_status && p.get_provider_version);

    check("ctx_init answers SQLITE_OK", p.ctx_init(&ctx) == SQLITE_OK);
    check("the name is tacky-crypto", strcmp(p.get_provider_name(ctx), "tacky-crypto") == 0);
    check("the version is tacky-crypto's", strcmp(p.get_provider_version(ctx), tacky_crypto_version()) == 0 &&
                                           strncmp(p.get_provider_version(ctx), "tacky-crypto ", 13) == 0);
    check("the cipher is AES-256-CBC", strcmp(p.get_cipher(ctx), "AES-256-CBC") == 0);
    check("key 32, iv 16, block 16",
          p.get_key_sz(ctx) == 32 && p.get_iv_sz(ctx) == 16 && p.get_block_sz(ctx) == 16);
    check("HMAC sizes 20, 32, 64 by algorithm",
          p.get_hmac_sz(ctx, SHA1) == 20 && p.get_hmac_sz(ctx, SHA256) == 32 && p.get_hmac_sz(ctx, SHA512) == 64);
    check("an unknown algorithm has no HMAC size", p.get_hmac_sz(ctx, 3) == 0 && p.get_hmac_sz(ctx, -1) == 0);
    check("not in FIPS mode", p.fips_status(ctx) == 0);

    /* ---- HMAC: RFC 2202 / RFC 4231 test case 2, and the split input SQLCipher
     * passes (page body, then IV and page number as the second buffer). */
    {
        const unsigned char *key = (const unsigned char *)"Jefe";
        const unsigned char *msg = (const unsigned char *)"what do ya want for nothing?";
        int n = (int)strlen((const char *)msg);
        check("HMAC-SHA1 known answer (RFC 2202 case 2)",
              p.hmac(ctx, SHA1, key, 4, msg, n, NULL, 0, out) == SQLITE_OK &&
              equals_hex(out, "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79"));
        check("HMAC-SHA256 known answer (RFC 4231 case 2)",
              p.hmac(ctx, SHA256, key, 4, msg, n, NULL, 0, out) == SQLITE_OK &&
              equals_hex(out, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"));
        check("HMAC-SHA512 known answer (RFC 4231 case 2)",
              p.hmac(ctx, SHA512, key, 4, msg, n, NULL, 0, out) == SQLITE_OK &&
              equals_hex(out, "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554"
                              "9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"));
        memset(out2, 0, sizeof out2);
        check("HMAC over two buffers is HMAC over their concatenation",
              p.hmac(ctx, SHA512, key, 4, msg, 10, msg + 10, n - 10, out2) == SQLITE_OK &&
              memcmp(out, out2, 64) == 0);
        check("HMAC with an unknown algorithm fails",
              p.hmac(ctx, 7, key, 4, msg, n, NULL, 0, out) == SQLITE_ERROR);
        check("HMAC with no input fails", p.hmac(ctx, SHA512, key, 4, NULL, 0, NULL, 0, out) == SQLITE_ERROR);
        check("HMAC under a negative key length fails",
              p.hmac(ctx, SHA256, key, -2, msg, n, NULL, 0, out) == SQLITE_ERROR);
        check("HMAC over a negative length fails",
              p.hmac(ctx, SHA256, key, 4, msg, -1, NULL, 0, out) == SQLITE_ERROR &&
              p.hmac(ctx, SHA256, key, 4, msg, n, msg, -1, out) == SQLITE_ERROR);
    }

    /* ---- PBKDF2: RFC 6070 for SHA-1, the same inputs' published answers for
     * SHA-256 and SHA-512. */
    {
        const unsigned char *pw = (const unsigned char *)"password";
        const unsigned char *salt = (const unsigned char *)"salt";
        check("PBKDF2-HMAC-SHA1, 1 iteration (RFC 6070)",
              p.kdf(ctx, SHA1, pw, 8, salt, 4, 1, 20, out) == SQLITE_OK &&
              equals_hex(out, "0c60c80f961f0e71f3a9b524af6012062fe037a6"));
        check("PBKDF2-HMAC-SHA1, 2 iterations (RFC 6070)",
              p.kdf(ctx, SHA1, pw, 8, salt, 4, 2, 20, out) == SQLITE_OK &&
              equals_hex(out, "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957"));
        check("PBKDF2-HMAC-SHA256, 1 iteration",
              p.kdf(ctx, SHA256, pw, 8, salt, 4, 1, 32, out) == SQLITE_OK &&
              equals_hex(out, "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"));
        check("PBKDF2-HMAC-SHA512, 1 iteration",
              p.kdf(ctx, SHA512, pw, 8, salt, 4, 1, 64, out) == SQLITE_OK &&
              equals_hex(out, "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252"
                              "c02d470a285a0501bad999bfe943c08f050235d7d68b1da55e63f73b60a57fce"));
        check("PBKDF2 with an unknown algorithm fails",
              p.kdf(ctx, 9, pw, 8, salt, 4, 1, 32, out) == SQLITE_ERROR);
        check("PBKDF2 over a negative length fails",
              p.kdf(ctx, SHA512, pw, -2, salt, 4, 1, 64, out) == SQLITE_ERROR &&
              p.kdf(ctx, SHA512, pw, 8, salt, -1, 1, 64, out) == SQLITE_ERROR &&
              p.kdf(ctx, SHA512, pw, 8, salt, 4, 1, -64, out) == SQLITE_ERROR);
        check("PBKDF2 with no rounds fails, never a key of none",
              p.kdf(ctx, SHA512, pw, 8, salt, 4, 0, 64, out) == SQLITE_ERROR &&
              p.kdf(ctx, SHA512, pw, 8, salt, 4, -1, 64, out) == SQLITE_ERROR);
    }

    /* ---- AES-256-CBC: NIST SP 800-38A F.2.5/F.2.6, two blocks, no padding
     * (SQLCipher encrypts whole pages). */
    {
        unsigned char key[32], iv[16], pt[32];
        unhex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4", key);
        unhex("000102030405060708090a0b0c0d0e0f", iv);
        unhex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51", pt);
        memset(out, 0, sizeof out);
        check("AES-256-CBC encrypts the known answer (SP 800-38A F.2.5)",
              p.cipher(ctx, ENCRYPT, key, 32, iv, pt, 32, out) == SQLITE_OK &&
              equals_hex(out, "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d"));
        check("... writes exactly the input's length (no padding block)", out[32] == 0);
        check("AES-256-CBC decrypts it back (F.2.6)",
              p.cipher(ctx, DECRYPT, key, 32, iv, out, 32, out2) == SQLITE_OK && memcmp(out2, pt, 32) == 0);
        check("a length that is not whole blocks fails, padding being off",
              p.cipher(ctx, ENCRYPT, key, 32, iv, pt, 15, out) == SQLITE_ERROR);
        check("a negative length fails before a byte is written",
              p.cipher(ctx, DECRYPT, key, 32, iv, pt, -16, out) == SQLITE_ERROR &&
              p.cipher(ctx, DECRYPT, key, -32, iv, pt, 16, out) == SQLITE_ERROR);
    }

    /* ---- random */
    {
        memset(out, 0, 64);
        memset(out2, 0, 64);
        check("random fills the buffer", p.random(ctx, out, 64) == SQLITE_OK && p.random(ctx, out2, 64) == SQLITE_OK);
        check("... with different bytes each time", memcmp(out, out2, 64) != 0);
        check("add_random answers SQLITE_OK (the generator takes none)", p.add_random(ctx, out, 64) == SQLITE_OK);
        check("random of a negative length fails", p.random(ctx, out, -1) == SQLITE_ERROR);
    }

    /* ---- tacky-crypto failing: every step's refusal is SQLITE_ERROR, and
     * the call after it works again (nothing half-made is left behind). */
    {
        const unsigned char *key = (const unsigned char *)"Jefe";
        const unsigned char *msg = (const unsigned char *)"what do ya want for nothing?";
        unsigned char k[32], iv[16], pt[32];
        memset(k, 7, sizeof k);
        memset(iv, 9, sizeof iv);
        memset(pt, 1, sizeof pt);
        fail_next("random", 1);
        check("random fails when the generator does", p.random(ctx, out, 16) == SQLITE_ERROR);
        check("... and works again after", p.random(ctx, out, 16) == SQLITE_OK);
        fail_next("hmac_new", 1);
        check("HMAC fails when its context cannot be made",
              p.hmac(ctx, SHA256, key, 4, msg, 28, NULL, 0, out) == SQLITE_ERROR);
        fail_next("hmac_finish", 1);
        check("HMAC fails when the final step does",
              p.hmac(ctx, SHA256, key, 4, msg, 28, NULL, 0, out) == SQLITE_ERROR);
        check("... and the next HMAC is the known answer again",
              p.hmac(ctx, SHA256, key, 4, msg, 28, NULL, 0, out) == SQLITE_OK &&
              equals_hex(out, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"));
        fail_next("pbkdf2", 1);
        check("PBKDF2 fails when the derivation does",
              p.kdf(ctx, SHA1, (const unsigned char *)"password", 8, (const unsigned char *)"salt", 4, 1, 20, out) == SQLITE_ERROR);
        fail_next("aes", 1);
        check("the cipher fails when encrypting does",
              p.cipher(ctx, ENCRYPT, k, 32, iv, pt, 32, out) == SQLITE_ERROR);
        fail_next("aes", 1);
        check("the cipher fails when decrypting does",
              p.cipher(ctx, DECRYPT, k, 32, iv, pt, 32, out) == SQLITE_ERROR);
        check("... and the next cipher call works",
              p.cipher(ctx, ENCRYPT, k, 32, iv, pt, 32, out) == SQLITE_OK &&
              p.cipher(ctx, DECRYPT, k, 32, iv, out, 32, out2) == SQLITE_OK && memcmp(out2, pt, 32) == 0);
    }

    check("ctx_free answers SQLITE_OK", p.ctx_free(&ctx) == SQLITE_OK);
    sqlite3_shutdown();
    printf("sqlcipher provider: %d passed, %d failed\n", passes, fails);
    return fails > 0;
}
