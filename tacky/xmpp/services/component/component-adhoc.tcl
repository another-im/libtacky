# component-adhoc.tcl - `tacky::xmpp::component adhoc H ...`, the XEP-0050 ad-hoc
# commands of a component (README.md beside this file is the contract): the
# wiring of the shared module tacky/xmpp/discovery/adhoc.tcl (tacky_adhoc, both
# halves of XEP-0050 for any entity) onto the handle's entity.
#
# New loads the module on the entity with the handle's -session-timeout,
# -max-sessions, -max-sessions-per-jid and -defer-timeout; everything the
# responder does -- sessions, stages, `-allow`, the limits, deferred tickets,
# session-expired, the cancel rules, STAGE `data` written inline from the bob
# module, the commands node on disco -- is the module's. This file only puts
# the handle in front of the host's callbacks (`{*}CMD H REQ`, `{*}ALLOW H
# FROM NODE`, `{*}AT H FROM NODE TO`, as the README has them; the module
# calls them without one) and
# turns the module's argument errors into the component's TACKY COMPONENT
# ARG.

namespace eval ::tacky::xmpp::component::adhoc {
    namespace path ::tacky::xmpp::component
}

proc ::tacky::xmpp::component::adhoc::New {H} {
    LoadModule $H adhoc \
        -session-timeout [Opt $H session_timeout] \
        -max-sessions [Opt $H max_sessions] \
        -max-sessions-per-jid [Opt $H max_sessions_per_jid] \
        -defer-timeout [Opt $H defer_timeout]
}

proc ::tacky::xmpp::component::adhoc::Module {H} {
    return [[Entity $H] load adhoc]
}

proc ::tacky::xmpp::component::adhoc::Cmd {H args} {
    if {![llength $args]} { Arg "wrong # args: should be \"adhoc H command|forget|items|resume|fail ...\"" }
    set rest [lassign $args sub]
    switch -- $sub {
        command {
            # The host's callbacks get the handle first; the module checks
            # the rest.
            set opts [lassign $rest node]
            if {[llength $opts] % 2 == 0} {
                set i 0
                foreach {k v} $opts {
                    if {$k in {-command -allow -at} && $v ne ""} { lset opts $i+1 [linsert $v end $H] }
                    incr i 2
                }
            }
            set call [list command $node {*}$opts]
        }
        forget {
            if {[llength $rest] != 1} { Arg "wrong # args: should be \"adhoc H forget NODE\"" }
            set call [list forget {*}$rest]
        }
        items {
            if {[llength $rest] != 2} { Arg "wrong # args: should be \"adhoc H items FROM TO\"" }
            set call [list items {*}$rest]
        }
        resume {
            if {[llength $rest] != 2} { Arg "wrong # args: should be \"adhoc H resume TICKET STAGE\"" }
            set call [list resume {*}$rest]
        }
        fail {
            if {[llength $rest] < 2} {
                Arg "wrong # args: should be \"adhoc H fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?\""
            }
            set call [list fail {*}$rest]
        }
        default { Arg "adhoc: unknown subcommand \"$sub\"" }
    }
    try {
        return [[Module $H] {*}$call]
    } trap {TACKY XMPP ARG} {msg} {
        Arg $msg
    }
}

# status's `sessions`: the live sessions.
proc ::tacky::xmpp::component::adhoc::Count {H} {
    return [[Module $H] sessions]
}
