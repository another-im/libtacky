# Test of tacky::core's socket commands under tclsh 9: a TCP connect done
# by tacky-core's net subsystem (tacky_net_socket_*) and handed to Tcl as
# an ordinary socket (ext/core/net.c, ::tacky::core::net::socket::connect /
# cancel). Plain asserts like the sibling suites.
#
# The peers are a line echo server in a child tclsh (so a blocking read
# here does not hold it up), Tcl socket servers in this interpreter's event
# loop, and tacky-core's tls-test-server (`make tls-test-server`) for TLS
# stacked on the channel with tacky::core::net::tls::import. The timeout is a connect
# to 10.255.255.1, an address nothing answers; a host with no route to it
# is told apart and the case reported as skipped.
#
# Usage: tclsh9.0 test_net.tcl /path/to/_build/ext/core /path/to/tls-test-server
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

# Every CB lands here: ::got(TOKEN) the list of dicts it was called with.
array set got {}
proc cb {tag token d} { lappend ::got($token) $d; set ::tagof($token) $tag }
# connect and wait for its CB; the dict, or "" when none came in time.
proc dial {host port args} {
    set t [tacky::core::net::socket::connect $host $port {*}$args -command {cb dial}]
    if {![wait_for {[info exists ::got($t)]} 10000]} { return "" }
    return [lindex $::got($t) 0]
}

# A line echo server on ADDR in a child tclsh: its port, or "" when it
# cannot listen there (no ::1 in the container).
set echo_script {
    proc echo_accept {chan addr p} {
        fconfigure $chan -blocking 0 -buffering line
        fileevent $chan readable [list echo_line $chan]
    }
    proc echo_line {chan} {
        if {[gets $chan line] >= 0} { puts $chan "echo $line"; return }
        if {[eof $chan]} { close $chan }
    }
    if {[catch {socket -server echo_accept -myaddr [lindex $argv 0] 0} l]} { puts none; exit 0 }
    puts [lindex [fconfigure $l -sockname] 2]
    flush stdout
    fileevent stdin readable exit
    vwait forever
}
set tmpd [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tackynet-test-[pid]]
file mkdir $tmpd
set echo_file [file join $tmpd echo.tcl]
set f [open $echo_file w]; puts $f $echo_script; close $f
set echoes {}
proc echo_server {addr} {
    set ch [open |[list [info nameofexecutable] $::echo_file $addr] r+]
    lappend ::echoes $ch
    set p [gets $ch]
    return [expr {$p eq "none" ? "" : $p}]
}
set p4 [echo_server 127.0.0.1]

puts "-- package and command surface"
check "two commands in ::tacky::core::net::socket" {[lsort [info commands ::tacky::core::net::socket::*]] eq {::tacky::core::net::socket::cancel ::tacky::core::net::socket::connect}}
check "beside the tls and ws namespaces, and nothing directly in net" {[lsort [namespace children ::tacky::core::net]] eq {::tacky::core::net::socket ::tacky::core::net::tls ::tacky::core::net::ws} && [info commands ::tacky::core::net::*] eq ""}
check "connect with no arguments is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::socket::connect}]]}
check "connect with a host only is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::socket::connect localhost}]]}
check "connect with a dangling option is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::socket::connect localhost 1 -command}]]}
check "connect with no -command is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -timeout 5}] eq "ARG"}
check "an empty -command is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -command {}}] eq "ARG"}
check "a -command that is no list is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -command "a \{"}] eq "ARG"}
check "an unknown option is ARG and named" {[errname {tacky::core::net::socket::connect localhost 1 -bogus 1 -command cb}] eq "ARG" && [string match {*-bogus*} [errmsg {tacky::core::net::socket::connect localhost 1 -bogus 1 -command cb}]]}
foreach p {0 65536 -1 x 1.5} {
    check "port $p is ARG" {[errname {tacky::core::net::socket::connect localhost $p -command cb}] eq "ARG"}
}
foreach t {-1 soon 4294967296} {
    check "-timeout $t is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -timeout $t -command cb}] eq "ARG"}
}
check "an empty host is ARG" {[errname {tacky::core::net::socket::connect {} 1 -command cb}] eq "ARG"}
check "a host with a NUL in it is ARG" {[errname {tacky::core::net::socket::connect "local\0host" 1 -command cb}] eq "ARG"}
check "a host with a lone surrogate is ARG" {[errname {tacky::core::net::socket::connect "a\ud800b" 1 -command cb}] eq "ARG"}
check "the errorcode is {TACKY tacky::core::net::socket 1 ARG}" {[errcode {tacky::core::net::socket::connect localhost 0 -command cb}] eq {TACKY tacky::core::net::socket 1 ARG}}
check "a -proxy that is no dict is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -proxy "a \{" -command cb}] eq "ARG" && [errmsg {tacky::core::net::socket::connect localhost 1 -proxy "a \{" -command cb}] eq "-proxy takes a dict with a host and a port"}
check "a -proxy without a host, or with an empty one, is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -proxy {port 1080} -command cb}] eq "ARG" && [errname {tacky::core::net::socket::connect localhost 1 -proxy {host {} port 1080} -command cb}] eq "ARG"}
check "a -proxy host with a NUL in it is ARG" {[errname {tacky::core::net::socket::connect localhost 1 -proxy [list host "a\0b" port 1080] -command cb}] eq "ARG"}
foreach p {{} 0 65536 x} {
    check "a -proxy port of \"$p\" is ARG" {[errmsg {tacky::core::net::socket::connect localhost 1 -proxy [list host 127.0.0.1 {*}[expr {$p eq "" ? "" : [list port $p]}]] -command cb}] eq "-proxy's port must be 1 to 65535"}
}
check "a -proxy username that is not text is ARG" {[errmsg {tacky::core::net::socket::connect localhost 1 -proxy [list host 127.0.0.1 port 1080 username "u\ud800"] -command cb}] eq "-proxy's username must be text"}
check "a -proxy password that is not text is ARG" {[errmsg {tacky::core::net::socket::connect localhost 1 -proxy [list host 127.0.0.1 port 1080 username u password "p\0w"] -command cb}] eq "-proxy's password must be text"}
check "cancel wants one token" {[string match {wrong # args*} [errmsg {tacky::core::net::socket::cancel}]] && [string match {wrong # args*} [errmsg {tacky::core::net::socket::cancel a b}]]}
check "cancel of a token that never was is nothing" {[errname {tacky::core::net::socket::cancel tackysocket999999}] eq "OK"}
check "no CB came of any refused call" {[array size got] == 0}

puts "-- a loopback listener, IPv4"
set t [tacky::core::net::socket::connect 127.0.0.1 $p4 -command {cb v4}]
check "connect answers a token at once" {[string match tackysocket* $t]}
check "and CB is not called inside connect" {![info exists got($t)]}
check "CB comes from the event loop" {[wait_for {[info exists ::got($t)]}]}
set d [lindex $got($t) 0]
check "ok 1 with the channel, the peer and the port" {[dict get $d ok] == 1 && [dict get $d peer] eq "127.0.0.1" && [dict get $d port] == $p4 && [lsort [dict keys $d]] eq {channel ok peer port}}
set c [dict get $d channel]
check "the channel is registered here" {$c in [file channels]}
check "it is Tcl's TCP socket: -peername and -sockname" {[lindex [fconfigure $c -peername] 0] eq "127.0.0.1" && [lindex [fconfigure $c -peername] 2] == $p4 && [lindex [fconfigure $c -sockname] 0] eq "127.0.0.1"}
check "left at a socket's defaults: blocking, {auto crlf}, full buffering" {[fconfigure $c -blocking] == 1 && [fconfigure $c -translation] eq {auto crlf} && [fconfigure $c -buffering] eq "full" && [fconfigure $c -error] eq ""}
puts $c "hello"; flush $c
check "a line goes through and comes back, blocking" {[gets $c] eq "echo hello"}
fconfigure $c -blocking 0 -translation binary
set ::nbin ""
fileevent $c readable [list apply {{c} { append ::nbin [read $c] }} $c]
puts $c "again"; flush $c
set ok [wait_for {[string first "\n" $::nbin] >= 0}]
# The echo server's socket writes CRLF, Tcl's default for a socket; binary
# here reads it as it came.
check "and non-blocking with a readable handler" {$ok && $::nbin eq "echo again\r\n"}
close $c
after 200 {set ::tick 0}; vwait ::tick
check "CB was called exactly once" {[llength $got($t)] == 1}
check "a cancel after CB is nothing" {[errname {tacky::core::net::socket::cancel $t}] eq "OK"}

puts "-- IPv6 and names"
set p6 [echo_server ::1]
if {$p6 eq ""} {
    puts "skip IPv6: no ::1 here"
} else {
    set d [dial ::1 $p6]
    check "a literal IPv6 address connects, peer ::1" {$d ne "" && [dict get $d ok] == 1 && [dict get $d peer] eq "::1" && [dict get $d port] == $p6}
    if {$d ne ""} {
        set c [dict get $d channel]
        puts $c "six"; flush $c
        check "and carries a line" {[gets $c] eq "echo six"}
        close $c
    }
    set d [dial {[::1]} $p6]
    check "and in brackets too" {$d ne "" && [dict get $d ok] == 1 && [dict get $d peer] eq "::1"}
    if {$d ne ""} { close [dict get $d channel] }
}
set d [dial localhost $p4]
check "the name localhost resolves and connects (to 127.0.0.1, ::1 refused or absent)" {$d ne "" && [dict get $d ok] == 1 && [dict get $d peer] eq "127.0.0.1" && [dict get $d port] == $p4}
if {$d ne ""} {
    set c [dict get $d channel]
    puts $c "name"; flush $c
    check "and carries a line" {[gets $c] eq "echo name"}
    close $c
}

puts "-- failures"
set tmp [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set dead [lindex [fconfigure $tmp -sockname] 2]
close $tmp
set d [dial 127.0.0.1 $dead]
check "a closed port is refused, with words" {$d ne "" && [dict get $d ok] == 0 && [dict get $d kind] eq "refused" && [dict get $d error] ne "" && [lsort [dict keys $d]] eq {error kind ok}}
set d [dial no-such-host.invalid 80]
check "a name that does not resolve is resolve" {$d ne "" && [dict get $d ok] == 0 && [dict get $d kind] eq "resolve" && [dict get $d error] ne ""}
set t0 [clock milliseconds]
set d [dial 10.255.255.1 9 -timeout 300]
set took [expr {[clock milliseconds] - $t0}]
if {$d ne "" && [dict get $d kind] in {io refused} && [regexp -nocase {unreachable|no route} [dict get $d error]]} {
    puts "skip timeout: no route to 10.255.255.1 here ([dict get $d error])"
} else {
    check "an address nothing answers is timeout, within -timeout" {$d ne "" && [dict get $d ok] == 0 && [dict get $d kind] eq "timeout" && $took >= 250 && $took < 3000}
}

puts "-- -remote: a peer's address, judged after it resolves"
check "-remote takes a boolean" {[errmsg {tacky::core::net::socket::connect localhost 1 -remote maybe -command cb}] eq "-remote takes a boolean"}
check "-remote takes no -proxy" {[errname {tacky::core::net::socket::connect localhost 1 -remote 1 -proxy {host 127.0.0.1 port 1080} -command cb}] eq "ARG"}
set ::rheard 0
set rl [socket -server {apply {{c a p} { incr ::rheard; close $c }}} -myaddr 127.0.0.1 0]
set rport [lindex [fconfigure $rl -sockname] 2]
set rkinds {}
foreach h {127.0.0.1 0 0.0.0.0 2130706433 0x7f.1 ::1 0:0:0:0:0:0:0:1 0::1 :: ::ffff:7f00:1 ::ffff:127.0.0.1 localhost} {
    set d [dial $h $rport -remote 1]
    lappend rkinds [expr {$d eq "" ? "none" : [dict get $d kind]}]
}
after 200 {set ::tick 0}; vwait ::tick
check "no spelling of this device is connected to: each is resolve" {[lsort -unique $rkinds] eq "resolve" && $::rheard == 0}
set d [dial 127.0.0.1 $rport -remote 0]
check "-remote 0 is the ordinary connect" {$d ne "" && [dict get $d ok] == 1}
catch {close [dict get $d channel]}
close $rl

puts "-- -public: only an address of the public internet"
check "-public takes a boolean" {[errmsg {tacky::core::net::socket::connect localhost 1 -public maybe -command cb}] eq "-public takes a boolean"}
check "-public takes no -proxy" {[errname {tacky::core::net::socket::connect localhost 1 -public 1 -proxy {host 127.0.0.1 port 1080} -command cb}] eq "ARG"}
check "-public takes no -remote" {[errmsg {tacky::core::net::socket::connect localhost 1 -public 1 -remote 1 -command cb}] eq "-public takes no -remote"}
set ::pheard 0
set pl [socket -server {apply {{c a p} { incr ::pheard; close $c }}} -myaddr 127.0.0.1 0]
set pport [lindex [fconfigure $pl -sockname] 2]
set pkinds {}
foreach h {127.0.0.1 localhost ::ffff:127.0.0.1 10.0.0.1 192.168.1.1 172.16.0.1 169.254.169.254 100.64.0.1 fe80::1 fd00::1} {
    set d [dial $h $pport -public 1]
    lappend pkinds [expr {$d eq "" ? "none" : [dict get $d kind]}]
}
after 200 {set ::tick 0}; vwait ::tick
check "no local or private address is connected to: each is resolve" {[lsort -unique $pkinds] eq "resolve" && $::pheard == 0}
set d [dial 127.0.0.1 $pport -public 0]
check "-public 0 is the ordinary connect" {$d ne "" && [dict get $d ok] == 1}
catch {close [dict get $d channel]}
close $pl

puts "-- cancel"
set t [tacky::core::net::socket::connect 10.255.255.1 9 -timeout 10000 -command {cb cancel}]
check "cancel of a connect in flight returns at once" {[errname {tacky::core::net::socket::cancel $t}] eq "OK" && ![info exists got($t)]}
check "and CB says cancelled, from the event loop" {[wait_for {[info exists ::got($t)]} 2000] && [dict get [lindex $got($t) 0] ok] == 0 && [dict get [lindex $got($t) 0] kind] eq "cancelled"}
check "a second cancel is nothing" {[errname {tacky::core::net::socket::cancel $t}] eq "OK"}
after 200 {set ::tick 0}; vwait ::tick
check "CB still once" {[llength $got($t)] == 1}
# A cancel before the resolver has answered.
set t [tacky::core::net::socket::connect slow-name.invalid 80 -command {cb cancel}]
tacky::core::net::socket::cancel $t
check "a cancel during the resolve is cancelled too" {[wait_for {[info exists ::got($t)]} 2000] && [dict get [lindex $got($t) 0] kind] eq "cancelled"}
# A cancel of a connect that has succeeded but whose CB has not run: the
# socket is the library's to close, the CB says cancelled.
set t [tacky::core::net::socket::connect 127.0.0.1 $p4 -command {cb cancel}]
after 300
tacky::core::net::socket::cancel $t
check "a cancel after the socket connected and before CB is cancelled" {[wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] kind] eq "cancelled" && ![dict exists [lindex $got($t) 0] channel]}

puts "-- a SOCKS5 proxy"
# A proxy that reads the client's greeting and hangs up: the proxy is what
# is dialled, the host never looked up here.
set ::greeting ""
proc socks_accept {c a p} {
    fconfigure $c -blocking 0 -translation binary
    fileevent $c readable [list apply {{c} { append ::greeting [read $c]; close $c }} $c]
}
set sl [socket -server socks_accept -myaddr 127.0.0.1 0]
set sport [lindex [fconfigure $sl -sockname] 2]
set t [tacky::core::net::socket::connect never.invalid 80 -proxy [list host 127.0.0.1 port $sport username u password p] -command {cb socks}]
check "a connect through a proxy that hangs up fails, after the proxy heard the greeting" {[wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] ok] == 0 && [string index $::greeting 0] eq "\x05"}
close $sl
set t [tacky::core::net::socket::connect 127.0.0.1 $dead -proxy "" -command {cb noproxy}]
check "an empty -proxy is none: the host itself is dialled" {[wait_for {[info exists ::got($t)]}] && [dict get [lindex $got($t) 0] kind] eq "refused"}

puts "-- CB's own behaviour"
proc cb_cancels {token d} { set ::inner [catch {tacky::core::net::socket::cancel $token}]; lappend ::got($token) $d }
set t [tacky::core::net::socket::connect 127.0.0.1 $p4 -command cb_cancels]
check "a cancel from inside CB is nothing" {[wait_for {[info exists ::got($t)]}] && $::inner == 0 && [dict get [lindex $got($t) 0] ok] == 1}
close [dict get [lindex $got($t) 0] channel]
set ::bg {}
proc bgerror {msg} { lappend ::bg $msg }
set t [tacky::core::net::socket::connect 127.0.0.1 $dead -command {apply {{t d} { set ::raised $t; error "boom" }}}]
check "an error in CB is a background error" {[wait_for {[llength $::bg] > 0}] && [lindex $::bg 0] eq "boom" && $::raised eq $t}
rename bgerror {}
set ts {}
for {set i 0} {$i < 20} {incr i} { lappend ts [tacky::core::net::socket::connect 127.0.0.1 $p4 -command {cb many}] }
check "twenty connects at once all complete" {[wait_for {[llength [lmap t $::ts {expr {[info exists ::got($t)] ? 1 : [continue]}}]] == 20}]}
check "each once, each with its own channel" {[llength [lsort -unique [lmap t $ts {dict get [lindex $got($t) 0] channel}]]] == 20 && [llength [lmap t $ts {expr {[llength $got($t)] == 1 ? 1 : [continue]}}]] == 20}
foreach t $ts { close [dict get [lindex $got($t) 0] channel] }
check "a token is not reused" {[llength [lsort -unique $ts]] == 20}

puts "-- an interpreter deleted with connects in flight"
set child [interp create]
$child eval [list lappend auto_path $extdir]
$child eval {package require tacky::core}
$child eval {set t1 [tacky::core::net::socket::connect 10.255.255.1 9 -timeout 10000 -command {set ::x}]}
$child eval [list set t2 [list 127.0.0.1 $p4]]
$child eval {tacky::core::net::socket::connect {*}$t2 -command {set ::x}}
interp delete $child
after 300 {set ::tick 0}; vwait ::tick
check "is deleted cleanly, and this one goes on" {[dict get [dial 127.0.0.1 $p4] ok] == 1}
# Deleted by the first of two CBs whose deliveries are both queued: the
# second finds its connect gone and calls nothing.
set child [interp create]
$child eval [list lappend auto_path $extdir]
$child eval {package require tacky::core}
set ::kidcbs 0
interp alias $child cb {} apply {{child t d} { incr ::kidcbs; interp delete $child }} $child
$child eval [list tacky::core::net::socket::connect 127.0.0.1 $p4 -command cb]
$child eval [list tacky::core::net::socket::connect 127.0.0.1 $p4 -command cb]
after 300
after 300 {set ::tick 0}; vwait ::tick
check "deleted from a CB with another delivery queued: that one calls nothing" {$::kidcbs == 1 && ![interp exists $child]}

puts "-- TLS stacked on the channel"
set pem [file join $tmpd cert.pem]
set srv [open |[list $server --cert $pem] r+]
if {[gets $srv line] < 0 || ![regexp {^port (\d+)$} $line -> tport]} {
    puts "FAIL the test server did not start: $line"
    incr fails
} else {
    set d [dial localhost $tport]
    set c [dict get $d channel]
    check "tacky::core::net::tls::import stacks on it and keeps its name" {[tacky::core::net::tls::import $c -servername localhost -cafile $pem] eq $c}
    fconfigure $c -translation binary
    puts -nonewline $c "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
    flush $c
    set r [read $c]
    check "and a request over it is answered" {[string match "HTTP/1.1 200 OK*" $r] && [string match "*\r\n\r\nhello over tls" $r]}
    check "the handshake was TLS 1.3" {[dict get [tacky::core::net::tls::status $c] protocol] eq "TLSv1_3"}
    close $c
    # Non-blocking, as the HTTP engine does it.
    set d [dial 127.0.0.1 $tport]
    set c [dict get $d channel]
    fconfigure $c -blocking 0 -translation binary -buffering full
    tacky::core::net::tls::import $c -servername localhost -cafile $pem
    set ::body ""
    fileevent $c readable [list apply {{c} { append ::body [read $c]; if {[eof $c]} { set ::done 1 } }} $c]
    puts -nonewline $c "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
    flush $c
    check "non-blocking with readable events too" {[wait_for {[info exists ::done]}] && [string match "*hello over tls" $::body]}
    close $c
}
close $srv
foreach ch $echoes { catch {close $ch} }
file delete -force $tmpd

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
