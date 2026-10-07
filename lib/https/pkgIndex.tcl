# `tacky::https::request` 0.2 is Tcl (request.tcl, the client half;
# HTTP-TCL.md §3), from a checkout, from the bundled image and from the
# browser worker's tree alike. Until 2026-10-07 the package was `tackyhttp`
# (the file tackyhttp.tcl), then `tacky::http` (lib/http/client.tcl) for the
# rest of that day. The C binding it replaced (ext/tackyhttp, `tackyhttp
# 0.1`, static in libtacky.a as Tackyhttp and shared in
# _build/ext/tackyhttp/) went in HTTP-TCL.md §4.
package ifneeded tacky::https::request 0.2 [list source [file join $dir request.tcl]]
