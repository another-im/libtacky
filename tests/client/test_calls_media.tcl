# Unit tests for the media half of tacky_calls: the backend's events, the SDP
# that goes out on them, and teardown. Runs against tacky::mockrtc, so no
# peer connection or audio device is involved.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set media_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set MEDIA_PEER peer@example.com/phone

# libdatachannel hands us an offer carrying header extensions and
# transport-cc feedback that rtc-ma does not honour on the wire.
set MEDIA_OFFER_SDP "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid\r\na=extmap-allow-mixed\r\na=rtcp-fb:111 transport-cc\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

mockrtc::install

# -- Helpers --

# The pc behind a call: the tacky::media handle, which is also the id the
# binding is called with and its events carry.
proc media_pc {sid} {
    return [dict get [dict get [calls_state] $sid] pc]
}

# One option of a recorded binding call (its pc and any track first, then
# -option value pairs).
proc media_opt {call opt} {
    return [lindex $call [lsearch -exact $call $opt]+1]
}

# The last volume backend set for one side of the call's audio.
proc media_volume {kind} {
    set v ""
    foreach call [mockrtc::calls set-audio-volume] {
        if {[media_opt $call -kind] eq $kind} { set v [media_opt $call -volume] }
    }
    return $v
}

proc media_volumes {} {
    list [media_volume capture] [media_volume playback]
}

proc media_session_initiate {sid from} {
    j iq -type set -from $from -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid {
            j content -creator initiator -name audio -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    j payload-type -id 0 -name PCMU -clockrate 8000
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                        -hash sha-256 -setup actpass -body AA:BB
                }
            }
        }
    }
}

proc media_transport_info {sid from} {
    j iq -type set -from $from -to user@test.example.com -id ti1 {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {
                    j candidate -foundation 7 -component 1 -protocol udp \
                        -priority 2122260223 -ip 192.0.2.7 -port 7777 -type host
                }
            }
        }
    }
}

proc media_session_accept {sid from} {
    j iq -type set -from $from -to user@test.example.com -id sa1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid {
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag def -pwd defdefdefdef {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                        -hash sha-256 -setup active -body CC:DD
                }
            }
        }
    }
}

proc media_error_condition {stanza} {
    return [xsearch $stanza error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
}

# Answer the XEP-0215 request the module makes before standing up a pc.
proc media_answer_extdisco {} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"} {
            set id [xsearch $w -get @id]
        }
    }
    if {$id eq ""} { error "no extdisco request was written" }
    c.conn feed [j iq -type result -from test.example.com \
        -to user@test.example.com -id $id {
        j services -ns urn:xmpp:extdisco:2
    }]
}

# Caller with a live pc: propose, peer proceeds, ICE servers come back.
proc media_caller {} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
    media_answer_extdisco
    c.conn clear
    return $sid
}

# Callee with a live pc: peer proposes, we accept, their offer lands.
proc media_callee {sid} {
    c.conn feed [calls_jmi_in propose $sid $::MEDIA_PEER]
    c.calls accept -sid $sid
    c.conn feed [media_session_initiate $sid $::MEDIA_PEER]
    media_answer_extdisco
    c.conn clear
}

proc media_jingle_sent {} {
    return [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
}

# -- ICE servers --

test media-ice-server-ipv6-host-bracketed {an IPv6 extdisco host is bracketed in its URL} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        set id [xsearch [calls_last_written] -get @id]
        c.conn feed [j iq -type result -from test.example.com \
            -to user@test.example.com -id $id {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -transport udp -host 2001:db8::1 -port 3478
                j service -type turn -transport udp -host 2001:db8::1 -port 3478 \
                    -username u -password p
            }
        }]
        media_opt [lindex [mockrtc::calls create-peer] 0] -ice-servers
    } -result {{stun:[2001:db8::1]:3478} {turn:u:p@[2001:db8::1]:3478?transport=udp}}

test media-ice-server-credentials-are-utf-8 {a TURN username or password outside ASCII is percent-encoded as its UTF-8 bytes} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        set id [xsearch [calls_last_written] -get @id]
        c.conn feed [j iq -type result -from test.example.com \
            -to user@test.example.com -id $id {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type turn -host turn.example.com \
                    -port 3478 -username "\u00e9t\u00e9" -password "\u20ac"
            }
        }]
        media_opt [lindex [mockrtc::calls create-peer] 0] -ice-servers
    } -result {turn:%C3%A9t%C3%A9:%E2%82%AC@turn.example.com:3478}

test media-ice-server-with-a-bad-port-transport-or-host-is-left-out {a service whose port, transport or host would reshape the URL is dropped, the others kept} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        set id [xsearch [calls_last_written] -get @id]
        c.conn feed [j iq -type result -from test.example.com \
            -to user@test.example.com -id $id {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -host stun.example.com -port "3478/evil"
                j service -type turn -host turn.example.com -port 3478 -transport "udp&x=1"
                j service -type turn -host "evil.example/x?" -port 3478
                j service -type stun -host stun.example.com -port 70000
                j service -type stun -host stun.example.com -port 3478
            }
        }]
        media_opt [lindex [mockrtc::calls create-peer] 0] -ice-servers
    } -result {stun:stun.example.com:3478}

test media-ice-server-url-past-its-bound-is-left-out {a service whose URL would pass 1024 bytes (a TURN password of 1100) is dropped, as libdatachannel's URL regex recurses with the length; the others kept} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        set id [xsearch [calls_last_written] -get @id]
        c.conn feed [j iq -type result -from test.example.com \
            -to user@test.example.com -id $id {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type turn -host turn.example.com -port 3478 -username u -password [string repeat p 1100]
                j service -type stun -host stun.example.com -port 3478
            }
        }]
        media_opt [lindex [mockrtc::calls create-peer] 0] -ice-servers
    } -result {stun:stun.example.com:3478}

# Audit S10: a backend refusing the pc (an ICE URL it cannot parse, say)
# fails the call at once, with <Failed> and a terminate, on either side,
# rather than leave it to the setup timer a minute on.
test media-pc-refused-fails-the-caller-at-once {a createPeer the backend refuses after the proceed fails the call with <Failed> and leaves no call} \
    {*}$media_env -body {
        mockrtc::fail create-peer "bad ICE server URL"
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        media_answer_extdisco
        set failed [lsearch -inline -index 0 [calls_events] <Failed>]
        string map [list $sid SID] [list [lindex $failed 0] [dict get [lrange $failed 1 end] -sid] \
            [regexp {media setup failed: bad ICE server URL} [dict get [lrange $failed 1 end] -reason]] \
            [dict exists [calls_state] $sid] \
            [xsearch [media_jingle_sent] -get @action]]
    } -result {<Failed> SID 1 0 session-terminate}

test media-pc-refused-fails-the-callee-at-once {a createPeer the backend refuses after the initiate fails the call with <Failed> and leaves no call} \
    {*}$media_env -body {
        mockrtc::fail create-peer "bad ICE server URL"
        c.conn feed [calls_jmi_in propose tk-s10 $::MEDIA_PEER]
        c.calls accept -sid tk-s10
        c.conn feed [media_session_initiate tk-s10 $::MEDIA_PEER]
        media_answer_extdisco
        set failed [lsearch -inline -index 0 [calls_events] <Failed>]
        list [lindex $failed 0] [dict exists [calls_state] tk-s10]
    } -result {<Failed> 0}

# -- Offer and answer --

test media-offer-becomes-session-initiate {a local offer ships as session-initiate} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        set jingle [media_jingle_sent]
        string map [list $sid SID] [list \
            [xsearch $jingle -get @action] \
            [xsearch $jingle -get @sid] \
            [xsearch $jingle -get @initiator] \
            [xsearch $jingle content description \
                -ns urn:xmpp:jingle:apps:rtp:1 -get @media]]
    } -result {session-initiate SID user@test.example.com/res audio}

test media-offer-strips-unhonoured-attrs {extmap and transport-cc never reach the peer} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        set desc [xsearch [media_jingle_sent] content description \
            -ns urn:xmpp:jingle:apps:rtp:1 -get node]
        list \
            [llength [xsearch $desc rtp-hdrext -gather node]] \
            [llength [xsearch $desc rtcp-fb -gather node]] \
            [llength [xsearch $desc payload-type -gather node]]
    } -result {0 0 1}

test media-answer-becomes-session-accept {a local answer ships as session-accept} \
    {*}$media_env -body {
        media_callee tk-m1
        mockrtc::fire [media_pc tk-m1] localDescription sdp $::MEDIA_OFFER_SDP sdpType answer
        set jingle [media_jingle_sent]
        list \
            [xsearch $jingle -get @action] \
            [xsearch $jingle -get @sid] \
            [xsearch $jingle -get @responder] \
            [xsearch $jingle -get @initiator]
    } -result {session-accept tk-m1 user@test.example.com/res {}}

# -- Trickled candidates --

test media-candidate-trickles-as-transport-info {a local candidate goes out as transport-info} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] iceCandidate \
            candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" mid ""
        set jingle [media_jingle_sent]
        set cand [xsearch $jingle content transport candidate -get node]
        string map [list $sid SID] [list \
            [xsearch $jingle -get @action] \
            [xsearch $jingle -get @sid] \
            [xsearch $jingle -get @initiator] \
            [xsearch $jingle content -get @name] \
            [xsearch $cand -get @ip] \
            [xsearch $cand -get @port] \
            [xsearch $cand -get @type]]
    } -result {transport-info SID user@test.example.com/res audio 192.0.2.1 54321 host}

test media-candidate-uses-responder-attr {the callee stamps responder, not initiator} \
    {*}$media_env -body {
        media_callee tk-m2
        mockrtc::fire [media_pc tk-m2] iceCandidate \
            candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" mid audio
        set jingle [media_jingle_sent]
        list \
            [xsearch $jingle -get @responder] \
            [xsearch $jingle -get @initiator]
    } -result {user@test.example.com/res {}}

# RTCP's own component (a backend under rtcp_mux_policy negotiate gathers
# it until the answer says the peer multiplexes): the caller holds those
# candidates until the session-accept and sends them only to a peer that
# does not multiplex (interop #9 C36). The result: the ports that went out
# in transport-infos before the accept, after it, and after one more RTCP
# candidate came.
proc media_rtcp_candidates {mux} {
    set sid [media_caller]
    set pc [media_pc $sid]
    mockrtc::fire $pc iceCandidate \
        candidate "candidate:1 1 udp 2122260223 192.0.2.1 5000 typ host" mid audio
    mockrtc::fire $pc iceCandidate \
        candidate "candidate:1 2 udp 2122260222 192.0.2.1 5001 typ host" mid audio
    set before [media_sent_ports]
    c.conn clear
    set accept [media_session_accept $sid $::MEDIA_PEER]
    if {$mux} {
        set accept [xmod_rtcp_mux $accept]
    }
    c.conn feed $accept
    set after [media_sent_ports]
    c.conn clear
    mockrtc::fire $pc iceCandidate \
        candidate "candidate:2 2 udp 1686052606 198.51.100.1 6001 typ srflx raddr 192.0.2.1 rport 5001" mid audio
    list $before $after [media_sent_ports]
}

# The candidate ports of every transport-info written since the last clear.
proc media_sent_ports {} {
    set out {}
    foreach w [c.conn get_written] {
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle eq "" || [xsearch $jingle -get @action] ne "transport-info"} continue
        lappend out {*}[xsearch $jingle content transport candidate -gather @port]
    }
    return $out
}

# The session-accept with <rtcp-mux/> in its description.
proc xmod_rtcp_mux {iq} {
    set jingle [lindex [dict get $iq children] 0]
    set content [lindex [dict get $jingle children] 0]
    set kids [dict get $content children]
    set desc [lindex $kids 0]
    dict lappend desc children [j rtcp-mux -ns urn:xmpp:jingle:apps:rtp:1]
    lset kids 0 $desc
    dict set content children $kids
    dict set jingle children [list $content]
    dict set iq children [list $jingle]
    return $iq
}

test media-rtcp-candidates-go-to-a-peer-that-does-not-mux {the caller's RTCP candidates wait for the accept and go out when it has no rtcp-mux} \
    {*}$media_env -body {
        media_rtcp_candidates 0
    } -result {5000 5001 6001}

test media-rtcp-candidates-dropped-for-a-peer-that-muxes {the caller's RTCP candidates are never sent to a peer whose accept multiplexes} \
    {*}$media_env -body {
        media_rtcp_candidates 1
    } -result {5000 {} {}}

test media-candidate-unusable-is-not-sent {a candidate we cannot parse is dropped} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] iceCandidate candidate "candidate:1 1 udp" mid ""
        c.conn get_written
    } -result {}

# -- Connection state --

test media-connected-emits-active {a connected pc surfaces as <Active>} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] connectionState state connected
        set ev [lindex [calls_events] end]
        string map [list $sid SID] [list \
            [lrange $ev 0 2] [string is entier -strict [dict get [lrange $ev 1 end] -since]] \
            [dict get [dict get [calls_state] $sid] state]]
    } -result {{<Active> -sid SID} 1 active}

test media-list-active {a connected call is the one live state only media can reach} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] connectionState state connected
        dict get [lindex [c.calls list] 0] state
    } -result active

test media-list-peer-stays-bare {the full JID proceed latched does not leak into the list} \
    {*}$media_env -body {
        set sid [media_caller]
        list [dict get [dict get [calls_state] $sid] peer] \
            [dict get [lindex [c.calls list] 0] peer]
    } -result {peer@example.com/phone peer@example.com}

test media-failed-emits-failed {a failed pc surfaces as <Failed> and forgets the call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] connectionState state failed
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Failed> -sid SID -outcome failed -direction out -duration_ms 0 -video 0 -reason {media path failed (ICE/DTLS)}} 0}

# The JMI <finish/> is not enough for a peer that ends a session only on
# session-terminate: another.im's Android app kept such a call up with
# its video frozen (2026-10-17).
test media-failed-terminates {a failed pc tells the peer with session-terminate connectivity-error} \
    {*}$media_env -body {
        set sid [media_caller]
        # The offer out: from here the peer holds a Jingle session.
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        mockrtc::fire [media_pc $sid] connectionState state failed
        set jingle [media_jingle_sent]
        list [xsearch $jingle -get @action] [expr {[xsearch $jingle -get @sid] eq $sid}] \
            [xsearch $jingle reason connectivity-error -get tag]
    } -result {session-terminate 1 connectivity-error}

test media-closed-terminates {a pc that closes on a live call tells the peer with session-terminate success} \
    {*}$media_env -body {
        set sid [media_caller]
        # The offer out: from here the peer holds a Jingle session.
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        mockrtc::fire [media_pc $sid] connectionState state connected
        mockrtc::fire [media_pc $sid] connectionState state closed
        set jingle [media_jingle_sent]
        list [xsearch $jingle -get @action] [expr {[xsearch $jingle -get @sid] eq $sid}] \
            [xsearch $jingle reason success -get tag] \
            [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]
    } -result {session-terminate 1 success ended}

test media-closed-ends-call {a closed pc surfaces as <Ended> and forgets the call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] connectionState state closed
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Ended> -sid SID -outcome failed -direction out -duration_ms 0 -video 0} 0}

# -- Teardown --

# Hanging up closes the pc, once; what goes first beneath it (the audio and
# video sides before the pc, no event of the pc after it) is libtackymedia's
# teardown, proven by tacky-media's tests/test_tacky_media.c (its loopback
# and close-in-every-order cases, run by test-media).
test media-teardown-closes-the-pc {hanging up closes the call's pc once and forgets the call} \
    {*}$media_env -body {
        set sid [media_caller]
        set pc [media_pc $sid]
        c.calls hangup -sid $sid
        list [expr {[mockrtc::calls close-peer] eq [list [list $pc]]}] \
            [dict exists [calls_state] $sid]
    } -result {1 0}

test media-events-after-teardown-are-dropped {an event the backend queued before the hangup reaches no call} \
    {*}$media_env -body {
        set sid [media_caller]
        set pc [media_pc $sid]
        c.calls hangup -sid $sid
        set before [llength [calls_events]]
        mockrtc::fire $pc connectionState state failed
        list [expr {[llength [calls_events]] == $before}] [dict exists [calls_state] $sid]
    } -result {1 0}

# The session-terminate goes out before the pc is closed. Closing a pc is
# a call into the engine on this thread (webrtc's PeerConnection::Close
# waits for its signalling and worker threads, the audio device's stop
# among them); one that stalls there held the terminate back with it, and
# the peer heard nothing (interop batch 2, 2026-11-10: an answered
# XEP-0353 call whose hang-up never reached Dino). Written first, the
# terminate is the stream's I/O thread's to send whatever the close does.
# Each case returns how many session-terminates for $sid were written
# when the binding's close-peer ran (1: before it), and how many in all.
proc media_terminates_at_close {sid script} {
    set ::media_terminates_at_close ""
    set cmd ::tacky::media::rtc::close-peer
    rename $cmd ${cmd}__wrapped
    proc $cmd args [format {
        lappend ::media_terminates_at_close [media_terminates %s]
        return [uplevel 1 [list %s {*}$args]]
    } [list $sid] [list ${cmd}__wrapped]]
    try {
        uplevel 1 $script
    } finally {
        rename $cmd ""
        rename ${cmd}__wrapped $cmd
    }
    list $::media_terminates_at_close [media_terminates $sid]
}

proc media_terminates {sid} {
    set n 0
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle ne "" && [xsearch $jingle -get @action] eq "session-terminate"
                && [xsearch $jingle -get @sid] eq $sid} {
            incr n
        }
    }
    return $n
}

test media-caller-hangup-terminates-before-closing {the caller's hang-up writes the session-terminate before the pc closes} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        media_terminates_at_close $sid { c.calls hangup -sid $sid }
    } -result {1 1}

test media-callee-hangup-terminates-before-closing {the callee's hang-up after an answered XEP-0353 call writes the session-terminate before the pc closes} \
    {*}$media_env -body {
        media_callee tk-hs1
        media_terminates_at_close tk-hs1 { c.calls hangup -sid tk-hs1 }
    } -result {1 1}

test media-any-end-closes-the-pc-and-terminates-first {a call that ends by a path that closes nothing itself (here other_device) still closes its pc in that instant, the session-terminate written first, so no media goes on after <Ended>} \
    {*}$media_env -body {
        media_callee tk-ae1
        set pc [media_pc tk-ae1]
        set r [media_terminates_at_close tk-ae1 { c.calls Finish tk-ae1 other_device }]
        list $r [expr {[mockrtc::calls close-peer] eq [list [list $pc]]}] \
            [dict exists [calls_state] tk-ae1] [lrange [lindex [calls_events] end] 0 4]
    } -result {{1 1} 1 0 {<Ended> -sid tk-ae1 -outcome other_device}}

test media-an-end-with-no-pc-sends-no-terminate {a call ended before it had a pc (a ring answered elsewhere) closes nothing and terminates nothing} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-ae2 $::MEDIA_PEER]
        c.conn clear
        c.calls Finish tk-ae2 other_device
        list [mockrtc::calls close-peer] [media_terminates tk-ae2]
    } -result {{} 0}

test media-failure-terminates-before-closing {a failed media path writes its session-terminate before the pc closes} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        media_terminates_at_close $sid {
            mockrtc::fire [media_pc $sid] connectionState state failed
        }
    } -result {1 1}

test media-closed-terminates-before-closing {a pc that closed under a live call: the session-terminate is written before the pc is let go} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        mockrtc::fire [media_pc $sid] connectionState state connected
        media_terminates_at_close $sid {
            mockrtc::fire [media_pc $sid] connectionState state closed
        }
    } -result {1 1}

test media-fatal-error-terminates-before-closing {a fatal media error writes its session-terminate before the pc closes} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        media_terminates_at_close $sid {
            mockrtc::fire [media_pc $sid] error op attachAudio reason "device gone" fatal 1
        }
    } -result {1 1}

# -- Track attachment --

test media-track-attaches-once {a second audio track event does not attach a second time} \
    {*}$media_env -body {
        media_callee tk-m3
        set pc [media_pc tk-m3]
        mockrtc::fire $pc track track 555 kind audio mid audio
        set afterFirst [llength [mockrtc::calls attach-audio]]
        mockrtc::fire $pc track track 556 kind audio mid audio
        list $afterFirst [llength [mockrtc::calls attach-audio]] \
            [dict get [dict get [calls_state] tk-m3] track]
    } -result {1 1 555}

# A real peer numbers its own mids ("0", "1"); the event's kind, not its mid,
# says which side a track goes to.

test media-ontrack-video-numeric-mid \
    {a video track with a peer-numbered mid ("0") is attached as video, not audio} \
    {*}$media_env -body {
        media_callee tk-m3v
        set pc [media_pc tk-m3v]
        mockrtc::fire $pc track track 7 kind video mid 0
        list \
            [dict get [dict get [calls_state] tk-m3v] vtrack] \
            [dict get [dict get [calls_state] tk-m3v] track] \
            [expr {[mockrtc::calls attach-video-receiver] eq [list [list $pc 7]]}] \
            [llength [mockrtc::calls attach-audio]]
    } -result {7 -1 1 0}

test media-ontrack-audio-numeric-mid \
    {an audio track with a peer-numbered mid ("1") is attached as audio, not video} \
    {*}$media_env -body {
        media_callee tk-m3a
        set pc [media_pc tk-m3a]
        mockrtc::fire $pc track track 8 kind audio mid 1
        list \
            [dict get [dict get [calls_state] tk-m3a] track] \
            [dict get [dict get [calls_state] tk-m3a] vtrack] \
            [expr {[lrange [lindex [mockrtc::calls attach-audio] 0] 0 1] eq [list $pc 8]}] \
            [llength [mockrtc::calls attach-video-receiver]]
    } -result {8 -1 1 0}

# -- Devices --
#
# Which device opens is the backend's: libtackymedia falls back to the
# default for an id it cannot open, leaves a side no device serves closed,
# opens it on set-audio-device, keeps the volume asked meanwhile, and frees
# what it opened (tacky-media's test_tacky_media.c, its device sections).
# What backend owns is what it asks for and what it tells the user.

test media-attach-asks-for-the-preferred-devices-and-volumes \
    {a call's audio is attached with the preferred devices and the current volumes} \
    {*}$media_env -body {
        ::tacky audio set_preferred_device -kind capture -id mic9
        ::tacky audio set_preferred_device -kind playback -id spk9
        set sid [media_caller]
        set call [lindex [mockrtc::calls attach-audio] 0]
        list [expr {[lindex $call 0] eq [media_pc $sid]}] [media_opt $call -input] [media_opt $call -output] \
            [media_opt $call -input-volume] [media_opt $call -output-volume] \
            [expr {[lindex $call 1] eq [lindex [lindex [mockrtc::calls add-track] 0] 1]}]
    } -result {1 mic9 spk9 1.0 1.0 1}

test media-input-device-falls-back {a mic the backend could not open warns that the default is used} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] deviceFallback kind capture id mic9 \
            reason "the capture device mic9 does not open"
        string map [list $sid SID] [lindex [calls_events] end]
    } -result {<Warning> -sid SID -reason {input device unavailable, using default}}

test media-camera-falls-back {a camera the backend could not open warns as a camera} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] deviceFallback kind camera id cam9 reason gone
        string map [list $sid SID] [lindex [calls_events] end]
    } -result {<Warning> -sid SID -reason {camera device unavailable, using default}}

test media-output-unopenable-warns {with no speaker at all the call warns and runs on with the mic} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] error op attachAudio kind playback \
            reason "no device" fatal 0
        set events [calls_events]
        string map [list $sid SID] [list \
            [lindex $events end] \
            [llength [lsearch -all -index 0 $events <Failed>]] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {output device could not be opened: no device}} 0 1}

# Audit N6: media_host.tcl requires only op and reason of an error event,
# so a host's attachAudio error with no `fatal` is advisory, not a throw out
# of OnMediaError.
test media-attach-error-without-fatal-warns {an attachAudio error that does not say fatal warns, and the call runs on} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] error op attachAudio kind playback reason "no device"
        set events [calls_events]
        string map [list $sid SID] [list \
            [lindex $events end] [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {output device could not be opened: no device}} 1}

test media-attach-fatal-fails-the-call {an attach that breaks the track itself fails the call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] error op attachAudio \
            reason "no Opus on the track" fatal 1
        list [lindex [lindex [calls_events] end] 0] [dict exists [calls_state] $sid]
    } -result {<Failed> 0}

test media-device-lost-warns {a device that stops mid-call warns, and the call runs on} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] deviceLost kind playback id spk9 \
            reason "the device stopped"
        string map [list $sid SID] [list [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {output device lost: the device stopped}} 1}

test media-camera-lost-warns-as-camera {a camera unplugged mid-call warns as the camera, not an audio side} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] deviceLost kind camera id cam0 \
            reason "the camera was unplugged"
        string map [list $sid SID] [list [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {camera device lost: the camera was unplugged}} 1}

test media-set-devices-moves-each-side {picking devices mid-call moves each side named, and only those} \
    {*}$media_env -body {
        set sid [media_caller]
        set pc [media_pc $sid]
        c.calls set_devices -sid $sid -output spk2
        c.calls set_devices -sid $sid -input mic2 -output ""
        string map [list $pc PC] [mockrtc::calls set-audio-device]
    } -result {{PC -kind playback -id spk2} {PC -kind capture -id mic2} {PC -kind playback -id {}}}

test media-volume-reaches-the-call {a new playback volume goes to the live call's speaker} \
    {*}$media_env -body {
        set sid [media_caller]
        c.calls apply_volume -kind playback -volume 0.25
        lrange [lindex [mockrtc::calls set-audio-volume] end] 1 end
    } -result {-kind playback -volume 0.25}

# -- Buffered candidates --

test media-pending-candidates-drain {candidates buffered before the pc are applied in order} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-m4 $::MEDIA_PEER]
        c.calls accept -sid tk-m4
        c.conn feed [media_transport_info tk-m4 $::MEDIA_PEER]
        set buffered [llength [dict get [dict get [calls_state] tk-m4] \
            pending_remote_candidates]]
        c.conn feed [media_session_initiate tk-m4 $::MEDIA_PEER]
        media_answer_extdisco
        list $buffered \
            [lmap c [mockrtc::calls add-remote-candidate] {lrange $c 1 end}] \
            [dict exists [calls_state] tk-m4 pending_remote_candidates]
    } -result {1 {{-candidate {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} -mid audio}} 0}

test media-transport-info-for-an-unknown-content-is-refused \
    {a transport-info naming a content the session lacks, or one of its contents under the other creator, is bad-request, and its candidate reaches no agent and no buffer (interop #29 B7-3)} \
    {*}$media_env -body {
        media_callee tk-m4u
        set out {}
        foreach map {{audio video} {initiator responder}} {
            c.conn clear
            c.conn feed [string map $map [media_transport_info tk-m4u $::MEDIA_PEER]]
            set w [calls_last_written]
            lappend out [xsearch $w -get @type] [media_error_condition $w]
        }
        c.conn clear
        c.conn feed [media_transport_info tk-m4u $::MEDIA_PEER]
        lappend out [xsearch [calls_last_written] -get @type] \
            [lmap c [mockrtc::calls add-remote-candidate] {lindex $c end}] \
            [dict exists [calls_state] tk-m4u pending_remote_candidates]
    } -result {error bad-request error bad-request result audio 0}

test media-held-candidate-for-an-unknown-content-is-dropped \
    {a candidate held before the session for a content its initiate does not have is dropped when the held ones are applied (interop #29 B7-3)} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-m4d $::MEDIA_PEER]
        c.calls accept -sid tk-m4d
        set iq [media_transport_info tk-m4d $::MEDIA_PEER]
        c.conn feed [string map {audio video 192.0.2.7 192.0.2.9} $iq]
        c.conn feed $iq
        set buffered [llength [dict get [calls_state] tk-m4d pending_remote_candidates]]
        c.conn feed [media_session_initiate tk-m4d $::MEDIA_PEER]
        media_answer_extdisco
        list $buffered \
            [lmap c [mockrtc::calls add-remote-candidate] {lrange $c 1 end}]
    } -result {2 {{-candidate {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} -mid audio}}}

# -- Device switching --

test media-setdevices-warns-on-failure {a mic that will not reopen warns and keeps the call} \
    {*}$media_env -body {
        set sid [media_caller]
        c.calls set_devices -sid $sid -input other
        mockrtc::fire [media_pc $sid] error op setAudioDevice kind capture \
            reason busy fatal 0
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {input device unavailable: busy}} 1}

# -- Rejected signaling --

# What the backend refuses after it took the call is an `error` event. A
# backend that reports it while the call is still on the stack lets backend
# answer the IQ accordingly (peerconnection.tcl, TakeSdpError); this makes the mock
# such a backend for the next $command whose -type matches $type (for a
# candidate, any): it fires `error op $op reason $reason fatal $fatal` as
# the call returns, with sdpType for a description.
proc media_reject {command type op reason fatal} {
    set cmd ::tacky::media::rtc::$command
    trace add execution $cmd leave [list media_rejected $cmd $type $op $reason $fatal]
}

proc media_rejected {cmd type op reason fatal call code result how} {
    set args [lrange $call 3 end]
    if {[dict exists $args -type] && ![string match $type [dict get $args -type]]} return
    trace remove execution $cmd leave [list media_rejected $cmd $type $op $reason $fatal]
    set ev [list op $op reason $reason fatal $fatal]
    if {[dict exists $args -type]} { lappend ev sdpType [dict get $args -type] }
    mockrtc::fire [lindex $call 2] error {*}$ev
}

# The first answer of the call refused (interop #9 C36: libwebrtc took no
# session-accept without <rtcp-mux/>): the call can never connect, so it
# fails at once and the peer is told failed-application with the backend's
# words, rather than ringing on. The result: the IQ's error condition, the
# terminate's reason and text, the event that ended the call and its
# reason, and whether the call is still held.
proc media_accept_refused {} {
    set written [c.conn get_written]
    set term [xsearch [lindex $written end] jingle -ns urn:xmpp:jingle:1 -get node]
    set ev [lindex [calls_events] end]
    list [xsearch $term -get @action] \
        [xsearch $term reason * -get tag] \
        [xsearch $term reason text -get body] \
        [lindex $ev 0] [dict get [lrange $ev 1 end] -reason] \
        [dict exists [calls_state] [xsearch $term -get @sid]]
}

test media-accept-rejected-fails-the-call {a session-accept the backend refuses at once is acked and ends the call failed-application, one refusal to the peer} \
    {*}$media_env -body {
        set sid [media_caller]
        media_reject set-remote-description answer setRemoteDescription "RTCP-MUX is not enabled when it is required." 1
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set written [c.conn get_written]
        list [xsearch [lindex $written end-1] -get @type] {*}[media_accept_refused]
    } -result {result session-terminate failed-application {RTCP-MUX is not enabled when it is required.} <Failed> {session-accept rejected: RTCP-MUX is not enabled when it is required.} 0}

test media-accept-backend-throws-fails-the-call {a backend that throws on the session-accept leaves no applying flag behind: the call fails with its words} \
    {*}$media_env -body {
        set sid [media_caller]
        rename ::tacky::media::rtc::set-remote-description ::media_srd_saved
        proc ::tacky::media::rtc::set-remote-description {args} {
            rename ::tacky::media::rtc::set-remote-description {}
            rename ::media_srd_saved ::tacky::media::rtc::set-remote-description
            error "backend gone"
        }
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list [dict exists [calls_state] $sid] {*}[lrange [media_accept_refused] 0 4]
    } -result {0 session-terminate failed-application {backend gone} <Failed> {session-accept rejected: backend gone}}

test media-accept-rejected-later-fails-the-call {a session-accept the backend refuses after it was acked ends the call failed-application too} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set ack [xsearch [calls_last_written] -get @type]
        c.conn clear
        mockrtc::fire [media_pc $sid] error op setRemoteDescription \
            reason "RTCP-MUX is not enabled when it is required." fatal 1 sdpType answer
        list $ack {*}[media_accept_refused]
    } -result {result session-terminate failed-application {RTCP-MUX is not enabled when it is required.} <Failed> {session-accept rejected: RTCP-MUX is not enabled when it is required.} 0}

test media-answer-rejected-once-connected-warns {an answer refused once media connected warns and keeps the call} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        mockrtc::fire [media_pc $sid] connectionState state connected
        c.conn clear
        mockrtc::fire [media_pc $sid] error op setRemoteDescription \
            reason "invalid state" fatal 1 sdpType answer
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [llength [c.conn get_written]] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {session-accept rejected: invalid state}} 0 1}

# -- Malformed signalling --

# A session stanza whose description or transport will not convert to SDP;
# `fault` picks what is wrong with it: a channels count that is a word, a
# description with no payload-type at all, or a transport with no ufrag or
# pwd and a fingerprint with no hash.
proc media_malformed_session {action sid from fault} {
    j iq -type set -from $from -to user@test.example.com -id sm1 {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    if {$fault eq "channels"} {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels stereo
                    } elseif {$fault ne "no-payload-types"} {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    }
                }
                if {$fault eq "transport"} {
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -body junk
                    }
                } else {
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                        -ufrag abc -pwd xyzxyzxyzxyz {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                            -hash sha-256 -setup actpass -body AA:BB
                    }
                }
            }
        }
    }
}

# Callee: a proceeded call gets a malformed initiate. The result is the
# IQ's error condition, how many stanzas went out (the error alone: no
# ICE-server request, so no pc was ever stood up), whether the call is
# still held, the event that ended it, its outcome, and whether the reason
# names the stanza.
proc media_initiate_fault {sid fault} {
    c.conn feed [calls_jmi_in propose $sid $::MEDIA_PEER]
    c.calls accept -sid $sid
    c.conn clear
    c.conn feed [media_malformed_session session-initiate $sid $::MEDIA_PEER $fault]
    set ev [lindex [calls_events] end]
    set evArgs [lrange $ev 1 end]
    list [media_error_condition [calls_last_written]] \
        [llength [c.conn get_written]] \
        [dict exists [calls_state] $sid] \
        [lindex $ev 0] [dict get $evArgs -outcome] \
        [string match "malformed session-initiate: *" [dict get $evArgs -reason]]
}

# Caller: a live call gets a malformed accept. The result is the IQ error's
# condition, the terminate that follows it (action, its sid being ours,
# the reason), whether the call is still held, the ending event and its
# reason, and how often the backend was handed a remote description
# (never: the garbage stopped at the parser).
proc media_accept_fault {fault} {
    set sid [media_caller]
    c.conn feed [media_malformed_session session-accept $sid $::MEDIA_PEER $fault]
    set written [c.conn get_written]
    set term [xsearch [lindex $written end] jingle -ns urn:xmpp:jingle:1 -get node]
    set ev [lindex [calls_events] end]
    set evArgs [lrange $ev 1 end]
    list [media_error_condition [lindex $written end-1]] \
        [xsearch $term -get @action] \
        [expr {[xsearch $term -get @sid] eq $sid}] \
        [xsearch $term reason * -get tag] \
        [dict exists [calls_state] $sid] \
        [lindex $ev 0] \
        [string match "malformed session-accept: *" [dict get $evArgs -reason]] \
        [llength [mockrtc::calls set-remote-description]]
}

test media-initiate-malformed-channels \
    {an initiate whose payload-type channels is a word is bad-request; the call fails and is forgotten} \
    {*}$media_env -body {
        media_initiate_fault tk-mf1 channels
    } -result {bad-request 1 0 <Failed> failed 1}

test media-initiate-missing-payload-types \
    {an initiate whose description offers no payload-type is bad-request; the call fails and is forgotten} \
    {*}$media_env -body {
        media_initiate_fault tk-mf2 no-payload-types
    } -result {bad-request 1 0 <Failed> failed 1}

test media-initiate-garbage-transport \
    {an initiate whose transport has no ufrag is bad-request; the call fails and is forgotten} \
    {*}$media_env -body {
        media_initiate_fault tk-mf3 transport
    } -result {bad-request 1 0 <Failed> failed 1}

test media-accept-malformed-channels \
    {an accept whose payload-type channels is a word is bad-request and the session is terminated failed-application} \
    {*}$media_env -body {
        media_accept_fault channels
    } -result {bad-request session-terminate 1 failed-application 0 <Failed> 1 0}

test media-accept-missing-payload-types \
    {an accept whose description offers no payload-type is bad-request and terminated} \
    {*}$media_env -body {
        media_accept_fault no-payload-types
    } -result {bad-request session-terminate 1 failed-application 0 <Failed> 1 0}

test media-accept-garbage-transport \
    {an accept whose transport has no ufrag is bad-request and terminated} \
    {*}$media_env -body {
        media_accept_fault transport
    } -result {bad-request session-terminate 1 failed-application 0 <Failed> 1 0}

test media-offer-rejected-fails-and-terminates \
    {a rejected offer emits <Failed> and terminates the session} \
    {*}$media_env -body {
        media_reject set-remote-description offer setRemoteDescription "invalid state" 1
        c.conn feed [calls_jmi_in propose tk-m6 $::MEDIA_PEER]
        c.calls accept -sid tk-m6
        c.conn feed [media_session_initiate tk-m6 $::MEDIA_PEER]
        media_answer_extdisco
        set jingle [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
        list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] tk-m6] \
            [xsearch $jingle -get @action] \
            [xsearch $jingle -get @sid] \
            [xsearch $jingle reason * -get tag]
    } -result {{<Failed> -sid tk-m6 -outcome failed -direction in -duration_ms 0 -video 0 -reason {remote offer rejected: invalid state}} 0 session-terminate tk-m6 general-error}

test media-offer-advisory-error-warns-and-the-call-goes-on \
    {a non-fatal setRemoteDescription error (an offered line the backend cannot send on) warns and keeps the call} \
    {*}$media_env -body {
        media_callee tk-m6a
        set pc [dict get [dict get [calls_state] tk-m6a] pc]
        ::tacky::media::emit $pc error op setRemoteDescription \
            reason "no video sent on 1: video track could not be created" fatal 0
        list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] tk-m6a] \
            [llength [c.conn get_written]]
    } -result {{<Warning> -sid tk-m6a -reason {no video sent on 1: video track could not be created}} 1 0}

test media-buffered-candidate-rejected-is-skipped \
    {a rejected buffered candidate is skipped, not fatal to the call} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-m7 $::MEDIA_PEER]
        c.calls accept -sid tk-m7
        c.conn feed [media_transport_info tk-m7 $::MEDIA_PEER]
        media_reject add-remote-candidate * addRemoteCandidate "invalid candidate" 0
        c.conn feed [media_session_initiate tk-m7 $::MEDIA_PEER]
        media_answer_extdisco
        list \
            [llength [mockrtc::calls add-remote-candidate]] \
            [dict exists [calls_state] tk-m7 pending_remote_candidates] \
            [dict exists [calls_state] tk-m7]
    } -result {1 0 1}

test media-live-candidate-rejected-still-acks \
    {a rejected live candidate is skipped and the iq is still acked} \
    {*}$media_env -body {
        set sid [media_caller]
        media_reject add-remote-candidate * addRemoteCandidate "invalid candidate" 0
        c.conn feed [media_transport_info $sid $::MEDIA_PEER]
        list \
            [xsearch [calls_last_written] -get @type] \
            [dict exists [calls_state] $sid]
    } -result {result 1}

# -- One-way senders --
#
# jinglesdp's -initiator flag is the SDP author's side: the peer's offer is
# the initiator's, its answer the responder's. Every call so far said
# senders=both, which reads the same from either side.

proc media_remote_direction {} {
    set sdp [media_opt [lindex [mockrtc::calls set-remote-description] end] -sdp]
    lsearch -inline -regexp [split [string map {"\r" ""} $sdp] "\n"] {^a=(sendrecv|sendonly|recvonly|inactive)$}
}

proc media_one_way {action sid from senders} {
    set iq [expr {$action eq "session-initiate" ? [media_session_initiate $sid $from] : [media_session_accept $sid $from]}]
    set jingle [xsearch $iq jingle -get node]
    set content [xsearch $jingle content -get node]
    dict set content attrs senders $senders
    dict set jingle children [list $content]
    dict set iq children [list $jingle]
    return $iq
}

test media-offer-senders-initiator-is-sendonly \
    {a peer's offer in which only the initiator sends reaches the backend as sendonly, the offerer's own word} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-dir1 $::MEDIA_PEER]
        c.calls accept -sid tk-dir1
        c.conn feed [media_one_way session-initiate tk-dir1 $::MEDIA_PEER initiator]
        media_answer_extdisco
        set a [media_remote_direction]
        c.calls hangup -sid tk-dir1
        c.conn feed [calls_jmi_in propose tk-dir2 $::MEDIA_PEER]
        c.calls accept -sid tk-dir2
        c.conn feed [media_one_way session-initiate tk-dir2 $::MEDIA_PEER responder]
        media_answer_extdisco
        list $a [media_remote_direction]
    } -result {a=sendonly a=recvonly}

test media-answer-senders-initiator-is-recvonly \
    {a peer's answer in which only the initiator sends reaches the backend as recvonly, the answerer's word} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_one_way session-accept $sid $::MEDIA_PEER initiator]
        set a [media_remote_direction]
        set sid [media_caller]
        c.conn feed [media_one_way session-accept $sid $::MEDIA_PEER responder]
        list $a [media_remote_direction]
    } -result {a=recvonly a=sendonly}

# $iq (a session-initiate or session-accept) with a webrtc-datachannel
# content beside its audio, both in one BUNDLE group: what a peer that wants
# SCTP on the call would send.
proc media_with_datachannel {iq} {
    set jingle [xsearch $iq jingle -get node]
    set dc [j content -creator initiator -name data -senders both {
        j transport -ns urn:xmpp:jingle:transports:webrtc-datachannel:1 \
            -sctp-port 5000 -max-message-size 262144 {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                -ufrag dcu -pwd dcpwdcpwdcpwdcpw {
                j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                    -hash sha-256 -setup actpass -body AA:BB
            }
        }
    }]
    set group [j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
        j content -name audio
        j content -name data
    }]
    dict set jingle children [list {*}[dict get $jingle children] $dc $group]
    dict set iq children [list $jingle]
    return $iq
}

proc media_remote_mlines {} {
    set sdp [media_opt [lindex [mockrtc::calls set-remote-description] end] -sdp]
    lmap l [split [string map {"\r" ""} $sdp] "\n"] {
        if {![string match m=* $l]} continue
        lindex [split $l] 0
    }
}

test media-offer-data-channel-content-is-not-negotiated \
    {a peer's offer with a webrtc-datachannel content beside its audio reaches the call's pc as audio alone: no m=application, so no SCTP on a pc that reads no data channel} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-dc1 $::MEDIA_PEER]
        c.calls accept -sid tk-dc1
        c.conn feed [media_with_datachannel [media_session_initiate tk-dc1 $::MEDIA_PEER]]
        media_answer_extdisco
        media_remote_mlines
    } -result {m=audio}

test media-answer-data-channel-content-is-not-negotiated \
    {a peer's answer with a webrtc-datachannel content beside its audio reaches the call's pc as audio alone} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_with_datachannel [media_session_accept $sid $::MEDIA_PEER]]
        media_remote_mlines
    } -result {m=audio}

# -- The rest of XEP-0166's actions --

# An IQ-set of $action on $sid from $from, its <jingle/> holding $script.
proc media_action {action sid from {script {}}} {
    j iq -type set -from $from -to user@test.example.com -id act1 {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid $script
    }
}

proc media_jingle_error {stanza} {
    list [xsearch $stanza error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag] \
        [xsearch $stanza error * -ns urn:xmpp:jingle:errors:1 -get tag]
}

# The stanzas written since the last clear: iq type, and the jingle action
# of each set we sent.
proc media_written {} {
    lmap w [c.conn get_written] {
        list [xsearch $w -get @type] [xsearch $w jingle -get @action]
    }
}

test media-transport-info-from-another-resource-is-refused \
    {once proceed latched the full JID, a transport-info from the peer's other resource is unknown-session and reaches no backend} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_transport_info $sid peer@example.com/laptop]
        list [media_jingle_error [calls_last_written]] \
            [llength [mockrtc::calls add-remote-candidate]]
    } -result {{item-not-found unknown-session} 0}

test media-session-info-ping-is-acked {an empty session-info is a ping and is answered} \
    {*}$media_env -body {
        media_callee tk-si1
        c.conn feed [media_action session-info tk-si1 $::MEDIA_PEER]
        media_written
    } -result {{result {}}}

test media-session-info-unknown-payload-is-unsupported {a session-info payload we do not know is feature-not-implemented and unsupported-info} \
    {*}$media_env -body {
        media_callee tk-si2
        c.conn feed [media_action session-info tk-si2 $::MEDIA_PEER {
            j dance -ns urn:example:jingle-dance
        }]
        media_jingle_error [calls_last_written]
    } -result {feature-not-implemented unsupported-info}

test media-description-and-security-info-are-unsupported {description-info and security-info carry nothing a call acts on} \
    {*}$media_env -body {
        media_callee tk-di1
        set out {}
        foreach action {description-info security-info} {
            c.conn feed [media_action $action tk-di1 $::MEDIA_PEER {
                j content -creator initiator -name audio
            }]
            lappend out [media_jingle_error [calls_last_written]]
        }
        set out
    } -result {{feature-not-implemented unsupported-info} {feature-not-implemented unsupported-info}}

test media-content-add-is-acked-and-rejected {a content-add is acknowledged, then rejected by name, on a backend that does not renegotiate} \
    {*}$media_env -body {
        media_callee tk-ca1
        c.conn feed [media_action content-add tk-ca1 $::MEDIA_PEER {
            j content -creator initiator -name screen {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media video
            }
        }]
        set reject [xsearch [calls_last_iq] jingle -get node]
        list [media_written] [xsearch $reject content -get @name] \
            [xsearch $reject content -get @creator] [xsearch $reject reason * -get tag]
    } -result {{{result {}} {set content-reject}} screen initiator failed-application}

# The sender and sid are checked before any of them is acked: a stranger's
# content-add on a live call must draw neither a result nor a content-reject.
test media-mid-session-actions-from-a-stranger-are-refused-unanswered \
    {a content-add, transport-replace or session-info on a live call from a stranger, or for a guessed sid, is unknown-session and nothing more} \
    {*}$media_env -body {
        media_callee tk-ca2
        set out {}
        foreach {action sid from} [list \
                content-add tk-nosuch $::MEDIA_PEER \
                content-add tk-ca2 stranger@example.com/x \
                transport-replace tk-ca2 peer@example.com/laptop \
                session-info tk-ca2 stranger@example.com/x] {
            c.conn clear
            c.conn feed [media_action $action $sid $from {
                j content -creator initiator -name audio {
                    j transport -ns urn:xmpp:jingle:transports:s5b:1 -sid x
                }
            }]
            lappend out [media_written] [media_jingle_error [calls_last_written]]
        }
        set out
    } -result {{{error {}}} {item-not-found unknown-session} {{error {}}} {item-not-found unknown-session} {{error {}}} {item-not-found unknown-session} {{error {}}} {item-not-found unknown-session}}

test media-answers-to-actions-we-never-sent-are-out-of-order \
    {content-accept, content-reject, transport-accept and transport-reject answer nothing a call sent} \
    {*}$media_env -body {
        media_callee tk-oo1
        lmap action {content-accept content-reject transport-accept transport-reject} {
            c.conn feed [media_action $action tk-oo1 $::MEDIA_PEER {
                j content -creator initiator -name audio
            }]
            media_jingle_error [calls_last_written]
        }
    } -result {{unexpected-request out-of-order} {unexpected-request out-of-order} {unexpected-request out-of-order} {unexpected-request out-of-order}}

test media-transport-replace-is-acked-and-rejected {a transport-replace is acknowledged, then rejected with the transport it proposed} \
    {*}$media_env -body {
        media_callee tk-tr1
        c.conn feed [media_action transport-replace tk-tr1 $::MEDIA_PEER {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:s5b:1 -sid x
            }
        }]
        set reject [xsearch [calls_last_iq] jingle -get node]
        list [media_written] [xsearch $reject content -get @name] \
            [xsearch $reject content transport -get ns]
    } -result {{{result {}} {set transport-reject}} audio urn:xmpp:jingle:transports:s5b:1}

test media-content-modify-stops-our-sending {a content-modify that leaves only the peer sending is taken: acked, and our mic goes silent} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        c.conn clear
        c.conn feed [media_action content-modify $sid $::MEDIA_PEER {
            j content -creator initiator -name audio -senders responder
        }]
        list [media_written] \
            [media_volume capture] \
            [dict get [calls_state] $sid contents audio senders]
    } -result {{{result {}}} 0.0 responder}

test media-content-modify-of-an-unknown-content-is-bad-request {a content-modify naming a content the session lacks is bad-request} \
    {*}$media_env -body {
        media_callee tk-cm2
        c.conn feed [media_action content-modify tk-cm2 $::MEDIA_PEER {
            j content -creator initiator -name nosuch -senders none
        }]
        media_jingle_error [calls_last_written]
    } -result {bad-request {}}

test media-content-modify-beyond-the-negotiated-is-countered \
    {a content-modify asking for a direction nobody negotiated is acked and answered with a content-modify restoring the current one} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-cm3 $::MEDIA_PEER]
        c.calls accept -sid tk-cm3
        c.conn feed [media_one_way session-initiate tk-cm3 $::MEDIA_PEER initiator]
        media_answer_extdisco
        c.conn clear
        c.conn feed [media_action content-modify tk-cm3 $::MEDIA_PEER {
            j content -creator initiator -name audio -senders both
        }]
        set back [xsearch [calls_last_iq] jingle -get node]
        list [media_written] [xsearch $back content -get @senders] \
            [dict get [calls_state] tk-cm3 contents audio senders]
    } -result {{{result {}} {set content-modify}} initiator initiator}

# The last Jingle iq of ours with $action, its id.
proc media_iq_id {action} {
    dict get [lindex [lmap w [c.conn get_written] { if {[xsearch $w jingle -get @action] ne $action} continue; set w }] end] attrs id
}

test media-an-initiate-answered-late-ends-no-call {the peer took the call and its answer to our session-initiate never comes, or is an error: the call goes on} \
    {*}$media_env -body {
        set out {}
        foreach how {timeout error} {
            set sid [media_caller]
            mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
            set id [media_iq_id session-initiate]
            c.conn feed [media_session_accept $sid $::MEDIA_PEER]
            c.calls OnPcState $sid connected
            c.conn clear
            set ::_emitted {}
            if {$how eq "timeout"} {
                foreach key [array names [lsearch -inline [c.iq info vars] *::Pending]] {
                    if {[string match *$id* $key]} { c.iq OnTimeout $key }
                }
            } else {
                c.conn feed [j iq -type error -from $::MEDIA_PEER -to user@test.example.com/res -id $id {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            lappend out [dict getdef [calls_state] $sid state gone] [calls_events] [media_written]
            catch {c.calls hangup -sid $sid}
        }
        set out
    } -result {active {} {} active {} {}}

test media-an-accept-refused-when-the-call-is-over-tells-nothing {hung up at once after our session-accept, which the peer then answers with an error: no <Warning> of a call that is no more} \
    {*}$media_env -body {
        media_callee tk-late
        mockrtc::fire [media_pc tk-late] localDescription sdp [string map {actpass active} $::MEDIA_OFFER_SDP] sdpType answer
        set id [media_iq_id session-accept]
        c.calls hangup -sid tk-late
        set ::_emitted {}
        c.conn feed [j iq -type error -from $::MEDIA_PEER -to user@test.example.com/res -id $id {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [expr {$id ne ""}] [calls_events]
    } -result {1 {}}

test media-content-remove-of-the-last-content-ends-the-session \
    {removing the only content leaves a void session, which is terminated} \
    {*}$media_env -body {
        media_callee tk-cr1
        c.conn feed [media_action content-remove tk-cr1 $::MEDIA_PEER {
            j content -creator initiator -name audio
        }]
        set term [lsearch -inline -index 1 [media_written] session-terminate]
        list [lindex [media_written] 0] $term [dict exists [calls_state] tk-cr1] \
            [lindex [lindex [calls_events] end] 0]
    } -result {{result {}} {set session-terminate} 0 <Ended>}

test media-content-remove-of-the-audio-beside-a-dropped-data-channel-ends-the-session \
    {the webrtc-datachannel content dropped from a peer's offer is no content of the call, so removing its audio leaves a void session, which is terminated} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-cr2 $::MEDIA_PEER]
        c.calls accept -sid tk-cr2
        c.conn feed [media_with_datachannel [media_session_initiate tk-cr2 $::MEDIA_PEER]]
        media_answer_extdisco
        c.conn clear
        c.conn feed [media_action content-remove tk-cr2 $::MEDIA_PEER {
            j content -creator initiator -name audio
        }]
        set term [lsearch -inline -index 1 [media_written] session-terminate]
        list [lindex [media_written] 0] $term [dict exists [calls_state] tk-cr2] \
            [lindex [lindex [calls_events] end] 0]
    } -result {{result {}} {set session-terminate} 0 <Ended>}

test media-session-initiate-naming-another-initiator-is-refused \
    {a session-initiate whose initiator is not its sender is bad-request and the call fails} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-ini1 $::MEDIA_PEER]
        c.calls accept -sid tk-ini1
        set iq [media_session_initiate tk-ini1 $::MEDIA_PEER]
        set jingle [xsearch $iq jingle -get node]
        dict set jingle attrs initiator mallory@example.com/x
        dict set iq children [list $jingle]
        c.conn feed $iq
        list [media_jingle_error [calls_last_written]] [dict exists [calls_state] tk-ini1]
    } -result {{bad-request {}} 0}

test media-session-accept-naming-another-responder-is-refused \
    {a session-accept whose responder is not its sender is bad-request and the session is terminated} \
    {*}$media_env -body {
        set sid [media_caller]
        set iq [media_session_accept $sid $::MEDIA_PEER]
        set jingle [xsearch $iq jingle -get node]
        dict set jingle attrs responder mallory@example.com/x
        dict set iq children [list $jingle]
        c.conn feed $iq
        list [lrange [media_written] 0 1] [dict exists [calls_state] $sid] \
            [llength [mockrtc::calls set-remote-description]]
    } -result {{{error {}} {set session-terminate}} 0 0}

test media-session-accept-naming-us-its-responder-is-taken \
    {a session-accept whose responder is our own JID (Movim 0.35 names the initiator there) is taken as one naming nobody: applied, acked} \
    {*}$media_env -body {
        set sid [media_caller]
        set iq [media_session_accept $sid $::MEDIA_PEER]
        set jingle [xsearch $iq jingle -get node]
        dict set jingle attrs responder [c cget -jid]
        dict set iq children [list $jingle]
        c.conn feed $iq
        list [lindex [media_written] 0] [dict exists [calls_state] $sid] \
            [llength [mockrtc::calls set-remote-description]]
    } -result {{result {}} 1 1}

test media-session-accept-twice-is-out-of-order {a second session-accept is out of order, not applied again} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list [media_jingle_error [calls_last_written]] \
            [llength [mockrtc::calls set-remote-description]]
    } -result {{unexpected-request out-of-order} 1}

test media-crossing-initiate-with-the-higher-sid-loses \
    {an initiate for a sid we never saw, crossing ours to the same resource, is a tie-break when its sid is higher, service-unavailable when lower} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        c.conn feed [media_session_initiate "${sid}z" $::MEDIA_PEER]
        set higher [media_jingle_error [calls_last_written]]
        c.conn feed [media_session_initiate "tk-" $::MEDIA_PEER]
        list $higher [media_jingle_error [calls_last_written]]
    } -result {{conflict tie-break} {service-unavailable {}}}

# -- Hold and mute (XEP-0167 session-info) --

# A caller whose session-initiate went out and was accepted.
proc media_live_caller {{offer ""}} {
    if {$offer eq ""} { set offer $::MEDIA_OFFER_SDP }
    set sid [media_caller]
    mockrtc::fire [media_pc $sid] localDescription sdp $offer sdpType offer
    c.conn feed [media_session_accept $sid $::MEDIA_PEER]
    c.conn clear
    return $sid
}

# The session-info payloads we sent since the last clear: tag, creator, name.
proc media_session_infos {} {
    set out {}
    foreach w [c.conn get_written] {
        if {[xsearch $w jingle -get @action] ne "session-info"} continue
        foreach p [dict get [xsearch $w jingle -get node] children] {
            lappend out [list [dict get $p tag] [dict get $p ns] \
                [xsearch $p -get @creator] [xsearch $p -get @name]]
        }
    }
    return $out
}

set MEDIA_INFO urn:xmpp:jingle:apps:rtp:info:1

test media-hold-tells-the-peer-and-silences-both-ways \
    {set_hold sends <hold/>, puts mic and speaker to zero gain, and unhold sends <unhold/> and restores them} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls set_hold -sid $sid -on 1
        set held [list [media_session_infos] [media_volumes] [dict get [lindex [c.calls list] 0] held]]
        c.conn clear
        c.calls set_hold -sid $sid -on 0
        list $held [media_session_infos] [media_volumes] [dict get [lindex [c.calls list] 0] held]
    } -result [list [list [list [list hold $MEDIA_INFO {} {}]] {0.0 0.0} 1] [list [list unhold $MEDIA_INFO {} {}]] {1.0 1.0} 0]

test media-mute-audio-names-the-content {set_mute -media audio sends <mute/> naming the audio content, silences the mic and keeps the speaker at its gain} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls set_mute -sid $sid -on 1 -media audio
        list [media_session_infos] [media_volumes] [dict get [lindex [c.calls list] 0] audio_muted]
    } -result [list [list [list mute $MEDIA_INFO initiator audio]] {0.0 1.0} 1]

test media-mute-without-media-is-one-unnamed-mute {set_mute with no medium sends one unnamed <mute/>, which covers every content} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls set_mute -sid $sid -on 1
        c.calls set_mute -sid $sid -on 0
        media_session_infos
    } -result [list [list mute $MEDIA_INFO initiator {}] [list unmute $MEDIA_INFO initiator {}]]

# {microphone speaker}, the gains the call's audio was last attached with.
proc media_attached_volumes {} {
    set call [lindex [mockrtc::calls attach-audio] end]
    list [media_opt $call -input-volume] [media_opt $call -output-volume]
}

test media-mute-before-the-session-is-kept-by-the-caller \
    {set_mute while the call is proposed: the microphone is attached silent, the row says so, and the peer is told once it has taken the call} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.calls set_mute -sid $sid -on 1 -media audio
        set row [dict get [lindex [c.calls list] 0] audio_muted]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        media_answer_extdisco
        mockrtc::fire [media_pc $sid] track track 555 kind audio mid audio
        set volumes [media_attached_volumes]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        set before [media_session_infos]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set told [media_session_infos]
        mockrtc::fire [media_pc $sid] connectionState state connected
        list $row $volumes $before $told [llength [media_session_infos]]
    } -result [list 1 {0.0 1.0} {} [list [list mute $MEDIA_INFO initiator audio]] 1]

test media-mute-before-the-session-is-kept-by-the-callee \
    {set_mute while the call rings here and unset again tells nothing; set and left, the call begins muted and the peer is told once it is active} \
    {*}$media_env -body {
        set out {}
        foreach {sid last} {tk-em1 0 tk-em2 1} {
            c.conn feed [calls_jmi_in propose $sid $::MEDIA_PEER]
            c.calls set_mute -sid $sid -on 1
            c.calls accept -sid $sid
            c.calls set_mute -sid $sid -on $last
            c.conn feed [media_session_initiate $sid $::MEDIA_PEER]
            media_answer_extdisco
            c.conn clear
            mockrtc::fire [media_pc $sid] track track 555 kind audio mid audio
            lappend out [media_attached_volumes]
            mockrtc::fire [media_pc $sid] connectionState state connected
            lappend out [media_session_infos]
            c.calls hangup -sid $sid
        }
        set out
    } -result [list {1.0 1.0} {} {0.0 1.0} [list [list mute $MEDIA_INFO initiator audio]]]

test media-mute-needs-a-call-and-the-medium \
    {set_mute of a medium the call lacks, or of no call, and set_hold before the session exists are errors} \
    {*}$media_env -body {
        set sid [media_caller]
        set out [list [catch {c.calls set_mute -sid $sid -on 1 -media video} e] $e]
        lappend out [catch {c.calls set_hold -sid $sid -on 1} e] $e
        lappend out [catch {c.calls set_mute -sid tk-nosuch -on 1} e] $e
        set live [media_live_caller]
        lappend out [catch {c.calls set_mute -sid $live -on 1 -media video} e] $e
        lappend out [catch {c.calls set_hold -sid tk-nosuch -on 1} e] $e
        string map [list $sid SID $live LIVE] $out
    } -result {1 {set_mute: call SID has no video} 1 {set_hold: call SID has no session yet} 1 {set_mute: no such call tk-nosuch} 1 {set_mute: call LIVE has no video} 1 {set_hold: no such call tk-nosuch}}

test media-volume-change-while-muted-stays-silent {a new capture volume while muted is not applied until unmute, which applies it} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls set_mute -sid $sid -on 1 -media audio
        ::tacky audio set_volume -kind capture -volume 0.5
        set muted [media_volumes]
        c.calls set_mute -sid $sid -on 0 -media audio
        list $muted [media_volumes]
    } -result {{0.0 1.0} {0.5 1.0}}

test media-set-video-off-mutes-the-video-content {set_video off stops the camera and tells the peer <mute/> for the video content} \
    {*}$media_env -body {
        set offer "$::MEDIA_OFFER_SDP[string map {\n \r\n} {m=video 9 UDP/TLS/RTP/SAVPF 96
c=IN IP4 0.0.0.0
a=rtpmap:96 VP8/90000
a=ice-ufrag:abc
a=ice-pwd:xyzxyzxyzxyz
a=fingerprint:sha-256 AA:BB
a=setup:actpass
a=mid:video
a=sendrecv
}]"
        set sid [c.calls start -to peer@example.com -video 1]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        media_answer_extdisco
        mockrtc::fire [media_pc $sid] localDescription sdp $offer sdpType offer
        c.conn clear
        c.calls set_video -sid $sid -on 0
        list [media_session_infos] \
            [media_opt [lindex [mockrtc::calls set-video-enabled] end] -on] \
            [dict get [lindex [c.calls list] 0] video_muted]
    } -result [list [list [list mute $MEDIA_INFO initiator video]] 0 1]

proc media_info_in {sid script} {
    media_action session-info $sid $::MEDIA_PEER [list j {*}$script -ns $::MEDIA_INFO]
}

test media-peer-hold-and-mute-are-peer-state \
    {the peer's hold, named mute and active each answer the IQ and go out as <PeerState> with the whole state} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_info_in $sid hold]
        c.conn feed [media_info_in $sid {mute -creator initiator -name audio}]
        c.conn feed [media_info_in $sid unhold]
        set row [lindex [c.calls list] 0]
        c.conn feed [media_info_in $sid active]
        set out [lmap e [calls_events] { if {[lindex $e 0] ne "<PeerState>"} continue; lrange $e 3 end }]
        list [lsort -unique [lmap w [c.conn get_written] { xsearch $w -get @type }]] $out \
            [dict get $row peer_held] [dict get $row peer_audio_muted]
    } -result {result {{-held 1 -audio_muted 0 -video_muted 0} {-held 1 -audio_muted 1 -video_muted 0} {-held 0 -audio_muted 1 -video_muted 0} {-held 0 -audio_muted 0 -video_muted 0}} 0 1}

# Movim's <mute/> and <unmute/> (src/Moxl/Stanza/Jingle.php, read
# 2026-11-02) carry a name, the content's mid, and no creator.
test media-peer-mute-without-creator-is-taken {a <mute/> naming a content without a creator, as Movim sends it, mutes that content, and its <unmute/> clears it} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_info_in $sid {mute -name audio}]
        set muted [dict get [lindex [c.calls list] 0] peer_audio_muted]
        c.conn feed [media_info_in $sid {unmute -name audio}]
        list [lsort -unique [lmap w [c.conn get_written] { xsearch $w -get @type }]] \
            $muted [dict get [lindex [c.calls list] 0] peer_audio_muted]
    } -result {result 1 0}

test media-peer-mute-of-an-unknown-content-is-bad-request {a <mute/> naming a content the session lacks is bad-request and changes nothing} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_info_in $sid {mute -creator initiator -name nosuch}]
        list [media_jingle_error [calls_last_written]] \
            [llength [lsearch -all -index 0 [calls_events] <PeerState>]]
    } -result {{bad-request {}} 0}

test media-peer-ringing-session-info-rings-once {a session-info <ringing/> is the peer alerting, told once as <Ringing>} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        media_answer_extdisco
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        c.conn feed [media_info_in $sid ringing]
        c.conn feed [media_info_in $sid ringing]
        list [llength [lsearch -all -index 0 [calls_events] <Ringing>]] \
            [dict get [calls_state] $sid peer_ringing]
    } -result {1 1}

test media-offer-with-no-common-codec-is-terminated \
    {an offer whose audio has no codec we decode is acked and terminated failed-application, not refused as bad-request} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-nc1 $::MEDIA_PEER]
        c.calls accept -sid tk-nc1
        c.conn clear
        set iq [media_session_initiate tk-nc1 $::MEDIA_PEER]
        set iq [string map {opus G722} $iq]
        c.conn feed $iq
        set term [xsearch [calls_last_iq] jingle -get node]
        list [media_written] [xsearch $term reason * -get tag] \
            [dict exists [calls_state] tk-nc1] [lindex [lindex [calls_events] end] 0]
    } -result {{{result {}} {set session-terminate} {chat {}}} failed-application 0 <Failed>}

# -- XEP-0176 credentials and restarts, XEP-0320 in transport-info --

proc media_ti {sid from ufrag pwd {script {}}} {
    j iq -type set -from $from -to user@test.example.com -id ti9 {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag $ufrag -pwd $pwd $script
            }
        }
    }
}

test media-candidate-carries-ufrag-and-pwd {a trickled candidate's transport carries our ufrag and pwd} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        mockrtc::fire [media_pc $sid] iceCandidate \
            candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" mid audio
        xsearch [media_jingle_sent] content transport -get {@ufrag @pwd}
    } -result {abc xyzxyzxyzxyz}

set MEDIA_RESTART_CAND {
    j candidate -foundation 9 -component 1 -protocol udp -priority 2122260223 \
        -ip 192.0.2.9 -port 9999 -type host -generation 1 -id c9 -network 0
}

test media-ice-restart-the-backend-cannot-follow-warns \
    {new credentials on a backend without iceRestart are acked and warned, and their candidates go to no agent on the old ones} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        string map [list $sid SID] [list [media_written] \
            [llength [mockrtc::calls add-remote-candidate]] \
            [lindex [calls_events] end]]
    } -result {{{result {}}} 0 {<Warning> -sid SID -reason {the peer restarted ICE; this media backend cannot follow}}}

test media-ice-restart-is-followed {on a backend with iceRestart, the callee re-applies the peer's description with new credentials as an offer, and our answer's credentials go back in a transport-info} \
    {*}$media_env -body {
        set sid tk-ir1
        media_callee $sid
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set applied [lindex [mockrtc::calls set-remote-description] end]
        set sdp [split [string map {"\r" ""} [media_opt $applied -sdp]] "\n"]
        c.conn clear
        set answer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
        mockrtc::fire [media_pc $sid] localDescription sdp $answer sdpType answer
        set ti [media_jingle_sent]
        list [media_opt $applied -type] [expr {"a=ice-ufrag:newu" in $sdp}] \
            [expr {"a=candidate:9 1 udp 2122260223 192.0.2.9 9999 typ host generation 1" in $sdp}] \
            [expr {"a=fingerprint:sha-256 AA:BB" in $sdp}] \
            [media_written] [xsearch $ti content transport -get {@ufrag @pwd}] \
            [llength [xsearch $ti content transport candidate -gather node]]
    } -result {offer 1 1 1 {{set transport-info}} {ours2 ourpw2ourpw2} 0}

test media-ice-restart-is-followed-after-an-answer-that-did-not-apply {a backend's late report that an answer did not apply is no failure of the peer's next ICE restart: the restart is applied and answered with our new credentials} \
    {*}$media_env -body {
        set sid tk-ir5
        media_callee $sid
        mockrtc::fire [media_pc $sid] error op setRemoteDescription reason "bad answer" sdpType answer
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set applied [lindex [mockrtc::calls set-remote-description] end]
        c.conn clear
        set answer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
        mockrtc::fire [media_pc $sid] localDescription sdp $answer sdpType answer
        list [media_opt $applied -type] [media_written] \
            [xsearch [media_jingle_sent] content transport -get {@ufrag @pwd}]
    } -result {offer {{set transport-info}} {ours2 ourpw2ourpw2}}

test media-ice-restart-is-followed-after-the-session-accept {a callee whose session-accept went out answers the peer's restart with its new credentials: the restart's answer is no stray second answer to drop} \
    {*}$media_env -body {
        set sid tk-ir4
        media_callee $sid
        # Our session-accept, as the answer to the session-initiate.
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType answer
        set accepted [dict get [calls_state] $sid answered]
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        c.conn clear
        set answer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
        mockrtc::fire [media_pc $sid] localDescription sdp $answer sdpType answer
        set ti [media_jingle_sent]
        # Our next candidate carries the new credentials too.
        mockrtc::fire [media_pc $sid] iceCandidate \
            candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 1" mid audio
        list $accepted [media_written] [xsearch $ti content transport -get {@ufrag @pwd}] \
            [xsearch [media_jingle_sent] content transport -get @ufrag] \
            [dict get [calls_state] $sid restarting]
    } -result {1 {{set transport-info} {set transport-info}} {ours2 ourpw2ourpw2} ours2 0}

test media-a-path-back-before-the-warning-is-not-told-again {a pc that says disconnected and connected again inside the grace, before any <Warning>, tells the host nothing: no second <Active>} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::fire $pc connectionState state connected
        set n [llength [lsearch -all -index 0 [calls_events] <Active>]]
        mockrtc::fire $pc connectionState state disconnected
        mockrtc::fire $pc connectionState state connected
        list $n [llength [lsearch -all -index 0 [calls_events] <Active>]] [lsearch -index 0 [calls_events] <Warning>]
    } -result {1 1 -1}

# The audit of 2026-10-02: the caller applied the callee's description with
# the new credentials as an offer, so its pc answered its own callee. The
# caller sets a new offer of its own and applies the description as the
# answer to it.
test media-ice-restart-on-the-callers-side-applies-an-answer {on a backend with iceRestart, the caller sets a new offer and applies the callee's description with the new credentials as the answer to it, sending our credentials and no new session-initiate} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set remotes [llength [mockrtc::calls set-remote-description]]
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set local [lindex [mockrtc::calls set-local-description] end]
        set before [expr {[llength [mockrtc::calls set-remote-description]] - $remotes}]
        c.conn clear
        set offer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
        mockrtc::fire [media_pc $sid] localDescription sdp $offer sdpType offer
        set applied [lindex [mockrtc::calls set-remote-description] end]
        set sdp [split [string map {"\r" ""} [media_opt $applied -sdp]] "\n"]
        set ti [media_jingle_sent]
        list [media_opt $local -type] $before [media_opt $applied -type] \
            [expr {"a=ice-ufrag:newu" in $sdp}] \
            [expr {"a=candidate:9 1 udp 2122260223 192.0.2.9 9999 typ host generation 1" in $sdp}] \
            [expr {"a=fingerprint:sha-256 CC:DD" in $sdp}] \
            [media_written] [xsearch $ti content transport -get {@ufrag @pwd}] \
            [dict get [calls_state] $sid restarting]
    } -result {offer 0 answer 1 1 1 {{set transport-info}} {ours2 ourpw2ourpw2} 0}

# BUG_84: a path inside the LAN that iOS closes a few seconds in, under an app
# denied the local network, with nothing else gathered beside it. The caller
# restarts ICE itself rather than end the call.
proc media_with_restart {script} {
    dict set ::tacky::media::Caps iceRestart 1
    dict set ::tacky::media::Caps restartIce 1
    try {
        uplevel 1 $script
    } finally {
        dict set ::tacky::media::Caps iceRestart 0
        dict set ::tacky::media::Caps restartIce 0
    }
}

test media-ice-restart-started-by-the-caller {on a backend with restartIce, a failed path makes the caller set an offer under new credentials, send them, and take the callee's new ones as the answer, the call going on} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state connected
            mockrtc::fire $pc connectionState state failed
            calls_probed $sid
            c.conn clear
            set local [lindex [mockrtc::calls set-local-description] end]
            set restarted [mockrtc::calls restart-ice]
            set offer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
            mockrtc::fire $pc localDescription sdp $offer sdpType offer
            set ti [media_jingle_sent]
            set sent [media_written]
            c.conn clear
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
            set applied [lindex [mockrtc::calls set-remote-description] end]
            mockrtc::fire $pc connectionState state connected
        }
        set call [dict get [calls_state] $sid]
        list [media_opt $local -type] [expr {"-ice-restart" in $local}] \
            [expr {$restarted eq [list [list $pc]]}] \
            $sent [xsearch $ti content transport -get {@ufrag @pwd}] \
            [media_opt $applied -type] \
            [expr {"a=ice-ufrag:newu" in [split [string map {"\r" ""} [media_opt $applied -sdp]] "\n"]}] \
            [dict get $call restarting] [expr {[calls_timer $sid restart] ne ""}] \
            [lsearch -index 0 [calls_events] <Failed>] [lindex [calls_events] end 0]
    } -result {offer 0 1 {{set transport-info}} {ours2 ourpw2ourpw2} answer 1 0 0 -1 <Active>}

test media-an-ice-restart-asks-the-peer-first {the engine's own pc: no offer until the peer answers an empty session-info, with a result or an error, and none where the path came back by itself} \
    {*}$media_env -body {
        set out {}
        foreach how {result error back} {
            set sid [media_live_caller]
            set pc [media_pc $sid]
            media_with_restart {
                mockrtc::fire $pc connectionState state connected
                set had [llength [mockrtc::calls restart-ice]]
                mockrtc::fire $pc connectionState state failed
                lappend out $how [lindex [media_written] end 1] [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                if {$how eq "back"} { mockrtc::fire $pc connectionState state connected }
                calls_probed $sid [expr {$how eq "error" ? "error" : "result"}]
                lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}] [dict exists [calls_state] $sid]
            }
            c.calls hangup -sid $sid
        }
        set out
    } -result {result session-info 0 1 1 error session-info 0 1 1 back session-info 0 0 1}

test media-ice-restart-that-does-not-reconnect-fails {a restart with no connect inside RESTART_WAIT_MS ends the call as a failed path does} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set wait $::tacky_calls::RESTART_WAIT_MS
        set ::tacky_calls::RESTART_WAIT_MS 20
        try {
            media_with_restart {
                mockrtc::fire [media_pc $sid] connectionState state failed
                calls_probed $sid
                set before [dict exists [calls_state] $sid]
                after 60 {set ::media_restart_waited 1}
                vwait ::media_restart_waited
            }
        } finally { set ::tacky_calls::RESTART_WAIT_MS $wait }
        list $before [dict exists [calls_state] $sid] \
            [lindex [calls_events] end 0] [lindex [calls_events] end end] \
            [xsearch [media_jingle_sent] reason connectivity-error -get tag]
    } -result {1 0 <Failed> {media path failed (ICE/DTLS)} connectivity-error}

test media-ice-restart-answered-late {the engine's own pc: our restart is given up, the old path being back, and the answer comes then: it is that offer's answer, one exchange and no more} {*}$media_env -body {
    set was $::tacky_calls::RESTART_WAIT_MS
    set ::tacky_calls::RESTART_WAIT_MS 30
    try {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state failed
            calls_probed $sid
            mockrtc::fire $pc localDescription sdp [string map {ice-ufrag:abc ice-ufrag:ours1} $::MEDIA_OFFER_SDP] sdpType offer
            mockrtc::fire $pc connectionState state connected
            after 80 {set ::pt 1}; vwait ::pt
            set out [dict get [calls_state] $sid restarting]
            set had [llength [mockrtc::calls set-local-description]]
            c.conn feed [media_ti $sid $::MEDIA_PEER peer1 newpwnewpwnewpw $::MEDIA_RESTART_CAND]
            lappend out [expr {[llength [mockrtc::calls set-local-description]] - $had}]
            regexp {ice-ufrag:(\S+)} [media_opt [lindex [mockrtc::calls set-remote-description] end] -sdp] -> u
            lappend out $u
        }
    } finally { set ::tacky_calls::RESTART_WAIT_MS $was }
} -result {0 0 peer1}

test media-every-outage-is-mended {the engine's own pc: seven outages in a minute, each mended by a restart, and the call is there} {*}$media_env -body {
    set sid [media_live_caller]
    set pc [media_pc $sid]
    media_with_restart {
        for {set n 1} {$n < 9 && [dict exists [calls_state] $sid]} {incr n} {
            mockrtc::fire $pc connectionState state failed
            if {![dict exists [calls_state] $sid]} break
            calls_probed $sid
            mockrtc::fire $pc localDescription sdp [string map [list ice-ufrag:abc ice-ufrag:ours$n] $::MEDIA_OFFER_SDP] sdpType offer
            c.conn feed [media_ti $sid $::MEDIA_PEER peer$n newpwnewpwnewpw $::MEDIA_RESTART_CAND]
            mockrtc::fire $pc connectionState state connected
        }
    }
    list $n [dict exists [calls_state] $sid]
} -result {9 1}

test media-the-setup-watch-ends-with-the-setup {a call that connected and is on its way back from a broken path as SETUP_TIMEOUT_MS from its proceed runs out goes on: the watch was for the setup} \
    {*}$media_env -body {
        set ::tacky_calls::SETUP_TIMEOUT_MS 300
        try {
            set sid [media_live_caller]
            mockrtc::fire [media_pc $sid] connectionState state connected
            mockrtc::fire [media_pc $sid] connectionState state connecting
            after 450 {set ::media_setup_t 1}; vwait ::media_setup_t
        } finally { set ::tacky_calls::SETUP_TIMEOUT_MS 60000 }
        list [dict exists [calls_state] $sid] [lsearch -index 0 [calls_events] <Failed>]
    } -result {1 -1}

test media-ice-restart-not-started-by-the-callee {the callee leaves the restart to the caller: a failed path ends its call as before} \
    {*}$media_env -body {
        set sid tk-ir3
        media_callee $sid
        media_with_restart {
            mockrtc::fire [media_pc $sid] connectionState state failed
        }
        list [dict exists [calls_state] $sid] [lindex [calls_events] end 0] \
            [llength [mockrtc::calls restart-ice]]
    } -result {0 <Failed> 0}

# -- After an interruption: <Active> again only with the peer's media --

# The call's timers short, for the media watch (calls.tcl MediaCheck).
proc media_watch_fast {script} {
    set saved {}
    foreach {v ms} {DISCONNECT_GRACE_MS 10 MEDIA_CHECK_MS 10 MEDIA_RESUME_MS 40
                    MEDIA_DEAD_MS 400 RESTART_WAIT_MS 1000} {
        lappend saved $v [set ::tacky_calls::$v]
        set ::tacky_calls::$v $ms
    }
    try {
        uplevel 1 $script
    } finally {
        foreach {v ms} $saved { set ::tacky_calls::$v $ms }
    }
}

proc media_wait {ms} {
    after $ms {set ::media_waited 1}
    vwait ::media_waited
}

test media-reconnect-after-an-interruption-is-active-once-media-arrives {a path that broke and says connected again is <Active> only once the peer's RTP arrives: none meanwhile, the call connecting} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::stats $pc {rtpPacketsReceived 500}
        mockrtc::fire $pc connectionState state connected
        media_watch_fast {
            mockrtc::fire $pc connectionState state disconnected
            media_wait 30
            set warned [lsearch -inline -index 0 [calls_events] <Warning>]
            set n [llength [calls_events]]
            mockrtc::fire $pc connectionState state connected
            media_wait 30
            set silent [lmap e [lrange [calls_events] $n end] {lindex $e 0}]
            set state [dict get [lindex [c.calls list] 0] state]
            mockrtc::stats $pc {rtpPacketsReceived 520}
            media_wait 30
        }
        list [lindex $warned end] $silent $state [lindex [calls_events] end 0] \
            [dict get [lindex [c.calls list] 0] state]
    } -result {{media path interrupted} {} connecting <Active> active}

test media-connected-and-silent-restarts-ice-then-fails {connected again after an interruption with no RTP arriving: the caller restarts ICE (on restartIce) after MEDIA_RESUME_MS, and with still none the call fails at MEDIA_DEAD_MS, the peer told and the pc closed, never active and silent} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::stats $pc {rtpPacketsReceived 500}
        mockrtc::fire $pc connectionState state connected
        media_with_restart {
            media_watch_fast {
                # The first restart's answer never comes here: its wait is
                # short, so the next can start.
                set ::tacky_calls::RESTART_WAIT_MS 30
                mockrtc::fire $pc connectionState state disconnected
                media_wait 30
                calls_probed $sid
                # The old path says connected by itself, with nothing
                # arriving on it.
                mockrtc::fire $pc connectionState state connected
                set before [llength [mockrtc::calls restart-ice]]
                media_wait 120
                set after [llength [mockrtc::calls restart-ice]]
                media_wait 400
            }
        }
        list $before [expr {$after > $before}] [dict exists [calls_state] $sid] \
            [lsearch -index 0 [lrange [calls_events] [lsearch -index 0 [calls_events] <Warning>] end] <Active>] \
            [lindex [calls_events] end 0] [lindex [calls_events] end end] \
            [expr {[mockrtc::calls close-peer] eq [list [list $pc]]}] \
            [xsearch [media_jingle_sent] reason connectivity-error -get tag]
    } -result {1 1 0 -1 <Failed> {media did not come back after the path broke} 1 connectivity-error}

test media-a-peer-that-does-not-answer-the-ping {the engine's own pc, a peer not known to follow restarts and answers no session-info: no restart is offered; the call goes on where its old path comes back within RESTART_WAIT_MS, and ends then where it does not} \
    {*}$media_env -body {
        set out {}
        media_watch_fast {
            set ::tacky_calls::RESTART_WAIT_MS 200
            foreach how {back gone} {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                media_with_restart {
                    mockrtc::fire $pc connectionState state connected
                    set had [llength [mockrtc::calls restart-ice]]
                    mockrtc::fire $pc connectionState state failed
                    media_wait 100
                    lappend out $how [dict exists [calls_state] $sid]
                    if {$how eq "back"} { mockrtc::fire $pc connectionState state connected }
                    media_wait 180
                    lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}] [dict exists [calls_state] $sid]
                }
                if {[dict exists [calls_state] $sid]} { c.calls hangup -sid $sid }
            }
        }
        set out
    } -result {back 1 0 1 gone 1 0 0}

# The answers to the pings written since $from, by TYPE: a result, or an
# error with that condition. Returns how many pings there were.
proc media_answer_pings {from type} {
    set n 0
    foreach w [lrange [c.conn get_written] $from end] {
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle eq "" || [dict getdef $jingle attrs action ""] ne "session-info" || [llength [dict get $jingle children]]} continue
        incr n
        if {$type eq ""} continue
        set at [list -from [xsearch $w -get @to] -to user@test.example.com/res -id [xsearch $w -get @id]]
        if {$type eq "result"} { c.conn feed [j iq -type result {*}$at]; continue }
        c.conn feed [j iq -type error {*}$at { j error -type cancel { j $type -ns urn:ietf:params:xml:ns:xmpp-stanzas } }]
    }
    return $n
}
proc media_settle_ms {ms script {failed 0}} {
    set was [list $::tacky_calls::PATH_SETTLE_MS $::tacky_calls::PATH_FAILED_SETTLE_MS]
    lassign [list $ms $failed] ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS
    try { uplevel 1 $script } finally {
        lassign $was ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS
    }
}

test media-a-ping-lost-with-the-stream-is-sent-again {the ping before an ICE restart, or its answer, went with a stream that was not resumed: the call goes on over the new one and the peer is asked again, once, and restarted with once it answers} \
    {*}$media_env -body {
        c.conn fire_ready 0
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state connected
            set had [llength [mockrtc::calls restart-ice]]
            mockrtc::fire $pc connectionState state failed
            set at [llength [c.conn get_written]]
            c.conn fire_ready 0
            set out [media_answer_pings $at ""]
            media_settle_ms 1 { media_answer_pings $at result; media_wait 20 }
            lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
            # Nothing is asked where nothing waits.
            set at [llength [c.conn get_written]]
            c.conn fire_ready 0
            lappend out [media_answer_pings $at ""] [dict exists [calls_state] $sid]
        }
        set out
    } -result {1 1 0 1}

test media-a-server-s-answer-to-the-ping-is-not-the-peer-s {the peer is away and a server answers for it: no restart is offered to nobody; it is asked again until it answers itself} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state connected
            set had [llength [mockrtc::calls restart-ice]]
            set out {}
            media_settle_ms 20 {
                mockrtc::fire $pc connectionState state failed
                foreach type {service-unavailable recipient-unavailable result} {
                    lappend out [media_answer_pings 0 $type]
                    c.conn clear
                    media_wait 60
                    lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                }
            }
        }
        lappend out [dict exists [calls_state] $sid]
    } -result {1 0 1 0 1 1 1}

test media-a-ping-that-went-unheard-is-sent-again {the ping went with the peer's stream: a peer that follows restarts is asked again as the wait runs out, and not while our own stream is down} \
    {*}$media_env -body {
        c.conn fire_ready 0
        set out {}
        media_watch_fast {
            lassign {60 5000} ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::MEDIA_DEAD_MS
            foreach live {1 0} {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                media_with_restart {
                    mockrtc::fire $pc connectionState state connected
                    c.calls.record set $sid followed 1
                    mockrtc::fire $pc connectionState state failed
                    set at [llength [c.conn get_written]]
                    c.iq live $live
                    media_wait 90
                    lappend out [media_answer_pings $at ""] [dict exists [calls_state] $sid]
                    c.iq live 1
                }
                c.calls hangup -sid $sid
            }
        }
        set out
    } -result {1 1 0 1}

test media-a-path-that-only-brings-is-restarted {the peer's media comes and the engine calls the path broken, so ours does not get there: a peer not known to follow restarts, whose call would end at RESTART_WAIT_MS, is offered one; one that follows is left until its media stops} \
    {*}$media_env -body {
        set out {}
        media_watch_fast {
            foreach follows {0 1} {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                mockrtc::stats $pc {rtpPacketsReceived 500}
                media_with_restart {
                    mockrtc::fire $pc connectionState state connected
                    if {$follows} { c.calls.record set $sid followed 1 }
                    set had [llength [mockrtc::calls restart-ice]]
                    mockrtc::fire $pc connectionState state disconnected
                    media_wait 20
                    mockrtc::stats $pc {rtpPacketsReceived 600}
                    media_wait 30
                    media_settle_ms 10 { media_answer_pings 0 result; media_wait 40 }
                    lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                }
                c.calls hangup -sid $sid
            }
        }
        set out
    } -result {1 0}

test media-that-comes-gives-the-path-longer {a peer not known to follow restarts, whose media comes as the wait after its answer ends: the path has PATH_FAILED_SETTLE_MS more, and back by then no restart is offered} \
    {*}$media_env -body {
        media_watch_fast {
            set sid [media_live_caller]
            set pc [media_pc $sid]
            mockrtc::stats $pc {rtpPacketsReceived 500}
            media_with_restart {
                mockrtc::fire $pc connectionState state connected
                set had [llength [mockrtc::calls restart-ice]]
                mockrtc::fire $pc connectionState state disconnected
                media_wait 20
                mockrtc::stats $pc {rtpPacketsReceived 600}
                media_wait 30
                set was $::tacky_calls::RESTART_LEFT_MS
                set ::tacky_calls::RESTART_LEFT_MS 0
                media_settle_ms 10 {
                    media_answer_pings 0 result
                    media_wait 40
                    set out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                    mockrtc::fire $pc connectionState state connected
                    mockrtc::stats $pc {rtpPacketsReceived 700}
                    media_wait 150
                } 150
                set ::tacky_calls::RESTART_LEFT_MS $was
                lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}] [dict exists [calls_state] $sid]
            }
        }
        set out
    } -result {0 0 1}

test media-a-failed-path-has-longer-with-any-peer {our engine said failed and the peer, not known to follow restarts, answers: PATH_FAILED_SETTLE_MS more before the offer, none where the path is back by then} \
    {*}$media_env -body {
        set out {}
        set was $::tacky_calls::RESTART_LEFT_MS
        set ::tacky_calls::RESTART_LEFT_MS 0
        media_with_restart {
            foreach back {0 1} {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                mockrtc::fire $pc connectionState state connected
                set had [llength [mockrtc::calls restart-ice]]
                media_settle_ms 10 {
                    mockrtc::fire $pc connectionState state failed
                    media_answer_pings 0 result
                    media_wait 50
                    lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                    if {$back} { mockrtc::fire $pc connectionState state connected }
                    media_wait 200
                    lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                } 150
                c.calls hangup -sid $sid
            }
        }
        set ::tacky_calls::RESTART_LEFT_MS $was
        set out
    } -result {0 1 0 0}

test media-active-once-where-media-comes-before-connected {the peer's media comes back first and the engine says connected after it: one <Active>} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::stats $pc {rtpPacketsReceived 500}
        mockrtc::fire $pc connectionState state connected
        set ::_emitted {}
        media_watch_fast {
            mockrtc::fire $pc connectionState state disconnected
            media_wait 30
            mockrtc::stats $pc {rtpPacketsReceived 600}
            media_wait 30
            mockrtc::fire $pc connectionState state connected
            mockrtc::stats $pc {rtpPacketsReceived 700}
            media_wait 40
        }
        list [lmap e [calls_events] { lindex $e 0 }] [dict get [calls_state] $sid state]
    } -result {{<Warning> <Active>} active}

test media-a-call-that-ends-while-the-peer-is-asked {hung up before the ping's answer, while the path has its moment, or while a server's answer is waited over: nothing is left running, no ping and no error after} \
    {*}$media_env -body {
        set out {}
        media_with_restart {
            foreach how {"" result service-unavailable} {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                mockrtc::fire $pc connectionState state connected
                set had [llength [mockrtc::calls restart-ice]]
                media_settle_ms 20 {
                    mockrtc::fire $pc connectionState state failed
                    if {$how ne ""} { media_answer_pings 0 $how }
                    set at [llength [c.conn get_written]]
                    c.calls hangup -sid $sid
                    if {$how eq ""} { media_answer_pings 0 result }
                    media_wait 50
                }
                lappend out [expr {[llength [mockrtc::calls restart-ice]] - $had}] [media_answer_pings $at ""] [calls_state]
            }
        }
        set out
    } -result {0 0 {} 0 0 {} 0 0 {}}

test media-an-ice-restart-with-another-fingerprint-fails-closed {the peer's new ICE credentials come with a DTLS fingerprint other than the session's: the call fails, and the restart is given to no engine} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state connected
            set had [llength [mockrtc::calls set-local-description]]
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw {
                j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body EE:FF
            }]
        }
        list [expr {[llength [mockrtc::calls set-local-description]] - $had}] [calls_state] [lindex [calls_events] end 0]
    } -result {0 {} <Failed>}

test media-a-ping-answered-just-in-time {a peer not known to follow restarts answers the ping as RESTART_WAIT_MS runs out: the restart follows all the same, with its own wait, and with no answer to it the call ends then} \
    {*}$media_env -body {
        set was $::tacky_calls::PATH_SETTLE_MS
        media_watch_fast {
            lassign {150 100} ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::PATH_SETTLE_MS
            try {
                set sid [media_live_caller]
                set pc [media_pc $sid]
                media_with_restart {
                    mockrtc::fire $pc connectionState state connected
                    set had [llength [mockrtc::calls restart-ice]]
                    mockrtc::fire $pc connectionState state failed
                    media_wait 100
                    foreach w [c.conn get_written] {
                        if {[xsearch $w jingle -get @action] ne "session-info"} continue
                        c.conn feed [j iq -type result -from [xsearch $w -get @to] -to user@test.example.com/res -id [xsearch $w -get @id]]
                    }
                    set out {}
                    foreach ms {75 60 200} {
                        media_wait $ms
                        lappend out [dict exists [calls_state] $sid] [expr {[llength [mockrtc::calls restart-ice]] - $had}]
                    }
                }
            } finally { set ::tacky_calls::PATH_SETTLE_MS $was }
        }
        set out
    } -result {1 0 1 1 0 1}

test media-interruption-on-a-backend-counting-no-rtp-is-as-before {a backend that counts no RTP (-1) takes the pc's connected at its word: <Active> at once} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::stats $pc {rtpPacketsReceived -1}
        mockrtc::fire $pc connectionState state connected
        media_watch_fast {
            mockrtc::fire $pc connectionState state disconnected
            media_wait 30
            mockrtc::fire $pc connectionState state connected
        }
        list [lindex [calls_events] end 0] [dict get [lindex [c.calls list] 0] state]
    } -result {<Active> active}

# A transport-info whose transport names a ufrag but no pwd.
proc media_ti_ufrag_only {sid ufrag} {
    j iq -type set -from $::MEDIA_PEER -to user@test.example.com -id ti8 {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag $ufrag {
                    j candidate -foundation 9 -component 1 -protocol udp -priority 2122260223 \
                        -ip 192.0.2.9 -port 9999 -type host -generation 0 -id c9 -network 0
                }
            }
        }
    }
}

test media-candidate-with-the-ufrag-but-no-pwd-is-applied {a trickled candidate whose transport repeats the peer's ufrag without its pwd is handed to the agent, with no restart warned} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti_ufrag_only $sid def]
        list [media_written] \
            [llength [mockrtc::calls add-remote-candidate]] \
            [llength [lsearch -all -index 0 [calls_events] <Warning>]]
    } -result {{{result {}}} 1 0}

test media-ufrag-without-pwd-is-no-restart-on-an-iceRestart-backend {on a backend with iceRestart, the peer's ufrag without its pwd starts no restart and its candidate is applied} \
    {*}$media_env -body {
        set sid [media_live_caller]
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti_ufrag_only $sid def]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set applied [lindex [mockrtc::calls set-remote-description] end]
        list [media_opt $applied -type] \
            [llength [mockrtc::calls add-remote-candidate]] \
            [dict get [calls_state] $sid restarting]
    } -result {answer 1 0}

test media-unknown-ufrag-without-pwd-is-skipped {candidates under a ufrag other than the peer's, without a pwd, go to no agent and start no restart} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti_ufrag_only $sid other]
        list [media_written] \
            [llength [mockrtc::calls add-remote-candidate]] \
            [llength [lsearch -all -index 0 [calls_events] <Warning>]] \
            [dict get [calls_state] $sid restarting]
    } -result {{{result {}}} 0 0 0}

test media-fingerprint-in-transport-info-completes-the-offer \
    {an offer with no fingerprint takes the one a transport-info brings before it is applied, and counts it for the SAS} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-fp1 $::MEDIA_PEER]
        c.calls accept -sid tk-fp1
        set iq [media_session_initiate tk-fp1 $::MEDIA_PEER]
        set iq [string map {{fingerprint} {nofingerprint}} $iq]
        c.conn feed $iq
        c.conn feed [media_ti tk-fp1 $::MEDIA_PEER abc xyzxyzxyzxyz {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body EE:FF
        }]
        media_answer_extdisco
        set sdp [media_opt [lindex [mockrtc::calls set-remote-description] end] -sdp]
        list [lsearch -inline -glob [split [string map {"\r" ""} $sdp] "\n"] a=fingerprint:*] \
            [dict get [calls_state] tk-fp1 dtls_remote]
    } -result {{a=fingerprint:sha-256 EE:FF} EE:FF}

test media-fingerprint-changed-in-transport-info-fails-closed \
    {a transport-info carrying a fingerprint other than the description's fails the call with security-error} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body 66:66
        }]
        set term [xsearch [calls_last_iq] jingle -get node]
        list [lindex [media_written] 0] [xsearch $term reason * -get tag] [dict exists [calls_state] $sid]
    } -result {{result {}} security-error 0}

test media-description-fingerprint-other-than-the-transport-infos-fails-closed \
    {a description whose fingerprint differs from the one a transport-info gave first is a security-error} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body EE:FF
        }]
        set security [lsearch -all -inline -index 0 [calls_events] <Security>]
        c.conn clear
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set term [xsearch [calls_last_iq] jingle -get node]
        list [lmap e $security {dict get [lrange $e 1 end] -dtls_remote}] \
            [lrange [media_written] 0 1] [xsearch $term reason * -get tag] \
            [llength [mockrtc::calls set-remote-description]] \
            [dict exists [calls_state] $sid]
    } -result {EE:FF {{result {}} {set session-terminate}} security-error 0 0}

test media-description-repeating-the-transport-infos-fingerprint-is-accepted \
    {a description repeating the transport-info's fingerprint is accepted} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body EE:FF
        }]
        c.conn clear
        c.conn feed [string map {CC:DD ee:ff} [media_session_accept $sid $::MEDIA_PEER]]
        set applied [lindex [mockrtc::calls set-remote-description] end]
        list [media_written] [dict get [calls_state] $sid accepted] \
            [dict get [calls_state] $sid dtls_remote] \
            [llength [lsearch -all -index 0 [calls_events] <Security>]] \
            [lsearch -inline -glob [split [string map {"\r" ""} [media_opt $applied -sdp]] "\n"] a=fingerprint:*]
    } -result {{{result {}}} 1 ee:ff 1 {a=fingerprint:sha-256 ee:ff}}

test media-candidates-trickled-before-the-callers-pc-are-applied-after-the-accept \
    {candidates trickled before the caller's pc exists are applied after the session-accept} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
        # The callee trickles twice while our ICE servers are still being fetched.
        c.conn feed [media_transport_info $sid $::MEDIA_PEER]
        c.conn feed [string map {192.0.2.7 192.0.2.8} [media_transport_info $sid $::MEDIA_PEER]]
        set buffered [llength [dict get [calls_state] $sid pending_remote_candidates]]
        media_answer_extdisco
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        set before [llength [mockrtc::calls add-remote-candidate]]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list $buffered $before \
            [lmap c [mockrtc::calls add-remote-candidate] {lrange $c 1 end}] \
            [dict exists [calls_state] $sid pending_remote_candidates]
    } -result {2 0 {{-candidate {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} -mid audio} {-candidate {candidate:7 1 udp 2122260223 192.0.2.8 7777 typ host} -mid audio}} 0}

test media-candidates-trickled-before-the-accept-are-applied-after-it \
    {candidates trickled after the caller's pc exists but before the accept are applied after it} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        # The callee trickles twice after our offer went out, before its accept.
        c.conn feed [media_transport_info $sid $::MEDIA_PEER]
        c.conn feed [string map {192.0.2.7 192.0.2.8} [media_transport_info $sid $::MEDIA_PEER]]
        set buffered [llength [dict get [calls_state] $sid pending_remote_candidates]]
        set before [llength [mockrtc::calls add-remote-candidate]]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list $buffered $before \
            [lmap c [mockrtc::calls add-remote-candidate] {lrange $c 1 end}] \
            [dict exists [calls_state] $sid pending_remote_candidates]
    } -result {2 0 {{-candidate {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} -mid audio} {-candidate {candidate:7 1 udp 2122260223 192.0.2.8 7777 typ host} -mid audio}} 0}

# -- XEP-0353 <finish/> --

proc media_finish_sent {} {
    set out {}
    foreach w [c.conn get_written] {
        set f [xsearch $w finish -ns urn:xmpp:jingle-message:0 -get node]
        if {$f eq ""} continue
        lappend out [list [xsearch $w -get @to] [xsearch $f -get @id] [xsearch $f reason * -get tag] \
            [expr {[xsearch $w store -ns urn:xmpp:hints -get node] ne ""}]]
    }
    return $out
}

test media-hangup-sends-finish {a session we hang up is terminated, then finished to the peer's resource with success and the store hint} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls hangup -sid $sid
        string map [list $sid SID] [media_finish_sent]
    } -result {{peer@example.com/phone SID success 1}}

test media-failed-session-finishes-with-connectivity-error {a session whose media fails is finished with connectivity-error} \
    {*}$media_env -body {
        set sid [media_live_caller]
        mockrtc::fire [media_pc $sid] connectionState state failed
        lindex [media_finish_sent] 0 2
    } -result connectivity-error

test media-no-finish-before-a-session {a call that never reached Jingle is retracted, not finished} \
    {*}$media_env -body {
        set sid [c.calls start -to peer@example.com]
        c.calls hangup -sid $sid
        media_finish_sent
    } -result {}

test media-finish-from-the-peer-ends-the-call {a <finish/> from the peer ends a session still held here, with no terminate of ours} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [calls_jmi_in finish $sid $::MEDIA_PEER]
        list [dict exists [calls_state] $sid] [lindex [lindex [calls_events] end] 0] \
            [lsearch -all -index 1 [media_written] session-terminate]
    } -result {0 <Ended> {}}

test media-finish-from-a-stranger-is-ignored {a <finish/> from anyone but the session's resource changes nothing} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [calls_jmi_in finish $sid peer@example.com/laptop]
        c.conn feed [calls_jmi_in finish $sid stranger@example.com/x]
        dict exists [calls_state] $sid
    } -result 1

test media-failed-twice-while-the-restart-runs {the old path's `failed` again while our ICE restart waits for its answer is the old path's: the call goes on, one restart asked} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        media_with_restart {
            mockrtc::fire $pc connectionState state connected
            mockrtc::fire $pc connectionState state failed
            calls_probed $sid
            mockrtc::fire $pc connectionState state failed
        }
        list [dict exists [calls_state] $sid] [llength [mockrtc::calls restart-ice]] [lsearch -index 0 [calls_events] <Failed>]
    } -result {1 1 -1}

test media-candidate-of-a-line-with-no-credentials-of-its-own {under BUNDLE a candidate named by a line our description gives no credentials goes with the session's} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
        mockrtc::fire [media_pc $sid] iceCandidate candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" mid video
        list [xsearch [media_jingle_sent] content -get @name] [xsearch [media_jingle_sent] content transport -get {@ufrag @pwd}]
    } -result {video {abc xyzxyzxyzxyz}}

test media-a-seal-with-nothing-in-it-in-a-transport-info {a transport-info whose sealed fingerprint carries no <encrypted/> fails the call closed} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns $::tacky_jingle::NS_OMEMO_DTLS -hash sha-256 -setup active
        }]
        list [xsearch [calls_last_iq] jingle reason * -get tag] [lindex [calls_events] end end] [dict exists [calls_state] $sid]
    } -result {security-error {sealed fingerprint carries no <encrypted/>} 0}

test media-an-accept-asking-for-more-stays-inside-the-offer {the peer's accept may narrow who sends, not widen it: a content we offered to send on alone stays so} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] localDescription sdp [string map {a=sendrecv a=sendonly} $::MEDIA_OFFER_SDP] sdpType offer
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set c [dict get [calls_state] $sid contents audio]
        list [dict get $c senders] [dict get $c negotiated]
    } -result {initiator initiator}

test media-hold-and-mute-said-once {a hold or a mute that is so already sends nothing; a medium there is none of is an error} \
    {*}$media_env -body {
        set sid [media_live_caller]
        foreach - {1 2} { c.calls set_hold -sid $sid -on 1; c.calls set_mute -sid $sid -on 1 -media audio }
        list [lmap i [media_session_infos] { lindex $i 0 }] [catch {c.calls set_mute -sid $sid -on 1 -media smell} err] $err
    } -result {{hold mute} 1 {set_mute: -media must be audio or video}}

test media-preferences-of-calls-with-nothing-to-set {a new camera, volume or device while a voice call is up and another only rings the peer sets what there is and raises nothing} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls start -to other@example.com
        c.calls apply_preferred_camera -id cam9
        c.calls apply_volume -kind capture -volume 0.3
        c.calls apply_preferred_device -kind capture -id mic9
        list [llength [mockrtc::calls set-video-device]] [media_volume capture] \
            [lmap c [mockrtc::calls set-audio-device] { list [lindex $c 0] [media_opt $c -id] }]
    } -match glob -result {0 0.3 {{* mic9}}}

# -- What waits, and what the engine or the store will not do --

# An omemo that seals for the devices in ::ms_rids, or is not ready, and
# trusts by ::ms_trust; everything else is the real one's.
set seal_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    mockrtc::reset
    set ::ms_rids {}
    set ::ms_ready 1
    set ::ms_trust ""
    set ::ms_step $::tacky_calls::KEY_WAIT_STEP_MS
    set ::tacky_calls::KEY_WAIT_STEP_MS 5
    rename ::c.omemo ::c.omemo.real
    proc ::c.omemo {method args} {
        switch -- $method {
            usable - usableAnnounced { return 1 }
            listed_device_id { return 9 }
            prepareDevice { return }
            trustOf { return $::ms_trust }
            encryptFor {
                if {!$::ms_ready} { return -code error -errorcode TACKY_OMEMO_NOT_READY "not ready" }
                return [j encrypted -ns eu.siacs.conversations.axolotl { j header { foreach r $::ms_rids { j key -rid $r } } }]
            }
        }
        ::c.omemo.real $method {*}$args
    }
} -extra-cleanup {
    set ::tacky_calls::KEY_WAIT_STEP_MS $::ms_step
    catch {rename ::c.omemo {}}
    catch {rename ::c.omemo.real ::c.omemo}
}]

# Our call to a peer whose proceed announced device 7, its offer made.
proc media_sealed_offer {} {
    set sid [c.calls start -to peer@example.com]
    set m [calls_jmi_in proceed $sid $::MEDIA_PEER]
    set node [lindex [dict get $m children] 0]
    dict lappend node children [j device -ns $::tacky_jingle::NS_OMEMO_DTLS -id 7]
    dict set m children [list $node]
    c.conn feed $m
    media_answer_extdisco
    c.conn clear
    mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
    return $sid
}
proc media_actions {} {
    lmap w [c.conn get_written] { if {[set a [xsearch $w jingle -get @action]] eq ""} continue; set a }
}

test media-an-offer-waits-for-a-key-of-unknown-trust {sealed, but not for the device that announced itself, whose key has not come (no trust known): the offer waits, and goes once it is sealed for it} \
    {*}$seal_env -body {
        set ::ms_rids 3
        set sid [media_sealed_offer]
        media_wait 15
        set early [media_actions]
        set ::ms_rids {3 7}
        media_wait 30
        list $early [media_actions] [dict exists [calls_state] $sid]
    } -result {{} session-initiate 1}

test media-an-offer-does-not-wait-for-a-key-declined {the same with a device the user declined: failed at once, the peer told no more than security-error} \
    {*}$seal_env -body {
        set ::ms_rids 3
        set ::ms_trust untrusted
        set sid [media_sealed_offer]
        set term [xsearch [calls_last_iq] jingle -get node]
        list [media_actions] [xsearch $term reason * -gather tag] [dict exists [calls_state] $sid] [lindex [calls_events] end end]
    } -result {session-terminate security-error 0 {peer@example.com is on a device (7) whose OMEMO key you declined}}

test media-an-offer-whose-key-never-comes-fails {no key within KEY_WAIT_STEPS: failed, never sent unsealed} \
    {*}$seal_env -body {
        set ::ms_ready 0
        set sid [media_sealed_offer]
        media_wait 250
        list [media_actions] [dict exists [calls_state] $sid] [lindex [calls_events] end 0]
    } -result {session-terminate 0 <Failed>}

test media-gone-again-while-its-packets-are-awaited {connected after an interruption, and gone again before a packet came: no <Active>, no restart asked for a silent path; the next connect looks anew} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::stats $pc {rtpPacketsReceived 500}
        mockrtc::fire $pc connectionState state connected
        media_watch_fast {
            mockrtc::fire $pc connectionState state disconnected
            media_wait 30
            mockrtc::fire $pc connectionState state connected
            set n [llength [calls_events]]
            mockrtc::fire $pc connectionState state disconnected
            media_wait 60
            set out [list [lmap e [lrange [calls_events] $n end] { lindex $e 0 }] [llength [mockrtc::calls restart-ice]]]
            mockrtc::fire $pc connectionState state connected
            mockrtc::stats $pc {rtpPacketsReceived 501}
            media_wait 30
        }
        lappend out [lindex [calls_events] end 0] [dict get [calls_state] $sid state]
    } -result {<Warning> 0 <Active> active}

test media-an-ice-restart-that-does-not-read {the peer's new credentials make no description: a <Warning>, the call as it was and no restart held open} \
    {*}$media_env -body {
        set sid [media_live_caller]
        dict set ::tacky::media::Caps iceRestart 1
        rename ::jinglesdp::to_sdp ::media_to_sdp
        proc ::jinglesdp::to_sdp {args} { error "no such line" }
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally {
            dict set ::tacky::media::Caps iceRestart 0
            rename ::jinglesdp::to_sdp {}
            rename ::media_to_sdp ::jinglesdp::to_sdp
        }
        list [lindex [calls_events] end end] [dict get [calls_state] $sid restarting] [expr {[calls_timer $sid restart] ne ""}]
    } -result {{ICE restart not applied: no such line} 0 0}

test media-a-row-that-cannot-be-written {the history refuses the call's row: the host hears its end all the same and the call is gone} \
    {*}$media_env -body {
        rename ::c.message ::c.message.real
        proc ::c.message {method args} {
            if {$method eq "log_call"} { error "disk full" }
            ::c.message.real $method {*}$args
        }
        try {
            set sid [media_live_caller]
            c.calls hangup -sid $sid
        } finally {
            rename ::c.message {}
            rename ::c.message.real ::c.message
        }
        list [lindex [calls_events] end 0] [calls_state] [calls_logged peer@example.com]
    } -result {<Ended> {} {}}

test media-closing-ends-the-others-when-one-will-not {the client goes and one call cannot be ended properly (its driver is gone): it is dropped, the others still end} \
    {*}$media_env -body {
        set good [media_live_caller]
        set calls [lindex [lsearch -all -inline [c.calls.record info vars] *::Calls] 0]
        set $calls [dict merge [dict create broken [dict replace [dict get [set $calls] $good] driver gone pc -1]] [set $calls]]
        set n [llength [calls_events]]
        c.calls EndAll
        list [dict keys [calls_state]] [lmap e [lrange [calls_events] $n end] { list [lindex $e 0] [expr {[dict get [lrange $e 1 end] -sid] eq $good}] }]
    } -result {{} {{<Ended> 1}}}

# -- Parts a suite had not reached --

test media-a-session-ended-while-it-rings {the caller's session-terminate for a call that still rings here ends it: declined for a decline or a busy, else missed, failed for a fault} \
    {*}$media_env -body {
        set out {}
        foreach {sid why} {tk-rt1 success tk-rt2 decline tk-rt3 busy tk-rt4 general-error} {
            c.conn feed [calls_jmi_in propose $sid $::MEDIA_PEER]
            c.conn feed [j iq -type set -from $::MEDIA_PEER -to user@test.example.com/res -id t$sid {
                j #as-is [jingle_terminate_payload $sid $why]
            }]
            lappend out [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]
        }
        set out
    } -result {missed declined declined failed}

test media-a-retract-once-the-session-came-ends-nothing {after the caller's session-initiate its <retract/> is not the call's end: the session's terminate is} \
    {*}$media_env -body {
        media_callee tk-rs1
        c.conn feed [calls_jmi_in retract tk-rs1 $::MEDIA_PEER]
        dict exists [calls_state] tk-rs1
    } -result 1

test media-mute-of-a-content-the-call-has-not {a <mute/> naming no content of the session is bad-request, nothing of the stanza applied; an unnamed one is both media's} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set out {}
        foreach p [list [j mute -ns $::MEDIA_INFO -creator initiator -name nosuch] [j mute -ns $::MEDIA_INFO]] {
            c.conn feed [media_action session-info $sid $::MEDIA_PEER "j hold -ns $::MEDIA_INFO; [list j #as-is $p]"]
            set row [lindex [c.calls list] 0]
            lappend out [media_error_condition [calls_last_iq]] [dict get $row peer_held] \
                [dict get $row peer_audio_muted] [dict get $row peer_video_muted]
        }
        set out
    } -result {bad-request 0 0 0 {} 1 1 1}

test media-content-remove-of-what-is-not-there {a content-remove, content-modify or transport-info naming a content the session has not, or another creator's, is bad-request and changes nothing} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set out {}
        foreach action {content-remove content-modify transport-info} {
            foreach {creator name} {initiator nosuch responder audio} {
                c.conn feed [media_action $action $sid $::MEDIA_PEER \
                    [list j content -creator $creator -name $name -senders both]]
                lappend out [media_error_condition [calls_last_iq]]
            }
        }
        lappend out [dict get [calls_state] $sid contents audio removed]
    } -result {bad-request bad-request bad-request bad-request bad-request bad-request 0}

test media-errors-that-only-warn {a refused volume and a video receiver that did not open are warnings, the call going on} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        set n [llength [calls_events]]
        mockrtc::fire $pc error op setAudioVolume kind capture reason "no gain" fatal 0
        mockrtc::fire $pc error op attachVideoReceiver reason "no decoder" fatal 0
        list [lmap e [lrange [calls_events] $n end] { lrange $e end end }] [dict exists [calls_state] $sid] \
            [dict get [calls_state] $sid vtrack]
    } -result {{{{input volume rejected: no gain}} {{video receiver: no decoder}}} 1 -1}

test media-a-restart-the-backend-will-not-take {the backend refuses the peer's description under new credentials: the call is as it was and the next restart is followed} \
    {*}$media_env -body {
        set sid tk-irx
        media_callee $sid
        mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType answer
        dict set ::tacky::media::Caps iceRestart 1
        try {
            rename ::tacky::media::setRemoteDescription ::media_srd
            proc ::tacky::media::setRemoteDescription {pc args} {
                ::tacky::media::emit $pc error op setRemoteDescription reason "bad line" sdpType answer fatal 0
                ::tacky::media::emit $pc error op setRemoteDescription reason "bad line" sdpType answer fatal 1
            }
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
            set after [list [dict exists [calls_state] $sid] [dict get [calls_state] $sid restarting]]
            rename ::tacky::media::setRemoteDescription {}
            rename ::media_srd ::tacky::media::setRemoteDescription
            c.conn feed [media_ti $sid $::MEDIA_PEER newu3 newpwnewpwnewp3 $::MEDIA_RESTART_CAND]
        } finally {
            dict set ::tacky::media::Caps iceRestart 0
            if {[info commands ::media_srd] ne ""} {
                rename ::tacky::media::setRemoteDescription {}
                rename ::media_srd ::tacky::media::setRemoteDescription
            }
        }
        list $after [dict get [calls_state] $sid restarting] \
            [regexp {a=ice-ufrag:newu3} [media_opt [lindex [mockrtc::calls set-remote-description] end] -sdp]]
    } -result {{1 0} 1 1}

test media-a-second-fingerprint-after-the-sas-fails-closed {a transport-info with the known fingerprint on one content and another one beside it, the SAS already shown, is a key swapped under the session} \
    {*}$media_env -body {
        set sid [media_live_caller]
        dict set [lindex [lsearch -all -inline [c.calls.record info vars] *::Calls] 0] $sid contents video \
            {creator initiator media video senders both negotiated both removed 0 screen {}}
        c.conn feed [media_action transport-info $sid $::MEDIA_PEER {
            foreach {name fp} {audio CC:DD video 77:77} {
                j content -creator initiator -name $name {
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body $fp
                    }
                }
            }
        }]
        list [xsearch [calls_last_iq] jingle reason * -get tag] [dict exists [calls_state] $sid]
    } -result {security-error 0}

test media-hold-keeps-new-volumes-off {volumes changed while the call is on hold are applied when it is taken off, not before} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.calls set_hold -sid $sid -on 1
        ::tacky audio set_volume -kind capture -volume 0.4
        ::tacky audio set_volume -kind playback -volume 0.6
        set held [media_volumes]
        c.calls set_hold -sid $sid -on 0
        list $held [media_volumes]
    } -result {{0.0 0.0} {0.4 0.6}}

# The peer ending $sid with a session-terminate whose <reason/> is $reason.

# -- The peer's side failed --
#
# A peer whose media or negotiation broke ends the session naming the fault
# (XEP-0166 §7.4, XEP-0353 §3.5), and the call fails on this side too
# instead of reading as hung up or unanswered.

test media-a-session-ended-while-it-rings-is-a-missed-call {the caller's session-terminate for a call that still rings here is a call missed, and told as one; not where it says the call was declined, nor for one we answered} \
    {*}$media_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -sid] [dict get $args -reason] }}}
        set out {}
        foreach {sid why answered} {tk-mt1 success 0 tk-mt2 decline 0 tk-mt3 success 1} {
            c.conn feed [calls_jmi_in propose $sid $::MEDIA_PEER]
            if {$answered} { c.calls accept -sid $sid }
            c.conn feed [j iq -type set -from $::MEDIA_PEER -to user@test.example.com/res -id t$sid {
                j #as-is [jingle_terminate_payload $sid $why]
            }]
            lappend out [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]
        }
        list $out $::missed
    } -result {{missed declined missed} {tk-mt1 retracted}}

# The peer ending $sid with a session-terminate whose <reason/> is $reason.
proc media_terminate {sid reason} {
    c.conn feed [j iq -type set -from $::MEDIA_PEER -to user@test.example.com -id st-$sid {
        j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
            j reason { j $reason }
        }
    }]
}

# The last call event: its name, its -outcome and its -reason ("" for <Ended>).
proc media_last_end {} {
    set ev [lindex [calls_events] end]
    set fields [lrange $ev 1 end]
    list [lindex $ev 0] [dict get $fields -outcome] [dict getdef $fields -reason ""]
}

test media-finish-naming-a-fault-fails-a-connected-call {a <finish/> from the peer naming connectivity-error fails a call that had connected, in the event and in the chat} \
    {*}$media_env -body {
        set sid [media_live_caller]
        mockrtc::fire [media_pc $sid] connectionState state connected
        c.conn feed [calls_jmi_in finish $sid $::MEDIA_PEER connectivity-error]
        list [media_last_end] [lindex [calls_logged peer@example.com] 0 0] \
            [dict exists [calls_state] $sid]
    } -result {{<Failed> failed {the peer reported connectivity-error}} failed 0}

test media-finish-naming-a-fault-fails-an-answered-call-that-never-connected {a peer that answered, then finished with connectivity-error before media connected, leaves a failed call, not an unanswered one} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [calls_jmi_in finish $sid $::MEDIA_PEER connectivity-error]
        string map [list $sid SID] [list [media_last_end] [calls_logged peer@example.com]]
    } -result {{<Failed> failed {the peer reported connectivity-error}} {{failed out 0 0 SID}}}

test media-finish-naming-a-fault-fails-the-callee-too {the callee hearing the caller's connectivity-error finish fails the call rather than missing it} \
    {*}$media_env -body {
        media_callee tk-pf1
        c.conn feed [calls_jmi_in finish tk-pf1 $::MEDIA_PEER connectivity-error]
        list [media_last_end] [calls_logged peer@example.com]
    } -result {{<Failed> failed {the peer reported connectivity-error}} {{failed in 0 0 tk-pf1}}}

test media-finish-with-success-is-still-a-hang-up {a <finish/> from the peer with success ends a connected call as before} \
    {*}$media_env -body {
        set sid [media_live_caller]
        mockrtc::fire [media_pc $sid] connectionState state connected
        c.conn feed [calls_jmi_in finish $sid $::MEDIA_PEER success]
        list [media_last_end] [lindex [calls_logged peer@example.com] 0 0]
    } -result {{<Ended> ended {}} ended}

test media-failed-call-answers-the-peer-with-connectivity-error {a call failed by the peer's finish says so in our own finish, and says nothing more} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [calls_jmi_in finish $sid $::MEDIA_PEER connectivity-error]
        string map [list $sid SID] [list [media_finish_sent] \
            [lsearch -all -index 1 [media_written] session-terminate]]
    } -result {{{peer@example.com/phone SID connectivity-error 1}} {}}

test media-terminate-naming-a-fault-fails-the-call {every XEP-0166 fault on the peer's session-terminate fails the call, connected or not} \
    {*}$media_env -body {
        set out {}
        foreach reason {connectivity-error failed-application failed-transport general-error
                        incompatible-parameters media-error security-error timeout
                        unsupported-applications unsupported-transports} {
            foreach connected {0 1} {
                set sid [media_live_caller]
                if {$connected} {
                    mockrtc::fire [media_pc $sid] connectionState state connected
                }
                media_terminate $sid $reason
                lassign [media_last_end] ev outcome why
                if {$ev ne "<Failed>" || $outcome ne "failed"
                        || $why ne "the peer reported $reason"} {
                    lappend out [list $reason $connected $ev $outcome $why]
                }
            }
        }
        set out
    } -result {}

test media-terminate-without-a-fault-is-not-a-failure {a session-terminate naming no fault ends the call as before: hung up once connected, declined before (busy for busy)} \
    {*}$media_env -body {
        set out {}
        foreach reason {success decline busy cancel gone expired alternative-session} {
            set sid [media_live_caller]
            media_terminate $sid $reason
            lappend out [lrange [media_last_end] 0 1]
        }
        set sid [media_live_caller]
        mockrtc::fire [media_pc $sid] connectionState state connected
        media_terminate $sid success
        lappend out [lrange [media_last_end] 0 1]
    } -result {{<Ended> declined} {<Ended> declined} {<Ended> busy} {<Ended> declined} {<Ended> declined} {<Ended> declined} {<Ended> declined} {<Ended> ended}}

# -- calls stats (since 1.3.0) --

test media-stats-of-no-such-call-is-an-error {stats for a sid this account holds no call for says so} \
    {*}$media_env -body {
        list [catch {c.calls stats -sid tk-nope} err] $err
    } -result {1 {stats: no such call tk-nope}}

test media-stats-before-media-is-the-call-alone {a call that has no pc yet (ringing) answers its sid, backend and state, no measure} \
    {*}$media_env -body {
        c.conn feed [calls_jmi_in propose tk-st1 $::MEDIA_PEER]
        c.calls stats -sid tk-st1
    } -result {sid tk-st1 backend datachannel state ringing}

test media-stats-reads-the-backend-and-leaves-out-what-it-does-not-measure {a live call's stats are the backend's in our names: levels clamped, -1 counters and an empty address left out, the selected pair's candidate types and transport read from its candidates} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set pc [media_pc $sid]
        mockrtc::fire $pc connectionState state connected
        mockrtc::stats $pc [dict create connectionState connected \
            localCandidate "candidate:1 1 UDP 2122260223 192.0.2.1 50000 typ host" \
            remoteCandidate "candidate:2 1 udp 1686052607 198.51.100.7 61000 typ srflx raddr 10.0.0.2 rport 61000" \
            localAddress 192.0.2.1:50000 remoteAddress "" \
            rtpPacketsSent 250 rtpBytesSent 20000 rtpPacketsReceived 248 rtpBytesReceived 19840 \
            rtpPacketsLost 2 rtpRemotePacketsLost -1 jitterMs 3.5 rttMs -1 \
            audioLevelSent 0.25 audioLevelReceived 1.5 \
            videoFramesSent -1 videoFramesReceived -1 videoWidthReceived 0 videoHeightReceived 0 videoFpsReceived 0]
        set st [c.calls stats -sid $sid]
        lsort -stride 2 $st
    } -match glob -result {audio_level_received 1.0 audio_level_sent 0.25 backend datachannel bytes_received 19840 bytes_sent 20000 connection connected jitter_ms 3.5 local_address 192.0.2.1:50000 local_candidate_type host packets_lost 2 packets_received 248 packets_sent 250 remote_candidate_type srflx sid tk-* state active transport udp}

test media-stats-of-a-backend-that-measures-nothing {a backend that answers no measure and no reported level: the call alone, never a guess} \
    {*}$media_env -body {
        set sid [media_live_caller]
        lsort -stride 2 [c.calls stats -sid $sid]
    } -match glob -result {backend datachannel sid tk-* state *}

test media-stats-take-the-levels-the-host-reported {the host app's or the page's reported levels stand in for the backend's} \
    {*}$media_env -body {
        set sid [media_live_caller]
        ::tacky::media::emit [media_pc $sid] audioLevel local 0.5 remote 0.125
        set st [c.calls stats -sid $sid]
        list [dict get $st audio_level_sent] [dict get $st audio_level_received]
    } -result {0.5 0.125}

test media-stats-video-while-it-flows {the peer's decoded picture and frame rate are given while its video flows, the frame counts beside them} \
    {*}$media_env -body {
        set sid [media_live_caller]
        mockrtc::stats [media_pc $sid] [dict create videoFramesSent 300 videoFramesReceived 290 \
            videoWidthReceived 640 videoHeightReceived 480 videoFpsReceived 30]
        lsort -stride 2 [dict remove [c.calls stats -sid $sid] sid state backend]
    } -result {video_fps 30.0 video_frames_received 290 video_frames_sent 300 video_height 480 video_width 640}

# -- A gateway's SAS (calls.tcl, "A gateway's SAS") --

set MEDIA_GW_EMOJI [list \U0001f40c \U0001f536 \U0001f30a \U0001f474]

proc media_gw_sas {sid emoji} {
    set sas [j sas -ns https://ns.another.im/jingle/gateway-sas/0 -network telegram {
        foreach e $emoji { j emoji -body $e }
    }]
    media_action session-info $sid $::MEDIA_PEER [list j #as-is $sas]
}

# Answer the disco#info the module asked of the peer's domain, as a
# gateway (category gateway) or a plain server; 1 when there was one.
proc media_answer_domain_info {category} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @to] eq "example.com"
                && [xsearch $w query -ns http://jabber.org/protocol/disco#info -get node] ne ""} {
            set id [xsearch $w -get @id]
        }
    }
    if {$id eq ""} { return 0 }
    c.conn feed [j iq -type result -from example.com -to user@test.example.com/res -id $id {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category $category -type [expr {$category eq "gateway" ? "telegram" : "im"}]
        }
    }]
    return 1
}

proc media_security_sas {} {
    lmap e [lsearch -all -inline -index 0 [calls_events] <Security>] {
        set d [lrange $e 1 end]
        list [dict get $d -sas] [dict get $d -sas_emoji] [dict get $d -sas_names]
    }
}

# The roster has the gateway $domain, registered with ("none": not).
proc media_own_gateway {{subscription both} {domain example.com}} {
    c.conn feed [j iq -type set -id gwr-[incr ::media_gwr] {
        j query -ns jabber:iq:roster { j item -jid $domain -subscription $subscription }
    }]
}

# Our call to peer@example.com, the domain answered as $category before the
# peer proceeds, then live; its <Security> events.
proc media_gateway_live_caller {category} {
    set sid [c.calls start -to peer@example.com]
    set asked [media_answer_domain_info $category]
    c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
    media_answer_extdisco
    c.conn clear
    mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
    c.conn feed [media_session_accept $sid $::MEDIA_PEER]
    c.conn clear
    return [list $sid $asked]
}

# Our call to peer@example.com, live, its domain not heard: {sid, the id of the
# question}.
proc media_untold_live_caller {} {
    set sid [c.calls start -to peer@example.com]
    set id [calls_domain_question]
    c.conn feed [calls_jmi_in proceed $sid $::MEDIA_PEER]
    media_answer_extdisco
    mockrtc::fire [media_pc $sid] localDescription sdp $::MEDIA_OFFER_SDP sdpType offer
    c.conn feed [media_session_accept $sid $::MEDIA_PEER]
    c.conn clear
    return [list $sid $id]
}

test media-gateway-sas-replaces-the-dtls-one \
    {a gateway's session-info SAS is acked and, once its domain has said it is a gateway, is the call's SAS in <Security> and list; a second one changes nothing} \
    {*}$media_env -body {
        media_own_gateway
        lassign [media_untold_live_caller] sid id
        set dtls [lindex [media_security_sas] end]
        c.conn feed [media_gw_sas $sid $::MEDIA_GW_EMOJI]
        set ack [media_written]
        set untold [lindex [media_security_sas] end]
        calls_domain_answers $id gateway
        set ev [lindex [media_security_sas] end]
        set row [lindex [c.calls list] 0]
        c.conn clear
        c.conn feed [media_gw_sas $sid [list \U0001f600]]
        list [llength [lindex $dtls 0]] $ack $untold \
            [expr {$ev eq [list {} $::MEDIA_GW_EMOJI {{} {} {} {}}]}] \
            [expr {[dict get $row sas_emoji] eq $::MEDIA_GW_EMOJI && [dict get $row sas] eq ""}] \
            [media_written] [expr {[lindex [media_security_sas] end] eq $ev}]
    } -result {0 {{result {}}} {{} {} {}} 1 1 {{result {}}} 1}

test media-gateway-sas-from-a-non-gateway-is-ignored \
    {a SAS session-info from a peer whose domain is not a gateway is acked and leaves the DTLS SAS} \
    {*}$media_env -body {
        lassign [media_gateway_live_caller server] sid asked
        set before [media_security_sas]
        c.conn feed [media_gw_sas $sid $::MEDIA_GW_EMOJI]
        set row [lindex [c.calls list] 0]
        list $asked [expr {[media_security_sas] eq $before}] [llength [dict get $row sas]] \
            [expr {[dict get $row sas_emoji] ne $::MEDIA_GW_EMOJI}]
    } -result {1 1 7 1}

test media-gateway-sas-malformed-is-bad-request \
    {a SAS session-info with no emoji, more than eight, or an empty one is bad-request} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set out {}
        foreach emoji [list {} [lrepeat 9 x] [list a {} b]] {
            c.conn feed [media_gw_sas $sid $emoji]
            lappend out [media_jingle_error [calls_last_written]]
        }
        lappend out [media_answer_domain_info gateway]
    } -result {{bad-request {}} {bad-request {}} {bad-request {}} 0}

test media-gateway-sas-old-namespace-is-unsupported \
    {a gateway SAS under the retired urn:tacky name (tackygram before 0.5.0-rc6) is unsupported-info and changes nothing: 1.3 reads https://ns.another.im alone} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set before [media_security_sas]
        set sas [j sas -ns urn:tacky:jingle:gateway-sas:0 -network telegram {
            foreach e $::MEDIA_GW_EMOJI { j emoji -body $e }
        }]
        c.conn feed [media_action session-info $sid $::MEDIA_PEER [list j #as-is $sas]]
        list [media_jingle_error [calls_last_written]] [expr {[media_security_sas] eq $before}] \
            [media_answer_domain_info gateway]
    } -result {{feature-not-implemented unsupported-info} 1 0}

test media-gateway-sas-before-our-fingerprint-holds \
    {a gateway's SAS taken before both fingerprints are known is what <Security> carries once they are} \
    {*}$media_env -body {
        media_own_gateway
        c.conn feed [calls_jmi_in propose tk-gw1 $::MEDIA_PEER]
        set id [calls_domain_question]
        c.calls accept -sid tk-gw1
        c.conn feed [media_session_initiate tk-gw1 $::MEDIA_PEER]
        media_answer_extdisco
        c.conn feed [media_gw_sas tk-gw1 $::MEDIA_GW_EMOJI]
        calls_domain_answers $id gateway
        mockrtc::fire [media_pc tk-gw1] localDescription sdp [string map {actpass active} $::MEDIA_OFFER_SDP] sdpType answer
        set evs [media_security_sas]
        list [llength $evs] [lsort -unique [lmap e $evs { expr {$e eq [list {} $::MEDIA_GW_EMOJI {{} {} {} {}}]} }]]
    } -result {2 1}

# -- A gateway's user (calls.tcl LearnGateway): no SAS of ours --

proc media_security_gateway {} {
    lmap e [lsearch -all -inline -index 0 [calls_events] <Security>] {
        dict get [lrange $e 1 end] -gateway
    }
}

test media-gateway-sas-of-a-gateway-not-ours-is-ignored \
    {a domain that calls itself a gateway and that this account did not register with: its SAS is acked and not shown, and no emoji are; nor is one for a peer with an OMEMO device of its own, whoever the domain is} \
    {*}$media_env -body {
        set out {}
        foreach {subscription omemo} {none 0 from 0 both 1 both 0} {
            set ::_emitted {}
            media_own_gateway $subscription
            rename c.omemo media_real_omemo
            proc c.omemo {args} [string map [list OMEMO $omemo] {
                if {[lindex $args 0] eq "PeerSupport"} { return [expr {OMEMO ? "yes" : "no"}] }
                uplevel 1 [list media_real_omemo {*}$args]
            }]
            try {
                calls_forget_domains
                lassign [media_gateway_live_caller gateway] sid
                c.conn feed [media_gw_sas $sid $::MEDIA_GW_EMOJI]
                lappend out [media_written] [llength [lindex [media_security_sas] end 1]] \
                    [lindex [media_security_gateway] end]
                c.calls hangup -sid $sid
            } finally {
                rename c.omemo {}
                rename media_real_omemo c.omemo
            }
        }
        set out
    } -result {{{result {}}} 0 telegram {{result {}}} 0 telegram {{result {}}} 0 telegram {{result {}}} 4 telegram}

test media-gateway-peer-shows-no-sas-of-ours \
    {a call to a gateway's user (its domain a gateway) shows no SAS of ours until the gateway's emoji come, in <Security> and list, with the gateway's type} \
    {*}$media_env -body {
        media_own_gateway
        lassign [media_gateway_live_caller gateway] sid asked
        set before [list [media_security_sas] [media_security_gateway]]
        set row [lindex [c.calls list] 0]
        c.conn feed [media_gw_sas $sid $::MEDIA_GW_EMOJI]
        set after [lindex [media_security_sas] end]
        list $asked $before [dict get $row gateway] [dict get $row sas_emoji] \
            [expr {$after eq [list {} $::MEDIA_GW_EMOJI {{} {} {} {}}]}] [media_written]
    } -result {1 {{{{} {} {}}} telegram} telegram {} 1 {{result {}}}}

test media-plain-peer-keeps-its-sas \
    {a peer whose domain is a plain server keeps the seven emoji, and no gateway} \
    {*}$media_env -body {
        lassign [media_gateway_live_caller server] sid asked
        set ev [lindex [lsearch -all -inline -index 0 [calls_events] <Security>] end]
        set row [lindex [c.calls list] 0]
        list $asked [llength [dict get [lrange $ev 1 end] -sas]] [dict get [lrange $ev 1 end] -gateway] \
            [dict get $row gateway] [llength [dict get $row sas_emoji]]
    } -result {1 7 {} {} 7}

test media-gateway-known-late-takes-the-sas-back \
    {the domain has not said what it is when the call is up: no emoji; told a gateway's, none of ours, with its type; told a server's, <Security> again with the seven} \
    {*}$media_env -body {
        set out {}
        foreach what {gateway server} {
            set ::_emitted {}
            calls_forget_domains
            lassign [media_untold_live_caller] sid id
            set before [media_security_sas]
            calls_domain_answers $id $what
            lappend out $before [lmap e [lrange [media_security_sas] 1 end] { llength [lindex $e 0] }] [media_security_gateway]
            c.calls hangup -sid $sid
        }
        set out
    } -result {{{{} {} {}}} 0 {{} telegram} {{{} {} {}}} 7 {{} {}}}

test media-gateway-sas-of-a-domain-that-will-not-say {the peer's domain refuses the disco#info: the emoji it sent are acked and change nothing} \
    {*}$media_env -body {
        set sid [media_live_caller]
        set dtls [lindex [media_security_sas] end]
        c.conn clear
        c.conn feed [media_gw_sas $sid {X Y}]
        foreach w [c.conn get_written] {
            if {[xsearch $w -get @to] ne "example.com"} continue
            c.conn feed [j iq -type error -from example.com -to user@test.example.com/res -id [xsearch $w -get @id] { j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }]
        }
        list [expr {[lindex [media_security_sas] end] eq $dtls}] [dict get [lindex [c.calls list] 0] gateway]
    } -result {1 {}}

mockrtc::uninstall
