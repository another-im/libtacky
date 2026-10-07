# https.tcl - the package `tacky::net`: tacky's network protocols in Tcl,
# https being the only one so far -- tacky's HTTP client, the builtin
# transfer backend's and any Tcl program's. The engine is Tcl over
# `tacky::core::tls` today (rustls and its trust); plain http is accepted
# only from a loopback host, as before.
#
#   client.tcl  the https engine: the handle API (open, start, cancel,
#               close) the transfer object drives, the one-call verbs over
#               it (get, post, put, cancel by id), and the rules both obey
#               (https anywhere, plain http only to this machine, redirects)
#
# Its commands are ::tacky::net::https::*. Until 2026-10-07 the package was
# `tacky::http` (lib/http/client.tcl), then `tacky::https::request`
# (lib/https/request.tcl), then `tacky::https` (tacky/https, this file's
# commands under ::tacky::https::*) for the rest of that day.
package provide tacky::net 0.2

source [file join [file dirname [info script]] client.tcl]
