/*
 * otr.c - the Tcl 9 binding of tacky-otr (tacky-otr, include/tacky_otr.h),
 * the package `tacky::otr`: OTR version 3's cryptography, the protocol's
 * every key and secret behind a handle, public bytes in and out; the
 * protocol itself is the Tcl package tacky::xmpp::otr. Until 1.3 these were
 * the commands ::tacky::crypto::otr::* of the package tacky::crypto
 * (ext/crypto), the same commands under the same names but the namespace,
 * when OTR was tacky-crypto's module.
 *
 *   tacky::otr::dsa_generate | dsa_import PRIV   -> otrdsaN
 *   tacky::otr::dsa_export H                     -> the private format
 *       (BYTE 1, MPIs p q g y x: to store, sealed in the account's store)
 *   tacky::otr::dsa_public H                     -> PUBKEY
 *   tacky::otr::dsa_fingerprint H                -> 20 bytes
 *   tacky::otr::dsa_sign H MAC32                 -> r || s (40 bytes)
 *   tacky::otr::dsa_verify PUBKEY MAC32 SIG      -> 1 or 0 (0 too for
 *       a key no OTR client makes)
 *   tacky::otr::fingerprint PUBKEY               -> 20 bytes
 *   tacky::otr::dh_new                           -> otrdhN
 *   tacky::otr::dh_public H                      -> MPI(g^x)
 *   tacky::otr::dh_commit H                      -> {AES_r(MPI(g^x)) SHA256(MPI(g^x))}
 *   tacky::otr::dh_reveal H                      -> r
 *   tacky::otr::dh_agree H MPI                   -> ssid (8 bytes)
 *   tacky::otr::dh_mac H m1|m2|m1p|m2p DATA      -> HMAC-SHA256 (32)
 *   tacky::otr::dh_verify H m1|m2|m1p|m2p DATA MAC -> 1 or 0
 *   tacky::otr::dh_crypt H c|cp DATA             -> AES128-CTR, zero IV
 *   tacky::otr::open_commit R ENC HASH           -> their MPI(g^x), or CRYPTO
 *       when ENC under R does not hash to HASH
 *   tacky::otr::dh_forget H                      (r and the AKE keys go)
 *   tacky::otr::dh_check MPI                     -> 1 for a legal D-H key
 *   tacky::otr::keys_new DH MPI                  -> otrkeysN
 *   tacky::otr::keys_encrypt|keys_decrypt K CTR8 DATA -> bytes
 *   tacky::otr::keys_mac K DATA                  -> HMAC-SHA1 (20)
 *   tacky::otr::keys_verify K DATA MAC           -> 1 or 0
 *   tacky::otr::keys_reveal K                    -> the receiving MAC key
 *   tacky::otr::smp_new                          -> otrsmpN
 *   tacky::otr::smp_step1|smp_step2b S OURFP THEIRFP SSID SECRET -> payload
 *   tacky::otr::smp_step2a S PAYLOAD
 *   tacky::otr::smp_step3 S PAYLOAD              -> payload
 *   tacky::otr::smp_step4 S PAYLOAD              -> {payload match}
 *   tacky::otr::smp_step5 S PAYLOAD              -> match
 *   tacky::otr::dsa_free|dh_free|keys_free|smp_free H
 * A handle is this interpreter's; a key, proof or step the object refuses
 * is a CRYPTO error, a wrong length an ARG one, an unknown handle BAD_HANDLE.
 *
 *
 * Errors raise with -errorcode {TACKY tacky::otr <code> <NAME>}, NAME one
 * of ARG (1), CRYPTO (2) and INTERNAL (4), the codes tacky::crypto used.
 * INTERNAL is no verdict on the input: tacky-otr caught a panic of its own
 * or was handed a NULL (a bug on this side, never the peer's forgery).
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and
 * libtacky_otr.a (deps.mk); an embedder that links it statically compiles
 * it without the define and registers Tackyotr_Init.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "tacky_otr.h"

#define PKG "tacky::otr"
#define PKG_VERSION "0.1"

#define E_ARG      1
#define E_CRYPTO   2
#define E_INTERNAL 4

/* ---- the helpers every command uses --------------------------------------- */

/* An error with -errorcode {TACKY PKG CODE NAME}: the codes and names
 * tacky::crypto's commands raised with until 1.3 (3, NOTFOUND, is
 * hashcash's and not raised here). */
static int
fail(Tcl_Interp *interp, int code, const char *msg)
{
    static const char *names[] = { "OK", "ARG", "CRYPTO", "NOTFOUND", "INTERNAL" };
    return atcl_error(interp, PKG, code, names[code], msg);
}

/* Zero a secret, through a volatile pointer, so the stores are not dropped
 * as dead before the buffer is freed or the function returns. */
static void
wipe(void *p, size_t n)
{
    volatile unsigned char *v = (volatile unsigned char *) p;
    while (n-- > 0) *v++ = 0;
}

/* A buffer of n bytes for a result, wiped before it is freed: everything
 * that passes through one here is a key or a plaintext. One byte more, so
 * an empty result still has a buffer to point at. */
static unsigned char *
scratch(size_t n)
{
    return (unsigned char *) Tcl_Alloc(n + 1);
}

static void
scratch_free(unsigned char *p, size_t n)
{
    wipe(p, n + 1);
    Tcl_Free((char *) p);
}

/* ---- OTR version 3 -----------------------------------------------------------
 *
 * The objects of tacky_otr.h, one handle table each in the
 * interpreter (otrdsaN, otrdhN, otrkeysN, otrsmpN), freed and wiped by the
 * matching *_free or when the interpreter goes. Every command takes and
 * gives public bytes only; the private exponents, the session keys, r and
 * SMP's secrets stay behind the handle. The header comment lists them.
 */

/* The tables' closers take void *, as atcl_closer is called: a typed
 * *_free called through a cast pointer is undefined (and what
 * -fsanitize=function and CFI refuse). */
static void otr_dsa_close(void *p)  { tacky_otr_dsa_free((tacky_otr_dsa_t *) p); }
static void otr_dh_close(void *p)   { tacky_otr_dh_free((tacky_otr_dh_t *) p); }
static void otr_keys_close(void *p) { tacky_otr_keys_free((tacky_otr_keys_t *) p); }
static void otr_smp_close(void *p)  { tacky_otr_smp_free((tacky_otr_smp_t *) p); }

static atcl_handles *
otr_table(Tcl_Interp *interp, int kind)
{
    switch (kind) {
    case 0: return atcl_handles_get(interp, PKG "_otrdsa", "otrdsa", otr_dsa_close);
    case 1: return atcl_handles_get(interp, PKG "_otrdh", "otrdh", otr_dh_close);
    case 2: return atcl_handles_get(interp, PKG "_otrkeys", "otrkeys", otr_keys_close);
    default: return atcl_handles_get(interp, PKG "_otrsmp", "otrsmp", otr_smp_close);
    }
}

#define OTR_DSA  0
#define OTR_DH   1
#define OTR_KEYS 2
#define OTR_SMP  3

static void *
otr_get(Tcl_Interp *interp, int kind, Tcl_Obj *name)
{
    return atcl_handle_get(interp, otr_table(interp, kind), name, PKG);
}

/* A call's status as the command's: 0 is TCL_OK, a code an error naming
 * what failed: ARG for a length or argument, INTERNAL for a panic tacky-otr
 * caught or a NULL it was handed (TACKY_OTR_E_INTERNAL exists so a bug
 * does not read as a forgery; this keeps it apart), CRYPTO for the rest (a
 * proof, key or state the object refused, or no randomness, said so). */
static int
otr_status(Tcl_Interp *interp, int rc, const char *what)
{
    char msg[160];
    int code = E_CRYPTO;
    if (rc == 0) return TCL_OK;
    if (rc == TACKY_OTR_E_ARG || rc == TACKY_OTR_E_LENGTH) {
        code = E_ARG;
    } else if (rc == TACKY_OTR_E_INTERNAL || rc == TACKY_OTR_E_NULL) {
        code = E_INTERNAL;
    }
    if (rc == TACKY_OTR_E_RANDOM) {
        snprintf(msg, sizeof msg, "%s failed: the operating system gave no random bytes", what);
    } else if (code == E_INTERNAL) {
        snprintf(msg, sizeof msg, "%s failed: internal error (tacky-otr code %d)", what, rc);
    } else {
        snprintf(msg, sizeof msg, "%s failed (tacky-otr code %d)", what, rc);
    }
    return fail(interp, code, msg);
}

/* Bytes of an exact length, or an ARG error. */
static const unsigned char *
otr_fixed(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size want, const char *what)
{
    Tcl_Size len;
    char msg[96];
    const unsigned char *p = atcl_bytes(interp, obj, &len);
    if (p == NULL) return NULL;
    if (len != want) {
        snprintf(msg, sizeof msg, "%s must be %ld bytes", what, (long) want);
        fail(interp, E_ARG, msg);
        return NULL;
    }
    return p;
}

static int
otr_free_cmd(Tcl_Interp *interp, int kind, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *p;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (otr_get(interp, kind, objv[1]) == NULL) return TCL_ERROR;
    p = atcl_handle_take(otr_table(interp, kind), objv[1]);
    otr_table(interp, kind)->closer(p);
    return TCL_OK;
}

static int
OtrFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    return otr_free_cmd(interp, (int) (intptr_t) cd, objc, objv);
}

/* -- the long-term key -- */

static int
OtrDsaGenerateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_dsa_generate(&key), "key generation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DSA), key));
    return TCL_OK;
}

static int
OtrDsaImportCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key = NULL;
    const unsigned char *bytes;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "privateKey");
    if ((bytes = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_import(bytes, (size_t) len, &key), "key import") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DSA), key));
    return TCL_OK;
}

/* dsa_export and dsa_public: cd 1 for the private format. */
static int
OtrDsaBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    unsigned char *out;
    size_t cap = TACKY_OTR_DSA_EXPORT_MAX, len = 0;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    out = scratch(cap);
    rc = cd ? tacky_otr_dsa_export(key, out, cap, &len) : tacky_otr_dsa_public(key, out, cap, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, cap);
    return otr_status(interp, rc, "key export");
}

static int
OtrDsaFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    unsigned char fp[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_fingerprint(key, fp), "fingerprint") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(fp, sizeof fp));
    return TCL_OK;
}

static int
OtrDsaSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    const unsigned char *m;
    unsigned char sig[40];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "key mac32");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    if ((m = otr_fixed(interp, objv[2], 32, "the signed MAC")) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_sign(key, m, sig), "signing") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(sig, sizeof sig));
    return TCL_OK;
}

/* 1 for a valid signature, 0 for a wrong one or a key no OTR client has. */
static int
OtrDsaVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *pub, *m, *sig;
    Tcl_Size pubLen, sigLen;
    int valid = 0, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "pubkey mac32 signature");
    if ((pub = atcl_bytes(interp, objv[1], &pubLen)) == NULL) return TCL_ERROR;
    if ((m = otr_fixed(interp, objv[2], 32, "the signed MAC")) == NULL) return TCL_ERROR;
    if ((sig = atcl_bytes(interp, objv[3], &sigLen)) == NULL) return TCL_ERROR;
    rc = tacky_otr_dsa_verify(pub, (size_t) pubLen, m, sig, (size_t) sigLen, &valid);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(rc == 0 && valid == 1));
    return TCL_OK;
}

static int
OtrFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *pub;
    Tcl_Size pubLen;
    unsigned char fp[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "pubkey");
    if ((pub = atcl_bytes(interp, objv[1], &pubLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_fingerprint(pub, (size_t) pubLen, fp), "fingerprint") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(fp, sizeof fp));
    return TCL_OK;
}

/* -- D-H key pairs and the AKE -- */

static int
otr_mac_of(Tcl_Interp *interp, Tcl_Obj *obj, int *which)
{
    static const char *names[] = { "m1", "m2", "m1p", "m2p", NULL };
    int i;
    if (Tcl_GetIndexFromObj(interp, obj, names, "MAC key", 0, &i) != TCL_OK) return TCL_ERROR;
    *which = TACKY_OTR_M1 + i;
    return TCL_OK;
}

static int
OtrDhNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_dh_new(&dh), "key generation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DH), dh));
    return TCL_OK;
}

static int
OtrDhPublicCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char out[TACKY_OTR_MPI_MAX];
    size_t len = 0;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_public(dh, out, sizeof out, &len), "public key") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    return TCL_OK;
}

static int
OtrDhCommitCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char out[TACKY_OTR_MPI_MAX], hash[32];
    size_t len = 0;
    Tcl_Obj *pair;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_commit(dh, out, sizeof out, &len, hash), "commitment") != TCL_OK) return TCL_ERROR;
    pair = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(out, len));
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(hash, sizeof hash));
    Tcl_SetObjResult(interp, pair);
    return TCL_OK;
}

static int
OtrDhRevealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char r[16];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_reveal(dh, r), "reveal") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(r, sizeof r));
    return TCL_OK;
}

static int
OtrDhAgreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *mpi;
    Tcl_Size len;
    unsigned char ssid[8];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "dh theirMpi");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if ((mpi = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_agree(dh, mpi, (size_t) len, ssid), "key agreement") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(ssid, sizeof ssid));
    return TCL_OK;
}

static int
OtrDhMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char out[32];
    int which;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "dh m1|m2|m1p|m2p data");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_mac_of(interp, objv[2], &which) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_mac(dh, which, data, (size_t) len, out), "MAC") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

static int
OtrDhVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *data, *mac;
    Tcl_Size len, macLen;
    int which, valid = 0;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "dh m1|m2|m1p|m2p data mac");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_mac_of(interp, objv[2], &which) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    if ((mac = atcl_bytes(interp, objv[4], &macLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_verify(dh, which, data, (size_t) len, mac, (size_t) macLen, &valid),
                   "MAC check") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(valid == 1));
    return TCL_OK;
}

static int
OtrDhCryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *names[] = { "c", "cp", NULL };
    tacky_otr_dh_t *dh;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int i, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "dh c|cp data");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[2], names, "AES key", 0, &i) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = tacky_otr_dh_crypt(dh, TACKY_OTR_C + i, data, (size_t) len, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "AES");
}

static int
OtrOpenCommitCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *r, *enc, *hash;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "r encrypted hash");
    if ((r = otr_fixed(interp, objv[1], 16, "r")) == NULL) return TCL_ERROR;
    if ((enc = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if ((hash = otr_fixed(interp, objv[3], 32, "the hash")) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = tacky_otr_open_commit(r, enc, (size_t) len, hash, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "opening the commitment");
}

static int
OtrDhForgetCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    return otr_status(interp, tacky_otr_dh_forget(dh), "forget");
}

static int
OtrDhCheckCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *mpi;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "mpi");
    if ((mpi = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_otr_dh_check(mpi, (size_t) len) == 0));
    return TCL_OK;
}

/* -- a pairing's keys -- */

static int
OtrKeysNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    tacky_otr_keys_t *keys = NULL;
    const unsigned char *mpi;
    Tcl_Size len;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "dh theirMpi");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if ((mpi = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_new(dh, mpi, (size_t) len, &keys), "key derivation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_KEYS), keys));
    return TCL_OK;
}

/* keys_encrypt (cd 1) and keys_decrypt. */
static int
OtrKeysCryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *ctr, *data;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int rc;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "keys ctr8 data");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((ctr = otr_fixed(interp, objv[2], 8, "the counter")) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = cd ? tacky_otr_keys_encrypt(keys, ctr, data, (size_t) len, out, (size_t) len, &outLen)
            : tacky_otr_keys_decrypt(keys, ctr, data, (size_t) len, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "AES");
}

static int
OtrKeysMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char out[20];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "keys data");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_mac(keys, data, (size_t) len, out), "MAC") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

static int
OtrKeysVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *data, *mac;
    Tcl_Size len, macLen;
    int valid = 0;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "keys data mac");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if ((mac = atcl_bytes(interp, objv[3], &macLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_verify(keys, data, (size_t) len, mac, (size_t) macLen, &valid),
                   "MAC check") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(valid == 1));
    return TCL_OK;
}

static int
OtrKeysRevealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    unsigned char out[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "keys");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_reveal(keys, out), "reveal") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

/* -- SMP -- */

static int
OtrSmpNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_smp_new(&smp), "SMP") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_SMP), smp));
    return TCL_OK;
}

/* smp_step1 (cd 1) and smp_step2b: SMP OURS THEIRS SSID SECRET. */
static int
OtrSmpSecretCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp;
    const unsigned char *ours, *theirs, *ssid, *secret;
    Tcl_Size secretLen;
    unsigned char *out;
    size_t len = 0;
    int rc;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, "smp ourFingerprint theirFingerprint ssid secret");
    if ((smp = (tacky_otr_smp_t *) otr_get(interp, OTR_SMP, objv[1])) == NULL) return TCL_ERROR;
    if ((ours = otr_fixed(interp, objv[2], 20, "a fingerprint")) == NULL) return TCL_ERROR;
    if ((theirs = otr_fixed(interp, objv[3], 20, "a fingerprint")) == NULL) return TCL_ERROR;
    if ((ssid = otr_fixed(interp, objv[4], 8, "the ssid")) == NULL) return TCL_ERROR;
    if ((secret = atcl_bytes(interp, objv[5], &secretLen)) == NULL) return TCL_ERROR;
    out = scratch(TACKY_OTR_SMP_MAX);
    rc = cd ? tacky_otr_smp_step1(smp, ours, theirs, ssid, secret, (size_t) secretLen, out, TACKY_OTR_SMP_MAX, &len)
            : tacky_otr_smp_step2b(smp, ours, theirs, ssid, secret, (size_t) secretLen, out, TACKY_OTR_SMP_MAX, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, TACKY_OTR_SMP_MAX);
    return otr_status(interp, rc, "SMP");
}

/* smp_step2a (cd 2), smp_step3 (3), smp_step4 (4), smp_step5 (5): SMP PAYLOAD. */
static int
OtrSmpStepCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp;
    const unsigned char *payload;
    Tcl_Size plen;
    unsigned char *out;
    size_t len = 0;
    int rc, match = 0, step = (int) (intptr_t) cd;
    Tcl_Obj *pair;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "smp payload");
    if ((smp = (tacky_otr_smp_t *) otr_get(interp, OTR_SMP, objv[1])) == NULL) return TCL_ERROR;
    if ((payload = atcl_bytes(interp, objv[2], &plen)) == NULL) return TCL_ERROR;
    out = scratch(TACKY_OTR_SMP_MAX);
    switch (step) {
    case 2: rc = tacky_otr_smp_step2a(smp, payload, (size_t) plen); break;
    case 3: rc = tacky_otr_smp_step3(smp, payload, (size_t) plen, out, TACKY_OTR_SMP_MAX, &len); break;
    case 4: rc = tacky_otr_smp_step4(smp, payload, (size_t) plen, out, TACKY_OTR_SMP_MAX, &len, &match); break;
    default: rc = tacky_otr_smp_step5(smp, payload, (size_t) plen, &match); break;
    }
    if (rc == 0) {
        if (step == 3) {
            Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
        } else if (step == 4) {
            pair = Tcl_NewListObj(0, NULL);
            Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(out, len));
            Tcl_ListObjAppendElement(NULL, pair, Tcl_NewBooleanObj(match));
            Tcl_SetObjResult(interp, pair);
        } else if (step == 5) {
            Tcl_SetObjResult(interp, Tcl_NewBooleanObj(match));
        }
    }
    scratch_free(out, TACKY_OTR_SMP_MAX);
    return otr_status(interp, rc, "SMP");
}

/* ---- init ----------------------------------------------------------------- */

#ifdef _WIN32
#define TACKYOTR_EXPORT __declspec(dllexport)
#else
#define TACKYOTR_EXPORT __attribute__((visibility("default")))
#endif

TACKYOTR_EXPORT int
Tackyotr_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_generate", OtrDsaGenerateCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_import", OtrDsaImportCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_export", OtrDsaBytesCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_public", OtrDsaBytesCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_fingerprint", OtrDsaFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_sign", OtrDsaSignCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_verify", OtrDsaVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dsa_free", OtrFreeCmd, (void *) (intptr_t) OTR_DSA, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::fingerprint", OtrFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_new", OtrDhNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_public", OtrDhPublicCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_commit", OtrDhCommitCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_reveal", OtrDhRevealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_agree", OtrDhAgreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_mac", OtrDhMacCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_verify", OtrDhVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_crypt", OtrDhCryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::open_commit", OtrOpenCommitCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_forget", OtrDhForgetCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_check", OtrDhCheckCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::dh_free", OtrFreeCmd, (void *) (intptr_t) OTR_DH, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_new", OtrKeysNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_encrypt", OtrKeysCryptCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_decrypt", OtrKeysCryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_mac", OtrKeysMacCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_verify", OtrKeysVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_reveal", OtrKeysRevealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::keys_free", OtrFreeCmd, (void *) (intptr_t) OTR_KEYS, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_new", OtrSmpNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step1", OtrSmpSecretCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step2a", OtrSmpStepCmd, (void *) (intptr_t) 2, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step2b", OtrSmpSecretCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step3", OtrSmpStepCmd, (void *) (intptr_t) 3, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step4", OtrSmpStepCmd, (void *) (intptr_t) 4, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_step5", OtrSmpStepCmd, (void *) (intptr_t) 5, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::otr::smp_free", OtrFreeCmd, (void *) (intptr_t) OTR_SMP, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
