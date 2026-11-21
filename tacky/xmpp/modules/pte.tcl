# ::xmpp::client::pte - XEP-0477 Pubsub Targeted Encryption: the wrapper.
#
# A PEP or pubsub item whose payload is encrypted carries, in the payload's
# place, one element
#   <encrypted xmlns='urn:xmpp:pte:0' by='<publisher bare JID>'
#              type='<mechanism namespace>'>
#     ...the mechanism's own element...
#   </encrypted>
# and what the mechanism's element decrypts to is the item's real payload.
# `by` and `type` are both required (XEP-0477 §3); a client that reads or
# writes these advertises urn:xmpp:pte:0 in its disco#info (pte_seal.tcl
# does, beside https://ns.another.im/sealed/1, the mechanism of its own it speaks).
#
# Two mechanisms are spoken here:
#   https://ns.another.im/sealed/1  our own (pte_seal.tcl, whose header says it all,
#       ::xmpp::client::pte_seal): a content key sealed to each own device's
#       long-lived drafts key and the whole signed by the publishing
#       device's OMEMO identity. Every device reads it again at every
#       connect, which is what the account's state nodes (mutes, pins,
#       tags, drafts) need.
#   urn:xmpp:omemo:2       an OMEMO 2 <encrypted/> (omemo.tcl encrypt_item /
#       decrypt_item). The ratchet opens it once per device and never again
#       (XEP-0477 §4: forward secrecy), so it fits an item read once -- a
#       notification, a one-shot share -- and not state a device re-reads.
# `pubsub openItem` / `pubsub encryptItem` (pubsub.tcl) dispatch on `type`.
#
# This file is only the wrapper; it decides nothing about trust.
#   ::xmpp::client::pte::wrap $by $type $inner    -> the <encrypted/> node
#   ::xmpp::client::pte::unwrap $node             -> {by B type T inner N}, or an
#       error {TACKY_PTE MALFORMED} naming one fixed reason
#   ::xmpp::client::pte::find $itemNode           -> the item's <encrypted/> child of
#       urn:xmpp:pte:0, "" when it has none

namespace eval ::xmpp::client::pte {
    variable NS urn:xmpp:pte:0
    # The mechanisms spoken here, by their `type`.
    variable SEALED https://ns.another.im/sealed/1
    variable OMEMO2 urn:xmpp:omemo:2
}

proc ::xmpp::client::pte::wrap {by type inner} {
    variable NS
    if {$by eq "" || $type eq ""} {
        return -code error -errorcode {TACKY_PTE MALFORMED} "a PTE element needs both by and type"
    }
    return [j encrypted -ns $NS -by $by -type $type { j #as-is $inner }]
}

proc ::xmpp::client::pte::unwrap {node} {
    variable NS
    if {![dict exists $node tag] || [dict get $node tag] ne "encrypted"
            || [dict get $node ns] ne $NS} {
        Malformed "not a PTE element"
    }
    set by [xsearch $node -get @by]
    set type [xsearch $node -get @type]
    if {$by eq ""} { Malformed "no by" }
    if {[catch {jid valid $by} ok] || !$ok || [jid resource $by] ne ""} {
        Malformed "by is not a bare JID"
    }
    if {$type eq ""} { Malformed "no type" }
    set inner [dict get $node children]
    if {[llength $inner] != 1} { Malformed "not one mechanism element" }
    return [dict create by $by type $type inner [lindex $inner 0]]
}

proc ::xmpp::client::pte::find {itemNode} {
    variable NS
    if {$itemNode eq "" || ![dict exists $itemNode children]} { return "" }
    foreach c [dict get $itemNode children] {
        if {[dict get $c tag] eq "encrypted" && [dict get $c ns] eq $NS} { return $c }
    }
    return ""
}

proc ::xmpp::client::pte::Malformed {reason} {
    return -level 2 -code error -errorcode {TACKY_PTE MALFORMED} $reason
}
