# tacky::xmpp: the XMPP primitives the rest of the Tcl tree is written over,
# with no client and no XML in them (the package `xmpp` until 2026-10-07).
#
#   jid.tcl     the `jid` command: JIDs (RFC 7622), parsed, validated and
#               prepared for comparison
#   node.tcl    the stanza node dict {tag ns body tail attrs children} and
#               the `j` builder that makes one
#   xsearch.tcl `xsearch`: search and filter over node dicts
#   number.tcl  `::tacky::xmpp::isint`, `isdecimal` and `uint`: a number off the
#               wire, read by its length first
#   sha1.tcl    `::tacky::xmpp::sha1` and `sha1hex`: the digest XEPs name things
#               by, tacky::crypto's or, without it, tcllib's
#   forms.tcl   `::tacky::forms::*`: XEP-0004 data forms over node dicts
#   bob.tcl     `::tacky::bob::*`: XEP-0231 bits of binary, the cid, its check,
#               the <data/> node and a store of what an entity serves
#   fail.tcl    `::tacky::xmpp::fail`: the failure rule of an iq handler,
#               which the client's and the component's routers both answer
#               as that stanza error, and `::tacky::xmpp::stanza_error`
#   msglimit.tcl `::tacky::xmpp::msglimit::*`: how large a received message may be
#   share.tcl   `::tacky::xmpp::share::*`: the files a message shares, read and
#               written: XEP-0447 with XEP-0446, XEP-0385, XEP-0066, and the
#               sticker of XEP-0449
#   caps2.tcl   `::tacky::caps2::*`: XEP-0390 Entity Capabilities 2.0, the hash
#               input, hash sets, <c/> and hash nodes (a skeleton since 1.1.6;
#               nothing calls it)
#   tm.tcl      `::tacky::tm::*`: XEP-0434 trust messages and their URI (a
#               skeleton since 1.1.6; nothing calls it)
#   atm.tcl     `::tacky::atm::*`: XEP-0450 automatic trust management over
#               them (a skeleton since 1.1.6; nothing calls it)
#   invite.tcl  `::tacky::invite::*`: XEP-0401 account invitation commands (a
#               skeleton since 1.1.6; nothing calls it)
#
# Until 2026-10-07 jid.tcl and node.tcl were the packages `jid` and
# `xmppnode`; the commands are the same. xsearch.tcl and forms.tcl (named
# form.tcl then) sat among backend's client modules until the same date,
# although they are pure protocol helpers with no client and no backend in
# them; moved here so a component host can use them without backend.
package provide tacky::xmpp 0.1
# The process's clock: every package over this one reads the time and
# sets its timers through `tacky::clock` (tacky/core/clock.tcl).
package require tacky::core::clock

source [file join [file dirname [info script]] jid.tcl]
source [file join [file dirname [info script]] node.tcl]
source [file join [file dirname [info script]] xsearch.tcl]
source [file join [file dirname [info script]] number.tcl]
source [file join [file dirname [info script]] forms.tcl]
source [file join [file dirname [info script]] sha1.tcl]
source [file join [file dirname [info script]] bob.tcl]
source [file join [file dirname [info script]] fail.tcl]
source [file join [file dirname [info script]] share.tcl]
source [file join [file dirname [info script]] msglimit.tcl]
source [file join [file dirname [info script]] caps2.tcl]
source [file join [file dirname [info script]] tm.tcl]
source [file join [file dirname [info script]] atm.tcl]
source [file join [file dirname [info script]] invite.tcl]
