# net.tcl - the package `tacky::core::net`: tacky's network protocols in
# Tcl, https being the only one so far -- tacky's HTTP client, the builtin
# transfer backend's and any Tcl program's. The C extension `tacky::core`
# makes the ::tacky::core::net namespace itself, with three children:
# `socket` (`connect`, `cancel`), `tls` (`import`, `status`, ...) and this
# package's own engine, `http` (http.tcl, sourced below). The engine dials
# with `tacky::core::net::socket::connect` (the stream core's resolve and
# connect) and, for an https URL, wraps the channel it gets back in TLS
# (the handle's `-tls`, `tacky::core::net::tls::import` by default); plain
# http wraps nothing and is accepted only from a loopback host, as before.
# tacky::core itself is not required here at the top: the engine loads it
# lazily, at the first dial of any kind (a build with no sockets at all,
# the browser worker, has this package without the command and fails every
# dial cleanly rather than hang).
#
#   http.tcl   the engine: the handle API (open, start, cancel, close) the
#              transfer object drives, the one-call verbs over it (get,
#              post, put, cancel by id), and the rules both obey (https
#              anywhere, plain http only to this machine, redirects)
#
# Its commands are ::tacky::core::net::http::*. Until 2026-10-07 the
# package was `tacky::http` (lib/http/client.tcl), then
# `tacky::https::request` (lib/https/request.tcl), then `tacky::https`
# (tacky/https, this file's commands under ::tacky::https::*), then
# `tacky::net` (tacky/net, commands ::tacky::net::https::*), then this
# package under ::tacky::core::net::https::* -- all for part of that day.
package provide tacky::core::net 0.2

source [file join [file dirname [info script]] http.tcl]
