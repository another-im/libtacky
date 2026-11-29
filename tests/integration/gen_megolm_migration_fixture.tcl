# Writes the store test_megolm_migration.tcl opens: a device of the
# matrix-e2e/0 code (libtacky develop 09a7f683 and earlier) on the account
# mgmig@example.local, registered with the fake gateway of
# test_matrix_gateway.tcl, an Olm session with @bob:matrix.org's device,
# Megolm sessions both ways, bob's device verified by hand, and a few rows
# of the DM. Not a suite (run.tcl's suites are test_*.tcl): run it by name,
# on a tree that still has the matrix-e2e/0 device, against a rig:
#
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration \
#     integration/gen_megolm_migration_fixture.tcl
#
# It writes tests/integration/fixtures/megolm-migration/ (the store's
# directories) and its manifest.tcl (what the store holds, as the old code
# reported it).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

set here [file dirname [file normalize [info script]]]
set out [file join $here fixtures megolm-migration]

# The old suite's gateway and bob, on mgmig instead of romeo; its tests
# are not run (its namespace's own `test` swallows them), its namespace
# kept.
namespace eval ::test::mx_int { proc test {args} {} }
set f [open [file join $here test_matrix_gateway.tcl]]
set text [read $f]
close $f
set text [string map {romeo mgmig "namespace delete ::test::mx_int" "" cleanupTests ""} $text]

# Every store of the run is under OUT: config, data and cache directories,
# as a host keeps them, not transient.
proc server_tacky {args} {
    global out
    file delete -force $out
    file mkdir [file join $out data] [file join $out cache]
    tacky_init -transient 0 -config-dir $out -data-dir [file join $out data] \
        -cache-dir [file join $out cache] -media-backend remote {*}[server_args backend] {*}$args
    tacky setting set -key messages_from_strangers -value 1
}

eval $text

namespace eval ::test::mx_int {
    ::tcltest::test megolm-migration-fixture {the matrix-e2e/0 device's store, written for test_megolm_migration.tcl} \
        -constraints withServer -body {
            variable G
            variable ROMEO
            bringUp
            set acc [tacky client $ROMEO]
            # Writes and reads: both Megolm sessions, the Olm session.
            $acc message send -chat [bobJid] -body "wherefore art thou"
            until { bodies $acc [bobJid] } [list "wherefore art thou" "echo: wherefore art thou"]
            $acc message send -chat [bobJid] -body "parting is such sweet sorrow"
            until { llength [bodies $acc [bobJid]] } 4
            # Bob's device verified by hand: a trust decision to keep.
            tacky matrix trust -acc $ROMEO -mxid $::test::mx_int::BOB -device BOBDEVICEX -trust verified
            set own [$acc matrix own_keys]
            set devs [lmap d [$acc matrix devices -mxid $::test::mx_int::BOB] {
                list [dict get $d device_id] [dict get $d ed25519] [dict get $d trust] }]
            set rows [lmap r [rows $acc [bobJid]] { list [dict get $r body] [dict get $r encryption] [dict get $r sender_fp] }]
            set m [open [file join $::out manifest.tcl] w]
            puts $m "# Written by gen_megolm_migration_fixture.tcl on [clock format [clock seconds] -gmt 1] (old code)."
            puts $m [list set ::fixture::account $ROMEO]
            puts $m [list set ::fixture::own $own]
            puts $m [list set ::fixture::gateway [gw]]
            puts $m [list set ::fixture::bob $::test::mx_int::BOB]
            puts $m [list set ::fixture::bobJid [bobJid]]
            puts $m [list set ::fixture::bobDevices $devs]
            puts $m [list set ::fixture::rows $rows]
            puts $m [list set ::fixture::room [dict get $G room]]
            close $m
            list [llength $rows] [lindex [lindex $devs 0] 2] [expr {[dict get $own device_id] ne ""}]
        } -cleanup {
            # Closed as a host closes, the store flushed; the gateway's
            # subscription is the server's and stays out of the store's
            # concern.
            catch {
                set acc [tacky client mgmig@example.local]
                if {[$acc roster subscription -jid [gw]] ne ""} { $acc roster remove -jid [gw] }
            }
            catch {server_tacky_destroy}
            componentDown
            httpDown
            file delete -force [file join $::out cache]
        } -result {4 verified 1}
}

namespace delete ::test::mx_int
cleanupTests
