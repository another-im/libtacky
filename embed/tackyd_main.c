/*
 * tackyd_main.c - dist/tackyd: the interpreter libtacky.a carries, running a
 * program written in Tcl on the tacky:: packages, so that the program ships
 * as one executable. dist/tackyd-json (tackyd.c) is the same interpreter
 * running the backend behind the JSON wire instead.
 *
 *   tackyd SCRIPT ?ARG ...?        run SCRIPT with its arguments, as tclsh would
 *   PROGRAM ?ARG ...?              tackyd with a zip attached: its main.tcl
 *
 * The interpreter is the one libtacky.a carries: the static Tcl, every
 * extension of embed/extensions.h initialised in it (each provides its
 * package), and the script tree mounted from .rodata at //zipfs:/libtacky, whose
 * init.tcl puts //zipfs:/libtacky/lib (tcllib's modules and the tacky:: tree)
 * on auto_path and nothing outside zipfs. A program is made by appending a
 * zip of its scripts with a main.tcl at the top to a copy of this file
 * (`zipfs mkzip PROGRAM.zip DIR DIR`, run by tackyd itself, then `cat tackyd
 * PROGRAM.zip > PROGRAM`; not `zipfs mkimg`, which takes the script tree in
 * .rodata for an attached zip and cuts the executable there): it is
 * mounted at //zipfs:/main, main.tcl runs as the startup script, and every
 * argument is the program's ($argv), as tclsh gives a script its arguments.
 * With neither a script nor a program it prints its usage and exits 2: a
 * daemon has no prompt.
 *
 *   tackyd NAME ?ARG ...?          a program the image carries
 *
 * A first argument that is a bare name (lower-case letters, digits and
 * hyphens) with no file of that name beside it runs the image's
 * //zipfs:/libtacky/lib/programs/NAME.tcl (tacky/programs/NAME.tcl in the
 * checkout) with the rest as its $argv, when there is one: `tackyd
 * stickers publish ...` publishes a public sticker pack
 * (tacky/programs/stickers.tcl). A file of that name wins, so a script
 * called `stickers` is still run.
 *
 * A host with extensions of its own names them in one table and links this
 * file's object as it is: embed/tackyd.h.
 */
#include <stdio.h>
#include <string.h>

#include <tcl.h>

#include "extensions.h"
#include "protocols.h"
#include "tackyd.h"

#define DECLARE_INIT(name) extern int name##_Init(Tcl_Interp *);
TACKY_EXTENSIONS(DECLARE_INIT)

extern const unsigned char _binary_scripts_zip_start[];
extern const unsigned char _binary_scripts_zip_end[];

#define MAIN_MOUNT  "//zipfs:/main"
#define MAIN_SCRIPT MAIN_MOUNT "/main.tcl"

#define PROGRAMS "//zipfs:/libtacky/lib/programs/"

/* NAME is a bare program name: [a-z0-9-]+, starting with a letter. */
static int
IsProgramName(const char *name)
{
    if (name[0] < 'a' || name[0] > 'z') return 0;
    for (const char *p = name; *p; p++) {
        if (!((*p >= 'a' && *p <= 'z') || (*p >= '0' && *p <= '9') || *p == '-')) return 0;
    }
    return 1;
}

/* Tcl_Main has taken the first argument as the startup script by now and
 * the image is mounted: a bare name that is no file but one of the image's
 * programs becomes that program. */
static void
BundledProgram(void)
{
    const char *encoding = NULL;
    Tcl_Obj *script = Tcl_GetStartupScript(&encoding);
    Tcl_Obj *path;
    if (script == NULL || !IsProgramName(Tcl_GetString(script))) return;
    if (Tcl_FSAccess(script, 0) == 0) return;
    path = Tcl_ObjPrintf(PROGRAMS "%s.tcl", Tcl_GetString(script));
    Tcl_IncrRefCount(path);
    if (Tcl_FSAccess(path, 0) == 0) Tcl_SetStartupScript(path, "utf-8");
    Tcl_DecrRefCount(path);
}

static int
AppInit(Tcl_Interp *interp)
{
    if (TclZipfs_MountBuffer(interp, _binary_scripts_zip_start,
                             (size_t) (_binary_scripts_zip_end - _binary_scripts_zip_start),
                             "//zipfs:/libtacky", 0) != TCL_OK) {
        return TCL_ERROR;
    }
    Tcl_SetVar2(interp, "tcl_library", NULL, "//zipfs:/libtacky/tcl_library", TCL_GLOBAL_ONLY);
    /* And the environment, which an interpreter created later reads instead
     * (snit compiles its types in one): without it a child looks in the
     * default places, which hold an installed Tcl on a build machine and
     * nothing where a program is shipped. */
    Tcl_SetVar2(interp, "env", "TCL_LIBRARY", "//zipfs:/libtacky/tcl_library", TCL_GLOBAL_ONLY);
    if (Tcl_Init(interp) != TCL_OK) return TCL_ERROR;
    if (SetProtocols(interp) != TCL_OK) return TCL_ERROR;
#define INIT(name) if (name##_Init(interp) != TCL_OK) return TCL_ERROR;
    TACKY_EXTENSIONS(INIT)
#undef INIT
    if (tackyd_packages != NULL) {
        for (const TackydPackage *p = tackyd_packages; p->name != NULL; p++) {
            Tcl_StaticLibrary(interp, p->name, p->init, NULL);
            if (p->init(interp) != TCL_OK) return TCL_ERROR;
        }
    }
    BundledProgram();
    return TCL_OK;
}

int
main(int argc, char **argv)
{
    Tcl_Obj *script;
    int program = 0;
    Tcl_FindExecutable(argv[0]);
    /* A zip attached to this executable is a program: mount it and make its
     * main.tcl the startup script, so that Tcl_Main takes no argument for a
     * script name. No zip, or one without main.tcl: SCRIPT is the first
     * argument. */
    if (TclZipfs_Mount(NULL, Tcl_GetNameOfExecutable(), MAIN_MOUNT, NULL) == TCL_OK) {
        script = Tcl_NewStringObj(MAIN_SCRIPT, -1);
        Tcl_IncrRefCount(script);
        if (Tcl_FSAccess(script, 0) == 0) {
            Tcl_SetStartupScript(script, "utf-8");
            program = 1;
        }
        Tcl_DecrRefCount(script);
    }
    if (!program && (argc < 2 || argv[1][0] == '-')) {
        fprintf(stderr, "usage: %s SCRIPT ?ARG ...?\n"
                "       %s PROGRAM ?ARG ...?   a program of the image: directory, stickers\n"
                "  or a copy with a zip attached whose main.tcl is the program\n", argv[0], argv[0]);
        return 2;
    }
    Tcl_Main(argc, argv, AppInit);
    return 0;
}
