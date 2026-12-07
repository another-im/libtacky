# Tests for the OMEMO verification a device link carries (omemolink.tcl):
# the scanning device verifies the showing device when the key its server
# serves for that device id is the one the link vouched for, and publishes
# its claim (its id and key under an HMAC keyed by the link's one-time
# secret) on https://ns.another.im/omemo-link/0; the showing device verifies the
# claiming device when the MAC is one of its offers' and the key it pinned
# is the one claimed. A wrong MAC, a replay, an expired offer and a key
# that differs from the one vouched for verify nothing.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_OL https://ns.another.im/omemo-link/0

proc ol_log {record} { lappend ::ol_log [dict get $record -text] }

set ol_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::ol_log {}
    set ::ol_savedLogproc [jlog cget -logproc]
    set ::ol_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc ol_log -defaultlevel debug
    set ::ol_events {}
    foreach ev {<LinkVerified> <LinkVerifyFailed>} {
        tacky listen omemo $ev [list apply {{name ev} {
            lappend ::ol_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
} -extra-cleanup {
    jlog configure -logproc $::ol_savedLogproc -defaultlevel $::ol_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::ol_events ::ol_log ::ol_savedLogproc ::ol_savedLevel
}]

proc ol_logged {pattern} { llength [lsearch -all -glob $::ol_log $pattern] }

# Our own device $dev as trust_list has it: {trust verified}.
proc ol_row {dev} {
    foreach r [$::_client omemo trust_list -jid $::acc] {
        if {[dict get $r device] == $dev} {
            return [list [dict get $r trust] [dict getdef $r verified 0]]
        }
    }
    return ""
}

proc ol_mac {secret for dev fp} {
    binary encode base64 [::tacky_omemolink::Mac $secret $::acc $for $dev $fp]
}

# The claim device $dev (key $fp) makes for device $for under $secret.
proc ol_claim {secret for dev fp {mac ""}} {
    if {$mac eq ""} { set mac [ol_mac $secret $for $dev $fp] }
    j claim -ns $::NS_OL -device $dev -fp $fp -for $for -mac $mac
}

proc ol_event {dev payload} {
    ::drafts_h::event $::_client $::acc $::NS_OL $dev $payload
    ::drafts_h::settle $::acc
    update
}

# -- the scanning device --------------------------------------------------------

test omemo-link-scanned-verifies-the-showing-device-and-claims {the device a link made verifies the showing device once its key is the one the link vouched for, says so, and publishes its claim under the secret; the expectation goes} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 777]
        set secret [tacky::crypto::random 32]
        $::_client omemolink expect 777 [[dict get $other h] fingerprint] $secret
        ::drafts_h::up $::_client $acc phone
        set me [$::_client omemo device_id]
        set claim [::drafts_srv item $acc $NS_OL $me]
        list [ol_row 777] \
            [expr {$::ol_events eq [list [list <LinkVerified> -device 777 \
                -fingerprint [[dict get $other h] fingerprint] -role scanned]]}] \
            [xsearch $claim -get @for] [xsearch $claim -get @device] \
            [expr {[xsearch $claim -get @fp] eq [$::_client omemo own_fingerprint]}] \
            [expr {[xsearch $claim -get @mac] eq [ol_mac $secret 777 $me [$::_client omemo own_fingerprint]]}] \
            [$::_client omemolink Get expect]
    } -result {{trusted 1} 1 777 * 1 1 {}} -match glob

test omemo-link-scanned-another-key-verifies-nothing {a link vouching for another key than the one the server serves for that device verifies nothing, says key_mismatch, and claims nothing} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 777]
        set impostor [omemo_peer $acc 777]
        $::_client omemolink expect 777 [$impostor fingerprint] [tacky::crypto::random 32]
        ::drafts_h::up $::_client $acc phone
        set me [$::_client omemo device_id]
        set r [list [ol_row 777] $::ol_events [::drafts_srv item $acc $NS_OL $me] \
            [$::_client omemolink Get expect]]
        $impostor destroy
        set r
    } -result {{undecided 0} {{<LinkVerifyFailed> -device 777 -reason key_mismatch -role scanned}} {} {}}

test omemo-link-scanned-claim-is-kept-when-the-publish-fails {a claim the server refuses to store is published again at the next connection} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_srv refuse $NS_OL forbidden
        $::_client omemolink expect 777 [[dict get $other h] fingerprint] [tacky::crypto::random 32]
        ::drafts_h::up $::_client $acc phone
        set kept [expr {[$::_client omemolink Get expect] ne ""}]
        list $kept [ol_logged "omemolink: could not publish the device link claim: forbidden*"]
    } -result {1 1}

# -- the showing device ---------------------------------------------------------

test omemo-link-shown-verifies-the-claiming-device {a claim whose MAC one of this device's offers produces, naming the key pinned for that device, verifies it, says so, spends the offer and retracts the claim} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        set fp [[dict get $other h] fingerprint]
        ::drafts_srv put $acc $NS_OL 888 [ol_claim [dict get $offer secret] [dict get $offer device] 888 $fp]
        ol_event 888 [ol_claim [dict get $offer secret] [dict get $offer device] 888 $fp]
        list [expr {[dict get $offer device] == [$::_client omemo device_id]}] \
            [expr {[dict get $offer fingerprint] eq [$::_client omemo own_fingerprint]}] \
            [ol_row 888] \
            [expr {$::ol_events eq [list [list <LinkVerified> -device 888 -fingerprint $fp -role shown]]}] \
            [llength [$::_client omemolink Offers]] \
            [expr {[list $acc retract $NS_OL 888] in [::drafts_srv removals]}]
    } -result {1 1 {trusted 1} 1 0 1}

test omemo-link-shown-replay-verifies-nothing-more {the same claim again, its offer spent, is ignored and logged} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        set c [ol_claim [dict get $offer secret] [dict get $offer device] 888 [[dict get $other h] fingerprint]]
        ol_event 888 $c
        $::_client omemo trust -jid $acc -device 888 -state undecided
        ol_event 888 $c
        list [ol_row 888] [llength $::ol_events] \
            [ol_logged "omemolink: a device link claim for device 888 was ignored*"]
    } -result {{undecided 0} 1 1}

test omemo-link-shown-wrong-mac-verifies-nothing {a claim whose MAC no offer produces (another secret, or altered) is ignored, logged, and the offer kept} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        set fp [[dict get $other h] fingerprint]
        ol_event 888 [ol_claim [tacky::crypto::random 32] [dict get $offer device] 888 $fp]
        set mac [ol_mac [dict get $offer secret] [dict get $offer device] 999 $fp]
        ol_event 888 [ol_claim [dict get $offer secret] [dict get $offer device] 888 $fp $mac]
        list [ol_row 888] $::ol_events [llength [$::_client omemolink Offers]] \
            [ol_logged "omemolink: a device link claim for device 888 was ignored*"]
    } -result {{undecided 0} {} 1 2}

test omemo-link-shown-another-key-verifies-nothing {a claim with a good MAC naming another key than the one pinned for the device verifies nothing and says key_mismatch} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        set impostor [omemo_peer $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        ol_event 888 [ol_claim [dict get $offer secret] [dict get $offer device] 888 [$impostor fingerprint]]
        $impostor destroy
        list [ol_row 888] $::ol_events [llength [$::_client omemolink Offers]]
    } -result {{undecided 0} {{<LinkVerifyFailed> -device 888 -reason key_mismatch -role shown}} 0}

test omemo-link-shown-claim-for-another-device-is-not-ours {a claim for another device of ours is left alone: nothing verified, nothing logged, the offer kept} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        ol_event 888 [ol_claim [dict get $offer secret] 4321 888 [[dict get $other h] fingerprint]]
        list [ol_row 888] $::ol_events [llength [$::_client omemolink Offers]] [ol_logged "omemolink:*"]
    } -result {{undecided 0} {} 1 0}

test omemo-link-shown-expired-offer-verifies-nothing {an offer older than a day is dropped and verifies nothing} \
    {*}$ol_env -body {
        set other [::drafts_h::other $acc 888]
        ::drafts_h::up $::_client $acc laptop
        set offer [$::_client omemolink offer]
        set key [lindex [[$::_client store] module_prefix [$::_client account_id] omemo_link offer/] 0]
        $::_client omemolink Put $key [dict create secret [binary encode base64 [dict get $offer secret]] \
            created [expr {[clock microseconds] - 86401000000}]]
        ol_event 888 [ol_claim [dict get $offer secret] [dict get $offer device] 888 [[dict get $other h] fingerprint]]
        list [ol_row 888] $::ol_events [llength [$::_client omemolink Offers]]
    } -result {{undecided 0} {} 0}

test omemo-link-shown-offer-is-kept-in-the-store {an offer is kept in the account's store, at most eight at a time, the oldest going first} \
    {*}$ol_env -body {
        ::drafts_h::up $::_client $acc laptop
        set first [$::_client omemolink offer]
        for {set i 0} {$i < 8} {incr i} { $::_client omemolink offer }
        set kept [lmap o [$::_client omemolink Offers] { dict get $o secret }]
        list [llength [[$::_client store] module_prefix [$::_client account_id] omemo_link offer/]] \
            [expr {[dict get $first secret] in $kept}]
    } -result {16 0}

test omemo-link-no-identity-no-offer {without an OMEMO identity there is nothing to offer} \
    {*}$ol_env -body {
        $::_client omemolink offer
    } -result {}

