/*
 * omemo.c - the `tackyomemo` Tcl 9 extension, the package
 * `tacky::omemo`: the OMEMO ratchet of tacky-omemo through its C ABI
 * (tacky_omemo.h), one command per function. Until 2026-10-07 the package
 * `tackyomemo`, its commands ::tacky::ratchet and its errorcode
 * {ATCL tackyomemo ...}.
 *
 * PROFILE is `legacy` (OMEMO 0.3, the default wherever ?-profile? is
 * optional), `v2` (OMEMO 2) or `pq` (PQ-OMEMO2, below).
 *
 *   tacky::omemo::ratchet store new | from_bytes BYTES               -> STORE
 *   tacky::omemo::ratchet store to_bytes | refill_prekeys |
 *                        rotate_signed_prekey | forget_previous_signed_prekey |
 *                        free  STORE
 *   tacky::omemo::ratchet store hold_spent_prekeys STORE BOOL
 *                        -> {held N changed 0|1}  (since 1.3.0-beta6)
 *   tacky::omemo::ratchet store spent_prekeys STORE  -> the held ids, oldest first
 *   tacky::omemo::ratchet store wipe_spent_prekey STORE ID -> 1|0  (both since 1.3.0)
 *   tacky::omemo::ratchet store identity | bundle  STORE ?-profile PROFILE?
 *   tacky::omemo::ratchet store sign STORE BYTES ?-profile PROFILE?   -> SIG
 *   tacky::omemo::ratchet fingerprint KEY ?-profile PROFILE?          -> 64 hex digits
 *   tacky::omemo::ratchet verify KEY BYTES SIG ?-profile PROFILE?     -> 1|0
 *   tacky::omemo::ratchet identity_convert KEY -from PROFILE -to PROFILE -> KEY
 *   tacky::omemo::ratchet session initiate STORE -identity KEY
 *                        -signed_prekey {id N key KEY signature SIG}
 *                        ?-prekey {id N key KEY}? ?-profile PROFILE? -> SESSION
 *   tacky::omemo::ratchet session restart SESSION STORE -identity KEY
 *                        -signed_prekey {id N key KEY signature SIG}
 *                        ?-prekey {id N key KEY}?                  -> ""
 *   tacky::omemo::ratchet session accept STORE BYTES ?-profile PROFILE?
 *                        -> {session SESSION key_material BYTES used_prekey N}
 *   tacky::omemo::ratchet session profile SESSION              -> PROFILE
 *   tacky::omemo::ratchet session encrypt_key SESSION STORE MATERIAL
 *                        -> {bytes BYTES prekey 0|1}
 *   tacky::omemo::ratchet session decrypt_key SESSION STORE BYTES PREKEY
 *                        -> {key_material BYTES used_prekey N}
 *   tacky::omemo::ratchet session lookahead SESSION BYTES PREKEY
 *                        -> {derive N fits 0|1 step 0|1 fresh 0|1}
 *   tacky::omemo::ratchet session prekey_lookahead BYTES ?-profile PROFILE?
 *                        -> the same, for a key exchange with no session
 *   tacky::omemo::ratchet session wants_heartbeat | restart_pending |
 *                        remote_identity | to_bytes |
 *                        free  SESSION;  from_bytes BYTES      -> SESSION
 *   tacky::omemo::ratchet session prekey_identity BYTES ?-profile PROFILE? -> KEY
 *   tacky::omemo::ratchet payload seal PLAINTEXT -> {iv IV ciphertext BYTES key_material BYTES}
 *   tacky::omemo::ratchet payload seal PLAINTEXT -profile v2 -> {ciphertext BYTES key_material BYTES}
 *   tacky::omemo::ratchet payload open MATERIAL IV CIPHERTEXT ?-profile PROFILE? -> PLAINTEXT
 *
 * PQ-OMEMO2, PROFILE `pq`, only when the crate has it (tacky_omemo_has_pq;
 * README.md "PQ-OMEMO2" for BUNDLE and KEYS):
 *
 *   tacky::omemo::ratchet store pq_identity | refill_kem_prekeys  STORE
 *   tacky::omemo::ratchet store rotate_kem_signed_prekey STORE ?-now SECONDS?
 *   tacky::omemo::ratchet store prune_kem_prekeys STORE -before SECONDS -> N
 *   tacky::omemo::ratchet store bundle STORE -profile pq            -> BUNDLE
 *   tacky::omemo::ratchet pq fingerprint KEY PQKEY                  -> 128 hex digits
 *   tacky::omemo::ratchet pq kem_binding -kem_signed_prekey {id N key BYTES}
 *                        ?-kem_prekeys {{id N key BYTES} ...}?    -> 64 bytes
 *   tacky::omemo::ratchet pq bundle_verify BUNDLE                   -> 1|0
 *   tacky::omemo::ratchet pq kex_auth_sign STORE -sender JID -sid N -keys KEYS
 *                        -> {pq_identity PQKEY pq_signature PQSIG identity_signature SIG}
 *   tacky::omemo::ratchet pq kex_auth_verify -sender JID -sid N -identity KEY
 *                        -pq_identity PQKEY -pq_signature PQSIG -identity_signature SIG
 *                        -keys KEYS                                 -> 1|0
 *   tacky::omemo::ratchet session initiate STORE -profile pq -bundle BUNDLE
 *                        ?-prekey ID? ?-kem_prekey ID? -registration N -> SESSION
 *   tacky::omemo::ratchet session restart SESSION STORE -bundle BUNDLE
 *                        ?-prekey ID? ?-kem_prekey ID?  (a pq session)
 *   tacky::omemo::ratchet session accept | decrypt_key ...  -> the dict, and
 *                        used_kem_prekey N for a pq session
 *   tacky::omemo::ratchet payload seal PLAINTEXT -profile pq -sender JID
 *                        -recipient JID -sid N -> {ciphertext BYTES key_material MK commit BYTES}
 *   tacky::omemo::ratchet payload open MK {} CIPHERTEXT -profile pq -commit BYTES
 *                        -sender JID -recipient JID -sid N         -> PLAINTEXT
 *
 * The contract, what each returns and when to persist what, is README.md
 * here and the header; everything OMEMO means beyond the ratchet is
 * tacky/xmpp/modules/omemo.tcl. This file converts: byte arrays to pointers
 * and lengths, dicts to the header's fixed-size arguments, handles to the
 * ABI's opaque pointers, and results back.
 *
 * Results of a length only the ABI knows are fetched twice: first with no
 * room, which reports the size and changes nothing (the header promises it,
 * even of a decrypt that would advance a session), then into a byte array
 * of that size. The ratchet's steps (accept, encrypt_key, decrypt_key) are
 * asked into STEP_ROOM bytes of stack first, which their results fit, so a
 * step runs once and the pair is only their fallback.
 *
 * Errors raise with -errorcode {TACKY tacky::omemo <code> <NAME>}, the ABI's
 * status and its TACKY_OMEMO_E_* name without the prefix (RANDOM,
 * ENCODING, CRYPTO, STATE, NULL, LENGTH, IDENTITY, GAP, PREKEY, INTERNAL, STALE;
 * OTHER for a code this file does not know), and BAD_HANDLE for a handle this interpreter does not have.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "../common.h"
#include "tacky_omemo.h"

#define PKG "tacky::omemo"
#define PKG_VERSION "0.2"

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_OMEMO_E_RANDOM:   return "RANDOM";
    case TACKY_OMEMO_E_ENCODING: return "ENCODING";
    case TACKY_OMEMO_E_CRYPTO:   return "CRYPTO";
    case TACKY_OMEMO_E_STATE:    return "STATE";
    case TACKY_OMEMO_E_NULL:     return "NULL";
    case TACKY_OMEMO_E_LENGTH:   return "LENGTH";
    case TACKY_OMEMO_E_IDENTITY: return "IDENTITY";
    case TACKY_OMEMO_E_GAP:      return "GAP";
    case TACKY_OMEMO_E_PREKEY:   return "PREKEY";
    case TACKY_OMEMO_E_INTERNAL: return "INTERNAL";
    case TACKY_OMEMO_E_STALE:    return "STALE";
    default:                       return "OTHER";
    }
}

/* The ABI has no message of its own; the header's words for each code. */
static const char *
code_text(int rc)
{
    switch (rc) {
    case TACKY_OMEMO_E_RANDOM:   return "the operating system gave no random bytes";
    case TACKY_OMEMO_E_ENCODING: return "not the message, record or key it claims to be";
    case TACKY_OMEMO_E_CRYPTO:   return "a MAC, tag or signature did not verify";
    case TACKY_OMEMO_E_STATE:    return "the ratchet has moved past this message";
    case TACKY_OMEMO_E_NULL:     return "a NULL where the ratchet wanted a pointer";
    case TACKY_OMEMO_E_LENGTH:   return "a result larger than its buffer";
    case TACKY_OMEMO_E_IDENTITY: return "a key exchange under another identity than the session's";
    case TACKY_OMEMO_E_GAP:      return "a message too far ahead of its chain";
    case TACKY_OMEMO_E_PREKEY:   return "a pre-key message naming a pre-key the store no longer has";
    case TACKY_OMEMO_E_INTERNAL: return "an internal failure of the ratchet";
    case TACKY_OMEMO_E_STALE:    return "a key exchange unanswered for 30 days: start a new session";
    default:                       return "a status the binding does not know";
    }
}

/* Raise the ABI's status, the command's name in front of the message. */
static int
fail(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc)
{
    char msg[160];
    snprintf(msg, sizeof msg, "%s: %s", Tcl_GetString(objv[0]), code_text(rc));
    return atcl_error(interp, PKG, rc, code_name(rc), msg);
}

/* A value the glue refuses before the ABI sees it: a key of the wrong size,
 * an id out of range, a dict without a field. ENCODING, as the ABI says of
 * a key of the wrong length. */
static int
bad_value(Tcl_Interp *interp, const char *what)
{
    return atcl_error(interp, PKG, TACKY_OMEMO_E_ENCODING, "ENCODING", what);
}

/* ---- handles ------------------------------------------------------------- */

static void store_close(void *p)   { tacky_omemo_store_free((tacky_omemo_store_t *) p); }
static void session_close(void *p) { tacky_omemo_session_free((tacky_omemo_session_t *) p); }

static atcl_handles *
stores(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG "_store", "ratchetstore", store_close);
}

static atcl_handles *
sessions(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG "_session", "ratchetsession", session_close);
}

/* The pointer a handle names; NULL with BAD_HANDLE raised when this
 * interpreter has no such store (or session). */
static tacky_omemo_store_t *
store_arg(Tcl_Interp *interp, Tcl_Obj *name)
{
    return (tacky_omemo_store_t *) atcl_handle_get(interp, stores(interp), name, PKG);
}

static tacky_omemo_session_t *
session_arg(Tcl_Interp *interp, Tcl_Obj *name)
{
    return (tacky_omemo_session_t *) atcl_handle_get(interp, sessions(interp), name, PKG);
}

/* ---- values in and out --------------------------------------------------- */

/* A byte array of exactly `size` bytes (a key, a signature), else ENCODING
 * naming `what`. */
static const unsigned char *
fixed_bytes(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size size, const char *what)
{
    Tcl_Size len;
    const unsigned char *p = atcl_bytes(interp, obj, &len);
    char msg[96];
    if (p == NULL) return NULL;
    if (len != size) {
        snprintf(msg, sizeof msg, "%s must be %d bytes, not %d", what, (int) size, (int) len);
        bad_value(interp, msg);
        return NULL;
    }
    return p;
}

static int
get_id(Tcl_Interp *interp, Tcl_Obj *obj, uint32_t *id)
{
    Tcl_WideInt w;
    if (Tcl_GetWideIntFromObj(interp, obj, &w) != TCL_OK) return TCL_ERROR;
    if (w < 0 || w > UINT32_MAX) return bad_value(interp, "an id must be from 0 to 2^32-1");
    *id = (uint32_t) w;
    return TCL_OK;
}

/* One field of an option's dict; ENCODING when it is missing. */
static Tcl_Obj *
field(Tcl_Interp *interp, Tcl_Obj *dict, const char *option, const char *key)
{
    Tcl_Obj *value = NULL;
    Tcl_Obj *k = Tcl_NewStringObj(key, -1);
    char msg[96];
    Tcl_IncrRefCount(k);
    if (Tcl_DictObjGet(interp, dict, k, &value) != TCL_OK) value = NULL;
    else if (value == NULL) {
        snprintf(msg, sizeof msg, "%s has no %s", option, key);
        bad_value(interp, msg);
    }
    Tcl_DecrRefCount(k);
    return value;
}

/* An empty byte array of `len` bytes for a result to be written into; the
 * buffer is returned, the value left in *objp (refcount 0: the caller hands
 * it on or bounces it). */
static unsigned char *
room(Tcl_Obj **objp, size_t len)
{
    *objp = Tcl_NewByteArrayObj(NULL, 0);
    return Tcl_SetByteArrayLength(*objp, (Tcl_Size) len);
}

/* A fetched result as the call left it: the byte array cut to the length
 * written, or an empty one when the first call already succeeded. */
static Tcl_Obj *
fetched(Tcl_Obj *obj, size_t len)
{
    if (obj == NULL) return Tcl_NewByteArrayObj(NULL, 0);
    Tcl_SetByteArrayLength(obj, (Tcl_Size) len);
    return obj;
}

/* Zero a secret the C stack held, through a volatile pointer, so the
 * stores are not dropped as dead before the function returns. */
static void
wipe(void *p, size_t n)
{
    volatile unsigned char *v = (volatile unsigned char *) p;
    while (n-- > 0) *v++ = 0;
}

/* Room on the C stack for a ratchet step's result, which is asked for into
 * it first: key material is 16 or 32 bytes (other clients' heartbeats 32),
 * a wrapped key under 200, so one call does the step and the ask-then-fetch
 * pair is the rare fallback for a larger one. Each step is then run once,
 * not twice, and does not rest on the ABI's promise that a call refused for
 * want of room changed nothing (the fallback still does). */
#define STEP_ROOM 512

/* A step's result: from `small` when the first call fitted, else the byte
 * array the second call filled. `small` is wiped either way. */
static Tcl_Obj *
stepped(uint8_t small[STEP_ROOM], Tcl_Obj *obj, size_t len)
{
    Tcl_Obj *result = obj != NULL ? fetched(obj, len) : atcl_new_bytes(small, (Tcl_Size) len);
    wipe(small, STEP_ROOM);
    return result;
}

/* Raise the ABI's status, dropping the result that was being fetched. */
static int
fail_fetch(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc, Tcl_Obj *obj)
{
    if (obj != NULL) Tcl_BounceRefCount(obj);
    return fail(interp, objv, rc);
}

static Tcl_Obj *
pair_dict(const char *k1, Tcl_Obj *v1, const char *k2, Tcl_Obj *v2)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(k1, -1), v1);
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(k2, -1), v2);
    return d;
}

/* ---- profiles ------------------------------------------------------------ */

/* The profiles' words, `pq` only when the crate was built with PQ-OMEMO2
 * (tacky_omemo_has_pq): without it the word is Tcl's own error, as an
 * unknown one is. */
static const char *const profile_names[] = {"legacy", "v2", "pq", NULL};
static const char *const profile_names_nopq[] = {"legacy", "v2", NULL};

/* The profile a word names, as the ABI numbers it; Tcl's own error for
 * another word. */
static int
get_profile(Tcl_Interp *interp, Tcl_Obj *obj, int *profile)
{
    int i;
    const char *const *names = tacky_omemo_has_pq() ? profile_names : profile_names_nopq;
    if (Tcl_GetIndexFromObj(interp, obj, names, "profile", TCL_EXACT, &i) != TCL_OK) return TCL_ERROR;
    *profile = i + 1;
    return TCL_OK;
}

/* The word of a profile number. */
static const char *
profile_word(int profile)
{
    return profile_names[profile >= 1 && profile <= 3 ? profile - 1 : 0];
}

/* A command of `fixed` words and an optional `-profile PROFILE` after them:
 * the profile into *profile (legacy without the option), else the usage
 * error. */
static int
profile_tail(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size fixed,
             const char *usage, int *profile)
{
    static const char *const options[] = {"-profile", NULL};
    int which;
    *profile = TACKY_OMEMO_PROFILE_LEGACY;
    if (objc == fixed) return TCL_OK;
    if (objc != fixed + 2) return atcl_wrong_args(interp, 1, objv, usage);
    if (Tcl_GetIndexFromObj(interp, objv[fixed], options, "option", 0, &which) != TCL_OK) return TCL_ERROR;
    return get_profile(interp, objv[fixed + 1], profile);
}

/* PQ-OMEMO2's halves of commands below, defined further down. */
static int StoreBundlePq(Tcl_Interp *interp, Tcl_Obj *const objv[], tacky_omemo_store_t *store);
static int SessionInitiatePq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], tacky_omemo_store_t *store);
static int SessionRestartPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], tacky_omemo_session_t *session, tacky_omemo_store_t *store);
static int PayloadSealPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]);
static int PayloadOpenPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]);
static int asks_pq(Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first);

/* ---- the store ----------------------------------------------------------- */

/* tacky::omemo::ratchet store new -> STORE */
static int
StoreNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store = NULL;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    rc = tacky_omemo_store_new(&store);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(stores(interp), store));
    return TCL_OK;
}

/* tacky::omemo::ratchet store from_bytes BYTES -> STORE */
static int
StoreFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store = NULL;
    const unsigned char *bytes;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((bytes = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_from_bytes(bytes, (size_t) len, &store);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(stores(interp), store));
    return TCL_OK;
}

/* tacky::omemo::ratchet store to_bytes STORE -> BYTES */
static int
StoreToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_to_bytes(store, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) rc = tacky_omemo_store_to_bytes(store, room(&out, len), len, &len);
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

/* tacky::omemo::ratchet store free STORE */
static int
StoreFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    atcl_handle_take(stores(interp), objv[1]);
    tacky_omemo_store_free(store);
    return TCL_OK;
}

/* tacky::omemo::ratchet store identity STORE ?-profile PROFILE? -> KEY */
static int
StoreIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    uint8_t key[32];
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 2, "store ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_identity_profile(profile, store, key);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    return TCL_OK;
}

/* tacky::omemo::ratchet store bundle STORE ?-profile PROFILE?
 *   -> {identity KEY signed_prekey {id N key KEY signature SIG} prekeys {{id N key KEY} ...}},
 * the identity and the signature in that profile's forms */
static int
StoreBundleCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    uint8_t identity[32], spk[32], signature[64];
    uint32_t spk_id = 0;
    tacky_omemo_prekey_t *prekeys = NULL;
    size_t n = 0, i;
    Tcl_Obj *list, *signed_prekey, *bundle;
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 2, "store ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (profile == TACKY_OMEMO_PROFILE_PQ) return StoreBundlePq(interp, objv, store);
    rc = tacky_omemo_store_identity_profile(profile, store, identity);
    if (rc == 0) rc = tacky_omemo_store_bundle_profile(profile, store, &spk_id, spk, signature, NULL, 0, &n);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        prekeys = (tacky_omemo_prekey_t *) Tcl_Alloc(n * sizeof *prekeys);
        rc = tacky_omemo_store_bundle_profile(profile, store, &spk_id, spk, signature, prekeys, n, &n);
    }
    if (rc != 0) {
        Tcl_Free((char *) prekeys);
        return fail(interp, objv, rc);
    }
    list = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        Tcl_ListObjAppendElement(NULL, list,
            pair_dict("id", Tcl_NewWideIntObj(prekeys[i].id),
                      "key", atcl_new_bytes(prekeys[i].key, 32)));
    }
    Tcl_Free((char *) prekeys);
    signed_prekey = pair_dict("id", Tcl_NewWideIntObj(spk_id), "key", atcl_new_bytes(spk, 32));
    Tcl_DictObjPut(NULL, signed_prekey, Tcl_NewStringObj("signature", -1), atcl_new_bytes(signature, 64));
    bundle = pair_dict("identity", atcl_new_bytes(identity, 32), "signed_prekey", signed_prekey);
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("prekeys", -1), list);
    Tcl_SetObjResult(interp, bundle);
    return TCL_OK;
}

/* tacky::omemo::ratchet store refill_prekeys STORE -> how many were made */
static int
StoreRefillCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    size_t made = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_refill_prekeys(store, &made);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) made));
    return TCL_OK;
}

/* tacky::omemo::ratchet store rotate_signed_prekey STORE */
static int
StoreRotateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_rotate_signed_prekey(store);
    if (rc != 0) return fail(interp, objv, rc);
    return TCL_OK;
}

/* tacky::omemo::ratchet store forget_previous_signed_prekey STORE -> 1|0 */
static int
StoreForgetCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    int forgotten = 0, rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_forget_previous_signed_prekey(store, &forgotten);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(forgotten));
    return TCL_OK;
}

/* tacky::omemo::ratchet store hold_spent_prekeys STORE BOOL
 *   -> {held N changed 0|1} */
static int
StoreHoldCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    int on = 0, changed = 0, rc;
    size_t held = 0;
    Tcl_Obj *out;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "store on");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetBooleanFromObj(interp, objv[2], &on) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_store_hold_spent_prekeys(store, on, &held, &changed);
    if (rc != 0) return fail(interp, objv, rc);
    out = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, out, Tcl_NewStringObj("held", -1));
    Tcl_ListObjAppendElement(NULL, out, Tcl_NewWideIntObj((Tcl_WideInt) held));
    Tcl_ListObjAppendElement(NULL, out, Tcl_NewStringObj("changed", -1));
    Tcl_ListObjAppendElement(NULL, out, Tcl_NewBooleanObj(changed));
    Tcl_SetObjResult(interp, out);
    return TCL_OK;
}

/* tacky::omemo::ratchet store spent_prekeys STORE -> the ids held, oldest
 * first (at most 100: the store's cap) */
static int
StoreSpentCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    uint32_t ids[128];
    size_t n = 0, i;
    int rc;
    Tcl_Obj *out;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_spent_prekeys(store, ids, sizeof ids / sizeof ids[0], &n);
    if (rc != 0) return fail(interp, objv, rc);
    out = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        Tcl_ListObjAppendElement(NULL, out, Tcl_NewWideIntObj((Tcl_WideInt) ids[i]));
    }
    Tcl_SetObjResult(interp, out);
    return TCL_OK;
}

/* tacky::omemo::ratchet store wipe_spent_prekey STORE ID -> 1 when one was
 * wiped (persist the store), else 0 */
static int
StoreWipeSpentCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    Tcl_WideInt id;
    int wiped = 0, rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "store id");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &id) != TCL_OK) return TCL_ERROR;
    if (id < 0 || id > 0xffffffffLL) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("a pre-key id is 0 to 2^32-1", -1));
        return TCL_ERROR;
    }
    rc = tacky_omemo_store_wipe_spent_prekey(store, (uint32_t) id, &wiped);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(wiped));
    return TCL_OK;
}

/* tacky::omemo::ratchet fingerprint KEY ?-profile PROFILE? -> 64 hex digits:
 * the hex of either profile's key, the profile only checked */
static int
FingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key;
    char hex[64];
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 2, "key ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    (void) profile;
    if ((key = fixed_bytes(interp, objv[1], 32, "an identity key")) == NULL) return TCL_ERROR;
    rc = tacky_omemo_fingerprint(key, hex);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_text(hex, sizeof hex));
    return TCL_OK;
}

/* tacky::omemo::ratchet store sign STORE BYTES ?-profile PROFILE? -> SIG */
static int
StoreSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    const unsigned char *message;
    Tcl_Size len;
    uint8_t signature[64];
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 3, "store bytes ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_sign_profile(profile, store, message, (size_t) len, signature);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(signature, sizeof signature));
    return TCL_OK;
}

/* tacky::omemo::ratchet verify KEY BYTES SIG ?-profile PROFILE? -> 1|0. A
 * signature that does not verify is an answer, not an error: CRYPTO is 0,
 * anything else raises. */
static int
VerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *message, *signature;
    Tcl_Size len;
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 4, "key bytes signature ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((key = fixed_bytes(interp, objv[1], 32, "an identity key")) == NULL
        || (message = atcl_bytes(interp, objv[2], &len)) == NULL
        || (signature = fixed_bytes(interp, objv[3], 64, "a signature")) == NULL) return TCL_ERROR;
    rc = tacky_omemo_verify_profile(profile, key, message, (size_t) len, signature);
    if (rc != 0 && rc != TACKY_OMEMO_E_CRYPTO) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(rc == 0));
    return TCL_OK;
}

/* tacky::omemo::ratchet identity_convert KEY -from PROFILE -to PROFILE -> KEY:
 * one identity in the other profile's encoding */
static int
IdentityConvertCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-from", "-to", NULL};
    const char *usage = "key -from profile -to profile";
    int profiles[2] = {0, 0}, which, rc;
    const unsigned char *key;
    uint8_t out[32];
    Tcl_Size i;
    (void) cd;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, usage);
    for (i = 2; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], options, "option", 0, &which) != TCL_OK) return TCL_ERROR;
        if (get_profile(interp, objv[i + 1], &profiles[which]) != TCL_OK) return TCL_ERROR;
    }
    if (profiles[0] == 0 || profiles[1] == 0) return atcl_wrong_args(interp, 1, objv, usage);
    if ((key = fixed_bytes(interp, objv[1], 32, "an identity key")) == NULL) return TCL_ERROR;
    rc = tacky_omemo_identity_convert(profiles[0], profiles[1], key, out);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

/* ---- sessions ------------------------------------------------------------ */

/* A peer's bundle as initiate and restart take it: the options from
 * objv[first] on, -identity and -signed_prekey required, -prekey optional,
 * -profile only where `profile` is not NULL. */
typedef struct {
    const unsigned char *identity, *spk, *signature, *prekey;
    uint32_t spk_id, prekey_id;
} peer_bundle;

static int
bundle_args(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first,
            const char *usage, peer_bundle *b, int *profile)
{
    static const char *const options[] = {"-identity", "-signed_prekey", "-prekey", "-profile", NULL};
    Tcl_Obj *given[4] = {NULL, NULL, NULL, NULL};
    Tcl_Obj *v;
    Tcl_Size i;
    int which;
    b->prekey = NULL;
    b->prekey_id = 0;
    if ((objc - first) % 2 != 0) return atcl_wrong_args(interp, 1, objv, usage);
    for (i = first; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], options, "option", 0, &which) != TCL_OK) return TCL_ERROR;
        if (which == 3 && profile == NULL) return atcl_wrong_args(interp, 1, objv, usage);
        given[which] = objv[i + 1];
    }
    if (given[0] == NULL || given[1] == NULL) return atcl_wrong_args(interp, 1, objv, usage);
    if (given[3] != NULL && get_profile(interp, given[3], profile) != TCL_OK) return TCL_ERROR;
    if ((b->identity = fixed_bytes(interp, given[0], 32, "-identity")) == NULL) return TCL_ERROR;
    if ((v = field(interp, given[1], "-signed_prekey", "id")) == NULL || get_id(interp, v, &b->spk_id) != TCL_OK) return TCL_ERROR;
    if ((v = field(interp, given[1], "-signed_prekey", "key")) == NULL
        || (b->spk = fixed_bytes(interp, v, 32, "-signed_prekey's key")) == NULL) return TCL_ERROR;
    if ((v = field(interp, given[1], "-signed_prekey", "signature")) == NULL
        || (b->signature = fixed_bytes(interp, v, 64, "-signed_prekey's signature")) == NULL) return TCL_ERROR;
    if (given[2] != NULL) {
        if ((v = field(interp, given[2], "-prekey", "id")) == NULL || get_id(interp, v, &b->prekey_id) != TCL_OK) return TCL_ERROR;
        if ((v = field(interp, given[2], "-prekey", "key")) == NULL
            || (b->prekey = fixed_bytes(interp, v, 32, "-prekey's key")) == NULL) return TCL_ERROR;
    }
    return TCL_OK;
}

/* tacky::omemo::ratchet session initiate STORE -identity KEY
 *     -signed_prekey {id N key KEY signature SIG} ?-prekey {id N key KEY}?
 *     ?-profile PROFILE? -> SESSION */
#define INITIATE_USAGE \
    "store -identity key -signed_prekey {id n key key signature sig} ?-prekey {id n key key}? ?-profile profile?"
static int
SessionInitiateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    tacky_omemo_session_t *session = NULL;
    peer_bundle b;
    int rc, profile = TACKY_OMEMO_PROFILE_LEGACY;
    (void) cd;
    if (objc >= 2 && asks_pq(objc, objv, 2) && tacky_omemo_has_pq()) {
        if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
        return SessionInitiatePq(interp, objc, objv, store);
    }
    if (objc < 6) return atcl_wrong_args(interp, 1, objv, INITIATE_USAGE);
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (bundle_args(interp, objc, objv, 2, INITIATE_USAGE, &b, &profile) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_session_initiate_profile(profile, store, b.identity, b.spk_id, b.spk, b.signature, b.prekey_id, b.prekey, &session);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(sessions(interp), session));
    return TCL_OK;
}

/* tacky::omemo::ratchet session restart SESSION STORE -identity KEY
 *     -signed_prekey {id N key KEY signature SIG} ?-prekey {id N key KEY}?
 * The session started over in place under its own profile, its old state
 * kept as the previous one. */
#define RESTART_USAGE \
    "session store -identity key -signed_prekey {id n key key signature sig} ?-prekey {id n key key}?"
static int
SessionRestartCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    tacky_omemo_store_t *store;
    peer_bundle b;
    int rc, profile = 0;
    (void) cd;
    if (objc >= 3 && (session = session_arg(interp, objv[1])) != NULL
        && tacky_omemo_session_profile(session, &profile) == 0 && profile == TACKY_OMEMO_PROFILE_PQ) {
        if ((store = store_arg(interp, objv[2])) == NULL) return TCL_ERROR;
        return SessionRestartPq(interp, objc, objv, session, store);
    }
    Tcl_ResetResult(interp);
    if (objc < 7) return atcl_wrong_args(interp, 1, objv, RESTART_USAGE);
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((store = store_arg(interp, objv[2])) == NULL) return TCL_ERROR;
    if (bundle_args(interp, objc, objv, 3, RESTART_USAGE, &b, NULL) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_session_restart(session, store, b.identity, b.spk_id, b.spk, b.signature, b.prekey_id, b.prekey);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

/* tacky::omemo::ratchet session accept STORE BYTES ?-profile PROFILE?
 *   -> {session SESSION key_material BYTES used_prekey N} */
static int
SessionAcceptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    tacky_omemo_session_t *session = NULL;
    const unsigned char *message;
    Tcl_Size mlen;
    Tcl_Obj *key = NULL, *result;
    uint8_t small[STEP_ROOM];
    size_t len = 0;
    uint32_t used = 0, used_kem = 0;
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 3, "store bytes ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[2], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_accept_kem(profile, store, message, (size_t) mlen, &session, small, sizeof small, &len, &used, &used_kem);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_session_accept_kem(profile, store, message, (size_t) mlen, &session, room(&key, len), len, &len, &used, &used_kem);
    }
    if (rc != 0) {
        wipe(small, sizeof small);
        return fail_fetch(interp, objv, rc, key);
    }
    result = pair_dict("session", atcl_handle_new(sessions(interp), session), "key_material", stepped(small, key, len));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("used_prekey", -1), Tcl_NewWideIntObj(used));
    if (profile == TACKY_OMEMO_PROFILE_PQ) Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("used_kem_prekey", -1), Tcl_NewWideIntObj(used_kem));
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* tacky::omemo::ratchet session encrypt_key SESSION STORE MATERIAL -> {bytes BYTES prekey 0|1} */
static int
SessionEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    tacky_omemo_session_t *session;
    const unsigned char *material;
    Tcl_Size mlen;
    Tcl_Obj *out = NULL;
    uint8_t small[STEP_ROOM];
    size_t len = 0;
    int prekey = 0, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "session store material");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((store = store_arg(interp, objv[2])) == NULL) return TCL_ERROR;
    if ((material = atcl_bytes(interp, objv[3], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_encrypt_key(session, store, material, (size_t) mlen, small, sizeof small, &len, &prekey);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_session_encrypt_key(session, store, material, (size_t) mlen, room(&out, len), len, &len, &prekey);
    }
    if (rc != 0) {
        wipe(small, sizeof small);
        return fail_fetch(interp, objv, rc, out);
    }
    Tcl_SetObjResult(interp, pair_dict("bytes", stepped(small, out, len), "prekey", Tcl_NewBooleanObj(prekey)));
    return TCL_OK;
}

/* tacky::omemo::ratchet session decrypt_key SESSION STORE BYTES PREKEY
 *   -> {key_material BYTES used_prekey N} */
static int
SessionDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    tacky_omemo_session_t *session;
    const unsigned char *message;
    Tcl_Size mlen;
    Tcl_Obj *key = NULL;
    uint8_t small[STEP_ROOM];
    size_t len = 0;
    uint32_t used = 0, used_kem = 0;
    int prekey, rc, profile = 0;
    Tcl_Obj *result;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "session store bytes prekey");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((store = store_arg(interp, objv[2])) == NULL) return TCL_ERROR;
    /* The flag first: one value passed as both BYTES and PREKEY would have its
     * byte array freed by the boolean conversion under `message`. */
    if (Tcl_GetBooleanFromObj(interp, objv[4], &prekey) != TCL_OK) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[3], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_decrypt_key_kem(session, store, message, (size_t) mlen, prekey, small, sizeof small, &len, &used, &used_kem);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_session_decrypt_key_kem(session, store, message, (size_t) mlen, prekey, room(&key, len), len, &len, &used, &used_kem);
    }
    if (rc != 0) {
        wipe(small, sizeof small);
        return fail_fetch(interp, objv, rc, key);
    }
    result = pair_dict("key_material", stepped(small, key, len), "used_prekey", Tcl_NewWideIntObj(used));
    if (tacky_omemo_session_profile(session, &profile) == 0 && profile == TACKY_OMEMO_PROFILE_PQ) {
        Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("used_kem_prekey", -1), Tcl_NewWideIntObj(used_kem));
    }
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* A tacky_omemo_lookahead_t as the dict the two lookahead commands answer. */
static Tcl_Obj *
lookahead_dict(const tacky_omemo_lookahead_t *ahead)
{
    Tcl_Obj *result = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("derive", -1), Tcl_NewWideIntObj(ahead->derive));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("fits", -1), Tcl_NewBooleanObj(ahead->fits));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("step", -1), Tcl_NewBooleanObj(ahead->step));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("fresh", -1), Tcl_NewBooleanObj(ahead->fresh));
    return result;
}

/* tacky::omemo::ratchet session lookahead SESSION BYTES PREKEY
 *   -> {derive N fits 0|1 step 0|1 fresh 0|1}: what decrypt_key would cost,
 * nothing changed. */
static int
SessionLookaheadCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    const unsigned char *message;
    Tcl_Size mlen;
    tacky_omemo_lookahead_t ahead;
    int prekey, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "session bytes prekey");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    /* The flag first, as in SessionDecryptCmd. */
    if (Tcl_GetBooleanFromObj(interp, objv[3], &prekey) != TCL_OK) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[2], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_lookahead(session, message, (size_t) mlen, prekey, &ahead);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, lookahead_dict(&ahead));
    return TCL_OK;
}

/* tacky::omemo::ratchet session prekey_lookahead BYTES ?-profile PROFILE?
 *   -> {derive N fits 0|1 step 0|1 fresh 1}: lookahead for a key exchange
 * there is no session to judge on. */
static int
SessionPrekeyLookaheadCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *message;
    Tcl_Size mlen;
    tacky_omemo_lookahead_t ahead;
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 2, "bytes ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[1], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_prekey_message_lookahead_profile(profile, message, (size_t) mlen, &ahead);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, lookahead_dict(&ahead));
    return TCL_OK;
}

/* tacky::omemo::ratchet session wants_heartbeat SESSION -> 0|1 */
static int
SessionHeartbeatCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_omemo_session_wants_heartbeat(session)));
    return TCL_OK;
}

/* tacky::omemo::ratchet session restart_pending SESSION -> 1|0 */
static int
SessionRestartPendingCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_omemo_session_restart_pending(session)));
    return TCL_OK;
}

/* tacky::omemo::ratchet session remote_identity SESSION -> KEY */
static int
SessionRemoteIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    uint8_t key[32];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_remote_identity(session, key);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    return TCL_OK;
}

/* tacky::omemo::ratchet session prekey_identity BYTES ?-profile PROFILE? -> KEY:
 * the identity a pre-key message claims, for a decrypt_key refused with
 * IDENTITY, in that profile's encoding. */
static int
SessionPrekeyIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *message;
    Tcl_Size len;
    uint8_t key[32];
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 2, "bytes ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_prekey_message_identity_profile(profile, message, (size_t) len, key);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    return TCL_OK;
}

/* tacky::omemo::ratchet session profile SESSION -> legacy|v2 */
static int
SessionProfileCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    int rc, profile = 0;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_profile(session, &profile);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(profile_word(profile), -1));
    return TCL_OK;
}

/* tacky::omemo::ratchet session to_bytes SESSION -> BYTES */
static int
SessionToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_to_bytes(session, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) rc = tacky_omemo_session_to_bytes(session, room(&out, len), len, &len);
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

/* tacky::omemo::ratchet session from_bytes BYTES -> SESSION */
static int
SessionFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session = NULL;
    const unsigned char *bytes;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((bytes = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_from_bytes(bytes, (size_t) len, &session);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(sessions(interp), session));
    return TCL_OK;
}

/* tacky::omemo::ratchet session free SESSION */
static int
SessionFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_session_t *session;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    atcl_handle_take(sessions(interp), objv[1]);
    tacky_omemo_session_free(session);
    return TCL_OK;
}

/* ---- payloads ------------------------------------------------------------ */

/* tacky::omemo::ratchet payload seal PLAINTEXT -profile v2
 *   -> {ciphertext BYTES key_material BYTES}, the material 48 bytes */
static int
PayloadSealV2(Tcl_Interp *interp, Tcl_Obj *const objv[], const unsigned char *plain, Tcl_Size plen)
{
    uint8_t material[48];
    Tcl_Obj *out = NULL, *result;
    size_t len = 0;
    int rc;
    rc = tacky_omemo_payload_seal_v2(plain, (size_t) plen, material, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) rc = tacky_omemo_payload_seal_v2(plain, (size_t) plen, material, room(&out, len), len, &len);
    if (rc != 0) {
        wipe(material, sizeof material);
        return fail_fetch(interp, objv, rc, out);
    }
    result = pair_dict("ciphertext", fetched(out, len), "key_material", atcl_new_bytes(material, sizeof material));
    wipe(material, sizeof material);
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* tacky::omemo::ratchet payload seal PLAINTEXT ?-profile PROFILE?
 *   -> {iv IV ciphertext BYTES key_material BYTES} (legacy) */
static int
PayloadSealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *plain;
    Tcl_Size plen;
    uint8_t iv[12], material[32];
    Tcl_Obj *out = NULL, *result;
    size_t len = 0;
    int rc, profile;
    (void) cd;
    if (asks_pq(objc, objv, 2) && tacky_omemo_has_pq()) return PayloadSealPq(interp, objc, objv);
    if (profile_tail(interp, objc, objv, 2, "plaintext ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((plain = atcl_bytes(interp, objv[1], &plen)) == NULL) return TCL_ERROR;
    if (profile == TACKY_OMEMO_PROFILE_V2) return PayloadSealV2(interp, objv, plain, plen);
    rc = tacky_omemo_payload_seal(plain, (size_t) plen, iv, material, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) rc = tacky_omemo_payload_seal(plain, (size_t) plen, iv, material, room(&out, len), len, &len);
    if (rc != 0) {
        wipe(material, sizeof material);
        return fail_fetch(interp, objv, rc, out);
    }
    result = pair_dict("iv", atcl_new_bytes(iv, sizeof iv), "ciphertext", fetched(out, len));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("key_material", -1), atcl_new_bytes(material, sizeof material));
    wipe(material, sizeof material);
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* tacky::omemo::ratchet payload open MATERIAL IV CIPHERTEXT ?-profile PROFILE?
 *   -> PLAINTEXT; for v2 the IV is empty, OMEMO 2 deriving its own */
static int
PayloadOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *material, *iv, *ciphertext;
    Tcl_Size mlen, ivlen, clen;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc, profile;
    (void) cd;
    if (asks_pq(objc, objv, 4) && tacky_omemo_has_pq()) return PayloadOpenPq(interp, objc, objv);
    if (profile_tail(interp, objc, objv, 4, "material iv ciphertext ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((material = atcl_bytes(interp, objv[1], &mlen)) == NULL
        || (iv = atcl_bytes(interp, objv[2], &ivlen)) == NULL
        || (ciphertext = atcl_bytes(interp, objv[3], &clen)) == NULL) return TCL_ERROR;
    if (profile == TACKY_OMEMO_PROFILE_V2) {
        if (ivlen != 0) return bad_value(interp, "an OMEMO 2 payload has no IV: pass {}");
        rc = tacky_omemo_payload_open_v2(material, (size_t) mlen, ciphertext, (size_t) clen, NULL, 0, &len);
        if (rc == TACKY_OMEMO_E_LENGTH) {
            rc = tacky_omemo_payload_open_v2(material, (size_t) mlen, ciphertext, (size_t) clen, room(&out, len), len, &len);
        }
    } else {
        rc = tacky_omemo_payload_open(material, (size_t) mlen, iv, (size_t) ivlen, ciphertext, (size_t) clen, NULL, 0, &len);
        if (rc == TACKY_OMEMO_E_LENGTH) {
            rc = tacky_omemo_payload_open(material, (size_t) mlen, iv, (size_t) ivlen, ciphertext, (size_t) clen, room(&out, len), len, &len);
        }
    }
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

/* ---- PQ-OMEMO2 (profile pq) --------------------------------------------- */

/* A list's elements; Tcl's own error when it is no list. */
static int
list_of(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size *n, Tcl_Obj ***elems)
{
    return Tcl_ListObjGetElements(interp, obj, n, elems);
}

/* A field of exactly `size` bytes of a dict into `out`. */
static int
dict_bytes(Tcl_Interp *interp, Tcl_Obj *dict, const char *what, const char *key, uint8_t *out, Tcl_Size size)
{
    Tcl_Obj *v;
    const unsigned char *p;
    char name[96];
    snprintf(name, sizeof name, "%s's %s", what, key);
    if ((v = field(interp, dict, what, key)) == NULL || (p = fixed_bytes(interp, v, size, name)) == NULL) return TCL_ERROR;
    memcpy(out, p, (size_t) size);
    return TCL_OK;
}

static int
dict_id(Tcl_Interp *interp, Tcl_Obj *dict, const char *what, uint32_t *id)
{
    Tcl_Obj *v;
    if ((v = field(interp, dict, what, "id")) == NULL) return TCL_ERROR;
    return get_id(interp, v, id);
}

static int
kem_prekey_arg(Tcl_Interp *interp, Tcl_Obj *dict, const char *what, tacky_omemo_kem_prekey_t *out)
{
    if (dict_id(interp, dict, what, &out->id) != TCL_OK) return TCL_ERROR;
    if (dict_bytes(interp, dict, what, "key", out->key, TACKY_OMEMO_KEM_KEY_LEN) != TCL_OK) return TCL_ERROR;
    return dict_bytes(interp, dict, what, "signature", out->signature, 64);
}

/* A BUNDLE dict (README): its fixed part into *b, its pre-key lists into
 * arrays the caller frees with Tcl_Free. `prekeys` NULL: that list is not
 * read (bundle_verify). */
typedef struct {
    tacky_omemo_pq_bundle_t *fixed;
    tacky_omemo_prekey_t *prekeys;
    size_t n;
    tacky_omemo_kem_prekey_t *kem;
    size_t kn;
} pq_bundle;

static void
pq_bundle_free(pq_bundle *b)
{
    Tcl_Free((char *) b->fixed);
    Tcl_Free((char *) b->prekeys);
    Tcl_Free((char *) b->kem);
    b->fixed = NULL;
    b->prekeys = NULL;
    b->kem = NULL;
}

static int
pq_bundle_arg(Tcl_Interp *interp, Tcl_Obj *dict, pq_bundle *b, int with_prekeys)
{
    Tcl_Obj *v, **elems;
    Tcl_Size n, i;
    tacky_omemo_pq_bundle_t *f;
    b->fixed = f = (tacky_omemo_pq_bundle_t *) Tcl_Alloc(sizeof *f);
    b->prekeys = NULL;
    b->kem = NULL;
    b->n = b->kn = 0;
    memset(f, 0, sizeof *f);
    if (dict_bytes(interp, dict, "the bundle", "identity", f->identity, 32) != TCL_OK) goto bad;
    if ((v = field(interp, dict, "the bundle", "signed_prekey")) == NULL
        || dict_id(interp, v, "signed_prekey", &f->signed_prekey_id) != TCL_OK
        || dict_bytes(interp, v, "signed_prekey", "key", f->signed_prekey, 32) != TCL_OK
        || dict_bytes(interp, v, "signed_prekey", "signature", f->signature, 64) != TCL_OK) goto bad;
    if ((v = field(interp, dict, "the bundle", "kem_signed_prekey")) == NULL
        || kem_prekey_arg(interp, v, "kem_signed_prekey", &f->kem_signed_prekey) != TCL_OK) goto bad;
    if (dict_bytes(interp, dict, "the bundle", "pq_identity", f->pq_identity, TACKY_OMEMO_PQ_IDENTITY_LEN) != TCL_OK
        || dict_bytes(interp, dict, "the bundle", "pq_signature", f->pq_signature, TACKY_OMEMO_PQ_SIGNATURE_LEN) != TCL_OK
        || dict_bytes(interp, dict, "the bundle", "identity_signature", f->identity_signature, 64) != TCL_OK) goto bad;
    if ((v = field(interp, dict, "the bundle", "kem_prekeys")) == NULL || list_of(interp, v, &n, &elems) != TCL_OK) goto bad;
    b->kem = (tacky_omemo_kem_prekey_t *) Tcl_Alloc((size_t) (n > 0 ? n : 1) * sizeof *b->kem);
    for (i = 0; i < n; i++) {
        if (kem_prekey_arg(interp, elems[i], "a kem_prekeys entry", &b->kem[i]) != TCL_OK) goto bad;
    }
    b->kn = (size_t) n;
    if (with_prekeys) {
        Tcl_Obj *k = Tcl_NewStringObj("prekeys", -1);
        int ok;
        Tcl_IncrRefCount(k);
        v = NULL;
        ok = Tcl_DictObjGet(interp, dict, k, &v);
        Tcl_DecrRefCount(k);
        if (ok != TCL_OK) goto bad;
        n = 0;
        if (v != NULL && list_of(interp, v, &n, &elems) != TCL_OK) goto bad;
        b->prekeys = (tacky_omemo_prekey_t *) Tcl_Alloc((size_t) (n > 0 ? n : 1) * sizeof *b->prekeys);
        for (i = 0; i < n; i++) {
            if (dict_id(interp, elems[i], "a prekeys entry", &b->prekeys[i].id) != TCL_OK
                || dict_bytes(interp, elems[i], "a prekeys entry", "key", b->prekeys[i].key, 32) != TCL_OK) goto bad;
        }
        b->n = (size_t) n;
    }
    return TCL_OK;
bad:
    pq_bundle_free(b);
    return TCL_ERROR;
}

static Tcl_Obj *
kem_prekey_dict(const tacky_omemo_kem_prekey_t *k)
{
    Tcl_Obj *d = pair_dict("id", Tcl_NewWideIntObj(k->id), "key", atcl_new_bytes(k->key, TACKY_OMEMO_KEM_KEY_LEN));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("signature", -1), atcl_new_bytes(k->signature, 64));
    return d;
}

/* tacky::omemo::ratchet store bundle STORE -profile pq -> BUNDLE */
static int
StoreBundlePq(Tcl_Interp *interp, Tcl_Obj *const objv[], tacky_omemo_store_t *store)
{
    tacky_omemo_pq_bundle_t *f = (tacky_omemo_pq_bundle_t *) Tcl_Alloc(sizeof *f);
    tacky_omemo_prekey_t *prekeys = (tacky_omemo_prekey_t *) Tcl_Alloc(128 * sizeof *prekeys);
    tacky_omemo_kem_prekey_t *kem = (tacky_omemo_kem_prekey_t *) Tcl_Alloc(64 * sizeof *kem);
    size_t n = 0, kn = 0, i;
    Tcl_Obj *list, *kems, *spk, *bundle;
    int rc = tacky_omemo_store_pq_bundle(store, f, prekeys, 128, &n, kem, 64, &kn);
    if (rc != 0) {
        Tcl_Free((char *) f);
        Tcl_Free((char *) prekeys);
        Tcl_Free((char *) kem);
        return fail(interp, objv, rc);
    }
    list = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        Tcl_ListObjAppendElement(NULL, list, pair_dict("id", Tcl_NewWideIntObj(prekeys[i].id), "key", atcl_new_bytes(prekeys[i].key, 32)));
    }
    kems = Tcl_NewListObj(0, NULL);
    for (i = 0; i < kn; i++) Tcl_ListObjAppendElement(NULL, kems, kem_prekey_dict(&kem[i]));
    spk = pair_dict("id", Tcl_NewWideIntObj(f->signed_prekey_id), "key", atcl_new_bytes(f->signed_prekey, 32));
    Tcl_DictObjPut(NULL, spk, Tcl_NewStringObj("signature", -1), atcl_new_bytes(f->signature, 64));
    bundle = pair_dict("identity", atcl_new_bytes(f->identity, 32), "signed_prekey", spk);
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("prekeys", -1), list);
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("kem_signed_prekey", -1), kem_prekey_dict(&f->kem_signed_prekey));
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("kem_prekeys", -1), kems);
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("pq_identity", -1), atcl_new_bytes(f->pq_identity, TACKY_OMEMO_PQ_IDENTITY_LEN));
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("pq_signature", -1), atcl_new_bytes(f->pq_signature, TACKY_OMEMO_PQ_SIGNATURE_LEN));
    Tcl_DictObjPut(NULL, bundle, Tcl_NewStringObj("identity_signature", -1), atcl_new_bytes(f->identity_signature, 64));
    Tcl_Free((char *) f);
    Tcl_Free((char *) prekeys);
    Tcl_Free((char *) kem);
    Tcl_SetObjResult(interp, bundle);
    return TCL_OK;
}

/* tacky::omemo::ratchet store pq_identity STORE -> PQKEY */
static int
StorePqIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    uint8_t *key;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    key = (uint8_t *) Tcl_Alloc(TACKY_OMEMO_PQ_IDENTITY_LEN);
    rc = tacky_omemo_store_pq_identity(store, key);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(key, TACKY_OMEMO_PQ_IDENTITY_LEN));
    Tcl_Free((char *) key);
    return rc != 0 ? fail(interp, objv, rc) : TCL_OK;
}

/* tacky::omemo::ratchet store refill_kem_prekeys STORE -> how many were made */
static int
StoreRefillKemCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_omemo_store_t *store;
    size_t made = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "store");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_omemo_store_refill_kem_prekeys(store, &made);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) made));
    return TCL_OK;
}

/* A number of seconds, 0 or more. */
static int
get_seconds(Tcl_Interp *interp, Tcl_Obj *obj, uint64_t *out)
{
    Tcl_WideInt w;
    if (Tcl_GetWideIntFromObj(interp, obj, &w) != TCL_OK) return TCL_ERROR;
    if (w < 0) return bad_value(interp, "a time must be 0 seconds or later");
    *out = (uint64_t) w;
    return TCL_OK;
}

/* The host's clock in seconds, for an option left out. */
static uint64_t
clock_seconds(void)
{
    return (uint64_t) time(NULL);
}

/* tacky::omemo::ratchet store rotate_kem_signed_prekey STORE ?-now SECONDS? */
static int
StoreRotateKemCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-now", NULL};
    tacky_omemo_store_t *store;
    uint64_t now = clock_seconds();
    int which, rc;
    (void) cd;
    if (objc != 2 && objc != 4) return atcl_wrong_args(interp, 1, objv, "store ?-now seconds?");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (objc == 4 && (Tcl_GetIndexFromObj(interp, objv[2], options, "option", 0, &which) != TCL_OK
                      || get_seconds(interp, objv[3], &now) != TCL_OK)) return TCL_ERROR;
    rc = tacky_omemo_store_rotate_kem_signed_prekey(store, now);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

/* tacky::omemo::ratchet store prune_kem_prekeys STORE -before SECONDS -> N */
static int
StorePruneKemCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-before", NULL};
    tacky_omemo_store_t *store;
    uint64_t before = 0;
    size_t pruned = 0;
    int which, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "store -before seconds");
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[2], options, "option", 0, &which) != TCL_OK
        || get_seconds(interp, objv[3], &before) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_store_prune_kem_prekeys(store, before, &pruned);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) pruned));
    return TCL_OK;
}

/* tacky::omemo::ratchet pq fingerprint KEY PQKEY -> 128 hex digits */
static int
PqFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *pq;
    char hex[128];
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "key pq_identity");
    if ((key = fixed_bytes(interp, objv[1], 32, "an identity key")) == NULL
        || (pq = fixed_bytes(interp, objv[2], TACKY_OMEMO_PQ_IDENTITY_LEN, "an ML-DSA-87 key")) == NULL) return TCL_ERROR;
    rc = tacky_omemo_pq_fingerprint(key, pq, hex);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_text(hex, sizeof hex));
    return TCL_OK;
}

/* A {id N key BYTES ...} for the KEM binding: any bytes. */
static int
kem_entry_arg(Tcl_Interp *interp, Tcl_Obj *dict, const char *what, tacky_omemo_kem_entry_t *e)
{
    Tcl_Obj *v;
    Tcl_Size len;
    if (dict_id(interp, dict, what, &e->id) != TCL_OK) return TCL_ERROR;
    if ((v = field(interp, dict, what, "key")) == NULL || (e->key = atcl_bytes(interp, v, &len)) == NULL) return TCL_ERROR;
    e->len = (size_t) len;
    return TCL_OK;
}

/* tacky::omemo::ratchet pq kem_binding -kem_signed_prekey {id N key BYTES}
 *     ?-kem_prekeys {{id N key BYTES} ...}? -> 64 bytes */
static int
PqKemBindingCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-kem_signed_prekey", "-kem_prekeys", NULL};
    const char *usage = "-kem_signed_prekey {id n key bytes} ?-kem_prekeys {{id n key bytes} ...}?";
    Tcl_Obj *given[2] = {NULL, NULL}, **elems = NULL;
    Tcl_Size n = 0, i;
    tacky_omemo_kem_entry_t spk, *list;
    uint8_t out[64];
    int which, rc;
    (void) cd;
    if (objc != 3 && objc != 5) return atcl_wrong_args(interp, 1, objv, usage);
    for (i = 1; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], options, "option", 0, &which) != TCL_OK) return TCL_ERROR;
        given[which] = objv[i + 1];
    }
    if (given[0] == NULL) return atcl_wrong_args(interp, 1, objv, usage);
    if (kem_entry_arg(interp, given[0], "-kem_signed_prekey", &spk) != TCL_OK) return TCL_ERROR;
    if (given[1] != NULL && list_of(interp, given[1], &n, &elems) != TCL_OK) return TCL_ERROR;
    list = (tacky_omemo_kem_entry_t *) Tcl_Alloc((size_t) (n > 0 ? n : 1) * sizeof *list);
    for (i = 0; i < n; i++) {
        if (kem_entry_arg(interp, elems[i], "a -kem_prekeys entry", &list[i]) != TCL_OK) {
            Tcl_Free((char *) list);
            return TCL_ERROR;
        }
    }
    rc = tacky_omemo_pq_kem_binding(spk.id, spk.key, spk.len, list, (size_t) n, out);
    Tcl_Free((char *) list);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

/* tacky::omemo::ratchet pq bundle_verify BUNDLE -> 1|0 */
static int
PqBundleVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    pq_bundle b;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bundle");
    if (pq_bundle_arg(interp, objv[1], &b, 0) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_pq_bundle_verify(b.fixed, b.kem, b.kn);
    pq_bundle_free(&b);
    if (rc != 0 && rc != TACKY_OMEMO_E_CRYPTO) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(rc == 0));
    return TCL_OK;
}

/* KEYS, a list of {JID RID BYTES}, as the ABI's entries (the caller frees
 * the array with Tcl_Free; the strings and bytes are the list's). */
static int
kex_entries_arg(Tcl_Interp *interp, Tcl_Obj *list, tacky_omemo_kex_entry_t **out, size_t *n)
{
    Tcl_Obj **elems, **triple;
    Tcl_Size count, i, k, len;
    tacky_omemo_kex_entry_t *e;
    if (list_of(interp, list, &count, &elems) != TCL_OK) return TCL_ERROR;
    e = (tacky_omemo_kex_entry_t *) Tcl_Alloc((size_t) (count > 0 ? count : 1) * sizeof *e);
    for (i = 0; i < count; i++) {
        if (list_of(interp, elems[i], &k, &triple) != TCL_OK) goto bad;
        if (k != 3) {
            bad_value(interp, "a -keys entry is {jid rid bytes}");
            goto bad;
        }
        e[i].jid = Tcl_GetStringFromObj(triple[0], &len);
        e[i].jid_len = (size_t) len;
        if (get_id(interp, triple[1], &e[i].rid) != TCL_OK) goto bad;
        if ((e[i].message = atcl_bytes(interp, triple[2], &len)) == NULL) goto bad;
        e[i].message_len = (size_t) len;
    }
    *out = e;
    *n = (size_t) count;
    return TCL_OK;
bad:
    Tcl_Free((char *) e);
    return TCL_ERROR;
}

/* Options by name into `given` (the index of each in `options`); every
 * one in `required` must be there. */
static int
options_arg(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first, const char *const options[],
            Tcl_Obj *given[], const char *required, const char *usage)
{
    Tcl_Size i;
    int which;
    if ((objc - first) % 2 != 0) return atcl_wrong_args(interp, 1, objv, usage);
    for (i = first; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], options, "option", 0, &which) != TCL_OK) return TCL_ERROR;
        given[which] = objv[i + 1];
    }
    for (i = 0; required[i] != '\0'; i++) {
        if (given[required[i] - '0'] == NULL) return atcl_wrong_args(interp, 1, objv, usage);
    }
    return TCL_OK;
}

/* tacky::omemo::ratchet pq kex_auth_sign STORE -sender JID -sid N -keys KEYS
 *   -> {pq_identity PQKEY pq_signature PQSIG identity_signature SIG} */
static int
PqKexAuthSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-sender", "-sid", "-keys", NULL};
    const char *usage = "store -sender jid -sid n -keys {{jid rid bytes} ...}";
    Tcl_Obj *given[3] = {NULL, NULL, NULL}, *result;
    tacky_omemo_store_t *store;
    tacky_omemo_kex_entry_t *entries = NULL;
    size_t n = 0;
    uint32_t sid;
    Tcl_Size slen;
    const char *sender;
    uint8_t *pq_identity, *pq_signature, identity_signature[64];
    int rc;
    (void) cd;
    if (objc < 2) return atcl_wrong_args(interp, 1, objv, usage);
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if (options_arg(interp, objc, objv, 2, options, given, "012", usage) != TCL_OK) return TCL_ERROR;
    if (get_id(interp, given[1], &sid) != TCL_OK) return TCL_ERROR;
    sender = Tcl_GetStringFromObj(given[0], &slen);
    if (kex_entries_arg(interp, given[2], &entries, &n) != TCL_OK) return TCL_ERROR;
    pq_identity = (uint8_t *) Tcl_Alloc(TACKY_OMEMO_PQ_IDENTITY_LEN);
    pq_signature = (uint8_t *) Tcl_Alloc(TACKY_OMEMO_PQ_SIGNATURE_LEN);
    rc = tacky_omemo_pq_kex_auth_sign(store, sender, (size_t) slen, sid, entries, n,
                                        pq_identity,
                                        pq_signature, identity_signature);
    Tcl_Free((char *) entries);
    if (rc == 0) {
        result = pair_dict("pq_identity", atcl_new_bytes(pq_identity, TACKY_OMEMO_PQ_IDENTITY_LEN),
                           "pq_signature", atcl_new_bytes(pq_signature, TACKY_OMEMO_PQ_SIGNATURE_LEN));
        Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("identity_signature", -1), atcl_new_bytes(identity_signature, 64));
        Tcl_SetObjResult(interp, result);
    }
    Tcl_Free((char *) pq_identity);
    Tcl_Free((char *) pq_signature);
    return rc != 0 ? fail(interp, objv, rc) : TCL_OK;
}

/* tacky::omemo::ratchet pq kex_auth_verify -sender JID -sid N -identity KEY
 *     -pq_identity PQKEY -pq_signature PQSIG -identity_signature SIG -keys KEYS -> 1|0 */
static int
PqKexAuthVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const options[] = {"-sender", "-sid", "-identity", "-pq_identity", "-pq_signature", "-identity_signature", "-keys", NULL};
    const char *usage = "-sender jid -sid n -identity key -pq_identity pqkey -pq_signature pqsig -identity_signature sig -keys {{jid rid bytes} ...}";
    Tcl_Obj *given[7] = {NULL, NULL, NULL, NULL, NULL, NULL, NULL};
    tacky_omemo_kex_entry_t *entries = NULL;
    size_t n = 0;
    uint32_t sid;
    Tcl_Size slen;
    const char *sender;
    const unsigned char *identity, *pq_identity, *pq_signature, *identity_signature;
    int rc;
    (void) cd;
    if (options_arg(interp, objc, objv, 1, options, given, "0123456", usage) != TCL_OK) return TCL_ERROR;
    if (get_id(interp, given[1], &sid) != TCL_OK) return TCL_ERROR;
    if ((identity = fixed_bytes(interp, given[2], 32, "-identity")) == NULL
        || (pq_identity = fixed_bytes(interp, given[3], TACKY_OMEMO_PQ_IDENTITY_LEN, "-pq_identity")) == NULL
        || (pq_signature = fixed_bytes(interp, given[4], TACKY_OMEMO_PQ_SIGNATURE_LEN, "-pq_signature")) == NULL
        || (identity_signature = fixed_bytes(interp, given[5], 64, "-identity_signature")) == NULL) return TCL_ERROR;
    sender = Tcl_GetStringFromObj(given[0], &slen);
    if (kex_entries_arg(interp, given[6], &entries, &n) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_pq_kex_auth_verify(sender, (size_t) slen, sid, identity,
                                          pq_identity,
                                          pq_signature,
                                          identity_signature, entries, n);
    Tcl_Free((char *) entries);
    if (rc != 0 && rc != TACKY_OMEMO_E_CRYPTO) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(rc == 0));
    return TCL_OK;
}

/* The pre-key choice and the rest of initiate's and restart's options
 * under pq: -bundle BUNDLE ?-prekey ID? ?-kem_prekey ID? and, for
 * initiate, -registration N (and -profile pq, already read). */
static int
pq_session_args(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first, int initiate,
                pq_bundle *b, uint32_t *prekey, uint32_t *kem_prekey, uint32_t *registration)
{
    static const char *const options[] = {"-bundle", "-prekey", "-kem_prekey", "-registration", "-profile", NULL};
    const char *usage = initiate
        ? "store -profile pq -bundle bundle ?-prekey id? ?-kem_prekey id? -registration n"
        : "session store -bundle bundle ?-prekey id? ?-kem_prekey id?";
    Tcl_Obj *given[5] = {NULL, NULL, NULL, NULL, NULL};
    *prekey = *kem_prekey = *registration = 0;
    if (options_arg(interp, objc, objv, first, options, given, initiate ? "03" : "0", usage) != TCL_OK) return TCL_ERROR;
    if (!initiate && (given[3] != NULL || given[4] != NULL)) return atcl_wrong_args(interp, 1, objv, usage);
    if (given[1] != NULL && get_id(interp, given[1], prekey) != TCL_OK) return TCL_ERROR;
    if (given[2] != NULL && get_id(interp, given[2], kem_prekey) != TCL_OK) return TCL_ERROR;
    if (given[3] != NULL && get_id(interp, given[3], registration) != TCL_OK) return TCL_ERROR;
    return pq_bundle_arg(interp, given[0], b, 1);
}

/* tacky::omemo::ratchet session initiate STORE -profile pq -bundle BUNDLE
 *     ?-prekey ID? ?-kem_prekey ID? -registration N -> SESSION */
static int
SessionInitiatePq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], tacky_omemo_store_t *store)
{
    tacky_omemo_session_t *session = NULL;
    pq_bundle b;
    uint32_t prekey, kem_prekey, registration;
    int rc;
    if (pq_session_args(interp, objc, objv, 2, 1, &b, &prekey, &kem_prekey, &registration) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_session_initiate_pq(store, b.fixed, b.prekeys, b.n, b.kem, b.kn, prekey, kem_prekey, registration, clock_seconds(), &session);
    pq_bundle_free(&b);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(sessions(interp), session));
    return TCL_OK;
}

/* tacky::omemo::ratchet session restart SESSION STORE -bundle BUNDLE
 *     ?-prekey ID? ?-kem_prekey ID?, of a pq session */
static int
SessionRestartPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], tacky_omemo_session_t *session, tacky_omemo_store_t *store)
{
    pq_bundle b;
    uint32_t prekey, kem_prekey, registration;
    int rc;
    if (pq_session_args(interp, objc, objv, 3, 0, &b, &prekey, &kem_prekey, &registration) != TCL_OK) return TCL_ERROR;
    rc = tacky_omemo_session_restart_pq(session, store, b.fixed, b.prekeys, b.n, b.kem, b.kn, prekey, kem_prekey, clock_seconds());
    pq_bundle_free(&b);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

/* Whether objv[first..] name `-profile pq`. */
static int
asks_pq(Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first)
{
    Tcl_Size i;
    for (i = first; i + 1 < objc; i += 2) {
        if (strcmp(Tcl_GetString(objv[i]), "-profile") == 0 && strcmp(Tcl_GetString(objv[i + 1]), "pq") == 0) return 1;
    }
    return 0;
}

/* The payload's binding options: -sender JID -recipient JID -sid N (and
 * -commit BYTES when `commit` is not NULL), and -profile pq. */
typedef struct {
    const char *sender, *recipient;
    Tcl_Size sender_len, recipient_len;
    uint32_t sid;
    const unsigned char *commit;
    Tcl_Size commit_len;
} pq_binding;

static int
pq_binding_args(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first, int open, pq_binding *p)
{
    static const char *const options[] = {"-sender", "-recipient", "-sid", "-commit", "-profile", NULL};
    const char *usage = open
        ? "material iv ciphertext -profile pq -commit bytes -sender jid -recipient jid -sid n"
        : "plaintext -profile pq -sender jid -recipient jid -sid n";
    Tcl_Obj *given[5] = {NULL, NULL, NULL, NULL, NULL};
    if (options_arg(interp, objc, objv, first, options, given, open ? "0123" : "012", usage) != TCL_OK) return TCL_ERROR;
    if (!open && given[3] != NULL) return atcl_wrong_args(interp, 1, objv, usage);
    if (get_id(interp, given[2], &p->sid) != TCL_OK) return TCL_ERROR;
    p->sender = Tcl_GetStringFromObj(given[0], &p->sender_len);
    p->recipient = Tcl_GetStringFromObj(given[1], &p->recipient_len);
    p->commit = NULL;
    p->commit_len = 0;
    if (open && (p->commit = atcl_bytes(interp, given[3], &p->commit_len)) == NULL) return TCL_ERROR;
    return TCL_OK;
}

/* tacky::omemo::ratchet payload seal PLAINTEXT -profile pq -sender JID
 *     -recipient JID -sid N -> {ciphertext BYTES key_material MK commit BYTES} */
static int
PayloadSealPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *plain;
    Tcl_Size plen;
    pq_binding p;
    uint8_t key[32], commit[64];
    Tcl_Obj *out = NULL, *result;
    size_t len = 0;
    int rc;
    if (pq_binding_args(interp, objc, objv, 2, 0, &p) != TCL_OK) return TCL_ERROR;
    if ((plain = atcl_bytes(interp, objv[1], &plen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_payload_seal_pq(plain, (size_t) plen, p.sender, (size_t) p.sender_len, p.recipient, (size_t) p.recipient_len,
                                       p.sid, key, commit, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_payload_seal_pq(plain, (size_t) plen, p.sender, (size_t) p.sender_len, p.recipient, (size_t) p.recipient_len,
                                           p.sid, key, commit, room(&out, len), len, &len);
    }
    if (rc != 0) {
        wipe(key, sizeof key);
        return fail_fetch(interp, objv, rc, out);
    }
    result = pair_dict("ciphertext", fetched(out, len), "key_material", atcl_new_bytes(key, sizeof key));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("commit", -1), atcl_new_bytes(commit, sizeof commit));
    wipe(key, sizeof key);
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* tacky::omemo::ratchet payload open MATERIAL {} CIPHERTEXT -profile pq
 *     -commit BYTES -sender JID -recipient JID -sid N -> PLAINTEXT */
static int
PayloadOpenPq(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *material, *iv, *ciphertext;
    Tcl_Size mlen, ivlen, clen;
    pq_binding p;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    if (pq_binding_args(interp, objc, objv, 4, 1, &p) != TCL_OK) return TCL_ERROR;
    if ((material = atcl_bytes(interp, objv[1], &mlen)) == NULL
        || (iv = atcl_bytes(interp, objv[2], &ivlen)) == NULL
        || (ciphertext = atcl_bytes(interp, objv[3], &clen)) == NULL) return TCL_ERROR;
    if (ivlen != 0) return bad_value(interp, "a PQ-OMEMO2 payload has no IV: pass {}");
    rc = tacky_omemo_payload_open_pq(material, (size_t) mlen, p.commit, (size_t) p.commit_len, ciphertext, (size_t) clen,
                                       p.sender, (size_t) p.sender_len, p.recipient, (size_t) p.recipient_len, p.sid, NULL, 0, &len);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_payload_open_pq(material, (size_t) mlen, p.commit, (size_t) p.commit_len, ciphertext, (size_t) clen,
                                           p.sender, (size_t) p.sender_len, p.recipient, (size_t) p.recipient_len, p.sid,
                                           room(&out, len), len, &len);
    }
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

#ifdef _WIN32
#define TACKYOMEMO_EXPORT __declspec(dllexport)
#else
#define TACKYOMEMO_EXPORT __attribute__((visibility("default")))
#endif

TACKYOMEMO_EXPORT int
Tackyomemo_Init(Tcl_Interp *interp)
{
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } commands[] = {
        {"::tacky::omemo::ratchet::store::new",                  StoreNewCmd},
        {"::tacky::omemo::ratchet::store::from_bytes",           StoreFromBytesCmd},
        {"::tacky::omemo::ratchet::store::to_bytes",             StoreToBytesCmd},
        {"::tacky::omemo::ratchet::store::free",                 StoreFreeCmd},
        {"::tacky::omemo::ratchet::store::identity",             StoreIdentityCmd},
        {"::tacky::omemo::ratchet::store::bundle",               StoreBundleCmd},
        {"::tacky::omemo::ratchet::store::refill_prekeys",       StoreRefillCmd},
        {"::tacky::omemo::ratchet::store::rotate_signed_prekey", StoreRotateCmd},
        {"::tacky::omemo::ratchet::store::forget_previous_signed_prekey", StoreForgetCmd},
        {"::tacky::omemo::ratchet::store::hold_spent_prekeys", StoreHoldCmd},
        {"::tacky::omemo::ratchet::store::spent_prekeys", StoreSpentCmd},
        {"::tacky::omemo::ratchet::store::wipe_spent_prekey", StoreWipeSpentCmd},
        {"::tacky::omemo::ratchet::store::sign",                 StoreSignCmd},
        {"::tacky::omemo::ratchet::fingerprint",                 FingerprintCmd},
        {"::tacky::omemo::ratchet::verify",                      VerifyCmd},
        {"::tacky::omemo::ratchet::identity_convert",            IdentityConvertCmd},
        {"::tacky::omemo::ratchet::session::initiate",           SessionInitiateCmd},
        {"::tacky::omemo::ratchet::session::restart",            SessionRestartCmd},
        {"::tacky::omemo::ratchet::session::accept",             SessionAcceptCmd},
        {"::tacky::omemo::ratchet::session::encrypt_key",        SessionEncryptCmd},
        {"::tacky::omemo::ratchet::session::decrypt_key",        SessionDecryptCmd},
        {"::tacky::omemo::ratchet::session::lookahead",          SessionLookaheadCmd},
        {"::tacky::omemo::ratchet::session::prekey_lookahead",   SessionPrekeyLookaheadCmd},
        {"::tacky::omemo::ratchet::session::wants_heartbeat",    SessionHeartbeatCmd},
        {"::tacky::omemo::ratchet::session::restart_pending",    SessionRestartPendingCmd},
        {"::tacky::omemo::ratchet::session::remote_identity",    SessionRemoteIdentityCmd},
        {"::tacky::omemo::ratchet::session::prekey_identity",    SessionPrekeyIdentityCmd},
        {"::tacky::omemo::ratchet::session::profile",            SessionProfileCmd},
        {"::tacky::omemo::ratchet::session::to_bytes",           SessionToBytesCmd},
        {"::tacky::omemo::ratchet::session::from_bytes",         SessionFromBytesCmd},
        {"::tacky::omemo::ratchet::session::free",               SessionFreeCmd},
        {"::tacky::omemo::ratchet::payload::seal",               PayloadSealCmd},
        {"::tacky::omemo::ratchet::payload::open",               PayloadOpenCmd},
    };
    /* PQ-OMEMO2's, only in a build that has it. */
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } pq_commands[] = {
        {"::tacky::omemo::ratchet::store::pq_identity",              StorePqIdentityCmd},
        {"::tacky::omemo::ratchet::store::refill_kem_prekeys",       StoreRefillKemCmd},
        {"::tacky::omemo::ratchet::store::rotate_kem_signed_prekey", StoreRotateKemCmd},
        {"::tacky::omemo::ratchet::store::prune_kem_prekeys",        StorePruneKemCmd},
        {"::tacky::omemo::ratchet::pq::fingerprint",                 PqFingerprintCmd},
        {"::tacky::omemo::ratchet::pq::kem_binding",                 PqKemBindingCmd},
        {"::tacky::omemo::ratchet::pq::bundle_verify",               PqBundleVerifyCmd},
        {"::tacky::omemo::ratchet::pq::kex_auth_sign",               PqKexAuthSignCmd},
        {"::tacky::omemo::ratchet::pq::kex_auth_verify",             PqKexAuthVerifyCmd},
    };
    size_t i;
    int pq = tacky_omemo_has_pq();
    TACKY_INIT_STUBS(interp, "9.0");
    for (i = 0; i < sizeof commands / sizeof commands[0]; i++) {
        Tcl_CreateObjCommand2(interp, commands[i].name, commands[i].proc, NULL, NULL);
    }
    for (i = 0; pq && i < sizeof pq_commands / sizeof pq_commands[0]; i++) {
        Tcl_CreateObjCommand2(interp, pq_commands[i].name, pq_commands[i].proc, NULL, NULL);
    }
    if (Tcl_EvalEx(interp, pq
            ? "namespace eval ::tacky::omemo::ratchet {"
              " foreach e {store session payload pq} {"
              "  namespace eval $e {namespace export *; namespace ensemble create} };"
              " unset e;"
              " namespace export store session payload pq fingerprint verify identity_convert;"
              " namespace ensemble create }"
            : "namespace eval ::tacky::omemo::ratchet {"
              " foreach e {store session payload} {"
              "  namespace eval $e {namespace export *; namespace ensemble create} };"
              " unset e;"
              " namespace export store session payload fingerprint verify identity_convert;"
              " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
