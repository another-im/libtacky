# The tackyomemo extension's answers to what no input makes the ratchet say:
# no randomness (RANDOM), a NULL it was handed (NULL), a result that will not
# fit however it is asked for (LENGTH), and a status the binding does not
# know (OTHER, with its number). Run under ext/common/tests/fault_shim.c,
# which answers a call named in ::env(TACKY_FAULT) without calling the real
# one (deps.mk test-tackyomemo):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackyomemo_faults.tcl /path/to/_build/ext/tackyomemo
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tackyomemo 0.2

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

puts "-- tacky_ratchet_store_new"
set r [faulted tacky_ratchet_store_new=-1 {tacky::ratchet store new}]
check "no randomness is RANDOM, saying so" {[lindex $r 0] eq {ATCL tackyomemo -1 RANDOM} && [lindex $r 1] eq "::tacky::ratchet::store::new: the operating system gave no random bytes"}
check "a code the binding does not know is OTHER, with its number" {[lindex [faulted tacky_ratchet_store_new=-42 {tacky::ratchet store new}] 0] eq {ATCL tackyomemo -42 OTHER}}
set store [tacky::ratchet store new]
check "unfaulted, a store" {[string match ratchetstore* $store]}

puts "-- tacky_ratchet_session_remote_identity"
set bundle [tacky::ratchet store bundle $store]
set session [tacky::ratchet session initiate $store -identity [dict get $bundle identity] -signed_prekey [dict get $bundle signed_prekey]]
check "a NULL the ratchet was handed is NULL" {[lindex [faulted tacky_ratchet_session_remote_identity=-5 {tacky::ratchet session remote_identity $session}] 0] eq {ATCL tackyomemo -5 NULL}}
check "unfaulted, the identity" {[tacky::ratchet session remote_identity $session] eq [dict get $bundle identity]}

puts "-- tacky_ratchet_payload_seal"
set r [faulted tacky_ratchet_payload_seal=-6 {tacky::ratchet payload seal text}]
check "a result that does not fit the room asked for is LENGTH" {[lindex $r 0] eq {ATCL tackyomemo -6 LENGTH}}
check "a panic caught below is STATE" {[lindex [faulted tacky_ratchet_payload_seal=-4 {tacky::ratchet payload seal text}] 0] eq {ATCL tackyomemo -4 STATE}}
check "unfaulted, a payload" {[string length [dict get [tacky::ratchet payload seal text] ciphertext]] == 4}

tacky::ratchet session free $session
tacky::ratchet store free $store
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
