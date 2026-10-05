/* Encoding for persisted records. See record.h for the shape.
 *
 * Lengths are big-endian u32 and every variable field is length-prefixed, so a
 * truncated or reordered blob is detected rather than misparsed. The header
 * carries a format version: a future change must be *recognisable*, because a
 * ratchet record read as the wrong shape is indistinguishable from a working
 * session until the first message fails to decrypt.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "record.h"

static const uint8_t AO_REC_MAGIC[4] = { 'A', 'O', 'R', '1' };

/* ---- primitives ---------------------------------------------------------- */

static void put_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static void put_u64(uint8_t *p, uint64_t v) {
    put_u32(p, (uint32_t)(v >> 32));
    put_u32(p + 4, (uint32_t)v);
}

static uint32_t get_u32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 |
           (uint32_t)p[2] << 8  | (uint32_t)p[3];
}

/* A cursor over the record body. Every read is bounds-checked against the end,
 * so a hostile or truncated blob cannot walk off the buffer. */
struct cur {
    const uint8_t *p, *end;
    int bad;
};

static uint32_t cur_u32(struct cur *c) {
    if (c->bad || (size_t)(c->end - c->p) < 4) { c->bad = 1; return 0; }
    uint32_t v = get_u32(c->p);
    c->p += 4;
    return v;
}

static uint64_t cur_u64(struct cur *c) {
    uint64_t hi = cur_u32(c);
    uint64_t lo = cur_u32(c);
    return hi << 32 | lo;
}

static const uint8_t *cur_bytes(struct cur *c, size_t n) {
    if (c->bad || (size_t)(c->end - c->p) < n) { c->bad = 1; return NULL; }
    const uint8_t *v = c->p;
    c->p += n;
    return v;
}

/* Length-prefixed field, bounded by `max` so a bad length cannot make us
 * trust an absurd size before the range check catches it. */
static const uint8_t *cur_field_max(struct cur *c, size_t *len, uint32_t max) {
    uint32_t n = cur_u32(c);
    if (c->bad || n > max) { c->bad = 1; *len = 0; return NULL; }
    *len = n;
    /* A zero-length field is legal and yields a non-NULL pointer at the cursor,
     * so "empty" and "absent" stay distinguishable. */
    const uint8_t *v = c->p;
    if (!cur_bytes(c, n)) return NULL;
    return v;
}

/* Names and keys: the wire bound. */
static const uint8_t *cur_field(struct cur *c, size_t *len) {
    return cur_field_max(c, len, AO_FIELD_MAX);
}

/* A record's data: the record bound (tacky_omemo.h, AO_RECORD_MAX), since a
 * session record a peer has made us grow past AO_FIELD_MAX is still ours and
 * must read back. */
static const uint8_t *cur_data(struct cur *c, size_t *len) {
    return cur_field_max(c, len, AO_RECORD_MAX);
}

/* Allocate a record buffer with the header already written. */
static uint8_t *alloc_rec(ao_record_kind kind, size_t body, size_t *out_len) {
    uint8_t *b = calloc(AO_REC_HEADER_LEN + body, 1);
    if (!b) return NULL;
    memcpy(b, AO_REC_MAGIC, sizeof AO_REC_MAGIC);
    b[4] = (uint8_t)kind;
    *out_len = AO_REC_HEADER_LEN + body;
    return b;
}

static int kind_valid(unsigned k) {
    switch (k) {
    case AO_REC_IDENTITY:
    case AO_REC_PRE_KEY:
    case AO_REC_SIGNED_PRE_KEY:
    case AO_REC_SESSION:
    case AO_REC_PEER_IDENTITY:
    case AO_REC_TRUST:
        return 1;
    default:
        return 0;
    }
}

static int kind_addressed(ao_record_kind k) {
    return k == AO_REC_SESSION || k == AO_REC_PEER_IDENTITY || k == AO_REC_TRUST;
}

/* ---- decode -------------------------------------------------------------- */

ao_status ao_rec_decode(const uint8_t *buf, size_t len, ao_rec_view *out) {
    if (!buf || !out) return AO_E_ARG;
    memset(out, 0, sizeof *out);
    if (len < AO_REC_HEADER_LEN) return AO_E_PARSE;
    if (memcmp(buf, AO_REC_MAGIC, sizeof AO_REC_MAGIC) != 0) return AO_E_PARSE;
    if (!kind_valid(buf[4])) return AO_E_PARSE;

    out->kind = (ao_record_kind)buf[4];
    struct cur c = { buf + AO_REC_HEADER_LEN, buf + len, 0 };

    switch (out->kind) {
    case AO_REC_IDENTITY:
        out->device_id = cur_u32(&c);
        out->spk_id = cur_u32(&c);
        out->next_pre_key_id = cur_u32(&c);
        out->flags = cur_u32(&c);
        out->spk_rotated_at = (int64_t)cur_u64(&c);
        out->pub = cur_field(&c, &out->pub_len);
        out->prv = cur_field(&c, &out->prv_len);
        break;

    case AO_REC_PRE_KEY:
    case AO_REC_SIGNED_PRE_KEY:
        out->id = cur_u32(&c);
        out->data = cur_data(&c, &out->data_len);
        break;

    case AO_REC_SESSION:
    case AO_REC_PEER_IDENTITY:
    case AO_REC_TRUST: {
        out->device = (int32_t)cur_u32(&c);
        size_t n = 0;
        out->name = (const char *)cur_field(&c, &n);
        out->name_len = n;
        out->data = cur_data(&c, &out->data_len);
        break;
    }
    }

    if (c.bad) return AO_E_PARSE;
    /* Trailing bytes mean this is not the record it claims to be. */
    if (c.p != c.end) return AO_E_PARSE;
    return AO_OK;
}

/* ---- encode -------------------------------------------------------------- */

ao_status ao_rec_encode_identity(const ao_rec_identity *in, uint8_t **out, size_t *out_len) {
    if (!in || !in->pub || !in->prv || !out || !out_len) return AO_E_ARG;
    if (in->pub_len > AO_FIELD_MAX || in->prv_len > AO_FIELD_MAX) return AO_E_RANGE;

    uint8_t *b = alloc_rec(AO_REC_IDENTITY,
                           4 + 4 + 4 + 4 + 8 + 4 + in->pub_len + 4 + in->prv_len, out_len);
    if (!b) return AO_E_NOMEM;

    uint8_t *p = b + AO_REC_HEADER_LEN;
    put_u32(p, in->device_id);            p += 4;
    put_u32(p, in->spk_id);               p += 4;
    put_u32(p, in->next_pre_key_id);      p += 4;
    put_u32(p, in->flags);                p += 4;
    put_u64(p, (uint64_t)in->spk_rotated_at); p += 8;
    put_u32(p, (uint32_t)in->pub_len);    p += 4;
    memcpy(p, in->pub, in->pub_len);      p += in->pub_len;
    put_u32(p, (uint32_t)in->prv_len);    p += 4;
    memcpy(p, in->prv, in->prv_len);

    *out = b;
    return AO_OK;
}

ao_status ao_rec_encode_keyed(ao_record_kind kind, uint32_t id,
                              const uint8_t *rec, size_t len,
                              uint8_t **out, size_t *out_len) {
    if (!rec || !out || !out_len) return AO_E_ARG;
    if (kind != AO_REC_PRE_KEY && kind != AO_REC_SIGNED_PRE_KEY) return AO_E_ARG;
    if (len > AO_RECORD_MAX) return AO_E_RANGE;

    uint8_t *b = alloc_rec(kind, 4 + 4 + len, out_len);
    if (!b) return AO_E_NOMEM;

    uint8_t *p = b + AO_REC_HEADER_LEN;
    put_u32(p, id);             p += 4;
    put_u32(p, (uint32_t)len);  p += 4;
    memcpy(p, rec, len);

    *out = b;
    return AO_OK;
}

ao_status ao_rec_encode_addressed(ao_record_kind kind,
                                  const char *name, size_t name_len, int32_t device,
                                  const uint8_t *rec, size_t len,
                                  uint8_t **out, size_t *out_len) {
    if (!name || !rec || !out || !out_len) return AO_E_ARG;
    if (!kind_addressed(kind)) return AO_E_ARG;
    if (len > AO_RECORD_MAX || name_len > AO_FIELD_MAX) return AO_E_RANGE;

    uint8_t *b = alloc_rec(kind, 4 + 4 + name_len + 4 + len, out_len);
    if (!b) return AO_E_NOMEM;

    uint8_t *p = b + AO_REC_HEADER_LEN;
    put_u32(p, (uint32_t)device);    p += 4;
    put_u32(p, (uint32_t)name_len);  p += 4;
    memcpy(p, name, name_len);       p += name_len;
    put_u32(p, (uint32_t)len);       p += 4;
    memcpy(p, rec, len);

    *out = b;
    return AO_OK;
}

/* ---- keys ---------------------------------------------------------------- */

/* ---- trust payload --------------------------------------------------------
 *
 * Versioned like the records that carry it. An unknown version is refused
 * rather than guessed at: reading a trust state wrong means either showing a
 * verified device as unverified, or the reverse, and only one of those is
 * merely annoying.
 */

/* Version 2 appends first_seen and last_active (two u64s after the key
 * field). A version-1 row -- everything written before them -- still reads,
 * with both times 0; it is rewritten as version 2 at its next change. */
#define AO_TRUST_VERSION 2
#define AO_TRUST_VERSION_NO_TIMES 1
#define AO_TRUST_HEAD 4   /* version, trust, profile, proven profiles */
#define AO_TRUST_TIMES 16 /* first_seen, last_active */
#define AO_PROVEN_ALL (AO_PROFILE_BIT(AO_PROFILE_LEGACY) | AO_PROFILE_BIT(AO_PROFILE_V2))

static int trust_valid(unsigned t) {
    return t == AO_TRUST_UNDECIDED || t == AO_TRUST_TRUSTED ||
           t == AO_TRUST_UNTRUSTED || t == AO_TRUST_COMPROMISED;
}

ao_status ao_trust_encode(const ao_trust_rec *in, uint8_t **out, size_t *out_len) {
    if (!in || !out || !out_len) return AO_E_ARG;
    if (!trust_valid((unsigned)in->trust)) return AO_E_ARG;
    if (in->profile != 0 && in->profile != AO_PROFILE_LEGACY && in->profile != AO_PROFILE_V2)
        return AO_E_ARG;
    if (in->new_identity_len != 0 && in->new_identity_len != AO_IDENTITY_KEY_LEN) return AO_E_ARG;
    if (in->proven & ~AO_PROVEN_ALL) return AO_E_ARG;

    if (in->first_seen < 0 || in->last_active < 0) return AO_E_ARG;

    size_t len = AO_TRUST_HEAD + 4 + in->new_identity_len + AO_TRUST_TIMES;
    uint8_t *b = calloc(len, 1);
    if (!b) return AO_E_NOMEM;

    b[0] = AO_TRUST_VERSION;
    b[1] = (uint8_t)in->trust;
    b[2] = (uint8_t)in->profile;
    /* The byte was reserved (always 0) before it carried this, so a row
     * written then reads as "nothing proven", which is what it is. */
    b[3] = (uint8_t)in->proven;
    put_u32(b + AO_TRUST_HEAD, (uint32_t)in->new_identity_len);
    if (in->new_identity_len) {
        memcpy(b + AO_TRUST_HEAD + 4, in->new_identity, in->new_identity_len);
    }
    uint8_t *t = b + AO_TRUST_HEAD + 4 + in->new_identity_len;
    put_u64(t, (uint64_t)in->first_seen);
    put_u64(t + 8, (uint64_t)in->last_active);

    *out = b;
    *out_len = len;
    return AO_OK;
}

ao_status ao_trust_decode(const uint8_t *buf, size_t len, ao_trust_rec *out) {
    if (!buf || !out) return AO_E_ARG;
    memset(out, 0, sizeof *out);
    if (len < AO_TRUST_HEAD) return AO_E_PARSE;
    if (buf[0] != AO_TRUST_VERSION && buf[0] != AO_TRUST_VERSION_NO_TIMES) return AO_E_PARSE;
    if (!trust_valid(buf[1])) return AO_E_PARSE;
    if (buf[2] != 0 && buf[2] != AO_PROFILE_LEGACY && buf[2] != AO_PROFILE_V2)
        return AO_E_PARSE;

    if (buf[3] & ~AO_PROVEN_ALL) return AO_E_PARSE;

    out->trust = (ao_trust)buf[1];
    out->profile = (ao_profile)buf[2];
    out->proven = buf[3];

    struct cur c = { buf + AO_TRUST_HEAD, buf + len, 0 };
    size_t klen = 0;
    const uint8_t *key = cur_field(&c, &klen);
    if (buf[0] == AO_TRUST_VERSION) {
        uint64_t first = cur_u64(&c), last = cur_u64(&c);
        /* A time past INT64_MAX is no time this library wrote. */
        if (first > INT64_MAX || last > INT64_MAX) return AO_E_PARSE;
        out->first_seen = (int64_t)first;
        out->last_active = (int64_t)last;
    }
    if (c.bad) return AO_E_PARSE;
    if (c.p != c.end) return AO_E_PARSE;
    if (klen != 0 && klen != AO_IDENTITY_KEY_LEN) return AO_E_PARSE;
    if (klen) memcpy(out->new_identity, key, klen);
    out->new_identity_len = klen;
    return AO_OK;
}

static const char *addressed_prefix(ao_record_kind kind) {
    switch (kind) {
    case AO_REC_SESSION:       return "session";
    case AO_REC_PEER_IDENTITY: return "peer";
    case AO_REC_TRUST:         return "trust";
    default:                   return NULL;
    }
}

ao_status ao_rec_key(ao_record_kind kind, uint32_t id,
                     const char *name, size_t name_len, int32_t device,
                     char **out) {
    if (!out) return AO_E_ARG;
    *out = NULL;

    char tmp[64];
    int n;
    const char *prefix = addressed_prefix(kind);
    switch (kind) {
    case AO_REC_IDENTITY:
        n = snprintf(tmp, sizeof tmp, "identity");
        break;
    case AO_REC_PRE_KEY:
        n = snprintf(tmp, sizeof tmp, "prekey/%u", id);
        break;
    case AO_REC_SIGNED_PRE_KEY:
        n = snprintf(tmp, sizeof tmp, "spk/%u", id);
        break;
    /* A bare JID cannot contain '/' -- that is what separates the resource --
     * so a name never collides with the device segment that follows it. */
    case AO_REC_SESSION:
    case AO_REC_PEER_IDENTITY:
    case AO_REC_TRUST:
        if (!name) return AO_E_ARG;
        if (name_len > AO_FIELD_MAX) return AO_E_RANGE;
        n = snprintf(tmp, sizeof tmp, "%s//%d", prefix, device);
        if (n < 0) return AO_E_ARG;
        {
            size_t cap = (size_t)n + name_len + 1;
            char *s = malloc(cap);
            if (!s) return AO_E_NOMEM;
            snprintf(s, cap, "%s/%.*s/%d", prefix, (int)name_len, name, device);
            *out = s;
            return AO_OK;
        }
    default:
        return AO_E_ARG;
    }
    if (n < 0 || (size_t)n >= sizeof tmp) return AO_E_ARG;

    char *s = malloc((size_t)n + 1);
    if (!s) return AO_E_NOMEM;
    memcpy(s, tmp, (size_t)n + 1);
    *out = s;
    return AO_OK;
}
