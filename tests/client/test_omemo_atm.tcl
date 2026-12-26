# XEP-0450 Automatic Trust Management over XEP-0434 trust messages, in the
# omemo module since 1.2.0 (omemo.tcl's ATM section): set_auto_trust and
# auto_trust, the Trust Message URI both ways (trust_uri, apply_trust_uri),
# the trust messages a decision by hand sends (sealed under OMEMO 2, read
# back by the peer), and the ones read: applied from an authenticated
# device, kept from one that is not until it is, a contact speaking for its
# own keys alone, a key no device holds yet applied when it comes, nothing
# with auto trust turned off (on by default since 1.4.0-rc2). Over omemo_harness.tcl, juliet the account, romeo
# the contact (omemo_test_peer devices, OMEMO 2 bundles).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::atm {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable NS_V2   urn:xmpp:omemo:2
    variable NS_TM   urn:xmpp:tm:1
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::atm::JULIET
    set ::R [omemo_peer $::test::atm::ROMEO 4242]
    set ::R2 [omemo_peer $::test::atm::ROMEO 5151]
    set ::J2 [omemo_peer $::test::atm::JBARE 999]
    set ::test::atm::seq 0
} -cleanup {
    foreach v {::R ::R2 ::R3 ::J2} { if {[info exists $v]} { catch {[set $v] destroy} } }
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::R2 ::R3 ::J2
}]

proc ::test::atm::settle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}

# Juliet up; romeo's two devices and her phone (999) on the server under
# OMEMO 2, their rows made here from their bundles.
proc ::test::atm::up {} {
    variable JBARE; variable ROMEO
    c ready
    settle
    set p v2
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p {4242 5151}]
    foreach {peer dev} [list $::R 4242 $::R2 5151] {
        srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $dev] $dev \
            [::xmpp::client::omemo::bundleToNode [$peer bundle $p]]
        c.omemo.bundling SetBundle $ROMEO $dev [$peer bundle $p]
    }
    set own [c omemo device_id]
    srv put $JBARE [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $own 999]]
    srv put $JBARE [::xmpp::client::omemo::bundlesNode $p 999] 999 \
        [::xmpp::client::omemo::bundleToNode [$::J2 bundle $p]]
    c.omemo.bundling SetBundle $JBARE 999 [$::J2 bundle $p]
    c omemo FetchDevicelist $JBARE $p [list apply {args {}}]
    c omemo FetchDevicelist $ROMEO $p [list apply {args {}}]
    settle
    foreach {peer dev} [list $::R 4242 $::R2 5151 $::J2 999] {
        set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode $p $own] $own]
        $peer set_device_list $JBARE $p [list $own]
        if {$peer ne $::J2} { $peer set_device_list $ROMEO $p [list $dev] }
        $peer set_bundle $JBARE $own [::xmpp::client::omemo::bundleFromNode $bundle $p]
    }
    catch {c omemo encrypt_content $ROMEO [list [j body -ns jabber:client -body warm]]}
    settle
    catch {c omemo encrypt_content $JBARE [list [j body -ns jabber:client -body warm]]}
    settle
}

proc ::test::atm::hex {peer} { binary encode hex [$peer identity v2] }

# A live message from $peer ($from, a full JID) whose envelope holds the
# trust message $tm and, when $body is not "", a body; its <time/> now, or
# $at (epoch microseconds) to the millisecond.
proc ::test::atm::sends {peer from tm {body ""} {at ""}} {
    variable JULIET; variable JBARE
    set content [list $tm]
    if {$body ne ""} { lappend content [j body -ns jabber:client -body $body] }
    set time [expr {$at eq "" ? [list -time 1] : [list -time ms -at $at]}]
    set env [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap $content \
        -to $JBARE -from [jid bare $from] {*}$time]]
    set r [$peer encrypt v2 [list $JBARE] $env]
    return [j message -from $from -to $JULIET -type chat -id a[incr ::test::atm::seq] {
        j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
        j store -ns urn:xmpp:hints
    }]
}

proc ::test::atm::tm {owners} { ::tacky::atm::message $owners }

proc ::test::atm::row {jid dev} {
    foreach r [c omemo trust_list -jid $jid] {
        if {[dict get $r device] == $dev} {
            return [list [dict get $r trust] [dict getdef $r verified 0]]
        }
    }
    return ""
}

proc ::test::atm::synced {} {
    lmap e [c events <TrustSynced>] { list [dict get $e -jid] [dict get $e -device_ids] }
}

# The trust messages juliet wrote, each {to {owner ..}} as the peer $reader
# of that JID reads it (each owner {jid trust-hex distrust-hex}).
proc ::test::atm::sent {readers} {
    variable JBARE
    set out {}
    foreach s [c written] {
        if {[dict get $s tag] ne "message"} continue
        set enc [lindex [xsearch $s encrypted -ns urn:xmpp:omemo:2] 0]
        if {$enc eq ""} continue
        set to [xsearch $s -get @to]
        if {![dict exists $readers $to]} continue
        set d [[dict get $readers $to] decrypt $JBARE [::xmpp::client::omemo::encFromNode $enc]]
        if {[dict get $d status] ne "ok"} continue
        set env [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $JBARE -to $to]
        foreach c [dict get $env content] {
            if {[dict get $c tag] ne "trust-message"} continue
            set p [::tacky::tm::parse $c]
            lappend out [list $to [llength [xsearch $s body]] [llength [xsearch $s store -ns urn:xmpp:hints]] \
                [lmap o [dict get $p owners] {
                    list [dict get $o jid] [lmap k [dict get $o trust] { binary encode hex $k }] \
                        [lmap k [dict get $o distrust] { binary encode hex $k }]
                }]]
        }
    }
    return $out
}

# -- the switch ----------------------------------------------------------------

test atm-auto-trust-is-on-until-turned-off {since 1.4.0-rc2 auto_trust answers 1 on a store that never set it (no row: a new account, or one from before that never touched the switch); set_auto_trust 0 turns it off, kept in the account's store as 0 so a start keeps it off, and 1 on again} \
    {*}$common -body {
        c ready
        ::test::atm::settle
        set none [[c store] module_get_text [c account_id] omemo_atm enabled]
        set a [c omemo auto_trust]
        c omemo set_auto_trust -enabled 0
        set row [[c store] module_get_text [c account_id] omemo_atm enabled]
        omemo_test_client create c2 -jid $::test::atm::JULIET -store [c store]
        set restarted [c2 omemo auto_trust]
        c2 destroy
        set b [c omemo auto_trust]
        c omemo set_auto_trust -enabled 1
        list $none $a $row $restarted $b [c omemo auto_trust]
    } -result {{} 1 0 0 0 1}

test atm-a-start-with-auto-trust-on-advertises-it {since 1.3.0: a module started on a store whose auto trust is on advertises urn:xmpp:tm:1 and urn:xmpp:atm:1 at once, a store that never set it too (on by default since 1.4.0-rc2); one turned off touches no feature of theirs} \
    {*}$common -body {
        c ready
        ::test::atm::settle
        set default [lsearch -all -inline -regexp [c features] {^urn:xmpp:(tm|atm):1$}]
        c omemo set_auto_trust -enabled 0
        omemo_test_client create c2 -jid $::test::atm::JULIET -store [c store]
        set off [lsearch -all -inline -regexp [c2 features] {^urn:xmpp:(tm|atm):1$}]
        c2 destroy
        c omemo set_auto_trust -enabled 1
        omemo_test_client create c2 -jid $::test::atm::JULIET -store [c store]
        set on [lsearch -all -inline -regexp [c2 features] {^urn:xmpp:(tm|atm):1$}]
        c2 destroy
        list $default $off $on
    } -result {{urn:xmpp:tm:1 urn:xmpp:atm:1} {} {urn:xmpp:tm:1 urn:xmpp:atm:1}}

# -- XEP-0434 §8: the URI --------------------------------------------------------

test atm-trust-uri-names-the-authenticated-and-distrusted-keys {trust_uri of romeo names his verified device's OMEMO 2 key as trust and his refused one's as distrust; of juliet herself, this device's key first; a JID with nothing decided is refused} \
    {*}$common -body {
        ::test::atm::up
        set none [catch {c omemo trust_uri -jid $::test::atm::ROMEO} e eo]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state untrusted
        set u [c omemo trust_uri -jid $::test::atm::ROMEO]
        set own [c omemo trust_uri]
        set ownHex [binary encode hex [dict get [c omemo OwnBundle v2] identity_key]]
        list $none [dict get $eo -errorcode] \
            [expr {$u eq "xmpp:romeo@montague.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=[::test::atm::hex $::R];distrust=[::test::atm::hex $::R2]"}] \
            [expr {$own eq "xmpp:juliet@capulet.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=$ownHex"}]
    } -result {1 {OMEMO NO_DEVICES} 1 1}

test atm-apply-trust-uri-is-the-users-decision {a scanned URI trusts (verified) and distrusts romeo's devices by their keys, answering the devices changed; again it changes nothing; a key no device holds yet is trusted when its device comes; a URI of another encryption or none at all is refused} \
    {*}$common -body {
        ::test::atm::up
        set ::R3 [omemo_peer $::test::atm::ROMEO 6161]
        set u "xmpp:romeo@montague.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=[::test::atm::hex $::R];trust=[::test::atm::hex $::R3];distrust=[::test::atm::hex $::R2]"
        set first [c omemo apply_trust_uri -uri $u]
        set again [c omemo apply_trust_uri -uri $u]
        set rows [list [::test::atm::row $::test::atm::ROMEO 4242] [::test::atm::row $::test::atm::ROMEO 5151]]
        c.omemo.bundling SetBundle $::test::atm::ROMEO 6161 [$::R3 bundle v2]
        lappend rows [::test::atm::row $::test::atm::ROMEO 6161]
        set bad1 [catch {c omemo apply_trust_uri -uri "xmpp:romeo@montague.lit?trust-message;encryption=eu.siacs.conversations.axolotl;trust=00"} m1 o1]
        set bad2 [catch {c omemo apply_trust_uri -uri "xmpp:romeo@montague.lit?roster"} m2 o2]
        list [lsort -integer $first] $again $rows [dict get $o1 -errorcode] [dict get $o2 -errorcode]
    } -result {{4242 5151} {} {{trusted 1} {untrusted 0} {trusted 1}} {OMEMO BAD_URI} {OMEMO BAD_URI}}

test atm-apply-trust-uri-trusts-an-own-device {a scanned URI of our own JID trusts our phone (a code compared on its screen), though the host's omemo trust refuses to trust it with OWN_VERIFY} \
    {*}$common -body {
        ::test::atm::up
        set refused [catch {c omemo trust -jid $::test::atm::JBARE -device 999 -state trusted} e eo]
        set before [::test::atm::row $::test::atm::JBARE 999]
        set first [c omemo apply_trust_uri -uri "xmpp:juliet@capulet.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=[::test::atm::hex $::J2]"]
        list $refused [dict get $eo -errorcode] $before $first [::test::atm::row $::test::atm::JBARE 999]
    } -result {1 {OMEMO OWN_VERIFY} {undecided 0} 999 {trusted 1}}

test atm-apply-trust-uri-leaves-a-declined-device-declined {a scanned URI that trusts a device the user declined leaves it untrusted (the user takes a refusal back, not a URI), its other keys applied; a device declined before its key came stays declined when that key comes after a URI trusted it} \
    {*}$common -body {
        ::test::atm::up
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state untrusted
        set ::R3 [omemo_peer $::test::atm::ROMEO 6161]
        srv put $::test::atm::ROMEO [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 {4242 5151 6161}]
        c omemo FetchDevicelist $::test::atm::ROMEO v2
        ::test::atm::settle
        c omemo trust -jid $::test::atm::ROMEO -device 6161 -state untrusted
        set changed [c omemo apply_trust_uri -uri "xmpp:romeo@montague.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=[::test::atm::hex $::R];trust=[::test::atm::hex $::R2];trust=[::test::atm::hex $::R3]"]
        c.omemo.bundling SetBundle $::test::atm::ROMEO 6161 [$::R3 bundle v2]
        list $changed [::test::atm::row $::test::atm::ROMEO 4242] [::test::atm::row $::test::atm::ROMEO 5151] \
            [::test::atm::row $::test::atm::ROMEO 6161]
    } -result {4242 {trusted 1} {untrusted 0} {untrusted 0}}

test atm-apply-trust-uri-keeps-a-bounded-number-of-unseen-keys {a URI naming more keys than ATM_MAX_BYKEY that no device holds keeps the newest ATM_MAX_BYKEY of them for later, as a trust message does} \
    {*}$common -body {
        ::test::atm::up
        set uri "xmpp:romeo@montague.lit?trust-message;encryption=urn:xmpp:omemo:2"
        set n 0
        while {$n < $::xmpp::client::omemo::ATM_MAX_BYKEY + 10} {
            set k [tacky::crypto::random 32]
            if {[catch {::xmpp::client::omemo::pinOf v2 $k}]} continue
            append uri ";trust=[binary encode hex $k]"
            incr n
        }
        c omemo apply_trust_uri -uri $uri
        dict size [c.omemo.trustsending AtmText bykey]
    } -result 256

# -- sending -----------------------------------------------------------------------

test atm-trusting-a-contact-tells-our-devices-and-the-contact {with auto trust on, verifying romeo's 4242 sends our phone his key and sends romeo our own authenticated keys (this device's, the phone's once verified), each a bodiless stored OMEMO 2 message; a blind trust sends nothing; with auto trust off nothing goes} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 0
        c clear
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        set off [::test::atm::sent [dict create $::test::atm::ROMEO $::R $::test::atm::JBARE $::J2]]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state undecided
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        c clear
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state trusted -blind 1
        set blind [::test::atm::sent [dict create $::test::atm::ROMEO $::R $::test::atm::JBARE $::J2]]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        set on [::test::atm::sent [dict create $::test::atm::ROMEO $::R $::test::atm::JBARE $::J2]]
        set ownHex [binary encode hex [dict get [c omemo OwnBundle v2] identity_key]]
        list $off $blind [expr {$on eq [list \
            [list $::test::atm::JBARE 0 1 [list [list $::test::atm::ROMEO [list [::test::atm::hex $::R]] {}]]] \
            [list $::test::atm::ROMEO 0 1 [list [list $::test::atm::JBARE [list $ownHex [::test::atm::hex $::J2]] {}]]]]}]
    } -result {{} {} 1}

test atm-verifying-our-device-tells-it-everything {verifying our phone with auto trust on sends our devices every key decided: our own, romeo's verified and refused ones; refusing a device sends the distrust to our devices alone} \
    {*}$common -body {
        ::test::atm::up
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state untrusted
        c omemo set_auto_trust -enabled 1
        c clear
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set all [::test::atm::sent [dict create $::test::atm::JBARE $::J2]]
        c clear
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state untrusted
        set dis [::test::atm::sent [dict create $::test::atm::JBARE $::J2 $::test::atm::ROMEO $::R]]
        set ownHex [binary encode hex [dict get [c omemo OwnBundle v2] identity_key]]
        list [expr {$all eq [list [list $::test::atm::JBARE 0 1 [list \
                [list $::test::atm::JBARE [list $ownHex [::test::atm::hex $::J2]] {}] \
                [list $::test::atm::ROMEO [list [::test::atm::hex $::R]] [list [::test::atm::hex $::R2]]]]]]}] \
             [expr {$dis eq [list [list $::test::atm::JBARE 0 1 [list [list $::test::atm::ROMEO {} [list [::test::atm::hex $::R]]]]]]}]
    } -result {1 1}

# The OMEMO 2 messages juliet wrote, each {to {rid ..}}: whom each was
# keyed for.
proc ::test::atm::keyed {} {
    set out {}
    foreach s [c written] {
        if {[dict get $s tag] ne "message"} continue
        set enc [lindex [xsearch $s encrypted -ns urn:xmpp:omemo:2] 0]
        if {$enc eq ""} continue
        lappend out [list [xsearch $s -get @to] [lsort -integer [xsearch $enc header keys key -gather @rid]]]
    }
    return $out
}

test atm-a-trust-message-is-keyed-for-authenticated-devices-alone {XEP-0450 4: verifying romeo's 4242 with auto trust on sends romeo a trust message keyed for 4242 alone, not for his blind-trusted 5151; our own phone, blind-trusted too, gets none, so no trust message goes to ourselves at all} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state trusted -blind 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted -blind 1
        c clear
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        ::test::atm::keyed
    } -result {{romeo@montague.lit 4242}}

# XEP-0450 §4.2.1.1, its Example 3: a newly authenticated device of our own
# is made known to every contact whose key we authenticated (interop#29
# B7-12).
test atm-verifying-our-device-tells-verified-contacts-its-key {verifying our phone with auto trust on sends romeo, whose 4242 we verified, a trust message with the phone's key alone, keyed for 4242 and our phone (authenticated devices alone); with only a blind-trusted device of romeo's nothing goes to him; a start sends nothing} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state trusted -blind 1
        c clear
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set blindOnly [::test::atm::sent [dict create $::test::atm::ROMEO $::R2]]
        c omemo trust -jid $::test::atm::JBARE -device 999 -state undecided
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c clear
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set toRomeo [::test::atm::sent [dict create $::test::atm::ROMEO $::R]]
        set keyed [lmap k [::test::atm::keyed] { if {[lindex $k 0] ne $::test::atm::ROMEO} continue; set k }]
        c clear
        c disconnect
        c ready
        ::test::atm::settle
        list $blindOnly \
            [expr {$toRomeo eq [list [list $::test::atm::ROMEO 0 1 \
                [list [list $::test::atm::JBARE [list [::test::atm::hex $::J2]] {}]]]]}] \
            $keyed [::test::atm::sent [dict create $::test::atm::ROMEO $::R]]
    } -result {{} 1 {{romeo@montague.lit {999 4242}}} {}}

# XEP-0450 §4.3.1, its Example 6: a refused device of our own is told to
# every contact whose key we authenticated, as its authentication is.
test atm-refusing-our-device-tells-verified-contacts {since 1.4.0-rc2: refusing our phone sends the distrust of its key to our own authenticated devices and to romeo, whose 4242 we verified, keyed for 4242 alone; a refused device of romeo's still goes to our devices alone} \
    {*}$common -body {
        ::test::atm::up
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c clear
        c omemo trust -jid $::test::atm::JBARE -device 999 -state untrusted
        set toRomeo [::test::atm::sent [dict create $::test::atm::ROMEO $::R]]
        set keyed [lmap k [::test::atm::keyed] { if {[lindex $k 0] ne $::test::atm::ROMEO} continue; set k }]
        c clear
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state untrusted
        list [expr {$toRomeo eq [list [list $::test::atm::ROMEO 0 1 \
                [list [list $::test::atm::JBARE {} [list [::test::atm::hex $::J2]]]]]]}] \
            $keyed [::test::atm::sent [dict create $::test::atm::ROMEO $::R]]
    } -result {1 {{romeo@montague.lit 4242}} {}}

# -- receiving ----------------------------------------------------------------------

test atm-our-verified-device-speaks-for-anyone {a trust message from our verified phone trusting romeo's 5151 and distrusting his 4242 is applied (5151 verified, 4242 refused), told as <TrustSynced>, and nothing reaches the chat} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        c clear
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO \
            trust [list [$::R2 identity v2]] distrust [list [$::R identity v2]]]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm]
        list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::row $::test::atm::ROMEO 4242] \
            [::test::atm::synced] [llength [c delivered]]
    } -result {{trusted 1} {untrusted 0} {{romeo@montague.lit {5151 4242}}} 0}

test atm-a-contact-speaks-for-its-own-keys-alone {from romeo's verified 4242: his 5151 is trusted, what it says of tybalt or of our phone is not read; a body beside it still reaches the chat} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c clear
        set tm [::test::atm::tm [list \
            [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}] \
            [dict create jid $::test::atm::JBARE trust [list [$::J2 identity v2]] distrust {}] \
            [dict create jid tybalt@capulet.lit trust [list [string repeat x 32]] distrust {}]]]
        c feed [::test::atm::sends $::R $::test::atm::ROMEO/garden $tm "and hello"]
        list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::row $::test::atm::JBARE 999] \
            [::test::atm::synced] [lmap s [c delivered] { xsearch $s body -get body }]
    } -result {{trusted 1} {undecided 0} {{romeo@montague.lit 5151}} {{and hello}}}

test atm-a-message-from-an-unverified-device-waits-for-it {a trust message from romeo's 4242 before the user verified it changes nothing; verifying 4242 applies it} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::R $::test::atm::ROMEO/garden $tm]
        set before [list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced]]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        list $before [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced]
    } -result {{{undecided 0} {}} {trusted 1} {{romeo@montague.lit 5151}}}

test atm-a-key-not-seen-yet-is-trusted-when-it-comes {a trust from our phone for a key of romeo's no device holds yet is applied when that device's bundle first comes} \
    {*}$common -body {
        ::test::atm::up
        set ::R3 [omemo_peer $::test::atm::ROMEO 6161]
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R3 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm]
        set before [::test::atm::row $::test::atm::ROMEO 6161]
        c.omemo.bundling SetBundle $::test::atm::ROMEO 6161 [$::R3 bundle v2]
        list $before [::test::atm::row $::test::atm::ROMEO 6161] [::test::atm::synced]
    } -result {{} {trusted 1} {{romeo@montague.lit 6161}}}

# XEP-0434 §4: a message carries exactly one <trust-message/>. One with two,
# even two the same, is refused whole (interop#29 B7-10).
test atm-two-trust-messages-in-one-envelope-apply-none {an envelope from our verified phone holding two trust messages, each trusting romeo's 5151, changes nothing and tells nothing; one alone is applied} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        c clear
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $tm $tm] \
            -to $::test::atm::JBARE -from $::test::atm::JBARE]]
        set r [$::J2 encrypt v2 [list $::test::atm::JBARE] $envb]
        c feed [j message -from $::test::atm::JBARE/phone -to $::test::atm::JULIET -type chat -id twice {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2
            j store -ns urn:xmpp:hints
        }]
        set two [list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced] \
            [catch {::tacky::tm::parse [j content { j #as-is $tm; j #as-is $tm }]} e o] \
            [dict get $o -errorcode]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm]
        list $two [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced]
    } -result {{{undecided 0} {} 1 {TACKY TM MALFORMED}} {trusted 1} {{romeo@montague.lit 5151}}}

# interop#34 B8-1: a trust message older than what the user decided since
# (our other device echoing a decision of ours before it heard the newer
# one, as a carbon or a copy held for its key) is not applied.
test atm-an-older-trust-message-never-undoes-a-newer-decision {after the user verifies romeo's 4242 and our phone, then refuses 4242, the phone's trust message for 4242 stamped 300 ms before the refusal changes nothing (4242 stays refused, nothing told); one stamped after it is applied} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set refused [clock microseconds]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state untrusted
        c clear
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm "" [expr {$refused - 300000}]]
        set older [list [::test::atm::row $::test::atm::ROMEO 4242] [::test::atm::synced] [llength [c events <TrustChanged>]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm "" [expr {$refused + 300000}]]
        list $older [::test::atm::row $::test::atm::ROMEO 4242] [::test::atm::synced]
    } -result {{{untrusted 0} {} 0} {trusted 1} {{romeo@montague.lit 4242}}}

test atm-trust-messages-apply-in-their-order {from our verified phone: a distrust of romeo's 5151 stamped now, then a trust of it stamped a second earlier (arriving later) is not applied; a held message is ordered by its own time when it is replayed} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set now [clock microseconds]
        set dis [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust {} distrust [list [$::R2 identity v2]]]]]
        set tru [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $dis "" $now]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tru "" [expr {$now - 1000000}]]
        set a [::test::atm::row $::test::atm::ROMEO 5151]
        # Romeo's 4242, not verified yet, says 5151 is trusted, stamped
        # before the distrust: held, and on verifying 4242 still older.
        set own [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::R $::test::atm::ROMEO/garden $own "" [expr {$now - 2000000}]]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        set b [::test::atm::row $::test::atm::ROMEO 5151]
        list $a $b
    } -result {{untrusted 0} {untrusted 0}}

test atm-a-trust-message-stamped-far-ahead-counts-as-now {a trust of romeo's 5151 from our verified phone stamped twelve hours ahead is applied as of now, so the phone's distrust a second later still applies} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        set now [clock microseconds]
        set tru [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        set dis [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust {} distrust [list [$::R2 identity v2]]]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tru "" [expr {$now + 12 * 3600 * 1000000}]]
        set a [::test::atm::row $::test::atm::ROMEO 5151]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $dis "" [expr {$now + 1000000}]]
        list $a [::test::atm::row $::test::atm::ROMEO 5151]
    } -result {{trusted 1} {untrusted 0}}

# Issue 86: a decision stamped ahead of now (the sync store's clock runs up
# to a day ahead of a device whose own is) counts from when it was taken
# here, so a trust message sent since still applies.
test atm-a-decision-synced-stamped-ahead-counts-from-its-taking {a verification of romeo's 5151 from another device of ours stamped twelve hours ahead is applied; romeo's verified 4242 distrusting 5151 a second later still applies} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        set now [clock microseconds]
        c omemo applyRemoteDecisions [list [dict create jid $::test::atm::ROMEO device 5151 \
            fingerprint [dict get [c omemo Row $::test::atm::ROMEO 5151] key] state trusted \
            ts [expr {$now + 12 * 3600 * 1000000}]]]
        ::test::atm::settle
        set a [::test::atm::row $::test::atm::ROMEO 5151]
        set dis [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust {} distrust [list [$::R2 identity v2]]]]]
        c feed [::test::atm::sends $::R $::test::atm::ROMEO/garden $dis "" [expr {$now + 1000000}]]
        list $a [::test::atm::row $::test::atm::ROMEO 5151]
    } -result {{trusted 1} {untrusted 0}}

test atm-a-decision-kept-from-a-clock-far-ahead-heals {a decision about romeo's 5151 kept stamped in the year 10000 (a store whose clock an entry moved there before 1.4.0 bounded it) is read back as stamped a day ahead at most and taken now: the user verifies 5151 again, and romeo's verified 4242 distrusting it a second later still applies} \
    {*}$common -body {
        set m $::xmpp::client::omemo::DECISION_MODULE
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] $m \
            [list $::test::atm::ROMEO 5151] \
            [dict create fp [::test::atm::hex $::R2] state trusted ts 253402300800000000 done 1]]]
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        c omemo trust -jid $::test::atm::ROMEO -device 5151 -state trusted
        set a [::test::atm::row $::test::atm::ROMEO 5151]
        set ts [dict get [[c store] module_get_text [c account_id] $m [list $::test::atm::ROMEO 5151]] ts]
        set now [clock microseconds]
        set dis [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust {} distrust [list [$::R2 identity v2]]]]]
        c feed [::test::atm::sends $::R $::test::atm::ROMEO/garden $dis "" [expr {$now + 1000000}]]
        list $a [expr {$ts <= $now + 86400 * 1000000 + 60 * 1000000}] [::test::atm::row $::test::atm::ROMEO 5151]
    } -result {{trusted 1} 1 {untrusted 0}}

# -- from the archive (since 1.3.0) --------------------------------------------------

# $msg as the archive hands it to the catch-up: our server's stanza-id $sid
# in it, then through omemo decryptForwarded (message.tcl's catch-up path)
# with the archive's stamp, a minute ago; answers the plaintext stanza.
proc ::test::atm::archived {msg sid} {
    variable JBARE
    dict lappend msg children [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $JBARE]
    c omemo decryptForwarded $msg [expr {[clock microseconds] - 60000000}]
}

test atm-an-archived-trust-message-is-read-once {a trust message from our verified phone that the catch-up reads from the archive is applied as a live one (romeo's 5151 verified, <TrustSynced>) and comes back with no body; another copy under the same stanza-id, trusting 4242, is not applied} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 1
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        c clear
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        set plain [::test::atm::archived [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm] arch-1]
        set first [list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced] [llength [xsearch $plain body]]]
        set tm2 [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R identity v2]] distrust {}]]]
        ::test::atm::archived [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm2] arch-1
        list $first [::test::atm::row $::test::atm::ROMEO 4242] [llength [::test::atm::synced]]
    } -result {{{trusted 1} {{romeo@montague.lit 5151}} 0} {undecided 0} 1}

test atm-an-archived-trust-message-from-an-unverified-device-waits {a contact's trust message read from the archive before the user verified its device is kept, and applied once they do; with auto trust off an archived one changes nothing} \
    {*}$common -body {
        ::test::atm::up
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        ::test::atm::archived [::test::atm::sends $::R $::test::atm::ROMEO/garden $tm] arch-off
        set off [::test::atm::row $::test::atm::ROMEO 5151]
        c omemo set_auto_trust -enabled 1
        ::test::atm::archived [::test::atm::sends $::R $::test::atm::ROMEO/garden $tm] arch-2
        set before [::test::atm::row $::test::atm::ROMEO 5151]
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        list $off $before [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced]
    } -result {{undecided 0} {undecided 0} {trusted 1} {{romeo@montague.lit 5151}}}

test atm-off-reads-nothing {with auto trust turned off, a trust message from our verified phone changes nothing and still does not reach the chat} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_auto_trust -enabled 0
        c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
        c clear
        set tm [::test::atm::tm [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm]
        list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced] [llength [c delivered]]
    } -result {{undecided 0} {} 0}

# -- refusals no case held (2026-12-25) ----------------------------------------------

# Our phone verified here, its trust messages counting.
proc ::test::atm::phoneCounts {} {
    ::test::atm::up
    c omemo SetTrust -jid $::test::atm::JBARE -device 999 -state trusted
    c clear
}

test atm-nothing-decides-this-device-s-own-key {a trust message from our verified phone distrusting this device's own key, one naming a key that is no OMEMO 2 key, and a scanned URI distrusting this device change nothing} \
    {*}$common -body {
        ::test::atm::phoneCounts
        set own [dict get [c omemo OwnBundle v2] identity_key]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone [::test::atm::tm [list \
            [dict create jid $::test::atm::JBARE trust {} distrust [list $own]]]]]
        c.omemo.trustsending AtmKeyDecision $::test::atm::ROMEO short untrusted atmNone
        set kept [c.omemo.trustsending AtmText bykey]
        set uri [catch {c omemo apply_trust_uri -uri \
            "xmpp:juliet@capulet.lit?trust-message;encryption=urn:xmpp:omemo:2;distrust=[binary encode hex $own]"} r]
        list $uri $r [::test::atm::synced] $kept [info exists atmNone] \
            [llength [c events <TrustChanged>]] [dict exists [c omemo Row $::test::atm::JBARE [c omemo device_id]] trust]
    } -result {0 {} {} {} 0 0 0}

test atm-a-compromised-device-is-not-lifted {neither a trust message from our verified phone nor a scanned URI trusts a device whose key changed: compromised is left by accept_identity alone} \
    {*}$common -body {
        ::test::atm::phoneCounts
        c omemo set_blind_trust -value 0
        c omemo KeyChanged $::test::atm::ROMEO 5151 [string repeat ab 32]
        c clear
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone [::test::atm::tm [list \
            [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]]
        set uri [c omemo apply_trust_uri -uri \
            "xmpp:romeo@montague.lit?trust-message;encryption=urn:xmpp:omemo:2;trust=[::test::atm::hex $::R2]"]
        list [::test::atm::row $::test::atm::ROMEO 5151] $uri [::test::atm::synced]
    } -result {{compromised 0} {} {}}

test atm-a-trust-message-of-another-encryption-is-not-read {a trust message that says its keys are another encryption's, sealed by our verified phone, changes nothing} \
    {*}$common -body {
        ::test::atm::phoneCounts
        set tm [::tacky::tm::element $::tacky::atm::NS eu.siacs.conversations.axolotl \
            [list [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone $tm]
        list [::test::atm::row $::test::atm::ROMEO 5151] [::test::atm::synced]
    } -result {{undecided 0} {}}

test atm-what-waits-is-bounded {the trust messages kept from devices not authenticated are the newest ATM_MAX_POSTPONED, and turned off they are not acted on when their device is verified} \
    {*}$common -body {
        ::test::atm::up
        set max $::xmpp::client::omemo::ATM_MAX_POSTPONED
        set tm [::tacky::tm::parse [::test::atm::tm [list \
            [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]]]
        for {set i 0} {$i < $max + 3} {incr i} {
            c omemo AtmReceived $::test::atm::ROMEO 4242 $tm [list $i 1]
        }
        set kept [c.omemo.trustsending AtmText postponed]
        c omemo set_auto_trust -enabled 0
        c omemo trust -jid $::test::atm::ROMEO -device 4242 -state trusted
        list [expr {[llength $kept] == $max}] [lindex $kept 0 3] [::test::atm::row $::test::atm::ROMEO 5151] \
            [llength [c.omemo.trustsending AtmText postponed]]
    } -result {1 3 {undecided 0} 0}

test atm-an-archived-trust-message-is-dated-by-its-envelope-or-the-archive {an archived one's time is its envelope's <time/>, now when that is past ATM_AHEAD from now, the archive's stamp without one, and now for an archive stamp ahead} \
    {*}$common -body {
        tacky::clock freeze
        try {
            set now [tacky::clock microseconds]
            set far [expr {$now + ($::xmpp::client::omemo::ATM_AHEAD + 60) * 1000000}]
            set out {}
            foreach {us ts} [list [expr {$now - 5000000}] 7 $far 7 "" [expr {$now - 9000000}] "" $far "" ""] {
                set at [c omemo AtmWhenArchived [dict create envelope [dict create time_us $us time_exact 1]] $ts]
                lappend out [list [expr {([lindex $at 0] - $now) / 100000}] [lindex $at 1]]
            }
            set out
        } finally { tacky::clock thaw -drop }
    } -result {{-50 1} {0 1} {-90 0} {0 1} {0 1}}

test atm-a-live-trust-message-from-the-future-counts-as-now {a <time/> further ahead than ATM_AHEAD is the sender's word alone: the message counts as sent now, so a later real refusal still wins} \
    {*}$common -body {
        ::test::atm::phoneCounts
        set far [expr {[clock microseconds] + 3600 * 1000000}]
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone [::test::atm::tm [list \
            [dict create jid $::test::atm::ROMEO trust [list [$::R2 identity v2]] distrust {}]]] "" $far]
        set first [::test::atm::row $::test::atm::ROMEO 5151]
        after 5
        c feed [::test::atm::sends $::J2 $::test::atm::JBARE/phone [::test::atm::tm [list \
            [dict create jid $::test::atm::ROMEO trust {} distrust [list [$::R2 identity v2]]]]] "" \
            [clock microseconds]]
        list $first [::test::atm::row $::test::atm::ROMEO 5151]
    } -result {{trusted 1} {untrusted 0}}

test atm-the-stamps-kept-are-bounded-and-only-go-forward {the time kept for a key does not go back, at most ATM_MAX_BYKEY keys have one, and at most ATM_MAX_SEEN messages are remembered as read} \
    {*}$common -body {
        ::test::atm::up
        set saved [list $::xmpp::client::omemo::ATM_MAX_BYKEY $::xmpp::client::omemo::ATM_MAX_SEEN]
        set ::xmpp::client::omemo::ATM_MAX_BYKEY 3
        set ::xmpp::client::omemo::ATM_MAX_SEEN 4
        try {
            c.omemo.trustsending AtmNoteAt romeo@montague.lit k0 {100 1}
            c.omemo.trustsending AtmNoteAt romeo@montague.lit k0 {50 1}
            set forward [dict get [c.omemo.trustsending AtmText at] {romeo@montague.lit k0}]
            foreach k {k1 k2 k3} { c.omemo.trustsending AtmNoteAt romeo@montague.lit $k {10 1} }
            set m {}
            for {set i 0} {$i < 5} {incr i} {
                lappend m [j message -from romeo@montague.lit/x { j stanza-id -ns urn:xmpp:sid:0 -id s$i -by $::test::atm::JBARE }]
            }
            set first [lmap s $m { c omemo AtmOnce $s romeo@montague.lit }]
            list $forward [lmap k [dict keys [c.omemo.trustsending AtmText at]] { lindex $k 1 }] $first \
                [c omemo AtmOnce [lindex $m 4] romeo@montague.lit] [dict size [c.omemo.trustsending AtmText seen]] \
                [c omemo AtmOnce [lindex $m 0] romeo@montague.lit] \
                [c omemo AtmOnce [j message -from romeo@montague.lit/x] romeo@montague.lit]
        } finally {
            lassign $saved ::xmpp::client::omemo::ATM_MAX_BYKEY ::xmpp::client::omemo::ATM_MAX_SEEN
        }
    } -result {100 {k1 k2 k3} {1 1 1 1 1} 0 4 1 1}

test atm-an-older-word-about-a-key-not-seen-does-not-lift-a-later-refusal {what our phone said of a key before its device came is applied by its time when a 0.3 key exchange brings the key: older than what was last said of it, it is not} \
    {*}$common -body {
        ::test::atm::up
        set pin [string repeat cd 32]
        c.omemo.trustsending AtmByKey $::test::atm::ROMEO $pin [list trusted 1000 1]
        c.omemo.trustsending AtmNoteAt $::test::atm::ROMEO $pin {5000000 1}
        c omemo PutRow $::test::atm::ROMEO 6161 [dict create key $pin trust undecided new_key "" proven legacy first_seen 0 last_active 0]
        c omemo AtmNewRow $::test::atm::ROMEO 6161
        set old [::test::atm::row $::test::atm::ROMEO 6161]
        c.omemo.trustsending AtmByKey $::test::atm::ROMEO $pin [list trusted 9000000 1]
        c omemo AtmNewRow $::test::atm::ROMEO 6161
        set new [::test::atm::row $::test::atm::ROMEO 6161]
        list $old $new [::test::atm::synced]
    } -result {{undecided 0} {trusted 1} {{romeo@montague.lit 6161}}}

test atm-no-trust-message-under-0.3 {a chat set to OMEMO 0.3 alone gets no trust message, and one whose keys are still to come is sent once they are} \
    {*}$common -body {
        ::test::atm::up
        c omemo set_mode -jid $::test::atm::ROMEO -mode legacy
        set code [catch {c.omemo.trustsending AtmEncrypt $::test::atm::ROMEO {}} e o]
        list $code [dict get $o -errorcode]
    } -result {1 {TACKY_OMEMO_TERMINAL MODE}}

cleanupTests
