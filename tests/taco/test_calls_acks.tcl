# taco_calls on the answers to its own descriptions: the peer refusing the
# session-initiate or the session-accept it sent, and the gathering-state
# events that carry nothing for the wire. Runs against tacky::mockrtc, as
# test_calls_media.tcl does.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set acks_env [tacky_env -mock conn -capture-emit 1 -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -taco ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set ACKS_PEER peer@example.com/phone

set ACKS_SDP "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

mockrtc::install

proc acks_pc {sid} {
    return [::tacky::media::another_rtc::pc-id \
        [dict get [dict get [calls_state] $sid] pc]]
}

proc acks_answer_extdisco {} {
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

proc acks_session_initiate {sid from} {
    j iq -type set -from $from -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid {
            j content -creator initiator -name audio -senders both {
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

# The jingle iq of $action this client wrote last, or "".
proc acks_sent {action} {
    set out ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        if {[xsearch $w jingle -ns urn:xmpp:jingle:1 -get @action] eq $action} {
            set out $w
        }
    }
    return $out
}

# The peer answers that iq with an error.
proc acks_refuse {iq condition} {
    c.conn feed [j iq -type error -from $::ACKS_PEER -to user@test.example.com/res \
        -id [xsearch $iq -get @id] {
        j error -type cancel {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

proc acks_caller {} {
    set sid [c.calls start -to peer@example.com]
    c.conn feed [calls_jmi_in proceed $sid $::ACKS_PEER]
    acks_answer_extdisco
    c.conn clear
    return $sid
}

proc acks_callee {sid} {
    c.conn feed [calls_jmi_in propose $sid $::ACKS_PEER]
    c.calls accept -sid $sid
    c.conn feed [acks_session_initiate $sid $::ACKS_PEER]
    acks_answer_extdisco
    c.conn clear
}

proc acks_named {name} {
    set out {}
    foreach e [calls_events] {
        if {[lindex $e 0] eq $name} { lappend out $e }
    }
    return $out
}

# -- the peer refuses our session-initiate ------------------------------------

test calls-initiate-refused-fails-the-call \
    {a session-initiate the peer answers with an error ends the call as <Failed>} \
    {*}$acks_env -body {
        set sid [acks_caller]
        mockrtc::fire [acks_pc $sid] local-description $::ACKS_SDP offer
        set iq [acks_sent session-initiate]
        set ::_emitted {}
        acks_refuse $iq service-unavailable
        set failed [lindex [acks_named <Failed>] 0]
        string map [list $sid SID] [list [lrange $failed 0 2] \
            [dict get [lrange $failed 1 end] -reason] \
            [dict exists [calls_state] $sid]]
    } -result {{<Failed> -sid SID} {session-initiate rejected} 0}

test calls-initiate-refused-frees-the-media \
    {the refused caller's peer connection is closed and deleted} \
    {*}$acks_env -body {
        set sid [acks_caller]
        set pc [acks_pc $sid]
        mockrtc::fire $pc local-description $::ACKS_SDP offer
        acks_refuse [acks_sent session-initiate] item-not-found
        list [expr {[list $pc] in [mockrtc::calls ::tacky::media::datachannel::rtc::pc::close]}] \
             [expr {[list $pc] in [mockrtc::calls ::tacky::media::datachannel::rtc::pc::delete]}]
    } -result {1 1}

test calls-initiate-acked-keeps-the-call \
    {a result for the session-initiate changes nothing} \
    {*}$acks_env -body {
        set sid [acks_caller]
        mockrtc::fire [acks_pc $sid] local-description $::ACKS_SDP offer
        set iq [acks_sent session-initiate]
        set ::_emitted {}
        c.conn feed [j iq -type result -from $::ACKS_PEER \
            -to user@test.example.com/res -id [xsearch $iq -get @id]]
        list [calls_events] [dict exists [calls_state] $sid]
    } -result {{} 1}

# -- the peer refuses our session-accept -------------------------------------------

test calls-accept-refused-only-warns \
    {a session-accept the peer refuses warns and leaves the call to the media} \
    {*}$acks_env -body {
        acks_callee tk-a1
        mockrtc::fire [acks_pc tk-a1] local-description $::ACKS_SDP answer
        set iq [acks_sent session-accept]
        set ::_emitted {}
        acks_refuse $iq bad-request
        list [calls_events] [dict exists [calls_state] tk-a1] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::close]]
    } -result {{{<Warning> -sid tk-a1 -reason {session-accept rejected}}} 1 0}

test calls-accept-acked-is-silent {a result for the session-accept emits nothing} \
    {*}$acks_env -body {
        acks_callee tk-a2
        mockrtc::fire [acks_pc tk-a2] local-description $::ACKS_SDP answer
        set iq [acks_sent session-accept]
        set ::_emitted {}
        c.conn feed [j iq -type result -from $::ACKS_PEER \
            -to user@test.example.com/res -id [xsearch $iq -get @id]]
        calls_events
    } -result {}

# -- gathering state ---------------------------------------------------------------

test calls-gathering-state-has-no-wire-effect \
    {gathering progress neither writes a stanza nor emits an event} \
    {*}$acks_env -body {
        set sid [acks_caller]
        set before [dict get [calls_state] $sid]
        set ::_emitted {}
        foreach st {inprogress complete} {
            mockrtc::fire [acks_pc $sid] gathering-state-change $st
        }
        list [c.conn get_written] [calls_events] \
            [expr {[dict get [calls_state] $sid] eq $before}]
    } -result {{} {} 1}

mockrtc::uninstall
