# Test of the keyring part of the core extension (ext/core/keyring.c, the
# commands ::tacky::core::keyring::native::*, the extension tackykeyring
# until 2026-10-07) under tclsh 9 and of the typed Tcl layer over it
# (tacky/core/keyring.tcl, package tacky::core::keyring).
# No tcltest (its 9.1 package is broken on this machine, see tests/run.tcl);
# plain asserts like the sibling suites.
#
# Covered: the command surface and its arity, the errorcode shape, the
# keyring file through every secret kind (new, unwrap, a wrong secret,
# set_slot, clear_slot and the last slot, autolock, pending_rekey, exists,
# delete), the primitives the sealed backup is built from (argon2id
# determinism and a known answer, seal/open and a tampered box, random), the
# Tcl layer's own argument checks, and the profile lock.
#
# Usage: tclsh9.0 test_keyring.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
set here [file dirname [file normalize [info script]]]
# The typed layer, from the checkout (its package index is tacky/'s, which is
# not on this suite's path).
source [file join $here .. .. .. tacky core keyring.tcl]

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "TACKY"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc hex {bytes} { binary encode hex $bytes }
# The DEK an unwrap answers ({dek .. autolock_verified ..} since 2026-10-08).
proc dek_of {path secret} { dict get [tacky::core::keyring::unwrap $path $secret] dek }
proc verified {path secret} { dict get [tacky::core::keyring::unwrap $path $secret] autolock_verified }

set tmp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set dir [file join $tmp tackykeyring-test-[pid]]
file delete -force $dir
file mkdir $dir
set keys [file join $dir store.keys]

# =============================================================================
puts "-- package and command surface"
check "the keyring's commands come with tacky::core" {[package present tacky::core] eq "0.1"}
check "the typed layer is tacky::core::keyring" {[package present tacky::core::keyring] eq "0.2"}
set natives {argon2id check clear_slot delete exists info lock_profile new open params random seal set_autolock set_pending_rekey set_slot unlock_profile unwrap}
check "one command per call of the typed ABI, and the profile lock" {[lsort [lmap c [info commands ::tacky::core::keyring::native::*] {namespace tail $c}]] eq $natives}
check "the JSON call is gone" {[info commands ::tacky::core::keyring::native::call] eq ""}
check "exists is wrong # args without a path" {[string match {wrong # args*} [errmsg {tacky::core::keyring::native::exists}]]}
check "unwrap is wrong # args with a third argument" {[string match {wrong # args*} [errmsg {tacky::core::keyring::native::unwrap a b c}]]}
check "an empty path is ARG" {[errname {tacky::core::keyring::native::exists ""}] eq "ARG"}
check "errorcode is {TACKY tacky::core::keyring::native <int> NAME}" {[catch {tacky::core::keyring::native::exists ""}] && [lrange $::errorCode 0 1] eq {TACKY tacky::core::keyring::native} && [string is integer [lindex $::errorCode 2]] && [lindex $::errorCode 2] == 1}
check "a secret that is not a dict is ARG at the native command too" {[errname {tacky::core::keyring::native::unwrap $keys "\{"}] eq "ARG"}
check "an unknown kind is ARG at the native command" {[errname {tacky::core::keyring::native::unwrap $keys {kind key}}] eq "ARG"}
check "a slot name it does not know is ARG at the native command" {[errname {tacky::core::keyring::native::clear_slot $keys pin_device}] eq "ARG"}
check "a dek of the wrong length is ARG at the native command" {[errname {tacky::core::keyring::native::set_autolock $keys 1 short}] eq "ARG"}
check "bytes that are not bytes are a Tcl error" {[errname {tacky::core::keyring::native::seal [string repeat \u2603 32] [string repeat n 24] "" ""}] in {TCL ARG}}
check "the raw exists answers a boolean" {[tacky::core::keyring::native::exists $keys] == 0}
check "new's pending_rekey that is not a boolean is ARG at the native command" {[errname {tacky::core::keyring::native::new $keys {kind passphrase secret x} maybe}] eq "ARG" && [string match {pending_rekey: *} [errmsg {tacky::core::keyring::native::new $keys {kind passphrase secret x} maybe}]] && ![file exists $keys]}
check "set_slot with a secret that is not a dict is ARG at the native command" {[errname {tacky::core::keyring::native::set_slot $keys "\{" [string repeat d 32]}] eq "ARG" && [string match {secret: *} [errmsg {tacky::core::keyring::native::set_slot $keys "\{" [string repeat d 32]}]]}
check "set_pending_rekey's flag that is not a boolean is ARG at the native command" {[errname {tacky::core::keyring::native::set_pending_rekey $keys maybe}] eq "ARG" && [string match {pending: *} [errmsg {tacky::core::keyring::native::set_pending_rekey $keys maybe}]]}
check "argon2id's counts that are not counts are ARG at the native command, named" {[errname {tacky::core::keyring::native::argon2id x [string repeat s 16] -1 2 1}] eq "ARG" && [errmsg {tacky::core::keyring::native::argon2id x [string repeat s 16] 64 4294967296 1}] eq "t: expected a count" && [errmsg {tacky::core::keyring::native::argon2id x [string repeat s 16] 64 2 many}] eq "p: expected a count"}

# =============================================================================
puts "-- the keyring file: passphrase"
check "no file yet" {![tacky::core::keyring::exists $keys]}
check "info on a missing file is an error" {[errname {tacky::core::keyring::info $keys}] in {IO ARG OTHER}}
check "unwrap on a missing file is an error" {[errname {tacky::core::keyring::unwrap $keys {kind passphrase secret x}}] in {IO ARG OTHER}}
set pass [dict create kind passphrase secret "correct horse é battery"]
set dek [tacky::core::keyring::new $keys $pass]
check "new hands back a 32-byte dek" {[string length $dek] == 32}
check "and writes the file" {[tacky::core::keyring::exists $keys] && [file exists $keys]}
set info [tacky::core::keyring::info $keys]
check "info: one software slot, no autolock, no pending rekey" {[dict get $info slots] eq {passphrase} && [dict get $info hardware] eq {} && [dict get $info autolock] == 0 && [dict get $info pending_rekey] == 0}
check "unwrap with the passphrase gives the dek back" {[dek_of $keys $pass] eq $dek}
check "a wrong passphrase is WRONG_SECRET" {[errname {tacky::core::keyring::unwrap $keys {kind passphrase secret wrong}}] eq "WRONG_SECRET"}
check "a slot that is not there is ARG, not WRONG_SECRET" {[errname {tacky::core::keyring::unwrap $keys {kind pin secret 1234}}] eq "ARG"}
check "the dek is not derived from the passphrase: a second keyring differs" {[tacky::core::keyring::new [file join $dir other.keys] $pass] ne $dek}

puts "-- text crosses in one buffer"
# The binding converts a passphrase into a buffer sized once from it, not a
# Tcl_DString that grows and leaves each smaller copy of the passphrase
# behind. Text far past any first
# guess, not ASCII and with a NUL (C0 80 inside Tcl, one byte to the crate),
# still crosses whole, and a large sealed message comes back whole.
set long [dict create kind passphrase secret "[string repeat "é\u0000ж" 2000] end"]
set longKeys [file join $dir long.keys]
set longDek [tacky::core::keyring::new $longKeys $long]
check "a passphrase of 10,004 characters with a NUL in it wraps and unwraps" {[dek_of $longKeys $long] eq $longDek}
check "and one character fewer does not" {[errname {tacky::core::keyring::unwrap $longKeys [dict create kind passphrase secret [string range [dict get $long secret] 1 end]]}] eq "WRONG_SECRET"}
set big [string repeat "\u2603" 30000]
set sealed [tacky::core::keyring::seal [string repeat k 32] [string repeat n 24] "" [encoding convertto utf-8 $big]]
check "an answer of 120 KiB comes back whole" {[encoding convertfrom utf-8 [tacky::core::keyring::open [string repeat k 32] [string repeat n 24] "" $sealed]] eq $big}

puts "-- pin, device, pin_device"
set pin [dict create kind pin secret 1234]
tacky::core::keyring::set_slot $keys $pin $dek
set info [tacky::core::keyring::info $keys]
check "set_slot adds the pin slot" {[lsort [dict get $info slots]] eq {passphrase pin}}
check "a pin slot brings the default autolock" {[dict get $info autolock] == 900}
check "the pin unwraps the same dek" {[dek_of $keys $pin] eq $dek}
check "a wrong pin is WRONG_SECRET" {[errname {tacky::core::keyring::unwrap $keys {kind pin secret 0000}}] eq "WRONG_SECRET"}
set device [tacky::core::keyring::random 32]
set dev [dict create kind device device $device]
tacky::core::keyring::set_slot $keys $dev $dek
set info [tacky::core::keyring::info $keys]
# `hardware` names the slots that need the device key *beside* a typed
# secret (Keyring::is_hardware): a plain device slot is not one.
check "a device slot is a slot, not a hardware-bound one" {[lsort [dict get $info slots]] eq {device passphrase pin} && [dict get $info hardware] eq {}}
check "the device key unwraps" {[dek_of $keys $dev] eq $dek}
check "another device key is WRONG_SECRET" {[errname {tacky::core::keyring::unwrap $keys [dict create kind device device [tacky::core::keyring::random 32]]}] eq "WRONG_SECRET"}
set pindev [dict create kind pin_device secret 1234 device $device]
tacky::core::keyring::set_slot $keys $pindev $dek
set info [tacky::core::keyring::info $keys]
check "pin_device replaces the pin slot and makes it hardware" {[lsort [dict get $info slots]] eq {device passphrase pin} && [dict get $info hardware] eq {pin}}
check "pin_device unwraps" {[dek_of $keys $pindev] eq $dek}
check "the pin alone is refused as ARG, told the slot is device-bound" {[errname {tacky::core::keyring::unwrap $keys $pin}] eq "ARG" && [string match {*bound to this device*} [errmsg {tacky::core::keyring::unwrap $keys $pin}]]}
# One value as the secret and the dek: a 32-byte string that is also a
# secret dict. The secret's dict conversion frees the byte array the dek
# was read from, so the command copies the dek out first (audit
# 2026-10-12); here the dek is not this keyring's, refused as an equal
# copy is.
set alias "kind pin secret 0123456789abcdef"
check "one value as the secret and the dek is read as two equal values are" {[string length $alias] == 32 && [errmsg {tacky::core::keyring::native::set_slot $keys $alias $alias}] eq [errmsg {tacky::core::keyring::native::set_slot $keys [string range "y$alias" 1 end] [string range "x$alias" 1 end]}] && [string match {*not the one this keyring wraps*} [errmsg {tacky::core::keyring::native::set_slot $keys $alias $alias}]]}
check "check takes a secret that opens the keyring to this dek" {[tacky::core::keyring::check $keys $pindev $dek] eq "" && [tacky::core::keyring::check $keys $pass $dek] eq ""}
check "check refuses a wrong secret and another dek as WRONG_SECRET" {[errname {tacky::core::keyring::check $keys {kind passphrase secret nope} $dek}] eq "WRONG_SECRET" && [errname {tacky::core::keyring::check $keys $pass [tacky::core::keyring::random 32]}] eq "WRONG_SECRET"}
check "check wants a 32-byte dek" {[errname {tacky::core::keyring::check $keys $pass short}] eq "ARG"}
check "the pin with another device does not either" {[errname {tacky::core::keyring::unwrap $keys [dict create kind pin_device secret 1234 device [tacky::core::keyring::random 32]]}] eq "WRONG_SECRET"}
check "set_slot refuses a dek that is not the one the keyring wraps" {[errname {tacky::core::keyring::set_slot $keys $pin [tacky::core::keyring::random 32]}] eq "ARG" && [dek_of $keys $pindev] eq $dek}
tacky::core::keyring::set_slot $keys $pin $dek

puts "-- clear_slot"
tacky::core::keyring::clear_slot $keys device
check "clear_slot removes it" {[lsort [dict get [tacky::core::keyring::info $keys] slots]] eq {passphrase pin}}
check "clearing a slot that is not there is ARG" {[errname {tacky::core::keyring::clear_slot $keys device}] eq "ARG"}
tacky::core::keyring::clear_slot $keys pin
check "down to one slot" {[dict get [tacky::core::keyring::info $keys] slots] eq {passphrase}}
check "the last slot cannot be cleared" {[errname {tacky::core::keyring::clear_slot $keys passphrase}] eq "ARG" && [string match {*only way*} [errmsg {tacky::core::keyring::clear_slot $keys passphrase}]]}
check "and it still unwraps" {[dek_of $keys $pass] eq $dek}

puts "-- autolock and pending_rekey"
check "without a pin the autolock is back to 0" {[dict get [tacky::core::keyring::info $keys] autolock] == 0}
tacky::core::keyring::set_autolock $keys 60
check "set_autolock is kept" {[dict get [tacky::core::keyring::info $keys] autolock] == 60}
tacky::core::keyring::set_slot $keys $pin $dek
check "and outranks the pin default" {[dict get [tacky::core::keyring::info $keys] autolock] == 60}
tacky::core::keyring::set_autolock $keys 0
check "0 is never" {[dict get [tacky::core::keyring::info $keys] autolock] == 0}

puts "-- the autolock policy (audit of 2026-10-08, S1)"
check "a delay set without the key is not vouched for at the next unlock" {[verified $keys $pass] == 0}
check "the unlock still answers the dek" {[dek_of $keys $pass] eq $dek}
tacky::core::keyring::set_autolock $keys 300 $dek
check "set with the key it is" {[verified $keys $pass] == 1 && [dict get [tacky::core::keyring::info $keys] autolock] == 300}
check "set_autolock refuses a key that is not the keyring's, changing nothing" {[errname {tacky::core::keyring::set_autolock $keys 5 [tacky::core::keyring::random 32]}] eq "ARG" && [dict get [tacky::core::keyring::info $keys] autolock] == 300}
check "set_autolock with a 31-byte dek is ARG at the Tcl layer" {[errname {tacky::core::keyring::set_autolock $keys 5 [tacky::core::keyring::random 31]}] eq "ARG"}
set dkeys [file join $dir default.keys]
set ddek [tacky::core::keyring::new $dkeys $pass]
tacky::core::keyring::set_slot $dkeys $pin $ddek
check "a new keyring's default delay is vouched for, 900 with a pin" {[verified $dkeys $pass] == 1 && [dict get [tacky::core::keyring::info $dkeys] autolock] == 900}
tacky::core::keyring::clear_slot $dkeys pin $ddek
check "clearing the pin with the key keeps it vouched for, now 0" {[verified $dkeys $pass] == 1 && [dict get [tacky::core::keyring::info $dkeys] autolock] == 0}
tacky::core::keyring::set_slot $dkeys $pin $ddek
tacky::core::keyring::clear_slot $dkeys pin
check "clearing it without the key does not" {[verified $dkeys $pass] == 0}
tacky::core::keyring::set_pending_rekey $keys 1
check "pending_rekey set" {[dict get [tacky::core::keyring::info $keys] pending_rekey] == 1}
tacky::core::keyring::set_pending_rekey $keys false
check "and cleared" {[dict get [tacky::core::keyring::info $keys] pending_rekey] == 0}

puts "-- exists and delete"
tacky::core::keyring::delete $keys
check "delete removes the file" {![tacky::core::keyring::exists $keys] && ![file exists $keys]}
check "deleting again is not an error" {[errname {tacky::core::keyring::delete $keys}] eq "OK"}
check "new on a path whose directory is missing is IO" {[errname {tacky::core::keyring::new [file join $dir nowhere deep.keys] $pass}] eq "IO"}

# =============================================================================
puts "-- the parameters this library writes slots with"
# Review of tacky-crypto and tacky-keyring, 2026-10-07, S4: the library this
# suite loads is the one deps.mk builds for the extensions, never with
# fast-kdf, so new slots get the shipped cost: 64 MiB, three passes, one lane.
set params [tacky::core::keyring::native::params]
check "params reports Argon2id at 65536 KiB, t=3, p=1" {[dict get $params m_kib] == 65536 && [dict get $params t] == 3 && [dict get $params p] == 1}

puts "-- argon2id"
# The secret is text (a passphrase, as the crate derives from it), the
# salt bytes.
set salt [binary format a16 somesalt]
set k1 [tacky::core::keyring::argon2id password $salt 64 2 1]
check "32 bytes" {[string length $k1] == 32}
check "deterministic" {[tacky::core::keyring::argon2id password $salt 64 2 1] eq $k1}
check "another salt, another key" {[tacky::core::keyring::argon2id password [binary format a16 diffsalt] 64 2 1] ne $k1}
check "another secret, another key" {[tacky::core::keyring::argon2id passwore $salt 64 2 1] ne $k1}
check "text crosses as UTF-8" {[tacky::core::keyring::argon2id "p\u00e4ss" $salt 64 2 1] eq [tacky::core::keyring::argon2id [encoding convertfrom utf-8 [encoding convertto utf-8 "p\u00e4ss"]] $salt 64 2 1] && [tacky::core::keyring::argon2id "p\u00e4ss" $salt 64 2 1] ne [tacky::core::keyring::argon2id "pass" $salt 64 2 1]}
check "a salt shorter than 8 bytes is ARG" {[errname {tacky::core::keyring::argon2id password short 64 2 1}] eq "ARG"}
check "another cost, another key" {[tacky::core::keyring::argon2id password $salt 64 3 1] ne $k1}
# The reference implementation's known answer for Argon2id v1.3
# (test.c: t=2, m=2^16 KiB, p=1, "password", "somesalt").
check "the reference vector" {[hex [tacky::core::keyring::argon2id password somesalt 65536 2 1]] eq "09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7"}
check "t=0 is refused" {[errname {tacky::core::keyring::argon2id password $salt 64 0 1}] eq "ARG"}
check "less than 8 KiB per lane is refused" {[errname {tacky::core::keyring::argon2id password $salt 8 1 2}] eq "ARG"}
check "more than the build's ceiling is refused before allocating" {[errname {tacky::core::keyring::argon2id password $salt 2000000 1 1}] eq "ARG"}
check "1 GiB and 32 passes, which a backup could ask for until 2026-10-08, are refused" {[errname {tacky::core::keyring::argon2id password $salt 1048576 32 1}] eq "ARG" && [string match {*beyond what this build derives*} [errmsg {tacky::core::keyring::argon2id password $salt 1048576 32 1}]]}
check "a negative parameter is ARG at the Tcl layer" {[errname {tacky::core::keyring::argon2id password $salt 64 -1 1}] eq "ARG"}
# One value as the salt and a count: the count's conversion makes it an
# integer, freeing the byte array the salt was read from, so the command
# copies the salt out first. "00000064" is 8 bytes of
# salt and 64 KiB.
set alias 00000064
check "one value as the salt and m derives what two equal values do" {[tacky::core::keyring::native::argon2id password $alias $alias 2 1] eq [tacky::core::keyring::native::argon2id password [string cat 0000 0064] [string cat 00 000064] 2 1]}

puts "-- seal and open"
set key [tacky::core::keyring::random 32]
set nonce [tacky::core::keyring::random 24]
set plain [binary format c* {0 1 2 255 254 128 10 13 0 0 7}]
set box [tacky::core::keyring::seal $key $nonce "aad text" $plain]
check "the box is the plaintext plus a 16-byte tag" {[string length $box] == [string length $plain] + 16}
check "open gives the plaintext back" {[tacky::core::keyring::open $key $nonce "aad text" $box] eq $plain}
check "an empty message seals to a tag alone" {[string length [tacky::core::keyring::seal $key $nonce "" ""]] == 16 && [tacky::core::keyring::open $key $nonce "" [tacky::core::keyring::seal $key $nonce "" ""]] eq ""}
set bad [string replace $box 3 3 [binary format c [expr {[scan [string index $box 3] %c] ^ 1}]]]
check "a flipped bit is TAMPERED" {[errname {tacky::core::keyring::open $key $nonce "aad text" $bad}] eq "TAMPERED"}
check "other aad is TAMPERED" {[errname {tacky::core::keyring::open $key $nonce "aad" $box}] eq "TAMPERED"}
check "another key is TAMPERED" {[errname {tacky::core::keyring::open [tacky::core::keyring::random 32] $nonce "aad text" $box}] eq "TAMPERED"}
check "another nonce is TAMPERED" {[errname {tacky::core::keyring::open $key [tacky::core::keyring::random 24] "aad text" $box}] eq "TAMPERED"}
check "a truncated box is TAMPERED" {[errname {tacky::core::keyring::open $key $nonce "aad text" [string range $box 0 end-1]}] eq "TAMPERED"}
check "a box shorter than a tag is TAMPERED or ARG" {[errname {tacky::core::keyring::open $key $nonce "aad text" abc}] in {TAMPERED ARG}}
check "a 16-byte key is ARG" {[errname {tacky::core::keyring::seal [tacky::core::keyring::random 16] $nonce "" $plain}] eq "ARG"}
check "a 12-byte nonce is ARG" {[errname {tacky::core::keyring::seal $key [tacky::core::keyring::random 12] "" $plain}] eq "ARG"}
check "the same box twice: deterministic under one nonce" {[tacky::core::keyring::seal $key $nonce "aad text" $plain] eq $box}

puts "-- random"
check "random 16 is 16 bytes" {[string length [tacky::core::keyring::random 16]] == 16}
check "random 0 is empty" {[tacky::core::keyring::random 0] eq ""}
check "two draws differ" {[tacky::core::keyring::random 32] ne [tacky::core::keyring::random 32]}
check "random -1 is ARG" {[errname {tacky::core::keyring::random -1}] eq "ARG"}
check "random x is ARG" {[errname {tacky::core::keyring::random x}] eq "ARG"}

# =============================================================================
puts "-- the Tcl layer's own checks"
check "a secret that is not a dict is ARG" {[errname {tacky::core::keyring::new $keys "\{"}] eq "ARG"}
check "a secret without a kind is ARG" {[errname {tacky::core::keyring::new $keys {secret x}}] eq "ARG"}
check "an unknown kind is ARG and named" {[errname {tacky::core::keyring::new $keys {kind key secret x}}] eq "ARG" && [string match {*unknown kind "key"*} [errmsg {tacky::core::keyring::new $keys {kind key secret x}}]]}
check "a device kind without its key is ARG" {[errname {tacky::core::keyring::new $keys {kind device}}] eq "ARG"}
check "a device key of the wrong length is ARG" {[errname {tacky::core::keyring::new $keys {kind device device short}}] eq "ARG"}
check "a passphrase without text is the crate's ARG" {[errname {tacky::core::keyring::new $keys {kind passphrase}}] eq "ARG"}
check "set_slot with a 31-byte dek is ARG" {[errname {tacky::core::keyring::set_slot $keys $pass [tacky::core::keyring::random 31]}] eq "ARG"}
check "clear_slot with an unknown slot name is ARG" {[errname {tacky::core::keyring::clear_slot $keys pin_device}] eq "ARG"}
check "set_autolock wants a count" {[errname {tacky::core::keyring::set_autolock $keys soon}] eq "ARG"}
check "set_pending_rekey wants a boolean" {[errname {tacky::core::keyring::set_pending_rekey $keys maybe}] eq "ARG"}
check "the checks come before any file is touched" {![file exists $keys]}
check "wrong arity at the Tcl layer is a Tcl error" {[errname {tacky::core::keyring::new $keys}] eq "TCL" && [errname {tacky::core::keyring::seal $key $nonce}] eq "TCL"}

# =============================================================================
puts "-- the profile lock"
check "lock_profile is wrong # args without a dir" {[string match {wrong # args*} [errmsg {tacky::core::keyring::native::lock_profile}]]}
check "unlock_profile is wrong # args without a handle" {[string match {wrong # args*} [errmsg {tacky::core::keyring::native::unlock_profile}]]}
set L [tacky::core::keyring::native::lock_profile $dir label-one]
check "lock_profile hands back a handle" {[regexp {^tackykeyringlock\d+$} $L]}
set f [open [file join $dir .lock]]; set stamp [split [string trim [read $f]] \n]; close $f
check "and stamps the holder's pid and label" {[lindex $stamp 0] == [pid] && [lindex $stamp 1] eq "label-one"}
check "a second lock on the same profile is LOCK_HELD, naming the holder" {[errname {tacky::core::keyring::native::lock_profile $dir label-two}] eq "LOCK_HELD" && [string match "*label-one (pid [pid])*" [errmsg {tacky::core::keyring::native::lock_profile $dir label-two}]]}
check "the errorcode's word is tacky::core::keyring::native" {[catch {tacky::core::keyring::native::lock_profile $dir}] && [lrange $::errorCode 0 1] eq {TACKY tacky::core::keyring::native}}
tacky::core::keyring::native::unlock_profile $L
check "after unlock the profile can be taken again" {[errname {set L2 [tacky::core::keyring::native::lock_profile $dir]}] eq "OK"}
check "unlock of an unknown handle is BAD_HANDLE" {[errname {tacky::core::keyring::native::unlock_profile tackykeyringlock999}] eq "BAD_HANDLE"}
check "unlock twice is BAD_HANDLE" {[errname {tacky::core::keyring::native::unlock_profile $L}] eq "BAD_HANDLE"}
check "a directory that does not exist is LOCK_IO" {[errname {tacky::core::keyring::native::lock_profile [file join $dir nowhere]}] eq "LOCK_IO"}
# A directory Tcl knows but the OS does not -- inside Tcl 9's built-in zipfs,
# with no native path -- is refused before anything is opened.
check "a directory with no native path is LOCK_IO, said so" {[errname {tacky::core::keyring::native::lock_profile [file join [zipfs root] profile]}] eq "LOCK_IO" && [string match {cannot open *: not a path} [errmsg {tacky::core::keyring::native::lock_profile [file join [zipfs root] profile]}]]}
# Deleting an interpreter releases what it held.
set kid [interp create]
$kid eval [list lappend auto_path $extdir]
$kid eval {package require tacky::core}
tacky::core::keyring::native::unlock_profile $L2
$kid eval [list tacky::core::keyring::native::lock_profile $dir kid]
check "the child holds the profile" {[errname {tacky::core::keyring::native::lock_profile $dir}] eq "LOCK_HELD"}
interp delete $kid
check "deleting the child releases it" {[errname {set L3 [tacky::core::keyring::native::lock_profile $dir]}] eq "OK"}
tacky::core::keyring::native::unlock_profile $L3
set L4 [tacky::core::keyring::native::lock_profile $dir ""]
check "a holder stamped with no label is named by its pid alone" {[string match "*is already open by pid [pid]" [errmsg {tacky::core::keyring::native::lock_profile $dir}]]}
tacky::core::keyring::native::unlock_profile $L4
# The directory name is Tcl's text, and what the OS is handed has to be its
# native form: on Windows the ANSI CreateFileA read Tcl's UTF-8 in the code
# page, so a profile under C:\Users\Jürgen was a path that does not exist.
# A system encoding other than UTF-8 makes the same mismatch here: the
# directory Tcl creates is named in it, and the lock has to find it.
set savedEnc [encoding system]
encoding system iso8859-1
set wide [file join $dir J\u00fcrgen]
file mkdir $wide
set r [errname {set L5 [tacky::core::keyring::native::lock_profile $wide]}]
check "a profile whose name is not ASCII is locked where Tcl put it" {$r eq "OK" && [file exists [file join $wide .lock]]}
check "and a second lock on it is LOCK_HELD, naming the holder" {[errname {tacky::core::keyring::native::lock_profile $wide}] eq "LOCK_HELD" && [string match "*(pid [pid])*" [errmsg {tacky::core::keyring::native::lock_profile $wide}]]}
catch {tacky::core::keyring::native::unlock_profile $L5}
encoding system $savedEnc

# Review of tacky-crypto and tacky-keyring, 2026-10-07, S8: the stamp
# truncates and rewrites .lock, so a link planted there must not be followed
# and nothing but a regular file may be stamped.
if {$tcl_platform(platform) eq "unix"} {
    set planted [file join $dir planted]
    file mkdir $planted
    set victim [file join $dir victim]
    set f [open $victim w]; puts -nonewline $f untouched; close $f
    file link -symbolic [file join $planted .lock] $victim
    set r [errname {tacky::core::keyring::native::lock_profile $planted}]
    set f [open $victim]; set left [read $f]; close $f
    check "a symlink planted at .lock is LOCK_IO, and the file it names is untouched" {$r eq "LOCK_IO" && $left eq "untouched"}
    file delete [file join $planted .lock]
    exec mkfifo [file join $planted .lock]
    check "a FIFO at .lock is LOCK_IO, not a regular file" {[errname {tacky::core::keyring::native::lock_profile $planted}] eq "LOCK_IO" && [string match {cannot lock *: not a regular file} [errmsg {tacky::core::keyring::native::lock_profile $planted}]]}
    file delete [file join $planted .lock]
    check "and with the plant gone the profile locks" {[errname {set L6 [tacky::core::keyring::native::lock_profile $planted]}] eq "OK"}
    catch {tacky::core::keyring::native::unlock_profile $L6}
}

file delete -force $dir
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
