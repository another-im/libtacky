# tackymethod (tacky/xmpp/client/installation.tcl): how a method's answer and its error reach
# the caller. A body may fail with `error` or with `return -code error`; the
# second is caught as a return carrying -code 1, and both must take the
# error's way -- -onerror, or the error itself when the call has no
# -command -- never -command.
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::core::type
package require tacky::xmpp::client

tacky::type ::tackymethod_probe {
    tackymethod answer {args} { return 42 }
    tackymethod fails {args} { error "it broke" }
    tackymethod refuses {args} {
        return -code error -errorcode {PROBE REFUSED} "refused"
    }
}

proc ::_tm_ok {result} { lappend ::_tm [list ok $result] }
proc ::_tm_err {message} { lappend ::_tm [list err $message] }

set common {
    -setup   {::tackymethod_probe create ::tm_probe; set ::_tm {}}
    -cleanup {::tm_probe destroy}
}

test tackymethod-answer-command {an answer reaches -command} {*}$common -body {
    tm_probe answer -command ::_tm_ok -onerror ::_tm_err
    set ::_tm
} -result {{ok 42}}

test tackymethod-answer-in-place {without -command the answer is returned} {*}$common -body {
    tm_probe answer
} -result 42

test tackymethod-error-onerror {an `error` reaches -onerror} {*}$common -body {
    tm_probe fails -command ::_tm_ok -onerror ::_tm_err
    set ::_tm
} -result {{err {it broke}}}

test tackymethod-return-code-error-onerror {`return -code error` reaches -onerror, not -command} \
    {*}$common -body {
    tm_probe refuses -command ::_tm_ok -onerror ::_tm_err
    set ::_tm
} -result {{err refused}}

test tackymethod-return-code-error-in-place {`return -code error` without -command is an error} \
    {*}$common -body {
    list [catch {tm_probe refuses} msg opts] $msg [dict get $opts -errorcode]
} -result {1 refused {PROBE REFUSED}}

