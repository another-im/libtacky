# What ends a live call, and as what: the table at the head of
# calls/ending.tcl, a test a row and a cell a stage of the call. A cell is
#   -                               the call goes on, and nothing is sent
#   -> STATE ?sent...?              it goes on, there, or with that sent
#   OUTCOME REASON ?failed? ?missed? ?sent...?
#                                   it is over: the row's words, `failed` when
#                                   <Failed> tells it (else <Ended>), `missed`
#                                   when <Missed> was published, and what went
#                                   out: ACTION or ACTION:WHY, in order.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc
mockrtc::install

set life_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set LIFE_BARE peer@example.com
set LIFE_PEER $LIFE_BARE/phone
set LIFE_OTHER user@test.example.com/other
set LIFE_SDP "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

# The peer's session-initiate or session-accept, and its session-terminate.
proc life_session {sid action {name audio}} {
    j iq -type set -from $::LIFE_PEER -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action $action -sid $sid {
            j content -creator initiator -name $name -senders both {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag def -pwd defdefdefdef {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 \
                        -setup [expr {$action eq "session-accept" ? "active" : "actpass"}] -body CC:DD
                }
            }
        }
    }
}
proc life_terminate {sid why} {
    j iq -type set -from $::LIFE_PEER -to user@test.example.com -id st1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-terminate -sid $sid {
            j reason { j $why }
        }
    }
}
proc life_services {} {
    foreach w [c.conn get_written] {
        if {[llength [xsearch $w services]]} {
            c.conn feed [j iq -type result -from test.example.com -to user@test.example.com \
                -id [xsearch $w -get @id] { j services -ns urn:xmpp:extdisco:2 }]
        }
    }
}
proc life_pc {sid} { dict get [calls_state] $sid pc }

# A call at the stage: P ours, proposed; R theirs, ringing here; W theirs,
# taken, and no session yet; S ours, our session-initiate out; T theirs, its
# session come and nothing connected; A ours, connected.
set LIFE_STAGES {P R W S T A}
proc life_at {stage} {
    if {$stage in {R W T}} {
        set sid life-[incr ::life_n]
        c.conn feed [calls_jmi_in propose $sid $::LIFE_PEER]
        if {$stage eq "R"} { return $sid }
        c.calls accept -sid $sid
        life_services
        if {$stage eq "W"} { return $sid }
        c.conn feed [life_session $sid session-initiate]
        life_services
        return $sid
    }
    set sid [c.calls start -to $::LIFE_BARE]
    if {$stage eq "P"} { return $sid }
    c.conn feed [calls_jmi_in proceed $sid $::LIFE_PEER]
    life_services
    mockrtc::fire [life_pc $sid] localDescription sdp $::LIFE_SDP sdpType offer
    if {$stage eq "S"} { return $sid }
    c.conn feed [life_session $sid session-accept]
    mockrtc::fire [life_pc $sid] connectionState state connected
    return $sid
}

# What went out about calls since the wire was cleared: ACTION or ACTION:WHY.
proc life_sent {} {
    set out {}
    foreach w [c.conn get_written] {
        foreach node [dict get $w children] {
            if {[llength [xsearch $w [dict get $node tag] -ns urn:xmpp:jingle-message:0]]} {
                set what [dict get $node tag]
            } elseif {[dict get $node tag] eq "jingle"} {
                set what [xsearch $node -get @action]
            } else continue
            set why [lindex [xsearch $node reason * -get tag] 0]
            if {[xsearch $node tie-break -get node] ne ""} { set why tie-break }
            lappend out $what[expr {$why ne "" ? ":$why" : ""}]
        }
    }
    return $out
}

# The row of the table for $script, which does the word to call $sid.
proc life_row {script} {
    lmap stage $::LIFE_STAGES {
        set sid [life_at $stage]
        # Our session-initiate's id, for its answer.
        set initiates [lmap w [c.conn get_written] {
            if {[xsearch $w jingle -get @action] ne "session-initiate"} continue
            xsearch $w -get @id
        }]
        c.conn clear
        set ::_emitted {}
        set before [dict get [calls_state] $sid state]
        set ::life_missed {}
        c bus subscribe life calls:<Missed> [list apply {{args} { set ::life_missed missed }}]
        eval $script
        c bus unsubscribe life
        set sent [life_sent]
        if {[dict exists [calls_state] $sid]} {
            set state [dict get [calls_state] $sid state]
            set cell [expr {$state eq $before && $sent eq "" ? "-" : [list -> $state {*}$sent]}]
            c.calls hangup -sid $sid
        } else {
            set told [lsearch -inline -regexp [calls_events] {^<(Ended|Failed)> }]
            set row [lindex [lsearch -all -inline -glob [life_rows] "* $sid *"] end]
            set cell [list [dict get [lrange $told 1 end] -outcome] [dict getdef $row reason ""] \
                {*}[expr {[lindex $told 0] eq "<Failed>" ? "failed" : ""}] {*}$::life_missed {*}$sent]
        }
        set cell
    }
}
proc life_rows {} {
    set out {}
    foreach m [dict get [c message messagestore get latest $::LIFE_BARE] messages] {
        if {[dict get $m content type] eq "call"} { lappend out [dict get $m content] }
    }
    return $out
}

# The word, how it comes, and the six cells.
foreach {name what script cells} {
    watch {the ring's time is up, then the setup's; none runs once connected}
        {if {[calls_timer $sid watch] ne ""} { c.calls [expr {$before in {proposed ringing} ? "OnRingTimeout" : "OnSetupTimeout"}] $sid }} {
            {unanswered {rang out} retract:cancel}
            {missed {rang out} missed reject:timeout}
            {failed {no media path within 60 s} failed reject:timeout finish:connectivity-error}
            {failed {no media path within 60 s} failed session-terminate:timeout finish:connectivity-error}
            {failed {no media path within 60 s} failed session-terminate:timeout finish:connectivity-error}
            {-}
        }
    hangup {our user hangs up}
        {c.calls hangup -sid $sid} {
            {unanswered {} retract:cancel}
            {declined {} reject:decline}
            {declined success reject:decline finish:success}
            {unanswered success session-terminate:success finish:success}
            {declined success session-terminate:success finish:success}
            {ended success session-terminate:success finish:success}
        }
    reject {our user turns it away}
        {c.calls reject -sid $sid} {
            {unanswered {} retract:cancel}
            {declined {} reject:decline}
            {declined decline reject:decline finish:success}
            {unanswered decline session-terminate:decline finish:success}
            {declined decline session-terminate:decline finish:success}
            {ended decline session-terminate:decline finish:success}
        }
    sibling-proceed {another device of ours takes it}
        {c.conn feed [calls_jmi_in proceed $sid $::LIFE_OTHER]} {
            {-}
            {other_device {}}
            {-}
            {-}
            {-}
            {-}
        }
    sibling-accept {another device of ours says the old <accept/>}
        {c.conn feed [calls_jmi_in accept $sid $::LIFE_OTHER]} {
            {-}
            {other_device {}}
            {-}
            {-}
            {-}
            {-}
        }
    sibling-reject {another device of ours turns it away}
        {c.conn feed [calls_jmi_in reject $sid $::LIFE_OTHER]} {
            {-}
            {declined other_device}
            {-}
            {-}
            {-}
            {-}
        }
    peer-proceed {the device of the peer's that has the call, or will have it, takes it}
        {c.conn feed [calls_jmi_in proceed $sid $::LIFE_PEER]} {
            {-> proceeded}
            {-}
            {-}
            {-}
            {-}
            {-}
        }
    peer-proceed-another {another device of the peer's takes it}
        {c.conn feed [calls_jmi_in proceed $sid $::LIFE_BARE/pc]} {
            {-> proceeded}
            {-}
            {-}
            {-> proceeded retract:cancel}
            {-}
            {-> active retract:cancel}
        }
    peer-reject {the peer turns it away}
        {c.conn feed [calls_jmi_in reject $sid $::LIFE_PEER]} {
            {declined {}}
            {-}
            {-}
            {declined {} finish:success}
            {-}
            {-}
        }
    peer-reject-busy {the peer is in another call}
        {c.conn feed [calls_jmi_in reject $sid $::LIFE_PEER busy]} {
            {busy busy}
            {-}
            {-}
            {busy busy finish:success}
            {-}
            {-}
        }
    peer-reject-timeout {it rang out at the peer's}
        {c.conn feed [calls_jmi_in reject $sid $::LIFE_PEER timeout]} {
            {unanswered timeout}
            {-}
            {-}
            {failed {the peer reported timeout} failed finish:connectivity-error}
            {-}
            {-}
        }
    peer-retract {the peer takes it back}
        {c.conn feed [calls_jmi_in retract $sid $::LIFE_PEER]} {
            {-}
            {missed {} missed}
            {missed retracted}
            {-}
            {-}
            {-}
        }
    peer-finish {the peer says that it is over}
        {c.conn feed [calls_jmi_in finish $sid $::LIFE_PEER success]} {
            {-}
            {-}
            {missed finished}
            {unanswered finished finish:success}
            {missed finished finish:success}
            {ended finished finish:success}
        }
    peer-finish-fault {the peer says that it failed}
        {c.conn feed [calls_jmi_in finish $sid $::LIFE_PEER connectivity-error]} {
            {-}
            {-}
            {failed {the peer reported connectivity-error} failed}
            {failed {the peer reported connectivity-error} failed finish:connectivity-error}
            {failed {the peer reported connectivity-error} failed finish:connectivity-error}
            {failed {the peer reported connectivity-error} failed finish:connectivity-error}
        }
    peer-terminate {the peer ends the session}
        {c.conn feed [life_terminate $sid success]} {
            {declined success}
            {missed success missed}
            {missed success}
            {declined success finish:success}
            {missed success finish:success}
            {ended success finish:success}
        }
    peer-terminate-decline {the peer ends the session: declined}
        {c.conn feed [life_terminate $sid decline]} {
            {declined decline}
            {declined decline}
            {declined decline}
            {declined decline finish:success}
            {declined decline finish:success}
            {ended decline finish:success}
        }
    peer-terminate-busy {the peer ends the session: busy}
        {c.conn feed [life_terminate $sid busy]} {
            {busy busy}
            {declined busy}
            {declined busy}
            {busy busy finish:success}
            {declined busy finish:success}
            {ended busy finish:success}
        }
    peer-terminate-fault {the peer ends the session for a fault}
        {c.conn feed [life_terminate $sid failed-transport]} {
            {failed {the peer reported failed-transport} failed}
            {failed {the peer reported failed-transport} failed}
            {failed {the peer reported failed-transport} failed}
            {failed {the peer reported failed-transport} failed finish:connectivity-error}
            {failed {the peer reported failed-transport} failed finish:connectivity-error}
            {failed {the peer reported failed-transport} failed finish:connectivity-error}
        }
    peer-initiate-malformed {the peer's session-initiate cannot be read}
        {c.conn feed [life_session $sid session-initiate ""]} {
            {-}
            {-}
            {failed {malformed session-initiate: content name is not a token} failed}
            {-}
            {-}
            {-}
        }
    initiate-refused {our session-initiate is answered by an error}
        {foreach id $initiates { c.conn feed [j iq -type error -from $::LIFE_PEER -to user@test.example.com -id $id { j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }] }} {
            {-}
            {-}
            {-}
            {failed {session-initiate rejected: service-unavailable} failed finish:connectivity-error}
            {-}
            {-}
        }
    path-failed {the media path fails for good}
        {if {[life_pc $sid] ne -1} { c.calls MediaFailed $sid }} {
            {-}
            {-}
            {-}
            {failed {media path failed (ICE/DTLS)} failed session-terminate:connectivity-error finish:connectivity-error}
            {failed {media path failed (ICE/DTLS)} failed session-terminate:connectivity-error finish:connectivity-error}
            {failed {media path failed (ICE/DTLS)} failed session-terminate:connectivity-error finish:connectivity-error}
        }
    path-closed {the engine closes the connection}
        {if {[life_pc $sid] ne -1} { mockrtc::fire [life_pc $sid] connectionState state closed }} {
            {-}
            {-}
            {-}
            {failed {media path closed} session-terminate:success finish:connectivity-error}
            {failed {media path closed} session-terminate:success finish:connectivity-error}
            {ended {media path closed} session-terminate:success finish:success}
        }
    fresh-stream {a new stream, not a resumed one, under the address we had}
        {c.conn fire_ready 0} {
            {failed {stream lost} retract:cancel}
            {-}
            {-}
            {-}
            {-}
            {-}
        }
    fresh-stream-other-address {a new stream under another resource: what has a session ends, as the peer's words would not find us}
        {c.conn configure -bound-jid user@test.example.com/r[incr ::life_n]; c.conn fire_ready 0} {
            {failed {stream lost} retract:cancel}
            {-}
            {-}
            {failed {stream lost} finish:connectivity-error}
            {failed {stream lost} finish:connectivity-error}
            {ended {stream lost} finish:success}
        }
} {
    test life-$name $what {*}$life_env -body [list life_row $script] -result [lmap cell $cells { set cell }]
}

test life-the-hosts-reason-is-its-own {a host's -reason is the word the peer hears, whatever it is: none and owed as any other} {*}$life_env -body {
    lmap why {none owed gone} {
        set sid [life_at A]
        c.conn clear
        c.calls hangup -sid $sid -reason $why
        life_sent
    }
} -result {{session-terminate:none finish:success} {session-terminate:owed finish:success} {session-terminate:gone finish:success}}

cleanupTests
