# What the catch-up and the message module's bounded memories cost per
# connect, counted rather than timed (ROBOTS.md): the store's queries, the
# calls a pass makes, and whether a dict or list is changed in place. Each
# test asserts the answer too, so a cheaper pass that answered otherwise
# fails here. bench_perf_m.tcl times the same paths.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set pm_common [tacky_env -mock conn -account $acc -capture-emit 1]

namespace eval ::pm {}

# The qualified name of the message module's instance variable $name.
proc pm_var {name} { lindex [$::_client message info vars $name] 0 }
proc pm_signals {name} { lindex [$::_client message sealedsignals info vars $name] 0 }

# Run $body counting the calls of the procs in $procs (a list of qualified
# names); returns {name count ...} in their order.
proc pm_count {procs body} {
    set ::pm::calls {}
    foreach p $procs {
        dict set ::pm::calls $p 0
        mock_trace add {*}$p enter [list apply {{p cmd op} { dict incr ::pm::calls $p }} $p]
    }
    try {
        uplevel 1 $body
    } finally {
        foreach p $procs {
            mock_trace remove {*}$p enter [list apply {{p cmd op} { dict incr ::pm::calls $p }} $p]
        }
    }
    return $::pm::calls
}

# The object pointer `representation` reports for $value.
proc pm_ptr {value} {
    regexp {object pointer at (0x[0-9a-f]+)} [tcl::unsupported::representation $value] -> p
    return $p
}

proc pm_msg {args} {
    dict merge {timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello server_id "" own_id "" raw_xml ""} $args
}

proc pm_result {id from stamp body args} {
    set to [expr {[dict exists $args to] ? [dict get $args to] : $::acc}]
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type chat -from $from -to $to -id o-$id {
                j body -body $body
                if {[dict exists $args nick]} {
                    j nick -ns http://jabber.org/protocol/nick -body [dict get $args nick]
                }
            }
        }
    }
}

# The ISO stamp $s seconds into 2024.
proc pm_stamp {s} {
    clock format [expr {1704067200 + $s}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

# M01
# ---- M01: the room walks' line -------------------------------------------

# The session up, its account run still out (its query unanswered).
proc pm_ready {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
}

# The MAM queries written, oldest first.
proc pm_mam_iqs {} {
    lmap st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] eq ""} continue
        set st
    }
}

# The archive answering the MAM query $iq with $results and a <fin/>.
proc pm_answer {iq results {complete true}} {
    tacky_mam_answer $iq $results $complete
}

# The archive refusing the MAM query $iq for now.
proc pm_refuse {iq} {
    tacky_mam_fail $iq
}

# Answer the account run's queries with empty complete pages as they come,
# until it asks nothing new: the run settles.
proc pm_settle_account {} {
    tacky_mam_until_quiet pm_account_iq {apply {{iq} { pm_answer $iq {} }}}
}

# The account's anchor from an earlier session: alice's row at the start
# of 2024, so a connect's run peeks from just before it, then walks on.
proc pm_anchor {} {
    $::_client message messagestore store [list [pm_msg chat_jid alice@example.com \
        timestamp 1704067200000000 server_id s0]]
}

# The account's own query still unanswered, the latest.
proc pm_account_iq {} {
    set found ""
    foreach iq [pm_mam_iqs] { if {[xsearch $iq -get @to] eq ""} { set found $iq } }
    return $found
}

# Join $room (a bare room JID): our self-presence comes back, and the room's
# peek -- the query with a <before/> -- is refused, so its walk is put in
# the walks' line.
proc pm_join_refused {room} {
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    foreach iq [pm_mam_iqs] {
        if {[xsearch $iq -get @to] eq $room
            && [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before] ne ""} {
            set peek $iq
        }
    }
    pm_refuse $peek
}

# The rooms' walk queries (no <before/>) in the order they went, by the
# room's local part.
proc pm_walks {} {
    set out {}
    foreach iq [pm_mam_iqs] {
        set to [xsearch $iq -get @to]
        if {$to eq "" || [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before] ne ""} continue
        lappend out [lindex [split $to @] 0]
    }
    return $out
}

# Answer each room walk as it is asked, oldest first, until none is
# waiting: every walk ends with an empty complete page.
proc pm_walk_all {} {
    tacky_mam_until_quiet pm_next_room_query {apply {{iq} { pm_answer $iq {} }}} 100
}

# The oldest room query not yet answered, "" when none.
proc pm_next_room_query {} {
    foreach iq [pm_mam_iqs] {
        if {[xsearch $iq -get @to] ne "" && ![tacky_mam_answered $iq]} { return $iq }
    }
    return ""
}

proc pm_room_row {room ts} {
    $::_client message messagestore store [list [pm_msg chat_jid $room \
        from_jid [string range $room 0 end-5]/n timestamp $ts server_id s-$room-$ts]]
}

test perf-m01-room-walks-read-each-room-s-stamp-once \
    {the room walks put in line by their refused peeks go out newest room first, two at a time, once the account run has settled; and each room's newest stamp is read a bounded number of times, not once per pick} \
    {*}$pm_common -body {
        set rooms {}
        for {set i 0} {$i < 20} {incr i} {
            # Every third room is not one of ours here; the rest hold a row
            # each, room 7 and room 13 at one stamp.
            if {$i % 3 == 0} continue
            lappend rooms room$i@muc.example.com
            pm_room_row room$i@muc.example.com?join [expr {$i == 13 ? 7000000 : $i * 1000000}]
        }
        pm_ready
        foreach r $rooms { pm_join_refused $r }
        set beforeSettle [pm_walks]
        set calls [pm_count {{::tacky_messagestore maxTimestamp}} {
            pm_settle_account
            pm_walk_all
        }]
        list $beforeSettle [pm_walks] \
            [expr {[dict get $calls {::tacky_messagestore maxTimestamp}] <= 2 * [llength $rooms]}]
    } -result {{} {room19 room17 room16 room14 room11 room10 room8 room7 room13 room5 room4 room2 room1} 1}

test perf-m01-a-room-left-and-queued-again-is-weighed-anew \
    {a room that leaves the line and comes back after newer rows landed is picked by its new stamp, not the one read before it left} \
    {*}$pm_common -body {
        set saved $::tacky_message::MaxRoomWalks
        set ::tacky_message::MaxRoomWalks 1
        try {
            pm_room_row a@muc.example.com?join 5000000
            pm_room_row b@muc.example.com?join 3000000
            pm_room_row c@muc.example.com?join 4000000
            pm_ready
            foreach r {a b c} { pm_join_refused $r@muc.example.com }
            pm_settle_account
            # One walk at a time: a's is out, b and c wait, b behind c.
            set first [pm_walks]
            $::_client conn feed [j presence -type unavailable -from b@muc.example.com/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation member
                    j status -code 110
                }
            }]
            update
            pm_room_row b@muc.example.com?join 9000000
            pm_join_refused b@muc.example.com
            pm_walk_all
        } finally {
            set ::tacky_message::MaxRoomWalks $saved
        }
        list $first [pm_walks]
    } -result {a {a b c}}

# M02
# ---- M02: the XEP-0490 items still waiting --------------------------------

proc pm_mds_event {itemId sid} {
    $::_client conn feed [j message -from $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $itemId {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id $sid
                    }
                }
            }
        }
    }]
}

proc pm_read {chat} { dict get [tacky message own_read -acc $::acc -chat $chat] timestamp }

# The SQL statements $script runs on the account's store.
proc pm_statements {script} {
    set db [[$::_client message messagestore cget -store] db]
    set ::pm::stmts 0
    $db trace {apply {{sql} { incr ::pm::stmts }}}
    try {
        uplevel 1 $script
    } finally {
        $db trace {}
    }
    return $::pm::stmts
}

test perf-m02-the-waiting-items-are-looked-for-fifty-at-a-time \
    {the store answers the stamps of the rows the waiting XEP-0490 items name in a statement per fifty, not one each, "" for an item whose row it does not hold} \
    {*}$pm_common -body {
        $::_client message messagestore store [list [pm_msg chat_jid peer3@example.com \
            from_jid peer3@example.com/pc timestamp 3000000 server_id seen3]]
        set out {}
        foreach n {5 100 250} {
            set pairs {}
            for {set i 0} {$i < $n} {incr i} {
                lappend pairs peer$i@example.com [expr {$i == 3 ? "seen3" : "never$i"}]
            }
            set st [pm_statements {
                set ts [$::_client message messagestore readPointTsMany $pairs]
            }]
            lappend out $st [llength $ts] [lindex $ts 3] [lindex $ts 4]
        }
        set out
    } -result {1 5 3000000 {} 2 100 3000000 {} 5 250 3000000 {}}

test perf-m02-waiting-items-keep-waiting-for-their-rows \
    {after a page that brought none of their rows the waiting XEP-0490 items still wait: a later page bringing one's row moves its chat's read point} \
    {*}$pm_common -body {
        pm_anchor
        pm_ready
        for {set i 0} {$i < 120} {incr i} { pm_mds_event peer$i@example.com never$i }
        # The peek: nothing of theirs.
        pm_answer [pm_account_iq] [list [pm_result z1 zed@example.com/x [pm_stamp 9] other]] false
        set before [pm_read peer77@example.com]
        # The walk: the row item 77 names.
        pm_answer [pm_account_iq] [list [pm_result never77 peer77@example.com/x [pm_stamp 10] late]]
        list $before [expr {[pm_read peer77@example.com] > 0}] [pm_read peer78@example.com]
    } -result {0 1 0}

test perf-m02-an-item-resolves-whichever-way-its-row-came \
    {a waiting item is answered at the next page by a row stored since by any path -- stored directly, handed over by a history transfer that told nobody -- though that page brought nothing of its chat} \
    {*}$pm_common -body {
        pm_mds_event bob@example.com b1
        pm_mds_event carol@example.com c1
        pm_mds_event dave@example.com d1
        # Stored by the store's own `store` (any module's path).
        $::_client message messagestore store [list [pm_msg chat_jid bob@example.com \
            from_jid bob@example.com/pc timestamp 2000000 server_id b1]]
        # Handed over by another device of ours (devicehistory.tcl): no messagestore:<Inserted>, and a transfer that
        # fails midway sends no <CatchupDone> either.
        $::_client message messagestore adoptAllTransferred [list [dict merge \
            [::tacky_backup::EmptyRow] [dict create chat_jid carol@example.com timestamp 3000000 \
                from_jid carol@example.com body x server_id c1 origin_id oc1 \
                encryption omemo kind message]]] 7
        set before [list [pm_read bob@example.com] [pm_read carol@example.com]]
        # A session's peek page that brought nothing of theirs.
        pm_anchor
        pm_ready
        pm_answer [pm_account_iq] [list [pm_result z1 zed@example.com/x [pm_stamp 9] other]] false
        list $before [pm_read bob@example.com] [pm_read carol@example.com] [pm_read dave@example.com]
    } -result {{0 0} 2000000 3000000 0}

test perf-m02-a-confirmed-send-answers-a-waiting-item \
    {an item naming our own message, still pending here, is answered when the archive's copy confirms it} \
    {*}$pm_common -body {
        $::_client message messagestore store [list [pm_msg chat_jid erin@example.com \
            from_jid $::acc/res own_id own1 origin_id own1 server_status pending timestamp 4000000 body mine]]
        pm_mds_event erin@example.com e1
        set before [pm_read erin@example.com]
        pm_anchor
        pm_ready
        pm_answer [pm_account_iq] [list \
            [j result -ns urn:xmpp:mam:2 -id e1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [pm_stamp 4]
                    j message -type chat -from $::acc/res -to erin@example.com -id own1 {
                        j body -body mine
                        j origin-id -ns urn:xmpp:sid:0 -id own1
                    }
                }
            }]] false
        list $before [expr {[pm_read erin@example.com] > 0}]
    } -result {0 1}

# M03
# ---- M03: the stored row a walk from a stamp continues after --------------

# CatchupFromStart over chats chat0..chatN-1, chat$i holding archived rows
# at the stamps $stamps($i); {after sweepFloor archivedIdsBelow-calls-from-
# StoredCursorBelow}.
proc pm_from_start {rows anchorTs} {
    set newest {}
    foreach {chat ts sid} $rows {
        $::_client message messagestore store [list [pm_msg chat_jid $chat \
            from_jid $chat/x timestamp $ts server_id $sid]]
        if {![dict exists $newest $chat] || $ts > [dict get $newest $chat]} { dict set newest $chat $ts }
    }
    set newest [lsort -stride 2 -index 0 $newest]
    set ::pm::inside 0
    set ::pm::below 0
    set w1 [list apply {{cmd op} { incr ::pm::inside }}]
    set w2 [list apply {{args} { incr ::pm::inside -1 }}]
    set w3 [list apply {{cmd op} { if {$::pm::inside} { incr ::pm::below } }}]
    mock_trace add ::tacky_message_walkstarts storedBelow enter $w1
    mock_trace add ::tacky_message_walkstarts storedBelow leave $w2
    mock_trace add ::tacky_messagestore archivedIdsBelow enter $w3
    try {
        set acc [$::_client message CatchupFromStart [dict create anchorTs $anchorTs newest $newest]]
    } finally {
        mock_trace remove ::tacky_message_walkstarts storedBelow enter $w1
        mock_trace remove ::tacky_message_walkstarts storedBelow leave $w2
        mock_trace remove ::tacky_messagestore archivedIdsBelow enter $w3
    }
    list [dict getdef $acc after ""] [dict getdef $acc sweepFloor ""] $::pm::below
}

test perf-m03-the-walk-s-stored-cursor-asks-the-newest-chats-only \
    {a walk from a stamp continues after the newest stored row at or under it, found by asking the chats newest first and stopping where no chat can hold a newer one} \
    {*}$pm_common -body {
        set rows {}
        for {set i 0} {$i < 30} {incr i} {
            lappend rows chat$i@example.com [expr {1000000000 + $i * 1000000}] s$i
        }
        # The anchor far above every row: the newest chat's row is the one.
        pm_from_start $rows 9000000000000
    } -result {s29 1029000000 1}

test perf-m03-the-stored-cursor-is-the-one-every-chat-gives \
    {over chats whose newest rows lie above the stamp, below it and at one stamp, the row found is the newest at or under the stamp, and of two at one stamp the chat first in the map's order} \
    {*}$pm_common -body {
        set out {}
        expr {srand(7)}
        for {set round 0} {$round < 3} {incr round} {
            set rows {}
            for {set i 0} {$i < 12} {incr i} {
                set n [expr {1 + int(rand() * 4)}]
                for {set k 0} {$k < $n} {incr k} {
                    # Coarse stamps, so chats share them.
                    set ts [expr {(1000 + int(rand() * 20)) * 1000000 + $round * 100000000}]
                    lappend rows r$round-c$i@example.com $ts r$round-c$i-$k
                }
            }
            set anchor [expr {(1010 + $round * 100) * 1000000 + 60000000}]
            lassign [pm_from_start $rows $anchor] after floor
            # By hand: every chat asked, ties to the first in key order.
            set from [expr {$anchor - [set ::tacky_message::AnchorMarginUs]}]
            set best ""
            set bestTs ""
            foreach chat [lsort -unique [lmap {c t s} $rows { set c }]] {
                lassign [$::_client message messagestore archivedIdsBelow $chat [expr {$from + 1}] 1] sid sts
                if {$sid ne "" && ($bestTs eq "" || $sts > $bestTs)} { set best $sid; set bestTs $sts }
            }
            lappend out [expr {$after eq $best && ($best eq "" || $floor == $bestTs)}]
        }
        set out
    } -result {1 1 1}

# M05
# ---- M05: signals held for keys -------------------------------------------

# SealedSignal answering {wait keys} for the chats in ::pm::waiting, clear
# for the rest, counting its calls per chat.
proc pm_stub_seal {} {
    mock_rename ::tacky_message_sealedsignals form form.real
    mock_proc ::tacky_message_sealedsignals form {chatJid content} {
        dict incr ::pm::sealAsked $chatJid
        if {$chatJid in $::pm::waiting} { return {wait keys} }
        return clear
    }
}
proc pm_unstub_seal {} {
    mock_rename ::tacky_message_sealedsignals form {}
    mock_rename ::tacky_message_sealedsignals form.real form
}
proc pm_markers_to {chat} {
    set out {}
    foreach s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message" || [jid bare [xsearch $s -get @to]] ne $chat} continue
        lappend out [xsearch $s displayed -ns urn:xmpp:chat-markers:0 -get @id]
    }
    return $out
}

test perf-m05-a-peer-s-keys-try-that-peer-s-held-signals-alone \
    {omemo saying one peer's keys came tries that peer's held signals alone, sending them in order, and arms the hold's timer once; the others stay held in their order} \
    {*}$pm_common -body {
        set ::pm::waiting {alice@example.com bob@example.com}
        set ::pm::sealAsked {}
        pm_stub_seal
        try {
            for {set i 0} {$i < 10} {incr i} {
                $::_client message SendMarker bob@example.com displayed urn:xmpp:chat-markers:0 b$i bob@example.com
            }
            foreach i {0 1 2} {
                $::_client message SendMarker alice@example.com displayed urn:xmpp:chat-markers:0 a$i alice@example.com
            }
            $::_client conn clear
            set ::pm::sealAsked {}
            set ::pm::waiting {bob@example.com}
            set n [pm_count {{::tacky_message_sealedsignals ArmTimer}} {
                $::_client message OnOmemoSessionReady -jid alice@example.com/phone
            }]
            set held [lmap h [set [pm_signals Held]] { lindex $h 0 }]
        } finally {
            pm_unstub_seal
        }
        list $::pm::sealAsked [dict get $n {::tacky_message_sealedsignals ArmTimer}] \
            [pm_markers_to alice@example.com] [llength $held] [lsort -unique $held]
    } -result {{alice@example.com 3} 1 {a0 a1 a2} 10 bob@example.com}

foreach {why wrote} {keys {} disco {b0 b1}} {
    test perf-m05-the-oldest-held-signal-goes-at-the-limit-$why \
        "of more signals than MaxHeldSignals waiting for $why the oldest is given up on, as at its deadline: one waiting for keys is dropped, one waiting for the servers' word goes in the clear; the newest stay held, in their order, and the timer runs for them" \
        {*}$pm_common -body [string map [list @WHY@ $why] {
            set max $::tacky_message::MaxHeldSignals
            set ::tacky_message::MaxHeldSignals 3
            mock_rename ::tacky_message_sealedsignals form form.real
            mock_proc ::tacky_message_sealedsignals form {chatJid content} { return {wait @WHY@} }
            $::_client conn clear
            try {
                for {set i 0} {$i < 5} {incr i} {
                    $::_client message SendMarker bob@example.com displayed urn:xmpp:chat-markers:0 b$i bob@example.com
                }
                list [pm_markers_to bob@example.com] \
                    [lmap h [set [pm_signals Held]] { regexp -inline {b[0-9]} [lindex $h 1] }] \
                    [expr {[set [pm_signals Timer]] ne ""}]
            } finally {
                set ::tacky_message::MaxHeldSignals $max
                mock_rename ::tacky_message_sealedsignals form {}
                mock_rename ::tacky_message_sealedsignals form.real form
            }
        }] -result [list $wrote {b2 b3 b4} 1]
}

test perf-m05-our-own-keys-and-the-timer-try-every-held-signal \
    {omemo saying our own account's keys came, and the servers' answers, still try every held signal, in the order they were held} \
    {*}$pm_common -body {
        set ::pm::waiting {alice@example.com bob@example.com}
        pm_stub_seal
        try {
            foreach {c id} {bob@example.com b0 alice@example.com a0 bob@example.com b1} {
                $::_client message SendMarker $c displayed urn:xmpp:chat-markers:0 $id $c
            }
            set ::pm::sealAsked {}
            set ::pm::waiting {}
            $::_client message OnOmemoSessionReady -jid $::acc
        } finally {
            pm_unstub_seal
        }
        list $::pm::sealAsked [pm_markers_to bob@example.com] [pm_markers_to alice@example.com] \
            [llength [set [pm_signals Held]]]
    } -result {{bob@example.com 2 alice@example.com 1} {b0 b1} a0 0}

test perf-m05-a-send-that-throws-mid-flush-leaves-the-rest-timed \
    {a held signal whose send throws while one peer's signals are tried leaves the other peer's still held with the hold's timer armed for them} \
    {*}$pm_common -body {
        set ::pm::waiting {alice@example.com bob@example.com}
        pm_stub_seal
        try {
            $::_client message SendMarker bob@example.com displayed urn:xmpp:chat-markers:0 b0 bob@example.com
            $::_client message SendMarker alice@example.com displayed urn:xmpp:chat-markers:0 a0 alice@example.com
            # No timer, as when the flush starts from it.
            after cancel [set [pm_signals Timer]]
            set [pm_signals Timer] ""
            mock_rename ::tacky_message_sealedsignals send send.real
            mock_proc ::tacky_message_sealedsignals send args { error "write failed" }
            try {
                set failed [catch {$::_client message FlushHeldSignals alice@example.com}]
            } finally {
                mock_rename ::tacky_message_sealedsignals send {}
                mock_rename ::tacky_message_sealedsignals send.real send
            }
            set held [lmap h [set [pm_signals Held]] { lindex $h 0 }]
            set armed [expr {[set [pm_signals Timer]] ne ""}]
        } finally {
            pm_unstub_seal
            after cancel [set [pm_signals Timer]]
        }
        list $failed $held $armed
    } -result {1 bob@example.com 1}

# M07
# ---- M07: links in a body ---------------------------------------------------

# The implementation before 1.3 (b6a88d6f), kept to compare with.
proc pm_old_trim {url} {
    set pairs [dict create ) ( \] \[ \} \{]
    while {$url ne ""} {
        set ch [string index $url end]
        if {$ch in {. , ; : ! ?}} {
            set url [string range $url 0 end-1]
            continue
        }
        if {[dict exists $pairs $ch]} {
            set opens [llength [split $url [dict get $pairs $ch]]]
            set closes [llength [split $url $ch]]
            if {$closes > $opens} {
                set url [string range $url 0 end-1]
                continue
            }
        }
        break
    }
    return $url
}
proc pm_old_links {body} {
    set out {}
    foreach url [regexp -all -inline {(?:https?://|mailto:|geo:)[^\s<>"']+} $body] {
        regexp {^(?:https?://|mailto:|geo:)} $url scheme
        set url [pm_old_trim $url]
        if {[string length $url] <= [string length $scheme]} continue
        if {$url ni $out} { lappend out $url }
    }
    return $out
}

test perf-m07-links-are-the-ones-the-old-rule-found \
    {over random bodies of links, brackets, punctuation and other text, the links found and their trimmed ends are those the earlier implementation gave} \
    -body {
        expr {srand(11)}
        set alphabet [list a b / . , \; : ! ? ( ) \[ \] \{ \} _ - x " " https:// http:// mailto: geo: é "\n"]
        set bad {}
        for {set i 0} {$i < 4000} {incr i} {
            set body ""
            set len [expr {int(rand() * 40)}]
            for {set k 0} {$k < $len} {incr k} {
                append body [lindex $alphabet [expr {int(rand() * [llength $alphabet])}]]
            }
            if {[body_links $body] ne [pm_old_links $body]} { lappend bad $body }
            if {[TrimLinkTail $body] ne [pm_old_trim $body]} { lappend bad trim:$body }
        }
        lrange $bad 0 4
    } -result {}

# The characters the trim handed to `string range` and `split`: each
# a copy or a scan of what it was given.
proc pm_trim_work {url} {
    set ::pm::work 0
    set w [list apply {{cmd op} {
        if {[lindex $cmd 0] eq "split" || [lrange $cmd 0 1] eq {string range}} {
            incr ::pm::work [string length [lindex $cmd [expr {[lindex $cmd 0] eq "split" ? 1 : 2}]]]
        }
    }}]
    trace add execution TrimLinkTail enterstep $w
    try {
        set out [TrimLinkTail $url]
    } finally {
        trace remove execution TrimLinkTail enterstep $w
    }
    list [string length $out] $::pm::work
}

test perf-m07-a-run-of-punctuation-is-trimmed-in-one-pass \
    {a link followed by a long run of sentence punctuation and closing brackets is trimmed copying it a bounded number of times, not once per character} \
    -body {
        set url https://example.com/a_(b)[string repeat ".)" 1000]
        lassign [pm_trim_work $url] len work
        list $len [expr {$work <= 3 * [string length $url]}]
    } -result {25 1}

# M08
# ---- M08: bounded memories changed in place --------------------------------

test perf-m08-provisional-ids-are-appended-in-place \
    {an archive id taken on trust is appended to the list kept for its archive in place: the list stays the same object} \
    {*}$pm_common -body {
        set v [lindex [$::_client message stanzaids info vars ProvisionalSids] 0]
        set ptrs {}
        for {set i 0} {$i < 4} {incr i} {
            $::_client message ArchiveStanzaId [j message -type chat -from alice@example.com/x {
                j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id sid$i
            }] alice@example.com
            lappend ptrs [pm_ptr [dict get [set $v] ""]]
        }
        list [llength [lsort -unique [lrange $ptrs 1 end]]] [dict get [set $v] ""]
    } -result {1 {alice@example.com sid0 alice@example.com sid1 alice@example.com sid2 alice@example.com sid3}}

test perf-m08-a-stranger-dropped-again-moves-in-place \
    {a JID the stranger rule drops again moves to the newest end of the kept list without the list being built again; what is stored is the list as before} \
    {*}$pm_common -body {
        tacky setting set -key messages_from_strangers -value 0
        foreach who {carol dave erin} {
            $::_client conn feed [j message -type chat -from $who@example.org/pc { j body -body hi }]
        }
        set v [lindex [$::_client message strangers info vars Dropped] 0]
        set before [pm_ptr [set $v]]
        $::_client conn feed [j message -type chat -from carol@example.org/pc { j body -body again }]
        list [expr {[pm_ptr [set $v]] eq $before}] [$::_client message StrangerDropped list] \
            [[$::_client store] module_get_text [$::_client account_id] message stranger_dropped]
    } -result {1 {dave@example.org erin@example.org carol@example.org} {carol@example.org dave@example.org erin@example.org}}

test perf-m08-bounded-memories-drop-their-oldest \
    {a full chat-state memory drops the chat noted least recently, the one noted again moving to the newest end} \
    {*}$pm_common -body {
        set max $::tacky_message::MaxChatStatesSeen
        set ::tacky_message::MaxChatStatesSeen 3
        try {
            foreach c {a b c a d} { $::_client message NoteStatesSeen $c@example.com 1 }
        } finally {
            set ::tacky_message::MaxChatStatesSeen $max
        }
        dict keys [set [lindex [$::_client.message.chatstates info vars ChatStatesSeen] 0]]
    } -result {c@example.com a@example.com d@example.com}

# ---- M10: own_read without the count ------------------------------------

test perf-m10-own-read-without-the-count-reads-no-unread-rows \
    {own_read -count 0 answers the watermark alone and counts nothing; without it the count comes as ever} \
    {*}$pm_common -body {
        set rows {}
        for {set i 1} {$i <= 40} {incr i} {
            lappend rows [pm_msg timestamp [expr {$i * 1000000}] server_id s$i body "m $i"]
        }
        $::_client message messagestore store $rows
        $::_client message messagestore markOwnRead alice@example.com 10000000
        set n [pm_count {{::tacky_messagestore unreadCount} {::tacky_messagestore unreadTally}} {
            set bare [$::_client message own_read -chat alice@example.com -count 0]
        }]
        set full [$::_client message own_read -chat alice@example.com]
        list $bare [lsort -unique [dict values $n]] $full
    } -result {{timestamp 10000000} 0 {timestamp 10000000 unread 30}}

cleanupTests
