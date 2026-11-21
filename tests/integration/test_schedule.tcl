# Scheduled and silent messages against a real server (https://ns.another.im/schedule/0,
# https://ns.another.im/silent/0; docs/protocol/schedule-0.md, silent-0.md): the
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
package require tacky::xmpp::component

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
        # The roster fetch too (roster <Changed> clear is its answer): the
        # not-registered case reads romeo's subscription to the component
        # domain, and before 2026-11-02 it read it before the fetch had
        # answered, so a subscription an earlier suite left (test_mtproto_gateway
        # subscribes romeo to the gateway) was not seen by the case's own
        # check but was by the schedule module a moment later.
        wait_events [concat [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }] \
            [lmap a [list $ROMEO $JULIET] { list roster <Changed> -acc $a -action clear }]]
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

    # -- a hostile domain that says it schedules (the audit of 2026-10-26, #1) --
    #
    # A component on the rig's listener (helpers.tcl server_component) plays
    # a domain romeo is not registered with that advertises the feature under
    # a gateway identity, answers every list with an item carrying an OMEMO
    # payload "from" one of romeo's devices, and sends romeo a <changed/>.
    # Nothing of it may be asked or read: no disco#info, no list, no row, and
    # romeo's own devices' keys and trust as they were. Runs on both rigs,
    # with or without mod_schedule.

    variable Evil ""
    variable EvilAsked {}

    proc evilIq {h req} {
        variable EvilAsked
        set q [lindex [dict get $req children] 0]
        # Every client walks its server's items by disco#info at sign-in;
        # what counts is what the schedule module asks.
        if {[dict get $q tag] ne "query"} {
            lappend EvilAsked [list [dict get $req attrs from] [dict get $q tag]]
        }
        if {[dict get $q tag] eq "query"} {
            tacky::xmpp::component reply $h $req [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type telegram -name Evil
                j feature -var http://jabber.org/protocol/disco#info
                j feature -var https://ns.another.im/schedule/0
            }]
            return
        }
        set dom [dict get [server_component] domain]
        tacky::xmpp::component reply $h $req [j list -ns https://ns.another.im/schedule/0 {
            j item -id E1 -to x@$dom -type chat -at 2030-01-01T00:00:00Z -origin-id planted1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -ns jabber:client -to x@$dom -type chat -id planted1 {
                        j encrypted -ns eu.siacs.conversations.axolotl {
                            j header -sid 12345 {
                                j key -rid 1 -prekey true -body AAAA
                                j iv -body AAAAAAAAAAAAAAAA
                            }
                            j payload -body AAAA
                        }
                        j body -body planted
                    }
                }
            }
        }]
    }

    proc evilUp {} {
        variable Evil
        variable EvilAsked
        variable TIMEOUT
        set EvilAsked {}
        set c [server_component]
        set Evil [tacky::xmpp::component new -domain [dict get $c domain] \
            -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
            -name Evil -backoff {500} -command [list apply {{h ev} {}}]]
        foreach type {get set} {
            tacky::xmpp::component handle $Evil iq $type https://ns.another.im/schedule/0 [namespace current]::evilIq
        }
        tacky::xmpp::component handle $Evil iq get http://jabber.org/protocol/disco#info \
            [namespace current]::evilIq
        tacky::xmpp::component connect $Evil
        until {[dict get [tacky::xmpp::component status $Evil] ready]} $TIMEOUT
    }

    proc evilDown {} {
        variable Evil
        if {$Evil ne ""} { catch {tacky::xmpp::component destroy $Evil} }
        set Evil ""
    }

    test schedule-int-a-domain-we-are-not-registered-with-is-never-our-scheduler {a domain that advertises the feature under a gateway identity, romeo not registered with it, is never asked for a list or a submit, its <changed/> plants no row, a send to its user is not submitted to it, and romeo's own OMEMO devices are as they were} \
        -constraints withServer \
        -setup { ::test::schedule_int::evilUp; ::test::schedule_int::setup } \
        -cleanup { ::test::schedule_int::cleanup; ::test::schedule_int::evilDown } \
        -body {
            variable ROMEO
            variable Evil
            variable EvilAsked
            set dom [dict get [server_component] domain]
            set c [tacky client $ROMEO]
            # Not registered with it: a subscription an earlier suite left
            # in the server's roster (the gateway suites') goes first, and
            # the case waits for it ([roster get] does not list a transport,
            # so the domain is asked by name).
            if {[$c roster subscription -jid $dom] in {to both from}} {
                puts stderr "schedule-int: romeo was subscribed to $dom: removed first"
                $c roster remove -jid $dom
                set end [expr {[clock milliseconds] + 5000}]
                while {[clock milliseconds] < $end
                        && [$c roster subscription -jid $dom] in {to both from}} {
                    after 100 {set ::test::schedule_int::tick 1}
                    vwait ::test::schedule_int::tick
                }
            }
            $c omemo set_enabled -jid x@$dom -value 0
            # Romeo's own devices once his sign-in settled: id, key, trust.
            proc ownKeys {c jid} {
                lsort [lmap d [$c omemo trust_list -jid $jid] {
                    list [dict get $d device] [dict get $d fingerprint] [dict get $d trust]
                }]
            }
            # Romeo's own device list has to have landed before it is the
            # baseline: a fixed 3 s was too short on a host at load 25 (the
            # merged tree's whole set of 2026-11-02, Prosody: the list still
            # empty, the case's third result 0 for the keys alone), so the
            # wait is for the list, 3 s at least and 20 s at most.
            # Nor is a list that just landed settled: its keys and trust
            # come in after it, device by device (2026-11-07, Prosody under
            # six rigs: the baseline taken mid-way, the third result 0). So
            # the baseline is the list once it has stayed the same for two
            # seconds, within the same 20 s.
            set end [expr {[clock milliseconds] + 3000}]
            set most [expr {[clock milliseconds] + 20000}]
            set own [ownKeys $c $ROMEO]
            set since [clock milliseconds]
            while {[clock milliseconds] < $most
                    && ([clock milliseconds] < $end || [llength $own] == 0
                        || [clock milliseconds] - $since < 2000)} {
                after 100 {set ::test::schedule_int::tick 1}
                vwait ::test::schedule_int::tick
                set now [ownKeys $c $ROMEO]
                if {$now ne $own} { set own $now; set since [clock milliseconds] }
            }
            foreach what {added changed} {
                tacky::xmpp::component send $Evil [j message -type headline -to $ROMEO {
                    j changed -ns https://ns.another.im/schedule/0 -with x@$dom -id E1 -what $what
                }]
            }
            lassign [call schedule supported -acc $ROMEO -chat x@$dom] ok r
            catch {tacky message send -acc $ROMEO -chat x@$dom -body "for later" \
                -at [expr {[clock microseconds] + 3600 * 1000000}]}
            set end [expr {[clock milliseconds] + 4000}]
            while {[clock milliseconds] < $end} {
                after 100 {set ::test::schedule_int::tick 1}
                vwait ::test::schedule_int::tick
            }
            set rows [lmap row [scheduled $ROMEO x@$dom] { dict get $row origin_id }]
            foreach row [scheduled $ROMEO x@$dom] {
                catch {tacky schedule cancel -acc $ROMEO -chat x@$dom -timestamp [dict get $row timestamp]}
            }
            set after [ownKeys $c $ROMEO]
            if {$after ne $own} { puts stderr "schedule-int: own devices before {$own} after {$after}" }
            list $EvilAsked [expr {"planted1" in $rows}] \
                [expr {$after eq $own && [llength $own] > 0}]
        } -result {{} 0 1}
}
