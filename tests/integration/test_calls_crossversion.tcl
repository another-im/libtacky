# Calls between this tree and another libtacky release (lane CX,
# 2026-11-21: "calls from 0.9-beta (1.3) to stable (1.2.25) do not work").
# The other side is a separate process on the same rig -- a peer suite run
# from that release's checkout (tests/servers/crossversion.sh starts it, tests/servers/crossversion/peer.tcl) --
# signed in as juliet, accepting every call that rings at her and driven
# over chat lines (cx:call 0|1, cx:quit), telling each of its call events
# back as "cx:ev <Event> <sid> ...". Without CX_PEER in the environment
# (the peer's checkout) every case is skipped.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

testConstraint crossPeer [expr {[info exists ::env(CX_PEER)] && $::env(CX_PEER) ne ""}]

namespace eval ::test::cx {
    variable ROMEO  romeo@example.local
    variable JULIET juliet@example.local
    variable Mine {}
    variable Peer {}
    variable IncomingSid ""
    variable Announced 0

    proc waitUntil {body {timeout 20000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            after 50 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }
    proc mine {name ev} {
        variable Mine
        variable IncomingSid
        lappend Mine [list [dict getdef $ev -sid ""] $name]
        if {$name eq "<Incoming>"} { set IncomingSid [dict get $ev -sid] }
    }
    proc heard {ev} {
        variable Peer
        set body [::test::helpers::msgText [dict getdef $ev -message {}]]
        if {![string match "cx:ev *" $body]} return
        lappend Peer [list [lindex $body 2] [lindex $body 1]]
    }
    proc states {who sid} {
        set out {}
        foreach e [set [namespace current]::$who] {
            if {[lindex $e 0] eq $sid} { lappend out [lindex $e 1] }
        }
        return $out
    }
    proc say {text} {
        variable ROMEO
        variable JULIET
        [tacky client $ROMEO] message send -chat $JULIET -body $text
    }

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable Mine {}
        variable Peer {}
        server_tacky
        tacky setting set -key calls_from_strangers -value 1
        tacky account add -acc $ROMEO -password romeopass -domain example.local -username romeo
        tacky account enable -acc $ROMEO
        wait_events [list [list conn <State> -acc $ROMEO -state connected]]
        foreach e {<Incoming> <Outgoing> <Ringing> <Active> <Ended> <Failed> <Warning>} {
            tacky listen -tag cx calls $e -acc $ROMEO [list ::test::cx::mine $e]
        }
        tacky listen -tag cx message <New> -acc $ROMEO ::test::cx::heard
        tacky listen -tag cx roster <Subscribe> -acc $ROMEO [list apply {{ev} {
            if {[dict getdef $ev -type ""] eq "subscribe"} {
                catch {tacky roster approve -acc romeo@example.local -jid juliet@example.local}
            }
        }}]
        if {[tacky roster subscription -acc $ROMEO -jid $JULIET] ne "both"} {
            tacky roster subscribe -acc $ROMEO -jid $JULIET
        }
        # The peer online, as this side sees it: its presence, and its caps.
        set c [tacky client $ROMEO]
        waitUntil {[dict size [$c presence resources -jid $JULIET]] > 0} 60000
    }
    proc cleanup {} {
        catch {tacky unlisten cx}
        catch {server_tacky_destroy}
    }

    # The Jingle and JMI elements romeo's session wrote and read since
    # `wire on`, printed for the run's log: what each version says.
    proc wireOn {} {
        variable ROMEO
        [tacky client $ROMEO] conn console_backlog 400
    }
    proc wireDump {label} {
        variable ROMEO
        set c [tacky client $ROMEO]
        foreach e [$c conn console 1] {
            set xml [dict get $e xml]
            if {[string match *<propose* $xml] && [string match "out*" [dict get $e dir]]
                    && [string match *dlts-srtp-verification* $xml]} {
                set ::test::cx::Announced 1
            }
            if {[string match *jingle* $xml]} {
                puts "CXWIRE $label [dict get $e dir] [string range $xml 0 6000]"
            }
        }
        $c conn console 0
    }

    proc call {video} {
        variable ROMEO
        variable JULIET
        wireOn
        set sid [tacky calls start -acc $ROMEO -to $JULIET -video $video]
        if {[catch {waitUntil {"<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid]} 45000} err]} {
            error "$err; mine [states Mine $sid], peer [states Peer $sid]"
        }
        set ringing [expr {"<Ringing>" in [states Mine $sid]}]
        wireDump "video=$video"
        tacky calls hangup -acc $ROMEO -sid $sid
        waitUntil {"<Ended>" in [states Peer $sid]}
        list $ringing [expr {"<Failed>" in [states Mine $sid]}] [expr {"<Failed>" in [states Peer $sid]}]
    }

    set common {-constraints {withServer realMedia crossPeer} -setup ::test::cx::setup -cleanup ::test::cx::cleanup}

    test cx-int-peer-is-callable {the peer's caps say it takes a call, and its chat row does} {*}$common -body {
        set c [tacky client $ROMEO]
        waitUntil {[$c caps callable $JULIET]} 20000
        $c caps callable $JULIET
    } -result 1

    test cx-int-voice {a voice call to the peer rings, connects both ways and ends} {*}$common -body {
        call 0
    } -result {1 0 0}

    # As the app calls a contact it has written to: OMEMO on for the chat
    # (the peer's device list in hand), so the propose announces our device
    # and the peer seals its fingerprint for it.
    test cx-int-voice-omemo {a voice call announcing our OMEMO device} {*}$common -body {
        set c [tacky client $ROMEO]
        # A line to her starts the fetch of her device list, as writing to a
        # contact does; our own device is on our published list by then.
        say cx:hello
        waitUntil {[$c omemo usable $JULIET] && [$c omemo listed_device_id] != 0} 30000
        set ::test::cx::Announced 0
        wireOn
        set r [call 0]
        list {*}$r $::test::cx::Announced
    } -result {1 0 0 1}

    test cx-int-video {a video call to the peer} {*}$common -body {
        call 1
    } -result {1 0 0}

    test cx-int-relay-only {a call with ice_relay_only (Hide my IP) set here} {*}$common \
        -constraints {withServer realMedia crossPeer turnRig} -body {
        tacky setting set -key ice_relay_only -value 1
        call 0
    } -result {1 0 0}

    test cx-int-from-peer {the peer calls us, we accept} {*}$common -body {
        ::test::cx::wireOn
        say "cx:call 0"
        waitUntil {$::test::cx::IncomingSid ne ""}
        set sid $::test::cx::IncomingSid
        tacky calls accept -acc $ROMEO -sid $sid
        waitUntil {"<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid]} 45000
        ::test::cx::wireDump from-peer
        tacky calls hangup -acc $ROMEO -sid $sid
        waitUntil {"<Ended>" in [states Peer $sid]}
        expr {"<Failed>" in [states Mine $sid]}
    } -result 0

    test cx-int-quit {the peer is told to go} {*}$common -body {
        tacky presence set -acc $ROMEO -show available -status cx:quit
        say cx:quit
        after 2000
        set _ 1
    } -result 1
}
cleanupTests
