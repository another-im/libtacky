/*
 * tackyomemo.c - Tcl 9 extension over tacky-omemo's account layer.
 *
 * Thin and mechanical (PLAN.md §5.1c): every command is one library call plus
 * argument conversion. There is no policy here -- trust, fan-out, healing and
 * the key schedule are decided in C inside tacky-omemo, and the XMPP round
 * trips are decided in Tcl inside lib/taco/modules/omemo.tcl. This file only
 * moves values between the two.
 *
 * Conventions:
 *   - JIDs and fingerprints are text; keys, ciphertext, plaintext and
 *     persisted records are byte arrays.
 *   - The two wire structs cross as dicts, field for field:
 *       BUNDLE     {profile P identity_key B signed_pre_key B signed_pre_key_id N
 *                   signature B prekeys {{id N key B} ...}}
 *       ENCRYPTED  {profile P sender_device N iv B payload B
 *                   keys {{device N kex 0|1 jid J data B} ...}}
 *     No XML and no base64: those are the element, and the element is Tcl's.
 *   - A profile is the word `legacy` or `v2`.
 *   - Device ids are integers in 1..2^31-1.
 *   - A failing call raises with -errorcode {ATCL tackyomemo <code> <NAME>}, NAME
 *     being the ao_status constant without its AO_E_ prefix. Three calls --
 *     encrypt, decrypt, heal -- have outcomes that are not failures but
 *     branches the script must take (`not_ready`, `not_for_us`, ...); those
 *     return a dict with a `status` field instead of raising, and only genuine
 *     faults raise.
 *
 * Commands, all in ::tacky::omemo:
 *
 *   stateless
 *     random N                              -> bytes
 *     media_encrypt BYTES                   -> dict {ct key iv}   (AES-256-GCM)
 *     media_encrypt_with KEY IV BYTES       -> ct  (a 16- or 32-byte key, a
 *                                              12-byte IV: JET's cipher; or
 *                                              the older 16-byte IV)
 *     media_decrypt KEY IV CT               -> bytes (either key length)
 *     sha256 BYTES                          -> 32 bytes (XEP-0300 sha-256
 *                                              for XEP-0447 file metadata)
 *     profile_namespace P                   -> uri
 *     profile_from_namespace URI            -> legacy | v2 | ""
 *     devices_node P                        -> node
 *     bundles_node P DEVICE                 -> node
 *
 *   account lifecycle
 *     new JID DEVICE PREKEYS NOW            -> handle   (DEVICE 0 = generate)
 *     open JID                              -> handle   (then restore, restore_finish)
 *     restore H RECORD
 *     restore_finish H                                  (NO_SESSION: no identity yet)
 *     close H
 *     jid H | device_id H | fingerprint H
 *     sign H DATA                           -> 64 signature bytes (Sig(IK, DATA), XEP-0384)
 *     verify_device_label H JID DEVICE LABEL SIG -> ok | bad | unknown
 *     pending H                             -> list of {put KEY VALUE} | {delete KEY}
 *     pending_clear H
 *
 *   trust
 *     blind_trust H | set_blind_trust H 0|1
 *     trust H JID DEVICE                    -> undecided|trusted|untrusted|compromised
 *     set_trust H JID DEVICE STATE
 *     accept_identity H JID DEVICE
 *     peer_devices H JID                    -> list of dicts {device trust active
 *                                              has_session fingerprint new_fingerprint
 *                                              sessions proven profiles downgrade
 *                                              first_seen last_active}
 *                                              (sessions, proven, profiles: lists of
 *                                              profile words; the times unix
 *                                              seconds, 0 unknown; see ao_peer_device)
 *     note_seen H JID NOW                   -> rows stamped (first_seen NOW on
 *                                              each row of JID without one)
 *
 *   device lists and bundles
 *     set_device_list H JID P DEVICES
 *     has_device_list H JID P               -> 0|1
 *     own_device_list H P                   -> dict {devices L needs_publish 0|1}
 *     set_bundle H JID DEVICE BUNDLE                    (UNTRUSTED: key changed)
 *     bundle_failed H JID DEVICE P
 *     bundle H P                            -> BUNDLE
 *     clear_cache H
 *
 *   messages
 *     encrypt H P JIDS PLAINTEXT ?FLAGS?    -> dict {status ok enc E recipients L}
 *                                            | {status not_ready missing_bundles L
 *                                               missing_device_lists L}
 *                                            | {status no_recipients}
 *                                              each with `downgraded`: the {jid dev}
 *                                              left out of a legacy message because
 *                                              they are proven to speak :2, and
 *                                              `bundle_changed`: the session with
 *                                              oneself spent a pre-key, republish
 *                                              FLAGS: {lift_downgrade} for a room
 *                                              that goes out legacy as a whole
 *                                              (AO_ENCRYPT_LIFT_DOWNGRADE)
 *     encrypt_dual H JIDS V2PT LEGACYPT     -> dict {status ok v2 {enc E recipients L}
 *                                                    legacy {enc E recipients L}}
 *                                            | {status not_ready missing_bundles
 *                                               {{jid dev P} ...} missing_device_lists
 *                                               {{jid P} ...}}
 *                                            | {status no_recipients}
 *                                              each with `downgraded` and
 *                                              `bundle_changed`; the double
 *                                              envelope (ao_account_encrypt_dual):
 *                                              `legacy` is {} when no device is on
 *                                              a legacy list alone
 *     key_transport_encrypt H P JIDS KEYLEN ?FLAGS? -> dict {status ok enc E key K iv V
 *                                                    recipients L} | the two
 *                                              other statuses of encrypt
 *                                              (XEP-0396: E has no payload, K
 *                                              is the KEYLEN-byte file key,
 *                                              V the 12-byte IV -- in the header
 *                                              under legacy, wrapped after the
 *                                              key under :2; FLAGS as
 *                                              encrypt's)
 *     decrypt H SENDER ENCRYPTED ?WHEN?     -> dict {status S ... key K}
 *                                              (WHEN: the message's time, unix
 *                                              seconds, as the caller vouches
 *                                              for it; 0 or absent is now. It
 *                                              is the sender device's
 *                                              last_active on ok, capped at now)
 *                                              (S: ok|not_for_us|untrusted|
 *                                              duplicate|no_session|crypto|
 *                                              payload -- the key opened, the
 *                                              payload did not authenticate;
 *                                              K: the transported key when
 *                                              is_key_transport, else empty;
 *                                              heartbeat_due: send `heartbeat`;
 *                                              ack_due: a key exchange nothing
 *                                              has answered, send `heartbeat`
 *                                              under the same profile)
 *     heal H P JID DEVICE NOW               -> dict {status ok enc E}
 *                                              (heal, heartbeat: an empty
 *                                              message; legacy E has an iv)
 *                                            | {status not_ready|throttled|untrusted}
 *     heartbeat H P JID DEVICE              -> dict {status ok enc E} | {status no_session}
 *     maintain H NOW                        -> 0|1  (bundle changed: republish)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <tcl.h>
#include "tacky_omemo.h"

#define PKG "tackyomemo"
#define PKG_VERSION "0.1"

/* ---- the Tcl helpers: errors, bytes, a per-interp handle table ----------- */
/* (the shapes every tacky extension uses, carried here so the binding builds
 * from this repository alone: tcl.h, the library's header and nothing else) */

/* Tcl 9 made sizes Tcl_Size; older headers do not have it. */
#ifndef TCL_SIZE_MAX
typedef int Tcl_Size;
#endif

/*
 * Raise a Tcl error with message `msg` and errorcode {ATCL pkg code name}.
 * `name` is a stable symbolic name for the code so scripts can match on it
 * without knowing the integer. Always returns TCL_ERROR so callers can write
 * `return atcl_error(...)`.
 */
static inline int
atcl_error(Tcl_Interp *interp, const char *pkg, int code, const char *name,
           const char *msg)
{
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("ATCL", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(pkg, -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewIntObj(code));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(name, -1));
    Tcl_SetObjErrorCode(interp, ec);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(msg ? msg : "unknown error", -1));
    return TCL_ERROR;
}

/* Wrong-arity helper: sets the standard "wrong # args" message. */
static inline int
atcl_wrong_args(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[],
                const char *usage)
{
    Tcl_WrongNumArgs(interp, objc, objv, usage);
    return TCL_ERROR;
}

/*
 * Bytes in: get a pointer/length pair from a Tcl value as a byte array.
 * Returns NULL and raises an error if the value has a non-byte character.
 */
static inline const unsigned char *
atcl_bytes(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size *len)
{
#if TCL_MAJOR_VERSION >= 9
    return Tcl_GetBytesFromObj(interp, obj, len);
#else
    return Tcl_GetByteArrayFromObj(obj, len);
#endif
}

/* Bytes out: a new byte-array value holding a copy of `p[0..len)`. */
static inline Tcl_Obj *
atcl_new_bytes(const unsigned char *p, size_t len)
{
    return Tcl_NewByteArrayObj(p, (Tcl_Size) len);
}

/*
 * UTF-8 text out from a non-NUL-terminated buffer. Tcl_NewStringObj takes a
 * length, so this is only a signedness/width adapter, but naming it keeps the
 * "is this text or bytes?" decision visible at every call site.
 */
static inline Tcl_Obj *
atcl_new_text(const char *p, size_t len)
{
    return Tcl_NewStringObj(p, (Tcl_Size) len);
}

/*
 * Handle table. Extensions hand scripts an opaque string like "tackystorage1" rather
 * than a pointer. Names are looked up in a per-interp hash table that is torn
 * down (closing every live handle through `closer`) when the interp dies, so a
 * script that forgets to close leaks nothing past interp exit.
 */
typedef void (atcl_closer)(void *ptr);

typedef struct atcl_handles {
    Tcl_HashTable table;
    const char *prefix;
    unsigned long next;
    atcl_closer *closer;
} atcl_handles;

static void
atcl_handles_free(void *cd, Tcl_Interp *interp)
{
    atcl_handles *hs = (atcl_handles *) cd;
    Tcl_HashSearch s;
    Tcl_HashEntry *e;
    (void) interp;
    for (e = Tcl_FirstHashEntry(&hs->table, &s); e; e = Tcl_NextHashEntry(&s)) {
        if (hs->closer) hs->closer(Tcl_GetHashValue(e));
    }
    Tcl_DeleteHashTable(&hs->table);
    Tcl_Free((char *) hs);
}

/*
 * Get (creating on first use) the handle table for `prefix` in this interp.
 * `assoc` is the Tcl_SetAssocData key; use the package name.
 */
static inline atcl_handles *
atcl_handles_get(Tcl_Interp *interp, const char *assoc, const char *prefix,
                 atcl_closer *closer)
{
    atcl_handles *hs = (atcl_handles *) Tcl_GetAssocData(interp, assoc, NULL);
    if (hs == NULL) {
        hs = (atcl_handles *) Tcl_Alloc(sizeof *hs);
        Tcl_InitHashTable(&hs->table, TCL_STRING_KEYS);
        hs->prefix = prefix;
        hs->next = 0;
        hs->closer = closer;
        Tcl_SetAssocData(interp, assoc, atcl_handles_free, hs);
    }
    return hs;
}

/* Register `ptr`; returns a new string value naming it. */
static inline Tcl_Obj *
atcl_handle_new(atcl_handles *hs, void *ptr)
{
    char name[64];
    int isnew;
    Tcl_HashEntry *e;
    snprintf(name, sizeof name, "%s%lu", hs->prefix, ++hs->next);
    e = Tcl_CreateHashEntry(&hs->table, name, &isnew);
    Tcl_SetHashValue(e, ptr);
    return Tcl_NewStringObj(name, -1);
}

/* Look a name up; NULL (and a Tcl error) if unknown. */
static inline void *
atcl_handle_get(Tcl_Interp *interp, atcl_handles *hs, Tcl_Obj *nameObj,
                const char *pkg)
{
    Tcl_HashEntry *e = Tcl_FindHashEntry(&hs->table, Tcl_GetString(nameObj));
    if (e == NULL) {
        char msg[128];
        snprintf(msg, sizeof msg, "no such %s handle: %s", pkg,
                 Tcl_GetString(nameObj));
        atcl_error(interp, pkg, -1, "BAD_HANDLE", msg);
        return NULL;
    }
    return Tcl_GetHashValue(e);
}

/* Forget a name (does not call the closer; the caller already closed it). */
static inline void *
atcl_handle_take(atcl_handles *hs, Tcl_Obj *nameObj)
{
    Tcl_HashEntry *e = Tcl_FindHashEntry(&hs->table, Tcl_GetString(nameObj));
    void *p;
    if (e == NULL) return NULL;
    p = Tcl_GetHashValue(e);
    Tcl_DeleteHashEntry(e);
    return p;
}

/* ---- errors ---------------------------------------------------------------- */

static const char *
status_name(ao_status s)
{
    switch (s) {
    case AO_OK:              return "OK";
    case AO_E_ARG:           return "ARG";
    case AO_E_PARSE:         return "PARSE";
    case AO_E_RANGE:         return "RANGE";
    case AO_E_NOMEM:         return "NOMEM";
    case AO_E_CRYPTO:        return "CRYPTO";
    case AO_E_NO_SESSION:    return "NO_SESSION";
    case AO_E_UNTRUSTED:     return "UNTRUSTED";
    case AO_E_DUPLICATE:     return "DUPLICATE";
    case AO_E_NOT_READY:     return "NOT_READY";
    case AO_E_NO_RECIPIENTS: return "NO_RECIPIENTS";
    case AO_E_NOT_FOR_US:    return "NOT_FOR_US";
    case AO_E_THROTTLED:     return "THROTTLED";
    case AO_E_NO_PREKEYS:    return "NO_PREKEYS";
    case AO_E_PAYLOAD:       return "PAYLOAD";
    }
    return "OTHER";
}

static int
fail(Tcl_Interp *interp, ao_status st)
{
    return atcl_error(interp, PKG, (int) st, status_name(st), ao_status_str(st));
}

static int
fail_arg(Tcl_Interp *interp, const char *msg)
{
    return atcl_error(interp, PKG, AO_E_ARG, "ARG", msg);
}

/* ---- argument conversion --------------------------------------------------- */

static int
get_profile(Tcl_Interp *interp, Tcl_Obj *obj, ao_profile *out)
{
    const char *s = Tcl_GetString(obj);
    if (strcmp(s, "legacy") == 0 || strcmp(s, "1") == 0) { *out = AO_PROFILE_LEGACY; return TCL_OK; }
    if (strcmp(s, "v2") == 0 || strcmp(s, "2") == 0)     { *out = AO_PROFILE_V2;     return TCL_OK; }
    return fail_arg(interp, "profile must be legacy or v2");
}

static const char *
profile_name(ao_profile p)
{
    switch (p) {
    case AO_PROFILE_LEGACY: return "legacy";
    case AO_PROFILE_V2:     return "v2";
    }
    return "";
}

/* A set of AO_PROFILE_BIT flags as a list of profile words, v2 first. */
static Tcl_Obj *
profiles_obj(unsigned mask)
{
    Tcl_Obj *l = Tcl_NewListObj(0, NULL);
    if (mask & AO_PROFILE_BIT(AO_PROFILE_V2)) Tcl_ListObjAppendElement(NULL, l, Tcl_NewStringObj("v2", -1));
    if (mask & AO_PROFILE_BIT(AO_PROFILE_LEGACY)) Tcl_ListObjAppendElement(NULL, l, Tcl_NewStringObj("legacy", -1));
    return l;
}

/* A device id, or with allow_zero the "generate one" sentinel. */
static int
get_device(Tcl_Interp *interp, Tcl_Obj *obj, int allow_zero, uint32_t *out)
{
    Tcl_WideInt v;
    if (Tcl_GetWideIntFromObj(interp, obj, &v) != TCL_OK) return TCL_ERROR;
    if (v < 0 || v > (Tcl_WideInt) AO_DEVICE_ID_MAX || (v == 0 && !allow_zero)) {
        return fail_arg(interp, "device id out of range");
    }
    *out = (uint32_t) v;
    return TCL_OK;
}

static int
get_devices(Tcl_Interp *interp, Tcl_Obj *listObj, uint32_t **out, size_t *count)
{
    Tcl_Size n, i;
    Tcl_Obj **elems;
    uint32_t *ids;
    if (Tcl_ListObjGetElements(interp, listObj, &n, &elems) != TCL_OK) return TCL_ERROR;
    ids = (uint32_t *) Tcl_Alloc((size_t) (n ? n : 1) * sizeof *ids);
    for (i = 0; i < n; i++) {
        if (get_device(interp, elems[i], 0, &ids[i]) != TCL_OK) {
            Tcl_Free((char *) ids);
            return TCL_ERROR;
        }
    }
    *out = ids;
    *count = (size_t) n;
    return TCL_OK;
}

static int
get_now(Tcl_Interp *interp, Tcl_Obj *obj, int64_t *out)
{
    Tcl_WideInt v;
    if (Tcl_GetWideIntFromObj(interp, obj, &v) != TCL_OK) return TCL_ERROR;
    *out = (int64_t) v;
    return TCL_OK;
}

static int
get_trust(Tcl_Interp *interp, Tcl_Obj *obj, ao_trust *out)
{
    static const ao_trust all[] = {
        AO_TRUST_UNDECIDED, AO_TRUST_TRUSTED, AO_TRUST_UNTRUSTED, AO_TRUST_COMPROMISED,
    };
    const char *s = Tcl_GetString(obj);
    size_t i;
    for (i = 0; i < sizeof all / sizeof all[0]; i++) {
        if (strcmp(s, ao_trust_str(all[i])) == 0) { *out = all[i]; return TCL_OK; }
    }
    return fail_arg(interp, "trust must be undecided, trusted, untrusted or compromised");
}

/* ---- result builders ------------------------------------------------------- */

static Tcl_Obj *
text(const char *s)
{
    return Tcl_NewStringObj(s ? s : "", -1);
}

static Tcl_Obj *
devices_obj(const uint32_t *ids, size_t n)
{
    Tcl_Obj *l = Tcl_NewListObj(0, NULL);
    size_t i;
    for (i = 0; i < n; i++) Tcl_ListObjAppendElement(NULL, l, Tcl_NewWideIntObj((Tcl_WideInt) ids[i]));
    return l;
}

static Tcl_Obj *
addresses_obj(const ao_address *a, size_t n)
{
    Tcl_Obj *l = Tcl_NewListObj(0, NULL);
    size_t i;
    for (i = 0; i < n; i++) {
        Tcl_Obj *pair = Tcl_NewListObj(0, NULL);
        Tcl_ListObjAppendElement(NULL, pair, text(a[i].jid));
        Tcl_ListObjAppendElement(NULL, pair, Tcl_NewWideIntObj((Tcl_WideInt) a[i].device));
        Tcl_ListObjAppendElement(NULL, l, pair);
    }
    return l;
}

static void
dict_put(Tcl_Obj *d, const char *key, Tcl_Obj *val)
{
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(key, -1), val);
}

/* ---- the wire structs, as dicts ---------------------------------------------
 *
 * tacky-omemo takes and returns ao_bundle and ao_encrypted; the elements
 * they stand for are built and read in Tcl, which is where the XML layer
 * already is. What crosses here is one dict per struct, field for field, with
 * keys, signatures and ciphertext as byte arrays -- never base64, which is an
 * encoding of the XML and belongs with it.
 *
 * Anything attached to a struct must come from malloc: ao_bundle_free and
 * ao_encrypted_free are the library's and they call free().
 */

static uint8_t *
dup_bytes(const unsigned char *p, size_t n)
{
    uint8_t *q = (uint8_t *) malloc(n ? n : 1);
    if (q != NULL && n > 0) memcpy(q, p, n);
    return q;
}

static char *
dup_text(const char *s)
{
    size_t n = strlen(s) + 1;
    char *q = (char *) malloc(n);
    if (q != NULL) memcpy(q, s, n);
    return q;
}

/* A field of a dict, or NULL when it is absent. */
static int
dict_field(Tcl_Interp *interp, Tcl_Obj *d, const char *key, Tcl_Obj **out)
{
    Tcl_Obj *k = Tcl_NewStringObj(key, -1);
    int rc;
    Tcl_IncrRefCount(k);
    rc = Tcl_DictObjGet(interp, d, k, out);
    Tcl_DecrRefCount(k);
    return rc;
}

static int
missing(Tcl_Interp *interp, const char *key)
{
    char msg[160];
    snprintf(msg, sizeof msg, "missing field \"%s\"", key);
    return fail_arg(interp, msg);
}

static int
need_field(Tcl_Interp *interp, Tcl_Obj *d, const char *key, Tcl_Obj **out)
{
    if (dict_field(interp, d, key, out) != TCL_OK) return TCL_ERROR;
    if (*out == NULL) return missing(interp, key);
    return TCL_OK;
}

/* A byte field, copied out with malloc. `required` rejects an absent or empty
 * value; without it, absent and empty both give {NULL, 0}. */
static int
get_field_bytes(Tcl_Interp *interp, Tcl_Obj *d, const char *key, int required,
                uint8_t **out, size_t *len)
{
    Tcl_Obj *v;
    const unsigned char *p;
    Tcl_Size n;
    *out = NULL;
    *len = 0;
    if (dict_field(interp, d, key, &v) != TCL_OK) return TCL_ERROR;
    if (v == NULL) return required ? missing(interp, key) : TCL_OK;
    p = atcl_bytes(interp, v, &n);
    if (p == NULL) return TCL_ERROR;
    if (n == 0) {
        if (required) {
            char msg[160];
            snprintf(msg, sizeof msg, "field \"%s\" is empty", key);
            return fail_arg(interp, msg);
        }
        return TCL_OK;
    }
    /* The same bound the parser used to apply, kept now that the length comes
     * from a script that got it from the network. */
    if ((size_t) n > AO_FIELD_MAX) {
        char msg[160];
        snprintf(msg, sizeof msg, "field \"%s\" is longer than %u bytes", key,
                 (unsigned) AO_FIELD_MAX);
        return fail_arg(interp, msg);
    }
    *out = dup_bytes(p, (size_t) n);
    if (*out == NULL) return fail(interp, AO_E_NOMEM);
    *len = (size_t) n;
    return TCL_OK;
}

/* ---- bundle ---- */

/* Pre-key ids are not device ids. XEP-0384 bounds a *device* id to 1..2^31-1
 * and reserves the top bit, which is why AO_DEVICE_ID_MAX stops there; a
 * pre-key id is a plain uint32 in libsignal, where session_pre_key_bundle_create
 * takes the whole range and the key helper merely happens to generate from a
 * smaller one. Bounding a pre-key by the device rule refused every bundle from
 * a peer whose ids land in the top half -- or whose client wrote a u32 out as
 * a signed int, so it reached us negative -- and because get_bundle stops at
 * the first bad id, one such pre-key condemned the other ninety-nine.
 */
#define AOMEMO_PRE_KEY_ID_MAX 0xffffffffU

static Tcl_Obj *
bundle_obj(const ao_bundle *b)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_Obj *keys = Tcl_NewListObj(0, NULL);
    size_t i;
    dict_put(d, "profile", text(profile_name(b->profile)));
    dict_put(d, "identity_key", atcl_new_bytes(b->identity_key, b->identity_key_len));
    dict_put(d, "signed_pre_key", atcl_new_bytes(b->signed_pre_key, b->signed_pre_key_len));
    dict_put(d, "signed_pre_key_id", Tcl_NewWideIntObj((Tcl_WideInt) b->signed_pre_key_id));
    dict_put(d, "signature", atcl_new_bytes(b->signature, b->signature_len));
    for (i = 0; i < b->pre_key_count; i++) {
        Tcl_Obj *e = Tcl_NewDictObj();
        dict_put(e, "id", Tcl_NewWideIntObj((Tcl_WideInt) b->pre_keys[i].id));
        dict_put(e, "key", atcl_new_bytes(b->pre_keys[i].key, b->pre_keys[i].key_len));
        Tcl_ListObjAppendElement(NULL, keys, e);
    }
    dict_put(d, "prekeys", keys);
    return d;
}

static int
get_bundle(Tcl_Interp *interp, Tcl_Obj *obj, ao_bundle *out)
{
    Tcl_Obj *v, **elems;
    Tcl_Size n, i;
    Tcl_WideInt id;
    memset(out, 0, sizeof *out);

    if (need_field(interp, obj, "profile", &v) != TCL_OK) goto err;
    if (get_profile(interp, v, &out->profile) != TCL_OK) goto err;
    if (get_field_bytes(interp, obj, "identity_key", 1,
                        &out->identity_key, &out->identity_key_len) != TCL_OK) goto err;
    if (get_field_bytes(interp, obj, "signed_pre_key", 1,
                        &out->signed_pre_key, &out->signed_pre_key_len) != TCL_OK) goto err;
    if (get_field_bytes(interp, obj, "signature", 1,
                        &out->signature, &out->signature_len) != TCL_OK) goto err;
    if (need_field(interp, obj, "signed_pre_key_id", &v) != TCL_OK) goto err;
    if (Tcl_GetWideIntFromObj(interp, v, &id) != TCL_OK) goto err;
    if (id < 0 || id > (Tcl_WideInt) AOMEMO_PRE_KEY_ID_MAX) {
        fail_arg(interp, "signed pre-key id out of range");
        goto err;
    }
    out->signed_pre_key_id = (uint32_t) id;

    if (need_field(interp, obj, "prekeys", &v) != TCL_OK) goto err;
    if (Tcl_ListObjGetElements(interp, v, &n, &elems) != TCL_OK) goto err;
    if (n > 0) {
        out->pre_keys = (ao_prekey *) calloc((size_t) n, sizeof *out->pre_keys);
        if (out->pre_keys == NULL) { fail(interp, AO_E_NOMEM); goto err; }
    }
    for (i = 0; i < n; i++) {
        ao_prekey *k = &out->pre_keys[out->pre_key_count];
        if (need_field(interp, elems[i], "id", &v) != TCL_OK) goto err;
        if (Tcl_GetWideIntFromObj(interp, v, &id) != TCL_OK) goto err;
        if (id <= 0 || id > (Tcl_WideInt) AOMEMO_PRE_KEY_ID_MAX) {
            fail_arg(interp, "pre-key id out of range");
            goto err;
        }
        k->id = (uint32_t) id;
        if (get_field_bytes(interp, elems[i], "key", 1, &k->key, &k->key_len) != TCL_OK) goto err;
        out->pre_key_count++;
    }
    return TCL_OK;
err:
    ao_bundle_free(out);
    return TCL_ERROR;
}

/* ---- encrypted element ---- */

static Tcl_Obj *
encrypted_obj(const ao_encrypted *e)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_Obj *keys = Tcl_NewListObj(0, NULL);
    size_t i;
    dict_put(d, "profile", text(profile_name(e->profile)));
    dict_put(d, "sender_device", Tcl_NewWideIntObj((Tcl_WideInt) e->sender_device_id));
    for (i = 0; i < e->key_count; i++) {
        Tcl_Obj *k = Tcl_NewDictObj();
        dict_put(k, "device", Tcl_NewWideIntObj((Tcl_WideInt) e->keys[i].recipient_device_id));
        dict_put(k, "kex", Tcl_NewBooleanObj(e->keys[i].is_key_exchange));
        /* :2 groups keys by JID; legacy has nowhere to put one, and then this
         * is empty and the element gets no attribute. */
        dict_put(k, "jid", text(e->keys[i].jid));
        dict_put(k, "data", atcl_new_bytes(e->keys[i].data, e->keys[i].data_len));
        Tcl_ListObjAppendElement(NULL, keys, k);
    }
    dict_put(d, "keys", keys);
    /* Empty where the element carries none: :2 has no <iv/> at all, and a
     * key-transport message has no <payload/>. */
    dict_put(d, "iv", atcl_new_bytes(e->iv, e->iv_len));
    dict_put(d, "payload", atcl_new_bytes(e->payload, e->payload_len));
    return d;
}

static int
get_encrypted(Tcl_Interp *interp, Tcl_Obj *obj, ao_encrypted *out)
{
    Tcl_Obj *v, **elems;
    Tcl_Size n, i;
    memset(out, 0, sizeof *out);

    if (need_field(interp, obj, "profile", &v) != TCL_OK) goto err;
    if (get_profile(interp, v, &out->profile) != TCL_OK) goto err;
    if (need_field(interp, obj, "sender_device", &v) != TCL_OK) goto err;
    if (get_device(interp, v, 0, &out->sender_device_id) != TCL_OK) goto err;

    if (need_field(interp, obj, "keys", &v) != TCL_OK) goto err;
    if (Tcl_ListObjGetElements(interp, v, &n, &elems) != TCL_OK) goto err;
    if (n > 0) {
        out->keys = (ao_key_entry *) calloc((size_t) n, sizeof *out->keys);
        if (out->keys == NULL) { fail(interp, AO_E_NOMEM); goto err; }
    }
    for (i = 0; i < n; i++) {
        /* Counted before it is filled: a malformed entry then frees what
         * it had (a jid duplicated before `data` was refused). */
        ao_key_entry *k = &out->keys[out->key_count++];
        int kex = 0;
        if (need_field(interp, elems[i], "device", &v) != TCL_OK) goto err;
        if (get_device(interp, v, 0, &k->recipient_device_id) != TCL_OK) goto err;
        if (dict_field(interp, elems[i], "kex", &v) != TCL_OK) goto err;
        if (v != NULL && Tcl_GetBooleanFromObj(interp, v, &kex) != TCL_OK) goto err;
        k->is_key_exchange = kex;
        if (dict_field(interp, elems[i], "jid", &v) != TCL_OK) goto err;
        if (v != NULL && Tcl_GetCharLength(v) > 0) {
            k->jid = dup_text(Tcl_GetString(v));
            if (k->jid == NULL) { fail(interp, AO_E_NOMEM); goto err; }
        }
        if (get_field_bytes(interp, elems[i], "data", 1, &k->data, &k->data_len) != TCL_OK) goto err;
    }

    if (get_field_bytes(interp, obj, "iv", 0, &out->iv, &out->iv_len) != TCL_OK) goto err;
    if (get_field_bytes(interp, obj, "payload", 0,
                        &out->payload, &out->payload_len) != TCL_OK) goto err;
    return TCL_OK;
err:
    ao_encrypted_free(out);
    return TCL_ERROR;
}

/* ---- handles --------------------------------------------------------------- */

static void
closer(void *p)
{
    ao_account_free((ao_account *) p);
}

static atcl_handles *
handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG, "tackyomemo", closer);
}

static ao_account *
account(Tcl_Interp *interp, Tcl_Obj *nameObj)
{
    return (ao_account *) atcl_handle_get(interp, handles(interp), nameObj, PKG);
}

/* Every account command starts the same way; this keeps the arity check and
 * the handle lookup in one place. `n` counts objv including the command. */
#define ACCOUNT_CMD(n, usage)                                                  \
    ao_account *a;                                                             \
    (void) cd;                                                                 \
    if (objc != (n)) return atcl_wrong_args(interp, 1, objv, usage);           \
    a = account(interp, objv[1]);                                              \
    if (a == NULL) return TCL_ERROR

/* ---- stateless ------------------------------------------------------------- */

static int
RandomCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_WideInt n;
    Tcl_Obj *out;
    ao_status st;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "count");
    if (Tcl_GetWideIntFromObj(interp, objv[1], &n) != TCL_OK) return TCL_ERROR;
    if (n < 0 || n > (1 << 20)) return fail_arg(interp, "count out of range");
    out = Tcl_NewByteArrayObj(NULL, (Tcl_Size) n);
    st = ao_random_bytes(Tcl_GetByteArrayFromObj(out, NULL), (size_t) n);
    if (st != AO_OK) { Tcl_DecrRefCount(out); return fail(interp, st); }
    Tcl_SetObjResult(interp, out);
    return TCL_OK;
}

static int
MediaEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *pt;
    Tcl_Size ptLen;
    uint8_t key[AO_MEDIA_KEY_LEN], iv[AO_MEDIA_IV_LEN];
    uint8_t *ct = NULL;
    size_t ctLen = 0;
    ao_status st;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "plaintext");
    pt = atcl_bytes(interp, objv[1], &ptLen);
    if (pt == NULL) return TCL_ERROR;
    st = ao_media_encrypt(pt, (size_t) ptLen, key, iv, &ct, &ctLen);
    if (st != AO_OK) return fail(interp, st);
    d = Tcl_NewDictObj();
    dict_put(d, "ct",  atcl_new_bytes(ct, ctLen));
    dict_put(d, "key", atcl_new_bytes(key, sizeof key));
    dict_put(d, "iv",  atcl_new_bytes(iv, sizeof iv));
    free(ct);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
MediaEncryptWithCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv, *pt;
    Tcl_Size keyLen, ivLen, ptLen;
    uint8_t *ct = NULL;
    size_t ctLen = 0;
    ao_status st;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv plaintext");
    key = atcl_bytes(interp, objv[1], &keyLen); if (key == NULL) return TCL_ERROR;
    iv  = atcl_bytes(interp, objv[2], &ivLen);  if (iv == NULL)  return TCL_ERROR;
    pt  = atcl_bytes(interp, objv[3], &ptLen);  if (pt == NULL)  return TCL_ERROR;
    st = ao_media_encrypt_with(key, (size_t) keyLen, iv, (size_t) ivLen,
                               pt, (size_t) ptLen, &ct, &ctLen);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, atcl_new_bytes(ct, ctLen));
    free(ct);
    return TCL_OK;
}

/* sha256 BYTES -> 32 bytes. XEP-0447 wants a XEP-0300 hash of the file in
 * the share's metadata; tcllib's sha256 is pure Tcl and a file's worth of
 * bytes takes it seconds, so the digest the library links is exposed. */
static int
Sha256Cmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Size len;
    const unsigned char *bytes;
    uint8_t out[32];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    bytes = Tcl_GetBytesFromObj(interp, objv[1], &len);
    if (bytes == NULL) return TCL_ERROR;
    ao_sha256(bytes, (size_t) len, out);
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(out, 32));
    return TCL_OK;
}

static int
MediaDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv, *ct;
    Tcl_Size keyLen, ivLen, ctLen;
    uint8_t *pt = NULL;
    size_t ptLen = 0;
    ao_status st;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv ciphertext");
    key = atcl_bytes(interp, objv[1], &keyLen); if (key == NULL) return TCL_ERROR;
    iv  = atcl_bytes(interp, objv[2], &ivLen);  if (iv == NULL)  return TCL_ERROR;
    ct  = atcl_bytes(interp, objv[3], &ctLen);  if (ct == NULL)  return TCL_ERROR;
    st = ao_media_decrypt(key, (size_t) keyLen, iv, (size_t) ivLen, ct, (size_t) ctLen,
                          &pt, &ptLen);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, atcl_new_bytes(pt, ptLen));
    free(pt);
    return TCL_OK;
}

static int
ProfileNamespaceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "profile");
    if (get_profile(interp, objv[1], &p) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, text(ao_profile_namespace(p)));
    return TCL_OK;
}

static int
ProfileFromNamespaceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "namespace");
    Tcl_SetObjResult(interp, text(profile_name(ao_profile_from_namespace(Tcl_GetString(objv[1])))));
    return TCL_OK;
}

static int
DevicesNodeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "profile");
    if (get_profile(interp, objv[1], &p) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, text(ao_profile_devices_node(p)));
    return TCL_OK;
}

static int
BundlesNodeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    uint32_t dev;
    char node[256];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "profile device");
    if (get_profile(interp, objv[1], &p) != TCL_OK) return TCL_ERROR;
    if (get_device(interp, objv[2], 0, &dev) != TCL_OK) return TCL_ERROR;
    {
        /* snprintf convention: the length written, or negative on failure. */
        int n = ao_profile_bundles_node(p, dev, node, sizeof node);
        if (n < 0 || (size_t) n >= sizeof node) return fail(interp, AO_E_RANGE);
    }
    Tcl_SetObjResult(interp, text(node));
    return TCL_OK;
}

static int
NewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    Tcl_WideInt prekeys;
    int64_t now;
    ao_account *a = NULL;
    ao_status st;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "jid device prekeys now");
    if (get_device(interp, objv[2], 1, &dev) != TCL_OK) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[3], &prekeys) != TCL_OK) return TCL_ERROR;
    if (prekeys < 0 || prekeys > 1000) return fail_arg(interp, "prekeys out of range");
    if (get_now(interp, objv[4], &now) != TCL_OK) return TCL_ERROR;
    st = ao_account_new(&a, Tcl_GetString(objv[1]), dev, (unsigned) prekeys, now);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, atcl_handle_new(handles(interp), a));
    return TCL_OK;
}

static int
OpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_account *a = NULL;
    ao_status st;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "jid");
    st = ao_account_open(&a, Tcl_GetString(objv[1]));
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, atcl_handle_new(handles(interp), a));
    return TCL_OK;
}

static int
RestoreCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *rec;
    Tcl_Size len;
    ao_status st;
    ACCOUNT_CMD(3, "handle record");
    rec = atcl_bytes(interp, objv[2], &len);
    if (rec == NULL) return TCL_ERROR;
    st = ao_account_restore(a, rec, (size_t) len);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
RestoreFinishCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_status st;
    ACCOUNT_CMD(2, "handle");
    st = ao_account_restore_finish(a);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
CloseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    atcl_handles *hs = handles(interp);
    ao_account *a;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (atcl_handle_get(interp, hs, objv[1], PKG) == NULL) return TCL_ERROR;
    a = (ao_account *) atcl_handle_take(hs, objv[1]);
    ao_account_free(a);
    return TCL_OK;
}

static int
JidCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ACCOUNT_CMD(2, "handle");
    Tcl_SetObjResult(interp, text(ao_account_jid(a)));
    return TCL_OK;
}

static int
DeviceIdCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ACCOUNT_CMD(2, "handle");
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) ao_account_device_id(a)));
    return TCL_OK;
}

static int
FingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    char fp[AO_FINGERPRINT_LEN + 1];
    ao_status st;
    ACCOUNT_CMD(2, "handle");
    st = ao_account_fingerprint(a, fp, sizeof fp);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, text(fp));
    return TCL_OK;
}

/* sign H DATA -> 64 signature bytes: XEP-0384's Sig(IK, DATA) with this
 * device's identity key, what a :2 device list's labelsig is made of. */
static int
SignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    unsigned char *data;
    Tcl_Size len;
    uint8_t sig[AO_SIGNATURE_LEN];
    ao_status st;
    ACCOUNT_CMD(3, "handle data");
    data = Tcl_GetBytesFromObj(interp, objv[2], &len);
    if (data == NULL) return TCL_ERROR;
    st = ao_account_sign(a, data, (size_t) len, sig);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(sig, AO_SIGNATURE_LEN));
    return TCL_OK;
}

/* verify_device_label H JID DEVICE LABEL SIG -> ok | bad | unknown: whether
 * SIG is Sig(IK, LABEL) by the identity key on record for that device;
 * unknown when no key is on record yet (fetch the bundle, ask again). */
static int
VerifyDeviceLabelCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    unsigned char *label, *sig;
    Tcl_Size label_len, sig_len;
    ao_status st;
    ACCOUNT_CMD(6, "handle jid device label sig");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    label = Tcl_GetBytesFromObj(interp, objv[4], &label_len);
    if (label == NULL) return TCL_ERROR;
    sig = Tcl_GetBytesFromObj(interp, objv[5], &sig_len);
    if (sig == NULL) return TCL_ERROR;
    st = ao_account_verify_device_label(a, Tcl_GetString(objv[2]), dev,
                                        label, (size_t) label_len, sig, (size_t) sig_len);
    switch (st) {
    case AO_OK:           Tcl_SetObjResult(interp, text("ok")); return TCL_OK;
    case AO_E_CRYPTO:
    case AO_E_PARSE:      Tcl_SetObjResult(interp, text("bad")); return TCL_OK;
    case AO_E_NO_SESSION: Tcl_SetObjResult(interp, text("unknown")); return TCL_OK;
    default:              return fail(interp, st);
    }
}

static int
PendingCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *l;
    size_t i, n;
    ACCOUNT_CMD(2, "handle");
    l = Tcl_NewListObj(0, NULL);
    n = ao_account_pending_count(a);
    for (i = 0; i < n; i++) {
        const ao_record *r = ao_account_pending_at(a, i);
        Tcl_Obj *e = Tcl_NewListObj(0, NULL);
        if (r == NULL) continue;
        if (r->deleted) {
            Tcl_ListObjAppendElement(NULL, e, text("delete"));
            Tcl_ListObjAppendElement(NULL, e, text(r->key));
        } else {
            Tcl_ListObjAppendElement(NULL, e, text("put"));
            Tcl_ListObjAppendElement(NULL, e, text(r->key));
            Tcl_ListObjAppendElement(NULL, e, atcl_new_bytes(r->value, r->value_len));
        }
        Tcl_ListObjAppendElement(NULL, l, e);
    }
    Tcl_SetObjResult(interp, l);
    return TCL_OK;
}

static int
PendingClearCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ACCOUNT_CMD(2, "handle");
    ao_account_pending_clear(a);
    return TCL_OK;
}

/* ---- trust ----------------------------------------------------------------- */

static int
BlindTrustCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ACCOUNT_CMD(2, "handle");
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(ao_account_blind_trust(a)));
    return TCL_OK;
}

static int
SetBlindTrustCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int on;
    ao_status st;
    ACCOUNT_CMD(3, "handle 0|1");
    if (Tcl_GetBooleanFromObj(interp, objv[2], &on) != TCL_OK) return TCL_ERROR;
    st = ao_account_set_blind_trust(a, on);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
TrustCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    ACCOUNT_CMD(4, "handle jid device");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, text(ao_trust_str(ao_account_trust(a, Tcl_GetString(objv[2]), dev))));
    return TCL_OK;
}

static int
SetTrustCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    ao_trust t;
    ao_status st;
    ACCOUNT_CMD(5, "handle jid device state");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    if (get_trust(interp, objv[4], &t) != TCL_OK) return TCL_ERROR;
    st = ao_account_set_trust(a, Tcl_GetString(objv[2]), dev, t);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
AcceptIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    ao_status st;
    ACCOUNT_CMD(4, "handle jid device");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    st = ao_account_accept_identity(a, Tcl_GetString(objv[2]), dev);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

/* forget_device handle jid device ?profile? */
static int
ForgetDeviceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_account *a;
    uint32_t dev;
    ao_profile p;
    ao_status st;
    (void) cd;
    if (objc != 4 && objc != 5) {
        return atcl_wrong_args(interp, 1, objv, "handle jid device ?profile?");
    }
    a = account(interp, objv[1]);
    if (a == NULL) return TCL_ERROR;
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    if (objc == 5 && get_profile(interp, objv[4], &p) != TCL_OK) return TCL_ERROR;
    st = ao_account_forget_device(a, Tcl_GetString(objv[2]), dev, objc == 5 ? &p : NULL);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
PeerDevicesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_peer_device *devs = NULL;
    size_t n = 0, i;
    ao_status st;
    Tcl_Obj *l;
    ACCOUNT_CMD(3, "handle jid");
    st = ao_account_peer_devices(a, Tcl_GetString(objv[2]), &devs, &n);
    if (st != AO_OK) return fail(interp, st);
    l = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        Tcl_Obj *d = Tcl_NewDictObj();
        dict_put(d, "device",          Tcl_NewWideIntObj((Tcl_WideInt) devs[i].device));
        dict_put(d, "trust",           text(ao_trust_str(devs[i].trust)));
        dict_put(d, "active",          Tcl_NewBooleanObj(devs[i].active));
        dict_put(d, "has_session",     Tcl_NewBooleanObj(devs[i].has_session));
        dict_put(d, "fingerprint",     text(devs[i].fingerprint));
        dict_put(d, "new_fingerprint", text(devs[i].new_fingerprint));
        dict_put(d, "sessions",        profiles_obj(devs[i].sessions));
        dict_put(d, "proven",          profiles_obj(devs[i].proven));
        dict_put(d, "profiles",        profiles_obj(devs[i].profiles));
        dict_put(d, "downgrade",       Tcl_NewBooleanObj(devs[i].downgrade));
        dict_put(d, "first_seen",      Tcl_NewWideIntObj((Tcl_WideInt) devs[i].first_seen));
        dict_put(d, "last_active",     Tcl_NewWideIntObj((Tcl_WideInt) devs[i].last_active));
        Tcl_ListObjAppendElement(NULL, l, d);
    }
    free(devs);
    Tcl_SetObjResult(interp, l);
    return TCL_OK;
}

static int
NoteSeenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int64_t now;
    size_t n = 0;
    ao_status st;
    ACCOUNT_CMD(4, "handle jid now");
    if (get_now(interp, objv[3], &now) != TCL_OK) return TCL_ERROR;
    st = ao_account_note_seen(a, Tcl_GetString(objv[2]), now, &n);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) n));
    return TCL_OK;
}

/* ---- device lists and bundles ---------------------------------------------- */

static int
SetDeviceListCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    uint32_t *ids = NULL;
    size_t n = 0;
    ao_status st;
    ACCOUNT_CMD(5, "handle jid profile devices");
    if (get_profile(interp, objv[3], &p) != TCL_OK) return TCL_ERROR;
    if (get_devices(interp, objv[4], &ids, &n) != TCL_OK) return TCL_ERROR;
    st = ao_account_set_device_list(a, Tcl_GetString(objv[2]), p, ids, n);
    Tcl_Free((char *) ids);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
HasDeviceListCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    ACCOUNT_CMD(4, "handle jid profile");
    if (get_profile(interp, objv[3], &p) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(ao_account_has_device_list(a, Tcl_GetString(objv[2]), p)));
    return TCL_OK;
}

static int
OwnDeviceListCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    ao_device_list l;
    int needs = 0;
    ao_status st;
    Tcl_Obj *d;
    ACCOUNT_CMD(3, "handle profile");
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    memset(&l, 0, sizeof l);
    st = ao_account_own_device_list(a, p, &l, &needs);
    if (st != AO_OK) return fail(interp, st);
    d = Tcl_NewDictObj();
    dict_put(d, "devices", devices_obj(l.devices, l.count));
    dict_put(d, "needs_publish", Tcl_NewBooleanObj(needs));
    ao_device_list_free(&l);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
SetBundleCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    ao_bundle b;
    ao_status st;
    ACCOUNT_CMD(5, "handle jid device bundle");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    if (get_bundle(interp, objv[4], &b) != TCL_OK) return TCL_ERROR;
    st = ao_account_set_bundle(a, Tcl_GetString(objv[2]), dev, &b);
    ao_bundle_free(&b);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
BundleFailedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t dev;
    ao_profile p;
    ao_status st;
    ACCOUNT_CMD(5, "handle jid device profile");
    if (get_device(interp, objv[3], 0, &dev) != TCL_OK) return TCL_ERROR;
    if (get_profile(interp, objv[4], &p) != TCL_OK) return TCL_ERROR;
    st = ao_account_bundle_failed(a, Tcl_GetString(objv[2]), dev, p);
    if (st != AO_OK) return fail(interp, st);
    return TCL_OK;
}

static int
BundleCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    ao_bundle b;
    ao_status st;
    ACCOUNT_CMD(3, "handle profile");
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    memset(&b, 0, sizeof b);
    st = ao_account_bundle(a, p, &b);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, bundle_obj(&b));
    ao_bundle_free(&b);
    return TCL_OK;
}

static int
ClearCacheCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ACCOUNT_CMD(2, "handle");
    ao_account_clear_cache(a);
    return TCL_OK;
}

/* ---- messages -------------------------------------------------------------- */

/* The dict an encrypt result becomes, for `encrypt` and `key_transport_encrypt`
 * alike: the three statuses that are answers, or a raised error. On AO_OK the
 * caller adds what its call alone knows. Frees `r` either way. */
static int
encrypt_result_obj(Tcl_Interp *interp, ao_status st, ao_encrypt_result *r, Tcl_Obj **out)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    if (st == AO_OK || st == AO_E_NOT_READY || st == AO_E_NO_RECIPIENTS) {
        dict_put(d, "downgraded", addresses_obj(r->downgraded, r->downgraded_count));
        dict_put(d, "bundle_changed", Tcl_NewBooleanObj(r->bundle_changed));
    }
    switch (st) {
    case AO_OK:
        dict_put(d, "status", text("ok"));
        dict_put(d, "enc", encrypted_obj(&r->enc));
        dict_put(d, "recipients", addresses_obj(r->recipients, r->recipient_count));
        break;
    case AO_E_NOT_READY: {
        Tcl_Obj *lists = Tcl_NewListObj(0, NULL);
        size_t k;
        for (k = 0; k < r->missing_device_list_count; k++) {
            Tcl_ListObjAppendElement(NULL, lists, text(r->missing_device_lists[k]));
        }
        dict_put(d, "status", text("not_ready"));
        dict_put(d, "missing_bundles", addresses_obj(r->missing_bundles, r->missing_bundle_count));
        dict_put(d, "missing_device_lists", lists);
        break;
    }
    case AO_E_NO_RECIPIENTS:
        dict_put(d, "status", text("no_recipients"));
        break;
    default:
        ao_encrypt_result_free(r);
        Tcl_DecrRefCount(d);
        return fail(interp, st);
    }
    ao_encrypt_result_free(r);
    *out = d;
    return TCL_OK;
}

/* An encrypt's ?flags?: a list of words, `lift_downgrade` the one there is
 * (AO_ENCRYPT_LIFT_DOWNGRADE). */
static int
get_encrypt_flags(Tcl_Interp *interp, Tcl_Obj *obj, unsigned *flags)
{
    Tcl_Size nf, i;
    Tcl_Obj **fv;
    *flags = 0;
    if (Tcl_ListObjGetElements(interp, obj, &nf, &fv) != TCL_OK) return TCL_ERROR;
    for (i = 0; i < nf; i++) {
        if (strcmp(Tcl_GetString(fv[i]), "lift_downgrade") != 0) {
            return fail_arg(interp, "encrypt flags must be lift_downgrade");
        }
        *flags |= AO_ENCRYPT_LIFT_DOWNGRADE;
    }
    return TCL_OK;
}

static int
KeyTransportEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_account *a;
    ao_profile p;
    unsigned flags = 0;
    Tcl_Size n, i;
    Tcl_WideInt keyLen;
    Tcl_Obj **elems;
    const char **jids;
    uint8_t key[32];
    ao_encrypt_result r;
    ao_status st;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 5 && objc != 6) {
        return atcl_wrong_args(interp, 1, objv, "handle profile jids keylen ?flags?");
    }
    a = account(interp, objv[1]);
    if (a == NULL) return TCL_ERROR;
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    /* The flags (AO_ENCRYPT_LIFT_DOWNGRADE, as for encrypt): a host that does
     * not speak :2 sends a file's key legacy to every device. */
    if (objc == 6 && get_encrypt_flags(interp, objv[5], &flags) != TCL_OK) return TCL_ERROR;
    /* The key length first: were it the same Tcl_Obj as the jids, reading
     * it as an integer would free the list elements the JID pointers point
     * into. The list conversion after it frees only the integer. */
    if (Tcl_GetWideIntFromObj(interp, objv[4], &keyLen) != TCL_OK) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) {
        Tcl_SetObjResult(interp, text("keylen must be 16 or 32"));
        Tcl_SetErrorCode(interp, "ATCL", "tackyomemo", "1", "ARG", NULL);
        return TCL_ERROR;
    }
    if (Tcl_ListObjGetElements(interp, objv[3], &n, &elems) != TCL_OK) return TCL_ERROR;
    jids = (const char **) Tcl_Alloc((size_t) (n ? n : 1) * sizeof *jids);
    for (i = 0; i < n; i++) jids[i] = Tcl_GetString(elems[i]);

    memset(&r, 0, sizeof r);
    st = ao_account_key_transport_flags(a, p, jids, (size_t) n, key, (size_t) keyLen, flags, &r);
    Tcl_Free((char *) jids);
    if (st == AO_OK) {
        /* Taken before the result is freed: the IV lives in the element. */
        Tcl_Obj *ivObj = atcl_new_bytes(r.enc.iv, r.enc.iv_len);
        Tcl_IncrRefCount(ivObj);
        if (encrypt_result_obj(interp, st, &r, &d) != TCL_OK) {
            Tcl_DecrRefCount(ivObj);
            return TCL_ERROR;
        }
        dict_put(d, "key", atcl_new_bytes(key, (size_t) keyLen));
        dict_put(d, "iv", ivObj);
        Tcl_DecrRefCount(ivObj);
        memset(key, 0, sizeof key);
    } else if (encrypt_result_obj(interp, st, &r, &d) != TCL_OK) {
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* An encrypt call's JID list and plaintexts as C wants them: `jids` points
 * into the list's elements, `pt` into each plaintext's bytes. A plaintext may
 * be the very Tcl_Obj the JIDs came in (`encrypt $H legacy $x $x`): its list
 * rep holds the elements the JID pointers point into, and turning it into a
 * byte array would free them. Each plaintext is then read from a copy of its
 * own, which `held` keeps until release_args. */
struct encrypt_args {
    const char **jids;
    Tcl_Size n;
    Tcl_Obj *held[2];
    const unsigned char *pt[2];
    Tcl_Size len[2];
};

static void
release_args(struct encrypt_args *e)
{
    int i;
    for (i = 0; i < 2; i++) {
        if (e->held[i] != NULL) Tcl_DecrRefCount(e->held[i]);
    }
    if (e->jids != NULL) Tcl_Free((char *) e->jids);
    memset(e, 0, sizeof *e);
}

static int
get_encrypt_args(Tcl_Interp *interp, Tcl_Obj *jidsObj, Tcl_Obj *const *pts, int npt,
                 struct encrypt_args *e)
{
    Tcl_Obj **elems;
    Tcl_Size i;
    int k;
    memset(e, 0, sizeof *e);
    for (k = 0; k < npt; k++) {
        e->held[k] = pts[k] == jidsObj ? Tcl_DuplicateObj(pts[k]) : pts[k];
        Tcl_IncrRefCount(e->held[k]);
    }
    if (Tcl_ListObjGetElements(interp, jidsObj, &e->n, &elems) != TCL_OK) {
        release_args(e);
        return TCL_ERROR;
    }
    for (k = 0; k < npt; k++) {
        e->pt[k] = atcl_bytes(interp, e->held[k], &e->len[k]);
        if (e->pt[k] == NULL) { release_args(e); return TCL_ERROR; }
    }
    e->jids = (const char **) Tcl_Alloc((size_t) (e->n ? e->n : 1) * sizeof *e->jids);
    for (i = 0; i < e->n; i++) e->jids[i] = Tcl_GetString(elems[i]);
    return TCL_OK;
}

static int
EncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_account *a;
    ao_profile p;
    unsigned flags = 0;
    struct encrypt_args e;
    ao_encrypt_result r;
    ao_status st;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 5 && objc != 6) {
        return atcl_wrong_args(interp, 1, objv, "handle profile jids plaintext ?flags?");
    }
    a = account(interp, objv[1]);
    if (a == NULL) return TCL_ERROR;
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    /* The flags (AO_ENCRYPT_LIFT_DOWNGRADE, a room that goes out legacy, or
     * a host that does not speak :2). */
    if (objc == 6 && get_encrypt_flags(interp, objv[5], &flags) != TCL_OK) return TCL_ERROR;
    if (get_encrypt_args(interp, objv[3], &objv[4], 1, &e) != TCL_OK) return TCL_ERROR;

    memset(&r, 0, sizeof r);
    st = ao_account_encrypt_flags(a, p, e.jids, (size_t) e.n, e.pt[0], (size_t) e.len[0],
                                  flags, &r);
    release_args(&e);
    if (encrypt_result_obj(interp, st, &r, &d) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* The not-ready lists of one half of a double envelope, each entry tagged
 * with its profile: {jid dev profile} and {jid profile}. */
static void
append_missing(Tcl_Obj *bundles, Tcl_Obj *lists, const ao_encrypt_result *r, ao_profile p)
{
    size_t k;
    for (k = 0; k < r->missing_bundle_count; k++) {
        Tcl_Obj *e = Tcl_NewListObj(0, NULL);
        Tcl_ListObjAppendElement(NULL, e, text(r->missing_bundles[k].jid));
        Tcl_ListObjAppendElement(NULL, e, Tcl_NewWideIntObj(r->missing_bundles[k].device));
        Tcl_ListObjAppendElement(NULL, e, text(profile_name(p)));
        Tcl_ListObjAppendElement(NULL, bundles, e);
    }
    for (k = 0; k < r->missing_device_list_count; k++) {
        Tcl_Obj *e = Tcl_NewListObj(0, NULL);
        Tcl_ListObjAppendElement(NULL, e, text(r->missing_device_lists[k]));
        Tcl_ListObjAppendElement(NULL, e, text(profile_name(p)));
        Tcl_ListObjAppendElement(NULL, lists, e);
    }
}

/* One half of a double envelope that goes out: {enc E recipients L}, or an
 * empty dict for a half with no device. */
static Tcl_Obj *
half_obj(const ao_encrypt_result *r)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    if (r->enc.key_count) {
        dict_put(d, "enc", encrypted_obj(&r->enc));
        dict_put(d, "recipients", addresses_obj(r->recipients, r->recipient_count));
    }
    return d;
}

static int
EncryptDualCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    struct encrypt_args e;
    ao_encrypt_result v2, legacy;
    ao_status st;
    Tcl_Obj *d;
    ACCOUNT_CMD(5, "handle jids v2plaintext legacyplaintext");
    if (get_encrypt_args(interp, objv[2], &objv[3], 2, &e) != TCL_OK) return TCL_ERROR;
    st = ao_account_encrypt_dual(a, e.jids, (size_t) e.n, e.pt[0], (size_t) e.len[0],
                                 e.pt[1], (size_t) e.len[1], &v2, &legacy);
    release_args(&e);
    if (st != AO_OK && st != AO_E_NOT_READY && st != AO_E_NO_RECIPIENTS) {
        ao_encrypt_result_free(&v2);
        ao_encrypt_result_free(&legacy);
        return fail(interp, st);
    }
    d = Tcl_NewDictObj();
    dict_put(d, "downgraded", addresses_obj(legacy.downgraded, legacy.downgraded_count));
    dict_put(d, "bundle_changed", Tcl_NewBooleanObj(v2.bundle_changed || legacy.bundle_changed));
    if (st == AO_OK) {
        dict_put(d, "status", text("ok"));
        dict_put(d, "v2", half_obj(&v2));
        dict_put(d, "legacy", half_obj(&legacy));
    } else if (st == AO_E_NOT_READY) {
        Tcl_Obj *bundles = Tcl_NewListObj(0, NULL), *lists = Tcl_NewListObj(0, NULL);
        append_missing(bundles, lists, &v2, AO_PROFILE_V2);
        append_missing(bundles, lists, &legacy, AO_PROFILE_LEGACY);
        dict_put(d, "status", text("not_ready"));
        dict_put(d, "missing_bundles", bundles);
        dict_put(d, "missing_device_lists", lists);
    } else {
        dict_put(d, "status", text("no_recipients"));
    }
    ao_encrypt_result_free(&v2);
    ao_encrypt_result_free(&legacy);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
DecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_encrypted e;
    ao_decrypt_result r;
    ao_status st;
    const char *status;
    Tcl_Obj *d;
    int64_t when = 0;
    ao_account *a;
    (void) cd;
    if (objc != 4 && objc != 5)
        return atcl_wrong_args(interp, 1, objv, "handle sender encrypted ?when?");
    a = account(interp, objv[1]);
    if (a == NULL) return TCL_ERROR;
    if (objc == 5 && get_now(interp, objv[4], &when) != TCL_OK) return TCL_ERROR;
    if (get_encrypted(interp, objv[3], &e) != TCL_OK) return TCL_ERROR;
    memset(&r, 0, sizeof r);
    st = ao_account_decrypt_at(a, Tcl_GetString(objv[2]), &e, when, (int64_t) time(NULL), &r);
    ao_encrypted_free(&e);
    switch (st) {
    case AO_OK:            status = "ok"; break;
    case AO_E_NOT_FOR_US:  status = "not_for_us"; break;
    case AO_E_UNTRUSTED:   status = "untrusted"; break;
    case AO_E_DUPLICATE:   status = "duplicate"; break;
    case AO_E_NO_SESSION:  status = "no_session"; break;
    case AO_E_CRYPTO:      status = "crypto"; break;
    case AO_E_PAYLOAD:     status = "payload"; break;
    default:
        ao_decrypt_result_free(&r);
        return fail(interp, st);
    }
    d = Tcl_NewDictObj();
    dict_put(d, "status",              text(status));
    dict_put(d, "profile",             text(profile_name(r.profile)));
    dict_put(d, "sender_device",       Tcl_NewWideIntObj((Tcl_WideInt) r.sender_device));
    dict_put(d, "sender_trust",        text(ao_trust_str(r.sender_trust)));
    dict_put(d, "trust_changed",       Tcl_NewBooleanObj(r.trust_changed));
    dict_put(d, "is_key_transport",    Tcl_NewBooleanObj(r.is_key_transport));
    dict_put(d, "session_established", Tcl_NewBooleanObj(r.session_established));
    dict_put(d, "bundle_changed",      Tcl_NewBooleanObj(r.bundle_changed));
    dict_put(d, "heartbeat_due",       Tcl_NewBooleanObj(r.heartbeat_due));
    dict_put(d, "ack_due",             Tcl_NewBooleanObj(r.ack_due));
    dict_put(d, "sender_fingerprint",  text(r.sender_fingerprint));
    dict_put(d, "plaintext", atcl_new_bytes(r.plaintext ? r.plaintext : (const uint8_t *) "",
                                            r.plaintext ? r.plaintext_len : 0));
    /* A key transport's plaintext is the key it moved; named so a JET reader
     * does not have to know that. Empty for a message with a body. */
    dict_put(d, "key", atcl_new_bytes((r.is_key_transport && r.plaintext) ? r.plaintext
                                                                        : (const uint8_t *) "",
                                      (r.is_key_transport && r.plaintext) ? r.plaintext_len : 0));
    ao_decrypt_result_free(&r);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
HealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    uint32_t dev;
    int64_t now;
    ao_encrypted e;
    ao_status st;
    Tcl_Obj *d;
    ACCOUNT_CMD(6, "handle profile jid device now");
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    if (get_device(interp, objv[4], 0, &dev) != TCL_OK) return TCL_ERROR;
    if (get_now(interp, objv[5], &now) != TCL_OK) return TCL_ERROR;
    st = ao_account_heal(a, p, Tcl_GetString(objv[3]), dev, now, &e);
    d = Tcl_NewDictObj();
    switch (st) {
    case AO_OK:
        dict_put(d, "status", text("ok"));
        dict_put(d, "enc", encrypted_obj(&e));
        break;
    case AO_E_NOT_READY: dict_put(d, "status", text("not_ready")); break;
    case AO_E_THROTTLED: dict_put(d, "status", text("throttled")); break;
    case AO_E_UNTRUSTED: dict_put(d, "status", text("untrusted")); break;
    default:
        ao_encrypted_free(&e);
        Tcl_DecrRefCount(d);
        return fail(interp, st);
    }
    ao_encrypted_free(&e);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
HeartbeatCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    ao_profile p;
    uint32_t dev;
    ao_encrypted e;
    ao_status st;
    Tcl_Obj *d;
    ACCOUNT_CMD(5, "handle profile jid device");
    if (get_profile(interp, objv[2], &p) != TCL_OK) return TCL_ERROR;
    if (get_device(interp, objv[4], 0, &dev) != TCL_OK) return TCL_ERROR;
    st = ao_account_heartbeat(a, p, Tcl_GetString(objv[3]), dev, &e);
    d = Tcl_NewDictObj();
    switch (st) {
    case AO_OK:
        dict_put(d, "status", text("ok"));
        dict_put(d, "enc", encrypted_obj(&e));
        break;
    case AO_E_NO_SESSION: dict_put(d, "status", text("no_session")); break;
    default:
        ao_encrypted_free(&e);
        Tcl_DecrRefCount(d);
        return fail(interp, st);
    }
    ao_encrypted_free(&e);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
MaintainCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int64_t now;
    int changed = 0;
    ao_status st;
    ACCOUNT_CMD(3, "handle now");
    if (get_now(interp, objv[2], &now) != TCL_OK) return TCL_ERROR;
    st = ao_account_maintain(a, now, &changed);
    if (st != AO_OK) return fail(interp, st);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(changed));
    return TCL_OK;
}

/* ---- init ------------------------------------------------------------------ */

#ifdef _WIN32
#define AOMEMO_EXPORT __declspec(dllexport)
#else
#define AOMEMO_EXPORT __attribute__((visibility("default")))
#endif

AOMEMO_EXPORT int
Tackyomemo_Init(Tcl_Interp *interp)
{
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } cmds[] = {
        { "random",                 RandomCmd },
        { "media_encrypt",          MediaEncryptCmd },
        { "media_encrypt_with",     MediaEncryptWithCmd },
        { "media_decrypt",          MediaDecryptCmd },
        { "sha256",                 Sha256Cmd },
        { "profile_namespace",      ProfileNamespaceCmd },
        { "profile_from_namespace", ProfileFromNamespaceCmd },
        { "devices_node",           DevicesNodeCmd },
        { "bundles_node",           BundlesNodeCmd },
        { "new",                    NewCmd },
        { "open",                   OpenCmd },
        { "restore",                RestoreCmd },
        { "restore_finish",         RestoreFinishCmd },
        { "close",                  CloseCmd },
        { "jid",                    JidCmd },
        { "device_id",              DeviceIdCmd },
        { "fingerprint",            FingerprintCmd },
        { "sign",                   SignCmd },
        { "verify_device_label",    VerifyDeviceLabelCmd },
        { "pending",                PendingCmd },
        { "pending_clear",          PendingClearCmd },
        { "blind_trust",            BlindTrustCmd },
        { "set_blind_trust",        SetBlindTrustCmd },
        { "trust",                  TrustCmd },
        { "set_trust",              SetTrustCmd },
        { "accept_identity",        AcceptIdentityCmd },
        { "forget_device",          ForgetDeviceCmd },
        { "peer_devices",           PeerDevicesCmd },
        { "note_seen",              NoteSeenCmd },
        { "set_device_list",        SetDeviceListCmd },
        { "has_device_list",        HasDeviceListCmd },
        { "own_device_list",        OwnDeviceListCmd },
        { "set_bundle",             SetBundleCmd },
        { "bundle_failed",          BundleFailedCmd },
        { "bundle",                 BundleCmd },
        { "clear_cache",            ClearCacheCmd },
        { "encrypt",                EncryptCmd },
        { "encrypt_dual",           EncryptDualCmd },
        { "key_transport_encrypt",  KeyTransportEncryptCmd },
        { "decrypt",                DecryptCmd },
        { "heal",                   HealCmd },
        { "heartbeat",              HeartbeatCmd },
        { "maintain",               MaintainCmd },
    };
    size_t i;
    char name[64];

    if (Tcl_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
    for (i = 0; i < sizeof cmds / sizeof cmds[0]; i++) {
        snprintf(name, sizeof name, "::tacky::omemo::%s", cmds[i].name);
        Tcl_CreateObjCommand2(interp, name, cmds[i].proc, NULL, NULL);
    }
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
