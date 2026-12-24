# What the Matrix module makes when the sync store's secret tier holds another
# device's entry this one cannot take: its signer is one the user has not
# verified while another device is, so pte_seal refuses it
# (test_sync_three.tcl has how it comes to that). On matrix_fixture.tcl: c is
# the device that has the seeds and the backup, e the one that signs in.
# protocols: olm omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::olm
package require tacky::xmpp::matrix

testConstraint olmBinding [expr {!$::tacky::olm::standin::active}]
namespace eval ::sec {}
set ::sec::env [::mxg::makeEnv {} {
    set ::mxg::BackupOn 1
    set ::sec::publish $::tacky_sync::PUBLISH_MS
    set ::tacky_sync::PUBLISH_MS 0
    ::sec::verified {}
}]
# For the clients in WHO the device that signed (c) is one the user has not
# verified while another is: blind trust is over, so pte_seal refuses it. What
# OwnDeviceTrusted answers there, said outright (the fixture has two devices).
proc ::sec::verified {who} {
    set ::sec::Verified $who
    if {[info commands ::tacky_pte_seal::OwnDeviceTrustedReal] ne ""} return
    rename ::tacky_pte_seal::OwnDeviceTrusted ::tacky_pte_seal::OwnDeviceTrustedReal
    proc ::tacky_pte_seal::OwnDeviceTrusted {h acc dev} {
        foreach cl $::sec::Verified {
            if {[$h device_id] eq [$cl omemo device_id] && $dev eq [c omemo device_id]} { return 0 }
        }
        ::tacky_pte_seal::OwnDeviceTrustedReal $h $acc $dev
    }
}
proc ::sec::upE {} {
    set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
    e conn fire_ready 0
    ::mxg::pump
}
proc ::sec::made {cl} {
    set n 0
    foreach s [::mxg::sent $cl backup] {
        if {[xsearch $s -get @type] eq "set" && [xsearch $s backup version -get node] ne ""} { incr n }
    }
    return $n
}
proc ::sec::tier {cl} {
    set T [$cl sync tier secret]
    return [$T ready]/[$T failed]/[$T blocked matrix-secrets]
}
proc ::sec::master {cl} { lindex [dict getdef [$cl matrix XsignPublic] master ""] 0 }
proc ::sec::onGw {} {
    if {![dict exists $::mxg::Xsign $::mxg::ME]} { return none }
    set m [::mxg::M jget [dict get $::mxg::Xsign $::mxg::ME master] keys]
    set k [::mxg::M jval $m [lindex [::mxg::M jkeys $m] 0]]
    foreach cl {c e} { if {[sec::master $cl] eq $k} { return $cl } }
    return other
}
# What comes of it, by whether the entry is refused (1) or merely not readable
# yet (0): the same. Through 1.4.5 and 1.5.0-rc1 a refused one left the tier
# "read, nothing there" (blocked 0): with no master key at the gateway new seeds
# and a backup were made, which then replaced c's own, and over the user's "off"
# a backup was made and c's turned back on.
set ::sec::results {
    knows {c-backup 1 tier 1/0/1 seeds 0 gw c backups 0 cur 1 c-keeps 1 same 1 old-seeds 1}
    knows-none {c-backup 1 tier 1/0/1 seeds 0 gw none backups 0 cur {} c-keeps 1 same 1 old-seeds 1}
    off {e-state ready made 0 off off cur {} tier 1/0/1 e-state waiting made 0 cur {} c-state off}
}

foreach verified {0 1} {
  foreach gw {knows knows-none} {
    test sync-secrets-matrix-$verified-$gw \
        {e signs in beside c's seeds it cannot take, the key node showing the account's master key or none} {*}$::sec::env -constraints olmBinding -body {
        ::mxg::up c; ::mxg::pump
        set ma [::sec::master c]
        set out [list c-backup $::mxg::BkCur]
        if {$gw eq "knows-none"} { dict unset ::mxg::Xsign $::mxg::ME; set ::mxg::BkCur "" }
        ::sec::verified [if {$verified} {string cat e}]
        ::sec::upE
        lappend out tier [::sec::tier e] seeds [expr {[e matrix Get xsign] ne ""}] gw [::sec::onGw] backups [::sec::made e] cur $::mxg::BkCur
        # The entries meet: each takes the other's.
        ::mxg::syncTo e c secret matrix-secrets; ::mxg::pump
        lappend out c-keeps [expr {[::sec::master c] eq $ma}]
        ::mxg::syncTo c e secret matrix-secrets; ::mxg::pump
        lappend out same [expr {[::sec::master c] eq [::sec::master e]}] old-seeds [expr {[::sec::master e] eq $ma}]
    } -result [dict get $::sec::results $gw]
  }
  test sync-secrets-backup-off-$verified \
        {c turns the key backup off while e, which has the seeds, is away; e signs in and cannot take the entry that says so} {*}$::sec::env -constraints olmBinding -body {
        ::mxg::up c; ::mxg::pump
        ::sec::verified [if {$verified} {string cat e}]
        ::sec::upE
        ::mxg::syncTo c e secret matrix-secrets; ::mxg::pump
        set out [list e-state [dict get [e matrix backup_status] state] made [::sec::made e]]
        e conn fire_disconnect gone
        c matrix backup_disable; ::mxg::pump
        lappend out off [dict get [c matrix backup_status] state] cur $::mxg::BkCur
        ::sec::upE
        lappend out tier [::sec::tier e] e-state [dict get [e matrix backup_status] state] made [::sec::made e] cur $::mxg::BkCur
        ::mxg::syncTo e c secret matrix-secrets; ::mxg::pump
        lappend out c-state [dict get [c matrix backup_status] state]
  } -result [dict get $::sec::results off]
}

# KNOWN, left as it is (docs/protocol/sync-0.md section 4): the session that meets
# the refused entry makes nothing, but puts e's own older copy (backup on) over
# it, so the next one reads that and makes a backup over the user's "off". It
# takes a device not verified having written in that very bucket, and the one
# that wrote "off" away between the two sessions: back, its newer word wins.
test sync-secrets-backup-off-a-session-later \
    {MUST NOT, and does: e, away while c turned the backup off, makes one unasked at its second session, c not having been there in between} {*}$::sec::env -constraints olmBinding -body {
        ::mxg::up c; ::mxg::pump
        ::sec::verified e
        ::sec::upE
        ::mxg::syncTo c e secret matrix-secrets; ::mxg::pump
        e conn fire_disconnect gone
        c matrix backup_disable; ::mxg::pump
        set out {}
        foreach session {1 2} {
            ::sec::upE
            lappend out [::sec::tier e] [dict get [e matrix backup_status] state] made [::sec::made e]
            e conn fire_disconnect gone
        }
        set out
    } -result {1/0/1 waiting made 0 1/0/0 ready made 1}
