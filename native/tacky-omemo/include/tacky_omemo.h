/* tacky-omemo -- OMEMO for XMPP, both deployed generations.
 *
 *   AO_PROFILE_LEGACY  eu.siacs.conversations.axolotl   (OMEMO 0.3)
 *   AO_PROFILE_V2      urn:xmpp:omemo:2                 (OMEMO 2)
 *
 * Both are in the wild. Conversations and Gajim still speak 0.3; newer clients
 * speak :2. A client implementing only one is invisible to half the network,
 * so every call here takes the profile explicitly rather than assuming one.
 *
 * The ratchet is libomemo-c (libsignal-protocol-c), which is what makes
 * messages readable by other clients. Everything else -- wire format, profile
 * dispatch, the payload envelope, trust, device and bundle bookkeeping -- lives
 * here.
 *
 * The library is split in two layers:
 *
 *   ao_session_ctx  the ratchet and the key store: one identity, its pre-keys,
 *                   and a session per peer device. Mechanism only.
 *   ao_account      one XMPP account's OMEMO: trust, device lists, bundles,
 *                   whole-message encrypt and decrypt, key rotation, healing.
 *                   Policy. Built on ao_session_ctx; most hosts use only this.
 *
 * What is *not* here is XMPP: fetching a bundle, publishing a device list,
 * putting <encrypted/> into a <message/>. The account tells the host what it
 * needs (which bundles are missing, whether the bundle must be republished)
 * and the host does the network round trip.
 *
 * License: GPL-3.0, following libomemo-c.
 */
#ifndef TACKY_OMEMO_H
#define TACKY_OMEMO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---- profiles ----------------------------------------------------------- */

typedef enum ao_profile {
    AO_PROFILE_LEGACY = 1,
    AO_PROFILE_V2 = 2,
} ao_profile;

/** Element namespace for a profile. */
const char *ao_profile_namespace(ao_profile p);
/** PEP node carrying the device list. */
const char *ao_profile_devices_node(ao_profile p);
/** PEP node carrying a bundle. Legacy uses one node per device, hence the id. */
int ao_profile_bundles_node(ao_profile p, uint32_t device_id, char *out, size_t cap);
/** Recognise a namespace. Returns 0 if it is not an OMEMO namespace. */
ao_profile ao_profile_from_namespace(const char *ns);

/** A profile as a bit, for the sets of profiles a device speaks. */
#define AO_PROFILE_BIT(p) (1u << ((unsigned)(p) - 1u))

/* ---- status ------------------------------------------------------------- */

typedef enum ao_status {
    AO_OK = 0,
    AO_E_ARG,           /**< caller passed something impossible */
    AO_E_PARSE,         /**< malformed input: not the shape the call expects */
    AO_E_RANGE,         /**< a value outside what the profile allows */
    AO_E_NOMEM,
    AO_E_CRYPTO,        /**< ratchet or cipher refused */
    AO_E_NO_SESSION,    /**< no session with that device yet */
    AO_E_UNTRUSTED,     /**< identity key changed, or device is not trusted */
    AO_E_DUPLICATE,     /**< this message was already decrypted once */
    AO_E_NOT_READY,     /**< missing device lists or bundles; fetch and retry */
    AO_E_NO_RECIPIENTS, /**< nothing to encrypt to, and fetching will not help */
    AO_E_NOT_FOR_US,    /**< the message carries no key for this device */
    AO_E_THROTTLED,     /**< rate limit; try again later */
    AO_E_NO_PREKEYS,    /**< a well-formed bundle with no one-time pre-keys */
    AO_E_PAYLOAD,       /**< the key opened, the payload did not authenticate:
                         *   the message was altered, the session is fine */
} ao_status;

const char *ao_status_str(ao_status s);

/* ---- limits ------------------------------------------------------------- */

/* Device ids are 0 < id <= 2^31-1. Zero is not a device and the top bit is
 * reserved; accepting either lets a peer address a device that cannot exist. */
#define AO_DEVICE_ID_MAX 0x7fffffffU
/* Bounds every length taken from the wire, so a hostile <payload/> cannot make
 * us allocate on its say-so; also the bound on a stored record's name (a JID)
 * and on the key fields of the identity record. */
#define AO_FIELD_MAX (1u << 20)
/* Bounds the data of a stored record (a session, a pre-key, a peer identity,
 * a trust row), as the store journals it and as restore reads it back. Kept
 * apart from AO_FIELD_MAX because a session record is not wire input and
 * legitimately grows past 1 MiB: libomemo-c keeps up to 40 archived states,
 * each with up to 5 receiver chains of up to 2000 skipped message keys, and a
 * peer decides how many keys it makes us skip. A record past this bound is
 * refused by the store and the previous one stays (AO_E_NOMEM to the call
 * that produced it). */
#define AO_RECORD_MAX (64u << 20)

/* ---- device list -------------------------------------------------------- */

typedef struct ao_device_list {
    ao_profile profile;
    uint32_t *devices;
    size_t count;
} ao_device_list;

void ao_device_list_free(ao_device_list *l);

/* ---- bundle ------------------------------------------------------------- */

typedef struct ao_prekey {
    uint32_t id;
    uint8_t *key;
    size_t key_len;
} ao_prekey;

/* Keys are the bytes the element carried, with no re-encoding by the host.
 * What this library exports is each profile's own form. Legacy: every key in
 * the 33-byte form -- a 0x05 type byte then the Curve25519 point -- and the
 * signature over the signed pre-key in that form. :2 (XEP-0384 0.8+): the
 * identity key as its 32-byte Ed25519 point, the signed pre-key and the
 * pre-keys as bare 32-byte Curve25519 points, and the signature (XEdDSA)
 * over those 32 bytes. What arrives is read the same way, and a :2 key of 33
 * bytes with the type byte, which some clients publish, is taken as the
 * Curve25519 point it is. Pass through what was published; stripping or
 * re-adding the type byte in the host breaks both cases. */
typedef struct ao_bundle {
    ao_profile profile;
    uint8_t *identity_key;   size_t identity_key_len;
    uint8_t *signed_pre_key; size_t signed_pre_key_len;
    uint8_t *signature;      size_t signature_len;
    uint32_t signed_pre_key_id;
    ao_prekey *pre_keys;     size_t pre_key_count;
} ao_bundle;

void ao_bundle_free(ao_bundle *b);

/* ---- encrypted message -------------------------------------------------- */

typedef struct ao_key_entry {
    uint32_t recipient_device_id;
    int is_key_exchange;   /**< `prekey` in legacy, `kex` in :2 */
    char *jid;             /**< :2 groups keys by JID; NULL in legacy */
    uint8_t *data;
    size_t data_len;
} ao_key_entry;

typedef struct ao_encrypted {
    ao_profile profile;
    uint32_t sender_device_id;
    ao_key_entry *keys;  size_t key_count;
    /* Legacy only. OMEMO 2 derives the IV from the key material, so there is
     * no <iv/> on the wire and its absence is not an error. */
    uint8_t *iv;         size_t iv_len;
    /* Absent for a key-transport message, which exists only to establish or
     * heal a session and carries no body. */
    uint8_t *payload;    size_t payload_len;
} ao_encrypted;

void ao_encrypted_free(ao_encrypted *e);

/** The key addressed to `device_id`, or NULL if this message is not for it. */
const ao_key_entry *ao_encrypted_key_for(const ao_encrypted *e, uint32_t device_id);

/* ---- session ------------------------------------------------------------ */

/** One account's OMEMO state: identity, pre-keys and live sessions. */
typedef struct ao_session_ctx ao_session_ctx;

/**
 * Create a context and generate a fresh identity.
 *
 * `device_id` is this device's OMEMO id, published in the device list. Pass 0
 * to have one generated. `now` (unix seconds) stamps the signed pre-key so
 * rotation can be scheduled from it.
 */
ao_status ao_session_ctx_new(ao_session_ctx **out, uint32_t device_id,
                             unsigned pre_key_count, int64_t now);
void ao_session_ctx_free(ao_session_ctx *c);

/** This device's id. */
uint32_t ao_session_device_id(const ao_session_ctx *c);

/**
 * Export this device's bundle for publication, in the profile's encoding.
 *
 * The caller owns the result and frees it with ao_bundle_free().
 */
ao_status ao_session_bundle(ao_session_ctx *c, ao_profile p, ao_bundle *out);

/**
 * Start a session with a peer device from its published bundle.
 *
 * The bundle's profile decides the protocol version: OMEMO 2 is libomemo-c's
 * version 4 -- its own key agreement info strings, message framing and
 * signature encoding -- and legacy is version 3, and a device spoken to in
 * the wrong one cannot read a word. A device that speaks both has one session
 * per profile; they share its identity key, its pin and its trust.
 * `pre_key_index` selects which one-time pre-key to consume. An existing
 * session with the device under the bundle's profile is archived and
 * replaced, which is how healing works; the other profile's is not touched.
 *
 * Returns AO_E_UNTRUSTED if the bundle's identity key differs from the one
 * recorded for this device on first use.
 */
ao_status ao_session_start(ao_session_ctx *c, const char *peer_jid,
                           uint32_t peer_device_id, const ao_bundle *bundle,
                           size_t pre_key_index);

/** Whether a session exists with a peer device under profile `p`. */
int ao_session_exists(ao_session_ctx *c, ao_profile p, const char *peer_jid,
                      uint32_t peer_device_id);

/**
 * Wrap a message key for one recipient device, on the session of profile `p`.
 *
 * `*is_key_exchange` is set when the result is a pre-key message, which is what
 * goes in `prekey='true'` (legacy) or `kex='true'` (:2).
 */
ao_status ao_session_encrypt_key(ao_session_ctx *c, ao_profile p, const char *peer_jid,
                                 uint32_t peer_device_id,
                                 const uint8_t *key, size_t key_len,
                                 uint8_t **out, size_t *out_len,
                                 int *is_key_exchange);

/**
 * Unwrap a message key from a sending device, advancing the ratchet.
 *
 * `p` is the profile the message arrived under: it selects the framing to
 * parse and, for a key exchange, the version of session to build.
 *
 * Not a pure function: on success the session state has moved on, and it must
 * be persisted with whatever the message produced. Decrypting the same bytes
 * twice will not succeed twice; the second attempt returns AO_E_DUPLICATE.
 */
ao_status ao_session_decrypt_key(ao_session_ctx *c, ao_profile p,
                                 const char *peer_jid, uint32_t peer_device_id,
                                 int is_key_exchange,
                                 const uint8_t *msg, size_t msg_len,
                                 uint8_t **out, size_t *out_len);

/* ---- key management -------------------------------------------------------
 *
 * Mechanism only; when to call these is the account layer's decision.
 */

/**
 * Replace the signed pre-key the bundle advertises.
 *
 * The previous one is kept so a peer holding a bundle fetched before the
 * rotation can still start a session; anything older is dropped. `now` is
 * recorded as the rotation time.
 */
ao_status ao_session_rotate_signed_pre_key(ao_session_ctx *c, int64_t now);

/** Unix seconds of the last rotation, from the identity record. */
int64_t ao_session_signed_pre_key_rotated_at(const ao_session_ctx *c);

/** Generate one-time pre-keys until `target` are on offer. */
ao_status ao_session_refill_pre_keys(ao_session_ctx *c, unsigned target, unsigned *added);

/** How many one-time pre-keys are currently on offer. */
size_t ao_session_pre_key_count(const ao_session_ctx *c);

/**
 * Drop the sessions with a device (both profiles') and the identity key
 * recorded for it, so the
 * next bundle or key exchange from it is accepted on first-use terms again.
 * This is the "accept the new key" step after an identity change. A trust
 * decision about the device goes with the key it was made about: trusted or
 * untrusted returns to undecided (compromised stays, it is a finding about
 * the replacement, not the old key), so no device is ever trusted with no
 * key to hold it to.
 */
ao_status ao_session_forget_peer(ao_session_ctx *c, const char *peer_jid, uint32_t peer_device_id);

/* ---- persistence ---------------------------------------------------------
 *
 * This library never opens a file. It emits *records* -- an opaque value under
 * a printable key -- and the host commits them wherever the rest of its state
 * lives: a `module_state` row, a SQL table, a directory of files. That keeps
 * OMEMO independent of any one storage backend, and it is what lets the ratchet
 * reach disk in the same transaction as the message that advanced it.
 *
 * The cycle is: mutate, read the pending records, commit them *with* the
 * message, then clear. Pending records are keyed and idempotent, so a commit
 * that fails is retried simply by not clearing -- the next drain carries them
 * again. Clearing without committing is the one unrecoverable mistake, and it
 * is the only ordering this API cannot check for you.
 */

typedef enum ao_record_kind {
    AO_REC_IDENTITY = 1,     /**< device id, key ids, settings, identity pair */
    AO_REC_PRE_KEY,          /**< one one-time pre-key */
    AO_REC_SIGNED_PRE_KEY,   /**< one signed pre-key */
    AO_REC_SESSION,          /**< one peer device's ratchet */
    AO_REC_PEER_IDENTITY,    /**< one peer device's identity key, for TOFU */
    AO_REC_TRUST,            /**< one peer device's trust state */
} ao_record_kind;

/**
 * One record to persist, or to remove.
 *
 * `key` is stable, printable and unique within an account. `value` is opaque:
 * the host stores the bytes and hands them back to ao_session_restore(). A
 * record with `deleted` set has a NULL value and must be *removed* -- a
 * consumed one-time pre-key that survives on disk is no longer one-time.
 */
typedef struct ao_record {
    ao_record_kind kind;
    const char *key;
    const uint8_t *value;
    size_t value_len;
    int deleted;
} ao_record;

/** How many records are waiting to be committed. */
size_t ao_session_pending_count(const ao_session_ctx *c);

/** The `i`th pending record, or NULL. Valid until the next mutation or clear. */
const ao_record *ao_session_pending_at(const ao_session_ctx *c, size_t i);

/**
 * Forget the pending records.
 *
 * Call this only after the host's transaction has committed. Calling it before
 * is how a consumed chain key is lost, which makes every later message from
 * that device permanently unreadable.
 */
void ao_session_pending_clear(ao_session_ctx *c);

/**
 * Create an empty context, for restoring one that already exists.
 *
 * Unlike ao_session_ctx_new() this generates nothing: no identity, no device
 * id, no pre-keys. Feed it records with ao_session_restore(), then call
 * ao_session_restore_finish().
 */
ao_status ao_session_ctx_open(ao_session_ctx **out);

/** Load one stored record. Order does not matter. */
ao_status ao_session_restore(ao_session_ctx *c, const uint8_t *record, size_t len);

/**
 * Finish a restore: rebuild what the ratchet needs from the loaded records.
 *
 * Returns AO_E_NO_SESSION if no identity record was supplied, which is how a
 * caller distinguishes "this account has no OMEMO state yet" -- go generate one
 * with ao_session_ctx_new() -- from a corrupt store.
 *
 * Restoring is silent: it produces no pending records, so a context that is
 * opened and immediately drained yields nothing to write back -- with one
 * exception, once per store. A store written before sessions were kept per
 * profile (2026-09-30) holds `session/<jid>/<dev>` rows; restore_finish moves
 * them to `session/legacy/<jid>/<dev>` (every one of them was a legacy
 * ratchet, whatever namespace it spoke) and journals the moved rows, the old
 * keys' tombstones and the identity record that marks the store migrated.
 * Commit them like any other pending records.
 */
ao_status ao_session_restore_finish(ao_session_ctx *c);

/* ---- fingerprints --------------------------------------------------------- */

/** Hex characters in a fingerprint, excluding the terminating NUL. */
#define AO_FINGERPRINT_LEN 64

/** Bytes in a normalised identity key: 0x05 then the Curve25519 point. */
#define AO_IDENTITY_KEY_LEN 33

/** Bytes in a signed pre-key signature (XEdDSA), in both profiles. */
#define AO_SIGNATURE_LEN 64

/**
 * Lowercase hex of a curve25519 identity key, for display and comparison.
 *
 * Accepts the key with or without its 0x05 type prefix and always fingerprints
 * the 32-byte point, so a key that crossed the wire and one read from the store
 * produce the same string. `cap` must be at least AO_FINGERPRINT_LEN + 1.
 *
 * A :2 bundle carries the identity key in Ed25519 form; pass that through
 * ao_session_normalize_identity() first, or the fingerprint will not match the
 * one every other client shows.
 */
ao_status ao_fingerprint(const uint8_t *identity_key, size_t len,
                         char *out, size_t cap);

/**
 * Bring an identity key from either profile's wire form to the stored form.
 *
 * OMEMO 2 transfers identity keys as Ed25519 points; legacy and the store use
 * the Curve25519 point with a type byte. Fingerprints are defined on the
 * latter in both generations, so this is what makes one device show one
 * fingerprint whichever way it was learned.
 */
ao_status ao_session_normalize_identity(ao_session_ctx *c, ao_profile p,
                                        const uint8_t *key, size_t len,
                                        uint8_t out[AO_IDENTITY_KEY_LEN]);

/**
 * The identity key a key-exchange message claims for its sender, normalised.
 *
 * Does not touch the ratchet. This is how the sender's key is checked against
 * the one on record *before* a session is built from the message.
 */
ao_status ao_session_key_exchange_identity(ao_session_ctx *c, ao_profile p,
                                           const uint8_t *msg, size_t msg_len,
                                           uint8_t out[AO_IDENTITY_KEY_LEN]);

/** A Curve25519 point with its type byte, as the ratchet serialises one. */
#define AO_BASE_KEY_LEN 33

/**
 * The base key of a key-exchange message: the sender's ephemeral key for the
 * exchange, the same in every repeat of it until the sender reads a reply and
 * different in its next exchange. What tells a repeated exchange from a new
 * one. Does not touch the ratchet.
 */
ao_status ao_session_key_exchange_base_key(ao_session_ctx *c, ao_profile p,
                                           const uint8_t *msg, size_t msg_len,
                                           uint8_t out[AO_BASE_KEY_LEN]);

/** This device's own fingerprint. */
ao_status ao_session_fingerprint(const ao_session_ctx *c, char *out, size_t cap);

/**
 * Sign `data` with this device's identity key: XEP-0384's Sig(IK, M), the
 * same XEdDSA signature the bundle's signed pre-key carries (what a :2 device
 * list's `labelsig` is made of). `out` receives AO_SIGNATURE_LEN bytes.
 * AO_E_NO_SESSION before an identity exists.
 */
ao_status ao_session_sign(ao_session_ctx *c, const uint8_t *data, size_t len,
                          uint8_t out[AO_SIGNATURE_LEN]);

/**
 * Verify Sig(IK, M) over `data` by the identity key `identity_key` (the
 * stored, Montgomery form a legacy bundle or ao_session_peer_identity()
 * gives; a :2 Ed25519 key goes through ao_session_normalize_identity()
 * first). AO_OK when it verifies, AO_E_CRYPTO when it does not, AO_E_PARSE
 * for a key or a signature of the wrong shape.
 */
ao_status ao_session_verify(ao_session_ctx *c, const uint8_t *identity_key, size_t key_len,
                            const uint8_t *data, size_t len,
                            const uint8_t *sig, size_t sig_len);

/**
 * A peer device's identity key, as recorded on first use.
 *
 * Borrows from the context; valid until the next session operation. Returns
 * AO_E_NO_SESSION if that device has never been seen.
 */
ao_status ao_session_peer_identity(const ao_session_ctx *c, const char *peer_jid,
                                   uint32_t peer_device_id,
                                   const uint8_t **out, size_t *out_len);

/* ---- payload cipher ------------------------------------------------------
 *
 * The payload is encrypted once under a fresh key; that key is then wrapped per
 * recipient device by the session layer. The two profiles differ here:
 *
 *   legacy  AES-128-GCM. The 12-byte IV travels in <iv/>. The 16-byte auth tag
 *           is appended to the *key* rather than the ciphertext, so the key
 *           material a recipient unwraps is 32 bytes, not 16.
 *   :2      A 32-byte key is expanded with HKDF-SHA-256 (info "OMEMO Payload")
 *           into an AES-256-CBC key, an HMAC-SHA-256 key and the IV. The HMAC
 *           over the ciphertext is truncated to 16 bytes and appended to the
 *           key, so the material a recipient unwraps is 48 bytes. Nothing
 *           travels in <iv/>. The plaintext is an XEP-0420 SCE envelope, which
 *           the caller builds: its <rpad/>, <from/> and <time/> are XMPP-level
 *           decisions.
 */

/** Key material sizes, per profile. */
size_t ao_payload_key_len(ao_profile p);
size_t ao_payload_iv_len(ao_profile p);

/**
 * Encrypt a payload under a freshly generated key.
 *
 * `*key` is the material to wrap for each recipient, with the auth tag already
 * appended. `*iv` is what goes in `<iv/>`, and is empty for :2. All three
 * outputs are caller-owned.
 */
ao_status ao_payload_encrypt(ao_profile p, const uint8_t *plaintext, size_t len,
                             uint8_t **key, size_t *key_len,
                             uint8_t **iv, size_t *iv_len,
                             uint8_t **ciphertext, size_t *ct_len);

/** Inverse of ao_payload_encrypt(). */
ao_status ao_payload_decrypt(ao_profile p,
                             const uint8_t *key, size_t key_len,
                             const uint8_t *iv, size_t iv_len,
                             const uint8_t *ciphertext, size_t ct_len,
                             uint8_t **plaintext, size_t *len);

/* ---- randomness, and media sharing (XEP-0454) -----------------------------
 *
 * Two things the host needs from the same OpenSSL this library already links,
 * so it does not have to link a second one: random bytes for identifiers, and
 * the encrypted file sharing that goes with OMEMO chats. Neither touches an
 * account.
 */

/** Cryptographically strong random bytes. */
ao_status ao_random_bytes(uint8_t *out, size_t len);

#define AO_MEDIA_KEY_LEN 32
#define AO_MEDIA_IV_LEN  12

/**
 * Encrypt a file for XEP-0454 sharing: AES-256-GCM under a fresh key and IV,
 * the 16-byte tag appended to the ciphertext. `key` and `iv` are what go in
 * the aesgcm:// URL fragment; `*ciphertext` is caller-owned.
 */
ao_status ao_media_encrypt(const uint8_t *plaintext, size_t len,
                           uint8_t key[AO_MEDIA_KEY_LEN], uint8_t iv[AO_MEDIA_IV_LEN],
                           uint8_t **ciphertext, size_t *ct_len);

/**
 * The same cipher under a key and IV the caller already holds: a 16- or
 * 32-byte key (AES-128-GCM or AES-256-GCM) and a 12-byte IV, or the
 * 16-byte one older XEP-0454 senders used (ao_media_decrypt opens either),
 * the tag appended as above. What a JET transfer encrypts its bytes with, the key
 * having crossed in a key-transport message rather than a URL fragment.
 */
ao_status ao_media_encrypt_with(const uint8_t *key, size_t key_len,
                                const uint8_t *iv, size_t iv_len,
                                const uint8_t *plaintext, size_t len,
                                uint8_t **ciphertext, size_t *ct_len);

/**
 * Inverse of ao_media_encrypt() and ao_media_encrypt_with(): a 32-byte key
 * (XEP-0454) or a 16-byte one (JET's aes-128-gcm-nopadding). Accepts the
 * 16-byte IV older clients used as well as the 12-byte one. AO_E_CRYPTO when
 * the tag does not verify; nothing is returned in that case.
 */
ao_status ao_media_decrypt(const uint8_t *key, size_t key_len,
                           const uint8_t *iv, size_t iv_len,
                           const uint8_t *ciphertext, size_t ct_len,
                           uint8_t **plaintext, size_t *len);

/**
 * SHA-256 of `data`, into `out`. The hash XEP-0447's file metadata carries
 * (XEP-0300 `sha-256`); here because the Tcl tree has no digest of its own at
 * a speed a file's worth of bytes can stand, and this library already links
 * the crypto that has one.
 */
void ao_sha256(const uint8_t *data, size_t len, uint8_t out[32]);

/* ---- account ---------------------------------------------------------------
 *
 * Everything above the ratchet that is OMEMO rather than XMPP, for one account:
 *
 *   trust        Blind Trust Before Verification, per peer device. A device is
 *                undecided until the user decides; an undecided device is used
 *                while blind trust is on and the peer has no verified device.
 *                An identity key that changes flips the device to compromised,
 *                which sticks until the user accepts the new key.
 *   devices      the device lists the host has fetched, per peer and profile,
 *                and the bundles it has fetched per device. In memory only;
 *                the host refetches after a restart, as every client does.
 *   encrypt      fans a message out to every usable device of every recipient
 *                and of this account, or says exactly what is still missing.
 *   decrypt      the inverse, with the trust check and the pre-key bookkeeping.
 *   keys         signed pre-key rotation and pre-key refill, on a schedule.
 *   healing      a key-transport message that rebuilds a broken session, with
 *                a rate limit so two confused clients cannot ping-pong.
 *
 * Trust rows are records like everything else, and the account's pending
 * records include the session's. Commit them the same way.
 */

typedef enum ao_trust {
    AO_TRUST_UNDECIDED = 0,
    AO_TRUST_TRUSTED,
    AO_TRUST_UNTRUSTED,
    AO_TRUST_COMPROMISED,  /**< identity key changed; set by the library only */
} ao_trust;

const char *ao_trust_str(ao_trust t);

typedef struct ao_account ao_account;

/* Policy constants. */
#define AO_PRE_KEY_TARGET 100                 /**< pre-keys a published bundle offers */
#define AO_SIGNED_PRE_KEY_ROTATE_SECONDS (7 * 24 * 3600)
#define AO_HEAL_WINDOW_SECONDS 60             /**< at most one heal per device per window */
/** Messages read from one device, without one sent to it, before a heartbeat
 *  (XEP-0384: an empty OMEMO message, so the sender's chain does not grow
 *  unanswered -- its forward secrecy rests on the reply's new ratchet key). */
#define AO_HEARTBEAT_AFTER 53
/** The material an empty OMEMO message wraps (a heal, a heartbeat, the answer
 *  to a key exchange): 32 zero bytes under :2 (XEP-0384), 32 random ones
 *  under legacy, where the element also carries a random 12-byte <iv/>. */
#define AO_EMPTY_MESSAGE_KEY_LEN 32

/**
 * Create an account with a fresh identity. `jid` is this account's bare JID;
 * it is how own devices are told apart from peers.
 */
ao_status ao_account_new(ao_account **out, const char *jid, uint32_t device_id,
                         unsigned pre_key_count, int64_t now);
/** Create an empty account to restore into. Same protocol as the session. */
ao_status ao_account_open(ao_account **out, const char *jid);
ao_status ao_account_restore(ao_account *a, const uint8_t *record, size_t len);
ao_status ao_account_restore_finish(ao_account *a);
void ao_account_free(ao_account *a);

const char *ao_account_jid(const ao_account *a);
uint32_t ao_account_device_id(const ao_account *a);
ao_status ao_account_fingerprint(const ao_account *a, char *out, size_t cap);

/** ao_session_sign() for the account's device. */
ao_status ao_account_sign(ao_account *a, const uint8_t *data, size_t len,
                          uint8_t out[AO_SIGNATURE_LEN]);

/**
 * Verify a device's label signature (a :2 device list's `labelsig`, XEP-0384
 * 0.9: Sig(IK, label)) against the identity key on record for (jid, device):
 * this account's own key for its own device, the key pinned from a bundle
 * for any other (a peer's, or another device of ours). AO_OK when the label
 * is that device's; AO_E_CRYPTO when the signature does not verify;
 * AO_E_NO_SESSION when no key is on record yet, so the caller cannot tell
 * and should try again once the device's bundle has been fetched.
 */
ao_status ao_account_verify_device_label(ao_account *a, const char *jid, uint32_t device,
                                         const uint8_t *label, size_t label_len,
                                         const uint8_t *sig, size_t sig_len);
/** The session layer underneath, for anything this API does not cover. */
ao_session_ctx *ao_account_session(ao_account *a);

size_t ao_account_pending_count(const ao_account *a);
const ao_record *ao_account_pending_at(const ao_account *a, size_t i);
void ao_account_pending_clear(ao_account *a);

/* ---- account: trust ---- */

/** Blind trust before verification. On by default. Persisted. */
int ao_account_blind_trust(const ao_account *a);
ao_status ao_account_set_blind_trust(ao_account *a, int on);

/** A device's trust state. Unknown devices are undecided. */
ao_trust ao_account_trust(const ao_account *a, const char *jid, uint32_t device);

/**
 * The user's decision about a device: trusted or untrusted, or back to
 * undecided. Compromised cannot be set here, and a compromised device cannot be
 * changed here: use ao_account_accept_identity(). Returns AO_E_NO_SESSION for
 * a device that has never been seen -- there is no key to trust yet, and
 * AO_E_ARG for this account's own device, which is never a peer.
 */
ao_status ao_account_set_trust(ao_account *a, const char *jid, uint32_t device, ao_trust t);

/**
 * Accept a device's new identity key after it changed.
 *
 * The old session and the old key are forgotten, and so is any bundle held
 * for the device (it was the old key's); the device returns to undecided
 * under the new key. Only valid on a compromised device.
 */
ao_status ao_account_accept_identity(ao_account *a, const char *jid, uint32_t device);

/**
 * Forget what this account holds about one device, the user having wiped it.
 *
 * With `p` NULL, everything: the sessions under both profiles, the identity
 * key on record for it, its trust row (compromised included: the device is
 * gone, so there is nothing left for the warning to be about) and any bundle
 * held for it -- the next sighting of the id, if there ever is one, is a
 * first one. With a profile, only what is that profile's: the session and the
 * bundle held under it, the identity and trust being the device's, kept while
 * it still speaks the other. AO_E_ARG for this account's own device, which is
 * renewed rather than forgotten. Journals the deletions like any other change.
 */
ao_status ao_account_forget_device(ao_account *a, const char *jid, uint32_t device,
                                   const ao_profile *p);

typedef struct ao_peer_device {
    uint32_t device;
    ao_trust trust;
    int active;         /**< listed in the peer's most recent device list */
    int has_session;    /**< a session under either profile */
    unsigned sessions;  /**< AO_PROFILE_BIT set: the profiles it has a session under */
    /** AO_PROFILE_BIT set: the profiles it is proven to speak (a bundle that
     *  verified, a message that decrypted; sticky, persisted) ... */
    unsigned proven;
    /** ... and those plus the ones whose device list it is on now. */
    unsigned profiles;
    /** Proven to speak :2, but its :2 device list (as fetched) no longer
     *  names it, or has it with a bundle that could not be fetched and no
     *  session: it is left out of every legacy send (encrypt's downgrade
     *  rule), so nothing reaches it until its :2 keys are back. */
    int downgrade;
    char fingerprint[AO_FINGERPRINT_LEN + 1];     /**< empty if no key seen yet */
    char new_fingerprint[AO_FINGERPRINT_LEN + 1]; /**< the replacement, when compromised */
    /** Unix seconds: when this account first had the device's trust row in
     *  hand (ao_account_note_seen, or its first message that decrypted); 0
     *  for a device with no row, or a row from before the field that nothing
     *  has stamped yet. Persisted. */
    int64_t first_seen;
    /** Unix seconds: the time of the latest message from the device that
     *  decrypted (ao_account_decrypt_at), to within AO_ACTIVE_STEP; 0 when
     *  none has. Persisted. */
    int64_t last_active;
} ao_peer_device;

/** How far a device's last_active has to move before its row is rewritten:
 *  it is a "last used" time and a pruning input, not a message log. */
#define AO_ACTIVE_STEP 3600

/**
 * Stamp `now` as the first sighting of every trust row of `jid` that has
 * none: a row written before first_seen existed, or one a bundle created and
 * no message has touched. So a row with no times counts as first seen at the
 * upgrade, and a host judging devices by age (the pruning of our own stale
 * devices) never judges one on data it does not have. `*stamped` (may be
 * NULL) says how many rows were written; commit the pending records.
 */
ao_status ao_account_note_seen(ao_account *a, const char *jid, int64_t now, size_t *stamped);

/**
 * Every device of a peer the account knows about: from trust rows and from
 * device lists. Caller frees `*out` with free().
 */
ao_status ao_account_peer_devices(const ao_account *a, const char *jid,
                                  ao_peer_device **out, size_t *count);

/* ---- account: device lists and bundles ---- */

/**
 * Record a fetched or pushed device list. Use the account's own JID for its
 * own list. Devices that dropped off the list go inactive; they keep their
 * trust row. Pass count 0 for a peer confirmed to have no list.
 */
ao_status ao_account_set_device_list(ao_account *a, const char *jid, ao_profile p,
                                     const uint32_t *devices, size_t count);

/** Whether a list has been recorded for this JID and profile. */
int ao_account_has_device_list(const ao_account *a, const char *jid, ao_profile p);

/**
 * The device list this account should have published: the one last seen on
 * the server plus this device. `*needs_publish` is set when the server's copy
 * is missing this device, or was never fetched.
 */
ao_status ao_account_own_device_list(const ao_account *a, ao_profile p,
                                     ao_device_list *out, int *needs_publish);

/**
 * Record a fetched bundle for a peer device, under the bundle's profile: a
 * device publishing both keeps one of each, and each builds its own session.
 * A bundle that is recorded proves the device speaks that profile (sticky,
 * see ao_peer_device.proven).
 *
 * This is where a device's identity key is first learned and checked -- one
 * key per device, compared in the stored form whichever profile carried it. A new
 * device gets an undecided trust row. A known device whose key changed becomes
 * compromised and the call returns AO_E_UNTRUSTED; the bundle is not usable
 * until the user accepts the new key.
 *
 * A bundle without an identity key, a signed pre-key or a signature of
 * AO_SIGNATURE_LEN bytes is AO_E_PARSE: the ratchet cannot check it, so it
 * cannot be recorded. A bundle whose signed pre-key signature does not verify
 * against its identity key is AO_E_CRYPTO, and nothing is recorded: not the
 * key, not the bundle, so a forged first bundle cannot choose the pin. A
 * bundle that parsed but lists no pre-keys is
 * AO_E_NO_PREKEYS: nothing is recorded, because no session could be started
 * from it. It is the peer's state, not a parse failure, and the host should
 * treat the device as unreachable until its next bundle. This account's own
 * device is AO_E_ARG: it is never a peer, and its bundle is never pinned.
 */
ao_status ao_account_set_bundle(ao_account *a, const char *jid, uint32_t device,
                                const ao_bundle *bundle);

/**
 * Tell the account a device's bundle under `p` could not be fetched. The
 * device is left out of that profile's sends until its bundle is set or the
 * cache is cleared, instead of holding every message to that peer.
 */
ao_status ao_account_bundle_failed(ao_account *a, const char *jid, uint32_t device,
                                   ao_profile p);

/** This account's bundle, for publication. */
ao_status ao_account_bundle(ao_account *a, ao_profile p, ao_bundle *out);

/** Forget device lists, bundles and heal timestamps. Trust is kept. */
void ao_account_clear_cache(ao_account *a);

/* ---- account: encrypt ---- */

typedef struct ao_address {
    char *jid;
    uint32_t device;
} ao_address;

typedef struct ao_encrypt_result {
    /* What goes in the <encrypted/> element. Filled only when the call
     * returned AO_OK; `key_count` is 0 otherwise. */
    ao_encrypted enc;
    ao_address *recipients; size_t recipient_count;   /**< devices it was encrypted to */
    /* What stands between the caller and a send, when the status is
     * AO_E_NOT_READY. Fetch these, hand them to the account, call again. */
    ao_address *missing_bundles; size_t missing_bundle_count;
    char **missing_device_lists; size_t missing_device_list_count;
    /* Devices of a peer left out of a legacy message because they are proven
     * to speak :2 (the downgrade rule, ao_account_encrypt). Filled whatever
     * the status, so a send that failed for want of them can say why. */
    ao_address *downgraded; size_t downgraded_count;
    /** The session with oneself was built (or repaired) by this call and
     *  consumed one of our own one-time pre-keys, since refilled: republish
     *  the bundle. Kept with every answer (AO_E_NOT_READY and
     *  AO_E_NO_RECIPIENTS too), since the key is spent either way. */
    int bundle_changed;
} ao_encrypt_result;

void ao_encrypt_result_free(ao_encrypt_result *r);

/**
 * Encrypt a message to every usable device of `jids` and of this account.
 *
 * Usable means: on the profile's device list, not untrusted or compromised,
 * and either trusted or (blind trust on and no device of that peer verified)
 * undecided. For :2 `plaintext` is the serialised SCE envelope; for legacy it
 * is the body text.
 *
 * The downgrade rule: a legacy message is never encrypted to a peer's device
 * proven to speak :2 (ao_peer_device.proven), even when it is on the legacy
 * list and its :2 list or bundle has gone -- that absence is exactly what a
 * server withholding the :2 keys would produce to read the chat under the
 * weaker profile (no SCE envelope: nothing binds a legacy message to its
 * sender, recipient or time). Such devices are listed in `out->downgraded`,
 * and a peer left with no other device is AO_E_NO_RECIPIENTS. This account's
 * own devices are exempt: a legacy chat with a peer that speaks only legacy
 * is still read by our other devices, which is not a downgrade anyone chose.
 *
 * The sending device is one of the recipients: its own key is wrapped by a
 * session with itself, started from the bundle this device publishes, as any
 * other client would start one from that bundle (nothing on the wire is
 * particular to this library). It is what lets this device read its own sent
 * messages back from the archive, and what lets an account with a single
 * device encrypt the chat with itself: a call naming no peer JID (or only
 * this account's) succeeds with that one key. `recipients` lists every
 * device a key was wrapped for, the sending one among them. The session's
 * receiving side (the one that reads our own messages back) is built the
 * moment its sending side is, by reading the first key exchange at once,
 * so the one-time pre-key that exchange names is consumed, refilled and out
 * of the bundle right away (`out->bundle_changed`): until 2026-10-02 it stayed
 * published until this device first read an own message back, and a peer
 * that spent it first left every own message unreadable to this device for
 * good. A store written in that state is repaired by ao_account_restore_finish
 * (and by the first send): an exchange still naming a pre-key the store holds
 * is read now; one naming a pre-key already spent has its session replaced,
 * both sides, and the own messages it wrapped stay AO_E_NOT_FOR_US.
 *
 *   AO_OK             `out->enc` is ready to be serialised into a <message/>.
 *   AO_E_NOT_READY    some usable device has no session and no bundle, or a
 *                     device list is missing. `out` says which. Sessions that
 *                     could be started were, so the retry is cheaper. Nothing
 *                     partial is produced: a device left out of the header
 *                     gets a message it can never read.
 *   AO_E_NO_RECIPIENTS  a peer was named and none of its devices can be
 *                     encrypted to, and no fetch would change that. This
 *                     account's other devices do not count: a message only
 *                     they could read is not sent to the peer. With several
 *                     peers named it is the case where none of them is
 *                     reached; a caller that needs each one reached (a room)
 *                     checks `recipients` on AO_OK.
 */
ao_status ao_account_encrypt(ao_account *a, ao_profile p,
                             const char *const *jids, size_t jid_count,
                             const uint8_t *plaintext, size_t len,
                             ao_encrypt_result *out);

/** ao_account_encrypt_flags(): lift the downgrade rule for this message. For
 *  a group chat that goes out legacy as a whole because a member speaks only
 *  legacy: then every member's device on a legacy list gets the legacy key,
 *  those proven to speak :2 included, since the message is legacy for the
 *  room whatever they speak and nobody on the path chose it. Never for a
 *  1:1 chat, where the rule is the protection. */
#define AO_ENCRYPT_LIFT_DOWNGRADE 1u

/** ao_account_encrypt() with `flags` (AO_ENCRYPT_*; AO_E_ARG for any other
 *  bit). Flags 0 is ao_account_encrypt(). */
ao_status ao_account_encrypt_flags(ao_account *a, ao_profile p,
                                   const char *const *jids, size_t jid_count,
                                   const uint8_t *plaintext, size_t len, unsigned flags,
                                   ao_encrypt_result *out);

/**
 * One message under both profiles at once, as the old stack sent it
 * (reports/OMEMO_issues.md §5): the double envelope of a chat where some
 * device is on a legacy list alone.
 *
 *   :2 half       every usable device on the :2 lists of `jids` and of this
 *                 account, and this device; `v2_plaintext` is the SCE
 *                 envelope. `v2_out->enc` is always filled on AO_OK.
 *   legacy half   every usable device on the legacy lists, less every device
 *                 on the same JID's :2 list (ours as well as the peers'),
 *                 whether or not it is usable there -- so a device on both
 *                 whose :2 key is untrusted gets nothing rather than legacy
 *                 -- and less the peers' devices proven to speak :2 (the
 *                 downgrade rule, in `legacy_out->downgraded`). This device
 *                 is never in it. `legacy_plaintext` is the body text.
 *                 `legacy_out->enc.key_count` is 0 when no device is left,
 *                 and then only the :2 element goes out.
 *
 * Each half is its own element, under its own key and IV, wrapped with its
 * own profile's sessions.
 *
 *   AO_OK             the elements to serialise, legacy first on the wire.
 *   AO_E_NOT_READY    a list or a bundle is missing under either profile;
 *                     each half's result names its own. No key was wrapped
 *                     for either: the message is held as a whole.
 *   AO_E_NO_RECIPIENTS  a peer named has no device reached under either
 *                     profile (`legacy_out->downgraded` may say why).
 *   other             a key could not be wrapped. Nothing goes out, and the
 *                     sessions the call wrapped keys on are put back as they
 *                     were (journaled like any change), so no ratchet has
 *                     moved for a message never sent -- short of an
 *                     allocation failure while putting them back.
 */
ao_status ao_account_encrypt_dual(ao_account *a, const char *const *jids, size_t jid_count,
                                  const uint8_t *v2_plaintext, size_t v2_len,
                                  const uint8_t *legacy_plaintext, size_t legacy_len,
                                  ao_encrypt_result *v2_out, ao_encrypt_result *legacy_out);

/**
 * A key-transport message: an <encrypted/> with no <payload/> whose wrapped
 * key is a fresh random key of `key_len` bytes, for every usable device of
 * `jids` and of this account, chosen exactly as ao_account_encrypt() chooses
 * them and with the same readiness answers. What Jingle Encrypted Transports
 * over OMEMO (XEP-0391, XEP-0396) put in a <security/>: the peer unwraps the
 * key with its session, the file is AES-GCM under it, and the IV is the
 * file's. AO_E_ARG for a `key_len` that is not 16 or 32.
 *
 * Legacy carries the IV in the header's <iv/>, as XEP-0396 says. OMEMO 2's
 * <encrypted/> has no <iv/> (its payload IV comes out of the HKDF), and
 * XEP-0396 predates it, so under :2 the IV rides inside the ratchet with the
 * key: the wrapped material is key || IV, `key_len` + 12 bytes, and the
 * receiver's ao_account_decrypt hands back those bytes (an empty message's
 * material is AO_EMPTY_MESSAGE_KEY_LEN, 32 zero bytes, never 28 or 44). That is this library's
 * convention -- no other JET implementation speaks :2 -- and nothing else
 * about the element changes.
 *
 * `key` is the caller's buffer of `key_len` bytes and receives the key;
 * `out->enc.iv` is the 12-byte IV under both profiles (for :2 it is not
 * serialised: it is inside the wrapped key), `out->enc.payload` is NULL.
 * Nothing about the element says what the key is for: a device that does not
 * know treats it as the session ping it looks like.
 */
ao_status ao_account_key_transport(ao_account *a, ao_profile p,
                                   const char *const *jids, size_t jid_count,
                                   uint8_t *key, size_t key_len,
                                   ao_encrypt_result *out);

/** ao_account_key_transport() with `flags` (AO_ENCRYPT_*, as for
 *  ao_account_encrypt_flags; AO_E_ARG for any other bit). Flags 0 is
 *  ao_account_key_transport(). AO_ENCRYPT_LIFT_DOWNGRADE is for a host that
 *  does not speak :2 at all, where legacy is no downgrade anyone chose. */
ao_status ao_account_key_transport_flags(ao_account *a, ao_profile p,
                                         const char *const *jids, size_t jid_count,
                                         uint8_t *key, size_t key_len, unsigned flags,
                                         ao_encrypt_result *out);

/* ---- account: decrypt ---- */

typedef struct ao_decrypt_result {
    ao_profile profile;
    uint32_t sender_device;
    ao_trust sender_trust;
    int trust_changed;        /**< a trust row was created or changed */
    int is_key_transport;     /**< no payload; nothing to show */
    int session_established;  /**< a key exchange built a new session */
    int bundle_changed;       /**< a pre-key was consumed and refilled: republish */
    /** This device has now read AO_HEARTBEAT_AFTER messages from the sender's
     *  device, under this profile, without sending it one: send it a
     *  heartbeat (ao_account_heartbeat) so its ratchet steps forward. */
    int heartbeat_due;
    /** The message was a key exchange from a peer's device (a pre-key message:
     *  `prekey`/`kex` on our key) and nothing this device has sent that
     *  device under this profile since that exchange was read has answered
     *  it: send it an empty message (ao_account_heartbeat, same profile and
     *  device) so its ratchet leaves the key-exchange form -- until it reads
     *  something of ours, every message it sends repeats the exchange. Set
     *  once per exchange: the exchange's repeats (the same base key) are due
     *  only while nothing has been sent back, and any key sent to the device
     *  (a message, a heartbeat, a heal) answers it. A new exchange (a heal, a
     *  reinstall) is due again. Never for this device's own messages. Kept in
     *  memory, like heartbeat_due's count. */
    int ack_due;
    char sender_fingerprint[AO_FINGERPRINT_LEN + 1];
    uint8_t *plaintext; size_t plaintext_len;
} ao_decrypt_result;

void ao_decrypt_result_free(ao_decrypt_result *r);

/**
 * Decrypt an <encrypted/> element from `sender_jid` (bare). `enc->profile`
 * says which profile it arrived in; the host takes that from the namespace.
 * It picks the session read with (a device speaking both has one under
 * each) and, on success, proves the device speaks that profile (sticky;
 * ao_peer_device.proven). Whether a legacy message from a device proven to
 * speak :2 is shown is the host's policy -- it knows the conversation; this
 * library never sends such a device legacy (ao_account_encrypt).
 *
 *   AO_OK            `out->plaintext`; for a key-transport message
 *                    (`is_key_transport`) it is the transported key itself
 *                    -- what a JET <security/> carries (see
 *                    ao_account_key_transport) -- and `enc->iv` its IV.
 *                    A :2 empty message's 32 bytes come back as they came:
 *                    they are not checked for zeros (the old stack's rule),
 *                    since the ratchet has moved by the time they are read,
 *                    so refusing them would undo nothing, and a sender
 *                    before this library sent zeros sent 48 random bytes. No
 *                    :2 file key is 32 bytes long (key || IV is 28 or 44), so
 *                    whatever 32 bytes a :2 empty message carries are never
 *                    taken for one.
 *   AO_E_NOT_FOR_US  no key for this device: another device's message; or
 *                    one of our own this device cannot open -- from before
 *                    it encrypted to itself, from another identity under
 *                    this device id (one regenerated with the id kept), or
 *                    past a receiving-side session it no longer has. Not an
 *                    error worth showing, and never a reason to heal: the
 *                    session with oneself is not rebuilt against our own
 *                    bundle. A message this device sent opens like any
 *                    other (`sender_trust` trusted, `sender_fingerprint` our
 *                    own; the second time it is AO_E_DUPLICATE, as for any
 *                    sender): what the archive hands back is readable.
 *   AO_E_UNTRUSTED   the sender's device is untrusted or its key changed;
 *                    `out->sender_trust` and `trust_changed` say which.
 *   AO_E_DUPLICATE   already decrypted; a redelivery. Drop silently.
 *   AO_E_NO_SESSION  a normal message from a device we have no session with.
 *   AO_E_CRYPTO      the session is broken. Both of these mean: heal.
 *
 * Whatever the outcome, commit the pending records with the message: a
 * successful decrypt has consumed ratchet state.
 */
ao_status ao_account_decrypt(ao_account *a, const char *sender_jid,
                             const ao_encrypted *enc,
                             ao_decrypt_result *out);

/**
 * ao_account_decrypt(), with the message's time: `when` is when it was sent
 * as the caller can vouch for it (a trusted <delay/>, the archive's stamp),
 * 0 when it cannot, and `now` the time now; ao_account_decrypt() is this with
 * 0 and the system clock. On AO_OK from a device other than this one, the
 * device's last_active moves up to `when` (to `now` when `when` is 0 or
 * later than `now`), in steps of AO_ACTIVE_STEP and never back, and a row
 * with no first_seen gets `now` (ao_peer_device). Nothing is stamped for
 * any other outcome, nor when `now` is 0 or less.
 */
ao_status ao_account_decrypt_at(ao_account *a, const char *sender_jid,
                                const ao_encrypted *enc, int64_t when, int64_t now,
                                ao_decrypt_result *out);

/* ---- account: healing ---- */

/**
 * Rebuild the session with a device and produce a key-transport message for
 * it, to send in a <message/> to the peer: an empty OMEMO message, one key and
 * no payload (AO_EMPTY_MESSAGE_KEY_LEN; under legacy with its <iv/>).
 *
 * Needs a bundle fetched *after* the failure: the one that produced the broken
 * session is no evidence of anything. Returns AO_E_NOT_READY until one is set,
 * AO_E_THROTTLED inside the heal window, AO_E_UNTRUSTED for a blocked device,
 * AO_E_ARG for this account's own device. Only the session is replaced: the
 * identity pinned for the device stays, and the rebuild is checked against
 * it, so a heal that fails leaves the device exactly as trusted, and as
 * pinned, as it was.
 */
ao_status ao_account_heal(ao_account *a, ao_profile p, const char *jid, uint32_t device,
                          int64_t now, ao_encrypted *out);

/**
 * A heartbeat for one device: a key-transport message over the session that
 * already exists with it under `p` -- nothing is rebuilt, no bundle is
 * needed -- so the device's receiving chain moves on the way a reply would
 * move it; the same empty message a heal sends. It is also the answer to
 * `ack_due`. Resets the count behind `heartbeat_due`, and answers any key
 * exchange behind `ack_due`. AO_E_NO_SESSION when
 * there is no session to send it on, AO_E_ARG for this account's own device.
 */
ao_status ao_account_heartbeat(ao_account *a, ao_profile p, const char *jid, uint32_t device,
                               ao_encrypted *out);

/* ---- account: key management ---- */

/**
 * Run the key schedule: rotate the signed pre-key when it is older than
 * AO_SIGNED_PRE_KEY_ROTATE_SECONDS, refill pre-keys to AO_PRE_KEY_TARGET.
 * `*bundle_changed` says whether to republish. Call on connect and daily.
 */
ao_status ao_account_maintain(ao_account *a, int64_t now, int *bundle_changed);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_OMEMO_H */
