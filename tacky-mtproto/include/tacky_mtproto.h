/*
 * tacky_mtproto.h - C ABI of MTProto 2.0's end-to-end encryption, the
 * cryptography of Telegram's secret chats (core.telegram.org/api/end-to-end),
 * implemented in Rust (tacky-mtproto) over the RustCrypto crates and
 * crypto-bigint: the Diffie-Hellman exchange over the server's 2048-bit safe
 * prime, the key's fingerprint, one message sealed and opened under the
 * shared key, and AES-256-IGE for files. Until libtacky 1.3 these functions
 * were declared in tacky_crypto.h; their names and contracts are unchanged,
 * the status codes are this header's own (the same values).
 *
 * Stateless but for the IGE cipher: the shared key outlives the process, so
 * the caller stores it and passes it to every call. p, the private exponent
 * a, every D-H value and the key are 256 bytes, big-endian, zero-padded on
 * the left. x is 0 for what the chat's creator sends and 8 for the other
 * side's (another value is TACKY_MTPROTO_E_ARG).
 *
 * Conventions, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_MTPROTO_E_NULL. Fixed-size arguments (p, a key, an IV) are
 *     read for exactly the size their declaration shows.
 *   - Nothing allocates on the caller's behalf: every result lands in a
 *     buffer the caller passes. A result of a length only the call knows
 *     takes `out`, its capacity `out_cap` and a `size_t *out_len`: the
 *     length of the result is stored in `*out_len` on success, and on
 *     TACKY_MTPROTO_E_LENGTH from a too small `out_cap` too, with nothing
 *     written to `out`.
 *   - An output may be the input buffer itself or overlap it: results are
 *     made apart and copied.
 *   - Statuses are 0 for success or a negative TACKY_MTPROTO_E_* code. On a
 *     failure nothing is written to an output.
 *   - No function keeps a pointer past its return but the IGE cipher. Every
 *     function may be called from any thread; a cipher is used by one
 *     thread at a time.
 */
#ifndef TACKY_MTPROTO_H
#define TACKY_MTPROTO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The operating system gave no random bytes. */
#define TACKY_MTPROTO_E_RANDOM   (-1)
/* A length the call does not take, or an `out_cap` too small for the
 * result. */
#define TACKY_MTPROTO_E_LENGTH   (-2)
/* A group, a peer's value or a message that did not verify. */
#define TACKY_MTPROTO_E_INVALID  (-3)
/* A NULL pointer where bytes were expected. */
#define TACKY_MTPROTO_E_NULL     (-4)
/* An x other than 0 or 8. */
#define TACKY_MTPROTO_E_ARG      (-5)
/* An internal failure: a Rust panic, caught before it reaches the caller. */
#define TACKY_MTPROTO_E_INTERNAL (-6)

#define TACKY_MTPROTO_KEY_LEN 256
/* What tacky_mtproto_seal adds to a TL object at most: the message key
 * (16), the length prefix (4) and the most padding a message may carry. */
#define TACKY_MTPROTO_SEAL_OVERHEAD (16 + 4 + 1024)

typedef struct tacky_mtproto_ige tacky_mtproto_ige_t;

/* The checks of /mtproto/security_guidelines: p a safe prime (p and
 * (p-1)/2 prime) with 2^2047 < p < 2^2048, g one of 2 to 7 with its
 * condition on p (p mod 8 = 7 for 2, p mod 3 = 2 for 3, none for 4, p mod 5
 * in {1, 4} for 5, p mod 24 in {19, 23} for 6, p mod 7 in {3, 5, 6} for 7),
 * and, when `peer` is not NULL, the peer's value (at most 256 bytes) in
 * [2^1984, p - 2^1984]. 0, or TACKY_MTPROTO_E_INVALID for any failure. A p
 * whose SHA-256 is in the built-in table (Telegram's known good prime) or
 * was verified in this process already (the last 8) skips the primality
 * tests otherwise run. */
int tacky_mtproto_dh_check(const uint8_t p[256], int32_t g,
                           const uint8_t *peer, size_t peer_len);
/* a := 256 bytes from the OS XOR server_random (messages.dhConfig's
 * `random`); g_a_out := g^a mod p. p and g are checked as above first
 * (TACKY_MTPROTO_E_INVALID). g^a always lies in the range a peer accepts.
 * Keep `a` secret until the key is agreed, then wipe it. */
int tacky_mtproto_dh_keypair(const uint8_t p[256], int32_t g,
                             const uint8_t server_random[256],
                             uint8_t a_out[256], uint8_t g_a_out[256]);
/* key := peer^a mod p. p must be a safe prime and the peer's value in
 * range, as tacky_mtproto_dh_check has them (TACKY_MTPROTO_E_INVALID). */
int tacky_mtproto_dh_agree(const uint8_t p[256], const uint8_t a[256],
                           const uint8_t *peer, size_t peer_len,
                           uint8_t key_out[256]);
/* The last 8 bytes of SHA-1(key) as a little-endian int64 (0 for a NULL
 * key). */
int64_t tacky_mtproto_key_fingerprint(const uint8_t key[256]);
/* Seal a TL object (without its length prefix): writes msg_key(16) ||
 * AES-256-IGE(len || tl || padding), the padding random, 16 to 79 bytes.
 * `out_cap` must be at least tl_len + TACKY_MTPROTO_SEAL_OVERHEAD, else
 * TACKY_MTPROTO_E_LENGTH with that size in `*out_len` and nothing done. The
 * message on the wire is the key's fingerprint (8 bytes, little-endian)
 * and then this. */
int tacky_mtproto_seal(const uint8_t key[256], int32_t x,
                       const uint8_t *tl, size_t tl_len,
                       uint8_t *out, size_t out_cap, size_t *out_len);
/* Open: x is the SENDER's. `ct` is what follows the fingerprint and the
 * message key. Checks msg_key (constant time), the length prefix and 12 to
 * 1024 bytes of padding; the result is the TL object without its length.
 * Any failure of those is TACKY_MTPROTO_E_INVALID, nothing written; a too
 * small `out_cap` is TACKY_MTPROTO_E_LENGTH with the length in `*out_len`,
 * as for the other ciphers. */
int tacky_mtproto_open(const uint8_t key[256], int32_t x,
                       const uint8_t msg_key[16], const uint8_t *ct,
                       size_t ct_len, uint8_t *out, size_t out_cap,
                       size_t *out_len);
/* Streaming AES-256-IGE for files: the IV is c_0 || p_0 (OpenSSL's and
 * Telegram's order), `encrypt` non-zero to encrypt. NULL for a NULL key or
 * IV. Each update takes whole blocks (len a multiple of 16, else
 * TACKY_MTPROTO_E_LENGTH and the chain unchanged) and continues the chain;
 * `out` may be `in`. The object wipes its key schedule and chain when
 * freed. */
tacky_mtproto_ige_t *tacky_mtproto_ige_new(const uint8_t key[32],
                                           const uint8_t iv[32], int encrypt);
int tacky_mtproto_ige_update(tacky_mtproto_ige_t *c, const uint8_t *in,
                             size_t len, uint8_t *out);
void tacky_mtproto_ige_free(tacky_mtproto_ige_t *c);
/* md5(key || iv): bytes 0..4 XOR bytes 4..8 as a little-endian int32 (0
 * for a NULL argument), the key_fingerprint of an encrypted file. */
int32_t tacky_mtproto_file_fingerprint(const uint8_t key[32],
                                       const uint8_t iv[32]);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_MTPROTO_H */
