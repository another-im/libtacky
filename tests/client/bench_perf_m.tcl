# Benchmarks of worker M's findings of the performance audit of 2026-11-22
# (perfbench.tcl): the catch-up's room line, waiting XEP-0490 items, the
# stored cursor of a walk from a stamp, a page's fault undo, held signals,
# the stranger rule, body links, the bounded memories and the reconnect
# brackets (message.tcl). Run directly, from tests/client:
#
#   PERF_SIZE=small tclsh9.0 bench_perf_m.tcl
#
# The account's store is a file on disk under a raw key (SQLCipher), as a
# real one is, under _build/perf_m/. Every entry point driven exists in the
# tree before the fixes too.

# What tests/run.tcl gives a suite: the packages of this tree.
set ::pm_here [file dirname [file normalize [info script]]]
set ::pm_root [file dirname [file dirname $::pm_here]]
foreach d [list [file join $::pm_root tacky] \
        {*}[lsort [glob -nocomplain -type d [file join $::pm_root _build ext *]]] \
        $::pm_here [file join $::pm_root tests driver]] {
    lappend auto_path $d
}
cd $::pm_here
source [file join $::pm_here perfbench.tcl]
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set ::pm_work [file join $::pm_root _build perf_m [pid]-[clock microseconds]]
file mkdir $::pm_work
set ::acc user@test.example.com
# Each run's setup names its rows afresh (perfbench runs a case several
# times on the one client).
set ::pm_seq 0

proc pm_client {} {
    if {[info exists ::_client] && $::_client ne ""} { return $::_client }
    set env [tacky_env -mock conn -backend-client [list \
        -host test.example.com -username user -password pass -resource res \
        -store-path [file join $::pm_work store.aps] -rawkey [::tacky::crypto::random 32] \
        -data-dir [file join $::pm_work data]] \
        -extra-setup {set ::_client c}]
    uplevel #0 [dict get $env -setup]
    return $::_client
}
proc pm_var {name} {
    foreach part {{} syncs roomwalks} {
        set v [lindex [$::_client message {*}$part info vars $name] 0]
        if {$v ne ""} { return $v }
    }
}
proc pm_signals {name} { lindex [$::_client message sealedsignals info vars $name] 0 }

# The rows a run of case $tag stored, gone, so the next run's store is
# the same size.
proc pm_drop_rows {tag} {
    [[$::_client message messagestore cget -store] db] eval {
        DELETE FROM chat_message WHERE chat_jid LIKE $tag || '-%'}
}

# Rows in bulk, one transaction: {chat ts serverId ...}.
proc pm_rows {rows} {
    set db [[$::_client message messagestore cget -store] db]
    set accId [$::_client message messagestore cget -account]
    $db transaction {
        foreach {chat ts sid} $rows {
            set id pm-$chat-$ts
            set from $chat/x
            $db eval {INSERT INTO chat_message(account_id, timestamp, chat_jid, from_jid, body,
                    server_id, kind, id)
                VALUES ($accId, $ts, $chat, $from, 'bench row', $sid, 'message', $id)}
        }
    }
}

proc pm_stamp {s} {
    clock format [expr {1704067200 + $s}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}
proc pm_result {id from stamp body} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type chat -from $from -to $::acc -id o-$id {
                j body -body $body
                j nick -ns http://jabber.org/protocol/nick -body N
            }
        }
    }
}

# M01

perf::case M01 "PumpRoomWalks draining the room walks' line, DoMucWalk stubbed -- N = queued rooms (3 stored rows each)" \
    {small 20 big 300 insane 3000} {
    set c [pm_client]
    incr ::pm_seq
    set rows {}
    set q {}
    for {set i 0} {$i < $n} {incr i} {
        set r m01-$n-$::pm_seq-room$i@muc.example.com?join
        foreach k {0 1 2} { lappend rows $r [expr {1000000000 + $i * 1000000 + $k}] m01-$n-$::pm_seq-$i-$k }
        dict set q $r [dict create mode after value x sweepFloor 0 peeked 0]
    }
    pm_rows $rows
    mock_rename ::tacky_message_roomwalks DoMucWalk DoMucWalk.real
    mock_proc ::tacky_message_roomwalks DoMucWalk {roomChatJid start} {}
    set [pm_var Live] 1
    set [pm_var RoomWalksHeld] 0
    set [pm_var CatchupInFlight] {}
    set [pm_var RoomWalkStart] {}
    set [pm_var RoomWalkQueue] $q
} {
    $c message PumpRoomWalks
} {
    mock_rename ::tacky_message_roomwalks DoMucWalk {}
    mock_rename ::tacky_message_roomwalks DoMucWalk.real DoMucWalk
    pm_drop_rows m01
}

# M02

perf::case M02 "20 catch-up pages of 50 results of one chat beside waiting XEP-0490 items of other chats -- N = waiting items" \
    {small 20 big 300 insane 5000} {
    set c [pm_client]
    incr ::pm_seq
    tacky setting set -key messages_from_strangers -value 1
    set p {}
    for {set i 0} {$i < $n} {incr i} { dict set p m02-$n-$::pm_seq-peer$i@example.com never$i }
    set [lindex [$::_client message mds info vars Pending] 0] $p
    set pages {}
    for {set pg 0} {$pg < 20} {incr pg} {
        set page {}
        for {set i 0} {$i < 50} {incr i} {
            set k [expr {$pg * 50 + $i}]
            lappend page [pm_result m02-$n-$::pm_seq-$k alice@example.com/x [pm_stamp [expr {$::pm_seq * 100000 + $k}]] "m $k"]
        }
        lappend pages [dict create complete 0 messages $page]
    }
} {
    foreach page $pages { $c message CatchupPage $page "" }
}

# M03

perf::case M03 "50 CatchupFromStart calls finding the stored cursor -- N = 1:1 chats in the store (5 archived rows each)" \
    {small 20 big 500 insane 20000} {
    set c [pm_client]
    incr ::pm_seq
    set rows {}
    for {set i 0} {$i < $n} {incr i} {
        foreach k {0 1 2 3 4} {
            lappend rows m03-$n-$::pm_seq-chat$i@example.com [expr {2000000000000 + $i * 10000000 + $k * 1000000}] m03-$n-$::pm_seq-$i-$k
        }
    }
    pm_rows $rows
    set newest {}
    foreach {jid ts} [$c message messagestore newestArchived] {
        if {[string match m03-$n-$::pm_seq-* $jid]} { dict set newest $jid $ts }
    }
    set walkAcc [dict create anchorTs 9000000000000000 newest $newest]
} {
    for {set i 0} {$i < 50} {incr i} { $c message CatchupFromStart $walkAcc }
} {
    pm_drop_rows m03
}

# M05

perf::case M05 "100 omemo <SessionReady> events of one peer, SealedSignal stubbed -- N = signals held for another peer (bound raised past 256 for insane)" \
    {small 20 big 256 insane 5000} {
    set c [pm_client]
    incr ::pm_seq
    set ::tacky_message::MaxHeldSignals [expr {max(256, $n)}]
    mock_rename ::tacky_message_sealedsignals form form.real
    mock_proc ::tacky_message_sealedsignals form {chatJid content} {
        return {wait keys}
    }
    set [pm_signals Held] {}
    for {set i 0} {$i < $n} {incr i} {
        $c message SendMarker bob@example.com displayed urn:xmpp:chat-markers:0 m05-$i bob@example.com
    }
} {
    for {set i 0} {$i < 100} {incr i} { $c message OnOmemoSessionReady -jid alice@example.com }
} {
    mock_rename ::tacky_message_sealedsignals form {}
    mock_rename ::tacky_message_sealedsignals form.real form
    set [pm_signals Held] {}
    after cancel [set [pm_signals Timer]]
    set ::tacky_message::MaxHeldSignals 256
}

# M07

perf::case M07 "body_links of a link followed by a run of \".)\" and a second link -- N = characters in the run" \
    {small 100 big 20000 insane 250000} {
    pm_client
    set body "see https://example.com/a_(b)[string repeat {.)} [expr {$n / 2}]] and https://example.com/c"
} {
    body_links $body
}

# M08

perf::case M08 "StrangerDropped re-adds and NoteStatesSeen evictions, N of each -- N = the memories' bound (StrangerDroppedMax, MaxChatStatesSeen, raised to N)" \
    {small 256 big 1024 insane 50000} {
    set c [pm_client]
    incr ::pm_seq
    set ::tacky_message::StrangerDroppedMax $n
    set ::tacky_message::MaxChatStatesSeen $n
    set jids {}
    for {set i 0} {$i < $n} {incr i} { lappend jids m08-$n-s$i@example.org }
    [$c store] commit [list [::tacky::core::storage::op_module_put_text \
        [$c account_id] message stranger_dropped $jids]]
    set [pm_var StrangerRead] 0
    $c message StrangerDropped has x
    for {set i 0} {$i < $n} {incr i} { $c message NoteStatesSeen m08-$n-c$i@example.com 1 }
} {
    # The JID dropped least recently, dropped again: moved to the newest end.
    for {set i 0} {$i < $n} {incr i} { $c message StrangerDropped add [lindex $jids $i] }
    for {set i 0} {$i < $n} {incr i} { $c message NoteStatesSeen m08-$n-new$i@example.com 1 }
} {
    set ::tacky_message::StrangerDroppedMax 256
    set ::tacky_message::MaxChatStatesSeen 1024
}

# M10

perf::case M10 "message own_read -count 0 of a chat -- N = unread rows in the chat" \
    {small 200 big 50000 insane 1000000} {
    set c [pm_client]
    incr ::pm_seq
    set chat m10-$n-$::pm_seq@example.com
    set rows {}
    for {set i 0} {$i < $n} {incr i} {
        lappend rows $chat [expr {3000000000000 + $i * 1000}] m10-$n-$::pm_seq-$i
    }
    pm_rows $rows
    set ::perf::reps [expr {$n <= 200 ? 20 : 1}]
} {
    $c message own_read -chat $chat -count 0
} {
    pm_drop_rows m10
}

catch {file delete -force -- $::pm_work}
