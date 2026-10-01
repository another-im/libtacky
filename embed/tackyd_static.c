/*
 * tackyd_static.c - register our Tcl extensions in the one-file executables
 * (tackyd-json, tacky-tk).
 *
 * The two embeddings need the same static packages (seven, ten with a/v:
 * sqlite3, tackykeyring, tackyxml, tackytls, tackycore, tackyomemo,
 * tclcrypto, and the three tacky-media ones). `tackyhttp` is not among them
 * since 2026-09-29: it is Tcl (lib/tackyhttp), and loads Tackytls at its
 * first https request (HTTP-TCL.md §4).
 * `libtacky.a` registers them from embed/tacky.c, which tcl.mk's `lib` target
 * compiles as the project's shim (LIB_SHIM_SRC). The launchers,
 * embed/launcher.c, register only the interpreter's own set (static_pkgs.h:
 * Thread), so the executables link this file beside them
 * (APP_OBJS in the Makefile). When the launcher was another-zippy's kitsh.c
 * and its package list closed, `tackyd-json` once linked none of them,
 * while the bundled lib/<pkg>/pkgIndex.tcl files still announced `tackykeyring 0.1` and friends as `load {} Tackykeyring` -- the index is
 * guarded on being inside a zipfs image, and both embeddings are. The binary
 * built, and died on the first `package require` with
 *
 *     no library with prefix "Tackymediaaudio" is loaded statically
 *
 * which is the honest error for a daemon whose extensions were never linked in.
 *
 * This file is one of the objects the Makefile hands to the launcher's link
 * (APP_OBJS), and it registers from a constructor so the launcher stays the
 * interpreter's plain main() with nothing of ours to call before Tcl starts.
 * Tcl_StaticLibrary(NULL, ...) only appends to a process-global list under a self-initialising mutex, which is safe before
 * Tcl_CreateInterp -- and NULL rather than an interp for the same reason
 * embed/tacky.c gives: registration stays lazy, so `load {} <Name>` resolves
 * when `package require` asks and not before.
 */

#include <tcl.h>

extern int Sqlite3_Init(Tcl_Interp *);
extern int Tackykeyring_Init(Tcl_Interp *);
extern int Tackyxml_Init(Tcl_Interp *);
extern int Tackytls_Init(Tcl_Interp *);
extern int Tackycore_Init(Tcl_Interp *);
extern int Tackyomemo_Init(Tcl_Interp *);
extern int Tclcrypto_Init(Tcl_Interp *);
#ifndef TACKY_WITHOUT_AV
extern int Tackymediartc_Init(Tcl_Interp *);
extern int Tackymediaaudio_Init(Tcl_Interp *);
extern int Tackymediavideo_Init(Tcl_Interp *);
#endif

__attribute__((constructor)) static void TackydRegisterStaticPackages(void) {
    Tcl_StaticLibrary(NULL, "Sqlite3", Sqlite3_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackykeyring", Tackykeyring_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackyxml", Tackyxml_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackytls", Tackytls_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackycore", Tackycore_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackyomemo", Tackyomemo_Init, NULL);
    /* push.tcl requires tclcrypto at load, so a daemon without it does not
     * boot at all; the archive was already linked in (EXT_STATIC_LIBS). */
    Tcl_StaticLibrary(NULL, "Tclcrypto", Tclcrypto_Init, NULL);
    /* The a/v pair, from the same tacky-media sources the shared ext-tcl9/
     * build uses. The daemon has no calls UI yet, but audio.tcl and video.tcl
     * are sourced by taco at boot and `package require tackymedia::datachannel::audio` has to resolve
     * to something -- and the loud stub is not in the image next to a real
     * index (lib/stubs is, but 0.0 loses to 0.1.0). */
#ifndef TACKY_WITHOUT_AV
    Tcl_StaticLibrary(NULL, "Tackymediartc", Tackymediartc_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackymediaaudio", Tackymediaaudio_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackymediavideo", Tackymediavideo_Init, NULL);
#endif
}
