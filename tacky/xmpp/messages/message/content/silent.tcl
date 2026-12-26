# https://ns.another.im/hints/0, its <silent/>: a message to be announced
# quietly.

# https://ns.another.im/hints/0 (docs/protocol/hints-0.md): the marker a silent
# message carries beside everything else, outside any encryption.
proc SilentEl {} {
    j silent -ns https://ns.another.im/hints/0
}

# The stanza with the silent marker as a direct child, once.
proc WithSilent {stanza} {
    if {[IsSilent $stanza]} { return $stanza }
    dict lappend stanza children [SilentEl]
    return $stanza
}

# Whether a message asks to be announced quietly: https://ns.another.im/hints/0's
# <silent/> (or its old namespace, tacky_message OLD_HINTS) or XEP-0334's
# proposed <no-notify/>, as a direct child (one
# inside an encryption is never read: outside.tcl SERVER_SIDE drops it from
# the decrypted message).
proc IsSilent {msgNode} {
    foreach c [dict getdef $msgNode children {}] {
        set tag [dict get $c tag]
        set ns [dict get $c ns]
        if {($tag eq "silent" && $ns in [list https://ns.another.im/hints/0 \
                    [dict get $::tacky_message::OLD_HINTS silent]])
                || ($tag eq "no-notify" && $ns eq "urn:xmpp:hints")} { return 1 }
    }
    return 0
}
