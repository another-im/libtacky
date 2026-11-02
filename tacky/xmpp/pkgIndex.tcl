set dir [file dirname [info script]]
package ifneeded tacky::xmpp 0.1 [list source [file join $dir xmpp.tcl]]
# session/, client/ and component/ cannot carry their own pkgIndex.tcl: Tcl's
# pkgUnknown scans only one directory level below each auto_path entry, so
# this index registers all four. Until 2026-10-07 these were the packages
# `xmpp`, `tacky::session` and `backend`, the last two indexed from lib/backend/.
#
# The XMPP session (session/README.md), standing on its own for a host with
# no client.
package ifneeded tacky::xmpp::session 0.1 \
    [list source [file join $dir session session_pkg.tcl]]
# The client: the client object and one module per area.
package ifneeded tacky::xmpp::client 0.1 \
    [list source [file join $dir client client.tcl]]
# The XEP-0114 component host (component/README.md), over tacky::xmpp::session
# with no client.
package ifneeded tacky::xmpp::component 0.1 \
    [list source [file join $dir component component.tcl]]
# The people directory (directory/README.md): a component over
# tacky::xmpp::component with a SQLite store of its own.
package ifneeded tacky::xmpp::directory 0.1 \
    [list source [file join $dir directory directory.tcl]]
# XEP-0420 Stanza Content Encryption (sce.tcl): the envelope OMEMO 2 encrypts.
# Its own package because it reads and writes XML (tacky::core) and draws
# randomness (tacky::crypto), which tacky::xmpp's files do not.
package ifneeded tacky::xmpp::sce 0.1 [list source [file join $dir sce.tcl]]
# OTR version 3 (otr.tcl): the protocol of the secret chats, over
# tacky::crypto's OTR objects; no XMPP in it, so a test or an interop harness
# drives it with no client.
package ifneeded tacky::xmpp::otr 0.1 [list source [file join $dir otr.tcl]]
# MTProto secret chats, MTProto 2.0 end to end (mtproto.tcl): the TL codec
# and one chat's state machine over tacky::crypto's mtproto commands; no
# XMPP in it, the state a dict its caller keeps.
package ifneeded tacky::xmpp::mtproto 0.1 [list source [file join $dir mtproto.tcl]]
# Matrix's end-to-end encryption, the device's side (matrix.tcl): canonical
# JSON and signing, device and cross-signing keys, the Olm and Megolm payload
# checks and the SAS verification, over tacky::olm; no XMPP in it.
package ifneeded tacky::xmpp::matrix 0.1 [list source [file join $dir matrix.tcl]]
# Signal chats through a gateway, the end-to-end layer (signal.tcl, since
# 1.2.0): the Signal Protocol session over tacky::omemo's ratchet, Signal's
# Content and padding, the device's and the gateway's XML, safety numbers;
# no XMPP I/O in it.
package ifneeded tacky::xmpp::signal 0.1 [list source [file join $dir signal.tcl]]
