# A MUX room made the way anotherim-js makes one ("New group" on a MUX
# service): `mux create`, then the lobby bookmarked with autojoin (the app's
# chatActions.joinRoom), then each text channel bookmarked the same way.
# Every row of the room in the chat list must then read as MUX: the lobby
# under the room's name with mux_room set to the room, each channel with
# mux_room and its kind -- never a plain XEP-0045 row named by its JID
# (lane MW, 2026-11-27: a new room's workspace showed one raw
# "lovesyou@mux..." row that opened as a plain MUC).
#
# Needs a MUX component on the rig's component port: MUX_E2E=1 and
# XMPP_COMPONENT_DOMAIN served by mux (tests/servers/with_mux.sh starts the
# released image dev.another.im/another-im/mux:0.1.2 beside the rig).
# Skipped otherwise.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_create_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME romeo@example.local
    variable Seq 0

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

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    proc c {acc} { tacky client $acc }

    proc bringUp {} {
        variable HOST
        variable ME
        variable TIMEOUT
        server_tacky
        set u [jid username $ME]
        tacky account add -acc $ME -password ${u}pass -domain $HOST -username $u
        tacky account enable -acc $ME
        catch {[c $ME] conn console_backlog 400}
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
    }

    # The chat list's row of JID (bare, no ?join), or "".
    proc row {jid} {
        variable ME
        foreach e [tacky chatlist get -acc $ME] {
            if {[string tolower [regsub {\?join$} [dict get $e jid] {}]] eq [string tolower $jid]} { return $e }
        }
        return ""
    }

    proc rowField {jid key} {
        set e [row $jid]
        if {$e eq "" || ![dict exists $e $key]} { return "" }
        dict get $e $key
    }

    proc dumpRows {} {
        variable ME
        set rows [lmap e [tacky chatlist get -acc $ME] {
            dict filter $e key jid name mux_room mux_kind room_state
        }]
        set bms [lmap b [tacky bookmarks get -acc $ME] { dict filter $b key jid room_state room_reason room_error }]
        # The wire around the join, from the client's own console ring.
        set wire ""
        catch {
            foreach f [[c $ME] conn console 1] {
                set x [dict get $f xml]
                if {[string match *mux.example.local* $x] && ![string match *<r\ * $x]} {
                    append wire "\n[dict get $f dir] [string range $x 0 900]"
                }
            }
        }
        return "$rows\nbookmarks: $bms\nwire:$wire"
    }

    test mux-create-1 {a room made by mux create and joined as the app joins it: the lobby's row is MUX, under the room's name} -constraints muxRig -setup {
        bringUp
    } -body {
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set r [call [c $ME] mux create -service $svc -name "Loves you" -template team -join_model invite]
        if {[lindex $r 0] ne "ok"} { error "create: $r" }
        set made [lindex $r 1]
        set room [dict get $made room]
        set chans [lmap ch [dict get $made channels] { dict get $ch jid }]
        # The app: the lobby bookmarked with autojoin, then its text channels.
        tacky bookmarks item -acc $ME -jid $room -autojoin 1
        if {[catch {waitUntil {[rowField $room room_state] eq "joined"}} err]} { error "$err; rows: [dumpRows]" }
        set texts {}
        foreach ch [dict get $made channels] {
            set j [dict get $ch jid]
            if {$j eq $room || [dict get $ch kind] ne "text"} continue
            lappend texts $j
            tacky bookmarks item -acc $ME -jid $j -autojoin 1
        }
        foreach j $texts { waitUntil {[rowField $j room_state] eq "joined"} }
        # Every row of the room says its room, and the lobby has its name.
        if {[catch {
            waitUntil {[rowField $room mux_room] eq $room} 10000
            waitUntil {[rowField $room name] eq "Loves you"} 10000
            foreach j $texts { waitUntil {[rowField $j mux_room] eq $room} 10000 }
        } err]} { error "$err; rows: [dumpRows]" }
        # team: the lobby, random and the moderators' channel are text, Voice is voice (no row).
        list [expr {[rowField $room mux_room] eq $room}] [rowField $room name] [rowField $room mux_kind] \
            [lmap j $texts { rowField $j mux_kind }] [expr {[llength $chans] >= 3}]
    } -cleanup {
        server_tacky_destroy
    } -result [list 1 {Loves you} text {text text} 1]

    # Interop #57 (run 094830): the service publishes the new room's space
    # node before it answers <created/>; with messages_from_strangers off
    # that headline was blocked as a stranger's and a host listed a
    # stranger row for the room.
    test mux-create-2 {with messages from strangers off, mux create tells no <Blocked> for the new room or its channels (the space node published before <created/>)} -constraints muxRig -setup {
        bringUp
        tacky setting set -key messages_from_strangers -value 0
        set ::test::mux_create_int::blocked {}
        tacky listen -tag mux_create_blocked message <Blocked> [list apply {{ev} {
            lappend ::test::mux_create_int::blocked [dict getdef $ev -from ""]
        }}]
    } -body {
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set r [call [c $ME] mux create -service $svc -name "No stranger" -template community -join_model open]
        if {[lindex $r 0] ne "ok"} { error "create: $r" }
        set room [dict get [lindex $r 1] room]
        settle 3000
        list [expr {$room ne ""}] [lmap f $::test::mux_create_int::blocked {
            if {[string match -nocase *@$svc $f]} { set f } else continue
        }]
    } -cleanup {
        catch {tacky unlisten mux_create_blocked}
        server_tacky_destroy
    } -result {1 {}}
}

namespace delete ::test::mux_create_int
cleanupTests
