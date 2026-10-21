# tacky::core's net commands' answers to what no input can make the library
# below them say: a connect that cannot start (tacky_net_socket_new's
# NULL, the thread that would not start), a poll that fails (a panic caught
# at the boundary), and a cancel the library refuses, each with the codes
# it has a name for and one it does not. Run under tests/c/fault_shim.c,
# which answers a call named in ::env(TACKY_FAULT) without calling the
# library (deps.mk test-core):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_net_faults.tcl /path/to/_build/ext/core
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[catch {uplevel 1 [list expr $cond]} r]} {
        puts "FAIL $name (raised: $r)"; incr ::fails; return
    }
    if {$r} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}
proc wait_for {cond {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $cond]]} {
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return 0 }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
    return 1
}
array set got {}
proc cb {token d} { lappend ::got($token) $d }

set l [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set port [lindex [fconfigure $l -sockname] 2]

puts "-- a connect that cannot start"
set r [faulted tacky_net_socket_new_via=0 {tacky::core::net::socket::connect 127.0.0.1 $port -command cb}]
check "tacky_net_socket_new_via's NULL is IO, {TACKY tacky::core::net::socket 3 IO}" {[lindex $r 0] eq {TACKY tacky::core::net::socket 3 IO} && [string match {cannot start the connect*} [lindex $r 1]]}
after 200 {set ::tick 0}; vwait ::tick
check "and no CB comes of it" {[array size got] == 0}
check "the next connect is fine" {[set t [tacky::core::net::socket::connect 127.0.0.1 $port -command cb]] ne "" && [wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] ok] == 1}
close [dict get [lindex $got($t) 0] channel]

puts "-- a poll that fails"
set ::env(TACKY_FAULT) tacky_net_socket_poll=4
set t [tacky::core::net::socket::connect 127.0.0.1 $port -command cb]
check "CB is called once, ok 0 kind io, the failure in its words" {[wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] ok] == 0 && [dict get [lindex $got($t) 0] kind] eq "io" && [string match {poll failed: *} [dict get [lindex $got($t) 0] error]]}
unset ::env(TACKY_FAULT)
after 200 {set ::tick 0}; vwait ::tick
check "and only once" {[llength $got($t)] == 1}

puts "-- a poll that says what the library never says"
set ::env(TACKY_FAULT) tacky_net_socket_poll=142
set t [tacky::core::net::socket::connect 127.0.0.1 $port -command cb]
check "a failure of a kind the binding does not know is kind io" {[wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] ok] == 0 && [dict get [lindex $got($t) 0] kind] eq "io"}
unset ::env(TACKY_FAULT)
# A wake whose poll answers not done: nothing is delivered, and the connect
# waits for the next wake, which this one never has. Deleting its
# interpreter frees it.
set kid [interp create]
$kid eval [list lappend auto_path $extdir]
$kid eval {package require tacky::core}
set ::kidgot {}
interp alias $kid cb {} lappend ::kidgot
set ::env(TACKY_FAULT) tacky_net_socket_poll=100
set t [$kid eval [list tacky::core::net::socket::connect 127.0.0.1 $port -command cb]]
after 300 {set ::tick 0}; vwait ::tick
unset ::env(TACKY_FAULT)
check "a poll that is not done delivers nothing" {$::kidgot eq {}}
interp delete $kid
after 100 {set ::tick 0}; vwait ::tick
check "and its interpreter goes cleanly, with no CB" {$::kidgot eq {}}

puts "-- a cancel the library refuses"
foreach {code name} {1 ARG 2 STATE 3 IO 4 PANIC 77 OTHER} {
    set t [tacky::core::net::socket::connect 10.255.255.1 9 -timeout 10000 -command cb]
    set r [faulted tacky_net_socket_cancel=$code {tacky::core::net::socket::cancel $t}]
    check "tacky_net_socket_cancel's $code is $name" {[lindex $r 0] eq [list TACKY tacky::core::net::socket $code $name]}
    tacky::core::net::socket::cancel $t
    check "and a cancel after it still ends the connect" {[wait_for {[info exists ::got($t)]} 2000] && [dict get [lindex $got($t) 0] kind] in {cancelled io}}
}
close $l

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
