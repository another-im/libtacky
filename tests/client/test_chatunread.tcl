# Tests for a chat marked unread (chatlist.tcl mark_unread, since 1.2.4):
# the row's marked_unread beside a real unread count; the mark taken away
# when the chat is read here (message mark_own_read, chats view, whether
# the read point moved or not), when our read point moves past the moment
# of the mark (a XEP-0490 read point from another device of ours), and by
# mark_unread -on 0, but not by a read point short of it nor by a new
# message from the contact; the marks published to the account's private
# node https://ns.another.im/chatunread/0 sealed and signed as the pins are, a newer
# list from another own device replacing them and re-emitting the rows it
# changes, an older one not, the node read at a connect. A secret chat's
# mark staying here is in test_otr.tcl.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_UNREAD https://ns.another.im/chatunread/0

set chatunread_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::chatunread_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::chatunread_events [dict get $ev -jid] \
            [dict getdef [dict get $ev -item] marked_unread NONE]
    }}}
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::chatunread_events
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

proc chatunread_ts {} { $::_client setting get -key chatlist_unread_ts }

proc chatunread_stored {} { ::drafts_srv item $::acc $::NS_UNREAD current }

# {jid ts ...} of the stored list as device $o opens it.
proc chatunread_opened {o} {
    set node [::tacky::core::xml::parse [::drafts_h::open $::NS_UNREAD [chatunread_stored] $o]]
    set out {}
    foreach c [dict get $node children] { lappend out [xsearch $c -get @jid] }
    list [dict get $node tag] [dict get $node ns] $out
}

proc chatunread_from_other {o ts marks} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_UNREAD {
        foreach {jid at} $marks { j chat -jid $jid -ts $at }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_UNREAD current $ts $xml
}

proc chatunread_event {payload} {
    ::drafts_h::event $::_client $::acc $::NS_UNREAD current $payload
}

proc chatunread_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_UNREAD} { incr n }
    }
    return $n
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
            [chatunread_flag bob@example.com] $::chatunread_events [expr {[chatunread_ts] == $ts}]
    } -result {0 1 0 0 {alice@example.com 1} 1}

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
        list [chatunread_flag alice@example.com] $::chatunread_events [expr {[chatunread_ts] == $ts}]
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

test chatunread-mark-is-published-sealed {a mark goes to the node as one private item sealed to this device and a trusted own device and signed, stamped as the list here; taking it away publishes the list without it} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatunread_roster alice@example.com bob@example.com
        $::_client conn clear
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 1
        ::drafts_h::settle $acc
        set item [chatunread_stored]
        set one [list [dict get [::drafts_h::inner $item] ns] [chatunread_opened $other] \
            [expr {[::drafts_h::stamp $item] == [chatunread_ts]}]]
        $::_client chatlist mark_unread -jid alice@example.com -on 0
        ::drafts_h::settle $acc
        list $one [lindex [chatunread_opened $other] 2]
    } -result {{https://ns.another.im/sealed/1 {chats https://ns.another.im/chatunread/0 {alice@example.com bob@example.com}} 1} bob@example.com}

test chatunread-no-change-publishes-nothing {marking a marked chat or unmarking one that is not marked publishes nothing} \
    {*}$chatunread_env -body {
        ::drafts_h::up $::_client $acc laptop
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        ::drafts_h::settle $acc
        $::_client conn clear
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 0
        ::drafts_h::settle $acc
        chatunread_publishes
    } -result {0}

test chatunread-a-read-here-is-published {a mark taken away by reading the chat here goes to the node} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client chatlist mark_unread -jid bob@example.com -on 1
        ::drafts_h::settle $acc
        set t [expr {[clock microseconds] - 1000000}]
        chatunread_msg alice@example.com $t
        $::_client message mark_own_read -chat alice@example.com -id [row_id_of $::_client alice@example.com $t]
        ::drafts_h::settle $acc
        lindex [chatunread_opened $other] 2
    } -result {bob@example.com}

test chatunread-newer-list-from-another-device-is-applied {a newer list another own device sealed and signed replaces the marks here, takes its stamp, re-emits the rows whose mark came or went, and is not published back} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatunread_roster alice@example.com bob@example.com cy@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        ::drafts_h::settle $acc
        $::_client conn clear
        set ::chatunread_events {}
        set ts [expr {[chatunread_ts] + 5000000}]
        chatunread_event [chatunread_from_other $other $ts [list bob@example.com 1700 ghost@example.com 1800]]
        ::drafts_h::settle $acc
        list [chatunread_flag alice@example.com] [chatunread_flag bob@example.com] \
            [chatunread_flag cy@example.com] [lsort -stride 2 $::chatunread_events] \
            [expr {[chatunread_ts] == $ts}] [chatunread_publishes]
    } -result {0 1 0 {alice@example.com 0 bob@example.com 1} 1 0}

test chatunread-older-list-is-ignored {a list stamped no newer than ours changes nothing; junk entries of a newer one are left out} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatunread_roster alice@example.com bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set ts [chatunread_ts]
        chatunread_event [chatunread_from_other $other [expr {$ts - 1}] [list bob@example.com 5]]
        set older [$::_client setting get -key chatlist_unread]
        chatunread_event [chatunread_from_other $other [expr {$ts + 1000}] \
            [list bob@example.com x {not a jid} 5 bob@example.com 9]]
        list [dict keys $older] [$::_client setting get -key chatlist_unread]
    } -result {alice@example.com {bob@example.com 0}}

test chatunread-server-list-is-read-on-ready {connecting reads the node, and a newer list there is the one in front} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        chatunread_roster alice@example.com
        set ts [expr {[clock microseconds] + 60000000}]
        ::drafts_srv put $acc $NS_UNREAD current [chatunread_from_other $other $ts [list alice@example.com 42]]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [chatunread_flag alice@example.com] [expr {[chatunread_ts] == $ts}]
    } -result {1 1}

test chatunread-mark-while-offline-goes-up-on-ready {a mark made while the session is down is published by the next session's read} \
    {*}$chatunread_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        chatunread_roster alice@example.com
        $::_client conn fire_disconnect "link lost"
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        $::_client conn clear
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::settle $acc
        lindex [chatunread_opened $other] 2
    } -result {alice@example.com}

cleanupTests
