# XEP-0477 (Pubsub Targeted Encryption) on the account's own state nodes
# (chatsync.tcl, pte_seal.tcl, pte.tcl): items go out as <encrypted
# xmlns='urn:xmpp:pte:0' by='<account>' type='https://ns.another.im/sealed/1'>
# around the drafts' seal, and are read back from another own device; an
# item naming another account, another mechanism, or sealed for another
# node is refused. The old mute list (https://ns.another.im/mute/0) is
# read once since 1.3.11, at the move into the sync store, under these
# rules and its replay rule (pte_move); a device without an OMEMO identity
# no longer publishes it in clear. The wrapper itself refuses what is
# malformed; disco#info says urn:xmpp:pte:0; pubsub's internal openItem /
# encryptItem round-trip.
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

# The move of the old mute list (chatsync.tcl) with $item on its node: this
# device, up already, as a 1.3.10 one at its first session after the
# update, holding a list stamped $stamp; then that session.
proc pte_move {item {stamp 1}} {
    ::drafts_srv put $::acc $::NS_MUTE current $item
    $::_client setting set -key sync_moved:mute -value ""
    $::_client setting set -key chatsync_mutes_ts -value $stamp
    ::drafts_h::up $::_client $::acc laptop
}

# -- what goes out ------------------------------------------------------------

test pte-mutes-no-longer-go-out-in-clear-without-an-identity {a device without an OMEMO identity publishes no mute list in clear any more: the mutes stay in its local store} \
    {*}$pte_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn clear
        tacky chats mute -acc $acc -jid bob@example.com
        set n 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_MUTE} { incr n }
        }
        list $n [expr {[[$::_client sync tier open] own_get mute/bob@example.com] ne ""}] \
            [llength [pte_logged "chatsync: the mute list goes out unsealed*"]]
    } -result {0 1 0}

# -- what comes in ------------------------------------------------------------

test pte-mutes-from-another-device-are-applied {a PTE mute list another own device sealed to this one and signed is applied at the move} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        pte_move [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [pte_later] [pte_mutes_xml {bob@example.com 1}]]
        list [pte_muted bob@example.com] [pte_logged "chatsync: *refused*"]
    } -result {1 {}}

test pte-item-by-another-account-is-refused {an item sealed and signed by a device of ours but naming another account in by is refused, with one fixed reason, on every node} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        pte_move [::drafts_h::pteFromOther $::_client $other \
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
        pte_move $good
        list [pte_muted bob@example.com] \
            [pte_logged "chatsync: the mute list on the server was refused: *"]
    } -result {1 {{chatsync: the mute list on the server was refused: encrypted with a mechanism this node is not read under}}}

test pte-item-moved-to-another-node-or-id-is-refused {a sealed pinned chats list copied into the mute node does not verify: the context binds node and item} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        pte_move [::drafts_h::pteFromOther $::_client $other \
            https://ns.another.im/chatpins/0 current [pte_later] [pte_mutes_xml {bob@example.com 1}]]
        list [pte_muted bob@example.com] [pte_logged "*refused*"]
    } -result {0 {{chatsync: the mute list on the server was refused: the signature does not verify under a device of ours}}}

test pte-item-unsigned-is-refused {a PTE item with no signature, as the server could seal one, is refused} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        pte_move [::drafts_h::unsigned [::drafts_h::pteFromOther \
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

test pte-item-not-for-this-device-changes-nothing {a PTE mute list sealed to the other device alone leaves the list here as it is, and is no refusal: the move goes on with the list here} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        pte_move [::xmpp::client::pte::wrap $acc $NS_SEALED1 [::xmpp::client::pte_seal::seal [list $NS_MUTE current] [pte_later] \
            [pte_mutes_xml {}] [list [list 777 [dict get $other pub]]] [dict get $other h] $NS_SEALED1]]
        list [pte_muted bob@example.com] [llength [pte_logged "*refused*"]] \
            [llength [pte_logged "chatsync: the mute list on the server is not readable here: no key for this device"]] \
            [$::_client sync moved mute]
    } -result {1 0 1 1}

test pte-the-move-waits-while-the-identity-is-being-made {a fresh install whose OMEMO identity is still being made (its own device lists not answered yet) neither reads the old node nor marks the move: a list sealed to it opens only once it has one, and it would take none in clear (the audit of 2026-10-27 N5)} \
    {*}$pte_env -body {
        # The own list fetches go unanswered: no identity yet, one awaited.
        if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
        ::drafts_srv mute [::xmpp::client::omemo::devicesNode legacy]
        ::drafts_srv mute [::xmpp::client::omemo::devicesNode v2]
        ::drafts_srv put $acc $NS_MUTE current [j chats -ns $NS_MUTE {
            j chat -jid bob@example.com -muted 1 -mentions 1
        }]
        $::_client conn clear
        ::drafts_h::up $::_client $acc laptop
        set reads 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_MUTE} { incr reads }
        }
        list [$::_client omemo identity_pending] $reads [pte_muted bob@example.com] [$::_client sync moved mute]
    } -result {1 0 0 0}

# -- the replay rule (the old mute list, at the move) ----------------------

test pte-mutes-older-list-is-not-applied {at the move a sealed mute list is applied only when newer than the one here: an older one, as the server could replay, and an equal one change nothing and are logged} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [pte_later]
        pte_move [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [expr {$ts - 1}] [pte_mutes_xml {bob@example.com 1}]] $ts
        pte_move [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {carol@example.com 1}]] $ts
        set replayed [list [pte_muted bob@example.com] [pte_muted carol@example.com]]
        pte_move [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current [expr {$ts + 1}] [pte_mutes_xml {carol@example.com 1}]] $ts
        list $replayed [pte_muted carol@example.com] \
            [llength [pte_logged "chatsync: the mute list on the server is no newer than the one here (stamp [expr {$ts - 1}]), not applied"]] \
            [llength [pte_logged "chatsync: the mute list on the server is no newer than the one here (stamp $ts), not applied"]]
    } -result {{0 0} 1 1 1}

test pte-mutes-change-after-a-future-stamp-stays-newer {a list from a device whose clock runs ahead is moved at its stamp, and a change here afterwards is written past it} \
    {*}$pte_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[pte_later] + 3600000000}]
        pte_move [::drafts_h::pteFromOther $::_client $other \
            $NS_MUTE current $ts [pte_mutes_xml {bob@example.com 1}]]
        tacky chats unmute -acc $acc -jid bob@example.com
        set e [[$::_client sync tier open] own_get mute/bob@example.com]
        list [expr {[dict get $e ts] > $ts}] [pte_muted bob@example.com]
    } -result {1 0}

test pte-unsealed-lists-ignored-with-an-identity {with an OMEMO identity a mute list in clear on the old node, which the server can write as it likes, is not taken at the move, stamp kept or not, and is logged} \
    {*}$pte_env -body {
        # On the node before the first session, which moves (no stamp here).
        if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
        ::drafts_srv put $acc $NS_MUTE current [::tacky::core::xml::parse [pte_mutes_xml {bob@example.com 1}]]
        ::drafts_h::up $::_client $acc laptop
        set unstamped [pte_muted bob@example.com]
        pte_move [::tacky::core::xml::parse [pte_mutes_xml {carol@example.com 1}]] 5
        list $unstamped [pte_muted carol@example.com] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not sealed, and this device seals"]] \
            [llength [pte_logged "chatsync: the mute list on the server was ignored: not stamped, and a newer list was read here"]]
    } -result {0 0 1 1}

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

test pte-malformed-item-is-refused {a mute-node item whose PTE element is malformed is refused at the move and changes nothing} \
    {*}$pte_env -body {
        ::drafts_h::up $::_client $acc laptop
        tacky chats mute -acc $acc -jid bob@example.com
        pte_move [j encrypted -ns $NS_PTE -type $NS_SEALED1 { j sealed -ns $NS_SEALED1 }]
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
