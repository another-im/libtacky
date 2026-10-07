set dir [file dirname [info script]]
package ifneeded tacky::driver 0.1 [list source [file join $dir tackydriver.tcl]]
