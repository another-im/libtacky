# test_omemo.tcl again with OMEMO 2 switched on.
#
# OMEMO 2 is behind omemo.tcl's V2_ENABLED, off since the user's ruling of
# 2026-10-01, and test_omemo.tcl's :2 tests run under `omemoV2`, skipped
# while it is off. The :2 half of the module (the SCE envelope's affixes,
# the double envelope, a :2 element keyed for us) is still the code that
# runs the day the switch is turned back on, so this suite turns it on for
# its own interpreter -- the switch and the profile list it derives at load,
# which is all the module reads -- and runs the same file: the omemoV2 tests
# run and the omemoLegacyOnly ones, which describe the switch being off, are
# skipped. Each suite runs in a process of its own (tests/run.tcl), so no
# other suite sees the switch on.

package require tcltest
package require tacky::omemoharness

set ::taco::omemo::V2_ENABLED 1
set ::taco::omemo::PROFILES {v2 legacy}
::tcltest::testConstraint omemoV2 1
::tcltest::testConstraint omemoLegacyOnly 0
# Two tests of test_omemo.tcl carry no constraint but count what only the
# legacy profile does: a peer's failed list resolving (with :2 on, both of
# his lists resolve, two events) and a new account publishing its bundle
# but no list when its own legacy list cannot be read (with :2 on, the :2
# list it could read is published). Both hold for the switch being off,
# which is where test_omemo.tcl runs them.
::tcltest::configure -skip {
    omemo-peer-list-transient-error-is-asked-again
    omemo-new-account-own-list-failing-gets-identity-after-retries
}

source [file join [file dirname [info script]] test_omemo.tcl]

# The double envelope (EncryptDual), which test_omemo_client.tcl's :2 tests
# reach through a whole client: here through encrypt_message itself.
test omemo-v2on-peer-on-both-stacks-gets-v2-alone {with :2 on a peer whose device is on both lists gets the :2 element only, which it reads} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        ::test::omemo::romeoOffers v2
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set nodes [c omemo encrypt_message $::test::omemo::ROMEO "hello in :2"]
        set d [tacky::omemo::decrypt $::R $::test::omemo::JBARE \
            [::taco::omemo::encFromNode [lindex $nodes end]]]
        set envelope [::tacky::xml::parse [encoding convertfrom utf-8 [dict get $d plaintext]]]
        list [lmap n $nodes { dict get $n ns }] [dict get $d status] [dict get $d profile] \
             [xsearch $envelope content body -get body]
    } -result {urn:xmpp:omemo:2 ok v2 {hello in :2}}

test omemo-v2on-peer-on-legacy-alone-gets-both {with :2 on a peer whose device is on the legacy list alone gets the 0.3 element, ahead of the :2 one} \
    {*}$common -body {
        ::test::omemo::up
        ::test::omemo::romeoOffers legacy
        catch {c omemo encrypt_message $::test::omemo::ROMEO x}
        ::test::omemo::settle
        set nodes [c omemo encrypt_message $::test::omemo::ROMEO "hello in 0.3"]
        set d [tacky::omemo::decrypt $::R $::test::omemo::JBARE \
            [::taco::omemo::encFromNode [lindex $nodes 0]]]
        list [lmap n $nodes { dict get $n ns }] [dict get $d status] \
             [encoding convertfrom utf-8 [dict get $d plaintext]]
    } -result {{eu.siacs.conversations.axolotl urn:xmpp:omemo:2} ok {hello in 0.3}}
