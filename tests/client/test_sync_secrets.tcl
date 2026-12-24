# What the Matrix module makes when the sync store's secret tier is "read and
# empty" (blocked 0) though another device's entry is there: its signer is one
# the user has not verified while another device is, so pte_seal refuses it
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
# Today's results, by whether the entry is refused (1) or merely not readable
# yet (0, which is right in every line). MUST NOT: refused/knows-none makes new
# seeds and a backup, which then replace c's own; refused/off makes a backup
# over the user's "off" and turns c's back on.
set ::sec::today {
    0 {
        knows {c-backup 1 tier 1/0/1 seeds 0 gw c backups 0 cur 1 c-keeps 1 same 1 old-seeds 1}
        knows-none {c-backup 1 tier 1/0/1 seeds 0 gw none backups 0 cur {} c-keeps 1 same 1 old-seeds 1}
        off {e-state ready made 0 off off cur {} tier 1/0/1 e-state waiting made 0 cur {} c-state off}
    }
    1 {
        knows {c-backup 1 tier 1/0/0 seeds 0 gw c backups 0 cur 1 c-keeps 1 same 1 old-seeds 1}
        knows-none {c-backup 1 tier 1/0/0 seeds 1 gw e backups 1 cur 2 c-keeps 0 same 1 old-seeds 0}
        off {e-state ready made 0 off off cur {} tier 1/0/0 e-state ready made 1 cur 2 c-state ready}
    }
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
    } -result [dict get $::sec::today $verified $gw]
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
  } -result [dict get $::sec::today $verified off]
}
