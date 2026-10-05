/* Wire format for persisted records.
 *
 * Every record is self-describing: the kind and the identifying data live in
 * the blob, not only in the key it is stored under. That means a restore does
 * not have to parse keys, and the key format can change without orphaning data
 * already on disk.
 */
#ifndef AO_RECORD_H
#define AO_RECORD_H

#include "tacky_omemo.h"

/* "AOR" + format version, then the kind, then three reserved zero bytes. */
#define AO_REC_HEADER_LEN 8

/** A decoded record. Every pointer borrows from the buffer passed to decode. */
typedef struct ao_rec_view {
    ao_record_kind kind;
    uint32_t device_id;   /**< identity: this device's id */
    uint32_t spk_id;      /**< identity: the active signed pre-key id */
    uint32_t next_pre_key_id; /**< identity: first id the next refill uses */
    uint32_t flags;       /**< identity: account settings, see AO_FLAG_* */
    int64_t spk_rotated_at;   /**< identity: unix seconds of the last rotation */
    uint32_t id;          /**< pre-key / signed pre-key: the key id */
    const char *name;     /**< addressed records: peer JID, not NUL-terminated */
    size_t name_len;
    int32_t device;       /**< addressed records: peer device id */
    const uint8_t *pub;   size_t pub_len;   /**< identity */
    const uint8_t *prv;   size_t prv_len;   /**< identity */
    const uint8_t *data;  size_t data_len;  /**< everything else */
} ao_rec_view;

/** Everything the identity record carries besides the key pair. */
typedef struct ao_rec_identity {
    uint32_t device_id;
    uint32_t spk_id;
    uint32_t next_pre_key_id;
    uint32_t flags;
    int64_t spk_rotated_at;
    const uint8_t *pub; size_t pub_len;
    const uint8_t *prv; size_t prv_len;
} ao_rec_identity;

ao_status ao_rec_decode(const uint8_t *buf, size_t len, ao_rec_view *out);

ao_status ao_rec_encode_identity(const ao_rec_identity *in, uint8_t **out, size_t *out_len);

ao_status ao_rec_encode_keyed(ao_record_kind kind, uint32_t id,
                              const uint8_t *rec, size_t len,
                              uint8_t **out, size_t *out_len);

ao_status ao_rec_encode_addressed(ao_record_kind kind,
                                  const char *name, size_t name_len, int32_t device,
                                  const uint8_t *rec, size_t len,
                                  uint8_t **out, size_t *out_len);

/* ---- trust payload --------------------------------------------------------
 *
 * What lives in the `data` of an AO_REC_TRUST record. It is a payload rather
 * than a record kind of its own because it is addressed exactly like a session:
 * one row per (peer JID, device).
 *
 * The profile rides here too. It is per peer device, it is learned at the same
 * moment as the trust row -- from the bundle that started the session -- and
 * giving it a record of its own would double the writes for one byte.
 */
typedef struct ao_trust_rec {
    ao_trust trust;
    ao_profile profile;       /**< 0 when the device has only been listed */
    /* The profiles the device has been *proven* to speak, as AO_PROFILE_BIT
     * flags: a bundle under that profile whose signature verified, or a
     * message under it that decrypted. Sticky -- a device list or a bundle
     * that later goes missing does not clear it -- because it is what the
     * downgrade rule stands on: a device proven to speak :2 is never sent
     * legacy (see account.c, encrypt_core). Rows written before the field
     * carry 0 here, and the legacy `profile` byte above is not taken as
     * proof: before 2026-09-30 a :2 session was a legacy ratchet under the
     * :2 namespace, so what it recorded proves nothing about OMEMO 2. */
    unsigned proven;
    /* The key a compromised device now claims, kept so the user can be shown
     * what they are being asked to accept; `new_identity_len` is 0 when there
     * is none and AO_IDENTITY_KEY_LEN otherwise. The bytes live in the struct:
     * a pointer into the store's row would go stale at the next put or remove
     * (they free or move rows), and a record is read before writes happen. */
    uint8_t new_identity[AO_IDENTITY_KEY_LEN]; size_t new_identity_len;
    /* When this account first had the row in hand (unix seconds): stamped by
     * ao_account_note_seen and by the first message that decrypted, so a row
     * written before the field existed reads 0 until then, and the upgrade
     * is its first sighting. What an own device that never spoke is judged
     * by (the host's pruning of stale own devices). */
    int64_t first_seen;
    /* The time of the latest message from the device that decrypted (the
     * message's time as the caller vouches for it, never later than now), 0
     * when none has. Moves only forward, in steps of AO_ACTIVE_STEP. */
    int64_t last_active;
} ao_trust_rec;

ao_status ao_trust_encode(const ao_trust_rec *in, uint8_t **out, size_t *out_len);

/** Decode a trust payload into a record that owns its bytes; a key field
 * that is neither empty nor a key is AO_E_PARSE. */
ao_status ao_trust_decode(const uint8_t *buf, size_t len, ao_trust_rec *out);

/** The storage key a record lives under. Caller frees. */
ao_status ao_rec_key(ao_record_kind kind, uint32_t id,
                     const char *name, size_t name_len, int32_t device,
                     char **out);

#endif
