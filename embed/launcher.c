/*
 * launcher.c - the one-file executables' main: a static tclsh (or, with
 * -DWITH_TK, wish) that mounts the zipfs image tcl.mk appends to it at
 * //zipfs:/app and runs //zipfs:/app/main.tcl. tackyd-json and tacky-tk are
 * this, linked with the same archives libtacky.a merges; tackyd_static.c,
 * linked beside it, registers our extensions from a constructor.
 */
#include <tcl.h>
#ifdef WITH_TK
#  include <tk.h>
#endif

#include "static_pkgs.h"

static int AppInit(Tcl_Interp *interp) {
    if (Tcl_Init(interp) == TCL_ERROR) return TCL_ERROR;
#ifdef WITH_TK
    if (Tk_Init(interp) == TCL_ERROR) return TCL_ERROR;
#endif
    return TCL_OK;
}

int main(int argc, char **argv) {
    /* Mounts the appended zip at //zipfs:/app and, when //zipfs:/app/main.tcl
     * exists, makes it the startup script; without this the launcher falls
     * through to the interactive prompt. */
    TclZipfs_AppHook(&argc, &argv);
    Tacky_RegisterBundledPackages(NULL);
#ifdef WITH_TK
    Tk_Main(argc, argv, AppInit);
#else
    Tcl_Main(argc, argv, AppInit);
#endif
    return 0;
}
