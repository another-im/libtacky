# Backported from legacy-tacky/tests/tacky_integration/test_calls.tcl on
# 2026-09-18. Two changes: the file now `package require`s tcltest, the
# integration helpers, libtacky and backend itself (the legacy runner preloaded
# them into the suite's interpreter; tests/run.tcl -integration sources each
# suite into a bare one), and `tacky_init` became `server_tacky`, which makes
# the front end transient and hands it the test server's certificate
# (`-tls-ca $::env(SPOOF_SSL_CERT)`), without which no connection completes
# against the launcher's self-signed server. The calls run on the build's
# in-process backend (`realMedia`, helpers.tcl): webrtc on its fake camera
# and dummy audio device on a default build, datachannel with its audio devices
# stubbed out below on a MEDIA_BACKEND=datachannel one; nothing here depends on
# which.
# The webrtc backend's synthetic screen, for the screen case below: said
# before the media backend opens, which is when it declares what it captures.
set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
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

    variable _audioMuted 0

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

    # datachannel: the binding's audio calls become no-ops, so libtackymedia
    # opens no device; the pc, DTLS and ICE stay real. Not on webrtc, which
    # runs on its dummy audio device instead (server_tacky).
    proc muteAudio {} {
        variable _audioMuted
        if {$_audioMuted || [server_media_backend] ne "datachannel"} return
        foreach cmd {attach-audio set-audio-device set-audio-volume} {
            set cmd ::tacky::media::rtc::$cmd
            if {[info commands $cmd] eq ""} continue
            rename $cmd ${cmd}__real
            proc $cmd args { return }
        }
        set _audioMuted 1
    }

    proc unmuteAudio {} {
        variable _audioMuted
        if {!$_audioMuted} return
        foreach cmd {attach-audio set-audio-device set-audio-volume} {
            set cmd ::tacky::media::rtc::$cmd
            if {[info commands ${cmd}__real] eq ""} continue
            rename $cmd ""
            rename ${cmd}__real $cmd
        }
        set _audioMuted 0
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
    # Funnel the per-event listeners into one list per side of {sid
    # state}. Not every event is the case's call: each case's fresh store
    # reads the earlier cases' calls from the archive (calls ObserveArchive,
    # since 1.2.21) and ends each there as other_device or missed, an
    # <Ended> for its sid, at whatever moment the catch-up reaches it --
    # often after setup has listened, under load in the middle of the
    # case. Until 2026-11-18 the lists held the bare states, and such an
    # <Ended> passed for the case's call ending, so the case read Juliet's
    # side before her call was over (a {missed in 0} or {ended in 1} row
    # not yet logged, the call still proceeded, new or active).
    proc appendRomeo  {state ev} { variable RomeoStates;  lappend RomeoStates  [list [dict getdef $ev -sid ""] $state] }
    proc appendJuliet {state ev} { variable JulietStates; lappend JulietStates [list [dict getdef $ev -sid ""] $state] }
    # The states $who (Romeo or Juliet) went through in the call $sid.
    proc states {who sid} {
        set out {}
        foreach e [set [namespace current]::${who}States] {
            lassign $e s state
            if {$s eq $sid} { lappend out $state }
        }
        return $out
    }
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
            # A tick of at most 50 ms, as test_groupcall.tcl's: until
            # 2026-10-26 the one timer was the whole remaining time, so
            # every wait whose condition was not already true slept out
            # its full timeout (15 or 30 s) before looking again, and
            # three of these tests took 30, 30 and 60 s of fixed sleep.
            set afterId [after [expr {min($remaining, 50)}] \
                [list set [namespace current]::_wakeup 1]]
            vwait [namespace current]::_wakeup
            after cancel $afterId
            set [namespace current]::_wakeup 0
        }
    }

    proc setup {args} {
        variable HOST
        variable ROMEO
        variable JULIET

        reset
        muteAudio

        server_tacky {*}$args

        # Prosody's rig has no mod_external_services, so the extdisco
        # fetch comes back empty and ICE converges off host candidates
        # alone; ejabberd's lists its STUN/TURN (mod_stun_disco, since
        # 1.2.13), which a call uses beside them unless ice_relay_only.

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
        # Connected is written, not yet taken: the session writes its
        # archive query and then its initial presence in one turn
        # (client.tcl InitialPresence), and a server that serves the query
        # before it reads the presence -- Prosody, single-threaded, with
        # an earlier suite's rows to page through -- has no available
        # resource for the callee for those milliseconds; a propose to
        # the bare JID that lands then is archived, and Prosody never
        # broadcasts an offline store to a session that has queried the
        # archive (mod_mam mam_requested), so it never rings (seen on the
        # wire 2026-10-27: query out at +0, presence at +4 ms, the propose
        # at +5 ms, the query's nine results back at +7 ms, no propose in).
        # The server's echo of each account's own presence says the
        # session is available; that it comes at once is
        # test_catchup.tcl's catchup-int-fresh-account-is-available-at-
        # connected to check.
        foreach acc [list $ROMEO $JULIET] {
            set c [tacky client $acc]
            waitUntil {[$c presence is_online -jid $acc]} 5000
        }

        tacky listen -tag calls_int calls <Outgoing> -acc $ROMEO \
            ::test::calls_int::onOutgoing
        tacky listen -tag calls_int calls <Incoming> -acc $JULIET \
            ::test::calls_int::onIncoming
        foreach {event tag} {<Ringing> ringing <Active> active <Ended> ended <Failed> failed} {
            tacky listen -tag calls_int calls $event -acc $ROMEO \
                [list apply {{t ev} {::test::calls_int::appendRomeo $t $ev}} $tag]
            tacky listen -tag calls_int calls $event -acc $JULIET \
                [list apply {{t ev} {::test::calls_int::appendJuliet $t $ev}} $tag]
        }
        tacky listen -tag calls_int calls <Warning> -acc $ROMEO \
            ::test::calls_int::onRomeoWarning
        tacky listen -tag calls_int calls <Warning> -acc $JULIET \
            ::test::calls_int::onJulietWarning
    }

    proc cleanup {} {
        catch {tacky unlisten calls_int}
        catch {tacky destroy}
        unmuteAudio
    }

    set common {
        -constraints {withServer realMedia}
        -setup    { ::test::calls_int::setup }
        -cleanup  { ::test::calls_int::cleanup }
    }

    # What the call $sid left in $acc's chat with $peer: {state direction
    # duration_ms} per call row, newest first. The front end is transient,
    # but each case's fresh store still logs the earlier cases' calls it
    # reads from the archive (since 1.2.21: a call ended by another device
    # of ours, the earlier case's session, within a ring is logged
    # other_device, one retracted missed), so only this case's sid counts.
    proc loggedCalls {acc peer sid} {
        set out {}
        foreach m [dict get [[tacky client $acc] message messagestore get latest $peer] messages] {
            # A retracted row (an earlier suite's, on a rig they share) has
            # no content.
            set c [dict getdef $m content {}]
            if {[dict getdef $c type ""] ne "call"} continue
            if {[dict getdef $c sid ""] ne $sid} continue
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

            waitUntil {"ended" in [::test::calls_int::states Romeo $sid]}

            list \
                [expr {[set ::test::calls_int::OutgoingSid]  eq $sid}] \
                [expr {[set ::test::calls_int::IncomingFrom] eq $::test::calls_int::ROMEO}] \
                [expr {"ended" in [::test::calls_int::states Romeo $sid]}] \
                [llength [set ::test::calls_int::JulietWarnings]] \
                [loggedCalls $ROMEO $JULIET $sid] [loggedCalls $JULIET $ROMEO $sid]
        } -result {1 1 1 0 {{declined out 0}} {{declined in 0}}}

    # --- Caller retracts the propose before callee answers ---

    test calls-int-retract \
        {Romeo cancels a ringing call; Juliet sees ended via retract} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]

            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}

            tacky calls hangup -acc $ROMEO -sid $sid

            waitUntil {"ended" in [::test::calls_int::states Juliet $sid]}

            list \
                [expr {[set ::test::calls_int::OutgoingSid] eq $sid}] \
                [expr {"ended" in [::test::calls_int::states Juliet $sid]}] \
                [loggedCalls $ROMEO $JULIET $sid] [loggedCalls $JULIET $ROMEO $sid]
        } -result {1 1 {{unanswered out 0}} {{missed in 0}}}

    # --- Full call: accept, both sides reach active, caller hangs up ---

    test calls-int-accept-active-hangup \
        {Romeo calls Juliet, Juliet accepts, both reach active, Romeo hangs up} \
        {*}$common -constraints {withServer realMedia} -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]

            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}

            tacky calls accept -acc $JULIET -sid $sid

            # Loopback DTLS lands well under 10s; the rest is slack for
            # a cold backend's init. A timeout names the states each side
            # went through (the flake beside a second rig, audit
            # 2026-11-02: which side stopped where).
            if {[catch {waitUntil {
                "active" in [::test::calls_int::states Romeo $sid] &&
                "active" in [::test::calls_int::states Juliet $sid]
            } 30000} err]} {
                error "$err; Romeo [::test::calls_int::states Romeo $sid],\
                    Juliet [::test::calls_int::states Juliet $sid],\
                    warnings [set ::test::calls_int::RomeoWarnings]\
                    [set ::test::calls_int::JulietWarnings]"
            }

            # The SAS both see: the committed one (the native backends make
            # their certificates ahead, docs/protocol/jingle-sas-commit-0.md),
            # eight emoji, the same on both sides.
            set rows {}
            foreach acc [list $ROMEO $JULIET] {
                foreach c [tacky calls list -acc $acc] {
                    if {[dict get $c sid] eq $sid} { lappend rows $c }
                }
            }
            lassign $rows rr jr
            set sas [list [dict get $rr sas_committed] [dict get $jr sas_committed] \
                [llength [dict get $rr sas]] [expr {[dict get $rr sas] eq [dict get $jr sas]}]]

            tacky calls hangup -acc $ROMEO -sid $sid

            waitUntil {
                "ended" in [::test::calls_int::states Romeo $sid] &&
                "ended" in [::test::calls_int::states Juliet $sid]
            }

            list $sas \
                [expr {"active" in [::test::calls_int::states Romeo $sid]}] \
                [expr {"active" in [::test::calls_int::states Juliet $sid]}] \
                [expr {"ended"  in [::test::calls_int::states Romeo $sid]}] \
                [expr {"ended"  in [::test::calls_int::states Juliet $sid]}] \
                [llength [set ::test::calls_int::RomeoWarnings]] \
                [llength [set ::test::calls_int::JulietWarnings]] \
                [loggedCalls $ROMEO $JULIET $sid] [loggedCalls $JULIET $ROMEO $sid]
        } -result {{1 1 8 1} 1 1 1 1 0 0 {{ended out 1}} {{ended in 1}}}

    # --- The screen in a one-to-one call (issue #101) ---
    #
    # On the call's one video the screen goes in place of the camera
    # (set_video -source screen), the peer told by the content's category,
    # nothing renegotiated and nothing dropped: what a peer that takes one
    # video gets. Between two that take two it goes beside the camera
    # (set_screen_share alone, calls.tcl "Two videos").
    ::tcltest::testConstraint screenMedia [expr {[server_media_backend] eq "webrtc"}]

    proc rowOf {acc sid} {
        foreach c [tacky calls list -acc $acc] {
            if {[dict get $c sid] eq $sid} { return $c }
        }
        return {}
    }

    test calls-int-video-call-shares-the-screen-in-place-of-the-camera \
        {Romeo's video call to Juliet on the webrtc backend's synthetic screen: set_video -source screen with set_screen_share puts the screen on the call's one video, Juliet's row says category screen; back to the camera it says camera; no content is added or removed (no <Renegotiated> on either side), both stay active with video both ways, nobody is warned, and the call ends by the hang-up alone} \
        {*}$common -constraints {withServer realMedia screenMedia} -body {
            variable Reneg {}
            foreach acc [list $ROMEO $JULIET] {
                tacky listen -tag calls_int calls <Renegotiated> -acc $acc \
                    [list apply {{acc ev} { lappend ::test::calls_int::Reneg [list $acc $ev] }} $acc]
            }
            set sid [tacky calls start -acc $ROMEO -to $JULIET -video 1]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {
                "active" in [::test::calls_int::states Romeo $sid] &&
                "active" in [::test::calls_int::states Juliet $sid]
            } 30000
            set out [list [dict get [tacky calls status -acc $ROMEO] screen]]
            tacky calls set_video -acc $ROMEO -sid $sid -on 1 -source screen
            tacky calls set_screen_share -acc $ROMEO -sid $sid -enabled 1
            waitUntil {[dict getdef [::test::calls_int::rowOf $::test::calls_int::JULIET $sid] category ""] eq "screen"} 15000
            lappend out [dict getdef [rowOf $JULIET $sid] category ""]
            tacky calls set_video -acc $ROMEO -sid $sid -on 1 -source camera
            tacky calls set_screen_share -acc $ROMEO -sid $sid -enabled 0
            waitUntil {[dict getdef [::test::calls_int::rowOf $::test::calls_int::JULIET $sid] category ""] eq "camera"} 15000
            set rr [rowOf $ROMEO $sid]
            set jr [rowOf $JULIET $sid]
            lappend out [dict getdef $jr category ""] [dict get $rr state] [dict get $jr state] \
                [dict getdef $rr video_local 0] [dict getdef $jr video_remote 0] [llength $Reneg] \
                [llength [set ::test::calls_int::RomeoWarnings]] [llength [set ::test::calls_int::JulietWarnings]]
            tacky calls hangup -acc $ROMEO -sid $sid
            waitUntil {
                "ended" in [::test::calls_int::states Romeo $sid] &&
                "ended" in [::test::calls_int::states Juliet $sid]
            }
            lappend out [expr {"failed" in [::test::calls_int::states Romeo $sid]}] \
                [expr {"failed" in [::test::calls_int::states Juliet $sid]}]
        } -result {1 screen camera active active 1 1 0 0 0 0 0}

    test calls-int-video-call-camera-and-screen-at-once \
        {Romeo's video call to Juliet, both libtacky's on the webrtc backend under a host that said twoVideos: each learns by disco#info that the other takes two videos; Romeo's set_screen_share adds the screen beside his camera, a stream of its own in Juliet's row while her view of his camera stays; Juliet shares too; Romeo's ends and hers goes on; nobody is warned (issue #101)} \
        {*}[dict replace $common -setup { ::test::calls_int::setup -media-sfu-caps twoVideos }] -constraints {withServer realMedia screenMedia} -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET -video 1]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {
                "active" in [::test::calls_int::states Romeo $sid] &&
                "active" in [::test::calls_int::states Juliet $sid]
            } 30000
            waitUntil {[dict get [tacky calls status -acc $::test::calls_int::ROMEO -sid $sid] screen_with_camera]
                && [dict get [tacky calls status -acc $::test::calls_int::JULIET -sid $sid] screen_with_camera]} 15000
            tacky calls set_screen_share -acc $ROMEO -sid $sid -enabled 1
            waitUntil {[dict exists [::test::calls_int::rowOf $::test::calls_int::JULIET $sid] peer_screen_track]} 15000
            set jr [rowOf $JULIET $sid]
            set out [list [expr {[dict get $jr peer_screen_track] ne [dict get $jr video_track]}] [dict get $jr category]]
            tacky calls set_screen_share -acc $JULIET -sid $sid -enabled 1
            waitUntil {[dict exists [::test::calls_int::rowOf $::test::calls_int::ROMEO $sid] peer_screen_track]} 15000
            tacky calls set_screen_share -acc $ROMEO -sid $sid -enabled 0
            waitUntil {![dict exists [::test::calls_int::rowOf $::test::calls_int::JULIET $sid] peer_screen]} 15000
            set rr [rowOf $ROMEO $sid]
            set jr [rowOf $JULIET $sid]
            lappend out [dict get $rr screen] [dict get $jr screen] [dict exists $rr peer_screen_track] \
                [dict get $rr video_remote] [dict get $jr video_remote] [dict get $rr state] [dict get $jr state] \
                [llength [set ::test::calls_int::RomeoWarnings]] [llength [set ::test::calls_int::JulietWarnings]]
            tacky calls hangup -acc $ROMEO -sid $sid
            waitUntil {
                "ended" in [::test::calls_int::states Romeo $sid] &&
                "ended" in [::test::calls_int::states Juliet $sid]
            }
            set out
        } -result {1 camera 0 1 1 1 1 active active 0 0}

    # The caller's offer with its video as Firefox writes it under max-bundle
    # (RFC 8843): port 0, a=bundle-only. The engine's own is port 9.
    proc bundleOnly {} {
        rename ::jinglesdp::from_sdp ::jinglesdp::from_sdp__real
        proc ::jinglesdp::from_sdp {sdp args} {
            if {[string match *a=setup:actpass* $sdp] && [regexp {m=video 9} $sdp]} {
                regsub {(m=video) 9( [^\r\n]*\r?\n)} $sdp "\\1 0\\2a=bundle-only\r\n" sdp
                incr ::test::calls_int::BundleOnly
            }
            tailcall ::jinglesdp::from_sdp__real $sdp {*}$args
        }
    }
    proc unbundleOnly {} {
        rename ::jinglesdp::from_sdp ""
        rename ::jinglesdp::from_sdp__real ::jinglesdp::from_sdp
    }

    test calls-int-video-offered-bundle-only \
        {Romeo's video call whose offer has the video at port 0 with a=bundle-only, as Firefox's: Juliet gets both contents, the call is active with video both ways, and nobody is warned} \
        {*}$common -constraints {withServer realMedia screenMedia} -body {
            variable BundleOnly 0
            bundleOnly
            try {
                set sid [tacky calls start -acc $ROMEO -to $JULIET -video 1]
                waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
                tacky calls accept -acc $JULIET -sid $sid
                waitUntil {
                    "active" in [::test::calls_int::states Romeo $sid] &&
                    "active" in [::test::calls_int::states Juliet $sid]
                } 30000
                set rr [rowOf $ROMEO $sid]
                set jr [rowOf $JULIET $sid]
                set out [list [expr {$BundleOnly > 0}] \
                    [dict getdef $rr video_local 0] [dict getdef $rr video_remote 0] \
                    [dict getdef $jr video_local 0] [dict getdef $jr video_remote 0] \
                    [llength [set ::test::calls_int::RomeoWarnings]] [llength [set ::test::calls_int::JulietWarnings]]]
                tacky calls hangup -acc $ROMEO -sid $sid
                waitUntil {"ended" in [::test::calls_int::states Juliet $sid]}
            } finally {
                unbundleOnly
            }
            set out
        } -result {1 1 1 1 1 0 0}

    # --- Hang-up after an answered XEP-0353 call, at each point ---
    #
    # Interop batch 2 (2026-11-10): after a call answered with <proceed/>
    # the callee's hang-up reached the caller as no session-terminate in
    # 60 s. Each case hangs up at one point of the setup -- the callee
    # once active, the callee before ICE connects (the initiate taken),
    # the caller right after the proceed, the caller once the initiate is
    # out -- and asserts that `hangup` returns at once (a stalled media
    # teardown would hold it) and that the other side hears of it well
    # inside the setup timer, as ended and not failed.

    # Where $acc's call $sid stands, "" once it is gone.
    proc callState {acc sid} {
        foreach c [tacky calls list -acc $acc] {
            if {[dict get $c sid] eq $sid} { return [dict get $c state] }
        }
        return ""
    }

    # Hang $sid up on $acc; how long the call took, in ms.
    proc timedHangup {acc sid} {
        set t0 [clock milliseconds]
        tacky calls hangup -acc $acc -sid $sid
        return [expr {[clock milliseconds] - $t0}]
    }

    # Both sides ended the call $sid within 10 s of the hang-up, neither
    # failed: the peer was told (a terminate, or the retract) rather than
    # left to time out.
    proc bothEnded {sid} {
        waitUntil {
            "ended" in [::test::calls_int::states Romeo $sid] &&
            "ended" in [::test::calls_int::states Juliet $sid]
        } 10000
        list \
            [expr {"failed" in [::test::calls_int::states Romeo $sid]}] \
            [expr {"failed" in [::test::calls_int::states Juliet $sid]}]
    }

    test calls-int-callee-hangup-active \
        {Juliet answers, both reach active, Juliet hangs up: Romeo is told at once} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {
                "active" in [::test::calls_int::states Romeo $sid] &&
                "active" in [::test::calls_int::states Juliet $sid]
            } 30000
            set ms [timedHangup $JULIET $sid]
            list [expr {$ms < 2000 ? "quick" : "hangup took $ms ms"}] {*}[bothEnded $sid] \
                [callState $ROMEO $sid] [callState $JULIET $sid] \
                [loggedCalls $ROMEO $JULIET $sid] [loggedCalls $JULIET $ROMEO $sid]
        } -result {quick 0 0 {} {} {{ended out 1}} {{ended in 1}}}

    test calls-int-callee-hangup-before-ice \
        {Juliet answers and hangs up once the initiate is in, before ICE connects} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            # The initiate taken (state new, then connecting): the 50 ms
            # tick of waitUntil sees it mostly before ICE connects on the
            # loopback; when it does not, this is the active case again.
            waitUntil {[::test::calls_int::callState $JULIET $sid] ni {"" ringing proceeded}} 10000
            set ms [timedHangup $JULIET $sid]
            list [expr {$ms < 2000 ? "quick" : "hangup took $ms ms"}] {*}[bothEnded $sid] \
                [callState $ROMEO $sid] [callState $JULIET $sid]
        } -result {quick 0 0 {} {}}

    test calls-int-callee-hangup-after-proceed \
        {Juliet answers and hangs up in the same turn, before the initiate comes} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            set ms [timedHangup $JULIET $sid]
            list [expr {$ms < 2000 ? "quick" : "hangup took $ms ms"}] {*}[bothEnded $sid] \
                [callState $ROMEO $sid] [callState $JULIET $sid]
        } -result {quick 0 0 {} {}}

    test calls-int-caller-hangup-after-proceed \
        {Romeo hangs up as soon as Juliet's proceed is in} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {[::test::calls_int::callState $ROMEO $sid] ne "proposed"} 10000
            set ms [timedHangup $ROMEO $sid]
            list [expr {$ms < 2000 ? "quick" : "hangup took $ms ms"}] {*}[bothEnded $sid] \
                [callState $ROMEO $sid] [callState $JULIET $sid]
        } -result {quick 0 0 {} {}}

    test calls-int-caller-hangup-before-ice \
        {Romeo hangs up once his initiate is out, before ICE connects} \
        {*}$common -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            # Juliet has the initiate: Romeo's went out.
            waitUntil {[::test::calls_int::callState $JULIET $sid] ni {"" ringing proceeded}} 10000
            set ms [timedHangup $ROMEO $sid]
            list [expr {$ms < 2000 ? "quick" : "hangup took $ms ms"}] {*}[bothEnded $sid] \
                [callState $ROMEO $sid] [callState $JULIET $sid]
        } -result {quick 0 0 {} {}}

    # --- ice_relay_only: the call connects through the server's TURN ---
    #
    # Since 1.2.13. With the setting on, both pcs are relay-only over the
    # rig's TURN service (ejabberd_stun, mod_stun_disco): only relay
    # candidates are written by either side, and the call still reaches
    # active, its media through the relay, both ways.
    test calls-int-relay-only-connects-through-turn \
        {under ice_relay_only Romeo calls Juliet and both reach active over the rig's TURN relay, neither writing any candidate but relay ones} \
        -constraints {withServer realMedia turnRig} \
        -setup {
            ::test::calls_int::setup
            tacky setting set -key ice_relay_only -value 1
            foreach a [list $::test::calls_int::ROMEO $::test::calls_int::JULIET] {
                server_watch_candidates $a
            }
        } -cleanup {
            catch {tacky setting set -key ice_relay_only -value ""}
            ::test::calls_int::cleanup
        } -body {
            set sid [tacky calls start -acc $ROMEO -to $JULIET]
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls accept -acc $JULIET -sid $sid
            if {[catch {waitUntil {
                "active" in [::test::calls_int::states Romeo $sid] &&
                "active" in [::test::calls_int::states Juliet $sid]
            } 40000} err]} {
                error "$err; Romeo [::test::calls_int::states Romeo $sid],\
                    Juliet [::test::calls_int::states Juliet $sid]"
            }
            # The media runs a moment through the relay before the hang-up.
            set ::test::calls_int::_hold 0
            after 2000 {set ::test::calls_int::_hold 1}
            vwait ::test::calls_int::_hold
            set still [list [callState $ROMEO $sid] [callState $JULIET $sid]]
            set r [server_written_candidates $ROMEO]
            set j [server_written_candidates $JULIET]
            tacky calls hangup -acc $ROMEO -sid $sid
            waitUntil {"ended" in [::test::calls_int::states Juliet $sid]}
            list $still [lsort -unique [dict keys $r]] [lsort -unique [dict keys $j]] \
                [expr {"failed" in [::test::calls_int::states Romeo $sid]}] \
                [loggedCalls $ROMEO $JULIET $sid]
        } -result {{active active} relay relay 0 {{ended out 1}}}

    # --- XEP-0482 invites to a direct Jingle session (since 1.3.0) ---

    # Romeo's invite $id to the Jingle session $sid, written as Dino's
    # commented-out code would, to Juliet's bare JID.
    proc jingleInvite {id sid} {
        variable ROMEO; variable JULIET
        [tacky client $ROMEO] write [j message -to $JULIET -type chat -id m-$id {
            j invite -ns urn:xmpp:call-invites:0 -id $id -video false {
                j jingle -ns urn:xmpp:call-invites:0 -sid $sid
            }
            j store -ns urn:xmpp:hints
        }]
    }
    proc inviteState {acc peer id} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $peer] messages] {
            set c [dict getdef $m content {}]
            if {[dict getdef $c type ""] eq "call_invite" && [dict getdef $c id ""] eq $id} {
                return [list [dict get $c state] [dict getdef $c sid ""]]
            }
        }
        return ""
    }

    test calls-int-jingle-invite-rings-and-is-declined \
        {Romeo's XEP-0482 <invite><jingle sid/></invite> rings Juliet as calls <Incoming> with that sid; her reject declines the row and ends the call} \
        {*}$common -body {
            set sid tk-inv-[clock clicks]
            jingleInvite ji1-$sid $sid
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            tacky calls reject -acc $JULIET -sid $sid
            waitUntil {"ended" in [::test::calls_int::states Juliet $sid]}
            lassign [inviteState $JULIET $ROMEO ji1-$sid] state rowSid
            list [expr {[set ::test::calls_int::IncomingFrom] eq $ROMEO}] $state [expr {$rowSid eq $sid}]
        } -result {1 declined 1}

    test calls-int-jingle-invite-retracted \
        {Romeo's <retract/> of his Jingle invite ends Juliet's ring as missed and marks the row missed} \
        {*}$common -body {
            set sid tk-inv-[clock clicks]
            jingleInvite ji2-$sid $sid
            waitUntil {[set ::test::calls_int::IncomingSid] eq $sid}
            [tacky client $ROMEO] write [j message -to $JULIET -type chat {
                j retract -ns urn:xmpp:call-invites:0 -id ji2-$sid
                j store -ns urn:xmpp:hints
            }]
            waitUntil {"ended" in [::test::calls_int::states Juliet $sid]}
            lindex [inviteState $JULIET $ROMEO ji2-$sid] 0
        } -result missed
}
