# Unit tests for the media half of taco_calls: the ::tacky::media::datachannel::rtc callbacks, the SDP
# that goes out on them, and teardown. Runs against tacky::mockrtc, so no
# peer connection or audio device is involved.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set media_env [tacky_env -mock conn -capture-emit 1 -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -taco ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set MEDIA_PEER peer@example.com/phone

# libdatachannel hands us an offer carrying header extensions and
# transport-cc feedback that rtc-ma does not honour on the wire.
set MEDIA_OFFER_SDP "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid\r\na=extmap-allow-mixed\r\na=rtcp-fb:111 transport-cc\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

mockrtc::install

# -- Helpers --

# The libdatachannel pc behind a call, for driving mockrtc directly. The
# module itself only ever sees the tacky::media handle.
proc media_pc {sid} {
    return [::tacky::media::datachannel::pc-id \
        [dict get [dict get [calls_state] $sid] pc]]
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
        dict get [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::new] 0] -ice-servers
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
        dict get [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::new] 0] -ice-servers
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
        dict get [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::new] 0] -ice-servers
    } -result {stun:stun.example.com:3478}

# -- Offer and answer --

test media-offer-becomes-session-initiate {a local offer ships as session-initiate} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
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
        mockrtc::fire [media_pc tk-m1] local-description $::MEDIA_OFFER_SDP answer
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
        mockrtc::fire [media_pc $sid] local-candidate \
            "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" ""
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
        mockrtc::fire [media_pc tk-m2] local-candidate \
            "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" audio
        set jingle [media_jingle_sent]
        list \
            [xsearch $jingle -get @responder] \
            [xsearch $jingle -get @initiator]
    } -result {user@test.example.com/res {}}

test media-candidate-unusable-is-not-sent {a candidate we cannot parse is dropped} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] local-candidate "candidate:1 1 udp" ""
        c.conn get_written
    } -result {}

# -- Connection state --

test media-connected-emits-active {a connected pc surfaces as <Active>} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] state-change connected
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict get [dict get [calls_state] $sid] state]]
    } -result {{<Active> -sid SID} active}

test media-list-active {a connected call is the one live state only media can reach} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] state-change connected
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
        mockrtc::fire [media_pc $sid] state-change failed
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Failed> -sid SID -outcome failed -direction out -duration_ms 0 -video 0 -reason {media path failed (ICE/DTLS)}} 0}

test media-closed-ends-call {a closed pc surfaces as <Ended> and forgets the call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] state-change closed
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Ended> -sid SID -outcome failed -direction out -duration_ms 0 -video 0} 0}

# -- Teardown --

test media-teardown-frees-rtcma-before-pc {audio handles are destroyed before the pc} \
    {*}$media_env -body {
        set sid [media_caller]
        c.calls hangup -sid $sid
        set capturer [mockrtc::first ::tacky::media::datachannel::audio::capturer::destroy]
        set player   [mockrtc::first ::tacky::media::datachannel::audio::player::destroy]
        set close    [mockrtc::first ::tacky::media::datachannel::rtc::pc::close]
        set delete   [mockrtc::first ::tacky::media::datachannel::rtc::pc::delete]
        list \
            [expr {$capturer >= 0 && $capturer < $close}] \
            [expr {$player   >= 0 && $player   < $close}] \
            [expr {$close < $delete}]
    } -result {1 1 1}

test media-teardown-clears-callbacks-first {queued callbacks are unhooked before close} \
    {*}$media_env -body {
        set sid [media_caller]
        set pc [media_pc $sid]
        c.calls hangup -sid $sid
        set cleared {}
        foreach entry [mockrtc::log] {
            if {[string match ::tacky::media::datachannel::rtc::pc::on-* [lindex $entry 0]]
                    && [lindex $entry 2] eq ""} {
                lappend cleared [lindex $entry 0]
            }
        }
        list [llength $cleared] \
            [expr {[lsearch -exact $cleared ::tacky::media::datachannel::rtc::pc::on-state-change] >= 0}] \
            [expr {[mockrtc::first ::tacky::media::datachannel::rtc::pc::close] > 0}]
    } -result {5 1 1}

# -- Track attachment --

test media-track-attaches-once {a second on-track does not attach a second time} \
    {*}$media_env -body {
        media_callee tk-m3
        set pc [media_pc tk-m3]
        mockrtc::fire $pc track 555
        set afterFirst [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::new]]
        mockrtc::fire $pc track 556
        list $afterFirst [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::new]] \
            [dict get [dict get [calls_state] tk-m3] track]
    } -result {1 1 555}

# Unlike `mockrtc::fire $pc track 555` above, remoteTrack carries its own
# mid + description, simulating a real peer's own numbered mid scheme.

test media-ontrack-video-numeric-mid \
    {a video track with a peer-numbered mid ("0") dispatches to rtc-mv, not rtc-ma} \
    {*}$media_env -body {
        media_callee tk-m3v
        set pc [media_pc tk-m3v]
        set tr [mockrtc::remoteTrack "0" "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\n"]
        mockrtc::fire $pc track $tr
        list \
            [expr {[dict get [dict get [calls_state] tk-m3v] vtrack] eq $tr}] \
            [dict get [dict get [calls_state] tk-m3v] track] \
            [llength [mockrtc::calls ::tacky::media::datachannel::video::receiver::attach]] \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::attach]]
    } -result {1 -1 1 0}

test media-ontrack-audio-numeric-mid \
    {an audio track with a peer-numbered mid ("1") dispatches to rtc-ma, not rtc-mv} \
    {*}$media_env -body {
        media_callee tk-m3a
        set pc [media_pc tk-m3a]
        set tr [mockrtc::remoteTrack "1" "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"]
        mockrtc::fire $pc track $tr
        list \
            [expr {[dict get [dict get [calls_state] tk-m3a] track] eq $tr}] \
            [dict get [dict get [calls_state] tk-m3a] vtrack] \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::attach]] \
            [llength [mockrtc::calls ::tacky::media::datachannel::video::receiver::attach]]
    } -result {1 -1 1 0}

test media-input-device-falls-back {an unusable mic warns and falls back to the default} \
    {*}$media_env -body {
        ::tacky audio set_preferred_device -kind capture -id mic9
        mockrtc::fail ::tacky::media::datachannel::audio::capturer::new "device gone" "-device-id mic9"
        set sid [media_caller]
        string map [list $sid SID] [list \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::new]] \
            [lindex [calls_events] end]]
    } -result {2 {<Warning> -sid SID -reason {input device unavailable, using default}}}

# The rtc-ma calls for one side made after log index $from, by short name.
proc media_side_calls {which from} {
    set out {}
    foreach entry [lrange [mockrtc::log] $from end] {
        set cmd [lindex $entry 0]
        if {[string match ::tacky::media::datachannel::audio::${which}::* $cmd]} {
            lappend out [namespace tail $cmd]
        }
    }
    return $out
}

test media-output-unopenable-warns {with no speaker at all the call warns and runs on with the mic} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::new "no device" "*"
        set sid [media_caller]
        set events [calls_events]
        string map [list $sid SID] [list \
            [lindex $events end] \
            [llength [lsearch -all -index 0 $events <Failed>]] \
            [dict exists [calls_state] $sid] \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::player::attach]] \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::attach]]]
    } -result {{<Warning> -sid SID -reason {output device could not be opened: no device}} 0 1 0 1}

test media-output-start-fails-destroys-device {a speaker that opens and attaches but will not start is destroyed, not leaked, and the call warns} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::start "device busy"
        set from [llength [mockrtc::log]]
        set sid [media_caller]
        string map [list $sid SID] [list [media_side_calls player $from] \
            [expr {[lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::destroy] 0 0]
                   eq [lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::attach] 0 0]}] \
            [lindex [calls_events] end]]
    } -result {{new attach start destroy} 1 {<Warning> -sid SID -reason {output device could not be opened: player start failed: device busy}}}

test media-output-late-open {picking a speaker mid-call opens the side that had none, on the call's track} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::new "no device" "-device-id {}"
        set sid [media_caller]
        set from [llength [mockrtc::log]]
        c.calls set_devices -sid $sid -output spk2
        list [media_side_calls player $from] \
            [lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::new] end] \
            [expr {[lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::attach] 0 1]
                   eq [lindex [mockrtc::calls ::tacky::media::datachannel::audio::capturer::attach] 0 1]}]
    } -result {{new attach start set-volume} {-device-id spk2} 1}

test media-input-late-open {picking a mic mid-call opens the side that had none} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::capturer::new "no device" "-device-id {}"
        set sid [media_caller]
        set from [llength [mockrtc::log]]
        c.calls set_devices -sid $sid -input mic2
        media_side_calls capturer $from
    } -result {new attach start set-volume}

test media-late-open-fails-retries {a late open that fails warns and is tried again on the next pick} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::new "no device" "*"
        set sid [media_caller]
        c.calls set_devices -sid $sid -output spk2
        set warning [lindex [calls_events] end]
        set from [llength [mockrtc::log]]
        c.calls set_devices -sid $sid -output spk3
        string map [list $sid SID] [list $warning \
            [media_side_calls player $from]]
    } -result {{<Warning> -sid SID -reason {output device unavailable: no device}} {new new}}

test media-late-open-takes-volume {a side opened late gets the volume set while it was missing} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::new "no device" "-device-id {}"
        set sid [media_caller]
        set from [llength [mockrtc::log]]
        c.calls apply_volume -kind playback -volume 0.25
        set before [media_side_calls player $from]
        c.calls set_devices -sid $sid -output spk2
        list $before [lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::set-volume] end 1]
    } -result {{} 0.25}

test media-teardown-one-sided {hanging up with a side never opened destroys only the other} \
    {*}$media_env -body {
        mockrtc::fail ::tacky::media::datachannel::audio::player::new "no device" "*"
        set sid [media_caller]
        c.calls hangup -sid $sid
        list [llength [mockrtc::calls ::tacky::media::datachannel::audio::capturer::destroy]] \
            [llength [mockrtc::calls ::tacky::media::datachannel::audio::player::destroy]] \
            [dict exists [calls_state] $sid]
    } -result {1 0 0}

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
            [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate] \
            [dict exists [calls_state] tk-m4 pending_remote_candidates]
    } -result {1 {{101 {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} audio}} 0}

# -- Device switching --

test media-setdevices-warns-on-failure {a mic that will not reopen warns and keeps the call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fail ::tacky::media::datachannel::audio::capturer::reopen "busy"
        c.calls set_devices -sid $sid -input other
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {input device unavailable: busy}} 1}

# -- Rejected signaling --

test media-accept-rejected-warns {a rejected session-accept warns without touching the live call} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fail ::tacky::media::datachannel::rtc::pc::set-remote-description "invalid state" "* answer"
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set resp [calls_last_written]
        string map [list $sid SID] [list \
            [lindex [calls_events] end] \
            [xsearch $resp -get @type] \
            [media_error_condition $resp] \
            [dict exists [calls_state] $sid]]
    } -result {{<Warning> -sid SID -reason {session-accept rejected: invalid state}} error not-acceptable 1}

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
        [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description]]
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
        mockrtc::fail ::tacky::media::datachannel::rtc::pc::set-remote-description "invalid state" "* offer"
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
        mockrtc::fail ::tacky::media::datachannel::rtc::pc::add-remote-candidate "invalid candidate"
        c.conn feed [media_session_initiate tk-m7 $::MEDIA_PEER]
        media_answer_extdisco
        list \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]] \
            [dict exists [calls_state] tk-m7 pending_remote_candidates] \
            [dict exists [calls_state] tk-m7]
    } -result {1 0 1}

test media-live-candidate-rejected-still-acks \
    {a rejected live candidate is skipped and the iq is still acked} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fail ::tacky::media::datachannel::rtc::pc::add-remote-candidate "invalid candidate"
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
    set sdp [lindex [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description] end] 1]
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
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]]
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

test media-content-add-is-acked-and-rejected {a content-add is acknowledged, then rejected by name, since a call cannot renegotiate} \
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        c.conn clear
        c.conn feed [media_action content-modify $sid $::MEDIA_PEER {
            j content -creator initiator -name audio -senders responder
        }]
        list [media_written] \
            [lindex [mockrtc::calls ::tacky::media::datachannel::audio::capturer::set-volume] end end] \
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
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description]]
    } -result {{{error {}} {set session-terminate}} 0 0}

test media-session-accept-twice-is-out-of-order {a second session-accept is out of order, not applied again} \
    {*}$media_env -body {
        set sid [media_caller]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list [media_jingle_error [calls_last_written]] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description]]
    } -result {{unexpected-request out-of-order} 1}

test media-crossing-initiate-with-the-higher-sid-loses \
    {an initiate for a sid we never saw, crossing ours to the same resource, is a tie-break when its sid is higher, unknown-session when lower} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        c.conn feed [media_session_initiate "${sid}z" $::MEDIA_PEER]
        set higher [media_jingle_error [calls_last_written]]
        c.conn feed [media_session_initiate "tk-" $::MEDIA_PEER]
        list $higher [media_jingle_error [calls_last_written]]
    } -result {{conflict tie-break} {item-not-found unknown-session}}

# -- Hold and mute (XEP-0167 session-info) --

# A caller whose session-initiate went out and was accepted.
proc media_live_caller {{offer ""}} {
    if {$offer eq ""} { set offer $::MEDIA_OFFER_SDP }
    set sid [media_caller]
    mockrtc::fire [media_pc $sid] local-description $offer offer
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

proc media_volumes {} {
    list [lindex [mockrtc::calls ::tacky::media::datachannel::audio::capturer::set-volume] end end] \
        [lindex [mockrtc::calls ::tacky::media::datachannel::audio::player::set-volume] end end]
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

test media-mute-needs-a-session-and-the-medium \
    {set_mute before the session exists, of a medium the call lacks, or of no call is an error} \
    {*}$media_env -body {
        set sid [media_caller]
        set out [list [catch {c.calls set_mute -sid $sid -on 1} e] $e]
        set live [media_live_caller]
        lappend out [catch {c.calls set_mute -sid $live -on 1 -media video} e] $e
        lappend out [catch {c.calls set_hold -sid tk-nosuch -on 1} e] $e
        string map [list $sid SID $live LIVE] $out
    } -result {1 {set_mute: call SID has no session yet} 1 {set_mute: call LIVE has no video} 1 {set_hold: no such call tk-nosuch}}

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
        mockrtc::fire [media_pc $sid] local-description $offer offer
        c.conn clear
        c.calls set_video -sid $sid -on 0
        list [media_session_infos] \
            [lindex [mockrtc::calls ::tacky::media::datachannel::video::sender::set-enabled] end end] \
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        mockrtc::fire [media_pc $sid] local-candidate \
            "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" audio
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
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]] \
            [lindex [calls_events] end]]
    } -result {{{result {}}} 0 {<Warning> -sid SID -reason {the peer restarted ICE; this media backend cannot follow}}}

test media-ice-restart-is-followed {on a backend with iceRestart, new credentials re-apply the peer's description as an offer, and our answer's credentials go back in a transport-info} \
    {*}$media_env -body {
        set sid [media_live_caller]
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti $sid $::MEDIA_PEER newu newpwnewpwnewpw $::MEDIA_RESTART_CAND]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set applied [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description] end]
        set sdp [split [string map {"\r" ""} [lindex $applied 1]] "\n"]
        c.conn clear
        set answer [string map {ice-ufrag:abc ice-ufrag:ours2 ice-pwd:xyzxyzxyzxyz ice-pwd:ourpw2ourpw2} $::MEDIA_OFFER_SDP]
        mockrtc::fire [media_pc $sid] local-description $answer answer
        set ti [media_jingle_sent]
        list [lindex $applied 2] [expr {"a=ice-ufrag:newu" in $sdp}] \
            [expr {"a=candidate:9 1 udp 2122260223 192.0.2.9 9999 typ host generation 1" in $sdp}] \
            [expr {"a=fingerprint:sha-256 CC:DD" in $sdp}] \
            [media_written] [xsearch $ti content transport -get {@ufrag @pwd}] \
            [llength [xsearch $ti content transport candidate -gather node]]
    } -result {offer 1 1 1 {{set transport-info}} {ours2 ourpw2ourpw2} 0}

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
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]] \
            [llength [lsearch -all -index 0 [calls_events] <Warning>]]
    } -result {{{result {}}} 1 0}

test media-ufrag-without-pwd-is-no-restart-on-an-iceRestart-backend {on a backend with iceRestart, the peer's ufrag without its pwd starts no restart and its candidate is applied} \
    {*}$media_env -body {
        set sid [media_live_caller]
        dict set ::tacky::media::Caps iceRestart 1
        try {
            c.conn feed [media_ti_ufrag_only $sid def]
        } finally { dict set ::tacky::media::Caps iceRestart 0 }
        set applied [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description] end]
        list [lindex $applied 2] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]] \
            [dict get [calls_state] $sid restarting]
    } -result {answer 1 0}

test media-unknown-ufrag-without-pwd-is-skipped {candidates under a ufrag other than the peer's, without a pwd, go to no agent and start no restart} \
    {*}$media_env -body {
        set sid [media_live_caller]
        c.conn feed [media_ti_ufrag_only $sid other]
        list [media_written] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]] \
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
        set sdp [lindex [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description] end] 1]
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body EE:FF
        }]
        set security [lsearch -all -inline -index 0 [calls_events] <Security>]
        c.conn clear
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        set term [xsearch [calls_last_iq] jingle -get node]
        list [lmap e $security {dict get [lrange $e 1 end] -dtls_remote}] \
            [lrange [media_written] 0 1] [xsearch $term reason * -get tag] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description]] \
            [dict exists [calls_state] $sid]
    } -result {EE:FF {{result {}} {set session-terminate}} security-error 0 0}

test media-description-repeating-the-transport-infos-fingerprint-is-accepted \
    {a description repeating the transport-info's fingerprint is accepted} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        c.conn feed [media_ti $sid $::MEDIA_PEER def defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body EE:FF
        }]
        c.conn clear
        c.conn feed [string map {CC:DD ee:ff} [media_session_accept $sid $::MEDIA_PEER]]
        set applied [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description] end]
        list [media_written] [dict get [calls_state] $sid accepted] \
            [dict get [calls_state] $sid dtls_remote] \
            [llength [lsearch -all -index 0 [calls_events] <Security>]] \
            [lsearch -inline -glob [split [string map {"\r" ""} [lindex $applied 1]] "\n"] a=fingerprint:*]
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
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        set before [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list $buffered $before \
            [lmap c [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate] {lrange $c 1 end}] \
            [dict exists [calls_state] $sid pending_remote_candidates]
    } -result {2 0 {{{candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} audio} {{candidate:7 1 udp 2122260223 192.0.2.8 7777 typ host} audio}} 0}

test media-candidates-trickled-before-the-accept-are-applied-after-it \
    {candidates trickled after the caller's pc exists but before the accept are applied after it} \
    {*}$media_env -body {
        set sid [media_caller]
        mockrtc::fire [media_pc $sid] local-description $::MEDIA_OFFER_SDP offer
        # The callee trickles twice after our offer went out, before its accept.
        c.conn feed [media_transport_info $sid $::MEDIA_PEER]
        c.conn feed [string map {192.0.2.7 192.0.2.8} [media_transport_info $sid $::MEDIA_PEER]]
        set buffered [llength [dict get [calls_state] $sid pending_remote_candidates]]
        set before [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate]]
        c.conn feed [media_session_accept $sid $::MEDIA_PEER]
        list $buffered $before \
            [lmap c [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-remote-candidate] {lrange $c 1 end}] \
            [dict exists [calls_state] $sid pending_remote_candidates]
    } -result {2 0 {{{candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host} audio} {{candidate:7 1 udp 2122260223 192.0.2.8 7777 typ host} audio}} 0}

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
        mockrtc::fire [media_pc $sid] state-change failed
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

mockrtc::uninstall
