# XEP-0501 stories' viewed state kept in step with the account's other
# devices (stories.tcl, since 1.3.0): mark_viewed publishes the sealed list
# https://ns.another.im/stories-viewed/0 (docs/protocol/stories-viewed-0.md) as the
# chat list's marks go (test_chatunread.tcl), a newer list from another own
# device joined to ours by union, an expired or junk entry left out, ours
# sent back up when it holds one the list lacks, and the node read once
# the account has stories about.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_VIEWED https://ns.another.im/stories-viewed/0
set SN urn:xmpp:pubsub-social-feed:stories:0

set sv_env [tacky_env -mock conn -account $acc -extra-setup {
    $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
} -extra-cleanup {
    ::drafts_h::cleanup
}]

proc sv_stored {} { ::drafts_srv item $::acc $::NS_VIEWED current }

# {jid id ...} of the stored list as device $o opens it.
proc sv_opened {o} {
    set node [::tacky::core::xml::parse [::drafts_h::open $::NS_VIEWED [sv_stored] $o]]
    set out {}
    foreach c [dict get $node children] { lappend out [xsearch $c -get @jid] [xsearch $c -get @id] }
    list [dict get $node tag] [dict get $node ns] $out
}

proc sv_from_other {o ts entries} {
    set xml [::tacky::core::xml::write [j stories -ns $::NS_VIEWED {
        foreach {jid id at} $entries { j story -jid $jid -id $id -expires $at }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_VIEWED current $ts $xml
}

proc sv_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_VIEWED} { incr n }
    }
    return $n
}

proc sv_viewed {} { set [$::_client.stories info vars Viewed] }

test stories-viewed-the-node-is-advertised {our caps name https://ns.another.im/stories-viewed/0+notify, so our other devices' lists come} \
    {*}$sv_env -body {
        expr {"$::NS_VIEWED+notify" in [xsearch [$::_client caps BuildQueryNode] feature -gather @var]}
    } -result 1

test stories-viewed-a-view-is-published-sealed {mark_viewed puts the view on the node as one private item sealed to this device and a trusted own device, with its story's expiry; marking it again publishes nothing} \
    {*}$sv_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client stories mark_viewed -jid alice@example.com -id s1
        ::drafts_h::settle $acc
        set item [sv_stored]
        set n [sv_publishes]
        $::_client stories mark_viewed -jid alice@example.com -id s1
        ::drafts_h::settle $acc
        set at [dict get [sv_viewed] {alice@example.com s1}]
        list [dict get [::drafts_h::inner $item] ns] [sv_opened $other] \
            [expr {$at > [clock seconds]}] [expr {[sv_publishes] == $n}]
    } -result {https://ns.another.im/sealed/1 {stories https://ns.another.im/stories-viewed/0 {alice@example.com s1}} 1 1}

test stories-viewed-another-devices-list-is-joined-to-ours {a newer list another own device sealed and signed adds its views here (a story kept here shows viewed), leaves out an expired entry and one that is no bare JID, keeps ours, and sends ours back up since the list lacked it} \
    {*}$sv_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        $::_client stories mark_viewed -jid alice@example.com -id mine
        ::drafts_h::settle $acc
        set Seen [$::_client.stories info vars Seen]
        set now [clock seconds]
        dict set $Seen {alice@example.com s2} [dict create id s2 jid alice@example.com url https://x/s2 \
            mime image/jpeg caption {} published $now expires [expr {$now + 3600}] viewed 0]
        $::_client conn clear
        set ts [expr {[clock microseconds] + 5000000}]
        ::drafts_h::event $::_client $acc $::NS_VIEWED current [sv_from_other $other $ts [list \
            alice@example.com s2 [expr {$now + 3600}] \
            alice@example.com old [expr {$now - 10}] \
            alice@example.com/phone s3 [expr {$now + 3600}]]]
        ::drafts_h::settle $acc
        list [lsort [dict keys [sv_viewed]]] [dict get [set $Seen] {alice@example.com s2} viewed] \
            [expr {[sv_publishes] > 0}] [lsort -stride 2 [lindex [sv_opened $other] 2]]
    } -result {{{alice@example.com mine} {alice@example.com s2}} 1 1 {alice@example.com mine alice@example.com s2}}

test stories-viewed-an-older-list-changes-nothing {a list stamped no newer than ours is not applied} \
    {*}$sv_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        $::_client stories mark_viewed -jid alice@example.com -id mine
        set ts [$::_client.stories viewedTs]
        ::drafts_h::event $::_client $acc $::NS_VIEWED current [sv_from_other $other [expr {$ts - 1}] \
            [list alice@example.com s9 [expr {[clock seconds] + 3600}]]]
        ::drafts_h::settle $acc
        dict keys [sv_viewed]
    } -result {{alice@example.com mine}}

test stories-viewed-the-node-is-read-once-stories-are-about {an account with no stories asks nothing of the node at a connect; one with a view kept reads it, and a newer list there is joined} \
    {*}$sv_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set asked 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $::NS_VIEWED} { incr asked }
        }
        $::_client stories mark_viewed -jid alice@example.com -id mine
        ::drafts_h::settle $acc
        set ts [expr {[clock microseconds] + 60000000}]
        ::drafts_srv put $acc $::NS_VIEWED current [sv_from_other $other $ts \
            [list alice@example.com s5 [expr {[clock seconds] + 3600}] alice@example.com mine [expr {[clock seconds] + 3600}]]]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list $asked [lsort [dict keys [sv_viewed]]]
    } -result {0 {{alice@example.com mine} {alice@example.com s5}}}

cleanupTests
