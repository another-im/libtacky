# The tackyotr extension's answers to what no input makes tacky-otr say: a
# panic caught below (INTERNAL, never read as a forgery) and no randomness
# for a key, said so. Run under tests/c/fault_shim.c, which answers a call
# named in ::env(TACKY_FAULT) without calling the real one (deps.mk
# test-otr). These were test_crypto_faults.tcl's OTR cases until 1.3.
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_otr_faults.tcl /path/to/_build/ext/otr
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::otr 0.1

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
set CRYPTO {TACKY tacky::otr 2 CRYPTO}
set INTERNAL {TACKY tacky::otr 4 INTERNAL}

puts "-- a panic below the boundary is no forgery"
check "dh_new: a caught panic is INTERNAL" {[faulted tacky_otr_dh_new=-6 {tacky::otr::dh_new}] eq [list $INTERNAL "key generation failed: internal error (tacky-otr code -6)"]}
check "dh_new: a NULL it was handed is INTERNAL too" {[lindex [faulted tacky_otr_dh_new=-4 {tacky::otr::dh_new}] 0] eq $INTERNAL}
check "dsa_generate: no randomness says so" {[faulted tacky_otr_dsa_generate=-1 {tacky::otr::dsa_generate}] eq [list $CRYPTO "key generation failed: the operating system gave no random bytes"]}

puts "-- and all of it works again"
check "dh_new answers" {[string match otrdh* [set h [tacky::otr::dh_new]]]}
tacky::otr::dh_free $h

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
