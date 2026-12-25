# One clock (message.tcl LiveStamp's header, since 1.2.23) on a real
# server: this process's clock is set two minutes ahead of the server's --
# the user's iPhone of 2026-11-18 -- by remapping the clock ensemble's
# seconds, milliseconds and microseconds for the suite (every client in
# the process reads it; the server's stamps stay on its own clock). What
# the device proved: a propose the server held a few seconds read as two
# minutes old and was missed without a ring (calls.tcl TrustedAge), and a
# row the server stamped sorted two minutes under the rows that had come
# live before it (anotherim-swift #68). Accounts skewa/skewb, on no other
# suite's roster or archive.

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::clock_skew_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable A skewa@example.local
    variable B skewb@example.local
    variable SKEW_S 120
    variable Seq 0
    variable SavedMap ""
    variable IncomingSid ""

    proc skewOn {} {
        variable SavedMap
        variable SKEW_S
        if {$SavedMap ne ""} return
        set SavedMap [namespace ensemble configure ::clock -map]
        proc ::test::clock_skew_int::us {} [list expr "\[::tcl::clock::microseconds\] + $SKEW_S * 1000000"]
        proc ::test::clock_skew_int::ms {} [list expr "\[::tcl::clock::milliseconds\] + $SKEW_S * 1000"]
        proc ::test::clock_skew_int::s {} [list expr "\[::tcl::clock::seconds\] + $SKEW_S"]
        set m $SavedMap
        dict set m microseconds ::test::clock_skew_int::us
        dict set m milliseconds ::test::clock_skew_int::ms
        dict set m seconds ::test::clock_skew_int::s
        namespace ensemble configure ::clock -map $m
    }

    proc skewOff {} {
        variable SavedMap
        if {$SavedMap eq ""} return
        namespace ensemble configure ::clock -map $SavedMap
        set SavedMap ""
    }

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc rows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 200] messages
    }

    proc bodies {acc chat} {
        lmap m [rows $acc $chat] {
            set t [::test::helpers::msgText $m]
            if {$t eq ""} continue
            set t
        }
    }

    proc rowTs {acc chat body} {
        foreach m [rows $acc $chat] {
            if {[::test::helpers::msgText $m] eq $body} { return [dict get $m timestamp] }
        }
        return ""
    }

    # The server has handled everything $acc wrote before (a ping's answer).
    proc flush {acc} {
        variable HOST
        variable TIMEOUT
        set v [namespace current]::_ping[incr [namespace current]::Seq]
        set $v 0
        [tacky client $acc] iq request -type get -to $HOST \
            -payload [j ping -ns urn:xmpp:ping] \
            -command [list apply {{v args} { set $v 1 }} $v]
        wait_value $v 1 $TIMEOUT
    }

    proc send {from to body} {
        [tacky client $from] conn writeImmediate [j message -type chat -to $to \
            -id skew-[incr [namespace current]::Seq] {
            j body -body $body
        }]
    }

    proc onIncoming {argsL} {
        variable IncomingSid
        set IncomingSid [dict get $argsL -sid]
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable TIMEOUT
        variable IncomingSid ""
        skewOn
        server_tacky
        foreach acc [list $A $B] {
            set user [lindex [split $acc @] 0]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        server_befriend $A $B
        foreach {acc peer} [list $A $B $B $A] {
            catch {[tacky client $acc] omemo set_enabled -jid $peer -value 0}
        }
        tacky listen -tag clock_skew calls <Incoming> -acc $B ::test::clock_skew_int::onIncoming
    }

    proc cleanup {} {
        catch {tacky unlisten clock_skew}
        catch {server_tacky_destroy}
        skewOff
    }

    set common {
        -constraints withServer
        -setup   { ::test::clock_skew_int::setup }
        -cleanup { ::test::clock_skew_int::cleanup }
    }

    # The offset the message module learnt at the fresh <Ready> (XEP-0202):
    # about -120 s, the server behind us. "" where the server does not
    # answer urn:xmpp:time -- and then nothing below can be placed.
    test clockskew-int-server-time-is-learnt \
        {with the device two minutes fast, the server's XEP-0202 answer is learnt at the fresh stream: about -120 s} \
        {*}$common -body {
            set c [tacky client $B]
            waitUntil {[$c message ServerOffsetFresh]} 10000
            set off [$c message ServerOffset]
            expr {abs($off + 120000000) < 5000000}
        } -result 1

    # anotherim-swift #68: four rows live, then one the server stored while
    # we were away; it comes in the fresh stream's flush or catch-up with the
    # server's stamp, and sorts after the four.
    test clockskew-int-stored-row-sorts-after-the-live-rows \
        {with the device two minutes fast, a message the server stored while we were away sorts after the four that came live before it, and is filed near its arrival on our clock} \
        {*}$common -body {
            foreach n {1 2 3 4} { send $A $B "live $n" }
            waitUntil {[llength [bodies $B $A]] >= 4}
            tacky account disable -acc $B
            settle 1500
            send $A $B "stored 5"
            flush $A
            set back [clock microseconds]
            tacky account enable -acc $B
            wait_events [list [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
            waitUntil {"stored 5" in [bodies $B $A]}
            set ts [rowTs $B $A "stored 5"]
            list [lrange [bodies $B $A] end-4 end] \
                [expr {$ts > [rowTs $B $A "live 4"]}] \
                [expr {abs($ts - $back) < 30000000}]
        } -result {{{live 1} {live 2} {live 3} {live 4} {stored 5}} 1 1}

    # The locked iPhone that never rang: a propose the server stored while
    # the callee was away, a few seconds old by the server's clock, is
    # 120 s and more old by ours without the offset. notOpenfire: its rig's
    # offline store is off and its archive keeps no bodiless message
    # (with_openfire.sh), so nothing holds the propose while the callee is
    # away (2 of 3 rig runs, 2026-12-14).
    test clockskew-int-stored-propose-rings \
        {with the device two minutes fast, a propose the server held a few seconds while the callee was away rings when it comes back, and is not missed as stale} \
        {*}$common -constraints {withServer realMedia notPlainOpenfire} -body {
            tacky account disable -acc $B
            settle 1500
            set sid [tacky calls start -acc $A -to $B]
            flush $A
            settle 2000
            tacky account enable -acc $B
            set rang 1
            if {[catch {waitUntil {$::test::clock_skew_int::IncomingSid eq $sid} 20000}]} {
                set rang 0
            }
            set missed 0
            foreach m [rows $B $A] {
                set c [dict getdef $m content {}]
                if {[dict getdef $c type ""] eq "call" && [dict getdef $c sid ""] eq $sid
                        && [dict getdef $c state ""] eq "missed"} { set missed 1 }
            }
            catch {tacky calls hangup -acc $A -sid $sid}
            list $rang $missed
        } -result {1 0}

}

cleanupTests
