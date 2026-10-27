# The installation setting `offline` (tacky/xmpp/client/client.tcl `offline`,
# OfflineChanged): written 1, every built client ends what it has going and
# closes its stream with its account left enabled, and nothing dials --
# connect, resume, an account enabled meanwhile, a registration, a device
# link, an HTTP exchange; written 0, every enabled account whose stream is
# down dials again. Kept in the store, so a backend that starts with it
# set dials nothing either.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

proc the_backend {} { return [info object namespace ::tacky]::backend }

set common [tacky_env -mock conn -stub-emit 1 -extra-setup {
    foreach acc {a@example.com b@example.com c@example.com} {
        tacky account add -acc $acc -password pw
    }
    # a and b are enabled and therefore built and dialled; c stays dormant.
    tacky account enable -acc a@example.com
    tacky account enable -acc b@example.com
    proc conn_of {acc} { return [tacky client $acc].conn }
}]

test offline-starts-off {a fresh installation is not offline, and only "1" turns it on} \
    {*}$common -body {
        set before [[the_backend] offline]
        tacky setting set -key offline -value yes
        set yes [[the_backend] offline]
        tacky setting set -key offline -value 1
        list $before $yes [[the_backend] offline]
    } -result {0 0 1}

test offline-on-closes-every-stream-and-keeps-accounts-enabled {offline 1 closes each built client's stream; no account row changes} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        list [[conn_of a@example.com] get_closed] [[conn_of b@example.com] get_closed] \
            [lsort [tacky account list -enabled 1]] [tacky account live_client -acc c@example.com]
    } -result {1 1 {a@example.com b@example.com} {}}

test offline-on-says-closing-to-the-modules {offline 1 publishes <Closing> -reason offline, so calls and transfers end} \
    {*}$common -body {
        set ::offline_closing {}
        [tacky client a@example.com] bus subscribe ::offline_test <Closing> {apply {{args} {lappend ::offline_closing $args}}}
        tacky setting set -key offline -value 1
        set ::offline_closing
    } -result {{-reason offline}}

test offline-holds-every-dial {while offline neither connect, resume, an enable nor a resource conflict dials} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        set a [conn_of a@example.com]
        set before [$a get_connects]
        [tacky client a@example.com] connect
        set resumed [tacky conn resume -acc a@example.com]
        tacky account enable -acc c@example.com
        [tacky client a@example.com] OnResourceConflict
        list [expr {[$a get_connects] - $before}] $resumed \
            [[conn_of c@example.com] get_connects] \
            [lsort [tacky account list -enabled 1]]
    } -result {0 0 0 {a@example.com b@example.com c@example.com}}

test offline-off-dials-the-enabled-accounts {offline 0 dials every enabled account, not a disabled one} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        tacky account disable -acc b@example.com
        set a [conn_of a@example.com]
        set before [$a get_connects]
        tacky setting set -key offline -value 0
        list [expr {[$a get_connects] - $before}] [[conn_of b@example.com] get_connects] \
            [tacky account live_client -acc c@example.com] [[the_backend] offline]
    } -result {1 1 {} 0}

test offline-off-leaves-a-live-stream-alone {offline 0 when nothing was held restarts no stream that is up} \
    {*}$common -body {
        set a [conn_of a@example.com]
        $a fire_state connected
        set before [$a get_connects]
        tacky setting set -key offline -value 0
        expr {[$a get_connects] - $before}
    } -result 0

test offline-refuses-http {while offline the transfer object starts no exchange} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        list [catch {[the_backend] transfer request -method GET -url https://example.com/x \
            -command {apply {{args} {}}}} err] $err
    } -result {1 offline}

test offline-refuses-a-registration {while offline register connect opens no session} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        list [catch {tacky register connect -domain example.org -token t1} err] $err
    } -result {1 offline}

test offline-refuses-a-device-link {while offline account link_device opens no session} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        list [catch {tacky account link_device -acc a@example.com} err] $err
    } -result {1 offline}

test offline-is-read-from-the-store {the setting is what the store holds, so a backend started later holds it too} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        set v [tacky setting get -key offline]
        list $v [[the_backend] offline]
    } -result {1 1}

test offline-backend-connect-dials-nothing {the backend's connect, what an unlock at start runs, dials no account while offline} \
    {*}$common -body {
        tacky setting set -key offline -value 1
        set a [conn_of a@example.com]
        set before [$a get_connects]
        [the_backend] connect
        tacky conn network_changed
        tacky conn set_online -online 1
        expr {[$a get_connects] - $before}
    } -result 0

# -- push: unregistered on the way offline, enabled again on the way back --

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

test offline-push-disabled-before-the-stream-closes {offline 1 disables every declared push target and closes only once the server answered} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        tacky setting set -key offline -value 1
        set sent [lrange [push_iqs a@example.com] $before end]
        set closedBefore [[conn_of a@example.com] get_closed]
        push_result a@example.com [lindex $sent 0 2]
        list [lmap x $sent {lrange $x 0 1}] $closedBefore [[conn_of a@example.com] get_closed] \
            [llength [tacky push targets -acc a@example.com]]
    } -result {{{disable tok-1}} 0 1 1}

test offline-push-unanswered-does-not-hold-the-stream {a server that never answers the disable does not keep the stream open} \
    {*}$common -body {
        push_up
        tacky setting set -key offline -value 1
        set open [expr {![[conn_of a@example.com] get_closed]}]
        after 2300 {set ::offline_waited 1}
        vwait ::offline_waited
        unset ::offline_waited
        list $open [[conn_of a@example.com] get_closed]
    } -result {1 1}

test offline-push-no-target-closes-at-once {an account without push targets closes at once} \
    {*}$common -body {
        ready a@example.com
        tacky setting set -key offline -value 1
        list [[conn_of a@example.com] get_closed] [llength [push_iqs a@example.com]]
    } -result {1 0}

test offline-push-lifted-meanwhile-keeps-the-stream {offline 0 before the disable is answered keeps the stream and enables the target again} \
    {*}$common -body {
        push_up
        set before [llength [push_iqs a@example.com]]
        tacky setting set -key offline -value 1
        tacky setting set -key offline -value 0
        set sent [lrange [push_iqs a@example.com] $before end]
        push_result a@example.com [lindex $sent 0 2]
        list [[conn_of a@example.com] get_closed] \
            [lmap x [lrange [push_iqs a@example.com] $before end] {lrange $x 0 1}]
    } -result {0 {{disable tok-1} {enable tok-1}}}

test offline-push-enabled-again-at-the-next-session {back online, the first fresh session enables every declared target again; one down when offline began too} \
    {*}$common -body {
        [tacky client b@example.com] push set_target -serviceJid push.example.org -node tok-b
        push_up
        tacky setting set -key offline -value 1
        foreach x [push_iqs a@example.com] { push_result a@example.com [lindex $x 2] }
        set a [llength [push_iqs a@example.com]]
        set b [llength [push_iqs b@example.com]]
        tacky setting set -key offline -value 0
        ready a@example.com
        ready b@example.com
        list [lmap x [lrange [push_iqs a@example.com] $a end] {lrange $x 0 1}] \
            [lmap x [lrange [push_iqs b@example.com] $b end] {lrange $x 0 1}]
    } -result {{{enable tok-1}} {{enable tok-b}}}

cleanupTests
