# xmpp: the two XMPP primitives the rest of the Tcl tree is written over,
# with no client and no XML in them.
#
#   jid.tcl    the `jid` command: JIDs (RFC 7622), parsed, validated and
#              prepared for comparison
#   node.tcl   the stanza node dict {tag ns body tail attrs children} and
#              the `j` builder that makes one
#
# Until 2026-10-07 these were the packages `jid` and `xmppnode`; the commands
# are the same.
package provide xmpp 0.1

source [file join [file dirname [info script]] jid.tcl]
source [file join [file dirname [info script]] node.tcl]
