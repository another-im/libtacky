# The account's OpenPGP key by the sync store's secret tier (openpgp.tcl, "the
# account's other devices"), two whole clients verified with each other
# (three_harness.tcl): a made it, c gets it whenever OpenPGP is turned on there.
# protocols: omemo openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::threeharness

namespace eval ::oxs {
    variable LIST urn:xmpp:openpgp:0:public-keys
}
proc ::oxs::on {who {key openpgp_enabled} {value 1}} { [::three::cl $who] setting set -key $key -value $value }
proc ::oxs::has {who} { expr {[[::three::cl $who] ox fingerprint] eq $::oxs::Fpr} }
proc ::oxs::ensure {who} {
    set ::oxs::Said ""
    [::three::cl $who] ox ensure {set ::oxs::Said} {set ::oxs::Said}
    ::three::settle
    expr {$::oxs::Said eq $::oxs::Fpr ? "ok" : $::oxs::Said}
}
# What WHO published of the account's keys, by node.
proc ::oxs::published {who} {
    llength [lsearch -all -inline -index 1 [lsearch -all -inline -exact -index 0 $::three::Log $who] $::oxs::LIST*]
}
# The fingerprints on the account's list.
proc ::oxs::listed {} {
    xsearch [::three_pep item $::three::ACC $::oxs::LIST] pubkey-metadata -gather @v4-fingerprint
}
# a has the key, c is verified with it and holds the entry, OpenPGP off there.
proc ::oxs::ready {} {
    ::three::up a
    on a
    ::three::settle
    ::c ox ensure {list} {list}
    ::three::settle
    set ::oxs::Fpr [::c ox fingerprint]
    ::three::up c
    ::three::verify a c
    expr {[::three::got c secret openpgp-secret] ne "-"}
}

# c without the key and without the entry, OpenPGP off: a device installed anew.
proc ::oxs::fresh {} {
    ::three::down c
    ::dev_c destroy
    file delete -force -- [file join $::three::root c]
    foreach d {data cache} { file mkdir [file join $::three::root c $d] }
    ::three::up c
}

test ox-sync-turned-on-after-the-key-came {
    OpenPGP turned on once the entry is in the store: the key is here at once, never "on another device", `ensure` answers it, and nothing is published again
} {*}$::three::env -body {
    set out [::oxs::ready]
    ::oxs::on c
    lappend out [::oxs::has c] [dict get [::dev_c ox status] state]
    lappend out [::oxs::ensure c] [dict get [::dev_c ox status] state] [::oxs::published c] [::oxs::listed]
    lset out end [expr {[lindex $out end] eq $::oxs::Fpr}]
} -result {1 1 unpublished ok ready 0 1}

test ox-sync-turned-on-before-the-key-came {
    OpenPGP on before the user verified the two: the same
} {*}$::three::env -body {
    ::three::up a
    ::oxs::on a
    ::three::settle
    ::c ox ensure {list} {list}
    ::three::up c
    ::oxs::on c
    ::three::settle
    set ::oxs::Fpr [::c ox fingerprint]
    set out [list [::oxs::has c] [dict get [::dev_c ox status] state]]
    ::three::verify a c
    lappend out [::oxs::has c] [dict get [::dev_c ox status] state] [::oxs::ensure c]
} -result {0 elsewhere 1 ready ok}

test ox-sync-turned-on-offline {
    turned on with no connection: the key is here, and the next session has nothing to publish
} {*}$::three::env -body {
    ::oxs::ready
    ::three::down c
    ::oxs::on c
    set out [list [::oxs::has c]]
    ::three::up c
    lappend out [dict get [::dev_c ox status] state] [::oxs::published c]
} -result {1 ready 0}

test ox-sync-off-and-on-in-a-session {
    turned off and on again in one session, before the key was taken and after: it is here each time
} {*}$::three::env -body {
    ::oxs::ready
    set out {}
    foreach wait {0 1 1} {
        ::oxs::on c
        if {$wait} { ::three::settle }
        lappend out [::oxs::has c]
        ::oxs::on c openpgp_enabled 0
        ::three::settle
    }
    ::oxs::on c
    ::three::settle
    lappend out [::oxs::ensure c] [dict get [::dev_c ox status] state]
} -result {1 1 1 ok ready}

test ox-sync-for-delta-chat-alone {
    chatmail_enabled alone, which brings the module with it: the key is here as well
} {*}$::three::env -body {
    ::oxs::ready
    ::oxs::on c chatmail_enabled
    set out [list [::oxs::has c]]
    ::three::settle
    lappend out [dict get [::dev_c ox status] state] [::oxs::ensure c]
} -result {1 ready ok}

test ox-sync-beside-a-list-that-names-another-key {
    the account's list names another client's key by the time OpenPGP is turned on: the key of the store is taken and goes on the list beside it, as one restored with the backup code does; the other stays on the list
} {*}$::three::env -body {
    ::oxs::ready
    set other [string repeat AB 20]
    set out {}
    foreach how {store restore} {
        ::c ox backup -command {set ::oxs::Backup}
        ::three::settle
        ::three_pep put $::three::ACC $::oxs::LIST current [j public-keys-list -ns urn:xmpp:openpgp:0 {
            j pubkey-metadata -v4-fingerprint $other -date 2026-12-01T00:00:00Z
        }]
        ::three::down a
        if {$how eq "restore"} { ::oxs::fresh }
        ::oxs::on c
        ::three::settle
        if {$how eq "restore"} {
            lappend out [dict get [::dev_c ox status] state]
            ::dev_c ox restore -code [dict get $::oxs::Backup code]
            ::three::settle
        }
        lappend out [::oxs::has c] [dict get [::dev_c ox status] state] [lsort [lmap f [::oxs::listed] {
            if {$f eq $other} { string cat other } elseif {$f eq $::oxs::Fpr} { string cat ours } else { set f }
        }]]
        ::three::up a
    }
    set out
} -result {1 ready {other ours} elsewhere 1 ready {other ours}}
