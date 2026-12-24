# The schema check of every event and of the scalar replies the client suites
# hear (tests/eventcheck.tcl).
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

proc replycheck_gaps {name type value} {
    set was $::tacky_eventcheck::gaps
    set ::tacky_eventcheck::gaps {}
    ::tacky_replycheck::Check $name $type $value
    set out [llength [dict keys $::tacky_eventcheck::gaps]]
    set ::tacky_eventcheck::gaps $was
    return $out
}

test replycheck-finds-a-record-said-to-be-a-scalar {a dict of fields, or a list of them, where the schema says string, and no number or boolean where it says so; a text, an address list, a text beginning with a field's name are none} -body {
    lmap {type value} {
        string {put_url https://a/b get_url https://a/c}
        string {{jid a@b.c body x} {jid d@b.c body y}}
        int    {a 1}
        bool   maybe
        string {jid me}
        string {a text of some words here}
        string {a@b.c d@b.c}
        int    7
        bool   0
        string ""
    } { replycheck_gaps {file slot} $type $value }
} -result {1 1 1 1 0 0 0 0 0 0}

test replycheck-sees-what-a-command-is-called-with {a method whose reply the schema types as a scalar is wrapped: the value its -command gets is looked at and comes through as it was} -body {
    set was $::tacky_eventcheck::gaps
    set ::tacky_eventcheck::gaps {}
    set got ""
    ::tacky_replycheck::Reply {file export} string {set ::replycheck_got} {url a localpath b}
    set out [list $::replycheck_got [dict keys $::tacky_eventcheck::gaps]]
    set ::tacky_eventcheck::gaps $was
    set out
} -cleanup {unset -nocomplain ::replycheck_got} -result {{url a localpath b} {{reply file export: no string as the schema says}}}

cleanupTests
