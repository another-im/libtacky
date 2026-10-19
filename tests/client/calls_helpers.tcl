# Helpers shared by the tacky_calls test files.
package provide tacky::callshelpers 0.1

# Live per-call state by sid. The snit instance number differs per test,
# so match the variable instead of naming the instance.
proc calls_state {} {
    foreach v [c.calls info vars] {
        if {[string match *::Calls $v]} { return [set $v] }
    }
    error "calls: no Calls variable"
}

# Events this module emitted, minus the -acc stamped on every one.
proc calls_events {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "calls"} continue
        lappend out [list [lindex $e 1] {*}[dict remove [lrange $e 2 end] -acc]]
    }
    return $out
}

proc calls_last_written {} {
    return [lindex [c.conn get_written] end]
}

# $reason, when given, is the XEP-0166 condition the JMI <reason/> carries.
proc calls_jmi_in {action sid from {reason ""}} {
    j message -from $from -to user@test.example.com -type chat {
        j $action -ns urn:xmpp:jingle-message:0 -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
            if {$reason ne ""} {
                j reason -ns urn:xmpp:jingle:1 { j $reason }
            }
        }
    }
}

# The call rows of a chat, in the chat's order (oldest first): {state
# direction duration_ms video sid}.
proc calls_logged {peerBare} {
    set out {}
    foreach m [dict get [c message messagestore get latest $peerBare] messages] {
        set c [dict get $m content]
        if {[dict get $c type] ne "call"} continue
        lappend out [list [dict get $c state] [dict get $c direction] \
            [dict get $c duration_ms] [dict get $c video] [dict get $c sid]]
    }
    return $out
}

# The last IQ written: a JMI <finish/> may follow the stanza a test is
# after (a session-terminate), so the last write is not always it.
proc calls_last_iq {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] eq "iq"} { return $w }
    }
    return ""
}
