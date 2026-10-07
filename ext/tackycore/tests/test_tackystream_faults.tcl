# The tacky::core::stream commands' answers to what no config or network can make
# the stream core say: a handle that cannot be made (tacky_stream_new's NULL,
# out of memory), tacky_stream_connect's code for a panic caught at the
# boundary (PANIC) and one this file does not know (OTHER), and a poll that
# fails in the delivery pass (a background error, then closed io). Run under
# tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the core (deps.mk test-tackycore):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tackystream_faults.tcl /path/to/_build/ext/tackycore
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

puts "-- new"
check "a stream that cannot be made is PANIC" {[faulted tacky_stream_new=1 {tacky::core::stream new -command list}] eq {TACKY tacky::core -6 PANIC}}
set h [tacky::core::stream new -command list]
check "and nothing of it is left: the next new is a handle, and answers" {[regexp {^tackystream\d+$} $h] && [dict get [tacky::core::stream stats $h] bytes_in] == 0}

puts "-- connect"
set cfg {domain example.test endpoint tcp host 127.0.0.1 port 1 tls none}
check "a panic below the boundary is PANIC" {[faulted tacky_stream_connect=-6 {tacky::core::stream connect $h $cfg}] eq {TACKY tacky::core -6 PANIC}}
check "a code the binding does not know is OTHER, with its number" {[faulted tacky_stream_connect=-42 {tacky::core::stream connect $h $cfg}] eq {TACKY tacky::core -42 OTHER}}
check "LENGTH has its name (no connect answers it; the table is one)" {[faulted tacky_stream_connect=-4 {tacky::core::stream connect $h $cfg}] eq {TACKY tacky::core -4 LENGTH}}
check "the handle is still unconnected after them" {[catch {tacky::core::stream info $h}] && [lindex $::errorCode 3] eq "STATE"}
tacky::core::stream destroy $h

puts "-- a poll that fails"
# A port nobody listens on: the core has a CLOSED to deliver, and the wake
# comes; the poll under the shim answers PANIC.
set dead [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set deadport [lindex [fconfigure $dead -sockname] 2]
close $dead
set ::bg {}
set ::evs {}
set ::tick 0
interp bgerror {} [list apply {{msg opts} { lappend ::bg [dict get $opts -errorcode] $msg; set ::tick 1 }}]
proc on_ev {h kind data} { lappend ::evs [list $kind $data]; set ::tick 1 }
set h [tacky::core::stream new -command on_ev]
set ::env(TACKY_FAULT) tacky_stream_poll=-6
tacky::core::stream connect $h [list domain example.test endpoint tcp host 127.0.0.1 port $deadport tls none]
set tid [after 5000 {set ::tick timeout}]
while {[llength $::evs] == 0 && $::tick ne "timeout"} { vwait ::tick }
after cancel $tid
unset ::env(TACKY_FAULT)
check "and the stream's end: closed {reason io}, poll failed" {[llength $::evs] == 1 && [lindex $::evs 0 0] eq "closed" && [dict get [lindex $::evs 0 1] reason] eq "io" && [string match {poll failed*} [dict get [lindex $::evs 0 1] text]]}
after 300 {set ::tick done}
vwait ::tick
# A background error is reported when the loop is idle, after the event.
check "the failed poll is a background error, PANIC, with the core's words" {[lindex $::bg 0] eq {TACKY tacky::core -6 PANIC} && [lindex $::bg 1] ne ""}
check "nothing more from that handle: its real CLOSED is not polled" {[llength $::evs] == 1}
check "and the handle still answers" {[dict exists [tacky::core::stream stats $h] bytes_in]}
tacky::core::stream destroy $h

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
