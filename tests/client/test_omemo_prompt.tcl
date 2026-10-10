# tacky_omemo's new-device prompt: omemo <NewDevice> once per device that
# waits for the user's word (undecided, and not taken by blind trust), its
# re-emission by pull, and trust -blind 1 (trusted, not verified). The
# harness (omemo_harness.tcl) plays the client and the PEP service; the
# peer and our other devices are omemo_test_peers.
#
# JIDs follow test_omemo.tcl: juliet@capulet.lit is the account under test,
# romeo@montague.lit the peer.

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::omprompt {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable RDEV    4242
    variable NS_L    eu.siacs.conversations.axolotl
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omprompt::JULIET
    set ::R [omemo_peer $::test::omprompt::ROMEO $::test::omprompt::RDEV]
} -cleanup {
    ::test::omprompt::cleanup
}]

proc ::test::omprompt::cleanup {} {
    foreach v {::R ::R2 ::J2} {
        if {[info exists $v]} { catch {[set $v] destroy} }
    }
    catch {c2 destroy}
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R ::R2 ::J2
}

# ---- helpers ------------------------------------------------------------------

proc ::test::omprompt::settle {{client c}} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer $client $JBARE] == 0} {
            update
            if {[srv answer $client $JBARE] == 0} return
        }
    }
}

proc ::test::omprompt::up {{client c}} {
    $client ready
    settle $client
}

# Fetch romeo's lists and bundles, as a first send does.
proc ::test::omprompt::warm {} {
    variable ROMEO
    catch {c omemo encrypt $ROMEO warm-up}
    settle
}

# $peer's devices $devs on romeo's legacy list, each with its bundle.
proc ::test::omprompt::offers {jid devs peers} {
    srv put $jid [::xmpp::client::omemo::devicesNode legacy] current \
        [::xmpp::client::omemo::deviceListToNode legacy $devs]
    foreach peer $peers {
        srv put $jid [::xmpp::client::omemo::bundlesNode legacy [$peer device_id]] current \
            [::xmpp::client::omemo::bundleToNode [$peer bundle legacy]]
    }
}

# Fetch romeo's lists and bundles under both profiles, as a first send of
# encrypt_message does.
proc ::test::omprompt::warmBoth {} {
    variable ROMEO
    catch {c omemo encrypt_message $ROMEO warm-up}
    settle
}

# $peer's devices $devs on $jid's :2 list, each with its :2 bundle (one item
# per device on the one bundles node).
proc ::test::omprompt::offersV2 {jid devs peers} {
    srv put $jid [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 $devs]
    foreach peer $peers {
        srv put $jid [::xmpp::client::omemo::bundlesNode v2] [$peer device_id] \
            [::xmpp::client::omemo::bundleToNode [$peer bundle v2]]
    }
}

# A PEP push of romeo's legacy list naming $devs.
proc ::test::omprompt::listPush {devs} {
    variable ROMEO; variable JULIET; variable NS_L
    c feed [j message -from $ROMEO -to $JULIET {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node [::xmpp::client::omemo::devicesNode legacy] {
                j item -id current { j list -ns $NS_L { foreach d $devs { j device -id $d } } }
            }
        }
    }]
}

# The <NewDevice> events as {jid device fingerprint profiles own}.
proc ::test::omprompt::prompts {{client c}} {
    lmap e [$client events <NewDevice>] {
        list [dict get $e -jid] [dict get $e -device] [dict get $e -fingerprint] \
            [dict get $e -profiles] [dict get $e -own]
    }
}

proc ::test::omprompt::errcode {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $::errorCode }
    return OK
}

proc ::test::omprompt::row {jid dev} {
    foreach r [c omemo trust_list -jid $jid] {
        if {[dict get $r device] == $dev} { return $r }
    }
    return ""
}

# romeo's live key exchange to juliet, as his client sends it.
proc ::test::omprompt::romeoSends {text} {
    variable JULIET; variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    $::R set_device_list $JBARE legacy [list $dev]
    $::R set_device_list $ROMEO legacy [list $RDEV]
    set bundle [srv item $JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode $bundle legacy]
    set r [$::R encrypt legacy [list $JBARE] [encoding convertto utf-8 $text]]
    set enc [::xmpp::client::omemo::encToNode [dict get $r enc]]
    return [j message -from $ROMEO/garden -to $JULIET -type chat -id m[incr ::test::omprompt::seq] {
        j #as-is $enc
        j body -body "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    }]
}

# ---- the prompt -------------------------------------------------------------------

test omemo-new-device-is-told-when-blind-trust-is-off {with blind trust off a contact's device whose bundle comes in is told once as <NewDevice>, with its fingerprint, the versions it speaks and own 0} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        list [::test::omprompt::prompts] \
            [string equal [$::R fingerprint] [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] fingerprint]]
    } -match glob -result {{{romeo@montague.lit 4242 * legacy 0}} 1}

test omemo-new-device-on-the-v2-list-alone-is-told-as-v2 {a device listed only under OMEMO 2 is told once with profiles v2 and the fingerprint of its one pin, the 0.3 form trust_list shows} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offersV2 $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warmBoth
        set p [::test::omprompt::prompts]
        list [llength $p] [lindex $p 0 1] [lindex $p 0 3] \
            [string equal [lindex $p 0 2] [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] fingerprint]] \
            [string equal [lindex $p 0 2] [$::R fingerprint]]
    } -result {1 4242 v2 1 1}

test omemo-new-device-on-both-lists-is-told-once {a device on both lists, its bundles fetched under both, is one row and one <NewDevice>, saying v2 then legacy} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::offersV2 $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warmBoth
        c omemo pull -event <NewDevice> -jid $::test::omprompt::ROMEO
        set p [::test::omprompt::prompts]
        list [llength $p] [lindex $p 0 3] [lindex $p 1 3] [llength [c omemo trust_list -jid $::test::omprompt::ROMEO]]
    } -result {2 {v2 legacy} {v2 legacy} 1}

test omemo-new-device-v2-blind-trust-is-not-verified {trust -blind 1 on a device known only under OMEMO 2 trusts it unverified, and blind trust still takes its JID's next device} \
    {*}$common -body {
        ::test::omprompt::up
        ::test::omprompt::offersV2 $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warmBoth
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        set ::R2 [omemo_peer $::test::omprompt::ROMEO 4243]
        ::test::omprompt::offersV2 $::test::omprompt::ROMEO {4242 4243} [list $::R $::R2]
        ::test::omprompt::warmBoth
        set r [::test::omprompt::row $::test::omprompt::ROMEO 4242]
        list [dict get $r trust] [dict get $r verified] [llength [c events <NewDevice>]]
    } -result {trusted 0 0}

test omemo-new-device-carries-the-fingerprint-shown {the event's fingerprint is the device's, as trust_list shows it} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        expr {[lindex [::test::omprompt::prompts] 0 2] eq [$::R fingerprint]}
    } -result 1

test omemo-new-device-is-not-told-again-on-a-list-refresh {the same device on a list pushed again, or fetched again after a reconnect, is not told again} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        ::test::omprompt::listPush [list $::test::omprompt::RDEV]
        ::test::omprompt::settle
        c disconnect
        ::test::omprompt::up
        ::test::omprompt::warm
        llength [c events <NewDevice>]
    } -result 1

test omemo-new-device-blind-trust-deciding-tells-nothing {with blind trust on and no device of the contact verified, blind trust takes the new device and nothing is told} \
    {*}$common -body {
        ::test::omprompt::up
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        c omemo pull -event <NewDevice>
        list [llength [c events <NewDevice>]] [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] trust]
    } -result {0 undecided}

test omemo-new-device-beside-a-verified-one-is-told {with blind trust on, a device that appears beside one the user verified is told: blind trust no longer takes it} \
    {*}$common -body {
        ::test::omprompt::up
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted
        set ::R2 [omemo_peer $::test::omprompt::ROMEO 4243]
        ::test::omprompt::offers $::test::omprompt::ROMEO {4242 4243} [list $::R $::R2]
        ::test::omprompt::listPush {4242 4243}
        ::test::omprompt::settle
        lmap p [::test::omprompt::prompts] { lindex $p 1 }
    } -result 4243

test omemo-new-device-of-our-own-says-own {with blind trust off another device of ours that appears on our own list is told with own 1 and our JID} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        set ::J2 [omemo_peer $::test::omprompt::JBARE 999]
        ::test::omprompt::offers $::test::omprompt::JBARE [list [c omemo device_id] 999] [list $::J2]
        c disconnect
        ::test::omprompt::up
        set p [::test::omprompt::prompts]
        list [llength $p] [lindex $p 0 0] [lindex $p 0 1] [lindex $p 0 4] \
            [expr {[lindex $p 0 2] eq [$::J2 fingerprint]}]
    } -result {1 juliet@capulet.lit 999 1 1}

test omemo-new-device-this-device-is-never-told {this device, on our own list, is never told, by the list or by pull} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        c disconnect
        ::test::omprompt::up
        c omemo pull -event <NewDevice>
        llength [c events <NewDevice>]
    } -result 0

test omemo-new-device-already-decided-is-not-told {a device the user trusted before its key came in is not told when the key lands} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        srv put $::test::omprompt::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omprompt::RDEV]]
        ::test::omprompt::warm
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state untrusted
        ::test::omprompt::settle
        list [llength [c events <NewDevice>]] [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] trust]
    } -result {0 untrusted}

test omemo-new-device-from-a-key-exchange-waits-for-the-list {a device a key exchange makes known before romeo's list is told only once the list names it, and not again when the list comes once more} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        c feed [::test::omprompt::romeoSends hello]
        set before [llength [c events <NewDevice>]]
        ::test::omprompt::settle
        set listed [lmap p [::test::omprompt::prompts] { lindex $p 1 }]
        ::test::omprompt::listPush [list $::test::omprompt::RDEV]
        ::test::omprompt::settle
        list $before $listed [llength [c events <NewDevice>]]
    } -result {0 4242 1}

test omemo-new-device-unlisted-key-exchange-is-never-told {a key exchange read before the list, from a device the list then leaves out, is forgotten and never told} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omprompt::ROMEO 4243]
        ::test::omprompt::offers $::test::omprompt::ROMEO {4243} [list $::R2]
        c feed [::test::omprompt::romeoSends hello]
        ::test::omprompt::settle
        list [lmap p [::test::omprompt::prompts] { lindex $p 1 }] \
            [::test::omprompt::row $::test::omprompt::ROMEO 4242]
    } -result {4243 {}}

# ---- pull --------------------------------------------------------------------------

test omemo-new-device-pull-tells-the-ones-still-waiting {pull -event <NewDevice> tells again every device still undecided and not taken by blind trust; a decided one is not told} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        set ::R2 [omemo_peer $::test::omprompt::ROMEO 4243]
        ::test::omprompt::offers $::test::omprompt::ROMEO {4242 4243} [list $::R $::R2]
        ::test::omprompt::warm
        set first [lsort [lmap p [::test::omprompt::prompts] { lindex $p 1 }]]
        c clear
        c omemo pull -event <NewDevice>
        set again [lsort [lmap p [::test::omprompt::prompts] { lindex $p 1 }]]
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state untrusted
        c clear
        c omemo pull -event <NewDevice> -jid $::test::omprompt::ROMEO
        set after [lmap p [::test::omprompt::prompts] { lindex $p 1 }]
        c clear
        c omemo pull -event <NewDevice> -jid someone@else.lit
        list $first $again $after [llength [c events <NewDevice>]]
    } -result {{4242 4243} {4242 4243} 4243 0}

test omemo-new-device-pull-after-a-restart {a host started again asks with pull and is told the devices still waiting, before the lists are fetched again} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        set fp [lindex [::test::omprompt::prompts] 0 2]
        omemo_test_client create c2 -jid $::test::omprompt::JULIET -store [c store]
        c2 omemo pull -event <NewDevice>
        set p [::test::omprompt::prompts c2]
        list [llength $p] [lindex $p 0 1] [expr {[lindex $p 0 2] eq $fp}] [lindex $p 0 3]
    } -result {1 4242 1 legacy}

test omemo-new-device-pull-leaves-out-an-unlisted-device {once romeo's list is in, pull leaves out a waiting device it no longer names} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        ::test::omprompt::listPush {}
        c clear
        c omemo pull -event <NewDevice>
        llength [c events <NewDevice>]
    } -result 0

test omemo-new-device-pull-follows-blind-trust {pull tells nothing once blind trust is on again and takes the waiting devices} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        c omemo set_blind_trust -value 1
        c clear
        c omemo pull -event <NewDevice>
        llength [c events <NewDevice>]
    } -result 0

# ---- trust -blind 1 -----------------------------------------------------------------

test omemo-trust-blind-is-trusted-not-verified {trust -state trusted -blind 1 trusts the device without verifying it; trusted alone verifies it, and -blind 1 again takes the verification back} \
    {*}$common -body {
        ::test::omprompt::up
        c omemo set_blind_trust -value 0
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        c clear
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        set r1 [::test::omprompt::row $::test::omprompt::ROMEO 4242]
        set sends [dict get [c omemo encrypt $::test::omprompt::ROMEO x] tag]
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted
        set r2 [::test::omprompt::row $::test::omprompt::ROMEO 4242]
        set lists [llength [c events <TrustList>]]
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        set r3 [::test::omprompt::row $::test::omprompt::ROMEO 4242]
        c omemo pull -event <NewDevice>
        list [dict get $r1 trust] [dict get $r1 verified] $sends \
            [dict get $r2 trust] [dict get $r2 verified] $lists \
            [dict get $r3 verified] [llength [c events <TrustList>]] \
            [lmap e [c events <TrustChanged>] { dict get $e -state }] \
            [llength [c events <NewDevice>]]
    } -result {trusted 0 encrypted trusted 1 2 0 3 trusted 0}

test omemo-trust-blind-goes-with-trusted-alone {-blind 1 with any other state is refused, and changes nothing} \
    {*}$common -body {
        ::test::omprompt::up
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        list [::test::omprompt::errcode {c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state untrusted -blind 1}] \
            [::test::omprompt::errcode {c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state undecided -blind 1}] \
            [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] trust] \
            [::test::omprompt::errcode {c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state untrusted -blind 0}]
    } -result {{OMEMO TRUST_TRANSITION} {OMEMO TRUST_TRANSITION} undecided OK}

test omemo-trust-blind-does-not-end-blind-trust {a device trusted blind is no verified one: with blind trust on, the contact's next device is still taken by blind trust and not told, and a decline of it after is kept} \
    {*}$common -body {
        ::test::omprompt::up
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        ::test::omprompt::warm
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        set ::R2 [omemo_peer $::test::omprompt::ROMEO 4243]
        ::test::omprompt::offers $::test::omprompt::ROMEO {4242 4243} [list $::R $::R2]
        ::test::omprompt::listPush {4242 4243}
        ::test::omprompt::settle
        set node [c omemo encrypt $::test::omprompt::ROMEO x]
        list [llength [c events <NewDevice>]] \
            [lsort -integer [lsearch -all -inline -not -integer [xsearch $node header key -gather @rid] [c omemo device_id]]]
    } -result {0 {4242 4243}}

test omemo-trust-blind-before-the-key-arrives {-blind 1 chosen for a listed device whose key is not in yet is applied unverified when it lands, and is still blind after a restart} \
    {*}$common -body {
        ::test::omprompt::up
        srv put $::test::omprompt::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omprompt::RDEV]]
        ::test::omprompt::warm
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        ::test::omprompt::settle
        set r [::test::omprompt::row $::test::omprompt::ROMEO 4242]
        omemo_test_client create c2 -jid $::test::omprompt::JULIET -store [c store]
        list [dict get $r trust] [dict get $r verified] [dict getdef [c omemo Row $::test::omprompt::ROMEO 4242] blind 0] \
            [c2 omemo AnyVerified $::test::omprompt::ROMEO]
    } -result {trusted 0 1 0}

test omemo-trust-blind-chosen-again-unblind-before-the-key {trusted without -blind, chosen after -blind 1 while the key is not in, wins: the device lands verified-trusted, not blind} \
    {*}$common -body {
        ::test::omprompt::up
        srv put $::test::omprompt::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::test::omprompt::RDEV]]
        ::test::omprompt::warm
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted -blind 1
        c omemo trust -jid $::test::omprompt::ROMEO -device 4242 -state trusted
        ::test::omprompt::settle
        ::test::omprompt::offers $::test::omprompt::ROMEO [list $::test::omprompt::RDEV] [list $::R]
        c omemo reset_sessions -jid $::test::omprompt::ROMEO
        ::test::omprompt::settle
        list [dict get [::test::omprompt::row $::test::omprompt::ROMEO 4242] trust] \
            [dict getdef [c omemo Row $::test::omprompt::ROMEO 4242] blind 0] \
            [c omemo AnyVerified $::test::omprompt::ROMEO]
    } -result {trusted 0 1}
