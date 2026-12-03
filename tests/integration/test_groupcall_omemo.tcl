# Muji group calls with OMEMO on a real server: the sealed legs (each leg's
# DTLS fingerprint sealed for the device the participant's <muji/> announced,
# groupcall.tcl "Sealed legs") and the sealed XEP-0482 invites and answers
# ("Sealed invites"), which the unit suite test_groupcall_omemo.tcl holds
# against a fake server only. Here three libtacky accounts with OMEMO of
# their own announce their devices through the room, seal and open each
# other's fingerprints over real Jingle legs, and a call started from a
# one-to-one chat rings inside an OMEMO 2 envelope, the answer going back
# the same way. The wire is read from each sender's console ring.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

namespace eval ::test::groupcall_omemo_int {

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
    variable _audioMuted 0
    ::tcltest::testConstraint omemoBot [expr {[info exists ::env(OMEMO_BOT_LEGACY_JID)] && $::env(OMEMO_BOT_LEGACY_JID) ne ""}]

    # datachannel: no audio device (test_groupcall.tcl's muteAudio).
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
        set out {}
        if {![info exists Events($acc)]} { return $out }
        foreach e $Events($acc) {
            if {[lindex $e 0] eq $event} { lappend out [lindex $e 1] }
        }
        return $out
    }

    proc has {acc event} { expr {[llength [events $acc $event]] > 0} }

    proc dumpEvents {} {
        variable Events
        set out {}
        foreach k [lsort [array names Events]] {
            append out "\n  $k: [lmap e $Events($k) {lindex $e 0}]"
            foreach e $Events($k) {
                if {[lindex $e 0] ni {<PeerLeft> <Warning> <Left>}} continue
                append out "\n    [lindex $e 0] [lindex $e 1]"
            }
        }
        return $out
    }

    # The legs $acc has, peer bare JID -> sid.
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

    # The one live leg $a and $b share, else "".
    proc pairLiveWith {a b} {
        set la [legsOf $a]
        set lb [legsOf $b]
        if {![dict exists $la [jid bare $b]] || ![dict exists $lb [jid bare $a]]} { return "" }
        set sid [dict get $la [jid bare $b]]
        if {[dict get $lb [jid bare $a]] ne $sid} { return "" }
        expr {[legActive $a $sid] && [legActive $b $sid] ? $sid : ""}
    }

    proc meshLive {accs} {
        foreach a $accs {
            foreach b $accs {
                if {$a ne $b && [pairLiveWith $a $b] eq ""} { return 0 }
            }
        }
        return 1
    }

    # $acc's <State> row of the participant whose bare JID is $peer, in
    # $call: {} until there is one.
    proc rowOf {acc call peer} {
        set st [lindex [tacky groupcall get -acc $acc -jid $call] 0]
        if {$st eq ""} { return {} }
        foreach p [dict get $st participants] {
            if {[dict get $p jid] eq [jid bare $peer]} { return $p }
        }
        return {}
    }

    # The row once its leg is live and its verdict is in.
    proc sealedRow {acc call peer} {
        variable LIVE_TIMEOUT
        waitUntil {[dict getdef [rowOf $acc $call $peer] leg ""] eq "active"
                   && [dict getdef [rowOf $acc $call $peer] sas ""] ne ""} $LIVE_TIMEOUT
        rowOf $acc $call $peer
    }

    proc ownDevice {acc} { [tacky client $acc] omemo listed_device_id }

    # What $a's row of $b and $b's row of $a say together: both sealed for
    # each other's announced device, and the same SAS on both sides.
    proc pairVerdict {call a b} {
        set ra [sealedRow $a $call $b]
        set rb [sealedRow $b $call $a]
        list [dict get $ra encryption] [dict get $rb encryption] \
            [expr {[dict get $ra device] == [ownDevice $b]}] \
            [expr {[dict get $rb device] == [ownDevice $a]}] \
            [expr {[dict get $ra sas] eq [dict get $rb sas]}]
    }

    # -- The wire: each sender's console ring ---------------------------------

    proc tapOn {acc} {
        set c [tacky client $acc]
        $c conn console_backlog 0
        $c conn console_backlog 4000
    }

    # Every <message/> $acc wrote since tapOn, as XML text. Reading takes
    # the ring (as server_written_candidates does): once per test.
    proc written {acc} {
        set out {}
        set ring [[tacky client $acc] conn console 1]
        [tacky client $acc] conn console 0
        foreach e $ring {
            if {![string match out* [dict get $e dir]]} continue
            set x [dict get $e xml]
            if {[string match {<message*} [string trimleft $x]]} { lappend out $x }
        }
        return $out
    }

    # The messages $acc wrote to $to's bare JID: for each {sealed clear},
    # sealed 1 for an OMEMO 2 <encrypted/>, clear 1 when anything of a call
    # invite (urn:xmpp:call-invites:0) stands beside it in the clear.
    proc callSignalsTo {acc to} {
        set out {}
        foreach x [written $acc] {
            if {![regexp {\sto=['"]([^'"]+)['"]} $x -> dst]} continue
            if {[jid bare $dst] ne [jid bare $to]} continue
            set sealed [string match {*urn:xmpp:omemo:2*} $x]
            set clear [string match {*urn:xmpp:call-invites:0*} $x]
            if {!$sealed && !$clear} continue
            lappend out [list $sealed $clear]
        }
        return $out
    }

    # -- Setup -------------------------------------------------------------

    proc enterRoom {acc} {
        variable ROOM
        variable NICK
        tacky muc join -acc $acc -jid $ROOM -nick [dict get $NICK $acc]
        waitUntil {[tacky muc is_joined -acc $acc -jid $ROOM]}
    }

    # A room showing every occupant's real JID (a device counts only with
    # the real JID the room gives, groupcall OnPresence).
    proc createRoom {} {
        variable ROMEO
        variable ROOM
        variable RoomSeq
        set ROOM "gco[incr RoomSeq]-[clock milliseconds]@conference.example.local"
        enterRoom $ROMEO
        [tacky client $ROMEO] muc get_config -jid $ROOM \
            -command [list apply {{f} { set ::test::groupcall_omemo_int::_form $f }}] \
            -onerror [list apply {{m} { set ::test::groupcall_omemo_int::_form [list error $m] }}]
        waitUntil {[info exists ::test::groupcall_omemo_int::_form]}
        set form $::test::groupcall_omemo_int::_form
        unset ::test::groupcall_omemo_int::_form
        if {[lindex $form 0] eq "error"} { error "room config: [lindex $form 1]" }
        set form [::tacky::forms::apply $form [list muc#roomconfig_whois anyone]]
        [tacky client $ROMEO] muc set_config -jid $ROOM -form $form \
            -command [list apply {{s} { set ::test::groupcall_omemo_int::_set 1 }}]
        waitUntil {[info exists ::test::groupcall_omemo_int::_set]}
        unset ::test::groupcall_omemo_int::_set
    }

    proc setup {} {
        variable HOST
        variable PASS
        variable Events
        variable Legs
        array unset Events
        array unset Legs
        muteAudio
        server_tacky
        if {[namespace exists ::tacky::media::native]} {
            set ::tacky::media::native::BindAddress 127.0.0.1
        }
        foreach {acc pass} $PASS {
            tacky account add -acc $acc -password $pass \
                -domain $HOST -username [lindex [split $acc @] 0]
            tacky account enable -acc $acc
        }
        wait_events [lmap {acc pass} $PASS {
            list conn <State> -acc $acc -state connected
        }]
        foreach {acc pass} $PASS {
            foreach ev {<Joined> <PeerJoined> <PeerLeft> <Left> <Warning>
                        <Invited> <Started> <StartFailed>} {
                tacky listen -tag gco_int groupcall $ev -acc $acc \
                    [list ::test::groupcall_omemo_int::onGroupcall $acc $ev]
            }
            foreach {ev state} {<Active> active <Ended> ended <Failed> failed} {
                tacky listen -tag gco_int calls $ev -acc $acc \
                    [list ::test::groupcall_omemo_int::onLeg $acc $state]
            }
        }
        # A device is announced in <muji/> only once it is on our published
        # list (groupcall OwnDevice); the list trails the sign-in.
        foreach {acc pass} $PASS {
            waitUntil {[ownDevice $acc] != 0} 30000
        }
        createRoom
    }

    proc cleanup {} {
        catch {tacky unlisten gco_int}
        server_tacky_destroy
        if {[namespace exists ::tacky::media::native]} {
            set ::tacky::media::native::BindAddress ""
        }
        unmuteAudio
    }

    proc startHosted {acc chat} {
        tacky groupcall start -acc $acc -chat $chat
        waitUntil {[has $acc <Started>] || [has $acc <StartFailed>]}
        if {[has $acc <StartFailed>]} {
            error "start failed: [dict get [lindex [events $acc <StartFailed>] 0] -reason]"
        }
        set call [dict get [lindex [events $acc <Started>] 0] -jid]
        waitUntil {[has $acc <Joined>]}
        return $call
    }

    # $acc answers the call invite its <Invited> named.
    proc answer {acc} {
        waitUntil {[has $acc <Invited>]}
        set inv [lindex [events $acc <Invited>] end]
        tacky groupcall join -acc $acc -chat [dict get $inv -chat] \
            -message_id [row_id $acc [dict get $inv -chat] [dict get $inv -timestamp]]
        waitUntil {[has $acc <Joined>]}
        return $inv
    }

    # The state of $acc's stored call invite at $ts in $chat.
    proc stateAt {acc chat ts} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[dict get $m timestamp] == $ts && [dict exists $m content state]} {
                return [dict get $m content state]
            }
        }
        return ""
    }

    set common {
        -constraints {withServer && !wasm && realMedia}
        -setup   { ::test::groupcall_omemo_int::setup }
        -cleanup { ::test::groupcall_omemo_int::cleanup }
    }

    # == Sealed legs ==========================================================

    test groupcall-omemo-int-in-room-leg-sealed \
        {two in a room's own call: the leg's fingerprints are sealed for each other's announced device, same SAS on both sides} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            enterRoom $JULIET
            tacky groupcall join -acc $ROMEO -jid $ROOM
            waitUntil {[has $ROMEO <Joined>]}
            tacky groupcall join -acc $JULIET -jid $ROOM
            pairVerdict $ROOM $ROMEO $JULIET
        } -result {omemo omemo 1 1 1}

    test groupcall-omemo-int-hosted-three-sealed \
        {three in a hosted call: every one of the three legs sealed both ways, each pair agreeing on its SAS} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            enterRoom $TEST
            set call [startHosted $ROMEO $ROOM]
            answer $JULIET
            answer $TEST
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            list [pairVerdict $call $ROMEO $JULIET] [pairVerdict $call $ROMEO $TEST] \
                [pairVerdict $call $JULIET $TEST] \
                [expr {[dict get [rowOf $ROMEO $call $JULIET] sas]
                       ne [dict get [rowOf $ROMEO $call $TEST] sas]}]
        } -result {{omemo omemo 1 1 1} {omemo omemo 1 1 1} {omemo omemo 1 1 1} 1}

    # The late-joiner matrix of 2026-12-03 (lane VT): a participant whose
    # app is out of focus says inactive (XEP-0352). ejabberd's
    # mod_client_state then holds back a newcomer's <muji/> presence, and
    # the newcomer's Jingle session-initiate (an IQ, which flushes nothing)
    # was refused as from someone not in the call, retried for ever. A
    # Muji call now holds the session active from its join to its leave
    # (client HoldActive), as a LiveKit call does.
    test groupcall-omemo-int-in-room-inactive \
        {romeo in the room's own call, his host saying inactive (XEP-0352): the call holds his session active; juliet joins later: the leg goes live, sealed both ways, same SAS} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            enterRoom $JULIET
            tacky groupcall join -acc $ROMEO -jid $ROOM
            waitUntil {[has $ROMEO <Joined>]}
            [tacky client $ROMEO] set_active 0
            settle 3000
            set S [[tacky client $ROMEO] conn Handle]
            set w [::tacky::xmpp::session::csi::IsActive $S]
            tacky groupcall join -acc $JULIET -jid $ROOM
            set v [pairVerdict $ROOM $ROMEO $JULIET]
            [tacky client $ROMEO] set_active 1
            list $w {*}$v
        } -result {1 omemo omemo 1 1 1}

    test groupcall-omemo-int-hosted-third-inactive \
        {romeo and juliet in a hosted call, both hosts saying inactive (XEP-0352); test answers: the mesh of three goes live, every leg sealed} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TEST
            variable ROOM
            variable LIVE_TIMEOUT
            enterRoom $JULIET
            enterRoom $TEST
            set call [startHosted $ROMEO $ROOM]
            answer $JULIET
            waitUntil {[meshLive [list $ROMEO $JULIET]]} $LIVE_TIMEOUT
            foreach a [list $ROMEO $JULIET] { [tacky client $a] set_active 0 }
            settle 3000
            answer $TEST
            waitUntil {[meshLive [list $ROMEO $JULIET $TEST]]} $LIVE_TIMEOUT
            set out [list [pairVerdict $call $ROMEO $TEST] [pairVerdict $call $JULIET $TEST]]
            foreach a [list $ROMEO $JULIET] { [tacky client $a] set_active 1 }
            set out
        } -result {{omemo omemo 1 1 1} {omemo omemo 1 1 1}}

    # == Sealed invites ========================================================

    test groupcall-omemo-int-one-to-one-invite-sealed \
        {a call started from a one-to-one chat rings inside an OMEMO 2 envelope, nothing of the invite in the clear; the answer goes back sealed and the leg is sealed} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            tapOn $ROMEO
            tapOn $JULIET
            set call [startHosted $ROMEO $JULIET]
            set inv [answer $JULIET]
            set verdict [pairVerdict $call $ROMEO $JULIET]
            set out [callSignalsTo $ROMEO $JULIET]
            set back [callSignalsTo $JULIET $ROMEO]
            list [dict get $inv -from] [expr {[dict get $inv -jid] eq $call}] \
                [lsort -unique $out] [lsort -unique $back] $verdict
        } -result {romeo@example.local 1 {{1 0}} {{1 0}} {omemo omemo 1 1 1}}

    test groupcall-omemo-int-retract-sealed \
        {the caller leaving before anyone came: the <retract/> goes sealed too, and the stored invite turns missed} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            tapOn $ROMEO
            set call [startHosted $ROMEO $JULIET]
            waitUntil {[has $JULIET <Invited>]}
            set inv [lindex [events $JULIET <Invited>] end]
            tacky groupcall leave -acc $ROMEO -jid $call
            set chat [dict get $inv -chat]
            set ts [dict get $inv -timestamp]
            waitUntil {[stateAt $JULIET $chat $ts] ne "pending"}
            set out [callSignalsTo $ROMEO $JULIET]
            list [stateAt $JULIET $chat $ts] [llength $out] [lsort -unique $out]
        } -result {missed 2 {{1 0}}}

    # A1.5 (since 1.2.1): a contact whose devices are on the OMEMO 0.3 list
    # alone (the rig's legacy bot, as Dino 0.5 is) cannot read an invite
    # sealed in OMEMO 2: start refuses, and nothing goes in the clear.
    test groupcall-omemo-int-legacy-only-peer-refused \
        {a call started from a chat whose peer has OMEMO 0.3 alone: refused, nothing sent} \
        {*}$common -constraints {withServer && !wasm && realMedia && omemoBot} -body {
            variable ROMEO
            set bot $::env(OMEMO_BOT_LEGACY_JID)
            set c [tacky client $ROMEO]
            set ::test::groupcall_omemo_int::_p 0
            $c omemo prepare_chat -jid $bot -command [list apply {args { set ::test::groupcall_omemo_int::_p 1 }}]
            waitUntil {$::test::groupcall_omemo_int::_p}
            set st [$c omemo chat_state -jid $bot]
            tapOn $ROMEO
            set code [catch {tacky groupcall start -acc $ROMEO -chat $bot} msg opts]
            settle 2000
            list [dict get $st enabled] [dict get $st profiles] $code [dict getdef $opts -errorcode ""] \
                [has $ROMEO <Started>] [callSignalsTo $ROMEO $bot]
        } -result {1 legacy 1 {TACKY GROUPCALL ENCRYPTED} 0 {}}

    cleanupTests
}
namespace delete ::test::groupcall_omemo_int
