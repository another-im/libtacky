# https.tcl - the package `tacky::https`: tacky's HTTP client in Tcl, the
# builtin transfer backend's and any Tcl program's.
#
#   client.tcl  the engine: the handle API (open, start, cancel, close) the
#               transfer object drives, the one-call verbs over it (get,
#               post, put, cancel by id), and the rules both obey (https
#               anywhere, plain http only to this machine, redirects)
#
# Its commands are ::tacky::https::*. Until 2026-10-07 the package was
# `tacky::http` (lib/http/client.tcl), then `tacky::https::request`
# (lib/https/request.tcl) for the rest of that day.
package provide tacky::https 0.2

source [file join [file dirname [info script]] client.tcl]
