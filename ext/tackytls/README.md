# tackytls

TLS for Tcl 9 as a stacked channel (`tacky::tls::import`, `::socket`,
`::handshake`, `::status`; the reference is the header comment of
`tackytls.c`), over tacky-core's sans-io TLS client (`tacky_tls_*`,
native/tacky-core/src/ffi/tls.rs). It is the transport under the transfers'
HTTP client, lib/tackyhttp, which stays Tcl over a plain socket
(HTTP-TCL.md §1-§2): the XMPP connection's own roots and anchors, from Tcl.

The object below never blocks or touches a descriptor, so the Tcl event loop
drives it exactly as it drives a plain socket: the channel reads ciphertext
from the layer below, feeds it, and writes out what the object hands back.
The object is not synchronised (one thread at a time); a Tcl channel lives
on one thread, so the channel needs no lock of its own.

The suites (`tests/`, and tests/taco/test_tackyhttp.tcl for the HTTP client
above) talk to `tls-test-server`, tacky-core's example HTTPS peer
(native/tacky-core/examples/tls_test_server.rs, `make tls-test-server`).
