# XEP-0491 WebXDC state updates and realtime data under OMEMO 2 through a
# real server (since 1.3.0), between wxa and wxb, contacts and accounts of
# their own (romeo's and juliet's device lists carry every suite's dead
# devices): an update and realtime data go inside the envelope (webxdc.tcl
# Deliver) with nothing of the app beside the ciphertext, and the receiver
# files and tells them after decryption. The clear path is test_apps.tcl's.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::webxdc_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable A wxa@example.local
    variable B wxb@example.local
    variable NS_WX urn:xmpp:webxdc:0
    variable Seq 0
    variable Wire {}

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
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

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {omemo} {
        variable A
        variable B
        variable TIMEOUT
        server_tacky
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        server_befriend $A $B
        foreach acc [list $A $B] peer [list $B $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value $omemo
        }
        set ::test::webxdc_int::Realtime {}
        tacky listen -tag wxint webxdc <Realtime> {apply {{ev} {
            lappend ::test::webxdc_int::Realtime [list [dict get $ev -acc] [dict get $ev -data]]
        }}}
    }

    proc cleanup {} {
        catch {tacky unlisten wxint}
        server_tacky_destroy
    }

    # B's updates of instance $app in its chat with A: {sender info payload}.
    proc updatesAtB {app} {
        variable A
        variable B
        lmap u [tacky webxdc updates -acc $B -jid $A -app_id $app] {
            list [dict get $u sender] [dict get $u info] [dict get $u payload]
        }
    }

    # The messages A's session writes to B (session send, traced).
    proc onSend {cmd op} {
        variable Wire
        variable B
        set node [lindex $cmd 2]
        if {[dict get $node tag] ne "message"} return
        if {[catch {jid bare [dict get [dict get $node attrs] to]} to] || $to ne $B} return
        lappend Wire $node
    }

    proc newApp {} { return wx-int-[clock milliseconds]-[incr [namespace current]::Seq] }

    test webxdc-int-under-omemo-2-the-update-and-data-are-sealed \
        {with OMEMO on both ways, A's update and realtime data go out as OMEMO 2 with no <thread/>, <x/>, <data/> or body beside the ciphertext, and B files the update and tells the data after decrypting them} \
        -setup { ::test::webxdc_int::setup 1 } -cleanup { ::test::webxdc_int::cleanup } \
        -constraints withServer -body {
            variable A
            variable B
            variable NS_WX
            variable Wire
            variable TIMEOUT
            set app [newApp]
            # Both sides' lists in, as a chat in use has them.
            [tacky client $A] omemo envelope_check $B
            [tacky client $B] omemo envelope_check $A
            waitUntil {[[tacky client $A] omemo envelope_check $B] eq ""} $TIMEOUT
            set Wire {}
            trace add execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            try {
                tacky webxdc send_update -acc $A -jid $B -app_id $app -payload {{"n":2}} -info "A moved again."
                waitUntil {[llength [updatesAtB $app]] == 1} [expr {2 * $TIMEOUT}]
                tacky webxdc send_realtime -acc $A -jid $B -app_id $app -data "sealed"
                waitUntil {[llength $::test::webxdc_int::Realtime] >= 1}
            } finally {
                trace remove execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            }
            set sealed [lmap m $Wire {
                if {![llength [xsearch $m encrypted -ns urn:xmpp:omemo:2]]} continue
                set m
            }]
            list [llength $sealed] \
                [lsort -unique [lmap m $Wire {
                    expr {[llength [xsearch $m x -ns $NS_WX]] + [llength [xsearch $m data -ns $NS_WX]]
                        + [llength [xsearch $m thread]] + [llength [xsearch $m body]]}
                }]] \
                [lsort [lmap m $sealed { xsearch $m -get @type }]] \
                [updatesAtB $app] [lindex $::test::webxdc_int::Realtime 0]
        } -result {2 0 {chat headline} {{wxa@example.local {A moved again.} {{"n":2}}}} {wxb@example.local sealed}}
}

cleanupTests
