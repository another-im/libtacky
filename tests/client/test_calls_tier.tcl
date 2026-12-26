# The call tier of tacky_client and tacky_calls (the two-tier store of
# 2026-10-20; calls.tcl's header, "The call tier", and client/client.tcl's
# CALL_MODULES): a client built with -tier call over mock_conn carries the
# modules a call needs and nothing that reads the account's own store, signs
# in and says who it is, and takes a call end to end with no OMEMO, no
# roster and no message store -- its history rows go to the owner.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

# The owner a call-tier client hands its call records to (tacky_type
# NoteCallRecord); everything else it asks of its owner (the audio
# preferences a call's media is attached with) goes to the fixture's.
proc ::tier_owner {args} {
    if {[lindex $args 0] eq "NoteCallRecord"} {
        lappend ::tier_records [lrange $args 1 end]
        return
    }
    ::tacky {*}$args
}

set tier_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -tier call -owner ::tier_owner
} -bound-jid user@test.example.com/res -extra-setup {
    set ::tier_records {}
    mockrtc::reset
}]

# The same client, full: what the call tier is measured against.
set full_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set PEER peer@example.com/phone
set NS_JMI urn:xmpp:jingle-message:0
set NS_OMEMO_DTLS http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification

# The answer our offer's description would bring back from the backend: one
# audio m-line with a DTLS fingerprint.
set TIER_SDP "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 11:22\r\na=setup:active\r\na=mid:audio\r\na=sendrecv\r\n"

mockrtc::install

# -- Helpers --

# A session-initiate whose transport carries FINGERPRINTS (a list of the
# <fingerprint/> nodes), with a <muji room/> for ROOM when one is named.
proc tier_initiate {sid from fingerprints {room ""}} {
    j iq -type set -from $from -to user@test.example.com/res -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid -initiator $from {
            if {$room ne ""} { j muji -ns urn:xmpp:jingle:muji:0 -room $room }
            j content -creator initiator -name audio -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    foreach fp $fingerprints { j #as-is $fp }
                }
            }
        }
    }
}

proc tier_plain_fp {} {
    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
}

# A sealed fingerprint: an <encrypted/> nobody here could open anyway.
proc tier_sealed_fp {} {
    j fingerprint -ns $::NS_OMEMO_DTLS -hash sha-256 -setup actpass {
        j encrypted -ns eu.siacs.conversations.axolotl {
            j header -sid 4242 {
                j key -rid 1 -body AAAA
                j iv -body AAAA
            }
            j payload -body AAAA
        }
    }
}

proc tier_terminate {sid from} {
    j iq -type set -from $from -to user@test.example.com/res -id st1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
            j reason { j success }
        }
    }
}

# Answer the XEP-0215 request the module makes before standing up a pc.
proc tier_answer_extdisco {} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        if {[xsearch $w services -ns urn:xmpp:extdisco:2 -get node] ne ""} {
            set id [xsearch $w -get @id]
        }
    }
    if {$id eq ""} { error "no extdisco request was written" }
    c.conn feed [j iq -type result -from test.example.com \
        -to user@test.example.com/res -id $id {
        j services -ns urn:xmpp:extdisco:2
    }]
    # A server with no services has the call tier walk the domain for a
    # MUX service that offers them (extdisco.tcl): the domain lists none.
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq"
                && [xsearch $w query -ns http://jabber.org/protocol/disco#items -get node] ne ""} {
            set id [xsearch $w -get @id]
        }
    }
    if {$id eq ""} return
    c.conn feed [j iq -type result -from test.example.com \
        -to user@test.example.com/res -id $id {
        j query -ns http://jabber.org/protocol/disco#items
    }]
}

# The JMI action of a written message, its sid, and whether it announced an
# OMEMO device.
proc tier_jmi_sent {stanza} {
    foreach action {propose proceed ringing reject retract finish} {
        set child [xsearch $stanza $action -ns $::NS_JMI -get node]
        if {$child ne ""} {
            return [list $action [xsearch $child -get @id] \
                [expr {[xsearch $child device -ns $::NS_OMEMO_DTLS -get node] ne ""}]]
        }
    }
    return ""
}

proc tier_jmi_written {} {
    set out {}
    foreach w [c.conn get_written] {
        set jmi [tier_jmi_sent $w]
        if {$jmi ne ""} { lappend out $jmi }
    }
    return $out
}

proc tier_events {} {
    lmap e [calls_events] { lindex $e 0 }
}

# A propose held for us, stamped by $by $age seconds ago.
proc tier_delayed_propose {sid from by age} {
    set m [calls_jmi_in propose $sid $from]
    set stamp [clock format [expr {[clock seconds] - $age}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    dict lappend m children [j delay -ns urn:xmpp:delay -from $by -stamp $stamp]
    return $m
}

# The records the owner was handed, as {acc chat state reason}.
proc tier_records {} {
    lmap r $::tier_records {
        lassign $r acc chat call
        list $acc $chat [dict get $call state] [dict get $call reason]
    }
}

# -- What the client is built with --

test tier-client-carries-the-call-modules-alone {a call-tier client installs caps, presence, extdisco, calls and disco, mam for its archive walk (which keeps nothing), push for the device's targets, and nothing that reads the account's store} \
    {*}$tier_env -body {
        set installed [lsort [lmap m {pubsub caps message mam roster presence muc
                extdisco calls groupcall omemo file jinglefile disco notify push} {
            if {[info commands c.$m] eq ""} continue
            set m
        }]]
        list [c tier] $installed [c has calls] [c has message] [c has omemo]
    } -result {call {calls caps disco extdisco mam presence push} 1 0 0}

test tier-full-client-has-everything {a client built without -tier is full and has every module} \
    {*}$full_env -body {
        list [c tier] [c has message] [c has omemo] [c has calls] \
            [expr {[info commands c.message] ne ""}]
    } -result {full 1 1 1 1}

test tier-tier-is-full-or-call {-tier takes full or call and nothing else} \
    -setup {mockconn::install} -cleanup {mockconn::uninstall} -body {
        catch {tacky_client ::tier_bad -host test.example.com -username u \
            -password p -tier half} err
        list [info commands ::tier_bad] $err
    } -match glob -result {{} {*-tier must be full or call, got "half"}}

# The last presence the call tier wrote: what its <Ready> asks (the
# XEP-0490 node, client.tcl CallReadPointsAsk) goes out after it.
proc tier_last_presence {} {
    set p ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence"} { set p $st }
    }
    return $p
}

test tier-initial-presence-carries-the-caps {the call tier's bind sends an available presence with no priority (0, left out) and its caps node} \
    {*}$tier_env -body {
        c.conn clear
        c.conn fire_ready 0
        set p [tier_last_presence]
        set ver [xsearch $p c -ns http://jabber.org/protocol/caps -get @ver]
        list [dict get $p tag] [xsearch $p -get @type] [xsearch $p show -get body] \
            [xsearch $p priority -get body] [expr {$ver ne ""}] \
            [expr {$ver eq [c caps HashDiscoQuery [c disco query]]}]
    } -result {presence {} {} {} 1 1}

test tier-asks-the-read-points-after-the-presence {a fresh call-tier session asks the XEP-0490 node once, after its initial presence, as the full tier's <Ready> requests wait for it} \
    {*}$tier_env -body {
        c.conn clear
        c.conn fire_ready 0
        set order {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence"} { lappend order presence }
            if {[xsearch $st pubsub -ns http://jabber.org/protocol/pubsub items @node urn:xmpp:mds:displayed:0 -get node] ne ""} {
                lappend order mds
            }
        }
        set order
    } -result {presence mds}

test tier-disco-info-names-the-call-features {disco#info on our caps node answers with Jingle, the XEP-0490 +notify (a room read on another device reaches the call tier as a PEP event, for notify <SealedRead>) and no OMEMO-verified DTLS, and hashes to the ver the presence carries} \
    {*}$tier_env -body {
        c.conn fire_ready 0
        set p [tier_last_presence]
        set node [xsearch $p c -ns http://jabber.org/protocol/caps -get @node]
        set ver [xsearch $p c -ns http://jabber.org/protocol/caps -get @ver]
        c.conn clear
        c.conn feed [j iq -type get -from $::PEER -to user@test.example.com/res -id d1 {
            j query -ns http://jabber.org/protocol/disco#info -node $node#$ver
        }]
        set r [lindex [c.conn get_written] end]
        set features [xsearch $r query feature -gather @var]
        set query [xsearch $r query -ns http://jabber.org/protocol/disco#info -get node]
        list [xsearch $r -get @type] [expr {"urn:xmpp:jingle:1" in $features}] \
            [expr {"urn:xmpp:mds:displayed:0+notify" in $features}] \
            [expr {$::NS_OMEMO_DTLS in $features}] \
            [expr {[c caps HashDiscoQuery [dict replace $query attrs {}]] eq $ver}]
    } -result {result 1 1 0 1}

# -- A call, end to end --

test tier-incoming-call-end-to-end {a propose rings, is answered without an OMEMO device, the plaintext offer is answered, and the call connects and ends with encryption none} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-t1 $::PEER]
        set rang [tier_jmi_written]
        calls_domain_answers [calls_domain_question] server
        c.conn clear
        c.calls accept -sid tk-t1
        set answered [tier_jmi_written]
        c.conn feed [tier_initiate tk-t1 $::PEER [list [tier_plain_fp]]]
        tier_answer_extdisco
        set pc [dict get [calls_state] tk-t1 pc]
        c.conn clear
        mockrtc::fire $pc localDescription sdp $::TIER_SDP sdpType answer
        set accept [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
        set acceptFps [list \
            [llength [xsearch $accept content transport fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -gather node]] \
            [llength [xsearch $accept content transport fingerprint -ns $::NS_OMEMO_DTLS -gather node]]]
        c.calls OnPcState tk-t1 connected
        set security [lindex [lsearch -all -inline -index 0 [calls_events] <Security>] 0]
        c.conn feed [tier_terminate tk-t1 $::PEER]
        list $rang $answered [xsearch $accept -get @action] $acceptFps \
            [dict get [lrange $security 1 end] -encryption] \
            [llength [dict get [lrange $security 1 end] -sas]] \
            [tier_events] [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] \
            [tier_records] [c calls live_count]
    } -result {{{ringing tk-t1 0}} {{proceed tk-t1 0}} session-accept {1 0} none 7 {<Incoming> <Security> <Active> <Ended>} ended {{user@test.example.com peer@example.com ended success}} 0}

# A call to this device, up to our description's going out; the question its
# caller's domain was asked.
proc tier_answered {sid} {
    c.conn clear
    c.conn feed [calls_jmi_in propose $sid $::PEER]
    set id [calls_domain_question]
    c.calls accept -sid $sid
    c.conn feed [tier_initiate $sid $::PEER [list [tier_plain_fp]]]
    tier_answer_extdisco
    mockrtc::fire [dict get [calls_state] $sid pc] localDescription sdp $::TIER_SDP sdpType answer
    return $id
}
# How many emoji the call shows, and its gateway, in the last <Security> and in the list.
proc tier_shown {} {
    set d [lrange [lindex [lsearch -all -inline -index 0 [calls_events] <Security>] end] 1 end]
    set row [lindex [c.calls list] 0]
    list [llength [dict get $d -sas]] [llength [dict get $d -sas_emoji]] [dict get $d -gateway] \
        [llength [dict get $row sas_emoji]] [dict get $row gateway]
}

# The hints the full client left name $gateways as ours.
proc tier_hint_gateways {gateways} {
    set salt tier
    set [lsearch -inline [c info vars] *::CallHints] [dict create strangers 1 salt $salt known {} \
        gateways [lmap g $gateways { ::tacky::callinbox::hint_key $salt $g }] rooms {}]
}

test tier-the-sas-of-a-gateway-not-ours-is-not-shown {the hints name another gateway than the caller's: the emoji sent as its network's are not shown, nor ours, as the domain says it is a gateway} \
    {*}$tier_env -body {
        lmap gateway {other.example example.com} {
            tier_hint_gateways $gateway
            calls_forget_domains
            set sid tk-o[incr ::tier_other]
            set id [tier_answered $sid]
            calls_domain_answers $id gateway
            c.conn feed [j iq -type set -from $::PEER -to user@test.example.com/res -id gs-$sid {
                j jingle -ns urn:xmpp:jingle:1 -action session-info -sid $sid {
                    j sas -ns https://ns.another.im/jingle/gateway-sas/0 -network telegram { foreach e {A B C D} { j emoji -body $e } }
                }
            }]
            set shown [tier_shown]
            c.conn feed [tier_terminate $sid $::PEER]
            set shown
        }
    } -result {{0 0 telegram 0 telegram} {0 4 telegram 4 telegram}}

test tier-a-gateways-user-shows-no-sas-of-ours {a gateway's user rings the locked phone: no emoji of ours, which would cover the leg to the gateway alone, but the gateway's when they come, whichever comes first, they or its domain's answer} \
    {*}$tier_env -body {
        tier_hint_gateways example.com
        set out {}
        foreach {sid first} {tk-g1 domain tk-g2 emoji} {
            calls_forget_domains
            set id [tier_answered $sid]
            set sas [j iq -type set -from $::PEER -to user@test.example.com/res -id gs-$sid {
                j jingle -ns urn:xmpp:jingle:1 -action session-info -sid $sid {
                    j sas -ns https://ns.another.im/jingle/gateway-sas/0 -network telegram { foreach e {A B C D} { j emoji -body $e } }
                }
            }]
            lappend out [tier_shown]
            if {$first eq "domain"} { calls_domain_answers $id gateway } else { c.conn feed $sas }
            lappend out [tier_shown]
            if {$first eq "domain"} { c.conn feed $sas } else { calls_domain_answers $id gateway }
            lappend out [tier_shown]
            c.conn feed [tier_terminate $sid $::PEER]
        }
        set out
    } -result {{0 0 {} 0 {}} {0 0 telegram 0 telegram} {0 4 telegram 4 telegram} {0 0 {} 0 {}} {0 0 {} 0 {}} {0 4 telegram 4 telegram}}

test tier-no-sas-while-nobody-says-what-the-peer-is {the caller's domain has not answered, or answers that it cannot now: no emoji; it says it is a server, or refuses the question for good: ours} \
    {*}$tier_env -body {
        lmap what {none wait server cancel} {
            calls_forget_domains
            set id [tier_answered tk-n-$what]
            if {$what ne "none"} { calls_domain_answers $id $what }
            set shown [tier_shown]
            c.conn feed [tier_terminate tk-n-$what $::PEER]
            set shown
        }
    } -result {{0 0 {} 0 {}} {0 0 {} 0 {}} {7 7 {} 7 {}} {7 7 {} 7 {}}}

test tier-a-domain-that-did-not-answer-is-asked-at-the-next-call {its server away, whoever says so, or no answer in time: the call has no emoji, the next one asks the domain again and has them; a domain that answered is not asked again} \
    {*}$tier_env -body {
        set n 0
        lmap what {timeout wait {cancel remote-server-not-found} {wait remote-server-timeout} {cancel internal-server-error} {cancel undefined-condition} {cancel feature-not-implemented} server} {
            calls_forget_domains
            set out {}
            foreach then [list $what server] {
                set id [tier_answered [set sid tk-r[incr n]]]
                lappend out [expr {$id ne ""}]
                if {$id ne "" && $then eq "timeout"} {
                    foreach iq ::c.iq {
                        foreach key [array names [lsearch -inline [$iq info vars] *::Pending]] {
                            if {[string match *$id* $key]} { $iq OnTimeout $key }
                        }
                    }
                } elseif {$id ne ""} { calls_domain_answers $id $then }
                lappend out [lindex [tier_shown] 0]
                c.conn feed [tier_terminate $sid $::PEER]
            }
            set out
        }
    } -result {{1 0 1 7} {1 0 1 7} {1 0 1 7} {1 0 1 7} {1 0 1 7} {1 0 1 7} {1 7 0 7} {1 7 0 7}}

test tier-live-count-counts-every-call-not-over {live_count is 1 while a call rings and is answered, and 0 once it is over} \
    {*}$tier_env -body {
        set out [c calls live_count]
        c.conn feed [calls_jmi_in propose tk-t2 $::PEER]
        lappend out [c calls live_count]
        c.calls accept -sid tk-t2
        lappend out [c calls live_count]
        c.calls hangup -sid tk-t2
        lappend out [c calls live_count]
    } -result {0 1 1 0}

test tier-peer-device-is-answered-with-none {a peer that announced an OMEMO device in its propose gets a proceed announcing none, and its device is not kept} \
    {*}$tier_env -body {
        set m [calls_jmi_in propose tk-t3 $::PEER]
        set p [xsearch $m propose -ns $::NS_JMI -get node]
        dict lappend p children [j device -ns $::NS_OMEMO_DTLS -id 1234]
        dict set m children [list $p]
        c.conn feed $m
        c.conn clear
        c.calls accept -sid tk-t3
        list [tier_jmi_written] [dict get [calls_state] tk-t3 omemo_device]
    } -result {{{proceed tk-t3 0}} {}}

test tier-our-propose-announces-no-device {a call placed from the call tier announces no OMEMO device} \
    {*}$tier_env -body {
        c.conn clear
        set sid [c.calls start -to peer@example.com]
        string map [list $sid SID] [tier_jmi_written]
    } -result {{propose SID 0}}

test tier-sealed-only-fingerprint-fails-closed {a session-initiate whose fingerprint came only sealed fails the call with security-error: nothing here can open it} \
    {*}$tier_env -body {
        c.conn feed [calls_jmi_in propose tk-t4 $::PEER]
        c.calls accept -sid tk-t4
        c.conn clear
        c.conn feed [tier_initiate tk-t4 $::PEER [list [tier_sealed_fp]]]
        set term [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
        set failed [lrange [lindex [calls_events] end] 1 end]
        list [lindex [calls_events] end 0] [dict get $failed -reason] \
            [xsearch $term -get @action] [xsearch $term reason * -get tag] \
            [dict exists [calls_state] tk-t4] [llength [mockrtc::calls create-peer]]
    } -result {<Failed> {cannot open a sealed DTLS fingerprint without the message store} session-terminate security-error 0 0}

test tier-plain-beside-sealed-is-read-as-plain {a fingerprint sent both plain and sealed is taken as the plaintext, as from any peer we announced no device to} \
    {*}$tier_env -body {
        c.conn feed [calls_jmi_in propose tk-t5 $::PEER]
        c.calls accept -sid tk-t5
        c.conn feed [tier_initiate tk-t5 $::PEER [list [tier_plain_fp] [tier_sealed_fp]]]
        tier_answer_extdisco
        list [dict get [calls_state] tk-t5 state] [dict get [calls_state] tk-t5 dtls_remote] \
            [dict get [calls_state] tk-t5 encryption] [llength [mockrtc::calls create-peer]]
    } -result {new AA:BB none 1}

# -- Who may ring --

# A full client drops the same propose (test_message_strangers.tcl,
# strangers-call-propose-is-blocked).
test tier-a-camera-that-does-not-open-is-a-warning {a native backend that opens no camera in a video call answered on the call tier, which has no group calls: our video off, a <Warning>, no error} \
    {*}$tier_env -body {
        c.conn feed [calls_jmi_in propose tk-cam $::PEER]
        set call [c.calls record fresh $::PEER in active video_local 1]
        dict set [lindex [lsearch -all -inline [c.calls.record info vars] *::Calls] 0] tk-cam $call
        list [catch {c.calls CameraLost tk-cam "no camera"} err] $err \
            [dict get [calls_state] tk-cam video_muted] [lsearch -all -inline -index 0 [calls_events] <Warning>]
    } -result {0 {} 1 {{<Warning> -sid tk-cam -reason {no camera}}}}

# The hints name nobody and may lack someone, until ::tier_known is 1.
proc tier_unnamed {script} {
    set ::tier_known 0
    set ::tier_unsure {}
    oo::objdefine [c.calls cget -client] {
        method CallStranger {from} { expr {!$::tier_known} }
        method CallersSure {} { return 0 }
        method CallUnsure {bare sid video at} { lappend ::tier_unsure $sid }
        method CallUnsureDrop {sid} {}
        export CallStranger CallersSure CallUnsure CallUnsureDrop
    }
    foreach v [c.calls.callers info vars] { if {[string match *::RosterPending $v]} { set $v 0 } }
    uplevel 1 $script
}

test tier-refused-callers-are-kept-to-a-bound {of the calls turned away for a caller the hints do not name REFUSED_MAX are remembered: one of those is not told a second time, one pushed out is; and each told is <Blocked> once} \
    {*}$tier_env -body {
        tier_unnamed {
            set max $::tacky_calls::REFUSED_MAX
            for {set i 0} {$i <= $max} {incr i} { c.conn feed [calls_jmi_in propose rf$i $::PEER] }
            set told [list apply {{} { llength [lsearch -all -index 1 $::_emitted <Blocked>] }}]
            set first [{*}$told]
            c.conn feed [calls_jmi_in propose rf$max $::PEER]
            set again [{*}$told]
            c.conn feed [calls_jmi_in propose rf0 $::PEER]
            list [expr {$first - $max}] [expr {$again - $first}] [expr {[{*}$told] - $again}] [calls_state]
        }
    } -result {1 0 1 {}}

test tier-a-caller-named-later-rings-for-what-is-left {a call turned away for want of a name rings once the hints name its caller; one whose ring is over by then does not} \
    {*}$tier_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 200
        try {
            tier_unnamed {
                c.conn feed [calls_jmi_in propose late1 $::PEER]
                after 260 {set ::tier_t 1}; vwait ::tier_t
                c.conn feed [calls_jmi_in propose late2 $::PEER]
                set ::tier_known 1
                c.calls Rejudge
                list $::tier_unsure [dict keys [calls_state]]
            }
        } finally { set ::tacky_calls::RING_TIMEOUT_MS "" }
    } -result {{late1 late2} late2}

test tier-stranger-rings {with messages_from_strangers and calls_from_strangers off, a propose from someone not in any roster still rings: the roster is in the store that is shut} \
    {*}$tier_env -body {
        tacky setting set -key messages_from_strangers -value 0
        tacky setting set -key calls_from_strangers -value 0
        c.conn feed [calls_jmi_in propose tk-t6 stranger@example.org/x]
        list [dict get [calls_state] tk-t6 state] [tier_events]
    } -result {ringing <Incoming>}

test tier-room-occupant-propose-is-dropped {a propose from a room's occupant, known by the muc#user x the room adds, rings nothing and is not answered} \
    {*}$tier_env -body {
        set m [calls_jmi_in propose tk-t8 room@muc.example.com/mallory]
        dict lappend m children [j x -ns http://jabber.org/protocol/muc#user]
        c.conn clear
        c.conn feed $m
        list [c.conn get_written] [dict exists [calls_state] tk-t8] [tier_events]
    } -result {{} 0 {}}

test tier-room-call-initiate-is-refused {a group call's initiate (muji) is an unknown session in the call tier} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [tier_initiate tk-t9 room@muc.example.com/bob [list [tier_plain_fp]] \
            room@muc.example.com]
        set r [calls_last_iq]
        list [xsearch $r -get @type] \
            [xsearch $r error * -ns urn:xmpp:jingle:errors:1 -get tag] \
            [dict exists [calls_state] tk-t9]
    } -result {error unknown-session 0}

test tier-file-transfer-initiate-is-refused {a Jingle file transfer's initiate is refused service-unavailable in the call tier, as jinglefile refuses one it will not take: there is no jinglefile to take it} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [j iq -type set -from $::PEER -to user@test.example.com/res -id ft1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid tk-f1 -initiator $::PEER {
                j content -creator initiator -name a-file -senders initiator {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5 {
                        j file { j name -body x.txt; j size -body 3 }
                    }
                    j transport -ns urn:xmpp:jingle:transports:ibb:1 -sid ibb1 -block-size 4096
                }
            }
        }]
        set r [calls_last_iq]
        list [xsearch $r -get @type] [xsearch $r error * -ns urn:xmpp:jingle:errors:1 -get tag] \
            [xsearch $r error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
    } -result {error {} service-unavailable}

test tier-a-chat-message-goes-nowhere {a chat message to the call tier is dropped quietly: no answer, no event, no call} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [j message -from $::PEER -to user@test.example.com/res -type chat -id m1 {
            j body -body "are you there?"
        }]
        list [c.conn get_written] [lsearch -all -inline -index 0 $::_emitted message]
    } -result {{} {}}

# What the call tier drops is acked and lost where the archive does not
# keep it (receipts, markers on a server archiving bodies only: review of
# 2026-10-20), so the client says, when it goes, how many it dropped and how
# many had no body; a JMI message, which calls takes, is not counted.
test tier-dropped-messages-are-counted-when-the-client-goes {the destructor logs how many messages the call tier dropped and how many had no body} \
    {*}$tier_env -body {
        set ::tier_log {}
        set saved [jlog cget -logproc]
        set savedLevel [jlog cget -defaultlevel]
        jlog configure -defaultlevel info -logproc {apply {{opts} {
            if {[string match "call tier: *dropped*" [dict get $opts -text]]} {
                lappend ::tier_log [list [dict get $opts -level] [dict get $opts -text]]
            }
        }}}
        try {
            c.conn feed [j message -from $::PEER -to user@test.example.com/res -type chat -id m1 {
                j body -body "are you there?"
            }]
            c.conn feed [j message -from $::PEER -to user@test.example.com/res -id r1 {
                j received -ns urn:xmpp:receipts -id sent1
            }]
            c.conn feed [j message -from $::PEER -to user@test.example.com/res -id d1 {
                j displayed -ns urn:xmpp:chat-markers:0 -id sent1
            }]
            c.conn feed [calls_jmi_in propose sid-count $::PEER]
            c destroy
            # tacky_env's cleanup destroys `c` itself: a stand-in that goes
            # with that call, so the next test can build its own.
            proc ::c {args} { rename ::c {} }
        } finally {
            jlog configure -defaultlevel $savedLevel -logproc $saved
        }
        set ::tier_log
    } -result [list [list info {call tier: 3 message(s) dropped, 2 without a body (receipts, markers: the server's archive may not keep them)}]]

test tier-presence-is-not-tracked {a contact's presence, vCard hash and caps included, changes nothing in the call tier} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [j presence -from $::PEER -to user@test.example.com/res {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node https://x.example -ver abc=
            j x -ns vcard-temp:x:update { j photo -body 0123 }
        }]
        list [c.conn get_written] [c presence is_online -jid peer@example.com]
    } -result {{} 0}

# -- Stale proposes --

test tier-stale-propose-is-missed-without-ringing {a propose our server held longer than a ring is missed, rings nobody, tells the caller nothing, and goes to the owner as missed} \
    {*}$tier_env -body {
        c.conn clear
        c.conn feed [tier_delayed_propose tk-t10 $::PEER test.example.com 600]
        list [c.conn get_written] [tier_events] [dict exists [calls_state] tk-t10] \
            [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] [tier_records]
    } -result {{} <Ended> 0 missed {{user@test.example.com peer@example.com missed stale}}}

test tier-no-call-starts-unsealed-and-no-invite-rings {the store being shut, no call may start without a seal, for whether the contact's were sealed before cannot be read; and a row of the message store saying it is an invite rings nothing} \
    {*}$tier_env -body {
        c.conn clear
        list [c.calls DirectForbidden $::PEER] [c.calls OnInviteRing peer@example.com 1] \
            [c.calls list] [calls_events] [c.conn get_written]
    } -result {{whether calls with peer@example.com were sealed before cannot be read} {} {} {} {}}

test tier-sender-stamp-is-not-trusted {a propose whose delay the sender stamped itself rings as a live one} \
    {*}$tier_env -body {
        c.conn feed [tier_delayed_propose tk-t11 $::PEER peer@example.com 600]
        dict get [calls_state] tk-t11 state
    } -result ringing

test tier-server-stamp-after-a-live-message-is-not-trusted {once a live message closed the offline window, a propose stamped with our domain rings: the stamp is the caller's claim} \
    {*}$tier_env -body {
        c.conn feed [j message -from $::PEER -to user@test.example.com/res -type chat {
            j body -body "closing the offline window"
        }]
        c.conn feed [tier_delayed_propose tk-t12 $::PEER test.example.com 600]
        dict get [calls_state] tk-t12 state
    } -result ringing

test tier-offline-window-closes-by-itself {the call tier's offline window ends once the stream has been quiet, and a server-looking stamp then rings} \
    {*}$tier_env -body {
        set was $::tacky_message::OfflineWindowMs
        try {
            set ::tacky_message::OfflineWindowMs 20
            c.conn fire_ready 0
            after 80 {set ::tier_waited 1}
            vwait ::tier_waited
            c.conn feed [tier_delayed_propose tk-t13 $::PEER test.example.com 600]
            dict get [calls_state] tk-t13 state
        } finally {
            set ::tacky_message::OfflineWindowMs $was
        }
    } -result ringing

# Answer the XEP-0202 request the call tier makes at a fresh <Ready> (the
# last one written) with a server clock OFFSET seconds from ours (negative:
# the server is behind, our clock fast).
proc tier_answer_time {offset} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        if {[xsearch $w time -ns urn:xmpp:time -get node] ne ""} { set id [xsearch $w -get @id] }
    }
    if {$id eq ""} { error "no time request was written" }
    set utc [clock format [expr {[clock seconds] + $offset}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    c.conn feed [j iq -type result -from test.example.com -to user@test.example.com/res -id $id {
        j time -ns urn:xmpp:time {
            j tzo -body +00:00
            j utc -body $utc
        }
    }]
}

# The stamp is the server's clock, the age ours (calls.tcl TrustedAge,
# message.tcl "One clock"): the call tier measures the offset itself at each
# fresh <Ready> and reads the copy the full tier kept in accounts.db. The
# user's iPhone of 2026-11-18, two minutes fast, read a propose the server
# had held ten seconds as 130 s old at a lock-screen wake and never rang.
test tier-asks-the-server-its-time-at-a-fresh-stream {a call-tier client asks our server its XEP-0202 time at each fresh <Ready>} \
    {*}$tier_env -body {
        c.conn clear
        c.conn fire_ready 0
        llength [lmap w [c.conn get_written] {
            if {[xsearch $w time -ns urn:xmpp:time -get node] eq ""} continue
            xsearch $w -get @to
        }]
    } -result 1

test tier-propose-age-is-read-on-the-servers-clock {with the device's clock two minutes fast and this session's server time in, a propose our server stamped 130 s ago by our reading waited ten seconds by its own, and rings} \
    {*}$tier_env -body {
        tier_answer_time -120
        c.conn feed [tier_delayed_propose tk-t30 $::PEER test.example.com 130]
        dict get [calls_state] tk-t30 state
    } -result ringing

test tier-stale-verdict-forgives-the-skew-until-the-server-time-is-in {a propose our server stamped 127 s ago rings while the server's time was not answered this session; once an answer of no offset makes the age exact, the same propose is missed as stale} \
    {*}$tier_env -body {
        c.conn feed [tier_delayed_propose tk-t31 $::PEER test.example.com 127]
        set first [dict get [calls_state] tk-t31 state]
        c.calls reject -sid tk-t31
        tier_answer_time 0
        c.conn feed [tier_delayed_propose tk-t32 $::PEER test.example.com 127]
        list $first [dict exists [calls_state] tk-t32] [lindex [tier_records] end]
    } -result {ringing 0 {user@test.example.com peer@example.com missed stale}}

test tier-offset-kept-in-accounts-db-is-read-and-written {a call-tier client over accounts.db takes the offset the full tier kept there (the server 120 s behind us: a propose stamped 130 s ago by our reading is ten seconds old and rings), and writes the one it measures itself back for the next wake} \
    {*}$tier_env -body {
        tacky_store ::ct_calls
        set acc [::ct_calls account_id user@test.example.com]
        try {
            ::ct_calls commit [list [::tacky::core::storage::op_module_put_text \
                $acc message server_offset -120000000]]
            catch {c destroy}
            tacky_client c -host test.example.com -port 5222 \
                -username user -password pass -resource res \
                -tier call -call-store ::ct_calls -owner ::tier_owner
            c.conn configure -bound-jid user@test.example.com/res
            c.conn fire_ready 0
            c.conn feed [tier_delayed_propose tk-t33 $::PEER test.example.com 130]
            set state [dict get [calls_state] tk-t33 state]
            c.calls reject -sid tk-t33
            tier_answer_time -60
            set kept [::ct_calls module_get_text $acc message server_offset]
            list $state [expr {abs($kept + 60000000) < 2000000}]
        } finally {
            catch {::ct_calls destroy}
        }
    } -result {ringing 1}

test tier-resumed-queue-stamp-before-the-session-is-not-trusted {in the resume window a stamp from before the session began is a peer's} \
    {*}$tier_env -body {
        c.conn fire_interrupted "link lost"
        c.conn fire_ready 1
        # Older than the session less the skew: not what the server queued.
        c.conn feed [tier_delayed_propose tk-t14 $::PEER test.example.com 3600]
        dict get [calls_state] tk-t14 state
    } -result ringing

test tier-resumed-queue-stamp-is-trusted {in the resume window our server's stamp on a propose it queued since the session began is believed, and with this session's server time in the age is exact} \
    {*}$tier_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 1000
        try {
            # No skew to forgive: the verdict is the ring alone.
            tier_answer_time 0
            c.conn fire_interrupted "link lost"
            c.conn fire_ready 1
            c.conn feed [tier_delayed_propose tk-t15 $::PEER test.example.com 5]
            list [dict exists [calls_state] tk-t15] [lindex [tier_records] end 2]
        } finally {
            set ::tacky_calls::RING_TIMEOUT_MS 60000
        }
    } -result {0 missed}

# -- History --

test tier-records-go-to-the-owner {a missed, a declined and an outgoing call each reach the owner as the record the message store would have logged} \
    {*}$tier_env -body {
        c.conn feed [calls_jmi_in propose tk-t16 $::PEER]
        c.conn feed [calls_jmi_in retract tk-t16 $::PEER]
        c.conn feed [calls_jmi_in propose tk-t17 $::PEER]
        c.calls reject -sid tk-t17
        set sid [c.calls start -to peer@example.com]
        c.calls hangup -sid $sid
        set calls [lmap r $::tier_records { lindex $r 2 }]
        list [tier_records] [lmap call $calls { dict get $call direction }] \
            [lmap call $calls { expr {[dict get $call sid] ne ""} }]
    } -result {{{user@test.example.com peer@example.com missed {}} {user@test.example.com peer@example.com declined {}} {user@test.example.com peer@example.com unanswered {}}} {in in out} {1 1 1}}

test tier-history-is-refused {calls history in the call tier is an error: the rows are the message store's} \
    {*}$tier_env -body {
        list [catch {c calls history} err] $err
    } -result {1 {history: the call history is in the account's store, which is not open}}

test tier-full-client-logs-to-its-store {the full tier still logs its calls in the chat and hands the owner nothing} \
    {*}$full_env -body {
        c.conn feed [calls_jmi_in propose tk-t18 $::PEER]
        c.conn feed [calls_jmi_in retract tk-t18 $::PEER]
        calls_logged peer@example.com
    } -result {{missed in 0 0 tk-t18}}

test tier-logcall-keeps-the-time-the-call-ended {LogCall stamps a row written later with the time the call ended, and never later than now} \
    {*}$full_env -body {
        set at [expr {[clock microseconds] - 3600 * 1000000}]
        set call [dict create state missed direction in duration_ms 0 video 0 sid tk-t19 reason ""]
        set ts [c message LogCall peer@example.com $call $at]
        set future [c message LogCall peer@example.com [dict replace $call sid tk-t20] \
            [expr {[clock microseconds] + 3600 * 1000000}]]
        list [expr {$ts == $at}] [expr {$future <= [clock microseconds]}] \
            [lmap row [calls_logged peer@example.com] { lindex $row 4 }]
    } -result {1 1 {tk-t19 tk-t20}}

# -- The stamp rule as a proc --

# Stanzas with every kind of <delay/> the rule weighs.
proc tier_stamped {from by age} {
    set stamp [clock format [expr {[clock seconds] - $age}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    j message -from $from -to user@test.example.com/res -type chat {
        j body -body x
        j delay -ns urn:xmpp:delay -from $by -stamp $stamp
    }
}

proc tier_stamp_fixtures {} {
    list \
        [list peer@example.com [tier_stamped $::PEER test.example.com 60]] \
        [list peer@example.com [tier_stamped $::PEER peer@example.com 60]] \
        [list peer@example.com [tier_stamped $::PEER test.example.com [expr {40 * 86400}]]] \
        [list peer@example.com [tier_stamped $::PEER test.example.com -3600]] \
        [list user@test.example.com [tier_stamped user@test.example.com/other user@test.example.com 60]] \
        [list peer@example.com [tier_stamped $::PEER user@test.example.com 60]] \
        [list room@muc.example.com?join [tier_stamped room@muc.example.com/nick room@muc.example.com 60]] \
        [list peer@example.com [j message -from $::PEER -to user@test.example.com/res {
            j delay -ns urn:xmpp:delay -from test.example.com -stamp garbage
        }]]
}

# The method's answer and the proc's over its windows, per fixture.
proc tier_stamps_agree {} {
    set out {}
    foreach f [tier_stamp_fixtures] {
        lassign $f chat stanza
        set m [c message stamps trusted $chat $stanza]
        set p [::tacky_message::trusted_stamp $stanza user@test.example.com \
            [c message stamps window $chat]]
        # A stamp in the future is clamped to now, each answer to its own.
        lappend out [expr {$m eq $p || ($m ne "" && $p ne "" && abs($m - $p) < 1000000)}]
    }
    return $out
}

test tier-trusted-stamp-proc-is-the-methods-rule {message stamps trusted answers what trusted_stamp answers over its windows: the offline window, after a live message, and in the resume window} \
    {*}$full_env -body {
        set out [list [tier_stamps_agree]]
        c.conn feed [j message -from $::PEER -to user@test.example.com/res -type chat {
            j body -body live
        }]
        lappend out [tier_stamps_agree]
        c.conn fire_interrupted "link lost"
        c.conn fire_ready 1
        lappend out [tier_stamps_agree]
    } -result {{1 1 1 1 1 1 1 1} {1 1 1 1 1 1 1 1} {1 1 1 1 1 1 1 1}}

test tier-trusted-stamp-proc-by-window {trusted_stamp believes our server only in a window, our own account on our own stanza always, a room only in its join history, and nothing unreadable} \
    -body {
        set now [clock microseconds]
        set own user@test.example.com
        lassign [lmap f [tier_stamp_fixtures] { lindex $f 1 }] \
            server sender ancient future ownAcc ownOnPeer room garbage
        set some {apply {{ts} { expr {$ts ne ""} }}}
        set offline [dict create offline 1 offline_floor_us [expr {$now - 86400 * 1000000}]]
        set resume [dict create resume 1 session_start_us [expr {$now - 7200 * 1000000}]]
        list \
            [lmap s [list $server $sender $ownAcc $ownOnPeer $room $garbage] {
                {*}$some [::tacky_message::trusted_stamp $s $own] }] \
            [lmap s [list $server $sender $ancient $ownOnPeer] {
                {*}$some [::tacky_message::trusted_stamp $s $own $offline] }] \
            [lmap s [list $server $ownOnPeer $ancient] {
                {*}$some [::tacky_message::trusted_stamp $s $own $resume] }] \
            [{*}$some [::tacky_message::trusted_stamp $room $own \
                {chat room@muc.example.com?join join room@muc.example.com}]] \
            [expr {[::tacky_message::trusted_stamp $future $own $offline] <= [clock microseconds]}] \
            [::tacky_message::trusted_stamp $server ""]
    } -result {{0 0 1 0 0 0} {1 0 0 0} {1 1 0} 1 1 {}}

mockrtc::uninstall
