/*
 * static_pkgs.h - the packages tcl.mk links into every embedding besides our
 * own: Tcl's Thread (tclwuffs left on 2026-09-29). The shim (tacky.c) and the launcher
 * (launcher.c) register them the same way, so `load {} <Name>` from the
 * image's synthesized pkgIndex.tcl (tclimage.tcl, STATIC_PKGS in tcl.mk)
 * resolves in both. Our extensions are registered beside them: in tacky.c
 * for the archive, in tackyd_static.c for the executables.
 *
 * NULL rather than an interp: a non-NULL interp runs each init proc at once,
 * before Tcl_Init and the mount; NULL registers process-wide and lazily.
 */
#ifndef TACKY_STATIC_PKGS_H
#define TACKY_STATIC_PKGS_H

#include <tcl.h>

extern int Thread_Init(Tcl_Interp *);

static inline void Tacky_RegisterBundledPackages(Tcl_Interp *interp) {
    Tcl_StaticLibrary(interp, "Thread",   Thread_Init,   NULL);
}

#endif /* TACKY_STATIC_PKGS_H */
