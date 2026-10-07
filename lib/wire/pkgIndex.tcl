set dir [file dirname [info script]]
package ifneeded tackywire 0.1 [list source [file join $dir tackywire.tcl]]
