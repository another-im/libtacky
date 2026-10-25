# Scheduled and silent messages against a real server (urn:tacky:schedule:0,
# urn:tacky:silent:0; docs/protocol/schedule-0.md, silent-0.md): the
# ejabberd rig with anotherim-server's mod_schedule mounted into it
# (tests/servers/with_ejabberd.sh EJABBERD_MOD_SCHEDULE, which exports
# XMPP_SCHEDULE=1), romeo scheduling messages to juliet: the server's
# disco#info, a message released at its time from romeo's bare JID and
# reaching juliet and romeo's own history (the sent carbon), an edit and a
# cancel, send now, and a silent message's marker arriving at juliet.
# Without the module every test is skipped on `scheduleServer`.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::schedule_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    ::tcltest::testConstraint scheduleServer \
        [expr {[info exists ::env(XMPP_SCHEDULE)] && $::env(XMPP_SCHEDULE) eq "1"}]

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
        # In the clear: neither has OMEMO devices for the other here.
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # An async call's answer: {ok RESULT} or {error MESSAGE}.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::r[incr [namespace current]::n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }
    variable n 0

    # Wait until $script (an expression) holds, at most $ms.
    proc until {script {ms 40000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { error "timed out waiting for: $script" }
            after 100 {set ::test::schedule_int::tick 1}
            vwait ::test::schedule_int::tick
        }
    }

    proc history {acc jid} {
        dict get [[tacky client $acc] message messagestore get latest $jid] messages
    }

    proc bodies {acc jid} {
        lmap m [history $acc $jid] { ::test::helpers::msgText $m }
    }

    proc scheduled {acc jid} {
        tacky schedule list -acc $acc -chat $jid
    }

    # The scheduled row a send answered $ts for, or "" (the server keeps
    # the accounts' items from test to test; each test reads its own).
    proc row {acc jid ts} {
        foreach r [scheduled $acc $jid] {
            if {[dict get $r timestamp] == $ts} { return $r }
        }
        return ""
    }

    proc status {acc jid ts} {
        set r [row $acc $jid $ts]
        expr {$r eq "" ? "" : [dict get $r server_status]}
    }

    set common {
        -constraints {withServer scheduleServer}
        -setup { ::test::schedule_int::setup }
        -cleanup { ::test::schedule_int::cleanup }
    }

    test schedule-int-the-server-schedules {schedule supported: the account's server advertises the feature and its horizon} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [call schedule supported -acc $ROMEO -chat $JULIET] ok r
            list $ok [dict get $r supported] [expr {[dict get $r max_at] > [clock microseconds] + 86400 * 1000000}]
        } -result {ok 1 1}

    test schedule-int-a-message-goes-at-its-time {a message scheduled 15 s ahead is held by the server, then reaches juliet from romeo, and romeo's row moves from the list into his history} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            call schedule supported -acc $ROMEO -chat $JULIET
            set at [expr {[clock microseconds] + 15 * 1000000}]
            set ts [tacky message send -acc $ROMEO -chat $JULIET -body "fifteen seconds later" -at $at]
            until {[status $ROMEO $JULIET $ts] eq "scheduled"}
            set early [list [expr {"fifteen seconds later" in [bodies $JULIET $ROMEO]}] \
                [expr {"fifteen seconds later" in [bodies $ROMEO $JULIET]}]]
            until {"fifteen seconds later" in [bodies $JULIET $ROMEO]}
            set got [expr {[clock microseconds] >= $at - 1000000}]
            until {"fifteen seconds later" in [bodies $ROMEO $JULIET] && [row $ROMEO $JULIET $ts] eq ""}
            set mine [lindex [history $ROMEO $JULIET] end]
            list $early $got [dict get $mine is_outgoing] [dict get $mine server_status] \
                [expr {[dict get $mine server_id] ne ""}]
        } -result {{0 0} 1 1 {} 1}

    test schedule-int-edit-and-cancel {an edit changes the held text at the server (a second device's list shows it), and a cancel removes it for good} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            call schedule supported -acc $ROMEO -chat $JULIET
            set ts [tacky message send -acc $ROMEO -chat $JULIET -body "first draft" \
                -at [expr {[clock microseconds] + 3600 * 1000000}]]
            until {[status $ROMEO $JULIET $ts] eq "scheduled"}
            lassign [call schedule edit -acc $ROMEO -chat $JULIET -timestamp $ts -body "second draft"] eok
            set body [dict get [row $ROMEO $JULIET $ts] content body]
            lassign [call schedule cancel -acc $ROMEO -chat $JULIET -timestamp $ts] cok
            list $eok $body $cok [row $ROMEO $JULIET $ts] \
                [expr {"second draft" in [bodies $JULIET $ROMEO]}]
        } -result {ok {second draft} ok {} 0}

    test schedule-int-send-now {send_now releases a message held for an hour: juliet has it at once} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            call schedule supported -acc $ROMEO -chat $JULIET
            set ts [tacky message send -acc $ROMEO -chat $JULIET -body "not an hour" \
                -at [expr {[clock microseconds] + 3600 * 1000000}]]
            until {[status $ROMEO $JULIET $ts] eq "scheduled"}
            lassign [call schedule send_now -acc $ROMEO -chat $JULIET -timestamp $ts] ok
            until {"not an hour" in [bodies $JULIET $ROMEO]} 20000
            until {"not an hour" in [bodies $ROMEO $JULIET]} 20000
            list $ok [row $ROMEO $JULIET $ts]
        } -result {ok {}}

    test schedule-int-a-silent-message-arrives-silent {a message sent with -silent reaches juliet as a silent row} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            tacky message send -acc $ROMEO -chat $JULIET -body "good night" -silent 1
            until {"good night" in [bodies $JULIET $ROMEO]} 20000
            dict getdef [lindex [history $JULIET $ROMEO] end] silent 0
        } -result {1}
}
