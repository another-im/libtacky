# Tests for the groups of a room with no bookmark (since 1.3.0; docs/protocol/folders-0.md section 3): bookmarks
# set_groups keeps them in the account's private list (chatlist
# setLooseGroups) instead of refusing, the room's row carries them as
# `groups`, and the list goes to the sync store's open tier as an entry
# folders/<room> ["name",...] per room (docs/protocol/sync-0.md section
# 7.4), a tombstone for a room whose groups went; another device's entry
# replaces the room's groups here and re-emits its row; and the old node
# https://ns.another.im/folders/0 is moved into the store once.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_FOLDERS https://ns.another.im/folders/0
set NS_SYNC https://ns.another.im/sync/0
set ROOM chan.mls@mux.example.com

set fp_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::fp_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::fp_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::fp_events [dict get $ev -jid] [dict getdef [dict get $ev -item] groups NONE]
    }}}
} -extra-cleanup {
    lassign $::fp_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::fp_events ::fp_saved
}]

# A room listed with no bookmark: a message of it in the store.
proc fp_room {room} {
    $::_client message messagestore store [list [dict create chat_jid $room?join \
        timestamp [clock microseconds] from_jid $room/mira body hi server_id "" own_id "" \
        raw_xml "" server_status ""]]
}

proc fp_row {chat} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $chat} { return $e }
    }
    return ""
}

proc fp_groups {room} { dict getdef [fp_row $room?join] groups MISSING }

proc fp_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

proc fp_up {} {
    ::drafts_h::up $::_client $::acc laptop
    fp_settle
}

proc fp_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc fp_T {} { $::_client sync tier open }

# {room value ...} of every live groups entry, in key order.
proc fp_store {} {
    set out {}
    foreach {k e} [[fp_T] own_list folders/] { lappend out [string range $k 8 end] [dict get $e value] }
    return $out
}

# Another device ($o) publishes one entry {key value ts ?del?} in its bucket.
proc fp_remote {o key value ts {del 0}} {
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
    fp_settle
}

# The old node's list as device $o published it in 1.3.10, stamped $ts.
proc fp_old {o ts rooms} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_FOLDERS {
        foreach {room groups} $rooms {
            j chat -jid $room { foreach g $groups { j folder -body $g } }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_FOLDERS current $ts $xml
}

test folders-private-set-groups-of-a-room-with-no-bookmark {bookmarks set_groups of a room listed with no bookmark keeps its groups (trimmed, sorted, repeats out) in the private list and re-emits its row with them; an empty list takes them away; no bookmark is made} \
    {*}$fp_env -body {
        fp_room $ROOM
        set before [fp_groups $ROOM]
        set ::fp_events {}
        $::_client bookmarks set_groups -jid $ROOM -groups {Work { Friends } Work}
        set one [list [fp_groups $ROOM] $::fp_events [llength [$::_client bookmarks get]]]
        $::_client bookmarks set_groups -jid $ROOM -groups {}
        list $before $one [fp_groups $ROOM]
    } -result {{} {{Friends Work} {chan.mls@mux.example.com?join {Friends Work}} 0} {}}

test folders-private-a-group-that-reads-as-a-number-stays-its-name {a group named 007 or 0x10 is that name on the row, not 7 or 16} \
    {*}$fp_env -body {
        fp_room $ROOM
        set out {}
        foreach g {007 0x10 1e5 NaN} {
            $::_client bookmarks set_groups -jid $ROOM -groups [list $g]
            lappend out [fp_groups $ROOM]
        }
        set out
    } -result {007 0x10 1e5 NaN}

test folders-private-a-room-not-listed-is-refused {set_groups of a room neither bookmarked nor listed is refused as before} \
    {*}$fp_env -body {
        list [catch {$::_client bookmarks set_groups -jid ghost@mux.example.com -groups Work} e] $e
    } -result {1 {bookmarks set_groups: no bookmark for ghost@mux.example.com}}

test folders-private-same-groups-change-nothing {groups already as asked write nothing to the store and re-emit nothing} \
    {*}$fp_env -body {
        fp_up
        fp_room $ROOM
        $::_client bookmarks set_groups -jid $ROOM -groups Work
        set before [[fp_T] own_list folders/ -deleted 1]
        set ::fp_events {}
        $::_client bookmarks set_groups -jid $ROOM -groups { Work }
        list [expr {[[fp_T] own_list folders/ -deleted 1] eq $before}] $::fp_events
    } -result {1 {}}

test folders-private-groups-are-an-entry {a room's groups are an entry folders/<room>, sorted, and go up sealed in the store's bucket; taking them away leaves a tombstone} \
    {*}$fp_env -body {
        set o [fp_other]
        fp_up
        fp_room $ROOM
        fp_room b.mls@mux.example.com
        $::_client bookmarks set_groups -jid $ROOM -groups {Work Friends}
        $::_client bookmarks set_groups -jid b.mls@mux.example.com -groups Home
        fp_settle
        set bid [::tacky_sync::BidOf tacky folders/$ROOM]
        set item [::drafts_srv item $acc $NS_SYNC $bid]
        set xml [::xmpp::client::pte_seal::open [list $NS_SYNC $bid] [::drafts_h::stamp $item] \
            [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
        set one [list [fp_store] [string match "*Friends*" $xml]]
        $::_client bookmarks set_groups -jid b.mls@mux.example.com -groups {}
        list $one [fp_store] [dict get [[fp_T] own_get folders/b.mls@mux.example.com] del]
    } -result {{{b.mls@mux.example.com {["Home"]} chan.mls@mux.example.com {["Friends","Work"]}} 1} {chan.mls@mux.example.com {["Friends","Work"]}} 1}

test folders-private-a-remote-entry-is-applied {another device's entry replaces the room's groups here (cleaned: trimmed, repeats and blanks out, sorted) and re-emits its row; its tombstone takes them away; a key that is no room is left out} \
    {*}$fp_env -body {
        set o [fp_other]
        fp_up
        fp_room $ROOM
        fp_room b.mls@mux.example.com
        $::_client bookmarks set_groups -jid $ROOM -groups Work
        fp_settle
        set ::fp_events {}
        set ts [expr {[tacky::clock microseconds] + 1000000}]
        fp_remote $o folders/b.mls@mux.example.com {["Home"," ","Home","Away"]} $ts
        fp_remote $o folders/not-a-room {["X"]} $ts
        set one [list [fp_groups b.mls@mux.example.com] $::fp_events [dict keys [$::_client chatlist Folders]]]
        set ::fp_events {}
        fp_remote $o folders/$ROOM "" [incr ts] 1
        list $one [fp_groups $ROOM] $::fp_events
    } -result {{{Away Home} {b.mls@mux.example.com?join {Away Home}} {chan.mls@mux.example.com b.mls@mux.example.com}} {} {chan.mls@mux.example.com?join {}}}

test folders-private-move-puts-the-old-list-at-its-stamp {the move reads the old node of a device that held groups, a newer list there replacing them; each room goes into the store at the list's stamp, and an entry the store holds newer wins} \
    {*}$fp_env -body {
        set o [fp_other]
        fp_up
        ::drafts_h::verify $::_client $acc $o
        fp_settle
        fp_room $ROOM
        fp_room b.mls@mux.example.com
        set now [tacky::clock microseconds]
        $::_client setting set -key sync_moved:folders -value 0
        $::_client setting set -key chatlist_folders -value [list $ROOM Old]
        $::_client setting set -key chatlist_folders_ts -value [expr {$now - 90000000}]
        $::_client chatlist DeclareOld
        ::drafts_srv put $acc $NS_FOLDERS current [fp_old $o [expr {$now - 80000000}] \
            [list $ROOM {Work} b.mls@mux.example.com {Home}]]
        fp_remote $o folders/b.mls@mux.example.com {["Newer"]} [expr {$now - 70000000}]
        $::_client conn fire_ready 0
        fp_settle
        list [fp_groups $ROOM] [fp_groups b.mls@mux.example.com] \
            [expr {[dict get [[fp_T] own_get folders/$ROOM] ts] == $now - 80000000}] \
            [$::_client sync moved folders]
    } -result {Work Newer 1 1}

test folders-private-a-far-stamp-kept-heals-and-a-real-old-list-wins {groups kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp is lowered (to 1, saved), so the old node's real list replaces them at the move} \
    {*}$fp_env -body {
        set o [fp_other]
        fp_up
        ::drafts_h::verify $::_client $acc $o
        fp_settle
        fp_room $ROOM
        set now [tacky::clock microseconds]
        $::_client setting set -key sync_moved:folders -value 0
        $::_client setting set -key chatlist_folders -value [list $ROOM Old]
        $::_client setting set -key chatlist_folders_ts -value 253402300800000000
        $::_client chatlist DeclareOld
        ::drafts_srv put $acc $NS_FOLDERS current [fp_old $o [expr {$now - 80000000}] [list $ROOM {Work}]]
        $::_client conn fire_ready 0
        fp_settle
        list [expr {[$::_client setting get -key chatlist_folders_ts] == $now - 80000000}] [fp_groups $ROOM]
    } -result {1 Work}

cleanupTests
