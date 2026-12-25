# Test of tacky::core's TLS commands under tclsh 9: TLS as a stacked channel
# (tacky::core::net::tls::import/socket/handshake/status, HTTP-TCL.md §2) over
# tacky-core's sans-io rustls object. Plain asserts like the sibling suites.
#
# The TLS peer is tacky-core's tls-test-server (examples/tls_test_server.rs,
# `make tls-test-server`): HTTP/1.1 over rustls with a
# certificate it makes at start and writes as PEM, trusted here with
# -cafile. The plain-TCP peers (one that hangs up, one that answers
# garbage) run in this interpreter's event loop.
#
# Usage: tclsh9.0 test_tls.tcl /path/to/_build/ext/core /path/to/tls-test-server
#   The shared Rust library, libtacky_core.so, lives beside tackycore.so.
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
# The symbolic error name a script raised with, "OK" when it did not raise,
# "TCL" for an error with no TACKY errorcode.
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg opts]} {
        set ec [dict get $opts -errorcode]
        if {[lindex $ec 0] eq "TACKY"} { return [lindex $ec 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc errcode {script} {
    if {[catch [list uplevel 1 $script] msg opts]} { return [dict get $opts -errorcode] }
    return ""
}
# Pump the event loop until COND (an expr) holds or timeoutMs passed; 1 when
# it held.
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

# ---- the TLS peer -----------------------------------------------------------
set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tackytls-test-[pid]]
file mkdir $tmp
set pem [file join $tmp cert.pem]
set srv [open |[list $server --cert $pem] r+]
if {[gets $srv line] < 0 || ![regexp {^port (\d+)$} $line -> port]} {
    puts "FAIL the test server did not start: $line"
    exit 1
}
check "the test server wrote its certificate" {[file size $pem] > 0}

puts "-- package and command surface"
check "package version" {[package present tacky::core] eq "0.1"}
check "four commands in ::tacky::core::net::tls" {[lsort [info commands ::tacky::core::net::tls::*]] eq [lsort {::tacky::core::net::tls::import ::tacky::core::net::tls::socket ::tacky::core::net::tls::handshake ::tacky::core::net::tls::status}]}
check "import with no arguments is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::tls::import}]]}
check "import with a dangling option is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::tls::import stdin -servername}]]}
check "import needs -servername" {[errname {tacky::core::net::tls::import stdin -cafile x}] eq "ARG"}
check "import refuses an unknown option" {[errname {tacky::core::net::tls::import stdin -bogus x}] eq "ARG"}
check "import of no channel is Tcl's error" {[string match {can not find channel*} [errmsg {tacky::core::net::tls::import nosuch -servername localhost}]]}
set ro [open $pem r]
check "import refuses a channel that is not read-write" {[errname {tacky::core::net::tls::import $ro -servername localhost}] eq "ARG"}
close $ro
check "socket wants a host and a port" {[string match {wrong # args*} [errmsg {tacky::core::net::tls::socket localhost}]]}
check "socket is a client: -server is refused" {[errname {tacky::core::net::tls::socket -server cmd localhost 0}] eq "ARG"}
check "handshake and status want a channel" {[string match {wrong # args*} [errmsg {tacky::core::net::tls::handshake}]] && [string match {wrong # args*} [errmsg {tacky::core::net::tls::status a b}]]}
check "status of a plain channel is BAD_CHANNEL" {[errname {tacky::core::net::tls::status stdout}] eq "BAD_CHANNEL"}
check "handshake of a plain channel is BAD_CHANNEL" {[errname {tacky::core::net::tls::handshake stdout}] eq "BAD_CHANNEL"}
check "a server name that is not a name is ARG" {[errname {tacky::core::net::tls::socket -servername "not a name!" localhost $port}] eq "ARG"}
check "a missing -cafile is ARG and named" {[errname {tacky::core::net::tls::socket -cafile /nonexistent.pem localhost $port}] eq "ARG" && [string match {*ca_file*} [errmsg {tacky::core::net::tls::socket -cafile /nonexistent.pem localhost $port}]]}
check "a refused connection is the socket's own error" {[errname {tacky::core::net::tls::socket localhost 1}] eq "TCL" && [string match {*refused*} [errmsg {tacky::core::net::tls::socket localhost 1}]]}

# One request over a blocking channel, the answer read to its end.
proc get_blocking {chan path} {
    fconfigure $chan -translation binary
    puts -nonewline $chan "GET $path HTTP/1.1\r\nHost: localhost\r\n\r\n"
    flush $chan
    return [read $chan]
}

puts "-- blocking"
set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
check "socket answers a channel" {$s in [file channels]}
set st [tacky::core::net::tls::status $s]
check "before any I/O the handshake is pending" {[dict get $st handshake] eq "pending" && [dict get $st server_name] eq "localhost" && [dict get $st alpn] eq ""}
check "handshake runs it to the end" {[tacky::core::net::tls::handshake $s] == 1}
set st [tacky::core::net::tls::status $s]
check "status after it: done, TLS 1.3, http/1.1" {[dict get $st handshake] eq "done" && [dict get $st protocol] eq "TLSv1_3" && [dict get $st alpn] eq "http/1.1" && [dict get $st cipher] ne "" && [dict get $st error] eq ""}
check "a second handshake is 1 at once" {[tacky::core::net::tls::handshake $s] == 1}
check "driver options are the socket's (-peername)" {[lindex [fconfigure $s -peername] 0] eq "127.0.0.1"}
check "and -error is empty" {[fconfigure $s -error] eq ""}
set r [get_blocking $s /hello]
check "a request and its answer" {[string match "HTTP/1.1 200 OK*" $r] && [string match "*\r\n\r\nhello over tls" $r]}
check "the end after close_notify is a clean eof" {[eof $s]}
check "status says the peer closed" {[dict get [tacky::core::net::tls::status $s] peer_closed]}
close $s

set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
set r [get_blocking $s /bytes/300000]
regexp {\r\n\r\n(.*)$} $r -> body
check "the first write drives the handshake; 300000 bytes arrive whole" {[string length $body] == 300000 && [string range $body 0 27] eq "abcdefghijklmnopqrstuvwxyzab"}
close $s

set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
set big [string repeat "0123456789" 50000]
fconfigure $s -translation binary
puts -nonewline $s "POST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Type: text/plain\r\nContent-Length: [string length $big]\r\n\r\n$big"
flush $s
set r [read $s]
regexp {\r\n\r\n(.*)$} $r -> body
check "a 500000-byte upload is echoed" {$body eq $big && [string match "*X-Method: POST*" $r]}
close $s

set s [tacky::core::net::tls::socket -cafile $pem -servername localhost 127.0.0.1 $port]
check "-servername names the peer when the host is an address" {[tacky::core::net::tls::handshake $s] == 1 && [dict get [tacky::core::net::tls::status $s] server_name] eq "localhost"}
close $s
set s [tacky::core::net::tls::socket -cafile $pem 127.0.0.1 $port]
check "an IP address is verified against the certificate's address" {[tacky::core::net::tls::handshake $s] == 1}
close $s

set plain [socket localhost $port]
check "import stacks on a socket and keeps its name" {[tacky::core::net::tls::import $plain -servername localhost -cafile $pem] eq $plain}
set r [get_blocking $plain /chunked]
check "and it works" {[string match "*6\r\nhello \r\n5\r\nworld\r\n0*" $r]}
close $plain

puts "-- verification failures are channel errors"
set s [tacky::core::net::tls::socket localhost $port]
check "without the anchor the handshake fails, named" {[string match {*invalid peer certificate*} [errmsg {tacky::core::net::tls::handshake $s}]]}
check "with the TACKY errorcode" {[errcode {tacky::core::net::tls::handshake $s}] eq {TACKY tacky::core::net::tls 2 TLS}}
check "status carries the error" {[string match {*invalid peer certificate*} [dict get [tacky::core::net::tls::status $s] error]]}
close $s
set s [tacky::core::net::tls::socket localhost $port]
fconfigure $s -translation binary
puts -nonewline $s "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
set rc [catch {flush $s} msg opts]
check "flush raises the verification failure" {$rc == 1 && [string match {*invalid peer certificate*} $msg] && [dict get $opts -errorcode] eq {TACKY tacky::core::net::tls 2 TLS}}
check "and so does read" {[string match {*invalid peer certificate*} [errmsg {read $s}]]}
catch {close $s}
set s [tacky::core::net::tls::socket -cafile $pem -servername elsewhere.test localhost $port]
check "a wrong name fails, named" {[string match {*not valid for name*} [errmsg {tacky::core::net::tls::handshake $s}]]}
close $s

puts "-- the end of the stream"
proc collect {chan} {
    if {[catch {read $chan} data]} {
        set ::got(error) $data
        fileevent $chan readable {}
        return
    }
    append ::got(data) $data
    if {[eof $chan]} { set ::got(eof) 1; fileevent $chan readable {} }
}
proc get_async {path {cafile ""} {extra {}}} {
    array unset ::got
    set ::got(data) ""
    set opts [expr {$cafile ne "" ? [list -cafile $cafile] : {}}]
    set chan [tacky::core::net::tls::socket {*}$opts {*}$extra -async localhost $::port]
    fconfigure $chan -blocking 0 -translation binary
    fileevent $chan writable [list apply {{chan path} {
        fileevent $chan writable {}
        if {[catch {
            puts -nonewline $chan "GET $path HTTP/1.1\r\nHost: localhost\r\n\r\n"
            flush $chan
        } e]} { set ::got(error) $e; return }
        fileevent $chan readable [list collect $chan]
    }} $chan $path]
    wait_for {[info exists ::got(eof)] || [info exists ::got(error)]} 10000
    return $chan
}
set c [get_async /truncate $pem]
check "a cut without close_notify: the data, then an error naming it" {[string match "*cut short" $::got(data)] && [info exists ::got(error)] && [string match {*truncated*} $::got(error)] && ![info exists ::got(eof)]}
close $c
set c [get_async /close $pem]
check "close_notify then the end: the data and a clean eof" {[string match "*closed cleanly" $::got(data)] && [info exists ::got(eof)] && ![info exists ::got(error)]}
close $c

puts "-- non-blocking, event driven"
set c [get_async /bytes/200000 $pem]
regexp {\r\n\r\n(.*)$} $::got(data) -> body
check "an async connect, fileevents both ways, 200000 bytes" {[info exists ::got(eof)] && [string length $body] == 200000}
close $c
set c [get_async /drip/20000 $pem]
regexp {\r\n\r\n(.*)$} $::got(data) -> body
check "an answer that drips in over many records" {[info exists ::got(eof)] && [string length $body] == 20000}
close $c
set c [get_async /hello]
check "an untrusted root in the event loop is a read error, named" {[info exists ::got(error)] && [string match {*invalid peer certificate*} $::got(error)]}
catch {close $c}

set c [tacky::core::net::tls::socket -cafile $pem -async localhost $port]
fconfigure $c -blocking 0
set n 0
while {![set done [tacky::core::net::tls::handshake $c]] && $n < 500} { incr n; after 5; update }
check "a non-blocking handshake: 0 while running, then 1" {$done == 1 && $n > 0}
close $c

# The shape tacky/http uses: its own connect, import on the connected
# socket, and tacky::core::net::tls::handshake called on each readable event until it
# answers 1; only then the request.
array unset ::got
set ::got(data) ""
set ::hs {}
set c [socket localhost $port]
fconfigure $c -blocking 0 -translation binary
tacky::core::net::tls::import $c -servername localhost -cafile $pem
proc on_hs {c} {
    if {[catch {tacky::core::net::tls::handshake $c} r]} { set ::got(error) $r; fileevent $c readable {}; return }
    lappend ::hs $r
    if {$r} {
        fileevent $c readable [list collect $c]
        puts -nonewline $c "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
        flush $c
    }
}
fileevent $c readable [list on_hs $c]
tacky::core::net::tls::handshake $c
wait_for {[info exists ::got(eof)] || [info exists ::got(error)]} 5000
check "handshake on readable events, then the request" {[lindex $::hs end] == 1 && [info exists ::got(eof)] && [string match "*hello over tls" $::got(data)]}
close $c

# A big upload in non-blocking mode: the writes fill the socket, the rest
# waits and goes out on writable.
array unset ::got
set ::got(data) ""
set c [tacky::core::net::tls::socket -cafile $pem -async localhost $port]
fconfigure $c -blocking 0 -translation binary -buffering full
set big [string repeat "abcdefghij" 200000]
puts -nonewline $c "POST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Length: [string length $big]\r\n\r\n$big"
flush $c
fileevent $c readable [list collect $c]
wait_for {[info exists ::got(eof)] || [info exists ::got(error)]} 20000
regexp {\r\n\r\n(.*)$} $::got(data) -> body
check "a 2000000-byte upload, non-blocking, echoed whole" {[info exists ::got(eof)] && $body eq $big}
close $c

puts "-- a channel below that stalls or fails"
# The layer over a reflected channel the test steers: it relays to a socket
# on the test server, and its writes can be made to answer EAGAIN until a
# time (stall), to take only `budget` bytes more and then answer EAGAIN
# (partial), to fail, or to answer EAGAIN until it is asked to take 256 KiB
# and fail the time after (failhigh); its reads can be made to fail
# (readfail). Its writes can also post a writable event on itself from
# inside the layer's write, once (notify), as a TCP socket ending an async
# connect notifies from inside a raw call; or block while the channel is
# blocking (two seconds, standing in for a peer that stopped reading) and
# answer EAGAIN while it is not (blockstall). Its next `readeintr` reads and
# `writeeintr` writes, in any mode, answer EINTR, a signal interrupting the
# socket (a reflected channel's error -4 is errno 4). It records the
# interest the layer asks of it, and the blocking mode it is given, or,
# with `refuse` set, refuses to be given one.
namespace eval relay { variable mode pass until 0 sent 0 watch {} sock {} budget 0 armed 0 blocking 1 posted 0 readeintr 0 writeeintr 0 refuse 0 }
proc relay::cmd {op chan args} {
    variable mode; variable until; variable sent; variable watch; variable sock; variable budget; variable armed
    variable blocking; variable posted; variable readeintr; variable writeeintr; variable refuse
    switch -- $op {
        initialize { return {initialize finalize watch read write blocking} }
        finalize { catch {close $sock} }
        blocking {
            if {$refuse} { error "the relay has one mode" }
            set blocking [lindex $args 0]
        }
        watch { set watch [lindex $args 0] }
        read {
            if {$readeintr > 0} { incr readeintr -1; return -code error -4 }
            if {$mode eq "readfail"} { error "the relay's read failed" }
            set d [read $sock [lindex $args 0]]
            if {$d eq "" && ![eof $sock]} { return -code error EAGAIN }
            return $d
        }
        write {
            set data [lindex $args 0]
            if {$writeeintr > 0} { incr writeeintr -1; return -code error -4 }
            if {$mode eq "fail"} { error "the relay failed" }
            if {$mode eq "notify" && !$posted} {
                set posted 1
                chan postevent $chan write
            }
            if {$mode eq "blockstall"} {
                if {!$blocking} { return -code error EAGAIN }
                after 2000
            }
            if {$mode eq "stall" && [clock milliseconds] < $until} { return -code error EAGAIN }
            if {$mode eq "failhigh"} {
                if {[string length $data] >= 262144} {
                    if {$armed} { error "the relay failed" }
                    set armed 1
                }
                return -code error EAGAIN
            }
            if {$mode eq "partial"} {
                if {$budget <= 0} { return -code error EAGAIN }
                set data [string range $data 0 $budget-1]
                incr budget -[string length $data]
            }
            puts -nonewline $sock $data
            flush $sock
            incr sent [string length $data]
            return [string length $data]
        }
    }
}
proc relay_open {args} {
    set relay::sock [socket localhost $::port]
    fconfigure $relay::sock -blocking 0 -translation binary
    set relay::mode pass
    set relay::sent 0
    set relay::watch {}
    set relay::posted 0
    set relay::refuse 0
    set r [chan create {read write} relay::cmd]
    tacky::core::net::tls::import $r -servername localhost -cafile $::pem {*}$args
    return $r
}
# A non-blocking write is done once rustls has the plaintext; the ciphertext
# the socket would not take waits in the layer, which a close used to try
# once and free, cutting the stream short.
set r [relay_open]
check "a handshake over the relay" {[tacky::core::net::tls::handshake $r] == 1}
fconfigure $r -blocking 0 -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 100000}]
set before $relay::sent
puts -nonewline $r "POST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10000\r\n\r\n[string repeat x 10000]"
flush $r
check "stalled below, the write is done and its ciphertext waits in the layer" {$relay::sent == $before && "write" in $relay::watch}
set relay::until [expr {[clock milliseconds] + 150}]
close $r
check "a close sends what the layer held once the channel below takes it" {$relay::sent - $before > 10000}
# A write below that fails in the event handler: it used to be dropped, and
# the layer went on asking for writable, which a socket in an error state
# answers on every pass.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 100000}]
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $r
check "ciphertext waiting: the layer watches for writable below" {"write" in $relay::watch}
set relay::mode fail
chan postevent $r write
update
check "a write below failing in the handler ends the writable watch" {"write" ni $relay::watch}
check "and a later write raises it" {[catch {puts -nonewline $r x; flush $r}]}
check "and so does a read" {[catch {read $r}]}
catch {close $r}

# The same failures met where a read or a write meets them first.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 100000}]
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $r
set relay::mode fail
check "a read that has to send what waits first, and cannot, raises" {[catch {read $r}]}
catch {close $r}
set r [relay_open]
tacky::core::net::tls::handshake $r
set relay::mode readfail
check "a read whose channel below fails raises, and is not a TLS error" {[catch {read $r} m o] && [lindex [dict get $o -errorcode] 0] ne "TACKY"}
catch {close $r}
set r [relay_open]
set relay::mode fail
check "a handshake whose ClientHello cannot be written is IO, not TLS" {[errname {tacky::core::net::tls::handshake $r}] eq "IO"}
catch {close $r}
set r [relay_open]
set relay::mode fail
fconfigure $r -translation binary
check "and a first write that drives that handshake raises" {[catch {puts -nonewline $r x; flush $r}]}
catch {close $r}

# A blocking write waits for a channel below that answers EAGAIN, and
# raises when it fails.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 60}]
set before $relay::sent
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $r
check "a blocking write goes out once the channel below takes it again" {$relay::sent > $before && [clock milliseconds] >= $relay::until}
set relay::mode fail
check "a blocking write whose channel below fails raises" {[catch {puts -nonewline $r x; flush $r}]}
catch {close $r}

# Non-blocking backpressure: past OUT_HIGH of ciphertext held, a write is
# EAGAIN and the rest waits above; a write then that cannot flush raises.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 100000}]
set before $relay::sent
puts -nonewline $r [string repeat x 400000]
flush $r
check "past 256 KiB held below, the layer takes no more: the rest waits above" {[chan pending output $r] > 0 && $relay::sent == $before}
catch {close $r}
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode failhigh
set relay::armed 0
check "a write past 256 KiB whose flush below then fails raises" {[catch {puts -nonewline $r [string repeat x 400000]; flush $r}] && $relay::armed}
catch {close $r}

# Ciphertext the channel below takes only part of, then more behind it: the
# buffer is compacted before it grows, and the request arrives whole.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode partial
set relay::budget 100
set before $relay::sent
set body [string repeat 0123456789 2400]
set req "POST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Length: [string length $body]\r\n\r\n$body"
set half [expr {[string length $req] / 2}]
puts -nonewline $r [string range $req 0 $half-1]
flush $r
check "a write below that takes 100 bytes and then no more" {$relay::sent - $before == 100}
puts -nonewline $r [string range $req $half end]
flush $r
set relay::mode pass
fconfigure $r -blocking 1
set answer [read $r]
check "the rest goes out behind it, in order: the echo is the body" {[string match "*\r\n\r\n$body" $answer]}
catch {close $r}

# A signal interrupting the socket below (EINTR, which Tcl's socket driver
# hands up from recv and send) is not the stream failing: the read or write
# is made again, through the handshake and after it, blocking or not.
set r [relay_open]
set relay::readeintr 3
set relay::writeeintr 3
check "a handshake whose reads and writes below a signal interrupts completes" {[tacky::core::net::tls::handshake $r] == 1 && $relay::readeintr == 0 && $relay::writeeintr == 0}
fconfigure $r -translation binary
set relay::readeintr 2
set relay::writeeintr 2
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
flush $r
set answer [read $r]
check "and a blocking request and its answer through more of them arrive whole" {[string match "HTTP/1.1 200*hello over tls" $answer] && $relay::readeintr == 0 && $relay::writeeintr == 0}
catch {close $r}
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::readeintr 2
set relay::writeeintr 2
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
flush $r
# The relay posts no readable events: the reads are polled.
set ::got(data) ""
unset -nocomplain ::got(eof) ::got(error)
wait_for {[catch {collect $r}] || [info exists ::got(eof)] || [info exists ::got(error)]} 5000
check "and so does a non-blocking one" {[info exists ::got(eof)] && [string match "HTTP/1.1 200*hello over tls" $::got(data)] && $relay::readeintr == 0}
catch {close $r}

# A channel below whose blocking mode cannot be set: a blocking handshake
# reads it as it is, to the end, and a readable event on a blocking stack
# reads it once.
set r [relay_open]
set relay::refuse 1
check "a blocking handshake over a channel below with one mode completes" {[tacky::core::net::tls::handshake $r] == 1}
catch {close $r}
set r [relay_open]
set relay::refuse 1
set ::rdy 0
fileevent $r readable {set ::rdy 1}
chan postevent $r read
update
# (Or is through already, where the server's answer was quicker than this
# process on a loaded machine.)
check "a readable event mid-handshake there sends the ClientHello and waits for more" {$relay::sent > 0 && [dict get [tacky::core::net::tls::status $r] handshake] in {pending done}}
wait_for {[dict get [tacky::core::net::tls::status $r] handshake] eq "done" || [catch {chan postevent $r read}]} 5000
check "and the events that follow finish the handshake" {[dict get [tacky::core::net::tls::status $r] handshake] eq "done"}
catch {close $r}
# A blocking read that meets the handshake and a channel below that fails:
# the read raises the failure below, not a TLS error.
set r [relay_open]
set relay::mode readfail
check "a blocking read meeting the handshake raises a failure below, not as TLS" {[catch {read $r 1} m o] && [lindex [dict get $o -errorcode] 0] ne "TACKY" && [errname {tacky::core::net::tls::status $r}] eq "OK"}
catch {close $r}
set relay::mode pass

# The stack refuses to go on a channel whose own pending output cannot be
# flushed: import fails and leaves the channel as it was.
set relay::sock [socket localhost $::port]
fconfigure $relay::sock -blocking 0 -translation binary
set relay::mode fail
set r [chan create {read write} relay::cmd]
fconfigure $r -buffering full -translation binary
puts -nonewline $r "pending"
check "import over a channel that cannot flush what it holds fails" {[catch {tacky::core::net::tls::import $r -servername localhost -cafile $::pem}] && [errname {tacky::core::net::tls::status $r}] eq "BAD_CHANNEL"}
catch {close $r}
set relay::mode pass

# A channel below that notifies from inside the layer's own raw write: the
# script's writable handler, which closes the channel, runs from the event
# loop once the write is over -- not inside it, where the close freed the
# layer under the write and waited out the close bound first.
set r [relay_open]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set ::inside 0
set ::ran {}
set ::closeMs -1
fileevent $r writable [list apply {{r} {
    lappend ::ran $::inside
    fileevent $r writable {}
    set t0 [clock milliseconds]
    close $r
    set ::closeMs [expr {[clock milliseconds] - $t0}]
}} $r]
set relay::mode notify
set ::inside 1
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $r
set ::inside 0
wait_for {[llength $::ran]} 5000
check "an event from below inside the layer's write reaches the handlers afterwards, from the event loop" {$relay::posted && $::ran eq {0}}
check "and the close the handler makes is prompt" {$::closeMs >= 0 && $::closeMs < 1000}
set relay::mode pass

# The close's bound on a blocking stack: ciphertext the channel below would
# not take waits in the layer, the stack is made blocking, and the channel
# below now blocks on a write. The close waits -close-wait-ms, not the block.
set r [relay_open -close-wait-ms 300]
tacky::core::net::tls::handshake $r
fconfigure $r -blocking 0 -translation binary
set relay::mode stall
set relay::until [expr {[clock milliseconds] + 100000}]
puts -nonewline $r "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $r
fconfigure $r -blocking 1
set relay::mode blockstall
set t0 [clock milliseconds]
close $r
set ms [expr {[clock milliseconds] - $t0}]
check "a close on a blocking stack keeps -close-wait-ms too ($ms ms)" {$ms < 1500}
check "and leaves the channel below in the mode it was in" {$relay::blocking == 1}
set relay::mode pass

puts "-- plaintext held in the library"
# A fileevent that reads 4096 bytes at a time out of 16 KiB records: what the
# library still holds raises no event below, and the layer's zero-length
# timer announces it.
array unset ::got
set ::got(data) ""
set ::got(events) 0
set c [tacky::core::net::tls::socket -cafile $pem localhost $port]
tacky::core::net::tls::handshake $c
fconfigure $c -translation binary -buffersize 4096
puts -nonewline $c "GET /bytes/100000 HTTP/1.1\r\nHost: localhost\r\n\r\n"
flush $c
fconfigure $c -blocking 0
proc drip_reader {c} {
    incr ::got(events)
    if {[catch {read $c 4096} d]} { set ::got(error) $d; fileevent $c readable {}; return }
    append ::got(data) $d
    if {[eof $c]} { set ::got(eof) 1; fileevent $c readable {} }
}
fileevent $c readable [list drip_reader $c]
wait_for {[info exists ::got(eof)] || [info exists ::got(error)]} 10000
regexp {\r\n\r\n(.*)$} $::got(data) -> body
check "4096 bytes per event, every byte arrives" {[info exists ::got(eof)] && [string length $body] == 100000 && $::got(events) > 25}
close $c

puts "-- over a command pipeline"
# A layer below with no driver options at all and an OS handle of its own: a
# pipe to a child that relays to the test server, and stops reading what it
# is sent after `limit` bytes when asked to.
set pipe_relay [file join $tmp pipe_relay.tcl]
set f [open $pipe_relay w]
puts $f {
    lassign $argv host port limit
    set s [socket $host $port]
    fconfigure $s -translation binary -blocking 0
    fconfigure stdin -translation binary -blocking 0
    fconfigure stdout -translation binary -blocking 0 -buffering none
    set n 0
    proc up {} {
        global s n limit
        # A bounded read: `read stdin` alone goes on while the writer
        # refills the pipe, past any `limit`.
        set d [read stdin 4096]
        if {[eof stdin]} { exit }
        puts -nonewline $s $d
        flush $s
        incr n [string length $d]
        if {$limit >= 0 && $n >= $limit} { fileevent stdin readable {} }
    }
    proc down {} {
        global s
        set d [read $s]
        puts -nonewline stdout $d
        if {[eof $s]} { exit }
    }
    fileevent stdin readable up
    fileevent $s readable down
    after 8000 exit
    vwait forever
}
close $f
set p [open |[list [info nameofexecutable] $pipe_relay localhost $port -1] r+]
fconfigure $p -translation binary
tacky::core::net::tls::import $p -servername localhost -cafile $pem
check "a handshake through the pipe" {[tacky::core::net::tls::handshake $p] == 1}
check "a pipe has no driver options: all of them is the generic ones" {[dict exists [fconfigure $p] -blocking] && ![dict exists [fconfigure $p] -peername]}
check "asking for one is the generic error" {[string match {bad option "-peername"*} [errmsg {fconfigure $p -peername}]]}
check "and so is setting one" {[string match {bad option "-peername"*} [errmsg {fconfigure $p -peername x}]]}
check "a request and its answer through the pipe" {[string match "*hello over tls" [get_blocking $p /hello]]}
catch {close $p}
# The close of a layer holding ciphertext the pipe will not take: it waits
# on the pipe's descriptor, and for no longer than its bound. The bound is
# set short (-close-wait-ms 200; the library's own is 3 s) so what is
# checked is that the close waited for the bound and no longer, not how
# fast the machine was: the cap is ten times the bound, room the gate's
# parallel make has never used, where a 3 s bound was seen stretched past
# 6 s on 2026-10-05.
set p [open |[list [info nameofexecutable] $pipe_relay localhost $port 8192] r+]
fconfigure $p -translation binary
tacky::core::net::tls::import $p -servername localhost -cafile $pem -close-wait-ms 200
tacky::core::net::tls::handshake $p
fconfigure $p -blocking 0
puts -nonewline $p [string repeat x 200000]
flush $p
check "the pipe took what it could and the layer holds the rest, nothing above" {[chan pending output $p] == 0}
set t0 [clock milliseconds]
close $p
set waited [expr {[clock milliseconds] - $t0}]
check "a close waits on the pipe for what it holds, at most its bound (200 ms here)" {$waited >= 200 && $waited < 2000}
# A pipe to a child that never reads, already full: the ClientHello waits
# in the layer, and a blocking handshake waits on both of the pipeline's
# descriptors, the one it reads and the one it writes, until its bound.
set p [open "|sleep 3" r+]
fconfigure $p -blocking 0 -translation binary
# 16 writes of 4096 bytes, each atomic, fill a 64 KiB pipe to the byte.
puts -nonewline $p [string repeat x 65536]
flush $p
# A non-blocking flush finishes in the background. Linux gives a new pipe
# one page instead of 64 KiB once the user's pipes pass
# pipe-user-pages-soft, as under the gate's parallel make: then the bytes
# never drain and the case is skipped, its premise not holding.
if {[wait_for {[chan pending output $p] == 0} 2000]} {
    check "the pipe below is full and nothing waits above it" {1}
    fconfigure $p -blocking 1
    tacky::core::net::tls::import $p -servername localhost -cafile $pem -handshake-wait-ms 200 -close-wait-ms 100
    set t0 [clock milliseconds]
    set rc [catch {tacky::core::net::tls::handshake $p} msg]
    set ms [expr {[clock milliseconds] - $t0}]
    check "a handshake whose ClientHello the pipe will not take ends at its bound ($ms ms)" {$rc == 1 && [string match {*did not finish within 200 ms*} $msg] && $ms >= 180 && $ms < 2000}
} else {
    puts "skip a full pipe below the handshake: this pipe holds less than 64 KiB"
}
# Skipped, the bytes are still in the channel's buffer, and a non-blocking
# close would leave them to Tcl's background flush: once `sleep` is gone,
# Tcl 9.0's flush meets EPIPE on every writable event and never ends, the
# loop never idles, and every `after idle` after it (http::geturl opens its
# socket from one) never runs. The child goes first and the close blocks:
# the write fails at once and the channel is gone.
set child [pid $p]
catch {exec kill $child}
fconfigure $p -blocking 1
catch {close $p}
# The spin starts only once the child is gone (where /proc says so).
if {[file isdirectory /proc/self]} { wait_for {![file exists /proc/$child]} 5000 }
set ::idled 0
after idle {set ::idled 1}
check "nothing is left spinning the event loop: an idle callback runs" {[wait_for {$::idled} 2000]}
check "-close-wait-ms wants milliseconds" {[errname {tacky::core::net::tls::import stdin -servername x -close-wait-ms soon}] eq "ARG" && [errname {tacky::core::net::tls::socket -close-wait-ms -1 localhost $port}] eq "ARG" && [errname {tacky::core::net::tls::socket -close-wait-ms 600001 localhost $port}] eq "ARG"}

puts "-- peers that are not TLS"
# Reads the ClientHello, then hangs up without a word.
proc hangup {chan addr p} {
    fconfigure $chan -blocking 0 -translation binary
    fileevent $chan readable [list apply {{chan} { read $chan; close $chan }} $chan]
}
set hl [socket -server hangup -myaddr 127.0.0.1 0]
set hport [lindex [fconfigure $hl -sockname] 2]
# These peers live in this event loop, so the client must not block.
set s [tacky::core::net::tls::socket -async 127.0.0.1 $hport]
fconfigure $s -blocking 0
set msg ""
wait_for {[catch {tacky::core::net::tls::handshake $s} msg] || $msg == 1} 3000
check "a peer that hangs up mid-handshake" {[string match {*closed during the handshake*} $msg]}
check "status says so too" {[string match {*closed during the handshake*} [dict get [tacky::core::net::tls::status $s] error]]}
close $s
close $hl
proc garbage {chan addr p} {
    fconfigure $chan -translation binary
    puts -nonewline $chan "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n"
    flush $chan
    after 500 [list catch [list close $chan]]
}
set gl [socket -server garbage -myaddr 127.0.0.1 0]
set gport [lindex [fconfigure $gl -sockname] 2]
set s [tacky::core::net::tls::socket -async 127.0.0.1 $gport]
fconfigure $s -blocking 0
set msg ""
wait_for {[catch {tacky::core::net::tls::handshake $s} msg] || $msg == 1} 3000
check "a plain-text answer is a TLS error" {[string match {tls: *} $msg]}
close $s
close $gl

puts "-- a blocking stack and the event loop"
# A server that answers the ClientHello's connection with the first 15
# bytes of a 100-byte record and then says nothing, for STALL ms, before it
# hangs up: in a child tclsh, so a client that blocks cannot hold it too.
set stall_file [file join $tmp stall.tcl]
set f [open $stall_file w]
puts $f {
    proc stall_accept {chan addr p} {
        fconfigure $chan -translation binary -blocking 0
        fileevent $chan readable [list read $chan]
        puts -nonewline $chan [binary format H* 1603030064[string repeat 00 10]]
        flush $chan
        after [lindex $::argv 0] [list catch [list close $chan]]
    }
    set l [socket -server stall_accept -myaddr 127.0.0.1 0]
    puts [lindex [fconfigure $l -sockname] 2]
    flush stdout
    fileevent stdin readable exit
    vwait forever
}
close $f
set stallsrv [open |[list [info nameofexecutable] $stall_file 3000] r+]
set sport [gets $stallsrv]
# A channel as tacky::core::net::socket::connect hands it out: blocking.
proc stall_dial {} {
    set ::dialed ""
    tacky::core::net::socket::connect 127.0.0.1 $::sport -command {apply {{t d} { set ::dialed $d }}}
    wait_for {$::dialed ne ""} 5000
    return [dict get $::dialed channel]
}
set s [stall_dial]
check "the channel connect hands out is blocking" {[fconfigure $s -blocking] == 1}
tacky::core::net::tls::import $s -servername localhost -cafile $pem -handshake-wait-ms 500
fileevent $s readable {set ::stallReadable 1}
set t0 [clock milliseconds]
after 300 {set ::stallTick [clock milliseconds]}
vwait ::stallTick
set ms [expr {$::stallTick - $t0}]
check "a readable event mid-handshake on a blocking stack does not hold the event loop for the server ($ms ms)" {$ms < 1500}
fileevent $s readable {}
set t0 [clock milliseconds]
set rc [catch {tacky::core::net::tls::handshake $s} msg opts]
set ms [expr {[clock milliseconds] - $t0}]
check "a blocking handshake against a silent server ends at -handshake-wait-ms ($ms ms)" {$rc == 1 && $ms >= 450 && $ms < 1500}
check "as a TLS error that names the bound" {[lindex [dict get $opts -errorcode] 3] eq "TLS" && [string match {*did not finish within 500 ms*} $msg]}
check "status says so too" {[string match {*did not finish within 500 ms*} [dict get [tacky::core::net::tls::status $s] error]]}
check "and the channel below is blocking again" {[fconfigure $s -blocking] == 1}
close $s
set s [stall_dial]
tacky::core::net::tls::import $s -servername localhost -cafile $pem -handshake-wait-ms 400
set t0 [clock milliseconds]
set rc [catch {read $s 1} msg]
set ms [expr {[clock milliseconds] - $t0}]
check "a blocking read that meets the handshake waits for it at most its bound too ($ms ms)" {$rc == 1 && $ms < 1500 && [string match {*did not finish within 400 ms*} $msg]}
close $s
check "-handshake-wait-ms wants milliseconds, 1 to 600000" {[errname {tacky::core::net::tls::import stdin -servername x -handshake-wait-ms soon}] eq "ARG" && [errname {tacky::core::net::tls::socket -handshake-wait-ms 0 localhost $port}] eq "ARG" && [errname {tacky::core::net::tls::socket -handshake-wait-ms 600001 localhost $port}] eq "ARG"}
close $stallsrv

puts "-- a script below that re-enters the layer"
# A reflected channel below whose read handler, the first time it runs
# (inside the layer's raw read of a blocking handshake), does I/O on the TLS
# channel above it or closes it. In a child tclsh with a deadline: the
# write and the read used to spin for ever, and the close freed the layer
# under the read it was called from.
set reenter_file [file join $tmp reenter.tcl]
set f [open $reenter_file w]
puts $f {
    lassign $argv extdir port pem what
    lappend auto_path $extdir
    package require tacky::core
    set ::sock [socket localhost $port]
    fconfigure $::sock -blocking 0 -translation binary
    set ::once 0
    set ::nested {}
    set ::armed ""
    proc relay {op chan args} {
        switch -- $op {
            initialize { return {initialize finalize watch read write blocking} }
            finalize { catch {close $::sock} }
            watch - blocking {
                if {$::armed eq $op} {
                    set ::armed ""
                    set ::nested [list [catch {close $::r} m] $m]
                }
            }
            read {
                if {!$::once} {
                    set ::once 1
                    set ::nested [list [catch $::nestedScript m] $m]
                }
                set d [read $::sock [lindex $args 0]]
                if {$d eq "" && ![eof $::sock]} { return -code error EAGAIN }
                return $d
            }
            write {
                puts -nonewline $::sock [lindex $args 0]
                flush $::sock
                return [string length [lindex $args 0]]
            }
        }
    }
    set ::r [chan create {read write} relay]
    tacky::core::net::tls::import $::r -servername localhost -cafile $pem -close-wait-ms 2000
    fconfigure $::r -translation binary
    if {$what eq "watch"} {
        # The close comes from the watch proc below, which the layer's
        # watch calls when an event handler is set on the stack.
        set ::once 1
        tacky::core::net::tls::handshake $::r
        set ::armed watch
        set rc [catch {fileevent $::r writable {set ::w 1}} m]
        # A timer armed on the freed layer would run here.
        after 200 {set ::done 1}
        vwait ::done
        puts [list $::nested $rc $m]
        exit 0
    }
    if {$what eq "event"} {
        # The close comes from the read below that a readable event on the
        # stack drives, mid-handshake.
        set ::nestedScript {close $::r}
        fileevent $::r readable {set ::x 1}
        chan postevent $::r read
        after 300 {set ::done 1}
        vwait ::done
        puts [list $::nested [catch {fconfigure $::r}]]
        exit 0
    }
    if {$what eq "blocking"} {
        # The close comes from the blocking-mode proc below, which a
        # blocking handshake calls to bound its wait.
        set ::once 1
        set ::armed blocking
        set ::nestedScript {}
    } else {
        set ::nestedScript [dict get {
            write {puts -nonewline $::r x; flush $::r}
            read {read $::r 1}
            close {close $::r}
            handshake {tacky::core::net::tls::handshake $::r}
        } $what]
    }
    set t0 [clock milliseconds]
    set rc [catch {tacky::core::net::tls::handshake $::r} m]
    puts [list $::nested $rc $m [expr {[clock milliseconds] - $t0}]]
    if {$what ni {close blocking}} { catch {close $::r} }
    exit 0
}
close $f
proc reenter {what} {
    set ch [open |[list [info nameofexecutable] $::reenter_file $::extdir $::port $::pem $what 2>@1] r]
    fconfigure $ch -blocking 0
    set ::reenterOut ""
    fileevent $ch readable [list apply {{ch} {
        append ::reenterOut [read $ch]
        if {[eof $ch]} { set ::reenterDone 1 }
    }} $ch]
    set ::reenterDone 0
    set ok [wait_for {$::reenterDone} 8000]
    if {!$ok} { catch {exec kill -9 [pid $ch]} }
    fconfigure $ch -blocking 1
    set code [catch {close $ch}]
    if {!$ok} { return hung }
    if {$code} { return [list crashed $::reenterOut] }
    return [string trim $::reenterOut]
}
set out [reenter write]
check "a write from a script below, inside the layer's read, is refused (EINVAL), and the handshake goes on: $out" {[string match {*invalid argument*} [lindex $out 0 1]] && [lindex $out 0 0] == 1 && [lrange $out 1 2] eq {0 1}}
set out [reenter read]
check "so is a read from there: $out" {[string match {*invalid argument*} [lindex $out 0 1]] && [lindex $out 0 0] == 1 && [lrange $out 1 2] eq {0 1}}
set out [reenter close]
check "a close from there frees nothing under the read, and the handshake ends as IO: $out" {[lindex $out 0 0] == 0 && [lindex $out 1] == 1 && [string match {*bad file*} [lindex $out 2]] && [lindex $out 3] < 1500}
set out [reenter handshake]
check "so is a handshake from there: $out" {[string match {*invalid argument*} [lindex $out 0 1]] && [lindex $out 0 0] == 1 && [lrange $out 1 2] eq {0 1}}
set out [reenter event]
check "a close from the read a readable event drives ends the handler, nothing touched after it: $out" {[lindex $out 0 0] == 0 && [lindex $out 1] == 1}
set out [reenter blocking]
check "so does a close from the blocking-mode proc below: $out" {[lindex $out 0 0] == 0 && [lindex $out 1] == 1 && [string match {*bad file*} [lindex $out 2]] && [lindex $out 3] < 1500}
set out [reenter watch]
check "and one from the watch proc below, nothing touched after it: $out" {[lindex $out 0 0] == 0 && [lindex $out 1] in {0 1}}

puts "-- the http package over tacky::core::net::tls::socket"
package require http
http::register https 443 [list tacky::core::net::tls::socket -cafile $pem]
set tok [http::geturl https://localhost:$port/hello -timeout 60000]
check "http::geturl https, synchronous" {[http::status $tok] eq "ok" && [http::ncode $tok] == 200 && [http::data $tok] eq "hello over tls"}
http::cleanup $tok
set tok [http::geturl https://localhost:$port/chunked -timeout 60000]
check "a chunked answer" {[http::ncode $tok] == 200 && [http::data $tok] eq "hello world"}
http::cleanup $tok
set tok [http::geturl https://localhost:$port/echo -query "a=1&b=2" -type text/plain -timeout 60000]
check "a POST" {[http::ncode $tok] == 200 && [http::data $tok] eq "a=1&b=2" && [dict get [http::meta $tok] x-content-type] eq "text/plain"}
http::cleanup $tok
set ::hdone ""
set tok [http::geturl https://localhost:$port/bytes/100000 -timeout 60000 -command {apply {{t} { set ::hdone $t }}}]
wait_for {$::hdone ne ""} 65000
check "asynchronous, -command" {$::hdone eq $tok && [http::ncode $tok] == 200 && [string length [http::data $tok]] == 100000}
http::cleanup $tok
http::register https 443 tacky::core::net::tls::socket
# The two refusals' -timeout is a guard against a hang only, as the
# successes' is, so it is as long: the handshake's failure is deterministic,
# and a timeout shorter than the machine's worst case would test the machine
# (it fired once under the gate's parallel make on 2026-10-05, and the error
# named a timeout instead of the certificate). Without one a synchronous
# geturl that never opens its socket waits forever (an event
# loop that never idled held the suite an hour).
# On a loaded machine the refusal can be over before the http package first
# writes, which then says "failed to use socket" in its own words (77 of
# 1200 at a load of 100): refused all the same. The asynchronous one below
# and the sockets above name the certificate.
set m [errmsg {http::geturl https://localhost:$port/hello -timeout 60000}]
check "an untrusted root: a synchronous geturl raises it" {[string match {*invalid peer certificate*} $m] || $m eq "failed to use socket"}
set ::hdone ""
set tok [http::geturl https://localhost:$port/hello -timeout 60000 -command {apply {{t} { set ::hdone $t }}}]
wait_for {$::hdone ne ""} 65000
check "and an asynchronous one ends in error, named" {[http::status $tok] eq "error" && [string match {*invalid peer certificate*} [http::error $tok]]}
http::cleanup $tok
http::unregister https

puts "-- certificates the user accepted (CERTPIN)"
set s [tacky::core::net::tls::socket -cafile $pem localhost $port]
tacky::core::net::tls::handshake $s
check "a certificate that verifies leaves no report" {[dict get [tacky::core::net::tls::status $s] certificate] eq ""}
check "and passes by neither a pin nor an exception" {![dict get [tacky::core::net::tls::status $s] exception] && ![dict get [tacky::core::net::tls::status $s] pinned]}
close $s
set s [tacky::core::net::tls::socket localhost $port]
catch {tacky::core::net::tls::handshake $s}
set cert [dict get [tacky::core::net::tls::status $s] certificate]
close $s
check "a refused certificate is reported: host, reason, fingerprint, names, validity" {[dict get $cert host] eq "localhost" && [dict get $cert reason] eq "self_signed" && [regexp {^([0-9A-F]{2}:){31}[0-9A-F]{2}$} [dict get $cert sha256]] && [dict get $cert subject] eq "CN=tls-test-server" && [dict get $cert issuer] eq "CN=tls-test-server" && [dict get $cert not_before] < [dict get $cert not_after]}
set sha [dict get $cert sha256]
set s [tacky::core::net::tls::socket -pin $sha localhost $port]
check "the pin of that certificate lets the handshake through" {[tacky::core::net::tls::handshake $s] == 1 && [string match "*hello over tls" [get_blocking $s /hello]]}
check "and the status says it was the pin" {[dict get [tacky::core::net::tls::status $s] pinned] && ![dict get [tacky::core::net::tls::status $s] exception]}
close $s
set s [socket localhost $port]
tacky::core::net::tls::import $s -servername localhost -pin [string tolower [string map {: ""} $sha]]
check "import takes -pin too, in either spelling" {[tacky::core::net::tls::handshake $s] == 1}
close $s
set s [tacky::core::net::tls::socket -pin [string repeat 00 32] localhost $port]
check "a pin of another certificate does not" {[errname {tacky::core::net::tls::handshake $s}] eq "TLS" && [dict get [tacky::core::net::tls::status $s] certificate sha256] eq $sha}
close $s
set s [tacky::core::net::tls::socket -pin $sha -servername elsewhere.test localhost $port]
check "a pin accepts its certificate under a name the certificate does not carry" {[tacky::core::net::tls::handshake $s] == 1}
close $s
set s [tacky::core::net::tls::socket -ignore-until [expr {[clock seconds] + 7 * 86400}] -ignore-sha256 $sha localhost $port]
check "the status says nothing of an exception before the handshake" {![dict get [tacky::core::net::tls::status $s] exception]}
check "an exception lets the certificate it names through" {[tacky::core::net::tls::handshake $s] == 1}
check "and the status says it was the exception" {[dict get [tacky::core::net::tls::status $s] exception] && ![dict get [tacky::core::net::tls::status $s] pinned]}
close $s
set s [tacky::core::net::tls::socket -ignore-until [expr {[clock seconds] + 7 * 86400}] -ignore-sha256 [string repeat 00 32] localhost $port]
check "an exception for another certificate does not, and the refusal is reported" {[errname {tacky::core::net::tls::handshake $s}] eq "TLS" && [dict get [tacky::core::net::tls::status $s] certificate sha256] eq $sha}
close $s
set s [tacky::core::net::tls::socket -ignore-until [expr {[clock seconds] + 7 * 86400}] localhost $port]
check "nor an exception that names no certificate" {[errname {tacky::core::net::tls::handshake $s}] eq "TLS"}
close $s
set s [tacky::core::net::tls::socket -ignore-until [expr {[clock seconds] - 1}] -ignore-sha256 $sha localhost $port]
check "an exception that has ended does not, and the refusal is reported again" {[errname {tacky::core::net::tls::handshake $s}] eq "TLS" && [dict get [tacky::core::net::tls::status $s] certificate reason] eq "self_signed"}
close $s
check "-ignore-until wants seconds" {[errname {tacky::core::net::tls::socket -ignore-until soon localhost $port}] eq "ARG" && [errname {tacky::core::net::tls::import stdin -servername x -ignore-until -5}] eq "ARG"}
check "a pin that is not a fingerprint is ARG" {[errname {tacky::core::net::tls::socket -pin AB:CD localhost $port}] eq "ARG"}
check "nor an exception's" {[errname {tacky::core::net::tls::socket -ignore-until 5 -ignore-sha256 AB:CD localhost $port}] eq "ARG"}
# An expired certificate, from a root the client trusts.
set pem2 [file join $tmp expired.pem]
set srv2 [open |[list $server --cert $pem2 --expired] r+]
gets $srv2 line
regexp {^port (\d+)$} $line -> port2
set s [tacky::core::net::tls::socket -cafile $pem2 localhost $port2]
catch {tacky::core::net::tls::handshake $s}
set cert [dict get [tacky::core::net::tls::status $s] certificate]
close $s
check "an expired certificate is reported as expired" {[dict get $cert reason] eq "expired" && [dict get $cert not_after] == 1577836800}
set s [tacky::core::net::tls::socket -cafile $pem2 -pin [dict get $cert sha256] localhost $port2]
check "and its pin accepts it all the same" {[tacky::core::net::tls::handshake $s] == 1}
close $s
close $srv2

puts "-- through a SOCKS5 proxy"
# A proxy in a child tclsh (the dial through it blocks this interpreter):
# it answers the greeting with no-auth, notes the host it is asked for and
# relays to the test server whatever that host is.
set proxyscript [file join $tmp socks.tcl]
set f [open $proxyscript w]
puts $f {
    set target [lindex $argv 0]
    fconfigure stdout -buffering line
    proc done {a b args} { catch {close $a}; catch {close $b} }
    proc accept {c addr p} {
        fconfigure $c -translation binary -blocking 1
        binary scan [read $c 2] cucu v n
        read $c $n
        puts -nonewline $c "\x05\x00"; flush $c
        binary scan [read $c 4] cucucucu v cmd r atyp
        binary scan [read $c 1] cu len
        set host [read $c $len]
        binary scan [read $c 2] Su dport
        puts "asked $atyp $host $dport"
        set u [socket 127.0.0.1 $::target]
        fconfigure $u -translation binary
        puts -nonewline $c "\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00"; flush $c
        fconfigure $c -blocking 0; fconfigure $u -blocking 0
        fcopy $c $u -command [list done $c $u]
        fcopy $u $c -command [list done $u $c]
    }
    set l [socket -server accept -myaddr 127.0.0.1 0]
    puts "port [lindex [fconfigure $l -sockname] 2]"
    vwait forever
}
close $f
set px [open |[list [info nameofexecutable] $proxyscript $port] r]
gets $px line
regexp {^port (\d+)$} $line -> pport
set P [list host 127.0.0.1 port $pport]
check "-proxy that is no proxy dict is ARG" {[errname {tacky::core::net::tls::socket -proxy {port 1} localhost $port}] eq "ARG"}
check "-proxy takes no socket option but -async" {[errname {tacky::core::net::tls::socket -proxy $P -myaddr 127.0.0.1 localhost $port}] eq "ARG"}
set s [tacky::core::net::tls::socket -cafile $pem -servername localhost -proxy $P -async via-the-proxy.invalid $port]
set r [get_blocking $s /hello]
gets $px asked
check "socket -proxy dials the proxy, which is asked for the host by name (never resolved here)" {[string match "*\r\n\r\nhello over tls" $r] && $asked eq "asked 3 via-the-proxy.invalid $port"}
close $s
set s [tacky::core::net::tls::socket -cafile $pem -proxy "" localhost $port]
check "an empty -proxy is none: ::socket as before" {[tacky::core::net::tls::handshake $s] == 1}
close $s
set dead [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set dport [lindex [fconfigure $dead -sockname] 2]
close $dead
check "a proxy that is not there is the dial's error, no direct connect" {[errname {tacky::core::net::tls::socket -cafile $pem -proxy [list host 127.0.0.1 port $dport] localhost $port}] eq "IO"}
catch {exec kill [pid $px]}
catch {close $px}

# A NUL in a subject (an O of "bank.example\0.attacker"): reported as
# U+FFFD, so a consumer reading a C string does not stop at it.
set pem3 [file join $tmp nul.pem]
set srv3 [open |[list $server --cert $pem3 --nul-in-subject] r+]
gets $srv3 line
regexp {^port (\d+)$} $line -> port3
set s [tacky::core::net::tls::socket localhost $port3]
catch {tacky::core::net::tls::handshake $s}
set cert [dict get [tacky::core::net::tls::status $s] certificate]
close $s
close $srv3
check "a NUL in a certificate's subject is reported as U+FFFD" {[string first \0 [dict get $cert subject]] < 0 && [string match "*O=bank.example\ufffd.attacker*" [dict get $cert subject]] && [string match "CN=tls-test-server*" [dict get $cert subject]]}

close $srv
file delete -force $tmp

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
