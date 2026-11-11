# The tackymatrixrtc extension's answers to what no input makes
# tacky-matrixrtc say: no randomness (RANDOM), a NULL it was handed (NULL),
# a record that will not fit however it is asked for (LENGTH), a panic
# caught below (INTERNAL) and a status the binding does not know (OTHER,
# with its number). Run under tests/c/fault_shim.c, which answers a call
# named in ::env(TACKY_FAULT) without calling the real one (deps.mk
# test-matrixrtc):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_matrixrtc_faults.tcl /path/to/_build/ext/matrixrtc
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::matrixrtc 0.1

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}

puts "-- tacky_matrixrtc_session_new"
set r [faulted tacky_matrixrtc_session_new=-7 {tacky::matrixrtc session new}]
check "a panic caught below is INTERNAL, saying so" {[lindex $r 0] eq {TACKY tacky::matrixrtc -7 MATRIXRTC INTERNAL} && [lindex $r 1] eq "::tacky::matrixrtc::session::new: an internal failure of MatrixRTC"}
check "a code the binding does not know is OTHER, with its number" {[lindex [faulted tacky_matrixrtc_session_new=-42 {tacky::matrixrtc session new}] 0] eq {TACKY tacky::matrixrtc -42 MATRIXRTC OTHER}}
set s [tacky::matrixrtc session new]
check "unfaulted, a session" {[string match mrtcsession* $s]}

puts "-- tacky_matrixrtc_session_next_event"
check "a record that never fits is LENGTH" {[lindex [faulted tacky_matrixrtc_session_next_event=-6 {tacky::matrixrtc session events $s}] 0] eq {TACKY tacky::matrixrtc -6 MATRIXRTC LENGTH}}
check "a status above 1 is INTERNAL" {[lindex [faulted tacky_matrixrtc_session_next_event=2 {tacky::matrixrtc session events $s}] 0] eq {TACKY tacky::matrixrtc -7 MATRIXRTC INTERNAL}}
check "unfaulted, no events" {[tacky::matrixrtc session events $s] eq {}}

puts "-- tacky_matrixrtc_cryptor_encrypt"
set c [tacky::matrixrtc cryptor new]
tacky::matrixrtc cryptor set_key $c "" 0 [string repeat \x01 32]
tacky::matrixrtc cryptor use $c 0
check "no randomness is RANDOM" {[lindex [faulted tacky_matrixrtc_cryptor_encrypt=-1 {tacky::matrixrtc cryptor encrypt $c opus 0 1 1 \xfcabc}] 0] eq {TACKY tacky::matrixrtc -1 MATRIXRTC RANDOM}}
check "a NULL it was handed is NULL" {[lindex [faulted tacky_matrixrtc_cryptor_encrypt=-5 {tacky::matrixrtc cryptor encrypt $c opus 0 1 1 \xfcabc}] 0] eq {TACKY tacky::matrixrtc -5 MATRIXRTC NULL}}
check "a frame that never fits is LENGTH" {[lindex [faulted tacky_matrixrtc_cryptor_encrypt=-6 {tacky::matrixrtc cryptor encrypt $c opus 0 1 1 \xfcabc}] 0] eq {TACKY tacky::matrixrtc -6 MATRIXRTC LENGTH}}
check "unfaulted, a frame" {[string length [tacky::matrixrtc cryptor encrypt $c opus 0 1 1 \xfcabc]] == 34}

puts "-- tacky_matrixrtc_policy_current_index"
set p [tacky::matrixrtc policy new]
tacky::matrixrtc policy membership $p 0 {}
check "a NULL is NULL" {[lindex [faulted tacky_matrixrtc_policy_current_index=-5 {tacky::matrixrtc policy current_index $p}] 0] eq {TACKY tacky::matrixrtc -5 MATRIXRTC NULL}}
check "unfaulted, index 0" {[tacky::matrixrtc policy current_index $p] == 0}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
