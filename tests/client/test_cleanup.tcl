# Tests for the one-time cleanup of the 1.3 betas' data (cleanup.tcl,
# docs/protocol/sync-0.md section 7.2): the old local rows deleted once
# without being read, a matrix-e2e/0 device's rows and version 0 secret
# chats with them, what is current kept; the account's 1.3-beta nodes
# deleted at a session, the 1.2 urn:tacky: nodes never; a failed delete
# tried again at a later session; the installation's old tags settings.
# The drafts and pins libtacky 1.2 kept in the account's settings go into
# the sync store once before they are deleted (the 0.8 -> 0.9 upgrade).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com

set cleanup_env [tacky_env -mock conn -own-pep 1 -account $acc]
set cleanup_pep_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-cleanup { ::drafts_h::cleanup }]

# These clients' OMEMO lists are never answered: what waits for a new
# device's lists (omemo FirstListing) waits no longer than an update.
set ::xmpp::client::omemo::FIRST_LIST_HOLD_MS 0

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

test cleanup-remote-waits-for-a-new-devices-omemo-lists {at a first sign-in the deletes go out behind the OMEMO lists of the device, or once their time is up, and once} \
    {*}$cleanup_env -body {
        set ::xmpp::client::omemo::FIRST_LIST_HOLD_MS 200
        try { cl_session } finally { set ::xmpp::client::omemo::FIRST_LIST_HOLD_MS 0 }
        set out [llength [cl_deletes]]
        # Its lists are never answered: 200 ms are the most.
        after 400 {set ::cl_waited 1}
        vwait ::cl_waited
        lappend out [llength [cl_deletes]]
        $::_client bus publish omemo:<ListsOut>
        lappend out [llength [cl_deletes]]
    } -result {0 10 10}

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


# The account settings exactly as libtacky v1.2.27's mute.tcl writes
# them (SaveDraft, SaveCleared, PinsChanged): draft:<chat> a {TS TEXT}
# list in microseconds, draft_cleared:<chat> the clear's microseconds,
# chatsync_pins a dict chat -> [{id ID at SECS}...], chatsync_pins_ts.
proc cl_v1227 {} {
    set c $::_client
    $c setting set -key draft:bob@example.com -value [list 1764000000000001 "half a thought – été"]
    $c setting set -key draft:room@conference.example.com?join -value [list 1764000000000002 "to the room"]
    $c setting set -key draft:carol@example.com -value [list 1764000000000003 "sent since"]
    $c setting set -key draft_cleared:carol@example.com -value 1764000000000009
    $c setting set -key draft:dave@example.com -value [list 1764000000000020 "typed after a clear"]
    $c setting set -key draft_cleared:dave@example.com -value 1764000000000010
    $c setting set -key draft:eve@example.com/phone -value [list 1764000000000004 "off the record"]
    $c setting set -key draft:romeo+e2e-6@tg.example -value [list 1764000000000005 "secret"]
    $c setting set -key draft:frank@example.com -value [list 1764000000000006 "older than the store"]
    set pins [dict create \
        bob@example.com [list [dict create id s1 at 1764000100] [dict create id s2 at 1764000200]] \
        room@conference.example.com?join [list [dict create id r1 at 1764000300]] \
        eve@example.com/phone [list [dict create id o1 at 1764000400]]]
    $c setting set -key chatsync_pins -value $pins
    $c setting set -key chatsync_pins_ts -value 1764000500000000
    [cl_store] commit [list [::tacky::core::storage::op_module_put_text [cl_acc] otr chats eve@example.com/phone]]
}

# {exists deleted ts value} of a shared entry, the value parsed.
proc cl_entry {key} {
    set e [$::_client sync get -ns shared -key $key]
    set v [dict get $e value]
    if {$v ne ""} { set v [::tacky::core::json::parse $v] }
    list [dict get $e exists] [dict get $e deleted] [dict get $e ts] $v
}

test cleanup-carries-the-1.2-drafts-and-pins-into-the-sync-store {an account's drafts and pinned messages as libtacky 1.2.27 kept them in its settings go into the sync store once, at their own stamps, before the settings go: a draft as draft/<chat> {"text"}, one cleared after it was written as a tombstone at the clear, pins as pins/<chat> in pin order; a secret chat's stay out; an entry the store holds newer stays} \
    {*}$cleanup_env -body {
        cl_v1227
        $::_client sync put shared draft/frank@example.com {{"text":"newer"}} 1764000000000099 777
        cl_local_again
        set out {}
        foreach k {draft/bob@example.com draft/room@conference.example.com?join draft/carol@example.com
                draft/dave@example.com draft/eve@example.com/phone draft/romeo+e2e-6@tg.example
                draft/frank@example.com pins/bob@example.com pins/room@conference.example.com?join
                pins/eve@example.com/phone} {
            lappend out $k [cl_entry $k]
        }
        lappend out pending [expr {[dict get [$::_client sync status] pending] > 0}]
        lappend out left [lsearch -all -inline -regexp [cl_keys setting] {^(draft|chatsync_pins)}]
        lappend out pins [$::_client setting get -key chatsync_pins]
    } -result [list \
        draft/bob@example.com [list 1 0 1764000000000001 [list text "half a thought – été"]] \
        draft/room@conference.example.com?join {1 0 1764000000000002 {text {to the room}}} \
        draft/carol@example.com {0 1 1764000000000009 {}} \
        draft/dave@example.com {1 0 1764000000000020 {text {typed after a clear}}} \
        draft/eve@example.com/phone {0 0 0 {}} \
        draft/romeo+e2e-6@tg.example {0 0 0 {}} \
        draft/frank@example.com {1 0 1764000000000099 {text newer}} \
        pins/bob@example.com {1 0 1764000500000000 {{id s1 at 1764000100} {id s2 at 1764000200}}} \
        pins/room@conference.example.com?join {1 0 1764000500000000 {{id r1 at 1764000300}}} \
        pins/eve@example.com/phone {0 0 0 {}} \
        pending 1 left {chatsync_pins chatsync_pins_ts draft:eve@example.com/phone} \
        pins {eve@example.com/phone {{id o1 at 1764000400}}}]

test cleanup-a-secret-chats-1.2-draft-and-pins-stay-on-the-device {an OTR chat's and an MTProto secret chat's 1.2 drafts, their clears and pins stay in the account settings, the pins list holding those chats alone, while every other chat's go; a version 0 secret chat, gone with the cleanup, keeps nothing; none of it is in a backup's view of the settings} \
    {*}$cleanup_env -body {
        set c $::_client
        cl_chat romeo+e2e-6@tg.example
        cl_chat juliet@tg.example/e2e-7
        [cl_store] commit [list [::tacky::core::storage::op_module_put_text [cl_acc] otr chats eve@example.com/phone]]
        $c setting set -key draft:eve@example.com/phone -value [list 1764000000000004 "off the record"]
        $c setting set -key draft_cleared:eve@example.com/phone -value 1764000000000001
        $c setting set -key draft:romeo+e2e-6@tg.example -value [list 1764000000000005 "secret"]
        $c setting set -key draft:juliet@tg.example/e2e-7 -value [list 1764000000000006 "version 0"]
        $c setting set -key draft:bob@example.com -value [list 1764000000000007 "carried"]
        $c setting set -key chatsync_pins -value [dict create \
            bob@example.com [list [dict create id s1 at 1764000100]] \
            eve@example.com/phone [list [dict create id o1 at 1764000400]] \
            romeo+e2e-6@tg.example [list [dict create id m1 at 1764000500]]]
        $c setting set -key chatsync_pins_ts -value 1764000500000000
        cl_local_again
        set secret [::tacky_backup::SecretChats [[cl_store] db] [cl_acc]]
        set inBackup [lmap k [cl_keys setting] {
            set v [[cl_store] module_get [cl_acc] setting $k]
            set w [::tacky_backup::WithoutSecret setting $k $v $secret]
            if {$w eq "-"} continue
            if {$k eq "chatsync_pins"} { set w [dict keys [encoding convertfrom utf-8 $w]] }
            list $k $w
        }]
        list [lsearch -all -inline -regexp [cl_keys setting] {^(draft|chatsync_pins)}] \
            [$c setting get -key draft:eve@example.com/phone] \
            [$c setting get -key draft:romeo+e2e-6@tg.example] \
            [dict keys [$c setting get -key chatsync_pins]] [$c setting get -key chatsync_pins_ts] \
            [dict get [$c sync get -ns shared -key draft/bob@example.com] exists] \
            [dict get [$c sync get -ns shared -key pins/eve@example.com/phone] exists] \
            [lsearch -all -inline -index 0 -regexp $inBackup {^(draft|chatsync_pins)}]
    } -result [list \
        {chatsync_pins chatsync_pins_ts draft:eve@example.com/phone draft:romeo+e2e-6@tg.example draft_cleared:eve@example.com/phone} \
        {1764000000000004 {off the record}} {1764000000000005 secret} \
        {eve@example.com/phone romeo+e2e-6@tg.example} 1764000500000000 1 0 \
        {{chatsync_pins {}} {chatsync_pins_ts 1764000500000000}}]

test cleanup-carried-entries-go-up-at-the-first-session {what the upgrade carried into the sync store is published at the first session, sealed in its bucket} \
    {*}$cleanup_pep_env -body {
        cl_v1227
        cl_local_again
        ::drafts_h::up $::_client $::acc laptop
        for {set i 0} {$i < 6} {incr i} { after 5; update; ::drafts_h::settle $::acc }
        set bid [::tacky_sync::BidOf shared draft/bob@example.com]
        expr {[::drafts_srv item $::acc https://ns.another.im/sync/0 $bid] ne ""}
    } -result 1

test cleanup-remote-retried-after-the-stream-went-down {a delete refused otherwise is not asked again in the same session, nor after a resume, which brings no <Ready>; once the stream went down the next <Ready> asks again; an answer of the earlier run counts for nothing} \
    {*}$cleanup_env -body {
        cl_session
        set d [cl_deletes]
        foreach x [lrange $d 1 end] { cl_answer [lindex $x 1] }
        cl_answer [lindex $d 0 1] internal-server-error
        update
        set out [list [cl_get cleanup remote]]
        cl_session
        lappend out [llength [cl_deletes]]
        $::_client bus publish <Interrupted>
        $::_client bus publish <Resumed>
        lappend out [llength [cl_deletes]]
        $::_client bus publish <Disconnect>
        cl_session
        set d [cl_deletes]
        lappend out [llength $d]
        # A late answer of the first run is not this run's.
        $::_client bus publish <Disconnect>
        cl_session
        set d2 [cl_deletes]
        foreach x $d { cl_answer [lindex $x 1] }
        update
        lappend out [cl_get cleanup remote]
        foreach x $d2 { cl_answer [lindex $x 1] }
        update
        lappend out [cl_get cleanup remote]
    } -result {{} 0 0 10 {} 1}

cleanupTests
