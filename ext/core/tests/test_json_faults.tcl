# tacky::core's JSON commands' answers to what no text can make the FFI say:
# tacky_json_parse's codes mapped to the names and numbers tacky::core::xml
# uses -- ARG (1) and PANIC (4, a Rust panic caught at the boundary) -- and
# one this file does not know (OTHER, with the core's number).
# Run under tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the library (deps.mk test-core):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_json_faults.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::core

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

puts "-- the shim is in place"
check "a parse fails when the shim says so, and only then" {[faulted tacky_json_parse=-1 {tacky::core::json::parse {[1]}}] ne "" && [tacky::core::json::parse {[1]}] eq "1"}

puts "-- every code has its name"
foreach {code want} {-1 {1 ARG} -6 {4 PANIC} -9 {-9 OTHER} 7 {7 OTHER}} {
    check "code $code is $want" {[faulted tacky_json_parse=$code {tacky::core::json::parse {[1]}}] eq [list TACKY tacky::core {*}$want]}
}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
