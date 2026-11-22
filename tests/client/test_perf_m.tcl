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

cleanupTests
