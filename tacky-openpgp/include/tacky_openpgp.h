/*
 * tacky_openpgp.h - C ABI of OpenPGP (RFC 9580, RFC 4880) for XEP-0373,
 * XEP-0374 and Delta Chat's mail, implemented in Rust (tacky-openpgp) over
 * rPGP. src/lib.rs says which shapes are written and read. In the 1.3.0
 * betas these functions were tacky_crypto.h's tacky_crypto_openpgp_*; since
 * libtacky 1.5.0 they are a crate of their own, left out whole by
 * WITH_OPENPGP=0.
 *
 * Keys, messages and signatures are bytes, read binary or ASCII-armored and
 * written binary (tacky_openpgp_armor makes the text). A passphrase is bytes
 * (UTF-8 for a text one); an empty one is none, which an unprotected key
 * takes. Bytes are passed as a pointer and a length; NULL with a length of 0
 * is the empty string, NULL with a length above 0 is TACKY_OPENPGP_E_NULL.
 * Lists of keys are an array of pointers and one of lengths, `n` each (both
 * NULL when `n` is 0).
 *
 * A result's size is known only once it is made, and a second call would
 * make another (fresh session keys and salts), so each call stores in `*out`
 * an object this library allocates, NULL on every failure. Read it with the
 * accessors, free it with tacky_openpgp_free, which wipes it.
 *
 * What a hostile key or message may cost is bounded: a key of over 256 KiB
 * or 1024 components, a message with over 1024 recipients or 8 signatures,
 * or a passphrase message that wants over 128 MiB or four passes of Argon2,
 * is refused. Keys are of today's kinds (Ed25519, X25519, their legacy
 * forms, the NIST and Brainpool curves, RSA of 2048 to 4096 bits); DSA,
 * Elgamal, Ed448 and X448 ones are not read, and an RSA secret key is refused
 * (TACKY_OPENPGP_E_KEY): an RSA key is a peer's, to encrypt to and verify
 * with.
 *
 * Statuses are 0 for success or a negative TACKY_OPENPGP_E_* code.
 */
#ifndef TACKY_OPENPGP_H
#define TACKY_OPENPGP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A NULL pointer where bytes were expected. */
#define TACKY_OPENPGP_E_NULL       (-4)
/* An argument the call does not take (no recipients, a user id with `<`, an
 * empty passphrase, an unknown flag). */
#define TACKY_OPENPGP_E_ARG        (-5)
/* An internal failure: a Rust panic, caught before it reaches the caller. */
#define TACKY_OPENPGP_E_INTERNAL   (-6)
/* A key that does not parse, has no valid self-signature, is over
 * the limits or cannot do the operation (a public key where a secret one is
 * wanted, no encryption subkey that has not expired, an RSA secret key). */
#define TACKY_OPENPGP_E_KEY        (-8)
/* Data that is not the message, signature or armor the call reads, or that
 * is over a limit. */
#define TACKY_OPENPGP_E_MESSAGE    (-9)
/* A message that does not decrypt with the key or passphrase (not to it, or
 * its integrity check fails: the two are not told apart). */
#define TACKY_OPENPGP_E_DECRYPT    (-10)
/* A passphrase that does not unlock a protected secret key. */
#define TACKY_OPENPGP_E_PASSPHRASE (-11)
/* A key its own holder has revoked: no longer to be used, unlike one that
 * does not read. */
#define TACKY_OPENPGP_E_REVOKED    (-12)

typedef struct tacky_openpgp tacky_openpgp_t;

/* A fresh key: Ed25519 (legacy EdDSA) primary, Curve25519 ECDH encryption
 * subkey, v4, no expiry, user id "NAME <ADDR>" or "<ADDR>" for an empty NAME
 * (UTF-8; neither with a control character, `<` or `>`). data: the
 * transferable secret key; public: the public key; fpr: the fingerprint. */
int tacky_openpgp_keygen(const uint8_t *name, size_t name_len,
                                const uint8_t *addr, size_t addr_len,
                                tacky_openpgp_t **out);
/* fpr: the primary fingerprint of a public or secret key as it is written,
 * uppercase hex; none of its signatures is checked, and a revoked key has
 * one too. */
int tacky_openpgp_fingerprint(const uint8_t *key, size_t len,
                                     tacky_openpgp_t **out);
/* data: a public key (or a secret one's public half), binary, down to what
 * its holder's own valid signatures say: the newest self-signature of each
 * user id, subkey and of the key itself, nobody else's certifications, the
 * revoked parts dropped. What to keep of a peer's key: every later call
 * then pays for nothing else. */
int tacky_openpgp_minimal(const uint8_t *key, size_t len, tacky_openpgp_t **out);
/* data: the ASCII armor of binary OpenPGP data (its block type from the
 * first packet), and the binary inside armor. */
int tacky_openpgp_armor(const uint8_t *data, size_t len, tacky_openpgp_t **out);
int tacky_openpgp_dearmor(const uint8_t *text, size_t len, tacky_openpgp_t **out);
/* data: `plain` signed by `sign` (unlocked with `pass`; none when
 * `sign_len` is 0), encrypted to the `n_to` public keys at `to` (at least
 * one; the sender's own among them for the sender to read it). `compress`
 * is flags: TACKY_OPENPGP_COMPRESS (bit 0, ZLIB) or-ed with one
 * format: _AUTO (0: SEIPDv2 when every recipient's key is v6 or advertises
 * it, SEIPDv1 otherwise, anonymous PKESKs), _V1 (v3 PKESKs naming the key
 * ids, SEIPDv1 AES-256: what GnuPG reads), _V2 (SEIPDv2 always); any
 * other bit set is TACKY_OPENPGP_E_ARG. */
#define TACKY_OPENPGP_COMPRESS 1
#define TACKY_OPENPGP_AUTO     0
#define TACKY_OPENPGP_V1       2
#define TACKY_OPENPGP_V2       4
int tacky_openpgp_encrypt(const uint8_t *plain, size_t plain_len,
                                 const uint8_t *const *to, const size_t *to_lens, size_t n_to,
                                 const uint8_t *sign, size_t sign_len,
                                 const uint8_t *pass, size_t pass_len, int compress,
                                 tacky_openpgp_t **out);
/* data: the plaintext of `msg` under the secret key (unlocked with `pass`),
 * at most `max` bytes (0: 64 MiB; above 256 MiB is TACKY_OPENPGP_E_ARG; a
 * message that inflates past it is TACKY_OPENPGP_E_MESSAGE, nothing kept);
 * fpr: the primary fingerprint of the verifying key whose signature
 * checked, else "" -- never the issuer an unverified signature claims;
 * valid: 1 exactly when fpr is not ""; skipped: the indexes of the
 * `n_verify` keys that did not read as keys, left out rather than failing
 * the call. */
int tacky_openpgp_decrypt(const uint8_t *msg, size_t msg_len,
                                 const uint8_t *secret, size_t secret_len,
                                 const uint8_t *pass, size_t pass_len,
                                 const uint8_t *const *verify, const size_t *verify_lens, size_t n_verify,
                                 size_t max, tacky_openpgp_t **out);
/* data: a detached binary signature over `data` by the secret key's
 * primary; valid: 1 when `sig` is one by the public key's primary or a
 * signing subkey (a malformed `sig` is TACKY_OPENPGP_E_MESSAGE). */
int tacky_openpgp_sign(const uint8_t *data, size_t len,
                              const uint8_t *secret, size_t secret_len,
                              const uint8_t *pass, size_t pass_len,
                              tacky_openpgp_t **out);
int tacky_openpgp_verify(const uint8_t *data, size_t len,
                                const uint8_t *sig, size_t sig_len,
                                const uint8_t *pub, size_t pub_len,
                                tacky_openpgp_t **out);
/* data: `data` encrypted under the passphrase `pass` (not empty), SecureJoin's
 * shape (SEIPDv2, OCB, salted S2K, never compressed), signed by `sign`
 * (unlocked with `sign_pass`) when `sign_len` is above 0; and its reading,
 * as tacky_openpgp_decrypt answers. */
int tacky_openpgp_symmetric_encrypt(const uint8_t *data, size_t len,
                                           const uint8_t *pass, size_t pass_len,
                                           const uint8_t *sign, size_t sign_len,
                                           const uint8_t *sign_pass, size_t sign_pass_len,
                                           tacky_openpgp_t **out);
int tacky_openpgp_symmetric_decrypt(const uint8_t *msg, size_t msg_len,
                                           const uint8_t *pass, size_t pass_len,
                                           const uint8_t *const *verify, const size_t *verify_lens, size_t n_verify,
                                           size_t max, tacky_openpgp_t **out);
/* XEP-0373's secret key backup: data: the secret key under the backup code
 * (SKESK v4, iterated and salted S2K, SEIPDv1 AES-256), and the secret key
 * a backup holds (TACKY_OPENPGP_E_KEY when what decrypts is none). */
int tacky_openpgp_secret_encrypt(const uint8_t *secret, size_t len,
                                        const uint8_t *pass, size_t pass_len,
                                        tacky_openpgp_t **out);
int tacky_openpgp_secret_decrypt(const uint8_t *blob, size_t len,
                                        const uint8_t *pass, size_t pass_len,
                                        tacky_openpgp_t **out);

/* A result's parts: its bytes (data; *len their length), keygen's public
 * key (empty otherwise), its fingerprint (NUL-terminated, "" when none) and
 * its flag. The pointers live until the result is freed; NULL is an empty
 * result. */
const uint8_t *tacky_openpgp_data(const tacky_openpgp_t *r, size_t *len);
const uint8_t *tacky_openpgp_public(const tacky_openpgp_t *r, size_t *len);
const char *tacky_openpgp_fpr(const tacky_openpgp_t *r);
int tacky_openpgp_valid(const tacky_openpgp_t *r);
/* A decryption's skipped verifying keys: *n indexes, alive until free. */
const size_t *tacky_openpgp_skipped(const tacky_openpgp_t *r, size_t *n);
void tacky_openpgp_free(tacky_openpgp_t *r);

/* What a public or secret key says about itself, read with the accessors
 * (strings NUL-terminated, "" past the end, alive until _info_free): _get
 * answers the primary fingerprint and stores the creation time (seconds
 * since the epoch), whether the key read was secret and the counts of user
 * ids and subkeys; _algo the primary's algorithm ("ed25519", "cv25519",
 * "rsa", ...); _userid the user id at `index` (UTF-8); _subkey the subkey's
 * fingerprint, storing its algorithm, creation time and usage
 * ("certify sign encrypt authenticate", the ones its binding allows). */
typedef struct tacky_openpgp_info tacky_openpgp_info_t;
int tacky_openpgp_info(const uint8_t *key, size_t len, tacky_openpgp_info_t **out);
const char *tacky_openpgp_info_get(const tacky_openpgp_info_t *i, uint32_t *created,
                                          int *secret, size_t *n_userids, size_t *n_subkeys);
const char *tacky_openpgp_info_algo(const tacky_openpgp_info_t *i);
/* 1 when a message can be encrypted to the key now: it has an encryption
 * subkey, and neither has expired. */
int tacky_openpgp_info_encrypts(const tacky_openpgp_info_t *i);
const char *tacky_openpgp_info_userid(const tacky_openpgp_info_t *i, size_t index);
const char *tacky_openpgp_info_subkey(const tacky_openpgp_info_t *i, size_t index,
                                             const char **algo, uint32_t *created, const char **usage);
void tacky_openpgp_info_free(tacky_openpgp_info_t *i);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_OPENPGP_H */
