/*
 * tackycore.h - forwarder. The crate's C ABI headers are
 * tacky-core/include/tacky_stream.h (the stream core, the element
 * view, the XML fragments, the JSON view) and tacky_ffi.h (the TLS object and the
 * keyring); this file only keeps the include path the extension is built
 * against, as tackykeyring.h does, and declares how tackycore.c reaches the
 * other files of the binding (view.h is the fourth).
 */
#include "../../tacky-core/include/tacky_stream.h"
#include "../../tacky-core/include/tacky_ffi.h"

/* The XML, JSON and TLS parts of `tacky::core` (tackyxml.c, tackyjson.c,
 * tackytls.c): their commands, created from Tackycore_Init. A build
 * whose core has no TLS object (the browser's: tacky-core without `net`)
 * defines TACKY_WITHOUT_TLS and leaves tackytls.c out. */
int tackyxml_init(Tcl_Interp *interp);
int tackyjson_init(Tcl_Interp *interp);
#ifndef TACKY_WITHOUT_TLS
int tackytls_init(Tcl_Interp *interp);
#endif
