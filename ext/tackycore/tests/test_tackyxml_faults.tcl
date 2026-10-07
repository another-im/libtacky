# tacky::core's XML commands' answers to what no XML or node can make the FFI
# say: tacky_xml_parse's codes mapped to the names and numbers the XML
# calls had until 2026-10-07 -- ARG (1) and PANIC (4, a Rust panic caught at
# the boundary) -- and one this file does not know (OTHER, with the core's
# number). CLOSED and IO, which only the HTTP client ever answered, went
# with those calls.
# Run under tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the library (deps.mk test-tackycore):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackyxml_faults.tcl /path/to/_build/ext/tackycore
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
check "a parse fails when the shim says so, and only then" {[faulted tacky_xml_parse=-1 {tacky::core::xml::parse {<a xmlns='urn:t'/>}}] ne "" && [dict get [tacky::core::xml::parse {<a xmlns='urn:t'/>}] tag] eq "a"}

puts "-- every code has its name"
foreach {code want} {-1 {1 ARG} -6 {4 PANIC} -9 {-9 OTHER} 7 {7 OTHER}} {
    check "code $code is $want" {[faulted tacky_xml_parse=$code {tacky::core::xml::parse {<a xmlns='urn:t'/>}}] eq [list TACKY tacky::core {*}$want]}
}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
