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

# Run $body counting the calls of the procs in $procs (a list of qualified
# names); returns {name count ...} in their order.
proc pm_count {procs body} {
    set ::pm::calls {}
    foreach p $procs {
        dict set ::pm::calls $p 0
        trace add execution $p enter [list apply {{p cmd op} { dict incr ::pm::calls $p }} $p]
    }
    try {
        uplevel 1 $body
    } finally {
        foreach p $procs {
            trace remove execution $p enter [list apply {{p cmd op} { dict incr ::pm::calls $p }} $p]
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

# Each room of $rooms put in the walks' line the way a room's failed peek
# puts it there (OnMucPeek), the line held meanwhile.
proc pm_queue {rooms} {
    set [pm_var Live] 1
    set [pm_var RoomWalksHeld] 1
    foreach r $rooms {
        dict set [pm_var CatchupInFlight] $r 1
        dict set [pm_var RoomWalkStart] $r [dict create mode after value x sweepFloor 0]
        $::_client message OnMucPeek $r 1 {error 1 error_condition item-not-found error_type cancel}
    }
}

# The rooms PumpRoomWalks starts, in its order, with DoMucWalk stubbed out
# (it would ask the archive; the stub takes a walk's place in RoomWalking
# when $busy): {order maxTimestamp-calls}.
proc pm_pump {{busy 0}} {
    rename ::tacky_message::Snit_methodDoMucWalk ::tacky_message::Snit_methodDoMucWalk.real
    proc ::tacky_message::Snit_methodDoMucWalk {type selfns win self roomChatJid start} {
        lappend ::pm::walked $roomChatJid
        if {$::pm::busy} { dict set [pm_var RoomWalking] $roomChatJid 1 }
    }
    set ::pm::walked {}
    set ::pm::busy $busy
    try {
        set [pm_var RoomWalksHeld] 0
        set calls [pm_count ::tacky_messagestore::Snit_methodmaxTimestamp {
            $::_client message PumpRoomWalks
        }]
    } finally {
        rename ::tacky_message::Snit_methodDoMucWalk {}
        rename ::tacky_message::Snit_methodDoMucWalk.real ::tacky_message::Snit_methodDoMucWalk
    }
    list [lmap r $::pm::walked { regsub {@muc.*} $r {} }] \
        [dict get $calls ::tacky_messagestore::Snit_methodmaxTimestamp]
}

proc pm_room_row {room ts} {
    $::_client message messagestore store [list [pm_msg chat_jid $room \
        from_jid [string range $room 0 end-5]/n timestamp $ts server_id s-$room-$ts]]
}

test perf-m01-room-walks-read-each-room-s-stamp-once \
    {the room walks put in line by their peeks are picked newest room first, rooms with nothing stored last in their order, each room's newest stamp read once rather than once per pick} \
    {*}$pm_common -body {
        set rooms {}
        for {set i 0} {$i < 20} {incr i} {
            set r room$i@muc.example.com?join
            lappend rooms $r
            # Every third room holds nothing; the rest a row each, room 7
            # and room 13 at one stamp.
            if {$i % 3 == 0} continue
            pm_room_row $r [expr {$i == 13 ? 7000000 : $i * 1000000}]
        }
        pm_queue $rooms
        pm_pump
    } -result {{room19 room17 room16 room14 room11 room10 room8 room7 room13 room5 room4 room2 room1 room0 room3 room6 room9 room12 room15 room18} 20}

test perf-m01-a-room-left-and-queued-again-is-weighed-anew \
    {a room that leaves the line (OnMucLeft) and comes back after newer rows landed is picked by its new stamp, not the one read before it left} \
    {*}$pm_common -body {
        pm_room_row a@muc.example.com?join 5000000
        pm_room_row b@muc.example.com?join 3000000
        pm_room_row c@muc.example.com?join 4000000
        pm_queue {a@muc.example.com?join b@muc.example.com?join c@muc.example.com?join}
        # One walk running already: one pick a pump.
        set [pm_var RoomWalking] {busy@muc.example.com?join 1}
        set first [pm_pump 1]
        dict unset [pm_var RoomWalking] a@muc.example.com?join
        $::_client message OnMucLeft -jid b@muc.example.com
        pm_room_row b@muc.example.com?join 9000000
        pm_queue {b@muc.example.com?join}
        list $first [pm_pump 1]
    } -result {{a 3} {b 1}}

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
    {after a page the waiting XEP-0490 items are looked for in a statement per fifty, not one each, and those still unanswered keep waiting} \
    {*}$pm_common -body {
        set out {}
        foreach {from to} {0 5 5 50 50 120} {
            for {set i $from} {$i < $to} {incr i} { pm_mds_event peer$i@example.com never$i }
            lappend out [pm_statements { $::_client message ResolvePendingMds }]
        }
        lappend out [dict size [set [pm_var MdsPending]]]
    } -result {1 1 3 120}

test perf-m02-an-item-resolves-whichever-way-its-row-came \
    {a waiting item is answered at the next page by a row stored since by any path -- stored directly, handed over by a history transfer that told nobody -- though that page brought nothing of its chat} \
    {*}$pm_common -body {
        pm_mds_event bob@example.com b1
        pm_mds_event carol@example.com c1
        pm_mds_event dave@example.com d1
        # Stored by the store's own `store` (any module's path).
        $::_client message messagestore store [list [pm_msg chat_jid bob@example.com \
            from_jid bob@example.com/pc timestamp 2000000 server_id b1]]
        # Handed over by another device of ours (historytransfer,
        # historyrelay): no messagestore:<Inserted>, and a transfer that
        # fails midway sends no <CatchupDone> either.
        $::_client message messagestore adoptAllTransferred [list [dict merge \
            [::tacky_backup::EmptyRow] [dict create chat_jid carol@example.com timestamp 3000000 \
                from_jid carol@example.com body x server_id c1 origin_id oc1 \
                encryption omemo kind message]]] 7
        set before [list [pm_read bob@example.com] [pm_read carol@example.com]]
        $::_client message CatchupPage [dict create complete 1 messages [list \
            [pm_result z1 zed@example.com/x [pm_stamp 9] other to $::acc]]] ""
        list $before [pm_read bob@example.com] [pm_read carol@example.com] [pm_read dave@example.com] \
            [dict keys [set [pm_var MdsPending]]]
    } -result {{0 0} 2000000 3000000 0 dave@example.com}

test perf-m02-a-confirmed-send-answers-a-waiting-item \
    {an item naming our own message, still pending here, is answered when the archive's copy confirms it} \
    {*}$pm_common -body {
        $::_client message messagestore store [list [pm_msg chat_jid erin@example.com \
            from_jid $::acc/res own_id own1 origin_id own1 server_status pending timestamp 4000000 body mine]]
        pm_mds_event erin@example.com e1
        set before [pm_read erin@example.com]
        $::_client message CatchupPage [dict create complete 1 messages [list \
            [j result -ns urn:xmpp:mam:2 -id e1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [pm_stamp 4]
                    j message -type chat -from $::acc/res -to erin@example.com -id own1 {
                        j body -body mine
                        j origin-id -ns urn:xmpp:sid:0 -id own1
                    }
                }
            }]]] ""
        list $before [expr {[pm_read erin@example.com] > 0}] [dict exists [set [pm_var MdsPending]] erin@example.com]
    } -result {0 1 0}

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
    trace add execution ::tacky_message::Snit_methodStoredCursorBelow enter $w1
    trace add execution ::tacky_message::Snit_methodStoredCursorBelow leave $w2
    trace add execution ::tacky_messagestore::Snit_methodarchivedIdsBelow enter $w3
    try {
        set acc [$::_client message CatchupFromStart [dict create anchorTs $anchorTs newest $newest]]
    } finally {
        trace remove execution ::tacky_message::Snit_methodStoredCursorBelow enter $w1
        trace remove execution ::tacky_message::Snit_methodStoredCursorBelow leave $w2
        trace remove execution ::tacky_messagestore::Snit_methodarchivedIdsBelow enter $w3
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
    rename ::tacky_message::Snit_methodSealedSignal ::tacky_message::Snit_methodSealedSignal.real
    proc ::tacky_message::Snit_methodSealedSignal {type selfns win self chatJid content} {
        dict incr ::pm::sealAsked $chatJid
        if {$chatJid in $::pm::waiting} { return {wait keys} }
        return clear
    }
}
proc pm_unstub_seal {} {
    rename ::tacky_message::Snit_methodSealedSignal {}
    rename ::tacky_message::Snit_methodSealedSignal.real ::tacky_message::Snit_methodSealedSignal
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
            set n [pm_count ::tacky_message::Snit_methodArmSignalTimer {
                $::_client message OnOmemoSessionReady -jid alice@example.com/phone
            }]
            set held [lmap h [set [pm_var HeldSignals]] { lindex $h 0 }]
        } finally {
            pm_unstub_seal
        }
        list $::pm::sealAsked [dict get $n ::tacky_message::Snit_methodArmSignalTimer] \
            [pm_markers_to alice@example.com] [llength $held] [lsort -unique $held]
    } -result {{alice@example.com 3} 1 {a0 a1 a2} 10 bob@example.com}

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
            [llength [set [pm_var HeldSignals]]]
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
            after cancel [set [pm_var SignalTimer]]
            set [pm_var SignalTimer] ""
            rename ::tacky_message::Snit_methodSendSignal ::tacky_message::Snit_methodSendSignal.real
            proc ::tacky_message::Snit_methodSendSignal {args} { error "write failed" }
            try {
                set failed [catch {$::_client message FlushHeldSignals alice@example.com}]
            } finally {
                rename ::tacky_message::Snit_methodSendSignal {}
                rename ::tacky_message::Snit_methodSendSignal.real ::tacky_message::Snit_methodSendSignal
            }
            set held [lmap h [set [pm_var HeldSignals]] { lindex $h 0 }]
            set armed [expr {[set [pm_var SignalTimer]] ne ""}]
        } finally {
            pm_unstub_seal
            after cancel [set [pm_var SignalTimer]]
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
        set v [pm_var ProvisionalSids]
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
        set v [pm_var StrangerList]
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
        dict keys [set [pm_var ChatStatesSeen]]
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
        set n [pm_count {::tacky_messagestore::Snit_methodunreadCount ::tacky_messagestore::Snit_methodunreadTally} {
            set bare [$::_client message own_read -chat alice@example.com -count 0]
        }]
        set full [$::_client message own_read -chat alice@example.com]
        list $bare [lsort -unique [dict values $n]] $full
    } -result {{timestamp 10000000} 0 {timestamp 10000000 unread 30}}

cleanupTests
