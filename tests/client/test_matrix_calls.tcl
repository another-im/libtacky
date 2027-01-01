# Matrix 1:1 calls (tacky/xmpp/networks/matrix/matrixcall.tcl over calls.tcl's
# signalling seam): a call with a Matrix user through the gateway is a
# tacky_calls call whose JMI and Jingle are turned into the Matrix VoIP
# module's events and back. On matrix_fixture.tcl's fake gateway and
# scripted bob, with tacky::mockmedia for the media (driven by hand: the
# offers, answers and candidates below are generated).
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::callshelpers
package require tacky::mockmedia
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::mxc {
    variable env [::mxg::makeEnv {} {
        mockmedia::reset
        ::tacky::media open mock
    }]
    # Our backend's offer (libdatachannel's shape: a mid, a stream).
    variable OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio\r\na=msid-semantic: WMS ours\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\na=msid:ours track1\r\n"
    # Our answer to bob's offer (his mids).
    variable ANSWER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\na=msid-semantic: WMS ours\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:active\r\na=mid:0\r\na=sendrecv\r\na=msid:ours track1\r\n"
    # Bob's (libwebrtc's shape: numbered mids, his stream).
    variable BOB_OFFER "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=msid:bobs bobtrack\r\n"
    variable BOB_VIDEO_OFFER "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0 1\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=msid:bobs bobtrack\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:1\r\na=sendrecv\r\na=msid:bobs bobvideo\r\n"
    variable BOB_ANSWER "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:active\r\na=mid:audio\r\na=sendrecv\r\na=msid:bobs bobtrack\r\n"
    # Bob's offer again with new ICE credentials (a restart), then on hold
    # (the new credentials kept).
    variable BOB_RESTART "v=0\r\no=- 2 3 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob2\r\na=ice-pwd:newpwdnewpwdnewpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=msid:bobs bobtrack\r\na=candidate:1 1 udp 2122260223 192.0.2.9 41000 typ host\r\n"
    variable BOB_HOLD "v=0\r\no=- 2 4 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob2\r\na=ice-pwd:newpwdnewpwdnewpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendonly\r\na=msid:bobs bobtrack\r\n"
}

proc ::mxc::M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }

# A call event's content: the common fields and the rest.
proc ::mxc::content {callId party args} {
    set c [M jobj call_id [M jstr $callId] party_id [M jstr $party] version [M jstr 1]]
    foreach {k v} $args { set c [M jput $c $k $v] }
    return $c
}

proc ::mxc::invite {callId party sdp args} {
    content $callId $party offer [M jobj type [M jstr offer] sdp [M jstr $sdp]] \
        lifetime [M jint 60000] {*}$args
}

proc ::mxc::answer {callId party sdp} {
    content $callId $party answer [M jobj type [M jstr answer] sdp [M jstr $sdp]]
}

proc ::mxc::candidates {callId party args} {
    set list {}
    foreach {cand mid idx} $args {
        set o [M jobj candidate [M jstr $cand]]
        if {$mid ne ""} { set o [M jput $o sdpMid [M jstr $mid]] }
        if {$idx ne ""} { set o [M jput $o sdpMLineIndex [M jint $idx]] }
        lappend list $o
    }
    content $callId $party candidates [M jarr {*}$list]
}

# Bob's event in the plain DM ROOM.
proc ::mxc::plain {room type content {extra {}}} {
    ::mxg::fromBob $room $type $content "" $extra
    ::mxg::pump
}

# Bob's event inside Megolm in the encrypted DM ROOM.
proc ::mxc::sealed {room type content} {
    set g [::mxg::peer::outbound BOBPHONEAA $room]
    ::mxg::peer::sayContent BOBPHONEAA $room $type $content $g
    ::mxg::pump
}

# What bob's phone read of our Megolm events, by type: {content evid} ...
proc ::mxc::read {type} {
    set out {}
    foreach r [::mxg::peer::read BOBPHONEAA] {
        if {[lindex $r 0] eq $type} { lappend out [lrange $r 1 end] }
    }
    return $out
}

# Our plain events the gateway took, by type: the contents.
proc ::mxc::sentPlain {type} {
    set out {}
    foreach e $::mxg::Events {
        if {[lindex $e 0] eq "message" && [lindex $e 3] eq $type} { lappend out [lindex $e 5] }
    }
    return $out
}

proc ::mxc::pc {} {
    lindex [lindex [mockmedia::calls CreatePeer] end] 0
}

# The call events, without the stamps that vary.
proc ::mxc::events {} {
    set out {}
    foreach e [calls_events] {
        set d [lrange $e 1 end]
        foreach k {-since -duration_ms} { if {[dict exists $d $k]} { dict unset d $k } }
        lappend out [list [lindex $e 0] {*}$d]
    }
    return $out
}

proc ::mxc::lastEvent {name} {
    lindex [lsearch -all -inline -index 0 [::mxc::events] $name] end
}

# An outgoing call to bob in the encrypted DM, up to our invite: the sid.
proc ::mxc::callOut {{room ""}} {
    if {$room eq ""} { set room [::mxg::dm] }
    set sid [c calls start -to $::mxg::BOBJID]
    ::mxg::pump
    mockmedia::drive localDescription [pc] $::mxc::OFFER offer
    ::mxg::pump
    return $sid
}

# Bob's call to us in the plain DM ROOM: rings.
proc ::mxc::callIn {room {callId bobcall1} {sdp ""}} {
    if {$sdp eq ""} { set sdp $::mxc::BOB_OFFER }
    plain $room m.call.invite [invite $callId BOBPARTY $sdp]
}

# Accept bob's call and answer it: our answer goes out.
proc ::mxc::takeIn {callId} {
    c calls accept -sid $callId
    ::mxg::pump
    mockmedia::drive localDescription [pc] $::mxc::ANSWER answer
    ::mxg::pump
}

proc ::mxc::plainDm {} {
    ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
}

# ---- discovery -------------------------------------------------------------------

test matrix-calls-a-chat-is-callable-when-its-gateway-carries-calls \
    {the chat list's callable is 1 for a Matrix 1:1 chat whose gateway advertises https://ns.another.im/megolm/0#calls, and 0 when it does not, the start of a call in the chat, encrypted, refused} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set with [dict get [c chatlist EntryFor $::mxg::BOBJID] callable]
        set room [::mxg::newRoom !abc%matrix.org@mx.example 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        set roomCallable [c matrixgateway Callable !abc%matrix.org@mx.example?join]
        set ::mxg::Calls 0
        c matrixgateway OnDisco $::mxg::GW [j iq -type result { j query -ns http://jabber.org/protocol/disco#info {
            j identity -category gateway -type matrix
            j feature -var $::mxg::NS
        }}]
        set without [dict get [c chatlist EntryFor $::mxg::BOBJID] callable]
        ::mxg::dm
        c matrix RoomInfo $::mxg::BOBJID ::list
        ::mxg::pump
        set refused [catch {c calls start -to $::mxg::BOBJID} err]
        list $with $roomCallable $without $refused [string match "*takes no calls*" $err]
    } -result {1 0 0 1 1}

test matrix-calls-the-gateway-the-server-lists-carries-calls-on-the-first-connection \
    {the gateway is known from the server's services walk alone (no roster transport, nothing pinned yet, as on an account's first connection): the chat is callable, and a call in the encrypted chat goes out as an m.call.invite inside Megolm} \
    {*}$::mxc::env -body {
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] $::mxg::GW -subscription none -name Matrix]]
        ::mxg::up c
        ::mxg::dm
        c matrix RoomInfo $::mxg::BOBJID ::list
        ::mxg::pump
        set callable [dict get [c chatlist EntryFor $::mxg::BOBJID] callable]
        ::mxc::callOut
        list $callable [llength [::mxc::read m.call.invite]]
    } -result {1 1}

# ---- our call -------------------------------------------------------------------

test matrix-calls-our-call-in-an-encrypted-dm \
    {start proceeds at once (no JMI on the wire), the offer goes to bob inside Megolm as m.call.invite with our SDP as it is, the invitee and our stream; candidates are batched, the end-of-candidates marker sent when gathering completes; bob's answer is applied as it came, select_answer names his party, <Active> on connected; our hangup is m.call.hangup user_hangup and the row says ended} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set sid [::mxc::callOut]
        set out [list [::mxc::events] [llength [::mxc::sentPlain m.call.invite]]]
        set inv [lindex [::mxc::read m.call.invite] end]
        set c [lindex $inv 0]
        lappend out [list [::mxc::M jval $c call_id] [::mxc::M jval $c version] [::mxc::M jval $c lifetime] \
            [::mxc::M jval $c invitee] [expr {[::mxc::M jval $c offer sdp] eq $::mxc::OFFER}] \
            [::mxc::M jval $c offer type] [::mxc::M jval $c sdp_stream_metadata ours purpose] \
            [string length [::mxc::M jval $c party_id]]]
        # Candidates: two in one batch, then the marker.
        mockmedia::drive iceCandidate [::mxc::pc] "candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host" audio
        mockmedia::drive iceCandidate [::mxc::pc] "candidate:2 1 udp 1686052607 198.51.100.7 50001 typ srflx raddr 192.0.2.1 rport 50000" audio
        ::mxg::pump
        set before [llength [::mxc::read m.call.candidates]]
        after 260
        ::mxg::pump
        set cands [lindex [lindex [::mxc::read m.call.candidates] end] 0]
        set list [::mxc::M jlist [::mxc::M jget $cands candidates]]
        lappend out $before [llength $list] [::mxc::M jval [lindex $list 0] candidate] \
            [::mxc::M jval [lindex $list 0] sdpMid] [::mxc::M jval [lindex $list 0] sdpMLineIndex] \
            [::mxc::M jval [lindex $list 1] candidate]
        mockmedia::drive gatheringState [::mxc::pc] complete
        ::mxg::pump
        set last [::mxc::M jlist [::mxc::M jget [lindex [lindex [::mxc::read m.call.candidates] end] 0] candidates]]
        lappend out [llength $last] [::mxc::M jval [lindex $last 0] candidate]
        # Bob answers.
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxc::sealed $room m.call.answer [::mxc::answer $sid BOBPARTY $::mxc::BOB_ANSWER]
        set applied [lindex [mockmedia::calls SetRemoteDescription] end]
        lappend out [expr {[lsearch -exact $applied -sdp] >= 0 && [lindex $applied [lsearch -exact $applied -sdp]+1] eq $::mxc::BOB_ANSWER}] \
            [lindex $applied [lsearch -exact $applied -type]+1]
        set sel [lindex [lindex [::mxc::read m.call.select_answer] end] 0]
        lappend out [::mxc::M jval $sel selected_party_id] [::mxc::M jval $sel call_id]
        mockmedia::drive connectionState [::mxc::pc] connected
        ::mxg::pump
        lappend out [lindex [::mxc::lastEvent <Active>] 0]
        c calls hangup -sid $sid
        ::mxg::pump
        set hang [lindex [lindex [::mxc::read m.call.hangup] end] 0]
        lappend out [::mxc::M jval $hang reason] [::mxc::lastEvent <Ended>] \
            [lreplace [lindex [calls_logged $::mxg::BOBJID] end] 2 2]
        string map [list $sid SID] $out
    } -result [list {{<Outgoing> -sid SID -to bob%matrix.org@mx.example -video 0}} 0 {SID 1 60000 @bob:matrix.org 1 offer m.usermedia 8} 0 2 {candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host generation 0} audio 0 {candidate:2 1 udp 1686052607 198.51.100.7 50001 typ srflx raddr 192.0.2.1 rport 50000 generation 0} 1 {} 1 answer BOBPARTY SID <Active> user_hangup {<Ended> -sid SID -outcome ended -direction out -video 0} {ended out 0 SID}]

test matrix-calls-to-a-user-whose-identity-changed-fails \
    {bob was verified with another master key than he has: our call ends as failed at once and nothing of it goes out} \
    {*}$::mxc::env -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        c matrix Put xsign_verified/$::mxg::BOB {master OLDMASTERKEY signed {} ts 5}
        set n [llength [::mxc::read m.call.invite]]
        set sid [::mxc::callOut [::mxg::roomOfJid $::mxg::BOBJID]]
        after 20 {set ::mxc::w 1}
        vwait ::mxc::w
        ::mxg::pump
        set e [::mxg::last calls <Ended>]
        list [expr {[llength [::mxc::read m.call.invite]] - $n}] [expr {[dict getdef $e -sid ""] eq $sid}] \
            [dict getdef $e -outcome ""] [llength [c calls list]]
    } -result {0 1 failed 0}

test matrix-calls-bobs-reject-and-hangup-end-our-call \
    {m.call.reject to our invite is declined; m.call.hangup with ice_failed after the answer fails the call; nothing of JMI reaches the stream} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set sid [::mxc::callOut]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxc::sealed $room m.call.reject [::mxc::content $sid BOBPARTY]
        set out [list [::mxc::lastEvent <Ended>]]
        set sid2 [::mxc::callOut $room]
        ::mxc::sealed $room m.call.answer [::mxc::answer $sid2 BOBPARTY $::mxc::BOB_ANSWER]
        mockmedia::drive connectionState [::mxc::pc] connected
        ::mxg::pump
        ::mxc::sealed $room m.call.hangup [::mxc::content $sid2 BOBPARTY reason [::mxc::M jstr ice_failed]]
        lappend out [::mxc::lastEvent <Failed>]
        set jmi 0
        foreach g $::mxg::Got {
            if {[llength [xsearch [lindex $g 1] propose -ns urn:xmpp:jingle-message:0]]} { incr jmi }
        }
        lappend out $jmi [llength [mockmedia::calls ClosePeer]]
        string map [list $sid SID $sid2 SID2] $out
    } -result {{<Ended> -sid SID -outcome declined -direction out -video 0} {<Failed> -sid SID2 -outcome failed -direction out -video 0 -reason {the peer reported connectivity-error}} 0 2}

test matrix-calls-an-unanswered-invite-rings-out \
    {the setup watch on a call nobody answered hangs up with invite_timeout and the call is unanswered, not failed} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set sid [::mxc::callOut]
        c.calls OnSetupTimeout $sid
        ::mxg::pump
        set hang [lindex [lindex [::mxc::read m.call.hangup] end] 0]
        string map [list $sid SID] [list [::mxc::M jval $hang reason] [::mxc::lastEvent <Ended>]]
    } -result {invite_timeout {<Ended> -sid SID -outcome unanswered -direction out -video 0}}

test matrix-calls-a-busy-peer-and-a-second-answer \
    {bob's hangup user_busy before the answer is outcome busy (since 1.3.0; a decline before); a second device's answer after the first is ignored} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set sid [::mxc::callOut]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxc::sealed $room m.call.hangup [::mxc::content $sid BOBPARTY reason [::mxc::M jstr user_busy]]
        set out [list [::mxc::lastEvent <Ended>]]
        set sid2 [::mxc::callOut $room]
        ::mxc::sealed $room m.call.answer [::mxc::answer $sid2 BOBPARTY $::mxc::BOB_ANSWER]
        ::mxc::sealed $room m.call.answer [::mxc::answer $sid2 BOBLAPTOP $::mxc::BOB_ANSWER]
        lappend out [llength [mockmedia::calls SetRemoteDescription]] \
            [llength [::mxc::read m.call.select_answer]]
        string map [list $sid SID $sid2 SID2] $out
    } -result {{<Ended> -sid SID -outcome busy -direction out -video 0} 1 1}

# ---- bob's call ------------------------------------------------------------------

test matrix-calls-bobs-call-in-a-plain-dm \
    {m.call.invite as the gateway's plain <event/> rings (<Incoming>, video read off the SDP); accept makes bob's offer the session, his candidates sent before our answer are drained into the pc, our answer is m.call.answer with our SDP; his hangup ends it with the row logged} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1 $::mxc::BOB_VIDEO_OFFER
        set out [list [::mxc::lastEvent <Incoming>]]
        ::mxc::plain $room m.call.candidates [::mxc::candidates bobcall1 BOBPARTY \
            "candidate:1 1 udp 2122260223 192.0.2.5 40000 typ host" 0 "" \
            "candidate:2 1 tcp 1518280447 192.0.2.5 9 typ host tcptype active" 0 "" \
            "candidate:3 1 udp 2122260223 192.0.2.5 40002 typ host" "" 1 \
            "" "" ""]
        lappend out [llength [mockmedia::calls AddRemoteCandidate]]
        ::mxc::takeIn bobcall1
        set applied [lindex [mockmedia::calls SetRemoteDescription] end]
        lappend out [expr {[lindex $applied [lsearch -exact $applied -sdp]+1] eq $::mxc::BOB_VIDEO_OFFER}] \
            [lindex $applied [lsearch -exact $applied -type]+1]
        set cands [mockmedia::calls AddRemoteCandidate]
        lappend out [llength $cands] [lindex [lindex $cands 0] [lsearch -exact [lindex $cands 0] -mid]+1] \
            [lindex [lindex $cands 1] [lsearch -exact [lindex $cands 1] -mid]+1]
        set ans [lindex [::mxc::sentPlain m.call.answer] end]
        lappend out [::mxc::M jval $ans call_id] [expr {[::mxc::M jval $ans answer sdp] eq $::mxc::ANSWER}] \
            [::mxc::M jval $ans answer type] [string length [::mxc::M jval $ans party_id]]
        mockmedia::drive connectionState [::mxc::pc] connected
        ::mxg::pump
        lappend out [lindex [::mxc::lastEvent <Active>] 0]
        ::mxc::plain $room m.call.hangup [::mxc::content bobcall1 BOBPARTY reason [::mxc::M jstr user_hangup]]
        lappend out [::mxc::lastEvent <Ended>] [lreplace [lindex [calls_logged $::mxg::BOBJID] end] 2 2] \
            [llength [::mxc::sentPlain m.call.hangup]]
    } -result {{<Incoming> -sid bobcall1 -from bob%matrix.org@mx.example -video 1} 0 1 offer 2 0 1 bobcall1 1 answer 8 <Active> {<Ended> -sid bobcall1 -outcome ended -direction in -video 1} {ended in 1 bobcall1} 0}

test matrix-calls-screen-share-writes-no-jingle-to-the-gateway \
    {set_screen_share on a Matrix video call goes through the driver (which has no Matrix form for a description-info) and writes no Jingle iq to the gateway's JID; <ScreenShare> is told as on any call (audit 2026-11-02 W3-5)} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1 $::mxc::BOB_VIDEO_OFFER
        ::mxc::takeIn bobcall1
        c conn clear
        c calls set_screen_share -sid bobcall1 -enabled 1
        ::mxg::pump
        set jingles [lmap w [c conn get_written] {
            if {[dict get $w tag] ne "iq" || [xsearch $w jingle -ns urn:xmpp:jingle:1] eq ""} continue
            xsearch $w -get @to
        }]
        list $jingles [lindex [::mxc::lastEvent <ScreenShare>] 0]
    } -result {{} <ScreenShare>}

test matrix-calls-declined-busy-and-rung-out \
    {our decline is m.call.reject; a second invite while one rings is answered m.call.hangup user_busy and missed; a ring that times out sends nothing (bob's other devices keep ringing); bob's hangup while we ring is a missed call} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1
        ::mxc::callIn $room bobcall2
        set out [list [::mxc::lastEvent <Ended>] [::mxc::M jval [lindex [::mxc::sentPlain m.call.hangup] end] reason] \
            [::mxc::M jval [lindex [::mxc::sentPlain m.call.hangup] end] call_id]]
        c calls reject -sid bobcall1
        ::mxg::pump
        lappend out [::mxc::lastEvent <Ended>] [::mxc::M jval [lindex [::mxc::sentPlain m.call.reject] end] call_id]
        ::mxc::callIn $room bobcall3
        set n [llength $::mxg::Events]
        c.calls OnRingTimeout bobcall3
        ::mxg::pump
        lappend out [::mxc::lastEvent <Ended>] [expr {[llength $::mxg::Events] - $n}]
        ::mxc::callIn $room bobcall4
        ::mxc::plain $room m.call.hangup [::mxc::content bobcall4 BOBPARTY reason [::mxc::M jstr invite_timeout]]
        lappend out [::mxc::lastEvent <Ended>]
    } -result {{<Ended> -sid bobcall2 -outcome missed -direction in -video 0} user_busy bobcall2 {<Ended> -sid bobcall1 -outcome declined -direction in -video 0} bobcall1 {<Ended> -sid bobcall3 -outcome missed -direction in -video 0} 0 {<Ended> -sid bobcall4 -outcome missed -direction in -video 0}}

test matrix-calls-a-stale-invite-and-another-user-s \
    {an invite our server stamped older than the ring timeout is missed without ringing; an invite naming another invitee, or one in a room, is ignored} \
    {*}$::mxc::env -body {
        # This session's server time is in (XEP-0202, "One clock"): the
        # stale verdict is exact; until it is, five minutes of skew are
        # forgiven on top of the ring (calls.tcl StaleLimitUs).
        set ::mxg::ServerClockMs 0
        ::mxg::up c
        set room [::mxc::plainDm]
        set old [clock format [expr {[clock seconds] - 120}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set delay [j delay -ns urn:xmpp:delay -from capulet.lit -stamp $old]
        set st [::mxg::bobStanza $room m.call.invite [::mxc::invite stale1 BOBPARTY $::mxc::BOB_OFFER] {$s1} {}]
        dict lappend st children $delay
        c conn feed $st
        ::mxg::pump
        set out [list [::mxc::lastEvent <Ended>] [llength [::mxc::events]]]
        ::mxc::plain $room m.call.invite [::mxc::invite other1 BOBPARTY $::mxc::BOB_OFFER invitee [::mxc::M jstr @carol:matrix.org]]
        set rjid !abc%matrix.org@mx.example
        set rroom [::mxg::newRoom $rjid 0 0 [dict create $::mxg::ME join $::mxg::BOB join]]
        c matrix decryptRoom $rjid [j message -type groupchat -from $rjid/bob:matrix.org -to [::mxg::full c] {
            j event -ns $::mxg::NS -type m.call.invite -id {$r1} -room $rroom -sender $::mxg::BOB \
                -body [::mxc::M jtext [::mxc::invite roomcall BOBPARTY $::mxc::BOB_OFFER]]
        }]
        ::mxg::pump
        lappend out [llength [::mxc::events]] [llength [c calls list]]
    } -result {{<Ended> -sid stale1 -outcome missed -direction in -video 0} 1 1 0}

test matrix-calls-answered-elsewhere \
    {select_answer naming another party ends our answered call as other_device; our other device's answer, seen through the DM, stops a ring the same way} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1
        ::mxc::takeIn bobcall1
        ::mxc::plain $room m.call.select_answer [::mxc::content bobcall1 BOBPARTY selected_party_id [::mxc::M jstr OTHERDEV]]
        set out [list [::mxc::lastEvent <Ended>]]
        ::mxc::callIn $room bobcall2
        ::mxc::plain $room m.call.answer [::mxc::answer bobcall2 JULIETE $::mxc::ANSWER] \
            [dict create attrs [list -sender $::mxg::ME]]
        lappend out [::mxc::lastEvent <Ended>] [llength [c calls list]]
    } -result {{<Ended> -sid bobcall1 -outcome other_device -direction in -video 0} {<Ended> -sid bobcall2 -outcome other_device -direction in -video 0} 0}

test matrix-calls-glare \
    {bob's invite with the lesser call id while ours is out: ours is hung up and his taken on the user's behalf; with the greater, his is ignored} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        set sid [::mxc::callOut $room]
        # Ours is tk-...: "a..." sorts before it, "z..." after.
        ::mxc::plain $room m.call.invite [::mxc::invite abc BOBPARTY $::mxc::BOB_OFFER]
        set out [list [::mxc::lastEvent <Ended>] [::mxc::M jval [lindex [::mxc::sentPlain m.call.hangup] end] call_id] \
            [lindex [::mxc::lastEvent <Incoming>] 1] [llength [mockmedia::calls CreatePeer]]]
        ::mxc::plain $room m.call.hangup [::mxc::content abc BOBPARTY reason [::mxc::M jstr user_hangup]]
        set sid2 [::mxc::callOut $room]
        ::mxc::plain $room m.call.invite [::mxc::invite zzz BOBPARTY $::mxc::BOB_OFFER]
        lappend out [llength [c calls list]] [lindex [lindex [c calls list] 0] 1]
        string map [list $sid SID $sid2 SID2] $out
    } -result {{<Ended> -sid SID -outcome unanswered -direction out -video 0 -reason tie-break} SID -sid 2 1 SID2}

test matrix-calls-our-call-over-bobs-ring \
    {we call bob while his call rings here: with the greater call id his is hung up and ours goes out; with the lesser ours ends at once, no invite sent, since he would never answer it, and his rings on} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room zzz
        set sid [::mxc::callOut $room]
        set out [list [::mxc::lastEvent <Ended>] [::mxc::M jval [lindex [::mxc::sentPlain m.call.hangup] end] call_id] \
            [llength [::mxc::sentPlain m.call.invite]] [lmap x [c calls list] {dict get $x sid}]]
        c calls hangup -sid $sid
        ::mxg::pump
        ::mxc::callIn $room abc
        set sid2 [c calls start -to $::mxg::BOBJID]
        # Told once the host has the sid.
        lappend out [llength [c calls list]]
        ::mxg::pump
        lappend out [::mxc::lastEvent <Ended>] [llength [::mxc::sentPlain m.call.invite]] \
            [lmap x [c calls list] {list [dict get $x sid] [dict get $x state]}]
        string map [list $sid SID $sid2 SID2] $out
    } -result {{<Ended> -sid zzz -outcome declined -direction in -video 0 -reason tie-break} zzz 1 SID 2 {<Ended> -sid SID2 -outcome unanswered -direction out -video 0 -reason tie-break} 1 {{abc ringing}}}

# ---- calls in the clear: as Jingle (since 1.5.0) ---------------------------------

namespace eval ::mxc {
    variable JMI urn:xmpp:jingle-message:0
    variable JINGLE urn:xmpp:jingle:1
    variable BOBFULL $::mxg::BOBJID/matrix
    # Firefox's voice and video offer (fixtures/sdp-browsers): the video
    # port 0 with a=bundle-only.
    variable FIREFOX [apply {dir {
        set f [open [lindex [glob [file join $dir fixtures sdp-browsers firefox-*-voice-video-offer.sdp]] 0] rb]
        set sdp [string map {\n \r\n} [read $f]]
        close $f
        return $sdp
    }} [file dirname [file normalize [info script]]]]
}

# A gateway that carries calls as Jingle: its users announce XEP-0353, and
# it announces the events of encrypted chats when EVENTS.
proc ::mxc::jingleGateway {{events 1}} {
    set ::mxg::Calls $events
    set ::mxg::UserFeatures [list urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio \
        urn:xmpp:jingle:transports:ice-udp:1 urn:xmpp:jingle:apps:dtls:0 $::mxc::JMI]
}

# What went to bob on the stream of a call: the JMI elements and the
# actions of the Jingle iqs, in order.
proc ::mxc::wire {} {
    set out {}
    foreach s $::mxg::Wire {
        if {![string match $::mxg::BOBJID* [xsearch $s -get @to]]} continue
        foreach n [dict get $s children] {
            if {[dict getdef $n ns ""] eq $::mxc::JMI} { lappend out [dict get $n tag] }
            if {[dict getdef $n ns ""] eq $::mxc::JINGLE} { lappend out [xsearch $n -get @action] }
        }
    }
    return $out
}

proc ::mxg::gw::jingle {cl s q to} { ::mxg::answer $cl $s result }

proc ::mxc::jmi {action sid} {
    c conn feed [j message -from $::mxc::BOBFULL -to [::mxg::full c] -type chat {
        j $action -ns $::mxc::JMI -id $sid {
            if {$action eq "propose"} { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
        }
    }]
    ::mxg::pump
}

# Bob's SDP as the Jingle ACTION.
proc ::mxc::session {action sid sdp} {
    set jingle [::jinglesdp::from_sdp $sdp -creator initiator -initiator [expr {$action eq "session-initiate"}]]
    dict set jingle attrs action $action
    dict set jingle attrs sid $sid
    c conn feed [j iq -type set -id gw[incr ::mxg::EvSeq] -from $::mxc::BOBFULL -to [::mxg::full c] { j #as-is $jingle }]
    ::mxg::pump
}

test matrix-calls-in-a-plain-chat-go-as-jingle \
    {in a chat that is not encrypted a call to a Matrix user goes as to any contact: <propose/>, session-initiate to the device that proceeds, no m.call.* event; the accept makes it active} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway
        ::mxg::up c
        ::mxc::plainDm
        set ::mxg::Wire {}
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        ::mxc::jmi proceed $sid
        mockmedia::drive localDescription [::mxc::pc] $::mxc::OFFER offer
        ::mxg::pump
        ::mxc::session session-accept $sid $::mxc::BOB_ANSWER
        mockmedia::drive connectionState [::mxc::pc] connected
        ::mxg::pump
        set out [list [::mxc::wire] [lindex [::mxc::lastEvent <Active>] 0] [llength [::mxc::sentPlain m.call.invite]]]
        c calls hangup -sid $sid
        ::mxg::pump
        lappend out [lrange [::mxc::wire] end-1 end] [lreplace [lindex [calls_logged $::mxg::BOBJID] end] 2 2]
        string map [list $sid SID] $out
    } -result {{propose session-initiate} <Active> 0 {session-terminate finish} {ended out 0 SID}}

test matrix-calls-in-a-plain-chat-nothing-announced \
    {a gateway that announces no calls at all, its users neither: a call in a chat that is not encrypted is still XEP-0353's} \
    {*}$::mxc::env -body {
        set ::mxg::Calls 0
        ::mxg::up c
        ::mxc::plainDm
        set ::mxg::Wire {}
        c calls start -to $::mxg::BOBJID
        ::mxg::pump
        list [::mxc::wire] [llength [::mxc::sentPlain m.call.invite]]
    } -result {propose 0}

test matrix-calls-a-plain-chat-is-callable-by-what-its-user-announces \
    {a gateway without the events: the row of a chat that is not encrypted becomes callable when its user's disco#info names XEP-0353, asked once; an encrypted one's does not, and its call is refused} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway 0
        ::mxg::up c
        ::mxc::plainDm
        c matrix RoomInfo $::mxg::BOBJID ::list
        ::mxg::pump
        set ask {dict get [c chatlist EntryFor $::mxg::BOBJID] callable}
        eval $ask
        ::mxg::pump
        eval $ask
        ::mxg::pump
        set out [eval $ask]
        set asked 0
        foreach g $::mxg::Got {
            set s [lindex $g 1]
            if {[xsearch $s -get @to] eq $::mxg::BOBJID
                    && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]]} { incr asked }
        }
        dict set ::mxg::Rooms [::mxg::roomOfJid $::mxg::BOBJID] encrypted 1
        c matrix RoomInfo $::mxg::BOBJID ::list
        ::mxg::pump
        lappend out $asked [eval $ask] [catch {c calls start -to $::mxg::BOBJID}]
    } -result {1 1 0 1}

test matrix-calls-never-jingle-in-an-encrypted-chat \
    {in an encrypted chat a call is events inside Megolm, whatever its user announces, also when this device first hears of the encryption as the call is placed; the gateway's Jingle and JMI for it change nothing, and its <propose/> does not ring} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway
        ::mxg::up c
        ::mxg::dm
        set ::mxg::Wire {}
        set sid [::mxc::callOut [::mxg::roomOfJid $::mxg::BOBJID]]
        set out [list [::mxc::wire] [llength [::mxc::read m.call.invite]] [llength [::mxc::sentPlain m.call.invite]]]
        set n [llength [mockmedia::calls SetRemoteDescription]]
        ::mxc::session session-accept $sid $::mxc::BOB_ANSWER
        ::mxc::jmi reject $sid
        lappend out [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}] [llength [c calls list]]
        c calls hangup -sid $sid
        ::mxg::pump
        ::mxc::jmi propose forged1
        lappend out [llength [c calls list]] [::mxc::wire]
    } -result {{} 1 0 0 1 0 {}}

test matrix-calls-no-way-in-an-encrypted-chat \
    {a chat whose encryption is first heard of as the call is placed, its gateway without the events: the call fails, nothing sent} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway 0
        ::mxg::up c
        ::mxg::dm
        set ::mxg::Wire {}
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        string map [list $sid SID] [list [::mxc::wire] [::mxc::lastEvent <Failed>] [llength [c calls list]]]
    } -result {{} {<Failed> -sid SID -outcome failed -direction out -video 0 -reason {the gateway takes no calls in an encrypted chat}} 0}

test matrix-calls-the-chat-turns-encrypted-while-it-rings \
    {a call begun as Jingle, the chat encrypted before its session: the session-initiate does not go out in the clear, and the call fails} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway
        ::mxg::up c
        set room [::mxc::plainDm]
        set ::mxg::Wire {}
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        ::mxc::jmi proceed $sid
        dict set ::mxg::Rooms $room encrypted 1
        c matrix RoomInfo $::mxg::BOBJID ::list
        ::mxg::pump
        mockmedia::drive localDescription [::mxc::pc] $::mxc::OFFER offer
        ::mxg::pump
        string map [list $sid SID] [list [expr {"session-initiate" in [::mxc::wire]}] [::mxc::lastEvent <Failed>]]
    } -result {0 {<Failed> -sid SID -outcome failed -direction out -video 0 -reason {the chat is encrypted now}}}

test matrix-calls-hung-up-before-its-way-is-known \
    {a call hung up while the gateway is still asked whether the chat is encrypted ends with nothing sent, and stays over when the answer comes} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway
        ::mxg::up c
        ::mxc::plainDm
        set ::mxg::Wire {}
        set sid [c calls start -to $::mxg::BOBJID]
        c calls hangup -sid $sid
        ::mxg::pump
        list [::mxc::wire] [llength [::mxc::sentPlain m.call.invite]] [llength [::mxc::sentPlain m.call.hangup]] [llength [c calls list]]
    } -result {{} 0 0 0}

test matrix-calls-bobs-jingle-call-in-a-plain-chat \
    {the gateway's <propose/> rings, our <proceed/> goes to it on the stream, and its session-initiate of Firefox's offer, the video bundle-only, is applied with both sections; our session-accept has both contents} \
    {*}$::mxc::env -body {
        ::mxc::jingleGateway
        ::mxg::up c
        ::mxc::plainDm
        set ::mxg::Wire {}
        ::mxc::jmi propose bobcall1
        c calls accept -sid bobcall1
        ::mxg::pump
        ::mxc::session session-initiate bobcall1 $::mxc::FIREFOX
        set applied [lindex [mockmedia::calls SetRemoteDescription] end]
        set sdp [lindex $applied [lsearch -exact $applied -sdp]+1]
        set out [list [::mxc::wire] [regexp -all -inline -line {^m=\w+ \d+} $sdp]]
        mockmedia::drive localDescription [::mxc::pc] [string map {actpass active "m=video 0" "m=video 9" "a=bundle-only\r\n" ""} $::mxc::FIREFOX] answer
        ::mxg::pump
        foreach s $::mxg::Wire {
            set jn [xsearch $s jingle -ns $::mxc::JINGLE -get node]
            if {$jn ne "" && [xsearch $jn -get @action] eq "session-accept"} {
                lappend out [xsearch $jn content -gather @name]
            }
        }
        set out
    } -result {{ringing proceed} {{m=audio 9} {m=video 9}} {0 1}}

test matrix-calls-an-older-gateway-keeps-the-events \
    {a gateway that announces the events, its users no XEP-0353, gets the call in a chat that is not encrypted as the events, and no Jingle; a Firefox invite's bundle-only video there rings as video, with both contents} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        set ::mxg::Wire {}
        set sid [::mxc::callOut $room]
        set out [list [::mxc::wire] [llength [::mxc::sentPlain m.call.invite]]]
        c calls hangup -sid $sid
        ::mxg::pump
        ::mxc::callIn $room bobcall1 $::mxc::FIREFOX
        c calls accept -sid bobcall1
        ::mxg::pump
        lappend out [lindex [::mxc::lastEvent <Incoming>] end] [dict keys [dict get [calls_state] bobcall1 contents]]
    } -result {{} 1 1 {0 1}}

# ---- during the call ---------------------------------------------------------------

test matrix-calls-stream-metadata-hold-and-mute \
    {bob's sdp_stream_metadata (in his answer and _changed) is <PeerState>; our hold and mute go as sdp_stream_metadata_changed on our stream} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        set sid [::mxc::callOut $room]
        set ans [::mxc::answer $sid BOBPARTY $::mxc::BOB_ANSWER]
        set ans [::mxc::M jput $ans sdp_stream_metadata [::mxc::M jobj bobs [::mxc::M jobj purpose [::mxc::M jstr m.usermedia] audio_muted [::mxc::M jbool 1]]]]
        ::mxc::plain $room m.call.answer $ans
        set out [list [::mxc::lastEvent <PeerState>]]
        ::mxc::plain $room m.call.sdp_stream_metadata_changed [::mxc::content $sid BOBPARTY sdp_stream_metadata \
            [::mxc::M jobj bobs [::mxc::M jobj purpose [::mxc::M jstr m.usermedia] audio_muted [::mxc::M jbool 0] video_muted [::mxc::M jbool 0]]]]
        lappend out [::mxc::lastEvent <PeerState>]
        c calls set_hold -sid $sid -on 1
        ::mxg::pump
        set m [lindex [::mxc::sentPlain m.call.sdp_stream_metadata_changed] end]
        lappend out [::mxc::M jval $m sdp_stream_metadata ours audio_muted] [::mxc::M jval $m sdp_stream_metadata ours video_muted]
        c calls set_hold -sid $sid -on 0
        c calls set_mute -sid $sid -on 1 -media audio
        ::mxg::pump
        set m [lindex [::mxc::sentPlain m.call.sdp_stream_metadata_changed] end]
        lappend out [::mxc::M jval $m sdp_stream_metadata ours audio_muted] [::mxc::M jval $m sdp_stream_metadata ours video_muted] \
            [llength [::mxc::sentPlain m.call.sdp_stream_metadata_changed]]
        string map [list $sid SID] $out
    } -result {{<PeerState> -sid SID -held 0 -audio_muted 1 -video_muted 0} {<PeerState> -sid SID -held 0 -audio_muted 0 -video_muted 0} true true true false 3}

test matrix-calls-negotiate \
    {bob's negotiate with new ICE credentials is an ICE restart (this backend cannot follow: a <Warning>, nothing applied); one that only turns his lines sendonly is read as a hold; our own restart's credentials go as m.call.negotiate with our offer} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1
        ::mxc::takeIn bobcall1
        set n [llength [mockmedia::calls SetRemoteDescription]]
        ::mxc::plain $room m.call.negotiate [::mxc::content bobcall1 BOBPARTY \
            description [::mxc::M jobj type [::mxc::M jstr offer] sdp [::mxc::M jstr $::mxc::BOB_RESTART]] lifetime [::mxc::M jint 10000]]
        set out [list [::mxc::lastEvent <Warning>] [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}]]
        ::mxc::plain $room m.call.negotiate [::mxc::content bobcall1 BOBPARTY \
            description [::mxc::M jobj type [::mxc::M jstr offer] sdp [::mxc::M jstr $::mxc::BOB_HOLD]] lifetime [::mxc::M jint 10000]]
        lappend out [::mxc::lastEvent <PeerState>]
        # Our restart: calls.tcl sends its new credentials alone.
        c.calls SendIceCredentials bobcall1
        ::mxg::pump
        set neg [lindex [::mxc::sentPlain m.call.negotiate] end]
        lappend out [::mxc::M jval $neg description type] [expr {[::mxc::M jval $neg description sdp] eq $::mxc::ANSWER}]
    } -result {{<Warning> -sid bobcall1 -reason {the peer restarted ICE; this media backend cannot follow}} 0 {<PeerState> -sid bobcall1 -held 1 -audio_muted 0 -video_muted 0} answer 1}

test matrix-calls-the-ping-before-an-ice-restart \
    {the ping before a restart of a Matrix call is answered inside the library: nothing on the stream and no event in the room, and the path has its moment} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        ::mxc::callIn $room bobcall1
        ::mxc::takeIn bobcall1
        set n [llength [c.conn get_written]]
        c.calls ProbePeer bobcall1
        after 20 {set ::mxc::pinged 1}; vwait ::mxc::pinged
        ::mxg::pump
        list [c.calls.record get bobcall1 probe] [llength [lrange [c.conn get_written] $n end]]
    } -result {settling 0}

test matrix-calls-list-and-the-seam \
    {calls list shows the Matrix call as any; the gateway's <sent/> for a call event makes no row; a Matrix call's Jingle never reaches the stream as an iq} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxc::plainDm]
        set sid [::mxc::callOut $room]
        set row [lindex [c calls list] 0]
        set iqs 0
        foreach g $::mxg::Got {
            set s [lindex $g 1]
            if {[dict get $s tag] eq "iq" && [llength [xsearch $s jingle -ns urn:xmpp:jingle:1]]} { incr iqs }
        }
        string map [list $sid SID] [list [dict get $row sid] [dict get $row peer] [dict get $row direction] \
            [dict get $row state] [dict get $row encryption] $iqs [llength [::mxg::rows c $::mxg::BOBJID]]]
    } -result {SID bob%matrix.org@mx.example outgoing proceeded none 0 0}

test matrix-calls-signalling-in-the-clear-in-an-encrypted-dm-is-ignored \
    {W2-5 (the encryption review of 2026-11-02): in the encrypted DM a plain m.call.invite does not ring, and a plain m.call.answer to our call is not applied: the gateway, which can write either, would be the call's other end; bob's answer inside Megolm still is} \
    {*}$::mxc::env -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "hi"
        ::mxg::pump
        ::mxc::plain $room m.call.invite [::mxc::invite forged1 BOBPARTY $::mxc::BOB_OFFER]
        set out [list [llength [c calls list]]]
        set sid [::mxc::callOut $room]
        set n [llength [mockmedia::calls SetRemoteDescription]]
        ::mxc::plain $room m.call.answer [::mxc::answer $sid EVILPARTY $::mxc::BOB_ANSWER]
        lappend out [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}]
        ::mxc::sealed $room m.call.answer [::mxc::answer $sid BOBPARTY $::mxc::BOB_ANSWER]
        lappend out [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}]
    } -result {0 0 1}

# The first event of a device we do not know yet comes before its room key
# is read (the device's keys are asked for first), and opens in place.
proc ::mxc::firstInvite {} {
    ::mxg::up c
    ::mxg::dm
    set room [::mxg::roomOfJid $::mxg::BOBJID]
    set g [::mxg::peer::outbound BOBPHONEAA $room 0]
    ::mxg::peer::sayContent BOBPHONEAA $room m.call.invite [::mxc::invite bobcall1 BOBPARTY $::mxc::BOB_OFFER] $g
    ::mxg::pump
    return $room
}

test matrix-calls-an-invite-whose-key-comes-a-moment-later-rings \
    {bob's m.call.invite is sealed under a session whose key reaches us only after it: it rings once the key is here, and his hangup ends it} \
    {*}$::mxc::env -body {
        set room [::mxc::firstInvite]
        set out [list [llength [::mxc::events]]]
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        lappend out [lmap e [::mxc::events] { lrange $e 0 2 }]
        ::mxc::sealed $room m.call.hangup [::mxc::content bobcall1 BOBPARTY reason [::mxc::M jstr user_hangup]]
        lappend out [lindex [::mxc::events] end 0]
    } -result {0 {{<Incoming> -sid bobcall1}} <Ended>}

test matrix-calls-an-invite-whose-key-comes-after-its-life-does-not-ring \
    {the same with the key coming after the invite's life (LATE_CALL_MS): nothing rings} \
    {*}$::mxc::env -body {
        set room [::mxc::firstInvite]
        set old $::tacky::xmpp::client::matrix::LATE_CALL_MS
        set ::tacky::xmpp::client::matrix::LATE_CALL_MS 50
        after 80
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set ::tacky::xmpp::client::matrix::LATE_CALL_MS $old
        ::mxc::events
    } -result {}
