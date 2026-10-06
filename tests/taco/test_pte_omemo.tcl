# XEP-0477 (Pubsub Targeted Encryption) with OMEMO 2 as the mechanism:
# omemo.tcl encrypt_item / decrypt_item and pubsub openItem's dispatch to
# them. OMEMO 2 is behind omemo.tcl's V2_ENABLED (off since 2026-10-01), and
# an item is never encrypted under 0.3, so this suite switches :2 on for its
# own interpreter as test_omemo_v2on.tcl does (each suite runs in a process
# of its own) and turns the profile list back to legacy alone for the one
# test of the switch being off. The peer (romeo) is a bare tackyomemo
# account, as in test_omemo.tcl, whose helpers this repeats in brief.

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

set ::taco::omemo::V2_ENABLED 1
set ::taco::omemo::PROFILES {v2 legacy}

namespace eval ::pte_o {
    variable JULIET  juliet@capulet.lit/balcony
    variable JBARE   juliet@capulet.lit
    variable ROMEO   romeo@montague.lit
    variable RDEV    4242
    variable NS_PTE  urn:xmpp:pte:0
    variable NS_V2   urn:xmpp:omemo:2
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::pte_o::JULIET
    set ::R [tacky::omemo::new $::pte_o::ROMEO $::pte_o::RDEV 10 [clock seconds]]
    tacky::omemo::pending_clear $::R
} -cleanup {
    catch {tacky::omemo::close $::R}
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R
    set ::taco::omemo::PROFILES {v2 legacy}
}]

proc ::pte_o::settle {} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer c $JBARE] == 0} {
            update
            if {[srv answer c $JBARE] == 0} return
        }
    }
}

proc ::pte_o::up {} { c ready; settle }

# Romeo's :2 list and bundle on the server.
proc ::pte_o::romeoOffers {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [tacky::omemo::devices_node v2] current \
        [::taco::omemo::deviceListToNode v2 [list $RDEV]]
    srv put $ROMEO [tacky::omemo::bundles_node v2 $RDEV] $RDEV \
        [::taco::omemo::bundleToNode [tacky::omemo::bundle $::R v2]]
}

# Romeo learns juliet's :2 keys from what she published.
proc ::pte_o::romeoLearnsJuliet {} {
    variable JBARE; variable ROMEO; variable RDEV
    set dev [c omemo device_id]
    tacky::omemo::set_device_list $::R $JBARE v2 [list $dev]
    tacky::omemo::set_device_list $::R $ROMEO v2 [list $RDEV]
    set bundle [srv item $JBARE [tacky::omemo::bundles_node v2 $dev] $dev]
    tacky::omemo::set_bundle $::R $JBARE $dev [::taco::omemo::bundleFromNode $bundle v2]
}

# The PTE item payload romeo publishes on his PEP for juliet: $payload in
# an XEP-0420 envelope as his client writes one, OMEMO 2 to her devices,
# wrapped with by=$by (romeo by default).
proc ::pte_o::romeoItem {payload {by ""}} {
    variable JBARE; variable ROMEO; variable NS_V2
    if {$by eq ""} { set by $ROMEO }
    set pt [::tacky::xml::write [j envelope -ns urn:xmpp:sce:1 {
        j content { j #as-is $payload }
        j rpad -body abc
        j time -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j to -jid $JBARE
        j from -jid $ROMEO
    }]]
    set r [tacky::omemo::encrypt $::R v2 [list $JBARE] [encoding convertto utf-8 $pt]]
    if {[dict get $r status] ne "ok"} { error "romeo cannot encrypt: $r" }
    tacky::omemo::pending_clear $::R
    ::taco::pte::wrap $by $NS_V2 [::taco::omemo::encToNode [dict get $r enc]]
}

proc ::pte_o::errcode {script} {
    if {[catch [list uplevel 1 $script] msg opts]} { return [dict get $opts -errorcode] }
    return OK
}

proc ::pte_o::payload {} {
    j location -ns urn:example:pte {
        j lat -body 45.43
        j lon -body 10.99
    }
}

test pte-omemo-item-for-a-contact {encrypt_item wraps an OMEMO 2 element in PTE (by us, type urn:xmpp:omemo:2), whose envelope holds the payload as its content and no body, for the contact's devices; the contact opens it} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoOffers
        set first [::pte_o::errcode {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}]
        ::pte_o::settle
        set pte [c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]]
        set w [::taco::pte::unwrap $pte]
        set inner [dict get $w inner]
        set d [tacky::omemo::decrypt $::R $::pte_o::JBARE [::taco::omemo::encFromNode $inner]]
        set envl [::tacky::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
        list $first [dict get $pte ns] [dict get $w by] [dict get $w type] [dict get $inner ns] \
            [dict get $d status] [llength [xsearch $envl content body]] \
            [xsearch $envl content location lat -get body] \
            [xsearch $envl to -get @jid] [xsearch $envl from -get @jid]
    } -result {TACO_OMEMO_NOT_READY urn:xmpp:pte:0 juliet@capulet.lit urn:xmpp:omemo:2 urn:xmpp:omemo:2 ok 0 45.43 romeo@montague.lit juliet@capulet.lit}

test pte-omemo-item-from-a-contact-opens-once {decrypt_item opens a contact's OMEMO 2 PTE item to its payload, once: a second open of the same item is a duplicate} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoLearnsJuliet
        set item [::pte_o::romeoItem [::pte_o::payload]]
        set p [c omemo decrypt_item $item $::pte_o::ROMEO]
        set again [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}]
        list [dict get $p tag] [dict get $p ns] [xsearch $p lon -get body] $again
    } -result {location urn:example:pte 10.99 {TACO_PTE duplicate}}

test pte-omemo-item-through-pubsub-openitem {pubsub openItem dispatches an OMEMO 2 PTE item on a contact's service to decrypt_item} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoLearnsJuliet
        set item [j item -id loc1 { j #as-is [::pte_o::romeoItem [::pte_o::payload]] }]
        set c [taco_pubsub %AUTO% -client c]
        set r [$c openItem urn:example:pte $item $::pte_o::ROMEO]
        $c destroy
        list [dict get $r type] [dict get $r by] [xsearch [dict get $r payload] lat -get body]
    } -result {urn:xmpp:omemo:2 romeo@montague.lit 45.43}

test pte-omemo-item-naming-another-publisher-is-refused {an item whose by is not the service it came from is refused before any ratchet moves} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoLearnsJuliet
        set item [::pte_o::romeoItem [::pte_o::payload] tybalt@capulet.lit]
        set refused [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}]
        # Rewrapped as romeo's, the same element still opens: nothing was spent.
        dict set item attrs by $::pte_o::ROMEO
        set p [c omemo decrypt_item $item $::pte_o::ROMEO]
        list $refused [dict get $p tag]
    } -result {{TACO_PTE BY} location}

test pte-omemo-item-of-another-type-is-refused {decrypt_item reads urn:xmpp:omemo:2 alone, and the inner element must be an OMEMO 2 one} \
    {*}$common -body {
        ::pte_o::up
        set item [::taco::pte::wrap $::pte_o::ROMEO urn:libtacky:sealed:1 [j sealed -ns urn:libtacky:sealed:1]]
        set wrongInner [::taco::pte::wrap $::pte_o::ROMEO urn:xmpp:omemo:2 [j encrypted -ns eu.siacs.conversations.axolotl]]
        list [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}] \
            [::pte_o::errcode {c omemo decrypt_item $wrongInner $::pte_o::ROMEO}] \
            [::pte_o::errcode {c omemo decrypt_item [j encrypted -ns urn:xmpp:pte:0] $::pte_o::ROMEO}]
    } -result {{TACO_PTE TYPE} {TACO_PTE MALFORMED} {TACO_PTE MALFORMED}}

test pte-omemo-item-for-our-own-devices {an item for our own bare JID is encrypted to our own devices alone, this one among them, and opens here once} \
    {*}$common -body {
        ::pte_o::up
        set pte [c omemo encrypt_item $::pte_o::JBARE [::pte_o::payload]]
        set enc [::taco::omemo::encFromNode [dict get [::taco::pte::unwrap $pte] inner]]
        set jids [lsort -unique [lmap k [dict get $enc keys] { dict get $k jid }]]
        set p [c omemo decrypt_item $pte $::pte_o::JBARE]
        list $jids [expr {[c omemo device_id] in [lmap k [dict get $enc keys] { dict get $k device }]}] \
            [dict get $p tag] [::pte_o::errcode {c omemo decrypt_item $pte $::pte_o::JBARE}]
    } -result {juliet@capulet.lit 1 location {TACO_PTE duplicate}}

test pte-omemo-item-refused-while-v2-is-off {with OMEMO 2 switched off an item is neither encrypted (never under 0.3) nor opened} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoLearnsJuliet
        set item [::pte_o::romeoItem [::pte_o::payload]]
        set ::taco::omemo::PROFILES {legacy}
        list [::pte_o::errcode {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}] \
            [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}]
    } -result {{TACO_OMEMO_TERMINAL V2_OFF} {TACO_OMEMO_TERMINAL V2_OFF}}

test pte-omemo-item-for-a-contact-without-devices-is-terminal {a contact with no OMEMO 2 device is no one to encrypt an item to} \
    {*}$common -body {
        ::pte_o::up
        srv put $::pte_o::ROMEO [tacky::omemo::devices_node v2] current \
            [::taco::omemo::deviceListToNode v2 {}]
        srv put $::pte_o::ROMEO [tacky::omemo::devices_node legacy] current \
            [::taco::omemo::deviceListToNode legacy [list $::pte_o::RDEV]]
        catch {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}
        ::pte_o::settle
        ::pte_o::errcode {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}
    } -result TACO_OMEMO_TERMINAL

