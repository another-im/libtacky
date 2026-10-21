# The keyring commands' answers (ext/core/keyring.c, part of tacky::core) to
# what no file or directory can make the layers below it say: the codes the
# crate keeps for a panic caught at the boundary (PANIC) and one this file
# does not know (OTHER), an OK that hands back no buffer, and a lock the
# kernel refuses for a reason other than another holder (LOCK_IO, naming
# errno's message).
# Run under tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the real one (deps.mk test-core):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_keyring_faults.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# {errorcode message} of a script run under TACKY_FAULT=SPEC; {} when it
# did not raise.
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}

set tmp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set dir [file join $tmp tackykeyring-faults-[pid]]
file delete -force $dir
file mkdir $dir
set path [file join $dir none.keys]
set key [string repeat k 32]
set nonce [string repeat n 24]

puts "-- the typed calls"
check "the call answers when nothing is faulted" {[tacky::core::keyring::native::exists $path] == 0}
check "a panic below the boundary is PANIC" {[lindex [faulted tacky_keyring_exists=5 {tacky::core::keyring::native::exists $path}] 0] eq {TACKY tacky::core::keyring::native 5 PANIC}}
check "a code the binding does not know is OTHER, with its number" {[lindex [faulted tacky_keyring_exists=42 {tacky::core::keyring::native::exists $path}] 0] eq {TACKY tacky::core::keyring::native 42 OTHER}}
set r [faulted tacky_keyring_seal=0 {tacky::core::keyring::native::seal $key $nonce "" plain}]
check "OK with no buffer is a PANIC, never an empty answer" {[lindex $r 0] eq {TACKY tacky::core::keyring::native 5 PANIC} && [string match {*returned OK and no buffer*} [lindex $r 1]]}
check "and the call answers again once nothing is faulted" {[string length [tacky::core::keyring::native::seal $key $nonce "" plain]] == 21}
check "random that the library refuses is its code, no bytes" {[lindex [faulted tacky_keyring_random=5 {tacky::core::keyring::native::random 16}] 0] eq {TACKY tacky::core::keyring::native 5 PANIC} && [string length [tacky::core::keyring::native::random 16]] == 16}

puts "-- the profile lock"
set r [faulted flock=5 {tacky::core::keyring::native::lock_profile $dir}]
check "a lock the kernel refuses for another reason is LOCK_IO, naming it" {[lindex $r 0 3] eq "LOCK_IO" && [string match "cannot lock *: Input/output error" [lindex $r 1]]}
check "and holds nothing: the profile can be locked at once" {[catch {tacky::core::keyring::native::unlock_profile [tacky::core::keyring::native::lock_profile $dir]}] == 0}

file delete -force $dir
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
