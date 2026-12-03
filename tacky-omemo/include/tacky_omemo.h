/*
 * tacky_omemo.h - C ABI of the OMEMO ratchet.
 *
 * A device's keys (the store), a session per peer device, and the payload
 * cipher of OMEMO 0.3 (XEP-0384, eu.siacs.conversations.axolotl) and of
 * OMEMO 2 (urn:xmpp:omemo:2, XEP-0384 0.8 and later), implemented in Rust
 * (tacky-omemo). What the Tcl glue calls, and
 * nothing of XMPP: the caller publishes the bundle, carries the bytes in
 * stanzas, keeps the store's and the sessions' bytes, and decides whom to
 * trust.
 *
 * Conventions, tacky_crypto.h's, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_OMEMO_E_NULL. Fixed-size arguments (a key, a signature) are
 *     read or written for exactly the size their declaration shows.
 *   - Nothing allocates on the caller's behalf but the handles: results of a
 *     length only the call knows take `out`, its capacity `out_cap` and a
 *     `size_t *out_len`. The length of the result is stored in `*out_len` on
 *     success, and on TACKY_OMEMO_E_LENGTH from a too small `out_cap` too,
 *     with nothing written to `out`. A caller may pass `out_cap` 0 (and `out`
 *     NULL) to learn the size, then allocate and call again: a call refused
 *     for want of room changes nothing, not even the session it would have
 *     advanced or the pre-key it would have consumed.
 *   - Statuses are 0 for success or a negative TACKY_OMEMO_E_* code. A
 *     failed call writes nothing and changes no handle: a message refused
 *     leaves the session and the store as they were.
 *   - An output buffer must not overlap an input: a result is not written
 *     in place (open a payload into a buffer of its own).
 *   - Handles come from a _new, _from_bytes, _initiate or _accept and go to
 *     the matching _free, which ignores NULL. A handle is used by one thread
 *     at a time; the functions may be called from any thread. No function
 *     keeps a pointer past its return.
 *   - The caller persists the store after every call that changes it
 *     (refill, rotate, forget, accept, decrypt of a pre-key message) and a
 *     session after every encrypt and decrypt, from _to_bytes. After an
 *     accept, or a decrypt of a pre-key message, the store and the session
 *     are written in one transaction: the store alone leaves the peer's
 *     repeated pre-key messages refused (TACKY_OMEMO_E_PREKEY, the pre-key
 *     gone and no session), the session alone leaves the one-time pre-key
 *     usable again.
 */
#ifndef TACKY_OMEMO_H
#define TACKY_OMEMO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The operating system gave no random bytes. */
#define TACKY_OMEMO_E_RANDOM   (-1)
/* Bytes that are not the message, record or key they claim to be: a wrong
 * version byte, a protobuf that does not parse, a key of the wrong length
 * or not on the curve. A malformed message is dropped. */
#define TACKY_OMEMO_E_ENCODING (-2)
/* A check failed: a MAC, a GCM tag, a signature, or a key agreement that
 * came out all zero. Forged, corrupted, or from a session the peer no
 * longer has. */
#define TACKY_OMEMO_E_CRYPTO   (-3)
/* The ratchet has moved past this message: one unwrapped before (its key
 * used), a pre-key message whose key exchange was accepted before and is no
 * longer the session's (a replay), or a counter at its end. A duplicate:
 * nothing failed a check and the session is fine. */
#define TACKY_OMEMO_E_STATE    (-4)
/* A NULL pointer where a handle, a key or a place for a result was
 * expected. */
#define TACKY_OMEMO_E_NULL     (-5)
/* An `out_cap` too small for the result. */
#define TACKY_OMEMO_E_LENGTH   (-6)
/* A pre-key message that verified but would restart an existing session
 * under another identity key than the session's (decrypt_key). Nothing was
 * changed: the key it claims (tacky_omemo_prekey_message_identity) is a new
 * identity under that device, for the caller's trust decision, and a
 * session with it is started only through tacky_omemo_session_accept. */
#define TACKY_OMEMO_E_IDENTITY (-7)
/* A message too far ahead of its chain: more than 2000 message keys would
 * have to be derived to reach it. Refused before its MAC, so anyone can
 * forge one; a real one means the peer's chain ran away from ours, which
 * only a new key exchange (tacky_omemo_session_restart) mends. The session
 * is unchanged. */
#define TACKY_OMEMO_E_GAP      (-8)
/* A pre-key message naming a one-time or signed pre-key the store no longer
 * has (spent, rotated out and forgotten, or never ours), the same under
 * both profiles. Refused before any key agreement or MAC, so anyone can
 * forge one; a real one means the peer holds a session we cannot have,
 * which only a new key exchange mends. Nothing is changed. */
#define TACKY_OMEMO_E_PREKEY   (-9)
/* An internal failure of the ratchet (a Rust panic, caught before it
 * reaches the caller), not caused by the arguments as such. Nothing is
 * changed. */
#define TACKY_OMEMO_E_INTERNAL (-10)
/* PQ-OMEMO2 only: tacky_omemo_session_encrypt_key on a session we started
 * whose key exchange has gone unanswered for 30 days (libsignal's
 * MAX_UNACKNOWLEDGED_SESSION_AGE), which is no longer sent on: start a new
 * session from the peer's bundle. Nothing changed. */
#define TACKY_OMEMO_E_STALE    (-11)

/* The two profiles, for the _profile functions' `profile` argument; any
 * other number is TACKY_OMEMO_E_ENCODING. The functions without the suffix
 * are OMEMO 0.3's, as they were before OMEMO 2 came. */
#define TACKY_OMEMO_PROFILE_LEGACY 1   /* OMEMO 0.3, eu.siacs.conversations.axolotl */
#define TACKY_OMEMO_PROFILE_V2     2   /* OMEMO 2, urn:xmpp:omemo:2 */
#define TACKY_OMEMO_PROFILE_PQ     3   /* PQ-OMEMO2, urn:monocles:omemo-pq:1, when
                                         tacky_omemo_has_pq() is 1; below */

/* A device's keys: the identity, the signed pre-key (and the one before it,
 * kept through one rotation), and the one-time pre-keys. One store serves
 * both profiles: one identity secret, published as each profile encodes it
 * (OMEMO 0.3: the X25519 key; OMEMO 2: its Ed25519 form, sign bit clear),
 * and the same signed pre-key and one-time pre-keys under the same ids in
 * both bundles, the signed pre-key signed once per profile. A one-time
 * pre-key a key exchange of either profile consumed is gone from both. */
typedef struct tacky_omemo_store tacky_omemo_store_t;

/* The ratchet with one peer device, of either profile: the one it was
 * started under (_initiate_profile, _accept_profile) or the one its bytes
 * name (_from_bytes). Every other session function follows its profile. */
typedef struct tacky_omemo_session tacky_omemo_session_t;

/* A one-time pre-key as the bundle publishes it. Ids are never 0. */
typedef struct tacky_omemo_prekey {
    uint32_t id;
    uint8_t key[32];
} tacky_omemo_prekey_t;

/* A new device: a fresh identity, signed pre-key and 100 pre-keys, into
 * `*out`. */
int tacky_omemo_store_new(tacky_omemo_store_t **out);

/* A store from what tacky_omemo_store_to_bytes gave, into `*out`;
 * TACKY_OMEMO_E_ENCODING for anything else. A store written before OMEMO 2
 * (2026-10-10) reads as it was and gains OMEMO 2's signature over its
 * signed pre-key here, which takes randomness (TACKY_OMEMO_E_RANDOM); persist
 * it again. */
int tacky_omemo_store_from_bytes(const uint8_t *data, size_t len,
                                   tacky_omemo_store_t **out);

/* The store as bytes to keep, by the out_cap convention. The secrets are in
 * them: they are stored as the keys they are. */
int tacky_omemo_store_to_bytes(const tacky_omemo_store_t *store,
                                 uint8_t *out, size_t out_cap, size_t *out_len);

void tacky_omemo_store_free(tacky_omemo_store_t *store);

/* The identity public key: raw, without the 0x05 the bundle's XML carries.
 * OMEMO 0.3's (the X25519 key). */
int tacky_omemo_store_identity(const tacky_omemo_store_t *store,
                                 uint8_t out[32]);

/* The identity public key in `profile`'s encoding: for OMEMO 2 the Ed25519
 * key its bundles publish as <ik>, the same identity as the X25519 one
 * through the birational map, its sign bit 0 (XEdDSA). */
int tacky_omemo_store_identity_profile(int profile,
                                         const tacky_omemo_store_t *store,
                                         uint8_t out[32]);

/* The bundle to publish, but for the identity: the signed pre-key's id,
 * public key and signature, and the one-time pre-keys by the out_cap
 * convention (counted in entries, at most 100). Keys are raw, as above; the
 * signature is over the key with its 0x05, as every OMEMO 0.3 client signs.
 * The signed pre-key is written only when the list is. OMEMO 0.3's. */
int tacky_omemo_store_bundle(const tacky_omemo_store_t *store,
                               uint32_t *signed_prekey_id,
                               uint8_t signed_prekey[32],
                               uint8_t signature[64],
                               tacky_omemo_prekey_t *prekeys,
                               size_t prekeys_cap, size_t *prekeys_len);

/* tacky_omemo_store_bundle under `profile`: the same keys and ids, the
 * signature as that profile makes it (OMEMO 2: Ed25519 by the identity's
 * Ed25519 form over the raw 32 bytes, no 0x05). */
int tacky_omemo_store_bundle_profile(int profile,
                                       const tacky_omemo_store_t *store,
                                       uint32_t *signed_prekey_id,
                                       uint8_t signed_prekey[32],
                                       uint8_t signature[64],
                                       tacky_omemo_prekey_t *prekeys,
                                       size_t prekeys_cap, size_t *prekeys_len);

/* Generate pre-keys until there are 100 again, after pre-key messages
 * consumed some; how many were made goes to `*made` (republish the bundle
 * when it is not 0). Ids are never reused. On TACKY_OMEMO_E_RANDOM the
 * store keeps the ones made so far. */
int tacky_omemo_store_refill_prekeys(tacky_omemo_store_t *store, size_t *made);

/* A new signed pre-key; the current one is kept as the previous, for
 * pre-key messages made against the bundle before, and the one before that
 * is forgotten. */
int tacky_omemo_store_rotate_signed_prekey(tacky_omemo_store_t *store);

/* Forget the previous signed pre-key (and what the store noted against it)
 * once pre-key messages made against the bundle before the last rotation
 * have had time to arrive: its secret then lives for that window rather
 * than until the next rotation. `*forgotten` is 1 when there was one, else
 * 0. Pre-key messages naming it are TACKY_OMEMO_E_PREKEY from then on. */
int tacky_omemo_store_forget_previous_signed_prekey(tacky_omemo_store_t *store,
                                                    int *forgotten);

/* Hold the one-time pre-keys key exchanges use from now on (`on` 1), or
 * stop holding and wipe every one held (`on` 0). A used pre-key leaves the
 * bundle either way; held, its secret stays for another sender's key
 * exchange against the same bundle (XEP-0384 §6: postponed deletion while
 * the archive's catch-up is read), one key exchange per base key (another
 * of the same base key is TACKY_OMEMO_E_STATE), at most 100, the oldest
 * wiped first. The held ones and the holding are kept in the store's
 * bytes: a store read back holds as the one it was made from did.
 * `*held` is how many are held after the call, `*changed` 1 when the
 * record changed (persist the store). Since 1.3.0-beta6. */
int tacky_omemo_store_hold_spent_prekeys(tacky_omemo_store_t *store, int on,
                                         size_t *held, int *changed);

/* The ids of the spent one-time pre-keys held, oldest first, for a host
 * that gives each its own deadline: `*out_len` their count, the ids in
 * `out` when `out_cap` holds them, else TACKY_OMEMO_E_LENGTH with only the
 * count written (at most 100). Since 1.3.0. */
int tacky_omemo_store_spent_prekeys(const tacky_omemo_store_t *store,
                                    uint32_t *out, size_t out_cap,
                                    size_t *out_len);

/* Wipe the held spent pre-key `id`, its own hold over; the others stay
 * held, and the holding is unchanged. `*wiped` 1 when there was one
 * (persist the store), else 0. Since 1.3.0. */
int tacky_omemo_store_wipe_spent_prekey(tacky_omemo_store_t *store,
                                        uint32_t id, int *wiped);

/* The fingerprint of a raw identity key, as clients show it: 64 lowercase
 * hex digits, not NUL-terminated. Either profile's key: the hex of its 32
 * bytes (an OMEMO 2 key's fingerprint is the Ed25519 key's hex). */
int tacky_omemo_fingerprint(const uint8_t identity[32], char out[64]);

/* Sign `message` with the store's identity key, as the signed pre-key is
 * signed (XEdDSA, libsignal's form): for what the host signs as this device
 * beyond the ratchet, XEP-0384's Sig(IK, data). A message of 33 bytes
 * beginning 0x05, or of 32 bytes, is a key as one profile or the other
 * encodes it, whose signature would vouch for it as a signed pre-key of
 * ours (a signature of either profile verifies as the other's):
 * TACKY_OMEMO_E_ENCODING. OMEMO 0.3's form. */
int tacky_omemo_store_sign(const tacky_omemo_store_t *store,
                             const uint8_t *message, size_t len,
                             uint8_t signature[64]);

/* tacky_omemo_store_sign in `profile`'s form (OMEMO 2: Ed25519 under the
 * identity's Ed25519 form), the same refusals. */
int tacky_omemo_store_sign_profile(int profile,
                                     const tacky_omemo_store_t *store,
                                     const uint8_t *message, size_t len,
                                     uint8_t signature[64]);

/* Check a signature tacky_omemo_store_sign (or any OMEMO 0.3 client) made
 * over `message` under a raw identity key: 0 when it verifies,
 * TACKY_OMEMO_E_CRYPTO when it does not, TACKY_OMEMO_E_ENCODING when
 * the key is not a point or is one of small order. */
int tacky_omemo_verify(const uint8_t identity[32],
                         const uint8_t *message, size_t len,
                         const uint8_t signature[64]);

/* tacky_omemo_verify under an identity key in `profile`'s encoding (OMEMO 2:
 * Ed25519 verification under the Ed25519 key, and failing that libsignal's
 * under its X25519 form, as libomemo-c verifies; the same codes). */
int tacky_omemo_verify_profile(int profile, const uint8_t identity[32],
                                 const uint8_t *message, size_t len,
                                 const uint8_t signature[64]);

/* An identity key in profile `from`'s encoding into profile `to`'s, so that
 * a device's two keys can be seen to be one identity: OMEMO 0.3 to 2 gives
 * the Ed25519 point with sign bit 0, OMEMO 2 to 0.3 the X25519 u (the sign
 * bit dropped). A peer's OMEMO 2 key may carry sign bit 1 (one made from an
 * Ed25519 seed), so compare two keys in the OMEMO 0.3 form. `from` equal
 * to `to` copies a valid key. TACKY_OMEMO_E_ENCODING when the key is not a
 * point, not reduced, or of small order. */
int tacky_omemo_identity_convert(int from, int to,
                                   const uint8_t identity[32], uint8_t out[32]);

/* Start a session with a peer device from its bundle, as the initiator, into
 * `*out`: its identity key, its signed pre-key's id, key and signature, and
 * one of its one-time pre-keys picked at random, or `prekey` NULL when the
 * bundle has none (`prekey_id` is then ignored; with a pre-key it is never
 * 0, TACKY_OMEMO_E_ENCODING). Keys raw. The signature is
 * verified under the identity: TACKY_OMEMO_E_CRYPTO when it does not.
 * Messages from the session are pre-key messages until the peer answers.
 * An OMEMO 0.3 session. */
int tacky_omemo_session_initiate(const tacky_omemo_store_t *store,
                                   const uint8_t identity[32],
                                   uint32_t signed_prekey_id,
                                   const uint8_t signed_prekey[32],
                                   const uint8_t signature[64],
                                   uint32_t prekey_id, const uint8_t prekey[32],
                                   tacky_omemo_session_t **out);

/* tacky_omemo_session_initiate under `profile`, the identity and the
 * signature in that profile's forms (OMEMO 2: the bundle's Ed25519 <ik> and
 * its EdDSA signature over the raw signed pre-key). */
int tacky_omemo_session_initiate_profile(int profile,
                                           const tacky_omemo_store_t *store,
                                           const uint8_t identity[32],
                                           uint32_t signed_prekey_id,
                                           const uint8_t signed_prekey[32],
                                           const uint8_t signature[64],
                                           uint32_t prekey_id, const uint8_t prekey[32],
                                           tacky_omemo_session_t **out);

/* Start `session` over from the peer's bundle, as _initiate_profile would
 * under the session's profile, keeping the state it replaces as the
 * previous one (and letting the one before that go): a message the peer
 * still sends under the old state opens on it until the peer has taken the
 * new key exchange, which the session's next messages carry. For re-keying
 * a session on a refusal anyone can forge (TACKY_OMEMO_E_GAP,
 * TACKY_OMEMO_E_PREKEY) without losing one that works. Arguments and
 * statuses as for _initiate; TACKY_OMEMO_E_IDENTITY, with nothing changed,
 * when the bundle's identity is not the session's. Persist the session. */
int tacky_omemo_session_restart(tacky_omemo_session_t *session,
                                const tacky_omemo_store_t *store,
                                const uint8_t identity[32],
                                uint32_t signed_prekey_id,
                                const uint8_t signed_prekey[32],
                                const uint8_t signature[64],
                                uint32_t prekey_id, const uint8_t prekey[32]);

/* Start a session as the responder from a pre-key message (prekey='true')
 * from a device we have no session with, into `*out`; the key material it
 * carries goes to `key` by the out_cap convention, and the id of the
 * one-time pre-key it consumed from the store to `*used_prekey` (0 when it
 * used none, in which case the store notes its base key instead, so that
 * the same message is TACKY_OMEMO_E_STATE ever after). Persist the store,
 * refill it and republish the bundle. An OMEMO 0.3 pre-key message. */
int tacky_omemo_session_accept(tacky_omemo_store_t *store,
                                 const uint8_t *message, size_t len,
                                 tacky_omemo_session_t **out,
                                 uint8_t *key, size_t key_cap, size_t *key_len,
                                 uint32_t *used_prekey);

/* tacky_omemo_session_accept of `profile`'s pre-key message (OMEMO 2: an
 * OMEMOKeyExchange, the <key kex='true'>). */
int tacky_omemo_session_accept_profile(int profile,
                                         tacky_omemo_store_t *store,
                                         const uint8_t *message, size_t len,
                                         tacky_omemo_session_t **out,
                                         uint8_t *key, size_t key_cap, size_t *key_len,
                                         uint32_t *used_prekey);

/* Wrap `key` (a payload's key material, or nothing for a heartbeat) for the
 * peer: the bytes of the <key> element by the out_cap convention, and in
 * `*prekey` 1 when they are a pre-key message (prekey='true'; OMEMO 2's
 * kex='true'), else 0. XEP-0384 0.8 has an OMEMO 2 empty message wrap 32
 * zero bytes; what is wrapped is the caller's choice. */
int tacky_omemo_session_encrypt_key(tacky_omemo_session_t *session,
                                      const tacky_omemo_store_t *store,
                                      const uint8_t *key, size_t key_len,
                                      uint8_t *out, size_t out_cap, size_t *out_len,
                                      int *prekey);

/* Unwrap a <key> element's bytes, a pre-key message when `prekey` is not 0:
 * the key material by the out_cap convention, empty for our heartbeats
 * (other clients' carry material: a heartbeat is known by its missing
 * <payload>). A pre-key message the session was accepted from is taken as
 * a repeat; one with another base key is the peer starting over, and the
 * session is accepted from it anew, the state it replaces kept as the
 * previous one: a message the current state refuses is tried on it, which
 * is how two devices that initiated at once converge. A pre-key message
 * whose key exchange was accepted before and is no longer either state's
 * is a replay, TACKY_OMEMO_E_STATE, as is a message unwrapped before; one
 * that would restart the session under another identity key is
 * TACKY_OMEMO_E_IDENTITY, with nothing changed; a message too far ahead is
 * TACKY_OMEMO_E_GAP, and a pre-key message naming a pre-key the store no
 * longer has TACKY_OMEMO_E_PREKEY. `*used_prekey` is as for _accept. */
int tacky_omemo_session_decrypt_key(tacky_omemo_session_t *session,
                                      tacky_omemo_store_t *store,
                                      const uint8_t *message, size_t len,
                                      int prekey,
                                      uint8_t *key, size_t key_cap, size_t *key_len,
                                      uint32_t *used_prekey);

/* What tacky_omemo_session_decrypt_key of `message` would cost the session,
 * into `*out`, with nothing derived, checked or changed: the header alone
 * is read (a forged one reads as whatever it claims). `derive` is how many
 * message keys the unwrap would derive ahead of the message and keep for
 * the messages before it (the chain's counters up to its own, and for a
 * ratchet step the rest of the chain it leaves; 0 for a key kept already
 * or a message behind the chain); `fits` 1 when the keys kept after the
 * unwrap all fit the session's limit (else the oldest are dropped, which
 * are the keys of the messages still to come in order); `step` 1 for a
 * ratchet step; `fresh` 1 for a key exchange with a new base key, which
 * accepts the session anew and lets the state before the previous one go.
 * For a host reading an archive newest first: whether to unwrap now, out
 * of order, or to wait for the message's turn. A pre-key message is judged
 * on the state its base key was accepted by, a ratchet message on the
 * current state only. TACKY_OMEMO_E_GAP as the unwrap would say,
 * TACKY_OMEMO_E_STATE for a replayed key exchange, TACKY_OMEMO_E_ENCODING
 * for what is no message. */
typedef struct tacky_omemo_lookahead {
    uint32_t derive;
    int fits;
    int step;
    int fresh;
} tacky_omemo_lookahead_t;

int tacky_omemo_session_lookahead(const tacky_omemo_session_t *session,
                                    const uint8_t *message, size_t len,
                                    int prekey,
                                    tacky_omemo_lookahead_t *out);

/* tacky_omemo_session_lookahead of `profile`'s pre-key message with no
 * session to judge it on: accepted anew (tacky_omemo_session_accept_profile),
 * `fresh` 1, `derive` the message's counter. TACKY_OMEMO_E_ENCODING when the
 * bytes are not such a pre-key message. */
int tacky_omemo_prekey_message_lookahead_profile(int profile,
                                                 const uint8_t *message, size_t len,
                                                 tacky_omemo_lookahead_t *out);

/* The identity key a pre-key message claims, raw, into `out`, without
 * verifying anything: for a caller told TACKY_OMEMO_E_IDENTITY to record
 * the key the device now claims. TACKY_OMEMO_E_ENCODING when the bytes are
 * not a pre-key message. OMEMO 0.3's. */
int tacky_omemo_prekey_message_identity(const uint8_t *message, size_t len,
                                        uint8_t out[32]);

/* tacky_omemo_prekey_message_identity for `profile`'s pre-key message, the
 * key in that profile's encoding. */
int tacky_omemo_prekey_message_identity_profile(int profile,
                                                const uint8_t *message, size_t len,
                                                uint8_t out[32]);

/* The session's profile, TACKY_OMEMO_PROFILE_*, into `*out`. */
int tacky_omemo_session_profile(const tacky_omemo_session_t *session, int *out);

/* 1 when a message of the peer's current ratchet key was the first of that
 * key with a counter of 53 (XEP-0384 6, once per ratchet key) and the session
 * has wrapped nothing since: send the peer a heartbeat, an empty encrypt_key
 * in a message without <payload>. 0 otherwise, and for NULL. */
int tacky_omemo_session_wants_heartbeat(const tacky_omemo_session_t *session);

/* 1 when the session was started over (_restart) and the peer has not yet
 * answered the new key exchange, so the state before is still the previous
 * one; 0 otherwise, and for NULL. A second restart now would let that state
 * go while the peer may still send under it: send the session's next
 * message instead, which carries the key exchange again. */
int tacky_omemo_session_restart_pending(const tacky_omemo_session_t *session);

/* The peer's identity key, raw, for trust and the fingerprint, in the
 * session's profile's encoding (OMEMO 2: the Ed25519 key as the peer
 * published it). */
int tacky_omemo_session_remote_identity(const tacky_omemo_session_t *session,
                                          uint8_t out[32]);

/* The session as bytes to keep, by the out_cap convention; secrets in them,
 * as in the store's. */
int tacky_omemo_session_to_bytes(const tacky_omemo_session_t *session,
                                   uint8_t *out, size_t out_cap, size_t *out_len);

/* A session from what tacky_omemo_session_to_bytes gave, into `*out`, of
 * any version it has written (a record from before 2026-10-07 is read and
 * written back in the current form), of either profile, which the record
 * names; TACKY_OMEMO_E_ENCODING for anything else, a record of a version
 * or profile to come included. */
int tacky_omemo_session_from_bytes(const uint8_t *data, size_t len,
                                     tacky_omemo_session_t **out);

void tacky_omemo_session_free(tacky_omemo_session_t *session);

/* Seal a message body for <payload>: AES-128-GCM under a fresh key and IV.
 * The ciphertext, as long as the plaintext, by the out_cap convention; the
 * IV for <iv>; and the 32 bytes of key material (key and tag) to wrap for
 * every device with tacky_omemo_session_encrypt_key. */
int tacky_omemo_payload_seal(const uint8_t *plaintext, size_t len,
                               uint8_t iv[12], uint8_t key_material[32],
                               uint8_t *out, size_t out_cap, size_t *out_len);

/* Open a <payload> with the key material a session unwrapped: 32 bytes (key
 * and tag), or 16 (the key alone, the tag then the ciphertext's last 16
 * bytes, from clients before 2018), and an IV of 12 bytes or 16. The
 * plaintext by the out_cap convention; TACKY_OMEMO_E_ENCODING for other
 * lengths, TACKY_OMEMO_E_CRYPTO when the tag does not verify. */
int tacky_omemo_payload_open(const uint8_t *key_material, size_t key_len,
                               const uint8_t *iv, size_t iv_len,
                               const uint8_t *ciphertext, size_t len,
                               uint8_t *out, size_t out_cap, size_t *out_len);

/* Seal an OMEMO 2 payload (the SCE envelope) for <payload>: a fresh 32-byte
 * key through HKDF-SHA-256 (salt 32 zero bytes, info "OMEMO Payload") into
 * an AES-256 key, an HMAC key and the IV; AES-256-CBC with PKCS #7; the
 * HMAC-SHA-256 over the ciphertext cut to 16 bytes. The ciphertext (the
 * plaintext rounded up to the next whole block) by the out_cap convention,
 * and the 48 bytes of key material (key and MAC) to wrap for every device.
 * No IV travels. */
int tacky_omemo_payload_seal_v2(const uint8_t *plaintext, size_t len,
                                  uint8_t key_material[48],
                                  uint8_t *out, size_t out_cap, size_t *out_len);

/* Open an OMEMO 2 <payload> with the 48 bytes of key material a session
 * unwrapped, the MAC checked first. The plaintext by the out_cap
 * convention; TACKY_OMEMO_E_ENCODING for key material of another length or
 * a ciphertext that is not whole blocks, TACKY_OMEMO_E_CRYPTO when the MAC
 * (or the padding under it) does not verify. */
int tacky_omemo_payload_open_v2(const uint8_t *key_material, size_t key_len,
                                  const uint8_t *ciphertext, size_t len,
                                  uint8_t *out, size_t out_cap, size_t *out_len);

/* ---- PQ-OMEMO2 (urn:monocles:omemo-pq:1, proto-XEP OMEMO-PQXDH 0.0.15) ----
 *
 * libsignal's protocol version 4 (PQXDH with ML-KEM-1024, SPQR) under a
 * hybrid identity (ML-DSA-87 beside the store's one X25519 identity), the
 * transcripts of the proto-XEP's §4.9 and its KMAC256 / AES-256-GCM payload
 * with a key commitment (§5.4, §5.5). Every function below exists in every
 * build; one without the profile (tacky-omemo built without its feature
 * `pq`) answers TACKY_OMEMO_E_ENCODING from each and 0 from
 * tacky_omemo_has_pq, and takes no TACKY_OMEMO_PROFILE_PQ anywhere.
 *
 * Under TACKY_OMEMO_PROFILE_PQ the functions above that take a profile
 * behave as for TACKY_OMEMO_PROFILE_LEGACY where the identity is concerned
 * (_identity_profile, _sign_profile, _verify_profile, _identity_convert,
 * _bundle_profile's EC part: the X25519 key, libsignal's XEdDSA);
 * _session_initiate_profile is TACKY_OMEMO_E_ENCODING (a session starts from
 * the whole bundle, _session_initiate_pq), _session_accept_profile accepts a
 * PreKeySignalMessage of version 4, _prekey_message_identity_profile and
 * _prekey_message_lookahead_profile read one. The session functions follow a
 * PQ-OMEMO2 session's profile: _encrypt_key wraps the 32-byte message key
 * (TACKY_OMEMO_E_STALE as above, by the system clock), _decrypt_key unwraps,
 * _session_restart is TACKY_OMEMO_E_ENCODING (_session_restart_pq),
 * _session_profile answers 3. */

#define TACKY_OMEMO_KEM_KEY_LEN      1569 /* 0x0A tag and the ML-KEM-1024 key */
#define TACKY_OMEMO_PQ_IDENTITY_LEN  2592 /* an ML-DSA-87 public key */
#define TACKY_OMEMO_PQ_SIGNATURE_LEN 4627 /* an ML-DSA-87 signature */

/* A KEM pre-key as a bundle lists it: <kem-spk id> or <kem-pk id>, the key
 * with its tag (any tag but 0x0A is TACKY_OMEMO_E_ENCODING wherever one is
 * taken), and the identity's XEdDSA signature over those 1569 bytes. */
typedef struct tacky_omemo_kem_prekey {
    uint32_t id;
    uint8_t key[TACKY_OMEMO_KEM_KEY_LEN];
    uint8_t signature[64];
} tacky_omemo_kem_prekey_t;

/* A bundle's fixed part; its one-time EC pre-keys (tacky_omemo_prekey_t)
 * and one-time KEM pre-keys travel beside it as arrays, the KEM ones in the
 * <bundle>'s document order, which the KEM binding hashes. */
typedef struct tacky_omemo_pq_bundle {
    uint8_t identity[32];                  /* <ik> */
    uint32_t signed_prekey_id;             /* <spk id> */
    uint8_t signed_prekey[32];             /* <spk> */
    uint8_t signature[64];                 /* <spks>: XEdDSA over 0x05 || spk */
    tacky_omemo_kem_prekey_t kem_signed_prekey; /* <kem-spk>, <kem-spks> */
    uint8_t pq_identity[TACKY_OMEMO_PQ_IDENTITY_LEN];   /* <pq-ik> */
    uint8_t pq_signature[TACKY_OMEMO_PQ_SIGNATURE_LEN]; /* <pq-sig> */
    uint8_t identity_signature[64];        /* <ik-sig> */
} tacky_omemo_pq_bundle_t;

/* A <key kex='true'> of a header, for the handshake transcript (§4.9.7):
 * the <keys jid> as written with only a resource removed (UTF-8; the crate
 * lower-cases it), the rid, the decoded <key>. */
typedef struct tacky_omemo_kex_entry {
    const char *jid;
    size_t jid_len;
    uint32_t rid;
    const uint8_t *message;
    size_t message_len;
} tacky_omemo_kex_entry_t;

/* A KEM key of any bytes, for tacky_omemo_pq_kem_binding. */
typedef struct tacky_omemo_kem_entry {
    uint32_t id;
    const uint8_t *key;
    size_t len;
} tacky_omemo_kem_entry_t;

/* 1 when this build has PQ-OMEMO2, else 0. */
int tacky_omemo_has_pq(void);

/* The ML-DSA-87 identity's public key (<pq-ik>). TACKY_OMEMO_E_STATE when
 * the store has no PQ-OMEMO2 keys (kept before the profile was built:
 * tacky_omemo_store_refill_kem_prekeys makes them). */
int tacky_omemo_store_pq_identity(const tacky_omemo_store_t *store,
                                    uint8_t out[TACKY_OMEMO_PQ_IDENTITY_LEN]);

/* The bundle to publish: `out` (the EC part OMEMO 0.3's, the same keys and
 * signature), the one-time EC pre-keys into `prekeys` and the one-time KEM
 * pre-keys into `kem_prekeys`, each by the out_cap convention (both counts
 * written whenever either does not fit, then TACKY_OMEMO_E_LENGTH), and the
 * two signatures over the v4 transcript of exactly this bundle, made afresh
 * at every call. TACKY_OMEMO_E_STATE without PQ keys. */
int tacky_omemo_store_pq_bundle(const tacky_omemo_store_t *store,
                                  tacky_omemo_pq_bundle_t *out,
                                  tacky_omemo_prekey_t *prekeys, size_t prekeys_cap,
                                  size_t *prekeys_len,
                                  tacky_omemo_kem_prekey_t *kem_prekeys, size_t kem_cap,
                                  size_t *kem_len);

/* Top the one-time KEM pre-keys up to 32 once fewer than 24 are left
 * (§4.5.1), `*made` how many; a store without PQ keys gets them all (and
 * `*made` 32). Republish and persist when it is not 0. */
int tacky_omemo_store_refill_kem_prekeys(tacky_omemo_store_t *store, size_t *made);

/* A new KEM signed pre-key; the current one is retired at `now` (the
 * host's seconds) and kept until pruned, so key exchanges made against an
 * older bundle still open. TACKY_OMEMO_E_STATE without PQ keys. Persist. */
int tacky_omemo_store_rotate_kem_signed_prekey(tacky_omemo_store_t *store, uint64_t now);

/* Wipe the KEM signed pre-keys retired before `before`, with their
 * last-resort tuples (§6.4); `*pruned` how many keys. Persist when not 0. */
int tacky_omemo_store_prune_kem_prekeys(tacky_omemo_store_t *store, uint64_t before,
                                          size_t *pruned);

/* The hybrid fingerprint (§4.9.3) of an identity and an ML-DSA-87 key: 128
 * lowercase hex digits, not NUL-terminated. */
int tacky_omemo_pq_fingerprint(const uint8_t identity[32],
                                 const uint8_t pq_identity[TACKY_OMEMO_PQ_IDENTITY_LEN],
                                 char out[128]);

/* The KEM binding (§4.9.1) over the keys as given, any bytes. */
int tacky_omemo_pq_kem_binding(uint32_t signed_id, const uint8_t *signed_key,
                                 size_t signed_len,
                                 const tacky_omemo_kem_entry_t *one_time, size_t n,
                                 uint8_t out[64]);

/* Every check of a peer's bundle (§4.4.1, §4.9.2): the EC signed pre-key's
 * signature, the KEM signed pre-key's and each one-time KEM pre-key's, and
 * both signatures over the v4 transcript with the KEM binding over all of
 * `kem_prekeys` in their order. 0 when all verify, TACKY_OMEMO_E_CRYPTO
 * when any does not, TACKY_OMEMO_E_ENCODING for a KEM key whose tag is not
 * 0x0A. */
int tacky_omemo_pq_bundle_verify(const tacky_omemo_pq_bundle_t *bundle,
                                   const tacky_omemo_kem_prekey_t *kem_prekeys, size_t n);

/* The <pq-auth> of a header with a key exchange (§4.9.7): both identities'
 * signatures over the handshake transcript of our bare JID `sender`
 * (UTF-8), our device id `sid` and every <key kex='true'> of the header.
 * TACKY_OMEMO_E_STATE without PQ keys, TACKY_OMEMO_E_ENCODING for a JID
 * that is not UTF-8. */
int tacky_omemo_pq_kex_auth_sign(const tacky_omemo_store_t *store,
                                   const char *sender, size_t sender_len, uint32_t sid,
                                   const tacky_omemo_kex_entry_t *entries, size_t n,
                                   uint8_t pq_identity[TACKY_OMEMO_PQ_IDENTITY_LEN],
                                   uint8_t pq_signature[TACKY_OMEMO_PQ_SIGNATURE_LEN],
                                   uint8_t identity_signature[64]);

/* Verify a <pq-auth>: 0 when both signatures verify over the transcript of
 * the sender's bare JID, the <header sid>, the identity its pre-key message
 * names and the header's key exchanges, TACKY_OMEMO_E_CRYPTO when either
 * does not. Call it, and pin the ML-DSA key, before the key exchange is
 * unwrapped. */
int tacky_omemo_pq_kex_auth_verify(const char *sender, size_t sender_len, uint32_t sid,
                                     const uint8_t identity[32],
                                     const uint8_t pq_identity[TACKY_OMEMO_PQ_IDENTITY_LEN],
                                     const uint8_t pq_signature[TACKY_OMEMO_PQ_SIGNATURE_LEN],
                                     const uint8_t identity_signature[64],
                                     const tacky_omemo_kex_entry_t *entries, size_t n);

/* A session started from a peer's whole bundle (libsignal's
 * process_prekey_bundle with the hybrid identity) into `*out`: every check
 * of tacky_omemo_pq_bundle_verify again (TACKY_OMEMO_E_CRYPTO,
 * TACKY_OMEMO_E_ENCODING), then PQXDH. `prekey_id` the one-time EC pre-key
 * picked at random from `prekeys`, 0 for none; `kem_prekey_id` the one-time
 * KEM pre-key picked at random from `kem_prekeys`, 0 for the KEM signed
 * pre-key (the last resort); an id not in the arrays is
 * TACKY_OMEMO_E_ENCODING. `registration` our device id (what monocles sends
 * as the registration id), `now` the host's seconds. */
int tacky_omemo_session_initiate_pq(const tacky_omemo_store_t *store,
                                      const tacky_omemo_pq_bundle_t *bundle,
                                      const tacky_omemo_prekey_t *prekeys, size_t prekeys_len,
                                      const tacky_omemo_kem_prekey_t *kem_prekeys, size_t kem_len,
                                      uint32_t prekey_id, uint32_t kem_prekey_id,
                                      uint32_t registration, uint64_t now,
                                      tacky_omemo_session_t **out);

/* A PQ-OMEMO2 session started over in place from the peer's bundle, as
 * _initiate_pq (its registration kept), the state it replaces archived.
 * TACKY_OMEMO_E_IDENTITY when the bundle's identity is not the session's,
 * TACKY_OMEMO_E_ENCODING for a session of another profile. */
int tacky_omemo_session_restart_pq(tacky_omemo_session_t *session,
                                     const tacky_omemo_store_t *store,
                                     const tacky_omemo_pq_bundle_t *bundle,
                                     const tacky_omemo_prekey_t *prekeys, size_t prekeys_len,
                                     const tacky_omemo_kem_prekey_t *kem_prekeys, size_t kem_len,
                                     uint32_t prekey_id, uint32_t kem_prekey_id, uint64_t now);

/* tacky_omemo_session_accept_profile, and `*used_kem_prekey` the one-time
 * KEM pre-key a PQ-OMEMO2 key exchange consumed: 0 for one against the KEM
 * signed pre-key (its last-resort tuple recorded, the same one again
 * TACKY_OMEMO_E_STATE) and under the other profiles. */
int tacky_omemo_session_accept_kem(int profile, tacky_omemo_store_t *store,
                                     const uint8_t *message, size_t len,
                                     tacky_omemo_session_t **out,
                                     uint8_t *key, size_t key_cap, size_t *key_len,
                                     uint32_t *used_prekey, uint32_t *used_kem_prekey);

/* tacky_omemo_session_decrypt_key, and `*used_kem_prekey` as above. Under
 * PQ-OMEMO2 a key exchange naming a state we started is TACKY_OMEMO_E_STATE
 * with nothing changed (§4.4.2 step 4). */
int tacky_omemo_session_decrypt_key_kem(tacky_omemo_session_t *session,
                                          tacky_omemo_store_t *store,
                                          const uint8_t *message, size_t len, int prekey,
                                          uint8_t *key, size_t key_cap, size_t *key_len,
                                          uint32_t *used_prekey, uint32_t *used_kem_prekey);

/* Seal a PQ-OMEMO2 payload (the SCE envelope) under a fresh 32-byte message
 * key: KMAC256 of it over the binding "OMEMO2" 0 sender 0 recipient 0
 * u32_be(sid) into the AES-256-GCM key and IV, the binding the AAD. The GCM
 * ciphertext with its tag by the out_cap convention, the key to wrap for
 * every device into `key`, the key commitment (<commit>) into `commit`.
 * The JIDs are UTF-8 bare JIDs, used as given. */
int tacky_omemo_payload_seal_pq(const uint8_t *plaintext, size_t len,
                                  const char *sender, size_t sender_len,
                                  const char *recipient, size_t recipient_len,
                                  uint32_t sid, uint8_t key[32], uint8_t commit[64],
                                  uint8_t *out, size_t out_cap, size_t *out_len);

/* Open a PQ-OMEMO2 payload: the commitment is compared first, in constant
 * time (TACKY_OMEMO_E_CRYPTO, nothing decrypted), then the tag
 * (TACKY_OMEMO_E_CRYPTO). TACKY_OMEMO_E_ENCODING for a key of another length
 * than 32 or a commitment of another than 64. */
int tacky_omemo_payload_open_pq(const uint8_t *key, size_t key_len,
                                  const uint8_t *commit, size_t commit_len,
                                  const uint8_t *ciphertext, size_t len,
                                  const char *sender, size_t sender_len,
                                  const char *recipient, size_t recipient_len,
                                  uint32_t sid,
                                  uint8_t *out, size_t out_cap, size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_OMEMO_H */
