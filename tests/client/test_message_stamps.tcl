# When a stanza that came was sent (message/stamps.tcl): what test_message.tcl
# and test_calls_tier.tcl leave open of whose <delay/> is believed, and what
# ends the windows.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set st_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# A 1:1 message with {by stamp} delays, and more keys of ours beside.
proc st_msg {from delays args} {
    set m [j message -type chat -id x -from $from {
        j body -body hi
        foreach {by stamp} $delays { j delay -ns urn:xmpp:delay -from $by -stamp $stamp }
    }]
    dict merge $m $args
}
proc st_offset {us} {
    [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message server_offset $us]]
}
proc st_window {} { set w [c message stamps window bob@x.example]; list [dict get $w offline] [dict get $w resume] }
set ST_DAY [ParseTimestamp 2024-01-01T10:00:00Z]

test stamps-what-ends-the-offline-window \
    {a contact's unstamped message ends it; our own carbon and what the call tier kept and replays do not} \
    {*}$st_env -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        set out [list [st_window]]
        c message stamps live bob@x.example [st_msg user@test.example.com/phone {}]
        lappend out [st_window]
        set replaying [lindex [c info vars Replaying] 0]
        set $replaying 1
        c message stamps live bob@x.example [st_msg bob@x.example/pc {}]
        lappend out [st_window]
        set $replaying 0
        c message stamps live bob@x.example [st_msg bob@x.example/pc {}]
        lappend out [st_window]
    } -result {{1 0} {1 0} {1 0} {0 0}}

test stamps-a-stamp-to-the-second-goes-after-that-second-s-rows \
    {one with no fraction goes after the chat's newest row of its second and stays in it; one with a fraction, one another delay wrote and an arrival are taken as they are} \
    {*}$st_env -body {
        proc st_at {ts} { expr {$ts - $::ST_DAY} }
        foreach {us id} {300000 a 1500000 b 3999999 c} {
            c message messagestore store [list [dict create timestamp [expr {$ST_DAY + $us}] chat_jid bob@x.example \
                from_jid bob@x.example body $id server_id $id own_id "" origin_id $id]]
        }
        set dom test.example.com
        list \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example [list $dom 2024-01-01T10:00:00Z]] $ST_DAY]] \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example [list $dom 2024-01-01T10:00:00.0Z]] $ST_DAY]] \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example [list bob@x.example 2024-01-01T09:00:00Z]] $ST_DAY]] \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example [list $dom 2024-01-01T10:00:03Z]] [expr {$ST_DAY + 3000000}]]] \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example {} room_stamp 2024-01-01T10:00:00Z] $ST_DAY]] \
            [st_at [c message stamps withinSecond bob@x.example [st_msg bob@x.example [list $dom 2024-01-01T10:00:02Z]] [expr {$ST_DAY + 2000000}]]] \
            [c message stamps withinSecond bob@x.example [st_msg bob@x.example {}] ""]
    } -result {300001 0 0 3999999 300001 2000000 {}}

test stamps-a-stamp-to-the-second-on-a-server-off-ours \
    {its second is the server's: with a server two minutes ahead the stamp taken is two minutes under what is written} \
    {*}$st_env -body {
        st_offset 120000000
        c message messagestore store [list [dict create timestamp [expr {$ST_DAY + 300000}] chat_jid bob@x.example \
            from_jid bob@x.example body a server_id a own_id "" origin_id a]]
        expr {[c message stamps withinSecond bob@x.example \
            [st_msg bob@x.example {test.example.com 2024-01-01T10:02:00Z}] $ST_DAY] - $ST_DAY}
    } -result 300001

test stamps-a-mux-copy-s-own-time \
    {a copy's time from its service on our clock; none for one before 1970, later than now or unreadable; and live for ten seconds} \
    {*}$st_env -body {
        st_offset 120000000
        set now [clock microseconds]
        set at {{s} { c message stamps trusted ch@mux.example [st_msg ch@mux.example {} room_stamp $s] }}
        list [expr {[apply $at 2024-01-01T10:02:00Z] - $ST_DAY}] [apply $at 1969-01-01T00:00:00Z] \
            [apply $at 2099-01-01T00:00:00Z] [apply $at nonsense] \
            [c message stamps copyIsLive [st_msg a@x.example {} room_stamp x] [expr {$now - 5000000}]] \
            [c message stamps copyIsLive [st_msg a@x.example {} room_stamp x] [expr {$now - 15000000}]] \
            [c message stamps copyIsLive [st_msg a@x.example {}] $now]
    } -result {0 {} {} {} 1 0 0}

test stamps-a-resumed-queue-speaks-for-no-room \
    {in the resume window our server's stamp on a room's line is not believed, nor one from before 1970 on a contact's: the next one is} \
    {*}$st_env -body {
        set own user@test.example.com
        set w [dict create resume 1]
        list [::tacky_message::trusted_stamp [st_msg room@muc.x.example/n {test.example.com 2024-01-01T10:00:00Z}] $own \
                [dict replace $w chat room@muc.x.example?join]] \
            [::tacky_message::trusted_stamp [st_msg bob@x.example {test.example.com 1969-01-01T00:00:00Z}] $own $w] \
            [expr {[::tacky_message::trusted_stamp [st_msg bob@x.example \
                {test.example.com 1969-01-01T00:00:00Z test.example.com 2024-01-01T10:00:00Z}] $own $w] - $ST_DAY}]
    } -result {{} {} 0}

test stamps-a-window-ends-a-whole-quiet-after-the-last-that-came \
    {something coming in at three seconds moves the window's end by three seconds, to the millisecond} \
    {*}$st_env -body {
        tacky::clock freeze
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        tacky::clock advance 3000
        c.conn feed [j presence -from bob@x.example/pc]
        tacky::clock advance [expr {$::tacky_message::OfflineWindowMs - 1}]
        set out [list [st_window]]
        tacky::clock advance 1
        lappend out [st_window]
    } -cleanup "tacky::clock thaw -drop; [dict get $st_env -cleanup]" -result {{1 0} {0 0}}

test stamps-a-resume-with-no-drop-told-ends-the-offline-window \
    {one window at a time: a resume opens its own and ends the offline one, and a fresh session the other way round} \
    {*}$st_env -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        set out [list [st_window]]
        c.conn fire_ready 1
        lappend out [st_window]
        c.conn fire_ready 0
        lappend out [st_window]
    } -result {{1 0} {0 1} {1 0}}

# The window's floors and the stored activity, in whole seconds since $::ST_T0:
# a frozen clock is one microsecond on at each reading.
proc st_freeze {} { set ::ST_T0 [clock seconds]; tacky::clock freeze [expr {$::ST_T0 * 1000000}] }
proc st_s {us} { expr {$us eq "" ? "" : $us / 1000000 - $::ST_T0} }
proc st_activity {} { [c store] module_get_text [c account_id] message activity }
proc st_floors {} {
    set w [c message stamps window bob@x.example]
    dict create offline [expr {[dict get $w session_start_us] - [dict get $w offline_floor_us]
            == $::tacky_message::OfflineFloorBoundUs ? "BOUND" : [st_s [dict get $w offline_floor_us]]}] session [st_s [dict get $w session_start_us]] \
        resume [st_s [dict get $w resume_floor_us]] active [st_s [st_activity]]
}

test stamps-the-floors-over-a-session-s-life \
    {a first session's floor is the bound and the next one's the last activity; a resume's is the first of the drops told, once; a fresh session has none} \
    {*}$st_env -body {
        st_freeze
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        set out [list [st_floors]]
        tacky::clock advance 5000
        c message stamps joining room@muc.x.example
        c.conn fire_disconnect gone
        lappend out [st_window] [dict get [c message stamps window x] join]
        tacky::clock advance 1000
        c.conn fire_disconnect gone
        tacky::clock advance 1000
        c.conn fire_ready 1
        lappend out [st_floors]
        tacky::clock advance 1000
        c.conn fire_ready 1
        lappend out [st_floors]
        tacky::clock advance 1000
        c.conn fire_disconnect gone
        tacky::clock advance 1000
        c.conn fire_ready 1
        lappend out [st_floors]
        tacky::clock advance 1000
        c.conn fire_disconnect gone
        tacky::clock advance 1000
        c.conn fire_ready 0
        lappend out [st_floors]
        c.conn fire_ready 1
        lappend out [st_floors]
    } -cleanup "tacky::clock thaw -drop; [dict get $st_env -cleanup]" -result [list \
        {offline BOUND session 0 resume {} active 0} {0 0} {} \
        {offline BOUND session 0 resume 5 active 7} \
        {offline BOUND session 0 resume {} active 8} \
        {offline BOUND session 0 resume 9 active 10} \
        {offline 11 session 12 resume {} active 12} \
        {offline 11 session 12 resume {} active 12}]

test stamps-the-stored-activity \
    {live traffic writes it once an ActivityNoteUs; it is no later than now, nor 1970 for a link that was never heard; one that is no moment is as none} \
    {*}$st_env -body {
        st_freeze
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        tacky::clock advance 1000
        c message stamps active
        set out [st_s [st_activity]]
        tacky::clock advance [expr {$::tacky_message::ActivityNoteUs / 1000}]
        c message stamps active
        lappend out [expr {[st_s [st_activity]] - $::tacky_message::ActivityNoteUs / 1000000}]
        foreach heard [list 0 [expr {[tacky::clock milliseconds] + 60000}]] {
            c.conn set_heard $heard 1
            c message stamps active 1
            lappend out [expr {[st_s [st_activity]] - $::tacky_message::ActivityNoteUs / 1000000}]
        }
        foreach bad {-5 junk} {
            [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message activity $bad]]
            c.conn fire_ready 0
            set w [c message stamps window x]
            lappend out [expr {([dict get $w session_start_us] - [dict get $w offline_floor_us]) == $::tacky_message::OfflineFloorBoundUs}]
        }
        set out
    } -cleanup "tacky::clock thaw -drop; [dict get $st_env -cleanup]" -result {0 1 1 1 1 1}

test stamps-when-our-server-held-it \
    {the one delay of our domain's; none when two name it, whichever is its own} \
    {*}$st_env -body {
        set d test.example.com
        list [expr {[c message stamps heldAt [st_msg bob@x.example [list $d 2024-01-01T10:00:00Z x.example 2023-01-01T10:00:00Z]]] - $ST_DAY}] \
            [c message stamps heldAt [st_msg bob@x.example [list $d 2024-01-01T10:00:00Z $d 2023-01-01T10:00:00Z]]] \
            [c message stamps heldAt [st_msg bob@x.example {x.example 2023-01-01T10:00:00Z}]]
    } -result {0 {} {}}

cleanupTests
