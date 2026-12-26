# A call to a contact none of whose devices announces XEP-0353 (issue #133;
# calls.tcl, "The direct start"): the <propose/> as ever, and with no answer
# to it the session-initiate straight to the contact's best device. What the
# two ways of starting do to each other -- late proceeds, several devices,
# hangups, refusals -- and that a contact who announces XEP-0353 is called
# as before. The media is tacky::mockrtc.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc
mockrtc::install

set direct_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    mockrtc::reset
    set ::d_direct_ms $::tacky_calls::DIRECT_START_MS
    set ::d_ring_ms $::tacky_calls::RING_TIMEOUT_MS
    set ::tacky_calls::DIRECT_START_MS 20
    # The account's OMEMO identity, as a session that is up has it: a direct
    # start waits for no server, but is not made before the identity is
    # loaded (DirectForbidden; test_calls_omemo.tcl).
    foreach v [c.omemo.identity info vars] {
        if {[string match *::Keys $v]} { set $v [tacky::omemo::ratchet store new] }
        # Its device on its own list, too (calls SendOpening waits for that).
        if {[string match *::Device $v]} { set $v 4242 }
    }
    foreach v [c.omemo.listing info vars] {
        if {[string match *::Lists $v]} { dict set $v [list user@test.example.com legacy] 4242 }
    }
} -extra-cleanup {
    set ::tacky_calls::DIRECT_START_MS $::d_direct_ms
    set ::tacky_calls::RING_TIMEOUT_MS $::d_ring_ms
}]

set D_BARE peer@example.com
set D_PC peer@example.com/pc
set D_PHONE peer@example.com/phone
set D_CALLS {urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio
    urn:xmpp:jingle:transports:ice-udp:1 urn:xmpp:jingle:apps:dtls:0}
set D_JMI urn:xmpp:jingle-message:0
set D_OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

# A device of the contact's comes online announcing $features.
proc d_online {full features {priority 0}} {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name [jid resource $full]
        foreach f $features { j feature -var $f }
    }]
    set ver [c.caps HashDiscoQuery $q]
    c.conn feed [j presence -from $full {
        j priority -body $priority
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test -ver $ver
    }]
    set asked [lindex [c.conn get_written] end]
    if {$asked ne "" && [llength [xsearch $asked query -ns http://jabber.org/protocol/disco#info]]} {
        c.conn feed [j iq -type result -from $full -id [xsearch $asked -get @id] { j #as-is $q }]
    }
}

proc d_wait {ms} { after $ms {set ::d_tick 1}; vwait ::d_tick }

# What we put on the wire for the call, in order: a JMI action or a Jingle
# action with its reason, and whom it went to.
proc d_sent {} {
    set out {}
    foreach w [c.conn get_written] {
        set to [xsearch $w -get @to]
        set jmi [xsearch $w * -ns $::D_JMI -get node]
        if {$jmi ne ""} { lappend out [list [dict get $jmi tag] $to]; continue }
        set jn [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        if {$jn eq ""} continue
        set e [xsearch $jn -get @action]
        set why [lindex [xsearch $jn reason * -gather tag] 0]
        if {$why ne ""} { append e /$why }
        lappend out [list $e $to]
    }
    return $out
}

proc d_answer_extdisco {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] ne "iq" || [xsearch $w services -get node] eq ""} continue
        c.conn feed [j iq -type result -from test.example.com -to user@test.example.com/res \
            -id [xsearch $w -get @id] { j services -ns urn:xmpp:extdisco:2 }]
        return
    }
    error "no extdisco request was written"
}

# A call whose direct start came: the session-initiate is out. The wire
# cleared, unless $keep.
proc d_direct {{keep 0}} {
    set sid [c.calls start -to $::D_BARE]
    d_wait 60
    d_offer $sid
    set ::d_initiate [d_last_iq session-initiate]
    if {!$keep} { c.conn clear }
    return $sid
}

proc d_offer {sid} {
    d_answer_extdisco
    mockrtc::fire [dict get [calls_state] $sid pc] localDescription sdp $::D_OFFER sdpType offer
}

proc d_last_iq {action} {
    foreach w [lreverse [c.conn get_written]] {
        if {[xsearch $w jingle -get @action] eq $action} { return $w }
    }
    return ""
}

# The device's answer to our session-initiate.
proc d_ack {{condition ""}} {
    set id [xsearch $::d_initiate -get @id]
    set from [xsearch $::d_initiate -get @to]
    if {$condition eq ""} {
        c.conn feed [j iq -type result -from $from -to user@test.example.com/res -id $id]
        return
    }
    c.conn feed [j iq -type error -from $from -to user@test.example.com/res -id $id {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc d_accept {sid from} {
    c.conn feed [j iq -type set -from $from -to user@test.example.com/res -id da1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid {
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup active -body CC:DD
                }
            }
        }
    }]
}

proc d_jingle {sid action from {payload ""}} {
    c.conn feed [j iq -type set -from $from -to user@test.example.com/res -id dj1 {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            if {$payload ne ""} { j #as-is $payload }
        }
    }]
}

proc d_reason {condition} { j reason -ns urn:xmpp:jingle:1 { j $condition -ns urn:xmpp:jingle:1 } }

# The events the host heard, by name, <Security> and the like left in.
proc d_events {} { lmap e [calls_events] {lindex $e 0} }

proc d_rows {} { lmap r [calls_logged $::D_BARE] {lrange $r 0 1} }

proc d_state {sid} {
    if {![dict exists [calls_state] $sid]} { return gone }
    set call [dict get [calls_state] $sid]
    list [dict get $call state] [dict get $call peer] [dict get $call direct]
}

# -- When it comes -------------------------------------------------------

test calls-direct-start-after-no-answer {a contact that takes Jingle calls and does not announce XEP-0353: the propose first, and with no answer the session-initiate to that device; the call is still proposed} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        set first [d_sent]
        d_wait 60
        d_offer $sid
        list $first [lrange [d_sent] 1 end] [d_state $sid] [dict get [lindex [c.calls list] 0] peer]
    } -result {{{propose peer@example.com}} {{session-initiate peer@example.com/pc}} {proposed peer@example.com/pc 1} peer@example.com}

test calls-direct-start-is-seconds {the wait is a few seconds} -body {
    expr {$::tacky_calls::DIRECT_START_MS >= 3000 && $::tacky_calls::DIRECT_START_MS <= 10000}
} -result 1

foreach {name what setup} {
    announced {a device that announces XEP-0353} {d_online $D_PC [list {*}$D_CALLS $D_JMI]}
    announced-by-one {two devices, one of which announces XEP-0353}
        {d_online $D_PC $D_CALLS; d_online $D_PHONE [list {*}$D_CALLS $D_JMI]}
    offline {nothing online (a phone the push has yet to wake)} {}
    text-only {a device that takes no calls} {d_online $D_PC urn:xmpp:receipts}
} {
    test calls-direct-start-never-$name "$what: the propose alone, for as long as the ring" \
        {*}$direct_env -body [string map [list @SETUP@ $setup] {
            @SETUP@
            c.conn clear
            set sid [c.calls start -to $D_BARE]
            d_wait 60
            list [d_sent] [d_state $sid]
        }] -result {{{propose peer@example.com}} {proposed peer@example.com 0}}
}

test calls-direct-start-not-once-a-device-announces {a device that announces XEP-0353 comes online while we wait: it is waited for} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        d_online $D_PHONE [list {*}$D_CALLS $D_JMI]
        c.conn clear
        d_wait 60
        list [d_sent] [d_state $sid]
    } -result {{} {proposed peer@example.com 0}}

# A device of the contact's comes online whose disco#info answer is still
# out: the query's id.
proc d_unresolved {full features} {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name [jid resource $full]
        foreach f $features { j feature -var $f }
    }]
    c.conn feed [j presence -from $full {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.test \
            -ver [c.caps HashDiscoQuery $q]
    }]
    list [xsearch [lindex [c.conn get_written] end] -get @id] $full $q
}

proc d_resolve {asked} {
    lassign $asked id full q
    c.conn feed [j iq -type result -from $full -id $id { j #as-is $q }]
}

foreach {name features state sent} {
    xep0353 {JMI} {proposed peer@example.com 0} {}
    plain {CALLS} {proposed peer@example.com/pc 1} {{session-initiate peer@example.com/pc}}
} {
    test calls-direct-start-waits-for-an-unresolved-device-$name "a device whose features are still being asked for may be one that seals its calls: no direct start to the other until its answer comes, $name" \
        {*}$direct_env -body [string map [list @F@ $features] {
            d_online $D_PC $D_CALLS
            set asked [d_unresolved $D_PHONE [dict get [list JMI [list {*}$D_CALLS $D_JMI] CALLS urn:xmpp:receipts] @F@]]
            c.conn clear
            set sid [c.calls start -to $D_BARE]
            d_wait 80
            set waiting [list [d_sent] [d_state $sid]]
            c.conn clear
            d_resolve $asked
            if {[lindex [d_state $sid] 2]} { d_offer $sid }
            list $waiting [d_state $sid] [d_sent]
        }] -result [list {{{propose peer@example.com}} {proposed peer@example.com 0}} $state $sent]
}

test calls-direct-start-once-caps-gives-up-on-a-device {a device that refuses to say its features is given up by caps, one that leaves is none any more: the call looks again by itself and starts} \
    {*}$direct_env -body {
        set ms $::tacky_calls::DIRECT_RECHECK_MS
        set ::tacky_calls::DIRECT_RECHECK_MS 20
        try {
            d_online $D_PC $D_CALLS
            lmap how {refuses leaves} {
                set asked [d_unresolved $D_PHONE [list urn:example:$how]]
                set sid [c.calls start -to $D_BARE]
                d_wait 60
                set before [lindex [d_state $sid] 2]
                if {$how eq "refuses"} {
                    c.conn feed [j iq -type error -from $D_PHONE -id [lindex $asked 0] {
                        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    }]
                } else {
                    c.conn feed [j presence -from $D_PHONE -type unavailable]
                }
                d_wait 60
                set after [lrange [d_state $sid] 1 2]
                c.calls hangup -sid $sid
                list $before $after
            }
        } finally { set ::tacky_calls::DIRECT_RECHECK_MS $ms }
    } -result {{0 {peer@example.com/pc 1}} {0 {peer@example.com/pc 1}}}

test calls-direct-start-unresolved-device-rings-out {the features never come within the ring: no session is started, and the call rings out at its time} \
    {*}$direct_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 200
        d_online $D_PC $D_CALLS
        d_unresolved $D_PHONE [list {*}$D_CALLS $D_JMI]
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        d_wait 80
        set waiting [d_state $sid]
        d_wait 220
        list $waiting [d_sent] [d_state $sid] [d_rows]
    } -result {{proposed peer@example.com 0} {{propose peer@example.com} {retract peer@example.com}} gone {{unanswered out}}}

foreach action {ringing proceed reject} {
    test calls-direct-start-not-after-$action "a <$action/> answers the propose: no direct start, the call goes as ever" \
        {*}$direct_env -body [string map [list @ACTION@ $action] {
            d_online $D_PC $D_CALLS
            set sid [c.calls start -to $D_BARE]
            c.conn feed [calls_jmi_in @ACTION@ $sid $D_PC]
            c.conn clear
            d_wait 60
            list [d_sent] [d_state $sid]
        }] -result [list {} [dict get {ringing {proposed peer@example.com 0}
            proceed {proceeded peer@example.com/pc 0} reject gone} $action]]
}

test calls-direct-start-not-after-hangup {a hangup before it: the retract alone} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        c.calls hangup -sid $sid
        d_wait 60
        list [d_sent] [d_rows]
    } -result {{{propose peer@example.com} {retract peer@example.com}} {{unanswered out}}}

test calls-direct-start-picks-the-best-device {of several such devices the highest priority; for a video call one that takes video before that} \
    {*}$direct_env -body {
        d_online peer@example.com/low $D_CALLS 1
        d_online $D_PC $D_CALLS 9
        d_online peer@example.com/cam [list {*}$D_CALLS urn:xmpp:jingle:apps:rtp:video] 5
        d_online peer@example.com/text urn:xmpp:receipts 20
        list [c.calls DirectResource $D_BARE 0] [c.calls DirectResource $D_BARE 1]
    } -result {peer@example.com/pc peer@example.com/cam}

# -- The session it makes ------------------------------------------------

test calls-direct-start-accepted {the device rings and accepts in Jingle: ringing, active, and a hangup ends it with the terminate and the finish, one row} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_jingle $sid session-info $D_PC [j ringing -ns urn:xmpp:jingle:apps:rtp:info:1]
        d_accept $sid $D_PC
        set taken [d_state $sid]
        mockrtc::fire [dict get [calls_state] $sid pc] connectionState state connected
        c.calls hangup -sid $sid
        list $taken [lsearch -all -inline -not [d_events] <Security>] [d_sent] [d_rows]
    } -result {{proceeded peer@example.com/pc 2} {<Outgoing> <Ringing> <Active> <Ended>} {{session-terminate/success peer@example.com/pc} {finish peer@example.com/pc}} {{ended out}}}

test calls-direct-start-no-media-before-the-accept {what the device says before it accepts, its ringing and its candidates, puts nothing of the peer's on the peer connection, so no media can leave; the accept does} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_jingle $sid session-info $D_PC [j ringing -ns urn:xmpp:jingle:apps:rtp:info:1]
        d_jingle $sid transport-info $D_PC [j content -creator initiator -name audio {
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
                j candidate -component 1 -foundation 1 -generation 0 -id c1 -ip 192.0.2.7 \
                    -network 0 -port 4000 -priority 1 -protocol udp -type host
            }
        }]
        set before [list [llength [mockrtc::calls set-remote-description]] \
            [llength [mockrtc::calls add-remote-candidate]]]
        d_accept $sid $D_PC
        list $before [llength [mockrtc::calls set-remote-description]] \
            [llength [mockrtc::calls add-remote-candidate]]
    } -result {{0 0} 1 1}

test calls-direct-start-peer-connection-states {the peer connection's own new and connecting, before anybody accepted, leave the call proposed} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        foreach s {new connecting} {
            mockrtc::fire [dict get [calls_state] $sid pc] connectionState state $s
        }
        d_state $sid
    } -result {proposed peer@example.com/pc 1}

test calls-direct-start-hangup {hung up before the accept: the session ended, the propose retracted to the account, no finish, one unanswered row} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.calls hangup -sid $sid
        list [d_sent] [d_state $sid] [d_rows] [llength [mockrtc::calls close-peer]]
    } -result {{{session-terminate/cancel peer@example.com/pc} {retract peer@example.com}} gone {{unanswered out}} 1}

test calls-direct-start-hangup-before-the-initiate {hung up while the ICE servers are asked for: the retract alone, and nothing starts after} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        d_wait 60
        c.calls hangup -sid $sid
        d_answer_extdisco
        list [d_sent] [d_state $sid] [llength [mockrtc::calls create-peer]]
    } -result {{{propose peer@example.com} {retract peer@example.com}} gone 0}

test calls-direct-start-rings-out {nobody takes it: the ring runs out at its time from the propose, session and propose both ended, one unanswered row} \
    {*}$direct_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 200
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_wait 300
        list [d_sent] [d_state $sid] [d_rows]
    } -result {{{session-terminate/expired peer@example.com/pc} {retract peer@example.com}} gone {{unanswered out}}}

test calls-direct-start-declined {the device declines in Jingle: declined, and the propose retracted for the others} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_jingle $sid session-terminate $D_PC [d_reason decline]
        list [d_sent] [d_state $sid] [d_rows]
    } -result {{{retract peer@example.com}} gone {{declined out}}}

test calls-direct-start-refused-by-the-device {the device cannot take it and nobody rings yet: a phone may still be waking, so the call waits as proposed, and rings out if none comes} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_jingle $sid session-terminate $D_PC [d_reason failed-application]
        set waiting [list [d_sent] [d_state $sid] [d_rows]]
        # Its word on the session it has ended already is no end of the call.
        d_jingle $sid session-terminate $D_PC [d_reason failed-application]
        lappend waiting [lindex [d_state $sid] 0]
        c.conn feed [calls_jmi_in ringing $sid $D_PHONE]
        c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
        list $waiting [d_state $sid]
    } -result {{{} {proposed peer@example.com 0} {} proposed} {proceeded peer@example.com/phone 0}}

test calls-direct-start-refused-then-rings-out {the device cannot take it and no other answers: the ring runs out, unanswered} \
    {*}$direct_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 200
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        d_jingle $sid session-terminate $D_PC [d_reason failed-application]
        d_wait 300
        list [d_sent] [d_state $sid] [d_rows]
    } -result {{{retract peer@example.com}} gone {{unanswered out}}}

test calls-direct-start-needs-dtls {a device with neither XEP-0353 nor DTLS-SRTP cannot be called: not callable by it, and never picked over one that can, whatever its priority} \
    {*}$direct_env -body {
        set plain [lsearch -all -inline -not $D_CALLS urn:xmpp:jingle:apps:dtls:0]
        d_online peer@example.com/plain $plain 10
        set alone [list [c.caps callable $D_BARE] [c.calls DirectResource $D_BARE 0]]
        d_online $D_PC $D_CALLS 5
        lappend alone [c.caps callable $D_BARE] [c.calls DirectResource $D_BARE 0]
        # One that announces XEP-0353 need not name DTLS, as before.
        d_online other@example.com/phone [list {*}$plain $D_JMI]
        lappend alone [c.caps callable other@example.com]
    } -result {0 {} 1 peer@example.com/pc 1}

test calls-direct-start-taken-tells-every-other-device {a second device that takes the propose without a word rings on: once the first took the session, every other device online gets a retract of its own} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS 5
        d_online $D_PHONE $D_CALLS 1
        d_online peer@example.com/text urn:xmpp:receipts 0
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in ringing $sid $D_PHONE]
        d_accept $sid $D_PC
        lsort [d_sent]
    } -result {{retract peer@example.com/phone} {retract peer@example.com/text}}

test calls-direct-start-taken-retract-is-for-that-device-alone {the retract to the devices that did not get the call is kept from the server's carbons and archive, which would hand it to the one that did; the retract of a hangup is stored as ever} \
    {*}$direct_env -body {
        proc d_retract_hints {} {
            foreach w [lreverse [c.conn get_written]] {
                if {[xsearch $w retract -ns $::D_JMI -get node] eq ""} continue
                return [list [xsearch $w -get @to] [lsort [lmap k [dict get $w children] {
                    if {[dict get $k tag] eq "retract"} continue
                    list [dict get $k tag] [dict get $k ns]
                }]]]
            }
        }
        d_online $D_PC $D_CALLS 5
        d_online $D_PHONE $D_CALLS 1
        set sid [d_direct]
        d_ack
        d_accept $sid $D_PC
        set out [list [d_retract_hints]]
        c.calls hangup -sid $sid
        set sid [d_direct]
        c.calls hangup -sid $sid
        lappend out [d_retract_hints]
    } -result {{peer@example.com/phone {{no-copy urn:xmpp:hints} {no-store urn:xmpp:hints} {private urn:xmpp:carbons:2}}} {peer@example.com {{store urn:xmpp:hints}}}}

test calls-direct-start-hold-and-mute-reach-the-one-that-takes-over {held and muted while the direct start waited, the phone then answers: it is told both once its session is accepted, and a device told already is not told again} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        proc d_infos {} {
            set out {}
            foreach w [c.conn get_written] {
                if {[xsearch $w jingle -get @action] ne "session-info"} continue
                lappend out [list [xsearch $w -get @to] [xsearch $w jingle * -gather tag]]
            }
            return $out
        }
        set sid [d_direct]
        d_ack
        c.calls set_hold -sid $sid -on 1
        c.calls set_mute -sid $sid -on 1 -media audio
        set first [d_infos]
        c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
        d_offer $sid
        c.conn clear
        set before [d_infos]
        d_accept $sid $D_PHONE
        set out [list $first $before [d_infos]]
        c.calls hangup -sid $sid
        # Accepted by the one that was told: nothing again.
        set sid [d_direct]
        d_ack
        c.calls set_hold -sid $sid -on 1
        c.conn clear
        d_accept $sid $D_PC
        lappend out [d_infos]
    } -result {{{peer@example.com/pc hold} {peer@example.com/pc mute}} {} {{peer@example.com/phone hold} {peer@example.com/phone mute}} {}}

test calls-direct-start-media-refused {the backend refuses the peer connection: failed, and the propose retracted} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        mockrtc::fail create-peer "no engine"
        set sid [c.calls start -to $D_BARE]
        d_wait 60
        d_answer_extdisco
        list [lindex [d_sent] end] [d_state $sid] [d_rows]
    } -result {{retract peer@example.com} gone {{failed out}}}

# -- The propose answered after all ---------------------------------------

test calls-direct-start-late-proceed-of-another-device {answered on the phone after the direct start to the PC: the PC's session is ended, the phone gets its own, on a peer connection of its own} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        set old [dict get [calls_state] $sid pc]
        c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
        d_offer $sid
        set new [dict get [calls_state] $sid pc]
        # Whatever the PC still says is not the call's any more.
        d_accept $sid $D_PC
        set state [d_state $sid]
        set sent [d_sent]
        d_accept $sid $D_PHONE
        list $sent $state [expr {$old ne $new}] [dict get [calls_state] $sid accepted] [d_rows]
    } -result {{{session-terminate/cancel peer@example.com/pc} {session-initiate peer@example.com/phone}} {proceeded peer@example.com/phone 0} 1 1 {}}

test calls-direct-start-late-proceed-before-the-initiate {the same device proceeds before the session-initiate went out: a call as any, started once} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        d_wait 60
        # Its ICE servers are being asked for: two answers come, one start.
        set asked [lmap w [c.conn get_written] {
            if {[xsearch $w services -get node] eq ""} continue
            xsearch $w -get @id
        }]
        c.conn feed [calls_jmi_in proceed $sid $D_PC]
        foreach id $asked {
            c.conn feed [j iq -type result -from test.example.com -to user@test.example.com/res -id $id {
                j services -ns urn:xmpp:extdisco:2
            }]
        }
        if {![llength [mockrtc::calls create-peer]]} d_answer_extdisco
        mockrtc::fire [dict get [calls_state] $sid pc] localDescription sdp $D_OFFER sdpType offer
        list [lrange [d_sent] 1 end] [d_state $sid] [llength [mockrtc::calls create-peer]]
    } -result {{{session-initiate peer@example.com/pc}} {proceeded peer@example.com/pc 0} 1}

test calls-direct-start-late-proceed-of-the-same-device {the device holds our session and proceeds to the propose too: the session goes on, not a second one} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in proceed $sid $D_PC]
        set state [d_state $sid]
        d_accept $sid $D_PC
        list [d_sent] $state [d_state $sid] [llength [mockrtc::calls create-peer]]
    } -result {{} {proceeded peer@example.com/pc 2} {proceeded peer@example.com/pc 2} 1}

test calls-direct-start-proceed-crossing-the-ack {the same device's proceed before its answer to the session-initiate: held; acknowledged, the session goes on} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        c.conn feed [calls_jmi_in proceed $sid $D_PC]
        set held [d_state $sid]
        d_ack
        list $held [d_state $sid] [d_sent]
    } -result {{proposed peer@example.com/pc 1} {proceeded peer@example.com/pc 2} {}}

test calls-direct-start-proceed-crossing-a-refusal {refused for want of a proceed that was on its way: the call starts afresh from the proceed} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        c.conn feed [calls_jmi_in proceed $sid $D_PC]
        d_ack unexpected-request
        d_offer $sid
        list [d_sent] [d_state $sid]
    } -result {{{session-initiate peer@example.com/pc}} {proceeded peer@example.com/pc 0}}

test calls-direct-start-refused-for-want-of-a-proceed-waits-on {the device refuses the session-initiate as one it never agreed to: it knows the propose, so the call stays proposed and its later proceed is taken} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack unexpected-request
        set waiting [d_state $sid]
        d_wait 60
        set quiet [d_sent]
        c.conn feed [calls_jmi_in proceed $sid $D_PC]
        d_offer $sid
        list $waiting $quiet [d_sent] [d_state $sid] [lsearch [d_events] <Failed>]
    } -result {{proposed peer@example.com 0} {} {{session-initiate peer@example.com/pc}} {proceeded peer@example.com/pc 0} -1}

# The end the host is told: event, reason.
proc d_end {} {
    lmap e [calls_events] {
        if {[lindex $e 0] ni {<Failed> <Ended>}} continue
        list [lindex $e 0] [dict getdef [lrange $e 1 end] -reason ""]
    }
}

test calls-direct-start-refused-ends-at-once {the only device refuses the session-initiate with an error (Psi's bad-request for an offer it cannot read), whichever: the call fails there and then with the condition as its reason, the peer connection closed, the propose retracted, one row; nothing more goes to the device and the ring is over} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        d_online peer@example.com/text urn:xmpp:receipts
        lmap cond {bad-request service-unavailable not-acceptable resource-constraint item-not-found} {
            set sid [d_direct]
            set ::_emitted {}
            d_ack $cond
            set out [list [d_end] [d_sent] [d_state $sid] [llength [mockrtc::calls close-peer]] [d_rows]]
            d_wait 60
            lassign $out end sent state closed rows
            if {[d_sent] ne $sent} { error "more was sent: [d_sent]" }
            list $end $sent $state [lindex $rows 0]
        }
    } -result [lmap cond {bad-request service-unavailable not-acceptable resource-constraint item-not-found} {
        list [list [list <Failed> "session-initiate rejected: $cond"]] {{retract peer@example.com}} gone {failed out}
    }]

test calls-direct-start-refused-tries-the-next-device {the best device refuses and another can be called the same way: that one gets a session of its own at once; it refuses as well, and the call fails then} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS 5
        d_online $D_PHONE $D_CALLS 1
        set sid [d_direct]
        d_ack bad-request
        d_offer $sid
        set second [list [d_sent] [d_state $sid] [d_end]]
        set ::d_initiate [d_last_iq session-initiate]
        c.conn clear
        d_ack not-acceptable
        list $second [d_sent] [d_state $sid] [d_end] [d_rows]
    } -result {{{{session-initiate peer@example.com/phone}} {proposed peer@example.com/phone 1} {}} {{retract peer@example.com}} gone {{<Failed> {session-initiate rejected: not-acceptable}}} {{failed out}}}

test calls-direct-start-refused-the-next-device-takes-it {the second device tried takes the call: one row, ended by the hangup} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS 5
        d_online $D_PHONE $D_CALLS 1
        set sid [d_direct]
        d_ack bad-request
        d_offer $sid
        set ::d_initiate [d_last_iq session-initiate]
        d_ack
        d_accept $sid $D_PHONE
        set taken [d_state $sid]
        mockrtc::fire [dict get [calls_state] $sid pc] connectionState state connected
        c.calls hangup -sid $sid
        list $taken [d_end] [d_rows]
    } -result {{proceeded peer@example.com/phone 2} {{<Ended> {}}} {{ended out}}}

foreach {name what setup before} {
    rings {rang for the propose} {} {c.conn feed [calls_jmi_in ringing $sid $D_PHONE]}
    announces {announces XEP-0353 and came online since, so the propose reaches it} {}
        {d_online $D_PHONE [list {*}$D_CALLS $D_JMI]}
    unresolved {has not said its features yet} {} {d_unresolved $D_PHONE [list {*}$D_CALLS $D_JMI]}
} {
    test calls-direct-start-refused-waits-for-one-that-$name "the device refuses, but another $what: the call waits for it, and its proceed is taken" \
        {*}$direct_env -body [string map [list @BEFORE@ $before] {
            d_online $D_PC $D_CALLS
            set sid [d_direct]
            @BEFORE@
            c.conn clear
            d_ack bad-request
            set waiting [list [d_sent] [d_state $sid] [d_end]]
            c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
            list $waiting [d_state $sid]
        }] -result {{{} {proposed peer@example.com 0} {}} {proceeded peer@example.com/phone 0}}
}

test calls-direct-start-error-after-the-accept {an error to the session-initiate after the device's session-accept, and errors to the candidates after that, end nothing} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_accept $sid $D_PC
        d_ack bad-request
        mockrtc::fire [dict get [calls_state] $sid pc] iceCandidate \
            candidate "candidate:1 1 UDP 2122317823 192.0.2.5 5000 typ host" mid audio
        set ::d_initiate [d_last_iq transport-info]
        d_ack item-not-found
        list [d_end] [d_state $sid]
    } -result {{} {proceeded peer@example.com/pc 2}}

test calls-direct-start-error-to-a-candidate {before the accept, an error to a candidate alone is no refusal of the session} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct 1]
        mockrtc::fire [dict get [calls_state] $sid pc] iceCandidate \
            candidate "candidate:1 1 UDP 2122317823 192.0.2.5 5000 typ host" mid audio
        set ::d_initiate [d_last_iq transport-info]
        d_ack item-not-found
        list [expr {$::d_initiate ne ""}] [d_end] [d_state $sid]
    } -result {1 {} {proposed peer@example.com/pc 1}}

test calls-direct-start-late-reject {the phone turns the propose away after the direct start: declined everywhere, the PC's session ended} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in reject $sid $D_PHONE]
        list [d_sent] [d_state $sid] [d_rows]
    } -result {{{session-terminate/cancel peer@example.com/pc}} gone {{declined out}}}

test calls-direct-start-the-other-ringing-device-is-told {the phone rings for the propose and the PC takes the session: the phone alone is told, and so is one that starts ringing later; the hangup is the PC's} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in ringing $sid $D_PHONE]
        c.conn feed [calls_jmi_in ringing $sid $D_PC]
        d_accept $sid $D_PC
        set told [d_sent]
        c.conn clear
        c.conn feed [calls_jmi_in ringing $sid peer@example.com/tablet]
        c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
        list $told [d_sent] [d_state $sid]
    } -result {{{retract peer@example.com/phone}} {{retract peer@example.com/tablet} {retract peer@example.com/phone}} {proceeded peer@example.com/pc 2}}

test calls-direct-start-refused-while-another-rings {the PC cannot take it (a fault) while the phone rings: the call waits for the phone} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in ringing $sid $D_PHONE]
        d_jingle $sid session-terminate $D_PC [d_reason failed-application]
        set waiting [d_state $sid]
        c.conn feed [calls_jmi_in proceed $sid $D_PHONE]
        list $waiting [d_state $sid] [d_sent]
    } -result {{proposed peer@example.com 0} {proceeded peer@example.com/phone 0} {}}

test calls-direct-start-crossing-propose {the contact calls us while our direct start waits, and their sid wins: ours is ended both ways, theirs rings} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        c.conn feed [calls_jmi_in propose aa-lower $D_PHONE]
        list [d_sent] [d_state $sid] [dict get [calls_state] aa-lower state]
    } -result {{{session-terminate/cancel peer@example.com/pc} {ringing peer@example.com/phone}} gone ringing}

test calls-direct-start-not-while-theirs-rings {their call, with the lower sid, rings here as we call them: it knows XEP-0353 whatever it announces, and theirs is the call that goes on} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        c.conn feed [calls_jmi_in propose aa-lower $D_PC]
        c.conn clear
        set sid [c.calls start -to $D_BARE]
        d_wait 60
        list [d_sent] [d_state $sid] [dict get [calls_state] aa-lower state]
    } -result {{{propose peer@example.com}} {proposed peer@example.com 0} ringing}

test calls-direct-start-stranger-s-answer-is-nothing {a ringing, proceed or reject from another account changes nothing} \
    {*}$direct_env -body {
        d_online $D_PC $D_CALLS
        set sid [d_direct]
        d_ack
        foreach a {ringing proceed reject} { c.conn feed [calls_jmi_in $a $sid mallory@example.net/x] }
        list [d_sent] [d_state $sid]
    } -result {{} {proposed peer@example.com/pc 1}}

# Our other devices see the JMI messages alone: a call ended with a finish
# and no proceed was a direct one that was taken.
test calls-direct-start-on-our-other-device {our other device's direct call, taken, with another device of the contact told to stop ringing: a row that says it was a call, not an unanswered one} \
    {*}$direct_env -body {
        set SIB user@test.example.com/other
        proc d_carbon {msg} {
            j message -from user@test.example.com -to user@test.example.com/res {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 { j #as-is $msg }
                }
            }
        }
        proc d_own {action to} {
            j message -from user@test.example.com/other -to $to -type chat {
                j $action -ns urn:xmpp:jingle-message:0 -id tk-other {
                    if {$action eq "propose"} { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
                    if {$action eq "finish"} { j reason -ns urn:xmpp:jingle:1 { j success } }
                }
            }
        }
        foreach {a to} [list propose $D_BARE retract $D_PHONE finish $D_PC] {
            c.conn feed [d_carbon [d_own $a $to]]
        }
        d_rows
    } -result {{ended out}}

test calls-direct-start-hung-up-inside-video-ended {a video call started directly is given up, in each of the ways there are, and the host hangs up when <VideoEnded> tells it: one end, nothing of the call left behind, no <retract/> of a call already retracted, and the next call can be placed} \
    {*}$direct_env -body {
        d_online $D_PC [list {*}$D_CALLS urn:xmpp:jingle:apps:rtp:video]
        lmap how {proceed-elsewhere ring-over hangup reject refused fault} {
            set sid [c.calls start -to $D_BARE -video 1]
            d_wait 60
            d_offer $sid
            set ::d_initiate [d_last_iq session-initiate]
            set video [dict get [calls_state] $sid vsend]
            c.conn clear
            set ::_emitted {}
            c bus subscribe vended calls:<VideoEnded> [list apply {{sid args} { c.calls hangup -sid $sid }} $sid]
            switch -- $how {
                proceed-elsewhere { c.conn feed [calls_jmi_in proceed $sid $D_PHONE] }
                ring-over { c.calls OnRingTimeout $sid }
                hangup    { c.calls hangup -sid $sid }
                reject    { c.conn feed [calls_jmi_in reject $sid $D_PC] }
                refused   { d_ack service-unavailable }
                fault     { d_jingle $sid session-terminate $D_PC [d_reason failed-application] }
            }
            c bus unsubscribe vended
            set ends [llength [lsearch -all -regexp [d_events] {^<(Ended|Failed)>$}]]
            set retracts [llength [lsearch -all -index 0 [d_sent] retract]]
            set left [dict size [calls_state]]
            list $how $video $ends $retracts $left
        }
    } -result {{proceed-elsewhere 1 1 1 0} {ring-over 1 1 1 0} {hangup 1 1 1 0} {reject 1 1 1 0} {refused 1 1 1 0} {fault 1 1 1 0}}

mockrtc::uninstall
cleanupTests
