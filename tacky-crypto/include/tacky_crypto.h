/*
 * tacky_crypto.h - C ABI of libtacky's cryptographic primitives.
 *
 * Digests (SHA-1, SHA-2, SHA-3), HMAC, HKDF, PBKDF2, AES in CBC, CTR and
 * GCM, X25519 and the Ed25519 to X25519 conversion, implemented in Rust
 * (tacky-crypto) over the RustCrypto crates: primitives only. The whole
 * protocols built on them have crates and headers of their own since
 * libtacky 1.3: MTProto 2.0's end-to-end encryption in tacky_mtproto.h
 * (tacky-mtproto), OTR version 3's in tacky_otr.h (tacky-otr). It
 * replaced libcrypto for the host's binding of the push envelope and its
 * SQLCipher provider, and was written for native/tacky-omemo's libomemo-c
 * provider too (a different, deleted crate that once held this name), which
 * went with it; tacky-omemo, tacky-otr and tacky-mtproto run on it now.
 *
 * Conventions, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_CRYPTO_E_NULL. Fixed-size arguments (an IV, a nonce, a key)
 *     are read for exactly the size their declaration shows.
 *   - Nothing allocates on the caller's behalf: every result lands in a
 *     buffer the caller passes. A result of fixed size (a digest, an HMAC)
 *     wants an `out_len` equal to that size, else TACKY_CRYPTO_E_LENGTH and
 *     nothing is written.
 *   - The ciphers' results are of a length only the call knows, so they take
 *     `out`, its capacity `out_cap` and a `size_t *out_len`: the length of
 *     the result is always stored in `*out_len` on success, and on
 *     TACKY_CRYPTO_E_LENGTH from a too small `out_cap` too, with nothing
 *     written to `out`. A caller may pass `out_cap` 0 (and `out` NULL) to
 *     learn the size, then allocate and call again.
 *   - An output may be the input buffer itself or overlap it: results are
 *     made apart and copied. tacky_crypto_hkdf_sha256 and tacky_crypto_pbkdf2
 *     are the exception, filling `out` as they go: it must not overlap an
 *     input there.
 *   - Statuses are 0 for success or a negative TACKY_CRYPTO_E_* code. On a
 *     failure nothing is written to a fixed-size or capacity-checked `out`;
 *     tacky_crypto_random, tacky_crypto_hkdf_sha256 and tacky_crypto_pbkdf2,
 *     which fill `out` in place, leave it unspecified.
 *   - No function keeps a pointer past its return but the streaming
 *     contexts. Every function may be called from any thread; a context is
 *     used by one thread at a time.
 */
#ifndef TACKY_CRYPTO_H
#define TACKY_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The operating system gave no random bytes. */
#define TACKY_CRYPTO_E_RANDOM  (-1)
/* A key, IV, input or output length the primitive does not take, or an
 * `out_cap` too small for the result. */
#define TACKY_CRYPTO_E_LENGTH  (-2)
/* Padding or a tag did not verify, a public key is not a point on the curve
 * or is of small order, a shared secret came out all zero. */
#define TACKY_CRYPTO_E_INVALID (-3)
/* A NULL pointer where bytes were expected. */
#define TACKY_CRYPTO_E_NULL    (-4)
/* A hash or mode number not defined below. */
#define TACKY_CRYPTO_E_ARG     (-5)
/* An internal failure: a Rust panic, caught before it reaches the caller.
 * TACKY_CRYPTO_E_INVALID until 2026-10-07, which read as a forgery. */
#define TACKY_CRYPTO_E_INTERNAL (-6)
/* -7 to -11 were OpenPGP's (1.3.0 betas; a crate of its own, tacky-openpgp,
 * since 1.5.0): reserved, never reused. */

/* Hashes: SHA-1 (20 bytes, for SQLCipher alone), SHA-256 (32), SHA-512 (64),
 * SHA3-256 (32), SHA3-512 (64), BLAKE2b-256 (32) and BLAKE2b-512 (64), the
 * last four for XEP-0300's file hashes (BLAKE2b since 1.3.0; its HMAC is
 * RFC 2104's over the plain hash). */
#define TACKY_CRYPTO_SHA1     1
#define TACKY_CRYPTO_SHA256   2
#define TACKY_CRYPTO_SHA512   3
#define TACKY_CRYPTO_SHA3_256 4
#define TACKY_CRYPTO_SHA3_512 5
#define TACKY_CRYPTO_BLAKE2B_256 6
#define TACKY_CRYPTO_BLAKE2B_512 7

/* AES modes, for keys of 16, 24 or 32 bytes and a 16-byte IV:
 * CBC with PKCS#7 padding (libomemo-c's SG_CIPHER_AES_CBC_PKCS5), CBC over
 * whole blocks without padding (SQLCipher's pages), and CTR with a
 * big-endian 128-bit counter starting at the IV, any length
 * (SG_CIPHER_AES_CTR_NOPADDING). */
#define TACKY_CRYPTO_AES_CBC_PKCS7 1
#define TACKY_CRYPTO_AES_CBC_NOPAD 2
#define TACKY_CRYPTO_AES_CTR       3

/* Streaming contexts, opaque. */
typedef struct tacky_crypto_digest tacky_crypto_digest_t;
typedef struct tacky_crypto_hmac tacky_crypto_hmac_t;

/* Fill `buf` with `len` bytes from the operating system's generator.
 * TACKY_CRYPTO_E_RANDOM when it gives none; `buf` must not be used then. */
int tacky_crypto_random(uint8_t *buf, size_t len);

/* "tacky-crypto <version>", a static string. */
const char *tacky_crypto_version(void);

/* The digest size of `hash` in bytes, 0 for an unknown hash. */
size_t tacky_crypto_hash_len(int hash);

/* The digest of `len` bytes at `data` into `out`, whose `out_len` must be
 * tacky_crypto_hash_len(hash). */
int tacky_crypto_digest(int hash, const uint8_t *data, size_t len,
                        uint8_t *out, size_t out_len);

/* HMAC (RFC 2104) of `data` under a key of any length, into `out`, whose
 * `out_len` must be tacky_crypto_hash_len(hash). */
int tacky_crypto_hmac(int hash, const uint8_t *key, size_t key_len,
                      const uint8_t *data, size_t len,
                      uint8_t *out, size_t out_len);

/* A digest fed in pieces. _new returns NULL for an unknown hash. _update
 * feeds `len` bytes; it has no status, so a NULL `data` with a length is
 * remembered and reported by _finish. _finish writes the digest as
 * tacky_crypto_digest does and frees the context whatever it returns: the
 * pointer is dead afterwards. _free frees a context that will not be
 * finished; NULL is ignored. */
tacky_crypto_digest_t *tacky_crypto_digest_new(int hash);
void tacky_crypto_digest_update(tacky_crypto_digest_t *ctx,
                                const uint8_t *data, size_t len);
int tacky_crypto_digest_finish(tacky_crypto_digest_t *ctx,
                               uint8_t *out, size_t out_len);
void tacky_crypto_digest_free(tacky_crypto_digest_t *ctx);

/* A second context fed what `ctx` was, to be updated and finished (or
 * freed) on its own; `ctx` goes on unchanged. NULL for a NULL `ctx` or one
 * whose update was refused. For a constant prefix hashed once and
 * finished under many suffixes (hashcash_solve's tries). */
tacky_crypto_digest_t *tacky_crypto_digest_copy(const tacky_crypto_digest_t *ctx);

/* An HMAC fed in pieces, as the digest above. _new copies the key, and
 * returns NULL for an unknown hash or a NULL key with a length. */
tacky_crypto_hmac_t *tacky_crypto_hmac_new(int hash, const uint8_t *key, size_t key_len);
void tacky_crypto_hmac_update(tacky_crypto_hmac_t *ctx,
                              const uint8_t *data, size_t len);
int tacky_crypto_hmac_finish(tacky_crypto_hmac_t *ctx,
                             uint8_t *out, size_t out_len);
void tacky_crypto_hmac_free(tacky_crypto_hmac_t *ctx);

/* HKDF-SHA256 (RFC 5869) of `ikm` under `salt` and `info`, filling
 * `out_len` bytes of `out`. An empty salt is the RFC's 32 zero bytes. More
 * than 255 * 32 bytes is TACKY_CRYPTO_E_LENGTH. */
int tacky_crypto_hkdf_sha256(const uint8_t *salt, size_t salt_len,
                             const uint8_t *ikm, size_t ikm_len,
                             const uint8_t *info, size_t info_len,
                             uint8_t *out, size_t out_len);

/* PBKDF2-HMAC (RFC 8018) of `password` under `salt` for `rounds`
 * iterations, filling `out_len` bytes of `out`. A `rounds` of 0 is
 * TACKY_CRYPTO_E_LENGTH (RFC 8018 wants a positive count), nothing derived. */
int tacky_crypto_pbkdf2(int hash, const uint8_t *password, size_t password_len,
                        const uint8_t *salt, size_t salt_len, uint32_t rounds,
                        uint8_t *out, size_t out_len);

/* AES in `mode` under a key of 16, 24 or 32 bytes and a 16-byte IV, `in` to
 * `out` by the out_cap convention above. CBC with padding grows the input
 * to the next whole block on encrypt; a decrypt with bad padding is
 * TACKY_CRYPTO_E_INVALID. CBC without padding takes whole blocks alone
 * (TACKY_CRYPTO_E_LENGTH otherwise) and, like CTR, gives as many bytes as
 * it takes, so a page may be ciphered in place. */
int tacky_crypto_aes_encrypt(int mode, const uint8_t *key, size_t key_len,
                             const uint8_t iv[16],
                             const uint8_t *in, size_t in_len,
                             uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_crypto_aes_decrypt(int mode, const uint8_t *key, size_t key_len,
                             const uint8_t iv[16],
                             const uint8_t *in, size_t in_len,
                             uint8_t *out, size_t out_cap, size_t *out_len);

/* AES-GCM under a key of 16, 24 or 32 bytes and a nonce of 12 bytes, or 16
 * as older OMEMO 0.3 clients and XEP-0454 files carry (any other length is
 * TACKY_CRYPTO_E_LENGTH), with `aad` authenticated alongside, by the out_cap
 * convention above. Seal gives the
 * ciphertext followed by the 16-byte tag (in_len + 16 bytes); open takes
 * that and gives the plaintext, or TACKY_CRYPTO_E_INVALID with nothing
 * written when the tag does not verify. */
int tacky_crypto_aes_gcm_seal(const uint8_t *key, size_t key_len,
                              const uint8_t *nonce, size_t nonce_len,
                              const uint8_t *aad, size_t aad_len,
                              const uint8_t *in, size_t in_len,
                              uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_crypto_aes_gcm_open(const uint8_t *key, size_t key_len,
                              const uint8_t *nonce, size_t nonce_len,
                              const uint8_t *aad, size_t aad_len,
                              const uint8_t *in, size_t in_len,
                              uint8_t *out, size_t out_cap, size_t *out_len);

/* AES-GCM fed in pieces, with no associated data, for a file too large to
 * hold whole: the same cipher as tacky_crypto_aes_gcm_seal/_open, byte for
 * byte. _new takes a key of 16, 24 or 32 bytes and a nonce of 12 or 16,
 * `seal` non-zero to seal; NULL for any other length or a NULL argument.
 * _update ciphers `len` bytes at `data` in place (plaintext to ciphertext
 * when sealing, back when opening) and continues the stream. _tag writes the
 * 16-byte tag over everything ciphered into `out` and frees the stream
 * whatever it returns: sealing appends it, opening compares it (in constant
 * time) with the one received, and keeps the plaintext it handed out aside
 * until it matches. _free frees a stream that will not be finished; NULL is
 * ignored. */
typedef struct GcmStream tacky_crypto_gcm_stream_t;
tacky_crypto_gcm_stream_t *tacky_crypto_gcm_stream_new(const uint8_t *key, size_t key_len,
                                                       const uint8_t *nonce, size_t nonce_len,
                                                       int seal);
int tacky_crypto_gcm_stream_update(tacky_crypto_gcm_stream_t *s, uint8_t *data, size_t len);
int tacky_crypto_gcm_stream_tag(tacky_crypto_gcm_stream_t *s, uint8_t out[16]);
void tacky_crypto_gcm_stream_free(tacky_crypto_gcm_stream_t *s);

/* The X25519 public key of a 32-byte secret (RFC 7748), which is clamped
 * as it is used, not as it is stored; 0, or TACKY_CRYPTO_E_NULL with
 * nothing written when either pointer is NULL (void until 2026-10-07). */
int tacky_crypto_x25519_public(const uint8_t secret[32], uint8_t out[32]);

/* The X25519 shared secret of `secret` and `their_public` into `out`, or
 * TACKY_CRYPTO_E_INVALID when it is all zero (a low-order public key), which
 * must never be used as a key. */
int tacky_crypto_x25519(const uint8_t secret[32], const uint8_t their_public[32],
                        uint8_t out[32]);

/* The X25519 (Montgomery u) form of an Ed25519 public key, or
 * TACKY_CRYPTO_E_INVALID when the bytes are not a canonically encoded point
 * on the curve, or are a point of small order (the identity among them):
 * none is a key. */
int tacky_crypto_ed25519_to_x25519(const uint8_t ed_public[32], uint8_t out[32]);

/* 1 when `a` and `b` are equal, 0 when not, in time that depends on the
 * lengths alone: for tags and hashes. A NULL with a length compares unequal
 * (0, not an error code, so `if (tacky_crypto_ct_eq(...))` stays safe). */
int tacky_crypto_ct_eq(const uint8_t *a, size_t a_len,
                       const uint8_t *b, size_t b_len);

/* Zero `len` bytes at `buf` in a way the compiler does not remove as a dead
 * store. NULL is ignored. */
void tacky_crypto_memzero(uint8_t *buf, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_CRYPTO_H */
