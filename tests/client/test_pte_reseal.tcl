# Sealing again for a device of ours that joins later (pte_seal.tcl, "sealing
# again for a new recipient"): when an own device's seal key arrives (or a
# trust decision makes it a recipient), every synced item this device can
# open that lacks a key for it -- the synced lists, chatsync.tcl's mute list
# and pins, the drafts -- goes up again with the same text and the same
# stamp, sealed to it too; an item another device already sealed to it stays;
# a device blind trust no longer covers (a device of ours verified) is sealed
# to only once it is trusted. A device that cannot read the account's mute
# list or pins yet publishes nothing over them; a list ignored as signed by
# an own device the user had not verified is read again once that device is.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0
set NS_PINS https://ns.another.im/pins/0
set NS_DRAFT https://ns.another.im/drafts/0
set NS_CHATPINS https://ns.another.im/chatpins/0
set NS_CHATS https://ns.another.im/omemo-chats/0
set NS_KEYS https://ns.another.im/drafts-keys/0
set NS_SEALED1 https://ns.another.im/sealed/1

set rs_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::rs_savedJitter $::xmpp::client::pte_seal::RESEAL_JITTER_MS
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    set ::rs_savedReread $::xmpp::client::pte_seal::KEYS_REREAD_MS
    set ::xmpp::client::pte_seal::KEYS_REREAD_MS 0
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

proc rs_mutes {jids} {
    ::tacky::core::xml::write [j chats -ns $::NS_MUTE {
        foreach jid $jids { j chat -jid $jid -muted 1 -mentions 1 }
    }]
}

proc rs_pins {jid ids} {
    ::tacky::core::xml::write [j pins -ns $::NS_PINS {
        j chat -jid $jid { foreach id $ids { j message -id $id -at 2026-10-05T12:00:00Z } }
    }]
}

# The account's synced state on the server as device 777 left it, sealed to
# the devices $os: a mute list, the message pins, the pinned chats and a
# draft for bob, all stamped $ts.
proc rs_seed {o os ts} {
    ::drafts_srv put $::acc $::NS_MUTE current [rs_sealed $o $os $::NS_MUTE current $ts [rs_mutes bob@example.com]]
    ::drafts_srv put $::acc $::NS_PINS current [rs_sealed $o $os $::NS_PINS current $ts [rs_pins alice@example.com sid-1]]
    ::drafts_srv put $::acc $::NS_CHATPINS current [rs_sealed $o $os $::NS_CHATPINS current $ts \
        "<chats xmlns='https://ns.another.im/chatpins/0'><chat jid='carol@example.com'/></chats>"]
    ::drafts_srv put $::acc $::NS_DRAFT bob@example.com [rs_sealed $o $os $::NS_DRAFT bob@example.com $ts \
        [::drafts_h::draftXml $ts "from the phone"]]
}

# The seeded items as the server holds them: {node rids stamp} each.
proc rs_items {} {
    lmap {node id} [list $::NS_MUTE current $::NS_PINS current $::NS_CHATPINS current $::NS_DRAFT bob@example.com] {
        set item [::drafts_srv item $::acc $node $id]
        list $node [::drafts_h::rids $item] [::drafts_h::stamp $item]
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
            [rs_open $NS_MUTE current $tablet] [rs_open $NS_PINS current $tablet] \
            [string match *carol@example.com* [rs_open $NS_CHATPINS current $tablet]] \
            [string match "*from the phone*" [rs_open $NS_DRAFT bob@example.com $tablet]]
    } -result [list {2 2 2 2} {1 1 1 1} 1 1 [rs_mutes bob@example.com] [rs_pins alice@example.com sid-1] 1 1]

test pte-reseal-signed-by-this-device {an item sealed again is signed by this device, and still opens on the device that wrote it} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        rs_key_arrives $tablet
        set item [::drafts_srv item $acc $NS_MUTE current]
        list [expr {[xsearch [::drafts_h::inner $item] sig -get @by] == [dict get $me dev]}] \
            [rs_open $NS_MUTE current $phone]
    } -result [list 1 [rs_mutes bob@example.com]]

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
            if {[xsearch $st pubsub items -get @node] ne $NS_MUTE} continue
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
        $::_client omemo trust -jid $acc -device 777 -state trusted
        ::drafts_h::settle $acc
        set me [::drafts_h::self $::_client]
        rs_seed $phone [list $me $phone] [expr {[clock microseconds] - 60000000}]
        ::drafts_srv clear_publishes
        set ::rs_trust {}
        rs_key_arrives $tablet
        set untrusted [list [rs_published] [lmap i [rs_items] { expr {888 in [lindex $i 1]} }]]
        $::_client omemo trust -jid $acc -device 888 -state trusted
        ::drafts_h::settle $acc
        list $untrusted [lmap i [rs_items] { expr {888 in [lindex $i 1]} }] $::rs_trust \
            [rs_open $NS_MUTE current $tablet]
    } -result [list {{} {0 0 0 0}} {1 1 1 1} [list [list $acc 888 trusted]] [rs_mutes bob@example.com]]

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
    } -result {1 1 1 1}

# A seal key whose PEP event never came (a loaded ejabberd, 2026-11-28: the
# rig suite test_tags.tcl's device B never became a recipient of device A,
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
                [rs_open $NS_MUTE current $tablet]
        } finally {
            tacky::clock thaw -drop
        }
    } -result [list {0 0 0 0} {1 1 1 1} [rs_mutes bob@example.com]]

# ejabberd writes an error's <text/> ahead of its condition. A node never
# published (the tags, the Matrix lists of an account without them) answers
# item-not-found that way, and a pass that took it for a failure never wrote
# down the recipients it covered: every <Ready> then read every node again.
test pte-reseal-covered-kept-on-ejabberd-not-found {a pass whose unpublished nodes answer item-not-found with the <text/> first, as ejabberd does, still keeps the recipients it covered: the next <Ready> reads each node once, for its own list, and seals nothing again} \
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
            if {[xsearch $st pubsub items -get @node] ne $NS_MUTE} continue
            set st
        }]]
        list [expr {[lsort -integer $covered] eq [lsort -integer [list 777 $mine]]}] $reads
    } -result {1 1}

# -- a device that cannot read the account's lists yet --------------------------

test pte-reseal-fresh-device-holds-its-mute-list {a device the account's mute list is not sealed to does not publish its own over it; once the list comes sealed to it, the list applies with the chat muted here meanwhile kept, and that goes up} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_MUTE current [rs_sealed $phone [list $phone] $NS_MUTE current $ts [rs_mutes bob@example.com]]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_srv clear_publishes
        tacky chats mute -acc $acc -jid carol@example.com
        ::drafts_h::settle $acc
        set held [list [rs_published] [::drafts_h::rids [::drafts_srv item $acc $NS_MUTE current]]]
        set me [::drafts_h::self $::_client]
        ::drafts_h::event $::_client $acc $NS_MUTE current \
            [rs_sealed $phone [list $me $phone] $NS_MUTE current $ts [rs_mutes bob@example.com]]
        ::drafts_h::settle $acc
        set list [::tacky::core::xml::parse [rs_open $NS_MUTE current $phone]]
        list $held [dict get [$::_client notify get -chat bob@example.com] muted] \
            [lsort [xsearch $list chat -gather @jid]]
    } -result {{{} 777} 1 {bob@example.com carol@example.com}}

test pte-reseal-fresh-device-holds-its-pins {as the mute list, the message pins: a pin made while the account's list is not readable here waits, and goes up over that list once it is, the other chats' pins kept} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_PINS current [rs_sealed $phone [list $phone] $NS_PINS current $ts [rs_pins alice@example.com sid-1]]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_srv clear_publishes
        $::_client conn feed [j message -from dave@example.com/phone -to $acc -type chat -id o-1 {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id sid-9 -by $acc
        }]
        tacky chats pin_message -acc $acc -jid dave@example.com \
            -id [row_id $acc dave@example.com [$::_client message max_timestamp -chat dave@example.com]]
        ::drafts_h::settle $acc
        set held [rs_published]
        set me [::drafts_h::self $::_client]
        ::drafts_h::event $::_client $acc $NS_PINS current \
            [rs_sealed $phone [list $me $phone] $NS_PINS current $ts [rs_pins alice@example.com sid-1]]
        ::drafts_h::settle $acc
        set list [::tacky::core::xml::parse [rs_open $NS_PINS current $phone]]
        list $held [lsort [xsearch $list chat -gather @jid]] \
            [lmap p [tacky chats pinned_messages -acc $acc -jid alice@example.com] { dict get $p id }]
    } -result {{} {alice@example.com dave@example.com} sid-1}

test pte-reseal-fresh-device-publishes-no-list {a fresh device whose synced lists on the server are not sealed to it publishes none of its own empty ones over them at <Ready>} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        set ts [expr {[clock microseconds] - 60000000}]
        rs_seed $phone [list $phone] $ts
        ::drafts_h::up $::_client $acc laptop
        lmap n [list $NS_MUTE $NS_PINS $NS_CHATPINS $NS_DRAFT] { expr {$n in [rs_published]} }
    } -result {0 0 0 0}

# -- a list from a device not verified then ---------------------------------------

test pte-reseal-ignored-list-read-again-once-verified {an OMEMO chat list ignored as signed by an own device the user had not verified is read again, and applied, once the user verifies that device} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set item [rs_sealed $phone [list $me $phone] $NS_CHATS current [clock microseconds] \
            "<chats xmlns='https://ns.another.im/omemo-chats/0'><chat jid='bob@example.com' mode='legacy'/></chats>"]
        ::drafts_srv put $acc $NS_CHATS current $item
        ::drafts_h::event $::_client $acc $NS_CHATS current $item
        ::drafts_h::settle $acc
        set before [$::_client omemo mode -jid bob@example.com]
        $::_client omemo trust -jid $acc -device 777 -state trusted
        ::drafts_h::settle $acc
        list $before [$::_client omemo mode -jid bob@example.com]
    } -result {auto legacy}

test pte-reseal-signer-key-not-in-yet-is-read-later {a draft signed by a device on our list whose key has not come yet is not read (not refused), and is read once that key comes in} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set bundles [::xmpp::client::omemo::bundlesNode legacy 777]
        set bundle [::drafts_srv item $acc $bundles current]
        ::drafts_srv drop $acc $bundles
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set ts [clock microseconds]
        ::drafts_srv put $acc $NS_DRAFT bob@example.com [rs_sealed $phone [list $me $phone] $NS_DRAFT bob@example.com $ts \
            [::drafts_h::draftXml $ts "from the phone"]]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com [::drafts_srv item $acc $NS_DRAFT bob@example.com]
        ::drafts_h::settle $acc
        set before [tacky chats drafts -acc $acc]
        ::drafts_srv put $acc $bundles current $bundle
        $::_client omemo FetchBundle $acc 777 legacy [list apply {args {}}]
        ::drafts_h::settle $acc
        list $before [dict get [tacky chats drafts -acc $acc] bob@example.com text]
    } -result {{} {from the phone}}

# The drafts sealed again for a new own device (chatsync.tcl ResealDraft):
# only the chat's current draft here goes up, under its own stamp; one
# cleared here is not brought back, a newer one here goes up in its place,
# and a change that crossed the copy on the server is put right after it.

# A draft for bob from the phone, at $ts, sealed to this device and the
# phone, on the node and told as its event.
proc rs_phone_draft {phone ts text} {
    set me [::drafts_h::self $::_client]
    ::drafts_srv put $::acc $::NS_DRAFT bob@example.com [rs_sealed $phone [list $me $phone] \
        $::NS_DRAFT bob@example.com $ts [::drafts_h::draftXml $ts $text]]
    ::drafts_h::event $::_client $::acc $::NS_DRAFT bob@example.com \
        [::drafts_srv item $::acc $::NS_DRAFT bob@example.com]
    ::drafts_h::settle $::acc
}

# The publishes to the drafts node since they were cleared.
proc rs_draft_publishes {} {
    lmap p [::drafts_srv publishes] {
        if {[lindex $p 1] ne $::NS_DRAFT} continue
        set p
    }
}

# Bob's draft here, "" for none.
proc rs_local_draft {} {
    dict getdef [tacky chats drafts -acc $::acc] bob@example.com text ""
}

# Bob's draft as the device $o reads it from the node: its stamp and body.
proc rs_node_draft {o} {
    set item [::drafts_h::stored $::acc bob@example.com]
    if {$item eq ""} { return {} }
    set inner [::tacky::core::xml::parse [rs_open $::NS_DRAFT bob@example.com $o]]
    list [::drafts_h::stamp $item] [xsearch $inner body -get body]
}

proc rs_retract_event {chat} {
    $::_client conn feed [j message -from $::acc -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NS_DRAFT { j retract -id $chat }
        }
    }]
    update idletasks
}

test pte-reseal-draft-for-a-device-blind-trust-takes {with no own device verified, a new own device blind trust takes gets the chat's current draft sealed again to it: one publish, the stamp it had, and it reads the text} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[clock microseconds] - 60000000}]
        rs_phone_draft $phone $ts "from the phone"
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        list [llength [rs_draft_publishes]] [expr {[rs_node_draft $tablet] eq [list $ts "from the phone"]}] \
            [rs_local_draft]
    } -result {1 1 {from the phone}}

test pte-reseal-draft-not-for-a-refused-device {once a device of ours is verified, a new own device the user has not trusted, or refused, gets no draft sealed again} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo trust -jid $acc -device 777 -state trusted
        ::drafts_h::settle $acc
        rs_phone_draft $phone [expr {[clock microseconds] - 60000000}] "from the phone"
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        set undecided [llength [rs_draft_publishes]]
        $::_client omemo trust -jid $acc -device 888 -state untrusted
        ::drafts_h::settle $acc
        list $undecided [llength [rs_draft_publishes]] \
            [expr {888 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}]
    } -result {0 0 0}

test pte-reseal-draft-cleared-here-is-not-brought-back {a draft cleared here whose retraction never reached the server is not sealed again for a new own device} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        rs_phone_draft $phone [expr {[clock microseconds] - 60000000}] "from the phone"
        ::drafts_srv refuse $NS_DRAFT internal-server-error
        tacky chats draft -acc $acc -jid bob@example.com -text ""
        ::drafts_h::settle $acc
        ::drafts_srv accept $NS_DRAFT
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        list [rs_draft_publishes] \
            [expr {888 in [::drafts_h::rids [::drafts_h::stored $acc bob@example.com]]}] \
            [rs_local_draft]
    } -result {{} 0 {}}

test pte-reseal-draft-newer-here-goes-up-instead {a draft newer here than the node's (its publish was refused) goes up in the node's item's place, under its own stamp, sealed to the new own device too} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[clock microseconds] - 60000000}]
        rs_phone_draft $phone $ts "from the phone"
        ::drafts_srv refuse $NS_DRAFT internal-server-error
        tacky chats draft -acc $acc -jid bob@example.com -text "typed here"
        ::drafts_h::settle $acc
        ::drafts_srv accept $NS_DRAFT
        set mine [dict get [tacky chats drafts -acc $acc] bob@example.com ts]
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        list [llength [rs_draft_publishes]] [expr {[rs_node_draft $tablet] eq [list $mine "typed here"]}] \
            [expr {$mine > $ts}] [string match "*typed here*" [rs_open $NS_DRAFT bob@example.com $phone]]
    } -result {1 1 1 1}

test pte-reseal-draft-newer-edit-crossing-the-copy-wins {a newer draft another device of ours put up while this one sealed the older again is put back over the copy, under its own stamp, readable by the new device} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set ts1 [expr {[clock microseconds] - 60000000}]
        rs_phone_draft $phone $ts1 "old"
        ::drafts_srv hold $NS_DRAFT
        rs_key_arrives $tablet
        set held [::drafts_h::stamp [::drafts_h::stored $acc bob@example.com]]
        set ts2 [expr {$ts1 + 1000000}]
        rs_phone_draft $phone $ts2 "new"
        ::drafts_srv unhold $NS_DRAFT
        ::drafts_h::settle $acc
        list [expr {$held == $ts1}] [rs_local_draft] [expr {[rs_node_draft $tablet] eq [list $ts2 new]}]
    } -result {1 new 1}

test pte-reseal-draft-cleared-here-while-sealed-again-stays-cleared {a draft cleared here while the copy sealed again for a new own device was on its way is retracted again once the copy is up} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        rs_phone_draft $phone [expr {[clock microseconds] - 60000000}] "from the phone"
        ::drafts_srv hold $NS_DRAFT
        rs_key_arrives $tablet
        tacky chats draft -acc $acc -jid bob@example.com -text ""
        ::drafts_h::settle $acc
        set gone [expr {[::drafts_h::stored $acc bob@example.com] eq ""}]
        ::drafts_srv unhold $NS_DRAFT
        ::drafts_h::settle $acc
        list $gone [::drafts_h::stored $acc bob@example.com] [rs_local_draft]
    } -result {1 {} {}}

test pte-reseal-draft-cleared-elsewhere-while-sealed-again-stays-cleared {a draft another device of ours cleared while the copy sealed again was on its way is retracted again once the copy is up, and stays cleared here} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        rs_phone_draft $phone [expr {[clock microseconds] - 60000000}] "from the phone"
        ::drafts_srv hold $NS_DRAFT
        rs_key_arrives $tablet
        ::drafts_srv drop $acc $NS_DRAFT
        rs_retract_event bob@example.com
        ::drafts_h::settle $acc
        ::drafts_srv unhold $NS_DRAFT
        ::drafts_h::settle $acc
        list [::drafts_h::stored $acc bob@example.com] [rs_local_draft]
    } -result {{} {}}

test pte-reseal-draft-once-per-device {a draft is sealed again once for a new own device: a reconnect and the same key told again publish nothing, and a further device gets it once} \
    {*}$rs_env -body {
        set phone [::drafts_h::other $acc 777]
        set tablet [::drafts_h::other $acc 888]
        set watch [::drafts_h::other $acc 999]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        rs_phone_draft $phone [expr {[clock microseconds] - 60000000}] "from the phone"
        ::drafts_srv clear_publishes
        rs_key_arrives $tablet
        set first [llength [rs_draft_publishes]]
        ::drafts_srv clear_publishes
        ::drafts_h::up $::_client $acc laptop
        rs_key_arrives $tablet
        set again [llength [rs_draft_publishes]]
        rs_key_arrives $watch
        list $first $again [llength [rs_draft_publishes]] \
            [string match "*from the phone*" [rs_open $NS_DRAFT bob@example.com $watch]]
    } -result {1 0 1 1}

test pte-reseal-fresh-device-fetches-the-drafts-again {a fresh device whose drafts, mute list and pins on the server are sealed to other devices only reads those nodes again REFETCH_MS later, so the copies sealed again for it meanwhile, with no event, apply then; once read, nothing more is asked} \
    {*}$rs_env -body {
        tacky::clock freeze [tacky::clock microseconds]
        set phone [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $phone
        ::drafts_h::up $::_client $acc laptop
        set me [::drafts_h::self $::_client]
        set ts [expr {[tacky::clock microseconds] - 60000000}]
        rs_seed $phone [list $phone] $ts
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set before [list [rs_local_draft] [$::_client chatsync hasPolicy bob@example.com]]
        # The phone seals them again for us; no event comes.
        rs_seed $phone [list $me $phone] $ts
        tacky::clock advance [lindex $::xmpp::client::pte_seal::REFETCH_MS 0]
        ::drafts_h::settle $acc
        set after [list [rs_local_draft] [$::_client chatsync hasPolicy bob@example.com]]
        $::_client conn clear
        tacky::clock advance [expr {[lindex $::xmpp::client::pte_seal::REFETCH_MS end] * 2}]
        ::drafts_h::settle $acc
        set fetches [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] ni [list $NS_DRAFT $NS_MUTE $NS_PINS]} continue
            set st
        }]]
        list $before $after $fetches
    } -result {{{} 0} {{from the phone} 1} 0}
