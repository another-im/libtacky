# Live Muji group calls with Dino (XEP-0272 + XEP-0482), run only by
# tests/interop/dino/run.sh, which starts Dino 0.5 headless beside the
# ejabberd rig as test@example.local and does what has to be clicked in it
# when this suite asks (a req-N file in DINO_RUN holding a dino-act.py
# command, answered by ack-N: its exit status, then its output). Without
# DINO_INTEROP every case skips (`dinoRig`), so the rigs' runs pass over it.
#
# libtacky is romeo and juliet, on the webrtc backend with a 440 Hz tone for
# a microphone; Dino's microphone is a 660 Hz sine. Sound is checked both
# ways: Dino's in our legs' audio levels (groupcall <AudioLevels>), ours in
# what Dino played (its recorded speaker, dino-act.py tone).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

::tcltest::testConstraint dinoRig [expr {[info exists ::env(DINO_INTEROP)] && [info exists ::env(DINO_RUN)]}]

namespace eval ::test::dino {
    variable HOST example.local
    variable ROMEO  romeo@example.local
    variable JULIET juliet@example.local
    variable DINO   test@example.local
    variable PASS   {romeo@example.local romeopass juliet@example.local julietpass}
    variable Events
    variable Legs
    variable Levels
    variable Req 0
    variable LIVE_TIMEOUT 60000

    variable LIB [expr {[info exists ::env(TACKY_WEBRTC_LIB)] ? $::env(TACKY_WEBRTC_LIB)
        : [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] \
            dist libtackymedia_webrtc.so]}]

    proc waitUntil {body {timeout 30000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} {
                error "waitUntil timeout: $body\nevents: [dumpEvents]"
            }
            settle 100
        }
    }

    proc settle {ms} {
        after $ms [list set [namespace current]::_s 1]
        vwait [namespace current]::_s
    }

    proc onGroupcall {acc event argsL} {
        variable Events
        variable Levels
        if {$event eq "<AudioLevels>"} {
            foreach l [dict get $argsL -levels] {
                set j [dict get $l jid]
                set v [dict get $l level]
                if {![info exists Levels($acc,$j)] || $v > $Levels($acc,$j)} { set Levels($acc,$j) $v }
            }
            return
        }
        lappend Events($acc) [list $event [dict remove $argsL -acc]]
    }

    proc onLeg {acc state argsL} {
        variable Legs
        lappend Legs($acc,[dict get $argsL -sid]) $state
    }

    proc events {acc event} {
        variable Events
        if {![info exists Events($acc)]} { return {} }
        lmap e $Events($acc) { if {[lindex $e 0] ne $event} continue; lindex $e 1 }
    }

    proc has {acc event} { expr {[llength [events $acc $event]] > 0} }

    proc dumpEvents {} {
        variable Events
        set out ""
        foreach k [lsort [array names Events]] {
            append out "\n  $k: [lmap e $Events($k) {lindex $e 0}]"
            foreach e $Events($k) {
                if {[lindex $e 0] in {<PeerLeft> <Warning> <Left> <StartFailed>}} {
                    append out "\n    $e"
                }
            }
        }
        return $out
    }

    # The live leg $acc has with $peer's bare JID, else "".
    proc liveLeg {acc peer} {
        variable Legs
        foreach row [tacky calls list -acc $acc] {
            if {[dict get $row group] eq "" || [dict get $row peer] ne $peer} continue
            set sid [dict get $row sid]
            if {[info exists Legs($acc,$sid)] && "active" in $Legs($acc,$sid)} { return $sid }
        }
        return ""
    }

    # The highest level $acc heard from $peer since the last reset.
    proc heard {acc peer} {
        variable Levels
        expr {[info exists Levels($acc,$peer)] ? $Levels($acc,$peer) : 0}
    }

    # Dino's hands (run.sh's watcher): {status output} of a dino-act.py command.
    proc dino {args} {
        variable Req
        set dir $::env(DINO_RUN)
        set n [incr Req]
        set f [open $dir/req-$n.tmp w]; puts $f [join $args " "]; close $f
        file rename -force $dir/req-$n.tmp $dir/req-$n
        set deadline [expr {[clock milliseconds] + 180000}]
        while {![file exists $dir/ack-$n]} {
            if {[clock milliseconds] > $deadline} { error "dino $args: no answer" }
            settle 200
        }
        set f [open $dir/ack-$n]; set ack [read $f]; close $f
        set lines [split [string trimright $ack \n] \n]
        list [lindex $lines 0] [join [lrange $lines 1 end] \n]
    }

    proc setup {} {
        variable PASS
        variable HOST
        variable LIB
        array unset ::test::dino::Events
        array unset ::test::dino::Legs
        array unset ::test::dino::Levels
        set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
        set ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) 440
        server_tacky -media-backend webrtc -webrtc-lib $LIB
        foreach {acc pass} $PASS {
            tacky account add -acc $acc -password $pass -domain $HOST \
                -username [lindex [split $acc @] 0]
            tacky account enable -acc $acc
        }
        wait_events [lmap {acc pass} $PASS { list conn <State> -acc $acc -state connected }]
        foreach {acc pass} $PASS {
            foreach ev {<Joined> <PeerJoined> <PeerLeft> <Left> <Warning> <Invited>
                        <Started> <StartFailed> <AudioLevels>} {
                tacky listen -tag dino groupcall $ev -acc $acc \
                    [list ::test::dino::onGroupcall $acc $ev]
            }
            foreach {ev state} {<Active> active <Ended> ended <Failed> failed} {
                tacky listen -tag dino calls $ev -acc $acc [list ::test::dino::onLeg $acc $state]
            }
        }
    }

    proc cleanup {} {
        variable PASS
        # A case that failed half way leaves its call: left here, so Dino
        # hears the retract and does not ring on (or keep its phone grey)
        # through the cases after it.
        set left 0
        foreach {acc pass} $PASS {
            if {[catch {tacky groupcall list -acc $acc} calls]} continue
            foreach c $calls {
                if {![dict exists $c jid] || [dict getdef $c kind ""] ne ""} continue
                if {![catch {tacky groupcall leave -acc $acc -jid [dict get $c jid]}]} { incr left }
            }
        }
        if {$left} { settle 3000 }
        catch {tacky unlisten dino}
        server_tacky_destroy
    }

    # Dino seals its legs' DTLS fingerprints with OMEMO 0.3 for the device
    # our <muji/> announces, and sends them in the clear when it has no
    # session with it ("Error while OMEMO-encrypting call keys"), which our
    # side refuses unless the user allowed an unencrypted call (allow_clear).
    # Each test's accounts are new devices, so every test is a first call;
    # an OMEMO message from each of ours first gives Dino the sessions.
    proc warmUp {} {
        variable PASS
        foreach {acc pass} $PASS {
            set ::test::dino::_p 0
            [tacky client $acc] omemo prepare_chat -jid $::test::dino::DINO \
                -command [list apply {args { set ::test::dino::_p 1 }}]
            waitUntil {$::test::dino::_p}
            tacky message send -acc $acc -chat $::test::dino::DINO -body "hello from [lindex [split $acc @] 0]"
        }
        settle 5000
    }

    # Dino's own call: a private room (members only, real JIDs to all,
    # Dino's condition for group calls) that romeo makes, Dino and juliet
    # its members; Dino takes romeo's invitation and starts an audio call
    # there, its XEP-0482 invite in the room.
    proc dinoRoomCall {} {
        variable ROMEO
        variable JULIET
        variable DINO
        set room "dino[clock milliseconds]@conference.example.local"
        tacky muc join -acc $ROMEO -jid $room -nick romeo
        waitUntil {[tacky muc is_joined -acc $ROMEO -jid $room]}
        [tacky client $ROMEO] muc get_config -jid $room \
            -command [list apply {{f} { set ::test::dino::_form $f }}]
        waitUntil {[info exists ::test::dino::_form]}
        set form [::tacky::forms::apply $::test::dino::_form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone muc#roomconfig_persistentroom 1}]
        unset ::test::dino::_form
        [tacky client $ROMEO] muc set_config -jid $room -form $form \
            -command [list apply {{s} { set ::test::dino::_set 1 }}]
        waitUntil {[info exists ::test::dino::_set]}
        unset ::test::dino::_set
        foreach who [list $JULIET $DINO] {
            tacky muc affiliation -acc $ROMEO -jid $room -target $who -affiliation member
        }
        settle 1000
        tacky muc join -acc $JULIET -jid $room -nick juliet
        waitUntil {[tacky muc is_joined -acc $JULIET -jid $room]}
        tacky muc direct_invite -acc $ROMEO -jid $room -to $DINO
        lassign [dino notify "accept|join" 60] rc out
        if {$rc != 0} { error "Dino took no invitation: $out" }
        # Accept opens Dino's Join Channel dialog on the room, its Join
        # 431 px right of Cancel (OCR reads the title's "Join", not the
        # blue button's).
        lassign [dino click "^Cancel$" 30 431 0] rc out
        if {$rc != 0} { error "no Join in Dino's dialog: $out" }
        waitUntil {[llength [tacky muc occupants -acc $ROMEO -jid $room]] >= 3} 60000
        settle 3000
        # Dino's phone in a private room's header, 263 px from the right
        # edge of its 1280x800 window, then the popover's audio call.
        # The phone stays grey until Dino has the room's features: tried
        # again a few times on a loaded machine.
        for {set i 0} {$i < 5} {incr i} {
            lassign [dino click-at 1017 27] rc out
            lassign [dino click "^Audio" 10] rc out
            if {$rc == 0} break
            settle 3000
        }
        if {$rc != 0} { error "no audio call in Dino's menu: $out" }
    }

    # Romeo starts a call from his chat with Dino; Dino answers its ring.
    proc dinoAnswers {args} {
        variable ROMEO
        variable DINO
        variable LIVE_TIMEOUT
        tacky groupcall start -acc $ROMEO -chat $DINO {*}$args
        waitUntil {[has $ROMEO <Started>] || [has $ROMEO <StartFailed>]}
        if {[has $ROMEO <StartFailed>]} { error "start failed: [events $ROMEO <StartFailed>]" }
        set call [dict get [lindex [events $ROMEO <Started>] 0] -jid]
        waitUntil {[has $ROMEO <Joined>]}
        lassign [dino accept-call 90] rc out
        if {$rc != 0} { error "Dino did not answer: $out" }
        waitUntil {[liveLeg $ROMEO $DINO] ne ""} $LIVE_TIMEOUT
        return $call
    }

    set common {
        -constraints {withServer && dinoRig}
        -setup   { ::test::dino::setup }
        -cleanup { ::test::dino::cleanup }
    }

    # A1.5 as it stands: Dino's devices are on the OMEMO 0.3 list alone,
    # and a call invite goes inside an OMEMO 2 envelope or not at all.
    test dino-omemo-chat-refuses-the-invite \
        {in a chat with Dino whose OMEMO is on, start refuses: Dino has OMEMO 0.3 alone} \
        {*}$common -body {
            variable ROMEO
            variable DINO
            set c [tacky client $ROMEO]
            set ::test::dino::_p 0
            $c omemo prepare_chat -jid $DINO -command [list apply {args { set ::test::dino::_p 1 }}]
            waitUntil {$::test::dino::_p}
            set state [$c omemo chat_state -jid $DINO]
            # Refused at once, or (Dino's OMEMO 2 lists still being asked
            # for) the invite withheld with a <Warning> once they are in.
            set code [catch {tacky groupcall start -acc $ROMEO -chat $DINO} msg opts]
            if {!$code} {
                waitUntil {[has $ROMEO <Joined>]}
                waitUntil {[llength [lmap w [events $ROMEO <Warning>] {
                    if {![string match "*cannot receive an encrypted call invite*" [dict get $w -reason]]} continue
                    set w}]] > 0}
                tacky groupcall leave -acc $ROMEO -jid [dict get [lindex [events $ROMEO <Started>] 0] -jid]
                waitUntil {[has $ROMEO <Left>]}
            }
            list [dict get $state enabled] [dict get $state profiles] \
                [expr {$code ? [dict getdef $opts -errorcode ""] : "withheld"}]
        } -match regexp -result {^1 legacy ({TACKY GROUPCALL ENCRYPTED}|withheld)$}

    test dino-joins-our-call \
        {a call started here in the clear: Dino rings, answers, and the leg carries sound both ways} \
        {*}$common -body {
            ::test::dino::warmUp
            variable ROMEO
            variable DINO
            tacky omemo set_enabled -acc $ROMEO -jid $DINO -value 0
            set call [dinoAnswers]
            # Sound: Dino's 660 Hz in our levels, our 440 Hz at Dino's speaker.
            settle 8000
            set ours [expr {[heard $ROMEO $DINO] > 0.05}]
            lassign [dino tone 440 6] rc theirs
            set row {}
            foreach p [dict get [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0] participants] {
                if {[dict get $p jid] eq $DINO} { set row $p }
            }
            tacky groupcall leave -acc $ROMEO -jid $call
            waitUntil {[has $ROMEO <Left>]}
            list $ours $rc [lindex $theirs 0] [dict getdef $row encryption ""]
        } -result {1 0 tone omemo}

    test dino-three-way \
        {Dino and two of ours in one call: a live leg between every pair, Dino's sound at both of ours} \
        {*}$common -body {
            ::test::dino::warmUp
            variable ROMEO
            variable JULIET
            variable DINO
            variable LIVE_TIMEOUT
            tacky omemo set_enabled -acc $ROMEO -jid $DINO -value 0
            tacky omemo set_enabled -acc $ROMEO -jid $JULIET -value 0
            set call [dinoAnswers]
            tacky groupcall invite -acc $ROMEO -jid $call -to $JULIET
            waitUntil {[has $JULIET <Invited>]}
            set inv [lindex [events $JULIET <Invited>] end]
            tacky groupcall join -acc $JULIET -chat [dict get $inv -chat] \
                -message_id [row_id $JULIET [dict get $inv -chat] [dict get $inv -timestamp]]
            waitUntil {[liveLeg $JULIET $DINO] ne "" && [liveLeg $JULIET $ROMEO] ne ""
                       && [liveLeg $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            settle 8000
            set r [list [expr {[heard $ROMEO $DINO] > 0.05}] [expr {[heard $JULIET $DINO] > 0.05}] \
                [expr {[heard $ROMEO $JULIET] > 0.05}]]
            lassign [dino tone 440 6] rc theirs
            foreach acc [list $JULIET $ROMEO] { tacky groupcall leave -acc $acc -jid $call }
            list {*}$r $rc [lindex $theirs 0]
        } -result {1 1 1 0 tone}

    # Dino's own call: a private room (members only, real JIDs to all,
    # Dino's condition for group calls) that romeo makes, Dino and juliet
    # its members; Dino takes romeo's invitation, starts an audio call
    # there, and both of ours answer its XEP-0482 invite in the room.
    test dino-starts-in-a-room \
        {a group call Dino starts in a private room: both of ours join from its invite, legs live with Dino and between them, Dino's sound at both} \
        {*}$common -body {
            ::test::dino::warmUp
            variable ROMEO
            variable JULIET
            variable DINO
            variable LIVE_TIMEOUT
            ::test::dino::dinoRoomCall
            foreach acc [list $ROMEO $JULIET] {
                waitUntil {[has $acc <Invited>]} 60000
                set inv [lindex [events $acc <Invited>] end]
                tacky groupcall join -acc $acc -chat [dict get $inv -chat] \
                    -message_id [row_id $acc [dict get $inv -chat] [dict get $inv -timestamp]]
            }
            waitUntil {[liveLeg $ROMEO $DINO] ne "" && [liveLeg $JULIET $DINO] ne ""
                       && [liveLeg $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            settle 8000
            set r [list [expr {[heard $ROMEO $DINO] > 0.05}] [expr {[heard $JULIET $DINO] > 0.05}]]
            lassign [dino tone 440 6] rc theirs
            set call [dict get [lindex [events $ROMEO <Invited>] end] -jid]
            foreach acc [list $JULIET $ROMEO] { tacky groupcall leave -acc $acc -jid $call }
            list {*}$r $rc [lindex $theirs 0]
        } -result {1 1 0 tone}

    # The owner's ruling of 2026-11-30: a first call with Dino (no OMEMO
    # session between Dino and our new device) fails closed by default,
    # and goes through unencrypted only with allow_clear, said so.
    test dino-first-call-fails-closed-by-default \
        {a first call with Dino, invite in the clear by the chat's choice: Dino answers with its fingerprint unsealed, the leg fails closed, nothing reads unencrypted} \
        {*}$common -body {
            variable ROMEO
            variable DINO
            variable LIVE_TIMEOUT
            tacky omemo set_enabled -acc $ROMEO -jid $DINO -value 0
            tacky groupcall start -acc $ROMEO -chat $DINO
            waitUntil {[has $ROMEO <Joined>]}
            set call [dict get [lindex [events $ROMEO <Started>] 0] -jid]
            lassign [dino accept-call 90] rc out
            if {$rc != 0} { error "Dino did not answer: $out" }
            waitUntil {[llength [lmap e [events $ROMEO <PeerLeft>] {
                if {![string match *unsealed* [dict get $e -reason]]} continue; set e}]] > 0} $LIVE_TIMEOUT
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0]
            tacky groupcall leave -acc $ROMEO -jid $call
            list [liveLeg $ROMEO $DINO] [dict getdef $st unencrypted 0]
        } -result {{} 0}

    test dino-first-call-with-allow-clear \
        {a first call with Dino started with allow_clear (the user said yes): the invite goes in the clear to Dino's OMEMO 0.3 chat, Dino's unsealed leg is taken, the row reads clear, the call unencrypted, sound both ways} \
        {*}$common -body {
            variable ROMEO
            variable DINO
            set call [dinoAnswers -allow_clear 1]
            settle 8000
            set ours [expr {[heard $ROMEO $DINO] > 0.05}]
            lassign [dino tone 440 6] rc theirs
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0]
            set row {}
            foreach p [dict get $st participants] { if {[dict get $p jid] eq $DINO} { set row $p } }
            set warned [llength [lmap w [events $ROMEO <Warning>] {
                if {[dict getdef $w -code ""] ne "unencrypted"} continue; set w}]]
            tacky groupcall leave -acc $ROMEO -jid $call
            list $ours $rc [lindex $theirs 0] [dict getdef $row encryption ""] \
                [dict get $st unencrypted] [expr {$warned > 0}]
        } -result {1 0 tone clear 1 1}

    # Dino's own call in a room, a first call too (no warmUp): we join
    # after Dino, so ours dials Dino, our initiate's sealed fingerprint
    # gives Dino its OMEMO session with us, and Dino's accept comes sealed:
    # the leg is encrypted, nothing asked.
    test dino-room-call-first-time-sealed \
        {Dino's call in a private room joined by a new device of ours: our leg to Dino goes omemo both ways, no <Warning> unsealed, nothing unencrypted} \
        {*}$common -body {
            variable ROMEO
            variable DINO
            variable LIVE_TIMEOUT
            ::test::dino::dinoRoomCall
            waitUntil {[has $ROMEO <Invited>]} 60000
            set inv [lindex [events $ROMEO <Invited>] end]
            set call [dict get $inv -jid]
            tacky groupcall join -acc $ROMEO -chat [dict get $inv -chat] \
                -message_id [row_id $ROMEO [dict get $inv -chat] [dict get $inv -timestamp]]
            waitUntil {[liveLeg $ROMEO $DINO] ne ""} $LIVE_TIMEOUT
            settle 3000
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0]
            set row {}
            foreach p [dict get $st participants] { if {[dict get $p jid] eq $DINO} { set row $p } }
            set asked [llength [lmap w [events $ROMEO <Warning>] {
                if {[dict getdef $w -code ""] ne "unsealed"} continue; set w}]]
            tacky groupcall leave -acc $ROMEO -jid $call
            list [dict getdef $row encryption ""] $asked [dict get $st unencrypted]
        } -result {omemo 0 0}

    # A first call where Dino dials us (it answers our call): its leg comes
    # with the fingerprint unsealed and is refused with a <Warning> code
    # unsealed naming Dino's nick. Dino 0.5 then leaves the call (we were
    # its only leg), so a yes given in the call (join -allow_clear 1) finds
    # nobody to dial again: a host asking after the fact should start the
    # call again with allow_clear (dino-first-call-with-allow-clear).
    test dino-unsealed-asks-and-dino-leaves \
        {Dino answers a first call and its leg is refused with a <Warning> code unsealed naming its nick; Dino leaves the call, and join -allow_clear 1 in the call then dials nobody} \
        {*}$common -body {
            variable ROMEO
            variable DINO
            variable LIVE_TIMEOUT
            tacky omemo set_enabled -acc $ROMEO -jid $DINO -value 0
            tacky groupcall start -acc $ROMEO -chat $DINO
            waitUntil {[has $ROMEO <Joined>]}
            set call [dict get [lindex [events $ROMEO <Started>] 0] -jid]
            lassign [dino accept-call 90] rc out
            if {$rc != 0} { error "Dino did not answer: $out" }
            waitUntil {[llength [lmap w [events $ROMEO <Warning>] {
                if {[dict getdef $w -code ""] ne "unsealed"} continue; set w}]] > 0} $LIVE_TIMEOUT
            set w [lindex [lmap w [events $ROMEO <Warning>] {
                if {[dict getdef $w -code ""] ne "unsealed"} continue; set w}] 0]
            set nick [dict get $w -nick]
            waitUntil {[llength [lmap e [events $ROMEO <PeerLeft>] {
                if {[dict get $e -nick] ne $nick || [dict get $e -reason] ne "left the call"} continue
                set e}]] > 0} $LIVE_TIMEOUT
            set err [catch {tacky groupcall join -acc $ROMEO -jid $call -allow_clear 1}]
            settle 5000
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $call] 0]
            tacky groupcall leave -acc $ROMEO -jid $call
            list [expr {$nick ne ""}] $err [liveLeg $ROMEO $DINO] [dict get $st unencrypted]
        } -result {1 0 {} 0}

    cleanupTests
}
namespace delete ::test::dino
