/*
 * keyring.c - the keyring part of the core extension (ext/core, the
 * package `tacky::core`): the binding of the keyring half of tacky-core
 * (docs/LOCALSTORE.md §3), the <store>.keys file, Argon2id,
 * XChaCha20-Poly1305 and random bytes, through one stateless call.
 *
 * Its own extension until 2026-10-07: the package `tackykeyring` with its
 * commands in ::tackykeyring, then `tacky::keyring::native` (tackykeyring.so,
 * Tackykeyring_Init) until the core/net regrouping later that day folded it
 * into tackycore.so. It provides no package of its own; Tackycore_Init
 * (core.c) creates its three commands, all in namespace
 * ::tacky::core::keyring::native:
 *
 *   tacky::core::keyring::native::call METHOD JSON           -> JSON
 *   tacky::core::keyring::native::lock_profile DIR ?LABEL?   -> handle
 *   tacky::core::keyring::native::unlock_profile HANDLE
 *
 * `call` is the whole binding to the crate: tacky_keyring_call(method,
 * json_in, &json_out). Typing (dicts in and out, base64 for bytes) lives in
 * the Tcl package tacky::core::keyring, so this file never changes when the
 * keyring grows a method. Errors from the Rust side surface as Tcl errors
 * with -errorcode {TACKY tacky::core::keyring::native <code> <NAME>}, NAME
 * the TACKY_KEYRING_E_* constant without its prefix -- ARG, IO,
 * WRONG_SECRET, TAMPERED, PANIC, and OTHER for a code this file does not
 * know -- so scripts can do
 *     if {[lindex $::errorCode 3] eq "WRONG_SECRET"} ...
 * the way every another-* extension reports (ext/common.h).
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
 * Not on Apple or Windows, whose headers expose them by default and where
 * asking for strict POSIX takes flock away again. */
#if !defined(_WIN32) && !defined(__APPLE__)
#  define _POSIX_C_SOURCE 200809L
#  define _DEFAULT_SOURCE 1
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

/* Zero n bytes at p through a volatile pointer, so the stores are not
 * dropped as dead before the free that follows, then free them. */
static void
wipe_free(char *p, size_t n)
{
    volatile char *v = (volatile char *) p;
    while (n-- > 0) *v++ = 0;
    Tcl_Free(p);
}

typedef int (Converter)(Tcl_Interp *, Tcl_Encoding, const char *, Tcl_Size, int,
                        Tcl_EncodingState *, char *, Tcl_Size, int *, int *, int *);

/* SRC (LEN bytes) through CONVERT -- Tcl_UtfToExternal or Tcl_ExternalToUtf,
 * UTF-8 to UTF-8 under Tcl 8's profile, as the Tcl_DString calls this
 * replaced convert -- into one buffer of its own, NUL-terminated; *CAP is
 * its size for wipe_free and *WROTE the converted length. NULL when the
 * conversion fails, which UTF-8 to UTF-8 under that profile does not.
 *
 * One buffer sized from LEN (twice it and some, more than UTF-8 either way
 * ever needs) rather than a Tcl_DString, which grows as the conversion runs
 * and leaves each smaller buffer it outgrew -- a prefix of the document, and
 * so of the passphrase and the DEK in it -- to Tcl's allocator unwiped
 * (review of the C bindings, 2026-10-07, ext/keyring). A conversion that
 * still does not fit is done again into a buffer twice the size, the first
 * wiped and freed. */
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

/* tacky::core::keyring::native::call METHOD JSON -> JSON */
static int
CallCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    char *method, *json, *out = NULL, *text;
    const char *s;
    size_t methodCap, jsonCap, textCap;
    Tcl_Size len, wrote;
    int rc;
    (void) cd;

    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "method json");
    /* JSON is text: UTF-8 proper in (Tcl's own encoding writes NUL as C0 80,
     * and the crate parses genuine UTF-8), UTF-8 out. Binary payloads inside
     * are base64 by contract (LOCALSTORE.md §3). */
    s = Tcl_GetStringFromObj(objv[1], &len);
    method = convert_utf8(Tcl_UtfToExternal, s, len, &methodCap, &wrote);
    s = Tcl_GetStringFromObj(objv[2], &len);
    json = convert_utf8(Tcl_UtfToExternal, s, len, &jsonCap, &wrote);
    if (method == NULL || json == NULL) {
        if (method != NULL) wipe_free(method, methodCap);
        if (json != NULL) wipe_free(json, jsonCap);
        return atcl_error(interp, PKG, TACKY_KEYRING_E_ARG, "ARG", "the method or the document is not text");
    }
    rc = tacky_keyring_call(method, json, &out);
    /* The document carries secrets, DEKs and seal keys as base64 (review
     * 2026-09-29, c L8); the method name does not, and is wiped all the
     * same, being freed by the same call. */
    wipe_free(method, methodCap);
    wipe_free(json, jsonCap);
    if (rc != TACKY_KEYRING_OK) return fail(interp, rc);
    if (out == NULL) {
        return atcl_error(interp, PKG, TACKY_KEYRING_E_PANIC, "PANIC",
                          "tacky_keyring_call returned OK and no document");
    }
    /* Text out, the crate's buffer freed (and zeroed) by the crate. */
    text = convert_utf8(Tcl_ExternalToUtf, out, (Tcl_Size) strlen(out), &textCap, &wrote);
    tacky_keyring_free(out);
    if (text == NULL) {
        return atcl_error(interp, PKG, TACKY_KEYRING_E_PANIC, "PANIC", "the document is not text");
    }
    Tcl_SetObjResult(interp, Tcl_NewStringObj(text, wrote));
    wipe_free(text, textCap);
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
    FILE *f;
    size_t n;
    char buf[256];
    char *nl;
    char *label;
    long pid;

    snprintf(out, outlen, "another process");
#ifdef _WIN32
    f = _wfopen((const wchar_t *) native, L"rb");
#else
    f = fopen((const char *) native, "rb");
#endif
    if (f == NULL) return;
    n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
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
        OVERLAPPED ov;
        memset(&ov, 0, sizeof ov);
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
    Tcl_CreateObjCommand2(interp, "::tacky::core::keyring::native::call",           CallCmd,          NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::keyring::native::lock_profile",   LockProfileCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::keyring::native::unlock_profile", UnlockProfileCmd, NULL, NULL);
    return TCL_OK;
}
