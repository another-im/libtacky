/*
 * mtproto.c - the Tcl 9 binding of tacky-mtproto (tacky-mtproto,
 * include/tacky_mtproto.h), the package `tacky::mtproto`: MTProto 2.0's
 * end-to-end encryption, Telegram's secret chats, bytes in and bytes out;
 * the protocol itself is the Tcl package tacky::xmpp::mtproto. Until 1.3
 * these were the commands ::tacky::crypto::mtproto::* of the package
 * tacky::crypto (ext/crypto), the same commands under the same names but
 * the namespace, when MTProto was tacky-crypto's module.
 *
 * p, a, every D-H value and the key are 256 bytes
 * big-endian; X is 0 for what the chat's creator sends, 8 for the other
 * side's (the SENDER's for open); fingerprints are decimal integers.
 *   tacky::mtproto::dh_check P G ?PEER?      -> 1, or CRYPTO "p is not a
 *       safe prime" | "g N is not one of 2 to 7" | "g 5 needs p mod 5 in {1,4}"
 *       (each g's condition so) | "peer value out of range"
 *   tacky::mtproto::dh_keypair P G RANDOM    -> {A GA}, A = 256 OS bytes
 *       XOR RANDOM (messages.dhConfig's), GA = g^A mod p; P and G as dh_check
 *   tacky::mtproto::dh_agree P A PEER        -> KEY, PEER^A mod p
 *   tacky::mtproto::key_fingerprint KEY      -> int64, the last 8 bytes
 *       of SHA-1(KEY) little-endian
 *   tacky::mtproto::seal KEY X TL            -> MSGKEY(16) || CT
 *   tacky::mtproto::open KEY X MSGKEY CT     -> TL, or CRYPTO "message
 *       key mismatch", one text for every failure
 *   tacky::mtproto::ige_new KEY IV encrypt|decrypt -> igeN (AES-256-IGE,
 *       IV 32 bytes c_0 || p_0)
 *   tacky::mtproto::ige_update H BYTES       -> BYTES (whole blocks, the
 *       chain continuing across calls)
 *   tacky::mtproto::ige_free H
 *   tacky::mtproto::file_fingerprint KEY IV  -> int32, md5(KEY || IV)
 *       bytes 0..4 XOR 4..8 little-endian
 *
 *
 * No state but the IGE handles (igeN, this interpreter's) and no JSON.
 * Errors raise with -errorcode {TACKY tacky::mtproto <code> <NAME>}, NAME
 * one of ARG (1), CRYPTO (2) and INTERNAL (4), the codes tacky::crypto
 * used. INTERNAL is no verdict on the input: tacky-mtproto caught a panic
 * of its own or was handed a NULL (a bug on this side, never the peer's
 * forgery).
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and
 * libtacky_mtproto.a (deps.mk); an embedder that links it statically
 * compiles it without the define and registers Tackymtproto_Init.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "tacky_mtproto.h"

#define PKG "tacky::mtproto"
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

/* A call's status as the command's: 0 is TCL_OK, a code an error naming
 * what failed: ARG for a length or argument, INTERNAL for a panic
 * tacky-mtproto caught or a NULL it was handed, CRYPTO for the rest (a
 * group, value or message refused, or no randomness, said so). */
static int
status(Tcl_Interp *interp, int rc, const char *what)
{
    char msg[160];
    int code = E_CRYPTO;
    if (rc == 0) return TCL_OK;
    if (rc == TACKY_MTPROTO_E_ARG || rc == TACKY_MTPROTO_E_LENGTH) {
        code = E_ARG;
    } else if (rc == TACKY_MTPROTO_E_INTERNAL || rc == TACKY_MTPROTO_E_NULL) {
        code = E_INTERNAL;
    }
    if (rc == TACKY_MTPROTO_E_RANDOM) {
        snprintf(msg, sizeof msg, "%s failed: the operating system gave no random bytes", what);
    } else if (code == E_INTERNAL) {
        snprintf(msg, sizeof msg, "%s failed: internal error (tacky-mtproto code %d)", what, rc);
    } else {
        snprintf(msg, sizeof msg, "%s failed (tacky-mtproto code %d)", what, rc);
    }
    return fail(interp, code, msg);
}

/* Bytes of an exact length, or an ARG error. */
static const unsigned char *
fixed(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size want, const char *what)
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

/* ---- MTProto 2.0 end-to-end encryption ---------------------------------------
 *
 * tacky_mtproto.h, for Telegram's secret chats: stateless
 * bytes-in, bytes-out calls (the shared key is the caller's to store), and
 * one handle table (igeN) for the streaming AES-256-IGE cipher a file goes
 * through. The header comment lists the commands.
 */

static void ige_close(void *p) { tacky_mtproto_ige_free((tacky_mtproto_ige_t *) p); }

static atcl_handles *
ige_table(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG "_mtproto_ige", "ige", ige_close);
}

/* g's condition on p as the message says it, or NULL when g is one of 2 to
 * 7 and p meets it (security_guidelines; the same table as
 * tacky-mtproto's, here only to word the error). */
static const char *
mtproto_generator_text(const unsigned char *p, int g, char *buf, size_t n)
{
    static const struct { int m; const char *ok; } cond[8] = {
        { 0, NULL }, { 0, NULL }, { 8, "7" }, { 3, "2" }, { 1, "0" }, { 5, "1,4" }, { 24, "19,23" }, { 7, "3,5,6" },
    };
    unsigned r = 0;
    int i;
    char want[12];
    if (g < 2 || g > 7) {
        snprintf(buf, n, "g %d is not one of 2 to 7", g);
        return buf;
    }
    for (i = 0; i < TACKY_MTPROTO_KEY_LEN; i++) r = (r * 256 + p[i]) % (unsigned) cond[g].m;
    snprintf(want, sizeof want, "%u", r);
    for (const char *s = cond[g].ok; *s; ) {
        size_t len = strcspn(s, ",");
        if (len == strlen(want) && strncmp(s, want, len) == 0) return NULL;
        s += len + (s[len] == ',');
    }
    snprintf(buf, n, "g %d needs p mod %d in {%s}", g, cond[g].m, cond[g].ok);
    return buf;
}

/* The error of a D-H call over p and g that failed with `rc`. */
static int
mtproto_group_error(Tcl_Interp *interp, const unsigned char *p, int g, int rc)
{
    char buf[96];
    const char *text;
    if (rc == TACKY_MTPROTO_E_RANDOM) return fail(interp, E_CRYPTO, "the operating system gave no random bytes");
    if (rc == TACKY_MTPROTO_E_INTERNAL || rc == TACKY_MTPROTO_E_NULL) return status(interp, rc, "the group check");
    text = mtproto_generator_text(p, g, buf, sizeof buf);
    return fail(interp, E_CRYPTO, text ? text : "p is not a safe prime");
}

/* x: 0 or 8, else an ARG error. */
static int
mtproto_side(Tcl_Interp *interp, Tcl_Obj *obj, int *x)
{
    if (Tcl_GetIntFromObj(interp, obj, x) != TCL_OK) return TCL_ERROR;
    if (*x != 0 && *x != 8) return fail(interp, E_ARG, "x must be 0 or 8");
    return TCL_OK;
}

static int
MtprotoDhCheckCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *peer;
    Tcl_Size peerLen;
    int g, rc;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "p g ?peer?");
    /* G first: one value passed as both P and G would have its byte array
     * freed by the integer conversion under `p` (as omemo.c's decrypt). */
    if (Tcl_GetIntFromObj(interp, objv[2], &g) != TCL_OK) return TCL_ERROR;
    if ((p = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_check(p, g, NULL, 0)) != 0) return mtproto_group_error(interp, p, g, rc);
    if (objc == 4) {
        if ((peer = atcl_bytes(interp, objv[3], &peerLen)) == NULL) return TCL_ERROR;
        if ((rc = tacky_mtproto_dh_check(p, g, peer, (size_t) peerLen)) != 0) {
            if (rc == TACKY_MTPROTO_E_INTERNAL || rc == TACKY_MTPROTO_E_NULL) return status(interp, rc, "the peer check");
            return fail(interp, E_CRYPTO, "peer value out of range");
        }
    }
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(1));
    return TCL_OK;
}

static int
MtprotoDhKeypairCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *random;
    unsigned char a[TACKY_MTPROTO_KEY_LEN], ga[TACKY_MTPROTO_KEY_LEN];
    Tcl_Obj *pair[2];
    int g, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "p g random");
    if (Tcl_GetIntFromObj(interp, objv[2], &g) != TCL_OK) return TCL_ERROR;   /* G first, as dh_check */
    if ((p = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((random = fixed(interp, objv[3], TACKY_MTPROTO_KEY_LEN, "the server's random")) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_keypair(p, g, random, a, ga)) != 0) return mtproto_group_error(interp, p, g, rc);
    pair[0] = atcl_new_bytes(a, sizeof a);
    pair[1] = atcl_new_bytes(ga, sizeof ga);
    wipe(a, sizeof a);
    Tcl_SetObjResult(interp, Tcl_NewListObj(2, pair));
    return TCL_OK;
}

static int
MtprotoDhAgreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *a, *peer;
    unsigned char key[TACKY_MTPROTO_KEY_LEN];
    Tcl_Size peerLen;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "p a peer");
    if ((p = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((a = fixed(interp, objv[2], TACKY_MTPROTO_KEY_LEN, "a")) == NULL) return TCL_ERROR;
    if ((peer = atcl_bytes(interp, objv[3], &peerLen)) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_agree(p, a, peer, (size_t) peerLen, key)) != 0) {
        if (rc == TACKY_MTPROTO_E_INTERNAL || rc == TACKY_MTPROTO_E_NULL) return status(interp, rc, "key agreement");
        /* g 4 has no condition on p: this asks about p alone. */
        return fail(interp, E_CRYPTO, tacky_mtproto_dh_check(p, 4, NULL, 0) != 0
                                                      ? "p is not a safe prime" : "peer value out of range");
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    wipe(key, sizeof key);
    return TCL_OK;
}

static int
MtprotoKeyFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_mtproto_key_fingerprint(key)));
    return TCL_OK;
}

static int
MtprotoSealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *tl;
    unsigned char *out;
    Tcl_Size tlLen;
    size_t cap, len = 0;
    int x, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key x tl");
    if (mtproto_side(interp, objv[2], &x) != TCL_OK) return TCL_ERROR;   /* X first, as dh_check's G */
    if ((key = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    if ((tl = atcl_bytes(interp, objv[3], &tlLen)) == NULL) return TCL_ERROR;
    cap = (size_t) tlLen + TACKY_MTPROTO_SEAL_OVERHEAD;
    out = scratch(cap);
    rc = tacky_mtproto_seal(key, x, tl, (size_t) tlLen, out, cap, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, cap);
    return status(interp, rc, "sealing");
}

static int
MtprotoOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *mk, *ct;
    unsigned char *out;
    Tcl_Size ctLen;
    size_t len = 0;
    int x, rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "key x msgKey ciphertext");
    if (mtproto_side(interp, objv[2], &x) != TCL_OK) return TCL_ERROR;   /* X first, as seal */
    if ((key = fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    if ((mk = fixed(interp, objv[3], 16, "the message key")) == NULL) return TCL_ERROR;
    if ((ct = atcl_bytes(interp, objv[4], &ctLen)) == NULL) return TCL_ERROR;
    /* The TL object is shorter than the ciphertext. */
    out = scratch((size_t) ctLen);
    rc = tacky_mtproto_open(key, x, mk, ct, (size_t) ctLen, out, (size_t) ctLen, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, (size_t) ctLen);
    /* One text for every way a message fails to open; what is no verdict on
     * the message (a caught panic: INTERNAL) keeps its own code. */
    if (rc == 0 || rc == TACKY_MTPROTO_E_INVALID) {
        return rc == 0 ? TCL_OK : fail(interp, E_CRYPTO, "message key mismatch");
    }
    return status(interp, rc, "opening");
}

static int
MtprotoIgeNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *dirs[] = { "decrypt", "encrypt", NULL };
    const unsigned char *key, *iv;
    tacky_mtproto_ige_t *c;
    int encrypt;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv encrypt|decrypt");
    if ((key = fixed(interp, objv[1], 32, "the key")) == NULL) return TCL_ERROR;
    if ((iv = fixed(interp, objv[2], 32, "the iv")) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[3], dirs, "direction", 0, &encrypt) != TCL_OK) return TCL_ERROR;
    if ((c = tacky_mtproto_ige_new(key, iv, encrypt)) == NULL) return fail(interp, E_CRYPTO, "no cipher");
    Tcl_SetObjResult(interp, atcl_handle_new(ige_table(interp), c));
    return TCL_OK;
}

static int
MtprotoIgeUpdateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_mtproto_ige_t *c;
    const unsigned char *in;
    unsigned char *out;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "ige bytes");
    if ((c = (tacky_mtproto_ige_t *) atcl_handle_get(interp, ige_table(interp), objv[1], PKG)) == NULL) return TCL_ERROR;
    if ((in = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (len % 16 != 0) return fail(interp, E_ARG, "the input must be whole 16-byte blocks");
    out = scratch((size_t) len);
    rc = tacky_mtproto_ige_update(c, in, (size_t) len, out);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, (size_t) len));
    scratch_free(out, (size_t) len);
    return status(interp, rc, "IGE");
}

static int
MtprotoIgeFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "ige");
    if (atcl_handle_get(interp, ige_table(interp), objv[1], PKG) == NULL) return TCL_ERROR;
    tacky_mtproto_ige_free((tacky_mtproto_ige_t *) atcl_handle_take(ige_table(interp), objv[1]));
    return TCL_OK;
}

static int
MtprotoFileFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "key iv");
    if ((key = fixed(interp, objv[1], 32, "the key")) == NULL) return TCL_ERROR;
    if ((iv = fixed(interp, objv[2], 32, "the iv")) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewIntObj(tacky_mtproto_file_fingerprint(key, iv)));
    return TCL_OK;
}

/* ---- init ----------------------------------------------------------------- */

#ifdef _WIN32
#define TACKYMTPROTO_EXPORT __declspec(dllexport)
#else
#define TACKYMTPROTO_EXPORT __attribute__((visibility("default")))
#endif

TACKYMTPROTO_EXPORT int
Tackymtproto_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::dh_check", MtprotoDhCheckCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::dh_keypair", MtprotoDhKeypairCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::dh_agree", MtprotoDhAgreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::key_fingerprint", MtprotoKeyFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::seal", MtprotoSealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::open", MtprotoOpenCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::ige_new", MtprotoIgeNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::ige_update", MtprotoIgeUpdateCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::ige_free", MtprotoIgeFreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::mtproto::file_fingerprint", MtprotoFileFingerprintCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
