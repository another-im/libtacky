# The one-time move (syncmigrate.tcl, docs/protocol/sync-0.md section 7) on
# a store shaped as 1.3.0-rc7 left it: this device's drafts, pins and chat
# styles in its settings for ordinary and secret chats (an OTR chat's full
# JID, MTProto secret chats under version 0's and version 1's JID), its
# profile style with a wallpaper over a shared item's 72 KiB and its cover
# with no bytes kept here, and the old nodes on the server. The ordinary
# chats' data reaches the store; the secret chats' stays in the settings
# alone; the images are not shared without their bytes and their old
# nodes stay; with a node left too, a later session publishes nothing over
# the newer items the host put up meanwhile; and a device whose copies were not moved yet
# moves them though the account's move is done.
# protocols: omemo otr
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_SYNC https://ns.another.im/sync/0
set NS_DRAFT https://ns.another.im/drafts/0
set NS_PINS https://ns.another.im/pins/0
set BASE https://ns.another.im/shared/0
set PS https://ns.another.im/profile-style/0
set COVER https://ns.another.im/cover/0

set up_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::up_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS $::tacky_syncmigrate::QUIET_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::tacky_syncmigrate::QUIET_MS 0
    set ::up_migrated {}
    tacky listen sync <Migrated> {apply {{ev} {
        lappend ::up_migrated [list [lsort [dict get $ev -left]] [dict getdef $ev -unmoved {}]]
    }}}
} -extra-cleanup {
    lassign $::up_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS ::tacky_syncmigrate::QUIET_MS
    ::drafts_h::cleanup
    unset -nocomplain ::up_saved ::up_migrated
}]

proc up_settle {} {
    for {set i 0} {$i < 30} {incr i} {
        after 10
        update
        ::drafts_h::settle $::acc
    }
}
proc up_reconnect {} {
    $::_client bus publish <Disconnect>
    $::_client conn fire_ready 0
    up_settle
}
proc up_entry {key} { $::_client sync get -ns shared -key $key }
proc up_has {node} { ::drafts_srv has $::acc $node }
proc up_setting {key} { $::_client setting get -key $key }

# The store as rc7 left it: settings, module state, and the old nodes.
proc up_rc7_store {o ts} {
    set c $::_client
    set otr romeo@example.net/phone
    set v0 bob@tg.example.net/e2e-5
    set v1 bob+e2e-6@tg.example.net
    set st [$c store]
    set a [$c account_id]
    # OTR's secret chat with Romeo's phone, as the otr module keeps it.
    $st commit [list [::tacky::core::storage::op_module_put_text $a otr chats [list $otr]]]
    $c otr LoadChats
    foreach {k v} [list \
            draft:juliet@example.net [list $ts "plain draft"] \
            draft:$otr [list $ts "otr draft"] \
            draft:$v0 [list $ts "mtproto v0 draft"] \
            draft:$v1 [list $ts "mtproto v1 draft"] \
            chatsync_pins [dict create juliet@example.net [list [dict create id p1 at 1 also {}]] \
                $otr [list [dict create id p2 at 2 also {}]] $v1 [list [dict create id p3 at 3 also {}]]] \
            chatsync_pins_ts $ts \
            chatsync_styles [dict create juliet@example.net [dict create accent #222222] \
                $otr [dict create accent #333333] $v0 [dict create accent #444444]] \
            chatsync_styles_ts $ts] {
        $c setting set -key $k -value $v
    }
    # The profile style: its wallpaper 100 000 bytes, over a shared item's
    # 73 728. The cover: its meta kept, its bytes neither here nor on its
    # data node.
    set wall [string repeat W 100000]
    set wsha [::sha1::sha1 -hex $wall]
    set csha [::sha1::sha1 -hex "cover bytes nobody kept"]
    $st commit [list \
        [::tacky::core::storage::op_module_put_text $a profilestyle_meta $::acc \
            [dict create accent #c9a0dc access public background image \
                wallpaper [dict create hash $wsha type image/jpeg width 10 height 20]]] \
        [::tacky::core::storage::op_module_put $a profilestyle_data $wsha $wall] \
        [::tacky::core::storage::op_module_put_text $a cover_meta $::acc \
            [dict create hash $csha type image/jpeg width 30 height 10]]]
    ::drafts_srv put $::acc $::PS current [j style -ns $::PS -accent #c9a0dc -access public -background image {
        j wallpaper -id $wsha -type image/jpeg -width 10 -height 20
    }]
    ::drafts_srv put $::acc $::PS#wallpaper $wsha [j data -ns $::PS#wallpaper -body [binary encode base64 $wall]]
    ::drafts_srv put $::acc $::COVER#metadata $csha [j metadata -ns $::COVER#metadata {
        j info -id $csha -bytes 23 -type image/jpeg -width 30 -height 10
    }]
    ::drafts_srv put $::acc $::COVER#data other [j data -ns $::COVER#data -body [binary encode base64 other]]
    # An old node of the server's: another device's draft.
    ::drafts_srv put $::acc $::NS_DRAFT carol@example.net \
        [::drafts_h::draftFromOther $c $o carol@example.net $ts "from the node"]
    # And one sealed to that device alone: the node is left for it, so the
    # move has something left (before 1.3.0-rc8, it ran again whole).
    set sealed1 https://ns.another.im/sealed/1
    ::drafts_srv put $::acc $::NS_DRAFT zed@example.net [::xmpp::client::pte::wrap $::acc $sealed1 \
        [::xmpp::client::pte_seal::seal [list $::NS_DRAFT zed@example.net] $ts [::drafts_h::draftXml $ts hidden] \
            [list [list [dict get $o dev] [dict get $o pub]]] [dict get $o h] $sealed1]]
    list $otr $v0 $v1
}

test syncmigrate-upgrade-from-an-rc7-store {an rc7 store's move: ordinary chats' drafts, pins and styles in the store, secret chats' not (still in the settings), the over-cap and byte-less images not shared and their old nodes kept; a later session publishes nothing over newer items; a device whose own copies were not moved moves them though the account's move is done} \
    {*}$up_env -body {
        set o [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $o
        set ::tacky_syncmigrate::ENABLED 0
        ::drafts_h::up $::_client $acc laptop
        set ::tacky_syncmigrate::ENABLED 1
        set ts [expr {[clock microseconds] - 5000000}]
        lassign [up_rc7_store $o $ts] otr v0 v1
        up_reconnect

        # 1. What moved, what did not.
        set moved [list [dict get [up_entry draft/juliet@example.net] value] \
            [dict get [up_entry draft/carol@example.net] value] \
            [dict get [up_entry pins/juliet@example.net] exists] \
            [dict get [up_entry chatstyle/juliet@example.net] value]]
        set secret {}
        foreach key [list draft/$otr draft/$v0 draft/$v1 pins/$otr pins/$v1 chatstyle/$otr chatstyle/$v0] {
            lappend secret [dict get [up_entry $key] exists]
        }
        set stayed [list [lindex [up_setting draft:$otr] 1] [lindex [up_setting draft:$v0] 1] \
            [lindex [up_setting draft:$v1] 1] [dict exists [up_setting chatsync_pins] $v1] \
            [dict exists [up_setting chatsync_styles] $otr]]
        set images [list [::drafts_srv item $acc $BASE/open profile-style] \
            [::drafts_srv item $acc $BASE/presence cover] \
            [up_has $PS] [up_has $PS#wallpaper] [up_has $COVER#metadata] [up_has $COVER#data] \
            [up_has $NS_DRAFT] [lindex $::up_migrated 0 1]]
        set status1 [dict get [$::_client sync status] migrated]

        # 2. The host puts up newer items; a later session publishes none
        # over them (and lets the old nodes go, now that the items are there).
        set now [clock microseconds]
        ::drafts_srv put $acc $BASE/open profile-style [j shared -ns $BASE -ts $now -type application/json {
            j value -body {{"accent":"#000000"}}
        }]
        ::drafts_srv put $acc $BASE/presence cover [j shared -ns $BASE -ts $now -type application/json {
            j value -body {{"width":1}}
        }]
        ::drafts_srv clear_publishes
        up_reconnect
        set shared {}
        foreach p [::drafts_srv publishes] {
            if {[string match $BASE/* [lindex $p 1]]} { lappend shared $p }
        }
        set later [list $shared \
            [xsearch [::drafts_srv item $acc $BASE/open profile-style] value -get body] \
            [xsearch [::drafts_srv item $acc $BASE/presence cover] value -get body] \
            [up_has $PS] [up_has $COVER#metadata]]

        # 3. A device whose own copies are not moved yet (its mark not
        # there, nor `migrated` ever reached; the account's marker is)
        # moves its local-only draft.
        [$::_client store] commit [list [::tacky::core::storage::op_module_delete [$::_client account_id] \
            syncmigrate local] [::tacky::core::storage::op_module_delete [$::_client account_id] \
            syncmigrate reached]]
        $::_client setting set -key draft:dave@example.net -value [list [expr {$ts + 1}] "local only"]
        set before [dict get [$::_client sync status] migrated]
        up_reconnect
        set second [list $before [dict get [up_entry draft/dave@example.net] value] \
            [dict get [$::_client sync status] migrated]]

        list $moved $secret $stayed $images $status1 $later $second
    } -result [list \
        {{{"text":"plain draft"}} {{"text":"from the node"}} 1 {{"accent":"#222222"}}} \
        {0 0 0 0 0 0 0} \
        {{otr draft} {mtproto v0 draft} {mtproto v1 draft} 1 1} \
        {{} {} 1 1 1 1 1 {cover profile-style}} \
        1 \
        {{} {{"accent":"#000000"}} {{"width":1}} 0 0} \
        {0 {{"text":"local only"}} 1}]

cleanupTests
