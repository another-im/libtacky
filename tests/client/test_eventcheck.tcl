# The schema check of every event the client suites hear (tests/eventcheck.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

if {[namespace which ::tacky_eventcheck::OnTacky] eq ""} {
    source [file join [file dirname [file normalize [info script]]] .. eventcheck.tcl]
}

# The gaps CMD, a `tacky emit ...`, adds; none is left for the runner.
proc eventcheck_gaps {args} {
    set was [list $::tacky_eventcheck::gaps $::tacky_eventcheck::seen]
    lassign {} ::tacky_eventcheck::gaps ::tacky_eventcheck::seen
    ::tacky_eventcheck::OnTacky [list tacky emit {*}$args] enter
    set out [dict keys $::tacky_eventcheck::gaps]
    lassign $was ::tacky_eventcheck::gaps ::tacky_eventcheck::seen
    return $out
}

test eventcheck-finds-what-the-schema-lacks {an event, an argument and a field of a nested value the schema does not have are each found; one it has is not} -body {
    list [eventcheck_gaps message <Nonesuch> -acc a@b.c] \
        [eventcheck_gaps message <Threads> -acc a@b.c -jid d@b.c -colour red] \
        [eventcheck_gaps chatlist <Item> -acc a@b.c -jid d@b.c \
            -item {jid d@b.c last_message {id x content {type text body hi hue 7}}}] \
        [eventcheck_gaps message <Threads> -acc a@b.c -jid d@b.c]
} -result {{{event message <Nonesuch>}} {{event message <Threads>: colour}} {{type MessageContent: hue}} {}}

test eventcheck-reads-a-list {a list's values are each looked into} -body {
    eventcheck_gaps search <Services> -acc a@b.c -services {{jid s@b.c} {jid t@b.c moon 1}}
} -result {{type Service: moon}}

cleanupTests
