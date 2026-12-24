# Test of the tacky::core::stream commands of the tackycore extension under tclsh 9:
# the binding of the stream core (tacky-core/include/tacky_core.h),
# not the core under it, whose own suites are tacky-core's. Plain
# asserts like the sibling suites.
#
# Two peers. A plain Tcl socket server in this interpreter's event loop,
# for streams with `tls none`: what the binding writes is read here byte for
# byte and what it is sent arrives as events. And, when its path is given,
# the stream core's relay in echo mode (started with `open |`), for what
# needs TLS: the certificate report, pins and exceptions, the link's TLS
# facts, the channel bindings.
#
# Covered: the command surface and the handle table, connect's config and
# its refusals, the order of a connection's events (open, header, element,
# footer, closed) and their DATA shapes, a header and a restart as written,
# send's wire bytes, the element view both ways over a real stream (mixed
# content, namespaced attributes, xml:lang), the view's refusals before a
# byte is written (the caps, xmlns, a name that is no NCName, Tcl 9's C0 80
# for U+0000), states (send before open, anything after closed), delivery
# in batches with the loop's timers served, destroy from inside a callback
# and with events still queued, deleting an interpreter with live streams,
# `now` monotonic and in milliseconds, and over the relay: TLS 1.3 links,
# a refused certificate's CERT and CLOSED cert, pins and exceptions, and
# channel binding bytes.
#
# Usage: tclsh9.0 test_stream.tcl /path/to/_build/ext/core ?RELAY?
set extdir [file normalize [lindex $argv 0]]
set relay [lindex $argv 1]
lappend auto_path $extdir
package require tacky::core

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "TACKY"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}
proc pump {ms} { after $ms {set ::pumped 1}; vwait ::pumped }

# -- event capture ------------------------------------------------------------
# Every delivery as {tag handle kind data}, in order.
set ::evs {}
set ::tick 0
proc on_ev {tag h kind data} {
    lappend ::evs [list $tag $h $kind $data]
    set ::tick 1
    if {[info exists ::hook]} { uplevel #0 $::hook [list $h $kind $data] }
}
# The events of handle h, from index `from` on.
proc evs_of {h {from 0}} {
    set out {}
    foreach e [lrange $::evs $from end] {
        if {[lindex $e 1] eq $h} { lappend out [lrange $e 2 3] }
    }
    return $out
}
# Wait until `cond` (an expression, evaluated at the global level) holds;
# 1 if it did within `timeout` ms.
proc wait_for {cond {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel #0 [list expr $cond]]} {
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return 0 }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
    return 1
}
# The DATA of the first event of handle h of kind `kind` (after `skip` of
# them), waiting for it; "" (and a FAIL later) when none came.
proc wait_kind {h kind {skip 0} {timeout 5000}} {
    wait_for [format {[llength [lsearch -all -index 0 [evs_of %s] %s]] > %d} $h $kind $skip] $timeout
    set i [lindex [lsearch -all -index 0 [evs_of $h] $kind] $skip]
    if {$i eq ""} { return "" }
    return [lindex [evs_of $h] $i 1]
}
# A node with every attribute dict sorted, for comparing nodes whose
# attributes a writer may have put in another order.
proc node_canon {n} {
    dict set n attrs [lsort -stride 2 [dict get $n attrs]]
    dict set n children [lmap c [dict get $n children] {node_canon $c}]
    return $n
}
proc kinds {h} { lmap e [evs_of $h] { lindex $e 0 } }
proc not_log {kinds} { lmap k $kinds { if {$k in {log trace}} continue; set k } }

# -- the plain peer -------------------------------------------------------------
# Each connection's bytes in ::srv_in(N), its channel ::srv_chan(N), N
# counting from 1 in accept order.
set ::nconn 0
proc srv_accept {chan addr port} {
    set n [incr ::nconn]
    set ::srv_chan($n) $chan
    set ::srv_in($n) ""
    fconfigure $chan -blocking 0 -translation binary
    fileevent $chan readable [list srv_read $n $chan]
    set ::tick 1
}
proc srv_read {n chan} {
    set data [read $chan]
    if {$data ne ""} { append ::srv_in($n) $data }
    if {[eof $chan]} {
        fileevent $chan readable {}
        set ::srv_eof($n) 1
    }
    set ::tick 1
}
proc srv_send {n text} {
    puts -nonewline $::srv_chan($n) [encoding convertto utf-8 $text]
    flush $::srv_chan($n)
}
set srv [socket -server srv_accept -myaddr 127.0.0.1 0]
set port [lindex [fconfigure $srv -sockname] 2]
set plain [list domain example.test endpoint tcp host 127.0.0.1 port $port tls none]
set server_header "<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' id='s1' from='example.test' version='1.0' xml:lang='en'>"

# A stream over the plain peer, opened and its header read: {h n}.
proc plain_stream {tag} {
    set h [tacky::core::stream new -command [list on_ev $tag]]
    set before $::nconn
    tacky::core::stream connect $h $::plain
    wait_for {$::nconn > $before}
    set n $::nconn
    wait_kind $h open
    tacky::core::stream open $h {to example.test version 1.0 xmlns jabber:client}
    wait_for [format {[string match *<stream:stream* $::srv_in(%d)] || [string match *<stream* $::srv_in(%d)]} $n $n]
    srv_send $n $::server_header
    wait_kind $h header
    return [list $h $n]
}

# =============================================================================
puts "-- package and command surface"
set cmds {binding close connect destroy finish info limit new now open send stats}
check "twelve commands in ::tacky::core::stream" {[lsort [lmap c [info commands ::tacky::core::stream::*] {namespace tail $c}]] eq $cmds}
check "::tacky::core::stream is an ensemble over them" {[namespace ensemble exists ::tacky::core::stream] && [lsort [namespace eval ::tacky::core::stream {namespace export}]] eq $cmds}
check "package version" {[package present tacky::core] eq "0.1"}
# The Rust session's frame commands went with it on 2026-10-07; tls moved
# under net the same day.
check "and no frame commands beside the stream's: ::tacky::core holds only stream (an ensemble), json, keyring, net, text and xml" {[lsort [lmap n [namespace children ::tacky::core] {namespace tail $n}]] eq {json keyring net stream text xml} && [info commands ::tacky::core::*] eq "::tacky::core::stream"}
check "net holds the socket, tls and ws namespaces and no command of its own" {[lsort [lmap n [namespace children ::tacky::core::net] {namespace tail $n}]] eq {socket tls ws} && [info commands ::tacky::core::net::*] eq ""}

puts "-- now"
set t0 [tacky::core::stream now]
set c0 [clock milliseconds]
pump 120
set t1 [tacky::core::stream now]
set c1 [clock milliseconds]
check "now is an integer" {[string is wide -strict $t0] && $t0 >= 0}
check "and in milliseconds: 120 ms of the loop read as about 120" {($t1 - $t0) >= 100 && ($t1 - $t0) <= ($c1 - $c0) + 50}
set mono 1
set prev [tacky::core::stream now]
for {set i 0} {$i < 1000} {incr i} {
    set t [tacky::core::stream now]
    if {$t < $prev} { set mono 0 }
    set prev $t
}
check "and never goes back over a thousand reads" {$mono}
check "now takes no arguments" {[string match {wrong # args*} [errmsg {tacky::core::stream now 1}]]}

puts "-- the handle table"
check "new wants -command" {[string match {wrong # args*} [errmsg {tacky::core::stream new}]] && [string match {wrong # args*} [errmsg {tacky::core::stream new -bogus x}]]}
check "an empty -command is ARG" {[errname {tacky::core::stream new -command {}}] eq "ARG"}
check "a -command that is not a list is Tcl's error" {[errname [list tacky::core::stream new -command "on_ev \{"]] eq "TCL"}
set h1 [tacky::core::stream new -command {on_ev a}]
set h2 [tacky::core::stream new -command {on_ev b}]
check "handles look like tackystreamN, each its own" {[regexp {^tackystream\d+$} $h1] && [regexp {^tackystream\d+$} $h2] && $h1 ne $h2}
foreach c {connect open send limit close binding info stats finish destroy} {
    set a [expr {$c in {connect open send limit binding finish} ? [list tackystream999 x] : [list tackystream999]}]
    if {$c eq "binding"} { set a {tackystream999 exporter} }
    check "$c on an unknown handle is BAD_HANDLE" {[errname [list tacky::core::stream $c {*}$a]] eq "BAD_HANDLE"}
}
check "errorcode is {TACKY tacky::core -1 BAD_HANDLE}" {[catch {tacky::core::stream info tackystream999}] && $::errorCode eq {TACKY tacky::core -1 BAD_HANDLE}}
check "a name of another package's table is no stream handle" {[errname {tacky::core::stream info tackycore1}] eq "BAD_HANDLE"}
tacky::core::stream destroy $h2
check "destroy forgets the handle" {[errname {tacky::core::stream destroy $h2}] eq "BAD_HANDLE" && [errname {tacky::core::stream stats $h2}] eq "BAD_HANDLE"}
check "the next handle is a new name" {[set h3 [tacky::core::stream new -command {on_ev c}]] ni [list $h1 $h2]}
tacky::core::stream destroy $h3

puts "-- before connect"
check "stats any time: four counters, zero" {[tacky::core::stream stats $h1] eq {bytes_in 0 bytes_out 0 last_read_ms 0 queued_out 0}}
check "info before OPEN is STATE" {[errname {tacky::core::stream info $h1}] eq "STATE"}
check "open before OPEN is STATE" {[errname {tacky::core::stream open $h1 {to example.test}}] eq "STATE"}
check "send before open is STATE" {[errname {tacky::core::stream send $h1 {tag presence ns jabber:client}}] eq "STATE"}
check "binding before a connection is refused" {[errname {tacky::core::stream binding $h1 exporter}] in {STATE UNAVAILABLE}}
check "binding names the three types" {[errname {tacky::core::stream binding $h1 tls-unique}] eq "TCL" && [string match {*exporter, tls12-exporter, or end-point*} [errmsg {tacky::core::stream binding $h1 tls-unique}]]}
check "close wants a boolean" {[errname {tacky::core::stream close $h1 maybe}] eq "TCL"}
check "limit any time: a count, 0 for none" {[tacky::core::stream limit $h1 4096] eq "" && [tacky::core::stream limit $h1 0] eq ""}
check "limit refuses what is no count, as ARG" {[errname {tacky::core::stream limit $h1 -1}] eq "ARG" && [errname {tacky::core::stream limit $h1 lots}] eq "ARG" && [string match {wrong # args*} [errmsg {tacky::core::stream limit $h1}]]}

puts "-- connect's config"
check "connect wants a dict" {[errname {tacky::core::stream connect $h1 {domain}}] eq "TCL"}
check "an unknown key is ARG, named" {[errname {tacky::core::stream connect $h1 {domain x bogus 1}}] eq "ARG" && [string match {*bogus*} [errmsg {tacky::core::stream connect $h1 {domain x bogus 1}}]]}
check "endpoint is srv, tcp or websocket" {[errname {tacky::core::stream connect $h1 {domain x endpoint udp}}] eq "ARG"}
check "tls is required, prefer or none" {[errname {tacky::core::stream connect $h1 {domain x tls maybe}}] eq "ARG"}
check "port is 0 to 65535" {[errname {tacky::core::stream connect $h1 {domain x endpoint tcp host h port 65536}}] eq "ARG" && [errname {tacky::core::stream connect $h1 {domain x endpoint tcp host h port -1}}] eq "ARG" && [errname {tacky::core::stream connect $h1 {domain x port p}}] eq "TCL"}
check "step_timeout_ms is 32 bits of milliseconds" {[errname {tacky::core::stream connect $h1 {domain x step_timeout_ms 4294967296}}] eq "ARG"}
check "direct_tls and discover_websocket are booleans" {[errname {tacky::core::stream connect $h1 {domain x direct_tls perhaps}}] eq "TCL" && [errname {tacky::core::stream connect $h1 {domain x discover_websocket perhaps}}] eq "TCL"}
check "happy_eyeballs is a boolean" {[errname {tacky::core::stream connect $h1 {domain x happy_eyeballs perhaps}}] eq "TCL"}
check "public_only is a boolean" {[errname {tacky::core::stream connect $h1 {domain x public_only perhaps}}] eq "TCL"}
check "an override with an unknown key is ARG" {[errname {tacky::core::stream connect $h1 {domain x overrides {{host x pin 00}}}}] eq "ARG"}
check "an override that is not a dict is Tcl's error" {[errname {tacky::core::stream connect $h1 {domain x overrides {{host}}}}] eq "TCL"}
check "ignore_until is whole seconds" {[errname {tacky::core::stream connect $h1 {domain x overrides {{host x ignore_until soon}}}}] eq "TCL"}
check "the core refuses a fingerprint that is not 32 bytes of hex" {[errname {tacky::core::stream connect $h1 {domain x overrides {{host x sha256 AB:CD}}}}] eq "ARG"}
check "an exception's too" {[errname {tacky::core::stream connect $h1 {domain x overrides {{host x ignore_until 5 ignore_sha256 AB:CD}}}}] eq "ARG"}
check "and an override without a host" {[errname {tacky::core::stream connect $h1 {domain x overrides {{sha256_hex 00}}}}] eq "ARG"}
check "overrides that are no list are Tcl's error" {[errname {tacky::core::stream connect $h1 {domain x overrides "\{"}}] eq "TCL"}
# One Tcl value handed for both overrides and proxy, read as a list and
# then as a dict with a duplicate key (which drops an element an override
# was read from): the strings taken from it are held until connect has
# read them (RVL-C L2), and the config is refused, nothing read freed.
set shared [list {} [list host a.example sha256 [string repeat 00 32]] {} [list host b.example sha256 [string repeat 11 32]]]
check "overrides and proxy sharing one value with a duplicate key are refused, the strings intact" {[errmsg {tacky::core::stream connect $h1 [list domain x overrides $shared proxy $shared]}] eq "proxy takes a dict with a host and a port" && [lindex $shared 1] eq [list host a.example sha256 [string repeat 00 32]]}
check "a proxy that is no dict is Tcl's error" {[errname {tacky::core::stream connect $h1 {domain x proxy {host}}}] eq "TCL"}
check "a proxy without a host, or with an empty one, is ARG" {[errmsg {tacky::core::stream connect $h1 {domain x proxy {port 1080}}}] eq "proxy takes a dict with a host and a port" && [errname {tacky::core::stream connect $h1 {domain x proxy {host {} port 1080}}}] eq "ARG"}
check "a proxy's port is 1 to 65535, and required" {[errmsg {tacky::core::stream connect $h1 {domain x proxy {host h port 0}}}] eq "proxy's port must be 1 to 65535" && [errname {tacky::core::stream connect $h1 {domain x proxy {host h port 65536}}}] eq "ARG" && [errname {tacky::core::stream connect $h1 {domain x proxy {host h}}}] eq "ARG" && [errname {tacky::core::stream connect $h1 {domain x proxy {host h port p}}}] eq "ARG"}
# Every key well formed, the domain missing: the binding takes them all and
# the core refuses the config.
set full {endpoint tcp host 127.0.0.1 port 1 tls none step_timeout_ms 500 direct_tls 0 discover_websocket 0 happy_eyeballs 1 public_only 1 proxy {host 127.0.0.1 port 1080 username u password p}}
check "a full config with a proxy and its login gets past the binding to the core" {[errname {tacky::core::stream connect $h1 $full}] eq "ARG" && [string match {*domain*} [errmsg {tacky::core::stream connect $h1 $full}]] && [errname {tacky::core::stream connect $h1 [dict replace $full proxy {}]}] eq "ARG"}
check "and a config with no domain" {[errname {tacky::core::stream connect $h1 {endpoint tcp host 127.0.0.1 port 1 tls none}}] eq "ARG"}
check "and a TCP endpoint without a host, a WebSocket without a url" {[errname {tacky::core::stream connect $h1 {domain x endpoint tcp}}] eq "ARG" && [errname {tacky::core::stream connect $h1 {domain x endpoint websocket}}] eq "ARG"}
check "the message is the core's" {[errmsg {tacky::core::stream connect $h1 {endpoint tcp host 127.0.0.1 port 1 tls none}}] ne ""}
check "after every refusal the handle is still unconnected" {[errname {tacky::core::stream info $h1}] eq "STATE"}
tacky::core::stream destroy $h1

# =============================================================================
puts "-- public_only: a server-named target on the public internet only"
set hp [tacky::core::stream new -command {on_ev pp}]
tacky::core::stream connect $hp [dict replace $plain public_only 1]
set why [wait_kind $hp closed]
check "public_only dials no loopback address: closed as a resolve, the peer never dialled" {[dict get $why reason] eq "resolve" && [string match {*no public address*} [dict get $why text]] && $::nconn == 0}
tacky::core::stream destroy $hp

# =============================================================================
puts "-- a stream over the plain peer (tls none)"
set h [tacky::core::stream new -command {on_ev p}]
tacky::core::stream connect $h $plain
check "connect again is STATE" {[errname {tacky::core::stream connect $h $plain}] eq "STATE"}
check "the peer is dialled" {[wait_for {$::nconn == 1}]}
set link [wait_kind $h open]
check "OPEN carries the link" {[lsort [dict keys $link]] eq [lsort {transport host port endpoint_source direct_tls encrypted tls_version cipher exception pinned opened certificate}]}
check "a plain TCP link: manual, unencrypted, no certificate" {[dict get $link transport] eq "tcp" && [dict get $link host] eq "127.0.0.1" && [dict get $link port] == $port && [dict get $link endpoint_source] eq "manual" && ![dict get $link encrypted] && ![dict get $link direct_tls] && [dict get $link tls_version] eq "" && [dict get $link certificate] eq "" && ![dict get $link exception] && ![dict get $link pinned] && ![dict get $link opened]}
check "info is the same link" {[tacky::core::stream info $h] eq $link}
check "open is the first event that is not a log line" {[lindex [not_log [kinds $h]] 0] eq "open"}
check "send before the header is still STATE" {[errname {tacky::core::stream send $h {tag presence ns jabber:client}}] eq "STATE"}
check "binding on a plain stream is UNAVAILABLE, {TACKY tacky::core -5 UNAVAILABLE}" {[catch {tacky::core::stream binding $h exporter}] && $::errorCode eq {TACKY tacky::core -5 UNAVAILABLE} && [errname {tacky::core::stream binding $h end-point}] eq "UNAVAILABLE" && [errname {tacky::core::stream binding $h tls12-exporter}] eq "UNAVAILABLE"}

tacky::core::stream open $h {to example.test version 1.0 xmlns jabber:client xml:lang en}
check "open writes the header" {[wait_for {[string match {*<stream:stream*} $::srv_in(1)]}]}
set hdr $::srv_in(1)
check "with its attributes, the streams namespace and the content namespace" {[string match {*to=?example.test?*} $hdr] && [string match {*version=?1.0?*} $hdr] && [string match {*http://etherx.jabber.org/streams*} $hdr] && [string match {*jabber:client*} $hdr] && [string match {*xml:lang=?en?*} $hdr]}
check "open wants an attribute dict" {[errname {tacky::core::stream open $h {to}}] eq "TCL"}

srv_send 1 $server_header
set sh [wait_kind $h header]
check "HEADER is a childless node with the server's attributes and xmlns" {[dict get $sh children] eq {} && [dict get $sh attrs id] eq "s1" && [dict get $sh attrs from] eq "example.test" && [dict get $sh attrs version] eq "1.0" && [dict get $sh attrs xmlns] eq "jabber:client"}
check "and xml:lang in the XML namespace" {[dict get $sh attrs {http://www.w3.org/XML/1998/namespace lang}] eq "en"}

srv_send 1 "<stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>SCRAM-SHA-256</mechanism><mechanism>PLAIN</mechanism></mechanisms></stream:features>"
set f [wait_kind $h element]
check "an ELEMENT is a node dict in the stanza dict's key order" {[dict keys $f] eq {tag ns body tail attrs children}}
check "features: the streams namespace, the children in order, text as body" {[dict get $f tag] eq "features" && [dict get $f ns] eq "http://etherx.jabber.org/streams" && [dict get [lindex [dict get $f children] 0] ns] eq "urn:ietf:params:xml:ns:xmpp-sasl" && [lmap m [dict get [lindex [dict get $f children] 0] children] {dict get $m body}] eq {SCRAM-SHA-256 PLAIN}}

srv_send 1 "<message to='a@b' xmlns:p='urn:p' p:x='1' xml:lang='et' type='chat'>lead<body>hé \U0001F600 &amp; &lt;</body>mid<p:thing/>tail</message>"
set m [wait_kind $h element 1]
check "mixed content: body, then each child's tail" {[dict get $m body] eq "lead" && [dict get [lindex [dict get $m children] 0] tail] eq "mid" && [dict get [lindex [dict get $m children] 1] tail] eq "tail" && [dict get $m tail] eq ""}
check "the stream's content namespace is the element's" {[dict get $m ns] eq "jabber:client" && [dict get [lindex [dict get $m children] 0] ns] eq "jabber:client" && [dict get [lindex [dict get $m children] 1] ns] eq "urn:p"}
check "attributes: a name, or {ns name}" {[dict get $m attrs to] eq "a@b" && [dict get $m attrs type] eq "chat" && [dict get $m attrs {urn:p x}] eq "1" && [dict get $m attrs {http://www.w3.org/XML/1998/namespace lang}] eq "et" && [dict size [dict get $m attrs]] == 4}
check "text arrives as text: non-ASCII, astral, entities" {[dict get [lindex [dict get $m children] 0] body] eq "hé \U0001F600 & <"}

puts "-- send"
set before [string length $::srv_in(1)]
set n [tacky::core::stream send $h {tag message ns {} attrs {to a@b} body {} tail {} children {{tag body ns {} attrs {} body hello children {}}}}]
check "send answers the bytes it took on the wire" {[string is integer -strict $n] && $n > 0}
check "and the peer reads exactly that many" {[wait_for [format {[string length $::srv_in(1)] >= %d} [expr {$before + $n}]]] && [string length $::srv_in(1)] == $before + $n}
set wrote [encoding convertfrom utf-8 [string range $::srv_in(1) $before end]]
check "a root's ns of \"\" is the stream's content namespace, a child's its parent's" {[string match {<message*to=?a@b?*><body>hello</body></message>} $wrote] && [regexp -all {xmlns} $wrote] <= 1 && ([string first xmlns $wrote] < 0 || [string match {<message xmlns=?jabber:client?*} $wrote])}
# The view of the reply sent back: what went out comes in as it was.
srv_send 1 $wrote
set back [wait_kind $h element 2]
check "and the peer's echo of it parses to the same node" {[dict get $back tag] eq "message" && [dict get $back attrs] eq {to a@b} && [dict get [lindex [dict get $back children] 0] body] eq "hello"}
set before [string length $::srv_in(1)]
set odd [list tag x ns urn:x attrs [list {urn:p a} 1 xml:lang fr q {a"b'<&>}] body "léad" children [list [list tag y ns {} body "" tail "t\U0001F600il" attrs {} children {}]]]
set n [tacky::core::stream send $h $odd]
wait_for [format {[string length $::srv_in(1)] >= %d} [expr {$before + $n}]]
srv_send 1 [encoding convertfrom utf-8 [string range $::srv_in(1) $before end]]
set back [wait_kind $h element 3]
check "a node through view, writer, reader and view again keeps every field" {[dict get $back tag] eq "x" && [dict get $back ns] eq "urn:x" && [dict get $back body] eq "léad" && [dict get $back attrs {urn:p a}] eq "1" && [dict get $back attrs {http://www.w3.org/XML/1998/namespace lang}] eq "fr" && [dict get $back attrs q] eq {a"b'<&>} && [dict get [lindex [dict get $back children] 0] ns] eq "urn:x" && [dict get [lindex [dict get $back children] 0] tail] eq "t\U0001F600il"}

puts "-- the view's refusals: nothing is written"
# Every byte the core took has gone out and reached the peer: nothing
# queued, and what the peer has read is what stats counts.
proc settle {} {
    wait_for {[dict get [tacky::core::stream stats $::h] queued_out] == 0 && [string length $::srv_in(1)] == [dict get [tacky::core::stream stats $::h] bytes_out]}
    pump 20
    wait_for {[dict get [tacky::core::stream stats $::h] queued_out] == 0 && [string length $::srv_in(1)] == [dict get [tacky::core::stream stats $::h] bytes_out]}
    return [list [string length $::srv_in(1)] [dict get [tacky::core::stream stats $::h] bytes_out]]
}
# A refusal, checked to have written nothing: neither the counter nor the
# peer moves across it (nor in the 30 ms after). Its error name, as errname.
set ::noisy {}
proc refused {script} {
    set before [settle]
    set name [uplevel 1 [list errname $script]]
    pump 30
    if {[settle] ne $before} { lappend ::noisy $script }
    return $name
}
proc refused_msg {script} {
    set before [settle]
    set msg [uplevel 1 [list errmsg $script]]
    pump 30
    if {[settle] ne $before} { lappend ::noisy $script }
    return $msg
}
check "a node with no tag is Tcl's error" {[refused {tacky::core::stream send $h {ns jabber:client}}] eq "TCL" && [errmsg {tacky::core::stream send $h {ns jabber:client}}] eq "node has no tag"}
check "attrs that are not a dict, children that are not a list" {[refused {tacky::core::stream send $h {tag x attrs {a}}}] eq "TCL" && [refused [list tacky::core::stream send $h [list tag x children "\{"]]] eq "TCL"}
check "a node that is not a dict" {[refused {tacky::core::stream send $h {tag}}] eq "TCL"}
check "an xmlns attribute is ARG" {[refused {tacky::core::stream send $h {tag x attrs {xmlns urn:y}}}] eq "ARG"}
check "an element in the xmlns namespace is ARG" {[refused {tacky::core::stream send $h {tag x ns http://www.w3.org/2000/xmlns/}}] eq "ARG"}
check "a tag that is no NCName is ARG" {[refused {tacky::core::stream send $h {tag {a b}}}] eq "ARG" && [refused {tacky::core::stream send $h {tag p:x}}] eq "ARG"}
check "an attribute name that is no NCName is ARG" {[refused {tacky::core::stream send $h {tag x attrs {{1a} v}}}] eq "ARG"}
check "Tcl 9's C0 80 for U+0000 is refused, in a body or an attribute" {[refused [list tacky::core::stream send $h [list tag x body "a\u0000b"]]] eq "ARG" && [refused [list tacky::core::stream send $h [list tag x attrs [list a "\u0000"]]]] eq "ARG"}
check "a control character XML has no place for is ARG" {[refused [list tacky::core::stream send $h [list tag x body "a\u0001b"]]] eq "ARG"}
set deep {tag leaf}
for {set i 1} {$i < 100} {incr i} { set deep [list tag n children [list $deep]] }
set deeper [list tag n children [list $deep]]
check "100 levels go out" {[tacky::core::stream send $h $deep] > 0}
check "101 are ARG" {[refused {tacky::core::stream send $h $deeper}] eq "ARG"}
set deepest $deep
for {set i 0} {$i < 110} {incr i} { set deepest [list tag n children [list $deepest]] }
check "past the binding's own guard (200) it is refused before the core: Tcl's error" {[refused_msg {tacky::core::stream send $h $deepest}] eq "stanza tree too deep"}
set wide [list tag x children [lrepeat 65535 {tag y}]]
check "65,536 elements go out" {[tacky::core::stream send $h $wide] > 0}
check "65,537 are ARG" {[refused [list tacky::core::stream send $h [list tag x children [lrepeat 65536 {tag y}]]]] eq "ARG"}

puts "-- the server's limit (XEP-0478 max-bytes)"
tacky::core::stream limit $h 4096
set big [list tag message ns {} attrs {to a@b} children [list [list tag body body [string repeat x 5000]]]]
set fits [list tag message ns {} attrs {to a@b} children [list [list tag body body [string repeat x 4000]]]]
check "over it is ARG" {[refused [list tacky::core::stream send $h $big]] eq "ARG"}
check "naming both lengths" {[string match {*bytes written, over the 4096 this stream's server accepts*} [refused_msg [list tacky::core::stream send $h $big]]]}
check "under it goes out" {[set n [tacky::core::stream send $h $fits]] > 4000 && $n <= 4096}
tacky::core::stream limit $h 0
check "and 0 lifts it" {[tacky::core::stream send $h $big] > 5000}
check "and none of the refused wrote a byte: the counter and the peer stood still across each" {[llength $::noisy] == 0}
check "the stream still sends after them" {[tacky::core::stream send $h {tag presence}] > 0}

puts "-- restart"
set before [string length $::srv_in(1)]
tacky::core::stream open $h {to example.test version 1.0 xmlns jabber:client}
check "a second open writes a second header" {[wait_for [format {[string first <stream:stream [string range $::srv_in(1) %d end]] >= 0} $before]]}
srv_send 1 [string map {s1 s2} $server_header]
set sh2 [wait_kind $h header 1]
check "and the server's new header is a second HEADER" {[dict get $sh2 attrs id] eq "s2"}
srv_send 1 "<iq type='result' id='r1'/>"
check "elements after it parse under the new header" {[dict get [wait_kind $h element 4] attrs id] eq "r1"}

puts "-- stats"
set st [tacky::core::stream stats $h]
check "stats counts both ways and the last read" {[dict get $st bytes_in] > 0 && [dict get $st bytes_out] > 0 && [dict get $st last_read_ms] > 0 && [dict get $st last_read_ms] <= [tacky::core::stream now] && [dict get $st queued_out] >= 0}
check "bytes_in is what the peer sent" {[dict get $st bytes_in] > [string length $server_header]}

puts "-- delivery in batches"
set ::timer_seen -1
set base [llength [lsearch -all -index 0 [evs_of $h] element]]
set burst ""
for {set i 0} {$i < 200} {incr i} { append burst "<message id='b$i'><body>$i</body></message>" }
# The timer is made inside the burst's first callback, so it comes due while
# the burst is being delivered: it runs within the next batch or two only if
# a delivery pass yields after its batch (TC_DELIVER_BATCH, 16); without the
# yield it would wait for all 200.
set ::hook {apply {{h kind data} {
    if {$kind eq "element" && [dict get $data attrs id] eq "b0"} {
        after 0 {set ::timer_seen [llength [lsearch -all -index 0 [evs_of $::h] element]]}
    }
}}}
srv_send 1 $burst
wait_for [format {[llength [lsearch -all -index 0 [evs_of %s] element]] >= %d} $h [expr {$base + 200}]]
set ids [lmap e [lrange [lmap e [evs_of $h] {if {[lindex $e 0] ne "element"} continue; set e}] $base end] {dict get [lindex $e 1] attrs id}]
check "a burst of 200 arrives whole and in order" {[llength $ids] == 200 && [lindex $ids 0] eq "b0" && [lindex $ids end] eq "b199"}
unset ::hook
check "and a timer made in the first callback ran within two batches, not after the burst" {$::timer_seen > $base && $::timer_seen <= $base + 32}

puts "-- the end"
srv_send 1 "</stream:stream>"
set ft [wait_kind $h footer]
check "the server's footer is FOOTER, with no node over TCP" {[lsearch [kinds $h] footer] >= 0 && $ft eq ""}
check "and the connection stays the host's to end: no CLOSED yet" {[lsearch [kinds $h] closed] < 0}
close $::srv_chan(1)
set cl [wait_kind $h closed]
check "then CLOSED: a reason and words" {[dict keys $cl] eq {reason text} && [dict get $cl reason] in {eof io}}
check "CLOSED is the last event" {[lindex [not_log [kinds $h]] end] eq "closed" && [lsearch [not_log [kinds $h]] footer] < [lsearch [not_log [kinds $h]] closed]}
set nclosed [llength [lsearch -all [kinds $h] closed]]
check "after it send and open are CLOSED, {TACKY tacky::core -3 CLOSED}" {[errname {tacky::core::stream send $h {tag presence}}] eq "CLOSED" && [catch {tacky::core::stream open $h {to x}}] && $::errorCode eq {TACKY tacky::core -3 CLOSED}}
set cr [errname {tacky::core::stream close $h}]
pump 50
check "and a close is CLOSED or nothing to do: no second CLOSED event" {$cr in {CLOSED OK} && [llength [lsearch -all [kinds $h] closed]] == $nclosed}
check "info and stats still answer" {[dict get [tacky::core::stream info $h] transport] eq "tcp" && [dict exists [tacky::core::stream stats $h] bytes_in]}
tacky::core::stream destroy $h

puts "-- close"
lassign [plain_stream q] h n
set before [string length $::srv_in($n)]
tacky::core::stream close $h
check "a polite close writes the footer" {[wait_for [format {[string first </stream:stream> [string range $::srv_in(%d) %d end]] >= 0} $n $before]]}
srv_send $n "</stream:stream>"
check "and CLOSED follows the server's" {[wait_kind $h closed] ne ""}
tacky::core::stream destroy $h
lassign [plain_stream r] h n
tacky::core::stream close $h 0
check "close 0 cuts at once: CLOSED without the server's footer" {[wait_kind $h closed] ne "" && [wait_for "\[info exists ::srv_eof($n)\]"]}
check "and wrote no footer" {[string first </stream:stream> $::srv_in($n)] < 0}
tacky::core::stream destroy $h

puts "-- finish: a polite close let finish before the destroy"
set h [tacky::core::stream new -command {on_ev f0}]
check "finish on a handle never connected answers 1 at once" {[tacky::core::stream finish $h 500] == 1}
check "finish wants a count of milliseconds" {[errname {tacky::core::stream finish $h -1}] eq "ARG" && [errname {tacky::core::stream finish $h soon}] eq "ARG" && [string match {wrong # args*} [errmsg {tacky::core::stream finish $h}]]}
tacky::core::stream destroy $h
lassign [plain_stream f1] h n
set t0 [clock milliseconds]
set r [tacky::core::stream finish $h 2000]
check "finish on an open stream nobody closed answers 1 at once and leaves it open" {$r == 1 && [clock milliseconds] - $t0 < 200 && [errname {tacky::core::stream send $h {tag presence ns jabber:client}}] eq "OK"}
tacky::core::stream close $h 0
check "and on one cut by close 0, 1 at once" {[tacky::core::stream finish $h 2000] == 1}
tacky::core::stream destroy $h
# The server never answers the footer; the host lets go right behind its
# close, with no turn of the loop in between, as a quitting host does.
lassign [plain_stream f2] h n
set before [string length $::srv_in($n)]
for {set i 0} {$i < 200} {incr i} {
    tacky::core::stream send $h [list tag message ns jabber:client attrs [list id f$i] children [list [list tag body body [string repeat y 200]]]]
}
tacky::core::stream close $h
set t0 [clock milliseconds]
set r [tacky::core::stream finish $h 1500]
set took [expr {[clock milliseconds] - $t0}]
tacky::core::stream destroy $h
check "finish right behind a polite close waits for the server's footer until shortly before its bound (1500 ms less 100), not the core's 2 s grace, and answers 1 ($took ms)" {$r == 1 && $took >= 1300 && $took < 1500}
check "and everything sent before the close and the footer reached the server, in order, before the destroy cut it" {[wait_for [format {[info exists ::srv_eof(%d)]} $n]] && [string first "id='f199'" $::srv_in($n)] > 0 && [string match "*</stream:stream>" $::srv_in($n)] && [string first "id='f199'" $::srv_in($n)] < [string first </stream:stream> $::srv_in($n)]}
# The server's footer already on its way: finish ends as soon as it is
# read, so the server has read ours before the connection goes.
lassign [plain_stream f4] h n
tacky::core::stream send $h {tag presence ns jabber:client}
tacky::core::stream close $h
srv_send $n "<presence xmlns='jabber:client' from='x@example.test'/></stream:stream>"
set t0 [clock milliseconds]
set r [tacky::core::stream finish $h 1500]
set took [expr {[clock milliseconds] - $t0}]
tacky::core::stream destroy $h
check "finish ends at the server's footer, well inside its bound ($took ms)" {$r == 1 && $took < 500}
check "and the server read our footer and then the end" {[wait_for [format {[info exists ::srv_eof(%d)]} $n]] && [string match "*</stream:stream>" $::srv_in($n)]}
# The server's footer read by the core's thread before the host's close
# reaches it (the host has not polled it yet: `after` without the event
# loop): the close's wait starts from what was read, not the grace. The
# case above met this only when the machine was busy, and then waited out
# its bound (1401 ms).
lassign [plain_stream f4b] h n
srv_send $n "<presence xmlns='jabber:client' from='x@example.test'/></stream:stream>"
after 200
tacky::core::stream close $h
set t0 [clock milliseconds]
set r [tacky::core::stream finish $h 1500]
set took [expr {[clock milliseconds] - $t0}]
tacky::core::stream destroy $h
check "finish after the server's footer was read before the close ends at once, well inside its bound ($took ms)" {$r == 1 && $took < 500}
check "and the server read our footer and then the end" {[wait_for [format {[info exists ::srv_eof(%d)]} $n]] && [string match "*</stream:stream>" $::srv_in($n)]}
# A server that reads nothing more: the outbox stays full, the footer
# cannot go, and finish gives up at its bound.
lassign [plain_stream f3] h n
fileevent $::srv_chan($n) readable {}
set big [list tag message ns jabber:client attrs {} children [list [list tag body body [string repeat z 500000]]]]
for {set i 0} {$i < 14} {incr i} {
    if {[errname {tacky::core::stream send $h $big}] ne "OK"} break
    pump 30
    if {[dict get [tacky::core::stream stats $h] queued_out] >= 2000000} break
}
set backlog [dict get [tacky::core::stream stats $h] queued_out]
tacky::core::stream close $h
set t0 [clock milliseconds]
set r [tacky::core::stream finish $h 300]
set took [expr {[clock milliseconds] - $t0}]
tacky::core::stream destroy $h
check "with a server that reads nothing, finish answers 0 at its bound and no later (backlog $backlog bytes, $took ms)" {$backlog > 0 && $r == 0 && $took >= 250 && $took < 1000}
close $::srv_chan($n)

puts "-- a server that stops reading"
lassign [plain_stream o] h n
fileevent $::srv_chan($n) readable {}
set big [list tag message ns jabber:client attrs {} children [list [list tag body body [string repeat x 1000000]]]]
set refusal OK
for {set i 0} {$i < 256} {incr i} {
    set refusal [errname {tacky::core::stream send $h $big}]
    if {$refusal ne "OK"} break
}
check "sends past the 8 MiB outbox are refused CLOSED, within a bounded count" {$refusal eq "CLOSED" && $i < 256}
set cl [wait_kind $h closed]
check "and the stream ends: closed io, the server not reading" {$cl ne "" && [dict get $cl reason] eq "io" && [string match "*not reading*" [dict get $cl text]]}
tacky::core::stream destroy $h
close $::srv_chan($n)

puts "-- refusals of the network"
set dead [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set deadport [lindex [fconfigure $dead -sockname] 2]
close $dead
set h [tacky::core::stream new -command {on_ev d}]
tacky::core::stream connect $h [dict replace $plain port $deadport]
set cl [wait_kind $h closed]
check "a port nobody listens on is CLOSED refused (or io), no OPEN" {[dict get $cl reason] in {refused io} && [lsearch [kinds $h] open] < 0}
tacky::core::stream destroy $h

puts "-- destroy while events are queued"
lassign [plain_stream s] h n
set ::hook [list apply {{target h kind data} {
    if {$h eq $target && $kind eq "element"} { incr ::destroyed_in_cb; tacky::core::stream destroy $h }
}} $h]
set ::destroyed_in_cb 0
set mark [llength $::evs]
set burst ""
for {set i 0} {$i < 50} {incr i} { append burst "<message id='q$i'/>" }
srv_send $n $burst
wait_for {$::destroyed_in_cb > 0}
pump 200
unset ::hook
check "destroying a handle in its own callback stops its delivery at once" {$::destroyed_in_cb == 1 && [llength [lsearch -all -index 0 [evs_of $h $mark] element]] == 1}
check "and the handle is gone" {[errname {tacky::core::stream stats $h}] eq "BAD_HANDLE"}
lassign [plain_stream u] h n
set burst ""
for {set i 0} {$i < 50} {incr i} { append burst "<message id='w$i'/>" }
srv_send $n $burst
# The wake has come or is coming; destroy before the loop delivers it.
after 50
set mark [llength $::evs]
tacky::core::stream destroy $h
pump 200
check "destroying one with a wake in flight delivers nothing more" {[llength [evs_of $h $mark]] == 0}

puts "-- the interpreter goes, its streams with it"
set kid [interp create]
$kid eval [list lappend auto_path $extdir]
$kid eval {package require tacky::core}
interp alias $kid ::report {} on_ev kid
$kid eval [list set plain $plain]
set before $::nconn
$kid eval {
    set a [tacky::core::stream new -command report]
    set b [tacky::core::stream new -command report]
    tacky::core::stream connect $b $plain
}
# The kid's handles are named from its own table (tackystream1 again), so
# its events are told by their tag.
set mark [llength $::evs]
check "the kid's stream is accepted and opened" {[wait_for {$::nconn > $before}] && [wait_for {[lsearch -exact [lmap e [lrange $::evs $mark end] {if {[lindex $e 0] ne "kid"} continue; lindex $e 2}] open] >= 0}]}
set nk $::nconn
srv_send $nk "<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
interp delete $kid
pump 200
check "deleting an interpreter with live streams (one connected) deletes it" {![interp exists $kid]}
check "the peer sees the connection go" {[wait_for "\[info exists ::srv_eof($nk)\]"]}
check "and this interpreter's streams are unaffected" {[set h [tacky::core::stream new -command {on_ev z}]] ne "" && [dict get [tacky::core::stream stats $h] bytes_in] == 0}
tacky::core::stream destroy $h

# =============================================================================
# Over the relay (tacky-core/examples/stream_relay.rs, whose header
# has its command line): TLS, the WebSocket framing, and what only a TLS
# connection has. Each relay listens on its own port and ends with its stdin.
if {$relay eq ""} {
    puts "-- skip: no relay given, the TLS cases are not run"
} else {
    set tmp [file tempdir]
    # Start a relay: {chan port}.
    proc relay_start {args} {
        set chan [open |[list $::relay {*}$args] r+]
        gets $chan line
        regexp {^port (\d+)$} $line -> p
        return [list $chan $p]
    }
    proc read_file {path} { set f [open $path]; set t [read $f]; close $f; return $t }
    # A stream connected with CONFIG, to OPEN (or CLOSED): {h link}.
    proc relay_stream {tag config} {
        set h [tacky::core::stream new -command [list on_ev $tag]]
        tacky::core::stream connect $h $config
        wait_for [format {[lsearch [kinds %s] open] >= 0 || [lsearch [kinds %s] closed] >= 0} $h $h]
        return [list $h [wait_kind $h open 0 1]]
    }
    proc open_header {h} {
        tacky::core::stream open $h {to localhost version 1.0 xmlns jabber:client}
        return [wait_kind $h header]
    }
    proc hexof {bytes} { binary encode hex $bytes }

    puts "-- direct TLS over the relay"
    set pem [file join $tmp direct.pem]
    lassign [relay_start --mode direct --echo --cert $pem] rd rport
    set ca [read_file $pem]
    set direct [list domain localhost endpoint tcp host 127.0.0.1 port $rport direct_tls 1 ca_pem $ca]
    lassign [relay_stream t1 $direct] h link
    check "OPEN: TLS 1.3 from the first byte, a cipher, verified" {[dict get $link encrypted] && [dict get $link direct_tls] && [dict get $link tls_version] eq "TLSv1.3" && [dict get $link cipher] ne "" && ![dict get $link exception] && ![dict get $link pinned] && ![dict get $link opened]}
    set leaf [dict get $link certificate]
    check "the link carries the leaf's facts: no reason, its fingerprint and names" {[dict get $leaf reason] eq "" && [regexp {^([0-9A-F]{2}:){31}[0-9A-F]{2}$} [dict get $leaf sha256]] && [dict get $leaf not_before] < [dict get $leaf not_after]}
    check "info is the link" {[tacky::core::stream info $h] eq $link}
    set sh [open_header $h]
    check "the relay's header: id r1, from localhost" {[dict get $sh attrs id] eq "r1" && [dict get $sh attrs from] eq "localhost"}
    check "and its features" {[dict get [wait_kind $h element] tag] eq "features"}
    set ex [tacky::core::stream binding $h exporter]
    set ep [tacky::core::stream binding $h end-point]
    check "the exporter and end-point bindings are 32 bytes each" {[string length $ex] == 32 && [string length $ep] == 32}
    check "TLS 1.3 has no TLS 1.2 exporter: UNAVAILABLE" {[errname {tacky::core::stream binding $h tls12-exporter}] eq "UNAVAILABLE"}
    check "no event carried them" {[string first [hexof $ex] $::evs] < 0 && [string first [hexof $ep] $::evs] < 0}
    tacky::core::stream send $h {tag binding ns https://ns.another.im/relay/0}
    set b [wait_kind $h element 1]
    check "and they are the bytes the server sees" {[dict get $b attrs exporter] eq [hexof $ex] && [dict get $b attrs end-point] eq [hexof $ep]}
    set msg {tag message ns jabber:client body {} tail {} attrs {to a@b id m1} children {{tag body ns jabber:client body {hé \U0001F600} tail {} attrs {} children {}}}}
    set msg [subst -nocommands -novariables $msg]
    tacky::core::stream send $h $msg
    check "an element echoed through TLS comes back the same node" {[node_canon [wait_kind $h element 2]] eq [node_canon $msg]}
    tacky::core::stream send $h {tag burst ns https://ns.another.im/relay/0 attrs {n 300}}
    wait_for [format {[llength [lsearch -all -index 0 [evs_of %s] element]] >= 303} $h]
    set ids [lmap e [lrange [lmap e [evs_of $h] {if {[lindex $e 0] ne "element"} continue; set e}] 3 end] {dict get [lindex $e 1] attrs id}]
    check "a burst of 300 in one write arrives whole, in order" {[llength $ids] == 300 && [lindex $ids 0] eq "b0" && [lindex $ids end] eq "b299"}
    # The restart is made from inside the callback that delivers the element
    # asking for it, before the next poll -- as the Tcl session makes it on
    # <success/> -- since the server's next header may sit right behind it.
    set ::hook [list apply {{target h kind data} {
        if {$h eq $target && $kind eq "element" && [dict get $data tag] eq "restarted"} {
            tacky::core::stream open $h {to localhost version 1.0 xmlns jabber:client}
        }
    }} $h]
    tacky::core::stream send $h {tag restart ns https://ns.another.im/relay/0}
    check "<restart/>: <restarted/> comes first" {[dict get [wait_kind $h element 303] tag] eq "restarted"}
    check "and a restart from its callback reads the header behind it as the new stream's" {[dict get [wait_kind $h header 1] attrs id] eq "r2" && [dict get [wait_kind $h element 304] tag] eq "features"}
    unset ::hook
    set st [tacky::core::stream stats $h]
    check "stats counts the ciphertext" {[dict get $st bytes_in] > 0 && [dict get $st bytes_out] > 0}
    tacky::core::stream close $h
    set cl [wait_kind $h closed]
    check "a polite close ends in CLOSED eof, closed by the host" {$cl eq {reason eof text {closed by the host}} && [lindex [not_log [kinds $h]] end] eq "closed"}
    set after [catch {tacky::core::stream binding $h exporter} late]
    check "after CLOSED a binding is CLOSED, or still the same bytes, never other ones" {($after && [lindex $::errorCode 3] eq "CLOSED") || (!$after && $late eq $ex)}
    tacky::core::stream destroy $h

    lassign [relay_stream t2 $direct] h link
    open_header $h
    tacky::core::stream send $h {tag drop ns https://ns.another.im/relay/0}
    check "<drop/>: the server's EOF is CLOSED eof (or io)" {[dict get [wait_kind $h closed] reason] in {eof io}}
    tacky::core::stream destroy $h
    lassign [relay_stream t3 $direct] h link
    open_header $h
    # The features behind the header, which may come in a read of their own:
    # counted late, they would be the element that must not arrive.
    wait_kind $h element
    set seen [llength [lsearch -all -index 0 [evs_of $h] element]]
    tacky::core::stream send $h {tag bottomless ns https://ns.another.im/relay/0}
    # Since the reader skips an over-cap stanza to its foot (189faf37's
    # series): 200 levels that never close are counted, not built, and the
    # stream waits for the foot, held to the skip ceiling (16 MiB, CLOSED
    # oversize; tacky-core tests/stream_bounds.rs).
    check "200 levels that never close are counted, not built: nothing arrives and the connection is not ended, nor the process" {[wait_kind $h closed 0 500] eq "" && [wait_kind $h element $seen 1] eq ""}
    tacky::core::stream destroy $h
    lassign [relay_stream t4 $direct] h link
    open_header $h
    tacky::core::stream send $h {tag garbage ns https://ns.another.im/relay/0}
    check "bytes that are not XML are CLOSED io" {[dict get [wait_kind $h closed] reason] eq "io"}
    tacky::core::stream destroy $h

    puts "-- certificates over the relay"
    set refused [dict remove $direct ca_pem]
    lassign [relay_stream c1 $refused] h link
    set cert [wait_kind $h cert]
    set cl [wait_kind $h closed]
    check "a certificate nothing trusts: CERT, then CLOSED cert, no OPEN" {$link eq "" && [dict get $cl reason] eq "cert" && [lsearch [kinds $h] cert] < [lsearch [kinds $h] closed]}
    check "the report: every key, the host, a reason word, the fingerprint" {[lsort [dict keys $cert]] eq [lsort {host reason detail sha256 subject issuer not_before not_after}] && [dict get $cert host] eq "localhost" && [dict get $cert reason] in {self_signed unknown_issuer} && [dict get $cert sha256] eq [dict get $leaf sha256] && [dict get $cert detail] ne ""}
    tacky::core::stream destroy $h
    lassign [relay_stream c2 [dict replace $refused overrides [list [list host localhost sha256 [dict get $cert sha256]]]]] h link
    check "a pin of that certificate opens, pinned, not an exception" {$link ne "" && [dict get $link pinned] && ![dict get $link exception] && [dict get $link encrypted]}
    tacky::core::stream destroy $h
    lassign [relay_stream c3 [dict replace $refused overrides [list [list host localhost sha256_hex [string tolower [string map {: ""} [dict get $cert sha256]]]]]]] h link
    check "sha256_hex, in either spelling, pins too" {$link ne "" && [dict get $link pinned]}
    tacky::core::stream destroy $h
    lassign [relay_stream c4 [dict replace $refused overrides [list [list host localhost sha256 [string repeat 00 32]]]]] h link
    check "a pin of another certificate does not" {$link eq "" && [dict get [wait_kind $h closed] reason] eq "cert"}
    tacky::core::stream destroy $h
    lassign [relay_stream c5 [dict replace $refused overrides [list [list host localhost ignore_until [expr {[clock seconds] + 3600}] ignore_sha256 [dict get $cert sha256]]]]] h link
    check "an exception for that certificate opens, and says so" {$link ne "" && [dict get $link exception] && ![dict get $link pinned]}
    tacky::core::stream destroy $h
    lassign [relay_stream c5b [dict replace $refused overrides [list [list host localhost ignore_until [expr {[clock seconds] + 3600}] ignore_sha256 [string repeat 00 32]]]]] h link
    check "an exception for another certificate does not, and the refusal is reported" {$link eq "" && [dict get [wait_kind $h cert] sha256] eq [dict get $cert sha256]}
    tacky::core::stream destroy $h
    lassign [relay_stream c5c [dict replace $refused overrides [list [list host localhost ignore_until [expr {[clock seconds] + 3600}]]]]] h link
    check "nor one bound to no certificate" {$link eq "" && [dict get [wait_kind $h closed] reason] eq "cert"}
    tacky::core::stream destroy $h
    lassign [relay_stream c6 [dict replace $refused overrides [list [list host localhost ignore_until [expr {[clock seconds] - 1}] ignore_sha256 [dict get $cert sha256]]]]] h link
    check "an exception that has ended does not" {$link eq "" && [dict get [wait_kind $h cert] reason] in {self_signed unknown_issuer}}
    tacky::core::stream destroy $h
    lassign [relay_stream c7 [dict replace $refused overrides [list [list host elsewhere.test ignore_until [expr {[clock seconds] + 3600}] ignore_sha256 [dict get $cert sha256]]]]] h link
    check "an override for another host is no override here" {$link eq ""}
    tacky::core::stream destroy $h
    set pem2 [file join $tmp expired.pem]
    lassign [relay_start --mode direct --echo --cert $pem2 --expired] rx xport
    lassign [relay_stream c8 [list domain localhost endpoint tcp host 127.0.0.1 port $xport direct_tls 1 ca_pem [read_file $pem2]]] h link
    set cert [wait_kind $h cert]
    check "an expired certificate is reported expired, with its end" {$link eq "" && [dict get $cert reason] eq "expired" && [dict get $cert not_after] > 0 && [dict get $cert not_after] < [clock seconds]}
    tacky::core::stream destroy $h
    close $rx
    close $rd

    puts "-- STARTTLS over the relay"
    set pem3 [file join $tmp starttls.pem]
    lassign [relay_start --mode starttls --echo --cert $pem3] rs sport
    set st [list domain localhost endpoint tcp host 127.0.0.1 port $sport ca_pem [read_file $pem3]]
    lassign [relay_stream s1 $st] h link
    check "tls required over STARTTLS: OPEN after the preamble, encrypted, not direct" {$link ne "" && [dict get $link encrypted] && ![dict get $link direct_tls] && ![dict get $link opened] && [dict get $link tls_version] eq "TLSv1.3"}
    set tr [lmap e [evs_of $h] {if {[lindex $e 0] ne "trace"} continue; lindex $e 1}]
    check "the preamble is TRACE, both ways, {dir text}" {[llength $tr] >= 2 && [lsort -unique [lmap t $tr {dict get $t dir}]] eq {in out} && [string match *starttls* [join [lmap t $tr {dict get $t text}]]]}
    check "and every LOG is {level text}, a level word" {[llength [lmap e [evs_of $h] {if {[lindex $e 0] ne "log" || ([dict keys [lindex $e 1]] eq {level text} && [dict get [lindex $e 1] level] in {error warn info debug})} continue; set e}]] == 0}
    check "the client's first header is the secured stream's" {[dict get [open_header $h] attrs id] eq "r1"}
    tacky::core::stream destroy $h
    close $rs

    puts "-- TLS prefer over a server without STARTTLS"
    lassign [relay_start --mode plain --echo] rp pport
    lassign [relay_stream o1 [list domain localhost endpoint tcp host 127.0.0.1 port $pport tls prefer]] h link
    check "OPEN says opened: the core spoke the header in the clear" {$link ne "" && [dict get $link opened] && ![dict get $link encrypted]}
    check "and the server's HEADER and features follow, without an open" {[dict get [wait_kind $h header] attrs id] ne "" && [dict get [wait_kind $h element] tag] eq "features"}
    tacky::core::stream destroy $h
    lassign [relay_stream o2 [list domain localhost endpoint tcp host 127.0.0.1 port $pport]] h link
    check "tls required over the same server is no stream" {$link eq "" && [wait_kind $h closed] ne ""}
    tacky::core::stream destroy $h
    close $rp

    puts "-- WebSocket over the relay"
    lassign [relay_start --mode ws --echo] rw wport
    lassign [relay_stream w1 [list domain localhost endpoint websocket url ws://127.0.0.1:$wport/ tls none]] h link
    check "a ws:// link: transport websocket" {$link ne "" && [dict get $link transport] eq "websocket" && ![dict get $link encrypted]}
    set sh [open_header $h]
    check "the header is RFC 7395's <open/>" {[dict get $sh tag] eq "open" && [dict get $sh attrs id] eq "r1"}
    tacky::core::stream send $h {tag message ns jabber:client attrs {id ws1}}
    check "an element is a frame each way" {[dict get [wait_kind $h element 1] attrs id] eq "ws1"}
    tacky::core::stream send $h {tag footer ns https://ns.another.im/relay/0}
    set ft [wait_kind $h footer]
    check "the server's <close/> is FOOTER with its node" {$ft ne "" && [dict get $ft tag] eq "close" && [dict get $ft ns] eq "urn:ietf:params:xml:ns:xmpp-framing"}
    tacky::core::stream close $h
    check "then the host's close is CLOSED" {[wait_kind $h closed] ne ""}
    tacky::core::stream destroy $h
    close $rw
    set pem4 [file join $tmp wss.pem]
    lassign [relay_start --mode wss --echo --cert $pem4] rw wport
    lassign [relay_stream w2 [list domain localhost endpoint websocket url wss://localhost:$wport/ ca_pem [read_file $pem4]]] h link
    check "a wss:// link: websocket under TLS" {$link ne "" && [dict get $link transport] eq "websocket" && [dict get $link encrypted]}
    check "and the binding is there" {[string length [tacky::core::stream binding $h exporter]] == 32}
    tacky::core::stream destroy $h
    close $rw

    puts "-- TLS 1.2 over the relay"
    set pem5 [file join $tmp tls12.pem]
    lassign [relay_start --mode direct --echo --tls12 --cert $pem5] r12 port12
    lassign [relay_stream v1 [list domain localhost endpoint tcp host 127.0.0.1 port $port12 direct_tls 1 ca_pem [read_file $pem5]]] h link
    check "a TLS 1.2 link says so" {$link ne "" && [dict get $link tls_version] eq "TLSv1.2"}
    open_header $h
    wait_kind $h element
    check "it has no RFC 9266 exporter" {[errname {tacky::core::stream binding $h exporter}] eq "UNAVAILABLE"}
    set e12 [tacky::core::stream binding $h tls12-exporter]
    tacky::core::stream send $h {tag binding ns https://ns.another.im/relay/0}
    check "the TLS 1.2 exporter (extended master secret) is the server's" {[string length $e12] == 32 && [dict get [wait_kind $h element 1] attrs tls12-exporter] eq [hexof $e12]}
    tacky::core::stream destroy $h
    close $r12
    file delete -force $tmp
}

puts "-- an interpreter that cannot take the ensemble"
# The init makes ::tacky::core::stream an ensemble with `namespace`: an
# interpreter that has no such command (one a host stripped down) refuses
# the load with that error rather than half-providing the package.
set bare [interp create]
$bare eval {rename namespace {}}
set rc [catch {$bare eval [list load [file join $extdir tackycore[info sharedlibextension]] Tackycore]} msg]
check "the load fails with the error of the missing namespace command, and no package is provided" \
    {$rc == 1 && [string match {*"::namespace"*} $msg] && [$bare eval {package provide tacky::core}] eq ""}
interp delete $bare

close $srv
puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
