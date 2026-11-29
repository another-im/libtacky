# Migration off matrix-e2e/0 (docs/protocol/megolm-0.md §11) on a real
# server: the store a matrix-e2e/0 device wrote (fixtures/megolm-migration/,
# made by gen_megolm_migration_fixture.tcl on libtacky develop 09a7f683:
# account mgmig, registered with a fake gateway, an Olm session and Megolm
# sessions with @bob:matrix.org's device, that device verified by hand, four
# rows of the DM) opened by this tree.
#
#   megolm-mig-olm-account    the Olm account stays: the same Ed25519 and
#                             Curve25519; the device id becomes §1.2's for the
#                             session's resource
#   megolm-mig-cross-signing  the cross-signing seeds stay: the same master key
#   megolm-mig-publishes      at the first connect the device publishes §2:
#                             its item under the new id, with the old keys
#   megolm-mig-trust          the trust decisions stay: bob's device verified
#   megolm-mig-rows           the old rows are there and read as before
#   megolm-mig-old-ns-silent  it writes nothing under matrix-e2e/0 (registers
#                             with no gateway)
#   megolm-mig-old-iq         an old gateway's queue iq is answered
#                             feature-not-implemented
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::fixture {}
namespace eval ::test::megolm_mig {
    variable FIX [file join [file dirname [file normalize [info script]]] fixtures megolm-migration]
    variable Dir ""
    variable Comp ""
    testConstraint migFixture [file exists [file join $FIX manifest.tcl]]
    if {[file exists [file join $FIX manifest.tcl]]} { source [file join $FIX manifest.tcl] }

    proc up {} {
        variable FIX
        variable Dir
        set Dir [file tempdir tacky-megolm-mig]
        foreach f [glob -directory $FIX *] { file copy $f $Dir }
        file mkdir [file join $Dir data] [file join $Dir cache]
        ::mg::purge $::fixture::account
        tacky_init -transient 0 -config-dir $Dir -data-dir [file join $Dir data] \
            -cache-dir [file join $Dir cache] -media-backend remote {*}[server_args backend]
        tacky setting set -key messages_from_strangers -value 1
        set acc $::fixture::account
        if {$acc ni [tacky account list]} {
            tacky account add -acc $acc -password mgmigpass -domain [jid domain $acc] -username [jid username $acc]
        }
        tacky account enable -acc $acc
        catch {[::mg::c $acc] conn console_backlog 600}
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] 30000
    }
    proc down {} {
        variable Dir
        variable Comp
        if {$Comp ne ""} { catch {tacky::xmpp::component destroy $Comp} }
        set Comp ""
        ::mg::down
        if {$Dir ne ""} { catch {file delete -force $Dir} }
        set Dir ""
    }

    proc A {} { return $::fixture::account }

    set common {
        -constraints {withServer megolm migFixture}
        -setup { ::test::megolm_mig::up }
        -cleanup { ::test::megolm_mig::down }
    }

    test megolm-mig-olm-account {§11: the migrated device keeps its Olm account (the same Ed25519 and Curve25519), its device id now §1.2's for its resource} \
        {*}$common -body {
            ::mg::waitUntil {[::mg::ownDevice [A]] ne ""}
            set own [::mg::own [A]]
            set res [jid resource [[::mg::c [A]] conn bound_jid]]
            list [expr {[dict get $own ed25519] eq [dict get $::fixture::own ed25519]}] \
                [expr {[dict get $own curve25519] eq [dict get $::fixture::own curve25519]}] \
                [expr {[dict get $own device_id] eq [::mg::deviceId [A] $res [dict get $own ed25519]]}] \
                [expr {[dict get $own device_id] ne [dict get $::fixture::own device_id]}] \
                [expr {[dict get $own mxid] eq [::mg::userId [A]]}]
        } -result {1 1 1 1 1}

    test megolm-mig-cross-signing {§11: the cross-signing seeds stay: the same master key, and the cross-signing item carries it} \
        {*}$common -body {
            ::mg::waitUntil {[dict get [::mg::own [A]] cross_signing_ready]}
            set mk [dict get [::mg::own [A]] master_key]
            set xs ""
            ::mg::waitUntil {[llength [lmap it [::mg::items [A] [A]] { if {[dict get $it id] eq "cross-signing"} { set it } else continue }]] == 1}
            foreach it [::mg::items [A] [A]] { if {[dict get $it id] eq "cross-signing"} { set xs [dict get $it payload] } }
            set master [::mg::M jparse [::mg::text [::mg::kid $xs master]]]
            list [expr {$mk eq [dict get $::fixture::own master_key]}] \
                [expr {"ed25519:$mk" in [::mg::M jkeys [::mg::M jget $master keys]]}]
        } -result {1 1}

    test megolm-mig-publishes {§11: at its first connect the device publishes its §2 item, under the new id, with the keys it always had} \
        {*}$common -body {
            set dev [::mg::published [A]]
            set keys [dict get [dict get [::mg::deviceItems [A] [A]] $dev] keys]
            list [expr {[::mg::M jval $keys keys ed25519:$dev] eq [dict get $::fixture::own ed25519]}] \
                [expr {![catch {::mg::M check_device_keys $keys [::mg::userId [A]] $dev}]}]
        } -result {1 1}

    test megolm-mig-trust {§11: the trust decisions stay: bob's device, verified by hand under matrix-e2e/0, is verified} \
        {*}$common -body {
            set out {}
            foreach d [[::mg::c [A]] matrix devices -mxid $::fixture::bob] {
                lappend out [list [dict get $d device_id] [dict get $d ed25519] [dict get $d trust]]
            }
            expr {$out eq $::fixture::bobDevices}
        } -result 1

    test megolm-mig-rows {§11: the old rows are there and read as before: the same texts, encryption and sending devices} \
        {*}$common -body {
            set rows [lmap r [::mg::rows [A] $::fixture::bobJid] {
                list [dict get $r body] [dict get $r encryption] [dict get $r sender_fp] }]
            list [expr {$rows eq $::fixture::rows}] [llength $rows]
        } -result {1 4}

    test megolm-mig-old-ns-silent {§11: the migrated device writes nothing under matrix-e2e/0 (it registers with no gateway)} \
        {*}$common -body {
            ::mg::published [A]
            ::mg::settle 3000
            llength [::mg::wire [A] out "*$::mg::OLDNS*"]
        } -result 0

    test megolm-mig-old-iq {§11: an old gateway's queue iq (<to-device/> as an iq under matrix-e2e/0) is answered feature-not-implemented} \
        {*}$common -body {
            variable Comp
            set c [server_component]
            set Comp [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name Matrix -backoff {500} -command {apply {{args} {}}}]
            tacky::xmpp::component disco $Comp identity gateway matrix -name Matrix
            tacky::xmpp::component disco $Comp feature $::mg::OLDNS
            tacky::xmpp::component connect $Comp
            ::mg::waitUntil {[dict get [tacky::xmpp::component status $Comp] ready]} 15000
            set full [[::mg::c [A]] conn bound_jid]
            set ::test::megolm_mig::answer ""
            tacky::xmpp::component request $Comp [j iq -type set -to $full {
                j to-device -ns $::mg::OLDNS -seq 1 -type m.room.encrypted -sender $::fixture::bob \
                    -message_id m1 -body "{}"
            }] -command [list apply {{r} { set ::test::megolm_mig::answer $r }}]
            ::mg::waitUntil {$::test::megolm_mig::answer ne ""} 15000
            set r $::test::megolm_mig::answer
            expr {[dict get $r ok] ? "result" : [dict get $r condition]}
        } -result feature-not-implemented
}

namespace delete ::test::megolm_mig
cleanupTests
