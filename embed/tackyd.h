/*
 * tackyd.h - what a host links into tackyd, the interpreter that runs a Tcl
 * program (embed/tackyd_main.c), to have extensions of its own in it.
 *
 *     #include "tackyd.h"
 *     extern int Mine_Init(Tcl_Interp *);
 *     const TackydPackage tackyd_packages[] = {{"Mine", Mine_Init}, {NULL, NULL}};
 *
 * linked with dist/tackyd_main.o and dist/libtacky.a, both as they are:
 *
 *     cc -I<tcl's include> -Iembed -c packages.c mine.c
 *     c++ -o program-run packages.o mine.o dist/tackyd_main.o dist/libtacky.a \
 *         -pthread -ldl -lz -lm -lrt
 *
 * Each Init runs in the program's interpreter after the library's own, before
 * the program's script, and is registered with Tcl_StaticLibrary under its
 * name, so that `load {} Mine` gives it to an interpreter the program makes.
 * An Init that fails ends the program with its message. Without the table,
 * tackyd is what dist/tackyd is.
 */
#ifndef TACKYD_H
#define TACKYD_H

#include <tcl.h>

typedef struct TackydPackage {
    const char *name;              /* the extension's, as `load` spells it */
    int (*init)(Tcl_Interp *);
} TackydPackage;

/* The host's, ended by a NULL name. */
extern const TackydPackage tackyd_packages[] __attribute__((weak));

#endif
