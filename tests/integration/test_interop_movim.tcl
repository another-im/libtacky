# Live Muji group calls with Movim (XEP-0272 in a group chat), run only by
# tests/interop/movim/run.sh, which starts Movim beside the ejabberd rig and
# signs test@example.local in to it in Chromium (fake camera and microphone)
# and does what this suite asks there (req-N / ack-N files in MOVIM_RUN, as
# tests/interop/dino). Without MOVIM_INTEROP every case skips (`movimRig`).
#
# Movim holds a call in the group chat itself, and libtacky joins such a
# call (it never starts one there): romeo and juliet, on the webrtc backend
# with a 440 Hz tone, Movim's sound being Chromium's fake microphone.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

::tcltest::testConstraint movimRig [expr {[info exists ::env(MOVIM_INTEROP)] && [info exists ::env(MOVIM_RUN)]}]

namespace eval ::test::movim {
    variable HOST example.local
    variable ROMEO  romeo@example.local
    variable JULIET juliet@example.local
    variable MOVIM  test@example.local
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

    # Movim's hands (movim-act.mjs): {status output} of a command.
    proc movim {args} {
        variable Req
        set dir $::env(MOVIM_RUN)
        set n [incr Req]
        set f [open $dir/req-$n.tmp w]; puts $f [join $args " "]; close $f
        file rename -force $dir/req-$n.tmp $dir/req-$n
        set deadline [expr {[clock milliseconds] + 180000}]
        while {![file exists $dir/ack-$n]} {
            if {[clock milliseconds] > $deadline} { error "movim $args: no answer" }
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
        array unset ::test::movim::Events
        array unset ::test::movim::Legs
        array unset ::test::movim::Levels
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
                tacky listen -tag movim groupcall $ev -acc $acc \
                    [list ::test::movim::onGroupcall $acc $ev]
            }
            foreach {ev state} {<Active> active <Ended> ended <Failed> failed} {
                tacky listen -tag movim calls $ev -acc $acc [list ::test::movim::onLeg $acc $state]
            }
        }
    }

    proc cleanup {} {
        catch {tacky unlisten movim}
        server_tacky_destroy
    }

    # A private room of romeo's (members only, real JIDs to all), juliet
    # and Movim's user its members and in it.
    proc privateRoom {} {
        variable ROMEO
        variable JULIET
        variable MOVIM
        set room "movim[clock milliseconds]@conference.example.local"
        tacky muc join -acc $ROMEO -jid $room -nick romeo
        waitUntil {[tacky muc is_joined -acc $ROMEO -jid $room]}
        [tacky client $ROMEO] muc get_config -jid $room \
            -command [list apply {{f} { set ::test::movim::_form $f }}]
        waitUntil {[info exists ::test::movim::_form]}
        set form [::tacky::forms::apply $::test::movim::_form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone muc#roomconfig_persistentroom 1}]
        unset ::test::movim::_form
        [tacky client $ROMEO] muc set_config -jid $room -form $form \
            -command [list apply {{s} { set ::test::movim::_set 1 }}]
        waitUntil {[info exists ::test::movim::_set]}
        unset ::test::movim::_set
        foreach who [list $JULIET $MOVIM] {
            tacky muc affiliation -acc $ROMEO -jid $room -target $who -affiliation member
        }
        settle 1000
        tacky muc join -acc $JULIET -jid $room -nick juliet
        waitUntil {[tacky muc is_joined -acc $JULIET -jid $room]}
        lassign [movim join-room $room movim] rc out
        if {$rc != 0} { error "Movim did not enter $room: $out" }
        return $room
    }

    set common {
        -constraints {withServer && movimRig}
        -setup   { ::test::movim::setup }
        -cleanup { ::test::movim::cleanup }
    }

    test movim-starts-we-join \
        {a call Movim starts in the group chat: romeo joins it, the leg is live and carries sound both ways} \
        {*}$common -body {
            variable ROMEO
            variable MOVIM
            variable LIVE_TIMEOUT
            set room [privateRoom]
            lassign [movim start-call $room] rc out
            if {$rc != 0} { error "Movim did not start: $out" }
            waitUntil {[dict get [tacky groupcall status -acc $ROMEO -jid $room] count] >= 1} 60000
            tacky groupcall join -acc $ROMEO -jid $room -allow_clear 1
            waitUntil {[liveLeg $ROMEO $MOVIM] ne ""} $LIVE_TIMEOUT
            settle 8000
            set ours [expr {[heard $ROMEO $MOVIM] > 0.01}]
            lassign [movim levels 6] rc theirs
            movim shot in-call
            tacky groupcall leave -acc $ROMEO -jid $room
            movim leave-call $room
            list $ours $rc [expr {[lindex $theirs 1] > 0.05}]
        } -result {1 0 1}

    # The owner's ruling of 2026-11-30: Movim announces no OMEMO device, so
    # its leg cannot be encrypted and is refused without the user's yes.
    test movim-leg-refused-without-allow-clear \
        {joining Movim's call without allow_clear: the leg with Movim fails closed, a <Warning> code unsealed names it, nothing went unencrypted} \
        {*}$common -body {
            variable ROMEO
            variable MOVIM
            variable LIVE_TIMEOUT
            set room [privateRoom]
            lassign [movim start-call $room] rc out
            if {$rc != 0} { error "Movim did not start: $out" }
            waitUntil {[dict get [tacky groupcall status -acc $ROMEO -jid $room] count] >= 1} 60000
            tacky groupcall join -acc $ROMEO -jid $room
            waitUntil {[llength [lmap w [events $ROMEO <Warning>] {
                if {[dict getdef $w -code ""] ne "unsealed"} continue; set w}]] > 0} $LIVE_TIMEOUT
            set st [lindex [tacky groupcall get -acc $ROMEO -jid $room] 0]
            set live [liveLeg $ROMEO $MOVIM]
            tacky groupcall leave -acc $ROMEO -jid $room
            movim leave-call $room
            list $live [dict get $st unencrypted]
        } -result {{} 0}

    test movim-three-way \
        {Movim's call with two of ours: a live leg between every pair} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable MOVIM
            variable LIVE_TIMEOUT
            set room [privateRoom]
            lassign [movim start-call $room] rc out
            if {$rc != 0} { error "Movim did not start: $out" }
            waitUntil {[dict get [tacky groupcall status -acc $ROMEO -jid $room] count] >= 1} 60000
            tacky groupcall join -acc $ROMEO -jid $room -allow_clear 1
            waitUntil {[liveLeg $ROMEO $MOVIM] ne ""} $LIVE_TIMEOUT
            tacky groupcall join -acc $JULIET -jid $room -allow_clear 1
            waitUntil {[liveLeg $JULIET $MOVIM] ne "" && [liveLeg $JULIET $ROMEO] ne ""
                       && [liveLeg $ROMEO $JULIET] ne ""} $LIVE_TIMEOUT
            settle 6000
            set r [list [expr {[heard $ROMEO $MOVIM] > 0.01}] [expr {[heard $JULIET $MOVIM] > 0.01}]]
            lassign [movim levels 6] rc theirs
            foreach acc [list $JULIET $ROMEO] { tacky groupcall leave -acc $acc -jid $room }
            movim leave-call $room
            list {*}$r $rc [expr {[lindex $theirs 1] > 0.05}]
        } -result {1 1 0 1}

    cleanupTests
}
namespace delete ::test::movim
