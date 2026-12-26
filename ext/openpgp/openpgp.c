/*
 * openpgp.c - the Tcl 9 binding of tacky-openpgp (include/tacky_openpgp.h),
 * the package `tacky::openpgp`: OpenPGP over rPGP for XEP-0373 and XEP-0374
 * (tacky/xmpp/encryption/openpgp/openpgp.tcl) and Delta Chat's mail, one ensemble of byte
 * arrays in and out, no state. In the 1.3.0 betas it was the ensemble
 * ::tacky::crypto::openpgp of the package tacky::crypto; the subcommands,
 * their arguments and results are the same but `available`, which is gone:
 * a build without OpenPGP (WITH_OPENPGP=0) has no such package.
 *
 *   tacky::openpgp keygen NAME ADDR              -> {secret BIN public BIN fpr HEX}
 *   tacky::openpgp fingerprint KEY               -> HEX (uppercase)
 *   tacky::openpgp minimal KEY                   -> the public key down to its
 *       holder's newest valid self-signatures, what to store of a peer's
 *   tacky::openpgp armor BYTES | dearmor TEXT    -> ASCII armor / its binary
 *   tacky::openpgp encrypt PLAIN -to {PUB ...} ?-sign SECRET? ?-passphrase P?
 *           ?-compress BOOL? ?-format auto|v1|v2? -> message (binary; compress
 *           1; v1: SEIPDv1 with named v3 PKESKs, what GnuPG reads)
 *   tacky::openpgp decrypt MESSAGE -key SECRET ?-passphrase P? ?-verify {PUB ...}?
 *           ?-max BYTES? -> {plain BIN signed_by HEX valid 0|1 skipped {INDEX ...}}
 *   tacky::openpgp sign DATA -key SECRET ?-passphrase P? -> detached signature
 *   tacky::openpgp verify DATA SIG PUB           -> 1 or 0
 *   tacky::openpgp symmetric_encrypt DATA PASSPHRASE ?-sign SECRET?
 *           ?-sign-passphrase P?                 -> message (SecureJoin's shape)
 *   tacky::openpgp symmetric_decrypt MESSAGE PASSPHRASE ?-verify {PUB ...}?
 *           ?-max BYTES?                         -> {plain signed_by valid skipped}
 *   tacky::openpgp secret_encrypt SECRET PASSPHRASE | secret_decrypt BLOB PASSPHRASE
 *                                                -> XEP-0373's backup and back
 *   tacky::openpgp info KEY -> {fpr HEX userids {...} created SECS algo NAME
 *           subkeys {{fpr .. algo .. created .. usage ..} ...} secret 0|1
 *           encrypts 0|1 (a message can be encrypted to it now)}
 *
 * Keys, messages and data are byte arrays (binary or armored keys and
 * messages both read); NAME, ADDR and passphrases are text, passed as
 * UTF-8. `signed_by` is the verifying key whose signature checked, "" when
 * none did, never a claimed issuer; `skipped` the indexes of the -verify
 * keys that did not read. A plaintext over -max (64 MiB when absent, 256 MiB
 * at most) is the MESSAGE error and nothing of it is kept. RSA secret
 * keys are refused, DSA, Elgamal, Ed448 and X448 keys not read (KEY).
 *
 * Errors raise with -errorcode {TACKY OPENPGP <NAME>}: ARG, KEY, MESSAGE,
 * DECRYPT, PASSPHRASE, REVOKED (its holder revoked the key; `fingerprint`
 * still answers) or INTERNAL.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and
 * libtacky_openpgp.a (deps.mk); an embedder that links it statically
 * registers Tackyopenpgp_Init.
 */
#include <stdint.h>
#include <string.h>

#include "../common.h"
#include "tacky_openpgp.h"

static int
pgp_fail(Tcl_Interp *interp, int rc)
{
    const char *name, *msg;
    Tcl_Obj *ec;
    switch (rc) {
    case TACKY_OPENPGP_E_ARG:        name = "ARG";        msg = "openpgp: an argument the call does not take"; break;
    case TACKY_OPENPGP_E_NULL:       name = "ARG";        msg = "openpgp: a missing argument"; break;
    case TACKY_OPENPGP_E_KEY:        name = "KEY";        msg = "openpgp: not a usable key"; break;
    case TACKY_OPENPGP_E_MESSAGE:    name = "MESSAGE";    msg = "openpgp: not a readable OpenPGP message"; break;
    case TACKY_OPENPGP_E_DECRYPT:    name = "DECRYPT";    msg = "openpgp: the message does not decrypt with this key or passphrase"; break;
    case TACKY_OPENPGP_E_PASSPHRASE: name = "PASSPHRASE"; msg = "openpgp: the passphrase does not unlock the secret key"; break;
    case TACKY_OPENPGP_E_REVOKED:    name = "REVOKED";    msg = "openpgp: a revoked key"; break;
    default:                        name = "INTERNAL";   msg = "openpgp: internal error"; break;
    }
    ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TACKY", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("OPENPGP", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(name, -1));
    Tcl_SetObjErrorCode(interp, ec);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(msg, -1));
    return TCL_ERROR;
}

/* A string buffer freed, zeroed first: what it held may be a passphrase or
 * the backup code (the Tcl value it came from is Tcl's to free). */
static void
pgp_ds_free(Tcl_DString *ds)
{
    volatile char *p = Tcl_DStringValue(ds);
    Tcl_Size n = Tcl_DStringLength(ds);
    while (n-- > 0) *p++ = 0;
    Tcl_DStringFree(ds);
}

static int
pgp_usage(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], const char *usage)
{
    Tcl_WrongNumArgs(interp, objc, objv, usage);
    return TCL_ERROR;
}

/* A text argument as UTF-8 bytes in `ds` (freed by the caller with
 * pgp_ds_free). */
static int
pgp_utf8(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_DString *ds)
{
    Tcl_Size len;
    const char *src;
    Tcl_Encoding utf8;
    int rc;
    Tcl_DStringInit(ds);
    if (obj == NULL) return TCL_OK; /* an absent option: empty */
    src = Tcl_GetStringFromObj(obj, &len);
    if ((utf8 = Tcl_GetEncoding(interp, "utf-8")) == NULL) return TCL_ERROR;
    rc = Tcl_UtfToExternalDStringEx(interp, utf8, src, len, TCL_ENCODING_PROFILE_STRICT, ds, NULL);
    Tcl_FreeEncoding(utf8);
    if (rc != TCL_OK) {
        pgp_ds_free(ds);
        return TCL_ERROR;
    }
    return TCL_OK;
}

/* Data that may be text (armor): a byte array as it is, other text as
 * UTF-8, into `ds`. */
static int
pgp_text_or_bytes(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_DString *ds)
{
    Tcl_Size len;
    const unsigned char *b = Tcl_GetBytesFromObj(NULL, obj, &len);
    if (b != NULL) {
        Tcl_DStringInit(ds);
        Tcl_DStringAppend(ds, (const char *) b, len);
        return TCL_OK;
    }
    return pgp_utf8(interp, obj, ds);
}

/* A Tcl list of byte arrays as the C ABI's two arrays; *n 0 for {}. The
 * caller frees `*ptrs` and `*lens` with Tcl_Free. */
static int
pgp_key_list(Tcl_Interp *interp, Tcl_Obj *list, const uint8_t ***ptrs, size_t **lens, size_t *n)
{
    Tcl_Size i, objc;
    Tcl_Obj **objv;
    *ptrs = NULL;
    *lens = NULL;
    *n = 0;
    if (Tcl_ListObjGetElements(interp, list, &objc, &objv) != TCL_OK) return TCL_ERROR;
    if (objc == 0) return TCL_OK;
    *ptrs = (const uint8_t **) Tcl_Alloc(sizeof(**ptrs) * (size_t) objc);
    *lens = (size_t *) Tcl_Alloc(sizeof(**lens) * (size_t) objc);
    for (i = 0; i < objc; i++) {
        Tcl_Size len;
        const unsigned char *b = atcl_bytes(interp, objv[i], &len);
        if (b == NULL) {
            Tcl_Free((char *) *ptrs);
            Tcl_Free((char *) *lens);
            *ptrs = NULL;
            *lens = NULL;
            return TCL_ERROR;
        }
        (*ptrs)[i] = b;
        (*lens)[i] = (size_t) len;
    }
    *n = (size_t) objc;
    return TCL_OK;
}

/* The options after the positional arguments, as `-name value` pairs:
 * each found one's value into vals[] (NULL when absent). `names` ends with
 * NULL; an unknown option, or one without a value, is a Tcl error. */
static int
pgp_options(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first,
            const char *const names[], Tcl_Obj *vals[])
{
    Tcl_Size i;
    int idx, k;
    for (k = 0; names[k] != NULL; k++) vals[k] = NULL;
    for (i = first; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], names, "option", 0, &idx) != TCL_OK) return TCL_ERROR;
        if (i + 1 >= objc) {
            Tcl_SetObjResult(interp, Tcl_ObjPrintf("openpgp: %s wants a value", names[idx]));
            Tcl_SetErrorCode(interp, "TACKY", "OPENPGP", "ARG", NULL);
            return TCL_ERROR;
        }
        vals[idx] = objv[i + 1];
    }
    return TCL_OK;
}

/* -max: the most plaintext a decryption returns, 1 to 268435456 bytes;
 * absent, 0 (the library's 64 MiB). */
#define PGP_MAX_PLAIN (256 * 1024 * 1024)
static int
pgp_max(Tcl_Interp *interp, Tcl_Obj *obj, size_t *max)
{
    Tcl_WideInt w;
    *max = 0;
    if (obj == NULL) return TCL_OK;
    if (Tcl_GetWideIntFromObj(interp, obj, &w) != TCL_OK) return TCL_ERROR;
    if (w < 1 || w > PGP_MAX_PLAIN) return pgp_fail(interp, TACKY_OPENPGP_E_ARG);
    *max = (size_t) w;
    return TCL_OK;
}

/* A result's data as a byte array, wiped in the library when freed. */
static Tcl_Obj *
pgp_data(const tacky_openpgp_t *r)
{
    size_t len = 0;
    const uint8_t *p = tacky_openpgp_data(r, &len);
    return atcl_new_bytes(p, len);
}

/* decrypt's and symmetric_decrypt's answer: {plain signed_by valid
 * skipped}. */
static Tcl_Obj *
pgp_decrypted(const tacky_openpgp_t *r)
{
    Tcl_Obj *d = Tcl_NewDictObj(), *skipped = Tcl_NewListObj(0, NULL);
    size_t n = 0, i;
    const size_t *idx = tacky_openpgp_skipped(r, &n);
    for (i = 0; i < n; i++) Tcl_ListObjAppendElement(NULL, skipped, Tcl_NewWideIntObj((Tcl_WideInt) idx[i]));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("plain", -1), pgp_data(r));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("signed_by", -1), Tcl_NewStringObj(tacky_openpgp_fpr(r), -1));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("valid", -1), Tcl_NewIntObj(tacky_openpgp_valid(r)));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("skipped", -1), skipped);
    return d;
}

static int
PgpKeygenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString name, addr;
    tacky_openpgp_t *r = NULL;
    Tcl_Obj *d;
    size_t plen = 0;
    const uint8_t *pub;
    int rc;
    (void) cd;
    if (objc != 3) return pgp_usage(interp, 1, objv, "name addr");
    if (pgp_utf8(interp, objv[1], &name) != TCL_OK) return TCL_ERROR;
    if (pgp_utf8(interp, objv[2], &addr) != TCL_OK) {
        pgp_ds_free(&name);
        return TCL_ERROR;
    }
    rc = tacky_openpgp_keygen((const uint8_t *) Tcl_DStringValue(&name), (size_t) Tcl_DStringLength(&name),
                                     (const uint8_t *) Tcl_DStringValue(&addr), (size_t) Tcl_DStringLength(&addr), &r);
    pgp_ds_free(&name);
    pgp_ds_free(&addr);
    if (rc != 0) return pgp_fail(interp, rc);
    pub = tacky_openpgp_public(r, &plen);
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("secret", -1), pgp_data(r));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("public", -1), atcl_new_bytes(pub, plen));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("fpr", -1), Tcl_NewStringObj(tacky_openpgp_fpr(r), -1));
    tacky_openpgp_free(r);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

static int
PgpFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key;
    Tcl_Size len;
    tacky_openpgp_t *r = NULL;
    int rc;
    (void) cd;
    if (objc != 2) return pgp_usage(interp, 1, objv, "key");
    if ((key = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    if ((rc = tacky_openpgp_fingerprint(key, (size_t) len, &r)) != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(tacky_openpgp_fpr(r), -1));
    tacky_openpgp_free(r);
    return TCL_OK;
}

/* armor (cd 1) and dearmor (cd NULL). */
static int
PgpMinimalCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Size len;
    const unsigned char *key;
    tacky_openpgp_t *r = NULL;
    int rc;
    (void) cd;
    if (objc != 2) return pgp_usage(interp, 1, objv, "key");
    if ((key = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    if ((rc = tacky_openpgp_minimal(key, (size_t) len, &r)) != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_data(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpArmorCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString in;
    tacky_openpgp_t *r = NULL;
    size_t len = 0;
    const uint8_t *p;
    int rc;
    if (objc != 2) return pgp_usage(interp, 1, objv, cd ? "bytes" : "text");
    if (cd) {
        Tcl_Size n;
        const unsigned char *b = atcl_bytes(interp, objv[1], &n);
        if (b == NULL) return TCL_ERROR;
        rc = tacky_openpgp_armor(b, (size_t) n, &r);
    } else {
        if (pgp_text_or_bytes(interp, objv[1], &in) != TCL_OK) return TCL_ERROR;
        rc = tacky_openpgp_dearmor((const uint8_t *) Tcl_DStringValue(&in), (size_t) Tcl_DStringLength(&in), &r);
        pgp_ds_free(&in);
    }
    if (rc != 0) return pgp_fail(interp, rc);
    p = tacky_openpgp_data(r, &len);
    Tcl_SetObjResult(interp, cd ? Tcl_NewStringObj((const char *) p, (Tcl_Size) len) : atcl_new_bytes(p, len));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-to", "-sign", "-passphrase", "-compress", "-format", NULL };
    enum { O_TO, O_SIGN, O_PASS, O_COMPRESS, O_FORMAT };
    static const char *const formats[] = { "auto", "v1", "v2", NULL };
    static const int formatFlags[] = { TACKY_OPENPGP_AUTO, TACKY_OPENPGP_V1, TACKY_OPENPGP_V2 };
    Tcl_Obj *v[5];
    const unsigned char *plain, *sign = NULL;
    Tcl_Size plainLen, signLen = 0;
    const uint8_t **to = NULL;
    size_t *toLens = NULL, nTo = 0;
    Tcl_DString pass;
    int compress = 1, format = 0, rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc < 2 || objc % 2 != 0) {
        return pgp_usage(interp, 1, objv, "plain -to {public ...} ?-sign secret? ?-passphrase p? ?-compress bool? ?-format auto|v1|v2?");
    }
    if ((plain = atcl_bytes(interp, objv[1], &plainLen)) == NULL) return TCL_ERROR;
    if (pgp_options(interp, objc, objv, 2, opts, v) != TCL_OK) return TCL_ERROR;
    if (v[O_TO] == NULL) return pgp_fail(interp, TACKY_OPENPGP_E_ARG);
    if (v[O_SIGN] != NULL && (sign = atcl_bytes(interp, v[O_SIGN], &signLen)) == NULL) return TCL_ERROR;
    if (v[O_COMPRESS] != NULL && Tcl_GetBooleanFromObj(interp, v[O_COMPRESS], &compress) != TCL_OK) return TCL_ERROR;
    if (v[O_FORMAT] != NULL
        && Tcl_GetIndexFromObj(interp, v[O_FORMAT], formats, "format", 0, &format) != TCL_OK) return TCL_ERROR;
    if (pgp_utf8(interp, v[O_PASS], &pass) != TCL_OK) return TCL_ERROR;
    if (pgp_key_list(interp, v[O_TO], &to, &toLens, &nTo) != TCL_OK) {
        pgp_ds_free(&pass);
        return TCL_ERROR;
    }
    rc = tacky_openpgp_encrypt(plain, (size_t) plainLen, to, toLens, nTo, sign, (size_t) signLen,
                                      (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass),
                                      (compress ? TACKY_OPENPGP_COMPRESS : 0) | formatFlags[format], &r);
    pgp_ds_free(&pass);
    if (to) Tcl_Free((char *) to);
    if (toLens) Tcl_Free((char *) toLens);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_data(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-key", "-passphrase", "-verify", "-max", NULL };
    enum { O_KEY, O_PASS, O_VERIFY, O_MAX };
    Tcl_Obj *v[4];
    size_t max;
    const unsigned char *msg, *key;
    Tcl_Size msgLen, keyLen;
    const uint8_t **ver = NULL;
    size_t *verLens = NULL, nVer = 0;
    Tcl_DString pass;
    int rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc < 2 || objc % 2 != 0) {
        return pgp_usage(interp, 1, objv, "message -key secret ?-passphrase p? ?-verify {public ...}? ?-max bytes?");
    }
    if ((msg = atcl_bytes(interp, objv[1], &msgLen)) == NULL) return TCL_ERROR;
    if (pgp_options(interp, objc, objv, 2, opts, v) != TCL_OK) return TCL_ERROR;
    if (v[O_KEY] == NULL) return pgp_fail(interp, TACKY_OPENPGP_E_ARG);
    if ((key = atcl_bytes(interp, v[O_KEY], &keyLen)) == NULL) return TCL_ERROR;
    if (pgp_max(interp, v[O_MAX], &max) != TCL_OK) return TCL_ERROR;
    if (v[O_VERIFY] != NULL && pgp_key_list(interp, v[O_VERIFY], &ver, &verLens, &nVer) != TCL_OK) return TCL_ERROR;
    if (pgp_utf8(interp, v[O_PASS], &pass) != TCL_OK) {
        if (ver) Tcl_Free((char *) ver);
        if (verLens) Tcl_Free((char *) verLens);
        return TCL_ERROR;
    }
    rc = tacky_openpgp_decrypt(msg, (size_t) msgLen, key, (size_t) keyLen,
                                      (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass),
                                      ver, verLens, nVer, max, &r);
    pgp_ds_free(&pass);
    if (ver) Tcl_Free((char *) ver);
    if (verLens) Tcl_Free((char *) verLens);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_decrypted(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-key", "-passphrase", NULL };
    Tcl_Obj *v[2];
    const unsigned char *data, *key;
    Tcl_Size dataLen, keyLen;
    Tcl_DString pass;
    int rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc < 2 || objc % 2 != 0) return pgp_usage(interp, 1, objv, "data -key secret ?-passphrase p?");
    if ((data = atcl_bytes(interp, objv[1], &dataLen)) == NULL) return TCL_ERROR;
    if (pgp_options(interp, objc, objv, 2, opts, v) != TCL_OK) return TCL_ERROR;
    if (v[0] == NULL) return pgp_fail(interp, TACKY_OPENPGP_E_ARG);
    if ((key = atcl_bytes(interp, v[0], &keyLen)) == NULL) return TCL_ERROR;
    if (pgp_utf8(interp, v[1], &pass) != TCL_OK) return TCL_ERROR;
    rc = tacky_openpgp_sign(data, (size_t) dataLen, key, (size_t) keyLen,
                                   (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass), &r);
    pgp_ds_free(&pass);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_data(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *data, *sig, *pub;
    Tcl_Size dataLen, sigLen, pubLen;
    int rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc != 4) return pgp_usage(interp, 1, objv, "data signature public");
    if ((data = atcl_bytes(interp, objv[1], &dataLen)) == NULL) return TCL_ERROR;
    if ((sig = atcl_bytes(interp, objv[2], &sigLen)) == NULL) return TCL_ERROR;
    if ((pub = atcl_bytes(interp, objv[3], &pubLen)) == NULL) return TCL_ERROR;
    rc = tacky_openpgp_verify(data, (size_t) dataLen, sig, (size_t) sigLen, pub, (size_t) pubLen, &r);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(tacky_openpgp_valid(r)));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpSymEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-sign", "-sign-passphrase", NULL };
    Tcl_Obj *v[2];
    const unsigned char *data, *sign = NULL;
    Tcl_Size dataLen, signLen = 0;
    Tcl_DString pass, signPass;
    int rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc < 3 || objc % 2 != 1) {
        return pgp_usage(interp, 1, objv, "data passphrase ?-sign secret? ?-sign-passphrase p?");
    }
    if ((data = atcl_bytes(interp, objv[1], &dataLen)) == NULL) return TCL_ERROR;
    if (pgp_options(interp, objc, objv, 3, opts, v) != TCL_OK) return TCL_ERROR;
    if (v[0] != NULL && (sign = atcl_bytes(interp, v[0], &signLen)) == NULL) return TCL_ERROR;
    if (pgp_utf8(interp, objv[2], &pass) != TCL_OK) return TCL_ERROR;
    if (pgp_utf8(interp, v[1], &signPass) != TCL_OK) {
        pgp_ds_free(&pass);
        return TCL_ERROR;
    }
    rc = tacky_openpgp_symmetric_encrypt(data, (size_t) dataLen,
            (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass), sign, (size_t) signLen,
            (const uint8_t *) Tcl_DStringValue(&signPass), (size_t) Tcl_DStringLength(&signPass), &r);
    pgp_ds_free(&pass);
    pgp_ds_free(&signPass);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_data(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpSymDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-verify", "-max", NULL };
    Tcl_Obj *v[2];
    size_t max;
    const unsigned char *msg;
    Tcl_Size msgLen;
    const uint8_t **ver = NULL;
    size_t *verLens = NULL, nVer = 0;
    Tcl_DString pass;
    int rc;
    tacky_openpgp_t *r = NULL;
    (void) cd;
    if (objc < 3 || objc % 2 != 1) return pgp_usage(interp, 1, objv, "message passphrase ?-verify {public ...}? ?-max bytes?");
    if ((msg = atcl_bytes(interp, objv[1], &msgLen)) == NULL) return TCL_ERROR;
    if (pgp_options(interp, objc, objv, 3, opts, v) != TCL_OK) return TCL_ERROR;
    if (pgp_max(interp, v[1], &max) != TCL_OK) return TCL_ERROR;
    if (v[0] != NULL && pgp_key_list(interp, v[0], &ver, &verLens, &nVer) != TCL_OK) return TCL_ERROR;
    if (pgp_utf8(interp, objv[2], &pass) != TCL_OK) {
        if (ver) Tcl_Free((char *) ver);
        if (verLens) Tcl_Free((char *) verLens);
        return TCL_ERROR;
    }
    rc = tacky_openpgp_symmetric_decrypt(msg, (size_t) msgLen,
            (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass), ver, verLens, nVer, max, &r);
    pgp_ds_free(&pass);
    if (ver) Tcl_Free((char *) ver);
    if (verLens) Tcl_Free((char *) verLens);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_decrypted(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

/* secret_encrypt (cd 1) and secret_decrypt (cd NULL). */
static int
PgpSecretCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *in;
    Tcl_Size inLen;
    Tcl_DString pass;
    int rc;
    tacky_openpgp_t *r = NULL;
    if (objc != 3) return pgp_usage(interp, 1, objv, cd ? "secret passphrase" : "blob passphrase");
    if ((in = atcl_bytes(interp, objv[1], &inLen)) == NULL) return TCL_ERROR;
    if (pgp_utf8(interp, objv[2], &pass) != TCL_OK) return TCL_ERROR;
    rc = (cd ? tacky_openpgp_secret_encrypt : tacky_openpgp_secret_decrypt)(
        in, (size_t) inLen, (const uint8_t *) Tcl_DStringValue(&pass), (size_t) Tcl_DStringLength(&pass), &r);
    pgp_ds_free(&pass);
    if (rc != 0) return pgp_fail(interp, rc);
    Tcl_SetObjResult(interp, pgp_data(r));
    tacky_openpgp_free(r);
    return TCL_OK;
}

static int
PgpInfoCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key;
    Tcl_Size len;
    tacky_openpgp_info_t *info = NULL;
    uint32_t created = 0;
    int secret = 0, rc;
    size_t nu = 0, ns = 0, i;
    const char *fpr;
    Tcl_Obj *d, *uids, *subs;
    (void) cd;
    if (objc != 2) return pgp_usage(interp, 1, objv, "key");
    if ((key = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    if ((rc = tacky_openpgp_info(key, (size_t) len, &info)) != 0) return pgp_fail(interp, rc);
    fpr = tacky_openpgp_info_get(info, &created, &secret, &nu, &ns);
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("fpr", -1), Tcl_NewStringObj(fpr, -1));
    uids = Tcl_NewListObj(0, NULL);
    for (i = 0; i < nu; i++) {
        Tcl_ListObjAppendElement(NULL, uids, Tcl_NewStringObj(tacky_openpgp_info_userid(info, i), -1));
    }
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("userids", -1), uids);
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("created", -1), Tcl_NewWideIntObj((Tcl_WideInt) created));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("algo", -1), Tcl_NewStringObj(tacky_openpgp_info_algo(info), -1));
    subs = Tcl_NewListObj(0, NULL);
    for (i = 0; i < ns; i++) {
        const char *algo = "", *usage = "";
        uint32_t sc = 0;
        const char *sf = tacky_openpgp_info_subkey(info, i, &algo, &sc, &usage);
        Tcl_Obj *s = Tcl_NewDictObj();
        Tcl_DictObjPut(NULL, s, Tcl_NewStringObj("fpr", -1), Tcl_NewStringObj(sf, -1));
        Tcl_DictObjPut(NULL, s, Tcl_NewStringObj("algo", -1), Tcl_NewStringObj(algo, -1));
        Tcl_DictObjPut(NULL, s, Tcl_NewStringObj("created", -1), Tcl_NewWideIntObj((Tcl_WideInt) sc));
        Tcl_DictObjPut(NULL, s, Tcl_NewStringObj("usage", -1), Tcl_NewStringObj(usage, -1));
        Tcl_ListObjAppendElement(NULL, subs, s);
    }
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("subkeys", -1), subs);
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("secret", -1), Tcl_NewIntObj(secret));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("encrypts", -1), Tcl_NewIntObj(tacky_openpgp_info_encrypts(info)));
    tacky_openpgp_info_free(info);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* The ensemble ::tacky::openpgp over ::tacky::openpgp::*,
 * each command created by its full name (tools/api/tclref.py reads them). */
__attribute__((visibility("default")))
int
Tackyopenpgp_Init(Tcl_Interp *interp)
{
    Tcl_Namespace *ns;
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::keygen", PgpKeygenCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::fingerprint", PgpFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::minimal", PgpMinimalCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::armor", PgpArmorCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::dearmor", PgpArmorCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::encrypt", PgpEncryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::decrypt", PgpDecryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::sign", PgpSignCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::verify", PgpVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::symmetric_encrypt", PgpSymEncryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::symmetric_decrypt", PgpSymDecryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::secret_encrypt", PgpSecretCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::secret_decrypt", PgpSecretCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::openpgp::info", PgpInfoCmd, NULL, NULL);
    ns = Tcl_FindNamespace(interp, "::tacky::openpgp", NULL, 0);
    if (ns == NULL) return TCL_ERROR;
    Tcl_Export(interp, ns, "*", 0);
    Tcl_CreateEnsemble(interp, "::tacky::openpgp", ns, 0);
    return Tcl_PkgProvide(interp, "tacky::openpgp", "0.1");
}
