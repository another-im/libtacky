# The chat list's pins and unread marks between two devices of one account
# through a real server's sync store (the open tier,
# https://ns.another.im/sync/0; docs/protocol/sync-0.md section 7.4):
# a pin, a move and a mark made on device A arrive on device B; pins made
# on both at once are both kept, which the whole list on a node of its own
# lost; and the move of the old node https://ns.another.im/chatpins/0
# (section 7.5): a list published there the 1.3.10 way, sealed and signed,
# read once by a device that held pins and put into the store, where the
# other device takes it.
#
# An account no other suite uses (clsync; tests/servers/_lib.sh). Device A
# is the `tacky` account, device B a second libtacky client of clsync
# beside it with a store of its own. The chats are rows by a local roster
# item (no contact needed); B keeps a pin of a chat it has no row for in
# its place, so B's pins are read as its working copy (chatlist Pins).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::chatlist_sync_int {

    variable HOST example.local
    variable ME clsync@example.local
    variable B ""
    variable Seq 0
    variable NS_PINS https://ns.another.im/chatpins/0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc newB {} {
        variable B
        variable HOST
        set B [tacky_client [namespace current]::devb -username clsync \
            -password clsyncpass -host $HOST -resource devb-[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $B connect
        waitUntil {[jid resource [$B cget -jid]] ne "" && [$B conn isReady]}
        waitUntil {[dict get [$B sync status] state] eq "ready"} 30000
        settle 2000
    }

    proc setup {} {
        variable HOST
        variable ME
        server_tacky
        set ::tacky_sync::UNREAD_GRACE_MS 3000
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
        tacky account add -acc $ME -password clsyncpass -domain $HOST -username clsync
        tacky account enable -acc $ME
        waitUntil {[dict get [[A] sync status] state] eq "ready"} 30000
        newB
        # A seals the store again to B once B's key is in.
        waitUntil {[[A] sync quiet]}
        settle 1000
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
        set ::tacky_sync::UNREAD_GRACE_MS 120000
    }

    proc A {} { tacky client $::test::chatlist_sync_int::ME }

    # Chats of their own for each case, each a row on $c (a roster item kept
    # here alone).
    proc chats {n} {
        set s [clock microseconds]
        lmap i [lrepeat $n x] { string cat c[incr ::test::chatlist_sync_int::Seq]-$s@example.local }
    }
    proc rows {c jids} {
        foreach jid $jids { $c roster StoreItem [j item -jid $jid -name $jid -subscription both] }
    }

    # $c's pins among $jids, in order.
    proc pins {c jids} { lmap p [$c chatlist Pins] { if {$p ni $jids} continue; set p } }
}

namespace eval ::test::chatlist_sync_int {

test chatlist-sync-int-a-pin-a-move-and-a-mark-reach-the-other-device {pins made on A, then a move, arrive on B in A's order, and a mark A makes arrives on B} \
    -constraints withServer -setup ::test::chatlist_sync_int::setup -cleanup ::test::chatlist_sync_int::cleanup -body {
        variable B
        set jids [chats 3]
        lassign $jids x y z
        rows [A] $jids
        foreach j $jids { [A] chatlist pin -jid $j }
        waitUntil {[pins $B $jids] eq $jids}
        [A] chatlist move -jid $z -place 1
        waitUntil {[pins $B $jids] eq [list $z $x $y]}
        [A] chatlist mark_unread -jid $y -on 1
        waitUntil {[dict exists [$B chatlist Marks] $y]}
        list [expr {[pins $B $jids] eq [list $z $x $y]}] \
            [expr {[dict keys [dict filter [$B chatlist Marks] key {*}$jids]] eq [list $y]}]
    } -result {1 1}

test chatlist-sync-int-pins-made-on-both-at-once-are-both-kept {A and B each pin a chat at the same moment; both devices end up with both pins, in the same order} \
    -constraints withServer -setup ::test::chatlist_sync_int::setup -cleanup ::test::chatlist_sync_int::cleanup -body {
        variable B
        set jids [chats 2]
        lassign $jids p q
        rows [A] $jids
        rows $B $jids
        [A] chatlist pin -jid $p
        $B chatlist pin -jid $q
        waitUntil {[llength [pins [A] $jids]] == 2 && [llength [pins $B $jids]] == 2}
        settle 2000
        list [expr {[pins [A] $jids] eq [pins $B $jids]}] [expr {[lsort [pins [A] $jids]] eq [lsort $jids]}]
    } -result {1 1}

test chatlist-sync-int-the-move-from-an-old-node {a pinned chats list published on the old node the 1.3.10 way is read once by A, which held pins, and put into the store; B takes those pins from the store; nothing goes to the old node again} \
    -constraints withServer -setup ::test::chatlist_sync_int::setup -cleanup ::test::chatlist_sync_int::cleanup -body {
        variable B
        variable NS_PINS
        set a [A]
        set jids [chats 3]
        lassign $jids old1 old2 old3
        rows $a $jids
        # A as it was before 1.3.11: pins of its own, stamped, and an older
        # device's newer list on the node, sealed and signed (by A itself:
        # a device the old rule takes).
        set t0 [expr {[clock microseconds] - 60000000}]
        set t1 [expr {$t0 + 1000000}]
        set xml [::tacky::core::xml::write [j chats -ns $NS_PINS {
            j chat -jid $old2
            j chat -jid $old3
        }]]
        set sealed [$a pte_seal seal $NS_PINS current $t1 $xml verified]
        set ::clsi_pub ""
        $a pubsub publishPrivate $NS_PINS [j item -id current { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions 1] {apply {{st} { set ::clsi_pub [xsearch $st -get @type] }}}
        waitUntil {$::clsi_pub ne ""}
        $a setting set -key sync_moved:chatpin -value 0
        $a setting set -key chatlist_pinned -value [list $old1]
        $a setting set -key chatlist_pinned_ts -value $t0
        $a chatlist DeclareOld
        # A's next session moves the list.
        tacky account disable -acc $::test::chatlist_sync_int::ME
        tacky account enable -acc $::test::chatlist_sync_int::ME
        waitUntil {[$a sync moved chatpin]}
        waitUntil {[pins $B $jids] eq [list $old2 $old3]}
        # The old node holds what it held: nothing was published over it.
        set ::clsi_items ""
        $a iq request -type get -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $NS_PINS
        }] -command {apply {{st} { set ::clsi_items $st }}}
        waitUntil {$::clsi_items ne ""}
        set stamp ""
        foreach it [xsearch $::clsi_items pubsub items item] {
            set stamp [::xmpp::client::pte_seal::stampOf [$a pte_seal pteEnvelope [::xmpp::client::pte::find $it]]]
        }
        list $::clsi_pub [expr {[pins $a $jids] eq [list $old2 $old3]}] \
            [expr {[pins $B $jids] eq [list $old2 $old3]}] [expr {$stamp == $t1}] \
            [expr {[dict get [[$a sync tier open] own_get chatpin/$old2] ts] == $t1}]
    } -result {result 1 1 1 1}

}

cleanupTests
