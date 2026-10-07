# tacky::xmpp: the XMPP primitives the rest of the Tcl tree is written over,
# with no client and no XML in them (the package `xmpp` until 2026-10-07).
#
#   jid.tcl     the `jid` command: JIDs (RFC 7622), parsed, validated and
#               prepared for comparison
#   node.tcl    the stanza node dict {tag ns body tail attrs children} and
#               the `j` builder that makes one
#   xsearch.tcl `xsearch`: search and filter over node dicts
#   forms.tcl   `::tacky::forms::*`: XEP-0004 data forms over node dicts
#   bob.tcl     `::tacky::bob::*`: XEP-0231 bits of binary, the cid, its check,
#               the <data/> node and a store of what an entity serves
#   fail.tcl    `::tacky::xmpp::fail`: the failure rule of an iq handler,
#               which the client's and the component's routers both answer
#               as that stanza error, and `::tacky::xmpp::stanza_error`
#
# Until 2026-10-07 jid.tcl and node.tcl were the packages `jid` and
# `xmppnode`; the commands are the same. xsearch.tcl and forms.tcl (named
# form.tcl then) sat among backend's client modules until the same date,
# although they are pure protocol helpers with no client and no backend in
# them; moved here so a component host can use them without backend.
package provide tacky::xmpp 0.1

source [file join [file dirname [info script]] jid.tcl]
source [file join [file dirname [info script]] node.tcl]
source [file join [file dirname [info script]] xsearch.tcl]
source [file join [file dirname [info script]] forms.tcl]
source [file join [file dirname [info script]] bob.tcl]
source [file join [file dirname [info script]] fail.tcl]
