# Unit tests for XEP-0482 invites to a direct Jingle session (since 1.3.0:
# callinvites.tcl ParseCallInvite, calls.tcl OnInviteRing, AnswerInvite,
# OnInviteRetracted): <invite><jingle sid jid?/></invite> stored as a
# call_invite row with its sid and no room, ringing as calls <Incoming>,
# answered by calls accept and reject with XEP-0482's <accept/> and
# <reject/>, its session-initiate taken as after a proceed, and the
# inviter's retract stopping the ring. Runs against tacky::mockrtc.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set inv_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set INV_PEER peer@example.com/phone
set INV_NS_CAT urn:xmpp:jingle:apps:category:0
set NS_RTP urn:xmpp:jingle:apps:rtp:1

mockrtc::install

# The peer's session-initiate: audio, and video unless $video is 0, the
# video's description carrying the categories $cats.
proc inv_initiate {sid {video 1} {cats {}}} {
    j iq -type set -from $::INV_PEER -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid {
            j content -creator initiator -name audio -senders both {
                j description -ns $::NS_RTP -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                }
            }
            if {$video} {
                j content -creator initiator -name video -senders both {
                    j description -ns $::NS_RTP -media video {
                        foreach n $cats { j category -ns $::INV_NS_CAT -name $n }
                        j payload-type -id 96 -name VP8 -clockrate 90000
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                    }
                }
            }
        }
    }
}

proc inv_extdisco {} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"} { set id [xsearch $w -get @id] }
    }
    if {$id eq ""} return
    c.conn feed [j iq -type result -from test.example.com -to user@test.example.com -id $id {
        j services -ns urn:xmpp:extdisco:2
    }]
}


set NS_CI urn:xmpp:call-invites:0

# The peer's invite $id to the Jingle session $sid, its <jingle/> naming
# $jid when that is not "", delayed (the server held it) when $delayed.
proc inv_invite {id sid {jid ""} {video 0} {delayed 0}} {
    j message -type chat -id m-$id -from $::INV_PEER -to user@test.example.com/res {
        j invite -ns $::NS_CI -id $id -video [expr {$video ? "true" : "false"}] {
            if {$jid ne ""} { j jingle -ns $::NS_CI -sid $sid -jid $jid } else { j jingle -ns $::NS_CI -sid $sid }
        }
        # Ten minutes ago, inside the offline floor (the session's start
        # less 30 days): a fixed date fell out of it a month on, and the
        # stamp was no longer believed.
        if {$delayed} {
            j delay -ns urn:xmpp:delay -from test.example.com \
                -stamp [clock format [expr {[tacky::clock seconds] - 600}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        }
    }
}
proc inv_rows {} {
    set out {}
    foreach m [dict get [c message messagestore get latest peer@example.com] messages] {
        set ct [dict get $m content]
        if {[dict get $ct type] ne "call_invite"} continue
        lappend out [list [dict get $ct id] [dict get $ct room] [dict getdef $ct sid ""] \
            [dict get $ct state] [dict get $ct body]]
    }
    return $out
}
proc inv_named {name} {
    lmap e [calls_events] { if {[lindex $e 0] ne $name} continue; set e }
}
# What was written to the peer's bare JID: {tag of its call-invites child, id, its <jingle/>'s sid and jid}.
proc inv_answers {} {
    set out {}
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne "peer@example.com"} continue
        set el [lindex [xsearch $w * -ns $::NS_CI] 0]
        if {$el eq ""} continue
        lappend out [list [dict get $el tag] [xsearch $el -get @id] \
            [xsearch $el jingle -ns $::NS_CI -get @sid] [xsearch $el jingle -ns $::NS_CI -get @jid]]
    }
    return $out
}
# The type of our answer to the IQ with id $id.
proc inv_ack {id} {
    set t ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id} { set t [xsearch $w -get @type] }
    }
    return $t
}
proc inv_jmi {} {
    lmap w [c.conn get_written] {
        if {[dict get $w tag] ne "message" || ![llength [xsearch $w * -ns urn:xmpp:jingle-message:0]]} continue
        set w
    }
}

test invite-a-jingle-invite-is-a-call-invite-row-that-rings \
    {the peer's live <invite><jingle sid/></invite> is a call_invite row with its sid and no room (body "Video call") and rings as calls <Incoming>, the call ringing with that sid; no JMI goes back} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv1 tk-j1 "" 1]
        list [inv_rows] [inv_named <Incoming>] [dict get [dict get [calls_state] tk-j1] state] [llength [inv_jmi]]
    } -result {{{inv1 {} tk-j1 pending {Video call}}} {{<Incoming> -sid tk-j1 -from peer@example.com -video 1}} ringing 0}

test invite-accept-answers-and-takes-the-initiate \
    {accept sends XEP-0482's <accept id><jingle sid/></accept> to the chat (no <proceed/>), the row reads joined, and the peer's session-initiate with that sid is taken and handed to the backend} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv2 tk-j2]
        c.calls accept -sid tk-j2
        set answers [inv_answers]
        set jmi [llength [inv_jmi]]
        c.conn feed [inv_initiate tk-j2 0]
        set ack [inv_ack si1]
        inv_extdisco
        list $answers $jmi [lindex [inv_rows] 0 3] $ack [llength [mockrtc::calls set-remote-description]]
    } -result {{{accept inv2 tk-j2 {}}} 0 joined result 1}

test invite-an-initiate-before-accept-is-refused \
    {a session-initiate for an invite's sid that we did not accept is out-of-order, as one before a proceed is} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv3 tk-j3]
        c.conn feed [inv_initiate tk-j3 0]
        list [xsearch [calls_last_iq] -get @type] [dict get [dict get [calls_state] tk-j3] state]
    } -result {error ringing}

test invite-reject-answers-and-declines \
    {reject sends <reject id/>, the row reads declined and the call ends declined} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv4 tk-j4]
        c.calls reject -sid tk-j4
        list [inv_answers] [lindex [inv_rows] 0 3] [lrange [lindex [inv_named <Ended>] 0] 0 4] [dict exists [calls_state] tk-j4]
    } -result {{{reject inv4 {} {}}} declined {<Ended> -sid tk-j4 -outcome declined} 0}

foreach {verb state} {accept joined reject declined} {
    test invite-$verb-tells-the-row-again \
        "after $verb the invite's row is told again, once, as $state" \
        {*}$inv_env -body [string map [list @VERB@ $verb] {
            c.conn feed [inv_invite inv-t tk-t]
            set ::_emitted {}
            c.calls @VERB@ -sid tk-t
            lmap e $::_emitted {
                if {[lrange $e 0 1] ne {message <Edited>}} continue
                dict get [lrange $e 2 end] -message content state
            }
        }] -result $state
}

test invite-the-inviters-retract-stops-the-ring \
    {the inviter's <retract id/> ends the ringing call missed and the row reads missed} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv5 tk-j5]
        c.conn feed [j message -type chat -from $::INV_PEER -to user@test.example.com/res {
            j retract -ns $::NS_CI -id inv5
        }]
        list [lrange [lindex [inv_named <Ended>] 0] 0 4] [lindex [inv_rows] 0 3] [dict exists [calls_state] tk-j5]
    } -result {{<Ended> -sid tk-j5 -outcome missed} missed 0}

test invite-a-held-invite-does-not-ring \
    {an invite the server held (a <delay/>) is stored, pending, and rings nothing} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv6 tk-j6 "" 0 1]
        list [inv_rows] [inv_named <Incoming>] [dict exists [calls_state] tk-j6]
    } -result {{{inv6 {} tk-j6 pending Call}} {} 0}

test invite-the-jingle-jid-is-who-initiates \
    {an invite whose <jingle/> names another full JID: accept repeats the jid, the session-initiate from the inviter itself is refused service-unavailable (as any initiate we will not ring, since 1.3.0), and the named JID's is taken} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv7 tk-j7 peer@example.com/mixer]
        c.calls accept -sid tk-j7
        set answers [inv_answers]
        c.conn feed [inv_initiate tk-j7 0]
        set e [xsearch [calls_last_iq] error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
        c.conn clear
        set ::INV_PEER peer@example.com/mixer
        c.conn feed [inv_initiate tk-j7 0]
        set ::INV_PEER peer@example.com/phone
        list $answers $e [inv_ack si1]
    } -result {{{accept inv7 tk-j7 peer@example.com/mixer}} service-unavailable result}

test invite-one-call-at-a-time \
    {with a call ringing, a second invite is stored but does not ring} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv8 tk-j8]
        c.conn feed [inv_invite inv9 tk-j9]
        list [llength [inv_rows]] [llength [inv_named <Incoming>]] [dict exists [calls_state] tk-j9]
    } -result {2 1 0}

test invite-a-muji-invite-is-still-a-group-call \
    {an invite with <muji room/> (and a <jingle sid/> beside it) stays a group call invite: a room, no sid, no calls <Incoming>} \
    {*}$inv_env -body {
        c.conn feed [j message -type chat -id m-g -from $::INV_PEER -to user@test.example.com/res {
            j invite -ns $::NS_CI -id g1 -multi true {
                j muji -ns urn:xmpp:jingle:muji:0 -room call@muc.example.com
                j jingle -ns $::NS_CI -sid tk-g
            }
        }]
        list [inv_rows] [inv_named <Incoming>]
    } -result {{{g1 call@muc.example.com {} pending {Group call}}} {}}

test invite-a-jingle-jid-of-another-bare-jid-does-not-ring \
    {an invite whose <jingle jid/> names another account than the inviter (R13-XEP-1) is no call invite: no call_invite row, no <Incoming>, no call, and a session-initiate from the named JID with that sid is unknown-session} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv10 tk-j10 stranger@evil.example/x]
        set rows [inv_rows]
        set incoming [inv_named <Incoming>]
        set ::INV_PEER stranger@evil.example/x
        c.conn feed [inv_initiate tk-j10 0]
        set ::INV_PEER peer@example.com/phone
        list $rows $incoming [dict exists [calls_state] tk-j10] [inv_ack si1]
    } -result {{} {} 0 error}

# A carbon of our other device's XEP-0482 answer $tag (accept or reject)
# to invite $id in the peer's chat.
proc inv_own_answer {tag id sid} {
    j message -from user@test.example.com -to user@test.example.com/res {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id own-$id -from user@test.example.com/phone -to peer@example.com {
                    j $tag -ns $::NS_CI -id $id {
                        if {$tag eq "accept"} { j jingle -ns $::NS_CI -sid $sid }
                    }
                }
            }
        }
    }
}

test invite-our-other-devices-accept-stops-the-ring \
    {our other device's carbon-copied <accept id/> (R13-XEP-2) ends the ring here as answered elsewhere (other_device, no missed call), the row reads elsewhere, and accept here refuses: no second <accept/> goes out} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv11 tk-j11]
        c.conn feed [inv_own_answer accept inv11 tk-j11]
        set ended [lrange [lindex [inv_named <Ended>] 0] 0 4]
        set err [catch {c.calls accept -sid tk-j11}]
        list $ended [dict exists [calls_state] tk-j11] [lindex [inv_rows] 0 3] $err [inv_answers]
    } -result {{<Ended> -sid tk-j11 -outcome other_device} 0 elsewhere 1 {}}

test invite-our-other-devices-reject-stops-the-ring \
    {our other device's carbon-copied <reject id/> ends the ring here as other_device, the row reads declined} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv12 tk-j12]
        c.conn feed [inv_own_answer reject inv12 tk-j12]
        list [lrange [lindex [inv_named <Ended>] 0] 0 4] [dict exists [calls_state] tk-j12] [lindex [inv_rows] 0 3]
    } -result {{<Ended> -sid tk-j12 -outcome other_device} 0 declined}

test invite-a-ring-that-runs-out-is-missed \
    {an invite nobody answers: missed after the ring and told as missed, nothing sent (XEP-0482 has no word for it), its row still pending} \
    {*}$inv_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -reason] }}}
        set ::tacky_calls::RING_TIMEOUT_MS 30
        try {
            c.conn feed [inv_invite inv13 tk-j13]
            after 90 {set ::inv_t 1}; vwait ::inv_t
        } finally { set ::tacky_calls::RING_TIMEOUT_MS "" }
        list [lrange [lindex [inv_named <Ended>] 0] 0 4] $::missed [inv_answers] [llength [inv_jmi]] \
            [lindex [inv_rows] 0 3] [dict exists [calls_state] tk-j13]
    } -result {{<Ended> -sid tk-j13 -outcome missed} timeout {} 0 pending 0}

test invite-retracted-after-our-accept-is-missed \
    {the inviter takes the invite back after we accepted and before any session: the call ends missed; a retract naming another invite ends nothing} \
    {*}$inv_env -body {
        c.conn feed [inv_invite inv14 tk-j14]
        c.calls accept -sid tk-j14
        c.conn feed [j message -type chat -from $::INV_PEER -to user@test.example.com/res { j retract -ns $::NS_CI -id other }]
        set before [dict get [calls_state] tk-j14 state]
        c.conn feed [j message -type chat -from $::INV_PEER -to user@test.example.com/res { j retract -ns $::NS_CI -id inv14 }]
        list $before [lrange [lindex [inv_named <Ended>] 0] 0 4] [dict exists [calls_state] tk-j14]
    } -result {proceeded {<Ended> -sid tk-j14 -outcome missed} 0}

test invite-from-a-stranger-does-not-ring \
    {with calls_from_strangers off a stranger's invite rings nobody and gets no answer} \
    {*}$inv_env -body {
        tacky setting set -key messages_from_strangers -value 1
        tacky setting set -key calls_from_strangers -value 0
        c.conn feed [inv_invite inv15 tk-j15]
        list [inv_named <Incoming>] [inv_answers] [dict exists [calls_state] tk-j15]
    } -result {{} {} 0}

test invite-in-the-clear-in-a-sealed-chat-does-not-ring \
    {a chat a driver seals: an invite written in the clear there is nobody's, as a propose is not} \
    {*}$inv_env -body {
        c.calls AddDriver far [list apply {{verb args} { expr {$verb in {Claims Sealed}} }}] Far
        c.conn feed [inv_invite inv16 tk-j16]
        list [inv_named <Incoming>] [dict exists [calls_state] tk-j16]
    } -result {{} 0}

test invite-rings-on-over-a-new-stream \
    {an invite ringing as the stream was replaced rings on: accepted on the new one its <accept/> goes out} \
    {*}$inv_env -body {
        c.conn feed [inv_invite invc tk-jc]
        c.conn fire_ready 0
        c.calls accept -sid tk-jc
        list [inv_named <Ended>] [inv_answers] [dict get [calls_state] tk-jc state]
    } -result {{} {{accept invc tk-jc {}}} proceeded}

test invite-returned-as-an-error-does-not-ring \
    {an XEP-0482 invite, or an answer to one, inside an error is nobody's: no ring, no row, and one that rings here rings on} \
    {*}$inv_env -body {
        set back [list apply {{m} { dict set m attrs type error; dict lappend m children [j error -type cancel]; return $m }}]
        c.conn feed [{*}$back [inv_invite inve tk-je]]
        set none [list [inv_named <Incoming>] [inv_rows]]
        c.conn feed [inv_invite invf tk-jf]
        foreach tag {retract accept reject} {
            c.conn feed [{*}$back [j message -type chat -from $::INV_PEER -to user@test.example.com/res { j $tag -ns $::NS_CI -id invf }]]
        }
        list $none [dict get [calls_state] tk-jf state] [inv_named <Ended>] [lindex [inv_rows] 0 3]
    } -result {{{} {}} ringing {} pending}
