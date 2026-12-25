# Helpers for the sealed-drafts suites (chatsync.tcl): a client brought up
# with an OMEMO identity against omemo_fake_server's PEP, and other devices
# of the same account played with an omemo_test_peer and a drafts
# keypair of their own, sealing and opening with ::xmpp::client::pte_seal the way the
# module does: as this release's XEP-0477 item (pteFromOther,
# draftFromOther).
package provide tacky::draftsharness 0.1

package require tacky::omemoharness

# What omemo_fake_server answers through: a client's connection.
tacky::type drafts_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

namespace eval ::drafts_h {
    variable NS_DRAFT https://ns.another.im/drafts/0
    variable NS_KEYS https://ns.another.im/drafts-keys/0
    variable NS_SEALED1 https://ns.another.im/sealed/1
    variable NS_PTE urn:xmpp:pte:0
    # dev -> {h H dev D priv P pub Q}: the other devices of the account
    variable Others {}
}

# Bind and fire <Ready>, answering what the client writes from a fake PEP
# service until it is quiet: OMEMO generates and publishes its identity,
# chatsync its drafts key.
proc ::drafts_h::up {client acc resource} {
    if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
    if {[info commands ::drafts_probe_c] eq ""} { drafts_probe create ::drafts_probe_c -client $client }
    $client conn configure -bound-jid $acc/$resource
    $client conn fire_ready 0
    settle $acc
}

proc ::drafts_h::settle {acc} {
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[::drafts_srv answer ::drafts_probe_c $acc] == 0} {
            update
            if {[::drafts_srv answer ::drafts_probe_c $acc] == 0} return
        }
    }
}

# This client's own device id, drawn as ever but so that its entry
# privacy-device/ID stands in the sync bucket of $key: by default one that
# this client alone writes. Where another device's entry shares a bucket with
# one of ours, that bucket goes up anew with both, and an id drawn freely did
# that to a case's own entries one time in 64. Until cleanup.
proc ::drafts_h::drawBeside {{key moved/privacy}} {
    drawFreely
    rename ::xmpp::client::omemo::drawDeviceId ::drafts_h::drawn
    proc ::xmpp::client::omemo::drawDeviceId {} [string map [list @B@ [::tacky_sync::BidOf tacky $key]] {
        while {1} {
            set dev [::drafts_h::drawn]
            if {[::tacky_sync::BidOf tacky privacy-device/$dev] eq "@B@"} { return $dev }
        }
    }]
}
proc ::drafts_h::drawFreely {} {
    if {[info commands ::drafts_h::drawn] eq ""} return
    rename ::xmpp::client::omemo::drawDeviceId {}
    rename ::drafts_h::drawn ::xmpp::client::omemo::drawDeviceId
}

proc ::drafts_h::cleanup {} {
    variable Others
    drawFreely
    dict for {dev o} $Others { catch {[dict get $o h] destroy} }
    set Others {}
    catch {::drafts_probe_c destroy}
    catch {::drafts_srv destroy}
}

# Another device of $acc: an OMEMO identity under $dev on the legacy list
# and its bundle on the server (so the client pins its key when it comes
# up), and a drafts keypair. Its key item is published with publishKey.
proc ::drafts_h::other {acc dev} {
    variable Others
    if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
    set h [omemo_peer $acc $dev]
    lassign [tacky::crypto::generate_keypair] priv pub
    set devices [list $dev]
    set node [::drafts_srv item $acc [::xmpp::client::omemo::devicesNode legacy] current]
    if {$node ne ""} {
        set devices [concat [::xmpp::client::omemo::deviceListFromNode $node] $dev]
    }
    ::drafts_srv put $acc [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy $devices]
    ::drafts_srv put $acc [::xmpp::client::omemo::bundlesNode legacy $dev] current \
        [::xmpp::client::omemo::bundleToNode [$h bundle legacy]]
    set o [dict create h $h dev $dev priv $priv pub $pub]
    dict set Others $dev $o
    return $o
}

# The key item for device $o; $signer (a peer) signs it, $o's own identity
# by default, and $pub stands in for its key when given.
proc ::drafts_h::keyItem {acc o {signer ""} {pub ""}} {
    variable NS_KEYS
    if {$signer eq ""} { set signer [dict get $o h] }
    if {$pub eq ""} { set pub [dict get $o pub] }
    set dev [dict get $o dev]
    set sig [$signer sign [::xmpp::client::pte_seal::keyMessage $acc $dev $pub]]
    return [j key -ns $NS_KEYS -device $dev {
        j pub -body [binary encode base64 $pub]
        j sig -body [binary encode base64 $sig]
    }]
}

proc ::drafts_h::publishKey {acc o {signer ""} {pub ""}} {
    variable NS_KEYS
    ::drafts_srv put $acc $NS_KEYS [dict get $o dev] [keyItem $acc $o $signer $pub]
}

# A PEP event from $from carrying $item under $node.
proc ::drafts_h::event {client from node itemId payload} {
    $client conn feed [j message -from $from -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node {
                j item -id $itemId { j #as-is $payload }
            }
        }
    }]
    # The burst the stanza opened settles at idle, as the event loop has it
    # (client.tcl Durable): a draft is applied then (chatsync DraftQueue).
    update idletasks
}

# This client's own device: {dev D priv P pub Q}.
proc ::drafts_h::self {client} {
    lassign [::xmpp::client::keypair::ensure $client chatsync drafts_private_key drafts_public_key] priv pub
    return [dict create dev [$client omemo device_id] priv $priv pub $pub]
}

# The payload the server holds for $chat's draft, "" when none: the PTE
# element this release publishes.
proc ::drafts_h::stored {acc chat} {
    variable NS_DRAFT
    ::drafts_srv item $acc $NS_DRAFT $chat
}

# Whether $payload is a PTE element.
proc ::drafts_h::isPte {payload} {
    variable NS_PTE
    expr {$payload ne "" && [dict get $payload tag] eq "encrypted" && [dict get $payload ns] eq $NS_PTE}
}

# The sealed envelope of $payload: the <sealed/> inside a PTE element, or
# the payload itself.
proc ::drafts_h::inner {payload} {
    if {[isPte $payload]} { return [lindex [dict get $payload children] 0] }
    return $payload
}

# $payload with its sealed envelope replaced by $node (a PTE element keeps
# its wrapper).
proc ::drafts_h::withInner {payload node} {
    if {[isPte $payload]} {
        dict set payload children [list $node]
        return $payload
    }
    return $node
}

# The rids a stored sealed envelope carries a key for, sorted.
proc ::drafts_h::rids {draft} {
    set out {}
    xsearch [inner $draft] key -script k { lappend out [xsearch $k -get @rid] }
    lsort -integer $out
}

# The microsecond stamp a sealed envelope carries.
proc ::drafts_h::stamp {draft} {
    set draft [inner $draft]
    set secs [clock scan [xsearch $draft -get @ts] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    expr {$secs * 1000000 + [xsearch $draft -get @usec]}
}

# The plaintext of a draft under PTE: the <draft/> of drafts:0.
proc ::drafts_h::draftXml {ts text} {
    variable NS_DRAFT
    ::tacky::core::xml::write [j draft -ns $NS_DRAFT \
        -ts [clock format [expr {$ts / 1000000}] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1] \
        -usec [expr {$ts % 1000000}] { j body -body $text }]
}

# The PTE item payload the other device $o publishes as item $itemId of
# $node: $text sealed under https://ns.another.im/sealed/1 to this client's device
# and to $o, signed by $o, `by` $acc (the account, unless a test says
# otherwise).
proc ::drafts_h::pteFromOther {client o node itemId ts text {by ""}} {
    variable NS_SEALED1
    set me [self $client]
    if {$by eq ""} { set by [[dict get $o h] account_jid] }
    ::xmpp::client::pte::wrap $by $NS_SEALED1 [::xmpp::client::pte_seal::seal [list $node $itemId] $ts $text \
        [list [list [dict get $me dev] [dict get $me pub]] [list [dict get $o dev] [dict get $o pub]]] \
        [dict get $o h] $NS_SEALED1]
}

# A draft for $chat as the other device $o publishes it this release.
proc ::drafts_h::draftFromOther {client o chat ts text} {
    variable NS_DRAFT
    pteFromOther $client $o $NS_DRAFT $chat $ts [draftXml $ts $text]
}

# $draft with its <sig/> left out, as a device of v0.9.9-alpha3 (or the
# server) would write it.
proc ::drafts_h::unsigned {draft} {
    set node [inner $draft]
    set kept {}
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "sig"} { lappend kept $c }
    }
    dict set node children $kept
    return [withInner $draft $node]
}

# $draft opened as device $o ({dev priv ...}) would open it. $what is the
# chat (for a draft) or the node's namespace (for the tags list, item
# `current`); a PTE draft opens to its body text, anything else to the
# plaintext as it is.
proc ::drafts_h::open {what draft o} {
    variable NS_DRAFT
    if {![isPte $draft]} {
        return [::xmpp::client::pte_seal::open $what [stamp $draft] $draft [dict get $o dev] [dict get $o priv]]
    }
    if {[string match https://* $what] || [string match urn:* $what]} {
        set context [list $what current]
    } else {
        set context [list $NS_DRAFT $what]
    }
    set text [::xmpp::client::pte_seal::open $context [stamp $draft] [inner $draft] [dict get $o dev] [dict get $o priv]]
    if {[lindex $context 0] ne $NS_DRAFT} { return $text }
    return [xsearch [::tacky::core::xml::parse $text] body -get body]
}

# The user verifies the own device $o here (after up): what a list read
# under the `verified` signer rule asks of its signer. SetTrust stands for
# the comparison (verify/0), the host's omemo trust refusing an own device.
proc ::drafts_h::verify {client acc o} {
    $client omemo SetTrust -jid $acc -device [dict get $o dev] -state trusted
}
