# Unit tests for video added to and taken from a running call (since
# 1.2.0-beta4): the host's renegotiation over the `remote` media backend
# turned into XEP-0166 content-add, content-accept, content-reject and
# content-remove, and the peer's back into offers and answers for the host
# (tacky/xmpp/modules/calls.tcl, "Renegotiation"). The fake server is the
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
        if {$jn eq ""} continue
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
        set timer [dict get [calls_state] $sid reneg timer]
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
        dict set [lindex [lsearch -all -inline [c.calls info vars] *::Calls] 0] $sid answered_ts 42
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

cleanupTests
