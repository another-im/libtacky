/*
 * tacky_olm.h - C ABI of Olm and Megolm, Matrix's end-to-end encryption.
 *
 * A device's Olm account (its Ed25519 and Curve25519 identity keys, its
 * one-time and fallback keys), Olm sessions with other devices
 * (m.olm.v1.curve25519-aes-sha2), Megolm group sessions outbound and inbound
 * (m.megolm.v1.aes-sha2), the SAS of interactive verification (m.sas.v1),
 * Ed25519 verification and server-side key backup's encryption with its
 * recovery key (m.megolm_backup.v1.curve25519-aes-sha2), implemented in Rust (tacky-olm, over
 * vodozemac). What the Tcl glue calls, and nothing of Matrix above the
 * ratchets: the caller builds and checks the JSON, publishes the keys,
 * carries the ciphertext, keeps every handle's bytes and decides whom to
 * trust.
 *
 * Conventions, tacky_omemo.h's, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_OLM_E_NULL.
 *   - Keys, ids, signatures, ciphertexts and session keys are unpadded
 *     base64, as Matrix carries them: in, NUL-terminated strings; out, the
 *     ASCII bytes. A fixed-size result (a key or an id, 43 characters; a
 *     signature, 86) is written to exactly that many chars, with no NUL.
 *   - Nothing allocates on the caller's behalf but the handles: results of a
 *     length only the call knows take `out`, its capacity `out_cap` and a
 *     `size_t *out_len`. The length of the result is stored in `*out_len` on
 *     success, and on TACKY_OLM_E_LENGTH from a too small `out_cap` too,
 *     with nothing written to `out`. A caller may pass `out_cap` 0 (and `out`
 *     NULL) to learn the size, then allocate and call again: a call refused
 *     for want of room changes nothing, not the session it would have
 *     advanced nor the one-time key it would have consumed. (A call that
 *     draws randomness, an encrypt, draws it again the second time.)
 *   - Statuses are 0 for success or a negative TACKY_OLM_E_* code. A failed
 *     call writes nothing and changes no handle, but for one refusal named
 *     at tacky_olm_sas_establish.
 *   - An output buffer must not overlap an input.
 *   - Handles come from a _new, _from_bytes, _outbound, _inbound or _import
 *     and go to the matching _free, which ignores NULL. A handle is used by
 *     one thread at a time; the functions may be called from any thread. No
 *     function keeps a pointer past its return.
 *   - _to_bytes is the handle's pickle: vodozemac's pickle as JSON, the
 *     secrets in it in the clear, for the caller to keep encrypted at rest.
 *     Persist the account after every call that changes it (the key
 *     generators, forget_fallback_key, mark_published, session_inbound), an
 *     Olm session after every encrypt and decrypt, an outbound group
 *     session after every encrypt. After session_inbound the account and
 *     the new session are written in one transaction: the account alone
 *     loses the session, the session alone leaves the one-time key usable
 *     again.
 */
#ifndef TACKY_OLM_H
#define TACKY_OLM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The operating system gave no random bytes. Reserved: vodozemac panics
 * then, which reaches the caller as TACKY_OLM_E_INTERNAL. */
#define TACKY_OLM_E_RANDOM   (-1)
/* Bytes or text that are not what they claim to be: base64 that does not
 * decode, a key of the wrong length, a message or pickle that does not
 * parse, a message type other than 0 or 1, text that is not UTF-8. */
#define TACKY_OLM_E_ENCODING (-2)
/* A check failed: a MAC, a signature (of a message, a session key or the
 * caller's), a key agreement with a key of small order, a pre-key message
 * from another identity than the one named. */
#define TACKY_OLM_E_CRYPTO   (-3)
/* The state does not allow the call: an Olm message whose key is spent (a
 * duplicate) or too far ahead, a Megolm index before the session's first
 * known one, a pre-key message naming a one-time key the account no longer
 * has, a SAS used before its key agreement or agreed twice. */
#define TACKY_OLM_E_STATE    (-4)
/* A NULL pointer where a handle, a string or a place for a result was
 * expected. */
#define TACKY_OLM_E_NULL     (-5)
/* An `out_cap` too small for the result. */
#define TACKY_OLM_E_LENGTH   (-6)
/* An internal failure (a Rust panic, caught before it reaches the caller),
 * not caused by the arguments as such. Nothing is changed. */
#define TACKY_OLM_E_INTERNAL (-7)

typedef struct tacky_olm_account tacky_olm_account_t;
typedef struct tacky_olm_session tacky_olm_session_t;
typedef struct tacky_olm_group   tacky_olm_group_t;      /* outbound Megolm */
typedef struct tacky_olm_inbound tacky_olm_inbound_t;    /* inbound Megolm */
typedef struct tacky_olm_sas     tacky_olm_sas_t;
typedef struct tacky_olm_keypair tacky_olm_keypair_t;  /* an Ed25519 keypair */

/* ---- the account ----------------------------------------------------------- */

/* A new device: fresh Ed25519 and Curve25519 identity keys, no one-time keys
 * yet. */
int tacky_olm_account_new(tacky_olm_account_t **out);

/* An account from what tacky_olm_account_to_bytes gave (the pickle JSON);
 * TACKY_OLM_E_ENCODING for anything else. */
int tacky_olm_account_from_bytes(const uint8_t *p, size_t n, tacky_olm_account_t **out);

/* The account as bytes to keep, by the out_cap convention. */
int tacky_olm_account_to_bytes(const tacky_olm_account_t *a, uint8_t *out, size_t cap, size_t *len);

void tacky_olm_account_free(tacky_olm_account_t *a);

/* The identity keys, the DeviceKeys' "curve25519:<device>" and
 * "ed25519:<device>": 43 base64 characters each. */
int tacky_olm_account_curve25519(const tacky_olm_account_t *a, char out[43]);
int tacky_olm_account_ed25519(const tacky_olm_account_t *a, char out[43]);

/* An Ed25519 signature by the account's key over `msg` (the canonical JSON
 * of a DeviceKeys or a KeyObject), 86 base64 characters. */
int tacky_olm_account_sign(const tacky_olm_account_t *a, const uint8_t *msg, size_t n, char out[86]);

/* Generate `count` one-time keys. The account keeps at most 5000 private
 * ones (100 times tacky_olm_account_max_one_time_keys) and drops the oldest
 * beyond that. */
int tacky_olm_account_generate_one_time_keys(tacky_olm_account_t *a, size_t count);

/* The unpublished one-time keys: lines "<key_id> <base64>\n" by the out_cap
 * convention, in the order they were generated. key_id is the id of
 * "signed_curve25519:<key_id>". */
int tacky_olm_account_one_time_keys(const tacky_olm_account_t *a, uint8_t *out, size_t cap, size_t *len);

/* Generate a fallback key; the one before stays until forgotten, for
 * pre-key messages already made against it. */
int tacky_olm_account_generate_fallback_key(tacky_olm_account_t *a);

/* The unpublished fallback key as one line "<key_id> <base64>\n", or "" when
 * there is none unpublished. */
int tacky_olm_account_fallback_key(const tacky_olm_account_t *a, uint8_t *out, size_t cap, size_t *len);

/* Forget the previous fallback key (none: nothing happens). */
int tacky_olm_account_forget_fallback_key(tacky_olm_account_t *a);

/* Mark the one-time keys and the fallback key published: they leave the
 * lists above. */
int tacky_olm_account_mark_published(tacky_olm_account_t *a);

/* How many one-time keys to keep on the server at most (50); 0 for NULL. */
size_t tacky_olm_account_max_one_time_keys(const tacky_olm_account_t *a);

/* ---- Olm --------------------------------------------------------------------- */

/* A session with another device from its Curve25519 identity key and a
 * one-time (or fallback) key claimed for it, both base64. Its messages are
 * pre-key messages (type 0) until the peer answers. TACKY_OLM_E_ENCODING for
 * a key that does not decode, TACKY_OLM_E_CRYPTO for one of small order. */
int tacky_olm_session_outbound(tacky_olm_account_t *a, const char *their_identity, const char *their_one_time,
                               tacky_olm_session_t **out);

/* A session from a pre-key message's body (base64) from the device whose
 * identity key is `their_identity`, into `*out`, and the message's
 * plaintext by the out_cap convention. The one-time key it used leaves the
 * account (a fallback key stays): persist both. TACKY_OLM_E_STATE when the
 * account has no such one-time key (spent, or never ours), TACKY_OLM_E_CRYPTO
 * when the message is not from that identity or does not decrypt. */
int tacky_olm_session_inbound(tacky_olm_account_t *a, const char *their_identity, const char *prekey_body,
                              tacky_olm_session_t **out, uint8_t *plain, size_t cap, size_t *len);

/* The session's id, 43 base64 characters. */
int tacky_olm_session_id(const tacky_olm_session_t *s, char out[43]);

/* Encrypt `plain` for the peer: the body (base64) by the out_cap
 * convention, and its type to `*type`, 0 for a pre-key message and 1 for a
 * normal one. */
int tacky_olm_session_encrypt(tacky_olm_session_t *s, const uint8_t *plain, size_t n, int *type,
                              uint8_t *out, size_t cap, size_t *len);

/* Decrypt a body (base64) of type 0 or 1: the plaintext by the out_cap
 * convention. TACKY_OLM_E_CRYPTO for a MAC that fails (another session's
 * message, or a forgery), TACKY_OLM_E_STATE for a message decrypted before
 * or too far ahead. */
int tacky_olm_session_decrypt(tacky_olm_session_t *s, int type, const char *body, uint8_t *out, size_t cap, size_t *len);

/* 1 once the session has decrypted a message from the peer (its messages
 * are normal ones from then on), else 0; 0 for NULL. */
int tacky_olm_session_has_received(const tacky_olm_session_t *s);

int tacky_olm_session_to_bytes(const tacky_olm_session_t *s, uint8_t *out, size_t cap, size_t *len);
int tacky_olm_session_from_bytes(const uint8_t *p, size_t n, tacky_olm_session_t **out);
void tacky_olm_session_free(tacky_olm_session_t *s);

/* ---- Megolm, outbound ---------------------------------------------------------- */

/* A new outbound group session at index 0. */
int tacky_olm_group_new(tacky_olm_group_t **out);

/* The session's id (its Ed25519 key), 43 base64 characters. */
int tacky_olm_group_id(const tacky_olm_group_t *g, char out[43]);

/* The session key at the current index, base64, for m.room_key's
 * session_key, by the out_cap convention. */
int tacky_olm_group_session_key(const tacky_olm_group_t *g, uint8_t *out, size_t cap, size_t *len);

/* Encrypt `plain` (the event's JSON): the ciphertext, base64, by the out_cap
 * convention. The index moves on by one. */
int tacky_olm_group_encrypt(tacky_olm_group_t *g, const uint8_t *plain, size_t n, uint8_t *out, size_t cap, size_t *len);

/* The index the next message will have (the count of messages sent, for
 * rotation); 0 for NULL. */
uint32_t tacky_olm_group_index(const tacky_olm_group_t *g);

int tacky_olm_group_to_bytes(const tacky_olm_group_t *g, uint8_t *out, size_t cap, size_t *len);
int tacky_olm_group_from_bytes(const uint8_t *p, size_t n, tacky_olm_group_t **out);
void tacky_olm_group_free(tacky_olm_group_t *g);

/* ---- Megolm, inbound ---------------------------------------------------------- */

/* An inbound session from an m.room_key's session_key (base64, signed by the
 * session's key: TACKY_OLM_E_CRYPTO when the signature fails). */
int tacky_olm_inbound_new(const char *session_key, tacky_olm_inbound_t **out);

/* An inbound session from an exported key (m.forwarded_room_key's
 * session_key, or tacky_olm_inbound_export's): unsigned, so its
 * authenticity is the forwarder's word. */
int tacky_olm_inbound_import(const char *exported, tacky_olm_inbound_t **out);

/* The session's id, the sender's group session's: 43 base64 characters. */
int tacky_olm_inbound_id(const tacky_olm_inbound_t *i, char out[43]);

/* Decrypt a ciphertext (base64): the plaintext by the out_cap convention and
 * its index to `*index`. The same index twice decrypts twice: replay
 * detection, by (session id, index), is the caller's. TACKY_OLM_E_STATE for
 * an index before the session's first known one. */
int tacky_olm_inbound_decrypt(tacky_olm_inbound_t *i, const char *ciphertext, uint32_t *index,
                              uint8_t *out, size_t cap, size_t *len);

/* The session exported at `index`, base64, by the out_cap convention:
 * whoever imports it decrypts from `index` on. TACKY_OLM_E_STATE for an
 * index before the first known one. */
int tacky_olm_inbound_export(const tacky_olm_inbound_t *i, uint32_t index, uint8_t *out, size_t cap, size_t *len);

/* The first index the session can decrypt; 0 for NULL. */
uint32_t tacky_olm_inbound_first_index(const tacky_olm_inbound_t *i);

int tacky_olm_inbound_to_bytes(const tacky_olm_inbound_t *i, uint8_t *out, size_t cap, size_t *len);
int tacky_olm_inbound_from_bytes(const uint8_t *p, size_t n, tacky_olm_inbound_t **out);
void tacky_olm_inbound_free(tacky_olm_inbound_t *i);

/* ---- Ed25519 --------------------------------------------------------------------- */

/* Verify a signature (base64) over `msg` (a signed JSON's canonical bytes)
 * under an Ed25519 key (base64): 0 when it verifies, TACKY_OLM_E_CRYPTO when
 * it does not, TACKY_OLM_E_ENCODING when the key or the signature does not
 * decode. Strict verification (RFC 8032 with the small-order checks). */
int tacky_olm_verify(const char *ed25519_b64, const uint8_t *msg, size_t n, const char *sig_b64);

/* ---- Ed25519 keypairs ------------------------------------------------------------ */

/* Ed25519 keypairs of their own, for the cross-signing keys (master,
 * self-signing, user-signing), which are no device's account. The one
 * addition to the design's frozen ABI (matrix-e2ee-design.md, section 3.2's
 * cross-signing). A keypair has no pickle: its 32-byte seed is the caller's
 * to keep (and to share with the account's own devices), and from_seed
 * makes the same keypair again. */

/* A keypair from fresh randomness. */
int  tacky_olm_keypair_new(tacky_olm_keypair_t **out);

/* The keypair of a 32-byte seed (RFC 8032's private key). */
int  tacky_olm_keypair_from_seed(const uint8_t seed[32], tacky_olm_keypair_t **out);

/* Its public key, 43 base64 characters. */
int  tacky_olm_keypair_public(const tacky_olm_keypair_t *k, char out[43]);

/* An Ed25519 signature of `msg` (the canonical JSON), 86 base64 characters. */
int  tacky_olm_keypair_sign(const tacky_olm_keypair_t *k, const uint8_t *msg, size_t n, char out[86]);

void tacky_olm_keypair_free(tacky_olm_keypair_t *k);

/* ---- key backup (since 1.3.0) ------------------------------------------------------ */

/* Server-side key backup, m.megolm_backup.v1.curve25519-aes-sha2: libolm's
 * PkEncryption (an ephemeral X25519 key against the backup's Curve25519 key,
 * HKDF-SHA256, AES-256-CBC and an HMAC-SHA256 truncated to 8 bytes that, as
 * libolm wrote it and the spec took it, covers no ciphertext: a session_data
 * is not authenticated, and the caller checks what it opens). A backup's
 * private key is 32 bytes the caller keeps (and seals to its own devices);
 * none of these functions keeps a handle. */

/* A fresh backup private key, 32 bytes to `out`. */
int tacky_olm_backup_new(uint8_t out[32]);

/* The backup's public key (auth_data.public_key), 43 base64 characters. */
int tacky_olm_backup_public(const uint8_t secret[32], char out[43]);

/* A session_data: `plain` (a BackupSessionData's canonical JSON) encrypted to
 * the backup's public key (base64), written as the JSON object
 * {"ciphertext":B64,"ephemeral":B64,"mac":B64}, keys in canonical order, by
 * the out_cap convention (an asking again draws a new ephemeral key).
 * TACKY_OLM_E_ENCODING for a key that does not decode, TACKY_OLM_E_CRYPTO for
 * one of small order. */
int tacky_olm_backup_encrypt(const char *public_b64, const uint8_t *plain, size_t n,
                             uint8_t *out, size_t cap, size_t *len);

/* A session_data's three fields (base64) opened with the backup's private
 * key: the plaintext by the out_cap convention. TACKY_OLM_E_ENCODING for a
 * field that does not decode, TACKY_OLM_E_CRYPTO for a MAC that does not
 * match (only a key other than the one it was made for: see above), a
 * padding that does not, or an ephemeral key of small order. */
int tacky_olm_backup_decrypt(const uint8_t secret[32], const char *ephemeral, const char *mac,
                             const char *ciphertext, uint8_t *out, size_t cap, size_t *len);

/* The recovery key of a backup private key, the spec's form for the user to
 * write down: base58 (bitcoin's alphabet) of 0x8B 0x01, the key and a parity
 * byte (the XOR of the 34 before it), in groups of four characters with a
 * space between; ASCII by the out_cap convention (59 bytes). */
int tacky_olm_recovery_key_encode(const uint8_t secret[32], uint8_t *out, size_t cap, size_t *len);

/* The backup private key a recovery key names, 32 bytes to `out`; whitespace
 * anywhere is ignored. TACKY_OLM_E_ENCODING for text that is not base58, not
 * 35 bytes, not the prefix, or whose parity does not match (a typo). */
int tacky_olm_recovery_key_decode(const char *text, uint8_t out[32]);

/* ---- SAS ---------------------------------------------------------------------------- */

/* A SAS with a fresh ephemeral X25519 key. */
int tacky_olm_sas_new(tacky_olm_sas_t **out);

/* Our ephemeral public key, for m.key.verification.key (and the
 * commitment), 43 base64 characters; before and after establish alike, but
 * TACKY_OLM_E_STATE once a key of small order spent the SAS. */
int tacky_olm_sas_public_key(const tacky_olm_sas_t *s, char out[43]);

/* The key agreement with the peer's ephemeral key (base64). Once:
 * TACKY_OLM_E_STATE the second time. A key that does not decode is
 * TACKY_OLM_E_ENCODING and leaves the SAS as it was; one of small order is
 * TACKY_OLM_E_CRYPTO and spends it (every later call TACKY_OLM_E_STATE,
 * public_key's too): cancel the verification (m.key_mismatch). */
int tacky_olm_sas_establish(tacky_olm_sas_t *s, const char *their_key_b64);

/* The six SAS bytes for an info string (UTF-8: MATRIX_KEY_VERIFICATION_SAS|...),
 * the first 42 bits the seven emoji indices, the first 39 the three
 * decimals. TACKY_OLM_E_STATE before establish. */
int tacky_olm_sas_bytes(const tacky_olm_sas_t *s, const uint8_t *info, size_t n, uint8_t out[6]);

/* The MAC (hkdf-hmac-sha256.v2) of `input` (a key, or the comma-joined key
 * ids) under `info` (MATRIX_KEY_VERIFICATION_MAC...), both UTF-8: 43 base64
 * characters. TACKY_OLM_E_STATE before establish. */
int tacky_olm_sas_mac(const tacky_olm_sas_t *s, const uint8_t *input, size_t n, const uint8_t *info, size_t m, char out[43]);

/* Check the peer's MAC (base64) of `input` under `info`: 0 when it matches,
 * TACKY_OLM_E_CRYPTO when it does not. */
int tacky_olm_sas_verify_mac(const tacky_olm_sas_t *s, const uint8_t *input, size_t n, const uint8_t *info, size_t m, const char *mac);

void tacky_olm_sas_free(tacky_olm_sas_t *s);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_OLM_H */
