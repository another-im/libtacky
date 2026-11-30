# Tests for the store's merge of its well-known keys (syncmerge.tcl and
# sync.tcl's Resolve, docs/protocol/sync-0.md section 4.1): the rules
# themselves (workspaces per record, pins united by id, chat styles per
# field, the hosts' JSON passed through untouched where it is not read);
# an entry written before this device saw the account's move (`pre`, on the
# wire too) merged into rather than over what it never saw, here, from
# another device's bucket and on reading back; the move's own entry merged
# into a newer early one; last writer wins everywhere else (drafts, a
# write made once the move was seen, a delete of what its writer saw).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_SYNC https://ns.another.im/sync/0

set mg_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::mg_events {}
    set ::mg_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::tacky_syncmigrate::ENABLED 0
    tacky listen sync <Changed> {apply {{ev} {
        lappend ::mg_events [list [dict get $ev -key] [dict get $ev -value] [dict get $ev -remote]]
    }}}
} -extra-cleanup {
    lassign $::mg_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    set ::tacky_syncmigrate::ENABLED 1
    ::drafts_h::cleanup
    unset -nocomplain ::mg_events ::mg_saved
}]

proc mg_merge {rule newer older} { ::tacky_syncmerge::merge $rule $newer $older }

proc mg_up {} { ::drafts_h::up $::_client $::acc laptop }
proc mg_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}
proc mg_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}
proc mg_get {key} { $::_client sync get -ns shared -key $key }
proc mg_raw {key} { $::_client sync raw shared $key }
# This device's move done and seen: its own copies moved, the marker in.
proc mg_moved {} {
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] \
        syncmigrate local 1]]
    $::_client sync put tacky migrated {{"v":1}} [tacky::clock microseconds] 777
}
# The move's own entry: an old item's value under its old stamp.
proc mg_move {key value ts} { $::_client sync put shared $key $value $ts 0 0 1 }

# The plaintext of the store's item $id as device $o opens it.
proc mg_open {id o} {
    set item [::drafts_srv item $::acc $::NS_SYNC $id]
    if {$item eq ""} { return "" }
    ::xmpp::client::pte_seal::open [list $::NS_SYNC $id] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]
}
# {k pre value} of each entry of a bucket's plaintext.
proc mg_entries {xml} {
    if {$xml eq ""} { return {} }
    lmap e [xsearch [::tacky::core::xml::parse $xml] e] {
        list [xsearch $e -get @k] [xsearch $e -get @pre] [xsearch $e -get body]
    }
}
proc mg_bucket_xml {bid entries} {
    ::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e $entries {
            lassign $e key value ts dev pre del
            set a [list -space shared -k $key -ts $ts -dev $dev]
            if {$pre eq "1"} { lappend a -pre 1 }
            if {$del eq "1"} { j e {*}$a -del 1 } else { j e {*}$a -body $value }
        }
    }]
}

# -- the rules -------------------------------------------------------------------

test syncmerge-rules-by-key {workspaces, pins and the chat styles merge; a draft, the publish flag, a host's own key and libtacky's are last writer wins} \
    -body {
        lmap {ns key} {shared workspaces shared pins/a@example.net shared chatstyle shared chatstyle/a@example.net
            shared draft/a@example.net shared style-publish org.example.app workspaces tacky migrated} {
            ::tacky_syncmerge::rule $ns $key
        }
    } -result {workspaces pins style style {} {} {} {}}

test syncmerge-pins-united-by-id {the newer list in its order, a pin only the older has after the one it follows there (first when it follows none); every member as written, ones nobody reads too} \
    -body {
        list [mg_merge pins {[{"id":"a","at":1},{"id":"c","at":3}]} \
                {[{"id":"z","at":0},{"id":"a","at":1},{"id":"b","at":2,"also":["x"],"note":{"deep":[1,"]"]}},{"id":"c","at":3}]}] \
            [mg_merge pins {[]} {[{"id":"a"}]}] \
            [mg_merge pins {[{"id":"a","at":5}]} {[{"id":"a","at":1}]}]
    } -result [list {[{"id":"z","at":0},{"id":"a","at":1},{"id":"b","at":2,"also":["x"],"note":{"deep":[1,"]"]}},{"id":"c","at":3}]} \
        {[{"id":"a"}]} {[{"id":"a","at":5}]}]

test syncmerge-styles-per-field {the newer style's fields, and those only the older sets (the image whole, as one field)} \
    -body {
        mg_merge style {{"accent":"#111111","image":{"url":"aesgcm://n","size":2}}} \
            {{"wallpaper":"plain","accent":"#222222","dim":0.5,"image":{"url":"aesgcm://o","size":1,"width":9}}}
    } -result {{"wallpaper":"plain","accent":"#111111","dim":0.5,"image":{"url":"aesgcm://n","size":2}}}

test syncmerge-workspaces-per-record {each workspace at its newer stamp, one removed no earlier than it dropped, removals and gone keys united at their newest, the switch as its newer stamp set it, the order of the value with the newer stamps and a workspace only the other has after the one it follows there} \
    -body {
        set newer {{"enabled":true,"enabled_ts":50,"workspaces":[{"id":"d","name":"Chats","filter":{"auto":"default"},"ts":1},{"id":"w1","name":"Work","filter":{"groups":["w"]},"ts":40}],"removed":[{"id":"w3","ts":45}],"gone":[{"key":"acc:a","ts":30}],"x":"newer"}}
        set older {{"enabled":false,"enabled_ts":20,"workspaces":[{"id":"d","name":"Chats","filter":{"auto":"default"},"ts":1},{"id":"w2","name":"Family","filter":{"chats":["m@example.net"]},"ts":10},{"id":"w1","name":"Old work","filter":{},"ts":5},{"id":"w3","name":"Gone","filter":{},"ts":44}],"removed":[{"id":"w9","ts":3}],"gone":[{"key":"acc:a","ts":10},{"key":"acc:b","ts":12}],"x":"older","y":1}}
        set m [::tacky::core::json::parse [mg_merge workspaces $newer $older]]
        list [lmap w [dict get $m workspaces] {list [dict get $w id] [dict get $w name]}] \
            [lmap r [dict get $m removed] {list [dict get $r id] [dict get $r ts]}] \
            [lmap g [dict get $m gone] {list [dict get $g key] [dict get $g ts]}] \
            [dict get $m enabled] [dict get $m enabled_ts] [dict get $m x] [dict get $m y] \
            [string equal [mg_merge workspaces $newer $older] [mg_merge workspaces $older $newer]]
    } -result {{{d Chats} {w2 Family} {w1 Work}} {{w3 45} {w9 3}} {{acc:a 30} {acc:b 12}} true 50 newer 1 1}

test syncmerge-a-value-not-its-json-is-refused {a pins value that is no array, a style that is no object, text that is no JSON: an error, nothing merged} \
    -body {
        lmap {rule a b} {pins {{"id":"a"}} {[]} style {[1]} {{}} workspaces {not json} {{}}} {
            catch {mg_merge $rule $a $b}
        }
    } -result {1 1 1}

# -- in the store ----------------------------------------------------------------

test syncmerge-an-early-write-is-pre-on-the-wire {a host's write to a well-known key before this device saw the account's move goes up with pre='1'; another key's does not, nor one made once the move was seen} \
    {*}$mg_env -body {
        set o [mg_other]
        mg_up
        $::_client sync set -ns shared -key pins/a@example.net -value {[{"id":"p1"}]}
        $::_client sync set -ns shared -key draft/a@example.net -value {{"text":"hi"}}
        mg_settle
        set early {}
        foreach key {pins/a@example.net draft/a@example.net} {
            lappend early [lindex [lsearch -inline -index 0 [mg_entries [mg_open [::tacky_sync::BidOf shared $key] $o]] $key] 1]
        }
        lappend early [dict get [mg_raw pins/a@example.net] pre]
        mg_moved
        $::_client sync set -ns shared -key pins/b@example.net -value {[{"id":"p2"}]}
        mg_settle
        set bid [::tacky_sync::BidOf shared pins/b@example.net]
        set later [list [lindex [lsearch -inline -index 0 [mg_entries [mg_open $bid $o]] pins/b@example.net] 1]]
        list $early $later
    } -result {{1 {} 1} {{}}}

test syncmerge-the-moves-entry-merges-into-a-newer-early-write {the D1 race: the host pinned a message before the move ran; the move's older list is united with it under a fresh stamp, not lost to it; a chat style keeps the fields of both} \
    {*}$mg_env -body {
        mg_up
        set old [expr {[tacky::clock microseconds] - 5000000}]
        $::_client sync set -ns shared -key pins/a@example.net -value {[{"id":"new","at":9}]}
        $::_client sync set -ns shared -key chatstyle/a@example.net -value {{"accent":"#000000"}}
        set hostTs [dict get [mg_get pins/a@example.net] ts]
        set ::mg_events {}
        set r [list [mg_move pins/a@example.net {[{"id":"old1","at":1},{"id":"old2","at":2}]} $old] \
            [mg_move chatstyle/a@example.net {{"wallpaper":"plain","accent":"#c9a0dc"}} $old]]
        list $r [dict get [mg_get pins/a@example.net] value] [dict get [mg_get chatstyle/a@example.net] value] \
            [expr {[dict get [mg_get pins/a@example.net] ts] > $hostTs}] [dict get [mg_raw pins/a@example.net] pre] \
            [lmap e $::mg_events {lindex $e 2}]
    } -result {{1 1} {[{"id":"old1","at":1},{"id":"old2","at":2},{"id":"new","at":9}]} {{"wallpaper":"plain","accent":"#000000"}} 1 0 {1 1}}

test syncmerge-an-early-write-over-the-moved-value-merges {the race the other way: the move put its value first, and a host still early writes a list made without it; the two are united, and the host is told the merge} \
    {*}$mg_env -body {
        mg_up
        mg_move pins/a@example.net {[{"id":"old1","at":1}]} [expr {[tacky::clock microseconds] - 5000000}]
        set ::mg_events {}
        set v [$::_client sync set -ns shared -key pins/a@example.net -value {[{"id":"new","at":9}]}]
        list [dict get $v value] [dict get [mg_get pins/a@example.net] value] $::mg_events
    } -result {{[{"id":"old1","at":1},{"id":"new","at":9}]} {[{"id":"old1","at":1},{"id":"new","at":9}]} {{pins/a@example.net {[{"id":"old1","at":1},{"id":"new","at":9}]} 1}}}

test syncmerge-last-writer-wins-once-the-move-was-seen {with this device's move done and the marker in, a write over a moved value replaces it (a pin taken away stays away), and the move's older list does not come back over a newer one} \
    {*}$mg_env -body {
        mg_up
        mg_moved
        set old [expr {[tacky::clock microseconds] - 5000000}]
        mg_move pins/a@example.net {[{"id":"old1"},{"id":"old2"}]} $old
        $::_client sync set -ns shared -key pins/a@example.net -value {[{"id":"old2"}]}
        set r [mg_move pins/a@example.net {[{"id":"old1"},{"id":"old3"}]} [expr {$old + 1}]]
        list $r [dict get [mg_get pins/a@example.net] value]
    } -result {0 {[{"id":"old2"}]}}

test syncmerge-drafts-are-last-writer-wins {a draft typed before the move is newer than the moved one by the user's own doing: it stays as typed} \
    {*}$mg_env -body {
        mg_up
        $::_client sync set -ns shared -key draft/a@example.net -value {{"text":"typed now"}}
        list [mg_move draft/a@example.net {{"text":"older"}} [expr {[tacky::clock microseconds] - 5000000}]] \
            [dict get [mg_get draft/a@example.net] value]
    } -result {0 {{"text":"typed now"}}}

test syncmerge-an-early-delete-gives-the-moved-value-back {pins set and taken away before the move: the delete took away only what its writer had written, so the moved list stands, under a fresh stamp; a delete of the moved value itself stays a delete} \
    {*}$mg_env -body {
        mg_up
        set old [expr {[tacky::clock microseconds] - 5000000}]
        $::_client sync set -ns shared -key pins/a@example.net -value {[{"id":"x"}]}
        $::_client sync delete -ns shared -key pins/a@example.net
        set tomb [list [dict get [mg_raw pins/a@example.net] del] [dict get [mg_raw pins/a@example.net] pre]]
        mg_move pins/a@example.net {[{"id":"old"}]} $old
        mg_move pins/b@example.net {[{"id":"old"}]} $old
        $::_client sync delete -ns shared -key pins/b@example.net
        list $tomb [dict get [mg_get pins/a@example.net] value] [dict get [mg_raw pins/a@example.net] pre] \
            [dict get [mg_get pins/b@example.net] exists] [dict get [mg_raw pins/b@example.net] pre]
    } -result {{1 1} {[{"id":"old"}]} 0 0 0}

test syncmerge-workspaces-of-the-move-merge-into-any-newer-value {the move's workspaces meet a newer value written once the move was seen: merged per workspace all the same (each carries its stamp): one only the move had comes in, one the newer value removed stays out} \
    {*}$mg_env -body {
        mg_up
        mg_moved
        $::_client sync set -ns shared -key workspaces -value {{"workspaces":[{"id":"a","name":"A2","filter":{},"ts":100}],"removed":[{"id":"c","ts":100}],"gone":[]}}
        mg_move workspaces {{"workspaces":[{"id":"a","name":"A1","filter":{},"ts":50},{"id":"b","name":"B","filter":{},"ts":50},{"id":"c","name":"C","filter":{},"ts":50}],"removed":[],"gone":[]}} 60
        set again [mg_move workspaces {{"workspaces":[{"id":"a","name":"A1","filter":{},"ts":50},{"id":"b","name":"B","filter":{},"ts":50}],"removed":[],"gone":[]}} 60]
        set m [::tacky::core::json::parse [dict get [mg_get workspaces] value]]
        list [lmap w [dict get $m workspaces] {dict get $w name}] [lmap r [dict get $m removed] {dict get $r id}] $again
    } -result {{A2 B} c 0}

test syncmerge-the-move-errs-on-a-merge-it-cannot-make {a newer early value that is not the JSON its key holds: the move's put fails (TACKY SYNC MERGE), so its old node stays; a host's own write is last writer wins} \
    {*}$mg_env -body {
        mg_up
        $::_client sync set -ns shared -key pins/a@example.net -value {not json}
        list [catch {mg_move pins/a@example.net {[{"id":"old"}]} 5} msg opts] [dict get $opts -errorcode] \
            [dict get [mg_get pins/a@example.net] value]
    } -result {1 {TACKY SYNC MERGE} {not json}}

test syncmerge-another-devices-early-entry-merges-with-ours {an early pin list from another device's bucket, newer than the moved one held here, is merged with it here and the merge goes up (no pre on it); an early entry over an early one is last writer wins} \
    {*}$mg_env -body {
        set o [mg_other]
        mg_up
        mg_moved
        set key pins/a@example.net
        set bid [::tacky_sync::BidOf shared $key]
        mg_move $key {[{"id":"old"}]} 5
        mg_settle
        set now [tacky::clock microseconds]
        set ::mg_events {}
        ::drafts_h::event $::_client $acc $NS_SYNC $bid [::drafts_h::pteFromOther $::_client $o $NS_SYNC $bid \
            [expr {$now + 20}] [mg_bucket_xml $bid [list [list $key {[{"id":"theirs"}]} [expr {$now + 10}] 777 1]]]]
        mg_settle
        set node [mg_entries [mg_open $bid $o]]
        set mine [lsearch -inline -index 0 $node $key]
        list [dict get [mg_get $key] value] [lrange $mine 1 2] [lmap e $::mg_events {lindex $e 2}]
    } -result {{[{"id":"old"},{"id":"theirs"}]} {{} {[{"id":"old"},{"id":"theirs"}]}} 1}

test syncmerge-reading-back-merges-an-early-entry-first {the move's reading back finds a newer early entry on the node: merged here, `again` (what this device holds goes up first); once the node holds it all, 1} \
    {*}$mg_env -body {
        set o [mg_other]
        mg_up
        mg_moved
        set key pins/a@example.net
        set bid [::tacky_sync::BidOf shared $key]
        mg_move $key {[{"id":"old"}]} 5
        mg_settle
        set now [tacky::clock microseconds]
        ::drafts_srv put $acc $NS_SYNC $bid [::drafts_h::pteFromOther $::_client $o $NS_SYNC $bid \
            [expr {$now + 20}] [mg_bucket_xml $bid [list [list $key {[{"id":"theirs"}]} [expr {$now + 10}] 777 1]]]]
        set ::mg_v {}
        $::_client sync verify [list shared $key 5] {apply {{ok} { lappend ::mg_v $ok }}}
        mg_settle
        set first [list $::mg_v [dict get [mg_get $key] value]]
        set ::mg_v {}
        $::_client sync verify [list shared $key 5] {apply {{ok} { lappend ::mg_v $ok }}}
        mg_settle
        list $first $::mg_v
    } -result {{again {[{"id":"old"},{"id":"theirs"}]}} 1}

cleanupTests
