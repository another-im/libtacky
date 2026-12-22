# `account disable`, the offline mode per account (tacky/xmpp/modules/
# client.tcl `disable`; since 1.2.0, when the installation-wide `offline`
# setting went -- the user, 2026-11-02: "it should go away and we should
# have disconnect (offline mode) per account"): the account's push targets
# are disabled on the server while its stream is up, then what it has going
# ends, its stream closes and nothing of it dials until `account enable`;
# the other accounts are left alone, and the old `offline` setting does
# nothing any more.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

proc the_backend {} { return [info object namespace ::tacky]::backend }

set common_setup {
    foreach acc {a@example.com b@example.com c@example.com} {
        tacky account add -acc $acc -password pw
    }
    tacky account enable -acc a@example.com
    tacky account enable -acc b@example.com
    proc conn_of {acc} { return [tacky client $acc].conn }
}
# The same with the emits kept in ::_emitted, for the events' tests.
set captured [tacky_env -mock conn -capture-emit 1 -extra-setup $common_setup]
set common [tacky_env -mock conn -stub-emit 1 -extra-setup {
    foreach acc {a@example.com b@example.com c@example.com} {
        tacky account add -acc $acc -password pw
    }
    # a and b are enabled and therefore built and dialled; c stays dormant.
    tacky account enable -acc a@example.com
    tacky account enable -acc b@example.com
    proc conn_of {acc} { return [tacky client $acc].conn }
}]

test disable-closes-that-stream-alone {account disable closes its own stream and keeps the others up} \
    {*}$common -body {
        tacky account disable -acc a@example.com
        list [[conn_of a@example.com] get_closed] [[conn_of b@example.com] get_closed] \
            [lsort [tacky account list -enabled 1]]
    } -result {1 0 b@example.com}

test disable-says-closing-to-the-modules {account disable publishes <Closing> -reason "account disabled", so calls and transfers end} \
    {*}$common -body {
        set ::disable_closing {}
        [tacky client a@example.com] bus subscribe ::disable_test <Closing> {apply {{args} {lappend ::disable_closing $args}}}
        tacky account disable -acc a@example.com
        set ::disable_closing
    } -result {{-reason {account disabled}}}

test disable-holds-every-dial {a disabled account dials on neither connect, resume, a resource conflict, the backend's connect, network_changed nor set_online} \
    {*}$common -body {
        tacky account disable -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        [tacky client a@example.com] connect
        set resumed [tacky conn resume -acc a@example.com]
        [tacky client a@example.com] OnResourceConflict
        [the_backend] connect
        tacky conn network_changed
        tacky conn set_online -online 1
        list [expr {[$a get_connects] - $before}] $resumed
    } -result {0 0}

test disable-then-enable-dials-again {account enable dials the disabled account again} \
    {*}$common -body {
        tacky account disable -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        tacky account enable -acc a@example.com
        list [expr {[$a get_connects] - $before}] [lsort [tacky account list -enabled 1]]
    } -result {1 {a@example.com b@example.com}}

test disable-the-old-offline-setting-does-nothing {since 1.2.0 the installation setting `offline` closes no stream and holds no dial} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        set a [conn_of a@example.com]
        set before [$a get_connects]
        [tacky client a@example.com] connect
        list [[conn_of a@example.com] get_closed] [[conn_of b@example.com] get_closed] \
            [expr {[$a get_connects] - $before}] \
            [lsort [tacky account list -enabled 1]]
    } -result {0 0 1 {a@example.com b@example.com}}

# -- push: disabled on the way off, enabled again at the next session --

# The <disable/> and <enable/> IQs the account's conn wrote, in order, as
# {verb node id}.
proc push_iqs {acc} {
    set out {}
    foreach iq [[conn_of $acc] get_written] {
        foreach verb {enable disable} {
            if {[xsearch $iq $verb -ns urn:xmpp:push:0] ne ""} {
                lappend out [list $verb [xsearch $iq $verb -get @node] [xsearch $iq -get @id]]
            }
        }
    }
    return $out
}

proc push_result {acc id} {
    [conn_of $acc] feed [j iq -type result -id $id -from $acc]
    update idletasks
}

# a is up with one declared target, its enable answered.
proc ready {acc} {
    [conn_of $acc] configure -bound-jid $acc/res
    [conn_of $acc] fire_ready 0
}

proc push_up {} {
    ready a@example.com
    [tacky client a@example.com] push set_target -serviceJid push.example.org -node tok-1
    foreach x [push_iqs a@example.com] { push_result a@example.com [lindex $x 2] }
}

test disable-push-disabled-before-the-stream-closes {account disable disables every declared push target and closes only once the server answered} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        tacky account disable -acc a@example.com
        set sent [lrange [push_iqs a@example.com] $before end]
        set closedBefore [[conn_of a@example.com] get_closed]
        push_result a@example.com [lindex $sent 0 2]
        list [lmap x $sent {lrange $x 0 1}] $closedBefore [[conn_of a@example.com] get_closed] \
            [llength [tacky push targets -acc a@example.com]] [lsort [tacky account list -enabled 1]]
    } -result {{{disable tok-1}} 0 1 1 b@example.com}

test disable-push-unanswered-does-not-hold-the-stream {a server that never answers the disable does not keep the stream open} \
    {*}$common -body {
        push_up
        tacky account disable -acc a@example.com
        set open [expr {![[conn_of a@example.com] get_closed]}]
        after 2300 {set ::disable_waited 1}
        vwait ::disable_waited
        unset ::disable_waited
        list $open [[conn_of a@example.com] get_closed]
    } -result {1 1}

test disable-push-no-target-closes-at-once {an account without push targets closes at once} \
    {*}$common -body {
        ready a@example.com
        tacky account disable -acc a@example.com
        list [[conn_of a@example.com] get_closed] [llength [push_iqs a@example.com]]
    } -result {1 0}

test disable-push-enabled-meanwhile-keeps-the-stream {account enable before the disable is answered keeps the stream and enables the target again} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        tacky account disable -acc a@example.com
        tacky account enable -acc a@example.com
        set sent [lrange [push_iqs a@example.com] $before end]
        push_result a@example.com [lindex $sent 0 2]
        list [[conn_of a@example.com] get_closed] \
            [lmap x [lrange [push_iqs a@example.com] $before end] {lrange $x 0 1}] \
            [lsort [tacky account list -enabled 1]]
    } -result {0 {{disable tok-1} {enable tok-1}} {a@example.com b@example.com}}

test disable-push-enabled-again-at-the-next-session {after account enable the first fresh session enables every declared target again} \
    {*}$common -body {
        push_up
        tacky account disable -acc a@example.com
        foreach x [push_iqs a@example.com] { push_result a@example.com [lindex $x 2] }
        set n [llength [push_iqs a@example.com]]
        tacky account enable -acc a@example.com
        ready a@example.com
        lmap x [lrange [push_iqs a@example.com] $n end] {lrange $x 0 1}
    } -result {{enable tok-1}}

# Disabled, enabled and disabled again before the server answered the
# first disable: the first run's answer must not enable the targets again
# under the second (the audit of 2026-11-02, W2-2).
test disable-enable-disable-keeps-the-targets-off {a disable called off by an enable and followed by a second disable sends no enable when the first one's answer comes} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        tacky account disable -acc a@example.com
        tacky account enable -acc a@example.com
        tacky account disable -acc a@example.com
        set sent [lrange [push_iqs a@example.com] $before end]
        foreach x $sent { push_result a@example.com [lindex $x 2] }
        list [lmap x [lrange [push_iqs a@example.com] $before end] {lindex $x 0}] \
            [[conn_of a@example.com] get_closed] [lsort [tacky account list -enabled 1]]
    } -result {{disable disable} 1 b@example.com}

test remove-push-disabled-before-the-stream-closes {account remove disables every declared push target before its stream closes (review 2026-12-22 M5: pushes kept coming for an account the device could no longer open)} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        set ::remove_at_closing NONE
        [tacky client a@example.com] bus subscribe ::remove_test <Closing> {apply {{args} {
            set ::remove_at_closing [push_iqs a@example.com]
        }}}
        tacky account remove -acc a@example.com
        list [lmap x [lrange $::remove_at_closing $before end] {lrange $x 0 1}] \
            [tacky account exists -acc a@example.com]
    } -result {{{disable tok-1}} 0}

test disable-then-remove-while-push-waits {an account removed while its disable waits on the server goes cleanly} \
    {*}$common -body {
        push_up
        tacky account disable -acc a@example.com
        tacky account remove -acc a@example.com
        after 2300 {set ::disable_waited 1}
        vwait ::disable_waited
        unset ::disable_waited
        list [tacky account exists -acc a@example.com] [lsort [tacky account list -enabled 1]]
    } -result {0 b@example.com}

cleanupTests

# -- account disconnect / connect (since 1.3.0-rc1): off for now, not disabled --

test disconnect-closes-and-keeps-enabled {account disconnect closes the stream with <Closing> "account disconnected", keeps the account enabled, and says <Disconnected>} \
    {*}$captured -body {
        set ::disconnect_closing {}
        [tacky client a@example.com] bus subscribe ::disconnect_test <Closing> {apply {{args} {lappend ::disconnect_closing $args}}}
        tacky account disconnect -acc a@example.com
        list [[conn_of a@example.com] get_closed] [[conn_of b@example.com] get_closed] \
            [lsort [tacky account list -enabled 1]] [tacky account disconnected -acc a@example.com] \
            [dict get [tacky account get -acc a@example.com] disconnected] $::disconnect_closing \
            [expr {{account <Disconnected> -acc a@example.com} in $::_emitted}]
    } -result {1 0 {a@example.com b@example.com} 1 1 {{-reason {account disconnected}}} 1}

test disconnect-holds-every-dial {a disconnected account dials on neither its own connect, resume, a resource conflict, the backend's connect, network_changed nor set_online} \
    {*}$common -body {
        tacky account disconnect -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        [tacky client a@example.com] connect
        set resumed [tacky conn resume -acc a@example.com]
        [tacky client a@example.com] OnResourceConflict
        [the_backend] connect
        tacky conn network_changed
        tacky conn set_online -online 1
        list [expr {[$a get_connects] - $before}] $resumed
    } -result {0 0}

test disconnect-not-redialled-by-a-settings-change {a change to the account's connection fields does not dial a disconnected account} \
    {*}$common -body {
        tacky account disconnect -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        tacky account set -acc a@example.com -password other
        expr {[$a get_connects] - $before}
    } -result 0

test connect-dials-a-disconnected-account {account connect dials it at once and says <Connected>; it is held no more} \
    {*}$captured -body {
        tacky account disconnect -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        tacky account connect -acc a@example.com
        list [expr {[$a get_connects] - $before}] [tacky account disconnected -acc a@example.com] \
            [expr {{account <Connected> -acc a@example.com} in $::_emitted}]
    } -result {1 0 1}

test connect-refuses-a-disabled-account {account connect refuses a disabled account with TACKY ACCOUNT DISABLED and dials nothing; disconnect leaves it alone} \
    {*}$common -body {
        tacky account disable -acc a@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        set r [catch {tacky account connect -acc a@example.com} msg opts]
        tacky account disconnect -acc a@example.com
        list $r [dict get $opts -errorcode] [expr {[$a get_connects] - $before}] \
            [tacky account disconnected -acc a@example.com] [lsort [tacky account list -enabled 1]]
    } -result {1 {TACKY ACCOUNT DISABLED} 0 0 b@example.com}

test disable-ends-a-disconnect {a disconnected account disabled is disabled (kept off), and enable connects it} \
    {*}$common -body {
        tacky account disconnect -acc a@example.com
        tacky account disable -acc a@example.com
        set d [tacky account disconnected -acc a@example.com]
        set a [conn_of a@example.com]
        set before [$a get_connects]
        tacky account enable -acc a@example.com
        list $d [expr {[$a get_connects] - $before}] [lsort [tacky account list -enabled 1]]
    } -result {0 1 {a@example.com b@example.com}}

