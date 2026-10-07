set dir [file dirname [info script]]
package ifneeded tackydriver 0.1 [list source [file join $dir tackydriver.tcl]]
