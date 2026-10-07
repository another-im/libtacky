# The tacky::stream commands' answers to what no config or network can make
# the stream core say: a handle that cannot be made (tacky_stream_new's NULL,
# out of memory), and tacky_stream_connect's code for a panic caught at the
# boundary (PANIC) and one this file does not know (OTHER). Run under
# ext/common/tests/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the core (deps.mk test-tackycore):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackystream_faults.tcl /path/to/_build/ext/tackycore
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

puts "-- new"
check "a stream that cannot be made is PANIC" {[faulted tacky_stream_new=1 {tacky::stream new -command list}] eq {ATCL tackycore -6 PANIC}}
set h [tacky::stream new -command list]
check "and nothing of it is left: the next new is a handle, and answers" {[regexp {^tackystream\d+$} $h] && [dict get [tacky::stream stats $h] bytes_in] == 0}

puts "-- connect"
set cfg {domain example.test endpoint tcp host 127.0.0.1 port 1 tls none}
check "a panic below the boundary is PANIC" {[faulted tacky_stream_connect=-6 {tacky::stream connect $h $cfg}] eq {ATCL tackycore -6 PANIC}}
check "a code the binding does not know is OTHER, with its number" {[faulted tacky_stream_connect=-42 {tacky::stream connect $h $cfg}] eq {ATCL tackycore -42 OTHER}}
check "LENGTH has its name (no connect answers it; the table is one)" {[faulted tacky_stream_connect=-4 {tacky::stream connect $h $cfg}] eq {ATCL tackycore -4 LENGTH}}
check "the handle is still unconnected after them" {[catch {tacky::stream info $h}] && [lindex $::errorCode 3] eq "STATE"}
tacky::stream destroy $h

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
