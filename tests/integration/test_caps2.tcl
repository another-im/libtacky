# XEP-0390 Entity Capabilities 2.0 between two accounts on the real server
# (since 1.2.0): each one's presence carries its caps 2.0 hash set beside
# the XEP-0115 ver, the other asks the hash node through the server, checks
# the answer hashes to it and keeps it, so the presence entry's client is
# the caps 2.0 one (node urn:xmpp:caps, key sha-256.HASH) and holds the
# features a call or a transfer is decided by.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::caps2_int {
    variable HOST "example.local"
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        set seen [expect_events {
            {presence <Changed> -acc romeo@example.local -jid juliet@example.local}
            {presence <Changed> -acc juliet@example.local -jid romeo@example.local}
        }]
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
        }
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        await_sole_device $ROMEO $JULIET
        await_sole_device $JULIET $ROMEO
    }

    proc cleanup {} { server_tacky_destroy }

    # What $acc holds of $peer's one live device: {node ver has_caps2}.
    proc seen {acc peer} {
        set own [jid resource [[tacky client $peer] cget -jid]]
        set info [dict get [[tacky client $acc] presence resources -jid $peer] $own client]
        list [dict get $info node] [regexp {^sha-256\.[A-Za-z0-9+/]+=*$} [dict get $info ver]] \
            [expr {"urn:xmpp:caps" in [dict get $info features]}]
    }
}

test caps2-integration-each-resolves-the-other-by-caps2 \
    {on the server each account resolves the other's device by its caps 2.0 sha-256 hash, verified, and the features say urn:xmpp:caps} \
    -constraints withServer \
    -setup { ::test::caps2_int::setup } -cleanup { ::test::caps2_int::cleanup } -body {
        list [::test::caps2_int::seen $::test::caps2_int::ROMEO $::test::caps2_int::JULIET] \
             [::test::caps2_int::seen $::test::caps2_int::JULIET $::test::caps2_int::ROMEO]
    } -result {{urn:xmpp:caps 1 1} {urn:xmpp:caps 1 1}}

test caps2-integration-our-hash-node-is-answered-through-the-server \
    {a disco#info to romeo's urn:xmpp:caps#sha-256 node, from juliet through the server, is romeo's own answer and hashes to it} \
    -constraints withServer \
    -setup { ::test::caps2_int::setup } -cleanup { ::test::caps2_int::cleanup } -body {
        set r [tacky client $::test::caps2_int::ROMEO]
        set j [tacky client $::test::caps2_int::JULIET]
        set set [dict get [$r caps own] hashes]
        set node [::tacky::caps2::node sha-256 [dict get $set sha-256]]
        set ::test::caps2_int::answer ""
        $j iq request -type get -to [$r cget -jid] \
            -payload [j query -ns http://jabber.org/protocol/disco#info -node $node] \
            -command {apply {{s} { set ::test::caps2_int::answer $s }}}
        if {$::test::caps2_int::answer eq ""} { vwait ::test::caps2_int::answer }
        set q [xsearch $::test::caps2_int::answer query -ns http://jabber.org/protocol/disco#info -get node]
        list [xsearch $::test::caps2_int::answer -get @type] [expr {[xsearch $q -get @node] eq $node}] \
            [::tacky::caps2::verify $q sha-256 [dict get $set sha-256]]
    } -result {result 1 1}

cleanupTests
