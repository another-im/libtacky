# session_pkg.tcl - packages `tacky::session` so a component host can load
# the XMPP session without taco.
#
# Until 2026-10-07 taco.tcl sourced this directory by a glob, before taco's
# own modules; a component host (lib/xmpp/component) has no taco
# to do that sourcing for it. This file is the package's own entry point:
# `package require tacky::session` (lib/taco/pkgIndex.tcl's second line,
# pointing in here, since Tcl's pkgUnknown scans only one directory level
# below each auto_path entry and lib/taco/session/ cannot carry its own
# index) sources every sibling file, in the same order taco.tcl's glob did
# (lsort), and the package is `provide`d once that is done.
#
# What the session files need to load standalone, checked file by file: no
# snit type, no call into jlog, redact.tcl or any ::taco:: command. sasl.tcl
# calls tcllib's json directly (an OAuth discovery document); stream.tcl and
# session.tcl reach tackycrypto and tackycore through the session's own
# requires below. xmpp (jid.tcl, node.tcl) is required too, for whichever
# file builds or reads a node the way the rest of the tree does.
package require tackycore
package require tackycrypto
package require xmpp
package require json

package provide tacky::session 0.1

apply {{self} {
    foreach f [lsort [glob [file join [file dirname $self] *.tcl]]] {
        if {[file normalize $f] ne $self} { uplevel #0 [list source $f] }
    }
}} [file normalize [info script]]
