/*
 * protocols.h - the end-to-end encryption protocols built in, told to an
 * interpreter: what both of libtacky.a's entries do before anything loads
 * tacky::core::build (tacky/core/build.tcl), the shim (embed/tacky.c) and
 * the script runner (embed/tackyd_main.c). Without the word a program asks
 * for each protocol's package instead, which Delta Chat, Tcl over OpenPGP's
 * binding, has none of here.
 */
#ifndef TACKY_EMBED_PROTOCOLS_H
#define TACKY_EMBED_PROTOCOLS_H

#include <tcl.h>

/* By their wire names, from the Makefile's TACKY_WITHOUT_<P> and
 * TACKY_WITH_<P>, so `library version` and tacky_protocols() say the same. */
static const char *const ProtocolNames[] = {
#ifndef TACKY_WITHOUT_OMEMO
    "omemo",
#endif
#ifndef TACKY_WITHOUT_OLM
    "olm",
#endif
#ifndef TACKY_WITHOUT_OTR
    "otr",
#endif
#ifndef TACKY_WITHOUT_MTPROTO
    "mtproto",
#endif
#ifdef TACKY_WITH_LIVEKIT
    "livekit",
#endif
#ifdef TACKY_WITH_MATRIXRTC
    "matrixrtc",
#endif
#ifndef TACKY_WITHOUT_OPENPGP
    "openpgp",
#endif
#ifndef TACKY_WITHOUT_CHATMAIL
    "chatmail",
#endif
    NULL
};

/* ::tacky::core::build::compiled, the list above. */
static int SetProtocols(Tcl_Interp *interp) {
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    for (const char *const *p = ProtocolNames; *p; p++) {
        Tcl_ListObjAppendElement(NULL, list, Tcl_NewStringObj(*p, -1));
    }
    if (Tcl_EvalEx(interp, "namespace eval ::tacky::core::build {}", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        Tcl_DecrRefCount(list);
        return TCL_ERROR;
    }
    return Tcl_ObjSetVar2(interp, Tcl_NewStringObj("::tacky::core::build::compiled", -1), NULL, list,
                          TCL_GLOBAL_ONLY | TCL_LEAVE_ERR_MSG) ? TCL_OK : TCL_ERROR;
}

#endif
