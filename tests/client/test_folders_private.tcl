# Tests for the groups of a room with no bookmark (an MLS channel of a MUX
# room, since 1.3.0; docs/protocol/folders-0.md section 3): bookmarks
# set_groups keeps them in the account's private list (chatlist
# setLooseGroups) instead of refusing, the room's row carries them as
# `groups`, and the list goes to the account's private node
# https://ns.another.im/folders/0 sealed as the pins are; a newer list from
# another own device replaces it and re-emits the rows it changes.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_FOLDERS https://ns.another.im/folders/0
set ROOM chan.mls@mux.example.com

set fp_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::fp_events {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::fp_events [dict get $ev -jid] [dict getdef [dict get $ev -item] groups NONE]
    }}}
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::fp_events
}]

# A room listed with no bookmark: a message of it in the store (as an MLS
# channel's, which no bookmark lists).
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

proc fp_ts {} { $::_client setting get -key chatlist_folders_ts }

proc fp_stored {} { ::drafts_srv item $::acc $::NS_FOLDERS current }

# {tag ns {room {groups} ...}} of the stored list as device $o opens it.
proc fp_opened {o} {
    set node [::tacky::core::xml::parse [::drafts_h::open $::NS_FOLDERS [fp_stored] $o]]
    set out {}
    foreach c [dict get $node children] {
        lappend out [xsearch $c -get @jid] [xsearch $c folder -gather body]
    }
    list [dict get $node tag] [dict get $node ns] $out
}

proc fp_from_other {o ts rooms} {
    set xml [::tacky::core::xml::write [j chats -ns $::NS_FOLDERS {
        foreach {room groups} $rooms {
            j chat -jid $room { foreach g $groups { j folder -body $g } }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_FOLDERS current $ts $xml
}

proc fp_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_FOLDERS} { incr n }
    }
    return $n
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

test folders-private-a-room-not-listed-is-refused {set_groups of a room neither bookmarked nor listed is refused as before} \
    {*}$fp_env -body {
        list [catch {$::_client bookmarks set_groups -jid ghost@mux.example.com -groups Work} e] $e
    } -result {1 {bookmarks set_groups: no bookmark for ghost@mux.example.com}}

test folders-private-same-groups-change-nothing {groups already as asked neither restamp nor publish nor re-emit} \
    {*}$fp_env -body {
        ::drafts_h::up $::_client $acc laptop
        fp_room $ROOM
        $::_client bookmarks set_groups -jid $ROOM -groups Work
        ::drafts_h::settle $acc
        set ts [fp_ts]
        $::_client conn clear
        set ::fp_events {}
        $::_client bookmarks set_groups -jid $ROOM -groups { Work }
        ::drafts_h::settle $acc
        list [expr {[fp_ts] == $ts}] [fp_publishes] $::fp_events
    } -result {1 0 {}}

test folders-private-a-workspace-groups-rule-takes-the-room {a tag's groups rule takes the room by its private groups, as a bookmarked room by its bookmark's} \
    {*}$fp_env -body {
        fp_room $ROOM
        $::_client bookmarks set_groups -jid $ROOM -groups Work
        set work [dict get [tacky tags set -name W -filter {groups Work}] id]
        set home [dict get [tacky tags set -name H -filter {groups Home}] id]
        list [lmap m [tacky tags match -id $work] {dict get $m jid}] \
            [lmap m [tacky tags match -id $home] {dict get $m jid}]
    } -result {chan.mls@mux.example.com?join {}}

test folders-private-is-published-sealed {the list goes to the node as one private item sealed to this device and a trusted own device, stamped as the list here} \
    {*}$fp_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        fp_room $ROOM
        fp_room b.mls@mux.example.com
        $::_client conn clear
        $::_client bookmarks set_groups -jid $ROOM -groups {Work Friends}
        $::_client bookmarks set_groups -jid b.mls@mux.example.com -groups Home
        ::drafts_h::settle $acc
        set item [fp_stored]
        list [dict get [::drafts_h::inner $item] ns] [fp_opened $other] \
            [expr {[::drafts_h::stamp $item] == [fp_ts]}]
    } -result {https://ns.another.im/sealed/1 {chats https://ns.another.im/folders/0 {chan.mls@mux.example.com {Friends Work} b.mls@mux.example.com Home}} 1}

test folders-private-newer-list-from-another-device-is-applied {a newer list another own device sealed and signed replaces ours, takes its stamp, re-emits the rows it changes, leaves junk entries out, and is not published back; an older one changes nothing} \
    {*}$fp_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        fp_room $ROOM
        fp_room b.mls@mux.example.com
        $::_client bookmarks set_groups -jid $ROOM -groups Work
        ::drafts_h::settle $acc
        $::_client conn clear
        set ::fp_events {}
        set ts [expr {[fp_ts] + 5000000}]
        ::drafts_h::event $::_client $acc $::NS_FOLDERS current \
            [fp_from_other $other $ts [list b.mls@mux.example.com {Home { } Home} not-a-room {X} B.MLS@mux.example.com {Y}]]
        ::drafts_h::settle $acc
        set one [list [fp_groups $ROOM] [fp_groups b.mls@mux.example.com] \
            [lsort -stride 2 $::fp_events] [expr {[fp_ts] == $ts}] [fp_publishes]]
        ::drafts_h::event $::_client $acc $::NS_FOLDERS current \
            [fp_from_other $other [expr {$ts - 1}] [list $ROOM Old]]
        ::drafts_h::settle $acc
        list $one [fp_groups $ROOM]
    } -result {{{} Home {b.mls@mux.example.com?join Home chan.mls@mux.example.com?join {}} 1 0} {}}

cleanupTests
