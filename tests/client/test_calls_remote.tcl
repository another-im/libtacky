# Unit tests for the `remote` media backend behind tacky_calls: `-media remote`,
# where the peer connection lives on the far end of the JSON pipe (a browser
# page) and this module trades it SDP and candidate strings
# (tacky/media/media_remote.tcl). No mock rtc is installed on purpose: any
# path that still reached the native binding (::tacky::media::rtc::*, absent
# from a webrtc build and opened by no backend here) would throw and fail the
# test.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers

set remote_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -backend-args {-media remote -media-sfu-caps iceRestart}]

set REMOTE_PEER peer@example.com/phone

# What Chromium's createOffer produces for one audio transceiver: numeric
# mid, BUNDLE, msid, header extensions, transport-cc and every codec it has.
set CHROME_OFFER [join [list \
    "v=0" \
    "o=- 4611731400430051336 2 IN IP4 127.0.0.1" \
    "s=-" \
    "t=0 0" \
    "a=group:BUNDLE 0" \
    "a=extmap-allow-mixed" \
    "a=msid-semantic: WMS s1" \
    "m=audio 9 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126" \
    "c=IN IP4 0.0.0.0" \
    "a=rtcp:9 IN IP4 0.0.0.0" \
    "a=ice-ufrag:abcd" \
    "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" \
    "a=ice-options:trickle" \
    "a=fingerprint:sha-256 AA:BB:CC:DD" \
    "a=setup:actpass" \
    "a=mid:0" \
    "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level" \
    "a=extmap:4 urn:ietf:params:rtp-hdrext:sdes:mid" \
    "a=sendrecv" \
    "a=msid:s1 t1" \
    "a=rtcp-mux" \
    "a=rtpmap:111 opus/48000/2" \
    "a=rtcp-fb:111 transport-cc" \
    "a=fmtp:111 minptime=10;useinbandfec=1" \
    "a=rtpmap:0 PCMU/8000" \
    "a=ssrc:1234 cname:abc" \
    "a=ssrc:1234 msid:s1 t1" \
    ""] "\r\n"]

set CHROME_CANDIDATE "candidate:842163049 1 udp 1677729535 192.0.2.5 51000 typ srflx raddr 10.0.0.2 rport 51000 generation 0 ufrag abcd network-cost 999"

# -- Helpers --

proc remote_session_initiate {sid from} {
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

proc remote_session_accept {sid from} {
    j iq -type set -from $from -to user@test.example.com -id sa1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid {
            j content -creator initiator -name 0 {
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

proc remote_transport_info {sid from} {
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

# Answer the XEP-0215 request; with -services, advertise STUN and TURN.
proc remote_answer_extdisco {{services 0}} {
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
        j services -ns urn:xmpp:extdisco:2 {
            if {$services} {
                j service -type stun -host stun.example.com -port 3478
                j service -type turn -host turn.example.com -port 3478 \
                    -transport udp -username user -password p/ss=
            }
            if {$services == 2} {
                # Bare IPv6 literals, as XEP-0215 carries them.
                j service -type stun -host 2001:db8:805:5400:: -port 5478
                j service -type turn -host 2001:db8:805:5400:: -port 5478 \
                    -transport udp -username user -password p/ss=
            }
        }
    }]
}

# Caller with the far side asked for a pc. Leaves the events of getting there
# in place unless told to clear them.
proc remote_caller {{services 0} {clear 1}} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::REMOTE_PEER]
    remote_answer_extdisco $services
    remote_follows $sid $::remote_says
    c.conn clear
    if {$clear} { set ::_emitted {} }
    return $sid
}
# Whether the peer is known to follow restarts: 1, as if it had restarted in
# this call already, or 0.
set remote_says 1
proc remote_follows {sid follows} { c.calls.record set $sid followed $follows }

proc remote_callee {sid} {
    c.conn feed [calls_jmi_in propose $sid $::REMOTE_PEER]
    c.calls accept -sid $sid
    c.conn feed [remote_session_initiate $sid $::REMOTE_PEER]
}

proc remote_jingle_sent {} {
    return [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
}

# The events, sids replaced, and any SDP reduced to its ufrag so a result
# stays readable.
proc remote_events {sid} {
    set out {}
    foreach e [calls_events] {
        # The SAS event has a suite of its own (test_calls_omemo.tcl); here
        # it would put seven emoji into every expected list.
        if {[lindex $e 0] eq "<Security>"} continue
        set e [string map [list $sid SID] $e]
        if {[dict exists [lrange $e 1 end] -sdp]} {
            set sdp [dict get [lrange $e 1 end] -sdp]
            regexp {a=ice-ufrag:(\S+)} $sdp -> ufrag
            set e [lreplace $e 0 end {*}[lreplace [lrange $e 0 end] \
                [expr {[lsearch -exact $e -sdp] + 1}] \
                [expr {[lsearch -exact $e -sdp] + 1}] "ufrag=$ufrag"]]
        }
        lappend out $e
    }
    return $out
}

# -- The page restarts ICE --

# The path fails, the peer answers the ping and the path stays gone.
proc remote_gone {sid} {
    c.calls media_state -sid $sid -state failed
    calls_probed $sid
}
# A call up, by the caller or the callee; $offer new ICE credentials for the
# page's next description.
proc remote_up {caller} {
    if {$caller} {
        set sid [remote_caller]
        c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type offer
        c.conn feed [remote_session_accept $sid $::REMOTE_PEER]
    } else {
        set sid tk-restart[incr ::remote_calls]
        remote_callee $sid
        remote_answer_extdisco
        remote_follows $sid $::remote_says
        c.calls local_description -sid $sid -type answer \
            -sdp [string map {a=setup:actpass a=setup:active a=mid:0 a=mid:audio "BUNDLE 0" "BUNDLE audio"} $::CHROME_OFFER]
    }
    c.calls media_state -sid $sid -state connected
    c.conn clear
    set ::_emitted {}
    return $sid
}
proc remote_new_sdp {ufrag {caller 1}} {
    set sdp [string map [list abcd $ufrag] $::CHROME_OFFER]
    if {$caller} { return $sdp }
    string map {a=setup:actpass a=setup:active a=mid:0 a=mid:audio "BUNDLE 0" "BUNDLE audio"} $sdp
}
proc remote_new_credentials {sid name ufrag} {
    c.conn feed [j iq -type set -from $::REMOTE_PEER -to user@test.example.com -id ti-$ufrag {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name $name {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag $ufrag -pwd newnewnewnew
            }
        }
    }]
}
proc remote_ufrag_noted {sid} { lindex [dict get [calls_state] $sid remote_ice] 1 0 }
# The transport-infos sent, each its content and ufrag.
proc remote_ufrags_sent {} {
    set out {}
    foreach w [c.conn get_written] {
        set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "transport-info"} {
            lappend out [list [xsearch $jg content -get @name] [xsearch $jg content transport -get @ufrag]]
        }
    }
    return $out
}

test remote-the-caller-restarts-ice {the caller's path fails: the page is asked for an offer under new credentials, once, they go to the peer, whose own come back to the page as the answer, and the call goes on, <Warning> and <Active> once each; ended, it is asked for none} \
    {*}$remote_env -body {
        set sid [remote_up 1]
        c.calls media_state -sid $sid -state disconnected
        remote_gone $sid
        c.calls media_state -sid $sid -state failed
        c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
        set out [list [remote_ufrags_sent]]
        remote_new_credentials $sid 0 new2
        c.calls media_state -sid $sid -state connected
        lappend out [lmap e [remote_events $sid] { lrange $e 0 end-2 }]
        set ::_emitted {}
        c.calls hangup -sid $sid
        c.calls media_state -sid $sid -state failed
        lappend out [lsearch -index 0 [calls_events] <MediaRestartIce>]
    } -result {{{0 ours2}} {{<Warning> -sid SID} <MediaRestartIce> {<MediaRemote> -sid SID -sdp ufrag=new2} {<Active> -sid SID}} -1}

test remote-the-callee-follows-an-ice-restart {the caller's new credentials reach the callee's page as an offer, and those of its answer go back; no <MediaRestartIce>} \
    {*}$remote_env -body {
        set sid [remote_up 0]
        remote_new_credentials $sid audio new2
        c.calls media_state -sid $sid -state failed
        c.calls local_description -sid $sid -type answer -sdp [remote_new_sdp ours2 0]
        c.calls media_state -sid $sid -state connected
        list [lmap e [remote_events $sid] { lindex $e 0 }] [remote_ufrags_sent] [dict get [calls_state] $sid restarting]
    } -result {{<MediaRemote> <Warning> <Active>} {{audio ours2}} 0}

test remote-the-callee-restarted-ice-first {the callee's new credentials reach the caller, who asks its page for an offer under new ones and answers it with the callee's} \
    {*}$remote_env -body {
        set sid [remote_up 1]
        remote_new_credentials $sid 0 new2
        set out [list [remote_events $sid]]
        set ::_emitted {}
        c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
        lappend out [remote_events $sid] [remote_ufrags_sent] [dict get [calls_state] $sid restarting]
    } -result {{{<MediaRestartIce> -sid SID}} {{<MediaRemote> -sid SID -sdp ufrag=new2 -type answer}} {{0 ours2}} 0}

test remote-a-callee-that-answers-our-answer {a callee whose late answer was taken for a restart answers ours again: the third exchange is a restart of the caller's, whose answer ends it} \
    {*}$remote_env -body {
        set sid [remote_up 1]
        set out {}
        foreach n {2 3 4} {
            set ::_emitted {}
            remote_new_credentials $sid 0 new$n
            if {[lsearch -index 0 [calls_events] <MediaRestartIce>] >= 0} {
                c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours$n]
            }
            lappend out [lmap e [calls_events] { lindex $e 0 }]
        }
        lappend out [dict get [calls_state] $sid restarting] [lsort -unique [remote_ufrags_sent]]
    } -result {{<MediaRestartIce> <MediaRemote>} <MediaRestartIce> <MediaRemote> 0 {{0 ours2} {0 ours3}}}

# A candidate under credentials told before, as one side trickles it.
proc remote_candidate_under {sid name ufrag} {
    c.conn feed [j iq -type set -from $::REMOTE_PEER -to user@test.example.com -id tc-$ufrag {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name $name {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag $ufrag -pwd newnewnewnew {
                    j candidate -foundation 7 -component 1 -protocol udp \
                        -priority 2122260223 -ip 192.0.2.7 -port 7777 -type host
                }
            }
        }
    }]
}
# A page and a callee that answer each other: every <MediaRestartIce> is met by
# an offer, every offer's credentials by new ones of the peer's and a candidate
# under them. The number of offers, at most 20.
proc remote_go_round {sid n} {
    set offers 0
    while {$offers < 20 && [llength [lsearch -all -index 0 [calls_events] <MediaRestartIce>]] > $offers} {
        incr offers
        incr n
        c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours$n]
        remote_new_credentials $sid 0 new$n
        remote_candidate_under $sid 0 new$n
    }
    return $offers
}

test remote-an-answer-nobody-asked-for-runs-out {credentials of the callee's that we did not ask for, a candidate under each, and a callee that answers every offer: followed once, then a restart of ours whose answer ends it} \
    {*}$remote_env -body {
        set sid [remote_up 1]
        remote_new_credentials $sid 0 new1
        remote_candidate_under $sid 0 new1
        set offers [remote_go_round $sid 1]
        set answers [lmap e [remote_events $sid] { if {[lindex $e 0] ne "<MediaRemote>"} continue; lindex $e 4 }]
        list $offers $answers [dict get [calls_state] $sid restarting] [remote_ufrag_noted $sid]
    } -result {2 {ufrag=new1 ufrag=new3} 0 new3}

test remote-the-answer-to-our-restart-comes-late {the callee's network was gone, signalling too: our restart is given up, the path being back, and its answer comes then. It is the answer to the offer the page still has, one exchange and no more. After another offer of the page's it was not asked for} \
    {*}$remote_env -body {
        set was $::tacky_calls::RESTART_WAIT_MS
        set ::tacky_calls::RESTART_WAIT_MS 30
        set out {}
        try {
            foreach again {0 1} {
                set sid [remote_up 1]
                remote_gone $sid
                c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours1]
                c.calls media_state -sid $sid -state connected
                after 70 {set ::remote_t 1}; vwait ::remote_t
                if {$again} { c.calls local_description -sid $sid -type offer -sdp $::CHROME_OFFER }
                set ::_emitted {}
                remote_new_credentials $sid 0 new1
                remote_candidate_under $sid 0 new1
                lappend out [lmap e [remote_events $sid] { lindex $e 0 }] [remote_go_round $sid 1] [dict get [calls_state] $sid restarting]
                c.calls hangup -sid $sid
                c.conn clear
                set ::_emitted {}
            }
        } finally { set ::tacky_calls::RESTART_WAIT_MS $was }
        set out
    } -result {{<MediaRemote> <MediaCandidate>} 0 0 {<MediaRestartIce> <MediaCandidate>} 2 0}

test remote-new-credentials-have-a-limit {whatever the peer sends, on either side, we take new credentials six times in a minute; the call goes on} \
    {*}$remote_env -body {
        set out {}
        foreach caller {1 0} {
            set sid [remote_up $caller]
            set name [expr {$caller ? "0" : "audio"}]
            for {set n 1} {$n < 20} {incr n} {
                remote_new_credentials $sid $name new$n
                c.calls media_state -sid $sid -state connected
                c.calls local_description -sid $sid -type [expr {$caller ? "offer" : "answer"}] -sdp [remote_new_sdp ours$n $caller]
                after 1 {set ::remote_t 1}; vwait ::remote_t
            }
            lappend out [expr {[llength [lsort -unique [remote_ufrags_sent]]] <= 6}] [dict get [calls_state] $sid state]
            c.calls hangup -sid $sid
        }
        set out
    } -result {1 active 1 active}

test remote-two-restarts-in-a-row {two restarts of the caller's that come together: the page answers the first and then the second, and both answers go back} \
    {*}$remote_env -body {
        set sid [remote_up 0]
        remote_new_credentials $sid audio new2
        remote_new_credentials $sid audio new3
        set out [list [remote_events $sid]]
        set ::_emitted {}
        c.calls local_description -sid $sid -type answer -sdp [remote_new_sdp ours2 0]
        after 20 {set ::remote_t 1}; vwait ::remote_t
        lappend out [remote_events $sid]
        c.calls local_description -sid $sid -type answer -sdp [remote_new_sdp ours3 0]
        lappend out [remote_ufrags_sent]
    } -result {{{<MediaRemote> -sid SID -sdp ufrag=new2 -type offer}} {{<MediaRemote> -sid SID -sdp ufrag=new3 -type offer}} {{audio ours2} {audio ours3}}}

# The waits short: RESTART_WAIT_MS 60, MEDIA_DEAD_MS 400.
proc remote_fast {body} {
    set was [list $::tacky_calls::RESTART_WAIT_MS $::tacky_calls::MEDIA_DEAD_MS]
    lassign {60 400} ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::MEDIA_DEAD_MS
    try { uplevel 1 $body } finally { lassign $was ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::MEDIA_DEAD_MS }
}
proc remote_saying {what body} {
    set was $::remote_says
    set ::remote_says $what
    try { uplevel 1 $body } finally { set ::remote_says $was }
}
proc remote_wait {ms} { after $ms {set ::remote_t 1}; vwait ::remote_t }
proc remote_names {} { lmap e [calls_events] { if {[lindex $e 0] eq "<Security>"} continue; lindex $e 0 } }
proc remote_ack_all {} {
    foreach w [c.conn get_written] {
        if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get node] eq ""} continue
        c.conn feed [j iq -type result -from $::REMOTE_PEER -to user@test.example.com -id [xsearch $w -get @id]]
    }
}

test remote-a-restart-that-did-not-reconnect-is-made-again {the peer answered and the path is still gone: another restart, until MEDIA_DEAD_MS, then the call fails} \
    {*}$remote_env -body {
        remote_fast {
            set sid [remote_up 1]
            remote_gone $sid
            c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
            remote_ack_all
            remote_new_credentials $sid 0 new2
            remote_gone $sid
            remote_wait 100
            calls_probed $sid
            set out [list [remote_names]]
            c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours3]
            remote_new_credentials $sid 0 new3
            c.calls media_state -sid $sid -state connected
            lappend out [dict exists [calls_state] $sid] [dict get [calls_state] $sid broken_at]
            set ::_emitted {}
            remote_gone $sid
            for {set n 4} {$n < 14 && [dict exists [calls_state] $sid]} {incr n} {
                if {[lindex [lsearch -all -inline -not -exact [remote_names] <Warning>] end] eq "<MediaRestartIce>"} {
                    c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours$n]
                    remote_ack_all
                    remote_new_credentials $sid 0 new$n
                }
                remote_wait 50
                calls_probed $sid
            }
            lappend out [llength [lsearch -all [remote_names] <MediaRestartIce>]] [lindex [remote_names] end] [dict exists [calls_state] $sid]
        }
    } -result {{<Warning> <MediaRestartIce> <MediaRemote> <MediaRestartIce>} 1 0 3 <Failed> 0}

test remote-a-restart-nobody-acknowledged-waits {our restart did not even reach the peer, the network being gone: waited for, and not made twice; acknowledged with no credentials back, the peer knows none and the call fails as it did} \
    {*}$remote_env -body {
        remote_fast {
            set sid [remote_up 1]
            remote_gone $sid
            c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
            remote_wait 150
            set out [list [remote_names] [dict get [calls_state] $sid restarting]]
            remote_ack_all
            remote_wait 90
            lappend out [expr {"<Failed>" in [remote_names]}] [dict exists [calls_state] $sid]
        }
    } -result {{<Warning> <MediaRestartIce>} 3 1 0}

test remote-the-callee-waits-for-a-restart {the callee's path failed: a caller that restarted before in this call is waited for up to MEDIA_DEAD_MS, with one that did not the call ends at once} \
    {*}$remote_env -body {
        remote_fast {
            remote_saying 0 { set sid [remote_up 0] }
            remote_gone $sid
            set out [dict exists [calls_state] $sid]
            c.conn clear
            set ::_emitted {}
            remote_callee tk-again
            remote_answer_extdisco
            c.calls local_description -sid tk-again -type answer -sdp [remote_new_sdp abcd 0]
            c.calls media_state -sid tk-again -state connected
            remote_new_credentials tk-again audio new2
            c.calls local_description -sid tk-again -type answer -sdp [remote_new_sdp ours2 0]
            c.calls media_state -sid tk-again -state connected
            remote_gone tk-again
            remote_wait 200
            lappend out [dict exists [calls_state] tk-again]
            remote_wait 300
            lappend out [dict exists [calls_state] tk-again]
        }
    } -result {0 1 0}

# -- The engine is visible --

test remote-engine-is-reported {audio engine says remote, and owns no devices} \
    {*}$remote_env -body {
        list [tacky audio engine] [tacky audio enumerate_devices]
    } -result {remote {capture {} playback {}}}

test remote-is-the-media-backend {-media remote is the backend of that name} \
    {*}$remote_env -body {
        list [tacky media backend] [dict get [tacky media capabilities] autoAnswer] \
            [dict get [tacky media capabilities] audioDevices]
    } -result {remote 1 0}

# -- Caller --

test remote-caller-asks-for-an-offer {proceed opens a pc on the far side with the ICE servers} \
    {*}$remote_env -body {
        set sid [remote_caller 1 0]
        set open [lindex [calls_events] end]
        string map [list $sid SID] $open
    } -result {<MediaOpen> -sid SID -role offer -video 0 -ice_servers {{urls stun:stun.example.com:3478 username {} credential {}} {urls turn:turn.example.com:3478?transport=udp username user credential p/ss=}}}

test remote-caller-ipv6-servers-are-bracketed {an IPv6 service address is a URL the browser can parse} \
    {*}$remote_env -body {
        set sid [remote_caller 2 0]
        set open [lindex [calls_events] end]
        set servers [lindex $open end]
        lmap s [lrange $servers 2 3] {dict get $s urls}
    } -result {{stun:[2001:db8:805:5400::]:5478} {turn:[2001:db8:805:5400::]:5478?transport=udp}}

test remote-caller-video-is-asked-for {a video call opens with -video 1} \
    {*}$remote_env -body {
        set sid [c.calls start -to peer@example.com -video 1]
        c.conn feed [calls_jmi_in proceed $sid $::REMOTE_PEER]
        remote_answer_extdisco
        dict get [lrange [lindex [calls_events] end] 1 end] -video
    } -result 1

test remote-offer-becomes-session-initiate {a browser offer ships whole, extensions included} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type offer
        set jingle [remote_jingle_sent]
        set content [xsearch $jingle content -get node]
        set desc [xsearch $content description -ns urn:xmpp:jingle:apps:rtp:1 -get node]
        list [xsearch $jingle -get @action] \
            [xsearch $content -get @name] \
            [xsearch $jingle group -ns urn:xmpp:jingle:apps:grouping:0 -get @semantics] \
            [lsort [xsearch $desc payload-type -gather @name]] \
            [llength [xsearch $desc rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -gather @uri]] \
            [xsearch $content transport -ns urn:xmpp:jingle:transports:ice-udp:1 -get @ufrag] \
            [xsearch $content transport fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -get @setup]
    } -result {session-initiate 0 BUNDLE {PCMU opus} 2 abcd actpass}

test remote-offer-keeps-transport-cc {the rtc-ma strip does not apply to a browser} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type offer
        set desc [xsearch [remote_jingle_sent] content description \
            -ns urn:xmpp:jingle:apps:rtp:1 -get node]
        set fbs {}
        xsearch $desc payload-type -script pt {
            foreach fb [xsearch $pt rtcp-fb -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -gather @type] {
                lappend fbs $fb
            }
        }
        set fbs
    } -result {transport-cc}

test remote-candidate-trickles-as-transport-info {a browser candidate goes out under its mid} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls local_candidate -sid $sid -candidate $::CHROME_CANDIDATE -mid 0
        set jingle [remote_jingle_sent]
        set cand [xsearch $jingle content transport candidate -get node]
        list [xsearch $jingle -get @action] \
            [xsearch $jingle content -get @name] \
            [xsearch $cand -get @ip] [xsearch $cand -get @type] \
            [xsearch $cand -get @rel-addr]
    } -result {transport-info 0 192.0.2.5 srflx 10.0.0.2}

test remote-accept-is-handed-over {a session-accept crosses as the remote answer} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type offer
        set ::_emitted {}
        c.conn feed [remote_session_accept $sid $::REMOTE_PEER]
        list [remote_events $sid] [xsearch [calls_last_written] -get @type]
    } -result {{{<MediaRemote> -sid SID -sdp ufrag=def -type answer}} result}

# -- Callee --

test remote-callee-opens-applies-and-drains {an offer opens, applies, then replays buffered candidates} \
    {*}$remote_env -body {
        set sid tk-remote1
        c.conn feed [calls_jmi_in propose $sid $::REMOTE_PEER]
        c.calls accept -sid $sid
        c.conn feed [remote_session_initiate $sid $::REMOTE_PEER]
        # Trickled before the ICE servers came back: buffered, not dropped.
        c.conn feed [remote_transport_info $sid $::REMOTE_PEER]
        set ::_emitted {}
        remote_answer_extdisco
        remote_events $sid
    } -result {{<MediaOpen> -sid SID -role answer -video 0 -ice_servers {}} {<MediaRemote> -sid SID -sdp ufrag=abc -type offer} {<MediaCandidate> -sid SID -mid audio -candidate {candidate:7 1 udp 2122260223 192.0.2.7 7777 typ host}}}

test remote-callee-is-offered-every-codec {FilterCodecs is rtc-ma's; a browser gets PCMU too} \
    {*}$remote_env -body {
        set sid tk-remote2
        remote_callee $sid
        remote_answer_extdisco
        set sdp [dict get [lrange [lindex [calls_events] end] 1 end] -sdp]
        list [regexp {a=rtpmap:0 PCMU/8000} $sdp] [regexp {a=rtpmap:111 opus/48000/2} $sdp]
    } -result {1 1}

test remote-answer-becomes-session-accept {the far side's answer ships with responder set} \
    {*}$remote_env -body {
        set sid tk-remote3
        remote_callee $sid
        remote_answer_extdisco
        c.conn clear
        set answer [string map {actpass passive a=group:BUNDLE\ 0 a=group:BUNDLE\ audio a=mid:0 a=mid:audio} $::CHROME_OFFER]
        c.calls local_description -sid $sid -sdp $answer -type answer
        set jingle [remote_jingle_sent]
        list [xsearch $jingle -get @action] [xsearch $jingle -get @responder] \
            [xsearch $jingle content -get @name]
    } -result {session-accept user@test.example.com/res audio}

test remote-live-candidate-crosses {a candidate after the pc is up is handed straight over} \
    {*}$remote_env -body {
        set sid tk-remote4
        remote_callee $sid
        remote_answer_extdisco
        set ::_emitted {}
        c.conn feed [remote_transport_info $sid $::REMOTE_PEER]
        list [lindex [remote_events $sid] 0 0] [xsearch [calls_last_written] -get @type]
    } -result {<MediaCandidate> result}

# -- What the far side reports --

test remote-connected-emits-active {connectionState connected surfaces as <Active>} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls media_state -sid $sid -state connected
        set ev [lindex [remote_events $sid] 0]
        list [lrange $ev 0 2] [string is entier -strict [dict get [lrange $ev 1 end] -since]] \
            [dict get [calls_state] $sid state]
    } -result {{<Active> -sid SID} 1 active}

test remote-failed-closes-and-forgets {a failed pc fails the call and closes the far side} \
    {*}$remote_env -body {
        set sid [remote_caller]
        remote_gone $sid
        list [remote_events $sid] [dict exists [calls_state] $sid]
    } -result {{{<MediaClose> -sid SID} {<Failed> -sid SID -outcome failed -direction out -duration_ms 0 -video 0 -reason {media path failed (ICE/DTLS)}}} 0}

test remote-disconnected-only-warns {a consent loss that lasts is a warning, as it is natively} \
    {*}$remote_env -body {
        set ::tacky_calls::DISCONNECT_GRACE_MS 20
        try {
            set sid [remote_caller]
            c.calls media_state -sid $sid -state disconnected
            set before [remote_events $sid]
            after 60 {set ::remote_grace 1}; vwait ::remote_grace
            list $before [remote_events $sid]
        } finally { set ::tacky_calls::DISCONNECT_GRACE_MS 2000 }
    } -result {{} {{<Warning> -sid SID -reason {media path interrupted}}}}

test remote-media-failed-terminates {no microphone ends a live session properly} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type offer
        set ::_emitted {}
        c.calls media_failed -sid $sid -reason "microphone unavailable"
        set jingle [remote_jingle_sent]
        list [remote_events $sid] \
            [xsearch $jingle -get @action] [xsearch $jingle reason * -get tag] \
            [dict exists [calls_state] $sid]
    } -result {{{<MediaClose> -sid SID} {<Failed> -sid SID -outcome failed -direction out -duration_ms 0 -video 0 -reason {microphone unavailable}}} session-terminate general-error 0}

test remote-a-page-that-lost-the-path-says-so {a page that gives its media path up, by its pc's word or for want of media after an ICE restart, ends the call as we would: the peer is told connectivity-error} \
    {*}$remote_env -body {
        lmap why {{media path failed (ICE/DTLS)} {the media did not come back after an ICE restart}} {
            set sid [remote_up 1]
            set ::_emitted {}
            c.calls media_failed -sid $sid -reason $why
            set jingle [remote_jingle_sent]
            list [xsearch $jingle -get @action] [xsearch $jingle reason * -get tag] [dict exists [calls_state] $sid]
        }
    } -result {{session-terminate connectivity-error 0} {session-terminate connectivity-error 0}}

test remote-hangup-closes-then-ends {hanging up closes the far side before saying so} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls hangup -sid $sid
        list [remote_events $sid] [xsearch [remote_jingle_sent] -get @action]
    } -result {{{<MediaClose> -sid SID} {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0}} session-terminate}

test remote-terminate-closes {the peer hanging up closes the far side} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.conn feed [j iq -type set -from $::REMOTE_PEER -to user@test.example.com -id st1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
                j reason { j success }
            }
        }]
        remote_events $sid
    } -result {{<MediaClose> -sid SID} {<Ended> -sid SID -outcome declined -direction out -duration_ms 0 -video 0}}

# -- Reports that do not count --

test remote-unknown-sid-is-dropped {a report for a call we do not have does nothing} \
    {*}$remote_env -body {
        c.conn clear
        c.calls local_description -sid tk-nope -sdp $::CHROME_OFFER -type offer
        c.calls local_candidate -sid tk-nope -candidate $::CHROME_CANDIDATE -mid 0
        c.calls media_state -sid tk-nope -state connected
        c.calls media_failed -sid tk-nope -reason x
        list [llength [c.conn get_written]] [calls_events]
    } -result {0 {}}

test remote-report-before-open-is-dropped {nothing counts until the pc was asked for} \
    {*}$remote_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        set ::_emitted {}
        c.calls media_state -sid $sid -state connected
        list [calls_events] [dict get [calls_state] $sid state]
    } -result {{} proposed}

test remote-bad-type-is-refused {a description of an unknown type is an error, not a stanza} \
    {*}$remote_env -body {
        set sid [remote_caller]
        list [catch {c.calls local_description -sid $sid -sdp $::CHROME_OFFER -type pranswer} err] \
            $err [llength [c.conn get_written]]
    } -result {1 {local_description: -type must be offer or answer} 0}

test remote-devices-are-not-ours {device, camera and volume knobs are no-ops that touch no extension} \
    {*}$remote_env -body {
        set sid [remote_caller]
        c.calls set_devices -sid $sid -input mic1 -output spk1
        c.calls set_video -sid $sid -on 0
        c.calls apply_volume -kind capture -volume 0.5
        c.calls apply_preferred_device -kind playback -id spk2
        c.calls apply_preferred_camera -id cam1
        calls_events
    } -result {}

# -- ICE servers --

test remote-ice-server-dict {the libdatachannel URL becomes an RTCIceServer} \
    -body {
        namespace path ::tacky::media::remote
        list [ice_server_dict stun:stun.example.com:3478] \
            [ice_server_dict "turns:me:p%2Fss%3D@turn.example.com:5349?transport=tcp"] \
            [ice_server_dict "turn:turn.example.com:3478"] \
            [ice_server_dict "http://not.ice"]
    } -result {{urls stun:stun.example.com:3478 username {} credential {}} {urls turns:turn.example.com:5349?transport=tcp username me credential p/ss=} {urls turn:turn.example.com:3478 username {} credential {}} {}}

test remote-url-decode {percent escapes decode as UTF-8 and brackets stay literal} \
    -body {
        namespace path ::tacky::media::remote
        list [url_decode "a%20b"] [url_decode "%C3%A4"] [url_decode {[exit]}] [url_decode "100%"]
    } -result [list "a b" "ä" {[exit]} "100%"]

# -- The JSON face --

# -- ice_relay_only (since 1.2.13): no peer learns this device's address --

set RELAY_CANDIDATE "candidate:9 1 udp 41885439 203.0.113.9 50000 typ relay raddr 198.51.100.4 rport 50001 generation 0"
set HOST_CANDIDATE "candidate:1 1 udp 2122260223 10.0.0.2 51000 typ host generation 0"

proc remote_relay_only {body} {
    tacky setting set -key ice_relay_only -value 1
    try { uplevel 1 $body } finally { tacky setting set -key ice_relay_only -value "" }
}

test remote-relay-only-opens-with-turn-alone {under ice_relay_only the page is asked for a relay-only pc over the TURN services alone} \
    {*}$remote_env -body {
        remote_relay_only {
            set sid [remote_caller 1 0]
            set open [dict remove [lrange [lindex [calls_events] end] 1 end] -sid]
        }
        list [dict get $open -relay_only] [lmap s [dict get $open -ice_servers] {dict get $s urls}]
    } -result {1 turn:turn.example.com:3478?transport=udp}

test remote-relay-only-off-says-nothing {without ice_relay_only <MediaOpen> carries no relay_only and every service} \
    {*}$remote_env -body {
        set sid [remote_caller 1 0]
        set open [lrange [lindex [calls_events] end] 1 end]
        list [dict exists $open -relay_only] [llength [dict get $open -ice_servers]]
    } -result {0 2}

test remote-relay-only-without-turn-fails {under ice_relay_only a call whose server lists no TURN service fails relay-unavailable, the peer told failed-transport, and no pc is asked for} \
    {*}$remote_env -body {
        remote_relay_only {
            set sid [c.calls start -to peer@example.com]
            c.conn feed [calls_jmi_in proceed $sid $::REMOTE_PEER]
            set ::_emitted {}
            remote_answer_extdisco 0
        }
        set names [lmap e [calls_events] {lindex $e 0}]
        set failed [lsearch -inline -index 0 [calls_events] <Failed>]
        set term ""
        foreach w [c.conn get_written] {
            set jg [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
            if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} { set term $jg }
        }
        list [expr {"<MediaOpen>" in $names}] [dict get [lrange $failed 1 end] -reason] \
            [xsearch $term reason * -get tag] [c.calls list]
    } -result {0 relay-unavailable failed-transport {}}

test remote-relay-only-callee-without-turn-fails {an incoming call accepted under ice_relay_only with no TURN service fails relay-unavailable as well} \
    {*}$remote_env -body {
        remote_relay_only {
            remote_callee tk-relay-in
            set ::_emitted {}
            remote_answer_extdisco 0
        }
        set failed [lsearch -inline -index 0 [calls_events] <Failed>]
        list [expr {[lsearch -index 0 [calls_events] <MediaOpen>] >= 0}] \
            [dict get [lrange $failed 1 end] -reason]
    } -result {0 relay-unavailable}

test remote-relay-only-sends-relayed-candidates-alone {a relay-only pc's host and server-reflexive candidates never reach the peer, in a trickle or in the offer's SDP; a relay's do, its related (server-reflexive) address hidden} \
    {*}$remote_env -body {
        remote_relay_only {
            set sid [remote_caller 1]
            set offer [string map [list "a=mid:0\r\n" "a=mid:0\r\na=$::HOST_CANDIDATE\r\na=$::CHROME_CANDIDATE\r\na=$::RELAY_CANDIDATE\r\n"] $::CHROME_OFFER]
            c.calls local_description -sid $sid -sdp $offer -type offer
            set init [remote_jingle_sent]
            c.conn clear
            c.calls local_candidate -sid $sid -candidate $::HOST_CANDIDATE -mid 0
            c.calls local_candidate -sid $sid -candidate $::CHROME_CANDIDATE -mid 0
            set leaked [llength [c.conn get_written]]
            c.calls local_candidate -sid $sid -candidate $::RELAY_CANDIDATE -mid 0
            set info [remote_jingle_sent]
        }
        list [xsearch $init content transport candidate -gather @type] \
            [xsearch $init content transport candidate -gather @rel-addr] $leaked \
            [xsearch $info -get @action] [xsearch $info content transport candidate -get @type] \
            [xsearch $info content transport candidate -get @rel-addr] \
            [xsearch $info content transport candidate -get @rel-port]
    } -result {relay 0.0.0.0 0 transport-info relay 0.0.0.0 0}

test extdisco-relay-candidate-forms {extdisco_relay_candidate keeps a relay's candidate, with or without its prefix, its related address made 0.0.0.0 port 0, and refuses host, srflx, prflx and typeless ones; extdisco_relay_sdp keeps the rest of the SDP; extdisco_turn_only keeps turn: and turns:} -body {
    list [extdisco_relay_candidate $::RELAY_CANDIDATE] \
        [extdisco_relay_candidate [string range $::RELAY_CANDIDATE 10 end]] \
        [extdisco_relay_candidate $::HOST_CANDIDATE] [extdisco_relay_candidate $::CHROME_CANDIDATE] \
        [extdisco_relay_candidate "candidate:3 1 udp 1 192.0.2.1 9 typ prflx"] \
        [extdisco_relay_candidate "candidate:3 1 udp 1 192.0.2.1 9"] \
        [extdisco_relay_sdp "v=0\r\na=$::HOST_CANDIDATE\r\na=mid:0\r\na=$::RELAY_CANDIDATE\r\n"] \
        [extdisco_turn_only {stun:s:1 turn:u:p@t:2?transport=udp turns:u:p@t:3 stuns:s:4}]
} -result [list \
    "candidate:9 1 udp 41885439 203.0.113.9 50000 typ relay raddr 0.0.0.0 rport 0 generation 0" \
    "9 1 udp 41885439 203.0.113.9 50000 typ relay raddr 0.0.0.0 rport 0 generation 0" \
    {} {} {} {} \
    "v=0\r\na=mid:0\r\na=candidate:9 1 udp 41885439 203.0.113.9 50000 typ relay raddr 0.0.0.0 rport 0 generation 0\r\n" \
    {turn:u:p@t:2?transport=udp turns:u:p@t:3}]

test remote-media-open-json-relay-only {relay_only crosses as a bool} \
    -setup {package require tacky::core::wire} -body {
        ::tacky::core::wire::jsonify convert calls/<MediaOpen> {sid tk-1 role offer relay_only 1 ice_servers {}}
    } -result {{"sid":"tk-1","role":"offer","relay_only":true,"ice_servers":[]}}

test remote-media-open-json {the far side reads typed fields, not strings} \
    -setup {package require tacky::core::wire} -body {
        ::tacky::core::wire::jsonify convert calls/<MediaOpen> {sid tk-1 role offer video 1 \
            ice_servers {{urls stun:s:3478 username {} credential {}}}}
    } -result {{"sid":"tk-1","role":"offer","video":true,"ice_servers":[{"urls":"stun:s:3478","username":"","credential":""}]}}

test remote-incoming-json {<Incoming> carries video as a bool} \
    -setup {package require tacky::core::wire} -body {
        list [::tacky::core::wire::jsonify convert calls/<Incoming> {sid tk-1 from a@b video 0}] \
            [::tacky::core::wire::jsonify convert calls/list {{sid tk-1 peer a@b direction outgoing state proposed peer_ringing 0 video_local 1 video_remote 0}}]
    } -result {{{"sid":"tk-1","from":"a@b","video":false}} {[{"sid":"tk-1","peer":"a@b","direction":"outgoing","state":"proposed","peer_ringing":false,"video_local":true,"video_remote":false}]}}

# Since 1.3.0: a frame cryptor's state from the page reaches the pc it was
# set on, whichever module made the pc (media_remote.tcl finds it by sid).
test remote-frame-state-reaches-the-pc {calls frame_state is the pc's frameCryptorState} \
    {*}$remote_env -body {
        set ::rfs {}
        ::tacky::media createPeer rtc-pc -command {lappend ::rfs} -sid rtc-9 -emit {list}
        c.calls frame_state -sid rtc-9 -track TR_1 -participant bob -state missingKey
        c.calls frame_state -sid nosuch -track TR_1 -participant bob -state ok
        ::tacky::media closePeer rtc-pc
        set ::rfs
    } -result {{pc rtc-pc type frameCryptorState track TR_1 participant bob state missingKey}}
# -- a restart only with who follows one; media before the engine's word -------

test remote-no-restart-with-a-peer-not-known-to-follow {a peer that has restarted nothing in this call is sent no restart, and its call ends at failed as ever; one that restarted by itself in this call is} \
    {*}$remote_env -body {
        set out {}
        remote_saying 0 {
            set sid [remote_up 1]
            remote_gone $sid
            lappend out [remote_names] [remote_ufrags_sent] [dict exists [calls_state] $sid]
            set sid [remote_up 1]
            remote_new_credentials $sid 0 theirs2
            c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
            c.calls media_state -sid $sid -state connected
            set ::_emitted {}
            remote_gone $sid
            lappend out [remote_names] [dict exists [calls_state] $sid]
        }
    } -result {{<MediaClose> <Failed>} {} 0 {<Warning> <MediaRestartIce>} 1}

test remote-a-callee-waits-only-for-who-restarts {the callee's path fails: one that made no restart before is not waited for, one that did is} \
    {*}$remote_env -body {
        remote_saying 0 {
            set sid [remote_up 0]
            remote_gone $sid
            set out [list [remote_names] [dict exists [calls_state] $sid]]
        }
        set sid [remote_up 0]
        remote_gone $sid
        lappend out [remote_names] [dict exists [calls_state] $sid]
    } -result {{<MediaClose> <Failed>} 0 <Warning> 1}

test remote-media-that-arrives-keeps-the-call {the pc never says connected again and the page hears the peer: no end at MEDIA_DEAD_MS, <Active> once, no second restart; silent then, the call ends MEDIA_DEAD_MS later} \
    {*}$remote_env -body {
        remote_fast {
            set fresh $::tacky_calls::MEDIA_FRESH_MS
            set look $::tacky_calls::PATH_LOOK_MS
            lassign {80 20} ::tacky_calls::MEDIA_FRESH_MS ::tacky_calls::PATH_LOOK_MS
            try {
                set sid [remote_up 1]
                remote_gone $sid
                c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp ours2]
                remote_ack_all
                c.calls media_state -sid $sid -state connecting
                for {set n 0} {$n < 30} {incr n} { c.calls media_received -sid $sid; remote_wait 25 }
                set out [list [dict exists [calls_state] $sid] [remote_names]]
                remote_gone $sid
                for {set n 0} {$n < 10} {incr n} { c.calls media_received -sid $sid; remote_wait 25 }
                lappend out [dict exists [calls_state] $sid]
                remote_wait 700
                lappend out [dict exists [calls_state] $sid]
            } finally { lassign [list $fresh $look] ::tacky_calls::MEDIA_FRESH_MS ::tacky_calls::PATH_LOOK_MS }
        }
    } -result {1 {<Warning> <MediaRestartIce> <Active>} 1 0}

test remote-stray-credentials-do-not-stop-the-clock {our restarts are used up and the callee's credentials come once more: the call ends in its time, it does not hang} \
    {*}$remote_env -body {
        remote_fast {
            set sid [remote_up 1]
            remote_new_credentials $sid 0 s1
            c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp o1]
            c.calls media_state -sid $sid -state connected
            remote_gone $sid
            foreach n {2 3 4} {
                c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp o$n]
                remote_ack_all
                remote_new_credentials $sid 0 a$n
                remote_gone $sid
                if {$n < 4} { remote_wait 75; calls_probed $sid }
            }
            remote_new_credentials $sid 0 s5
            set out [dict exists [calls_state] $sid]
            remote_wait 900
            lappend out [dict exists [calls_state] $sid] [lindex [remote_names] end]
        }
    } -result {1 0 <Failed>}

test remote-a-page-that-does-not-answer-a-restart {the callee's page leaves the caller's restart unanswered: given up after its wait, and the next is brought to the page} \
    {*}$remote_env -body {
        remote_fast {
            set sid [remote_up 0]
            remote_new_credentials $sid audio s1
            remote_wait 200
            set out [dict get [calls_state] $sid restarting]
            set ::_emitted {}
            remote_new_credentials $sid audio s2
            lappend out [remote_names] [dict size [dict get [calls_state] $sid restart_held]]
        }
    } -result {0 <MediaRemote> 0}

test remote-both-restart-at-once {the callee's credentials come while the page makes our restart's offer: that one offer serves both, and its credentials reach the peer} \
    {*}$remote_env -body {
        set sid [remote_up 1]
        remote_gone $sid
        remote_new_credentials $sid 0 s1
        c.calls local_description -sid $sid -type offer -sdp [remote_new_sdp o1]
        list [remote_names] [remote_ufrags_sent] [dict get [calls_state] $sid restarting]
    } -result {{<Warning> <MediaRestartIce> <MediaRemote>} {{0 o1}} 0}

test remote-an-old-page-is-asked-for-nothing {a page that did not name iceRestart: asked for none, and it is told of the peer's as before} \
    {*}$remote_env -body {
        ::tacky::media open remote -sfu-caps {}
        set says {}
        set sid [remote_up 1]
        remote_new_credentials $sid 0 s1
        lappend says [remote_names]
        remote_gone $sid
        lappend says [remote_names]
    } -result {<Warning> {<Warning> <MediaClose> <Failed>}}
test remote-the-old-path-comes-back-by-itself {the path is gone and the signalling with it: the page is asked for nothing until the peer answers a ping, and for nothing after it where the path came back by then or within PATH_SETTLE_MS, or the peer is heard} \
    {*}$remote_env -body {
        set out {}
        set was [list $::tacky_calls::PATH_SETTLE_MS $::tacky_calls::PATH_FAILED_SETTLE_MS]
        lassign {30 30} ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS
        try {
            foreach how {before after heard gone} {
                set sid [remote_up 1]
                c.calls media_state -sid $sid -state failed
                set asked [remote_ufrags_sent]
                if {$how eq "before"} { c.calls media_state -sid $sid -state connected }
                foreach w [c.conn get_written] {
                    if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq "session-info"} {
                        c.conn feed [j iq -type result -from $::REMOTE_PEER -to user@test.example.com/res -id [xsearch $w -get @id]]
                        lappend asked ping
                    }
                }
                if {$how eq "after"} { c.calls media_state -sid $sid -state connected }
                if {$how eq "heard"} { c.calls media_received -sid $sid }
                remote_wait 120
                lappend out $how $asked [expr {"<MediaRestartIce>" in [remote_names]}] [dict exists [calls_state] $sid]
                c.calls hangup -sid $sid
            }
        } finally { lassign $was ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS }
        set out
    } -result {before ping 0 1 after ping 0 1 heard ping 0 1 gone ping 1 1}

test remote-a-failed-path-has-longer-to-come-back {the peer answers the ping and our pc has said failed: the restart waits PATH_FAILED_SETTLE_MS more, a path back in that time needs none, and near MEDIA_DEAD_MS it does not wait} \
    {*}$remote_env -body {
        set out {}
        set names {PATH_SETTLE_MS PATH_FAILED_SETTLE_MS RESTART_LEFT_MS}
        set was [lmap n $names { set ::tacky_calls::$n }]
        try {
            foreach {how state left} {disconnected disconnected 5000 gone failed 5000 back failed 5000 late failed 30000} {
                lassign [list 20 150 $left] {*}[lmap n $names { string cat ::tacky_calls:: $n }]
                set sid [remote_up 1]
                c.calls media_state -sid $sid -state $state
                if {$state eq "disconnected"} { c.calls WarnInterrupted $sid }
                foreach w [c.conn get_written] {
                    if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] ne "session-info"} continue
                    c.conn feed [j iq -type result -from $::REMOTE_PEER -to user@test.example.com/res -id [xsearch $w -get @id]]
                }
                remote_wait 90
                lappend out $how [expr {"<MediaRestartIce>" in [remote_names]}]
                if {$how eq "back"} { c.calls media_state -sid $sid -state connected }
                remote_wait 150
                lappend out [expr {"<MediaRestartIce>" in [remote_names]}]
                c.calls hangup -sid $sid
            }
        } finally { lassign $was {*}[lmap n $names { string cat ::tacky_calls:: $n }] }
        set out
    } -result {disconnected 1 1 gone 0 1 back 0 0 late 1 1}

test remote-a-peer-that-does-not-answer-the-ping {nobody answers: no offer is made, and the call ends at MEDIA_DEAD_MS} \
    {*}$remote_env -body {
        remote_fast {
            set sid [remote_up 1]
            c.calls media_state -sid $sid -state failed
            remote_wait 200
            set out [list [remote_names] [dict exists [calls_state] $sid]]
            remote_wait 400
            lappend out [remote_names] [dict exists [calls_state] $sid]
        }
    } -result {<Warning> 1 {<Warning> <MediaClose> <Failed>} 0}

