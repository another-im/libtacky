# The tackyolm extension's answers to what no input makes tacky-olm say: no
# randomness (RANDOM), a NULL it was handed (NULL), a result that will not
# fit however it is asked for (LENGTH), a panic caught below (INTERNAL) and
# a status the binding does not know (OTHER, with its number). Run under
# tests/c/fault_shim.c, which answers a call named in ::env(TACKY_FAULT)
# without calling the real one (deps.mk test-olm):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_olm_faults.tcl /path/to/_build/ext/olm
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::olm 0.1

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

puts "-- tacky_olm_account_new"
set r [faulted tacky_olm_account_new=-1 {tacky::olm account new}]
check "no randomness is RANDOM, saying so" {[lindex $r 0] eq {TACKY tacky::olm -1 OLM RANDOM} && [lindex $r 1] eq "::tacky::olm::account::new: the operating system gave no random bytes"}
check "a code the binding does not know is OTHER, with its number" {[lindex [faulted tacky_olm_account_new=-42 {tacky::olm account new}] 0] eq {TACKY tacky::olm -42 OLM OTHER}}
set acc [tacky::olm account new]
check "unfaulted, an account" {[string match olmaccount* $acc]}

puts "-- tacky_olm_account_ed25519"
check "a NULL Olm was handed is NULL" {[lindex [faulted tacky_olm_account_ed25519=-5 {tacky::olm account identity $acc}] 0] eq {TACKY tacky::olm -5 OLM NULL}}
check "unfaulted, the identity" {[llength [tacky::olm account identity $acc]] == 4}

puts "-- tacky_olm_group_session_key"
set g [tacky::olm group new]
set r [faulted tacky_olm_group_session_key=-6 {tacky::olm group session_key $g}]
check "a result that never fits is LENGTH" {[lindex $r 0] eq {TACKY tacky::olm -6 OLM LENGTH}}
check "a panic caught below is INTERNAL" {[lindex [faulted tacky_olm_group_session_key=-7 {tacky::olm group session_key $g}] 0] eq {TACKY tacky::olm -7 OLM INTERNAL}}
check "unfaulted, a session key" {[string length [tacky::olm group session_key $g]] > 100}

puts "-- tacky_olm_session_encrypt"
tacky::olm account generate_one_time_keys $acc 1
set s [tacky::olm session outbound $acc [dict get [tacky::olm account identity $acc] curve25519] [lindex [tacky::olm account one_time_keys $acc] 1]]
check "an encrypt that never fits is LENGTH" {[lindex [faulted tacky_olm_session_encrypt=-6 {tacky::olm session encrypt $s text}] 0] eq {TACKY tacky::olm -6 OLM LENGTH}}
check "unfaulted, a pre-key message" {[dict get [tacky::olm session encrypt $s text] type] == 0}

puts "-- tacky_olm_sas_bytes"
set a [tacky::olm sas new]
set b [tacky::olm sas new]
tacky::olm sas establish $a [tacky::olm sas public_key $b]
check "a NULL Olm was handed is NULL" {[lindex [faulted tacky_olm_sas_bytes=-5 {tacky::olm sas bytes $a info}] 0] eq {TACKY tacky::olm -5 OLM NULL}}
check "unfaulted, six bytes" {[string length [tacky::olm sas bytes $a info]] == 6}

puts "-- tacky_olm_keypair_new"
check "no randomness is RANDOM" {[lindex [faulted tacky_olm_keypair_new=-1 {tacky::olm keypair new}] 0] eq {TACKY tacky::olm -1 OLM RANDOM}}
check "unfaulted, a keypair" {[string match olmkeypair* [tacky::olm keypair new]]}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
