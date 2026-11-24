/*
 * mls.c - the Tcl 9 binding of tacky-mls (tacky-mls, include/tacky_mls.h),
 * the package `tacky::mls`: Messaging Layer Security (RFC 9420) for group
 * chats, one device's state behind a handle.
 *
 *   tacky::mls::call OP ?ARG ...?   -> a list of byte strings
 *
 * the crate's one entry, its words passed through:
 *
 *   new IDENTITY | load STATE          -> {H}
 *   free H
 *   save H                             -> {STATE}  (every secret is in it)
 *   identity H | signature_key H       -> {BYTES}
 *   set_identity H IDENTITY            (for what is made from now on)
 *   key_package H ?LAST?               -> {KEYPACKAGE REF}  (LAST 1: a last-resort one)
 *   forget_key_package H REF           (one replaced: its welcome opens no more)
 *   key_package_identity KEYPACKAGE    -> {IDENTITY KEY}  (it verifies)
 *   key_package_ref KEYPACKAGE         -> {REF}
 *   welcome_refs WELCOME               -> {REF ...}  (the packages it is for)
 *   create H GROUP
 *   has H GROUP                        -> {1|0}
 *   epoch H GROUP                      -> {N}
 *   members H GROUP                    -> {IDENTITY KEY ...}
 *   leaves H GROUP                     -> {INDEX IDENTITY KEY ...}
 *   own_leaf H GROUP                   -> {INDEX}
 *   commit H GROUP N KEYPACKAGE*N LEAF ...
 *                                      -> {COMMIT WELCOME}  (pending; adds, or
 *                                         removes, or neither: an update;
 *                                         WELCOME empty when nobody is added)
 *   delete H GROUP                     (the group forgotten)
 *   add H GROUP KEYPACKAGE ...         -> {COMMIT WELCOME}  (pending)
 *   remove H GROUP IDENTITY ...        -> {COMMIT}          (pending)
 *   merge H GROUP                      -> {EPOCH}  (our pending commit counts)
 *   discard H GROUP                    (another commit came first)
 *   welcome_sender H WELCOME GROUP     -> {IDENTITY KEY EPOCH}  (who signed it; nothing
 *                                         changes; refused for another group)
 *   welcome_members H WELCOME GROUP    -> {INDEX IDENTITY KEY ...}  (the leaves of
 *                                         the group it would join; nothing changes)
 *   join H WELCOME GROUP               -> {GROUP}  (replaces a group of that id; refused,
 *                                         nothing changed, for another group)
 *   encrypt H GROUP PLAINTEXT          -> {MESSAGE}
 *   peek MESSAGE                       -> {GROUP EPOCH HANDSHAKE}
 *   process H MESSAGE                  -> {application SENDER PLAINTEXT}
 *                                       | {commit EPOCH ACTIVE COMMITTER} | {proposal}
 *
 * and the Delivery Service's half (a MUX component, docs/protocol/mux-mls-1.md
 * there), over services kept under their own handles:
 *
 *   service_new IDENTITY | service_restore SECRET  -> {S}
 *   service_secret S                   -> {SECRET}  (the signature key: keep it)
 *   service_free S
 *   service_signature_key S | service_external_sender S -> {BYTES}
 *   service_create S GROUPINFO ?TREE? ?GROUP? -> {GROUP EPOCH LEAVES}  (external_senders
 *                                         exactly this service, SelfRemove required; a group
 *                                         held already, or not GROUP, refused)
 *   service_has S GROUP                -> {1|0}
 *   service_peek MESSAGE               -> {GROUP EPOCH commit|proposal|application
 *                                         member|external|new_member_commit|... INDEX}
 *   service_stage S MESSAGE            -> {commit EPOCH EXTERNAL LEAF COMMITTER "REMOVED"
 *                                         MEMBERS PATHCREDENTIAL N
 *                                         (KIND FROM INDEX BYREF LEAF CREDENTIAL)*N
 *                                         (IDENTITY REF LAST)...}
 *                                       | {proposal KIND FROM INDEX LEAF CREDENTIAL}  (held until:)
 *   service_accept S GROUP ?GROUPINFO? ?TREE? ?SIGNERJID? -> {EPOCH}  (the GroupInfo of
 *                                         this ciphersuite, with external_pub, signed by a
 *                                         leaf naming SIGNERJID)   service_discard S GROUP
 *   service_hold_remove S GROUP LEAF   -> {PROPOSAL}  (an external Remove, held)
 *   service_group_info S GROUP         -> {GROUPINFO TREE INLINE}
 *   service_held S GROUP               -> {KIND FROM INDEX LEAF ...}
 *   service_leaves S GROUP             -> {INDEX IDENTITY KEY ...}
 *   service_epoch S GROUP              -> {N}
 *   service_save S GROUP -> {STATE}    service_load S STATE -> {GROUP EPOCH}
 *   service_forget S GROUP
 *
 * A refusal's reason starts with conflict:, invalid:, invalid-group-info: or
 * not-acceptable: where the caller's error table needs to tell them apart.
 *
 * tacky/xmpp/mls.tcl gives them names. An operation that fails raises with
 * -errorcode {TACKY tacky::mls 2 CRYPTO} and the crate's reason; a call that
 * cannot be read at all, {TACKY tacky::mls 1 ARG}.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and
 * libtacky_mls.a (deps.mk); an embedder that links it statically compiles
 * it without the define and registers Tackymls_Init.
 */
#include <stdint.h>
#include <string.h>

#include "../common.h"
#include "tacky_mls.h"

#define PKG "tacky::mls"
#define PKG_VERSION "0.1"

static int
fail(Tcl_Interp *interp, int code, const char *msg)
{
    static const char *names[] = { "OK", "ARG", "CRYPTO" };
    return atcl_error(interp, PKG, code, names[code], msg);
}

static int
CallCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    TackyMlsBytes *args;
    uint8_t *out = NULL;
    size_t outLen = 0, pos = 0;
    Tcl_Size i, argc;
    Tcl_Obj *list;
    int rc;
    (void) cd;

    if (objc < 2) return atcl_wrong_args(interp, 1, objv, "op ?arg ...?");
    argc = objc - 2;
    args = (TackyMlsBytes *) Tcl_Alloc(sizeof(TackyMlsBytes) * (size_t) (argc + 1));
    for (i = 0; i < argc; i++) {
        Tcl_Size len;
        const unsigned char *p = atcl_bytes(interp, objv[i + 2], &len);
        if (p == NULL) {
            Tcl_Free((char *) args);
            return TCL_ERROR;
        }
        args[i].ptr = p;
        args[i].len = (size_t) len;
    }
    rc = tacky_mls_call(Tcl_GetString(objv[1]), args, (size_t) argc, &out, &outLen);
    Tcl_Free((char *) args);
    if (rc != 0 && rc != 1) return fail(interp, 1, "the call could not be read");

    list = Tcl_NewListObj(0, NULL);
    while (pos + 4 <= outLen) {
        size_t n = ((size_t) out[pos] << 24) | ((size_t) out[pos + 1] << 16) | ((size_t) out[pos + 2] << 8) | (size_t) out[pos + 3];
        pos += 4;
        if (n > outLen - pos) break;
        Tcl_ListObjAppendElement(NULL, list, atcl_new_bytes(out + pos, (Tcl_Size) n));
        pos += n;
    }
    tacky_mls_free(out, outLen);
    if (rc == 1) {
        Tcl_Obj *why = NULL;
        int code;
        Tcl_IncrRefCount(list);
        Tcl_ListObjIndex(NULL, list, 0, &why);
        code = fail(interp, 2, why != NULL ? Tcl_GetString(why) : "failed");
        Tcl_DecrRefCount(list);
        return code;
    }
    Tcl_SetObjResult(interp, list);
    return TCL_OK;
}

#ifdef USE_TCL_STUBS
#define TACKYMLS_EXPORT DLLEXPORT
#else
#define TACKYMLS_EXPORT
#endif

TACKYMLS_EXPORT int
Tackymls_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::mls::call", CallCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
