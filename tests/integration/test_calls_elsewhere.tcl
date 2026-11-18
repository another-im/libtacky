# A 1:1 call to an account on two devices, one of them answering: the
# other stops ringing. The user, 2026-11-18 (and a tester the day before):
# "when I'm called, it rings on all my devices, and when I accepted the
# call on the PC, the phone kept ringing for quite a long time".
#
# Juliet's PC is the `tacky` account; her phone is a second libtacky client
# of juliet beside it with a store of its own (test_two_devices.tcl's
# twin). Live, the phone hears the PC's <proceed/> or <reject/> as a sent
# carbon. A phone that was off the stream when the call came (its app
# killed, a session the server did not resume) never gets the propose:
# the server routed it to the PC alone. What it reads at its next
# session's catch-up is the archive, where the propose and the PC's answer
# (or Romeo's retract) are, both with <store/> (calls ObserveArchive).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::calls_elsewhere_int {

    variable HOST example.local
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable PHONE ""
    variable Seq 0
    variable IncomingSid ""

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Juliet's phone: another session of juliet outside tacky's account
    # table, a fresh store, a resource of its own.
    proc phone {} {
        variable HOST
        variable PHONE
        set c [tacky_client [namespace current]::phone[incr [namespace current]::Seq] \
            -username juliet -password julietpass -host $HOST \
            -resource phone-[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        set PHONE $c
        return $c
    }

    proc phoneGone {} {
        variable PHONE
        if {$PHONE ne ""} { catch {$PHONE destroy} }
        set PHONE ""
    }

    proc onIncoming {argsL} {
        variable IncomingSid
        set IncomingSid [dict get $argsL -sid]
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable IncomingSid ""
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] 20000
        foreach acc [list $ROMEO $JULIET] {
            set c [tacky client $acc]
            waitUntil {[$c presence is_online -jid $acc]} 5000
        }
        tacky listen -tag calls_elsewhere calls <Incoming> -acc $JULIET \
            ::test::calls_elsewhere_int::onIncoming
    }

    proc cleanup {} {
        phoneGone
        catch {tacky unlisten calls_elsewhere}
        server_tacky_destroy
    }

    # The call rows client $c holds for $sid: {state direction}.
    proc rows {c peer sid} {
        set out {}
        foreach m [dict get [$c message messagestore get latest $peer] messages] {
            set k [dict getdef $m content {}]
            if {[dict getdef $k type ""] ne "call" || [dict getdef $k sid ""] ne $sid} continue
            lappend out [list [dict get $k state] [dict get $k direction]]
        }
        return $out
    }

    # Whether client $c holds the call $sid (ringing, answered or up).
    proc holds {c sid} {
        foreach call [$c calls list] {
            if {[dict get $call sid] eq $sid} { return 1 }
        }
        return 0
    }

    # Romeo's call to Juliet, once her PC rings: its sid.
    proc call {} {
        variable ROMEO
        variable JULIET
        variable IncomingSid
        set sid [tacky calls start -acc $ROMEO -to $JULIET]
        waitUntil {$::test::calls_elsewhere_int::IncomingSid eq $sid}
        return $sid
    }

    set common {
        -constraints withServer
        -setup { ::test::calls_elsewhere_int::setup }
        -cleanup { ::test::calls_elsewhere_int::cleanup }
    }

    test calls-elsewhere-int-live-decline-on-the-pc-stops-the-phone \
        {both devices online: the PC declines, the phone (ringing) stops at once on the reject's carbon, its row other_device; Romeo hears declined} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [call]
            waitUntil {[holds $p $sid]}
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]} 5000
            waitUntil {[llength [rows $p $ROMEO $sid]]} 5000
            list [rows $p $ROMEO $sid] [rows [tacky client $JULIET] $ROMEO $sid]
        } -result {{{other_device in}} {{declined in}}}

    test calls-elsewhere-int-live-answer-on-the-pc-stops-the-phone \
        {both devices online: the PC answers, the phone (ringing) stops on the proceed's carbon, its row other_device} \
        {*}$common -constraints {withServer realMedia} -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [call]
            waitUntil {[holds $p $sid]}
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]} 5000
            set phoneRows [rows $p $ROMEO $sid]
            catch {tacky calls hangup -acc $ROMEO -sid $sid}
            set phoneRows
        } -result {{other_device in}}

    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-pcs-answer-from-the-archive \
        {the phone off the stream when the call came (the propose went to the PC alone), the PC declines; the phone's next session reads both from the archive and ends the call as other_device without ringing} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set sid [call]
            tacky calls reject -acc $JULIET -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            list [rows $p $ROMEO $sid] [holds $p $sid]
        } -result {{{other_device in}} 0}

    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-callers-retract \
        {the phone off the stream, Romeo gives up before anyone answers; the phone's next session reads the propose and the retract and logs a missed call, ringing nothing} \
        {*}$common -body {
            variable ROMEO
            set sid [call]
            tacky calls hangup -acc $ROMEO -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            list [rows $p $ROMEO $sid] [holds $p $sid]
        } -result {{{missed in}} 0}

    test calls-elsewhere-int-a-phone-off-the-stream-rings-a-call-still-ringing \
        {the phone off the stream when the call came, nobody has answered yet: its next session rings it from the archive, and the PC's decline then stops it} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set sid [call]
            set p [phone]
            waitUntil {[holds $p $sid]} 15000
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]} 5000
            rows $p $ROMEO $sid
        } -result {{other_device in}}
}
