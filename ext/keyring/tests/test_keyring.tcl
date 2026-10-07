# Test of the tackykeyring extension under tclsh 9 and of the typed Tcl
# layer over it (tacky/keyring/keyring.tcl, package tacky::keyring).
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
# Usage: tclsh9.0 test_keyring.tcl /path/to/_build/ext/keyring
set extdir [file normalize [lindex $argv 0]]
# The core binding beside it: the typed layer writes and reads the keyring's
# JSON with tacky::core::json.
lappend auto_path $extdir [file join [file dirname $extdir] core]
set here [file dirname [file normalize [info script]]]
# The typed layer, from the checkout (its package index is tacky/'s, which is
# not on this suite's path).
source [file join $here .. .. .. tacky keyring keyring.tcl]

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

set tmp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set dir [file join $tmp tackykeyring-test-[pid]]
file delete -force $dir
file mkdir $dir
set keys [file join $dir store.keys]

# =============================================================================
puts "-- package and command surface"
check "package version" {[package present tacky::keyring::native] eq "0.1"}
check "the typed layer is tacky::keyring" {[package present tacky::keyring] eq "0.1"}
check "three commands from the extension" {[lsort [info commands ::tacky::keyring::native::call]] eq {::tacky::keyring::native::call} && [info commands ::tacky::keyring::native::lock_profile] ne "" && [info commands ::tacky::keyring::native::unlock_profile] ne ""}
check "call is wrong # args without a document" {[string match {wrong # args*} [errmsg {tacky::keyring::native::call exists}]]}
check "call is wrong # args with a third argument" {[string match {wrong # args*} [errmsg {tacky::keyring::native::call exists {{}} x}]]}
check "an unknown method is ARG" {[errname {tacky::keyring::native::call nope {{}}}] eq "ARG"}
check "errorcode is {TACKY tacky::keyring::native <int> NAME}" {[catch {tacky::keyring::native::call nope {{}}}] && [lrange $::errorCode 0 1] eq {TACKY tacky::keyring::native} && [string is integer [lindex $::errorCode 2]] && [lindex $::errorCode 2] == 1}
check "what is not JSON is ARG" {[errname {tacky::keyring::native::call exists {not json}}] eq "ARG"}
check "a document missing its fields is ARG" {[errname {tacky::keyring::native::call exists {{}}}] eq "ARG"}
check "the raw call answers JSON" {[string match {*"exists":false*} [tacky::keyring::native::call exists "{\"path\":\"$keys\"}"]]}

# =============================================================================
puts "-- the keyring file: passphrase"
check "no file yet" {![tacky::keyring::exists $keys]}
check "info on a missing file is an error" {[errname {tacky::keyring::info $keys}] in {IO ARG OTHER}}
check "unwrap on a missing file is an error" {[errname {tacky::keyring::unwrap $keys {kind passphrase secret x}}] in {IO ARG OTHER}}
set pass [dict create kind passphrase secret "correct horse é battery"]
set dek [tacky::keyring::new $keys $pass]
check "new hands back a 32-byte dek" {[string length $dek] == 32}
check "and writes the file" {[tacky::keyring::exists $keys] && [file exists $keys]}
set info [tacky::keyring::info $keys]
check "info: one software slot, no autolock, no pending rekey" {[dict get $info slots] eq {passphrase} && [dict get $info hardware] eq {} && [dict get $info autolock] == 0 && [dict get $info pending_rekey] == 0}
check "unwrap with the passphrase gives the dek back" {[tacky::keyring::unwrap $keys $pass] eq $dek}
check "a wrong passphrase is WRONG_SECRET" {[errname {tacky::keyring::unwrap $keys {kind passphrase secret wrong}}] eq "WRONG_SECRET"}
check "a slot that is not there is ARG, not WRONG_SECRET" {[errname {tacky::keyring::unwrap $keys {kind pin secret 1234}}] eq "ARG"}
check "the dek is not derived from the passphrase: a second keyring differs" {[tacky::keyring::new [file join $dir other.keys] $pass] ne $dek}

puts "-- the document crosses in one buffer each way"
# The binding converts the document into a buffer sized once from it (and the
# answer back the same way), not a Tcl_DString that grows and leaves each
# smaller copy of the passphrase behind (review of the C bindings,
# 2026-10-07). A document far past any first guess, with text that is not
# ASCII and a NUL (C0 80 inside Tcl, one byte to the crate), still crosses
# whole both ways.
set long [dict create kind passphrase secret "[string repeat "é\u0000ж" 2000] end"]
set longKeys [file join $dir long.keys]
set longDek [tacky::keyring::new $longKeys $long]
check "a passphrase of 10,004 characters with a NUL in it wraps and unwraps" {[tacky::keyring::unwrap $longKeys $long] eq $longDek}
check "and one character fewer does not" {[errname {tacky::keyring::unwrap $longKeys [dict create kind passphrase secret [string range [dict get $long secret] 1 end]]}] eq "WRONG_SECRET"}
set big [string repeat "\u2603" 30000]
set sealed [tacky::keyring::seal [string repeat k 32] [string repeat n 24] "" [encoding convertto utf-8 $big]]
check "an answer of 120 KiB comes back whole" {[encoding convertfrom utf-8 [tacky::keyring::open [string repeat k 32] [string repeat n 24] "" $sealed]] eq $big}

puts "-- pin, device, pin_device"
set pin [dict create kind pin secret 1234]
tacky::keyring::set_slot $keys $pin $dek
set info [tacky::keyring::info $keys]
check "set_slot adds the pin slot" {[lsort [dict get $info slots]] eq {passphrase pin}}
check "a pin slot brings the default autolock" {[dict get $info autolock] == 900}
check "the pin unwraps the same dek" {[tacky::keyring::unwrap $keys $pin] eq $dek}
check "a wrong pin is WRONG_SECRET" {[errname {tacky::keyring::unwrap $keys {kind pin secret 0000}}] eq "WRONG_SECRET"}
set device [tacky::keyring::random 32]
set dev [dict create kind device device $device]
tacky::keyring::set_slot $keys $dev $dek
set info [tacky::keyring::info $keys]
# `hardware` names the slots that need the device key *beside* a typed
# secret (Keyring::is_hardware): a plain device slot is not one.
check "a device slot is a slot, not a hardware-bound one" {[lsort [dict get $info slots]] eq {device passphrase pin} && [dict get $info hardware] eq {}}
check "the device key unwraps" {[tacky::keyring::unwrap $keys $dev] eq $dek}
check "another device key is WRONG_SECRET" {[errname {tacky::keyring::unwrap $keys [dict create kind device device [tacky::keyring::random 32]]}] eq "WRONG_SECRET"}
set pindev [dict create kind pin_device secret 1234 device $device]
tacky::keyring::set_slot $keys $pindev $dek
set info [tacky::keyring::info $keys]
check "pin_device replaces the pin slot and makes it hardware" {[lsort [dict get $info slots]] eq {device passphrase pin} && [dict get $info hardware] eq {pin}}
check "pin_device unwraps" {[tacky::keyring::unwrap $keys $pindev] eq $dek}
check "the pin alone is refused as ARG, told the slot is device-bound" {[errname {tacky::keyring::unwrap $keys $pin}] eq "ARG" && [string match {*bound to this device*} [errmsg {tacky::keyring::unwrap $keys $pin}]]}
check "the pin with another device does not either" {[errname {tacky::keyring::unwrap $keys [dict create kind pin_device secret 1234 device [tacky::keyring::random 32]]}] eq "WRONG_SECRET"}
check "set_slot refuses a dek that is not the one the keyring wraps" {[errname {tacky::keyring::set_slot $keys $pin [tacky::keyring::random 32]}] eq "ARG" && [tacky::keyring::unwrap $keys $pindev] eq $dek}
tacky::keyring::set_slot $keys $pin $dek

puts "-- clear_slot"
tacky::keyring::clear_slot $keys device
check "clear_slot removes it" {[lsort [dict get [tacky::keyring::info $keys] slots]] eq {passphrase pin}}
check "clearing a slot that is not there is ARG" {[errname {tacky::keyring::clear_slot $keys device}] eq "ARG"}
tacky::keyring::clear_slot $keys pin
check "down to one slot" {[dict get [tacky::keyring::info $keys] slots] eq {passphrase}}
check "the last slot cannot be cleared" {[errname {tacky::keyring::clear_slot $keys passphrase}] eq "ARG" && [string match {*only way*} [errmsg {tacky::keyring::clear_slot $keys passphrase}]]}
check "and it still unwraps" {[tacky::keyring::unwrap $keys $pass] eq $dek}

puts "-- autolock and pending_rekey"
check "without a pin the autolock is back to 0" {[dict get [tacky::keyring::info $keys] autolock] == 0}
tacky::keyring::set_autolock $keys 60
check "set_autolock is kept" {[dict get [tacky::keyring::info $keys] autolock] == 60}
tacky::keyring::set_slot $keys $pin $dek
check "and outranks the pin default" {[dict get [tacky::keyring::info $keys] autolock] == 60}
tacky::keyring::set_autolock $keys 0
check "0 is never" {[dict get [tacky::keyring::info $keys] autolock] == 0}
tacky::keyring::set_pending_rekey $keys 1
check "pending_rekey set" {[dict get [tacky::keyring::info $keys] pending_rekey] == 1}
tacky::keyring::set_pending_rekey $keys false
check "and cleared" {[dict get [tacky::keyring::info $keys] pending_rekey] == 0}

puts "-- exists and delete"
tacky::keyring::delete $keys
check "delete removes the file" {![tacky::keyring::exists $keys] && ![file exists $keys]}
check "deleting again is not an error" {[errname {tacky::keyring::delete $keys}] eq "OK"}
check "new on a path whose directory is missing is IO" {[errname {tacky::keyring::new [file join $dir nowhere deep.keys] $pass}] eq "IO"}

# =============================================================================
puts "-- the parameters this library writes slots with"
# Review of tacky-crypto and tacky-keyring, 2026-10-07, S4: the library this
# suite loads is the one deps.mk builds for the extensions, never with
# fast-kdf, so new slots get the shipped cost: 64 MiB, three passes, one lane.
set params [tacky::keyring::native::call params "{}"]
check "params reports Argon2id at 65536 KiB, t=3, p=1" {
    [regexp {"m_kib":65536\y} $params] && [regexp {"t":3\y} $params] && [regexp {"p":1\y} $params]
}

puts "-- argon2id"
# The secret is text (a passphrase, as the crate derives from it), the
# salt bytes.
set salt [binary format a16 somesalt]
set k1 [tacky::keyring::argon2id password $salt 64 2 1]
check "32 bytes" {[string length $k1] == 32}
check "deterministic" {[tacky::keyring::argon2id password $salt 64 2 1] eq $k1}
check "another salt, another key" {[tacky::keyring::argon2id password [binary format a16 diffsalt] 64 2 1] ne $k1}
check "another secret, another key" {[tacky::keyring::argon2id passwore $salt 64 2 1] ne $k1}
check "text crosses as UTF-8" {[tacky::keyring::argon2id "p\u00e4ss" $salt 64 2 1] eq [tacky::keyring::argon2id [encoding convertfrom utf-8 [encoding convertto utf-8 "p\u00e4ss"]] $salt 64 2 1] && [tacky::keyring::argon2id "p\u00e4ss" $salt 64 2 1] ne [tacky::keyring::argon2id "pass" $salt 64 2 1]}
check "a salt shorter than 8 bytes is ARG" {[errname {tacky::keyring::argon2id password short 64 2 1}] eq "ARG"}
check "another cost, another key" {[tacky::keyring::argon2id password $salt 64 3 1] ne $k1}
# The reference implementation's known answer for Argon2id v1.3
# (test.c: t=2, m=2^16 KiB, p=1, "password", "somesalt").
check "the reference vector" {[hex [tacky::keyring::argon2id password somesalt 65536 2 1]] eq "09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7"}
check "t=0 is refused" {[errname {tacky::keyring::argon2id password $salt 64 0 1}] eq "ARG"}
check "less than 8 KiB per lane is refused" {[errname {tacky::keyring::argon2id password $salt 8 1 2}] eq "ARG"}
check "more than the build's ceiling is refused before allocating" {[errname {tacky::keyring::argon2id password $salt 2000000 1 1}] eq "ARG"}
check "a negative parameter is ARG at the Tcl layer" {[errname {tacky::keyring::argon2id password $salt 64 -1 1}] eq "ARG"}

puts "-- seal and open"
set key [tacky::keyring::random 32]
set nonce [tacky::keyring::random 24]
set plain [binary format c* {0 1 2 255 254 128 10 13 0 0 7}]
set box [tacky::keyring::seal $key $nonce "aad text" $plain]
check "the box is the plaintext plus a 16-byte tag" {[string length $box] == [string length $plain] + 16}
check "open gives the plaintext back" {[tacky::keyring::open $key $nonce "aad text" $box] eq $plain}
check "an empty message seals to a tag alone" {[string length [tacky::keyring::seal $key $nonce "" ""]] == 16 && [tacky::keyring::open $key $nonce "" [tacky::keyring::seal $key $nonce "" ""]] eq ""}
set bad [string replace $box 3 3 [binary format c [expr {[scan [string index $box 3] %c] ^ 1}]]]
check "a flipped bit is TAMPERED" {[errname {tacky::keyring::open $key $nonce "aad text" $bad}] eq "TAMPERED"}
check "other aad is TAMPERED" {[errname {tacky::keyring::open $key $nonce "aad" $box}] eq "TAMPERED"}
check "another key is TAMPERED" {[errname {tacky::keyring::open [tacky::keyring::random 32] $nonce "aad text" $box}] eq "TAMPERED"}
check "another nonce is TAMPERED" {[errname {tacky::keyring::open $key [tacky::keyring::random 24] "aad text" $box}] eq "TAMPERED"}
check "a truncated box is TAMPERED" {[errname {tacky::keyring::open $key $nonce "aad text" [string range $box 0 end-1]}] eq "TAMPERED"}
check "a box shorter than a tag is TAMPERED or ARG" {[errname {tacky::keyring::open $key $nonce "aad text" abc}] in {TAMPERED ARG}}
check "a 16-byte key is ARG" {[errname {tacky::keyring::seal [tacky::keyring::random 16] $nonce "" $plain}] eq "ARG"}
check "a 12-byte nonce is ARG" {[errname {tacky::keyring::seal $key [tacky::keyring::random 12] "" $plain}] eq "ARG"}
check "the same box twice: deterministic under one nonce" {[tacky::keyring::seal $key $nonce "aad text" $plain] eq $box}

puts "-- random"
check "random 16 is 16 bytes" {[string length [tacky::keyring::random 16]] == 16}
check "random 0 is empty" {[tacky::keyring::random 0] eq ""}
check "two draws differ" {[tacky::keyring::random 32] ne [tacky::keyring::random 32]}
check "random -1 is ARG" {[errname {tacky::keyring::random -1}] eq "ARG"}
check "random x is ARG" {[errname {tacky::keyring::random x}] eq "ARG"}

# =============================================================================
puts "-- the Tcl layer's own checks"
check "a secret that is not a dict is ARG" {[errname {tacky::keyring::new $keys "\{"}] eq "ARG"}
check "a secret without a kind is ARG" {[errname {tacky::keyring::new $keys {secret x}}] eq "ARG"}
check "an unknown kind is ARG and named" {[errname {tacky::keyring::new $keys {kind key secret x}}] eq "ARG" && [string match {*unknown kind "key"*} [errmsg {tacky::keyring::new $keys {kind key secret x}}]]}
check "a device kind without its key is ARG" {[errname {tacky::keyring::new $keys {kind device}}] eq "ARG"}
check "a device key of the wrong length is ARG" {[errname {tacky::keyring::new $keys {kind device device short}}] eq "ARG"}
check "a passphrase without text is the crate's ARG" {[errname {tacky::keyring::new $keys {kind passphrase}}] eq "ARG"}
check "set_slot with a 31-byte dek is ARG" {[errname {tacky::keyring::set_slot $keys $pass [tacky::keyring::random 31]}] eq "ARG"}
check "clear_slot with an unknown slot name is ARG" {[errname {tacky::keyring::clear_slot $keys pin_device}] eq "ARG"}
check "set_autolock wants a count" {[errname {tacky::keyring::set_autolock $keys soon}] eq "ARG"}
check "set_pending_rekey wants a boolean" {[errname {tacky::keyring::set_pending_rekey $keys maybe}] eq "ARG"}
check "the checks come before any file is touched" {![file exists $keys]}
check "wrong arity at the Tcl layer is a Tcl error" {[errname {tacky::keyring::new $keys}] eq "TCL" && [errname {tacky::keyring::seal $key $nonce}] eq "TCL"}

# =============================================================================
puts "-- the profile lock"
check "lock_profile is wrong # args without a dir" {[string match {wrong # args*} [errmsg {tacky::keyring::native::lock_profile}]]}
check "unlock_profile is wrong # args without a handle" {[string match {wrong # args*} [errmsg {tacky::keyring::native::unlock_profile}]]}
set L [tacky::keyring::native::lock_profile $dir label-one]
check "lock_profile hands back a handle" {[regexp {^tackykeyringlock\d+$} $L]}
set f [open [file join $dir .lock]]; set stamp [split [string trim [read $f]] \n]; close $f
check "and stamps the holder's pid and label" {[lindex $stamp 0] == [pid] && [lindex $stamp 1] eq "label-one"}
check "a second lock on the same profile is LOCK_HELD, naming the holder" {[errname {tacky::keyring::native::lock_profile $dir label-two}] eq "LOCK_HELD" && [string match "*label-one (pid [pid])*" [errmsg {tacky::keyring::native::lock_profile $dir label-two}]]}
check "the errorcode's package is tacky::keyring::native" {[catch {tacky::keyring::native::lock_profile $dir}] && [lrange $::errorCode 0 1] eq {TACKY tacky::keyring::native}}
tacky::keyring::native::unlock_profile $L
check "after unlock the profile can be taken again" {[errname {set L2 [tacky::keyring::native::lock_profile $dir]}] eq "OK"}
check "unlock of an unknown handle is BAD_HANDLE" {[errname {tacky::keyring::native::unlock_profile tackykeyringlock999}] eq "BAD_HANDLE"}
check "unlock twice is BAD_HANDLE" {[errname {tacky::keyring::native::unlock_profile $L}] eq "BAD_HANDLE"}
check "a directory that does not exist is LOCK_IO" {[errname {tacky::keyring::native::lock_profile [file join $dir nowhere]}] eq "LOCK_IO"}
# A directory Tcl knows but the OS does not -- inside Tcl 9's built-in zipfs,
# with no native path -- is refused before anything is opened.
check "a directory with no native path is LOCK_IO, said so" {[errname {tacky::keyring::native::lock_profile [file join [zipfs root] profile]}] eq "LOCK_IO" && [string match {cannot open *: not a path} [errmsg {tacky::keyring::native::lock_profile [file join [zipfs root] profile]}]]}
# Deleting an interpreter releases what it held.
set kid [interp create]
$kid eval [list lappend auto_path $extdir]
$kid eval {package require tacky::keyring::native}
tacky::keyring::native::unlock_profile $L2
$kid eval [list tacky::keyring::native::lock_profile $dir kid]
check "the child holds the profile" {[errname {tacky::keyring::native::lock_profile $dir}] eq "LOCK_HELD"}
interp delete $kid
check "deleting the child releases it" {[errname {set L3 [tacky::keyring::native::lock_profile $dir]}] eq "OK"}
tacky::keyring::native::unlock_profile $L3
set L4 [tacky::keyring::native::lock_profile $dir ""]
check "a holder stamped with no label is named by its pid alone" {[string match "*is already open by pid [pid]" [errmsg {tacky::keyring::native::lock_profile $dir}]]}
tacky::keyring::native::unlock_profile $L4
# The directory name is Tcl's text, and what the OS is handed has to be its
# native form: on Windows the ANSI CreateFileA read Tcl's UTF-8 in the code
# page, so a profile under C:\Users\Jürgen was a path that does not exist.
# A system encoding other than UTF-8 makes the same mismatch here: the
# directory Tcl creates is named in it, and the lock has to find it.
set savedEnc [encoding system]
encoding system iso8859-1
set wide [file join $dir J\u00fcrgen]
file mkdir $wide
set r [errname {set L5 [tacky::keyring::native::lock_profile $wide]}]
check "a profile whose name is not ASCII is locked where Tcl put it" {$r eq "OK" && [file exists [file join $wide .lock]]}
check "and a second lock on it is LOCK_HELD, naming the holder" {[errname {tacky::keyring::native::lock_profile $wide}] eq "LOCK_HELD" && [string match "*(pid [pid])*" [errmsg {tacky::keyring::native::lock_profile $wide}]]}
catch {tacky::keyring::native::unlock_profile $L5}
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
    set r [errname {tacky::keyring::native::lock_profile $planted}]
    set f [open $victim]; set left [read $f]; close $f
    check "a symlink planted at .lock is LOCK_IO, and the file it names is untouched" {$r eq "LOCK_IO" && $left eq "untouched"}
    file delete [file join $planted .lock]
    exec mkfifo [file join $planted .lock]
    check "a FIFO at .lock is LOCK_IO, not a regular file" {[errname {tacky::keyring::native::lock_profile $planted}] eq "LOCK_IO" && [string match {cannot lock *: not a regular file} [errmsg {tacky::keyring::native::lock_profile $planted}]]}
    file delete [file join $planted .lock]
    check "and with the plant gone the profile locks" {[errname {set L6 [tacky::keyring::native::lock_profile $planted]}] eq "OK"}
    catch {tacky::keyring::native::unlock_profile $L6}
}

file delete -force $dir
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
