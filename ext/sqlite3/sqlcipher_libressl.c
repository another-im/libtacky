/* SQLCipher's crypto provider over LibreSSL.
 *
 * SQLCipher 4.6 moved its OpenSSL provider to OpenSSL 3's EVP_MAC and
 * OSSL_PARAM, which LibreSSL does not have, so the bundled provider no longer
 * compiles against the tree's crypto library (ROBOTS.md 10.41). SQLCipher
 * leaves a door for exactly this: built with -DSQLCIPHER_CRYPTO_CUSTOM=<fn>
 * (deps.mk's SQLCIPHER_CFLAGS sets it, for every build of the sqlite3 Tcl
 * package), it calls <fn> to fill in its provider table instead of compiling
 * one of its own.
 *
 * This is that provider: SQLCipher 4.14.0's crypto_openssl.c, function for
 * function, with the one difference that HMAC goes through HMAC_CTX -- the
 * API LibreSSL and OpenSSL 1.1+ share -- rather than EVP_MAC. Everything else
 * it used (EVP ciphers and digests, PKCS5_PBKDF2_HMAC, RAND_bytes, the error
 * queue) LibreSSL has as it is.
 *
 * The provider table and the constants below are SQLCipher's own, copied from
 * its crypto.h because the amalgamation does not install a header for them.
 * They are what ties this file to one SQLCipher version: deps.mk's
 * amalgamation rule refuses any other (SQLCIPHER_VER), so a bump of the
 * pinned tarball is a re-read of this file against the new crypto.h, not a
 * silent layout mismatch.
 *
 * Compiled with the amalgamation and tclsqlite.c into _build/ext/sqlite3/
 * sqlite3.so and the static libsqlite3tcl.a (deps.mk, Makefile); it was the
 * storage crate's src/sqlite/sqlcipher_libressl.c until Tcl took SQLite on
 * 2026-09-29 (docs/LOCALSTORE.md §2).
 */

#include <assert.h>
#include <stddef.h>

#include <sqlite3.h>

#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/objects.h>
#include <openssl/rand.h>

/* ---- SQLCipher's provider contract (crypto.h, 4.14.0) --------------------- */

#define SQLCIPHER_HMAC_SHA1   0
#define SQLCIPHER_HMAC_SHA256 1
#define SQLCIPHER_HMAC_SHA512 2

#define SQLCIPHER_MUTEX_PROVIDER_ACTIVATE 1
#define SQLCIPHER_MUTEX_PROVIDER_RAND     2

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

/* Both have external linkage in the amalgamation. */
extern sqlite3_mutex *sqlcipher_mutex(int mutex);
extern void sqlcipher_log(unsigned int level, unsigned int source, const char *message, ...);

int sqlcipher_libressl_setup(sqlcipher_provider *p);

/* ---- the provider --------------------------------------------------------- */

#define LIBRESSL_CIPHER EVP_aes_256_cbc()

static unsigned int libressl_init_count = 0;

static void libressl_log_errors(void) {
    unsigned long err;
    while ((err = ERR_get_error()) != 0) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl: ERR_get_error() returned %lx: %s",
                      err, ERR_error_string(err, NULL));
    }
}

static int libressl_add_random(void *ctx, const void *buffer, int length) {
    (void)ctx;
    sqlite3_mutex_enter(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_RAND));
    RAND_add(buffer, length, 0);
    sqlite3_mutex_leave(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_RAND));
    return SQLITE_OK;
}

/* SQLCipher counts activations per codec so that only the last deactivation
 * tears anything down; LibreSSL needs no initialisation, so the count is
 * kept for parity and nothing hangs off it. */
static int libressl_activate(void *ctx) {
    (void)ctx;
    sqlite3_mutex_enter(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_ACTIVATE));
    libressl_init_count++;
    sqlite3_mutex_leave(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_ACTIVATE));
    return SQLITE_OK;
}

static int libressl_deactivate(void *ctx) {
    (void)ctx;
    sqlite3_mutex_enter(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_ACTIVATE));
    libressl_init_count--;
    sqlite3_mutex_leave(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_ACTIVATE));
    return SQLITE_OK;
}

static const char *libressl_get_provider_name(void *ctx) {
    (void)ctx;
    return "libressl";
}

static const char *libressl_get_provider_version(void *ctx) {
    (void)ctx;
    return OpenSSL_version(OPENSSL_VERSION);
}

static int libressl_random(void *ctx, void *buffer, int length) {
    (void)ctx;
    /* The mutex is SQLCipher's habit from OpenSSL 1.0; kept, it costs nothing. */
    sqlite3_mutex_enter(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_RAND));
    int rc = RAND_bytes((unsigned char *)buffer, length);
    sqlite3_mutex_leave(sqlcipher_mutex(SQLCIPHER_MUTEX_PROVIDER_RAND));
    if (rc != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_random: RAND_bytes() returned %d", rc);
        libressl_log_errors();
        return SQLITE_ERROR;
    }
    return SQLITE_OK;
}

static const EVP_MD *libressl_md(int algorithm) {
    switch (algorithm) {
    case SQLCIPHER_HMAC_SHA1:   return EVP_sha1();
    case SQLCIPHER_HMAC_SHA256: return EVP_sha256();
    case SQLCIPHER_HMAC_SHA512: return EVP_sha512();
    default:                    return NULL;
    }
}

static int libressl_hmac(void *ctx, int algorithm,
                         const unsigned char *hmac_key, int key_sz,
                         const unsigned char *in, int in_sz,
                         const unsigned char *in2, int in2_sz,
                         unsigned char *out) {
    (void)ctx;
    const EVP_MD *md = libressl_md(algorithm);
    if (md == NULL) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: invalid algorithm %d", algorithm);
        return SQLITE_ERROR;
    }
    if (in == NULL) return SQLITE_ERROR;

    HMAC_CTX *hctx = HMAC_CTX_new();
    if (hctx == NULL) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: HMAC_CTX_new() failed");
        libressl_log_errors();
        return SQLITE_ERROR;
    }
    int rc = SQLITE_ERROR;
    unsigned int outlen = 0;
    if (HMAC_Init_ex(hctx, hmac_key, key_sz, md, NULL) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: HMAC_Init_ex() with key size %d and algorithm %d failed",
                      key_sz, algorithm);
        goto done;
    }
    if (HMAC_Update(hctx, in, (size_t)in_sz) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: HMAC_Update() on 1st input buffer of %d bytes failed", in_sz);
        goto done;
    }
    if (in2 != NULL && HMAC_Update(hctx, in2, (size_t)in2_sz) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: HMAC_Update() on 2nd input buffer of %d bytes failed", in2_sz);
        goto done;
    }
    if (HMAC_Final(hctx, out, &outlen) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_hmac: HMAC_Final() failed");
        goto done;
    }
    rc = SQLITE_OK;
done:
    if (rc != SQLITE_OK) libressl_log_errors();
    HMAC_CTX_free(hctx);
    return rc;
}

static int libressl_kdf(void *ctx, int algorithm,
                        const unsigned char *pass, int pass_sz,
                        const unsigned char *salt, int salt_sz,
                        int workfactor,
                        int key_sz, unsigned char *key) {
    (void)ctx;
    const EVP_MD *md = libressl_md(algorithm);
    if (md == NULL) return SQLITE_ERROR;
    int rc = PKCS5_PBKDF2_HMAC((const char *)pass, pass_sz, salt, salt_sz, workfactor, md, key_sz, key);
    if (rc != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_kdf: PKCS5_PBKDF2_HMAC() for algorithm %d, workfactor %d and key size %d returned %d",
                      algorithm, workfactor, key_sz, rc);
        libressl_log_errors();
        return SQLITE_ERROR;
    }
    return SQLITE_OK;
}

static int libressl_cipher(void *ctx, int mode,
                           const unsigned char *key, int key_sz,
                           const unsigned char *iv,
                           const unsigned char *in, int in_sz,
                           unsigned char *out) {
    (void)ctx;
    (void)key_sz;
    int tmp_csz = 0, csz = 0, rc = SQLITE_ERROR;
    EVP_CIPHER_CTX *ectx = EVP_CIPHER_CTX_new();
    if (ectx == NULL) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CIPHER_CTX_new failed");
        libressl_log_errors();
        return SQLITE_ERROR;
    }
    if (EVP_CipherInit_ex(ectx, LIBRESSL_CIPHER, NULL, NULL, NULL, mode) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CipherInit_ex for mode %d failed", mode);
        goto done;
    }
    if (EVP_CIPHER_CTX_set_padding(ectx, 0) != 1) { /* no padding */
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CIPHER_CTX_set_padding 0 failed");
        goto done;
    }
    if (EVP_CipherInit_ex(ectx, NULL, NULL, key, iv, mode) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CipherInit_ex with key and iv for mode %d failed", mode);
        goto done;
    }
    if (EVP_CipherUpdate(ectx, out, &tmp_csz, in, in_sz) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CipherUpdate failed");
        goto done;
    }
    csz = tmp_csz;
    out += tmp_csz;
    if (EVP_CipherFinal_ex(ectx, out, &tmp_csz) != 1) {
        sqlcipher_log(SQLCIPHER_LOG_ERROR, SQLCIPHER_LOG_PROVIDER,
                      "sqlcipher_libressl_cipher: EVP_CipherFinal_ex failed");
        goto done;
    }
    csz += tmp_csz;
    assert(in_sz == csz);
    rc = SQLITE_OK;
done:
    if (rc != SQLITE_OK) libressl_log_errors();
    EVP_CIPHER_CTX_free(ectx);
    return rc;
}

static const char *libressl_get_cipher(void *ctx) {
    (void)ctx;
    return OBJ_nid2sn(EVP_CIPHER_nid(LIBRESSL_CIPHER));
}

static int libressl_get_key_sz(void *ctx) {
    (void)ctx;
    return EVP_CIPHER_key_length(LIBRESSL_CIPHER);
}

static int libressl_get_iv_sz(void *ctx) {
    (void)ctx;
    return EVP_CIPHER_iv_length(LIBRESSL_CIPHER);
}

static int libressl_get_block_sz(void *ctx) {
    (void)ctx;
    return EVP_CIPHER_block_size(LIBRESSL_CIPHER);
}

static int libressl_get_hmac_sz(void *ctx, int algorithm) {
    (void)ctx;
    const EVP_MD *md = libressl_md(algorithm);
    return md ? EVP_MD_size(md) : 0;
}

static int libressl_ctx_init(void **ctx) {
    return libressl_activate(*ctx);
}

static int libressl_ctx_free(void **ctx) {
    (void)ctx;
    return libressl_deactivate(NULL);
}

static int libressl_fips_status(void *ctx) {
    (void)ctx;
    return 0;
}

int sqlcipher_libressl_setup(sqlcipher_provider *p) {
    p->init = NULL;
    p->shutdown = NULL;
    p->get_provider_name = libressl_get_provider_name;
    p->random = libressl_random;
    p->hmac = libressl_hmac;
    p->kdf = libressl_kdf;
    p->cipher = libressl_cipher;
    p->get_cipher = libressl_get_cipher;
    p->get_key_sz = libressl_get_key_sz;
    p->get_iv_sz = libressl_get_iv_sz;
    p->get_block_sz = libressl_get_block_sz;
    p->get_hmac_sz = libressl_get_hmac_sz;
    p->ctx_init = libressl_ctx_init;
    p->ctx_free = libressl_ctx_free;
    p->add_random = libressl_add_random;
    p->fips_status = libressl_fips_status;
    p->get_provider_version = libressl_get_provider_version;
    return SQLITE_OK;
}
