/*
 * tacky_otr.h - C ABI of OTR version 3's cryptography, implemented in Rust
 * (tacky-otr) over crypto-bigint's constant-time arithmetic and
 * tacky-crypto's primitives. Until libtacky 1.3 these functions were
 * declared in tacky_crypto.h; their names and contracts are unchanged, the
 * status codes are this header's own (the same values).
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
 * so and only when 2 <= g^y <= p-2, else TACKY_OTR_E_INVALID. A call
 * that changes an object's state and writes a result of variable length
 * (a commitment, an SMP message) wants `out_cap` of the maximum below up
 * front (TACKY_OTR_E_LENGTH, nothing done, otherwise), so it never has
 * to run twice for a size.
 *
 * Conventions, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_OTR_E_NULL, and so is a NULL object or output. Fixed-size
 *     arguments (a MAC, a fingerprint, r, a counter) are read for exactly
 *     the size their declaration shows.
 *   - Nothing allocates on the caller's behalf but the objects: every
 *     result lands in a buffer the caller passes. A result of a length only
 *     the call knows takes `out`, its capacity `out_cap` and a
 *     `size_t *out_len`: the length of the result is stored in `*out_len`
 *     on success, and on TACKY_OTR_E_LENGTH from a too small `out_cap` too,
 *     with nothing written to `out`.
 *   - Statuses are 0 for success or a negative TACKY_OTR_E_* code. On a
 *     failure nothing is written to an output.
 */
#ifndef TACKY_OTR_H
#define TACKY_OTR_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The operating system gave no random bytes. */
#define TACKY_OTR_E_RANDOM   (-1)
/* A length the call does not take, or an `out_cap` too small for the
 * result. */
#define TACKY_OTR_E_LENGTH   (-2)
/* A key, a proof, a signature, a commitment or a state the object refused. */
#define TACKY_OTR_E_INVALID  (-3)
/* A NULL pointer where bytes, an object or an output were expected. */
#define TACKY_OTR_E_NULL     (-4)
/* A key number (TACKY_OTR_C ..., TACKY_OTR_M1 ...) not defined below. */
#define TACKY_OTR_E_ARG      (-5)
/* An internal failure: a Rust panic, caught before it reaches the caller. */
#define TACKY_OTR_E_INTERNAL (-6)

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
 * refused (TACKY_OTR_E_INVALID) unless x is in [1, q-1] and y = g^x. */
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
 * not; TACKY_OTR_E_INVALID when `public` is no acceptable key (q of 160
 * bits, p of at most 4096, g and y in [2, p-1]), TACKY_OTR_E_LENGTH for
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
 * MPI(g^x) into `hash`. Once per pair (TACKY_OTR_E_INVALID after). */
int tacky_otr_dh_commit(tacky_otr_dh_t *dh, uint8_t *out, size_t out_cap,
                        size_t *out_len, uint8_t hash[32]);
/* The commitment's r, which the Reveal Signature message reveals;
 * TACKY_OTR_E_INVALID before tacky_otr_dh_commit or after _forget. */
int tacky_otr_dh_reveal(const tacky_otr_dh_t *dh, uint8_t r[16]);
/* The AKE's keys from the other side's MPI(g^y), the secure session id
 * into `ssid` ("Computing AES keys, MAC keys, and the secure session id"). */
int tacky_otr_dh_agree(tacky_otr_dh_t *dh, const uint8_t *mpi, size_t len,
                       uint8_t ssid[8]);
/* HMAC-SHA256 under TACKY_OTR_M1 ... TACKY_OTR_M2_PRIME (another number is
 * TACKY_OTR_E_ARG; before _agree, TACKY_OTR_E_INVALID). */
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
 * `in` under r (zero IV), refused (TACKY_OTR_E_INVALID, nothing
 * written) unless it hashes to `hash` (SHA-256, compared in constant time);
 * the result is their MPI(g^x). */
int tacky_otr_open_commit(const uint8_t r[16], const uint8_t *in, size_t in_len,
                          const uint8_t hash[32],
                          uint8_t *out, size_t out_cap, size_t *out_len);
/* Forget r and the AKE's keys, keeping the pair (keyid 1 of the data phase). */
int tacky_otr_dh_forget(tacky_otr_dh_t *dh);
void tacky_otr_dh_free(tacky_otr_dh_t *dh);
/* 0 when `mpi` is exactly an MPI of a legal D-H public key, else
 * TACKY_OTR_E_INVALID. */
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
 * of order is TACKY_OTR_E_INVALID and changes nothing; a proof that does
 * not verify or an element out of range is TACKY_OTR_E_INVALID and ends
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

#endif /* TACKY_OTR_H */
