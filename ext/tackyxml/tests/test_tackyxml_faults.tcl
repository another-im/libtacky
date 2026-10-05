# The tackyxml extension's answers to what no XML or node can make the FFI
# say: every code of axs_parse_element mapped to its name -- PANIC (a Rust
# panic caught at the boundary), the two the HTTP client used to answer and
# that stay reserved (CLOSED, IO), and one this file does not know (OTHER).
# Run under ext/common/tests/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the library (deps.mk test-tackyxml):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackyxml_faults.tcl /path/to/_build/ext/tackyxml
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tackyxml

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
check "a parse fails when the shim says so, and only then" {[faulted axs_parse_element=1 {tacky::xml::parse {<a xmlns='urn:t'/>}}] ne "" && [dict get [tacky::xml::parse {<a xmlns='urn:t'/>}] tag] eq "a"}

puts "-- every code has its name"
foreach {code name} {1 ARG 2 CLOSED 3 IO 4 PANIC 99 OTHER} {
    check "code $code is $name" {[faulted axs_parse_element=$code {tacky::xml::parse {<a xmlns='urn:t'/>}}] eq [list ATCL tackyxml $code $name]}
}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
