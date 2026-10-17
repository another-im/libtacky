# Tests for the sync of the user's OMEMO trust decisions (omemo trust /
# accept_identity, pte_seal.tcl): each decision published to the
# account's private node urn:tacky:omemo-trust:0, sealed and signed as a
# draft is, bound to the key's fingerprint, never a blind trust; a decision
# from another own device applied here when this device holds the same key
# (a verification ending blind trust, an accepted key accepted), waiting
# while it does not hold that key yet, ignored for another key; and
# unsigned, unsealed, foreign or older lists, or older entries, refused.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set ROMEO romeo@montague.lit
set NS_OT urn:tacky:omemo-trust:0

proc ot_log {record} { lappend ::ot_log [dict get $record -text] }

set ot_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::ot_log {}
    set ::ot_savedLogproc [jlog cget -logproc]
    set ::ot_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc ot_log -defaultlevel debug
    set ::ot_events {}
    tacky listen omemo <TrustChanged> {apply {{ev} {
        lappend ::ot_events [list [dict get $ev -jid] [dict get $ev -device] [dict get $ev -state]]
    }}}
    array set ::ot_peers {}
} -extra-cleanup {
    jlog configure -logproc $::ot_savedLogproc -defaultlevel $::ot_savedLevel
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

proc ot_stored {} { ::drafts_srv item $::acc $::NS_OT current }

# The stored list as device $o opens it: {jid id fp state} per device.
proc ot_opened {o} {
    set node [::tacky::core::xml::parse [::drafts_h::open $::NS_OT [ot_stored] $o]]
    lmap c [dict get $node children] {
        list [xsearch $c -get @jid] [xsearch $c -get @id] [xsearch $c -get @fp] [xsearch $c -get @state]
    }
}

# The <decisions/> another device $o publishes, stamped $ts, each of
# $entries {jid id fp state ts}.
proc ot_from_other {o ts entries {by ""}} {
    set xml [::tacky::core::xml::write [j decisions -ns $::NS_OT {
        foreach e $entries {
            lassign $e jid id fp state ets
            j device -jid $jid -id $id -fp $fp -state $state -ts $ets
        }
    }]]
    ::drafts_h::pteFromOther $::_client $o $::NS_OT current $ts $xml $by
}

proc ot_event {payload} {
    ::drafts_h::event $::_client $::acc $::NS_OT current $payload
    update
}

proc ot_logged {pattern} { llength [lsearch -all -glob $::ot_log $pattern] }

# The other own device, 777, verified here: a trust list is taken only from
# a device of ours the user verified (openSealed `verified`), never from one
# that blind trust alone would encrypt to.
proc ot_verify_other {} {
    $::_client omemo trust -jid $::acc -device 777 -state trusted
    set ::ot_events {}
}

# -- publishing ---------------------------------------------------------------

test omemo-trustsync-decision-is-published-bound-to-the-key {trusting a device after checking it, refusing one, or accepting a new key goes to the node sealed to this device and a trusted own device and signed, bound to the key's fingerprint, never in clear; a blind trust does not} \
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
        ::drafts_h::settle $acc
        set item [ot_stored]
        set me [::drafts_h::self $::_client]
        set onWire 0
        foreach st [$::_client conn get_written] {
            if {[string first [$h1 fingerprint] [::tacky::core::xml::write $st]] >= 0} { set onWire 1 }
        }
        list [dict get [::drafts_h::inner $item] ns] $onWire \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [expr {[ot_opened $other] eq [list [list $ROMEO 4242 [$h1 fingerprint] trusted] \
                [list $ROMEO 5151 [$h2 fingerprint] untrusted]]}]
    } -result {urn:tacky:sealed:1 0 1 1}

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

test omemo-trustsync-list-from-an-own-device-not-verified-is-ignored {a trust list signed by an own device that blind trust alone takes (one the server may have added to our list) is ignored, said at debug, and changes no trust and no stamp, even one making that device itself trusted; once the user verified that device, its next list applies} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set before [$::_client setting get -key omemo.trust_sync_ts]
        set ts [clock microseconds]
        set item [ot_from_other $other $ts [list \
            [list $ROMEO 4242 [$h1 fingerprint] trusted $ts] \
            [list $acc 777 [$::_client omemo Fingerprint $acc 777] trusted $ts]]]
        ot_event $item
        set ignored [list [lrange [ot_row 4242] 0 1] [$::_client omemo trustOf $acc 777] \
            [expr {[$::_client setting get -key omemo.trust_sync_ts] eq $before}] $::ot_events \
            [ot_logged "pte_seal: an OMEMO trust list on the server was ignored: signed by a device of ours the user has not verified"]]
        # Verifying it publishes a decision of ours, stamped past that list.
        ot_verify_other
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        list $ignored [lrange [ot_row 4242] 0 1]
    } -result {{{undecided 0} undecided 1 {} 1} {trusted 1}}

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
        $::_client omemo trust -jid $acc -device 777 -state trusted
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

test omemo-trustsync-unsigned-unsealed-or-foreign-list-is-refused {a list in clear, a sealed one without a signature, or one published by another account is refused with a fixed reason and changes nothing} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        ot_fetch 4242
        set ts [clock microseconds]
        set e [list [list $ROMEO 4242 [$h1 fingerprint] untrusted $ts]]
        ot_event [j decisions -ns $NS_OT { j device -jid $::ROMEO -id 4242 -fp [$::ot_peers(4242,a) fingerprint] -state untrusted -ts 1 }]
        ot_event [::drafts_h::unsigned [ot_from_other $other $ts $e]]
        ot_event [ot_from_other $other [incr ts] $e mallory@evil.example]
        list [lrange [ot_row 4242] 0 1] \
            [ot_logged "pte_seal: an OMEMO trust list on the server was refused: not sealed"] \
            [ot_logged "pte_seal: an OMEMO trust list on the server was refused: not signed"] \
            [ot_logged "pte_seal: an OMEMO trust list on the server was refused: published by another account"]
    } -result {{undecided 0} 1 1 1}

test omemo-trustsync-older-list-or-entry-is-ignored {a list stamped no newer than the last one applied changes nothing, nor an entry no newer than the decision kept here for its device} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        set h1 [ot_romeo 4242]
        set h2 [ot_romeo 5151]
        ot_fetch 4242; ot_fetch 5151
        set ts [expr {[clock microseconds] + 10000000}]
        ot_event [ot_from_other $other $ts [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        # A replay of an older list: refused whole.
        ot_event [ot_from_other $other [expr {$ts - 5}] [list [list $ROMEO 4242 [$h1 fingerprint] untrusted [expr {$ts - 5}]]]]
        set replay [lindex [ot_row 4242] 0]
        # The user decides here, after; a newer list carrying an older
        # decision for that device leaves the user's.
        $::_client omemo trust -jid $ROMEO -device 5151 -state untrusted
        set mine [$::_client setting get -key omemo.trust_sync_ts]
        ot_event [ot_from_other $other [expr {$mine + 1000}] [list \
            [list $ROMEO 5151 [$h2 fingerprint] trusted [expr {$ts - 1}]]]]
        list $replay [lindex [ot_row 5151] 0]
    } -result {trusted untrusted}

test omemo-trustsync-merged-list-goes-up-when-the-node-is-behind {a decision taken here while offline goes up at the next read, merged with what the node holds} \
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
        ::drafts_srv put $acc $NS_OT current [ot_from_other $other $ts \
            [list [list $ROMEO 4242 [$h1 fingerprint] trusted $ts]]]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        update
        list [lindex [ot_row 4242] 0] [lmap e [ot_opened $other] {
            if {[lindex $e 0] ne $ROMEO} continue
            list [lindex $e 1] [lindex $e 3]
        }]
    } -result {trusted {{4242 trusted} {5151 untrusted}}}

test omemo-trustsync-decision-about-this-device-is-carried-not-applied {what another own device decided about this one is kept and goes up with this device's list, never applied here, so once the lists hold the same decisions neither device puts its list up again (two devices that verified each other used to republish at every event of the other's)} \
    {*}$ot_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ot_verify_other
        ::drafts_h::settle $acc
        set me [dict get [::drafts_h::self $::_client] dev]
        set myFp [$::_client omemo Fingerprint $acc $me]
        set otherFp [$::_client omemo Fingerprint $acc 777]
        set mine [lindex [lmap e [$::_client omemo decisionsSnapshot] {
            if {[dict get $e device] != 777} continue
            dict get $e ts
        }] 0]
        # The other device's list as it was before: its decision about this
        # one alone. Ours goes up again with both.
        set ts [expr {[clock microseconds] + 1000000}]
        ot_event [ot_from_other $other $ts [list [list $acc $me $myFp trusted $ts]]]
        ::drafts_h::settle $acc
        set carried [lsort [lmap e [ot_opened $other] { list [lindex $e 1] [lindex $e 3] }]]
        # Its next list holds both: nothing goes up.
        set before [ot_stored]
        set ts2 [expr {$ts + 1000000}]
        ot_event [ot_from_other $other $ts2 [list [list $acc $me $myFp trusted $ts] \
            [list $acc 777 $otherFp trusted $mine]]]
        ::drafts_h::settle $acc
        list $carried [expr {$carried eq [lsort [list [list $me trusted] {777 trusted}]]}] \
            [expr {[ot_stored] eq $before}] $::ot_events
    } -match glob -result {* 1 1 {}}
