/*
 * keyring.c - the keyring part of the core extension (ext/core, the
 * package `tacky::core`): the binding of the keyring half of tacky-core
 * (docs/LOCALSTORE.md §3), the <store>.keys file, Argon2id,
 * XChaCha20-Poly1305 and random bytes, one Tcl command per call of the
 * typed C ABI (tacky_keyring_*, tacky-core/src/ffi/keyring.rs).
 *
 * Its own extension until 2026-10-07: the package `tackykeyring` with its
 * commands in ::tackykeyring, then `tacky::keyring::native` (tackykeyring.so,
 * Tackykeyring_Init) until the core/net regrouping later that day folded it
 * into tackycore.so. Until 2026-10-08 the keyring half was one command,
 * `call METHOD JSON -> JSON`, over tacky_keyring_call; the ABI is typed now
 * (the user: "keyring C ABI -- plain C structs needed"), and so is this.
 * It provides no package of its own; Tackycore_Init (core.c) creates its
 * commands, all in namespace ::tacky::core::keyring::native:
 *
 *   exists PATH                         -> 0|1
 *   new PATH SECRET ?PENDING_REKEY?     -> DEK (32 bytes)
 *   info PATH                           -> {slots {..} hardware {..} autolock N pending_rekey 0|1}
 *   unwrap PATH SECRET                  -> {dek DEK autolock_verified 0|1}
 *   check PATH SECRET DEK               (reads only; the errors of unwrap)
 *   set_slot PATH SECRET DEK
 *   clear_slot PATH SLOT ?DEK?
 *   set_autolock PATH SECONDS ?DEK?
 *   set_pending_rekey PATH BOOL
 *   delete PATH
 *   argon2id TEXT SALT M T P            -> 32 bytes
 *   seal KEY NONCE AAD PLAIN            -> bytes
 *   open KEY NONCE AAD SEALED           -> bytes
 *   random N                            -> N bytes
 *   params                              -> {m_kib N t N p N}
 *   lock_profile DIR ?LABEL?            -> handle
 *   unlock_profile HANDLE
 *
 * A SECRET is a dict {kind passphrase|pin|device|pin_device secret TEXT
 * device BYTES}; SLOT is passphrase, pin or device; bytes are byte arrays
 * and text (a path, a passphrase, argon2id's TEXT) is a Tcl string, handed
 * to the library as UTF-8. The typed layer tacky::core::keyring
 * (tacky/core/keyring.tcl) checks its arguments in its own words first.
 * Errors from the Rust side surface as Tcl errors with -errorcode {TACKY
 * tacky::core::keyring::native <code> <NAME>}, NAME the TACKY_KEYRING_E_*
 * constant without its prefix -- ARG, IO, WRONG_SECRET, TAMPERED, PANIC, and
 * OTHER for a code this file does not know -- so scripts can do
 *     if {[lindex $::errorCode 3] eq "WRONG_SECRET"} ...
 * the way every another-* extension reports (ext/common.h); this file's own
 * argument checks raise ARG the same way.
 *
 * Secrets this file copies (a passphrase converted to UTF-8, the DEK and
 * keys the library writes into its arrays, a buffer the library hands out)
 * are zeroed before they are freed or go out of scope. What it cannot reach
 * are the Tcl values the secrets came in or go out as.
 *
 * The other two are not over the FFI at all: they are the profile lock
 * ext/tackystorage/tackystorage.c held until the storage crate went
 * (2026-09-29, LOCALSTORE.md), carried here verbatim because a kernel
 * advisory lock cannot be taken from Tcl. A tacky profile directory holds one
 * accounts.db, the per-account stores and the attachments, and it is built
 * for a single writer -- most sharply because the XMPP resource lives in it
 * (see the comment on LockProfileCmd). The lock states that invariant where
 * every host reaches it, rather than leaving it to each host to remember.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ROBOTS.md §7.1).
 */
/* The extension is built with a strict -std=c11, which leaves glibc hiding
 * everything the profile lock needs: ftruncate and O_CLOEXEC are POSIX.1-2008,
 * and flock is BSD. These must precede every header, so they lead the file.
 * Not on Apple, FreeBSD or Windows, whose headers expose them by default and
 * where asking for strict POSIX takes flock away again. OpenBSD's headers
 * hide flock under _POSIX_C_SOURCE as glibc's do and give it back for
 * _BSD_SOURCE, which glibc reads as _DEFAULT_SOURCE. */
#if !defined(_WIN32) && !defined(__APPLE__) && !defined(__FreeBSD__)
#  define _POSIX_C_SOURCE 200809L
#  define _DEFAULT_SOURCE 1
#  define _BSD_SOURCE 1
#endif

#include "../common.h"
#include "keyring.h"
#include "core.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#  include <windows.h>
#else
#  include <fcntl.h>
#  include <sys/file.h>
#  include <sys/stat.h>
#  include <unistd.h>
#endif

#define PKG "tacky::core::keyring::native"

/* Codes for the two commands that are not FFI calls, so they cannot borrow a
 * TACKY_KEYRING_E_* value. Negative, following atcl_handle_get's own
 * BAD_HANDLE (-1). */
#define TACKYKEYRING_E_LOCK_HELD (-2)
#define TACKYKEYRING_E_LOCK_IO   (-3)

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_KEYRING_E_ARG:          return "ARG";
    case TACKY_KEYRING_E_IO:           return "IO";
    case TACKY_KEYRING_E_WRONG_SECRET: return "WRONG_SECRET";
    case TACKY_KEYRING_E_TAMPERED:     return "TAMPERED";
    case TACKY_KEYRING_E_PANIC:        return "PANIC";
    default:                           return "OTHER";
    }
}

static int
fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, code_name(rc), tacky_keyring_last_error());
}

static int
arg_error(Tcl_Interp *interp, const char *msg)
{
    return atcl_error(interp, PKG, TACKY_KEYRING_E_ARG, "ARG", msg);
}

/* Zero n bytes at p through a volatile pointer, so the stores are not
 * dropped as dead before what follows (a free, the end of a frame). */
static void
wipe(void *p, size_t n)
{
    volatile unsigned char *v = (volatile unsigned char *) p;
    while (n-- > 0) *v++ = 0;
}

static void
wipe_free(char *p, size_t n)
{
    wipe(p, n);
    Tcl_Free(p);
}

typedef int (Converter)(Tcl_Interp *, Tcl_Encoding, const char *, Tcl_Size, int,
                        Tcl_EncodingState *, char *, Tcl_Size, int *, int *, int *);

/* SRC (LEN bytes) through CONVERT -- Tcl_UtfToExternal, UTF-8 to UTF-8
 * under Tcl 8's profile -- into one buffer of its own, NUL-terminated; *CAP
 * is its size for wipe_free and *WROTE the converted length. NULL when the
 * conversion fails, which UTF-8 to UTF-8 under that profile does not.
 *
 * One buffer sized from LEN (twice it and some, more than UTF-8 either way
 * ever needs) rather than a Tcl_DString, which grows as the conversion runs
 * and leaves each smaller buffer it outgrew -- a prefix of the passphrase --
 * to Tcl's allocator unwiped (review of the C bindings, 2026-10-07,
 * ext/keyring). A conversion that still does not fit is done again into a
 * buffer twice the size, the first wiped and freed. */
static char *
convert_utf8(Converter *convert, const char *src, Tcl_Size len, size_t *cap, Tcl_Size *wrote)
{
    Tcl_Encoding utf8 = Tcl_GetEncoding(NULL, "utf-8");
    size_t n = 2 * (size_t) len + 16;
    char *buf = NULL;
    int rc, out = 0;
    for (;;) {
        buf = Tcl_Alloc(n);
        rc = convert(NULL, utf8, src, len,
                     TCL_ENCODING_START | TCL_ENCODING_END | TCL_ENCODING_PROFILE_TCL8,
                     NULL, buf, (Tcl_Size) n, NULL, &out, NULL);
        if (rc != TCL_CONVERT_NOSPACE) break;
        wipe_free(buf, n);
        n *= 2;
    }
    Tcl_FreeEncoding(utf8);
    if (rc != TCL_OK) {
        wipe_free(buf, n);
        return NULL;
    }
    *cap = n;
    *wrote = out;
    return buf;
}

/* A Tcl string as the library takes text: genuine UTF-8 (Tcl's own form
 * writes NUL as C0 80), in a buffer of its own that text_free wipes. */
typedef struct {
    char *buf;
    size_t cap;
    tacky_str_t s;
} Text;

static int
text_get(Tcl_Interp *interp, Tcl_Obj *obj, const char *what, Text *t)
{
    Tcl_Size len, wrote;
    const char *src = Tcl_GetStringFromObj(obj, &len);
    t->buf = convert_utf8(Tcl_UtfToExternal, src, len, &t->cap, &wrote);
    if (t->buf == NULL) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("%s: not text", what));
        Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
        return TCL_ERROR;
    }
    t->s.p = t->buf;
    t->s.len = (size_t) wrote;
    return TCL_OK;
}

static void
text_free(Text *t)
{
    if (t->buf != NULL) wipe_free(t->buf, t->cap);
    t->buf = NULL;
}

/* Bytes of exactly N, or an ARG error naming WHAT. */
static const unsigned char *
fixed_bytes(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size n, const char *what)
{
    Tcl_Size len;
    const unsigned char *p = atcl_bytes(interp, obj, &len);
    char msg[96];
    if (p == NULL) return NULL;
    if (len != n) {
        snprintf(msg, sizeof msg, "%s: %ld bytes, need %ld", what, (long) len, (long) n);
        arg_error(interp, msg);
        return NULL;
    }
    return p;
}

/* A SECRET dict as the ABI's struct, its text in T (text_free it). */
static int
secret_get(Tcl_Interp *interp, Tcl_Obj *dict, tacky_keyring_secret_t *s, Text *t)
{
    static const char *const kinds[] = {"passphrase", "pin", "device", "pin_device", NULL};
    static const int codes[] = {
        TACKY_KEYRING_SECRET_PASSPHRASE, TACKY_KEYRING_SECRET_PIN,
        TACKY_KEYRING_SECRET_DEVICE, TACKY_KEYRING_SECRET_PIN_DEVICE,
    };
    Tcl_Obj *key, *kind = NULL, *text = NULL, *device = NULL;
    int idx;

    t->buf = NULL;
    s->text.p = NULL;
    s->text.len = 0;
    s->device = NULL;
    key = Tcl_NewStringObj("kind", -1);
    Tcl_IncrRefCount(key);
    if (Tcl_DictObjGet(NULL, dict, key, &kind) != TCL_OK) kind = NULL;
    Tcl_SetStringObj(key, "secret", -1);
    if (kind != NULL && Tcl_DictObjGet(NULL, dict, key, &text) != TCL_OK) text = NULL;
    Tcl_SetStringObj(key, "device", -1);
    if (kind != NULL && Tcl_DictObjGet(NULL, dict, key, &device) != TCL_OK) device = NULL;
    Tcl_DecrRefCount(key);
    if (kind == NULL) return arg_error(interp, "secret: expected a dict with a kind");
    if (Tcl_GetIndexFromObj(NULL, kind, kinds, "kind", TCL_EXACT, &idx) != TCL_OK) {
        return arg_error(interp, "secret: unknown kind: expected passphrase, pin, device, pin_device");
    }
    s->kind = codes[idx];
    if (text == NULL && s->kind != TACKY_KEYRING_SECRET_DEVICE) {
        char msg[96];
        snprintf(msg, sizeof msg, "secret: a %s secret needs `secret`, its text", kinds[idx]);
        return arg_error(interp, msg);
    }
    if (device != NULL) {
        s->device = fixed_bytes(interp, device, 32, "secret: the device key");
        if (s->device == NULL) return TCL_ERROR;
    }
    if (text != NULL) {
        if (text_get(interp, text, "secret", t) != TCL_OK) return TCL_ERROR;
        s->text = t->s;
    }
    return TCL_OK;
}

/* PATH as the library takes it. */
static int
path_get(Tcl_Interp *interp, Tcl_Obj *obj, Text *t)
{
    return text_get(interp, obj, "path", t);
}

/* A slot name as its TACKY_KEYRING_SLOT_* bit. */
static int
slot_get(Tcl_Interp *interp, Tcl_Obj *obj, uint32_t *bit)
{
    static const char *const names[] = {"passphrase", "pin", "device", NULL};
    static const uint32_t bits[] = {
        TACKY_KEYRING_SLOT_PASSPHRASE, TACKY_KEYRING_SLOT_PIN, TACKY_KEYRING_SLOT_DEVICE,
    };
    int idx;
    if (Tcl_GetIndexFromObj(NULL, obj, names, "slot", TCL_EXACT, &idx) != TCL_OK) {
        return arg_error(interp, "slot: expected passphrase, pin or device");
    }
    *bit = bits[idx];
    return TCL_OK;
}

/* A count that fits a uint32_t. */
static int
u32_get(Tcl_Interp *interp, Tcl_Obj *obj, const char *what, uint32_t *out)
{
    Tcl_WideInt w;
    char msg[96];
    if (Tcl_GetWideIntFromObj(NULL, obj, &w) != TCL_OK || w < 0 || w > (Tcl_WideInt) UINT32_MAX) {
        snprintf(msg, sizeof msg, "%s: expected a count", what);
        return arg_error(interp, msg);
    }
    *out = (uint32_t) w;
    return TCL_OK;
}

/* The optional DEK argument at objv[i], or NULL when objc stops short. */
static int
optional_dek(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size i, const unsigned char **dek)
{
    *dek = NULL;
    if (objc <= i) return TCL_OK;
    *dek = fixed_bytes(interp, objv[i], 32, "dek");
    return *dek == NULL ? TCL_ERROR : TCL_OK;
}

/* The slot names whose bits are set, in the fixed order. */
static Tcl_Obj *
slot_list(uint32_t bits)
{
    Tcl_Obj *l = Tcl_NewListObj(0, NULL);
    if (bits & TACKY_KEYRING_SLOT_PASSPHRASE) Tcl_ListObjAppendElement(NULL, l, Tcl_NewStringObj("passphrase", -1));
    if (bits & TACKY_KEYRING_SLOT_PIN) Tcl_ListObjAppendElement(NULL, l, Tcl_NewStringObj("pin", -1));
    if (bits & TACKY_KEYRING_SLOT_DEVICE) Tcl_ListObjAppendElement(NULL, l, Tcl_NewStringObj("device", -1));
    return l;
}

/* A buffer the library handed out, as a byte array; wiped and freed by
 * the library. OK with no buffer is a bug reported, never an empty answer. */
static int
take_buffer(Tcl_Interp *interp, uint8_t *out, size_t len, const char *what)
{
    char msg[96];
    if (out == NULL) {
        snprintf(msg, sizeof msg, "%s returned OK and no buffer", what);
        return atcl_error(interp, PKG, TACKY_KEYRING_E_PANIC, "PANIC", msg);
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    tacky_keyring_free(out, len);
    return TCL_OK;
}

/* exists PATH -> 0|1 */
static int
ExistsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    int rc, e = 0;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "path");
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    rc = tacky_keyring_exists(path.s, &e);
    text_free(&path);
    if (rc != TACKY_KEYRING_OK) return fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(e));
    return TCL_OK;
}

/* new PATH SECRET ?PENDING_REKEY? -> DEK */
static int
NewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path, text;
    tacky_keyring_secret_t secret;
    unsigned char dek[32];
    int rc, pending = 0;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "path secret ?pending_rekey?");
    if (objc == 4 && Tcl_GetBooleanFromObj(NULL, objv[3], &pending) != TCL_OK) {
        return arg_error(interp, "pending_rekey: expected a boolean");
    }
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    if (secret_get(interp, objv[2], &secret, &text) != TCL_OK) {
        text_free(&path);
        return TCL_ERROR;
    }
    rc = tacky_keyring_new(path.s, &secret, pending, dek);
    text_free(&path);
    text_free(&text);
    if (rc != TACKY_KEYRING_OK) {
        wipe(dek, sizeof dek);
        return fail(interp, rc);
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(dek, sizeof dek));
    wipe(dek, sizeof dek);
    return TCL_OK;
}

/* info PATH -> dict */
static int
InfoCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    tacky_keyring_info_t info;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "path");
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    memset(&info, 0, sizeof info);
    rc = tacky_keyring_info(path.s, &info);
    text_free(&path);
    if (rc != TACKY_KEYRING_OK) return fail(interp, rc);
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("slots", -1), slot_list(info.slots));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("hardware", -1), slot_list(info.hardware));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("autolock", -1), Tcl_NewWideIntObj((Tcl_WideInt) info.autolock));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("pending_rekey", -1), Tcl_NewBooleanObj(info.pending_rekey != 0));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* unwrap PATH SECRET -> {dek DEK autolock_verified 0|1} */
static int
UnwrapCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path, text;
    tacky_keyring_secret_t secret;
    unsigned char dek[32];
    int rc, verified = 0;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "path secret");
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    if (secret_get(interp, objv[2], &secret, &text) != TCL_OK) {
        text_free(&path);
        return TCL_ERROR;
    }
    rc = tacky_keyring_unwrap(path.s, &secret, dek, &verified);
    text_free(&path);
    text_free(&text);
    if (rc != TACKY_KEYRING_OK) {
        wipe(dek, sizeof dek);
        return fail(interp, rc);
    }
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("dek", -1), atcl_new_bytes(dek, sizeof dek));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("autolock_verified", -1), Tcl_NewBooleanObj(verified != 0));
    wipe(dek, sizeof dek);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* set_slot PATH SECRET DEK, and check, of the same arguments (cd set) */
static int
SetSlotCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path, text;
    tacky_keyring_secret_t secret;
    const unsigned char *p;
    unsigned char dek[32];
    int rc;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "path secret dek");
    /* Copied out at once: secret_get makes objv[2] a dict, which frees the
     * byte array a pointer into objv[3] would point at when the script
     * passed one value for both. */
    if ((p = fixed_bytes(interp, objv[3], 32, "dek")) == NULL) return TCL_ERROR;
    memcpy(dek, p, sizeof dek);
    if (path_get(interp, objv[1], &path) != TCL_OK) {
        wipe(dek, sizeof dek);
        return TCL_ERROR;
    }
    if (secret_get(interp, objv[2], &secret, &text) != TCL_OK) {
        text_free(&path);
        wipe(dek, sizeof dek);
        return TCL_ERROR;
    }
    rc = cd != NULL ? tacky_keyring_check(path.s, &secret, dek)
                    : tacky_keyring_set_slot(path.s, &secret, dek);
    text_free(&path);
    text_free(&text);
    wipe(dek, sizeof dek);
    return rc == TACKY_KEYRING_OK ? TCL_OK : fail(interp, rc);
}

/* clear_slot PATH SLOT ?DEK? */
static int
ClearSlotCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    const unsigned char *dek;
    uint32_t slot;
    int rc;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "path slot ?dek?");
    if (slot_get(interp, objv[2], &slot) != TCL_OK) return TCL_ERROR;
    if (optional_dek(interp, objc, objv, 3, &dek) != TCL_OK) return TCL_ERROR;
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    rc = tacky_keyring_clear_slot(path.s, slot, dek);
    text_free(&path);
    return rc == TACKY_KEYRING_OK ? TCL_OK : fail(interp, rc);
}

/* set_autolock PATH SECONDS ?DEK? */
static int
SetAutolockCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    const unsigned char *dek;
    uint32_t seconds;
    int rc;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "path seconds ?dek?");
    if (u32_get(interp, objv[2], "seconds", &seconds) != TCL_OK) return TCL_ERROR;
    if (optional_dek(interp, objc, objv, 3, &dek) != TCL_OK) return TCL_ERROR;
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    rc = tacky_keyring_set_autolock(path.s, seconds, dek);
    text_free(&path);
    return rc == TACKY_KEYRING_OK ? TCL_OK : fail(interp, rc);
}

/* set_pending_rekey PATH BOOL */
static int
SetPendingRekeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    int rc, pending;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "path pending");
    if (Tcl_GetBooleanFromObj(NULL, objv[2], &pending) != TCL_OK) {
        return arg_error(interp, "pending: expected a boolean");
    }
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    rc = tacky_keyring_set_pending_rekey(path.s, pending);
    text_free(&path);
    return rc == TACKY_KEYRING_OK ? TCL_OK : fail(interp, rc);
}

/* delete PATH */
static int
DeleteCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text path;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "path");
    if (path_get(interp, objv[1], &path) != TCL_OK) return TCL_ERROR;
    rc = tacky_keyring_delete(path.s);
    text_free(&path);
    return rc == TACKY_KEYRING_OK ? TCL_OK : fail(interp, rc);
}

/* argon2id TEXT SALT M T P -> 32 bytes */
static int
Argon2idCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Text text;
    const unsigned char *bytes;
    unsigned char *salt;
    Tcl_Size saltLen;
    uint32_t m, t, p;
    unsigned char key[32];
    int rc;
    (void) cd;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, "text salt m t p");
    /* Copied out at once: the counts' conversions make their values
     * integers, which frees the byte array a pointer into objv[2] would
     * point at when the script passed one value for the salt and a count. */
    if ((bytes = atcl_bytes(interp, objv[2], &saltLen)) == NULL) return TCL_ERROR;
    salt = (unsigned char *) Tcl_Alloc(saltLen > 0 ? (size_t) saltLen : 1);
    memcpy(salt, bytes, (size_t) saltLen);
    if (u32_get(interp, objv[3], "m", &m) != TCL_OK || u32_get(interp, objv[4], "t", &t) != TCL_OK
        || u32_get(interp, objv[5], "p", &p) != TCL_OK
        || text_get(interp, objv[1], "text", &text) != TCL_OK) {
        Tcl_Free((char *) salt);
        return TCL_ERROR;
    }
    rc = tacky_keyring_argon2id(text.s, salt, (size_t) saltLen, m, t, p, key);
    text_free(&text);
    Tcl_Free((char *) salt);
    if (rc != TACKY_KEYRING_OK) {
        wipe(key, sizeof key);
        return fail(interp, rc);
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    wipe(key, sizeof key);
    return TCL_OK;
}

/* seal KEY NONCE AAD PLAIN, open KEY NONCE AAD SEALED -> bytes */
static int
AeadCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int sealing = cd != NULL;
    const unsigned char *key, *nonce, *aad, *msg;
    Tcl_Size aadLen, msgLen;
    uint8_t *out = NULL;
    size_t outLen = 0;
    int rc;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, sealing ? "key nonce aad plain" : "key nonce aad sealed");
    if ((key = fixed_bytes(interp, objv[1], 32, "key")) == NULL) return TCL_ERROR;
    if ((nonce = fixed_bytes(interp, objv[2], 24, "nonce")) == NULL) return TCL_ERROR;
    if ((aad = atcl_bytes(interp, objv[3], &aadLen)) == NULL) return TCL_ERROR;
    if ((msg = atcl_bytes(interp, objv[4], &msgLen)) == NULL) return TCL_ERROR;
    rc = sealing
        ? tacky_keyring_seal(key, nonce, aad, (size_t) aadLen, msg, (size_t) msgLen, &out, &outLen)
        : tacky_keyring_open(key, nonce, aad, (size_t) aadLen, msg, (size_t) msgLen, &out, &outLen);
    if (rc != TACKY_KEYRING_OK) return fail(interp, rc);
    return take_buffer(interp, out, outLen, sealing ? "tacky_keyring_seal" : "tacky_keyring_open");
}

/* random N -> N bytes */
static int
RandomCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint32_t n;
    Tcl_Obj *r;
    unsigned char *p;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "n");
    if (u32_get(interp, objv[1], "n", &n) != TCL_OK) return TCL_ERROR;
    if (n > (1u << 20)) return arg_error(interp, "n: at most 1 MiB at a time");
    /* Straight into the value's own bytes: no copy to wipe. */
    r = Tcl_NewByteArrayObj(NULL, 0);
    p = Tcl_SetByteArrayLength(r, (Tcl_Size) n);
    rc = tacky_keyring_random(p, (size_t) n);
    if (rc != TACKY_KEYRING_OK) {
        Tcl_DecrRefCount(r);
        return fail(interp, rc);
    }
    Tcl_SetObjResult(interp, r);
    return TCL_OK;
}

/* params -> {m_kib N t N p N} */
static int
ParamsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_keyring_params_t p;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    memset(&p, 0, sizeof p);
    rc = tacky_keyring_params(&p);
    if (rc != TACKY_KEYRING_OK) return fail(interp, rc);
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("m_kib", -1), Tcl_NewWideIntObj((Tcl_WideInt) p.m_kib));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("t", -1), Tcl_NewWideIntObj((Tcl_WideInt) p.t));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("p", -1), Tcl_NewWideIntObj((Tcl_WideInt) p.p));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* ---- the profile lock ---------------------------------------------------
 *
 * Why this is here, being the one thing in the file that never reaches the
 * crate.
 *
 * A tacky profile -- the -config-dir, ~/.config/tacky by default -- is shared
 * by every host on the machine: a Qt client, a Tauri shell and
 * tackyd-json all fall through to it, deliberately, so an account added in
 * one is there in the others. What that also shares is the account's XMPP
 * resource, a stable `tacky.<hex>` persisted in accounts.db. Two hosts open at
 * once therefore bind the same full JID, and the server drops one of them.
 *
 * That alone would be survivable, because backend already answers <conflict/> by
 * minting a fresh resource (tacky/xmpp/modules/client.tcl, OnResourceConflict). The
 * reason it is not survivable: reroll_resource persists the new resource into
 * the *shared* store, which is exactly where the rival reads it from, so the
 * two can never diverge -- they take turns knocking each other offline for as
 * long as both run. The escape hatch is disarmed by the very sharing that
 * caused the collision, which is why this is prevented rather than recovered
 * from.
 *
 * A kernel advisory lock, and deliberately not a pidfile: the kernel drops it
 * when the process dies however it dies -- SIGKILL, OOM, or a segfault in a
 * host -- so there is no stale lock to detect and no recovery path to get
 * wrong. A pidfile needs all three, and a recovery path that guesses wrong
 * reintroduces precisely the failure being prevented.
 *
 * Held for the life of the backend instance rather than the process: tacky/xmpp/client/client.tcl
 * takes it in its constructor and drops it in its destructor, so a host that
 * tears one backend down and builds another on the same directory still works,
 * which the tests do. Two *live* backend instances on one profile are the same
 * bug whether they are in one process or two, and both are refused: flock is
 * per open file description, so a second open of the file does not pass even
 * within a process.
 *
 * The file carries the holder's pid and label only so the refusal can name who
 * holds it. Nothing reads it to make a decision, so a torn or stale one costs
 * a vaguer message and nothing else.
 *
 * It is opened without following a link and must be a regular file, or the
 * lock is refused (LOCK_IO) before anything is written: the stamp truncates
 * and rewrites the file, so a symlink planted at <profile>/.lock by anyone
 * who can write the profile directory had the next client start clobber
 * whatever file the link named (review of tacky-crypto and tacky-keyring,
 * 2026-10-07, S8; the keyring's own save refuses the same with O_EXCL).
 * On Windows the same with FILE_FLAG_OPEN_REPARSE_POINT: a reparse point
 * (a symlink or a junction) is opened as itself and refused.
 */

typedef struct {
#ifdef _WIN32
    HANDLE h;
#else
    int fd;
#endif
} ProfileLock;

/* Closing the descriptor is what releases the lock, on both platforms. */
static void
lock_release(void *p)
{
    ProfileLock *L = (ProfileLock *) p;
#ifdef _WIN32
    if (L->h != INVALID_HANDLE_VALUE) CloseHandle(L->h);
#else
    if (L->fd >= 0) close(L->fd);
#endif
    Tcl_Free((char *) L);
}

static atcl_handles *
lock_handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG "_lock", "tackykeyringlock", lock_release);
}

/* Best-effort "<label> (pid N)" for the refusal message. Falls back to
 * something honest whenever the file cannot be read or does not parse.
 * `native` is the path as Tcl_FSGetNativePath gives it: WCHAR on Windows,
 * the system encoding elsewhere. */
static void
lock_holder(const void *native, char *out, size_t outlen)
{
    size_t n = 0;
    char buf[256];
    char *nl;
    char *label;
    long pid;

    snprintf(out, outlen, "another process");
    /* Opened as the lock is: a link (or reparse point) at the name is not
     * followed and anything but a regular file is not read, so the message
     * cannot echo a file planted there by name. */
#ifdef _WIN32
    {
        HANDLE h;
        DWORD got = 0;
        BY_HANDLE_FILE_INFORMATION info;
        h = CreateFileW((const WCHAR *) native, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                        NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
                        NULL);
        if (h == INVALID_HANDLE_VALUE) return;
        if (GetFileType(h) != FILE_TYPE_DISK || !GetFileInformationByHandle(h, &info)
            || (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))
            || !ReadFile(h, buf, (DWORD) (sizeof buf - 1), &got, NULL)) {
            CloseHandle(h);
            return;
        }
        CloseHandle(h);
        n = got;
    }
#else
    {
        struct stat st;
        ssize_t got;
        int fd = open((const char *) native, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) return;
        if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
            close(fd);
            return;
        }
        do {
            got = read(fd, buf, sizeof buf - 1);
        } while (got < 0 && errno == EINTR);
        close(fd);
        if (got <= 0) return;
        n = (size_t) got;
    }
#endif
    buf[n] = '\0';

    nl = strchr(buf, '\n');
    if (nl == NULL) return;
    *nl = '\0';
    pid = strtol(buf, NULL, 10);
    if (pid <= 0) return;

    label = nl + 1;
    nl = strchr(label, '\n');
    if (nl != NULL) *nl = '\0';
    if (*label) snprintf(out, outlen, "%s (pid %ld)", label, pid);
    else        snprintf(out, outlen, "pid %ld", pid);
}

/* Stamp the holder in. Failure here is not an error: the lock is already
 * held, and this only feeds a future message. */
static void
lock_stamp(ProfileLock *L, const char *label)
{
    char buf[256];
    long pid;
    int n;

#ifdef _WIN32
    pid = (long) GetCurrentProcessId();
#else
    pid = (long) getpid();
#endif
    n = snprintf(buf, sizeof buf, "%ld\n%s\n", pid, label);
    if (n < 0) return;
    if (n > (int) sizeof buf - 1) n = (int) sizeof buf - 1;
#ifdef _WIN32
    {
        DWORD wrote = 0;
        SetFilePointer(L->h, 0, NULL, FILE_BEGIN);
        SetEndOfFile(L->h);
        WriteFile(L->h, buf, (DWORD) n, &wrote, NULL);
    }
#else
    if (ftruncate(L->fd, 0) != 0) return;
    if (lseek(L->fd, 0, SEEK_SET) == (off_t) -1) return;
    if (write(L->fd, buf, (size_t) n) < 0) return;
#endif
}

/* tacky::core::keyring::native::lock_profile DIR ?LABEL? -> handle */
static int
LockProfileCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *pathObj;
    const char *path;
    const void *native;
    const char *label;
    ProfileLock *L;
    char holder[192];
    char msg[512];
    (void) cd;

    if (objc != 2 && objc != 3) {
        return atcl_wrong_args(interp, 1, objv, "dir ?label?");
    }
    label = (objc == 3) ? Tcl_GetString(objv[2]) : "libtacky";

    pathObj = Tcl_ObjPrintf("%s/.lock", Tcl_GetString(objv[1]));
    Tcl_IncrRefCount(pathObj);
    path = Tcl_GetString(pathObj);
    /* The OS gets the path in its own form, not Tcl's UTF-8: the ANSI
     * CreateFileA read that in the code page, so a profile under a user
     * name that is not ASCII was a path that does not exist and backend would
     * not start. WCHAR on Windows, the system encoding elsewhere; owned by
     * pathObj. `path` stays for the messages. */
    native = Tcl_FSGetNativePath(pathObj);
    if (native == NULL) {
        snprintf(msg, sizeof msg, "cannot open %s: not a path", path);
        Tcl_DecrRefCount(pathObj);
        return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
    }

    L = (ProfileLock *) Tcl_Alloc(sizeof *L);

#ifdef _WIN32
    /* Shared for reading so a refused starter can still name the holder. */
    L->h = CreateFileW((const WCHAR *) native, GENERIC_READ | GENERIC_WRITE,
                       FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                       OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (L->h == INVALID_HANDLE_VALUE) {
        snprintf(msg, sizeof msg, "cannot open %s", path);
        Tcl_Free((char *) L);
        Tcl_DecrRefCount(pathObj);
        return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
    }
    {
        BY_HANDLE_FILE_INFORMATION info;
        if (GetFileType(L->h) != FILE_TYPE_DISK || !GetFileInformationByHandle(L->h, &info)
            || (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))) {
            CloseHandle(L->h);
            snprintf(msg, sizeof msg, "cannot lock %s: not a regular file", path);
            Tcl_Free((char *) L);
            Tcl_DecrRefCount(pathObj);
            return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
        }
    }
    {
        /* The lock is on one byte far past the stamp (offset 2^32), not on
         * byte 0: a LockFileEx range is mandatory on Windows, so a lock on
         * byte 0 made lock_holder's read of the stamp fail, and every
         * refusal said "another process" instead of naming the holder
         * (review of the C bindings, earlier N8; audit of 2026-10-08).
         * Locking past the end of a file is allowed and writes nothing. */
        OVERLAPPED ov;
        memset(&ov, 0, sizeof ov);
        ov.OffsetHigh = 1;
        if (!LockFileEx(L->h,
                        LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY,
                        0, 1, 0, &ov)) {
            CloseHandle(L->h);
            lock_holder(native, holder, sizeof holder);
            snprintf(msg, sizeof msg, "%s is already open by %s",
                     Tcl_GetString(objv[1]), holder);
            Tcl_Free((char *) L);
            Tcl_DecrRefCount(pathObj);
            return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_HELD, "LOCK_HELD", msg);
        }
    }
#else
    /* O_CLOEXEC so an exec'd child cannot outlive us still holding it;
     * O_NOFOLLOW so a link at the name is refused (ELOOP), not followed;
     * O_NONBLOCK so a FIFO planted there cannot hold the open, and the
     * fstat below refuses it and every other file that is not regular. */
    L->fd = open((const char *) native, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (L->fd < 0) {
        snprintf(msg, sizeof msg, "cannot open %s: %s", path, strerror(errno));
        Tcl_Free((char *) L);
        Tcl_DecrRefCount(pathObj);
        return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
    }
    {
        struct stat st;
        if (fstat(L->fd, &st) != 0 || !S_ISREG(st.st_mode)) {
            close(L->fd);
            snprintf(msg, sizeof msg, "cannot lock %s: not a regular file", path);
            Tcl_Free((char *) L);
            Tcl_DecrRefCount(pathObj);
            return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
        }
    }
    if (flock(L->fd, LOCK_EX | LOCK_NB) != 0) {
        int e = errno;
        close(L->fd);
        Tcl_Free((char *) L);
        if (e == EWOULDBLOCK || e == EAGAIN) {
            lock_holder(native, holder, sizeof holder);
            snprintf(msg, sizeof msg, "%s is already open by %s",
                     Tcl_GetString(objv[1]), holder);
            Tcl_DecrRefCount(pathObj);
            return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_HELD, "LOCK_HELD", msg);
        }
        snprintf(msg, sizeof msg, "cannot lock %s: %s", path, strerror(e));
        Tcl_DecrRefCount(pathObj);
        return atcl_error(interp, PKG, TACKYKEYRING_E_LOCK_IO, "LOCK_IO", msg);
    }
#endif

    lock_stamp(L, label);
    Tcl_DecrRefCount(pathObj);
    Tcl_SetObjResult(interp, atcl_handle_new(lock_handles(interp), L));
    return TCL_OK;
}

/* tacky::core::keyring::native::unlock_profile HANDLE */
static int
UnlockProfileCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    atcl_handles *hs = lock_handles(interp);
    ProfileLock *L;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (atcl_handle_get(interp, hs, objv[1], PKG) == NULL) return TCL_ERROR;
    L = (ProfileLock *) atcl_handle_take(hs, objv[1]);
    lock_release(L);
    return TCL_OK;
}

/* The keyring's commands, created from Tackycore_Init (core.h). */
int
tackykeyring_init(Tcl_Interp *interp)
{
    static const struct {
        const char *name;
        Tcl_ObjCmdProc2 *proc;
        void *cd;
    } cmds[] = {
        {"exists", ExistsCmd, NULL},
        {"new", NewCmd, NULL},
        {"info", InfoCmd, NULL},
        {"unwrap", UnwrapCmd, NULL},
        {"set_slot", SetSlotCmd, NULL},
        {"check", SetSlotCmd, (void *) "check"},
        {"clear_slot", ClearSlotCmd, NULL},
        {"set_autolock", SetAutolockCmd, NULL},
        {"set_pending_rekey", SetPendingRekeyCmd, NULL},
        {"delete", DeleteCmd, NULL},
        {"argon2id", Argon2idCmd, NULL},
        {"seal", AeadCmd, (void *) "seal"},
        {"open", AeadCmd, NULL},
        {"random", RandomCmd, NULL},
        {"params", ParamsCmd, NULL},
        {"lock_profile", LockProfileCmd, NULL},
        {"unlock_profile", UnlockProfileCmd, NULL},
    };
    size_t i;
    for (i = 0; i < sizeof cmds / sizeof cmds[0]; i++) {
        Tcl_Obj *name = Tcl_ObjPrintf("::tacky::core::keyring::native::%s", cmds[i].name);
        Tcl_IncrRefCount(name);
        Tcl_CreateObjCommand2(interp, Tcl_GetString(name), cmds[i].proc, cmds[i].cd, NULL);
        Tcl_DecrRefCount(name);
    }
    return TCL_OK;
}
