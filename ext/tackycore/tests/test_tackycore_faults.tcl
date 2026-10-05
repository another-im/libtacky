# The tackycore extension's answers to what no frame can make the core say:
# a core that cannot be opened (tacky_core_open's NULL), and tacky_core_call's
# code for a panic caught at the boundary (PANIC) and one this file does not
# know (OTHER). Run under ext/common/tests/fault_shim.c, which answers a call
# named in ::env(TACKY_FAULT) without calling the core (deps.mk
# test-tackycore):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackycore_faults.tcl /path/to/_build/ext/tackycore
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tackycore

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# The errorcode a script raised with under TACKY_FAULT=SPEC, "" when it did not.
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [dict get $opts -errorcode] : ""}]
}

puts "-- open"
check "a core that cannot be opened is PANIC, with -command or without" \
    {[faulted tacky_core_open=1 {tacky::core open}] eq {ATCL tackycore 2 PANIC} &&
     [faulted tacky_core_open=1 {tacky::core open -command list}] eq {ATCL tackycore 2 PANIC}}
set h [tacky::core open -command list]
check "and nothing of it is left: the next open is the next handle, and works" \
    {[regexp {^tackycore\d+$} $h] && [tacky::core call $h {["core","role",{},1]}] eq {["result",1,{"role":"client"}]}}

puts "-- call"
check "a panic below the boundary is PANIC" {[faulted tacky_core_call=2 {tacky::core call $h {["core","role",{},2]}}] eq {ATCL tackycore 2 PANIC}}
check "a code the binding does not know is OTHER, with its number" {[faulted tacky_core_call=9 {tacky::core call $h {["core","role",{},3]}}] eq {ATCL tackycore 9 OTHER}}
check "the handle still answers after both" {[tacky::core call $h {["core","role",{},4]}] eq {["result",4,{"role":"client"}]}}
tacky::core destroy $h

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
