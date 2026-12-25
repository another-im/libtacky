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
        if {$PHONE ne ""} { catch {$PHONE omemo retireDevice}; catch {$PHONE destroy} }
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
            # A decline made on another device of ours (since 1.3.0-rc2)
            # names it: {declined in other_device}.
            set row [list [dict get $k state] [dict get $k direction]]
            if {[dict getdef $k reason ""] eq "other_device"} { lappend row other_device }
            lappend out $row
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
        {both devices online: the PC declines, the phone (ringing) stops at once on the reject's carbon, its row declined on another device; Romeo hears declined} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [call]
            waitUntil {[holds $p $sid]}
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]}
            waitUntil {[llength [rows $p $ROMEO $sid]]}
            list [rows $p $ROMEO $sid] [rows [tacky client $JULIET] $ROMEO $sid]
        } -result {{{declined in other_device}} {{declined in}}}

    test calls-elsewhere-int-live-hangup-on-the-pc-stops-the-phone \
        {both devices online: hangup of the ringing call on the PC is a decline, the phone (ringing) stops at once, and Romeo hears declined} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [call]
            waitUntil {[holds $p $sid]}
            tacky calls hangup -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]}
            waitUntil {[llength [rows $p $ROMEO $sid]]}
            waitUntil {![holds [tacky client $ROMEO] $sid]}
            list [rows $p $ROMEO $sid] [rows [tacky client $JULIET] $ROMEO $sid] \
                [rows [tacky client $ROMEO] $JULIET $sid]
        } -result {{{declined in other_device}} {{declined in}} {{declined out}}}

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
            waitUntil {![holds $p $sid]}
            set phoneRows [rows $p $ROMEO $sid]
            catch {tacky calls hangup -acc $ROMEO -sid $sid}
            set phoneRows
        } -result {{other_device in}}

    # notOpenfire: Openfire 5.1.2 archives only messages with a
    # <body/> (its monitoring plugin's ArchiveInterceptor) and its
    # rig's offline store is off (with_openfire.sh), so the bodiless
    # XEP-0353 message never reaches a session that was away.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-pcs-answer-from-the-archive \
        {the phone off the stream when the call came (the propose went to the PC alone), the PC declines; the phone's next session reads both from the archive and ends the call as declined on another device without ringing} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set sid [call]
            tacky calls reject -acc $JULIET -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            list [rows $p $ROMEO $sid] [holds $p $sid]
        } -result {{{declined in other_device}} 0}

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-callers-retract \
        {the phone off the stream, Romeo gives up before anyone answers; the phone's next session reads the propose and the retract and logs a missed call, ringing nothing} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            set sid [call]
            tacky calls hangup -acc $ROMEO -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            list [rows $p $ROMEO $sid] [holds $p $sid]
        } -result {{{missed in}} 0}

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-rings-a-call-still-ringing \
        {the phone off the stream when the call came, nobody has answered yet: its next session rings it from the archive, and the PC's decline then stops it} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set sid [call]
            set p [phone]
            waitUntil {[holds $p $sid]} 15000
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {![holds $p $sid]} 5000
            rows $p $ROMEO $sid
        } -result {{declined in other_device}}

    # The account's calls on every device (calls ObserveSibling; the user,
    # 2026-11-24: "I call from the iPhone and the call is cancelled: never
    # seen on the desktop"). Juliet's PC calls; her phone files the row
    # from the carbons live, or from the archive when it comes later.

    # Juliet's PC calls Romeo, once Romeo rings: its sid.
    proc callOut {} {
        variable ROMEO
        variable JULIET
        set sid [tacky calls start -acc $JULIET -to $ROMEO]
        waitUntil {[holds [tacky client $ROMEO] $sid]}
        return $sid
    }

    test calls-elsewhere-int-live-the-pcs-cancelled-call-on-the-phone \
        {both devices online: the PC calls Romeo and gives up; the phone logs the cancelled outgoing call from the carbons} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [callOut]
            tacky calls hangup -acc $JULIET -sid $sid
            waitUntil {[llength [rows $p $ROMEO $sid]]} 5000
            list [rows $p $ROMEO $sid] [holds $p $sid] [rows [tacky client $JULIET] $ROMEO $sid]
        } -result {{{unanswered out}} 0 {{unanswered out}}}

    test calls-elsewhere-int-live-the-pcs-call-declined-on-the-phone \
        {both devices online: the PC calls Romeo, Romeo declines; the phone logs it declined, outgoing} \
        {*}$common -body {
            variable ROMEO
            set p [phone]
            settle 1500
            set sid [callOut]
            tacky calls reject -acc $ROMEO -sid $sid
            waitUntil {[llength [rows $p $ROMEO $sid]]} 5000
            rows $p $ROMEO $sid
        } -result {{declined out}}

    test calls-elsewhere-int-live-the-pcs-answered-call-on-the-phone \
        {both devices online: the PC calls Romeo, he answers, the PC hangs up; the phone logs an outgoing call that ended} \
        {*}$common -constraints {withServer realMedia} -body {
            variable ROMEO
            variable JULIET
            set p [phone]
            settle 1500
            set sid [callOut]
            tacky calls accept -acc $ROMEO -sid $sid
            settle 4000
            tacky calls hangup -acc $JULIET -sid $sid
            waitUntil {[llength [rows $p $ROMEO $sid]]} 5000
            rows $p $ROMEO $sid
        } -result {{ended out}}

    # notOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-pcs-cancelled-call \
        {the phone off the stream: the PC calls Romeo and gives up; the phone's next session logs the cancelled outgoing call from the archive} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set sid [callOut]
            tacky calls hangup -acc $JULIET -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            list [rows $p $ROMEO $sid] [holds $p $sid]
        } -result {{{unanswered out}} 0}

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-the-pcs-declined-call \
        {the phone off the stream: the PC calls Romeo, Romeo declines; the phone's next session logs it declined, outgoing} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            set sid [callOut]
            tacky calls reject -acc $ROMEO -sid $sid
            settle 1000
            set p [phone]
            waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
            rows $p $ROMEO $sid
        } -result {{declined out}}

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-an-old-missed-call \
        {the phone off the stream longer than a ring: Romeo calls and gives up, the PC never answers; the phone's next session logs the missed call from the archive, ringing nothing} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            set ring $::tacky_calls::RING_TIMEOUT_MS
            set ::tacky_calls::RING_TIMEOUT_MS 2000
            try {
                set sid [call]
                tacky calls hangup -acc $ROMEO -sid $sid
                settle 3500
                set p [phone]
                waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
                list [rows $p $ROMEO $sid] [holds $p $sid]
            } finally {
                set ::tacky_calls::RING_TIMEOUT_MS $ring
            }
        } -result {{{missed in}} 0}

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-a-phone-off-the-stream-reads-an-old-call-the-pc-declined \
        {the phone off the stream longer than a ring: the PC declined Romeo's call; the phone's next session logs it as declined on another device} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set ring $::tacky_calls::RING_TIMEOUT_MS
            set ::tacky_calls::RING_TIMEOUT_MS 2000
            try {
                set sid [call]
                tacky calls reject -acc $JULIET -sid $sid
                settle 3500
                set p [phone]
                waitUntil {[llength [rows $p $ROMEO $sid]]} 15000
                list [rows $p $ROMEO $sid] [holds $p $sid]
            } finally {
                set ::tacky_calls::RING_TIMEOUT_MS $ring
            }
        } -result {{{declined in other_device}} 0}

    # Juliet with no device on the stream at all (the anotherim-slint
    # Android lane, 2026-11-28: a propose sent while the callee was offline
    # never became <Incoming> after it came back): the propose went to her
    # bare JID with no resource to route it to, so the archive (and, where
    # the server keeps one, offline storage) is the only place it is. Her
    # next session either rings it, if the caller still rings, or logs it
    # missed with notify <MissedCall>, if the caller gave up.
    variable Missed {}
    proc onMissed {argsL} {
        variable Missed
        lappend Missed [list [dict get $argsL -sid] [dict get $argsL -reason]]
    }

    proc julietOff {} {
        variable JULIET
        variable ROMEO
        tacky account disable -acc $JULIET
        waitUntil {![[tacky client $ROMEO] presence is_online -jid $::test::calls_elsewhere_int::JULIET]} 10000
    }

    proc julietOn {} {
        variable JULIET
        variable Missed {}
        tacky listen -tag calls_offline notify <MissedCall> -acc $JULIET \
            ::test::calls_elsewhere_int::onMissed
        tacky account enable -acc $JULIET
    }

    set offline {
        -constraints withServer
        -setup { ::test::calls_elsewhere_int::setup }
        -cleanup {
            catch {tacky unlisten calls_offline}
            ::test::calls_elsewhere_int::cleanup
        }
    }

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-callee-offline-rings-when-it-comes-back \
        {Juliet offline on every device when Romeo calls; she connects while he still rings: her session rings the call (<Incoming>), and her decline reaches Romeo} \
        {*}$offline -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            julietOff
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            settle 1500
            julietOn
            waitUntil {$::test::calls_elsewhere_int::IncomingSid eq $sid} 20000
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {![holds [tacky client $ROMEO] $sid]} 10000
            list [holds [tacky client $JULIET] $sid] [rows [tacky client $JULIET] $ROMEO $sid]
        } -result {0 {{declined in}}}

    # notPlainOpenfire: as above.
    # An offline store hands over the propose and its retract live, one after
    # the other: the ring begins and ends in one go there (calls.tcl
    # HandleJmiPropose: better than a call missed for a clock set wrong).
    set flash [expr {[info exists ::env(XMPP_OPENFIRE_OURS)] ? 1 : 0}]
    test calls-elsewhere-int-callee-offline-caller-gave-up-is-missed \
        {Juliet offline on every device when Romeo calls and hangs up; her next session logs a missed call (row and notify <MissedCall> retracted), ringing nothing} \
        {*}$offline -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            julietOff
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            settle 1500
            tacky calls hangup -acc $ROMEO -sid $sid
            settle 1000
            julietOn
            set j [tacky client $JULIET]
            waitUntil {[llength [rows [tacky client $JULIET] $ROMEO $sid]]} 20000
            waitUntil {[llength $::test::calls_elsewhere_int::Missed]} 5000
            list [rows $j $ROMEO $sid] [holds $j $sid] \
                [expr {$::test::calls_elsewhere_int::IncomingSid eq $sid}] \
                $::test::calls_elsewhere_int::Missed
        } -match glob -result [list {{missed in}} 0 $flash "{* retracted}"]

    # notPlainOpenfire: as above.
    test calls-elsewhere-int-callee-offline-past-the-ring-is-missed \
        {Juliet offline longer than a ring; Romeo's call rang out unanswered: her next session logs it missed (the row; no notify <MissedCall> for history older than a ring), ringing nothing} \
        {*}$offline -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set ring $::tacky_calls::RING_TIMEOUT_MS
            set ::tacky_calls::RING_TIMEOUT_MS 2000
            try {
                julietOff
                set sid [tacky calls start -acc $ROMEO -to $JULIET]
                waitUntil {![holds [tacky client $ROMEO] $sid]} 10000
                settle 1500
                julietOn
                set j [tacky client $JULIET]
                waitUntil {[llength [rows [tacky client $JULIET] $ROMEO $sid]]} 20000
                # History, older than a ring: a row, no alert (ObserveArchive).
                settle 1000
                list [rows $j $ROMEO $sid] [holds $j $sid] \
                    [expr {$::test::calls_elsewhere_int::IncomingSid eq $sid}] \
                    [llength $::test::calls_elsewhere_int::Missed]
            } finally {
                set ::tacky_calls::RING_TIMEOUT_MS $ring
            }
        } -result {{{missed in}} 0 0 0}

    # As a host runs it: strangers are not let ring (messages_from_strangers
    # unset reads as 0, anotherim-js's default), so a propose read from the
    # archive must find its caller in the roster.
    proc api {cmd json} {
        package require http
        set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
            ? $::env(XMPP_HTTP_PORT) : 5280}]
        set tok [::http::geturl http://127.0.0.1:$port/api/$cmd \
            -type application/json -query $json -timeout 20000]
        try {
            set code [::http::ncode $tok]
            set body [::http::data $tok]
        } finally {
            ::http::cleanup $tok
        }
        if {$code != 200} { error "$cmd: HTTP $code: [string range $body 0 300]" }
        return $body
    }

    # notOpenfire: as above.
    test calls-elsewhere-int-callee-offline-a-contact-rings-with-strangers-off \
        {strangers off, Romeo and Juliet mutual contacts: Juliet offline when Romeo calls, she connects while he still rings: her session rings the call} \
        {*}$offline -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            server_befriend $ROMEO $JULIET
            tacky setting set -key messages_from_strangers -value 0
            julietOff
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            settle 1500
            julietOn
            waitUntil {$::test::calls_elsewhere_int::IncomingSid eq $sid} 20000
            tacky calls reject -acc $JULIET -sid $sid
            rows [tacky client $JULIET] $ROMEO $sid
        } -result {{declined in}}

    # A contact the server added while the callee was off the stream (the
    # Slint lane's rig_call: ejabberd's add_rosteritem both ways, then the
    # call): the roster the session fetches says so, and the archived
    # propose read beside it must not be judged on the roster as it was.
    test calls-elsewhere-int-callee-offline-a-contact-added-while-off-rings \
        {strangers off; while Juliet is offline the server makes her and Romeo mutual contacts and Romeo calls; she connects while he still rings: her session rings the call} \
        {*}$offline -constraints {withServer notProsody notOpenfire} -body {
            variable ROMEO
            variable JULIET
            server_unfriend $ROMEO $JULIET
            tacky setting set -key messages_from_strangers -value 0
            julietOff
            # ejabberd master's API (v4) names the contact contactuser and
            # contacthost; 26.09's names the owner localuser and localhost
            if {$::env(TACKY_SERVER) eq "mongoose"} {
                server_graphql {mutation { roster { setMutualSubscription(userA: "juliet@example.local", userB: "romeo@example.local", action: CONNECT) } }}
            } else {
                foreach {u p} {juliet romeo romeo juliet} {
                    if {[catch {api add_rosteritem [format {{"user":"%s","host":"example.local","contactuser":"%s","contacthost":"example.local","nick":"%s","groups":[],"subs":"both"}} $u $p $p]}]} {
                        api add_rosteritem [format {{"localuser":"%s","localhost":"example.local","user":"%s","host":"example.local","nick":"%s","groups":[],"subs":"both"}} $u $p $p]
                    }
                }
            }
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            settle 1500
            julietOn
            waitUntil {$::test::calls_elsewhere_int::IncomingSid eq $sid} 20000
            tacky calls reject -acc $JULIET -sid $sid
            rows [tacky client $JULIET] $ROMEO $sid
        } -result {{declined in}}
}
