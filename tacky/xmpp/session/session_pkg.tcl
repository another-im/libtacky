# session_pkg.tcl - packages `tacky::xmpp::session` so a component host can
# load the XMPP session without the client.
#
# Until 2026-10-07 the client (then lib/backend/backend.tcl) sourced this directory
# by a glob, before its own modules; a component host (tacky/xmpp/services/component)
# has no client to do that sourcing for it. This file is the package's own
# entry point: `package require tacky::xmpp::session` (tacky/xmpp/pkgIndex.tcl,
# pointing in here, since Tcl's pkgUnknown scans only one directory level
# below each auto_path entry and tacky/xmpp/session/ cannot carry its own
# index) sources the session's files, and the package is `provide`d once that is done. The package was
# `tacky::session` until 2026-10-07.
#
# What the session files need to load standalone, checked file by file: no
# snit type, no call into jlog, redact.tcl or any ::xmpp::client:: command. sasl.tcl
# reads JSON (an OAuth discovery document) with tacky::core::json, and
# stream.tcl and session.tcl reach tacky::crypto and tacky::core, through the
# session's own requires below; nothing from tcllib. tacky::xmpp (jid.tcl, node.tcl) is required too, for whichever
# file builds or reads a node the way the rest of the tree does.
package require tacky::core
package require tacky::crypto
package require tacky::xmpp

package provide tacky::xmpp::session 0.1

apply {{self} {
    # Written out: proxy.tcl is the client's (tacky/xmpp/modules.tcl).
    foreach f {
        bind console csi eyeballs fast pipelining liveness sasl scram session sm stream
    } {
        uplevel #0 [list source [file join [file dirname $self] $f.tcl]]
    }
}} [file normalize [info script]]
