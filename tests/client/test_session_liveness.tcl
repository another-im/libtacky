# Liveness in the Tcl session (tacky/xmpp/session/liveness.tcl), over
# mock_stream.tcl on its virtual clock: the constants (R17), the watchdog,
# backoff, fast-failure cap, offline hold and hedges, probes under an
# SRTT-grown grace, the keepalive with and without stream management, the
# clock-jump detector and the redial at once (R18), and close and suspend
# (R20). The Tcl ports of the Rust session's session.rs tests (until 2026-10-07)
# (the_probe_grace_grows_with_the_round_trip_up_to_the_cap,
# the_probe_grace_falls_back_to_the_ack_timeout,
# a_wall_clock_far_ahead_of_the_monotonic_one_is_a_jump,
# the_watchdog_gives_every_dial_the_connect_timeout_and_keeps_the_resume_id,
# a_silent_probe_ends_the_link_after_the_grace_and_a_byte_answers_it,
# network_changed_probes_a_live_link_and_leaves_a_young_dial_alone,
# set_online_false_holds_offline_without_an_error_and_true_dials_at_once,
# away_only_the_first_instant_failures_get_the_short_wait,
# away_the_offline_hedge_is_long_and_coming_back_shortens_it,
# an_instant_failure_waits_at_most_the_fast_failure_wait,
# close_writes_the_footer_clears_the_queue_and_says_disconnected_once,
# a_clock_jump_while_connected_is_a_network_change,
# close_before_the_transport_opened_cuts_it_without_a_footer,
# one_probe_at_a_time_and_the_network_word_on_a_settled_session_is_nothing,
# without_stream_management_the_keepalive_pings_the_server,
# close_keeps_the_credential_and_ack_events,
# network_changed_redials_a_connected_stream_that_cannot_be_probed) and of
# runner.rs's liveness cases.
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
proc drop {{why gone}} { mockstream::closed [rig::h] eof $why; rig::drain }
# The soonest deadline the session is under, from now (the Rust session's
# Sleep); "" for none.
proc sleep {S} {
    set at [::tacky::xmpp::session::liveness::Deadline $S]
    if {$at eq ""} { return "" }
    return [expr {$at - [tacky::core::stream now]}]
}
# When the session's timer is next wanted, the wake check included.
proc wake {S} {
    set at [::tacky::xmpp::session::liveness::Soonest $S]
    if {$at eq ""} { return "" }
    return [expr {$at - [tacky::core::stream now]}]
}
proc first {type} {
    foreach e [rig::notable] { if {[dict get $e type] eq $type} { return $e } }
    return ""
}

# -- R17: the constants ------------------------------------------------------------

test live-r17-constants {the liveness numbers are the Rust session's} -body {
    namespace eval ::tacky::xmpp::session::liveness {
        list $PROBE_GRACE $PROBE_GRACE_MAX $WAKE_CHECK $OFFLINE_RETRY $OFFLINE_RETRY_AWAY \
            $FAST_FAILURE $FAST_FAILURE_WAIT $FAST_FAILURE_ATTEMPTS
    }
} -result {1000 10000 5000 60000 600000 2000 5000 3}

test live-r17-defaults {the configure defaults: connect 20 s, ack 60 s, probe grace 1 s, resume 5 s, ping 90 s, the backoff schedule, five redirects, 5,000 unacked, <r/> after 100 ms or 50 sends} -body {
    set S [rig::new]
    set c [::tacky::xmpp::session::Get $S config]
    set S2 [tacky::xmpp::session::open -command list]
    tacky::xmpp::session::configure $S2 -domain d
    set c [::tacky::xmpp::session::Get $S2 config]
    tacky::xmpp::session::destroy $S2
    list [dict get $c -connect-timeout] [dict get $c -ack-timeout] [dict get $c -probe-grace] \
        [dict get $c -resume-timeout] [dict get $c -ping-interval] [dict get $c -backoff] \
        $::tacky::xmpp::session::stream::MAX_REDIRECTS $::tacky::xmpp::session::sm::MAX_UNACKED \
        $::tacky::xmpp::session::sm::R_DELAY $::tacky::xmpp::session::sm::R_BATCH
} -result {20000 60000 1000 5000 90000 {1000 2000 3000 5000 10000 15000 30000} 5 5000 100 50}

test live-r17-grace-grows-with-the-round-trip {a fast link keeps the floor; three round trips when longer; capped at 10 s; the EWMA takes 1/8 of each sample} -body {
    set S [rig::new]
    set g {}
    ::tacky::xmpp::session::Dset $S liveness srtt 100
    lappend g [::tacky::xmpp::session::liveness::Grace $S]
    ::tacky::xmpp::session::Dset $S liveness srtt 2000
    lappend g [::tacky::xmpp::session::liveness::Grace $S]
    ::tacky::xmpp::session::Dset $S liveness srtt 5000
    lappend g [::tacky::xmpp::session::liveness::Grace $S]
    ::tacky::xmpp::session::Dset $S liveness srtt ""
    ::tacky::xmpp::session::liveness::NoteRtt $S 800
    lappend g [::tacky::xmpp::session::Dget $S liveness srtt]
    ::tacky::xmpp::session::liveness::NoteRtt $S 0
    lappend g [::tacky::xmpp::session::Dget $S liveness srtt]
} -result {1000 6000 10000 800 700}

test live-r17-grace-falls-back-to-the-ack-timeout {a probe grace of 0 is the ack timeout} -body {
    set S [rig::new -probe-grace 0 -ack-timeout 60000]
    ::tacky::xmpp::session::liveness::Grace $S
} -result 60000

# The user, 2026-10-29: with a large upload running the app kept
# "reconnecting". The keepalive and the network_changed of every return to
# the front probe with the idle grace, a second, and the probe waited behind
# the upload's bytes on the phone's uplink.
test live-r17-grace-while-a-file-moves {while tacky::http moves a file the grace is 20 s at least; idle again, the floor} -body {
    set S [rig::new]
    set ::live_busy 1
    set ::tacky::xmpp::session::liveness::BusyCmd {apply {{} { return $::live_busy }}}
    try {
        set g [::tacky::xmpp::session::liveness::Grace $S]
        ::tacky::xmpp::session::Dset $S liveness srtt 5000
        lappend g [::tacky::xmpp::session::liveness::Grace $S]
        set ::live_busy 0
        ::tacky::xmpp::session::Dset $S liveness srtt ""
        lappend g [::tacky::xmpp::session::liveness::Grace $S]
    } finally {
        set ::tacky::xmpp::session::liveness::BusyCmd {}
    }
} -result {20000 20000 1000}

test live-r17-grace-while-a-file-moves-keeps-under-the-ack-timeout {the grace of a busy link never passes the ack timeout} -body {
    set S [rig::new -ack-timeout 15000]
    set ::tacky::xmpp::session::liveness::BusyCmd {apply {{} { return 1 }}}
    try {
        ::tacky::xmpp::session::liveness::Grace $S
    } finally {
        set ::tacky::xmpp::session::liveness::BusyCmd {}
    }
} -result 15000

test live-r17-a-probe-during-an-upload-is-not-a-dead-link {a keepalive probe sent while a file moves is not given up after the idle grace, and its late answer keeps the link} -body {
    set S [ready -autoreconnect 1 -backoff {20000} -ping-interval 300 -probe-grace 200]
    set ::tacky::xmpp::session::liveness::BusyCmd {apply {{} { return 1 }}}
    try {
        rig::advance 300
        set out [list [rig::wire]]
        rig::advance 5000
        lappend out [rig::st state]
        rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
        rig::events
        rig::advance 100
        lappend out [rig::st state]
    } finally {
        set ::tacky::xmpp::session::liveness::BusyCmd {}
    }
} -result {{<r xmlns='urn:xmpp:sm:3'/>} connected connected}

test live-r17-fast-failure-cap {an instant failure waits at most 5 s; a dial that took its time waits the backoff entry out} -body {
    set S [rig::new -autoreconnect 1 -backoff {30000}]
    tacky::xmpp::session::connect $S
    rig::events
    drop refused
    set e [first conn_error]
    set out [list [dict get $e retry_in_ms] [rig::st attempt]]
    rig::advance 5000
    rig::advance 2000
    rig::events
    drop reset
    lappend out [dict get [first conn_error] retry_in_ms]
} -result {5000 1 30000}

test live-r17-away-only-the-first-instant-failures-are-short {while the user is away, only the first three instant failures get the short wait} -body {
    set S [rig::new -autoreconnect 1 -backoff {30000}]
    tacky::xmpp::session::active $S 0
    tacky::xmpp::session::connect $S
    rig::events
    set waits {}
    for {set i 0} {$i < 5} {incr i} {
        drop "no address"
        set w [dict get [first conn_error] retry_in_ms]
        lappend waits $w
        rig::advance $w
    }
    set waits
} -result {5000 5000 5000 30000 30000}

test live-r17-in-front-the-instant-failures-cap-grows {in front, instant failures in a row wait 5 s three times, then the cap doubles each attempt until the backoff entry is shorter: no refused port dialled every 5 s for ever (PA2 M5)} -body {
    set S [rig::new -autoreconnect 1 -backoff {30000}]
    tacky::xmpp::session::connect $S
    rig::events
    set waits {}
    for {set i 0} {$i < 7} {incr i} {
        drop refused
        set w [dict get [first conn_error] retry_in_ms]
        lappend waits $w
        rig::advance $w
    }
    set waits
} -result {5000 5000 5000 10000 20000 30000 30000}

test live-r17-the-backoff-is-jittered-within-each-entry {with the real draw every wait lies between its entry and half as much again, the instant-failure cap included, and the waits of many sessions are not all one number (RFC 6120 §3.3, PA2 M5)} -body {
    set ::tacky::xmpp::session::liveness::DrawCmd {}
    set waits {}
    for {set n 0} {$n < 20} {incr n} {
        set S [ready -autoreconnect 1 -backoff {1000 4000}]
        rig::advance 3000
        drop
        lappend waits [dict get [first conn_error] retry_in_ms]
        rig::advance 4000
        drop refused
        lappend waits [dict get [first conn_error] retry_in_ms]
    }
    set bad {}
    foreach {a b} $waits {
        if {$a < 1000 || $a > 1500 || $b < 4000 || $b > 6000} { lappend bad $a $b }
    }
    list $bad [expr {[llength [lsort -unique $waits]] > 4}]
} -cleanup {
    set ::tacky::xmpp::session::liveness::DrawCmd ::mockstream::Draw
} -result {{} 1}

test live-r17-a-system-shutdown-spreads-the-redial {after a server's <system-shutdown/> the wait is the entry's draw and up to 20 s more, so a server's users do not all come back in the same second (RFC 6120 §3.3, PA2 M5)} -body {
    set ::tacky::xmpp::session::liveness::DrawCmd {}
    set waits {}
    for {set n 0} {$n < 20} {incr n} {
        set S [ready -autoreconnect 1 -backoff {1000}]
        rig::advance 3000
        rig::el "<stream:error><system-shutdown xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
        lappend waits [dict get [first conn_error] retry_in_ms]
    }
    set ::tacky::xmpp::session::liveness::DrawCmd {apply {{max} { return $max }}}
    set S [ready -autoreconnect 1 -backoff {1000}]
    rig::advance 3000
    rig::el "<stream:error><system-shutdown xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
    set most [dict get [first conn_error] retry_in_ms]
    list [lmap w $waits { expr {$w < 1000 || $w > 21500 ? $w : [continue]} }] \
        [expr {[tcl::mathfunc::max {*}$waits] > 1500}] $most
} -cleanup {
    set ::tacky::xmpp::session::liveness::DrawCmd ::mockstream::Draw
} -result {{} 1 21500}

test live-r17-backoff-walks-the-schedule {each failure takes the next entry, the last repeating; Ready starts it over} -body {
    set S [ready -autoreconnect 1 -backoff {100 200 300}]
    set waits {}
    for {set i 0} {$i < 4} {incr i} {
        rig::advance 3000
        drop
        set w [dict get [first conn_error] retry_in_ms]
        lappend waits $w [rig::st attempt]
        rig::advance $w
    }
    rig::open
    rig::login
    lappend waits [rig::st attempt]
} -result {100 1 200 2 300 3 300 4 0}

# -- R18: the watchdog, probes, the network ------------------------------------------

test live-r18-the-watchdog-gives-every-dial-the-connect-timeout {a dial that goes nowhere ends at the connect timeout; with a resume id held the id is kept} -body {
    set S [rig::new -connect-timeout 300]
    tacky::xmpp::session::connect $S
    set out [sleep $S]
    rig::events
    rig::advance 299
    lappend out [rig::st state]
    rig::events
    rig::advance 1
    set evs [rig::notable]
    lappend out [dict get [lindex $evs 0] reason] [dict get [lindex $evs 1] state]
    set S [ready -connect-timeout 300 -resume-timeout 50]
    tacky::xmpp::session::suspend $S
    lappend out [rig::st resumable]
    tacky::xmpp::session::connect $S
    lappend out [sleep $S]
    rig::events
    rig::advance 300
    lappend out [dict get [first disconnected] reason] [rig::st resumable]
} -result {300 connecting {connect timed out after 300ms} disconnected 1 300 {connect timed out after 300ms (the resume id is kept)} 1}

test live-r18-a-silent-probe-redials-at-once {the keepalive probe answered by a stanza resets it; the next measured a round trip and waits three of them; unanswered, the link ends, `connecting` is said and the backoff is not waited} -body {
    set S [ready -autoreconnect 1 -backoff {20000} -ping-interval 300 -probe-grace 200]
    set out [sleep $S]
    rig::advance 300
    lappend out [rig::wire] [sleep $S]
    rig::advance 100
    rig::el "<message from='you@example.test/p' id='x'/>"
    rig::events
    lappend out [sleep $S]
    rig::advance 300
    lappend out [rig::wire] [sleep $S]
    rig::events
    rig::advance 300
    set evs [rig::notable]
    set e [lindex $evs 0]
    lappend out [dict get $e type] [string match *probe* [dict get $e reason]] [dict get $e retry_in_ms] \
        [dict get [lindex $evs 1] state] [rig::st resumable] [rig::st state] \
        [expr {[mockstream::last] ne ""}]
} -result {300 {<r xmlns='urn:xmpp:sm:3'/>} 200 300 {<r xmlns='urn:xmpp:sm:3'/>} 300 conn_error 1 0 connecting 1 connecting 1}

test live-r18-network-changed-probes-and-spares-a-young-dial {a dial just made is left alone; an old one is restarted; a live link is probed and an answered probe keeps it} -body {
    set S [rig::new -resume-timeout 600]
    tacky::xmpp::session::connect $S
    set h1 [rig::h]
    set out [tacky::xmpp::session::network_changed $S]
    rig::advance 600
    lappend out [tacky::xmpp::session::network_changed $S] [expr {[rig::h] ne $h1}]
    rig::open
    rig::login
    rig::events; rig::wire
    lappend out [tacky::xmpp::session::network_changed $S] [rig::wire]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    rig::advance 1100
    lappend out [rig::st state]
} -result {0 1 1 1 {<r xmlns='urn:xmpp:sm:3'/>} connected}

test live-r18-network-changed-pings-a-stream-without-sm {a connected stream without stream management is probed with a ping to the server rather than dialled again: the server's answer keeps the link (and confirms what was sent before the ping); a second probe meanwhile sends nothing; the next, unanswered, ends the link as a silent <r/> would} -body {
    set S [rig::new -autoreconnect 1 -backoff {20000} -probe-grace 200]
    rig::connect "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    set out [list [rig::st state] [rig::st sm_enabled]]
    rig::events; rig::wire
    set h1 [rig::h]
    tacky::xmpp::session::send $S {tag message ns jabber:client attrs {to you@example.test id m1} body {} tail {} children {}}
    lappend out [tacky::xmpp::session::network_changed $S] [rig::wire] [rig::states] [expr {[rig::h] eq $h1}] \
        [tacky::xmpp::session::network_changed $S] [rig::wire]
    rig::el "<iq type='result' id='tacky-confirm-1'/>"
    rig::advance 200
    set acked [lsearch -inline -index 1 [rig::notable] acked]
    lappend out [rig::st state] [expr {$acked ne "" && [lmap n [dict get $acked stanzas] {dict get $n attrs id}] eq "m1"}]
    rig::events
    lappend out [tacky::xmpp::session::online $S 0] [rig::wire]
    rig::advance 200
    lappend out [rig::states] [rig::st state]
} -result {connected 0 1 {<message xmlns='jabber:client' id='m1' to='you@example.test'/><iq xmlns='jabber:client' id='tacky-confirm-1' type='get'><ping xmlns='urn:xmpp:ping'/></iq>} {} 1 1 {} connected 1 1 {<iq xmlns='jabber:client' id='tacky-confirm-2' type='get'><ping xmlns='urn:xmpp:ping'/></iq>} offline offline}

# 2026-11-03: a phone's shell said "network changed" twice within half a
# second over a live stream.
test live-r18-two-network-words-one-probe-and-a-resume {two network changes 500 ms apart on a live stream: one <r/>; unanswered within the grace, the redial is at once and resumes} -body {
    set S [ready -autoreconnect 1 -backoff {20000} -probe-grace 1000]
    tacky::xmpp::session::network_changed $S
    rig::advance 500
    tacky::xmpp::session::network_changed $S
    set out [list [rig::count [rig::wire] {<r xmlns}]]
    rig::advance 500
    lappend out [rig::st state]
    rig::events
    set h [rig::h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h {}
    mockstream::header $h {}
    rig::drain
    rig::login
    set w [rig::wire]
    lappend out [string match *<resume* $w] [dict get [first ready] resumed]
} -result {1 connecting 1 1}

test live-r18-one-probe-at-a-time {nothing to do while disconnected; online already; one probe out at a time; nothing while suspended or twice suspended} -body {
    set S [rig::new]
    set out [list [tacky::xmpp::session::network_changed $S] [tacky::xmpp::session::online $S 1]]
    rig::connect
    rig::wire
    lappend out [tacky::xmpp::session::online $S 1] [tacky::xmpp::session::network_changed $S] [rig::wire] \
        [tacky::xmpp::session::network_changed $S] [rig::wire]
    tacky::xmpp::session::suspend $S
    lappend out [tacky::xmpp::session::network_changed $S] [tacky::xmpp::session::suspend $S]
} -result {0 0 0 1 {<r xmlns='urn:xmpp:sm:3'/>} 1 {} 0 0}

test live-r18-any-byte-answers-a-probe {a probe answered by any inbound element, not only <a/>, keeps the link} -body {
    set S [ready -probe-grace 200]
    tacky::xmpp::session::network_changed $S
    rig::advance 150
    rig::el "<presence from='you@example.test/p'/>"
    rig::advance 200
    rig::st state
} -result connected

# 2026-11-03: a dead socket's probe "answered" by the backlog the core had
# read before the network went; the rig's frozen link (deadlink-001) stayed
# connected under it.
test live-r18-a-backlog-read-before-the-probe-answers-nothing {an element the core read before the probe went out does not answer it; one read after does} -body {
    set S [ready -autoreconnect 1 -backoff {20000} -probe-grace 1000]
    mockstream::bytes [rig::h]
    rig::advance 10
    tacky::xmpp::session::network_changed $S
    rig::el "<presence from='you@example.test/p'/>"
    rig::advance 1000
    set out [list [rig::st state]]
    rig::events
    set h [rig::h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h {}
    mockstream::header $h {}
    rig::drain
    rig::login
    rig::events
    rig::advance 10
    tacky::xmpp::session::network_changed $S
    rig::advance 10
    mockstream::bytes [rig::h]
    rig::el "<presence from='you@example.test/p'/>"
    rig::advance 1000
    lappend out [rig::st state]
} -result {connecting connected}

test live-r18-offline-holds-without-error {online 0 turns a waiting session into offline, no conn_error, no attempt, the hedge dial 5 s on (a resume id is held); its failure stays offline; online 1 dials at once} -body {
    set S [ready -autoreconnect 1 -backoff {30000}]
    drop
    set out [list [rig::st state] [rig::st attempt]]
    rig::events
    lappend out [tacky::xmpp::session::online $S 0] [rig::types] [rig::st state] [rig::st attempt] \
        [rig::st retry_in_ms] [rig::st resumable] [sleep $S]
    rig::advance 5000
    lappend out [rig::states]
    drop "no route"
    lappend out [rig::states] [rig::st attempt]
    lappend out [tacky::xmpp::session::online $S 1] [rig::states]
} -result {waiting 1 1 state offline 0 {} 1 5000 connecting offline 0 1 connecting}

test live-r18-offline-on-a-live-link-probes {online 0 on a connected stream probes it; silent, it ends into offline} -body {
    set S [ready -autoreconnect 1 -probe-grace 200]
    set out [tacky::xmpp::session::online $S 0]
    lappend out [rig::wire]
    rig::events
    rig::advance 200
    lappend out [rig::states]
} -result {1 {<r xmlns='urn:xmpp:sm:3'/>} offline}

test live-r18-away-the-hedge-is-long {away with no resume id, the offline hedge is ten minutes; back in front it comes down to one} -body {
    set S [ready -autoreconnect 1 -sm 0]
    tacky::xmpp::session::active $S 0
    drop
    rig::events
    tacky::xmpp::session::online $S 0
    set out [list [rig::st state] [sleep $S]]
    tacky::xmpp::session::active $S 1
    lappend out [sleep $S]
} -result {offline 600000 60000}

# 2026-11-03, an Android phone: "no network" while its socket lived and
# "network back" 17-21 s late, and the hold's own dial ten minutes on,
# away: a resume the server held for five minutes was a fresh bind and the
# whole catch-up whenever the host's word came too late.
proc hedges {S n} {
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        set d [sleep $S]
        lappend out $d
        rig::advance $d
        if {[rig::st state] ne "connecting"} { lappend out [rig::st state]; break }
        drop "no route"
    }
    return $out
}

test live-hold-hedges-come-sooner-with-a-resume-id {away, an offline hold with a resume id hedges at 5, 10, 20 and then every 60 s, each dial one that would resume} -body {
    set S [ready -autoreconnect 1]
    tacky::xmpp::session::active $S 0
    drop
    tacky::xmpp::session::online $S 0
    rig::events
    set out [hedges $S 5]
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    lappend out [llength [lsearch -all -glob $logs "dialling*a resume id is held"]] [rig::st state]
} -result {5000 10000 20000 60000 60000 5 offline}

test live-hold-a-hedge-that-reaches-the-server-resumes {a hedge dial that finds the network the host said was gone resumes the session, and the next hold starts its schedule over} -body {
    set S [ready -autoreconnect 1]
    tacky::xmpp::session::online $S 0
    rig::advance 1000
    rig::events
    set out [list [rig::st state] [sleep $S]]
    rig::advance 5000
    set h [rig::h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h {}
    mockstream::header $h {}
    rig::drain
    rig::login
    set ready [first ready]
    lappend out [rig::st state] [dict get $ready resumed]
    rig::advance 1000
    drop
    rig::events
    lappend out [rig::st state] [sleep $S]
} -result {offline 5000 connected 1 offline 5000}

test live-hold-past-the-servers-window-the-long-hedge {the hold's short hedges stop at the resumption time the server's <enabled max/> named; the long hedge follows} -body {
    set S [rig::new -autoreconnect 1]
    set ::rig::Server(max) 30
    rig::connect
    rig::events
    tacky::xmpp::session::active $S 0
    drop
    tacky::xmpp::session::online $S 0
    rig::events
    hedges $S 4
} -result {5000 10000 20000 600000}

test live-hold-without-a-resume-id-the-long-hedge {no resume id (the server enabled stream management without resumption): the offline hedge is the minute it was} -body {
    set S [rig::new -autoreconnect 1]
    set ::rig::Server(enabled) 0
    rig::connect
    rig::events
    drop
    tacky::xmpp::session::online $S 0
    rig::events
    list [rig::st resumable] [sleep $S]
} -result {0 60000}

test live-hold-network-back-starts-over {the host's "network back" ends the hold: the redial is at once, and a later hold hedges from 5 s again} -body {
    set S [ready -autoreconnect 1]
    drop
    tacky::xmpp::session::online $S 0
    rig::events
    set out [hedges $S 2]
    lappend out [tacky::xmpp::session::online $S 1] [rig::st state]
    drop "no route"
    tacky::xmpp::session::online $S 0
    lappend out [sleep $S]
} -result {5000 10000 1 connecting 5000}

test live-r18-a-clock-jump-is-a-network-change {the wall clock an hour ahead of the monotonic one on a tick: the process slept, and the socket is probed} -body {
    set S [ready]
    mockstream::wall 3600000
    rig::advance 1000
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    list [rig::wire] [llength [lsearch -all -glob $logs "the clock jumped*"]]
} -result {{<r xmlns='urn:xmpp:sm:3'/>} 1}

test live-r18-the-clock-jump-rule {the wake check: no jump while both clocks move together (ten minutes of timers), or when a look finds the wall clock just 10 s ahead of the monotonic one; one millisecond more is one; a clock set back is none} -body {
    set S [ready -ping-interval 0]
    set out {}
    foreach {wall mono} {0 1000 0 600000 10000 0 10001 0} {
        mockstream::wall $wall
        rig::advance $mono
        lappend out [string match *<r* [rig::wire]]
        rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    }
    mockstream::wall -3600000
    rig::advance 1000
    lappend out [string match *<r* [rig::wire]]
} -result {0 0 0 1 0}

test live-r18-a-sleep-is-seen-within-a-wake-check {an idle link whose only deadline is the keepalive 90 s away still looks every 5 s, so a sleep is probed within 5 s of the wake, not when the keepalive comes} -body {
    set S [ready]
    rig::advance 10000
    rig::wire
    set out [list [sleep $S] [wake $S]]
    mockstream::wall 3600000
    rig::advance 5000
    lappend out [rig::wire] [rig::st slept]
} -result {80000 5000 {<r xmlns='urn:xmpp:sm:3'/>} 1}

test live-r18-the-wake-check-runs-with-a-link-or-a-wait {the wake check is a deadline while a session has a link or waits to dial, none once it is closed or suspended} -body {
    set S [ready -autoreconnect 1 -backoff {60000}]
    rig::advance 10000
    set out [wake $S]
    drop
    lappend out [rig::st state] [wake $S]
    tacky::xmpp::session::close $S
    lappend out [wake $S]
    set S [ready]
    tacky::xmpp::session::suspend $S
    lappend out [rig::st state] [wake $S]
} -result {5000 waiting 5000 {} suspended {}}

test live-r18-no-wake-check-in-the-offline-hold {the offline hold has no wake check: its timer is the hedge's, and the host says when the network is back} -body {
    set S [ready -autoreconnect 1]
    drop
    tacky::xmpp::session::online $S 0
    rig::events
    hedges $S 2
    list [rig::st state] [sleep $S] [wake $S]
} -result {offline 20000 20000}

test live-r18-the-wake-check-is-long-while-away {while the host says the user is away (CSI inactive) the wake check comes every 30 s, on a link and in a wait; back in front it is 5 s again} -body {
    set S [ready -autoreconnect 1 -backoff {120000}]
    tacky::xmpp::session::active $S 0
    rig::advance 1000
    rig::wire
    set out [list [wake $S]]
    rig::advance 30000
    rig::wire
    lappend out [wake $S]
    drop
    lappend out [rig::st state] [wake $S]
    tacky::xmpp::session::active $S 1
    lappend out [wake $S]
} -result {30000 30000 waiting 30000 5000}

test live-r18-a-stall-is-no-sleep {an event loop that stalled for 20 s (both clocks moved alike) neither probes a link nor cuts a backoff short: the attempt count stands and the wait runs out on its own deadline} -body {
    set S [ready -autoreconnect 1 -backoff {1000 60000}]
    rig::advance 1000
    rig::wire
    # The timer comes 20 s late: a long page, a GC, a loaded machine.
    mockstream::jump 20000
    ::tacky::xmpp::session::liveness::TickAll
    set out [list [string match *<r* [rig::wire]] [rig::st slept]]
    drop
    rig::advance 1000
    rig::advance 2500
    mockstream::closed [rig::h] eof refused
    rig::drain
    lappend out [rig::st state] [rig::st attempt]
    mockstream::jump 20000
    ::tacky::xmpp::session::liveness::TickAll
    lappend out [rig::st state] [rig::st attempt]
} -result {0 0 waiting 2 waiting 2}

test live-r18-where-the-monotonic-clock-counts-sleep {on Windows the monotonic clock counts a sleep: a link is probed when a look finds over three wake periods gone on the wall clock; a wait is left to its deadline, which ran out through the sleep} -body {
    set ::tacky::xmpp::session::liveness::MONO_COUNTS_SLEEP 1
    set S [ready -ping-interval 0 -autoreconnect 1 -backoff {60000}]
    rig::advance 1000
    rig::wire
    mockstream::jump 15000
    ::tacky::xmpp::session::liveness::TickAll
    set out [list [string match *<r* [rig::wire]]]
    mockstream::jump 15001
    ::tacky::xmpp::session::liveness::TickAll
    lappend out [string match *<r* [rig::wire]]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    drop
    rig::advance 1000
    mockstream::jump 20000
    ::tacky::xmpp::session::liveness::TickAll
    lappend out [rig::st state] [rig::st attempt]
} -cleanup {
    set ::tacky::xmpp::session::liveness::MONO_COUNTS_SLEEP 0
} -result {0 1 waiting 1}

test live-r18-a-clock-jump-cuts-a-wait-short {a sleep during the backoff: the monotonic wait stood still, the wall clock did not; the next tick dials at once instead of waiting out the rest. Not in the offline hold: the host has said there is no network} -body {
    set S [ready -autoreconnect 1 -backoff {60000}]
    rig::advance 3000
    drop
    rig::advance 1000
    set out [list [rig::st state] [sleep $S]]
    rig::events
    mockstream::wall 3600000
    rig::advance 1000
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    lappend out [rig::st state] [rig::st attempt] [llength [lsearch -all -glob $logs "the clock jumped*"]]
    rig::open
    rig::login
    rig::events
    drop "no route"
    tacky::xmpp::session::online $S 0
    rig::advance 1000
    lappend out [rig::st state]
    rig::events
    mockstream::wall 3600000
    rig::advance 1000
    lappend out [rig::states] [rig::st state]
} -result {waiting 59000 connecting 0 1 offline {} offline}

test live-r18-no-clock-jump-in-a-wait-without-one {a wait with no tick before it to measure from (a first dial refused at once: the 5 s cap), and a wait whose clocks moved together, wait their whole length} -body {
    set S [rig::new -autoreconnect 1 -backoff {60000}]
    tacky::xmpp::session::connect $S
    mockstream::closed [rig::h] eof refused
    rig::drain
    rig::advance 1000
    set out [list [rig::st state]]
    rig::advance 3999
    lappend out [rig::st state]
    rig::advance 1
    lappend out [rig::st state]
    set S [ready -autoreconnect 1 -backoff {60000}]
    rig::advance 3000
    drop
    rig::advance 30000
    lappend out [rig::st state]
    rig::advance 30000
    lappend out [rig::st state]
} -result {waiting waiting connecting waiting connecting}

test live-r18-last-heard-stands-across-a-sleep {status says when the link was last heard; a read after the wall clock jumped (the process slept: the kernel's buffer, written before) moves it not, and says slept, until the probe's <a/> proves the link} -body {
    set S [ready]
    set out [list [expr {[rig::st last_heard_ms] > 0}] [rig::st slept]]
    rig::advance 1000
    rig::el "<message from='alice@example.com'><body>before</body></message>"
    set h1 [rig::st last_heard_ms]
    lappend out [expr {$h1 > 1700000000000}]
    # An hour passes for the wall clock alone, and the first thing after it
    # is a read, before any tick: not the server's word now.
    mockstream::wall 3600000
    rig::el "<message from='alice@example.com'><body>buffered</body></message>"
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] == $h1}]
    # The tick still sees the jump and probes; a read meanwhile moves nothing.
    rig::advance 1000
    lappend out [string match *<r* [rig::wire]]
    rig::el "<message from='alice@example.com'><body>more</body></message>"
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] == $h1}]
    # The <a/>: the link is there, and what comes now is its word.
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] > $h1}]
} -result {1 0 1 1 1 1 1 1 0 1}

test live-r18-last-heard-stands-when-the-tick-comes-first {the tick that finds the jump says slept too, so reads after it, before the probe is answered, move last heard no more than reads before it} -body {
    set S [ready]
    rig::advance 1000
    rig::el "<message from='alice@example.com'><body>before</body></message>"
    set h1 [rig::st last_heard_ms]
    mockstream::wall 3600000
    rig::advance 1000
    set out [list [string match *<r* [rig::wire]] [rig::st slept]]
    rig::el "<message from='alice@example.com'><body>buffered</body></message>"
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] == $h1}]
    rig::el "<a xmlns='urn:xmpp:sm:3' h='0'/>"
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] > $h1}]
} -result {1 1 1 1 0 1}

test live-r18-last-heard-after-a-sleep-the-link-did-not-survive {a link that dies after a sleep leaves last heard where it was before the sleep, and a new stream starts it afresh} -body {
    set S [rig::new -autoreconnect 1 -backoff {1000}]
    rig::connect
    rig::events; rig::wire
    rig::advance 1000
    rig::el "<message from='alice@example.com'><body>before</body></message>"
    set h1 [rig::st last_heard_ms]
    mockstream::wall 7200000
    rig::el "<message from='alice@example.com'><body>buffered</body></message>"
    drop
    set out [list [rig::st slept] [expr {[rig::st last_heard_ms] == $h1}]]
    rig::advance 1000
    rig::connect
    rig::events; rig::wire
    lappend out [rig::st slept] [expr {[rig::st last_heard_ms] > $h1}]
} -result {1 1 0 1}

test live-r18-keepalive-without-sm-pings {without stream management the keepalive is an XEP-0199 ping to the server under the same grace; another sender's answer is the host's; the server's is swallowed; silence ends the link} -body {
    set S [rig::new -autoreconnect 1 -backoff {20000} -ping-interval 300 -probe-grace 200]
    rig::connect "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
    rig::events; rig::wire
    set out [list [rig::st sm_enabled] [sleep $S]]
    rig::advance 300
    set ping [lindex [mockstream::take [rig::h]] 0]
    set id [dict get $ping attrs id]
    lappend out [dict get $ping attrs type] [dict get $ping attrs to] \
        [dict get [lindex [dict get $ping children] 0] ns] [sleep $S]
    rig::el "<iq type='result' id='$id' from='mallory@evil.test/x'/>"
    lappend out [llength [lsearch -all -index 1 [rig::notable] stanza]]
    rig::advance 300
    set ping [lindex [mockstream::take [rig::h]] 0]
    set id [dict get $ping attrs id]
    rig::el "<iq type='result' id='$id' from='example.test'/>"
    lappend out [llength [lsearch -all -index 1 [rig::notable] stanza]] [rig::st state]
    rig::advance 300
    rig::wire
    rig::events
    rig::advance 600
    set e [first conn_error]
    lappend out [string match *probe* [dict get $e reason]] [dict get $e retry_in_ms]
} -result {0 300 get example.test urn:xmpp:ping 200 1 0 connected 1 0}

test live-r18-keepalive-on-a-component-stream-pings-the-server-domain {a component stream with -ping-to idles past -ping-interval and pings from its domain to that server domain; an answer from anyone else, or with no from, is not the server's; the server's is swallowed; silence ends the link} -body {
    set S [rig::new -mode component -domain comp.example.test -password s -username {} \
        -port 5347 -ping-to example.test -autoreconnect 1 -backoff {20000} \
        -ping-interval 300 -probe-grace 200]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<handshake/>"
    rig::events; mockstream::take [rig::h]
    set out [list [sleep $S]]
    rig::advance 300
    set ping [lindex [mockstream::take [rig::h]] 0]
    set id [dict get $ping attrs id]
    lappend out [dict get $ping attrs type] [dict get $ping attrs from] [dict get $ping attrs to] \
        [dict get [lindex [dict get $ping children] 0] ns]
    rig::el "<iq type='result' id='$id' from='mallory@evil.test/x'/>"
    rig::el "<iq type='result' id='$id'/>"
    lappend out [llength [lsearch -all -index 1 [rig::notable] stanza]]
    rig::advance 300
    set ping [lindex [mockstream::take [rig::h]] 0]
    set id [dict get $ping attrs id]
    rig::el "<iq type='result' id='$id' from='example.test' to='comp.example.test'/>"
    lappend out [llength [lsearch -all -index 1 [rig::notable] stanza]] [rig::st state]
    rig::advance 300
    rig::events
    rig::advance 600
    set e [first conn_error]
    lappend out [string match *probe* [dict get $e reason]]
} -result {300 get comp.example.test example.test urn:xmpp:ping 2 0 connected 1}

test live-a-component-told-all-day-still-speaks {a component stream that keeps reading and writes nothing pings its server once an interval has passed since its last write; a write of the host's puts it off; a client's stream, whose server pings it, does not} -body {
    set S [rig::new -mode component -domain comp.example.test -password s -username {} \
        -port 5347 -ping-to example.test -ping-interval 300 -probe-grace 200]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<handshake/>"
    rig::events; mockstream::take [rig::h]
    # N hundred ms, a presence read at each
    proc told {n} {
        for {set i 0} {$i < $n} {incr i} {
            rig::advance 100
            rig::el "<presence from='a@example.test/x' to='comp.example.test'/>"
        }
        mockstream::take [rig::h]
    }
    set out [llength [told 2]]
    set sent [told 1]
    lappend out [llength $sent] [dict get [lindex [dict get [lindex $sent 0] children] 0] ns]
    told 2
    tacky::xmpp::session::send $S [j presence -from comp.example.test -to a@example.test]
    lappend out [llength [mockstream::take [rig::h]]] [llength [told 2]] [rig::st state]
    set S [ready -ping-interval 300 -probe-grace 200]
    mockstream::take [rig::h]
    lappend out [llength [told 4]]
} -cleanup {
    rename told {}
} -result {0 1 urn:xmpp:ping 1 0 connected 0}

test live-r18-a-component-without-ping-to-sends-no-keepalive {a component stream with no -ping-to is never probed: there is no server domain to ping} -body {
    set S [rig::new -mode component -domain comp.example.test -password s -username {} \
        -port 5347 -ping-interval 300 -probe-grace 200]
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    rig::el "<handshake/>"
    rig::events; mockstream::take [rig::h]
    rig::advance 1000
    list [sleep $S] [llength [mockstream::take [rig::h]]] [rig::st state]
} -result {{} 0 connected}

test live-r18-a-redial-says-why-and-how-long {a retried failure is conn_error with the wait, then `waiting`, and the status counts the wait down} -body {
    set S [ready -autoreconnect 1 -backoff {1000}]
    drop
    set evs [rig::notable]
    set out [list [lmap e $evs {dict get $e type}] [dict get [lindex $evs 1] state] [rig::st retry_in_ms]]
    rig::advance 400
    lappend out [rig::st retry_in_ms]
} -result {{conn_error state} waiting 1000 600}

test live-r18-a-failure-without-autoreconnect-is-final {without -autoreconnect a transport failure is disconnected and nothing is scheduled} -body {
    set S [ready]
    drop
    set evs [rig::notable]
    list [lmap e $evs {dict get $e type}] [dict get [lindex $evs 0] reason] [rig::st state] [sleep $S]
} -result {{disconnected state} gone disconnected {}}

test live-r18-auth-errors-are-never-retried {an authentication failure is auth_error then disconnected, even under -autoreconnect} -body {
    set S [rig::new -autoreconnect 1]
    set ::rig::Server(auto) 0
    rig::connect
    rig::el "<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><not-authorized/></failure>"
    set evs [rig::notable]
    set e [lsearch -inline -index 1 $evs auth_error]
    set states [lmap x $evs { expr {[dict get $x type] eq "state" ? [dict get $x state] : [continue]} }]
    list [dict get $e condition] [dict get $e relink] [lindex $states end] [rig::st state] [sleep $S]
} -result {not-authorized 0 disconnected disconnected {}}

# -- R20: close and suspend --------------------------------------------------------------

test live-r20-close-says-disconnected-once {close writes the last <a/> (XEP-0198 §4) and the footer, drops what the host has not drained, says `disconnected` once, and nothing is left to wait for} -body {
    set S [ready]
    mockstream::element [rig::h] "<message from='you@example.test/p' id='late'/>"
    tacky::xmpp::session::close $S
    set evs [rig::events]
    list [rig::wire] $evs [rig::st connected] [rig::st resumable] [rig::st state] [sleep $S]
} -result {{<a xmlns='urn:xmpp:sm:3' h='0'/></stream:stream>} {{type state state disconnected}} 0 0 disconnected {}}

test live-r20-close-keeps-the-records {close keeps the token and ack events queued ahead of it and drops the rest} -body {
    set S [ready]
    foreach ev {
        {type fast_token_used count 2 token a}
        {type fast_token token b mechanism HT-SHA-256-NONE expiry {}}
        {type stanza h 1 node {}}
        {type fast_token_rejected condition not-authorized token a}
        {type oauth_token_rejected condition not-authorized}
        {type acked stanzas {} ops {}}
        {type log level debug text x}
    } { ::tacky::xmpp::session::session::Emit $S $ev }
    tacky::xmpp::session::close $S
    lmap e [rig::events] { dict get $e type }
} -result {fast_token_used fast_token fast_token_rejected oauth_token_rejected acked state}

test live-r20-close-before-the-transport-opened {close of a dial not yet open cuts it without a footer} -body {
    set S [rig::new]
    tacky::xmpp::session::connect $S
    set h [rig::h]
    rig::events
    tacky::xmpp::session::close $S
    list [rig::wire] [rig::states]
} -result {{} disconnected}

test live-r20-close-while-waiting-cancels-the-schedule {close while a reconnect is scheduled cancels it} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    drop
    set n [llength [mockstream::handles]]
    tacky::xmpp::session::close $S
    rig::advance 500
    list [rig::st state] [expr {[llength [mockstream::handles]] <= $n}] [sleep $S]
} -result {disconnected 1 {}}

test live-r20-suspend-and-resume {suspend cuts without a footer and keeps the session and the queue; nothing reconnects; connect resumes} -body {
    set S [ready -autoreconnect 1 -backoff {100}]
    tacky::xmpp::session::send $S [rig::msg s1]
    rig::wire
    set out [tacky::xmpp::session::suspend $S]
    lappend out [rig::wire] [rig::states] [rig::st resumable] [rig::st unacked] [rig::st connected]
    rig::advance 1000
    lappend out [rig::states] [tacky::xmpp::session::suspend $S]
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    set e [lsearch -inline -index 1 [rig::notable] ready]
    lappend out [dict get $e resumed] [string match *id='s1'* [rig::wire]]
} -result {1 {} suspended 1 1 0 {} 0 1 1}

test live-r20-no-credential-in-the-logs {the logs of a sign-in, a resume and an end name no password, no resume id} -body {
    set S [ready -autoreconnect 1 -backoff {100} -password hunter2]
    set ::rig::Server(sid) secret-resume-id
    tacky::xmpp::session::close $S
    rig::events
    rig::connect
    drop
    rig::advance 100
    rig::open
    rig::login
    set logs [lmap e [rig::events] { expr {[dict get $e type] eq "log" ? [dict get $e text] : [continue]} }]
    list [expr {[llength $logs] > 5}] [string match *hunter2* $logs] [string match *secret-resume-id* $logs] \
        [string match *[binary encode base64 "\0me\0hunter2"]* $logs]
} -result {1 0 0 0}

# -- the timer itself, on real time ------------------------------------------------------

proc wait_until {script {ms 2000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]] && [clock milliseconds] < $end} {
        after 10 {set ::_w 1}
        vwait ::_w
    }
    uplevel 1 [list expr $script]
}

test live-the-timer-fires-on-real-time {with the real clock the one timer wakes the session for the backoff's redial and for a probe's grace, with no tick from outside} -cleanup {
    mockstream::clock virtual
} -body {
    set S [rig::new -autoreconnect 1 -backoff {50} -probe-grace 80]
    mockstream::clock real
    rig::connect
    set h1 [rig::h]
    mockstream::closed $h1 eof gone
    set out [wait_until {[rig::h] ne "" && [rig::h] ne $h1}]
    rig::open
    rig::login
    rig::events
    tacky::xmpp::session::network_changed $S
    set h2 [rig::h]
    lappend out [wait_until {[rig::h] ne $h2}] [string match *probe* [lsearch -inline -index 1 [rig::notable] conn_error]]
} -result {1 1 1}

test live-review-b3-bytes-answer-a-probe {bytes the core has read and not yet delivered answer a probe as an element would} -body {
    set S [ready -probe-grace 200]
    tacky::xmpp::session::network_changed $S
    rig::advance 100
    mockstream::bytes [rig::h]
    rig::advance 150
    set out [rig::st state]
    # A new probe, and bytes read before it answer nothing: the grace (three
    # round trips of 100 ms by now) runs out.
    tacky::xmpp::session::network_changed $S
    rig::advance 400
    lappend out [rig::st state]
} -result {connected disconnected}

# -- a server that lost the way to the stream --------------------------------------

# A ready stream 5 s after its bind, the ping out: {S id early}.
proc routed {args} {
    # The mock's own word on it first (mockstream::install).
    rig::new
    set ::tacky::xmpp::session::liveness::ROUTE_ASK 5000
    set S [ready -autoreconnect 1 {*}$args]
    rig::advance 4900
    set early [string match *tacky-route* [rig::wire]]
    rig::advance 100
    set id ""
    regexp {tacky-route-\d+} [rig::wire] id
    rig::advance 100
    return [list $S $id $early]
}
proc ack {S} { rig::el "<a xmlns='urn:xmpp:sm:3' h='[::tacky::xmpp::session::sm::G $S outbound]'/>" }
# The server's side of a redial the session made by itself.
proc answered {} {
    mockstream::onsend [rig::h] ::rig::Serve
    mockstream::opened [rig::h] {}
    mockstream::header [rig::h] {}
    rig::drain
    rig::login
    rig::wire
}
set route_env {-cleanup { set ::tacky::xmpp::session::liveness::ROUTE_ASK 0 }}

test live-route-acked-and-never-answered-signs-in-anew {5 s after a fresh bind one ping; acked and with no stanza for 10 s, the stream is given up, its resume id with it, and dialled at once; a stream that is answered is kept, and the answer is not the host's} \
    {*}$route_env -body {
        lassign [routed] S id early
        ack $S
        rig::advance 9900
        set out [list $early $id [rig::st state]]
        rig::events
        rig::advance 200
        set err [first conn_error]
        lappend out [string match "*answers none of it*" $err] [rig::st state] \
            [::tacky::xmpp::session::sm::Resumable $S]
        answered
        rig::events
        rig::advance 5000
        regexp {tacky-route-\d+} [rig::wire] id
        rig::advance 100
        ack $S
        rig::events
        rig::el "<iq type='result' id='$id' from='example.test' to='me@example.test/desk'/>"
        set host [rig::types]
        rig::advance 20000
        lappend out $id $host [rig::st state]
    } -result {0 tacky-route-1 connected 1 connecting 0 tacky-route-2 {} connected}

test live-route-any-stanza-is-a-way {a presence after the ping is as good as its answer, which may still come late and is not the host's} \
    {*}$route_env -body {
        lassign [routed] S id
        ack $S
        rig::el "<presence from='bob@example.test/x'/>"
        rig::advance 30000
        rig::events
        rig::el "<iq type='result' id='$id' from='example.test'/>"
        list [rig::st state] [rig::types]
    } -result {connected {}}

test live-route-not-acked-is-the-links-matter {no <a/> for the ping: this watch does nothing, the ack timeout ends the stream and keeps the session} \
    {*}$route_env -body {
        lassign [routed] S id
        rig::advance 40000
        set out [rig::st state]
        rig::advance 30000
        lappend out [string match "*no ack from*" [first conn_error]] [::tacky::xmpp::session::sm::Resumable $S]
    } -result {connected 1 1}

test live-route-what-is-read-and-not-delivered-holds-it {bytes the core has read and not delivered may hold the answer} \
    {*}$route_env -body {
        lassign [routed] S id
        ack $S
        rig::advance 9900
        mockstream::bytes [rig::h]
        rig::advance 200
        rig::st state
    } -result connected

test live-route-twice-in-a-row-and-no-more {two streams given up for it, the third is kept unasked: a server may be that slow} \
    {*}$route_env -body {
        lassign [routed] S id
        set out {}
        foreach n {1 2} {
            ack $S
            rig::advance 10100
            lappend out [rig::st state]
            answered
            rig::advance 5000
            lappend out [string match *tacky-route* [rig::wire]]
            rig::advance 100
        }
        ack $S
        rig::advance 30000
        lappend out [rig::st state]
    } -result {connecting 1 connecting 0 connected}

test live-route-not-after-a-resume {a resumed stream is asked nothing} \
    {*}$route_env -body {
        lassign [routed] S id
        ack $S
        rig::el "<iq type='result' id='$id' from='example.test'/>"
        drop
        rig::advance 1500
        rig::connect
        rig::wire
        set resumed [::tacky::xmpp::session::Get $S resumed]
        rig::advance 6000
        list $resumed [string match *tacky-route* [rig::wire]]
    } -result {1 0}
