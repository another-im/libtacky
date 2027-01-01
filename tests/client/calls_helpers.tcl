# Helpers shared by the tacky_calls test files.
package provide tacky::callshelpers 0.1

# Live per-call state by sid. The snit instance number differs per test,
# so match the variable instead of naming the instance.
proc calls_state {} {
    foreach v [c.calls.record info vars] {
        if {[string match *::Calls $v]} { return [set $v] }
    }
    error "calls: no Calls variable"
}

# The `after` id of call $sid's timer NAME (record.tcl TIMERS), "" when it is
# not armed.
proc calls_timer {sid name} {
    dict getdef [set [lsearch -inline [c.calls.record info vars] *::Timers]] $sid $name ""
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

# What of tacky::media a call runs on (calls.tcl), for the knob below.
set ::calls_media_commands {createPeer addTrack removeTrack attachAudio attachVideoSender
    attachVideoReceiver setLocalDescription setRemoteDescription addRemoteCandidate
    setAudioVolume setVideoEnabled setVideoDevice setScreenEnabled setScreenParent}

# SCRIPT run with the call ended inside its Nth media command (from 1): the
# command done, the backend says a fatal error before it returns, as
# media.tcl lets it. N 0: nothing ended. Returns the commands SCRIPT ran.
proc calls_end_inside {n script} {
    set ::calls_ei [dict create n $n ran {}]
    foreach cmd $::calls_media_commands {
        rename ::tacky::media::$cmd ::tacky::media::${cmd}__whole
        proc ::tacky::media::$cmd {pc args} [string map [list @CMD@ $cmd] {
            dict lappend ::calls_ei ran @CMD@
            set mine [expr {[llength [dict get $::calls_ei ran]] == [dict get $::calls_ei n]}]
            set out [::tacky::media::@CMD@__whole $pc {*}$args]
            if {$mine} { ::tacky::media::emit $pc error op engine reason "the engine died" fatal 1 }
            return $out
        }]
    }
    try {
        uplevel 1 $script
    } finally {
        foreach cmd $::calls_media_commands {
            rename ::tacky::media::$cmd {}
            rename ::tacky::media::${cmd}__whole ::tacky::media::$cmd
        }
    }
    return [dict get $::calls_ei ran]
}

# SCRIPT, which makes a call and drives it, once whole and then once for each
# media command it ran, the call ended inside that one. {how many commands,
# those after which something was wrong}: an error, a call still held, not one
# end told.
proc calls_sweep {script} {
    set ran [calls_end_inside 0 { uplevel 1 $script }]
    calls_sweep_clear
    set wrong {}
    set saved [interp bgerror {}]
    interp bgerror {} [list apply {{msg opts} { lappend ::calls_sweep_bg $msg }}]
    try {
        for {set n 1} {$n <= [llength $ran]} {incr n} {
            set ::calls_sweep_bg {}
            set failed [catch {calls_end_inside $n { uplevel 1 $script }} err]
            after 5 {set ::calls_sweep_t 1}
            vwait ::calls_sweep_t
            set ends [llength [lsearch -all -regexp [calls_events] {^<(Ended|Failed)>}]]
            set what {}
            if {$failed} { lappend what "error: $err" }
            if {[llength $::calls_sweep_bg]} { lappend what "background: [lindex $::calls_sweep_bg 0]" }
            if {[dict size [calls_state]]} { lappend what "held: [dict values [calls_state]]" }
            if {$ends != 1} { lappend what "ends told: $ends" }
            if {[llength $what]} { lappend wrong [list $n [lindex $ran $n-1] [string range [join $what "; "] 0 200]] }
            calls_sweep_clear
        }
    } finally { interp bgerror {} $saved }
    list [llength $ran] $wrong
}
proc calls_sweep_clear {} {
    foreach v [c.calls.record info vars] { if {[string match *::Calls $v]} { set calls $v } }
    foreach sid [dict keys [set $calls]] {
        if {[catch {c.calls hangup -sid $sid}]} { dict unset $calls $sid }
    }
    set ::_emitted {}
    c.conn clear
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
    set v [lsearch -inline [c.calls.emoji info vars] *::GatewayDomain]
    foreach domain $args { dict set $v $domain "" }
}

# No domain has said anything yet, whoever remembers (disco.tcl does too).
proc calls_forget_domains {} {
    set [lsearch -inline [c.calls.emoji info vars] *::GatewayDomain] {}
    if {[c has disco]} { set [lsearch -inline [c.disco info vars] *::Answers] {} }
}

# The peer answers the ping before a restart (ProbePeer), and the path
# has its PATH_SETTLE_MS and PATH_FAILED_SETTLE_MS, here 1: the restart follows where it is due.
proc calls_probed {sid {type result}} {
    set was [list $::tacky_calls::PATH_SETTLE_MS $::tacky_calls::PATH_FAILED_SETTLE_MS]
    lassign {1 1} ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS
    try {
        foreach w [c.conn get_written] {
            set jingle [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
            if {$jingle eq "" || [dict getdef $jingle attrs action ""] ne "session-info" || [llength [dict get $jingle children]]} continue
            c.conn feed [j iq -type $type -from [xsearch $w -get @to] -to user@test.example.com/res -id [xsearch $w -get @id]]
        }
        while {[c.calls.record has $sid] && [c.calls.record timed $sid settle]} {
            after 2 {set ::calls_probed_t 1}; vwait ::calls_probed_t
        }
    } finally { lassign $was ::tacky_calls::PATH_SETTLE_MS ::tacky_calls::PATH_FAILED_SETTLE_MS }
}
