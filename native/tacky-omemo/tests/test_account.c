/* The account layer: trust, device lists, bundles, encrypt/decrypt, healing.
 *
 * Two accounts talk to each other through the API a host would use, with no
 * network and no files: every "fetch" is the test handing one account what the
 * other just produced. That is enough to exercise every decision this layer
 * makes, and it is the only way to check the ones that only show up between two
 * parties -- an identity change, blind trust, a heal.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "tacky_omemo.h"
#include "internal.h"
#include "store.h"

static int failures = 0;
static int checks = 0;

static void check(const char *what, int ok) {
    checks++;
    if (!ok) failures++;
    printf("  %-4s %s\n", ok ? "ok" : "FAIL", what);
}

/* ---- a host's record store ------------------------------------------------- */

struct row { char *key; uint8_t *value; size_t len; };
struct kv { struct row *rows; size_t count, cap; };

static void kv_put(struct kv *kv, const char *key, const uint8_t *value, size_t len) {
    for (size_t i = 0; i < kv->count; i++) {
        if (!strcmp(kv->rows[i].key, key)) {
            uint8_t *p = malloc(len ? len : 1);
            memcpy(p, value, len);
            free(kv->rows[i].value);
            kv->rows[i].value = p;
            kv->rows[i].len = len;
            return;
        }
    }
    if (kv->count == kv->cap) {
        kv->cap = kv->cap ? kv->cap * 2 : 16;
        kv->rows = realloc(kv->rows, kv->cap * sizeof *kv->rows);
    }
    kv->rows[kv->count].key = strdup(key);
    uint8_t *p = malloc(len ? len : 1);
    memcpy(p, value, len);
    kv->rows[kv->count].value = p;
    kv->rows[kv->count].len = len;
    kv->count++;
}

static void kv_del(struct kv *kv, const char *key) {
    for (size_t i = 0; i < kv->count; i++) {
        if (strcmp(kv->rows[i].key, key)) continue;
        free(kv->rows[i].key);
        free(kv->rows[i].value);
        kv->rows[i] = kv->rows[--kv->count];
        return;
    }
}

static void kv_free(struct kv *kv) {
    for (size_t i = 0; i < kv->count; i++) { free(kv->rows[i].key); free(kv->rows[i].value); }
    free(kv->rows);
    memset(kv, 0, sizeof *kv);
}

static size_t commit(ao_account *a, struct kv *kv) {
    size_t n = ao_account_pending_count(a);
    for (size_t i = 0; i < n; i++) {
        const ao_record *r = ao_account_pending_at(a, i);
        if (r->deleted) kv_del(kv, r->key);
        else kv_put(kv, r->key, r->value, r->value_len);
    }
    ao_account_pending_clear(a);
    return n;
}

static ao_status restore(struct kv *kv, const char *jid, ao_account **out) {
    ao_account *a = NULL;
    ao_status st = ao_account_open(&a, jid);
    if (st != AO_OK) return st;
    for (size_t i = 0; i < kv->count; i++) {
        st = ao_account_restore(a, kv->rows[i].value, kv->rows[i].len);
        if (st != AO_OK) { ao_account_free(a); return st; }
    }
    st = ao_account_restore_finish(a);
    if (st != AO_OK) { ao_account_free(a); return st; }
    *out = a;
    return AO_OK;
}

/* ---- wiring two accounts together ------------------------------------------- */

/* What a host does when it fetches `from`'s bundle and hands it to `to`. */
static ao_status learn_bundle(ao_account *to, ao_account *from, const char *from_jid,
                              ao_profile p) {
    ao_bundle b;
    ao_status st = ao_account_bundle(from, p, &b);
    if (st != AO_OK) return st;
    st = ao_account_set_bundle(to, from_jid, ao_account_device_id(from), &b);
    ao_bundle_free(&b);
    return st;
}

static void learn_devices(ao_account *to, const char *jid, ao_profile p, uint32_t device) {
    ao_account_set_device_list(to, jid, p, &device, 1);
}

/* Everything two accounts need to speak: each knows the other's devices and
 * bundle, and each knows its own list is just itself. */
static void introduce(ao_account *a, const char *a_jid, ao_account *b, const char *b_jid,
                      ao_profile p) {
    learn_devices(a, b_jid, p, ao_account_device_id(b));
    learn_devices(b, a_jid, p, ao_account_device_id(a));
    learn_devices(a, a_jid, p, ao_account_device_id(a));
    learn_devices(b, b_jid, p, ao_account_device_id(b));
    learn_bundle(a, b, b_jid, p);
    learn_bundle(b, a, a_jid, p);
}

/** Whether `device` is among the devices a message was encrypted to. */
static int addressed(const ao_encrypt_result *r, uint32_t device) {
    for (size_t i = 0; i < r->recipient_count; i++) {
        if (r->recipients[i].device == device) return 1;
    }
    return 0;
}

/* `from` encrypts `body` to `to_jid` under `p` and `to` decrypts it: 1 when
 * the body comes back and the profile is the one it went under. `*kex` (if
 * given) says whether `to`'s key was a key exchange. */
static int say(ao_account *from, const char *from_jid, ao_account *to, const char *to_jid,
               ao_profile p, const char *body, int *kex) {
    const char *jids[] = { to_jid };
    ao_encrypt_result r;
    if (ao_account_encrypt(from, p, jids, 1, (const uint8_t *)body, strlen(body), &r) != AO_OK)
        return 0;
    const ao_key_entry *k = ao_encrypted_key_for(&r.enc, ao_account_device_id(to));
    if (kex) *kex = k ? k->is_key_exchange : -1;
    ao_decrypt_result d;
    ao_status st = ao_account_decrypt(to, from_jid, &r.enc, &d);
    int ok = st == AO_OK && d.profile == p && d.plaintext_len == strlen(body) &&
             !memcmp(d.plaintext, body, d.plaintext_len);
    ao_decrypt_result_free(&d);
    ao_encrypt_result_free(&r);
    return ok;
}

/* The row of `device` in `jid`'s peer_devices, copied out; 0 if absent. */
static int peer_row(ao_account *a, const char *jid, uint32_t device, ao_peer_device *out) {
    ao_peer_device *devs = NULL;
    size_t n = 0;
    int found = 0;
    if (ao_account_peer_devices(a, jid, &devs, &n) != AO_OK) return 0;
    for (size_t i = 0; i < n; i++) {
        if (devs[i].device == device) { *out = devs[i]; found = 1; }
    }
    free(devs);
    return found;
}

/* What a store written before sessions were kept per profile looked like:
 * `session/<jid>/<dev>` rows naming the bare address, and an identity record
 * without AO_FLAG_SESSIONS_BY_PROFILE. Built from a current store by undoing
 * both, so the migration has the real bytes of real ratchets to move. */
static void make_old_store(struct kv *kv) {
    for (size_t i = 0; i < kv->count; i++) {
        struct row *r = &kv->rows[i];
        ao_rec_view v;
        if (ao_rec_decode(r->value, r->len, &v) != AO_OK) continue;
        if (v.kind == AO_REC_IDENTITY) {
            ao_rec_identity id = { .device_id = v.device_id, .spk_id = v.spk_id,
                                   .next_pre_key_id = v.next_pre_key_id,
                                   .flags = v.flags & ~AO_FLAG_SESSIONS_BY_PROFILE,
                                   .spk_rotated_at = v.spk_rotated_at,
                                   .pub = v.pub, .pub_len = v.pub_len,
                                   .prv = v.prv, .prv_len = v.prv_len };
            uint8_t *b = NULL; size_t n = 0;
            ao_rec_encode_identity(&id, &b, &n);
            free(r->value);
            r->value = b; r->len = n;
        } else if (v.kind == AO_REC_SESSION) {
            const char *slash = memchr(v.name, '/', v.name_len);
            size_t off = slash ? (size_t)(slash + 1 - v.name) : 0;
            uint8_t *b = NULL; size_t n = 0;
            ao_rec_encode_addressed(AO_REC_SESSION, v.name + off, v.name_len - off, v.device,
                                    v.data, v.data_len, &b, &n);
            char *key = NULL;
            ao_rec_key(AO_REC_SESSION, 0, v.name + off, v.name_len - off, v.device, &key);
            free(r->value); free(r->key);
            r->value = b; r->len = n; r->key = key;
        }
    }
}

static int kv_has(const struct kv *kv, const char *key) {
    for (size_t i = 0; i < kv->count; i++) if (!strcmp(kv->rows[i].key, key)) return 1;
    return 0;
}

#define ALICE "alice@example.com"
#define BOB   "bob@example.com"

int main(void) {
    /* An account opened for restore with nothing to restore is a valid object
     * with no identity. Every call on it must answer, not dereference NULL:
     * a host that opens, finds no rows, and probes is the normal first run. */
    /* A fetched bundle is where a device is first seen. That sighting must be
     * usable on its own: fingerprint shown, trust settable, a later change
     * caught -- all before any session exists. */
    puts("a fetched bundle pins the device before any session");
    {
        ao_account *a = NULL, *b = NULL, *b2 = NULL;
        ao_account_new(&a, "a@example.com", 1, 5, 1000);
        ao_account_new(&b, "b@example.com", 2, 5, 1000);
        ao_account_new(&b2, "b@example.com", 2, 5, 1000);   /* same device, new identity */
        ao_bundle bundle;
        ao_account_bundle(b, AO_PROFILE_LEGACY, &bundle);
        /* The same bundle with its pre-keys removed is what a peer that has
         * run dry publishes. It is refused with its own status, and nothing is
         * pinned by the attempt. */
        {
            ao_prekey *keep = bundle.pre_keys;
            size_t keep_n = bundle.pre_key_count;
            bundle.pre_keys = NULL;
            bundle.pre_key_count = 0;
            check("bundle without pre-keys is NO_PREKEYS",
                  ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_E_NO_PREKEYS);
            const uint8_t *k = NULL; size_t kl = 0;
            check("and pins nothing",
                  ao_session_peer_identity(ao_account_session(a), "b@example.com", 2, &k, &kl) != AO_OK);
            bundle.pre_keys = keep;
            bundle.pre_key_count = keep_n;
        }
        /* A bundle without a signature cannot be checked, so it cannot be
         * taken: the ratchet would read the missing bytes on the first send. */
        {
            uint8_t *sig = bundle.signature;
            size_t sig_len = bundle.signature_len;
            bundle.signature = NULL;
            bundle.signature_len = 0;
            check("a bundle without a signature is PARSE",
                  ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_E_PARSE);
            bundle.signature = sig;
            bundle.signature_len = sig_len - 1;
            check("a signature of the wrong length is PARSE",
                  ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_E_PARSE);
            bundle.signature_len = sig_len;
            const uint8_t *k = NULL; size_t kl = 0;
            check("and neither pins anything",
                  ao_session_peer_identity(ao_account_session(a), "b@example.com", 2, &k, &kl) != AO_OK);
        }
        check("bundle accepted", ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_OK);
        ao_bundle_free(&bundle);

        ao_peer_device *rows = NULL; size_t n = 0;
        ao_account_peer_devices(a, "b@example.com", &rows, &n);
        char fp[AO_FINGERPRINT_LEN + 1];
        ao_account_fingerprint(b, fp, sizeof fp);
        check("one row with the peer's fingerprint", n == 1 && !strcmp(rows[0].fingerprint, fp));
        check("no session yet", n == 1 && rows[0].has_session == 0);
        free(rows);
        check("trust can be set before a session",
              ao_account_set_trust(a, "b@example.com", 2, AO_TRUST_TRUSTED) == AO_OK);
        check("the pinned key is journaled", ao_account_pending_count(a) > 0);
        ao_account_pending_clear(a);

        ao_account_bundle(b2, AO_PROFILE_LEGACY, &bundle);
        check("a different key on the same device is refused",
              ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_E_UNTRUSTED);
        check("and the device is compromised",
              ao_account_trust(a, "b@example.com", 2) == AO_TRUST_COMPROMISED);
        ao_bundle_free(&bundle);

        /* Accepting moves the device under the *new* key: the new bundle is
         * taken, the old one is now the stranger. And the pinned key agrees with
         * what the ratchet sees when the session is finally built from that
         * bundle: no false identity change. */
        ao_account_accept_identity(a, "b@example.com", 2);
        ao_account_bundle(b, AO_PROFILE_LEGACY, &bundle);
        check("after accepting, the old key is the changed one",
              ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_E_UNTRUSTED);
        ao_bundle_free(&bundle);
        /* Each accept moves the device under the key it was just shown, so the
         * device is now under b's key again and b's bundle is the accepted one. */
        ao_account_accept_identity(a, "b@example.com", 2);
        ao_account_bundle(b, AO_PROFILE_LEGACY, &bundle);
        check("the accepted key's bundle is taken",
              ao_account_set_bundle(a, "b@example.com", 2, &bundle) == AO_OK);
        ao_bundle_free(&bundle);
        uint32_t two = 2, one = 1;
        ao_account_set_device_list(a, "b@example.com", AO_PROFILE_LEGACY, &two, 1);
        ao_account_set_device_list(a, "a@example.com", AO_PROFILE_LEGACY, &one, 1);
        const char *to[] = { "b@example.com" };
        ao_encrypt_result r;
        check("session builds on the pinned key",
              ao_account_encrypt(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"hi", 2, &r) == AO_OK);
        ao_decrypt_result d;
        check("and the peer reads it",
              ao_account_decrypt(b, "a@example.com", &r.enc, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a); ao_account_free(b); ao_account_free(b2);
    }

    puts("an empty account answers instead of crashing");
    {
        ao_account *e = NULL;
        check("open", ao_account_open(&e, "nobody@example.com") == AO_OK);
        ao_bundle b;
        check("bundle is NO_SESSION", ao_account_bundle(e, AO_PROFILE_LEGACY, &b) == AO_E_NO_SESSION);
        char fp[AO_FINGERPRINT_LEN + 1];
        check("fingerprint is NO_SESSION", ao_account_fingerprint(e, fp, sizeof fp) == AO_E_NO_SESSION);
        int changed = 1;
        check("maintain is NO_SESSION", ao_account_maintain(e, 1000, &changed) == AO_E_NO_SESSION);
        const char *to[] = { "peer@example.com" };
        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(e, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1, &r);
        check("encrypt does not crash", st != AO_OK);
        ao_encrypt_result_free(&r);
        ao_encrypted heal;
        memset(&heal, 0, sizeof heal);
        check("heal is a clean failure",
              ao_account_heal(e, AO_PROFILE_LEGACY, "peer@example.com", 1, 5, &heal) != AO_OK && heal.key_count == 0);
        check("device id is 0", ao_account_device_id(e) == 0);
        check("finish is NO_SESSION", ao_account_restore_finish(e) == AO_E_NO_SESSION);
        ao_account_free(e);
    }

    puts("lifecycle");
    {
        ao_account *a = NULL;
        check("account is created", ao_account_new(&a, ALICE, 1111, 8, 1000) == AO_OK);
        check("jid is kept", !strcmp(ao_account_jid(a), ALICE));
        check("device id is kept", ao_account_device_id(a) == 1111);

        char fp[AO_FINGERPRINT_LEN + 1] = {0};
        check("fingerprint is available", ao_account_fingerprint(a, fp, sizeof fp) == AO_OK &&
                                          strlen(fp) == AO_FINGERPRINT_LEN);
        check("the session underneath is reachable", ao_account_session(a) != NULL);
        check("a jid is required", ao_account_new(&a, NULL, 1, 4, 0) == AO_E_ARG);
        ao_account_free(a);
    }

    puts("blind trust");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        check("on by default", ao_account_blind_trust(a) == 1);
        check("can be turned off", ao_account_set_blind_trust(a, 0) == AO_OK &&
                                   ao_account_blind_trust(a) == 0);
        check("and back on", ao_account_set_blind_trust(a, 1) == AO_OK &&
                             ao_account_blind_trust(a) == 1);

        struct kv kv = {0};
        ao_account_set_blind_trust(a, 0);
        commit(a, &kv);
        ao_account *b = NULL;
        check("the setting survives a restart", restore(&kv, ALICE, &b) == AO_OK &&
                                                ao_account_blind_trust(b) == 0);
        ao_account_free(a);
        ao_account_free(b);
        kv_free(&kv);
    }

    puts("device lists");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);

        check("nothing is known at first",
              !ao_account_has_device_list(a, BOB, AO_PROFILE_V2));

        uint32_t devices[] = {2222, 3333};
        check("a list is recorded",
              ao_account_set_device_list(a, BOB, AO_PROFILE_V2, devices, 2) == AO_OK);
        check("and is then known", ao_account_has_device_list(a, BOB, AO_PROFILE_V2));
        check("but only for the profile it was recorded under",
              !ao_account_has_device_list(a, BOB, AO_PROFILE_LEGACY));

        uint32_t bad[] = {0, 2222, AO_DEVICE_ID_MAX + 1};
        ao_account_set_device_list(a, "carol@example.com", AO_PROFILE_V2, bad, 3);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a, "carol@example.com", &devs, &n);
        check("unusable device ids are dropped", n == 1 && devs[0].device == 2222);
        free(devs);

        ao_device_list own;
        int publish = 0;
        check("own list falls back to this device",
              ao_account_own_device_list(a, AO_PROFILE_V2, &own, &publish) == AO_OK &&
              own.count == 1 && own.devices[0] == 1111);
        check("and says it must be published", publish == 1);
        ao_device_list_free(&own);

        uint32_t mine[] = {1111, 4444};
        ao_account_set_device_list(a, ALICE, AO_PROFILE_V2, mine, 2);
        ao_account_own_device_list(a, AO_PROFILE_V2, &own, &publish);
        check("a server list containing us needs no publish",
              own.count == 2 && publish == 0);
        ao_device_list_free(&own);

        uint32_t others[] = {4444};
        ao_account_set_device_list(a, ALICE, AO_PROFILE_V2, others, 1);
        ao_account_own_device_list(a, AO_PROFILE_V2, &own, &publish);
        check("a list missing us is republished with us added",
              own.count == 2 && publish == 1);
        ao_device_list_free(&own);

        ao_account_free(a);
    }

    puts("encrypt reports what it is missing");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        const char *to[] = { BOB };
        const uint8_t body[] = "hello";

        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1, body, sizeof body - 1, &r);
        check("no device list is not ready", st == AO_E_NOT_READY);
        check("and both jids are named", r.missing_device_list_count == 2);
        check("nothing is produced", r.enc.key_count == 0);
        ao_encrypt_result_free(&r);

        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1, body, sizeof body - 1, &r);
        check("a device with no bundle is not ready", st == AO_E_NOT_READY);
        check("and is named", r.missing_bundle_count == 1 &&
                              r.missing_bundles[0].device == 2222 &&
                              !strcmp(r.missing_bundles[0].jid, BOB));
        ao_encrypt_result_free(&r);

        ao_account_bundle_failed(a, BOB, 2222, AO_PROFILE_V2);
        st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1, body, sizeof body - 1, &r);
        check("a bundle that cannot be fetched does not block forever",
              st == AO_E_NO_RECIPIENTS);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
    }

    puts("a message crosses, in both profiles");
    for (int vi = 0; vi < 2; vi++) {
        ao_profile p = vi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = vi ? "(:2)" : "(legacy)";

        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, p);

        const char *body = "the eagle has landed";
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(a, p, to, 1, (const uint8_t *)body, strlen(body), &r);

        char what[64];
        snprintf(what, sizeof what, "alice encrypts %s", label);
        check(what, st == AO_OK && r.enc.key_count > 0);
        snprintf(what, sizeof what, "to bob's one device and her own %s", label);
        check(what, r.recipient_count == 2 && addressed(&r, 2222) && addressed(&r, 1111));

        ao_decrypt_result d;
        st = ao_account_decrypt(b, ALICE, &r.enc, &d);
        snprintf(what, sizeof what, "bob decrypts %s", label);
        check(what, st == AO_OK);
        snprintf(what, sizeof what, "and reads the body %s", label);
        check(what, d.plaintext_len == strlen(body) &&
                    !memcmp(d.plaintext, body, d.plaintext_len));
        snprintf(what, sizeof what, "the profile is reported %s", label);
        check(what, d.profile == p && d.sender_device == 1111);
        snprintf(what, sizeof what, "a session was established %s", label);
        check(what, d.session_established == 1);
        snprintf(what, sizeof what, "the consumed pre-key is refilled %s", label);
        check(what, d.bundle_changed == 1);
        snprintf(what, sizeof what, "the sender's fingerprint is reported %s", label);
        check(what, strlen(d.sender_fingerprint) == AO_FINGERPRINT_LEN);

        char alice_fp[AO_FINGERPRINT_LEN + 1];
        ao_account_fingerprint(a, alice_fp, sizeof alice_fp);
        snprintf(what, sizeof what, "and it is alice's %s", label);
        check(what, !strcmp(d.sender_fingerprint, alice_fp));
        ao_decrypt_result_free(&d);

        /* A redelivery (MAM after live, a resumed stream) is not a broken
         * session, and must not be reported as one: the host heals on
         * AO_E_CRYPTO, and a heal answered by a heal never ends. */
        snprintf(what, sizeof what, "redelivering the key exchange is a duplicate %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_E_DUPLICATE);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* The reply goes the other way with no key exchange. */
        const char *back = "acknowledged";
        const char *to_a[] = { ALICE };
        st = ao_account_encrypt(b, p, to_a, 1, (const uint8_t *)back, strlen(back), &r);
        snprintf(what, sizeof what, "bob replies %s", label);
        check(what, st == AO_OK);
        st = ao_account_decrypt(a, BOB, &r.enc, &d);
        snprintf(what, sizeof what, "alice reads the reply %s", label);
        check(what, st == AO_OK && d.plaintext_len == strlen(back) &&
                    !memcmp(d.plaintext, back, d.plaintext_len));
        snprintf(what, sizeof what, "which is not a key exchange %s", label);
        check(what, d.session_established == 0);
        ao_decrypt_result_free(&d);
        snprintf(what, sizeof what, "redelivering the reply is a duplicate %s", label);
        check(what, ao_account_decrypt(a, BOB, &r.enc, &d) == AO_E_DUPLICATE);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
    }

    puts("a message reaches the sender's other devices");
    {
        ao_account *a = NULL, *a2 = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a2, ALICE, 1112, 8, 0);   /* alice's second device */
        ao_account_new(&b, BOB, 2222, 8, 0);

        uint32_t alice_devices[] = {1111, 1112};
        ao_account_set_device_list(a, ALICE, AO_PROFILE_V2, alice_devices, 2);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        learn_bundle(a, a2, ALICE, AO_PROFILE_V2);

        const char *body = "sent from my phone";
        const char *to[] = { BOB };
        ao_encrypt_result r;
        check("encrypt succeeds",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)body, strlen(body), &r) == AO_OK);
        check("three devices are addressed", r.recipient_count == 3);
        check("the sender's other device is addressed", addressed(&r, 1112));
        check("and this device itself, by its session with itself", addressed(&r, 1111));

        ao_decrypt_result d;
        check("and can read it",
              ao_account_decrypt(a2, ALICE, &r.enc, &d) == AO_OK &&
              d.plaintext_len == strlen(body));
        ao_decrypt_result_free(&d);

        ao_decrypt_result d2;
        check("bob still reads it too",
              ao_account_decrypt(b, ALICE, &r.enc, &d2) == AO_OK);
        ao_decrypt_result_free(&d2);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(a2);
        ao_account_free(b);
    }

    puts("trust decides who is addressed");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        check("an unseen device is undecided",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        check("a device with no key on record cannot be trusted",
              ao_account_set_trust(a, BOB, 9999, AO_TRUST_TRUSTED) == AO_E_NO_SESSION);
        check("compromised cannot be asked for",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_COMPROMISED) == AO_E_ARG);

        /* Blind trust carries the first message, which is what records the key. */
        const char *to[] = { BOB };
        ao_encrypt_result r;
        check("blind trust lets the first message out",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)"hi", 2, &r) == AO_OK);
        ao_encrypt_result_free(&r);

        check("now the device can be trusted",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED) == AO_OK);
        check("and reads back", ao_account_trust(a, BOB, 2222) == AO_TRUST_TRUSTED);

        check("marking it untrusted works",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_UNTRUSTED) == AO_OK);
        ao_status st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                          (const uint8_t *)"hi", 2, &r);
        check("an untrusted device is not a recipient", st == AO_E_NO_RECIPIENTS);
        check("and is not reported as missing either",
              r.missing_bundle_count == 0 && r.missing_device_list_count == 0);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
    }

    puts("blind trust stops at the first verification");
    {
        ao_account *a = NULL, *b1 = NULL, *b2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b1, BOB, 2222, 8, 0);
        ao_account_new(&b2, BOB, 3333, 8, 0);

        uint32_t bobs[] = {2222, 3333};
        ao_account_set_device_list(a, BOB, AO_PROFILE_V2, bobs, 2);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(a, b1, BOB, AO_PROFILE_V2);
        learn_bundle(a, b2, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        check("both devices get the first message",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)"hi", 2, &r) == AO_OK &&
              r.recipient_count == 3 && addressed(&r, 2222) && addressed(&r, 3333));
        ao_encrypt_result_free(&r);

        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);
        check("after verifying one, the undecided one is dropped",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)"hi", 2, &r) == AO_OK &&
              r.recipient_count == 2 && addressed(&r, 2222) && !addressed(&r, 3333));
        ao_encrypt_result_free(&r);

        ao_account_set_trust(a, BOB, 3333, AO_TRUST_TRUSTED);
        check("verifying the other brings it back",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)"hi", 2, &r) == AO_OK &&
              r.recipient_count == 3);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b1);
        ao_account_free(b2);
    }

    puts("a wiped device, forgotten");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);
        ao_account_pending_clear(a);
        ao_session_ctx *sa = ao_account_session(a);

        ao_profile v2 = AO_PROFILE_V2, legacy = AO_PROFILE_LEGACY;
        check("under the other profile, nothing is forgotten",
              ao_account_forget_device(a, BOB, 2222, &v2) == AO_OK &&
              ao_session_exists(sa, AO_PROFILE_LEGACY, BOB, 2222));
        check("under its own, the session goes",
              ao_account_forget_device(a, BOB, 2222, &legacy) == AO_OK &&
              !ao_session_exists(sa, AO_PROFILE_LEGACY, BOB, 2222));
        check("and the trust stays with the key",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_TRUSTED);
        check("whole, the device is forgotten",
              ao_account_forget_device(a, BOB, 2222, NULL) == AO_OK &&
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        size_t deleted = 0;
        for (size_t i = 0; i < ao_account_pending_count(a); i++) {
            if (ao_account_pending_at(a, i)->deleted) deleted++;
        }
        check("the session, the key and the trust row are journaled as deleted", deleted == 3);
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, NULL, 0);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a, BOB, &devs, &n);
        check("no row is left for it", n == 0);
        free(devs);
        check("this account's own device is refused",
              ao_account_forget_device(a, ALICE, 1111, NULL) == AO_E_ARG);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A device forgotten and listed again starts afresh: its heartbeat count
     * went with the session it counted. */
    puts("a forgotten device's heartbeat count goes with it");
    {
        ao_account *a = NULL, *b = NULL, *b2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        const char *to[] = { ALICE };
        int all_ok = 1;
        for (int i = 1; i < AO_HEARTBEAT_AFTER; i++) {
            ao_encrypt_result r;
            ao_decrypt_result d;
            ao_account_encrypt(b, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"m", 1, &r);
            if (ao_account_decrypt(a, BOB, &r.enc, &d) != AO_OK || d.heartbeat_due) all_ok = 0;
            ao_decrypt_result_free(&d);
            ao_encrypt_result_free(&r);
        }
        check("52 messages read, none asking for a heartbeat", all_ok);
        check("the device is forgotten", ao_account_forget_device(a, BOB, 2222, NULL) == AO_OK);
        ao_account_new(&b2, BOB, 2222, 8, 0);
        introduce(a, ALICE, b2, BOB, AO_PROFILE_LEGACY);
        ao_encrypt_result r;
        ao_decrypt_result d;
        ao_account_encrypt(b2, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"m", 1, &r);
        check("its first message after is the first of a new count",
              ao_account_decrypt(a, BOB, &r.enc, &d) == AO_OK && !d.heartbeat_due);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(b2);
    }

    /* A row from before the library kept proofs (proven 0) gains its legacy
     * bit on the first legacy message after the upgrade; the trust list shows
     * nothing new for a device listed under legacy, so nothing is told. */
    puts("a proof added to an old row is no trust change");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        check("a first message is read", say(b, BOB, a, ALICE, AO_PROFILE_LEGACY, "one", NULL));
        ao_trust_rec rec;
        ao_peer_meta_get(ao_account_session(a), BOB, 2222, &rec);
        rec.proven = 0;
        ao_peer_meta_set(ao_account_session(a), BOB, 2222, &rec);
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        ao_decrypt_result d;
        ao_account_encrypt(b, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"two", 3, &r);
        check("the next one proves legacy again and tells no trust change",
              ao_account_decrypt(a, BOB, &r.enc, &d) == AO_OK && !d.trust_changed);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_trust_rec after;
        ao_peer_meta_get(ao_account_session(a), BOB, 2222, &after);
        check("while the row has the proof", (after.proven & AO_PROFILE_BIT(AO_PROFILE_LEGACY)) != 0);
        ao_account_free(a);
        ao_account_free(b);
    }

    puts("an identity key that changes");
    {
        ao_account *a = NULL, *b = NULL, *impostor = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        /* Same JID, same device id, different keys. */
        ao_account_new(&impostor, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        check("the real key is on record after the first send",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);

        check("a bundle with a different key is refused",
              learn_bundle(a, impostor, BOB, AO_PROFILE_V2) == AO_E_UNTRUSTED);
        check("and the device is compromised",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_COMPROMISED);

        /* Another row for the same peer is written between the sighting and
         * the listing: the replacement key must not have lived in the row
         * the store just moved. */
        ao_account_set_trust(a, BOB, 2223, AO_TRUST_UNDECIDED);
        ao_account_set_trust(a, BOB, 2224, AO_TRUST_UNDECIDED);

        char imp_fp[AO_FINGERPRINT_LEN + 1];
        ao_account_fingerprint(impostor, imp_fp, sizeof imp_fp);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a, BOB, &devs, &n);
        int found = 0;
        for (size_t i = 0; i < n; i++) {
            if (devs[i].device != 2222) continue;
            found = 1;
            check("the old fingerprint is still shown", strlen(devs[i].fingerprint) == AO_FINGERPRINT_LEN);
            check("and the replacement alongside it",
                  strlen(devs[i].new_fingerprint) == AO_FINGERPRINT_LEN &&
                  strcmp(devs[i].fingerprint, devs[i].new_fingerprint) != 0);
            check("the replacement is the impostor's key, after other rows were written",
                  !strcmp(devs[i].new_fingerprint, imp_fp));
        }
        check("the device is listed", found);
        free(devs);

        check("the user cannot simply re-trust it",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED) == AO_E_UNTRUSTED);

        ao_status st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                          (const uint8_t *)"hi", 2, &r);
        check("nothing is sent to it", st == AO_E_NO_RECIPIENTS);
        ao_encrypt_result_free(&r);

        check("publishing again does not clear the warning",
              learn_bundle(a, impostor, BOB, AO_PROFILE_V2) == AO_E_UNTRUSTED &&
              ao_account_trust(a, BOB, 2222) == AO_TRUST_COMPROMISED);

        check("accepting the new key returns it to undecided",
              ao_account_accept_identity(a, BOB, 2222) == AO_OK &&
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        check("accepting twice is refused",
              ao_account_accept_identity(a, BOB, 2222) == AO_E_ARG);

        ao_account_peer_devices(a, BOB, &devs, &n);
        for (size_t i = 0; i < n; i++) {
            if (devs[i].device != 2222) continue;
            check("and the new key is the one now on record",
                  !strcmp(devs[i].fingerprint, imp_fp));
        }
        free(devs);

        check("the replacement bundle is now accepted",
              learn_bundle(a, impostor, BOB, AO_PROFILE_V2) == AO_OK);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(impostor);
    }

    puts("a key exchange claiming the wrong identity");
    {
        ao_account *a = NULL, *b = NULL, *impostor = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&impostor, ALICE, 1111, 8, 0);

        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        learn_devices(impostor, BOB, AO_PROFILE_V2, 2222);
        learn_devices(impostor, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(impostor, b, BOB, AO_PROFILE_V2);

        /* Bob learns alice's real key from a real message first. */
        const char *to_b[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to_b, 1, (const uint8_t *)"hi", 2, &r);
        ao_decrypt_result d;
        check("bob reads the real message",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* Now someone else sends a key exchange as alice's device 1111. */
        ao_account_encrypt(impostor, AO_PROFILE_V2, to_b, 1, (const uint8_t *)"trust me", 8, &r);
        ao_status st = ao_account_decrypt(b, ALICE, &r.enc, &d);
        check("the key exchange is refused", st == AO_E_UNTRUSTED);
        check("the device is marked compromised",
              d.sender_trust == AO_TRUST_COMPROMISED && d.trust_changed == 1);
        check("nothing is decrypted", d.plaintext == NULL);
        check("and the claimed fingerprint is reported",
              strlen(d.sender_fingerprint) == AO_FINGERPRINT_LEN);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(impostor);
    }

    puts("a key exchange that does not authenticate pins nothing");
    {
        /* The ratchet records the sender's identity from a pre-key message
         * before it verifies the message. For a device never seen before that
         * would pin whatever key a forged first message claimed, and turn the
         * device's genuine first message into an identity change. Every
         * corruption of the key exchange must leave bob exactly as he was. */
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        /* One way only: bob has never fetched alice's bundle, so her device
         * is unknown to him until her first message. */
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        const uint8_t *key = NULL; size_t key_len = 0;
        check("bob has no key on record for alice's device",
              ao_session_peer_identity(ao_account_session(b), ALICE, 1111, &key, &key_len) != AO_OK);

        const char *to_b[] = { BOB };
        ao_encrypt_result r;
        check("alice's first message is a key exchange",
              ao_account_encrypt(a, AO_PROFILE_V2, to_b, 1, (const uint8_t *)"hi", 2, &r) == AO_OK
              && ao_encrypted_key_for(&r.enc, 2222) != NULL
              && ao_encrypted_key_for(&r.enc, 2222)->is_key_exchange);
        ao_key_entry *kex = (ao_key_entry *)ao_encrypted_key_for(&r.enc, 2222);

        /* Flip one byte at a time through the version, the pre-key id, the
         * base key, the identity key and the inner message. The trailing
         * fields (registration id, signed pre-key id) are left alone: a
         * flipped registration id still decrypts, and would establish the
         * session. */
        int every_failed = 1, crypto = 0, pinned = 0, left_session = 0;
        ao_decrypt_result d;
        for (size_t off = 0; kex->data_len > 8 && off < kex->data_len - 8; off++) {
            kex->data[off] ^= 0xff;
            ao_status st = ao_account_decrypt(b, ALICE, &r.enc, &d);
            ao_decrypt_result_free(&d);
            kex->data[off] ^= 0xff;
            if (st == AO_OK) every_failed = 0;
            if (st == AO_E_CRYPTO) crypto++;
            if (ao_session_peer_identity(ao_account_session(b), ALICE, 1111, &key, &key_len) == AO_OK)
                pinned++;
            if (ao_session_exists(ao_account_session(b), AO_PROFILE_V2, ALICE, 1111)) left_session++;
        }
        check("every corrupted key exchange is refused", every_failed);
        check("most of them as a broken message", crypto > 8);
        check("none of them pinned an identity", pinned == 0);
        check("none of them left a session behind", left_session == 0);
        check("nothing was written for the device",
              ao_account_trust(b, ALICE, 1111) == AO_TRUST_UNDECIDED);

        check("the genuine message is then read, not refused as a key change",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK && d.session_established == 1
              && d.plaintext_len == 2 && !memcmp(d.plaintext, "hi", 2));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
        ao_account_free(b);
    }

    puts("messages not for us");
    {
        ao_account *a = NULL, *b = NULL, *c = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&c, "carol@example.com", 3333, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"private", 7, &r);

        ao_decrypt_result d;
        check("a third party gets no key",
              ao_account_decrypt(c, ALICE, &r.enc, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);

        /* The host builds the element now, so the shapes the XML parser used
         * to reject arrive as structs and have to be refused here. */
        ao_key_entry empty;
        memset(&empty, 0, sizeof empty);
        empty.recipient_device_id = ao_account_device_id(b);
        ao_encrypted bad;
        memset(&bad, 0, sizeof bad);
        bad.profile = AO_PROFILE_V2;
        bad.sender_device_id = ao_account_device_id(a);
        bad.keys = &empty;
        bad.key_count = 1;
        check("a key with no data is a parse error",
              ao_account_decrypt(b, ALICE, &bad, &d) == AO_E_PARSE);
        ao_decrypt_result_free(&d);

        bad.sender_device_id = 0;
        check("a sender device of 0 is out of range",
              ao_account_decrypt(b, ALICE, &bad, &d) == AO_E_RANGE);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(c);
    }

    puts("healing a broken session");
    {
        /* A refused argument leaves the out-parameter empty: the caller
         * frees it either way. */
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_encrypted e;
        memset(&e, 0xff, sizeof e);
        check("heal with a bad profile is refused with an empty result",
              ao_account_heal(a, (ao_profile)99, BOB, 2222, 0, &e) == AO_E_ARG &&
              e.keys == NULL && e.key_count == 0 && e.iv == NULL && e.payload == NULL);
        ao_encrypted_free(&e);
        ao_account_free(a);
    }
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);

        ao_encrypted heal;
        memset(&heal, 0, sizeof heal);
        check("the bundle that built the session cannot heal it",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal)
                  == AO_E_NOT_READY);

        check("a freshly fetched bundle can",
              learn_bundle(a, b, BOB, AO_PROFILE_V2) == AO_OK &&
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal) == AO_OK &&
              heal.key_count == 1);

        ao_decrypt_result d;
        ao_status st = ao_account_decrypt(b, ALICE, &heal, &d);
        check("bob accepts the heal", st == AO_OK);
        /* Nothing to show, but the key that moved is handed back: a JET
         * transfer is sealed under it (see the key-transport section). */
        check("and there is nothing to show", d.is_key_transport == 1
              && d.plaintext != NULL && d.plaintext_len == AO_EMPTY_MESSAGE_KEY_LEN);
        check("with a rebuilt session", d.session_established == 1);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&heal);

        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("a second heal inside the window is throttled",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal)
                  == AO_E_THROTTLED);
        check("nothing is produced when throttled", heal.key_count == 0);

        check("once the window passes it is allowed again",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222,
                              1000 + AO_HEAL_WINDOW_SECONDS, &heal) == AO_OK);
        ao_encrypted_free(&heal);

        /* Finding D: a `now` before the last heal is the host clock stepped
         * backwards, not a window still running -- the window is over, so the
         * heal is allowed rather than throttled on a time it can never catch
         * up to. */
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("a clock stepped backwards is not throttled: the window is treated as expired",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1, &heal) == AO_OK);
        ao_encrypted_free(&heal);

        ao_account_set_trust(a, BOB, 2222, AO_TRUST_UNTRUSTED);
        check("an untrusted device is not healed",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 99999, &heal)
                  == AO_E_UNTRUSTED);

        ao_account_free(a);
        ao_account_free(b);
    }

    puts("a heal that fails keeps the pin");
    {
        /* A heal replaces the session, not the key. Whoever controls what the
         * account fetches can serve a bundle with the genuine identity key and
         * pre-keys that do not decode: the rebuild fails, and the device must
         * still be pinned to its key and trusted on that key, so that the
         * next bundle with another key is the identity change it is, not a
         * first sighting under a verified row. */
        ao_account *a = NULL, *b = NULL, *impostor = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&impostor, BOB, 2222, 8, 0);   /* same JID and id, another key */
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        check("alice has verified bob's device",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED) == AO_OK);
        char fp[AO_FINGERPRINT_LEN + 1];
        ao_account_fingerprint(b, fp, sizeof fp);

        /* Bob's real bundle with every pre-key cut short. */
        ao_bundle bad;
        ao_account_bundle(b, AO_PROFILE_V2, &bad);
        for (size_t i = 0; i < bad.pre_key_count; i++) bad.pre_keys[i].key_len = 5;
        check("the bundle is taken: its identity is the pinned one",
              ao_account_set_bundle(a, BOB, 2222, &bad) == AO_OK);
        ao_bundle_free(&bad);

        ao_encrypted heal;
        memset(&heal, 0, sizeof heal);
        ao_status st = ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal);
        check("the rebuild fails", st != AO_OK && st != AO_E_NOT_READY && st != AO_E_THROTTLED);
        check("nothing is produced", heal.key_count == 0);
        ao_encrypted_free(&heal);

        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a, BOB, &devs, &n);
        int found = 0;
        for (size_t i = 0; i < n; i++) {
            if (devs[i].device != 2222) continue;
            found = 1;
            check("the device is still pinned to bob's key", !strcmp(devs[i].fingerprint, fp));
            check("and still trusted", devs[i].trust == AO_TRUST_TRUSTED);
            check("and keeps the session it had", devs[i].has_session == 1);
        }
        check("the device is listed", found);
        free(devs);

        /* The session the heal meant to replace was not torn down first, so
         * the failure left it working, not the device unreachable. */
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"after", 5, &r);
        ao_decrypt_result d;
        check("alice still reaches bob over it",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK &&
              d.plaintext_len == 5 && !memcmp(d.plaintext, "after", 5));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        check("a bundle with another identity is a key change, not a first sighting",
              learn_bundle(a, impostor, BOB, AO_PROFILE_V2) == AO_E_UNTRUSTED);
        check("and the device is compromised",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_COMPROMISED);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(impostor);
    }
    {
        /* The same failed heal, and then the other door: a key exchange from
         * another identity claiming the device id. */
        ao_account *a = NULL, *b = NULL, *impostor = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&impostor, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        learn_devices(impostor, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(impostor, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(impostor, a, ALICE, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);

        ao_bundle bad;
        ao_account_bundle(b, AO_PROFILE_V2, &bad);
        for (size_t i = 0; i < bad.pre_key_count; i++) bad.pre_keys[i].key_len = 5;
        ao_account_set_bundle(a, BOB, 2222, &bad);
        ao_bundle_free(&bad);
        ao_encrypted heal;
        check("the rebuild fails",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal) == AO_E_CRYPTO);
        ao_encrypted_free(&heal);

        const char *to_a[] = { ALICE };
        ao_account_encrypt(impostor, AO_PROFILE_V2, to_a, 1, (const uint8_t *)"trust me", 8, &r);
        ao_decrypt_result d;
        check("a key exchange from another identity is refused",
              ao_account_decrypt(a, BOB, &r.enc, &d) == AO_E_UNTRUSTED);
        check("as an identity change",
              d.sender_trust == AO_TRUST_COMPROMISED && d.trust_changed == 1 && d.plaintext == NULL);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* And a heal from a good bundle, once the user has accepted nothing:
         * the compromised device is not healed. */
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("the compromised device is not healed",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000 + AO_HEAL_WINDOW_SECONDS, &heal)
                  == AO_E_UNTRUSTED);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(impostor);
    }

    puts("accepting a new key drops the bundle held for the old one");
    {
        ao_account *a = NULL, *b = NULL, *b2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&b2, BOB, 2222, 8, 0);   /* bob, reinstalled */
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        learn_devices(b2, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(b2, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(b2, a, ALICE, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        /* A fresh copy of the old bundle sits in the slot, unused. */
        learn_bundle(a, b, BOB, AO_PROFILE_V2);

        check("the new key is refused", learn_bundle(a, b2, BOB, AO_PROFILE_V2) == AO_E_UNTRUSTED);
        check("and accepted", ao_account_accept_identity(a, BOB, 2222) == AO_OK);

        ao_encrypted heal;
        check("a heal has no bundle to build on: the old key's is gone",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal) == AO_E_NOT_READY);
        ao_encrypted_free(&heal);
        check("a send asks for the bundle instead of failing the device",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r) == AO_E_NOT_READY
              && r.missing_bundle_count == 1 && r.missing_bundles[0].device == 2222);
        ao_encrypt_result_free(&r);

        char fp[AO_FINGERPRINT_LEN + 1];
        ao_account_fingerprint(b2, fp, sizeof fp);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a, BOB, &devs, &n);
        for (size_t i = 0; i < n; i++) {
            if (devs[i].device != 2222) continue;
            check("the accepted key is the pin", !strcmp(devs[i].fingerprint, fp));
        }
        free(devs);

        check("the new bundle is taken", learn_bundle(a, b2, BOB, AO_PROFILE_V2) == AO_OK);
        check("and the reinstalled bob reads what alice sends",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r) == AO_OK);
        ao_decrypt_result d;
        check("as a new session",
              ao_account_decrypt(b2, ALICE, &r.enc, &d) == AO_OK && d.session_established == 1);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(b2);
    }

    puts("the key schedule");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 4, 1000);
        ao_session_ctx *s = ao_account_session(a);

        check("the rotation is stamped at creation",
              ao_session_signed_pre_key_rotated_at(s) == 1000);
        check("pre-keys start at what was asked for", ao_session_pre_key_count(s) == 4);

        int changed = -1;
        check("nothing is due straight away",
              ao_account_maintain(a, 1000, &changed) == AO_OK);
        check("but the pre-keys are topped up to the target",
              changed == 1 && ao_session_pre_key_count(s) == AO_PRE_KEY_TARGET);
        check("the stamp is unchanged", ao_session_signed_pre_key_rotated_at(s) == 1000);

        changed = -1;
        check("a second run has nothing to do",
              ao_account_maintain(a, 1001, &changed) == AO_OK && changed == 0);

        changed = -1;
        int64_t due = 1000 + AO_SIGNED_PRE_KEY_ROTATE_SECONDS;
        check("the signed pre-key rotates when it is due",
              ao_account_maintain(a, due, &changed) == AO_OK && changed == 1);
        check("and the stamp moves", ao_session_signed_pre_key_rotated_at(s) == due);

        ao_bundle bundle;
        check("the published bundle carries the target pre-keys",
              ao_account_bundle(a, AO_PROFILE_V2, &bundle) == AO_OK &&
              bundle.pre_key_count == AO_PRE_KEY_TARGET);
        ao_bundle_free(&bundle);

        ao_account_free(a);
    }

    puts("pre-key ids are never handed out twice");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 4, 0);
        ao_session_ctx *s = ao_account_session(a);
        ao_session_refill_pre_keys(s, 8, NULL);

        ao_bundle bundle;
        ao_account_bundle(a, AO_PROFILE_V2, &bundle);
        int duplicate = 0;
        for (size_t i = 0; i < bundle.pre_key_count; i++) {
            for (size_t j = i + 1; j < bundle.pre_key_count; j++) {
                if (bundle.pre_keys[i].id == bundle.pre_keys[j].id) duplicate = 1;
            }
        }
        check("every offered pre-key has its own id", !duplicate);
        check("and the refill reached the target", bundle.pre_key_count == 8);
        ao_bundle_free(&bundle);
        ao_account_free(a);
    }

    puts("identity keys normalise across generations");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 4, 0);
        ao_session_ctx *s = ao_account_session(a);

        uint8_t out[AO_IDENTITY_KEY_LEN], out2[AO_IDENTITY_KEY_LEN];
        uint8_t raw[32];
        for (size_t i = 0; i < 32; i++) raw[i] = (uint8_t)i;

        check("legacy accepts the bare point",
              ao_session_normalize_identity(s, AO_PROFILE_LEGACY, raw, 32, out) == AO_OK &&
              out[0] == 0x05 && !memcmp(out + 1, raw, 32));
        check("legacy accepts the prefixed form and agrees",
              ao_session_normalize_identity(s, AO_PROFILE_LEGACY, out, 33, out2) == AO_OK &&
              !memcmp(out, out2, sizeof out));
        check("a wrong length is refused",
              ao_session_normalize_identity(s, AO_PROFILE_LEGACY, raw, 31, out) == AO_E_RANGE);

        /* The Ed25519 base point has y = 4/5, and (1+y)/(1-y) = 9 -- which is
         * the X25519 base point. An independently checkable vector for the
         * conversion, rather than one produced by the code it tests. */
        uint8_t ed_base[32];
        ed_base[0] = 0x58;
        for (size_t i = 1; i < 32; i++) ed_base[i] = 0x66;
        uint8_t expect[32] = {9};

        check("the ed25519 base point maps to the x25519 base point",
              ao_session_normalize_identity(s, AO_PROFILE_V2, ed_base, 32, out) == AO_OK &&
              out[0] == 0x05 && !memcmp(out + 1, expect, 32));

        /* The sign bit is not part of y and must not reach the arithmetic. */
        uint8_t signed_base[32];
        memcpy(signed_base, ed_base, 32);
        signed_base[31] |= 0x80;
        check("the sign bit does not change the result",
              ao_session_normalize_identity(s, AO_PROFILE_V2, signed_base, 32, out2) == AO_OK &&
              !memcmp(out, out2, sizeof out));

        uint8_t one[32] = {1};
        check("y = 1 has no image and is refused",
              ao_session_normalize_identity(s, AO_PROFILE_V2, one, 32, out) == AO_E_RANGE);

        uint8_t too_big[32];
        memset(too_big, 0xff, sizeof too_big);
        too_big[31] = 0x7f;   /* 2^255 - 1, above the field order */
        check("a y above the field order is refused",
              ao_session_normalize_identity(s, AO_PROFILE_V2, too_big, 32, out) == AO_E_RANGE);

        check("an unknown profile is refused",
              ao_session_normalize_identity(s, (ao_profile)9, raw, 32, out) == AO_E_ARG);

        ao_account_free(a);
    }

    puts("everything survives a restart");
    {
        struct kv alice_rows = {0}, bob_rows = {0};
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 500);
        ao_account_new(&b, BOB, 2222, 8, 500);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"before", 6, &r);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);
        check("alice's state is journaled", commit(a, &alice_rows) > 0);

        ao_decrypt_result d;
        ao_account_decrypt(b, ALICE, &r.enc, &d);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        check("bob's state is journaled", commit(b, &bob_rows) > 0);

        ao_account_free(a);
        ao_account_free(b);
        a = NULL;
        b = NULL;

        check("alice restores", restore(&alice_rows, ALICE, &a) == AO_OK);
        check("bob restores", restore(&bob_rows, BOB, &b) == AO_OK);
        check("the device id survives", ao_account_device_id(a) == 1111);
        check("the rotation stamp survives",
              ao_session_signed_pre_key_rotated_at(ao_account_session(a)) == 500);
        check("the trust decision survives",
              ao_account_trust(a, BOB, 2222) == AO_TRUST_TRUSTED);
        check("the session survives",
              ao_session_exists(ao_account_session(a), AO_PROFILE_V2, BOB, 2222));
        check("under the profile it was built in, and no other",
              !ao_session_exists(ao_account_session(a), AO_PROFILE_LEGACY, BOB, 2222));

        /* Caches are deliberately not persisted, so the host must refetch. */
        check("device lists are not persisted",
              !ao_account_has_device_list(a, BOB, AO_PROFILE_V2));

        /* The refill watermark has to survive too. If it restarts at 1 the
         * refill regenerates ids that are still live and still published, so a
         * peer holding an old bundle would start a session on a key that now
         * belongs to a different secret -- and the count gives it away, because
         * the regenerated ids overwrite instead of adding. */
        ao_session_ctx *as = ao_account_session(a);
        size_t before = ao_session_pre_key_count(as);
        unsigned added = 0;
        check("a refill after a restart adds new keys",
              ao_session_refill_pre_keys(as, (unsigned)before + 5, &added) == AO_OK &&
              added == 5);
        check("and none of them collide with a live id",
              ao_session_pre_key_count(as) == before + 5);

        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        check("and a message still crosses afterwards",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
                                 (const uint8_t *)"after", 5, &r) == AO_OK);
        check("bob reads it",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK &&
              d.plaintext_len == 5 && !memcmp(d.plaintext, "after", 5));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
        kv_free(&alice_rows);
        kv_free(&bob_rows);
    }

    puts("the cache can be dropped without losing trust");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);

        ao_account_clear_cache(a);
        check("device lists are gone", !ao_account_has_device_list(a, BOB, AO_PROFILE_V2));
        check("but trust is not", ao_account_trust(a, BOB, 2222) == AO_TRUST_TRUSTED);
        check("and so is the session", ao_session_exists(ao_account_session(a), AO_PROFILE_V2, BOB, 2222));

        ao_account_free(a);
        ao_account_free(b);
    }

    puts("status and trust names");
    /* The session with oneself (account.c): the sending device is one of the
     * recipients, its key wrapped by a session started from its own bundle,
     * so a device reads its own messages back and one device alone can
     * encrypt the chat with itself. */
    puts("one device encrypts the chat with itself");
    for (int pi = 0; pi < 2; pi++) {
        ao_profile p = pi == 0 ? AO_PROFILE_LEGACY : AO_PROFILE_V2;
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        learn_devices(a, ALICE, p, 1111);
        size_t keys_before = ao_session_pre_key_count(ao_account_session(a));
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(a, p, to, 1, (const uint8_t *)"note", 4, &r);
        check(pi == 0 ? "legacy: naming only oneself is OK" : ":2: naming only oneself is OK", st == AO_OK);
        /* Building the session with oneself now reads its own key exchange at
         * once, so the one-time pre-key it names is consumed and refilled by
         * the send itself, not days later when the message is first read back
         * (finding A). The result says to republish. */
        check("the send consumed the self session's pre-key and refilled, asking a republish",
              st == AO_OK && r.bundle_changed == 1
              && ao_session_pre_key_count(ao_account_session(a)) == AO_PRE_KEY_TARGET
              && keys_before < AO_PRE_KEY_TARGET);
        check("one key, for this device, a key exchange from its own bundle; it is the one recipient",
              st == AO_OK && r.enc.key_count == 1 && r.enc.keys[0].recipient_device_id == 1111
              && r.enc.keys[0].is_key_exchange == 1 && r.recipient_count == 1 && addressed(&r, 1111));
        check(":2 groups the own key under the own JID",
              st != AO_OK || p == AO_PROFILE_LEGACY || (r.enc.keys[0].jid && !strcmp(r.enc.keys[0].jid, ALICE)));
        check("the sending side is a session with the own address",
              ao_session_exists(ao_account_session(a), p, ALICE, 1111));
        ao_decrypt_result d;
        st = ao_account_decrypt(a, ALICE, &r.enc, &d);
        check("and the same device reads it", st == AO_OK && d.plaintext_len == 4 && !memcmp(d.plaintext, "note", 4));
        check("as its own, trusted, with its own fingerprint", st == AO_OK && d.sender_trust == AO_TRUST_TRUSTED
              && d.sender_device == 1111 && strlen(d.sender_fingerprint) == AO_FINGERPRINT_LEN);
        check("reading the own message back spends no further pre-key (already consumed at send)",
              st == AO_OK && d.bundle_changed == 0
              && ao_session_pre_key_count(ao_account_session(a)) == AO_PRE_KEY_TARGET);
        check("the own device has no trust row and no pin to decide on",
              ao_account_trust(a, ALICE, 1111) == AO_TRUST_UNDECIDED);
        ao_decrypt_result_free(&d);
        check("reading it a second time is a redelivery: DUPLICATE",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_E_DUPLICATE);
        ao_decrypt_result_free(&d);
        /* The second note: the receiving side never answers, so the sending
         * side keeps offering the key exchange, and the receiving side, which
         * knows the base key, does not spend another pre-key. */
        size_t keys_mid = ao_session_pre_key_count(ao_account_session(a));
        ao_encrypt_result r2;
        st = ao_account_encrypt(a, p, to, 1, (const uint8_t *)"again", 5, &r2);
        check("a second note goes the same way", st == AO_OK && r2.enc.key_count == 1
              && r2.enc.keys[0].is_key_exchange == 1);
        st = ao_account_decrypt(a, ALICE, &r2.enc, &d);
        check("and reads back on the ratchet", st == AO_OK && d.plaintext_len == 5 && !memcmp(d.plaintext, "again", 5));
        check("without a second pre-key spent", st == AO_OK && d.bundle_changed == 0
              && ao_session_pre_key_count(ao_account_session(a)) == keys_mid);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r2);
        /* Naming nobody at all is the same message. */
        ao_encrypt_result r0;
        check("naming no JID is OK too", ao_account_encrypt(a, p, NULL, 0, (const uint8_t *)"n", 1, &r0) == AO_OK
              && r0.enc.key_count == 1);
        ao_encrypt_result_free(&r0);
        /* A peer with no usable device is still nothing to send to. */
        learn_devices(a, BOB, p, 0);
        ao_account_set_device_list(a, BOB, p, NULL, 0);
        const char *tob[] = { BOB };
        ao_encrypt_result rb;
        check("a peer without devices is still NO_RECIPIENTS",
              ao_account_encrypt(a, p, tob, 1, (const uint8_t *)"x", 1, &rb) == AO_E_NO_RECIPIENTS);
        ao_encrypt_result_free(&rb);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
    }

    puts("a second own device alongside");
    {
        ao_account *a = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a2, ALICE, 1112, 8, 0);
        uint32_t both[] = { 1111, 1112 };
        ao_account_set_device_list(a, ALICE, AO_PROFILE_V2, both, 2);
        ao_account_set_device_list(a2, ALICE, AO_PROFILE_V2, both, 2);
        check("the other own device's bundle is learnt", learn_bundle(a, a2, ALICE, AO_PROFILE_V2) == AO_OK);
        ao_encrypt_result r;
        check("a note to oneself goes to both own devices",
              ao_account_encrypt(a, AO_PROFILE_V2, NULL, 0, (const uint8_t *)"both", 4, &r) == AO_OK
              && r.enc.key_count == 2 && r.recipient_count == 2 && addressed(&r, 1111) && addressed(&r, 1112));
        ao_decrypt_result d;
        check("the other device reads it as a peer's message",
              ao_account_decrypt(a2, ALICE, &r.enc, &d) == AO_OK && d.plaintext_len == 4
              && d.session_established == 1 && d.sender_device == 1111);
        ao_decrypt_result_free(&d);
        check("and the sending device reads its own",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_OK && d.plaintext_len == 4 && !memcmp(d.plaintext, "both", 4));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a); ao_account_free(a2);
    }

    puts("a sent message reads back on the sending device, across a restore");
    {
        ao_account *a = NULL, *b = NULL, *a2 = NULL;
        struct kv kv = {0};
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hello bob", 9, &r);
        check("encrypts to bob", st == AO_OK);
        check("two keys: bob's and the sender's own; two recipients",
              st == AO_OK && r.enc.key_count == 2 && r.recipient_count == 2 && addressed(&r, 2222) && addressed(&r, 1111)
              && ao_encrypted_key_for(&r.enc, 1111) != NULL && ao_encrypted_key_for(&r.enc, 2222) != NULL);
        commit(a, &kv);
        ao_decrypt_result d;
        check("bob reads it", ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 9 && !memcmp(d.plaintext, "hello bob", 9));
        ao_decrypt_result_free(&d);
        check("alice reads her own", ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 9 && !memcmp(d.plaintext, "hello bob", 9) && d.sender_trust == AO_TRUST_TRUSTED);
        ao_decrypt_result_free(&d);
        check("and again is a redelivery: DUPLICATE",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_E_DUPLICATE);
        ao_decrypt_result_free(&d);
        check("restored from its records (as they were before the read)", restore(&kv, ALICE, &a2) == AO_OK);
        check("the restored device reads it too, its pre-key still there", a2 && ao_account_decrypt(a2, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 9);
        ao_decrypt_result_free(&d);
        /* A message from before the device encrypted to itself: our id absent. */
        ao_encrypted old = r.enc;
        old.keys = &r.enc.keys[ao_encrypted_key_for(&r.enc, 2222) == &r.enc.keys[0] ? 0 : 1];
        old.key_count = 1;
        check("a message without our key is NOT_FOR_US as before",
              ao_account_decrypt(a, ALICE, &old, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        kv_free(&kv);
        ao_account_free(a); ao_account_free(b); ao_account_free(a2);
    }

    puts("a foreign device with our id is not us");
    {
        /* Device ids are unique in practice; when they do collide, our own
         * key exchange must never build a session on a foreign device. */
        ao_account *a = NULL, *c = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&c, "carol@example.com", 1111, 8, 0);   /* the same id */
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        ao_encrypt_result r;
        ao_decrypt_result d;
        check("legacy note to self", ao_account_encrypt(a, AO_PROFILE_LEGACY, NULL, 0, (const uint8_t *)"mine", 4, &r) == AO_OK);
        ao_status st = ao_account_decrypt(c, ALICE, &r.enc, &d);
        check("carol, with alice's id, cannot open alice's own key (legacy)", st != AO_OK && d.plaintext == NULL);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        check(":2 note to self", ao_account_encrypt(a, AO_PROFILE_V2, NULL, 0, (const uint8_t *)"mine", 4, &r) == AO_OK);
        check("carol is not addressed at all (:2 keys carry the JID)",
              ao_account_decrypt(c, ALICE, &r.enc, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);
        /* Our own key exchange with the flag cleared is not a message on any
         * session of ours: NOT_FOR_US, not a heal. */
        r.enc.keys[0].is_key_exchange = 0;
        check("an own key exchange read as a plain message is NOT_FOR_US",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a); ao_account_free(c);
    }

    puts("a self message from another identity is not a heal");
    {
        /* The archive holds a message this device id sent under an identity
         * since regenerated (the id kept; or two installations sharing a
         * directory). Its key exchange names that other identity, not this
         * one. That is not a broken session, and reporting it as one would
         * send the host to heal against its own bundle. */
        ao_account *a = NULL, *a_new = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a_new, ALICE, 1111, 8, 0);   /* same JID and id, another identity */
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(a_new, ALICE, AO_PROFILE_V2, 1111);
        ao_encrypt_result r;
        ao_decrypt_result d;
        check("the old identity's note to itself", ao_account_encrypt(a, AO_PROFILE_V2, NULL, 0, (const uint8_t *)"mine", 4, &r) == AO_OK);
        ao_account_pending_clear(a_new);
        ao_status st = ao_account_decrypt(a_new, ALICE, &r.enc, &d);
        check("is NOT_FOR_US to the new one, not CRYPTO", st == AO_E_NOT_FOR_US && d.plaintext == NULL);
        check("and no trust row appeared for the device",
              ao_account_trust(a_new, ALICE, 1111) == AO_TRUST_UNDECIDED && ao_account_pending_count(a_new) == 0);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* The own device cannot be pinned as a peer, by any door. */
        ao_bundle own;
        ao_account_bundle(a_new, AO_PROFILE_V2, &own);
        check("our own bundle under our own device id is refused",
              ao_account_set_bundle(a_new, ALICE, 1111, &own) == AO_E_ARG);
        ao_bundle_free(&own);
        const uint8_t *k = NULL; size_t kl = 0;
        check("and pins nothing",
              ao_session_peer_identity(ao_account_session(a_new), ALICE, 1111, &k, &kl) != AO_OK);
        ao_encrypted heal;
        check("a heal of our own device is refused",
              ao_account_heal(a_new, AO_PROFILE_V2, ALICE, 1111, 0, &heal) == AO_E_ARG && heal.key_count == 0);
        ao_encrypted_free(&heal);
        check("trust cannot be set on our own device",
              ao_account_set_trust(a_new, ALICE, 1111, AO_TRUST_TRUSTED) == AO_E_ARG);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        ao_account_peer_devices(a_new, ALICE, &devs, &n);
        for (size_t i = 0; i < n; i++) {
            if (devs[i].device != 1111) continue;
            check("the own device carries no pin and no trust in its own list",
                  devs[i].fingerprint[0] == 0 && devs[i].trust == AO_TRUST_UNDECIDED);
        }
        free(devs);
        ao_account_free(a); ao_account_free(a_new);
    }

    /* Finding A. The session with oneself used to leave its one-time pre-key
     * published until this device first read one of its own messages back; a
     * peer that started a session against that pre-key in the meantime
     * consumed it, and the read-back then found it gone -- AO_E_NOT_FOR_US,
     * and, since the receiving side never answers, so did every own message
     * after it. The send now consumes that pre-key itself, so the published
     * bundle never offers it to a peer and the read-back always finds it. */
    puts("the self session consumes its own pre-key at send, so a peer never races it");
    for (int pi = 0; pi < 2; pi++) {
        ao_profile p = pi == 0 ? AO_PROFILE_LEGACY : AO_PROFILE_V2;
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        learn_devices(a, ALICE, p, 1111);
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        check(pi == 0 ? "legacy: an own message encrypts" : ":2: an own message encrypts",
              ao_account_encrypt(a, p, to, 1, (const uint8_t *)"note", 4, &r) == AO_OK);
        /* The pre-key the self session's sending side named: the one a peer
         * fetching the bundle at send time would have reached for. */
        uint32_t named = 0;
        check("the sending side still offers the key exchange, naming a pre-key",
              ao_session_pending_pre_key(ao_account_session(a), p, ALICE, 1111, &named) == 1);
        check("but the send already consumed that pre-key and refilled",
              !ao_store_has_pre_key(ao_session_store(ao_account_session(a)), named)
              && r.bundle_changed == 1
              && ao_session_pre_key_count(ao_account_session(a)) == AO_PRE_KEY_TARGET);
        /* The published bundle no longer carries it, so a peer takes a fresh
         * key, never this one. */
        ao_bundle pub;
        check("fetches the bundle", ao_account_bundle(a, p, &pub) == AO_OK);
        int offered = 0;
        for (size_t i = 0; i < pub.pre_key_count; i++)
            if (pub.pre_keys[i].id == named) offered = 1;
        check("the consumed pre-key is not in the published bundle",
              !offered && pub.pre_key_count == AO_PRE_KEY_TARGET);
        ao_bundle_free(&pub);
        /* A peer consuming that very id is now a no-op (it is already gone):
         * before the fix it would have removed the live key the read-back
         * needs. The read-back is AO_OK either way after the fix. */
        check("a peer's consumption of that id finds nothing to take",
              ao_store_remove_pre_key(ao_session_store(ao_account_session(a)), named) == 0);
        ao_decrypt_result d;
        check("the own message still reads back as ours",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 4 && !memcmp(d.plaintext, "note", 4)
              && d.sender_trust == AO_TRUST_TRUSTED);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
    }

    /* Finding A, migration. A store written in the old kex-pending state --
     * a sending side with oneself but no receiving side -- is repaired on
     * restore: the exchange is read now if its pre-key is still there, or the
     * session is re-created, both sides, if a peer has already taken it. */
    puts("a restore repairs a self session left in the old kex-pending state");
    {
        /* The pre-key is still there: restore consumes it and the own message
         * reads back. */
        struct kv kv = {0};
        ao_account *a = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        /* The sending side alone, as the old self_session built it (no
         * receiving side, no consumption): straight through the session API. */
        ao_bundle own;
        check("builds the old-style sending side only",
              ao_session_bundle(ao_account_session(a), AO_PROFILE_V2, &own) == AO_OK
              && ao_session_start(ao_account_session(a), ALICE, 1111, &own, 0) == AO_OK);
        uint32_t named = 0;
        check("it names a pre-key and has no receiving side",
              ao_session_pending_pre_key(ao_account_session(a), AO_PROFILE_V2, ALICE, 1111, &named) == 1);
        ao_bundle_free(&own);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        /* An own message built on that half-open session, to read back later. */
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        check("an own message goes out on it", ao_account_encrypt(a, AO_PROFILE_V2, to, 1,
              (const uint8_t *)"pre", 3, &r) == AO_OK);
        commit(a, &kv);
        check("restore repairs it", restore(&kv, ALICE, &a2) == AO_OK);
        {
            char *ns = NULL;
            /* the receiving-side address, "<jid>/self" */
            size_t jn = strlen(ALICE);
            ns = malloc(jn + 6);
            memcpy(ns, ALICE, jn); memcpy(ns + jn, "/self", 6);
            check("the receiving side now exists and the named pre-key is consumed",
                  ao_session_exists(ao_account_session(a2), AO_PROFILE_V2, ns, 1111)
                  && !ao_store_has_pre_key(ao_session_store(ao_account_session(a2)), named));
            free(ns);
        }
        ao_decrypt_result d;
        check("and the message sent before the repair reads back",
              ao_account_decrypt(a2, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 3 && !memcmp(d.plaintext, "pre", 3));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        kv_free(&kv);
        ao_account_free(a); ao_account_free(a2);
    }
    {
        /* The pre-key is already gone (a peer took it before restore): the
         * session is re-created so the device recovers, and new own messages
         * read back even though the one sent before does not. */
        struct kv kv = {0};
        ao_account *a = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_bundle own;
        ao_session_bundle(ao_account_session(a), AO_PROFILE_V2, &own);
        ao_session_start(ao_account_session(a), ALICE, 1111, &own, 0);
        uint32_t named = 0;
        ao_session_pending_pre_key(ao_account_session(a), AO_PROFILE_V2, ALICE, 1111, &named);
        ao_bundle_free(&own);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        /* The peer's consumption: the named pre-key removed from the store. */
        check("a peer took the named pre-key before restore",
              ao_store_remove_pre_key(ao_session_store(ao_account_session(a)), named) == 1);
        commit(a, &kv);
        check("restore still succeeds, re-creating the session",
              restore(&kv, ALICE, &a2) == AO_OK);
        char *ns; size_t jn = strlen(ALICE);
        ns = malloc(jn + 6); memcpy(ns, ALICE, jn); memcpy(ns + jn, "/self", 6);
        check("both sides of the self session are present again",
              ao_session_exists(ao_account_session(a2), AO_PROFILE_V2, ALICE, 1111)
              && ao_session_exists(ao_account_session(a2), AO_PROFILE_V2, ns, 1111));
        free(ns);
        learn_devices(a2, ALICE, AO_PROFILE_V2, 1111);
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        ao_decrypt_result d;
        check("a fresh own message encrypts and reads back after recovery",
              ao_account_encrypt(a2, AO_PROFILE_V2, to, 1, (const uint8_t *)"after", 5, &r) == AO_OK
              && ao_account_decrypt(a2, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 5 && !memcmp(d.plaintext, "after", 5));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        kv_free(&kv);
        ao_account_free(a); ao_account_free(a2);
    }

    /* Finding A for the double envelope: the sending device is a :2 recipient
     * only (the legacy half is for legacy-only peers), so the dual send builds
     * and consumes the :2 self session, asks a republish, and the :2 own half
     * reads back. */
    puts("a dual-envelope send builds and consumes the self session");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        ao_encrypt_result v2, legacy;
        check("the dual send succeeds",
              ao_account_encrypt_dual(a, NULL, 0, (const uint8_t *)"v2", 2,
                                      (const uint8_t *)"lg", 2, &v2, &legacy) == AO_OK);
        check("the :2 self session was consumed; the legacy half has no own recipient",
              v2.bundle_changed == 1 && v2.enc.key_count == 1 && legacy.enc.key_count == 0);
        ao_decrypt_result d;
        check("the :2 own half reads back",
              ao_account_decrypt(a, ALICE, &v2.enc, &d) == AO_OK && d.plaintext_len == 2);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&v2);
        ao_encrypt_result_free(&legacy);
        ao_account_free(a);
    }


    puts("a device label is signed with the identity key and verified against the one on record");
    {
        ao_account *a = NULL, *b = NULL, *b2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&b2, BOB, 2222, 8, 0);   /* another identity, the same id */
        static const uint8_t label[] = "Gajim on Ubuntu Linux";
        uint8_t sig[AO_SIGNATURE_LEN], sig2[AO_SIGNATURE_LEN];
        check("bob signs his label", ao_account_sign(b, label, sizeof label - 1, sig) == AO_OK);
        check("alice cannot check it before she has bob's key",
              ao_account_verify_device_label(a, BOB, 2222, label, sizeof label - 1, sig, sizeof sig) == AO_E_NO_SESSION);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("and can once his bundle is in",
              ao_account_verify_device_label(a, BOB, 2222, label, sizeof label - 1, sig, sizeof sig) == AO_OK);
        check("a label the signature was not made over is refused",
              ao_account_verify_device_label(a, BOB, 2222, (const uint8_t *)"Gajim", 5, sig, sizeof sig) == AO_E_CRYPTO);
        check("another identity's signature under bob's id is refused",
              ao_account_sign(b2, label, sizeof label - 1, sig2) == AO_OK
              && ao_account_verify_device_label(a, BOB, 2222, label, sizeof label - 1, sig2, sizeof sig2) == AO_E_CRYPTO);
        check("a signature of the wrong length is PARSE",
              ao_account_verify_device_label(a, BOB, 2222, label, sizeof label - 1, sig, 10) == AO_E_PARSE);
        uint8_t own[AO_SIGNATURE_LEN];
        check("alice checks her own label against her own key",
              ao_account_sign(a, label, sizeof label - 1, own) == AO_OK
              && ao_account_verify_device_label(a, ALICE, 1111, label, sizeof label - 1, own, sizeof own) == AO_OK);
        check("an empty label signs and verifies too",
              ao_account_sign(a, NULL, 0, own) == AO_OK
              && ao_account_verify_device_label(a, ALICE, 1111, NULL, 0, own, sizeof own) == AO_OK);
        ao_account_free(a); ao_account_free(b); ao_account_free(b2);
    }

    {
        check("trust names are distinct",
              strcmp(ao_trust_str(AO_TRUST_UNDECIDED), ao_trust_str(AO_TRUST_TRUSTED)) &&
              strcmp(ao_trust_str(AO_TRUST_UNTRUSTED), ao_trust_str(AO_TRUST_COMPROMISED)));
        check("an unknown trust value still names something",
              ao_trust_str((ao_trust)42) != NULL);
    }

    /* XEP-0396: a key-transport message whose key seals a file. The peer
     * unwraps exactly the bytes the sender was handed, and the header's IV
     * is the file's; a device outside the session sees a session ping. */
    puts("key transport for JET");
    {
        ao_account *a = NULL, *b = NULL, *c = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&c, "carol@example.com", 3333, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);

        const char *to[] = { BOB };
        uint8_t key[16];
        memset(key, 0, sizeof key);
        ao_encrypt_result r;
        check("a refused profile leaves the result empty",
              ao_account_key_transport(a, (ao_profile)7, to, 1, key, 16, &r) == AO_E_ARG
              && r.enc.key_count == 0);
        check("a refused key length too",
              ao_account_key_transport(a, AO_PROFILE_LEGACY, to, 1, key, 24, &r) == AO_E_ARG);
        check("a key transport to bob",
              ao_account_key_transport(a, AO_PROFILE_LEGACY, to, 1, key, 16, &r) == AO_OK);
        check("no payload, a 12-byte iv, a key for bob and one for alice herself",
              r.enc.payload == NULL && r.enc.payload_len == 0 && r.enc.iv_len == 12
              && r.enc.key_count == 2 && ao_encrypted_key_for(&r.enc, 2222) != NULL
              && ao_encrypted_key_for(&r.enc, 1111) != NULL);
        uint8_t zero[16] = {0};
        check("the key is random", memcmp(key, zero, sizeof key) != 0);

        uint8_t iv[12];
        memcpy(iv, r.enc.iv, 12);
        ao_decrypt_result d;
        check("bob opens it", ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK);
        check("as a key transport carrying alice's key",
              d.is_key_transport == 1 && d.plaintext_len == 16
              && !memcmp(d.plaintext, key, 16));
        ao_decrypt_result_free(&d);

        /* The file: sealed by alice under the key she was handed, opened by
         * bob under the key he unwrapped, with the header's IV. */
        static const uint8_t file[] = "the bytes of a picture";
        uint8_t *ct = NULL; size_t ctn = 0;
        check("alice seals the file under it",
              ao_media_encrypt_with(key, 16, iv, 12, file, sizeof file, &ct, &ctn) == AO_OK
              && ctn == sizeof file + 16);
        uint8_t *pt = NULL; size_t ptn = 0;
        check("bob opens the file with the unwrapped key",
              ao_media_decrypt(key, 16, iv, 12, ct, ctn, &pt, &ptn) == AO_OK
              && ptn == sizeof file && !memcmp(pt, file, ptn));
        free(pt); free(ct);

        check("carol, outside the session, is not a recipient",
              ao_account_decrypt(c, ALICE, &r.enc, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* A 32-byte key transports too (a caller that wants AES-256). */
        uint8_t key32[32];
        check("a 32-byte key",
              ao_account_key_transport(a, AO_PROFILE_LEGACY, to, 1, key32, 32, &r) == AO_OK);
        check("bob unwraps all 32 bytes",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 32 && !memcmp(d.plaintext, key32, 32));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* Readiness is ao_account_encrypt's: a peer with no list is asked for. */
        const char *stranger[] = { "dave@example.com" };
        check("an unknown peer is not_ready with its list named",
              ao_account_key_transport(a, AO_PROFILE_LEGACY, stranger, 1, key, 16, &r)
                  == AO_E_NOT_READY && r.missing_device_list_count == 1);
        ao_encrypt_result_free(&r);

        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(c);
    }

    /* OMEMO 2's <encrypted/> has no <iv/>, so a :2 key transport carries the
     * file's IV wrapped after the key (tacky_omemo.h, ao_account_key_transport).
     * Before 2026-09-30 it was refused outright, and JET to a peer on :2 had no
     * key to send. */
    puts("key transport for JET under OMEMO 2");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to[] = { BOB };
        for (size_t kl = 16; kl <= 32; kl += 16) {
            uint8_t key[32];
            ao_encrypt_result r;
            ao_decrypt_result d;
            char what[96];
            snprintf(what, sizeof what, ":2: a %zu-byte key transport to bob", kl);
            check(what, ao_account_key_transport(a, AO_PROFILE_V2, to, 1, key, kl, &r) == AO_OK &&
                        r.enc.payload == NULL && r.enc.iv_len == 12 && r.enc.keys[0].jid != NULL);
            snprintf(what, sizeof what, ":2: bob unwraps the %zu-byte key and the IV after it", kl);
            check(what, ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK && d.is_key_transport &&
                        d.plaintext_len == kl + 12 && !memcmp(d.plaintext, key, kl) &&
                        !memcmp(d.plaintext + kl, r.enc.iv, 12));
            ao_decrypt_result_free(&d);
            ao_encrypt_result_free(&r);
        }
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A store that kept the identity and lost every pre-key row restores to
     * a device with nothing to offer -- not even to itself, whose session
     * starts from its own bundle. The first send refills before building it. */
    puts("a device whose pre-keys are all gone still reaches itself");
    {
        struct kv rows = {0};
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 4, 0);
        ao_account_new(&b, BOB, 2222, 4, 0);
        commit(a, &rows);
        ao_account_free(a);
        a = NULL;
        for (size_t i = rows.count; i-- > 0;) {
            if (!strncmp(rows.rows[i].key, "prekey/", 7)) {
                char *key = strdup(rows.rows[i].key);
                kv_del(&rows, key);
                free(key);
            }
        }
        check("it restores with no pre-keys",
              restore(&rows, ALICE, &a) == AO_OK &&
              ao_session_pre_key_count(ao_account_session(a)) == 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        check("it still encrypts to bob and to itself",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hello", 5, &r) == AO_OK
              && addressed(&r, 2222) && addressed(&r, 1111));
        check("having refilled its pre-keys to the target first",
              ao_session_pre_key_count(ao_account_session(a)) == AO_PRE_KEY_TARGET);
        ao_decrypt_result d;
        check("and reads its own message back",
              ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_OK &&
              d.plaintext_len == 5 && !memcmp(d.plaintext, "hello", 5));
        ao_decrypt_result_free(&d);
        check("as bob does",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK && d.plaintext_len == 5);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        kv_free(&rows);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A bundle whose signed pre-key signature does not verify has the right
     * shape, so it is taken; the session it would build is refused when a
     * send reaches for it, and the device is set aside rather than holding
     * every message to the peer, until a new bundle arrives. */
    puts("a bundle whose signature does not verify sets its device aside");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(b, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(b, BOB, AO_PROFILE_V2, 2222);

        ao_bundle good, forged;
        ao_account_bundle(b, AO_PROFILE_V2, &good);
        ao_account_bundle(b, AO_PROFILE_V2, &forged);
        forged.signature[10] ^= 0x40;
        /* Refused where it is set, since 2026-09-29 (it was taken and failed
         * at the send); the host then marks the fetch failed, as omemo.tcl
         * does for any refused bundle. */
        check("the forged bundle is refused",
              ao_account_set_bundle(a, BOB, 2222, &forged) == AO_E_CRYPTO);
        ao_account_bundle_failed(a, BOB, 2222, AO_PROFILE_V2);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        check("a send finds no one to address",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r)
                  == AO_E_NO_RECIPIENTS);
        check("and builds no session", !ao_session_exists(ao_account_session(a), AO_PROFILE_V2, BOB, 2222));
        ao_encrypt_result_free(&r);
        check("the next send does not ask for the bundle again",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r)
                  == AO_E_NO_RECIPIENTS && r.missing_bundle_count == 0);
        ao_encrypt_result_free(&r);

        check("a genuine bundle for the device is taken",
              ao_account_set_bundle(a, BOB, 2222, &good) == AO_OK);
        check("and the device is addressed again",
              ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r) == AO_OK
              && addressed(&r, 2222));
        ao_decrypt_result d;
        check("bob reads it", ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_bundle_free(&good);
        ao_bundle_free(&forged);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* The C suite's own check of what the binding suite covers: a message
     * from a device marked untrusted is refused before the ratchet runs, and
     * a key exchange from our own id that is not one is malformed. */
    puts("a message from an untrusted device is refused unread");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        check("bob marks alice's device untrusted",
              ao_account_set_trust(b, ALICE, 1111, AO_TRUST_UNTRUSTED) == AO_OK);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_decrypt_result d;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"psst", 4, &r);
        check("her message is refused as untrusted",
              ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_E_UNTRUSTED &&
              d.sender_trust == AO_TRUST_UNTRUSTED && d.plaintext == NULL);
        check("and no session was built from it",
              !ao_session_exists(ao_account_session(b), AO_PROFILE_V2, ALICE, 1111));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        uint8_t junk[] = { 0x33, 0x0a, 0x01 };
        ao_key_entry k = { .recipient_device_id = 1111, .is_key_exchange = 1,
                           .jid = (char *)ALICE, .data = junk, .data_len = sizeof junk };
        ao_encrypted e = { .profile = AO_PROFILE_V2, .sender_device_id = 1111,
                           .keys = &k, .key_count = 1 };
        check("a key exchange from our own device that does not parse is malformed",
              ao_account_decrypt(a, ALICE, &e, &d) == AO_E_PARSE && d.plaintext == NULL);
        ao_decrypt_result_free(&d);
        ao_account_free(a);
        ao_account_free(b);
    }

    puts("trust and bundles refuse values that are not one");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        check("a trust level that is not one is refused",
              ao_account_set_trust(a, BOB, 2222, (ao_trust)42) == AO_E_ARG &&
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        ao_bundle bundle;
        ao_account_bundle(b, AO_PROFILE_V2, &bundle);
        bundle.profile = (ao_profile)9;
        check("a bundle of neither generation is refused",
              ao_account_set_bundle(a, BOB, 2222, &bundle) == AO_E_ARG);
        ao_bundle_free(&bundle);

        /* Dropping the pin drops the decision made about it: a decision left
         * standing would greet the next key for the device as already
         * verified (or already refused). */
        ao_session_ctx *s = ao_account_session(a);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);
        check("forgetting a trusted device",
              ao_session_forget_peer(s, BOB, 2222) == AO_OK &&
              ao_session_peer_identity(s, BOB, 2222, &(const uint8_t *){NULL}, &(size_t){0})
                  == AO_E_NO_SESSION);
        check("leaves it undecided", ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_UNTRUSTED);
        check("so does forgetting an untrusted one",
              ao_session_forget_peer(s, BOB, 2222) == AO_OK &&
              ao_account_trust(a, BOB, 2222) == AO_TRUST_UNDECIDED);
        check("and forgetting it twice finds nothing",
              ao_session_forget_peer(s, BOB, 2222) == AO_E_NO_SESSION);
        ao_account_free(a);
        ao_account_free(b);
    }

    puts("a tampered payload is not a broken session");
    for (int vi = 0; vi < 2; vi++) {
        /* The server flips a byte of <payload/> and leaves the key alone: the
         * ratchet opens the key, the payload fails its tag or HMAC. That is
         * AO_E_PAYLOAD, not AO_E_CRYPTO -- the host heals on AO_E_CRYPTO, and
         * a heal here would throw away a working session and spend one of
         * the peer's pre-keys once a minute, at the server's say-so. */
        ao_profile p = vi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = vi ? "(:2)" : "(legacy)";
        char what[96];
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, p);

        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_decrypt_result d;
        ao_account_encrypt(a, p, to, 1, (const uint8_t *)"first", 5, &r);
        ao_account_decrypt(b, ALICE, &r.enc, &d);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_encrypt(a, p, to, 1, (const uint8_t *)"tampered with", 13, &r);
        r.enc.payload[0] ^= 0x01;
        snprintf(what, sizeof what, "a flipped payload byte is AO_E_PAYLOAD %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_E_PAYLOAD);
        snprintf(what, sizeof what, "with no plaintext %s", label);
        check(what, d.plaintext == NULL);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_encrypt(a, p, to, 1, (const uint8_t *)"still here", 10, &r);
        snprintf(what, sizeof what, "the next message still decrypts %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r.enc, &d) == AO_OK &&
                    d.plaintext_len == 10 && !memcmp(d.plaintext, "still here", 10));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
        ao_account_free(b);
    }

    puts("a bundle whose signature does not verify pins nothing");
    for (int vi = 0; vi < 2; vi++) {
        /* Pin before verify let whoever serves the first bundle of a device
         * pin a key of their choosing under it: the genuine bundle then read
         * as an identity change. The signed pre-key's signature is checked
         * against the bundle's identity key before anything is recorded. */
        ao_profile p = vi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = vi ? "(:2)" : "(legacy)";
        char what[96];
        ao_account *a = NULL, *b = NULL, *impostor = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&impostor, BOB, 2222, 8, 0);
        learn_devices(a, BOB, p, 2222);

        /* Bob's bundle under the impostor's identity key. */
        ao_bundle forged, other;
        ao_account_bundle(b, p, &forged);
        ao_account_bundle(impostor, p, &other);
        memcpy(forged.identity_key, other.identity_key, forged.identity_key_len);
        ao_bundle_free(&other);
        snprintf(what, sizeof what, "the forged bundle is refused %s", label);
        check(what, ao_account_set_bundle(a, BOB, 2222, &forged) == AO_E_CRYPTO);
        ao_bundle_free(&forged);

        ao_bundle flipped;
        ao_account_bundle(b, p, &flipped);
        flipped.signature[10] ^= 0x40;
        snprintf(what, sizeof what, "a flipped signature is refused %s", label);
        check(what, ao_account_set_bundle(a, BOB, 2222, &flipped) == AO_E_CRYPTO);
        ao_bundle_free(&flipped);

        const uint8_t *key = NULL;
        size_t key_len = 0;
        snprintf(what, sizeof what, "and no key is pinned for the device %s", label);
        check(what, ao_session_peer_identity(ao_account_session(a), BOB, 2222, &key, &key_len)
                        == AO_E_NO_SESSION);
        snprintf(what, sizeof what, "the genuine bundle is then a first sighting %s", label);
        check(what, learn_bundle(a, b, BOB, p) == AO_OK &&
                    ao_account_trust(a, BOB, 2222) != AO_TRUST_COMPROMISED);
        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(impostor);
    }

    /* One device, both generations (the 2026-09-30 audit's main finding):
     * sessions were keyed by device alone, so the :2 bundle and the legacy
     * one overwrote each other's slot, the session built from one clobbered
     * the other's, and whichever profile a message arrived under was read
     * with whichever session was built last -- which, once :2 is its own
     * ratchet, reads nothing. */
    puts("a device with both bundles has a session under each");
    {
        struct kv alice_rows = {0}, bob_rows = {0};
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        const char *to_a[] = { ALICE };
        int kex = -1;
        /* Legacy first, answered both ways, as a device reached before its
         * :2 keys were known is; bob's next two legacy messages are held back
         * (offline delivery, an archive), to be read after :2 has had its
         * turn: nothing the :2 session does may touch the legacy one. */
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        check("alice and bob talk legacy",
              say(a, ALICE, b, BOB, AO_PROFILE_LEGACY, "legacy", &kex) && kex == 1 &&
              say(b, BOB, a, ALICE, AO_PROFILE_LEGACY, "re: legacy", &kex) && kex == 0);
        ao_encrypt_result held1, held2;
        check("bob writes two legacy messages that arrive late",
              ao_account_encrypt(b, AO_PROFILE_LEGACY, to_a, 1, (const uint8_t *)"late one", 8, &held1) == AO_OK &&
              ao_account_encrypt(b, AO_PROFILE_LEGACY, to_a, 1, (const uint8_t *)"late two", 8, &held2) == AO_OK);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        check("alice writes to bob under :2, a key exchange of its own",
              say(a, ALICE, b, BOB, AO_PROFILE_V2, "two", &kex) && kex == 1);
        check("bob answers under :2 on the :2 session",
              say(b, BOB, a, ALICE, AO_PROFILE_V2, "re: two", &kex) && kex == 0);
        check("both sessions stand on alice's side",
              ao_session_exists(ao_account_session(a), AO_PROFILE_V2, BOB, 2222) &&
              ao_session_exists(ao_account_session(a), AO_PROFILE_LEGACY, BOB, 2222));
        check("and on bob's",
              ao_session_exists(ao_account_session(b), AO_PROFILE_V2, ALICE, 1111) &&
              ao_session_exists(ao_account_session(b), AO_PROFILE_LEGACY, ALICE, 1111));
        ao_decrypt_result d;
        check("the first late legacy message reads on the legacy session",
              ao_account_decrypt(a, BOB, &held1.enc, &d) == AO_OK && d.profile == AO_PROFILE_LEGACY &&
              d.plaintext_len == 8 && !memcmp(d.plaintext, "late one", 8));
        ao_decrypt_result_free(&d);
        check("each is its own record in the journal",
              commit(a, &alice_rows) > 0 && kv_has(&alice_rows, "session/v2/" BOB "/2222") &&
              kv_has(&alice_rows, "session/legacy/" BOB "/2222") &&
              !kv_has(&alice_rows, "session/" BOB "/2222"));
        commit(b, &bob_rows);
        ao_peer_device row;
        check("one pin, one trust row for the device, which is proven to speak both",
              peer_row(a, BOB, 2222, &row) && row.proven == (AO_PROFILE_BIT(AO_PROFILE_V2) |
                                                            AO_PROFILE_BIT(AO_PROFILE_LEGACY)) &&
              row.sessions == row.proven && strlen(row.fingerprint) == AO_FINGERPRINT_LEN);
        check("trusting it once trusts it under both",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED) == AO_OK);
        commit(a, &alice_rows);

        ao_account_free(a); a = NULL;
        ao_account_free(b); b = NULL;
        check("both restore", restore(&alice_rows, ALICE, &a) == AO_OK &&
                              restore(&bob_rows, BOB, &b) == AO_OK);
        check("a current store restores silently", ao_account_pending_count(a) == 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        check("after the restore :2 reads :2 on the old session",
              say(a, ALICE, b, BOB, AO_PROFILE_V2, "after", &kex) && kex == 0 &&
              say(b, BOB, a, ALICE, AO_PROFILE_V2, "ok", &kex) && kex == 0);
        check("and the second late legacy message still reads on its own",
              ao_account_decrypt(a, BOB, &held2.enc, &d) == AO_OK && d.profile == AO_PROFILE_LEGACY &&
              d.plaintext_len == 8 && !memcmp(d.plaintext, "late two", 8));
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&held1);
        ao_encrypt_result_free(&held2);
        check("the trust decision covers both", ao_account_trust(a, BOB, 2222) == AO_TRUST_TRUSTED);

        /* Refetching one profile's bundle (a reconnect, a heal) replaces that
         * profile's slot and nothing else: the other session is untouched. */
        check("a fresh :2 bundle for bob is taken", learn_bundle(a, b, BOB, AO_PROFILE_V2) == AO_OK);
        ao_encrypted h;
        check("a :2 heal rebuilds the :2 session",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 10000, &h) == AO_OK);
        check("bob adopts it", ao_account_decrypt(b, ALICE, &h, &d) == AO_OK && d.session_established);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&h);
        check("and the legacy session is still there",
              ao_session_exists(ao_account_session(a), AO_PROFILE_LEGACY, BOB, 2222));

        /* A message under one profile does not open with the other session:
         * the framings differ, so a :2 key relabelled legacy is not read. */
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r);
        r.enc.profile = AO_PROFILE_LEGACY;
        for (size_t i = 0; i < r.enc.key_count; i++) { free(r.enc.keys[i].jid); r.enc.keys[i].jid = NULL; }
        check("a :2 key read as legacy is refused",
              ao_account_decrypt(b, ALICE, &r.enc, &d) != AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        kv_free(&alice_rows); kv_free(&bob_rows);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A store written by the one-session-per-device code: its session rows
     * move once, under legacy -- every one of them was a version-3 ratchet,
     * whatever namespace it spoke -- and the conversation carries on. */
    puts("a store from before per-profile sessions is migrated on restore");
    {
        struct kv alice_rows = {0};
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        int kex = -1;
        check("alice and bob talk legacy", say(a, ALICE, b, BOB, AO_PROFILE_LEGACY, "hi", NULL) &&
              say(b, BOB, a, ALICE, AO_PROFILE_LEGACY, "hi back", NULL));
        commit(a, &alice_rows);
        ao_account_free(a); a = NULL;
        make_old_store(&alice_rows);
        check("the old store names the session by the bare address",
              kv_has(&alice_rows, "session/" BOB "/2222") &&
              !kv_has(&alice_rows, "session/legacy/" BOB "/2222"));
        check("it restores", restore(&alice_rows, ALICE, &a) == AO_OK);
        check("and the migration is journaled: the moved row, the old key's tombstone, the flag",
              ao_account_pending_count(a) >= 3 && commit(a, &alice_rows) >= 3 &&
              kv_has(&alice_rows, "session/legacy/" BOB "/2222") &&
              !kv_has(&alice_rows, "session/" BOB "/2222"));
        learn_devices(a, BOB, AO_PROFILE_LEGACY, 2222);
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        check("the moved session is the one bob has: her next message is no key exchange",
              say(a, ALICE, b, BOB, AO_PROFILE_LEGACY, "carried on", &kex) && kex == 0);
        check("and his reply reads", say(b, BOB, a, ALICE, AO_PROFILE_LEGACY, "yes", NULL));
        check("no :2 session came of it",
              !ao_session_exists(ao_account_session(a), AO_PROFILE_V2, BOB, 2222));
        commit(a, &alice_rows);
        ao_account_free(a); a = NULL;
        check("restored again, nothing more moves",
              restore(&alice_rows, ALICE, &a) == AO_OK && ao_account_pending_count(a) == 0);
        kv_free(&alice_rows);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* The downgrade rule: once bob's device has shown it speaks :2, alice
     * never falls back to legacy for it, whatever the server says next. */
    puts("a device proven to speak :2 is never sent legacy");
    {
        ao_account *a = NULL, *b = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a2, ALICE, 1112, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_LEGACY);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_peer_device row;
        check("before anything proves :2, legacy reaches bob",
              say(a, ALICE, b, BOB, AO_PROFILE_LEGACY, "hi", NULL));
        check("bob's row says legacy only, no downgrade",
              peer_row(a, BOB, 2222, &row) && row.proven == AO_PROFILE_BIT(AO_PROFILE_LEGACY) &&
              !row.downgrade);
        /* A listing alone proves nothing: the server writes the list. */
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        check("a :2 listing alone is shown but proves nothing",
              peer_row(a, BOB, 2222, &row) && (row.profiles & AO_PROFILE_BIT(AO_PROFILE_V2)) &&
              !(row.proven & AO_PROFILE_BIT(AO_PROFILE_V2)) &&
              say(a, ALICE, b, BOB, AO_PROFILE_LEGACY, "still legacy", NULL));
        check("a :2 bundle that verifies proves it",
              learn_bundle(a, b, BOB, AO_PROFILE_V2) == AO_OK && peer_row(a, BOB, 2222, &row) &&
              (row.proven & AO_PROFILE_BIT(AO_PROFILE_V2)));
        /* The server now withholds bob's :2 node. */
        ao_account_set_device_list(a, BOB, AO_PROFILE_V2, NULL, 0);
        check("with the :2 list gone, the row says downgrade",
              peer_row(a, BOB, 2222, &row) && row.downgrade);
        check("and a legacy send to bob fails closed",
              ao_account_encrypt(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1, &r) ==
                  AO_E_NO_RECIPIENTS && r.downgraded_count == 1 &&
              r.downgraded[0].device == 2222 && !strcmp(r.downgraded[0].jid, BOB));
        ao_encrypt_result_free(&r);
        check("the legacy session is still there, unused",
              ao_session_exists(ao_account_session(a), AO_PROFILE_LEGACY, BOB, 2222));
        /* Forgetting the cache (a reconnect) does not forget the proof. */
        struct kv rows = {0};
        commit(a, &rows);
        ao_account_free(a); a = NULL;
        restore(&rows, ALICE, &a);
        learn_devices(a, BOB, AO_PROFILE_LEGACY, 2222);
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        check("after a restart, with only the legacy list offered, still no legacy key for bob",
              ao_account_encrypt(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1, &r) ==
                  AO_E_NO_RECIPIENTS && r.downgraded_count == 1);
        ao_encrypt_result_free(&r);
        check("the proof itself survived the restart",
              peer_row(a, BOB, 2222, &row) && (row.proven & AO_PROFILE_BIT(AO_PROFILE_V2)));
        /* Our own devices are exempt: a legacy chat is still read by them. */
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        ao_account_set_device_list(a, ALICE, AO_PROFILE_LEGACY, (const uint32_t[]){1111, 1112}, 2);
        learn_bundle(a, a2, ALICE, AO_PROFILE_V2);
        learn_bundle(a, a2, ALICE, AO_PROFILE_LEGACY);
        const char *carol[] = { "carol@example.com" };
        ao_account *c = NULL;
        ao_account_new(&c, "carol@example.com", 3333, 8, 0);
        learn_devices(a, "carol@example.com", AO_PROFILE_LEGACY, 3333);
        learn_bundle(a, c, "carol@example.com", AO_PROFILE_LEGACY);
        check("our own device proven :2 still gets the legacy key of a legacy chat",
              ao_account_encrypt(a, AO_PROFILE_LEGACY, carol, 1, (const uint8_t *)"x", 1, &r) == AO_OK &&
              addressed(&r, 1112) && addressed(&r, 3333) && r.downgraded_count == 0);
        ao_encrypt_result_free(&r);
        /* :2 back: bob is reachable again, under :2. */
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_devices(b, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(b, a, ALICE, AO_PROFILE_V2);
        check("with its :2 keys back the row is clear and :2 reaches bob",
              peer_row(a, BOB, 2222, &row) && !row.downgrade &&
              say(a, ALICE, b, BOB, AO_PROFILE_V2, "back", NULL));
        kv_free(&rows);
        ao_account_free(a); ao_account_free(a2); ao_account_free(b); ao_account_free(c);
    }

    /* XEP-0384's heartbeat: after AO_HEARTBEAT_AFTER messages read from a
     * device with none sent back, an empty message moves its ratchet on. */
    puts("a heartbeat is due after 53 messages without a reply");
    for (int pi = 0; pi < 2; pi++) {
        ao_profile p = pi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = pi ? "(:2)" : "(legacy)";
        char what[96];
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, p);
        const char *to[] = { ALICE };
        int due_at = 0, all_ok = 1;
        for (int i = 1; i <= AO_HEARTBEAT_AFTER; i++) {
            ao_encrypt_result r;
            ao_decrypt_result d;
            ao_account_encrypt(b, p, to, 1, (const uint8_t *)"m", 1, &r);
            if (ao_account_decrypt(a, BOB, &r.enc, &d) != AO_OK) all_ok = 0;
            if (d.heartbeat_due && !due_at) due_at = i;
            ao_decrypt_result_free(&d);
            ao_encrypt_result_free(&r);
        }
        snprintf(what, sizeof what, "the 53rd message, and not before, asks for one %s", label);
        check(what, all_ok && due_at == AO_HEARTBEAT_AFTER);
        ao_encrypted hb;
        snprintf(what, sizeof what, "the heartbeat is one key, no payload, for bob's device %s", label);
        check(what, ao_account_heartbeat(a, p, BOB, 2222, &hb) == AO_OK && hb.key_count == 1 &&
                    hb.keys[0].recipient_device_id == 2222 && hb.payload == NULL &&
                    !hb.keys[0].is_key_exchange);
        ao_decrypt_result d;
        snprintf(what, sizeof what, "bob reads it as a key transport %s", label);
        check(what, ao_account_decrypt(b, ALICE, &hb, &d) == AO_OK && d.is_key_transport);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&hb);
        ao_encrypt_result r;
        ao_account_encrypt(b, p, to, 1, (const uint8_t *)"m", 1, &r);
        snprintf(what, sizeof what, "the count starts again after it %s", label);
        check(what, ao_account_decrypt(a, BOB, &r.enc, &d) == AO_OK && !d.heartbeat_due);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        snprintf(what, sizeof what, "no heartbeat without a session, or to oneself %s", label);
        check(what, ao_account_heartbeat(a, p, "nobody@example.com", 9, &hb) == AO_E_NO_SESSION &&
                    ao_account_heartbeat(a, p, ALICE, 1111, &hb) == AO_E_ARG);
        ao_account_free(a);
        ao_account_free(b);
    }
    puts("a reply resets the heartbeat count");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to[] = { ALICE };
        int due = 0;
        for (int i = 1; i <= 29 + AO_HEARTBEAT_AFTER + 5; i++) {
            if (i == 30) say(a, ALICE, b, BOB, AO_PROFILE_V2, "a reply", NULL);
            ao_encrypt_result r;
            ao_decrypt_result d;
            ao_account_encrypt(b, AO_PROFILE_V2, to, 1, (const uint8_t *)"m", 1, &r);
            ao_account_decrypt(a, BOB, &r.enc, &d);
            if (d.heartbeat_due) due = due ? due : i;
            ao_decrypt_result_free(&d);
            ao_encrypt_result_free(&r);
        }
        check("the count runs from the reply, not from the first message",
              due == 29 + AO_HEARTBEAT_AFTER);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* The two framings, told apart on the wire: a :2 bundle is the XEP's
     * 32-byte keys, a legacy one the 33-byte ones. */
    puts("each profile's bundle is spelled its own way");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 4, 0);
        ao_bundle l, v;
        ao_account_bundle(a, AO_PROFILE_LEGACY, &l);
        ao_account_bundle(a, AO_PROFILE_V2, &v);
        check("legacy: 33-byte identity, signed pre-key and pre-keys",
              l.identity_key_len == 33 && l.signed_pre_key_len == 33 && l.pre_keys[0].key_len == 33);
        check(":2: a 32-byte Ed25519 identity key, 32-byte Curve25519 pre-keys",
              v.identity_key_len == 32 && v.signed_pre_key_len == 32 && v.pre_keys[0].key_len == 32 &&
              !memcmp(v.signed_pre_key, l.signed_pre_key + 1, 32));
        check("and a signature of its own, over the 32-byte key",
              v.signature_len == 64 && memcmp(v.signature, l.signature, 64) != 0);
        uint8_t norm[AO_IDENTITY_KEY_LEN];
        check("the two identity keys are one key",
              ao_session_normalize_identity(ao_account_session(a), AO_PROFILE_V2, v.identity_key, 32,
                                            norm) == AO_OK && !memcmp(norm, l.identity_key, 33));
        ao_bundle_free(&l);
        ao_bundle_free(&v);
        ao_account_free(a);
    }

    /* An empty OMEMO message (a heal, a heartbeat) in each profile's own form,
     * the old stack's too: legacy wraps 32 random bytes and carries a random
     * 12-byte <iv/> in its header, which a XEP-0384 0.3 parser requires; :2
     * wraps 32 zero bytes and has no <iv/>. */
    puts("an empty message is each profile's own");
    for (int pi = 0; pi < 2; pi++) {
        ao_profile p = pi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = pi ? "(:2)" : "(legacy)";
        char what[112];
        static const uint8_t zeros[AO_EMPTY_MESSAGE_KEY_LEN];
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, p);
        say(a, ALICE, b, BOB, p, "hello", NULL);
        say(b, BOB, a, ALICE, p, "hello back", NULL);

        for (int kind = 0; kind < 2; kind++) {
            const char *name = kind ? "a heal" : "a heartbeat";
            ao_encrypted m;
            ao_status st;
            if (kind) {
                learn_bundle(a, b, BOB, p);
                st = ao_account_heal(a, p, BOB, 2222, 1000, &m);
            } else {
                st = ao_account_heartbeat(a, p, BOB, 2222, &m);
            }
            snprintf(what, sizeof what, "%s is one key and no payload %s", name, label);
            check(what, st == AO_OK && m.key_count == 1 && m.payload == NULL);
            if (p == AO_PROFILE_LEGACY) {
                snprintf(what, sizeof what, "%s carries a 12-byte <iv/> %s", name, label);
                check(what, m.iv != NULL && m.iv_len == 12 &&
                            memcmp(m.iv, zeros, 12) != 0);
            } else {
                snprintf(what, sizeof what, "%s has no <iv/> %s", name, label);
                check(what, m.iv == NULL && m.iv_len == 0);
            }
            ao_decrypt_result d;
            st = ao_account_decrypt(b, ALICE, &m, &d);
            snprintf(what, sizeof what, "bob opens %s to %s bytes %s", name,
                     p == AO_PROFILE_V2 ? "32 zero" : "32 random", label);
            check(what, st == AO_OK && d.is_key_transport &&
                        d.plaintext_len == AO_EMPTY_MESSAGE_KEY_LEN &&
                        (p == AO_PROFILE_V2) == !memcmp(d.plaintext, zeros, sizeof zeros));
            ao_decrypt_result_free(&d);
            ao_encrypted_free(&m);
        }
        snprintf(what, sizeof what, "and the session still carries messages after both %s", label);
        check(what, say(a, ALICE, b, BOB, p, "still here", NULL) &&
                    say(b, BOB, a, ALICE, p, "and here", NULL));
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A :2 empty message is not checked for its zeros on the way in (see
     * ao_account_decrypt): the 48 random bytes a sender before this change
     * wrapped still read as the session ping they are. */
    puts("a :2 empty message with other material still opens as a key transport");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        say(a, ALICE, b, BOB, AO_PROFILE_V2, "hello", NULL);
        uint8_t old[48];
        for (size_t i = 0; i < sizeof old; i++) old[i] = (uint8_t)(0xa5 ^ i);
        uint8_t *wrapped = NULL;
        size_t wn = 0;
        int kex = 0;
        ao_encrypted m;
        memset(&m, 0, sizeof m);
        ao_key_entry k = { .recipient_device_id = 2222, .jid = (char *)BOB };
        ao_status st = ao_session_encrypt_key(ao_account_session(a), AO_PROFILE_V2, BOB, 2222,
                                              old, sizeof old, &wrapped, &wn, &kex);
        k.data = wrapped; k.data_len = wn; k.is_key_exchange = kex;
        m.profile = AO_PROFILE_V2;
        m.sender_device_id = 1111;
        m.keys = &k;
        m.key_count = 1;
        ao_decrypt_result d;
        check("48 bytes that are not zeros open, as they came",
              st == AO_OK && ao_account_decrypt(b, ALICE, &m, &d) == AO_OK && d.is_key_transport &&
              d.plaintext_len == sizeof old && !memcmp(d.plaintext, old, sizeof old));
        ao_decrypt_result_free(&d);
        free(wrapped);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* The old stack answered a key exchange with an empty message, so the
     * sender's ratchet leaves the pre-key form: until it reads something of
     * ours, every message it sends repeats the exchange. ack_due asks for
     * that answer once per exchange. */
    puts("a key exchange asks for an answer until one is sent");
    for (int pi = 0; pi < 2; pi++) {
        ao_profile p = pi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *label = pi ? "(:2)" : "(legacy)";
        char what[112];
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, p);
        const char *to_bob[] = { BOB };
        ao_encrypt_result r1, r2, r3;
        ao_account_encrypt(a, p, to_bob, 1, (const uint8_t *)"one", 3, &r1);
        ao_account_encrypt(a, p, to_bob, 1, (const uint8_t *)"two", 3, &r2);
        ao_account_encrypt(a, p, to_bob, 1, (const uint8_t *)"three", 5, &r3);
        const ao_key_entry *k2 = ao_encrypted_key_for(&r2.enc, 2222);
        snprintf(what, sizeof what, "alice's messages before a reply are key exchanges %s", label);
        check(what, k2 && k2->is_key_exchange);

        ao_decrypt_result d;
        snprintf(what, sizeof what, "bob's first read of the exchange asks for an answer %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r1.enc, &d) == AO_OK &&
                    d.session_established && d.ack_due);
        ao_decrypt_result_free(&d);
        snprintf(what, sizeof what, "its repeat asks again while nothing went back %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r2.enc, &d) == AO_OK && d.ack_due);
        ao_decrypt_result_free(&d);

        ao_encrypted hb;
        snprintf(what, sizeof what, "the answer is a heartbeat, no key exchange of bob's %s", label);
        check(what, ao_account_heartbeat(b, p, ALICE, 1111, &hb) == AO_OK &&
                    hb.key_count == 1 && !hb.keys[0].is_key_exchange);
        snprintf(what, sizeof what, "a repeat read after the answer asks for nothing %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r3.enc, &d) == AO_OK &&
                    d.session_established && !d.ack_due);
        ao_decrypt_result_free(&d);

        snprintf(what, sizeof what, "alice reads the answer, which asks for nothing %s", label);
        check(what, ao_account_decrypt(a, BOB, &hb, &d) == AO_OK && d.is_key_transport &&
                    !d.ack_due && !d.session_established);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&hb);
        int kex = -1;
        snprintf(what, sizeof what, "so alice's ratchet has left the pre-key form %s", label);
        check(what, say(a, ALICE, b, BOB, p, "after", &kex) && kex == 0);
        ao_encrypt_result r4;
        ao_account_encrypt(a, p, to_bob, 1, (const uint8_t *)"plain", 5, &r4);
        snprintf(what, sizeof what, "a plain ratchet message asks for nothing %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r4.enc, &d) == AO_OK && !d.ack_due);
        ao_decrypt_result_free(&d);

        /* A new exchange is a new question: a heal. */
        ao_encrypted heal;
        learn_bundle(a, b, BOB, p);
        ao_account_heal(a, p, BOB, 2222, 1000, &heal);
        snprintf(what, sizeof what, "a heal is a new exchange and asks again %s", label);
        check(what, heal.key_count == 1 && heal.keys[0].is_key_exchange &&
                    ao_account_decrypt(b, ALICE, &heal, &d) == AO_OK && d.ack_due);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&heal);

        /* A message answers as well as a heartbeat does. */
        ao_encrypt_result r5;
        learn_bundle(a, b, BOB, p);
        ao_account_heal(a, p, BOB, 2222, 1000 + AO_HEAL_WINDOW_SECONDS, &heal);
        ao_account_encrypt(a, p, to_bob, 1, (const uint8_t *)"five", 4, &r5);
        ao_account_decrypt(b, ALICE, &heal, &d);
        ao_decrypt_result_free(&d);
        say(b, BOB, a, ALICE, p, "a reply", NULL);
        snprintf(what, sizeof what, "a reply answers the exchange as a heartbeat would %s", label);
        check(what, ao_account_decrypt(b, ALICE, &r5.enc, &d) == AO_OK &&
                    ao_encrypted_key_for(&r5.enc, 2222)->is_key_exchange && !d.ack_due);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&heal);

        /* Our own sent message read back is a key exchange with ourselves,
         * never a peer to answer. */
        const ao_key_entry *own = ao_encrypted_key_for(&r1.enc, 1111);
        snprintf(what, sizeof what, "our own key exchange read back asks for nothing %s", label);
        check(what, own && own->is_key_exchange &&
                    ao_account_decrypt(a, ALICE, &r1.enc, &d) == AO_OK && !d.ack_due);
        ao_decrypt_result_free(&d);

        ao_encrypt_result_free(&r1); ao_encrypt_result_free(&r2); ao_encrypt_result_free(&r3);
        ao_encrypt_result_free(&r4); ao_encrypt_result_free(&r5);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* The device id is the store's: a restored account keeps the one it was
     * generated with, whatever range new ones come from. */
    puts("a generated device id survives a restore");
    {
        ao_account *a = NULL, *back = NULL;
        struct kv rows = {0};
        check("an account made with device 0 has an id", ao_account_new(&a, ALICE, 0, 4, 0) == AO_OK &&
              ao_account_device_id(a) > 0 && ao_account_device_id(a) <= AO_DEVICE_ID_MAX);
        uint32_t id = ao_account_device_id(a);
        commit(a, &rows);
        check("and its restore has the same one",
              restore(&rows, ALICE, &back) == AO_OK && ao_account_device_id(back) == id);
        kv_free(&rows);
        ao_account_free(a);
        ao_account_free(back);
    }

    /* The double envelope (ao_account_encrypt_dual, reports/OMEMO_issues.md
     * §5): bob has 2222 on both lists and 2223 on the legacy list alone;
     * alice (1111) has 1112 on her legacy list alone. */
    puts("a double envelope: :2 to the :2 lists, legacy to the devices on a legacy list alone");
    {
        ao_account *a = NULL, *a2 = NULL, *b = NULL, *b3 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a2, ALICE, 1112, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&b3, BOB, 2223, 8, 0);
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222, 2223}, 2);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        ao_account_set_device_list(a, ALICE, AO_PROFILE_LEGACY, (const uint32_t[]){1111, 1112}, 2);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        learn_bundle(a, b, BOB, AO_PROFILE_LEGACY);
        learn_bundle(a, b3, BOB, AO_PROFILE_LEGACY);
        learn_bundle(a, a2, ALICE, AO_PROFILE_LEGACY);
        const char *to[] = { BOB };
        const char *v2pt = "<envelope/>", *lpt = "hi";
        ao_encrypt_result v2, lg;
        check("the double envelope is made",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)v2pt, strlen(v2pt),
                                      (const uint8_t *)lpt, strlen(lpt), &v2, &lg) == AO_OK);
        check(":2 to this device and bob's 2222, nothing else",
              v2.enc.profile == AO_PROFILE_V2 && v2.recipient_count == 2 &&
              addressed(&v2, 1111) && addressed(&v2, 2222));
        check("legacy to bob's 2223 and our 1112 alone: 2222 and this device are on a :2 list",
              lg.enc.profile == AO_PROFILE_LEGACY && lg.recipient_count == 2 &&
              addressed(&lg, 2223) && addressed(&lg, 1112) && lg.downgraded_count == 0);
        check("each under its own key and IV",
              lg.enc.iv_len == 12 && lg.enc.payload && v2.enc.payload &&
              (lg.enc.payload_len != v2.enc.payload_len ||
               memcmp(lg.enc.payload, v2.enc.payload, v2.enc.payload_len) != 0));
        ao_decrypt_result d;
        learn_bundle(b, a, ALICE, AO_PROFILE_V2);
        check("2222 reads the :2 half",
              ao_account_decrypt(b, ALICE, &v2.enc, &d) == AO_OK && d.profile == AO_PROFILE_V2 &&
              d.plaintext_len == strlen(v2pt) && !memcmp(d.plaintext, v2pt, d.plaintext_len));
        ao_decrypt_result_free(&d);
        check("and has no key in the legacy one",
              ao_account_decrypt(b, ALICE, &lg.enc, &d) == AO_E_NOT_FOR_US);
        ao_decrypt_result_free(&d);
        check("2223 reads the legacy half",
              ao_account_decrypt(b3, ALICE, &lg.enc, &d) == AO_OK && d.profile == AO_PROFILE_LEGACY &&
              d.plaintext_len == 2 && !memcmp(d.plaintext, "hi", 2));
        ao_decrypt_result_free(&d);
        check("our 1112 reads the legacy half",
              ao_account_decrypt(a2, ALICE, &lg.enc, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);

        /* Nobody on a legacy list alone: one element. */
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222}, 1);
        ao_account_set_device_list(a, ALICE, AO_PROFILE_LEGACY, (const uint32_t[]){1111}, 1);
        check("with nobody on a legacy list alone there is no legacy half",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)v2pt, strlen(v2pt),
                                      (const uint8_t *)lpt, strlen(lpt), &v2, &lg) == AO_OK &&
              v2.recipient_count == 2 && lg.enc.key_count == 0 && lg.recipient_count == 0);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);

        /* A device on both lists that is untrusted is not sent legacy instead. */
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222, 2223}, 2);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_UNTRUSTED);
        check("an untrusted device on both lists gets neither half",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)v2pt, strlen(v2pt),
                                      (const uint8_t *)lpt, strlen(lpt), &v2, &lg) == AO_OK &&
              !addressed(&v2, 2222) && !addressed(&lg, 2222) && addressed(&lg, 2223));
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222}, 1);
        check("and with no other device bob is not reached at all",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)v2pt, strlen(v2pt),
                                      (const uint8_t *)lpt, strlen(lpt), &v2, &lg) ==
                  AO_E_NO_RECIPIENTS && v2.enc.key_count == 0 && lg.enc.key_count == 0);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        ao_account_set_trust(a, BOB, 2222, AO_TRUST_TRUSTED);

        /* A device proven to speak :2 that lost its :2 listing: downgraded. */
        ao_account_set_device_list(a, BOB, AO_PROFILE_V2, NULL, 0);
        check("a proven :2 device that is on the legacy list alone is not sent legacy",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)v2pt, strlen(v2pt),
                                      (const uint8_t *)lpt, strlen(lpt), &v2, &lg) ==
                  AO_E_NO_RECIPIENTS && lg.downgraded_count == 1 && lg.downgraded[0].device == 2222);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        check("unless a room lifts the rule (AO_ENCRYPT_LIFT_DOWNGRADE)",
              ao_account_encrypt_flags(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1,
                                       AO_ENCRYPT_LIFT_DOWNGRADE, &lg) == AO_OK &&
              addressed(&lg, 2222) && lg.downgraded_count == 0);
        ao_encrypt_result_free(&lg);
        check("an unknown flag is ARG",
              ao_account_encrypt_flags(a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1,
                                       2u, &lg) == AO_E_ARG);
        ao_encrypt_result_free(&lg);
        /* A key transport keeps the rule, and lifts it by the same flag
         * (a host that does not speak :2). */
        uint8_t ktk[16];
        check("a key transport keeps the rule",
              ao_account_key_transport(a, AO_PROFILE_LEGACY, to, 1, ktk, 16, &lg) ==
                  AO_E_NO_RECIPIENTS && lg.downgraded_count == 1);
        ao_encrypt_result_free(&lg);
        check("and lifts it with AO_ENCRYPT_LIFT_DOWNGRADE",
              ao_account_key_transport_flags(a, AO_PROFILE_LEGACY, to, 1, ktk, 16,
                                             AO_ENCRYPT_LIFT_DOWNGRADE, &lg) == AO_OK &&
              addressed(&lg, 2222) && lg.downgraded_count == 0 && !lg.enc.payload);
        ao_encrypt_result_free(&lg);
        check("an unknown key-transport flag is ARG",
              ao_account_key_transport_flags(a, AO_PROFILE_LEGACY, to, 1, ktk, 16,
                                             2u, &lg) == AO_E_ARG);
        ao_encrypt_result_free(&lg);
        ao_account_free(a); ao_account_free(a2); ao_account_free(b); ao_account_free(b3);
    }

    /* The double envelope is held, or goes out, as a whole: no ratchet moves
     * for a message that is not sent. */
    puts("a double envelope that cannot go out moves no ratchet");
    {
        ao_account *a = NULL, *b = NULL, *b3 = NULL;
        struct kv rows = {0};
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&b3, BOB, 2223, 8, 0);
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222, 2223}, 2);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_devices(a, ALICE, AO_PROFILE_LEGACY, 1111);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        const char *to[] = { BOB };
        ao_encrypt_result v2, lg;
        check("2223's legacy bundle missing holds the whole message",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)"e", 1, (const uint8_t *)"l", 1,
                                      &v2, &lg) == AO_E_NOT_READY &&
              lg.missing_bundle_count == 1 && lg.missing_bundles[0].device == 2223 &&
              v2.missing_bundle_count == 0 && v2.enc.key_count == 0);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        commit(a, &rows);
        char *key = NULL;
        ao_rec_key(AO_REC_SESSION, 0, "v2/" BOB, strlen("v2/" BOB), 2222, &key);
        const struct row *before = NULL;
        for (size_t i = 0; i < rows.count; i++) if (!strcmp(rows.rows[i].key, key)) before = &rows.rows[i];
        uint8_t *was = NULL; size_t was_len = 0;
        if (before) { was = malloc(before->len); memcpy(was, before->value, before->len); was_len = before->len; }
        check("the :2 session was started, as a retry would start it", before != NULL);

        /* 2223's legacy session is one the ratchet cannot use. */
        learn_bundle(a, b3, BOB, AO_PROFILE_LEGACY);
        const char *lname = "legacy/" BOB;
        uint8_t junk[16] = {1, 2, 3};
        uint8_t *rec = NULL; size_t rec_len = 0;
        ao_rec_encode_addressed(AO_REC_SESSION, lname, strlen(lname), 2223, junk, sizeof junk,
                                &rec, &rec_len);
        ao_account_restore(a, rec, rec_len);
        free(rec);
        commit(a, &rows);
        ao_status st = ao_account_encrypt_dual(a, to, 1, (const uint8_t *)"e", 1,
                                               (const uint8_t *)"l", 1, &v2, &lg);
        check("a legacy half that will not wrap fails the message",
              st != AO_OK && st != AO_E_NOT_READY && st != AO_E_NO_RECIPIENTS &&
              v2.enc.key_count == 0 && lg.enc.key_count == 0);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        commit(a, &rows);
        const struct row *after = NULL;
        for (size_t i = 0; i < rows.count; i++) if (!strcmp(rows.rows[i].key, key)) after = &rows.rows[i];
        check("and the :2 session it wrapped a key on is as it was",
              after && was && after->len == was_len && !memcmp(after->value, was, was_len));
        /* Mended, the next message is the next message: 2222's first key is
         * still a key exchange, and it opens. */
        ao_session_drop(ao_account_session(a), AO_PROFILE_LEGACY, BOB, 2223);
        ao_account_set_device_list(a, BOB, AO_PROFILE_LEGACY, (const uint32_t[]){2222}, 1);
        learn_bundle(b, a, ALICE, AO_PROFILE_V2);
        ao_decrypt_result d;
        check("mended, the :2 half goes out and 2222 reads it",
              ao_account_encrypt_dual(a, to, 1, (const uint8_t *)"e", 1, (const uint8_t *)"l", 1,
                                      &v2, &lg) == AO_OK &&
              ao_account_decrypt(b, ALICE, &v2.enc, &d) == AO_OK && d.session_established);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&v2); ao_encrypt_result_free(&lg);
        free(was); free(key);
        kv_free(&rows);
        ao_account_free(a); ao_account_free(b); ao_account_free(b3);
    }

    /* A device's last message that decrypted, and when it was first seen:
     * what a host needs to tell an own device still in use from a reinstall
     * left behind (reports/OMEMO_issues.md §10). */
    puts("a device's last activity is the time of its last message that decrypted");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 1000);
        ao_account_new(&b, BOB, 2222, 8, 1000);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to_bob[] = { BOB };
        const int64_t now = 2000000000;
        ao_peer_device row;
        ao_decrypt_result d;

        memset(&row, 0xff, sizeof row);
        check("a device only a bundle has shown has no times",
              peer_row(b, ALICE, 1111, &row) && row.first_seen == 0 && row.last_active == 0);

        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"old", 3, &r);
        check("a message from 100 days ago decrypts",
              ao_account_decrypt_at(b, ALICE, &r.enc, now - 100 * 86400, now, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        check("its time is the device's last activity, and now its first sighting",
              peer_row(b, ALICE, 1111, &row) && row.last_active == now - 100 * 86400 &&
              row.first_seen == now);
        check("a redelivery moves nothing",
              ao_account_decrypt_at(b, ALICE, &r.enc, now, now, &d) == AO_E_DUPLICATE &&
              peer_row(b, ALICE, 1111, &row) && row.last_active == now - 100 * 86400);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"older", 5, &r);
        ao_account_decrypt_at(b, ALICE, &r.enc, now - 200 * 86400, now, &d);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        check("an older message does not move it back",
              peer_row(b, ALICE, 1111, &row) && row.last_active == now - 100 * 86400);

        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"soon", 4, &r);
        ao_account_decrypt_at(b, ALICE, &r.enc, now - 100 * 86400 + AO_ACTIVE_STEP - 1, now, &d);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        check("one within AO_ACTIVE_STEP writes nothing",
              peer_row(b, ALICE, 1111, &row) && row.last_active == now - 100 * 86400);

        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"future", 6, &r);
        ao_account_decrypt_at(b, ALICE, &r.enc, now + 86400, now, &d);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        check("a time past now is taken as now",
              peer_row(b, ALICE, 1111, &row) && row.last_active == now);

        ao_encrypted hb;
        ao_account_heartbeat(a, AO_PROFILE_V2, BOB, 2222, &hb);
        ao_account_decrypt_at(b, ALICE, &hb, 0, now + 2 * AO_ACTIVE_STEP, &d);
        check("a key transport counts, and time 0 is now",
              d.is_key_transport && peer_row(b, ALICE, 1111, &row) &&
              row.last_active == now + 2 * AO_ACTIVE_STEP && row.first_seen == now);
        ao_decrypt_result_free(&d);
        ao_encrypted_free(&hb);

        /* A message that fails its payload tag is not the device's word. */
        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"tampered", 8, &r);
        r.enc.payload[0] ^= 1;
        check("a tampered message stamps nothing",
              ao_account_decrypt_at(b, ALICE, &r.enc, 0, now + 10 * AO_ACTIVE_STEP, &d) == AO_E_PAYLOAD &&
              peer_row(b, ALICE, 1111, &row) && row.last_active == now + 2 * AO_ACTIVE_STEP);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        /* Our own message read back: this device has no trust row. */
        ao_account_encrypt(a, AO_PROFILE_V2, to_bob, 1, (const uint8_t *)"mine", 4, &r);
        ao_peer_device *devs = NULL;
        size_t n = 0;
        check("our own message read back stamps no row for this device",
              ao_account_decrypt_at(a, ALICE, &r.enc, 0, now, &d) == AO_OK &&
              ao_account_peer_devices(a, ALICE, &devs, &n) == AO_OK &&
              (n == 0 || (!peer_row(a, ALICE, 1111, &row) || row.last_active == 0)));
        free(devs);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);

        struct kv rows = {0};
        commit(b, &rows);
        ao_account *back = NULL;
        check("the times survive a restore",
              restore(&rows, BOB, &back) == AO_OK && peer_row(back, ALICE, 1111, &row) &&
              row.last_active == now + 2 * AO_ACTIVE_STEP && row.first_seen == now);
        kv_free(&rows);
        ao_account_free(back);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* Finding B. stamp_active compared against last_active + AO_ACTIVE_STEP,
     * which overflows (UB) for a row whose last_active the store hands back
     * near INT64_MAX. As a difference it cannot, and a later message with a
     * smaller time never rewrites the row backwards. */
    puts("a trust row with last_active near INT64_MAX does not misbehave");
    {
        int64_t now = 2000000000;
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, now);
        ao_account_new(&b, BOB, 2222, 8, now);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        ao_decrypt_result d;
        check("bob sends and alice reads, building the trust row",
              ao_account_encrypt(b, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r) == AO_OK
              && ao_account_decrypt_at(a, BOB, &r.enc, now, now, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        /* Poke the row's last_active to just under INT64_MAX. */
        ao_trust_rec meta;
        ao_peer_meta_get(ao_account_session(a), BOB, 2222, &meta);
        meta.last_active = INT64_MAX - 1;
        check("the extreme time stores",
              ao_peer_meta_set(ao_account_session(a), BOB, 2222, &meta) == AO_OK);
        /* A further message with a far smaller time: the comparison must not
         * overflow, and must not move last_active backwards. */
        check("a later message with a smaller time decrypts",
              ao_account_encrypt(b, AO_PROFILE_V2, to, 1, (const uint8_t *)"yo", 2, &r) == AO_OK
              && ao_account_decrypt_at(a, BOB, &r.enc, now, now, &d) == AO_OK);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_peer_device row;
        check("last_active is left at the extreme value, not rewound",
              peer_row(a, BOB, 2222, &row) && row.last_active == INT64_MAX - 1);
        ao_account_free(a); ao_account_free(b);
    }

    puts("note_seen stamps a first sighting only where there is none");
    {
        ao_account *a = NULL, *b = NULL, *c = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 1000);
        ao_account_new(&b, BOB, 2222, 8, 1000);
        ao_account_new(&c, BOB, 3333, 8, 1000);
        learn_bundle(a, b, BOB, AO_PROFILE_LEGACY);
        learn_bundle(a, c, BOB, AO_PROFILE_LEGACY);
        size_t n = 99;
        ao_peer_device row;
        ao_account_pending_clear(a);
        check("two rows without one are stamped",
              ao_account_note_seen(a, BOB, 5000, &n) == AO_OK && n == 2 &&
              ao_account_pending_count(a) == 2 &&
              peer_row(a, BOB, 2222, &row) && row.first_seen == 5000 && row.last_active == 0);
        ao_account_pending_clear(a);
        check("a second call stamps nothing and keeps the first time",
              ao_account_note_seen(a, BOB, 9000, &n) == AO_OK && n == 0 &&
              ao_account_pending_count(a) == 0 &&
              peer_row(a, BOB, 3333, &row) && row.first_seen == 5000);
        check("another JID's rows are not touched",
              ao_account_note_seen(a, "carol@example.com", 9000, &n) == AO_OK && n == 0);
        check("a time of 0 is refused", ao_account_note_seen(a, BOB, 0, &n) == AO_E_ARG);
        ao_account_free(a);
        ao_account_free(b);
        ao_account_free(c);
    }

    puts("an account opened with nothing restored has no key to check its own label with");
    {
        ao_account *a = NULL;
        ao_account_open(&a, ALICE);
        static const uint8_t label[] = "a label";
        uint8_t sig[AO_SIGNATURE_LEN];
        memset(sig, 0, sizeof sig);
        check("its own device (id 0 until restored) is unknown",
              ao_account_verify_device_label(a, ALICE, 0, label, sizeof label - 1,
                                             sig, sizeof sig) == AO_E_NO_SESSION);
        ao_account_free(a);
    }

    puts("a message under no profile is refused before anything is read");
    {
        ao_account *a = NULL;
        ao_account_new(&a, ALICE, 1111, 2, 0);
        ao_key_entry k = { .recipient_device_id = 1111, .data = (uint8_t *)"x", .data_len = 1 };
        ao_encrypted e = { .profile = (ao_profile)99, .sender_device_id = 2222,
                           .keys = &k, .key_count = 1 };
        ao_decrypt_result d;
        check("ARG, and the result names the profile it was given",
              ao_account_decrypt_at(a, BOB, &e, 0, 0, &d) == AO_E_ARG &&
              d.plaintext == NULL && d.sender_device == 2222);
        ao_decrypt_result_free(&d);
        ao_account_free(a);
    }

    /* forget_device drops the heal window with the session: a device listed
     * again is healed afresh, not refused as inside a window kept for a
     * session that is gone. */
    puts("a forgotten device takes its heal window with it");
    {
        ao_account *a = NULL, *b = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        ao_encrypt_result_free(&r);
        ao_encrypted heal;
        memset(&heal, 0, sizeof heal);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("a heal opens a window",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1000, &heal) == AO_OK);
        ao_encrypted_free(&heal);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("inside which another heal is throttled",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1001, &heal) == AO_E_THROTTLED);
        check("the device is forgotten", ao_account_forget_device(a, BOB, 2222, NULL) == AO_OK);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"again", 5, &r);
        ao_encrypt_result_free(&r);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("and listed again it heals at once, the old window gone",
              ao_account_heal(a, AO_PROFILE_V2, BOB, 2222, 1002, &heal) == AO_OK);
        ao_encrypted_free(&heal);
        ao_account_free(a);
        ao_account_free(b);
    }

    /* A store that lost pre-key rows (a host restoring a partial backup)
     * comes back short of the target; the first key exchange read -- here
     * this device's own message, read back from the archive -- refills it
     * and asks for the bundle to be published again. */
    puts("an own key exchange read back refills a store short of pre-keys");
    {
        ao_account *a = NULL;
        struct kv kv = {0};
        ao_account_new(&a, ALICE, 1111, 8, 0);
        learn_devices(a, ALICE, AO_PROFILE_V2, 1111);
        ao_encrypt_result r;
        check("a note to self goes out",
              ao_account_encrypt(a, AO_PROFILE_V2, NULL, 0, (const uint8_t *)"note", 4, &r) == AO_OK);
        commit(a, &kv);
        ao_account_free(a);
        a = NULL;
        size_t dropped = 0;
        for (size_t i = kv.count; i-- > 0 && dropped < 5;) {
            ao_rec_view v;
            if (ao_rec_decode(kv.rows[i].value, kv.rows[i].len, &v) != AO_OK ||
                v.kind != AO_REC_PRE_KEY) continue;
            char *key = strdup(kv.rows[i].key);
            kv_del(&kv, key);
            free(key);
            dropped++;
        }
        ao_decrypt_result d;
        memset(&d, 0, sizeof d);
        check("five pre-key rows gone, the store still restores",
              dropped == 5 && restore(&kv, ALICE, &a) == AO_OK);
        check("the message reads back, and the bundle is to be republished",
              a && ao_account_decrypt(a, ALICE, &r.enc, &d) == AO_OK &&
              d.plaintext_len == 4 && d.bundle_changed == 1);
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        ao_account_free(a);
        kv_free(&kv);
    }

    /* Audit 2026-10-05 (account), H1: the repair read an old self exchange
     * whenever its one-time pre-key was still here, without asking whether
     * the signed pre-key it names was. Two rotations drop it, the read
     * failed with AO_E_CRYPTO, and every send failed with it for good. */
    puts("a self session left kex-pending is rebuilt when its signed pre-key was rotated away");
    for (int restart = 0; restart < 2; restart++) {
        struct kv kv = {0};
        ao_account *a = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_session_ctx *sc = ao_account_session(a);
        ao_bundle own;
        uint32_t named = 0;
        check(restart ? "the old-style sending side, restarted after two rotations"
                      : "the old-style sending side, then two rotations",
              ao_session_bundle(sc, AO_PROFILE_V2, &own) == AO_OK
              && ao_session_start(sc, ALICE, 1111, &own, 0) == AO_OK
              && ao_session_pending_pre_key(sc, AO_PROFILE_V2, ALICE, 1111, &named) == 1
              && ao_session_rotate_signed_pre_key(sc, 1) == AO_OK
              && ao_session_rotate_signed_pre_key(sc, 2) == AO_OK);
        const uint8_t *spk = NULL; size_t spk_len = 0;
        check("the exchange's pre-key is still here, its signed pre-key is not",
              ao_store_has_pre_key(ao_session_store(sc), named)
              && ao_store_get_signed_pre_key(ao_session_store(sc), own.signed_pre_key_id,
                                             &spk, &spk_len) != 0);
        ao_bundle_free(&own);
        ao_account *use = a;
        if (restart) {
            commit(a, &kv);
            check("the store restores", restore(&kv, ALICE, &a2) == AO_OK);
            use = a2;
        }
        learn_devices(use, ALICE, AO_PROFILE_V2, 1111);
        const char *to[] = { ALICE };
        ao_encrypt_result r;
        ao_decrypt_result d;
        memset(&d, 0, sizeof d);
        ao_status st = ao_account_encrypt(use, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r);
        check("an own message encrypts", st == AO_OK);
        check("and reads back on the sending device",
              st == AO_OK && ao_account_decrypt(use, ALICE, &r.enc, &d) == AO_OK
              && d.plaintext_len == 1 && d.plaintext[0] == 'x');
        ao_decrypt_result_free(&d);
        ao_encrypt_result_free(&r);
        st = ao_account_encrypt(use, AO_PROFILE_V2, to, 1, (const uint8_t *)"y", 1, &r);
        check("and so does the next", st == AO_OK);
        ao_encrypt_result_free(&r);
        kv_free(&kv);
        ao_account_free(a); ao_account_free(a2);
    }

    /* Audit 2026-10-05 (account), M1: a named peer that got no key was
     * reported sent as long as another device of our own got one. */
    puts("a peer none of whose devices gets a key is no recipient, whatever our other devices get");
    {
        ao_account *a = NULL, *a3 = NULL, *b = NULL, *c = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&a3, ALICE, 3333, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        ao_account_new(&c, "carol@example.com", 4444, 8, 0);
        uint32_t mine[] = { 1111, 3333 };
        ao_account_set_device_list(a, ALICE, AO_PROFILE_V2, mine, 2);
        learn_bundle(a, a3, ALICE, AO_PROFILE_V2);
        learn_devices(a, BOB, AO_PROFILE_V2, 2222);
        learn_bundle(a, b, BOB, AO_PROFILE_V2);
        check("bob's only device is untrusted",
              ao_account_set_trust(a, BOB, 2222, AO_TRUST_UNTRUSTED) == AO_OK);
        const char *to[] = { BOB };
        ao_encrypt_result r;
        ao_status st = ao_account_encrypt(a, AO_PROFILE_V2, to, 1, (const uint8_t *)"hi", 2, &r);
        check("a message to bob is NO_RECIPIENTS, though our other device could read it",
              st == AO_E_NO_RECIPIENTS);
        ao_encrypt_result_free(&r);
        uint8_t key[32];
        memset(key, 9, sizeof key);
        st = ao_account_key_transport(a, AO_PROFILE_V2, to, 1, key, sizeof key, &r);
        check("and so is a key transport to him", st == AO_E_NO_RECIPIENTS);
        ao_encrypt_result_free(&r);
        st = ao_account_encrypt(a, AO_PROFILE_V2, NULL, 0, (const uint8_t *)"me", 2, &r);
        check("a note to ourselves still reaches both own devices",
              st == AO_OK && r.recipient_count == 2 && addressed(&r, 3333));
        ao_encrypt_result_free(&r);
        /* Several peers (a room): one reached is enough here; the room host
         * names the rest from `recipients`. */
        learn_devices(a, "carol@example.com", AO_PROFILE_V2, 4444);
        learn_bundle(a, c, "carol@example.com", AO_PROFILE_V2);
        const char *room[] = { BOB, "carol@example.com" };
        st = ao_account_encrypt(a, AO_PROFILE_V2, room, 2, (const uint8_t *)"all", 3, &r);
        check("with carol reachable beside bob the message goes, to carol and not bob",
              st == AO_OK && addressed(&r, 4444) && !addressed(&r, 2222));
        ao_encrypt_result_free(&r);
        ao_account_free(a); ao_account_free(a3); ao_account_free(b); ao_account_free(c);
    }

    /* Audit 2026-10-05 (store), H1, end to end: each fresh key exchange a
     * peer sends 2000 messages ahead archives our state and stores one with
     * 2000 skipped keys, so a handful take the session record past
     * AO_FIELD_MAX. The store refused it then, every message from the device
     * and every send to it failed (AO_E_NOMEM) for good. */
    puts("a session record a peer grows past 1 MiB still decrypts, encrypts and restores");
    {
        struct kv kv = {0};
        ao_account *a = NULL, *b = NULL, *a2 = NULL;
        ao_account_new(&a, ALICE, 1111, 8, 0);
        ao_account_new(&b, BOB, 2222, 8, 0);
        introduce(a, ALICE, b, BOB, AO_PROFILE_V2);
        check("alice and bob talk", say(b, BOB, a, ALICE, AO_PROFILE_V2, "hello", NULL));
        const ao_profile v2 = AO_PROFILE_V2;
        const char *to[] = { ALICE };
        int all_read = 1;
        for (int round = 0; round < 8 && all_read; round++) {
            /* Bob starts over with alice's current bundle: a fresh base key
             * under the same identity. */
            ao_account_forget_device(b, ALICE, 1111, &v2);
            learn_bundle(b, a, ALICE, AO_PROFILE_V2);
            ao_encrypt_result r;
            memset(&r, 0, sizeof r);
            for (int i = 0; i < 2001; i++) {
                ao_encrypt_result_free(&r);
                if (ao_account_encrypt(b, AO_PROFILE_V2, to, 1, (const uint8_t *)"gap", 3, &r)
                    != AO_OK) { all_read = 0; break; }
            }
            ao_account_pending_clear(b);
            ao_decrypt_result d;
            memset(&d, 0, sizeof d);
            if (!all_read || ao_account_decrypt(a, BOB, &r.enc, &d) != AO_OK) all_read = 0;
            ao_decrypt_result_free(&d);
            ao_encrypt_result_free(&r);
            commit(a, &kv);
        }
        check("alice reads each of bob's eight key exchanges, 2000 messages apart", all_read);
        char *addr = ao_session_address_name(AO_PROFILE_V2, BOB);
        const uint8_t *rec = NULL; size_t rec_len = 0;
        check("the session record is past AO_FIELD_MAX",
              addr && ao_store_get_session(ao_session_store(ao_account_session(a)), addr,
                                           strlen(addr), 2222, &rec, &rec_len) == 0
              && rec_len > AO_FIELD_MAX);
        free(addr);
        check("alice still encrypts to bob, and bob reads it",
              say(a, ALICE, b, BOB, AO_PROFILE_V2, "still here", NULL));
        commit(a, &kv);
        check("alice's store, with that record in it, restores",
              restore(&kv, ALICE, &a2) == AO_OK);
        check("and the restored alice reads bob's reply",
              a2 && say(b, BOB, a2, ALICE, AO_PROFILE_V2, "and you", NULL));
        kv_free(&kv);
        ao_account_free(a); ao_account_free(b); ao_account_free(a2);
    }

    printf("%s (%d checks, %d failed)\n",
           failures ? "FAILED" : "all passed", checks, failures);
    return failures ? 1 : 0;
}
