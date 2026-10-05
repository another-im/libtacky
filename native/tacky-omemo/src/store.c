/* In-memory key store for libomemo-c, with a change journal.
 *
 * Why in-memory rather than callbacks out to the host: decryption advances the
 * ratchet, so the new session state and the message it produced must reach disk
 * in one transaction. If the message commits and the ratchet does not, a chain
 * key has been consumed and every later message from that device is permanently
 * unreadable. Handing the caller opaque records to commit alongside the message
 * makes that failure impossible to express; per-callback persistence makes it
 * the caller's problem to get right.
 *
 * Why records rather than one blob: the store holds an identity, ~100 pre-keys
 * and a ratchet per peer device. Serialising all of it on every inbound message
 * rewrites kilobytes to change one session, and it throws away the keyed
 * storage every host already has. So each mutation journals exactly the record
 * it touched, and a consumed pre-key journals a tombstone.
 */

#include <stdlib.h>
#include <string.h>

#include "record.h"
#include "store.h"

/* A keyed byte record: pre-key, signed pre-key, session, or peer identity. */
struct rec {
    uint32_t id;          /**< pre-key id; unused for addressed records */
    char *name;           /**< session address name; NULL otherwise */
    int32_t device_id;    /**< session address device */
    uint8_t *data;
    size_t len;
};

struct vec {
    struct rec *items;
    size_t count, cap;
};

/* A journal entry. `view` is what the host sees; the buffers are ours. */
struct pending {
    ao_record view;
    char *key;
    uint8_t *value;
};

struct pvec {
    struct pending *items;
    size_t count, cap;
};

struct ao_store {
    uint32_t device_id;
    uint32_t active_spk_id;
    uint32_t next_pre_key_id;
    uint32_t flags;
    int64_t spk_rotated_at;
    uint8_t *identity_pub, *identity_prv;
    size_t identity_pub_len, identity_prv_len;
    struct vec pre_keys, signed_pre_keys, sessions, identities, trust;
    struct pvec pending;
    int quiet;
};

/* ---- vec ---------------------------------------------------------------- */

static struct rec *vec_push(struct vec *v) {
    if (v->count == v->cap) {
        size_t cap = v->cap ? v->cap * 2 : 8;
        struct rec *p = realloc(v->items, cap * sizeof *p);
        if (!p) return NULL;
        v->items = p;
        v->cap = cap;
    }
    struct rec *r = &v->items[v->count++];
    memset(r, 0, sizeof *r);
    return r;
}

static void rec_clear(struct rec *r) {
    free(r->name);
    free(r->data);
    memset(r, 0, sizeof *r);
}

static void vec_free(struct vec *v) {
    for (size_t i = 0; i < v->count; i++) rec_clear(&v->items[i]);
    free(v->items);
    memset(v, 0, sizeof *v);
}

static void vec_remove(struct vec *v, size_t i) {
    rec_clear(&v->items[i]);
    v->items[i] = v->items[--v->count];
}

static int rec_set(struct rec *r, const uint8_t *data, size_t len) {
    uint8_t *p = malloc(len ? len : 1);
    if (!p) return -1;
    memcpy(p, data, len);
    free(r->data);
    r->data = p;
    r->len = len;
    return 0;
}

static struct rec *vec_by_id(const struct vec *v, uint32_t id) {
    for (size_t i = 0; i < v->count; i++) {
        if (v->items[i].id == id) return &v->items[i];
    }
    return NULL;
}

static struct rec *vec_by_name(const struct vec *v, const char *name, size_t name_len,
                               int32_t device) {
    for (size_t i = 0; i < v->count; i++) {
        struct rec *r = &v->items[i];
        if (r->device_id == device && r->name &&
            strlen(r->name) == name_len && !memcmp(r->name, name, name_len)) {
            return r;
        }
    }
    return NULL;
}

static struct rec *vec_by_addr(const struct vec *v, const signal_protocol_address *a) {
    return vec_by_name(v, a->name, a->name_len, a->device_id);
}

static int rec_set_name(struct rec *r, const char *name, size_t name_len, int32_t device) {
    char *n = malloc(name_len + 1);
    if (!n) return -1;
    memcpy(n, name, name_len);
    n[name_len] = '\0';
    free(r->name);
    r->name = n;
    r->device_id = device;
    return 0;
}

/* ---- journal ------------------------------------------------------------- */

static void pending_clear_one(struct pending *p) {
    free(p->key);
    free(p->value);
    memset(p, 0, sizeof *p);
}

static struct pending *pending_by_key(struct pvec *v, const char *key) {
    for (size_t i = 0; i < v->count; i++) {
        if (!strcmp(v->items[i].key, key)) return &v->items[i];
    }
    return NULL;
}

static struct pending *pending_push(struct pvec *v) {
    if (v->count == v->cap) {
        size_t cap = v->cap ? v->cap * 2 : 8;
        struct pending *p = realloc(v->items, cap * sizeof *p);
        if (!p) return NULL;
        v->items = p;
        v->cap = cap;
    }
    struct pending *p = &v->items[v->count++];
    memset(p, 0, sizeof *p);
    return p;
}

/* Journal one record. Called *after* the in-memory mutation, so the identity
 * encoder sees the new state. A record already pending under the same key is
 * replaced: only the latest value for a key matters, and a put followed by a
 * delete must leave a tombstone, not both. */
static int mark(ao_store *s, ao_record_kind kind, uint32_t id,
                const char *name, size_t name_len, int32_t device,
                const uint8_t *raw, size_t raw_len, int deleted) {
    if (s->quiet) return 0;

    char *key = NULL;
    if (ao_rec_key(kind, id, name, name_len, device, &key) != AO_OK) return -1;

    uint8_t *value = NULL;
    size_t value_len = 0;
    if (!deleted) {
        ao_status st;
        switch (kind) {
        case AO_REC_IDENTITY: {
            ao_rec_identity ident = {
                .device_id = s->device_id, .spk_id = s->active_spk_id,
                .next_pre_key_id = s->next_pre_key_id, .flags = s->flags,
                .spk_rotated_at = s->spk_rotated_at,
                .pub = s->identity_pub, .pub_len = s->identity_pub_len,
                .prv = s->identity_prv, .prv_len = s->identity_prv_len,
            };
            st = ao_rec_encode_identity(&ident, &value, &value_len);
            break;
        }
        case AO_REC_PRE_KEY:
        case AO_REC_SIGNED_PRE_KEY:
            st = ao_rec_encode_keyed(kind, id, raw, raw_len, &value, &value_len);
            break;
        case AO_REC_SESSION:
        case AO_REC_PEER_IDENTITY:
        case AO_REC_TRUST:
            st = ao_rec_encode_addressed(kind, name, name_len, device, raw, raw_len,
                                         &value, &value_len);
            break;
        default:
            st = AO_E_ARG;
        }
        if (st != AO_OK) { free(key); return -1; }
    }

    struct pending *p = pending_by_key(&s->pending, key);
    if (p) {
        free(key);
        free(p->value);
    } else {
        p = pending_push(&s->pending);
        if (!p) { free(key); free(value); return -1; }
        p->key = key;
    }
    p->value = value;
    p->view.kind = kind;
    p->view.key = p->key;
    p->view.value = value;
    p->view.value_len = value_len;
    p->view.deleted = deleted;
    return 0;
}

static int mark_identity(ao_store *s) {
    /* The identity record is only meaningful once there is an identity; the
     * device id set before the key pair arrives is captured when it does. */
    if (!s->identity_pub || !s->identity_prv) return 0;
    return mark(s, AO_REC_IDENTITY, 0, NULL, 0, 0, NULL, 0, 0);
}

void ao_store_set_quiet(ao_store *s, int quiet) { if (s) s->quiet = quiet; }

size_t ao_store_pending_count(const ao_store *s) { return s ? s->pending.count : 0; }

const ao_record *ao_store_pending_at(const ao_store *s, size_t i) {
    if (!s || i >= s->pending.count) return NULL;
    return &s->pending.items[i].view;
}

void ao_store_pending_clear(ao_store *s) {
    if (!s) return;
    for (size_t i = 0; i < s->pending.count; i++) pending_clear_one(&s->pending.items[i]);
    s->pending.count = 0;
}

/* ---- lifecycle ----------------------------------------------------------- */

ao_store *ao_store_new(void) {
    return calloc(1, sizeof(ao_store));
}

void ao_store_free(ao_store *s) {
    if (!s) return;
    vec_free(&s->pre_keys);
    vec_free(&s->signed_pre_keys);
    vec_free(&s->sessions);
    vec_free(&s->identities);
    vec_free(&s->trust);
    ao_store_pending_clear(s);
    free(s->pending.items);
    free(s->identity_pub);
    free(s->identity_prv);
    free(s);
}

uint32_t ao_store_device_id(const ao_store *s) { return s ? s->device_id : 0; }

void ao_store_set_device_id(ao_store *s, uint32_t id) {
    if (!s) return;
    s->device_id = id;
    mark_identity(s);
}

uint32_t ao_store_active_spk_id(const ao_store *s) { return s ? s->active_spk_id : 0; }

void ao_store_set_active_spk_id(ao_store *s, uint32_t id) {
    if (!s) return;
    s->active_spk_id = id;
    mark_identity(s);
}

uint32_t ao_store_next_pre_key_id(const ao_store *s) { return s ? s->next_pre_key_id : 0; }

void ao_store_set_next_pre_key_id(ao_store *s, uint32_t id) {
    if (!s) return;
    s->next_pre_key_id = id;
    mark_identity(s);
}

uint32_t ao_store_flags(const ao_store *s) { return s ? s->flags : 0; }

void ao_store_set_flags(ao_store *s, uint32_t flags) {
    if (!s || s->flags == flags) return;
    s->flags = flags;
    mark_identity(s);
}

int64_t ao_store_spk_rotated_at(const ao_store *s) { return s ? s->spk_rotated_at : 0; }

void ao_store_set_spk_rotated_at(ao_store *s, int64_t when) {
    if (!s) return;
    s->spk_rotated_at = when;
    mark_identity(s);
}

int ao_store_set_identity(ao_store *s, const uint8_t *pub, size_t pub_len,
                          const uint8_t *prv, size_t prv_len) {
    if (!s) return -1;
    uint8_t *a = malloc(pub_len), *b = malloc(prv_len);
    if (!a || !b) { free(a); free(b); return -1; }
    memcpy(a, pub, pub_len);
    memcpy(b, prv, prv_len);
    free(s->identity_pub);
    free(s->identity_prv);
    s->identity_pub = a; s->identity_pub_len = pub_len;
    s->identity_prv = b; s->identity_prv_len = prv_len;
    return mark_identity(s);
}

int ao_store_get_identity_public(const ao_store *s, const uint8_t **out, size_t *out_len) {
    if (!s || !s->identity_pub) return -1;
    *out = s->identity_pub;
    *out_len = s->identity_pub_len;
    return 0;
}

int ao_store_get_identity(const ao_store *s, const uint8_t **pub, size_t *pub_len,
                          const uint8_t **prv, size_t *prv_len) {
    if (!s || !s->identity_pub || !s->identity_prv) return -1;
    *pub = s->identity_pub; *pub_len = s->identity_pub_len;
    *prv = s->identity_prv; *prv_len = s->identity_prv_len;
    return 0;
}

/* ---- keyed records -------------------------------------------------------- */

static int put_keyed(ao_store *s, struct vec *v, ao_record_kind kind, uint32_t id,
                     const uint8_t *rec, size_t len) {
    struct rec *r = vec_by_id(v, id);
    if (!r) { r = vec_push(v); if (!r) return -1; r->id = id; }
    if (rec_set(r, rec, len) != 0) return -1;
    return mark(s, kind, id, NULL, 0, 0, rec, len, 0);
}

static int remove_keyed(ao_store *s, struct vec *v, ao_record_kind kind, uint32_t id) {
    struct rec *r = vec_by_id(v, id);
    if (!r) return 0;
    vec_remove(v, (size_t)(r - v->items));
    return mark(s, kind, id, NULL, 0, 0, NULL, 0, 1);
}

int ao_store_put_pre_key(ao_store *s, uint32_t id, const uint8_t *rec, size_t len) {
    if (!s) return -1;
    return put_keyed(s, &s->pre_keys, AO_REC_PRE_KEY, id, rec, len);
}

int ao_store_put_signed_pre_key(ao_store *s, uint32_t id, const uint8_t *rec, size_t len) {
    if (!s) return -1;
    return put_keyed(s, &s->signed_pre_keys, AO_REC_SIGNED_PRE_KEY, id, rec, len);
}

int ao_store_get_signed_pre_key(const ao_store *s, uint32_t id,
                                const uint8_t **rec, size_t *len) {
    if (!s) return -1;
    struct rec *r = vec_by_id(&s->signed_pre_keys, id);
    if (!r) return -1;
    *rec = r->data;
    *len = r->len;
    return 0;
}

int ao_store_remove_signed_pre_key(ao_store *s, uint32_t id) {
    if (!s) return 0;
    if (!vec_by_id(&s->signed_pre_keys, id)) return 0;
    return remove_keyed(s, &s->signed_pre_keys, AO_REC_SIGNED_PRE_KEY, id) == 0 ? 1 : -1;
}

size_t ao_store_signed_pre_key_count(const ao_store *s) {
    return s ? s->signed_pre_keys.count : 0;
}

int ao_store_signed_pre_key_at(const ao_store *s, size_t i, uint32_t *id) {
    if (!s || i >= s->signed_pre_keys.count) return 0;
    *id = s->signed_pre_keys.items[i].id;
    return 1;
}

size_t ao_store_pre_key_count(const ao_store *s) { return s ? s->pre_keys.count : 0; }

int ao_store_has_pre_key(const ao_store *s, uint32_t id) {
    return s && vec_by_id(&s->pre_keys, id) != NULL;
}

int ao_store_remove_pre_key(ao_store *s, uint32_t id) {
    if (!s) return -1;
    if (!vec_by_id(&s->pre_keys, id)) return 0;
    return remove_keyed(s, &s->pre_keys, AO_REC_PRE_KEY, id) == 0 ? 1 : -1;
}

int ao_store_pre_key_at(const ao_store *s, size_t i, uint32_t *id,
                        const uint8_t **rec, size_t *len) {
    if (!s || i >= s->pre_keys.count) return 0;
    *id = s->pre_keys.items[i].id;
    *rec = s->pre_keys.items[i].data;
    *len = s->pre_keys.items[i].len;
    return 1;
}

/* ---- addressed records ---------------------------------------------------- */

static int put_addressed(ao_store *s, struct vec *v, ao_record_kind kind,
                         const char *name, size_t name_len, int32_t device,
                         const uint8_t *rec, size_t len) {
    struct rec *r = vec_by_name(v, name, name_len, device);
    if (!r) {
        r = vec_push(v);
        if (!r) return -1;
        if (rec_set_name(r, name, name_len, device) != 0) {
            /* The row was counted before it had a name; a nameless row
             * would be read as one by every walk over the vector (retag's
             * strlen among them), so it goes back off the end. */
            vec_remove(v, (size_t)(r - v->items));
            return -1;
        }
    }
    if (rec_set(r, rec, len) != 0) return -1;
    return mark(s, kind, 0, name, name_len, device, rec, len, 0);
}

static int remove_addressed(ao_store *s, struct vec *v, ao_record_kind kind,
                            const char *name, size_t name_len, int32_t device) {
    struct rec *r = vec_by_name(v, name, name_len, device);
    if (!r) return 0;
    vec_remove(v, (size_t)(r - v->items));
    if (mark(s, kind, 0, name, name_len, device, NULL, 0, 1) != 0) return -1;
    return 1;
}

int ao_store_put_session(ao_store *s, const char *name, size_t name_len, int32_t device,
                         const uint8_t *rec, size_t len) {
    if (!s || !name) return -1;
    return put_addressed(s, &s->sessions, AO_REC_SESSION, name, name_len, device, rec, len);
}

int ao_store_put_peer_identity(ao_store *s, const char *name, size_t name_len,
                               int32_t device, const uint8_t *key, size_t len) {
    if (!s || !name) return -1;
    return put_addressed(s, &s->identities, AO_REC_PEER_IDENTITY, name, name_len, device,
                         key, len);
}

int ao_store_get_peer_identity(const ao_store *s, const char *name, size_t name_len,
                               int32_t device, const uint8_t **key, size_t *len) {
    if (!s || !name) return -1;
    struct rec *r = vec_by_name(&s->identities, name, name_len, device);
    if (!r) return -1;
    *key = r->data;
    *len = r->len;
    return 0;
}

int ao_store_put_trust(ao_store *s, const char *name, size_t name_len, int32_t device,
                       const uint8_t *rec, size_t len) {
    if (!s || !name) return -1;
    return put_addressed(s, &s->trust, AO_REC_TRUST, name, name_len, device, rec, len);
}

int ao_store_get_trust(const ao_store *s, const char *name, size_t name_len, int32_t device,
                       const uint8_t **rec, size_t *len) {
    if (!s || !name) return -1;
    struct rec *r = vec_by_name(&s->trust, name, name_len, device);
    if (!r) return -1;
    *rec = r->data;
    *len = r->len;
    return 0;
}

size_t ao_store_trust_count(const ao_store *s) { return s ? s->trust.count : 0; }

int ao_store_trust_at(const ao_store *s, size_t i, const char **name, int32_t *device,
                      const uint8_t **rec, size_t *len) {
    if (!s || i >= s->trust.count) return 0;
    const struct rec *r = &s->trust.items[i];
    *name = r->name;
    *device = r->device_id;
    *rec = r->data;
    *len = r->len;
    return 1;
}

int ao_store_has_session(const ao_store *s, const char *name, size_t name_len, int32_t device) {
    if (!s || !name) return 0;
    return vec_by_name(&s->sessions, name, name_len, device) != NULL;
}

int ao_store_get_session(const ao_store *s, const char *name, size_t name_len, int32_t device,
                         const uint8_t **rec, size_t *len) {
    if (!s || !name) return -1;
    struct rec *r = vec_by_name(&s->sessions, name, name_len, device);
    if (!r) return -1;
    *rec = r->data;
    *len = r->len;
    return 0;
}

int ao_store_remove_session(ao_store *s, const char *name, size_t name_len, int32_t device) {
    if (!s || !name) return 0;
    return remove_addressed(s, &s->sessions, AO_REC_SESSION, name, name_len, device);
}

int ao_store_remove_peer_identity(ao_store *s, const char *name, size_t name_len, int32_t device) {
    if (!s || !name) return 0;
    return remove_addressed(s, &s->identities, AO_REC_PEER_IDENTITY, name, name_len, device);
}

int ao_store_remove_trust(ao_store *s, const char *name, size_t name_len, int32_t device) {
    if (!s || !name) return 0;
    return remove_addressed(s, &s->trust, AO_REC_TRUST, name, name_len, device);
}

/* Move every session row under `tag` ("legacy/<name>"), journaling the row
 * at its new key and a tombstone at its old one. The one-time migration of a
 * store written when a device had one session (session.c, migrate_sessions).
 * Returns the number moved, or -1 on allocation failure, having moved some. */
int ao_store_retag_sessions(ao_store *s, const char *tag) {
    if (!s || !tag) return -1;
    size_t tag_len = strlen(tag);
    int moved = 0;
    for (size_t i = 0; i < s->sessions.count; i++) {
        struct rec *r = &s->sessions.items[i];
        if (!r->name) continue;   /* never, since put_addressed pops a nameless row */
        size_t old_len = strlen(r->name);
        char *name = malloc(tag_len + 1 + old_len + 1);
        if (!name) return -1;
        memcpy(name, tag, tag_len);
        name[tag_len] = '/';
        memcpy(name + tag_len + 1, r->name, old_len + 1);
        /* The tombstone first, while the old name is still in hand. */
        if (mark(s, AO_REC_SESSION, 0, r->name, old_len, r->device_id, NULL, 0, 1) != 0) {
            free(name);
            return -1;
        }
        free(r->name);
        r->name = name;
        if (mark(s, AO_REC_SESSION, 0, r->name, strlen(r->name), r->device_id,
                 r->data, r->len, 0) != 0) {
            return -1;
        }
        moved++;
    }
    return moved;
}

/* ---- identity key store --------------------------------------------------
 *
 * The ratchet asks about identities by the session's address, which carries
 * the profile tag ("v2/alice@example.com", internal.h). A device's identity
 * is one key whichever generation it speaks, pinned and trusted once, so the
 * tag comes off here and both sessions consult the one row. Every address
 * libomemo-c hands these callbacks is a session address, so the tag is
 * always there to strip.
 */

static void untagged(const signal_protocol_address *a, signal_protocol_address *out) {
    *out = *a;
    const char *slash = memchr(a->name, '/', a->name_len);
    if (!slash) return;
    out->name = slash + 1;
    out->name_len = a->name_len - (size_t)(slash + 1 - a->name);
}

static int ik_get_key_pair(signal_buffer **pub, signal_buffer **prv, void *ud) {
    ao_store *s = ud;
    if (!s->identity_pub || !s->identity_prv) return SG_ERR_UNKNOWN;
    *pub = signal_buffer_create(s->identity_pub, s->identity_pub_len);
    *prv = signal_buffer_create(s->identity_prv, s->identity_prv_len);
    if (!*pub || !*prv) return SG_ERR_NOMEM;
    return SG_SUCCESS;
}

static int ik_get_registration_id(void *ud, uint32_t *id) {
    *id = ((ao_store *)ud)->device_id;
    return SG_SUCCESS;
}

static int ik_save(const signal_protocol_address *tagged, uint8_t *key, size_t len, void *ud) {
    ao_store *s = ud;
    signal_protocol_address addr;
    const signal_protocol_address *a = &addr;
    untagged(tagged, &addr);
    if (!key) {                       /* NULL key means "forget this identity" */
        return remove_addressed(s, &s->identities, AO_REC_PEER_IDENTITY,
                                a->name, a->name_len, a->device_id) < 0
               ? SG_ERR_NOMEM : SG_SUCCESS;
    }
    return ao_store_put_peer_identity(s, a->name, a->name_len, a->device_id, key, len) == 0
           ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int ik_is_trusted(const signal_protocol_address *tagged, uint8_t *key, size_t len,
                         void *ud) {
    ao_store *s = ud;
    signal_protocol_address a;
    untagged(tagged, &a);
    struct rec *r = vec_by_addr(&s->identities, &a);
    /* Trust on first use: an unknown device is accepted, a *changed* key is
     * not. Silently accepting a changed key would let anyone who can publish a
     * device list impersonate a contact. Higher layers can add manual
     * verification on top; they cannot undo a blanket "yes" here. */
    if (!r) return 1;
    return (r->len == len && !memcmp(r->data, key, len)) ? 1 : 0;
}

/* ---- pre-key store ------------------------------------------------------- */

static int pk_load(signal_buffer **record, uint32_t id, void *ud) {
    struct rec *r = vec_by_id(&((ao_store *)ud)->pre_keys, id);
    if (!r) return SG_ERR_INVALID_KEY_ID;
    *record = signal_buffer_create(r->data, r->len);
    return *record ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int pk_store(uint32_t id, uint8_t *rec, size_t len, void *ud) {
    return ao_store_put_pre_key(ud, id, rec, len) == 0 ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int pk_contains(uint32_t id, void *ud) {
    return vec_by_id(&((ao_store *)ud)->pre_keys, id) ? 1 : 0;
}

static int pk_remove(uint32_t id, void *ud) {
    ao_store *s = ud;
    /* A consumed one-time pre-key must not be reusable; that is what makes it
     * one-time. The tombstone this journals is what makes it true on disk. */
    return remove_keyed(s, &s->pre_keys, AO_REC_PRE_KEY, id) == 0
           ? SG_SUCCESS : SG_ERR_NOMEM;
}

/* ---- signed pre-key store ------------------------------------------------ */

static int spk_load(signal_buffer **record, uint32_t id, void *ud) {
    struct rec *r = vec_by_id(&((ao_store *)ud)->signed_pre_keys, id);
    if (!r) return SG_ERR_INVALID_KEY_ID;
    *record = signal_buffer_create(r->data, r->len);
    return *record ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int spk_store(uint32_t id, uint8_t *rec, size_t len, void *ud) {
    return ao_store_put_signed_pre_key(ud, id, rec, len) == 0 ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int spk_contains(uint32_t id, void *ud) {
    return vec_by_id(&((ao_store *)ud)->signed_pre_keys, id) ? 1 : 0;
}

static int spk_remove(uint32_t id, void *ud) {
    ao_store *s = ud;
    return remove_keyed(s, &s->signed_pre_keys, AO_REC_SIGNED_PRE_KEY, id) == 0
           ? SG_SUCCESS : SG_ERR_NOMEM;
}

/* ---- session store ------------------------------------------------------- */

static int ss_load(signal_buffer **record, signal_buffer **user_record,
                   const signal_protocol_address *a, void *ud) {
    (void)user_record;
    struct rec *r = vec_by_addr(&((ao_store *)ud)->sessions, a);
    if (!r) return 0;                 /* 0 means "no session", not an error */
    *record = signal_buffer_create(r->data, r->len);
    return *record ? 1 : SG_ERR_NOMEM;
}

static int ss_get_sub_devices(signal_int_list **sessions, const char *name,
                              size_t name_len, void *ud) {
    ao_store *s = ud;
    signal_int_list *list = signal_int_list_alloc();
    if (!list) return SG_ERR_NOMEM;
    for (size_t i = 0; i < s->sessions.count; i++) {
        struct rec *r = &s->sessions.items[i];
        if (r->name && strlen(r->name) == name_len && !memcmp(r->name, name, name_len)) {
            signal_int_list_push_back(list, r->device_id);
        }
    }
    *sessions = list;
    return SG_SUCCESS;
}

static int ss_store(const signal_protocol_address *a, uint8_t *rec, size_t len,
                    uint8_t *user_rec, size_t user_len, void *ud) {
    (void)user_rec; (void)user_len;
    return ao_store_put_session(ud, a->name, a->name_len, a->device_id, rec, len) == 0
           ? SG_SUCCESS : SG_ERR_NOMEM;
}

static int ss_contains(const signal_protocol_address *a, void *ud) {
    return vec_by_addr(&((ao_store *)ud)->sessions, a) ? 1 : 0;
}

static int ss_delete(const signal_protocol_address *a, void *ud) {
    ao_store *s = ud;
    int rc = remove_addressed(s, &s->sessions, AO_REC_SESSION,
                              a->name, a->name_len, a->device_id);
    return rc < 0 ? SG_ERR_NOMEM : rc;
}

static int ss_delete_all(const char *name, size_t name_len, void *ud) {
    ao_store *s = ud;
    int n = 0;
    for (size_t i = s->sessions.count; i-- > 0;) {
        struct rec *r = &s->sessions.items[i];
        if (r->name && strlen(r->name) == name_len && !memcmp(r->name, name, name_len)) {
            int32_t device = r->device_id;
            vec_remove(&s->sessions, i);
            if (mark(s, AO_REC_SESSION, 0, name, name_len, device, NULL, 0, 1) != 0)
                return SG_ERR_NOMEM;
            n++;
        }
    }
    return n;
}

/* ---- install -------------------------------------------------------------- */

int ao_store_install(ao_store *s, signal_protocol_store_context *ctx) {
    signal_protocol_identity_key_store ik = {
        .get_identity_key_pair = ik_get_key_pair,
        .get_local_registration_id = ik_get_registration_id,
        .save_identity = ik_save,
        .is_trusted_identity = ik_is_trusted,
        .user_data = s,
    };
    signal_protocol_pre_key_store pk = {
        .load_pre_key = pk_load, .store_pre_key = pk_store,
        .contains_pre_key = pk_contains, .remove_pre_key = pk_remove,
        .user_data = s,
    };
    signal_protocol_signed_pre_key_store spk = {
        .load_signed_pre_key = spk_load, .store_signed_pre_key = spk_store,
        .contains_signed_pre_key = spk_contains, .remove_signed_pre_key = spk_remove,
        .user_data = s,
    };
    signal_protocol_session_store ss = {
        .load_session_func = ss_load,
        .get_sub_device_sessions_func = ss_get_sub_devices,
        .store_session_func = ss_store,
        .contains_session_func = ss_contains,
        .delete_session_func = ss_delete,
        .delete_all_sessions_func = ss_delete_all,
        .user_data = s,
    };

    int rc;
    if ((rc = signal_protocol_store_context_set_identity_key_store(ctx, &ik)) < 0) return rc;
    if ((rc = signal_protocol_store_context_set_pre_key_store(ctx, &pk)) < 0) return rc;
    if ((rc = signal_protocol_store_context_set_signed_pre_key_store(ctx, &spk)) < 0) return rc;
    if ((rc = signal_protocol_store_context_set_session_store(ctx, &ss)) < 0) return rc;
    return SG_SUCCESS;
}
