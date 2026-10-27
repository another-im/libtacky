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

cleanupTests
