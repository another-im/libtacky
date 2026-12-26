# tacky_omemo's device lists and bundle fetches: which item of a device list
# node is the list, whose events count, how many bundle fetches are out at
# once, the device id a fresh identity may take, and our own devices that are
# gone. The harness (omemo_harness.tcl) plays the client and the PEP service;
# the peer and our other devices are omemo_test_peers.
#
# JIDs follow test_omemo.tcl: juliet@capulet.lit is the account under test,
# romeo@montague.lit the peer.
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::omdev {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable RDEV    4242
    variable NS_EVENT http://jabber.org/protocol/pubsub#event
    variable events {}
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omdev::JULIET
    set ::R [omemo_peer $::test::omdev::ROMEO $::test::omdev::RDEV]
    set ::test::omdev::events {}
} -cleanup {
    ::test::omdev::cleanup
}]

# One cleanup for every test (see test_omemo.tcl): whatever a test made
# beyond the common set, and the module variables a test may have turned.
proc ::test::omdev::cleanup {} {
    foreach v {::R ::J2} {
        if {[info exists $v]} { catch {[set $v] destroy} }
    }
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::J2 ::got
    array unset ::test::omdev::answered
    set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 10000
    set ::xmpp::client::omemo::MAX_BUNDLE_FETCHES 8
    set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 5000
    set ::xmpp::client::omemo::LIST_RETRY_MS 5000
    set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 60000
    set ::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS 2000
    set ::xmpp::client::omemo::OWN_KEX_SILENT_DAYS 7
    set ::xmpp::client::omemo::DOMAIN_DOWN_MS 600000
    set ::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS 3000
    ::test::omdev::realDraws
    tacky::clock thaw -drop
}

# Have the device id draws come out as $ids, in order (a draw past them is
# the module's own); realDraws puts the real proc back.
proc ::test::omdev::draws {ids} {
    set ::test::omdev::drawIds $ids
    if {[info commands ::xmpp::client::omemo::realDrawDeviceId] eq ""} {
        rename ::xmpp::client::omemo::drawDeviceId ::xmpp::client::omemo::realDrawDeviceId
    }
    proc ::xmpp::client::omemo::drawDeviceId {} {
        if {![llength $::test::omdev::drawIds]} { return [realDrawDeviceId] }
        set ::test::omdev::drawIds [lassign $::test::omdev::drawIds id]
        return $id
    }
}
proc ::test::omdev::realDraws {} {
    if {[info commands ::xmpp::client::omemo::realDrawDeviceId] eq ""} return
    rename ::xmpp::client::omemo::drawDeviceId {}
    rename ::xmpp::client::omemo::realDrawDeviceId ::xmpp::client::omemo::drawDeviceId
}

# ---- helpers ------------------------------------------------------------------

proc ::test::omdev::settle {} {
    variable JBARE
    for {set i 0} {$i < 40} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}

proc ::test::omdev::up {} { c ready; settle }

proc ::test::omdev::errcode {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $::errorCode }
    return OK
}

proc ::test::omdev::pause {ms} {
    set ::test::omdev::tick 0
    after $ms {set ::test::omdev::tick 1}
    vwait ::test::omdev::tick
}

# The bundle fetch deadlines on a clock of the test's own. A test that
# measured them against the wall clock, with the server's answers paced by
# real pauses, failed about one run in three on a loaded machine: a 50 ms
# pause that took 300 ms put the fetches past a deadline they would never
# reach in the time the test meant. virtualDeadlines freezes the process's
# clock (tacky::clock), so every timer of the library (the fetch deadlines,
# the device list retries) waits on it; advance moves it and runs the timers
# it passed, in the order they fall due. The fixture thaws it.
proc ::test::omdev::virtualDeadlines {} {
    if {![tacky::clock frozen]} { tacky::clock freeze }
}
proc ::test::omdev::advance {ms} {
    update
    tacky::clock advance $ms
}

# Written IQ fetches (pubsub items) of $node, to $jid.
proc ::test::omdev::fetchesOf {jid node} {
    variable JBARE
    set n 0
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        set to [xsearch $s -get @to]
        if {$to ne $jid && !($to eq "" && $jid eq $JBARE)} continue
        if {[xsearch $s pubsub items -get @node] eq $node} { incr n }
    }
    return $n
}

# Written IQs of any kind addressed to $jid.
proc ::test::omdev::iqsTo {jid} {
    set n 0
    foreach s [c written] {
        if {[dict get $s tag] eq "iq" && [xsearch $s -get @to] eq $jid} { incr n }
    }
    return $n
}

proc ::test::omdev::watch {event} {
    c bus subscribe test-$event $event [list apply {{event args} {
        lappend ::test::omdev::events [list $event {*}$args]
    }} $event]
}
proc ::test::omdev::busEvents {event} {
    lmap e $::test::omdev::events {
        if {[lindex $e 0] ne $event} continue
        lrange $e 1 end
    }
}

# A list of $devices under profile $p, as the payload of an item.
proc ::test::omdev::listNode {p devices} {
    ::xmpp::client::omemo::deviceListToNode $p $devices
}

# What the server holds as $jid's list under $p (the item `current`).
proc ::test::omdev::served {jid p} {
    set node [srv item $jid [::xmpp::client::omemo::devicesNode $p] current]
    if {$node eq ""} { return {} }
    lsort -integer [::xmpp::client::omemo::deviceListFromNode $node]
}

# A PEP event from $from, its <event/> holding $inner (an <items/>, a
# <purge/>, ...). `dnode $p` names the device list node of profile $p.
proc ::test::omdev::event {from inner} {
    variable JULIET; variable NS_EVENT
    j message -from $from -to $JULIET {
        j event -ns $NS_EVENT { j #as-is $inner }
    }
}
proc ::test::omdev::dnode {p} { ::xmpp::client::omemo::devicesNode $p }

# Romeo's keys on the server under $p, his list being $devices.
proc ::test::omdev::romeoOffers {p {devices ""}} {
    variable ROMEO; variable RDEV
    if {$devices eq ""} { set devices [list $RDEV] }
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current [listNode $p $devices]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $RDEV] [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}

# ---- which item is the list -------------------------------------------------------

test omemo-devicelist-prefers-the-current-item {of two items on a device list node, the one with id current is the list, wherever it stands} \
    {*}$common -body {
        ::test::omdev::up
        set node [::xmpp::client::omemo::devicesNode legacy]
        # An older item under another id, first on the node, then the list.
        srv put $::test::omdev::ROMEO $node 5c0ffee [::test::omdev::listNode legacy {111 222}]
        ::test::omdev::romeoOffers legacy
        catch {c omemo encrypt $::test::omdev::ROMEO x}
        ::test::omdev::settle
        list [c omemo device_list -jid $::test::omdev::ROMEO] \
            [::test::omdev::fetchesOf $::test::omdev::ROMEO [::xmpp::client::omemo::bundlesNode legacy 111]] \
            [::test::omdev::errcode {c omemo encrypt $::test::omdev::ROMEO x}]
    } -result {4242 0 OK}

test omemo-devicelist-opaque-item-id-is-read {a list published under an item id other than current is read when the node has no current} \
    {*}$common -body {
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        ::test::omdev::up
        srv put $::test::omdev::ROMEO [::xmpp::client::omemo::devicesNode $p] 2026-10-01T10:00:00Z \
            [::test::omdev::listNode $p {4242 4243}]
        c omemo prepare_chat -jid $::test::omdev::ROMEO
        ::test::omdev::settle
        lsort -integer [c omemo device_list -jid $::test::omdev::ROMEO]
    } -result {4242 4243}

test omemo-devicelist-event-prefers-the-current-item {a +notify carrying two items applies the one with id current} \
    {*}$common -body {
        ::test::omdev::up
        c feed [::test::omdev::event $::test::omdev::ROMEO [j items -node [::test::omdev::dnode legacy] {
            j item -id old { j #as-is [::test::omdev::listNode legacy {111}] }
            j item -id current { j #as-is [::test::omdev::listNode legacy {4242}] }
        }]]
        c omemo device_list -jid $::test::omdev::ROMEO
    } -result 4242

test omemo-devicelist-retraction-is-not-an-empty-list {a retraction of our own list is read back from the node, not republished with this device alone} \
    {*}$common -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        foreach p {legacy v2} {
            srv put $::test::omdev::JBARE [::xmpp::client::omemo::devicesNode $p] current \
                [::test::omdev::listNode $p [list $dev 777]]
            c feed [::test::omdev::event $::test::omdev::JBARE [j items -node [::test::omdev::dnode $p] {
                j retract -id old
            }]]
        }
        ::test::omdev::settle
        set want [lsort -integer [list $dev 777]]
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq $want}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq $want}] \
            [expr {[lsort -integer [c omemo device_list -jid $::test::omdev::JBARE]] eq $want}]
    } -result {1 1 1}

test omemo-devicelist-payloadless-event-refetches {a +notify without its payload fetches the list rather than emptying the peer's} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::romeoOffers legacy {4242 4243}
        c omemo prepare_chat -jid $::test::omdev::ROMEO
        ::test::omdev::settle
        c clear
        c feed [::test::omdev::event $::test::omdev::ROMEO [j items -node [::test::omdev::dnode legacy] {
            j item -id current
        }]]
        set during [lsort -integer [c omemo device_list -jid $::test::omdev::ROMEO]]
        ::test::omdev::settle
        list $during [::test::omdev::fetchesOf $::test::omdev::ROMEO [::xmpp::client::omemo::devicesNode legacy]]
    } -result {{4242 4243} 1}


# ---- whose events count -------------------------------------------------------------

test omemo-devicelist-event-from-a-service-is-ignored {a device list event from a JID without a localpart (the domain's pubsub service) is no contact's: nothing recorded, no bundle fetched} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::watch omemo:<Devicelist>
        c clear
        foreach from {pubsub.capulet.lit capulet.lit} {
            c feed [::test::omdev::event $from [j items -node [::test::omdev::dnode legacy] {
                j item -id current { j #as-is [::test::omdev::listNode legacy {11 12}] }
            }]]
        }
        ::test::omdev::settle
        list [c omemo device_list -jid pubsub.capulet.lit] [c omemo device_list -jid capulet.lit] \
            [::test::omdev::iqsTo pubsub.capulet.lit] [::test::omdev::iqsTo capulet.lit] \
            [llength [::test::omdev::busEvents omemo:<Devicelist>]]
    } -result {{} {} 0 0 0}

test omemo-devicelist-event-from-our-account-still-counts {our own account's event, from the bare JID or with no from at all, is still applied} \
    {*}$common -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set out {}
        foreach from [list $::test::omdev::JBARE ""] other {31 32} {
            set ev [::test::omdev::event $from [j items -node [::test::omdev::dnode legacy] {
                j item -id current { j #as-is [::test::omdev::listNode legacy [list $dev $other]] }
            }]]
            if {$from eq ""} { dict unset ev attrs from }
            c feed $ev
            lappend out [expr {[lsort -integer [c omemo device_list -jid $::test::omdev::JBARE]]
                eq [lsort -integer [list $dev $other]]}]
        }
        set out
    } -result {1 1}

# ---- bundle fetches, paced --------------------------------------------------------

# A server that answers at most $n of the client's IQs every $ms, oldest
# first, for $rounds rounds -- a PEP service working through a backlog. The
# $ms are on the test's clock (virtualDeadlines, called before the first
# fetch), so nothing depends on how fast the machine is. The most bundle
# fetches the client had unanswered at once is left in ::test::omdev::peak.
proc ::test::omdev::slowServe {n ms rounds} {
    variable JBARE
    # A deadline set before this would still run on the wall clock.
    if {![tacky::clock frozen]} {
        error "slowServe: call virtualDeadlines before the first fetch"
    }
    set ::test::omdev::peak 0
    for {set r 0} {$r < $rounds} {incr r} {
        set open {}
        foreach s [c written] {
            if {[dict get $s tag] ne "iq"} continue
            set id [xsearch $s -get @id]
            if {[info exists ::test::omdev::answered($id)]} continue
            lappend open $s
        }
        set fetches [llength [lmap s $open {
            if {![string match *bundles* [xsearch $s pubsub items -get @node]]} continue
            set s
        }]]
        if {$fetches > $::test::omdev::peak} { set ::test::omdev::peak $fetches }
        foreach s [lrange $open 0 $n-1] {
            set ::test::omdev::answered([xsearch $s -get @id]) 1
            set to [xsearch $s -get @to]
            set reply [srv Reply $s [expr {$to eq "" ? $JBARE : [jid bare $to]}]]
            if {$reply ne ""} { c feed $reply }
        }
        advance $ms
    }
}

# Romeo with $count devices on his legacy list, each with a bundle of its own.
proc ::test::omdev::romeoMany {count} {
    variable ROMEO
    set devs {}
    for {set i 1} {$i <= $count} {incr i} {
        set d [expr {5000 + $i}]
        lappend devs $d
        set acct [omemo_peer $ROMEO $d]
        srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $d] current \
            [::xmpp::client::omemo::bundleToNode [$acct bundle legacy]]
        $acct destroy
    }
    srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current [listNode legacy $devs]
    return $devs
}

test omemo-bundle-fetches-are-paced-and-a-send-waits-for-all {with forty devices to fetch and a server answering two at a time, no more than MAX_BUNDLE_FETCHES are out at once, none times out, and the send retried at omemo:<SessionReady> reaches every device} \
    {*}$common -body {
        ::test::omdev::virtualDeadlines
        ::test::omdev::up
        set devs [::test::omdev::romeoMany 40]
        array unset ::test::omdev::answered
        foreach s [c written] { set ::test::omdev::answered([xsearch $s -get @id]) 1 }
        set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 600
        # What message.tcl does with a parked row: try again at
        # <SessionReady>, and send once encrypt no longer says NOT_READY.
        set ::got {}
        c bus subscribe test-retry omemo:<SessionReady> [list apply {{args} {
            if {$::got ne ""} return
            if {![catch {c omemo encrypt $::test::omdev::ROMEO "to all of them"} node]} {
                set ::got [xsearch $node header key -gather @rid]
            }
        }}]
        set first [::test::omdev::errcode {c omemo encrypt $::test::omdev::ROMEO x}]
        # Two answers every 50 ms: forty sent at once would take a second to
        # answer, and half would miss the 600 ms deadline; eight at a time,
        # each waits some 200 ms.
        ::test::omdev::slowServe 2 50 30
        list $first [expr {$::test::omdev::peak <= $::xmpp::client::omemo::MAX_BUNDLE_FETCHES}] \
            [llength [lmap d $devs { if {$d ni $::got} continue; set d }]]
    } -result {TACKY_OMEMO_NOT_READY 1 40}

test omemo-bundle-fetch-for-a-send-jumps-the-queue {a device a send is waiting for is fetched before the warm-ups queued ahead of it} \
    {*}$common -body {
        ::test::omdev::virtualDeadlines
        ::test::omdev::up
        set ::xmpp::client::omemo::MAX_BUNDLE_FETCHES 1
        c clear
        foreach d {901 902 903} {
            c omemo FetchBundle nurse@capulet.lit $d legacy [list apply {args {}}]
        }
        c omemo FetchBundle $::test::omdev::ROMEO 4242 legacy [list apply {args {}}] 1
        ::test::omdev::settle
        lmap s [c written] {
            if {[dict get $s tag] ne "iq"} continue
            set n [xsearch $s pubsub items -get @node]
            if {![string match *bundles* $n]} continue
            list [xsearch $s -get @to] [lindex [split $n :] end]
        }
    } -result {{nurse@capulet.lit 901} {romeo@montague.lit 4242} {nurse@capulet.lit 902} {nurse@capulet.lit 903}}

test omemo-bundle-fetch-deadline-runs-from-the-send {a fetch queued behind a slow one does not time out while it waits its turn} \
    {*}$common -body {
        ::test::omdev::virtualDeadlines
        ::test::omdev::up
        ::test::omdev::romeoMany 5
        set ::xmpp::client::omemo::MAX_BUNDLE_FETCHES 1
        set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 400
        set ::got {}
        array unset ::test::omdev::answered
        foreach s [c written] { set ::test::omdev::answered([xsearch $s -get @id]) 1 }
        foreach d {5001 5002 5003 5004 5005} {
            c omemo FetchBundle $::test::omdev::ROMEO $d legacy \
                [list apply {{jid dev p ok} {lappend ::got $dev $ok}}]
        }
        # One answer every 150 ms: the fifth would be answered at 600 ms,
        # past the deadline, had all five gone out together.
        ::test::omdev::slowServe 1 150 7
        set ::got
    } -result {5001 1 5002 1 5003 1 5004 1 5005 1}

# ---- warm-up fetches: only devices never seen -------------------------------------

# Romeo's list under $p as a +notify, naming $devices; his list under the
# other profile, empty.
proc ::test::omdev::romeoNotifies {p devices} {
    variable ROMEO
    foreach q $::xmpp::client::omemo::PROFILES {
        set ds [expr {$q eq $p ? $devices : {}}]
        c feed [event $ROMEO [j items -node [dnode $q] {
            j item -id current { j #as-is [::test::omdev::listNode $q $ds] }
        }]]
    }
    settle
}

test omemo-warm-skips-known-devices {a device list arriving fetches the bundle of a device never seen, not that of one whose key we hold without a session, on this connection or the next} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::romeoOffers legacy
        set rdev $::test::omdev::RDEV
        set bn [::xmpp::client::omemo::bundlesNode legacy $rdev]
        set nn [::xmpp::client::omemo::bundlesNode legacy 4243]
        ::test::omdev::romeoNotifies legacy [list $rdev]
        set first [::test::omdev::fetchesOf $::test::omdev::ROMEO $bn]
        set fp [expr {[c omemo Fingerprint $::test::omdev::ROMEO $rdev] ne ""}]
        # The list again, with a device new to us.
        c clear
        ::test::omdev::romeoNotifies legacy [list $rdev 4243]
        set again [list [::test::omdev::fetchesOf $::test::omdev::ROMEO $bn] \
            [::test::omdev::fetchesOf $::test::omdev::ROMEO $nn]]
        # A new connection: lists and bundles are not kept, rows are.
        c disconnect
        c clear
        ::test::omdev::up
        ::test::omdev::romeoNotifies legacy [list $rdev]
        set next [::test::omdev::fetchesOf $::test::omdev::ROMEO $bn]
        # A send still has its bundle fetched, and reaches the device.
        c clear
        set sent [::test::omdev::errcode {c omemo encrypt $::test::omdev::ROMEO x}]
        ::test::omdev::settle
        list $first $fp $again $next $sent [::test::omdev::fetchesOf $::test::omdev::ROMEO $bn] \
            [::test::omdev::errcode {c omemo encrypt $::test::omdev::ROMEO x}]
    } -result {1 1 {0 1} 0 TACKY_OMEMO_NOT_READY 1 OK}

test omemo-warm-fetches-a-known-device-under-a-new-profile {a device known under 0.3 alone that lists itself under :2 has its :2 bundle fetched once: it has not shown it speaks :2} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::romeoOffers legacy
        ::test::omdev::romeoOffers v2
        set rdev $::test::omdev::RDEV
        ::test::omdev::romeoNotifies legacy [list $rdev]
        set before [dict get [lindex [c omemo Devices $::test::omdev::ROMEO] 0] proven]
        c clear
        ::test::omdev::romeoNotifies v2 [list $rdev]
        set v2n [::xmpp::client::omemo::bundlesNode v2 $rdev]
        set fetched [::test::omdev::fetchesOf $::test::omdev::ROMEO $v2n]
        c clear
        ::test::omdev::romeoNotifies v2 [list $rdev]
        list $before $fetched [lsort [dict get [lindex [c omemo Devices $::test::omdev::ROMEO] 0] proven]] \
            [::test::omdev::fetchesOf $::test::omdev::ROMEO $v2n]
    } -result {legacy 1 {legacy v2} 0}

# ---- a peer's bundle that is not there yet ------------------------------------------

# Romeo's list under the first profile names his device, whose bundle is not
# on the server yet (a fresh account whose list went out first), and its
# +notify reaches us: the warm-up fetch is told item-not-found.
proc ::test::omdev::romeoListsBeforeHisBundle {} {
    variable ROMEO; variable RDEV
    set p [lindex $::xmpp::client::omemo::PROFILES 0]
    srv put $ROMEO [dnode $p] current [listNode $p [list $RDEV]]
    c feed [event $ROMEO [j items -node [dnode $p] {
        j item -id current { j #as-is [::test::omdev::listNode $p [list $::test::omdev::RDEV]] }
    }]]
    # His other list, empty: known, so a send waits for nothing else.
    foreach q [lrange $::xmpp::client::omemo::PROFILES 1 end] {
        c feed [event $ROMEO [j items -node [dnode $q] {
            j item -id current { j #as-is [::test::omdev::listNode $q {}] }
        }]]
    }
    settle
    return $p
}

# The devices a send to Romeo is keyed for, or the error code it raised.
proc ::test::omdev::sendToRomeo {} {
    if {[catch {c omemo encrypt_message $::test::omdev::ROMEO "hello"} nodes]} { return $::errorCode }
    set rids {}
    foreach node $nodes {
        lappend rids {*}[xsearch $node header key -gather @rid] {*}[xsearch $node header keys key -gather @rid]
    }
    expr {$::test::omdev::RDEV in $rids ? "to $::test::omdev::RDEV" : "not to him"}
}

test omemo-peer-bundle-published-after-its-list-still-gets-the-send {a peer device whose bundle was not there when its list arrived, and is published just after, is fetched again by the send that finds no one else, and the send goes out encrypted to it} \
    {*}$common -body {
        ::test::omdev::up
        set p [::test::omdev::romeoListsBeforeHisBundle]
        ::test::omdev::romeoOffers $p
        set first [::test::omdev::sendToRomeo]
        ::test::omdev::settle
        list $first [::test::omdev::sendToRomeo] \
            [::test::omdev::fetchesOf $::test::omdev::ROMEO \
                [::xmpp::client::omemo::bundlesNode $p $::test::omdev::RDEV]]
    } -result {TACKY_OMEMO_NOT_READY {to 4242} 2}

test omemo-peer-bundle-not-there-is-asked-for-again-shortly {a peer device's bundle the server said is not there is fetched again a little later, unasked, and a send then goes out at once} \
    {*}$common -body {
        set ::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS 40
        ::test::omdev::up
        set p [::test::omdev::romeoListsBeforeHisBundle]
        ::test::omdev::romeoOffers $p
        ::test::omdev::pause 80
        ::test::omdev::settle
        list [::test::omdev::fetchesOf $::test::omdev::ROMEO \
                [::xmpp::client::omemo::bundlesNode $p $::test::omdev::RDEV]] \
            [::test::omdev::sendToRomeo]
    } -result {2 {to 4242}}

test omemo-peer-bundle-still-missing-fails-the-send-after-one-more-try {a send whose only peer device still has no bundle when it asks again fails, and does not ask a third time} \
    {*}$common -body {
        ::test::omdev::up
        set p [::test::omdev::romeoListsBeforeHisBundle]
        set first [::test::omdev::sendToRomeo]
        ::test::omdev::settle
        set second [::test::omdev::sendToRomeo]
        ::test::omdev::settle
        list $first $second [::test::omdev::fetchesOf $::test::omdev::ROMEO \
            [::xmpp::client::omemo::bundlesNode $p $::test::omdev::RDEV]]
    } -result {TACKY_OMEMO_NOT_READY TACKY_OMEMO_TERMINAL 2}

# ---- a fresh device id --------------------------------------------------------------


test omemo-new-device-id-on-the-legacy-list-is-drawn-again {a fresh identity draws again over an id on our 0.3 list, publishes its bundle under both profiles, and joins both lists} \
    {*}$common -body {
        srv put $::test::omdev::JBARE [::test::omdev::dnode legacy] current [::test::omdev::listNode legacy {777}]
        srv put $::test::omdev::JBARE [::test::omdev::dnode v2] current [::test::omdev::listNode v2 {888}]
        ::test::omdev::draws {777 999}
        ::test::omdev::up
        set bundles [lmap pub [srv publishes] {
            lassign $pub jid node
            if {![string match *bundles* $node]} continue
            set node
        }]
        list [c omemo device_id] $bundles \
            [::test::omdev::served $::test::omdev::JBARE legacy] \
            [::test::omdev::served $::test::omdev::JBARE v2]
    } -result [list 999 [list [::xmpp::client::omemo::bundlesNode v2] [::xmpp::client::omemo::bundlesNode legacy 999]] \
        {777 999} {888 999}]

test omemo-new-device-id-on-the-v2-list-is-drawn-again {a fresh identity draws again over an id on our :2 list} \
    {*}$common -body {
        srv put $::test::omdev::JBARE [::test::omdev::dnode v2] current [::test::omdev::listNode v2 {888}]
        ::test::omdev::draws {888 999}
        ::test::omdev::up
        list [c omemo device_id] [::test::omdev::served $::test::omdev::JBARE v2]
    } -result {999 {888 999}}

test omemo-new-device-waits-for-both-lists {a fresh identity is made only once both of our lists have answered, and encrypt says NOT_READY until then} \
    {*}$common -body {
        c ready
        update
        set before [list [c omemo device_id] [::test::omdev::errcode {c omemo encrypt $::test::omdev::ROMEO x}]]
        ::test::omdev::settle
        list $before [expr {[c omemo device_id] > 0}]
    } -result {{0 TACKY_OMEMO_NOT_READY} 1}

test omemo-new-device-retries-a-list-that-failed {a fresh identity whose own list fetch failed for a passing reason asks again, and is made once it can check} \
    {*}$common -body {
        # The :2 list, the first profile spoken.
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 50
        srv put $::test::omdev::JBARE [::test::omdev::dnode $p] current [::test::omdev::listNode $p {888}]
        ::test::omdev::draws {888 999}
        c ready
        update
        # The server fails the list fetch with a hiccup, not item-not-found.
        foreach s [c written] {
            if {[xsearch $s pubsub items -get @node] ne [::test::omdev::dnode $p]} continue
            c feed [j iq -type error -id [xsearch $s -get @id] {
                j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        ::test::omdev::settle
        set during [c omemo device_id]
        ::test::omdev::pause 120
        ::test::omdev::settle
        list $during [c omemo device_id] [::test::omdev::served $::test::omdev::JBARE $p]
    } -result {0 999 {888 999}}

test omemo-new-device-publishes-its-bundle-before-its-list {a fresh identity's device goes onto our lists only once its bundle is published, so a peer told of it by the list finds the bundle} \
    {*}$common -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set order [lmap pub [srv publishes] {
            lassign $pub jid node
            set node
        }]
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            set b [lsearch -exact $order [::xmpp::client::omemo::bundlesNode $p $dev]]
            set l [lsearch -exact $order [::test::omdev::dnode $p]]
            lappend out [expr {$b >= 0 && $l > $b}]
        }
        set out
    } -result [lrepeat [llength $::xmpp::client::omemo::PROFILES] 1]

test omemo-new-device-list-waits-for-an-unanswered-bundle-publish {while the new device's bundle publish is unanswered its list is not published, and it goes out once the bundle is} \
    {*}$common -body {
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        ::test::omdev::draws {999}
        srv hold [::xmpp::client::omemo::bundlesNode $p 999]
        ::test::omdev::up
        set before [list [c omemo device_id] [::test::omdev::served $::test::omdev::JBARE $p]]
        srv unhold [::xmpp::client::omemo::bundlesNode $p 999]
        ::test::omdev::settle
        list $before [::test::omdev::served $::test::omdev::JBARE $p]
    } -result {{999 {}} 999}

test omemo-peer-lists-at-an-unreachable-domain-are-not-asked-again {peers' list fetches our server answers with remote-server-timeout from two JIDs of one domain (a gateway domain that is gone), in two votes (the connect's burst, then the retries), mark the domain: no more retries, and no list of another JID there is asked for this connection (2026-10-30: six contacts of tg.another.im, both lists, again and again)} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 300
        set ::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS 100
        ::test::omdev::up
        srv unreachable gone.example
        foreach jid {a@gone.example b@gone.example} { c omemo prepare_chat -jid $jid }
        ::test::omdev::settle
        set first [list [::test::omdev::iqsTo a@gone.example] [::test::omdev::iqsTo b@gone.example]]
        # The first retries fail too: a second vote. Later retries' time
        # passes; a third contact there is asked about.
        ::test::omdev::pause 450
        ::test::omdev::settle
        set marked [list [::test::omdev::iqsTo a@gone.example] [::test::omdev::iqsTo b@gone.example]]
        ::test::omdev::pause 1500
        ::test::omdev::settle
        c omemo prepare_chat -jid c@gone.example
        ::test::omdev::settle
        list $first [expr {[lindex $marked 0] > 2 && [lindex $marked 1] > 2}] \
            [expr {[list [::test::omdev::iqsTo a@gone.example] [::test::omdev::iqsTo b@gone.example]] eq $marked}] \
            [::test::omdev::iqsTo c@gone.example] [c omemo device_list -jid a@gone.example]
    } -result {{2 2} 1 1 0 {}}

# The fetches of a@ and b@ at $domain fail with $how (srv unreachable or
# unresolved) in two votes, as the test above; then c@ is asked about.
# Returns how many IQs went to c@ (0: the domain is marked).
proc ::test::omdev::twoVotes {domain how {between {}}} {
    set ::xmpp::client::omemo::LIST_RETRY_MS 300
    set ::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS 100
    srv $how $domain
    foreach u {a b} { c omemo prepare_chat -jid $u@$domain }
    ::test::omdev::settle
    if {$between ne ""} { uplevel 1 $between }
    ::test::omdev::pause 450
    ::test::omdev::settle
    ::test::omdev::pause 1500
    ::test::omdev::settle
    c omemo prepare_chat -jid c@$domain
    ::test::omdev::settle
    ::test::omdev::iqsTo c@$domain
}

test omemo-domain-down-one-burst-is-one-vote {the connect's burst of failures at a domain is one vote however many JIDs fail in it: without a second vote the domain is not marked, and a third contact there is asked about (audit 2026-10-30 A1 M2)} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 60000
        ::test::omdev::up
        srv unreachable slow.example
        foreach u {a b c d} { c omemo prepare_chat -jid $u@slow.example }
        ::test::omdev::settle
        c omemo prepare_chat -jid e@slow.example
        ::test::omdev::settle
        ::test::omdev::iqsTo e@slow.example
    } -result 2

test omemo-domain-down-not-found-votes-and-marks-with-a-second {remote-server-not-found is a vote like a timeout, not a mark alone: one JID's not-found leaves the domain asked; two votes from two JIDs mark it} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 60000
        ::test::omdev::up
        srv unresolved dns.example
        c omemo prepare_chat -jid x@dns.example
        ::test::omdev::settle
        c omemo prepare_chat -jid y@dns.example
        ::test::omdev::settle
        set one [::test::omdev::iqsTo y@dns.example]
        list $one [::test::omdev::twoVotes dns2.example unresolved]
    } -result {2 0}

test omemo-domain-down-never-our-own-domain {our own account's domain is never marked, whatever its JIDs' fetches answer} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::twoVotes [jid domain $::test::omdev::JBARE] unreachable
    } -result 2

test omemo-domain-down-votes-expire {a vote older than DOMAIN_DOWN_MS no longer counts: two votes further apart do not mark the domain} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::LIST_RETRY_MS 300
        set ::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS 100
        set ::xmpp::client::omemo::DOMAIN_DOWN_MS 250
        srv unreachable old.example
        foreach u {a b} { c omemo prepare_chat -jid $u@old.example }
        ::test::omdev::settle
        # The retries' failures come 300 ms after the burst's, whose vote
        # has expired by then; c@ is asked about at once.
        ::test::omdev::pause 450
        ::test::omdev::settle
        c omemo prepare_chat -jid c@old.example
        ::test::omdev::settle
        ::test::omdev::iqsTo c@old.example
    } -result 2

test omemo-domain-down-an-answer-clears-the-votes {any other answer from the domain (a contact's list read) clears its votes: the failures before it and after it do not add up to a mark} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::LIST_RETRY_MS 300
        set ::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS 100
        srv unreachable a@mixed.example
        srv unreachable b@mixed.example
        foreach u {a b} { c omemo prepare_chat -jid $u@mixed.example }
        ::test::omdev::settle
        # Between the burst and the retries, a JID of the domain answers.
        c omemo prepare_chat -jid ok@mixed.example
        ::test::omdev::settle
        ::test::omdev::pause 450
        ::test::omdev::settle
        c omemo prepare_chat -jid c@mixed.example
        ::test::omdev::settle
        ::test::omdev::iqsTo c@mixed.example
    } -result 2

# Our own list fetches under $p not yet answered, answered with a passing
# error (a hiccup of the server, not item-not-found); returns how many. The
# node is muted on the server (srv mute), so settle leaves them to this.
proc ::test::omdev::failOwnListFetches {p} {
    set n 0
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        if {[xsearch $s pubsub items -get @node] ne [dnode $p]} continue
        set id [xsearch $s -get @id]
        if {[info exists ::test::omdev::answered($id)]} continue
        set ::test::omdev::answered($id) 1
        incr n
        c feed [j iq -type error -id $id {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
    return $n
}

# A fresh identity, 999, whose own list under the first profile -- {888} on
# the server, another device of ours -- fails with a hiccup at every fetch
# until the identity exists; everything else is answered. Returns the
# profile and how many fetches were failed.
proc ::test::omdev::newDeviceWithUnreadList {} {
    variable JBARE
    set p [lindex $::xmpp::client::omemo::PROFILES 0]
    set ::xmpp::client::omemo::NEW_DEVICE_RETRY_MS 2
    srv put $JBARE [dnode $p] current [listNode $p {888}]
    srv mute [dnode $p]
    draws {999}
    c ready
    set fetches 0
    for {set i 0} {$i < 20 && [c omemo device_id] == 0} {incr i} {
        settle
        incr fetches [failOwnListFetches $p]
        pause 20
    }
    settle
    return [list $p $fetches]
}

# What was published, by kind: bundle (this device's) or list.
proc ::test::omdev::publishedKinds {} {
    set dev [c omemo device_id]
    set bundles [lmap p $::xmpp::client::omemo::PROFILES { ::xmpp::client::omemo::bundlesNode $p $dev }]
    lsort -unique [lmap pub [srv publishes] {
        expr {[lindex $pub 1] in $bundles ? "bundle" : "list"}
    }]
}

test omemo-new-device-own-list-failing-through-every-try-is-made-but-put-on-no-list {a fresh identity whose own list fetch fails for a passing reason through every try is made -- device_id, <IdentityReady>, its bundle published -- but goes on no list: the one on the server, naming our other device, is not overwritten with this device alone, and a send waits for it} \
    {*}$common -body {
        lassign [::test::omdev::newDeviceWithUnreadList] p fetches
        list [c omemo device_id] [llength [c events <IdentityReady>]] \
            [expr {$fetches == $::xmpp::client::omemo::NEW_DEVICE_RETRIES + 1}] \
            [::test::omdev::served $::test::omdev::JBARE $p] \
            [llength [lsearch -all -index 1 -exact [srv publishes] [::test::omdev::dnode $p]]] \
            [::test::omdev::errcode {c omemo encrypt_message $::test::omdev::JBARE x}]
    } -result {999 1 1 888 0 TACKY_OMEMO_NOT_READY}

test omemo-new-device-own-list-read-later-by-a-send-is-published-with-the-others {once a send's fetch reads the list the new device could not, it is published with this device added to the others on it, sends wake, and the send goes out} \
    {*}$common -body {
        ::test::omdev::watch omemo:<SelfReady>
        lassign [::test::omdev::newDeviceWithUnreadList] p fetches
        ::test::omdev::romeoOffers $p
        srv unmute [::test::omdev::dnode $p]
        # Romeo's keys first (the first send asks for his lists), then ours.
        ::test::omdev::sendToRomeo
        ::test::omdev::settle
        set second [::test::omdev::sendToRomeo]
        ::test::omdev::settle
        list $second [::test::omdev::served $::test::omdev::JBARE $p] \
            [expr {[llength [::test::omdev::busEvents omemo:<SelfReady>]] > 0}] \
            [::test::omdev::sendToRomeo]
    } -result {TACKY_OMEMO_NOT_READY {888 999} 1 {to 4242}}

test omemo-new-device-own-list-is-asked-for-again-until-it-is-read {the list the new device could not read is asked for again on its own, unprompted by any send, and published with this device on it once the server answers} \
    {*}$common -body {
        # The list's retry on the test's clock: on the wall clock its 30 ms
        # ran out before the unmute on a loaded machine, the fetch went to the
        # muted node and was never answered, so no retry followed it (27 of
        # 240 runs under load).
        ::test::omdev::virtualDeadlines
        set ::xmpp::client::omemo::LIST_RETRY_MS 30
        lassign [::test::omdev::newDeviceWithUnreadList] p fetches
        srv unmute [::test::omdev::dnode $p]
        set before [::test::omdev::fetchesOf $::test::omdev::JBARE [::test::omdev::dnode $p]]
        ::test::omdev::advance $::xmpp::client::omemo::OWN_LIST_RETRY_MAX_MS
        ::test::omdev::settle
        list [expr {[::test::omdev::fetchesOf $::test::omdev::JBARE [::test::omdev::dnode $p]] > $before}] \
            [::test::omdev::served $::test::omdev::JBARE $p]
    } -result {1 {888 999}}

# Our own list on an account that has its identity: a fetch at a reconnect
# that fails for a passing reason is not "no list" -- republished with this
# device alone that would delist our other devices -- and it is not left
# unknown until the next reconnect either, holding every send meanwhile: it
# is asked for again on its own, and what it says is applied.
test omemo-own-list-that-failed-at-a-reconnect-is-asked-for-again {a reconnect whose own list fetch fails for a passing reason publishes nothing, asks again on its own, and applies the list once it is read, our other device kept on it and parked sends woken} \
    {*}$common -body {
        set ::xmpp::client::omemo::LIST_RETRY_MS 30
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        set node [::test::omdev::dnode $p]
        ::test::omdev::up
        set dev [c omemo device_id]
        srv put $::test::omdev::JBARE $node current [::test::omdev::listNode $p [list $dev 777]]
        c disconnect
        srv mute $node
        srv clear_publishes
        ::test::omdev::up
        set failed [::test::omdev::failOwnListFetches $p]
        ::test::omdev::settle
        ::test::omdev::watch omemo:<SelfReady>
        srv unmute $node
        set before [::test::omdev::fetchesOf $::test::omdev::JBARE $node]
        ::test::omdev::pause 80
        ::test::omdev::settle
        list [expr {$failed > 0}] [lmap pub [srv publishes] { if {[lindex $pub 1] ne $node} continue; set pub }] \
            [expr {[::test::omdev::fetchesOf $::test::omdev::JBARE $node] > $before}] \
            [expr {[llength [::test::omdev::busEvents omemo:<SelfReady>]] > 0}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE $p] eq [lsort -integer [list $dev 777]]}]
    } -result {1 {} 1 1 1}

# ---- replies from before a reconnect ------------------------------------------------

# The module's connection generation, what a reply is stamped with.
proc ::test::omdev::generation {} {
    set [lindex [c omemo info vars Generation] 0]
}

# The last written fetch (pubsub items) of $node to $jid, as a stanza; "" if
# none. The fake server answers it with `srv Reply $s $jid`, muted or not.
proc ::test::omdev::lastFetch {jid node} {
    variable JBARE
    set found ""
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        set to [xsearch $s -get @to]
        if {$to ne $jid && !($to eq "" && $jid eq $JBARE)} continue
        if {[xsearch $s pubsub items -get @node] eq $node} { set found $s }
    }
    return $found
}

# The IQ layer's own answer to a request nobody answered (iq.tcl OnTimeout),
# or a server's late one: a wait-type remote-server-timeout from $jid to $id.
proc ::test::omdev::timeoutReply {jid id} {
    set from [expr {$jid eq $::test::omdev::JBARE ? {} : [list -from $jid]}]
    j iq {*}$from -type error -id $id {
        j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }
}

# Romeo's bundle fetch out on one connection and swallowed, a reconnect, and
# the new connection's own fetch of it out too, with a parked send waiting on
# it (::got gets its answer). Returns the old fetch and the new one. With
# $disconnect 0 the reconnect is the one -autoreconnect makes when the server
# refuses the resume: a fresh <Ready> with no <Disconnect> before it.
proc ::test::omdev::bundleFetchAcrossReconnect {{disconnect 1}} {
    variable ROMEO; variable RDEV
    set p [lindex $::xmpp::client::omemo::PROFILES 0]
    set bnode [::xmpp::client::omemo::bundlesNode $p $RDEV]
    up
    romeoOffers $p
    srv mute $bnode
    sendToRomeo
    settle
    set old [lastFetch $ROMEO $bnode]
    if {$disconnect} { c disconnect }
    up
    sendToRomeo
    settle
    set new [lastFetch $ROMEO $bnode]
    set ::got {}
    c omemo FetchBundle $ROMEO $RDEV $p [list apply {{jid dev p ok} {lappend ::got $ok}}]
    return [list $old $new]
}

test omemo-bundle-fetch-answered-with-an-error-after-a-reconnect-is-ignored {a bundle fetch in flight at <Disconnect> and answered with a timeout after the next <Ready> is no answer to the new connection's own fetch of that bundle: the send parked on it is not told the device failed, stays parked, and goes out to the device once the new fetch is answered} \
    {*}$common -body {
        lassign [::test::omdev::bundleFetchAcrossReconnect] old new
        c feed [::test::omdev::timeoutReply $::test::omdev::ROMEO [xsearch $old -get @id]]
        set during [list [expr {[xsearch $old -get @id] ne [xsearch $new -get @id]}] \
            $::got [::test::omdev::sendToRomeo]]
        c feed [srv Reply $new $::test::omdev::ROMEO]
        list $during $::got [::test::omdev::sendToRomeo]
    } -result {{1 {} TACKY_OMEMO_NOT_READY} 1 {to 4242}}

test omemo-bundle-fetch-answered-with-a-result-after-a-reconnect-is-ignored {a bundle fetch in flight at <Disconnect> and answered with the bundle after the next <Ready> fills nothing in the new connection's cache and answers no send: the new connection's own fetch does} \
    {*}$common -body {
        lassign [::test::omdev::bundleFetchAcrossReconnect] old new
        c feed [srv Reply $old $::test::omdev::ROMEO]
        set during [list $::got [::test::omdev::sendToRomeo]]
        c feed [srv Reply $new $::test::omdev::ROMEO]
        list $during $::got [::test::omdev::sendToRomeo]
    } -result {{{} TACKY_OMEMO_NOT_READY} 1 {to 4242}}

test omemo-bundle-fetch-answered-after-a-fresh-ready-without-a-disconnect-is-ignored {a bundle fetch from before a fresh <Ready> that no <Disconnect> preceded (a resume the server refused) and answered with a timeout after it is no answer to the new connection's own fetch: the send parked on it stays parked and goes out once the new fetch is answered} \
    {*}$common -body {
        lassign [::test::omdev::bundleFetchAcrossReconnect 0] old new
        c feed [::test::omdev::timeoutReply $::test::omdev::ROMEO [xsearch $old -get @id]]
        set during [list [expr {[xsearch $old -get @id] ne [xsearch $new -get @id]}] \
            $::got [::test::omdev::sendToRomeo]]
        c feed [srv Reply $new $::test::omdev::ROMEO]
        list $during $::got [::test::omdev::sendToRomeo]
    } -result {{1 {} TACKY_OMEMO_NOT_READY} 1 {to 4242}}

test omemo-devicelist-fetch-answered-after-a-reconnect-is-ignored {a peer's device list fetch in flight at <Disconnect> and answered after the next <Ready> is not the peer's list on the new connection, whose own fetch is} \
    {*}$common -body {
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        ::test::omdev::up
        ::test::omdev::romeoOffers $p
        srv mute [::test::omdev::dnode $p]
        ::test::omdev::sendToRomeo
        set old [::test::omdev::lastFetch $::test::omdev::ROMEO [::test::omdev::dnode $p]]
        c disconnect
        ::test::omdev::up
        ::test::omdev::sendToRomeo
        set new [::test::omdev::lastFetch $::test::omdev::ROMEO [::test::omdev::dnode $p]]
        # The old connection's answer names a device the server no longer lists.
        c feed [j iq -from $::test::omdev::ROMEO -type result -id [xsearch $old -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node [::test::omdev::dnode $p] {
                    j item -id current { j #as-is [::test::omdev::listNode $p {4242 5555}] }
                }
            }
        }]
        set during [c omemo device_list -jid $::test::omdev::ROMEO]
        c feed [srv Reply $new $::test::omdev::ROMEO]
        list $during [c omemo device_list -jid $::test::omdev::ROMEO]
    } -result {{} 4242}

test omemo-own-list-fetch-answered-after-a-reconnect-is-ignored {our own device list fetch in flight at <Disconnect> and answered after the next <Ready> with a list lacking this device republishes nothing: the new connection's own fetch says what the server holds} \
    {*}$common -body {
        set p [lindex $::xmpp::client::omemo::PROFILES 0]
        ::test::omdev::up
        set dev [c omemo device_id]
        srv mute [::test::omdev::dnode $p]
        c disconnect
        ::test::omdev::up
        set old [::test::omdev::lastFetch $::test::omdev::JBARE [::test::omdev::dnode $p]]
        c disconnect
        ::test::omdev::up
        set new [::test::omdev::lastFetch $::test::omdev::JBARE [::test::omdev::dnode $p]]
        srv clear_publishes
        c feed [j iq -from $::test::omdev::JBARE -type result -id [xsearch $old -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node [::test::omdev::dnode $p] {
                    j item -id current { j #as-is [::test::omdev::listNode $p {777}] }
                }
            }
        }]
        ::test::omdev::settle
        set listPublishes {apply {p {
            llength [lsearch -all -exact [lmap pub [srv publishes] { lindex $pub 1 }] [::test::omdev::dnode $p]]
        }}}
        set during [{*}$listPublishes $p]
        c feed [srv Reply $new $::test::omdev::JBARE]
        ::test::omdev::settle
        list [expr {[xsearch $old -get @id] ne [xsearch $new -get @id]}] $during \
            [{*}$listPublishes $p] [expr {[::test::omdev::served $::test::omdev::JBARE $p] == $dev}]
    } -result {1 0 0 1}

# ---- our own devices that are gone -----------------------------------------------------

# Our lists on the server: this device and $others under each profile in $ps.
proc ::test::omdev::ownLists {others {ps {legacy v2}}} {
    variable JBARE
    set dev [c omemo device_id]
    foreach p $ps {
        srv put $JBARE [dnode $p] current [listNode $p [list $dev {*}$others]]
    }
}

# Another device of ours, 777, with a bundle under each profile in $ps.
proc ::test::omdev::otherDevice {ps} {
    variable JBARE
    if {![info exists ::J2]} { set ::J2 [omemo_peer $JBARE 777] }
    foreach p $ps {
        srv put $JBARE [::xmpp::client::omemo::bundlesNode $p 777] [expr {$p eq "v2" ? 777 : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$::J2 bundle $p]]
    }
}

# Reconnect, and give the recheck of a gone bundle its time.
proc ::test::omdev::reconnectAndWait {} {
    c disconnect
    up
    pause 80
    settle
}

# Issue #125: our own known devices are checked to have a bundle still, not
# fetched again. $n other devices of ours, 801 on, on both lists with a
# bundle under each; `ownStart` is one start of the same store, answered
# with {the bundles of other devices fetched} {the disco#items asked}.
proc ::test::omdev::ownDevices {n} {
    variable JBARE
    set ids {}
    for {set dev 801} {$dev < 801 + $n} {incr dev} {
        lappend ids $dev
        set h [omemo_peer $JBARE $dev]
        foreach p {legacy v2} {
            srv put $JBARE [::xmpp::client::omemo::bundlesNode $p $dev] [expr {$p eq "v2" ? $dev : "current"}] \
                [::xmpp::client::omemo::bundleToNode [$h bundle $p]]
        }
        $h destroy
    }
    ownLists $ids
}
proc ::test::omdev::ownStart {} {
    set own [c omemo device_id]
    c disconnect
    c clear
    up
    set fetched 0
    set asked 0
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "get"} continue
        if {[llength [xsearch $s query -ns http://jabber.org/protocol/disco#items]]} { incr asked }
        set node [xsearch $s pubsub items -get @node]
        if {[string match eu.siacs.conversations.axolotl.bundles:* $node]} {
            incr fetched [expr {$node ne [::xmpp::client::omemo::bundlesNode legacy $own]}]
        } elseif {$node eq [::xmpp::client::omemo::bundlesNode v2]} {
            incr fetched [expr {[xsearch $s pubsub items item -get @id] ne $own}]
        }
    }
    return [list $fetched $asked]
}

test omemo-own-known-devices-are-not-fetched-at-every-start {with 12 other devices the first start that sees them fetches their bundles (the :2 ones with one request), the next asks for their names alone, once per version, a third asks nothing, and a day later the names are asked for again} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::ownDevices 12
        set out {}
        lappend out [::test::omdev::ownStart] [::test::omdev::ownStart] [::test::omdev::ownStart]
        ::test::omdev::virtualDeadlines
        ::test::omdev::advance [expr {86400 * 1000}]
        lappend out [::test::omdev::ownStart]
    } -result {{13 0} {0 2} {0 0} {0 2}}

test omemo-own-known-device-whose-bundle-is-gone-leaves-the-list {a known device of ours whose bundle is not named any more has it fetched, and leaves the list of that version alone when the server says twice it is gone} \
    {*}$common -body {
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 40
        ::test::omdev::up
        ::test::omdev::ownDevices 3
        ::test::omdev::ownStart
        foreach dev {802} { srv drop $::test::omdev::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] }
        set start [::test::omdev::ownStart]
        ::test::omdev::pause 80
        ::test::omdev::settle
        set own [c omemo device_id]
        list $start [lmap p {legacy v2} {
            lsearch -all -inline -not -exact [::test::omdev::served $::test::omdev::JBARE $p] $own
        }]
    } -result {{1 2} {{801 803} {801 802 803}}}

test omemo-own-known-devices-error-is-not-gone {a passing error to the names' request fetches nothing, takes no device off, and the next start asks again} \
    {*}$common -body {
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 40
        ::test::omdev::up
        ::test::omdev::ownDevices 3
        ::test::omdev::ownStart
        srv refuse_items {wait internal-server-error}
        set failed [::test::omdev::ownStart]
        ::test::omdev::pause 80
        ::test::omdev::settle
        srv refuse_items ""
        set own [c omemo device_id]
        list $failed [::test::omdev::ownStart] [lmap p {legacy v2} {
            lsearch -all -inline -not -exact [::test::omdev::served $::test::omdev::JBARE $p] $own
        }]
    } -result {{0 2} {0 2} {{801 802 803} {801 802 803}}}

test omemo-own-known-devices-on-a-server-that-names-nothing {a server that refuses disco#items has each bundle fetched as before, once a day and not at every start} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::ownDevices 3
        ::test::omdev::ownStart
        srv refuse_items {cancel service-unavailable}
        list [::test::omdev::ownStart] [::test::omdev::ownStart]
    } -result {{6 2} {0 0}}

test omemo-own-device-without-a-bundle-is-pruned {another device of ours whose bundle the server says is gone, twice, is taken off both of our lists; this device stays} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 40
        set dev [c omemo device_id]
        ::test::omdev::ownLists {777 778}
        ::test::omdev::otherDevice {legacy v2}
        # 778 has never published a bundle; 777 has both.
        ::test::omdev::reconnectAndWait
        set v2 [list $dev 777]
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer $v2]}]
    } -result {1 1}

test omemo-own-device-pruned-only-where-its-bundle-is-gone {a device of ours with a legacy bundle and no :2 one leaves the :2 list and stays on the legacy one} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 40
        set dev [c omemo device_id]
        ::test::omdev::ownLists {777}
        ::test::omdev::otherDevice legacy
        ::test::omdev::reconnectAndWait
        set v2 [list $dev]
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer $v2]}]
    } -result {1 1}

test omemo-own-device-that-publishes-in-time-is-kept {a device of ours whose bundle appears before the recheck stays listed} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 100
        set dev [c omemo device_id]
        ::test::omdev::ownLists {777}
        c disconnect
        ::test::omdev::up
        # First word: no bundle. It publishes before the second.
        ::test::omdev::otherDevice {legacy v2}
        ::test::omdev::pause 150
        ::test::omdev::settle
        list [::test::omdev::fetchesOf $::test::omdev::JBARE [::xmpp::client::omemo::bundlesNode legacy 777]] \
            [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer [list $dev 777]]}]
    } -result {2 1 1}

test omemo-own-device-not-pruned-on-a-failed-fetch {a bundle fetch that times out or fails for another reason prunes nothing} \
    {*}$common -body {
        ::test::omdev::up
        set ::xmpp::client::omemo::STALE_OWN_RECHECK_MS 20
        set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 30
        set dev [c omemo device_id]
        ::test::omdev::ownLists {777}
        srv mute [::xmpp::client::omemo::bundlesNode legacy 777]
        srv mute [::xmpp::client::omemo::bundlesNode v2 777]
        c disconnect
        ::test::omdev::up
        ::test::omdev::pause 120
        ::test::omdev::settle
        # And a server that answers with an error that is not item-not-found.
        set gen [::test::omdev::generation]
        c.omemo.bundling OnFetchedBundle $gen $::test::omdev::JBARE 777 legacy [j iq -type error -id x {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.omemo.bundling OnFetchedBundle $gen $::test::omdev::JBARE 777 legacy [j iq -type error -id y {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        ::test::omdev::settle
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer [list $dev 777]]}]
    } -result {1 1}

# ---- our own devices that have gone quiet ------------------------------------------------

# Another device of ours, $id, with bundles under $ps on the server; its
# account is ::test::omdev::owns($id).
proc ::test::omdev::ownDevice {id {ps {legacy v2}}} {
    variable JBARE; variable owns
    set owns($id) [omemo_peer $JBARE $id]
    foreach p $ps {
        srv put $JBARE [::xmpp::client::omemo::bundlesNode $p $id] [expr {$p eq "v2" ? $id : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$owns($id) bundle $p]]
    }
}

# A legacy message from our device $id to this one, as its client sends it.
proc ::test::omdev::ownSends {id text {res ""}} {
    variable JBARE; variable JULIET; variable owns
    set dev [c omemo device_id]
    set acct $owns($id)
    $acct set_device_list $JBARE legacy [list $id $dev]
    $acct set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
    set r [$acct encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    if {$res eq ""} { set res d$id }
    j message -from $JBARE/$res -to $JULIET -type chat -id own[incr ::test::omdev::ownSeq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
    }
}

# $field of our device $id's row ("" when it has none).
proc ::test::omdev::ownRow {id field} {
    variable JBARE
    foreach row [c omemo Devices $JBARE] {
        if {[dict get $row device] == $id} { return [dict get $row $field] }
    }
    return ""
}

# Publishes of our list under $p since the last clear_publishes.
proc ::test::omdev::listPublishes {p} {
    llength [lmap pub [srv publishes] {
        lassign $pub jid node
        if {$node ne [dnode $p]} continue
        set node
    }]
}

proc ::test::omdev::daysAgo {n} { expr {[clock seconds] - $n * 86400} }

set idle [list -setup [dict get $common -setup] -cleanup {
    foreach id [array names ::test::omdev::owns] { catch {$::test::omdev::owns($id) destroy} }
    array unset ::test::omdev::owns
    ::test::omdev::cleanup
}]

test omemo-own-device-message-time-is-its-last-activity {a message from another device of ours dates its last activity: the archive's stamp for one read from the archive, now for a live one} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownDevice 778
        ::test::omdev::ownLists {777 778}
        ::test::omdev::reconnectAndWait
        # The live one first, and settled: each key exchange takes a pre-key
        # from juliet's bundle, and one built on the bundle the other's had
        # already used chose the same pre-key one time in PRE_KEYS and failed
        # to decrypt. A live message's republish lands at once; an archived
        # one's waits for the end of the query.
        set before [clock seconds]
        c feed [::test::omdev::ownSends 778 "live"]
        ::test::omdev::settle
        set old [::test::omdev::daysAgo 100]
        set plain [c omemo decryptForwarded [::test::omdev::ownSends 777 "from the archive"] \
            [expr {$old * 1000000}]]
        list [xsearch $plain body -get body] [expr {[::test::omdev::ownRow 777 last_active] == $old}] \
            [expr {[::test::omdev::ownRow 778 last_active] >= $before}]
    } -result {{from the archive} 1 1}

test omemo-own-device-key-claimed-in-a-message-is-recorded-not-compromised {a message "from" one of our own devices under another identity than its bundle's (a registered gateway's archive, a carbon the server forges) is refused and the key it claims recorded, but our own device is never marked compromised by it: our devices' keys come from our own list and bundles alone (the audit of 2026-10-27 N1)} \
    {*}$common -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c feed [::test::omdev::ownSends 777 hello]
        ::test::omdev::settle
        set fp [::test::omdev::ownRow 777 fingerprint]
        set trustBefore [::test::omdev::ownRow 777 trust]
        # Another identity under our device id 777, with a key exchange
        # anyone can build from our public bundle.
        set forged [omemo_peer $::test::omdev::JBARE 777]
        set dev [c omemo device_id]
        $forged set_device_list $::test::omdev::JBARE legacy [list 777 $dev]
        $forged set_bundle $::test::omdev::JBARE $dev [::xmpp::client::omemo::bundleFromNode \
            [srv item $::test::omdev::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
        set r [$forged encrypt legacy [list $::test::omdev::JBARE] [encoding convertto utf-8 forged]]
        set msg [j message -from $::test::omdev::JBARE/d777 -to $::test::omdev::JULIET -type chat -id forged1 {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        }]
        c clear
        set plain [c omemo decryptForwarded $msg]
        ::test::omdev::settle
        list $trustBefore [xsearch $plain body -get body] [::test::omdev::ownRow 777 trust] \
            [expr {[::test::omdev::ownRow 777 fingerprint] eq $fp}] \
            [expr {[::test::omdev::ownRow 777 new_fingerprint] eq [$forged fingerprint]}] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }]
    } -result {undecided {[OMEMO] Sender's identity key changed - possible MITM} undecided 1 1 {}}

test omemo-own-device-idle-for-the-window-is-pruned {our devices neither heard from nor newly seen in OWN_IDLE_DAYS (30) leave both of our lists in one publish each; one heard from lately, and this device, stay} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        foreach id {777 778 779} { ::test::omdev::ownDevice $id }
        ::test::omdev::ownLists {777 778 779}
        ::test::omdev::reconnectAndWait
        # Watched for 200 days: 777 last spoke 40 days ago (past the 30 of
        # OWN_IDLE_DAYS), 779 never, and 778 spoke just now.
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        # The live one first, and settled (see
        # omemo-own-device-message-time-is-its-last-activity).
        c feed [::test::omdev::ownSends 778 new]
        ::test::omdev::settle
        c omemo decryptForwarded [::test::omdev::ownSends 777 old] \
            [expr {[::test::omdev::daysAgo 40] * 1000000}]
        srv clear_publishes
        ::test::omdev::reconnectAndWait
        set v2 [list $dev 778]
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 778]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer $v2]}] \
            [::test::omdev::listPublishes legacy] [::test::omdev::listPublishes v2]
    } -result {1 1 1 1}

# Our devices a legacy send to romeo carries a key for, each as {device
# kex}, sorted; romeo's left out.
proc ::test::omdev::ownKeysOfSend {} {
    for {set i 0} {$i < 5} {incr i} {
        if {![catch {c omemo encrypt $::test::omdev::ROMEO x} node]} break
        ::test::omdev::settle
    }
    set out {}
    foreach k [xsearch $node header key] {
        set rid [dict get $k attrs rid]
        if {$rid == $::test::omdev::RDEV || $rid == [c omemo device_id]} continue
        lappend out [list $rid [expr {[dict getdef $k attrs prekey ""] in {true 1}}]]
    }
    lsort -index 0 -integer $out
}

test omemo-own-device-silent-on-a-key-exchange-gets-no-more-keys {another device of ours that leaves our key exchange unanswered OWN_KEX_SILENT_DAYS and is not heard from gets no key in our sends; one that answers stays, and the dead one is back once heard from (2026-10-30: a dozen dead installs keyed with an X3DH header on every message for weeks)} \
    {*}$idle -body {
        ::test::omdev::up
        foreach id {777 778} { ::test::omdev::ownDevice $id }
        ::test::omdev::ownLists {777 778}
        ::test::omdev::reconnectAndWait
        ::test::omdev::romeoOffers legacy
        set first [::test::omdev::ownKeysOfSend]
        # Inside the window nothing changes.
        set inside [::test::omdev::ownKeysOfSend]
        # 777 writes; 778 never does. The window then over.
        c feed [::test::omdev::ownSends 777 "here"]
        ::test::omdev::settle
        set ::xmpp::client::omemo::OWN_KEX_SILENT_DAYS 0
        set past [::test::omdev::ownKeysOfSend]
        # 778 speaks at last: keyed again.
        c feed [::test::omdev::ownSends 778 "back"]
        ::test::omdev::settle
        set back [lmap k [::test::omdev::ownKeysOfSend] { lindex $k 0 }]
        list $first $inside [lmap k $past { lindex $k 0 }] $back
    } -result {{{777 1} {778 1}} {{777 1} {778 1}} 777 {777 778}}

# A connect at which our bundle has to go out again (the server lost it) and
# our list does not name this device: the list waits for the bundle
# (ListHeld), and so does any other publish of it. $bundleHeld leaves the
# bundle's publish unanswered until the test lets it go.
proc ::test::omdev::reconnectWithBundleGoingOut {listed} {
    variable JBARE
    set dev [c omemo device_id]
    srv drop $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev]
    srv put $JBARE [dnode legacy] current [listNode legacy $listed]
    srv hold [::xmpp::client::omemo::bundlesNode legacy $dev]
    c disconnect
    up
}

test omemo-own-device-prune-waits-for-our-bundle {a prune of our list that falls while this device's bundle is still going out waits for it, as the list that adds this device does, and then goes out with this device on it and the pruned one off} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        c omemo decryptForwarded [::test::omdev::ownSends 777 old] \
            [expr {[::test::omdev::daysAgo 100] * 1000000}]
        ::test::omdev::reconnectWithBundleGoingOut {777}
        set held [::test::omdev::served $::test::omdev::JBARE legacy]
        srv unhold [::xmpp::client::omemo::bundlesNode legacy $dev]
        ::test::omdev::settle
        list $held [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [list $dev]}]
    } -result {777 1}

test omemo-own-device-retired-is-not-put-back-by-the-held-list {a device retired while its bundle is still going out stays off our list when the bundle is published: the list held for it does not put it back} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::reconnectWithBundleGoingOut {777}
        c omemo retireDevice
        srv unhold [::xmpp::client::omemo::bundlesNode legacy $dev]
        ::test::omdev::settle
        ::test::omdev::served $::test::omdev::JBARE legacy
    } -result {777}

# This device back after a long time offline: what our other devices did
# meanwhile was not seen here, so the time away does not count towards their
# idleness, and a device first watched before it is not pruned at the first
# connect back (audit finding 4).
proc ::test::omdev::awayFor {days} {
    c disconnect
    [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] \
        $::xmpp::client::omemo::OWN_MODULE watched [::test::omdev::daysAgo $days]]]
    up
    pause 80
    settle
}

test omemo-own-device-not-pruned-for-the-time-this-device-was-away {back after 95 days offline, this device does not take off our lists a device last heard from 100 days ago, which was in use for all it saw; back again with no time away, it does} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        c omemo decryptForwarded [::test::omdev::ownSends 777 old] \
            [expr {[::test::omdev::daysAgo 100] * 1000000}]
        ::test::omdev::awayFor 95
        set back [::test::omdev::served $::test::omdev::JBARE legacy]
        ::test::omdev::awayFor 0
        list [expr {$back eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [list $dev]}]
    } -result {1 1}

test omemo-own-device-not-pruned-without-a-watch-record {with no record of when this device last watched (the first start of a build that keeps one) no device of ours is judged idle that connection} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        c disconnect
        [c store] commit [list [::tacky::core::storage::op_module_delete [c account_id] \
            $::xmpp::client::omemo::OWN_MODULE watched]]
        ::test::omdev::up
        ::test::omdev::pause 80
        ::test::omdev::settle
        expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}
    } -result 1

test omemo-own-device-without-times-counts-as-seen-at-the-upgrade {a row from before the library kept times is first seen when it is next asked after, and nothing is pruned on it} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        # The bundle fetch made the row; nothing has stamped it yet.
        set before [list [::test::omdev::ownRow 777 first_seen] [::test::omdev::ownRow 777 last_active]]
        set t [clock seconds]
        ::test::omdev::reconnectAndWait
        # trust_list hands the host the same first sighting (1.1.5).
        set listed [lmap r [c omemo trust_list -jid $::test::omdev::JBARE] {
            if {[dict get $r device] != 777} continue
            dict get $r first_seen
        }]
        list $before [expr {[::test::omdev::ownRow 777 first_seen] >= $t}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {$listed eq [list [::test::omdev::ownRow 777 first_seen]]}]
    } -result {{0 0} 1 1 1}

test omemo-own-device-old-message-read-by-a-new-watcher-is-kept {a device whose last message is old but which this device has only just started to watch stays listed} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        # One reading of the clock: asked again after the reconnect's pause,
        # it is a second later about one run in ten.
        set old [::test::omdev::daysAgo 300]
        c omemo decryptForwarded [::test::omdev::ownSends 777 old] [expr {$old * 1000000}]
        ::test::omdev::reconnectAndWait
        list [expr {[::test::omdev::ownRow 777 last_active] == $old}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer [list $dev 777]]}]
    } -result {1 1}

test omemo-own-device-that-puts-itself-back-is-left-alone {an idle device of ours that relists itself after we pruned it is not pruned again, this connection or the next} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        ::test::omdev::reconnectAndWait
        set pruned [::test::omdev::served $::test::omdev::JBARE legacy]
        # 777 is in use after all: it puts itself back on both lists.
        srv clear_publishes
        ::test::omdev::ownLists {777}
        foreach p {legacy v2} {
            c feed [::test::omdev::event $::test::omdev::JBARE [j items -node [::test::omdev::dnode $p] {
                j item -id current { j #as-is [::test::omdev::listNode $p [list $dev 777]] }
            }]]
        }
        ::test::omdev::settle
        set during [list [::test::omdev::listPublishes legacy] [::test::omdev::listPublishes v2]]
        ::test::omdev::reconnectAndWait
        list [expr {$pruned eq [list $dev]}] $during \
            [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [lsort -integer [list $dev 777]]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq [lsort -integer [list $dev 777]]}]
    } -result {1 {0 0} 1 1}

test omemo-own-idle-prune-keeps-this-device-on-a-list-that-lacked-it {an idle device pruned from a list that did not name this device yet goes out with this device on it, under each profile} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteSeen $::test::omdev::JBARE [::test::omdev::daysAgo 200]
        # Another client of ours republished the lists without this device.
        foreach p {legacy v2} {
            srv put $::test::omdev::JBARE [::test::omdev::dnode $p] current [::test::omdev::listNode $p {777}]
        }
        ::test::omdev::reconnectAndWait
        set v2 [list $dev]
        list [expr {[::test::omdev::served $::test::omdev::JBARE legacy] eq [list $dev]}] \
            [expr {[::test::omdev::served $::test::omdev::JBARE v2] eq $v2}]
    } -result {1 1}

# ---- the identity a host can see ------------------------------------------------------

test omemo-new-device-id-is-0-until-identity-ready {a fresh account's device_id answers 0 and own_fingerprint "" until both lists have answered, and <IdentityReady> then names the device and fingerprint they answer} \
    {*}$common -body {
        c ready
        update
        set before [list [c omemo device_id] [c omemo own_fingerprint] [llength [c events <IdentityReady>]]]
        ::test::omdev::settle
        set ev [c events <IdentityReady>]
        list $before [llength $ev] [expr {[c omemo device_id] > 0}] \
            [expr {[dict get [lindex $ev 0] -device] == [c omemo device_id]}] \
            [expr {[dict get [lindex $ev 0] -fingerprint] eq [c omemo own_fingerprint]}]
    } -result {{0 {} 0} 1 1 1 1}

test omemo-stored-identity-sends-no-identity-ready {an identity read from the store answers device_id from the start, and no <IdentityReady> comes for it, before or after the lists} \
    {*}$common -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        omemo_test_client create c2 -jid $::test::omdev::JULIET -store [c store]
        set at [c2 omemo device_id]
        c2 ready
        update
        srv answer c2 $::test::omdev::JBARE
        update
        set n [llength [c2 events <IdentityReady>]]
        catch {c2 destroy}
        list [expr {$at == $dev}] $n
    } -result {1 0}

# The host's list of our devices follows our device lists as they change on
# the server (the user, 2026-10-27: a shield menu counting own devices the
# account's Encryption page did not show): before, a change to our own list
# was applied here and encrypted to, but no <TrustList> told the host, so
# its list of our devices was stale until it reconnected.
test omemo-own-list-change-tells-the-host {a change to our own device list sends <TrustList> for our JID with the device added, and again with it gone; the same list again sends nothing} \
    {*}$common -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        set ours {{} {
            set out {}
            foreach e [c events <TrustList>] {
                if {[dict get $e -jid] ne $::test::omdev::JBARE} continue
                lappend out [lsort -integer [lmap r [dict get $e -trustList] {
                    if {![dict get $r active]} continue
                    dict get $r device
                }]]
            }
            return $out
        }}
        c clear
        c omemo ApplyDevicelist $J legacy [list $dev 777]
        set added [apply $ours]
        c clear
        c omemo ApplyDevicelist $J legacy [list $dev 777]
        set same [apply $ours]
        c clear
        c omemo ApplyDevicelist $J legacy [list $dev]
        set gone [apply $ours]
        list [expr {[lindex $added end] eq [lsort -integer [list $dev 777]]}] [llength $same] \
            [expr {777 ni [lindex $gone end]}] [llength $gone]
    } -result {1 0 1 1}

# ---- our own list kept up to date (r14, 2026-11-19) ---------------------------------------

# Whether our device $id is on our lists as this device holds them (the trust
# list's `active`).
proc ::test::omdev::ownActive {id} {
    set a [::test::omdev::ownRow $id active]
    expr {$a eq "" ? 0 : $a}
}

# The written publish of our list under $p (the last one).
proc ::test::omdev::lastListPublish {p} {
    set found ""
    foreach s [c written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ne "set"} continue
        if {[xsearch $s pubsub publish -get @node] eq [::test::omdev::dnode $p]} { set found $s }
    }
    return $found
}

test omemo-own-list-publish-ack-does-not-undo-a-newer-list {a publish of our list whose ack comes after another device's +notify (a new install that added itself) does not put our older list back over it: the list is read again and the new device is ours (r14: a desktop whose publish crossed a new install's never keyed it)} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        ::test::omdev::ownDevice 555
        # Our republish goes out, and is held.
        srv hold [::test::omdev::dnode v2]
        c omemo PublishDevicelist v2 [list $dev]
        set pub [::test::omdev::lastListPublish v2]
        # The server took ours, then the new install's, which it tells us of.
        srv put $J [::test::omdev::dnode v2] current [::test::omdev::listNode v2 [list $dev 555]]
        c feed [::test::omdev::event $J [j items -node [::test::omdev::dnode v2] {
            j item -id current { j #as-is [::test::omdev::listNode v2 [list $dev 555]] }
        }]]
        ::test::omdev::settle
        # Then the ack of ours.
        c feed [j iq -from $J -type result -id [xsearch $pub -get @id]]
        ::test::omdev::settle
        ::test::omdev::ownActive 555
    } -result 1

test omemo-own-list-ack-of-our-own-publish-alone-is-our-list {a publish's ack with nothing else between is our list, and its own +notify before the ack asks nothing again} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        srv hold [::test::omdev::dnode v2]
        c omemo PublishDevicelist v2 [list $dev 556]
        set pub [::test::omdev::lastListPublish v2]
        c feed [::test::omdev::event $J [j items -node [::test::omdev::dnode v2] {
            j item -id current { j #as-is [::test::omdev::listNode v2 [list $dev 556]] }
        }]]
        set before [::test::omdev::fetchesOf $J [::test::omdev::dnode v2]]
        c feed [j iq -from $J -type result -id [xsearch $pub -get @id]]
        ::test::omdev::settle
        list [expr {[::test::omdev::fetchesOf $J [::test::omdev::dnode v2]] - $before}] [::test::omdev::ownActive 556]
    } -result {0 1}

test omemo-own-lists-read-again-on-a-resume {a resumed stream reads our lists again: a device of ours added while the link was down, whose +notify never came, is ours after the resume} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        ::test::omdev::ownDevice 557
        foreach p {legacy v2} {
            srv put $J [::test::omdev::dnode $p] current [::test::omdev::listNode $p [list $dev 557]]
        }
        set before [::test::omdev::ownActive 557]
        c resumed
        ::test::omdev::settle
        list $before [::test::omdev::ownActive 557]
    } -result {0 1}

test omemo-message-from-a-device-off-the-list-reads-the-list-again {XEP-0384 §6: a message that reads from a device of ours the list we hold does not name has our list read again, once: a list that missed a new install is put right by its first message (r14)} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c feed [::test::omdev::ownSends 777 "first"]
        ::test::omdev::settle
        # A stale list: one without 777 applied, the server still naming it.
        c omemo ApplyDevicelist $J legacy [list $dev]
        set stale [expr {"legacy" in [::test::omdev::ownRow 777 listed]}]
        set before [::test::omdev::fetchesOf $J [::test::omdev::dnode legacy]]
        c feed [::test::omdev::ownSends 777 "second"]
        ::test::omdev::settle
        set after [::test::omdev::fetchesOf $J [::test::omdev::dnode legacy]]
        c omemo ApplyDevicelist $J legacy [list $dev]
        c feed [::test::omdev::ownSends 777 "third"]
        ::test::omdev::settle
        list $stale [expr {$after - $before}] \
            [expr {[::test::omdev::fetchesOf $J [::test::omdev::dnode legacy]] - $after}]
    } -result {0 1 0}

test omemo-archived-message-from-a-device-that-left-reads-nothing {a message from before our list was read, from a device that list does not name (it left since), asks for no list} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c feed [::test::omdev::ownSends 777 "first"]
        ::test::omdev::settle
        c omemo ApplyDevicelist $J legacy [list $dev]
        set before [::test::omdev::fetchesOf $J [::test::omdev::dnode legacy]]
        c omemo decryptForwarded [::test::omdev::ownSends 777 old] \
            [expr {[::test::omdev::daysAgo 3] * 1000000}]
        ::test::omdev::settle
        expr {[::test::omdev::fetchesOf $J [::test::omdev::dnode legacy]] - $before}
    } -result 0

test omemo-own-prune-reads-the-list-before-it-publishes {a prune of our list goes out on the list read from the server, not on the one this connection last heard: a device of ours added meanwhile stays on it (r14)} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        set J $::test::omdev::JBARE
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        # A new install, 888, added itself; its +notify never came.
        srv put $J [::test::omdev::dnode legacy] current [::test::omdev::listNode legacy [list $dev 777 888]]
        c omemo PruneOwnDevice 777 legacy "is a test's"
        ::test::omdev::pause 20
        ::test::omdev::settle
        expr {[::test::omdev::served $J legacy] eq [lsort -integer [list $dev 888]]}
    } -result 1

# ---- devices that never answer (UNHEARD_MESSAGES, UNHEARD_DAYS) -----------------------------------

# Romeo's devices on the server under legacy: 4242 ($::R) and $more
# (::test::omdev::romeos).
proc ::test::omdev::romeoWith {more} {
    variable ROMEO; variable RDEV; variable romeos
    set devs [list $RDEV {*}$more]
    srv put $ROMEO [::test::omdev::dnode legacy] current [::test::omdev::listNode legacy $devs]
    set peers [list $RDEV $::R]
    foreach d $more {
        set romeos($d) [omemo_peer $ROMEO $d]
        lappend peers $d $romeos($d)
    }
    foreach {d peer} $peers {
        srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy $d] current \
            [::xmpp::client::omemo::bundleToNode [$peer bundle legacy]]
    }
}

# Romeo's devices a legacy send to him carries a key for, sorted.
proc ::test::omdev::romeoKeys {} {
    for {set i 0} {$i < 5} {incr i} {
        if {![catch {c omemo encrypt $::test::omdev::ROMEO x} node]} break
        ::test::omdev::settle
    }
    set out {}
    foreach k [xsearch $node header key] {
        set rid [dict get $k attrs rid]
        if {$rid == [c omemo device_id]} continue
        lappend out $rid
    }
    lsort -integer $out
}

# A legacy message from romeo's device 4242 to us.
proc ::test::omdev::romeoSends {text {d 4242}} {
    variable ROMEO; variable JBARE; variable JULIET; variable romeos
    set dev [c omemo device_id]
    set peer [expr {$d == 4242 ? $::R : $romeos($d)}]
    $peer set_device_list $JBARE legacy [list $dev]
    $peer set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
    set r [$peer encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    j message -from $ROMEO/garden -to $JULIET -type chat -id r[incr ::test::omdev::ownSeq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
    }
}

set unheard [list -setup [dict get $common -setup] -cleanup {
    foreach id [array names ::test::omdev::romeos] { catch {$::test::omdev::romeos($id) destroy} }
    array unset ::test::omdev::romeos
    set ::xmpp::client::omemo::UNHEARD_MESSAGES 300
    set ::xmpp::client::omemo::UNHEARD_DAYS 30
    ::test::omdev::cleanup
}]

test omemo-unheard-device-is-left-out-and-back-once-heard {a peer's device keyed UNHEARD_MESSAGES of our messages over UNHEARD_DAYS with no word from it gets no more keys while another of its devices is heard; it is keyed again the moment it writes (Gajim's and Smack's rule, for every contact)} \
    {*}$unheard -body {
        set ::xmpp::client::omemo::UNHEARD_MESSAGES 3
        set ::xmpp::client::omemo::UNHEARD_DAYS 0
        ::test::omdev::up
        ::test::omdev::romeoWith {4243}
        set first [::test::omdev::romeoKeys]
        ::test::omdev::romeoKeys
        ::test::omdev::romeoKeys
        # 4242 writes; 4243 never does.
        c feed [::test::omdev::romeoSends "hi"]
        ::test::omdev::settle
        set past [::test::omdev::romeoKeys]
        # 4243 writes at last.
        c feed [::test::omdev::romeoSends "back" 4243]
        ::test::omdev::settle
        list $first $past [::test::omdev::romeoKeys]
    } -result {{4242 4243} 4242 {4242 4243}}

test omemo-unheard-rule-never-fails-a-send {a peer whose every usable device is unheard keeps them all: the rule leaves a device out only beside another that is heard} \
    {*}$unheard -body {
        set ::xmpp::client::omemo::UNHEARD_MESSAGES 2
        set ::xmpp::client::omemo::UNHEARD_DAYS 0
        ::test::omdev::up
        ::test::omdev::romeoWith {}
        foreach i {1 2 3 4} { set keys [::test::omdev::romeoKeys] }
        set keys
    } -result 4242

test omemo-unheard-days-keep-a-device-that-is-only-away {a device keyed many messages but within UNHEARD_DAYS of the first is still keyed: a phone off for a week reads what it comes back to} \
    {*}$unheard -body {
        set ::xmpp::client::omemo::UNHEARD_MESSAGES 2
        ::test::omdev::up
        ::test::omdev::romeoWith {4243}
        c feed [::test::omdev::romeoSends "hi"]
        ::test::omdev::settle
        foreach i {1 2 3 4} { set keys [::test::omdev::romeoKeys] }
        set keys
    } -result {4242 4243}

test omemo-unheard-counts-are-kept-across-restarts {the count of messages a device was keyed without a word from it is stored, so a restart does not start it over} \
    {*}$unheard -body {
        ::test::omdev::up
        ::test::omdev::romeoWith {4243}
        ::test::omdev::romeoKeys
        ::test::omdev::romeoKeys
        c disconnect
        set row [c omemo Text omemo unheard]
        dict get $row [list $::test::omdev::ROMEO 4243] n
    } -result 2

test omemo-unheard-counts-are-there-after-a-close-at-once {counts written since the last store are kept when the client closes at once; while it runs they are stored at most once in UNHEARD_STORE_MS, but a device heard from is off them in the store at idle} \
    {*}$unheard -body {
        ::test::omdev::up
        ::test::omdev::romeoWith {4243}
        ::test::omdev::romeoKeys
        update
        set n {{} { foreach d {4242 4243} { lappend out [dict getdef [c omemo Text omemo unheard] [list $::test::omdev::ROMEO $d] n 0] }; set out }}
        c disconnect
        ::test::omdev::up
        set base [lindex [apply $n] 1]
        ::test::omdev::romeoKeys
        ::test::omdev::romeoKeys
        update
        set running [expr {[lindex [apply $n] 1] - $base}]
        # The store outlives the client that wrote to it.
        omemo_test_client create c2 -jid $::test::omdev::JULIET -store [c store]
        c2 omemo NoteWritten $::test::omdev::ROMEO 5151
        c2 omemo NoteWritten $::test::omdev::ROMEO 5151
        c2.omemo destroy
        set closed [dict getdef [c omemo Text omemo unheard] [list $::test::omdev::ROMEO 5151] n 0]
        c2 destroy
        c omemo NoteHeard $::test::omdev::ROMEO 4242
        update
        list $running $closed [apply $n]
    } -match glob -result {0 2 {0 *}}

# Which resource each of our devices was last seen sending from (the
# coordinator, 2026-11-20: a session in the host's own profile shows its
# OMEMO key, and every another.im install publishes one label): the from
# resource of a message under the device's sid, kept, newest first.
proc ::test::omdev::ownResource {id} {
    foreach row [c omemo trust_list -jid $::test::omdev::JBARE] {
        if {[dict get $row device] == $id} {
            return [list [dict getdef $row resource ?] [dict getdef $row resource_seen ?]]
        }
    }
    return none
}

test omemo-own-device-resource-from-its-message {a message from another device of ours names the resource it came from in that device's trust_list row, with when; a peer's device never heard from has the field empty} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        set before [clock seconds]
        set unseen [::test::omdev::ownResource 777]
        c feed [::test::omdev::ownSends 777 "hi" phone-a1]
        ::test::omdev::settle
        lassign [::test::omdev::ownResource 777] res at
        list $unseen $res [expr {$at >= $before && $at <= [clock seconds]}] \
            [llength [lmap r [c omemo trust_list -jid $::test::omdev::ROMEO] {
                if {[dict get $r resource] eq ""} continue
                set r
            }]]
    } -result {{{} 0} phone-a1 1 0}

test omemo-own-device-resource-newest-wins {a newer message from the device under another resource replaces the one kept; an older one from the archive does not, and its own date is kept} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c feed [::test::omdev::ownSends 777 "one" laptop]
        ::test::omdev::settle
        set first [lindex [::test::omdev::ownResource 777] 0]
        set old [::test::omdev::daysAgo 3]
        c omemo decryptForwarded [::test::omdev::ownSends 777 "old" tablet] [expr {$old * 1000000}]
        set afterOld [lindex [::test::omdev::ownResource 777] 0]
        c feed [::test::omdev::ownSends 777 "two" phone]
        ::test::omdev::settle
        list $first $afterOld [lindex [::test::omdev::ownResource 777] 0]
    } -result {laptop laptop phone}

test omemo-own-device-resource-from-the-archive-dated-by-it {a device first seen in the archive gets the archived message's resource and date} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        set old [::test::omdev::daysAgo 2]
        c omemo decryptForwarded [::test::omdev::ownSends 777 "archived" desk] [expr {$old * 1000000}]
        expr {[::test::omdev::ownResource 777] eq [list desk $old]}
    } -result 1

test omemo-own-device-resource-survives-a-restart {the resource kept for a device of ours is stored: a client opened on the same store has it} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c feed [::test::omdev::ownSends 777 "hi" phone-x]
        ::test::omdev::settle
        set at [lindex [::test::omdev::ownResource 777] 1]
        omemo_test_client create c2 -jid $::test::omdev::JULIET -store [c store]
        set got [c2 omemo ResourceOf 777]
        catch {c2 destroy}
        expr {$got eq [list resource phone-x resource_seen $at]}
    } -result 1

test omemo-own-device-resource-not-from-this-device-or-a-room {our own echo (this device's sid) and a message with no resource record nothing; this device's resource is the one bound now} \
    {*}$idle -body {
        ::test::omdev::up
        set dev [c omemo device_id]
        c omemo NoteResource $::test::omdev::JBARE/elsewhere $dev 0
        c omemo NoteResource $::test::omdev::JBARE 777 0
        c omemo NoteResource $::test::omdev::JBARE/x not-a-device 0
        list [c omemo ResourceOf 777] [lindex [c omemo ResourceOf $dev] 1] \
            [expr {[lindex [c omemo ResourceOf $dev] 3] > 0}] [c omemo Text omemo resource/777]
    } -result {{resource {} resource_seen 0} balcony 1 {}}

test omemo-own-device-resource-goes-with-the-device {a device of ours forgotten loses its resource, in memory and in the store} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteResource $::test::omdev::JBARE/tab 777 0
        set kept [expr {[c omemo Text omemo resource/777] ne ""}]
        c omemo ForgetDevice $::test::omdev::JBARE 777
        list $kept [c omemo ResourceOf 777] [c omemo Text omemo resource/777]
    } -result {1 {resource {} resource_seen 0} {}}

# Issue #219 of the app: a peer's device named by its client wants to know
# which resource it is; a 1:1 message that opened under the device says so,
# as our own devices' do.
proc ::test::omdev::peerResource {id} {
    foreach row [c omemo trust_list -jid $::test::omdev::ROMEO] {
        if {[dict get $row device] == $id} {
            return [list [dict get $row resource] [dict get $row resource_seen]]
        }
    }
    return none
}

test omemo-peer-device-resource-from-its-message {a peer's 1:1 message that opens names the resource it came from in that device's trust_list row, with when, kept in the store} \
    {*}$unheard -body {
        ::test::omdev::up
        ::test::omdev::romeoWith {}
        ::test::omdev::romeoKeys
        set before [clock seconds]
        set unseen [::test::omdev::peerResource 4242]
        c feed [::test::omdev::romeoSends "hi"]
        ::test::omdev::settle
        lassign [::test::omdev::peerResource 4242] res at
        list $unseen $res [expr {$at >= $before && $at <= [clock seconds]}] \
            [dict get [c omemo Text omemo resource/$::test::omdev::ROMEO/4242] resource]
    } -result {{{} 0} garden 1 garden}

test omemo-peer-device-resource-survives-a-restart-and-goes-with-the-device {a peer device's resource is read back by a client opened on the same store, and forgetting the device drops it} \
    {*}$unheard -body {
        ::test::omdev::up
        ::test::omdev::romeoWith {}
        ::test::omdev::romeoKeys
        c feed [::test::omdev::romeoSends "hi"]
        ::test::omdev::settle
        omemo_test_client create c2 -jid $::test::omdev::JULIET -store [c store]
        set got [lindex [c2 omemo ResourceOf 4242 $::test::omdev::ROMEO] 1]
        catch {c2 destroy}
        c omemo ForgetDevice $::test::omdev::ROMEO 4242
        list $got [c omemo ResourceOf 4242 $::test::omdev::ROMEO] [c omemo Text omemo resource/$::test::omdev::ROMEO/4242]
    } -result {garden {resource {} resource_seen 0} {}}

test omemo-peer-device-resource-not-from-another-jid-or-off-the-list {a sighting whose from is not the device's account, or for a device id off the peer's list, records nothing} \
    {*}$unheard -body {
        ::test::omdev::up
        ::test::omdev::romeoWith {}
        ::test::omdev::romeoKeys
        c omemo NoteResource $::test::omdev::ROMEO/x 999 0
        c omemo NoteResource room@conference.example.com/nick 4242 0
        list [c omemo ResourceOf 999 $::test::omdev::ROMEO] [c omemo ResourceOf 4242 $::test::omdev::ROMEO] \
            [c omemo ResourceOf 4242 room@conference.example.com]
    } -result {{resource {} resource_seen 0} {resource {} resource_seen 0} {resource {} resource_seen 0}}

# RV26 L9: any resource of ours may put any sid in a header, so a sighting
# counts only for a message that opened, and only for a device on our own
# list (else every forged sid would leave a row).
test omemo-own-device-resource-only-from-a-message-that-opens {a stanza from a resource of ours that claims a listed device of ours but does not open records no resource for it} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownDevice 777
        ::test::omdev::ownLists {777 778}
        ::test::omdev::reconnectAndWait
        set dev [c omemo device_id]
        c feed [j message -from $::test::omdev::JBARE/evil -to $::test::omdev::JULIET -type chat -id forged1 {
            j encrypted -ns eu.siacs.conversations.axolotl {
                j header -sid 778 {
                    j key -rid $dev -body [binary encode base64 [string repeat x 40]]
                    j iv -body AAAAAAAAAAAAAAAA
                }
                j payload -body AAAA
            }
        }]
        ::test::omdev::settle
        list [c omemo ResourceOf 778] [c omemo Text omemo resource/778]
    } -result {{resource {} resource_seen 0} {}}

test omemo-own-device-resource-not-for-a-device-off-our-list {a sighting for a device id not on our own list records nothing} \
    {*}$idle -body {
        ::test::omdev::up
        ::test::omdev::ownLists {777}
        ::test::omdev::reconnectAndWait
        c omemo NoteResource $::test::omdev::JBARE/x 999 0
        list [c omemo ResourceOf 999] [c omemo Text omemo resource/999]
    } -result {{resource {} resource_seen 0} {}}
