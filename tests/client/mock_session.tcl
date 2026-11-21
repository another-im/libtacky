# mock_session.tcl - a stand-in for `tacky::xmpp::session` (tacky/xmpp/session),
# so the `conn` and `bareconn`
# types can be tested for what they do with the session's events without a
# socket or a core. install renames the real commands aside and puts
# recording ones in their place.
#
#   mocksession::install / mocksession::uninstall
#   mocksession::last                the most recently opened handle
#   mocksession::config HANDLE       the dict of options the last configure passed
#   mocksession::calls HANDLE        every command name called on it, in order
#   mocksession::sent HANDLE         nodes passed to send
#   mocksession::handled HANDLE      h values passed to handled
#   mocksession::durables HANDLE     how many times durable was called
#   mocksession::stored HANDLE       tokens passed to fast_token_stored, in order
#   mocksession::event HANDLE DICT   deliver an event to the handle's -command
#   mocksession::clear HANDLE        forget sent/handled/calls
#
# `status` answers from the events delivered so far: attempt counts `waiting`
# states and resets on `connected`.
package provide tacky::mocksession 0.1

namespace eval mocksession {
    variable Installed 0
    variable N 0
    variable LastCalls {}
    variable S            ;# handle -> dict command config calls sent handled durables attempt
    variable Last ""
    variable Cmds {open configure connect send handled durable close suspend network_changed active online status destroy
                   fast_token_stored}
}

proc mocksession::install {} {
    variable Installed
    variable Cmds
    variable Last
    if {$Installed} return
    set Last ""
    foreach c $Cmds {
        rename ::tacky::xmpp::session::$c ::tacky::xmpp::session::${c}__real
        interp alias {} ::tacky::xmpp::session::$c {} ::mocksession::Cmd $c
    }
    set Installed 1
}

proc mocksession::uninstall {} {
    variable Installed
    variable Cmds
    if {!$Installed} return
    foreach c $Cmds {
        interp alias {} ::tacky::xmpp::session::$c {}
        rename ::tacky::xmpp::session::${c}__real ::tacky::xmpp::session::$c
    }
    set Installed 0
}

proc mocksession::Cmd {c args} {
    variable S
    variable N
    variable Last
    if {$c eq "open"} {
        set h mocksession[incr N]
        array set o $args
        set S($h) [dict create command $o(-command) config {} calls {} sent {} handled {} durables 0 attempt 0 stored {} \
            live 0 active 1 online 1 \
            core [expr {[info exists o(-core)] ? $o(-core) : ""}]]
        set Last $h
        return $h
    }
    set h [lindex $args 0]
    if {![info exists S($h)]} {
        return -code error -errorcode {TACKY tacky::core -1 BAD_HANDLE} "no such session: $h"
    }
    dict lappend S($h) calls $c
    switch -- $c {
        configure { dict set S($h) config [lrange $args 1 end] }
        connect   {
            if {[dict get $S($h) config] eq ""} {
                return -code error -errorcode {TACKY tacky::core 1 ERROR} "not configured"
            }
            dict set S($h) live 1
        }
        send      { dict lappend S($h) sent [lindex $args 1] }
        handled   { dict lappend S($h) handled [lindex $args 1] }
        durable   { dict incr S($h) durables }
        fast_token_stored { dict lappend S($h) stored [lindex $args 1] }
        suspend - network_changed {
            # As the core: 1 when there was a live or waiting connection.
            set live [dict get $S($h) live]
            if {$c eq "suspend"} { dict set S($h) live 0 }
            return $live
        }
        active    { dict set S($h) active [lindex $args 1] }
        online    {
            # As the core: the word is remembered, and 1 comes back
            # when there was a live or waiting connection to act on.
            dict set S($h) online [lindex $args 1]
            return [dict get $S($h) live]
        }
        close     { dict set S($h) live 0 }
        status    {
            # connected: a connect not closed since, as the session's own
            # (a link attached) is near enough for what the modules read.
            return [dict create state ? connected [dict get $S($h) live] ready 0 sm_enabled 0 resumable 0 \
                unacked 0 pending 0 durable_h 0 attempt [dict get $S($h) attempt] last_error "" \
                encrypted [dict getdef $S($h) encrypted 1] cert_exception [dict getdef $S($h) cert_exception 0]]
        }
        destroy   {
            # Kept for a test that asks what a conn did on its way out.
            variable LastCalls
            set LastCalls [dict get $S($h) calls]
            unset S($h)
        }
    }
    return
}

# What `status` says of the link's protection: encrypted (default 1) and a
# certificate accepted only by an exception (default 0).
proc mocksession::trust {h encrypted exception} {
    variable S
    dict set S($h) encrypted $encrypted
    dict set S($h) cert_exception $exception
}

# The calls the most recently destroyed handle had seen.
proc mocksession::lastcalls {} { variable LastCalls; return $LastCalls }

proc mocksession::last {} { variable Last; return $Last }
proc mocksession::config {h} { variable S; return [dict get $S($h) config] }
proc mocksession::calls {h} { variable S; return [dict get $S($h) calls] }
proc mocksession::sent {h} { variable S; return [dict get $S($h) sent] }
proc mocksession::handled {h} { variable S; return [dict get $S($h) handled] }
proc mocksession::durables {h} { variable S; return [dict get $S($h) durables] }
proc mocksession::stored {h} { variable S; return [dict get $S($h) stored] }
proc mocksession::core {h} { variable S; return [dict get $S($h) core] }
proc mocksession::active {h} { variable S; return [dict get $S($h) active] }
proc mocksession::clear {h} {
    variable S
    dict set S($h) calls {}; dict set S($h) sent {}; dict set S($h) handled {}
}

proc mocksession::event {h ev} {
    variable S
    if {[dict get $ev type] eq "state"} {
        switch -- [dict get $ev state] {
            waiting   { dict incr S($h) attempt }
            connected { dict set S($h) attempt 0 }
        }
    }
    # As the core's delivery does: an error in the script is reported
    # through bgerror, and delivery goes on.
    if {[catch {{*}[dict get $S($h) command] $h $ev} msg opts]} {
        after idle [list return -options $opts $msg]
    }
}
