# megolm/0 trust on a real server (docs/protocol/megolm-0.md §8): mga and
# mgb, contacts, each with a Megolm device and an OMEMO device on one
# installation. No gateway.
#
#   megolm-trust-binding-item   §8.3 the device's item carries <omemo/> naming
#                               this installation's OMEMO device, with sig and
#                               ed-sig
#   megolm-trust-sas            §8.1 SAS (m.sas.v1) between mga's and mgb's
#                               devices, to-device: both see the same seven
#                               emoji, both say they match, both end done and
#                               the other's device verified
#   megolm-trust-sas-in-the-chat §8.1 the same SAS run as events of the
#                               Megolm 1:1 (verify_user -mxid with no device):
#                               same emoji, both done, each device verified
#   megolm-trust-sas-declined   §8.1 mgb declines mga's to-device request
#                               (sas_cancel): mga's verification leaves its
#                               wait, cancelled m.user (since 1.3.1)
#   megolm-trust-sas-declined-in-the-chat  §8.1 the same for a request in the
#                               Megolm 1:1
#   megolm-trust-sas-verifies-omemo  §8.3 the finished SAS verifies the bound
#                               OMEMO device too: one decision
#   megolm-trust-omemo-verifies-megolm  §8.3 the OMEMO device verified by
#                               hand (its fingerprint) makes the bound Megolm
#                               device verified
#   megolm-trust-blocked-crosses §8.3 blocked crosses the same way
#   megolm-trust-blind-is-not-verified  §8.3 OMEMO blind trust verifies nothing
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_trust {
    variable A mga@example.local
    variable B mgb@example.local
    variable Sas {}

    proc up {} {
        variable A
        variable B
        variable Sas
        set Sas {}
        foreach acc [list $A $B] { ::mg::purge $acc }
        server_tacky
        foreach acc [list $A $B] { ::mg::account $acc }
        foreach acc [list $A $B] { ::mg::waitUntil {[tacky omemo device_id -acc $acc] ne ""} }
        if {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            server_befriend $A $B
        }
        server_resend_presence $A $B
        foreach acc [list $A $B] {
            lappend ::test::megolm_trust::Tags [tacky listen matrix <Sas> -acc $acc \
                [list apply {{acc ev} { lappend ::test::megolm_trust::Sas [list $acc $ev] }} $acc]]
        }
        # Each knows the other's devices, Megolm and OMEMO: one message each way.
        ::mg::on $A $B
        set t [::mg::say "hello"]
        [::mg::c $A] message send -chat $B -body $t
        ::mg::waitRow $B $A $t
        # mgb's chat, OMEMO, switches by its word (megolm-0 §5.1, since 1.3.0).
        ::mg::on $B $A
        set t [::mg::say "hello back"]
        [::mg::c $B] message send -chat $A -body $t
        ::mg::waitRow $A $B $t
        ::mg::waitUntil {[llength [tacky omemo trust_list -acc $A -jid $B]] > 0
            && [llength [tacky omemo trust_list -acc $B -jid $A]] > 0}
    }
    variable Tags {}
    proc down {} {
        catch {foreach t $::test::megolm_trust::Tags { tacky unlisten $t }}
        set ::test::megolm_trust::Tags {}
        ::mg::down
    }

    # The latest <Sas> of ACC for TXN ("" any), its event dict, "" for none.
    proc lastSas {acc {txn ""}} {
        variable Sas
        set out ""
        foreach s $Sas {
            lassign $s a ev
            if {$a ne $acc} continue
            if {$txn ne "" && [dict get $ev -txn] ne $txn} continue
            set out $ev
        }
        return $out
    }
    proc stage {acc txn} {
        set ev [lastSas $acc $txn]
        expr {$ev eq "" ? "" : [dict get $ev -stage]}
    }

    # ACC's trust of PEER's Megolm device DEV.
    proc megolmTrust {acc peer dev} {
        foreach d [[::mg::c $acc] matrix devices -mxid [::mg::userId $peer]] {
            if {[dict get $d device_id] eq $dev} { return [dict get $d trust] }
        }
        return ""
    }
    # ACC's OMEMO view of PEER's device ODEV: {trust verified}.
    proc omemoTrust {acc peer odev} {
        foreach d [tacky omemo trust_list -acc $acc -jid $peer] {
            if {[dict get $d device] == $odev} { return [list [dict get $d trust] [dict get $d verified]] }
        }
        return ""
    }

    # A finished SAS from mga to mgb's device; {txnA emojiA emojiB}.
    proc sas {} {
        variable A
        variable B
        set bdev [::mg::ownDevice $B]
        set r [::mg::call [::mg::c $A] matrix verify_user -mxid [::mg::userId $B] -device $bdev]
        if {[lindex $r 0] ne "ok"} { error "verify_user: $r" }
        set txn [dict get [lindex $r 1] txn]
        ::mg::waitUntil {[stage $B $txn] eq "requested"}
        ::mg::call [::mg::c $B] matrix sas_accept -txn $txn
        ::mg::waitUntil {[stage $A $txn] eq "keys" && [stage $B $txn] eq "keys"}
        set ea [dict get [lastSas $A $txn] -emoji]
        set eb [dict get [lastSas $B $txn] -emoji]
        ::mg::call [::mg::c $A] matrix sas_match -txn $txn
        ::mg::call [::mg::c $B] matrix sas_match -txn $txn
        ::mg::waitUntil {[stage $A $txn] eq "done" && [stage $B $txn] eq "done"}
        list $txn $ea $eb
    }

    set common {
        -constraints {withServer megolm}
        -setup { ::test::megolm_trust::up }
        -cleanup { ::test::megolm_trust::down }
    }

    test megolm-trust-binding-item {§8.3: mga's item carries <omemo/> naming its OMEMO device, with sig and ed-sig} \
        {*}$common -body {
            variable A
            set it [dict get [::mg::deviceItems $A $A] [::mg::ownDevice $A]]
            set o [dict get $it omemo]
            list [expr {[::mg::attr $o device] == [tacky omemo device_id -acc $A]}] \
                [expr {[::mg::attr $o sig] ne ""}] [expr {[::mg::attr $o ed-sig] ne ""}]
        } -result {1 1 1}

    test megolm-trust-sas {§8.1: SAS between mga's and mgb's devices: the same seven emoji on both, both match, both done, each the other's device verified} \
        {*}$common -body {
            variable A
            variable B
            lassign [sas] txn ea eb
            ::mg::settle 1000
            list [llength $ea] [expr {$ea eq $eb}] \
                [megolmTrust $A $B [::mg::ownDevice $B]] [megolmTrust $B $A [::mg::ownDevice $A]] \
                [llength [lmap t [::mg::toDeviceOut $A] { if {[string match m.key.verification.* [dict get $t type]] || [dict get $t type] eq "m.room.encrypted"} { set t } else continue }]]
        } -match glob -result {7 1 verified verified [1-9]*}

    test megolm-trust-sas-in-the-chat {§8.1: in the Megolm 1:1 (one message each way), verify_user -mxid with no device runs SAS as events of the chat: mgb accepts, the same seven emoji on both, both match, both done, each the other's device verified} \
        {*}$common -body {
            variable A
            variable B
            set r [::mg::call [::mg::c $A] matrix verify_user -mxid [::mg::userId $B]]
            if {[lindex $r 0] ne "ok"} { error "verify_user: $r" }
            # Both sides name it by the request's event id once it is in
            # the chat: each side's own <Sas> are followed, not the txn
            # verify_user answered.
            ::mg::waitUntil {[set eb [lastSas $B]] ne "" && [dict get $eb -stage] eq "requested"}
            set tb [dict get [lastSas $B] -txn]
            ::mg::call [::mg::c $B] matrix sas_accept -txn $tb
            ::mg::waitUntil {[dict getdef [lastSas $A] -stage ""] in {keys cancelled}
                && [dict getdef [lastSas $B] -stage ""] in {keys cancelled}}
            set ea [lastSas $A]
            set eb [lastSas $B]
            set ta [dict get $ea -txn]
            set out [list [dict get $ea -stage] [dict get $eb -stage] [dict getdef $ea -reason ""] [dict getdef $eb -reason ""] \
                [llength [dict get $ea -emoji]] [expr {[dict get $ea -emoji] eq [dict get $eb -emoji]}] \
                [string match {$*} $tb]]
            ::mg::call [::mg::c $A] matrix sas_match -txn $ta
            ::mg::call [::mg::c $B] matrix sas_match -txn $tb
            ::mg::waitUntil {[stage $A $ta] eq "done" && [stage $B $tb] eq "done"}
            ::mg::settle 1000
            lappend out [megolmTrust $A $B [::mg::ownDevice $B]] [megolmTrust $B $A [::mg::ownDevice $A]]
        } -result {keys keys {} {} 7 1 1 verified verified}

    test megolm-trust-sas-declined {§8.1: mgb declines mga's to-device request (sas_cancel, m.user): mga's own verification leaves its wait, cancelled m.user, both told by <Sas>} \
        {*}$common -body {
            variable A
            variable B
            set r [::mg::call [::mg::c $A] matrix verify_user -mxid [::mg::userId $B] -device [::mg::ownDevice $B]]
            if {[lindex $r 0] ne "ok"} { error "verify_user: $r" }
            set txn [dict get [lindex $r 1] txn]
            ::mg::waitUntil {[stage $B $txn] eq "requested"}
            ::mg::call [::mg::c $B] matrix sas_cancel -txn $txn
            ::mg::waitUntil {[stage $A $txn] eq "cancelled"} 15000
            list [stage $B $txn] [dict get [lastSas $B $txn] -reason] [stage $A $txn] [dict get [lastSas $A $txn] -reason]
        } -result {cancelled m.user cancelled m.user}

    test megolm-trust-sas-declined-in-the-chat {§8.1: in the Megolm 1:1, mgb declines mga's request (sas_cancel): mga's verification leaves its wait, cancelled m.user} \
        {*}$common -body {
            variable A
            variable B
            set r [::mg::call [::mg::c $A] matrix verify_user -mxid [::mg::userId $B]]
            if {[lindex $r 0] ne "ok"} { error "verify_user: $r" }
            set ta [dict get [lindex $r 1] txn]
            ::mg::waitUntil {[set eb [lastSas $B]] ne "" && [dict get $eb -stage] eq "requested"}
            set tb [dict get [lastSas $B] -txn]
            ::mg::call [::mg::c $B] matrix sas_cancel -txn $tb
            ::mg::waitUntil {[stage $A $ta] eq "cancelled"} 15000
            list [stage $B $tb] [stage $A $ta] [dict get [lastSas $A $ta] -reason]
        } -result {cancelled cancelled m.user}

    test megolm-trust-sas-verifies-omemo {§8.3: the finished SAS makes mgb's bound OMEMO device verified on mga's side, and mga's on mgb's} \
        {*}$common -body {
            variable A
            variable B
            set oa [tacky omemo device_id -acc $A]
            set ob [tacky omemo device_id -acc $B]
            set before [omemoTrust $A $B $ob]
            sas
            ::mg::waitUntil {[lindex [omemoTrust $A $B $ob] 1] == 1 && [lindex [omemoTrust $B $A $oa] 1] == 1} 15000
            list [lindex $before 1] [omemoTrust $A $B $ob] [omemoTrust $B $A $oa]
        } -result {0 {trusted 1} {trusted 1}}

    test megolm-trust-omemo-verifies-megolm {§8.3: mga verifies mgb's OMEMO device by hand (its fingerprint compared): mgb's bound Megolm device is verified on mga's side} \
        {*}$common -body {
            variable A
            variable B
            set ob [tacky omemo device_id -acc $B]
            set bdev [::mg::ownDevice $B]
            set before [megolmTrust $A $B $bdev]
            wait_call tacky omemo trust -acc $A -jid $B -device $ob -state trusted
            ::mg::waitUntil {[megolmTrust $A $B $bdev] eq "verified"} 15000
            list $before [megolmTrust $A $B $bdev]
        } -result {unverified verified}

    test megolm-trust-blocked-crosses {§8.3: mga blocks mgb's Megolm device: mgb's bound OMEMO device is untrusted on mga's side} \
        {*}$common -body {
            variable A
            variable B
            set ob [tacky omemo device_id -acc $B]
            tacky matrix trust -acc $A -mxid [::mg::userId $B] -device [::mg::ownDevice $B] -trust blocked
            ::mg::waitUntil {[lindex [omemoTrust $A $B $ob] 0] eq "untrusted"} 15000
            lindex [omemoTrust $A $B $ob] 0
        } -result untrusted

    test megolm-trust-blind-is-not-verified {§8.3: OMEMO blind trust of mgb's device verifies nothing on the Megolm side} \
        {*}$common -body {
            variable A
            variable B
            set ob [tacky omemo device_id -acc $B]
            set bdev [::mg::ownDevice $B]
            wait_call tacky omemo trust -acc $A -jid $B -device $ob -state trusted -blind 1
            ::mg::settle 3000
            megolmTrust $A $B $bdev
        } -result unverified
}

namespace delete ::test::megolm_trust
cleanupTests
