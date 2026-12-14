# Our own message, written on another device of the account, never alerts
# here (the user, 2026-11-27: the phone, connected, rang for what was just
# sent from the desktop). owna's device 1 is the `tacky` account, its device
# 2 a second libtacky client of owna; ownb is the friend written to. The
# grace period (notify_grace_ms) is off on device 1, so nothing but the
# message's own direction can keep it quiet. Device 2 runs in this process
# with the `tacky` owner, so what it emits is heard under owna as well;
# as the sender it alerts for nothing either.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::own_notify {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A owna@example.local
    variable B ownb@example.local
    variable A2 ""
    variable Seq 0
    variable Alerts {}
    variable Listen ""

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc rowsOf {c chat body} {
        lmap m [dict get [$c message messagestore get latest $chat 200] messages] {
            if {[::test::helpers::msgText $m] ne $body} continue
            set m
        }
    }

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {omemo} {
        variable A
        variable B
        variable A2
        variable HOST
        variable TIMEOUT
        variable Alerts {}
        variable Listen
        server_tacky
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        [tacky client $A] setting set -key notify_grace_ms -value 0
        set Listen [tacky listen notify <Notify> -acc $A [list apply {{ev} {
            lappend ::test::own_notify::Alerts [list [dict get $ev -jid] [dict get $ev -body]]
        }}]]
        set A2 [tacky_client [namespace current]::devtwo -username owna \
            -password ownapass -host $HOST -resource devtwo -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $A2 connect
        waitUntil {[jid resource [$A2 cget -jid]] ne "" && [$A2 conn isReady]} 20000
        if {!$omemo} {
            $A2 omemo set_enabled -jid $B -value 0
            [tacky client $B] omemo set_enabled -jid $A -value 0
        } else {
            # ownb's device on the server first: ownb is no contact of owna,
            # so no event tells device 2 of a list ownb publishes after
            # device 2 read it, and a list read empty is not asked again
            # for 30 s (omemo LIST_EMPTY_RECHECK_MS): the send would go in
            # the clear. Every case's clients are new devices, the last
            # case's retired, so the list is empty until ownb publishes
            # (seen on MongooseIM: device 2 read it 200 ms before that).
            waitUntil {[ownListed [tacky client $B]] && [ownListed [tacky client $A]]} 20000
            set done [namespace current]::_prep[incr [namespace current]::Seq]
            set $done 0
            $A2 omemo prepare_chat -jid $B -command [list apply {{v args} { set $v 1 }} $done]
            wait_var $done $TIMEOUT
            waitUntil {[[tacky client $B] omemo device_id] in [$A2 omemo device_list -jid $B]
                && [[tacky client $A] omemo device_id] in [$A2 omemo device_list -jid $A]} 20000
        }
        settle 1500
    }

    # Whether client $c's own OMEMO device is on its account's list as the
    # server holds it (its own list's event come back).
    proc ownListed {c} {
        set dev [$c omemo device_id]
        expr {$dev ni {"" 0} && $dev in [$c omemo device_list -jid [$c omemo account_jid]]}
    }

    proc cleanup {} {
        variable A2
        variable Listen
        catch {tacky unlisten $Listen}
        if {$A2 ne ""} { catch {$A2 destroy} }
        set A2 ""
        server_tacky_destroy
    }

    proc sendAndWatch {body} {
        variable A
        variable A2
        variable B
        variable Alerts
        $A2 message send -chat $B -body $body
        waitUntil {[llength [rowsOf [tacky client $A] $B $body]] && [llength [rowsOf [tacky client $B] $A $body]]}
        # notify_delay_ms (500) and more
        settle 2000
        list [lmap m [rowsOf [tacky client $A] $B $body] { dict get $m is_outgoing }] \
            [lmap m [rowsOf [tacky client $A] $B $body] { dict getdef $m encryption "" }] \
            $::test::own_notify::Alerts
    }

    test own-notify-plain {device 2's plain send to ownb is outgoing on device 1 and alerts nothing} \
        -constraints withServer \
        -setup { ::test::own_notify::setup 0 } \
        -cleanup { ::test::own_notify::cleanup } \
        -body { ::test::own_notify::sendAndWatch "plain from device two" } \
        -result {1 {{}} {}}

    test own-notify-omemo {device 2's OMEMO send to ownb is outgoing on device 1 and alerts nothing} \
        -constraints withServer \
        -setup { ::test::own_notify::setup 1 } \
        -cleanup { ::test::own_notify::cleanup } \
        -body { ::test::own_notify::sendAndWatch "omemo from device two" } \
        -result {1 omemo {}}

    proc sendWhileAway {body} {
        variable A
        variable A2
        variable B
        variable TIMEOUT
        tacky account disable -acc $A
        settle 500
        $A2 message send -chat $B -body $body
        waitUntil {[llength [rowsOf [tacky client $B] $A $body]]}
        set seen [expect_events [list [list message <CatchupDone> -acc $A -jid ""]]]
        tacky account enable -acc $A
        wait_expected $seen $TIMEOUT
        waitUntil {[llength [rowsOf [tacky client $A] $B $body]]}
        settle 2000
        list [lmap m [rowsOf [tacky client $A] $B $body] { dict get $m is_outgoing }] \
            $::test::own_notify::Alerts
    }

    test own-notify-plain-catchup {device 2's plain send while device 1 was away: outgoing at the catch-up, no alert} \
        -constraints withServer \
        -setup { ::test::own_notify::setup 0 } \
        -cleanup { ::test::own_notify::cleanup } \
        -body { ::test::own_notify::sendWhileAway "plain while away" } \
        -result {1 {}}

    test own-notify-omemo-catchup {device 2's OMEMO send while device 1 was away: outgoing at the catch-up, no alert} \
        -constraints withServer \
        -setup { ::test::own_notify::setup 1 } \
        -cleanup { ::test::own_notify::cleanup } \
        -body { ::test::own_notify::sendWhileAway "omemo while away" } \
        -result {1 {}}

    test own-notify-control {ownb's message to owna alerts on device 1 (the listener hears)} \
        -constraints withServer \
        -setup { ::test::own_notify::setup 0 } \
        -cleanup { ::test::own_notify::cleanup } \
        -body {
            variable A
            variable B
            tacky message send -acc $B -chat $A -body "to owna"
            waitUntil {[llength $::test::own_notify::Alerts]}
            # Both of owna's clients in this process tell it under owna.
            lsort -unique $::test::own_notify::Alerts
        } -result {{ownb@example.local {to owna}}}
}
cleanupTests
