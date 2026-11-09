/*
 * crypto_faults.c - tacky-crypto failing on demand under the tackycrypto
 * binding, for tests/test_crypto_faults.tcl.
 *
 * tackycrypto.so links libtacky_crypto.a statically, so nothing can stand
 * in for it at run time. deps.mk's test-crypto links the same
 * tackycrypto.o a second time, into _build/fault/tackycrypto/, with this file
 * and -Wl,--wrap for the calls no input makes fail -- the generator
 * (tacky_crypto_random), the key derivation, GCM both ways, AES-CTR, the digest (in one
 * call and streamed), HMAC and PBKDF2, and a few OTR and MTProto calls
 * answering a caught panic or no randomness -- and each wrapper answers a tacky-crypto error code while the
 * environment variable TACKYCRYPTO_FAULT names its function (a space-separated
 * list; Tcl's env array is the process environment), and otherwise calls
 * the real one. tacky-crypto's own tests prove the codes; this proves the
 * binding fails closed on each. Never part of the tackycrypto.so that ships.
 */
#include <stdlib.h>
#include <string.h>

#include "tacky_crypto.h"

static int
failing(const char *fn)
{
    const char *spec = getenv("TACKYCRYPTO_FAULT");
    size_t n = strlen(fn);
    const char *p;
    if (spec == NULL) return 0;
    for (p = spec; (p = strstr(p, fn)) != NULL; p += n) {
        if ((p == spec || p[-1] == ' ') && (p[n] == '\0' || p[n] == ' ')) return 1;
    }
    return 0;
}

/* __wrap_<fn> answers `code` while TACKYCRYPTO_FAULT names <fn>, else calls
 * __real_<fn>; PARAMS is the declaration's parameter list, ARGS its names. */
#define WRAP(fn, code, PARAMS, ARGS)                                          \
    int __real_##fn PARAMS;                                                   \
    int __wrap_##fn PARAMS;                                                   \
    int __wrap_##fn PARAMS { return failing(#fn) ? (code) : __real_##fn ARGS; }

WRAP(tacky_crypto_random, TACKY_CRYPTO_E_RANDOM, (uint8_t *buf, size_t len), (buf, len))

WRAP(tacky_crypto_hkdf_sha256, TACKY_CRYPTO_E_INVALID,
     (const uint8_t *salt, size_t salt_len, const uint8_t *ikm, size_t ikm_len,
      const uint8_t *info, size_t info_len, uint8_t *out, size_t out_len),
     (salt, salt_len, ikm, ikm_len, info, info_len, out, out_len))

WRAP(tacky_crypto_aes_gcm_seal, TACKY_CRYPTO_E_INVALID,
     (const uint8_t *key, size_t key_len, const uint8_t *nonce, size_t nonce_len,
      const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t in_len,
      uint8_t *out, size_t out_cap, size_t *out_len),
     (key, key_len, nonce, nonce_len, aad, aad_len, in, in_len, out, out_cap, out_len))

WRAP(tacky_crypto_aes_gcm_open, TACKY_CRYPTO_E_INVALID,
     (const uint8_t *key, size_t key_len, const uint8_t *nonce, size_t nonce_len,
      const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t in_len,
      uint8_t *out, size_t out_cap, size_t *out_len),
     (key, key_len, nonce, nonce_len, aad, aad_len, in, in_len, out, out_cap, out_len))

WRAP(tacky_crypto_aes_encrypt, TACKY_CRYPTO_E_INVALID,
     (int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
      const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len),
     (mode, key, key_len, iv, in, in_len, out, out_cap, out_len))

WRAP(tacky_crypto_aes_decrypt, TACKY_CRYPTO_E_INVALID,
     (int mode, const uint8_t *key, size_t key_len, const uint8_t iv[16],
      const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap, size_t *out_len),
     (mode, key, key_len, iv, in, in_len, out, out_cap, out_len))

WRAP(tacky_crypto_digest, TACKY_CRYPTO_E_INVALID,
     (int hash, const uint8_t *data, size_t len, uint8_t *out, size_t out_len),
     (hash, data, len, out, out_len))

WRAP(tacky_crypto_hmac, TACKY_CRYPTO_E_INVALID,
     (int hash, const uint8_t *key, size_t key_len, const uint8_t *data, size_t len,
      uint8_t *out, size_t out_len),
     (hash, key, key_len, data, len, out, out_len))

WRAP(tacky_crypto_pbkdf2, TACKY_CRYPTO_E_INVALID,
     (int hash, const uint8_t *password, size_t password_len, const uint8_t *salt, size_t salt_len,
      uint32_t rounds, uint8_t *out, size_t out_len),
     (hash, password, password_len, salt, salt_len, rounds, out, out_len))

/* OTR and MTProto calls answering what no input makes them answer: a panic
 * tacky-crypto caught (E_INTERNAL), and no randomness for a key. */
WRAP(tacky_otr_dh_new, TACKY_CRYPTO_E_INTERNAL, (tacky_otr_dh_t **out), (out))
WRAP(tacky_otr_dsa_generate, TACKY_CRYPTO_E_RANDOM, (tacky_otr_dsa_t **out), (out))
WRAP(tacky_mtproto_dh_check, TACKY_CRYPTO_E_INTERNAL,
     (const uint8_t p[256], int32_t g, const uint8_t *peer, size_t peer_len), (p, g, peer, peer_len))
WRAP(tacky_mtproto_open, TACKY_CRYPTO_E_INTERNAL,
     (const uint8_t key[256], int32_t x, const uint8_t msg_key[16], const uint8_t *ct, size_t ct_len,
      uint8_t *out, size_t out_cap, size_t *out_len),
     (key, x, msg_key, ct, ct_len, out, out_cap, out_len))

/* The streamed digest digest_file runs: no context, or a finish that fails
 * (the context is freed all the same, as the real finish frees it). */
tacky_crypto_digest_t *__real_tacky_crypto_digest_new(int hash);
tacky_crypto_digest_t *__wrap_tacky_crypto_digest_new(int hash);
tacky_crypto_digest_t *
__wrap_tacky_crypto_digest_new(int hash)
{
    return failing("tacky_crypto_digest_new") ? NULL : __real_tacky_crypto_digest_new(hash);
}

int __real_tacky_crypto_digest_finish(tacky_crypto_digest_t *ctx, uint8_t *out, size_t out_len);
int __wrap_tacky_crypto_digest_finish(tacky_crypto_digest_t *ctx, uint8_t *out, size_t out_len);
int
__wrap_tacky_crypto_digest_finish(tacky_crypto_digest_t *ctx, uint8_t *out, size_t out_len)
{
    if (failing("tacky_crypto_digest_finish")) {
        tacky_crypto_digest_free(ctx);
        return TACKY_CRYPTO_E_INVALID;
    }
    return __real_tacky_crypto_digest_finish(ctx, out, out_len);
}
