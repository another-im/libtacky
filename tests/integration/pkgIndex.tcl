set dir [file dirname [info script]]
package ifneeded tacky::testhelpers::integration 0.1 [list source [file join $dir helpers.tcl]]
package ifneeded tacky::testhelpers::megolm 0.1 [list source [file join $dir megolm_rig.tcl]]
package ifneeded tacky::testhelpers::push 0.1 [list source [file join $dir push_rig.tcl]]
