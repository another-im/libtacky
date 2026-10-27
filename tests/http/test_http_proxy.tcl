# The spec's proxy: a transfer's dial goes through a SOCKS5 proxy, the
# host named to it rather than looked up here, and a proxy that cannot get
# there fails the transfer instead of a dial around it. The proxy is played
# here on the event loop in front of the loopback server.

source [file join [file dirname [info script]] helpers.tcl]

# A SOCKS5 proxy taking no login that connects each request to 127.0.0.1 on
# the port asked for and copies both ways; with REPLY other than 0 it
# answers that code instead. ::asked collects the "host:port" it was
# asked for. -> its port.
proc socks_start {{reply 0}} {
    set ::asked {}
    set ::socks [socket -server [list socks_accept $reply] -myaddr 127.0.0.1 0]
    lindex [fconfigure $::socks -sockname] 2
}
proc socks_stop {} {
    if {[info exists ::socks]} { catch {close $::socks}; unset ::socks }
}
# The handshake is read blocking: the connect it answers runs on the
# library's own thread, so nothing here waits on this loop.
proc socks_accept {reply chan addr port} {
    fconfigure $chan -translation binary -blocking 1 -buffering none
    set greet [read $chan 2]
    binary scan $greet cucu ver n
    read $chan $n
    puts -nonewline $chan [binary format cucu 5 0]
    binary scan [read $chan 4] cucucucu ver cmd rsv atyp
    switch -- $atyp {
        1 { binary scan [read $chan 4] cucucucu a b c d; set host $a.$b.$c.$d }
        3 { binary scan [read $chan 1] cu len; set host [read $chan $len] }
        default { close $chan; return }
    }
    binary scan [read $chan 2] Su target
    lappend ::asked $host:$target
    if {$reply != 0} {
        puts -nonewline $chan [binary format cucucucu 5 $reply 0 1][binary format cucucucuS 0 0 0 0 0]
        close $chan
        return
    }
    set up [socket 127.0.0.1 $target]
    fconfigure $up -translation binary -buffering none
    puts -nonewline $chan [binary format cucucucu 5 0 0 1][binary format cucucucuS 127 0 0 1 0]
    fconfigure $chan -blocking 0
    fconfigure $up -blocking 0
    fcopy $chan $up -command [list socks_done $chan $up]
    fcopy $up $chan -command [list socks_done $up $chan]
}
proc socks_done {from to args} {
    catch {close $from}
    catch {close $to}
}

test http-proxy-get-goes-through-it-by-name {a GET through the proxy: the host named to it, the answer what the server sent} -setup {
    reset_events
    set pport [socks_start]
    set h [::tacky::http::open -command record]
} -body {
    ::tacky::http::start $h [list id p1 method GET url http://localhost:[loopback_port]/bytes/30 \
        proxy [list host 127.0.0.1 port $pport]]
    set d [wait_done p1]
    list [dict get $d status] [dict get $d body] $::asked
} -cleanup {
    ::tacky::http::close $h
    socks_stop
} -result [list 200 [pattern_bytes 30] [list localhost:[loopback_port]]]

test http-proxy-refusal-fails-the-transfer {a proxy that cannot reach the host fails the transfer in its words, with nothing dialled around it} -setup {
    reset_events
    set pport [socks_start 4]
    set h [::tacky::http::open -command record]
} -body {
    ::tacky::http::start $h [list id p2 method GET url http://localhost:[loopback_port]/bytes/30 \
        proxy [list host 127.0.0.1 port $pport]]
    set d [wait_done p2]
    list [dict get $d status] [string match "*socks5 127.0.0.1:$pport*cannot reach that host*" [dict get $d error]] $::asked
} -cleanup {
    ::tacky::http::close $h
    socks_stop
} -result [list 0 1 [list localhost:[loopback_port]]]

test http-proxy-a-dead-proxy-is-no-direct-dial {a proxy nobody listens on fails the dial; the server is not reached} -setup {
    reset_events
    set pport [socks_start]
    socks_stop
    set h [::tacky::http::open -command record]
} -body {
    ::tacky::http::start $h [list id p3 method GET url http://localhost:[loopback_port]/bytes/30 \
        proxy [list host 127.0.0.1 port $pport]]
    set d [wait_done p3]
    list [dict get $d status] [string match "cannot connect to *socks5 127.0.0.1:$pport*" [dict get $d error]]
} -cleanup {
    ::tacky::http::close $h
} -result {0 1}

test http-proxy-verbs-take-it {the one-call verbs take -proxy} -setup {
    set pport [socks_start]
    unset -nocomplain ::verbDone
} -body {
    ::tacky::http::get http://localhost:[loopback_port]/bytes/5 \
        -proxy [list host 127.0.0.1 port $pport] -command {apply {{d} { set ::verbDone $d }}}
    until {[info exists ::verbDone]}
    list [dict get $::verbDone status] [dict get $::verbDone body] [llength $::asked]
} -cleanup {
    socks_stop
} -result [list 200 [pattern_bytes 5] 1]

test http-proxy-bad-proxy-is-the-dials-refusal {a proxy with no port is refused by the dial, in the transfer's done} -setup {
    reset_events
    set h [::tacky::http::open -command record]
} -body {
    ::tacky::http::start $h [list id p4 method GET url http://localhost:[loopback_port]/bytes/1 \
        proxy {host 127.0.0.1}]
    set d [wait_done p4]
    list [dict get $d status] [string match "*-proxy's port must be 1 to 65535*" [dict get $d error]]
} -cleanup {
    ::tacky::http::close $h
} -result {0 1}


# A public-only fetch (spec.tcl's `public`, an automatic sticker download):
# https only, never through a proxy, and the dial refuses this machine.
test http-public-only-https-direct-and-no-local-address {public 1: plain http, a proxy and an address of this machine each fail the transfer before any connect reaches the server} -setup {
    reset_events
    set pport [socks_start]
    set h [::tacky::http::open -command record]
} -body {
    ::tacky::http::start $h [list id q1 method GET url http://localhost:[loopback_port]/bytes/30 public 1]
    ::tacky::http::start $h [list id q2 method GET url https://localhost:[loopback_port]/bytes/30 public 1 \
        proxy [list host 127.0.0.1 port $pport]]
    ::tacky::http::start $h [list id q3 method GET url https://127.0.0.1:[loopback_port]/bytes/30 public 1]
    set out {}
    foreach id {q1 q2 q3} {
        set d [wait_done $id]
        lappend out [dict get $d status] [regsub {^cannot connect to [^:]+:\d+: } [dict get $d error] {}]
    }
    lappend out $::asked [catch {::tacky::http::start $h [list id q4 method GET url https://example.org/ public maybe]}]
} -cleanup {
    ::tacky::http::close $h
    socks_stop
} -result {0 {a public-only fetch is https only} 0 {a public-only fetch is not made through a proxy} 0 {127.0.0.1 has no public address} {} 1}

loopback_stop
