# Ported from upstream tacky's tests/tacky_integration/test_groupcall_video.tcl (e7b5109) on
# 2026-10-02: libtacky's snake_case verbs (muc is_joined, get_config,
# set_config, groupcall set_video/in_call), its audio stand-ins (now over
# the binding's audio calls, tacky::media::rtc), server_tacky for tacky_init, the
# hidden room read with IsHidden, a call invite's content type call_invite,
# and a hosted call's members admitted as members, not owners. Without a
# server every test skips on withServer.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

# Video group calls end to end: three accounts in hosted calls on Prosody,
# over libtackymedia_webrtc.so ($TACKY_WEBRTC_LIB, default dist/) with its
# fake camera and dummy audio. Frames are counted: each leg's incoming video, and
# the self-view, which must keep running as peers leave. The accounts share
# the process, and so one camera.
namespace eval ::test::groupcall_video {

    variable HOST "example.local"
    variable TIMEOUT 15000
    variable LIVE_TIMEOUT 30000

    variable ROMEO  "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable TEST   "test@example.local"
    variable PASS   {romeo@example.local romeopass juliet@example.local julietpass
                     test@example.local testpass}
    variable NICK   {romeo@example.local romeo juliet@example.local juliet
                     test@example.local test}

    variable RoomSeq 0
    variable ROOM ""
    variable Events
    variable Legs

    variable LIB [expr {[info exists ::env(TACKY_WEBRTC_LIB)] ? $::env(TACKY_WEBRTC_LIB)
        : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] \
            dist libtackymedia_webrtc.so]}]
    variable LUMA [file join [file dirname [file normalize [info script]]] frame_luma.py]
    ::tcltest::testConstraint webrtcLib [file exists $LIB]

    proc waitUntil {body {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            set remaining [expr {$deadline - [clock milliseconds]}]
            if {$remaining <= 0} { error "waitUntil timeout: $body" }
            set id [after [expr {min($remaining, 50)}] [list set [namespace current]::_wake 1]]
            vwait [namespace current]::_wake
            after cancel $id
        }
    }

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc onGroupcall {acc event argsL} {
        variable Events
        lappend Events($acc) [list $event [dict remove $argsL -acc]]
    }

    proc onLeg {acc state argsL} {
        variable Legs
        lappend Legs($acc,[dict get $argsL -sid]) $state
    }

    proc events {acc event} {
        variable Events
        if {![info exists Events($acc)]} { return {} }
        set out {}
        foreach e $Events($acc) {
            if {[lindex $e 0] eq $event} { lappend out [lindex $e 1] }
        }
        return $out
    }

    proc has {acc event} { expr {[llength [events $acc $event]] > 0} }

    # Peer bare JID -> sid of every group leg $acc has now.
    proc legsOf {acc} {
        set out {}
        foreach row [tacky calls list -acc $acc] {
            if {[dict get $row group] eq ""} continue
            dict set out [dict get $row peer] [dict get $row sid]
        }
        return $out
    }

    proc legActive {acc sid} {
        variable Legs
        expr {[info exists Legs($acc,$sid)] && "active" in $Legs($acc,$sid)}
    }

    # Everyone in $accs has a live leg to each of the others.
    proc meshLive {accs} {
        foreach acc $accs {
            set legs [legsOf $acc]
            if {[dict size $legs] < [llength $accs] - 1} { return 0 }
            dict for {peer sid} $legs {
                if {![legActive $acc $sid]} { return 0 }
            }
        }
        return 1
    }

    # -- Frames ---------------------------------------------------------------

    # Frames decoded so far on $acc's leg to $peer (a bare JID).
    proc incoming {acc peer} {
        set legs [legsOf $acc]
        if {![dict exists $legs $peer]} { return -1 }
        set sid [dict get $legs $peer]
        # (both ends of a leg are in this process, under one sid)
        set h [lindex [array names ::tacky::media::PcCb "*$acc*/$sid"] 0]
        if {$h eq ""} { return -1 }
        dict get [::tacky::media::native::WebrtcOp TestStreams $h] incoming
    }

    # What $acc sees of $peer over two seconds: `picture`, `black` (what a
    # muted camera sends, as WebRTC mutes one) or `none`. The synthetic
    # camera and screen both reach 200 and more within that.
    proc shows {acc call peer} {
        variable LUMA
        set stream ""
        foreach p [dict get [lindex [tacky groupcall get -acc $acc -jid $call] 0] participants] {
            if {[dict get $p jid] eq $peer} { set stream [dict get $p stream] }
        }
        lassign [exec python3 $LUMA $stream 2] n luma
        puts "    $acc sees $peer: $n frames, brightest $luma"
        expr {$n == 0 ? "none" : $luma < 32 ? "black" : "picture"}
    }

    proc camera {} { ::tacky::media::native::WebrtcOp TestCamera }

    # $script's count grows by $by within the live timeout: frames flowing now.
    proc grows {script {by 10}} {
        variable LIVE_TIMEOUT
        set start [uplevel 1 $script]
        if {$start < 0} { return 0 }
        set deadline [expr {[clock milliseconds] + $LIVE_TIMEOUT}]
        while {[clock milliseconds] < $deadline} {
            settle 100
            if {[uplevel 1 $script] >= $start + $by} { return 1 }
        }
        return 0
    }

    # Every leg of every $accs is decoding video right now.
    proc allFlowing {accs} {
        foreach acc $accs {
            foreach peer [dict keys [legsOf $acc]] {
                if {![grows [list incoming $acc $peer]]} { return "$acc<-$peer" }
            }
        }
        return ok
    }

    proc previewFlowing {} { grows {dict get [camera] preview} }

    # -- Room and calls -------------------------------------------------------

    proc enterRoom {acc} {
        variable ROOM
        variable NICK
        tacky muc join -acc $acc -jid $ROOM -nick [dict get $NICK $acc]
        waitUntil {[tacky muc is_joined -acc $acc -jid $ROOM]}
    }

    proc createRoom {} {
        variable ROMEO
        variable ROOM
        variable RoomSeq
        set ROOM "gv[incr RoomSeq]-[clock milliseconds]@conference.example.local"
        enterRoom $ROMEO
        [tacky client $ROMEO] muc get_config -jid $ROOM \
            -command [list apply {{f} { set ::test::groupcall_video::_form $f }}]
        waitUntil {[info exists ::test::groupcall_video::_form]}
        set form [::tacky::forms::apply $::test::groupcall_video::_form \
            {muc#roomconfig_whois anyone}]
        unset ::test::groupcall_video::_form
        [tacky client $ROMEO] muc set_config -jid $ROOM -form $form \
            -command [list apply {{s} { set ::test::groupcall_video::_set 1 }}]
        waitUntil {[info exists ::test::groupcall_video::_set]}
        unset ::test::groupcall_video::_set
    }

    # The room's messages on $acc's wire since setup (its console ring),
    # for a call invite that never became a row: did it come at all?
    proc roomWire {acc} {
        variable ROOM
        set out {}
        if {[catch {
            foreach e [[tacky client $acc] conn console 1] {
                set x [dict get $e xml]
                if {![string match {<message*} [string trimleft $x]]
                        || [string first [jid username $ROOM] $x] < 0} continue
                lappend out "[dict get $e dir] [string range $x 0 600]"
            }
            [tacky client $acc] conn console 0
        } err]} { lappend out "(no wire: $err)" }
        join $out \n
    }

    # A call invite row of $acc's, else the error says what the wire had.
    proc awaitInviteRow {acc} {
        variable ROMEO
        if {[catch {waitUntil {[llength [callRows $acc]] > 0}} err]} {
            error "$err\n$acc's wire:\n[roomWire $acc]\nromeo's wire:\n[roomWire $ROMEO]"
        }
    }

    proc callRows {acc} {
        variable ROOM
        set out {}
        foreach m [dict get [[tacky client $acc] message messagestore get latest $ROOM?join] messages] {
            if {[dict exists $m content] && [dict get $m content type] eq "call_invite"} {
                lappend out [list [dict get $m timestamp] [dict get $m content]]
            }
        }
        return $out
    }

    # Romeo starts a video call; each of $order answers it in turn, with
    # video unless named in $audioOnly. Returns the call's room.
    proc videoCall {order {audioOnly {}}} {
        variable ROMEO
        variable ROOM
        variable LIVE_TIMEOUT
        foreach acc $order { enterRoom $acc }
        tacky groupcall start -acc $ROMEO -chat $ROOM -video 1
        waitUntil {[has $ROMEO <Started>]}
        set call [dict get [lindex [events $ROMEO <Started>] 0] -jid]
        waitUntil {[has $ROMEO <Joined>]}
        foreach acc $order {
            awaitInviteRow $acc
            tacky groupcall join -acc $acc -chat $ROOM?join \
                -message_id [row_id $acc $ROOM?join [lindex [callRows $acc] end 0]] -video [expr {$acc ni $audioOnly}]
            waitUntil {[has $acc <Joined>]}
        }
        waitUntil {[meshLive [list $ROMEO {*}$order]]} $LIVE_TIMEOUT
        return $call
    }

    proc leave {acc call} { tacky groupcall leave -acc $acc -jid $call }

    # -- Setup ----------------------------------------------------------------

    proc setup {} {
        variable HOST
        variable PASS
        variable LIB
        variable Events
        variable Legs
        array unset Events
        array unset Legs
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
        set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
        # A synthetic screen for set_screen_share (webrtc's screenCapture).
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
        server_tacky -media-backend webrtc -webrtc-lib $LIB
        foreach {acc pass} $PASS {
            tacky account add -acc $acc -password $pass \
                -domain $HOST -username [lindex [split $acc @] 0]
            tacky account enable -acc $acc
        }
        wait_events [lmap {acc pass} $PASS {
            list conn <State> -acc $acc -state connected
        }]
        # Every account's wire kept for a failure's report (roomWire).
        foreach {acc pass} $PASS { catch {[tacky client $acc] conn console_backlog 3000} }
        foreach {acc pass} $PASS {
            foreach ev {<Joined> <PeerJoined> <PeerLeft> <Left> <Warning>
                        <Started> <StartFailed> <VideoPreview> <ScreenShare>} {
                tacky listen -tag gc_video groupcall $ev -acc $acc \
                    [list ::test::groupcall_video::onGroupcall $acc $ev]
            }
            foreach {ev state} {<Active> active <Ended> ended <Failed> failed} {
                tacky listen -tag gc_video calls $ev -acc $acc \
                    [list ::test::groupcall_video::onLeg $acc $state]
            }
        }
        createRoom
    }

    proc cleanup {} {
        catch {tacky unlisten gc_video}
        catch {tacky destroy}
    }

    set common {
        -constraints {withServer && !wasm && webrtcLib}
        -setup   { ::test::groupcall_video::setup }
        -cleanup { ::test::groupcall_video::cleanup }
    }

    # == Three with video ======================================================

    test groupcall-video-three-mesh \
        {three with video: every leg decodes, one camera serves every sender and self-view} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            set cam [camera]
            list [allFlowing [list $ROMEO $JULIET $TEST]] [previewFlowing] \
                [dict get $cam open] [dict get $cam users] \
                [llength [events $ROMEO <VideoPreview>]]
        } -result {ok 1 1 9 1}

    test groupcall-video-one-leaves {one of three leaving: the other two keep seeing each other} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            leave $JULIET $call
            waitUntil {[dict size [legsOf $ROMEO]] == 1 && [dict size [legsOf $TEST]] == 1}
            list [allFlowing [list $ROMEO $TEST]] [previewFlowing] [dict get [camera] users]
        } -result {ok 1 4}

    # The bug that started this: the self-view froze when the only peer left.
    test groupcall-video-alone-self-view {everyone else gone: our self-view keeps running} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            leave $TEST $call
            leave $JULIET $call
            waitUntil {[dict size [legsOf $ROMEO]] == 0}
            settle 500
            set cam [camera]
            list [dict get $cam open] [dict get $cam users] [previewFlowing] \
                [expr {[dict get [lindex [tacky groupcall list -acc $ROMEO] 0] preview] ne ""}]
        } -result {1 1 1 1}

    test groupcall-video-starter-leaves {the starter leaving: the two who joined keep their video} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            leave $ROMEO $call
            waitUntil {[dict size [legsOf $JULIET]] == 1 && [dict size [legsOf $TEST]] == 1}
            allFlowing [list $JULIET $TEST]
        } -result ok

    test groupcall-video-rejoin {back into a call still going: video both ways with everyone} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            variable LIVE_TIMEOUT
            set call [videoCall [list $JULIET $TEST]]
            leave $JULIET $call
            waitUntil {[dict size [legsOf $ROMEO]] == 1}
            settle 1000
            array unset ::test::groupcall_video::Events $JULIET
            tacky groupcall start -acc $JULIET -chat $ROOM -video 1
            waitUntil {[has $JULIET <Joined>]}
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            list [has $JULIET <Started>] [allFlowing [list $ROMEO $JULIET $TEST]] \
                [dict get [camera] users]
        } -result {0 ok 9}

    test groupcall-video-one-drops {one of three dropping off the network: the others' video goes on} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            [tacky client $TEST] disconnect
            waitUntil {![dict exists [legsOf $ROMEO] test@example.local]
                       && ![dict exists [legsOf $JULIET] test@example.local]} 60000
            list [allFlowing [list $ROMEO $JULIET]] [previewFlowing]
        } -result {ok 1}

    test groupcall-video-audio-only-joiner {an audio-only joiner holds no camera; the others' video still flows} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST] [list $TEST]]
            set videoLegs {}
            foreach row [tacky calls list -acc $TEST] {
                lappend videoLegs [dict get $row video_local]
            }
            set flows [list [grows [list incoming $ROMEO juliet@example.local]] \
                [grows [list incoming $JULIET romeo@example.local]]]
            # The mesh is live before every sender has taken the camera: its
            # users are read once they settle (audit 2026-11-02, the flake
            # of this case), not at the first look.
            catch {waitUntil {[dict get [camera] users] == 4} 10000}
            list {*}$flows [has $TEST <VideoPreview>] [lsort -unique $videoLegs] \
                [dict get [camera] users]
        } -result {1 1 0 0 4}

    test groupcall-video-all-leave-camera-off {the last of us leaving closes the camera} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            foreach acc [list $JULIET $ROMEO $TEST] { leave $acc $call }
            waitUntil {[dict get [camera] open] == 0}
            dict get [camera] users
        } -result 0

    # == Our camera off (issue #166) ==========================================

    # Over three seconds: the frames our self-view got, those $peer decoded
    # of $acc's, their brightest luma, and whether the device is open.
    proc threeSeconds {what frames stream} {
        variable LUMA
        settle 500
        set p [dict get [camera] preview]
        set n [uplevel 1 $frames]
        settle 3000
        set p [expr {[dict get [camera] preview] - $p}]
        set n [expr {[uplevel 1 $frames] - $n}]
        set luma [lindex [exec python3 $LUMA $stream 1] 1]
        set open [dict get [camera] open]
        puts "    $what: in 3 s self-view $p, the peer $n frames, brightest $luma; device open $open"
        list [expr {$p > 10}] [expr {$n > 25}] [expr {$luma >= 32}] $open
    }

    # Everybody else's camera off, so that the process's one is ours alone.
    test groupcall-video-off-closes-the-camera {three with video, the other two's cameras off: ours off closes the device and ends the self-view, the call's and the legs', and the others see black; on again opens it, once, with a new self-view, and they see it} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            foreach acc [list $JULIET $TEST] { tacky groupcall set_video -acc $acc -jid $call -on 0 }
            set stream {}
            foreach p [dict get [lindex [tacky groupcall get -acc $JULIET -jid $call] 0] participants] {
                if {[dict get $p jid] eq $ROMEO} { set stream [dict get $p stream] }
            }
            set r {}
            foreach on {1 0 1} {
                tacky groupcall set_video -acc $ROMEO -jid $call -on $on
                set opens [dict get [camera] opens]
                lappend r [threeSeconds "Muji, video $on" [list incoming $JULIET $ROMEO] $stream] \
                    [expr {[dict get [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0] preview] ne {}}]
            }
            lappend r [llength [events $ROMEO <VideoPreview>]] [llength [events $ROMEO <Warning>]]
        } -result {{1 1 1 1} 1 {0 0 0 0} 0 {1 1 1 1} 1 2 0}

    test groupcall-video-off-closes-the-camera-of-a-call {a call of two, juliet answering with her camera off: hers is never opened; romeo's off closes the device and she sees black, on again opens it and she sees him} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable LIVE_TIMEOUT
            foreach {acc ev} [list $JULIET <Incoming> $ROMEO <VideoPreview> $ROMEO <VideoPreviewEnded> \
                    $JULIET <VideoPreview> $JULIET <VideoTrack>] {
                tacky listen -tag gc_video calls $ev -acc $acc \
                    [list ::test::groupcall_video::onGroupcall $acc $ev]
            }
            set sid [tacky calls start -acc $ROMEO -to $JULIET -video 1]
            waitUntil {[has $JULIET <Incoming>]}
            tacky calls set_video -acc $JULIET -sid $sid -on 0
            tacky calls accept -acc $JULIET -sid $sid
            waitUntil {[legActive $ROMEO $sid] && [legActive $JULIET $sid] && [has $JULIET <VideoTrack>]} $LIVE_TIMEOUT
            set stream [dict get [lindex [events $JULIET <VideoTrack>] 0] -name]
            set frames {
                dict get [::tacky::media::native::WebrtcOp TestStreams [lindex [array names ::tacky::media::PcCb \
                    "*juliet@example.local*/$sid"] 0]] incoming
            }
            set r [list [dict get [camera] users]]
            foreach on {1 0 1} {
                tacky calls set_video -acc $ROMEO -sid $sid -on $on
                lappend r [threeSeconds "1:1, video $on" $frames $stream]
            }
            tacky calls hangup -acc $ROMEO -sid $sid
            waitUntil {[dict get [camera] open] == 0}
            lappend r [llength [events $ROMEO <VideoPreview>]] [llength [events $ROMEO <VideoPreviewEnded>]] \
                [llength [events $JULIET <VideoPreview>]]
        } -result {1 {1 1 1 1} {0 0 0 0} {1 1 1 1} 2 1 0}

    # == Screen sharing (since 1.3.0-rc9) =====================================

    # The category $acc's leg with $peer shows: what the peer's video is.
    proc categoryOf {acc peer} {
        foreach row [tacky calls list -acc $acc] {
            if {[dict get $row group] ne "" && [dict get $row peer] eq $peer} {
                return [dict getdef $row category ""]
            }
        }
        return ""
    }

    # The <ScreenShare>s $acc saw, as {self enabled}.
    proc screens {acc} {
        lmap e [events $acc <ScreenShare>] { list [dict get $e -self] [dict get $e -enabled] }
    }

    test groupcall-video-screen-share {sharing our screen in a three-way call: every participant's leg with us shows a screen and keeps decoding; stopping gives the camera back} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            tacky groupcall set_screen_share -acc $ROMEO -jid $call -enabled 1
            waitUntil {[categoryOf $JULIET romeo@example.local] eq "screen"
                       && [categoryOf $TEST romeo@example.local] eq "screen"}
            set on [list [dict get [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0] screen] \
                [grows [list incoming $JULIET romeo@example.local]] \
                [grows [list incoming $TEST romeo@example.local]] \
                [screens $ROMEO] [lsort -unique [screens $JULIET]]]
            tacky groupcall set_screen_share -acc $ROMEO -jid $call -enabled 0
            waitUntil {[categoryOf $JULIET romeo@example.local] eq "camera"
                       && [categoryOf $TEST romeo@example.local] eq "camera"}
            list {*}$on [dict get [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0] screen] \
                [grows [list incoming $JULIET romeo@example.local]] [screens $ROMEO]
        } -result {1 1 1 {{1 1}} {{0 1}} 0 1 {{1 1} {1 0}}}

    test groupcall-video-off-ends-the-share {our video turned off while we share: the capture ends, nobody sees the screen or our camera any more (black at most, the others' accounts keeping the one camera open), the state shares nothing} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [videoCall [list $JULIET $TEST]]
            tacky groupcall set_screen_share -acc $ROMEO -jid $call -enabled 1
            waitUntil {[categoryOf $JULIET romeo@example.local] eq "screen"
                       && [categoryOf $TEST romeo@example.local] eq "screen"}
            set sharing [shows $JULIET $call romeo@example.local]
            tacky groupcall set_video -acc $ROMEO -jid $call -on 0
            waitUntil {[categoryOf $JULIET romeo@example.local] eq "camera"
                       && [categoryOf $TEST romeo@example.local] eq "camera"}
            settle 1000
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0]
            list $sharing [dict get $st screen] [dict get $st camera] [::tacky::media::native::TestScreen] \
                [expr {[shows $JULIET $call romeo@example.local] in {black none}}] \
                [expr {[shows $TEST $call romeo@example.local] in {black none}}] [screens $ROMEO]
        } -result {picture 0 0 {open 0 users 0} 1 1 {{1 1} {1 0}}}

    test groupcall-video-screen-share-late-joiner {a participant joining while we share gets the screen on their new leg} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            variable LIVE_TIMEOUT
            enterRoom $TEST
            set call [videoCall [list $JULIET]]
            tacky groupcall set_screen_share -acc $ROMEO -jid $call -enabled 1
            waitUntil {[categoryOf $JULIET romeo@example.local] eq "screen"}
            waitUntil {[llength [callRows $TEST]] > 0}
            tacky groupcall join -acc $TEST -chat $ROOM?join \
                -message_id [row_id $TEST $ROOM?join [lindex [callRows $TEST] end 0]] -video 1
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            waitUntil {[categoryOf $TEST romeo@example.local] eq "screen"}
            list [categoryOf $TEST romeo@example.local] \
                [grows [list incoming $TEST romeo@example.local]] \
                [categoryOf $TEST juliet@example.local]
        } -result {screen 1 camera}
}
