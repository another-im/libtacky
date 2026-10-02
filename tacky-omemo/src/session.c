/* Sessions over libomemo-c.
 *
 * libomemo-c is libsignal-protocol-c with OMEMO 2 added: the same double
 * ratchet and the same PreKeySignalMessage/SignalMessage framing every legacy
 * OMEMO client speaks, which is what makes messages readable by Conversations
 * and Gajim, and the reason this wraps a library instead of implementing a
 * ratchet.
 *
 * The ratchet is *not* profile-independent. OMEMO 2 is libomemo-c's protocol
 * version 4, and 0.3 its version 3; they differ in the HKDF info strings
 * ("OMEMO X3DH", "OMEMO Root Chain", "OMEMO Message Key Material" against
 * the Whisper ones), in the framing (OMEMOKeyExchange / OMEMOAuthenticated-
 * Message protobufs, a 16-byte truncated MAC), in the signed pre-key's
 * signature (over the 32-byte Montgomery encoding, not the 33-byte one) and
 * in the identity key on the wire (Ed25519). A version-4 message cannot be
 * read by a version-3 session and the other way round. (Until 2026-09-30 this
 * file said the opposite and built version 3 for both, so a ":2" message was
 * a legacy ratchet message under the :2 namespace, which no OMEMO 2 client
 * could read.) So every session call takes the profile, a device speaking
 * both has one session per profile (internal.h, "sessions per profile"), and
 * the version follows from the profile: the builder and the cipher are set to
 * 4 for :2, and a :2 message is parsed with the _omemo deserialisers.
 */

#include <stdlib.h>
#include <string.h>

#include <openssl/rand.h>

#include "curve.h"
#include "key_helper.h"
#include "protocol.h"
#include "session_builder.h"
#include "session_cipher.h"
#include "session_pre_key.h"
#include "session_record.h"
#include "session_state.h"
#include "signal_protocol.h"

#include "tacky_omemo.h"
#include "crypto.h"
#include "internal.h"
#include "record.h"
#include "store.h"

struct ao_session_ctx {
    signal_context *global;
    signal_protocol_store_context *store_ctx;
    ao_store *store;
    session_signed_pre_key *signed_pre_key;
    ratchet_identity_key_pair *identity;
};

static void ao_log(int level, const char *message, size_t len, void *user_data) {
    (void)level; (void)message; (void)len; (void)user_data;
    /* Deliberately silent: libomemo-c logs key material at debug level. */
}

static ao_status from_signal(int rc) {
    switch (rc) {
    case SG_SUCCESS:                 return AO_OK;
    case SG_ERR_NOMEM:               return AO_E_NOMEM;
    case SG_ERR_INVAL:               return AO_E_ARG;
    case SG_ERR_NO_SESSION:          return AO_E_NO_SESSION;
    /* A message whose chain key is already spent. This is the one failure
     * that does *not* mean the session is broken: a MAM replay of a message
     * decrypted live, or a redelivery, looks exactly like this. Reporting it as
     * AO_E_CRYPTO would make the host heal a healthy session -- and the peer
     * heal back -- once per redelivered message. */
    case SG_ERR_DUPLICATE_MESSAGE:   return AO_E_DUPLICATE;
    case SG_ERR_UNTRUSTED_IDENTITY:  return AO_E_UNTRUSTED;
    case SG_ERR_INVALID_PROTO_BUF:   return AO_E_PARSE;
    case SG_ERR_INVALID_KEY:
    case SG_ERR_INVALID_KEY_ID:
    case SG_ERR_INVALID_MAC:
    case SG_ERR_INVALID_MESSAGE:     return AO_E_CRYPTO;
    default:                         return AO_E_CRYPTO;
    }
}

/* libomemo-c's protocol version for a profile. */
static uint32_t version_of(ao_profile p) { return p == AO_PROFILE_V2 ? 4 : 3; }

static int profile_ok(ao_profile p) { return p == AO_PROFILE_LEGACY || p == AO_PROFILE_V2; }

const char *ao_profile_tag(ao_profile p) { return p == AO_PROFILE_V2 ? "v2" : "legacy"; }

char *ao_session_address_name(ao_profile p, const char *name) {
    if (!name) return NULL;
    const char *tag = ao_profile_tag(p);
    size_t t = strlen(tag), n = strlen(name);
    char *s = malloc(t + 1 + n + 1);
    if (!s) return NULL;
    memcpy(s, tag, t);
    s[t] = '/';
    memcpy(s + t + 1, name, n + 1);
    return s;
}

/* The ratchet address of the session with (jid, device) under `p`. `*owned`
 * is the name buffer, which the caller frees once the address is done with. */
static int addr_of(signal_protocol_address *a, char **owned, ao_profile p,
                   const char *jid, uint32_t device) {
    *owned = ao_session_address_name(p, jid);
    if (!*owned) return -1;
    a->name = *owned;
    a->name_len = strlen(*owned);
    a->device_id = (int32_t)device;
    return 0;
}

/* A bundle's keys as the ratchet wants them. Under :2 the identity key is
 * Ed25519 (32 bytes) and the pre-keys are the bare 32-byte Montgomery point;
 * curve_decode_point would read a 32-byte pre-key as an Edwards point and
 * convert it, which is a different key. Legacy keys carry the type byte. A
 * 33-byte 0x05 key is Montgomery under either, as some :2 clients publish. */
static int decode_identity(ao_session_ctx *c, ao_profile p, const uint8_t *k, size_t n,
                           ec_public_key **out) {
    (void)p;   /* 32 bytes is Ed25519, 33 with the type byte Montgomery: either profile */
    return curve_decode_point(out, k, n, c->global);
}

static int decode_prekey(ao_session_ctx *c, ao_profile p, const uint8_t *k, size_t n,
                         ec_public_key **out) {
    if (p == AO_PROFILE_V2) return curve_decode_point_mont(out, k, n, c->global);
    return curve_decode_point(out, k, n, c->global);
}

/* A signal_buffer's bytes into a malloc'd field of an ao_bundle. */
static int take_buffer(signal_buffer *b, uint8_t **out, size_t *len) {
    *len = signal_buffer_len(b);
    *out = malloc(*len ? *len : 1);
    if (!*out) { signal_buffer_free(b); return -1; }
    memcpy(*out, signal_buffer_data(b), *len);
    signal_buffer_free(b);
    return 0;
}

/* Everything a context needs before it has an identity: the libomemo-c
 * global context with our crypto provider, and an empty store wired into it.
 * Shared by the generate path and the restore path. */
static ao_status ctx_alloc(ao_session_ctx **out) {
    ao_session_ctx *c = calloc(1, sizeof *c);
    if (!c) return AO_E_NOMEM;

    ao_status status = AO_E_CRYPTO;
    signal_crypto_provider provider = ao_crypto_provider();

    if (signal_context_create(&c->global, NULL) < 0) goto fail;
    if (signal_context_set_crypto_provider(c->global, &provider) < 0) goto fail;
    signal_context_set_log_function(c->global, ao_log);

    c->store = ao_store_new();
    if (!c->store) { status = AO_E_NOMEM; goto fail; }

    if (signal_protocol_store_context_create(&c->store_ctx, c->global) < 0) goto fail;
    if (ao_store_install(c->store, c->store_ctx) < 0) goto fail;

    *out = c;
    return AO_OK;

fail:
    ao_session_ctx_free(c);
    return status;
}

ao_status ao_session_ctx_new(ao_session_ctx **out, uint32_t device_id,
                             unsigned pre_key_count, int64_t now) {
    if (!out) return AO_E_ARG;
    ao_session_ctx *c = NULL;
    ao_status status = ctx_alloc(&c);
    if (status != AO_OK) return status;
    status = AO_E_CRYPTO;

    if (signal_protocol_key_helper_generate_identity_key_pair(&c->identity, c->global) < 0)
        goto fail;

    if (device_id == 0) {
        /* Any id in 1..AO_DEVICE_ID_MAX, as XEP-0384 allows and the old stack
         * chose: libomemo-c's registration id helper would give 1..16380, and
         * among a few hundred devices on a list (reinstalls pile up) that
         * range collides. The id is also what the ratchet reports as the
         * registration id; nothing on either profile's wire limits it to 14
         * bits. Whether it is taken on the published lists is the host's to
         * check (it has them); a store that exists keeps its id. */
        do {
            uint8_t r[4];
            if (RAND_bytes(r, sizeof r) != 1) goto fail;
            device_id = ((uint32_t)r[0] << 24 | (uint32_t)r[1] << 16 |
                         (uint32_t)r[2] << 8 | r[3]) & AO_DEVICE_ID_MAX;
        } while (device_id == 0);
    }
    if (device_id == 0 || device_id > AO_DEVICE_ID_MAX) { status = AO_E_RANGE; goto fail; }
    ao_store_set_device_id(c->store, device_id);
    /* A fresh store is keyed by profile from its first session on. */
    ao_store_set_flags(c->store, ao_store_flags(c->store) | AO_FLAG_SESSIONS_BY_PROFILE);

    /* The identity pair has to go into the store too: libomemo-c asks the store
     * for it during every session operation, not the context. */
    signal_buffer *pub = NULL, *prv = NULL;
    if (ec_public_key_serialize(&pub, ratchet_identity_key_pair_get_public(c->identity)) < 0)
        goto fail;
    if (ec_private_key_serialize(&prv, ratchet_identity_key_pair_get_private(c->identity)) < 0) {
        signal_buffer_free(pub);
        goto fail;
    }
    int ok = ao_store_set_identity(c->store,
                                   signal_buffer_data(pub), signal_buffer_len(pub),
                                   signal_buffer_data(prv), signal_buffer_len(prv));
    signal_buffer_free(pub);
    signal_buffer_free(prv);
    if (ok != 0) { status = AO_E_NOMEM; goto fail; }

    /* Signed pre-key id 1: this library rotates by replacing, and the id only
     * has to be stable between publication and use. */
    if (signal_protocol_key_helper_generate_signed_pre_key(
            &c->signed_pre_key, c->identity, 1, 0, c->global) < 0) goto fail;
    signal_buffer *spk_rec = NULL;
    if (session_signed_pre_key_serialize(&spk_rec, c->signed_pre_key) < 0) goto fail;
    ok = ao_store_put_signed_pre_key(c->store, 1,
                                     signal_buffer_data(spk_rec), signal_buffer_len(spk_rec));
    signal_buffer_free(spk_rec);
    if (ok != 0) { status = AO_E_NOMEM; goto fail; }
    ao_store_set_active_spk_id(c->store, 1);
    /* Stamped now so the account layer can schedule the next rotation from a
     * real time rather than from "some point before the first restore". */
    ao_store_set_spk_rotated_at(c->store, now);

    if (pre_key_count == 0) pre_key_count = 100;
    signal_protocol_key_helper_pre_key_list_node *head = NULL;
    if (signal_protocol_key_helper_generate_pre_keys(&head, 1, pre_key_count, c->global) < 0)
        goto fail;
    for (signal_protocol_key_helper_pre_key_list_node *n = head; n;
         n = signal_protocol_key_helper_key_list_next(n)) {
        session_pre_key *pk = signal_protocol_key_helper_key_list_element(n);
        signal_buffer *rec = NULL;
        if (session_pre_key_serialize(&rec, pk) < 0) continue;
        ao_store_put_pre_key(c->store, session_pre_key_get_id(pk),
                             signal_buffer_data(rec), signal_buffer_len(rec));
        signal_buffer_free(rec);
    }
    signal_protocol_key_helper_key_list_free(head);
    /* Refills continue from here. Reusing an id a peer still holds a bundle for
     * would hand two sessions the same one-time key. */
    ao_store_set_next_pre_key_id(c->store, pre_key_count + 1);

    *out = c;
    return AO_OK;

fail:
    ao_session_ctx_free(c);
    return status;
}

void ao_session_ctx_free(ao_session_ctx *c) {
    if (!c) return;
    if (c->signed_pre_key) SIGNAL_UNREF(c->signed_pre_key);
    if (c->identity) SIGNAL_UNREF(c->identity);
    if (c->store_ctx) signal_protocol_store_context_destroy(c->store_ctx);
    ao_store_free(c->store);
    if (c->global) signal_context_destroy(c->global);
    free(c);
}

uint32_t ao_session_device_id(const ao_session_ctx *c) {
    return c ? ao_store_device_id(c->store) : 0;
}

/* A context opened for restore has no identity until ao_session_restore_finish()
 * has run with an identity record. Every operation that needs the ratchet
 * checks this rather than dereferencing NULL: a host that opens an account,
 * finds nothing to restore, and asks for its bundle anyway gets AO_E_NO_SESSION,
 * which is the documented "no OMEMO state yet" answer. */
static int ready(const ao_session_ctx *c) {
    return c && c->identity && c->signed_pre_key;
}

/* The signed pre-key's XEdDSA signature over its 32-byte encoding, which is
 * what a :2 bundle carries. libomemo-c's key helper makes one beside the
 * legacy signature for every key it generates; a record from before that has
 * none, and gets it here (and in the store) before it is published. */
static const uint8_t *spk_signature_v2(ao_session_ctx *c, size_t *len) {
    if (session_signed_pre_key_get_signature_omemo_len(c->signed_pre_key) == 0) {
        if (signal_protocol_key_helper_upgrade_signed_pre_key(&c->signed_pre_key, c->identity,
                                                              c->global) < 0) {
            return NULL;
        }
        signal_buffer *rec = NULL;
        if (session_signed_pre_key_serialize(&rec, c->signed_pre_key) == 0) {
            ao_store_put_signed_pre_key(c->store, session_signed_pre_key_get_id(c->signed_pre_key),
                                        signal_buffer_data(rec), signal_buffer_len(rec));
            signal_buffer_free(rec);
        }
    }
    *len = session_signed_pre_key_get_signature_omemo_len(c->signed_pre_key);
    return *len ? session_signed_pre_key_get_signature_omemo(c->signed_pre_key) : NULL;
}

ao_status ao_session_bundle(ao_session_ctx *c, ao_profile p, ao_bundle *out) {
    if (!c || !out) return AO_E_ARG;
    if (!profile_ok(p)) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;
    memset(out, 0, sizeof *out);
    out->profile = p;

    /* Legacy spells every key in the 33-byte form with its type byte and signs
     * that form; :2 publishes the identity key as its Ed25519 point (sign bit
     * 0, the XEdDSA convention the signature is made under) and the pre-keys
     * as bare 32-byte Montgomery points, and signs those 32 bytes. */
    int v2 = p == AO_PROFILE_V2;
    ec_public_key *ik = ratchet_identity_key_pair_get_public(c->identity);
    signal_buffer *b = NULL;
    if (v2) {
        b = ec_public_key_get_ed(ik);
        if (!b) return AO_E_NOMEM;
    } else if (ec_public_key_serialize(&b, ik) < 0) {
        return AO_E_CRYPTO;
    }
    if (take_buffer(b, &out->identity_key, &out->identity_key_len) != 0) return AO_E_NOMEM;

    ec_key_pair *spk_pair = session_signed_pre_key_get_key_pair(c->signed_pre_key);
    if ((v2 ? ec_public_key_serialize_omemo(&b, ec_key_pair_get_public(spk_pair))
            : ec_public_key_serialize(&b, ec_key_pair_get_public(spk_pair))) < 0) goto fail;
    if (take_buffer(b, &out->signed_pre_key, &out->signed_pre_key_len) != 0) goto fail_nomem;

    out->signed_pre_key_id = session_signed_pre_key_get_id(c->signed_pre_key);
    const uint8_t *sig;
    if (v2) {
        sig = spk_signature_v2(c, &out->signature_len);
        if (!sig) goto fail;
        /* The upgrade may have replaced the key object; the pair above was
         * read from the old one, whose key is the same. */
    } else {
        out->signature_len = session_signed_pre_key_get_signature_len(c->signed_pre_key);
        sig = session_signed_pre_key_get_signature(c->signed_pre_key);
    }
    out->signature = malloc(out->signature_len);
    if (!out->signature) goto fail_nomem;
    memcpy(out->signature, sig, out->signature_len);

    size_t n = ao_store_pre_key_count(c->store);
    out->pre_keys = calloc(n ? n : 1, sizeof *out->pre_keys);
    if (!out->pre_keys) goto fail_nomem;
    for (size_t i = 0; i < n; i++) {
        uint32_t id = 0;
        const uint8_t *rec = NULL;
        size_t len = 0;
        if (!ao_store_pre_key_at(c->store, i, &id, &rec, &len)) break;
        session_pre_key *pk = NULL;
        if (session_pre_key_deserialize(&pk, rec, len, c->global) < 0) continue;
        ec_public_key *pub = ec_key_pair_get_public(session_pre_key_get_key_pair(pk));
        if ((v2 ? ec_public_key_serialize_omemo(&b, pub) : ec_public_key_serialize(&b, pub)) == 0) {
            ao_prekey *slot = &out->pre_keys[out->pre_key_count];
            slot->id = id;
            if (take_buffer(b, &slot->key, &slot->key_len) == 0) out->pre_key_count++;
        }
        SIGNAL_UNREF(pk);
    }
    return AO_OK;

fail_nomem:
    ao_bundle_free(out);
    return AO_E_NOMEM;
fail:
    ao_bundle_free(out);
    return AO_E_CRYPTO;
}

ao_status ao_session_start(ao_session_ctx *c, const char *peer_jid,
                           uint32_t peer_device_id, const ao_bundle *bundle,
                           size_t pre_key_index) {
    if (!c || !peer_jid || !bundle) return AO_E_ARG;
    if (!profile_ok(bundle->profile)) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;
    if (pre_key_index >= bundle->pre_key_count) return AO_E_ARG;
    /* The ratchet reads the signature's bytes without asking whether there are
     * any, and verifies exactly 64: a bundle without one is malformed here,
     * not further down. */
    if (!bundle->signature || bundle->signature_len != AO_SIGNATURE_LEN) return AO_E_PARSE;

    ao_profile p = bundle->profile;
    ec_public_key *ik = NULL, *spk = NULL, *pk = NULL;
    session_pre_key_bundle *pkb = NULL;
    session_builder *builder = NULL;
    char *name = NULL;
    ao_status status = AO_E_CRYPTO;

    if (decode_identity(c, p, bundle->identity_key, bundle->identity_key_len, &ik) < 0) goto done;
    if (decode_prekey(c, p, bundle->signed_pre_key, bundle->signed_pre_key_len, &spk) < 0)
        goto done;
    if (decode_prekey(c, p, bundle->pre_keys[pre_key_index].key,
                      bundle->pre_keys[pre_key_index].key_len, &pk) < 0) goto done;

    if (session_pre_key_bundle_create(&pkb, peer_device_id, (int32_t)peer_device_id,
                                      bundle->pre_keys[pre_key_index].id, pk,
                                      bundle->signed_pre_key_id, spk,
                                      bundle->signature, bundle->signature_len,
                                      ik) < 0) goto done;

    signal_protocol_address addr;
    if (addr_of(&addr, &name, p, peer_jid, peer_device_id) != 0) { status = AO_E_NOMEM; goto done; }
    if (session_builder_create(&builder, c->store_ctx, &addr, c->global) < 0) goto done;
    /* The version decides the key agreement's info strings, the framing of
     * every message from here on, and which encoding of the signed pre-key
     * the signature is checked over. */
    session_builder_set_version(builder, version_of(p));

    /* This is where the signed pre-key signature is checked against the claimed
     * identity key. A bundle that fails here is either corrupt or forged. An
     * existing session under this profile is archived and replaced; the one
     * under the other profile is not touched. */
    int rc = session_builder_process_pre_key_bundle(builder, pkb);
    status = from_signal(rc);

done:
    free(name);
    if (builder) session_builder_free(builder);
    if (pkb) SIGNAL_UNREF(pkb);
    if (ik) SIGNAL_UNREF(ik);
    if (spk) SIGNAL_UNREF(spk);
    if (pk) SIGNAL_UNREF(pk);
    return status;
}

int ao_session_exists(ao_session_ctx *c, ao_profile p, const char *peer_jid,
                      uint32_t peer_device_id) {
    if (!c || !peer_jid || !profile_ok(p)) return 0;
    signal_protocol_address addr;
    char *name = NULL;
    if (addr_of(&addr, &name, p, peer_jid, peer_device_id) != 0) return 0;
    int yes = signal_protocol_session_contains_session(c->store_ctx, &addr) == 1;
    free(name);
    return yes;
}

int ao_session_drop(ao_session_ctx *c, ao_profile p, const char *jid, uint32_t device) {
    if (!c || !jid || !profile_ok(p)) return 0;
    char *name = ao_session_address_name(p, jid);
    if (!name) return 0;
    int had = ao_store_remove_session(c->store, name, strlen(name), (int32_t)device) > 0;
    free(name);
    return had;
}

int ao_session_pending_pre_key(ao_session_ctx *c, ao_profile p, const char *jid, uint32_t device,
                               uint32_t *pre_key_id) {
    if (!c || !jid || !profile_ok(p) || !ready(c)) return -1;
    signal_protocol_address addr;
    char *name = NULL;
    if (addr_of(&addr, &name, p, jid, device) != 0) return -1;
    session_record *record = NULL;
    int rc = signal_protocol_session_load_session(c->store_ctx, &record, &addr, version_of(p));
    free(name);
    if (rc < 0 || !record) return -1;
    int pending = 0;
    if (!session_record_is_fresh(record)) {
        session_state *state = session_record_get_state(record);
        if (state && session_state_has_unacknowledged_pre_key_message(state) &&
            session_state_unacknowledged_pre_key_message_has_pre_key_id(state)) {
            if (pre_key_id)
                *pre_key_id = session_state_unacknowledged_pre_key_message_get_pre_key_id(state);
            pending = 1;
        }
    } else {
        pending = -1;
    }
    SIGNAL_UNREF(record);
    return pending;
}

ao_status ao_session_encrypt_key(ao_session_ctx *c, ao_profile p, const char *peer_jid,
                                 uint32_t peer_device_id,
                                 const uint8_t *key, size_t key_len,
                                 uint8_t **out, size_t *out_len,
                                 int *is_key_exchange) {
    if (!c || !peer_jid || !key || !out || !out_len) return AO_E_ARG;
    if (!profile_ok(p)) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;

    signal_protocol_address addr;
    char *name = NULL;
    if (addr_of(&addr, &name, p, peer_jid, peer_device_id) != 0) return AO_E_NOMEM;

    session_cipher *cipher = NULL;
    ciphertext_message *msg = NULL;
    ao_status status;

    if (session_cipher_create(&cipher, c->store_ctx, &addr, c->global) < 0) {
        free(name);
        return AO_E_CRYPTO;
    }
    session_cipher_set_version(cipher, version_of(p));

    int rc = session_cipher_encrypt(cipher, key, key_len, &msg);
    if (rc < 0) { status = from_signal(rc); goto done; }

    /* A pre-key message is what establishes the session on the far side; the
     * recipient has to be told which kind it is, since the two are decrypted by
     * different calls. */
    if (is_key_exchange) {
        *is_key_exchange =
            ciphertext_message_get_type(msg) == CIPHERTEXT_PREKEY_TYPE;
    }

    signal_buffer *ser = ciphertext_message_get_serialized(msg);
    *out_len = signal_buffer_len(ser);
    *out = malloc(*out_len);
    if (!*out) { status = AO_E_NOMEM; goto done; }
    memcpy(*out, signal_buffer_data(ser), *out_len);
    status = AO_OK;

done:
    if (msg) SIGNAL_UNREF(msg);
    if (cipher) session_cipher_free(cipher);
    free(name);
    return status;
}

ao_status ao_session_decrypt_key(ao_session_ctx *c, ao_profile p,
                                 const char *peer_jid, uint32_t peer_device_id,
                                 int is_key_exchange,
                                 const uint8_t *msg, size_t msg_len,
                                 uint8_t **out, size_t *out_len) {
    if (!c || !peer_jid || !msg || !out || !out_len) return AO_E_ARG;
    if (!profile_ok(p)) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;

    signal_protocol_address addr;
    char *name = NULL;
    if (addr_of(&addr, &name, p, peer_jid, peer_device_id) != 0) return AO_E_NOMEM;

    session_cipher *cipher = NULL;
    signal_buffer *plain = NULL;
    ao_status status;

    if (session_cipher_create(&cipher, c->store_ctx, &addr, c->global) < 0) {
        free(name);
        return AO_E_CRYPTO;
    }
    /* A key exchange builds a session of the cipher's version, so this is
     * what makes one arriving under :2 a :2 session. */
    session_cipher_set_version(cipher, version_of(p));

    int rc;
    if (is_key_exchange) {
        pre_key_signal_message *m = NULL;
        /* An OMEMOKeyExchange carries no registration id; the sender's device
         * id is what the legacy framing put there. */
        rc = p == AO_PROFILE_V2
             ? pre_key_signal_message_deserialize_omemo(&m, msg, msg_len, peer_device_id, c->global)
             : pre_key_signal_message_deserialize(&m, msg, msg_len, c->global);
        if (rc < 0) { status = from_signal(rc); goto done; }
        rc = session_cipher_decrypt_pre_key_signal_message(cipher, m, NULL, &plain);
        SIGNAL_UNREF(m);
    } else {
        signal_message *m = NULL;
        rc = p == AO_PROFILE_V2
             ? signal_message_deserialize_omemo(&m, msg, msg_len, c->global)
             : signal_message_deserialize(&m, msg, msg_len, c->global);
        if (rc < 0) { status = from_signal(rc); goto done; }
        rc = session_cipher_decrypt_signal_message(cipher, m, NULL, &plain);
        SIGNAL_UNREF(m);
    }
    if (rc < 0) { status = from_signal(rc); goto done; }

    *out_len = signal_buffer_len(plain);
    *out = malloc(*out_len ? *out_len : 1);
    if (!*out) { status = AO_E_NOMEM; goto done; }
    memcpy(*out, signal_buffer_data(plain), *out_len);
    status = AO_OK;

done:
    if (plain) signal_buffer_free(plain);
    if (cipher) session_cipher_free(cipher);
    free(name);
    return status;
}

/* ---- peer metadata --------------------------------------------------------- */

struct ao_store *ao_session_store(ao_session_ctx *c) { return c ? c->store : NULL; }

void ao_peer_meta_get(const ao_session_ctx *c, const char *jid, uint32_t device,
                      ao_trust_rec *out) {
    memset(out, 0, sizeof *out);
    if (!c || !jid) return;
    const uint8_t *rec = NULL;
    size_t len = 0;
    if (ao_store_get_trust(c->store, jid, strlen(jid), (int32_t)device, &rec, &len) != 0)
        return;
    /* A record we cannot read leaves the device undecided rather than trusted:
     * the safe direction when the alternative is honouring a corrupt row. */
    if (ao_trust_decode(rec, len, out) != AO_OK) memset(out, 0, sizeof *out);
}

ao_status ao_peer_meta_set(ao_session_ctx *c, const char *jid, uint32_t device,
                           const ao_trust_rec *in) {
    if (!c || !jid || !in) return AO_E_ARG;
    uint8_t *buf = NULL;
    size_t len = 0;
    ao_status st = ao_trust_encode(in, &buf, &len);
    if (st != AO_OK) return st;
    int rc = ao_store_put_trust(c->store, jid, strlen(jid), (int32_t)device, buf, len);
    free(buf);
    return rc == 0 ? AO_OK : AO_E_NOMEM;
}

int ao_peer_mark_profile(ao_session_ctx *c, const char *jid, uint32_t device, ao_profile p,
                         int proof) {
    if (!c || !jid || !profile_ok(p)) return 0;
    ao_trust_rec r;
    ao_peer_meta_get(c, jid, device, &r);
    unsigned proven = r.proven | (proof ? AO_PROFILE_BIT(p) : 0);
    if (r.profile == p && r.proven == proven) return 0;   /* nothing to journal */
    r.profile = p;
    r.proven = proven;
    return ao_peer_meta_set(c, jid, device, &r) == AO_OK;
}

ao_status ao_session_verify_bundle(ao_session_ctx *c, const ao_bundle *bundle) {
    if (!c || !bundle) return AO_E_ARG;
    if (!profile_ok(bundle->profile)) return AO_E_ARG;
    if (!bundle->identity_key || !bundle->signed_pre_key) return AO_E_PARSE;
    if (!bundle->signature || bundle->signature_len != AO_SIGNATURE_LEN) return AO_E_PARSE;

    ao_profile p = bundle->profile;
    ec_public_key *ik = NULL, *spk = NULL;
    signal_buffer *serialized = NULL;
    ao_status status = AO_E_PARSE;
    if (decode_identity(c, p, bundle->identity_key, bundle->identity_key_len, &ik) < 0) goto done;
    if (decode_prekey(c, p, bundle->signed_pre_key, bundle->signed_pre_key_len, &spk) < 0)
        goto done;
    /* session_builder_process_pre_key_bundle() signs over the form its version
     * says: the 33-byte serialisation for legacy (version 3), the bare 32-byte
     * Montgomery point for :2 (version 4, ec_public_key_serialize_omemo). */
    if ((p == AO_PROFILE_V2 ? ec_public_key_serialize_omemo(&serialized, spk)
                            : ec_public_key_serialize(&serialized, spk)) < 0) goto done;
    status = curve_verify_signature(ik, signal_buffer_data(serialized),
                                    signal_buffer_len(serialized),
                                    bundle->signature, bundle->signature_len) == 1
             ? AO_OK : AO_E_CRYPTO;

done:
    if (serialized) signal_buffer_free(serialized);
    if (ik) SIGNAL_UNREF(ik);
    if (spk) SIGNAL_UNREF(spk);
    return status;
}

ao_status ao_session_forget_peer(ao_session_ctx *c, const char *peer_jid,
                                 uint32_t peer_device_id) {
    if (!c || !peer_jid) return AO_E_ARG;
    size_t n = strlen(peer_jid);
    /* The key is the device's, so every session built on it goes with it. */
    int had = ao_session_drop(c, AO_PROFILE_LEGACY, peer_jid, peer_device_id);
    had |= ao_session_drop(c, AO_PROFILE_V2, peer_jid, peer_device_id);
    had |= ao_store_remove_peer_identity(c->store, peer_jid, n, (int32_t)peer_device_id);

    /* The pin is gone, so a decision made about it is about nothing: a trust
     * row left "trusted" here would greet the next key seen for the device as
     * a first sighting of a verified one. Compromised is left alone -- it names
     * the replacement key, and only accept_identity() clears it. */
    ao_trust_rec r;
    ao_peer_meta_get(c, peer_jid, peer_device_id, &r);
    if (r.trust == AO_TRUST_TRUSTED || r.trust == AO_TRUST_UNTRUSTED) {
        r.trust = AO_TRUST_UNDECIDED;
        ao_peer_meta_set(c, peer_jid, peer_device_id, &r);
    }
    return had > 0 ? AO_OK : AO_E_NO_SESSION;
}

/* ---- key management --------------------------------------------------------
 *
 * Both of these are mechanism: the account layer decides when, from the stamp
 * and the count they maintain.
 */

ao_status ao_session_rotate_signed_pre_key(ao_session_ctx *c, int64_t now) {
    if (!c) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;

    uint32_t previous = ao_store_active_spk_id(c->store);
    /* Ids only have to be unique among the keys still on offer, and id 0 is
     * reserved, so wrap past it rather than to it. */
    uint32_t next = previous + 1;
    if (next == 0) next = 1;

    session_signed_pre_key *spk = NULL;
    /* libomemo-c stamps the record in milliseconds. */
    if (signal_protocol_key_helper_generate_signed_pre_key(
            &spk, c->identity, next, (uint64_t)(now > 0 ? now : 0) * 1000, c->global) < 0) {
        return AO_E_CRYPTO;
    }

    signal_buffer *rec = NULL;
    if (session_signed_pre_key_serialize(&rec, spk) < 0) {
        SIGNAL_UNREF(spk);
        return AO_E_CRYPTO;
    }
    int ok = ao_store_put_signed_pre_key(c->store, next,
                                         signal_buffer_data(rec), signal_buffer_len(rec));
    signal_buffer_free(rec);
    if (ok != 0) { SIGNAL_UNREF(spk); return AO_E_NOMEM; }

    if (c->signed_pre_key) SIGNAL_UNREF(c->signed_pre_key);
    c->signed_pre_key = spk;
    ao_store_set_active_spk_id(c->store, next);
    ao_store_set_spk_rotated_at(c->store, now);

    /* Keep the one we just replaced: a peer that fetched the old bundle before
     * the rotation still has to be able to start a session. Anything older than
     * that is nobody's current bundle, so it is dropped rather than accumulating
     * a key per rotation forever.
     *
     * Collected first because removing mutates the vector being walked. */
    uint32_t stale[16];
    size_t stale_count = 0;
    for (size_t i = 0; i < ao_store_signed_pre_key_count(c->store); i++) {
        uint32_t id = 0;
        if (!ao_store_signed_pre_key_at(c->store, i, &id)) break;
        if (id == next || id == previous) continue;
        if (stale_count < sizeof stale / sizeof *stale) stale[stale_count++] = id;
    }
    for (size_t i = 0; i < stale_count; i++) {
        ao_store_remove_signed_pre_key(c->store, stale[i]);
    }
    return AO_OK;
}

int64_t ao_session_signed_pre_key_rotated_at(const ao_session_ctx *c) {
    return c ? ao_store_spk_rotated_at(c->store) : 0;
}

size_t ao_session_pre_key_count(const ao_session_ctx *c) {
    return c ? ao_store_pre_key_count(c->store) : 0;
}

ao_status ao_session_refill_pre_keys(ao_session_ctx *c, unsigned target, unsigned *added) {
    if (added) *added = 0;
    if (!c) return AO_E_ARG;
    if (!ready(c)) return AO_E_NO_SESSION;

    size_t have = ao_store_pre_key_count(c->store);
    if (have >= target) return AO_OK;
    unsigned want = (unsigned)(target - have);

    /* Continue from the watermark rather than from the highest live id: the
     * gaps are keys peers have already consumed, and handing an id out twice
     * would let one one-time key start two sessions. */
    uint32_t start = ao_store_next_pre_key_id(c->store);
    if (start == 0) start = 1;

    signal_protocol_key_helper_pre_key_list_node *head = NULL;
    if (signal_protocol_key_helper_generate_pre_keys(&head, start, want, c->global) < 0)
        return AO_E_CRYPTO;

    unsigned n = 0;
    for (signal_protocol_key_helper_pre_key_list_node *it = head; it;
         it = signal_protocol_key_helper_key_list_next(it)) {
        session_pre_key *pk = signal_protocol_key_helper_key_list_element(it);
        signal_buffer *rec = NULL;
        if (session_pre_key_serialize(&rec, pk) < 0) continue;
        if (ao_store_put_pre_key(c->store, session_pre_key_get_id(pk),
                                 signal_buffer_data(rec), signal_buffer_len(rec)) == 0) {
            n++;
        }
        signal_buffer_free(rec);
    }
    signal_protocol_key_helper_key_list_free(head);

    ao_store_set_next_pre_key_id(c->store, start + want);
    if (added) *added = n;
    return n == want ? AO_OK : AO_E_NOMEM;
}

/* ---- persistence ---------------------------------------------------------- */

size_t ao_session_pending_count(const ao_session_ctx *c) {
    return c ? ao_store_pending_count(c->store) : 0;
}

const ao_record *ao_session_pending_at(const ao_session_ctx *c, size_t i) {
    return c ? ao_store_pending_at(c->store, i) : NULL;
}

void ao_session_pending_clear(ao_session_ctx *c) {
    if (c) ao_store_pending_clear(c->store);
}

ao_status ao_session_ctx_open(ao_session_ctx **out) {
    if (!out) return AO_E_ARG;
    ao_session_ctx *c = NULL;
    ao_status status = ctx_alloc(&c);
    if (status != AO_OK) return status;
    /* Records fed to a restoring context are already on disk. Journaling them
     * would write every one back on the first commit. */
    ao_store_set_quiet(c->store, 1);
    *out = c;
    return AO_OK;
}

ao_status ao_session_restore(ao_session_ctx *c, const uint8_t *record, size_t len) {
    if (!c || !record) return AO_E_ARG;
    ao_rec_view v;
    ao_status st = ao_rec_decode(record, len, &v);
    if (st != AO_OK) return st;

    int rc;
    switch (v.kind) {
    case AO_REC_IDENTITY:
        if (v.device_id == 0 || v.device_id > AO_DEVICE_ID_MAX) return AO_E_RANGE;
        rc = ao_store_set_identity(c->store, v.pub, v.pub_len, v.prv, v.prv_len);
        if (rc != 0) return AO_E_NOMEM;
        ao_store_set_device_id(c->store, v.device_id);
        ao_store_set_active_spk_id(c->store, v.spk_id);
        /* The rest of the identity scalars matter as much as the key pair.
         * Losing next_pre_key_id in particular restarts the refill at 1 and
         * reissues ids peers may still hold a bundle for, which hands one
         * one-time pre-key to two sessions. */
        ao_store_set_next_pre_key_id(c->store, v.next_pre_key_id);
        ao_store_set_flags(c->store, v.flags);
        ao_store_set_spk_rotated_at(c->store, v.spk_rotated_at);
        return AO_OK;
    case AO_REC_PRE_KEY:
        rc = ao_store_put_pre_key(c->store, v.id, v.data, v.data_len);
        break;
    case AO_REC_SIGNED_PRE_KEY:
        rc = ao_store_put_signed_pre_key(c->store, v.id, v.data, v.data_len);
        break;
    case AO_REC_SESSION:
        rc = ao_store_put_session(c->store, v.name, v.name_len, v.device, v.data, v.data_len);
        break;
    case AO_REC_PEER_IDENTITY:
        rc = ao_store_put_peer_identity(c->store, v.name, v.name_len, v.device,
                                        v.data, v.data_len);
        break;
    case AO_REC_TRUST: {
        /* The session journals these too -- it records the peer's profile in
         * them -- so it has to be able to read back everything it wrote.
         * Validated here rather than on use: a row that will not decode later
         * reads back as "undecided", which is silently wrong. */
        ao_trust_rec t;
        ao_status tst = ao_trust_decode(v.data, v.data_len, &t);
        if (tst != AO_OK) return tst;
        rc = ao_store_put_trust(c->store, v.name, v.name_len, v.device, v.data, v.data_len);
        break;
    }
    default:
        return AO_E_PARSE;
    }
    return rc == 0 ? AO_OK : AO_E_NOMEM;
}

/* A store written when a device had one session: every session row was a
 * libomemo-c version-3 ratchet whatever namespace it spoke (the file header
 * says why), so each is moved under the legacy tag -- where the peer can go
 * on using it, since what it reads is exactly that ratchet -- and not under
 * the profile its trust row last recorded: a :2-recorded session is a version
 * 3 one, which no :2 message can be read with. The flag makes this happen
 * once; the journal carries the moved rows and the old keys' tombstones, for
 * the host's next commit. */
static ao_status migrate_sessions(ao_session_ctx *c) {
    uint32_t flags = ao_store_flags(c->store);
    if (flags & AO_FLAG_SESSIONS_BY_PROFILE) return AO_OK;
    if (ao_store_retag_sessions(c->store, ao_profile_tag(AO_PROFILE_LEGACY)) < 0) return AO_E_NOMEM;
    ao_store_set_flags(c->store, flags | AO_FLAG_SESSIONS_BY_PROFILE);
    return AO_OK;
}

ao_status ao_session_restore_finish(ao_session_ctx *c) {
    if (!c) return AO_E_ARG;

    const uint8_t *pub = NULL, *prv = NULL;
    size_t pub_len = 0, prv_len = 0;
    if (ao_store_get_identity(c->store, &pub, &pub_len, &prv, &prv_len) != 0)
        return AO_E_NO_SESSION;
    if (ao_store_device_id(c->store) == 0) return AO_E_NO_SESSION;

    /* The store holds the identity as bytes for libomemo-c's callbacks; the
     * context also needs it as a key pair object, for the bundle. Rebuild it. */
    ec_public_key *ik_pub = NULL;
    ec_private_key *ik_prv = NULL;
    ao_status status = AO_E_CRYPTO;
    if (curve_decode_point(&ik_pub, pub, pub_len, c->global) < 0) goto done;
    if (curve_decode_private_point(&ik_prv, prv, prv_len, c->global) < 0) goto done;
    if (c->identity) SIGNAL_UNREF(c->identity);
    c->identity = NULL;
    if (ratchet_identity_key_pair_create(&c->identity, ik_pub, ik_prv) < 0) goto done;

    /* Likewise the signed pre-key the bundle advertises. A store with an
     * identity but no usable signed pre-key cannot publish, so that is corrupt,
     * not merely empty. */
    const uint8_t *spk_rec = NULL;
    size_t spk_len = 0;
    if (ao_store_get_signed_pre_key(c->store, ao_store_active_spk_id(c->store),
                                    &spk_rec, &spk_len) != 0) {
        status = AO_E_PARSE;
        goto done;
    }
    if (c->signed_pre_key) SIGNAL_UNREF(c->signed_pre_key);
    c->signed_pre_key = NULL;
    if (session_signed_pre_key_deserialize(&c->signed_pre_key, spk_rec, spk_len,
                                           c->global) < 0) {
        status = AO_E_PARSE;
        goto done;
    }

    /* From here on the context is live and every mutation must be journaled. */
    ao_store_set_quiet(c->store, 0);
    status = migrate_sessions(c);

done:
    if (ik_pub) SIGNAL_UNREF(ik_pub);
    if (ik_prv) SIGNAL_UNREF(ik_prv);
    return status;
}

/* ---- fingerprints --------------------------------------------------------- */

ao_status ao_fingerprint(const uint8_t *identity_key, size_t len, char *out, size_t cap) {
    if (!identity_key || !out) return AO_E_ARG;
    if (cap < AO_FINGERPRINT_LEN + 1) return AO_E_ARG;

    /* 33 bytes is the wire form: a 0x05 type byte then the point. Strip it so
     * both forms of the same key fingerprint identically. */
    if (len == 33 && identity_key[0] == 0x05) { identity_key++; len--; }
    if (len != 32) return AO_E_RANGE;

    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < 32; i++) {
        out[2 * i]     = hex[identity_key[i] >> 4];
        out[2 * i + 1] = hex[identity_key[i] & 0x0f];
    }
    out[AO_FINGERPRINT_LEN] = '\0';
    return AO_OK;
}

ao_status ao_session_normalize_identity(ao_session_ctx *c, ao_profile p,
                                        const uint8_t *key, size_t len,
                                        uint8_t out[AO_IDENTITY_KEY_LEN]) {
    (void)c;   /* no context state is needed; the signature keeps the call site
                * uniform with the rest of the session API */
    if (!key || !out) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;

    if (p == AO_PROFILE_V2) {
        /* :2 publishes the Ed25519 form. A 33-byte key here is already
         * Montgomery -- some clients publish that -- so take it as given rather
         * than running it through a conversion it has no business in. */
        if (len == AO_IDENTITY_KEY_LEN && key[0] == 0x05) {
            memcpy(out, key, AO_IDENTITY_KEY_LEN);
            return AO_OK;
        }
        if (len != 32) return AO_E_RANGE;
        out[0] = 0x05;
        return ao_ed25519_to_curve25519(key, out + 1);
    }

    /* Legacy is Montgomery already, with or without the type byte. */
    if (len == AO_IDENTITY_KEY_LEN) {
        if (key[0] != 0x05) return AO_E_RANGE;
        memcpy(out, key, AO_IDENTITY_KEY_LEN);
        return AO_OK;
    }
    if (len != 32) return AO_E_RANGE;
    out[0] = 0x05;
    memcpy(out + 1, key, 32);
    return AO_OK;
}

ao_status ao_session_key_exchange_identity(ao_session_ctx *c, ao_profile p,
                                           const uint8_t *msg, size_t msg_len,
                                           uint8_t out[AO_IDENTITY_KEY_LEN]) {
    if (!c || !msg || !out) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;

    pre_key_signal_message *m = NULL;
    if ((p == AO_PROFILE_V2 ? pre_key_signal_message_deserialize_omemo(&m, msg, msg_len, 0, c->global)
                            : pre_key_signal_message_deserialize(&m, msg, msg_len, c->global)) < 0)
        return AO_E_PARSE;

    ao_status status = AO_E_CRYPTO;
    signal_buffer *b = NULL;
    ec_public_key *ik = pre_key_signal_message_get_identity_key(m);
    if (!ik) goto done;
    if (ec_public_key_serialize(&b, ik) < 0) goto done;

    /* The message may have carried it as Ed25519 (an OMEMOKeyExchange's `ik`);
     * libomemo-c has decoded it, and its serialisation is the Montgomery form
     * with the type byte either way, so this normalises the length rather
     * than the curve. */
    status = ao_session_normalize_identity(c, AO_PROFILE_LEGACY,
                                           signal_buffer_data(b), signal_buffer_len(b), out);

done:
    if (b) signal_buffer_free(b);
    SIGNAL_UNREF(m);
    return status;
}

ao_status ao_session_key_exchange_base_key(ao_session_ctx *c, ao_profile p,
                                           const uint8_t *msg, size_t msg_len,
                                           uint8_t out[AO_BASE_KEY_LEN]) {
    if (!c || !msg || !out) return AO_E_ARG;
    if (p != AO_PROFILE_LEGACY && p != AO_PROFILE_V2) return AO_E_ARG;

    pre_key_signal_message *m = NULL;
    if ((p == AO_PROFILE_V2 ? pre_key_signal_message_deserialize_omemo(&m, msg, msg_len, 0, c->global)
                            : pre_key_signal_message_deserialize(&m, msg, msg_len, c->global)) < 0)
        return AO_E_PARSE;

    ao_status status = AO_E_CRYPTO;
    signal_buffer *b = NULL;
    ec_public_key *bk = pre_key_signal_message_get_base_key(m);
    if (!bk) goto done;
    if (ec_public_key_serialize(&b, bk) < 0) goto done;
    if (signal_buffer_len(b) != AO_BASE_KEY_LEN) goto done;
    memcpy(out, signal_buffer_data(b), AO_BASE_KEY_LEN);
    status = AO_OK;

done:
    if (b) signal_buffer_free(b);
    SIGNAL_UNREF(m);
    return status;
}

ao_status ao_session_fingerprint(const ao_session_ctx *c, char *out, size_t cap) {
    if (!c) return AO_E_ARG;
    const uint8_t *pub = NULL;
    size_t pub_len = 0;
    if (ao_store_get_identity_public(c->store, &pub, &pub_len) != 0) return AO_E_NO_SESSION;
    return ao_fingerprint(pub, pub_len, out, cap);
}

/* ---- signatures with the identity key ------------------------------------------
 *
 * XEP-0384's Sig(IK, M): the same XEdDSA signature the bundle's signed
 * pre-key carries, over arbitrary bytes. What a :2 device list's labelsig is
 * made of and checked with.
 */

ao_status ao_session_sign(ao_session_ctx *c, const uint8_t *data, size_t len,
                          uint8_t out[AO_SIGNATURE_LEN]) {
    if (!c || (!data && len) || !out) return AO_E_ARG;
    if (!ready(c) || !c->identity) return AO_E_NO_SESSION;
    signal_buffer *sig = NULL;
    if (curve_calculate_signature(c->global, &sig, ratchet_identity_key_pair_get_private(c->identity),
                                  data, len) < 0 || !sig) {
        return AO_E_CRYPTO;
    }
    ao_status status = AO_E_CRYPTO;
    if (signal_buffer_len(sig) == AO_SIGNATURE_LEN) {
        memcpy(out, signal_buffer_data(sig), AO_SIGNATURE_LEN);
        status = AO_OK;
    }
    signal_buffer_free(sig);
    return status;
}

ao_status ao_session_verify(ao_session_ctx *c, const uint8_t *identity_key, size_t key_len,
                            const uint8_t *data, size_t len,
                            const uint8_t *sig, size_t sig_len) {
    if (!c || !identity_key || (!data && len) || !sig) return AO_E_ARG;
    if (sig_len != AO_SIGNATURE_LEN) return AO_E_PARSE;
    ec_public_key *pub = NULL;
    if (curve_decode_point(&pub, identity_key, key_len, c->global) < 0) return AO_E_PARSE;
    int rc = curve_verify_signature(pub, data, len, sig, sig_len);
    SIGNAL_UNREF(pub);
    return rc == 1 ? AO_OK : AO_E_CRYPTO;
}

ao_status ao_session_record_peer_identity(ao_session_ctx *c, const char *jid, uint32_t device,
                                          const uint8_t *key, size_t len) {
    if (!c || !jid || !key) return AO_E_ARG;
    if (len != AO_IDENTITY_KEY_LEN || key[0] != 0x05) return AO_E_ARG;
    /* Same bytes libomemo-c hands ik_save(): the serialised public key, type
     * byte first. That is what its is_trusted_identity compares against when
     * the session is later built from this bundle, so recording it here neither
     * changes that check nor duplicates the row. */
    if (ao_store_put_peer_identity(c->store, jid, strlen(jid), (int32_t)device, key, len) != 0)
        return AO_E_NOMEM;
    return AO_OK;
}

ao_status ao_session_peer_identity(const ao_session_ctx *c, const char *peer_jid,
                                   uint32_t peer_device_id,
                                   const uint8_t **out, size_t *out_len) {
    if (!c || !peer_jid || !out || !out_len) return AO_E_ARG;
    if (ao_store_get_peer_identity(c->store, peer_jid, strlen(peer_jid),
                                   (int32_t)peer_device_id, out, out_len) != 0)
        return AO_E_NO_SESSION;
    return AO_OK;
}
