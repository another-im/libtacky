/* Persistence: the change journal, the record format, and restore.
 *
 * The host in this test is a tiny in-memory key/value map standing in for
 * whatever the real one is -- a module_state table, a SQL table. The library
 * never sees it. What matters is the contract: every mutation shows up as a
 * pending record, records applied to the map and fed back rebuild a context
 * that continues the same ratchet, and a consumed pre-key is gone on both
 * sides.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "tacky_omemo.h"
#include "record.h"
#include "store.h"
#include "crypto.h"
#include "curve.h"
#include "session_pre_key.h"

static int failed = 0;

static void check(const char *name, int cond) {
    printf("  %-4s %s\n", cond ? "ok" : "FAIL", name);
    if (!cond) failed++;
}

/* ---- the host's storage, as small as it can be ---------------------------- */

struct kv_row { char *key; uint8_t *value; size_t len; };
struct kv { struct kv_row *rows; size_t count; };

static struct kv_row *kv_find(struct kv *kv, const char *key) {
    for (size_t i = 0; i < kv->count; i++)
        if (!strcmp(kv->rows[i].key, key)) return &kv->rows[i];
    return NULL;
}

static void kv_put(struct kv *kv, const char *key, const uint8_t *v, size_t n) {
    struct kv_row *r = kv_find(kv, key);
    if (!r) {
        kv->rows = realloc(kv->rows, (kv->count + 1) * sizeof *kv->rows);
        r = &kv->rows[kv->count++];
        r->key = strdup(key);
        r->value = NULL;
    }
    free(r->value);
    r->value = malloc(n ? n : 1);
    memcpy(r->value, v, n);
    r->len = n;
}

static void kv_del(struct kv *kv, const char *key) {
    struct kv_row *r = kv_find(kv, key);
    if (!r) return;
    free(r->key); free(r->value);
    *r = kv->rows[--kv->count];
}

static void kv_free(struct kv *kv) {
    for (size_t i = 0; i < kv->count; i++) { free(kv->rows[i].key); free(kv->rows[i].value); }
    free(kv->rows);
    memset(kv, 0, sizeof *kv);
}

static size_t kv_count_prefix(const struct kv *kv, const char *prefix) {
    size_t n = 0, pl = strlen(prefix);
    for (size_t i = 0; i < kv->count; i++)
        if (!strncmp(kv->rows[i].key, prefix, pl)) n++;
    return n;
}

/* What a host does after every operation: apply the journal in one
 * "transaction", then clear it. */
static size_t commit(ao_session_ctx *c, struct kv *kv) {
    size_t n = ao_session_pending_count(c);
    for (size_t i = 0; i < n; i++) {
        const ao_record *r = ao_session_pending_at(c, i);
        if (r->deleted) kv_del(kv, r->key);
        else kv_put(kv, r->key, r->value, r->value_len);
    }
    ao_session_pending_clear(c);
    return n;
}

/* What a host does at startup. */
static ao_status restore(struct kv *kv, ao_session_ctx **out) {
    ao_session_ctx *c = NULL;
    ao_status st = ao_session_ctx_open(&c);
    if (st != AO_OK) return st;
    for (size_t i = 0; i < kv->count; i++) {
        st = ao_session_restore(c, kv->rows[i].value, kv->rows[i].len);
        if (st != AO_OK) { ao_session_ctx_free(c); return st; }
    }
    st = ao_session_restore_finish(c);
    if (st != AO_OK) { ao_session_ctx_free(c); return st; }
    *out = c;
    return AO_OK;
}

static int has_pending_key(ao_session_ctx *c, const char *key, int want_deleted) {
    for (size_t i = 0; i < ao_session_pending_count(c); i++) {
        const ao_record *r = ao_session_pending_at(c, i);
        if (!strcmp(r->key, key)) return r->deleted == want_deleted;
    }
    return 0;
}

/* The trust record owns its replacement key: what ao_trust_decode hands
 * back survives the buffer it was read from (the store frees or moves rows
 * on the next put or remove). */
static void trust_record_owns_its_key(void) {
    puts("a trust record owns its replacement key");
    ao_trust_rec in, out;
    uint8_t key[AO_IDENTITY_KEY_LEN];
    for (size_t i = 0; i < sizeof key; i++) key[i] = (uint8_t)(0x05 + i);
    memset(&in, 0, sizeof in);
    in.trust = AO_TRUST_COMPROMISED;
    in.profile = AO_PROFILE_V2;
    memcpy(in.new_identity, key, sizeof key);
    in.new_identity_len = sizeof key;
    uint8_t *buf = NULL;
    size_t len = 0;
    check("encodes", ao_trust_encode(&in, &buf, &len) == AO_OK && buf != NULL);
    memset(&out, 0xff, sizeof out);
    check("decodes", ao_trust_decode(buf, len, &out) == AO_OK);
    memset(buf, 0, len);   /* the row is gone */
    free(buf);
    check("the key is intact after its source was freed",
          out.trust == AO_TRUST_COMPROMISED && out.profile == AO_PROFILE_V2 &&
          out.new_identity_len == sizeof key && !memcmp(out.new_identity, key, sizeof key));
    in.new_identity_len = 17;
    check("a key length that is not a key is refused on encode",
          ao_trust_encode(&in, &buf, &len) == AO_E_ARG);
    /* a stored row whose key field is five bytes */
    uint8_t bad[4 + 4 + 5] = { 1, (uint8_t)AO_TRUST_COMPROMISED, (uint8_t)AO_PROFILE_V2, 0, 0, 0, 0, 5, 1, 2, 3, 4, 5 };
    check("a row whose key field is not a key is refused on decode",
          ao_trust_decode(bad, sizeof bad, &out) == AO_E_PARSE);
    memset(&in, 0, sizeof in);
    in.trust = AO_TRUST_TRUSTED;
    in.profile = (ao_profile)7;
    check("a profile that is neither generation is refused on encode",
          ao_trust_encode(&in, &buf, &len) == AO_E_ARG);
    in.profile = 0;
    uint8_t odd[4 + 4] = { 1, (uint8_t)AO_TRUST_TRUSTED, 7, 0, 0, 0, 0, 0 };
    check("and on decode", ao_trust_decode(odd, sizeof odd, &out) == AO_E_PARSE);
    /* A row from before the times (version 1) reads with both 0; the times
     * round-trip in what is written now. */
    uint8_t v1[4 + 4] = { 1, (uint8_t)AO_TRUST_TRUSTED, (uint8_t)AO_PROFILE_V2, 0, 0, 0, 0, 0 };
    memset(&out, 0xff, sizeof out);
    check("a version-1 row reads with no times",
          ao_trust_decode(v1, sizeof v1, &out) == AO_OK && out.trust == AO_TRUST_TRUSTED &&
          out.first_seen == 0 && out.last_active == 0);
    in.first_seen = 1700000000;
    in.last_active = 1800000000;
    check("the times round-trip",
          ao_trust_encode(&in, &buf, &len) == AO_OK && ao_trust_decode(buf, len, &out) == AO_OK &&
          out.first_seen == 1700000000 && out.last_active == 1800000000);
    free(buf);
    uint8_t v2short[4 + 4 + 8] = { 2, (uint8_t)AO_TRUST_TRUSTED, 0, 0 };
    check("a version-2 row cut short is refused",
          ao_trust_decode(v2short, sizeof v2short, &out) == AO_E_PARSE);
    in.last_active = -1;
    check("a negative time is refused on encode", ao_trust_encode(&in, &buf, &len) == AO_E_ARG);
    in.first_seen = in.last_active = 0;
    check("an empty key field round-trips",
          ao_trust_encode(&in, &buf, &len) == AO_OK && ao_trust_decode(buf, len, &out) == AO_OK &&
          out.new_identity_len == 0 && out.trust == AO_TRUST_TRUSTED);
    free(buf);
}

static size_t store_pending_named(const ao_store *s, const char *key, int deleted) {
    size_t n = 0;
    for (size_t i = 0; i < ao_store_pending_count(s); i++) {
        const ao_record *r = ao_store_pending_at(s, i);
        if (!strcmp(r->key, key) && r->deleted == deleted) n++;
    }
    return n;
}

/* The callbacks libomemo-c reaches the store through, driven the way the
 * ratchet drives them. Most of them only the ratchet's own paths call (a
 * sub-device listing, a delete of every session with a name, a pre-key the
 * ratchet stores itself), which this library never takes, so they are asked
 * directly: each must keep the store and its journal as the typed calls do. */
static void the_store_answers_libomemo_c_as_the_typed_calls_do(void) {
    puts("the store answers libomemo-c as the typed calls do");
    signal_context *g = NULL;
    signal_protocol_store_context *sc = NULL;
    ao_store *s = ao_store_new();
    signal_crypto_provider cp = ao_crypto_provider();
    check("a context and a store", s && signal_context_create(&g, NULL) == 0 &&
          signal_context_set_crypto_provider(g, &cp) == 0 &&
          signal_protocol_store_context_create(&sc, g) == 0);
    check("the callbacks install", ao_store_install(s, sc) == 0);

    const uint8_t rec[] = "ratchet";
    ao_store_put_session(s, "bob@example.com", 15, 1, rec, sizeof rec);
    ao_store_put_session(s, "bob@example.com", 15, 2, rec, sizeof rec);
    ao_store_put_session(s, "bob@example.co", 14, 3, rec, sizeof rec);
    ao_store_pending_clear(s);

    signal_int_list *subs = NULL;
    check("the sub-device listing names both of bob's devices and no one else's",
          signal_protocol_session_get_sub_device_sessions(sc, &subs, "bob@example.com", 15) == 0 &&
          signal_int_list_size(subs) == 2 &&
          signal_int_list_at(subs, 0) == 1 && signal_int_list_at(subs, 1) == 2);
    signal_int_list_free(subs);

    signal_protocol_address bob1 = { "bob@example.com", 15, 1 };
    check("a session with the address is contained",
          signal_protocol_session_contains_session(sc, &bob1) == 1 &&
          ao_store_has_session(s, "bob@example.com", 15, 1));
    check("deleting it says one went", signal_protocol_session_delete_session(sc, &bob1) == 1);
    check("and journals its tombstone",
          store_pending_named(s, "session/bob@example.com/1", 1) == 1 &&
          !ao_store_has_session(s, "bob@example.com", 15, 1));
    check("deleting it again says none went", signal_protocol_session_delete_session(sc, &bob1) == 0);

    ao_store_put_session(s, "bob@example.com", 15, 4, rec, sizeof rec);
    ao_store_pending_clear(s);
    check("deleting every session with a name counts the ones it removed",
          signal_protocol_session_delete_all_sessions(sc, "bob@example.com", 15) == 2);
    check("each journals a tombstone",
          ao_store_pending_count(s) == 2 &&
          store_pending_named(s, "session/bob@example.com/2", 1) == 1 &&
          store_pending_named(s, "session/bob@example.com/4", 1) == 1);
    check("a name that is a prefix of another is not the other",
          ao_store_has_session(s, "bob@example.co", 14, 3) &&
          !ao_store_has_session(s, "bob@example.com", 15, 2));
    check("a name with no sessions deletes none",
          signal_protocol_session_delete_all_sessions(sc, "nobody", 6) == 0);
    ao_store_pending_clear(s);

    ec_key_pair *kp = NULL;
    session_pre_key *pk = NULL;
    check("a key pair", curve_generate_key_pair(g, &kp) == 0);
    check("a pre-key the ratchet stores is kept and journaled",
          session_pre_key_create(&pk, 77, kp) == 0 &&
          signal_protocol_pre_key_store_key(sc, pk) == 0 &&
          signal_protocol_pre_key_contains_key(sc, 77) == 1 &&
          store_pending_named(s, "prekey/77", 0) == 1);
    check("an id never stored is not contained", signal_protocol_pre_key_contains_key(sc, 78) == 0);
    SIGNAL_UNREF(pk);

    session_signed_pre_key *spk = NULL;
    uint8_t sig[64] = {0};
    check("a signed pre-key the ratchet stores is kept",
          session_signed_pre_key_create(&spk, 9, 1700000000000ULL, kp, sig, sizeof sig, sig, sizeof sig) == 0 &&
          signal_protocol_signed_pre_key_store_key(sc, spk) == 0 &&
          signal_protocol_signed_pre_key_contains_key(sc, 9) == 1 &&
          ao_store_signed_pre_key_count(s) == 1);
    check("an unknown signed pre-key is not contained",
          signal_protocol_signed_pre_key_contains_key(sc, 10) == 0);
    ao_store_pending_clear(s);
    check("the ratchet removes it with a tombstone",
          signal_protocol_signed_pre_key_remove_key(sc, 9) == 0 &&
          signal_protocol_signed_pre_key_contains_key(sc, 9) == 0 &&
          store_pending_named(s, "spk/9", 1) == 1);
    session_signed_pre_key *spk2 = NULL;
    check("so does the account's own removal, once",
          session_signed_pre_key_create(&spk2, 11, 1, kp, sig, sizeof sig, sig, sizeof sig) == 0 &&
          signal_protocol_signed_pre_key_store_key(sc, spk2) == 0 &&
          ao_store_remove_signed_pre_key(s, 11) == 1 &&
          ao_store_remove_signed_pre_key(s, 11) == 0 &&
          ao_store_signed_pre_key_count(s) == 0);
    check("removing from no store removes nothing", ao_store_remove_signed_pre_key(NULL, 1) == 0);
    SIGNAL_UNREF(spk);
    SIGNAL_UNREF(spk2);

    signal_protocol_address carol = { "carol@example.com", 17, 5 };
    ec_public_key *pub = ec_key_pair_get_public(kp);
    const uint8_t *saved = NULL;
    size_t saved_len = 0;
    check("the ratchet saves a peer identity",
          signal_protocol_identity_save_identity(sc, &carol, pub) == 0 &&
          ao_store_get_peer_identity(s, "carol@example.com", 17, 5, &saved, &saved_len) == 0 &&
          saved_len == 33);
    ao_store_pending_clear(s);
    check("and a NULL key forgets it with a tombstone",
          signal_protocol_identity_save_identity(sc, &carol, NULL) == 0 &&
          store_pending_named(s, "peer/carol@example.com/5", 1) == 1);
    check("forgetting an identity not on record succeeds",
          signal_protocol_identity_save_identity(sc, &carol, NULL) == 0);
    SIGNAL_UNREF(kp);

    const uint8_t trust[] = { 1, 2, 3 };
    ao_store_put_trust(s, "carol@example.com", 17, 5, trust, sizeof trust);
    check("a trust row is removed once",
          ao_store_remove_trust(s, "carol@example.com", 17, 5) == 1 &&
          ao_store_remove_trust(s, "carol@example.com", 17, 5) == 0 &&
          ao_store_trust_count(s) == 0);
    check("the typed lookups refuse a missing name",
          !ao_store_has_session(s, NULL, 0, 1) && ao_store_remove_trust(s, NULL, 0, 1) == 0 &&
          !ao_store_has_session(NULL, "x", 1, 1));

    signal_protocol_store_context_destroy(sc);
    signal_context_destroy(g);
    ao_store_free(s);
}

/* Finding C. put_addressed counted a new row (vec_push) before naming it
 * (rec_set_name); if the name's malloc failed the row stayed with name ==
 * NULL, and ao_store_retag_sessions then ran strlen over that NULL. The name
 * failure is now popped at its source, so a nameless row never exists, and
 * retag guards the field besides -- a belt-and-braces pair neither of which
 * is reachable through the public API without an allocator fault, so what is
 * tested here is that retag still moves every real row (the loop the guard
 * sits in), and the NULL case is covered by construction: no path leaves a
 * row unnamed for the loop to meet. */
static void retag_moves_every_session_and_meets_no_nameless_row(void) {
    puts("retag moves every session row and meets no nameless row");
    ao_store *s = ao_store_new();
    const uint8_t rec[] = "ratchet";
    check("three sessions go in",
          s &&
          ao_store_put_session(s, "bob@example.com", 15, 1, rec, sizeof rec) == 0 &&
          ao_store_put_session(s, "carol@example.com", 17, 2, rec, sizeof rec) == 0 &&
          ao_store_put_session(s, "bob@example.com", 15, 3, rec, sizeof rec) == 0);
    int moved = ao_store_retag_sessions(s, "legacy");
    check("retag reports all three moved", moved == 3);
    const uint8_t *out = NULL; size_t out_len = 0;
    check("each is now under its tagged name and gone from the old one",
          ao_store_get_session(s, "legacy/bob@example.com", 22, 1, &out, &out_len) == 0 &&
          ao_store_get_session(s, "legacy/carol@example.com", 24, 2, &out, &out_len) == 0 &&
          ao_store_get_session(s, "legacy/bob@example.com", 22, 3, &out, &out_len) == 0 &&
          !ao_store_has_session(s, "bob@example.com", 15, 1) &&
          !ao_store_has_session(s, "carol@example.com", 17, 2));
    ao_store_free(s);
}

/* Audit 2026-10-05, H1. A session record past AO_FIELD_MAX (a peer can grow
 * one there: archived states full of skipped keys) was refused by the
 * journal *after* it had replaced the old record in memory, so the store
 * served a record nothing on disk had, and every later store failed again.
 * Records now have their own bound, and a put that fails changes nothing. */
static void a_large_session_is_kept_and_a_refused_one_changes_nothing(void) {
    puts("a session past the wire bound is kept, and a refused put changes nothing");
    ao_store *s = ao_store_new();
    const uint8_t small[10] = "0123456789";
    const char *name = "legacy/a@x";
    size_t nl = strlen(name);
    check("a small session goes in",
          s && ao_store_put_session(s, name, nl, 1, small, sizeof small) == 0);

    size_t big_len = (size_t)AO_FIELD_MAX + 1;
    uint8_t *big = malloc(big_len);
    for (size_t i = 0; big && i < big_len; i++) big[i] = (uint8_t)(i * 7u);
    ao_store_pending_clear(s);
    check("a record of AO_FIELD_MAX+1 bytes replaces it",
          big && ao_store_put_session(s, name, nl, 1, big, big_len) == 0);
    const uint8_t *got = NULL; size_t got_len = 0;
    check("and is the one served",
          ao_store_get_session(s, name, nl, 1, &got, &got_len) == 0 &&
          got_len == big_len && !memcmp(got, big, big_len));
    const ao_record *r = ao_store_pending_count(s) == 1 ? ao_store_pending_at(s, 0) : NULL;
    ao_rec_view v;
    check("its journal entry decodes back to the same bytes",
          r && !r->deleted && !strcmp(r->key, "session/legacy/a@x/1") &&
          ao_rec_decode(r->value, r->value_len, &v) == AO_OK && v.kind == AO_REC_SESSION &&
          v.data_len == big_len && !memcmp(v.data, big, big_len));
    free(big);

    /* Back to the small one, journaled, then a put the bound refuses. */
    ao_store_put_session(s, name, nl, 1, small, sizeof small);
    ao_store_pending_clear(s);
    ao_store_put_pre_key(s, 5, small, 3);
    size_t before = ao_store_pending_count(s);
    size_t huge_len = (size_t)AO_RECORD_MAX + 1;
    uint8_t *huge = calloc(huge_len, 1);   /* never read: the bound refuses it first */
    check("a record past AO_RECORD_MAX is refused",
          huge && ao_store_put_session(s, name, nl, 1, huge, huge_len) == -1);
    check("the old record stays in place",
          ao_store_get_session(s, name, nl, 1, &got, &got_len) == 0 &&
          got_len == sizeof small && !memcmp(got, small, sizeof small));
    check("and the journal is as it was",
          ao_store_pending_count(s) == before && before == 1 &&
          store_pending_named(s, "prekey/5", 0) == 1);
    check("a new address refused leaves no row behind",
          huge && ao_store_put_session(s, "legacy/b@x", 10, 2, huge, huge_len) == -1 &&
          !ao_store_has_session(s, "legacy/b@x", 10, 2) && ao_store_pending_count(s) == before);
    check("a pre-key past the bound is refused and the old one stays",
          huge && ao_store_put_pre_key(s, 5, huge, huge_len) == -1 &&
          ao_store_has_pre_key(s, 5) && ao_store_pending_count(s) == before);
    free(huge);

    /* What restore reads: a record past the wire bound decodes, one past the
     * record bound does not (its length field alone says so). */
    uint8_t hdr[8 + 4 + 4 + 10 + 4];
    uint8_t *b = NULL; size_t n = 0;
    check("an addressed record encodes",
          ao_rec_encode_addressed(AO_REC_SESSION, name, nl, 1, small, 0, &b, &n) == AO_OK &&
          n == sizeof hdr);
    if (b && n == sizeof hdr) {
        memcpy(hdr, b, n);
        uint32_t claim = (uint32_t)AO_RECORD_MAX + 1;
        uint8_t *len = hdr + n - 4;
        len[0] = (uint8_t)(claim >> 24); len[1] = (uint8_t)(claim >> 16);
        len[2] = (uint8_t)(claim >> 8);  len[3] = (uint8_t)claim;
        check("a data length past AO_RECORD_MAX is refused on decode",
              ao_rec_decode(hdr, n, &v) == AO_E_PARSE);
    }
    free(b);
    ao_store_free(s);
}

int main(void) {
    trust_record_owns_its_key();
    a_large_session_is_kept_and_a_refused_one_changes_nothing();
    the_store_answers_libomemo_c_as_the_typed_calls_do();
    retag_moves_every_session_and_meets_no_nameless_row();
    puts("record format");
    {
        uint8_t *b = NULL; size_t n = 0;
        const uint8_t pub[33] = {5, 1, 2}, prv[32] = {9};
        const ao_rec_identity ident = {
            .device_id = 4242, .spk_id = 7, .next_pre_key_id = 101, .flags = 1,
            .spk_rotated_at = 1700000000,
            .pub = pub, .pub_len = sizeof pub, .prv = prv, .prv_len = sizeof prv,
        };
        check("identity encodes", ao_rec_encode_identity(&ident, &b, &n) == AO_OK);
        ao_rec_view v;
        check("identity decodes", ao_rec_decode(b, n, &v) == AO_OK && v.kind == AO_REC_IDENTITY);
        check("identity fields survive",
              v.device_id == 4242 && v.spk_id == 7 && v.pub_len == 33 && v.prv_len == 32 &&
              !memcmp(v.pub, pub, 33) && !memcmp(v.prv, prv, 32));
        check("identity scalars survive",
              v.next_pre_key_id == 101 && v.flags == 1 && v.spk_rotated_at == 1700000000);
        check("truncated record is refused", ao_rec_decode(b, n - 1, &v) != AO_OK);
        check("trailing bytes are refused", ao_rec_decode(b, n + 1, &v) != AO_OK);
        b[3] = '2';
        check("unknown format version is refused", ao_rec_decode(b, n, &v) != AO_OK);
        b[3] = '1'; b[4] = 99;
        check("unknown kind is refused", ao_rec_decode(b, n, &v) != AO_OK);
        free(b);

        const uint8_t rec[] = "ratchet bytes";
        check("session encodes",
              ao_rec_encode_addressed(AO_REC_SESSION, "bob@example.com", 15, 2222,
                                      rec, sizeof rec, &b, &n) == AO_OK);
        check("session decodes with its address",
              ao_rec_decode(b, n, &v) == AO_OK && v.kind == AO_REC_SESSION &&
              v.device == 2222 && v.name_len == 15 && !memcmp(v.name, "bob@example.com", 15) &&
              v.data_len == sizeof rec && !memcmp(v.data, rec, sizeof rec));
        free(b);

        char *key = NULL;
        check("session key", ao_rec_key(AO_REC_SESSION, 0, "bob@example.com", 15, 2222, &key) == AO_OK &&
              !strcmp(key, "session/bob@example.com/2222"));
        free(key);
        check("pre-key key", ao_rec_key(AO_REC_PRE_KEY, 17, NULL, 0, 0, &key) == AO_OK &&
              !strcmp(key, "prekey/17"));
        free(key);
        check("a kind with no key is refused",
              ao_rec_key((ao_record_kind)99, 1, NULL, 0, 0, &key) == AO_E_ARG && key == NULL);
        check("garbage is not a record",
              ao_rec_decode((const uint8_t *)"definitely not", 14, &v) == AO_E_PARSE);
    }

    puts("a fresh context journals its whole initial state");
    struct kv alice_kv = {0}, bob_kv = {0};
    ao_session_ctx *alice = NULL, *bob = NULL;
    check("alice", ao_session_ctx_new(&alice, 1111, 8, 0) == AO_OK);
    check("bob", ao_session_ctx_new(&bob, 2222, 8, 0) == AO_OK);
    /* identity + signed pre-key + 8 pre-keys */
    check("ten records pending", ao_session_pending_count(alice) == 10);
    check("identity is among them", has_pending_key(alice, "identity", 0));
    check("signed pre-key is among them", has_pending_key(alice, "spk/1", 0));
    check("pre-keys are among them", has_pending_key(alice, "prekey/1", 0) &&
                                     has_pending_key(alice, "prekey/8", 0));
    commit(alice, &alice_kv);
    commit(bob, &bob_kv);
    check("clear empties the journal", ao_session_pending_count(alice) == 0);
    check("host holds ten rows", alice_kv.count == 10 && bob_kv.count == 10);

    puts("session establishment is journaled on both sides");
    ao_bundle bob_bundle = {0};
    ao_session_bundle(bob, AO_PROFILE_V2, &bob_bundle);
    check("alice starts a session",
          ao_session_start(alice, "bob@example.com", 2222, &bob_bundle, 3) == AO_OK);
    check("alice journals the session", has_pending_key(alice, "session/v2/bob@example.com/2222", 0));
    check("alice journals bob's identity (TOFU)", has_pending_key(alice, "peer/bob@example.com/2222", 0));
    commit(alice, &alice_kv);

    uint8_t mk1[32]; memset(mk1, 0x11, sizeof mk1);
    uint8_t *w1 = NULL; size_t w1n = 0; int kex1 = 0;
    check("alice wraps message 1",
          ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk1, sizeof mk1,
                                 &w1, &w1n, &kex1) == AO_OK && kex1);
    check("wrapping advances the ratchet, and it is journaled",
          ao_session_pending_count(alice) >= 1 &&
          has_pending_key(alice, "session/v2/bob@example.com/2222", 0));
    commit(alice, &alice_kv);

    uint32_t consumed_id = bob_bundle.pre_keys[3].id;
    uint8_t *got = NULL; size_t gn = 0;
    check("bob unwraps message 1",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex1, w1, w1n, &got, &gn) == AO_OK &&
          gn == sizeof mk1 && !memcmp(got, mk1, sizeof mk1));
    free(got);
    {
        char key[32];
        snprintf(key, sizeof key, "prekey/%u", consumed_id);
        check("the consumed pre-key is a tombstone", has_pending_key(bob, key, 1));
        check("bob journals the new session", has_pending_key(bob, "session/v2/alice@example.com/1111", 0));
        check("bob journals alice's identity", has_pending_key(bob, "peer/alice@example.com/1111", 0));
        commit(bob, &bob_kv);
        check("host removed the pre-key row", kv_find(&bob_kv, key) == NULL);
        check("host holds seven pre-keys", kv_count_prefix(&bob_kv, "prekey/") == 7);
    }

    puts("repeated mutations of one key journal one record");
    {
        /* Until Bob replies, Alice keeps sending pre-key messages that name the
         * same pre-key. libsignal recognises the established session by its base
         * key rather than consuming another pre-key, so each decrypt re-journals
         * the session record under the same key -- one entry, not one per
         * message -- and adds no further tombstones. */
        size_t before = ao_session_pending_count(bob);
        uint8_t *w = NULL; size_t wn = 0; int kx = 0;
        uint8_t mk[32]; memset(mk, 0x22, sizeof mk);
        ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk, sizeof mk, &w, &wn, &kx);
        commit(alice, &alice_kv);
        ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kx, w, wn, &got, &gn);
        free(got); free(w);
        size_t one = ao_session_pending_count(bob);
        ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk, sizeof mk, &w, &wn, &kx);
        commit(alice, &alice_kv);
        ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kx, w, wn, &got, &gn);
        free(got); free(w);
        size_t two = ao_session_pending_count(bob);
        check("session key is not duplicated across mutations", before == 0 && two == one);
        commit(bob, &bob_kv);
    }

    puts("restore continues the ratchet");
    /* Alice sends message 2 while Bob is "down". It has to be readable by the
     * Bob rebuilt from storage, using the state that storage holds. */
    uint8_t mk2[32]; memset(mk2, 0x33, sizeof mk2);
    uint8_t *w2 = NULL; size_t w2n = 0; int kex2 = 0;
    check("alice wraps message 2 for bob",
          ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk2, sizeof mk2,
                                 &w2, &w2n, &kex2) == AO_OK);
    commit(alice, &alice_kv);

    ao_session_ctx_free(bob);
    bob = NULL;
    check("bob restores from the host's rows", restore(&bob_kv, &bob) == AO_OK);
    check("restored device id", ao_session_device_id(bob) == 2222);
    check("restore is silent: nothing pending", ao_session_pending_count(bob) == 0);
    check("restored bob still has the session", ao_session_exists(bob, AO_PROFILE_V2, "alice@example.com", 1111));

    got = NULL;
    check("restored bob reads the message queued while he was down",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex2, w2, w2n, &got, &gn) == AO_OK &&
          gn == sizeof mk2 && !memcmp(got, mk2, sizeof mk2));
    free(got);
    check("that decrypt is journaled", has_pending_key(bob, "session/v2/alice@example.com/1111", 0));
    commit(bob, &bob_kv);

    got = NULL;
    check("replay after restore is still a duplicate",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex2, w2, w2n, &got, &gn) == AO_E_DUPLICATE);
    free(got); free(w2);

    puts("the restored bundle reflects consumed pre-keys");
    ao_bundle after = {0};
    check("restored bob exports a bundle", ao_session_bundle(bob, AO_PROFILE_V2, &after) == AO_OK);
    /* Three pre-key messages arrived, but they all named the same pre-key: one
     * consumed, seven left. If this reads 5 the store is burning a pre-key per
     * message and the bundle will run dry. */
    check("exactly one pre-key was consumed", after.pre_key_count == 7);
    check("identity key unchanged across restore",
          after.identity_key_len == bob_bundle.identity_key_len &&
          !memcmp(after.identity_key, bob_bundle.identity_key, after.identity_key_len));
    check("signed pre-key unchanged across restore",
          after.signed_pre_key_id == bob_bundle.signed_pre_key_id &&
          after.signed_pre_key_len == bob_bundle.signed_pre_key_len &&
          !memcmp(after.signed_pre_key, bob_bundle.signed_pre_key, after.signed_pre_key_len));
    ao_bundle_free(&after);

    puts("reply direction survives restore");
    {
        uint8_t mk3[32]; memset(mk3, 0x44, sizeof mk3);
        uint8_t *w = NULL; size_t wn = 0; int kx = 0;
        check("restored bob replies",
              ao_session_encrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, mk3, sizeof mk3, &w, &wn, &kx) == AO_OK);
        commit(bob, &bob_kv);
        got = NULL;
        check("alice reads it",
              ao_session_decrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, kx, w, wn, &got, &gn) == AO_OK &&
              gn == sizeof mk3 && !memcmp(got, mk3, sizeof mk3));
        free(got); free(w);
        commit(alice, &alice_kv);
    }

    puts("both sides restored from storage still talk");
    {
        ao_session_ctx_free(alice); alice = NULL;
        ao_session_ctx_free(bob); bob = NULL;
        check("alice restores", restore(&alice_kv, &alice) == AO_OK);
        check("bob restores again", restore(&bob_kv, &bob) == AO_OK);
        uint8_t mk[32]; memset(mk, 0x55, sizeof mk);
        uint8_t *w = NULL; size_t wn = 0; int kx = 0;
        got = NULL;
        check("message crosses between two restored contexts",
              ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk, sizeof mk, &w, &wn, &kx) == AO_OK &&
              ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kx, w, wn, &got, &gn) == AO_OK &&
              gn == sizeof mk && !memcmp(got, mk, sizeof mk));
        check("it was a normal message, not a new key exchange", kx == 0);
        free(got); free(w);
        commit(alice, &alice_kv);
        commit(bob, &bob_kv);
    }

    puts("fingerprints");
    {
        char fa[AO_FINGERPRINT_LEN + 1], fb[AO_FINGERPRINT_LEN + 1], fk[AO_FINGERPRINT_LEN + 1];
        check("alice has a fingerprint", ao_session_fingerprint(alice, fa, sizeof fa) == AO_OK &&
              strlen(fa) == AO_FINGERPRINT_LEN);
        check("bob has a different one", ao_session_fingerprint(bob, fb, sizeof fb) == AO_OK &&
              strcmp(fa, fb) != 0);
        /* The legacy bundle carries the stored form; a :2 one the Ed25519
         * point, which fingerprints the same once normalised. */
        ao_bundle lb = {0};
        ao_session_bundle(bob, AO_PROFILE_LEGACY, &lb);
        check("bundle identity key fingerprints to the owner's",
              ao_fingerprint(lb.identity_key, lb.identity_key_len, fk, sizeof fk) == AO_OK &&
              !strcmp(fk, fb));
        check("prefixed and raw forms agree",
              ao_fingerprint(lb.identity_key + 1, 32, fk, sizeof fk) == AO_OK && !strcmp(fk, fb));
        uint8_t norm[AO_IDENTITY_KEY_LEN];
        check("the :2 bundle's Ed25519 key, normalised, is the same key",
              bob_bundle.identity_key_len == 32 &&
              ao_session_normalize_identity(bob, AO_PROFILE_V2, bob_bundle.identity_key,
                                            bob_bundle.identity_key_len, norm) == AO_OK &&
              !memcmp(norm, lb.identity_key, sizeof norm));
        check("wrong length is refused", ao_fingerprint(lb.identity_key, 20, fk, sizeof fk) != AO_OK);
        check("short buffer is refused", ao_fingerprint(lb.identity_key, 33, fk, 10) != AO_OK);
        ao_bundle_free(&lb);

        const uint8_t *pk = NULL; size_t pn = 0;
        check("bob recorded alice's identity on first use",
              ao_session_peer_identity(bob, "alice@example.com", 1111, &pk, &pn) == AO_OK);
        check("and it fingerprints to alice's own",
              ao_fingerprint(pk, pn, fk, sizeof fk) == AO_OK && !strcmp(fk, fa));
        check("unknown peer has no identity",
              ao_session_peer_identity(bob, "mallory@example.com", 9, &pk, &pn) == AO_E_NO_SESSION);
    }

    puts("failure modes");
    {
        ao_session_ctx *empty = NULL;
        check("open an empty context", ao_session_ctx_open(&empty) == AO_OK);
        check("finishing with no identity says so",
              ao_session_restore_finish(empty) == AO_E_NO_SESSION);
        check("feeding garbage is a parse error",
              ao_session_restore(empty, (const uint8_t *)"nope", 4) == AO_E_PARSE);
        ao_session_ctx_free(empty);

        /* An identity without its signed pre-key cannot publish a bundle. */
        struct kv partial = {0};
        struct kv_row *id = kv_find(&alice_kv, "identity");
        kv_put(&partial, "identity", id->value, id->len);
        ao_session_ctx *p = NULL;
        check("identity without signed pre-key is refused as corrupt",
              restore(&partial, &p) == AO_E_PARSE);

        /* One that is there but is not a signed pre-key is no better. */
        uint8_t *junk = NULL; size_t junk_len = 0;
        const uint8_t not_a_key[] = "not a signed pre-key";
        ao_rec_encode_keyed(AO_REC_SIGNED_PRE_KEY, 1, not_a_key, sizeof not_a_key,
                            &junk, &junk_len);
        kv_put(&partial, "spk/1", junk, junk_len);
        free(junk);
        check("a signed pre-key that does not deserialise is refused as corrupt",
              restore(&partial, &p) == AO_E_PARSE);
        kv_free(&partial);
    }

    ao_bundle_free(&bob_bundle);
    free(w1);
    ao_session_ctx_free(alice);
    ao_session_ctx_free(bob);
    kv_free(&alice_kv);
    kv_free(&bob_kv);

    printf("%s\n", failed ? "FAILED" : "all passed");
    return failed ? 1 : 0;
}
