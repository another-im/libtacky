# liveness.tcl - keeping a session's link honest, and getting it back.
#
# The connect watchdog, the reconnect schedule with its backoff, the
# offline hold and its hedge dial, the cap on the wait after an instant
# failure, the probes and their grace (growing with the link's measured
# round trip), the idle keepalive, the wake check, the redial at
# once after a silent probe or an unanswered resume, and the host's words
# about the network: `network_changed`, `online`, `active`. The rules and
# the numbers are the Rust session's (its session.rs and runner.rs, until
# 2026-10-07); this file is where they live now.
#
# Every deadline is a moment on `tacky::core::stream now`, the monotonic clock,
# and is checked against it whenever anything happens (Settle, after every
# command and every event of the stream) and when the one timer a session
# keeps fires. `after` itself only wakes the session; a timer that fires
# early, late or after the machine slept finds the deadlines as they are.
#
# The wake check: while a session has a link or waits to dial (not in the
# offline hold: the host says when the network is back), the timer comes at
# least every WAKE_CHECK, WAKE_CHECK_AWAY while the host says the user is
# away (CSI inactive), since a longer timer would be noticed late: the
# kernel's timer wait stops during sleep too. A look that finds the wall
# clock more than CLOCK_JUMP ahead of the monotonic one since the last look
# means the process slept (the monotonic clock stops in a sleep on Linux,
# Android, macOS and iOS), and is treated as a network change. An event loop
# that stalled moves both clocks alike and is no sleep: it neither probes a
# link nor cuts a backoff short. Where the monotonic clock counts sleep
# (Windows, MONO_COUNTS_SLEEP), a wait's deadlines run out through the sleep
# by themselves, and a link is probed when a look finds more than three
# periods gone on the wall clock.
#
# The dict, Get $S liveness: started, dial_deadline, resuming, next_attempt,
# redial_now, srtt, probe, probe_failed, ack_due, ack_holds (the ack
# timeouts held in a row by bytes read, Settle), resume_asked, last_read,
# last_sent (the last element written, KeepaliveSince),
# last_wall, last_mono, heard_wall, slept, ping_id, pings, online, timer,
# timer_at, hold_until (when the server's resumption window of an offline
# hold ends), hold_n (the hedges of the hold so far), streak {attempt
# until} or "" (Ready after a failed attempt: what Ended counts on from
# when the stream ends again, however, before `until`);
# route_at (when RouteAsk is due), route_id (its ping, until answered),
# route_wait (1 from the ping until a stanza comes), route_acked (when the
# server acked it), route_n, route_ends (the streams left for it in a row).
#
# heard_wall is the wall clock (milliseconds) of the last read that proved
# the server alive at that moment, and slept whether the process has slept
# since (the wake check overdue, as Tick finds it, or as a read before
# Tick's turn finds it). What the kernel buffered while the process
# slept is read at the wake, hours after the server wrote it, so a read
# after a jump advances nothing until the link proves itself: an <a/> for
# a probe, the keepalive's ping answer, or a new stream. Both are in
# `status` (last_heard_ms, slept) for the message module, whose floor for
# the stamps a server writes on what it held while we were away is the
# last moment this device was known to be on the account -- the wake time
# would refuse all of them (message.tcl OnDisconnect).

namespace eval ::tacky::xmpp::session::liveness {
    namespace path ::tacky::xmpp::session
    # How the wall clock is read (a test moves it: mock_stream.tcl).
    variable WallCmd {tacky::clock milliseconds}
    # The default -probe-grace: how long a probe waits for any byte back.
    variable PROBE_GRACE 1000
    # The most ack timeouts in a row that bytes read since the request hold
    # (Settle): a server that keeps sending but never acks ends the link
    # at the next one. An <a/> starts the count again.
    variable ACK_HOLDS 1
    # The most the probe grace grows to with the link's round trip.
    variable PROBE_GRACE_MAX 10000
    # The least a probe waits while this process moves a file over HTTP
    # (tacky::http bulk): the probe queues behind the file's bytes on the
    # same link, so the idle grace measures the queue, not the server.
    variable BULK_GRACE 20000
    # A command answering LinkBusy in place of tacky::http (a test's).
    variable BusyCmd {}
    # The wake check's period (see the header), in front and away. Away it
    # is 30 s: six times fewer wakes for a stream kept in an Android
    # foreground service, and a wake still seen three times sooner than by
    # the 90 s keepalive; nothing is drawn in the background meanwhile, and
    # the mobile hosts say `network_changed`/`online` at a wake anyway.
    variable WAKE_CHECK 5000
    variable WAKE_CHECK_AWAY 30000
    # The wall clock ahead of the monotonic one by more than this between
    # two looks: the process slept.
    variable CLOCK_JUMP 10000
    # Whether the monotonic clock (tacky::core::stream now, Rust's Instant)
    # counts the time the machine sleeps: Windows' does.
    variable MONO_COUNTS_SLEEP [expr {$::tcl_platform(platform) eq "windows"}]
    # The offline hedge: a dial of our own this often, the host's word about
    # the network notwithstanding; and the same while the user is away.
    variable OFFLINE_RETRY 60000
    variable OFFLINE_RETRY_AWAY 600000
    # ... but while a resume id is held and the server still holds the
    # session (HOLD_WINDOW, or the max its <enabled/> said), the hedges of
    # one hold come sooner, one after another, active or away: the host's
    # word can be late by tens of seconds (an Android phone's "no network"
    # while the socket lived, its "network back" 17-21 s after the network
    # was), and a resume missed by a ten-minute hedge is a fresh bind and
    # its whole catch-up later. A connection the host asked for (`connect`)
    # that has not come up yet is tried by the same steps: a process a push
    # woke must not wait ten minutes on a wrong word. Past the window
    # (HOLD_WINDOW when nothing is held) the hedge is
    # the one above. A dial with no network under it fails at once.
    variable OFFLINE_HOLD {5000 10000 20000 60000}
    variable HOLD_WINDOW 300000
    # A dial that ends within FAST_FAILURE of starting failed instantly (no
    # route, no resolver, a refused port) and waits at most
    # FAST_FAILURE_WAIT; while the user is away only the first
    # FAST_FAILURE_ATTEMPTS in a row do.
    variable FAST_FAILURE 2000
    variable FAST_FAILURE_WAIT 5000
    variable FAST_FAILURE_ATTEMPTS 3
    # Past those, the cap doubles with each further attempt in a row,
    # active or away, until the backoff entry is the shorter: a refused port
    # is not dialled every 5 s for ever.
    # A client stream's every backoff wait grows by a random draw of up to
    # half of it (RFC 6120 §3.3's "unpredictable"): after a server restart
    # its clients come back spread out, not all at +1 s, +3 s, +6 s, and no
    # wait is shorter than its entry, so the schedule still only grows. The
    # first retry stays within a second and a half. After a
    # <system-shutdown/> the wait grows by a draw from 0..SHUTDOWN_SPREAD
    # besides, the whole user base of the server reconnecting at once
    # otherwise. A component's waits are its entries (one process, its own
    # server).
    variable SHUTDOWN_SPREAD 20000
    # The draw: a command given MAX answering an integer in 0..MAX; "" is
    # rand(). mock_stream.tcl sets one answering 0, so the session suites
    # read the backoff's entries as they are.
    variable DrawCmd {}
    # A stream that ends within this long of its bind, however it ends (a
    # stream error, the same as before or another, a drop), did not recover:
    # the redial counts on from the attempts before that bind (RFC 6120
    # §3.3's back off), not from the first, and waits the whole entry.
    variable STREAM_ERROR_SETTLE 60000
    # A stream the server ends with <conflict/> (RFC 6120 §4.9.3.3: another
    # session took this one's place, or the server allows only so many) is
    # redialled under the backoff like any stream error; the CONFLICT_MAX-th
    # within CONFLICT_WINDOW is the end, an auth end the host shows: with
    # more devices than a server's max_user_sessions each redial would kick
    # another, for ever. The host's next connect starts
    # the count over. The first conflict of a window also asks the host for
    # another resource before the redial (the conn_error's `reroll`): two
    # devices that bind the same one (one -client-name) replace each other
    # on servers that kick the old stream (ejabberd, Prosody) instead of
    # refusing the bind, and only one of them moving apart ends it.
    variable CONFLICT_MAX 3
    variable CONFLICT_WINDOW 300000
    # A server can bind a client stream and lose the way to it: it takes the
    # requests, carries them out and acks them (XEP-0198), and no answer
    # nor any stanza ever comes. Openfire does (5.1.2: a sign-in under a
    # resource whose old session is just closing, some 2 in 100 on a busy
    # server, for good; a second sign-in is answered). The <a/> hides it
    # from every other watch here. So ROUTE_ASK after a fresh bind one ping
    # goes to the server, not at once, since the way can go a moment after
    # the first answers; with the <a/> in and no stanza for ROUTE_GRACE
    # more, the stream is left for a new one, not resumed. ROUTE_MAX such
    # ends in a row and the stream is kept: a server may be that slow. A
    # stream without stream management needs none of it: there a ping
    # stands behind every send (sm.tcl AskNow). ROUTE_ASK 0 asks nothing.
    variable ROUTE_ASK 5000
    variable ROUTE_GRACE 10000
    variable ROUTE_MAX 2
    # The states a scheduled redial fires in.
    variable WAITS {waiting connecting offline}
}

proc ::tacky::xmpp::session::liveness::Now {} { return [tacky::core::stream now] }

proc ::tacky::xmpp::session::liveness::Wall {} {
    variable WallCmd
    return [{*}$WallCmd]
}

proc ::tacky::xmpp::session::liveness::G {S k} { return [dict get $::tacky::xmpp::session::State($S) liveness $k] }
proc ::tacky::xmpp::session::liveness::P {S k v} { dict set ::tacky::xmpp::session::State($S) liveness $k $v }

proc ::tacky::xmpp::session::liveness::Init {S} {
    Set $S liveness [dict create started "" dial_deadline "" resuming 0 next_attempt "" \
        redial_now 0 srtt "" probe "" probe_failed 0 ack_due "" ack_holds 0 resume_asked "" \
        last_read 0 last_sent 0 last_wall 0 last_mono 0 heard_wall 0 slept 0 ping_id "" pings 0 online 1 \
        timer "" timer_at "" hold_until "" hold_n 0 streak "" conflicts {} \
        rerolled "" reroll 0 asked 0 route_at "" route_id "" route_wait 0 route_acked "" route_n 0 route_ends 0]
}

# The deadlines of one connection, gone with it.
proc ::tacky::xmpp::session::liveness::ClearConn {S} {
    foreach k {dial_deadline probe ack_due resume_asked ping_id route_at route_id route_acked} { P $S $k "" }
    P $S route_wait 0
    P $S probe_failed 0
    P $S ack_holds 0
}

# A dial begins: the watchdog runs from now until Ready, whether the
# socket opens or not (a front door that forwards nothing leaves a socket
# open and silent for ever).
proc ::tacky::xmpp::session::liveness::Dialling {S resuming} {
    set now [Now]
    ClearConn $S
    set ct [dict get [Get $S config] -connect-timeout]
    P $S dial_deadline [expr {$ct > 0 ? $now + $ct : ""}]
    P $S resuming $resuming
    P $S next_attempt ""
    P $S started $now
    P $S last_read $now
    P $S last_sent $now
    P $S last_mono $now
    P $S last_wall [Wall]
    csi::Reset $S
}

proc ::tacky::xmpp::session::liveness::Connected {S} {
    set now [Now]
    P $S last_read $now
    P $S last_mono $now
    P $S last_wall [Wall]
    Alive $S
}

# The link proved itself just now: a new stream, an <a/>, the keepalive's
# answer. What is read from here on was written by a server that was there
# to write it.
proc ::tacky::xmpp::session::liveness::Alive {S} {
    P $S slept 0
    P $S heard_wall [Wall]
}

# The wake check's period now: WAKE_CHECK in front, WAKE_CHECK_AWAY away.
proc ::tacky::xmpp::session::liveness::WakePeriod {S} {
    variable WAKE_CHECK
    variable WAKE_CHECK_AWAY
    return [expr {[csi::IsActive $S] ? $WAKE_CHECK : $WAKE_CHECK_AWAY}]
}

# Whether the process slept since the last look. Only Tick moves the look
# on, so a read that asks first still leaves Tick to probe. `link`: asked
# for a link (to probe it), where a monotonic clock that counts sleep leaves
# the wall clock alone to tell; a wait needs no word then, its deadline ran
# out through the sleep.
proc ::tacky::xmpp::session::liveness::Overdue {S {link 1}} {
    variable CLOCK_JUMP
    variable MONO_COUNTS_SLEEP
    set last [G $S last_wall]
    if {$last <= 0} { return 0 }
    set wall [expr {[Wall] - $last}]
    if {$MONO_COUNTS_SLEEP} {
        return [expr {$link && $wall > 3 * [WakePeriod $S]}]
    }
    return [expr {$wall - ([Now] - [G $S last_mono]) > $CLOCK_JUMP}]
}

proc ::tacky::xmpp::session::liveness::Ready {S} {
    variable STREAM_ERROR_SETTLE
    # Whatever ends the stream next (a stream error, a drop, each time
    # another): a server that binds and then ends every stream is backed
    # off, however it ends them (audit 2026-12-07 B3; keyed on the
    # condition before, a loop alternating two never climbed).
    if {[Get $S attempt] > 0} {
        P $S streak [list [Get $S attempt] [expr {[Now] + $STREAM_ERROR_SETTLE}]]
    } else {
        P $S streak ""
    }
    Set $S attempt 0
    P $S asked 0
    HoldOver $S
    variable ROUTE_ASK
    variable ROUTE_MAX
    if {$ROUTE_ASK > 0 && [Get $S mode] eq "client" && ![Get $S resumed]
            && [dict get [Get $S config] -autoreconnect] && [G $S route_ends] < $ROUTE_MAX} {
        P $S route_at [expr {[Now] + $ROUTE_ASK}]
    }
}

# The one ping of a fresh stream (ROUTE_ASK): a stanza like the host's, so it
# is counted for the acks and sm.tcl's <r/> goes behind it.
proc ::tacky::xmpp::session::liveness::RouteAsk {S} {
    P $S route_at ""
    if {![sm::Enabled $S]} return
    set n [expr {[G $S route_n] + 1}]
    P $S route_n $n
    P $S route_id tacky-route-$n
    P $S route_wait 1
    session::Queue $S [dict create tag iq ns jabber:client \
        attrs [dict create type get id tacky-route-$n to [PingTo $S]] body {} tail {} \
        children [list [dict create tag ping ns urn:xmpp:ping attrs {} body {} tail {} children {}]]] "" 1
}

# A stanza came on a ready stream: there is a way to it. 1 for the answer to
# RouteAsk's ping, which is nobody else's, however late.
proc ::tacky::xmpp::session::liveness::Routed {S node} {
    if {[dict get $node tag] ni {message presence iq}} { return 0 }
    if {[G $S route_at] eq "" && ([G $S route_wait] || [G $S route_ends])} {
        P $S route_wait 0
        P $S route_acked ""
        P $S route_ends 0
    }
    set id [G $S route_id]
    if {$id eq "" || [dict get $node tag] ne "iq"} { return 0 }
    set a [dict get $node attrs]
    if {[dict getdef $a id ""] ne $id || [dict getdef $a type ""] ni {result error}
            || ![string equal -nocase [dict getdef $a from [PingTo $S]] [PingTo $S]]} { return 0 }
    P $S route_id ""
    return 1
}

# The offline hold is over (Ready, the host's close or suspend, its
# "network back"): the next one counts its hedges from the first again.
proc ::tacky::xmpp::session::liveness::HoldOver {S} {
    P $S hold_until ""
    P $S hold_n 0
}

# Something arrived: a live server, whatever it carries. A probe sent while
# an archive page was streaming in must not read the page's length as
# silence; the acks our own stanzas wait for keep their own clock. But only
# bytes read off the socket since the probe went out answer it: an element
# the core read before (a backlog still being parsed, the core's
# last_read_ms older than the probe) says nothing of the link now. On
# 2026-11-03 a phone's dead socket had its probe "answered" by the four
# seconds of presences read before the network went, and a link frozen
# under a probe stayed connected for as long as such a backlog lasted.
proc ::tacky::xmpp::session::liveness::Inbound {S} {
    set now [Now]
    P $S last_read $now
    # A read after the process slept may be the kernel's buffer, written
    # before the sleep; only the link proving itself (Alive) ends the doubt.
    if {[G $S slept] || [Overdue $S]} {
        P $S slept 1
    } else {
        P $S heard_wall [Wall]
    }
    set t0 [G $S probe]
    if {$t0 ne ""} {
        set read [CoreRead $S]
        if {$read eq ""} {
            NoteRtt $S [expr {$now - $t0}]
            P $S probe ""
        } elseif {$read >= $t0} {
            NoteRtt $S [expr {$read - $t0}]
            P $S probe ""
        }
    }
}

# An <r/> went out behind a send: the oldest unanswered one is what the ack
# timeout runs from.
proc ::tacky::xmpp::session::liveness::AckAsked {S now} {
    if {[G $S ack_due] eq ""} { P $S ack_due $now }
}

# An <a/>: whatever it answers, a round trip measured, unless the ack's
# timeout was held (Settle): its ack_due is then the hold's moment, not the
# request's, and the sample would understate the round trip.
proc ::tacky::xmpp::session::liveness::Acked {S} {
    set t0 [G $S probe]
    if {$t0 eq "" && [G $S ack_holds] == 0} { set t0 [G $S ack_due] }
    if {$t0 ne ""} { NoteRtt $S [expr {[Now] - $t0}] }
    P $S probe ""
    P $S ack_due ""
    P $S ack_holds 0
    if {[G $S route_wait] && [G $S route_acked] eq "" && [sm::Unacked $S] == 0} { P $S route_acked [Now] }
    Alive $S
}

# One round-trip sample into the smoothed value (RFC 6298's 1/8), which
# outlives the connection.
proc ::tacky::xmpp::session::liveness::NoteRtt {S sample} {
    set p [G $S srtt]
    if {$p eq ""} {
        P $S srtt $sample
    } else {
        P $S srtt [expr {$p - $p / 8 + $sample / 8}]
    }
}

# The grace a probe runs under: -probe-grace (or -ack-timeout where it is
# zero), grown to three round trips when that is longer, up to
# PROBE_GRACE_MAX: a link that answers in two seconds is slow, not dead.
# While a file moves over HTTP in this process (LinkBusy) it is BULK_GRACE
# at least, never past the -ack-timeout.
proc ::tacky::xmpp::session::liveness::Grace {S} {
    variable PROBE_GRACE_MAX
    variable BULK_GRACE
    set cfg [Get $S config]
    set floor [dict get $cfg -probe-grace]
    if {$floor == 0} { set floor [dict get $cfg -ack-timeout] }
    if {[LinkBusy]} {
        set ack [dict get $cfg -ack-timeout]
        set floor [expr {max($floor, $ack > 0 ? min($BULK_GRACE, $ack) : $BULK_GRACE)}]
    }
    set srtt [G $S srtt]
    if {$srtt eq ""} { return $floor }
    return [expr {max($floor, min($srtt * 3, max($PROBE_GRACE_MAX, $floor)))}]
}

# Whether an HTTP transfer of this process is moving a file now (tacky::http
# bulk); 0 where that library is not loaded. A test sets BusyCmd.
proc ::tacky::xmpp::session::liveness::LinkBusy {} {
    variable BusyCmd
    if {$BusyCmd ne ""} { return [{*}$BusyCmd] }
    if {[info commands ::tacky::http::bulk] eq ""} { return 0 }
    return [expr {[::tacky::http::bulk] > 0}]
}

# Ask the server for <a/>, and give the link up if no byte comes back
# within the grace: the network may have changed under it. One at a time.
proc ::tacky::xmpp::session::liveness::Probe {S} {
    if {[G $S probe] ne ""} { return 1 }
    if {![sm::Probe $S]} { return 0 }
    session::Log $S verbose "probe: [expr {[sm::Enabled $S] ? "<r/>" : "a ping"}] sent, [Grace $S]ms to answer"
    P $S probe [Now]
    return 1
}

# When the core last read from the socket (tacky::core::stream stats, on the
# clock of tacky::core::stream now), or "" when it cannot say.
proc ::tacky::xmpp::session::liveness::CoreRead {S} {
    set h [Get $S stream]
    if {$h eq "" || [catch {tacky::core::stream stats $h} st] || ![dict exists $st last_read_ms]} { return "" }
    set ms [dict get $st last_read_ms]
    return [expr {$ms > 0 ? $ms : ""}]
}

# The keepalive's XEP-0199 answer: an iq result or error with its id, from
# the server the ping went to (PingTo) -- or, on a client stream, from
# nobody, which there is the server too. On a component stream a stanza
# with no `from` is not the server's word (the server stamps what it routes
# and answers as itself), so only the server's own `from` counts. Anyone
# else's stanza with that id is the host's.
proc ::tacky::xmpp::session::liveness::PingAnswer {S node} {
    set id [G $S ping_id]
    if {$id eq "" || [dict get $node tag] ne "iq"} { return 0 }
    set a [dict get $node attrs]
    if {![dict exists $a type] || [dict get $a type] ni {result error}} { return 0 }
    if {![dict exists $a id] || [dict get $a id] ne $id} { return 0 }
    if {[dict exists $a from]} {
        if {![string equal -nocase [dict get $a from] [PingTo $S]]} { return 0 }
    } elseif {[Get $S mode] eq "component"} {
        return 0
    }
    P $S ping_id ""
    Alive $S
    return 1
}

# Where the keepalive's ping goes: -ping-to, else the domain (a client's
# server). A component's domain is its own, so a component stream is pinged
# only when -ping-to names its server (KeepaliveDue).
proc ::tacky::xmpp::session::liveness::PingTo {S} {
    set cfg [Get $S config]
    set to [dict get $cfg -ping-to]
    if {$to eq ""} { set to [dict get $cfg -domain] }
    return $to
}

proc ::tacky::xmpp::session::liveness::Young {S} {
    set t0 [G $S started]
    if {$t0 eq ""} { return 0 }
    set limit [dict get [Get $S config] -resume-timeout]
    return [expr {$limit != 0 && [Now] - $t0 < $limit}]
}

proc ::tacky::xmpp::session::liveness::OfflineRetry {S} {
    variable OFFLINE_RETRY
    variable OFFLINE_RETRY_AWAY
    return [expr {[csi::IsActive $S] ? $OFFLINE_RETRY : $OFFLINE_RETRY_AWAY}]
}

# The next hedge dial of an offline hold, from now: OFFLINE_HOLD's next
# entry while a resume id is held, or the host's own dial has not come up
# yet (`asked`), and the hold is inside the server's resumption window
# (from the hold's start, whatever dials failed since),
# else OfflineRetry. Never later than OfflineRetry.
proc ::tacky::xmpp::session::liveness::Hedge {S now} {
    variable OFFLINE_HOLD
    variable HOLD_WINDOW
    set long [OfflineRetry $S]
    if {![sm::Resumable $S] && ![G $S asked]} { return $long }
    set until [G $S hold_until]
    if {$until eq ""} {
        set window [sm::Window $S]
        if {$window eq ""} { set window $HOLD_WINDOW }
        set until [expr {$now + $window}]
        P $S hold_until $until
    }
    if {$now >= $until} { return $long }
    set n [G $S hold_n]
    P $S hold_n [expr {$n + 1}]
    set d [lindex $OFFLINE_HOLD [expr {min($n, [llength $OFFLINE_HOLD] - 1)}]]
    return [expr {min($d, $long)}]
}

# A connection ended (session::End): what comes next. `auth` for an
# authentication failure (never retried), `auth TEXT` for a transport end
# that is given up as one (TEXT says why: replaced streams), `offline HEDGE`
# with no network,
# `redial DELAY ATONCE ATTEMPT` under -autoreconnect, `stop` otherwise.
# `serr` is the server's stream error condition when one ended it; `more` 1
# when another address of the list is to be tried first (session.tcl
# NextAddress): dialled at once, as part of the same attempt, under
# -autoreconnect 0 too.
proc ::tacky::xmpp::session::liveness::Ended {S kind {serr ""} {more 0}} {
    variable FAST_FAILURE
    variable FAST_FAILURE_WAIT
    variable FAST_FAILURE_ATTEMPTS
    set now [Now]
    # A silent probe is the one death recovery follows at once; so is the
    # resume deadline, which set redial_now itself. Taken in every arm, so
    # a flag left behind never skips a later backoff.
    set atonce [expr {[G $S redial_now] || [G $S probe_failed]}]
    P $S redial_now 0
    ClearConn $S
    set cfg [Get $S config]
    set auto [dict get $cfg -autoreconnect]
    if {$kind eq "auth"} { return auth }
    if {$more && [G $S online]} {
        P $S streak ""
        P $S next_attempt $now
        return [list redial 0 1 [Get $S attempt]]
    }
    if {!$auto} { return stop }
    if {$serr eq "conflict"} {
        variable CONFLICT_MAX
        variable CONFLICT_WINDOW
        set recent {}
        foreach t [G $S conflicts] {
            if {$now - $t < $CONFLICT_WINDOW} { lappend recent $t }
        }
        lappend recent $now
        P $S conflicts $recent
        if {[llength $recent] >= $CONFLICT_MAX} {
            P $S conflicts {}
            P $S rerolled ""
            return [list auth "replaced by another session [llength $recent] times within\
                [expr {$CONFLICT_WINDOW / 60000}] minutes: not reconnecting"]
        }
        set was [G $S rerolled]
        if {$was eq "" || $now - $was >= $CONFLICT_WINDOW} {
            P $S rerolled $now
            P $S reroll 1
        }
    }
    if {![G $S online]} {
        # The host said there is no network: not a failure to count or to
        # announce, a wait for its next word, with a hedge in case it was
        # wrong.
        set hedge [Hedge $S $now]
        P $S next_attempt [expr {$now + $hedge}]
        P $S started ""
        return [list offline $hedge]
    }
    set backoff [dict get $cfg -backoff]
    set attempt [Get $S attempt]
    set t0 [G $S started]
    set fast [expr {$t0 ne "" && $now - $t0 < $FAST_FAILURE}]
    # The stream ended soon after the bind a failed attempt was followed
    # by: the bind recovered nothing, so its attempt count stands and the
    # wait is no instant failure's either.
    set streak [G $S streak]
    P $S streak ""
    if {$streak ne ""} {
        lassign $streak was until
        if {$now < $until} {
            set attempt $was
            set fast 0
        }
    }
    set idx [expr {min($attempt, [llength $backoff] - 1)}]
    if {$atonce} {
        set delay 0
    } else {
        variable SHUTDOWN_SPREAD
        set delay [lindex $backoff $idx]
        if {$delay eq ""} { set delay 5000 }
        if {$fast && ([csi::IsActive $S] || $attempt < $FAST_FAILURE_ATTEMPTS)} {
            set over [expr {max(0, $attempt - $FAST_FAILURE_ATTEMPTS + 1)}]
            set delay [expr {min($delay, $FAST_FAILURE_WAIT << min($over, 16))}]
        }
        if {[Get $S mode] eq "client"} {
            incr delay [Draw [expr {$delay / 2}]]
            if {$serr eq "system-shutdown"} {
                incr delay [Draw $SHUTDOWN_SPREAD]
            }
        }
    }
    incr attempt
    Set $S attempt $attempt
    P $S next_attempt [expr {$now + $delay}]
    return [list redial $delay $atonce $attempt]
}

# The host dials (`connect`), at once, whatever it said of the network: the
# replaced streams counted toward giving up (Ended) are forgotten, and an
# offline hold's steps begin again (Hedge).
proc ::tacky::xmpp::session::liveness::HostDial {S} {
    P $S conflicts {}
    P $S rerolled ""
    P $S route_ends 0
    Set $S round 0
    P $S asked 1
    HoldOver $S
}

# Whether the end Ended just judged asks for another resource (taken once).
proc ::tacky::xmpp::session::liveness::TakeReroll {S} {
    set r [G $S reroll]
    P $S reroll 0
    return $r
}

# A random integer in 0..MAX (DrawCmd's, else rand()'s).
proc ::tacky::xmpp::session::liveness::Draw {max} {
    variable DrawCmd
    if {$max <= 0} { return 0 }
    if {$DrawCmd ne ""} { return [{*}$DrawCmd $max] }
    return [expr {min($max, int(rand() * ($max + 1)))}]
}

# The host closed or suspended: no retry pending, none counted.
proc ::tacky::xmpp::session::liveness::Stop {S} {
    HoldOver $S
    P $S streak ""
    P $S conflicts {}
    P $S rerolled ""
    P $S reroll 0
    Set $S attempt 0
    Set $S round 0
    P $S next_attempt ""
    P $S redial_now 0
    ClearConn $S
}

proc ::tacky::xmpp::session::liveness::RetryIn {S} {
    set due [G $S next_attempt]
    if {$due eq ""} { return "" }
    return [expr {max(0, $due - [Now])}]
}

# The host's network changed.
proc ::tacky::xmpp::session::liveness::NetworkChanged {S} {
    set state [Get $S state]
    if {$state in {disconnected suspended}} { return 0 }
    if {$state eq "connected" && [Probe $S]} {
        session::Log $S debug "network changed: probing the connection"
        return 1
    }
    if {$state in {connecting authenticating binding} && [Young $S]} {
        # The dial under way is the one this signal would start; a phone
        # waking up says so several times over, and restarting it each time
        # is how a connect never finishes.
        session::Log $S debug "network changed: a dial is already under way"
        return 0
    }
    # The wait is over, whatever it waited for (offline included); a
    # connected component stream has nothing to probe with.
    Set $S attempt 0
    P $S next_attempt ""
    session::Log $S debug "network changed: redialling now"
    session::Dial $S
    return 1
}

# The host says whether there is a network at all (`conn set_online`).
proc ::tacky::xmpp::session::liveness::Online {S on} {
    set was [G $S online]
    P $S online $on
    set state [Get $S state]
    if {$state in {disconnected suspended}} { return 0 }
    if {$on} {
        if {$state eq "connected"} {
            if {!$was && [Probe $S]} {
                session::Log $S debug "network back: probing the connection"
                return 1
            }
            return 0
        }
        if {$state in {connecting authenticating binding} && [Young $S]} {
            session::Log $S debug "network back: a dial is already under way"
            return 0
        }
        Set $S attempt 0
        P $S next_attempt ""
        HoldOver $S
        session::Log $S debug "network back: redialling now"
        session::Dial $S
        return 1
    }
    if {$state eq "connected" && [Probe $S]} {
        # Probed rather than dropped: "no network" can be a route that
        # changed under a socket that is fine. A silent probe ends the
        # connection into `offline`, online being 0 by then.
        session::Log $S debug "no network, says the host: probing the connection"
        return 1
    }
    if {$state eq "offline"} { return 0 }
    # A dial or a wait with no network under it: given up for `offline`,
    # the session held, the hedge timer running.
    session::Abandon $S
    Set $S attempt 0
    P $S redial_now 0
    P $S started ""
    ClearConn $S
    set now [Now]
    set hedge [Hedge $S $now]
    P $S next_attempt [expr {$now + $hedge}]
    session::SetState $S offline
    session::Log $S info "no network, says the host: holding the session, a dial of our own in ${hedge}ms"
    return 1
}

# XEP-0352's word, recorded whatever the state; back in front while offline
# brings the away hedge down to the short one.
proc ::tacky::xmpp::session::liveness::Active {S on} {
    variable OFFLINE_RETRY
    if {$on && [Get $S state] eq "offline"} {
        set soon [expr {[Now] + $OFFLINE_RETRY}]
        set due [G $S next_attempt]
        if {$due eq "" || $due > $soon} { P $S next_attempt $soon }
    }
    csi::Active $S $on
}

# -- time --------------------------------------------------------------------------

proc ::tacky::xmpp::session::liveness::KeepaliveDue {S} {
    return [expr {[Get $S ready] && [G $S probe] eq "" && [G $S ack_due] eq ""
        && [dict get [Get $S config] -ping-interval] != 0
        && ([sm::Enabled $S] || [Get $S mode] eq "client"
            || ([Get $S mode] eq "component" && [dict get [Get $S config] -ping-to] ne ""))}]
}

# When the keepalive's silence began: the last read; on a component stream
# the last write, when that is longer ago. A server may close a component it
# has read nothing from, whatever it told it meanwhile, and pings no
# component first (Openfire, xmpp.component.idle, six minutes): one that is
# told presences all day and answers none has to say something too.
proc ::tacky::xmpp::session::liveness::KeepaliveSince {S} {
    set read [G $S last_read]
    if {[Get $S mode] ne "component"} { return $read }
    return [expr {min($read, [G $S last_sent])}]
}

# What the session owes the wire, the deadlines that have passed, the redial
# that is due, and the timer for the soonest deadline left.
proc ::tacky::xmpp::session::liveness::Settle {S} {
    variable WAITS
    if {![Exists $S]} return
    set cfg [Get $S config]
    if {$cfg eq ""} return
    set now [Now]
    if {[Get $S conn]} {
        sm::Due $S $now
        csi::Due $S $now
        # A paced Flush looks again once its recheck is due.
        set fa [Get $S flush_at]
        if {$fa ne "" && [Get $S ready] && $now >= $fa} { session::Flush $S }
        set interval [dict get $cfg -ping-interval]
        if {[KeepaliveDue $S] && $now - [KeepaliveSince $S] >= $interval} {
            # Bytes read but not yet delivered count as heard from.
            set read [CoreRead $S]
            if {$read ne "" && $read > [G $S last_read]} { P $S last_read $read }
        }
        if {[KeepaliveDue $S] && $now - [KeepaliveSince $S] >= $interval} {
            if {[sm::Enabled $S]} {
                sm::AskNow $S
                set what "<r/>"
            } else {
                set pings [expr {[G $S pings] + 1}]
                P $S pings $pings
                set id tacky-keepalive-$pings
                set attrs [dict create type get id $id to [PingTo $S]]
                # A component names itself: the server routes by `from` on
                # a component stream, and answers to it.
                if {[Get $S mode] eq "component"} { dict set attrs from [dict get $cfg -domain] }
                session::Send $S [dict create tag iq ns jabber:client \
                    attrs $attrs body {} tail {} \
                    children [list [dict create tag ping ns urn:xmpp:ping attrs {} body {} tail {} children {}]]]
                P $S ping_id $id
                set what "an XEP-0199 ping"
            }
            session::Log $S verbose "keepalive: nothing [expr {$now - [G $S last_read] >= $interval ? "read" : "written"}] for ${interval}ms, $what sent, [Grace $S]ms to answer"
            P $S probe $now
        }
        sm::Release $S
        set ra [G $S route_at]
        if {$ra ne "" && [Get $S ready] && $now >= $ra} { RouteAsk $S }
        set routeAcked [G $S route_acked]
        if {$routeAcked ne "" && $now - $routeAcked >= $::tacky::xmpp::session::liveness::ROUTE_GRACE} {
            # Read and not delivered yet: the answer may be in it.
            set read [CoreRead $S]
            if {$read ne "" && $read > [G $S last_read]} {
                P $S route_acked $now
                set routeAcked ""
            }
        } else {
            set routeAcked ""
        }
        set rt [dict get $cfg -resume-timeout]
        if {[G $S resume_asked] eq "" && ![Get $S ready] && [sm::ResumeSent $S]} {
            P $S resume_asked $now
            session::Log $S verbose "<resume/> sent, ${rt}ms for the server to answer"
        }
        # Any byte off the socket answers a probe, read into an element or
        # not yet: the core delivers a backlog sixteen elements a pass, and
        # an answer already read may still be waiting behind a page of
        # archive when the grace runs out.
        set probe [G $S probe]
        if {$probe ne "" && $now - $probe >= [Grace $S]} {
            set read [CoreRead $S]
            if {$read ne "" && $read >= $probe} {
                NoteRtt $S [expr {$read - $probe}]
                P $S probe ""
                P $S last_read $read
            }
        }
        set asked [G $S resume_asked]
        set probe [G $S probe]
        set ackDue [G $S ack_due]
        if {$asked ne "" && ![Get $S ready] && ![sm::ResumeRefused $S] && $rt != 0
            && $now - $asked >= $rt} {
            # The server had its chance to answer the resume; the session
            # it may still hold is given up for a fresh bind now, not after
            # a backoff. What it queued comes back through the catch-up.
            sm::Drop $S
            P $S redial_now 1
            session::End $S transport \
                "resume timed out after ${rt}ms: no <resumed/> or <failed/> (the id is dropped)"
        } elseif {$routeAcked ne ""} {
            # A resume would come back to the same session.
            sm::Drop $S
            P $S redial_now 1
            P $S route_ends [expr {[G $S route_ends] + 1}]
            session::End $S transport "the server acks what this session sends and answers none of it: signing in anew"
        } elseif {$probe ne "" && $now - $probe >= [Grace $S]} {
            P $S probe_failed 1
            session::End $S transport "no answer from the server within [Grace $S]ms of a probe\
                (a network change or the keepalive)"
        } elseif {$ackDue ne "" && $now - $ackDue >= [dict get $cfg -ack-timeout]} {
            # Bytes the core read since the request prove the server there,
            # as they answer a probe: the <a/> may be among them, not yet
            # delivered because this process was busy (a minute's store
            # work under a page of archive ended healthy sessions, and
            # every room was joined and walked again). The ack gets one
            # more timeout from now, only when the stream holds nothing
            # unsent (queued_out 0: our <r/> has really left, so the
            # server could have answered it) and at most ACK_HOLDS (1)
            # times in a row, so a server gone silent or one that keeps
            # sending and never acks still ends the link at the next
            # timeout: up to two timeouts after the request on a one-way
            # link instead of one. This bounds the reconnects, it does
            # not remove them: last_read_ms says when the core last read,
            # not whether what it read is delivered yet, so an <a/> still
            # queued behind more than a timeout of this process's work,
            # with nothing read after the hold, ends the link at the next
            # timeout. The native core reads on its own thread (until its
            # input queue is full: INPUT_CAP, 1 MiB on a TCP stream, 16 MiB
            # over WebSocket); the browser core stamps a read
            # when this thread takes the bytes (stream/browser), so there
            # a held loop holds the ack only if an element is taken before
            # this check runs.
            set read [CoreRead $S]
            set holds [G $S ack_holds]
            if {$read ne "" && $read >= $ackDue
                    && $holds < $::tacky::xmpp::session::liveness::ACK_HOLDS
                    && [session::Queued $S] == 0} {
                P $S ack_holds [incr holds]
                session::Log $S info "ack request unanswered for\
                    [expr {$now - $ackDue}]ms, but bytes were read since: waiting\
                    [dict get $cfg -ack-timeout]ms more (hold $holds of\
                    $::tacky::xmpp::session::liveness::ACK_HOLDS)"
                P $S ack_due $now
            } else {
                session::End $S transport \
                    "no ack from the server within [dict get $cfg -ack-timeout]ms of an ack request"
            }
        }
        # The connect watchdog, opened or not: until Ready. The resume id
        # is kept: the socket, TLS or SASL did not finish, and the server
        # still holds the session.
        set dd [G $S dial_deadline]
        if {[Get $S conn] && ![Get $S ready] && $dd ne "" && $now >= $dd} {
            set held [expr {[G $S resuming] ? " (the resume id is kept)" : ""}]
            session::End $S transport "connect timed out after [dict get $cfg -connect-timeout]ms$held"
        }
    }
    set due [G $S next_attempt]
    if {![Get $S conn] && $due ne "" && $now >= $due && [Get $S state] in $WAITS} {
        session::Dial $S
    }
    Arm $S $now
}

# When the timer is next wanted: Deadline or the wake check.
proc ::tacky::xmpp::session::liveness::Soonest {S} {
    set at [Deadline $S]
    if {[Watched $S]} {
        set wake [expr {[G $S last_mono] + [WakePeriod $S]}]
        if {$at eq "" || $wake < $at} { set at $wake }
    }
    return $at
}

# Whatever ends soonest of the deadlines the session is under.
proc ::tacky::xmpp::session::liveness::Deadline {S} {
    variable WAITS
    set cfg [Get $S config]
    set due {}
    if {[Get $S conn]} {
        set ready [Get $S ready]
        if {!$ready} {
            lappend due [G $S dial_deadline]
            set rt [dict get $cfg -resume-timeout]
            set asked [G $S resume_asked]
            if {$asked ne "" && $rt != 0 && ![sm::ResumeRefused $S]} { lappend due [expr {$asked + $rt}] }
        }
        set p [G $S probe]
        if {$p ne ""} { lappend due [expr {$p + [Grace $S]}] }
        set a [G $S ack_due]
        if {$a ne ""} { lappend due [expr {$a + [dict get $cfg -ack-timeout]}] }
        lappend due [csi::Deadline $S] [sm::Deadline $S]
        if {$ready} { lappend due [Get $S flush_at] [G $S route_at] }
        set ra [G $S route_acked]
        if {$ra ne ""} { lappend due [expr {$ra + $::tacky::xmpp::session::liveness::ROUTE_GRACE}] }
        if {[KeepaliveDue $S]} {
            lappend due [expr {[KeepaliveSince $S] + [dict get $cfg -ping-interval]}]
        }
    } elseif {[Get $S state] in $WAITS} {
        lappend due [G $S next_attempt]
    }
    set best ""
    foreach t $due {
        if {$t ne "" && ($best eq "" || $t < $best)} { set best $t }
    }
    return $best
}

# One timer per session, for the soonest deadline; it is only a wake-up. A
# timer already set for earlier than that is left to fire (it settles and
# sets the next): under a flood every element moves the keepalive's
# deadline, and re-arming on each would cost a timer per element.
proc ::tacky::xmpp::session::liveness::Arm {S now} {
    set at [Soonest $S]
    set timer [G $S timer]
    if {$timer ne "" && ($at eq "" || $at >= [G $S timer_at])} return
    if {$timer ne ""} { tacky::clock after cancel $timer }
    P $S timer_at $at
    if {$at eq ""} {
        P $S timer ""
        return
    }
    P $S timer [tacky::clock after [expr {max(0, $at - $now)}] [list ::tacky::xmpp::session::liveness::Tick $S]]
}

proc ::tacky::xmpp::session::liveness::Cancel {S} {
    set timer [G $S timer]
    if {$timer ne ""} { tacky::clock after cancel $timer }
    P $S timer ""
    P $S timer_at ""
}

# Settle again from the event loop: after an end, out of whatever element
# or timer ended the connection.
proc ::tacky::xmpp::session::liveness::Later {S} {
    tacky::clock after 0 [list ::tacky::xmpp::session::liveness::Settle $S]
}

# Whether the wake check runs: a link, or a wait to dial other than the
# offline hold.
proc ::tacky::xmpp::session::liveness::Watched {S} {
    return [expr {[Get $S conn] || [Get $S state] in {waiting connecting}}]
}

# Time passed: the timer, or a test moving the clock.
proc ::tacky::xmpp::session::liveness::Tick {S} {
    if {![Exists $S]} return
    P $S timer ""
    P $S timer_at ""
    set now [Now]
    set conn [Get $S conn]
    if {[Watched $S]} {
        set jumped [Overdue $S $conn]
        P $S last_wall [Wall]
        P $S last_mono $now
        if {$jumped && $conn} {
            P $S last_read $now
            # What is read until the probe is answered may be the kernel's
            # buffer from before the sleep (Inbound, heard_wall).
            P $S slept 1
            session::Log $S debug "the clock jumped: the process slept; treating it as a network change"
            NetworkChanged $S
        } elseif {$jumped} {
            # The wait's monotonic deadline may have stood still in the sleep.
            session::Log $S debug "the clock jumped: the process slept; redialling now"
            NetworkChanged $S
        }
    }
    # The timer is re-armed even when settling fails: an error here must
    # not leave the session with no deadline watched.
    if {[catch {Settle $S} msg opts]} {
        if {[Exists $S]} { Arm $S [Now] }
        return -options $opts $msg
    }
}

proc ::tacky::xmpp::session::liveness::TickAll {} {
    foreach S [array names ::tacky::xmpp::session::State] { Tick $S }
}
