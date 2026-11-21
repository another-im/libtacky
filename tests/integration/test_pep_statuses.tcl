# The personal-eventing statuses against a real server's PEP: XEP-0107 mood
# with a specific mood and an expiry (https://ns.another.im/pep-expiry/0), XEP-0108
# activity (heard, followed by the presence status, cleared, expired) and
# XEP-0118 tune (heard, rate-limited, cleared). Two accounts subscribed both
# ways: romeo publishes, juliet hears. The default access model (presence)
# is what carries them, so every server with PEP and +notify passes.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::pepstatus_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable NS_MOOD http://jabber.org/protocol/mood
    variable NS_ACT http://jabber.org/protocol/activity

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        set seen [expect_events [list [list presence <Changed> -acc $JULIET -jid $ROMEO]]]
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        # romeo's session must hold juliet's caps for his PEP items to reach
        # her by +notify (helpers.tcl).
        server_resend_presence $ROMEO $JULIET
        # Start from nothing: an earlier run's statuses are still on romeo's
        # nodes, and the last item comes to juliet with his presence.
        call mood clear -acc $ROMEO
        call activity clear -acc $ROMEO
        set ::test::pepstatus_int::interval $::tacky_tune::MinIntervalMs
    }

    proc cleanup {} {
        catch {set ::tacky_tune::MinIntervalMs $::test::pepstatus_int::interval}
        catch {tacky destroy}
    }

    variable _n 0
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var 20000
        lassign [set $var] status r
        if {$status ne "ok"} { error $r }
        return $r
    }

    # The <mood/> or <activity/> on romeo's node, as juliet reads it.
    proc read_node {node tag} {
        variable ROMEO
        variable JULIET
        set var [namespace current]::_f[incr [namespace current]::_n]
        set $var ""
        [tacky client $JULIET] iq request -type get -to $ROMEO -payload [j pubsub \
            -ns http://jabber.org/protocol/pubsub [list j items -node $node -max_items 1]] \
            -command [list apply {{var tag st} {
                set item [lindex [xsearch $st pubsub items item] end]
                set p [expr {$item eq "" ? "" : [lindex [xsearch $item $tag] 0]}]
                set $var [list [xsearch $st -get @type] \
                    [expr {$p eq "" ? -1 : [llength [dict get $p children]]}]]
            }} $var $tag]
        wait_var $var 10000
        return [set $var]
    }

    proc settle {ms} {
        after $ms {set ::pepstatus_tick 1}
        vwait ::pepstatus_tick
    }

    set common {
        -constraints withServer
        -setup { ::test::pepstatus_int::setup }
        -cleanup { ::test::pepstatus_int::cleanup }
    }

    test pep-int-specific-mood-is-heard {romeo's mood with a specific mood reaches juliet with its namespace} {*}$common -body {
        variable ROMEO
        variable JULIET
        set seen [expect_events [list [list mood <Changed> -acc $JULIET -jid $ROMEO -specific ecstatic]]]
        call mood set -acc $ROMEO -mood happy -specific ecstatic -specific_ns https://example.org/ \
            -text "specific [clock microseconds]"
        wait_expected $seen
        set m [tacky mood get -acc $JULIET -jid $ROMEO]
        list [dict get $m mood] [dict get $m specific] [dict get $m specific_ns]
    } -result {happy ecstatic https://example.org/}

    test pep-int-mood-expiry {romeo's mood with an expiry: juliet hears it, then hears it end at the expiry; romeo's device clears his node; romeo's status follows} {*}$common -body {
        variable ROMEO
        variable JULIET
        variable NS_MOOD
        set at [expr {[clock microseconds] + 3000000}]
        set seen [expect_events [list [list mood <Changed> -acc $JULIET -jid $ROMEO -mood sleepy]]]
        call mood set -acc $ROMEO -mood sleepy -text "nap" -expires $at
        wait_expected $seen
        set during [list [dict get [tacky mood get -acc $JULIET -jid $ROMEO] mood] \
            [dict get [tacky presence own -acc $ROMEO] status]]
        set seen [expect_events [list \
            [list mood <Changed> -acc $JULIET -jid $ROMEO -mood ""] \
            [list mood <Changed> -acc $ROMEO -jid $ROMEO -mood ""]]]
        wait_expected $seen 15000
        # The server clear follows the local one by a fetch and a publish.
        set node {}
        for {set i 0} {$i < 50} {incr i} {
            set node [read_node $NS_MOOD mood]
            if {[lindex $node 1] == 0} break
            settle 100
        }
        list $during [dict get [tacky mood get -acc $JULIET -jid $ROMEO] mood] $node \
            [dict get [tacky presence own -acc $ROMEO] status] \
            [tacky setting get -acc $ROMEO -key mood_expiry_pending]
    } -result {{sleepy nap} {} {result 0} {} {}}

    test pep-int-activity-heard-and-followed {romeo's activity reaches juliet, and with no mood it is romeo's presence status there} {*}$common -body {
        variable ROMEO
        variable JULIET
        set text "activity [clock microseconds]"
        set seen [expect_events [list \
            [list activity <Changed> -acc $JULIET -jid $ROMEO -activity traveling] \
            [list presence <Changed> -acc $JULIET -jid $ROMEO -status $text]]]
        call activity set -acc $ROMEO -activity traveling -specific on_a_train -text $text
        wait_expected $seen
        set a [tacky activity get -acc $JULIET -jid $ROMEO]
        list [dict get $a activity] [dict get $a specific] [expr {[dict get $a text] eq $text}] \
            [expr {[dict get [tacky presence get -acc $JULIET -jid $ROMEO] status] eq $text}]
    } -result {traveling on_a_train 1 1}

    test pep-int-activity-clear-is-heard {romeo clearing his activity empties juliet's copy and his status} {*}$common -body {
        variable ROMEO
        variable JULIET
        call activity set -acc $ROMEO -activity working -specific coding
        set seen [expect_events [list [list activity <Changed> -acc $JULIET -jid $ROMEO -activity ""]]]
        call activity clear -acc $ROMEO
        wait_expected $seen
        list [dict get [tacky activity get -acc $JULIET -jid $ROMEO] activity] \
            [dict get [tacky presence own -acc $ROMEO] status]
    } -result {{} {}}

    test pep-int-activity-expiry {romeo's activity with an expiry ends at juliet at that time and his node is cleared} {*}$common -body {
        variable ROMEO
        variable JULIET
        variable NS_ACT
        set seen [expect_events [list [list activity <Changed> -acc $JULIET -jid $ROMEO -activity eating]]]
        call activity set -acc $ROMEO -activity eating -specific having_lunch \
            -expires [expr {[clock microseconds] + 3000000}]
        wait_expected $seen
        set seen [expect_events [list [list activity <Changed> -acc $JULIET -jid $ROMEO -activity ""]]]
        wait_expected $seen 15000
        set node {}
        for {set i 0} {$i < 50} {incr i} {
            set node [read_node $NS_ACT activity]
            if {[lindex $node 1] == 0} break
            settle 100
        }
        list [dict get [tacky activity get -acc $JULIET -jid $ROMEO] activity] $node
    } -result {{} {result 0}}

    test pep-int-tune-rate-limited {romeo's tunes in quick succession reach juliet as the first and the last only; a clear is heard} {*}$common -body {
        variable ROMEO
        variable JULIET
        set ::tacky_tune::MinIntervalMs 2000
        # Out of the window an earlier test's publish may have opened.
        settle 2100
        set ::pep_tunes {}
        set tag [tacky listen tune <Changed> -acc $JULIET -jid $ROMEO {apply {{ev} {
            lappend ::pep_tunes [list [dict get $ev -active] [dict get $ev -title]]
        }}}]
        set stamp [clock microseconds]
        set seen [expect_events [list [list tune <Changed> -acc $JULIET -jid $ROMEO -title "Three $stamp"]]]
        set ::pep_answers 0
        foreach t {One Two Three} {
            tacky tune set -acc $ROMEO -artist Yes -title "$t $stamp" -length 300 -rating 7 \
                -command {apply {{r} { incr ::pep_answers }}}
        }
        wait_expected $seen
        settle 500
        set heard [lmap e $::pep_tunes { lindex [lindex $e 1] 0 }]
        set g [tacky tune get -acc $JULIET -jid $ROMEO]
        set seen [expect_events [list [list tune <Changed> -acc $JULIET -jid $ROMEO -active 0]]]
        call tune clear -acc $ROMEO
        wait_expected $seen
        tacky unlisten $tag
        list $heard $::pep_answers [dict get $g artist] [dict get $g length] [dict get $g rating] \
            [dict get [tacky tune get -acc $JULIET -jid $ROMEO] active]
    } -result {{One Three} 3 Yes 300 7 0}

    test pep-int-one-status-heard-as-mood-and-presence {romeo's one status (status set) reaches juliet as his mood and as his presence <status/>, which is what Gajim, Conversations, Monal, Movim and converse.js read} {*}$common -body {
        variable ROMEO
        variable JULIET
        set text "On vacation [clock microseconds]"
        set seen [expect_events [list \
            [list status <Changed> -acc $JULIET -jid $ROMEO -emoji "🌴" -text $text -source pep] \
            [list presence <Changed> -acc $JULIET -jid $ROMEO -status "🌴 $text"]]]
        call status set -acc $ROMEO -emoji "🌴" -text $text
        wait_expected $seen
        set st [tacky status get -acc $JULIET -jid $ROMEO]
        list [dict get $st emoji] [expr {[dict get $st text] eq $text}] [dict get $st source] \
            [dict get [tacky mood get -acc $JULIET -jid $ROMEO] mood] \
            [expr {[dict get [tacky presence get -acc $JULIET -jid $ROMEO] status] eq "🌴 $text"}]
    } -result {🌴 1 pep undefined 1}

    test pep-int-one-status-from-a-presence-only-client {with no mood, romeo's explicit presence status (how a presence-only client sets one) is his one status at juliet's, source presence} {*}$common -body {
        variable ROMEO
        variable JULIET
        set text "plain [clock microseconds]"
        set seen [expect_events [list [list status <Changed> -acc $JULIET -jid $ROMEO -text $text -source presence]]]
        tacky presence set -acc $ROMEO -show away -status $text
        wait_expected $seen
        set st [tacky status get -acc $JULIET -jid $ROMEO]
        list [dict get $st emoji] [expr {[dict get $st text] eq $text}] [dict get $st source]
    } -result {{} 1 presence}
}
