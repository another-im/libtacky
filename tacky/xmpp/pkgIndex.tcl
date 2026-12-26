set dir [file dirname [info script]]
package ifneeded tacky::xmpp 0.1 [list source [file join $dir xmpp.tcl]]
# The folders cannot carry their own pkgIndex.tcl: Tcl's
# pkgUnknown scans only one directory level below each auto_path entry, so
# this index registers them all. Until 2026-10-07 these were the packages
# `xmpp`, `tacky::session` and `backend`, the last two indexed from lib/backend/.
#
# The XMPP session (session/README.md), standing on its own for a host with
# no client.
package ifneeded tacky::xmpp::session 0.1 \
    [list source [file join $dir session session_pkg.tcl]]
# The client: the client object and one module per area.
package ifneeded tacky::xmpp::client 0.1 \
    [list source [file join $dir client installation.tcl]]
# The XEP-0114 component host (services/component/README.md), over tacky::xmpp::session
# with no client.
package ifneeded tacky::xmpp::component 0.1 \
    [list source [file join $dir services component component.tcl]]
# The component's lease (services/component/README.md: The lease): which instance of
# a component holds its connection; a file or SQLite backend.
package ifneeded tacky::xmpp::component::lease 0.1 \
    [list source [file join $dir services component lease.tcl]]
# XEP-0420 Stanza Content Encryption (sce.tcl): the envelope OMEMO 2 encrypts.
# Its own package because it reads and writes XML (tacky::core) and draws
# randomness (tacky::crypto), which tacky::xmpp's files do not.
package ifneeded tacky::xmpp::sce 0.1 [list source [file join $dir base sce.tcl]]
# OTR version 3 (otr-protocol.tcl): the protocol of the secret chats, over
# tacky::crypto's OTR objects; no XMPP in it, so a test or an interop harness
# drives it with no client.
package ifneeded tacky::xmpp::otr 0.1 [list source [file join $dir encryption otr otr-protocol.tcl]]
# MTProto secret chats, MTProto 2.0 end to end (mtproto-protocol.tcl): the TL codec
# and one chat's state machine over tacky::crypto's mtproto commands; no
# XMPP in it, the state a dict its caller keeps.
package ifneeded tacky::xmpp::mtproto 0.1 [list source [file join $dir encryption mtproto mtproto-protocol.tcl]]
# Matrix's end-to-end encryption, the device's side (olm-protocol.tcl): canonical
# JSON and signing, device and cross-signing keys, the Olm and Megolm payload
# checks and the SAS verification, over tacky::olm; no XMPP in it.
package ifneeded tacky::xmpp::matrix 0.1 [list source [file join $dir encryption olm olm-protocol.tcl]]
# https://ns.another.im/megolm/0's rules that need no XMPP (megolm-rules.tcl): the
# ids a JID fixes, what a PEP item must say to be a device, the bytes the
# OMEMO binding signs; over tacky::xmpp::matrix.
package ifneeded tacky::xmpp::megolm 0.1 [list source [file join $dir encryption olm megolm-rules.tcl]]
# XEP-0374 and XEP-0027, the OpenPGP forms of XMPP clients (openpgp-protocol.tcl), over
# tacky::openpgp: keys and bytes in, nodes out; no session, no client, no
# store. The ox module uses it with the account's key, a gateway with its own.
package ifneeded tacky::xmpp::ox 0.1 [list source [file join $dir encryption openpgp openpgp-protocol.tcl]]
# Delta Chat's chatmail messages (networks/deltachat/mail-protocol.tcl): the MIME both ways,
# Autocrypt, SecureJoin's codes and steps, groups; no XMPP in it, the OpenPGP
# layer the caller's key (networks/deltachat/deltachat.tcl, docs/protocol/mail-0.md).
package ifneeded tacky::xmpp::chatmail 0.1 [list source [file join $dir networks deltachat mail-protocol.tcl]]
# The MUC service layer (services/mucservice/README.md): a component's XEP-0045 rooms
# over a backend, and the in-memory backend for tests and small hosts.
package ifneeded tacky::xmpp::mucservice 0.1 \
    [list source [file join $dir services mucservice mucservice.tcl]]
package ifneeded tacky::xmpp::mucservice::mem 0.1 \
    [list source [file join $dir services mucservice membackend.tcl]]
