# How a membership of a MUX room ends, against the service itself (issues
# #136 and #143): `mux leave` leaves an open room for good, its bookmarks
# with it, across a sign-in; a member somebody removes, bans or whose room
# is destroyed hears mux <Left> with the reason, live in the lobby, or at
# the next connection when it was in no channel.
#
# Needs a MUX component on the rig's component port, as test_mux_create.tcl
# (tests/servers/with_mux.sh). Skipped otherwise. The suite makes ten rooms,
# all the service allows one account in 30 days by default (destroyed ones
# count).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_leave_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME romeo@example.local
    variable B juliet@example.local
    variable Seq 0
    variable Lefts {}

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc mux {acc args} {
        variable TIMEOUT
        set v [namespace current]::_m[incr [namespace current]::Seq]
        set $v ""
        [c $acc] mux {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how ne "ok"} { error "mux [lindex $args 0]: $r" }
        return $r
    }

    proc c {acc} { tacky client $acc }

    proc OnLeft {who ev} {
        variable Lefts
        lappend Lefts [list $who [dict get $ev -room] [dict get $ev -reason]]
    }

    proc bringUp {} {
        variable HOST
        variable ME
        variable B
        variable TIMEOUT
        server_tacky
        foreach acc [list $ME $B] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky listen mux <Left> -acc $acc [list [namespace current]::OnLeft $acc]
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $ME $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
    }

    # An open room of ME's with a text channel, B a member of it with both
    # bookmarked and joined.
    proc openRoom {name {public 1}} {
        variable ME
        variable B
        variable Lefts {}
        set made [mux $ME create -service $::env(XMPP_COMPONENT_DOMAIN) -name $name -template community -join_model open -public $public]
        set room [dict get $made room]
        tacky bookmarks item -acc $ME -jid $room -autojoin 1
        set ch [dict get [lindex [dict get [mux $ME create_channel -room $room -slug notes -name Notes -kind text] channels] 0] jid]
        mux $B join -room $room
        foreach j [list $room $ch] {
            tacky bookmarks item -acc $B -jid $j -autojoin 1
            waitUntil {[[c $B] muc is_joined -jid $j]}
        }
        return [list $room $ch]
    }

    proc again {acc {between {}}} {
        variable TIMEOUT
        tacky account disable -acc $acc
        settle 1000
        uplevel 1 $between
        tacky account enable -acc $acc
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] $TIMEOUT
        settle 3000
    }

    # ACC's bookmarks of ROOM and its channel, {slug autojoin} each.
    proc marksOf {acc room} {
        lsort [lmap b [tacky bookmarks get -acc $acc] {
            set j [dict get $b jid]
            if {$j ne $room && ![string match [jid username $room].*@[jid domain $room] $j]} continue
            list [lindex [split [jid username $j] .] 1] [dict get $b autojoin]
        }]
    }

    proc affOf {room acc} {
        variable ME
        dict get [mux $acc room -jid $room] affiliation
    }

    test mux-leave-1 {mux leave in an open room: out of the lobby and the channel, no bookmark of the room left, and still out after signing in again} -constraints muxRig -setup {
        bringUp
    } -body {
        variable B
        variable Lefts
        lassign [openRoom "Left for good"] room ch
        mux $B leave -room $room
        waitUntil {![[c $B] muc is_joined -jid $room] && ![[c $B] muc is_joined -jid $ch]}
        set out [list [marksOf $B $room] [affOf $room $B]]
        again $B
        lappend out [marksOf $B $room] [affOf $room $B] [[c $B] muc is_joined -jid $room] \
            [lmap l $Lefts { lindex $l 2 }]
    } -cleanup {
        server_tacky_destroy
    } -result {{} {} {} {} 0 left}

    test mux-leave-2 {removed, banned and the room destroyed by its owner, in the lobby: <Left> once with the reason, the bookmarks gone, and a mux leave after it ends without an error; a public room and a private one, which answers <no-such-room/> then} -constraints muxRig -setup {
        bringUp
    } -body {
        variable ME
        variable B
        variable Lefts
        set out {}
        foreach {how public} {none 1 outcast 1 destroy 1 none 0 outcast 0} {
            lassign [openRoom "Ended $how $public" $public] room ch
            if {$how eq "destroy"} {
                mux $ME destroy -room $room
            } else {
                tacky muc affiliation -acc $ME -jid $room -target $B -affiliation $how
            }
            waitUntil {[lsearch -exact -index 0 $Lefts $B] >= 0}
            settle 1000
            lappend out [lmap l $Lefts { if {[lindex $l 0] ne $B} continue; lindex $l 2 }] \
                [marksOf $B $room] [catch {mux $B leave -room $room}]
        }
        set out
    } -cleanup {
        server_tacky_destroy
    } -result {removed {} 0 banned {} 0 destroyed {} 0 removed {} 0 banned {} 0}

    test mux-leave-3 {removed, banned or the room destroyed while signed out: found at the next sign-in, before the bookmarks' autojoin makes us a member of the open room again; of a private one the service says <no-such-room/> alone, and its bookmarks stay with autojoin off} -constraints muxRig -setup {
        bringUp
    } -body {
        variable ME
        variable B
        variable Lefts
        set out {}
        foreach {how public} {none 1 outcast 1 destroy 1 none 0} {
            lassign [openRoom "Away $how $public" $public] room ch
            again $B {
                if {$how eq "destroy"} {
                    mux $ME destroy -room $room
                } else {
                    tacky muc affiliation -acc $ME -jid $room -target $B -affiliation $how
                }
                settle 1000
            }
            lappend out [lmap l $Lefts { if {[lindex $l 0] ne $B} continue; lindex $l 2 }] \
                [marksOf $B $room] [[c $B] muc is_joined -jid $room]
        }
        set out
    } -cleanup {
        server_tacky_destroy
    } -result {removed {} 0 removed {} 0 destroyed {} 0 removed {{notes 0} {{} 0}} 0}
}

namespace delete ::test::mux_leave_int
cleanupTests
