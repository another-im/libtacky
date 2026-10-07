# tacky::core's TLS commands' answers to what no peer can make the library
# below it say: tacky_net_tls_new_trusting's codes besides ARG (TLS, a panic
# caught at the boundary, a build without TLS, and one this file does not
# know), an end of stream the library refuses, a library that has nothing
# to say after the end, and a write it refuses. Run under
# tests/c/fault_shim.c, which answers a call named in
# ::env(TACKY_FAULT) without calling the library (deps.mk test-core):
#
#   LD_PRELOAD=libtackyfault.so tclsh9.0 test_tls_faults.tcl /path/to/_build/ext/core /path/to/tls-test-server
set extdir [file normalize [lindex $argv 0]]
set server [file normalize [lindex $argv 1]]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[catch {uplevel 1 [list expr $cond]} r]} {
        puts "FAIL $name (raised: $r)"; incr ::fails; return
    }
    if {$r} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
# {errorcode message} of a script run under TACKY_FAULT=SPEC; {} when it did
# not raise.
proc faulted {spec script} {
    set ::env(TACKY_FAULT) $spec
    set rc [catch [list uplevel 1 $script] msg opts]
    unset ::env(TACKY_FAULT)
    return [expr {$rc ? [list [dict get $opts -errorcode] $msg] : {}}]
}

set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tackytls-faults-[pid]]
file mkdir $tmp
set pem [file join $tmp cert.pem]
set srv [open |[list $server --cert $pem] r+]
if {[gets $srv line] < 0 || ![regexp {^port (\d+)$} $line -> port]} {
    puts "FAIL the test server did not start: $line"
    exit 1
}
proc request {chan path} {
    fconfigure $chan -translation binary
    puts -nonewline $chan "GET $path HTTP/1.1\r\nHost: localhost\r\n\r\n"
    flush $chan
}

puts "-- a layer that cannot be made"
foreach {code name} {2 TLS 3 PANIC 4 UNAVAILABLE 77 OTHER} {
    set s [socket localhost $port]
    check "tacky_net_tls_new_trusting's $code is $name, and the socket is left plain" \
        {[lindex [faulted tacky_net_tls_new_trusting=$code {tacky::core::net::tls::import $s -servername localhost -cafile $pem}] 0] eq [list TACKY tacky::core::net::tls $code $name] && [catch {tacky::core::net::tls::status $s}]}
    close $s
}

puts "-- the end of the stream"
# A cut without close_notify that the library refuses at the end itself.
set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
request $s /truncate
set r [faulted tacky_net_tls_eof=2 {read $s}]
# The real path gives the same errorcode (the end accepted, then the read's
# truncation), so the message tells the branches apart: this one is the
# refusal of the end, not the library's truncation.
check "an end the library refuses is the read's TLS error, named as the end's refusal" {[lindex $r 0] eq {TACKY tacky::core::net::tls 2 TLS} && [string match {tls: the end of the stream was refused*} [lindex $r 1]]}
check "and stands: the next read raises it too" {[catch {read $s} m o] && [dict get $o -errorcode] eq {TACKY tacky::core::net::tls 2 TLS}}
close $s
# The end told, and the library still with nothing to say about it: the
# layer names the truncation itself rather than reading again for ever.
set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
tacky::core::net::tls::handshake $s
request $s /close
set r [faulted tacky_net_tls_read=5 {read $s}]
check "a library that only ever says wait after the end is a truncation, named" \
    {[lindex $r 0] eq {TACKY tacky::core::net::tls 2 TLS} && [string match {*closed without close_notify (truncated)*} [lindex $r 1]]}
close $s

puts "-- a write the library refuses"
set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
tacky::core::net::tls::handshake $s
fconfigure $s -translation binary
set r [faulted tacky_net_tls_write=2 {puts -nonewline $s "GET /hello HTTP/1.1\r\n\r\n"; flush $s}]
check "is the write's TLS error" {[lindex $r 0] eq {TACKY tacky::core::net::tls 2 TLS}}
check "and every write after it raises the same" {[catch {puts -nonewline $s x; flush $s} m o] && [dict get $o -errorcode] eq {TACKY tacky::core::net::tls 2 TLS}}
catch {close $s}

close $srv
file delete -force $tmp
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
