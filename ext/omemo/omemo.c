/*
 * omemo.c - the `tackyomemo` Tcl 9 extension, the package
 * `tacky::omemo`: the OMEMO ratchet of tacky-omemo through its C ABI
 * (tacky_omemo.h), one command per function. Until 2026-10-07 the package
 * `tackyomemo`, its commands ::tacky::ratchet and its errorcode
 * {ATCL tackyomemo ...}.
 *
 * PROFILE is `legacy` (OMEMO 0.3, the default wherever ?-profile? is
 * optional) or `v2` (OMEMO 2).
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
 * The contract, what each returns and when to persist what, is README.md
 * here and the header; everything OMEMO means beyond the ratchet is
 * tacky/xmpp/encryption/omemo/omemo.tcl. This file converts: byte arrays to pointers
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
 * ENCODING, CRYPTO, STATE, NULL, LENGTH, IDENTITY, GAP, PREKEY, INTERNAL;
 * OTHER for a code this file does not know), and BAD_HANDLE for a handle this interpreter does not have.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#include <stdint.h>
#include <stdio.h>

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

static const char *const profile_names[] = {"legacy", "v2", NULL};

/* The profile a word names, as the ABI numbers it; Tcl's own error for
 * another word. */
static int
get_profile(Tcl_Interp *interp, Tcl_Obj *obj, int *profile)
{
    int i;
    if (Tcl_GetIndexFromObj(interp, obj, profile_names, "profile", TCL_EXACT, &i) != TCL_OK) return TCL_ERROR;
    *profile = i == 0 ? TACKY_OMEMO_PROFILE_LEGACY : TACKY_OMEMO_PROFILE_V2;
    return TCL_OK;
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
    int rc;
    (void) cd;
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
    uint32_t used = 0;
    int rc, profile;
    (void) cd;
    if (profile_tail(interp, objc, objv, 3, "store bytes ?-profile profile?", &profile) != TCL_OK) return TCL_ERROR;
    if ((store = store_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[2], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_accept_profile(profile, store, message, (size_t) mlen, &session, small, sizeof small, &len, &used);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_session_accept_profile(profile, store, message, (size_t) mlen, &session, room(&key, len), len, &len, &used);
    }
    if (rc != 0) {
        wipe(small, sizeof small);
        return fail_fetch(interp, objv, rc, key);
    }
    result = pair_dict("session", atcl_handle_new(sessions(interp), session), "key_material", stepped(small, key, len));
    Tcl_DictObjPut(NULL, result, Tcl_NewStringObj("used_prekey", -1), Tcl_NewWideIntObj(used));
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
    uint32_t used = 0;
    int prekey, rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "session store bytes prekey");
    if ((session = session_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((store = store_arg(interp, objv[2])) == NULL) return TCL_ERROR;
    /* The flag first: one value passed as both BYTES and PREKEY would have its
     * byte array freed by the boolean conversion under `message`. */
    if (Tcl_GetBooleanFromObj(interp, objv[4], &prekey) != TCL_OK) return TCL_ERROR;
    if ((message = atcl_bytes(interp, objv[3], &mlen)) == NULL) return TCL_ERROR;
    rc = tacky_omemo_session_decrypt_key(session, store, message, (size_t) mlen, prekey, small, sizeof small, &len, &used);
    if (rc == TACKY_OMEMO_E_LENGTH) {
        rc = tacky_omemo_session_decrypt_key(session, store, message, (size_t) mlen, prekey, room(&key, len), len, &len, &used);
    }
    if (rc != 0) {
        wipe(small, sizeof small);
        return fail_fetch(interp, objv, rc, key);
    }
    Tcl_SetObjResult(interp, pair_dict("key_material", stepped(small, key, len), "used_prekey", Tcl_NewWideIntObj(used)));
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
    Tcl_SetObjResult(interp, Tcl_NewStringObj(profile_names[profile == TACKY_OMEMO_PROFILE_V2], -1));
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
    size_t i;
    TACKY_INIT_STUBS(interp, "9.0");
    for (i = 0; i < sizeof commands / sizeof commands[0]; i++) {
        Tcl_CreateObjCommand2(interp, commands[i].name, commands[i].proc, NULL, NULL);
    }
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::omemo::ratchet {"
            " foreach e {store session payload} {"
            "  namespace eval $e {namespace export *; namespace ensemble create} };"
            " unset e;"
            " namespace export store session payload fingerprint verify identity_convert;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
