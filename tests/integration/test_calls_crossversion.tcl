# Calls between this tree and another libtacky release (lane CX,
# 2026-11-21: "calls from 0.9-beta (1.3) to stable (1.2.25) do not work").
# The other side is a separate process on the same rig -- a peer suite run
# from that release's checkout (tests/servers/crossversion.sh starts it, tests/servers/crossversion/peer.tcl) --
# signed in as juliet, accepting every call that rings at her and driven
# over chat lines (cx:call 0|1, cx:quit), telling each of its call events
# back as "cx:ev <Event> <sid> ...". Without CX_PEER in the environment
# (the peer's checkout) every case is skipped.
# Romeo's microphone is a 440 Hz tone (webrtc's null audio module, read when
# the engine starts; the peer's is 1000 Hz), so each side's level of what it
# hears says whether sound arrives, beside the packets.
set ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) 440
set ::env(TACKY_MEDIA_WEBRTC_FAKE_SCREEN) 1
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

testConstraint cxScreen [expr {[server_media_backend] eq "webrtc"}]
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
    variable PeerStats
    array set PeerStats {}
    variable Encryption
    array set Encryption {}
    proc heard {ev} {
        variable Peer
        variable PeerStats
        set body [::test::helpers::msgText [dict getdef $ev -message {}]]
        if {[string match "cx:st *" $body]} {
            set PeerStats([lindex $body 1]) [lrange $body 2 end]
            return
        }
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
        tacky listen -tag cx calls <Encryption> -acc $ROMEO [list apply {{ev} {
            set ::test::cx::Encryption([dict getdef $ev -sid ""]) [dict getdef $ev -encryption ""]
        }}]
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

    test cx-int-camera-then-screen-on-one-video {in a voice call to a peer that takes one video we turn the camera on, then share the screen in its place and end it: the call is said to have no two at once, the peer hears each step on the one video, and the call stays up on both sides until our hang-up (issue #101)} \
        {*}$common -constraints {withServer realMedia crossPeer cxScreen} -body {
        set sid [tacky calls start -acc $ROMEO -to $JULIET]
        waitUntil {"<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid]} 45000
        set r [dict get [tacky calls status -acc $ROMEO -sid $sid] screen_with_camera]
        set ::test::cx::Count {{name sid} { llength [lsearch -all -exact [states Peer $sid] $name] } ::test::cx}
        tacky calls set_video -acc $ROMEO -sid $sid -on 1
        waitUntil {"<Renegotiated>" in [states Peer $sid] && "<VideoTrack>" in [states Peer $sid]}
        tacky calls set_video -acc $ROMEO -sid $sid -on 1 -source screen
        tacky calls set_screen_share -acc $ROMEO -sid $sid -enabled 1
        waitUntil {[apply $::test::cx::Count <ScreenShare> $sid] == 1}
        tacky calls set_video -acc $ROMEO -sid $sid -on 0
        waitUntil {[apply $::test::cx::Count <ScreenShare> $sid] == 2}
        lappend r [apply $::test::cx::Count <Renegotiated> $sid] [apply $::test::cx::Count <VideoTrack> $sid]
        foreach call [tacky calls list -acc $ROMEO] { lappend r [dict get $call state] }
        tacky calls hangup -acc $ROMEO -sid $sid
        waitUntil {"<Ended>" in [states Peer $sid]}
        lappend r [expr {"<Failed>" in [states Mine $sid]}] [expr {"<Failed>" in [states Peer $sid]}] \
            [expr {"<Warning>" in [states Mine $sid]}]
    } -result {0 1 1 active 0 0 0}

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

    # The call's UDP gone for 10 s in the rig's own pod (with_pod.sh: the
    # server, the peer's process and this one in one network namespace;
    # the XMPP streams, TCP, go on): the G06 calls gate's 10 s outage, with
    # the callee in a process of its own over the server. The caller
    # restarts ICE, the callee answers under credentials of its own (not
    # its session-accept's), and both sides are <Active> again, which after
    # an interruption each says only once the other's RTP arrives
    # (calls.tcl MediaCheck): the media flows both ways, romeo's packets
    # counted here too. Never connected and silent.
    testConstraint rigPod [expr {[info exists ::env(RIG_POD)] && ![catch {exec tc qdisc show dev lo}]}]

    proc udpCut {on} {
        if {$on} {
            # Everything to band 1 but UDP, which the filters send to band
            # 4, the one that drops: a priomap of zeros, so no TOS sends a
            # TCP segment there.
            exec tc qdisc add dev lo root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
            exec tc qdisc add dev lo parent 1:4 handle 40: netem loss 100%
            exec tc filter add dev lo parent 1:0 protocol ip u32 match ip protocol 17 0xff flowid 1:4
            exec tc filter add dev lo parent 1:0 protocol ipv6 u32 match ip6 protocol 17 0xff flowid 1:4
        } else {
            catch {exec tc qdisc del dev lo root}
        }
    }
    proc myRx {sid} {
        variable ROMEO
        # -2: the call is gone here.
        if {[catch {tacky calls stats -acc $ROMEO -sid $sid} st]} { return -2 }
        dict getdef $st packets_received -1
    }
    # The ufrags of the peer's transports in what romeo read, in order.
    variable Console {}
    proc peerUfrags {} {
        variable ROMEO
        variable Console
        # `console 1` hands over what came since the last call: kept here.
        lappend Console {*}[[tacky client $ROMEO] conn console 1]
        set out {}
        foreach e $Console {
            if {![string match in* [dict get $e dir]]} continue
            set xml [dict get $e xml]
            if {![string match *urn:xmpp:jingle:transports:ice-udp:1* $xml]} continue
            foreach {- u} [regexp -all -inline {ufrag=['"]([^'"]+)['"]} $xml] { lappend out $u }
        }
        return $out
    }

    test cx-int-voice-comes-back-after-a-udp-outage {the call's UDP gone 10 s with the callee in a process of its own: the caller restarts ICE, the callee answers under new credentials, <Active> again on both sides and media both ways} \
        {*}$common -constraints {withServer realMedia crossPeer rigPod} -body {
        variable Console {}
        wireOn
        set sid [tacky calls start -acc $ROMEO -to $JULIET]
        waitUntil {"<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid]} 45000
        after 2000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        set first [lindex [peerUfrags] 0]
        set mine0 [myRx $sid]
        set ::test::cx::Mine {}
        set ::test::cx::Peer {}
        udpCut 1
        try {
            after 10000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        } finally {
            udpCut 0
        }
        catch {waitUntil {("<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid])
            || "<Failed>" in [states Mine $sid] || "<Failed>" in [states Peer $sid]} 30000}
        after 3000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        set mine1 [myRx $sid]
        set ufrags [peerUfrags]
        set r [list [expr {"<Warning>" in [states Mine $sid]}] \
            [expr {"<Active>" in [states Mine $sid]}] [expr {"<Active>" in [states Peer $sid]}] \
            [expr {"<Failed>" in [states Mine $sid]}] [expr {"<Failed>" in [states Peer $sid]}] \
            [expr {[llength [lsearch -all -inline -not -exact $ufrags $first]] > 0}] \
            [expr {$mine1 > $mine0 + 100}]]
        puts "CXOUTAGE rx $mine0->$mine1 first $first ufrags [lsort -unique $ufrags] mine [states Mine $sid] peer [states Peer $sid]"
        foreach e $::test::cx::Console {
            set xml [dict get $e xml]
            if {[regexp {action=['"]([a-z-]+)['"]} $xml -> a] || [regexp {<(finish|retract|proceed|propose)[ >]} $xml -> a]} {
                set u [lsort -unique [lmap {- x} [regexp -all -inline {ufrag=['"]([^'"]+)['"]} $xml] { set x }]]
                puts "CXWIRE2 [dict get $e ts] [dict get $e dir] $a $u [string range [regexp -inline {<reason>.*?</reason>} $xml] 0 200]"
            }
        }
        catch {tacky calls hangup -acc $ROMEO -sid $sid}
        catch {waitUntil {"<Ended>" in [states Peer $sid] || "<Failed>" in [states Peer $sid]}}
        say cx:dump
        set r
    } -cleanup {
        ::test::cx::udpCut 0
        ::test::cx::cleanup
    } -result {1 1 1 0 0 1 1}

    # Sound both ways after the outage, as a host app's calls gate listens
    # for it (2026-11-30: after PR 64 its peer was said to hear the app
    # again while the app heard nothing): each side's own counters -- the
    # packets it received over two seconds and the loudest level of what it
    # heard, the other's test tone -- romeo's here, the peer's asked for
    # over the chat (cx:stats: a peer from 1.3.0-rc8 on, which has calls
    # stats). The call announces our OMEMO device, so its DTLS
    # fingerprints go sealed both ways, and with noTurn the rig's TURN
    # service is out of reach for the whole call (the gate's server offers
    # none): every path is a host pair.
    #
    # That gate's silence was its microphone's (lane ICE): a PulseAudio
    # pipe source fed as fast as it reads, about a hundred times real time,
    # some 12 000 RTP packets a second each way, which no outage, restart
    # or not, ever brings back. The same rig on a PulseAudio microphone
    # written in real time comes back both ways, as these cases do on the
    # tone.
    proc tcRules {cutAll noTurn} {
        catch {exec tc qdisc del dev lo root}
        if {!$cutAll && !$noTurn} return
        exec tc qdisc add dev lo root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        exec tc qdisc add dev lo parent 1:4 handle 40: netem loss 100%
        if {$cutAll} {
            exec tc filter add dev lo parent 1:0 protocol ip u32 match ip protocol 17 0xff flowid 1:4
            exec tc filter add dev lo parent 1:0 protocol ipv6 u32 match ip6 protocol 17 0xff flowid 1:4
        } elseif {$noTurn} {
            set port $::env(XMPP_TURN_PORT)
            exec tc filter add dev lo parent 1:0 protocol ip u32 match ip protocol 17 0xff \
                match ip dport $port 0xffff flowid 1:4
        }
    }
    proc myStats {sid} {
        variable ROMEO
        if {[catch {tacky calls stats -acc $ROMEO -sid $sid} st]} { return {-2 -1} }
        list [dict getdef $st packets_received -1] [dict getdef $st audio_level_received -1]
    }
    proc peerStats {sid} {
        variable PeerStats
        unset -nocomplain PeerStats($sid)
        say "cx:stats $sid"
        if {[catch {waitUntil {[info exists ::test::cx::PeerStats($sid)]} 10000}]} { return {-3 -1 -1 -} }
        set PeerStats($sid)
    }
    # Over two seconds: {packets-received loudest-level} for romeo, then
    # for the peer.
    proc hearing {sid} {
        set m0 [lindex [myStats $sid] 0]
        set p0 [lindex [peerStats $sid] 0]
        set ml 0; set pl 0
        for {set i 0} {$i < 5} {incr i} {
            after 400 {set ::test::cx::_w 1}; vwait ::test::cx::_w
            set ml [expr {max($ml, [lindex [myStats $sid] 1])}]
            set pl [expr {max($pl, [lindex [peerStats $sid] 1])}]
        }
        set m1 [lindex [myStats $sid] 0]
        set p1 [lindex [peerStats $sid] 0]
        list [expr {$m1 - $m0}] $ml [expr {$p1 - $p0}] $pl
    }
    # 1 where both hear: some 50 packets a second arrived each way, and a
    # level above silence.
    proc bothHear {h} {
        lassign $h mr ml pr pl
        list [expr {$mr > 50}] [expr {$ml > 0}] [expr {$pr > 50}] [expr {$pl > 0}]
    }
    proc outageHeard {noTurn} {
        variable ROMEO
        variable JULIET
        set c [tacky client $ROMEO]
        say cx:hello
        waitUntil {[$c omemo usable $JULIET] && [$c omemo listed_device_id] != 0} 30000
        tcRules 0 $noTurn
        set sid [tacky calls start -acc $ROMEO -to $JULIET]
        waitUntil {"<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid]} 45000
        set sealed [expr {[info exists ::test::cx::Encryption($sid)] && $::test::cx::Encryption($sid) eq "omemo"}]
        after 2000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        set before [hearing $sid]
        set ::test::cx::Mine {}
        set ::test::cx::Peer {}
        tcRules 1 $noTurn
        try {
            after 10000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        } finally {
            tcRules 0 $noTurn
        }
        catch {waitUntil {("<Active>" in [states Mine $sid] && "<Active>" in [states Peer $sid])
            || "<Failed>" in [states Mine $sid] || "<Failed>" in [states Peer $sid]} 35000}
        after 2000 {set ::test::cx::_w 1}; vwait ::test::cx::_w
        set after [hearing $sid]
        puts "CXHEARD noTurn=$noTurn sealed $sealed before $before after $after mine [states Mine $sid] peer [states Peer $sid]"
        catch {tacky calls hangup -acc $ROMEO -sid $sid}
        catch {waitUntil {"<Ended>" in [states Peer $sid] || "<Failed>" in [states Peer $sid]}}
        tcRules 0 0
        list {*}[bothHear $before] $sealed \
            [expr {"<Active>" in [states Mine $sid]}] [expr {"<Active>" in [states Peer $sid]}] \
            [expr {"<Failed>" in [states Mine $sid]}] [expr {"<Failed>" in [states Peer $sid]}] \
            {*}[bothHear $after]
    }

    test cx-int-voice-heard-both-ways-after-a-udp-outage {an OMEMO call's UDP gone 10 s: <Active> again on both sides, and each side hears the other after it -- packets and the other's tone -- as before it} \
        {*}$common -constraints {withServer realMedia crossPeer rigPod} -body {
        outageHeard 0
    } -cleanup {
        ::test::cx::tcRules 0 0
        ::test::cx::cleanup
    } -result {1 1 1 1 1 1 1 0 0 1 1 1 1}

    test cx-int-voice-heard-both-ways-after-a-udp-outage-host-pairs {the same with the rig's TURN out of reach for the whole call: host pairs alone, as on a server that offers no relay} \
        {*}$common -constraints {withServer realMedia crossPeer rigPod turnRig} -body {
        outageHeard 1
    } -cleanup {
        ::test::cx::tcRules 0 0
        ::test::cx::cleanup
    } -result {1 1 1 1 1 1 1 0 0 1 1 1 1}

    test cx-int-quit {the peer is told to go} {*}$common -body {
        tacky presence set -acc $ROMEO -show available -status cx:quit
        say cx:quit
        after 2000
        set _ 1
    } -result 1
}
cleanupTests
