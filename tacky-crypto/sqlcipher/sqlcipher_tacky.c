/* SQLCipher's crypto provider over tacky-crypto (tacky-crypto).
 *
 * SQLCipher leaves a door for a provider of one's own: built with
 * -DSQLCIPHER_CRYPTO_CUSTOM=<fn> (deps.mk's SQLCIPHER_CFLAGS sets it, for
 * every build of the sqlite3 Tcl package), it calls <fn> to fill in its
 * provider table instead of compiling one of its own. This is that provider,
 * the one the tree's LibreSSL filled until 2026-10-07 (sqlcipher_libressl.c,
 * SQLCipher 4.14.0's crypto_openssl.c function for function), moved onto
 * tacky-crypto with the same answers: AES-256-CBC without padding over a
 * page, HMAC and PBKDF2 over SHA-1, SHA-256 and SHA-512. A file either
 * provider wrote opens under the other (the sqlite3 Tcl package's test
 * fixtures: databases the LibreSSL provider wrote, and SQLCipher's own
 * reference databases).
 *
 * The provider table and the constants below are SQLCipher's own, copied from
 * its crypto.h because the amalgamation does not install a header for them.
 * They are what ties this file to one SQLCipher version: deps.mk's
 * amalgamation rule refuses any other (SQLCIPHER_VER), so a bump of the
 * pinned tarball is a re-read of this file against the new crypto.h, not a
 * silent layout mismatch.
 *
 * Key material: SQLCipher keeps its keys in its own shielded memory and
 * hands them to `hmac` and `cipher` for every page. This file copies none of
 * them: each call passes SQLCipher's pointer straight to tacky-crypto, whose
 * HMAC context (one per page here) and AES schedule (one per page, on the
 * Rust stack) are zeroed by tacky-crypto when the call drops them (review of
 * 2026-10-07, S2: src/hash.rs's Wiped, the cipher crates' zeroize features;
 * tests/wipe.rs looks for them in freed memory). What is left unwiped is
 * inside the RustCrypto crates' own stack temporaries, as hash.rs says.
 *
 * Compiled with the amalgamation and tclsqlite.c into _build/ext/sqlite3/
 * sqlite3.so and the static libsqlite3tcl.a (deps.mk, Makefile).
 */

#include <stddef.h>

#include <sqlite3.h>

#include "tacky_crypto.h"

/* ---- SQLCipher's provider contract (crypto.h, 4.14.0) --------------------- */

#define SQLCIPHER_HMAC_SHA1   0
#define SQLCIPHER_HMAC_SHA256 1
#define SQLCIPHER_HMAC_SHA512 2

#define SQLCIPHER_LOG_ERROR    (1 << 0)
#define SQLCIPHER_LOG_PROVIDER (1 << 3)

typedef struct sqlcipher_provider sqlcipher_provider;
struct sqlcipher_provider {
    int (*init)(void);
    void (*shutdown)(void);
    const char *(*get_provider_name)(void *ctx);
    int (*add_random)(void *ctx, const void *buffer, int length);
    int (*random)(void *ctx, void *buffer, int length);
    int (*hmac)(void *ctx, int algorithm,
                const unsigned char *hmac_key, int key_sz,
                const unsigned char *in, int in_sz,
                const unsigned char *in2, int in2_sz,
                unsigned char *out);
    int (*kdf)(void *ctx, int algorithm,
               const unsigned char *pass, int pass_sz,
               const unsigned char *salt, int salt_sz,
               int workfactor,
               int key_sz, unsigned char *key);
    int (*cipher)(void *ctx, int mode,
                  const unsigned char *key, int key_sz,
                  const unsigned char *iv,
                  const unsigned char *in, int in_sz,
                  unsigned char *out);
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

/* External linkage in the amalgamation. */
extern void sqlcipher_log(unsigned int level, unsigned int source, const char *message, ...);

int sqlcipher_tacky_setup(sqlcipher_provider *p);

/* ---- the provider --------------------------------------------------------- */

/* SQLITE_OK for tacky-crypto's 0, else SQLITE_ERROR with the code logged
 * the way SQLCipher's own providers log a failing call. */
static int tacky_status(const char *what, int rc) {
    if (rc == 0) return SQLITE_OK;
    sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER, "sqlcipher_tacky: %s returned %d", what, rc);
    return SQLITE_ERROR;
}

/* SQLCipher's algorithm number as tacky-crypto's hash, 0 for none. */
static int tacky_hash(int algorithm) {
    switch (algorithm) {
    case SQLCIPHER_HMAC_SHA1:   return TACKY_CRYPTO_SHA1;
    case SQLCIPHER_HMAC_SHA256: return TACKY_CRYPTO_SHA256;
    case SQLCIPHER_HMAC_SHA512: return TACKY_CRYPTO_SHA512;
    default:                    return 0;
    }
}

static const char *tacky_get_provider_name(void *ctx) {
    (void)ctx;
    return "tacky-crypto";
}

static const char *tacky_get_provider_version(void *ctx) {
    (void)ctx;
    return tacky_crypto_version();
}

/* The operating system's generator takes no entropy from outside; what
 * SQLCipher offers (PRAGMA cipher_add_random) is accepted and dropped. */
static int tacky_add_random(void *ctx, const void *buffer, int length) {
    (void)ctx;
    (void)buffer;
    (void)length;
    return SQLITE_OK;
}

static int tacky_random(void *ctx, void *buffer, int length) {
    (void)ctx;
    if (length < 0) return SQLITE_ERROR;
    return tacky_status("tacky_crypto_random", tacky_crypto_random(buffer, (size_t)length));
}

/* SQLCipher MACs a page as two inputs: the page body, then its IV and page
 * number. The context is keyed with the HMAC key and freed (and zeroed, by
 * tacky-crypto) by _finish, whatever it answers. */
static int tacky_hmac(void *ctx, int algorithm,
                      const unsigned char *hmac_key, int key_sz,
                      const unsigned char *in, int in_sz,
                      const unsigned char *in2, int in2_sz,
                      unsigned char *out) {
    (void)ctx;
    int hash = tacky_hash(algorithm);
    if (hash == 0 || in == NULL || key_sz < 0 || in_sz < 0 || in2_sz < 0) return SQLITE_ERROR;
    tacky_crypto_hmac_t *mac = tacky_crypto_hmac_new(hash, hmac_key, (size_t)key_sz);
    if (mac == NULL) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER, "sqlcipher_tacky: tacky_crypto_hmac_new returned NULL");
        return SQLITE_ERROR;
    }
    tacky_crypto_hmac_update(mac, in, (size_t)in_sz);
    if (in2 != NULL) tacky_crypto_hmac_update(mac, in2, (size_t)in2_sz);
    return tacky_status("tacky_crypto_hmac_finish", tacky_crypto_hmac_finish(mac, out, tacky_crypto_hash_len(hash)));
}

static int tacky_kdf(void *ctx, int algorithm,
                     const unsigned char *pass, int pass_sz,
                     const unsigned char *salt, int salt_sz,
                     int workfactor,
                     int key_sz, unsigned char *key) {
    (void)ctx;
    int hash = tacky_hash(algorithm);
    if (hash == 0 || pass_sz < 0 || salt_sz < 0 || workfactor < 1 || key_sz < 0) return SQLITE_ERROR;
    return tacky_status("tacky_crypto_pbkdf2",
                        tacky_crypto_pbkdf2(hash, pass, (size_t)pass_sz, salt, (size_t)salt_sz,
                                            (uint32_t)workfactor, key, (size_t)key_sz));
}

/* mode is SQLCipher's CIPHER_ENCRYPT (1) or CIPHER_DECRYPT (0). Whole
 * blocks in, as many bytes out. */
static int tacky_cipher(void *ctx, int mode,
                        const unsigned char *key, int key_sz,
                        const unsigned char *iv,
                        const unsigned char *in, int in_sz,
                        unsigned char *out) {
    (void)ctx;
    size_t out_len = 0;
    if (key_sz < 0 || in_sz < 0) return SQLITE_ERROR;
    return tacky_status(mode ? "tacky_crypto_aes_encrypt" : "tacky_crypto_aes_decrypt",
                        (mode ? tacky_crypto_aes_encrypt : tacky_crypto_aes_decrypt)(
                            TACKY_CRYPTO_AES_CBC_NOPAD, key, (size_t)key_sz, iv,
                            in, (size_t)in_sz, out, (size_t)in_sz, &out_len));
}

static const char *tacky_get_cipher(void *ctx) {
    (void)ctx;
    return "AES-256-CBC";
}

static int tacky_get_key_sz(void *ctx) {
    (void)ctx;
    return 32;
}

static int tacky_get_iv_sz(void *ctx) {
    (void)ctx;
    return 16;
}

static int tacky_get_block_sz(void *ctx) {
    (void)ctx;
    return 16;
}

static int tacky_get_hmac_sz(void *ctx, int algorithm) {
    (void)ctx;
    return (int)tacky_crypto_hash_len(tacky_hash(algorithm));
}

/* Nothing to set up per codec, nothing to tear down. */
static int tacky_ctx_init(void **ctx) {
    (void)ctx;
    return SQLITE_OK;
}

static int tacky_ctx_free(void **ctx) {
    (void)ctx;
    return SQLITE_OK;
}

static int tacky_fips_status(void *ctx) {
    (void)ctx;
    return 0;
}

int sqlcipher_tacky_setup(sqlcipher_provider *p) {
    p->init = NULL;
    p->shutdown = NULL;
    p->get_provider_name = tacky_get_provider_name;
    p->random = tacky_random;
    p->hmac = tacky_hmac;
    p->kdf = tacky_kdf;
    p->cipher = tacky_cipher;
    p->get_cipher = tacky_get_cipher;
    p->get_key_sz = tacky_get_key_sz;
    p->get_iv_sz = tacky_get_iv_sz;
    p->get_block_sz = tacky_get_block_sz;
    p->get_hmac_sz = tacky_get_hmac_sz;
    p->ctx_init = tacky_ctx_init;
    p->ctx_free = tacky_ctx_free;
    p->add_random = tacky_add_random;
    p->fips_status = tacky_fips_status;
    p->get_provider_version = tacky_get_provider_version;
    return SQLITE_OK;
}
