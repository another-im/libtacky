/* tackyd_host.c - a host's own extension in tackyd (embed/tackyd.h), for
 * tests/tackyd_program.tcl. */
#include "tackyd.h"

static int
HostCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[])
{
    (void) cd; (void) objc; (void) objv;
    /* The library's packages are there before a host's Init runs. */
    Tcl_SetObjResult(interp, Tcl_GetVar2Ex(interp, "::tackyd_host_saw", NULL, TCL_GLOBAL_ONLY));
    return TCL_OK;
}

static int
Tackydhost_Init(Tcl_Interp *interp)
{
    if (Tcl_GetVar2Ex(interp, "env", "TACKYD_HOST_FAIL", TCL_GLOBAL_ONLY) != NULL) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("the host's extension refuses", -1));
        return TCL_ERROR;
    }
    if (Tcl_EvalEx(interp, "set ::tackyd_host_saw [package provide tacky::core]", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    Tcl_CreateObjCommand(interp, "tackydhost", HostCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, "tackydhost", "1.0");
}

const TackydPackage tackyd_packages[] = {{"Tackydhost", Tackydhost_Init}, {NULL, NULL}};
