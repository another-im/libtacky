# The signal module (tacky/xmpp/modules/signal.tcl), a skeleton since 1.2.0:
# Signal chats through a gateway, end to end on the device
# (https://ns.another.im/signal-e2e/0). Every method is reserved and answers one error;
# the module sends nothing, stores nothing and advertises nothing. The
# session layer is to come (WIP, docs/protocol/signal-e2e-0.md).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc sig_reserved {what} {
    return "not implemented: $what (https://ns.another.im/signal-e2e/0; reserved in the API at 1.2.0)"
}

set ::sig_calls [list \
    {signal status} {} \
    {signal link} {-gateway signal.example.com} \
    {signal unlink} {} \
    {signal devices} {-jid 5b8fc1a2-0000-4000-8000-000000000001@signal.example.com} \
    {signal fingerprint} {-jid 5b8fc1a2-0000-4000-8000-000000000001@signal.example.com} \
    {signal verify} {-jid 5b8fc1a2-0000-4000-8000-000000000001@signal.example.com -verified 1}]

test signal-every-method-is-reserved \
    {each method, called plainly or with -command/-onerror, fails with the reserved error naming https://ns.another.im/signal-e2e/0 and 1.2.0; -command never runs} \
    {*}$common -body {
        set bad {}
        foreach {call opts} $::sig_calls {
            set code [catch {tacky {*}$call -acc $acc {*}$opts} err]
            if {$code != 1 || $err ne [sig_reserved $call]} { lappend bad [list $call $code $err] }
        }
        set ::sig_got {}
        foreach {call opts} $::sig_calls {
            tacky {*}$call -acc $acc {*}$opts \
                -command [list apply {{r} { lappend ::sig_got ok }}] \
                -onerror [list apply {{w m} { lappend ::sig_got [expr {$m eq $w}] }} [sig_reserved $call]]
        }
        list [expr {[llength $::sig_calls] / 2}] $bad [lsort -unique $::sig_got]
    } -result {6 {} 1}

test signal-the-skeleton-sends-and-advertises-nothing \
    {the reserved calls write no stanza and leave caps as it was: https://ns.another.im/signal-e2e/0 is not advertised} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        set before [dict get [$::_client caps own] features]
        set n [llength [$::_client conn get_written]]
        foreach {call opts} $::sig_calls { catch {tacky {*}$call -acc $acc {*}$opts} }
        list [expr {[llength [$::_client conn get_written]] - $n}] \
            [expr {[dict get [$::_client caps own] features] eq $before}] \
            [lsearch -glob [dict get [$::_client caps own] features] *signal*]
    } -result {0 1 -1}

cleanupTests
