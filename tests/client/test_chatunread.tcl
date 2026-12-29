# Tests for a chat marked unread (chatlist.tcl mark_unread, since 1.2.4):
# the row's marked_unread beside a real unread count; the mark taken away
# when the chat is read here (message mark_own_read, chats view, whether
# the read point moved or not), when our read point moves past the moment
# of the mark (a XEP-0490 read point from another device of ours), and by
# mark_unread -on 0, but not by a read point short of it nor by a new
# message from the contact; the marks in the sync store's open tier
# (docs/protocol/sync-0.md section 7.4), an entry unread/<chat>
# {"ts":MICROSECONDS} per mark and a tombstone for one taken away, another
# device's entries applied per chat (re-emitting the rows whose mark came
# or went), marks on two devices at once both kept; and the move of the old
# node https://ns.another.im/chatunread/0 (section 7.5), each mark at its
# own moment, a newer store entry winning. A secret chat's mark staying
# here is in test_otr.tcl.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_UNREAD https://ns.another.im/chatunread/0
set NS_SYNC https://ns.another.im/sync/0

set chatunread_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::chatunread_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::chatunread_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::chatunread_events [dict get $ev -jid] \
            [dict getdef [dict get $ev -item] marked_unread NONE]
    }}}
} -extra-cleanup {
    lassign $::chatunread_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::chatunread_events ::chatunread_saved
}]

proc chatunread_roster {args} {
    foreach jid $args {
        $::_client roster StoreItem [j item -jid $jid -name $jid -subscription both]
    }
}

# A message from $chat stored at $ts, with stanza-id $sid.
proc chatunread_msg {chat ts {sid ""}} {
    $::_client message messagestore store [list [dict create chat_jid $chat timestamp $ts \
        from_jid $chat/phone body hello server_id $sid own_id "" raw_xml "" server_status ""]]
}

proc chatunread_row {jid} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc chatunread_flag {jid} { dict get [chatunread_row $jid] marked_unread }

proc chatunread_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

proc chatunread_up {} {
    ::drafts_h::up $::_client $::acc laptop
    chatunread_settle
}

proc chatunread_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc chatunread_T {} { $::_client sync tier open }

# What the store holds of the marks, tombstones included.
proc chatunread_ts {} { [chatunread_T] own_list unread/ -deleted 1 }

# {chat value ...} of every live mark entry, in key order.
proc chatunread_store {} {
    lmap {k e} [[chatunread_T] own_list unread/] { list [string range $k 7 end] [dict get $e value] }
}

# Another device ($o) publishes one entry {key value ts ?del?} in its bucket.
proc chatunread_remote {o key value ts {del 0}} {
    set bid [::tacky_sync::BidOf tacky $key]
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        if {$del} {
            j e -space tacky -k $key -ts $ts -dev 777 -del 1
        } else {
            j e -space tacky -k $key -ts $ts -dev 777 -body $value
        }
    }]]
    ::drafts_h::event $::_client $::acc $::NS_SYNC $bid \
        [::drafts_h::pteFromOther $::_client $o $::NS_SYNC $bid [expr {$ts + 1}] $xml]
    chatunread_settle
}

# The old node's list as device $o published it in 1.3.10, stamped $ts.
proc chatunread_old {o ts marks} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_UNREAD {
        foreach {jid at} $marks { j chat -jid $jid -ts $at }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_UNREAD current $ts $xml
}

# Another device's XEP-0490 read point for a 1:1 chat.
proc chatunread_mds {chat sid} {
    $::_client conn feed [j message -from $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $chat {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id $sid
                    }
                }
            }
        }
    }]
}

# -- marking ------------------------------------------------------------------

test chatunread-mark-sets-the-flag-not-the-count {mark_unread -on 1 sets the row's marked_unread and re-emits it once, unread stays the real count, and a second mark changes nothing} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com bob@example.com
        set before [chatunread_flag alice@example.com]
        set ::chatunread_events {}
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set ts [chatunread_ts]
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set row [chatunread_row alice@example.com]
        list $before [dict get $row marked_unread] [dict get $row unread] \
            [chatunread_flag bob@example.com] $::chatunread_events [expr {[chatunread_ts] eq $ts}]
    } -result {0 1 0 0 {alice@example.com 1} 1}

test chatunread-a-thread-read-tells-the-row {a thread read past the unread of another tells the chat's row its new count, though the chat's read point stands, and takes the mark away; the same read again, with no mark, tells nothing} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com
        $::_client message messagestore store [lmap {ts thread} {1000000 B 2000000 A} {
            dict create chat_jid alice@example.com timestamp $ts from_jid alice@example.com/phone \
                body hello server_id s$ts own_id "" raw_xml "" server_status "" thread $thread
        }]
        update
        set id [row_id_of $::_client alice@example.com 2000000]
        set out [dict get [chatunread_row alice@example.com] unread]
        # Unmarked first: the row is told for its count alone.
        set ::chatunread_events {}
        $::_client message mark_own_read -chat alice@example.com -thread A -id $id
        lappend out $::chatunread_events [dict get [chatunread_row alice@example.com] unread]
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set ::chatunread_events {}
        foreach _ {1 2} {
            $::_client message mark_own_read -chat alice@example.com -thread A -id $id
            lappend out $::chatunread_events
        }
        lappend out [chatunread_flag alice@example.com]
    } -result {2 {alice@example.com 0} 1 {alice@example.com 0} {alice@example.com 0} 0}

test chatunread-mark-needs-a-row-and-on {marking a chat with no row fails as a pin does, and so does a call without -on; unmarking a chat with no row is no error} \
    {*}$chatunread_env -body {
        list [catch {$::_client chatlist mark_unread -jid ghost@example.com -on 1} e1] $e1 \
            [catch {$::_client chatlist mark_unread -jid ghost@example.com} e2] $e2 \
            [catch {$::_client chatlist mark_unread -jid ghost@example.com -on 0}]
    } -result {1 {no such chat: ghost@example.com} 1 {chatlist mark_unread needs -on, a boolean} 0}

test chatunread-unmark-clears-the-flag {mark_unread -on 0 takes the mark away and re-emits the row; taking away a mark that is not there emits and changes nothing} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set ::chatunread_events {}
        $::_client chatlist mark_unread -jid alice@example.com -on 0
        set ts [chatunread_ts]
        $::_client chatlist mark_unread -jid alice@example.com -on 0
        list [chatunread_flag alice@example.com] $::chatunread_events [expr {[chatunread_ts] eq $ts}]
    } -result {0 {alice@example.com 0} 1}

# -- reading takes it away ----------------------------------------------------

test chatunread-mark-own-read-clears-it {message mark_own_read takes the mark away, also when the read point does not move} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com bob@example.com
        set t [clock microseconds]
        chatunread_msg alice@example.com [expr {$t - 2000000}]
        chatunread_msg bob@example.com [expr {$t - 2000000}]
        $::_client message mark_own_read -chat bob@example.com -id [row_id_of $::_client bob@example.com [expr {$t - 2000000}]]
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 1
        # alice: the read point moves (to a message older than the mark).
        $::_client message mark_own_read -chat alice@example.com -id [row_id_of $::_client alice@example.com [expr {$t - 2000000}]]
        # bob: read already; the call moves nothing.
        $::_client message mark_own_read -chat bob@example.com -id [row_id_of $::_client bob@example.com [expr {$t - 2000000}]]
        list [chatunread_flag alice@example.com] [chatunread_flag bob@example.com] \
            [$::_client setting get -key chatlist_unread]
    } -result {0 0 {}}

test chatunread-chats-view-clears-it {a view of the chat on screen takes the mark away, though everything was read already} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com
        set t [expr {[clock microseconds] - 2000000}]
        chatunread_msg alice@example.com $t
        $::_client message mark_own_read -chat alice@example.com -id [row_id_of $::_client alice@example.com $t]
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set marked [chatunread_flag alice@example.com]
        $::_client chats show -jid alice@example.com
        $::_client chats view -jid alice@example.com -id [row_id_of $::_client alice@example.com $t]
        list $marked [chatunread_flag alice@example.com]
    } -result {1 0}

test chatunread-a-message-from-them-leaves-it {a new message from the contact keeps the mark, and the count goes up beside it} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client conn feed [j message -from alice@example.com/phone -to $acc/res -type chat -id m1 {
            j body -body "still there?"
        }]
        set row [chatunread_row alice@example.com]
        list [dict get $row marked_unread] [dict get $row unread]
    } -result {1 1}

test chatunread-a-read-point-from-another-device-past-the-mark-clears-it {another device's XEP-0490 read point at a message newer than the mark takes it away; one at a message older than the mark (a device catching up on what was read before) leaves it} \
    {*}$chatunread_env -body {
        chatunread_roster alice@example.com
        set t [clock microseconds]
        chatunread_msg alice@example.com [expr {$t - 5000000}] sid-old
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        chatunread_mds alice@example.com sid-old
        set kept [list [dict get [$::_client message own_read -chat alice@example.com] timestamp] \
            [chatunread_flag alice@example.com]]
        after 2
        set t2 [expr {[clock microseconds] + 1000}]
        chatunread_msg alice@example.com $t2 sid-new
        chatunread_mds alice@example.com sid-new
        list [expr {[lindex $kept 0] == $t - 5000000}] [lindex $kept 1] \
            [chatunread_flag alice@example.com]
    } -result {1 1 0}

# -- the sync -----------------------------------------------------------------

test chatunread-a-mark-is-an-entry {a mark is an entry unread/<chat> {"ts":N} at the moment it was made; taking it away leaves a tombstone, as a read here does} \
    {*}$chatunread_env -body {
        chatunread_up
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 1
        set at [dict get [$::_client chatlist Marks] alice@example.com]
        set one [list [llength [chatunread_store]] \
            [expr {[dict get [[chatunread_T] own_get unread/alice@example.com] value] eq "{\"ts\":$at}"}]]
        $::_client chatlist mark_unread -jid bob@example.com -on 0
        set t [expr {[clock microseconds] - 1000000}]
        chatunread_msg alice@example.com $t
        $::_client message mark_own_read -chat alice@example.com -id [row_id_of $::_client alice@example.com $t]
        list $one [chatunread_store] [dict get [[chatunread_T] own_get unread/bob@example.com] del] \
            [dict get [[chatunread_T] own_get unread/alice@example.com] del]
    } -result {{2 1} {} 1 1}

test chatunread-a-mark-wakes-our-inactive-devices {a mark made here, and one taken away, are followed by one ping each to our other device, once the server has them; an entry of another kind, and a mark another device made, by none} \
    {*}$chatunread_env -body {
        set old $::tacky_mds::HELD_WAIT_MS
        set ::tacky_mds::HELD_WAIT_MS 20
        chatunread_roster bob@example.com
        chatunread_msg bob@example.com 1000000
        set o [chatunread_other]
        chatunread_up
        oo::objdefine $::_client.presence method resources {args} {
            dict create phone {client {features https://ns.another.im/verify/0}}
        }
        # The pings since the last look, each answered.
        set pings {{} {
            after 60 {set ::chatunread_waited 1}
            vwait ::chatunread_waited
            set n 0
            foreach s [$::_client conn get_written] {
                if {![llength [xsearch $s ping -ns urn:xmpp:ping]]} continue
                incr n
                $::_client conn feed [j iq -type result -from [xsearch $s -get @to] -id [xsearch $s -get @id]]
            }
            $::_client conn clear
            set n
        }}
        apply $pings
        set out {}
        tacky chatlist mark_unread -acc $acc -jid bob@example.com -on 1
        chatunread_settle
        lappend out [apply $pings]
        tacky chatlist mark_unread -acc $acc -jid bob@example.com -on 0
        chatunread_settle
        lappend out [apply $pings]
        [chatunread_T] own_set chatpin/bob@example.com {{"p":1}}
        chatunread_settle
        lappend out [apply $pings]
        chatunread_remote $o unread/bob@example.com {{"ts":5}} [expr {[tacky::clock microseconds] + 1000000}]
        lappend out [chatunread_flag bob@example.com] [apply $pings]
        set ::tacky_mds::HELD_WAIT_MS $old
        unset -nocomplain ::chatunread_waited
        set out
    } -result {1 1 0 1 0}

test chatunread-no-change-writes-nothing {marking a marked chat or unmarking one that is not marked writes nothing to the store} \
    {*}$chatunread_env -body {
        chatunread_up
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set before [[chatunread_T] own_list unread/ -deleted 1]
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 0
        expr {[[chatunread_T] own_list unread/ -deleted 1] eq $before}
    } -result 1

test chatunread-a-remote-mark-is-applied {another device's mark sets the chat's mark here at its moment and re-emits the row; its tombstone takes it away; an entry whose chat is no chat JID is left out; nothing is written back} \
    {*}$chatunread_env -body {
        set o [chatunread_other]
        chatunread_up
        chatunread_roster alice@example.com bob@example.com
        set ::chatunread_events {}
        set ts [expr {[tacky::clock microseconds] + 1000000}]
        chatunread_remote $o unread/bob@example.com {{"ts":1700}} $ts
        chatunread_remote $o {unread/not a jid} {{"ts":5}} $ts
        set one [list [chatunread_flag bob@example.com] $::chatunread_events [$::_client chatlist Marks]]
        set ::chatunread_events {}
        chatunread_remote $o unread/bob@example.com "" [incr ts] 1
        list $one [chatunread_flag bob@example.com] $::chatunread_events \
            [dict get [[chatunread_T] own_get unread/bob@example.com] dev]
    } -result {{1 {bob@example.com 1} {bob@example.com 1700}} 0 {bob@example.com 0} 777}

test chatunread-marks-made-on-two-devices-at-once-are-both-kept {a mark made here and another made on another device at once are both kept; the list whole on a node of its own lost one} \
    {*}$chatunread_env -body {
        set o [chatunread_other]
        chatunread_up
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        chatunread_remote $o unread/bob@example.com {{"ts":42}} [expr {[tacky::clock microseconds] + 1000000}]
        list [chatunread_flag alice@example.com] [chatunread_flag bob@example.com] \
            [lmap r [chatunread_store] { lindex $r 0 }]
    } -result {1 1 {alice@example.com bob@example.com}}

test chatunread-mark-while-offline-goes-up-on-ready {a mark made while the session is down is in the store, and goes up with the next session} \
    {*}$chatunread_env -body {
        set o [chatunread_other]
        chatunread_up
        chatunread_roster alice@example.com
        $::_client conn fire_disconnect "link lost"
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set bid [::tacky_sync::BidOf tacky unread/alice@example.com]
        set before [::drafts_srv item $acc $NS_SYNC $bid]
        chatunread_up
        set item [::drafts_srv item $acc $NS_SYNC $bid]
        set xml [::xmpp::client::pte_seal::open [list $NS_SYNC $bid] [::drafts_h::stamp $item] \
            [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
        list [expr {$before eq "" || ![string match *unread/alice* [::tacky::core::xml::write $before]]}] \
            [string match *unread/alice@example.com* $xml]
    } -result {1 1}

test chatunread-move-puts-each-mark-at-its-own-moment {the move reads the old node of a device that held marks, a newer list there replacing them; each mark goes into the store at the moment it was made, and an entry the store holds newer wins} \
    {*}$chatunread_env -body {
        set o [chatunread_other]
        chatunread_up
        ::drafts_h::verify $::_client $acc $o
        chatunread_settle
        chatunread_roster alice@example.com bob@example.com cy@example.com
        set now [tacky::clock microseconds]
        set t0 [expr {$now - 90000000}]
        $::_client setting set -key sync_moved:unread -value 0
        $::_client setting set -key chatlist_unread -value [list alice@example.com $t0]
        $::_client setting set -key chatlist_unread_ts -value $t0
        $::_client chatlist DeclareOld
        ::drafts_srv put $acc $NS_UNREAD current [chatunread_old $o [expr {$now - 10000000}] \
            [list bob@example.com [expr {$now - 80000000}] cy@example.com [expr {$now - 70000000}]]]
        chatunread_remote $o unread/cy@example.com "" [expr {$now - 60000000}] 1
        $::_client conn fire_ready 0
        chatunread_settle
        set bob [[chatunread_T] own_get unread/bob@example.com]
        list [dict keys [$::_client chatlist Marks]] [expr {[dict get $bob ts] == $now - 80000000}] \
            [dict get [[chatunread_T] own_get unread/cy@example.com] del] [$::_client sync moved unread]
    } -result {bob@example.com 1 1 1}

test chatunread-a-far-stamp-kept-heals-and-a-real-old-list-wins {marks kept under a list stamp in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp is lowered (to 1, saved), so the old node's real list replaces the marks at the move} \
    {*}$chatunread_env -body {
        set o [chatunread_other]
        chatunread_up
        ::drafts_h::verify $::_client $acc $o
        chatunread_settle
        chatunread_roster alice@example.com bob@example.com
        set now [tacky::clock microseconds]
        $::_client setting set -key sync_moved:unread -value 0
        $::_client setting set -key chatlist_unread -value [list alice@example.com [expr {$now - 90000000}]]
        $::_client setting set -key chatlist_unread_ts -value 253402300800000000
        $::_client chatlist DeclareOld
        ::drafts_srv put $acc $NS_UNREAD current [chatunread_old $o [expr {$now - 10000000}] \
            [list bob@example.com [expr {$now - 80000000}]]]
        $::_client conn fire_ready 0
        chatunread_settle
        list [expr {[$::_client setting get -key chatlist_unread_ts] == $now - 10000000}] \
            [dict keys [$::_client chatlist Marks]]
    } -result {1 bob@example.com}

cleanupTests
