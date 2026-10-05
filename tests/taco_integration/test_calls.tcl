# Backported from legacy-tacky/tests/taco_integration/test_calls.tcl on
# 2026-09-18. Two changes: the file now `package require`s tcltest, the
# integration helpers, libtacky and taco itself (the legacy runner preloaded
# them into the suite's interpreter; tests/run.tcl -integration sources each
# suite into a bare one), and `tacky_init` became `server_tacky`, which makes
# the front end transient and hands it the test server's certificate
# (`-tls-ca $::env(SPOOF_SSL_CERT)`), without which no connection completes
# against the launcher's self-signed server. The calls run on the build's
# in-process backend (`realMedia`, helpers.tcl): webrtc on its fake camera
# and dummy audio device on a default build, another-rtc with its audio devices
# stubbed out below on a MEDIA_BACKEND=another-rtc one; nothing here depends on
# which.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require libtacky
package require taco
package require tacky::testwait

namespace eval ::test::calls_int {

    variable HOST "example.local"
    variable TIMEOUT 15000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # Per-test event captures (cleared by reset).
    variable IncomingSid    ""
    variable IncomingFrom   ""
    variable OutgoingSid    ""
    variable OutgoingTo     ""
    variable RomeoStates    {}
    variable JulietStates   {}
    variable RomeoWarnings    {}
    variable JulietWarnings   {}

    variable _rtcmaHandleSeq 0
    variable _rtcmaMuted     0

    proc reset {} {
        variable IncomingSid    ""
        variable IncomingFrom   ""
        variable OutgoingSid    ""
        variable OutgoingTo     ""
        variable RomeoStates    {}
        variable JulietStates   {}
        variable RomeoWarnings    {}
        variable JulietWarnings   {}
    }

    # another-rtc: stub the audio-device commands out with unique integer handles
    # so no real device is opened. tacky::media::datachannel::rtc::* stays
    # real: DTLS/ICE must run. A no-op on webrtc, which has no such commands
    # and runs on its dummy audio device instead (server_tacky).
    proc muteRtcma {} {
        variable _rtcmaMuted
        if {$_rtcmaMuted} return
        foreach cmd {::tacky::media::datachannel::audio::player::new ::tacky::media::datachannel::audio::capturer::new} {
            if {[info commands $cmd] ne ""} {
                rename $cmd ${cmd}__real
            }
            proc $cmd args {
                return [incr ::test::calls_int::_rtcmaHandleSeq]
            }
        }
        foreach cmd {
            ::tacky::media::datachannel::audio::player::start    ::tacky::media::datachannel::audio::player::attach
            ::tacky::media::datachannel::audio::player::detach   ::tacky::media::datachannel::audio::player::destroy
            ::tacky::media::datachannel::audio::capturer::start  ::tacky::media::datachannel::audio::capturer::attach
            ::tacky::media::datachannel::audio::capturer::detach ::tacky::media::datachannel::audio::capturer::destroy
        } {
            if {[info commands $cmd] ne ""} {
                rename $cmd ${cmd}__real
            }
            proc $cmd args { return 0 }
        }
        set _rtcmaMuted 1
    }

    proc unmuteRtcma {} {
        variable _rtcmaMuted
        if {!$_rtcmaMuted} return
        foreach cmd {
            ::tacky::media::datachannel::audio::player::new      ::tacky::media::datachannel::audio::player::start
            ::tacky::media::datachannel::audio::player::attach   ::tacky::media::datachannel::audio::player::detach
            ::tacky::media::datachannel::audio::player::destroy
            ::tacky::media::datachannel::audio::capturer::new    ::tacky::media::datachannel::audio::capturer::start
            ::tacky::media::datachannel::audio::capturer::attach ::tacky::media::datachannel::audio::capturer::detach
            ::tacky::media::datachannel::audio::capturer::destroy
        } {
            catch {rename $cmd ""}
            catch {rename ${cmd}__real $cmd}
        }
        set _rtcmaMuted 0
    }

    proc onIncoming {argsL} {
        variable IncomingSid
        variable IncomingFrom
        set IncomingSid  [dict get $argsL -sid]
        set IncomingFrom [dict get $argsL -from]
    }
    proc onOutgoing {argsL} {
        variable OutgoingSid
        variable OutgoingTo
        set OutgoingSid [dict get $argsL -sid]
        set OutgoingTo  [dict get $argsL -to]
    }
    # Funnel the per-event listeners into one States list per side.
    proc appendRomeo  state { variable RomeoStates;  lappend RomeoStates  $state }
    proc appendJuliet state { variable JulietStates; lappend JulietStates $state }
    proc onRomeoWarning {argsL} {
        variable RomeoWarnings
        lappend RomeoWarnings [dict get $argsL -reason]
    }
    proc onJulietWarning {argsL} {
        variable JulietWarnings
        lappend JulietWarnings [dict get $argsL -reason]
    }

    # Spin the event loop until $body (evaluated at uplevel 1) is true.
    # It re-runs after every event, so it must test accumulated state.
    proc waitUntil {body {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            set remaining [expr {$deadline - [clock milliseconds]}]
            if {$remaining <= 0} {
                error "waitUntil timeout: $body"
            }
            set done 0
            set afterId [after $remaining [list set [namespace current]::_wakeup 1]]
            vwait [namespace current]::_wakeup
            after cancel $afterId
            set [namespace current]::_wakeup 0
        }
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET

        reset
        muteRtcma

        server_tacky

        # The rig has no mod_external_services, so the extdisco fetch
        # comes back empty; ICE converges off host candidates alone.

        tacky account add -acc $ROMEO  -password romeopass \
            -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass \
            -domain $HOST -username juliet

        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET

        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
        }

        tacky listen -tag calls_int calls <Outgoing> -acc $ROMEO \
            ::test::calls_int::onOutgoing
        tacky listen -tag calls_int calls <Incoming> -acc $JULIET \
            ::test::calls_int::onIncoming
        foreach {event tag} {<Ringing> ringing <Active> active <Ended> ended <Failed> failed} {
            tacky listen -tag calls_int calls $event -acc $ROMEO \
                [list apply {{t ev} {::test::calls_int::appendRomeo $t}} $tag]
            tacky listen -tag calls_int calls $event -acc $JULIET \
                [list apply {{t ev} {::test::calls_int::appendJuliet $t}} $tag]
        }
        tacky listen -tag calls_int calls <Warning> -acc $ROMEO \
            ::test::calls_int::onRomeoWarning
        tacky listen -tag calls_int calls <Warning> -acc $JULIET \
            ::test::calls_int::onJulietWarning
    }

    proc cleanup {} {
        catch {tacky unlisten calls_int}
        catch {tacky destroy}
        unmuteRtcma
    }

    set common {
        -constraints {withServer realMedia}
        -setup    { ::test::calls_int::setup }
        -cleanup  { ::test::calls_int::cleanup }
    }

    # What the call left in $acc's chat with $peer: {state direction
    # duration_ms} per call row, newest first. The front end is transient,
    # so a chat holds only this test's calls.
    proc loggedCalls {acc peer} {
        set out {}
        foreach m [dict get [[tacky client $acc] message messagestore get latest $peer] messages] {
            set c [dict get $m content]
            if {[dict get $c type] ne "call"} continue
            lappend out [list [dict get $c state] [dict get $c direction] \
                [expr {[dict get $c duration_ms] > 0}]]
        }
        return $out
    }

    # --- The backend the calls run on ---

    test calls-int-backend \
        {the calls run on this build's in-process media backend, picked by auto} \
        {*}$common -body {
            list [tacky media backend] [dict get [tacky media status] requested]
        } -result [list [server_media_backend] auto]

    # --- Callee rejects an incoming JMI propose ---

    test calls-int-jmi-reject \
        {Juliet rejects Romeo's JMI propose before any Jingle IQ flows} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]

            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}

            tacky calls reject -acc $JULIET -sid $sid

            waitUntil {"ended" in [set ::test::calls_int::RomeoStates]}

            list \
                [expr {[set ::test::calls_int::OutgoingSid]  eq $sid}] \
                [expr {[set ::test::calls_int::IncomingFrom] eq $::test::calls_int::ROMEO}] \
                [expr {"ended" in [set ::test::calls_int::RomeoStates]}] \
                [llength [set ::test::calls_int::JulietWarnings]] \
                [loggedCalls $ROMEO $JULIET] [loggedCalls $JULIET $ROMEO]
        } -result {1 1 1 0 {{declined out 0}} {{declined in 0}}}

    # --- Caller retracts the propose before callee answers ---

    test calls-int-retract \
        {Romeo cancels a ringing call; Juliet sees ended via retract} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]

            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}

            tacky calls hangup -acc $ROMEO -sid $sid

            waitUntil {"ended" in [set ::test::calls_int::JulietStates]}

            list \
                [expr {[set ::test::calls_int::OutgoingSid] eq $sid}] \
                [expr {"ended" in [set ::test::calls_int::JulietStates]}] \
                [loggedCalls $ROMEO $JULIET] [loggedCalls $JULIET $ROMEO]
        } -result {1 1 {{unanswered out 0}} {{missed in 0}}}

    # --- Full call: accept, both sides reach active, caller hangs up ---

    test calls-int-accept-active-hangup \
        {Romeo calls Juliet, Juliet accepts, both reach active, Romeo hangs up} \
        {*}$common -constraints {withServer notMongoose realMedia} -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]

            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}

            tacky calls accept -acc $JULIET -sid $sid

            # Loopback DTLS lands well under 10s; the rest is slack for
            # a cold backend's init.
            waitUntil {
                "active" in [set ::test::calls_int::RomeoStates] &&
                "active" in [set ::test::calls_int::JulietStates]
            } 30000

            tacky calls hangup -acc $ROMEO -sid $sid

            waitUntil {
                "ended" in [set ::test::calls_int::RomeoStates] &&
                "ended" in [set ::test::calls_int::JulietStates]
            }

            list \
                [expr {"active" in [set ::test::calls_int::RomeoStates]}] \
                [expr {"active" in [set ::test::calls_int::JulietStates]}] \
                [expr {"ended"  in [set ::test::calls_int::RomeoStates]}] \
                [expr {"ended"  in [set ::test::calls_int::JulietStates]}] \
                [llength [set ::test::calls_int::RomeoWarnings]] \
                [llength [set ::test::calls_int::JulietWarnings]] \
                [loggedCalls $ROMEO $JULIET] [loggedCalls $JULIET $ROMEO]
        } -result {1 1 1 1 0 0 {{ended out 1}} {{ended in 1}}}
}
