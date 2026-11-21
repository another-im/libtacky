# XEP-0477 (Pubsub Targeted Encryption) on the account's own state nodes
# (chatsync.tcl, pte_seal.tcl, pte.tcl): the mute list, the pins, the tags
# list and the drafts go out as <encrypted xmlns='urn:xmpp:pte:0'
# by='<account>' type='https://ns.another.im/sealed/1'> around the drafts' seal, and
# are read back from another own device; an item naming another account,
# another mechanism, or sealed for another node is refused; a device
# without an OMEMO identity still publishes its mute list and pins in
# clear; the wrapper itself refuses what is malformed; disco#info says
# urn:xmpp:pte:0; pubsub's internal openItem / encryptItem round-trip.
# The forms of v0.9.9-alpha3 and alpha4 still read (plaintext mutes and
# pins, https://ns.another.im/drafts/1 drafts and tags) are test_mute.tcl's,
# test_pins.tcl's, test_drafts_sealed.tcl's and test_tags.tcl's; OMEMO 2 as
# the mechanism is test_pte_omemo.tcl's.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0
set NS_PINS https://ns.another.im/pins/0
set NS_TAGS https://ns.another.im/tags/0
set NS_DRAFT https://ns.another.im/drafts/0
set NS_PTE urn:xmpp:pte:0
set NS_SEALED1 https://ns.another.im/sealed/1

proc pte_log {record} { lappend ::pte_log [dict get $record -text] }

set pte_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::pte_log {}
    set ::pte_savedLogproc [jlog cget -logproc]
    set ::pte_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc pte_log -defaultlevel debug
} -extra-cleanup {
    jlog configure -logproc $::pte_savedLogproc -defaultlevel $::pte_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::pte_log ::pte_savedLogproc ::pte_savedLevel
}]

proc pte_logged {pattern} { lsearch -all -inline -glob $::pte_log $pattern }

# The mute list's XML for {jid muted} pairs.
proc pte_mutes_xml {pairs} {
    ::tacky::core::xml::write [j chats -ns $::NS_MUTE {
        foreach {jid muted} $pairs { j chat -jid $jid -muted $muted -mentions 1 }
    }]
}

proc pte_muted {jid} { dict get [$::_client notify get -chat $jid] muted }

# The plaintext of a stored PTE item of $node, opened as device $o.
proc pte_open {node itemId payload o} {
    ::xmpp::client::pte_seal::open [list $node $itemId] [::drafts_h::stamp $payload] \
        [::drafts_h::inner $payload] [dict get $o dev] [dict get $o priv]
}

proc pte_later {} { expr {([clock seconds] + 60) * 1000000} }

# -- what goes out ------------------------------------------------------------

test pte-mutes-go-out-sealed {the mute list is published as a PTE item by this account under https://ns.another.im/sealed/1, sealed to this device and a trusted own device, which opens it to the <chats/> list; nothing of it in clear} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        ::drafts_h::settle $acc
        set item [::drafts_srv item $acc $NS_MUTE current]
        set w [::xmpp::client::pte::unwrap $item]
        set list [::tacky::core::xml::parse [pte_open $NS_MUTE current $item $other]]
        list [dict get $item ns] [dict get $w by] [dict get $w type] \
            [dict get [dict get $w inner] tag] [expr {777 in [::drafts_h::rids $item]}] [llength [::drafts_h::rids $item]] \
            [dict get $list ns] [xsearch $list chat -get @jid] [xsearch $list chat -get @muted] \
            [string first bob@ [::tacky::core::xml::write $item]]
    } -result {urn:xmpp:pte:0 user@example.com https://ns.another.im/sealed/1 sealed 1 2 https://ns.another.im/mute/0 bob@example.com 1 -1}

test pte-pins-go-out-sealed {the pins are published as a PTE item the other own device opens to the <pins/> list} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current [pte_later] [::tacky::core::xml::write [j pins -ns $NS_PINS {
                j chat -jid alice@example.com { j message -id sid-1 -at 2026-10-05T12:00:00Z }
            }]]]
        $::_client chatsync PublishPins
        ::drafts_h::settle $acc
        set item [::drafts_srv item $acc $NS_PINS current]
        set list [::tacky::core::xml::parse [pte_open $NS_PINS current $item $other]]
        list [xsearch $item -get @type] [dict get $list tag] [xsearch $list chat message -get @id]
    } -result {https://ns.another.im/sealed/1 pins sid-1}

test pte-mutes-and-pins-go-out-in-clear-without-an-identity {a device without an OMEMO identity publishes its mute list and pins in clear, as before, and says so once} \
    {*}$pte_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn clear
        tacky chats mute -acc $acc -jid bob@example.com
        tacky chats mute -acc $acc -jid carol@example.com
        $::_client chatsync PublishPins
        set mutes {}
        set pins 0
        foreach st [$::_client conn get_written] {
            switch -- [xsearch $st pubsub publish -get @node] \
                $NS_MUTE { set mutes [lsort [xsearch $st pubsub publish item chats chat -gather @jid]] } \
                $NS_PINS { incr pins [llength [xsearch $st pubsub publish item pins]] }
        }
        list $mutes $pins [llength [xsearch [lindex [$::_client conn get_written] end] pubsub publish item encrypted]] \
            [llength [pte_logged "chatsync: the mute list and the pins go out unsealed: no OMEMO identity*"]]
    } -result {{bob@example.com carol@example.com} 1 0 1}

# -- what comes in ------------------------------------------------------------

test pte-mutes-from-another-device-are-applied {a PTE mute list another own device sealed to this one and signed is applied} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]
        list [pte_muted bob@example.com] [pte_logged "chatsync: *refused*"]
    } -result {1 {}}

test pte-tags-from-another-device-are-applied {a newer PTE tags list another own device sealed and signed replaces the custom tags here} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        ::drafts_h::event $::_client $acc $NS_TAGS current [::drafts_h::pteFromOther $::_client $other \
            $NS_TAGS current [pte_later] "<tags xmlns='https://ns.another.im/tags/0'><tag id='tphone001' name='Phone'/></tags>"]
        lmap t [tacky tags list] {dict get $t id}
    } -result {all unread groupchats tphone001}

test pte-tags-go-out-sealed {a tags change is published as a PTE item whose context is the node and item current} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        tacky tags set -name Club -filter {}
        ::drafts_h::settle $acc
        set item [::drafts_srv item $acc $NS_TAGS current]
        list [xsearch $item -get @by] [xsearch $item -get @type] \
            [string match "<tags xmlns=?https://ns.another.im/tags/0?>*Club*" [pte_open $NS_TAGS current $item $other]]
    } -result {user@example.com https://ns.another.im/sealed/1 1}

test pte-draft-from-another-device-is-applied {a PTE draft opens to the <draft/> of drafts:0 and its body is the draft} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::drafts_h::draftFromOther $::_client $other bob@example.com $ts "from the phone"]
        dict get [tacky chats drafts -acc $acc] bob@example.com
    } -match glob -result {ts * text {from the phone}}

test pte-draft-older-or-equal-is-logged {interop #24 M18: a sealed draft not applied because its stamp is older than, or the same as, the one here leaves a debug line, as the lists' drops do, and the draft stays} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::drafts_h::draftFromOther $::_client $other bob@example.com $ts "newer"]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::drafts_h::draftFromOther $::_client $other bob@example.com [expr {$ts - 1}] "older"]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com \
            [::drafts_h::draftFromOther $::_client $other bob@example.com $ts "newer"]
        list [dict get [dict get [tacky chats drafts -acc $acc] bob@example.com] text] \
            [llength [pte_logged "chatsync: draft for bob@example.com on the server is older than the one here (stamp [expr {$ts - 1}]), not applied"]] \
            [llength [pte_logged "chatsync: draft for bob@example.com on the server is the one here (stamp $ts), not applied again"]]
    } -result {newer 1 1}

test pte-item-by-another-account-is-refused {an item sealed and signed by a device of ours but naming another account in by is refused, with one fixed reason, on every node} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}] mallory@example.com]
        ::drafts_h::event $::_client $acc $NS_DRAFT bob@example.com [::drafts_h::pteFromOther $::_client $other \
            $NS_DRAFT bob@example.com $ts [::drafts_h::draftXml $ts planted] mallory@example.com]
        ::drafts_h::event $::_client $acc $NS_TAGS current [::drafts_h::pteFromOther $::_client $other \
            $NS_TAGS current $ts "<tags xmlns='https://ns.another.im/tags/0'/>" mallory@example.com]
        list [pte_muted bob@example.com] [tacky chats drafts -acc $acc] \
            [pte_logged "*refused: published by another account"]
    } -result {0 {} {{chatsync: the mute list on the server was refused: published by another account} {chatsync: draft for bob@example.com refused: published by another account} {pte_seal: a tags list on the server was refused: published by another account}}}

test pte-item-of-another-mechanism-is-refused {a PTE item whose type is not https://ns.another.im/sealed/1 -- OMEMO 2, which opens once per device -- is refused and logged, and changes nothing} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        set good [::drafts_h::pteFromOther $::_client $other $NS_MUTE current [pte_later] [pte_mutes_xml {}]]
        dict set good attrs type urn:xmpp:omemo:2
        ::drafts_h::event $::_client $acc $NS_MUTE current $good
        list [pte_muted bob@example.com] \
            [pte_logged "chatsync: the mute list on the server was refused: *"]
    } -result {1 {{chatsync: the mute list on the server was refused: encrypted with a mechanism this node is not read under}}}

test pte-item-moved-to-another-node-or-id-is-refused {a sealed mute list copied into the pins node, or a draft under another chat's id, does not verify: the context binds node and item} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [::tacky::core::xml::write [j pins -ns $NS_PINS {
                j chat -jid alice@example.com { j message -id x -at 2026-10-05T12:00:00Z }
            }]]]
        ::drafts_h::event $::_client $acc $NS_DRAFT carol@example.com \
            [::drafts_h::draftFromOther $::_client $other bob@example.com $ts "for bob"]
        list [tacky chats pinned_messages -acc $acc -jid alice@example.com] [tacky chats drafts -acc $acc] \
            [pte_logged "*refused*"]
    } -result {{} {} {{chatsync: the pins list on the server was refused: the signature does not verify under a device of ours} {chatsync: draft for carol@example.com refused: the signature does not verify under a device of ours}}}

test pte-item-unsigned-is-refused {a PTE item with no signature, as the server could seal one, is refused} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::unsigned [::drafts_h::pteFromOther \
            $::_client $other $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]]
        list [pte_muted bob@example.com] [pte_logged "chatsync: the mute list on the server was refused: *"]
    } -result {0 {{chatsync: the mute list on the server was refused: not signed}}}

test pte-item-not-for-this-device-changes-nothing {a PTE mute list sealed to the other device alone leaves the list here as it is, and is no refusal} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        set item [::xmpp::client::pte::wrap $acc $NS_SEALED1 [::xmpp::client::pte_seal::seal [list $NS_MUTE current] [pte_later] \
            [pte_mutes_xml {}] [list [list 777 [dict get $other pub]]] [dict get $other h] $NS_SEALED1]]
        ::drafts_h::event $::_client $acc $NS_MUTE current $item
        list [pte_muted bob@example.com] [llength [pte_logged "*refused*"]] \
            [llength [pte_logged "chatsync: the mute list on the server is not readable here: no key for this device"]]
    } -result {1 0 1}


# A list sealed by an own device still listed but not to this one holds
# what changes here until another device seals it again to this one, or
# until that device is no longer one of ours (the audit of 2026-10-26 #9:
# the replaced phone listed 90 days; of 2026-10-27 N2: never on a timer,
# the lists replace whole).
proc pte_mute_publishes {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_MUTE} { incr n }
    }
    return $n
}

# The item sealed by 777 to itself alone, on the fake server (a re-read
# finds it there) and as the event the server sends.
proc pte_unreadable_item {acc other} {
    set item [::xmpp::client::pte::wrap $acc $::NS_SEALED1 [::xmpp::client::pte_seal::seal [list $::NS_MUTE current] [pte_later] \
        [pte_mutes_xml {carol@example.com 1}] [list [list 777 [dict get $other pub]]] [dict get $other h] $::NS_SEALED1]]
    ::drafts_srv put $acc $::NS_MUTE current $item
    return $item
}

# Our own device list on the fake server set to $devices, and the event
# for it fed, as the server sends it.
proc pte_own_list {acc devices} {
    set node [::xmpp::client::omemo::deviceListToNode legacy $devices]
    ::drafts_srv put $acc [::xmpp::client::omemo::devicesNode legacy] current $node
    ::drafts_h::event $::_client $acc [::xmpp::client::omemo::devicesNode legacy] current $node
    ::drafts_h::settle $acc
}

test pte-unreadable-mutes-hold-changes-while-the-signer-is-ours {a mute change made while the list is not readable here is held, and stays held for as long as the item's signer is one of our devices: no timer, nothing in the settings} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [pte_unreadable_item $acc $other]
        $::_client conn clear
        tacky chats mute -acc $acc -jid bob@example.com
        update
        # The own list applied again, 777 still on it: held still.
        pte_own_list $acc [list 777 [$::_client omemo device_id]]
        update
        list [pte_mute_publishes] [$::_client setting get -key chatsync_mutes_unread] [pte_muted bob@example.com]
    } -result {0 {} 1}

test pte-unreadable-mutes-go-up-once-the-signer-is-gone {once the device that sealed the unreadable item is no longer on our own device list, what was held goes up over it, sealed, and it is said} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [pte_unreadable_item $acc $other]
        $::_client conn clear
        tacky chats mute -acc $acc -jid bob@example.com
        update
        set before [pte_mute_publishes]
        pte_own_list $acc [list [$::_client omemo device_id]]
        update
        ::drafts_h::settle $acc
        update
        list $before [pte_mute_publishes] [pte_muted bob@example.com] \
            [llength [pte_logged "chatsync: the mute list on the server was sealed by a device of ours no longer listed (777)*"]]
    } -result {0 1 1 1}

test pte-cleartext-mutes-not-taken-while-the-identity-is-being-made {a fresh install whose OMEMO identity is still being made (its own device lists not answered yet) takes no cleartext mute list either: its first change would seal and sign it for every device (the audit of 2026-10-27 N5, after 2026-10-26 #7)} \
    {*}$pte_env -body {
        # The own list fetches go unanswered: no identity yet, one awaited.
        if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
        ::drafts_srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::drafts_srv mute [::xmpp::client::omemo::devicesNode v2]
        ::drafts_h::up $::_client $acc laptop
        set pending [$::_client omemo identity_pending]
        ::drafts_h::event $::_client $acc $NS_MUTE current [j chats -ns $NS_MUTE {
            j chat -jid bob@example.com -muted 1 -mentions 1
        }]
        list $pending [expr {[$::_client omemo handle] eq ""}] [pte_muted bob@example.com] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not sealed, and this device seals"]]
    } -result {1 1 0 1}

# -- the replay rule (mute list, pins) -------------------------------------

proc pte_pins_xml {jid ids} {
    ::tacky::core::xml::write [j pins -ns $::NS_PINS {
        j chat -jid $jid { foreach id $ids { j message -id $id -at 2026-10-05T12:00:00Z } }
    }]
}

proc pte_pinned {jid} {
    lmap p [$::_client chatsync pinned_messages -jid $jid] { dict get $p id }
}

proc pte_published_stamp {node} {
    set stamp 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] ne $node} continue
        set enc [lindex [xsearch $st pubsub publish item encrypted] 0]
        if {$enc ne ""} { set stamp [::drafts_h::stamp $enc] }
    }
    return $stamp
}

test pte-mutes-older-list-is-not-applied {a sealed mute list is applied only when newer than the one here: an older one, as the server could replay, and an equal one change nothing; a newer one applies and its stamp is kept} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}]]
        set first [list [pte_muted bob@example.com] [expr {[$::_client setting get -key chatsync_mutes_ts] == $ts}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [expr {$ts - 1}] [pte_mutes_xml {carol@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {carol@example.com 1}]]
        set replayed [list [pte_muted bob@example.com] [pte_muted carol@example.com]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [expr {$ts + 1}] [pte_mutes_xml {carol@example.com 1}]]
        list $first $replayed [pte_muted bob@example.com] [pte_muted carol@example.com] \
            [expr {[$::_client setting get -key chatsync_mutes_ts] == $ts + 1}]
    } -result {{1 1} {1 0} 0 1 1}

test pte-mutes-an-older-or-equal-list-is-logged {M18: a sealed list not applied because its stamp is older than, or the same as, the one here leaves a debug line, as the other drops do} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [expr {$ts - 1}] [pte_mutes_xml {carol@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {carol@example.com 1}]]
        list [llength [pte_logged "chatsync: the mute list on the server is older than the one here (stamp [expr {$ts - 1}]), not applied"]] \
            [llength [pte_logged "chatsync: the mute list on the server is the one here (stamp $ts), not applied again"]]
    } -result {1 1}

test pte-mutes-replay-under-our-own-change-is-ignored {a list this account sealed before a change made here -- an "unmute" the server hands back after the mute -- does not undo it} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set old [::drafts_h::pteFromOther $::_client $other $NS_MUTE current [clock microseconds] [pte_mutes_xml {}]]
        after 2
        tacky chats mute -acc $acc -jid bob@example.com
        ::drafts_h::settle $acc
        ::drafts_h::event $::_client $acc $NS_MUTE current $old
        list [pte_muted bob@example.com] \
            [expr {[$::_client setting get -key chatsync_mutes_ts] == [::drafts_h::stamp [::drafts_srv item $acc $NS_MUTE current]]}]
    } -result {1 1}

test pte-mutes-change-after-a-future-stamp-stays-newer {a list from a device whose clock runs ahead is applied, and a change here afterwards is sealed past its stamp} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[pte_later] + 3600000000}]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}]]
        $::_client conn clear
        tacky chats mute -acc $acc -jid carol@example.com
        set out [pte_published_stamp $NS_MUTE]
        list [expr {$out > $ts}] [expr {[$::_client setting get -key chatsync_mutes_ts] == $out}]
    } -result {1 1}

test pte-mutes-unstamped-list-only-while-none-is-kept {a list in clear, an item with neither, or a purge carries no stamp: ignored by a device with an OMEMO identity, and logged as not stamped once a sealed list was read} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current \
            [::tacky::core::xml::parse [pte_mutes_xml {dan@example.com 1}]]
        set before [pte_muted dan@example.com]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current \
            [::tacky::core::xml::parse [pte_mutes_xml {carol@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [j nothing -ns urn:example:0]
        $::_client conn feed [j message -from $acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event { j purge -node $NS_MUTE }
        }]
        list $before [pte_muted bob@example.com] [pte_muted carol@example.com] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not stamped, and a newer list was read here"]]
    } -result {0 1 0 3}

# A device with an OMEMO identity takes no list in clear, no empty item and
# no purge, even before it has read or sealed a list (stamp 0: a fresh
# install, a device upgraded from 1.0): the server can write any of them,
# and the next change here would seal, stamp and sign them for every device
# (the audit of 2026-10-26 #7). A device without one still reads them
# (test_mute.tcl, test_pins.tcl).
test pte-unsealed-lists-ignored-with-an-identity {with an OMEMO identity and no stamp kept, a mute list or pins in clear, an empty item and a purge change nothing and are logged; the next change here publishes the list without what the server planted} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set stamp0 [$::_client chatsync StampOf $NS_MUTE]
        ::drafts_h::event $::_client $acc $NS_MUTE current \
            [::tacky::core::xml::parse [pte_mutes_xml {bob@example.com 1}]]
        ::drafts_h::event $::_client $acc $NS_MUTE current [j nothing -ns urn:example:0]
        $::_client conn feed [j message -from $acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event { j purge -node $NS_MUTE }
        }]
        ::drafts_h::event $::_client $acc $NS_PINS current \
            [::tacky::core::xml::parse [pte_pins_xml alice@example.com sid-planted]]
        tacky chats mute -acc $acc -jid dan@example.com
        ::drafts_h::settle $acc
        set item [::drafts_srv item $acc $NS_MUTE current]
        set list [::tacky::core::xml::parse [pte_open $NS_MUTE current $item $other]]
        list $stamp0 [pte_muted bob@example.com] [pte_pinned alice@example.com] \
            [xsearch $list chat -get @jid] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not sealed, and this device seals"]] \
            [llength [pte_logged "chatsync: the pins list on the server was ignored: not sealed, and this device seals"]]
    } -result {0 0 {} dan@example.com 3 1}

test pte-pins-older-list-is-not-applied {as the mute list, the pins: an older or equal sealed list changes nothing, a newer one applies, and a list in clear is ignored once a sealed one was read} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current $ts [pte_pins_xml alice@example.com sid-1]]
        set first [pte_pinned alice@example.com]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current [expr {$ts - 1}] [pte_pins_xml alice@example.com sid-old]]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current $ts [pte_pins_xml alice@example.com sid-old]]
        ::drafts_h::event $::_client $acc $NS_PINS current \
            [::tacky::core::xml::parse [pte_pins_xml alice@example.com sid-clear]]
        set replayed [pte_pinned alice@example.com]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current [expr {$ts + 1}] [pte_pins_xml alice@example.com sid-2]]
        list $first $replayed [pte_pinned alice@example.com] \
            [expr {[$::_client setting get -key chatsync_pins_ts] == $ts + 1}]
    } -result {sid-1 sid-1 sid-2 1}

test pte-pins-replay-under-our-own-change-is-ignored {a pins list this account sealed before a pin made here does not undo the pin} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current $ts [pte_pins_xml alice@example.com sid-1]]
        set mine [::drafts_h::pteFromOther $::_client $other $NS_PINS current [expr {$ts + 10}] \
            [pte_pins_xml alice@example.com {sid-1 sid-2}]]
        ::drafts_h::event $::_client $acc $NS_PINS current $mine
        ::drafts_h::event $::_client $acc $NS_PINS current [::drafts_h::pteFromOther $::_client $other \
            $NS_PINS current [expr {$ts + 5}] [pte_pins_xml alice@example.com {}]]
        pte_pinned alice@example.com
    } -result {sid-1 sid-2}

# -- the wrapper --------------------------------------------------------------

test pte-wrap-and-unwrap {wrap puts by and type on the element around the mechanism's; unwrap gives them back} \
    -body {
        set e [::xmpp::client::pte::wrap juliet@capulet.lit urn:example:m [j inner -ns urn:example:m]]
        set w [::xmpp::client::pte::unwrap $e]
        list [::tacky::core::xml::write $e] [dict get $w by] [dict get $w type] [dict get $w inner tag] \
            [expr {[::xmpp::client::pte::find [j item -id x { j #as-is $e }]] eq $e}] \
            [::xmpp::client::pte::find [j item -id x { j other -ns urn:example:m }]]
    } -result {{<encrypted xmlns='urn:xmpp:pte:0' by='juliet@capulet.lit' type='urn:example:m'><inner xmlns='urn:example:m'/></encrypted>} juliet@capulet.lit urn:example:m inner 1 {}}

test pte-unwrap-refuses-the-malformed {unwrap refuses another element, a missing or full-JID by, a missing type, and anything but one mechanism element, each with a fixed reason} \
    -body {
        set out {}
        foreach e [list \
                [j encrypted -ns urn:xmpp:omemo:2 -by a@b -type t { j x }] \
                [j encrypted -ns urn:xmpp:pte:0 -type t { j x }] \
                [j encrypted -ns urn:xmpp:pte:0 -by a@b/res -type t { j x }] \
                [j encrypted -ns urn:xmpp:pte:0 -by a@b { j x }] \
                [j encrypted -ns urn:xmpp:pte:0 -by a@b -type t] \
                [j encrypted -ns urn:xmpp:pte:0 -by a@b -type t { j x; j y }]] {
            catch {::xmpp::client::pte::unwrap $e} msg opts
            lappend out [list [dict get $opts -errorcode] $msg]
        }
        lappend out [catch {::xmpp::client::pte::wrap "" t [j x]}]
        set out
    } -result {{{TACKY_PTE MALFORMED} {not a PTE element}} {{TACKY_PTE MALFORMED} {no by}} {{TACKY_PTE MALFORMED} {by is not a bare JID}} {{TACKY_PTE MALFORMED} {no type}} {{TACKY_PTE MALFORMED} {not one mechanism element}} {{TACKY_PTE MALFORMED} {not one mechanism element}} 1}

test pte-malformed-item-is-refused {a mute-node item whose PTE element is malformed is refused and changes nothing} \
    {*}$pte_env -body {
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        ::drafts_h::event $::_client $acc $NS_MUTE current [j encrypted -ns $NS_PTE -type $NS_SEALED1 { j sealed -ns $NS_SEALED1 }]
        list [pte_muted bob@example.com] [pte_logged "chatsync: the mute list on the server was refused: *"]
    } -result {1 {{chatsync: the mute list on the server was refused: malformed PTE element: no by}}}

# -- disco and pubsub ---------------------------------------------------------

test pte-disco-advertises-the-wrapper-and-our-mechanism {disco#info names urn:xmpp:pte:0 and https://ns.another.im/sealed/1} \
    {*}$pte_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn clear
        $::_client conn feed [j iq -type get -id disco1 -from bob@example.com/phone -to $acc/laptop {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        update
        set features {}
        foreach st [$::_client conn get_written] {
            if {[xsearch $st -get @id] eq "disco1"} {
                set features [xsearch $st query feature -gather @var]
            }
        }
        list [expr {"urn:xmpp:pte:0" in $features}] [expr {"https://ns.another.im/sealed/1" in $features}]
    } -result {1 1}

test pte-pubsub-sealed-item-round-trip {pubsub encryptItem seals a payload for item and node, openItem opens it there, and refuses it under another id or without an identity} \
    {*}$pte_env -body {
        set noIdentity [catch {$::_client pubsub encryptItem $NS_SEALED1 urn:example:n i1 [j x -ns urn:example:n]} m opts]
        set noIdentity [dict get $opts -errorcode]
        ::drafts_h::up $::_client $acc laptop
        set enc [$::_client pubsub encryptItem $NS_SEALED1 urn:example:n i1 [j x -ns urn:example:n { j y -body 7 }]]
        set r [$::_client pubsub openItem urn:example:n [j item -id i1 { j #as-is $enc }]]
        set moved [catch {$::_client pubsub openItem urn:example:n [j item -id i2 { j #as-is $enc }]} m]
        list $noIdentity [dict get $r type] [dict get $r by] [xsearch [dict get $r payload] y -get body] $moved $m \
            [catch {$::_client pubsub openItem urn:example:n [j item -id i1 { j x }]} m2] $m2
    } -result {{TACKY_PTE NO_IDENTITY} https://ns.another.im/sealed/1 user@example.com 7 1 {the signature does not verify under a device of ours} 1 {the item is no PTE item}}

# The mute list, the pins and a draft the read could not open are kept and
# opened again when our own devices change, never fetched again: the server
# holds the same bytes, and a newer item comes as the node's event. Read
# twice at every connect they were 17.5 KB of the user's desktop's
# (2026-11-06).
test pte-unreadable-items-opened-again-not-fetched-again {a mute list, pins and a draft on the server sealed to another device alone are tried again from what the read kept when our own devices change, with no second request for their nodes} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set to777 [list [list 777 [dict get $other pub]]]
        foreach {node itemId xml} [list \
                $NS_MUTE current [pte_mutes_xml {carol@example.com 1}] \
                $NS_PINS current [pte_pins_xml carol@example.com {m1}] \
                $NS_DRAFT bob@example.com [::drafts_h::draftXml [pte_later] hello]] {
            ::drafts_srv put $acc $node $itemId [::xmpp::client::pte::wrap $acc $NS_SEALED1 \
                [::xmpp::client::pte_seal::seal [list $node $itemId] [pte_later] $xml $to777 [dict get $other h] $NS_SEALED1]]
        }
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set pats {"chatsync: the mute list on the server is not readable here: *"
            "chatsync: the pins list on the server is not readable here: *"
            "chatsync: draft for bob@example.com not readable here: *"}
        set before [lmap p $pats { llength [pte_logged $p] }]
        $::_client conn clear
        $::_client bus publish omemo:<TrustList> -jid $acc -trustList {}
        update
        ::drafts_h::settle $acc
        set fetches 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] in [list $NS_MUTE $NS_PINS $NS_DRAFT]} { incr fetches }
        }
        list [lmap b $before { expr {$b >= 1} }] $fetches [lmap p $pats b $before { expr {[llength [pte_logged $p]] - $b} }] \
            [pte_muted carol@example.com]
    } -result {{1 1 1} 0 {1 1 1} 0}

