# An MLS channel made in a MUX room the way anotherim-js makes one (the
# room page's "New channel" with "End-to-end encrypted (MLS)" ticked):
# `mux create` and the lobby bookmarked with autojoin (the app's
# chatActions.joinRoom), then `mux create_channel -requires mls/1`, then
# `mls channel_join` on it (the app's createChannel since lane MC). The
# creator's device makes the group and has the channel's row; a member let
# in by an invite link (`mux join -token`) sees the channel in the room's
# list, bookmarks it with autojoin as beta11 did (refused as a nick then),
# joins its group by external commit and has its row; each reads the
# other (the user, 2026-11-27 on 0.9.0-beta11: "when I create MLS channel --
# I can't join and can't see it").
#
# Needs a MUX component on the rig's component port: MUX_E2E=1 and
# XMPP_COMPONENT_DOMAIN served by mux (tests/servers/with_mux.sh starts the
# released image dev.another.im/another-im/mux:0.1.2 beside the rig), and a
# build with tacky::mls. Skipped otherwise.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_mls_create_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable A htdev@example.local
    variable B mlsb@example.local
    variable NSM https://ns.another.im/mls/1
    variable Seq 0

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]
    testConstraint mlsBuilt [expr {![catch {package require tacky::mls}]}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc c {acc} { tacky client $acc }

    # `mux ARGS` as ACC: the answer; an error with the service's words.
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

    proc status {acc ch} { tacky mls channel_status -acc $acc -jid $ch }
    proc state {acc ch} { dict getdef [status $acc $ch] state "" }

    # ACC's chat-list row of JID (bare, ?join ignored), or "".
    proc row {acc jid} {
        foreach e [tacky chatlist get -acc $acc] {
            if {[string tolower [regsub {\?join$} [dict get $e jid] {}]] eq [string tolower $jid]} { return $e }
        }
        return ""
    }

    proc said {acc chat} {
        lmap m [dict get [[c $acc] message messagestore get latest $chat 200] messages] {
            ::test::helpers::msgText $m
        }
    }

    proc dump {acc ch} {
        set rows [lmap e [tacky chatlist get -acc $acc] { dict filter $e key jid name mux_room mux_kind room_state }]
        return "$acc status: [status $acc $ch]; rows: $rows"
    }

    proc bringUp {} {
        variable HOST
        variable A
        variable B
        variable TIMEOUT
        server_tacky
        foreach acc [list $A $B] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
        foreach acc [list $A $B] { waitUntil {[[c $acc] omemo device_id] != 0} }
    }

    test mux-mls-create-1 {an MLS channel made as the app makes it: the creator and an invited member both see it, join its group and read each other} -constraints {muxRig mlsBuilt} -setup {
        bringUp
    } -body {
        variable A
        variable B
        variable NSM
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        # The room: "New group" on the MUX service, the default template.
        set made [mux $A create -service $svc -name "Loves you" -template private-group -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $A -jid $room -autojoin 1
        waitUntil {[dict getdef [row $A $room] room_state ""] eq "joined"}
        # The room page's New channel, MLS ticked (state/mux.ts createChannel).
        set ch [dict get [lindex [dict get [mux $A create_channel -room $room -slug secret -name Secret -kind text \
            -requires [list $NSM]] channels] 0] jid]
        # The service lists it, requiring MLS.
        set listed [lmap x [mux $A channels -room $room] { string tolower [dict get $x jid] }]
        if {[string tolower $ch] ni $listed} { error "the room does not list $ch: $listed" }
        # The app joins its group at once (lane MC): the creator's device makes it.
        tacky mls channel_join -acc $A -jid $ch
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $A $ch] eq "ready"} 60000} err]} { error "$err; [dump $A $ch]" }
        if {[catch {waitUntil {[::test::mux_mls_create_int::row $A $ch] ne ""} 10000} err]} { error "creator has no row: $err; [dump $A $ch]" }
        # An invite link; the member joins as the app does (no subscriptions named).
        set inv [mux $A invite -room $room]
        set joined [mux $B join -room $room -token [dict get $inv token] -nick mlsb]
        tacky bookmarks item -acc $B -jid $room -autojoin 1
        # B sees the channel in the room's list, requiring MLS.
        set seen [lmap x [mux $B channels -room $room] { string tolower [dict get $x jid] }]
        if {[string tolower $ch] ni $seen} { error "member does not see $ch: $seen" }
        # The member's way in is beta11's: the channel's bookmark with
        # autojoin (the app's joinRoom; another device's bookmark alike).
        # It was refused here as not-acceptable, read as a nick ("change
        # your nickname"), nothing sent; now its group is joined.
        tacky bookmarks item -acc $B -jid $ch -autojoin 1
        if {[catch {waitUntil {[::test::mux_mls_create_int::state $B $ch] eq "ready"} 60000} err]} { error "$err; [dump $B $ch]" }
        if {[dict getdef [row $B $ch] room_state ""] eq "error"} { error "member's row says error: [dump $B $ch]" }
        if {[catch {waitUntil {[::test::mux_mls_create_int::row $B $ch] ne ""} 10000} err]} { error "member has no row: $err; [dump $B $ch]" }
        waitUntil {[dict get [::test::mux_mls_create_int::status $A $ch] devices] == 2} 60000
        set chat $ch?join
        tacky message send -acc $A -chat $chat -body "hello mlsb"
        if {[catch {waitUntil {"hello mlsb" in [::test::mux_mls_create_int::said $B $chat]} 60000} err]} { error "$err; [said $B $chat]" }
        tacky message send -acc $B -chat $chat -body "hello htdev"
        if {[catch {waitUntil {"hello htdev" in [::test::mux_mls_create_int::said $A $chat]} 60000} err]} { error "$err; [said $A $chat]" }
        list [state $A $ch] [state $B $ch] [dict get [status $B $ch] devices] \
            [dict get [row $A $ch] mux_room] [dict get [row $B $ch] mux_room] \
            [expr {[dict get [row $A $ch] mux_room] eq $room}]
    } -cleanup {
        server_tacky_destroy
    } -match glob -result {ready ready 2 * * 1}
}

namespace delete ::test::mux_mls_create_int
cleanupTests
