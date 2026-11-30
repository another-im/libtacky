# Tests for the one-time cleanup of the 1.3 betas' data (cleanup.tcl,
# docs/protocol/sync-0.md section 7.2): the old local rows deleted once
# without being read, a matrix-e2e/0 device's rows and version 0 secret
# chats with them, what is current kept; the account's 1.3-beta nodes
# deleted at a session, the 1.2 urn:tacky: nodes never; a failed delete
# tried again at a later session; the installation's old tags settings.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com

set cleanup_env [tacky_env -mock conn -account $acc]

proc cl_store {} { $::_client store }
proc cl_acc {} { $::_client account_id }

proc cl_put {module key value} {
    [cl_store] commit [list [::tacky::core::storage::op_module_put_text [cl_acc] $module $key $value]]
}
proc cl_get {module key} { [cl_store] module_get_text [cl_acc] $module $key }
proc cl_keys {module} { lsort [dict keys [[cl_store] module_prefix [cl_acc] $module]] }

proc cl_chat {chat} {
    [cl_store] commit [list [::tacky::core::storage::op_mtproto_chat_put [cl_acc] $chat \
        [dict create chat_id 5 peer romeo@tg.example access_hash 1 role creator owner laptop \
            state ready created 1 state_blob {}]] \
        [::tacky::core::storage::op_mtproto_file_put [cl_acc] [dict create tg_id 9 chat_jid $chat \
            url mtproto:x/$chat]]]
}
proc cl_chats {} {
    lsort [lmap r [[cl_store] mtproto_chats [cl_acc]] { dict get $r chat_jid }]
}

# The local part again, its mark taken away.
proc cl_local_again {} {
    [cl_store] commit [list [::tacky::core::storage::op_module_delete [cl_acc] cleanup local]]
    $::_client cleanup Local
}

# The pubsub deletes written, {node id} each, of the nodes this module
# deletes or of any urn:tacky: node (another module deletes its own).
proc cl_deletes {} {
    set out {}
    foreach st [$::_client conn get_written] {
        set n [xsearch $st pubsub delete -get @node]
        if {$n in $::tacky_cleanup::NODES || [string match urn:* $n]} {
            lappend out [list $n [xsearch $st -get @id]]
        }
    }
    return $out
}

proc cl_session {} {
    $::_client conn clear
    $::_client conn configure -bound-jid $::acc/laptop
    $::_client conn fire_ready 0
    update
}

proc cl_answer {id {cond ""}} {
    if {$cond eq ""} {
        $::_client conn feed [j iq -type result -id $id -from $::acc]
    } else {
        # With a <text/> first, as ejabberd writes it: the condition counts.
        $::_client conn feed [j iq -type error -id $id -from $::acc {
            j error -type cancel {
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Node not found"
                j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
    }
}

test cleanup-local-deletes-the-betas-rows-unread {the move's state, the profile style's and the cover's, the drafts, pins and chat styles settings go once; the mute list and other settings stay} \
    {*}$cleanup_env -body {
        cl_put syncmigrate local 1
        cl_put syncmigrate retry {x 1}
        cl_put profilestyle_meta user@example.com {accent #123}
        cl_put profilestyle_data abc bytes
        cl_put cover_meta user@example.com {hash h}
        cl_put cover_data h bytes
        foreach k {draft:bob@example.com draft_cleared:bob@example.com chatsync_pins chatsync_pins_ts
                chatsync_styles chatsync_styles_ts chatsync_style_publish chatsync_style_publish_ts
                chatsync_mutes chatlist_unread} {
            cl_put setting $k {1 x}
        }
        cl_local_again
        list [cl_keys syncmigrate] [cl_keys profilestyle_meta] [cl_keys profilestyle_data] \
            [cl_keys cover_meta] [cl_keys cover_data] [cl_keys setting] [cl_get cleanup local]
    } -result {{} {} {} {} {} {chatlist_unread chatsync_mutes} 1}

test cleanup-local-runs-once {once marked, the local part deletes nothing more: a key an old build writes again is left} \
    {*}$cleanup_env -body {
        cl_put setting draft:bob@example.com {1 x}
        $::_client cleanup Local
        cl_keys setting
    } -result draft:bob@example.com

test cleanup-version-0-secret-chats-go {a Telegram secret chat of version 0 (<peer>@D/e2e-<C>) loses its state and files, one of version 1 keeps them} \
    {*}$cleanup_env -body {
        cl_chat romeo@tg.example/e2e-5
        cl_chat romeo+e2e-6@tg.example
        cl_local_again
        set db [[cl_store] db]
        list [cl_chats] [$db eval {SELECT chat_jid FROM mtproto_file ORDER BY chat_jid}]
    } -result {romeo+e2e-6@tg.example romeo+e2e-6@tg.example}

test cleanup-a-matrix-e2e-device-goes {a device id that is not megolm-0 §1.2's (the gateway's ten letters) takes every matrix row with it} \
    {*}$cleanup_env -body {
        cl_put matrix account {device_id YAFQQNSTVK mxid @user:example.com}
        cl_put matrix device/@bob:matrix.org/BOBDEV {ed25519 x}
        [cl_store] commit [list [::tacky::core::storage::op_module_put [cl_acc] matrix olm_account bytes]]
        cl_local_again
        cl_keys matrix
    } -result {}

test cleanup-a-megolm-device-stays {a device of megolm/0 (sixteen base32 characters) keeps its rows} \
    {*}$cleanup_env -body {
        cl_put matrix account {device_id ABCDEFGHIJKLMNO2 mxid @user:example.com}
        cl_put matrix device/@bob:example.com/X {ed25519 x}
        cl_local_again
        cl_keys matrix
    } -result {account device/@bob:example.com/X}

test cleanup-remote-deletes-the-betas-nodes-not-urn {at a session the account's 1.3-beta nodes are deleted, no urn:tacky: node is touched, nothing is read; every answer in (a result, item-not-found, feature-not-implemented) marks it done} \
    {*}$cleanup_env -body {
        cl_session
        set d [cl_deletes]
        set nodes [lmap x $d { lindex $x 0 }]
        set i 0
        foreach x $d {
            cl_answer [lindex $x 1] [lindex {"" item-not-found feature-not-implemented} [expr {[incr i] % 3}]]
        }
        update
        set reads 0
        foreach st [$::_client conn get_written] {
            if {[string match https://ns.another.im/*/0* [xsearch $st pubsub items -get @node]]
                    && [xsearch $st pubsub items -get @node] in $nodes} { incr reads }
        }
        list [lsort $nodes] [llength [lsearch -all -glob $nodes urn:*]] $reads [cl_get cleanup remote]
    } -result {{https://ns.another.im/autofetch/0 https://ns.another.im/chatstyle/0 https://ns.another.im/cover/0#data https://ns.another.im/cover/0#metadata https://ns.another.im/drafts/0 https://ns.another.im/pins/0 https://ns.another.im/profile-style/0 https://ns.another.im/profile-style/0#wallpaper https://ns.another.im/style-publish/0 https://ns.another.im/tags/0} 0 0 1}

test cleanup-remote-a-failed-delete-is-tried-at-a-later-session {a delete refused otherwise leaves the mark unset; the same session does not ask again, the next one does, and once all are gone it is marked and never asked again} \
    {*}$cleanup_env -body {
        cl_session
        set d [cl_deletes]
        foreach x [lrange $d 1 end] { cl_answer [lindex $x 1] }
        cl_answer [lindex $d 0 1] internal-server-error
        update
        set out [list [cl_get cleanup remote]]
        cl_session
        lappend out [llength [cl_deletes]]
        # A later session.
        set [$::_client cleanup info vars Tried] 0
        cl_session
        set d [cl_deletes]
        lappend out [llength $d]
        foreach x $d { cl_answer [lindex $x 1] }
        update
        lappend out [cl_get cleanup remote]
        set [$::_client cleanup info vars Tried] 0
        cl_session
        lappend out [llength [cl_deletes]]
    } -result {{} 0 10 1 0}

test cleanup-installation-old-tags-settings-go {the installation's tags_custom, tags_ts and workspaces_default go; tags_active, a host's, stays} \
    -setup {
        tacky_fixture_create [lindex [dict get [tacky_modes] direct] 0] -transfer builtin
    } -cleanup { tacky destroy } -body {
        foreach k {tags_custom tags_ts workspaces_default tags_active} { tacky setting set -key $k -value x }
        set db [tacky storage store]
        ::tacky_cleanup::installation $db
        lmap k {tags_custom tags_ts workspaces_default tags_active} { tacky setting get -key $k }
    } -result {{} {} {} x}

cleanupTests
