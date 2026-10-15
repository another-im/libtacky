# The tackyomemo extension's answers to what no input makes the ratchet say:
# no randomness (RANDOM), a NULL it was handed (NULL), a result that will not
# fit however it is asked for (LENGTH), and a status the binding does not
# know (OTHER, with its number). Run under tests/c/fault_shim.c,
# which answers a call named in ::env(TACKY_FAULT) without calling the real
# one (deps.mk test-omemo):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_omemo_faults.tcl /path/to/_build/ext/omemo
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::omemo 0.2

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

puts "-- tacky_omemo_store_new"
set r [faulted tacky_omemo_store_new=-1 {tacky::omemo::ratchet store new}]
check "no randomness is RANDOM, saying so" {[lindex $r 0] eq {TACKY tacky::omemo -1 RANDOM} && [lindex $r 1] eq "::tacky::omemo::ratchet::store::new: the operating system gave no random bytes"}
check "a code the binding does not know is OTHER, with its number" {[lindex [faulted tacky_omemo_store_new=-42 {tacky::omemo::ratchet store new}] 0] eq {TACKY tacky::omemo -42 OTHER}}
set store [tacky::omemo::ratchet store new]
check "unfaulted, a store" {[string match ratchetstore* $store]}

puts "-- tacky_omemo_session_remote_identity"
set bundle [tacky::omemo::ratchet store bundle $store]
set session [tacky::omemo::ratchet session initiate $store -identity [dict get $bundle identity] -signed_prekey [dict get $bundle signed_prekey]]
check "a NULL the ratchet was handed is NULL" {[lindex [faulted tacky_omemo_session_remote_identity=-5 {tacky::omemo::ratchet session remote_identity $session}] 0] eq {TACKY tacky::omemo -5 NULL}}
check "unfaulted, the identity" {[tacky::omemo::ratchet session remote_identity $session] eq [dict get $bundle identity]}

puts "-- tacky_omemo_payload_seal"
set r [faulted tacky_omemo_payload_seal=-6 {tacky::omemo::ratchet payload seal text}]
check "a result that does not fit the room asked for is LENGTH" {[lindex $r 0] eq {TACKY tacky::omemo -6 LENGTH}}
check "a panic caught below is INTERNAL" {[lindex [faulted tacky_omemo_payload_seal=-10 {tacky::omemo::ratchet payload seal text}] 0] eq {TACKY tacky::omemo -10 INTERNAL}}
check "unfaulted, a payload" {[string length [dict get [tacky::omemo::ratchet payload seal text] ciphertext]] == 4}

puts "-- tacky_omemo_payload_seal_v2"
set r [faulted tacky_omemo_payload_seal_v2=-6 {tacky::omemo::ratchet payload seal text -profile v2}]
check "OMEMO 2's seal raises the ABI's status too" {[lindex $r 0] eq {TACKY tacky::omemo -6 LENGTH}}
check "unfaulted, an OMEMO 2 payload" {[string length [dict get [tacky::omemo::ratchet payload seal text -profile v2] key_material]] == 48}

puts "-- tacky_omemo_session_profile"
check "a NULL the ratchet was handed is NULL" {[lindex [faulted tacky_omemo_session_profile=-5 {tacky::omemo::ratchet session profile $session}] 0] eq {TACKY tacky::omemo -5 NULL}}
check "unfaulted, the profile" {[tacky::omemo::ratchet session profile $session] eq "legacy"}

tacky::omemo::ratchet session free $session
tacky::omemo::ratchet store free $store
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
