# `tacky::net` 0.2 is Tcl (https.tcl, which sources client.tcl; HTTP-TCL.md
# §3), from a checkout, from the bundled image and from the browser worker's
# tree alike: the library's network protocols, https being the only one so
# far. Until 2026-10-07 the package was `tackyhttp` (the file
# tackyhttp.tcl), then for the rest of that day `tacky::http`
# (lib/http/client.tcl), `tacky::https::request` (lib/https/request.tcl) and
# `tacky::https` (tacky/https).
# The C binding it replaced (ext/tackyhttp, `tackyhttp 0.1`, static in
# libtacky.a as Tackyhttp and shared in _build/ext/tackyhttp/) went in
# HTTP-TCL.md §4.
package ifneeded tacky::net 0.2 [list source [file join $dir https.tcl]]
