/* Two parties, a real libomemo-c session.
 *
 * This is the proof that the ratchet is wired: Alice fetches Bob's published
 * bundle, starts a session, wraps a message key; Bob unwraps it having never
 * seen Alice before. If the store callbacks, the crypto provider or the bundle
 * export were wrong, this is where it shows.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "tacky_omemo.h"
#include "internal.h"   /* ao_session_pending_pre_key */

static int failed = 0;

static void check(const char *name, int cond) {
    printf("  %-4s %s\n", cond ? "ok" : "FAIL", name);
    if (!cond) failed++;
}

int main(void) {
    puts("session setup");
    ao_session_ctx *alice = NULL, *bob = NULL;
    check("alice context", ao_session_ctx_new(&alice, 1111, 8, 0) == AO_OK);
    check("bob context", ao_session_ctx_new(&bob, 2222, 8, 0) == AO_OK);
    check("device ids kept", ao_session_device_id(alice) == 1111 &&
                             ao_session_device_id(bob) == 2222);

    ao_session_ctx *gen = NULL;
    check("device id generated when 0", ao_session_ctx_new(&gen, 0, 4, 0) == AO_OK &&
          ao_session_device_id(gen) > 0 &&
          ao_session_device_id(gen) <= AO_DEVICE_ID_MAX);
    ao_session_ctx_free(gen);
    gen = NULL;
    check("a device id past the allowed range is refused",
          ao_session_ctx_new(&gen, AO_DEVICE_ID_MAX + 1, 4, 0) == AO_E_RANGE && gen == NULL);

    puts("bundle export");
    ao_bundle bob_bundle = {0};
    check("bob exports a bundle", ao_session_bundle(bob, AO_PROFILE_V2, &bob_bundle) == AO_OK);
    check("bundle has identity and signed pre-key",
          bob_bundle.identity_key_len > 0 && bob_bundle.signed_pre_key_len > 0 &&
          bob_bundle.signature_len > 0);
    check("bundle offers pre-keys", bob_bundle.pre_key_count == 8);

    /* What the host fetches and hands back is this struct; carrying it over
     * the wire is the host's business, and its own suites cover that. */
    const ao_bundle *fetched = &bob_bundle;

    puts("session establishment");
    check("no session before", !ao_session_exists(alice, AO_PROFILE_V2, "bob@example.com", 2222));
    check("alice starts a session from the fetched bundle",
          ao_session_start(alice, "bob@example.com", 2222, fetched, 0) == AO_OK);
    check("session exists after", ao_session_exists(alice, AO_PROFILE_V2, "bob@example.com", 2222));

    puts("key wrap and unwrap");
    /* OMEMO wraps the payload key, not the payload. 32 bytes is what an
     * AES-256 payload key looks like. */
    uint8_t mk[32];
    for (size_t i = 0; i < sizeof mk; i++) mk[i] = (uint8_t)(i * 7 + 1);

    uint8_t *wrapped = NULL;
    size_t wn = 0;
    int kex = 0;
    check("alice wraps the key",
          ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk, sizeof mk,
                                 &wrapped, &wn, &kex) == AO_OK);
    check("first message is a pre-key message", kex == 1);
    check("wrapped key is not the key",
          wn != sizeof mk || memcmp(wrapped, mk, sizeof mk) != 0);

    /* Bob has never seen Alice; the pre-key message establishes the session. */
    uint8_t *got = NULL;
    size_t gn = 0;
    check("bob unwraps it",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex, wrapped, wn,
                                 &got, &gn) == AO_OK);
    check("recovered key matches", gn == sizeof mk && !memcmp(got, mk, sizeof mk));
    check("bob now has a session", ao_session_exists(bob, AO_PROFILE_V2, "alice@example.com", 1111));
    free(got);

    puts("the ratchet advances");
    /* Replaying the same bytes must not succeed again: the chain key is spent.
     * If this passes twice, forward secrecy is not working. */
    got = NULL;
    ao_status replay = ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex,
                                              wrapped, wn, &got, &gn);
    check("a replayed message is reported as a duplicate, not a broken session",
          replay == AO_E_DUPLICATE);
    free(got);
    free(wrapped);

    /* A second message is a normal SignalMessage, not a pre-key one. */
    uint8_t mk2[32];
    memset(mk2, 0x5a, sizeof mk2);
    wrapped = NULL;
    check("alice sends again",
          ao_session_encrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, mk2, sizeof mk2,
                                 &wrapped, &wn, &kex) == AO_OK);
    got = NULL;
    check("bob reads the second message",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, kex, wrapped, wn,
                                 &got, &gn) == AO_OK &&
          gn == sizeof mk2 && !memcmp(got, mk2, sizeof mk2));
    free(got);
    free(wrapped);

    puts("reply direction");
    uint8_t mk3[32];
    memset(mk3, 0xa5, sizeof mk3);
    wrapped = NULL;
    check("bob replies",
          ao_session_encrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, mk3, sizeof mk3,
                                 &wrapped, &wn, &kex) == AO_OK);
    got = NULL;
    check("alice reads the reply",
          ao_session_decrypt_key(alice, AO_PROFILE_V2, "bob@example.com", 2222, kex, wrapped, wn,
                                 &got, &gn) == AO_OK &&
          gn == sizeof mk3 && !memcmp(got, mk3, sizeof mk3));
    free(got);
    free(wrapped);

    puts("failure modes");
    got = NULL;
    check("garbage is rejected",
          ao_session_decrypt_key(bob, AO_PROFILE_V2, "alice@example.com", 1111, 0,
                                 (const uint8_t *)"not a signal message", 20,
                                 &got, &gn) != AO_OK);
    check("unknown peer has no session",
          !ao_session_exists(alice, AO_PROFILE_V2, "mallory@example.com", 9999));

    wrapped = NULL;
    check("cannot wrap for a device with no session",
          ao_session_encrypt_key(alice, AO_PROFILE_V2, "mallory@example.com", 9999, mk, sizeof mk,
                                 &wrapped, &wn, &kex) != AO_OK);

    /* A bundle whose signature does not match its identity key is either
     * corrupt or forged, and must not establish a session. */
    ao_bundle forged = {0};
    ao_session_bundle(bob, AO_PROFILE_V2, &forged);
    forged.signature[0] ^= 0xff;
    check("a bundle with a bad signature is refused",
          ao_session_start(alice, "mallory@example.com", 3333, &forged, 0) != AO_OK);
    /* No signature at all is a malformed bundle, refused before the ratchet
     * can reach for the bytes it does not have. */
    uint8_t *sig = forged.signature;
    size_t sig_len = forged.signature_len;
    forged.signature = NULL;
    forged.signature_len = 0;
    check("a bundle without a signature is PARSE",
          ao_session_start(alice, "mallory@example.com", 3333, &forged, 0) == AO_E_PARSE);
    forged.signature = sig;
    forged.signature_len = sig_len - 1;
    check("a signature of the wrong length is PARSE",
          ao_session_start(alice, "mallory@example.com", 3333, &forged, 0) == AO_E_PARSE);
    forged.signature_len = sig_len;
    check("and no session came of any of it",
          !ao_session_exists(alice, AO_PROFILE_V2, "mallory@example.com", 3333));
    ao_bundle_free(&forged);

    ao_bundle_free(&bob_bundle);
    ao_session_ctx_free(alice);
    ao_session_ctx_free(bob);

    puts("payload cipher, end to end");
    for (int vi = 0; vi < 2; vi++) {
        ao_profile p = vi ? AO_PROFILE_V2 : AO_PROFILE_LEGACY;
        const char *tag = vi ? "v2" : "legacy";
        const char *body = "the quick brown fox jumps over the lazy dog";
        size_t blen = strlen(body);

        uint8_t *k = NULL, *piv = NULL, *ct = NULL;
        size_t kn = 0, ivn = 0, ctn = 0;
        char name[96];

        snprintf(name, sizeof name, "%s: encrypt", tag);
        check(name, ao_payload_encrypt(p, (const uint8_t *)body, blen,
                                       &k, &kn, &piv, &ivn, &ct, &ctn) == AO_OK);

        /* Legacy carries key||tag and a wire IV; :2 carries neither separately. */
        snprintf(name, sizeof name, "%s: key material size", tag);
        check(name, kn == ao_payload_key_len(p));
        snprintf(name, sizeof name, "%s: iv only on the wire for legacy", tag);
        check(name, ivn == ao_payload_iv_len(p) && (vi ? piv == NULL : piv != NULL));

        snprintf(name, sizeof name, "%s: ciphertext differs from plaintext", tag);
        check(name, ctn != blen || memcmp(ct, body, blen) != 0);

        uint8_t *back = NULL;
        size_t bn = 0;
        snprintf(name, sizeof name, "%s: decrypt", tag);
        check(name, ao_payload_decrypt(p, k, kn, piv, ivn, ct, ctn, &back, &bn) == AO_OK);
        snprintf(name, sizeof name, "%s: round trip", tag);
        check(name, bn == blen && !memcmp(back, body, blen));
        free(back);

        /* Flipping one ciphertext byte must fail the tag, not yield garbage. */
        ct[ctn / 2] ^= 0x01;
        back = NULL;
        snprintf(name, sizeof name, "%s: tampering is rejected", tag);
        check(name, ao_payload_decrypt(p, k, kn, piv, ivn, ct, ctn, &back, &bn) != AO_OK);
        free(back);
        ct[ctn / 2] ^= 0x01;

        /* And so must a wrong key. */
        k[0] ^= 0xff;
        back = NULL;
        snprintf(name, sizeof name, "%s: wrong key is rejected", tag);
        check(name, ao_payload_decrypt(p, k, kn, piv, ivn, ct, ctn, &back, &bn) != AO_OK);
        free(back);

        free(k); free(piv); free(ct);
    }

    puts("full path: payload + key wrap");
    {
        /* What actually happens on the wire: encrypt the body once, wrap its
         * key for the recipient device, ship both. */
        ao_session_ctx *a2 = NULL, *b2 = NULL;
        ao_session_ctx_new(&a2, 4444, 4, 0);
        ao_session_ctx_new(&b2, 5555, 4, 0);
        ao_bundle bb = {0};
        ao_session_bundle(b2, AO_PROFILE_V2, &bb);
        check("session for the full path",
              ao_session_start(a2, "b@x", 5555, &bb, 0) == AO_OK);

        const char *body = "meet at the rendezvous";
        uint8_t *k = NULL, *piv = NULL, *ct = NULL;
        size_t kn = 0, ivn = 0, ctn = 0;
        ao_payload_encrypt(AO_PROFILE_V2, (const uint8_t *)body, strlen(body),
                           &k, &kn, &piv, &ivn, &ct, &ctn);

        uint8_t *wk = NULL; size_t wkn = 0; int kx = 0;
        check("wrap the payload key",
              ao_session_encrypt_key(a2, AO_PROFILE_V2, "b@x", 5555, k, kn, &wk, &wkn, &kx) == AO_OK);

        uint8_t *uk = NULL; size_t ukn = 0;
        check("unwrap it",
              ao_session_decrypt_key(b2, AO_PROFILE_V2, "a@x", 4444, kx, wk, wkn, &uk, &ukn) == AO_OK);
        check("unwrapped key matches", ukn == kn && !memcmp(uk, k, kn));

        uint8_t *body_back = NULL; size_t bbn = 0;
        check("recipient reads the body",
              ao_payload_decrypt(AO_PROFILE_V2, uk, ukn, piv, ivn, ct, ctn,
                                 &body_back, &bbn) == AO_OK &&
              bbn == strlen(body) && !memcmp(body_back, body, bbn));

        free(k); free(piv); free(ct); free(wk); free(uk); free(body_back);
        ao_bundle_free(&bb);
        ao_session_ctx_free(a2);
        ao_session_ctx_free(b2);
    }

    /* A rotation keeps the key it replaced, for the peer that fetched the
     * bundle just before it, and drops anything older: a bundle one rotation
     * old still opens a session, one two rotations old does not. */
    puts("a signed pre-key outlives one rotation, not two");
    {
        ao_session_ctx *b3 = NULL, *early = NULL, *late = NULL;
        ao_session_ctx_new(&b3, 6666, 4, 0);
        ao_session_ctx_new(&early, 7777, 4, 0);
        ao_session_ctx_new(&late, 8888, 4, 0);
        ao_bundle old_bundle = {0}, prev_bundle = {0};
        ao_session_bundle(b3, AO_PROFILE_V2, &old_bundle);
        check("the first rotation", ao_session_rotate_signed_pre_key(b3, 100) == AO_OK);
        ao_session_bundle(b3, AO_PROFILE_V2, &prev_bundle);
        ao_session_pending_clear(b3);
        check("the second rotation", ao_session_rotate_signed_pre_key(b3, 200) == AO_OK);
        check("the bundles name the keys they were fetched under",
              old_bundle.signed_pre_key_id == 1 && prev_bundle.signed_pre_key_id == 2);
        int dropped = 0, kept = 1;
        for (size_t i = 0; i < ao_session_pending_count(b3); i++) {
            const ao_record *r = ao_session_pending_at(b3, i);
            if (!strcmp(r->key, "spk/1") && r->deleted) dropped = 1;
            if (!strcmp(r->key, "spk/2") && r->deleted) kept = 0;
        }
        check("the key two rotations old is journaled gone, the one before kept",
              dropped && kept);

        uint8_t key[32] = {1, 2, 3};
        uint8_t *w = NULL, *back = NULL; size_t wn2 = 0, bn = 0; int kx = 0;
        check("a bundle fetched before the last rotation starts a session",
              ao_session_start(late, "b3@x", 6666, &prev_bundle, 1) == AO_OK &&
              ao_session_encrypt_key(late, AO_PROFILE_V2, "b3@x", 6666, key, sizeof key, &w, &wn2, &kx) == AO_OK);
        check("and its key exchange opens",
              ao_session_decrypt_key(b3, AO_PROFILE_V2, "late@x", 8888, kx, w, wn2,
                                     &back, &bn) == AO_OK &&
              bn == sizeof key && !memcmp(back, key, bn));
        free(w); free(back); w = NULL; back = NULL;
        check("a bundle fetched two rotations ago still starts one on the sender's side",
              ao_session_start(early, "b3@x", 6666, &old_bundle, 0) == AO_OK &&
              ao_session_encrypt_key(early, AO_PROFILE_V2, "b3@x", 6666, key, sizeof key, &w, &wn2, &kx) == AO_OK);
        check("but its key exchange no longer opens",
              ao_session_decrypt_key(b3, AO_PROFILE_V2, "early@x", 7777, kx, w, wn2,
                                     &back, &bn) == AO_E_CRYPTO && back == NULL);
        free(w);

        /* A key the ratchet cannot decode is a bundle that builds nothing. */
        ao_bundle bad = prev_bundle;
        bad.identity_key_len = 5;
        check("a bundle whose identity key is not a key is refused",
              ao_session_start(early, "other@x", 6666, &bad, 0) == AO_E_CRYPTO &&
              !ao_session_exists(early, AO_PROFILE_V2, "other@x", 6666));
        bad = prev_bundle;
        bad.signed_pre_key_len = 5;
        check("so is one whose signed pre-key is not",
              ao_session_start(early, "other@x", 6666, &bad, 0) == AO_E_CRYPTO);

        ao_bundle_free(&old_bundle);
        ao_bundle_free(&prev_bundle);
        ao_session_ctx_free(b3);
        ao_session_ctx_free(early);
        ao_session_ctx_free(late);
    }

    /* OMEMO 2 is libomemo-c's protocol version 4 and 0.3 its version 3 (the
     * file header of session.c). Until 2026-09-30 both profiles built version
     * 3, so a ":2" key was a legacy SignalMessage no OMEMO 2 client reads. */
    puts("the two profiles are two ratchets");
    {
        ao_session_ctx *a4 = NULL, *b4 = NULL;
        ao_session_ctx_new(&a4, 4141, 4, 0);
        ao_session_ctx_new(&b4, 4242, 4, 0);
        ao_bundle bl = {0}, bv = {0};
        ao_session_bundle(b4, AO_PROFILE_LEGACY, &bl);
        ao_session_bundle(b4, AO_PROFILE_V2, &bv);
        check("one device, a session under each profile",
              ao_session_start(a4, "b@x", 4242, &bl, 0) == AO_OK &&
              ao_session_start(a4, "b@x", 4242, &bv, 1) == AO_OK &&
              ao_session_exists(a4, AO_PROFILE_LEGACY, "b@x", 4242) &&
              ao_session_exists(a4, AO_PROFILE_V2, "b@x", 4242));
        uint8_t key[48] = {9, 8, 7};
        uint8_t *wl = NULL, *wv = NULL, *back = NULL;
        size_t wln = 0, wvn = 0, bn = 0;
        int kl = 0, kv = 0;
        ao_session_encrypt_key(a4, AO_PROFILE_LEGACY, "b@x", 4242, key, sizeof key, &wl, &wln, &kl);
        ao_session_encrypt_key(a4, AO_PROFILE_V2, "b@x", 4242, key, sizeof key, &wv, &wvn, &kv);
        check("legacy frames it as a version 3 PreKeySignalMessage",
              kl == 1 && wln > 0 && wl[0] == 0x33);
        check(":2 as an OMEMOKeyExchange, a protobuf with no version byte",
              kv == 1 && wvn > 0 && wv[0] != 0x33 && wv[0] == 0x08);
        check("a :2 key does not open as legacy",
              ao_session_decrypt_key(b4, AO_PROFILE_LEGACY, "a@x", 4141, 1, wv, wvn, &back, &bn) != AO_OK);
        free(back); back = NULL;
        check("nor a legacy one as :2",
              ao_session_decrypt_key(b4, AO_PROFILE_V2, "a@x", 4141, 1, wl, wln, &back, &bn) != AO_OK);
        free(back); back = NULL;
        check("each opens under its own",
              ao_session_decrypt_key(b4, AO_PROFILE_V2, "a@x", 4141, 1, wv, wvn, &back, &bn) == AO_OK &&
              bn == sizeof key && !memcmp(back, key, bn));
        free(back); back = NULL;
        check("the legacy one too, into a session of its own",
              ao_session_decrypt_key(b4, AO_PROFILE_LEGACY, "a@x", 4141, 1, wl, wln, &back, &bn) == AO_OK &&
              bn == sizeof key && ao_session_exists(b4, AO_PROFILE_LEGACY, "a@x", 4141) &&
              ao_session_exists(b4, AO_PROFILE_V2, "a@x", 4141));
        free(back); back = NULL;
        uint8_t ik_v[AO_IDENTITY_KEY_LEN], ik_l[AO_IDENTITY_KEY_LEN];
        ao_bundle al = {0};
        ao_session_bundle(a4, AO_PROFILE_LEGACY, &al);
        check("both key exchanges name the sender's one identity key, in the stored form",
              ao_session_key_exchange_identity(b4, AO_PROFILE_V2, wv, wvn, ik_v) == AO_OK &&
              ao_session_key_exchange_identity(b4, AO_PROFILE_LEGACY, wl, wln, ik_l) == AO_OK &&
              !memcmp(ik_v, al.identity_key, AO_IDENTITY_KEY_LEN) &&
              !memcmp(ik_l, al.identity_key, AO_IDENTITY_KEY_LEN));
        ao_bundle_free(&al);
        free(wl); free(wv);
        ao_bundle_free(&bl); ao_bundle_free(&bv);
        ao_session_ctx_free(a4); ao_session_ctx_free(b4);
    }

    puts("a payload needs a plaintext");
    {
        uint8_t *k = NULL, *piv = NULL, *ct = NULL;
        size_t kn = 0, ivn = 0, ctn = 0;
        check("a NULL plaintext is refused",
              ao_payload_encrypt(AO_PROFILE_V2, NULL, 0, &k, &kn, &piv, &ivn, &ct, &ctn) == AO_E_ARG
              && k == NULL && ct == NULL);
    }

    /* XEP-0384 allows 1..2^31-1 and the old stack chose from all of it; the
     * registration id helper's 1..16380 collides among the hundreds of
     * devices a list collects. 24 draws all at or under 16380 is a chance of
     * about 2^-417. */
    puts("a generated device id is drawn from the whole 31-bit range");
    {
        int in_range = 1, past_14_bits = 0;
        for (int i = 0; i < 24; i++) {
            ao_session_ctx *g = NULL;
            if (ao_session_ctx_new(&g, 0, 1, 0) != AO_OK) { in_range = 0; break; }
            uint32_t id = ao_session_device_id(g);
            if (id == 0 || id > AO_DEVICE_ID_MAX) in_range = 0;
            if (id > 16380) past_14_bits = 1;
            ao_session_ctx_free(g);
        }
        check("every id is in 1..2^31-1", in_range);
        check("and not confined to the registration id's 1..16380", past_14_bits);
    }

    /* Trust on first use: the ratchet pins the first identity key it builds a
     * session on, and a bundle under the same address with another key --
     * a reinstall, or an impostor publishing in its name -- is refused, not
     * silently re-pinned. */
    puts("a changed identity key is refused by the ratchet");
    {
        ao_session_ctx *a5 = NULL, *b5 = NULL, *b5x = NULL;
        ao_session_ctx_new(&a5, 5151, 2, 0);
        ao_session_ctx_new(&b5, 5252, 2, 0);
        ao_session_ctx_new(&b5x, 5252, 2, 0);   /* the same id, another identity */
        ao_bundle first = {0}, second = {0};
        ao_session_bundle(b5, AO_PROFILE_LEGACY, &first);
        ao_session_bundle(b5x, AO_PROFILE_LEGACY, &second);
        check("the first bundle builds a session",
              ao_session_start(a5, "b@x", 5252, &first, 0) == AO_OK);
        check("one with another identity key at that address is UNTRUSTED",
              ao_session_start(a5, "b@x", 5252, &second, 0) == AO_E_UNTRUSTED);
        uint32_t id = 0;
        check("the session just started has its key exchange pending, naming a pre-key",
              ao_session_pending_pre_key(a5, AO_PROFILE_LEGACY, "b@x", 5252, &id) == 1 && id > 0);
        check("an address with no session at all reads as a fresh record",
              ao_session_pending_pre_key(a5, AO_PROFILE_LEGACY, "nobody@x", 1, &id) == -1);
        ao_bundle_free(&first);
        ao_bundle_free(&second);
        ao_session_ctx_free(a5); ao_session_ctx_free(b5); ao_session_ctx_free(b5x);
    }

    puts("a ratchet message too short to be one");
    {
        ao_session_ctx *a6 = NULL;
        ao_session_ctx_new(&a6, 6161, 1, 0);
        static const uint8_t stub[5] = { 0x33, 1, 2, 3, 4 };
        uint8_t *out = NULL;
        size_t n = 0;
        check("legacy: shorter than its MAC is refused as an argument the ratchet cannot take",
              ao_session_decrypt_key(a6, AO_PROFILE_LEGACY, "b@x", 1, 0, stub, sizeof stub,
                                     &out, &n) == AO_E_ARG && out == NULL);
        ao_session_ctx_free(a6);
    }

    puts("a :2 identity key already in the Montgomery form");
    {
        uint8_t in[AO_IDENTITY_KEY_LEN], out[AO_IDENTITY_KEY_LEN];
        for (size_t i = 0; i < sizeof in; i++) in[i] = (uint8_t)(i + 1);
        in[0] = 0x05;
        check("33 bytes with the type byte are taken as given",
              ao_session_normalize_identity(NULL, AO_PROFILE_V2, in, sizeof in, out) == AO_OK &&
              !memcmp(in, out, sizeof in));
    }

    printf("%s\n", failed ? "FAILED" : "all passed");
    return failed ? 1 : 0;
}
