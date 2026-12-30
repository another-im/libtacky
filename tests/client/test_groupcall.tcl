# Unit tests for tacky_groupcall: the XEP-0272 presence choreography and the
# legs it opens through tacky_calls. Runs against the mock media backend, so
# a leg gets as far as its offer, which is where the wire is checked.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockmedia

set groupcall_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    mockmedia::reset
    ::tacky::media open mock
    set ::tacky_groupcall::PREPARE_TIMEOUT_MS 5000
    set ::tacky_groupcall::ECHO_TIMEOUT_MS 10000
    # This harness lists no OMEMO device of ours: announced at once.
    set ::tacky_groupcall::OWN_DEVICE_WAIT_MS 0
    set ::tacky_groupcall::JOIN_POLL_MS 250
    set ::tacky_groupcall::HOLD_MS 5000
    set ::tacky_groupcall::EXPECT_MS 4000
    set ::tacky_groupcall::ASK_TIMEOUT_MS 5000
    set ::tacky_groupcall::LARGE_AUDIO 6
    set ::tacky_groupcall::LARGE_VIDEO 4
    set ::tacky_groupcall::MAX_PARTICIPANTS 8
}]

set ROOM room@muc.example.com
set NS_MUJI urn:xmpp:jingle:muji:0
set BOB bob@example.com/desk
set CAROL carol@example.com/phone

# -- Helpers --

# The contacts' chats with OMEMO switched off, so a call message to them goes
# in the clear as it did before 1.2.1. With OMEMO on (the default, and this
# client's keys never come here) it would wait for keys to seal it in
# (test_groupcall_omemo.tcl, "Sealed invites").
proc gc_clear_chats {} {
    foreach jid {bob@example.com carol@example.com} {
        c omemo set_enabled -jid $jid -value 0
    }
}

# A MUC presence from an occupant. -contents is media -> payload dicts and
# -preparing adds <preparing/>; with neither there is no <muji> at all.
# -jid "" is a room that hides the JID.
proc gc_presence {nick args} {
    array set opts [list -jid "" -self 0 -preparing 0 -contents "" -type "" \
        -room $::ROOM -role participant -affiliation member -codes {} -nick2 ""]
    array set opts $args
    set room $opts(-room)
    set ns $::NS_MUJI
    set presAttrs [list -from $room/$nick]
    if {$opts(-type) ne ""} { lappend presAttrs -type $opts(-type) }
    set itemAttrs [list -role $opts(-role) -affiliation $opts(-affiliation)]
    if {$opts(-jid) ne ""} { lappend itemAttrs -jid $opts(-jid) }
    if {$opts(-nick2) ne ""} { lappend itemAttrs -nick $opts(-nick2) }
    set withMuji [expr {$opts(-preparing) || $opts(-contents) ne ""}]
    return [j presence {*}$presAttrs {
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$itemAttrs
            if {$opts(-self)} { j status -code 110 }
            foreach code $opts(-codes) { j status -code $code }
        }
        if {$withMuji} {
            j muji -ns $ns {
                if {$opts(-preparing)} { j preparing }
                dict for {media pts} $opts(-contents) {
                    j content -ns urn:xmpp:jingle:1 -creator initiator -name $media {
                        j description -ns urn:xmpp:jingle:apps:rtp:1 -media $media {
                            foreach pt $pts {
                                j payload-type {*}$pt
                            }
                        }
                    }
                }
            }
        }
    }]
}

set OPUS_111 {-id 111 -name opus -clockrate 48000 -channels 2}
set OPUS_100 {-id 100 -name opus -clockrate 48000 -channels 2}
set PCMU     {-id 0 -name PCMU -clockrate 8000}
set VP8_96   {-id 96 -name VP8 -clockrate 90000}
set VP8_98   {-id 98 -name VP8 -clockrate 90000}

# Join the room as "me" with the given other occupants already in.
proc gc_room {args} {
    # The room has said what it is here before, as any room joined once
    # has: one never heard takes nothing with content, a call's invitation
    # neither, until it has (test_room_unheard.tcl).
    c muc KeepFeatures $::ROOM {muc_open}
    c muc join -jid $::ROOM -nick me
    foreach pres $args { c.conn feed $pres }
    c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
    room_asked_over c $::ROOM
    c.conn clear
    set ::_emitted {}
}

# The stanza we wrote with the given id, "" if none.
# The last room join we wrote (a presence carrying the muc namespace): its to.
proc gc_last_join {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] ne "presence"} continue
        if {[xsearch $w x -ns http://jabber.org/protocol/muc -get node] ne ""} {
            return [xsearch $w -get @to]
        }
    }
    return ""
}

# Everything we wrote to $jid (bare match), in order.
proc gc_written_to {jid} {
    set out {}
    foreach w [c.conn get_written] {
        set to [xsearch $w -get @to]
        if {$to eq ""} continue
        if {$to eq $jid || [jid bare $to] eq $jid} { lappend out $w }
    }
    return $out
}

# The last muc#owner request we wrote to $room, answered with $payload.
proc gc_owner_reply {room payload} {
    foreach w [lreverse [gc_written_to $room]] {
        if {[xsearch $w query -ns http://jabber.org/protocol/muc#owner -get node] ne ""} {
            c.conn feed [j iq -type result -id [xsearch $w -get @id] -from $room {
                if {$payload ne ""} { j #as-is $payload }
            }]
            return $w
        }
    }
    error "no muc#owner request to $room"
}

proc gc_owner_form {} {
    j query -ns http://jabber.org/protocol/muc#owner {
        j x -ns jabber:x:data -type form {
            j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roomconfig }
            j field -var muc#roomconfig_membersonly -type boolean { j value -body 0 }
            j field -var muc#roomconfig_whois -type list-single { j value -body moderators }
        }
    }
}

# Start a hosted call from $ROOM and see its room through creation; returns
# the call room's JID. Our nick there is whatever start chose.
proc gc_start_hosted {} {
    c.groupcall start -allow_clear 1 -chat $::ROOM?join
    set to [gc_last_join]
    set call [jid bare $to]
    c.conn feed [gc_presence [jid resource $to] -room $call -self 1 \
        -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
    gc_owner_reply $call [gc_owner_form]
    gc_owner_reply $call ""
    return $call
}

# A <tag> in the call-invites namespace we sent to $to: {type id} of the
# message and element, "" if none.
proc gc_invite_sent {to tag} {
    foreach w [lreverse [gc_written_to $to]] {
        if {[dict get $w tag] ne "message"} continue
        set node [xsearch $w $tag -ns urn:xmpp:call-invites:0 -get node]
        if {$node ne ""} {
            return [list [xsearch $w -get @type] [xsearch $node -get @id] $node]
        }
    }
    return ""
}

proc gc_written_id {id} {
    foreach w [c.conn get_written] {
        if {[xsearch $w -get @id] eq $id} { return $w }
    }
    return ""
}

proc gc_error_condition {stanza} {
    set node [xsearch $stanza error * \
        -ns urn:ietf:params:xml:ns:xmpp-stanzas -get node]
    if {$node eq ""} { return "" }
    return [dict get $node tag]
}

# Our own preparing echo, as the room rebroadcasts it.
proc gc_echo_preparing {} {
    c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res -preparing 1]
}

# The <muji> node of the last presence we wrote, "" if it had none.
proc gc_muji_written {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] ne "presence"} continue
        return [xsearch $w muji -ns $::NS_MUJI -get node]
    }
    error "no presence was written"
}

# media -> {id name ...} of a written <muji>, for comparing announcements.
proc gc_payloads {muji} {
    set out {}
    xsearch $muji content -script content {
        set d [xsearch $content description -get node]
        set pts {}
        xsearch $d payload-type -script pt {
            lappend pts [list [xsearch $pt -get @id] [xsearch $pt -get @name]]
        }
        dict set out [xsearch $d -get @media] $pts
    }
    return $out
}

# Without <State>, which gc_states reads.
proc gc_events {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "groupcall" || [lindex $e 1] eq "<State>"} continue
        lappend out [list [lindex $e 1] {*}[dict remove [lrange $e 2 end] -acc]]
    }
    return $out
}

proc gc_event_names {} {
    set out {}
    foreach e [gc_events] { lappend out [lindex $e 0] }
    return $out
}

# Answer the XEP-0215 request a new leg makes, so its pc comes up.
proc gc_answer_extdisco {} {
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

proc gc_offer_sdp {} {
    return "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"
}

# The jingle node of the last IQ we wrote, "" if none.
proc gc_jingle_written {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] ne "iq"} continue
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle ne ""} { return [list [xsearch $w -get @to] $jingle] }
    }
    return ""
}

proc gc_session_initiate {sid from {room ""} {id si1}} {
    j iq -type set -from $from -to user@test.example.com/res -id $id {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid \
            -initiator $from {
            if {$room ne ""} { j muji -ns urn:xmpp:jingle:muji:0 -room $room }
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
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

# The sid a <PeerJoined> for $nick carried.
proc gc_sid_of {nick} {
    foreach e [gc_events] {
        if {[lindex $e 0] eq "<PeerJoined>" && [dict get [lrange $e 1 end] -nick] eq $nick} {
            return [dict get [lrange $e 1 end] -sid]
        }
    }
    return ""
}

# The pc handle of a leg, as mock media logged it.
proc gc_pc_of {sid} {
    foreach entry [mockmedia::calls CreatePeer] {
        if {[string match "*/$sid" [lindex $entry 0]]} { return [lindex $entry 0] }
    }
    return ""
}

proc gc_wait {ms} {
    after $ms {set ::gc_waited 1}
    vwait ::gc_waited
}

# -- Joining ------------------------------------------------------------------

test groupcall-join-outside-room-is-hosted {joining a room we are not in enters it as a hosted call's} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com
        set to [gc_last_join]
        list [jid bare $to] [regexp {^[0-9a-f]{8}$} [jid resource $to]]
    } -result {call@muc.example.com 1}

test groupcall-join-prepares {join announces preparation in the room, with our caps} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        set w [lindex [c.conn get_written] end]
        list [xsearch $w -get @to] \
            [expr {[xsearch $w c -ns http://jabber.org/protocol/caps -get node] ne ""}] \
            [expr {[xsearch [gc_muji_written] preparing -get node] ne ""}] \
            [gc_event_names]
    } -result [list $ROOM/me 1 1 {}]

test groupcall-first-in-announces-own-codecs {alone in the room, the echo announces our payload types and joins} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        list [gc_payloads [gc_muji_written]] [gc_event_names] \
            [c.groupcall status -jid $ROOM]
    } -result [list {audio {{111 opus}} video {{96 VP8}}} \
        {<VideoPreview> <Changed> <Joined> <Changed>} {active 0 joined 1 count 0 mode mesh}]

test groupcall-announce-waits-for-own-omemo-device {with OMEMO built but no device of ours listed yet, the announcement waits for it (OWN_DEVICE_WAIT_MS at most), then goes out as it stands} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::OWN_DEVICE_WAIT_MS 200
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set before [lsearch -exact [gc_event_names] <Joined>]
        gc_wait 400
        list [expr {[c has omemo]}] $before [expr {[lsearch -exact [gc_event_names] <Joined>] >= 0}]
    } -result {1 -1 1}

test groupcall-announce-wait-ends-with-leave {leaving while the announcement waits for our OMEMO device cancels the wait: no <Joined>, no timer left behind} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::OWN_DEVICE_WAIT_MS 5000
        gc_room
        set timers [tacky::clock after info]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set waiting [expr {[llength [tacky::clock after info]] > [llength $timers]}]
        c.groupcall leave -jid $ROOM
        gc_wait 400
        set left [lmap t [tacky::clock after info] { if {$t in $timers} continue; set t }]
        list $waiting [expr {[lsearch -exact [gc_event_names] <Joined>] >= 0}] \
            [c.groupcall in_call -jid $ROOM] $left
    } -result {1 0 0 {}}

test groupcall-message-to-a-room-being-entered-waits {a call message for a group chat we are still entering waits for the room's self-presence and goes as a groupchat, never as a chat message to the room's bare JID (MongooseIM refuses that)} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::JOIN_POLL_MS 20
        # (A room heard before: gc_room.)
        c muc KeepFeatures $ROOM {muc_open}
        c muc join -jid $ROOM -nick me
        c.groupcall SendToChat $ROOM [j invite -ns urn:xmpp:call-invites:0 -id inv9]
        gc_wait 100
        set early [lmap w [gc_written_to $ROOM] { if {[dict get $w tag] ne "message"} continue; xsearch $w -get @type }]
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        room_asked_over c $ROOM
        gc_wait 100
        set late [lmap w [gc_written_to $ROOM] { if {[dict get $w tag] ne "message"} continue; xsearch $w -get @type }]
        list $early $late
    } -result {{} groupchat}

test groupcall-audio-only-announces-no-video {without -video the announcement has no video content} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        dict keys [gc_payloads [gc_muji_written]]
    } -result audio

test groupcall-joiner-adopts-room-codecs {with someone in, we announce the intersection with their ids} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB \
            -contents [list audio [list $OPUS_100 $PCMU] video [list $VP8_98]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        gc_payloads [gc_muji_written]
    } -result {audio {{100 opus}} video {{98 VP8}}}

test groupcall-joiner-calls-those-in {the joiner initiates to everyone already announced} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        gc_answer_extdisco
        set pc [gc_pc_of $sid]
        mockmedia::drive localDescription $pc [gc_offer_sdp] offer
        lassign [gc_jingle_written] to jingle
        string map [list $sid SID] [list [expr {$sid ne ""}] $to \
            [xsearch $jingle -get @action] \
            [xsearch $jingle muji -ns $NS_MUJI -get @room] \
            [expr {[xsearch $jingle -get @sid] eq $sid}] \
            [lsearch -inline [gc_events] {<PeerJoined>*}]]
    } -result [list 1 $BOB session-initiate $ROOM 1 \
        [list <PeerJoined> -jid $ROOM -nick bob -peer $BOB -sid SID -video 0]]

# Dino's wire, as its source writes it (xmpp-vala 0272_muji.vala and
# 0166_jingle/jingle_module.vala, read 2026-11-02): an 8-hex nick, the join
# presence carrying <muji><preparing/></muji>, then <content name> with no
# creator and payload types with <parameter/> and <rtcp-fb/> children, and
# a leg's session-initiate naming the room in <muji room/>. Not a live run
# (tests/interop/calls.md says how to do one).
proc gc_dino_presence {nick jid preparing {video 1}} {
    j presence -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation admin -jid $jid
        }
        j muji -ns $::NS_MUJI {
            if {$preparing} {
                j preparing
            } else {
                j content -ns urn:xmpp:jingle:1 -name audio {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2 {
                            j parameter -name useinbandfec -value 1
                            j rtcp-fb -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -type transport-cc
                        }
                        j payload-type -id 0 -name PCMU -clockrate 8000
                    }
                }
                if {$video} {
                    j content -ns urn:xmpp:jingle:1 -name video {
                        j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
                            j payload-type -id 96 -name VP8 -clockrate 90000 {
                                j rtcp-fb -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -type nack
                                j rtcp-fb -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -type nack -subtype pli
                                j rtcp-fb -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -type ccm -subtype fir
                            }
                            j payload-type -id 97 -name H264 -clockrate 90000
                        }
                    }
                }
            }
        }
    }
}

test groupcall-dino-shaped-participant-is-called {a participant announcing as Dino writes it is intersected by codec and called with <muji room/>} \
    {*}$groupcall_env -body {
        gc_room [gc_dino_presence 1a2b3c4d $BOB 0]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set payloads [gc_payloads [gc_muji_written]]
        set sid [gc_sid_of 1a2b3c4d]
        gc_answer_extdisco
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        lassign [gc_jingle_written] to jingle
        list $payloads $to [xsearch $jingle -get @action] \
            [xsearch $jingle muji -ns $NS_MUJI -get @room]
    } -result [list {audio {{111 opus}} video {{96 VP8}}} $BOB session-initiate $ROOM]

test groupcall-dino-shaped-late-participant-is-let-in {a Dino participant joining after us (preparing in its join presence, then its contents) is let in on its <muji room/> initiate} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_dino_presence 0badf00d $BOB 1]
        c.conn feed [gc_dino_presence 0badf00d $BOB 0 0]
        c.conn feed [gc_session_initiate dino-sid $BOB $ROOM]
        set ack [gc_written_id si1]
        list [xsearch $ack -get @type] [gc_sid_of 0badf00d] \
            [dict get [lindex [c.calls list] 0] group]
    } -result [list result dino-sid $ROOM]

test groupcall-leg-is-not-a-1to1-call {a leg emits no <Outgoing> and lists its room} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        list [calls_events] [dict get [lindex [c.calls list] 0] group] \
            [c.groupcall list]
    } -result [list {} $ROOM [list [list jid $ROOM chat $ROOM hosted 0 count 1 video 0 mode mesh preview {}]]]

test groupcall-video-only-when-peer-offers {a leg offers video only to a peer announcing it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL \
                -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set out {}
        foreach e [gc_events] {
            if {[lindex $e 0] ne "<PeerJoined>"} continue
            lappend out [dict get [lrange $e 1 end] -nick] [dict get [lrange $e 1 end] -video]
        }
        lsort -stride 2 $out
    } -result {bob 0 carol 1}

test groupcall-set-video-reaches-every-leg {set_video turns the camera off and on in every leg of the call, and is nothing for a call we are not in} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]] \
            [gc_presence carol -jid $CAROL \
                -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        # Each leg asked for its own STUN/TURN services: answer them all.
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "iq"
                    && [xsearch $w services -ns urn:xmpp:extdisco:2 -get node] ne ""} {
                c.conn feed [j iq -type result -from test.example.com \
                    -to user@test.example.com -id [xsearch $w -get @id] {
                    j services -ns urn:xmpp:extdisco:2
                }]
            }
        }
        set sids [list [gc_sid_of bob] [gc_sid_of carol]]
        foreach sid $sids {
            mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        }
        set muted {}
        c.groupcall set_video -jid $ROOM -on 0
        foreach row [c.calls list] { dict set muted [dict get $row sid] [dict get $row video_muted] }
        set off [lmap sid $sids { dict get $muted $sid }]
        c.groupcall set_video -jid $ROOM -on 1
        set muted {}
        foreach row [c.calls list] { dict set muted [dict get $row sid] [dict get $row video_muted] }
        set on [lmap sid $sids { dict get $muted $sid }]
        # Not a call we are in, and not a JID at all: nothing, no error.
        c.groupcall set_video -jid other@muc.example.com -on 0
        c.groupcall set_video -jid "not a jid@" -on 0
        list $off $on
    } -result {{1 1} {0 0}}

# The <mute/>s of the legs' session-infos written, as "sid tag name".
proc gc_mutes_written {} {
    set out {}
    foreach w [c.conn get_written] {
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle eq "" || [dict get $jingle attrs action] ne "session-info"} continue
        foreach ch [dict get $jingle children] {
            if {[dict get $ch tag] ni {mute unmute}} continue
            lappend out [list [dict get $jingle attrs sid] [dict get $ch tag] \
                [dict getdef [dict get $ch attrs] name ""]]
        }
    }
    return $out
}

# Each leg asked for its own STUN/TURN services: answer them all, for
# the legs' sessions to go on the wire.
proc gc_answer_services {} {
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq"
                && [xsearch $w services -ns urn:xmpp:extdisco:2 -get node] ne ""} {
            c.conn feed [j iq -type result -from test.example.com \
                -to user@test.example.com -id [xsearch $w -get @id] {
                j services -ns urn:xmpp:extdisco:2
            }]
        }
    }
}

proc gc_audio_muted {sids} {
    set muted {}
    foreach row [c.calls list] { dict set muted [dict get $row sid] [dict get $row audio_muted] }
    lmap sid $sids { dict getdef $muted $sid "" }
}

test groupcall-set-mute-reaches-every-leg {set_mute mutes our microphone on every leg, each participant told with XEP-0167 <mute/> for the audio, <unmute/> after; the state's muted follows; nothing for a call we are not in} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_answer_services
        set sids [list [gc_sid_of bob] [gc_sid_of carol]]
        foreach sid $sids {
            mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        }
        c.conn clear
        c.groupcall set_mute -jid $ROOM -enabled 1
        set on [list [gc_audio_muted $sids] [dict get [lindex [c.groupcall get -jid $ROOM] 0] muted] \
            [lsort [lmap m [gc_mutes_written] { lrange $m 1 2 }]]]
        c.conn clear
        c.groupcall set_mute -jid $ROOM -enabled 0
        set off [list [gc_audio_muted $sids] [dict get [lindex [c.groupcall get -jid $ROOM] 0] muted] \
            [lsort [lmap m [gc_mutes_written] { lrange $m 1 2 }]]]
        c.groupcall set_mute -jid other@muc.example.com -enabled 1
        list $on $off
    } -result {{{1 1} 1 {{mute audio} {mute audio}}} {{0 0} 0 {{unmute audio} {unmute audio}}}}

# The XEP-0507 categories of the description-infos written, as "sid names".
proc gc_categories_written {} {
    set out {}
    foreach w [c.conn get_written] {
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jingle eq "" || [dict get $jingle attrs action] ne "description-info"} continue
        lappend out [list [dict get $jingle attrs sid] \
            [xsearch $jingle content description -ns urn:xmpp:jingle:apps:rtp:1 \
                category -ns urn:xmpp:jingle:apps:category:0 -gather @name]]
    }
    return $out
}

# An offer with an audio and a video m-line, for a leg whose video the
# share marks.
proc gc_offer_sdp_video {} {
    return "[gc_offer_sdp]m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:video\r\na=sendrecv\r\n"
}

proc gc_screen_events {} {
    lmap e [gc_events] { if {[lindex $e 0] ne "<ScreenShare>"} continue; lrange $e 1 end }
}

# Two participants with video, both legs' offers made.
proc gc_two_video_legs {} {
    gc_room [gc_presence bob -jid $::BOB -contents [list audio [list $::OPUS_111] video [list $::VP8_96]]] \
        [gc_presence carol -jid $::CAROL -contents [list audio [list $::OPUS_111] video [list $::VP8_96]]]
    c.groupcall join -allow_clear 1 -jid $::ROOM -video 1
    gc_echo_preparing
    gc_answer_services
    set sids [list [gc_sid_of bob] [gc_sid_of carol]]
    foreach sid $sids {
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp_video] offer
    }
    return $sids
}

test groupcall-set-screen-share-marks-every-leg {set_screen_share on a Muji call marks every leg's video a screen (XEP-0507 slides), the state's screen and our <ScreenShare> follow; off gives speaker back; the same state twice says nothing} \
    {*}$groupcall_env -body {
        set sids [gc_two_video_legs]
        c.conn clear
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set on [list [lsort [gc_categories_written]] [dict get [lindex [c.groupcall get -jid $ROOM] 0] screen]]
        c.conn clear
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set twice [llength [gc_categories_written]]
        c.groupcall set_screen_share -jid $ROOM -enabled 0
        set off [list [lsort [gc_categories_written]] [dict get [lindex [c.groupcall get -jid $ROOM] 0] screen]]
        set ev [lmap e [gc_screen_events] { list [dict get $e -enabled] [dict get $e -self] [dict get $e -sid] }]
        list [expr {$on eq [list [lsort [lmap sid $sids { list $sid slides }]] 1]}] $twice \
            [expr {$off eq [list [lsort [lmap sid $sids { list $sid speaker }]] 0]}] $ev
    } -result {1 0 1 {{1 1 {}} {0 1 {}}}}

proc gc_video_muted {sids} {
    set muted {}
    foreach row [c.calls list] { dict set muted [dict get $row sid] [dict get $row video_muted] }
    lmap sid $sids { dict getdef $muted $sid "" }
}

# The mock under a native backend's name, one that captures the screen
# (webrtc): each leg's calls set_video switches its sender's device.
proc gc_native_screen {} {
    ::tacky::media register webrtc ::mockmedia::Op
    mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
    ::tacky::media open webrtc
}
proc gc_row {} { lindex [c.groupcall get -jid $::ROOM] 0 }

test groupcall-share-ended-with-no-camera-is-video-off {the call's share ended with the camera on and no camera to open (issue #139): each leg's video is off, and once the last one is the state's camera says off; one leg still sending keeps it on} \
    {*}$groupcall_env -body {
        gc_native_screen
        set sids [gc_two_video_legs]
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        c.groupcall set_screen_share -jid $ROOM -enabled 0
        set devices [lmap x [mockmedia::calls SetVideoDevice] { lrange $x 1 end }]
        set r {}
        foreach sid $sids {
            ::tacky::media::emit [gc_pc_of $sid] error op setVideoDevice reason "no camera could be opened" fatal 0
            lappend r [list [gc_video_muted $sids] [dict get [gc_row] camera]]
        }
        ::tacky::media open mock
        list $devices $r [dict get [gc_row] screen]
    } -result {{{-id screen} {-id screen} {-id {}} {-id {}}} {{{1 0} 1} {{1 1} 0}} 0}

test groupcall-camera-off-ends-the-share {our video off while the call shares the screen: every leg goes back to the camera's device with its video never on again, the state's screen off} \
    {*}$groupcall_env -body {
        gc_native_screen
        set sids [gc_two_video_legs]
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        mockmedia::reset
        gc_native_screen
        c.groupcall set_video -jid $ROOM -on 0
        set r [list [lmap x [mockmedia::calls SetVideoDevice] { lrange $x 1 end }] \
            [lsort -unique [lmap x [mockmedia::calls SetVideoEnabled] { lrange $x 1 end }]] \
            [gc_video_muted $sids] [dict get [gc_row] screen] [dict get [gc_row] camera] \
            [dict get [lindex [gc_screen_events] end] -enabled]]
        ::tacky::media open mock
        set r
    } -result {{{-id {}} {-id {}}} {{-on 0}} {1 1} 0 0 0}

# -- The screen beside the camera, leg by leg (issue #101; calls.tcl, "Two
#    videos") -----------------------------------------------------------------

# The mock as webrtc is where it captures a screen.
proc gc2_native {} {
    ::tacky::media register webrtc ::mockmedia::Op
    mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 autoAnswer 0 multiReceive 1 \
        recvonlyOffer 1 sendonly 1 screenCapture 1 screenTrack 1 twoVideos 1 sdpSanitize 0]
    ::tacky::media open webrtc
}

# $jid's answer to our disco#info: it takes two videos, or one.
proc gc2_answers {jid how} {
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq" || [xsearch $w -get @to] ne $jid
                || [xsearch $w query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        c.conn feed [j iq -type result -from $jid -to user@test.example.com -id [xsearch $w -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:jingle:1
                if {$how eq "two"} { j feature -var https://ns.another.im/jingle/two-videos/0 }
            }
        }]
        return 1
    }
    return 0
}

# The leg $sid to $jid accepted, video too, and connected.
proc gc2_up {sid jid} {
    mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp_video] offer
    set mid [xsearch [::jinglesdp::from_sdp [gc_offer_sdp_video]] content -gather @name]
    c.conn feed [j iq -type set -from $jid -to user@test.example.com -id sa-$sid {
        j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid {
            foreach name $mid media {audio video} {
                j content -creator initiator -name $name -senders both {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media $media {
                        if {$media eq "audio"} {
                            j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                        } else {
                            j payload-type -id 96 -name VP8 -clockrate 90000
                        }
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body CC:DD
                    }
                }
            }
        }
    }]
    c.calls AttachVideoSender $sid video
    mockmedia::drive connectionState [gc_pc_of $sid] connected
}

# In the room's call with video, a leg each to Bob, who takes two videos, and
# Carol, who takes one.
proc gc2_legs {} {
    gc2_native
    gc_room [gc_presence bob -jid $::BOB -contents [list audio [list $::OPUS_111] video [list $::VP8_96]]] \
        [gc_presence carol -jid $::CAROL -contents [list audio [list $::OPUS_111] video [list $::VP8_96]]]
    c.groupcall join -allow_clear 1 -jid $::ROOM -video 1
    gc_echo_preparing
    gc_answer_services
    set sids [list [gc_sid_of bob] [gc_sid_of carol]]
    gc2_answers $::BOB two
    gc2_answers $::CAROL one
    foreach sid $sids jid [list $::BOB $::CAROL] { gc2_up $sid $jid }
    c.conn clear
    set ::_emitted {}
    return $sids
}

# What the media backend was asked of $sid's pc since $from, name and args.
proc gc2_asked {sid ops} {
    set out {}
    foreach op $ops {
        foreach c [mockmedia::calls $op] {
            if {[lindex $c 0] eq [gc_pc_of $sid]} {
                lappend out [regsub -all {screen-[a-z]\d+} [list $op {*}[lrange $c 1 end]] SCREEN]
            }
        }
    }
    return $out
}
proc gc2_shares {} {
    set out {}
    foreach row [c.calls list] { lappend out [dict get $row screen] }
    return $out
}

test groupcall-two-videos-each-leg-decides {our screen shared in a Muji call: beside the camera on the leg whose participant takes two videos, in its place on the other; the end gives each back what it had} \
    {*}$groupcall_env -body {
        lassign [gc2_legs] bob carol
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set out {}
        foreach sid [list $bob $carol] {
            lappend out [lrange [gc2_asked $sid {AddTrack SetVideoDevice}] 2 end]
        }
        c.groupcall set_screen_share -jid $ROOM -enabled 0
        foreach sid [list $bob $carol] {
            lappend out [lrange [gc2_asked $sid {RemoveTrack SetVideoDevice}] end end]
        }
        ::tacky::media open mock
        lappend out [gc_video_muted [list $bob $carol]] [lmap e [gc_screen_events] { dict get $e -enabled }]
    } -result {{{AddTrack SCREEN -kind video -direction sendonly -source screen}} {{SetVideoDevice -id screen}} {{RemoveTrack SCREEN}} {{SetVideoDevice -id {}}} {0 0} {1 0}}

test groupcall-two-videos-the-camera-alone {the camera off and on during the share: the share goes on on both legs, the camera is turned where it has a video of its own, and the other leg gets it as last set when the share ends} \
    {*}$groupcall_env -body {
        lassign [gc2_legs] bob carol
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        c.groupcall set_video -jid $ROOM -on 0
        set out [list [gc_video_muted [list $bob $carol]] [gc2_shares] [dict get [gc_row] screen] [dict get [gc_row] camera]]
        c.groupcall set_screen_share -jid $ROOM -enabled 0
        lappend out [gc_video_muted [list $bob $carol]] [gc2_shares]
        ::tacky::media open mock
        set out
    } -result {{1 0} {1 1} 1 0 {1 1} {0 0}}

test groupcall-two-videos-a-newcomer {a participant who joins while we share: nothing is shared with them until they said what they take, then the screen beside our camera, or in its place} \
    {*}$groupcall_env -body {
        set out {}
        foreach how {two one} {
            gc2_native
            mockmedia::reset
            gc2_native
            gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
            c.groupcall join -allow_clear 1 -jid $ROOM -video 1
            gc_echo_preparing
            c.groupcall set_screen_share -jid $ROOM -enabled 1
            gc_answer_services
            set sid [gc_sid_of bob]
            gc2_up $sid $BOB
            set before [gc2_asked $sid {AddTrack SetVideoDevice}]
            gc2_answers $BOB $how
            lappend out [lmap x $before { lindex $x 1 }] [lrange [gc2_asked $sid {AddTrack SetVideoDevice}] [llength $before] end]
            c.groupcall leave -jid $ROOM
            c.conn clear
        }
        ::tacky::media open mock
        set out
    } -result {{audio video} {{AddTrack SCREEN -kind video -direction sendonly -source screen}} {audio video} {{SetVideoDevice -id screen}}}

test groupcall-two-videos-no-answer {a participant whose client never says what it takes gets the screen in the camera's place after TWO_WAIT_MS} \
    {*}$groupcall_env -body {
        set ::tacky_calls::TWO_WAIT_MS 20
        try {
            gc2_native
            gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
            c.groupcall join -allow_clear 1 -jid $ROOM -video 1
            gc_echo_preparing
            c.groupcall set_screen_share -jid $ROOM -enabled 1
            gc_answer_services
            set sid [gc_sid_of bob]
            gc2_up $sid $BOB
            set before [gc2_asked $sid SetVideoDevice]
            after 50 {set ::gc2_t 1}; vwait ::gc2_t
            set after [gc2_asked $sid SetVideoDevice]
        } finally { set ::tacky_calls::TWO_WAIT_MS 3000 }
        ::tacky::media open mock
        list $before $after
    } -result {{} {{SetVideoDevice -id screen}}}

test groupcall-two-videos-refused-by-one {a participant who said two and turns the screen away gets it in the camera's place; the call's share goes on} \
    {*}$groupcall_env -body {
        lassign [gc2_legs] bob carol
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set track [lindex [lsearch -inline -index 0 [lmap c [mockmedia::calls AddTrack] {
            if {[lindex $c 0] ne [gc_pc_of $bob] || ![string match screen-* [lindex $c 1]]} continue
            list [lindex $c 1]
        }] *] 0]
        mockmedia::drive localDescription [gc_pc_of $bob] "[gc_offer_sdp_video]m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:s\r\na=sendonly\r\na=msid:tacky $track\r\n" offer
        c.conn feed [j iq -type set -from $BOB -to user@test.example.com -id cr1 {
            j jingle -ns urn:xmpp:jingle:1 -action content-reject -sid $bob {
                j content -creator initiator -name s
                j reason { j failed-application }
            }
        }]
        set out [list [lrange [gc2_asked $bob {RemoveTrack SetVideoDevice}] end-1 end] [gc2_shares] \
            [dict get [gc_row] screen] [lmap e [gc_screen_events] { dict get $e -enabled }]]
        ::tacky::media open mock
        set out
    } -result {{{RemoveTrack SCREEN} {SetVideoDevice -id screen}} {1 1} 1 1}

test groupcall-two-videos-their-screen {a participant's screen beside their camera is their row's `screen`, their camera's stream as it was; gone with its end; our own self-view of the screen is the state's screen_preview} \
    {*}$groupcall_env -body {
        lassign [gc2_legs] bob carol
        c emit calls <VideoTrack> -sid $bob -mid video -direction incoming -name /f/bob
        c emit calls <ScreenShare> -sid $bob -jid [jid bare $BOB] -enabled 1 -mid s1 -name /f/bob-screen
        set out {}
        foreach p [dict get [gc_row] participants] {
            if {[dict get $p nick] eq "bob"} { lappend out [dict get $p stream] [dict get $p screen] }
        }
        c emit calls <ScreenShare> -sid $bob -jid [jid bare $BOB] -enabled 0 -mid s1
        foreach p [dict get [gc_row] participants] {
            if {[dict get $p nick] eq "bob"} { lappend out [dict get $p stream] [dict getdef $p screen -] }
        }
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set track [lindex [mockmedia::calls AddTrack] end 1]
        ::tacky::media::emit [gc_pc_of $bob] videoChannel track $track direction preview mid video \
            channel {kind stream name /f/our-screen}
        lappend out [dict get [gc_row] screen_preview]
        ::tacky::media open mock
        set out
    } -result {/f/bob /f/bob-screen /f/bob - {name /f/our-screen}}
test groupcall-camera-off-ends-the-share-before-a-newcomer {our video off while the call shares the screen and nobody carries it yet, alone in the call or with a leg still coming up (issue #139): the share is over, and whoever comes gets no screen} \
    {*}$groupcall_env -body {
        gc_native_screen
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        c.groupcall set_video -jid $ROOM -on 0
        set told [list [dict get [gc_row] screen] [lmap e [gc_screen_events] { dict get $e -enabled }]]
        gc_answer_services
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp_video] offer
        c.conn clear
        c emit calls <Active> -sid $sid
        set r [list $told [lsearch -all -inline [mockmedia::calls SetVideoDevice] *screen*] \
            [lsearch -all -inline [mockmedia::calls AttachVideoSender] *screen*] \
            [gc_categories_written] [gc_video_muted [list $sid]]]
        ::tacky::media open mock
        set r
    } -result {{0 {1 0}} {} {} {} 1}

test groupcall-share-ended-leaves-the-camera-off {the share ended in a call whose camera was never on, joined with sound alone or with the camera turned off before it: no leg's video comes on and no camera is asked for with it on (issue #139)} \
    {*}$groupcall_env -body {
        gc_native_screen
        set out {}
        foreach video {1 0} {
            if {$video} {
                set sids [gc_two_video_legs]
                c.groupcall set_video -jid $ROOM -on 0
            } else {
                c.groupcall leave -jid $ROOM
                set ::_emitted {}
                c.conn clear
                c.groupcall join -allow_clear 1 -jid $ROOM -video 0
                gc_echo_preparing
                gc_answer_services
                set sids [list [gc_sid_of bob] [gc_sid_of carol]]
                foreach sid $sids { mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer }
            }
            c.groupcall set_screen_share -jid $ROOM -enabled 1
            mockmedia::reset
            gc_native_screen
            c.groupcall set_screen_share -jid $ROOM -enabled 0
            lappend out [lsearch -all -inline [mockmedia::calls SetVideoEnabled] *-on\ 1*] \
                [mockmedia::calls AttachVideoSender] [dict get [gc_row] camera] [dict get [gc_row] screen]
        }
        ::tacky::media open mock
        set out
    } -result {{} {} 0 0 {} {} 0 0}

test groupcall-set-screen-share-outside-a-call-is-an-error {set_screen_share on a room whose call we are not in is an error, nothing sent} \
    {*}$groupcall_env -body {
        set bad [catch {c.groupcall set_screen_share -jid other@muc.example.com -enabled 1} err]
        list $bad $err [gc_categories_written]
    } -result {1 {set_screen_share: not in a call in other@muc.example.com} {}}

test groupcall-set-screen-share-a-later-leg-is-shared {shared before a participant's leg could carry it: the leg is marked a screen once it is active} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c.groupcall set_screen_share -jid $ROOM -enabled 1
        set before [gc_categories_written]
        gc_answer_services
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp_video] offer
        c.conn clear
        c emit calls <Active> -sid $sid
        list $before [expr {[gc_categories_written] eq [list [list $sid slides]]}]
    } -result {{} 1}

test groupcall-peer-screen-share-is-told-with-their-nick {a participant marking their leg's video a screen is the call's <ScreenShare> with their nick, peer and leg} \
    {*}$groupcall_env -body {
        set sids [gc_two_video_legs]
        set sid [lindex $sids 0]
        set ::_emitted {}
        c emit calls <ScreenShare> -sid $sid -jid $BOB -enabled 1
        set e [lindex [gc_screen_events] 0]
        list [dict get $e -nick] [dict get $e -peer] [expr {[dict get $e -sid] eq $sid}] \
            [dict get $e -self] [dict get $e -enabled] [dict get $e -jid]
    } -result [list bob [jid bare $BOB] 1 0 1 $ROOM]

test groupcall-set-mute-a-later-leg-starts-muted {muted before a leg's session is on the wire: the leg starts silent, nothing said yet, and its participant is told as it goes active} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c.groupcall set_mute -jid $ROOM -enabled 1
        set before [list [gc_audio_muted [list $sid]] [gc_mutes_written]]
        gc_answer_services
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        c.conn clear
        c emit calls <Active> -sid $sid
        list $before [gc_audio_muted [list $sid]] [lmap m [gc_mutes_written] { lrange $m 1 2 }]
    } -result {{1 {}} 1 {{mute audio}}}

test groupcall-camera-off-a-later-leg-starts-off {the camera turned off: a participant who announces after gets a leg of ours with the camera muted, told as it goes active (the audit of 2026-12-07, H2: it went out live)} \
    {*}$groupcall_env -body {
        gc_room [gc_presence carol -jid $CAROL -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.groupcall set_video -jid $ROOM -on 0
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        set carol [gc_sid_of carol]
        set early [gc_video_muted [list $carol]]
        gc_answer_services
        mockmedia::drive localDescription [gc_pc_of $carol] [gc_offer_sdp_video] offer
        c.conn clear
        c emit calls <Active> -sid $carol
        set told [lmap m [gc_mutes_written] { lrange $m 1 2 }]
        c.groupcall set_video -jid $ROOM -on 1
        list [expr {$carol ne ""}] $early $told [gc_video_muted [list $carol]]
    } -result {1 1 {{mute video}} 0}

test groupcall-camera-off-a-newcomers-leg-starts-off {the camera turned off and the microphone muted: the leg a newcomer opens to us starts with both muted} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.groupcall set_video -jid $ROOM -on 0
        c.groupcall set_mute -jid $ROOM -enabled 1
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        set early [list [gc_video_muted bob-sid] [gc_audio_muted bob-sid]]
        c.groupcall set_video -jid $ROOM -on 1
        list [xsearch [gc_written_id si1] -get @type] $early [gc_video_muted bob-sid]
    } -result {result {1 1} 0}

test groupcall-hidden-jid-warns {a room hiding a participant's JID gets a warning, not a leg} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        list [gc_event_names] [llength [c.calls list]] \
            [dict get [lindex [c.groupcall participants -jid $ROOM] 0] state]
    } -result {{<Changed> <Joined> <Warning> <Changed>} 0 expected}

# -- Waiting on preparing peers ------------------------------------------------

test groupcall-waits-for-preparing-peer {a peer still preparing holds our announcement} \
    {*}$groupcall_env -body {
        gc_room [gc_presence carol -jid $CAROL -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set before [gc_event_names]
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        list $before [gc_event_names] [expr {[gc_sid_of carol] ne ""}]
    } -result {<Changed> {<Changed> <Changed> <Joined> <PeerJoined> <Changed>} 1}

test groupcall-preparing-wait-is-bounded {a peer stuck preparing is waited out} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::PREPARE_TIMEOUT_MS 50
        gc_room [gc_presence carol -jid $CAROL -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set flag [testwait::Flag]
        after 200 [list set $flag 1]
        testwait::Block $flag 2000 "prepare timeout"
        list [gc_event_names] [llength [c.calls list]]
    } -result {{<Changed> <Joined> <Changed>} 0}

# -- Peers arriving after us ---------------------------------------------------

test groupcall-late-peer-calls-us {a peer announcing after us is let in when they initiate} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        set before [llength [c.calls list]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        set ack [gc_written_id si1]
        gc_answer_extdisco
        list $before [xsearch $ack -get @type] [xsearch $ack -get @id] \
            [gc_sid_of bob] [dict get [lindex [c.calls list] 0] group] \
            [expr {[gc_pc_of bob-sid] ne ""}]
    } -result [list 0 result si1 bob-sid $ROOM 1]

test groupcall-late-peer-video-follows-ours {an inbound leg sends video only if we joined with it} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        dict get [lindex [c.calls list] 0] video_local
    } -result 1

# -- The mesh's size (since 1.3.0-rc9) ----------------------------------------

proc gc_warning_codes {} {
    lmap e [gc_events] {
        if {[lindex $e 0] ne "<Warning>"} continue
        dict getdef [lrange $e 1 end] -code ""
    }
}

test groupcall-large-call-warns-once {a call grown to LARGE_AUDIO people, us counted, says call-large once per join} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::LARGE_AUDIO 3
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res \
            -contents [list audio [list $OPUS_111]]]
        set two [gc_warning_codes]
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        set three [gc_warning_codes]
        c.conn feed [gc_presence dave -jid dave@example.com/x -contents [list audio [list $OPUS_111]]]
        list $two $three [gc_warning_codes]
    } -result {{} call-large call-large}

test groupcall-large-call-with-video-warns-sooner {with our video the warning comes at LARGE_VIDEO} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::LARGE_VIDEO 2
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res \
            -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        gc_warning_codes
    } -result call-large

test groupcall-full-call-gives-up {joining a call that already holds MAX_PARTICIPANTS people: the join gives up, <Left> says the call is full, our <muji/> taken back, no leg dialled} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::MAX_PARTICIPANTS 2
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set left [lmap e [gc_events] {
            if {[lindex $e 0] ne "<Left>"} continue; dict get [lrange $e 1 end] -reason }]
        list $left [gc_muji_written] [llength [c.calls list]] [c.groupcall in_call -jid $ROOM]
    } -result {{{the call is full}} {} 0 0}

test groupcall-full-call-refuses-one-more-leg {in a full call a newcomer's session-initiate is refused, the legs we hold go on} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::MAX_PARTICIPANTS 2
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        set bob [xsearch [gc_written_id si1] -get @type]
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate carol-sid $CAROL $ROOM si2]
        list $bob [gc_error_condition [gc_written_id si2]] \
            [lmap r [c.calls list] { dict get $r sid }]
    } -result {result item-not-found bob-sid}

# Its presence may only be late (see the held initiates below), so the
# answer waits HOLD_MS for it.
test groupcall-unknown-initiator-refused {a muji session-initiate from someone who never announces is not found} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::HOLD_MS 30
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_session_initiate x-sid $CAROL $ROOM]
        set held [gc_written_id si1]
        gc_wait 80
        list $held [gc_error_condition [gc_written_id si1]] \
            [llength [c.calls list]]
    } -result {{} item-not-found 0}

test groupcall-initiate-for-room-not-joined-refused {a muji session-initiate for a call we are not in is not found} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate x-sid $BOB $ROOM]
        gc_error_condition [gc_written_id si1]
    } -result item-not-found

test groupcall-one-leg-per-peer {a second session-initiate from a connected peer is refused} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        gc_answer_extdisco
        mockmedia::drive connectionState [gc_pc_of bob-sid] connected
        c.conn clear
        c.conn feed [gc_session_initiate bob-sid2 $BOB $ROOM]
        list [gc_error_condition [gc_written_id si1]] \
            [llength [c.calls list]]
    } -result {item-not-found 1}

test groupcall-preparing-peer-cannot-initiate {a peer that has not announced contents is refused} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set ::tacky_groupcall::HOLD_MS 30
        c.conn feed [gc_presence bob -jid $BOB -preparing 1]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        gc_wait 80
        gc_error_condition [gc_written_id si1]
    } -result item-not-found

# -- Peers leaving --------------------------------------------------------------

test groupcall-peer-drops-muji {a peer clearing <muji> has its leg hung up} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c.conn clear
        c.conn feed [gc_presence bob -jid $BOB]
        lassign [gc_jingle_written] to jingle
        string map [list $sid SID] [list $to [xsearch $jingle -get @action] \
            [llength [c.calls list]] \
            [lsearch -inline [gc_events] {<PeerLeft>*}] \
            [c.groupcall status -jid $ROOM]]
    } -result [list $BOB session-terminate 0 \
        [list <PeerLeft> -jid $ROOM -nick bob -peer $BOB -sid SID -reason "left the call"] \
        {active 0 joined 1 count 0 mode mesh}]

test groupcall-peer-leaves-room {a peer leaving the room has its leg hung up} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -type unavailable]
        list [llength [c.calls list]] \
            [llength [lsearch -all -inline [gc_events] {<PeerLeft>*}]]
    } -result {0 1}

test groupcall-leg-ending-reports-peer {a leg the peer terminated is reported left, and the participant stays} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c.conn feed [j iq -type set -from $BOB -to user@test.example.com/res -id t1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
                j reason { j success }
            }
        }]
        string map [list $sid SID] [list [lsearch -inline [gc_events] {<PeerLeft>*}] \
            [dict get [lindex [c.groupcall participants -jid $ROOM] 0] state]]
    } -result [list [list <PeerLeft> -jid $ROOM -nick bob -peer $BOB -sid SID -reason "session ended"] expected]

test groupcall-refused-initiate-warns {a peer refusing our session is reported, with the likely cause} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        gc_answer_extdisco
        mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        set id ""
        foreach w [c.conn get_written] {
            if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq "session-initiate"} {
                set id [xsearch $w -get @id]
            }
        }
        # What a peer that does not see us in the call answers.
        c.conn feed [j iq -type error -from $BOB -to user@test.example.com/res -id $id {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        string map [list $sid SID] [list \
            [lsearch -inline [gc_events] {<PeerLeft>*}] \
            [lsearch -inline [gc_events] {<Warning>*}] \
            [dict get [c.groupcall status -jid $ROOM] joined]]
    } -result [list \
        [list <PeerLeft> -jid $ROOM -nick bob -peer $BOB -sid SID -reason "session-initiate rejected: item-not-found"] \
        [list <Warning> -jid $ROOM -reason "bob does not see you in the call; is another device of yours in this room as me?"] \
        1]

test groupcall-a-lost-tie-break-warns-of-no-other-device {our session-initiate refused as the loser of two that crossed (conflict), before theirs is here: no <Warning> of another device, and theirs is taken} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_answer_extdisco
        mockmedia::drive localDescription [gc_pc_of [gc_sid_of bob]] [gc_offer_sdp] offer
        foreach w [c.conn get_written] {
            if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq "session-initiate"} {
                set id [xsearch $w -get @id]
            }
        }
        c.conn feed [j iq -type error -from $BOB -to user@test.example.com/res -id $id {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j tie-break -ns urn:xmpp:jingle:errors:1
            }
        }]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        list [llength [lsearch -all [gc_events] {<Warning>*does not see you*}]] [lmap row [c.calls list] { dict get $row sid }]
    } -result {0 bob-sid}

# -- Leaving ---------------------------------------------------------------------

test groupcall-leave {leave clears our presence before hanging up, and reports it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn clear
        c.groupcall leave -jid $ROOM
        set tags {}
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "presence"} {
                lappend tags [expr {[xsearch $w muji -get node] eq "" ? "presence-clear" : "presence-muji"}]
            } elseif {[xsearch $w jingle -get node] ne ""} {
                lappend tags [xsearch $w jingle -get @action]
            }
        }
        list $tags [lindex [gc_event_names] end] [llength [c.calls list]] \
            [c.groupcall list]
    } -result {{presence-clear session-terminate} <Left> 0 {}}

test groupcall-a-muji-call-holds-the-session-active {from the join to the leave the session says active (XEP-0352, client HoldActive) whatever the host said, and the host's inactive is said again once out; a join that ends by failure lets go too} \
    {*}$groupcall_env -body {
        c set_active 0
        set r [list [c.conn get_active]]
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        lappend r [c.conn get_active] [c active]
        gc_echo_preparing
        c.groupcall leave -jid $ROOM
        lappend r [c.conn get_active]
        mockmedia::fail PayloadTypes "no payload types"
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        lappend r [c.conn get_active] [expr {"<Left>" in [gc_event_names]}]
        c set_active 1
        set r
    } -result {0 1 0 0 0 1}

test groupcall-own-clear-echo-leaves {our muji-less echo from another device of ours ends the call} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        list [lindex [gc_event_names] end-1] [c.groupcall list]
    } -result {<Left> {}}

test groupcall-room-left-ends-call {being put out of the room ends the call} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res -type unavailable]
        list [expr {"<Left>" in [gc_event_names]}] [llength [c.calls list]] \
            [c.groupcall status -jid $ROOM]
    } -result {1 0 {active 0 joined 0 count 0 mode mesh}}

test groupcall-backend-failure-leaves {a backend that cannot name its payload types ends the join} \
    {*}$groupcall_env -body {
        gc_room
        mockmedia::fail PayloadTypes "no payload types"
        c.groupcall join -allow_clear 1 -jid $ROOM
        c.conn clear
        gc_echo_preparing
        list [gc_muji_written] [lsearch -inline [gc_events] {<Left>*}] \
            [c.groupcall status -jid $ROOM]
    } -result [list {} \
        [list <Left> -jid $ROOM -reason "media backend failed: no payload types" -chat $ROOM] \
        {active 0 joined 0 count 0 mode mesh}]

test groupcall-shared-nick-gives-up {another session of ours holding the nick ends the join} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        c.conn clear
        # The room shows our other device's presence under the nick.
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/phone]
        list [gc_muji_written] [lindex [lsearch -inline [gc_events] {<Left>*}] 0] \
            [string match "*user@test.example.com/phone*" \
                [dict get [lrange [lsearch -inline [gc_events] {<Left>*}] 1 end] -reason]] \
            [c.groupcall status -jid $ROOM]
    } -result {{} <Left> 1 {active 0 joined 0 count 0 mode mesh}}

test groupcall-echo-timeout-gives-up {a <preparing/> the room never echoes ends the join} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::ECHO_TIMEOUT_MS 50
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        after 100 { set ::_waited 1 }
        vwait ::_waited
        list [lsearch -inline [gc_events] {<Left>*}] [c.groupcall status -jid $ROOM]
    } -result [list [list <Left> -jid $ROOM -reason "the room never showed our call presence" -chat $ROOM] \
        {active 0 joined 0 count 0 mode mesh}]

test groupcall-echo-arrives-in-time {the echo timer does not fire once the room has echoed} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::ECHO_TIMEOUT_MS 50
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        after 100 { set ::_waited 1 }
        vwait ::_waited
        list [expr {"<Left>" in [gc_event_names]}] [c.groupcall status -jid $ROOM]
    } -result {0 {active 0 joined 1 count 0 mode mesh}}

test groupcall-fresh-stream-ends-call {a reconnect that could not resume ends the call we were in} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c bus publish <Ready>
        list [lsearch -inline [gc_events] {<Left>*}] [c.groupcall list] \
            [dict get [c.groupcall status -jid $ROOM] joined]
    } -result [list [list <Left> -jid $ROOM -reason disconnected -chat $ROOM] {} 0]

test groupcall-disconnect-while-preparing {losing the stream mid-join reports the join over} \
    {*}$groupcall_env -body {
        gc_room [gc_presence carol -jid $CAROL -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c bus publish <Disconnect>
        list [lsearch -inline [gc_events] {<Left>*}] [c.groupcall list]
    } -result [list [list <Left> -jid $ROOM -reason disconnected] {}]

# -- Hosted calls: a room of their own ----------------------------------------------

test groupcall-start-hosted {start makes a room of the call's own, lets the chat in, and invites it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        set call [gc_start_hosted]
        # What was submitted to configure the room.
        set submitted {}
        foreach w [gc_written_to $call] {
            xsearch $w query x -ns jabber:x:data field -script f {
                dict set submitted [xsearch $f -get @var] [xsearch $f value -get body]
            }
        }
        set affil ""
        foreach w [gc_written_to $call] {
            set item [xsearch $w query -ns http://jabber.org/protocol/muc#admin item -get node]
            if {$item ne ""} { lappend affil [xsearch $item -get @jid] [xsearch $item -get @affiliation] }
        }
        lassign [gc_invite_sent $ROOM invite] type id invite
        list [jid domain $call] [c muc IsHidden $call] \
            [dict get $submitted muc#roomconfig_membersonly] \
            [dict get $submitted muc#roomconfig_whois] \
            $affil $type [regexp {^[0-9a-f]{32}$} $id] \
            [expr {[xsearch $invite muji -ns $NS_MUJI -get @room] eq $call}] \
            [xsearch $invite -get @multi] \
            [expr {[xsearch [gc_muji_written] preparing -get node] ne ""}] \
            [string map [list $call CALL] [lsearch -inline [gc_events] {<Started>*}]]
    } -result [list muc.example.com 1 1 anyone {bob@example.com admin} groupchat 1 1 true 1 \
        [list <Started> -jid CALL -chat $ROOM]]

test groupcall-start-falls-back-to-own-service {a chat service that will not have us: our server's} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall start -allow_clear 1 -chat $ROOM
        set first [jid bare [gc_last_join]]
        c.conn feed [j presence -type error -from [gc_last_join] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set items [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $items -get @id] -from test.example.com {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid conference.test.example.com
            }
        }]
        set info [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $info -get @id] -from conference.test.example.com {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
            }
        }]
        list [jid domain $first] [jid domain [gc_last_join]]
    } -result {muc.example.com conference.test.example.com}

test groupcall-start-fails-without-service {no room anywhere: <StartFailed>, nothing left behind} \
    {*}$groupcall_env -body {
        c.groupcall start -allow_clear 1 -chat bob@example.com
        set items [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $items -get @id] -from test.example.com {
            j query -ns http://jabber.org/protocol/disco#items {}
        }]
        list [lsearch -inline [gc_events] {<StartFailed>*}] [c.groupcall list]
    } -result [list [list <StartFailed> -chat bob@example.com \
        -reason "no group chat service to hold the call"] {}]

test groupcall-start-offline {starting a call with no session up fails the request, saying so, and no <StartFailed> follows} \
    {*}$groupcall_env -body {
        c iq live 0
        c.conn clear
        set code [catch {c.groupcall start -allow_clear 1 -chat bob@example.com} why]
        update
        list $code $why [lsearch -inline [gc_events] {<StartFailed>*}] [llength [c.conn get_written]]
    } -result [list 1 "not connected" {} 0]

test groupcall-start-offline-answers-the-token {a host's request with a token hears the failure as its error reply} \
    {*}$groupcall_env -body {
        c iq live 0
        set ::_reply {}
        c.groupcall start -allow_clear 1 -chat bob@example.com \
            -command {apply {{r} { lappend ::_reply [list ok $r] }}} \
            -onerror {apply {{e} { lappend ::_reply [list error $e] }}}
        update
        list $::_reply [lsearch -inline [gc_events] {<StartFailed>*}]
    } -result {{{error {not connected}}} {}}

test groupcall-hosted-join-offline {joining a hosted call with no session up ends the join, saying so} \
    {*}$groupcall_env -body {
        c iq live 0
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat bob@example.com
        update
        list [lsearch -inline [gc_events] {<Left>*}] [c.groupcall list]
    } -result [list [list <Left> -jid call@muc.example.com -reason "not connected" \
        -chat bob@example.com] {}]

test groupcall-hosted-join {joining a hosted call: hidden, a nick of our own, and the chat told} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat $ROOM?join -id inv42
        set to [gc_last_join]
        c.conn feed [gc_presence [jid resource $to] -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res]
        lassign [gc_invite_sent $ROOM accept] type id
        list [c muc IsHidden call@muc.example.com] $type $id \
            [expr {[xsearch [gc_muji_written] preparing -get node] ne ""}]
    } -result {1 groupchat inv42 1}

test groupcall-hosted-join-not-member {a hosted call we are not let into ends the join, saying why} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com
        c.conn feed [j presence -type error -from [gc_last_join] {
            j error -type auth { j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [lsearch -inline [gc_events] {<Left>*}] [c.groupcall list]
    } -result [list [list <Left> -jid call@muc.example.com \
        -reason "you are not on this call's guest list"] {}]

test groupcall-hosted-join-superseded-is-no-end \
    {a hosted call's join told that a later join of its room stands does not end the call that is being joined} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com
        c.groupcall OnHostedJoined call@muc.example.com 0 {error superseded}
        set to [gc_last_join]
        c.conn feed [gc_presence [jid resource $to] -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res]
        list [lsearch -inline [gc_events] {<Left>*}] [c muc IsHidden call@muc.example.com] \
            [expr {[xsearch [gc_muji_written] preparing -get node] ne ""}]
    } -result {{} 1 1}

test groupcall-hosted-join-refused-feature-not-implemented {a call room whose service refuses the MUC join (feature-not-implemented, as a MUX voice channel's): the join ends with <Left> and <StartFailed>, saying why} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat bob@example.com
        c.conn feed [j presence -type error -from [gc_last_join] {
            j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list [lsearch -all -inline [gc_events] {<Left>*}] [lsearch -all -inline [gc_events] {<StartFailed>*}] \
            [c.groupcall list]
    } -result [list [list [list <Left> -jid call@muc.example.com \
        -reason "cannot enter the call: feature-not-implemented" -chat bob@example.com]] \
        [list [list <StartFailed> -chat bob@example.com \
        -reason "cannot enter the call: feature-not-implemented"]] {}]

test groupcall-hosted-join-ended {a call whose room is gone: the fresh room is left, the call has ended} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com
        set to [gc_last_join]
        c.conn feed [gc_presence [jid resource $to] -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
        set last [lindex [gc_written_to call@muc.example.com] end]
        list [xsearch $last -get @type] [lsearch -inline [gc_events] {<Left>*}]
    } -result [list unavailable [list <Left> -jid call@muc.example.com -reason "the call has ended"]]

test groupcall-hosted-leave-alone-retracts {leaving a call of ours nobody came to takes the invite back} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_start_hosted]
        lassign [gc_invite_sent $ROOM invite] - id
        c.groupcall leave -jid $call
        lassign [gc_invite_sent $ROOM retract] type rid
        set last [lindex [gc_written_to $call] end]
        list $type [expr {$rid eq $id}] [xsearch $last -get @type] [c.groupcall list]
    } -result {groupchat 1 unavailable {}}

test groupcall-hosted-leave-after-company {leaving once someone came says left, not retract} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat $ROOM -id inv42
        set nick [jid resource [gc_last_join]]
        c.conn feed [gc_presence bob -room call@muc.example.com -jid $BOB \
            -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_presence $nick -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res]
        c.conn feed [gc_presence $nick -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res -preparing 1]
        c.groupcall leave -jid call@muc.example.com
        list [lindex [gc_invite_sent $ROOM left] 1] [gc_invite_sent $ROOM retract]
    } -result {inv42 {}}

test groupcall-hosted-admits-late-arrival {someone entering the chat mid-call is let into its room, as an admin who can let others in} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_start_hosted]
        c.conn feed [gc_presence carol -jid $CAROL]
        set affil ""
        foreach w [gc_written_to $call] {
            set item [xsearch $w query -ns http://jabber.org/protocol/muc#admin item -get node]
            if {$item ne ""} {
                lappend affil [xsearch $item -get @affiliation] [xsearch $item -get @jid]
            }
        }
        set affil
    } -result {admin carol@example.com}

# The muc#admin requests of one kind we wrote to $jid: {id affiliation jid}
# of each item, in order.
proc gc_admin_written {jid type} {
    set out {}
    foreach w [gc_written_to $jid] {
        if {[dict get $w tag] ne "iq" || [xsearch $w -get @type] ne $type} continue
        set item [xsearch $w query -ns http://jabber.org/protocol/muc#admin item -get node]
        if {$item eq ""} continue
        lappend out [list [xsearch $w -get @id] [xsearch $item -get @affiliation] \
            [xsearch $item -get @jid]]
    }
    return $out
}

test groupcall-hosted-admits-chat-members {the chat's member list, once it comes, is let into the call's room; a member the room refuses is forgotten, so their next entry asks again} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        set call [gc_start_hosted]
        # The chat's three affiliation lists were asked for; the member one
        # names dave, who is not in the room right now.
        foreach req [gc_admin_written $ROOM get] {
            lassign $req id affil
            c.conn feed [j iq -type result -id $id -from $ROOM {
                j query -ns http://jabber.org/protocol/muc#admin {
                    if {$affil eq "member"} {
                        j item -affiliation member -jid dave@example.com
                        j item -affiliation member -jid bob@example.com
                    }
                }
            }]
        }
        set admitted [lmap r [gc_admin_written $call set] { lindex $r 2 }]
        # The call's room will not have dave.
        set daveSet [lsearch -inline -index 2 [gc_admin_written $call set] dave@example.com]
        c.conn feed [j iq -type error -id [lindex $daveSet 0] -from $call {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn clear
        c.conn feed [gc_presence dave -jid dave@example.com/laptop]
        list $admitted [lmap r [gc_admin_written $call set] { lrange $r 1 2 }]
    } -result {{bob@example.com dave@example.com} {{admin dave@example.com}}}

# Someone else's hosted call, joined from $ROOM's invite with our affiliation
# there $affil; its starter, alice, and bob are in it, and alice leaves.
proc gc_join_hosted_as {affil} {
    set call call@muc.example.com
    c.groupcall join -allow_clear 1 -jid $call -chat $::ROOM?join -id inv42
    set nick [jid resource [gc_last_join]]
    c.conn feed [gc_presence a1ice -room $call -jid alice@example.com/x \
        -affiliation owner -contents [list audio [list $::OPUS_111]]]
    c.conn feed [gc_presence b0b -room $call -jid $::BOB \
        -affiliation admin -contents [list audio [list $::OPUS_111]]]
    c.conn feed [gc_presence $nick -room $call -self 1 \
        -jid user@test.example.com/res -affiliation $affil]
    c.conn feed [gc_presence a1ice -room $call -jid alice@example.com/x \
        -affiliation owner -type unavailable]
    c.conn clear
    return $call
}

test groupcall-hosted-admin-admits-after-the-starter-left {a participant the starter made an admin lets a late arrival to the chat into the call's room, as a member} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_join_hosted_as admin]
        c.conn feed [gc_presence carol -jid $CAROL]
        list [c.groupcall in_call -jid $call] \
            [lmap r [gc_admin_written $call set] { lrange $r 1 2 }]
    } -result {1 {{member carol@example.com}}}

test groupcall-hosted-member-admits-nobody {a participant that is only a member of the call's room, as a Dino-style call may make us, admits no late arrival} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_join_hosted_as member]
        c.conn feed [gc_presence carol -jid $CAROL]
        list [c.groupcall in_call -jid $call] [gc_admin_written $call set]
    } -result {1 {}}

test groupcall-in-room-shared-nick-any-item {a nick shared with another device is caught whichever item comes first} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        # Our own JID listed first, the other device's second.
        c.conn feed [j presence -from $ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid user@test.example.com/res
                j item -role participant -affiliation member -jid user@test.example.com/phone
                j status -code 110
            }
        }]
        string match "another device of yours (user@test.example.com/phone)*" \
            [dict get [lrange [lsearch -inline [gc_events] {<Left>*}] 1 end] -reason]
    } -result 1

# -- Watching a call we are not in -----------------------------------------------

test groupcall-tracks-call-in-room {a call in progress is seen from the occupants' presences} \
    {*}$groupcall_env -body {
        gc_room
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_presence carol -jid $CAROL -preparing 1]
        list [gc_events] [c.groupcall status -jid $ROOM] \
            [lsort [lmap p [c.groupcall participants -jid $ROOM] {
                list [dict get $p nick] [dict get $p preparing] [dict get $p audio] [dict get $p state]}]]
    } -result [list [list [list <Changed> -jid $ROOM -active 1 -count 1 -joined 0 -chat $ROOM] \
                          [list <Changed> -jid $ROOM -active 1 -count 1 -joined 0 -chat $ROOM]] \
        {active 1 joined 0 count 1 mode mesh} \
        {{bob 0 1 none} {carol 1 0 none}}]

test groupcall-call-ending-in-room {the last participant leaving clears the room's call} \
    {*}$groupcall_env -body {
        gc_room
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_presence bob -jid $BOB]
        list [lindex [gc_events] end] [c.groupcall status -jid $ROOM]
    } -result [list [list <Changed> -jid $ROOM -active 0 -count 0 -joined 0 -chat $ROOM] \
        {active 0 joined 0 count 0 mode mesh}]

# -- Invites (XEP-0482) ------------------------------------------------------------

test groupcall-invite-sends {invite writes a call-invites message naming the room, with the id Dino needs} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        gc_clear_chats
        c.groupcall invite -jid $ROOM -to $BOB
        set m [lindex [c.conn get_written] end]
        set inv [xsearch $m invite -ns urn:xmpp:call-invites:0 -get node]
        list [xsearch $m -get @to] [xsearch $m -get @type] \
            [regexp {^[0-9a-f]{32}$} [xsearch $inv -get @id]] \
            [xsearch $inv -get @video] [xsearch $inv -get @multi] \
            [xsearch $inv muji -ns $NS_MUJI -get @room]
    } -result [list bob@example.com chat 1 true true $ROOM]

# A call invite (XEP-0482) as a stanza: -type chat from a contact, or
# groupchat from a room occupant; -delay stamps it as history, by whom
# gc_delay_from says unless -delay-from names someone else.
proc gc_call_invite {from type args} {
    array set opts [list -room call@muc.example.com -id inv1 -video false -delay "" \
        -delay-from [gc_delay_from $from $type]]
    array set opts $args
    set to user@test.example.com/res
    j message -from $from -to $to -type $type -id m-$opts(-id) {
        j invite -ns urn:xmpp:call-invites:0 -id $opts(-id) -video $opts(-video) -multi true {
            j muji -ns urn:xmpp:jingle:muji:0 -room $opts(-room)
        }
        if {$opts(-delay) ne ""} {
            j delay -ns urn:xmpp:delay -from $opts(-delay-from) -stamp $opts(-delay)
        }
    }
}

# Who stamps a delayed message: the room for its history, our server for
# what it kept while we were offline.
proc gc_delay_from {from type} {
    if {$type eq "groupchat"} { return [jid bare $from] }
    return test.example.com
}

# -delay stamps it, so tests can say which answer happened first.
proc gc_call_answer {from type tag id args} {
    array set opts {-delay ""}
    array set opts $args
    j message -from $from -to user@test.example.com/res -type $type {
        j $tag -ns urn:xmpp:call-invites:0 -id $id
        if {$opts(-delay) ne ""} {
            j delay -ns urn:xmpp:delay -from [gc_delay_from $from $type] -stamp $opts(-delay)
        }
    }
}

# The call rows stored in $chat, oldest first, as {timestamp content}.
proc gc_call_rows {chat} {
    set out {}
    foreach m [dict get [c message messagestore get latest $chat] messages] {
        if {[dict exists $m content] && [dict get $m content type] eq "call_invite"} {
            lappend out [list [dict get $m timestamp] [dict get $m content]]
        }
    }
    return $out
}

proc gc_call_state {chat} {
    dict get [lindex [gc_call_rows $chat] end 1] state
}

test groupcall-invite-stored {a contact's call invite is kept in their chat, pending, and rings} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat -video true]
        lassign [lindex [gc_call_rows bob@example.com] 0] ts content
        set inv [lsearch -inline [gc_events] {<Invited>*}]
        list [dict get $content room] [dict get $content id] [dict get $content inviter] \
            [dict get $content video] [dict get $content state] [dict get $content active] \
            [dict get $content body] \
            [expr {[dict get [lrange $inv 1 end] -timestamp] == $ts}] \
            [dict get [lrange $inv 1 end] -chat] [dict get [lrange $inv 1 end] -jid]
    } -result {call@muc.example.com inv1 bob@example.com 1 pending 0 {Group video call} 1 bob@example.com call@muc.example.com}

test groupcall-invite-own-carbon-no-ring {our own invite, from another device of ours, does not ring} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite user@test.example.com/other chat]
        gc_events
    } -result {}

test groupcall-own-invite-not-in-the-call-is-not-joined {M19: our own invite reads joined only while this device is in the call: one sent by groupcall invite to a call we are not in waits (pending), another device's reads elsewhere} \
    {*}$groupcall_env -body {
        gc_clear_chats
        c.groupcall invite -jid call@muc.example.com -to bob@example.com
        set mine [gc_call_state bob@example.com]
        c.conn feed [gc_call_invite user@test.example.com/other chat -id inv2]
        list $mine [gc_call_state user@test.example.com] [gc_events]
    } -result {pending elsewhere {}}

test groupcall-invite-answers-not-messages {accept, reject, retract and left are not stored as messages} \
    {*}$groupcall_env -body {
        foreach tag {accept reject retract left} {
            c.conn feed [gc_call_answer $BOB chat $tag nosuch]
        }
        list [dict get [c message messagestore get latest bob@example.com] messages] [gc_events]
    } -result {{} {}}

test groupcall-invite-retracted-missed {the inviter taking a pending invite back: a missed call} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat]
        set ::_emitted {}
        c.conn feed [gc_call_answer $BOB chat retract inv1]
        set edited [llength [lsearch -all -index 1 $::_emitted <Edited>]]
        list [gc_call_state bob@example.com] $edited
    } -result {missed 1}

test groupcall-room-invite-dino-shaped {an invite posted to a room: in its chat, with the inviter's real JID} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        lassign [lindex [gc_call_rows $ROOM?join] 0] ts content
        set inv [lrange [lsearch -inline [gc_events] {<Invited>*}] 1 end]
        list [dict get $content inviter] [dict get $content state] \
            [dict get $inv -chat] [dict get $inv -from]
    } -result [list bob@example.com pending $ROOM?join bob@example.com]

test groupcall-room-invite-history-no-ring {an invite the room replays as history is kept but does not ring} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -delay 2026-01-01T10:00:00Z]
        list [llength [gc_call_rows $ROOM?join]] [lsearch -inline [gc_events] {<Invited>*}]
    } -result {1 {}}

# A <delay/> is the sender's to write: only one TrustedStamp believes (the
# room's during its join history, our server's in the offline window) makes
# an invite history, so a sender cannot silence its own ring with one.
test groupcall-invite-with-a-delay-the-sender-wrote-still-rings {an invite stamped by its sender, or by the room after its history, rings} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        set rang {}
        c.conn feed [gc_call_invite $BOB chat -id inv1 -delay 2026-01-01T10:00:00Z \
            -delay-from bob@example.com]
        lappend rang [llength [lsearch -all [gc_events] {<Invited>*}]]
        # Our server's stamp outside the offline window (another sender:
        # the store takes a second same-bodied row from bob for a repeat).
        c.conn feed [gc_call_invite carol@example.com/desk chat -id inv2 \
            -room call2@muc.example.com -delay 2026-01-01T10:00:00Z]
        lappend rang [llength [lsearch -all [gc_events] {<Invited>*}]]
        # The subject ends the room's history; the room's stamp is no
        # longer believed after it.
        c.conn feed [j message -from $ROOM -type groupchat { j subject -body "topic" }]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv3 -room call3@muc.example.com \
            -delay 2026-01-01T10:00:00Z]
        lappend rang [llength [lsearch -all [gc_events] {<Invited>*}]]
    } -result {1 2 3}

test groupcall-room-invite-other-device-accepted {another device of ours accepting in the room: answered elsewhere} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        # Under our nick, from the room: one of ours, not this device.
        c.conn feed [gc_call_answer $ROOM/me groupchat accept inv1]
        gc_call_state $ROOM?join
    } -result elsewhere

test groupcall-join-from-invite {answering the stored invite: its room, the chat told, the row joined} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv9]
        set ts [lindex [gc_call_rows $ROOM?join] 0 0]
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join $ts]
        set to [gc_last_join]
        c.conn feed [gc_presence [jid resource $to] -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res]
        # Our <accept> echoing back is no news about our answer.
        c.conn feed [gc_call_answer $ROOM/me groupchat accept inv9]
        list [jid bare $to] [lindex [gc_invite_sent $ROOM accept] 1] [gc_call_state $ROOM?join]
    } -result {call@muc.example.com inv9 joined}

test groupcall-decline-invite {declining the stored invite: the chat hears reject, the row says declined} \
    {*}$groupcall_env -body {
        gc_clear_chats
        c.conn feed [gc_call_invite $BOB chat -id inv7]
        set ts [lindex [gc_call_rows bob@example.com] 0 0]
        c.groupcall decline -chat bob@example.com -id [row_id_of c bob@example.com $ts]
        list [lrange [gc_invite_sent bob@example.com reject] 0 1] [gc_call_state bob@example.com]
    } -result {{chat inv7} declined}

# A XEP-0482 0.1.0 invite: no id on the <invite/>, only the message's.
proc gc_bare_invite {from type id args} {
    array set opts {-origin "" -sid "" -room call@muc.example.com}
    array set opts $args
    j message -from $from -to user@test.example.com/res -type $type -id $id {
        j invite -ns urn:xmpp:call-invites:0 -video false -multi true {
            j muji -ns urn:xmpp:jingle:muji:0 -room $opts(-room)
        }
        if {$opts(-origin) ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $opts(-origin) }
        if {$opts(-sid) ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by [jid bare $from] -id $opts(-sid) }
    }
}

test groupcall-decline-an-invite-with-no-id-names-its-message {declining an invite with no <invite id/> rejects by the id XEP-0482 0.1.0 §3.1 names: its origin-id, else its id; in a room the room's stanza-id} \
    {*}$groupcall_env -body {
        set out {}
        gc_clear_chats
        c.conn feed [gc_bare_invite $BOB chat m-a -origin o-a]
        c.groupcall decline -chat bob@example.com -id [row_id_of c bob@example.com [lindex [gc_call_rows bob@example.com] end 0]]
        lappend out [lrange [gc_invite_sent bob@example.com reject] 0 1]
        c.conn feed [gc_bare_invite carol@example.com/desk chat m-b]
        c.groupcall decline -chat carol@example.com -id [row_id_of c carol@example.com [lindex [gc_call_rows carol@example.com] end 0]]
        lappend out [lrange [gc_invite_sent carol@example.com reject] 0 1]
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_bare_invite $ROOM/bob groupchat m-c -origin o-c -sid S-c]
        c.groupcall decline -chat $ROOM?join -id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] end 0]]
        lappend out [lrange [gc_invite_sent $ROOM reject] 0 1] [gc_call_state $ROOM?join]
    } -result {{chat o-a} {chat m-b} {groupchat S-c} declined}

test groupcall-join-an-invite-with-no-id-names-its-message {joining from an invite with no <invite id/> and leaving: accept and left name its message as reject does (its origin-id, else its id; in a room the room's stanza-id)} \
    {*}$groupcall_env -body {
        set out {}
        gc_clear_chats
        gc_room [gc_presence bob -jid $BOB]
        foreach {chat to invite} [list \
                bob@example.com bob@example.com [gc_bare_invite $BOB chat m-a -origin o-a -room call1@muc.example.com] \
                carol@example.com carol@example.com [gc_bare_invite carol@example.com/desk chat m-b -room call2@muc.example.com] \
                $ROOM?join $ROOM [gc_bare_invite $ROOM/bob groupchat m-c -origin o-c -sid S-c -room call3@muc.example.com]] {
            c.conn feed $invite
            c.groupcall join -chat $chat -message_id [row_id_of c $chat [lindex [gc_call_rows $chat] end 0]]
            set in [gc_last_join]
            c.conn feed [gc_presence [jid resource $in] -room [jid bare $in] -self 1 \
                -jid user@test.example.com/res]
            set state [gc_call_state $chat]
            c.groupcall leave -jid [jid bare $in]
            lappend out [lrange [gc_invite_sent $to accept] 0 1] \
                [lrange [gc_invite_sent $to left] 0 1] $state
        }
        set out
    } -result {{chat o-a} {chat o-a} joined {chat m-b} {chat m-b} joined {groupchat S-c} {groupchat S-c} joined}

test groupcall-answer-naming-the-message-moves-an-invite-with-no-id {another device of ours rejecting an invite with no <invite id/> by the room's stanza-id: declined} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_bare_invite $ROOM/bob groupchat m-d -origin o-d -sid S-d]
        # The origin-id is no answer's id in a room (§3.1).
        c.conn feed [gc_call_answer $ROOM/me groupchat reject o-d]
        set before [gc_call_state $ROOM?join]
        c.conn feed [gc_call_answer $ROOM/me groupchat reject S-d]
        list $before [gc_call_state $ROOM?join]
    } -result {pending declined}

test groupcall-own-invite-echo-joined {our own call's invite, echoed by the room, is a call we are in} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_start_hosted]
        lassign [gc_invite_sent $ROOM invite] - id
        c.conn feed [gc_call_invite $ROOM/me groupchat -room $call -id $id]
        list [gc_call_state $ROOM?join] [lsearch -inline [gc_events] {<Invited>*}] \
            [c message messagestore get latest $ROOM?join] ne ""
    } -match glob -result {joined {} *}

test groupcall-join-from-invite-ended {answering an invite to a call that is over: the row says ended} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat]
        set ts [lindex [gc_call_rows bob@example.com] 0 0]
        c.groupcall join -chat bob@example.com -message_id [row_id_of c bob@example.com $ts]
        c.conn feed [gc_presence [jid resource [gc_last_join]] -room call@muc.example.com \
            -self 1 -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
        gc_call_state bob@example.com
    } -result ended

# The <Edited> of $chat's rows since the last look, by their invite's state.
proc gc_told {chat} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] ne {message <Edited>}} continue
        set e [lrange $e 2 end]
        if {[dict get $e -jid] eq $chat} { lappend out [dict get $e -message content state] }
    }
    return $out
}

test groupcall-joined-tells-every-invite-to-it {two contacts invite us to one call: joined from the one, the other's row is told as joined too, before the call's rows are told for who is in it} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat]
        c.conn feed [gc_call_invite carol@example.com/desk chat -id inv2]
        c.groupcall join -chat bob@example.com \
            -message_id [row_id_of c bob@example.com [lindex [gc_call_rows bob@example.com] 0 0]]
        set to [gc_last_join]
        set ::_emitted {}
        c message SettleCall call@muc.example.com joined
        set first [gc_told carol@example.com]
        c message SettleCall call@muc.example.com ended
        list $first [gc_told carol@example.com] [gc_told bob@example.com] [gc_call_state carol@example.com]
    } -result {joined joined joined joined}

test groupcall-own-invite-to-a-contact-is-told {our invite to a contact, which nobody echoes, is told as the chat's <New> and <Tail>} \
    {*}$groupcall_env -body {
        gc_clear_chats
        set ::_emitted {}
        c.groupcall invite -jid call@muc.example.com -to bob@example.com
        lmap e $::_emitted {
            if {[lindex $e 0] ne "message" || [lindex $e 1] ni {<New> <Tail>}} continue
            list [lindex $e 1] [dict get [lrange $e 2 end] -jid]
        }
    } -result {{<New> bob@example.com} {<Tail> bob@example.com}}

test groupcall-an-invite-known-by-its-stanza-id-alone {an invite with no id, whose row has the id attribute it came with and no other: the answer names that} \
    {*}$groupcall_env -body {
        c.conn feed [gc_bare_invite carol@example.com/desk chat m-w]
        set ts [lindex [gc_call_rows carol@example.com] end 0]
        [c.store db] eval {UPDATE chat_message SET own_id='', origin_id='', wire_id='m-w' WHERE chat_jid='carol@example.com'}
        c message CallInviteRef carol@example.com $ts
    } -result m-w

test groupcall-join-own-room-refused {an invite naming one of our group chats is refused: no hidden join over it} \
    {*}$groupcall_env -body {
        # Our join of the room still waiting on it, and an invite naming it.
        c muc join -jid $ROOM -nick me
        c.conn feed [gc_call_invite $BOB chat -room $ROOM]
        set ts [lindex [gc_call_rows bob@example.com] 0 0]
        c.conn clear
        list [catch {c.groupcall join -chat bob@example.com -message_id [row_id_of c bob@example.com $ts]} err] $err \
            [c muc IsHidden $ROOM] [gc_last_join] [c.groupcall list]
    } -result [list 1 "join: $ROOM is one of your group chats, not a call's room" 0 "" {}]

test groupcall-join-foreign-host-refused {an invite naming a room on a service the chat would not use is refused before any presence goes there (AUDIT final M7)} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat -room call@conference.evil.example -id inv8]
        set ts [lindex [gc_call_rows bob@example.com] 0 0]
        c.conn clear
        list [catch {c.groupcall join -chat bob@example.com -message_id [row_id_of c bob@example.com $ts]} err] $err \
            [gc_last_join] [c.groupcall list]
    } -result {1 {join: call@conference.evil.example is not on a service this chat's calls use} {} {}}

test groupcall-call-row-active {a call row reads active while we are in its call} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat -room call@muc.example.com]
        set ts [lindex [gc_call_rows bob@example.com] 0 0]
        c.groupcall join -chat bob@example.com -message_id [row_id_of c bob@example.com $ts]
        set nick [jid resource [gc_last_join]]
        c.conn feed [gc_presence $nick -room call@muc.example.com -self 1 -jid user@test.example.com/res]
        c.conn feed [gc_presence $nick -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res -preparing 1]
        set during [dict get [lindex [gc_call_rows bob@example.com] 0 1] active]
        c.groupcall leave -jid call@muc.example.com
        list $during [dict get [lindex [gc_call_rows bob@example.com] 0 1] active]
    } -result {1 0}

# -- Helpers for hosted calls with company -----------------------------------------

# Finish entering the hosted call whose room we just asked to join: the
# occupants already there ($peers, presences), our own presence, the echo
# of our <preparing/>. Returns our nick in the call's room.
proc gc_in_hosted {call {peers {}}} {
    set nick [jid resource [gc_last_join]]
    foreach p $peers { c.conn feed $p }
    c.conn feed [gc_presence $nick -room $call -self 1 -jid user@test.example.com/res]
    c.conn feed [gc_presence $nick -room $call -self 1 \
        -jid user@test.example.com/res -preparing 1]
    return $nick
}

# The echo of our <preparing/> in a call we started (gc_start_hosted).
proc gc_started_echo {call} {
    set nick [jid resource [gc_last_join]]
    c.conn feed [gc_presence $nick -room $call -self 1 \
        -jid user@test.example.com/res -role moderator -affiliation owner -preparing 1]
}

test groupcall-hosted-join-muted-while-the-room-is-entered \
    {set_mute and set_video while a hosted call's room is entered count: <State> says so at once, and the leg starts with the microphone silent and the camera off; one refused leaves nothing of it for the next} \
    {*}$groupcall_env -body {
        set call call@muc.example.com
        c.groupcall join -allow_clear 1 -jid $call -video 1
        c.groupcall set_mute -jid $call -enabled 1
        c.conn feed [j presence -from $call/[jid resource [gc_last_join]] -to user@test.example.com/res -type error {
            j error -type auth { j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        c.groupcall join -allow_clear 1 -jid $call -video 1
        set fresh [dict get [lindex [c.groupcall get -jid $call] 0] muted]
        c.groupcall set_mute -jid $call -enabled 1
        c.groupcall set_video -jid $call -on 0
        set st [lindex [c.groupcall get -jid $call] 0]
        gc_in_hosted $call [list [gc_presence bob -room $call -jid $BOB \
            -contents [list audio [list $OPUS_111]]]]
        gc_answer_services
        set sid [gc_sid_of bob]
        set in [lindex [c.groupcall get -jid $call] 0]
        list $fresh [dict get $st phase] [dict get $st muted] [dict get $st camera] \
            [gc_audio_muted $sid] [dict get $in muted] [dict get $in camera]
    } -result {0 joining 1 0 1 1 0}

# $nick ($full) arriving in the call's room announcing audio, then calling us.
proc gc_late_peer {call nick full sid} {
    c.conn feed [gc_presence $nick -room $call -jid $full \
        -contents [list audio [list $::OPUS_111]]]
    c.conn feed [gc_session_initiate $sid $full $call]
}

# A leg's peer terminating it, with a Jingle reason.
proc gc_terminate {sid from {reason success}} {
    c.conn feed [j iq -type set -from $from -to user@test.example.com/res -id t-$sid {
        j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
            j reason { j $reason }
        }
    }]
}

proc gc_event_args {name} {
    set out {}
    foreach e [gc_events] {
        if {[lindex $e 0] eq $name} { lappend out [lrange $e 1 end] }
    }
    return $out
}

proc gc_nicks_left {} {
    lmap e [gc_event_args <PeerLeft>] { dict get $e -nick }
}

# -- The self-view ----------------------------------------------------------------

test groupcall-preview-video-join {a video call holds a preview of its own, named in <VideoPreview>} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set pv [lindex [gc_event_args <VideoPreview>] 0]
        list [llength [mockmedia::calls OpenPreview]] [dict get $pv -jid] \
            [string match /tmp/tv-mock*.sock [dict get $pv -name]] \
            [expr {[dict get [lindex [c.groupcall list] 0] preview] eq [list name [dict get $pv -name]]}]
    } -result [list 1 $ROOM 1 1]

test groupcall-preview-audio-join-none {an audio call opens no camera} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        list [mockmedia::calls OpenPreview] [gc_event_args <VideoPreview>]
    } -result {{} {}}

test groupcall-preview-leave-closes {leaving closes the preview we opened} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.groupcall leave -jid $ROOM
        list [expr {[mockmedia::calls ClosePreview] eq [list [lindex [mockmedia::calls OpenPreview] 0 0]]}] \
            [llength [mockmedia::calls ClosePreview]]
    } -result {1 1}

test groupcall-preview-outlives-peers {the preview stays while peers leave, in either order, until we do} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set legs [llength [gc_event_args <PeerJoined>]]
        c.conn feed [gc_presence carol -jid $CAROL -type unavailable]
        set afterCarol [llength [mockmedia::calls ClosePreview]]
        c.conn feed [gc_presence bob -jid $BOB]
        set alone [list [llength [mockmedia::calls ClosePreview]] \
            [dict get [c.groupcall status -jid $ROOM] joined]]
        c.groupcall leave -jid $ROOM
        list $legs $afterCarol $alone [llength [mockmedia::calls ClosePreview]] \
            [llength [mockmedia::calls OpenPreview]] [lsort [gc_nicks_left]]
    } -result {2 0 {0 1} 1 1 {bob carol}}

# (issue #166) A backend of this process: the preview holds the device.
test groupcall-preview-goes-with-the-camera {our camera off closes the room's preview and empties the state's, on opens it again under the camera preferred by then; a camera no leg can open takes it down too; a backend whose app owns the camera keeps it} \
    {*}$groupcall_env -body {
        set r {}
        foreach native {1 0} {
            mockmedia::reset
            if {$native} { gc_native_screen } else { ::tacky::media open mock }
            set ::_emitted {}
            set sids [gc_two_video_legs]
            c.groupcall set_video -jid $ROOM -on 0
            c.groupcall set_video -jid $ROOM -on 0
            set out [list [llength [mockmedia::calls ClosePreview]] \
                [expr {[dict get [gc_row] preview] eq {}}] [dict get [gc_row] camera]]
            c.groupcall set_video -jid $ROOM -on 1
            c.groupcall set_video -jid $ROOM -on 1
            lappend out [llength [mockmedia::calls OpenPreview]] [llength [gc_event_args <VideoPreview>]] \
                [expr {[dict get [gc_row] preview] eq {}}]
            # No leg's camera opened: off for the call.
            if {$native} {
                foreach sid $sids {
                    ::tacky::media::emit [gc_pc_of $sid] error \
                        op setVideoDevice reason "no camera could be opened" fatal 0
                }
            }
            lappend out [llength [mockmedia::calls ClosePreview]]
            c.groupcall leave -jid $ROOM
            lappend r $out [expr {[llength [mockmedia::calls OpenPreview]] == [llength [mockmedia::calls ClosePreview]]}]
        }
        ::tacky::media open mock
        set r
    } -result {{1 1 0 2 2 0 2} 1 {0 0 0 1 1 0 0} 1}

test groupcall-preview-camera-switch {a new preferred camera reaches the self-view while we are alone} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.groupcall apply_preferred_camera -id cam2
        list [expr {[lindex [mockmedia::calls SetVideoDevice] 0 0] eq [lindex [mockmedia::calls OpenPreview] 0 0]}] \
            [lrange [lindex [mockmedia::calls SetVideoDevice] 0] 1 end]
    } -result {1 {-id cam2}}

test groupcall-preview-give-up-closes {a join given up closes its preview} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::ECHO_TIMEOUT_MS 20
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        after 60 {set ::gc_wait 1}; vwait ::gc_wait
        list [llength [mockmedia::calls OpenPreview]] [llength [mockmedia::calls ClosePreview]] \
            [llength [gc_event_args <Left>]]
    } -result {1 1 1}

test groupcall-preview-disconnect-closes {losing the stream closes the preview} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c bus publish <Disconnect>
        list [llength [mockmedia::calls ClosePreview]] [c.groupcall list]
    } -result {1 {}}

test groupcall-preview-without-capability {a backend with no preview leaves the self-view to the legs} \
    {*}$groupcall_env -body {
        ::tacky::media close
        mockmedia::capabilities {
            audioDevices 1 audioVolume 1 cameras 1 videoDevice 1 videoChannel 1
            autoAnswer 1 sdpSanitize 1 trickleIce 1
        }
        ::tacky::media open mock
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        list [mockmedia::calls OpenPreview] [gc_event_args <VideoPreview>] \
            [dict get [c.groupcall status -jid $ROOM] joined]
    } -result {{} {} 1}

test groupcall-preview-no-camera-joins-anyway {a camera that will not open warns, and the call goes on} \
    {*}$groupcall_env -body {
        mockmedia::fail OpenPreview "no camera could be opened"
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        list [gc_event_args <Warning>] [dict get [c.groupcall status -jid $ROOM] joined] \
            [dict get [lindex [c.groupcall list] 0] preview]
    } -result [list [list [list -jid $ROOM -reason "camera: no camera could be opened"]] 1 {}]

test groupcall-preview-lost-mid-call {a preview the backend loses is closed once, and the call goes on} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set name [lindex [mockmedia::calls OpenPreview] 0 0]
        ::tacky::media::emit $name error op openPreview reason "camera unplugged" fatal 1
        set warned [gc_event_args <Warning>]
        c.groupcall leave -jid $ROOM
        list $warned [llength [mockmedia::calls ClosePreview]]
    } -result [list [list [list -jid $ROOM -reason "camera: camera unplugged"]] 1]

test groupcall-preview-fallback-warns {a preferred camera that is gone warns, the preview still comes} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        set name [lindex [mockmedia::calls OpenPreview] 0 0]
        ::tacky::media::emit $name deviceFallback kind camera id cam9 reason gone
        list [gc_event_args <Warning>] [llength [gc_event_args <VideoPreview>]]
    } -result [list [list [list -jid $ROOM -reason "camera device unavailable, using default"]] 1]

test groupcall-preview-per-call {two calls at once hold two previews, each closed with its call} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -video 1
        gc_in_hosted call@muc.example.com
        set names [lmap c [mockmedia::calls OpenPreview] {lindex $c 0}]
        c.groupcall leave -jid $ROOM
        set closed [lmap c [mockmedia::calls ClosePreview] {lindex $c 0}]
        list [llength [lsort -unique $names]] [expr {$closed eq [lrange $names 0 0]}]
    } -result {2 1}

# -- Whether a call is still going, as its room says -----------------------------------

# The disco#info requests we wrote to $room, oldest first.
proc gc_disco_asks {room} {
    set out {}
    foreach w [gc_written_to $room] {
        if {[dict get $w tag] ne "iq"} continue
        if {[xsearch $w query -ns http://jabber.org/protocol/disco#info -get node] ne ""} {
            lappend out $w
        }
    }
    return $out
}

# Answer the last disco#info we asked $room: `there`, or an error condition.
# What a room answering "there" says of itself: a hosted call's room.
set gc_room_features {muc_temporary muc_membersonly muc_nonanonymous muc_hidden}

proc gc_answer_room {room answer} {
    set ask [lindex [gc_disco_asks $room] end]
    if {$ask eq ""} { error "no disco#info asked of $room" }
    set id [xsearch $ask -get @id]
    if {$answer eq "there"} {
        c.conn feed [j iq -type result -from $room -to user@test.example.com/res -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
                foreach f $::gc_room_features { j feature -var $f }
            }
        }]
    } else {
        c.conn feed [j iq -type error -from $room -to user@test.example.com/res -id $id {
            j error -type cancel { j $answer -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
}

proc gc_live {chat} {
    set content [lindex [gc_call_rows $chat] end 1]
    expr {[dict exists $content live] ? [dict get $content live] : "?"}
}

test groupcall-live-asks-the-room {a call invite arriving asks its room; until it answers, nobody knows} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        list [gc_live $ROOM?join] [llength [gc_disco_asks call@muc.example.com]]
    } -result {? 1}

test groupcall-live-room-there {the room answering: the call is live, and its row is re-sent once} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_live $ROOM?join
        set ::_emitted {}
        gc_answer_room call@muc.example.com there
        list [gc_live $ROOM?join] [llength [lsearch -all -index 1 $::_emitted <Edited>]] \
            [llength [gc_disco_asks call@muc.example.com]]
    } -result {1 1 1}

test groupcall-live-room-gone {the room gone: the call is over} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_answer_room call@muc.example.com item-not-found
        list [gc_live $ROOM?join] [gc_call_state $ROOM?join]
    } -result {0 pending}

test groupcall-live-room-unsure {an answer that says neither is not kept: the room is asked again} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_answer_room call@muc.example.com remote-server-timeout
        set first [gc_live $ROOM?join]
        list $first [llength [gc_disco_asks call@muc.example.com]]
    } -result {? 2}

test groupcall-live-room-silent {a room that never answers is asked again once the wait runs out, and its answer patches the row} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::ASK_TIMEOUT_MS 30
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        set before [list [gc_live $ROOM?join] [llength [gc_disco_asks call@muc.example.com]]]
        # The question asked again waits as long as any.
        set ::tacky_groupcall::ASK_TIMEOUT_MS 5000
        gc_wait 100
        set asks [llength [gc_disco_asks call@muc.example.com]]
        set ::_emitted {}
        gc_answer_room call@muc.example.com item-not-found
        list $before $asks [gc_live $ROOM?join] \
            [llength [lsearch -all -index 1 $::_emitted <Edited>]]
    } -result {{? 1} 2 0 1}

# The room's catch-up walking forward from r0, a row already stored: its
# first page, not complete, brings a call invite from bob and carol's
# <left/> of that call while the page after it is asked ahead.
proc gc_room_walk_invite {} {
    c message messagestore store [list [dict create timestamp 1000000 chat_jid $::ROOM?join \
        from_jid $::ROOM/bob body hi server_id r0 own_id "" raw_xml ""]]
    c muc join -jid $::ROOM -nick me
    c.conn feed [gc_presence bob -jid $::BOB]
    c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
    set q ""
    foreach w [gc_written_to $::ROOM] {
        if {[xsearch $w query -ns urn:xmpp:mam:2] ne ""} { set q $w }
    }
    set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
    set t [expr {[clock seconds] - 120}]
    foreach {rid msg} [list r1 [gc_call_invite $::ROOM/bob groupchat] \
            r2 [gc_call_answer $::ROOM/carol groupchat left inv1]] {
        incr t 30
        c.conn feed [j message -from $::ROOM {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id $rid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format $t -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    j #as-is $msg
                }
            }
        }]
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete false {
            j set -ns http://jabber.org/protocol/rsm { j first -body r1; j last -body r2 }
        }
    }]
    # The room's walk waits in line behind the account's run: the account
    # archive answers empty and complete, and the room's walk starts.
    set aq ""
    foreach w [c.conn get_written] {
        if {[xsearch $w -get @to] eq "" && [xsearch $w query -ns urn:xmpp:mam:2] ne ""} { set aq $w }
    }
    if {$aq ne ""} {
        c.conn feed [j iq -type result -id [xsearch $aq -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
    }
}

# The room's walk, its page asked ahead answered empty and complete.
proc gc_room_walk_end {} {
    set q ""
    foreach w [gc_written_to $::ROOM] {
        if {[xsearch $w query -ns urn:xmpp:mam:2] ne ""} { set q $w }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete true
    }]
}

test groupcall-live-archived-answer-asks-once-the-sync-settles \
    {a call's invite and an answer to it that the room's catch-up brings ask the call's room nothing while the walk runs, and once when it settles} \
    {*}$groupcall_env -body {
        gc_room_walk_invite
        set during [llength [gc_disco_asks call@muc.example.com]]
        gc_room_walk_end
        update
        list [llength [gc_call_rows $ROOM?join]] $during [llength [gc_disco_asks call@muc.example.com]]
    } -result {1 0 1}

test groupcall-live-asked-once {reading the row again while the room has not answered asks once} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_live $ROOM?join
        gc_live $ROOM?join
        gc_answer_room call@muc.example.com there
        gc_live $ROOM?join
        llength [gc_disco_asks call@muc.example.com]
    } -result 1

test groupcall-live-only-newest {only a chat's newest call is asked about; an older one reads as over} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv1 -room one@muc.example.com]
        c.conn feed [gc_call_invite $ROOM/carol groupchat -id inv2 -room two@muc.example.com]
        set before [llength [gc_disco_asks one@muc.example.com]]
        gc_answer_room two@muc.example.com there
        list [lmap callRow [gc_call_rows $ROOM?join] {dict get [lindex $callRow 1] live}] \
            [expr {[llength [gc_disco_asks one@muc.example.com]] == $before}]
    } -result {{0 1} 1}

foreach tag {accept left retract} {
    test groupcall-live-$tag-asks-again "someone's $tag: the room is asked again" \
        {*}$groupcall_env -body [string map [list @TAG@ $tag] {
            gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
            c.conn feed [gc_call_invite $ROOM/bob groupchat]
            gc_answer_room call@muc.example.com there
            c.conn feed [gc_call_answer $ROOM/carol groupchat @TAG@ inv1]
            gc_answer_room call@muc.example.com item-not-found
            list [llength [gc_disco_asks call@muc.example.com]] [gc_live $ROOM?join]
        }] -result {2 0}
}

# The word that someone left can be here before they are out of the call's
# room: the chat and the call are two rooms, and each takes its own time.
foreach {how second} {gone item-not-found still-there there} {
    test groupcall-live-asked-again-after-a-leave-$how "a room that still answers after someone's left is asked once more a little later: $how" \
        {*}$groupcall_env -body [string map [list @SECOND@ $second] {
            set ms $::tacky_groupcall::RECHECK_MS
            set ::tacky_groupcall::RECHECK_MS 20
            try {
                gc_room [gc_presence bob -jid $BOB]
                c.conn feed [gc_call_invite $ROOM/bob groupchat]
                gc_answer_room call@muc.example.com there
                c.conn feed [gc_call_answer $ROOM/bob groupchat left inv1]
                # Bob's leave has not reached the call's room yet.
                gc_answer_room call@muc.example.com there
                set out [list [gc_live $ROOM?join]]
                set ::_emitted {}
                gc_wait 80
                lappend out [llength [gc_disco_asks call@muc.example.com]] [gc_live $ROOM?join]
                gc_answer_room call@muc.example.com @SECOND@
                gc_wait 80
                lappend out [llength [gc_disco_asks call@muc.example.com]] [gc_live $ROOM?join] \
                    [llength [lsearch -all -index 1 $::_emitted <Edited>]]
            } finally { set ::tacky_groupcall::RECHECK_MS $ms }
        }] -result [list 1 3 1 3 {*}[if {$second eq "there"} {list 1 0} else {list 0 1}]]
}

test groupcall-live-asked-again-not-once-we-are-in {the later question after someone's left is not asked of a call we have joined meanwhile, nor after someone else's word had the room asked anew} \
    {*}$groupcall_env -body {
        set ms $::tacky_groupcall::RECHECK_MS
        set ::tacky_groupcall::RECHECK_MS 40
        try {
            gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
            c.conn feed [gc_call_invite $ROOM/bob groupchat]
            gc_answer_room call@muc.example.com there
            c.conn feed [gc_call_answer $ROOM/bob groupchat left inv1]
            gc_answer_room call@muc.example.com there
            c.conn feed [gc_call_answer $ROOM/carol groupchat accept inv1]
            gc_answer_room call@muc.example.com there
            gc_wait 100
            set out [llength [gc_disco_asks call@muc.example.com]]
            c.conn feed [gc_call_answer $ROOM/carol groupchat left inv1]
            gc_answer_room call@muc.example.com there
            c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]]
            gc_in_hosted call@muc.example.com
            gc_wait 100
            lappend out [llength [gc_disco_asks call@muc.example.com]]
        } finally { set ::tacky_groupcall::RECHECK_MS $ms }
    } -result {3 4}

test groupcall-live-asked-after-our-own-leave {our leave goes to the call's room before the question who is there: the last one out would be told of itself} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv5]
        gc_answer_room call@muc.example.com there
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]]
        gc_in_hosted call@muc.example.com
        c.conn clear
        c.groupcall leave -jid call@muc.example.com
        lmap w [gc_written_to call@muc.example.com] {
            if {[dict get $w tag] eq "presence" && [xsearch $w -get @type] ne "unavailable"} continue
            if {[dict get $w tag] eq "iq"} { string cat asked } else { xsearch $w -get @type }
        }
    } -result {unavailable asked}

test groupcall-live-reject-asks-nothing {someone declining is no news about the room} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_answer_room call@muc.example.com there
        c.conn feed [gc_call_answer $ROOM/carol groupchat reject inv1]
        gc_live $ROOM?join
        list [llength [gc_disco_asks call@muc.example.com]] [gc_live $ROOM?join]
    } -result {1 1}

test groupcall-live-while-in {a call we are in is live without asking; leaving asks again} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv5]
        gc_answer_room call@muc.example.com there
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]]
        gc_in_hosted call@muc.example.com
        set asks [llength [gc_disco_asks call@muc.example.com]]
        set during [gc_live $ROOM?join]
        c.groupcall leave -jid call@muc.example.com
        list $during [expr {[llength [gc_disco_asks call@muc.example.com]] - $asks}]
    } -result {1 1}

test groupcall-live-found-gone-joining {a join finding the room gone makes the call over without asking} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_answer_room call@muc.example.com there
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]]
        c.conn feed [gc_presence [jid resource [gc_last_join]] -room call@muc.example.com \
            -self 1 -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
        list [gc_live $ROOM?join] [gc_call_state $ROOM?join] \
            [llength [gc_disco_asks call@muc.example.com]]
    } -result {0 ended 1}

test groupcall-live-forgotten-on-reconnect {a fresh stream forgets what rooms said} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        gc_answer_room call@muc.example.com there
        c bus publish <Ready>
        list [gc_live $ROOM?join] [llength [gc_disco_asks call@muc.example.com]]
    } -result {? 2}

test groupcall-live-own-call {our own call's invite echoing back: live, since we are in it} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_start_hosted]
        gc_started_echo $call
        lassign [gc_invite_sent $ROOM invite] - id
        c.conn feed [gc_call_invite $ROOM/me groupchat -room $call -id $id]
        list [gc_live $ROOM?join] [llength [gc_disco_asks $call]]
    } -result {1 0}

# -- Starting a call where one is going: joining it --------------------------------

test groupcall-start-joins-live-call {start with the chat's newest call's room there joins it, no new room} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv3 -room call@muc.example.com]
        c.groupcall start -allow_clear 1 -chat $ROOM?join -video 1
        gc_answer_room call@muc.example.com there
        set to [gc_last_join]
        gc_in_hosted call@muc.example.com [list [gc_presence bob -room call@muc.example.com \
            -jid $BOB -contents [list audio [list $OPUS_111]]]]
        list [jid bare $to] [lindex [gc_invite_sent $ROOM accept] 1] \
            [gc_invite_sent $ROOM invite] [gc_event_args <Started>] \
            [gc_call_state $ROOM?join] [llength [mockmedia::calls OpenPreview]] \
            [dict get [lindex [c.groupcall list] 0] jid]
    } -result {call@muc.example.com inv3 {} {} joined 1 call@muc.example.com}

test groupcall-start-waits-for-the-room {start waits on the room's answer, sharing a question already asked} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room call@muc.example.com]
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        set waiting [list [gc_last_join] [llength [gc_disco_asks call@muc.example.com]]]
        gc_answer_room call@muc.example.com there
        list {*}$waiting [jid bare [gc_last_join]]
    } -result {{} 1 call@muc.example.com}

test groupcall-start-after-call-over {start with the newest call's room gone makes a new call} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room old@muc.example.com]
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        gc_answer_room old@muc.example.com item-not-found
        set to [gc_last_join]
        set call [jid bare $to]
        c.conn feed [gc_presence [jid resource $to] -room $call -self 1 \
            -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
        gc_owner_reply $call [gc_owner_form]
        gc_owner_reply $call ""
        list [expr {$call ne "old@muc.example.com"}] [llength [gc_event_args <Started>]] \
            [lindex [gc_invite_sent $ROOM invite] 0]
    } -result {1 1 groupchat}

test groupcall-start-room-unsure {a room answer that says neither: start makes a new call} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room old@muc.example.com]
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        gc_answer_room old@muc.example.com service-unavailable
        expr {[jid bare [gc_last_join]] ne "old@muc.example.com"}
    } -result 1

test groupcall-start-no-call-yet {a chat with no call: start makes one without asking anyone} \
    {*}$groupcall_env -body {
        gc_room
        set call [gc_start_hosted]
        list [llength [gc_event_args <Started>]] [llength [gc_disco_asks $call]]
    } -result {1 0}

test groupcall-rejoin-after-leaving {left a call others are still in: start goes back into it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv4]
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]]
        gc_in_hosted call@muc.example.com
        set nick [jid resource [gc_last_join]]
        c.groupcall leave -jid call@muc.example.com
        c.conn feed [gc_presence $nick -room call@muc.example.com -self 1 \
            -jid user@test.example.com/res -type unavailable]
        # The question asked before we left is stale: the room is asked again.
        gc_answer_room call@muc.example.com there
        gc_answer_room call@muc.example.com there
        set out [list [gc_live $ROOM?join] [c.groupcall list]]
        c.conn clear
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        gc_answer_room call@muc.example.com there
        gc_in_hosted call@muc.example.com
        list {*}$out [jid bare [gc_last_join]] [dict get [lindex [c.groupcall list] 0] jid] \
            [lindex [gc_invite_sent $ROOM accept] 1]
    } -result {1 {} call@muc.example.com call@muc.example.com inv4}

test groupcall-start-live-in-contact-chat {a call going in a 1:1 chat is joined by start too} \
    {*}$groupcall_env -body {
        gc_clear_chats
        c.conn feed [gc_call_invite $BOB chat -id inv6 -room call@muc.example.com]
        c.groupcall start -allow_clear 1 -chat bob@example.com
        gc_answer_room call@muc.example.com there
        gc_in_hosted call@muc.example.com
        list [jid bare [gc_last_join]] [lrange [gc_invite_sent bob@example.com accept] 0 1]
    } -result {call@muc.example.com {chat inv6}}

# -- Three in a call: orders, and one of them failing ----------------------------------

set DAVE dave@example.com/laptop

# We start a call; bob and carol arrive in that order and call us.
proc gc_hosted_three {} {
    gc_room [gc_presence bob -jid $::BOB] [gc_presence carol -jid $::CAROL]
    set call [gc_start_hosted]
    gc_started_echo $call
    gc_late_peer $call bob $::BOB sid-bob
    gc_late_peer $call carol $::CAROL sid-carol
    return $call
}

# Answer every XEP-0215 request written so far, each leg its own.
proc gc_answer_every_extdisco {} {
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child eq "" || [dict get $child tag] ne "services"} continue
        c.conn feed [j iq -type result -from test.example.com \
            -to user@test.example.com -id [xsearch $w -get @id] {
            j services -ns urn:xmpp:extdisco:2
        }]
    }
}

proc gc_leg_sids {} {
    lsort [lmap l [c.calls list] {dict get $l sid}]
}

test groupcall-three-late-arrivals {two peers arriving after us each get their leg} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        list [gc_leg_sids] [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}] \
            [dict get [c.groupcall status -jid $call] count]
    } -result {{sid-bob sid-carol} {bob carol} 2}

test groupcall-three-arrive-reversed {the same, carol first: the order of arrival does not matter} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        set call [gc_start_hosted]
        gc_started_echo $call
        gc_late_peer $call carol $CAROL sid-carol
        gc_late_peer $call bob $BOB sid-bob
        list [gc_leg_sids] [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}]
    } -result {{sid-bob sid-carol} {carol bob}}

test groupcall-three-joiner-calls-both {joining with two already in: we call both, one leg each} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        list [llength [gc_leg_sids]] [lsort [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}]]
    } -result {2 {bob carol}}

foreach {order first second} {forward bob carol reverse carol bob} {
    test groupcall-three-leave-$order "peers leaving $first then $second: we stay in, alone" \
        {*}$groupcall_env -body [string map [list @1 $first @2 $second] {
            set call [gc_hosted_three]
            set full [dict create bob $BOB carol $CAROL]
            c.conn feed [gc_presence @1 -room $call -jid [dict get $full @1] -type unavailable]
            set one [list [dict get [c.groupcall status -jid $call] count] [gc_leg_sids]]
            c.conn feed [gc_presence @2 -room $call -jid [dict get $full @2] -type unavailable]
            list $one [dict get [c.groupcall status -jid $call] count] [gc_leg_sids] \
                [dict get [c.groupcall status -jid $call] joined] [gc_nicks_left] \
                [llength [mockmedia::calls ClosePreview]]
        }] -result [list [list 1 [list sid-$second]] 0 {} 1 [list $first $second] 0]
}

test groupcall-three-we-leave-first {leaving with two still in hangs both legs up and says left} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        lassign [gc_invite_sent $ROOM invite] - id
        c.conn clear
        c.groupcall leave -jid $call
        set terminated {}
        foreach w [c.conn get_written] {
            if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq "session-terminate"} {
                lappend terminated [xsearch $w -get @to]
            }
        }
        list [lsort $terminated] [expr {[lindex [gc_invite_sent $ROOM left] 1] eq $id}] \
            [gc_invite_sent $ROOM retract] [c.calls list]
    } -result [list [lsort [list $BOB $CAROL]] 1 {} {}]

test groupcall-three-one-leg-fails {one leg failing: that peer is reported gone, the other leg and the call go on} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        gc_terminate sid-bob $BOB connectivity-error
        set left [lindex [gc_event_args <PeerLeft>] 0]
        list [dict get $left -nick] [gc_leg_sids] \
            [dict get [c.groupcall status -jid $call] joined] \
            [lsort [lmap p [c.groupcall participants -jid $call] {
                if {[dict get $p state] eq "none"} continue
                list [dict get $p nick] [dict get $p state]
            }]] \
            [llength [mockmedia::calls ClosePreview]]
    } -result {bob sid-carol 1 {{bob expected} {carol new}} 0}

test groupcall-three-one-refuses {joining two, one refusing our session: the other leg goes on} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set bobSid [gc_sid_of bob]
        set carolSid [gc_sid_of carol]
        gc_answer_every_extdisco
        foreach sid [list $bobSid $carolSid] {
            mockmedia::drive localDescription [gc_pc_of $sid] [gc_offer_sdp] offer
        }
        foreach w [c.conn get_written] {
            if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq "session-initiate"
                    && [xsearch $w -get @to] eq $BOB} {
                set id [xsearch $w -get @id]
            }
        }
        c.conn feed [j iq -type error -from $BOB -to user@test.example.com/res -id $id {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [gc_nicks_left] [expr {[gc_leg_sids] eq [list $carolSid]}] \
            [dict get [c.groupcall status -jid $ROOM] joined]
    } -result {bob 1 1}

test groupcall-three-one-stuck-preparing {one of two stuck preparing: the other is called, the laggard calls us later} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::PREPARE_TIMEOUT_MS 20
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set waiting [expr {"<Joined>" in [gc_event_names]}]
        after 60 {set ::gc_wait 1}; vwait ::gc_wait
        set called [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}]
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate sid-carol $CAROL $ROOM]
        list $waiting $called [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}]
    } -result {0 bob {bob carol}}

test groupcall-three-one-hidden {one of two hiding their JID: a warning for them, a leg to the other} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        list [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}] \
            [llength [gc_event_args <Warning>]] [llength [gc_leg_sids]]
    } -result {carol 1 1}

test groupcall-three-peer-comes-back {a peer leaving and coming back gets a fresh leg} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        c.conn feed [gc_presence bob -room $call -jid $BOB -type unavailable]
        gc_late_peer $call bob $BOB sid-bob2
        list [gc_leg_sids] [lmap e [gc_event_args <PeerJoined>] {dict get $e -nick}]
    } -result {{sid-bob2 sid-carol} {bob carol bob}}

test groupcall-three-fourth-arrives {a fourth arriving while one of three already left} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        c.conn feed [gc_presence carol -room $call -jid $CAROL -type unavailable]
        gc_late_peer $call dave $DAVE sid-dave
        list [gc_leg_sids] [dict get [c.groupcall status -jid $call] count]
    } -result {{sid-bob sid-dave} 2}

test groupcall-three-both-legs-fail {every leg failing leaves us in the call, alone, not out of it} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        gc_terminate sid-bob $BOB connectivity-error
        gc_terminate sid-carol $CAROL failed-transport
        list [lsort [gc_nicks_left]] [gc_leg_sids] \
            [dict get [c.groupcall status -jid $call] joined] [gc_event_args <Left>]
    } -result {{bob carol} {} 1 {}}

test groupcall-three-disconnect-mid-call {losing our stream with two in ends our call and our legs} \
    {*}$groupcall_env -body {
        set call [gc_hosted_three]
        c bus publish <Disconnect>
        list [dict get [lindex [gc_event_args <Left>] 0] -reason] [c.groupcall list] \
            [llength [mockmedia::calls ClosePreview]]
    } -result {disconnected {} 0}

test groupcall-preview-names-chat {a hosted call's self-view names the chat it belongs to} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv8]
        c.groupcall join -chat $ROOM?join -message_id [row_id_of c $ROOM?join [lindex [gc_call_rows $ROOM?join] 0 0]] -video 1
        gc_in_hosted call@muc.example.com
        set pv [lindex [gc_event_args <VideoPreview>] 0]
        list [dict get $pv -jid] [dict get $pv -chat]
    } -result [list call@muc.example.com $ROOM]

test groupcall-live-stale-answer {an answer to a question asked before someone left is asked again} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        c.conn feed [gc_call_invite $ROOM/bob groupchat]
        c.conn feed [gc_call_answer $ROOM/carol groupchat accept inv1]
        c.conn feed [gc_call_answer $ROOM/bob groupchat left inv1]
        # The first question was asked with everyone still in; its answer is old.
        set first [lindex [gc_disco_asks call@muc.example.com] 0]
        c.conn feed [j iq -type result -from call@muc.example.com \
            -to user@test.example.com/res -id [xsearch $first -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                foreach f $::gc_room_features { j feature -var $f }
            }
        }]
        set afterStale [gc_live $ROOM?join]
        gc_answer_room call@muc.example.com item-not-found
        list $afterStale [gc_live $ROOM?join]
    } -result {? 0}

test groupcall-start-stale-answer-waits {start waits past a stale answer for the fresh one} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room old@muc.example.com]
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        c.conn feed [gc_call_answer $ROOM/bob groupchat left inv1]
        set first [lindex [gc_disco_asks old@muc.example.com] 0]
        c.conn feed [j iq -type result -from old@muc.example.com \
            -to user@test.example.com/res -id [xsearch $first -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                foreach f $::gc_room_features { j feature -var $f }
            }
        }]
        set waiting [gc_last_join]
        gc_answer_room old@muc.example.com item-not-found
        list $waiting [expr {[jid bare [gc_last_join]] ni {"" old@muc.example.com}}]
    } -result {{} 1}

# -- The gaps upstream's review found ---------------------------------------------

# A retract is the inviter's word alone: anyone else in the chat knows the
# invite's id, and could otherwise turn it into a missed call.
test groupcall-retract-only-from-the-inviter {only the inviter's retract turns a pending invite missed} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB] [gc_presence carol -jid $CAROL]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -id inv5]
        c.conn feed [gc_call_answer $ROOM/carol groupchat retract inv5]
        set carol [gc_call_state $ROOM?join]
        c.conn feed [gc_call_answer $ROOM/bob groupchat retract inv5]
        list $carol [gc_call_state $ROOM?join]
    } -result {pending missed}

test groupcall-retract-from-another-contact-ignored {a retract in another contact's chat moves nothing of this one} \
    {*}$groupcall_env -body {
        c.conn feed [gc_call_invite $BOB chat -id inv6]
        c.conn feed [gc_call_answer $CAROL chat retract inv6]
        gc_call_state bob@example.com
    } -result pending

# The Muji presence is muc's own presence with an extension, so what the
# user set with `muc status` stays on it.
test groupcall-muji-keeps-show-and-status {the call's presence keeps the show and status set in the room} \
    {*}$groupcall_env -body {
        gc_room
        c muc status -jid $ROOM -show away -status "in a meeting"
        c.groupcall join -allow_clear 1 -jid $ROOM
        set w [lindex [c.conn get_written] end]
        list [xsearch $w show -get body] [xsearch $w status -get body] \
            [expr {[xsearch $w muji -ns $NS_MUJI preparing -get node] ne ""}]
    } -result {away {in a meeting} 1}

# The joiner's initiate can overtake the room's broadcast of its presence.
test groupcall-initiate-before-presence-is-held {an initiate arriving before its sender's presence waits for it, then opens the leg} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        set before [list [gc_written_id si1] [llength [c.calls list]]]
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        list $before [xsearch [gc_written_id si1] -get @type] \
            [dict get [lindex [c.calls list] 0] sid] [gc_sid_of bob]
    } -result {{{} 0} result bob-sid bob-sid}

test groupcall-held-initiates-are-bounded {at most MAX_HELD initiates wait at once; the rest are refused} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::MAX_HELD 2
        try {
            gc_room
            c.groupcall join -allow_clear 1 -jid $ROOM
            gc_echo_preparing
            foreach n {1 2 3} {
                c.conn feed [gc_session_initiate s$n x$n@example.com/r $ROOM]
            }
            gc_error_condition [lindex [c.conn get_written] end]
        } finally { set ::tacky_groupcall::MAX_HELD 16 }
    } -result item-not-found

# Audit N5: anyone can send an initiate naming the call, so senders not in
# the room share MAX_HELD_UNSEEN slots, one each, and an occupant still
# preparing is held whatever they sent.
test groupcall-held-strangers-cannot-crowd-out-occupants {senders not in the room hold at most MAX_HELD_UNSEEN slots, one per account; an occupant preparing is still held} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set n 0
        foreach who {x1 x2 x3 x4 x5} {
            c.conn feed [gc_session_initiate s-$who $who@example.com/r $ROOM si[incr n]]
        }
        c.conn feed [gc_session_initiate s-x1b x1@example.com/other $ROOM si[incr n]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM si[incr n]]
        lmap i {1 2 3 4 5 6 7} {
            set w [gc_written_id si$i]
            expr {$w eq "" ? "held" : [gc_error_condition $w]}
        }
    } -result {held held held held item-not-found item-not-found held}

# Audit N7: the held initiate is matched to the participant's presence with
# both JIDs normalised.
test groupcall-held-initiate-released-across-case {a held initiate is taken up when the room writes the sender's real JID in another case} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid Bob@Example.COM/desk -preparing 1]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        set before [gc_written_id si1]
        c.conn feed [gc_presence bob -jid Bob@Example.COM/desk -contents [list audio [list $OPUS_111]]]
        list $before [xsearch [gc_written_id si1] -get @type] [gc_sid_of bob]
    } -result {{} result bob-sid}

test groupcall-leave-refuses-held {leaving refuses what is held} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        c.groupcall leave -jid $ROOM
        gc_error_condition [gc_written_id si1]
    } -result item-not-found

# Two who announce at once each see the other only once announced, and by
# the joiner rule each waits for the other: the one with the lower real JID
# calls after EXPECT_MS, the other after twice that.
test groupcall-simultaneous-announce-still-connects {a peer announcing after us who never calls is called after the wait} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 20
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        set before [gc_sid_of bob]
        # bob@... sorts before user@..., so we wait twice EXPECT_MS.
        gc_wait 25
        set early [gc_sid_of bob]
        gc_wait 40
        list $before $early [expr {[gc_sid_of bob] ne ""}] \
            [dict get [lindex [c.calls list] 0] peer] [dict get [lindex [c.calls list] 0] direction]
    } -result [list {} {} 1 bob@example.com outgoing]

test groupcall-peer-who-calls-is-not-called {a peer announcing after us who calls in time is not called as well} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 20
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        gc_wait 60
        lmap row [c.calls list] { dict get $row direction }
    } -result incoming

# Both dialled anyway: XEP-0166's lower sid wins, one leg per pair.
test groupcall-crossing-initiate-supersedes-ours {their initiate crossing our unanswered leg replaces it, quietly} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 20
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        gc_wait 60
        set ours [gc_sid_of bob]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        list [xsearch [gc_written_id si1] -get @type] \
            [lmap row [c.calls list] { dict get $row sid }] \
            [expr {$ours ne "" && $ours ne "bob-sid"}] [gc_nicks_left]
    } -result {result bob-sid 1 {}}

test groupcall-crossing-initiate-loses-to-a-lower-sid {a crossing initiate with a higher sid than our sent one is refused as a tie-break} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 20
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        gc_wait 60
        set ours [gc_sid_of bob]
        gc_answer_extdisco
        mockmedia::drive localDescription [gc_pc_of $ours] [gc_offer_sdp] offer
        # tk-... sorts below zz-...: ours is the lower and stays.
        c.conn feed [gc_session_initiate zz-sid $BOB $ROOM]
        list [gc_error_condition [gc_written_id si1]] \
            [expr {[lmap row [c.calls list] { dict get $row sid }] eq [list $ours]}]
    } -result {conflict 1}

# A peer whose side of a leg failed at once (a DTLS handshake that died)
# dials again while ours still waits on ICE: the new leg replaces ours.
test groupcall-redial-replaces-a-leg-not-up {a new initiate from a peer whose leg with us is not up yet replaces it, quietly} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_session_initiate bob-sid $BOB $ROOM]
        c.conn feed [gc_session_initiate bob-sid2 $BOB $ROOM si2]
        list [xsearch [gc_written_id si2] -get @type] \
            [lmap row [c.calls list] { dict get $row sid }] [gc_nicks_left]
    } -result {result bob-sid2 {}}

# A backend that opens the camera per pc (no sharedCapture; datachannel
# before 1.2.0): the first leg gets it, the others only receive, and the
# user is told once.
test groupcall-no-shared-capture-warns {a video join on a backend without sharedCapture warns and still announces video} \
    {*}$groupcall_env -body {
        mockmedia::capabilities {
            audioDevices 1 audioVolume 1 cameras 1 videoDevice 1 videoChannel 1
            autoAnswer 1 sdpSanitize 1 trickleIce 1 audioCalls 1 videoCalls 1
        }
        ::tacky::media open mock
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        list [lmap e [gc_event_args <Warning>] { dict get $e -reason }] \
            [dict keys [gc_payloads [gc_muji_written]]]
    } -result {{{this media backend sends the camera to one participant at most}} {audio video}}

# A client torn down with a question to a room unanswered: an offline one is
# answered on idle, which must not reach a groupcall that is gone.
test groupcall-teardown-cancels-pending-timers {destroying the module leaves no timer of its own behind} \
    {*}$groupcall_env -body {
        c iq live 0
        c.groupcall Liveness call@muc.example.com
        c.groupcall join -allow_clear 1 -jid other@muc.example.com
        set gc [c.groupcall info vars Rooms]
        set ns [namespace qualifiers $gc]
        set before [llength [lmap id [tacky::clock after info] {
            if {[lindex [tacky::clock after info $id] 0 0] ne "${ns}::my"} continue; set id}]]
        c.groupcall destroy
        set after_ [llength [lmap id [tacky::clock after info] {
            if {[lindex [tacky::clock after info $id] 0 0] ne "${ns}::my"} continue; set id}]]
        list [expr {$before > 0}] $after_
    } -result {1 0}

# A leg that ends while both still announce the call is dialled again, the
# lower real JID first (bob@ sorts before user@, so we wait twice EXPECT_MS),
# each try waiting twice as long as the last, MAX_REDIALS in a row.
test groupcall-failed-leg-is-redialled {a leg that ends with both still in the call is dialled again after the wait} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 10
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set first [gc_sid_of bob]
        c.conn feed [j iq -type set -from $BOB -to user@test.example.com/res -id t1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $first {
                j reason { j connectivity-error }
            }
        }]
        set gone [llength [c.calls list]]
        gc_wait 40
        set again [lmap row [c.calls list] { dict get $row sid }]
        list $gone [llength $again] [expr {[lindex $again 0] ne $first}] \
            [lmap e [gc_event_args <PeerJoined>] { dict get $e -nick }]
    } -result {0 1 1 {bob bob}}

test groupcall-redials-are-bounded {a peer that never answers is dialled MAX_REDIALS times, then left to call us} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 5
        set ::tacky_groupcall::MAX_REDIALS 2
        try {
            gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
            c.groupcall join -allow_clear 1 -jid $ROOM
            gc_echo_preparing
            foreach round {1 2 3} {
                set sid [lindex [c.calls list] 0 1]
                if {$sid ne ""} { c.calls hangup -sid $sid -reason connectivity-error }
                foreach row [c.calls list] { c.calls hangup -sid [dict get $row sid] }
                gc_wait 80
            }
            llength [gc_event_args <PeerJoined>]
        } finally { set ::tacky_groupcall::MAX_REDIALS 3 }
    } -result 3

test groupcall-left-peer-is-not-redialled {a leg that ends because the peer left the call is not dialled again} \
    {*}$groupcall_env -body {
        set ::tacky_groupcall::EXPECT_MS 5
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence bob -jid $BOB]
        gc_wait 60
        list [llength [gc_event_args <PeerJoined>]] [llength [c.calls list]]
    } -result {1 0}

# The review's HIGH-1: anyone in a chat may post a call invite naming any
# room; start must not take our microphone there.
test groupcall-start-ignores-a-persistent-room {start in a chat whose newest invite names a room that is no hosted call makes a call of its own} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room trap@muc.example.com]
        set ::gc_room_features {muc_persistent muc_open muc_public}
        try {
            c.groupcall start -allow_clear 1 -chat $ROOM?join
            gc_answer_room trap@muc.example.com there
        } finally { set ::gc_room_features {muc_temporary muc_membersonly muc_nonanonymous muc_hidden} }
        set joined [jid bare [gc_last_join]]
        list [expr {$joined ne "trap@muc.example.com"}] [jid domain $joined] \
            [dict exists [lindex [gc_call_rows $ROOM?join] 0 1] live]
    } -result {1 muc.example.com 0}

test groupcall-start-ignores-a-foreign-service {start never asks or follows a room on a service the chat could not have used} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room trap@mallory.example]
        c.groupcall start -allow_clear 1 -chat $ROOM?join
        list [llength [gc_disco_asks trap@mallory.example]] \
            [expr {[jid bare [gc_last_join]] ne "trap@mallory.example"}] \
            [dict exists [lindex [gc_call_rows $ROOM?join] 0 1] live]
    } -result {0 1 0}

test groupcall-in-room-call-liveness-from-presence {a call held in a room we are in reads live from its presence, not the room's disco#info} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_call_invite $ROOM/bob groupchat -room $ROOM]
        set before [dict get [lindex [gc_call_rows $ROOM?join] 0 1] live]
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        list $before [dict get [lindex [gc_call_rows $ROOM?join] 0 1] live] \
            [llength [gc_disco_asks $ROOM]]
    } -result {0 1 0}

# The review's MEDIUM-2: a leave then a quick rejoin, with the leave's echo
# arriving after the rejoin's <preparing/> went out.
test groupcall-stale-leave-echo-spares-the-rejoin {the echo of a leave that lands during the next join does not end it} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res \
            -contents [list audio [list $OPUS_111]]]
        c.groupcall leave -jid $ROOM
        c.groupcall join -allow_clear 1 -jid $ROOM
        # The old leave's muji-less echo.
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        set still [c.groupcall in_call -jid $ROOM]
        gc_echo_preparing
        list $still [c.groupcall status -jid $ROOM]
    } -result {1 {active 0 joined 1 count 0 mode mesh}}

test groupcall-other-device-clear-forgets-muji {a call ended by another device's clear leaves no <muji/> on our later presence} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        c muc status -jid $ROOM -show away
        gc_muji_written
    } -result {}

test groupcall-room-left-forgets-muji {a call ended by a fresh stream leaves no <muji/> for the room's next presence} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn fire_ready 0
        c muc status -jid $ROOM -show away
        gc_muji_written
    } -result {}

# The review's MEDIUM-3: muc renames us with a 303 and no <Unavailable>.
test groupcall-own-nick-change-counts-once {renaming ourselves in a call keeps one entry for us} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res \
            -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res \
            -type unavailable -codes 303 -nick2 me2]
        c.conn feed [gc_presence me2 -self 1 -jid user@test.example.com/res \
            -contents [list audio [list $OPUS_111]]]
        list [dict get [c.groupcall status -jid $ROOM] count] \
            [lmap p [c.groupcall participants -jid $ROOM] { dict get $p nick }]
    } -result {1 me2}

# -- <State> -------------------------------------------------------------------

# Every <State> so far, as dicts without the dashes or -acc.
proc gc_states {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "groupcall" || [lindex $e 1] ne "<State>"} continue
        set st {}
        dict for {k v} [dict remove [lrange $e 2 end] -acc] {
            dict set st [string range $k 1 end] $v
        }
        lappend out $st
    }
    return $out
}

# The newest <State>, once this turn's have gone out.
proc gc_state {} {
    update idletasks
    return [lindex [gc_states] end]
}

# The fields of one participant in a state, by nick.
proc gc_who {state nick} {
    foreach p [dict get $state participants] {
        if {[dict get $p nick] eq $nick} { return $p }
    }
    return ""
}

proc gc_legs {state} {
    set out {}
    foreach p [dict get $state participants] {
        lappend out [dict get $p nick] [dict get $p leg]
    }
    return [lsort -stride 2 $out]
}

test groupcall-state-banner {a call in a room of ours we are not in is idle, with who is in it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -preparing 1]
        c.conn feed [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111] video [list $VP8_96]]]
        set st [gc_state]
        list [dict get $st jid] [dict get $st chat] [dict get $st hosted] \
            [dict get $st phase] [dict get $st count] \
            [gc_who $st bob] [dict get [gc_who $st carol] joined]
    } -result [list $ROOM $ROOM 0 idle 1 \
        {nick bob jid bob@example.com joined 1 video 1 leg expected reason {} warning {} stream {} audio_muted 0 video_muted 0} 0]

test groupcall-state-nothing-to-show {a room with no call in it has no state} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [gc_presence carol -jid $CAROL]
        list [gc_state] [c.groupcall get]
    } -result {{} {}}

test groupcall-state-joining-then-live {join is joining until we announce, then live since then, with the self-view} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        set joining [gc_state]
        set before [clock microseconds]
        gc_echo_preparing
        set live [gc_state]
        list [dict get $joining phase] [dict get $joining video] [dict get $joining camera] \
            [dict get $live phase] [expr {[dict get $live since] >= $before}] \
            [dict get $live count] [dict exists [dict get $live preview] name]
    } -result {joining 1 1 live 1 0 1}

test groupcall-state-legs {each participant's leg follows its calls events} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        set out [list [gc_legs [gc_state]]]
        c emit calls <Active> -sid $sid -since 1
        lappend out [dict get [gc_who [gc_state] bob] leg]
        c emit calls <Warning> -sid $sid -reason "media path interrupted"
        lappend out [dict get [gc_who [gc_state] bob] warning]
        c emit calls <VideoTrack> -sid $sid -mid video -direction incoming -name /tmp/tv-bob
        lappend out [dict get [gc_who [gc_state] bob] stream]
        c emit calls <Active> -sid $sid -since 1
        lappend out [dict get [gc_who [gc_state] bob] warning]
        c emit calls <Failed> -sid $sid -reason "media path failed (ICE/DTLS)"
        set bob [gc_who [gc_state] bob]
        lappend out [dict get $bob leg] [dict get $bob reason] [dict get $bob stream] \
            [dict get [gc_who [gc_state] carol] leg]
    } -result {{bob connecting carol connecting} active {media path interrupted} /tmp/tv-bob {} failed {media path failed (ICE/DTLS)} {} connecting}

test groupcall-state-leg-ended-then-new {a leg the peer hung up is ended while they stay; their next leg starts over} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c emit calls <Active> -sid $sid -since 1
        c emit calls <Ended> -sid $sid
        set ended [gc_who [gc_state] bob]
        c.conn feed [gc_session_initiate sid-again $BOB $ROOM]
        set again [gc_who [gc_state] bob]
        list [dict get $ended leg] [dict get $ended reason] [dict get $again leg]
    } -result {ended {} connecting}

test groupcall-state-leg-stream-host {on the host backend a leg's stream is the track id} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        c emit calls <VideoTrack> -sid $sid -mid 1 -direction incoming -id t7
        dict get [gc_who [gc_state] bob] stream
    } -result {t7}

test groupcall-state-peer-mute {a participant's XEP-0167 mute on our leg with them (calls <PeerState>) is their row's audio_muted and video_muted} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set sid [gc_sid_of bob]
        set out [list [dict filter [gc_who [gc_state] bob] key *_muted]]
        c emit calls <PeerState> -sid $sid -held 0 -audio_muted 1 -video_muted 1
        lappend out [dict filter [gc_who [gc_state] bob] key *_muted]
        c emit calls <PeerState> -sid $sid -held 0 -audio_muted 0 -video_muted 1
        lappend out [dict filter [gc_who [gc_state] bob] key *_muted]
    } -result {{audio_muted 0 video_muted 0} {audio_muted 1 video_muted 1} {audio_muted 0 video_muted 1}}

# Every <AudioLevels> so far, without -acc.
proc gc_levels {} {
    lmap e [gc_events] {
        if {[lindex $e 0] ne "<AudioLevels>"} continue
        lrange $e 1 end
    }
}

test groupcall-audio-levels {while we are in the call each leg's audio level (tacky::media audioLevel of its pc) is <AudioLevels> at most every LEVEL_MS and only when it changed: ours, and each participant's whose level is known; nothing while nothing is known, nothing after we left} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        # Each leg asked for its own STUN/TURN services: answered, the pcs come.
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "iq"
                    && [xsearch $w services -ns urn:xmpp:extdisco:2 -get node] ne ""} {
                c.conn feed [j iq -type result -from test.example.com \
                    -to user@test.example.com -id [xsearch $w -get @id] {
                    j services -ns urn:xmpp:extdisco:2
                }]
            }
        }
        set ms $::tacky_groupcall::LEVEL_MS
        gc_wait [expr {$ms + 50}]
        set out [list [llength [gc_levels]]]
        mockmedia::level [gc_pc_of [gc_sid_of bob]] 0.3 0.512
        gc_wait [expr {$ms + 50}]
        gc_wait [expr {$ms + 50}]
        lappend out [gc_levels]
        mockmedia::level [gc_pc_of [gc_sid_of carol]] 0.3 0.05
        gc_wait [expr {$ms + 50}]
        lappend out [lindex [gc_levels] end] [llength [gc_levels]]
        c.groupcall leave -jid $ROOM
        mockmedia::level [gc_pc_of [gc_sid_of bob]] 0.9 0.9
        gc_wait [expr {2 * $ms + 50}]
        lappend out [llength [gc_levels]]
    } -result [list 0 [list [list -jid $ROOM -self 0.30 -levels {{nick bob jid bob@example.com level 0.51}}]] \
        [list -jid $ROOM -self 0.30 -levels {{nick bob jid bob@example.com level 0.51} {nick carol jid carol@example.com level 0.05}}] 2 2]

test groupcall-state-a-leg-not-ours-is-no-news {calls events of a sid no group call holds leave the state alone} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_state
        set n [llength [gc_states]]
        c emit calls <Active> -sid not-a-leg -since 1
        c emit calls <VideoTrack> -sid not-a-leg -mid 1 -direction incoming -id t1
        gc_state
        expr {[llength [gc_states]] - $n}
    } -result 0

test groupcall-state-hidden-jid {a participant the room hides is in the call, unreachable} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        set st [gc_state]
        set bob [gc_who $st bob]
        list [dict get $bob jid] [dict get $bob leg] [dict get $bob reason] \
            [string match "bob: JID hidden*" [dict get $st warning]]
    } -result {{} failed {the room hides their address} 1}

test groupcall-state-peer-leaves {a participant leaving the call leaves the state} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]] \
            [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_state
        c.conn feed [gc_presence bob -jid $BOB]
        set st [gc_state]
        list [gc_legs $st] [dict get $st count]
    } -result {{carol connecting} 1}

test groupcall-state-leave-with-others {our leave is one ended state, then the banner again} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_state
        set n [llength [gc_states]]
        c.groupcall leave -jid $ROOM
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        gc_state
        set after [lrange [gc_states] $n end]
        list [lmap s $after { dict get $s phase }] [dict get [lindex $after 0] reason] \
            [dict get [lindex $after end] count] [gc_legs [lindex $after end]]
    } -result {{ended idle} {} 1 {bob expected}}

test groupcall-state-ended-comes-before-left {the ended state reaches the host ahead of <Left>, with the call's video and time} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        set since [dict get [gc_state] since]
        set ::_emitted {}
        c.groupcall leave -jid $ROOM
        set names [lmap e $::_emitted {
            expr {[lindex $e 0] eq "groupcall" ? [lindex $e 1] : [continue]}
        }]
        set ended [lindex [gc_states] 0]
        list [lrange $names 0 1] [dict get $ended phase] [dict get $ended video] \
            [dict get $ended camera] [expr {[dict get $ended since] == $since}] \
            [dict get $ended participants]
    } -result {{<State> <Left>} ended 1 1 1 {}}

test groupcall-state-leave-alone {leaving a call nobody else is in: ended, then the empty one that says drop it} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        gc_state
        set n [llength [gc_states]]
        c.groupcall leave -jid $ROOM
        c.conn feed [gc_presence me -self 1 -jid user@test.example.com/res]
        gc_state
        set after [lrange [gc_states] $n end]
        list [lmap s $after { dict get $s phase }] \
            [dict get [lindex $after end] count] [dict get [lindex $after end] participants] \
            [c.groupcall get]
    } -result {{ended idle} 0 {} {}}

test groupcall-state-failed-join {a hosted call that is over: joining, then one ended state saying why} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call1@muc.example.com -chat bob@example.com -video 1
        set joining [gc_state]
        set join [gc_last_join]
        c.conn feed [j presence -from $join -type error {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        gc_state
        list [dict get $joining phase] [dict get $joining hosted] [dict get $joining chat] \
            [dict get $joining video] \
            [lmap s [gc_states] { dict get $s phase }] \
            [lsearch -inline -all [lmap s [gc_states] { dict get $s reason }] ?*]
    } -result {joining 1 bob@example.com 1 {joining ended idle} {{the call has ended}}}

test groupcall-state-camera {set_video turns the camera field, not video} \
    {*}$groupcall_env -body {
        gc_room
        c.groupcall join -allow_clear 1 -jid $ROOM -video 1
        gc_echo_preparing
        c.groupcall set_video -jid $ROOM -on 0
        set st [gc_state]
        list [dict get $st video] [dict get $st camera]
    } -result {1 0}

test groupcall-state-once-per-turn {a burst of changes is one state, and no change is none} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        gc_state
        set n [llength [gc_states]]
        c.conn feed [gc_presence carol -jid $CAROL -preparing 1]
        c.conn feed [gc_presence carol -jid $CAROL -contents [list audio [list $OPUS_111]]]
        c.conn feed [gc_presence dave -jid dave@example.com/x -contents [list audio [list $OPUS_111]]]
        gc_state
        set burst [expr {[llength [gc_states]] - $n}]
        # Not about the call: an occupant without <muji> arriving.
        c.conn feed [gc_presence erin -jid erin@example.com/x]
        gc_state
        list $burst [expr {[llength [gc_states]] - $n}] [dict get [gc_state] count]
    } -result {1 1 3}

test groupcall-state-get {get is the state as it stands, and -chat narrows it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        set st [gc_state]
        list [expr {[c.groupcall get] eq [list $st]}] \
            [expr {[c.groupcall get -jid $ROOM] eq [list $st]}] \
            [expr {[c.groupcall get -chat $ROOM?join] eq [list $st]}] \
            [c.groupcall get -chat nobody@example.com] \
            [c.groupcall get -jid other@muc.example.com]
    } -result {1 1 1 {} {}}

test groupcall-state-disconnect-drops-the-banner {a stream gone takes the banner with it: the empty state that says drop it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        gc_state
        set n [llength [gc_states]]
        c bus publish <Disconnect>
        set st [gc_state]
        list [expr {[llength [gc_states]] - $n}] [dict get $st phase] [dict get $st count] \
            [dict get $st participants] [c.groupcall get]
    } -result {1 idle 0 {} {}}

test groupcall-state-json {<State> and get reach the host typed: bools, numbers, the preview an object, the participants objects} \
    -setup {package require tacky::core::wire} -body {
        set st {jid r@muc.example.com chat r@muc.example.com hosted 0 phase live reason {}
            warning {} since 1700000000000000 video 1 camera 0 muted 1 preview {name /tmp/tv-1}
            count 2 participants {{nick bob jid bob@example.com joined 1 video 0
                leg active reason {} warning {} stream {} audio_muted 1 video_muted 0}}}
        set want {{"jid":"r@muc.example.com","chat":"r@muc.example.com","hosted":false,"phase":"live","reason":"","warning":"","since":1700000000000000,"video":true,"camera":false,"muted":true,"preview":{"name":"/tmp/tv-1"},"count":2,"participants":[{"nick":"bob","jid":"bob@example.com","joined":true,"video":false,"leg":"active","reason":"","warning":"","stream":"","audio_muted":true,"video_muted":false}]}}
        list [expr {[::tacky::core::wire::jsonify convert groupcall/<State> $st] eq $want}] \
            [expr {[::tacky::core::wire::jsonify convert groupcall/get [list $st]] eq "\[$want\]"}] \
            [::tacky::core::wire::jsonify convert groupcall/<State> [dict replace $st preview {} participants {}]]
    } -result {1 1 {{"jid":"r@muc.example.com","chat":"r@muc.example.com","hosted":false,"phase":"live","reason":"","warning":"","since":1700000000000000,"video":true,"camera":false,"muted":true,"preview":{},"count":2,"participants":[]}}}

# -- The client going (tacky_client shutdown) ---------------------------------

test groupcall-shutdown-leaves {the client going leaves the call while the link is up: the presence clear and the legs' terminates go out before the close} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB -contents [list audio [list $OPUS_111]]]
        c.groupcall join -allow_clear 1 -jid $ROOM
        gc_echo_preparing
        c.conn clear
        c shutdown "account disabled"
        set tags {}
        foreach w [c.conn get_written_before_close] {
            if {[dict get $w tag] eq "presence"} {
                lappend tags [expr {[xsearch $w muji -get node] eq "" ? "presence-clear" : "presence-muji"}]
            } elseif {[xsearch $w jingle -get node] ne ""} {
                lappend tags [xsearch $w jingle -get @action]
            }
        }
        list [lsort -unique $tags] [lsearch -inline [gc_events] {<Left>*}] \
            [c.groupcall list] [llength [c.calls list]]
    } -result [list {presence-clear session-terminate} [list <Left> -jid $ROOM -reason "account disabled" -chat $ROOM] {} 0]

test groupcall-shutdown-while-entering-hosted-room {a hosted call still being entered is reported left, and its room left} \
    {*}$groupcall_env -body {
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat bob@example.com
        c.conn clear
        c shutdown "account disabled"
        set left [lsearch -inline [gc_events] {<Left>*}]
        set presence [lmap w [c.conn get_written_before_close] {
            expr {[dict get $w tag] eq "presence" ? [xsearch $w -get @type] : [continue]}
        }]
        list $left $presence [c.groupcall list]
    } -result [list [list <Left> -jid call@muc.example.com -reason "account disabled" -chat bob@example.com] unavailable {}]

# -- A start given up before its room is made (issue #164) --------------------------

# `start` in a group chat (or, $chat, a contact's), stopped at $at -- asked
# (the newest call's room not answered yet), service (our server's services
# not known), entering, form, config (the room's making, step by step) --
# then $how runs, and every answer comes after all.
proc gc_dropped_start {at how} {
    set chat [expr {$at eq "service" ? "bob@example.com" : "$::ROOM?join"}]
    gc_room [gc_presence bob -jid $::BOB]
    # Its question to that room stays open: nothing written is cleared after.
    if {$at eq "asked"} {
        c.conn feed [gc_call_invite $::ROOM/bob groupchat -id inv9 -room call@muc.example.com]
    }
    c.conn feed [j message -from carol@example.com/phone -to user@test.example.com -type chat {
        j propose -ns urn:xmpp:jingle-message:0 -id one-to-one {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
        }
    }]
    c.groupcall start -allow_clear 1 -chat $chat
    set steps {
        asked { gc_answer_room call@muc.example.com there }
        service {
            foreach {ns payload} {
                items {j item -jid conference.test.example.com}
                info {j identity -category conference -type text}
            } {
                foreach w [lreverse [c.conn get_written]] {
                    if {[xsearch $w query -ns http://jabber.org/protocol/disco#$ns -get node] eq ""} continue
                    c.conn feed [j iq -type result -id [xsearch $w -get @id] -from [xsearch $w -get @to] {
                        j query -ns http://jabber.org/protocol/disco#$ns $payload
                    }]
                    break
                }
            }
        }
        entering {
            set to [gc_last_join]
            if {$to ne ""} {
                set call [jid bare $to]
                c.conn feed [gc_presence [jid resource $to] -room $call -self 1 \
                    -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
            }
        }
        form { if {$to ne ""} { gc_owner_reply $call [gc_owner_form] } }
        config { if {$to ne ""} { gc_owner_reply $call "" } }
    }
    if {$at ne "asked"} { set steps [dict remove $steps asked] }
    if {$at ne "service"} { set steps [dict remove $steps service] }
    set given 0
    dict for {step script} $steps {
        if {$step eq $at} { eval $how; set given 1 }
        eval $script
    }
    update
    if {!$given} { error "$at never came" }
    set made [expr {$to ne ""}]
    set left 0
    if {$made} {
        foreach w [gc_written_to $call] {
            if {[dict get $w tag] eq "presence" && [xsearch $w -get @type] eq "unavailable"} { set left 1 }
        }
    }
    set muji 0
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "presence" && [xsearch $w muji -ns $::NS_MUJI -get node] ne ""} { incr muji }
    }
    set invites [llength [lmap w [c.conn get_written] {
        if {[dict get $w tag] ne "message" || ![llength [xsearch $w invite -ns urn:xmpp:call-invites:0]]} continue
        set w
    }]]
    list [lmap e [gc_event_args <StartFailed>] { dict get $e -reason }] [llength [gc_event_args <Started>]] \
        $invites $muji [expr {$made && [c.groupcall in_call -jid $call]}] [expr {$made == $left}]
}

foreach at {asked service entering form config} {
    test groupcall-start-dropped-by-answering-a-call-$at \
        "a one-to-one call answered while a group call is being started (at: $at): the group call does not come up beside it, no invite and no <muji/> go out, a room made meanwhile is left, and <StartFailed> says why" \
        {*}$groupcall_env -body {
            gc_dropped_start $at { c calls accept -sid one-to-one }
        } -result {{{another call was answered}} 0 0 0 0 1}

    test groupcall-start-dropped-by-leave-$at \
        "groupcall leave on the chat gives up a group call being started there (at: $at)" \
        {*}$groupcall_env -body {
            gc_dropped_start $at { c.groupcall leave -jid $chat }
        } -result {left 0 0 0 0 1}
}

test groupcall-start-dropped-by-placing-a-call {a one-to-one call placed while a group call is being started: the group call does not come up} \
    {*}$groupcall_env -body {
        gc_dropped_start form { c calls start -to carol@example.com }
    } -result {{{another call was started}} 0 0 0 0 1}

test groupcall-start-dropped-by-a-lost-stream {the stream lost while a group call is being started: it does not come up on the next one} \
    {*}$groupcall_env -body {
        gc_dropped_start asked { c bus publish <Disconnect> }
    } -result {disconnected 0 0 0 0 1}

test groupcall-start-again-gives-one-call {start twice in a chat, then both rooms made: one call, one invite; another chat's leave does not touch it} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        set rooms {}
        foreach n {1 2} {
            c.groupcall start -allow_clear 1 -chat $ROOM?join
            lappend rooms [gc_last_join]
        }
        c.groupcall leave -jid bob@example.com
        foreach to $rooms {
            set call [jid bare $to]
            c.conn feed [gc_presence [jid resource $to] -room $call -self 1 \
                -jid user@test.example.com/res -role moderator -affiliation owner -codes 201]
            gc_owner_reply $call [gc_owner_form]
            gc_owner_reply $call ""
        }
        list [llength [gc_event_args <Started>]] [llength [gc_event_args <StartFailed>]] \
            [lmap to $rooms { c.groupcall in_call -jid [jid bare $to] }]
    } -result {1 0 {0 1}}

test groupcall-join-dropped-by-answering-a-call {a one-to-one call answered while a hosted call's room is being entered: the join goes no further, and the room is left} \
    {*}$groupcall_env -body {
        gc_room [gc_presence bob -jid $BOB]
        c.conn feed [j message -from carol@example.com/phone -to user@test.example.com -type chat {
            j propose -ns urn:xmpp:jingle-message:0 -id one-to-one {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
        }]
        c.groupcall join -allow_clear 1 -jid call@muc.example.com -chat $ROOM?join
        c calls accept -sid one-to-one
        gc_in_hosted call@muc.example.com
        list [lmap e [gc_event_args <Left>] { dict get $e -reason }] [c.groupcall in_call -jid call@muc.example.com] \
            [gc_muji_written] [xsearch [lindex [gc_written_to call@muc.example.com] end] -get @type]
    } -result {{{another call was answered}} 0 {} unavailable}
