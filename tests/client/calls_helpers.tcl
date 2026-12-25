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
        # (whose call it was and when it ended: calls-an-end-says-whose-and-when)
        lappend out [list [lindex $e 1] {*}[dict remove [lrange $e 2 end] -acc \
            {*}[if {[lindex $e 1] in {<Ended> <Failed>}} {list -peer -timestamp}]]]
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

# The calls' question to $domain, whether it is a gateway: the id of the last
# one written, "" for none.
proc calls_domain_question {{domain example.com}} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @to] eq $domain
                && [xsearch $w query -ns http://jabber.org/protocol/disco#info -get node] ne ""} {
            set id [xsearch $w -get @id]
        }
    }
    return $id
}

# Its answer to question $id: `gateway` (a Telegram one), `server`, or an
# error, its type (cancel, wait) and, where it is not service-unavailable,
# its condition.
proc calls_domain_answers {id what {domain example.com}} {
    if {$what in {gateway server}} {
        c.conn feed [j iq -type result -from $domain -to user@test.example.com/res -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category $what -type [expr {$what eq "gateway" ? "telegram" : "im"}]
            }
        }]
        return
    }
    c.conn feed [j iq -type error -from $domain -to user@test.example.com/res -id $id {
        j error -type [lindex $what 0] { j [expr {[llength $what] > 1 ? [lindex $what 1] : "service-unavailable"}] -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# $domains have said, earlier in the session, that they are no gateways: a
# call with a contact there shows its SAS.
proc calls_plain_domains {args} {
    set v [lsearch -inline [c.calls info vars] *::GatewayDomain]
    foreach domain $args { dict set $v $domain "" }
}

# No domain has said anything yet, whoever remembers (disco.tcl does too).
proc calls_forget_domains {} {
    set [lsearch -inline [c.calls info vars] *::GatewayDomain] {}
    if {[c has disco]} { set [lsearch -inline [c.disco info vars] *::Answers] {} }
}
