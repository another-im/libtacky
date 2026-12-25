# megolm/0 identities and public keys on a real server (docs/protocol/
# megolm-0.md §1, §2, §4): two libtacky devices, mga and mgb, no gateway.
#
#   megolm-keys-item          §2.1 the device's item on its own PEP node:
#                             item id = id = device_id = §1.2 of its full
#                             JID and Ed25519; user_id = §1.1; the
#                             self-signature and the fallback key verify
#   megolm-keys-open          §2 the node is open: a stranger reads it
#   megolm-keys-cross-signing §2.2 the cross-signing item: self-signing and
#                             user-signing signed by the master, the device
#                             signed by the self-signing key (made once the
#                             account first uses Megolm: the case turns a
#                             chat with mgb on)
#   megolm-keys-read-by-peer  §2.3 the peer reads the node and knows the
#                             device as (user id, device id, Ed25519, Curve25519)
#   megolm-keys-notify        §2 the device advertises megolm/0+notify
#   megolm-keys-no-pool       §4.1 without the server's claim service no
#                             #otk pool is published, and a claim to the bare
#                             JID is service-unavailable
#   megolm-keys-server-claim  §4.1 with it (claimRig: L1's module): a pool
#                             of fifty, a claim to the bare JID answers one
#                             key and retracts it
#   megolm-keys-live-claim    §4.2 a claim to the full JID answers a fresh
#                             one-time key signed by the device, never
#                             published; a claim for another device id is
#                             not answered with a key
#   megolm-keys-live-claim-limit  §4.2 over ten a minute from one bare JID:
#                             the fallback key
#   megolm-keys-fallback-offline  §4.3 a first message to an offline device
#                             goes under its fallback key and is read at its
#                             next sign-in
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_keys {
    variable A mga@example.local
    variable B mgb@example.local
    variable C mgc@example.local

    proc up {args} {
        variable A
        variable B
        foreach acc [list $A $B {*}$args] { ::mg::purge $acc }
        server_tacky
        foreach acc [list $A $B {*}$args] { ::mg::account $acc }
        if {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            server_befriend $A $B
        }
        server_resend_presence $A $B
    }

    # The claim iq to TO for device DEV, as ACC's client sends it: the answer.
    proc claim {acc to dev} {
        lindex [::mg::call [::mg::c $acc] iq request -type get -to $to \
            -payload [j claim -ns $::mg::NS { j key -device $dev }]] 1
    }
    proc keyOf {answer} {
        set cl [lindex [xsearch $answer claim -ns $::mg::NS] 0]
        if {$cl eq ""} { return "" }
        lindex [xsearch $cl key] 0
    }

    set common {
        -constraints {withServer megolm}
        -setup { ::test::megolm_keys::up }
        -cleanup { ::mg::down }
    }

    test megolm-keys-item {§2.1: mga's item on its node is the device of its full JID and Ed25519, its user id the JID's, its self-signature and fallback key verify} \
        {*}$common -body {
            variable A
            set own [::mg::own $A]
            set dev [dict get $own device_id]
            set full [[::mg::c $A] conn bound_jid]
            set it [dict get [::mg::deviceItems $A $A] $dev]
            set keys [dict get $it keys]
            set uid [::mg::userId $A]
            set ed [::mg::M jval $keys keys ed25519:$dev]
            list [expr {$dev eq [::mg::deviceId $A [jid resource $full] $ed]}] \
                [expr {[dict get $it attr] eq $dev && [::mg::M jval $keys device_id] eq $dev}] \
                [expr {[::mg::M jval $keys user_id] eq $uid}] [expr {[dict get $own mxid] eq $uid}] \
                [expr {$ed eq [dict get $own ed25519]}] \
                [expr {[::mg::M jval $keys keys curve25519:$dev] eq [dict get $own curve25519]}] \
                [expr {![catch {::mg::M check_device_keys $keys $uid $dev}]}] \
                [expr {[llength [::mg::M jkeys [dict get $it fallback]]] == 1
                    && [string match signed_curve25519:* [lindex [::mg::M jkeys [dict get $it fallback]] 0]]
                    && ![catch {::mg::M check_key_object [::mg::M jget [dict get $it fallback] \
                        [lindex [::mg::M jkeys [dict get $it fallback]] 0]] $uid $dev $ed}]}]
        } -result {1 1 1 1 1 1 1 1}

    test megolm-keys-open {§2: the node is open: mgc, no contact of mga, reads mga's device item} \
        -constraints {withServer megolm} -setup { ::test::megolm_keys::up mgc@example.local } -cleanup { ::mg::down } -body {
            variable A
            variable C
            set dev [::mg::ownDevice $A]
            dict exists [::mg::deviceItems $C $A] $dev
        } -result 1

    test megolm-keys-cross-signing {§2.2: the cross-signing item's self-signing and user-signing keys are signed by its master, and mga's device by the self-signing key} \
        {*}$common -body {
            variable A
            variable B
            set uid [::mg::userId $A]
            # An account with no Megolm chat, no gateway, no second device
            # and no cross-signing keys does not read its sealed lists and
            # makes no keys (matrix InUse): a first Megolm chat does. Alone
            # on a fresh server the case waited for nothing; it passed only
            # after a suite that left Megolm chats of mga in the archive.
            ::mg::on $A $B
            ::mg::waitUntil {[dict get [::mg::own $A] cross_signing_ready]}
            set xs ""
            foreach it [::mg::items $A $A] {
                if {[dict get $it id] eq "cross-signing"} { set xs [dict get $it payload] }
            }
            if {$xs eq ""} { error "no cross-signing item" }
            set master [::mg::M jparse [::mg::text [::mg::kid $xs master]]]
            set self [::mg::M jparse [::mg::text [::mg::kid $xs self-signing]]]
            set user [::mg::M jparse [::mg::text [::mg::kid $xs user-signing]]]
            set dev [::mg::ownDevice $A]
            set keys [dict get [dict get [::mg::deviceItems $A $A] $dev] keys]
            set mpub [::mg::M check_csk $master $uid master]
            list [expr {[llength [::mg::M check_chain $master $self $keys $uid]] > 0}] \
                [expr {![catch {::mg::M check_csk $user $uid user_signing}]
                    && [::mg::M verify_json $user $uid ed25519:$mpub $mpub]}] \
                [expr {[lindex [::mg::M jkeys [::mg::M jget $master keys]] 0] eq "ed25519:[dict get [::mg::own $A] master_key]"}]
        } -result {1 1 1}

    test megolm-keys-read-by-peer {§2.3: mgb reads mga's node and knows its device by mga's user id, with the published keys} \
        {*}$common -body {
            variable A
            variable B
            set own [::mg::own $A]
            set uid [::mg::userId $A]
            set dev [dict get $own device_id]
            set seen {}
            # The node read for the chat's state (§2.3: before a first send).
            catch {[::mg::c $B] matrix state -jid $A}
            ::mg::waitUntil {[llength [set seen [lsearch -inline -all -index 1 \
                [lmap d [[::mg::c $B] matrix devices -mxid $uid] { list [dict get $d mxid] [dict get $d device_id] [dict get $d ed25519] [dict get $d curve25519] }] $dev]]] == 1}
            lindex $seen 0
        } -match glob -result [list @mga:example.local * * *]

    test megolm-keys-notify {§2: mga's caps carry megolm/0+notify, as mgb sees them} \
        {*}$common -body {
            variable A
            variable B
            set own [jid resource [[::mg::c $A] conn bound_jid]]
            ::mg::waitUntil {[dict exists [[::mg::c $B] presence resources -jid $A] $own]}
            set info [dict get [[::mg::c $B] presence resources -jid $A] $own client]
            ::mg::waitUntil {[dict exists [set info [dict get [[::mg::c $B] presence resources -jid $A] $own client]] features]}
            expr {"$::mg::NS+notify" in [dict get $info features]}
        } -result 1

    test megolm-keys-no-pool {§4.1: with no claim service on the server, mga publishes no #otk pool, and a claim to its bare JID is service-unavailable} \
        -constraints {withServer megolm noClaimRig} -setup { ::test::megolm_keys::up } -cleanup { ::mg::down } -body {
            variable A
            variable B
            ::mg::settle 2000
            set pool [::mg::items $B $A $::mg::OTK]
            set ans [claim $B $A [::mg::ownDevice $A]]
            list [expr {[lindex $pool 0] eq "error" || [llength $pool] == 0}] [::mg::errorOf $ans]
        } -result {1 service-unavailable}

    test megolm-keys-server-claim {§4.1: the server's claim service: mga keeps fifty keys in #otk; a claim to the bare JID answers one of them, signed, and retracts it; mga tops up} \
        -constraints {withServer megolm claimRig} -setup { ::test::megolm_keys::up } -cleanup { ::mg::down } -body {
            variable A
            variable B
            set dev [::mg::ownDevice $A]
            set uid [::mg::userId $A]
            set ed [dict get [::mg::own $A] ed25519]
            ::mg::waitUntil {[llength [::mg::items $B $A $::mg::OTK]] >= 50} 120000
            puts "megolm-keys-server-claim: the pool of $A at 50 [expr {[clock milliseconds] - $::mg::EnabledAt($A)}] ms after its account was enabled"
            set ids [lmap it [::mg::items $B $A $::mg::OTK] { dict get $it id }]
            set k [keyOf [claim $B $A $dev]]
            # The pool item's id is <device>.<key id>, the key id with or
            # without its algorithm.
            set kid [::mg::attr $k id]
            set item "$dev.$kid"
            foreach cand [list "$dev.$kid" "$dev.[lindex [split $kid :] end]"] {
                if {$cand in $ids} { set item $cand }
            }
            set after [lmap it [::mg::items $B $A $::mg::OTK] { dict get $it id }]
            list [expr {$item in $ids}] [expr {$item ni $after}] [::mg::attr $k fallback] \
                [expr {![catch {::mg::M check_key_object [::mg::M jparse [::mg::text $k]] $uid $dev $ed}]}]
        } -result {1 1 0 1}

    test megolm-keys-live-claim {§4.2: mgb's claim to mga's full JID answers a fresh signed one-time key that is on no node; a claim there for another device id gets no key} \
        {*}$common -body {
            variable A
            variable B
            set dev [::mg::ownDevice $A]
            set uid [::mg::userId $A]
            set ed [dict get [::mg::own $A] ed25519]
            set full [[::mg::c $A] conn bound_jid]
            set k1 [keyOf [claim $B $full $dev]]
            set k2 [keyOf [claim $B $full $dev]]
            set other [claim $B $full AAAAAAAAAAAAAAAA]
            set pool [::mg::items $B $A $::mg::OTK]
            set pooled [expr {[lindex $pool 0] eq "error" ? {} : [lmap it $pool { dict get $it id }]}]
            set kid [::mg::attr $k1 id]
            list [::mg::attr $k1 device] [string match signed_curve25519:* $kid] [::mg::attr $k1 fallback] \
                [expr {![catch {::mg::M check_key_object [::mg::M jparse [::mg::text $k1]] $uid $dev $ed}]}] \
                [expr {[::mg::text $k1] ne [::mg::text $k2]}] [expr {"$dev.$kid" ni $pooled}] \
                [expr {[keyOf $other] eq "" || [llength [xsearch [lindex [xsearch $other claim -ns $::mg::NS] 0] missing]] > 0}]
        } -match glob -result {* 1 0 1 1 1 1}

    test megolm-keys-live-claim-limit {§4.2: over ten live claims a minute from one bare JID are answered with the fallback key of mga's item} \
        {*}$common -body {
            variable A
            variable B
            set dev [::mg::ownDevice $A]
            set full [[::mg::c $A] conn bound_jid]
            set fb [dict get [dict get [::mg::deviceItems $B $A] $dev] fallback]
            set fbKey [::mg::M jval $fb [lindex [::mg::M jkeys $fb] 0] key]
            set flags {}
            for {set i 0} {$i < 12} {incr i} {
                set k [keyOf [claim $B $full $dev]]
                lappend flags [::mg::attr $k fallback]
            }
            set last [::mg::M jval [::mg::M jparse [::mg::text $k]] key]
            list [lrange $flags 0 9] [lrange $flags 10 end] [expr {$last eq $fbKey}]
        } -result {{0 0 0 0 0 0 0 0 0 0} {1 1} 1}

    # notOpenfire: Openfire 5.1.2 archives only messages with a
    # <body/> (its monitoring plugin's ArchiveInterceptor) and its
    # rig's offline store is off (with_openfire.sh), so the bodiless
    # to-device room key never reaches a session that was away.
    test megolm-keys-fallback-offline {§4.3: mgb's first Megolm message to mga while mga is offline goes under mga's fallback key (no live claim possible), and mga reads it at its next sign-in} \
        {*}$common -constraints {withServer megolm notPlainOpenfire} -body {
            variable A
            variable B
            set dev [::mg::ownDevice $A]
            tacky account disable -acc $A
            ::mg::waitUntil {![[::mg::c $B] presence is_online -jid $A]} 20000
            set r [::mg::on $B $A]
            set text [::mg::say "while you were away"]
            [::mg::c $B] message send -chat $A -body $text
            ::mg::waitUntil {[llength [::mg::toDeviceOut $B]] > 0} 20000
            # A claim to the bare JID (§4.1, answered service-unavailable
            # without the service) may go; none to a full JID can.
            set claims [lsearch -all -inline -regexp [::mg::wire $B out "*<claim*$::mg::NS*"] {to=['"][^'"/]+/}]
            tacky account enable -acc $A
            set row [::mg::waitRow $A $B $text 40000]
            list [lindex $r 0] [llength $claims] [dict get $row encryption] [dict get $row unreadable]
        } -result {ok 0 matrix {}}
}

namespace delete ::test::megolm_keys
cleanupTests
