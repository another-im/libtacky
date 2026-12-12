# XEP-0477 (Pubsub Targeted Encryption) on the account's own state nodes
# (chatsync.tcl, pte_seal.tcl, pte.tcl): the mute list, the pins, the tags
# list and the drafts go out as <encrypted xmlns='urn:xmpp:pte:0'
# by='<account>' type='https://ns.another.im/sealed/1'> around the drafts' seal, and
# are read back from another own device; an item naming another account,
# another mechanism, or sealed for another node is refused; a device
# without an OMEMO identity still publishes its mute list and pins in
# clear; the wrapper itself refuses what is malformed; disco#info says
# urn:xmpp:pte:0; pubsub's internal openItem / encryptItem round-trip.
# A <draft/> of https://ns.another.im/drafts/1, the first sealed envelope,
# is refused since 1.3.11 as any other element. OMEMO 2 as the mechanism
# is test_pte_omemo.tcl's.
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

set pte_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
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

test pte-mutes-go-out-in-clear-without-an-identity {a device without an OMEMO identity publishes its mute list in clear, as before, and says so once} \
    {*}$pte_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn clear
        tacky chats mute -acc $acc -jid bob@example.com
        tacky chats mute -acc $acc -jid carol@example.com
        set mutes {}
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_MUTE} {
                set mutes [lsort [xsearch $st pubsub publish item chats chat -gather @jid]]
            }
        }
        list $mutes [llength [xsearch [lindex [$::_client conn get_written] end] pubsub publish item encrypted]] \
            [llength [pte_logged "chatsync: the mute list goes out unsealed: no OMEMO identity*"]]
    } -result {{bob@example.com carol@example.com} 0 1}

# -- what comes in ------------------------------------------------------------

test pte-mutes-from-another-device-are-applied {a PTE mute list another own device sealed to this one and signed is applied} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]
        list [pte_muted bob@example.com] [pte_logged "chatsync: *refused*"]
    } -result {1 {}}

test pte-item-by-another-account-is-refused {an item sealed and signed by a device of ours but naming another account in by is refused, with one fixed reason, on every node} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}] mallory@example.com]
        ::drafts_h::event $::_client $acc https://ns.another.im/chatpins/0 current [::drafts_h::pteFromOther $::_client $other \
            https://ns.another.im/chatpins/0 current $ts "<chats xmlns='https://ns.another.im/chatpins/0'/>" mallory@example.com]
        list [pte_muted bob@example.com] \
            [pte_logged "*refused: published by another account"]
    } -result {0 {{chatsync: the mute list on the server was refused: published by another account} {pte_seal: a pinned chats list on the server was refused: published by another account}}}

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

test pte-item-moved-to-another-node-or-id-is-refused {a sealed pinned chats list copied into the mute node does not verify: the context binds node and item} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::pteFromOther $::_client $other \
            https://ns.another.im/chatpins/0 current $ts [pte_mutes_xml {bob@example.com 1}]]
        list [pte_muted bob@example.com] [pte_logged "*refused*"]
    } -result {0 {{chatsync: the mute list on the server was refused: the signature does not verify under a device of ours}}}

test pte-item-unsigned-is-refused {a PTE item with no signature, as the server could seal one, is refused} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::event $::_client $acc $NS_MUTE current [::drafts_h::unsigned [::drafts_h::pteFromOther \
            $::_client $other $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]]
        list [pte_muted bob@example.com] [pte_logged "chatsync: the mute list on the server was refused: *"]
    } -result {0 {{chatsync: the mute list on the server was refused: not signed}}}

# A <draft/> of https://ns.another.im/drafts/1 for $chat at $ts as 1.3.10
# still opened one: the cipher of sealed/1 with drafts/1 in the associated
# data, the signature and the key label, the chat JID as the context;
# sealed to this client's device and signed by the other device $o.
proc pte_drafts1 {o chat ts text} {
    set ns https://ns.another.im/drafts/1
    set me [::drafts_h::self $::_client]
    set ctx [encoding convertto utf-8 $chat]
    set key [tacky::crypto::random 32]
    set iv [tacky::crypto::random 12]
    set ct [tacky::crypto::aead_seal $key $iv [binary format a*ca*ca* $ns 0 $ctx 0 $ts] \
        [encoding convertto utf-8 $text]]
    set rid [dict get $me dev]
    set wrapped [tacky::crypto::box_seal "$ns key" [dict get $me pub] $key]
    set h [dict get $o h]
    set acc [$h account_jid]
    set dev [$h device_id]
    set msg [binary format a*ca*cIa*ca*cIa*Ia*IIIa* $ns 0 [encoding convertto utf-8 $acc] 0 $dev $ctx 0 $ts 0 \
        [string length $iv] $iv [string length $ct] $ct 1 $rid [string length $wrapped] $wrapped]
    set sig [$h sign $msg]
    return [j draft -ns $ns -ts [clock format [expr {$ts / 1000000}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] \
            -usec [expr {$ts % 1000000}] {
        j payload -iv [binary encode base64 $iv] -body [binary encode base64 $ct]
        j key -rid $rid -body [binary encode base64 $wrapped]
        j sig -by $dev -body [binary encode base64 $sig]
    }]
}

test pte-a-drafts-1-envelope-is-refused-as-any-other-element \
    {a <draft/> of https://ns.another.im/drafts/1 that 1.3.10 opened (sealed to this device, signed by another device of ours) is refused as not a sealed envelope, never opened} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        set draft [pte_drafts1 $other bob@example.com $ts "meet at noon"]
        list [catch {$::_client pte_seal openSealed bob@example.com $ts $draft} r opts] $r \
            [dict getdef $opts -errorcode {}]
    } -result {1 {not a sealed envelope} {TACKY_PTE_SEAL REFUSED}}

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
    lmap p [$::_client chatsync PinnedMessages -jid $jid] { dict get $p id }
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
test pte-unsealed-lists-ignored-with-an-identity {with an OMEMO identity and no stamp kept, a mute list in clear, an empty item and a purge change nothing and are logged; the next change here publishes the list without what the server planted} \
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
        tacky chats mute -acc $acc -jid dan@example.com
        ::drafts_h::settle $acc
        set item [::drafts_srv item $acc $NS_MUTE current]
        set list [::tacky::core::xml::parse [pte_open $NS_MUTE current $item $other]]
        list $stamp0 [pte_muted bob@example.com] \
            [xsearch $list chat -get @jid] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not sealed, and this device seals"]]
    } -result {0 0 dan@example.com 3}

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
test pte-unreadable-items-opened-again-not-fetched-again {a mute list on the server sealed to another device alone are tried again from what the read kept when our own devices change, with no second request for their nodes} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set to777 [list [list 777 [dict get $other pub]]]
        foreach {node itemId xml} [list \
                $NS_MUTE current [pte_mutes_xml {carol@example.com 1}]] {
            ::drafts_srv put $acc $node $itemId [::xmpp::client::pte::wrap $acc $NS_SEALED1 \
                [::xmpp::client::pte_seal::seal [list $node $itemId] [pte_later] $xml $to777 [dict get $other h] $NS_SEALED1]]
        }
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set pats {"chatsync: the mute list on the server is not readable here: *"}
        set before [lmap p $pats { llength [pte_logged $p] }]
        $::_client conn clear
        $::_client bus publish omemo:<TrustList> -jid $acc -trustList {}
        update
        ::drafts_h::settle $acc
        set fetches 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_MUTE} { incr fetches }
        }
        list [lmap b $before { expr {$b >= 1} }] $fetches [lmap p $pats b $before { expr {[llength [pte_logged $p]] - $b} }] \
            [pte_muted carol@example.com]
    } -result {1 0 1 0}

