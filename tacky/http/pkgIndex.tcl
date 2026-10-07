# tacky::http: HTTP/1.1 in Tcl over tacky::core::net's socket and a TLS
# plug (http.tcl, which sources the rest of this directory). Loading it
# loads no C: the core extension is required at the first dial.
package ifneeded tacky::http 0.2 [list source [file join $dir http.tcl]]
