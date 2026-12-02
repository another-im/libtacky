# The host process's lifecycle at the JSON seam: `conn suspend`, `conn
# resume`, `conn network_changed` and `conn set_active` with no -acc fan out
# over the enabled accounts that have a client, and reply with how many they
# reached; with -acc they route to that account's conn like any other conn
# method. What each does to a session is connection.tcl's (test_conn.tcl,
# test_conn_peer.tcl) and the session's own (tests/client/test_session_*.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set common [tacky_env -mock conn -stub-emit 1 -extra-setup {
    foreach acc {a@example.com b@example.com c@example.com} {
        tacky account add -acc $acc -password pw
    }
    # a and b are enabled and therefore built; c stays dormant.
    tacky account enable -acc a@example.com
    tacky account enable -acc b@example.com
    proc conn_of {acc} { return [tacky client $acc].conn }
}]

test lifecycle-suspend-fans-out {conn suspend with no -acc suspends every live account and counts them} \
    {*}$common \
    -body {
        set n [tacky conn suspend]
        list $n [[conn_of a@example.com] get_suspended] [[conn_of b@example.com] get_suspended] \
            [tacky account exists -acc c@example.com] [tacky account live_client -acc c@example.com]
    } -result {2 1 1 1 {}}

test lifecycle-suspend-counts-what-it-did {an account already suspended is not counted again} \
    {*}$common \
    -body {
        tacky conn suspend -acc a@example.com
        tacky conn suspend
    } -result 1

test lifecycle-resume-fans-out {conn resume brings back what was suspended} \
    {*}$common \
    -body {
        tacky conn suspend
        set n [tacky conn resume]
        list $n [[conn_of a@example.com] get_resumed] [[conn_of b@example.com] get_resumed] [tacky conn resume]
    } -result {2 1 1 0}

test lifecycle-network-changed-fans-out {conn network_changed reaches every live account} \
    {*}$common \
    -body {
        list [tacky conn network_changed] [[conn_of a@example.com] get_netchanged] [[conn_of b@example.com] get_netchanged]
    } -result {2 1 1}

test lifecycle-set-active-fans-out-and-is-remembered {conn set_active reaches the two live accounts, and one built later inherits it} \
    {*}$common \
    -body {
        set n [tacky conn set_active -active 0]
        tacky account enable -acc c@example.com
        list $n [[conn_of a@example.com] get_active] [[conn_of b@example.com] get_active] \
            [[conn_of c@example.com] get_active]
    } -result {2 0 0 0}

test lifecycle-a-call-holds-the-session-active {while a call holds it (client HoldActive, a voice call's) the session says active whatever the host says; the host's word is said again once the last holder lets go, and `active` stays the host's word throughout} \
    {*}$common \
    -body {
        set cl [tacky client a@example.com]
        set c [conn_of a@example.com]
        set r {}
        $cl HoldActive {muxvoice v@mux.example} 1
        tacky conn set_active -acc a@example.com -active 0
        lappend r [$c get_active] [$cl active]
        $cl HoldActive {matrixrtc !r:example} 1
        $cl HoldActive {muxvoice v@mux.example} 0
        lappend r [$c get_active]
        $cl HoldActive {matrixrtc !r:example} 0
        lappend r [$c get_active] [$cl active]
        $cl HoldActive {muxvoice v@mux.example} 1
        lappend r [$c get_active]
        tacky conn set_active -acc a@example.com -active 1
        $cl HoldActive {muxvoice v@mux.example} 0
        lappend r [$c get_active] [$cl active]
    } -result {1 0 1 0 0 1 1 1}

test lifecycle-set-online-fans-out-and-is-remembered {conn set_online reaches the two live accounts, and one built later inherits it} \
    {*}$common \
    -body {
        set n [tacky conn set_online -online 0]
        tacky account enable -acc c@example.com
        list $n [[conn_of a@example.com] get_online] [[conn_of b@example.com] get_online] \
            [[conn_of c@example.com] get_online]
    } -result {2 0 0 0}

test lifecycle-set-online-needs-a-value {conn set_online without -online is an error, and wants a boolean} \
    {*}$common \
    -body {
        catch {tacky conn set_online} a
        catch {tacky conn set_online -online often} b
        list $a $b
    } -result {{conn set_online: -online is required} {conn set_online: -online must be a boolean, got "often"}}

test lifecycle-set-active-needs-a-value {conn set_active without -active is an error, not a guess} \
    {*}$common \
    -body {
        catch {tacky conn set_active} err
        set err
    } -result {conn set_active: -active is required}

test lifecycle-set-active-wants-a-boolean {conn set_active refuses a non-boolean} \
    {*}$common \
    -body {
        catch {tacky conn set_active -active sometimes} err
        set err
    } -result {conn set_active: -active must be a boolean, got "sometimes"}

test lifecycle-acc-routes-to-one {with -acc each method reaches that account alone} \
    {*}$common \
    -body {
        set r [tacky conn suspend -acc b@example.com]
        list $r [[conn_of a@example.com] get_suspended] [[conn_of b@example.com] get_suspended]
    } -result {1 0 1}

test lifecycle-other-conn-methods-still-need-acc {a per-account conn method without -acc is refused as before} \
    {*}$common \
    -body {
        catch {tacky conn pull -event <State>} err
        set err
    } -match glob -result {*key "-acc" not known in dictionary*}

