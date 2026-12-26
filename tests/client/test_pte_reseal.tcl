# Sealing again for a device of ours that joins later (seal.tcl, "sealing
# again for a new recipient"): when an own device's seal key arrives (or a
# trust decision makes it a recipient), every synced item this device can
# open that lacks a key for it -- the synced lists, a node declared
# resealable (a test list here; the old mute list was one until 1.4.0),
# the sync store's buckets and head (sync.tcl) -- goes up again with the same text and the same
# stamp, sealed to it too; an item another device already sealed to it stays;
# a device blind trust no longer covers (a device of ours verified) is sealed
# to only once it is trusted. A device that cannot read the account's
# lists yet publishes nothing over them; a list ignored as signed by
# an own device the user had not verified is read again once that device is.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
# A one-item node declared resealable by the suite (mute.tcl's mute
# list stood here until it moved into the sync store in 1.4.0).
set NS_LIST urn:test:list:0
# The sync store stands where the message pins and the drafts were: two of
# its buckets (sync.tcl), named by the old names' ids in the helpers below.
set NS_SYNC https://ns.another.im/sync/0
set NS_PINS $NS_SYNC
set NS_DRAFT $NS_SYNC
set RS_BID1 [::tacky_sync::BidOf shared pins/alice@example.com]
set RS_BID2 [::tacky_sync::BidOf shared draft/bob@example.com]
if {$RS_BID1 eq $RS_BID2} { error "the two keys share a bucket" }
set NS_CHATPINS https://ns.another.im/chatpins/0
set NS_KEYS https://ns.another.im/drafts-keys/0
set NS_SEALED1 https://ns.another.im/sealed/1

set rs_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::rs_savedJitter $::xmpp::client::pte_seal::RESEAL_JITTER_MS
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::rs_savedReread $::xmpp::client::pte_seal::KEYS_REREAD_MS
    set ::xmpp::client::pte_seal::KEYS_REREAD_MS 0
    $::_client pte_seal resealable $::NS_LIST 1
    set ::rs_trust {}
    tacky listen omemo <TrustChanged> {apply {{ev} {
        lappend ::rs_trust [list [dict get $ev -jid] [dict get $ev -device] [dict get $ev -state]]
    }}}
} -extra-cleanup {
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS $::rs_savedJitter
    set ::xmpp::client::pte_seal::KEYS_REREAD_MS $::rs_savedReread
    ::drafts_h::cleanup
    unset -nocomplain ::rs_savedJitter ::rs_savedReread ::rs_trust
}]

# $text sealed under https://ns.another.im/sealed/1 as item $itemId of $node, stamped
# $ts, by the other device $o, to each device of $os ({dev pub ...} dicts,
# this client's own as drafts_h::self gives it).
proc rs_sealed {o os node itemId ts text} {
    ::xmpp::client::pte::wrap $::acc $::NS_SEALED1 [::xmpp::client::pte_seal::seal \
        [list $node $itemId] $ts $text [lmap r $os { list [dict get $r dev] [dict get $r pub] }] \
        [dict get $o h] $::NS_SEALED1]
}

proc rs_list {jids} {
    ::tacky::core::xml::write [j chats -ns $::NS_LIST {
        foreach jid $jids { j chat -jid $jid -muted 1 -mentions 1 }
    }]
}

# A bucket holding one entry of the store: the old pins list's stand-in.
proc rs_pins {jid ids} {
    ::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $::RS_BID1 {
        j e -space shared -k pins/$jid -ts 1000 -dev 777 -body $ids
    }]
}

proc rs_draft {text} {
    ::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $::RS_BID2 {
        j e -space shared -k draft/bob@example.com -ts 1000 -dev 777 -body $text
    }]
}

# The item id an old name's id stands for.
proc rs_id {node id} {
    if {$node ne $::NS_SYNC} { return $id }
    expr {$id eq "current" ? $::RS_BID1 : $::RS_BID2}
}

# The account's synced state on the server as device 777 left it, sealed to
# the devices $os: the test list, the message pins, the pinned chats and a
# draft for bob, all stamped $ts. The pinned chats' node (chatpins/0) is an
# old node since 1.4.0, read once to move it into the sync store and never
# sealed again: its item keeps the recipients it had (the third of each
# result below), or is gone after a session's start, which deletes such a
# node put back (sync.tcl OldSweep).
proc rs_seed {o os ts} {
    ::drafts_srv put $::acc $::NS_LIST current [rs_sealed $o $os $::NS_LIST current $ts [rs_list bob@example.com]]
    ::drafts_srv put $::acc $::NS_SYNC $::RS_BID1 [rs_sealed $o $os $::NS_SYNC $::RS_BID1 $ts [rs_pins alice@example.com sid-1]]
    ::drafts_srv put $::acc $::NS_CHATPINS current [rs_sealed $o $os $::NS_CHATPINS current $ts \
        "<chats xmlns='https://ns.another.im/chatpins/0'><chat jid='carol@example.com'/></chats>"]
    ::drafts_srv put $::acc $::NS_SYNC $::RS_BID2 [rs_sealed $o $os $::NS_SYNC $::RS_BID2 $ts \
        [rs_draft "from the phone"]]
}

# The seeded items as the server holds them: {node rids stamp} each.
proc rs_items {} {
    lmap {node id} [list $::NS_LIST current $::NS_SYNC $::RS_BID1 $::NS_CHATPINS current $::NS_SYNC $::RS_BID2] {
        set item [::drafts_srv item $::acc $node $id]
        if {$item eq ""} {
            list $node {} 0
        } else {
            list $node [::drafts_h::rids $item] [::drafts_h::stamp $item]
        }
    }
}

# Device $o's seal key arrives as a PEP event (and is on the node).
proc rs_key_arrives {o} {
    ::drafts_h::publishKey $::acc $o
    ::drafts_h::event $::_client $::acc $::NS_KEYS [dict get $o dev] [::drafts_h::keyItem $::acc $o]
    ::drafts_h::settle $::acc
}

# The nodes this client published to since the publishes were cleared.
proc rs_published {} {
    lsort -unique [lmap p [::drafts_srv publishes] { lindex $p 1 }]
}

proc rs_open {node id o} {
    set id [rs_id $node $id]
    set item [::drafts_srv item $::acc $node $id]
    ::xmpp::client::pte_seal::open [list $node $id] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]
}

test pte-reseal-new-key-reseals-every-item-with-its-stamp {a new own device's seal key arriving has every synced item this device can open sealed again, to it too, with the stamp it had, and the new device opens each} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $phone
        ::drafts_h::verify $::_client $acc $tablet
        set me [::drafts_h::self $::_client]
        set ts [expr {[clock microseconds] - 60000000}]
        rs_seed $phone [list $me $phone] $ts
        set before [rs_items]
        rs_key_arrives $tablet
        set after [rs_items]
        list [lmap i $before { llength [lindex $i 1] }] \
            [lmap i $after { expr {888 in [lindex $i 1] && 777 in [lindex $i 1] && [dict get $me dev] in [lindex $i 1]} }] \
            [expr {[lmap i $after { lindex $i 2 }] eq [lmap i $before { lindex $i 2 }]}] \
            [expr {[lindex $after 0 2] == $ts}] \
            [rs_open $NS_LIST current $tablet] [rs_open $NS_PINS current $tablet] \
            [catch {rs_open $NS_CHATPINS current $tablet}] \
            [string match "*from the phone*" [rs_open $NS_DRAFT bob@example.com $tablet]]
    } -result [list {2 2 2 2} {1 1 0 1} 1 1 [rs_list bob@example.com] [rs_pins alice@example.com sid-1] 1 1]

test pte-reseal-signed-by-this-device {an item sealed again is signed by this device, and still opens on the device that wrote it} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        rs_key_arrives $tablet
        set item [::drafts_srv item $acc $NS_LIST current]
        list [expr {[xsearch [::drafts_h::inner $item] sig -get @by] == [dict get $me dev]}] \
            [rs_open $NS_LIST current $phone]
    } -result [list 1 [rs_list bob@example.com]]

test pte-reseal-item-already-covered-is-left {an item that already carries a key for the new device (another device of ours sealed it again first) is not published again; nor is anything when no item lacks one} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone $tablet] [expr {[clock microseconds] - 60000000}]
        ::drafts_srv clear_publishes
        $::_client conn clear
        rs_key_arrives $tablet
        set reads [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] ne $NS_LIST} continue
            set st
        }]]
        list [rs_published] $reads
    } -result {{} 1}

test pte-reseal-triggers-coalesce {a key and a trust change in one turn make one pass: each node is read once} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        $::_client conn clear
        ::drafts_h::publishKey $acc $tablet
        ::drafts_h::event $::_client $acc $NS_KEYS 888 [::drafts_h::keyItem $acc $tablet]
        $::_client omemo set_blind_trust -value 1
        ::drafts_h::settle $acc
        set reads [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] ne $NS_DRAFT} continue
            set st
        }]]
        list $reads [expr {[lindex [rs_items] 3 1] eq [lsort -integer [list 777 888 [dict get $me dev]]]}]
    } -result {1 1}

test pte-reseal-waits-for-trust-once-an-own-device-is-verified {once a device of ours is verified, blind trust no longer covers a new own device: its key seals nothing again until it is trusted, and then everything is, the trust change told as omemo <TrustChanged>} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        ::drafts_h::settle $acc
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        ::drafts_srv clear_publishes
        set ::rs_trust {}
        rs_key_arrives $tablet
        set untrusted [list [rs_published] [lmap i [rs_items] { expr {888 in [lindex $i 1]} }]]
        $::_client omemo SetTrust -jid $acc -device 888 -state trusted
        ::drafts_h::settle $acc
        list $untrusted [lmap i [rs_items] { expr {888 in [lindex $i 1]} }] $::rs_trust \
            [rs_open $NS_LIST current $tablet]
    } -result [list {{} {0 0 0 0}} {1 1 0 1} [list [list $acc 888 trusted]] [rs_list bob@example.com]]

test pte-reseal-a-verified-recipients-list-is-sealed-to-verified-devices-only {a list declared -recipients verified (the Matrix cross-signing seeds) is sealed to this device and the own devices the user verified, never to one blind trust takes: an own device blind trust covers gets the usable lists, not this one, and once the user verifies a device it is sealed again to it (the Matrix audit of 2026-11-02, B7)} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo set_blind_trust -value 1
        ::drafts_h::settle $acc
        set me [dict get [::drafts_h::self $::_client] dev]
        set node urn:test:secrets:0
        $::_client pte_seal resealable $node 1 verified verified
        set usable [lmap r [$::_client pte_seal SealRecipients] { lindex $r 0 }]
        set verified [lmap r [$::_client pte_seal SealRecipients verified] { lindex $r 0 }]
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $node current [$::_client pte_seal seal $node current $ts \
            "<s xmlns='urn:test:secrets:0'/>" verified]
        set rids0 [::drafts_h::rids [::drafts_srv item $acc $node current]]
        rs_key_arrives [::drafts_h::other $acc 888]
        set rids1 [::drafts_h::rids [::drafts_srv item $acc $node current]]
        ::drafts_h::verify $::_client $acc $phone
        ::drafts_h::settle $acc
        set rids2 [::drafts_h::rids [::drafts_srv item $acc $node current]]
        list [expr {777 in $usable}] [expr {777 in $verified}] [expr {$rids0 eq [list $me]}] \
            [expr {$rids1 eq [list $me]}] [expr {$rids2 eq [lsort -integer [list $me 777]]}] \
            [rs_open $node current $phone]
    } -result {1 0 1 1 1 {<s xmlns='urn:test:secrets:0'/>}}

test pte-reseal-not-for-an-item-this-device-cannot-open {an item not sealed to this device is left as it is} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        rs_seed $phone [list $phone] [expr {[clock microseconds] - 60000000}]
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        list [rs_published] [lmap i [rs_items] { lindex $i 1 }]
    } -result {{} {777 777 777 777}}

test pte-reseal-heals-at-ready {a key that arrived while this device was offline is found at the next <Ready>: the items are sealed to it then} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $phone
        ::drafts_h::verify $::_client $acc $tablet
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        ::drafts_h::publishKey $acc $tablet
        ::drafts_h::up $::_client $acc laptop
        lmap i [rs_items] { expr {888 in [lindex $i 1]} }
    } -result {1 1 0 1}

# A seal key whose PEP event never came (a loaded ejabberd, 2026-11-28: the
# rig suite of the tags, since gone: its device B never became a recipient of device A,
# so A's workspace never reached B): the device it belongs to, trusted and
# its identity in, makes this device read the keys node again, once.
test pte-reseal-key-event-missed-is-read-again {an own device trusted here whose seal key is on the node but never came as an event has the keys node read again KEYS_REREAD_MS later: the items are sealed to it then} \
    {*}$rs_env -body {
        set ::xmpp::client::pte_seal::KEYS_REREAD_MS 5000
        tacky::clock freeze
        try {
            set phone [::drafts_h::other $acc 777]
            set tablet [::drafts_h::other $acc 888]
            ::drafts_h::publishKey $acc $phone
            ::drafts_h::up $::_client $acc laptop
            ::drafts_h::verify $::_client $acc $phone
            ::drafts_h::settle $acc
            set me [::drafts_h::self $::_client]
            rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
            # On the node, and no event for it: a missed notification.
            ::drafts_h::publishKey $acc $tablet
            ::drafts_h::verify $::_client $acc $tablet
            ::drafts_h::settle $acc
            set before [lmap i [rs_items] { expr {888 in [lindex $i 1]} }]
            tacky::clock advance 6000
            ::drafts_h::settle $acc
            list $before [lmap i [rs_items] { expr {888 in [lindex $i 1]} }] \
                [rs_open $NS_LIST current $tablet]
        } finally {
            tacky::clock thaw -drop
        }
    } -result [list {0 0 0 0} {1 1 0 1} [rs_list bob@example.com]]

# ejabberd writes an error's <text/> ahead of its condition. A node never
# published (the tags, the Matrix lists of an account without them) answers
# item-not-found that way, and a pass that took it for a failure never wrote
# down the recipients it covered: every <Ready> then read every node again.
test pte-reseal-covered-kept-on-ejabberd-not-found {a pass whose unpublished nodes answer item-not-found with the <text/> first, as ejabberd does, still keeps the recipients it covered: the next <Ready> reads no node for a pass, and seals nothing again} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        ::drafts_srv ejabberd 1
        ::drafts_h::up $::_client $acc laptop
        set mine [dict get [::drafts_h::self $::_client] dev]
        set covered [[$::_client store] module_get_text [$::_client account_id] chatsync reseal_covered]
        $::_client conn clear
        ::drafts_h::up $::_client $acc laptop
        set reads [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] ne $NS_LIST} continue
            set st
        }]]
        list [expr {[lsort -integer $covered] eq [lsort -integer [list 777 $mine]]}] $reads
    } -result {1 0}

# -- a device that cannot read the account's lists yet --------------------------

test pte-reseal-fresh-device-publishes-no-list {a fresh device whose synced lists on the server are not sealed to it publishes none of its own empty ones over them at <Ready>} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        set ts [expr {[clock microseconds] - 60000000}]
        rs_seed $phone [list $phone] $ts
        ::drafts_h::up $::_client $acc laptop
        lmap n [list $NS_PINS $NS_CHATPINS $NS_DRAFT] { expr {$n in [rs_published]} }
    } -result {0 0 0}

# -- a list from a device not verified then ---------------------------------------

test pte-reseal-ignored-list-read-again-once-verified {an OMEMO chat choice in the verified tier, ignored as signed by an own device the user had not verified, is read again, and applied, once the user verifies that device} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set node $NS_SYNC#verified
        set bid [::tacky_sync::BidOf tacky omemo-chat/bob@example.com]
        set ts [clock microseconds]
        set xml [::tacky::core::xml::write [j bucket -ns $NS_SYNC -id $bid {
            j e -space tacky -k omemo-chat/bob@example.com -ts $ts -dev 777 -body {{"mode":"legacy"}}
        }]]
        set item [rs_sealed $phone [list $me $phone] $node $bid [incr ts] $xml]
        ::drafts_srv put $acc $node $bid $item
        ::drafts_srv put $acc $node head [rs_sealed $phone [list $me $phone] $node head [incr ts] \
            [::tacky::core::xml::write [j head -ns $NS_SYNC -buckets 64 {
                j b -id $bid -ts [expr {$ts - 1}] -dev 777 -sha [::tacky_sync::Sha $xml] -size [string length $xml]
            }]]]
        ::drafts_h::event $::_client $acc $node $bid $item
        ::drafts_h::settle $acc
        set before [$::_client omemo mode -jid bob@example.com]
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        ::drafts_h::settle $acc
        list $before [$::_client omemo mode -jid bob@example.com]
    } -result {auto legacy}


test pte-reseal-an-item-sealed-far-ahead-is-not-sealed-again {a synced item sealed in the year 9999 (no list here takes it) is not sealed again for a new own device} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $phone
        ::drafts_h::verify $::_client $acc $tablet
        set me [::drafts_h::self $::_client]
        ::drafts_srv put $acc $NS_LIST current \
            [rs_sealed $phone [list $me $phone] $NS_LIST current 253402300799000000 [rs_list bob@example.com]]
        rs_key_arrives $tablet
        expr {888 in [::drafts_h::rids [::drafts_srv item $acc $NS_LIST current]]}
    } -result 0
