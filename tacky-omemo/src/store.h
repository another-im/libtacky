#ifndef AO_STORE_H
#define AO_STORE_H

#include "tacky_omemo.h"
#include "signal_protocol.h"

/** Opaque key store. Holds identity, pre-keys, signed pre-keys and sessions. */
typedef struct ao_store ao_store;

ao_store *ao_store_new(void);
void ao_store_free(ao_store *s);

/** Install this store's callbacks into a libomemo-c store context. */
int ao_store_install(ao_store *s, signal_protocol_store_context *ctx);

/** Registration id (OMEMO device id). */
uint32_t ao_store_device_id(const ao_store *s);
void ao_store_set_device_id(ao_store *s, uint32_t id);

/** Which signed pre-key the bundle advertises. */
uint32_t ao_store_active_spk_id(const ao_store *s);
void ao_store_set_active_spk_id(ao_store *s, uint32_t id);

/* Account scalars that travel in the identity record. */
uint32_t ao_store_next_pre_key_id(const ao_store *s);
void ao_store_set_next_pre_key_id(ao_store *s, uint32_t id);
uint32_t ao_store_flags(const ao_store *s);
void ao_store_set_flags(ao_store *s, uint32_t flags);
int64_t ao_store_spk_rotated_at(const ao_store *s);
void ao_store_set_spk_rotated_at(ao_store *s, int64_t when);

/** Identity key pair, serialised as libomemo-c expects. */
int ao_store_set_identity(ao_store *s, const uint8_t *pub, size_t pub_len,
                          const uint8_t *prv, size_t prv_len);
int ao_store_get_identity_public(const ao_store *s, const uint8_t **out, size_t *out_len);
int ao_store_get_identity(const ao_store *s, const uint8_t **pub, size_t *pub_len,
                          const uint8_t **prv, size_t *prv_len);

/* Record insertion. Journaled unless the store is quiet (see below). */
int ao_store_put_pre_key(ao_store *s, uint32_t id, const uint8_t *rec, size_t len);
int ao_store_put_signed_pre_key(ao_store *s, uint32_t id, const uint8_t *rec, size_t len);
int ao_store_put_session(ao_store *s, const char *name, size_t name_len, int32_t device,
                         const uint8_t *rec, size_t len);
int ao_store_put_peer_identity(ao_store *s, const char *name, size_t name_len,
                               int32_t device, const uint8_t *key, size_t len);
int ao_store_put_trust(ao_store *s, const char *name, size_t name_len, int32_t device,
                       const uint8_t *rec, size_t len);

/* Removal. Journals a tombstone. Returns 1 if something was removed, 0 if not. */
int ao_store_remove_session(ao_store *s, const char *name, size_t name_len, int32_t device);
int ao_store_remove_peer_identity(ao_store *s, const char *name, size_t name_len, int32_t device);
int ao_store_remove_signed_pre_key(ao_store *s, uint32_t id);
int ao_store_remove_trust(ao_store *s, const char *name, size_t name_len, int32_t device);

/** Move every session row under "<tag>/<name>"; see store.c. */
int ao_store_retag_sessions(ao_store *s, const char *tag);

/* Lookups. Borrowed pointers, valid until the next mutation. */
int ao_store_get_signed_pre_key(const ao_store *s, uint32_t id,
                                const uint8_t **rec, size_t *len);
int ao_store_get_peer_identity(const ao_store *s, const char *name, size_t name_len,
                               int32_t device, const uint8_t **key, size_t *len);
int ao_store_get_trust(const ao_store *s, const char *name, size_t name_len, int32_t device,
                       const uint8_t **rec, size_t *len);
int ao_store_has_session(const ao_store *s, const char *name, size_t name_len, int32_t device);
/** A session's record as the ratchet last stored it: what an encryption that
 *  is not sent puts back (account.c, ao_account_encrypt_dual). */
int ao_store_get_session(const ao_store *s, const char *name, size_t name_len, int32_t device,
                         const uint8_t **rec, size_t *len);

/** Iterate trust records. Returns 0 when `i` is past the end. */
int ao_store_trust_at(const ao_store *s, size_t i, const char **name, int32_t *device,
                      const uint8_t **rec, size_t *len);
size_t ao_store_trust_count(const ao_store *s);

/** Iterate signed pre-keys. Returns 0 when `i` is past the end. */
int ao_store_signed_pre_key_at(const ao_store *s, size_t i, uint32_t *id);
size_t ao_store_signed_pre_key_count(const ao_store *s);

/** Iterate live pre-keys. Returns 0 when `i` is past the end. */
/** Whether the one-time pre-key `id` is still in the store (not consumed). */
int ao_store_has_pre_key(const ao_store *s, uint32_t id);
/** Remove one one-time pre-key by id, journaling a tombstone, as the ratchet
 *  does when it consumes one. 1 if there was one, 0 if not, -1 on failure. */
int ao_store_remove_pre_key(ao_store *s, uint32_t id);
int ao_store_pre_key_at(const ao_store *s, size_t i, uint32_t *id,
                        const uint8_t **rec, size_t *len);
size_t ao_store_pre_key_count(const ao_store *s);

/* ---- change journal -------------------------------------------------------
 *
 * Every mutation appends (or replaces, keyed) a pending ao_record. A quiet
 * store journals nothing: that is the restore path, where the records being
 * loaded are already on disk.
 */
void ao_store_set_quiet(ao_store *s, int quiet);
size_t ao_store_pending_count(const ao_store *s);
const ao_record *ao_store_pending_at(const ao_store *s, size_t i);
void ao_store_pending_clear(ao_store *s);

#endif
