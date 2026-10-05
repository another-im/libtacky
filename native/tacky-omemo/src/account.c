/* One XMPP account's OMEMO: everything above the ratchet that is still OMEMO.
 *
 * The split from the session layer is deliberate. `ao_session_ctx` is
 * mechanism -- keys, ratchets, records -- and has no opinions. This file has
 * all of them: which devices may be encrypted to, what a changed identity key
 * means, when to rotate, how often a broken session may be healed. Those are
 * the decisions every OMEMO client has to make identically or fail to
 * interoperate, and they do not belong in a host language binding where each
 * host would make them again, differently.
 *
 * What is *not* here is XMPP. Nothing in this file fetches a bundle, publishes
 * a device list or touches a <message/>. The account reports what it is missing
 * and the host does the round trip.
 *
 * Persistence: trust rows are records like the session's, and
 * ao_account_pending_* is the session's journal. One commit carries both.
 */

#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <openssl/rand.h>

#include "tacky_omemo.h"
#include "internal.h"
#include "record.h"
#include "store.h"

/* ---- caches ----------------------------------------------------------------
 *
 * Device lists, bundles and heal timestamps are in memory only. They are what
 * the server told us this session, not state we own: after a restart a client
 * refetches, because the answer may have changed while it was away. Persisting
 * them would mean encrypting to a device list that is quietly out of date.
 */

struct dl {
    char *jid;
    ao_profile profile;
    uint32_t *devices;
    size_t count;
};

/* One per (device, profile): a device publishing both generations has a
 * bundle under each, and each builds that profile's session. */
struct bundle_slot {
    char *jid;
    uint32_t device;
    ao_profile profile;
    ao_bundle bundle;
    int have;     /**< a bundle is present in `bundle` */
    int failed;   /**< the fetch failed; skip this device instead of blocking */
    int used;     /**< a session was built from it, so it proves nothing now */
};

struct heal_slot {
    char *jid;
    uint32_t device;
    ao_profile profile;
    int64_t when;
};

/* Messages read from one device under one profile since this device last
 * sent it a key (the heartbeat rule, AO_HEARTBEAT_AFTER), and the last key
 * exchange read from it and whether a key sent since has answered it
 * (ack_due). In memory, like the caches, but not cleared with them: a
 * reconnect is not a reply. */
struct hb_slot {
    char *jid;
    uint32_t device;
    ao_profile profile;
    unsigned count;
    int kex_seen;         /**< kex_base holds an exchange's base key */
    int kex_answered;     /**< a key went to the device since it was read */
    uint8_t kex_base[AO_BASE_KEY_LEN];
};

struct ao_account {
    char *jid;
    ao_session_ctx *session;
    struct dl *lists;          size_t list_count, list_cap;
    struct bundle_slot *bundles; size_t bundle_count, bundle_cap;
    struct heal_slot *heals;   size_t heal_count, heal_cap;
    struct hb_slot *beats;     size_t beat_count, beat_cap;
};

const char *ao_trust_str(ao_trust t) {
    switch (t) {
    case AO_TRUST_UNDECIDED:   return "undecided";
    case AO_TRUST_TRUSTED:     return "trusted";
    case AO_TRUST_UNTRUSTED:   return "untrusted";
    case AO_TRUST_COMPROMISED: return "compromised";
    }
    return "unknown";
}

/* ---- small helpers --------------------------------------------------------- */

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *p = malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static int grow(void **items, size_t *cap, size_t count, size_t elem) {
    if (count < *cap) return 0;
    size_t next = *cap ? *cap * 2 : 4;
    void *p = realloc(*items, next * elem);
    if (!p) return -1;
    *items = p;
    *cap = next;
    return 0;
}

static int same_jid(const char *a, const char *b) {
    return a && b && !strcmp(a, b);
}

/** This account's own device: never a peer, whatever the caller says. */
static int is_self(const ao_account *a, const char *jid, uint32_t device) {
    return device == ao_session_device_id(a->session) && same_jid(jid, a->jid);
}

/* ---- the session with oneself -------------------------------------------------
 *
 * The sending device is an ordinary recipient: every message it builds carries
 * a ratchet-wrapped key for its own device id, made by a session started from
 * the bundle this device publishes -- the same bytes PEP holds -- exactly as
 * any other client would start one from that bundle. That is what lets one
 * device with no other encrypt a note to itself, and what lets a device read
 * its own sent messages back from the archive. Nothing on the wire is private
 * to this library: the element is what any XEP-0384 implementation produces
 * for that rid.
 *
 * libsignal keeps one session record per address, and one device holding both
 * ends of one session in one record would clobber itself. So the sending side
 * is the normal address (jid, device), and the receiving side -- the "Bob" that
 * decrypts our own key exchange with our own signed pre-key and one-time
 * pre-key, and ratchets on from there like a second device would -- lives at
 * (jid + AO_SELF_SUFFIX, device). A bare JID cannot contain '/', so the two
 * never meet. Being the sender's own line, that session is never healed:
 * a self message this device cannot open is AO_E_NOT_FOR_US.
 *
 * The receiving side is built the moment the sending side is: the sending
 * side wraps a throwaway key, and the receiving side reads that key exchange
 * at once (self_consume), the way a second device would read the first
 * message. That consumes the one-time pre-key the exchange names, so it is
 * refilled and leaves the bundle this device publishes right away. Until
 * 2026-10-02 the pre-key stayed in the store and in every published bundle
 * until this device first read one of its own messages back, which could be
 * days later (an archive sync); a peer that started a session against the
 * bundle with that very key in the meantime consumed it, and from then on
 * every own message -- each repeats the same exchange, since the receiving
 * side never answers -- was unreadable to this device for good. A store
 * written in that state is repaired when it is restored and before any own
 * key is wrapped (self_session): a sending side whose exchange still names a
 * pre-key the store holds is read by the receiving side now; one naming a
 * pre-key already gone is replaced, both sides, from the current bundle (the
 * own messages it wrapped are lost to this device, as they already were).
 */
#define AO_SELF_SUFFIX "/self"

static ao_status self_session(ao_account *a, ao_profile p, int *bundle_changed);

static char *self_name(const ao_account *a) {
    size_t n = strlen(a->jid);
    char *s = malloc(n + sizeof AO_SELF_SUFFIX);
    if (!s) return NULL;
    memcpy(s, a->jid, n);
    memcpy(s + n, AO_SELF_SUFFIX, sizeof AO_SELF_SUFFIX);
    return s;
}

/* ---- device list cache ------------------------------------------------------ */

static struct dl *dl_find(const ao_account *a, const char *jid, ao_profile p) {
    for (size_t i = 0; i < a->list_count; i++) {
        if (a->lists[i].profile == p && same_jid(a->lists[i].jid, jid)) return &a->lists[i];
    }
    return NULL;
}

static void dl_clear(struct dl *d) {
    free(d->jid);
    free(d->devices);
    memset(d, 0, sizeof *d);
}

/** Every device of `jid` this account has seen listed, in any profile. */
static int listed_anywhere(const ao_account *a, const char *jid, uint32_t device) {
    for (size_t i = 0; i < a->list_count; i++) {
        if (!same_jid(a->lists[i].jid, jid)) continue;
        for (size_t j = 0; j < a->lists[i].count; j++) {
            if (a->lists[i].devices[j] == device) return 1;
        }
    }
    return 0;
}

/** Whether `device` is on `jid`'s recorded list under `p`. */
static int listed_in(const struct dl *d, uint32_t device) {
    if (!d) return 0;
    for (size_t j = 0; j < d->count; j++) {
        if (d->devices[j] == device) return 1;
    }
    return 0;
}

/* ---- bundle cache ----------------------------------------------------------- */

static struct bundle_slot *bundle_find(const ao_account *a, const char *jid, uint32_t device,
                                      ao_profile p) {
    for (size_t i = 0; i < a->bundle_count; i++) {
        if (a->bundles[i].device == device && a->bundles[i].profile == p &&
            same_jid(a->bundles[i].jid, jid)) {
            return &a->bundles[i];
        }
    }
    return NULL;
}

static struct bundle_slot *bundle_slot(ao_account *a, const char *jid, uint32_t device,
                                       ao_profile p) {
    struct bundle_slot *s = bundle_find(a, jid, device, p);
    if (s) return s;
    if (grow((void **)&a->bundles, &a->bundle_cap, a->bundle_count, sizeof *a->bundles) != 0) {
        return NULL;
    }
    s = &a->bundles[a->bundle_count];
    memset(s, 0, sizeof *s);
    s->jid = dup_str(jid);
    if (!s->jid) return NULL;
    s->device = device;
    s->profile = p;
    a->bundle_count++;
    return s;
}

static void bundle_slot_clear(struct bundle_slot *s) {
    if (s->have) ao_bundle_free(&s->bundle);
    free(s->jid);
    memset(s, 0, sizeof *s);
}

/* A bundle the caller still owns, copied into one we do. */
static ao_status bundle_copy(const ao_bundle *in, ao_bundle *out) {
    memset(out, 0, sizeof *out);
    out->profile = in->profile;
    out->signed_pre_key_id = in->signed_pre_key_id;

    struct { const uint8_t *src; size_t len; uint8_t **dst; size_t *dst_len; } fields[] = {
        { in->identity_key,   in->identity_key_len,   &out->identity_key,   &out->identity_key_len },
        { in->signed_pre_key, in->signed_pre_key_len, &out->signed_pre_key, &out->signed_pre_key_len },
        { in->signature,      in->signature_len,      &out->signature,      &out->signature_len },
    };
    for (size_t i = 0; i < sizeof fields / sizeof *fields; i++) {
        if (!fields[i].src || !fields[i].len) continue;
        uint8_t *p = malloc(fields[i].len);
        if (!p) { ao_bundle_free(out); return AO_E_NOMEM; }
        memcpy(p, fields[i].src, fields[i].len);
        *fields[i].dst = p;
        *fields[i].dst_len = fields[i].len;
    }

    if (in->pre_key_count) {
        out->pre_keys = calloc(in->pre_key_count, sizeof *out->pre_keys);
        if (!out->pre_keys) { ao_bundle_free(out); return AO_E_NOMEM; }
        for (size_t i = 0; i < in->pre_key_count; i++) {
            uint8_t *p = malloc(in->pre_keys[i].key_len ? in->pre_keys[i].key_len : 1);
            if (!p) { ao_bundle_free(out); return AO_E_NOMEM; }
            memcpy(p, in->pre_keys[i].key, in->pre_keys[i].key_len);
            out->pre_keys[i].id = in->pre_keys[i].id;
            out->pre_keys[i].key = p;
            out->pre_keys[i].key_len = in->pre_keys[i].key_len;
            out->pre_key_count++;
        }
    }
    return AO_OK;
}

/* ---- heal throttle ---------------------------------------------------------- */

static struct heal_slot *heal_find(const ao_account *a, const char *jid, uint32_t device,
                                   ao_profile p) {
    for (size_t i = 0; i < a->heal_count; i++) {
        if (a->heals[i].device == device && a->heals[i].profile == p &&
            same_jid(a->heals[i].jid, jid)) return &a->heals[i];
    }
    return NULL;
}

/* ---- heartbeat count -------------------------------------------------------- */

static struct hb_slot *beat_find(const ao_account *a, const char *jid, uint32_t device,
                                 ao_profile p) {
    for (size_t i = 0; i < a->beat_count; i++) {
        if (a->beats[i].device == device && a->beats[i].profile == p &&
            same_jid(a->beats[i].jid, jid)) return &a->beats[i];
    }
    return NULL;
}

/** The slot of (jid, device) under p, made if there is none; NULL when it
 *  could not be (which only delays a heartbeat or repeats an answer). */
static struct hb_slot *beat_slot(ao_account *a, const char *jid, uint32_t device, ao_profile p) {
    struct hb_slot *h = beat_find(a, jid, device, p);
    if (h) return h;
    if (grow((void **)&a->beats, &a->beat_cap, a->beat_count, sizeof *a->beats) != 0) return NULL;
    h = &a->beats[a->beat_count];
    memset(h, 0, sizeof *h);
    h->jid = dup_str(jid);
    if (!h->jid) return NULL;
    h->device = device;
    h->profile = p;
    a->beat_count++;
    return h;
}

/** One more message read from (jid, device) under p; the new count, 0 when
 *  it could not be kept (which only delays a heartbeat). */
static unsigned beat_received(ao_account *a, const char *jid, uint32_t device, ao_profile p) {
    struct hb_slot *h = beat_slot(a, jid, device, p);
    return h ? ++h->count : 0;
}

/** A key exchange with base key `base` read from (jid, device) under p:
 *  whether it still wants an answer (ack_due). A new exchange does until a
 *  key goes back; a repeat of one already answered does not. */
static int kex_received(ao_account *a, const char *jid, uint32_t device, ao_profile p,
                        const uint8_t base[AO_BASE_KEY_LEN]) {
    struct hb_slot *h = beat_slot(a, jid, device, p);
    if (!h) return 1;   /* nothing to remember it by: answer, which is harmless */
    if (!h->kex_seen || memcmp(h->kex_base, base, AO_BASE_KEY_LEN) != 0) {
        memcpy(h->kex_base, base, AO_BASE_KEY_LEN);
        h->kex_seen = 1;
        h->kex_answered = 0;
    }
    return !h->kex_answered;
}

/** A key went to (jid, device) under p: that is the reply the count waits
 *  for, and the answer to any exchange read from it. */
static void beat_sent(ao_account *a, const char *jid, uint32_t device, ao_profile p) {
    struct hb_slot *h = beat_find(a, jid, device, p);
    if (h) {
        h->count = 0;
        h->kex_answered = 1;
    }
}

/* ---- lifecycle -------------------------------------------------------------- */

static ao_status account_alloc(ao_account **out, const char *jid) {
    if (!out || !jid || !*jid) return AO_E_ARG;
    ao_account *a = calloc(1, sizeof *a);
    if (!a) return AO_E_NOMEM;
    a->jid = dup_str(jid);
    if (!a->jid) { free(a); return AO_E_NOMEM; }
    *out = a;
    return AO_OK;
}

ao_status ao_account_new(ao_account **out, const char *jid, uint32_t device_id,
                         unsigned pre_key_count, int64_t now) {
    ao_account *a = NULL;
    ao_status st = account_alloc(&a, jid);
    if (st != AO_OK) return st;

    st = ao_session_ctx_new(&a->session, device_id, pre_key_count, now);
    if (st != AO_OK) { ao_account_free(a); return st; }
    *out = a;
    return AO_OK;
}

ao_status ao_account_open(ao_account **out, const char *jid) {
    ao_account *a = NULL;
    ao_status st = account_alloc(&a, jid);
    if (st != AO_OK) return st;

    st = ao_session_ctx_open(&a->session);
    if (st != AO_OK) { ao_account_free(a); return st; }
    *out = a;
    return AO_OK;
}

ao_status ao_account_restore(ao_account *a, const uint8_t *record, size_t len) {
    if (!a || !record) return AO_E_ARG;

    /* Every record kind the account produces is one the session can restore --
     * trust rows included, since the session writes the profile into them. One
     * entry point keeps the host's loop to a single call per row. */
    return ao_session_restore(a->session, record, len);
}

ao_status ao_account_restore_finish(ao_account *a) {
    if (!a) return AO_E_ARG;
    ao_status st = ao_session_restore_finish(a->session);
    if (st != AO_OK) return st;
    /* A session with oneself whose receiving side was never built (a store
     * from before the two were built together, "the session with oneself"
     * above) is repaired here, before any message of ours is read back or
     * wrapped: a profile with no sending side yet is left for the first
     * send. The rows it writes are in the journal with the migration's; a
     * repair that fails is retried by the next send (self_session), and does
     * not make the restore one. */
    static const ao_profile profiles[] = { AO_PROFILE_LEGACY, AO_PROFILE_V2 };
    uint32_t self = ao_session_device_id(a->session);
    for (size_t i = 0; i < sizeof profiles / sizeof *profiles; i++) {
        if (!ao_session_exists(a->session, profiles[i], a->jid, self)) continue;
        if (self_session(a, profiles[i], NULL) == AO_E_NOMEM) return AO_E_NOMEM;
    }
    return AO_OK;
}

void ao_account_clear_cache(ao_account *a) {
    if (!a) return;
    for (size_t i = 0; i < a->list_count; i++) dl_clear(&a->lists[i]);
    a->list_count = 0;
    for (size_t i = 0; i < a->bundle_count; i++) bundle_slot_clear(&a->bundles[i]);
    a->bundle_count = 0;
    for (size_t i = 0; i < a->heal_count; i++) free(a->heals[i].jid);
    a->heal_count = 0;
}

void ao_account_free(ao_account *a) {
    if (!a) return;
    ao_account_clear_cache(a);
    for (size_t i = 0; i < a->beat_count; i++) free(a->beats[i].jid);
    free(a->beats);
    free(a->lists);
    free(a->bundles);
    free(a->heals);
    ao_session_ctx_free(a->session);
    free(a->jid);
    free(a);
}

const char *ao_account_jid(const ao_account *a) { return a ? a->jid : NULL; }

uint32_t ao_account_device_id(const ao_account *a) {
    return a ? ao_session_device_id(a->session) : 0;
}

ao_status ao_account_fingerprint(const ao_account *a, char *out, size_t cap) {
    if (!a) return AO_E_ARG;
    return ao_session_fingerprint(a->session, out, cap);
}

ao_status ao_account_sign(ao_account *a, const uint8_t *data, size_t len,
                          uint8_t out[AO_SIGNATURE_LEN]) {
    if (!a) return AO_E_ARG;
    return ao_session_sign(a->session, data, len, out);
}

ao_status ao_account_verify_device_label(ao_account *a, const char *jid, uint32_t device,
                                         const uint8_t *label, size_t label_len,
                                         const uint8_t *sig, size_t sig_len) {
    if (!a || !jid || !sig) return AO_E_ARG;
    const uint8_t *key = NULL;
    size_t key_len = 0;
    if (is_self(a, jid, device)) {
        if (ao_store_get_identity_public(ao_session_store(a->session), &key, &key_len) != 0 || !key)
            return AO_E_NO_SESSION;
    } else if (ao_session_peer_identity(a->session, jid, device, &key, &key_len) != AO_OK) {
        return AO_E_NO_SESSION;
    }
    return ao_session_verify(a->session, key, key_len, label, label_len, sig, sig_len);
}

ao_session_ctx *ao_account_session(ao_account *a) { return a ? a->session : NULL; }

size_t ao_account_pending_count(const ao_account *a) {
    return a ? ao_session_pending_count(a->session) : 0;
}

const ao_record *ao_account_pending_at(const ao_account *a, size_t i) {
    return a ? ao_session_pending_at(a->session, i) : NULL;
}

void ao_account_pending_clear(ao_account *a) {
    if (a) ao_session_pending_clear(a->session);
}

/* ---- trust ------------------------------------------------------------------ */

int ao_account_blind_trust(const ao_account *a) {
    if (!a) return 0;
    return !(ao_store_flags(ao_session_store(a->session)) & AO_FLAG_NO_BLIND_TRUST);
}

ao_status ao_account_set_blind_trust(ao_account *a, int on) {
    if (!a) return AO_E_ARG;
    struct ao_store *s = ao_session_store(a->session);
    uint32_t flags = ao_store_flags(s);
    if (on) flags &= ~AO_FLAG_NO_BLIND_TRUST;
    else    flags |= AO_FLAG_NO_BLIND_TRUST;
    ao_store_set_flags(s, flags);
    return AO_OK;
}

ao_trust ao_account_trust(const ao_account *a, const char *jid, uint32_t device) {
    if (!a || !jid) return AO_TRUST_UNDECIDED;
    ao_trust_rec r;
    ao_peer_meta_get(a->session, jid, device, &r);
    return r.trust;
}

/** Whether any device of this peer has been verified by hand. */
static int peer_has_verified(const ao_account *a, const char *jid) {
    struct ao_store *s = ao_session_store(a->session);
    for (size_t i = 0; i < ao_store_trust_count(s); i++) {
        const char *name = NULL;
        int32_t device = 0;
        const uint8_t *rec = NULL;
        size_t len = 0;
        if (!ao_store_trust_at(s, i, &name, &device, &rec, &len)) break;
        if (!same_jid(name, jid)) continue;
        ao_trust_rec t;
        if (ao_trust_decode(rec, len, &t) != AO_OK) continue;
        if (t.trust == AO_TRUST_TRUSTED) return 1;
    }
    return 0;
}

/**
 * Blind Trust Before Verification, in one predicate.
 *
 * Once the user has verified *any* device of a peer they have shown they care
 * about this contact, so the rest stop being trusted automatically -- that is
 * the "before verification" half, and leaving it out turns BTBV into "trust
 * everything forever".
 */
static int device_usable(const ao_account *a, const char *jid, uint32_t device, int verified) {
    switch (ao_account_trust(a, jid, device)) {
    case AO_TRUST_TRUSTED:     return 1;
    case AO_TRUST_UNTRUSTED:
    case AO_TRUST_COMPROMISED: return 0;
    case AO_TRUST_UNDECIDED:   break;
    }
    return ao_account_blind_trust(a) && !verified;
}

static int have_peer_identity(const ao_account *a, const char *jid, uint32_t device) {
    const uint8_t *key = NULL;
    size_t len = 0;
    return ao_session_peer_identity(a->session, jid, device, &key, &len) == AO_OK;
}

ao_status ao_account_set_trust(ao_account *a, const char *jid, uint32_t device, ao_trust t) {
    if (!a || !jid) return AO_E_ARG;
    /* Compromised is a finding, not a preference: only an identity change sets
     * it and only ao_account_accept_identity() clears it. */
    if (t == AO_TRUST_COMPROMISED) return AO_E_ARG;
    if (t != AO_TRUST_UNDECIDED && t != AO_TRUST_TRUSTED && t != AO_TRUST_UNTRUSTED)
        return AO_E_ARG;
    if (is_self(a, jid, device)) return AO_E_ARG;

    ao_trust_rec r;
    ao_peer_meta_get(a->session, jid, device, &r);
    if (r.trust == AO_TRUST_COMPROMISED) return AO_E_UNTRUSTED;
    if (!have_peer_identity(a, jid, device)) return AO_E_NO_SESSION;

    r.trust = t;
    return ao_peer_meta_set(a->session, jid, device, &r);
}

ao_status ao_account_accept_identity(ao_account *a, const char *jid, uint32_t device) {
    if (!a || !jid) return AO_E_ARG;

    ao_trust_rec r;
    ao_peer_meta_get(a->session, jid, device, &r);
    if (r.trust != AO_TRUST_COMPROMISED) return AO_E_ARG;

    uint8_t key[AO_IDENTITY_KEY_LEN];
    int have_key = r.new_identity_len == AO_IDENTITY_KEY_LEN;
    if (have_key) memcpy(key, r.new_identity, sizeof key);
    ao_profile profile = r.profile;

    ao_session_forget_peer(a->session, jid, device);

    /* Whatever bundle is held for the device was fetched under the old key,
     * or is the refused one: a heal or a send that reached for it would build
     * on the wrong key and undo what the user just decided. The next fetch
     * fills the slot again. Both profiles': the key is the device's. */
    const ao_profile both[] = { AO_PROFILE_LEGACY, AO_PROFILE_V2 };
    for (size_t k = 0; k < 2; k++) {
        struct bundle_slot *slot = bundle_find(a, jid, device, both[k]);
        if (!slot) continue;
        if (slot->have) ao_bundle_free(&slot->bundle);
        slot->have = 0;
        slot->failed = 0;
        slot->used = 0;
    }

    /* Record the new key straight away rather than waiting for the next key
     * exchange: the user has just been shown this fingerprint and accepted it,
     * and a gap here would let a third key slip in between. */
    if (have_key) {
        ao_store_put_peer_identity(ao_session_store(a->session), jid, strlen(jid),
                                   (int32_t)device, key, sizeof key);
    }

    /* What the device was proven to speak is about the device, not the key:
     * dropping it would let a downgrade ride in on the accepted key. */
    ao_trust_rec fresh = { .trust = AO_TRUST_UNDECIDED, .profile = profile, .proven = r.proven,
                           .first_seen = r.first_seen, .last_active = r.last_active };
    return ao_peer_meta_set(a->session, jid, device, &fresh);
}

ao_status ao_account_forget_device(ao_account *a, const char *jid, uint32_t device,
                                   const ao_profile *p) {
    if (!a || !jid) return AO_E_ARG;
    if (is_self(a, jid, device)) return AO_E_ARG;

    const ao_profile both[] = { AO_PROFILE_LEGACY, AO_PROFILE_V2 };
    for (size_t k = 0; k < 2; k++) {
        if (p && *p != both[k]) continue;
        ao_session_drop(a->session, both[k], jid, device);
        /* The heal window and the heartbeat count were the dropped session's:
         * a device listed again starts afresh, not 52 messages into a count
         * or inside a window kept for a session that is gone. */
        struct heal_slot *h = heal_find(a, jid, device, both[k]);
        if (h) {
            free(h->jid);
            *h = a->heals[--a->heal_count];
        }
        struct hb_slot *hb = beat_find(a, jid, device, both[k]);
        if (hb) {
            free(hb->jid);
            *hb = a->beats[--a->beat_count];
        }
        struct bundle_slot *slot = bundle_find(a, jid, device, both[k]);
        if (!slot) continue;
        if (slot->have) ao_bundle_free(&slot->bundle);
        slot->have = 0;
        slot->failed = 0;
        slot->used = 0;
    }
    if (p) return AO_OK;

    struct ao_store *s = ao_session_store(a->session);
    ao_store_remove_peer_identity(s, jid, strlen(jid), (int32_t)device);
    ao_store_remove_trust(s, jid, strlen(jid), (int32_t)device);
    return AO_OK;
}

ao_status ao_account_peer_devices(const ao_account *a, const char *jid,
                                  ao_peer_device **out, size_t *count) {
    if (!a || !jid || !out || !count) return AO_E_ARG;
    *out = NULL;
    *count = 0;

    struct ao_store *s = ao_session_store(a->session);

    /* An upper bound: every trust row plus every listed device. Overshooting by
     * the overlap is cheaper than counting the union twice. */
    size_t cap = ao_store_trust_count(s);
    for (size_t i = 0; i < a->list_count; i++) {
        if (same_jid(a->lists[i].jid, jid)) cap += a->lists[i].count;
    }
    if (cap == 0) return AO_OK;

    ao_peer_device *devs = calloc(cap, sizeof *devs);
    if (!devs) return AO_E_NOMEM;
    size_t n = 0;

    for (size_t i = 0; i < ao_store_trust_count(s); i++) {
        const char *name = NULL;
        int32_t device = 0;
        const uint8_t *rec = NULL;
        size_t len = 0;
        if (!ao_store_trust_at(s, i, &name, &device, &rec, &len)) break;
        if (!same_jid(name, jid)) continue;

        ao_trust_rec t;
        if (ao_trust_decode(rec, len, &t) != AO_OK) continue;

        ao_peer_device *d = &devs[n++];
        d->device = (uint32_t)device;
        d->trust = t.trust;
        d->proven = t.proven;
        d->first_seen = t.first_seen;
        d->last_active = t.last_active;
        if (t.new_identity_len) {
            ao_fingerprint(t.new_identity, t.new_identity_len,
                           d->new_fingerprint, sizeof d->new_fingerprint);
        }
    }

    for (size_t i = 0; i < a->list_count; i++) {
        if (!same_jid(a->lists[i].jid, jid)) continue;
        for (size_t j = 0; j < a->lists[i].count; j++) {
            uint32_t id = a->lists[i].devices[j];
            int known = 0;
            for (size_t k = 0; k < n; k++) {
                if (devs[k].device == id) { known = 1; break; }
            }
            if (!known) devs[n++].device = id;
        }
    }

    const struct dl *v2 = dl_find(a, jid, AO_PROFILE_V2);
    const struct dl *legacy = dl_find(a, jid, AO_PROFILE_LEGACY);
    for (size_t i = 0; i < n; i++) {
        ao_peer_device *d = &devs[i];
        d->active = listed_anywhere(a, jid, d->device);
        if (ao_session_exists(a->session, AO_PROFILE_LEGACY, jid, d->device))
            d->sessions |= AO_PROFILE_BIT(AO_PROFILE_LEGACY);
        if (ao_session_exists(a->session, AO_PROFILE_V2, jid, d->device))
            d->sessions |= AO_PROFILE_BIT(AO_PROFILE_V2);
        d->has_session = d->sessions != 0;
        d->profiles = d->proven;
        if (listed_in(legacy, d->device)) d->profiles |= AO_PROFILE_BIT(AO_PROFILE_LEGACY);
        if (listed_in(v2, d->device)) d->profiles |= AO_PROFILE_BIT(AO_PROFILE_V2);
        /* Proven :2, and the :2 list as fetched says it cannot be reached
         * there: gone from the list, or listed with no bundle to be had and
         * no session to use instead. Until the :2 list is fetched at all
         * nothing is known either way. */
        if ((d->proven & AO_PROFILE_BIT(AO_PROFILE_V2)) && v2) {
            const struct bundle_slot *bs = bundle_find(a, jid, d->device, AO_PROFILE_V2);
            d->downgrade = !listed_in(v2, d->device) ||
                (bs && bs->failed && !(d->sessions & AO_PROFILE_BIT(AO_PROFILE_V2)));
        }
        const uint8_t *key = NULL;
        size_t len = 0;
        if (ao_session_peer_identity(a->session, jid, d->device, &key, &len) == AO_OK) {
            ao_fingerprint(key, len, d->fingerprint, sizeof d->fingerprint);
        }
    }

    *out = devs;
    *count = n;
    return AO_OK;
}

ao_status ao_account_note_seen(ao_account *a, const char *jid, int64_t now, size_t *stamped) {
    if (stamped) *stamped = 0;
    if (!a || !jid || now <= 0) return AO_E_ARG;
    struct ao_store *s = ao_session_store(a->session);

    /* Collected first: a put moves the rows the loop walks. */
    size_t cap = ao_store_trust_count(s), n = 0;
    int32_t *todo = cap ? calloc(cap, sizeof *todo) : NULL;
    if (cap && !todo) return AO_E_NOMEM;
    for (size_t i = 0; i < cap; i++) {
        const char *name = NULL;
        int32_t device = 0;
        const uint8_t *rec = NULL;
        size_t len = 0;
        if (!ao_store_trust_at(s, i, &name, &device, &rec, &len)) break;
        if (!same_jid(name, jid)) continue;
        ao_trust_rec t;
        if (ao_trust_decode(rec, len, &t) != AO_OK) continue;
        if (t.first_seen == 0) todo[n++] = device;
    }
    ao_status st = AO_OK;
    for (size_t i = 0; i < n && st == AO_OK; i++) {
        ao_trust_rec t;
        ao_peer_meta_get(a->session, jid, (uint32_t)todo[i], &t);
        t.first_seen = now;
        st = ao_peer_meta_set(a->session, jid, (uint32_t)todo[i], &t);
        if (st == AO_OK && stamped) (*stamped)++;
    }
    free(todo);
    return st;
}

/* ---- device lists ----------------------------------------------------------- */

ao_status ao_account_set_device_list(ao_account *a, const char *jid, ao_profile p,
                                     const uint32_t *devices, size_t count) {
    if (!a || !jid) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    if (count && !devices) return AO_E_ARG;

    uint32_t *copy = NULL;
    size_t kept = 0;
    if (count) {
        copy = calloc(count, sizeof *copy);
        if (!copy) return AO_E_NOMEM;
        for (size_t i = 0; i < count; i++) {
            /* A device id outside the allowed range cannot be addressed, so
             * carrying it would only produce a device we can never reach. */
            if (devices[i] == 0 || devices[i] > AO_DEVICE_ID_MAX) continue;
            copy[kept++] = devices[i];
        }
    }

    struct dl *d = dl_find(a, jid, p);
    if (!d) {
        if (grow((void **)&a->lists, &a->list_cap, a->list_count, sizeof *a->lists) != 0) {
            free(copy);
            return AO_E_NOMEM;
        }
        d = &a->lists[a->list_count];
        memset(d, 0, sizeof *d);
        d->jid = dup_str(jid);
        if (!d->jid) { free(copy); return AO_E_NOMEM; }
        d->profile = p;
        a->list_count++;
    } else {
        free(d->devices);
    }
    /* Replacing wholesale is the point: a device that dropped off the list is
     * no longer a send target. Its trust row is untouched, so it comes back
     * with the same state if the peer re-publishes it. */
    d->devices = copy;
    d->count = kept;
    return AO_OK;
}

int ao_account_has_device_list(const ao_account *a, const char *jid, ao_profile p) {
    if (!a || !jid) return 0;
    return dl_find(a, jid, p) != NULL;
}

ao_status ao_account_own_device_list(const ao_account *a, ao_profile p,
                                     ao_device_list *out, int *needs_publish) {
    if (!a || !out) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    memset(out, 0, sizeof *out);
    out->profile = p;

    uint32_t self = ao_session_device_id(a->session);
    const struct dl *d = dl_find(a, a->jid, p);

    size_t cap = (d ? d->count : 0) + 1;
    out->devices = calloc(cap, sizeof *out->devices);
    if (!out->devices) return AO_E_NOMEM;

    int listed = 0;
    if (d) {
        for (size_t i = 0; i < d->count; i++) {
            out->devices[out->count++] = d->devices[i];
            if (d->devices[i] == self) listed = 1;
        }
    }
    if (!listed && self) out->devices[out->count++] = self;

    /* Never fetched is as good a reason to publish as having been left out:
     * both mean the server's copy is not known to contain this device, and
     * publishing a superset is harmless. */
    if (needs_publish) *needs_publish = (!d || !listed);
    return AO_OK;
}

/* ---- bundles ----------------------------------------------------------------- */

ao_status ao_account_set_bundle(ao_account *a, const char *jid, uint32_t device,
                                const ao_bundle *bundle) {
    if (!a || !jid || !bundle) return AO_E_ARG;
    if (bundle->profile != AO_PROFILE_LEGACY && bundle->profile != AO_PROFILE_V2)
        return AO_E_ARG;
    if (device == 0 || device > AO_DEVICE_ID_MAX) return AO_E_RANGE;
    if (!bundle->identity_key || !bundle->signed_pre_key) return AO_E_PARSE;
    /* The ratchet dereferences the signature without looking, and verifies
     * exactly 64 bytes: a bundle without one would crash the first send or
     * heal that reached the device. The host's parser refuses it too; the
     * precondition is the library's, since every host compiles it. */
    if (!bundle->signature || bundle->signature_len != AO_SIGNATURE_LEN) return AO_E_PARSE;
    /* Our own bundle is not a peer's: pinning it would list this device in
     * its own trust list and build a ratchet session with itself. */
    if (is_self(a, jid, device)) return AO_E_ARG;
    /* Distinct from a parse failure on purpose: a client that has run out of
     * pre-keys publishes exactly this, and "malformed" sent a reader hunting
     * for a wire bug that was the peer's empty <prekeys/>. */
    if (!bundle->pre_key_count) return AO_E_NO_PREKEYS;
    /* The signed pre-key's signature, checked the way the ratchet will check
     * it, before anything is recorded: a bundle that fails here would only
     * fail later in a send or a heal, and pinning its identity key first let
     * whoever served a device's first bundle choose the key it is pinned to
     * (a first sighting), and turned the genuine one into a key change. */
    ao_status vst = ao_session_verify_bundle(a->session, bundle);
    if (vst != AO_OK) return vst;

    /* Compare in the stored form, or a :2 bundle and a legacy one for the same
     * device would look like an identity change every time the peer switched. */
    uint8_t norm[AO_IDENTITY_KEY_LEN];
    ao_status st = ao_session_normalize_identity(a->session, bundle->profile,
                                                 bundle->identity_key,
                                                 bundle->identity_key_len, norm);
    if (st != AO_OK) return st;

    ao_trust_rec meta;
    ao_peer_meta_get(a->session, jid, device, &meta);

    const uint8_t *known = NULL;
    size_t known_len = 0;
    int have_known =
        ao_session_peer_identity(a->session, jid, device, &known, &known_len) == AO_OK;

    if (have_known && (known_len != sizeof norm || memcmp(known, norm, sizeof norm) != 0)) {
        /* Sticky by design: the device stays compromised until the user says
         * otherwise, so a peer cannot clear the warning by publishing again. */
        meta.trust = AO_TRUST_COMPROMISED;
        meta.profile = bundle->profile;
        memcpy(meta.new_identity, norm, sizeof norm);
        meta.new_identity_len = sizeof norm;
        ao_peer_meta_set(a->session, jid, device, &meta);
        return AO_E_UNTRUSTED;
    }

    if (meta.trust == AO_TRUST_COMPROMISED) return AO_E_UNTRUSTED;

    /* First sight of this device: pin its key now, not when a session is
     * eventually built. This is what gives the trust UI a fingerprint to show
     * before any message, lets the user decide on it, and makes the *next*
     * bundle comparable -- without it a changed key on a device we had only
     * ever fetched would pass as a first sighting. */
    if (!have_known) {
        st = ao_session_record_peer_identity(a->session, jid, device, norm, sizeof norm);
        if (st != AO_OK) return st;
    }

    /* The signature verified against the device's key, so the device is proven
     * to speak this profile: under :2 that is what the downgrade rule holds
     * it to from now on. */
    unsigned proven = meta.proven | AO_PROFILE_BIT(bundle->profile);
    if (meta.profile != bundle->profile || meta.proven != proven) {
        meta.profile = bundle->profile;
        meta.proven = proven;
        st = ao_peer_meta_set(a->session, jid, device, &meta);
        if (st != AO_OK) return st;
    }

    struct bundle_slot *slot = bundle_slot(a, jid, device, bundle->profile);
    if (!slot) return AO_E_NOMEM;
    if (slot->have) ao_bundle_free(&slot->bundle);
    slot->have = 0;
    st = bundle_copy(bundle, &slot->bundle);
    if (st != AO_OK) return st;
    slot->have = 1;
    slot->failed = 0;
    slot->used = 0;
    return AO_OK;
}

ao_status ao_account_bundle_failed(ao_account *a, const char *jid, uint32_t device,
                                   ao_profile p) {
    if (!a || !jid) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    struct bundle_slot *slot = bundle_slot(a, jid, device, p);
    if (!slot) return AO_E_NOMEM;
    slot->failed = 1;
    return AO_OK;
}

ao_status ao_account_bundle(ao_account *a, ao_profile p, ao_bundle *out) {
    if (!a) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    return ao_session_bundle(a->session, p, out);
}

/* ---- encrypt ------------------------------------------------------------------ */

void ao_encrypt_result_free(ao_encrypt_result *r) {
    if (!r) return;
    ao_encrypted_free(&r->enc);
    for (size_t i = 0; i < r->recipient_count; i++) free(r->recipients[i].jid);
    free(r->recipients);
    for (size_t i = 0; i < r->missing_bundle_count; i++) free(r->missing_bundles[i].jid);
    free(r->missing_bundles);
    for (size_t i = 0; i < r->missing_device_list_count; i++) free(r->missing_device_lists[i]);
    free(r->missing_device_lists);
    for (size_t i = 0; i < r->downgraded_count; i++) free(r->downgraded[i].jid);
    free(r->downgraded);
    memset(r, 0, sizeof *r);
}

static int addr_push(ao_address **list, size_t *count, size_t *cap,
                     const char *jid, uint32_t device) {
    if (grow((void **)list, cap, *count, sizeof **list) != 0) return -1;
    char *copy = dup_str(jid);
    if (!copy) return -1;
    (*list)[*count].jid = copy;
    (*list)[*count].device = device;
    (*count)++;
    return 0;
}

/** Pick a one-time pre-key at random: every client fetching the same published
 *  bundle and taking index 0 would drain one key and share the rest. */
static size_t pick_pre_key(size_t count) {
    if (count <= 1) return 0;
    uint32_t r = 0;
    if (RAND_bytes((uint8_t *)&r, sizeof r) != 1) return 0;
    return r % count;
}

/* The set of JIDs a message goes to: the addressees plus this account, whose
 * other devices have to be able to read what this one sent. */
struct target { const char *jid; uint32_t device; };

static int target_push(struct target **list, size_t *count, size_t *cap,
                       const char *jid, uint32_t device) {
    if (grow((void **)list, cap, *count, sizeof **list) != 0) return -1;
    (*list)[*count].jid = jid;
    (*list)[(*count)++].device = device;
    return 0;
}

/** The receiving side of the session with oneself reads the sending side's
 *  key exchange once: a throwaway key wrapped at (jid, self) is unwrapped at
 *  (jid/self, self), which builds the receiving side and consumes the one-time
 *  pre-key the exchange names, as any peer's first message would. The pre-keys
 *  are refilled, and `*bundle_changed` (may be NULL) is set when that added
 *  any: the bundle to publish no longer offers the consumed key. */
static ao_status self_consume(ao_account *a, ao_profile p, int *bundle_changed) {
    uint32_t self = ao_session_device_id(a->session);
    uint8_t key[AO_EMPTY_MESSAGE_KEY_LEN];
    memset(key, 0, sizeof key);
    uint8_t *wrapped = NULL;
    size_t wrapped_len = 0;
    int kex = 0;
    ao_status st = ao_session_encrypt_key(a->session, p, a->jid, self, key, sizeof key,
                                          &wrapped, &wrapped_len, &kex);
    if (st != AO_OK) return st;
    char *ns = self_name(a);
    if (!ns) { free(wrapped); return AO_E_NOMEM; }
    uint8_t *mk = NULL;
    size_t mk_len = 0;
    st = ao_session_decrypt_key(a->session, p, ns, self, kex, wrapped, wrapped_len, &mk, &mk_len);
    free(ns);
    free(wrapped);
    if (mk) { memset(mk, 0, mk_len); free(mk); }
    if (st != AO_OK) return st;
    unsigned added = 0;
    st = ao_session_refill_pre_keys(a->session, AO_PRE_KEY_TARGET, &added);
    if (st != AO_OK) return st;
    if (added && bundle_changed) *bundle_changed = 1;
    return AO_OK;
}

/** The session with oneself under `p`, both sides, made from our own bundle
 *  when there is none yet (is_self says why the receiving side lives
 *  elsewhere). A sending side found without its receiving side is a store
 *  from before the two were built together (the comment above): its exchange
 *  is read now if the pre-key it names is still here, and the session is
 *  replaced if that key is gone. `*bundle_changed` (may be NULL) is set when a
 *  pre-key was consumed and refilled. */
static ao_status self_session(ao_account *a, ao_profile p, int *bundle_changed) {
    uint32_t self = ao_session_device_id(a->session);
    char *ns = self_name(a);
    if (!ns) return AO_E_NOMEM;
    int sending = ao_session_exists(a->session, p, a->jid, self);
    int receiving = ao_session_exists(a->session, p, ns, self);
    free(ns);
    if (sending && receiving) return AO_OK;
    if (sending) {
        uint32_t id = 0;
        if (ao_session_pending_pre_key(a->session, p, a->jid, self, &id) == 1 &&
            ao_store_has_pre_key(ao_session_store(a->session), id)) {
            ao_status st = self_consume(a, p, bundle_changed);
            if (st == AO_OK || st == AO_E_NOMEM) return st;
            /* The one-time pre-key is here but the exchange still does not
             * read: most often the signed pre-key it names was rotated away
             * (rotation keeps the current and the previous one, and
             * libomemo-c loads the signed pre-key first). That never gets
             * better, and returning it would fail every send from now on,
             * so it is treated as an exchange nobody can read: below. */
        }
        /* The exchange cannot be read any more (its pre-key spent by a peer,
         * or the above), so the sending side goes and both are built afresh. */
        ao_session_drop(a->session, p, a->jid, self);
    }
    if (ao_session_pre_key_count(a->session) == 0) {
        unsigned added = 0;
        ao_status st = ao_session_refill_pre_keys(a->session, AO_PRE_KEY_TARGET, &added);
        if (st != AO_OK) return st;
    }
    ao_bundle own;
    ao_status st = ao_session_bundle(a->session, p, &own);
    if (st != AO_OK) return st;
    st = ao_session_start(a->session, a->jid, self, &own, pick_pre_key(own.pre_key_count));
    ao_bundle_free(&own);
    if (st != AO_OK) return st;
    return self_consume(a, p, bundle_changed);
}

/* Who a message goes to under one profile: the first half of an encryption.
 * The targets are the devices a key will be wrapped for; what stands in the
 * way of a send (missing lists and bundles) and who the downgrade rule left
 * out go into the result, which owns them. Sessions that could be started
 * from a fetched bundle are, as a retry would start them anyway. */
struct pick {
    struct target *targets;
    size_t count, cap;
    int peer_named;            /* a JID other than this account's was asked for */
    size_t missing_bundle_cap, missing_list_cap, downgraded_cap;
};

/* pick_targets' flags beyond the public AO_ENCRYPT_* ones: the legacy half of
 * a double envelope (ao_account_encrypt_dual). */
#define PICK_DUAL_LEGACY 0x100u

static void pick_free(struct pick *pk) {
    free(pk->targets);
    memset(pk, 0, sizeof *pk);
}

static ao_status pick_targets(ao_account *a, ao_profile p,
                              const char *const *jids, size_t jid_count, unsigned flags,
                              struct pick *pk, ao_encrypt_result *out) {
    uint32_t self = ao_session_device_id(a->session);
    int dual_legacy = (flags & PICK_DUAL_LEGACY) != 0;

    for (size_t i = 0; i <= jid_count; i++) {
        /* The account's own JID is walked last and exactly once, even if the
         * caller also named it. */
        const char *jid = (i == jid_count) ? a->jid : jids[i];
        if (!jid) return AO_E_ARG;
        if (i < jid_count && same_jid(jid, a->jid)) continue;
        if (i < jid_count) pk->peer_named = 1;

        const struct dl *d = dl_find(a, jid, p);
        if (!d) {
            if (grow((void **)&out->missing_device_lists, &pk->missing_list_cap,
                     out->missing_device_list_count, sizeof *out->missing_device_lists) != 0) {
                return AO_E_NOMEM;
            }
            char *copy = dup_str(jid);
            if (!copy) return AO_E_NOMEM;
            out->missing_device_lists[out->missing_device_list_count++] = copy;
            continue;
        }
        /* The double envelope's legacy half is for the devices on a legacy
         * list alone: one on the same JID's :2 list gets the :2 element,
         * whether or not it is usable there. */
        const struct dl *v2 = dual_legacy ? dl_find(a, jid, AO_PROFILE_V2) : NULL;

        int verified = peer_has_verified(a, jid);

        if (i == jid_count && !dual_legacy) {
            /* The sending device itself, listed or not: an ordinary recipient
             * whose session comes from our own bundle (self_session). Trust is
             * not asked: it is us. Under a double envelope it is a :2
             * recipient only. */
            ao_status sst = self_session(a, p, &out->bundle_changed);
            if (sst != AO_OK) return sst;
            if (target_push(&pk->targets, &pk->count, &pk->cap, a->jid, self) != 0)
                return AO_E_NOMEM;
        }

        for (size_t j = 0; j < d->count; j++) {
            uint32_t device = d->devices[j];
            if (device == self && same_jid(jid, a->jid)) continue;   /* pushed above */
            if (listed_in(v2, device)) continue;
            if (!device_usable(a, jid, device, verified)) continue;

            /* The downgrade rule (tacky_omemo.h, ao_account_encrypt): a peer's
             * device proven to speak :2 gets no legacy key, whatever the
             * legacy list says and wherever its :2 keys have gone -- unless
             * the caller lifted it for a room that goes out legacy as a whole
             * (AO_ENCRYPT_LIFT_DOWNGRADE). */
            if (p == AO_PROFILE_LEGACY && !same_jid(jid, a->jid) &&
                !(flags & AO_ENCRYPT_LIFT_DOWNGRADE)) {
                ao_trust_rec m;
                ao_peer_meta_get(a->session, jid, device, &m);
                if (m.proven & AO_PROFILE_BIT(AO_PROFILE_V2)) {
                    if (addr_push(&out->downgraded, &out->downgraded_count, &pk->downgraded_cap,
                                  jid, device) != 0) return AO_E_NOMEM;
                    continue;
                }
            }

            if (ao_session_exists(a->session, p, jid, device)) {
                if (target_push(&pk->targets, &pk->count, &pk->cap, jid, device) != 0)
                    return AO_E_NOMEM;
                continue;
            }

            struct bundle_slot *slot = bundle_find(a, jid, device, p);
            if (slot && slot->failed) continue;   /* asked for, not available */
            if (!slot || !slot->have) {
                if (addr_push(&out->missing_bundles, &out->missing_bundle_count,
                              &pk->missing_bundle_cap, jid, device) != 0) {
                    return AO_E_NOMEM;
                }
                continue;
            }

            ao_status st = ao_session_start(a->session, jid, device, &slot->bundle,
                                            pick_pre_key(slot->bundle.pre_key_count));
            slot->used = 1;
            if (st == AO_OK) {
                if (target_push(&pk->targets, &pk->count, &pk->cap, jid, device) != 0)
                    return AO_E_NOMEM;
            } else if (st == AO_E_NOMEM) {
                return AO_E_NOMEM;
            } else {
                /* A bundle that will not build a session is not going to start
                 * working on a retry, so the device is dropped rather than
                 * holding every message to this peer. */
                slot->failed = 1;
            }
        }
    }
    return AO_OK;
}

/* The second half: make the material and wrap it for each target, into
 * `out->enc` and `out->recipients`. With `kt_key` set the message is a key
 * transport -- the material is a fresh key of `kt_key_len` bytes handed back
 * through `kt_key`, the IV is fresh and there is no payload; otherwise
 * `plaintext` is sealed as the profile seals a body. Each wrap moves that
 * session's ratchet; the heartbeat count is the caller's to reset once the
 * message is certain to go (beat_sent). */
static ao_status seal(ao_account *a, ao_profile p, const struct pick *pk,
                      const uint8_t *plaintext, size_t len,
                      uint8_t *kt_key, size_t kt_key_len,
                      ao_encrypt_result *out) {
    ao_status status = AO_E_NOMEM;
    size_t recipient_cap = 0;
    uint8_t *key = NULL, *iv = NULL, *ct = NULL;
    size_t key_len = 0, iv_len = 0, ct_len = 0;
    ao_encrypted enc;
    memset(&enc, 0, sizeof enc);
    ao_status st;

    if (kt_key) {
        /* Real key material even though nothing is sealed under it here:
         * the file the caller encrypts with it is. The IV is the file's, 12
         * bytes under both profiles; :2 has no <iv/> to put it in, so there
         * it travels wrapped with the key (ao_account_key_transport). */
        iv_len = AO_MEDIA_IV_LEN;
        key_len = kt_key_len + (p == AO_PROFILE_V2 ? iv_len : 0);
        key = malloc(key_len);
        iv = malloc(iv_len);
        if (!key || !iv) goto fail;
        if (RAND_bytes(key, (int)kt_key_len) != 1 || RAND_bytes(iv, (int)iv_len) != 1) {
            status = AO_E_CRYPTO;
            goto fail;
        }
        if (p == AO_PROFILE_V2) memcpy(key + kt_key_len, iv, iv_len);
        memcpy(kt_key, key, kt_key_len);
        st = AO_OK;
    } else {
        st = ao_payload_encrypt(p, plaintext, len, &key, &key_len,
                                &iv, &iv_len, &ct, &ct_len);
    }
    if (st != AO_OK) { status = st; goto fail; }

    enc.profile = p;
    enc.sender_device_id = ao_session_device_id(a->session);
    /* One entry per target, the sending device's own among them. */
    enc.keys = calloc(pk->count ? pk->count : 1, sizeof *enc.keys);
    if (!enc.keys) goto fail;

    for (size_t i = 0; i < pk->count; i++) {
        uint8_t *wrapped = NULL;
        size_t wrapped_len = 0;
        int kex = 0;
        st = ao_session_encrypt_key(a->session, p, pk->targets[i].jid, pk->targets[i].device,
                                    key, key_len, &wrapped, &wrapped_len, &kex);
        if (st != AO_OK) { status = st; goto fail; }

        ao_key_entry *e = &enc.keys[enc.key_count];
        e->recipient_device_id = pk->targets[i].device;
        e->is_key_exchange = kex;
        e->data = wrapped;
        e->data_len = wrapped_len;
        /* :2 groups keys by JID; legacy has no place to put one. */
        if (p == AO_PROFILE_V2) {
            e->jid = dup_str(pk->targets[i].jid);
            if (!e->jid) { free(wrapped); e->data = NULL; goto fail; }
        }
        enc.key_count++;

        if (addr_push(&out->recipients, &out->recipient_count, &recipient_cap,
                      pk->targets[i].jid, pk->targets[i].device) != 0) {
            goto fail;
        }
    }

    enc.iv = iv;         enc.iv_len = iv_len;
    enc.payload = ct;    enc.payload_len = ct_len;   /* NULL: a key transport */

    /* The result owns the element from here, keys, IV and payload alike, so
     * the cleanup below must find nothing left to free. */
    out->enc = enc;
    memset(&enc, 0, sizeof enc);
    iv = NULL;
    ct = NULL;
    status = AO_OK;

fail:
    /* ao_encrypted_free owns the key entries; the payload and IV are ours. */
    enc.iv = NULL; enc.iv_len = 0;
    enc.payload = NULL; enc.payload_len = 0;
    ao_encrypted_free(&enc);
    free(iv);
    free(ct);
    if (key) { memset(key, 0, key_len); free(key); }
    return status;
}

static void beats_sent(ao_account *a, ao_profile p, const struct pick *pk) {
    for (size_t i = 0; i < pk->count; i++) {
        beat_sent(a, pk->targets[i].jid, pk->targets[i].device, p);
    }
}

/* What a failed call leaves in `out`: the lists that are its answer, and
 * nothing else. */
static void settle_result(ao_status status, ao_encrypt_result *out) {
    /* A pre-key the session with oneself consumed is consumed whatever the
     * message's fate, so the republish it asks for stays with the answer. */
    int bundle_changed = out->bundle_changed;
    if (status == AO_E_NO_RECIPIENTS) {
        /* The devices the downgrade rule left out are why there is no one to
         * address, so they stay; nothing else is an answer here. */
        ao_address *dg = out->downgraded;
        size_t dgn = out->downgraded_count;
        out->downgraded = NULL;
        out->downgraded_count = 0;
        ao_encrypt_result_free(out);
        out->downgraded = dg;
        out->downgraded_count = dgn;
        out->bundle_changed = bundle_changed;
    } else if (status != AO_OK && status != AO_E_NOT_READY) {
        ao_encrypt_result_free(out);
    } else if (status != AO_OK) {
        /* AO_E_NOT_READY has to keep the lists: they are the answer. */
        ao_encrypted_free(&out->enc);
    }
}

/* Whether some target of `pk` is a device of `jid`. */
static int reaches(const struct pick *pk, const char *jid) {
    for (size_t i = 0; i < pk->count; i++) {
        if (same_jid(pk->targets[i].jid, jid)) return 1;
    }
    return 0;
}

/* Whether some target of `pk` is a device of a peer named in `jids` (this
 * account's own JID is not a peer). */
static int reaches_named(const ao_account *a, const struct pick *pk,
                         const char *const *jids, size_t jid_count) {
    for (size_t i = 0; i < jid_count; i++) {
        if (same_jid(jids[i], a->jid)) continue;
        if (reaches(pk, jids[i])) return 1;
    }
    return 0;
}

/* The one encryption under one profile: pick the targets, make the material,
 * wrap it for each. Everything about who gets a key is the same for a
 * message and a key transport. */
static ao_status encrypt_core(ao_account *a, ao_profile p,
                              const char *const *jids, size_t jid_count, unsigned flags,
                              const uint8_t *plaintext, size_t len,
                              uint8_t *kt_key, size_t kt_key_len,
                              ao_encrypt_result *out) {
    if (!a || !out || (!plaintext && len)) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    if (jid_count && !jids) return AO_E_ARG;
    memset(out, 0, sizeof *out);

    struct pick pk;
    memset(&pk, 0, sizeof pk);
    ao_status status = pick_targets(a, p, jids, jid_count, flags, &pk, out);
    if (status == AO_OK && (out->missing_bundle_count || out->missing_device_list_count)) {
        status = AO_E_NOT_READY;
    }
    /* Peers were asked for and none of them got a key. Our own devices do not
     * count: a message only they can read was reported sent while the peer
     * could never open it (a 1:1 chat or a JET offer whose peer's only device
     * is untrusted, downgraded or without a bundle). With several peers named
     * (a room) the call goes on while one is reached, and the caller checks
     * `recipients` for the rest, as the room host does to name who is left
     * out. */
    if (status == AO_OK && pk.peer_named && !reaches_named(a, &pk, jids, jid_count))
        status = AO_E_NO_RECIPIENTS;
    if (status == AO_OK) status = seal(a, p, &pk, plaintext, len, kt_key, kt_key_len, out);
    if (status == AO_OK) beats_sent(a, p, &pk);
    pick_free(&pk);
    settle_result(status, out);
    return status;
}

ao_status ao_account_encrypt(ao_account *a, ao_profile p,
                             const char *const *jids, size_t jid_count,
                             const uint8_t *plaintext, size_t len,
                             ao_encrypt_result *out) {
    return encrypt_core(a, p, jids, jid_count, 0, plaintext, len, NULL, 0, out);
}

ao_status ao_account_encrypt_flags(ao_account *a, ao_profile p,
                                   const char *const *jids, size_t jid_count,
                                   const uint8_t *plaintext, size_t len, unsigned flags,
                                   ao_encrypt_result *out) {
    if (out) memset(out, 0, sizeof *out);
    if (flags & ~AO_ENCRYPT_LIFT_DOWNGRADE) return AO_E_ARG;
    return encrypt_core(a, p, jids, jid_count, flags, plaintext, len, NULL, 0, out);
}

ao_status ao_account_key_transport(ao_account *a, ao_profile p,
                                   const char *const *jids, size_t jid_count,
                                   uint8_t *key, size_t key_len,
                                   ao_encrypt_result *out) {
    if (out) memset(out, 0, sizeof *out);
    if (!key || (key_len != 16 && key_len != 32)) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    return encrypt_core(a, p, jids, jid_count, 0, NULL, 0, key, key_len, out);
}

ao_status ao_account_key_transport_flags(ao_account *a, ao_profile p,
                                         const char *const *jids, size_t jid_count,
                                         uint8_t *key, size_t key_len, unsigned flags,
                                         ao_encrypt_result *out) {
    if (out) memset(out, 0, sizeof *out);
    if (flags & ~AO_ENCRYPT_LIFT_DOWNGRADE) return AO_E_ARG;
    if (!key || (key_len != 16 && key_len != 32)) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    return encrypt_core(a, p, jids, jid_count, flags, NULL, 0, key, key_len, out);
}

/* ---- the double envelope ---------------------------------------------------- */

/* A session's record as it stood before a double envelope wrapped keys on it,
 * put back if the message is not going out after all. */
struct saved_session {
    char *name;         /* the ratchet address name, "<tag>/<jid>" */
    int32_t device;
    uint8_t *rec;
    size_t len;
};

static void saved_free(struct saved_session *s, size_t n) {
    for (size_t i = 0; i < n; i++) {
        free(s[i].name);
        if (s[i].rec) { memset(s[i].rec, 0, s[i].len); free(s[i].rec); }
    }
    free(s);
}

/* Copy the session record of every target of `pk` under `p` into `*saved`. */
static ao_status save_sessions(ao_account *a, ao_profile p, const struct pick *pk,
                               struct saved_session **saved, size_t *count, size_t *cap) {
    struct ao_store *s = ao_session_store(a->session);
    for (size_t i = 0; i < pk->count; i++) {
        if (grow((void **)saved, cap, *count, sizeof **saved) != 0) return AO_E_NOMEM;
        struct saved_session *e = &(*saved)[*count];
        memset(e, 0, sizeof *e);
        e->name = ao_session_address_name(p, pk->targets[i].jid);
        if (!e->name) return AO_E_NOMEM;
        e->device = (int32_t)pk->targets[i].device;
        (*count)++;
        const uint8_t *rec = NULL;
        size_t len = 0;
        if (ao_store_get_session(s, e->name, strlen(e->name), e->device, &rec, &len) != 0) {
            continue;   /* no record: nothing the wrap could have moved */
        }
        e->rec = malloc(len ? len : 1);
        if (!e->rec) return AO_E_NOMEM;
        memcpy(e->rec, rec, len);
        e->len = len;
    }
    return AO_OK;
}

/* Put every saved record back, journaled, so the host's store ends where it
 * began. -1 if one could not be (out of memory): that session has moved on. */
static int restore_sessions(ao_account *a, const struct saved_session *saved, size_t count) {
    struct ao_store *s = ao_session_store(a->session);
    int rc = 0;
    for (size_t i = 0; i < count; i++) {
        if (!saved[i].rec) continue;
        if (ao_store_put_session(s, saved[i].name, strlen(saved[i].name), saved[i].device,
                                 saved[i].rec, saved[i].len) != 0) rc = -1;
    }
    return rc;
}

ao_status ao_account_encrypt_dual(ao_account *a, const char *const *jids, size_t jid_count,
                                  const uint8_t *v2_plaintext, size_t v2_len,
                                  const uint8_t *legacy_plaintext, size_t legacy_len,
                                  ao_encrypt_result *v2_out, ao_encrypt_result *legacy_out) {
    if (v2_out) memset(v2_out, 0, sizeof *v2_out);
    if (legacy_out) memset(legacy_out, 0, sizeof *legacy_out);
    if (!a || !v2_out || !legacy_out) return AO_E_ARG;
    if ((!v2_plaintext && v2_len) || (!legacy_plaintext && legacy_len)) return AO_E_ARG;
    if (jid_count && !jids) return AO_E_ARG;

    struct pick v2, legacy;
    memset(&v2, 0, sizeof v2);
    memset(&legacy, 0, sizeof legacy);
    struct saved_session *saved = NULL;
    size_t saved_count = 0, saved_cap = 0;

    /* Both halves are chosen, and both must be ready, before either wraps a
     * key: a message held for one profile's missing bundle has moved no
     * ratchet of the other's. */
    ao_status status = pick_targets(a, AO_PROFILE_V2, jids, jid_count, 0, &v2, v2_out);
    if (status == AO_OK) {
        status = pick_targets(a, AO_PROFILE_LEGACY, jids, jid_count, PICK_DUAL_LEGACY,
                              &legacy, legacy_out);
    }
    if (status == AO_OK &&
        (v2_out->missing_bundle_count || v2_out->missing_device_list_count ||
         legacy_out->missing_bundle_count || legacy_out->missing_device_list_count)) {
        status = AO_E_NOT_READY;
    }
    /* Every peer named has to be reached, under one profile or the other. */
    for (size_t i = 0; status == AO_OK && i < jid_count; i++) {
        if (!jids[i]) { status = AO_E_ARG; break; }
        if (same_jid(jids[i], a->jid)) continue;
        if (!reaches(&v2, jids[i]) && !reaches(&legacy, jids[i])) status = AO_E_NO_RECIPIENTS;
    }

    if (status == AO_OK) status = save_sessions(a, AO_PROFILE_V2, &v2, &saved, &saved_count, &saved_cap);
    if (status == AO_OK) {
        status = save_sessions(a, AO_PROFILE_LEGACY, &legacy, &saved, &saved_count, &saved_cap);
    }
    if (status == AO_OK) {
        /* The :2 half always has a target, this very device; the legacy half
         * goes out only when some device is on a legacy list alone. */
        status = seal(a, AO_PROFILE_V2, &v2, v2_plaintext, v2_len, NULL, 0, v2_out);
        if (status == AO_OK && legacy.count) {
            status = seal(a, AO_PROFILE_LEGACY, &legacy, legacy_plaintext, legacy_len,
                          NULL, 0, legacy_out);
        }
        if (status != AO_OK) {
            /* A message that does not go out moves no ratchet: the sessions
             * the first half wrapped on are put back as they were. */
            restore_sessions(a, saved, saved_count);
        } else {
            beats_sent(a, AO_PROFILE_V2, &v2);
            beats_sent(a, AO_PROFILE_LEGACY, &legacy);
        }
    }

    saved_free(saved, saved_count);
    pick_free(&v2);
    pick_free(&legacy);
    if (status != AO_OK) {
        /* The downgraded devices are the legacy half's, and the lists of a
         * not-ready answer are each half's own. */
        if (status == AO_E_NO_RECIPIENTS) {
            ao_encrypt_result_free(v2_out);
        } else {
            settle_result(status, v2_out);
        }
        settle_result(status, legacy_out);
    }
    return status;
}

/* ---- decrypt -------------------------------------------------------------------- */

void ao_decrypt_result_free(ao_decrypt_result *r) {
    if (!r) return;
    if (r->plaintext) {
        memset(r->plaintext, 0, r->plaintext_len);
        free(r->plaintext);
    }
    memset(r, 0, sizeof *r);
}

/**
 * Our key entry in a parsed message.
 *
 * :2 groups keys by JID, so a device id alone can collide between two
 * recipients. Prefer the entry addressed to this account, and fall back to a
 * device match for legacy, which has no JIDs to match on.
 */
static const ao_key_entry *key_for_us(const ao_encrypted *e, const char *jid, uint32_t device) {
    const ao_key_entry *fallback = NULL;
    for (size_t i = 0; i < e->key_count; i++) {
        if (e->keys[i].recipient_device_id != device) continue;
        if (e->keys[i].jid && same_jid(e->keys[i].jid, jid)) return &e->keys[i];
        if (!e->keys[i].jid && !fallback) fallback = &e->keys[i];
    }
    return fallback;
}

/* A message from a peer's device (or another of ours) decrypted: the device
 * was active at `when`, the message's time as the caller vouches for it, and
 * never later than `now`. Only forward, and only in steps of AO_ACTIVE_STEP,
 * so a chat does not rewrite the row with every message. The first message
 * is also a first sighting, for a row ao_account_note_seen has not stamped. */
static void stamp_active(ao_account *a, const char *jid, uint32_t device,
                         int64_t when, int64_t now) {
    if (now <= 0) return;
    if (when <= 0 || when > now) when = now;
    ao_trust_rec r;
    ao_peer_meta_get(a->session, jid, device, &r);
    int changed = 0;
    if (r.first_seen == 0) { r.first_seen = now; changed = 1; }
    /* As a difference, not a sum: a row's time near INT64_MAX (not one
     * this library wrote, but one the store could hand back) must not
     * overflow the comparison. Both are non-negative, so the difference
     * cannot. */
    if (r.last_active == 0 || when - r.last_active >= AO_ACTIVE_STEP) {
        r.last_active = when;
        changed = 1;
    }
    if (changed) ao_peer_meta_set(a->session, jid, device, &r);
}

ao_status ao_account_decrypt(ao_account *a, const char *sender_jid,
                             const ao_encrypted *e,
                             ao_decrypt_result *out) {
    return ao_account_decrypt_at(a, sender_jid, e, 0, (int64_t)time(NULL), out);
}

ao_status ao_account_decrypt_at(ao_account *a, const char *sender_jid,
                                const ao_encrypted *e, int64_t when, int64_t now,
                                ao_decrypt_result *out) {
    if (!a || !sender_jid || !e || !out) return AO_E_ARG;
    memset(out, 0, sizeof *out);
    /* Set once the ratchet has read a peer device's key: what stamp_active
     * records, if the rest of the message holds. */
    int from_peer = 0;

    ao_status st;
    ao_status status;
    uint8_t *mk = NULL;
    size_t mk_len = 0;

    out->profile = e->profile;
    out->sender_device = e->sender_device_id;

    if (e->profile != AO_PROFILE_LEGACY && e->profile != AO_PROFILE_V2) {
        status = AO_E_ARG;
        goto done;
    }
    if (e->sender_device_id == 0 || e->sender_device_id > AO_DEVICE_ID_MAX) {
        status = AO_E_RANGE;
        goto done;
    }

    const ao_key_entry *mine = key_for_us(e, a->jid, ao_session_device_id(a->session));
    if (!mine) { status = AO_E_NOT_FOR_US; goto done; }
    /* The XML parser used to guarantee this; now the host builds the struct,
     * and an empty <key/> must not reach the ratchet as a zero-length buffer. */
    if (!mine->data || mine->data_len == 0) { status = AO_E_PARSE; goto done; }

    /* A message this very device sent, read back (from the archive, or as the
     * server's echo): its key for us was wrapped by the session with oneself
     * (self_name says how the two sides are kept apart). A key exchange from
     * our own id under another identity -- one regenerated with the id kept,
     * two installations sharing a directory -- is not ours to read and not a
     * broken session; nor is a self message the receiving side cannot open:
     * neither is a reason to heal against our own bundle. A legacy message
     * from a foreign device that happens to carry our id is not this case:
     * the sender JID differs, and it takes the ratchet path below. */
    if (is_self(a, sender_jid, e->sender_device_id)) {
        if (mine->is_key_exchange) {
            uint8_t claimed[AO_IDENTITY_KEY_LEN];
            const uint8_t *own = NULL;
            size_t own_len = 0;
            if (ao_session_key_exchange_identity(a->session, e->profile, mine->data,
                                                 mine->data_len, claimed) != AO_OK) {
                status = AO_E_PARSE;
                goto done;
            }
            if (ao_store_get_identity_public(ao_session_store(a->session), &own, &own_len) != 0 ||
                own_len != sizeof claimed || memcmp(own, claimed, sizeof claimed) != 0) {
                status = AO_E_NOT_FOR_US;
                goto done;
            }
        }
        char *ns = self_name(a);
        if (!ns) { status = AO_E_NOMEM; goto done; }
        st = ao_session_decrypt_key(a->session, e->profile, ns, e->sender_device_id,
                                    mine->is_key_exchange, mine->data, mine->data_len,
                                    &mk, &mk_len);
        free(ns);
        if (st == AO_E_DUPLICATE || st == AO_E_NOMEM) { status = st; goto done; }
        if (st != AO_OK) { status = AO_E_NOT_FOR_US; goto done; }
        if (mine->is_key_exchange) {
            /* Our own key exchange consumed one of our one-time pre-keys, as
             * anyone's would. */
            unsigned added = 0;
            if (ao_session_refill_pre_keys(a->session, AO_PRE_KEY_TARGET, &added) == AO_OK &&
                added > 0) {
                out->bundle_changed = 1;
            }
        }
        out->sender_trust = AO_TRUST_TRUSTED;
        ao_session_fingerprint(a->session, out->sender_fingerprint, sizeof out->sender_fingerprint);
        goto payload;
    }

    ao_trust_rec meta;
    ao_peer_meta_get(a->session, sender_jid, e->sender_device_id, &meta);

    /* A key exchange carries the sender's identity key, so it can be checked
     * against the one on record *before* the ratchet accepts it. Letting
     * libomemo-c's trust-on-first-use decide would record the new key and then
     * there would be nothing left to compare against. */
    if (mine->is_key_exchange) {
        uint8_t claimed[AO_IDENTITY_KEY_LEN];
        if (ao_session_key_exchange_identity(a->session, e->profile, mine->data,
                                             mine->data_len, claimed) == AO_OK) {
            const uint8_t *known = NULL;
            size_t known_len = 0;
            if (ao_session_peer_identity(a->session, sender_jid, e->sender_device_id,
                                         &known, &known_len) == AO_OK &&
                (known_len != sizeof claimed || memcmp(known, claimed, sizeof claimed) != 0)) {
                meta.trust = AO_TRUST_COMPROMISED;
                meta.profile = e->profile;
                memcpy(meta.new_identity, claimed, sizeof claimed);
                meta.new_identity_len = sizeof claimed;
                ao_peer_meta_set(a->session, sender_jid, e->sender_device_id, &meta);
                out->sender_trust = AO_TRUST_COMPROMISED;
                out->trust_changed = 1;
                ao_fingerprint(claimed, sizeof claimed,
                               out->sender_fingerprint, sizeof out->sender_fingerprint);
                status = AO_E_UNTRUSTED;
                goto done;
            }
        }
    }

    if (meta.trust == AO_TRUST_UNTRUSTED || meta.trust == AO_TRUST_COMPROMISED) {
        out->sender_trust = meta.trust;
        status = AO_E_UNTRUSTED;
        goto done;
    }

    /* Whether the device had a key on record before the ratchet ran. */
    int have_known = have_peer_identity(a, sender_jid, e->sender_device_id);

    st = ao_session_decrypt_key(a->session, e->profile, sender_jid, e->sender_device_id,
                                mine->is_key_exchange, mine->data, mine->data_len,
                                &mk, &mk_len);
    if (st != AO_OK) {
        /* The ratchet records the sender's identity from a key exchange
         * before it has verified a byte of it. For a device seen for the
         * first time that turns an unauthenticated claim into the pin, and
         * the device's genuine first message into a "key changed" alarm. A
         * key exchange that did not authenticate pins nothing; a session row
         * it left half-built goes the same way. */
        if (mine->is_key_exchange && !have_known) {
            struct ao_store *s = ao_session_store(a->session);
            ao_store_remove_peer_identity(s, sender_jid, strlen(sender_jid),
                                          (int32_t)e->sender_device_id);
            ao_session_drop(a->session, e->profile, sender_jid, e->sender_device_id);
        }
        status = st;
        goto done;
    }

    /* The ratchet authenticated the message under this profile's framing and
     * key schedule: the device is proven to speak it. A device's first
     * message builds its trust row here; a first :2 one from a device known
     * under legacy changes the row too (what it speaks is on the trust list).
     * Only what the trust list shows is a change to tell: the row made, or a
     * profile newly proven that the device's list did not already show it
     * under (its `profiles`), or :2 (what the downgrade rule reads). A row
     * from before the library kept proofs gains its legacy bit on the first
     * legacy message after the upgrade, which shows nothing new -- told, it
     * was one <TrustList> per known device at once. */
    {
        const uint8_t *row = NULL;
        size_t row_len = 0;
        int had_row = ao_store_get_trust(ao_session_store(a->session), sender_jid,
                                         strlen(sender_jid), (int32_t)e->sender_device_id,
                                         &row, &row_len) == 0;
        int newly = !(meta.proven & AO_PROFILE_BIT(e->profile));
        if (ao_peer_mark_profile(a->session, sender_jid, e->sender_device_id, e->profile, 1) &&
            (!had_row || (newly && (e->profile == AO_PROFILE_V2 ||
                                    !listed_in(dl_find(a, sender_jid, e->profile),
                                               e->sender_device_id)))))
            out->trust_changed = 1;
    }
    from_peer = 1;
    if (beat_received(a, sender_jid, e->sender_device_id, e->profile) >= AO_HEARTBEAT_AFTER)
        out->heartbeat_due = 1;

    if (mine->is_key_exchange) {
        out->session_established = 1;
        /* The sender repeats this exchange in everything it sends until it
         * reads something of ours; the host answers with an empty message
         * (ack_due). A base key that will not come out -- the ratchet has just
         * read the message, so it should -- is answered all the same. */
        uint8_t base[AO_BASE_KEY_LEN];
        if (ao_session_key_exchange_base_key(a->session, e->profile, mine->data, mine->data_len,
                                             base) != AO_OK ||
            kex_received(a, sender_jid, e->sender_device_id, e->profile, base)) {
            out->ack_due = 1;
        }
        /* The exchange consumed a one-time pre-key. Refill now so the published
         * bundle does not quietly run down to nothing. */
        unsigned added = 0;
        if (ao_session_refill_pre_keys(a->session, AO_PRE_KEY_TARGET, &added) == AO_OK &&
            added > 0) {
            out->bundle_changed = 1;
        }
    }

    out->sender_trust = ao_account_trust(a, sender_jid, e->sender_device_id);
    {
        const uint8_t *key = NULL;
        size_t key_len = 0;
        if (ao_session_peer_identity(a->session, sender_jid, e->sender_device_id,
                                     &key, &key_len) == AO_OK) {
            ao_fingerprint(key, key_len, out->sender_fingerprint,
                           sizeof out->sender_fingerprint);
        }
    }

payload:
    if (e->payload_len == 0) {
        /* A key-transport message: it exists to move the ratchet, and there is
         * nothing to show the user -- but the key it moved is handed back,
         * since a JET transfer's file is sealed under exactly that key. */
        out->is_key_transport = 1;
        out->plaintext = malloc(mk_len ? mk_len : 1);
        if (!out->plaintext) { status = AO_E_NOMEM; goto done; }
        memcpy(out->plaintext, mk, mk_len);
        out->plaintext_len = mk_len;
        status = AO_OK;
        goto done;
    }

    status = ao_payload_decrypt(e->profile, mk, mk_len, e->iv, e->iv_len,
                                e->payload, e->payload_len,
                                &out->plaintext, &out->plaintext_len);
    /* The ratchet opened the key and has moved on; only the payload failed its
     * tag (:2's HMAC, legacy's GCM). Someone altered the message, and the
     * session is as good as it was: not AO_E_CRYPTO, which the host answers
     * with a heal. */
    if (status == AO_E_CRYPTO) status = AO_E_PAYLOAD;

done:
    if (status == AO_OK && from_peer)
        stamp_active(a, sender_jid, e->sender_device_id, when, now);
    if (mk) { memset(mk, 0, mk_len); free(mk); }
    return status;
}

/* ---- empty messages --------------------------------------------------------------- */

/* An empty OMEMO message for one device, over the session that exists with it
 * under `p` (a heal has just built it): an <encrypted/> with one key and no
 * <payload/>, what a heal, a heartbeat and the answer to a key exchange all
 * are. Its material follows each profile's rule, the old stack's too:
 *
 *   legacy  32 random bytes (a key and a tag's worth, as a body's would be)
 *           and a random 12-byte <iv/>. Nothing is sealed under either, but
 *           XEP-0384 0.3's element has the <iv/> in its header, and a parser
 *           that follows it (the old stack's among them) refuses one without.
 *   :2      32 zero bytes, XEP-0384's empty message: no <iv/> on the element
 *           (the profile has none), and a length no JET key || IV of this
 *           library's has (28 or 44, ao_account_key_transport), so a reader
 *           cannot take it for a file key.
 *
 * `out` is the caller's, zeroed; it is filled only on AO_OK. */
static ao_status empty_message(ao_account *a, ao_profile p, const char *jid, uint32_t device,
                               ao_encrypted *out) {
    uint8_t key[AO_EMPTY_MESSAGE_KEY_LEN];
    uint8_t *iv = NULL;
    size_t iv_len = 0;
    memset(key, 0, sizeof key);
    if (p == AO_PROFILE_LEGACY) {
        iv_len = AO_MEDIA_IV_LEN;
        iv = malloc(iv_len);
        if (!iv) return AO_E_NOMEM;
        if (RAND_bytes(key, (int)sizeof key) != 1 || RAND_bytes(iv, (int)iv_len) != 1) {
            memset(key, 0, sizeof key);
            free(iv);
            return AO_E_CRYPTO;
        }
    }

    uint8_t *wrapped = NULL;
    size_t wrapped_len = 0;
    int kex = 0;
    ao_status st = ao_session_encrypt_key(a->session, p, jid, device, key, sizeof key,
                                          &wrapped, &wrapped_len, &kex);
    memset(key, 0, sizeof key);
    if (st != AO_OK) { free(iv); return st; }
    beat_sent(a, jid, device, p);

    ao_key_entry *entry = calloc(1, sizeof *entry);
    if (!entry) { free(wrapped); free(iv); return AO_E_NOMEM; }
    entry->recipient_device_id = device;
    entry->is_key_exchange = kex;
    entry->data = wrapped;
    entry->data_len = wrapped_len;
    if (p == AO_PROFILE_V2) {
        entry->jid = dup_str(jid);
        if (!entry->jid) { free(wrapped); free(entry); free(iv); return AO_E_NOMEM; }
    }

    out->profile = p;
    out->sender_device_id = ao_session_device_id(a->session);
    out->keys = entry;
    out->key_count = 1;
    out->iv = iv;
    out->iv_len = iv_len;
    /* No <payload/>: that is what makes this a key-transport message. */
    return AO_OK;
}

/* ---- healing --------------------------------------------------------------------- */

ao_status ao_account_heal(ao_account *a, ao_profile p, const char *jid, uint32_t device,
                          int64_t now, ao_encrypted *out) {
    if (!out) return AO_E_ARG;
    memset(out, 0, sizeof *out);   /* before any refusal: the caller frees it either way */
    if (!a || !jid) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    if (is_self(a, jid, device)) return AO_E_ARG;   /* no session with oneself to rebuild */

    ao_trust_rec meta;
    ao_peer_meta_get(a->session, jid, device, &meta);
    if (meta.trust == AO_TRUST_UNTRUSTED || meta.trust == AO_TRUST_COMPROMISED)
        return AO_E_UNTRUSTED;

    /* Two clients that both decide the session is broken will each rebuild it
     * from the other's heal, forever. The window is what breaks the loop. */
    struct heal_slot *h = heal_find(a, jid, device, p);
    /* A `now` before the last heal is a host clock stepped backwards, not a
     * heal still in its window: the window is over. */
    if (h && now >= h->when && now - h->when < AO_HEAL_WINDOW_SECONDS) return AO_E_THROTTLED;

    struct bundle_slot *slot = bundle_find(a, jid, device, p);
    /* A heal is always a profile's own: the bundle it builds from says which
     * session is replaced, and it has to be the one that broke. */
    /* A bundle already used is the one that produced the session now being
     * healed, so it is no evidence that anything has changed. */
    if (!slot || !slot->have || slot->used) return AO_E_NOT_READY;

    /* Only the session goes, and only once its replacement is built: the
     * ratchet stores the new state over the old one (which it keeps as a
     * previous state) when the bundle processes, and writes nothing when it
     * does not, so a bundle that fails leaves the working session in place
     * rather than the device with none. The pin stays: the bundle's identity
     * was checked against it when the bundle was set, and the ratchet checks
     * it again as it builds. Forgetting the pin here would leave the trust
     * row standing over nothing when the rebuild fails, and the next key seen
     * for the device -- anyone's -- would be pinned under it as a first
     * sighting. */
    ao_status st = ao_session_start(a->session, jid, device, &slot->bundle,
                                    pick_pre_key(slot->bundle.pre_key_count));
    slot->used = 1;
    if (st != AO_OK) return st;

    st = empty_message(a, p, jid, device, out);
    if (st != AO_OK) return st;

    if (!h) {
        if (grow((void **)&a->heals, &a->heal_cap, a->heal_count, sizeof *a->heals) != 0) {
            return AO_OK;   /* the message is built; failing to throttle is not fatal */
        }
        h = &a->heals[a->heal_count];
        memset(h, 0, sizeof *h);
        h->jid = dup_str(jid);
        if (!h->jid) return AO_OK;
        h->device = device;
        h->profile = p;
        a->heal_count++;
    }
    h->when = now;
    return AO_OK;
}

/* ---- heartbeat ------------------------------------------------------------------- */

ao_status ao_account_heartbeat(ao_account *a, ao_profile p, const char *jid, uint32_t device,
                               ao_encrypted *out) {
    if (!out) return AO_E_ARG;
    memset(out, 0, sizeof *out);   /* before any refusal: the caller frees it either way */
    if (!a || !jid) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;
    if (is_self(a, jid, device)) return AO_E_ARG;
    if (!ao_session_exists(a->session, p, jid, device)) return AO_E_NO_SESSION;

    /* The same message a heal sends, over the session already there: what
     * moves the peer is the ratchet message itself. */
    return empty_message(a, p, jid, device, out);
}

/* ---- key schedule ----------------------------------------------------------------- */

ao_status ao_account_maintain(ao_account *a, int64_t now, int *bundle_changed) {
    if (!a) return AO_E_ARG;
    if (bundle_changed) *bundle_changed = 0;

    int64_t rotated = ao_session_signed_pre_key_rotated_at(a->session);
    if (now - rotated >= AO_SIGNED_PRE_KEY_ROTATE_SECONDS) {
        ao_status st = ao_session_rotate_signed_pre_key(a->session, now);
        if (st != AO_OK) return st;
        if (bundle_changed) *bundle_changed = 1;
    }

    unsigned added = 0;
    ao_status st = ao_session_refill_pre_keys(a->session, AO_PRE_KEY_TARGET, &added);
    if (st != AO_OK) return st;
    if (added && bundle_changed) *bundle_changed = 1;
    return AO_OK;
}
