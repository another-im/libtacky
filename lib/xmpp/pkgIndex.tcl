set dir [file dirname [info script]]
package ifneeded xmpp 0.1 [list source [file join $dir xmpp.tcl]]
