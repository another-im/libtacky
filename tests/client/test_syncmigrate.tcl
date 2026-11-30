# Tests for the one-time move of the older feature nodes into the sync store
# and shared items (syncmigrate.tcl, docs/protocol/sync-0.md section 7): the
# 1.3 nodes and the 1.2 urn:tacky: ones read once, sealed items opened under
# their own mechanism, the well-known entries written under the old stamps,
# read back before any old node is deleted; a node holding an item this
# device cannot open left, and the marker then not written; a kept list's
# 1.2 node deleted only once its 1.3 node holds an item; nothing read again
# once the marker is there.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_SYNC https://ns.another.im/sync/0
set NS_DRAFT https://ns.another.im/drafts/0
set NS_PINS https://ns.another.im/pins/0
set NS_STYLE https://ns.another.im/chatstyle/0
set NS_PUBLISH https://ns.another.im/style-publish/0
set URN_DRAFT urn:tacky:drafts:0
set URN_MUTE urn:tacky:mute:0
set NS_MUTE https://ns.another.im/mute/0
set BASE https://ns.another.im/shared/0

set sm_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::sm_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS $::tacky_syncmigrate::QUIET_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::tacky_syncmigrate::QUIET_MS 0
    set ::sm_migrated {}
    set ::sm_unmoved {}
    tacky listen sync <Migrated> {apply {{ev} {
        lappend ::sm_migrated [list [dict get $ev -moved] [lsort [dict get $ev -deleted]] [lsort [dict get $ev -left]]]
        lappend ::sm_unmoved [dict getdef $ev -unmoved {}]
    }}}
} -extra-cleanup {
    lassign $::sm_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS ::tacky_syncmigrate::QUIET_MS
    ::drafts_h::cleanup
    unset -nocomplain ::sm_saved ::sm_migrated ::sm_unmoved
}]

proc sm_settle {} {
    for {set i 0} {$i < 10} {incr i} {
        after 2
        update
        ::drafts_h::settle $::acc
    }
}

# A 1.2 item: $text sealed under urn:tacky:sealed:1 as item $id of $node by
# device $o, to this client and $o.
proc sm_urn_item {o node id ts text} {
    set me [::drafts_h::self $::_client]
    set urn urn:tacky:sealed:1
    ::xmpp::client::pte::wrap $::acc $urn [::xmpp::client::pte_seal::seal [list $node $id] $ts $text \
        [list [list [dict get $me dev] [dict get $me pub]] [list [dict get $o dev] [dict get $o pub]]] \
        [dict get $o h] $urn]
}

proc sm_entry {key} { $::_client sync get -ns shared -key $key }
proc sm_has {node} { ::drafts_srv has $::acc $node }

# Bring the account up with the move held back, seed the server, then let
# the move run at the next connect.
proc sm_up {} {
    set ::tacky_syncmigrate::ENABLED 0
    ::drafts_h::up $::_client $::acc laptop
    set ::tacky_syncmigrate::ENABLED 1
}
proc sm_reconnect {} {
    $::_client bus publish <Disconnect>
    $::_client conn fire_ready 0
    sm_settle
    # The move waits for the store with timers: let them run out.
    for {set i 0} {$i < 20} {incr i} {
        after 15
        update
        ::drafts_h::settle $::acc
    }
}

proc sm_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

test syncmigrate-moves-the-1.3-nodes-and-deletes-them {drafts, pins, chat styles and the publish flag on their 1.3 nodes become the well-known store entries under the old stamps; once the store reads back, the old nodes are deleted and the marker written} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT romeo@example.net \
            [::drafts_h::draftFromOther $::_client $o romeo@example.net $ts "See you at eight"]
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $ts \
            [::tacky::core::xml::write [j pins -ns $NS_PINS {
                j chat -jid romeo@example.net { j message -id s1 -at 2026-10-21T13:58:02Z { j also -id o1 } }
            }]]]
        ::drafts_srv put $acc $NS_STYLE current [::drafts_h::pteFromOther $::_client $o $NS_STYLE current $ts \
            "<styles xmlns='$NS_STYLE'><chat jid='romeo@example.net' wallpaper='plain' accent='#c9a0dc'/><chat color='#112233'/></styles>"]
        ::drafts_srv put $acc $NS_PUBLISH current [::drafts_h::pteFromOther $::_client $o $NS_PUBLISH current $ts \
            "<publish xmlns='$NS_PUBLISH' on='1'/>"]
        sm_reconnect
        list [dict get [sm_entry draft/romeo@example.net] value] \
            [expr {[dict get [sm_entry draft/romeo@example.net] ts] == $ts}] \
            [dict get [sm_entry pins/romeo@example.net] value] \
            [dict get [sm_entry chatstyle/romeo@example.net] value] \
            [dict get [sm_entry chatstyle] value] [dict get [sm_entry style-publish] value] \
            [sm_has $NS_DRAFT] [sm_has $NS_PINS] [sm_has $NS_STYLE] [sm_has $NS_PUBLISH] \
            [dict get [$::_client sync status] migrated] [lindex $::sm_migrated 0 2]
    } -result {{{"text":"See you at eight"}} 1 {[{"id":"s1","at":1792591082,"also":["o1"]}]} {{"wallpaper":"plain","accent":"#c9a0dc"}} {{"color":"#112233"}} {{"on":true}} 0 0 0 0 1 {}}

test syncmigrate-opens-1.2-items-under-their-own-mechanism {a 1.2 draft on urn:tacky:drafts:0, sealed under urn:tacky:sealed:1, is moved and its node deleted} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 2000000}]
        set xml [::tacky::core::xml::write [j draft -ns $URN_DRAFT -ts 2026-10-21T14:03:07Z -usec 0 { j body -body "from 0.8" }]]
        ::drafts_srv put $acc $URN_DRAFT juliet@example.net [sm_urn_item $o $URN_DRAFT juliet@example.net $ts $xml]
        sm_reconnect
        list [dict get [sm_entry draft/juliet@example.net] value] [sm_has $URN_DRAFT]
    } -result {{{"text":"from 0.8"}} 0}

test syncmigrate-keeps-a-node-it-cannot-open {an old node holding an item sealed to another device alone is left, to be tried again (tacky/migrate-left), and the marker is written all the same: the move does not run again whole} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        set to777 [list [list 777 [dict get $o pub]]]
        ::drafts_srv put $acc $NS_DRAFT bob@example.net [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_DRAFT bob@example.net] $ts \
                [::drafts_h::draftXml $ts hidden] $to777 [dict get $o h] https://ns.another.im/sealed/1]]
        sm_reconnect
        list [sm_has $NS_DRAFT] [dict get [$::_client sync status] migrated] [lindex $::sm_migrated 0 2] \
            [dict get [$::_client sync raw tacky migrate-left] value]
    } -result [list 1 1 [list $NS_DRAFT] "\[\"$NS_DRAFT\"\]"]

test syncmigrate-a-kept-lists-1.2-node-goes-once-its-1.3-node-is-there {urn:tacky:mute:0 is deleted when the 1.3 mute node holds a list, and left when it does not} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        ::drafts_srv put $acc $URN_MUTE current [j chats -ns $URN_MUTE]
        ::drafts_srv drop $acc $NS_MUTE
        sm_reconnect
        set first [list [sm_has $URN_MUTE] [dict get [$::_client sync status] migrated]]
        tacky chats mute -acc $acc -jid bob@example.com
        sm_settle
        sm_reconnect
        list $first [sm_has $URN_MUTE] [dict get [$::_client sync status] migrated]
    } -result {{1 1} 0 1}

test syncmigrate-the-profile-style-becomes-a-shared-item {our profile style kept here becomes the shared item profile-style with its wallpaper as a blob, open for a public one; the old nodes are deleted} \
    {*}$sm_env -body {
        sm_up
        set bytes [string repeat W 500]
        set sha1 [::sha1::sha1 -hex $bytes]
        set st [$::_client store]
        $st commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] profilestyle_meta $acc \
            [dict create accent #c9a0dc access public background image \
                wallpaper [dict create hash $sha1 type image/jpeg bytes 500 width 10 height 20]]] \
            [::tacky::core::storage::op_module_put [$::_client account_id] profilestyle_data $sha1 $bytes]]
        ::drafts_srv put $acc https://ns.another.im/profile-style/0 current \
            [j style -ns https://ns.another.im/profile-style/0 -accent #c9a0dc -access public]
        sm_reconnect
        set item [::drafts_srv item $acc $BASE/open profile-style]
        set h [binary encode hex [::tacky::crypto::digest sha-256 $bytes]]
        list [xsearch $item value -get body] [xsearch $item blob -get @hash] \
            [expr {[::drafts_srv item $acc "$BASE/open#data" $h] ne ""}] \
            [sm_has https://ns.another.im/profile-style/0]
    } -result [list "{\"accent\":\"#c9a0dc\",\"background\":\"image\",\"wallpaper\":\"[binary encode hex [::tacky::crypto::digest sha-256 [string repeat W 500]]]\"}" [binary encode hex [::tacky::crypto::digest sha-256 [string repeat W 500]]] 1 0]

test syncmigrate-nothing-deleted-when-the-store-does-not-read-back {a store publish the server refuses leaves every old node in place and no marker} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT romeo@example.net \
            [::drafts_h::draftFromOther $::_client $o romeo@example.net $ts "kept"]
        ::drafts_srv refuse $NS_SYNC internal-server-error
        sm_reconnect
        list [sm_has $NS_DRAFT] [dict get [$::_client sync status] migrated] [llength [::drafts_srv removals]]
    } -result {1 0 0}

test syncmigrate-runs-once {with the marker in the store a connect reads no old node} \
    {*}$sm_env -body {
        sm_up
        sm_reconnect
        set m [dict get [$::_client sync status] migrated]
        $::_client conn clear
        sm_reconnect
        set asked 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] in [list $NS_DRAFT $NS_PINS $URN_DRAFT]} { incr asked }
        }
        list $m $asked
    } -result {1 0}

test syncmigrate-two-devices-write-the-same-entries {the move made twice from the same old item writes one entry with the old stamp: the second changes nothing} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        set first [$::_client sync put shared draft/x@example.net {{"text":"a"}} $ts 777]
        set again [$::_client sync put shared draft/x@example.net {{"text":"a"}} $ts 777]
        list $first $again [dict get [sm_entry draft/x@example.net] value]
    } -result {1 0 {{"text":"a"}}}

# This device's legacy copies, as an rc7 kept them in its settings.
proc sm_legacy {args} {
    foreach {k v} $args { $::_client setting set -key $k -value $v }
}

test syncmigrate-secret-chats-stay-on-the-device {this device's drafts, pins and chat styles of an MTProto secret chat (version 0's and version 1's JID shapes) are not moved into the store, which every own device reads: they stay in its settings; an ordinary chat's are moved} \
    {*}$sm_env -body {
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        set v0 bob@tg.example.net/e2e-7
        set v1 bob+e2e-7@tg.example.net
        sm_legacy draft:$v0 [list $ts "secret zero"] draft:$v1 [list $ts "secret one"] \
            draft:romeo@example.net [list $ts "plain"] \
            chatsync_pins [dict create $v1 [list [dict create id p1 at 1 also {}]] \
                romeo@example.net [list [dict create id p2 at 2 also {}]]] chatsync_pins_ts $ts \
            chatsync_styles [dict create $v0 [dict create accent #111111] romeo@example.net [dict create accent #222222]] \
            chatsync_styles_ts $ts
        sm_reconnect
        list [dict get [sm_entry draft/$v0] exists] [dict get [sm_entry draft/$v1] exists] \
            [dict get [sm_entry pins/$v1] exists] [dict get [sm_entry chatstyle/$v0] exists] \
            [dict get [sm_entry draft/romeo@example.net] value] [dict get [sm_entry pins/romeo@example.net] exists] \
            [dict get [sm_entry chatstyle/romeo@example.net] value] \
            [lindex [$::_client setting get -key draft:$v1] 1]
    } -result {0 0 0 0 {{"text":"plain"}} 1 {{"accent":"#222222"}} {secret one}}

# Our cover as this device kept it (the 1.2 cover module): meta and bytes.
proc sm_cover {bytes {meta {}}} {
    set sha1 [::sha1::sha1 -hex $bytes]
    set st [$::_client store]
    set acc_id [$::_client account_id]
    set ops [list [::tacky::core::storage::op_module_put_text $acc_id cover_meta $::acc \
        [dict merge [dict create hash $sha1 type image/jpeg width 30 height 10] $meta]]]
    if {$bytes ne ""} { lappend ops [::tacky::core::storage::op_module_put $acc_id cover_data $sha1 $bytes] }
    $st commit $ops
    return $sha1
}

test syncmigrate-a-public-profiles-cover-is-open {the cover of a profile whose visibility is basic or public was on open nodes, and becomes an open shared item; a contacts-only profile's, a presence one} \
    {*}$sm_env -body {
        sm_up
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] vcard visibility basic]]
        sm_cover [string repeat C 300]
        sm_reconnect
        list [expr {[::drafts_srv item $acc $BASE/open cover] ne ""}] [expr {[::drafts_srv item $acc $BASE/presence cover] ne ""}]
    } -result {1 0}

set NS_COVER_META https://ns.another.im/cover/0#metadata
set NS_COVER_DATA https://ns.another.im/cover/0#data

# Our old cover nodes on the server: its metadata naming $sha1, its bytes.
proc sm_cover_nodes {bytes} {
    set sha1 [::sha1::sha1 -hex $bytes]
    ::drafts_srv put $::acc $::NS_COVER_META $sha1 [j metadata -ns $::NS_COVER_META {
        j info -id $sha1 -bytes [string length $bytes] -type image/jpeg -width 30 -height 10
    }]
    ::drafts_srv put $::acc $::NS_COVER_DATA $sha1 [j data -ns $::NS_COVER_DATA -body [binary encode base64 $bytes]]
    return $sha1
}

test syncmigrate-an-image-not-kept-here-is-read-from-its-old-node {a cover this device kept the meta of but not the bytes is shared with the bytes its old data node holds, and only then are its old nodes deleted} \
    {*}$sm_env -body {
        sm_up
        set bytes [string repeat D 400]
        sm_cover "" [dict create hash [sm_cover_nodes $bytes]]
        sm_reconnect
        set item [::drafts_srv item $acc $BASE/presence cover]
        list [xsearch $item blob -get @hash] [sm_has $NS_COVER_META] [sm_has $NS_COVER_DATA]
    } -result [list [binary encode hex [::tacky::crypto::digest sha-256 [string repeat D 400]]] 0 0]

test syncmigrate-an-image-over-the-cap-keeps-its-old-nodes {a cover whose bytes are more than a shared item's may be (72 KiB, where the old nodes took 128) is not shared without its image: no item, its old nodes kept, the rest of the move done} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set bytes [string repeat E 100000]
        sm_cover_nodes $bytes
        sm_cover $bytes
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT romeo@example.net \
            [::drafts_h::draftFromOther $::_client $o romeo@example.net $ts "moved"]
        sm_reconnect
        list [::drafts_srv item $acc $BASE/presence cover] [sm_has $NS_COVER_META] [sm_has $NS_COVER_DATA] \
            [sm_has $NS_DRAFT] [dict get [sm_entry draft/romeo@example.net] exists]
    } -result {{} 1 1 0 1}

test syncmigrate-an-item-that-does-not-parse-keeps-its-node {a draft item that opens but is no draft is not taken: its node stays, the rest moves and its nodes go} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT romeo@example.net \
            [::drafts_h::pteFromOther $::_client $o $NS_DRAFT romeo@example.net $ts "<nodraft xmlns='x'/>"]
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $ts \
            "<pins xmlns='$NS_PINS'><chat jid='romeo@example.net'><message id='s1' at='2026-10-21T13:58:02Z'/></chat></pins>"]
        sm_reconnect
        list [sm_has $NS_DRAFT] [sm_has $NS_PINS] [dict get [sm_entry pins/romeo@example.net] exists]
    } -result {1 0 1}

test syncmigrate-an-entry-the-store-refuses-keeps-its-node {a draft the store refuses (over 16 KiB) is not moved: its node stays and its key is named in <Migrated> -unmoved} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT juliet@example.net \
            [::drafts_h::draftFromOther $::_client $o juliet@example.net $ts [string repeat x 17000]]
        sm_reconnect
        list [sm_has $NS_DRAFT] [lindex $::sm_unmoved 0]
    } -result {1 draft/juliet@example.net}

# Our own shared item $key as another device (or the host) published it.
proc sm_own_shared {aud key value ts} {
    ::drafts_srv put $::acc $::BASE/$aud $key [j shared -ns $::BASE -ts $ts -type application/json {
        j value -body $value
    }]
}

# Our profile style as this device kept it (1.2's profilestyle module).
proc sm_profile_style {accent} {
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] \
        profilestyle_meta $::acc [dict create accent $accent access public]]]
    ::drafts_srv put $::acc https://ns.another.im/profile-style/0 current \
        [j style -ns https://ns.another.im/profile-style/0 -accent $accent -access public]
}

test syncmigrate-a-shared-item-there-already-is-not-published-over {our profile style is not published when we have a profile-style item already (newer, from another device or the host): the item stays as it was, and the old nodes go} \
    {*}$sm_env -body {
        sm_up
        sm_profile_style #c9a0dc
        sm_own_shared open profile-style {{"accent":"#000000"}} [clock microseconds]
        sm_reconnect
        list [xsearch [::drafts_srv item $acc $BASE/open profile-style] value -get body] \
            [sm_has https://ns.another.im/profile-style/0]
    } -result {{{"accent":"#000000"}} 0}

test syncmigrate-a-left-node-alone-is-tried-again {once the account's move is done with a node left, a later session reads that node alone: what opens now is moved and the node deleted, and nothing else is done again (no shared item published over a newer one, no other old node read)} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        sm_profile_style #c9a0dc
        set ts [expr {[clock microseconds] - 1000000}]
        set to777 [list [list 777 [dict get $o pub]]]
        ::drafts_srv put $acc $NS_DRAFT bob@example.net [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_DRAFT bob@example.net] $ts \
                [::drafts_h::draftXml $ts hidden] $to777 [dict get $o h] https://ns.another.im/sealed/1]]
        sm_reconnect
        set first [list [sm_has $NS_DRAFT] [llength $::sm_migrated] [dict get [sm_entry draft/bob@example.net] exists]]
        # Device 777 seals it again for us; the host restyles the profile.
        ::drafts_srv put $acc $NS_DRAFT bob@example.net [::drafts_h::draftFromOther $::_client $o bob@example.net $ts "now open"]
        sm_own_shared open profile-style {{"accent":"#000000"}} [clock microseconds]
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $ts \
            "<pins xmlns='$NS_PINS'/>"]
        $::_client conn clear
        sm_reconnect
        set asked {}
        foreach st [$::_client conn get_written] {
            set n [xsearch $st pubsub items -get @node]
            if {$n in [list $NS_DRAFT $NS_PINS $URN_DRAFT]} { lappend asked $n }
        }
        list $first [sm_has $NS_DRAFT] [dict get [sm_entry draft/bob@example.net] value] \
            [dict get [$::_client sync raw tacky migrate-left] del] \
            [xsearch [::drafts_srv item $acc $BASE/open profile-style] value -get body] \
            [lsort -unique $asked] [sm_has $NS_PINS] [llength $::sm_migrated]
    } -result [list {1 1 0} 0 {{"text":"now open"}} 1 {{"accent":"#000000"}} [list $NS_DRAFT] 1 2]

test syncmigrate-an-item-no-device-of-ours-can-open-is-given-up {an item signed by a device no longer ours can never open: its node is kept as it is (never deleted) but not tried again, and the move is done} \
    {*}$sm_env -body {
        sm_up
        set gone [omemo_peer $acc 888]
        set ts [expr {[clock microseconds] - 1000000}]
        set me [::drafts_h::self $::_client]
        ::drafts_srv put $acc $NS_DRAFT bob@example.net [::xmpp::client::pte::wrap $acc https://ns.another.im/sealed/1 \
            [::xmpp::client::pte_seal::seal [list $NS_DRAFT bob@example.net] $ts \
                [::drafts_h::draftXml $ts lost] [list [list [dict get $me dev] [dict get $me pub]]] $gone \
                https://ns.another.im/sealed/1]]
        sm_reconnect
        set r [list [sm_has $NS_DRAFT] [dict get [$::_client sync status] migrated] [lindex $::sm_migrated 0 2] \
            [$::_client sync raw tacky migrate-left]]
        $gone destroy
        set r
    } -result [list 1 1 [list $NS_DRAFT] {}]

# Item $id of $node as device $o seals it to itself alone (not to us).
# A 1.2 node's item is sealed under urn:tacky:sealed:1.
proc sm_sealed_to_other {o node id ts text} {
    set mech [expr {[string match urn:tacky:* $node] ? "urn:tacky:sealed:1" : "https://ns.another.im/sealed/1"}]
    ::xmpp::client::pte::wrap $::acc $mech [::xmpp::client::pte_seal::seal [list $node $id] $ts $text \
        [list [list [dict get $o dev] [dict get $o pub]]] [dict get $o h] $mech]
}

proc sm_pins_xml {args} {
    set x "<pins xmlns='$::NS_PINS'>"
    foreach chat $args { append x "<chat jid='$chat'><message id='m-$chat' at='2026-10-21T13:58:02Z'/></chat>" }
    append x "</pins>"
}

test syncmigrate-an-older-whole-list-does-not-bring-chats-back {a pins list opened only when tried again is taken only when newer than the list the move took (tacky/migrate-lists): an older one's chats do not come back; a newer one's replace it, a chat it lacks given a tombstone} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set t1 [expr {[clock microseconds] - 3000000}]
        set t2 [expr {$t1 + 1000000}]
        set t3 [expr {$t2 + 1000000}]
        sm_legacy chatsync_pins [dict create romeo@example.net [list [dict create id p1 at 1 also {}]]] chatsync_pins_ts $t2
        ::drafts_srv put $acc $NS_PINS current [sm_sealed_to_other $o $NS_PINS current $t1 \
            [sm_pins_xml romeo@example.net juliet@example.net]]
        sm_reconnect
        set first [list [dict get [sm_entry pins/romeo@example.net] exists] [sm_has $NS_PINS]]
        # The older list opens for us now: not taken.
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $t1 \
            [sm_pins_xml romeo@example.net juliet@example.net]]
        sm_reconnect
        set older [list [dict get [sm_entry pins/juliet@example.net] exists] [sm_has $NS_PINS]]
        # A newer one, left on the urn: name and opened later.
        ::drafts_srv put $acc urn:tacky:pins:0 current [sm_sealed_to_other $o urn:tacky:pins:0 current $t3 \
            [sm_pins_xml juliet@example.net]]
        $::_client sync put tacky migrate-left {["urn:tacky:pins:0"]} [expr {[tacky::clock microseconds] + 1000}] 0
        sm_reconnect
        ::drafts_srv put $acc urn:tacky:pins:0 current [sm_urn_item $o urn:tacky:pins:0 current $t3 \
            [string map [list $NS_PINS urn:tacky:pins:0] [sm_pins_xml juliet@example.net]]]
        sm_reconnect
        list $first $older [dict get [sm_entry pins/juliet@example.net] exists] \
            [dict get [sm_entry pins/romeo@example.net] deleted] \
            [expr {[dict get [sm_entry pins/romeo@example.net] ts] == $t3}] [sm_has urn:tacky:pins:0]
    } -result {{1 1} {0 0} 1 1 1 0}

test syncmigrate-a-second-device-moves-its-own-copies {with the account's move done by another device (the marker in the store), this device still moves its own drafts, once: `sync status` says migrated only then, and <Migrated> tells it} \
    {*}$sm_env -body {
        sm_up
        set ts [expr {[clock microseconds] - 1000000}]
        $::_client sync put tacky migrated {{"v":1}} [tacky::clock microseconds] 777
        set before [dict get [$::_client sync status] migrated]
        sm_legacy draft:romeo@example.net [list $ts "offline here"]
        sm_reconnect
        list $before [dict get [sm_entry draft/romeo@example.net] value] \
            [dict get [$::_client sync status] migrated] [llength $::sm_migrated]
    } -result {0 {{"text":"offline here"}} 1 1}

test syncmigrate-a-store-that-never-reaches-the-server-takes-this-devices-copies {a server without private PEP leaves the store local: this device's drafts and pins go into it all the same, and `sync status` says migrated; offline before, it does not} \
    {*}$sm_env -body {
        sm_up
        $::_client bus publish <Disconnect>
        set offline [list [dict get [$::_client sync status] state] [dict get [$::_client sync status] migrated]]
        set ts [expr {[clock microseconds] - 1000000}]
        sm_legacy draft:romeo@example.net [list $ts "kept"] \
            chatsync_pins [dict create romeo@example.net [list [dict create id p1 at 1 also {}]]] chatsync_pins_ts $ts
        ::drafts_srv refuse_read $NS_SYNC feature-not-implemented
        sm_reconnect
        list $offline [dict get [$::_client sync status] state] [dict get [sm_entry draft/romeo@example.net] value] \
            [dict get [sm_entry pins/romeo@example.net] exists] [dict get [$::_client sync status] migrated]
    } -result {{offline 0} local {{"text":"kept"}} 1 1}

test syncmigrate-waits-through-the-stores-grace {a bucket of the store not readable here holds the move's entries back for the store's grace (longer than the move's own limit): the move waits it out and is done in that session} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set saved [list $::tacky_sync::UNREAD_GRACE_MS $::tacky_syncmigrate::QUIET_LIMIT_MS]
        set ::tacky_sync::UNREAD_GRACE_MS 400
        set ::tacky_syncmigrate::QUIET_LIMIT_MS 50
        set ts [expr {[clock microseconds] - 1000000}]
        set bid [::tacky_sync::BidOf shared draft/romeo@example.net]
        ::drafts_srv put $acc $NS_SYNC $bid [sm_sealed_to_other $o $NS_SYNC $bid $ts \
            "<bucket xmlns='$NS_SYNC' id='$bid'/>"]
        sm_legacy draft:romeo@example.net [list $ts "after the grace"]
        sm_reconnect
        for {set i 0} {$i < 100 && ![dict get [$::_client sync status] migrated]} {incr i} {
            after 20
            update
            ::drafts_h::settle $acc
        }
        lassign $saved ::tacky_sync::UNREAD_GRACE_MS ::tacky_syncmigrate::QUIET_LIMIT_MS
        list [dict get [$::_client sync status] migrated] [llength $::sm_migrated]
    } -result {1 1}

test syncmigrate-a-left-list-naming-no-old-node-is-cleared {tacky/migrate-left naming nothing the move knows is cleared at the next session rather than looked at in every one} \
    {*}$sm_env -body {
        sm_up
        $::_client sync put tacky migrated {{"v":1}} [tacky::clock microseconds] 777
        $::_client setting set -key draft:x@example.net -value ""
        $::_client sync put tacky migrate-left {["urn:example:nothing"]} [expr {[tacky::clock microseconds] + 1}] 777
        sm_reconnect
        dict get [$::_client sync raw tacky migrate-left] del
    } -result 1

test syncmigrate-a-write-before-the-move-is-merged-not-lost {the D1 race: before the move ran, the host pinned a message and restyled a chat the old nodes had pins and a style for; the move's older values are merged into the newer ones (pins united, the style per field), not lost to them, and only then are the old nodes deleted} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set ts [expr {[clock microseconds] - 2000000}]
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $ts \
            [sm_pins_xml romeo@example.net]]
        ::drafts_srv put $acc $NS_STYLE current [::drafts_h::pteFromOther $::_client $o $NS_STYLE current $ts \
            "<styles xmlns='$NS_STYLE'><chat jid='romeo@example.net' wallpaper='plain' accent='#c9a0dc'/></styles>"]
        # The host, not holding its writes: pins and a style made without
        # what the old nodes hold.
        $::_client sync set -ns shared -key pins/romeo@example.net -value {[{"id":"new","at":1792591999,"also":[]}]}
        $::_client sync set -ns shared -key chatstyle/romeo@example.net -value {{"accent":"#000000"}}
        sm_reconnect
        list [dict get [sm_entry pins/romeo@example.net] value] [dict get [sm_entry chatstyle/romeo@example.net] value] \
            [sm_has $NS_PINS] [sm_has $NS_STYLE] [dict get [$::_client sync status] migrated]
    } -result {{[{"id":"m-romeo@example.net","at":1792591082,"also":[]},{"id":"new","at":1792591999,"also":[]}]} {{"wallpaper":"plain","accent":"#000000"}} 0 0 1}

test syncmigrate-migrated-stays-once-reached {a store local for a while (no private PEP) says migrated once this device's copies are in; when it then reaches the server before the account's move is done, migrated stays true, the host's writes meanwhile are early (pre), and the move merges into them} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        ::drafts_srv refuse_read $NS_SYNC feature-not-implemented
        sm_reconnect
        set local [list [dict get [$::_client sync status] state] [dict get [$::_client sync status] migrated]]
        # The server gets PEP; the move is held back a session.
        ::drafts_srv accept $NS_SYNC
        set ts [expr {[clock microseconds] - 2000000}]
        ::drafts_srv put $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $o $NS_PINS current $ts \
            [sm_pins_xml romeo@example.net]]
        set ::tacky_syncmigrate::ENABLED 0
        sm_reconnect
        set ready [list [dict get [$::_client sync status] state] [dict get [$::_client sync status] migrated]]
        $::_client sync set -ns shared -key pins/romeo@example.net -value {[{"id":"new","at":1,"also":[]}]}
        set pre [dict get [$::_client sync raw shared pins/romeo@example.net] pre]
        set ::tacky_syncmigrate::ENABLED 1
        sm_reconnect
        list $local $ready $pre [dict get [sm_entry pins/romeo@example.net] value] [sm_has $NS_PINS] \
            [dict get [$::_client sync status] migrated]
    } -result {{local 1} {ready 1} 1 {[{"id":"m-romeo@example.net","at":1792591082,"also":[]},{"id":"new","at":1,"also":[]}]} 0 1}

# Time goes by for the left nodes' backoff: each is due now.
proc sm_time_passes {} {
    set st [[$::_client store] module_get_text [$::_client account_id] syncmigrate retry]
    dict for {node r} $st { dict set st $node next 0 }
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] \
        syncmigrate retry $st]]
}

# The wait (ms) before $node is tried again, as kept.
proc sm_backoff {node} {
    set st [[$::_client store] module_get_text [$::_client account_id] syncmigrate retry]
    expr {[dict get $st $node next] - [tacky::clock milliseconds]}
}

test syncmigrate-a-node-that-never-opens-backs-off-then-is-given-up {an item signed by a device still listed as ours that never opens here: its node is tried again at the next session, then after a wait that doubles up to a cap, and after RETRY_TRIES tries given up on this device (kept in syncmigrate/gaveup, the node never deleted, migrate-left kept for the other devices); `migrated` is true throughout} \
    {*}$sm_env -body {
        set o [sm_other]
        sm_up
        set saved [list $::tacky_syncmigrate::RETRY_FIRST_MS $::tacky_syncmigrate::RETRY_MAX_MS $::tacky_syncmigrate::RETRY_TRIES]
        set ::tacky_syncmigrate::RETRY_FIRST_MS 60000
        set ::tacky_syncmigrate::RETRY_MAX_MS 100000
        set ::tacky_syncmigrate::RETRY_TRIES 4
        set ts [expr {[clock microseconds] - 1000000}]
        ::drafts_srv put $acc $NS_DRAFT bob@example.net [sm_sealed_to_other $o $NS_DRAFT bob@example.net $ts \
            [::drafts_h::draftXml $ts hidden]]
        set asked {}
        set mig {}
        set waits {}
        # Try 1 (the move), due at the next session (a wait below 0); try
        # 2, then 60 s; not due; try 3, then 100 s (120 capped); not due;
        # try 4: given up; never again.
        foreach passes {0 0 0 1 0 1 1 0} {
            if {$passes} { sm_time_passes }
            $::_client conn clear
            sm_reconnect
            set n 0
            foreach st [$::_client conn get_written] {
                if {[xsearch $st pubsub items -get @node] eq $NS_DRAFT} { incr n }
            }
            lappend asked $n
            lappend mig [dict get [$::_client sync status] migrated]
            if {![catch {sm_backoff $NS_DRAFT} w]} { lappend waits [expr {$w / 10000}] }
        }
        lassign $saved ::tacky_syncmigrate::RETRY_FIRST_MS ::tacky_syncmigrate::RETRY_MAX_MS ::tacky_syncmigrate::RETRY_TRIES
        set st [[$::_client store] module_get_text [$::_client account_id] syncmigrate gaveup]
        list $asked [lsort -unique $mig] [lsort -unique $waits] [dict keys $st] [sm_has $NS_DRAFT] \
            [dict get [$::_client sync raw tacky migrate-left] value] \
            [[$::_client store] module_get_text [$::_client account_id] syncmigrate retry]
    } -result [list {1 1 0 1 0 1 0 0} 1 {-1 5 9} [list $NS_DRAFT] 1 "\[\"$NS_DRAFT\"\]" {}]

cleanupTests
