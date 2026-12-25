# The chaos suite: the real client (tacky_client over the real conn, the real
# Rust session and a real socket on loopback, with a real store) against the
# seeded fault peer in chaospeer.tcl. Each scenario floods the client, breaks
# the link in one of the ways a bad network does, and then checks invariants
# over what is left -- the store, the peer's ledger, the event stream the host
# saw -- rather than a scripted transcript.
#
# The invariants (chaospeer.tcl, ::chaos::check_*):
#   inbound   every message the client acknowledged is in the store exactly
#             once, none twice, and in wire order within a chat
#   outbound  every message the client sent reached the server exactly once:
#             resent after a resume when the server never counted it, never
#             when it did; and its row ends confirmed
#   chatlist  what the host was told, folded, equals a fresh `chatlist get`
#   events    a patch names a row the host saw; nothing claims a live session
#             while the connection is down
#   conn      the connection ends connected within a bounded number of
#             attempts, with the session's queues empty; refused dials are
#             spaced by a backoff that never shrinks
#   bounds    the store holds what was sent and nothing else; the process's
#             memory growth under a burst stays within a generous bound
#
# Time: the peer drives its own faults and the suite waits on the event loop
# for what the client does. Two things are real time and cannot be faked from
# here, because the session waits for them on real `after` timers: the
# reconnect backoff, set to {20 40 80 160 320} ms
# here, and the connect watchdog. The watchdog is set to 15 s and is never
# the subject: the peer lives in the client's own interpreter, and while the
# client ingests a burst (one callback per drain of the session's event
# queue, seconds for a thousand stanzas) the peer cannot accept a dial, which
# a shorter watchdog reads as a dead server. Every scenario finishes in
# seconds; every wait is in loop time (::chaos::until).
#
# Seeds: each scenario has a fixed seed, so a run is deterministic; a failure
# names it, and TACKY_CHAOS_SEED=N replays every scenario with N. Soak mode:
# TACKY_CHAOS_ROUNDS=200 runs the flapping scenario that many more times with
# fresh seeds (chaos-soak, skipped otherwise).
#
# Known failures are skipped on a `chaosFindingN` constraint, N being the
# finding's number (no dash in the name: tcltest reads a constraint with an
# operator in it as an expression). Product code is not touched
# from here; a finding is recorded, not fixed.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chaospeer

set ::chaos_backoff {20 40 80 160 320}

# Findings recorded: a scenario constrained on one of
# these is a known failure and skips. Flip one to 1, or set
# TACKY_CHAOS_OPEN=1, to see it fail again. None is open: findings 1-5 were
# fixed on 2026-09-29; a new one adds `N 0` to the list below.
set ::chaos_open [expr {[info exists ::env(TACKY_CHAOS_OPEN)] && $::env(TACKY_CHAOS_OPEN) ne "" && $::env(TACKY_CHAOS_OPEN) != 0}]
foreach {n open} {} {
    testConstraint chaosFinding$n [expr {$open || $::chaos_open}]
}
testConstraint chaosSoak [expr {[info exists ::env(TACKY_CHAOS_ROUNDS)]
    && [string is integer -strict $::env(TACKY_CHAOS_ROUNDS)]
    && $::env(TACKY_CHAOS_ROUNDS) > 0}]

# -- the fixture -------------------------------------------------------------

# A peer seeded with $seed, a tacky front end whose emits are captured in
# ::_emitted, and a real tacky_client dialling the peer. Options:
#   -store-path P   a file-backed store (default: ephemeral)
#   -contacts K     how many contacts the bursts draw from
proc chaos_setup {seed args} {
    array set o [list -store-path "" -contacts 8]
    array set o $args
    set ::_emitted {}
    set ::_sent {}
    set ::_oseq 0
    jlog configure -logproc {apply {{msg} {}}}
    chaospeer create ::chaos -seed $seed -domain 127.0.0.1 -username me \
        -resource desk -contacts $o(-contacts)
    tacky_driver create ::tacky -media-backend remote
    oo::objdefine tacky method emit {module event args} {
        lappend ::_emitted [list $module $event {*}$args]
    }
    set extra {}
    if {$o(-store-path) ne ""} { lappend extra -store-path $o(-store-path) }
    tacky_client c -host 127.0.0.1 -port [chaos port] \
        -username me -password secret -resource desk -allow-plain 1 {*}$extra
    c.conn configure -backoff $::chaos_backoff -connect-timeout 15000
    # sm <Ack> is the modules' alone (conn -onacked), never the host's:
    # heard on the client's bus, in order among the host's events, for the
    # events invariant (nothing acked while the link is down).
    c bus subscribe chaos sm:<Ack> {apply {{args} {
        lappend ::_emitted [list sm <Ack> {*}$args]
    }}}
    # In the clear: with OMEMO on (the default for a chat) a send parks until
    # the contact's device list resolves, and this peer has no devices to
    # offer. What is under test is the stream, not the ratchet.
    foreach contact [chaos contacts] {
        c omemo set_enabled -jid $contact -value 0
    }
}

proc chaos_cleanup {} {
    catch {c destroy}
    catch {tacky destroy}
    catch {chaos destroy}
    jlog configure -logproc ""
}

proc chaos_connect {} {
    c connect
    if {![::chaos::until {[c conn state] eq "connected"} 8000]} {
        error "the client never connected: [c conn state]"
    }
    # The bind-time flurry (presence, carbons, roster, MDS, the MAM catchup,
    # OMEMO) and the peer's answers.
    ::chaos::settle ::chaos c 100
}

# The number of `ready` events the peer has recorded: one per session, fresh
# or resumed.
proc chaos_readies {} {
    llength [lsearch -all -index 0 [chaos peer events] ready]
}

proc chaos_wait_ready {n {timeout 10000}} {
    if {![::chaos::until {[chaos_readies] >= $n} $timeout]} {
        error "no ready #$n within ${timeout}ms; peer events: [lmap e [chaos peer events] {lindex $e 0}]"
    }
}

# Until the client has acknowledged everything the peer sent on the current
# session (the peer's own count is what an <a/> answers to). A stanza the
# peer sent after its last <r/> -- an iq result, say -- is asked about again,
# as a server's periodic <r/> would. Loop time, as every wait here.
proc chaos_wait_acked {{timeout 20000}} {
    for {set left $timeout} {$left > 0} {incr left -400} {
        if {[::chaos::until {[chaos last-ack] >= [chaos sent-count]} 400]} return
        chaos peer request-ack
    }
    error "the client never acked [chaos sent-count] (last ack [chaos last-ack]) within ${timeout}ms of loop time"
}

# Until the session holds nothing unacknowledged: every send has its <a/>.
# Not an error when it does not happen; check_conn reports it.
proc chaos_wait_confirmed {{timeout 5000}} {
    ::chaos::until {[dict get [c conn status] unacked] == 0} $timeout
}

# Send n messages from the client, round-robin over the peer's contacts.
proc chaos_send {n} {
    set contacts [chaos contacts]
    for {set i 0} {$i < $n} {incr i} {
        set body o-[incr ::_oseq]
        lappend ::_sent $body
        c message send -chat [lindex $contacts [expr {$::_oseq % [llength $contacts]}]] -body $body
    }
}

# Until the peer holds every message the client sent so far.
proc chaos_wait_received {{timeout 10000}} {
    set n [llength $::_sent]
    if {![::chaos::until {[dict size [chaos client-messages]] >= $n} $timeout]} {
        error "the peer holds [dict size [chaos client-messages]] of $n sent within ${timeout}ms"
    }
}

proc chaos_rows {} { c message messagestore rows }

# Every invariant at once. -waits is the number of reconnects allowed,
# -skip names checks a scenario cannot make (a lying server, say).
proc chaos_check {args} {
    array set o {-waits 1 -skip {}}
    array set o $args
    set rows [chaos_rows]
    set v {}
    if {"inbound" ni $o(-skip)}  { lappend v {*}[::chaos::check_inbound ::chaos $rows] }
    if {"outbound" ni $o(-skip)} { lappend v {*}[::chaos::check_outbound ::chaos $rows $::_sent] }
    if {"chatlist" ni $o(-skip)} { lappend v {*}[::chaos::check_chatlist c] }
    if {"events" ni $o(-skip)}   { lappend v {*}[::chaos::check_events] }
    if {"conn" ni $o(-skip)}     { lappend v {*}[::chaos::check_conn c $o(-waits)] }
    return $v
}

# The test's result: "" when nothing is wrong, otherwise the seed and the
# violations (the first twelve; a flood of one kind says the same thing).
proc chaos_report {seed violations} {
    if {![llength $violations]} { return "" }
    set shown [lrange $violations 0 11]
    if {[llength $violations] > 12} {
        lappend shown "... and [expr {[llength $violations] - 12}] more"
    }
    return "seed $seed, [llength $violations] violation(s):\n  [join $shown "\n  "]"
}

# Rows of kind message in the store.
proc chaos_message_rows {} {
    lmap r [chaos_rows] { if {[dict get $r kind] ne "message"} continue; set r }
}

# -- bursts ------------------------------------------------------------------

test chaos-burst-messages {1500 messages from eight contacts in one write: each stored once, in order, the chat list agrees, memory stays bounded} \
    -setup {chaos_setup [set seed [::chaos::seed 101]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        set rss0 [::chaos::rss_kb]
        chaos hold
        chaos burst -messages 1500 -ack-every 100
        chaos release
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 0]
        set n [llength [chaos_message_rows]]
        if {$n != 1500} { lappend v "store holds $n message rows, 1500 were sent" }
        set grew [expr {[::chaos::rss_kb] - $rss0}]
        if {$grew > 250000} { lappend v "RSS grew by ${grew}kB over 1500 messages" }
        chaos_report $seed $v
    } -result {}

test chaos-burst-presence {1500 presences interleaved with 200 messages: presence is not history, the messages are all there} \
    -setup {chaos_setup [set seed [::chaos::seed 102]] -contacts 40} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos burst -messages 200 -presences 1500 -ack-every 100
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 0]
        set n [llength [chaos_message_rows]]
        if {$n != 200} { lappend v "store holds $n message rows, 200 messages were sent" }
        chaos_report $seed $v
    } -result {}

# A transport's login flood: the server asks for an ack every 100 stanzas
# while thousands are still on the way, and past its unacked limit
# (ejabberd's max_ack_queue, 5000) it closes the stream -- after which the
# transport sends everything again. The client's <a/>s must rise while the
# flood is being handled (client.tcl says durable every 50 stanzas and from
# a timer, the session sends the <a/> it owes each time), not jump from the
# count before the burst to the final one once the queue drains, as they did
# when the only durable was an idle callback the busy queue never reached.
test chaos-burst-acks-advance {3000 presences with an <r/> every 100: the h the client acknowledges rises during the burst, not only at its end} \
    -setup {chaos_setup [set seed [::chaos::seed 103]] -contacts 40} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos_wait_acked
        set base [chaos last-ack]
        set sid [chaos peer sid]
        set from [llength [chaos peer events]]
        chaos burst -presences 3000 -ack-every 100
        chaos_wait_acked 60000
        set final [chaos last-ack]
        set v {}
        if {$final != [chaos sent-count]} { lappend v "last ack $final, [chaos sent-count] sent" }
        set mids {}
        set prev $base
        foreach ev [lrange [chaos peer events] $from end] {
            lassign $ev kind h esid
            if {$kind ne "ack" || $esid ne $sid} continue
            if {$h < $prev} { lappend v "ack h=$h after h=$prev" }
            set prev $h
            if {$h > $base && $h < $final} { lappend mids $h }
        }
        set mids [lsort -integer -unique $mids]
        # An ack at least every 50 handled, give or take where the reads fall:
        # 3000 stanzas leave room for 59; ask for a third of that.
        if {[llength $mids] < 20} {
            lappend v "[llength $mids] acks between h=$base and h=$final during the burst: $mids"
        }
        chaos_report $seed $v
    } -result {}

proc chaos_mam_pages {seed skip} {
    chaos mam-archive 140
    chaos_connect
    if {![::chaos::until {[llength [chaos_message_rows]] >= 140} 15000]} {
        error "only [llength [chaos_message_rows]] of 140 archived messages stored"
    }
    chaos peer request-ack
    chaos_wait_acked
    ::chaos::settle ::chaos c
    set v [chaos_check -waits 0 -skip $skip]
    set n [llength [chaos_message_rows]]
    if {$n != 140} { lappend v "store holds $n message rows, the archive had 140" }
    set catchups [lsearch -all -inline -index 1 $::_emitted <CatchupDone>]
    if {![llength $catchups]} { lappend v "no message <CatchupDone> was emitted" }
    return [chaos_report $seed $v]
}

test chaos-mam-pages-chatlist {the catch-up walks three XEP-0059 pages of the archive: 140 archived messages stored once, in order, and the unread counts the host was told equal the store's once every page is in} \
    -setup {chaos_setup [set seed [::chaos::seed 103]]} -cleanup chaos_cleanup \
    -body { chaos_mam_pages $seed {} } -result {}

test chaos-duplicates {a fifth of a burst delivered twice with the same stanza-id: stored once} \
    -setup {chaos_setup [set seed [::chaos::seed 112]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos burst -messages 400 -dup 0.2 -ack-every 50
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 0]
        set n [llength [chaos_message_rows]]
        if {$n != 400} { lappend v "store holds $n message rows, 400 distinct were sent" }
        chaos_report $seed $v
    } -result {}

test chaos-reorder {a burst shuffled within windows of seven, presences between: the store shows the wire order} \
    -setup {chaos_setup [set seed [::chaos::seed 113]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos burst -messages 400 -presences 100 -reorder 7 -ack-every 50
        chaos_wait_acked
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits 0]
    } -result {}

# -- the link breaks ---------------------------------------------------------

test chaos-drop-after-bytes {the socket dies mid-stanza inside a flushed burst: the session resumes, the server replays, nothing is lost or doubled} \
    -setup {chaos_setup [set seed [::chaos::seed 104]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos_send 5
        chaos_wait_received
        chaos hold
        chaos burst -messages 300 -ack-every 50
        # Somewhere between a fifth and four fifths of the way in.
        chaos drop-after-bytes [expr {[chaos held-bytes] / 5 + [chaos rng int [expr {3 * [chaos held-bytes] / 5}]]}]
        chaos release
        chaos_wait_ready 2
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 1]
        set n [llength [chaos_message_rows]]
        if {$n != 305} { lappend v "store holds $n message rows, 300 in and 5 out" }
        chaos_report $seed $v
    } -result {}

test chaos-drop-on-nth-stanza {the server cuts the link on the client's Nth stanza and forgets the last two: they are resent after the resume, the rest are not} \
    -setup {chaos_setup [set seed [::chaos::seed 105]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        # No <a/> until the drop, or the two "lost" ones would have been
        # acknowledged already and be the client's to forget.
        chaos withhold-acks
        chaos drop-on-stanza [expr {[chaos handled-count] + 12 + [chaos rng int 10]}] 2
        chaos_send 30
        chaos_wait_ready 2
        chaos_wait_received
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits 1]
    } -result {}

test chaos-stall-then-flush {the server goes silent while both sides queue, then floods: acks and replies land, nothing doubles} \
    -setup {chaos_setup [set seed [::chaos::seed 106]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos hold
        chaos_send 20
        chaos burst -messages 300 -ack-every 60
        ::chaos::settle ::chaos c 100 2000
        chaos release
        chaos_wait_acked
        chaos_wait_received
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits 0]
    } -result {}

test chaos-malformed-stanza {a not-well-formed stanza in a burst: the stream is torn down, the session resumed, everything arrives once} \
    -setup {chaos_setup [set seed [::chaos::seed 115]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos burst -messages 200 -malformed-at [expr {60 + [chaos rng int 100]}] -ack-every 40
        chaos_wait_ready 2
        chaos peer request-ack
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 1]
        set n [llength [chaos_message_rows]]
        if {$n != 200} { lappend v "store holds $n message rows, 200 were sent" }
        chaos_report $seed $v
    } -result {}

test chaos-carbons-on-reconnect {carbons of both directions and fresh messages pour in the moment the session is resumed with sends in flight} \
    -setup {chaos_setup [set seed [::chaos::seed 114]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos withhold-acks
        chaos_send 6
        chaos_wait_received
        chaos drop 2
        chaos_wait_ready 2
        chaos burst -messages 100 -carbons 40 -sent-carbons 40 -ack-every 30
        chaos_wait_acked
        chaos_wait_received
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 1]
        set n [llength [chaos_message_rows]]
        if {$n != 186} { lappend v "store holds $n message rows, 100 in, 80 carbons, 6 out" }
        chaos_report $seed $v
    } -result {}

test chaos-flapping {six rounds of traffic both ways, each ended by a seeded fault: the session survives them all} \
    -setup {chaos_setup [set seed [::chaos::seed 116]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        set rounds 6
        for {set round 1} {$round <= $rounds} {incr round} {
            set fault [chaos rng pick {drop lose cut malformed}]
            # A "lost" stanza is one the server never acknowledged.
            if {$fault eq "lose"} { chaos withhold-acks }
            chaos_send [expr {1 + [chaos rng int 4]}]
            chaos_wait_received
            if {$fault eq "cut"} { chaos hold }
            chaos burst -messages [expr {20 + [chaos rng int 40]}] \
                -presences [chaos rng int 20] -ack-every 10 \
                -malformed-at [expr {$fault eq "malformed" ? 5 + [chaos rng int 15] : -1}]
            switch -- $fault {
                drop { chaos drop 0 }
                lose { chaos drop [expr {1 + [chaos rng int 2]}] }
                cut {
                    chaos drop-after-bytes [expr {100 + [chaos rng int [expr {[chaos held-bytes] - 100}]]}]
                    chaos release
                }
            }
            chaos_wait_ready [expr {$round + 1}]
        }
        chaos_wait_acked
        chaos_wait_received
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits $rounds]
    } -result {}

test chaos-refused-dials-backoff {the server refuses four dials in a row: the client comes back on the fifth, and the gaps between attempts never shrink} \
    -setup {chaos_setup [set seed [::chaos::seed 117]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos peer configure -refuse-dials 4
        chaos drop 0
        chaos_wait_ready 2 15000
        ::chaos::settle ::chaos c
        lassign [::chaos::check_backoff ::chaos $::chaos_backoff] v intervals
        lappend v {*}[chaos_check -waits 5 -skip {inbound outbound}]
        if {[llength $intervals] != 3} { lappend v "expected 3 gaps between 4 refused dials, saw: $intervals" }
        chaos_report $seed $v
    } -result {}

test chaos-resume-survives-a-refused-dial {the server drops the link and refuses the first redial: the second must still resume the session and get its queued stanzas} \
    -setup {chaos_setup [set seed [::chaos::seed 120]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos peer configure -refuse-dials 1
        chaos drop 0
        # Delivered to the hibernated session: a server queues these for the
        # resume (XEP-0198 §5).
        chaos burst -messages 12
        chaos_wait_ready 2 15000
        chaos peer request-ack
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 2]
        set ready [lindex [lsearch -all -inline -index 0 [chaos peer events] ready] end]
        if {[lindex $ready 1] != 1} { lappend v "the second redial bound afresh instead of resuming: [lmap e [chaos peer events] {if {[lindex $e 0] in {stanza ack ack-requested}} continue; set e}]" }
        set n [llength [chaos_message_rows]]
        if {$n != 12} { lappend v "store holds $n message rows, 12 were queued for the session" }
        chaos_report $seed $v
    } -result {}

# -- resumption, honest and otherwise ------------------------------------------

test chaos-resume-refused-with-h {the server refuses the resume but says how far it got (XEP-0198 §5): only what it never counted is resent} \
    -setup {chaos_setup [set seed [::chaos::seed 109]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos peer configure -refuse-resume 1
        chaos withhold-acks
        chaos_send 8
        chaos_wait_received
        chaos drop 3
        chaos_wait_ready 2
        chaos_wait_received
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits 1]
    } -result {}

test chaos-refused-resume-slow-ack {as above, but the fresh stream's first <a/> comes after the MAM catch-up: a replayed stanza must still go out once} \
    -setup {chaos_setup [set seed [::chaos::seed 110]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos peer configure -refuse-resume 1 -answer-r 0
        chaos_send 8
        chaos_wait_received
        chaos drop 3
        chaos_wait_ready 2
        # The catch-up query is answered (empty, complete); the acks are not.
        ::chaos::settle ::chaos c 200
        chaos peer ack [chaos handled-count]
        chaos peer configure -answer-r 1
        chaos_wait_received
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        chaos_report $seed [chaos_check -waits 1]
    } -result {}

test chaos-resume-refused-without-h {the server refuses the resume and names no count: everything unacknowledged goes out again and every row ends confirmed} \
    -setup {chaos_setup [set seed [::chaos::seed 111]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos peer configure -refuse-resume 1
        chaos withhold-acks
        chaos resume-h omit
        chaos_send 8
        chaos_wait_received
        chaos drop 3
        chaos_wait_ready 2
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        # Without an h the client cannot know what arrived: the five the
        # server counted come again, so arrival counts are not checked, the
        # rows' confirmation and everything else is.
        set v [chaos_check -waits 1 -skip outbound]
        foreach r [chaos_message_rows] {
            if {[dict get $r own_id] ne "" && [dict get $r server_status] ne ""} {
                lappend v "\"[dict get $r body]\" is still [dict get $r server_status]"
            }
        }
        set counts [chaos client-messages]
        if {[dict size $counts] != 8} { lappend v "the server holds [dict size $counts] of 8 sent" }
        chaos_report $seed $v
    } -result {}

test chaos-resume-h-too-high {<resumed h/> claims more than the client ever sent: a stream error, and the stanzas the server never counted are neither confirmed nor sent twice} \
    -setup {chaos_setup [set seed [::chaos::seed 107]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos withhold-acks
        chaos_send 6
        chaos_wait_received
        chaos resume-h high 3
        chaos drop 2
        chaos_wait_ready 2
        chaos peer ack [chaos handled-count]
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        # XEP-0198 §4: an h above the send count is a stream error, and the
        # stanzas stay unacknowledged. So two waits -- the drop, then the
        # refused resume -- and a fresh bind on which the session sends its
        # whole queue again: after a count it cannot trust it has none, and
        # the four the server did hold come twice (the same @id, which
        # XEP-0359 lets it recognise). The two it never counted come once
        # (not a second time from RetryPending), and
        # every row ends confirmed by an ack that covered it.
        set v [chaos_check -waits 2 -skip outbound]
        set said 0
        foreach ev $::_emitted {
            if {[lrange $ev 0 1] eq {conn <ConnError>}
                    && [string match *handled-count-too-high* [dict get [lrange $ev 2 end] -message]]} {
                set said 1
            }
        }
        if {!$said} { lappend v "no handled-count-too-high stream error was reported" }
        set counts [chaos client-messages]
        set rows [chaos_message_rows]
        foreach body $::_sent i {1 2 3 4 5 6} {
            set row ""
            foreach r $rows {
                if {[dict get $r body] eq $body && [dict get $r own_id] ne ""} { set row $r; break }
            }
            if {$row eq ""} { lappend v "no row for our own \"$body\""; continue }
            set id [dict get $row own_id]
            set k [expr {[dict exists $counts $id] ? [dict get $counts $id] : 0}]
            set want [expr {$i <= 4 ? {1 2} : 1}]
            if {$k ni $want} { lappend v "\"$body\" (id $id) reached the server $k times, expected [join $want { or }]" }
            if {[dict get $row server_status] ne ""} {
                lappend v "\"$body\" (id $id) is still [dict get $row server_status], server got it $k times"
            }
        }
        chaos_report $seed $v
    } -result {}

test chaos-resume-h-too-low {<resumed h/> claims less than the server handled: the client resends what the server already has and stays healthy} \
    -setup {chaos_setup [set seed [::chaos::seed 108]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos withhold-acks
        chaos_send 6
        chaos_wait_received
        chaos resume-h low 3
        chaos drop 0
        chaos_wait_ready 2
        chaos peer ack [chaos handled-count]
        chaos_wait_confirmed
        ::chaos::settle ::chaos c
        # The server lied low, so three arrive twice at the server by its
        # own doing; the client's rows and stream must be whole.
        set v [chaos_check -waits 1 -skip outbound]
        foreach r [chaos_message_rows] {
            if {[dict get $r own_id] ne "" && [dict get $r server_status] ne ""} {
                lappend v "\"[dict get $r body]\" is still [dict get $r server_status]"
            }
        }
        chaos_report $seed $v
    } -result {}

# Without XEP-0198 nothing acks a send and a 1:1 chat has no echo: the ping
# the session writes behind the sends is what confirms them (RFC 6120 §10.1:
# its answer covers everything before it), within the session rather than at
# the next reconnect's catch-up.
test chaos-no-sm-send-is-confirmed {a server without stream management: a 1:1 send is confirmed in the session, by the ping behind it} \
    -setup {chaos_setup [set seed [::chaos::seed 163]]} -cleanup chaos_cleanup \
    -body {
        chaos peer configure -offer-sm 0
        chaos_connect
        set ::_emitted {}
        chaos_send 2
        chaos_wait_received
        set ok [::chaos::until {[llength [lsearch -all -index 1 $::_emitted <Confirmed>]] >= 2} 5000]
        list $ok [dict get [c conn status] sm_enabled] \
            [::chaos::check_outbound ::chaos [chaos_rows] $::_sent]
    } -result {1 0 {}}

test chaos-replay-without-stanza-ids {a server without XEP-0359 replays what the client stored but had not yet made durable: the origin-id is what tells the copies apart} \
    -setup {chaos_setup [set seed [::chaos::seed 119]]} -cleanup chaos_cleanup \
    -body {
        chaos_connect
        chaos hold
        chaos burst -messages 120 -ack-every 30 -stanza-ids 0
        chaos drop-after-bytes [expr {[chaos held-bytes] / 3 + [chaos rng int [expr {[chaos held-bytes] / 3}]]}]
        chaos release
        chaos_wait_ready 2
        chaos_wait_acked
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 1 -skip inbound]
        set bodies {}
        foreach r [chaos_message_rows] { dict incr bodies [list [dict get $r chat_jid] [dict get $r body]] }
        dict for {key n} $bodies {
            if {$n > 1} { lappend v "stored $n times: $key" }
        }
        if {[dict size $bodies] != 120} { lappend v "[dict size $bodies] distinct messages stored, 120 were sent" }
        chaos_report $seed $v
    } -result {}

test chaos-the-store-fails-one-of-a-burst {the store is locked for one message in the middle of a burst: it is not acked, and once the link drops the server hands it over again with what followed; each is stored once} \
    -setup {chaos_setup [set seed [::chaos::seed 121]]} -cleanup {
        mock_rename ::tacky_messagestore reconcile {}
        mock_rename ::tacky_messagestore reconcile.real reconcile
        chaos_cleanup
    } -body {
        set ::chaosReads 0
        mock_rename ::tacky_messagestore reconcile reconcile.real
        mock_proc ::tacky_messagestore reconcile {args} {
            if {[incr ::chaosReads] == 60} { error "database is locked" }
            $self reconcile.real {*}$args
        }
        chaos_connect
        chaos burst -messages 120 -ack-every 30
        ::chaos::until {$::chaosReads >= 120} 10000
        ::chaos::settle ::chaos c
        set v {}
        if {[llength [chaos_message_rows]] != 119} { lappend v "[llength [chaos_message_rows]] rows before the drop" }
        if {[chaos last-ack] >= [chaos sent-count]} { lappend v "all of it was acked" }
        chaos drop
        chaos_wait_ready 2
        chaos_wait_acked
        ::chaos::settle ::chaos c
        if {[llength [chaos_message_rows]] != 120} { lappend v "[llength [chaos_message_rows]] rows after it" }
        # (In the store it stands where it came the second time.)
        lappend v {*}[chaos_check -waits 1 -skip inbound]
        chaos_report $seed $v
    } -result {}

# -- the store from scratch -----------------------------------------------------

test chaos-store-reload {a file-backed store after a burst, sends and a drop reopens to the same rows the client saw} \
    -setup {
        set dir [makeDirectory chaos-store-[pid]]
        chaos_setup [set seed [::chaos::seed 118]] -store-path [file join $dir account.sqlite]
    } -cleanup {
        chaos_cleanup
        catch {freshms destroy}
        catch {fresh destroy}
        removeDirectory chaos-store-[pid]
    } -body {
        chaos_connect
        chaos_send 10
        chaos hold
        chaos burst -messages 300 -carbons 20 -ack-every 50
        chaos drop-after-bytes [expr {[chaos held-bytes] / 4 + [chaos rng int [expr {[chaos held-bytes] / 2}]]}]
        chaos release
        chaos_wait_ready 2
        chaos_wait_acked
        chaos_wait_received
        ::chaos::settle ::chaos c
        set v [chaos_check -waits 1]
        set before [lsort [lmap r [chaos_message_rows] {
            list [dict get $r chat_jid] [dict get $r server_id] [dict get $r own_id] [dict get $r body] [dict get $r server_status]
        }]]
        set account [c account_id]
        c destroy
        tacky_store fresh -path [file join $dir account.sqlite]
        tacky_messagestore freshms -store fresh -account $account
        set after [lsort [lmap r [freshms rows] {
            if {[dict get $r kind] ne "message"} continue
            list [dict get $r chat_jid] [dict get $r server_id] [dict get $r own_id] [dict get $r body] [dict get $r server_status]
        }]]
        if {$before ne $after} {
            lappend v "the reopened store differs: [llength $before] rows before, [llength $after] after"
            foreach row $before { if {$row ni $after} { lappend v "lost on reload: $row" } }
            foreach row $after { if {$row ni $before} { lappend v "appeared on reload: $row" } }
        }
        if {[llength $before] != 330} { lappend v "[llength $before] message rows, 300 in, 20 carbons, 10 out" }
        chaos_report $seed $v
    } -result {}

# -- soak --------------------------------------------------------------------------

test chaos-soak {TACKY_CHAOS_ROUNDS rounds of the flapping scenario with fresh seeds} \
    -constraints chaosSoak \
    -body {
        set rounds $::env(TACKY_CHAOS_ROUNDS)
        set base [::chaos::seed 1000]
        set failures {}
        for {set i 0} {$i < $rounds} {incr i} {
            set seed [expr {$base + $i}]
            chaos_setup $seed
            if {[catch {
                chaos_connect
                for {set round 1} {$round <= 4} {incr round} {
                    set fault [chaos rng pick {drop lose cut malformed}]
                    if {$fault eq "lose"} { chaos withhold-acks }
                    chaos_send [expr {1 + [chaos rng int 4]}]
                    chaos_wait_received
                    if {$fault eq "cut"} { chaos hold }
                    chaos burst -messages [expr {10 + [chaos rng int 60]}] \
                        -presences [chaos rng int 30] -carbons [chaos rng int 5] \
                        -ack-every [expr {5 + [chaos rng int 20]}] \
                        -reorder [chaos rng pick {0 0 3 5}] \
                        -dup [chaos rng pick {0 0 0.05}] \
                        -malformed-at [expr {$fault eq "malformed" ? [chaos rng int 10] : -1}]
                    switch -- $fault {
                        drop { chaos drop 0 }
                        lose { chaos drop [expr {1 + [chaos rng int 3]}] }
                        cut {
                            chaos drop-after-bytes [expr {100 + [chaos rng int [expr {max([chaos held-bytes] - 100, 1)}]]}]
                            chaos release
                        }
                    }
                    chaos_wait_ready [expr {$round + 1}]
                }
                chaos_wait_acked
                chaos_wait_received
                chaos_wait_confirmed
                ::chaos::settle ::chaos c
                set v [chaos_check -waits 4]
            } err]} {
                set v [list "error: $err"]
            }
            if {[llength $v]} { lappend failures [chaos_report $seed $v] }
            chaos_cleanup
        }
        if {[llength $failures]} {
            return "[llength $failures] of $rounds rounds failed:\n[join $failures \n]"
        }
        return ""
    } -result {}
