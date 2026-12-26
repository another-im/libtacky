/*
 * olm.c - the `tackyolm` Tcl 9 extension, the package `tacky::olm`: Olm and
 * Megolm (Matrix's end-to-end encryption) of tacky-olm through its C ABI
 * (tacky_olm.h), one command per function.
 *
 *   tacky::olm account new | from_bytes BYTES                       -> ACCOUNT
 *   tacky::olm account to_bytes ACCOUNT                             -> BYTES
 *   tacky::olm account free ACCOUNT
 *   tacky::olm account identity ACCOUNT          -> {curve25519 B64 ed25519 B64}
 *   tacky::olm account sign ACCOUNT BYTES                          -> B64
 *   tacky::olm account generate_one_time_keys ACCOUNT N
 *   tacky::olm account one_time_keys ACCOUNT                 -> {ID B64 ...}
 *   tacky::olm account max_one_time_keys ACCOUNT                   -> N
 *   tacky::olm account generate_fallback_key ACCOUNT
 *   tacky::olm account fallback_key ACCOUNT                  -> {ID B64} or {}
 *   tacky::olm account forget_fallback_key ACCOUNT
 *   tacky::olm account mark_published ACCOUNT
 *   tacky::olm session outbound ACCOUNT THEIR_IDENTITY THEIR_OTK  -> SESSION
 *   tacky::olm session inbound ACCOUNT THEIR_IDENTITY BODY
 *                                      -> {session SESSION plaintext BYTES}
 *   tacky::olm session id SESSION                                  -> B64
 *   tacky::olm session encrypt SESSION BYTES         -> {type 0|1 body B64}
 *   tacky::olm session decrypt SESSION TYPE BODY                   -> BYTES
 *   tacky::olm session has_received SESSION                        -> 0|1
 *   tacky::olm session to_bytes SESSION | from_bytes BYTES | free SESSION
 *   tacky::olm group new                                           -> GROUP
 *   tacky::olm group id | session_key | index GROUP
 *   tacky::olm group encrypt GROUP BYTES                           -> B64
 *   tacky::olm group to_bytes GROUP | from_bytes BYTES | free GROUP
 *   tacky::olm inbound new SESSION_KEY | import EXPORTED           -> INBOUND
 *   tacky::olm inbound id | first_index INBOUND
 *   tacky::olm inbound decrypt INBOUND CIPHERTEXT  -> {plaintext BYTES index N}
 *   tacky::olm inbound export INBOUND INDEX                        -> B64
 *   tacky::olm inbound to_bytes INBOUND | from_bytes BYTES | free INBOUND
 *   tacky::olm verify ED25519 BYTES SIGNATURE         -> 1, or raises CRYPTO
 *   tacky::olm sas new                                             -> SAS
 *   tacky::olm sas public_key SAS                                  -> B64
 *   tacky::olm sas establish SAS THEIR_KEY
 *   tacky::olm sas bytes SAS INFO                                  -> 6 bytes
 *   tacky::olm sas mac SAS INPUT INFO                              -> B64
 *   tacky::olm sas verify_mac SAS INPUT INFO MAC      -> 1, or raises CRYPTO
 *   tacky::olm sas free SAS
 *   tacky::olm keypair new | from_seed SEED                        -> KEYPAIR
 *   tacky::olm keypair public KEYPAIR                              -> B64
 *   tacky::olm keypair sign KEYPAIR BYTES                          -> B64
 *   tacky::olm keypair free KEYPAIR
 *   tacky::olm backup new                                          -> SECRET
 *   tacky::olm backup public SECRET                                -> B64
 *   tacky::olm backup encrypt PUBLIC BYTES          -> session_data's JSON
 *   tacky::olm backup decrypt SECRET EPHEMERAL MAC CIPHERTEXT      -> BYTES
 *   tacky::olm backup recovery_key SECRET                          -> TEXT
 *   tacky::olm backup recovery_secret TEXT                         -> SECRET
 *
 * B64 is Matrix's unpadded base64, passed and returned as text; BYTES,
 * INFO and INPUT are byte arrays (a caller hands text through `encoding
 * convertto utf-8`); SEED and SECRET (a key backup's private key, since
 * 1.3.0) are 32 bytes. The handles are olmaccountN,
 * olmsessionN, olmgroupN, olminboundN, olmsasN and olmkeypairN, freed by
 * their `free` or with the interpreter. The contract, what changes a handle
 * and when to persist it, is the header's and README.md's here; everything
 * Matrix means above the ratchets is tacky/xmpp/encryption/olm/olm-protocol.tcl's.
 *
 * Errors raise with -errorcode {TACKY tacky::olm STATUS OLM NAME}, the ABI's
 * negative status and its TACKY_OLM_E_* name without the prefix (RANDOM,
 * ENCODING, CRYPTO, STATE, NULL, LENGTH, INTERNAL; OTHER for a status this
 * file does not know), and {TACKY tacky::olm 1 ARG} for an argument the
 * glue refuses before the ABI sees it (a handle this interpreter does not
 * have, a seed or backup key of another length, a count or index out of range).
 *
 * A result of a length only the ABI knows is fetched by the header's probe:
 * asked into `room` first, and on TACKY_OLM_E_LENGTH again into the size the
 * ABI reported. The ABI promises a refused call changed nothing, so a decrypt
 * or encrypt that did not fit is simply asked again; the first room is the
 * bound the input sets where there is one, so a step normally runs once.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "tacky_olm.h"

#define PKG "tacky::olm"
#define PKG_VERSION "0.1"

#define KEY_B64 43
#define SIG_B64 86

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_OLM_E_RANDOM:   return "RANDOM";
    case TACKY_OLM_E_ENCODING: return "ENCODING";
    case TACKY_OLM_E_CRYPTO:   return "CRYPTO";
    case TACKY_OLM_E_STATE:    return "STATE";
    case TACKY_OLM_E_NULL:     return "NULL";
    case TACKY_OLM_E_LENGTH:   return "LENGTH";
    case TACKY_OLM_E_INTERNAL: return "INTERNAL";
    default:                   return "OTHER";
    }
}

/* The ABI has no message of its own; the header's words for each status. */
static const char *
code_text(int rc)
{
    switch (rc) {
    case TACKY_OLM_E_RANDOM:   return "the operating system gave no random bytes";
    case TACKY_OLM_E_ENCODING: return "not the key, message or pickle it claims to be";
    case TACKY_OLM_E_CRYPTO:   return "a MAC, signature or key agreement did not verify";
    case TACKY_OLM_E_STATE:    return "the state does not allow it (a spent key, an unknown index, a step out of order)";
    case TACKY_OLM_E_NULL:     return "a NULL where Olm wanted a pointer";
    case TACKY_OLM_E_LENGTH:   return "a result larger than its buffer";
    case TACKY_OLM_E_INTERNAL: return "an internal failure of Olm";
    default:                   return "a status the binding does not know";
    }
}

/* Raise the ABI's status as {TACKY tacky::olm STATUS OLM NAME}, the
 * command's name in front of `text` (the status's own words when NULL). */
static int
fail_text(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc, const char *text)
{
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TACKY", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(PKG, -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewIntObj(rc));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("OLM", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(code_name(rc), -1));
    Tcl_SetObjErrorCode(interp, ec);
    Tcl_SetObjResult(interp, Tcl_ObjPrintf("%s: %s", Tcl_GetString(objv[0]), text ? text : code_text(rc)));
    return TCL_ERROR;
}

static int
fail(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc)
{
    return fail_text(interp, objv, rc, NULL);
}

/* An argument refused before the ABI sees it: {TACKY tacky::olm 1 ARG}. */
static int
bad_arg(Tcl_Interp *interp, const char *what)
{
    Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(what, -1));
    return TCL_ERROR;
}

/* ---- handles ------------------------------------------------------------- */

static void account_close(void *p) { tacky_olm_account_free((tacky_olm_account_t *) p); }
static void session_close(void *p) { tacky_olm_session_free((tacky_olm_session_t *) p); }
static void group_close(void *p)   { tacky_olm_group_free((tacky_olm_group_t *) p); }
static void inbound_close(void *p) { tacky_olm_inbound_free((tacky_olm_inbound_t *) p); }
static void sas_close(void *p)     { tacky_olm_sas_free((tacky_olm_sas_t *) p); }
static void keypair_close(void *p) { tacky_olm_keypair_free((tacky_olm_keypair_t *) p); }

/* One handle table per kind, each its own assoc key and name prefix. */
typedef struct {
    const char *assoc, *prefix, *what;
    atcl_closer *closer;
} kind_t;

static const kind_t ACCOUNT = {PKG "_account", "olmaccount", "account", account_close};
static const kind_t SESSION = {PKG "_session", "olmsession", "session", session_close};
static const kind_t GROUP   = {PKG "_group",   "olmgroup",   "group",   group_close};
static const kind_t INBOUND = {PKG "_inbound", "olminbound", "inbound", inbound_close};
static const kind_t SAS     = {PKG "_sas",     "olmsas",     "sas",     sas_close};
static const kind_t KEYPAIR = {PKG "_keypair", "olmkeypair", "keypair", keypair_close};

static atcl_handles *
table(Tcl_Interp *interp, const kind_t *k)
{
    return atcl_handles_get(interp, k->assoc, k->prefix, k->closer);
}

/* The pointer a handle names; NULL with ARG raised when this interpreter has
 * no such handle of this kind. */
static void *
handle_arg(Tcl_Interp *interp, const kind_t *k, Tcl_Obj *name)
{
    Tcl_HashEntry *e = Tcl_FindHashEntry(&table(interp, k)->table, Tcl_GetString(name));
    if (e == NULL) {
        Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("no such %s %s handle: %s", PKG, k->what, Tcl_GetString(name)));
        return NULL;
    }
    return Tcl_GetHashValue(e);
}

static Tcl_Obj *
handle_new(Tcl_Interp *interp, const kind_t *k, void *p)
{
    return atcl_handle_new(table(interp, k), p);
}

/* `<kind> free H`: the handle forgotten and freed. */
static int
free_handle(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], const kind_t *k)
{
    void *p;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, k->what);
    if ((p = handle_arg(interp, k, objv[1])) == NULL) return TCL_ERROR;
    atcl_handle_take(table(interp, k), objv[1]);
    k->closer(p);
    return TCL_OK;
}

/* ---- values in and out --------------------------------------------------- */

/* Zero a secret the C stack held, through a volatile pointer, so the stores
 * are not dropped as dead before the function returns. */
static void
wipe(void *p, size_t n)
{
    volatile unsigned char *v = (volatile unsigned char *) p;
    while (n-- > 0) *v++ = 0;
}

/* An empty byte array of `len` bytes for a result to be written into; the
 * buffer is returned, the value left in *objp (refcount 0). */
static unsigned char *
room(Tcl_Obj **objp, size_t len)
{
    if (*objp == NULL) *objp = Tcl_NewByteArrayObj(NULL, 0);
    return Tcl_SetByteArrayLength(*objp, (Tcl_Size) len);
}

/* A fetched result cut to the length written. */
static Tcl_Obj *
fetched(Tcl_Obj *obj, size_t len)
{
    Tcl_SetByteArrayLength(obj, (Tcl_Size) len);
    return obj;
}

/* A fetched result that is base64 text: a string value of it. */
static Tcl_Obj *
fetched_text(Tcl_Obj *obj, size_t len)
{
    Tcl_Size n;
    const unsigned char *p = Tcl_GetBytesFromObj(NULL, obj, &n);
    Tcl_Obj *text = Tcl_NewStringObj((const char *) p, (Tcl_Size) len);
    Tcl_BounceRefCount(obj);
    return text;
}

/* Raise the ABI's status, dropping the result that was being fetched. */
static int
fail_fetch(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc, Tcl_Obj *obj)
{
    if (obj != NULL) Tcl_BounceRefCount(obj);
    return fail(interp, objv, rc);
}

/* A probe-and-fetch: `CALL` uses `out_`, `cap_` and `&LEN`; it is made into
 * GUESS bytes, and on TACKY_OLM_E_LENGTH again into the reported length. */
#define FETCH(RC, OBJ, LEN, GUESS, CALL)                          \
    do {                                                          \
        size_t cap_ = (GUESS);                                    \
        unsigned char *out_ = cap_ ? room(&(OBJ), cap_) : NULL;   \
        (RC) = (CALL);                                            \
        if ((RC) == TACKY_OLM_E_LENGTH) {                         \
            cap_ = (LEN);                                         \
            out_ = room(&(OBJ), cap_);                            \
            (RC) = (CALL);                                        \
        }                                                         \
        if ((RC) == 0 && (OBJ) == NULL) (void) room(&(OBJ), 0);   \
    } while (0)

/* A base64 argument as the C string the ABI takes. */
static const char *
b64_arg(Tcl_Obj *obj)
{
    return Tcl_GetString(obj);
}

/* A fixed-size base64 result: exactly `n` chars, no NUL. */
static Tcl_Obj *
fixed_text(const char *p, size_t n)
{
    return atcl_new_text(p, n);
}

static Tcl_Obj *
pair_dict(const char *k1, Tcl_Obj *v1, const char *k2, Tcl_Obj *v2)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(k1, -1), v1);
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(k2, -1), v2);
    return d;
}

/* The base64 length of `n` bytes of plaintext once sealed, with room for the
 * Olm or Megolm framing (a pre-key message's keys, the MAC, a signature). */
static size_t
sealed_guess(size_t n)
{
    return ((n + 16 + 256) * 4) / 3 + 4;
}

/* The bytes a base64 body of `n` characters decodes to at most: what any
 * plaintext inside it is bounded by. */
static size_t
opened_guess(size_t n)
{
    return (n * 3) / 4 + 3;
}

/* ---- the account --------------------------------------------------------- */

/* tacky::olm account new -> ACCOUNT */
static int
AccountNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a = NULL;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if ((rc = tacky_olm_account_new(&a)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &ACCOUNT, a));
    return TCL_OK;
}

/* tacky::olm account from_bytes BYTES -> ACCOUNT */
static int
AccountFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a = NULL;
    const unsigned char *p;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((p = atcl_bytes(interp, objv[1], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_account_from_bytes(p, (size_t) n, &a)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &ACCOUNT, a));
    return TCL_OK;
}

/* tacky::olm account to_bytes ACCOUNT -> BYTES */
static int
AccountToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "account");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, tacky_olm_account_to_bytes(a, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

static int
AccountFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &ACCOUNT);
}

/* tacky::olm account identity ACCOUNT -> {curve25519 B64 ed25519 B64} */
static int
AccountIdentityCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    char curve[KEY_B64], ed[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "account");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_account_curve25519(a, curve)) != 0 || (rc = tacky_olm_account_ed25519(a, ed)) != 0) {
        return fail(interp, objv, rc);
    }
    Tcl_SetObjResult(interp, pair_dict("curve25519", fixed_text(curve, KEY_B64), "ed25519", fixed_text(ed, KEY_B64)));
    return TCL_OK;
}

/* tacky::olm account sign ACCOUNT BYTES -> B64 */
static int
AccountSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    const unsigned char *p;
    Tcl_Size n;
    char sig[SIG_B64];
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "account bytes");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_account_sign(a, p, (size_t) n, sig)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(sig, SIG_B64));
    return TCL_OK;
}

/* tacky::olm account generate_one_time_keys ACCOUNT N */
static int
AccountGenerateOtksCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    Tcl_WideInt count;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "account count");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &count) != TCL_OK) return TCL_ERROR;
    if (count < 0 || count > 1000) return bad_arg(interp, "a count of one-time keys is from 0 to 1000");
    if ((rc = tacky_olm_account_generate_one_time_keys(a, (size_t) count)) != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

/* "<id> <key>\n" lines as a flat {ID B64 ...} list. */
static Tcl_Obj *
key_lines(const unsigned char *p, size_t len)
{
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    size_t i = 0;
    while (i < len) {
        size_t start = i, space = 0;
        while (i < len && p[i] != '\n') {
            if (p[i] == ' ' && space == 0) space = i;
            i++;
        }
        if (space > start) {
            Tcl_ListObjAppendElement(NULL, list, atcl_new_text((const char *) p + start, space - start));
            Tcl_ListObjAppendElement(NULL, list, atcl_new_text((const char *) p + space + 1, i - space - 1));
        }
        i++;
    }
    return list;
}

typedef int (keys_fn)(const tacky_olm_account_t *, uint8_t *, size_t, size_t *);

/* The one-time or the fallback keys, by `fn`. */
static int
account_keys(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], keys_fn *fn)
{
    tacky_olm_account_t *a;
    Tcl_Obj *out = NULL, *list;
    size_t len = 0;
    Tcl_Size n;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "account");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, fn(a, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    list = key_lines(Tcl_GetBytesFromObj(NULL, out, &n), len);
    Tcl_BounceRefCount(out);
    Tcl_SetObjResult(interp, list);
    return TCL_OK;
}

/* tacky::olm account one_time_keys ACCOUNT -> {ID B64 ...} (the unpublished) */
static int
AccountOtksCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return account_keys(interp, objc, objv, tacky_olm_account_one_time_keys);
}

/* tacky::olm account fallback_key ACCOUNT -> {ID B64} or {} */
static int
AccountFallbackKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return account_keys(interp, objc, objv, tacky_olm_account_fallback_key);
}

/* tacky::olm account max_one_time_keys ACCOUNT -> N */
static int
AccountMaxOtksCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "account");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_olm_account_max_one_time_keys(a)));
    return TCL_OK;
}

typedef int (account_step_fn)(tacky_olm_account_t *);

/* A step on the account with no result: generate_fallback_key,
 * forget_fallback_key, mark_published. */
static int
account_step(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], account_step_fn *fn)
{
    tacky_olm_account_t *a;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "account");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = fn(a)) != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

static int
AccountGenerateFallbackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return account_step(interp, objc, objv, tacky_olm_account_generate_fallback_key);
}

static int
AccountForgetFallbackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return account_step(interp, objc, objv, tacky_olm_account_forget_fallback_key);
}

static int
AccountMarkPublishedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return account_step(interp, objc, objv, tacky_olm_account_mark_published);
}

/* ---- Olm sessions -------------------------------------------------------- */

/* tacky::olm session outbound ACCOUNT THEIR_IDENTITY THEIR_OTK -> SESSION */
static int
SessionOutboundCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    tacky_olm_session_t *s = NULL;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "account their_identity their_one_time_key");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_olm_session_outbound(a, b64_arg(objv[2]), b64_arg(objv[3]), &s);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &SESSION, s));
    return TCL_OK;
}

/* tacky::olm session inbound ACCOUNT THEIR_IDENTITY BODY
 *   -> {session SESSION plaintext BYTES}; the account has spent the
 *   one-time key: persist both */
static int
SessionInboundCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_account_t *a;
    tacky_olm_session_t *s = NULL;
    Tcl_Obj *out = NULL;
    const char *body;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "account their_identity body");
    if ((a = handle_arg(interp, &ACCOUNT, objv[1])) == NULL) return TCL_ERROR;
    body = b64_arg(objv[3]);
    FETCH(rc, out, len, opened_guess(strlen(body)),
          tacky_olm_session_inbound(a, b64_arg(objv[2]), body, &s, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, pair_dict("session", handle_new(interp, &SESSION, s), "plaintext", fetched(out, len)));
    return TCL_OK;
}

/* tacky::olm session id SESSION -> B64 */
static int
SessionIdCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s;
    char id[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_session_id(s, id)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(id, KEY_B64));
    return TCL_OK;
}

/* tacky::olm session encrypt SESSION BYTES -> {type 0|1 body B64} */
static int
SessionEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s;
    const unsigned char *p;
    Tcl_Size n;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc, type = 0;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "session bytes");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, sealed_guess((size_t) n),
          tacky_olm_session_encrypt(s, p, (size_t) n, &type, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, pair_dict("type", Tcl_NewIntObj(type), "body", fetched_text(out, len)));
    return TCL_OK;
}

/* tacky::olm session decrypt SESSION TYPE BODY -> BYTES */
static int
SessionDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s;
    Tcl_Obj *out = NULL;
    const char *body;
    size_t len = 0;
    int rc, type;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "session type body");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIntFromObj(interp, objv[2], &type) != TCL_OK) return TCL_ERROR;
    if (type != 0 && type != 1) return bad_arg(interp, "an Olm message type is 0 (pre-key) or 1");
    body = b64_arg(objv[3]);
    FETCH(rc, out, len, opened_guess(strlen(body)), tacky_olm_session_decrypt(s, type, body, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

/* tacky::olm session has_received SESSION -> 0|1 */
static int
SessionHasReceivedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_olm_session_has_received(s)));
    return TCL_OK;
}

static int
SessionToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, tacky_olm_session_to_bytes(s, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

static int
SessionFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_session_t *s = NULL;
    const unsigned char *p;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((p = atcl_bytes(interp, objv[1], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_session_from_bytes(p, (size_t) n, &s)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &SESSION, s));
    return TCL_OK;
}

static int
SessionFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &SESSION);
}

/* ---- Megolm, outbound ---------------------------------------------------- */

static int
GroupNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g = NULL;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if ((rc = tacky_olm_group_new(&g)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &GROUP, g));
    return TCL_OK;
}

static int
GroupIdCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g;
    char id[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "group");
    if ((g = handle_arg(interp, &GROUP, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_group_id(g, id)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(id, KEY_B64));
    return TCL_OK;
}

/* tacky::olm group session_key GROUP -> B64, for m.room_key */
static int
GroupSessionKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "group");
    if ((g = handle_arg(interp, &GROUP, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, tacky_olm_group_session_key(g, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched_text(out, len));
    return TCL_OK;
}

/* tacky::olm group encrypt GROUP BYTES -> B64 */
static int
GroupEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g;
    const unsigned char *p;
    Tcl_Size n;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "group bytes");
    if ((g = handle_arg(interp, &GROUP, objv[1])) == NULL) return TCL_ERROR;
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, sealed_guess((size_t) n), tacky_olm_group_encrypt(g, p, (size_t) n, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched_text(out, len));
    return TCL_OK;
}

/* tacky::olm group index GROUP -> the next message's index */
static int
GroupIndexCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "group");
    if ((g = handle_arg(interp, &GROUP, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_olm_group_index(g)));
    return TCL_OK;
}

static int
GroupToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "group");
    if ((g = handle_arg(interp, &GROUP, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, tacky_olm_group_to_bytes(g, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

static int
GroupFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_group_t *g = NULL;
    const unsigned char *p;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((p = atcl_bytes(interp, objv[1], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_group_from_bytes(p, (size_t) n, &g)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &GROUP, g));
    return TCL_OK;
}

static int
GroupFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &GROUP);
}

/* ---- Megolm, inbound ----------------------------------------------------- */

typedef int (inbound_make_fn)(const char *, tacky_olm_inbound_t **);

/* `inbound new SESSION_KEY` and `inbound import EXPORTED`. */
static int
inbound_make(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], inbound_make_fn *fn, const char *usage)
{
    tacky_olm_inbound_t *i = NULL;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, usage);
    if ((rc = fn(b64_arg(objv[1]), &i)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &INBOUND, i));
    return TCL_OK;
}

static int
InboundNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return inbound_make(interp, objc, objv, tacky_olm_inbound_new, "session_key");
}

static int
InboundImportCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return inbound_make(interp, objc, objv, tacky_olm_inbound_import, "exported_key");
}

static int
InboundIdCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i;
    char id[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "inbound");
    if ((i = handle_arg(interp, &INBOUND, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_inbound_id(i, id)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(id, KEY_B64));
    return TCL_OK;
}

/* tacky::olm inbound decrypt INBOUND CIPHERTEXT -> {plaintext BYTES index N} */
static int
InboundDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i;
    Tcl_Obj *out = NULL;
    const char *ct;
    size_t len = 0;
    uint32_t index = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "inbound ciphertext");
    if ((i = handle_arg(interp, &INBOUND, objv[1])) == NULL) return TCL_ERROR;
    ct = b64_arg(objv[2]);
    FETCH(rc, out, len, opened_guess(strlen(ct)), tacky_olm_inbound_decrypt(i, ct, &index, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, pair_dict("plaintext", fetched(out, len), "index", Tcl_NewWideIntObj((Tcl_WideInt) index)));
    return TCL_OK;
}

/* tacky::olm inbound export INBOUND INDEX -> B64 (an ExportedSessionKey) */
static int
InboundExportCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i;
    Tcl_WideInt index;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "inbound index");
    if ((i = handle_arg(interp, &INBOUND, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &index) != TCL_OK) return TCL_ERROR;
    if (index < 0 || index > UINT32_MAX) return bad_arg(interp, "a Megolm index is from 0 to 2^32-1");
    FETCH(rc, out, len, 0, tacky_olm_inbound_export(i, (uint32_t) index, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched_text(out, len));
    return TCL_OK;
}

static int
InboundFirstIndexCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "inbound");
    if ((i = handle_arg(interp, &INBOUND, objv[1])) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_olm_inbound_first_index(i)));
    return TCL_OK;
}

static int
InboundToBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "inbound");
    if ((i = handle_arg(interp, &INBOUND, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 0, tacky_olm_inbound_to_bytes(i, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

static int
InboundFromBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_inbound_t *i = NULL;
    const unsigned char *p;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "bytes");
    if ((p = atcl_bytes(interp, objv[1], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_inbound_from_bytes(p, (size_t) n, &i)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &INBOUND, i));
    return TCL_OK;
}

static int
InboundFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &INBOUND);
}

/* ---- Ed25519 ------------------------------------------------------------- */

/* tacky::olm verify ED25519 BYTES SIGNATURE -> 1; a signature that does not
 * verify raises {TACKY tacky::olm -3 OLM CRYPTO} "bad signature". */
static int
VerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "ed25519_key bytes signature");
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    rc = tacky_olm_verify(b64_arg(objv[1]), p, (size_t) n, b64_arg(objv[3]));
    if (rc == TACKY_OLM_E_CRYPTO) return fail_text(interp, objv, rc, "bad signature");
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(1));
    return TCL_OK;
}

static int
KeypairNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_keypair_t *k = NULL;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if ((rc = tacky_olm_keypair_new(&k)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &KEYPAIR, k));
    return TCL_OK;
}

/* tacky::olm keypair from_seed SEED (32 bytes) -> KEYPAIR */
static int
KeypairFromSeedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_keypair_t *k = NULL;
    const unsigned char *seed;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "seed");
    if ((seed = atcl_bytes(interp, objv[1], &n)) == NULL) return TCL_ERROR;
    if (n != 32) return bad_arg(interp, "a seed is 32 bytes");
    if ((rc = tacky_olm_keypair_from_seed(seed, &k)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &KEYPAIR, k));
    return TCL_OK;
}

static int
KeypairPublicCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_keypair_t *k;
    char key[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "keypair");
    if ((k = handle_arg(interp, &KEYPAIR, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_keypair_public(k, key)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(key, KEY_B64));
    return TCL_OK;
}

static int
KeypairSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_keypair_t *k;
    const unsigned char *p;
    Tcl_Size n;
    char sig[SIG_B64];
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "keypair bytes");
    if ((k = handle_arg(interp, &KEYPAIR, objv[1])) == NULL) return TCL_ERROR;
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_keypair_sign(k, p, (size_t) n, sig)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(sig, SIG_B64));
    return TCL_OK;
}

static int
KeypairFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &KEYPAIR);
}

/* ---- key backup ---------------------------------------------------------- */

/* A backup private key argument: 32 bytes. */
static const unsigned char *
secret_arg(Tcl_Interp *interp, Tcl_Obj *obj)
{
    Tcl_Size n;
    const unsigned char *p = atcl_bytes(interp, obj, &n);
    if (p == NULL) return NULL;
    if (n != 32) {
        bad_arg(interp, "a backup key is 32 bytes");
        return NULL;
    }
    return p;
}

/* tacky::olm backup new -> SECRET (32 bytes) */
static int
BackupNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint8_t secret[32];
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if ((rc = tacky_olm_backup_new(secret)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(secret, sizeof secret));
    wipe(secret, sizeof secret);
    return TCL_OK;
}

/* tacky::olm backup public SECRET -> B64 */
static int
BackupPublicCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *secret;
    char key[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "secret");
    if ((secret = secret_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_backup_public(secret, key)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(key, KEY_B64));
    return TCL_OK;
}

/* tacky::olm backup encrypt PUBLIC BYTES -> the session_data's JSON text */
static int
BackupEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p;
    Tcl_Size n;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "public bytes");
    if ((p = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, sealed_guess((size_t) n) + 128,
          tacky_olm_backup_encrypt(b64_arg(objv[1]), p, (size_t) n, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched_text(out, len));
    return TCL_OK;
}

/* tacky::olm backup decrypt SECRET EPHEMERAL MAC CIPHERTEXT -> BYTES */
static int
BackupDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *secret;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "secret ephemeral mac ciphertext");
    if ((secret = secret_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, opened_guess((size_t) Tcl_GetCharLength(objv[4])),
          tacky_olm_backup_decrypt(secret, b64_arg(objv[2]), b64_arg(objv[3]), b64_arg(objv[4]), out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched(out, len));
    return TCL_OK;
}

/* tacky::olm backup recovery_key SECRET -> the recovery key's text */
static int
BackupRecoveryKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *secret;
    Tcl_Obj *out = NULL;
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "secret");
    if ((secret = secret_arg(interp, objv[1])) == NULL) return TCL_ERROR;
    FETCH(rc, out, len, 64, tacky_olm_recovery_key_encode(secret, out_, cap_, &len));
    if (rc != 0) return fail_fetch(interp, objv, rc, out);
    Tcl_SetObjResult(interp, fetched_text(out, len));
    return TCL_OK;
}

/* tacky::olm backup recovery_secret TEXT -> SECRET; ENCODING for a typo */
static int
BackupRecoverySecretCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint8_t secret[32];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "text");
    rc = tacky_olm_recovery_key_decode(Tcl_GetString(objv[1]), secret);
    if (rc == TACKY_OLM_E_ENCODING) return fail_text(interp, objv, rc, "not a recovery key");
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(secret, sizeof secret));
    wipe(secret, sizeof secret);
    return TCL_OK;
}

/* ---- SAS ----------------------------------------------------------------- */

static int
SasNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s = NULL;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if ((rc = tacky_olm_sas_new(&s)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, handle_new(interp, &SAS, s));
    return TCL_OK;
}

static int
SasPublicKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s;
    char key[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "sas");
    if ((s = handle_arg(interp, &SAS, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_sas_public_key(s, key)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(key, KEY_B64));
    return TCL_OK;
}

/* tacky::olm sas establish SAS THEIR_KEY: once; a key of small order spends
 * the SAS (CRYPTO, then STATE for everything but public_key) */
static int
SasEstablishCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "sas their_key");
    if ((s = handle_arg(interp, &SAS, objv[1])) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_sas_establish(s, b64_arg(objv[2]))) != 0) return fail(interp, objv, rc);
    Tcl_ResetResult(interp);
    return TCL_OK;
}

/* tacky::olm sas bytes SAS INFO -> 6 bytes */
static int
SasBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s;
    const unsigned char *info;
    Tcl_Size n;
    uint8_t out[6];
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "sas info");
    if ((s = handle_arg(interp, &SAS, objv[1])) == NULL) return TCL_ERROR;
    if ((info = atcl_bytes(interp, objv[2], &n)) == NULL) return TCL_ERROR;
    if ((rc = tacky_olm_sas_bytes(s, info, (size_t) n, out)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    wipe(out, sizeof out);
    return TCL_OK;
}

/* tacky::olm sas mac SAS INPUT INFO -> B64 */
static int
SasMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s;
    const unsigned char *input, *info;
    Tcl_Size n, m;
    char mac[KEY_B64];
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "sas input info");
    if ((s = handle_arg(interp, &SAS, objv[1])) == NULL) return TCL_ERROR;
    if ((input = atcl_bytes(interp, objv[2], &n)) == NULL || (info = atcl_bytes(interp, objv[3], &m)) == NULL) {
        return TCL_ERROR;
    }
    if ((rc = tacky_olm_sas_mac(s, input, (size_t) n, info, (size_t) m, mac)) != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, fixed_text(mac, KEY_B64));
    return TCL_OK;
}

/* tacky::olm sas verify_mac SAS INPUT INFO MAC -> 1; a MAC that does not
 * match raises {TACKY tacky::olm -3 OLM CRYPTO} "bad MAC". */
static int
SasVerifyMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_olm_sas_t *s;
    const unsigned char *input, *info;
    Tcl_Size n, m;
    int rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "sas input info mac");
    if ((s = handle_arg(interp, &SAS, objv[1])) == NULL) return TCL_ERROR;
    if ((input = atcl_bytes(interp, objv[2], &n)) == NULL || (info = atcl_bytes(interp, objv[3], &m)) == NULL) {
        return TCL_ERROR;
    }
    rc = tacky_olm_sas_verify_mac(s, input, (size_t) n, info, (size_t) m, b64_arg(objv[4]));
    if (rc == TACKY_OLM_E_CRYPTO) return fail_text(interp, objv, rc, "bad MAC");
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(1));
    return TCL_OK;
}

static int
SasFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &SAS);
}

#ifdef _WIN32
#define TACKYOLM_EXPORT __declspec(dllexport)
#else
#define TACKYOLM_EXPORT __attribute__((visibility("default")))
#endif

TACKYOLM_EXPORT int
Tackyolm_Init(Tcl_Interp *interp)
{
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } commands[] = {
        {"::tacky::olm::account::new",                    AccountNewCmd},
        {"::tacky::olm::account::from_bytes",             AccountFromBytesCmd},
        {"::tacky::olm::account::to_bytes",               AccountToBytesCmd},
        {"::tacky::olm::account::free",                   AccountFreeCmd},
        {"::tacky::olm::account::identity",               AccountIdentityCmd},
        {"::tacky::olm::account::sign",                   AccountSignCmd},
        {"::tacky::olm::account::generate_one_time_keys", AccountGenerateOtksCmd},
        {"::tacky::olm::account::one_time_keys",          AccountOtksCmd},
        {"::tacky::olm::account::max_one_time_keys",      AccountMaxOtksCmd},
        {"::tacky::olm::account::generate_fallback_key",  AccountGenerateFallbackCmd},
        {"::tacky::olm::account::fallback_key",           AccountFallbackKeyCmd},
        {"::tacky::olm::account::forget_fallback_key",    AccountForgetFallbackCmd},
        {"::tacky::olm::account::mark_published",         AccountMarkPublishedCmd},
        {"::tacky::olm::session::outbound",               SessionOutboundCmd},
        {"::tacky::olm::session::inbound",                SessionInboundCmd},
        {"::tacky::olm::session::id",                     SessionIdCmd},
        {"::tacky::olm::session::encrypt",                SessionEncryptCmd},
        {"::tacky::olm::session::decrypt",                SessionDecryptCmd},
        {"::tacky::olm::session::has_received",           SessionHasReceivedCmd},
        {"::tacky::olm::session::to_bytes",               SessionToBytesCmd},
        {"::tacky::olm::session::from_bytes",             SessionFromBytesCmd},
        {"::tacky::olm::session::free",                   SessionFreeCmd},
        {"::tacky::olm::group::new",                      GroupNewCmd},
        {"::tacky::olm::group::id",                       GroupIdCmd},
        {"::tacky::olm::group::session_key",              GroupSessionKeyCmd},
        {"::tacky::olm::group::encrypt",                  GroupEncryptCmd},
        {"::tacky::olm::group::index",                    GroupIndexCmd},
        {"::tacky::olm::group::to_bytes",                 GroupToBytesCmd},
        {"::tacky::olm::group::from_bytes",               GroupFromBytesCmd},
        {"::tacky::olm::group::free",                     GroupFreeCmd},
        {"::tacky::olm::inbound::new",                    InboundNewCmd},
        {"::tacky::olm::inbound::import",                 InboundImportCmd},
        {"::tacky::olm::inbound::id",                     InboundIdCmd},
        {"::tacky::olm::inbound::decrypt",                InboundDecryptCmd},
        {"::tacky::olm::inbound::export",                 InboundExportCmd},
        {"::tacky::olm::inbound::first_index",            InboundFirstIndexCmd},
        {"::tacky::olm::inbound::to_bytes",               InboundToBytesCmd},
        {"::tacky::olm::inbound::from_bytes",             InboundFromBytesCmd},
        {"::tacky::olm::inbound::free",                   InboundFreeCmd},
        {"::tacky::olm::verify",                          VerifyCmd},
        {"::tacky::olm::keypair::new",                    KeypairNewCmd},
        {"::tacky::olm::keypair::from_seed",              KeypairFromSeedCmd},
        {"::tacky::olm::keypair::public",                 KeypairPublicCmd},
        {"::tacky::olm::keypair::sign",                   KeypairSignCmd},
        {"::tacky::olm::keypair::free",                   KeypairFreeCmd},
        {"::tacky::olm::backup::new",                     BackupNewCmd},
        {"::tacky::olm::backup::public",                  BackupPublicCmd},
        {"::tacky::olm::backup::encrypt",                 BackupEncryptCmd},
        {"::tacky::olm::backup::decrypt",                 BackupDecryptCmd},
        {"::tacky::olm::backup::recovery_key",            BackupRecoveryKeyCmd},
        {"::tacky::olm::backup::recovery_secret",         BackupRecoverySecretCmd},
        {"::tacky::olm::sas::new",                        SasNewCmd},
        {"::tacky::olm::sas::public_key",                 SasPublicKeyCmd},
        {"::tacky::olm::sas::establish",                  SasEstablishCmd},
        {"::tacky::olm::sas::bytes",                      SasBytesCmd},
        {"::tacky::olm::sas::mac",                        SasMacCmd},
        {"::tacky::olm::sas::verify_mac",                 SasVerifyMacCmd},
        {"::tacky::olm::sas::free",                       SasFreeCmd},
    };
    size_t i;
    TACKY_INIT_STUBS(interp, "9.0");
    for (i = 0; i < sizeof commands / sizeof commands[0]; i++) {
        Tcl_CreateObjCommand2(interp, commands[i].name, commands[i].proc, NULL, NULL);
    }
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::olm {"
            " foreach e {account session group inbound sas keypair backup} {"
            "  namespace eval $e {namespace export *; namespace ensemble create} };"
            " unset e;"
            " namespace export account session group inbound sas keypair backup verify;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
