/*
 * tacky_crypto.h - C ABI of libtacky's cryptographic primitives.
 *
 * Digests (SHA-1, SHA-2, SHA-3), HMAC, HKDF, PBKDF2, AES in CBC, CTR and
 * GCM, X25519 and the Ed25519 to X25519 conversion, and OTR version 3's
 * keys, DSA and SMP (the last section), implemented in Rust
 * (tacky-crypto) over the RustCrypto crates. It replaced libcrypto
 * for the host's binding of the push envelope and its SQLCipher provider,
 * and was written for native/tacky-omemo's libomemo-c provider too (a
 * different, deleted crate that once held this name), which went with it;
 * tacky-omemo runs on it now.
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

/* Hashes: SHA-1 (20 bytes, for SQLCipher alone), SHA-256 (32), SHA-512 (64),
 * SHA3-256 (32) and SHA3-512 (64), the last two for XEP-0300's file hashes. */
#define TACKY_CRYPTO_SHA1     1
#define TACKY_CRYPTO_SHA256   2
#define TACKY_CRYPTO_SHA512   3
#define TACKY_CRYPTO_SHA3_256 4
#define TACKY_CRYPTO_SHA3_512 5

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

/* ---- OTR version 3 ---------------------------------------------------------
 *
 * The cryptography of Off-the-Record Messaging version 3, every secret
 * behind one of four opaque objects; the protocol (messages, state
 * machines, fragments, TLVs) is the caller's, which passes public values in
 * and takes public values out. Section names in quotes are the OTR v3
 * specification's.
 *
 *   tacky_otr_dsa_t   the long-term key: DSA, 1024-bit p and 160-bit q;
 *                     signatures over a 32-byte MAC taken mod q, with RFC
 *                     6979's deterministic nonce (HMAC-SHA256)
 *   tacky_otr_dh_t    a key pair of RFC 3526's 1536-bit MODP group (x of
 *                     320 bits), with the AKE's commitment r and, once the
 *                     other side's key is in, the AKE's keys (ssid, c, c',
 *                     m1, m2, m1', m2'), used by naming them
 *   tacky_otr_keys_t  one pairing of the data phase: the sending and
 *                     receiving AES and MAC keys and the extra key
 *   tacky_otr_smp_t   one run of the Socialist Millionaires' Protocol
 *
 * Each is made by its _new (_generate or _import for a key) into `*out` and
 * freed, wiped, by its _free (NULL is ignored). An object is used by one
 * thread at a time. Every exponentiation and reduction on a secret is
 * constant time. A D-H public key (an MPI: four bytes of big-endian length,
 * then the magnitude with no leading zero byte) is accepted only exactly
 * so and only when 2 <= g^y <= p-2, else TACKY_CRYPTO_E_INVALID. A call
 * that changes an object's state and writes a result of variable length
 * (a commitment, an SMP message) wants `out_cap` of the maximum below up
 * front (TACKY_CRYPTO_E_LENGTH, nothing done, otherwise), so it never has
 * to run twice for a size.
 */

/* The longest MPI of the group (4 + 192), an SMP message's payload (INT
 * count and eleven MPIs), a private key from tacky_otr_dsa_export and a
 * PUBKEY from tacky_otr_dsa_public. */
#define TACKY_OTR_MPI_MAX        196
#define TACKY_OTR_SMP_MAX        (4 + 11 * TACKY_OTR_MPI_MAX)
#define TACKY_OTR_DSA_EXPORT_MAX (1 + 3 * (4 + 512) + 2 * (4 + 24))
#define TACKY_OTR_DSA_PUBLIC_MAX (2 + 3 * (4 + 512) + (4 + 24))

/* The AKE's two AES keys and four MAC keys, by number. */
#define TACKY_OTR_C        1
#define TACKY_OTR_C_PRIME  2
#define TACKY_OTR_M1       1
#define TACKY_OTR_M2       2
#define TACKY_OTR_M1_PRIME 3
#define TACKY_OTR_M2_PRIME 4

typedef struct TackyOtrDsa tacky_otr_dsa_t;
typedef struct TackyOtrDh tacky_otr_dh_t;
typedef struct TackyOtrKeys tacky_otr_keys_t;
typedef struct TackyOtrSmp tacky_otr_smp_t;

/* A fresh long-term key (new domain parameters: a second or so). */
int tacky_otr_dsa_generate(tacky_otr_dsa_t **out);
/* A key from the private format tacky_otr_dsa_export writes:
 *   BYTE 0x01, MPI p, MPI q, MPI g, MPI y, MPI x
 * refused (TACKY_CRYPTO_E_INVALID) unless x is in [1, q-1] and y = g^x. */
int tacky_otr_dsa_import(const uint8_t *key, size_t len, tacky_otr_dsa_t **out);
int tacky_otr_dsa_export(const tacky_otr_dsa_t *key,
                         uint8_t *out, size_t out_cap, size_t *out_len);
/* PUBKEY: SHORT 0x0000, then MPIs p, q, g, y. */
int tacky_otr_dsa_public(const tacky_otr_dsa_t *key,
                         uint8_t *out, size_t out_cap, size_t *out_len);
/* SHA-1 of PUBKEY without its two type bytes, as libotr shows it. */
int tacky_otr_dsa_fingerprint(const tacky_otr_dsa_t *key, uint8_t out[20]);
/* The signature of `m` (r then s, 20 bytes each), m taken mod q. */
int tacky_otr_dsa_sign(const tacky_otr_dsa_t *key, const uint8_t m[32],
                       uint8_t sig[40]);
void tacky_otr_dsa_free(tacky_otr_dsa_t *key);
/* `*valid` 1 when `sig` is a signature of `m` under PUBKEY `public`, 0 when
 * not; TACKY_CRYPTO_E_INVALID when `public` is no acceptable key (q of 160
 * bits, p of at most 4096, g and y in [2, p-1]), TACKY_CRYPTO_E_LENGTH for
 * a signature of other than 40 bytes. */
int tacky_otr_dsa_verify(const uint8_t *public_key, size_t public_len,
                         const uint8_t m[32], const uint8_t *sig, size_t sig_len,
                         int *valid);
/* The fingerprint of a peer's PUBKEY (acceptable as above). */
int tacky_otr_fingerprint(const uint8_t *public_key, size_t public_len,
                          uint8_t out[20]);

/* A fresh key pair. */
int tacky_otr_dh_new(tacky_otr_dh_t **out);
/* MPI(g^x). */
int tacky_otr_dh_public(const tacky_otr_dh_t *dh,
                        uint8_t *out, size_t out_cap, size_t *out_len);
/* The D-H Commit's fields: AES128-CTR of MPI(g^x) under a fresh r (zero
 * IV) into `out` (out_cap at least TACKY_OTR_MPI_MAX) and SHA256 of
 * MPI(g^x) into `hash`. Once per pair (TACKY_CRYPTO_E_INVALID after). */
int tacky_otr_dh_commit(tacky_otr_dh_t *dh, uint8_t *out, size_t out_cap,
                        size_t *out_len, uint8_t hash[32]);
/* The commitment's r, which the Reveal Signature message reveals;
 * TACKY_CRYPTO_E_INVALID before tacky_otr_dh_commit or after _forget. */
int tacky_otr_dh_reveal(const tacky_otr_dh_t *dh, uint8_t r[16]);
/* The AKE's keys from the other side's MPI(g^y), the secure session id
 * into `ssid` ("Computing AES keys, MAC keys, and the secure session id"). */
int tacky_otr_dh_agree(tacky_otr_dh_t *dh, const uint8_t *mpi, size_t len,
                       uint8_t ssid[8]);
/* HMAC-SHA256 under TACKY_OTR_M1 ... TACKY_OTR_M2_PRIME (another number is
 * TACKY_CRYPTO_E_ARG; before _agree, TACKY_CRYPTO_E_INVALID). */
int tacky_otr_dh_mac(const tacky_otr_dh_t *dh, int which,
                     const uint8_t *data, size_t len, uint8_t out[32]);
/* `*valid` 1 when `mac` (20 bytes, as the AKE sends the first 160 bits, or
 * 32) is the start of that HMAC of `data`, in constant time. */
int tacky_otr_dh_verify(const tacky_otr_dh_t *dh, int which,
                        const uint8_t *data, size_t len,
                        const uint8_t *mac, size_t mac_len, int *valid);
/* AES128-CTR, zero IV, under TACKY_OTR_C or TACKY_OTR_C_PRIME: the same
 * call encrypts and decrypts. */
int tacky_otr_dh_crypt(const tacky_otr_dh_t *dh, int which,
                       const uint8_t *in, size_t in_len,
                       uint8_t *out, size_t out_cap, size_t *out_len);
/* The other side's commitment opened once it revealed r: AES128-CTR of
 * `in` under r (zero IV), refused (TACKY_CRYPTO_E_INVALID, nothing
 * written) unless it hashes to `hash` (SHA-256, compared in constant time);
 * the result is their MPI(g^x). */
int tacky_otr_open_commit(const uint8_t r[16], const uint8_t *in, size_t in_len,
                          const uint8_t hash[32],
                          uint8_t *out, size_t out_cap, size_t *out_len);
/* Forget r and the AKE's keys, keeping the pair (keyid 1 of the data phase). */
int tacky_otr_dh_forget(tacky_otr_dh_t *dh);
void tacky_otr_dh_free(tacky_otr_dh_t *dh);
/* 0 when `mpi` is exactly an MPI of a legal D-H public key, else
 * TACKY_CRYPTO_E_INVALID. */
int tacky_otr_dh_check(const uint8_t *mpi, size_t len);

/* One pairing: `dh`'s private key with the other side's MPI(g^y). The end
 * whose public key is greater sends with 0x01 ("Data Message"). */
int tacky_otr_keys_new(const tacky_otr_dh_t *dh, const uint8_t *mpi,
                       size_t len, tacky_otr_keys_t **out);
/* AES128-CTR under the sending (encrypt) or receiving (decrypt) key, the
 * 8-byte counter the IV's top half. */
int tacky_otr_keys_encrypt(const tacky_otr_keys_t *keys, const uint8_t ctr[8],
                           const uint8_t *in, size_t in_len,
                           uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_otr_keys_decrypt(const tacky_otr_keys_t *keys, const uint8_t ctr[8],
                           const uint8_t *in, size_t in_len,
                           uint8_t *out, size_t out_cap, size_t *out_len);
/* HMAC-SHA1 under the sending MAC key; `*valid` for a MAC under the
 * receiving one, in constant time. */
int tacky_otr_keys_mac(const tacky_otr_keys_t *keys, const uint8_t *data,
                       size_t len, uint8_t out[20]);
int tacky_otr_keys_verify(const tacky_otr_keys_t *keys, const uint8_t *data,
                          size_t len, const uint8_t *mac, size_t mac_len,
                          int *valid);
/* The receiving MAC key, for "Revealing MAC Keys" once the pairing is
 * forgotten (no secret by then), and the extra symmetric key. */
int tacky_otr_keys_reveal(const tacky_otr_keys_t *keys, uint8_t out[20]);
int tacky_otr_keys_extra(const tacky_otr_keys_t *keys, uint8_t out[32]);
void tacky_otr_keys_free(tacky_otr_keys_t *keys);

/* SMP. Alice: _step1 (message 1's payload, the question of a TLV 7 the
 * caller's to put before it), _step3 (message 2 in, 3 out), _step5
 * (message 4 in, `*match`). Bob: _step2a (message 1's payload in, its
 * proofs checked), _step2b (the user's secret: message 2 out), _step4
 * (message 3 in, 4 out, `*match`). `ours` and `theirs` are the two
 * fingerprints and `ssid` the session's; the hashed secret is SHA256(0x01
 * || initiator's fingerprint || responder's || ssid || secret). A step out
 * of order is TACKY_CRYPTO_E_INVALID and changes nothing; a proof that does
 * not verify or an element out of range is TACKY_CRYPTO_E_INVALID and ends
 * the run (a new run is a new object). Outputs want out_cap of
 * TACKY_OTR_SMP_MAX. */
int tacky_otr_smp_new(tacky_otr_smp_t **out);
int tacky_otr_smp_step1(tacky_otr_smp_t *smp, const uint8_t ours[20],
                        const uint8_t theirs[20], const uint8_t ssid[8],
                        const uint8_t *secret, size_t secret_len,
                        uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_otr_smp_step2a(tacky_otr_smp_t *smp, const uint8_t *payload, size_t len);
int tacky_otr_smp_step2b(tacky_otr_smp_t *smp, const uint8_t ours[20],
                         const uint8_t theirs[20], const uint8_t ssid[8],
                         const uint8_t *secret, size_t secret_len,
                         uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_otr_smp_step3(tacky_otr_smp_t *smp, const uint8_t *payload, size_t len,
                        uint8_t *out, size_t out_cap, size_t *out_len);
int tacky_otr_smp_step4(tacky_otr_smp_t *smp, const uint8_t *payload, size_t len,
                        uint8_t *out, size_t out_cap, size_t *out_len, int *match);
int tacky_otr_smp_step5(tacky_otr_smp_t *smp, const uint8_t *payload, size_t len,
                        int *match);
void tacky_otr_smp_free(tacky_otr_smp_t *smp);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_CRYPTO_H */
