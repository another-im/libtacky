# Unit tests for tacky_calls' group-call legs (calls.tcl, "Group-call legs"):
# a session to a participant's full JID without JMI, its <muji room/>, and
# the admission groupcall gives an inbound one. groupcall's answer is
# played here by a stand-in for its AcceptSession, so these test the calls
# side alone; test_groupcall*.tcl test the two together.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockmedia

set ROOM room@muc.example.com
set BOB bob@example.com/desk

# AcceptSession's answer for the next initiate: "" refuses, hold holds, 0/1
# admits with that video intent. Every question asked is kept.
set ::accept_answer 0
set ::accept_asked {}

set leg_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    mockmedia::reset
    ::tacky::media open mock
    set ::accept_answer 0
    set ::accept_asked {}
    rename ::c.groupcall ::c.groupcall.real
    proc ::c.groupcall {method args} {
        if {$method eq "AcceptSession"} {
            lappend ::accept_asked $args
            return $::accept_answer
        }
        # The legs here are plaintext: the user's yes to an unencrypted
        # call (groupcall's allow_clear) stands for every one of them.
        if {$method eq "AllowsClear"} { return 1 }
        ::c.groupcall.real $method {*}$args
    }
} -extra-cleanup {
    catch {rename ::c.groupcall {}}
    catch {rename ::c.groupcall.real ::c.groupcall}
}]

proc leg_offer_sdp {} {
    return "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"
}

# Answer the XEP-0215 request a new leg makes, so its pc comes up.
proc leg_answer_extdisco {} {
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

proc leg_initiate {sid from {room ""} {id si1}} {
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

proc leg_transport_info {sid from {id ti1}} {
    j iq -type set -from $from -to user@test.example.com/res -id $id {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                    -ufrag abc -pwd xyzxyzxyzxyz {
                    j candidate -foundation 1 -component 1 -protocol udp \
                        -priority 2122260223 -ip 192.0.2.9 -port 9 -type host
                }
            }
        }
    }
}

# The answer we wrote to the IQ with $id: {type condition}, "" if none.
proc leg_answer {id} {
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @id] eq $id
                && [xsearch $w -get @type] in {result error}} {
            return [list [xsearch $w -get @type] \
                [xsearch $w error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]]
        }
    }
    return ""
}

proc leg_event_names {} { lmap e [calls_events] { lindex $e 0 } }

test calls-group-leg-initiate-carries-muji {a group leg goes to the participant's full JID with no JMI, its initiate naming the room} \
    {*}$leg_env -body {
        set sid [c.calls StartGroupSession -room $ROOM -peer $BOB]
        set jmi [llength [lmap w [c.conn get_written] {
            if {[dict get $w tag] ne "message"} continue; set w}]]
        leg_answer_extdisco
        set pc [lindex [lindex [mockmedia::calls CreatePeer] 0] 0]
        set opts [lrange [lindex [mockmedia::calls CreatePeer] 0] 1 end]
        mockmedia::drive localDescription $pc [leg_offer_sdp] offer
        set w [calls_last_iq]
        set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
        list $jmi [xsearch $w -get @to] [xsearch $jingle -get @action] \
            [dict get [lindex [dict get $jingle children] 0] tag] \
            [xsearch $jingle muji -ns urn:xmpp:jingle:muji:0 -get @room] \
            [dict get $opts -room] [dict get $opts -participant] \
            [dict get [lindex [c.calls list] 0] group] [leg_event_names]
    } -result [list 0 $BOB session-initiate muji $ROOM $ROOM $BOB $ROOM {}]

test calls-group-legs-list-is-true {the list at the head of legs.tcl of what differs for a leg names every method that asks whether a call is one, and no other} -body {
    set dir [file join [file dirname [file normalize [info script]]] .. .. tacky xmpp calls]
    set asks {}
    foreach file [glob [file join $dir *.tcl]] {
        # groupcall.tcl owns them; overview.tcl tells the room.
        if {[file tail $file] in {groupcall.tcl overview.tcl}} continue
        set method ""
        foreach line [split [readFile $file] \n] {
            if {[regexp {^    (?:tacky)?method (\S+)} $line -> method]} continue
            if {[regexp {^\s*#} $line]} continue
            if {[regexp {legs is |\$self is \$sid|(?:dict get \$call|\$record get \$sid) group\]} $line]} { dict set asks $method 1 }
        }
    }
    set head [lindex [split [readFile [file join $dir legs.tcl]] \}] 0]
    set listed [lmap {- name} [regexp -all -inline {(?n)^      ([A-Za-z]+(?:, [A-Za-z]+)*)  ? } $head] { split [string map {, ""} $name] }]
    list [expr {[lsort [concat {*}$listed]] eq [lsort [dict keys $asks]]}] [expr {[dict size $asks] > 10}]
} -result {1 1}

test calls-group-leg-of-a-gateways-user-shows-no-sas-of-ours {a leg's participant may be a gateway's user too: his domain is asked, whoever dials, and until it is told, or told a gateway, the leg shows no emoji of ours} \
    {*}$leg_env -body {
        set out {}
        foreach {what how} {gateway out server out gateway in server in} {
            calls_forget_domains
            set ::_emitted {}
            c.conn clear
            if {$how eq "out"} { set sid [c.calls StartGroupSession -room $ROOM -peer $BOB] } else {
                set ::accept_answer 0
                c.conn feed [leg_initiate [set sid in-$what] $BOB $ROOM]
            }
            set domain [jid domain $BOB]
            set id [calls_domain_question $domain]
            leg_answer_extdisco
            set pc [dict get [calls_state] $sid pc]
            mockmedia::drive localDescription $pc [leg_offer_sdp] [expr {$how eq "out" ? "offer" : "answer"}]
            if {$how eq "out"} {
                c.conn feed [string map [list session-initiate session-accept] [dict replace [leg_initiate $sid $BOB $ROOM sa-$what]]]
            }
            set n {}
            foreach step {before after} {
                if {$step eq "after"} { calls_domain_answers $id $what $domain }
                lappend n [llength [dict get [lindex [c.calls list] 0] sas_emoji]]
            }
            lappend out $n
            c.calls hangup -sid $sid
        }
        set out
    } -result {{0 0} {0 7} {0 0} {0 7}}

test calls-group-leg-needs-a-full-jid {a group leg to a bare JID is refused} \
    {*}$leg_env -body {
        list [catch {c.calls StartGroupSession -room $ROOM -peer bob@example.com}] \
            [llength [c.calls list]]
    } -result {1 0}

test calls-group-leg-inbound-admitted {an initiate naming a call groupcall admits becomes a callee leg, without ringing} \
    {*}$leg_env -body {
        set ::accept_answer 1
        c.conn feed [leg_initiate bob-sid $BOB $ROOM]
        set row [lindex [c.calls list] 0]
        list [leg_answer si1] [lindex $::accept_asked 0] \
            [dict get $row group] [dict get $row direction] [dict get $row video_local] \
            [leg_event_names]
    } -result [list {result {}} [list -room $ROOM -peer $BOB -sid bob-sid -video 0] \
        $ROOM incoming 1 {<Encryption> <Warning>}]

test calls-group-leg-inbound-refused {an initiate groupcall refuses is an unknown session; one with no <muji/> is a plain call we never proceeded to, refused service-unavailable} \
    {*}$leg_env -body {
        set ::accept_answer ""
        c.conn feed [leg_initiate bob-sid $BOB $ROOM si1]
        c.conn feed [leg_initiate bob-sid2 $BOB "" si2]
        list [leg_answer si1] [leg_answer si2] [llength $::accept_asked] [llength [c.calls list]]
    } -result {{error item-not-found} {error service-unavailable} 1 0}

test calls-group-leg-held-then-taken-up {a held initiate waits unanswered with its sender's candidates, and is taken up whole} \
    {*}$leg_env -body {
        set ::accept_answer hold
        c.conn feed [leg_initiate bob-sid $BOB $ROOM si1]
        c.conn feed [leg_transport_info bob-sid $BOB ti1]
        set before [list [leg_answer si1] [leg_answer ti1] [llength [c.calls list]]]
        set ::accept_answer 0
        c.calls ResumeHeld bob-sid
        leg_answer_extdisco
        list $before [leg_answer si1] [leg_answer ti1] \
            [llength [mockmedia::calls AddRemoteCandidate]]
    } -result {{{} {} 0} {result {}} {result {}} 1}

test calls-group-leg-held-then-refused {a held initiate refused is answered as an unknown session, its candidates too} \
    {*}$leg_env -body {
        set ::accept_answer hold
        c.conn feed [leg_initiate bob-sid $BOB $ROOM si1]
        c.conn feed [leg_transport_info bob-sid $BOB ti1]
        c.calls RefuseHeld bob-sid
        list [leg_answer si1] [leg_answer ti1] [llength [c.calls list]]
    } -result {{error item-not-found} {error item-not-found} 0}

test calls-group-leg-held-ignores-others {another sender's stanza for a held sid is not kept with it} \
    {*}$leg_env -body {
        set ::accept_answer hold
        c.conn feed [leg_initiate bob-sid $BOB $ROOM si1]
        c.conn feed [leg_transport_info bob-sid mallory@example.com/x ti1]
        leg_answer ti1
    } -result {error item-not-found}

test calls-group-leg-ends-quietly {a leg that ends leaves no call row and sends no JMI finish} \
    {*}$leg_env -body {
        set ::accept_answer 0
        c.conn feed [leg_initiate bob-sid $BOB $ROOM]
        leg_answer_extdisco
        c.conn clear
        c.calls hangup -sid bob-sid
        set kinds [lmap w [c.conn get_written] {dict get $w tag}]
        set db [[c store] db]
        list $kinds [leg_event_names] \
            [$db onecolumn {SELECT count(*) FROM chat_message WHERE kind='message'}]
    } -result {iq {<Encryption> <Warning> <Ended>} 0}

test calls-group-leg-held-keeps-so-much {of what a held initiate's sender sends meanwhile MAX_HELD_STANZAS are kept, the next is refused resource-constraint} \
    {*}$leg_env -body {
        set ::accept_answer hold
        c.conn feed [leg_initiate bob-sid $BOB $ROOM si1]
        for {set i 0} {$i <= $::tacky_calls::MAX_HELD_STANZAS} {incr i} { c.conn feed [leg_transport_info bob-sid $BOB t$i] }
        list [leg_answer t0] [leg_answer t[expr {$::tacky_calls::MAX_HELD_STANZAS - 1}]] [leg_answer t$::tacky_calls::MAX_HELD_STANZAS]
    } -result {{} {} {error resource-constraint}}

test calls-group-leg-the-peers-seal-failure-is-one {a leg the participant ends with security-error is a seal failure for groupcall, once; one ended with another fault is none} \
    {*}$leg_env -body {
        # groupcall asks at the leg's <Failed>, and once is all there is.
        foreach who {c.groupcall ::c.groupcall} { catch {c bus unsubscribe $who} }
        set ::accept_answer 0
        set out {}
        foreach {sid why} {s1 security-error s2 connectivity-error} {
            c.conn feed [leg_initiate $sid $BOB $ROOM i$sid]
            c.conn feed [j iq -type set -from $BOB -to user@test.example.com/res -id t$sid {
                j #as-is [jingle_terminate_payload $sid $why]
            }]
            lappend out [c.calls TakeSealFailure $sid] [c.calls TakeSealFailure $sid]
        }
        set out
    } -result {1 0 0 0}
