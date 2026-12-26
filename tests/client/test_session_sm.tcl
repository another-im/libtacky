# XEP-0198 in the Tcl session (tacky/xmpp/session/sm.tcl), over
# mock_stream.tcl with the rig's scripted server: the host-released ack
# across sessions (R11), <r/> coalescing (R12), the window (R13), resume
# and replay with the races around the id (R14), and the checks on the h a
# server reports (R15). The Tcl ports of the Rust session's session.rs (until 2026-10-07)
# tests (sends_within_the_window_share_one_r, the_r_batch_th_send_asks_at_once,
# a_probe_covers_the_sends_before_it, a_queue_longer_than_the_sm_window...,
# a_connect_ready_stanza_ack_and_resume_sequence..., a_resume_nobody_answers...,
# a_refused_resume_then_a_foreign_bind_keeps_no_resume_id,
# a_resume_id_older_than_the_servers_max...) and runner.rs's
# (an_ack_above_the_send_count..., a_resume_claiming_more_than_was_sent...,
# a_resume_below_the_send_count_counts_the_resends_toward_the_bound).
package require tcltest
namespace import ::tcltest::*
package require tacky::sessionrig

proc ready {args} {
    set S [rig::new {*}$args]
    rig::connect
    rig::events
    rig::wire
    return $S
}
proc in {id} { rig::el "<message from='you@example.test/p' id='$id'><body>hi</body></message>" }
proc ev_h {evs} {
    set out {}
    foreach e $evs { if {[dict get $e type] eq "stanza"} { lappend out [dict get $e h] } }
    return $out
}
proc acked_ids {evs} {
    set out {}
    foreach e $evs {
        if {[dict get $e type] eq "acked"} {
            lappend out [lmap n [dict get $e stanzas] { dict get $n attrs id }]
        }
    }
    return $out
}
proc drop {} { mockstream::closed [rig::h] eof "gone"; rig::drain }

# -- R11: the host releases the ack ---------------------------------------------

test sm-r11-handled-alone-acks-nothing {an <r/> before the host made a stanza durable is answered with what is durable; handled alone moves nothing; durable sends the owed <a/>} -body {
    set S [ready]
    in in1
    set h [ev_h [rig::events]]
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    set w1 [rig::wire]
    tacky::xmpp::session::handled $S 1
    set w2 [rig::wire]
    tacky::xmpp::session::durable $S
    set w3 [rig::wire]
    list $h $w1 $w2 $w3 [rig::st durable_h]
} -result {1 {<a xmlns='urn:xmpp:sm:3' h='0'/>} {} {<a xmlns='urn:xmpp:sm:3' h='1'/>} 1}

test sm-r11-no-owed-ack-without-a-request {durable with no <r/> outstanding and nothing owed writes nothing} -body {
    set S [ready]
    in in1
    rig::events
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable $S
    rig::wire
} -result {}

test sm-r11-base-h-across-sessions {the host's h is one count across sessions: a fresh bind starts the stream's count over and the host's goes on; the <a/> carries the stream's own} -body {
    set S [ready]
    in a; in b
    set first [ev_h [rig::events]]
    tacky::xmpp::session::handled $S 2
    tacky::xmpp::session::durable $S
    # Closed: the id is gone, the next connect binds afresh.
    tacky::xmpp::session::close $S
    rig::events
    set ::rig::Server(sid) sid-2
    rig::connect
    rig::events
    rig::wire
    in c
    set second [ev_h [rig::events]]
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    set w1 [rig::wire]
    tacky::xmpp::session::handled $S 3
    tacky::xmpp::session::durable $S
    list $first $second $w1 [rig::wire]
} -result {{1 2} 3 {<a xmlns='urn:xmpp:sm:3' h='0'/>} {<a xmlns='urn:xmpp:sm:3' h='1'/>}}

test sm-r11-old-numbers-ack-nothing-new {a host still reporting the old session's stanzas durable does not have the new session acked for them} -body {
    set S [ready]
    in a; in b
    rig::events
    tacky::xmpp::session::close $S
    rig::events
    rig::connect
    rig::events; rig::wire
    in c
    rig::events
    # The host is behind: it says only the first two are durable.
    tacky::xmpp::session::handled $S 2
    tacky::xmpp::session::durable $S
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    rig::wire
} -result {<a xmlns='urn:xmpp:sm:3' h='0'/>}

test sm-r11-resume-offers-the-durable-count {a resume offers the h the host made durable, not what was received} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    in a; in b
    rig::events
    tacky::xmpp::session::handled $S 2
    tacky::xmpp::session::durable $S
    in c
    rig::events
    drop
    rig::advance 100
    rig::open
    rig::login
    regexp -inline {<resume[^>]*/>} [rig::wire]
} -result {{<resume xmlns='urn:xmpp:sm:3' h='2' previd='sid-1'/>}}

# A burst handled and never made durable (its commit failed and was rolled
# back) is redelivered after the resume; the first durable on the resumed
# stream acks only what was handled again (the audit of 2026-10-26 #6).
test sm-a-resume-goes-first-to-the-enabled-location {an <enabled location/> is where the resume dials first, STARTTLS kept and the domain unchanged; a resume there keeps it; a dial there that fails before Ready is followed at once by one to the usual endpoint, the id still offered; an unusable location is ignored (XEP-0198 §3, PA2 L6)} -body {
    set S [rig::new -autoreconnect 1 -backoff {100} -host ""]
    set ::rig::Server(location) node2.example.test:5299
    rig::connect
    rig::events
    set where {apply {{} {
        set c [mockstream::config [rig::h]]
        list [dict getdef $c host srv] [dict getdef $c port -] [dict get $c domain]
    }}}
    drop
    rig::advance 100
    set out [list [{*}$where]]
    rig::open
    rig::login
    lappend out [string match *<resume* [rig::wire]] [rig::st ready]
    rig::events
    drop
    rig::advance 100
    lappend out [{*}$where]
    # The location refuses the connection: at once to the usual endpoint.
    mockstream::closed [rig::h] refused "connection refused"
    rig::drain
    lappend out [{*}$where] [rig::st resumable]
    rig::open
    rig::login
    lappend out [string match *<resume* [rig::wire]]
    # A location that is no host is not followed.
    set S [rig::new -autoreconnect 1 -backoff {100} -host ""]
    set ::rig::Server(location) "not a host!"
    rig::connect
    drop
    rig::advance 100
    lappend out [{*}$where]
} -result {{node2.example.test 5299 example.test} 1 1 {node2.example.test 5299 example.test} {srv - example.test} 1 1 {srv - example.test}}

test sm-the-enabled-location-is-dialled-on-the-public-internet-only {the resume dial to an <enabled location/> goes with public_only (the core dials none of its private or loopback addresses), the usual endpoint after it without (audit 2026-12-07 B6)} -body {
    set S [rig::new -autoreconnect 1 -backoff {100} -host ""]
    set ::rig::Server(location) 10.0.0.2:5222
    rig::connect
    set out [list [dict getdef [mockstream::config [rig::h]] public_only 0]]
    rig::events
    drop
    rig::advance 100
    lappend out [dict get [mockstream::config [rig::h]] host] [dict getdef [mockstream::config [rig::h]] public_only 0]
    mockstream::closed [rig::h] resolve "10.0.0.2 has no public address"
    rig::drain
    lappend out [dict getdef [mockstream::config [rig::h]] host srv] [dict getdef [mockstream::config [rig::h]] public_only 0]
} -result {0 10.0.0.2 1 srv 0}

test sm-the-enabled-location-gives-way-to-a-named-host-or-proxy {an account that names its host, or a proxy, resumes where it always dials, not at the <enabled location/>; and a certificate refused at the location asks nothing of the host, the usual endpoint following at once (RV26 L2)} -body {
    set where {apply {{} {
        set c [mockstream::config [rig::h]]
        list [dict getdef $c host srv] [dict getdef $c port -]
    }}}
    set out {}
    foreach opts {{} {-proxy socks5://127.0.0.1:9050}} {
        set S [rig::new -autoreconnect 1 -backoff {100} {*}$opts]
        set ::rig::Server(location) node2.example.test:5299
        rig::connect
        rig::events
        drop
        rig::advance 100
        lappend out [{*}$where]
    }
    set S [rig::new -autoreconnect 1 -backoff {100} -host ""]
    set ::rig::Server(location) node2.example.test:5299
    rig::connect
    rig::events
    drop
    rig::advance 100
    lappend out [lindex [{*}$where] 0]
    mockstream::cert [rig::h] {host node2.example.test reason untrusted sha256 ab}
    mockstream::closed [rig::h] tls "certificate refused"
    set types [rig::types]
    lappend out [expr {"certificate_untrusted" in $types}] [lindex [{*}$where] 0] [rig::st resumable]
} -result {{127.0.0.1 1} {127.0.0.1 1} node2.example.test 0 srv 1}

test sm-r11-a-resume-forgets-what-was-handled-and-not-durable {handled 3 with 1 durable, then a resume: the server sends 2 and 3 again; once 2 is handled and durable the <a/> says 2, not 3} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    in a; in b; in c
    rig::events
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable $S
    tacky::xmpp::session::handled $S 3
    drop
    rig::advance 100
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    set offer [regexp -inline {<resume[^>]*/>} [rig::wire]]
    rig::events
    in b
    set h [ev_h [rig::events]]
    tacky::xmpp::session::handled $S $h
    tacky::xmpp::session::durable $S
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    list $offer $h [rig::st durable_h] [rig::wire]
} -result {{{<resume xmlns='urn:xmpp:sm:3' h='1' previd='sid-1'/>}} 2 2 {<a xmlns='urn:xmpp:sm:3' h='2'/>}}

test sm-r11-handled-ignores-going-back {a handled count below the last one is ignored, in 32-bit arithmetic} -body {
    set S [ready]
    in a; in b; in c
    rig::events
    tacky::xmpp::session::handled $S 3
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable $S
    rig::st durable_h
} -result 3

test sm-r11-durable-all {durable_all releases every session} -body {
    set S [ready]
    in a
    rig::events
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable_all
    rig::st durable_h
} -result 1

# -- R12: <r/> coalescing ----------------------------------------------------------

test sm-r12-sends-within-the-window-share-one-r {three sends inside 100 ms of the first share one <r/>, sent at the end of the window and not a millisecond early; one <a/> confirms them all; the next send opens a new window} -body {
    set S [ready]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 25
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 25
    tacky::xmpp::session::send $S [rig::msg m3]
    set w [rig::wire]
    set out [list [rig::count $w <message] [rig::count $w {<r }]]
    rig::advance 49
    lappend out [rig::wire]
    rig::advance 1
    lappend out [rig::wire]
    rig::advance 100
    lappend out [rig::wire]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='3'/>"
    lappend out [acked_ids [rig::events]] [rig::st unacked]
    tacky::xmpp::session::send $S [rig::msg m4]
    lappend out [rig::count [rig::wire] {<r }]
    rig::advance 100
    lappend out [rig::wire]
} -result {3 0 {} {<r xmlns='urn:xmpp:sm:3'/>} {} {{m1 m2 m3}} 0 0 {<r xmlns='urn:xmpp:sm:3'/>}}

test sm-r12-the-fiftieth-send-asks-at-once {the 50th send without an <r/> is asked about at once; a hundred and twenty make two as they go and one after the window} -body {
    set S [ready]
    for {set i 1} {$i < 50} {incr i} { tacky::xmpp::session::send $S [rig::msg m$i] }
    set out [rig::count [rig::wire] {<r }]
    tacky::xmpp::session::send $S [rig::msg last]
    set w [rig::wire]
    lappend out [rig::count $w {<r }] [string match {*<r xmlns='urn:xmpp:sm:3'/>} $w]
    rig::advance 100
    lappend out [rig::wire]
    for {set i 0} {$i < 120} {incr i} { tacky::xmpp::session::send $S [rig::msg b$i] }
    lappend out [rig::count [rig::wire] {<r }]
    rig::advance 100
    lappend out [rig::wire]
} -result {0 1 1 {} 2 {<r xmlns='urn:xmpp:sm:3'/>}}

test sm-r12-a-probe-covers-the-sends-before-it {network_changed's probe asks about the send before it; no second <r/> when the window ends} -body {
    set S [ready]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    set did [tacky::xmpp::session::network_changed $S]
    set w [rig::wire]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set a [acked_ids [rig::events]]
    rig::advance 100
    list $did $w $a [rig::wire]
} -result {1 {<r xmlns='urn:xmpp:sm:3'/>} m1 {}}

test sm-r12-the-replay-is-asked-about-at-once {after a resume the replayed stanzas go out with an <r/> behind them at once} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    drop
    rig::advance 100
    rig::open
    rig::login
    set w [rig::wire]
    set e [lsearch -inline -index 1 [rig::notable] ready]
    list [dict get $e resumed] [regexp {id='m1'.*<r xmlns='urn:xmpp:sm:3'/>$} $w]
} -result {1 1}

test sm-r12-ack-timeout-from-the-r {an <r/> behind a send unanswered for the ack timeout ends the connection} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 499
    set before [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $before [dict get $e type] [dict get $e reason]
} -result {{} disconnected {no ack from the server within 500ms of an ack request}}

test sm-r12-a-stale-ack-is-no-answer {an <a/> whose h is at or below the last one, with a send out and asked about, confirms nothing, is no answer (the ack timeout runs on) and has the request asked again once; the true answer then holds the link (interop #34)} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set first [acked_ids [rig::events]]
    rig::wire
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    rig::wire
    rig::advance 300
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set w [rig::wire]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    set w2 [rig::wire]
    set stale [list [acked_ids [rig::events]] [rig::st unacked]]
    rig::advance 199
    rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
    set acked [acked_ids [rig::events]]
    rig::advance 2000
    list $first $w $w2 {*}$stale $acked [rig::st state] [rig::types]
} -result {m1 {<r xmlns='urn:xmpp:sm:3'/>} {} {} 1 m2 connected {}}

test sm-r12-a-stale-ack-does-not-hold-the-link {only stale <a/>s after an <r/>: the ack timeout from the <r/> still ends the connection} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 400
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    rig::advance 99
    set before [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $before [dict get $e type]
} -result {{} disconnected}

# A 10 GB store's steady round (2026-11-23): store work held the event
# loop past the ack timeout while the server's <a/> waited, read by the
# core and not delivered, and a healthy session ended; every room was
# joined and walked again.
test sm-r12-bytes-read-since-the-r-hold-the-ack-timeout {bytes the core read after the <r/> and has not delivered give the ack one more timeout: the <a/> among them keeps the link} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 300
    mockstream::bytes [rig::h]
    rig::advance 300
    set held [list [rig::st state] [rig::types]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set acked [acked_ids [rig::events]]
    rig::advance 2000
    list {*}$held $acked [rig::st state] [rig::types]
} -result {connected {} m1 connected {}}

test sm-r12-bytes-read-before-the-r-hold-nothing {bytes the core read before the <r/> went out do not hold its ack timeout} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    mockstream::bytes [rig::h]
    rig::advance 10
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 499
    set before [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $before [dict get $e type] [dict get $e reason]
} -result {{} disconnected {no ack from the server within 500ms of an ack request}}

test sm-r12-a-server-silent-after-the-bytes-still-ends {bytes read after the <r/> hold the ack one timeout from when it ran out; silence through that one ends the connection} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 200
    mockstream::bytes [rig::h]
    # The timeout runs out 500 after the <r/>, held; then 500 after that.
    rig::advance 300
    rig::advance 499
    set held [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $held [dict get $e type] [dict get $e reason]
} -result {{} disconnected {no ack from the server within 500ms of an ack request}}

# Bytes read before each ack timeout runs out, $n times: the <r/> went out
# at 100, so each timeout runs out 500 after the last. Stops once the
# connection ended (the clock run on would redial into the next test).
proc bytes_each_timeout {n} {
    for {set i 0} {$i < $n} {incr i} {
        if {[rig::st state] ne "connected"} return
        rig::advance 250
        mockstream::bytes [rig::h]
        rig::advance 250
    }
}

test sm-r12-bytes-hold-the-ack-once-at-most {a server that keeps sending but never acks holds the ack timeout once, and the second timeout ends the connection though bytes were read before it} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    bytes_each_timeout $::tacky::xmpp::session::liveness::ACK_HOLDS
    set held [list [rig::st state] [rig::types]]
    bytes_each_timeout 1
    set e [lindex [rig::notable] 0]
    list $::tacky::xmpp::session::liveness::ACK_HOLDS {*}$held [dict get $e type] [dict get $e reason]
} -result {1 connected {} disconnected {no ack from the server within 500ms of an ack request}}

test sm-r12-an-ack-starts-the-holds-again {an <a/> after a held timeout starts the count again: the next request is held once as well} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    bytes_each_timeout 1
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set acked [acked_ids [rig::events]]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    rig::events
    bytes_each_timeout 1
    set held [list [rig::st state] [rig::types]]
    # Fed only to a stream still up (a mock stream ended takes none).
    set last {}
    if {[rig::st state] eq "connected"} {
        rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
        set last [acked_ids [rig::events]]
    }
    list $acked {*}$held $last [rig::st state]
} -result {m1 connected {} m2 connected}

test sm-r12-no-hold-while-the-stream-holds-unsent-bytes {bytes read after the <r/> do not hold its ack timeout while the stream still holds bytes not on the wire (queued_out above 0): the <r/> may not have left} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    set h [rig::h]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    mockstream::outbox $h 10
    rig::advance 250
    mockstream::bytes $h
    rig::advance 249
    set before [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $before [dict get $e type] [dict get $e reason]
} -result {{} disconnected {no ack from the server within 500ms of an ack request}}

test sm-r12-an-ack-after-a-hold-is-no-rtt-sample {the <a/> that answers a held request is no round-trip sample (its clock ran from the hold), while one answered in time is} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    ::tacky::xmpp::session::Dset $S liveness srtt ""
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    bytes_each_timeout 1
    rig::advance 50
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    set afterHold [::tacky::xmpp::session::Dget $S liveness srtt]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    rig::events
    rig::advance 40
    rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
    list $afterHold [::tacky::xmpp::session::Dget $S liveness srtt] [rig::st state]
} -result {{} 40 connected}

# A stanza of some 100 KB, its id first in its body.
proc bigmsg {id} {
    set m [rig::msg $id]
    dict set m children [list [dict create tag body ns jabber:client attrs {} \
        body "$id:[string repeat x 100000]" tail {} children {}]]
    return $m
}
proc ids_in {w} {
    set out {}
    foreach {- id} [regexp -all -inline {<message [^>]*id='(m[0-9]+)'} $w] { lappend out $id }
    return $out
}
proc m_upto {n} { set out {}; for {set i 1} {$i <= $n} {incr i} { lappend out m$i }; return $out }

# -- R13: the window -----------------------------------------------------------------

test sm-r13-a-queue-longer-than-the-window {more queued at Ready than the window holds: the window's worth goes out, the rest follows as <a/>s free room, and a send meanwhile queues behind} -body {
    set S [rig::new]
    ::tacky::xmpp::session::Dset $S sm max_unacked 3
    foreach i {1 2 3 4 5} { tacky::xmpp::session::send $S [rig::msg m$i] }
    rig::connect
    set bad [lsearch -all -inline [rig::types] *error*]
    set w [rig::wire]
    set out [list $bad [regexp {id='m1'.*id='m3'} $w] [string match *id='m4'* $w] \
        [rig::st ready] [rig::st unacked] [rig::st pending]]
    tacky::xmpp::session::send $S [rig::msg m6]
    lappend out [string match *id='m6'* [rig::wire]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
    set w [rig::wire]
    lappend out [regexp {id='m4'.*id='m5'} $w] [string match *id='m6'* $w] [rig::st unacked] [rig::st pending]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='5'/>"
    lappend out [string match *id='m6'* [rig::wire]] [rig::st unacked] [rig::st pending]
} -result {{} 1 0 1 3 2 0 1 0 3 1 1 1 0}

test sm-r13-a-send-past-the-window-waits {a host sending past the window on a ready stream is held, not cut: the window's worth goes out, the rest waits pending, and the server's <a/> lets it go, the stream up throughout (until 2026-10-30 the third send ended the connection with "SM queue full")} -body {
    set S [ready]
    ::tacky::xmpp::session::Dset $S sm max_unacked 2
    foreach i {1 2 3} { tacky::xmpp::session::send $S [rig::msg m$i] }
    set w [rig::wire]
    set out [list [ids_in $w] [rig::st unacked] [rig::st pending] [rig::st ready] [rig::notable]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    lappend out [ids_in [rig::wire]] [rig::st unacked] [rig::st pending]
} -result {{m1 m2} 2 1 1 {} m3 2 0}

test sm-r13-a-full-window-after-a-resume-does-not-loop {#53's loop: the window full, the stream drops, the resume replays a full window and the host sends one more: it waits for an <a/> instead of ending the resumed stream, and the next <a/> lets it go (before 2026-10-30: "SM queue full" on every resume)} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    ::tacky::xmpp::session::Dset $S sm max_unacked 3
    foreach i {1 2 3} { tacky::xmpp::session::send $S [rig::msg m$i] }
    rig::wire; rig::events
    drop
    rig::advance 100
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    set replay [ids_in [rig::wire]]
    rig::events
    tacky::xmpp::session::send $S [rig::msg m4]
    set out [list $replay [ids_in [rig::wire]] [rig::st ready] [rig::st unacked] [rig::st pending] \
        [lsearch -all -inline [rig::types] *disconnected*]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='3'/>"
    lappend out [ids_in [rig::wire]] [rig::st unacked] [rig::st pending] [rig::st ready]
} -result {{m1 m2 m3} {} 1 3 1 {} m4 1 0 1}

# A message of $n bytes of body.
proc sized {id n} {
    set m [rig::msg $id]
    dict set m children [list [dict create tag body ns jabber:client attrs {} \
        body [string repeat y $n] tail {} children {}]]
    return $m
}

test sm-r13-the-byte-window {past WINDOW_BYTES written and unacknowledged the rest waits, whatever the count allows; an <a/> frees the bytes of what it confirms; one stanza larger than the window goes out alone when nothing is out} -body {
    set S [ready]
    ::tacky::xmpp::session::Dset $S sm window_bytes 2000
    # Some 600 bytes each written: four reach the window.
    foreach i {1 2 3 4 5 6} { tacky::xmpp::session::send $S [sized m$i 520] }
    set out [list [ids_in [rig::wire]] [rig::st unacked] [rig::st pending]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
    lappend out [ids_in [rig::wire]] [rig::st pending]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='6'/>"
    tacky::xmpp::session::send $S [sized m7 5000]
    tacky::xmpp::session::send $S [sized m8 10]
    lappend out [ids_in [rig::wire]] [rig::st pending]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='7'/>"
    lappend out [ids_in [rig::wire]] [rig::st pending] [lsearch -all -inline [rig::types] *disconnected*]
} -result {{m1 m2 m3 m4} 4 2 {m5 m6} 0 m7 1 m8 0 {}}

test sm-r13-the-byte-window-default {the default byte window is 32 KiB: a burst of 200 messages of some 1 KB goes out 34 at a time (some 970 bytes each, the 34th the one that reaches the window), each answered <a/> lets the next lot go, every one once and in order} -body {
    set S [ready]
    for {set i 1} {$i <= 200} {incr i} { tacky::xmpp::session::send $S [sized m$i 900] }
    set lots {}
    set all {}
    set h 0
    for {set round 0} {$round < 20 && ([rig::st pending] || [rig::st unacked])} {incr round} {
        set ids [ids_in [rig::wire]]
        lappend lots [llength $ids]
        lappend all {*}$ids
        incr h [llength $ids]
        rig::el "<a xmlns='urn:xmpp:sm:3' h='$h'/>"
    }
    list [lsort -unique $lots] [expr {$all eq [m_upto 200]}] [lsearch -all -inline [rig::types] *disconnected*] \
        $::tacky::xmpp::session::sm::WINDOW_BYTES
} -result {{30 34} 1 {} 32768}

# -- the paced flush: a backlog against the core's outbox cap ---------------------------


test sm-paced-a-backlog-goes-out-as-the-link-drains {four MB queued before Ready on a link that does not drain by itself: about a mebibyte goes out, the rest when the outbox has drained, in order, each once, far from the core's 8 MiB cap} -body {
    set S [rig::new]
    ::tacky::xmpp::session::Dset $S sm window_bytes 100000000
    for {set i 1} {$i <= 40} {incr i} { tacky::xmpp::session::send $S [bigmsg m$i] }
    rig::open
    set h [rig::h]
    mockstream::outbox $h 0
    rig::login
    set chunks {}
    set most 0
    for {set round 0} {$round < 20 && [rig::st pending] > 0} {incr round} {
        lappend chunks [expr {40 - [rig::st pending]}]
        set most [expr {max($most, [mockstream::outbox $h])}]
        rig::advance 50
        # Nothing more goes out until the link drains.
        lappend chunks [expr {40 - [rig::st pending]}]
        mockstream::outbox $h 0
        rig::advance 50
    }
    set most [expr {max($most, [mockstream::outbox $h])}]
    list $chunks [expr {$most < 2 * 1024 * 1024}] [ids_in [rig::wire]] [rig::st pending] [rig::st unacked] \
        [lsearch -all -inline [rig::types] *error*]
} -result [list {11 11 22 22 33 33} 1 [m_upto 40] 0 40 {}]

test sm-paced-a-send-during-the-backlog-queues-behind-it {the host's send while a paced backlog waits goes out after it, not before} -body {
    set S [rig::new]
    ::tacky::xmpp::session::Dset $S sm window_bytes 100000000
    for {set i 1} {$i <= 20} {incr i} { tacky::xmpp::session::send $S [bigmsg m$i] }
    rig::open
    set h [rig::h]
    mockstream::outbox $h 0
    rig::login
    tacky::xmpp::session::send $S [rig::msg m21]
    mockstream::outbox $h 0
    rig::advance 50
    mockstream::outbox $h 0
    rig::advance 50
    list [ids_in [rig::wire]] [rig::st pending]
} -result [list [m_upto 21] 0]

test sm-paced-a-drop-mid-backlog-keeps-it-for-the-resume {the stream drops with a paced backlog half out: what went out is unacked, the rest still pending, nothing is written after the drop, and the resume replays all of it in order} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    ::tacky::xmpp::session::Dset $S sm window_bytes 100000000
    for {set i 1} {$i <= 40} {incr i} { tacky::xmpp::session::send $S [bigmsg m$i] }
    rig::open
    mockstream::outbox [rig::h] 0
    rig::login
    set first [ids_in [rig::wire]]
    rig::events
    drop
    set out [list [llength $first] [rig::st unacked] [rig::st pending]]
    rig::advance 50
    lappend out [ids_in [rig::wire]]
    rig::advance 50
    rig::open
    rig::login
    set e [lsearch -inline -index 1 [rig::notable] ready]
    lappend out [dict get $e resumed] [expr {[ids_in [rig::wire]] eq [m_upto 40]}] [rig::st unacked] [rig::st pending]
} -result {11 11 29 {} 1 1 40 0}

test sm-paced-a-burst-of-the-hosts-own-is-paced-too {no backlog: the host sends 40 large stanzas at once on a ready stream whose link does not drain by itself; about a mebibyte goes out, the rest as the outbox drains, in order, each once, far from the core's 8 MiB cap} -body {
    set S [ready]
    ::tacky::xmpp::session::Dset $S sm window_bytes 100000000
    set h [rig::h]
    rig::wire
    mockstream::outbox $h 0
    for {set i 1} {$i <= 40} {incr i} { tacky::xmpp::session::send $S [bigmsg m$i] }
    set chunks [list [expr {40 - [rig::st pending]}]]
    set most [mockstream::outbox $h]
    for {set round 0} {$round < 20 && [rig::st pending] > 0} {incr round} {
        mockstream::outbox $h 0
        rig::advance 50
        set most [expr {max($most, [mockstream::outbox $h])}]
        lappend chunks [expr {40 - [rig::st pending]}]
    }
    list $chunks [expr {$most < 2 * 1024 * 1024}] [ids_in [rig::wire]] [rig::st pending] \
        [lsearch -all -inline [rig::types] *error*]
} -result [list {11 22 33 40} 1 [m_upto 40] 0 {}]

# -- R14: resume and replay -----------------------------------------------------------

test sm-r14-resume-replays-what-the-server-did-not-count {the socket dies with a stanza in flight: retried after the backoff, resumed with the durable count, and what the server's h does not cover goes out again} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::events; rig::wire
    drop
    set evs [rig::notable]
    set out [list [dict get [lindex $evs 0] type] [dict get [lindex $evs 0] retry_in_ms] \
        [dict get [lindex $evs 1] state] [rig::st retry_in_ms]]
    rig::advance 99
    lappend out [rig::states]
    rig::advance 1
    lappend out [rig::states]
    set ::rig::Server(resume_h) 1
    rig::open
    rig::login
    set evs [rig::notable]
    set ready [lsearch -inline -index 1 $evs ready]
    lappend out [dict get $ready resumed] [dict get $ready jid]
    set w [rig::wire]
    lappend out [regexp {<resume xmlns='urn:xmpp:sm:3' h='0' previd='sid-1'/>} $w] \
        [string match *id='m2'* $w] [string match *id='m1'* $w] [rig::st unacked]
} -result {conn_error 100 waiting 100 {} connecting 1 me@example.test/desk 1 1 0 1}

# 2026-11-03, an Android phone: "write refused: the connection has ended"
# ten times while presences still arrived. The core had ended the
# connection (its writer failed: Android took the network down) and queued
# the end behind what it had read; the refusals were the session's own
# nonzas (the <a/>s owed). A stanza of the host's written then is kept for
# the replay, and what the backlog delivered and the host made durable is
# the h the resume offers, so the server resends none of it.
test sm-r14-a-write-the-ended-core-refuses-is-replayed {the core ended under a backlog still read: the host's send is kept, the owed <a/> refused, the backlog counted; the resume offers its h and replays the send} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    set h [rig::h]
    dict set mockstream::H($h) closed 1
    tacky::xmpp::session::send $S [rig::msg m1]
    in b1
    in b2
    tacky::xmpp::session::handled $S 2
    tacky::xmpp::session::durable $S
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    set out [list [rig::wire] [rig::st unacked] [llength [lsearch -all -glob $logs "write refused*"]]]
    mockstream::Deliver $h closed [dict create reason io text "Software caused connection abort (os error 103)"]
    rig::drain
    rig::advance 100
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    lappend out [regexp {<resume xmlns='urn:xmpp:sm:3' h='2' previd='sid-1'/>} $w] \
        [rig::count $w {id='m1'}] [dict get [lsearch -inline -index 1 [rig::notable] ready] resumed]
} -result {{} 1 1 1 1 1}

test sm-r14-ready-jid-bound-resumed-and-bound-again {the JID each ready carries (conn's bound_jid): the server's choice of resource at the bind, the same after a resume (whatever the server would bind now), and the new one after a refused resume binds afresh} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    set ::rig::Server(jid) me@example.test/srv-1
    rig::connect
    set out [list [dict get [lsearch -inline -index 1 [rig::notable] ready] jid]]
    rig::wire
    set ::rig::Server(jid) me@example.test/srv-2
    drop
    rig::advance 100
    rig::open
    rig::login
    set ready [lsearch -inline -index 1 [rig::notable] ready]
    lappend out [dict get $ready resumed] [dict get $ready jid]
    rig::wire
    set ::rig::Server(resume) failed
    drop
    rig::advance 100
    rig::open
    rig::login
    set ready [lsearch -inline -index 1 [rig::notable] ready]
    lappend out [dict get $ready resumed] [dict get $ready jid]
} -result {me@example.test/srv-1 1 me@example.test/srv-1 0 me@example.test/srv-2}

test sm-r14-the-id-survives-a-dial-that-dies-before-resumed {a redial that dies between the socket and <resumed/> keeps the id for the next attempt} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    drop
    rig::advance 100
    set ::rig::Server(resume) silent
    rig::open
    rig::login
    set w [rig::wire]
    drop
    list [string match *<resume* $w] [rig::st resumable]
} -result {1 1}

test sm-r14-resume-timeout-counts-from-the-resume {the resume deadline runs from <resume/> going out, not from the dial: past it the id is dropped, `connecting` is said, and the next dial, at once, binds afresh} -body {
    set S [ready -autoreconnect 1 -backoff {100 20000} -connect-timeout 10000 -resume-timeout 400]
    drop
    rig::advance 100
    set ::rig::Server(resume) silent
    rig::advance 700
    rig::open
    rig::login
    set out [string match *<resume* [rig::wire]]
    rig::events
    rig::advance 399
    lappend out [rig::types]
    rig::advance 1
    set evs [rig::notable]
    set e [lindex $evs 0]
    lappend out [dict get $e type] [string match "resume timed out after 400ms*" [dict get $e reason]] \
        [dict get $e retry_in_ms] [dict get [lindex $evs 1] state] [rig::st resumable]
    # A new dial is under way at once: bind afresh, no resume.
    rig::open
    rig::login
    set w [rig::wire]
    lappend out [string match *<resume* $w] [string match *urn:ietf:params:xml:ns:xmpp-bind* $w]
} -result {1 {} conn_error 1 0 connecting 0 0 1}

test sm-r14-failed-confirms-what-its-h-says {a resume refused with <failed h='1'/> after the server's max: the fresh bind confirms the stanza the server had and does not send it again} -body {
    set S [ready -autoreconnect 1 -backoff {20000}]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    drop
    rig::advance 20000
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 1
    set ::rig::Server(sid) sid-2
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *<resume* $w] [string match *urn:ietf:params:xml:ns:xmpp-bind* $w] [string match *id='m1'* $w] \
        [acked_ids [rig::events]] [rig::st unacked] [rig::st resumable]
} -result {1 1 0 m1 0 1}

test sm-r14-failed-replays-the-rest {a refused resume replays what <failed h/> does not cover, on the fresh session} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    foreach i {1 2 3} { tacky::xmpp::session::send $S [rig::msg m$i] }
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 1
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *id='m1'* $w] [regexp {id='m2'.*id='m3'} $w] [acked_ids [rig::events]] [rig::st unacked]
} -result {0 1 m1 2}

test sm-r14-a-fresh-session-replays-no-broadcast-presence {a refused resume replays the old session's messages and directed presence, not the presence it broadcast} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [j presence { j show -body away }]
    tacky::xmpp::session::send $S [j presence -to room@muc.example.test/me]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *<show>away</show>* $w] [string match *to='room@muc.example.test/me'* $w] \
        [string match *id='m1'* $w]
} -result {0 1 1}

proc join_to {to} {
    j presence -to $to { j x -ns http://jabber.org/protocol/muc { j history -maxstanzas 20 } }
}
proc rejoins_of {evs} {
    set e [lsearch -inline -index 1 $evs ready]
    lmap n [dict getdef $e rejoins {}] { dict get $n attrs to }
}

test sm-r14-a-fresh-session-holds-the-room-joins {a refused resume replays no room join: the joins go up with the ready event, oldest first, for the room module; a message, a nick change and a status to a room are replayed as before} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [join_to b@muc.example.test/me]
    tacky::xmpp::session::send $S [j presence -to c@muc.example.test/newnick]
    tacky::xmpp::session::send $S [j presence -to d@muc.example.test/me { j show -body away }]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [rig::count $w {<presence[^>]*to='[ab]@muc}] [string match *<history* $w] [string match *id='m1'* $w] \
        [string match *to='c@muc.example.test/newnick'* $w] [string match *to='d@muc.example.test/me'* $w] \
        [rejoins_of [rig::notable]] [rig::st unacked]
} -result {0 0 1 1 1 {a@muc.example.test/me b@muc.example.test/me} 3}

# A room takes a message from an occupant only, and the fresh session is
# none until it has joined again (a server may bind it a new resource).
test sm-r14-a-fresh-session-holds-a-room-message {a refused resume replays no room message: it goes up with the joins, after them, for the room module to write once rejoined; a chat message and a private message in a room are replayed} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    tacky::xmpp::session::send $S [j message -type groupchat -to a@muc.example.test -id g1 { j body -body hi }]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [j message -type chat -to a@muc.example.test/nurse -id p1 { j body -body psst }]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    set e [lsearch -inline -index 1 [rig::notable] ready]
    list [string match *id='g1'* $w] [string match *id='m1'* $w] [string match *id='p1'* $w] \
        [lmap n [dict getdef $e rejoins {}] { list [dict get $n tag] [dict get $n attrs to] }]
} -result {0 1 1 {{presence a@muc.example.test/me} {message a@muc.example.test}}}

proc pm_to {to id} {
    j message -type chat -to $to -id $id {
        j body -body psst
        j x -ns http://jabber.org/protocol/muc#user
    }
}

# interop #52 after 1.3.0-rc5: a room's private message (muc#user <x/>)
# went first thing on the fresh stream, ahead of the rejoin, and the room
# refused it; it is held with the room's messages now.
test sm-nb-a-fresh-session-holds-a-room-pm {a refused resume replays no room private message (to room/nick with muc#user <x/>): it goes up with the joins, for the room module} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    tacky::xmpp::session::send $S [pm_to a@muc.example.test/nurse p1]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    set e [lsearch -inline -index 1 [rig::notable] ready]
    list [string match *id='p1'* $w] [string match *id='m1'* $w] \
        [lmap n [dict getdef $e rejoins {}] { list [dict get $n tag] [dict get $n attrs to] }]
} -result {0 1 {{presence a@muc.example.test/me} {message a@muc.example.test/nurse}}}

test sm-nb-a-room-pm-written-while-down-is-held {a room private message written while no stream is up waits for the room module on a fresh session; another message queued beside it goes} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    rig::wire
    drop
    tacky::xmpp::session::send $S [pm_to a@muc.example.test/nurse p2]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *id='p2'* $w] [string match *id='m2'* $w] [rejoins_of [rig::notable]]
} -result {0 1 a@muc.example.test/nurse}

# FX's leftover of interop #52 (since 1.3.0): a room's line written while
# no stream is up went first thing on the fresh stream, ahead of the
# rejoin; it is held with the room's private messages now.
test sm-is-a-room-line-written-while-down-is-held {a groupchat line to a room written while no stream is up waits for the room module on a fresh session; a chat message queued beside it goes} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    rig::wire
    drop
    tacky::xmpp::session::send $S [j message -type groupchat -to a@muc.example.test -id g2 { j body -body hi }]
    tacky::xmpp::session::send $S [rig::msg m3]
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *id='g2'* $w] [string match *id='m3'* $w] [rejoins_of [rig::notable]]
} -result {0 1 a@muc.example.test}

test sm-nb-a-resume-writes-the-room-pm {a resumed stream writes a room private message queued while down: the session is still in the room} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    rig::wire
    drop
    tacky::xmpp::session::send $S [pm_to a@muc.example.test/nurse p3]
    rig::advance 100
    rig::open
    rig::login
    list [string match *id='p3'* [rig::wire]] [rejoins_of [rig::notable]]
} -result {1 {}}

test sm-r14-a-queued-leave-takes-the-join-back {a join and then a leave of the same room in the old queue: the leave is replayed, the join not handed up; another room's join still is} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    tacky::xmpp::session::send $S [join_to b@muc.example.test/me]
    tacky::xmpp::session::send $S [j presence -type unavailable -to a@muc.example.test/me]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [rig::count $w {<presence[^>]*type='unavailable'[^>]*to='a@muc|<presence[^>]*to='a@muc[^>]*type='unavailable'}] \
        [string match *<history* $w] [rejoins_of [rig::notable]]
} -result {1 0 b@muc.example.test/me}

test sm-r14-a-send-after-a-close-goes-at-the-next-connect {a message sent after close (the account off by the user's word, client.tcl write) waits in the queue: the next connect, a fresh session, writes it once} -body {
    set S [ready]
    tacky::xmpp::session::close $S
    rig::wire
    rig::events
    tacky::xmpp::session::send $S [rig::msg off1]
    set before [rig::wire]
    rig::connect
    set w [rig::wire]
    list $before [rig::count $w {id='off1'}]
} -result {{} 1}

test sm-r14-a-close-holds-the-joins-and-replays-the-messages {close (a host's sign-out, account disable) keeps the queue: the next connect replays the message and hands the room join up instead of writing it} -body {
    set S [ready]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::close $S
    rig::wire
    rig::events
    rig::connect
    set w [rig::wire]
    list [string match *a@muc* $w] [string match *id='m1'* $w] [rejoins_of [rig::notable]]
} -result {0 1 a@muc.example.test/me}

test sm-r14-a-resume-replays-the-joins {a resumed stream replays the joins as everything else: the server's session is the same one} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [join_to a@muc.example.test/me]
    rig::wire
    drop
    rig::advance 100
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *to='a@muc.example.test/me'* $w] [rejoins_of [rig::notable]]
} -result {1 {}}

test sm-r14-a-fresh-session-replays-no-answered-request {a refused resume does not replay a request the old stream had answered, and replays one it had not} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [j iq -type get -id q1 -to example.test { j ping -ns urn:xmpp:ping }]
    tacky::xmpp::session::send $S [j iq -type get -id q2 -to example.test { j ping -ns urn:xmpp:ping }]
    rig::wire
    rig::el "<iq type='result' id='q1' from='example.test'/>"
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *id='q1'* $w] [string match *id='q2'* $w]
} -result {0 1}

test sm-r14-a-withdrawn-request-is-not-written {a request queued while no stream was ready and then withdrawn (the host's iq gave up on it) is not written at the ready; the other one is; a withdraw of an id nobody queued takes nothing} -body {
    set S [rig::new]
    tacky::xmpp::session::send $S [j iq -type set -id q1 { j query -ns jabber:iq:register { j remove } }]
    tacky::xmpp::session::send $S [j iq -type get -id q2 -to example.test { j ping -ns urn:xmpp:ping }]
    set n [list [tacky::xmpp::session::withdraw $S q1] [tacky::xmpp::session::withdraw $S q9] [rig::st pending]]
    rig::connect
    set w [rig::wire]
    list $n [string match *id='q1'* $w] [string match *id='q2'* $w]
} -result {{{1 0} {0 0} 1} 0 1}

test sm-r15-a-withdrawn-message-is-not-written {a message queued in the clear while no stream was ready and withdrawn since (its chat was set to an encryption) is not written at the ready; one with the same id to somebody else is} -body {
    set S [rig::new]
    foreach {to words} {bob@example.org first eve@example.org second} {
        tacky::xmpp::session::send $S [j message -to $to -type chat -id m1 { j body -body $words }]
    }
    set n [tacky::xmpp::session::withdraw $S m1 bob@example.org]
    rig::connect
    set w [rig::wire]
    list $n [string match *first* $w] [string match *second* $w]
} -result {{1 0} 0 1}

test sm-r15-a-withdrawn-message-says-whether-it-was-written {a message no stream was given is answered apart from one written and not acknowledged, which may have arrived: while the stream is down, and when it waits for a fresh session's replay with one queued since} -body {
    set out {}
    foreach replay {0 1} {
        set S [ready -autoreconnect 1 -backoff {100}]
        foreach id {w1 w2 w3} { tacky::xmpp::session::send $S [j message -id $id -to you@example.test { j body -body $id }] }
        rig::wire
        drop
        tacky::xmpp::session::send $S [j message -id q1 -to you@example.test { j body -body q1 }]
        if {$replay} {
            # The ready that found room for one of them alone.
            rig::advance 100
            set ::rig::Server(resume) failed
            set ::rig::Server(failed_h) 0
            tacky::xmpp::session::sm::P $S max_unacked 1
            rig::open
            rig::login
        }
        lappend out [rig::st pending] [tacky::xmpp::session::withdraw $S w3 you@example.test] \
            [tacky::xmpp::session::withdraw $S q1 you@example.test] [tacky::xmpp::session::withdraw $S q9 you@example.test]
    }
    set out
} -result {1 {0 1} {1 0} {0 0} 3 {0 1} {1 0} {0 0}}

test sm-r14-a-withdrawn-request-is-not-replayed {a request out unacknowledged and then withdrawn is replayed neither by a resume nor by a fresh session, and the rest of the queue is} -body {
    set out {}
    foreach mode {resumed failed} {
        set S [ready -autoreconnect 1 -backoff {100}]
        tacky::xmpp::session::send $S [j iq -type get -id q1 -to example.test { j ping -ns urn:xmpp:ping }]
        tacky::xmpp::session::send $S [j message -id m1 -to you@example.test { j body -body hi }]
        rig::wire
        set before [rig::st unacked]
        set n [tacky::xmpp::session::withdraw $S q1 example.test]
        set after [rig::st unacked]
        drop
        rig::advance 100
        set ::rig::Server(resume) $mode
        set ::rig::Server(failed_h) 0
        set ::rig::Server(resume_h) 0
        rig::open
        rig::login
        set w [rig::wire]
        lappend out [list $before $n $after [string match *id='q1'* $w] [string match *id='m1'* $w]]
    }
    set out
} -result {{2 {0 1} 1 0 1} {2 {0 1} 1 0 1}}

test sm-r14-a-forged-answer-marks-nothing-answered {a `result` with a pending request's id from anyone but the entity asked does not mark the request answered: a fresh session still replays it (the audit of 2026-10-26 #23)} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [j iq -type get -id q1 -to example.test { j ping -ns urn:xmpp:ping }]
    tacky::xmpp::session::send $S [j iq -type get -id q2 -to juliet@example.test/phone { j ping -ns urn:xmpp:ping }]
    tacky::xmpp::session::send $S [j iq -type get -id q3 { j ping -ns urn:xmpp:ping }]
    rig::wire
    rig::el "<iq type='result' id='q1' from='mallory@evil.test/x'/>"
    rig::el "<iq type='result' id='q2' from='juliet@example.test/laptop'/>"
    rig::el "<iq type='result' id='q3' from='mallory@evil.test'/>"
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
    set w [rig::wire]
    list [string match *id='q1'* $w] [string match *id='q2'* $w] [string match *id='q3'* $w]
} -result {1 1 1}

test sm-r14-a-refused-resume-then-a-foreign-bind-keeps-no-id {a refused resume, then a fresh bind to someone else's JID: the auth error, and neither id is kept} -body {
    set S [ready]
    tacky::xmpp::session::suspend $S
    set ::rig::Server(resume) failed
    set ::rig::Server(jid) mallory@evil.test/x
    set ::rig::Server(sid) sid-evil
    rig::open
    rig::login
    set evs [rig::notable]
    set e [lsearch -inline -index 1 $evs auth_error]
    set out [list [dict get $e reason] [rig::st resumable]]
    set ::rig::Server(jid) me@example.test/desk
    rig::wire
    rig::open
    rig::login
    lappend out [string match *<resume* [rig::wire]]
} -result {{Server bound an unexpected JID} 0 0}

test sm-r14-close-drops-the-id-and-keeps-the-queue {close forgets the id and keeps the unacknowledged stanzas for the next fresh session} -body {
    set S [ready]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::close $S
    set out [list [rig::st resumable] [rig::st unacked]]
    rig::wire
    rig::connect
    set w [rig::wire]
    lappend out [string match *<resume* $w] [string match *id='m1'* $w]
} -result {0 1 0 1}

test sm-a-close-says-the-last-durable-count-before-the-footer {a graceful close with stream management on writes one last <a/> with what the host made durable, a stanza handled but not stored left out (XEP-0198 §4); without stream management nothing (PA2 L5)} -body {
    set S [ready]
    in a; in b; in c
    rig::events
    tacky::xmpp::session::handled $S 3
    tacky::xmpp::session::durable $S
    rig::wire
    in d
    tacky::xmpp::session::handled $S 4
    tacky::xmpp::session::close $S
    set out [list [rig::wire]]
    set S [rig::new]
    set ::rig::Server(enabled) 0
    rig::connect
    in a
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable $S
    rig::wire
    tacky::xmpp::session::close $S
    lappend out [string match *<a* [rig::wire]]
} -result {{<a xmlns='urn:xmpp:sm:3' h='3'/></stream:stream>} 0}

test sm-r14-the-enable-refused-runs-without {an <enable/> the server refuses leaves the stream ready without stream management} -body {
    set S [rig::new]
    set ::rig::Server(enabled) 0
    rig::connect
    list [rig::st ready] [rig::st sm_enabled] [rig::st resumable]
} -result {1 0 0}

test sm-r14-no-sm-offered {a server offering no <sm/> is ready after the bind, without stream management} -body {
    set S [rig::new]
    rig::connect "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set w [rig::wire]
    list [rig::st ready] [rig::st sm_enabled] [string match *<enable* $w]
} -result {1 0 0}

test sm-r14-resumed-for-another-session {a <resumed/> naming another session is refused and the id dropped} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    drop
    rig::advance 100
    set ::rig::Server(auto) 1
    set ::rig::Server(resume) silent
    rig::open
    rig::login
    rig::events
    rig::el "<resumed xmlns='urn:xmpp:sm:3' previd='other' h='0'/>"
    set e [lindex [rig::notable] 0]
    list [dict get $e reason] [rig::st resumable]
} -result {{negotiation failed: the server resumed a session other than the one asked for} 0}

# A stanza the console cannot render (a child without all of its keys,
# which the core's writer fills in and the redaction walk does not) beside
# a word the redaction looks for: with the console ring on (a host's
# backlog, the cross-version peer's cx:dump), Record failed after the core
# had written it, so it was on the wire but never counted, the caller got
# the error, and the server's next <a/> was one above ours: the stream
# ended on <handled-count-too-high/>, as a call peer's did on 2026-11-29
# ("the server reports 281 handled, 280 were sent", one stanza on the wire
# with neither a console line nor a count).
proc unrenderable {id} {
    return [dict create tag message ns jabber:client attrs [dict create to you@example.test id $id] \
        body {} tail {} children [list [dict create tag body ns jabber:client attrs {} \
            body "join xmpp:room@example.test?join;password=sesame" children {}]]]
}

test sm-a-stanza-the-console-cannot-render-is-still-counted \
    {with the console ring on, a stanza the console cannot render goes out, counts toward h and waits for its ack, the caller gets no error, the server's <a/> covering it is taken, and the ring shows it as not shown, its text left out} -body {
    set S [ready]
    tacky::xmpp::session::console_ring $S 100
    tacky::xmpp::session::send $S [rig::msg one]
    set r [catch {tacky::xmpp::session::send $S [unrenderable two]} err]
    tacky::xmpp::session::send $S [rig::msg three]
    set w [rig::wire]
    set unacked [rig::st unacked]
    rig::events
    rig::el "<a xmlns='urn:xmpp:sm:3' h='3'/>"
    set kept [lmap k [tacky::xmpp::session::console_backlog $S] {
        if {[dict get $k dir] ne "out"} continue
        dict get $k xml
    }]
    set shown [lsearch -inline -glob $kept "*not shown*"]
    list $r [rig::count $w {id='two'}] $unacked [rig::st unacked] [rig::types] \
        [string match {*<message/>*} $shown] [string match *sesame* $kept] \
        [llength [lsearch -all -glob $kept "*id='one'*"]] [llength [lsearch -all -glob $kept "*id='three'*"]]
} -result {0 1 3 0 acked 1 0 1 1}

test sm-a-stanza-the-console-cannot-render-is-counted-with-the-console-open \
    {the same with the console open (its lines emitted): the stanza is counted, an <a h='1'/> is no count error, and the line emitted for it names only its tag} -body {
    set S [ready]
    tacky::xmpp::session::console $S 1
    set r [catch {tacky::xmpp::session::send $S [unrenderable two]} err]
    set lines [lmap e [rig::events] {
        if {[dict get $e type] ne "console" || [dict get $e dir] ne "out"} continue
        dict get $e xml
    }]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    list $r [rig::st unacked] [rig::types] [llength [lsearch -all -glob $lines "*not shown*"]] \
        [string match *sesame* $lines]
} -result {0 0 acked 1 0}

# -- R15: h sanity ---------------------------------------------------------------------

test sm-r15-an-ack-above-the-send-count {an <a/> claiming more than was sent is the handled-count-too-high stream error, confirms nothing, and the retry resumes and replays} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg one]
    rig::wire; rig::events
    rig::el "<a xmlns='urn:xmpp:sm:3' h='3'/>"
    set w [rig::wire]
    set e [lindex [rig::notable] 0]
    set out [list [dict get $e type] [dict get $e reason] [dict get $e condition] [rig::st unacked] \
        [regexp {<handled-count-too-high xmlns='urn:xmpp:sm:3' h='3' send-count='1'/>.*</stream:stream>$} $w] \
        [string match *undefined-condition* $w] [rig::st resumable]]
    rig::advance 100
    rig::open
    rig::login
    lappend out [string match *id='one'* [rig::wire]]
} -result {conn_error {stream error: undefined-condition: handled-count-too-high: the server reports 3 handled, 1 were sent} undefined-condition 1 1 1 1 1}

test sm-r15-a-resume-claiming-more-than-was-sent {a <resumed h/> above what the old session was sent is refused: the queue stays whole, the id is dropped, and the next attempt binds afresh and replays both} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::wire
    drop
    rig::events
    rig::advance 100
    set ::rig::Server(resume_h) 4
    rig::open
    rig::login
    set evs [rig::notable]
    set e [lsearch -inline -index 1 $evs conn_error]
    set out [list [dict get $e reason] [dict get $e condition] [rig::st unacked] [rig::st resumable] \
        [llength [lsearch -all -index 1 $evs ready]] \
        [regexp {h='4' send-count='2'/>.*</stream:stream>$} [rig::wire]]]
    rig::advance 100
    rig::open
    rig::login
    set w [rig::wire]
    lappend out [string match *<resume* $w] [regexp {id='m1'.*id='m2'} $w]
} -result {{stream error: undefined-condition: handled-count-too-high: the server reports 4 handled, 2 were sent} undefined-condition 2 0 0 1 0 1}

test sm-r15-a-resume-below-the-send-count-counts-the-resends {a <resumed h='0'/> after three sends resumes with nothing confirmed and replays all three; the bound counts the first copies and the resends, so h=6 confirms the three and h=7 is the stream error at that bound (runner.rs a_resume_below_the_send_count_counts_the_resends_toward_the_bound)} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    foreach i {1 2 3} { tacky::xmpp::session::send $S [rig::msg m$i] }
    rig::wire
    drop
    rig::events
    rig::advance 100
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    set evs [rig::notable]
    set ready [lsearch -inline -index 1 $evs ready]
    set w [rig::wire]
    set out [list [dict get $ready resumed] [acked_ids $evs] [regexp {id='m1'.*id='m2'.*id='m3'} $w] [rig::st unacked]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='6'/>"
    lappend out [acked_ids [rig::events]] [rig::st unacked] [rig::st state]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='7'/>"
    set e [lsearch -inline -index 1 [rig::notable] conn_error]
    lappend out [string match "*7 handled, 6 were sent*" [dict get $e reason]]
} -result {1 {} 1 3 {{m1 m2 m3}} 0 connected 1}

test sm-r15-an-ack-without-a-count {an <a/> whose h is missing or not a number is a negotiation failure, not an answer} -body {
    set S [ready]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='x'/>"
    dict get [lindex [rig::notable] 0] reason
} -result {negotiation failed: the server's <a/> carries no count: h="x"}

test sm-r15-a-failed-claiming-more-than-was-sent {a <failed h/> above what was sent is the same stream error; nothing is confirmed} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::wire
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 5
    rig::events
    rig::open
    rig::login
    set e [lsearch -inline -index 1 [rig::notable] conn_error]
    list [string match *handled-count-too-high* [dict get $e reason]] [rig::st unacked] [rig::st resumable]
} -result {1 1 0}

test sm-acked-names-the-ops {an acked event carries the op of each stanza beside it} -body {
    set S [ready]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='2'/>"
    set e [lsearch -inline -index 1 [rig::notable] acked]
    llength [dict get $e ops]
} -result 2


# -- the review of 2026-10-07: a connection's books start at the dial -----------------

test sm-review-b1-a-slow-redial-after-a-resume {after a resumed stream drops, the next dial's resume deadline does not start before <resume/> goes out: a dial slower than the deadline still resumes} -body {
    set S [ready -autoreconnect 1 -backoff {100} -resume-timeout 5000 -connect-timeout 20000]
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    rig::open
    rig::login
    set out [dict get [lsearch -inline -index 1 [rig::notable] ready] resumed]
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    rig::events
    rig::advance 6000
    lappend out [rig::types] [rig::st state] [rig::st resumable]
    rig::open
    rig::login
    set e [lsearch -inline -index 1 [rig::notable] ready]
    lappend out [dict get $e resumed]
} -result {1 {} connecting 1 1}

test sm-review-b2-a-dial-refused-before-open-keeps-the-id {after a refused resume and a fresh bind, a later dial that dies before the stream opens keeps the new id} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(sid) sid-2
    rig::open
    rig::login
    set out [rig::st resumable]
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    mockstream::closed [rig::h] refused "connection refused"
    lappend out [rig::st resumable]
    rig::advance 5000
    set ::rig::Server(resume) resumed
    rig::open
    rig::login
    lappend out [string match "*previd='sid-2'*" [rig::wire]]
} -result {1 1 1}

test sm-review-b4-no-stale-ack-due {an <r/> schedule of a stream abandoned by the host's connect does not reach the next stream as an ack deadline} -body {
    set S [ready -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::connect $S
    rig::advance 100
    set ::rig::Server(resume_h) 1
    # This dial, not another: the server answers it.
    mockstream::onsend [rig::h] ::rig::Serve
    mockstream::opened [rig::h]
    mockstream::header [rig::h]
    rig::login
    rig::events
    rig::advance 600
    list [rig::st state] [rig::types]
} -result {connected {}}

# -- without stream management: a ping confirms the sends before it ---------------
#
# RFC 6120 §10.1: a server handles one stream's stanzas in order, so its
# answer to a ping covers everything written before the ping. On a client
# stream without XEP-0198 (none offered, the <enable/> refused, or -sm 0)
# the sends are kept as SM keeps them and asked about on the same schedule
# (R_DELAY, R_BATCH), with an XEP-0199 ping to the server in place of <r/>;
# its answer, a result or an error, is the same `acked` event an <a/> is.
# The port of upstream tacky's 32ede06.

proc ready_nosm {args} {
    set S [rig::new {*}$args]
    rig::connect "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    rig::events
    rig::wire
    return $S
}
# The ids of the pings in what was written.
proc ping_ids {w} {
    set ids {}
    foreach iq [regexp -all -inline {<iq [^>]*>\s*<ping xmlns='urn:xmpp:ping'/>} $w] {
        if {[regexp {id='([^']*)'} $iq -> id]} { lappend ids $id }
    }
    return $ids
}
proc pong {id {type result} {from ""}} {
    set f [expr {$from eq "" ? "" : " from='$from'"}]
    rig::el "<iq type='$type' id='$id'$f/>"
}
proc stanza_ids {evs} {
    set out {}
    foreach e $evs {
        if {[dict get $e type] eq "stanza"} { lappend out [dict get $e node attrs id] }
    }
    return $out
}

test sm-nosm-a-ping-confirms-the-sends-before-it {without SM the sends of one window share one ping, sent at the end of the window; its answer confirms them, is not handed to the host, and the next send opens a new window} -body {
    set S [ready_nosm]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 25
    tacky::xmpp::session::send $S [rig::msg m2]
    set w [rig::wire]
    set out [list [rig::count $w <message] [ping_ids $w] [rig::st unacked]]
    rig::advance 75
    set ids [ping_ids [rig::wire]]
    lappend out [llength $ids]
    pong [lindex $ids 0]
    set evs [rig::events]
    lappend out [acked_ids $evs] [stanza_ids $evs] [rig::st unacked]
    tacky::xmpp::session::send $S [rig::msg m3]
    rig::advance 100
    lappend out [llength [ping_ids [rig::wire]]]
} -result {2 {} 2 1 {{m1 m2}} {} 0 1}

test sm-nosm-the-fiftieth-send-asks-at-once {without SM the 50th send without a ping is asked about at once} -body {
    set S [ready_nosm]
    for {set i 1} {$i < 50} {incr i} { tacky::xmpp::session::send $S [rig::msg m$i] }
    set out [llength [ping_ids [rig::wire]]]
    tacky::xmpp::session::send $S [rig::msg last]
    lappend out [llength [ping_ids [rig::wire]]]
    rig::advance 100
    lappend out [llength [ping_ids [rig::wire]]]
} -result {0 1 0}

test sm-nosm-each-answer-confirms-what-its-ping-covers {each answer confirms only what was written before its ping} -body {
    set S [ready_nosm]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    lassign [ping_ids [rig::wire]] p1 p2
    pong $p1
    set out [acked_ids [rig::events]]
    pong $p2
    lappend out {*}[acked_ids [rig::events]] [rig::st unacked]
} -result {m1 m2 0}

test sm-nosm-a-later-answer-covers-the-earlier-ping {the answer to a later ping confirms the earlier ping's sends too; the earlier answer then confirms nothing} -body {
    set S [ready_nosm]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    lassign [ping_ids [rig::wire]] p1 p2
    pong $p2
    set out [acked_ids [rig::events]]
    pong $p1
    lappend out [acked_ids [rig::events]]
} -result {{m1 m2} {}}

test sm-nosm-an-error-answer-confirms {an error answering the ping confirms too: the server got that far} -body {
    set S [ready_nosm]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    pong [lindex [ping_ids [rig::wire]] 0] error
    acked_ids [rig::events]
} -result {m1}

test sm-nosm-only-our-server-answers {an answer from anyone but our server (no from, the domain, our bare JID) confirms nothing and is the host's} -body {
    set S [ready_nosm]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    set id [lindex [ping_ids [rig::wire]] 0]
    pong $id result mallory@example.test/x
    set evs [rig::events]
    set out [list [acked_ids $evs] [expr {[stanza_ids $evs] eq $id}]]
    pong $id result example.test
    lappend out [acked_ids [rig::events]]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::advance 100
    pong [lindex [ping_ids [rig::wire]] 0] result ME@example.test
    lappend out [acked_ids [rig::events]]
} -result {{} 1 m1 m2}

test sm-nosm-a-drop-confirms-nothing-and-replays-nothing {a stream without SM that drops before the answer confirms nothing, keeps nothing and replays nothing on the next one} -body {
    set S [ready_nosm -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    set id [lindex [ping_ids [rig::wire]] 0]
    drop
    set out [rig::st unacked]
    rig::advance 100
    rig::open
    rig::login "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set w [rig::wire]
    rig::events
    pong $id
    lappend out [string match *id='m1'* $w] [acked_ids [rig::events]]
} -result {0 0 {}}

test sm-nosm-the-enable-refused {stanzas queued while <enable/> is refused go out on the stream without SM with a ping behind them at once, whose answer confirms them} -body {
    set S [rig::new]
    set ::rig::Server(enabled) 0
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::connect
    rig::events
    set w [rig::wire]
    pong [lindex [ping_ids $w] 0]
    list [rig::st sm_enabled] [regexp {id='m1'.*<ping xmlns='urn:xmpp:ping'/></iq>$} $w] [acked_ids [rig::events]]
} -result {0 1 m1}

test sm-nosm-sm-off-enables-none {-sm 0 enables no stream management on a server offering it; the sends are confirmed by a ping} -body {
    set S [rig::new -sm 0]
    rig::connect
    rig::events
    set w [rig::wire]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    pong [lindex [ping_ids [rig::wire]] 0]
    list [rig::st ready] [rig::st sm_enabled] [string match *<enable* $w] [acked_ids [rig::events]]
} -result {1 0 0 m1}

test sm-nosm-ack-timeout-from-the-ping {a ping behind a send unanswered for the ack timeout ends the connection, as an unanswered <r/> does} -body {
    set S [ready_nosm -ack-timeout 500 -ping-interval 0]
    tacky::xmpp::session::send $S [rig::msg m1]
    rig::advance 100
    rig::events
    rig::advance 499
    set before [rig::types]
    rig::advance 1
    set e [lindex [rig::notable] 0]
    list $before [dict get $e type]
} -result {{} disconnected}

# -- a stream error over a stanza of ours -----------------------------------------
#
# The server ends the stream over what a stanza said (RFC 6120 4.9.3:
# invalid-from, policy-violation, ...). The resume after it is refused (the
# error ended the session), and a blind replay writes the same stanza on the
# new stream and draws the same error: a reconnect a second for ever, the
# backoff reset by every bind (the interop runs of 2026-11-04, RFC 6120 on
# ejabberd and anotherim-server: 24 in 45 s).

proc serr {cond {text ""}} {
    set t [expr {$text eq "" ? "" : "<text xmlns='urn:ietf:params:xml:ns:xmpp-streams'>$text</text>"}]
    rig::el "<stream:error><$cond xmlns='urn:ietf:params:xml:ns:xmpp-streams'/>$t</stream:error>"
}
# The next dial after the wait, its resume refused, up to Ready.
proc redial_fresh {ms} {
    rig::advance $ms
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_h) 0
    rig::open
    rig::login
}
proc refused_of {evs} {
    set out {}
    foreach e $evs {
        if {[dict get $e type] eq "refused"} {
            lappend out [list [dict get $e node attrs id] [dict get $e condition] [dict get $e too_large] [dict get $e text]]
        }
    }
    return $out
}
proc retry_of {evs} {
    set e [lsearch -inline -index 1 $evs conn_error]
    return [dict get $e retry_in_ms]
}

test sm-serr-the-stanza-the-stream-ended-over-is-not-replayed {a stream error over a stanza: the one written last is dropped and told with the condition, the one before it is replayed once, and dropped too when the same error comes with it still out} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg forged]
    rig::wire
    serr invalid-from "Improper 'from' attribute"
    set out [list [refused_of [rig::events]] [rig::st unacked]]
    redial_fresh 100
    set w [rig::wire]
    lappend out [string match *id='m1'* $w] [string match *id='forged'* $w] [rig::st unacked]
    tacky::xmpp::session::send $S [rig::msg m3]
    rig::events
    serr invalid-from
    lappend out [refused_of [rig::events]] [rig::st unacked]
    rig::wire
    redial_fresh 100
    set w [rig::wire]
    lappend out [string match *<message* $w] [rig::st unacked]
} -result {{{forged invalid-from 0 {stream error: invalid-from: Improper 'from' attribute}}} 1 1 0 1 {{m1 invalid-from 0 {stream error: invalid-from}} {m3 invalid-from 0 {stream error: invalid-from}}} 0 0 0}

test sm-serr-invalid-from-drops-the-foreign-from-alone {interop #24 C21.1: an <invalid-from/> that comes after more was written drops the stanza whose 'from' is not ours, not the one written last; the others are replayed and not struck, so a second error takes none of them} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    set forged [rig::msg forged]
    dict set forged attrs from nobody@elsewhere.test/x
    set mine [rig::msg m0]
    dict set mine attrs from [string toupper [tacky::xmpp::session::Get $S jid]]
    tacky::xmpp::session::send $S $mine
    tacky::xmpp::session::send $S $forged
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    rig::wire
    serr invalid-from
    set out [list [refused_of [rig::events]] [rig::st unacked]]
    redial_fresh 100
    set w [rig::wire]
    lappend out [string match *id='forged'* $w] [string match *id='m0'* $w] [string match *id='m1'* $w] [string match *id='m2'* $w]
    rig::events
    serr policy-violation
    lappend out [refused_of [rig::events]]
} -result {{{forged invalid-from 0 {stream error: invalid-from}}} 3 0 1 1 1 {{m2 policy-violation 0 {stream error: policy-violation}}}}

test sm-serr-a-later-error-drops-only-the-last {after a replay the server acknowledged, a later stream error over a stanza drops only the one written last and replays the rest once} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg bad]
    serr policy-violation
    redial_fresh 100
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    tacky::xmpp::session::send $S [rig::msg m2]
    tacky::xmpp::session::send $S [rig::msg m3]
    rig::events
    serr policy-violation
    list [refused_of [rig::events]] [rig::st unacked]
} -result {{{m3 policy-violation 0 {stream error: policy-violation}}} 1}

test sm-serr-other-conditions-keep-the-queue {a stream error that says nothing of a stanza (a shutdown) drops nothing: the whole queue is replayed} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    serr system-shutdown
    set out [list [refused_of [rig::events]]]
    redial_fresh 100
    set w [rig::wire]
    lappend out [regexp {id='m1'.*id='m2'} $w]
} -result {{} 1}

test sm-serr-unacked-queue-policy-violation-keeps-the-queue {a policy-violation over the server's own queue to us ("Too many unacked stanzas") names no stanza of ours: nothing is dropped, the whole queue is replayed} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    serr policy-violation "Too many unacked stanzas"
    set out [list [refused_of [rig::events]]]
    redial_fresh 100
    set w [rig::wire]
    lappend out [regexp {id='m1'.*id='m2'} $w]
} -result {{} 1}

test sm-serr-the-backoff-grows-across-the-same-stream-error {the same stream error again soon after each bind: the waits climb the backoff instead of starting over at every bind, and the instant-failure cap does not shorten them, nor does another condition; a stream that outlived the settle time starts over} -body {
    set S [ready -autoreconnect 1 -backoff {100 200 6000 9000} -ping-interval 0]
    set out {}
    serr policy-violation
    set evs [rig::notable]
    lappend out [retry_of $evs] [rig::st attempt]
    redial_fresh 100
    rig::events
    serr policy-violation
    lappend out [retry_of [rig::notable]] [rig::st attempt]
    redial_fresh 200
    rig::events
    serr policy-violation
    lappend out [retry_of [rig::notable]] [rig::st attempt]
    redial_fresh 6000
    rig::events
    # Another condition: the streak holds all the same.
    serr not-well-formed
    lappend out [retry_of [rig::notable]]
    redial_fresh 9000
    rig::events
    # The same one again, but after the stream stood for a minute.
    rig::advance 60000
    rig::events
    serr not-well-formed
    lappend out [retry_of [rig::notable]]
} -result {100 1 200 2 6000 3 9000 100}

test sm-the-backoff-grows-across-drops-right-after-the-bind {a server that binds and then drops the connection without a stream error, again and again: the waits climb the backoff instead of starting over at every bind; a stream that stood past the settle time starts over (the review's A-L3)} -body {
    set S [ready -autoreconnect 1 -backoff {100 200 6000 9000} -ping-interval 0]
    set out {}
    drop
    lappend out [retry_of [rig::notable]]
    redial_fresh 100
    rig::events
    drop
    lappend out [retry_of [rig::notable]]
    redial_fresh 200
    rig::events
    drop
    lappend out [retry_of [rig::notable]]
    redial_fresh 6000
    rig::events
    rig::advance 60000
    rig::events
    drop
    lappend out [retry_of [rig::notable]]
} -result {100 200 6000 100}

test sm-the-backoff-grows-whatever-ends-the-stream-after-the-bind {a server that binds and then ends the stream each time a different way (a drop, a stream error, another one): the waits climb the backoff all the same instead of starting over whenever the condition changes (audit 2026-12-07 B3)} -body {
    set S [ready -autoreconnect 1 -backoff {100 200 6000 9000} -ping-interval 0]
    set out {}
    drop
    lappend out [retry_of [rig::notable]]
    redial_fresh 100
    rig::events
    serr policy-violation
    lappend out [retry_of [rig::notable]]
    redial_fresh 200
    rig::events
    drop
    lappend out [retry_of [rig::notable]]
    redial_fresh 6000
    rig::events
    serr not-well-formed
    lappend out [retry_of [rig::notable]]
} -result {100 200 6000 9000}

# -- elements that are no stanza ------------------------------------------------------

test sm-serr-a-console-element-is-no-stanza {a top-level element that is no stanza (a console's own) is written but not counted, not kept and not replayed: the server's h counts the message alone} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [dict create tag interop-unknown-element ns jabber:client attrs {} body {} tail {} children {}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [rig::msg m2]
    set w [rig::wire]
    set out [list [string match *<interop-unknown-element* $w] [rig::st unacked]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='1'/>"
    lappend out [acked_ids [rig::events]] [rig::st unacked]
    drop
    redial_fresh 100
    set w [rig::wire]
    lappend out [string match *interop-unknown-element* $w] [string match *id='m2'* $w]
} -result {1 2 m1 1 0 1}

test sm-serr-over-a-console-element-drops-no-stanza {a stream error over a console's element written last (Prosody's unsupported-stanza-type) drops no message: the one before it is replayed} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg m1]
    tacky::xmpp::session::send $S [dict create tag interop-unknown-element ns jabber:client attrs {} body {} tail {} children {}]
    serr unsupported-stanza-type
    set out [list [refused_of [rig::events]]]
    redial_fresh 100
    set w [rig::wire]
    lappend out [string match *id='m1'* $w] [string match *interop-unknown-element* $w]
} -result {{} 1 0}

# -- A stanza the core refused over a parser cap (reader audit 2026-11-07) ------

# The stub of a skipped stanza: what tacky-core's new_stream reader hands
# back for a stanza over a cap (stream/xml.rs NS_REFUSED).
proc stub {id {cap depth}} {
    rig::el "<message from='you@example.test/p' id='$id'><refused xmlns='https://ns.another.im/refused/0' cap='$cap'/></message>"
}

test sm-skip-a-stub-is-counted-acked-and-not-delivered {a stub the core hands back for an over-cap stanza is no stanza for the host: counted, taken as handled and durable when all before it is, so an <r/> is answered past it; the stanza behind it is delivered with the count that includes it} -body {
    set S [ready]
    in m1
    set h1 [ev_h [rig::events]]
    tacky::xmpp::session::handled $S 1
    tacky::xmpp::session::durable $S
    rig::wire
    stub p1
    set evs [rig::notable]
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    set w [rig::wire]
    in m2
    list $h1 [llength $evs] $w [ev_h [rig::events]]
} -result {1 0 {<a xmlns='urn:xmpp:sm:3' h='2'/>} 3}

test sm-skip-a-stub-of-an-answer-fails-the-request {a stub of an iq's answer reaches the host as an error answer to the same request, counted as any stanza; a stub of a request does not} -body {
    set S [ready]
    foreach {type id} {result q1 get q2} {
        rig::el "<iq type='$type' from='you@example.test' id='$id'><refused xmlns='https://ns.another.im/refused/0' cap='bytes'/></iq>"
    }
    set out [lmap ev [rig::events] {
        if {[dict get $ev type] ne "stanza"} continue
        set n [dict get $ev node]
        list [dict get $ev h] [xsearch $n -get @id] [xsearch $n -get @type] [xsearch $n -get @from] \
            [xsearch $n error * -gather tag] [xsearch $n error -get @type]
    }]
    in m3
    list $out [ev_h [rig::events]]
} -result {{{1 q1 error you@example.test {resource-constraint text} wait}} 3}

test sm-skip-a-stub-behind-unhandled-stanzas-waits-for-them {a stub behind a stanza the host has not stored is not acked ahead of it; the host's handled of the stanza after the stub covers both} -body {
    set S [ready]
    in m1
    stub p1
    in m2
    set hs [ev_h [rig::events]]
    rig::el "<r xmlns='urn:xmpp:sm:3'/>"
    set w1 [rig::wire]
    tacky::xmpp::session::handled $S [lindex $hs end]
    tacky::xmpp::session::durable $S
    list $hs $w1 [rig::wire]
} -result {{1 3} {<a xmlns='urn:xmpp:sm:3' h='0'/>} {<a xmlns='urn:xmpp:sm:3' h='3'/>}}

test sm-skip-oversize-is-not-resumed {the core refused a stanza too large to skip (CLOSED oversize: past the 16 MiB ceiling, or a token over 1 MiB): the next connection binds afresh rather than resume, so the server does not replay it} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    mockstream::Deliver [rig::h] closed [dict create reason oversize text "a stanza over the 16777216-byte ceiling, past which it is not skipped"]
    rig::drain
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    rig::advance 100
    rig::open
    rig::login
    set w [rig::wire]
    list [llength [lsearch -all -glob $logs "*does not resume*"]] [string match *<resume* $w] [string match *<enable* $w]
} -result {1 0 1}

# -- XEP-0198 1.6.3 conformance (r13 lane SM) ----------------------------------------

# The log lines since the last call.
proc logs {} { lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} } }
# Where the live handle was told to dial: {host port direct_tls}.
proc dialled {} {
    set c [mockstream::config [rig::h]]
    list [dict getdef $c host ""] [dict getdef $c port ""] [dict getdef $c direct_tls ""]
}
# The dial the session made itself (a reconnect), opened and logged in.
proc reopen {} {
    set h [rig::h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h
    mockstream::header $h
    rig::drain
    rig::login
}

test sm-location-a-fresh-session-forgets-it {a refused resume binds afresh: the location of the old id goes with it, and the new <enabled/> naming none leaves the configured endpoint} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    set ::rig::Server(location) other.example.test
    rig::connect
    rig::events; rig::wire
    drop
    rig::advance 100
    set ::rig::Server(location) ""
    set ::rig::Server(resume) failed
    reopen
    set fresh [string match *<enable* [rig::wire]]
    set ::rig::Server(resume) resumed
    drop
    rig::advance 100
    list $fresh [dialled]
} -result {1 {127.0.0.1 1 0}}

test sm-location-a-malformed-one-is-ignored {a location that is no host, host:port or [IPv6]:port is not followed} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    set ::rig::Server(location) {2001:db8::7:5223}
    rig::connect
    rig::events; rig::wire
    drop
    rig::advance 100
    dialled
} -result {127.0.0.1 1 0}

test sm-location-not-for-a-websocket-endpoint {a location names a host, not a URL: a session configured with a WebSocket URL resumes there} -body {
    set S [rig::new -autoreconnect 1 -backoff {100} -url wss://example.test/xmpp-websocket]
    set ::rig::Server(location) other.example.test
    rig::connect
    rig::events; rig::wire
    drop
    rig::advance 100
    dict getdef [mockstream::config [rig::h]] url ""
} -result wss://example.test/xmpp-websocket

test sm-id-over-4000-bytes-is-not-kept {§5: an SM-ID over 4000 bytes is not held: the stream runs, the next connection binds afresh, the log says why} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    set ::rig::Server(sid) [string repeat x 4001]
    rig::connect
    set l [logs]
    rig::wire
    set ok [list [rig::st ready] [rig::st sm_enabled] [rig::st resumable]]
    drop
    rig::advance 100
    reopen
    set w [rig::wire]
    list $ok [llength [lsearch -all -glob $l "*longer than XEP-0198's 4000 bytes*"]] \
        [string match *<resume* $w] [string match *<enable* $w]
} -result {{1 1 0} 1 0 1}

test sm-id-of-4000-bytes-is-kept {an SM-ID of exactly 4000 bytes is resumed} -body {
    set S [rig::new -autoreconnect 1 -backoff {100}]
    set ::rig::Server(sid) [string repeat x 4000]
    rig::connect
    rig::events; rig::wire
    drop
    rig::advance 100
    reopen
    list [string match *<resume* [rig::wire]] [rig::st ready]
} -result {1 1}

test sm-close-acks-what-is-durable-first {§4: a graceful close sends an <a/> with what the host made durable right before the footer} -body {
    set S [ready]
    in a; in b
    rig::events
    tacky::xmpp::session::handled $S 2
    tacky::xmpp::session::durable $S
    rig::wire
    tacky::xmpp::session::close $S
    rig::wire
} -match glob -result {<a xmlns='urn:xmpp:sm:3' h='2'/>*}

test sm-close-acks-nothing-not-durable {the <a/> before the close carries the durable count, not what was received} -body {
    set S [ready]
    in a; in b
    rig::events
    tacky::xmpp::session::handled $S 2
    rig::wire
    tacky::xmpp::session::close $S
    rig::wire
} -match glob -result {<a xmlns='urn:xmpp:sm:3' h='0'/>*}

test sm-close-without-sm-sends-no-ack {a stream without stream management closes with no <a/>} -body {
    set S [rig::new]
    set ::rig::Server(enabled) 0
    rig::connect
    rig::events; rig::wire
    tacky::xmpp::session::close $S
    string match *<a\ * [rig::wire]
} -result 0

test sm-failed-enable-logs-its-condition {§6: the condition of a refused <enable/> is in the log} -body {
    set S [rig::new]
    set ::rig::Server(enabled) 0
    set ::rig::Server(failed_cond) unexpected-request
    rig::connect
    lsearch -inline -glob [logs] "*refused stream management*"
} -result {the server refused stream management (unexpected-request): going on without it}

test sm-failed-resume-logs-its-condition {§5: a resume refused with <item-not-found/> says so in the log, and binds afresh} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    drop
    rig::advance 100
    set ::rig::Server(resume) failed
    set ::rig::Server(failed_cond) item-not-found
    reopen
    list [lsearch -inline -glob [logs] "*refused the resume*"] [rig::st ready]
} -result {{the server refused the resume (item-not-found): a fresh session} 1}

test sm-enabled-resume-one-is-true {§3: resume='1' is true as 'true' is (xs:boolean), resume='0' false} -body {
    set out {}
    foreach v {1 0} {
        set S [rig::new -autoreconnect 1 -backoff {100}]
        set ::rig::Server(resume_attr) $v
        rig::connect
        rig::events; rig::wire
        lappend out [rig::st resumable]
    }
    set out
} -result {1 0}
