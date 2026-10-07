# XEP-0477 (Pubsub Targeted Encryption) with OMEMO 2 as the mechanism:
# omemo.tcl encrypt_item / decrypt_item. An item is never encrypted under
# OMEMO 0.3, which has no envelope to hold it, and OMEMO 2 is not spoken
# (omemo.tcl PROFILES): what is left of the mechanism is its refusals --
# the PTE wrapper checked, then nothing opened. The peer (romeo) is an
# omemo_test_peer, as in test_omemo.tcl.

package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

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
    set ::R [omemo_peer $::pte_o::ROMEO $::pte_o::RDEV]
} -cleanup {
    catch {$::R destroy}
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::R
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

# The PTE item payload romeo publishes on his PEP for juliet: an OMEMO 2
# element keyed for her device, wrapped with by=$by (romeo by default).
proc ::pte_o::romeoItem {payload {by ""}} {
    variable JBARE; variable ROMEO; variable RDEV; variable NS_V2
    if {$by eq ""} { set by $ROMEO }
    $::R set_device_list $JBARE v2 [list [c omemo device_id]]
    $::R set_device_list $ROMEO v2 [list $RDEV]
    set r [$::R encrypt v2 [list $JBARE] [encoding convertto utf-8 [::tacky::core::xml::write $payload]]]
    ::xmpp::client::pte::wrap $by $NS_V2 [::xmpp::client::omemo::encToNode [dict get $r enc]]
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

test pte-omemo-item-of-another-type-is-refused {decrypt_item reads urn:xmpp:omemo:2 alone, and the inner element must be an OMEMO 2 one} \
    {*}$common -body {
        ::pte_o::up
        set item [::xmpp::client::pte::wrap $::pte_o::ROMEO urn:libtacky:sealed:1 [j sealed -ns urn:libtacky:sealed:1]]
        set wrongInner [::xmpp::client::pte::wrap $::pte_o::ROMEO urn:xmpp:omemo:2 [j encrypted -ns eu.siacs.conversations.axolotl]]
        list [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}] \
            [::pte_o::errcode {c omemo decrypt_item $wrongInner $::pte_o::ROMEO}] \
            [::pte_o::errcode {c omemo decrypt_item [j encrypted -ns urn:xmpp:pte:0] $::pte_o::ROMEO}]
    } -result {{TACKY_PTE TYPE} {TACKY_PTE MALFORMED} {TACKY_PTE MALFORMED}}

test pte-omemo-item-naming-another-publisher-is-refused {an item whose by is not the service it came from is refused as such} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::errcode {c omemo decrypt_item [::pte_o::romeoItem [::pte_o::payload] tybalt@capulet.lit] $::pte_o::ROMEO}
    } -result {TACKY_PTE BY}

test pte-omemo-item-refused-while-v2-is-off {with OMEMO 2 not spoken an item is neither encrypted (never under 0.3) nor opened} \
    {*}$common -body {
        ::pte_o::up
        set item [::pte_o::romeoItem [::pte_o::payload]]
        list [::pte_o::errcode {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}] \
            [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}]
    } -result {{TACKY_OMEMO_TERMINAL V2_OFF} {TACKY_OMEMO_TERMINAL V2_OFF}}

