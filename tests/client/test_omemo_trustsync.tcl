# Tests for the sync of the user's OMEMO trust decisions (omemo trust /
# accept_identity): since 1.4.0 each decision an entry of the sync store's
# verified tier (omemo-trust/<jid>/<device>, docs/protocol/sync-0.md
# section 7.4) at the decision's own stamp, sealed and signed, bound to the
# key's fingerprint, never the blind-trust setting's; a decision from
# another own device applied here when this device holds the same key (a
# verification ending blind trust, an accepted key accepted), waiting while
# it does not hold that key yet, ignored for another key; unsigned,
# unsealed, foreign or older entries refused; compaction as tombstones; the
# start's pull held for the decisions' read; and the move of 1.3.10's list
# (https://ns.another.im/omemo-trust/0, section 7.5).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set ROMEO romeo@montague.lit
set NS_OT https://ns.another.im/omemo-trust/0
set NS_SYNC https://ns.another.im/sync/0
set NODE_V https://ns.another.im/sync/0#verified

proc ot_log {record} { lappend ::ot_log [dict get $record -text] }

set ot_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    ::drafts_h::drawBeside
    set ::ot_log {}
    set ::ot_savedLogproc [jlog cget -logproc]
    set ::ot_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc ot_log -defaultlevel debug
    set ::ot_events {}
    tacky listen omemo <TrustChanged> {apply {{ev} {
        lappend ::ot_events [list [dict get $ev -jid] [dict get $ev -device] [dict get $ev -state]]
    }}}
    array set ::ot_peers {}
    set ::ot_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
} -extra-cleanup {
    jlog configure -logproc $::ot_savedLogproc -defaultlevel $::ot_savedLevel
    lassign $::ot_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    unset -nocomplain ::ot_saved
    foreach k [array names ::ot_peers] { catch {$::ot_peers($k) destroy} }
    array unset ::ot_peers
    ::drafts_h::cleanup
    unset -nocomplain ::ot_events ::ot_log ::ot_savedLogproc ::ot_savedLevel
}]

# Romeo's device $dev under a fresh identity ($tag tells two apart): its
# bundle on the server and the device on his list; the handle.
proc ot_romeo {dev {tag a}} {
    set h [omemo_peer $::ROMEO $dev]
    set ::ot_peers($dev,$tag) $h
    set node [::drafts_srv item $::ROMEO [::xmpp::client::omemo::devicesNode legacy] current]
    set devices [expr {$node eq "" ? {} : [::xmpp::client::omemo::deviceListFromNode $node]}]
    if {$dev ni $devices} { lappend devices $dev }
    ::drafts_srv put $::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy $devices]
    ::drafts_srv put $::ROMEO [::xmpp::client::omemo::bundlesNode legacy $dev] current \
        [::xmpp::client::omemo::bundleToNode [$h bundle legacy]]
    return $h
}

# This client fetches romeo's list and device $dev's bundle: its key is
# pinned here (or, changed, recorded).
proc ot_fetch {dev} {
    $::_client omemo FetchDevicelist $::ROMEO legacy [list apply {args {}}]
    ::drafts_h::settle $::acc
    $::_client omemo FetchBundle $::ROMEO $dev legacy [list apply {args {}}]
    ::drafts_h::settle $::acc
    update
}

# Romeo's device $dev as trust_list has it: {trust verified fingerprint
# new_fingerprint}, "" when not listed.
proc ot_row {dev} {
    foreach r [$::_client omemo trust_list -jid $::ROMEO] {
        if {[dict get $r device] == $dev} {
            return [list [dict get $r trust] [dict getdef $r verified 0] \
                [dict get $r fingerprint] [dict getdef $r new_fingerprint ""]]
        }
    }
    return ""
}

proc ot_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

proc ot_tier {} { $::_client sync tier verified }
proc ot_key {jid id} { return omemo-trust/$jid/$id }

# An entry's JSON value: {"fp","state"} and "blind":true for $blind 1.
proc ot_json {fp state {blind ""}} {
    set m [list fp [::tacky::core::json::string $fp] state [::tacky::core::json::string $state]]
    if {$blind eq "1"} { lappend m blind true }
    ::tacky::core::json::object {*}$m
}

# Every item of the verified node the server holds: {id item} each.
proc ot_node_items {} {
    set out {}
    for {set b 0} {$b < 64} {incr b} {
        set id [format b%02x $b]
        set item [::drafts_srv item $::acc $::NODE_V $id]
        if {$item ne ""} { lappend out $id $item }
    }
    return $out
}

# The trust entries on the verified node as device $o opens them, sorted:
# {jid id value} each (tombstones left out).
proc ot_node_entries {o} {
    set out {}
    foreach {id item} [ot_node_items] {
        set xml [::xmpp::client::pte_seal::open [list $::NODE_V $id] [::drafts_h::stamp $item] \
            [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
        foreach e [xsearch [::tacky::core::xml::parse $xml] e] {
            if {[xsearch $e -get @space] ne "tacky" || [xsearch $e -get @del] eq "1"} continue
            if {![regexp {^omemo-trust/(.+)/([^/]+)$} [xsearch $e -get @k] -> jid id]} continue
            lappend out [list $jid $id [xsearch $e -get body]]
        }
    }
    lsort $out
}

# The node's entries as device $o opens them: {jid id fp state} per device.
proc ot_opened {o} {
    lmap e [ot_node_entries $o] {
        set v [::tacky::core::json::parse [lindex $e 2]]
        list [lindex $e 0] [lindex $e 1] [dict get $v fp] [dict get $v state]
    }
}

# Buckets of the verified tier as another device $o seals them (to this
# client and $o), stamped past their newest entry: each of $entries {jid
# id fp state ts ?blind? ?del?} under omemo-trust/<jid>/<id>; $by stands in
# for the account. {bid item xml} per bucket. ($ts, the old list's stamp,
# is not used: each entry carries its own.)
proc ot_from_other {o ts entries {by ""}} {
    set byBid {}
    foreach e $entries {
        lassign $e jid id
        dict lappend byBid [::tacky_sync::BidOf tacky [ot_key $jid $id]] $e
    }
    set out {}
    dict for {bid es} $byBid {
        set stamp 0
        set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
            foreach e $es {
                lassign $e jid id fp state ets blind del
                if {$ets > $stamp} { set stamp $ets }
                if {$del eq "1"} {
                    j e -space tacky -k [ot_key $jid $id] -ts $ets -dev [dict get $o dev] -del 1
                } else {
                    j e -space tacky -k [ot_key $jid $id] -ts $ets -dev [dict get $o dev] \
                        -body [ot_json $fp $state $blind]
                }
            }
        }]]
        lappend out $bid [::drafts_h::pteFromOther $::_client $o $::NODE_V $bid [expr {$stamp + 1}] $xml $by] $xml
    }
    return $out
}

# Those buckets as PEP events.
proc ot_event {items} {
    foreach {bid item xml} $items {
        ::drafts_h::event $::_client $::acc $::NODE_V $bid $item
    }
    update
}

# Those buckets put on the server, with $o's head naming them, as a device
# publishes them.
proc ot_put_store {o items} {
    set lines {}
    set top 0
    foreach {bid item xml} $items {
        ::drafts_srv put $::acc $::NODE_V $bid $item
        set ts [::drafts_h::stamp $item]
        if {$ts > $top} { set top $ts }
        lappend lines [list $bid $ts [::tacky_sync::Sha $xml] [string length $xml]]
    }
    set head [::tacky::core::xml::write [j head -ns $::NS_SYNC -buckets 64 {
        foreach l $lines {
            lassign $l bid ts sha size
            j b -id $bid -ts $ts -dev [dict get $o dev] -sha $sha -size $size
        }
    }]]
    ::drafts_srv put $::acc $::NODE_V head [::drafts_h::pteFromOther $::_client $o $::NODE_V head [expr {$top + 1}] $head]
}

# 1.3.10's <decisions/> as device $o published it on the old node, stamped
# $ts, each of $entries {jid id fp state ts ?blind?}.
proc ot_old_list {o ts entries} {
    set xml [::tacky::core::xml::write [j decisions -ns $::NS_OT {
        foreach e $entries {
            lassign $e jid id fp state ets blind
            if {$blind ne ""} {
                j device -jid $jid -id $id -fp $fp -state $state -ts $ets -blind $blind
            } else {
                j device -jid $jid -id $id -fp $fp -state $state -ts $ets
            }
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_OT current $ts $xml
}

proc ot_old_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_OT} { incr n }
    }
    return $n
}

proc ot_logged {pattern} { llength [lsearch -all -glob $::ot_log $pattern] }

# The other own device, 777, verified here: the verified tier is taken only
# from a device of ours the user verified, never from one that
# blind trust alone would encrypt to.
proc ot_verify_other {} {
    $::_client omemo SetTrust -jid $::acc -device 777 -state trusted
    set ::ot_events {}
}

# -- publishing ---------------------------------------------------------------

test omemo-trustsync-decision-is-published-bound-to-the-key {trusting a device after checking it, refusing one, or accepting a new key is an entry of the verified tier at the decision's stamp, sealed to this device and a trusted own device and signed, bound to the key's fingerprint, never in clear; a blind trust as `blind`, never as `trusted`; nothing goes to the old node} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set h3 [ot_romeo 6161]
        ot_fetch 4242; ot_fetch 5151; ot_fetch 6161
        $::_client conn clear
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        $::_client omemo trust -jid $ROMEO -device 5151 -state untrusted
        $::_client omemo trust -jid $ROMEO -device 6161 -state trusted -blind 1
        ot_settle
        set item [::drafts_srv item $acc $NODE_V [::tacky_sync::BidOf tacky [ot_key $ROMEO 4242]]]
        set me [::drafts_h::self $::_client]
        set onWire 0
        foreach st [$::_client conn get_written] {
            if {[string first [$h1 fingerprint] [::tacky::core::xml::write $st]] >= 0} { set onWire 1 }
        }
        set kept [dict get [lindex [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e device] != 4242} continue; set e
        }] 0] ts]
        list [dict get [::drafts_h::inner $item] ns] $onWire \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [expr {[ot_opened $other] eq [list [list $ROMEO 4242 [$h1 fingerprint] trusted] \
                [list $ROMEO 5151 [$h2 fingerprint] untrusted] [list $ROMEO 6161 [$h3 fingerprint] blind]]}] \
            [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] ts] == $kept}] \
            [llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $NS_OT]]
    } -result {https://ns.another.im/sealed/1 0 1 1 1 0}

# -- reading ------------------------------------------------------------------

test omemo-trustsync-verification-from-another-device-applies-to-the-same-key {a trusted decision another own device made for the key this device pinned makes the device trusted and verified here, ends blind trust for the contact, and is told} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set before [$::_client omemo Usable $ROMEO 5151 [$::_client omemo AnyVerified $ROMEO]]
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        list [lrange [ot_row 4242] 0 1] $before \
            [$::_client omemo Usable $ROMEO 5151 [$::_client omemo AnyVerified $ROMEO]] $::ot_events
    } -result [list {trusted 1} 1 0 [list [list $ROMEO 4242 trusted]]]

test omemo-trustsync-list-from-an-own-device-not-verified-is-ignored {decisions signed by an own device that blind trust alone takes (one the server may have added to our list) are ignored, said at debug, and change no trust and keep nothing, even one making that device itself trusted; once the user verified that device, its next decision applies} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [clock microseconds]
        set item [ot_from_other $other $ts [list \
            [list $ROMEO 4242 [$h1 fingerprint] trusted $ts] \
            [list $acc 777 [$::_client omemo Fingerprint $acc 777] trusted $ts]]]
        ot_event $item
        set ignored [list [lrange [ot_row 4242] 0 1] [$::_client omemo trustOf $acc 777] \
            [expr {[$::_client.omemo.decisions decisionsSnapshot] eq ""}] $::ot_events \
            [expr {[ot_logged "sync: bucket * of the verified tier was signed by a device of ours not verified here: left out"] > 0}]]
        # Verifying it publishes a decision of ours, stamped past that list.
        ot_verify_other
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        list $ignored [lrange [ot_row 4242] 0 1]
    } -result {{{undecided 0} undecided 1 {} 1} {trusted 1}}

test omemo-trustsync-a-comparison-made-elsewhere-counts-for-an-own-device-trusted-by-less {an own device trusted here with no decision of the user's on record (another client's trust message) is not one whose codes were compared; the decision of another device of ours that compared them makes it one, and is told} \
    {*}$ot_env -body {
        ::drafts_h::other $acc 777
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo PutRow $acc 777 [dict replace [$::_client omemo Row $acc 777] trust trusted]
        $::_client omemo NoteVerified $acc 777 trusted
        set fp [dict get [$::_client omemo Row $acc 777] key]
        set shown {apply {{acc} { lmap r [$::_client omemo trust_list -jid $acc] { list [dict get $r verified] [dict get $r compared] } }}}
        set out [list [$::_client omemo OwnCompared 777] [{*}$shown $acc]]
        set ::ot_told 0
        $::_client bus subscribe ot_told omemo:<TrustChanged> {apply {{args} { incr ::ot_told }}}
        $::_client omemo applyRemoteDecisions [list [dict create jid $acc device 777 fingerprint $fp \
            state trusted ts [clock microseconds]]]
        update
        $::_client bus unsubscribe ot_told
        lappend out [$::_client omemo OwnCompared 777] [{*}$shown $acc] $::ot_told
    } -result {0 {{1 0} {0 0}} 1 {{1 1} {0 0}} 1}

# For our own devices "trusted" is "verified" (the owner's rulings of
# 2026-12-12, since 1.4.0): pte_seal OwnDeviceVerified, the `-signer
# verified` rule; and only a comparison trusts an own device, the host's
# trust and accept_identity refusing one (OWN_VERIFY). A contact's devices
# keep the old meaning.
test omemo-trustsync-list-from-an-own-device-trusted-blind-before-1.4.0-applies {a trust list signed by an own device trusted blind before 1.4.0 (the row as an older version left it) applies, while trust_list still says that device is not verified; a contact's device trusted blind stays unverified and leaves blind trust on for that contact} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set h3 [ot_romeo 6161]
        ot_fetch 4242; ot_fetch 5151; ot_fetch 6161
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted -blind 1
        $::_client omemo trust -jid $ROMEO -device 5151 -state trusted -blind 1
        set ::ot_events {}
        set usable [$::_client omemo Usable $ROMEO 6161 [$::_client omemo AnyVerified $ROMEO]]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        set own {}
        foreach r [$::_client omemo trust_list -jid $acc] {
            if {[dict get $r device] == 777} { set own [list [dict get $r trust] [dict get $r verified]] }
        }
        set hd [$::_client omemo handle]
        list [lrange [ot_row 4242] 0 1] $own [::tacky_pte_seal::OwnDeviceVerified $hd $acc 777] \
            [lrange [ot_row 5151] 0 1] [lrange [ot_row 6161] 0 1] $usable
    } -result {{trusted 1} {trusted 0} 1 {trusted 0} {undecided 0} 1}

test omemo-trustsync-list-from-an-own-device-the-setting-alone-covers-is-ignored {an own device undecided, which OMEMO encrypts to under the blind-trust setting with no word of the user's, does not count: its trust list is ignored (UNVERIFIED) and OwnDeviceVerified says no} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set hd [$::_client omemo handle]
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        list [$::_client omemo blind_trust] [$::_client omemo trustOf $acc 777] \
            [::tacky_pte_seal::OwnDeviceTrusted $hd $acc 777] [::tacky_pte_seal::OwnDeviceVerified $hd $acc 777] \
            [lrange [ot_row 4242] 0 1]
    } -result {1 undecided 1 0 {undecided 0}}

# The error code and the message's head of $script, "" when it passed.
proc ot_refusal {script} {
    if {![catch {uplevel 1 $script} err opts]} { return "" }
    list [dict get $opts -errorcode] [lindex [split $err :] 0] [string match "*verify start*" $err]
}

test omemo-trustsync-the-host-cannot-trust-an-own-device {omemo trust -state trusted, with -blind 1 or without, on a device of our own is refused with OWN_VERIFY naming verify start, and nothing changes, nothing is told or synced; untrusted and undecided still go; the same calls on a contact's device are unchanged} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ::ot_events {}
        set refused [list [ot_refusal {$::_client omemo trust -jid $acc -device 777 -state trusted}] \
            [ot_refusal {$::_client omemo trust -jid $acc -device 777 -state trusted -blind 1}]]
        set untouched [list [$::_client omemo trustOf $acc 777] $::ot_events \
            [lmap e [$::_client.omemo.decisions decisionsSnapshot] { dict get $e jid }]]
        $::_client omemo trust -jid $acc -device 777 -state untrusted
        set declined [$::_client omemo trustOf $acc 777]
        $::_client omemo trust -jid $acc -device 777 -state undecided
        set back [$::_client omemo trustOf $acc 777]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        $::_client omemo trust -jid $ROMEO -device 5151 -state trusted -blind 1
        list $refused $untouched $declined $back [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1]
    } -result {{{{OMEMO OWN_VERIFY} OWN_VERIFY 1} {{OMEMO OWN_VERIFY} OWN_VERIFY 1}} {undecided {} {}} untrusted undecided {trusted 1} {trusted 0}}

test omemo-trustsync-the-host-cannot-accept-an-own-device-new-key {accept_identity of a device of our own whose key changed is refused with OWN_VERIFY and the device keeps its pin and its trust, the new key still claimed; a contact's device accepted the same way starts over undecided under its new key} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        set pin [$::_client omemo Fingerprint $acc 777]
        set renewed [::drafts_h::other $acc 777]
        $::_client omemo FetchBundle $acc 777 legacy [list apply {args {}}]
        ::drafts_h::settle $acc
        update
        set refused [ot_refusal {$::_client omemo accept_identity -jid $acc -device 777}]
        set claimed ""
        foreach r [$::_client omemo trust_list -jid $acc] {
            if {[dict get $r device] == 777} { set claimed [dict get $r new_fingerprint] }
        }
        set own [list [$::_client omemo trustOf $acc 777] [expr {[$::_client omemo Fingerprint $acc 777] eq $pin}] \
            [expr {$claimed eq [[dict get $renewed h] fingerprint]}]]
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        set h2 [ot_romeo 4242 b]
        ot_fetch 4242
        $::_client omemo accept_identity -jid $ROMEO -device 4242
        list $refused $own [lindex [ot_row 4242] 0] [expr {[lindex [ot_row 4242] 2] eq [$h2 fingerprint]}]
    } -result {{{OMEMO OWN_VERIFY} OWN_VERIFY 1} {trusted 1 1} undecided 1}

test omemo-trustsync-own-device-new-key-accepted-elsewhere-starts-over-undecided {an own device whose changed key another own device (one that counts) accepted starts over undecided under that key here, not trusted (round one of 1.4.0 left it trusted blind): it is trusted again only through a comparison} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        $::_client omemo SetTrust -jid $acc -device 888 -state trusted
        set renewed [::drafts_h::other $acc 888]
        $::_client omemo FetchBundle $acc 888 legacy [list apply {args {}}]
        ::drafts_h::settle $acc
        update
        set fp [[dict get $renewed h] fingerprint]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $acc 888 $fp accepted $ts]]]
        set hd [$::_client omemo handle]
        list [$::_client omemo trustOf $acc 888] [expr {[$::_client omemo Fingerprint $acc 888] eq $fp}] \
            [::tacky_pte_seal::OwnDeviceVerified $hd $acc 888]
    } -result {undecided 1 0}

test omemo-trustsync-a-synced-blind-trust-of-an-own-device-is-not-applied {a `blind` from another own device for a device of our own (as a device before this change could write) is not applied: the device stays undecided; one for a contact's device still is; a later synced verification (`trusted`) of the own device applies} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        set third [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set fp [[dict get $third h] fingerprint]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $acc 888 $fp blind $ts] \
            [list $ROMEO 4242 [$h1 fingerprint] blind $ts]]]
        set blind [list [$::_client omemo trustOf $acc 888] [lrange [ot_row 4242] 0 1] \
            [ot_logged "*888: trusted blind on another device of ours, not applied*"]]
        set ts2 [expr {$ts + 1000000}]
        ot_event [ot_from_other $other $ts2 [list [list $acc 888 $fp trusted $ts2]]]
        set hd [$::_client omemo handle]
        list $blind [$::_client omemo trustOf $acc 888] [::tacky_pte_seal::OwnDeviceVerified $hd $acc 888]
    } -result {{undecided {trusted 0} 1} trusted 1}

test omemo-trustsync-decision-for-another-key-is-ignored {a decision another own device made for a key this device does not hold for that device changes nothing here} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set impostor [omemo_peer $ROMEO 4242]
        set ::ot_peers(4242,x) $impostor
        ot_fetch 4242
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$impostor fingerprint] trusted $ts]]]
        list [lrange [ot_row 4242] 0 1] $::ot_events
    } -result {{undecided 0} {}}

test omemo-trustsync-decision-waits-for-the-key {a decision for a device whose key this device has not seen waits, and applies once the device's bundle brings that key} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts]]]
        set waiting [ot_row 4242]
        ot_fetch 4242
        list $waiting [lrange [ot_row 4242] 0 1]
    } -result {{} {untrusted 0}}

test omemo-trustsync-accepted-key-is-accepted-here {a new key another own device accepted is accepted here when this device sees the device claim it, and not when it claims another} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h3 [ot_romeo 6161]
        ot_fetch 4242; ot_fetch 6161
        # The strict case: blind trust no longer decides, so a change waits;
        # our other device is trusted, so what it signs is read.
        $::_client omemo set_blind_trust -value 0
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        set h2 [ot_romeo 4242 b]
        set h4 [ot_romeo 6161 b]
        set h5 [omemo_peer $ROMEO 6161]
        set ::ot_peers(6161,c) $h5
        ot_fetch 4242; ot_fetch 6161
        set changed [list [lindex [ot_row 4242] 0] [expr {[lindex [ot_row 4242] 3] eq [$h2 fingerprint]}]]
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list \
            [list $ROMEO 4242 [$h2 fingerprint] accepted $ts] \
            [list $ROMEO 6161 [$h5 fingerprint] accepted $ts]]]
        list $changed [lindex [ot_row 4242] 0] [expr {[lindex [ot_row 4242] 2] eq [$h2 fingerprint]}] \
            [lindex [ot_row 4242] 3] [lindex [ot_row 6161] 0] \
            [expr {[lindex [ot_row 6161] 3] eq [$h4 fingerprint]}]
    } -result {{compromised 1} undecided 1 {} compromised 1}

test omemo-trustsync-a-changed-key-is-not-trusted-by-a-word-about-the-old-one {a device whose key changed stays compromised here, whatever another own device says of the key it had: only an accepted new key ends it} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo set_blind_trust -value 0
        $::_client omemo SetTrust -jid $acc -device 777 -state trusted
        ot_romeo 4242 b
        ot_fetch 4242
        set r [list [lindex [ot_row 4242] 0]]
        set ts [clock microseconds]
        foreach state {trusted untrusted blind} {
            ot_event [ot_from_other $other [incr ts] [list [list $ROMEO 4242 [$h1 fingerprint] $state $ts]]]
            lappend r [lindex [ot_row 4242] 0]
        }
        set r
    } -result {compromised compromised compromised compromised}

test omemo-trustsync-verified-is-of-one-key-and-never-blind {a verification counts for the key the user compared alone, not for one accepted after it; and a row trusted blind does not vouch for others even where the mark of its key is still kept} \
    {*}$ot_env -body {
        ::drafts_h::other $acc 777
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set fp1 [$h1 fingerprint]
        $::_client omemo SetTrust -jid $ROMEO -device 4242 -state trusted
        set r [list [$::_client omemo Verified $ROMEO 4242 $fp1] [$::_client.omemo.trustsending AtmAuthenticated $ROMEO 4242]]
        set row [$::_client omemo Row $ROMEO 4242]
        $::_client omemo PutRow $ROMEO 4242 [dict replace $row blind 1]
        lappend r [$::_client.omemo.trustsending AtmAuthenticated $ROMEO 4242]
        $::_client omemo PutRow $ROMEO 4242 $row
        set h2 [ot_romeo 4242 b]
        lappend r [$::_client omemo Verified $ROMEO 4242 [$h2 fingerprint]]
    } -result {1 1 0 0}

test omemo-trustsync-unsigned-unsealed-or-foreign-list-is-refused {a bucket in clear, a sealed one without a signature, or one published by another account is refused with a fixed reason and changes nothing} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [clock microseconds]
        set e [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts]]
        lassign [ot_from_other $other $ts $e] bid item xml
        ::drafts_h::event $::_client $acc $NODE_V $bid [::tacky::core::xml::parse $xml]
        ot_event [list $bid [::drafts_h::unsigned $item] $xml]
        ot_event [ot_from_other $other [incr ts] $e mallory@evil.example]
        list [lrange [ot_row 4242] 0 1] \
            [ot_logged "sync: bucket $bid was refused: not sealed"] \
            [ot_logged "sync: bucket $bid was refused: not signed"] \
            [ot_logged "sync: bucket $bid was refused: published by another account"]
    } -result {{undecided 0} 1 1 1}

test omemo-trustsync-older-list-or-entry-is-ignored {an entry no newer than the decision kept here for its device changes nothing: another device's older one replayed, or one older than a decision taken here since} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ts [expr {[clock microseconds] + 10000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        # A replay of an older one.
        ot_event [ot_from_other $other [expr {$ts - 5}] [list [list $ROMEO 4242 [$h1 fingerprint] untrusted [expr {$ts - 5}]]]]
        set replay [lindex [ot_row 4242] 0]
        # The user decides here, after seeing that: the decision is stamped
        # past it, so another device's decision stamped before it leaves the
        # user's.
        $::_client omemo trust -jid $ROMEO -device 5151 -state untrusted
        ot_event [ot_from_other $other 0 [list \
            [list $ROMEO 5151 [$h2 fingerprint] trusted [expr {$ts - 1}]]]]
        list $replay [lindex [ot_row 5151] 0]
    } -result {trusted untrusted}

test omemo-trustsync-merged-list-goes-up-when-the-node-is-behind {a decision taken here while offline goes up at the next read, beside what another device put on the node meanwhile, which applies here} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        $::_client bus publish <Disconnect>
        $::_client omemo trust -jid $ROMEO -device 5151 -state untrusted
        set ts [expr {[clock microseconds] + 10000000}]
        ot_put_store $other [ot_from_other $other $ts \
            [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        $::_client conn fire_ready 0
        ot_settle
        list [lindex [ot_row 4242] 0] [lmap e [ot_opened $other] {
            if {[lindex $e 0] ne $ROMEO} continue
            list [lindex $e 1] [lindex $e 3]
        }]
    } -result {trusted {{4242 trusted} {5151 untrusted}}}

test omemo-trustsync-decision-about-this-device-is-carried-not-applied {what another own device decided about this one is kept, never applied here, and told to nobody} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        ot_settle
        set me [dict get [::drafts_h::self $::_client] dev]
        set myFp [$::_client omemo Fingerprint $acc $me]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $acc $me $myFp untrusted $ts]]]
        ot_settle
        set kept [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e device] != $me} continue
            dict get $e state
        }]
        list $kept [dict get [set [$::_client.omemo.decisions info vars Decisions]] [list $acc $me] done] $::ot_events
    } -result {untrusted 1 {}}

# -- the start's pull of <NewDevice> -------------------------------------------

# The devices told as <NewDevice> since the last call, romeo's only.
proc ot_asked {} {
    set out [lsort -integer [lmap e $::ot_asked { lindex $e 1 }]]
    set ::ot_asked {}
    return $out
}

# Two of romeo's devices known here and waiting (blind trust off), our
# other device 777 verified; the session then goes, and the verified tier
# on the server holds 777's decision trusting 4242, stamped $ts. The
# handles of 4242 and 5151.
proc ot_away {ts} {
    set other [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $other
    ::drafts_h::up $::_client $::acc laptop
    ot_verify_other
    $::_client omemo set_blind_trust -value 0
    set h1 [ot_romeo 4242]
    set h2 [ot_romeo 5151]
    ot_fetch 4242; ot_fetch 5151
    ::drafts_h::settle $::acc
    $::_client bus publish <Disconnect>
    $::_client conn fire_state waiting
    ot_put_store $other [ot_from_other $other $ts \
        [list [list $::ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
    set ::ot_asked {}
    tacky listen omemo <NewDevice> -jid $::ROMEO {apply {{ev} {
        lappend ::ot_asked [list [dict get $ev -jid] [dict get $ev -device]]
    }}}
    list $h1 $h2
}

test omemo-trustsync-start-pull-waits-for-the-trust-list {a pull of <NewDevice> at a start's connected, before the trust list is read, is told once the read is in: a device our other device verified meanwhile is not told, and is trusted here; one still waiting is} \
    {*}$ot_env -body {
        ot_away [expr {[clock microseconds] + 1000000}]
        set held [tacky listen conn <State> -state connected {apply {{ev} {
            $::_client omemo pull -event <NewDevice>
        }}}]
        $::_client conn fire_ready 0
        tacky unlisten $held
        set before [ot_asked]
        ot_settle
        list $before [ot_asked] [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1]
    } -result {{} 5151 {trusted 1} {undecided 0}}

test omemo-trustsync-start-pull-held-at-most-the-bound {a pull held for a read of the trust list that never answers is told after PULL_HOLD_MS, everything still waiting} \
    {*}$ot_env -body {
        set saved $::xmpp::client::omemo::PULL_HOLD_MS
        set ::xmpp::client::omemo::PULL_HOLD_MS 50
        ot_away [expr {[clock microseconds] + 1000000}]
        $::_client conn fire_ready 0
        $::_client omemo pull -event <NewDevice> -jid $ROMEO
        set before [ot_asked]
        after 200 {set ::ot_tick 1}; vwait ::ot_tick
        set ::xmpp::client::omemo::PULL_HOLD_MS $saved
        list $before [ot_asked]
    } -result {{} {4242 5151}}

test omemo-trustsync-pull-with-no-session-coming-is-told-at-once {a pull while no session is up or coming up, or once this session's read is in, or on a resumed stream, is told at once} \
    {*}$ot_env -body {
        ot_away [expr {[clock microseconds] + 1000000}]
        $::_client omemo pull -event <NewDevice>
        set down [ot_asked]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        update
        ot_asked
        $::_client omemo pull -event <NewDevice>
        set read [ot_asked]
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 1
        $::_client omemo pull -event <NewDevice>
        list $down $read [ot_asked]
    } -result {{4242 5151} 5151 5151}

test omemo-trustsync-decision-in-before-the-key-is-not-asked {a device whose key lands after our other device's decision about it came in is put in force at once and never told as <NewDevice>} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        $::_client omemo set_blind_trust -value 0
        set h1 [ot_romeo 4242]
        set ::ot_asked {}
        tacky listen omemo <NewDevice> -jid $::ROMEO {apply {{ev} {
            lappend ::ot_asked [list [dict get $ev -jid] [dict get $ev -device]]
        }}}
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        list [ot_asked] [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1]
    } -result {5151 {trusted 1} {undecided 0}}

# -- what the list keeps (2026-11-06: ~220 entries, 47 KB a read) -------------

# The decisions kept here: {jid device state} each, sorted.
proc ot_kept {} {
    lsort [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
        list [dict get $e jid] [dict get $e device] [dict get $e state]
    }]
}

# A decision as another device's sync would have left it here.
proc ot_put {jid dev state ts} {
    $::_client omemo PutDecision $jid $dev [dict create fp [string repeat ab 32] state $state ts $ts done 1]
}

test omemo-trustsync-unlisted-device-decision-dropped-unless-by-hand {once a contact's lists are all known and one changed, an accepted key of a device on none of them goes, while what the user verified, refused or took back stays; the node holds no entry of it, and another device's no newer entry does not bring it back} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach d {4242 5151 6161 7171} { set h($d) [ot_romeo $d]; ot_fetch $d }
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        $::_client omemo trust -jid $ROMEO -device 5151 -state untrusted
        ot_put $ROMEO 6161 accepted [clock microseconds]
        $::_client omemo trust -jid $ROMEO -device 7171 -state undecided
        ::drafts_h::settle $acc
        set gone [dict get [lindex [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e device] != 6161} continue; set e
        }] 0] ts]
        # One list known, the other not: nothing judged yet.
        $::_client omemo ApplyDevicelist $ROMEO legacy {7171}
        set half [llength [ot_kept]]
        $::_client omemo ApplyDevicelist $ROMEO v2 {}
        set kept [ot_kept]
        ot_settle
        set up [lsort [lmap e [ot_opened $other] { if {[lindex $e 0] ne $ROMEO} continue; list [lindex $e 1] [lindex $e 3] }]]
        # Another device's entry carrying the dropped one, no newer.
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 6161 [$h(6161) fingerprint] accepted $gone]]]
        ::drafts_h::settle $acc
        set after [lsearch -all -inline -index 1 [ot_kept] 6161]
        # Offline, no list known: the stone alone keeps it out; a newer
        # decision about the device is taken.
        $::_client bus publish <Disconnect>
        ot_event [ot_from_other $other [incr ts 1000000] [list [list $ROMEO 6161 [$h(6161) fingerprint] accepted $gone]]]
        lappend after [lsearch -all -inline -index 1 [ot_kept] 6161]
        ot_event [ot_from_other $other [incr ts 1000000] [list [list $ROMEO 6161 [$h(6161) fingerprint] untrusted $ts]]]
        lappend after [lsearch -all -inline -index 1 [ot_kept] 6161]
        list $half $kept $up $after
    } -result [list 5 [lsort [list [list $acc 777 trusted] [list $ROMEO 4242 trusted] \
        [list $ROMEO 5151 untrusted] [list $ROMEO 7171 undecided]]] \
        {{4242 trusted} {5151 untrusted} {7171 undecided}} [list {} [list [list $ROMEO 6161 untrusted]]]]

# Until 1.2.0 an undecided decision (a verification taken back) was dropped
# with the device off its owner's lists; an own device offline across the
# compaction still held the older `trusted`, found it missing from the node
# and put it back, and a new verified-signer device adopted it (the review
# of 2026-11-07, M9).
test omemo-trustsync-a-take-back-survives-compaction {a verification taken back (undecided) is kept when the device leaves its owner's lists, stays on the node, and another own device's older `trusted` for the device, published after the compaction, is not taken back in} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach d {4242 6161} { set h($d) [ot_romeo $d]; ot_fetch $d }
        $::_client omemo trust -jid $ROMEO -device 6161 -state trusted
        ::drafts_h::settle $acc
        set trustedTs [dict get [lindex [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e device] != 6161} continue; set e
        }] 0] ts]
        $::_client omemo trust -jid $ROMEO -device 6161 -state undecided
        ::drafts_h::settle $acc
        $::_client omemo ApplyDevicelist $ROMEO legacy {4242}
        $::_client omemo ApplyDevicelist $ROMEO v2 {}
        ot_settle
        set kept [lsearch -all -inline -index 1 [ot_kept] 6161]
        set up [lsort [lmap e [ot_opened $other] { if {[lindex $e 0] ne $ROMEO} continue; list [lindex $e 1] [lindex $e 3] }]]
        # The offline device's list, published after ours: its `trusted`
        # is the one taken back, older than what is kept here.
        ot_event [ot_from_other $other [expr {[clock microseconds] + 1000000}] \
            [list [list $ROMEO 6161 [$h(6161) fingerprint] trusted $trustedTs]]]
        ot_settle
        list $kept $up [lsearch -all -inline -index 1 [ot_kept] 6161] [lindex [ot_row 6161] 0]
    } -result [list [list [list $ROMEO 6161 undecided]] {{6161 undecided}} [list [list $ROMEO 6161 undecided]] undecided]

test omemo-trustsync-compaction-once-for-strangers {at the first connect of this version, with a roster stored, what may go of the decisions about JIDs that are no peer (their accepted keys) goes, while verified, refused and taken-back ones stay, once, the mark set; with no roster stored it waits} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set ts [clock microseconds]
        ot_put $ROMEO 11 undecided $ts
        ot_put juliet@capulet.lit 21 undecided $ts
        ot_put juliet@capulet.lit 22 accepted $ts
        ot_put juliet@capulet.lit 23 trusted $ts
        ot_put nurse@capulet.lit 31 untrusted $ts
        # No roster stored: put off.
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set waited [list [llength [ot_kept]] [$::_client setting get -key omemo.trust_compacted]]
        $::_client roster StoreItem [j item -jid $ROMEO -subscription both]
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set once [ot_kept]
        set mark [string is entier -strict [$::_client setting get -key omemo.trust_compacted]]
        # Once: a later one stays.
        ot_put juliet@capulet.lit 24 undecided [clock microseconds]
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list $waited $once $mark [llength [lsearch -all -inline -index 0 [ot_kept] juliet@capulet.lit]]
    } -result [list {5 {}} [lsort [list [list $ROMEO 11 undecided] [list juliet@capulet.lit 21 undecided] \
        [list juliet@capulet.lit 23 trusted] [list nurse@capulet.lit 31 untrusted]]] 1 3]

test omemo-trustsync-compaction-bench {a synthetic 200-device history of one contact (every 10th verified, every 20th refused, the rest taken back or accepted) with 10 devices left on the lists keeps the hand-made decisions, the take-backs and the listed ones} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set ts [clock microseconds]
        for {set d 1} {$d <= 200} {incr d} {
            set state [expr {$d % 10 == 0 ? "trusted" : $d % 20 == 5 ? "untrusted" : $d % 2 ? "undecided" : "accepted"}]
            ot_put $ROMEO $d $state [incr ts]
        }
        set before [llength [ot_kept]]
        set t0 [clock microseconds]
        $::_client omemo ApplyDevicelist $ROMEO legacy {191 192 193 194 195 196 197 198 199 200}
        $::_client omemo ApplyDevicelist $ROMEO v2 {}
        set us [expr {[clock microseconds] - $t0}]
        set after [llength [ot_kept]]
        puts "bench: omemo-trust compaction, 200-device history: $before entries before, $after after ($us us)"
        list $before $after
    } -result {200 124}

# -- a verification taken back while the key stays accepted (interop C42) ----

# Romeo's devices on the node as device $o opens it: {id state blind}
# each, blind 1 for an entry with "blind":true, "" when it has none.
proc ot_opened_blind {o} {
    set out {}
    foreach e [ot_node_entries $o] {
        if {[lindex $e 0] ne $::ROMEO} continue
        set v [::tacky::core::json::parse [lindex $e 2]]
        lappend out [list [lindex $e 1] [dict get $v state] [expr {[dict getdef $v blind ""] eq "true" ? 1 : ""}]]
    }
    return $out
}

# The node's items, to tell whether anything went up.
proc ot_stored {} { ot_node_items }

test omemo-trustsync-verified-accepted-verified-publishes-each-step {a key verified, then trusted blind ("Accepted"), then verified again goes up at each step: the blind step as undecided with blind='1' (the verification taken back, the key still accepted), the last as trusted again; a blind trust of a key never verified goes up as `blind` (interop C42)} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set out {}
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        lappend out [ot_opened_blind $other]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted -blind 1
        ot_settle
        lappend out [ot_opened_blind $other] [lrange [ot_row 4242] 0 1]
        # The same again: nothing changed, nothing goes up.
        set before [ot_stored]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted -blind 1
        ot_settle
        lappend out [expr {[ot_stored] eq $before}]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        lappend out [ot_opened_blind $other] [lrange [ot_row 4242] 0 1]
        # A device trusted blind at once, never verified: nothing to take
        # back, the blind trust itself goes up.
        $::_client omemo trust -jid $ROMEO -device 5151 -state trusted -blind 1
        ot_settle
        lappend out [lsort [ot_opened_blind $other]]
    } -result {{{4242 trusted {}}} {{4242 undecided 1}} {trusted 0} 1 {{4242 trusted {}}} {trusted 1} {{4242 trusted {}} {5151 blind {}}}}

test omemo-trustsync-decision-dedup-follows-the-row {a decision the same as the one kept still goes up when the device's row moved since without one (a row trusted blind under a kept `trusted`, as 1.2.4 left a verification taken back): trusting it blind again takes the verification back on the node, verifying it again puts a fresh `trusted` up} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        set ts1 [dict get [lindex [$::_client.omemo.decisions decisionsSnapshot] 0] ts]
        # What 1.2.4 left: the row trusted blind, the decision still trusted.
        set row [$::_client omemo Row $ROMEO 4242]
        $::_client omemo PutRow $ROMEO 4242 [dict replace $row blind 1]
        $::_client omemo NoteVerified $ROMEO 4242 blind
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted -blind 1
        ot_settle
        set a [ot_opened_blind $other]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        set ts3 [dict get [lindex [$::_client.omemo.decisions decisionsSnapshot] 0] ts]
        # The same row moved again behind the decision's back: untrusted.
        $::_client omemo PutRow $ROMEO 4242 [dict replace [$::_client omemo Row $ROMEO 4242] trust untrusted]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        set ts4 [dict get [lindex [$::_client.omemo.decisions decisionsSnapshot] 0] ts]
        set e [[ot_tier] own_get [ot_key $ROMEO 4242]]
        list $a [ot_opened_blind $other] [expr {$ts3 > $ts1}] [expr {$ts4 > $ts3}] \
            [expr {[dict get $e ts] == $ts4}] [dict get $e del]
    } -result {{{4242 undecided 1}} {{4242 trusted {}}} 1 1 1 0}

test omemo-trustsync-verification-taken-back-elsewhere-keeps-the-key-accepted {another own device's undecided with blind='1' for the key held here: a device verified here stays trusted but no longer verified (blind trust for the contact back on), one undecided here stays undecided and one refused here becomes undecided, as a plain take-back would, never trusted; a later trusted verifies it again} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set h3 [ot_romeo 6161]
        set h4 [ot_romeo 7171]
        ot_fetch 4242; ot_fetch 5151; ot_fetch 6161; ot_fetch 7171
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts] \
            [list $ROMEO 6161 [$h3 fingerprint] untrusted $ts]]]
        set verified [lrange [ot_row 4242] 0 1]
        set usable [$::_client omemo Usable $ROMEO 7171 [$::_client omemo AnyVerified $ROMEO]]
        set ::ot_events {}
        set ts2 [expr {$ts + 1000000}]
        ot_event [ot_from_other $other $ts2 [list \
            [list $ROMEO 4242 [$h1 fingerprint] undecided $ts2 1] \
            [list $ROMEO 5151 [$h2 fingerprint] undecided $ts2 1] \
            [list $ROMEO 6161 [$h3 fingerprint] undecided $ts2 1]]]
        set rows [list [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] [lrange [ot_row 6161] 0 1]]
        set usable2 [$::_client omemo Usable $ROMEO 7171 [$::_client omemo AnyVerified $ROMEO]]
        set events $::ot_events
        set ts3 [expr {$ts2 + 1000000}]
        ot_event [ot_from_other $other $ts3 [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts3]]]
        list $verified $usable $rows $usable2 $events [lrange [ot_row 4242] 0 1]
    } -result [list {trusted 1} 0 {{trusted 0} {undecided 0} {undecided 0}} 1 \
        [list [list $ROMEO 6161 undecided]] {trusted 1}]

test omemo-trustsync-blind-attribute-only-on-undecided {"blind":true on any state but undecided is left out (the entry read as its state alone), and an undecided blind entry is kept here with its attribute} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set h3 [ot_romeo 7171]
        ot_fetch 4242; ot_fetch 5151; ot_fetch 7171
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts 1] \
            [list $ROMEO 5151 [$h2 fingerprint] undecided $ts 1]]]
        $::_client omemo trust -jid $ROMEO -device 7171 -state untrusted
        ot_settle
        list [lrange [ot_row 4242] 0 1] [lsort [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e jid] ne $ROMEO} continue
            list [dict get $e device] [dict get $e state] [dict getdef $e blind ""]
        }]] [lsort [ot_opened_blind $other]]
    } -result {{trusted 1} {{4242 trusted {}} {5151 undecided 1} {7171 untrusted {}}} {{7171 untrusted {}}}}

test omemo-trustsync-anothers-entry-in-our-bucket-is-carried-as-it-came {an entry of another own device that shares a bucket with one of ours goes up with it as that device wrote it, under its name, its stamp and its value, "blind":true on a trusted one too; decided here is its state alone} \
    {*}$ot_env -body {
        ::drafts_h::drawBeside [ot_key $ROMEO 4242]
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts 1]]]
        ot_settle
        set bid [::tacky_sync::BidOf tacky [ot_key $ROMEO 4242]]
        set item [::drafts_srv item $acc $NODE_V $bid]
        set xml [::xmpp::client::pte_seal::open [list $NODE_V $bid] [::drafts_h::stamp $item] \
            [::drafts_h::inner $item] [dict get $other dev] [dict get $other priv]]
        set own [$::_client omemo device_id]
        list [lsort [lmap e [xsearch [::tacky::core::xml::parse $xml] e] {
            set k [xsearch $e -get @k]
            if {$k ni [list privacy-device/$own [ot_key $ROMEO 4242]]} continue
            list [string map [list $own OWN] $k] [string map [list $own OWN] [xsearch $e -get @dev]] \
                [expr {[xsearch $e -get @ts] eq $ts}] [string match {*"blind":true*} [xsearch $e -get body]]
        }]] [lrange [ot_row 4242] 0 1] [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e jid] ne $ROMEO} continue
            list [dict get $e state] [dict getdef $e blind ""]
        }]
    } -result [list [list [list [ot_key $ROMEO 4242] 777 1 1] {privacy-device/OWN OWN 0 0}] {trusted 1} {{trusted {}}}]

# -- a blind trust synced as `blind` ----------------------------------------
#
# The new-device prompt's "trust blind" (omemo trust -blind 1) on one device
# of ours makes the device trusted blind, never verified, on the others; a
# reader of 1.3.10 or older leaves the entry out (TRUST_STATES).

test omemo-trustsync-blind-trust-from-another-device-trusts-blind-here {another own device's `blind` for the key pinned here makes an undecided device trusted, not verified, and is told; blind trust for the contact's other devices stays on (no verification), and nothing is said about the key elsewhere} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        $::_client omemo set_blind_trust -value 0
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] blind $ts]]]
        list [lrange [ot_row 4242] 0 1] [$::_client omemo AnyVerified $ROMEO] \
            [$::_client omemo Verified $ROMEO 4242 [$h1 fingerprint]] $::ot_events \
            [lrange [ot_row 5151] 0 1] [ot_logged "*4242: trusted blind on another device of ours, here too"]
    } -result [list {trusted 0} 0 0 [list [list $ROMEO 4242 trusted]] {undecided 0} 1]

test omemo-trustsync-blind-trust-never-downgrades-a-verification {a newer `blind` from another own device leaves a device verified here verified (whether by a synced trusted or by hand), and one trusted blind here as it is, with nothing told; an undecided with blind='1' still takes the verification back} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set h3 [ot_romeo 6161]
        ot_fetch 4242; ot_fetch 5151; ot_fetch 6161
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        $::_client omemo trust -jid $ROMEO -device 5151 -state trusted
        $::_client omemo trust -jid $ROMEO -device 6161 -state trusted -blind 1
        set ::ot_events {}
        set ts2 [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts2 [list \
            [list $ROMEO 4242 [$h1 fingerprint] blind $ts2] \
            [list $ROMEO 5151 [$h2 fingerprint] blind $ts2] \
            [list $ROMEO 6161 [$h3 fingerprint] blind $ts2]]]
        set kept [list [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] [lrange [ot_row 6161] 0 1] \
            [$::_client omemo AnyVerified $ROMEO] $::ot_events]
        set ts3 [expr {$ts2 + 1000000}]
        ot_event [ot_from_other $other $ts3 [list [list $ROMEO 4242 [$h1 fingerprint] undecided $ts3 1]]]
        list $kept [lrange [ot_row 4242] 0 1]
    } -result {{{trusted 1} {trusted 1} {trusted 0} 1 {}} {trusted 0}}

test omemo-trustsync-blind-trust-and-untrusted-newest-wins {between a blind trust and a refusal the newer stamp wins: a newer `blind` lifts a device refused here to trusted blind, a newer `untrusted` refuses it again, and an older `blind` in a later list leaves the refusal made here since} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state untrusted
        set out [list [lrange [ot_row 4242] 0 1]]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] blind $ts]]]
        lappend out [lrange [ot_row 4242] 0 1]
        set ts2 [expr {$ts + 1000000}]
        ot_event [ot_from_other $other $ts2 [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts2]]]
        lappend out [lrange [ot_row 4242] 0 1]
        # The user trusts it blind here (stamped past what came); another
        # device's refusal stamped before that leaves it, then the user
        # refuses it here and an older `blind` leaves the refusal.
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted -blind 1
        ot_event [ot_from_other $other 0 [list \
            [list $ROMEO 4242 [$h1 fingerprint] untrusted [expr {$ts2 + 1}]]]]
        lappend out [lrange [ot_row 4242] 0 1]
        $::_client omemo trust -jid $ROMEO -device 4242 -state untrusted
        set b [dict get [lindex [$::_client.omemo.decisions decisionsSnapshot] end] ts]
        ot_event [ot_from_other $other 0 [list \
            [list $ROMEO 4242 [$h1 fingerprint] blind [expr {$b - 1}]]]]
        lappend out [lrange [ot_row 4242] 0 1]
    } -result {{untrusted 0} {trusted 0} {untrusted 0} {trusted 0} {untrusted 0}}

test omemo-trustsync-blind-trust-from-an-unverified-own-device-is-ignored {a `blind` in a list signed by an own device the user has not verified (one blind trust alone takes) changes nothing} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] blind $ts]]]
        list [lrange [ot_row 4242] 0 1] $::ot_events [$::_client.omemo.decisions decisionsSnapshot]
    } -result {{undecided 0} {} {}}

test omemo-trustsync-blind-trust-waits-for-the-pin {a `blind` for a device whose key this device has not pinned waits, and makes it trusted blind once its bundle brings that key, never told as <NewDevice>; one for another key changes nothing} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        $::_client omemo set_blind_trust -value 0
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        set impostor [omemo_peer $ROMEO 5151]
        set ::ot_peers(5151,x) $impostor
        set ::ot_asked {}
        tacky listen omemo <NewDevice> -jid $::ROMEO {apply {{ev} {
            lappend ::ot_asked [list [dict get $ev -jid] [dict get $ev -device]]
        }}}
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] blind $ts] \
            [list $ROMEO 5151 [$impostor fingerprint] blind $ts]]]
        set waiting [ot_row 4242]
        ot_fetch 4242; ot_fetch 5151
        list $waiting [ot_asked] [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1]
    } -result {{} 5151 {trusted 0} {undecided 0}}

test omemo-trustsync-blind-trust-policy-alone-is-not-published {what the blind-trust setting takes on its own (a new device it encrypts to, a changed key it takes) is not a decision and goes nowhere; the user's blind trust does} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set usable [$::_client omemo Usable $ROMEO 4242 [$::_client omemo AnyVerified $ROMEO]]
        # A new key for 4242, taken under blind trust.
        set h1b [ot_romeo 4242 b]
        ot_fetch 4242
        ot_settle
        set taken [expr {[lindex [ot_row 4242] 2] eq [$h1b fingerprint]}]
        set none [list [ot_opened $other] [$::_client.omemo.decisions decisionsSnapshot]]
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted -blind 1
        ot_settle
        list $usable $taken $none [ot_opened_blind $other]
    } -result {1 1 {{} {}} {{4242 blind {}}}}

test omemo-trustsync-blind-entry-and-older-readers {a state this version does not know is left out, as a reader of 1.3.10 or older leaves out `blind` (never a verification: a `trusted` with blind='1' would be one there); and a `blind` survives compaction as a decision by hand} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ts [clock microseconds]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] frobbed $ts]]]
        set unknown [list [lrange [ot_row 4242] 0 1] [lmap e [$::_client.omemo.decisions decisionsSnapshot] {
            if {[dict get $e jid] ne $ROMEO} continue
            set e
        }]]
        set dropped [$::_client.omemo.decisions DecisionDroppable $ROMEO 5151 \
            [dict create fp [$h2 fingerprint] state blind ts 1 done 1]]
        list $unknown $dropped
    } -result {{{undecided 0} {}} 0}

test omemo-trustsync-blind-trust-is-no-floor-for-a-trust-message {a trust message older than a `blind` kept for its key still verifies it (a verification may follow a blind trust), while an older distrust gives way to the blind trust} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set fp [$h1 fingerprint]
        set ts [clock microseconds]
        $::_client omemo PutDecision $ROMEO 4242 [dict create fp $fp state blind ts $ts done 1]
        set older [list [expr {$ts - 10000000}] 1]
        list [$::_client.omemo.trustsending AtmInOrder $ROMEO 4242 $fp trusted $older] \
            [$::_client.omemo.trustsending AtmInOrder $ROMEO 4242 $fp untrusted $older]
    } -result {1 0}
# -- the store: per device, a full store, compaction as tombstones ------------

test omemo-trustsync-two-devices-deciding-about-different-devices-both-keep-theirs {a decision taken here and another device's decision about another device, taken at the same time, are both kept, each device's entry its writer's: the old list's whole publish would have taken turns} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        set ts [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] ts] + 1}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 5151 [$h2 fingerprint] untrusted $ts]]]
        ot_settle
        set mine [dict get [::drafts_h::self $::_client] dev]
        list [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] \
            [lsearch -all -inline -index 0 [lmap e [ot_opened $other] { list [lindex $e 1] [lindex $e 3] }] 4242] \
            [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] dev] == $mine}] \
            [dict get [[ot_tier] own_get [ot_key $ROMEO 5151]] dev]
    } -result {{trusted 1} {untrusted 0} {{4242 trusted}} 1 777}

test omemo-trustsync-a-full-store-leaves-the-decision-in-force {a decision the store cannot take (TACKY SYNC FULL) is in force here all the same, and said} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set bid [::tacky_sync::BidOf tacky [ot_key $ROMEO 4242]]
        set i 0
        foreach size {16000 1000 100 10 1} {
            while 1 {
                while {[::tacky_sync::BidOf tacky filler/$i] ne $bid} { incr i }
                if {[catch {[ot_tier] own_set filler/$i [string repeat z $size]}]} break
                incr i
            }
        }
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        list [lrange [ot_row 4242] 0 1] [[ot_tier] own_get [ot_key $ROMEO 4242]] \
            [llength [$::_client.omemo.decisions decisionsSnapshot]] \
            [ot_logged "OMEMO: the trust decision about $ROMEO/4242 stays on this device, not synced: *"]
    } -result {{trusted 1} {} 1 1}

test omemo-trustsync-compaction-is-a-tombstone-and-another-device-s-drops-an-accepted-key-only {an accepted key compacted here leaves a tombstone just past its decision in the store; another device's newer tombstone drops an accepted key here too (its stone kept), never a decision by hand nor one newer here} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach d {4242 5151 6161 7171} { set h($d) [ot_romeo $d]; ot_fetch $d }
        foreach d {6161 7171 5151} { $::_client omemo RecordDecision $ROMEO $d accepted }
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        set at6161 [dict get [[ot_tier] own_get [ot_key $ROMEO 6161]] ts]
        $::_client omemo ApplyDevicelist $ROMEO legacy {4242 5151 7171}
        $::_client omemo ApplyDevicelist $ROMEO v2 {}
        ot_settle
        set e [[ot_tier] own_get [ot_key $ROMEO 6161]]
        set here [list [dict get $e del] [expr {[dict get $e ts] == $at6161 + 1}] \
            [expr {6161 in [lmap e [ot_opened $other] { lindex $e 1 }]}]]
        # Another device compacted 7171 and 4242 (newer), and 5151 older
        # than the decision here.
        set t5151 [dict get [[ot_tier] own_get [ot_key $ROMEO 5151]] ts]
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 7171 x x $ts "" 1] \
            [list $ROMEO 4242 x x $ts "" 1]]]
        ot_event [ot_from_other $other 0 [list [list $ROMEO 5151 x x [expr {$t5151 - 1}] "" 1]]]
        list $here [lsort -integer [lmap e [ot_kept] { lindex $e 1 }]] [lindex [ot_row 7171] 0]
    } -result {{1 1 0} {777 4242 5151} undecided}

# -- the move of 1.3.10's list ---------------------------------------------------

# This device as one that has not moved its decisions yet: the old list
# declared again (what a 1.3.10 install upgraded to this version has at
# its start), held before ($held 1) or not.
proc ot_not_moved {held} {
    $::_client setting set -key sync_moved:omemo-trust -value ""
    set [$::_client.omemo.migrate info vars HeldBefore] [dict create omemo-trust $held]
    $::_client.omemo.migrate DeclareOld omemo-trust
}

proc ot_features {} {
    $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    xsearch [lindex [$::_client conn get_written] end] query feature -gather @var
}

test omemo-trustsync-the-old-node-is-read-once-under-its-old-rules {a device not moved reads the old node once at the tier's first read, under the old signer rule (a list by an own device not trusted is not applied); the decisions land in the store at their own stamps, and nothing goes up to the old node, caps carry no +notify for it, and a later session does not read it} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ts [expr {[clock microseconds] - 60000000}]
        set e1 [expr {$ts - 100}]
        set e2 [expr {$ts - 50}]
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $ts [list \
            [list $ROMEO 4242 [$h1 fingerprint] trusted $e1] [list $ROMEO 5151 [$h2 fingerprint] untrusted $e2]]]
        ot_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set untrusted [list [ot_old_reads] [lindex [ot_row 4242] 0] [$::_client sync moved omemo-trust]]
        ot_verify_other
        ot_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set mine [dict get [::drafts_h::self $::_client] dev]
        set read [list [ot_old_reads] [lrange [ot_row 4242] 0 1] [lindex [ot_row 5151] 0] \
            [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] ts] == $e1}] \
            [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 5151]] ts] == $e2}] \
            [expr {[dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] dev] == $mine}] \
            [$::_client sync moved omemo-trust] [$::_client sync was_moved verified omemo-trust]]
        $::_client omemo trust -jid $ROMEO -device 5151 -state trusted
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        list $untrusted $read [ot_old_reads] \
            [llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $NS_OT]] \
            [expr {"$NS_OT+notify" in [ot_features]}]
    } -result {{1 undecided 1} {1 {trusted 1} untrusted 1 1 1 1 1} 0 0 0}

# The device's mark, the store's moved/omemo-trust, the stale decision's
# entry, whether the old node is still there and whether a pull would wait.
proc ot_moved {} {
    list [$::_client sync moved omemo-trust] [$::_client sync was_moved verified omemo-trust] \
        [[ot_tier] own_get [ot_key $::ROMEO 5151]] [::drafts_srv has $::acc $::NS_OT] \
        [$::_client omemo TrustSettling]
}

test omemo-trustsync-a-failed-read-of-the-old-node-moves-nothing {a read of the old node that fails (refused, or failed with the stream mid-read) moves nothing: the stale decision here stays out of the store, nothing marked, no moved/omemo-trust, the node not deleted, and pulls are no longer held for it; the next session reads it again and its newer decision wins} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h2 [ot_romeo 5151]
        ot_fetch 5151
        ot_settle
        set t0 [expr {[clock microseconds] - 60000000}]
        # What 1.3.10 kept here: 5151 trusted at t0, refused since on another device.
        $::_client omemo PutDecision $ROMEO 5151 [dict create fp [$h2 fingerprint] state trusted ts $t0 done 1]
        $::_client omemo PutRow $ROMEO 5151 [dict replace [$::_client omemo Row $ROMEO 5151] trust trusted]
        $::_client setting set -key sync_old_deleted:omemo-trust -value ""
        [ot_tier] own_delete moved/omemo-trust
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other [expr {$t0 + 10}] \
            [list [list $ROMEO 5151 [$h2 fingerprint] untrusted [expr {$t0 + 10}]]]]
        ot_not_moved 1
        ::drafts_srv refuse_read $NS_OT internal-server-error
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set out [list [ot_old_reads] {*}[ot_moved]]
        ::drafts_srv accept $NS_OT
        ::drafts_srv mute $NS_OT
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        $::_client iq failAll "the stream is gone"
        ot_settle
        lappend out [ot_old_reads] {*}[ot_moved]
        ::drafts_srv unmute $NS_OT
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set e [[ot_tier] own_get [ot_key $ROMEO 5151]]
        lappend out [ot_old_reads] [$::_client sync moved omemo-trust] [::drafts_srv has $acc $NS_OT] \
            [lindex [ot_row 5151] 0] [dict get [::tacky::core::json::parse [dict get $e value]] state]
    } -result {1 0 0 {} 1 0 1 0 0 {} 1 0 1 1 0 untrusted untrusted}

test omemo-trustsync-the-move-keeps-the-newer-per-device {the move puts each decision held here at its own stamp: one the store holds newer for a device wins over the old list and over what is held here, one the store holds older is overwritten by the move} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        ot_settle
        set t0 [expr {[clock microseconds] - 60000000}]
        # What 1.3.10 kept here: 4242 refused at t0 (not on the store yet).
        $::_client omemo PutDecision $ROMEO 4242 [dict create fp [$h1 fingerprint] state untrusted ts $t0 done 1]
        $::_client omemo PutRow $ROMEO 4242 [dict replace [$::_client omemo Row $ROMEO 4242] trust untrusted]
        # The old node: 5151 refused at t0. The store (another device moved
        # already): 4242 trusted before t0, 5151 trusted after.
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $t0 [list [list $ROMEO 5151 [$h2 fingerprint] untrusted $t0]]]
        ot_put_store $other [ot_from_other $other 0 [list [list $ROMEO 4242 [$h1 fingerprint] trusted [expr {$t0 - 10}]] \
            [list $ROMEO 5151 [$h2 fingerprint] trusted [expr {$t0 + 10}]]]]
        ot_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set mine [dict get [::drafts_h::self $::_client] dev]
        set e4242 [[ot_tier] own_get [ot_key $ROMEO 4242]]
        list [ot_old_reads] [lindex [ot_row 4242] 0] [lindex [ot_row 5151] 0] \
            [dict get [::tacky::core::json::parse [dict get $e4242 value]] state] \
            [expr {[dict get $e4242 ts] == $t0 && [dict get $e4242 dev] == $mine}] \
            [dict get [[ot_tier] own_get [ot_key $ROMEO 5151]] dev]
    } -result {1 untrusted trusted untrusted 1 777}

test omemo-trustsync-a-fresh-device-on-a-moved-account-does-not-read-the-old-node {a device that held no decisions, whose tier holds moved/omemo-trust, moves without reading the old node: that node is stale} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        ot_settle
        set ts [clock microseconds]
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts]]]
        ot_not_moved 0
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        list [$::_client sync was_moved verified omemo-trust] [ot_old_reads] [lindex [ot_row 4242] 0] \
            [$::_client sync moved omemo-trust]
    } -result {1 0 undecided 1}

test omemo-trustsync-start-pull-waits-for-the-old-node-on-a-device-not-moved {on a device that has not moved its decisions, a pull of <NewDevice> at a start's connected is held through the tier's read and the old node's: a device our other device trusted in the old list is not told, and is trusted here} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        $::_client omemo set_blind_trust -value 0
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        ot_settle
        $::_client bus publish <Disconnect>
        $::_client conn fire_state waiting
        set ts [expr {[clock microseconds] + 1000000}]
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        ot_not_moved 1
        set ::ot_asked {}
        tacky listen omemo <NewDevice> -jid $::ROMEO {apply {{ev} {
            lappend ::ot_asked [list [dict get $ev -jid] [dict get $ev -device]]
        }}}
        set held [tacky listen conn <State> -state connected {apply {{ev} {
            $::_client omemo pull -event <NewDevice>
        }}}]
        $::_client conn fire_ready 0
        tacky unlisten $held
        set before [ot_asked]
        ot_settle
        list $before [ot_asked] [lrange [ot_row 4242] 0 1] [$::_client sync moved omemo-trust]
    } -result {{} 5151 {trusted 1} 1}

# -- what 1.3.10 never recorded (after 1.4.0-beta1) ---------------------------

# A row of romeo's as 1.3.10 left it, and the decision kept about it.
proc ot_legacy_row {dev args} {
    $::_client omemo PutRow $::ROMEO $dev [dict replace [$::_client omemo Row $::ROMEO $dev] {*}$args]
}
proc ot_legacy_decision {h dev state ts} {
    $::_client omemo PutDecision $::ROMEO $dev [dict create fp [$h fingerprint] state $state ts $ts done 1]
}

# The store's entry about romeo's device: {state blind ts}, "" for none.
proc ot_entry {dev} {
    set e [[ot_tier] own_get [ot_key $::ROMEO $dev]]
    if {$e eq "" || [dict get $e del]} { return "" }
    set v [::tacky::core::json::parse [dict get $e value]]
    list [dict get $v state] [dict getdef $v blind ""] [dict get $e ts]
}

proc ot_usable {dev} { $::_client omemo Usable $::ROMEO $dev [$::_client omemo AnyVerified $::ROMEO] }

test omemo-trustsync-the-move-carries-blind-trusts-taken-before-1.4.0 {a contact's device trusted blind by hand on 1.3.10, which recorded nothing, goes into the store at the move as `blind` at stamp 1 (any decision by hand outranks it), or just past the refusal the tap followed; a verification moved to blind trust before 1.2.5 (a `trusted` kept under a blind row) goes as the verification taken back; a verified device goes as it was, and an own device trusted blind before 1.4.0 keeps the entry it had, never a `blind`} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach dev {4242 5151 6161 7171} { set h($dev) [ot_romeo $dev]; ot_fetch $dev }
        ot_settle
        set t0 [expr {[clock microseconds] - 60000000}]
        ot_legacy_decision $h(4242) 4242 trusted $t0
        ot_legacy_row 4242 trust trusted
        ot_legacy_row 5151 trust trusted blind 1
        ot_legacy_decision $h(6161) 6161 trusted $t0
        ot_legacy_row 6161 trust trusted blind 1
        ot_legacy_decision $h(7171) 7171 untrusted $t0
        ot_legacy_row 7171 trust trusted blind 1
        $::_client omemo PutRow $acc 777 [dict replace [$::_client omemo Row $acc 777] blind 1]
        $::_client omemo PutRow $acc 888 [dict replace [$::_client omemo Row $acc 777] blind 1]
        $::_client setting set -key omemo.trust_blind_carried -value ""
        $::_client setting set -key omemo.trust_moved_at -value ""
        ot_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        list [ot_entry 4242] [ot_entry 5151] [ot_entry 6161] [ot_entry 7171] \
            [expr {[lindex [ot_entry 4242] 2] == $t0}] [expr {[lindex [ot_entry 6161] 2] == $t0 + 1}] \
            [expr {[lindex [ot_entry 7171] 2] == $t0 + 1}] \
            [[ot_tier] own_get [ot_key $acc 888]] [$::_client sync moved omemo-trust] \
            [$::_client setting get -key omemo.trust_blind_carried] \
            [expr {[$::_client setting get -key omemo.trust_moved_at] > $t0}] \
            [lsort -unique [lmap e [ot_opened $other] { list [lindex $e 1] [lindex $e 3] }]]
    } -match glob -result {{trusted {} *} {blind {} 1} {undecided true *} {blind {} *} 1 1 1 {} 1 1 1 {{4242 trusted} {5151 blind} {6161 undecided} {7171 blind} {777 trusted}}}

test omemo-trustsync-a-device-moved-under-beta1-carries-its-blind-trusts-once {a device that moved its decisions under 1.4.0-beta1, which left the blind trusts taken before 1.4.0 behind, puts them into the store at its next settle of the verified tier, once: a row trusted blind without a decision later (none is made that way since 1.4.0) is not carried} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach dev {4242 5151 6161} { set h($dev) [ot_romeo $dev]; ot_fetch $dev }
        ot_settle
        set t0 [expr {[clock microseconds] - 60000000}]
        ot_legacy_decision $h(4242) 4242 trusted $t0
        ot_legacy_row 4242 trust trusted
        [ot_tier] own_set [ot_key $ROMEO 4242] [ot_json [$h(4242) fingerprint] trusted] $t0
        ot_legacy_row 5151 trust trusted blind 1
        $::_client setting set -key omemo.trust_blind_carried -value ""
        $::_client setting set -key omemo.trust_moved_at -value ""
        set moved [$::_client sync moved omemo-trust]
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        set first [list [ot_entry 5151] [$::_client setting get -key omemo.trust_blind_carried] \
            [expr {[$::_client setting get -key omemo.trust_moved_at] > $t0}]]
        ot_legacy_row 6161 trust trusted blind 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        list $moved $first [ot_entry 6161] \
            [lsort -unique [lmap e [ot_opened $other] { list [lindex $e 1] [lindex $e 3] }]]
    } -result {1 {{blind {} 1} 1 1} {} {{4242 trusted} {5151 blind} {777 trusted}}}

test omemo-trustsync-a-verification-from-before-the-move-keeps-the-devices-in-use {the upgrade's own case: another own device, trusted by a bare tap and so never read on 1.3.10, moves a verification of one of a contact's devices taken before this device moved; it applies here, and the contact's other devices this device encrypted to under the blind-trust setting stay in every send, trusted blind and told, instead of dropping out; nothing about them goes to the store, a device that shows up after waits for the user, and the move's carry leaves them out} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        ot_settle
        set at [$::_client setting get -key omemo.trust_moved_at]
        set old [expr {$at - 60000000}]
        set before [list [ot_usable 4242] [ot_usable 5151]]
        ot_event [ot_from_other $other $old [list [list $ROMEO 4242 [$h1 fingerprint] trusted $old]]]
        set h3 [ot_romeo 6161]
        ot_fetch 6161
        list $before [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] [ot_usable 5151] $::ot_events \
            [ot_entry 5151] [lindex [ot_row 6161] 0] [ot_usable 6161] [$::_client.omemo.migrate CarryBlind] \
            [ot_logged "*5151: stays trusted blind*"]
    } -result [list {1 1} {trusted 1} {trusted 0} 1 [list [list $ROMEO 5151 trusted] [list $ROMEO 4242 trusted]] \
        {} undecided 0 {} 1]

test omemo-trustsync-a-verification-since-the-move-ends-blind-trust-as-before {a verification another own device took after this device moved ends blind trust for the contact here as it always did (the devices left undecided drop out and wait for the user), and so does one from before the move that waited for its key: only a verification just in from before the move keeps the devices in use} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h2 [ot_romeo 5151]
        ot_fetch 5151
        ot_settle
        set at [$::_client setting get -key omemo.trust_moved_at]
        set old [expr {$at - 60000000}]
        # 4242 is not listed yet: its key comes after the decision about it.
        set h1 [omemo_peer $ROMEO 4242]
        set ::ot_peers(4242,a) $h1
        ot_event [ot_from_other $other $old [list [list $ROMEO 4242 [$h1 fingerprint] trusted $old]]]
        set waiting [list [ot_usable 5151]]
        ::drafts_srv put $ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy {5151 4242}]
        ::drafts_srv put $ROMEO [::xmpp::client::omemo::bundlesNode legacy 4242] current \
            [::xmpp::client::omemo::bundleToNode [$h1 bundle legacy]]
        ot_fetch 4242
        ot_settle
        lappend waiting [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] [ot_usable 5151]
        $::_client omemo trust -jid $ROMEO -device 4242 -state undecided
        set h3 [ot_romeo 6161]
        ot_fetch 6161
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 6161 [$h3 fingerprint] trusted $ts]]]
        list [expr {$at ne ""}] $waiting [lrange [ot_row 6161] 0 1] [lrange [ot_row 5151] 0 1] [ot_usable 5151] \
            [ot_usable 4242]
    } -result {1 {1 {trusted 1} {undecided 0} 0} {trusted 1} {undecided 0} 0 0}

test omemo-trustsync-the-old-list-s-verification-keeps-the-devices-in-use {a device not moved reads 1.3.10's list of an own device trusted by a bare tap, which it never read on 1.3.10: the verification applies, the contact's other devices in use under the setting stay trusted blind, a refusal in the list is a refusal, and the move puts nothing about the kept device into the store} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        foreach dev {4242 5151 6161} { set h($dev) [ot_romeo $dev]; ot_fetch $dev }
        ot_settle
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $ts [list \
            [list $ROMEO 4242 [$h(4242) fingerprint] trusted [expr {$ts - 100}]] \
            [list $ROMEO 6161 [$h(6161) fingerprint] untrusted [expr {$ts - 50}]]]]
        $::_client setting set -key omemo.trust_blind_carried -value ""
        $::_client setting set -key omemo.trust_moved_at -value ""
        ot_not_moved 1
        $::_client conn clear
        $::_client conn fire_ready 0
        ot_settle
        list [ot_old_reads] [lrange [ot_row 4242] 0 1] [lrange [ot_row 5151] 0 1] [ot_usable 5151] \
            [lindex [ot_row 6161] 0] [ot_usable 6161] [ot_entry 5151] [$::_client sync moved omemo-trust]
    } -result {1 {trusted 1} {trusted 0} 1 untrusted 0 {} 1}

# Issue 86 follow-up: a decision kept stamped far ahead heals by its
# direction, so in doubt a refusal stands.

test omemo-trustsync-a-far-trust-kept-yields-to-a-real-refusal {this device verified romeo's 4242 while its store's clock was shifted to the year 10000 (1.4.0-rc4); after the fix the decision kept and its store entry are healed to stamp 1, so the laptop's refusal of 4242 from the store, made a second ago, applies here} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        ot_settle
        set far 253402300800000000
        set m $::xmpp::client::omemo::DECISION_MODULE
        set k [list $ROMEO 4242]
        set accId [$::_client account_id]
        set store [$::_client store]
        set d [$store module_get_text $accId $m $k]
        set bid [::tacky_sync::BidOf tacky [ot_key $ROMEO 4242]]
        set b [encoding convertfrom utf-8 [$store module_get_text $accId sync.v b:$bid]]
        set ek "tacky\x00[ot_key $ROMEO 4242]"
        dict set b entries $ek ts $far
        $store commit [list [::tacky::core::storage::op_module_put_text $accId $m $k \
                [dict remove [dict replace $d ts $far] at]] \
            [::tacky::core::storage::op_module_put_text $accId sync.v b:$bid $b]]
        [ot_tier] OnDown
        [ot_tier] Load
        set [$::_client.omemo.decisions info vars DecisionsLoaded] 0
        set [$::_client omemo info vars SyncWatched] 0
        $::_client omemo SyncTier
        set before [lrange [ot_row 4242] 0 1]
        set lowered [dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] ts]
        set ts [expr {[clock microseconds] - 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts]]]
        ot_settle
        list $before $lowered [lindex [ot_row 4242] 0] \
            [dict get [[$::_client store] module_get_text [$::_client account_id] $m $k] state] \
            [string match {*"untrusted"*} [dict get [[ot_tier] own_get [ot_key $ROMEO 4242]] value]]
    } -result {{trusted 1} 1 untrusted untrusted 1}

test omemo-trustsync-a-far-refusal-kept-stands {a refusal of romeo's 4242 kept stamped in the year 10000 is healed to now: a trust from the laptop made a second ago does not undo it} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state untrusted
        ot_settle
        set m $::xmpp::client::omemo::DECISION_MODULE
        set k [list $ROMEO 4242]
        set d [[$::_client store] module_get_text [$::_client account_id] $m $k]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] $m $k \
            [dict remove [dict replace $d ts 253402300800000000] at]]]
        set [$::_client.omemo.decisions info vars DecisionsLoaded] 0
        set ts [expr {[clock microseconds] - 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        ot_settle
        lindex [ot_row 4242] 0
    } -result untrusted

test omemo-trustsync-a-far-old-list-stamp-kept-heals {1.3.10's trust list stamp kept in the year 10000 reads as 1, saved so, and the old node's real list of a minute ago is applied at the move} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [expr {[clock microseconds] - 60000000}]
        ::drafts_srv put $acc $NS_OT current [ot_old_list $other $ts [list \
            [list $ROMEO 4242 [$h1 fingerprint] trusted [expr {$ts - 100}]]]]
        $::_client setting set -key omemo.trust_sync_ts -value 253402300800000000
        set healed [$::_client omemo TrustSyncTs]
        ot_not_moved 1
        $::_client conn fire_ready 0
        ot_settle
        list $healed [lrange [ot_row 4242] 0 1]
    } -result {1 {trusted 1}}

# -- entries and rows no case held (2026-12-25) --------------------------------------

test omemo-trustsync-an-entry-that-is-no-decision-is-left-out {entries of the verified tier whose JID is unprepared or has a resource, whose device is no device id, whose fingerprint or state is none, or whose value is no object change nothing and are not kept} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set romeo [ot_romeo 4242]
        ot_fetch 4242
        set fp [$romeo fingerprint]
        set ts [clock microseconds]
        set good [ot_json $fp untrusted]
        foreach {key value} [list \
            omemo-trust/ROMEO@montague.lit/4242 $good \
            omemo-trust/romeo@montague.lit/garden/4242 $good \
            omemo-trust/romeo@montague.lit/0 $good \
            omemo-trust/romeo@montague.lit/x $good \
            omemo-trust/4242 $good \
            omemo-trust/romeo@montague.lit/4242 [ot_json zz untrusted] \
            omemo-trust/romeo@montague.lit/4242 [ot_json $fp compromised] \
            omemo-trust/romeo@montague.lit/4242 {[1,2} \
            omemo-trust/romeo@montague.lit/4242 {"x"}] {
            $::_client omemo TrustEntryChanged $key [dict create ts [incr ts] del 0 value $value] 1
        }
        set bad [list [lindex [ot_row 4242] 0] [llength [$::_client.omemo.decisions decisionsSnapshot]]]
        # One of our own writes is no news either; the same from another is.
        $::_client omemo TrustEntryChanged omemo-trust/$ROMEO/4242 [dict create ts [incr ts] del 0 value $good] 0
        lappend bad [lindex [ot_row 4242] 0]
        $::_client omemo TrustEntryChanged omemo-trust/$ROMEO/4242 [dict create ts [incr ts] del 0 value $good] 1
        lappend bad [lindex [ot_row 4242] 0]
    } -result {undecided 0 undecided untrusted}

test omemo-trustsync-the-old-list-s-bad-entries-are-left-out {1.3.10's list: a <device/> with an unprepared JID, no device id, no fingerprint, an unknown state or no stamp is left out, of two for one device the newer counts, and XML that is no such list is an error} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set romeo [ot_romeo 4242]
        ot_fetch 4242
        set fp [$romeo fingerprint]
        set xml [::tacky::core::xml::write [j decisions -ns $NS_OT {
            j device -jid Romeo@montague.lit -id 4242 -fp $fp -state trusted -ts 900
            j device -jid $ROMEO -id 0 -fp $fp -state trusted -ts 900
            j device -jid $ROMEO -id 4242 -fp zz -state trusted -ts 900
            j device -jid $ROMEO -id 4242 -fp $fp -state compromised -ts 900
            j device -jid $ROMEO -id 4242 -fp $fp -state trusted -ts 0
            j device -jid $ROMEO -id 4242 -fp $fp -state untrusted -ts 800
            j device -jid $ROMEO -id 4242 -fp $fp -state trusted -ts 700
        }]]
        $::_client.omemo.migrate ApplyDecisionsItem 1000 $xml $acc
        set bad [catch {$::_client.omemo.migrate ApplyDecisionsItem 1000 "<other xmlns='$NS_OT'/>" $acc}]
        list $bad [lindex [ot_row 4242] 0] \
            [lmap e [$::_client.omemo.decisions decisionsSnapshot] { list [dict get $e device] [dict get $e state] [dict get $e ts] }]
    } -result {1 untrusted {{4242 untrusted 800}}}

test omemo-trustsync-rows-kept-too-far-ahead-heal-by-their-direction {decisions and stones read back with a stamp past the store's bound: a grant is stamped 1, a refusal and a stone now; a grant only a little ahead keeps its stamp and counts as taken now; a row that is no decision is left out} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set st [$::_client store]; set aid [$::_client account_id]
        set now [clock microseconds]
        set far [expr {$now + 10 * $::tacky_sync::GC_SKEW_US}]
        set near [expr {$now + 60000000}]
        set fp [string repeat ab 32]
        set ops {}
        foreach {k d} [list \
            [list a@x.lit 1] [dict create fp $fp state trusted ts $far done 1] \
            [list a@x.lit 2] [dict create fp $fp state untrusted ts $far done 1] \
            [list a@x.lit 3] [dict create fp $fp state trusted ts $near done 1] \
            [list a@x.lit 4] {no dict} \
            [list gone b@x.lit 5] $far [list gone b@x.lit 6] 77 [list gone b@x.lit 7] x] {
            lappend ops [::tacky::core::storage::op_module_put_text $aid omemo_decision $k $d]
        }
        $st commit $ops
        set o [tacky_omemo ::ot_second -client $::_client]
        try {
            $o.decisions LoadDecisions
            set got {}
            foreach e [$o.decisions decisionsSnapshot] {
                if {[dict get $e jid] ne "a@x.lit"} continue
                set ts [dict get $e ts]
                lappend got [list [dict get $e device] [dict get $e state] \
                    [expr {$ts == 1 ? "one" : $ts == $near ? "kept" : abs($ts - $now) < 60000000 ? "now" : "far"}]]
            }
            # The stones: an entry no newer is not taken back in.
            foreach {dev ts} [list 5 [expr {$now - 60000000}] 6 77 6 78 5 [expr {$now + 60000000}]] {
                $o.decisions TakeDecision [dict create jid b@x.lit device $dev fingerprint $fp state trusted ts $ts]
                lappend got [llength [lsearch -all -inline [$o.decisions decisionsSnapshot] *b@x.lit*]]
            }
            set got
        } finally { $o destroy }
    } -result {{1 trusted one} {2 untrusted now} {3 trusted kept} 0 0 1 2}

test omemo-trustsync-an-accepted-key-held-already-is-no-change {an `accepted` for the key this device holds already is in force without touching the row, its trust and what it proved} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set romeo [ot_romeo 4242]
        ot_fetch 4242
        $::_client omemo trust -jid $ROMEO -device 4242 -state trusted
        set before [$::_client omemo Row $ROMEO 4242]
        $::_client.omemo.decisions TakeDecision [dict create jid $ROMEO device 4242 fingerprint [$romeo fingerprint] \
            state accepted ts [expr {[clock microseconds] + 1000000}]]
        list [expr {[$::_client omemo Row $ROMEO 4242] eq $before}] [lrange [ot_row 4242] 0 1]
    } -result {1 {trusted 1}}

test omemo-trustsync-the-old-chat-list-is-read-strictly {1.3.10's chat list: a ?join JID, one with an enabled that is no 0 or 1, an unknown mode and a JID named twice are left out, no mode is auto, and XML that is no such list is an error} \
    {*}$ot_env -body {
        ::drafts_h::up $::_client $acc laptop
        set ns $::xmpp::client::omemo::NS_CHATS
        set xml [::tacky::core::xml::write [j chats -ns $ns {
            j chat -jid lab@chat.lit?join -enabled 0
            j chat -jid a@x.lit -enabled maybe -mode modern
            j chat -jid b@x.lit -enabled 0 -mode plain
            j chat -jid c@x.lit -enabled 0
            j chat -jid c@x.lit -enabled 1 -mode modern
            j chat -jid d@x.lit -mode modern
        }]]
        $::_client.omemo.migrate ApplyChatsItem 5 $xml $acc
        list [catch {$::_client.omemo.migrate ApplyChatsItem 5 "<chats xmlns='other'/>" $acc}] \
            [lindex [$::_client.omemo.migrate chatsSnapshot] 1]
    } -result {1 {{jid c@x.lit enabled 0 mode auto} {jid d@x.lit enabled {} mode modern}}}

cleanupTests
