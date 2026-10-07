# helpers.tcl - what the tests/http suites share: the event-loop waits, an
# event recorder for a handle, the child-process loopback server
# (loopback_server.tcl) and tacky-core's TLS test server, and the bytes
# both serve. Sourced by a suite from its own directory (tests/run.tcl runs
# each suite there).

package require tcltest
namespace import ::tcltest::*
package require tacky::http

set ::httpTests [file dirname [file normalize [info script]]]

# Pump the event loop until COND (an expr, in the caller) holds or MS pass;
# 1 when it held.
proc until {cond {ms 10000}} {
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

# A handle's events, recorded in ::events (a list of {handle event}, in
# arrival order), its dones also in ::done(ID).
proc record {handle events} {
    foreach event $events {
        lappend ::events [list $handle $event]
        if {[dict get $event type] eq "done"} { set ::done([dict get $event id]) $event }
    }
}
proc reset_events {} {
    set ::events {}
    array unset ::done
}
proc wait_done {id {ms 10000}} {
    until "\[info exists ::done($id)\]" $ms
    if {![info exists ::done($id)]} { return "" }
    return $::done($id)
}

# N bytes of a..z repeating: what /bytes/N and the TLS server's /bytes/N
# serve.
proc pattern_bytes {n} {
    set block [string repeat abcdefghijklmnopqrstuvwxyz [expr {$n / 26 + 1}]]
    string range $block 0 [expr {$n - 1}]
}

proc slurp {path} {
    set f [open $path rb]
    try { return [read $f] } finally { close $f }
}
proc spit {path bytes} {
    set f [open $path wb]
    try { puts -nonewline $f $bytes } finally { close $f }
    return $path
}

# The loopback server, started once per suite: its port.
proc loopback_port {} {
    if {![info exists ::loopback]} {
        set ::loopback [open |[list [info nameofexecutable] \
            [file join $::httpTests loopback_server.tcl]] r+]
        fconfigure $::loopback -buffering line
        regexp {^port (\d+)$} [gets $::loopback] -> ::loopbackPort
    }
    return $::loopbackPort
}
proc loopback_url {path} { return http://127.0.0.1:[loopback_port]$path }
proc loopback_stop {} {
    if {[info exists ::loopback]} { catch {close $::loopback}; unset ::loopback }
}

# tacky-core's TLS test server (tacky-core/examples/tls_test_server.rs,
# `make tls-test-server`), as tests/client/test_https.tcl finds it:
# TLS_TEST_SERVER, else the cargo target directories. Sets the constraint
# tlsServer; tls_url PATH and ::tlsCert (the PEM to trust) when it runs.
proc tls_server_start {} {
    set bin ""
    if {[info exists ::env(TLS_TEST_SERVER)] && [file executable $::env(TLS_TEST_SERVER)]} {
        set bin $::env(TLS_TEST_SERVER)
    } else {
        set root [file dirname [file dirname $::httpTests]]
        set targets {}
        if {[info exists ::env(CARGO_TARGET_DIR)]} { lappend targets $::env(CARGO_TARGET_DIR) }
        lappend targets [file join $root target] [file join $root _build linux target]
        foreach target $targets {
            foreach profile {debug release} {
                set b [file join $target $profile examples tls-test-server]
                if {$bin eq "" && [file executable $b]} { set bin $b }
            }
        }
    }
    set ::tlsCert [file join [temporaryDirectory] tls-[pid].pem]
    set core [expr {![catch {package require tacky::core}]
        && [info commands ::tacky::core::net::tls::import] ne ""}]
    testConstraint tlsServer 0
    if {!$core || $bin eq ""} return
    set ::tlsPipe [open |[list $bin --cert $::tlsCert] r+]
    fconfigure $::tlsPipe -buffering line
    if {[gets $::tlsPipe line] > 0 && [regexp {^port (\d+)$} $line -> ::tlsPort]} {
        testConstraint tlsServer 1
    }
}
proc tls_url {path} { return https://localhost:$::tlsPort$path }
proc tls_server_stop {} {
    if {[info exists ::tlsPipe]} { catch {close $::tlsPipe}; unset ::tlsPipe }
    file delete $::tlsCert
}
