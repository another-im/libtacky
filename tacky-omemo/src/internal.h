/* Shared between the translation units. Not installed. */
#ifndef AO_INTERNAL_H
#define AO_INTERNAL_H

#include <stddef.h>
#include <stdint.h>

#include "tacky_omemo.h"

/* The key store behind a session context, for the account layer's own records. */
struct ao_store;
struct ao_store *ao_session_store(ao_session_ctx *c);

/* ---- account settings -----------------------------------------------------
 *
 * They live in the identity record's flag word.
 *
 *   AO_FLAG_NO_BLIND_TRUST       Blind trust is on by default, so it is stored
 *                                inverted: a zero flag word -- what every
 *                                account written before the field existed has
 *                                -- means the default.
 *   AO_FLAG_SESSIONS_BY_PROFILE  The session rows are keyed by profile
 *                                (`session/<legacy|v2>/<jid>/<dev>`). A store
 *                                without it was written when there was one
 *                                session per device, and restore_finish moves
 *                                its rows once (session.c, migrate_sessions).
 */
#define AO_FLAG_NO_BLIND_TRUST      1u
#define AO_FLAG_SESSIONS_BY_PROFILE 2u

/* ---- sessions per profile --------------------------------------------------
 *
 * A device that publishes both generations has two sessions with us: OMEMO 2
 * is libomemo-c's protocol version 4 (its own KDF info strings, protobuf
 * framing, XEdDSA signatures over the 32-byte key encodings), 0.3 is version
 * 3, and one ratchet cannot be both. The ratchet address of a session is
 * therefore "<tag>/<name>" -- "legacy/alice@example.com", "v2/alice@..." --
 * which is also what the session's record key is made of. A bare JID cannot
 * contain '/', so the tag never runs into the name. The identity callbacks
 * strip the tag again (store.c): a device has one identity key whichever
 * generation carried it, one pin and one trust decision.
 */

/** "legacy" or "v2": a session address's tag, and the Tcl binding's word. */
const char *ao_profile_tag(ao_profile p);

/** The ratchet address name for (profile, name): "<tag>/<name>". Caller frees. */
char *ao_session_address_name(ao_profile p, const char *name);

/** Drop the session with a device under one profile. 1 if there was one. */
int ao_session_drop(ao_session_ctx *c, ao_profile p, const char *jid, uint32_t device);

/**
 * Whether the session with (jid, device) under `p` is still in its key
 * exchange form naming one of the peer's one-time pre-keys: the sender's
 * side of a session the peer has not answered yet. 1 and the pre-key id the
 * exchange names (the id in the *peer's* store), 0 for a session past that
 * or one started without a one-time key, -1 when there is no session.
 */
int ao_session_pending_pre_key(ao_session_ctx *c, ao_profile p, const char *jid, uint32_t device,
                               uint32_t *pre_key_id);

/* ---- peer metadata --------------------------------------------------------
 *
 * Trust state and profile for one peer device, in the AO_REC_TRUST record. Both
 * layers touch it: the account owns trust, and the session records the profile
 * it learned when the ratchet was built. Read-modify-write, so neither clobbers
 * the other's field.
 */
#include "record.h"

/** Current metadata, or an all-zero record (undecided, unknown profile). */
void ao_peer_meta_get(const ao_session_ctx *c, const char *jid, uint32_t device,
                      ao_trust_rec *out);

/** Replace the metadata for one device. */
ao_status ao_peer_meta_set(ao_session_ctx *c, const char *jid, uint32_t device,
                           const ao_trust_rec *in);

/**
 * Record that a device was seen speaking `p` -- the last profile it spoke,
 * and, with `proof`, the sticky proven bit (a verified bundle, a decrypted
 * message). Leaves trust alone; writes nothing when nothing changes. Returns
 * 1 when the row changed.
 */
int ao_peer_mark_profile(ao_session_ctx *c, const char *jid, uint32_t device, ao_profile p,
                         int proof);

/**
 * Record a peer device's identity key (stored form, AO_IDENTITY_KEY_LEN bytes)
 * as the one on record, the way the ratchet does when it first builds a
 * session. For the account layer, which learns the key from a bundle before
 * any session exists and has to be able to show and pin it then.
 */
ao_status ao_session_record_peer_identity(ao_session_ctx *c, const char *jid, uint32_t device,
                                          const uint8_t *key, size_t len);

/**
 * Check a bundle's signed pre-key signature against its identity key, the
 * way ao_session_start() has the ratchet check it: the same point decoding,
 * the same serialisation of the signed pre-key. AO_OK when it verifies,
 * AO_E_CRYPTO when it does not, AO_E_PARSE for keys that do not decode or a
 * signature of the wrong length.
 */
ao_status ao_session_verify_bundle(ao_session_ctx *c, const ao_bundle *bundle);

/* ---- primitives shared by the layers -------------------------------------- */

/** HKDF-SHA-256 with a zero salt, `out_len` bytes of output. */
ao_status ao_hkdf_sha256(const uint8_t *ikm, size_t ikm_len,
                         const uint8_t *info, size_t info_len,
                         uint8_t *out, size_t out_len);

#endif
