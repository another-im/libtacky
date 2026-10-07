/*
 * core.h - forwarder. The crate's C ABI headers are
 * tacky-core/include/tacky_core.h (the stream core, the element
 * view, the XML fragments, the JSON view) and tacky_ffi.h (the TLS object and the
 * keyring); this file only keeps the include path the extension is built
 * against, as keyring.h does, and declares how core.c reaches the
 * other files of the binding (view.h is the fourth).
 */
#include "../../tacky-core/include/tacky_core.h"
#include "../../tacky-core/include/tacky_ffi.h"

/* The XML, JSON, keyring and TLS parts of `tacky::core` (xml.c, json.c,
 * keyring.c, tls.c): their commands, created from Tackycore_Init. A build
 * whose core has no TLS object (the browser's: tacky-core without `net`)
 * defines TACKY_WITHOUT_TLS and leaves tls.c out. */
int tackyxml_init(Tcl_Interp *interp);
int tackyjson_init(Tcl_Interp *interp);
int tackykeyring_init(Tcl_Interp *interp);
#ifndef TACKY_WITHOUT_TLS
int tackytls_init(Tcl_Interp *interp);
#endif
