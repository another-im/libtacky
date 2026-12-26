# The HTTP client in Tcl (tacky/http, its README.md): the one-call
# verbs tacky::http::get/post/put/cancel, the engine's handle
# API tacky::http::open/start/cancel/close, the events, and
# every rule of the Rust client it replaces -- tacky-core's src/http.rs and
# its unit tests, ffi/http.rs's tests, tests/cov_http*.rs and
# ext/tackyhttp/tests/test_tackyhttp.tcl, ported one behaviour at a time
# (the name of the test each comes from is in the comment above it). https
# is exercised as what it is, http over a tls-wrapped channel (the
# coreTls-constrained cases below); the rest dial plain. The servers run in
# this interpreter's event loop, one listener per test, each connection
# answered with the next of a list of replies.
package require tcltest
namespace import ::tcltest::*

package require tacky::http

# The https cases need tacky::core with its TLS commands and a TLS server (T1's).
testConstraint coreTls [expr {![catch {package require tacky::core}] && [info commands ::tacky::core::net::tls::import] ne ""}]
# Loaded above only to learn whether it exists: the lazy-load test below
# asks a fresh interpreter.

# ---------------------------------------------------------------------------
# The servers
#
#   srv_new REPLIES ?-many?  -> port. Connection N gets reply N (with -many
#                               the last reply answers every later one):
#     {send TEXT}        reads the request, writes TEXT, closes
#     {hold TEXT}        reads the request, writes TEXT, holds the socket
#                        until the client closes it
#     {dribble HEAD N}   reads the request, writes HEAD, then N bytes a
#                        thousand every 20 ms, closes
#     {noread MS}        never reads; closes after MS
#     {drain}            reads everything until the client goes away
#     {none}             closes at once
#   srv_heads PORT / srv_bodies PORT: what the requests carried, in order;
#   srv_accepts PORT; srv_open (connections still open, all servers).

array set ::srv {}
array set ::conns {}
set ::srvList {}
set ::connSeq 0

proc srv_new {replies args} {
    set l [socket -server srv_accept -myaddr 127.0.0.1 0]
    set port [lindex [fconfigure $l -sockname] 2]
    set ::srv($port,listener) $l
    set ::srv($port,replies) $replies
    set ::srv($port,many) [expr {"-many" in $args}]
    set ::srv($port,heads) {}
    set ::srv($port,bodies) {}
    set ::srv($port,accepts) 0
    set ::srv($port,drained) {}
    lappend ::srvList $port
    return $port
}
proc srv_accept {chan addr cport} {
    set port [lindex [fconfigure $chan -sockname] 2]
    set n $::srv($port,accepts)
    incr ::srv($port,accepts)
    set replies $::srv($port,replies)
    if {$n >= [llength $replies]} {
        if {!$::srv($port,many)} { close $chan; return }
        set n end
    }
    set reply [lindex $replies $n]
    fconfigure $chan -translation binary -blocking 0 -buffering full
    # The serial is what a timer holds on to, not the name alone: Tcl hands a
    # closed channel's name to the next socket, and a noread's or a dribble's
    # timer from an earlier test would otherwise close or write into a later
    # test's connection (http-batched-delivery's "no response", 2026-09-30).
    set conn [incr ::connSeq]
    set ::conns($chan) [dict create port $port reply $reply buf "" got 0 conn $conn]
    switch -- [lindex $reply 0] {
        noread {
            after [lindex $reply 1] [list srv_drop_if $chan $conn]
        }
        none { srv_drop $chan }
        default { fileevent $chan readable [list srv_read $chan] }
    }
}
proc srv_drop {chan} {
    catch {close $chan}
    unset -nocomplain ::conns($chan)
}
# CHAN, if it is still connection CONN (srv_accept's serial).
proc srv_is {chan conn} {
    expr {[info exists ::conns($chan)] && [dict get $::conns($chan) conn] == $conn}
}
proc srv_drop_if {chan conn} {
    if {[srv_is $chan $conn]} { srv_drop $chan }
}
proc srv_read {chan} {
    if {![info exists ::conns($chan)]} return
    set c $::conns($chan)
    if {[catch {read $chan} data]} { srv_drop $chan; return }
    set port [dict get $c port]
    if {[lindex [dict get $c reply] 0] eq "drain"} {
        dict incr c got [string length $data]
        set ::conns($chan) $c
        if {[eof $chan]} {
            lappend ::srv($port,drained) [dict get $c got]
            srv_drop $chan
        }
        return
    }
    if {[dict get $c got]} {
        # After the answer: only the client's close is of interest.
        if {[eof $chan]} { srv_drop $chan }
        return
    }
    dict append c buf $data
    set buf [dict get $c buf]
    set end [string first "\r\n\r\n" $buf]
    if {$end < 0} {
        set ::conns($chan) $c
        if {[eof $chan]} { srv_drop $chan }
        return
    }
    set head [string range $buf 0 $end+3]
    set clen 0
    regexp -nocase {\nContent-Length: *([0-9]+)} $head -> clen
    set body [string range $buf $end+4 end]
    if {[string length $body] < $clen} {
        set ::conns($chan) $c
        if {[eof $chan]} { srv_drop $chan }
        return
    }
    lappend ::srv($port,heads) [encoding convertfrom utf-8 $head]
    lappend ::srv($port,bodies) [string range $body 0 $clen-1]
    dict set c got 1
    set ::conns($chan) $c
    set reply [dict get $c reply]
    switch -- [lindex $reply 0] {
        send {
            catch {puts -nonewline $chan [lindex $reply 1]; flush $chan}
            srv_drop $chan
        }
        hold {
            catch {puts -nonewline $chan [lindex $reply 1]; flush $chan}
        }
        dribble {
            catch {puts -nonewline $chan [lindex $reply 1]; flush $chan}
            srv_dribble $chan [dict get $c conn] [lindex $reply 2]
        }
    }
}
proc srv_dribble {chan conn left} {
    if {![srv_is $chan $conn]} return
    if {$left <= 0 || [catch {puts -nonewline $chan [string repeat x 1000]; flush $chan}]} {
        srv_drop $chan
        return
    }
    after 20 [list srv_dribble $chan $conn [expr {$left - 1000}]]
}
proc srv_heads {port} { return $::srv($port,heads) }
proc srv_bodies {port} { return $::srv($port,bodies) }
proc srv_accepts {port} { return $::srv($port,accepts) }
proc srv_open {} { array size ::conns }
proc srv_close_all {} {
    foreach port $::srvList { catch {close $::srv($port,listener)} }
    set ::srvList {}
}
# A port nobody listens on.
proc dead_port {} {
    set l [socket -server {apply {args {}}} -myaddr 127.0.0.1 0]
    set port [lindex [fconfigure $l -sockname] 2]
    close $l
    return $port
}
proc url {port {path /}} { return http://127.0.0.1:$port$path }

# ---------------------------------------------------------------------------
# The client side: one handle for most tests, its events kept by id

proc pump {ms} { after $ms {set ::pumped 1}; vwait ::pumped }
# Pump until COND (an expr, in the caller) holds or MS pass; 1 when it held.
proc until {cond {ms 5000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $cond]]} {
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return 0 }
        set id [after [expr {min($left, 20)}] {set ::tick 1}]
        vwait ::tick
        after cancel $id
    }
    return 1
}

set ::deliveries {}
proc on_events {handle events} {
    lappend ::deliveries [list $handle $events]
    if {[info exists ::hook]} { {*}$::hook $handle $events }
}
proc events {handle} {
    set out {}
    foreach d $::deliveries {
        lassign $d h evs
        if {$h eq $handle} { lappend out {*}$evs }
    }
    return $out
}
proc events_of {handle id} {
    lmap ev [events $handle] { expr {[dict get $ev id] eq $id ? $ev : [continue]} }
}
proc progress_of {handle id} {
    lmap ev [events_of $handle $id] {
        expr {[dict get $ev type] eq "progress" ? [list [dict get $ev received] [dict get $ev total]] : [continue]}
    }
}
proc done_of {handle id} {
    foreach ev [events_of $handle $id] {
        if {[dict get $ev type] eq "done"} { return $ev }
    }
    return ""
}
proc wait_done {handle id {ms 5000}} {
    until {[done_of $handle $id] ne ""} $ms
    return [done_of $handle $id]
}
proc reset {} { set ::deliveries {}; unset -nocomplain ::hook }

set H [tacky::http::open -command on_events]
set ::seq 0
# Start SPEC (a dict, id added) on the shared handle and wait for its done;
# the id is left in ::last.
proc run {spec {ms 5000}} {
    set ::last r[incr ::seq]
    tacky::http::start $::H [dict merge [list id $::last method GET] $spec]
    return [wait_done $::H $::last $ms]
}
proc err {d} { dict get $d error }
proc status {d} { dict get $d status }

# The symbolic TACKY name an error carried, TCL for any other error, OK for none.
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

set tmp [temporaryDirectory]
proc tmpfile {name {content ""}} {
    set p [file join $::tmp $name]
    set f [open $p wb]
    puts -nonewline $f $content
    close $f
    return $p
}
proc slurp {p} { set f [open $p rb]; set d [read $f]; close $f; return $d }

set OK2 "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
proc redirect_to {loc {code 302}} {
    return "HTTP/1.1 $code Found\r\nLocation: $loc\r\nContent-Length: 0\r\n\r\n"
}

# ===========================================================================
# The package and the command surface (this suite's first half)

test http-package-is-tcl {tacky::http 0.2 is the Tcl package, the handle API's four commands, bulk, carries_secret and the three verbs in ::tacky::http} -body {
    set public [lmap c [info commands ::tacky::http::*] {
        expr {[string is lower [string index [namespace tail $c] 0]] ? $c : [continue]}
    }]
    list [package present tacky::http] [expr {[info procs ::tacky::http::start] ne ""}] \
        [expr {[lsort $public] eq [lsort {::tacky::http::open ::tacky::http::start ::tacky::http::cancel ::tacky::http::close ::tacky::http::bulk ::tacky::http::carries_secret ::tacky::http::get ::tacky::http::post ::tacky::http::put}]}]
} -result {0.2 1 1}

test http-tackytls-is-lazy {the package loads without tacky::core and an http transfer never asks for it} -body {
    set i [interp create]
    $i eval [list set auto_path $::auto_path]
    $i eval {package require tacky::http}
    set loaded [$i eval {expr {"tacky::core" in [package names] && ![catch {package present tacky::core}]}}]
    interp delete $i
    set port [srv_new [list [list send $::OK2]]]
    set d [run [list url [url $port]]]
    list $loaded [status $d] [expr {![catch {package present tacky::core}] && ![testConstraint coreTls]}]
} -result {0 200 0}

test http-open-surface {open's arguments, as the C binding took them} -body {
    list [string match {wrong # args*} [errmsg {tacky::http::open}]] \
        [string match {wrong # args*} [errmsg {tacky::http::open -command}]] \
        [errname {tacky::http::open -bogus x}] \
        [string match {wrong # args*} [errmsg {tacky::http::start}]] \
        [string match {wrong # args*} [errmsg {tacky::http::start x}]] \
        [string match {wrong # args*} [errmsg {tacky::http::cancel}]] \
        [string match {wrong # args*} [errmsg {tacky::http::cancel a b c}]] \
        [string match {wrong # args*} [errmsg {tacky::http::close}]]
} -result {1 1 ARG 1 1 1 1 1}

test http-bad-handle {an unknown or closed handle is BAD_HANDLE for all three} -body {
    set h2 [tacky::http::open -command on_events]
    set distinct [expr {$h2 ne $::H}]
    tacky::http::close $h2
    for {set i 0} {$i < 200} {incr i} { tacky::http::close [tacky::http::open -command on_events] }
    list $distinct [errname {tacky::http::close $h2}] \
        [errname {tacky::http::start $h2 {id a method GET url http://127.0.0.1:1/}}] \
        [errname {tacky::http::cancel $h2 a}] [errname {tacky::http::close nosuch}]
} -result {1 BAD_HANDLE BAD_HANDLE BAD_HANDLE BAD_HANDLE}

# ===========================================================================
# The one-call verbs (2026-10-07): get, post, put and cancel by id, over one
# handle of the engine's

# The done of the verb ID, waited for; ::vdone(ID) is set by the callback.
proc vdone {id {ms 5000}} {
    until "\[info exists ::vdone($id)\]" $ms
    return $::vdone($id)
}
proc vcb {id d} { set ::vdone($id) $d }

test https-verb-get {get to the loopback server: the engine's done dict, once, under an id of the verb's own} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    unset -nocomplain ::vdone
    set id [tacky::http::get [url $port /a] -command {vcb get}]
    set d [vdone get]
    pump 50
    list [string match https-* $id] [dict get $d id] [dict get $d status] [dict get $d body] [dict get $d error] \
        [expr {[dict get $d url] eq [url $port /a]}] [string match "GET /a HTTP/1.1\r\n*" [lindex [srv_heads $port] 0]]
} -match glob -result {1 https-* 200 ok {} 1 1}

test https-verb-get-to-a-file {get with -path writes the body there and the done names the path} -setup reset -body {
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]]]
    set out [file join $::tmp verb-get.bin]
    file delete $out
    unset -nocomplain ::vdone
    tacky::http::get [url $port /f] -path $out -command {vcb file}
    set d [vdone file]
    list [dict get $d status] [dict get $d body] [expr {[dict get $d path] eq $out}] [slurp $out]
} -cleanup { file delete [file join $::tmp verb-get.bin] } -result {200 {} 1 hello}

test https-verb-post {post sends -body as text with its -type, and -path as the file} -setup reset -body {
    set port [srv_new [list [list send $::OK2] [list send $::OK2]]]
    unset -nocomplain ::vdone
    tacky::http::post [url $port /t] -body "a=1" -type application/x-www-form-urlencoded -command {vcb text}
    set d1 [vdone text]
    set f [tmpfile verb-post.bin "from a file"]
    tacky::http::post [url $port /f] -path $f -command {vcb file}
    set d2 [vdone file]
    lassign [srv_heads $port] h1 h2
    list [dict get $d1 status] [dict get $d2 status] [srv_bodies $port] \
        [string match "POST /t HTTP/1.1\r\n*Content-Type: application/x-www-form-urlencoded\r\n*" $h1] \
        [string match "POST /f HTTP/1.1\r\n*" $h2] [dict exists $d2 path]
} -cleanup { file delete [file join $::tmp verb-post.bin] } -result {200 200 {a=1 {from a file}} 1 1 0}

test https-verb-put {put sends -body, and -path's file, as the request body} -setup reset -body {
    set port [srv_new [list [list send $::OK2] [list send $::OK2]]]
    unset -nocomplain ::vdone
    tacky::http::put [url $port /slot] -body "the text" -command {vcb text}
    set d1 [vdone text]
    set f [tmpfile verb-put.bin "the file"]
    tacky::http::put [url $port /slot2] -path $f -type image/png -command {vcb file}
    set d2 [vdone file]
    lassign [srv_heads $port] h1 h2
    list [dict get $d1 status] [dict get $d2 status] [srv_bodies $port] \
        [string match "PUT /slot HTTP/1.1\r\n*" $h1] [string match "PUT /slot2 HTTP/1.1\r\n*Content-Type: image/png\r\n*" $h2]
} -cleanup { file delete [file join $::tmp verb-put.bin] } -result {200 200 {{the text} {the file}} 1 1}

test https-verb-cancel {cancel by id ends a running verb as cancelled, once; an unknown or finished id is nothing} -setup reset -body {
    set hold [srv_new [list [list hold "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nstart"]]]
    unset -nocomplain ::vdone
    set ::vcalls 0
    set id [tacky::http::get [url $hold] -timeout-ms 20000 -command {apply {{d} { incr ::vcalls; set ::vdone(c) $d }}}]
    until {[srv_accepts $hold] == 1}
    tacky::http::cancel $id
    set d [vdone c]
    tacky::http::cancel $id
    tacky::http::cancel https-nosuch
    pump 50
    list [dict get $d status] [dict get $d error] $::vcalls
} -cleanup srv_close_all -result {0 cancelled 1}

test https-verb-progress {-progress hears {received total} as the body comes, ending at the whole} -setup reset -body {
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"]]]
    unset -nocomplain ::vdone
    set ::vprog {}
    tacky::http::get [url $port] -progress {lappend ::vprog} -command {vcb p}
    vdone p
    list [expr {[llength $::vprog] >= 1}] [lindex $::vprog end]
} -result {1 {received 2 total 2}}

test https-verb-refuses-plain-http-elsewhere {get of an http URL to another machine ends in the engine's refusal, never dialled} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    unset -nocomplain ::vdone
    tacky::http::get http://0.0.0.0:$port/x -command {vcb r}
    set d [vdone r]
    pump 50
    list [dict get $d status] [expr {[dict get $d error] eq "plain http only to this machine: http://0.0.0.0:$port/x"}] [srv_accepts $port]
} -result {0 1 0}

test https-verbs-share-one-handle {two verbs in flight run on the one handle the first opened} -setup reset -body {
    set port [srv_new [list [list send $::OK2]] -many]
    unset -nocomplain ::vdone
    tacky::http::get [url $port /one] -command {vcb one}
    set h $::tacky::http::verbHandle
    set handles [array size ::tacky::http::Hcmd]
    tacky::http::get [url $port /two] -command {vcb two}
    set both [array size ::tacky::http::Hactive]
    set running [dict size $::tacky::http::Hactive($h)]
    list [dict get [vdone one] status] [dict get [vdone two] status] \
        [expr {$::tacky::http::verbHandle eq $h}] [expr {[array size ::tacky::http::Hcmd] == $handles}] $running
} -result {200 200 1 1 2}

test https-verb-arguments {a missing -command or URL is wrong # args, an unknown option or a body on a get is ARG, a post or put wants one of -body and -path} -body {
    list [string match {wrong # args*} [errmsg {tacky::http::get http://127.0.0.1:1/}]] \
        [string match {wrong # args*} [errmsg {tacky::http::get}]] \
        [string match {wrong # args*} [errmsg {tacky::http::get http://127.0.0.1:1/ -command}]] \
        [errname {tacky::http::get http://127.0.0.1:1/ -bogus 1 -command x}] \
        [errname {tacky::http::get http://127.0.0.1:1/ -body x -command x}] \
        [errname {tacky::http::post http://127.0.0.1:1/ -command x}] \
        [errname {tacky::http::put http://127.0.0.1:1/ -body a -path b -command x}] \
        [errname {tacky::http::get http://127.0.0.1:1/ -timeout-ms soon -command x}]
} -result {1 1 1 ARG ARG ARG ARG TCL}

# ffi/http.rs a_bad_spec_is_refused_at_start_with_the_reason_and_starts_nothing,
# and this suite's synchronous refusals.
test http-spec-refusals {a bad spec is refused at start with the reason and starts nothing} -setup reset -body {
    set out {}
    foreach {spec name why} {
        "a b c"                                              TCL {}
        {method GET url http://127.0.0.1:1/}                 ARG {id and url are required}
        {id "" method GET url http://127.0.0.1:1/}           ARG {id and url are required}
        {id a method GET}                                    ARG {id and url are required}
        {id a method HEAD url http://127.0.0.1:1/}           ARG {GET, PUT or POST, not "HEAD"}
        {id a method DELETE url http://127.0.0.1:1/}         ARG {GET, PUT or POST}
        {id a method PUT url http://127.0.0.1:1/}            ARG {a PUT needs a path or a body}
        {id a method PUT url http://127.0.0.1:1/ path /x body y} ARG {a PUT needs a path or a body}
        {id a method GET url http://127.0.0.1:1/ timeout_ms soon} TCL {}
        {id a method GET url http://127.0.0.1:1/ max_bytes lots}  TCL {}
        {id a method GET url http://127.0.0.1:1/ max_bytes -1}    ARG {max_bytes}
        {id a method GET url http://127.0.0.1:1/ timeout_ms -5}   ARG {timeout_ms}
        {id a method GET url http://127.0.0.1:1/ max_bytes 18446744073709551616} TCL {}
        {id a method GET url http://127.0.0.1:1/ headers {a}}     TCL {}
    } {
        set got [errname {tacky::http::start $::H $spec}]
        set msg [errmsg {tacky::http::start $::H $spec}]
        if {$got ne $name || ![string match *$why* $msg]} { lappend out [list $spec $got $msg] }
    }
    pump 100
    list $out [llength $::deliveries]
} -result {{} 0}

test http-spec-accepted-edges {max_bytes 2^63-1 and an unknown key are accepted, and end in a done} -setup reset -body {
    set port [dead_port]
    list [errname {tacky::http::start $::H [list id big method GET url [url $port] max_bytes 9223372036854775807]}] \
        [errname {tacky::http::start $::H [list id extra method GET url [url $port] colour blue]}] \
        [expr {[wait_done $::H big] ne "" && [wait_done $::H extra] ne ""}] [llength [events $::H]]
} -result {OK OK 1 2}

test http-nothing-from-inside-start {no event is delivered from inside start, even for a URL refused at once} -setup reset -body {
    tacky::http::start $::H {id n1 method GET url "nota url"}
    set during [llength $::deliveries]
    set d [wait_done $::H n1]
    list $during [status $d] [err $d] [dict get $d body] [dict get $d url]
} -result {0 0 {bad url: nota url} {} {}}

# ===========================================================================
# URLs (http.rs urls_parse, urls_with_userinfo_ipv6_and_odd_shapes,
# a_query_only_location_and_a_fragment_resolve_as_a_browser_would)

proc P {s} { ::tacky::http::ParseUrl $s }
proc Perr {s} { catch {P $s} m; return $m }

test http-url-parse {the parts of a URL} -body {
    list [P https://up.example/a/b?c=1] [P http://127.0.0.1:8080] \
        [::tacky::http::HostHeader [P http://127.0.0.1:8080]] [P {http://[::1]:81/x}] \
        [P http://user:pw@127.0.0.1:81/x] [dict get [P HTTPS://h/] https] [dict get [P http://h?x=1] target]
} -result {{https 1 host up.example port 443 target /a/b?c=1} {https 0 host 127.0.0.1 port 8080 target /} 127.0.0.1:8080 {https 0 host ::1 port 81 target /x} {https 0 host 127.0.0.1 port 81 target /x} 1 /?x=1}

test http-url-host-header {Host carries brackets for IPv6 and the port only when not the default} -body {
    lmap u {{https://[2001:db8::1]/x} {https://[2001:db8::1]:8443/x} https://h/ http://h:80/ http://h:8080/} {
        ::tacky::http::HostHeader [P $u]
    }
} -result {{[2001:db8::1]} {[2001:db8::1]:8443} h h h:8080}

test http-url-refused {what does not parse} -body {
    list [Perr ftp://x/] [Perr nonsense] [Perr http://h:notaport/] [Perr http://h:65536/] \
        [Perr http:///x] [Perr {http://[::1/x}] [Perr "http://h/a b"] \
        [string match "bad url: http://h/a\r\nX: 1" [Perr "http://h/a\r\nX: 1"]]
} -result {{unsupported scheme in ftp://x/} {bad url: nonsense} {bad port in http://h:notaport/} {bad port in http://h:65536/} {bad url: http:///x} {bad url: http://[::1/x} {bad url: http://h/a b} 1}

test http-url-resolve {a Location against the URL that answered} -body {
    set base [P https://h/a/b]
    set q [P https://h:8443/a/b?q]
    set f [P https://h/a/b?old#frag]
    list [dict get [::tacky::http::Resolve $base /c] target] \
        [dict get [::tacky::http::Resolve $base c] target] \
        [dict get [::tacky::http::Resolve $base http://o:81/z] port] \
        [::tacky::http::Resolve $q c] [dict get [::tacky::http::Resolve $q /c?z] target] \
        [dict get $f target] [dict get [::tacky::http::Resolve $f ?x] target] \
        [dict get [::tacky::http::Resolve $f c?y] target] [::tacky::http::Render $f] \
        [::tacky::http::Render [P {http://[::1]:81/x}]]
} -result {/c /a/c 81 {https 1 host h port 8443 target /a/c} /c?z /a/b?old /a/b?x /a/c?y https://h/a/b?old {http://[::1]:81/x}}

# RFC 3986 §5.2 (review 2026-09-29 tcl L1): a `://` in the query is not a
# scheme, the base's query is no directory, `//host` keeps only the scheme,
# and dot segments go.
test http-url-resolve-rfc3986 {a query holding a URL, a path after a query, a network path and dot segments resolve as RFC 3986 has them} -body {
    set base [P https://h:8443/a/b?next=/x/y]
    list [dict get [::tacky::http::Resolve $base /login?next=https://x] target] \
        [dict get [::tacky::http::Resolve $base c] target] \
        [::tacky::http::Resolve $base //other/p] \
        [dict get [::tacky::http::Resolve $base ../c] target] \
        [dict get [::tacky::http::Resolve $base ./c/./d/../e?q=../z] target] \
        [dict get [::tacky::http::Resolve $base ..] target] \
        [dict get [::tacky::http::Resolve $base #only] target] \
        [dict get [::tacky::http::Resolve [P https://h/a/b] /../../x] target] \
        [catch {::tacky::http::Resolve $base mailto:x} e] $e
} -result {/login?next=https://x /a/c {https 1 host other port 443 target /p} /c /a/c/e?q=../z / /a/b?next=/x/y /x 1 {bad url: mailto:x}}

test http-url-same-origin {same scheme, host (any case) and port} -body {
    set base [P https://h/a/b?old#frag]
    list [::tacky::http::SameOrigin $base [P HTTPS://H:443/other]] \
        [::tacky::http::SameOrigin $base [P http://h/other]] \
        [::tacky::http::SameOrigin $base [P https://h:8443/other]]
} -result {1 0 0}

# ===========================================================================
# Transfers

# http.rs get_with_content_length_lands_in_memory_with_progress; the request
# line and the client's own headers; one connection per request.
test http-get-memory {a GET with Content-Length lands in memory with progress, the head as the client writes it} -setup reset -body {
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"]]]
    set d [run [list url [url $port /x?y=1]]]
    set head [lindex [srv_heads $port] 0]
    list [status $d] [dict get $d body] [lindex [progress_of $::H $::last] end] \
        [string match "GET /x?y=1 HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nUser-Agent: tacky\r\nConnection: close\r\n\r\n" $head] \
        [string match -nocase *accept* $head] [srv_accepts $port] [dict get $d url]
} -match glob -result {200 hello {5 5} 1 0 1 http://127.0.0.1:*/x?y=1}

# this suite's first transfer: the keys, the first and last progress.
test http-event-shapes {done and progress carry exactly the documented keys; done comes last} -setup reset -body {
    set body [string repeat 0123456789abcdef 1000]
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 16000\r\n\r\n$body"]]]
    set d [run [list url [url $port /ok]]]
    set evs [events_of $::H $::last]
    set first [lindex $evs 0]
    list [lsort [dict keys $d]] [lsort [dict keys $first]] \
        [dict get $first type] [dict get $first received] [dict get $first total] \
        [lindex [progress_of $::H $::last] end] [expr {[lindex $evs end] eq $d}] \
        [llength [lsearch -all -index 1 $evs done]] [expr {[dict get $d body] eq $body}]
} -result {{body error id status type url} {id received total type} progress 0 16000 {16000 16000} 1 1 1}

# http.rs chunked_and_close_delimited_bodies
test http-chunked-and-close-delimited {a chunked body and one that runs to the close} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nuntil the end"]]]
    set d1 [run [list url [url $p1]]]
    set d2 [run [list url [url $p2]]]
    list [dict get $d1 body] [dict get $d2 body] [lindex [progress_of $::H $::last] end]
} -result {abcde {until the end} {13 13}}

# http.rs put_sends_the_file_and_post_the_bytes; ffi/http.rs
# a_get_with_a_path_writes_the_file_and_a_put_or_post_sends_it_or_the_text
test http-put-file {a PUT sends the file with its size, type and the caller's headers} -setup reset -body {
    set up [tmpfile up.bin 0123456789]
    set port [srv_new [list [list send "HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n"]]]
    set d [run [list method PUT url [url $port /slot] path $up type image/png headers {Authorization {Bearer x}}]]
    set head [lindex [srv_heads $port] 0]
    list [status $d] [string match "PUT /slot HTTP/1.1\r\n*" $head] \
        [string match "*\r\nContent-Length: 10\r\n*" $head] [string match "*\r\nContent-Type: image/png\r\n*" $head] \
        [string match "*\r\nAuthorization: Bearer x\r\n*" $head] [lindex [srv_bodies $port] 0] \
        [expr {{10 10} in [progress_of $::H $::last]}] [dict get $d body]
} -cleanup { file delete $up } -result {201 1 1 1 1 0123456789 1 {}}

test http-post-bytes {a POST sends its text as UTF-8 and answers in memory} -setup reset -body {
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"]]]
    set d [run [list method POST url [url $port /v1/token] body "{\"a\":\"é\"}" type application/json]]
    set head [lindex [srv_heads $port] 0]
    list [status $d] [dict get $d body] [string match "POST /v1/token HTTP/1.1\r\n*" $head] \
        [string match "*\r\nContent-Length: 10\r\n*" $head] [string match "*\r\nContent-Type: application/json\r\n*" $head] \
        [expr {[lindex [srv_bodies $port] 0] eq [encoding convertto utf-8 "{\"a\":\"é\"}"]}]
} -result {200 ok 1 1 1 1}

test http-post-empty-and-file {a POST with no text sends Content-Length 0; with only a path, the file} -setup reset -body {
    set up [tmpfile post.bin "file body"]
    set port [srv_new [list [list send $::OK2] [list send $::OK2]] -many]
    set d1 [run [list method POST url [url $port /a]]]
    set d2 [run [list method POST url [url $port /b] path $up]]
    lassign [srv_heads $port] h1 h2
    list [status $d1] [string match "*\r\nContent-Length: 0\r\n*" $h1] [string match "*Content-Type*" $h1] \
        [status $d2] [lindex [srv_bodies $port] 1] [dict get $d2 body]
} -cleanup { file delete $up } -result {200 1 0 200 {file body} ok}

test http-put-text {a PUT with a body and no path sends the text} -setup reset -body {
    set port [srv_new [list [list send "HTTP/1.1 201 Created\r\nContent-Length: 6\r\n\r\nstored"]]]
    set d [run [list method PUT url [url $port /put] body "hello there" type text/plain headers {X-Test one}]]
    set head [lindex [srv_heads $port] 0]
    list [status $d] [dict get $d body] [lindex [srv_bodies $port] 0] \
        [string match "*\r\nContent-Type: text/plain\r\n*" $head] [string match "*\r\nX-Test: one\r\n*" $head]
} -result {201 stored {hello there} 1 1}

test http-put-binary-file {a PUT of a binary file sends its bytes as they are} -setup reset -body {
    set up [tmpfile bin.bin [string repeat "\x00\xff" 2500]]
    set port [srv_new [list [list send "HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n"]]]
    set d [run [list method PUT url [url $port /put] path $up]]
    list [status $d] [expr {[lindex [srv_bodies $port] 0] eq [string repeat "\x00\xff" 2500]}] \
        [string match "*\r\nContent-Length: 5000\r\n*" [lindex [srv_heads $port] 0]]
} -cleanup { file delete $up } -result {201 1 1}

# http.rs a_file_sink_writes_the_body_and_too_large_is_refused
test http-get-file-sink {a GET with a path writes the body there and carries none in done} -setup reset -body {
    set out [file join $::tmp down.bin]
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]]]
    set d [run [list url [url $port] path $out]]
    list [status $d] [dict get $d body] [slurp $out]
} -cleanup { file delete $out } -result {200 {} hello}

test http-get-file-sink-any-status {the body of any status goes to the file: the caller judges it} -setup reset -body {
    set out [file join $::tmp down404.bin]
    set port [srv_new [list [list send "HTTP/1.1 404 Not Found\r\nContent-Length: 4\r\n\r\nnope"]]]
    set d [run [list url [url $port] path $out]]
    list [status $d] [err $d] [slurp $out]
} -cleanup { file delete $out } -result {404 {} nope}

test http-too-large {max_bytes by Content-Length before any body, by count without one, exactly max_bytes is fine} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\n\r\nmore than four"]]]
    set p3 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]]]
    set d1 [run [list url [url $p1] max_bytes 4]]
    set d2 [run [list url [url $p2] max_bytes 4]]
    set d3 [run [list url [url $p3] max_bytes 5]]
    list [status $d1] [err $d1] [dict get $d1 body] [status $d2] [err $d2] [status $d3] [dict get $d3 body]
} -result {0 {too large} {} 0 {too large} 200 hello}

# test_transfer.tcl transfer-builtin-max-bytes: the total is reported first.
test http-too-large-after-the-total {a Content-Length past the bound is refused after progress named it} -setup reset -body {
    set port [srv_new [list [list hold "HTTP/1.1 200 OK\r\nContent-Length: 100000000\r\n\r\nstart"]]]
    set d [run [list url [url $port] max_bytes 4096]]
    list [err $d] [progress_of $::H $::last]
} -result {{too large} {{0 100000000}}}

# http.rs the_memory_sink_keeps_its_own_bound_whatever_max_bytes_says
test http-memory-bound {a memory sink keeps a mebibyte whatever max_bytes says} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 2097152\r\n\r\n"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\n\r\n[string repeat x [expr {(1 << 20) + 1}]]"]]]
    set d1 [run [list url [url $p1] max_bytes [expr {10 << 20}]]]
    set d2 [run [list url [url $p2]]]
    list [err $d1] [err $d2]
} -result {{too large} {too large}}

# http.rs redirects_are_followed_and_a_303_becomes_a_get
test http-303-becomes-get {a 303 to a POST becomes a GET without a body} -setup reset -body {
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone"]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /there] 303]]]]
    set d [run [list method POST url [url $p1 /here] body x]]
    set head [lindex [srv_heads $p2] 0]
    list [status $d] [dict get $d body] [string match "GET /there HTTP/1.1\r\n*" $head] \
        [lindex [srv_bodies $p2] 0] [string match *Content-Length* $head] [expr {[dict get $d url] eq [url $p2 /there]}]
} -result {200 done 1 {} 0 1}

test http-301-302-body-becomes-get {301 and 302 turn a request with a body into a GET; a GET stays a GET} -setup reset -body {
    set out {}
    foreach code {301 302} {
        set p2 [srv_new [list [list send $::OK2]]]
        set p1 [srv_new [list [list send [redirect_to [url $p2 /n] $code]]]]
        set d [run [list method PUT url [url $p1] body data]]
        lappend out $code [status $d] [lindex [split [lindex [srv_heads $p2] 0] " "] 0]
    }
    set out
} -result {301 200 GET 302 200 GET}

# http.rs a_308_repeats_a_put_with_its_file_from_the_start
test http-308-repeats-put {a 308 repeats a PUT with its file from the start; the bearer stays with its origin} -setup reset -body {
    set up [tmpfile up308.bin 0123456789]
    set p2 [srv_new [list [list send "HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n"]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /moved] 308]]]]
    set d [run [list method PUT url [url $p1 /slot] path $up headers {Authorization {Bearer x}}]]
    set h1 [lindex [srv_heads $p1] 0]
    set h2 [lindex [srv_heads $p2] 0]
    list [status $d] [string match "PUT /slot HTTP/1.1\r\n*" $h1] [string match "PUT /moved HTTP/1.1\r\n*" $h2] \
        [lindex [srv_bodies $p1] 0] [lindex [srv_bodies $p2] 0] \
        [string match "*Authorization: Bearer x\r\n*" $h1] [string match *Authorization* $h2] \
        [expr {[dict get $d url] eq [url $p2 /moved]}]
} -cleanup { file delete $up } -result {201 1 1 0123456789 0123456789 1 0 1}

test http-307-repeats-post {a 307 repeats a POST with its text} -setup reset -body {
    set port [srv_new [list [list send [redirect_to /again 307]] [list send $::OK2]]]
    set d [run [list method POST url [url $port /first] body payload]]
    list [status $d] [srv_bodies $port] [lmap h [srv_heads $port] {lindex [split $h " "] 0}]
} -result {200 {payload payload} {POST POST}}

test http-307-keeps-oauth-secrets-with-their-origin {a 307 or 308 of a POST whose form carries an OAuth secret is followed within the origin only, the refused hop never dialed; a form without one goes anywhere} -setup reset -body {
    set out {}
    foreach code {307 308} k {code refresh_token} {
        set p2 [srv_new [list [list send $::OK2]]]
        set p1 [srv_new [list [list send [redirect_to [url $p2 /token] $code]]]]
        set d [run [list method POST url [url $p1 /token] body "grant_type=x&$k=secret"]]
        lappend out [expr {[err $d] eq "redirect refused: [url $p2 /token]"}] [srv_accepts $p2]
    }
    set p [srv_new [list [list send [redirect_to /token2 307]] [list send $::OK2]]]
    set d [run [list method POST url [url $p /token] body "client_secret=s&code_verifier=v"]]
    lappend out [status $d] [srv_bodies $p]
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /x] 307]]]]
    set d [run [list method POST url [url $p1] body "codex=1&encode=2"]]
    lappend out [status $d] [srv_bodies $p2]
} -result {1 0 1 0 200 {client_secret=s&code_verifier=v client_secret=s&code_verifier=v} 200 codex=1&encode=2}

# http.rs a_redirect_loop_stops_after_the_limit
test http-redirect-limit {a redirect loop stops after ten; a 3xx without Location is an answer} -setup reset -body {
    set p1 [srv_new [list [list send [redirect_to /again]]] -many]
    set p2 [srv_new [list [list send "HTTP/1.1 302 Found\r\nContent-Length: 2\r\n\r\nno"]]]
    set d1 [run [list url [url $p1 /start]]]
    set d2 [run [list url [url $p2]]]
    list [err $d1] [srv_accepts $p1] [status $d2] [dict get $d2 body]
} -result {{stopped after 10 redirects} 11 302 no}

test http-redirect-ten-is-fine {ten redirects are followed} -setup reset -body {
    set replies [lrepeat 10 [list send [redirect_to /again]]]
    lappend replies [list send $::OK2]
    set port [srv_new $replies]
    set d [run [list url [url $port /start]]]
    list [status $d] [dict get $d body] [srv_accepts $port]
} -result {200 ok 11}

# http.rs a_redirect_within_the_origin_keeps_the_headers_and_the_final_url_is_reported
test http-redirect-same-origin {within the origin the headers follow; the fragment never goes out; the final URL is reported} -setup reset -body {
    set port [srv_new [list [list send [redirect_to /there?x=1]] [list send $::OK2]]]
    set d [run [list url [url $port /here#frag] headers {Authorization {Bearer x} Cookie a=b}]]
    lassign [srv_heads $port] h1 h2
    set p2 [srv_new [list [list send $::OK2]]]
    set d2 [run [list url [url $p2 /plain?q=1]]]
    list [status $d] [expr {[dict get $d url] eq [url $port /there?x=1]}] \
        [string match "GET /here HTTP/1.1\r\n*" $h1] [string match "GET /there?x=1 HTTP/1.1\r\n*" $h2] \
        [string match "*Authorization: Bearer x\r\nCookie: a=b\r\n*" $h1] [string match "*Authorization: Bearer x\r\nCookie: a=b\r\n*" $h2] \
        [expr {[dict get $d2 url] eq [url $p2 /plain?q=1]}]
} -result {200 1 1 1 1 1 1}

# http.rs a_redirect_to_another_origin_carries_none_of_the_callers_headers_and_names_the_host_that_answered
# ffi/http.rs a_redirect_names_the_host_that_answered_in_done
test http-redirect-other-origin {another origin gets none of the caller's headers, the client's own stay; away and back} -setup reset -body {
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /away]]]]]
    set d [run [list url [url $p1 /here] headers {Authorization {Bearer x} X-Custom 1}]]
    set h1 [lindex [srv_heads $p1] 0]
    set h2 [lindex [srv_heads $p2] 0]
    set r1 [list [status $d] [expr {[dict get $d url] eq [url $p2 /away]}] \
        [string match "*Authorization: Bearer x\r\n*" $h1] [string match "*X-Custom: 1\r\n*" $h1] \
        [string match *Authorization* $h2] [string match *X-Custom* $h2] \
        [string match "*\r\nHost: 127.0.0.1:$p2\r\n*" $h2] [string match "*\r\nUser-Agent: tacky\r\n*" $h2]]
    # A, then B, then A again: B's side never sees the bearer.
    set pa [srv_new {}]
    set pb [srv_new [list [list send [redirect_to [url $pa /x]]] [list send $::OK2]]]
    set ::srv($pa,replies) [list [list send [redirect_to [url $pb /back]]]]
    set d [run [list url [url $pb /start] headers {Authorization {Bearer x}}]]
    lappend r1 [status $d] [expr {[dict get $d url] eq [url $pb /back]}] \
        [string match *Authorization* [lindex [srv_heads $pa] 0]] \
        [lmap h [srv_heads $pb] {string match "*Authorization: Bearer x\r\n*" $h}]
} -result {200 1 1 1 0 0 1 1 200 1 0 {1 1}}

# cov_http_client.rs a_redirect_body_is_read_off_and_not_delivered
test http-redirect-body-not-delivered {a redirect's own body is not the answer} -setup reset -body {
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nfinal"]]]
    set p1 [srv_new [list [list send "HTTP/1.1 302 Found\r\nLocation: [url $p2 /there]\r\nContent-Length: 26\r\n\r\n<a href='/there'>moved</a>"]]]
    set d [run [list url [url $p1 /here]]]
    list [status $d] [dict get $d body] [expr {[dict get $d url] eq [url $p2 /there]}]
} -result {200 final 1}

# redirect_allowed (review 2026-09-29 tcl L8): each hop is judged on its
# resolved URL before it is dialed. Two servers on 127.0.0.1 stand for two
# hosts, the rule telling them apart by port.
proc only_port {port url} { string match "http://127.0.0.1:$port/*" $url }

test http-redirect-refused-by-the-rule-is-never-dialed {a hop the rule refuses ends the transfer with "redirect refused" and the other host gets no connection} -setup reset -body {
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /away]]]]]
    set d [run [list url [url $p1 /x] redirect_allowed [list only_port $p1]]]
    pump 50
    list [status $d] [expr {[err $d] eq "redirect refused: http://127.0.0.1:$p2/away"}] \
        [srv_accepts $p1] [srv_accepts $p2]
} -result {0 1 1 0}

test http-redirect-the-rule-allows-is-followed {a same-host hop the rule allows is followed to its answer} -setup reset -body {
    set p1 [srv_new [list [list send [redirect_to /there]] [list send $::OK2]]]
    set d [run [list url [url $p1 /x] redirect_allowed [list only_port $p1]]]
    list [status $d] [dict get $d body] [err $d] [srv_accepts $p1]
} -result {200 ok {} 2}

test http-redirect-without-a-rule-goes-anywhere {with no rule (a user's download) a redirect to another host is followed; a rule that throws refuses} -setup reset -body {
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /away]]] [list send [redirect_to [url $p2 /away]]]]]
    set d1 [run [list url [url $p1 /x]]]
    set d2 [run [list url [url $p1 /x] redirect_allowed {error boom}]]
    pump 50
    list [status $d1] [dict get $d1 body] [string match "redirect refused: *" [err $d2]] [srv_accepts $p2]
} -result {200 ok 1 1}

# The delta audit of 2026-10-27, D1: a rule answering `public` follows the
# hop and holds the rest of the transfer to the public internet: the first
# dial (to a host the caller trusts, here this machine) is plain, the hop's
# is refused before anything is dialled there.
test http-redirect-public-answer-makes-the-rest-public-only {a hop the rule answers `public` for is dialled public-only: http and this machine are refused, and that host gets no connection} -setup reset -body {
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to [url $p2 /away]]]]]
    set rule [list apply {{p1 url} {
        expr {[string match "http://127.0.0.1:$p1/*" $url] ? 1 : "public"}
    }} $p1]
    set d [run [list url [url $p1 /x] redirect_allowed $rule]]
    pump 50
    list [status $d] [string match "*public-only fetch is https only*" [err $d]] \
        [srv_accepts $p1] [srv_accepts $p2]
} -result {0 1 1 0}

test http-redirect-public-answer-is-not-a-refusal {a rule answering `public` for a hop within the same host follows it; only the later dial is public-only} -setup reset -body {
    set p1 [srv_new [list [list send [redirect_to /there]] [list send $::OK2]]]
    set d [run [list url [url $p1 /x] redirect_allowed {apply {{url} {return 1}}}]]
    list [status $d] [dict get $d body] [err $d]
} -result {200 ok {}}

test http-redirect-bad-location {a Location that does not parse ends the transfer with the reason} -setup reset -body {
    set port [srv_new [list [list send [redirect_to ftp://elsewhere/x]]]]
    err [run [list url [url $port]]]
} -result {unsupported scheme in ftp://elsewhere/x}

# An interim response is not the answer (review 2026-09-29 tcl L2): 100
# Plain http only to this machine (2026-10-07): 127.0.0.0/8, ::1 and
# localhost. On Linux 0.0.0.0 reaches the loopback, so a refused URL that were
# dialled would land on the suite's server and count an accept.
test http-plain-http-hosts {https goes anywhere; plain http to 127.0.0.0/8, ::1 and localhost only} -body {
    lmap u {https://example.com/ http://127.0.0.1/ http://127.255.0.9:81/x {http://[::1]:81/} http://LocalHost/
            http://0.0.0.0/ http://128.0.0.1/ http://127.0.0.1.example/ {http://[::2]/} http://localhost.example/} {
        ::tacky::http::Allowed [P $u]
    }
} -result {1 1 1 1 1 0 0 0 0 0}

test http-plain-http-to-another-machine-is-refused {an http URL whose host is not this machine ends in the http module's refusal and is never dialled} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    set d [run [list url http://0.0.0.0:$port/x]]
    set d2 [run {url http://example.com/x}]
    pump 50
    list [status $d] [expr {[err $d] eq "plain http only to this machine: http://0.0.0.0:$port/x"}] \
        [srv_accepts $port] [err $d2]
} -result {0 1 0 {plain http only to this machine: http://example.com/x}}

test http-redirect-to-another-machine-in-the-clear-is-refused {a redirect from this machine's http to another's is refused the same way, and the other is never dialled} -setup reset -body {
    set p2 [srv_new [list [list send $::OK2]]]
    set p1 [srv_new [list [list send [redirect_to http://0.0.0.0:$p2/away]]]]
    set d [run [list url [url $p1 /x]]]
    pump 50
    list [status $d] [expr {[err $d] eq "plain http only to this machine: http://0.0.0.0:$p2/away"}] \
        [srv_accepts $p1] [srv_accepts $p2]
} -result {0 1 1 0}

test http-plain-http-to-this-machine-is-accepted {http to localhost, in any case, is dialled, and a redirect from 127.0.0.1 to localhost is followed} -setup reset -body {
    set p1 [srv_new [list [list send $::OK2]]]
    set d1 [run [list url http://LocalHost:$p1/x]]
    set p3 [srv_new [list [list send $::OK2]]]
    set p2 [srv_new [list [list send [redirect_to http://localhost:$p3/there]]]]
    set d2 [run [list url [url $p2 /x]]]
    list [status $d1] [dict get $d1 body] [status $d2] [dict get $d2 url] [srv_accepts $p3]
} -match glob -result {200 ok 200 http://localhost:*/there 1}

# unasked and 103 are read past, 101 is refused.
test http-interim-responses-are-read-past {a 100 and a 103 before the final head are skipped; a 101 ends the transfer} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </s.css>\r\n\r\nHTTP/1.1 201 Created\r\nContent-Length: 2\r\n\r\nok"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 101 Switching Protocols\r\nUpgrade: h2c\r\n\r\n"]]]
    set d1 [run [list url [url $p1]]]
    set d2 [run [list url [url $p2]]]
    list [status $d1] [dict get $d1 body] [err $d1] [err $d2]
} -result {201 ok {} {unexpected 101 Switching Protocols}}

# http.rs the_answer_headers_are_lower_cased_and_the_status_is_whatever_it_was
test http-answer-headers {names are matched in any case, repeats and broken lines do not matter, the status is whatever it was} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 404 Not Found\r\nX-Thing: A\r\nx-thing: b\r\nbroken line\r\nCONTENT-LENGTH: 3\r\n\r\nabc"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 OK\r\n\r\n"]]]
    set p4 [srv_new [list [list send $::OK2]]]
    set p3 [srv_new [list [list send "HTTP/1.1 302 Found\r\nlocation: [url $p4 /l]\r\nTRANSFER-ENCODING: Chunked\r\n\r\n0\r\n\r\n"]]]
    set p5 [srv_new [list [list send "HTTP/1.0 599 Custom\r\ntransfer-encoding: gzip, CHUNKED\r\n\r\n2\r\nok\r\n0\r\n\r\n"]]]
    set d1 [run [list url [url $p1]]]
    set d2 [run [list url [url $p2]]]
    set d3 [run [list url [url $p3]]]
    set d5 [run [list url [url $p5]]]
    list [status $d1] [dict get $d1 body] [err $d2] [status $d3] [expr {[dict get $d3 url] eq [url $p4 /l]}] [status $d5] [dict get $d5 body]
} -result {404 abc {bad status line: "HTTP/1.1 OK"} 200 1 599 ok}

# http.rs a_closed_port_no_response_and_a_bad_status_line_are_errors
test http-connection-errors {a closed port, no response and a response that is not HTTP} -setup reset -body {
    set d1 [run [list url [url [dead_port]]]]
    set p2 [srv_new [list [list send ""]]]
    set p3 [srv_new [list [list send "SMTP 220 hi\r\n\r\n"]]]
    set p4 [srv_new [list {none}]]
    set d2 [run [list url [url $p2]]]
    set d3 [run [list url [url $p3]]]
    set d4 [run [list url [url $p4]]]
    list [status $d1] [string match "cannot connect to 127.0.0.1:*" [err $d1]] [dict get $d1 url] \
        [err $d2] [err $d3] [expr {[err $d4] ne ""}]
} -result {0 1 {} {no response} {not an HTTP response: "SMTP 220 hi"} 1}

# http.rs a_response_head_past_the_bound_is_refused
test http-head-bound {a response head past 64 KiB is refused; one just under is fine} -setup reset -body {
    set big [string repeat a [expr {(64 << 10) + 10}]]
    set small [string repeat a [expr {(64 << 10) - 100}]]
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nX-Pad: $big\r\nContent-Length: 0\r\n\r\n"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\nX-Pad: $small\r\nContent-Length: 2\r\n\r\nok"]]]
    set p3 [srv_new [list [list hold "HTTP/1.1 200 OK\r\nX-Pad: $big"]]]
    list [err [run [list url [url $p1]]]] [dict get [run [list url [url $p2]]] body] [err [run [list url [url $p3]]]]
} -result {{response head too large} ok {response head too large}}

# http.rs a_chunked_body_is_bounded_by_max_bytes_and_bad_chunks_are_errors;
# cov_http_client.rs a_chunked_body_cut_off_after_its_data_is_truncated_not_accepted
test http-chunked-errors {a chunked body is bounded, and bad or cut chunks are errors} -setup reset -body {
    set out {}
    foreach {reply max} [list \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n" 4 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nabc\r\n0\r\n\r\n" 0 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab" 0 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc" 0 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n[string repeat 1 2000]" 0 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nFFFFFFFFFFFFFFFF\r\nabcdefgh" 4 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10000000000000000\r\nab" 0 \
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3;ext=1\r\nabc\r\n0\r\n\r\n" 0 \
    ] {
        set port [srv_new [list [list send $reply]]]
        set d [run [list url [url $port] max_bytes $max]]
        lappend out [expr {[err $d] eq "" ? [dict get $d body] : [err $d]}]
    }
    set out
} -result {{too large} {bad chunk size "zz"} {truncated chunked body} {truncated chunked body} {bad chunked body} {too large} {bad chunk size "10000000000000000"} abc}

# http.rs a_body_shorter_than_its_content_length_is_truncated_not_accepted
test http-truncated-body {a body shorter than its Content-Length is truncated; a length that is no number is none} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc"]]]
    set p2 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: lots\r\n\r\nabc"]]]
    set out [file join $::tmp trunc.bin]
    set p3 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc"]]]
    set d3 [run [list url [url $p3] path $out]]
    list [err [run [list url [url $p1]]]] [dict get [run [list url [url $p2]]] body] [err $d3] [slurp $out]
} -cleanup { file delete $out } -result {{truncated body} abc {truncated body} abc}

test http-body-past-content-length {bytes past Content-Length are not the body} -setup reset -body {
    set port [srv_new [list [list hold "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabcdef"]]]
    dict get [run [list url [url $port]]] body
} -result abc

test http-memory-body-is-utf8 {a memory body is read as UTF-8, a bad byte replaced} -setup reset -body {
    set text [encoding convertto utf-8 "päev"]
    set port [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: [expr {[string length $text] + 1}]\r\n\r\n$text\xff"]]]
    set b [dict get [run [list url [url $port]]] body]
    list [string range $b 0 3] [string length $b]
} -result [list "päev" 5]

# http.rs a_put_answer_reports_no_progress_of_its_own
test http-put-progress {an upload's progress is the upload's: every total its size, monotonic, ending at n of n} -setup reset -body {
    set n [expr {3 * (64 << 10) + 5}]
    set up [tmpfile big.bin [string repeat \x07 $n]]
    set port [srv_new [list [list send "HTTP/1.1 201 Created\r\nContent-Length: 4\r\n\r\ndone"]]]
    set d [run [list method PUT url [url $port /slot] path $up]]
    set pr [progress_of $::H $::last]
    set got [lmap p $pr {lindex $p 0}]
    list [status $d] [expr {[lindex $pr end] eq [list $n $n]}] \
        [expr {[lsort -unique [lmap p $pr {lindex $p 1}]] eq $n}] [expr {$got eq [lsort -integer $got]}] \
        [string length [lindex [srv_bodies $port] 0]]
} -cleanup { file delete $up } -result [list 201 1 1 1 [expr {3 * (64 << 10) + 5}]]

# http.rs a_file_sink_that_cannot_be_created_is_an_error_and_a_missing_body_file_too
test http-file-errors {a sink that cannot be created, a body file that is not there (before any connection)} -setup reset -body {
    set p1 [srv_new [list [list send "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"]]]
    set p2 [srv_new [list [list send $::OK2]]]
    set d1 [run [list url [url $p1] path /nonexistent-dir-for-http-client-tests/down.bin]]
    set d2 [run [list method PUT url [url $p2] path /nonexistent-dir-for-http-client-tests/up.bin]]
    pump 50
    list [string match {cannot write /nonexistent-dir-for-http-client-tests/down.bin: *} [err $d1]] \
        [string match {cannot read /nonexistent-dir-for-http-client-tests/up.bin: *} [err $d2]] [srv_accepts $p2]
} -result {1 1 0}

# http.rs bad_headers_are_refused_before_a_byte_goes_out
test http-bad-headers {bad header names, the client's own names and control bytes are refused before any connection} -setup reset -body {
    set port [srv_new {}]
    set out {}
    foreach {k v why} [list \
        "X-Bad\r\nInjected" 1 "bad header name" \
        "" 1 "bad header name" \
        "X Space" 1 "bad header name" \
        Host evil "the client's own" \
        content-length 0 "the client's own" \
        Connection keep-alive "the client's own" \
        Content-Type x "the client's own" \
        Transfer-Encoding chunked "the client's own" \
        TE trailers "the client's own" \
        Trailer X-Sum "the client's own" \
        Upgrade websocket "the client's own" \
        Expect 100-continue "the client's own" \
        Authorization "Bearer x\r\nX-Injected: 1" "control byte" \
        Authorization "a\x00b" "control byte" \
        Authorization "a\x7fb" "control byte" \
    ] {
        set e [err [run [list url [url $port] headers [list $k $v]]]]
        if {![string match *$why* $e]} { lappend out [list $k $e] }
    }
    set t [err [run [list method POST url [url $port] body x type "text/plain\r\nX-Injected: 1"]]]
    pump 50
    list $out $t [srv_accepts $port]
} -result {{} {control byte in the content type} 0}

test http-good-headers {any token, any printable value, UTF-8 included, goes as given, in name order} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    set d [run [list url [url $port] headers [list X-Token_1.2! "vé value" A-First 1]]]
    set head [lindex [srv_heads $port] 0]
    list [status $d] [string match "*\r\nA-First: 1\r\nX-Token_1.2!: vé value\r\n\r\n" $head]
} -result {200 1}

# ===========================================================================
# Cancel, timeout, the deadline

# ffi/http.rs a_running_id_is_refused_cancel_ends_it_as_cancelled_and_the_id_is_free_again
test http-cancel {cancel ends a transfer at once as cancelled; the id is refused while it runs and free after} -setup reset -body {
    set hold [srv_new [list [list hold "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nstart"]]]
    tacky::http::start $::H [list id c1 method GET url [url $hold] timeout_ms 20000]
    until {[llength [events_of $::H c1]] > 0}
    set again [errname {tacky::http::start $::H [list id c1 method GET url [url $hold]]}]
    set why [errmsg {tacky::http::start $::H [list id c1 method GET url [url $hold]]}]
    set never [errname {tacky::http::cancel $::H nobody}]
    set t0 [clock milliseconds]
    tacky::http::cancel $::H c1
    set d [wait_done $::H c1]
    set took [expr {[clock milliseconds] - $t0}]
    set after [errname {tacky::http::cancel $::H c1}]
    set cut [until {[srv_open] == 0} 2000]
    set p2 [srv_new [list [list send $::OK2]]]
    reset
    tacky::http::start $::H [list id c1 method GET url [url $p2]]
    list $again $why $never [status $d] [err $d] [dict get $d body] [dict get $d url] [expr {$took < 1000}] \
        $after $cut [status [wait_done $::H c1]]
} -result {ARG {c1 is already running} OK 0 cancelled {} {} 1 OK 1 200}

# http.rs a_cancelled_handle_fails_before_any_connection_is_made
test http-cancel-before-begin {a transfer cancelled before the loop ran never dials} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    tacky::http::start $::H [list id cb method GET url [url $port]]
    tacky::http::cancel $::H cb
    set d [wait_done $::H cb]
    pump 100
    list [err $d] [srv_accepts $port] [llength [events_of $::H cb]]
} -result {cancelled 0 1}

# test_transfer.tcl transfer-builtin-cancel: after the first progress.
test http-cancel-mid-body {cancel during a body, the file left for the caller} -setup reset -body {
    set out [file join $::tmp slow.part]
    set port [srv_new [list [list dribble "HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\n" 1000000]]]
    tacky::http::start $::H [list id cm method GET url [url $port] path $out]
    until {[llength [progress_of $::H cm]] >= 2}
    tacky::http::cancel $::H cm
    set d [wait_done $::H cm]
    list [err $d] [lindex [progress_of $::H cm] 0] [file exists $out] [until {[srv_open] == 0} 2000]
} -cleanup { file delete $out } -result {cancelled {0 1000000} 1 1}

# cov_http_client.rs a_cancel_from_the_progress_callback_stops_the_upload_at_the_next_chunk
test http-cancel-from-progress {a cancel from the first progress of an upload stops it well short of the end} -setup reset -body {
    set port [srv_new [list {drain}]]
    set total [expr {32 << 20}]
    set ::hook [list apply {{h evs} {
        foreach ev $evs {
            if {[dict get $ev id] eq "cp" && [dict get $ev type] eq "progress"} { tacky::http::cancel $h cp }
        }
    }}]
    tacky::http::start $::H [list id cp method PUT url [url $port /slot] body [string repeat z $total]]
    set d [wait_done $::H cp 10000]
    until {[llength $::srv($port,drained)] > 0} 5000
    list [err $d] [llength [progress_of $::H cp]] [expr {[lindex $::srv($port,drained) 0] < $total}]
} -result {cancelled 1 1}

# cov_http_client.rs a_cancel_during_a_blocked_upload_reads_as_cancelled
test http-cancel-blocked-upload {a cancel breaks an upload the server never reads} -setup reset -body {
    set port [srv_new [list {noread 2000}]]
    tacky::http::start $::H [list id cu method PUT url [url $port /slot] body [string repeat z [expr {32 << 20}]]]
    pump 300
    set t0 [clock milliseconds]
    tacky::http::cancel $::H cu
    set d [wait_done $::H cu]
    list [err $d] [expr {[clock milliseconds] - $t0 < 1000}]
} -result {cancelled 1}

# http.rs cancel_and_timeout_end_a_hanging_read; a_server_that_never_sends_a_head_times_out
test http-timeout {the deadline ends a hanging body, a silent server and a partial head, at about the time asked} -setup reset -body {
    set out {}
    foreach reply [list \
        "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nstart" \
        "" \
        "HTTP/1.1 200 OK\r\nContent-Type: te" \
    ] {
        set port [srv_new [list [list hold $reply]]]
        set t0 [clock milliseconds]
        set d [run [list url [url $port] timeout_ms 300]]
        lappend out [err $d] [expr {[clock milliseconds] - $t0 < 2000}]
    }
    lappend out [until {[srv_open] == 0} 2000]
} -result {timeout 1 timeout 1 timeout 1 1}

test http-timeout-covers-redirects {the deadline is the whole request's, redirects included} -setup reset -body {
    set hold [srv_new [list [list hold ""]]]
    set port [srv_new [list [list send [redirect_to [url $hold /slow]]]]]
    set t0 [clock milliseconds]
    set d [run [list url [url $port] timeout_ms 300]]
    list [err $d] [expr {[clock milliseconds] - $t0 < 2000}] [srv_accepts $hold]
} -result {timeout 1 1}

test http-timeout-upload {the deadline ends an upload the server never reads} -setup reset -body {
    set port [srv_new [list {noread 2000}]]
    set d [run [list method PUT url [url $port] body [string repeat z [expr {32 << 20}]] timeout_ms 300]]
    err $d
} -result timeout

# A port whose SYNs the kernel drops: a listener with a backlog of zero, in
# a child that never accepts, its one queue slot taken by a filler. A
# connect to it hangs as one to a black-holed address does.
proc black_hole {} {
    set script [file join $::tmp blackhole.tcl]
    set f [open $script w]
    puts $f {set l [socket -server {apply {args {}}} -backlog 0 -myaddr 127.0.0.1 0]
puts [lindex [fconfigure $l -sockname] 2]; flush stdout; gets stdin}
    close $f
    set ::hole [open |[list [info nameofexecutable] $script] r+]
    set port [gets $::hole]
    set ::fillers {}
    for {set i 0} {$i < 8} {incr i} {
        set s [socket -async 127.0.0.1 $port]
        pump 300
        if {[fconfigure $s -connecting]} { close $s; break }
        lappend ::fillers $s
    }
    return [list $port [expr {[llength $::fillers] > 0 && [llength $::fillers] < 8}]]
}
proc black_hole_close {} {
    foreach s $::fillers { catch {close $s} }
    catch {puts $::hole ""; flush $::hole}
    catch {close $::hole}
}

# http.rs the_deadline_and_the_cancel_cover_the_connect; ffi/http.rs
# destroy_returns_promptly_from_a_transfer_stuck_in_its_connect
test http-connect-deadline-and-cancel {the deadline, a cancel and a close all end a connect that hangs, at once} -setup reset -body {
    lassign [black_hole] port isHole
    set t0 [clock milliseconds]
    set d [run [list url [url $port] timeout_ms 300]]
    set r [list $isHole [err $d] [expr {[clock milliseconds] - $t0 < 1500}]]
    tacky::http::start $::H [list id hc method GET url [url $port] timeout_ms 20000]
    pump 100
    set t0 [clock milliseconds]
    tacky::http::cancel $::H hc
    set d [wait_done $::H hc]
    lappend r [err $d] [expr {[clock milliseconds] - $t0 < 1000}]
    set h2 [tacky::http::open -command on_events]
    tacky::http::start $h2 [list id hd method GET url [url $port] timeout_ms 20000]
    pump 100
    set t0 [clock milliseconds]
    tacky::http::close $h2
    pump 200
    lappend r [expr {[clock milliseconds] - $t0 < 1000}] [llength [events $h2]]
} -cleanup black_hole_close -result {1 timeout 1 cancelled 1 1 0}

# ===========================================================================
# Failures end in done, never in a raise (ffi/http.rs
# failures_before_and_during_the_exchange_arrive_as_done_errors, cov_http.rs)

test http-ca-file {a trust anchor that does not read, or holds no certificate, is the transfer's error, whatever the scheme} -setup reset -body {
    set port [srv_new [list [list send $::OK2]] -many]
    set words [tmpfile words.pem "just words, no certificate here\n"]
    set d1 [run [list url [url $port] ca_file /nonexistent-http-client/ca.pem]]
    set d2 [run [list url https://127.0.0.1:1/ ca_file $words]]
    set d3 [run [list url [url $port] ca_file $words]]
    pump 50
    list [status $d1] [string match {ca_file /nonexistent-http-client/ca.pem: *} [err $d1]] \
        [string match "ca_file $words: *no CERTIFICATE block" [err $d2]] [string match "*no CERTIFICATE block" [err $d3]] \
        [srv_accepts $port]
} -cleanup { file delete $words } -result {0 1 1 1 0}

test http-unsupported-scheme {a scheme the client does not speak} -setup reset -body {
    err [run {url ftp://127.0.0.1/x}]
} -result {unsupported scheme in ftp://127.0.0.1/x}

test http-unresolvable-host {a host that does not resolve is a done error} -setup reset -body {
    set d [run {url https://no-such-host.invalid/ timeout_ms 5000} 10000]
    list [status $d] [expr {[err $d] ne ""}]
} -result {0 1}

# The C side's catch_unwind (ffi/http.rs a_panic_on_the_transfer_thread_ends_in_a_done_error_and_frees_the_id):
# any error in a step, a bug included, is one done error and the id is free.
test http-step-error-is-a-done {an error inside a step ends in one done error and frees the id} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    tacky::http::start $::H [list id boom method GET url [url $port]]
    set t [dict get $::tacky::http::Hactive($::H) boom]
    ::tacky::http::Step $t NoSuchStep
    set d [wait_done $::H boom]
    reset
    tacky::http::start $::H [list id boom method GET url [url $port]]
    set d2 [wait_done $::H boom]
    list [status $d] [string match {invalid command name*} [err $d]] [llength [lsearch -all -index 1 [events_of $::H boom] done]] [status $d2]
} -result {0 1 1 200}

# ===========================================================================
# Delivery and lifetime (this suite's second half; ffi/http.rs
# destroy_cancels_what_is_in_flight_joins_it_and_no_notify_follows)

test http-progress-throttled {a dribbled body arrives whole with progress more than once, throttled, in order} -setup reset -body {
    set port [srv_new [list [list dribble "HTTP/1.1 200 OK\r\nContent-Length: 50000\r\n\r\n" 50000]]]
    set d [run [list url [url $port /slow]] 8000]
    set got [lmap p [progress_of $::H $::last] {lindex $p 0}]
    list [status $d] [string length [dict get $d body]] [expr {[llength $got] >= 2 && [llength $got] <= 12}] \
        [expr {$got eq [lsort -integer $got]}] [lindex [progress_of $::H $::last] 0]
} -result {200 50000 1 1 {0 50000}}

test http-batched-delivery {events queued together arrive as one list} -setup reset -body {
    set port [srv_new [list [list send $::OK2]]]
    set d [run [list url [url $port]]]
    list [llength $::deliveries] [llength [lindex $::deliveries 0 1]]
} -result {1 4}

test http-server-timers-keep-to-their-connection {a noread timer left by an earlier connection does not close a later one given its channel name} -setup reset -body {
    set port [srv_new [list {noread 300}]]
    set c1 [socket 127.0.0.1 $port]
    set up [until {[srv_open] > 0} 2000]
    set name [lindex [array names ::conns] 0]
    set conn [dict get $::conns($name) conn]
    # The connection goes before its timer fires, and the next socket is
    # handed the same name (a stand-in for it here, a later serial).
    srv_drop $name
    close $c1
    set ::conns($name) [dict create port $port reply {hold ""} buf "" got 1 conn [expr {$conn + 1}]]
    pump 500
    set kept [info exists ::conns($name)]
    unset -nocomplain ::conns($name)
    list $up $kept
} -result {1 1}

test http-close-in-flight {close cuts every transfer at once, nothing is delivered after, the handle is gone} -setup reset -body {
    set hang [srv_new [list [list hold ""]]]
    set slow [srv_new [list [list dribble "HTTP/1.1 200 OK\r\nContent-Length: 50000\r\n\r\n" 50000]]]
    set h3 [tacky::http::open -command on_events]
    tacky::http::start $h3 [list id x1 method GET url [url $hang]]
    tacky::http::start $h3 [list id x2 method GET url [url $slow]]
    set under [until {[llength [events_of $h3 x2]] > 0} 3000]
    set n0 [llength $::deliveries]
    set t0 [clock milliseconds]
    tacky::http::close $h3
    set took [expr {[clock milliseconds] - $t0}]
    pump 500
    list $under [expr {$took < 500}] [expr {[llength $::deliveries] == $n0}] \
        [until {[srv_open] == 0} 2000] [errname {tacky::http::cancel $h3 x1}]
} -result {1 1 1 1 BAD_HANDLE}

test http-close-from-the-callback {a callback that closes its handle gets no further delivery} -setup reset -body {
    set ok [srv_new [list [list send $::OK2]]]
    set slow [srv_new [list [list dribble "HTTP/1.1 200 OK\r\nContent-Length: 50000\r\n\r\n" 50000]]]
    set h5 [tacky::http::open -command on_events]
    set ::hook [list apply {{closing h evs} { if {$h eq $closing} { tacky::http::close $h } }} $h5]
    tacky::http::start $h5 [list id i1 method GET url [url $ok]]
    tacky::http::start $h5 [list id i2 method GET url [url $slow]]
    set first [until {[llength [events $h5]] > 0} 3000]
    pump 500
    list $first [errname {tacky::http::close $h5}] [llength [lsearch -all -index 0 $::deliveries $h5]] \
        [until {[srv_open] == 0} 2000]
} -result {1 BAD_HANDLE 1 1}

test http-handles-are-not-reused {a handle opened after a close is a new name and hears only its own} -setup reset -body {
    set port [srv_new [list [list send $::OK2]] -many]
    set h6 [tacky::http::open -command on_events]
    tacky::http::start $h6 [list id l1 method GET url [url $port]]
    tacky::http::close $h6
    set h7 [tacky::http::open -command on_events]
    tacky::http::start $h7 [list id l2 method GET url [url $port]]
    set d [wait_done $h7 l2]
    tacky::http::close $h7
    list [expr {$h7 ne $h6}] [status $d] [llength [events $h6]] \
        [expr {[llength [events_of $h7 l2]] == [llength [events $h7]]}]
} -result {1 200 0 1}

test http-interp-teardown {deleting an interpreter with transfers in flight cuts them; the parent's handle still works} -setup reset -body {
    set hang [srv_new [list [list hold ""]]]
    set slow [srv_new [list [list dribble "HTTP/1.1 200 OK\r\nContent-Length: 50000\r\n\r\n" 50000]] -many]
    set kid [interp create]
    $kid eval [list set auto_path $::auto_path]
    $kid eval {package require tacky::http}
    $kid eval [list set hang [url $hang]]
    $kid eval [list set slow [url $slow]]
    $kid eval {
        set ::kidevents 0
        set c [tacky::http::open -command {apply {{h evs} { incr ::kidevents }}}]
        tacky::http::start $c [dict create id k1 method GET url $hang]
        tacky::http::start $c [dict create id k2 method GET url $slow]
        set c2 [tacky::http::open -command {apply {{h evs} { incr ::kidevents }}}]
        tacky::http::start $c2 [dict create id k3 method GET url $slow]
    }
    pump 300
    set t0 [clock milliseconds]
    interp delete $kid
    set took [expr {[clock milliseconds] - $t0}]
    set ok [srv_new [list [list send $::OK2]]]
    list [expr {$took < 1000}] [until {[srv_open] == 0} 2000] [status [run [list url [url $ok]]]]
} -result {1 1 200}

test http-background-error {an error in the command is a background error, and delivery goes on} -setup reset -body {
    set port [srv_new [list [list send $::OK2]] -many]
    set ::bg {}
    set old [interp bgerror {}]
    interp bgerror {} {apply {{msg opts} { lappend ::bg $msg }}}
    set h8 [tacky::http::open -command {apply {{h evs} { lappend ::h8evs $evs; error "from the command" }}}]
    set ::h8evs {}
    tacky::http::start $h8 [list id b1 method GET url [url $port]]
    until {[llength $::bg] > 0}
    tacky::http::start $h8 [list id b2 method GET url [url $port]]
    until {[llength $::bg] > 1}
    tacky::http::close $h8
    interp bgerror {} $old
    list [lsort -unique $::bg] [llength $::h8evs]
} -result {{{from the command}} 2}

# ===========================================================================
# https, against tacky-core's tls-test-server (examples/tls_test_server.rs,
# `make tls-test-server`): the Rust unit tests'
# rcgen arrangement, the certificate trusted with ca_file. TLS_TEST_SERVER
# names the binary, else the checkout's target/{debug,release}/examples/.

set tlsServerBin ""
if {[info exists ::env(TLS_TEST_SERVER)] && [file executable $::env(TLS_TEST_SERVER)]} {
    set tlsServerBin $::env(TLS_TEST_SERVER)
} else {
    # The cargo target dir: the build's (CARGO_TARGET_DIR, which deps.mk
    # exports and the container build sets to _build/linux/target), else
    # the checkout's target/, else the container build's.
    set tackyRoot [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    set targets {}
    if {[info exists ::env(CARGO_TARGET_DIR)]} { lappend targets $::env(CARGO_TARGET_DIR) }
    lappend targets [file join $tackyRoot target] [file join $tackyRoot _build linux target]
    foreach target $targets {
        foreach profile {debug release} {
            set b [file join $target $profile examples tls-test-server]
            if {[file executable $b]} { set tlsServerBin $b; break }
        }
        if {$tlsServerBin ne ""} break
    }
}
set tlsPort ""
set tlsCert [file join $::tmp tls-test-server-[pid].pem]
if {[testConstraint coreTls] && $tlsServerBin ne ""} {
    set tlsPipe [open |[list $tlsServerBin --cert $tlsCert] r+]
    fconfigure $tlsPipe -buffering line
    if {[gets $tlsPipe line] > 0 && [regexp {^port (\d+)$} $line -> tlsPort]} {
        testConstraint tlsServer 1
    }
}
proc surl {path} { return https://localhost:$::tlsPort$path }
proc srun {spec {ms 5000}} { run [dict merge [list ca_file $::tlsCert] $spec] $ms }

# http.rs https_needs_a_trusted_root_and_works_with_one
test https-trusted-root {https needs the anchor: refused without it, answered with it} -constraints tlsServer -setup reset -body {
    set d1 [run [list url [surl /hello]]]
    set d2 [srun [list url [surl /hello]]]
    list [status $d1] [expr {[err $d1] ne ""}] [status $d2] [dict get $d2 body] [dict get $d2 url]
} -match glob -result {0 1 200 {hello over tls} https://localhost:*/hello}

test https-lazy-tackytls {an https request is what loads tacky::core} -constraints tlsServer -setup reset -body {
    set i [interp create]
    $i eval [list set auto_path $::auto_path]
    $i eval {package require tacky::http}
    set before [$i eval {catch {package present tacky::core}}]
    $i eval [list set url [surl /hello]]
    $i eval [list set ca $::tlsCert]
    $i eval {
        set ::d ""
        set h [tacky::http::open -command {apply {{h evs} { foreach e $evs { if {[dict get $e type] eq "done"} { set ::d $e } } }}}]
        tacky::http::start $h [list id a method GET url $url ca_file $ca]
        set t [after 5000 {set ::d timeout}]
        vwait ::d
        after cancel $t
    }
    set r [list $before [$i eval {dict get $::d status}] [$i eval {catch {package present tacky::core}}]]
    interp delete $i
    set r
} -result {1 200 0}

test https-bodies {over TLS: a sized body to a file, chunked, to the clean close, and a cut stream is an error} -constraints tlsServer -setup reset -body {
    set out [file join $::tmp tls-bytes.bin]
    set d1 [srun [list url [surl /bytes/300000] path $out]]
    set d2 [srun [list url [surl /chunked]]]
    set d3 [srun [list url [surl /close]]]
    set d4 [srun [list url [surl /truncate]]]
    list [status $d1] [file size $out] [lindex [progress_of $::H r[expr {$::seq - 3}]] end] \
        [dict get $d2 body] [status $d3] [expr {[dict get $d3 body] ne ""}] [status $d4] [expr {[err $d4] ne ""}]
} -cleanup { file delete $out } -result {200 300000 {300000 300000} {hello world} 200 1 0 1}

test https-put-and-post {over TLS: a PUT of a file and a POST of text reach the server as sent} -constraints tlsServer -setup reset -body {
    set up [tmpfile tls-up.bin [string repeat "\x00\x01\xfe\xff" 50000]]
    set d1 [srun [list method PUT url [surl /echo] path $up type application/octet-stream]]
    set d2 [srun [list method POST url [surl /echo] body "{\"a\":1}" type application/json]]
    list [status $d1] [string length [encoding convertto utf-8 [dict get $d1 body]]] [status $d2] [dict get $d2 body]
} -cleanup { file delete $up } -result [list 200 [expr {[string length [encoding convertto utf-8 [encoding convertfrom -profile replace utf-8 [string repeat "\x00\x01\xfe\xff" 50000]]]]}] 200 {{"a":1}}]

test https-headers-and-same-origin-redirect {the head over TLS, and a redirect within the origin keeps the headers} -constraints tlsServer -setup reset -body {
    set d1 [srun [list url [surl /headers] headers {Authorization {Bearer x}}]]
    set d2 [srun [list url [surl /redirect/302?to=/headers] headers {Authorization {Bearer x}}]]
    list [string match "GET /headers HTTP/1.1\r\nHost: localhost:$::tlsPort\r\nUser-Agent: tacky\r\nConnection: close\r\nAuthorization: Bearer x\r\n*" [dict get $d1 body]] \
        [string match -nocase *accept* [dict get $d1 body]] \
        [status $d2] [string match "*Authorization: Bearer x\r\n*" [dict get $d2 body]] [expr {[dict get $d2 url] eq [surl /headers]}]
} -result {1 0 200 1 1}

# http.rs a_redirect_from_https_to_http_is_refused
test https-to-http-refused {a redirect from https to http is refused and the plain host never dialled} -constraints tlsServer -setup reset -body {
    set plain [srv_new [list [list send $::OK2]]]
    set d [srun [list url [surl /redirect/302?to=http://127.0.0.1:$plain/clear] headers {Authorization {Bearer x}}]]
    pump 50
    list [status $d] [string match "redirect from https to http refused: http://127.0.0.1:$plain/clear" [err $d]] [srv_accepts $plain]
} -result {0 1 0}

test https-status-and-drip {over TLS: any status is an answer, and a dripped body reports progress} -constraints tlsServer -setup reset -body {
    set d1 [srun [list url [surl /status/418]]]
    set d2 [srun [list url [surl /drip/20000]] 10000]
    set got [lmap p [progress_of $::H $::last] {lindex $p 0}]
    list [status $d1] [dict get $d1 body] [status $d2] [string length [dict get $d2 body]] \
        [expr {[llength $got] >= 2 && $got eq [lsort -integer $got]}]
} -result {418 {status 418} 200 20000 1}

test https-timeout-and-cancel {over TLS: the deadline and a cancel end a server that never answers} -constraints tlsServer -setup reset -body {
    set t0 [clock milliseconds]
    set d1 [srun [list url [surl /hang] timeout_ms 300]]
    set took [expr {[clock milliseconds] - $t0}]
    tacky::http::start $::H [list id hc2 method GET url [surl /hang] ca_file $::tlsCert]
    pump 200
    tacky::http::cancel $::H hc2
    set d2 [wait_done $::H hc2]
    list [err $d1] [expr {$took < 2000}] [err $d2]
} -result {timeout 1 cancelled}

test https-refused-certificate-reported {a refused certificate's report rides on the done} -constraints tlsServer -setup reset -body {
    set d [run [list url [surl /hello]]]
    set c [dict get $d certificate]
    list [status $d] [dict get $c host] [dict get $c reason] [regexp {^([0-9A-F]{2}:){31}[0-9A-F]{2}$} [dict get $c sha256]]
} -result {0 localhost self_signed 1}

test https-pin-lets-it-through {the tls_overrides entry of the dialled host pins its certificate, or excepts it until the end; an exception for another certificate, or for none, does not} -constraints tlsServer -setup reset -body {
    set sha [dict get [run [list url [surl /hello]]] certificate sha256]
    set other [join [lrepeat 32 00] :]
    set later [expr {[clock seconds] + 60}]
    set d1 [run [list url [surl /hello] tls_overrides [list [dict create host LOCALHOST sha256 $sha]]]]
    set d2 [run [list url [surl /hello] tls_overrides [list [dict create host elsewhere.test sha256 $sha]]]]
    set d3 [run [list url [surl /hello] tls_overrides [list [dict create host localhost ignore_until $later ignore_sha256 $sha]]]]
    set d4 [run [list url [surl /hello] tls_overrides [list [dict create host localhost ignore_until [expr {[clock seconds] - 60}] ignore_sha256 $sha]]]]
    set d5 [run [list url [surl /hello] tls_overrides [list [dict create host localhost ignore_until $later ignore_sha256 $other]]]]
    set d6 [run [list url [surl /hello] tls_overrides [list [dict create host localhost ignore_until $later]]]]
    list [status $d1] [dict get $d1 body] [dict exists $d1 certificate] [status $d2] [status $d3] [status $d4] [dict exists $d4 certificate] \
        [status $d5] [expr {[dict get $d5 certificate sha256] eq $sha}] [status $d6]
} -result {200 {hello over tls} 0 0 200 0 1 0 1 0}

# The exception rule (S2 of the alpha7 core audit): an exception accepts a
# certificate on the user's word, not a vouching for it, so a request carrying a
# credential is refused over a certificate only an exception let through, as
# the XMPP session keeps to channel-bound mechanisms on such a stream. A
# request without one goes ahead, and so does one whose certificate a pin
# accepted or that verified on its own.
test https-exception-keeps-credentials-home {over a certificate only an exception let through, an Authorization or Cookie header or an OAuth secret in the body ends the transfer; other requests, a pin and a certificate that verifies go ahead} -constraints tlsServer -setup reset -body {
    set sha [dict get [run [list url [surl /hello]]] certificate sha256]
    set exc [list [dict create host localhost ignore_until [expr {[clock seconds] + 60}] ignore_sha256 $sha]]
    set both [list [dict create host localhost sha256 $sha ignore_until [expr {[clock seconds] + 60}] ignore_sha256 $sha]]
    set pin [list [dict create host localhost sha256 $sha]]
    set form "grant_type=authorization_code&code=abc&code_verifier=xyz"
    set d1 [run [list url [surl /headers] tls_overrides $exc headers {Authorization {Bearer x}}]]
    set d2 [run [list url [surl /headers] tls_overrides $exc headers {cookie a=b}]]
    set d3 [run [list url [surl /headers] tls_overrides $exc headers {Proxy-Authorization {Basic eA==}}]]
    set d4 [run [list method POST url [surl /echo] tls_overrides $exc body $form type application/x-www-form-urlencoded]]
    set d5 [run [list url [surl /headers] tls_overrides $exc headers {X-Custom 1}]]
    set d6 [run [list method POST url [surl /echo] tls_overrides $exc body "{\"a\":1}" type application/json]]
    set d7 [run [list url [surl /headers] tls_overrides $pin headers {Authorization {Bearer x}}]]
    set d8 [run [list url [surl /headers] tls_overrides $both headers {Authorization {Bearer x}}]]
    set d9 [srun [list url [surl /headers] tls_overrides $exc headers {Authorization {Bearer x}}]]
    set refused "the server's certificate is accepted only by an exception; no credential is sent over it"
    list [lmap d [list $d1 $d2 $d3 $d4] {expr {[status $d] == 0 && [err $d] eq $refused && ![dict exists $d certificate]}}] \
        [status $d5] [string match "*X-Custom: 1\r\n*" [dict get $d5 body]] [status $d6] [dict get $d6 body] \
        [status $d7] [string match "*Authorization: Bearer x\r\n*" [dict get $d7 body]] [status $d8] [status $d9]
} -result {{1 1 1 1} 200 1 200 {{"a":1}} 200 1 200 200}

test https-exception-keeps-json-secrets-home {over such a certificate a JSON body with an OAuth secret and a body the spec calls secret end the transfer too} -constraints tlsServer -setup reset -body {
    set sha [dict get [run [list url [surl /hello]]] certificate sha256]
    set exc [list [dict create host localhost ignore_until [expr {[clock seconds] + 60}] ignore_sha256 $sha]]
    set refused "the server's certificate is accepted only by an exception; no credential is sent over it"
    lmap more {
        {body {{"a":{"code":"x"}}} type application/json} {body opaque secret_body 1} {body opaque}
    } {
        set d [run [list method POST url [surl /echo] tls_overrides $exc {*}$more]]
        expr {[err $d] eq $refused ? "refused" : [status $d]}
    }
} -result {refused refused 200}

test https-exception-keeps-a-secret-file-home {over such a certificate a file body the spec calls secret ends the transfer with nothing of it sent; the same file unspoken for, and over a pin, goes ahead} -constraints tlsServer -setup reset -body {
    set sha [dict get [run [list url [surl /hello]]] certificate sha256]
    set exc [list [dict create host localhost ignore_until [expr {[clock seconds] + 60}] ignore_sha256 $sha]]
    set pin [list [dict create host localhost sha256 $sha]]
    set refused "the server's certificate is accepted only by an exception; no credential is sent over it"
    set f [tmpfile secret.bin opaque]
    lmap {method overrides secret} [list PUT $exc 1 POST $exc 1 PUT $exc 0 PUT $pin 1] {
        set d [run [list method $method url [surl /echo] tls_overrides $overrides path $f secret_body $secret]]
        list [expr {[err $d] eq $refused ? "refused" : [status $d]}] [llength [progress_of $::H $::last]]
    }
} -result {{refused 0} {refused 0} {200 1} {200 1}}

test https-other-failures-carry-no-certificate {a failure that is not a certificate has no report} -constraints tlsServer -setup reset -body {
    set d [srun [list url [surl /truncate]]]
    list [status $d] [dict exists $d certificate]
} -result {0 0}

# Without the TLS server: the handshake against a peer that speaks no TLS,
# and the trust options a tls_overrides list gives the dialled host.
test https-peer-without-tls-fails-the-handshake {an https peer that closes on the ClientHello, or answers it in plain HTTP, ends the transfer in the handshake's error, with no certificate report} -constraints coreTls -setup reset -body {
    set closes [srv_new {none}]
    set plain [srv_new [list [list noread 300]]]
    set d1 [run [list url https://127.0.0.1:$closes/x]]
    set d2 [run [list url https://127.0.0.1:$plain/x timeout_ms 150]]
    list [status $d1] [expr {[err $d1] ne ""}] [dict exists $d1 certificate] \
        [srv_accepts $closes] [status $d2] [err $d2] [dict exists $d2 certificate]
} -result {0 1 0 1 0 timeout 0}

test http-trust-options-of-the-dialled-host {the tls_overrides entry for the host, matched without case, gives its -pin, -ignore-until and -ignore-sha256; empty fields and other hosts give nothing} -body {
    set o [list \
        [dict create sha256 AA:BB] \
        [dict create host other.test sha256 11:22 ignore_until 5] \
        [dict create host Up.Example sha256 AA:BB ignore_until 1700000000 ignore_sha256 CC:DD] \
        [dict create host up.example sha256 CC:DD] \
        [dict create host pinonly.test sha256 EE:FF ignore_until ""] \
        [dict create host exception.test sha256 "" ignore_until 42] \
        [dict create host bare.test]]
    lmap h {UP.EXAMPLE pinonly.test exception.test bare.test nowhere.test} {
        ::tacky::http::TrustOptions $o $h
    }
} -result {{-pin AA:BB -ignore-until 1700000000 -ignore-sha256 CC:DD} {-pin EE:FF} {-ignore-until 42} {} {}}

if {[info exists tlsPipe]} { catch {close $tlsPipe} }
file delete $tlsCert

tacky::http::close $H
srv_close_all
file delete [file join $::tmp blackhole.tcl]
