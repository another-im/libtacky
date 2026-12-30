# libtacky's own content in a row: what the message module makes of the
# service messages, cards and polls that messages/content.tcl and
# messages/polls.tcl read and write.

# A service message of kind `call` (service-0.md): the call record it
# stands for -- one the gateway did not bridge, missed or busy, or ended
# with its length.
proc ServiceCall {service} {
    set attrs [dict get $service attrs]
    set reason [dict getdef $attrs reason ""]
    set secs [dict getdef $attrs duration 0]
    if {![::tacky::xmpp::isint $secs] || $secs < 0} { set secs 0 }
    dict create type call direction in sid "" reason $reason \
        state [expr {$reason in {missed busy} ? "missed" : "ended"}] \
        duration_ms [expr {$reason in {missed busy} ? 0 : $secs * 1000}] \
        video [expr {[dict getdef $attrs video 0] in {1 true}}]
}

# The content elements a stored row of ours carries again on a retry, each
# with its XEP-0428 fallback: its card, its poll as it stands
# (results are a gateway's, never ours).
proc ContentNodes {row} {
    set out {}
    set card [dict getdef $row contact ""]
    if {$card ne ""} {
        lappend out [content::contact_node $card] [content::fallback_node https://ns.another.im/contact/0]
    }
    set poll [dict getdef $row poll ""]
    if {$poll ne "" && ![catch {dict size $poll}] && [llength [info commands ::tacky_polls::Nodes]]} {
        lappend out {*}[::tacky_polls::Nodes $poll]
    }
    set meeting [meetings::of_row $row]
    if {$meeting ne ""} { lappend out {*}[meetings::invite_nodes $meeting] }
    return $out
}
