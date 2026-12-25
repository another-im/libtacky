# behaviour.tcl -- what the five privacy keys do after the upgrade, for each
# account: the rows' effect on the wire and on what is kept, against the
# installation's values before it. Sourced by check.tcl.

# What each key's value means here: open (1) or private (0). Untouched, the
# documented defaults: strangers 0, calls follow messages, markers 1,
# room markers 0, chat states 1.
proc want_of {key {acc ""}} {
    if {$acc eq ""} { set acc $::JUL }
    set v [want_inst $acc $key]
    if {$v ni {"" default}} { return $v }
    switch -- $key {
        messages_from_strangers { return 0 }
        calls_from_strangers { return [want_of messages_from_strangers $acc] }
        send_chat_markers { return 1 }
        room_markers_public { return 0 }
        send_chat_states { return 1 }
    }
}

proc written_since {acc mark} {
    lrange [[client_of $acc] conn get_written] $mark end
}

set ::BSEQ 0
foreach acc $::ACCS {
    set a [lindex [split $acc @] 0]
    set c [client_of $acc]
    set tag $a-$PHASE

    # messages_from_strangers: a stranger writes.
    set id st-$tag-[incr ::BSEQ]
    set ::EV {}
    feed $acc [j message -from paris-$tag@verona.lit/x -to $acc/$::RES($acc) -type chat -id $id {
        j body -body "a new stranger, $tag"
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$id -by $acc
    }]
    set kept [expr {[llength [lindex [try_call message history -acc $acc -chat paris-$tag@verona.lit -limit 5] 1]] > 0}]
    check "behaviour-$a-messages_from_strangers" [want_of messages_from_strangers $acc] $kept High

    # calls_from_strangers: a stranger rings (XEP-0353 propose).
    set ::EV {}
    set pid pr-$tag-[incr ::BSEQ]
    feed $acc [j message -from capulet-$tag@verona.lit/x -to $acc/$::RES($acc) -type chat -id $pid {
        j propose -ns urn:xmpp:jingle-message:0 -id $pid {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
        }
        j store -ns urn:xmpp:hints
    }]
    set rang [expr {[llength [events_of calls <Incoming*>]] > 0}]
    set blocked [expr {[llength [events_of message <Blocked>]] > 0}]
    check "behaviour-$a-calls_from_strangers" [want_of calls_from_strangers $acc] \
        [expr {$rang ? 1 : ($blocked ? 0 : "neither rang nor blocked")}] High

    # send_chat_markers and send_chat_states: mercutio (a mutual contact)
    # asks for markers and shows chat states.
    set mid mk-$tag-[incr ::BSEQ]
    feed $acc [j message -from $::MER/phone -to $acc/$::RES($acc) -type chat -id $mid {
        j body -body "markable, $tag"
        j markable -ns urn:xmpp:chat-markers:0
        j active -ns http://jabber.org/protocol/chatstates
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$mid -by $acc
    }]
    # mercutio's presence, so a marker may go (he can see ours: both ways)
    feed $acc [j presence -from $::MER/phone -to $acc/$::RES($acc)]
    set mark [llength [$c conn get_written]]
    set rowid ""
    foreach m [lindex [try_call message history -acc $acc -chat $::MER -limit 5] 1] {
        if {[dict getdef $m origin_id ""] eq $mid || [dict getdef $m own_id ""] eq $mid} { set rowid [dict get $m id] }
    }
    if {$rowid eq ""} {
        foreach m [lindex [try_call message history -acc $acc -chat $::MER -limit 1] 1] { set rowid [dict get $m id] }
    }
    catch {acall message mark_displayed -acc $acc -chat $::MER -id $rowid}
    settle 4
    set displayed 0
    foreach s [written_since $acc $mark] {
        if {[dict get $s tag] eq "message" && [llength [xsearch $s displayed -ns urn:xmpp:chat-markers:0]]} { set displayed 1 }
    }
    check "behaviour-$a-send_chat_markers" [want_of send_chat_markers $acc] $displayed High

    set mark [llength [$c conn get_written]]
    catch {acall message chat_state -acc $acc -chat $::MER -state composing}
    settle 4
    set composing 0
    foreach s [written_since $acc $mark] {
        if {[dict get $s tag] eq "message" && [llength [xsearch $s composing]]} { set composing 1 }
    }
    check "behaviour-$a-send_chat_states" [want_of send_chat_states $acc] $composing High
}

# room_markers_public: a public room (no muc_membersonly) gets our read
# markers only at 1. Juliet is in the hall (when the old version could join).
if {[llength [lindex [try_call message history -acc $::JUL -chat $::ROOM?join -limit 1] 1]]} {
    set c [client_of $::JUL]
    set rid rm-$PHASE-[incr ::BSEQ]
    feed $::JUL [j message -from $::ROOM/Mercutio -to $::JUL/$::RES($::JUL) -type groupchat -id $rid {
        j body -body "markable in the hall"
        j markable -ns urn:xmpp:chat-markers:0
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-mer
        j stanza-id -ns urn:xmpp:sid:0 -id rsid-$rid -by $::ROOM
        j origin-id -ns urn:xmpp:sid:0 -id $rid
    }]
    set last [lindex [lindex [try_call message history -acc $::JUL -chat $::ROOM?join -limit 1] 1] end]
    set mark [llength [$c conn get_written]]
    catch {acall message mark_displayed -acc $::JUL -chat $::ROOM?join -id [dict get $last id]}
    settle 4
    set displayed 0
    foreach s [written_since $::JUL $mark] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @type] eq "groupchat"
                && [llength [xsearch $s displayed -ns urn:xmpp:chat-markers:0]]} { set displayed 1 }
    }
    # INFO only: the in-process room gets no marker from 1.3.11 either (a
    # control run of the old tree on its own store), so this harness does
    # not reach the room marker; the gate value is checked above.
    res INFO "behaviour-juliet-room_markers_public" [want_of room_markers_public $::JUL] $displayed
} else {
    res INFO behaviour-juliet-room_markers_public "" "no room rows: not checked"
}
