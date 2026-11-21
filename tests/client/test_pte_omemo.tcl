# XEP-0477 (Pubsub Targeted Encryption) with OMEMO 2 as the mechanism:
# omemo.tcl encrypt_item / decrypt_item. An item is never encrypted under
# OMEMO 0.3, which has no envelope to hold it: its payload rides in an OMEMO
# 2 element's XEP-0420 envelope. The peer (romeo) is an omemo_test_peer, as
# in test_omemo.tcl.
# protocols: omemo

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
    romeoOffers
    set dev [c omemo device_id]
    $::R set_device_list $JBARE v2 [list $dev]
    $::R set_device_list $ROMEO v2 [list $RDEV]
    $::R set_bundle $JBARE $dev [::xmpp::client::omemo::bundleFromNode \
        [srv item $JBARE [::xmpp::client::omemo::bundlesNode v2] $dev] v2]
    set env [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list $payload] \
        -to $JBARE -from $ROMEO]]
    set r [$::R encrypt v2 [list $JBARE] $env]
    ::xmpp::client::pte::wrap $by $NS_V2 [::xmpp::client::omemo::encToNode [dict get $r enc]]
}

# Romeo's :2 list and bundle on his server.
proc ::pte_o::romeoOffers {} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode v2] current \
        [::xmpp::client::omemo::deviceListToNode v2 [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode v2] $RDEV \
        [::xmpp::client::omemo::bundleToNode [$::R bundle v2]]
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
        set item [::xmpp::client::pte::wrap $::pte_o::ROMEO https://ns.another.im/sealed/1 [j sealed -ns https://ns.another.im/sealed/1]]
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

test pte-omemo-item-from-romeo-opens-once {romeo's item for juliet opens to its payload, once: a second open is a duplicate} \
    {*}$common -body {
        ::pte_o::up
        set item [::pte_o::romeoItem [::pte_o::payload]]
        set got [c omemo decrypt_item $item $::pte_o::ROMEO]
        ::pte_o::settle
        list [dict get $got tag] [xsearch $got lat -get body] \
            [::pte_o::errcode {c omemo decrypt_item $item $::pte_o::ROMEO}]
    } -result {location 45.43 {TACKY_PTE duplicate}}

test pte-omemo-item-for-romeo-is-an-envelope-he-reads {juliet's item for romeo is an OMEMO 2 element by her, its envelope holding the payload alone, to romeo} \
    {*}$common -body {
        ::pte_o::up
        ::pte_o::romeoOffers
        catch {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}
        ::pte_o::settle
        set item [c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]]
        set w [::xmpp::client::pte::unwrap $item]
        set d [$::R decrypt $::pte_o::JBARE [::xmpp::client::omemo::encFromNode [dict get $w inner]]]
        set envd [::tacky::xmpp::sce::unwrap [dict get $d plaintext] -from $::pte_o::JBARE -to $::pte_o::ROMEO]
        list [dict get $w by] [dict get $w type] [lmap n [dict get $envd content] { dict get $n tag }]
    } -result {juliet@capulet.lit urn:xmpp:omemo:2 location}

test pte-omemo-item-for-a-legacy-only-target-is-refused {an item is never encrypted under 0.3: a target whose devices speak only 0.3 is unreachable} \
    {*}$common -body {
        ::pte_o::up
        srv put $::pte_o::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::pte_o::RDEV]]
        catch {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}
        ::pte_o::settle
        ::pte_o::errcode {c omemo encrypt_item $::pte_o::ROMEO [::pte_o::payload]}
    } -result TACKY_OMEMO_TERMINAL

test pte-omemo-own-item-from-another-device-opens {an item our other device published for romeo opens here to its payload, its envelope addressed to romeo} \
    {*}$common -body {
        ::pte_o::up
        set dev [c omemo device_id]
        set j2 [omemo_peer $::pte_o::JBARE 999]
        srv put $::pte_o::JBARE [::xmpp::client::omemo::devicesNode v2] current \
            [::xmpp::client::omemo::deviceListToNode v2 [list $dev 999]]
        c disconnect
        ::pte_o::up
        $j2 set_device_list $::pte_o::JBARE v2 [list $dev 999]
        $j2 set_bundle $::pte_o::JBARE $dev [::xmpp::client::omemo::bundleFromNode \
            [srv item $::pte_o::JBARE [::xmpp::client::omemo::bundlesNode v2] $dev] v2]
        set envb [::tacky::xmpp::sce::serialize [::tacky::xmpp::sce::wrap [list [::pte_o::payload]] \
            -to $::pte_o::ROMEO -from $::pte_o::JBARE]]
        set r [$j2 encrypt v2 {} $envb]
        $j2 destroy
        set item [::xmpp::client::pte::wrap $::pte_o::JBARE $::pte_o::NS_V2 \
            [::xmpp::client::omemo::encToNode [dict get $r enc]]]
        dict get [c omemo decrypt_item $item $::pte_o::JBARE] tag
    } -result location
