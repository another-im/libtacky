# Ported from upstream tacky's tests/tacky_integration/test_groupcall.tcl (e7b5109) on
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

# End-to-end XEP-0272 (Muji) group calls in a real Prosody room: the presence
# choreography, who calls whom, the Jingle legs going live over the build's
# in-process backend (webrtc or datachannel, `realMedia` in helpers.tcl), and
# leaving - plus the ways a join can fail that only a real server shows,
# such as a nick shared with another session of the same account.
# Audio devices are stubbed (datachannel) or dummies (webrtc) as in test_calls.tcl;
# DTLS and ICE run for real.
namespace eval ::test::groupcall_int {

    variable HOST "example.local"
    variable TIMEOUT 15000
    # A leg going live: loopback DTLS, with slack for a cold backend.
    variable LIVE_TIMEOUT 30000

    variable ROMEO  "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable TEST   "test@example.local"
    variable PASS   {romeo@example.local romeopass juliet@example.local julietpass
                     test@example.local testpass}
    variable NICK   {romeo@example.local romeo juliet@example.local juliet
                     test@example.local test}

    # A room per test, so no test inherits another's occupants or call.
    variable RoomSeq 0
    variable ROOM ""

    # acc -> list of {event argsDict}, groupcall events in arrival order.
    variable Events
    # acc,sid -> list of leg states (active, ended, failed).
    variable Legs
    # acc,sid -> the leg's direction as it came up (onGroupcall).
    variable Dir
    variable Twin ""
    # acc -> the TcpProxy (helpers.tcl) its account dials through, for a
    # test that drops its connection the way a network would.
    variable Proxy {}
    variable Resumed

    variable _audioMuted 0

    # -- Audio stubs (as test_calls.tcl) ------------------------------------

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

    # -- Waiting -------------------------------------------------------------

    # Spin the event loop until $body (evaluated at uplevel 1) is true.
    proc waitUntil {body {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            set remaining [expr {$deadline - [clock milliseconds]}]
            if {$remaining <= 0} {
                error "waitUntil timeout: $body\nevents: [dumpEvents]"
            }
            set afterId [after [expr {min($remaining, 50)}] \
                [list set [namespace current]::_wakeup 1]]
            vwait [namespace current]::_wakeup
            after cancel $afterId
        }
    }

    # Let the event loop run for $ms, for asserting that nothing happens.
    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    # -- Event capture -------------------------------------------------------

    proc onGroupcall {acc event argsL} {
        variable Events
        lappend Events($acc) [list $event [dict remove $argsL -acc]]
        # At <PeerJoined> a leg we dialled is in `calls list` already; one
        # they dialled is not yet (groupcall admits it before calls makes
        # its row). Noted now: a leg may be gone again by the next idle.
        if {$event eq "<PeerJoined>"} {
            variable Dir
            set sid [dict get $argsL -sid]
            set d [direction $acc $sid]
            set Dir($acc,$sid) [expr {$d eq "" ? "incoming" : $d}]
        }
    }

    proc onLeg {acc state argsL} {
        variable Legs
        lappend Legs($acc,[dict get $argsL -sid]) $state
    }

    # The args of every $event $acc saw, in order.
    # The <PeerLeft> events of a leave (not of a leg ending before it).
    proc leftTheCall {acc} {
        lmap e [events $acc <PeerLeft>] {
            if {[dict get $e -reason] ne "left the call"} continue
            set e
        }
    }

    proc events {acc event} {
        variable Events
        set out {}
        if {![info exists Events($acc)]} { return $out }
        foreach e $Events($acc) {
            if {[lindex $e 0] eq $event} { lappend out [lindex $e 1] }
        }
        return $out
    }

    proc has {acc event} { expr {[llength [events $acc $event]] > 0} }

    # nick -> sid of every <PeerJoined> $acc saw.
    proc peers {acc} {
        set out {}
        foreach a [events $acc <PeerJoined>] {
            dict set out [dict get $a -nick] [dict get $a -sid]
        }
        return $out
    }

    # The sid of the leg $a and $b now share, once it is live on both
    # sides, else "". A leg whose media failed on one side is dialled again
    # (groupcall MaybeRedial), so the live one need not be the first.
    proc pairLive {a nickB b nickA} {
        if {![dict exists [peers $a] $nickB] || ![dict exists [peers $b] $nickA]} { return "" }
        set sid [dict get [peers $a] $nickB]
        if {[dict get [peers $b] $nickA] ne $sid} { return "" }
        expr {[legActive $a $sid] && [legActive $b $sid] ? $sid : ""}
    }

    # The legs $acc has now, peer bare JID -> sid, from the calls module.
    proc legsOf {acc} {
        set out {}
        foreach row [tacky calls list -acc $acc] {
            if {[dict get $row group] eq ""} continue
            dict set out [dict get $row peer] [dict get $row sid]
        }
        return $out
    }

    # The sid of the one live leg $a has with $b (any nick: a hosted call's
    # are random), shared by both sides, else "".
    proc pairLiveWith {a b} {
        set la [legsOf $a]
        set lb [legsOf $b]
        set ba [jid bare $a]
        set bb [jid bare $b]
        if {![dict exists $la $bb] || ![dict exists $lb $ba]} { return "" }
        set sid [dict get $la $bb]
        if {[dict get $lb $ba] ne $sid} { return "" }
        expr {[legActive $a $sid] && [legActive $b $sid] ? $sid : ""}
    }

    # The only nick $acc has had a leg with.
    proc onlyPeerNick {acc} { lindex [dict keys [peers $acc]] 0 }

    # The direction the pair's first leg had on $acc's side (noted as it
    # came up, onGroupcall), whatever redials followed: what the joiner
    # rule decided.
    proc firstDirection {acc nick} {
        variable Dir
        set first [lindex [lmap a [events $acc <PeerJoined>] {
            if {[dict get $a -nick] ne $nick} continue; dict get $a -sid}] 0]
        expr {[info exists Dir($acc,$first)] ? $Dir($acc,$first) : ""}
    }


    # Every leg each of $accs has is live.
    proc allLive {accs} {
        foreach acc $accs {
            dict for {nick sid} [peers $acc] {
                if {![legActive $acc $sid]} { return 0 }
            }
        }
        return 1
    }

    proc legActive {acc sid} {
        variable Legs
        expr {[info exists Legs($acc,$sid)] && "active" in $Legs($acc,$sid)}
    }

    # The direction of $acc's leg $sid: outgoing if $acc initiated it.
    proc direction {acc sid} {
        foreach row [tacky calls list -acc $acc] {
            if {[dict get $row sid] eq $sid} { return [dict get $row direction] }
        }
        return ""
    }

    proc dumpEvents {} {
        variable Events
        set out {}
        foreach k [lsort [array names Events]] {
            append out "\n  $k: [lmap e $Events($k) {lindex $e 0}]"
        }
        # Why each leg went: a <PeerLeft>'s nick and reason (a leg that
        # failed is not dialled again, so the mesh waits on in vain).
        foreach k [lsort [array names Events]] {
            foreach e $Events($k) {
                if {[lindex $e 0] ne "<PeerLeft>"} continue
                set ev [lindex $e 1]
                append out "\n  $k <PeerLeft> [dict getdef $ev -nick ?]: [dict getdef $ev -reason ?]"
            }
        }
        return $out
    }

    # -- Room ------------------------------------------------------------------

    # Join $acc to the current room under its usual nick.
    proc enterRoom {acc} {
        variable ROOM
        variable NICK
        tacky muc join -acc $acc -jid $ROOM -nick [dict get $NICK $acc]
        waitUntil {[tacky muc is_joined -acc $acc -jid $ROOM]}
    }

    # Romeo creates the room and configures it. whois: `anyone` shows every
    # occupant's real JID, which Muji needs (sessions go to real JIDs);
    # `moderators` is Prosody's default and hides them from participants.
    proc createRoom {{whois anyone}} {
        variable ROMEO
        variable ROOM
        variable RoomSeq
        set ROOM "gc[incr RoomSeq]-[clock milliseconds]@conference.example.local"
        enterRoom $ROMEO
        set form ""
        [tacky client $ROMEO] muc get_config -jid $ROOM \
            -command [list apply {{f} { set ::test::groupcall_int::_form $f }}] \
            -onerror [list apply {{m} { set ::test::groupcall_int::_form [list error $m] }}]
        waitUntil {[info exists ::test::groupcall_int::_form]}
        set form $::test::groupcall_int::_form
        unset ::test::groupcall_int::_form
        if {[lindex $form 0] eq "error"} { error "room config: [lindex $form 1]" }
        set form [::tacky::forms::apply $form [list muc#roomconfig_whois $whois]]
        [tacky client $ROMEO] muc set_config -jid $ROOM -form $form \
            -command [list apply {{s} { set ::test::groupcall_int::_set 1 }}]
        waitUntil {[info exists ::test::groupcall_int::_set]}
        unset ::test::groupcall_int::_set
    }

    proc joinCall {acc} {
        variable ROOM
        tacky groupcall join -acc $acc -jid $ROOM
    }

    # The call is the chat's own (in-room) unless $call names a hosted one.
    proc leaveCall {acc {call ""}} {
        variable ROOM
        tacky groupcall leave -acc $acc -jid [expr {$call eq "" ? $ROOM : $call}]
    }

    proc status {acc {call ""}} {
        variable ROOM
        tacky groupcall status -acc $acc -jid [expr {$call eq "" ? $ROOM : $call}]
    }

    proc joined {acc {call ""}} { dict get [status $acc $call] joined }

    # -- Setup ---------------------------------------------------------------

    # $proxied: the accounts that dial through a TcpProxy of their own.
    proc setup {{whois anyone} {proxied {}}} {
        variable HOST
        variable PASS
        variable Events
        variable Legs
        variable Proxy
        variable Resumed
        array unset Events
        array unset Legs
        array unset Resumed
        variable Dir
        array unset Dir
        muteAudio
        server_tacky
        # On datachannel, loopback candidates only, as test_jinglefile_rtc.tcl
        # does: this host's IPv6 host candidates make libjuice fail a leg
        # now and then ("media path failed (ICE/DTLS)"), which is not what
        # these test. webrtc ignores the hint (libwebrtc has no bind
        # address), and a build with neither backend has no adapter, so
        # the hint is set only where its namespace is.
        if {[namespace exists ::tacky::media::native]} {
            set ::tacky::media::native::BindAddress 127.0.0.1
        }
        # No mod_external_services on the rig: ICE runs on host candidates.
        foreach {acc pass} $PASS {
            set via {}
            if {$acc in $proxied} {
                set p [TcpProxy [namespace current]::proxy[dict size $Proxy] \
                    [server_address] $::test::server::PORT]
                dict set Proxy $acc $p
                set via [list -port [$p port]]
            }
            tacky account add -acc $acc -password $pass \
                -domain $HOST -username [lindex [split $acc @] 0] {*}$via
            tacky account enable -acc $acc
        }
        wait_events [lmap {acc pass} $PASS {
            list conn <State> -acc $acc -state connected
        }]
        # Every account's wire kept for a failure's report (roomWire).
        foreach {acc pass} $PASS { catch {[tacky client $acc] conn console_backlog 3000} }
        # Each account's OMEMO device on its published list before any call:
        # a join waits for it (groupcall Announce, OWN_DEVICE_WAIT_MS), which
        # on a loaded rig right after sign-in can outlast a case's waits.
        foreach {acc pass} $PASS {
            set c [tacky client $acc]
            if {![$c has omemo]} continue
            catch {waitUntil {[$c omemo listed_device_id] != 0} 30000}
        }
        foreach {acc pass} $PASS {
            foreach ev {<Changed> <Joined> <PeerJoined> <PeerLeft> <Left>
                        <Warning> <Invited> <Started> <StartFailed>} {
                tacky listen -tag gc_int groupcall $ev -acc $acc \
                    [list ::test::groupcall_int::onGroupcall $acc $ev]
            }
            foreach {ev state} {<Active> active <Ended> ended <Failed> failed} {
                tacky listen -tag gc_int calls $ev -acc $acc \
                    [list ::test::groupcall_int::onLeg $acc $state]
            }
        }
        createRoom $whois
    }

    # For a test of who calls whom: the fallbacks that make a second leg on
    # a slow server (a joiner's call not here EXPECT_MS after the presence:
    # called back; their presence not here HOLD_MS after their call: refused)
    # wait longer. cleanup puts them back.
    proc patient {} {
        variable Waits
        foreach v {EXPECT_MS HOLD_MS} ms {12000 12000} {
            dict set Waits $v [set ::tacky_groupcall::$v]
            set ::tacky_groupcall::$v $ms
        }
    }
    variable Waits {}

    proc cleanup {} {
        variable Waits
        dict for {v ms} $Waits { set ::tacky_groupcall::$v $ms }
        set Waits {}
        variable Twin
        if {$Twin ne ""} {
            catch {$Twin disconnect}
            catch {await_streams_closed [list [$Twin conn Handle]]}
            catch {$Twin destroy}
            set Twin ""
        }
        catch {tacky unlisten gc_int}
        # Every account's stream closes politely, the proxied ones' through
        # their proxy (TcpProxy drain), before the front end and the proxies
        # go: else the server keeps the session to be resumed, a stale
        # resource the later suites' romeo and juliet see (2026-10-21:
        # test_jinglefile_p2p.tcl took one for juliet's device).
        server_tacky_destroy
        variable Proxy
        dict for {acc p} $Proxy { catch {$p drain}; catch {$p destroy} }
        set Proxy {}
        if {[namespace exists ::tacky::media::native]} {
            set ::tacky::media::native::BindAddress ""
        }
        unmuteAudio
    }

    # A second session of $acc (another device of the same account), outside
    # tacky's account table, in the room under $acc's usual nick.
    proc twinInRoom {acc} {
        variable Twin
        variable HOST
        variable PASS
        variable NICK
        variable ROOM
        set Twin [tacky_client [namespace current]::twin \
            -username [lindex [split $acc @] 0] \
            -password [dict get $PASS $acc] \
            -host $HOST -resource twin -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Twin connect
        # Bound: a Bind 2 server (ejabberd) picks the resource itself.
        waitUntil {[jid resource [$Twin cget -jid]] ne ""}
        # Bound is not ready; the room join wants the session up.
        settle 500
        $Twin muc join -jid $ROOM -nick [dict get $NICK $acc]
        waitUntil {[$Twin muc is_joined -jid $ROOM]}
    }

    set common {
        -constraints {withServer && !wasm && realMedia}
        -setup   { ::test::groupcall_int::setup }
        -cleanup { ::test::groupcall_int::cleanup }
    }

    # == Joining ==============================================================

    proc roomWire {acc} {
        variable ROOM
        set out {}
        if {[catch {
            foreach e [[tacky client $acc] conn console 1] {
                set x [dict get $e xml]
                if {[string first [jid username $ROOM] $x] < 0} continue
                lappend out "[dict get $e dir] [dict getdef $e ts ""] [string range $x 0 600]"
            }
            [tacky client $acc] conn console 0
        } err]} { lappend out "(no wire: $err)" }
        join $out \n
    }

    test groupcall-int-first-in-alone \
        {the first to join announces alone and is live with nobody to call} \
        {*}$common -body {
            variable ROMEO
            variable ROOM
            joinCall $ROMEO
            if {[catch {waitUntil {[has $ROMEO <Joined>]}} err]} {
                error "$err\njoined [tacky muc is_joined -acc $ROMEO -jid $ROOM] listed [[tacky client $ROMEO] omemo listed_device_id]\nromeo's wire:\n[roomWire $ROMEO]"
            }
            # <Joined> goes out as our contents are sent; `count` reads them
            # back from the room's echo, which lands on its own time.
            waitUntil {[dict get [status $ROMEO] count] == 1}
            list [dict get [status $ROMEO] joined] [dict get [status $ROMEO] count] \
                [peers $ROMEO] [llength [tacky calls list -acc $ROMEO]]
        } -result {1 1 {} 0}

    test groupcall-int-two-join \
        {the second to join calls the first; both legs go live} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            joinCall $ROMEO
            waitUntil {[has $ROMEO <Joined>]}
            joinCall $JULIET
            variable LIVE_TIMEOUT
            waitUntil {[pairLive $ROMEO juliet $JULIET romeo] ne ""} $LIVE_TIMEOUT
            list [expr {[pairLive $ROMEO juliet $JULIET romeo] ne ""}] \
                [firstDirection $JULIET romeo] [firstDirection $ROMEO juliet] \
                [dict get [status $ROMEO] count] [dict get [status $JULIET] count] \
                [has $ROMEO <Warning>] [has $JULIET <Warning>]
        } -result {1 outgoing incoming 2 2 0 0}

    test groupcall-int-two-join-reverse \
        {the same with the order reversed: the room's owner joins second and calls} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            joinCall $JULIET
            waitUntil {[has $JULIET <Joined>]}
            joinCall $ROMEO
            variable LIVE_TIMEOUT
            waitUntil {[pairLive $ROMEO juliet $JULIET romeo] ne ""} $LIVE_TIMEOUT
            list [expr {[pairLive $ROMEO juliet $JULIET romeo] ne ""}] \
                [firstDirection $ROMEO juliet] [firstDirection $JULIET romeo]
        } -result {1 outgoing incoming}

    test groupcall-int-three-way-mesh \
        {three join one after another: every pair gets exactly one live leg} \
        {*}$common -body {
            patient
            variable ROMEO
            variable JULIET
            variable TEST
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            enterRoom $TEST
            foreach acc [list $ROMEO $JULIET $TEST] {
                joinCall $acc
                waitUntil {[has $acc <Joined>]}
            }
            waitUntil {[dict size [peers $ROMEO]] == 2
                       && [dict size [peers $JULIET]] == 2
                       && [dict size [peers $TEST]] == 2}
            set sids {}
            foreach acc [list $ROMEO $JULIET $TEST] {
                dict for {nick sid} [peers $acc] { dict set sids $sid 1 }
            }
            waitUntil {[allLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            # Joiner initiates: the later of each pair has the outgoing leg.
            list [dict size $sids] \
                [lsort [dict keys [peers $TEST]]] \
                [direction $JULIET [dict get [peers $JULIET] romeo]] \
                [direction $TEST [dict get [peers $TEST] romeo]] \
                [direction $TEST [dict get [peers $TEST] juliet]] \
                [dict get [status $ROMEO] count]
        } -result {3 {juliet romeo} outgoing outgoing outgoing 3}

    test groupcall-int-simultaneous-join \
        {two joining at once, each preparing while the other is: one leg between them} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            joinCall $ROMEO
            joinCall $JULIET
            waitUntil {[has $ROMEO <Joined>] && [has $JULIET <Joined>]}
            waitUntil {[pairLive $ROMEO juliet $JULIET romeo] ne ""} $LIVE_TIMEOUT
            # Neither may end up with a second session to the other.
            settle 1000
            list [expr {[pairLive $ROMEO juliet $JULIET romeo] ne ""}] \
                [llength [tacky calls list -acc $ROMEO]] \
                [llength [tacky calls list -acc $JULIET]]
        } -result {1 1 1}

    test groupcall-int-observer \
        {an occupant not in the call sees it from the room: active, count, who} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            enterRoom $JULIET
            enterRoom $TEST
            joinCall $ROMEO
            waitUntil {[has $ROMEO <Joined>]}
            joinCall $JULIET
            waitUntil {[dict get [tacky groupcall status -acc $TEST -jid $ROOM] count] == 2}
            list [tacky groupcall status -acc $TEST -jid $ROOM] \
                [lsort [lmap p [tacky groupcall participants -acc $TEST -jid $ROOM] {
                    dict get $p nick}]] \
                [llength [tacky calls list -acc $TEST]]
        } -result {{active 1 joined 0 count 2 mode mesh} {juliet romeo} 0}

    # == Leaving ==============================================================

    # Romeo and Juliet in a live call, for the tests that take it apart.
    proc liveCall {} {
        variable ROMEO
        variable JULIET
        variable LIVE_TIMEOUT
        enterRoom $JULIET
        joinCall $ROMEO
        waitUntil {[has $ROMEO <Joined>]}
        joinCall $JULIET
        waitUntil {[pairLive $ROMEO juliet $JULIET romeo] ne ""} $LIVE_TIMEOUT
        return [pairLive $ROMEO juliet $JULIET romeo]
    }

    test groupcall-int-leave \
        {leaving hangs the leg up; the one left behind is told and stays in} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set sid [liveCall]
            leaveCall $JULIET
            # Juliet's muji-less presence goes through the room and her
            # session-terminate straight to Romeo: the terminate may come
            # first, a <PeerLeft> "session ended" for the leg before the
            # leave's own (audit 2026-11-02, the "session ended" flake).
            # The leave has the leg's sid, unless that one had it already.
            waitUntil {[llength [leftTheCall $ROMEO]] > 0
                       && [dict get [status $ROMEO] count] == 1}
            set pl [lindex [leftTheCall $ROMEO] 0]
            list [dict get $pl -nick] [dict get $pl -reason] \
                [expr {$sid in [lmap e [events $ROMEO <PeerLeft>] { dict get $e -sid }]}] \
                [has $JULIET <Left>] [joined $JULIET] [joined $ROMEO] \
                [llength [tacky calls list -acc $JULIET]]
        } -result {juliet {left the call} 1 1 0 1 0}

    test groupcall-int-rejoin \
        {leaving and joining again connects afresh, on a new leg} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable Events
            variable LIVE_TIMEOUT
            set first [liveCall]
            leaveCall $JULIET
            waitUntil {[llength [events $ROMEO <PeerLeft>]] > 0}
            array unset Events
            joinCall $JULIET
            waitUntil {[dict exists [peers $JULIET] romeo]
                       && [dict exists [peers $ROMEO] juliet]}
            set second [dict get [peers $JULIET] romeo]
            waitUntil {[legActive $ROMEO $second] && [legActive $JULIET $second]} $LIVE_TIMEOUT
            list [expr {$second ne $first}] [direction $JULIET $second] \
                [dict get [status $ROMEO] count]
        } -result {1 outgoing 2}

    test groupcall-int-last-one-leaves \
        {the last participant leaving clears the call for the room} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            enterRoom $TEST
            liveCall
            leaveCall $JULIET
            leaveCall $ROMEO
            waitUntil {![dict get [tacky groupcall status -acc $TEST -jid $ROOM] active]}
            list [tacky groupcall status -acc $TEST -jid $ROOM] \
                [has $ROMEO <Left>] [has $JULIET <Left>]
        } -result {{active 0 joined 0 count 0 mode mesh} 1 1}

    test groupcall-int-peer-leaves-room \
        {a participant leaving the room altogether leaves the call} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            liveCall
            tacky muc leave -acc $JULIET -jid $ROOM
            waitUntil {[llength [events $ROMEO <PeerLeft>]] > 0 && [has $JULIET <Left>]}
            list [dict get [lindex [events $ROMEO <PeerLeft>] 0] -nick] \
                [has $JULIET <Left>] [joined $ROMEO] [dict get [status $ROMEO] count]
        } -result {juliet 1 1 1}

    # libtacky resumes a dropped stream (XEP-0198), and a resumed stream
    # keeps the room presence and the call; so a connection that is gone is
    # one closed, which ends the session there and the room's presence with it.
    test groupcall-int-peer-connection-drops \
        {a participant whose connection closes is out of the call, on both sides} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            liveCall
            [tacky client $JULIET] disconnect
            waitUntil {[llength [events $ROMEO <PeerLeft>]] > 0 && [has $JULIET <Left>]} 30000
            list [dict get [lindex [events $ROMEO <PeerLeft>] 0] -nick] \
                [dict get [lindex [events $JULIET <Left>] 0] -reason] \
                [joined $ROMEO] [joined $JULIET]
        } -result {juliet disconnected 1 0}

    # A connection that drops the way a network does (its proxy severs
    # both sides) is resumed (XEP-0198): the server kept the session, and
    # with it the room's presence, so nobody left the room or the call.
    proc onResumed {acc args} {
        variable Resumed
        set Resumed($acc) 1
    }

    #
    # Not on MongooseIM: there the resumed session is out of the room all
    # the same (the room sends the occupant's unavailable presence while the
    # stream waits to be resumed), so it leaves the call on both sides;
    # upstream tacky's room-resume case skips MongooseIM for it too.
    test groupcall-int-peer-connection-resumes \
        {a participant whose dropped connection resumes stays in the call, on both sides} \
        -constraints {withServer && notMongoose && !wasm && realMedia} \
        -setup   { ::test::groupcall_int::setup anyone juliet@example.local } \
        -cleanup { ::test::groupcall_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            variable Proxy
            variable Resumed
            liveCall
            set c [tacky client $JULIET]
            $c bus subscribe gc_int <Resumed> \
                [list ::test::groupcall_int::onResumed $JULIET]
            [dict get $Proxy $JULIET] kill
            waitUntil {[info exists Resumed($JULIET)] && [$c conn isReady]} 30000
            settle 1000
            list [has $ROMEO <PeerLeft>] [has $JULIET <Left>] \
                [joined $ROMEO] [joined $JULIET]
        } -result {0 0 1 1}

    # == Failing ==============================================================

    # ejabberd lets two sessions of one account share a nick and relays each
    # session's presence (its multi-session occupants), so there the call
    # simply works: nothing to report. So does MongooseIM with
    # allow_multiple_sessions, which its rig turns on, and Openfire, whose
    # sessions under one nick are one occupant. Prosody shows one session's
    # presence for the nick, which this test is about.
    test groupcall-int-shared-nick \
        {a nick another session of ours holds is reported, never a silent hang} \
        -constraints {withServer && notEjabberd && notMongoose && notOpenfire && !wasm && realMedia} \
        -setup   { ::test::groupcall_int::setup } \
        -cleanup { ::test::groupcall_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            joinCall $ROMEO
            waitUntil {[has $ROMEO <Joined>]}
            # Juliet's other device is in the room first, under her nick.
            twinInRoom $JULIET
            enterRoom $JULIET
            joinCall $JULIET
            waitUntil {[has $JULIET <Left>] || [has $JULIET <Warning>]}
            settle 500
            if {[has $JULIET <Left>]} {
                set told [string match "another device of yours*" \
                    [dict get [lindex [events $JULIET <Left>] 0] -reason]]
            } else {
                set told [string match "romeo does not see you in the call*" \
                    [dict get [lindex [events $JULIET <Warning>] 0] -reason]]
            }
            list $told [dict exists [peers $ROMEO] juliet] \
                [llength [tacky calls list -acc $ROMEO]]
        } -result {1 0 0}

    test groupcall-int-hidden-jids \
        {in a room that hides real JIDs a joiner cannot reach the others: warned, no leg} \
        -constraints {withServer && !wasm && realMedia} \
        -setup { ::test::groupcall_int::setup moderators } \
        -cleanup { ::test::groupcall_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            joinCall $ROMEO
            waitUntil {[has $ROMEO <Joined>]}
            joinCall $JULIET
            waitUntil {[has $JULIET <Joined>] && [has $JULIET <Warning>]}
            settle 500
            list [string match "romeo: JID hidden*" \
                    [dict get [lindex [events $JULIET <Warning>] 0] -reason]] \
                [llength [tacky calls list -acc $JULIET]] \
                [llength [tacky calls list -acc $ROMEO]]
        } -result {1 0 0}

    # == Hosted calls: a room of the call's own ===============================

    # Romeo starts a hosted call from the chat; returns its room.
    proc startHosted {} {
        variable ROMEO
        variable ROOM
        tacky groupcall start -acc $ROMEO -chat $ROOM
        waitUntil {[has $ROMEO <Started>] || [has $ROMEO <StartFailed>]}
        if {[has $ROMEO <StartFailed>]} {
            error "start failed: [dict get [lindex [events $ROMEO <StartFailed>] 0] -reason]"
        }
        set call [dict get [lindex [events $ROMEO <Started>] 0] -jid]
        waitUntil {[has $ROMEO <Joined>]}
        return $call
    }

    proc joinHosted {acc call} {
        variable ROOM
        tacky groupcall join -acc $acc -jid $call -chat $ROOM
    }

    test groupcall-int-hosted-start-join \
        {a hosted call: its own room, hidden, joined from the chat, legs live} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            set call [startHosted]
            joinHosted $JULIET $call
            waitUntil {[dict exists [peers $ROMEO] [lindex [dict keys [peers $ROMEO]] 0]]
                       && [dict size [peers $JULIET]] == 1}
            waitUntil {[pairLiveWith $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            set sid [pairLiveWith $ROMEO $JULIET]
            list [expr {$call ne $ROOM}] \
                [[tacky client $ROMEO] muc IsHidden $call] \
                [expr {$call in [tacky muc rooms -acc $ROMEO]}] \
                [expr {$call in [tacky muc rooms -acc $JULIET]}] \
                [firstDirection $JULIET [onlyPeerNick $JULIET]] [dict get [status $ROMEO $call] count]
        } -result {1 1 0 0 outgoing 2}

    # The case hosted calls exist for: Juliet's other device is in the chat
    # under her nick, which breaks an in-room call (see shared-nick above).
    # In a room of its own each device has a nick of its own.
    test groupcall-int-hosted-shared-nick-works \
        {another device of ours in the chat under our nick does not matter to a hosted call} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable LIVE_TIMEOUT
            twinInRoom $JULIET
            enterRoom $JULIET
            set call [startHosted]
            joinHosted $JULIET $call
            waitUntil {[dict size [peers $JULIET]] == 1}
            waitUntil {[pairLiveWith $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            set sid [pairLiveWith $ROMEO $JULIET]
            list [has $JULIET <Warning>] [has $JULIET <Left>] [dict get [status $JULIET $call] count]
        } -result {0 0 2}

    test groupcall-int-hosted-not-member \
        {someone the call's room was not opened to is refused, and told why} \
        {*}$common -body {
            variable TEST
            set call [startHosted]
            # test is not in the chat, so was never let into the room.
            joinHosted $TEST $call
            waitUntil {[has $TEST <Left>]}
            list [dict get [lindex [events $TEST <Left>] 0] -reason] [has $TEST <Joined>]
        } -result {{you are not on this call's guest list} 0}

    test groupcall-int-hosted-late-arrival \
        {someone entering the chat mid-call is let in and can join} \
        {*}$common -body {
            patient
            variable ROMEO
            variable TEST
            variable LIVE_TIMEOUT
            set call [startHosted]
            enterRoom $TEST
            # Romeo, in the call and owning its room, lets test in.
            settle 1000
            joinHosted $TEST $call
            waitUntil {([dict size [peers $TEST]] == 1 && [dict size [peers $ROMEO]] == 1)
                       || [has $TEST <Left>]}
            waitUntil {[pairLiveWith $ROMEO $TEST] ne ""} $LIVE_TIMEOUT
            set sid [pairLiveWith $ROMEO $TEST]
            list [has $TEST <Left>] [firstDirection $TEST [onlyPeerNick $TEST]]
        } -result {0 outgoing}

    test groupcall-int-hosted-ended \
        {joining a hosted call everyone has left: the call has ended} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            set call [startHosted]
            leaveCall $ROMEO $call
            waitUntil {[has $ROMEO <Left>]}
            settle 500
            joinHosted $JULIET $call
            waitUntil {[has $JULIET <Left>]}
            # Out of the room once the room says so: <Left> comes with the
            # leave sent, the room's answer to it after (2026-11-07,
            # ejabberd under six rigs: still joined at <Left>). Ten seconds
            # for it, and still joined after them is the failure.
            set stays [catch {waitUntil {![tacky muc is_joined -acc $::test::groupcall_int::JULIET -jid $call]} 10000}]
            list [dict get [lindex [events $JULIET <Left>] 0] -reason] \
                [expr {$call in [tacky muc rooms -acc $JULIET]}] $stays
        } -result {{the call has ended} 0 0}

    # == Call invites as messages ==============================================

    # The call rows $acc holds in the room's chat, as {timestamp content}.
    # The room's messages on $acc's wire since setup (its console ring),
    # for a call invite that never became a row: did it come at all?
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

    proc callState {acc} { dict get [lindex [callRows $acc] end 1] state }

    test groupcall-int-invite-rings-and-answers \
        {a started call rings the chat; answering the stored invite joins it} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            set call [startHosted]
            waitUntil {[has $JULIET <Invited>]}
            set inv [lindex [events $JULIET <Invited>] 0]
            tacky groupcall join -acc $JULIET -chat [dict get $inv -chat] \
                -message_id [row_id $JULIET [dict get $inv -chat] [dict get $inv -timestamp]]
            waitUntil {[dict size [peers $JULIET]] == 1}
            waitUntil {[pairLiveWith $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            set sid [pairLiveWith $ROMEO $JULIET]
            waitUntil {[llength [callRows $ROMEO]] == 1}
            list [expr {[dict get $inv -jid] eq $call}] \
                [expr {[dict get $inv -chat] eq "$ROOM?join"}] [dict get $inv -from] \
                [callState $JULIET] [dict get [lindex [callRows $JULIET] 0 1] active] \
                [callState $ROMEO] [llength [events $ROMEO <Invited>]]
        } -result {1 1 romeo@example.local joined 1 joined 0}

    test groupcall-int-invite-declined \
        {declining the stored invite marks it, and leaves the call alone} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            set call [startHosted]
            waitUntil {[has $JULIET <Invited>]}
            set inv [lindex [events $JULIET <Invited>] 0]
            tacky groupcall decline -acc $JULIET -chat [dict get $inv -chat] \
                -id [row_id $JULIET [dict get $inv -chat] [dict get $inv -timestamp]]
            settle 500
            list [callState $JULIET] [dict get [status $ROMEO $call] count] \
                [has $JULIET <Joined>]
        } -result {declined 1 0}

    test groupcall-int-invite-retracted \
        {the caller leaving before anyone came turns the invite into a missed call} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            enterRoom $JULIET
            set call [startHosted]
            waitUntil {[has $JULIET <Invited>]}
            leaveCall $ROMEO $call
            waitUntil {[callState $JULIET] ne "pending"}
            callState $JULIET
        } -result missed

    # == Hosted calls with three, in every order ===============================

    # $acc answers the newest call invite it holds in the chat.
    proc answerInvite {acc} {
        awaitInviteRow $acc
        set ts [lindex [callRows $acc] end 0]
        tacky groupcall join -acc $acc -chat $::test::groupcall_int::ROOM?join -message_id [row_id $acc $::test::groupcall_int::ROOM?join $ts]
    }

    # $acc's newest call row's `live`, once the call's room has answered.
    proc live {acc} {
        waitUntil {[liveNow $acc] ne "?"}
        liveNow $acc
    }

    proc liveNow {acc} {
        set content [lindex [callRows $acc] end 1]
        expr {[dict exists $content live] ? [dict get $content live] : "?"}
    }

    # Everyone in $accs has a live leg to each of the others.
    proc meshLive {accs} {
        foreach acc $accs {
            if {[dict size [peers $acc]] < [llength $accs] - 1} { return 0 }
        }
        allLive $accs
    }

    # Romeo starts; $order says who of juliet and test answers first.
    proc hostedThree {order} {
        variable JULIET
        variable TEST
        variable LIVE_TIMEOUT
        enterRoom $JULIET
        enterRoom $TEST
        set call [startHosted]
        foreach acc $order {
            answerInvite [set $acc]
            waitUntil {[has [set $acc] <Joined>]}
        }
        waitUntil {[meshLive [list $::test::groupcall_int::ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
        return $call
    }

    foreach {name order} {juliet-first {JULIET TEST} test-first {TEST JULIET}} {
        test groupcall-int-hosted-three-$name \
            "three in a hosted call, answered $name: everyone has a live leg to everyone" \
            {*}$common -body [string map [list @ORDER@ $order] {
                variable ROMEO
                variable JULIET
                variable TEST
                set call [hostedThree {@ORDER@}]
                list [dict get [status $ROMEO $call] count] \
                    [lsort [dict keys [legsOf $ROMEO]]] [lsort [dict keys [legsOf $JULIET]]] \
                    [lsort [dict keys [legsOf $TEST]]]
            }] -result [list 3 {juliet@example.local test@example.local} \
                {romeo@example.local test@example.local} {juliet@example.local romeo@example.local}]
    }

    foreach {name first second} {joiners-first JULIET TEST reverse TEST JULIET} {
        test groupcall-int-hosted-three-leave-$name \
            "the two who joined leave ($name): the starter stays, alone, the call still live" \
            {*}$common -body [string map [list @1 $first @2 $second] {
                variable ROMEO
                variable JULIET
                variable TEST
                set call [hostedThree {JULIET TEST}]
                leaveCall $@1 $call
                waitUntil {[dict size [legsOf $ROMEO]] == 1 && [dict size [legsOf $@2]] == 1}
                set two [list [dict get [status $ROMEO $call] count] \
                    [allLive [list $ROMEO $@2]]]
                leaveCall $@2 $call
                waitUntil {[dict size [legsOf $ROMEO]] == 0}
                settle 500
                list {*}$two [dict get [status $ROMEO $call] count] [joined $ROMEO $call] \
                    [live $ROMEO] [live $@1]
            }] -result {2 1 1 1 1 1}
    }

    test groupcall-int-hosted-three-starter-leaves-first \
        {the starter leaving first: the other two keep their leg, and the call stays live} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [hostedThree {JULIET TEST}]
            leaveCall $ROMEO $call
            waitUntil {[dict size [legsOf $JULIET]] == 1 && [dict size [legsOf $TEST]] == 1}
            settle 500
            list [dict keys [legsOf $JULIET]] [allLive [list $JULIET $TEST]] \
                [live $ROMEO] [live $JULIET] [has $JULIET <Left>]
        } -result {test@example.local 1 1 1 0}

    test groupcall-int-hosted-three-all-leave {everyone gone: every row reads over, and starting makes a new call} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [hostedThree {JULIET TEST}]
            foreach acc [list $TEST $ROMEO $JULIET] { leaveCall $acc $call }
            waitUntil {![live $ROMEO] && ![live $JULIET] && ![live $TEST]}
            array unset ::test::groupcall_int::Events $TEST
            tacky groupcall start -acc $TEST -chat $::test::groupcall_int::ROOM
            waitUntil {[has $TEST <Started>]}
            expr {[dict get [lindex [events $TEST <Started>] 0] -jid] ne $call}
        } -result 1

    test groupcall-int-hosted-rejoin {left a call two others are still in: start takes us back into it} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable LIVE_TIMEOUT
            set call [hostedThree {JULIET TEST}]
            leaveCall $JULIET $call
            waitUntil {[dict size [legsOf $ROMEO]] == 1 && [dict size [legsOf $TEST]] == 1}
            settle 500
            set before [live $JULIET]
            array unset ::test::groupcall_int::Events $JULIET
            array unset ::test::groupcall_int::Legs $JULIET,*
            tacky groupcall start -acc $JULIET -chat $::test::groupcall_int::ROOM
            waitUntil {[has $JULIET <Joined>] || [has $JULIET <Left>]}
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            list $before [has $JULIET <Started>] \
                [expr {[dict get [lindex [tacky groupcall list -acc $JULIET] 0] jid] eq $call}] \
                [lsort [dict keys [legsOf $JULIET]]]
        } -result {1 0 1 {romeo@example.local test@example.local}}

    test groupcall-int-hosted-one-drops {one of three losing their connection: the other two go on together} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            set call [hostedThree {JULIET TEST}]
            set sid [dict get [legsOf $ROMEO] test@example.local]
            # Test vanishes without a word: no <left>, no unavailable of its own.
            [tacky client $TEST] disconnect
            waitUntil {![dict exists [legsOf $ROMEO] test@example.local]
                       && ![dict exists [legsOf $JULIET] test@example.local]} 60000
            list [dict keys [legsOf $ROMEO]] [dict keys [legsOf $JULIET]] \
                [allLive [list $ROMEO $JULIET]] [joined $ROMEO $call] [joined $JULIET $call]
        } -result {juliet@example.local romeo@example.local 1 1 1}

    test groupcall-int-hosted-late-third {a third answering once two are live joins the mesh} \
        {*}$common -body {
            patient
            variable ROMEO
            variable JULIET
            variable TEST
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            enterRoom $TEST
            set call [startHosted]
            answerInvite $JULIET
            waitUntil {[meshLive [list $ROMEO $JULIET]]} $LIVE_TIMEOUT
            settle 1000
            answerInvite $TEST
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            list [direction $TEST [dict get [legsOf $TEST] romeo@example.local]] \
                [direction $TEST [dict get [legsOf $TEST] juliet@example.local]]
        } -result {outgoing outgoing}
}
