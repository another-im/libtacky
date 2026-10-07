# The TLS plug (connect.tcl): an https URL's socket goes through the
# handle's -tls command with -servername, -cafile and the dialled host's
# -pin and -ignore-until, and HTTP/1.1 is spoken over whatever it answers.
# A recording plug that answers the channel unchanged, against the plain
# loopback server, proves the library is pluggable and that the plug is
# the only place TLS enters; the default plug is tacky::core::net::tls's.

source [file join [file dirname [info script]] helpers.tcl]

set PORT [loopback_port]
set CA [spit [file join [temporaryDirectory] plug-ca.pem] "-----BEGIN CERTIFICATE-----\nAA==\n-----END CERTIFICATE-----\n"]

# The fake plug: records CHAN's kind and the options, answers CHAN.
proc recording_plug {chan args} {
    lappend ::plugCalls [list [expr {[catch {fconfigure $chan -peername}] ? "not a socket" : "socket"}] $args]
    return $chan
}
proc failing_plug {chan args} { error "no TLS in this plug" }
proc other_channel_plug {chan args} {
    lappend ::plugCalls $chan
    return $::otherChannel
}

set H [::tacky::http::open -command record -tls recording_plug]

test http-plug-default-is-core-tls {a handle without -tls uses tacky::core::net::tls::import} -body {
    set h [::tacky::http::open -command record]
    set plug $::tacky::http::Htls($h)
    ::tacky::http::close $h
    list $plug $::tacky::http::Htls($::H)
} -result {::tacky::core::net::tls::import recording_plug}

test http-plug-gets-the-socket-and-the-options {an https URL's socket goes to the plug with -servername, -cafile and the dialled host's override; HTTP/1.1 goes over what it answers} -setup {
    reset_events
    set ::plugCalls {}
} -body {
    ::tacky::http::start $::H [list id p1 method GET url https://127.0.0.1:$::PORT/headers ca_file $::CA \
        tls_overrides {{host other.test sha256 11:22} {host 127.0.0.1 sha256 AA:BB ignore_until 99}}]
    set d [wait_done p1]
    list [dict get $d status] [dict get $d url] \
        [string match "GET /headers HTTP/1.1\r\nHost: 127.0.0.1:$::PORT\r\nUser-Agent: tacky\r\nConnection: close\r\n\r\n" [dict get $d body]] \
        $::plugCalls [dict exists $d certificate]
} -result [list 200 https://127.0.0.1:$PORT/headers 1 [list [list socket [list -servername 127.0.0.1 -cafile $CA -pin AA:BB -ignore-until 99]]] 0]

test http-plug-each-hop-is-wrapped-for-its-host {a redirect to another https host is wrapped again, named and trusted for that host only} -setup {
    reset_events
    set ::plugCalls {}
} -body {
    set to https://localhost:$::PORT/headers
    ::tacky::http::start $::H [list id p2 method GET url https://127.0.0.1:$::PORT/redirect?to=$to \
        tls_overrides {{host LOCALHOST sha256 CC:DD}}]
    set d [wait_done p2]
    list [dict get $d status] [dict get $d url] [lmap call $::plugCalls { lindex $call 1 }]
} -result [list 200 https://localhost:$PORT/headers {{-servername 127.0.0.1} {-servername localhost -pin CC:DD}}]

test http-plug-never-for-plain-http {plain http to this machine wraps nothing} -setup {
    reset_events
    set ::plugCalls {}
} -body {
    ::tacky::http::start $::H [list id p3 method GET url [loopback_url /bytes/10]]
    set d [wait_done p3]
    list [dict get $d status] [dict get $d body] $::plugCalls
} -result {200 abcdefghij {}}

test http-plug-that-raises-ends-the-transfer {a plug's error is the transfer's, as "https: MESSAGE", with no certificate} -setup {
    reset_events
} -body {
    set h [::tacky::http::open -command record -tls failing_plug]
    ::tacky::http::start $h [list id p4 method GET url https://127.0.0.1:$::PORT/headers]
    set d [wait_done p4]
    ::tacky::http::close $h
    list [dict get $d status] [dict get $d error] [dict exists $d certificate]
} -result {0 {https: no TLS in this plug} 0}

test http-plug-may-answer-another-channel {the channel the plug answers is the one spoken over and closed} -setup {
    reset_events
    set ::plugCalls {}
} -body {
    # A plug that answers a channel of its own: here a second plain
    # connection to the same server, made blocking-free by the library.
    set ::otherChannel [socket 127.0.0.1 $::PORT]
    set h [::tacky::http::open -command record -tls other_channel_plug]
    ::tacky::http::start $h [list id p5 method GET url https://127.0.0.1:$::PORT/bytes/5]
    set d [wait_done p5]
    ::tacky::http::close $h
    list [dict get $d status] [dict get $d body] [llength $::plugCalls] \
        [expr {$::otherChannel in [chan names]}]
} -cleanup {
    # The dialled socket the plug did not keep is the plug's to close.
    foreach c $::plugCalls { catch {close $c} }
} -result {200 abcde 1 0}

::tacky::http::close $H
loopback_stop
file delete $CA
