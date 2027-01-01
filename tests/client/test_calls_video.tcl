# Unit tests for video added to and taken from a running call (since
# 1.2.0-beta4): the host's renegotiation over the `remote` media backend
# turned into XEP-0166 content-add, content-accept, content-reject and
# content-remove, and the peer's back into offers and answers for the host
# (tacky/xmpp/calls/calls.tcl, "Renegotiation"). The fake server is the
# mock connection; the page is these tests calling local_description.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers

set video_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -backend-args {-media remote}]

set VPEER peer@example.com/phone
set NS_J urn:xmpp:jingle:1
set NS_RTP urn:xmpp:jingle:apps:rtp:1
set NS_ICE urn:xmpp:jingle:transports:ice-udp:1
set NS_DTLS urn:xmpp:jingle:apps:dtls:0

proc vsdp {lines} { return "[join $lines "\r\n"]\r\n" }

set AUDIO_SECTION {
    "m=audio 9 UDP/TLS/RTP/SAVPF 111 0"
    "c=IN IP4 0.0.0.0"
    "a=rtcp:9 IN IP4 0.0.0.0"
    "a=ice-ufrag:abcd"
    "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx"
    "a=ice-options:trickle"
    "a=fingerprint:sha-256 AA:BB:CC:DD"
    "a=setup:actpass"
    "a=mid:0"
    "a=sendrecv"
    "a=rtcp-mux"
    "a=rtpmap:111 opus/48000/2"
    "a=rtpmap:0 PCMU/8000"
}

proc video_section {mid {port 9} {setup actpass} {dir sendrecv}} {
    list "m=video $port UDP/TLS/RTP/SAVPF 96" \
        "c=IN IP4 0.0.0.0" \
        "a=rtcp:9 IN IP4 0.0.0.0" \
        "a=ice-ufrag:abcd" \
        "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" \
        "a=fingerprint:sha-256 AA:BB:CC:DD" \
        "a=setup:$setup" \
        "a=mid:$mid" \
        "a=$dir" \
        "a=rtcp-mux" \
        "a=rtpmap:96 VP8/90000"
}

proc vhead {bundle {version 2}} {
    list "v=0" "o=- 4611731400430051336 $version IN IP4 127.0.0.1" "s=-" "t=0 0" \
        "a=group:BUNDLE $bundle"
}

# The page's first offer (audio), and its later ones.
set AUDIO_OFFER [vsdp [concat [vhead 0] $AUDIO_SECTION]]
set VIDEO_OFFER [vsdp [concat [vhead "0 1" 3] $AUDIO_SECTION [video_section 1]]]
# Camera stopped: the video m-section rejected.
set STOPPED_OFFER [vsdp [concat [vhead 0 4] $AUDIO_SECTION \
    [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:1" "a=inactive"]]]

proc v_accept {sid} {
    j iq -type set -from $::VPEER -to user@test.example.com -id sa1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid {
            j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
                j content -ns urn:xmpp:jingle:apps:grouping:0 -name 0
            }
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

# A video content of the peer's: in a content-add (creator responder, the
# peer having answered our call) or a content-accept (our content, its
# description); $fp is what its transport claims for a fingerprint.
proc v_content {creator name {fp EE:FF} {extra ""}} {
    j content -creator $creator -name $name -senders both {
        j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
            j payload-type -id 96 -name VP8 -clockrate 90000
            if {$extra ne ""} { j #as-is $extra }
        }
        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
            -ufrag def -pwd defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                -hash sha-256 -setup actpass -body $fp
        }
    }
}

# A Jingle set from the peer carrying the nodes $nodes.
proc v_action {sid action nodes {id ca1}} {
    j iq -type set -from $::VPEER -to user@test.example.com -id $id {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            foreach n $nodes { j #as-is $n }
        }
    }
}

proc v_answer_extdisco {} {
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"} {
            c.conn feed [j iq -type result -from test.example.com \
                -to user@test.example.com -id [xsearch $w -get @id] {
                j services -ns urn:xmpp:extdisco:2
            }]
            return
        }
    }
    error "no extdisco request was written"
}

# An audio call of ours, accepted by the peer and connected; the wire and
# the events cleared.
proc v_call {} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    c.calls local_description -sid $sid -sdp $::AUDIO_OFFER -type offer
    c.conn feed [v_accept $sid]
    c.calls media_state -sid $sid -state connected
    c.conn clear
    set ::_emitted {}
    return $sid
}

# The Jingle sets we wrote, as {action {content names}} each.
proc v_sent {} {
    set out {}
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq" || [xsearch $w -get @type] ne "set"} continue
        set jn [xsearch $w jingle -ns $::NS_J -get node]
        # (nor the ping before an ICE restart)
        if {$jn eq "" || [xsearch $jn -get @action] eq "session-info" && ![llength [dict get $jn children]]} continue
        lappend out [list [xsearch $jn -get @action] [xsearch $jn content -gather @name]]
    }
    return $out
}

proc v_last_jingle {action} {
    foreach w [lreverse [c.conn get_written]] {
        set jn [xsearch $w jingle -ns $::NS_J -get node]
        if {$jn ne "" && [xsearch $jn -get @action] eq $action} { return $jn }
    }
    return ""
}

# The id of the last iq set we wrote, for the peer's answer to it.
proc v_last_set_id {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @type] eq "set"} {
            return [xsearch $w -get @id]
        }
    }
    return ""
}

# Events by name, sid replaced.
proc v_events {sid {name ""}} {
    set out {}
    foreach e [calls_events] {
        if {[lindex $e 0] eq "<Security>"} continue
        if {$name ne "" && [lindex $e 0] ne $name} continue
        lappend out [string map [list $sid SID] $e]
    }
    return $out
}

proc v_remote_sdp {sid type} {
    foreach e [lreverse [calls_events]] {
        if {[lindex $e 0] ne "<MediaRemote>"} continue
        set d [lrange $e 1 end]
        if {[dict get $d -type] eq $type} { return [dict get $d -sdp] }
    }
    return ""
}

# An SDP's m-lines as {media port mid} each.
proc v_mlines {sdp} {
    set out {}
    foreach s [dict get [calls_sdp_split $sdp] sections] {
        lappend out [list [dict get $s media] [dict get $s port] [dict get $s mid]]
    }
    return $out
}

# The SDP's lines matching $pattern, CRs dropped.
proc v_lines {sdp pattern} {
    set out {}
    foreach line [split [string map {"\r" ""} $sdp] "\n"] {
        if {[regexp -- $pattern $line]} { lappend out $line }
    }
    return [lsort -unique $out]
}

proc v_line {sdp pattern} {
    lindex [v_lines $sdp $pattern] 0
}

# -- Case 1: we add video ---------------------------------------------------

test video-add-sends-content-add {a mid-call offer with a new m-section is a content-add of it alone} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        set jn [v_last_jingle content-add]
        set c [xsearch $jn content -get node]
        list [v_sent] [xsearch $c -get @creator] \
            [xsearch $c description -ns $::NS_RTP -get @media] \
            [xsearch $c description payload-type -gather @name] \
            [xsearch $jn group content -gather @name] \
            [xsearch $c transport -ns $::NS_ICE -get @ufrag] \
            [xsearch $c transport fingerprint -ns $::NS_DTLS -get body] \
            [v_events $sid]
    } -result {{{content-add 1}} initiator video VP8 {0 1} abcd AA:BB:CC:DD {}}

test video-add-bundle-only {a page whose browser offers the camera it adds as port 0 with a=bundle-only and no transport of its own (RFC 8843): a content-add as any, on the session's transport, and the answer has the section live} \
    {*}$video_env -body {
        set sid [v_call]
        set section [lsearch -all -inline -not -regexp [video_section 1 0] {^a=(ice-|fingerprint|setup|rtcp)}]
        set offer [vsdp [concat [vhead "0 1" 3] $::AUDIO_SECTION $section [list a=bundle-only]]]
        c.calls local_description -sid $sid -sdp $offer -type offer
        set c [xsearch [v_last_jingle content-add] content -get node]
        set out [list [v_sent] [xsearch $c transport -ns $::NS_ICE -get @ufrag] \
            [xsearch $c transport fingerprint -ns $::NS_DTLS -get body]]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        lappend out [v_mlines [v_remote_sdp $sid answer]]
    } -result {{{content-add 1}} abcd AA:BB:CC:DD {{audio 9 0} {video 9 1}}}

test video-add-accepted-answers-the-host {content-accept: the host's answer, on the session's DTLS} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn clear
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1 EE:FF]]]
        set sdp [v_remote_sdp $sid answer]
        set call [dict get [calls_state] $sid]
        list [xsearch [calls_last_written] -get @type] [v_mlines $sdp] \
            [v_line $sdp {^a=group:BUNDLE.*$}] \
            [v_lines $sdp {^a=fingerprint:.*$}] \
            [v_lines $sdp {^a=setup:.*$}] \
            [regexp {o=- \S+ 3 } $sdp] \
            [lindex [v_events $sid <Renegotiated>] end] \
            [dict get $call video_local] [dict get $call video_remote] \
            [dict get $call reneg]
    } -result {result {{audio 9 0} {video 9 1}} {a=group:BUNDLE 0 1} {{a=fingerprint:sha-256 CC:DD}} a=setup:active 1 {<Renegotiated> -sid SID -video_local 1 -video_remote 1} 1 1 {}}

test video-add-in-the-list {list reports the call's video once added} \
    {*}$video_env -body {
        set sid [v_call]
        set before [dict get [lindex [c.calls list] 0] video_local]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        set row [lindex [c.calls list] 0]
        list $before [dict get $row video_local] [dict get $row video_remote]
    } -result {0 1 1}

test video-add-rejected-keeps-the-audio {content-reject: the m-section answered rejected, the call goes on} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn clear
        c.conn feed [v_action $sid content-reject [list \
            [j content -creator initiator -name 1] [j reason { j failed-application }]]]
        set sdp [v_remote_sdp $sid answer]
        set call [dict get [calls_state] $sid]
        list [xsearch [calls_last_written] -get @type] [v_mlines $sdp] \
            [v_line $sdp {^a=group:BUNDLE.*$}] \
            [v_events $sid <Renegotiated>] \
            [dict get $call state] [dict exists $call contents 1] [dict get $call reneg] \
            [v_sent]
    } -result {result {{audio 9 0} {video 0 1}} {a=group:BUNDLE 0} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer rejected the content (failed-application)}}} active 0 {} {}}

test video-add-gateway-reject-then-retry {a gateway that rejects every content-add leaves the call able to try again} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [v_action $sid content-reject [list \
            [j content -creator initiator -name 1] [j reason { j failed-application }]]]
        c.conn clear
        set ::_emitted {}
        # The camera again: the browser reuses the stopped slot under a new mid.
        set again [vsdp [concat [vhead "0 2" 5] $::AUDIO_SECTION \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:1" "a=inactive"] \
            [video_section 2]]]
        c.calls local_description -sid $sid -sdp $again -type offer
        c.conn feed [v_action $sid content-reject [list [j content -creator initiator -name 2]]]
        list [v_sent] [v_mlines [v_remote_sdp $sid answer]] \
            [dict get [calls_state] $sid state]
    } -result {{{content-add 2}} {{audio 9 0} {video 0 1} {video 0 2}} active}

test video-add-error-reply {an error reply to the content-add is a rejection} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        set id [v_last_set_id]
        c.conn feed [j iq -type error -from $::VPEER -to user@test.example.com -id $id {
            j error -type cancel {
                j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [v_mlines [v_remote_sdp $sid answer]] [v_events $sid <Renegotiated>]
    } -result {{{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer refused the content-add (feature-not-implemented)}}}}

test video-add-times-out {no answer: the content withdrawn, the host answered rejected} \
    {*}$video_env -body {
        set ::tacky_calls::RENEG_TIMEOUT_MS 20
        try {
            set sid [v_call]
            c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
            after 60 {set ::v_wait 1}; vwait ::v_wait
            list [v_sent] [v_mlines [v_remote_sdp $sid answer]] \
                [dict get [lrange [lindex [v_events $sid <Renegotiated>] 0] 1 end] -rejected]
        } finally { set ::tacky_calls::RENEG_TIMEOUT_MS 30000 }
    } -result {{{content-add 1} {content-remove 1}} {{audio 9 0} {video 0 1}} 1}

test video-accept-out-of-order {a content-accept with nothing of ours pending is out of order} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        list [xsearch [calls_last_written] -get @type] \
            [xsearch [calls_last_written] error out-of-order -get tag] [v_events $sid]
    } -result {error out-of-order {}}

test video-accept-of-another-name {a content-accept naming a content we did not add is bad-request} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [v_action $sid content-accept [list [v_content initiator 7]]]
        list [xsearch [calls_last_written] -get @type] \
            [xsearch [calls_last_written] error bad-request -get tag] \
            [dict get [calls_state] $sid reneg names]
    } -result {error bad-request 1}

# -- Case 2: the peer adds video ------------------------------------------

test video-peer-add-offers-the-host {the peer's content-add is an offer, the new m-section after ours} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1 EE:FF]]]
        set sdp [v_remote_sdp $sid offer]
        list [xsearch [calls_last_written] -get @type] [v_mlines $sdp] \
            [v_line $sdp {^a=group:BUNDLE.*$}] \
            [v_lines $sdp {^a=fingerprint:.*$}] \
            [v_sent] [v_events $sid <Renegotiated>]
    } -result {result {{audio 9 0} {video 9 v1}} {a=group:BUNDLE 0 v1} {{a=fingerprint:sha-256 CC:DD}} {} {}}

test video-peer-add-accepted {the host's answer keeping it is a content-accept} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [video_section v1 9 passive recvonly]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        set jn [v_last_jingle content-accept]
        set c [xsearch $jn content -get node]
        list [v_sent] [xsearch $c -get @creator] [xsearch $c -get @senders] \
            [xsearch $c transport fingerprint -ns $::NS_DTLS -get body] \
            [v_events $sid <Renegotiated>] [dict get [calls_state] $sid reneg]
    } -result {{{content-accept v1}} responder responder AA:BB:CC:DD {{<Renegotiated> -sid SID -video_local 0 -video_remote 1}} {}}

test video-peer-add-rejected-by-the-host {the host's answer rejecting it is a content-reject} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        set answer [vsdp [concat [vhead 0 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:v1" "a=inactive"]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        set jn [v_last_jingle content-reject]
        list [v_sent] [xsearch $jn reason * -get tag] [v_events $sid <Renegotiated>] \
            [dict exists [calls_state] $sid contents v1]
    } -result {{{content-reject v1}} decline {{<Renegotiated> -sid SID -video_local 0 -video_remote 0}} 0}

test video-peer-add-before-accept {a content-add before the session stands is rejected, the host told nothing} \
    {*}$video_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        c.calls local_description -sid $sid -sdp $::AUDIO_OFFER -type offer
        c.conn clear
        set ::_emitted {}
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        list [v_sent] [xsearch [v_last_jingle content-reject] reason * -get tag] [v_events $sid]
    } -result {{{content-reject v1}} failed-application {}}

test video-peer-add-crossing-ours {a content-add crossing ours is rejected; ours goes on} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn clear
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        list [v_sent] [dict get [calls_state] $sid reneg by] [v_events $sid <MediaRemote>]
    } -result {{{content-reject v1}} us {}}

test video-our-offer-crossing-theirs {our offer crossing the peer's gets no answer, only <Renegotiated>} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        set ::_emitted {}
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        list [v_sent] [v_events $sid] [dict get [calls_state] $sid reneg by] \
            [string equal [dict get [calls_state] $sid local_sdp] $::AUDIO_OFFER]
    } -result {{} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {a renegotiation is under way}}} peer 1}

test video-peer-add-taken-name {a content-add naming a live content is rejected} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder 0]]]
        list [v_sent] [v_events $sid]
    } -result {{{content-reject 0}} {}}

test video-peer-add-no-description {a content-add with no RTP description is rejected} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [j content -creator responder -name x {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag a -pwd b
            }]]]
        list [v_sent] [v_events $sid]
    } -result {{{content-reject x}} {}}

test video-peer-add-no-transport {a content-add with no transport rides the session's} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [j content -creator responder -name v1 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
                    j payload-type -id 96 -name VP8 -clockrate 90000
                }
            }]]]
        set sdp [v_remote_sdp $sid offer]
        list [v_mlines $sdp] [llength [lsearch -all [split [string map {"\r" ""} $sdp] "\n"] a=ice-ufrag:def]] \
            [llength [lsearch -all [split [string map {"\r" ""} $sdp] "\n"] {a=fingerprint:sha-256 CC:DD}]]
    } -result {{{audio 9 0} {video 9 v1}} 2 2}

test video-peer-add-malformed {a content-add that will not convert is bad-request} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [j content -creator responder -name v1 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media video
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag a -pwd b
            }]]]
        list [xsearch [calls_last_written] -get @type] [v_sent] [v_events $sid] \
            [dict get [calls_state] $sid reneg]
    } -result {error {} {} {}}

test video-callee-renegotiates {the callee adds video too: its content is the responder's} \
    {*}$video_env -body {
        set sid tk-vcallee
        c.conn feed [calls_jmi_in propose $sid $::VPEER]
        c.calls accept -sid $sid
        c.conn feed [v_action $sid session-initiate [list [j content -creator initiator -name audio -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                        -hash sha-256 -setup actpass -body AA:BB
                }
            }]] si1]
        v_answer_extdisco
        set audio [string map {a=mid:0 a=mid:audio actpass active} $::AUDIO_SECTION]
        c.calls local_description -sid $sid -sdp [vsdp [concat [vhead audio] $audio]] -type answer
        c.calls media_state -sid $sid -state connected
        c.conn clear
        set ::_emitted {}
        c.calls local_description -sid $sid \
            -sdp [vsdp [concat [vhead "audio 1" 3] $audio [video_section 1 9 active]]] -type offer
        set c [xsearch [v_last_jingle content-add] content -get node]
        c.conn feed [v_action $sid content-accept [list [v_content responder 1]]]
        set sdp [v_remote_sdp $sid answer]
        list [xsearch $c -get @creator] [v_mlines $sdp] \
            [v_lines $sdp {^a=setup:.*$}] \
            [v_lines $sdp {^a=fingerprint:.*$}] \
            [lindex [v_events $sid <Renegotiated>] end]
    } -result {responder {{audio 9 audio} {video 9 1}} a=setup:passive {{a=fingerprint:sha-256 AA:BB}} {<Renegotiated> -sid SID -video_local 1 -video_remote 1}}

test video-callee-second-answer-dropped {an answer with no renegotiation under way is no second session-accept} \
    {*}$video_env -body {
        set sid tk-vcallee2
        c.conn feed [calls_jmi_in propose $sid $::VPEER]
        c.calls accept -sid $sid
        c.conn feed [v_action $sid session-initiate [list [j content -creator initiator -name audio -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                        -hash sha-256 -setup actpass -body AA:BB
                }
            }]] si1]
        v_answer_extdisco
        set answer [vsdp [concat [vhead audio] [string map {a=mid:0 a=mid:audio actpass active} $::AUDIO_SECTION]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        c.conn clear
        c.calls local_description -sid $sid -sdp $answer -type answer
        v_sent
    } -result {}

# -- Case 3: video taken away -----------------------------------------------

proc v_with_video {} {
    set sid [v_call]
    c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
    c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
    c.conn clear
    set ::_emitted {}
    return $sid
}

test video-camera-off-is-a-mute {camera off keeps the content: a session-info mute, no renegotiation} \
    {*}$video_env -body {
        set sid [v_with_video]
        c.calls set_mute -sid $sid -on 1 -media video
        set jn [v_last_jingle session-info]
        list [v_sent] [xsearch $jn mute -get @name] [dict get [calls_state] $sid contents 1 removed]
    } -result {{{session-info {}}} 1 0}

test video-we-remove {our offer stopping the video is a content-remove, answered by us} \
    {*}$video_env -body {
        set sid [v_with_video]
        c.calls local_description -sid $sid -sdp $::STOPPED_OFFER -type offer
        list [v_sent] [v_mlines [v_remote_sdp $sid answer]] [v_events $sid <Renegotiated>] \
            [dict get [calls_state] $sid contents 1 removed]
    } -result {{{content-remove 1}} {{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0}} 1}

test video-peer-removes {the peer's content-remove: an offer with it rejected, its answer kept to us} \
    {*}$video_env -body {
        set sid [v_with_video]
        c.conn feed [v_action $sid content-remove [list [j content -creator initiator -name 1]] cr1]
        set offer [v_remote_sdp $sid offer]
        c.conn clear
        set ::_emitted {}
        set answer [vsdp [concat [vhead 0 4] [string map {actpass passive} $::AUDIO_SECTION] \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:1" "a=inactive"]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        list [v_mlines $offer] [v_line $offer {^a=group:BUNDLE.*$}] [v_sent] \
            [v_events $sid <Renegotiated>] [dict get [calls_state] $sid state]
    } -result {{{audio 9 0} {video 0 1}} {a=group:BUNDLE 0} {} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0}} active}

# -- Case 4: the screen ----------------------------------------------------

test video-screen-share-on-the-added-content {set_screen_share marks the content added mid-call} \
    {*}$video_env -body {
        set sid [v_with_video]
        c.calls set_screen_share -sid $sid -enabled 1
        set jn [v_last_jingle description-info]
        list [v_sent] [xsearch $jn content -get @creator] [v_events $sid <ScreenShare>]
    } -result {{{description-info 1}} initiator {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 1}}}

test video-screen-share-before-video {set_screen_share on an audio call is still an error} \
    {*}$video_env -body {
        set sid [v_call]
        list [catch {c.calls set_screen_share -sid $sid -enabled 1} err] [string map [list $sid SID] $err]
    } -result {1 {set_screen_share: call SID has no video}}

test video-peer-adds-its-screen {the peer's content-add of its screen is <ScreenShare> once accepted} \
    {*}$video_env -body {
        set sid [v_call]
        set cat [j category -ns urn:xmpp:jingle:apps:category:0 -name slides]
        c.conn feed [v_action $sid content-add [list [v_content responder v1 EE:FF $cat]]]
        set before [v_events $sid <ScreenShare>]
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [video_section v1 9 passive recvonly]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        list $before [v_events $sid <ScreenShare>]
    } -result {{} {{<ScreenShare> -sid SID -jid peer@example.com -enabled 1}}}

# -- Calls that do not renegotiate ------------------------------------------

test video-group-leg-renegotiates {a group call's leg renegotiates as a 1:1 call does (since 1.3.0-rc9): the peer's content-add is an offer for the host, whose answer is a content-accept, and the page's offer goes out as a content-add} \
    {*}$video_env -body {
        # A plaintext leg, as the user allowed (groupcall's allow_clear).
        c.groupcall AllowClearNow room@conference.example.com
        set sid [c.calls StartGroupSession -room room@conference.example.com -peer $::VPEER]
        v_answer_extdisco
        c.calls local_description -sid $sid -sdp $::AUDIO_OFFER -type offer
        c.conn feed [v_accept $sid]
        c.calls media_state -sid $sid -state connected
        c.conn clear
        set ::_emitted {}
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set offer [v_mlines [v_remote_sdp $sid offer]]
        c.conn clear
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [video_section v1 9 passive recvonly]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        list $offer [v_sent] [v_events $sid <Renegotiated>]
    } -result {{{audio 9 0} {video 9 v1}} {{content-accept v1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 1}}}

test video-hangup-mid-renegotiation {hanging up with a content-add pending leaves no timer behind} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        set timer [calls_timer $sid reneg]
        c.calls hangup -sid $sid
        list [dict exists [calls_state] $sid] [expr {$timer in [tacky::clock after info]}]
    } -result {0 0}

# -- The app's backend: host, -media-renegotiate 1 --------------------------
#
# The same renegotiation where the pc is the embedding app's
# (media_host.tcl): its offers come as localDescription events, unasked,
# Tacky's answers and the peer's offers go out as media <HostCommand>, and
# the app is asked for its answer (no autoAnswer). Without the option the
# backend does not renegotiate, as before.

set host_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res \
    -backend-args {-media-backend host -media-renegotiate 1}]

set host_plain_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -backend-args {-media-backend host}]

# The app's word on the call's pc.
proc vh_app {sid args} {
    ::tacky::media::host::event [dict create pc [dict get [calls_state] $sid pc] {*}$args]
}

# The commands the app got, as {op args...} each, the pc left out; only
# those of $ops when given.
proc vh_cmds {{ops ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] ne {media <HostCommand>}} continue
        set d [dict remove [lrange $e 2 end] -pc -acc]
        set op [dict get $d -op]
        if {$ops ne "" && $op ni $ops} continue
        lappend out [list $op {*}[dict remove $d -op]]
    }
    return $out
}

# The SDP of the last setRemoteDescription of type $type the app got.
proc vh_remote_sdp {type} {
    foreach c [lreverse [vh_cmds setRemoteDescription]] {
        if {[dict get [lrange $c 1 end] -sdpType] eq $type} { return [dict get [lrange $c 1 end] -sdp] }
    }
    return ""
}

# An audio call of ours on the app's pc, accepted and connected; the wire
# and the events cleared.
proc vh_call {} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    vh_app $sid type localDescription sdpType offer sdp $::AUDIO_OFFER
    c.conn feed [v_accept $sid]
    vh_app $sid type connectionState state connected
    c.conn clear
    set ::_emitted {}
    return $sid
}

test video-host-declares-renegotiate {the host backend declares renegotiate only when opened with -renegotiate 1} \
    {*}$host_env -body {
        set on [::tacky::media capability renegotiate]
        ::tacky::media open host -renegotiate 0
        set off [::tacky::media capability renegotiate]
        ::tacky::media open host -renegotiate 1
        list $on $off [::tacky::media capability renegotiate]
    } -result {1 0 1}

test video-host-add-accepted {the app's mid-call offer is a content-add; the peer's content-accept is the app's answer, and the peer's video its track} \
    {*}$host_env -body {
        set sid [vh_call]
        vh_app $sid type localDescription sdpType offer sdp $::VIDEO_OFFER
        set sent [v_sent]
        c.conn clear
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1 EE:FF]]]
        set sdp [vh_remote_sdp answer]
        set out [list $sent [xsearch [calls_last_written] -get @type] [v_mlines $sdp] \
            [v_lines $sdp {^a=fingerprint:.*$}] [v_events $sid <Renegotiated>]]
        set ::_emitted {}
        vh_app $sid type track track tv1 kind video mid 1
        lappend out [vh_cmds {attachVideoReceiver attachVideoSender}] \
            [lmap e [v_events $sid] { lindex $e 0 }]
    } -result {{{content-add 1}} result {{audio 9 0} {video 9 1}} {{a=fingerprint:sha-256 CC:DD}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} {{attachVideoReceiver -track tv1} {attachVideoSender -track tv1 -deviceId {}}} {<VideoTrack> <VideoPreview>}}

test video-host-add-rejected {the peer's content-reject: the app is answered with the m-section rejected, the call goes on} \
    {*}$host_env -body {
        set sid [vh_call]
        vh_app $sid type localDescription sdpType offer sdp $::VIDEO_OFFER
        c.conn feed [v_action $sid content-reject [list \
            [j content -creator initiator -name 1] [j reason { j failed-application }]]]
        list [v_mlines [vh_remote_sdp answer]] [v_events $sid <Renegotiated>] \
            [dict get [calls_state] $sid state] [dict get [calls_state] $sid reneg]
    } -result {{{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer rejected the content (failed-application)}}} active {}}

test video-host-add-times-out {no answer to the app's content-add: withdrawn, the app answered rejected} \
    {*}$host_env -body {
        set ::tacky_calls::RENEG_TIMEOUT_MS 20
        try {
            set sid [vh_call]
            vh_app $sid type localDescription sdpType offer sdp $::VIDEO_OFFER
            after 60 {set ::v_wait 1}; vwait ::v_wait
            list [v_sent] [v_mlines [vh_remote_sdp answer]] \
                [dict get [lrange [lindex [v_events $sid <Renegotiated>] 0] 1 end] -rejected]
        } finally { set ::tacky_calls::RENEG_TIMEOUT_MS 30000 }
    } -result {{{content-add 1} {content-remove 1}} {{audio 9 0} {video 0 1}} 1}

test video-host-peer-add-accepted {the peer's content-add: the app gets the offer and is asked for its answer, which keeping the video is a content-accept} \
    {*}$host_env -body {
        set sid [vh_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set asked [lmap c [vh_cmds {setRemoteDescription setLocalDescription}] {
            list [lindex $c 0] [dict get [lrange $c 1 end] -sdpType]
        }]
        set offer [v_mlines [vh_remote_sdp offer]]
        c.conn clear
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [video_section v1 9 passive recvonly]]]
        vh_app $sid type localDescription sdpType answer sdp $answer
        set out [list $asked $offer [v_sent] [v_events $sid <Renegotiated>]]
        set ::_emitted {}
        vh_app $sid type track track tv1 kind video mid v1
        lappend out [vh_cmds {attachVideoReceiver attachVideoSender}]
    } -result {{{setRemoteDescription offer} {setLocalDescription answer}} {{audio 9 0} {video 9 v1}} {{content-accept v1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 1}} {{attachVideoReceiver -track tv1}}}

test video-host-peer-add-declined-by-the-app {the app's answer rejecting the peer's video is a content-reject} \
    {*}$host_env -body {
        set sid [vh_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        set answer [vsdp [concat [vhead 0 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:v1" "a=inactive"]]]
        vh_app $sid type localDescription sdpType answer sdp $answer
        list [v_sent] [xsearch [v_last_jingle content-reject] reason * -get tag] \
            [v_events $sid <Renegotiated>]
    } -result {{{content-reject v1}} decline {{<Renegotiated> -sid SID -video_local 0 -video_remote 0}}}

test video-host-peer-add-the-app-fails {the app failing to apply the peer's offer is a content-reject, and the call goes on} \
    {*}$host_env -body {
        set sid [vh_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        vh_app $sid type error op setRemoteDescription reason "no video here" sdpType offer
        list [v_sent] [xsearch [v_last_jingle content-reject] reason * -get tag] \
            [dict get [calls_state] $sid state] [dict get [calls_state] $sid reneg]
    } -result {{{content-reject v1}} failed-application active {}}

test video-host-peer-add-the-app-fails-its-answer-too {the setLocalDescription that follows an offer the app could not apply fails too: reported fatal 0, the call goes on with one content-reject (media_host.tcl's header)} \
    {*}$host_env -body {
        set sid [vh_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        vh_app $sid type error op setRemoteDescription reason "no video here" sdpType offer
        vh_app $sid type error op setLocalDescription reason "no offer to answer" fatal 0
        list [v_sent] [dict get [calls_state] $sid state] [dict get [calls_state] $sid reneg]
    } -result {{{content-reject v1}} active {}}

test video-host-peer-add-after-an-answer-the-app-could-not-apply {an answer to our content-add that the app could not apply leaves no error behind: the peer's next content-add reaches the app, which is asked for its answer, and nothing is rejected} \
    {*}$host_env -body {
        set sid [vh_call]
        vh_app $sid type localDescription sdpType offer sdp $::VIDEO_OFFER
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1 EE:FF]]]
        vh_app $sid type error op setRemoteDescription reason "bad answer" sdpType answer
        set st [dict get [calls_state] $sid state]
        c.conn clear
        set ::_emitted {}
        c.conn feed [v_action $sid content-add [list [v_content responder v2]]]
        list $st [v_sent] [lmap c [vh_cmds {setRemoteDescription setLocalDescription}] {
            list [lindex $c 0] [dict get [lrange $c 1 end] -sdpType]
        }] [dict get [calls_state] $sid reneg by]
    } -result {active {} {{setRemoteDescription offer} {setLocalDescription answer}} peer}

test video-host-without-the-option {without -media-renegotiate the host backend does not renegotiate: the peer's content-add is rejected, the app told nothing, and its offer is answered rejected} \
    {*}$host_plain_env -body {
        set sid [vh_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set out [list [v_sent] [xsearch [v_last_jingle content-reject] reason * -get tag] \
            [vh_cmds {setRemoteDescription setLocalDescription}]]
        c.conn clear
        vh_app $sid type localDescription sdpType offer sdp $::VIDEO_OFFER
        lappend out [v_sent] [v_mlines [vh_remote_sdp answer]] [v_events $sid <Renegotiated>]
    } -result {{{content-reject v1}} failed-application {} {} {{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the media backend does not renegotiate}}}}

test video-host-group-leg-renegotiates {a group call's leg on the app's pc renegotiates as a 1:1 call does: the peer's content-add is answered by the app, and the app's offer is a content-add} \
    {*}$host_env -body {
        c.groupcall AllowClearNow room@conference.example.com
        set sid [c.calls StartGroupSession -room room@conference.example.com -peer $::VPEER]
        v_answer_extdisco
        vh_app $sid type localDescription sdpType offer sdp $::AUDIO_OFFER
        c.conn feed [v_accept $sid]
        vh_app $sid type connectionState state connected
        c.conn clear
        set ::_emitted {}
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set asked [lmap c [vh_cmds {setRemoteDescription setLocalDescription}] { lindex $c 0 }]
        c.conn clear
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass passive} $::AUDIO_SECTION] \
            [video_section v1 9 passive recvonly]]]
        vh_app $sid type localDescription sdpType answer sdp $answer
        set out [list $asked [v_sent] [v_events $sid <Renegotiated>]]
        c.conn clear
        set ::_emitted {}
        set ours [vsdp [concat [vhead "0 v1 2" 4] $::AUDIO_SECTION \
            [video_section v1 9 actpass recvonly] [video_section 2]]]
        vh_app $sid type localDescription sdpType offer sdp $ours
        lappend out [v_sent]
    } -result {{setRemoteDescription setLocalDescription} {{content-accept v1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 1}} {{content-add 2}}}

# -- The native backends (since 1.2.0-beta4) -------------------------------
#
# The same renegotiation where the pc is this process's own (datachannel,
# webrtc): set_video -on 1 on an audio call adds the video track and asks
# for the offer, the peer's content-add is applied and answered by the
# backend with the camera off (a <mute/>), and what a renegotiation rejects
# or removes is let go. tests/client/mock_rtc.tcl plays webrtc's backend:
# `renegotiate` and no `autoAnswer`.

package require tacky::mockrtc
mockrtc::install

set native_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    mockrtc::reset
    mockrtc::caps {renegotiate 1 autoAnswer 0}
    tacky_media_reopen
}]

proc vn_pc {sid} { dict get [calls_state] $sid pc }

# The binding's calls since the last vn_mark, the pc and backend handles
# left out: {command args...} each.
proc vn_mark {} { set ::vn_from [llength [mockrtc::log]] }
proc vn_calls {{names ""}} {
    set out {}
    foreach entry [lrange [mockrtc::log] $::vn_from end] {
        set name [lindex $entry 0]
        if {$names ne "" && $name ni $names} continue
        lappend out [list $name {*}[lrange $entry 2 end]]
    }
    return $out
}

# An audio call of ours on the native backend, accepted and connected.
proc vn_call {} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    mockrtc::fire [vn_pc $sid] localDescription sdp $::AUDIO_OFFER sdpType offer
    c.conn feed [v_accept $sid]
    mockrtc::fire [vn_pc $sid] connectionState state connected
    c.conn clear
    set ::_emitted {}
    vn_mark
    return $sid
}

# The row's since (1 for the one <Active> told), video_track, video_preview;
# - for a field that is absent.
proc vn_shown {{since ""}} {
    set row [lindex [c.calls list] 0]
    set out {}
    foreach k {since video_track video_preview} { lappend out [dict getdef $row $k -] }
    if {$since ne ""} { lset out 0 [expr {[lindex $out 0] eq $since}] }
    return $out
}
proc vn_since {} {
    foreach e [lreverse [calls_events]] {
        if {[lindex $e 0] eq "<Active>"} { return [dict get [lrange $e 1 end] -since] }
    }
    return none
}

test video-list-of-a-voice-call-has-the-clock {calls list has <Active>'s since once the call connected, not before, and no video names in a voice call} \
    {*}$native_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        mockrtc::fire [vn_pc $sid] localDescription sdp $::AUDIO_OFFER sdpType offer
        c.conn feed [v_accept $sid]
        set out [list [vn_shown]]
        mockrtc::fire [vn_pc $sid] connectionState state connected
        lappend out [vn_shown [vn_since]]
    } -result {{- - -} {1 - -}}

test video-list-of-a-video-call-has-its-pictures {calls list has the names <VideoTrack> and <VideoPreview> told, the last ones, and drops them as the video ends: the self-view when our camera's sender fails, both when the content goes} \
    {*}$native_env -body {
        set sid [vn_call]
        dict set [lindex [lsearch -all -inline [c.calls.record info vars] *::Calls] 0] $sid answered_ts 42
        c.calls AttachVideoReceiver $sid v1
        c.calls AttachVideoSender $sid v1
        set out [list [vn_shown 42]]
        foreach {dir name} {incoming /f/peer preview /f/camera} {
            mockrtc::fire [vn_pc $sid] videoChannel track v1 direction $dir mid 1 channel [list kind stream name $name]
        }
        lappend out [vn_shown 42]
        mockrtc::fire [vn_pc $sid] videoChannel track v1 direction preview mid 1 channel {kind stream name /f/screen}
        lappend out [vn_shown 42]
        set told [lmap e [calls_events] {
            if {[lindex $e 0] ni {<VideoTrack> <VideoPreview>}} continue
            dict get [lrange $e 1 end] -name
        }]
        mockrtc::fire [vn_pc $sid] error op attachVideoSender reason gone fatal 0
        lappend out [vn_shown 42] $told
        c.calls AttachVideoSender $sid v1
        lappend out [vn_shown 42]
        c.calls SyncNativeVideo $sid 0 0
        lappend out [vn_shown 42]
    } -result {{1 - -} {1 /f/peer /f/camera} {1 /f/peer /f/screen} {1 /f/peer -} {/f/peer /f/camera /f/screen} {1 /f/peer -} {1 - -}}

# The SDP the last set-remote-description of $type carried.
proc vn_remote_sdp {type} {
    set sdp ""
    foreach call [mockrtc::calls set-remote-description] {
        if {[media_opt $call -type] eq $type} { set sdp [media_opt $call -sdp] }
    }
    return $sdp
}
proc media_opt {call opt} { lindex $call [lsearch -exact $call $opt]+1 }

# The session-info payloads we sent: tag and name.
proc vn_infos {} {
    set out {}
    foreach w [c.conn get_written] {
        if {[xsearch $w jingle -get @action] ne "session-info"} continue
        foreach p [dict get [xsearch $w jingle -get node] children] {
            lappend out [list [dict get $p tag] [xsearch $p -get @name]]
        }
    }
    return $out
}

test video-native-camera-on-adds-video {set_video -on 1 on an audio call: a video track, its camera and an offer; the offer is a content-add and the accept the answer} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1
        set asked [vn_calls]
        mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
        set sent [v_sent]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        list $asked $sent [v_mlines [vn_remote_sdp answer]] [v_events $sid <Renegotiated>] \
            [dict get [calls_state] $sid vsend] [dict get [lindex [c.calls list] 0] video_local]
    } -result {{{add-track video-1 -kind video -direction sendrecv} {attach-video-sender video-1 -device-id {}} {set-local-description -sdp {} -type offer}} {{content-add 1}} {{audio 9 0} {video 9 1}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} 1 1}

test video-native-camera-refused {a content-reject: the answer rejects the m-section, the camera is let go, the call goes on and can add video again} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1
        mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
        c.conn feed [v_action $sid content-reject [list [j content -creator initiator -name 1]]]
        set first [list [v_mlines [vn_remote_sdp answer]] [v_events $sid <Renegotiated>] \
            [dict get [calls_state] $sid vsend] [dict get [calls_state] $sid state]]
        vn_mark
        c.calls set_video -sid $sid -on 1
        list $first [vn_calls add-track] [v_events $sid <Failed>]
    } -result {{{{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer rejected the content (no reason)}}} 0 active} {{add-track video-2 -kind video -direction sendrecv}} {}}

test video-native-camera-on-twice-one-offer {a second set_video before the offer came back adds nothing} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1
        c.calls set_video -sid $sid -on 1
        llength [vn_calls add-track]
    } -result 1

test video-native-no-renegotiate {a backend that does not renegotiate (datachannel): set_video on an audio call says so in <Renegotiated>, nothing is added or sent} \
    {*}$native_env -body {
        mockrtc::caps {renegotiate 0}
        tacky_media_reopen
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1
        list [vn_calls] [v_sent] [v_events $sid <Renegotiated>]
    } -result {{} {} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the media backend does not renegotiate}}}}

test video-native-peer-adds-video {the peer's content-add: the backend applies it and answers, the accept goes out with our camera muted, and set_video brings the camera up} \
    {*}$native_env -body {
        set sid [vn_call]
        set pc [vn_pc $sid]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set asked [lmap c [vn_calls] {lindex $c 0}]
        set offer [v_mlines [vn_remote_sdp offer]]
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass active} $::AUDIO_SECTION] \
            [video_section v1 9 active sendrecv]]]
        mockrtc::fire $pc localDescription sdp $answer sdpType answer
        mockrtc::fire $pc track track peer-v kind video mid v1
        set after [list [v_sent] [vn_infos] [v_events $sid <Renegotiated>] \
            [dict get [lindex [c.calls list] 0] video_muted] [lmap c [vn_calls attach-video-receiver] {lindex $c 1}]]
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1
        list $asked $offer $after [vn_infos] [vn_calls attach-video-sender] \
            [dict get [lindex [c.calls list] 0] video_muted]
    } -result {{set-remote-description set-local-description} {{audio 9 0} {video 9 v1}} {{{content-accept v1} {session-info {}}} {{mute v1}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} 1 peer-v} {{unmute v1}} {{attach-video-sender peer-v -device-id {}}} 0}

# An audio content of the peer's in a content-add: a second microphone
# line, which the backend sends on with a new track of its own.
proc vn_audio_content {name} {
    j content -creator responder -name $name -senders both {
        j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
            j payload-type -id 111 -name opus -clockrate 48000 -channels 2
        }
        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
            -ufrag def -pwd defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                -hash sha-256 -setup actpass -body EE:FF
        }
    }
}

# The peer adds an audio content to a call we muted or hold, answered by
# the backend: the new line's track starts with the microphone live, so
# the gains go to the backend again once the answer is made (the audit of
# 2026-12-07, H1) -- the capture at 0, and on hold the speaker too.
proc vn_peer_adds_audio {sid} {
    set pc [vn_pc $sid]
    c.conn feed [v_action $sid content-add [list [vn_audio_content a2]]]
    set second [string map {a=mid:0 a=mid:a2 actpass active} $::AUDIO_SECTION]
    set answer [vsdp [concat [vhead "0 a2" 3] [string map {actpass active} $::AUDIO_SECTION] $second]]
    vn_mark
    mockrtc::fire $pc localDescription sdp $answer sdpType answer
    mockrtc::fire $pc track track peer-a2 kind audio mid a2
    lmap c [vn_calls set-audio-volume] {lrange $c 1 end}
}

test video-native-peer-adds-audio-while-muted {the peer's audio content-add on a muted call: the answer is followed by the capture at 0 on every track, the speaker as it was} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls set_mute -sid $sid -on 1 -media audio
        set after [vn_peer_adds_audio $sid]
        list [lsearch -inline [v_sent] {content-accept *}] $after
    } -result {{content-accept a2} {{-kind capture -volume 0.0} {-kind playback -volume 1.0}}}

test video-native-peer-adds-audio-on-hold {the peer's audio content-add on a held call: neither the mic nor the speaker comes back} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls set_hold -sid $sid -on 1
        set after [vn_peer_adds_audio $sid]
        list [lsearch -inline [v_sent] {content-accept *}] $after
    } -result {{content-accept a2} {{-kind capture -volume 0.0} {-kind playback -volume 0.0}}}

test video-native-peer-removes-video {the peer's content-remove: the backend answers an offer with it rejected, the video flags fall and <VideoEnded> says the video is over} \
    {*}$native_env -body {
        set sid [vn_call]
        set pc [vn_pc $sid]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass active} $::AUDIO_SECTION] \
            [video_section v1 9 active sendrecv]]]
        mockrtc::fire $pc localDescription sdp $answer sdpType answer
        mockrtc::fire $pc track track peer-v kind video mid v1
        c.calls set_video -sid $sid -on 1
        set ::_emitted {}
        c.conn clear
        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name v1]] cr1]
        set offer [v_mlines [vn_remote_sdp offer]]
        set stopped [vsdp [concat [vhead 0 4] [string map {actpass active} $::AUDIO_SECTION] \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:v1" "a=inactive"]]]
        mockrtc::fire $pc localDescription sdp $stopped sdpType answer
        set call [dict get [calls_state] $sid]
        list $offer [v_sent] [v_events $sid] [dict get $call vsend] [dict get $call vrecv] [dict get $call vtrack]
    } -result {{{audio 9 0} {video 0 v1}} {} {{<VideoEnded> -sid SID -mid video} {<Renegotiated> -sid SID -video_local 0 -video_remote 0}} 0 0 -1}

test video-native-peer-offer-fails-later {the backend reports after the fact that the peer's offer did not apply: the content is rejected and the call goes on} \
    {*}$native_env -body {
        set sid [vn_call]
        set pc [vn_pc $sid]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        c.conn clear
        mockrtc::fire $pc error op setRemoteDescription reason "no such codec" fatal 1 sdpType offer
        list [v_sent] [dict get [calls_state] $sid state] [v_events $sid <Failed>] \
            [dict get [calls_state] $sid reneg] [dict exists [calls_state] $sid contents v1]
    } -result {{{content-reject v1}} active {} {} 0}

# -- The screen as the video source (since 1.2.0-beta4) --------------------
#
# set_video -source screen on a native backend that declares screenCapture
# (webrtc on desktop Linux): the sender opens the device `screen` instead of
# the camera, on the same content; the screen ending by itself mutes our
# video and says <ScreenShare> for us.

# vn_call with our camera added and accepted: a video content we send on.
proc vn_video_call {} {
    set sid [vn_call]
    c.calls set_video -sid $sid -on 1
    mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
    c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
    c.conn clear
    set ::_emitted {}
    vn_mark
    return $sid
}

proc vn_screen_caps {} {
    mockrtc::caps {screenCapture 1}
    tacky_media_reopen
}

test video-native-screen-added-to-audio-call {set_video -source screen on an audio call: the sender opens the screen and the content-add goes as for the camera} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1 -source screen
        set asked [vn_calls {add-track attach-video-sender set-local-description}]
        mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
        list $asked [v_sent] [dict get [calls_state] $sid vsource] [dict get [c.calls status] screen]
    } -result {{{add-track video-1 -kind video -direction sendrecv} {attach-video-sender video-1 -device-id screen} {set-local-description -sdp {} -type offer}} {{content-add 1}} screen 1}

# vn_call to a gateway's user: the peer's domain answers its disco#info
# with a gateway identity before the peer proceeds.
proc vn_gateway_call {} {
    set sid [c.calls start -to peer@example.com]
    foreach w [c.conn get_written] {
        if {[xsearch $w -get @to] ne "example.com"
                || [xsearch $w query -ns http://jabber.org/protocol/disco#info -get node] eq ""} continue
        c.conn feed [j iq -type result -from example.com -to user@test.example.com/res -id [xsearch $w -get @id] {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category gateway -type telegram }
        }]
    }
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    mockrtc::fire [vn_pc $sid] localDescription sdp $::AUDIO_OFFER sdpType offer
    c.conn feed [v_accept $sid]
    mockrtc::fire [vn_pc $sid] connectionState state connected
    c.conn clear
    set ::_emitted {}
    vn_mark
    return $sid
}

test video-native-gateway-video-as-any-peer {a call through a gateway renegotiates as any peer's: the screen on its audio call opens and goes out as a content-add} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_gateway_call]
        c.calls set_video -sid $sid -on 1 -source screen
        set asked [vn_calls {add-track attach-video-sender set-local-description}]
        mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
        list $asked [v_sent] [v_events $sid <Renegotiated>] [dict get [lindex [c.calls list] 0] gateway]
    } -result {{{add-track video-1 -kind video -direction sendrecv} {attach-video-sender video-1 -device-id screen} {set-local-description -sdp {} -type offer}} {{content-add 1}} {} telegram}

test video-native-gateway-peer-adds-video {a gateway's content-add (tackygram: the Telegram user shares the screen in a voice call) is an offer for the backend, its answer a content-accept, as any peer's} \
    {*}$native_env -body {
        set sid [vn_gateway_call]
        set pc [vn_pc $sid]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set asked [lmap c [vn_calls] {lindex $c 0}]
        set offer [v_mlines [vn_remote_sdp offer]]
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass active} $::AUDIO_SECTION] \
            [video_section v1 9 active recvonly]]]
        mockrtc::fire $pc localDescription sdp $answer sdpType answer
        mockrtc::fire $pc track track peer-v kind video mid v1
        list $asked $offer [lindex [v_sent] 0] [v_events $sid <Renegotiated>] \
            [lmap c [vn_calls attach-video-receiver] {lindex $c 1}] [dict get [lindex [c.calls list] 0] gateway]
    } -result {{set-remote-description set-local-description} {{audio 9 0} {video 9 v1}} {content-accept v1} {{<Renegotiated> -sid SID -video_local 0 -video_remote 1}} peer-v telegram}

test video-native-screen-parent-window {set_video -source screen -parent_window: the backend is told the window the picker comes up over before the screen is opened; the camera tells it nothing} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_call]
        c.calls set_video -sid $sid -on 1 -source screen -parent_window wayland:abc-1
        set with [vn_calls {set-screen-parent attach-video-sender}]
        vn_mark
        c.calls set_video -sid $sid -on 1 -source camera
        list $with [vn_calls set-screen-parent]
    } -result {{{set-screen-parent wayland:abc-1} {attach-video-sender video-1 -device-id screen}} {}}

test video-native-screen-switch {on a video content the source switches with no renegotiation, and back to the preferred camera} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        set a [vn_calls set-video-device]
        set again [llength [vn_calls set-video-device]]
        c.calls set_video -sid $sid -on 1 -source screen
        lappend again [llength [vn_calls set-video-device]]
        vn_mark
        c.calls set_video -sid $sid -on 1 -source camera
        list $a $again [vn_calls set-video-device] [v_sent] [vn_calls add-track]
    } -result {{{set-video-device -id screen}} {1 1} {{set-video-device -id {}}} {} {}}

test video-native-screen-keeps-preferred-camera-out {a new preferred camera does not take a call off the screen} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        vn_mark
        c.calls apply_preferred_camera -id cam2
        vn_calls set-video-device
    } -result {}

test video-native-screen-ends {the screen ends by itself: our video is muted, the category goes back, <ScreenShare> and a <Warning> say so; the next camera on is the camera} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        c.conn clear
        set ::_emitted {}
        vn_mark
        mockrtc::fire [vn_pc $sid] deviceLost kind camera id screen reason "the screen share was cancelled"
        set lost [list [vn_calls {set-video-enabled set-video-device}] [v_events $sid] [vn_infos] [v_sent] \
            [dict get [lindex [c.calls list] 0] video_muted] [dict get [calls_state] $sid vsource]]
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1
        list $lost [vn_calls set-video-device] [vn_infos] [dict get [calls_state] $sid vsource]
    } -result {{{{set-video-enabled -on 0} {set-video-device -id {}}} {{<Warning> -sid SID -reason {screen sharing ended: the screen share was cancelled}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} {{mute 1}} {{session-info {}} {description-info 1}} 1 camera} {} {{unmute 1}} camera}

test video-native-screen-stop-camera-off {stopping a share with the camera off (-on 0 -source camera): muted first, then back to the camera, so the screen is released; the next camera on needs no switch} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 0 -source camera
        set off [list [vn_calls {set-video-enabled set-video-device}] [vn_infos] [dict get [calls_state] $sid vsource] \
            [dict get [lindex [c.calls list] 0] video_muted]]
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1 -source camera
        list $off [vn_calls set-video-device] [vn_infos] \
            [dict get [lindex [c.calls list] 0] video_muted]
    } -result {{{{set-video-enabled -on 0} {set-video-device -id {}}} {{mute 1}} camera 1} {} {{unmute 1}} 0}

test video-native-screen-stop-camera-on {stopping a share with the camera on (-on 1 -source camera) goes back to the camera unmuted} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1 -source camera
        list [vn_calls set-video-device] [vn_infos] [dict get [calls_state] $sid vsource] \
            [dict get [lindex [c.calls list] 0] video_muted]
    } -result {{{set-video-device -id {}}} {} camera 0}

test video-native-screen-lost-then-off {after the screen ended by itself, let go then, -on 0 -source camera has nothing more to do and keeps video muted} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        mockrtc::fire [vn_pc $sid] deviceLost kind camera id screen reason "stopped"
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 0 -source camera
        list [vn_calls set-video-device] [vn_infos] [dict get [calls_state] $sid vsource] \
            [dict get [lindex [c.calls list] 0] video_muted]
    } -result {{} {} camera 1}

test video-native-screen-given-up-for-no-camera {a share given up for a camera that does not open (issue #139): our video is off and the peer told, the category goes back, <ScreenShare> 0 and a <Warning> say so; the next camera on opens it again} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        c.conn clear
        set ::_emitted {}
        c.calls set_video -sid $sid -on 1 -source camera
        mockrtc::fire [vn_pc $sid] error op setVideoDevice reason "no camera could be opened" fatal 0
        set gone [list [v_events $sid] [vn_infos] [v_sent] \
            [dict get [lindex [c.calls list] 0] video_muted] [dict get [lindex [c.calls list] 0] state]]
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1 -source camera
        list $gone [vn_calls set-video-device] [vn_infos] [dict get [lindex [c.calls list] 0] video_muted]
    } -result {{{{<Warning> -sid SID -reason {no camera could be opened}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} {{mute 1}} {{session-info {}} {description-info 1}} 1 active} {{set-video-device -id {}}} {{unmute 1}} 0}

test video-native-screen-off-ends-the-capture {our video off while the screen is shared, with no -source or with the screen's, ends the share: back to the camera's device, muted, the category the camera's; nobody asked for a camera, so none opening is no <Warning>; off on the camera never opens the screen} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        set r {}
        foreach source {{} {-source screen}} {
            c.calls set_video -sid $sid -on 1 -source screen
            c.calls set_screen_share -sid $sid -enabled 1
            c.conn clear
            set ::_emitted {}
            vn_mark
            c.calls set_video -sid $sid -on 0 {*}$source
            mockrtc::fire [vn_pc $sid] error op setVideoDevice reason "no camera could be opened" fatal 0
            lappend r [list [vn_calls {set-video-enabled set-video-device}] [v_events $sid] [vn_infos] \
                [dict get [lindex [c.calls list] 0] video_muted]]
            c.calls set_video -sid $sid -on 1
        }
        vn_mark
        c.calls set_video -sid $sid -on 0 -source screen
        list [lindex $r 0] [expr {[lindex $r 0] eq [lindex $r 1]}] [vn_calls set-video-device]
    } -result {{{{set-video-enabled -on 0} {set-video-device -id {}}} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} {{mute 1}} 1} 1 {}}

test video-native-screen-share-off-ends-the-capture {set_screen_share -enabled 0 while the backend captures the screen lets the screen go with our video off, marked a screen or not} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        set r {}
        foreach marked {1 0} {
            c.calls set_video -sid $sid -on 1 -source screen
            if {$marked} { c.calls set_screen_share -sid $sid -enabled 1 }
            set ::_emitted {}
            vn_mark
            c.calls set_screen_share -sid $sid -enabled 0
            lappend r [list [vn_calls set-video-device] [v_events $sid] \
                [dict get [lindex [c.calls list] 0] video_muted] [dict get [calls_state] $sid vsource]]
        }
        set r
    } -result {{{{set-video-device -id {}}} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 1 camera} {{{set-video-device -id {}}} {} 1 camera}}

test video-native-screen-would-not-start {a screen the system cannot give (no portal, no PipeWire) is a screen that ended} \
    {*}$native_env -body {
        vn_screen_caps
        set sid [vn_video_call]
        c.calls set_video -sid $sid -on 1 -source screen
        set ::_emitted {}
        mockrtc::fire [vn_pc $sid] error op setVideoDevice reason "screen capture is not available: libpipewire-0.3.so.0 is not installed" fatal 0
        list [v_events $sid] [dict get [calls_state] $sid state]
    } -result {{{<Warning> -sid SID -reason {screen sharing ended: screen capture is not available: libpipewire-0.3.so.0 is not installed}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} active}

test video-native-screen-not-captured {a backend that captures no screen: set_video -source screen is an error, calls status says screen 0} \
    {*}$native_env -body {
        set sid [vn_call]
        list [catch {c.calls set_video -sid $sid -on 1 -source screen} err] $err \
            [dict get [c.calls status] screen] [vn_calls] \
            [catch {c.calls set_video -sid $sid -on 1 -source window} err] $err
    } -result {1 {set_video: this media backend captures no screen} 0 {} 1 {set_video: -source must be camera or screen}}

test video-native-screen-with-camera-is-said {calls status' screen_with_camera (issue #101), what a host reads before it offers camera and screen at once in a call on an SFU: 0 on a backend in this process with one video sender, though it captures a screen and renegotiates; 1 once its screen has a track of its own (screenTrack); 0 again where no screen is captured} \
    {*}$native_env -body {
        set out [dict get [c.calls status] screen_with_camera]
        foreach caps {{screenCapture 1 renegotiate 1} {screenCapture 1 renegotiate 1 screenTrack 1}
                {screenCapture 0 renegotiate 1 screenTrack 1} {screenCapture 1 renegotiate 0 screenTrack 1}} {
            mockrtc::caps $caps
            tacky_media_reopen
            lappend out [dict get [c.calls status] screen_with_camera]
        }
        set out
    } -result {0 0 1 0 0}

test video-remote-screen-with-camera-is-said {the page's backend captures both itself and adds its screen's track to a call on an SFU: calls status' screen_with_camera is 1, its screen (set_video source screen) 0} \
    {*}$video_env -body {
        set st [c.calls status]
        list [::tacky::media backend] [::tacky::media capability renegotiate] [dict get $st screen] [dict get $st screen_with_camera]
    } -result {remote 1 0 1}

test video-remote-screen-source-refused {the page's backend: -source screen is an error, the page shares its own} \
    {*}$video_env -body {
        set sid [v_call]
        list [catch {c.calls set_video -sid $sid -on 1 -source screen} err] $err [dict get [c.calls status] screen]
    } -result {1 {set_video: -source screen is for an in-process media backend; the host shares its own screen} 0}

# -- The SDP helpers -------------------------------------------------------

# -- A session-accept that leaves contents out, and what it says of the
#    peer's video (issues #137 and #138) ------------------------------------

proc va_audio {name {creator initiator}} {
    j content -creator $creator -name $name {
        j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
            j payload-type -id 111 -name opus -clockrate 48000 -channels 2
        }
        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body CC:DD
        }
    }
}

proc va_video {name {senders both}} {
    set c [v_content initiator $name CC:DD]
    dict set c attrs senders $senders
    return $c
}

# The peer's session-accept with $contents, BUNDLE naming them all.
proc va_accept {sid contents} {
    set names [lmap c $contents {xsearch $c -get @name}]
    v_action $sid session-accept [linsert $contents 0 \
        [j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
            foreach n $names { j content -ns urn:xmpp:jingle:apps:grouping:0 -name $n }
        }]] va1
}

# A video call of ours, offered: contents 0 (audio) and 1 (video). The wire
# and the events cleared.
proc va_native_call {} {
    set sid [c.calls start -to peer@example.com -video 1]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
    c.conn clear
    set ::_emitted {}
    vn_mark
    return $sid
}

proc va_video_flags {} {
    set row [lindex [c.calls list] 0]
    list [dict get $row video_local] [dict get $row video_remote]
}

# How a refused accept ended: the iq's answer, our terminate's reason, what
# the host heard, the calls left.
proc va_failed {sid} {
    set answer ""
    set why ""
    foreach w [c.conn get_written] {
        if {[xsearch $w -get @id] eq "va1"} { set answer [xsearch $w -get @type] }
        if {[xsearch $w jingle -get @action] eq "session-terminate"} {
            set why [lindex [xsearch $w jingle reason * -gather tag] 0]
        }
    }
    list $answer $why [lmap e [v_events $sid] {lindex $e 0}] [dict size [calls_state]] \
        [llength [vn_calls set-remote-description]]
}

test video-accept-without-video-goes-on {a session-accept with the audio alone: the answer keeps the offer's lines with the video rejected, and the host is told there is no video} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_audio 0]]]
        set sdp [vn_remote_sdp answer]
        set told [v_events $sid]
        set flags [va_video_flags]
        mockrtc::fire [vn_pc $sid] connectionState state connected
        list [xsearch [calls_last_written] -get @type] [v_mlines $sdp] \
            [v_line $sdp {^a=group:BUNDLE.*$}] $told $flags \
            [dict get [calls_state] $sid state] [dict keys [dict get [calls_state] $sid contents]]
    } -result {result {{audio 9 0} {video 0 1}} {a=group:BUNDLE 0} {{<VideoEnded> -sid SID -mid video} {<Renegotiated> -sid SID -video_local 0 -video_remote 0}} {0 0} active 0}

test video-accept-without-video-then-camera {the voice call it became can gain video again} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_audio 0]]]
        mockrtc::fire [vn_pc $sid] connectionState state connected
        c.conn clear
        vn_mark
        c.calls set_video -sid $sid -on 1
        set asked [lmap c [vn_calls {add-track attach-video-sender set-local-description}] {lindex $c 0}]
        set again [vsdp [concat [vhead "0 2" 5] $::AUDIO_SECTION \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "c=IN IP4 0.0.0.0" "a=mid:1" "a=inactive"] \
            [video_section 2]]]
        mockrtc::fire [vn_pc $sid] localDescription sdp $again sdpType offer
        list $asked [v_sent]
    } -result {{add-track attach-video-sender set-local-description} {{content-add 2}}}

test video-accept-without-video-camera-off {a backend that does not renegotiate (datachannel) keeps the rejected line's camera, so it is turned off} \
    {*}$native_env -body {
        mockrtc::caps {renegotiate 0 autoAnswer 1}
        tacky_media_reopen
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_audio 0]]]
        list [vn_calls set-video-enabled] [va_video_flags]
    } -result {{{set-video-enabled -on 0}} {0 0}}

test video-accept-without-video-page {the same on the page's peer connection: its answer rejects the video line} \
    {*}$video_env -body {
        set sid [c.calls start -to peer@example.com -video 1]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [va_accept $sid [list [va_audio 0]]]
        list [v_mlines [v_remote_sdp $sid answer]] [v_events $sid <Renegotiated>] [v_events $sid <Failed>]
    } -result {{{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0}} {}}

test video-accept-without-audio-fails {a session-accept with the video alone ends the call, acknowledged and terminated, nothing applied} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_video 1]]]
        va_failed $sid
    } -result {result failed-application {<VideoEnded> <Failed>} 0 0}

test video-accept-without-contents-fails {so does one with no content at all} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid {}]
        va_failed $sid
    } -result {error failed-application {<VideoEnded> <Failed>} 0 0}

test video-accept-of-a-content-not-offered-fails {a session-accept naming a content we did not offer ends the call} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_audio 0] [va_video 7]]]
        va_failed $sid
    } -result {result failed-application {<VideoEnded> <Failed>} 0 0}

test video-accept-of-a-content-twice-fails {a session-accept naming one content twice ends the call} \
    {*}$native_env -body {
        set sid [va_native_call]
        c.conn feed [va_accept $sid [list [va_audio 0] [va_audio 0]]]
        va_failed $sid
    } -result {result failed-application {<VideoEnded> <Failed>} 0 0}

test video-accept-naming-a-content-without-its-parts {a content the accept names with no RTP description, or with no transport, is not accepted: the video is left out and the host told; the audio so named ends the call} \
    {*}$native_env -body {
        set out {}
        foreach part {description transport} {
            foreach which {video audio} {
                set sid [va_native_call]
                set nodes [dict create audio [va_audio 0] video [va_video 1]]
                set c [dict get $nodes $which]
                dict set c children [lmap k [dict get $c children] {
                    if {[dict get $k tag] eq $part} continue
                    set k
                }]
                dict set nodes $which $c
                c.conn feed [va_accept $sid [dict values $nodes]]
                if {[dict size [calls_state]]} {
                    lappend out [list $which [v_mlines [vn_remote_sdp answer]] \
                        [lmap e [v_events $sid] {lindex $e 0}] [va_video_flags]]
                    c.calls hangup -sid $sid
                } else {
                    lappend out [list $which {*}[lrange [va_failed $sid] 0 1]]
                }
            }
        }
        set out
    } -result {{video {{audio 9 0} {video 0 1}} {<VideoEnded> <Renegotiated>} {0 0}} {audio result failed-application} {video {{audio 9 0} {video 0 1}} {<VideoEnded> <Renegotiated>} {0 0}} {audio result failed-application}}

test video-accept-in-another-order {a session-accept with our contents in another order: the answer has the offer's order, and a content the peer kept out of its BUNDLE stays out} \
    {*}$native_env -body {
        lmap named {{0 1} 0} {
            set sid [va_native_call]
            set iq [va_accept $sid [list [va_video 1] [va_audio 0]]]
            if {$named eq "0"} {
                set iq [v_action $sid session-accept [list \
                    [j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
                        j content -ns urn:xmpp:jingle:apps:grouping:0 -name 0
                    }] [va_video 1] [va_audio 0]] va1]
            }
            c.conn feed $iq
            set sdp [vn_remote_sdp answer]
            c.calls hangup -sid $sid
            list [v_mlines $sdp] [v_line $sdp {^a=group:BUNDLE.*$}]
        }
    } -result {{{{audio 9 0} {video 9 1}} {a=group:BUNDLE 0 1}} {{{audio 9 0} {video 9 1}} {a=group:BUNDLE 0}}}

test video-remote-of-our-call {video_remote on the caller's side is what the accepted contents say: false until the accept, then whether the peer sends} \
    {*}$native_env -body {
        lmap senders {both responder initiator none} {
            set sid [va_native_call]
            set before [lindex [va_video_flags] 1]
            c.conn feed [va_accept $sid [list [va_audio 0] [va_video 1 $senders]]]
            set after [lindex [va_video_flags] 1]
            set told [llength [v_events $sid <Renegotiated>]]
            c.calls hangup -sid $sid
            list $senders $before $after $told
        }
    } -result {{both 0 1 0} {responder 0 1 0} {initiator 0 0 0} {none 0 0 0}}

test video-sdp-align-order {the answer follows the offer's order, a missing mid rejected, BUNDLE live} \
    {*}$video_env -body {
        set offer [vsdp [concat [vhead "0 1 2" 3] $::AUDIO_SECTION [video_section 1] [video_section 2]]]
        set base [vsdp [concat [vhead "2 0"] [video_section 2] $::AUDIO_SECTION]]
        set out [calls_sdp_align $base $offer {} 9]
        list [v_mlines $out] [v_line $out {^a=group:BUNDLE.*$}] [v_line $out {^o=.*$}]
    } -result {{{audio 9 0} {video 0 1} {video 9 2}} {a=group:BUNDLE 0 2} {o=- 4611731400430051336 9 IN IP4 127.0.0.1}}

test video-sdp-align-reject {a mid named rejected keeps its place at port zero} \
    {*}$video_env -body {
        set base [vsdp [concat [vhead "0 1"] $::AUDIO_SECTION [video_section 1]]]
        set out [calls_sdp_align $base $base {1}]
        list [v_mlines $out] [v_line $out {^a=group:BUNDLE.*$}] \
            [llength [v_lines $out {^a=mid:1$}]] [regexp {a=rtpmap:96} $out]
    } -result {{{audio 9 0} {video 0 1}} {a=group:BUNDLE 0} 1 0}

test video-sdp-from-sdp-skips-rejected {a rejected m-section is no content} \
    {*}$video_env -body {
        set jn [::jinglesdp::from_sdp $::STOPPED_OFFER]
        list [xsearch $jn content -gather @name] [xsearch $jn group content -gather @name]
    } -result {0 0}

test video-offer-changes {what an offer adds and removes against the session} \
    {*}$video_env -body {
        set contents {0 {media audio removed 0} 1 {media video removed 0} 2 {media video removed 1}}
        set sdp [vsdp [concat [vhead "0 2 3" 3] $::AUDIO_SECTION \
            [list "m=video 0 UDP/TLS/RTP/SAVPF 96" "a=mid:1"] [video_section 2] [video_section 3]]]
        calls_offer_changes $contents $sdp
    } -result {{2 3} 1}

# -- Two videos: the screen beside the camera (issue #101; calls.tcl, "Two
#    videos") -----------------------------------------------------------------

set NS_TWO https://ns.another.im/jingle/two-videos/0

# The mock as webrtc is where it captures a screen.
proc v2_caps {{more {}}} {
    mockrtc::caps [dict merge {renegotiate 1 autoAnswer 0 multiReceive 1 recvonlyOffer 1 sendonly 1
        screenCapture 1 screenTrack 1 iceRestart 1 restartIce 1} $more]
    tacky_media_reopen -sfu-caps twoVideos
}

# The peer's answer to our disco#info of its full JID: with the feature, or
# not, or an error. 0 when nothing was asked.
proc v2_answers {how} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] ne "iq" || [xsearch $w query -ns http://jabber.org/protocol/disco#info] eq ""
                || [xsearch $w -get @to] ne $::VPEER} continue
        set id [xsearch $w -get @id]
        if {$how eq "error"} {
            c.conn feed [j iq -type error -from $::VPEER -to user@test.example.com -id $id {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        } else {
            c.conn feed [j iq -type result -from $::VPEER -to user@test.example.com -id $id {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category client -type pc
                    j feature -var urn:xmpp:jingle:1
                    if {$how eq "two"} { j feature -var $::NS_TWO }
                }
            }]
        }
        return 1
    }
    return 0
}

# A call of ours, connected, the peer having answered $how; with our camera
# (contents 0 and 1) when $video.
proc v2_call {{how two} {video 1}} {
    set sid [c.calls start -to peer@example.com -video $video]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    set ::v2_asked ""
    if {$how ne ""} { set ::v2_asked [v2_answers $how] }
    mockrtc::fire [vn_pc $sid] localDescription sdp [expr {$video ? $::VIDEO_OFFER : $::AUDIO_OFFER}] sdpType offer
    if {$video} {
        c.conn feed [va_accept $sid [list [va_audio 0] [va_video 1]]]
        c.calls AttachVideoSender $sid video
    } else {
        c.conn feed [v_accept $sid]
    }
    mockrtc::fire [vn_pc $sid] connectionState state connected
    v2_mark
    return $sid
}

# A call the peer made (we are the responder), its audio alone, connected.
proc v2_callee {{how two}} {
    c.conn feed [calls_jmi_in propose v2in $::VPEER]
    c.calls accept -sid v2in
    c.conn feed [v_action v2in session-initiate [list [va_audio 0]] si1]
    v_answer_extdisco
    v2_answers $how
    set answer [vsdp [concat [vhead 0] [string map {actpass active} $::AUDIO_SECTION]]]
    mockrtc::fire [vn_pc v2in] localDescription sdp $answer sdpType answer
    mockrtc::fire [vn_pc v2in] connectionState state connected
    v2_mark
    return v2in
}

proc v2_mark {} {
    c.conn clear
    set ::_emitted {}
    vn_mark
}

# Timers due now run (RenegSettled).
proc v2_settle {} {
    after 5 {set ::v2_t 1}
    vwait ::v2_t
}

# The media calls since the mark, `name what` each, for the ones that matter.
proc v2_media {} {
    set out {}
    foreach c [vn_calls {add-track remove-track republish-track attach-video-sender attach-video-receiver
            set-local-description set-remote-description set-video-enabled set-screen-enabled
            set-video-device restart-ice}] {
        set name [lindex $c 0]
        set rest [lrange $c 1 end]
        switch -- $name {
            set-local-description - set-remote-description { set rest [media_opt $c -type] }
        }
        lappend out [string map [list screen-$::v2_who.. ""] [concat $name $rest]]
    }
    return $out
}
set v2_who x

# Our own screen's track in the pc, as we named it.
proc v2_track {sid} { dict get [calls_state] $sid share_track }

# An offer of ours: audio, then `mid track dir port` for each video line.
proc v2_offer {lines {version 5}} {
    set names 0
    set secs {}
    foreach {mid track dir port} $lines {
        if {$port} { lappend names $mid }
        set sec [video_section $mid $port actpass $dir]
        if {$track ne ""} { lappend sec "a=msid:tacky $track" }
        lappend secs {*}$sec
    }
    vsdp [concat [vhead $names $version] $::AUDIO_SECTION $secs]
}

# The screen asked for on a call that has our camera: offered as content 2.
proc v2_share {sid} {
    c.calls set_screen_share -sid $sid -enabled 1
    v2_offered $sid
}
proc v2_offered {sid {mid 2}} {
    mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
        sdp [v2_offer [list 1 video sendrecv 9 $mid [v2_track $sid] sendonly 9]]
}
proc v2_taken {sid {mid 2} {creator initiator} {senders initiator}} {
    set c [v_content $creator $mid CC:DD]
    dict set c attrs senders $senders
    c.conn feed [v_action $sid content-accept [list $c] ca9]
}
# Shared and taken by the peer.
proc v2_shared {{video 1}} {
    set sid [v2_call two $video]
    v2_share $sid
    v2_taken $sid
    return $sid
}

# The peer's screen as a content-add.
proc v2_theirs {sid {mid s1} {creator responder} {id ca1}} {
    set c [v_content $creator $mid CC:DD [j category -ns urn:xmpp:jingle:apps:category:0 -name slides]]
    dict set c attrs senders $creator
    c.conn feed [v_action $sid content-add [list $c] $id]
}

# The jingle error condition we answered the peer's stanza $id with.
proc v2_error {id} {
    foreach w [c.conn get_written] {
        if {[xsearch $w -get @id] eq $id && [xsearch $w -get @type] eq "error"} {
            return [xsearch $w error * -gather tag]
        }
    }
    return ""
}
# The peer turns our last set away with a tie-break.
proc v2_tie {sid} {
    set id ""
    foreach w [c.conn get_written] {
        if {[xsearch $w jingle -get @action] eq "content-add"} { set id [xsearch $w -get @id] }
    }
    c.conn feed [j iq -type error -from $::VPEER -to user@test.example.com -id $id {
        j error -type cancel {
            j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j tie-break -ns urn:xmpp:jingle:errors:1
        }
    }]
}
proc v2_told {sid} {
    set out {}
    foreach e [v_events $sid] {
        if {[lindex $e 0] in {<ScreenShare> <ScreenWithCamera> <Warning> <VideoEnded>}} { lappend out $e }
    }
    return $out
}

test video-two-the-peer-is-asked {a call asks the peer's full JID whether it takes two videos: screen_with_camera is 0 before the answer, 1 with the feature (and told), 0 without it or with an error; calls status says it of the call and of no call} \
    {*}$native_env -body {
        v2_caps
        set out {}
        foreach how {two one error} {
            set sid [c.calls start -to peer@example.com]
            c.conn feed [calls_jmi_in proceed $sid $::VPEER]
            v_answer_extdisco
            set before [dict get [c.calls status -sid $sid] screen_with_camera]
            set ::_emitted {}
            set asked [v2_answers $how]
            lappend out [list $before $asked [dict get [c.calls status -sid $sid] screen_with_camera] \
                [dict get [lindex [c.calls list] 0] screen_with_camera] [v2_told $sid]]
            c.calls hangup -sid $sid
        }
        lappend out [dict get [c.calls status] screen_with_camera] [catch {c.calls status -sid nosuch}]
    } -result {{0 1 1 1 {{<ScreenWithCamera> -sid SID -enabled 1}}} {0 1 0 0 {}} {0 1 0 0 {}} 1 1}

test video-two-is-announced-where-it-works {the feature is announced where the host said that it shows two videos (-sfu-caps twoVideos) and the backend takes them: webrtc, a screen captured or not, and the page; never unsaid, never on datachannel or the app's} \
    {*}$native_env -body {
        set said {{} { expr {$::NS_TWO in [calls_features [::tacky::media capabilities]]} }}
        tacky_media_reopen -sfu-caps twoVideos
        set out [apply $said]
        v2_caps {screenCapture 0 screenTrack 0}
        lappend out [apply $said]
        tacky_media_reopen
        lappend out [apply $said]
        tacky_media_reopen -sfu-caps {multiReceive sendonly}
        lappend out [apply $said]
        foreach {name args} {host {-emit list -renegotiate 1} remote {} remote {-sfu-caps twoVideos}} {
            ::tacky::media open $name {*}$args
            lappend out [apply $said]
        }
        ::tacky::media open remote -sfu-caps {}
        set out
    } -result {0 1 0 0 0 0 1}

test video-two-unsaid-is-the-old-way {webrtc under a host that did not say twoVideos: nobody is asked, the call says no two at once (a call on an SFU still does), a peer that would take two gets the screen in the camera's place, and its content-add crossing ours is rejected as before} \
    {*}$native_env -body {
        v2_caps
        tacky_media_reopen
        set sid [v2_call two]
        set out [list $::v2_asked [dict get [c.calls status -sid $sid] screen_with_camera] [dict get [c.calls status] screen_with_camera]]
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        lappend out [v2_media] [v_sent] [dict get [calls_state] $sid share]
        c.calls hangup -sid $sid
        set sid [v2_call two 0]
        c.calls set_video -sid $sid -on 1
        mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
        c.conn clear
        v2_theirs $sid
        lappend out [v_sent] [v2_error ca1]
    } -result {0 0 1 {{set-video-device -id screen}} {{description-info 1}} 0 {{content-reject s1}} {}}

test video-two-datachannel-says-no {a backend with one video sender asks nobody and says 0 of the call} \
    {*}$native_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        list [v2_answers two] [dict get [c.calls status -sid $sid] screen_with_camera]
    } -result {0 0}

test video-two-the-screen-is-a-content-of-its-own {set_screen_share with a peer that takes two: the screen on a track of its own, offered in a content-add marked slides that only we send on; the camera, its content and its sender untouched; the self-view told apart} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        c.calls set_screen_share -sid $sid -enabled 1 -parent_window x11:1f
        set t [v2_track $sid]
        set asked [string map [list $t TRACK] [v2_media]]
        mockrtc::fire [vn_pc $sid] videoChannel track $t direction preview mid video channel {kind stream name /f/screen}
        v2_offered $sid
        set jn [v_last_jingle content-add]
        set c [xsearch $jn content -get node]
        set sent [v_sent]
        v2_mark
        v2_taken $sid
        set row [lindex [c.calls list] 0]
        list $asked $sent [xsearch $c -get @senders] [xsearch $c description category -get @name] \
            [xsearch $c transport fingerprint -get body] [xsearch $jn group content -gather @name] \
            [v2_media] [v_mlines [vn_remote_sdp answer]] [v_events $sid <Renegotiated>] \
            [dict get $row screen] [dict get $row screen_preview] [dict get $row video_muted] \
            [dict get $row category] [vn_infos]
    } -result {{{add-track TRACK -kind video -direction sendonly -source screen} {attach-video-sender TRACK -device-id screen} {set-local-description offer}} {{content-add 2}} initiator slides AA:BB:CC:DD {0 1 2} {{set-remote-description answer}} {{audio 9 0} {video 9 1} {video 9 2}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} 1 /f/screen 0 camera {}}

test video-two-the-end-of-a-share {set_screen_share 0: the track goes first, then a content-remove of it alone, then the pc's own offer, whose dead line is answered rejected; the camera stays as it was} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        set t [v2_track $sid]
        v2_mark
        c.calls set_screen_share -sid $sid -enabled 0
        set at_once [string map [list $t TRACK] [v2_media]]
        set sent [v_sent]
        v2_settle
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer {1 video sendrecv 9 2 "" inactive 9}]
        list $at_once $sent [lrange [v2_media] 1 end] [v_sent] [v_mlines [vn_remote_sdp answer]] \
            [v2_told $sid] [dict get [lindex [c.calls list] 0] screen] [vn_infos]
    } -result {{{remove-track TRACK}} {{content-remove 2}} {{set-local-description offer} {set-remote-description answer}} {{content-remove 2}} {{audio 9 0} {video 9 1} {video 0 2}} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 0 {}}

test video-two-a-second-share {shared again after the end: a new track and a new content} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        set first [v2_track $sid]
        c.calls set_screen_share -sid $sid -enabled 0
        v2_settle
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer {1 video sendrecv 9 2 "" inactive 9}]
        v2_mark
        c.calls set_screen_share -sid $sid -enabled 1
        set t [v2_track $sid]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list 1 video sendrecv 9 2 "" inactive 0 3 $t sendonly 9]]
        set sent [v_sent]
        v2_taken $sid 3
        list [expr {$t ne $first}] $sent [v_mlines [vn_remote_sdp answer]]
    } -result {1 {{content-add 3}} {{audio 9 0} {video 9 1} {video 0 2} {video 9 3}}}

test video-two-the-camera-is-turned-alone {set_video while the screen is shared beside: the camera's mute, named, and nothing of the screen; off and on again the share goes on} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        v2_mark
        c.calls set_video -sid $sid -on 0
        c.calls set_video -sid $sid -on 1
        c.calls set_mute -sid $sid -on 1
        list [v2_media] [vn_infos] [v2_told $sid] [dict get [lindex [c.calls list] 0] screen]
    } -result {{{set-video-enabled -on 0} {set-video-enabled -on 1} {set-video-enabled -on 1} {set-video-enabled -on 0}} {{mute 1} {unmute 1} {mute 0} {mute 1}} {} 1}

test video-two-the-screen-without-a-camera {a voice call: the screen alone is shared, the camera added beside it later as its own content} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        c.calls set_screen_share -sid $sid -enabled 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 [v2_track $sid] sendonly 9]]
        v2_taken $sid 1
        set out [list [v_sent] [va_video_flags]]
        v2_mark
        c.calls set_video -sid $sid -on 1
        set asked [lmap c [v2_media] { lrange $c 0 1 }]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list 1 [v2_track $sid] sendonly 9 2 video-9 sendrecv 9]]
        set c [v_content initiator 2 CC:DD]
        c.conn feed [v_action $sid content-accept [list $c] ca9]
        lappend out [lindex $asked 0 0] [lrange $asked end-1 end] [v_sent] [va_video_flags] \
            [xsearch [v_last_jingle content-add] content description category]
    } -result {{{content-add 1}} {0 0} add-track {{attach-video-sender video-2} {set-local-description offer}} {{content-add 2}} {1 1} {}}

test video-two-camera-and-screen-in-quick-succession {the camera turned on while the screen's exchange runs waits for it and is added then, not refused} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        c.calls set_screen_share -sid $sid -enabled 1
        c.calls set_video -sid $sid -on 1
        set early [llength [vn_calls add-track]]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 [v2_track $sid] sendonly 9]]
        v2_taken $sid 1
        v2_settle
        list $early [llength [vn_calls add-track]] [v2_told $sid]
    } -result {1 2 {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 1}}}

test video-native-camera-on-during-an-ice-restart {the camera turned on while an ICE restart has the pc waits for it and is offered then, not refused, whatever the peer takes; off again meanwhile, nothing is offered} \
    {*}$native_env -body {
        v2_caps
        set out {}
        foreach {how presses} {two 1 one 1 two {1 0} two {1 0 1}} {
            set sid [v2_call $how 0]
            mockrtc::fire [vn_pc $sid] connectionState state failed
            calls_probed $sid
            foreach on $presses { c.calls set_video -sid $sid -on $on }
            set early [llength [vn_calls add-track]]
            mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [string map {abcd wxyz} $::AUDIO_OFFER]
            c.conn feed [v_action $sid transport-info [list [j content -creator initiator -name 0 {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
            }]] ti1]
            v2_settle
            lappend early [llength [vn_calls add-track]]
            mockrtc::fire [vn_pc $sid] connectionState state connected
            v2_settle
            lappend out $early [llength [vn_calls add-track]] [llength [v_events $sid <Renegotiated>]]
            c.calls hangup -sid $sid
        }
        set out
    } -result {{0 0} 1 0 {0 0} 1 0 {0 0} 0 0 {0 0} 1 0}

test video-native-camera-on-while-the-path-is-broken {a camera or a screen turned on while the media path is broken is offered once the path is back, whatever the peer takes (a line added before that never sends in libwebrtc); off again meanwhile, nothing is offered; a call that ends so ends as ever} \
    {*}$native_env -body {
        v2_caps
        set out {}
        foreach {how verb presses back} {
            two set_video 1 connected one set_video 1 connected two set_video {1 0} connected
            two set_screen_share 1 connected two set_screen_share {1 0} connected two set_video 1 closed
        } {
            set sid [v2_call $how 0]
            mockrtc::fire [vn_pc $sid] connectionState state disconnected
            foreach on $presses {
                c.calls $verb -sid $sid [expr {$verb eq "set_video" ? "-on" : "-enabled"}] $on
            }
            v2_settle
            set row [list [llength [vn_calls add-track]]]
            mockrtc::fire [vn_pc $sid] connectionState state $back
            v2_settle
            lappend row [llength [vn_calls add-track]] [llength [v_events $sid <Renegotiated>]]
            lappend out $row
            if {$back eq "connected"} { c.calls hangup -sid $sid }
        }
        lappend out [dict exists [calls_state] $sid]
    } -result {{0 1 0} {0 1 0} {0 0 0} {0 1 0} {0 0 0} {0 0 0} 0}

test video-native-peer-adds-while-the-path-is-broken {the peer's content-add while our media path is broken is answered once the path is back; taken back meanwhile, never; and where the path stays away, after HELD_PATH_MS} \
    {*}$native_env -body {
        v2_caps
        set ms $::tacky_calls::HELD_PATH_MS
        set out {}
        try {
            foreach {how then} {two connected one connected two removed two wait} {
                set ::tacky_calls::HELD_PATH_MS [expr {$then eq "wait" ? 10 : 60000}]
                set sid [v2_call $how 0]
                mockrtc::fire [vn_pc $sid] connectionState state disconnected
                c.conn feed [v_action $sid content-add [list [v_content responder v1]] ca1]
                set row [list [llength [vn_calls set-remote-description]]]
                switch -- $then {
                    removed {
                        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name v1]] cr1]
                        mockrtc::fire [vn_pc $sid] connectionState state connected
                    }
                    wait { after 60 {set ::v2_t 1}; vwait ::v2_t }
                    default { mockrtc::fire [vn_pc $sid] connectionState state connected }
                }
                v2_settle
                lappend row [llength [vn_calls set-remote-description]] [dict get [calls_state] $sid held_add]
                lappend out $row
                c.calls hangup -sid $sid
            }
        } finally { set ::tacky_calls::HELD_PATH_MS $ms }
        set out
    } -result {{0 1 {}} {0 1 {}} {0 0 {}} {0 1 {}}}

test video-native-camera-after-the-peer-added-on-a-broken-path {the peer's camera taken while our media path was still broken: its line only brings (a line made then never sends in libwebrtc), and our camera, turned on before the path is back or after, goes out on a line of its own, whatever the peer takes; asked again once it is offered, nothing more is added} \
    {*}$native_env -body {
        v2_caps
        set ms $::tacky_calls::HELD_PATH_MS
        set out {}
        try {
            set ::tacky_calls::HELD_PATH_MS 10
            foreach {how when} {two after one after two before one before} {
                set sid [v2_call $how 0]
                mockrtc::fire [vn_pc $sid] connectionState state disconnected
                c.conn feed [v_action $sid content-add [list [v_content responder v1]] ca1]
                after 60 {set ::v2_t 1}; vwait ::v2_t
                set row [list [v_lines [vn_remote_sdp offer] {^a=(sendrecv|sendonly|recvonly)}]]
                mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {v1 "" recvonly 9}]
                lappend row [xsearch [v_last_jingle content-accept] content -get @senders] \
                    [llength [vn_infos]] [lrange [lindex [v_events $sid <Renegotiated>] end] 3 6]
                if {$when eq "before"} { c.calls set_video -sid $sid -on 1 }
                lappend row [llength [vn_calls add-track]]
                mockrtc::fire [vn_pc $sid] connectionState state connected
                v2_settle
                lappend row [llength [vn_calls add-track]]
                if {$when eq "after"} { c.calls set_video -sid $sid -on 1 }
                lappend row {*}[lmap c [vn_calls add-track] { media_opt $c -own-line }]
                set track [lindex [vn_calls add-track] 0 1]
                mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
                    sdp [v2_offer [list v1 "" recvonly 9 2 $track sendrecv 9] 6]
                lappend row [lindex [v_sent] end]
                v2_taken $sid 2 initiator both
                v2_settle
                c.calls set_video -sid $sid -on 0
                c.calls set_video -sid $sid -on 1
                lappend row [llength [vn_calls add-track]] [llength [vn_calls attach-video-sender]] \
                    [lrange [lindex [v_events $sid <Renegotiated>] end] 3 6]
                lappend out $row
                c.calls hangup -sid $sid
            }
        } finally { set ::tacky_calls::HELD_PATH_MS $ms }
        lassign $out a b c d
        list $a [expr {$a eq $b}] $c [expr {$c eq $d}]
    } -result {{{a=sendonly a=sendrecv} responder 0 {-video_local 0 -video_remote 1} 0 0 1 {content-add 2} 1 1 {-video_local 1 -video_remote 1}} 1 {{a=sendonly a=sendrecv} responder 0 {-video_local 0 -video_remote 1} 0 1 1 {content-add 2} 1 1 {-video_local 1 -video_remote 1}} 1}

test video-two-stopped-before-it-is-offered {the share ended while its offer is being made: the capture is let go at once and nothing of it reaches the peer} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        c.calls set_screen_share -sid $sid -enabled 1
        set t [v2_track $sid]
        c.calls set_screen_share -sid $sid -enabled 0
        set media [lindex [string map [list $t TRACK] [v2_media]] end]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list 1 video sendrecv 9 2 $t sendonly 9]]
        list $media [v_sent] [v_mlines [vn_remote_sdp answer]] [dict get [calls_state] $sid reneg]
    } -result {{remove-track TRACK} {} {{audio 9 0} {video 9 1} {video 0 2}} {}}

test video-two-stopped-before-it-is-answered {ended with the content-add unanswered: the capture let go, a content-remove, the pc's offer answered without it; the peer's late accept is out of order and shares nothing} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_share $sid
        set t [v2_track $sid]
        v2_mark
        c.calls set_screen_share -sid $sid -enabled 0
        set media [string map [list $t TRACK] [v2_media]]
        v2_taken $sid
        list $media [v_sent] [v_mlines [vn_remote_sdp answer]] [v2_error ca9] \
            [dict get [lindex [c.calls list] 0] screen] [v_events $sid <Renegotiated>]
    } -result {{{remove-track TRACK} {set-remote-description answer}} {{content-remove 2}} {{audio 9 0} {video 9 1} {video 0 2}} {unexpected-request out-of-order} 0 {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}}}

test video-two-refused {the peer said it takes two and turns the screen away: the capture is let go, the share over with a reason, the call told as one-video from then on; camera and call go on} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_share $sid
        set t [v2_track $sid]
        v2_mark
        c.conn feed [v_action $sid content-reject [list [j content -creator initiator -name 2] \
            [j reason { j failed-application }]]]
        set media [string map [list $t TRACK] [v2_media]]
        v2_settle
        list $media [v_sent] [v2_told $sid] [v_events $sid <Renegotiated>] \
            [dict get [c.calls status -sid $sid] screen_with_camera] [dict get [calls_state] $sid state] \
            [dict get [calls_state] $sid vsend] [llength [vn_calls set-local-description]]
    } -result {{{remove-track TRACK} {set-remote-description answer}} {} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0} {<ScreenWithCamera> -sid SID -enabled 0} {<Warning> -sid SID -reason {the screen was not shared: the peer rejected the content (failed-application)}}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} 0 active 1 0}

test video-two-the-peer-takes-it-off {the peer's content-remove of our screen ends the capture} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        set t [v2_track $sid]
        v2_mark
        c.conn feed [v_action $sid content-remove [list [j content -creator initiator -name 2]] cr1]
        list [string map [list $t TRACK] [v2_media]] [v_sent] [v2_told $sid] [dict get [calls_state] $sid state]
    } -result {{{remove-track TRACK} {set-video-enabled -on 1}} {} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} active}

test video-two-the-screen-ends-by-itself {the portal's share stopped: the content goes, the camera stays} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        set t [v2_track $sid]
        v2_mark
        mockrtc::fire [vn_pc $sid] deviceLost kind camera id screen reason stopped
        list [string map [list $t TRACK] [v2_media]] [v_sent] [v2_told $sid] [dict get [calls_state] $sid video_muted]
    } -result {{{remove-track TRACK}} {{content-remove 2}} {{<Warning> -sid SID -reason {screen sharing ended: stopped}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 0}

test video-two-no-capture-at-once {no screen to capture, said while it is asked for: nothing is offered} \
    {*}$native_env -body {
        v2_caps
        mockrtc::fail add-track "no screen" *screen*
        set sid [v2_call]
        c.calls set_screen_share -sid $sid -enabled 1
        list [v_sent] [v2_told $sid] [dict get [lindex [c.calls list] 0] screen] [llength [vn_calls set-local-description]]
    } -result {{} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 1} {<Warning> -sid SID -reason {the screen was not shared: no screen}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 0 0}

test video-two-hold-stops-both-pictures {held, neither the camera nor the screen is sent; after, both are, the capture having been kept} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        v2_mark
        c.calls set_hold -sid $sid -on 1
        c.calls set_hold -sid $sid -on 0
        v2_media
    } -result {{set-video-enabled -on 0} {set-screen-enabled 0} {set-video-enabled -on 1} {set-screen-enabled 1}}

test video-two-a-one-video-peer-keeps-the-old-way {a peer without the feature: set_screen_share marks the one video and adds nothing, set_video -source screen puts the screen in the camera's place} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call one]
        c.calls set_video -sid $sid -on 1 -source screen
        c.calls set_screen_share -sid $sid -enabled 1
        set on [list [v2_media] [v_sent]]
        v2_mark
        c.calls set_video -sid $sid -on 0
        list $on [v2_media] [v_sent] [dict get [calls_state] $sid share]
    } -result {{{{set-video-device -id screen}} {{description-info 1}}} {{set-video-enabled -on 0} {set-video-device -id {}}} {{session-info {}} {description-info 1}} 0}

test video-two-the-peers-screen {the peer's content-add marked slides: its screen, on a stream of its own, told by <ScreenShare> with mid and name and in the row, the camera's flags and category as they were; its content-remove is the end of it alone} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] track track rs1 kind video mid s1
        mockrtc::fire [vn_pc $sid] videoChannel track rs1 direction incoming mid s1 channel {kind stream name /f/their-screen}
        set before [v2_told $sid]
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer \
            sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        set row [lindex [c.calls list] 0]
        set out [list $before [v2_told $sid] [lsearch -all -inline [v2_media] attach*] [v_sent] \
            [dict get $row peer_screen] [dict get $row peer_screen_track] [dict get $row category] \
            [dict get $row video_remote] [vn_infos]]
        v2_mark
        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name s1]] cr1]
        lappend out [v2_told $sid] [dict exists [lindex [c.calls list] 0] peer_screen] \
            [v_mlines [vn_remote_sdp offer]] [va_video_flags]
    } -result {{} {{<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s1 -name /f/their-screen}} {{attach-video-receiver rs1}} {{content-accept s1}} s1 /f/their-screen camera 1 {} {{<ScreenShare> -sid SID -jid peer@example.com -enabled 0 -mid s1}} 0 {{audio 9 0} {video 9 1} {video 0 s1}} {1 1}}

test video-two-mutes-and-categories-are-the-cameras {with the peer's screen beside: its mute naming the screen's content moves nothing, a description-info of the camera's is the camera's} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        v2_mark
        c.conn feed [v_action $sid session-info [list [j mute -ns urn:xmpp:jingle:apps:rtp:info:1 -creator responder -name s1]] m1]
        set out [dict get [lindex [c.calls list] 0] peer_video_muted]
        c.conn feed [v_action $sid description-info [list [j content -creator responder -name s1 {
            j description -ns $::NS_RTP -media video { j category -ns urn:xmpp:jingle:apps:category:0 -name slides }
        }]] d1]
        lappend out [v2_told $sid] [dict get [lindex [c.calls list] 0] category]
    } -result {0 {} camera}

test video-two-a-second-screen-of-theirs-refused {one shared screen of a peer's at a time} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        c.conn clear
        v2_theirs $sid s2 responder ca2
        list [v_sent] [dict get [lindex [c.calls list] 0] peer_screen]
    } -result {{{content-reject s2}} s1}

test video-two-both-share {our screen and the peer's at once: two contents, each its owner's, told apart} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        v2_mark
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer \
            sdp [v2_offer [list 1 video sendrecv 9 2 [v2_track $sid] sendonly 9 s1 "" recvonly 9]]
        set row [lindex [c.calls list] 0]
        set sent [v_sent]
        c.calls set_screen_share -sid $sid -enabled 0
        list $sent [dict get $row screen] [dict get $row peer_screen] [v_sent] \
            [dict get [lindex [c.calls list] 0] peer_screen]
    } -result {{{content-accept s1}} 1 s1 {{content-accept s1} {content-remove 2}} s1}

test video-two-crossing-we-are-the-initiator {both add at once, the call ours: the peer's is answered with a tie-break (XEP-0166 7.2.16) and ours goes on, also while our offer is only being made} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        c.calls set_screen_share -sid $sid -enabled 1
        v2_theirs $sid s1 responder early
        v2_offered $sid
        v2_theirs $sid s1 responder late
        v2_taken $sid
        list [v2_error early] [v2_error late] [v_sent] [dict get [lindex [c.calls list] 0] screen] \
            [dict get [calls_state] $sid share_name]
    } -result {{conflict tie-break} {conflict tie-break} {{content-add 2}} 1 2}

# We are the responder, the screen offered as content 1.
proc v2_callee_share {} {
    set sid [v2_callee]
    c.calls set_screen_share -sid $sid -enabled 1
    mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 [v2_track $sid] sendonly 9]]
    return $sid
}
# How it went on: theirs taken, ours offered again on the same track (the
# user picks once).
proc v2_after_theirs {sid t} {
    set media [string map [list $t TRACK] [v2_media]]
    mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}]
    v2_settle
    set again [expr {[v2_track $sid] eq $t}]
    mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
        sdp [v2_offer [list s1 "" recvonly 9 2 $t sendonly 9]]
    v2_taken $sid 2 responder responder
    list $media $again [v_sent] [dict get [lindex [c.calls list] 0] screen] \
        [dict get [lindex [c.calls list] 0] peer_screen] [v_mlines [vn_remote_sdp offer]] \
        [v_mlines [vn_remote_sdp answer]] [v2_told $sid]
}
set V2_AFTER {{{republish-track TRACK} {set-remote-description answer} {set-remote-description offer} {set-local-description answer}} 1 {{content-accept s1} {content-add 2}} 1 s1 {{audio 9 0} {video 0 1} {video 9 s1}} {{audio 9 0} {video 9 s1} {video 9 2}} {{<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s1}}}

test video-two-crossing-theirs-first {both add at once, the call theirs, their content-add read before the tie-break of ours: ours is said to be dropped, theirs is taken, ours offered again after it without a new pick} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        set wire [c.conn get_written]
        set t [v2_track $sid]
        v2_mark
        v2_theirs $sid s1 initiator
        v2_after_theirs $sid $t
    } -result [lreplace $V2_AFTER 2 2 {{content-remove 1} {content-accept s1} {content-add 2}}]

test video-two-crossing-the-tie-break-first {the same with the tie-break read first: ours waits for theirs} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        set t [v2_track $sid]
        v2_tie $sid
        v2_mark
        v2_theirs $sid s1 initiator
        v2_after_theirs $sid $t
    } -result $V2_AFTER

test video-two-crossing-while-our-offer-is-made {theirs comes before our offer is even there: held, then taken in its place} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee]
        c.calls set_screen_share -sid $sid -enabled 1
        set t [v2_track $sid]
        v2_mark
        v2_theirs $sid s1 initiator
        set held [v2_media]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 $t sendonly 9]]
        list $held [v2_after_theirs $sid $t]
    } -result [list {} $V2_AFTER]

test video-two-a-tie-break-and-nothing-after {turned away with a tie-break and no action of the peer's comes: offered again, and given up after MAX_SHARE_TRIES} \
    {*}$native_env -body {
        set ::tacky_calls::TIE_WAIT_MS 5
        set ::tacky_calls::MAX_SHARE_TRIES 2
        try {
            v2_caps
            set sid [v2_callee_share]
            set t [v2_track $sid]
            set n {}
            foreach try {1 2} {
                v2_tie $sid
                after 30 {set ::v2_t 1}; vwait ::v2_t
                lappend n [llength [vn_calls set-local-description]]
                mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 $t sendonly 9]]
            }
            v2_mark
            c.calls list
            set was [dict get [lindex [c.calls list] 0] screen]
            c.conn feed [v_action $sid content-reject [list [j content -creator responder -name 1]]]
            list $n $was [dict get [lindex [c.calls list] 0] screen] [dict get [calls_state] $sid state]
        } finally {
            set ::tacky_calls::TIE_WAIT_MS 1500
            set ::tacky_calls::MAX_SHARE_TRIES 5
        }
    } -result {{2 3} 1 0 active}

test video-two-an-ice-restart-takes-our-add-back {the path breaks while the screen is being added, and the peer, whose path is broken too, does not answer: the add is taken back and the restart goes at once, naming the session's contents; the screen is offered again on the same track once the path is back} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_share $sid
        v2_mark
        set t [v2_track $sid]
        mockrtc::fire [vn_pc $sid] connectionState state failed
        calls_probed $sid
        set out [list [v_sent] [string map [list $t TRACK] [v2_media]]]
        v2_mark
        # The restart's offer has the screen's next line in it.
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [string map {abcd wxyz} [v2_offer [list 1 video sendrecv 9 2 "" inactive 0 3 $t sendonly 9]]]
        c.conn feed [v_action $sid transport-info [list [j content -creator initiator -name 0 {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
        }]] ti1]
        v2_settle
        lappend out [v_sent] [string map [list $t TRACK] [v2_media]]
        v2_mark
        mockrtc::fire [vn_pc $sid] connectionState state connected
        v2_settle
        lappend out [v2_media]
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list 1 video sendrecv 9 2 "" inactive 0 3 $t sendonly 9]]
        lappend out [v_sent] [dict get [calls_state] $sid share_name]
    } -result {{{content-remove 2}} {{republish-track TRACK} {set-remote-description answer} restart-ice {set-local-description offer}} {{transport-info {0 1}} {transport-info {0 1}}} {{republish-track TRACK} {set-remote-description answer}} {{set-local-description offer}} {{content-add 3}} 3}

test video-two-an-ice-restart-waits {the path is up and silent while the screen is being added: the restart comes after the exchange and names all three contents} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_share $sid
        v2_mark
        c.calls RestartIce $sid
        set early [v2_media]
        v2_taken $sid
        v2_settle
        set media [v2_media]
        c.conn clear
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [string map {abcd wxyz} [v2_offer [list 1 video sendrecv 9 2 [v2_track $sid] sendonly 9]]]
        list $early $media [v_sent] [dict get [calls_state] $sid state]
    } -result {{} {{set-remote-description answer} restart-ice {set-local-description offer}} {{transport-info {0 1 2}}} active}

test video-two-the-peers-restart-waits {the caller restarts ICE while our screen is being added: followed once ours is over, its later candidates with it} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        v2_mark
        foreach n {1 2} {
            c.conn feed [v_action $sid transport-info [list [j content -creator initiator -name 0 {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew {
                    j candidate -component 1 -foundation $n -generation 0 -id c$n -ip 192.0.2.$n -port 5000 \
                        -priority 1 -protocol udp -type host
                }
            }]] ti$n]
        }
        set early [v2_media]
        v2_taken $sid 1 responder responder
        v2_settle
        set sdp [vn_remote_sdp offer]
        list $early [v2_media] [v_lines $sdp {^a=ice-ufrag:}] \
            [regexp -all -inline {192\.0\.2\.\d} $sdp] [v_mlines $sdp]
    } -result {{} {{set-remote-description answer} {set-remote-description offer} {set-local-description answer}} {a=ice-ufrag:def a=ice-ufrag:new} {192.0.2.1 192.0.2.2} {{audio 9 0} {video 9 1}}}

test video-two-their-add-during-a-restart {a content-add while an ICE restart has the pc is told to come again (tie-break), not refused for good} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        mockrtc::fire [vn_pc $sid] connectionState state failed
        calls_probed $sid
        c.conn clear
        v2_theirs $sid
        list [v2_error ca1] [v_sent]
    } -result {{conflict tie-break} {}}

test video-two-a-remove-during-our-exchange {the peer takes its screen off while our camera is being added: over at once for the host, and for the pc after the exchange} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}]
        c.calls set_screen_share -sid $sid -enabled 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list s1 "" recvonly 9 2 [v2_track $sid] sendonly 9]]
        v2_mark
        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name s1]] cr1]
        set out [list [v2_told $sid] [v2_media]]
        v2_taken $sid
        lappend out [v_mlines [vn_remote_sdp answer]]
        v2_settle
        lappend out [v_mlines [vn_remote_sdp offer]]
    } -result {{{<ScreenShare> -sid SID -jid peer@example.com -enabled 0 -mid s1}} {} {{audio 9 0} {video 0 s1} {video 9 2}} {{audio 9 0} {video 0 s1} {video 9 2}}}

test video-two-taken-back-before-our-answer {the peer takes its screen off before our pc answered the content-add: no content-accept, no <ScreenShare>, the line rejected next} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name s1]] cr1]
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        v2_settle
        list [v_sent] [v2_told $sid] [v_mlines [vn_remote_sdp offer]]
    } -result {{} {} {{audio 9 0} {video 9 1} {video 0 s1}}}

test video-two-the-call-ends-shared {hanging up while sharing closes the pc and leaves no timer} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        c.calls set_screen_share -sid $sid -enabled 0
        set timer [calls_timer $sid next]
        c.calls hangup -sid $sid
        list [expr {$timer ne ""}] [expr {$timer in [tacky::clock after info]}] [llength [vn_calls close-peer]]
    } -result {1 0 1}

# -- The engine dies inside a command --------------------------------------
#
# media.tcl: an event may be delivered before the command that caused it
# returns, a fatal error among them. After every media command the call may
# be gone; calls_sweep (calls_helpers.tcl) ends it inside each in turn.

proc vs_up {sid} { dict exists [calls_state] $sid }
proc vs_out {video} {
    set sid [c.calls start -to peer@example.com -video $video]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    # Of a call gone too: the next one's question would join this one.
    v2_answers two
    if {[vs_up $sid]} {
        mockrtc::fire [vn_pc $sid] localDescription sdp [expr {$video ? $::VIDEO_OFFER : $::AUDIO_OFFER}] sdpType offer
    }
    if {[vs_up $sid]} {
        c.conn feed [va_accept $sid [if {$video} { list [va_audio 0] [va_video 1] } else { list [va_audio 0] }]]
    }
    return $sid
}
proc vs_candidate {sid n {ufrag def}} {
    v_action $sid transport-info [list [j content -creator initiator -name 0 {
        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag $ufrag -pwd ${ufrag}defdefdef {
            j candidate -component 1 -foundation $n -generation 0 -id c$n -ip 192.0.2.$n -port 5000 -priority 1 -protocol udp -type host
        }
    }]] ti$n
}
proc vs_in {} {
    set sid vs[incr ::vs_n]
    c.conn feed [calls_jmi_in propose $sid $::VPEER]
    c.calls accept -sid $sid
    c.conn feed [v_action $sid session-initiate [list [va_audio 0]] si1]
    foreach n {1 2} { c.conn feed [vs_candidate $sid $n] }
    v_answer_extdisco
}
# Each of STEPS while the call still is.
proc vs_steps {sid steps} {
    foreach step $steps { if {[vs_up $sid]} $step }
}

test video-the-engine-dies-setting-up-our-call {a video call of ours, the engine dying in any command from its pc to the peer's answer: one end told, nothing left of the call, no error} \
    {*}$native_env -body {
        v2_caps
        calls_sweep { vs_out 1 }
    } -result {8 {}}

test video-the-engine-dies-setting-up-their-call {a call of the peer's, its candidates here before the pc: the same} \
    {*}$native_env -body {
        v2_caps
        calls_sweep vs_in
    } -result {5 {}}

test video-the-engine-dies-in-a-renegotiation {their screen and ours added to a voice call, a hold, both taken off: the same} \
    {*}$native_env -body {
        v2_caps
        calls_sweep {
            vs_steps [vs_out 0] {
                { v2_theirs $sid }
                { mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}] }
                { c.calls set_screen_share -sid $sid -enabled 1 }
                { mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list s1 "" recvonly 9 2 [v2_track $sid] sendonly 9]] }
                { v2_taken $sid }
                { c.calls set_hold -sid $sid -on 1 }
                { c.calls set_mute -sid $sid -on 1 }
                { c.calls set_hold -sid $sid -on 0 }
                { c.calls set_mute -sid $sid -on 0 -media audio }
                { c.calls MuteLeg $sid audio 1 }
                { c.calls set_screen_share -sid $sid -enabled 0 }
                { c.conn feed [v_action $sid content-remove [list [j content -creator responder -name s1]] cr1] }
                { c.calls hangup -sid $sid }
            }
        }
    } -result {33 {}}

test video-the-engine-dies-in-an-ice-restart {the path breaks and we restart it, the peer answers, and a candidate after: the same} \
    {*}$native_env -body {
        v2_caps
        calls_sweep {
            vs_steps [vs_out 0] {
                { mockrtc::fire [vn_pc $sid] connectionState state failed }
                { mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [string map {abcd wxyz} $::AUDIO_OFFER] }
                { c.conn feed [vs_candidate $sid 3 new] }
                { c.conn feed [vs_candidate $sid 4 new] }
                { c.calls hangup -sid $sid }
            }
        }
    } -result {8 {}}

# The page, one that says it has two videos.
set page_two_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -backend-args {-media remote -media-sfu-caps {twoVideos iceRestart}}]

proc v2_page_call {how} {
    set sid [c.calls start -to peer@example.com -video 1]
    c.conn feed [calls_jmi_in proceed $sid $::VPEER]
    v_answer_extdisco
    v2_answers $how
    c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
    c.conn feed [va_accept $sid [list [va_audio 0] [va_video 1]]]
    c.calls media_state -sid $sid -state connected
    # As if it had restarted ICE before (calls.tcl FollowsRestarts).
    c.calls.record set $sid followed 1
    c.conn clear
    set ::_emitted {}
    return $sid
}
proc v2_page {sid} {
    lmap e [v_events $sid] { if {![string match <Media* [lindex $e 0]]} continue; lindex $e 0 }
}

test video-two-the-page {a page that says twoVideos: set_screen_share asks it for the screen on the call's pc, its offer marked a=content:slides (or its msid track id screen) is a content-add with the category, and the end is a content-remove and <MediaRemoveScreen>, its next offer answered} \
    {*}$page_two_env -body {
        set sid [v2_page_call two]
        c.calls set_screen_share -sid $sid -enabled 1
        set out [list [v2_page $sid]]
        set offer [v2_offer {1 video sendrecv 9 2 screen sendonly 9}]
        c.calls local_description -sid $sid -type offer -sdp $offer
        set c [xsearch [v_last_jingle content-add] content -get node]
        lappend out [xsearch $c -get {@name @senders}] [xsearch $c description category -get @name]
        v2_taken $sid
        lappend out [v_mlines [v_remote_sdp $sid answer]]
        c.conn clear
        set ::_emitted {}
        c.calls set_screen_share -sid $sid -enabled 0
        lappend out [v_sent] [v2_page $sid]
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {1 video sendrecv 9 2 "" inactive 9}]
        lappend out [v_sent] [v_mlines [v_remote_sdp $sid answer]]
    } -result {<MediaAddScreen> {2 initiator} slides {{audio 9 0} {video 9 1} {video 9 2}} {{content-remove 2}} <MediaRemoveScreen> {{content-remove 2}} {{audio 9 0} {video 9 1} {video 0 2}}}

test video-two-the-page-sees-the-peers {the page gets the peer's screen as a line marked a=content:slides, and <ScreenShare> names its mid} \
    {*}$page_two_env -body {
        set sid [v2_page_call one]
        v2_theirs $sid
        set line [v_lines [v_remote_sdp $sid offer] {^a=content:}]
        c.calls local_description -sid $sid -type answer -sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        list $line [v_events $sid <ScreenShare>] [dict get [lindex [c.calls list] 0] peer_screen] \
            [dict get [lindex [c.calls list] 0] category]
    } -result {a=content:slides {{<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s1}} s1 camera}

test video-two-the-page-and-a-one-video-peer {the same page with a peer that takes one: the old way, no <MediaAddScreen>} \
    {*}$page_two_env -body {
        set sid [v2_page_call one]
        c.calls set_screen_share -sid $sid -enabled 1
        list [v2_page $sid] [v_sent] [dict get [c.calls status -sid $sid] screen_with_camera]
    } -result {{} {{description-info 1}} 0}

# -- Exchanges a suite had not reached ------------------------------------

test video-peer-add-malformed {a content-add with no content, one with no name, the same name twice: bad-request; one with no creator is the peer's own} \
    {*}$video_env -body {
        set sid [v_call]
        set noname [v_content responder v1]
        dict unset noname attrs name
        set nocreator [v_content responder v1]
        dict unset nocreator attrs creator
        set out {}
        foreach nodes [list {} [list $noname] [list [v_content responder v1] [v_content responder v1]] [list $nocreator]] {
            c.conn feed [v_action $sid content-add $nodes]
            lappend out [xsearch [calls_last_iq] error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
        }
        lappend out [dict get [calls_state] $sid contents v1 creator]
    } -result {bad-request bad-request bad-request {} responder}

test video-accept-of-nothing-we-added {a content-accept naming a content we did not add, one twice, or none is bad-request and our content-add still waits; with none under way, and for a content-reject, out-of-order} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        set out [list [xsearch [calls_last_iq] error * -ns urn:xmpp:jingle:errors:1 -get tag]]
        c.conn feed [v_action $sid content-reject [list [j content -creator initiator -name 1]]]
        lappend out [xsearch [calls_last_iq] error * -ns urn:xmpp:jingle:errors:1 -get tag]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        foreach nodes [list {} [list [v_content initiator 9]] [list [v_content initiator 1] [v_content initiator 1]]] {
            c.conn feed [v_action $sid content-accept $nodes]
            lappend out [xsearch [calls_last_iq] error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
        }
        lappend out [dict get [calls_state] $sid reneg names]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        lappend out [v_events $sid <Renegotiated>]
    } -result {out-of-order out-of-order bad-request bad-request bad-request 1 {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}}}

test video-the-peer-removes-what-we-are-adding {a content-remove of our content-add's content before it was answered is a refusal of it: nothing is withdrawn a second time, the call goes on} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [v_action $sid content-remove [list [j content -creator initiator -name 1]]]
        list [v_sent] [v_mlines [v_remote_sdp $sid answer]] [v_events $sid <Renegotiated>] [dict get [calls_state] $sid state]
    } -result {{{content-add 1}} {{audio 9 0} {video 0 1}} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer removed the content}}} active}

test video-our-content-accept-refused-only-warns {an error to our content-accept is a <Warning>} \
    {*}$video_env -body {
        set sid [v_call]
        c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        set answer [vsdp [concat [vhead "0 v1" 3] [string map {actpass active} $::AUDIO_SECTION] [video_section v1 9 active recvonly]]]
        c.calls local_description -sid $sid -sdp $answer -type answer
        set id ""
        foreach w [c.conn get_written] { if {[xsearch $w jingle -get @action] eq "content-accept"} { set id [xsearch $w -get @id] } }
        c.conn feed [j iq -type error -from $::VPEER -to user@test.example.com -id $id { j error -type cancel }]
        v_events $sid <Warning>
    } -result {{<Warning> -sid SID -reason {content-accept rejected}}}

test video-native-an-offer-the-backend-could-not-make {the backend fails to make the offer that was to add our camera: the exchange is not held open, and the peer's content-add that came meanwhile is taken up} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee]
        c.calls set_video -sid $sid -on 1
        v2_theirs $sid s1 initiator
        set held [v2_media]
        vn_mark
        mockrtc::fire [vn_pc $sid] error op setLocalDescription reason "no codecs" fatal 0
        v2_settle
        list [llength [lsearch -all -index 0 $held set-remote-description]] [v2_media] [dict get [calls_state] $sid offering]
    } -result {0 {{set-remote-description offer} {set-local-description answer}} 0}

test video-two-one-of-theirs-is-held {while our offer is being made one content-add of the initiator's is held, a second told to come again} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee]
        c.calls set_screen_share -sid $sid -enabled 1
        v2_theirs $sid s1 initiator ca1
        v2_theirs $sid s2 initiator ca2
        list [v2_error ca1] [v2_error ca2]
    } -result {{} {conflict tie-break}}

# Both share, theirs offered and answered first; our screen's content is 2.
proc v2_both {} {
    set sid [v2_call]
    v2_theirs $sid
    mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
    c.calls set_screen_share -sid $sid -enabled 1
    mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
        sdp [v2_offer [list 1 video sendrecv 9 s1 "" recvonly 9 2 [v2_track $sid] sendonly 9]]
    v2_taken $sid
    v2_settle
    v2_mark
    return $sid
}
proc v2_remove {sid name {creator responder} {id cr1}} {
    c.conn feed [v_action $sid content-remove [list [j content -creator $creator -name $name]] $id]
}

test video-two-both-stop-at-once {both take their screens off at the same moment, the peer's content-remove here before the offer our end asked for: that offer's line of the peer's screen, live still, is nothing we add; both lines are rejected and the camera goes on} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_both]
        c.calls set_screen_share -sid $sid -enabled 0
        v2_settle
        v2_remove $sid s1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9 2 "" inactive 9}]
        v2_settle
        list [v_sent] [v_mlines [vn_remote_sdp answer]] [dict get [lindex [c.calls list] 0] video_remote] \
            [llength [c.calls ContentsOf $sid video]]
    } -result {{{content-remove 2}} {{audio 9 0} {video 9 1} {video 0 s1} {video 0 2}} 1 2}

test video-two-an-answer-stays-inside-our-offer {a line the peer offered and our pc answered inactive: the peer's description still says it receives there, and the answer to our next offer does not} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        set c [v_content responder v1 CC:DD]
        dict set c attrs senders initiator
        c.conn feed [v_action $sid content-add [list $c]]
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 v1 "" inactive 9}]
        c.calls set_screen_share -sid $sid -enabled 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer \
            sdp [v2_offer [list 1 video sendrecv 9 v1 "" inactive 9 2 [v2_track $sid] sendonly 9]]
        v2_taken $sid
        lmap s [dict get [calls_sdp_split [vn_remote_sdp answer]] sections] {
            list [dict get $s mid] [lsearch -all -inline -regexp [dict get $s lines] {^a=(sendrecv|sendonly|recvonly|inactive)$}]
        }
    } -result {{0 a=sendrecv} {1 a=sendrecv} {v1 a=inactive} {2 a=recvonly}}

test video-two-shared-again-at-once {the peer stops its screen and shares again before our pc is through with the end: the new one waits for that and is taken, not refused} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        set line {1 video sendrecv 9 s1 "" recvonly 9}
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer $line]
        v2_mark
        v2_remove $sid s1
        v2_theirs $sid s2 responder ca2
        set early [list [v_sent] [v2_error ca2]]
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" inactive 0}]
        v2_settle
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer \
            sdp [v2_offer {1 video sendrecv 9 s1 "" inactive 0 s2 "" recvonly 9}]
        list $early [v_sent] [dict get [lindex [c.calls list] 0] peer_screen]
    } -result {{{} {}} {{content-accept s2}} s2}

test video-two-the-initiators-add-during-its-restart {the initiator's content-add while our pc is still on its ICE restart waits for that: an initiator turned away does not try again} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee]
        c.conn feed [v_action $sid transport-info [list [j content -creator initiator -name 0 {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
        }]] ti1]
        v2_theirs $sid s1 initiator
        set early [list [v2_error ca1] [v2_media]]
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {}]
        v2_settle
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}]
        list $early [v_sent] [dict get [lindex [c.calls list] 0] peer_screen]
    } -result {{{} {{set-remote-description offer} {set-local-description answer}}} {{transport-info 0} {content-accept s1}} s1}

# The peer takes back a content-add held here.
proc v2_held_back {contents} {
    v2_caps
    set sid [v2_callee]
    c.calls set_screen_share -sid $sid -enabled 1
    set t [v2_track $sid]
    v2_mark
    c.conn feed [v_action $sid content-add $contents]
    v2_remove $sid s1 initiator
    mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 $t sendonly 9]]
    mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9 v1 "" sendrecv 9}]
    list [v2_error cr1] [v_sent] [dict exists [lindex [c.calls list] 0] peer_screen]
}
proc v2_their_screen {} {
    set c [v_content initiator s1 CC:DD [j category -ns urn:xmpp:jingle:apps:category:0 -name slides]]
    dict set c attrs senders initiator
    return $c
}

test video-two-taken-back-while-held {the peer takes back the screen it offered while our offer was being made, held here: it is not accepted later, and stands in the way of no other} \
    {*}$native_env -body {
        v2_held_back [list [v2_their_screen]]
    } -result {{} {{content-add 1}} 0}

test video-two-half-taken-back-while-held {the same with its camera in the one content-add: the camera alone is taken} \
    {*}$native_env -body {
        v2_held_back [list [v2_their_screen] [v_content initiator v1 CC:DD]]
    } -result {{} {{content-accept v1} {session-info {}}} 0}

test video-two-a-line-never-offered-and-given-up {our screen gave way to theirs and was stopped before it was offered again: the line made for that offer, inactive, adds nothing} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        v2_theirs $sid s1 initiator
        c.calls set_screen_share -sid $sid -enabled 0
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}]
        v2_settle
        v2_mark
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer {s1 "" recvonly 9 2 "" inactive 9}]
        list [v_sent] [v_mlines [vn_remote_sdp answer]]
    } -result {{} {{audio 9 0} {video 9 s1} {video 0 2}}}

test video-two-camera-lost-to-theirs-comes-again {our camera's content-add gives way to the initiator's action, and the camera is offered again after it} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee]
        c.calls set_video -sid $sid -on 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer {1 video-1 sendrecv 9}]
        v2_theirs $sid s1 initiator
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {s1 "" recvonly 9}]
        vn_mark
        v2_settle
        list [v2_media] [v_sent]
    } -result {{{add-track video-2 -kind video -direction sendrecv -own-line 1} {attach-video-sender video-2 -device-id {}} {set-local-description offer}} {{content-add 1} {content-remove 1} {content-accept s1}}}

test video-two-a-screen-that-cannot-be-offered-again-ends {the backend cannot put the screen on a line of the next offer: the share ends and is said to have} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        mockrtc::fail republish-track "no sender"
        v2_theirs $sid s1 initiator
        list [dict get [lindex [c.calls list] 0] screen] [lsearch -inline [v2_told $sid] *-enabled*0*] [dict get [calls_state] $sid state]
    } -result {0 {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0} active}

test video-two-stopped-while-offered-with-the-camera {camera and screen go in one content-add; the screen taken back before the answer is removed alone, and the accept of both brings the camera} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        c.calls set_screen_share -sid $sid -enabled 1
        set t [v2_track $sid]
        c.calls set_video -sid $sid -on 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 video-9 sendrecv 9 2 $t sendonly 9]]
        c.calls set_screen_share -sid $sid -enabled 0
        set sent [v_sent]
        set scr [v_content initiator 2 CC:DD]
        dict set scr attrs senders initiator
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1 CC:DD] $scr] ca9]
        list $sent [v_events $sid <Renegotiated>] [dict get [lindex [c.calls list] 0] screen] [v_mlines [vn_remote_sdp answer]]
    } -result {{{content-add {1 2}} {content-remove 2}} {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}} 0 {{audio 9 0} {video 9 1} {video 0 2}}}

test video-two-the-accept-leaves-the-screen-out {camera and screen in one content-add, the peer takes the camera alone: the share ends with a warning and the call says two at once no more} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        c.calls set_screen_share -sid $sid -enabled 1
        mockrtc::fire [vn_pc $sid] localDescription sdpType offer sdp [v2_offer [list 1 video-9 sendrecv 9 2 [v2_track $sid] sendonly 9]]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1 CC:DD]] ca9]
        list [v2_told $sid] [dict get [c.calls status -sid $sid] screen_with_camera] [dict get [lindex [c.calls list] 0] video_local]
    } -result {{{<ScreenShare> -sid SID -jid user@test.example.com -enabled 1} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0} {<ScreenWithCamera> -sid SID -enabled 0} {<Warning> -sid SID -reason {the screen was not shared: the peer took no second video}}} 0 1}

test video-two-the-page-gives-way {the page's content-add crossing the initiator's: its contents go, it is told so, and it gets the peer's offer over its own} \
    {*}$page_two_env -body {
        c.conn feed [calls_jmi_in propose vpin $::VPEER]
        c.calls accept -sid vpin
        c.conn feed [v_action vpin session-initiate [list [va_audio 0]] si1]
        v_answer_extdisco
        v2_answers two
        c.calls local_description -sid vpin -type answer -sdp [vsdp [concat [vhead 0] [string map {actpass active} $::AUDIO_SECTION]]]
        c.calls local_description -sid vpin -type offer -sdp $::VIDEO_OFFER
        set ::_emitted {}
        v2_theirs vpin s1 initiator
        list [v_events vpin <Renegotiated>] [v_mlines [v_remote_sdp vpin offer]] [dict exists [calls_state] vpin contents 1]
    } -result {{{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer's own change came first}}} {{audio 9 0} {video 9 s1}} 0}

# A page's voice call the peer started, which takes two videos.
proc v2_page_callee {} {
    c.conn feed [calls_jmi_in propose vpin $::VPEER]
    c.calls accept -sid vpin
    c.conn feed [v_action vpin session-initiate [list [va_audio 0]] si1]
    v_answer_extdisco
    v2_answers two
    c.calls local_description -sid vpin -type answer -sdp [vsdp [concat [vhead 0] [string map {actpass active} $::AUDIO_SECTION]]]
    c.calls media_state -sid vpin -state connected
    return vpin
}

test video-two-a-screen-over-before-its-stream-came {the peer's screen, accepted and taken off again before the backend says its stream: that stream is not told as the camera's, whose own stays in the call's row} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        mockrtc::fire [vn_pc $sid] track track cam kind video mid 1
        mockrtc::fire [vn_pc $sid] videoChannel track cam direction incoming mid 1 channel {kind stream name /f/camera}
        v2_theirs $sid
        mockrtc::fire [vn_pc $sid] localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        mockrtc::fire [vn_pc $sid] track track rs1 kind video mid s1
        c.conn feed [v_action $sid content-remove [list [j content -creator responder -name s1]] cr1]
        set ::_emitted {}
        mockrtc::fire [vn_pc $sid] videoChannel track rs1 direction incoming mid s1 channel {kind stream name /f/their-screen}
        list [dict get [lindex [c.calls list] 0] video_track] [v_events $sid <VideoTrack>]
    } -result {/f/camera {}}

test video-native-peer-adds-twice-while-the-path-is-broken {a second content-add while the first waits for the path: rejected, or for a peer that takes two videos turned away with a tie-break, and the first is taken once the path is back} \
    {*}$native_env -body {
        v2_caps
        lmap how {one two} {
            set sid [v2_call $how 0]
            mockrtc::fire [vn_pc $sid] connectionState state disconnected
            c.conn feed [v_action $sid content-add [list [v_content responder v1]] ca1]
            c.conn feed [v_action $sid content-add [list [v_content responder v2]] ca2]
            set row [list [v_sent] [v2_error ca2] [llength [vn_calls set-remote-description]]]
            mockrtc::fire [vn_pc $sid] connectionState state connected
            v2_settle
            lappend row [v_mlines [vn_remote_sdp offer]] [dict get [calls_state] $sid held_add]
            c.calls hangup -sid $sid
            set row
        }
    } -result {{{{content-reject v2}} {} 0 {{audio 9 0} {video 9 v1}} {}} {{} {conflict tie-break} 0 {{audio 9 0} {video 9 v1}} {}}}

test video-native-hung-up-while-an-add-waits-for-the-path {a call that ends while the peer's content-add waits for the path: its timer goes with it} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        mockrtc::fire [vn_pc $sid] connectionState state disconnected
        c.conn feed [v_action $sid content-add [list [v_content responder v1]] ca1]
        set out [c.calls.record timed $sid held]
        c.calls hangup -sid $sid
        lappend out [c.calls.record timed $sid held] [dict exists [calls_state] $sid]
    } -result {1 0 0}

test video-native-camera-on-before-the-first-connect {a camera turned on after the accept and before the path first connects is offered at once: only a path that ran and broke is waited for} \
    {*}$native_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        mockrtc::fire [vn_pc $sid] localDescription sdp $::AUDIO_OFFER sdpType offer
        c.conn feed [v_accept $sid]
        vn_mark
        c.calls set_video -sid $sid -on 1
        list [llength [vn_calls add-track]] [dict get [calls_state] $sid video_due]
    } -result {1 {}}

test video-the-page-adds-and-never-reports-a-state {a page that never reports a connection state: its content-add goes out and the peer's is given to it, nothing waits} \
    {*}$page_two_env -body {
        set sid [c.calls start -to peer@example.com -video 1]
        c.conn feed [calls_jmi_in proceed $sid $::VPEER]
        v_answer_extdisco
        v2_answers two
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        c.conn feed [va_accept $sid [list [va_audio 0] [va_video 1]]]
        c.conn clear
        c.calls set_screen_share -sid $sid -enabled 1
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {1 video sendrecv 9 2 screen sendonly 9}]
        v2_taken $sid
        v2_theirs $sid
        list [v_sent] [v_mlines [v_remote_sdp $sid offer]] [dict get [calls_state] $sid held_add]
    } -result {{{content-add 2}} {{audio 9 0} {video 9 1} {video 9 2} {video 9 s1}} {}}

test video-two-the-page-offers-into-a-stop-and-share {the peer stops its share and shares again at once while the page offers its own: the page is told to offer again and gets no answer, its share goes on, the peer's new screen is taken, and the page's next offer goes out} \
    {*}$page_two_env -body {
        set sid [v2_page_callee]
        v2_theirs $sid s1 initiator
        c.calls local_description -sid $sid -type answer -sdp [v2_offer {s1 "" recvonly 9}]
        c.calls set_screen_share -sid $sid -enabled 1
        c.conn clear
        set ::_emitted {}
        v2_remove $sid s1 initiator
        v2_theirs $sid s2 initiator ca2
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {s1 "" recvonly 9 3 screen sendonly 9}]
        set out [list [v_events $sid <Renegotiated>] [v_remote_sdp $sid answer] [v2_page $sid]]
        c.calls local_description -sid $sid -type answer -sdp [v2_offer {s1 "" inactive 0}]
        v2_settle
        lappend out [v_mlines [v_remote_sdp $sid offer]]
        c.calls local_description -sid $sid -type answer -sdp [v2_offer {s1 "" inactive 0 s2 "" recvonly 9}]
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {s1 "" inactive 0 s2 "" recvonly 9 4 screen sendonly 9}]
        lappend out [v_sent] [v_events $sid <ScreenShare>] [dict get [calls_state] $sid share_name]
    } -result {{{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {a renegotiation is under way}}} {} <MediaRemote> {{audio 9 0} {video 0 s1} {video 9 s2}} {{content-accept s2} {content-add 4}} {{<ScreenShare> -sid SID -jid peer@example.com -enabled 0 -mid s1} {<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s2}} 4}

test video-two-the-page-shares-again-before-its-offer-is-here {the page's share stopped and started again while its first offer is on its way: that offer is a content-add, and the next one, with the old line inactive and a new one, takes the old off and adds the new} \
    {*}$page_two_env -body {
        set sid [v2_page_callee]
        c.calls set_screen_share -sid $sid -enabled 1
        c.conn clear
        c.calls set_screen_share -sid $sid -enabled 0
        c.calls set_screen_share -sid $sid -enabled 1
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {3 screen sendonly 9}]
        v2_taken $sid 3 responder responder
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {3 "" inactive 9 4 screen sendonly 9}]
        v2_taken $sid 4 responder responder
        list [v_sent] [v_mlines [v_remote_sdp $sid answer]] [dict get [calls_state] $sid share_name]
    } -result {{{content-add 3} {content-remove 3} {content-add 4}} {{audio 9 0} {video 0 3} {video 9 4}} 4}

test video-two-the-page-offers-while-theirs-waits-for-the-path {the peer's content-add waits for our broken path as the page offers its screen: the page is told to offer again, its line answered rejected, and theirs is taken once the path is back} \
    {*}$page_two_env -body {
        set sid [v2_page_callee]
        c.calls set_screen_share -sid $sid -enabled 1
        c.calls media_state -sid $sid -state disconnected
        c.conn clear
        set ::_emitted {}
        v2_theirs $sid s1 initiator
        set out [list [v_remote_sdp $sid offer]]
        c.calls local_description -sid $sid -type offer -sdp [v2_offer {3 screen sendonly 9}]
        lappend out [v_sent] [v_events $sid <Renegotiated>] [v_mlines [v_remote_sdp $sid answer]]
        c.calls media_state -sid $sid -state connected
        v2_settle
        lappend out [v_mlines [v_remote_sdp $sid offer]] [v_events $sid <MediaRemoveScreen>]
    } -result {{} {} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer's own change came first}}} {{audio 9 0} {video 0 3}} {{audio 9 0} {video 0 3} {video 9 s1}} {}}

# The page's own offers and an ICE restart of the caller's.
# The page's offer under $ufrag, $two with a video 2 of $track beside.
proc v2_page_offer {ufrag {two 1} {track screen}} {
    string map [list ice-ufrag:abcd ice-ufrag:$ufrag] \
        [v2_offer [list 1 video sendrecv 9 {*}[if {$two} {list 2 $track sendonly 9}]]]
}
proc v2_new_credentials {sid} {
    c.conn feed [v_action $sid transport-info [lmap n {0 1} {
        j content -creator initiator -name $n {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
        }
    }] ti1]
}

foreach {how track} {two screen one second} {
    test video-the-page-restarts-ice-after-its-content-add-$how "a page's camera or screen is out as the path fails, to a peer of $how: the restart is asked for once that is answered" \
        {*}$page_two_env -body {
            set sid [v2_page_call $how]
            if {$how eq "two"} { c.calls set_screen_share -sid $sid -enabled 1 }
            c.calls local_description -sid $sid -type offer -sdp [v2_page_offer abcd 1 $track]
            set ::_emitted {}
            c.calls media_state -sid $sid -state failed
    calls_probed $sid
            set out [list [v2_page $sid]]
            v2_taken $sid
            v2_settle
            lappend out [v2_page $sid] [lsearch -all -inline -index 0 [v_events $sid] <MediaRestartIce>]
            c.conn clear
            c.calls local_description -sid $sid -type offer -sdp [v2_page_offer ours 1 $track]
            lappend out [v_sent]
        } -result {{} {<MediaRemote> <MediaRestartIce>} {{<MediaRestartIce> -sid SID}} {{transport-info {0 1 2}}}}
}

test video-the-page-never-answers-and-the-path-fails {the callee's content-add waits at the caller's page (a camera prompt nobody answers) as the path fails: the call ends in its time, it does not hang} {*}$page_two_env -body {
    set was [list $::tacky_calls::RESTART_WAIT_MS $::tacky_calls::MEDIA_DEAD_MS]
    lassign {60 400} ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::MEDIA_DEAD_MS
    try {
        set out {}
        foreach how {two one} {
            set sid [v2_page_call $how]
            c.conn feed [v_action $sid content-add [list [v_content responder v9]] ca9]
            c.calls media_state -sid $sid -state failed
    calls_probed $sid
            lappend out [dict exists [calls_state] $sid]
            after 1000 {set ::pt 1}; vwait ::pt
            lappend out [dict exists [calls_state] $sid]
        }
        set out
    } finally { lassign $was ::tacky_calls::RESTART_WAIT_MS ::tacky_calls::MEDIA_DEAD_MS }
} -result {1 0 1 0}

test video-the-pages-offer-crosses-its-ice-restart {the page's screen offered as the restart is asked for: told to offer again, no content-add and no session-initiate; the restart's own offer goes on with the contents the peer knows, one more before its answer is told the same, and the screen's next offer is a content-add} \
    {*}$page_two_env -body {
        set sid [v2_page_call two]
        c.calls set_screen_share -sid $sid -enabled 1
        set ::_emitted {}
        c.calls media_state -sid $sid -state failed
    calls_probed $sid
        c.calls local_description -sid $sid -type offer -sdp [v2_page_offer abcd]
        set out [list [v_sent] [lmap e [v_events $sid] { lindex $e 0 }]]
        c.calls local_description -sid $sid -type offer -sdp [v2_page_offer ours 0]
        lappend out [v_sent]
        c.calls local_description -sid $sid -type offer -sdp [v2_page_offer ours]
        lappend out [v_sent] [llength [v_events $sid <Renegotiated>]]
        c.conn clear
        v2_new_credentials $sid
        lappend out [v_mlines [v_remote_sdp $sid answer]]
        c.calls media_state -sid $sid -state connected
        c.conn clear
        c.calls local_description -sid $sid -type offer -sdp [v2_page_offer ours]
        lappend out [v_sent] [dict get [calls_state] $sid state]
    } -result {{} {<Warning> <MediaRestartIce> <Renegotiated>} {{transport-info {0 1}}} {{transport-info {0 1}}} 2 {{audio 9 0} {video 9 1} {video 0 2}} {{content-add 2}} active}

test video-host-offers-into-an-ice-restart {the app's offer that crosses the caller's ICE restart is no session-initiate: the app is told to offer again, its answer to the restart goes back, and its next offer is a content-add} \
    {*}[tacky_env -mock conn -capture-emit 1 -backend-client {
        -host test.example.com -port 5222
        -username user -password pass -resource res
        -owner ::tacky
    } -bound-jid user@test.example.com/res \
        -backend-args {-media-backend host -media-renegotiate 1 -media-ice-restart 1}] -body {
        c.conn feed [calls_jmi_in propose vpin $::VPEER]
        c.calls accept -sid vpin
        c.conn feed [v_action vpin session-initiate [list [va_audio 0]] si1]
        v_answer_extdisco
        set audio [vsdp [concat [vhead 0] [string map {actpass active} $::AUDIO_SECTION]]]
        vh_app vpin type localDescription sdpType answer sdp $audio
        c.conn clear
        set ::_emitted {}
        c.conn feed [v_action vpin transport-info [list [j content -creator initiator -name 0 {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
        }]] ti1]
        vh_app vpin type localDescription sdpType offer sdp $::VIDEO_OFFER
        set out [list [v_sent] [v_events vpin <Renegotiated>] [vh_remote_sdp answer]]
        vh_app vpin type localDescription sdpType answer sdp $audio
        vh_app vpin type localDescription sdpType offer sdp $::VIDEO_OFFER
        lappend out [v_sent]
    } -result {{} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {an ICE restart is under way}}} {} {{transport-info 0} {content-add 1}}}

test video-an-accept-that-does-not-read {a content-accept that makes no description is bad-request, our content taken off again and the call as it was} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        rename ::jinglesdp::to_sdp ::v_to_sdp
        proc ::jinglesdp::to_sdp {jingle args} {
            if {[llength [xsearch $jingle content]] > 1} { error "no such line" }
            ::v_to_sdp $jingle {*}$args
        }
        try {
            c.conn feed [v_action $sid content-accept [list [v_content initiator 1]] bad1]
        } finally {
            rename ::jinglesdp::to_sdp {}
            rename ::v_to_sdp ::jinglesdp::to_sdp
        }
        set answer ""
        foreach w [c.conn get_written] { if {[xsearch $w -get @id] eq "bad1"} { set answer [xsearch $w error * -gather tag] } }
        list $answer [v_sent] [dict exists [calls_state] $sid contents 1] [dict get [calls_state] $sid state] \
            [dict get [lrange [lindex [v_events $sid <Renegotiated>] 0] 1 end] -reason]
    } -result {bad-request {{content-add 1} {content-remove 1}} 0 active {malformed content-accept}}

test video-the-backend-refuses-the-peers-offer-at-once {the peer's content-add the backend will not take, said while it is applied: rejected, the call going on; a content-remove it will not take is over all the same} \
    {*}$native_env -body {
        set sid [vn_call]
        rename ::tacky::media::setRemoteDescription ::v_srd
        proc ::tacky::media::setRemoteDescription {pc args} { ::tacky::media::emit $pc error op setRemoteDescription reason "bad line" sdpType offer fatal 1 }
        try {
            c.conn feed [v_action $sid content-add [list [v_content responder v1]]]
        } finally {
            rename ::tacky::media::setRemoteDescription {}
            rename ::v_srd ::tacky::media::setRemoteDescription
        }
        set out [list [v_sent] [dict exists [calls_state] $sid contents v1] [dict get [calls_state] $sid reneg] [dict get [calls_state] $sid state]]
        c.conn feed [v_action $sid content-add [list [v_content responder v2]]]
        lappend out [dict get [calls_state] $sid reneg names]
    } -result {{{content-reject v1}} 0 {} active v2}

test video-the-backend-refuses-the-peers-content-remove {the peer takes its content off and the backend will not take the offer that says so: the content is gone for the host, nothing goes to the peer, and the next exchange goes} \
    {*}$native_env -body {
        set sid [vn_video_call]
        rename ::tacky::media::setRemoteDescription ::v_srd
        proc ::tacky::media::setRemoteDescription {pc args} { ::tacky::media::emit $pc error op setRemoteDescription reason "bad line" sdpType offer fatal 1 }
        try {
            c.conn feed [v_action $sid content-remove [list [j content -creator initiator -name 1]]]
        } finally {
            rename ::tacky::media::setRemoteDescription {}
            rename ::v_srd ::tacky::media::setRemoteDescription
        }
        set out [list [v_sent] [dict get [calls_state] $sid contents 1 removed] [dict get [calls_state] $sid reneg] [dict get [calls_state] $sid state]]
        c.conn feed [v_action $sid content-add [list [v_content responder v2]]]
        lappend out [dict get [calls_state] $sid reneg names]
    } -result {{} 1 {} active v2}

test video-two-a-screen-that-does-not-start-in-a-voice-call {the screen fails to start beside no camera at all: the share is over, a warning, the voice goes on} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call two 0]
        c.calls set_screen_share -sid $sid -enabled 1
        mockrtc::fire [vn_pc $sid] deviceLost kind camera id screen reason "no portal"
        list [v2_told $sid] [dict get [lindex [c.calls list] 0] screen] [dict get [calls_state] $sid state]
    } -result {{{<ScreenShare> -sid SID -jid user@test.example.com -enabled 1} {<Warning> -sid SID -reason {screen sharing ended: no portal}} {<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 0 active}

test video-a-late-word-on-a-content-add-over {the peer's plain result to our content-add says nothing; its error once the content was accepted changes nothing} \
    {*}$video_env -body {
        set sid [v_call]
        c.calls local_description -sid $sid -sdp $::VIDEO_OFFER -type offer
        set id [v_last_set_id]
        c.conn feed [j iq -type result -from $::VPEER -to user@test.example.com -id $id]
        set waits [dict get [calls_state] $sid reneg names]
        c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
        list $waits [v_events $sid <Renegotiated>]
    } -result {1 {{<Renegotiated> -sid SID -video_local 1 -video_remote 1}}}

test video-two-set-video-off-ends-the-screen-beside {set_video -source screen while the screen goes beside the camera: on changes nothing, off ends the share and leaves the camera} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_shared]
        v2_mark
        c.calls set_video -sid $sid -on 1 -source screen
        set on [v2_media]
        c.calls set_video -sid $sid -on 0 -source screen
        list $on [v2_told $sid] [dict get [lindex [c.calls list] 0] video_muted] [v_sent]
    } -result {{} {{<ScreenShare> -sid SID -jid user@test.example.com -enabled 0}} 0 {{content-remove 2}}}

test video-two-their-picture-after-the-accept {the peer's screen shown once accepted, and said again with its stream when the frames' channel comes later} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_call]
        v2_theirs $sid
        set pc [vn_pc $sid]
        mockrtc::fire $pc track track peer-s kind video mid s1
        mockrtc::fire $pc localDescription sdpType answer sdp [v2_offer {1 video sendrecv 9 s1 "" recvonly 9}]
        mockrtc::fire $pc videoChannel track peer-s direction incoming mid s1 channel {kind stream name /f/their-screen}
        list [v2_told $sid] [dict get [lindex [c.calls list] 0] peer_screen_track]
    } -result {{{<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s1} {<ScreenShare> -sid SID -jid peer@example.com -enabled 1 -mid s1 -name /f/their-screen}} /f/their-screen}

test video-two-the-page-turned-away-and-nothing-after {the page's content-add turned away with a tie-break and nothing of the peer's after it: refused, the page told; it offers again by itself or not} \
    {*}$page_two_env -body {
        set ::tacky_calls::TIE_WAIT_MS 10
        try {
            c.conn feed [calls_jmi_in propose vpin $::VPEER]
            c.calls accept -sid vpin
            c.conn feed [v_action vpin session-initiate [list [va_audio 0]] si1]
            v_answer_extdisco
            v2_answers two
            c.calls local_description -sid vpin -type answer -sdp [vsdp [concat [vhead 0] [string map {actpass active} $::AUDIO_SECTION]]]
            c.calls local_description -sid vpin -type offer -sdp $::VIDEO_OFFER
            set ::_emitted {}
            v2_tie vpin
            set early [v_events vpin <Renegotiated>]
            after 60 {set ::v2_t 1}; vwait ::v2_t
            list $early [v_events vpin <Renegotiated>] [v_mlines [v_remote_sdp vpin answer]]
        } finally { set ::tacky_calls::TIE_WAIT_MS 1500 }
    } -result {{} {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {the peer's own change came first}}} {{audio 9 0} {video 0 1}}}

test video-two-a-restart-held-as-the-tie-break-comes {the caller's ICE restart came while our screen was being added, and the tie-break after it: ours gives way at once, the restart is followed} \
    {*}$native_env -body {
        v2_caps
        set sid [v2_callee_share]
        c.conn feed [v_action $sid transport-info [list [j content -creator initiator -name 0 {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag new -pwd newnewnewnew
        }]] ti1]
        v2_tie $sid
        vn_mark
        v2_settle
        list [dict get [calls_state] $sid reneg] [dict get [calls_state] $sid restarting] [v_lines [vn_remote_sdp offer] {^a=ice-ufrag:}]
    } -result {{} 1 a=ice-ufrag:new}

test video-matrix-like-call-does-not-renegotiate {a driven call refuses the peer's content-add and says why to a camera turned on} \
    {*}$native_env -body {
        set sid [vn_call]
        c.calls AddDriver far {list} "Far"
        dict set [lindex [lsearch -all -inline [c.calls.record info vars] *::Calls] 0] $sid driver far
        c.calls set_video -sid $sid -on 1
        v_events $sid <Renegotiated>
    } -result {{<Renegotiated> -sid SID -video_local 0 -video_remote 0 -rejected 1 -reason {a Far call does not renegotiate}}}

test video-hung-up-inside-video-ended {a host that hangs up when <VideoEnded> tells it of the end, whoever ended the call and however: told once, one end, one session-terminate at most, no record left behind, and the next call can be placed} \
    {*}$native_env -body {
        lmap how {hangup terminate finish failed closed stream} {
            set sid [vn_call]
            c.calls set_video -sid $sid -on 1
            mockrtc::fire [vn_pc $sid] localDescription sdp $::VIDEO_OFFER sdpType offer
            c.conn feed [v_action $sid content-accept [list [v_content initiator 1]]]
            set ::_emitted {}
            c bus subscribe vended calls:<VideoEnded> [list apply {{sid args} { c.calls hangup -sid $sid }} $sid]
            switch -- $how {
                hangup    { c.calls hangup -sid $sid }
                terminate { c.conn feed [v_action $sid session-terminate [list [j reason { j success }]]] }
                finish    { c.conn feed [calls_jmi_in finish $sid $::VPEER] }
                failed    { c.calls MediaFailed $sid }
                closed    { c.calls OnPcState $sid closed }
                stream    { c.conn configure -bound-jid user@test.example.com/anew; c.conn fire_ready 0 }
            }
            c bus unsubscribe vended
            set names [lmap e [calls_events] { lindex $e 0 }]
            set left [calls_state]
            set ends [llength [lsearch -all -exact [lmap w [c.conn get_written] { xsearch $w jingle -get @action }] session-terminate]]
            set next [c.calls start -to $::VPEER]
            c.calls hangup -sid $next
            list $how [lsearch -all -inline $names <VideoEnded>] [llength [lsearch -all -regexp $names {^<(Ended|Failed)>$}]] $left $ends
        }
    } -result {{hangup <VideoEnded> 1 {} 1} {terminate <VideoEnded> 1 {} 0} {finish <VideoEnded> 1 {} 0} {failed <VideoEnded> 1 {} 1} {closed <VideoEnded> 1 {} 1} {stream <VideoEnded> 1 {} 0}}

test video-hung-up-inside-ended {a host that hangs up, or turns away, when <Ended> or <Failed> tells it a call is over, however it ended: told once, one row, nothing sent twice; and one that calls again there has its call} \
    {*}$native_env -body {
        lmap {how do} {hangup hangup  terminate hangup  failed reject  ring hangup  proposed reject  hangup start} {
            set rows [llength [calls_logged peer@example.com]]
            if {$how eq "ring"} {
                c.conn feed [calls_jmi_in propose [set sid tk-inside] $::VPEER]
            } elseif {$how eq "proposed"} { set sid [c.calls start -to peer@example.com] } else { set sid [vn_call] }
            c.conn clear
            set ::_emitted {}
            set ::inside 0
            foreach ev {<Ended> <Failed>} {
                c bus subscribe inside calls:$ev [list apply {{sid do args} {
                    if {[dict get $args -sid] ne $sid || [incr ::inside] > 3} return
                    if {$do eq "start"} { c.calls start -to peer@example.com } else { c.calls $do -sid $sid }
                }} $sid $do]
            }
            switch -- $how {
                terminate { c.conn feed [v_action $sid session-terminate [list [j reason { j success }]]] }
                failed    { c.calls MediaFailed $sid }
                default   { c.calls hangup -sid $sid }
            }
            c bus unsubscribe inside
            set sent [lmap w [c.conn get_written] {
                set jmi [xsearch $w * -ns urn:xmpp:jingle-message:0 -get tag]
                if {$jmi eq "" && [set jmi [xsearch $w jingle -get @action]] eq ""} continue
                set jmi
            }]
            set out [list $how/$do $::inside [expr {[llength [calls_logged peer@example.com]] - $rows}] $sent [dict size [calls_state]]]
            foreach left [dict keys [calls_state]] { c.calls hangup -sid $left }
            set out
        }
    } -result {{hangup/hangup 1 1 {session-terminate finish} 0} {terminate/hangup 1 1 finish 0} {failed/reject 1 1 {session-terminate finish} 0} {ring/hangup 1 1 reject 0} {proposed/reject 1 1 retract 0} {hangup/start 1 1 {session-terminate propose finish} 1}}

cleanupTests
