package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::core::keyring

# The typed layer over the keyring (tacky/core/keyring.tcl,
# package tacky::core::keyring) as Tacky loads it: the checks it makes before a
# document reaches the crate, each refused with the extension's own
# -errorcode {TACKY tacky::core::keyring::native 1 ARG} and nothing written, and the file's
# whole life through the procedures storage.tcl calls. The extension's own
# suite (ext/core/tests/test_keyring.tcl) drives the crate
# through every secret kind; storage's suites drive these procedures only
# with arguments storage has already checked, so a refusal here is the one
# place they are seen.

proc kl_dir {} {
    return [file tempdir tacky-keyring-layer]
}

# {errorcode message} of a script that raised, or "ok".
proc kl_refusal {script} {
    if {[catch {uplevel 1 $script} msg opts]} {
        return [list [dict get $opts -errorcode] $msg]
    }
    return ok
}

test keyring-layer-refuses-a-secret-it-cannot-spell \
    {a secret that is not a dict with a known kind, or a device kind without a 32-byte key, is ARG before the crate sees it, and no file is written} \
    -setup {
        set dir [kl_dir]
        set keys [file join $dir a.keys]
    } -cleanup {
        file delete -force $dir
    } -body {
        list \
            [kl_refusal {::tacky::core::keyring::new $keys "\{"}] \
            [kl_refusal {::tacky::core::keyring::new $keys {secret x}}] \
            [kl_refusal {::tacky::core::keyring::new $keys {kind token secret x}}] \
            [kl_refusal {::tacky::core::keyring::new $keys {kind pin_device secret 1234}}] \
            [kl_refusal {::tacky::core::keyring::unwrap $keys [dict create kind device device [string repeat k 31]]}] \
            [file exists $keys]
    } -result [list \
        {{TACKY tacky::core::keyring::native 1 ARG} {secret: expected a dict with a kind}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {secret: expected a dict with a kind}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {secret: unknown kind "token": expected passphrase, pin, device, pin_device}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {secret: a pin_device secret needs its device key}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {secret: the device key is 32 bytes, got 31}} \
        0]

test keyring-layer-refuses-arguments-out-of-shape \
    {a dek that is not 32 bytes, a slot that is not one, a count that is not one and a flag that is not a boolean are ARG, and the keyring is left as it was} \
    -setup {
        set dir [kl_dir]
        set keys [file join $dir b.keys]
        set pass [dict create kind passphrase secret layerpw]
        set dek [::tacky::core::keyring::new $keys $pass]
    } -cleanup {
        file delete -force $dir
    } -body {
        list \
            [kl_refusal {::tacky::core::keyring::set_slot $keys {kind pin secret 1234} [string range $dek 0 30]}] \
            [kl_refusal {::tacky::core::keyring::clear_slot $keys pin_device}] \
            [kl_refusal {::tacky::core::keyring::set_autolock $keys -1}] \
            [kl_refusal {::tacky::core::keyring::set_autolock $keys soon}] \
            [kl_refusal {::tacky::core::keyring::set_pending_rekey $keys maybe}] \
            [kl_refusal {::tacky::core::keyring::random 1.5}] \
            [kl_refusal {::tacky::core::keyring::argon2id pw [string repeat s 16] 64 2 -1}] \
            [kl_refusal {::tacky::core::keyring::set_autolock $keys 60 [string range $dek 0 30]}] \
            [kl_refusal {::tacky::core::keyring::clear_slot $keys pin $dek $dek}] \
            [::tacky::core::keyring::info $keys]
    } -result [list \
        {{TACKY tacky::core::keyring::native 1 ARG} {set_slot: the dek is 32 bytes, got 31}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {clear_slot: unknown slot "pin_device": expected passphrase, pin, device}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {seconds: expected a non-negative integer, got "-1"}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {seconds: expected a non-negative integer, got "soon"}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {set_pending_rekey: expected a boolean, got "maybe"}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {n: expected a non-negative integer, got "1.5"}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {p: expected a non-negative integer, got "-1"}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {set_autolock: the dek is 32 bytes, got 31}} \
        {{TACKY tacky::core::keyring::native 1 ARG} {clear_slot: expected at most one dek}} \
        {slots passphrase hardware {} autolock 0 pending_rekey 0}]

test keyring-layer-delete \
    {delete removes the keyring file, exists says so, and deleting what is gone is not an error} \
    -setup {
        set dir [kl_dir]
        set keys [file join $dir c.keys]
        ::tacky::core::keyring::new $keys [dict create kind passphrase secret layerpw]
    } -cleanup {
        file delete -force $dir
    } -body {
        set before [::tacky::core::keyring::exists $keys]
        ::tacky::core::keyring::delete $keys
        list $before [::tacky::core::keyring::exists $keys] [file exists $keys] \
            [kl_refusal {::tacky::core::keyring::delete $keys}]
    } -result {1 0 0 ok}

test keyring-layer-a-wrong-secret-is-named \
    {after a delete and a new keyring, the old passphrase is WRONG_SECRET, which storage tells apart from an argument error} \
    -setup {
        set dir [kl_dir]
        set keys [file join $dir d.keys]
        ::tacky::core::keyring::new $keys [dict create kind passphrase secret first]
        ::tacky::core::keyring::delete $keys
        ::tacky::core::keyring::new $keys [dict create kind passphrase secret second]
    } -cleanup {
        file delete -force $dir
    } -body {
        lindex [kl_refusal {::tacky::core::keyring::unwrap $keys [dict create kind passphrase secret first]}] 0 3
    } -result WRONG_SECRET


test keyring-layer-unwrap-answers-the-autolock-policy \
    {unwrap answers the dek and whether the delay is the one set with it: a delay set without the key is not, one set with it is (audit of 2026-10-08, S1)} \
    -setup {
        set dir [kl_dir]
        set keys [file join $dir e.keys]
        set pass [dict create kind passphrase secret layerpw]
        set dek [::tacky::core::keyring::new $keys $pass]
    } -cleanup {
        file delete -force $dir
    } -body {
        set r [list [dict keys [::tacky::core::keyring::unwrap $keys $pass]]]
        lappend r [expr {[dict get [::tacky::core::keyring::unwrap $keys $pass] dek] eq $dek}]
        lappend r [dict get [::tacky::core::keyring::unwrap $keys $pass] autolock_verified]
        ::tacky::core::keyring::set_autolock $keys 0
        ::tacky::core::keyring::set_autolock $keys 60
        lappend r [dict get [::tacky::core::keyring::unwrap $keys $pass] autolock_verified]
        ::tacky::core::keyring::set_autolock $keys 60 $dek
        lappend r [dict get [::tacky::core::keyring::unwrap $keys $pass] autolock_verified]
    } -result {{dek autolock_verified} 1 1 0 1}
