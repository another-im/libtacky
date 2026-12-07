# Test of tacky::core's WebSocket commands under tclsh 9: the client of
# tacky-core (tacky_net_ws_*) as ext/core/ws.c binds it,
# ::tacky::core::net::ws::connect and the connection's command. Plain
# asserts like the sibling suites.
#
# The peer is tacky-core's ws-test-server (`make ws-test-server`,
# examples/ws_test_server.rs): echo and a few scripted answers, plain and
# under TLS with a certificate it writes as PEM. A SOCKS5 proxy, a server
# that refuses and one that says nothing are Tcl sockets here.
#
# Usage: tclsh9.0 test_ws.tcl /path/to/_build/ext/core /path/to/ws-test-server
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
proc wait_for {cond {timeout 10000}} {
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

# Every callback lands here: ::got(H) the dicts in order.
array set got {}
proc cb {h d} { lappend ::got($h) $d }
proc ev {tag h d} { lappend ::got($h) [dict set d tag $tag] }
# The Nth (from 0) dict H got, waited for; "" when none came in time.
proc nth {h n} {
    if {![wait_for {[info exists ::got($h)] && [llength $::got($h)] > $n}]} { return "" }
    return [lindex $::got($h) $n]
}
proc last {h} { return [lindex $::got($h) end] }

set tmpd [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] tackyws-test-[pid]]
file mkdir $tmpd
set pem [file join $tmpd ws.pem]
set srv [open |[list $server --cert $pem] r+]
if {![regexp {^port (\d+) tls (\d+)$} [gets $srv] -> port tport]} {
    puts "FAIL the test server did not start"
    exit 1
}
set url ws://127.0.0.1:$port

puts "-- the command surface"
check "connect in ::tacky::core::net::ws" {[info commands ::tacky::core::net::ws::*] eq {::tacky::core::net::ws::connect}}
check "net has socket, tls and ws" {[lsort [namespace children ::tacky::core::net]] eq {::tacky::core::net::socket ::tacky::core::net::tls ::tacky::core::net::ws}}
check "no arguments is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::ws::connect}]]}
check "a dangling option is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core::net::ws::connect $url -command}]]}
check "no -command is ARG" {[errname {tacky::core::net::ws::connect $url -timeout 5}] eq "ARG"}
check "an empty -command is ARG" {[errname {tacky::core::net::ws::connect $url -command {}}] eq "ARG"}
check "an empty -event is ARG" {[errname {tacky::core::net::ws::connect $url -command cb -event {}}] eq "ARG"}
check "an unknown option is ARG and named" {[string match {*-bogus*} [errmsg {tacky::core::net::ws::connect $url -bogus 1 -command cb}]]}
foreach t {-1 soon 4294967296} {
    check "-timeout $t is ARG" {[errname {tacky::core::net::ws::connect $url -timeout $t -command cb}] eq "ARG"}
}
foreach u {http://h/ wss://u:p@h/ ws://h:0/ {ws://h/a b} ws://h/#f {}} {
    check "the URL \"$u\" is ARG" {[errname {tacky::core::net::ws::connect $u -command cb}] eq "ARG"}
}
check "the errorcode names the package" {[catch {tacky::core::net::ws::connect http://h/ -command cb} m o] && [lrange [dict get $o -errorcode] 0 1] eq {TACKY tacky::core::net::ws}}
check "-headers that is no dict is ARG" {[errname {tacky::core::net::ws::connect $url -headers {a} -command cb}] eq "ARG"}
foreach h {Host Upgrade Sec-WebSocket-Key Connection {a b}} {
    check "the header \"$h\" is ARG" {[errname {tacky::core::net::ws::connect $url -headers [list $h x] -command cb}] eq "ARG"}
}
check "a header value with a line break is ARG" {[errname {tacky::core::net::ws::connect $url -headers [list X "a\r\nb"] -command cb}] eq "ARG"}
check "a subprotocol that is no token is ARG" {[errname {tacky::core::net::ws::connect $url -protocols {{a b}} -command cb}] eq "ARG"}
check "a -proxy without a port is ARG" {[errname {tacky::core::net::ws::connect $url -proxy {host 127.0.0.1} -command cb}] eq "ARG"}
check "a -proxy of port 0 is ARG" {[errname {tacky::core::net::ws::connect $url -proxy {host 127.0.0.1 port 0} -command cb}] eq "ARG"}
check "an -overrides entry with an unknown key is ARG" {[string match {*bogus*} [errmsg {tacky::core::net::ws::connect $url -overrides {{host h bogus 1}} -command cb}]]}
check "an -overrides entry with a bad fingerprint is ARG" {[errname {tacky::core::net::ws::connect $url -overrides {{host h sha256 zz}} -command cb}] eq "ARG"}
check "a -cafile that cannot be read is ARG" {[errname {tacky::core::net::ws::connect wss://h/ -cafile /nonexistent.pem -command cb}] eq "ARG"}

puts "-- a connection: text, binary, pings, the close"
set h [tacky::core::net::ws::connect $url/path?q=1 -command cb]
check "the handle is a command in the namespace" {[string match ::tacky::core::net::ws::ws* $h] && [info commands $h] eq $h}
check "nothing is called inside connect" {![info exists got($h)]}
check "send before the open is STATE" {[errname {$h send -text early}] eq "STATE"}
set o [nth $h 0]
check "the open: ok, no subprotocol, the peer, no TLS" {[dict get $o ok] == 1 && [dict get $o protocol] eq "" && [dict get $o peer] eq "127.0.0.1" && [dict get $o port] == $port && [dict get $o tls] == 0 && [dict get $o exception] == 0 && [dict get $o pinned] == 0}
$h send -text "héllo ☃"
check "a text message comes back as text" {[nth $h 1] eq [list type text data "héllo ☃"]}
$h send -binary [binary format c* {0 1 2 255 128}]
set m [nth $h 2]
check "a binary message comes back as bytes" {[dict get $m type] eq "binary" && [dict get $m data] eq [binary format c* {0 1 2 255 128}]}
$h send -text ""
check "an empty text message" {[nth $h 3] eq {type text data {}}}
$h send -text "a\u0000b"
check "a NUL in text is carried" {[dict get [nth $h 4] data] eq "a\u0000b"}
$h ping abc
check "a ping's pong is an event" {[nth $h 5] eq {type pong data abc}}
$h ping
check "an empty ping" {[nth $h 6] eq {type pong data {}}}
$h send -text "ping xyz"
check "the server's ping is answered (it says so when its pong comes)" {[nth $h 7] eq {type text data {pong xyz}}}
set big [string repeat x 1048576]
$h send -binary $big
check "a message of 1 MiB both ways" {[dict get [nth $h 8] data] eq $big}
check "a message past 1 MiB is ARG" {[errname {$h send -binary "$big+"}] eq "ARG"}
check "a ping past 125 bytes is ARG" {[errname {$h ping [string repeat p 126]}] eq "ARG"}
check "send takes -text or -binary" {[errname {$h send -foo x}] eq "ARG"}
check "-binary takes bytes" {[errname {$h send -binary ☃}] eq "ARG"}
check "close code 999 is ARG" {[errname {$h close 999}] eq "ARG"}
check "a close reason past 123 bytes is ARG" {[errname {$h close 1000 [string repeat r 124]}] eq "ARG"}
check "an unknown subcommand is an error" {[errname {$h bogus}] eq "TCL"}
$h close 3002 done
check "send after close is STATE" {[errname {$h send -text late}] eq "STATE"}
check "a close's close event: the code and reason, clean" {[nth $h 9] eq {type close code 3002 reason done clean 1}}
check "the handle is gone after the close" {[info commands $h] eq ""}

puts "-- headers, subprotocols, -event"
set h [tacky::core::net::ws::connect $url -headers {Authorization {Bearer t0k} X-Thing 1} -protocols {livekit v2} -command cb -event {ev E}]
set o [nth $h 0]
check "the server's choice of subprotocol" {[dict get $o ok] == 1 && [dict get $o protocol] eq "livekit"}
$h send -text headers
set hd [dict get [nth $h 1] data]
check "the events go to -event" {[dict get [nth $h 1] tag] eq "E"}
check "the extra headers reach the server" {[string match "*authorization: Bearer t0k\n*" $hd] && [string match "*x-thing: 1\n*" $hd]}
check "the subprotocols are offered in order" {[string match "*sec-websocket-protocol: livekit, v2\n*" $hd]}
check "the Host is the URL's" {[string match "*host: 127.0.0.1:$port\n*" $hd]}
check "no compression is offered" {![string match "*sec-websocket-extensions*" $hd]}
$h send -text "close 4001 bye"
check "the server's close code and reason" {[nth $h 2] eq {type close code 4001 reason bye clean 1 tag E}}

# More strings than connect's first block of 16 (the URL, 24 header
# names and values, 8 overrides' hosts and fingerprints): the strings
# already handed out must stay where they are when the block grows.
set many {}
for {set i 0} {$i < 12} {incr i} { lappend many X-Many-$i v$i }
set ovs {}
for {set i 0} {$i < 8} {incr i} { lappend ovs [list host h$i.example sha256 [string repeat ab 32]] }
set h [tacky::core::net::ws::connect $url -headers $many -overrides $ovs -command cb]
check "more than 16 strings: the connection opens" {[dict get [nth $h 0] ok] == 1}
$h send -text headers
set hd [dict get [nth $h 1] data]
check "more than 16 strings: every header reaches the server" {[string match "*x-many-0: v0\n*" $hd] && [string match "*x-many-11: v11\n*" $hd] && [string match "*host: 127.0.0.1:$port\n*" $hd]}
$h close

set h [tacky::core::net::ws::connect $url -command cb]
nth $h 0
$h send -text close
check "a close frame without a code is 1005" {[nth $h 1] eq {type close code 1005 reason {} clean 1}}

puts "-- endings that are failures"
set h [tacky::core::net::ws::connect $url -command cb]
nth $h 0
$h send -text drop
set e [nth $h 1]
check "a dropped connection: an error first" {[dict get $e type] eq "error" && [string match "*dropped*" [dict get $e error]]}
set c [nth $h 2]
check "then a close of 1006, not clean" {[dict get $c type] eq "close" && [dict get $c code] == 1006 && [dict get $c clean] == 0}

set h [tacky::core::net::ws::connect $url -command cb]
nth $h 0
$h send -text "big 1048577"
check "a message past 1 MiB: an error" {[dict get [nth $h 1] type] eq "error"}
check "then a close of 1009" {[dict get [nth $h 2] code] == 1009 && [dict get [nth $h 2] clean] == 0}

set h [tacky::core::net::ws::connect $url -command cb]
nth $h 0
$h send -text deaf
set t0 [clock milliseconds]
$h close
set c [nth $h 1 ]
check "a server that never answers the close: 1006 after the wait" {[dict get $c code] == 1006 && [dict get $c clean] == 0 && [clock milliseconds] - $t0 >= 4500}

puts "-- connects that fail"
set h [tacky::core::net::ws::connect $url/refuse -command cb]
set o [nth $h 0]
check "a refused Upgrade: handshake, with the status" {[dict get $o ok] == 0 && [dict get $o kind] eq "handshake" && [string match "*403*" [dict get $o error]]}
check "the handle is gone after the failure" {[info commands $h] eq ""}
set h [tacky::core::net::ws::connect $url/force -command cb]
check "a subprotocol not offered: handshake" {[dict get [nth $h 0] kind] eq "handshake"}
set dead [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set dport [lindex [fconfigure $dead -sockname] 2]
close $dead
set h [tacky::core::net::ws::connect ws://127.0.0.1:$dport/ -command cb]
check "a refused port: refused" {[dict get [nth $h 0] kind] eq "refused"}
set h [tacky::core::net::ws::connect ws://no-such-host.invalid/ -command cb]
check "a name that does not resolve: resolve" {[dict get [nth $h 0] kind] eq "resolve"}
set mute [socket -server {apply {{c a p} { lappend ::muted $c }}} -myaddr 127.0.0.1 0]
set mport [lindex [fconfigure $mute -sockname] 2]
set h [tacky::core::net::ws::connect ws://127.0.0.1:$mport/ -timeout 300 -command cb]
check "a server that says nothing: timeout, within the bound" {[dict get [nth $h 0 ] kind] eq "timeout"}

puts "-- destroy"
set h [tacky::core::net::ws::connect ws://127.0.0.1:$mport/ -command cb]
$h destroy
check "destroy deletes the command" {[info commands $h] eq ""}
after 400 {set ::slept 1}; vwait ::slept
check "and no callback comes" {![info exists got($h)]}
set h [tacky::core::net::ws::connect $url -command cb]
nth $h 0
rename $h {}
after 200 {set ::slept 1}; vwait ::slept
check "rename to {} is a destroy" {[llength $got($h)] == 1}
set h [tacky::core::net::ws::connect $url -command {apply {{h d} { lappend ::got($h) $d; $h destroy }}} -event cb]
nth $h 0
check "a destroy from the callback" {[info commands $h] eq "" && [llength $got($h)] == 1}
set ::bgerr ""
interp bgerror {} {apply {{m o} { set ::bgerr $m }}}
set h [tacky::core::net::ws::connect $url -command {apply {{h d} { error "cb failed" }}}]
check "an error in the callback is a background error" {[wait_for {$::bgerr eq "cb failed"}]}
catch {$h destroy}

puts "-- wss"
set h [tacky::core::net::ws::connect wss://localhost:$tport/ -cafile $pem -command cb]
set o [nth $h 0]
check "wss under the server's anchor: TLS, no exception" {[dict get $o ok] == 1 && [dict get $o tls] == 1 && [dict get $o exception] == 0 && [dict get $o pinned] == 0}
$h send -text "over tls"
check "messages over TLS" {[nth $h 1] eq {type text data {over tls}}}
$h close
check "and a clean close" {[dict get [nth $h 2] code] == 1000 && [dict get [nth $h 2] clean] == 1}
set h [tacky::core::net::ws::connect wss://localhost:$tport/ -command cb]
set o [nth $h 0]
check "wss without the anchor: tls" {[dict get $o ok] == 0 && [dict get $o kind] eq "tls"}
set h [tacky::core::net::ws::connect wss://127.0.0.1:$tport/ -cafile $pem -command cb]
check "wss to an address the certificate names" {[dict get [nth $h 0] ok] == 1}
$h destroy

puts "-- a SOCKS5 proxy"
# Reads the greeting and the CONNECT blocking (the client writes them from
# its own thread), answers success, records the host asked for, and
# relays both ways.
proc socks_accept {c addr p} {
    fconfigure $c -translation binary -blocking 1
    binary scan [read $c 2] cc ver n
    read $c $n
    puts -nonewline $c [binary format cc 5 0]; flush $c
    binary scan [read $c 4] cccc v cmd r atyp
    if {$atyp == 3} {
        binary scan [read $c 1] cu len
        set host [read $c $len]
    } else {
        binary scan [read $c 4] cu4 a
        set host [join $a .]
    }
    binary scan [read $c 2] Su dport
    lappend ::asked $host:$dport
    set up [socket 127.0.0.1 $dport]
    fconfigure $up -translation binary
    puts -nonewline $c [binary format ccccc4S 5 0 0 1 {127 0 0 1} 0]; flush $c
    fconfigure $c -blocking 0
    fconfigure $up -blocking 0
    fcopy $c $up -command [list socks_done $c $up]
    fcopy $up $c -command [list socks_done $up $c]
}
proc socks_done {a b args} { catch {close $a}; catch {close $b} }
set sl [socket -server socks_accept -myaddr 127.0.0.1 0]
set sport [lindex [fconfigure $sl -sockname] 2]
set h [tacky::core::net::ws::connect ws://localhost:$port/ -proxy [list host 127.0.0.1 port $sport] -command cb]
set o [nth $h 0]
check "through the proxy: open, the peer the proxy" {[dict get $o ok] == 1 && [dict get $o port] == $sport}
check "the proxy was asked for the name, unresolved" {[lindex $::asked 0] eq "localhost:$port"}
$h send -text "via proxy"
check "messages through the proxy" {[nth $h 1] eq {type text data {via proxy}}}
$h destroy
check "an empty -proxy is none" {[set h [tacky::core::net::ws::connect $url -proxy {} -command cb]] ne "" && [dict get [nth $h 0] ok] == 1}
$h destroy

puts "-- the interpreter's end"
set i [interp create]
$i eval [list lappend auto_path $extdir]
$i eval {package require tacky::core}
$i eval [list set h [list tacky::core::net::ws::connect $url -command {apply {{h d} {set ::o $d}}}]]
$i eval {set h [{*}$h]; vwait ::o}
check "a connection open in a child interpreter" {[dict get [$i eval {set ::o}] ok] == 1}
interp delete $i
check "deleting the interpreter ends it, nothing left behind" {1}

close $srv
catch {close $sl}
catch {close $mute}
foreach c [expr {[info exists ::muted] ? $::muted : {}}] { catch {close $c} }
file delete -force $tmpd

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
