/*
 * tackycore.h - forwarder. The crate's C ABI headers are
 * native/tacky-core/include/tacky_stream.h (the stream core, the element
 * view, the XML fragments) and tacky_core.h, which includes the rest
 * (tacky_ffi.h: the TLS object, and the frames of `tacky::core` until they
 * go); this file only keeps the include path the extension is built
 * against, as tackykeyring.h does, and declares how tackycore.c reaches the
 * other files of the binding (view.h is the fourth).
 */
#include "../../native/tacky-core/include/tacky_stream.h"
#include "../../native/tacky-core/include/tacky_core.h"

/* docs/LOCALSTORE.md §4: release the acks of every account of the core --
 * everything handed to the host so far is on disk. Declared here as well
 * as in tacky_core.h (a compatible redeclaration), so the extension
 * compiles against a header that predates the call; a mismatch is a
 * compile error, which is the point. */
int tacky_core_durable(TackyCore *c);

/* The `tackyxml` and `tackytls` packages (tackyxml.c, tackytls.c): their
 * commands and their `package provide`, called from Tackycore_Init. A build
 * whose core has no TLS object (the browser's: tacky-core without `net`)
 * defines TACKY_WITHOUT_TLS and leaves tackytls.c out. */
int tackyxml_init(Tcl_Interp *interp);
#ifndef TACKY_WITHOUT_TLS
int tackytls_init(Tcl_Interp *interp);
#endif
