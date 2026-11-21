# A bind refused with <conflict/> (the resource is already signed in
# elsewhere): the client mints a new resource, persists it, hands it to the
# conn and dials again (client.tcl OnResourceConflict, reached through conn's
# -onresourceconflict).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc juliet@capulet.lit
set common [tacky_env -mock conn -stub-emit 1 -account $acc]

proc the_conn {} { return [tacky client $::acc].conn }
proc conn_dialled {} { set [[the_conn] info vars connected] }

test client-resource-conflict-rerolls-and-redials {a bind conflict gives the conn a fresh, persisted resource and connects again} \
    {*}$common -body {
        set before [[the_conn] cget -resource]
        set [[the_conn] info vars connected] 0
        {*}[[the_conn] cget -onresourceconflict]
        set after [[the_conn] cget -resource]
        list [expr {$after ne $before && $after ne ""}] \
            [expr {$after eq [tacky account resource -acc $acc]}] [conn_dialled]
    } -result {1 1 1}

test client-resource-conflict-twice-gives-two-resources {a second conflict does not hand back the resource the first one minted} \
    {*}$common -body {
        {*}[[the_conn] cget -onresourceconflict]
        set first [[the_conn] cget -resource]
        {*}[[the_conn] cget -onresourceconflict]
        set second [[the_conn] cget -resource]
        list [expr {$first ne $second}] [expr {$second eq [tacky account resource -acc $acc]}]
    } -result {1 1}

# A stream the server ended with <conflict/> for another that bound our
# resource (conn's -onreplaced, the session's resource_replaced): the client
# rerolls and persists the resource, and leaves the redial to the session.
test client-replaced-stream-rerolls-for-the-sessions-own-redial {a stream replaced by another on our resource gives the conn a fresh, persisted resource and dials nothing itself (RV26 H1)} \
    {*}$common -body {
        set before [[the_conn] cget -resource]
        set [[the_conn] info vars connected] 0
        {*}[[the_conn] cget -onreplaced]
        set after [[the_conn] cget -resource]
        list [expr {$after ne $before && $after ne ""}] \
            [expr {$after eq [tacky account resource -acc $acc]}] [conn_dialled]
    } -result {1 1 0}
