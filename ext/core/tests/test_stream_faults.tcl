# The tacky::core::stream commands' answers to what no config or network can make
# the stream core say: a handle that cannot be made (tacky_stream_new's NULL,
# out of memory), tacky_stream_connect's code for a panic caught at the
# boundary (PANIC) and one this file does not know (OTHER), and a poll that
# fails in the delivery pass (a background error, then closed io). Run under
# tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the core (deps.mk test-core):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_stream_faults.tcl /path/to/_build/ext/core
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

# What a script answered under TACKY_FAULT=SPEC.
proc faulted_value {spec script} {
    set ::env(TACKY_FAULT) $spec
    try { uplevel 1 $script } finally { unset ::env(TACKY_FAULT) }
}

puts "-- new"
check "a stream that cannot be made is PANIC" {[faulted tacky_stream_new=1 {tacky::core::stream new -command list}] eq {TACKY tacky::core -6 PANIC}}
set h [tacky::core::stream new -command list]
check "and the next new still makes a handle that answers" {[regexp {^tackystream\d+$} $h] && [dict get [tacky::core::stream stats $h] bytes_in] == 0}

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

puts "-- an event of a kind the binding does not know"
# Every other poll answers kind 200, which no core sends: it is skipped, and
# the real events between arrive as they would.
set ::evs {}
set ::bg {}
set h [tacky::core::stream new -command on_ev]
set ::env(TACKY_FAULT) tacky_stream_poll=200
tacky::core::stream connect $h [list domain example.test endpoint tcp host 127.0.0.1 port $deadport tls none]
set tid [after 5000 {set ::tick timeout}]
while {"closed" ni [lmap e $::evs {lindex $e 0}] && $::tick ne "timeout"} { vwait ::tick }
after cancel $tid
unset ::env(TACKY_FAULT)
check "the unknown kind is skipped: closed arrives, and only known kinds" {[lindex $::evs end 0] eq "closed" && [llength [lmap e $::evs {expr {[lindex $e 0] in {log trace closed} ? [continue] : 1}}]] == 0}
check "and no background error came of it" {$::bg eq {}}
tacky::core::stream destroy $h

puts "-- a binding longer than the buffer"
set h [tacky::core::stream new -command list]
set b [faulted_value tacky_stream_binding=80 {tacky::core::stream binding $h end-point}]
check "is asked for again with room, and comes back whole" {$b eq [string repeat Z 80]}
set b [faulted_value tacky_stream_binding=32 {tacky::core::stream binding $h exporter}]
check "and one that fits needs no second call" {$b eq [string repeat Z 32]}
tacky::core::stream destroy $h

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
