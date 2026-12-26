# What the backend remembers of the host's lifecycle words (tacky/xmpp/client/installation.tcl `conn
# set_active` / `conn set_online` with no -acc): `active` and `online` read the
# last word back, and it is what a client built later starts from.
# test_lifecycle.tcl shows the fan-out to the live accounts.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# The backend behind the in-process front end.
proc the_backend {} { return [info object namespace ::tacky]::backend }

set common [tacky_env -mock conn -stub-emit 1 -extra-setup {
    tacky account add -acc a@example.com -password pw
    tacky account enable -acc a@example.com
}]

test backend-active-and-online-start-true {a fresh backend takes the host to be in the foreground and on a network} \
    {*}$common -body {
        list [[the_backend] active] [[the_backend] online]
    } -result {1 1}

test backend-active-remembers-set-active {active reads what conn set_active last said, as a 0 or a 1} \
    {*}$common -body {
        tacky conn set_active -active false
        set off [[the_backend] active]
        tacky conn set_active -active yes
        list $off [[the_backend] active] [[the_backend] online]
    } -result {0 1 1}

test backend-online-remembers-set-online {online reads what conn set_online last said, and leaves active alone} \
    {*}$common -body {
        tacky conn set_online -online 0
        set off [[the_backend] online]
        set act [[the_backend] active]
        tacky conn set_online -online 1
        list $off $act [[the_backend] online]
    } -result {0 1 1}

test backend-online-is-kept-when-refused {a set_online that is refused leaves the remembered word as it was} \
    {*}$common -body {
        tacky conn set_online -online 0
        catch {tacky conn set_online -online perhaps}
        [the_backend] online
    } -result 0

test backend-online-without-accounts-still-remembers {with no live account the word is still kept for the first client} \
    -setup {
        tacky_driver create ::tacky -media-backend remote -transfer builtin
    } -cleanup {
        tacky destroy
    } -body {
        set n [tacky conn set_online -online 0]
        list $n [[the_backend] online]
    } -result {0 0}
