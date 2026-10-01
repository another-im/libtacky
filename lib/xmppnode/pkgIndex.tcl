set dir [file dirname [info script]]
package ifneeded xmppnode 0.1 [list source [file join $dir xmppnode.tcl]]
