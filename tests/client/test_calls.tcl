# Unit tests for tacky_calls
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set calls_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set PEER peer@example.com/phone

# -- Helpers --

# The JMI action carried by a written message, with its sid.
proc calls_jmi_sent {stanza} {
    set ns urn:xmpp:jingle-message:0
    foreach action {propose proceed ringing reject retract} {
        set child [xsearch $stanza $action -ns $ns -get node]
        if {$child ne ""} { return [list $action [xsearch $child -get @id]] }
    }
    return ""
}

proc calls_error_condition {stanza} {
    set node [xsearch $stanza error * \
        -ns urn:ietf:params:xml:ns:xmpp-stanzas -get node]
    if {$node eq ""} { return "" }
    return [dict get $node tag]
}

# The stanza condition and the XEP-0166 Jingle condition beside it.
proc calls_jingle_error {stanza} {
    list [calls_error_condition $stanza] \
        [xsearch $stanza error * -ns urn:xmpp:jingle:errors:1 -get tag]
}

# Accept an inbound propose, leaving the call proceeded with no pc yet.
proc calls_accepted {sid peer} {
    c.conn feed [calls_jmi_in propose $sid $peer]
    c.calls accept -sid $sid
    c.conn clear
}

proc calls_session_iq {action sid from} {
    j iq -type set -from $from -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
            }
        }
    }
}

proc calls_transport_info_flood {sid from count} {
    j iq -type set -from $from -to user@test.example.com -id ti2 {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {
                    for {set i 1} {$i <= $count} {incr i} {
                        j candidate -foundation $i -component 1 -protocol udp \
                            -priority 2122260222 -ip 192.0.2.1 \
                            -port [expr {50000 + $i}] -type host
                    }
                }
            }
        }
    }
}

proc calls_transport_info {sid from} {
    j iq -type set -from $from -to user@test.example.com -id ti1 {
        j jingle -ns urn:xmpp:jingle:1 -action transport-info -sid $sid {
            j content -creator initiator -name audio {
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {
                    j candidate -foundation 1 -component 1 -protocol tcp \
                        -priority 2122260223 -ip 192.0.2.9 -port 9 -type host
                    j candidate -foundation 2 -component 1 -protocol udp \
                        -priority 2122260222 -ip 192.0.2.1 -port 54321 -type host
                }
            }
        }
    }
}

test calls-status-is-the-media-layers {calls status reports what calls run on: the media layer's status and every backend in the build, the open one marked open} \
    {*}$calls_env -body {
        set st [c.calls status]
        set open [::tacky::media backend]
        # The open backend is whichever the fixture opened (datachannel when
        # it is linked into the binding or the mock is there, webrtc on a
        # webrtc build, else remote): what matters is that status names it
        # open.
        list [lsort [dict keys $st]] \
            [expr {[dict get $st media] eq [::tacky::media status]}] \
            [expr {[dict get $st backends] eq [::tacky::media backends]}] \
            [expr {$open in {datachannel webrtc remote}}] [dict get $st backends $open]
    } -result {{backends media screen screen_with_camera} 1 1 1 open}

# -- Outbound JMI --

test calls-start-proposes {start rings the bare JID and emits <Outgoing>} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com/phone]
        set m [calls_last_written]
        set desc [xsearch $m propose description \
            -ns urn:xmpp:jingle:apps:rtp:1 -get @media]
        string map [list $sid SID] [list \
            [regexp {^tk-[0-9a-f]{32}$} $sid] \
            [calls_jmi_sent $m] \
            [xsearch $m -get @to] \
            $desc \
            [calls_events]]
    } -result [list 1 {propose SID} peer@example.com audio \
        {{<Outgoing> -sid SID -to peer@example.com -video 0}}]

test calls-start-with-video-says-so {a call placed with video says so on <Outgoing>} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com -video 1]
        string map [list $sid SID] [lindex [calls_events] end]
    } -result {<Outgoing> -sid SID -to peer@example.com -video 1}

test calls-an-end-says-whose-and-when {<Ended> and <Failed> name the other side's bare JID and the time} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-pw1 $::PEER]
        c calls reject -sid tk-pw1
        c.conn feed [calls_jmi_in propose tk-pw2 $::PEER]
        c.calls Finish tk-pw2 failed why -event Failed
        lmap e $::_emitted {
            if {[lindex $e 0] ne "calls" || [lindex $e 1] ni {<Ended> <Failed>}} continue
            set a [lrange $e 2 end]
            list [lindex $e 1] [dict get $a -peer] \
                [expr {abs([clock microseconds] - [dict get $a -timestamp]) < 5000000}]
        }
    } -result {{<Ended> peer@example.com 1} {<Failed> peer@example.com 1}}

test calls-hangup-while-proposed-retracts {a call cancelled before proceed retracts} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.calls hangup -sid $sid
        string map [list $sid SID] [list \
            [calls_jmi_sent [calls_last_written]] \
            [dict exists [calls_state] $sid] \
            [lindex [calls_events] end]]
    } -result [list {retract SID} 0 {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0}]

test calls-reject-while-proposed-retracts {rejecting a call we placed retracts it} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.calls reject -sid $sid
        string map [list $sid SID] [list \
            [calls_jmi_sent [calls_last_written]] \
            [dict exists [calls_state] $sid] \
            [lindex [calls_events] end]]
    } -result [list {retract SID} 0 {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0}]

# -- Inbound JMI --

test calls-propose-alerts {an inbound propose replies <ringing> and emits <Incoming>} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in1 $::PEER]
        list \
            [calls_jmi_sent [calls_last_written]] \
            [dict get [dict get [calls_state] tk-in1] state] \
            [calls_events]
    } -result {{ringing tk-in1} ringing {{<Incoming> -sid tk-in1 -from peer@example.com -video 0}}}

test calls-propose-carbon-ignored {our own propose carboned back is not a new call} \
    {*}$calls_env -body {
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-in2 user@test.example.com/other]
        list [calls_state] [c.conn get_written] [calls_events]
    } -result {{} {} {}}

test calls-propose-duplicate-ignored {a repeated sid does not re-ring} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in3 $::PEER]
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-in3 $::PEER]
        list [c.conn get_written] [llength [calls_events]]
    } -result {{} 1}

test calls-accept-proceeds {accept answers <proceed> and latches proceeded} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in4 $::PEER]
        c.conn clear
        c.calls accept -sid tk-in4
        list \
            [calls_jmi_sent [calls_last_written]] \
            [dict get [dict get [calls_state] tk-in4] state]
    } -result {{proceed tk-in4} proceeded}

test calls-reject-declines {reject answers <reject>, ends the call and forgets it} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in5 $::PEER]
        c.conn clear
        c.calls reject -sid tk-in5
        list \
            [calls_jmi_sent [calls_last_written]] \
            [dict exists [calls_state] tk-in5] \
            [lindex [calls_events] end]
    } -result {{reject tk-in5} 0 {<Ended> -sid tk-in5 -outcome declined -direction in -duration_ms 0 -video 0}}

proc calls_logged_reason {peerBare sid} {
    foreach m [dict get [c message messagestore get latest $peerBare] messages] {
        set c [dict get $m content]
        if {[dict get $c type] eq "call" && [dict get $c sid] eq $sid} {
            return [dict get $c reason]
        }
    }
    return ""
}

# -- Multi-device carbons --

test calls-proceed-by-sibling-ends-ring {another of our resources answering stops our ring} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in6 $::PEER]
        c.conn clear
        c.conn feed [calls_jmi_in proceed tk-in6 user@test.example.com/desktop]
        list \
            [dict exists [calls_state] tk-in6] \
            [lindex [calls_events] end]
    } -result {0 {<Ended> -sid tk-in6 -outcome other_device -direction in -duration_ms 0 -video 0}}

test calls-reject-by-sibling-ends-ring {another of our resources declining stops our ring: declined, the row's reason other_device} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in7 $::PEER]
        c.conn clear
        c.conn feed [calls_jmi_in reject tk-in7 user@test.example.com/desktop]
        list \
            [dict exists [calls_state] tk-in7] \
            [lindex [calls_events] end] \
            [calls_logged peer@example.com] \
            [calls_logged_reason peer@example.com tk-in7] \
            [llength [c.conn get_written]]
    } -result {0 {<Ended> -sid tk-in7 -outcome declined -direction in -duration_ms 0 -video 0} {{declined in 0 0 tk-in7}} other_device 0}

# -- XEP-0353 details --

proc calls_jmi_child {stanza action} {
    xsearch $stanza $action -ns urn:xmpp:jingle-message:0 -get node
}

test calls-jmi-messages-carry-store-and-reasons {every JMI message has the store hint; a retract says cancel and a reject decline} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        set propose [calls_last_written]
        c.calls hangup -sid $sid
        set retract [calls_last_written]
        c.conn feed [calls_jmi_in propose tk-st1 $::PEER]
        set ringing [calls_last_written]
        c.calls reject -sid tk-st1
        set reject [calls_last_written]
        list [lmap m [list $propose $retract $ringing $reject] {
                expr {[xsearch $m store -ns urn:xmpp:hints -get node] ne ""} }] \
            [xsearch [calls_jmi_child $retract retract] reason * -get tag] \
            [xsearch [calls_jmi_child $reject reject] reason * -get tag]
    } -result {{1 1 1 1} cancel decline}

test calls-retract-after-proceed-ends-the-call {a caller retracting after our proceed, before any session, ends the call at once as missed} \
    {*}$calls_env -body {
        calls_accepted tk-rp1 $::PEER
        c.conn feed [calls_jmi_in retract tk-rp1 $::PEER]
        list [dict exists [calls_state] tk-rp1] [lindex [calls_events] end]
    } -result {0 {<Ended> -sid tk-rp1 -outcome missed -direction in -duration_ms 0 -video 0}}

test calls-accept-from-a-sibling-ends-the-ring {the old <accept/> from another of our devices stops our ring as other_device} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-ac1 $::PEER]
        c.conn feed [calls_jmi_in accept tk-ac1 user@test.example.com/desktop]
        set sibling [list [dict exists [calls_state] tk-ac1] [lindex [calls_events] end]]
        c.conn feed [calls_jmi_in propose tk-ac2 $::PEER]
        c.conn feed [calls_jmi_in accept tk-ac2 $::PEER]
        list $sibling [dict get [calls_state] tk-ac2 state]
    } -result {{0 {<Ended> -sid tk-ac1 -outcome other_device -direction in -duration_ms 0 -video 0}} ringing}

test calls-crossing-propose-with-the-higher-sid-is-rejected \
    {their propose crossing ours with a higher sid is rejected with tie-break and expired, and does not ring} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn feed [calls_jmi_in propose "${sid}z" $::PEER]
        set m [calls_last_written]
        set r [calls_jmi_child $m reject]
        string map [list $sid SID] [list [xsearch $r -get @id] [xsearch $m -get @to] \
            [xsearch $r reason * -get tag] [expr {[xsearch $r tie-break -get node] ne ""}] \
            [dict keys [calls_state]] [llength [lsearch -all -index 0 [calls_events] <Incoming>]]]
    } -result {SIDz peer@example.com/phone expired 1 SID 0}

test calls-crossing-propose-with-the-lower-sid-wins \
    {their propose crossing ours with a lower sid wins: ours ends unanswered (tie-break) and theirs rings} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in propose tk-0 $::PEER]
        string map [list $sid SID] [list [dict keys [calls_state]] \
            [lsearch -inline -index 0 [calls_events] <Ended>] \
            [dict get [calls_state] tk-0 state]]
    } -result {tk-0 {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0 -reason tie-break} ringing}

test calls-crossing-propose-with-the-same-sid-goes-to-the-lower-jid \
    {proposes crossing with one sid are decided by JID: peer@example.com is below user@test.example.com, so theirs rings in place of ours} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in propose $sid $::PEER]
        string map [list $sid SID] [list [dict get [calls_state] $sid initiator] \
            [dict get [calls_state] $sid state] [lindex [lsearch -inline -index 0 [calls_events] <Ended>] 4]]
    } -result {0 ringing unanswered}

# Proposes that cross with theirs read first (anotherim-js #279): it rings
# here already as our user presses Call. The peer settles the two by the
# sids and says nothing for the one it gives up, so its ring is ours to end.

# What we wrote of XEP-0353: {action sid to}, tie-break added where it says so.
proc calls_jmi_wire {} {
    set out {}
    foreach w [c.conn get_written] {
        set n [xsearch $w * -ns urn:xmpp:jingle-message:0 -get node]
        if {$n eq ""} continue
        set e [list [dict get $n tag] [xsearch $n -get @id] [xsearch $w -get @to]]
        if {[xsearch $n tie-break -get node] ne ""} {
            lappend e [lindex [xsearch $n reason * -gather tag] 0]/tie-break
        }
        lappend out $e
    }
    return $out
}

proc calls_with_tie_break {msg} {
    set n [lindex [dict get $msg children] 0]
    dict lappend n children [j tie-break -ns urn:xmpp:jingle-message:0]
    dict set msg children [list $n]
    return $msg
}

test calls-start-over-their-ring-ours-wins {their call rings here as we call them, and our sid is the lower: theirs is rejected for the tie-break and its ring ends, told with the reason, before ours goes out; no row, nothing missed} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed $args }}}
        c.conn feed [calls_jmi_in propose zz-theirs $::PEER]
        c.conn clear
        set ::_emitted {}
        set sid [c.calls start -to peer@example.com -video 1]
        set row [lindex [c.calls list] 0]
        string map [list $sid SID] [list [calls_jmi_wire] [calls_events] [dict keys [calls_state]] \
            [dict get $row state] [dict get $row video_local] [calls_logged peer@example.com] $::missed]
    } -result {{{reject zz-theirs peer@example.com/phone expired/tie-break} {propose SID peer@example.com}} {{<Ended> -sid zz-theirs -outcome declined -direction in -duration_ms 0 -video 0 -reason tie-break} {<Outgoing> -sid SID -to peer@example.com -video 1}} SID proposed 1 {} {}}

test calls-start-over-their-ring-theirs-wins {theirs has the lower sid: ours goes out all the same, for the peer to turn away, which ends ours with the reason and no row; theirs rings on and is answered as any} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-0 $::PEER]
        c.conn clear
        set sid [c.calls start -to peer@example.com]
        set out [list [calls_jmi_wire] [dict get [calls_state] tk-0 state]]
        c.conn feed [calls_with_tie_break [calls_jmi_in reject $sid $::PEER expired]]
        lappend out [lindex [calls_events] end] [dict keys [calls_state]]
        c.conn clear
        c.calls accept -sid tk-0
        lappend out [calls_jmi_wire] [dict get [calls_state] tk-0 state] [calls_logged peer@example.com]
        string map [list $sid SID] $out
    } -result {{{propose SID peer@example.com}} ringing {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0 -reason tie-break} tk-0 {{proceed tk-0 peer@example.com/phone}} proceeded {}}

test calls-accept-theirs-while-ours-waits {their call answered here before the peer turned ours away: ours is retracted, so that it rings on none of their devices, and one call is left} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-0 $::PEER]
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.calls accept -sid tk-0
        string map [list $sid SID] [list [calls_jmi_wire] [lindex [calls_events] end] \
            [dict keys [calls_state]] [calls_logged peer@example.com]]
    } -result {{{retract SID peer@example.com expired/tie-break} {proceed tk-0 peer@example.com/phone}} {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0 -reason tie-break} tk-0 {}}

test calls-ours-answered-while-theirs-rings {another device of the contact's answers our call while theirs, with the lower sid, still rings here: theirs is over} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-0 $::PEER]
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn feed [calls_jmi_in proceed $sid peer@example.com/desktop]
        string map [list $sid SID] [list [calls_jmi_wire] [lindex [calls_events] end] \
            [dict keys [calls_state]] [dict get [calls_state] $sid peer]]
    } -result {{{reject tk-0 peer@example.com/phone expired/tie-break}} {<Ended> -sid tk-0 -outcome declined -direction in -duration_ms 0 -video 0 -reason tie-break} SID peer@example.com/desktop}

test calls-start-leaves-another-contacts-ring {a call to one contact while another's rings: that ring is nobody's tie-break} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose zz-other other@example.com/phone]
        c.conn clear
        set sid [c.calls start -to peer@example.com]
        string map [list $sid SID] [list [calls_jmi_wire] [dict get [calls_state] zz-other state]]
    } -result {{{propose SID peer@example.com}} ringing}

test calls-crossing-leaves-no-row {ours given up for theirs, by their propose or by their reject: no row for the call that went} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in propose tk-0 $::PEER]
        c.calls reject -sid tk-0
        set sid2 [c.calls start -to peer@example.com]
        c.conn feed [calls_with_tie_break [calls_jmi_in reject $sid2 $::PEER expired]]
        calls_logged peer@example.com
    } -result {{declined in 0 0 tk-0}}

test calls-message-without-a-to-is-still-read {a JMI message the server delivered with no to attribute is handled, not refused} \
    {*}$calls_env -body {
        set m [calls_jmi_in propose tk-nt1 $::PEER]
        dict unset m attrs to
        c.conn feed $m
        dict get [calls_state] tk-nt1 state
    } -result ringing

test calls-tie-break-reject-is-not-a-decline {a reject carrying tie-break ends our propose unanswered, not declined} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        set m [calls_jmi_in reject $sid $::PEER]
        set r [xsearch $m reject -ns urn:xmpp:jingle-message:0 -get node]
        dict lappend r children [j tie-break -ns urn:xmpp:jingle-message:0]
        dict set m children [list $r]
        c.conn feed $m
        dict get [lrange [lindex [calls_events] end] 1 end] -outcome
    } -result unanswered

proc calls_delayed_propose {sid from by age} {
    set m [calls_jmi_in propose $sid $from]
    set stamp [clock format [expr {[clock seconds] - $age}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    dict lappend m children [j delay -ns urn:xmpp:delay -from $by -stamp $stamp]
    return $m
}

test calls-stale-propose-does-not-ring {a propose our server held longer than a ring is logged missed, rings nobody and tells the caller nothing} \
    {*}$calls_env -body {
        c.conn clear
        c.conn feed [calls_delayed_propose tk-old1 $::PEER test.example.com 600]
        list [c.conn get_written] [llength [lsearch -all -index 0 [calls_events] <Incoming>]] \
            [dict exists [calls_state] tk-old1] \
            [lmap m [dict get [c message messagestore get latest peer@example.com] messages] {
                dict get $m content state }]
    } -result {{} 0 0 missed}

test calls-sender-delay-is-not-trusted {a propose whose delay the sender stamped itself rings as a live one} \
    {*}$calls_env -body {
        c.conn feed [calls_delayed_propose tk-old2 $::PEER peer@example.com 600]
        set first [dict get [calls_state] tk-old2 state]
        # One call at a time: the first is over before the second may ring.
        c.calls reject -sid tk-old2
        c.conn feed [calls_delayed_propose tk-old3 $::PEER test.example.com 5]
        list $first [dict get [calls_state] tk-old3 state]
    } -result {ringing ringing}

test calls-server-stamp-outside-the-offline-window-is-not-trusted {a propose stamped with our own domain after a live message closed the offline window rings: the stamp is the caller's claim, not the server's} \
    {*}$calls_env -body {
        c.conn feed [j message -from $::PEER -to test@test.example.com -type chat {
            j body -body "closing the offline window"
        }]
        c.conn feed [calls_delayed_propose tk-old4 $::PEER test.example.com 600]
        dict get [calls_state] tk-old4 state
    } -result ringing

# The stamp is the server's clock, the age ours (message/stamps.tcl,
# "One clock"): the offset XEP-0202 measured moves one onto the other. The
# user's iPhone of 2026-11-18, two minutes fast, read a propose the server
# had held ten seconds as 130 s old and missed the call without a ring.
test calls-propose-age-is-read-on-the-servers-clock {with the device's clock two minutes fast, a propose our server stamped 130 s ago by our reading waited ten seconds by its own, and rings} \
    {*}$calls_env -body {
        # The server's clock less ours: 120 s behind.
        tacky_server_time -120000 c
        c.conn feed [calls_delayed_propose tk-sk1 $::PEER test.example.com 130]
        dict get [calls_state] tk-sk1 state
    } -result ringing

test calls-stale-verdict-forgives-the-skew-until-this-session-measured-it {a propose our server stamped 127 s ago rings while this session's server time is not in; once an answer of no offset makes the age exact, the same propose is missed as stale} \
    {*}$calls_env -body {
        c.conn feed [calls_delayed_propose tk-sk2 $::PEER test.example.com 127]
        set first [dict get [calls_state] tk-sk2 state]
        # One call at a time: the first is over before the second may ring.
        c.calls reject -sid tk-sk2
        tacky_server_time 0 c
        c.conn feed [calls_delayed_propose tk-sk3 $::PEER test.example.com 127]
        list $first [dict exists [calls_state] tk-sk3] \
            [lsearch -inline -index 4 [calls_logged peer@example.com] tk-sk3]
    } -result {ringing 0 {missed in 0 0 tk-sk3}}

# An offset kept from an earlier session that would age the propose (the
# server ahead by two hours then: a device clock set right since) is not
# believed until this session measured it again.
test calls-stale-stored-offset-does-not-age-a-fresh-propose {with an offset of +2 h kept from an earlier session and this session's answer not in, a propose our server stamped ten seconds ago rings} \
    {*}$calls_env -body {
        tacky_server_time 7200000 c
        # Away three hours (the offline floor below the two), then the next
        # fresh stream: the kept offset is no longer this session's.
        [c store] commit [list [::tacky::core::storage::op_module_put_text \
            [c account_id] message activity [expr {[clock microseconds] - 3 * 3600 * 1000000}]]]
        c.conn fire_ready 0
        c.conn feed [calls_delayed_propose tk-sk5 $::PEER test.example.com 10]
        dict get [calls_state] tk-sk5 state
    } -result ringing

test calls-stale-bound-is-the-ring-once-an-offset-is-known {with an offset of -120 s kept from an earlier session and this session's answer not in, a propose our server stamped 70 s ago (190 s by our fast reading) is missed as stale: no allowance once an offset is known} \
    {*}$calls_env -body {
        tacky_server_time -120000 c
        c.conn fire_ready 0
        c.conn feed [calls_delayed_propose tk-sk7 $::PEER test.example.com 190]
        list [dict exists [calls_state] tk-sk7] \
            [lsearch -inline -index 4 [calls_logged peer@example.com] tk-sk7]
    } -result {0 {missed in 0 0 tk-sk7}}

test calls-late-second-proceed-is-retracted {a second resource of the peer proceeding after the first is sent a retract of its own} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::PEER]
        c.conn clear
        c.conn feed [calls_jmi_in proceed $sid peer@example.com/laptop]
        set m [lindex [lsearch -all -inline -index 0 [lmap w [c.conn get_written] { list [dict get $w tag] $w }] message] end 1]
        string map [list $sid SID] [list [xsearch $m -get @to] [calls_jmi_sent $m] \
            [dict get [calls_state] $sid peer]]
    } -result {peer@example.com/laptop {retract SID} peer@example.com/phone}

# Carbons (XEP-0280): a sibling's own JMI message comes back as a <sent>
# carbon, the peer's to a sibling as a <received> one.
proc calls_carbon {kind inner} {
    j message -from user@test.example.com -to user@test.example.com/res -type chat {
        j $kind -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j #as-is $inner
            }
        }
    }
}

proc calls_jmi_out {action sid from to} {
    set m [calls_jmi_in $action $sid $from]
    dict set m attrs to $to
    return $m
}

test calls-carbon-of-a-sibling-proceed-ends-the-ring {a sent carbon of another device's proceed stops our ring as other_device} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-cb1 $::PEER]
        c.conn feed [calls_carbon sent [calls_jmi_out proceed tk-cb1 user@test.example.com/desktop $::PEER]]
        list [dict exists [calls_state] tk-cb1] [lindex [lindex [calls_events] end] 0] \
            [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]
    } -result {0 <Ended> other_device}

test calls-carbon-of-a-sibling-reject-ends-the-ring {a sent carbon of another device's reject stops our ring as declined (elsewhere)} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-cb2 $::PEER]
        c.conn feed [calls_carbon sent [calls_jmi_out reject tk-cb2 user@test.example.com/desktop $::PEER]]
        dict get [lrange [lindex [calls_events] end] 1 end] -outcome
    } -result declined

test calls-carbon-of-a-retract-to-a-sibling-is-not-ours {the peer's retract to the sibling that proceeded late, carboned to us, does not end the call we took} \
    {*}$calls_env -body {
        calls_accepted tk-cb3 $::PEER
        c.conn feed [calls_carbon received [calls_jmi_out retract tk-cb3 $::PEER user@test.example.com/desktop]]
        dict get [calls_state] tk-cb3 state
    } -result proceeded

test calls-forged-carbon-is-not-a-sibling {a carbon wrapper from another account is not our device's word} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-cb4 $::PEER]
        set forged [calls_carbon sent [calls_jmi_out proceed tk-cb4 user@test.example.com/desktop $::PEER]]
        dict set forged attrs from mallory@example.com/x
        c.conn feed $forged
        dict get [calls_state] tk-cb4 state
    } -result ringing

test calls-stranger-proceed-reject-retract-change-nothing {a proceed, reject or retract from another account is ignored on either side of a call} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        foreach action {proceed reject retract} {
            c.conn feed [calls_jmi_in $action $sid stranger@example.com/x]
        }
        set ours [list [dict get [calls_state] $sid state] [dict get [calls_state] $sid peer]]
        # One call at a time: ours is over before another may ring.
        c.calls hangup -sid $sid
        c.conn feed [calls_jmi_in propose tk-sx1 other@example.com/pad]
        foreach action {proceed reject retract} {
            c.conn feed [calls_jmi_in $action tk-sx1 stranger@example.com/x]
        }
        list {*}$ours [dict get [calls_state] tk-sx1 state]
    } -result {proposed peer@example.com ringing}

# -- Sender binding --

test calls-ringing-binds-to-peer {only the called account's resources may report ringing} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in ringing $sid stranger@example.com/x]
        set afterStranger [llength [calls_events]]
        c.conn feed [calls_jmi_in ringing $sid $::PEER]
        string map [list $sid SID] [list $afterStranger [lindex [calls_events] end]]
    } -result [list 1 {<Ringing> -sid SID}]

test calls-session-initiate-hides-unknown-sid \
    {an initiate with no JMI proceed of ours (a plain-Jingle call) is refused service-unavailable, not unknown-session, and a wrong sender for a live sid gets the same answer, so a guessed sid is never confirmed} \
    {*}$calls_env -body {
        calls_accepted tk-in8 $::PEER
        c.conn feed [calls_session_iq session-initiate tk-nosuch $::PEER]
        set unknown [calls_jingle_error [calls_last_written]]
        c.conn feed [calls_session_iq session-initiate tk-in8 stranger@example.com/x]
        set stranger [calls_jingle_error [calls_last_written]]
        list $unknown $stranger [dict exists [calls_state] tk-nosuch]
    } -result {{service-unavailable {}} {service-unavailable {}} 0}

# -- IQ ordering --

test calls-session-initiate-needs-proceed {a session-initiate we never agreed to is out of order} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in9 $::PEER]
        c.conn clear
        c.conn feed [calls_session_iq session-initiate tk-in9 $::PEER]
        calls_jingle_error [calls_last_written]
    } -result {unexpected-request out-of-order}

test calls-session-accept-needs-pc {a session-accept with no pc yet is out of order} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn feed [calls_session_iq session-accept $sid $::PEER]
        calls_jingle_error [calls_last_written]
    } -result {unexpected-request out-of-order}

test calls-session-accept-to-the-callee-is-out-of-order {only the initiator takes a session-accept} \
    {*}$calls_env -body {
        calls_accepted tk-acc1 $::PEER
        c.conn feed [calls_session_iq session-accept tk-acc1 $::PEER]
        calls_jingle_error [calls_last_written]
    } -result {unexpected-request out-of-order}

test calls-session-terminate-from-a-stranger-is-refused-unacked \
    {a terminate from anyone but the peer is unknown-session, never acked, and the call goes on} \
    {*}$calls_env -body {
        calls_accepted tk-term1 $::PEER
        c.conn feed [calls_session_iq session-terminate tk-term1 peer@example.com/laptop]
        set other [calls_last_written]
        c.conn feed [calls_session_iq session-terminate tk-term1 stranger@example.com/x]
        set stranger [calls_last_written]
        list [xsearch $other -get @type] [calls_jingle_error $other] \
            [xsearch $stranger -get @type] [calls_jingle_error $stranger] \
            [dict get [calls_state] tk-term1 state] [calls_events]
    } -result {error {item-not-found unknown-session} error {item-not-found unknown-session} proceeded {{<Incoming> -sid tk-term1 -from peer@example.com -video 0}}}

test calls-unknown-action-is-bad-request {an action XEP-0166 does not define is bad-request} \
    {*}$calls_env -body {
        calls_accepted tk-act1 $::PEER
        c.conn feed [calls_session_iq session-dance tk-act1 $::PEER]
        calls_jingle_error [calls_last_written]
    } -result {bad-request {}}

test calls-mid-session-action-before-the-session-is-out-of-order \
    {a session-info, content-add or transport-replace before any session-initiate is out of order} \
    {*}$calls_env -body {
        calls_accepted tk-act2 $::PEER
        set out {}
        foreach action {session-info content-add transport-replace} {
            c.conn feed [calls_session_iq $action tk-act2 $::PEER]
            lappend out [calls_jingle_error [calls_last_written]]
        }
        set out
    } -result {{unexpected-request out-of-order} {unexpected-request out-of-order} {unexpected-request out-of-order}}

test calls-our-own-sid-as-an-initiate-is-a-tie-break \
    {a session-initiate for a call we placed, once the peer proceeded, loses to ours: conflict and tie-break} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid $::PEER]
        c.conn feed [calls_session_iq session-initiate $sid $::PEER]
        calls_jingle_error [calls_last_written]
    } -result {conflict tie-break}

# -- transport-info --

test calls-transport-info-skips-unusable-candidate \
    {a tcp candidate is dropped; the udp one still buffers and the iq is acked} \
    {*}$calls_env -body {
        calls_accepted tk-test1 $::PEER
        c.conn feed [calls_transport_info tk-test1 $::PEER]
        set call [dict get [calls_state] tk-test1]
        list \
            [dict get $call pending_remote_candidates] \
            [xsearch [calls_last_written] -get @type]
    } -result {{{audio {candidate:2 1 udp 2122260222 192.0.2.1 54321 typ host}}} result}

test calls-transport-info-buffer-capped {a peer cannot buffer candidates without bound} \
    {*}$calls_env -body {
        calls_accepted tk-in10 $::PEER
        c.conn feed [calls_transport_info_flood tk-in10 $::PEER 100]
        set call [dict get [calls_state] tk-in10]
        list \
            [llength [dict get $call pending_remote_candidates]] \
            [xsearch [calls_last_written] -get @type]
    } -result {64 result}

# -- Peer connection state --

# Past the grace period, so its timer has fired.
proc calls_wait_grace {} {
    after [expr {$::tacky_calls::DISCONNECT_GRACE_MS + 30}] {set ::calls_grace 1}
    vwait ::calls_grace
}

set calls_grace_env $calls_env
dict append calls_grace_env -setup "\nset ::tacky_calls::DISCONNECT_GRACE_MS 20"
dict append calls_grace_env -cleanup "\nset ::tacky_calls::DISCONNECT_GRACE_MS 2000"

test calls-pc-disconnected-warns {a media path that stays down past the grace period warns without ending the call} \
    {*}$calls_grace_env -body {
        c.conn feed [calls_jmi_in propose tk-in11 $::PEER]
        c.calls accept -sid tk-in11
        c.calls OnPcState tk-in11 disconnected
        set before [lindex [calls_events] end 0]
        calls_wait_grace
        list $before \
            [lindex [calls_events] end] \
            [dict get [dict get [calls_state] tk-in11] state]
    } -result {<Incoming> {<Warning> -sid tk-in11 -reason {media path interrupted}} proceeded}

test calls-pc-disconnect-recovered-is-quiet {a media path that comes back inside the grace period warns of nothing} \
    {*}$calls_grace_env -body {
        c.conn feed [calls_jmi_in propose tk-in12 $::PEER]
        c.calls accept -sid tk-in12
        c.calls OnPcState tk-in12 disconnected
        c.calls OnPcState tk-in12 connected
        calls_wait_grace
        lmap e [calls_events] { lindex $e 0 }
    } -result {<Incoming> <Active>}

test calls-active-says-since-when {<Active> carries when the call first connected, and an ICE restart's reconnect keeps it} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in14 $::PEER]
        c.calls accept -sid tk-in14
        set before [clock microseconds]
        c.calls OnPcState tk-in14 connected
        set first [dict get [lrange [lindex [calls_events] end] 1 end] -since]
        c.calls OnPcState tk-in14 connecting
        c.calls OnPcState tk-in14 connected
        set again [dict get [lrange [lindex [calls_events] end] 1 end] -since]
        list [lmap e [calls_events] { lindex $e 0 }] \
            [expr {[string is entier -strict $first] && $first >= $before && $first <= [clock microseconds]}] \
            [expr {$again == $first}] [expr {$first == [dict get [calls_state] tk-in14 answered_ts]}]
    } -result {{<Incoming> <Active> <Active>} 1 1 1}

# A peer hanging up closes its side before its session-terminate arrives.
test calls-pc-disconnect-then-hangup-is-quiet {a call that ends inside the grace period warns of nothing} \
    {*}$calls_grace_env -body {
        c.conn feed [calls_jmi_in propose tk-in13 $::PEER]
        c.calls accept -sid tk-in13
        c.calls OnPcState tk-in13 disconnected
        c.calls hangup -sid tk-in13
        calls_wait_grace
        lmap e [calls_events] { lindex $e 0 }
    } -result {<Incoming> <Ended>}

# -- Stream reset --

test calls-fresh-stream-keeps-an-answered-call {answered here, the caller's session not come: the call waits on over a new session, under another resource too, and the host hears nothing of it; the session that comes is taken (issue #197)} \
    {*}$calls_env -body {
        lmap res {res other} {
            set sid tk-fs-$res
            calls_accepted $sid $::PEER
            c.conn configure -bound-jid user@test.example.com/$res
            set n [llength [calls_events]]
            c.conn fire_ready 0
            set out [list [dict get [calls_state] $sid state] [lrange [calls_events] $n end]]
            c.conn clear
            c.conn feed [j iq -type set -from $::PEER -to user@test.example.com/$res -id fs-$res {
                j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid {
                    j content -creator initiator -name audio {
                        j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                            j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                        }
                        j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                            j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                        }
                    }
                }
            }]
            foreach w [c.conn get_written] { if {[xsearch $w -get @id] eq "fs-$res"} { lappend out [xsearch $w -get @type] } }
            lappend out [dict get [calls_state] $sid jingle]
            c.calls hangup -sid $sid
            set out
        }
    } -result {{proceeded {} result 1} {proceeded {} result 1}}

test calls-fresh-stream-an-answered-call-still-ends {kept over a new session, no session of the caller's coming: the setup watch ends it} \
    {*}$calls_env -body {
        calls_accepted tk-fs2 $::PEER
        c.conn fire_ready 0
        c.calls OnSetupTimeout tk-fs2
        list [calls_state] [lsearch -all -inline -regexp [lmap e [calls_events] { lindex $e 0 }] {^<(Ended|Failed)>$}]
    } -result {{} <Failed>}

test calls-resumed-stream-keeps-calls {resumption keeps the session, so calls survive} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in13 $::PEER]
        c.conn fire_ready 1
        dict get [dict get [calls_state] tk-in13] state
    } -result ringing

# -- Enumeration --

test calls-list-empty {nothing in flight is an empty list, not an error} \
    {*}$calls_env -body {
        c.calls list
    } -result {}

test calls-list-outgoing {a call we placed reports outgoing, proposed and a bare peer} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com/phone]
        set rows [c.calls list]
        string map [list $sid SID] [list [llength $rows] [lindex $rows 0]]
    } -result {1 {sid SID peer peer@example.com direction outgoing state proposed peer_ringing 0 group {} video_local 0 video_remote 0 held 0 audio_muted 0 video_muted 0 peer_held 0 peer_audio_muted 0 peer_video_muted 0 encryption none omemo_trust {} gateway {} sas_committed 0 screen 0 screen_with_camera 0 sas {} sas_emoji {} sas_names {}}}

test calls-list-incoming {a call rung at us reports incoming, in tacky's own word for it} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in20 $::PEER]
        lindex [c.calls list] 0
    } -result {sid tk-in20 peer peer@example.com direction incoming state ringing peer_ringing 0 group {} video_local 0 video_remote 0 held 0 audio_muted 0 video_muted 0 peer_held 0 peer_audio_muted 0 peer_video_muted 0 encryption none omemo_trust {} gateway {} sas_committed 0 screen 0 screen_with_camera 0 sas {} sas_emoji {} sas_names {}}

test calls-list-peer-ringing {a peer device alerting is recorded, and moves no state} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in ringing $sid $::PEER]
        set entry [lindex [c.calls list] 0]
        list [dict get $entry peer_ringing] [dict get $entry state] \
            [dict get [dict get [calls_state] $sid] state]
    } -result {1 proposed proposed}

test calls-list-drops-ended {a call that ended is gone, so a snapshot never carries one} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.calls hangup -sid $sid
        c.calls list
    } -result {}

test calls-list-drops-on-fresh-stream {a new session takes off the list what we proposed, and leaves what rings} \
    {*}$calls_env -body {
        c.calls start -to peer@example.com
        c.conn fire_ready 0
        set out [list [c.calls list]]
        c.conn feed [calls_jmi_in propose tk-in21 $::PEER]
        c.conn fire_ready 0
        lappend out [lmap row [c.calls list] { list [dict get $row sid] [dict get $row state] }]
    } -result {{} {{tk-in21 ringing}}}

test calls-list-two-calls {calling out while rung at is allowed, and each call keeps its own direction} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-in22 other@example.com/tablet]
        c.calls start -to peer@example.com
        set out {}
        foreach entry [c.calls list] {
            lappend out [dict get $entry peer] [dict get $entry direction]
        }
        lsort -stride 2 $out
    } -result {other@example.com incoming peer@example.com outgoing}

# -- Codec filtering --

test calls-filter-codecs-audio {non-opus payload-types are stripped from audio, other children kept} \
    {*}$calls_env -body {
        # The datachannel backend's codecs (opus, VP8) are the filter under test,
        # over the mock binding so a build without the real one runs it too;
        # the fixture may be on remote, which has no opinion.
        mockrtc::install
        ::tacky::media close; ::tacky::media open datachannel
        try {
            set jingle [j jingle -ns urn:xmpp:jingle:1 {
                j content -creator initiator -name audio {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type -id 111 -name opus -clockrate 48000
                        j payload-type -id 0 -name PCMU -clockrate 8000
                        j payload-type -id 101 -name telephone-event -clockrate 8000
                        j rtcp-mux -ns urn:xmpp:jingle:apps:rtp:1
                    }
                }
            }]
            set filtered [c.calls FilterCodecs $jingle]
            set desc [xsearch $filtered content description \
                -ns urn:xmpp:jingle:apps:rtp:1 -get node]
            list \
                [xsearch $desc payload-type -gather @name] \
                [llength [xsearch $desc rtcp-mux -gather node]]
        } finally {
            ::tacky::media close
            mockrtc::uninstall
        }
    } -result {opus 1}

test calls-filter-codecs-video {video keeps VP8, drops H264/VP9/rtx} \
    {*}$calls_env -body {
        # The datachannel backend's codecs (opus, VP8) are the filter under test,
        # over the mock binding so a build without the real one runs it too;
        # the fixture may be on remote, which has no opinion.
        mockrtc::install
        ::tacky::media close; ::tacky::media open datachannel
        try {
            set jingle [j jingle -ns urn:xmpp:jingle:1 {
                j content -creator initiator -name video {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
                        j payload-type -id 96 -name VP8 -clockrate 90000
                        j payload-type -id 98 -name VP9 -clockrate 90000
                        j payload-type -id 102 -name H264 -clockrate 90000
                        j payload-type -id 97 -name rtx -clockrate 90000
                        j rtcp-mux -ns urn:xmpp:jingle:apps:rtp:1
                    }
                }
            }]
            set filtered [c.calls FilterCodecs $jingle]
            set desc [xsearch $filtered content description \
                -ns urn:xmpp:jingle:apps:rtp:1 -get node]
            xsearch $desc payload-type -gather @name
        } finally {
            ::tacky::media close
            mockrtc::uninstall
        }
    } -result {VP8}

# -- The remote engine's reports do not count here --

test calls-native-ignores-remote-reports {with the native engine, a page's reports are dropped} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.calls local_description -sid $sid -sdp "v=0\r\n" -type offer
        c.calls local_candidate -sid $sid -candidate candidate:x -mid 0
        c.calls media_state -sid $sid -state connected
        c.calls media_failed -sid $sid -reason x
        list [llength [c.conn get_written]] [dict get [calls_state] $sid state]
    } -result {0 proposed}

# -- What a call leaves behind ------------------------------------------------
#
# Every way a call ends names its outcome on <Ended>/<Failed> and writes one
# row into the peer's chat, so history reads "Missed call" or "Outgoing call,
# 3 min" the way Dino's does.

test calls-retracted-ring-is-a-missed-call {a caller who takes the call back leaves a missed call in the chat} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-log1 $PEER]
        c.conn feed [calls_jmi_in retract tk-log1 $PEER]
        set new [lmap e $::_emitted {
            if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<New>"} continue
            dict get [dict get [lrange $e 2 end] -message] content type
        }]
        list [calls_logged peer@example.com] [lindex [calls_events] end] $new
    } -result {{{missed in 0 0 tk-log1}} {<Ended> -sid tk-log1 -outcome missed -direction in -duration_ms 0 -video 0} call}

test calls-peer-reject-is-declined {a callee's reject of our propose is logged as declined, outgoing} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in reject $sid $PEER]
        calls_logged peer@example.com
    } -match glob -result {{declined out 0 0 tk-*}}

test calls-our-reject-is-declined-incoming {our own reject is logged as declined, incoming} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-log3 $PEER]
        c.calls reject -sid tk-log3
        calls_logged peer@example.com
    } -result {{declined in 0 0 tk-log3}}

test calls-sibling-answer-is-other-device {a sibling device answering is logged as other_device} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-log4 $PEER]
        c.conn feed [calls_jmi_in proceed tk-log4 user@test.example.com/tablet]
        calls_logged peer@example.com
    } -result {{other_device in 0 0 tk-log4}}

test calls-ring-times-out-as-missed {an incoming call nobody answers rings out as missed, and the caller is told with a <timeout/> reject} \
    {*}$calls_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 40
        try {
            c.conn feed [calls_jmi_in propose tk-log5 $PEER]
            c.conn clear
            after 120 {set ::rang 1}; vwait ::rang
            set m [calls_last_written]
            list [calls_logged peer@example.com] [llength [c.conn get_written]] \
                [calls_jmi_sent $m] [xsearch $m -get @to] [xsearch $m reject reason * -get tag] \
                [dict exists [calls_state] tk-log5]
        } finally { set ::tacky_calls::RING_TIMEOUT_MS 60000 }
    } -result {{{missed in 0 0 tk-log5}} 1 {reject tk-log5} peer@example.com/phone timeout 0}

# The reason a call's row keeps beside its state (calls_logged leaves it out).

# -- One call at a time: a propose while any call is up is turned away busy --

test calls-busy-while-in-a-call {a propose while a call is up rings nothing, is rejected with <busy/> and logged missed} \
    {*}$calls_env -body {
        calls_accepted tk-bz1 $PEER
        c.conn feed [calls_jmi_in propose tk-bz2 other@example.com/x]
        set m [calls_last_written]
        list [dict keys [calls_state]] [calls_jmi_sent $m] [xsearch $m -get @to] \
            [xsearch $m reject reason * -get tag] \
            [lmap e [calls_events] { lindex $e 0 }] \
            [calls_logged other@example.com] [calls_logged_reason other@example.com tk-bz2]
    } -result {tk-bz1 {reject tk-bz2} other@example.com/x busy {<Incoming> <Ended>} {{missed in 0 0 tk-bz2}} busy}

test calls-propose-while-calling-is-busy {calling one contact, another's propose is turned away busy, and ours goes on} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-bz3 other@example.com/x]
        set m [calls_last_written]
        list [dict get [calls_state] $sid state] [dict exists [calls_state] tk-bz3] \
            [calls_jmi_sent $m] [xsearch $m reject reason * -get tag] \
            [lindex [calls_events] end]
    } -result {proposed 0 {reject tk-bz3} busy {<Ended> -sid tk-bz3 -outcome missed -direction in -duration_ms 0 -video 0}}

test calls-busy-during-a-group-call-leg {a group call's leg counts as a call: a propose meanwhile is turned away busy} \
    {*}$calls_env -body {
        set leg [c.calls StartGroupSession -room room@muc.example.com -peer bob@example.com/desk]
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-bz4 other@example.com/x]
        list [dict keys [calls_state]] [calls_jmi_sent [calls_last_written]] \
            [xsearch [calls_last_written] reject reason * -get tag]
    } -match glob -result {tk-* {reject tk-bz4} busy}

test calls-busy-propose-is-still-video-aware {a video propose turned away busy is logged as a missed video call} \
    {*}$calls_env -body {
        calls_accepted tk-bz5 $PEER
        c.conn feed [j message -from other@example.com/x -to user@test.example.com -type chat {
            j propose -ns urn:xmpp:jingle-message:0 -id tk-bz6 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media video
            }
        }]
        calls_logged other@example.com
    } -result {{missed in 0 1 tk-bz6}}

test calls-crossing-propose-is-not-busy {a crossing propose from the account we are calling is still the tie-break, not busy} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn feed [calls_jmi_in propose aa-cross $::PEER]
        # Theirs wins (aa- sorts before tk-): ours is given up and theirs rings.
        list [dict exists [calls_state] $sid] [dict get [calls_state] aa-cross state] \
            [calls_jmi_sent [calls_last_written]]
    } -result {0 ringing {ringing aa-cross}}

test calls-missed-rings-go-on-the-bus {a ring the caller took back, one that ran out and one turned away busy are each a calls:<Missed> on the bus, with why} \
    {*}$calls_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 40
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} {
            lappend ::missed [list {*}[dict remove $args -timestamp] \
                ts=[string is entier -strict [dict get $args -timestamp]]]
        }}}
        try {
            c.conn feed [calls_jmi_in propose tk-ms1 $PEER]
            c.conn feed [calls_jmi_in retract tk-ms1 $PEER]
            c.conn feed [calls_jmi_in propose tk-ms2 $PEER]
            after 120 {set ::rang 1}; vwait ::rang
            calls_accepted tk-ms3 $PEER
            c.conn feed [calls_jmi_in propose tk-ms4 other@example.com/x]
            c.calls reject -sid tk-ms3
            c.conn feed [calls_jmi_in propose tk-ms5 $PEER]
            c.calls reject -sid tk-ms5
            set ::missed
        } finally { set ::tacky_calls::RING_TIMEOUT_MS 60000 }
    } -result {{-sid tk-ms1 -from peer@example.com -video 0 -reason retracted ts=1} {-sid tk-ms2 -from peer@example.com -video 0 -reason timeout ts=1} {-sid tk-ms4 -from other@example.com -video 0 -reason busy ts=1}}

test calls-missed-through-a-proxy-goes-on-the-bus {a ring refused because the account goes through a proxy is a calls:<Missed> on the bus, reason proxy} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} {
            lappend ::missed [dict remove $args -timestamp]
        }}}
        c configure -proxy {host 127.0.0.1 port 9050 username {} password {}}
        c.conn feed [calls_jmi_in propose tk-mp1 $PEER]
        list $::missed [calls_state]
    } -result {{{-sid tk-mp1 -from peer@example.com -video 0 -reason proxy}} {}}

test calls-peer-reject-reasons {the peer turning our propose down says why: busy is its own outcome, timeout nobody's answer} \
    {*}$calls_env -body {
        set out {}
        foreach reason {"" busy timeout decline} {
            set sid [c.calls start -to peer@example.com]
            c.conn feed [calls_jmi_in reject $sid $::PEER $reason]
            lappend out [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] \
                [calls_logged_reason peer@example.com $sid]
        }
        set out
    } -result {declined {} busy busy unanswered timeout declined {}}

test calls-peer-busy-is-its-own-outcome {a callee in another call turns our propose away with <busy/>: <Ended> outcome busy, and the chat's row reads busy, not declined} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in reject $sid $::PEER busy]
        list [lindex [calls_events] end] [calls_logged peer@example.com] [calls_state]
    } -match glob -result {{<Ended> -sid tk-* -outcome busy -direction out -duration_ms 0 -video 0} {{busy out 0 0 tk-*}} {}}

# What is written about call $sid: ACTION:WHY of the message or the iq, and to
# whom.
proc calls_words {sid {written ""}} {
    set out {}
    if {$written eq ""} { set written [c.conn get_written] }
    foreach w $written {
        foreach node [dict get $w children] {
            if {[xsearch $node -get @id] ne $sid && [xsearch $node -get @sid] ne $sid} continue
            set what [dict get $node tag]
            if {$what eq "jingle"} { set what [xsearch $node -get @action] }
            lappend out $what:[lindex [xsearch $node reason * -get tag] 0] [xsearch $w -get @to]
        }
    }
    return $out
}

test calls-answered-call-with-no-session-fails {a call we answered whose session-initiate never comes fails after the setup timeout, instead of staying proceeded} \
    {*}$calls_env -body {
        set ::tacky_calls::SETUP_TIMEOUT_MS 40
        try {
            calls_accepted tk-setup1 $PEER
            set before [dict get [calls_state] tk-setup1 state]
            after 120 {set ::rang 1}; vwait ::rang
            set term [calls_words tk-setup1]
            list $before [calls_logged peer@example.com] $term \
                [dict exists [calls_state] tk-setup1]
        } finally { set ::tacky_calls::SETUP_TIMEOUT_MS 60000 }
    } -result {proceeded {{failed in 0 0 tk-setup1}} {reject:timeout peer@example.com/phone finish:connectivity-error peer@example.com/phone} 0}

test calls-taken-and-given-back-before-the-session {a call of theirs taken here and hung up, turned away or closed before their session-initiate came: there is no session to terminate, so the calling device is told <reject/>, which Conversations and Dino end on, and <finish/>, which Monal does; so too when no session comes in time} \
    {*}$calls_env -body {
        lmap how {hangup reject busy closing late} {
            set sid tk-back-$how
            calls_accepted $sid $::PEER
            c.conn clear
            switch -- $how {
                hangup  { c.calls hangup -sid $sid }
                reject  { c.calls reject -sid $sid }
                busy    { c.calls reject -sid $sid -reason busy }
                closing { c.calls EndAll }
                late    { c.calls OnSetupTimeout $sid }
            }
            set row [lsearch -inline [calls_logged peer@example.com] "* $sid"]
            list $how [calls_words $sid] [lindex $row 0]
        }
    } -result [lmap {how reject finish row} {
        hangup decline success declined  reject decline success declined  busy busy success declined
        closing decline success declined  late timeout connectivity-error failed
    } { list $how [list reject:$reject $::PEER finish:$finish $::PEER] $row }]

test calls-callee-gives-the-call-back {our call, taken and given back before the callee had our session-initiate: its <reject/> ends it, as declined or busy, or as failed where it waited for the session in vain; another device's does not, nor one after the session was accepted} \
    {*}$calls_env -body {
        set out {}
        foreach {why from} {decline /phone busy /phone timeout /phone decline /tablet} {
            set sid [c.calls start -to peer@example.com]
            c.conn feed [calls_jmi_in proceed $sid peer@example.com/phone]
            c.conn feed [calls_jmi_in reject $sid peer@example.com$from $why]
            set left [dict exists [calls_state] $sid]
            if {$left} { c.calls hangup -sid $sid }
            lappend out [list $why $from $left [lindex [lsearch -inline [calls_logged peer@example.com] "* $sid"] 0]]
        }
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in proceed $sid peer@example.com/phone]
        foreach v [c.calls.record info vars] { if {[string match *::Calls $v]} { dict set $v $sid accepted 1 } }
        c.conn feed [calls_jmi_in reject $sid peer@example.com/phone decline]
        lappend out [dict exists [calls_state] $sid]
    } -result {{decline /phone 0 declined} {busy /phone 0 busy} {timeout /phone 0 failed} {decline /tablet 1 unanswered} 1}

# Both of our devices answered one call: the caller takes one (the review's
# C-L7, 2026-11-07); the other is answered elsewhere, not missed nor failed.
test calls-both-devices-proceed-the-retracted-one-is-other-device \
    {a call we proceeded on after which another device of ours proceeded too ends as other_device on the caller's retract, not as a missed call} \
    {*}$calls_env -body {
        calls_accepted tk-two1 $PEER
        c.conn feed [calls_carbon sent [calls_jmi_out proceed tk-two1 user@test.example.com/desktop $::PEER]]
        set still [dict get [calls_state] tk-two1 state]
        c.conn feed [calls_jmi_in retract tk-two1 $::PEER]
        list $still [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] \
            [calls_logged peer@example.com]
    } -result {proceeded other_device {{other_device in 0 0 tk-two1}}}

test calls-both-devices-proceed-the-untaken-one-is-not-failed \
    {with a caller that leaves the second proceed unanswered, the device not taken ends as other_device at the setup timeout, with no session-terminate} \
    {*}$calls_env -body {
        set ::tacky_calls::SETUP_TIMEOUT_MS 40
        try {
            calls_accepted tk-two2 $PEER
            c.conn feed [calls_carbon sent [calls_jmi_out proceed tk-two2 user@test.example.com/desktop $::PEER]]
            c.conn clear
            after 120 {set ::rang 1}; vwait ::rang
            set term [lmap w [c.conn get_written] { xsearch $w jingle -get @action }]
            list [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] \
                [string trim [join $term]] [calls_logged peer@example.com]
        } finally { set ::tacky_calls::SETUP_TIMEOUT_MS 60000 }
    } -result {other_device {} {{other_device in 0 0 tk-two2}}}

test calls-answered-call-hung-up-is-not-failed-later {a call hung up before the setup timeout hears nothing more from it} \
    {*}$calls_env -body {
        set ::tacky_calls::SETUP_TIMEOUT_MS 40
        try {
            calls_accepted tk-setup2 $PEER
            c.calls hangup -sid tk-setup2
            after 120 {set ::rang 1}; vwait ::rang
            llength [lsearch -all -index 1 $::_emitted <Failed>]
        } finally { set ::tacky_calls::SETUP_TIMEOUT_MS 60000 }
    } -result 0

test calls-destroyed-module-leaves-no-timer-behind {a call ringing when the module is destroyed does not fire its ring timer into a command that is gone} \
    {*}$calls_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 40
        set saved [interp bgerror {}]
        set ::calls_bg {}
        interp bgerror {} [list apply {{msg opts} { lappend ::calls_bg $msg }}]
        try {
            c.conn feed [calls_jmi_in propose tk-gone1 $PEER]
            c.calls destroy
            after 120 {set ::rang 1}; vwait ::rang
            set ::calls_bg
        } finally {
            interp bgerror {} $saved
            set ::tacky_calls::RING_TIMEOUT_MS 60000
        }
    } -result {}

test calls-outgoing-times-out-as-unanswered {our propose nobody answers is retracted and logged unanswered} \
    {*}$calls_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 40
        try {
            set sid [c.calls start -to peer@example.com]
            c.conn clear
            after 120 {set ::rang 1}; vwait ::rang
            list [calls_logged peer@example.com] [calls_jmi_sent [calls_last_written]]
        } finally { set ::tacky_calls::RING_TIMEOUT_MS 60000 }
    } -match glob -result {{{unanswered out 0 0 tk-*}} {retract tk-*}}

test calls-logged-row-is-not-unread {a logged call is neither a message nor unread} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-log7 $PEER]
        c.conn feed [calls_jmi_in retract tk-log7 $PEER]
        set row [lindex [dict get [c message messagestore get latest peer@example.com] messages] 0]
        list [dict get $row is_outgoing] [dict exists $row body] \
            [dict get [c message messagestore unreadTally peer@example.com] unread]
    } -result {0 0 0}


test calls-logged-row-is-told {a logged call is told as the chat's <New> and <Tail>, in a room's chat for a room} \
    {*}$calls_env -body {
        lmap chat {peer@example.com room@muc.example.com?join} {
            set ::_emitted {}
            c message log_call -chat $chat -call {state ended direction out duration_ms 5000 video 0 sid s1 reason ""}
            lmap e $::_emitted {
                if {[lindex $e 0] ne "message"} continue
                list [lindex $e 1] [dict get [lrange $e 2 end] -jid]
            }
        }
    } -result {{{<New> peer@example.com} {<Tail> peer@example.com}} {{<New> room@muc.example.com?join} {<Tail> room@muc.example.com?join}}}


test calls-a-notice-row-is-told {the notice of an OMEMO 0.3 session is told as the chat's <New> and <Tail>} \
    {*}$calls_env -body {
        set ::_emitted {}
        c bus publish omemo:<LegacySession> -chat peer@example.com -jid peer@example.com -device 7 -direction in
        lmap e $::_emitted {
            if {[lindex $e 0] ne "message"} continue
            list [lindex $e 1] [dict get [lrange $e 2 end] -jid]
        }
    } -result {{<New> peer@example.com} {<Tail> peer@example.com}}


# -- History --

test calls-history-lists-logged-calls-newest-first {history is the logged calls across chats, newest first, as call rows} \
    {*}$calls_env -body {
        c message log_call -chat peer@example.com -call {state ended direction out duration_ms 5000 video 0 sid s1 reason ""}
        after 2 {set ::_tick 1}; vwait ::_tick
        c message log_call -chat other@example.com -call {state missed direction in duration_ms 0 video 1 sid s2 reason ""}
        set rows [c.calls history]
        list [llength $rows] \
            [lmap r $rows { list [dict get $r chat_jid] [dict get $r content type] [dict get $r content state] }] \
            [dict get [lindex $rows 0] content video]
    } -result {2 {{other@example.com call missed} {peer@example.com call ended}} 1}

test calls-history-pages-back {-limit and -before page through the log} \
    {*}$calls_env -body {
        foreach n {1 2 3} {
            c message log_call -chat peer@example.com -call [list state ended direction out duration_ms $n video 0 sid s$n reason ""]
            after 2 {set ::_tick 1}; vwait ::_tick
        }
        set first [c.calls history -limit 1]
        set rest [c.calls history -before [dict get [lindex $first 0] timestamp]]
        list [llength $first] [dict get [lindex $first 0] content duration_ms] \
            [lmap r $rest { dict get $r content duration_ms }]
    } -result {1 3 {2 1}}

test calls-history-hide-leaves-the-row-out-and-tops-the-page-up {a hidden call is gone from history, the page still fills from further back, and the chat keeps its row} \
    {*}$calls_env -body {
        foreach n {1 2 3} {
            c message log_call -chat peer@example.com -call [list state ended direction out duration_ms $n video 0 sid s$n reason ""]
            after 2 {set ::_tick 1}; vwait ::_tick
        }
        set newest [lindex [c.calls history -limit 1] 0]
        c.calls hide -chat peer@example.com -id [row_id_of c peer@example.com [dict get $newest timestamp]]
        set page [c.calls history -limit 2]
        set chat [dict get [c message messagestore get latest peer@example.com] messages]
        list [lmap r $page { dict get $r content duration_ms }] [llength $chat]
    } -result {{2 1} 3}

test calls-history-empty {no calls logged is an empty list, not an error} \
    {*}$calls_env -body {
        c.calls history
    } -result {}

# -- What we advertise --

test calls-features-follow-the-backend {calls claim RTP, audio, JMI, DTLS, ICE and the SDP mappings (rtcp-fb, rtp-hdrext, RFC 5576, RFC 5888) only on a backend that carries a call, and video only with video} \
    -body {
        list [calls_features {audioCalls 0 videoCalls 0 dataChannel 0}] \
            [calls_features {audioCalls 0 videoCalls 0 dataChannel 1}] \
            [calls_features {audioCalls 1 videoCalls 0 dataChannel 1}] \
            [lsort [calls_features {audioCalls 1 videoCalls 1 dataChannel 0}]]
    } -result {urn:xmpp:jingle:1 {urn:xmpp:jingle:1 urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:transports:ice-udp:1 urn:ietf:rfc:5888} {urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio urn:xmpp:jingle-message:0 urn:xmpp:jingle:apps:rtp:rtcp-fb:0 urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 urn:ietf:rfc:5576 urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:transports:ice-udp:1 urn:ietf:rfc:5888} {urn:ietf:rfc:5576 urn:ietf:rfc:5888 urn:xmpp:jingle-message:0 urn:xmpp:jingle:1 urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio urn:xmpp:jingle:apps:rtp:rtcp-fb:0 urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 urn:xmpp:jingle:apps:rtp:video urn:xmpp:jingle:transports:ice-udp:1}}

# A build without the binding has no datachannel backend at all (`Compiled`
# 0, test_media_backend.tcl), so there is no backend claiming no call to
# test here; calls-features-follow-the-backend above is what calls does with
# capabilities that carry none.

# -- The client going (tacky_client shutdown) ---------------------------------

test calls-shutdown-retracts-proposed {a call still ringing the peer is retracted before the link closes, and logged unanswered} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c shutdown "account disabled"
        set sent [lmap w [c.conn get_written_before_close] {calls_jmi_sent $w}]
        string map [list $sid SID] [list $sent [lindex [calls_events] end] [calls_state] \
            [calls_logged peer@example.com]]
    } -result {{{retract SID}} {<Ended> -sid SID -outcome unanswered -direction out -duration_ms 0 -video 0} {} {{unanswered out 0 0 SID}}}

test calls-shutdown-declines-ringing {a call ringing at us is declined before the link closes} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-sh1 $::PEER]
        c.conn clear
        c shutdown "account disabled"
        set sent [lmap w [c.conn get_written_before_close] {calls_jmi_sent $w}]
        list $sent [lindex [calls_events] end] [calls_state]
    } -result {{{reject tk-sh1}} {<Ended> -sid tk-sh1 -outcome declined -direction in -duration_ms 0 -video 0} {}}

foreach {name session told} {
    answered 1 {session-terminate:gone}
    answered-with-no-session-yet 0 {reject:decline finish:success}
} {
    test calls-shutdown-terminates-$name {a call we answered is ended at the peer before the link closes: its session with <gone/>, and one whose session has not come given back} \
        {*}$calls_env -body [string map [list @SESSION@ $session] {
            calls_accepted tk-sh2 $::PEER
            if {@SESSION@} {
                foreach v [c.calls.record info vars] {
                    if {[string match *::Calls $v]} { dict set $v tk-sh2 jingle 1; dict set $v tk-sh2 state new }
                }
            }
            c shutdown "account disabled"
            set words [lmap {what to} [calls_words tk-sh2 [c.conn get_written_before_close]] { set what }]
            list [lrange $words 0 [expr {@SESSION@ ? 0 : "end"}]] [calls_state] [lindex [calls_events] end] \
                [calls_logged peer@example.com]
        }] -result [list $told {} {<Ended> -sid tk-sh2 -outcome declined -direction in -duration_ms 0 -video 0} {{declined in 0 0 tk-sh2}}]
}

test calls-shutdown-once {shutdown is idempotent, and the destructor's own run finds nothing left to end} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-sh3 $::PEER]
        c.conn clear
        c shutdown "account disabled"
        c shutdown "account disabled"
        llength [c.conn get_written]
    } -result 1

# -- A call answered on another device while this one was off the stream --
#
# The user, 2026-11-18 (and a tester the day before): "when I'm called, it
# rings on all my devices, and when I accepted the call on the PC, the
# phone kept ringing for quite a long time". A phone that was not on the
# stream when the propose came (its app killed, a session not resumed) was
# rung by the push alone; the archive is what says what became of the call
# (calls ObserveArchive).

# A <result/> of our archive holding $inner, stamped $ageS seconds ago.
proc calls_archived {inner ageS {id ""}} {
    if {$id eq ""} { set id ar[incr ::calls_arc] }
    set stamp [clock format [expr {[clock seconds] - $ageS}] \
        -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $inner
        }
    }
}

proc calls_propose_to_bare {sid from} {
    set m [calls_jmi_in propose $sid $from]
    dict set m attrs to user@test.example.com
    return $m
}

# A call that rings as its stream is replaced (a phone changing networks).
proc calls_ring_over {sid} {
    c.conn feed [calls_jmi_in propose $sid $::PEER]
    c.conn fire_ready 0
    c.conn clear
}
proc calls_told {} {
    lmap e [calls_events] { list [lindex $e 0] [dict getdef [lrange $e 1 end] -outcome ""] }
}

test calls-a-ring-over-a-new-stream-is-one-ring {its propose from the archive, handed over again, or both, rings nothing new; turned down it is over, with one row} \
    {*}$calls_env -body {
        calls_ring_over tk-ov1
        set page [list [calls_archived [calls_propose_to_bare tk-ov1 $::PEER] 3]]
        c.calls ObserveArchive $page
        c.conn feed [calls_jmi_in propose tk-ov1 $::PEER]
        c.calls ObserveArchive $page
        set out [list [calls_told] [dict get [calls_state] tk-ov1 state]]
        c.calls reject -sid tk-ov1
        set sent [calls_jmi_sent [calls_last_written]]
        c.calls ObserveArchive $page
        c.conn feed [calls_jmi_in propose tk-ov1 $::PEER]
        lappend out $sent [calls_told] [calls_logged peer@example.com]
    } -result {{{<Incoming> {}}} ringing {reject tk-ov1} {{<Incoming> {}} {<Ended> declined}} {{declined in 0 0 tk-ov1}}}

test calls-a-ring-over-a-new-stream-is-answered-from-it {accepted on the new stream, under the resource it has: the <proceed/> goes there, and the caller's session-initiate is taken} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-ov2 $::PEER]
        c.conn configure -bound-jid user@test.example.com/other
        c.conn fire_ready 0
        c.conn clear
        c.calls accept -sid tk-ov2
        set sent [list [calls_jmi_sent [calls_last_written]] [xsearch [calls_last_written] -get @to]]
        c.conn feed [j iq -type set -from $::PEER -to user@test.example.com/other -id ov2 {
            j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid tk-ov2 {
                j content -creator initiator -name audio {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                    }
                }
            }
        }]
        set answer ""
        foreach w [c.conn get_written] { if {[xsearch $w -get @id] eq "ov2"} { set answer [xsearch $w -get @type] } }
        list $sent $answer [calls_told]
    } -result {{{proceed tk-ov2} peer@example.com/phone} result {{<Incoming> {}}}}

test calls-a-ring-over-a-new-stream-ends-once {the caller's retract or our other device's proceed or reject, live or from the archive, and the archive's finish: ended once by that word, <Missed> told once and only for the retract, one row each; a stranger's retract ends nothing} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -sid] }}}
        set other user@test.example.com/other
        set out {}
        foreach {way end who} [list live retract $::PEER live proceed $other live reject $other \
                archive retract $::PEER archive proceed $other archive reject $other archive finish $::PEER] {
            set sid $way-$end
            calls_ring_over $sid
            set n [llength [calls_told]]
            c.conn feed [calls_jmi_in retract $sid mallory@evil.example/x]
            set word [j message -from $who -to [if {$who eq $::PEER} {string cat user@test.example.com} else {string cat $::PEER}] -type chat {
                j $end -ns urn:xmpp:jingle-message:0 -id $sid
            }]
            set page [list [calls_archived [calls_propose_to_bare $sid $::PEER] 3] [calls_archived $word 1]]
            if {$way eq "live"} { c.calls OnMessage $word }
            c.calls ObserveArchive $page
            c.calls ObserveArchive $page
            lappend out [lrange [calls_told] $n end] [dict exists [calls_state] $sid]
        }
        list $out $::missed [lsort [lmap r [calls_logged peer@example.com] { list [lindex $r end] [lindex $r 0] }]]
    } -result {{{{<Ended> missed}} 0 {{<Ended> other_device}} 0 {{<Ended> declined}} 0 {{<Ended> missed}} 0 {{<Ended> other_device}} 0 {{<Ended> declined}} 0 {{<Ended> other_device}} 0} {live-retract archive-retract} {{archive-finish other_device} {archive-proceed other_device} {archive-reject declined} {archive-retract missed} {live-proceed other_device} {live-reject declined} {live-retract missed}}}

test calls-a-ring-over-a-new-stream-runs-out-at-its-time {nothing comes after it: missed when the ring that began on the old stream is over, not a ring later, told and filed once} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed [dict get $args -reason] }}}
        set ::tacky_calls::RING_TIMEOUT_MS 200
        try {
            c.conn feed [calls_jmi_in propose tk-ov3 $::PEER]
            after 120 {set ::rang 1}; vwait ::rang
            c.conn fire_ready 0
            set early $::missed
            after 140 {set ::rang 1}; vwait ::rang
        } finally { set ::tacky_calls::RING_TIMEOUT_MS "" }
        list $early $::missed [calls_told] [calls_logged peer@example.com]
    } -result {{} timeout {{<Incoming> {}} {<Ended> missed}} {{missed in 0 0 tk-ov3}}}

test calls-an-answer-nobody-takes-fails-at-once {our <proceed/> comes back as an error: the call failed, saying why, not a minute later; an error from anyone else, or once the session came, ends nothing} \
    {*}$calls_env -body {
        calls_ring_over tk-ov4
        c.calls accept -sid tk-ov4
        set bounce [list apply {{from} {
            set m [calls_jmi_in proceed tk-ov4 $from]
            dict set m attrs type error
            dict lappend m children [j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
            return $m
        }}]
        c.conn feed [{*}$bounce mallory@evil.example/x]
        set still [dict exists [calls_state] tk-ov4]
        c.conn feed [{*}$bounce $::PEER]
        list $still [calls_state] [dict get [lrange [lindex [calls_events] end] 1 end] -reason] [calls_logged peer@example.com]
    } -result {1 {} {the caller could not be answered (service-unavailable)} {{failed in 0 0 tk-ov4}}}

# $msg back from $from as the error it met, what it carried in it.
proc calls_returned {msg from {cond service-unavailable}} {
    dict set msg attrs type error
    dict set msg attrs from $from
    dict set msg attrs to user@test.example.com/res
    dict lappend msg children [j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
    return $msg
}

test calls-our-propose-returned-is-no-call {our <propose/> comes back as an error with its payload: the call failed, saying why, once; nothing rings here and nothing goes out; one from a device of the contact's or from anyone else ends nothing} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        set propose [calls_last_written]
        c.conn clear
        foreach from [list $::PEER mallory@evil.example] { c.conn feed [calls_returned $propose $from] }
        set still [dict get [calls_state] $sid state]
        foreach - {1 2} { c.conn feed [calls_returned $propose peer@example.com item-not-found] }
        list $still [calls_state] [lmap w [c.conn get_written] { if {[calls_jmi_sent $w] eq ""} continue; calls_jmi_sent $w }] \
            [calls_told] [dict get [lrange [lindex [calls_events] end] 1 end] -reason] \
            [string map [list $sid SID] [calls_logged peer@example.com]]
    } -result {proposed {} {} {{<Outgoing> {}} {<Failed> failed}} {the call could not be placed (item-not-found)} {{failed out 0 0 SID}}}

test calls-a-returned-word-starts-and-ends-nothing {any JMI message back as an error, for a call that rings here, one we placed or one nobody has: no ring, no end, no answer, no row, live or in the archive} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-ret1 $::PEER]
        set out {}
        foreach action {propose proceed accept ringing reject retract finish} {
            foreach sid [list tk-ret1 tk-none-$action] {
                foreach from [list $::PEER peer@example.com user@test.example.com/other] {
                    set m [calls_returned [calls_jmi_in $action $sid $from] $from]
                    c.conn feed $m
                    c.calls ObserveArchive [list [calls_archived $m 2]]
                }
            }
        }
        list [calls_told] [dict keys [calls_state]] [dict get [calls_state] tk-ret1 state] [calls_logged peer@example.com]
    } -result {{{<Incoming> {}}} tk-ret1 ringing {}}

test calls-our-propose-is-taken-back-on-a-new-stream {a call we were placing as the stream was replaced ends here, and the peer's devices are told to stop ringing} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn clear
        c.conn fire_ready 0
        set sent {}
        foreach w [c.conn get_written] {
            if {[calls_jmi_sent $w] ne ""} { lappend sent [calls_jmi_sent $w] [xsearch $w -get @to] }
        }
        string map [list $sid SID] [list $sent [calls_state] [lindex [calls_events] end]]
    } -result {{{retract SID} peer@example.com} {} {<Ended> -sid SID -outcome failed -direction out -duration_ms 0 -video 0}}

test calls-hangup-of-a-ringing-call-rejects {hangup of a call that rings here is our <reject/>, whatever its reason: there is no session to terminate, and our other devices stop ringing by it} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-hr1 $::PEER]
        c.conn clear
        c.calls hangup -sid tk-hr1
        list [lmap w [c.conn get_written] { list [dict get $w tag] [calls_jmi_sent $w] [xsearch $w reject reason * -get tag] }] \
            [dict get [lrange [lindex [calls_events] end] 1 end] -outcome] [calls_logged peer@example.com]
    } -result {{{message {reject tk-hr1} decline}} declined {{declined in 0 0 tk-hr1}}}

test calls-a-finished-call-s-propose-again-does-not-ring {a propose for a call this device already finished (resent from a stream's queue) rings nothing and sends nothing} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-st9 $::PEER]
        c.calls reject -sid tk-st9
        set before [llength [calls_events]]
        c.conn clear
        c.conn feed [calls_jmi_in propose tk-st9 $::PEER]
        list [dict exists [calls_state] tk-st9] [lrange [calls_events] $before end] \
            [llength [c.conn get_written]]
    } -result {0 {} 0}

# A server with an archive and an offline store (Openfire) brings a call
# missed while away twice at the sign-in: by the archive's page and live, its
# two stamps a few ms apart. $order is which comes first, $end the message
# that ended the call: the caller's retract, or the proceed or reject of
# another device of ours, which the archive alone has.
proc calls_twice {sid order end age {at {}}} {
    if {$at eq {}} { set at [expr {[clock milliseconds] - $age * 1000}] }
    set stamp [list apply {{ms} {
        return [clock format [expr {$ms / 1000}] -format %Y-%m-%dT%H:%M:%S -gmt 1][format .%03dZ [expr {$ms % 1000}]]
    }}]
    set propose [calls_propose_to_bare $sid $::PEER]
    set last [if {$end eq "retract"} {calls_jmi_in retract $sid $::PEER} else {
        j message -from user@test.example.com/other -to $::PEER -type chat { j $end -ns urn:xmpp:jingle-message:0 -id $sid }
    }]
    foreach way $order {
        if {$way eq "archive"} {
            c.calls ObserveArchive [lmap m [list $propose $last] ms {0 2000} {
                j result -ns urn:xmpp:mam:2 -id a-$sid-$ms { j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [{*}$stamp [expr {$at + $ms}]]
                    j #as-is $m
                } }
            }]
        } else {
            foreach m [list $propose $last] ms {0 2000} {
                if {$ms && $end ne "retract"} continue
                dict lappend m children [j delay -ns urn:xmpp:delay -from test.example.com -stamp [{*}$stamp [expr {$at + $ms - 3}]]]
                c.conn feed $m
            }
        }
        after 100 {set ::calls_twice_t 1}
        vwait ::calls_twice_t
    }
}
proc calls_rows_of {sids} {
    lmap sid $sids {
        lmap m [dict get [c message messagestore get latest peer@example.com] messages] {
            set k [dict getdef $m content {}]
            if {[dict getdef $k sid ""] ne $sid} continue
            dict get $k state
        }
    }
}
test calls-missed-by-the-archive-and-the-offline-store-is-one-row {a call missed while away, read in the archive and then handed over by the offline store, or the other way round: one row each, no ring; two calls 5 ms apart stay two} \
    {*}$calls_env -body {
        calls_twice tk-tw1 {archive live} retract 600
        calls_twice tk-tw2 {live archive} retract 500
        # Two of one caller, by the archive both and then live both.
        set at [expr {[clock milliseconds] - 400000}]
        foreach way {archive live} {
            foreach {sid ms} {tk-tw3 0 tk-tw4 5} { calls_twice $sid $way retract 0 [expr {$at + $ms}] }
        }
        list [calls_rows_of {tk-tw1 tk-tw2 tk-tw3 tk-tw4}] [llength [lsearch -all -index 0 [calls_events] <Incoming>]]
    } -result {{missed missed missed missed} 0}
test calls-ended-on-another-device-and-again-from-the-offline-store-is-one-row {a call another device of ours took, or turned away, while this one was off: its row from the archive stays the one and as it was when the offline store hands the propose over} \
    {*}$calls_env -body {
        calls_twice tk-tw5 {archive live} proceed 600
        calls_twice tk-tw6 {archive live} reject 500
        list [calls_rows_of {tk-tw5 tk-tw6}] [llength [lsearch -all -index 0 [calls_events] <Incoming>]]
    } -result {{other_device declined} 0}
# Young enough to ring: the archive has said it is over (Settled).
test calls-just-missed-by-the-archive-and-the-offline-store-is-one-row {the same with a call given up seconds ago: one row, no ring after the archive's word} \
    {*}$calls_env -body {
        calls_twice tk-tw7 {archive live} retract 10
        list [calls_rows_of {tk-tw7}] [llength [lsearch -all -index 0 [calls_events] <Incoming>]]
    } -result {missed 0}

test calls-archive-a-call-taken-by-another-device-ends-without-ringing {the archive's propose and our other device's proceed end the call here as other_device at once: no <Incoming>, no <ringing/>, a row} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar1 $::PEER] 8] \
            [calls_archived [calls_jmi_out proceed tk-ar1 user@test.example.com/desktop $::PEER] 5]]
        list [calls_events] [llength [c.conn get_written]] [dict exists [calls_state] tk-ar1] \
            [calls_logged peer@example.com]
    } -result {{{<Ended> -sid tk-ar1 -outcome other_device -direction in -duration_ms 0 -video 0}} 0 0 {{other_device in 0 0 tk-ar1}}}

test calls-archive-the-end-in-an-earlier-page-than-the-propose {a newest-first walk reads our other device's reject before the propose: the call still ends, declined elsewhere, never rings} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out reject tk-ar2 user@test.example.com/desktop $::PEER] 3]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar2 $::PEER] 9]]
        list [calls_events] [llength [c.conn get_written]] [calls_logged_reason peer@example.com tk-ar2]
    } -result {{{<Ended> -sid tk-ar2 -outcome declined -direction in -duration_ms 0 -video 0}} 0 other_device}

test calls-archive-a-call-the-caller-took-back-is-missed {the archive's propose and the caller's retract to our bare JID: missed at once, on the bus as calls:<Missed>, never rung} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} {
            lappend ::missed [dict get $args -sid] [dict get $args -reason]
        }}}
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar3 $::PEER] 20] \
            [calls_archived [calls_propose_to_bare tk-ar3 $::PEER] 20 dup] \
            [calls_archived [dict replace [calls_jmi_in retract tk-ar3 $::PEER] attrs \
                [dict create from $::PEER to user@test.example.com type chat]] 2]]
        list [calls_events] $::missed
    } -result {{{<Ended> -sid tk-ar3 -outcome missed -direction in -duration_ms 0 -video 0}} {tk-ar3 retracted}}

test calls-archive-a-retract-to-another-device-is-not-ours {the caller's retract to our other device's full JID (it proceeded late) says nothing of the call here: it rings} \
    {*}$calls_env -body {
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar4 $::PEER] 4] \
            [calls_archived [calls_jmi_out retract tk-ar4 $::PEER user@test.example.com/desktop] 2]]
        list [lindex [calls_events] end 0] [dict get [calls_state] tk-ar4 state]
    } -result {<Incoming> ringing}

test calls-archive-a-stranger-s-retract-or-finish-ends-nothing {a retract or finish in the archive from someone other than the caller says nothing of the call: it rings, and the caller's own retract after it still ends it (the audit of 2026-12-07, F2)} \
    {*}$calls_env -body {
        set other mallory@example.net/x
        c.calls ObserveArchive [list \
            [calls_archived [dict replace [calls_jmi_in retract tk-ar9 $other] attrs \
                [dict create from $other to user@test.example.com type chat]] 3] \
            [calls_archived [dict replace [calls_jmi_in finish tk-ar9 $other] attrs \
                [dict create from $other to user@test.example.com type chat]] 3]]
        c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-ar9 $::PEER] 4]]
        set rang [list [lindex [calls_events] end 0] [dict get [calls_state] tk-ar9 state]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar10 $::PEER] 6] \
            [calls_archived [dict replace [calls_jmi_in retract tk-ar10 $other] attrs \
                [dict create from $other to user@test.example.com type chat]] 3] \
            [calls_archived [dict replace [calls_jmi_in retract tk-ar10 $::PEER] attrs \
                [dict create from $::PEER to user@test.example.com type chat]] 2]]
        list $rang [lindex [calls_events] end]
    } -result {{<Incoming> ringing} {<Ended> -sid tk-ar10 -outcome missed -direction in -duration_ms 0 -video 0}}

test calls-archive-a-call-still-ringing-rings-for-what-is-left {a propose the archive shows nothing ended rings as a live one (<ringing/>, <Incoming>), only for what is left of the caller's ring, and our other device's proceed then stops it} \
    {*}$calls_env -body {
        set ::tacky_calls::RING_TIMEOUT_MS 4000
        try {
            # This session's server time is in: the age is exact, and the
            # ring left is the caller's ring less it.
            tacky_server_time 0 c
            c.conn clear
            c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-ar5 $::PEER] 3]]
            set rang [list [calls_jmi_sent [calls_last_written]] [lindex [calls_events] end 0]]
            set left [expr {[lindex [tacky::clock after info [calls_timer tk-ar5 watch]] 0] ne ""}]
            # The timer's remaining time is not readable; the ring ends
            # within the second left, not after a fresh four.
            after 1500 {set ::waited 1}; vwait ::waited
            set ended [list [dict exists [calls_state] tk-ar5] [dict get [lrange [lindex [calls_events] end] 1 end] -outcome]]
            list $rang $left $ended
        } finally { set ::tacky_calls::RING_TIMEOUT_MS 60000 }
    } -result {{{ringing tk-ar5} <Incoming>} 1 {0 missed}}

test calls-archive-proceed-of-another-device-stops-a-ring-held-here {a call ringing here whose end comes from the archive (the live carbon lost) ends as other_device} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-ar6 $::PEER]
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out proceed tk-ar6 user@test.example.com/desktop $::PEER] 1]]
        list [dict exists [calls_state] tk-ar6] [lindex [calls_events] end]
    } -result {0 {<Ended> -sid tk-ar6 -outcome other_device -direction in -duration_ms 0 -video 0}}

test calls-archive-old-or-finished-proposes-ring-nothing {a propose older than a ring, our own propose, and one for a call finished here are history: nothing rings, nothing is sent} \
    {*}$calls_env -body {
        # This session's server time is in (no offset): the ring alone.
        tacky_server_time 0 c
        c.conn feed [calls_jmi_in propose tk-ar7 $::PEER]
        c.calls reject -sid tk-ar7
        set before [llength [calls_events]]
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ar8 $::PEER] 90] \
            [calls_archived [calls_jmi_out propose tk-ar9 user@test.example.com/desktop peer@example.com] 2] \
            [calls_archived [calls_propose_to_bare tk-ar7 $::PEER] 5]]
        list [lrange [calls_events] $before end] [llength [c.conn get_written]] [dict keys [calls_state]]
    } -result {{} 0 {}}

test calls-archive-propose-age-is-read-on-the-servers-clock {with the device's clock two minutes fast, the archive's propose stamped 125 s ago by our reading is five seconds old by the server's, and rings} \
    {*}$calls_env -body {
        tacky_server_time -120000 c
        c.conn clear
        c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-sk4 $::PEER] 125]]
        list [calls_jmi_sent [calls_last_written]] [dict get [calls_state] tk-sk4 state]
    } -result {{ringing tk-sk4} ringing}

test calls-archive-propose-forgives-the-skew-until-the-offset-is-in {with no server time answered this session, the archive's propose stamped 125 s ago by our (fast) reading rings, as one in the flush would} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-sk6 $::PEER] 125]]
        # Still ringing once the event loop has run: not rung out at once
        # for an age the skew may account for.
        after 50 {set ::calls_sk6 1}; vwait ::calls_sk6
        dict get [calls_state] tk-sk6 state
    } -result ringing

# The r14 review's M2: a calls module rebuilt (a call tier promoted full,
# an app restarted) has no Settled of its own, and the archive's propose
# with its end, read again, logged the call a second time.
test calls-archive-a-call-with-a-row-is-not-logged-again {a call the history already holds a row of (the call tier's ledger, a run before a restart): the archive's propose and our other device's proceed log no second row and end nothing} \
    {*}$calls_env -body {
        c message log_call -chat peer@example.com -call [dict create state declined \
            direction in duration_ms 0 video 0 sid tk-m2a reason ""]
        set before [llength [calls_events]]
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-m2a $::PEER] 8] \
            [calls_archived [calls_jmi_out proceed tk-m2a user@test.example.com/desktop $::PEER] 5]]
        list [lrange [calls_events] $before end] [llength [c.conn get_written]] \
            [dict exists [calls_state] tk-m2a] [calls_logged peer@example.com]
    } -result {{} 0 0 {{declined in 0 0 tk-m2a}}}

test calls-archive-our-own-device-s-end-is-not-another-device-s {the archive's reject from this device's own full JID (a decline here before a restart) is this device's: no "other device" row, no ring} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-m2b $::PEER] 8] \
            [calls_archived [calls_jmi_out reject tk-m2b user@test.example.com/res $::PEER] 5]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out proceed tk-m2c user@test.example.com/res $::PEER] 3]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-m2c $::PEER] 6]]
        list [calls_events] [llength [c.conn get_written]] [dict keys [calls_state]] \
            [calls_logged peer@example.com]
    } -result {{} 0 {} {}}

# The r14 review's L1: a forward walk's propose at the foot of one page,
# our other device's proceed at the head of the next.
test calls-archive-a-propose-at-a-page-s-foot-waits-for-the-next-page {a forward walk's page with more to come leaves its open propose unrung: the next page's proceed ends it as other_device, no <Incoming>, no <ringing/>} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-l1a $::PEER] 6]] 1
        set between [list [calls_events] [llength [c.conn get_written]] [dict exists [calls_state] tk-l1a]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out proceed tk-l1a user@test.example.com/desktop $::PEER] 5]]
        list $between [calls_events] [llength [c.conn get_written]] [calls_logged peer@example.com]
    } -result {{{} 0 0} {{<Ended> -sid tk-l1a -outcome other_device -direction in -duration_ms 0 -video 0}} 0 {{other_device in 0 0 tk-l1a}}}

test calls-archive-a-held-propose-rings-when-no-page-follows {a propose held for a next page that never comes rings after HELD_PROPOSE_MS, for what is left of the ring} \
    {*}$calls_env -body {
        set saved $::tacky_calls::HELD_PROPOSE_MS
        set ::tacky_calls::HELD_PROPOSE_MS 30
        try {
            tacky_server_time 0 c
            c.conn clear
            c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare tk-l1b $::PEER] 3]] 1
            set before [dict exists [calls_state] tk-l1b]
            after 100 {set ::calls_l1b 1}; vwait ::calls_l1b
            list $before [calls_jmi_sent [calls_last_written]] [lindex [calls_events] end 0] \
                [dict get [calls_state] tk-l1b state]
        } finally { set ::tacky_calls::HELD_PROPOSE_MS $saved }
    } -result {0 {ringing tk-l1b} <Incoming> ringing}

test calls-forward-walk-page-with-more-holds-its-proposes {the message module's forward walk tells calls a page has more to come; the last page does not} \
    {*}$calls_env -body {
        c message ArchivedCalls [dict create messages [list \
            [calls_archived [calls_propose_to_bare tk-l1c $::PEER] 6]]] 1
        set held [dict exists [calls_state] tk-l1c]
        c message ArchivedCalls [dict create messages {}] 0
        list $held [dict get [calls_state] tk-l1c state]
    } -result {0 ringing}

test calls-account-walk-page-reaches-the-calls {the message module's account walk hands each page to calls: a call answered elsewhere ends as other_device} \
    {*}$calls_env -body {
        c message ArchivedCalls [dict create messages [list \
            [calls_archived [calls_propose_to_bare tk-ar10 $::PEER] 6] \
            [calls_archived [calls_jmi_out accept tk-ar10 user@test.example.com/desktop user@test.example.com] 4]]]
        lindex [calls_events] end
    } -result {<Ended> -sid tk-ar10 -outcome other_device -direction in -duration_ms 0 -video 0}

# -- The account's calls on every device (ObserveSibling) --
# The user, 2026-11-24: "I don't see cancelled calls (and maybe completed
# ones too) on my other devices ... I call from the iPhone and the call is
# cancelled: never seen on the desktop." A call another device of ours
# made, took or turned away, live by its carbons or later from the
# archive, is a row here too.

set SIB user@test.example.com/desktop

test calls-sibling-outgoing-cancelled-is-logged {our other device's propose and its retract, carbon-copied: a cancelled outgoing row here, nothing rung or sent} \
    {*}$calls_env -body {
        c.conn clear
        c.conn feed [calls_carbon sent [calls_jmi_out propose tk-sb1 $::SIB peer@example.com]]
        c.conn feed [calls_carbon sent [calls_jmi_out retract tk-sb1 $::SIB peer@example.com]]
        list [calls_logged peer@example.com] [calls_events] [llength [c.conn get_written]]
    } -result {{{unanswered out 0 0 tk-sb1}} {} 0}

test calls-sibling-tie-break-ends-the-ring-with-no-row {our other device called the contact and rejected their crossing call: the ring here ends for the tie-break, not as declined elsewhere, and leaves no row; nor does the archive's or a carbon's of a call that never rang here} \
    {*}$calls_env -body {
        set sib user@test.example.com/desktop
        c.conn feed [calls_jmi_in propose tk-tb1 $::PEER]
        c.conn feed [calls_carbon sent [calls_with_tie_break \
            [dict replace [calls_jmi_in reject tk-tb1 $sib expired] attrs [dict create from $sib to $::PEER type chat]]]]
        set out [list [lindex [calls_events] end]]
        set reject [calls_with_tie_break \
            [dict replace [calls_jmi_in reject tk-tb2 $sib expired] attrs [dict create from $sib to $::PEER type chat]]]
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-tb2 $::PEER] 3620] [calls_archived $reject 3619]]
        # Their reject of our other device's call.
        c.conn feed [calls_carbon sent [calls_jmi_out propose tk-tb3 $sib peer@example.com]]
        c.conn feed [calls_carbon received [calls_with_tie_break \
            [dict replace [calls_jmi_in reject tk-tb3 $::PEER expired] attrs [dict create from $::PEER to $sib type chat]]]]
        # Within the last ring, the propose read from the archive after it.
        set reject [calls_with_tie_break \
            [dict replace [calls_jmi_in reject tk-tb4 $sib expired] attrs [dict create from $sib to $::PEER type chat]]]
        c.calls ObserveArchive [list [calls_archived $reject 5] [calls_archived [calls_propose_to_bare tk-tb4 $::PEER] 6]]
        lappend out [calls_logged peer@example.com]
    } -result {{<Ended> -sid tk-tb1 -outcome declined -direction in -duration_ms 0 -video 0 -reason tie-break} {}}

test calls-sibling-outgoing-answered-is-logged-with-its-length {our other device's call the peer took and both finished: an outgoing row with the span from the proceed to the finish, once} \
    {*}$calls_env -body {
        c.conn feed [calls_carbon sent [calls_jmi_out propose tk-sb2 $::SIB peer@example.com]]
        c.conn feed [calls_carbon received [calls_jmi_out proceed tk-sb2 $::PEER $::SIB]]
        after 30
        c.conn feed [calls_carbon sent [calls_jmi_out finish tk-sb2 $::SIB $::PEER]]
        c.conn feed [calls_carbon received [calls_jmi_out finish tk-sb2 $::PEER $::SIB]]
        set rows [calls_logged peer@example.com]
        list [llength $rows] [lindex $rows 0 0] [lindex $rows 0 1] [expr {[lindex $rows 0 2] >= 30}]
    } -result {1 ended out 1}

test calls-sibling-outgoing-declined-is-logged {the peer's reject of our other device's propose: a declined outgoing row} \
    {*}$calls_env -body {
        c.conn feed [calls_carbon sent [calls_jmi_out propose tk-sb3 $::SIB peer@example.com]]
        set m [calls_jmi_in reject tk-sb3 $::PEER busy]
        dict set m attrs to $::SIB
        c.conn feed [calls_carbon received $m]
        set m [lindex [dict get [c message messagestore get latest peer@example.com] messages] end]
        list [calls_logged peer@example.com] [dict get $m content reason]
    } -result {{{busy out 0 0 tk-sb3}} busy}

test calls-sibling-retract-to-a-late-resource-does-not-end-the-call {our other device's retract to a second resource of the peer that proceeded late is not the call's end} \
    {*}$calls_env -body {
        c.conn feed [calls_carbon sent [calls_jmi_out propose tk-sb4 $::SIB peer@example.com]]
        c.conn feed [calls_carbon received [calls_jmi_out proceed tk-sb4 $::PEER $::SIB]]
        c.conn feed [calls_carbon received [calls_jmi_out proceed tk-sb4 peer@example.com/laptop $::SIB]]
        c.conn feed [calls_carbon sent [calls_jmi_out retract tk-sb4 $::SIB peer@example.com/laptop]]
        set before [calls_logged peer@example.com]
        c.conn feed [calls_carbon sent [calls_jmi_out finish tk-sb4 $::SIB $::PEER]]
        list $before [lindex [calls_logged peer@example.com] 0 0]
    } -result {{} ended}

test calls-archive-an-old-outgoing-cancelled-call-is-logged {the archive's propose and retract of ours an hour old: a cancelled row stamped at the retract, nothing rung} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out propose tk-ah1 $::SIB peer@example.com] 3620] \
            [calls_archived [calls_jmi_out retract tk-ah1 $::SIB peer@example.com] 3600]]
        set m [lindex [dict get [c message messagestore get latest peer@example.com] messages] end]
        list [calls_logged peer@example.com] [calls_events] [llength [c.conn get_written]] \
            [expr {abs([clock seconds] - 3600 - [dict get $m timestamp] / 1000000) <= 2}]
    } -result {{{unanswered out 0 0 tk-ah1}} {} 0 1}

test calls-archive-an-old-missed-call-is-logged {an hour-old propose to us and its retract: a missed row, no ring, no calls:<Missed>} \
    {*}$calls_env -body {
        set ::missed {}
        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed $args }}}
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ah2 $::PEER] 3620] \
            [calls_archived [calls_jmi_out retract tk-ah2 $::PEER user@test.example.com] 3600]]
        list [calls_logged peer@example.com] [calls_events] $::missed
    } -result {{{missed in 0 0 tk-ah2}} {} {}}

test calls-archive-an-old-call-taken-by-another-device-is-logged {an hour-old propose our other device took: other_device} \
    {*}$calls_env -body {
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ah3 $::PEER] 3620] \
            [calls_archived [calls_jmi_out proceed tk-ah3 $::SIB $::PEER] 3610] \
            [calls_archived [calls_jmi_out finish tk-ah3 $::PEER $::SIB] 3500]]
        list [calls_logged peer@example.com] [calls_events]
    } -result {{{other_device in 0 0 tk-ah3}} {}}

test calls-archive-a-call-another-device-took-directly-is-logged {a call our other device took with no proceed (the caller started the session directly), read from the archive: other_device, whatever the finish's reason, also with the caller's retract to a third device before it} \
    {*}$calls_env -body {
        set third user@test.example.com/tablet
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-dt1 $::PEER] 3620] \
            [calls_archived [calls_jmi_out finish tk-dt1 $::PEER $::SIB] 3500] \
            [calls_archived [calls_propose_to_bare tk-dt2 $::PEER] 3420] \
            [calls_archived [calls_jmi_out retract tk-dt2 $::PEER $third] 3410] \
            [calls_archived [calls_jmi_out finish tk-dt2 $::PEER $::SIB] 3300] \
            [calls_archived [calls_propose_to_bare tk-dt3 $::PEER] 3220] \
            [calls_archived [dict replace [calls_jmi_in finish tk-dt3 $::PEER connectivity-error] \
                attrs [dict create from $::PEER to $::SIB type chat]] 3100]]
        list [calls_logged peer@example.com] [calls_logged_reason peer@example.com tk-dt3] [calls_events]
    } -result {{{other_device in 0 0 tk-dt1} {other_device in 0 0 tk-dt2} {other_device in 0 0 tk-dt3}} {} {}}

test calls-archive-an-old-call-declined-by-another-device-is-logged {an hour-old propose our other device declined: declined, reason other_device, nothing rung} \
    {*}$calls_env -body {
        c.conn clear
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ah6 $::PEER] 3620] \
            [calls_archived [calls_jmi_out reject tk-ah6 $::SIB $::PEER] 3615]]
        list [calls_logged peer@example.com] [calls_logged_reason peer@example.com tk-ah6] \
            [calls_events] [llength [c.conn get_written]]
    } -result {{{declined in 0 0 tk-ah6}} other_device {} 0}

test calls-sibling-live-decline-of-a-call-not-rung-here-is-logged {a call that never rang here (the propose before this session), our other device's reject carbon after the archive's propose: declined elsewhere} \
    {*}$calls_env -body {
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ah7 $::PEER] 3620]]
        c.conn feed [calls_carbon sent [calls_jmi_out reject tk-ah7 $::SIB $::PEER]]
        list [calls_logged peer@example.com] [calls_logged_reason peer@example.com tk-ah7] [calls_events]
    } -result {{{declined in 0 0 tk-ah7}} other_device {}}

test calls-archive-an-old-call-declined-here-is-logged {an hour-old propose this device declined (a run before a restart that left no row): declined} \
    {*}$calls_env -body {
        c.calls ObserveArchive [list \
            [calls_archived [calls_propose_to_bare tk-ah4 $::PEER] 3620] \
            [calls_archived [calls_jmi_out reject tk-ah4 user@test.example.com/res $::PEER] 3615]]
        calls_logged peer@example.com
    } -result {{declined in 0 0 tk-ah4}}

test calls-archive-an-old-answered-outgoing-call-newest-first {a newest-first walk: the finish's page before the propose's, an outgoing call answered for 100 s} \
    {*}$calls_env -body {
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out proceed tk-ah5 $::PEER $::SIB] 3600] \
            [calls_archived [calls_jmi_out finish tk-ah5 $::SIB $::PEER] 3500]]
        set before [calls_logged peer@example.com]
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out propose tk-ah5 $::SIB peer@example.com] 3610]]
        list $before [calls_logged peer@example.com]
    } -result {{} {{ended out 100000 0 tk-ah5}}}

test calls-archive-a-call-logged-here-is-not-logged-again {a call this device logged live, its JMI read again from the archive: one row} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.calls hangup -sid $sid
        c.calls ObserveArchive [list \
            [calls_archived [calls_jmi_out propose $sid user@test.example.com/res peer@example.com] 3] \
            [calls_archived [calls_jmi_out retract $sid user@test.example.com/res peer@example.com] 2]]
        llength [calls_logged peer@example.com]
    } -result 1

# -- Words that come at the wrong time --

test calls-a-retract-of-our-own-call-ends-nothing {the callee's <retract/> of the call we placed is no word of a callee's} \
    {*}$calls_env -body {
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in retract $sid $::PEER]
        dict get [calls_state] $sid state
    } -result proposed

test calls-a-finish-before-an-answer-ends-nothing {a <finish/> for a call still ringing, or still proposed, is not its end} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose tk-fin1 $::PEER]
        c.conn feed [calls_jmi_in finish tk-fin1 $::PEER success]
        set in [dict get [calls_state] tk-fin1 state]
        c.calls reject -sid tk-fin1
        set sid [c.calls start -to peer@example.com]
        c.conn feed [calls_jmi_in finish $sid $::PEER success]
        list $in [dict get [calls_state] $sid state]
    } -result {ringing proposed}

test calls-an-iq-with-no-jingle-is-malformed {a Jingle set whose payload is not a <jingle/> is bad-request} \
    {*}$calls_env -body {
        c.conn feed [j iq -type set -from $::PEER -to user@test.example.com/res -id nj1 { j other -ns urn:xmpp:jingle:1 }]
        calls_error_condition [calls_last_iq]
    } -result bad-request

test calls-archive-page-with-other-things-in-it {a page's results that are no call, a room's, unstamped, with no sid or no message at all are passed over, and the propose among them rings} \
    {*}$calls_env -body {
        set room [calls_archived [calls_propose_to_bare tk-odd1 $::PEER] 3]
        set room [string map {{type chat} {type groupchat}} $room]
        set bare [j result -ns urn:xmpp:mam:2 -id odd2]
        set empty [j result -ns urn:xmpp:mam:2 -id odd3 { j forwarded -ns urn:xmpp:forward:0 { j delay -ns urn:xmpp:delay -stamp 2026-01-01T00:00:00Z } }]
        set unstamped [j result -ns urn:xmpp:mam:2 -id odd4 { j forwarded -ns urn:xmpp:forward:0 { j #as-is [calls_propose_to_bare tk-odd4 $::PEER] } }]
        set nosid [calls_archived [string map {{id tk-odd5} {}} [calls_propose_to_bare tk-odd5 $::PEER]] 3]
        c.calls ObserveArchive [list $room $bare $empty $unstamped $nosid [calls_archived [calls_propose_to_bare tk-odd6 $::PEER] 3]]
        dict keys [calls_state]
    } -result tk-odd6

test calls-archived-end-of-a-siblings-call-that-rang-out {our other device's call the peer let ring out is unanswered, one it turned away busy is busy, by the archive} \
    {*}$calls_env -body {
        foreach {sid why} {tk-sb1 timeout tk-sb2 busy tk-sb3 decline} {
            set propose [j message -from user@test.example.com/other -to peer@example.com -type chat {
                j propose -ns urn:xmpp:jingle-message:0 -id $sid { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
            }]
            set end [calls_jmi_in reject $sid $::PEER $why]
            c.calls ObserveArchive [list [calls_archived $propose 700] [calls_archived $end 640]]
        }
        lsort [lmap r [calls_logged peer@example.com] { lrange $r 0 1 }]
    } -result {{busy out} {declined out} {unanswered out}}

test calls-archived-call-this-device-had-has-its-length {a call this very device took before a restart is ended, as long as from its proceed to the finish; one with a fault is failed} \
    {*}$calls_env -body {
        foreach {sid why} {tk-me1 success tk-me2 connectivity-error} {
            set proceed [j message -from user@test.example.com/res -to $::PEER -type chat { j proceed -ns urn:xmpp:jingle-message:0 -id $sid }]
            c.calls ObserveArchive [list [calls_archived [calls_propose_to_bare $sid $::PEER] 700] \
                [calls_archived $proceed 690] [calls_archived [calls_jmi_in finish $sid $::PEER $why] 630]]
        }
        lsort [lmap r [calls_logged peer@example.com] { list [lindex $r 0] [lindex $r 1] [expr {[lindex $r 2] / 1000}] }]
    } -result {{ended in 60} {failed in 60}}

test calls-archived-proposes-are-remembered-to-a-bound {of calls whose end has not been read the last OBSERVED_MAX are remembered: an end read later files a row for one of those, not for one before them} \
    {*}$calls_env -body {
        set page {}
        for {set i 0} {$i <= $::tacky_calls::OBSERVED_MAX} {incr i} {
            lappend page [calls_archived [j message -from user@test.example.com/other -to peer@example.com -type chat { j propose -ns urn:xmpp:jingle-message:0 -id ob$i }] 900]
        }
        c.calls ObserveArchive $page
        c.calls ObserveArchive [list [calls_archived [calls_jmi_in reject ob1 $::PEER decline] 800] [calls_archived [calls_jmi_in reject ob0 $::PEER decline] 800]]
        lmap r [calls_logged peer@example.com] { lindex $r end }
    } -result ob1

test calls-hide-keeps-the-newest-hidden {the hidden calls are kept to HiddenMax, the oldest hidden forgotten} \
    {*}$calls_env -body {
        c setting set -key calls_hidden -value [lmap n [lseq 1 to $::tacky_calls::HiddenMax] { string cat a@b/$n }]
        c message log_call -chat peer@example.com -call {state ended direction out duration_ms 5000 video 0 sid s1 reason ""}
        set ts [dict get [lindex [c.calls history] 0] timestamp]
        c.calls hide -chat peer@example.com -id [row_id_of c peer@example.com $ts]
        set keys [c setting get -key calls_hidden]
        list [expr {[llength $keys] == $::tacky_calls::HiddenMax}] [lindex $keys 0] \
            [expr {[lindex $keys end] eq "peer@example.com/$ts"}] [c.calls history]
    } -result {1 a@b/2 1 {}}

# -- Pure parts --

test calls-unsealed-reason-names-what-to-do {why the announced device was not sealed for, by its trust: what the host shows, and what could be said to the peer} \
    -body {
        lmap t {undecided untrusted compromised "" verified} { lindex [calls_unsealed_reason peer@example.com 7 $t] 0 }
    } -result {{peer@example.com is on a new device (7) whose OMEMO key you have not verified: verify it and call again} {peer@example.com is on a device (7) whose OMEMO key you declined} {peer@example.com is on a device (7) whose OMEMO key changed: verify it and call again} {the OMEMO key of peer@example.com's device 7 did not arrive} {no OMEMO session with peer@example.com's device 7}}

test calls-jingle-contents-and-their-map {the contents of a node by name, in order; the map gives each back as the script left it, takes one out on `continue`, leaves what is no content, and lets an error (its code with it) and a return through} \
    -body {
        set jg [j jingle { j group -semantics BUNDLE; j content -name a; j content; j reason; j content -name b }]
        proc ::calls_map_try {jg how} {
            jingle_map_contents $jg c {
                switch -- $how {
                    error  { return -code error -errorcode {MINE 1} "no" }
                    throw  { throw {MINE 2} "no" }
                    return { return early }
                }
            }
        }
        try {
            list [lmap {name c} [jingle_contents $jg] { list $name [dict get $c tag] }] \
                [lmap k [dict get [jingle_map_contents $jg c {
                    if {[xsearch $c -get @name] eq "a"} continue
                    dict set c attrs seen 1
                }] children] { list [dict get $k tag] [dict get $k attrs] }] \
                [calls_map_try $jg return] [catch {calls_map_try $jg throw} m o] [dict get $o -errorcode] \
                [catch {calls_map_try $jg error} m o] [dict get $o -errorcode]
        } finally { rename ::calls_map_try {} }
    } -result {{{a content} {{} content} {b content}} {{group {semantics BUNDLE}} {content {seen 1}} {reason {}} {content {name b seen 1}}} early 1 {MINE 2} 1 {MINE 1}}

test calls-the-forms-of-a-fingerprint {which transports of a description carry a sealed fingerprint, a plaintext one, both or none} \
    -body {
        set O $::tacky_jingle::NS_OMEMO_DTLS
        set D $::tacky_jingle::NS_DTLS
        set out {}
        foreach nss [list {{}} [list $D] [list $O] [list [list $O $D]] [list $O $D] [list $D [list $O $D]]] {
            set jg [j jingle { foreach t $nss { j content { j transport { foreach ns $t { j fingerprint -ns $ns } } } } }]
            lappend out [list [jingle_has_sealed_fingerprint $jg] [jingle_has_sealed_only_fingerprint $jg] [jingle_has_doubled_fingerprint $jg]]
        }
        set out
    } -result {{0 0 0} {0 0 0} {1 1 0} {1 0 1} {1 1 0} {1 0 1}}

test calls-sdp-align-rejects-a-new-line-too {a section the template lacks comes after the template's, and is rejected when its mid is named; the bundle loses it} \
    -body {
        set head "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n"
        set a "m=audio 9 X 111\r\na=mid:0\r\n"
        set v "m=video 9 X 96\r\na=mid:1\r\n"
        set sdp "${head}a=group:BUNDLE 0 1\r\n$a$v"
        list [calls_sdp_align $sdp "$head$a" 1 7] [calls_sdp_align "${head}a=group:BUNDLE 1\r\n$v" "$head$v" 1]
    } -result [list "v=0\r\no=- 1 7 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\nm=audio 9 X 111\r\na=mid:0\r\nm=video 0 X 96\r\nc=IN IP4 0.0.0.0\r\na=mid:1\r\na=inactive\r\n" \
        "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=video 0 X 96\r\nc=IN IP4 0.0.0.0\r\na=mid:1\r\na=inactive\r\n"]

test calls-content-with-no-credentials-takes-the-sessions-transport {an added content whose transport has candidates and no ufrag is put on the session's credentials and fingerprint, its candidates kept; one with credentials of its own keeps them and loses its fingerprint for the session's} \
    -body {
        set NS urn:xmpp:jingle:transports:ice-udp:1
        set D urn:xmpp:jingle:apps:dtls:0
        set session [j transport -ns $NS -ufrag su -pwd sp { j fingerprint -ns $D -hash sha-256 -body AA }]
        set bare [j content -name 1 { j transport -ns $NS { j candidate -ip 192.0.2.1 } }]
        set own [j content -name 2 { j transport -ns $NS -ufrag ou -pwd op { j fingerprint -ns $D -hash sha-256 -body BB; j candidate -ip 192.0.2.2 } }]
        lmap c [calls_on_session_transport [list $bare $own] $session] {
            list [xsearch $c transport -get @ufrag] [xsearch $c transport fingerprint -gather body] [xsearch $c transport candidate -gather @ip]
        }
    } -result {{su AA 192.0.2.1} {ou AA 192.0.2.2}}

test calls-given-back-is-one-declined-row-elsewhere {a call given back before its session (<proceed/>, <reject/>, <finish/>), read from the archive by another device of the caller's, oldest or newest first: one row, declined} \
    {*}$calls_env -body {
        lmap order {oldest newest} {
            set sid tk-gb-$order
            set page [list \
                [calls_archived [calls_jmi_out propose $sid user@test.example.com/desktop peer@example.com] 900] \
                [calls_archived [calls_jmi_out proceed $sid $::PEER user@test.example.com/desktop] 896] \
                [calls_archived [calls_jmi_in reject $sid $::PEER decline] 893] \
                [calls_archived [calls_jmi_in finish $sid $::PEER success] 893]]
            if {$order eq "newest"} { set page [lreverse $page] }
            foreach one $page { c.calls ObserveArchive [list $one] }
            lmap row [lsearch -all -inline [calls_logged peer@example.com] "* $sid"] { lrange $row 0 1 }
        }
    } -result {{{declined out}} {{declined out}}}

# (unlocked) our other device's answer AGO seconds old, the caller's retract 5
foreach {when base} {young 0 old 3600} {
    foreach {said ago} {before 8 at-once-with 5 after 3} {
        foreach {how action row} {taken accept other_device declined reject declined} {
            foreach order {retract-first answer-first} {
                test calls-archive-$when-$how-$said-the-retract-$order \
                    {our other device's answer in the archive beside the caller's retract: the row is missed only where it is stamped after it, whichever is read first; told when young} \
                    {*}$calls_env -setup "[dict get $calls_env -setup]\nset ::beside [list [list $base $ago $action $order]]" -body {
                        lassign $::beside base ago action order
                        set ::missed {}
                        c bus subscribe _ calls:<Missed> {apply {{args} { lappend ::missed $args }}}
                        set back [calls_archived [calls_jmi_out retract tk-bs $::PEER user@test.example.com] [expr {$base + 5}]]
                        set word [calls_archived [calls_jmi_out $action tk-bs user@test.example.com/laptop $::PEER] [expr {$base + $ago}]]
                        set propose [calls_archived [calls_propose_to_bare tk-bs $::PEER] [expr {$base + 9}]]
                        c.calls ObserveArchive [if {$order eq "retract-first"} {list $back $word $propose} else {list $word $back $propose}]
                        list [lmap r [calls_logged peer@example.com] { lindex $r 0 }] [llength $::missed]
                    } -result [list [expr {$said eq "after" ? "missed" : $row}] [expr {$said eq "after" && $when eq "young"}]]
            }
        }
    }
}
