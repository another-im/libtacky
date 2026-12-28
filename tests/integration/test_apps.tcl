# XEP-0491 WebXDC and XEP-0483 meeting invitations against a real server
# (neither needs anything of it but routing, carbons and the archive).
# romeo's device A (the `tacky` account), device B (a second libtacky
# client of romeo with a store of its own), and juliet. An update A sends
# reaches juliet and B as the same instance's update; juliet's realtime data
# reaches A live and is stored nowhere; a meeting invitation A sends is
# juliet's <Invited>, and her accept A's <Answered>.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::apps_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable B ""
    variable Events {}

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable B
        variable TIMEOUT
        variable Events
        set Events {}
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        server_befriend $ROMEO $JULIET
        foreach acc [list $ROMEO $JULIET] peer [list $JULIET $ROMEO] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        foreach {mod ev} {webxdc Update webxdc Realtime meetings Invited meetings Answered} {
            tacky listen -tag apps_int_$ev $mod <$ev> [list apply {{name ev} {
                lappend ::test::apps_int::Events [list $name [dict get $ev -acc]]
            }} $ev]
        }
        set B [twin devb devb]
        $B omemo set_enabled -jid $JULIET -value 0
        settle 1500
    }

    proc cleanup {} {
        variable B
        foreach ev {Update Realtime Invited Answered} { catch {tacky unlisten apps_int_$ev} }
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    proc updates {c chat app} {
        lmap u [$c webxdc updates -jid $chat -app_id $app] {
            list [dict get $u serial] [dict get $u sender] [dict get $u is_own] [dict get $u payload]
        }
    }

    proc seen {name acc} {
        variable Events
        expr {[list $name $acc] in $Events}
    }

    set common {
        -setup { ::test::apps_int::setup }
        -cleanup { ::test::apps_int::cleanup }
    }

    test webxdc-int-an-update-reaches-the-peer-and-our-other-device \
        {A's send_update is juliet's update of the instance, from romeo, and B's, ours, through its carbon; what it says is one row of juliet's chat, nobody's} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            set app 018fe972-ea89-7f4b-90f8-729b85b7f32d
            # Juliet's rows with Romeo after this point: on a rig the earlier
            # suites used, her catch-up files theirs too.
            set mark [expr {[clock microseconds] - 200000}]
            tacky webxdc send_update -acc $ROMEO -jid $JULIET -app_id $app \
                -payload {{"move":"e4"}} -info "Romeo moved."
            set ju [tacky client $JULIET]
            waitUntil {[llength [updates $ju $ROMEO $app]] && [llength [updates $B $JULIET $app]]}
            list [updates $ju $ROMEO $app] [updates $B $JULIET $app] \
                [updates [tacky client $ROMEO] $JULIET $app] \
                [lmap m [dict get [$ju message messagestore get latest $ROMEO] messages] {
                    if {[dict get $m timestamp] <= $mark} continue
                    list [dict get $m content type] [dict get $m content body] [dict get $m from_jid]
                }] \
                [seen Update $JULIET]
        } -result {{{1 romeo@example.local 0 {{"move":"e4"}}}} {{1 romeo@example.local 1 {{"move":"e4"}}}} {{1 romeo@example.local 1 {{"move":"e4"}}}} {{webxdc_info {Romeo moved.} {}}} 1}

    test webxdc-int-realtime-data-reaches-the-online-peer \
        {juliet's send_realtime reaches A live as <Realtime> and leaves no update anywhere} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            # An instance of its own: the accounts' stores outlive a test.
            set app 5d2c0a8e-1f43-4b7a-9e61-0c3b8d7f2a19
            tacky webxdc send_realtime -acc $JULIET -jid $ROMEO -app_id $app -data "hello\n"
            waitUntil {[seen Realtime $ROMEO]}
            list [seen Realtime $ROMEO] [updates [tacky client $ROMEO] $JULIET $app] \
                [updates [tacky client $JULIET] $ROMEO $app]
        } -result {1 {} {}}

    test webxdc-int-a-notify-missed-is-told-once-on-return \
        {juliet is away while an update says something to her and an info goes with it: back, she is told once, by <Notify> with the app; away and back again, nothing more} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable Notes {}
            set app 7b0f4c1a-3f0e-4a57-8d5a-2f6a1c9be0d4
            set text "your move [clock microseconds]"
            tacky listen -tag apps_int_note notify <Notify> {apply {{ev} {
                if {[dict getdef $ev -app_id ""] ne ""} {
                    lappend ::test::apps_int::Notes [list [dict get $ev -acc] [dict get $ev -jid] [dict get $ev -app_id] [dict get $ev -body] [dict get $ev -mention]]
                }
            }}}
            set again {
                tacky account enable -acc $JULIET
                wait_events [list [list message <CatchupDone> -acc $JULIET -jid ""]] $::test::apps_int::TIMEOUT
                settle 1500
            }
            try {
                tacky account disable -acc $JULIET
                settle 1000
                tacky webxdc send_update -acc $ROMEO -jid $JULIET -app_id $app -payload {{"move":"e5"}} \
                    -info "Romeo moved again." -notify "{\"xmpp:juliet@example.local\":\"$text\"}"
                settle 1000
                eval $again
                waitUntil {[llength $Notes]}
                tacky account disable -acc $JULIET
                settle 1000
                eval $again
            } finally { tacky unlisten apps_int_note }
            expr {$Notes eq [list [list $JULIET $ROMEO $app $text 1]] ? "once" : $Notes}
        } -result once

    test meetings-int-an-invitation-is-told-and-answered \
        {A's meeting invitation is juliet's <Invited>; her accept of it is A's <Answered>} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            set id [tacky meetings invite -acc $ROMEO -jid $JULIET \
                -url https://meet.example.local/standards -type jitsi -desc Standards]
            waitUntil {[seen Invited $JULIET]}
            tacky meetings accept -acc $JULIET -jid $ROMEO -id $id
            waitUntil {[seen Answered $ROMEO]}
            list [seen Invited $JULIET] [seen Answered $ROMEO]
        } -result {1 1}
}
