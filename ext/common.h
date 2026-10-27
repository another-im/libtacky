/*
 * common.h - the shared layer every another-* Tcl extension is built on.
 *
 * Phase 0: settle the binding pattern once. Three rules:
 *
 *  1. Stubs, not direct linking. Every extension is compiled with
 *     -DUSE_TCL_STUBS against libtclstub9.1.a, so one binary loads into any
 *     Tcl 9 interpreter. TACKY_INIT_STUBS does the boilerplate.
 *  2. Bytes, not strings. Anything binary crosses as a Tcl byte array
 *     (Tcl_GetBytesFromObj / Tcl_NewByteArrayObj). Never Tcl_GetString on
 *     ciphertext, keys or serialized state.
 *  3. Errors are Tcl errors. A failing C call sets the interp result to a
 *     message and an -errorcode of the form {TACKY <pkg> <code> <name>}, and
 *     returns TCL_ERROR. Nothing here ever aborts the process.
 *
 * Header-only on purpose: the extensions are separate shared objects (or
 * separate static archives inside libtacky.a) and must not share a runtime.
 */
#ifndef ANOTHER_TCL_H
#define ANOTHER_TCL_H

#include <tcl.h>
#include <stddef.h>
#include <string.h>

/* Tcl 9 made sizes Tcl_Size; older headers do not have it. */
#ifndef TCL_SIZE_MAX
typedef int Tcl_Size;
#endif

/* Init boilerplate. Use as the first statement of <Pkg>_Init. */
#define TACKY_INIT_STUBS(interp, minver)                                       \
    do {                                                                      \
        if (Tcl_InitStubs((interp), (minver), 0) == NULL) return TCL_ERROR;   \
    } while (0)

/*
 * Raise a Tcl error with message `msg` and errorcode {TACKY pkg code name}.
 * `name` is a stable symbolic name for the code so scripts can match on it
 * without knowing the integer. Always returns TCL_ERROR so callers can write
 * `return atcl_error(...)`.
 */
static inline int
atcl_error(Tcl_Interp *interp, const char *pkg, int code, const char *name,
           const char *msg)
{
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TACKY", -1));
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

/*
 * Free a Tcl_DString that held a secret (a password in a frame, a DEK in a
 * keyring document), zeroing its buffer first. Through a volatile pointer, so
 * the stores are not dropped as dead before the free. Only the last buffer:
 * one that grew was copied by Tcl's realloc, and the copy it left behind is
 * Tcl's to free, unwiped; the same bytes also live in the Tcl values they
 * came from.
 */
static inline void
atcl_dstring_wipe_free(Tcl_DString *ds)
{
    volatile char *p = (volatile char *) Tcl_DStringValue(ds);
    Tcl_Size n = Tcl_DStringLength(ds);
    while (n-- > 0) *p++ = 0;
    Tcl_DStringFree(ds);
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
 * Tcl_DictObjGet with a C string key. The key object is held for the lookup
 * and freed after it: Tcl_DictObjGet neither takes nor frees its key, so a
 * bare Tcl_NewStringObj there (refcount 0) leaked one object per lookup
 * (audit 2026-10-27 core L2, the proxy dicts of core.c and net.c). The value
 * found stays owned by `dict`.
 */
static inline int
atcl_dict_get(Tcl_Interp *interp, Tcl_Obj *dict, const char *key, Tcl_Obj **valuePtr)
{
    Tcl_Obj *k = Tcl_NewStringObj(key, -1);
    int rc;
    Tcl_IncrRefCount(k);
    rc = Tcl_DictObjGet(interp, dict, k, valuePtr);
    Tcl_DecrRefCount(k);
    return rc;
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

#endif /* ANOTHER_TCL_H */
