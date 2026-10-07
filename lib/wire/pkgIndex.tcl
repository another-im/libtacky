set dir [file dirname [info script]]
# The package was `tackywire` (the file tackywire.tcl) until 2026-10-07.
package ifneeded tacky::wire 0.1 [list source [file join $dir wire.tcl]]
