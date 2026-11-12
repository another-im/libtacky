# Model-based fuzzer for stream management (XEP-0198): a simulated server
# drives one Tcl session (tacky/xmpp/session/, over mock_stream.tcl) through
# random sends both ways, links cut with bytes in flight in either
# direction, reads and writes interleaved at random, <r/> and <a/> from
# either side at any time, resumes the server grants or refuses (with or
# without an h), sessions that time out, a server restart that forgets them,
# dials refused, the host handling and making durable at its own pace,
# withdrawing requests, closing, suspending and connecting again -- on a
# virtual clock, so each seed replays exactly.
#
# The oracle is XEP-0198 and what a host relies on, never what sm.tcl does
# today:
#
#   outbound  every stanza the host sent reaches the server (lost); none is
#             reported `acked` unless the server had it (acked-unreceived),
#             twice (acked-twice) or out of order (acked-order); the
#             stanzas reach the server in the order sent (out-of-order);
#             none is written again on a stream that resumed a session that
#             counted it (duplicate-in-session), nor on a fresh one after a
#             <failed h/> that counted it (resent-after-failed-h); a
#             request withdrawn is not written after (withdrawn-sent); a
#             request whose answer reached the client is not asked again
#             (answered-iq-replayed); at the end nothing waits (stuck-*).
#   inbound   no <a/> or <resume h/> covers a stanza the host has not made
#             durable (ack-before-durable), nor more than the server sent
#             (client-h-too-high), nor less than an earlier one
#             (client-h-backwards); the host's h has no gaps (h-gap) and
#             repeats only across a new stream (h-repeat); every message
#             the server sent reaches the host (undelivered); a resumed
#             stream does not bring back what the host made durable and the
#             server was told of (redelivered-durable); at the end, with
#             everything durable, the client's answer to <r/> covers all of
#             it (ack-short).
#   protocol  no stanza before the bind (stanza-before-bind); a server h
#             above what was sent is answered with XEP-0198 §4's
#             <handled-count-too-high/> (lie-unanswered); <enable/> once
#             per stream (enable-twice).
#
# Where servers differ the seed draws one: whether <failed/> carries an h
# (XEP-0198 1.6 does), the resumption window, how often the server asks
# <r/> and answers one, whether it acks unasked, and -- rarely -- a server
# that does not offer stream management at all (then nothing resumes, so a
# stanza on a stream that died unconfirmed may be lost by design: only
# what a host could be lied to about is checked) and a server that lies
# about h (-liar 1 forces it).
#
# -wrap out starts each fresh session's outbound count a few stanzas short
# of 2^32 (white-box: the session's counters are set after its Settle), so
# the arithmetic mod 2^32 runs through the wrap; -wrap both the inbound
# count too, which sm.tcl's SessionDurable reads as "the host is behind"
# from 2^31 on (a session that has received 2^31 stanzas) -- so expect
# that one finding to drown the rest there.
#
#   tclsh9.0 tests/client/sm_fuzz.tcl ?-from 1 -to 200? ?-events 300?
#       ?-seed N -v 1? ?-quiet 0? ?-wrap out|both? ?-liar 0|1? ?-nosm 0|1?
#
# Prints one line per seed with findings, then each category with the seeds
# that hit it. -seed N -v 1 replays one seed with its event log. FUZZ_LOG=1
# prints the session's log lines too.
set ::FUZZ_OPTS [dict create -from 1 -to 200 -seed "" -v 0 -events 300 -quiet 1 \
    -wrap "" -liar "" -nosm ""]
if {![info exists ::FUZZ_LIB]} {
    foreach {k v} $argv { dict set ::FUZZ_OPTS $k $v }
    set argv {}
}
set tree [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $tree tacky] {*}[glob -nocomplain -type d \
    [file join $tree _build ext *]] [file join $tree tests client]
package require tacky::xmpp::client
package require tacky::mockstream

namespace eval sim {
    variable findings {}
    variable log {}
    variable verbose 0
    variable rng 1
    proc srand {s} { variable rng; set rng [expr {($s * 2654435761 + 7) % 2147483647}]; if {$rng == 0} {set rng 1} }
    proc rnd {} { variable rng; set rng [expr {($rng * 48271) % 2147483647}]; return $rng }
    proc pick {l} { lindex $l [expr {[rnd] % [llength $l]}] }
    proc chance {p} { expr {([rnd] % 10000) < $p * 10000} }
    proc between {a b} { expr {$a + [rnd] % ($b - $a + 1)} }
    proc say {args} { variable log; variable verbose; lappend log [join $args]; if {$verbose} { puts [join $args] } }
    proc fail {cat msg} {
        variable findings
        say "FINDING $cat: $msg"
        lappend findings [list $cat $msg]
    }
}

# 32-bit counts: a + n, and how far a is ahead of b (>= 2^31: behind).
# lappend to the list at d(k1)(k2).
proc nlappend {var k1 k2 val} {
    upvar 1 $var d
    set l [dict get $d $k1 $k2]
    lappend l $val
    dict set d $k1 $k2 $l
}
proc u32 {x} { expr {$x & 0xFFFFFFFF} }
proc ahead {a b} { expr {($a - $b) & 0xFFFFFFFF} }
proc behind {a b} { expr {[ahead $a $b] >= 0x80000000} }

# --- virtual time -----------------------------------------------------------
#
# The session's clock is mock_stream's; every `after` of a positive delay
# waits on it and fires as sim::advance passes it. `after 0` and `after
# idle` stay real: `update` runs them.

namespace eval vt { variable timers {}; variable seq 0; variable on 0 }
rename ::after ::_smRealAfter
proc ::after {args} {
    if {$::vt::on} {
        set a0 [lindex $args 0]
        if {[string is entier -strict $a0] && $a0 > 0 && [llength $args] > 1} {
            set id vafter#[incr ::vt::seq]
            dict set ::vt::timers $id [list [expr {[mockstream::Now] + $a0}] $::vt::seq \
                [concat {*}[lrange $args 1 end]]]
            return $id
        }
        if {$a0 eq "cancel" && [llength $args] == 2 && [dict exists $::vt::timers [lindex $args 1]]} {
            dict unset ::vt::timers [lindex $args 1]
            return
        }
    }
    tailcall ::_smRealAfter {*}$args
}

proc sim::advance {ms} {
    set target [expr {[mockstream::Now] + $ms}]
    while 1 {
        set best ""
        dict for {id t} $::vt::timers {
            lassign $t due seq
            if {$due > $target} continue
            if {$best eq "" || $due < [lindex $bt 0] || ($due == [lindex $bt 0] && $seq < [lindex $bt 1])} {
                set best $id; set bt $t
            }
        }
        if {$best eq ""} break
        dict unset ::vt::timers $best
        set step [expr {[lindex $bt 0] - [mockstream::Now]}]
        if {$step > 0} { mockstream::advance $step }
        if {[catch {uplevel #0 [lindex $bt 2]} err]} { fail error "timer: $err" }
        pump
    }
    set step [expr {$target - [mockstream::Now]}]
    if {$step > 0} { mockstream::advance $step }
    pump
}

# What reached the wire is the server's to read: taken before mock_stream
# forgets it (a destroyed handle's text went to its orphans).
rename mockstream::wire mockstream::_wire
proc mockstream::wire {h} { srv::Pull $h; return "" }

# --- the server --------------------------------------------------------------
#
# conns: handle -> dict phase (pre authed post bound ready), opens, sid, sm,
#   enabled, inbox (elements on the wire, not read yet), outbox (what the
#   server wrote and the client has not read), dead, n (order)
# sessions: sid -> dict in_h out_h acked_h out {{seq id xml} ..} conn
#   detached max ended got (ids received, for duplicates) failed_h_given

namespace eval srv {
    variable conns {}
    variable sessions {}
    variable offline {}
    variable sidSeq 0
    variable connSeq 0
    variable msgSeq 0
    variable profile {}
    variable faults 1
    # the ids each host stanza arrived with: id -> {{sid seq} ..}
    variable recv {}
    variable firstOrder {}
    variable answered {}
    variable noResend {}
    variable wrapAt ""
    variable wrapIn 0
}

proc srv::NS {} { return urn:xmpp:sm:3 }
proc srv::P {k} { variable profile; dict get $profile $k }

proc srv::Pull {h} {
    variable conns
    if {![info exists ::mockstream::H($h)]} return
    set items [dict get $::mockstream::H($h) out]
    dict set ::mockstream::H($h) out {}
    if {![dict exists $conns $h]} return
    if {[dict get $conns $h dead]} return
    foreach item $items {
        lassign $item what data
        switch -- $what {
            open  { nlappend conns $h inbox [list open $data] }
            send  {
                set id [dict getdef [dict get $data attrs] id ""]
                if {[dict exists $::model::withdrawnAt $id]} {
                    sim::fail withdrawn-sent "$id withdrawn, then written on $h"
                }
                nlappend conns $h inbox [list el $data]
            }
            close { nlappend conns $h inbox [list close $data] }
        }
    }
}

proc srv::PullAll {} {
    foreach h [mockstream::handles] { Pull $h }
}

proc srv::Out {h xml} {
    variable conns
    if {![dict exists $conns $h] || [dict get $conns $h dead]} return
    nlappend conns $h outbox [list el $xml]
}

# New dials: accepted (opened, header, the SASL features) or refused.
proc srv::Accept {} {
    variable conns
    variable connSeq
    variable faults
    foreach h [mockstream::handles] {
        if {[dict exists $conns $h]} continue
        set m $::mockstream::H($h)
        if {[dict get $m config] eq "" || [dict get $m closed]} continue
        if {$faults && [sim::chance 0.08]} {
            dict set conns $h [dict create dead 1 n [incr connSeq] inbox {} outbox {}]
            sim::say "  dial $h refused"
            mockstream::closed $h refused "connection refused"
            continue
        }
        dict set conns $h [dict create phase pre opens 0 sid "" enabled 0 inbox {} \
            outbox {} dead 0 n [incr connSeq] smOffered [expr {![P nosm]}]]
        sim::say "  dial $h accepted"
        mockstream::opened $h
        mockstream::header $h
        Out $h "<stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms></stream:features>"
    }
}

# The conn the client talks on now, or "".
proc srv::Cur {} {
    variable conns
    set best ""
    dict for {h c} $conns {
        if {![dict get $c dead]} { set best $h }
    }
    return $best
}

proc srv::Now {} { mockstream::Now }

# A connection gone: its session waits for a resume (or ends, when the
# stream was closed cleanly, or never had stream management).
proc srv::Kill {h {clean 0}} {
    variable conns
    variable sessions
    if {![dict exists $conns $h] || [dict get $conns $h dead]} return
    dict set conns $h dead 1
    dict set conns $h inbox {}
    dict set conns $h outbox {}
    set sid [dict get $conns $h sid]
    if {$sid ne "" && [dict exists $sessions $sid] && [dict get $sessions $sid conn] eq $h} {
        dict set sessions $sid conn ""
        dict set sessions $sid detached [Now]
        if {$clean || ![dict get $sessions $sid resumable]} { EndSession $sid "stream closed" }
    }
}

# A session that can no longer be resumed: what it sent and was never
# acknowledged goes to the offline store (messages; an iq's answer is
# dropped, as servers drop them for a resource gone).
proc srv::EndSession {sid why} {
    variable sessions
    variable offline
    if {![dict exists $sessions $sid] || [dict get $sessions $sid ended]} return
    dict set sessions $sid ended 1
    set n 0
    foreach e [dict get $sessions $sid out] {
        lassign $e seq id xml
        if {[string match s-* $id]} { lappend offline [list $id $xml]; incr n }
    }
    dict set sessions $sid out {}
    sim::say "  session $sid ended ($why): $n to offline"
    set h [Cur]
    if {$h ne "" && [dict get $::srv::conns $h phase] eq "ready" && [llength $offline]} {
        set waiting $offline
        set offline {}
        foreach e $waiting { Emit {*}$e }
    }
}

# A stanza from the server to the client, counted on the session it goes on.
proc srv::Emit {id xml} {
    variable conns
    variable sessions
    variable offline
    # The newest session not ended takes it, counted, and writes it to its
    # stream when it has one; a session waiting for its resume keeps it.
    set sid ""
    dict for {k v} $sessions { if {![dict get $v ended]} { set sid $k } }
    if {$sid ne ""} {
        set seq [u32 [expr {[dict get $sessions $sid out_h] + 1}]]
        dict set sessions $sid out_h $seq
        nlappend sessions $sid out [list $seq $id $xml]
        set h [dict get $sessions $sid conn]
        if {$h ne "" && ![dict get $conns $h dead] && [dict get $conns $h phase] eq "ready"} {
            Out $h $xml
        }
        return
    }
    # No stream management: a stream bound now takes it, uncounted.
    set h [Cur]
    if {$h ne "" && [dict get $conns $h phase] eq "ready" && ![dict get $conns $h enabled]} {
        Out $h $xml
        return
    }
    if {[string match s-* $id]} { lappend offline [list $id $xml] }
}

proc srv::Message {} {
    variable msgSeq
    set id s-[incr msgSeq]
    dict set ::model::srvSent $id 1
    sim::say "server sends $id"
    Emit $id "<message from='you@example.test/p' to='me@example.test/desk' type='chat' id='$id'><body>$id</body></message>"
}

proc srv::Expired {sid} {
    variable sessions
    set s [dict get $sessions $sid]
    if {[dict get $s ended]} { return 1 }
    if {[dict get $s conn] ne ""} { return 0 }
    return [expr {[Now] - [dict get $s detached] > [dict get $s max] * 1000}]
}

# The client's h (on <a/> or <resume/>) against session $sid: no more than
# was sent, no less than before, and nothing it covers not durable.
proc srv::ClientH {sid h what} {
    variable sessions
    set s [dict get $sessions $sid]
    if {[ahead $h [dict get $s out_h]] != 0 && ![behind $h [dict get $s out_h]]} {
        sim::fail client-h-too-high "$what h=$h but the server sent [dict get $s out_h] on $sid"
        return
    }
    if {[behind $h [dict get $s acked_h]]} {
        sim::fail client-h-backwards "$what h=$h after h=[dict get $s acked_h] on $sid"
        return
    }
    set keep {}
    foreach e [dict get $s out] {
        lassign $e seq id
        if {![behind $h $seq]} {
            if {![dict exists $::model::durable $id]} {
                sim::fail ack-before-durable "$what h=$h covers $id (seq $seq) the host has not made durable"
            }
            dict set ::model::serverToldAcked $id 1
        } else {
            lappend keep $e
        }
    }
    dict set sessions $sid out $keep
    dict set sessions $sid acked_h $h
}

proc srv::Attr {node k} { dict getdef [dict get $node attrs] $k "" }

# The server reads one item from the oldest connection with something unread.
proc srv::ReadOne {} {
    variable conns
    set pick ""
    dict for {h c} $conns {
        if {![dict get $c dead] && [llength [dict get $c inbox]]} { set pick $h; break }
    }
    if {$pick eq ""} { return 0 }
    set inbox [dict get $conns $pick inbox]
    dict set conns $pick inbox [lrange $inbox 1 end]
    Read $pick [lindex $inbox 0]
    return 1
}

proc srv::Read {h item} {
    variable conns
    variable sessions
    variable sidSeq
    variable noResend
    lassign $item what node
    switch -- $what {
        open {
            dict set conns $h opens [expr {[dict get $conns $h opens] + 1}]
            if {[dict get $conns $h opens] == 2} {
                nlappend conns $h outbox [list hdr [dict create id s[dict get $conns $h n]-2]]
                set f "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"
                if {[dict get $conns $h smOffered]} { append f "<sm xmlns='urn:xmpp:sm:3'/>" }
                Out $h "<stream:features>$f</stream:features>"
                dict set conns $h phase post
            }
            return
        }
        close {
            sim::say "  server read the client's footer on $h"
            Kill $h 1
            return
        }
    }
    set tag [dict get $node tag]
    set ns [dict get $node ns]
    set phase [dict get $conns $h phase]
    if {$ns eq [NS]} { ReadSm $h $node; return }
    if {$tag eq "auth"} {
        Out $h "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"
        dict set conns $h phase authed
        return
    }
    if {$tag eq "error"} {
        set kids [lmap c [dict get $node children] { dict get $c tag }]
        sim::say "  server read a stream error from the client: $kids"
        if {"handled-count-too-high" in $kids} { dict set conns $h lieAnswered 1 }
        Kill $h
        return
    }
    if {$tag ni {message presence iq}} {
        sim::say "  server read <$tag xmlns='$ns'>"
        return
    }
    set id [Attr $node id]
    # The bind.
    if {$tag eq "iq" && [llength [dict get $node children]]
            && [dict get [lindex [dict get $node children] 0] tag] eq "bind"} {
        if {$phase ne "post"} { sim::fail protocol "bind in phase $phase" }
        Out $h "<iq type='result' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>me@example.test/desk</jid></bind></iq>"
        dict set conns $h phase bound
        if {![dict get $conns $h smOffered]} { FreshReady $h "" }
        return
    }
    if {$phase ni {bound ready}} {
        sim::fail stanza-before-bind "<$tag id='$id'> on $h in phase $phase"
    }
    # Counted (XEP-0198 §4) when stream management is on for the stream.
    set sid [dict get $conns $h sid]
    set seq ""
    if {$sid ne "" && [dict get $conns $h enabled]} {
        set seq [u32 [expr {[dict get $sessions $sid in_h] + 1}]]
        dict set sessions $sid in_h $seq
    }
    if {[string match h-* $id] || [string match hq-* $id]} {
        ArrivedHost $h $sid $seq $id
    }
    if {$tag eq "iq" && [Attr $node type] in {get set}} {
        if {[string match hq-* $id]} { dict set ::srv::answered $id 1 }
        Emit r:$id "<iq type='result' id='$id' to='me@example.test/desk'/>"
    }
}

proc srv::ArrivedHost {h sid seq id} {
    variable recv
    variable firstOrder
    variable sessions
    variable noResend
    if {[dict exists $recv $id]} {
        if {[dict exists $noResend $id]} {
            sim::fail resent-after-failed-h "$id again on $h: the <failed h='[dict get $noResend $id]'/> that ended its session counted it"
        }
        foreach a [dict get $recv $id] {
            if {$sid ne "" && [lindex $a 0] eq $sid} {
                sim::fail duplicate-in-session "$id twice on session $sid (seq [lindex $a 1] and $seq)"
            }
        }
        if {[string match hq-* $id] && [dict exists $::model::gotAnswer $id]} {
            sim::fail answered-iq-replayed "$id written again after its answer reached the client"
        }
    } else {
        lappend firstOrder $id
    }
    dict lappend recv $id [list $sid $seq]
    sim::say "  server got $id on $h (session $sid seq $seq)"
}

proc srv::NewSession {h} {
    variable sessions
    variable sidSeq
    variable wrapAt
    set sid sid-[incr sidSeq]
    set base 0
    if {$wrapAt ne ""} { set base $wrapAt }
    variable wrapIn
    set ob [expr {$wrapIn ? $base : 0}]
    dict set sessions $sid [dict create in_h $base out_h $ob acked_h $ob out {} conn $h \
        detached "" max [P max] ended 0 resumable 1]
    return $sid
}

# A fresh stream ready: what waited offline goes out.
proc srv::FreshReady {h sid} {
    variable conns
    variable offline
    dict set conns $h phase ready
    dict set conns $h sid $sid
    set waiting $offline
    set offline {}
    foreach e $waiting { Emit {*}$e }
    if {[llength $waiting]} { sim::say "  offline store flushed: [llength $waiting]" }
}

proc srv::ReadSm {h node} {
    variable conns
    variable sessions
    variable noResend
    set tag [dict get $node tag]
    set phase [dict get $conns $h phase]
    switch -- $tag {
        enable {
            if {[dict get $conns $h enabled]} { sim::fail enable-twice "<enable/> again on $h" }
            if {$phase ne "bound"} { sim::fail protocol "<enable/> in phase $phase" }
            set sid [NewSession $h]
            dict set conns $h enabled 1
            set m [expr {[P sendMax] ? " max='[P max]'" : ""}]
            set xml "<enabled xmlns='urn:xmpp:sm:3' id='$sid' resume='true'$m/>"
            sim::say "  server enabled $sid on $h"
            dict set conns $h outbox [linsert [dict get $conns $h outbox] end [list el $xml]]
            FreshReady $h $sid
        }
        resume {
            set previd [Attr $node previd]
            set hc [Attr $node h]
            if {$phase ne "post"} { sim::fail protocol "<resume/> in phase $phase" }
            if {[dict exists $sessions $previd] && ![Expired $previd]} {
                set old [dict get $sessions $previd conn]
                if {$old ne "" && $old ne $h} { Kill $old }
                ClientH $previd $hc "<resume/>"
                set s [dict get $sessions $previd]
                set ih [dict get $s in_h]
                set lie ""
                if {[P liar] && [sim::chance 0.15]} {
                    set ih [u32 [expr {$ih + 100000}]]
                    set lie " (a lie)"
                    dict set conns $h lie 1
                }
                dict set sessions $previd conn $h
                dict set conns $h sid $previd
                dict set conns $h enabled 1
                dict set conns $h phase ready
                Out $h "<resumed xmlns='urn:xmpp:sm:3' previd='$previd' h='$ih'/>"
                sim::say "  server resumed $previd on $h: client h=$hc, server h=$ih$lie, replaying [llength [dict get $s out]]"
                foreach e [dict get $s out] { Out $h [lindex $e 2] }
            } else {
                set a ""
                if {[dict exists $sessions $previd] && ![dict get $sessions $previd ended] && [P failedH]} {
                    set ih [dict get $sessions $previd in_h]
                    set a " h='$ih'"
                    # What it counted binds the client once the client has
                    # read it (WriteOne), not before: a <failed/> written to
                    # a link the client already left says nothing to it.
                    set pend {}
                    foreach {id arr} $::srv::recv {
                        foreach x $arr { if {[lindex $x 0] eq $previd} { dict set pend $id $ih } }
                    }
                    dict set conns $h failedCounts $pend
                }
                if {[dict exists $sessions $previd]} { EndSession $previd "resume refused" }
                sim::say "  server refused the resume of $previd on $h$a"
                Out $h "<failed xmlns='urn:xmpp:sm:3'$a><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
            }
        }
        r {
            set sid [dict get $conns $h sid]
            if {$sid eq "" || ![dict get $conns $h enabled]} return
            if {![P lazy] || [sim::chance 0.7] || !$::srv::faults} {
                Out $h "<a xmlns='urn:xmpp:sm:3' h='[dict get $sessions $sid in_h]'/>"
            } else {
                sim::say "  server ignored an <r/>"
            }
        }
        a {
            set sid [dict get $conns $h sid]
            if {$sid eq ""} { sim::fail protocol "<a/> with no session on $h"; return }
            ClientH $sid [Attr $node h] "<a/>"
            dict set conns $h lastClientA [Attr $node h]
        }
        default { sim::say "  server read sm <$tag>" }
    }
}

# Deliver one item of the oldest outbox to the client.
proc srv::WriteOne {} {
    variable conns
    set pick ""
    dict for {h c} $conns {
        if {![dict get $c dead] && [llength [dict get $c outbox]]} { set pick $h; break }
    }
    if {$pick eq ""} { return 0 }
    set out [dict get $conns $pick outbox]
    dict set conns $pick outbox [lrange $out 1 end]
    lassign [lindex $out 0] what data
    if {![mockstream::exists $pick] || [dict get $::mockstream::H($pick) closed]} { return 1 }
    if {$what eq "hdr"} {
        mockstream::header $pick $data
        return 1
    }
    mockstream::element $pick $data
    if {[string match "<failed*" $data] && [dict exists $conns $pick failedCounts]} {
        variable noResend
        set noResend [dict merge $noResend [dict get $conns $pick failedCounts]]
        dict unset conns $pick failedCounts
    }
    # A lie told: the client must answer it with <handled-count-too-high/>.
    if {[dict exists $conns $pick lieA] && [dict get $conns $pick lieA] eq $data} {
        dict unset conns $pick lieA
        LieCheck $pick
    } elseif {[dict exists $conns $pick lie] && [string match "<resumed*" $data]} {
        dict unset conns $pick lie
        LieCheck $pick
    }
    return 1
}

proc srv::LieCheck {h} {
    variable conns
    for {set i 0} {$i < 4} {incr i} { update }
    Pull $h
    set found 0
    foreach item [dict get $conns $h inbox] {
        lassign $item what node
        if {$what ne "el" || [dict get $node tag] ne "error"} continue
        foreach c [dict get $node children] {
            if {[dict get $c tag] eq "handled-count-too-high"} { set found 1 }
        }
    }
    if {!$found} { sim::fail lie-unanswered "the server's h above what was sent drew no <handled-count-too-high/> on $h" }
}

# --- the host -----------------------------------------------------------------

namespace eval model {
    variable S ""
    variable sent {}
    variable sentIdx {}
    variable acked {}
    variable lastAckIdx -1
    variable withdrawnAt {}
    variable refused {}
    variable inbound {}
    variable processed 0
    variable lastH ""
    variable hiH ""
    variable readySince 1
    variable durable {}
    variable handledIds {}
    variable gotAnswer {}
    variable srvSent {}
    variable delivered {}
    variable serverToldAcked {}
    variable seq 0
    variable iqOpen {}
    variable hostState up
    variable resumedStream 0
}

proc model::OnEvent {h ev} {
    variable inbound
    variable lastH
    variable readySince
    variable acked
    variable sentIdx
    variable lastAckIdx
    variable gotAnswer
    variable delivered
    variable resumedStream
    switch -- [dict get $ev type] {
        log {
            if {[info exists ::env(FUZZ_LOG)]} { puts "LOG [dict get $ev level] [dict get $ev text]" }
        }
        stanza {
            set node [dict get $ev node]
            set hh [dict get $ev h]
            set id [dict getdef [dict get $node attrs] id ""]
            if {[dict get $node tag] eq "iq"} { set id r:$id }
            # On one stream h goes up by one; the first stanza of a resumed
            # stream may come back to below the last, or jump to just past
            # the highest the host has seen (what it made durable).
            if {$lastH ne ""} {
                set d [ahead $hh $lastH]
                set top [expr {$readySince ? $::model::hiH : $lastH}]
                set dt [ahead $hh $top]
                if {$dt > 1 && $dt < 0x80000000} {
                    sim::fail h-gap "stanza $id h=$hh after h=$lastH (highest seen $::model::hiH)"
                } elseif {($d == 0 || $d >= 0x80000000) && !$readySince} {
                    sim::fail h-repeat "stanza $id h=$hh after h=$lastH on the same stream"
                }
            }
            set lastH $hh
            if {$::model::hiH eq "" || [ahead $hh $::model::hiH] < 0x80000000} { set ::model::hiH $hh }
            set readySince 0
            if {$resumedStream && [dict exists $::model::durable $id] && [dict exists $::model::serverToldAcked $id]} {
                sim::fail redelivered-durable "$id again on a resumed stream after the server was told it was handled"
            }
            dict incr delivered $id
            if {[string match r:hq-* $id]} { dict set gotAnswer [string range $id 2 end] 1 }
            lappend inbound [list $hh $id]
            sim::say "  host got $id h=$hh"
        }
        acked {
            foreach n [dict get $ev stanzas] {
                set id [dict getdef [dict get $n attrs] id ""]
                if {![dict exists $sentIdx $id]} {
                    sim::say "  acked a stanza not the host's: $id"
                    continue
                }
                if {![dict exists $::srv::recv $id]} {
                    sim::fail acked-unreceived "$id acked; the server never had it"
                }
                if {[dict exists $acked $id]} { sim::fail acked-twice "$id acked again" }
                dict incr acked $id
                set i [dict get $sentIdx $id]
                if {$i < $lastAckIdx} { sim::fail acked-order "$id (sent #$i) acked after sent #$lastAckIdx" }
                set lastAckIdx [expr {max($lastAckIdx, $i)}]
            }
            sim::say "  host acked [lmap n [dict get $ev stanzas] {dict getdef [dict get $n attrs] id ?}]"
        }
        refused {
            set id [dict getdef [dict get $ev node attrs] id ""]
            dict set ::model::refused $id 1
            sim::fail refused "$id refused: [dict get $ev text]"
        }
        ready {
            set readySince 1
            set resumedStream [dict get $ev resumed]
            sim::say "  host ready resumed=[dict get $ev resumed]"
        }
        conn_error - disconnected - auth_error {
            sim::say "  host [dict get $ev type]: [dict get $ev reason]"
            if {[dict get $ev type] eq "auth_error"} { sim::fail protocol "auth_error: [dict get $ev reason]" }
        }
        state { sim::say "  state [dict get $ev state]" }
    }
}

proc model::Send {node id} {
    variable S
    variable sent
    variable sentIdx
    dict set sentIdx $id [llength $sent]
    lappend sent $id
    if {[catch {tacky::xmpp::session::send $S $node} err]} {
        sim::fail error "send $id: $err"
    }
}

proc model::Msg {} {
    variable seq
    set id h-[incr seq]
    Send [dict create tag message ns jabber:client attrs [dict create to you@example.test type chat id $id] \
        body {} tail {} children [list [dict create tag body ns jabber:client attrs {} body $id tail {} children {}]]] $id
    sim::say "host sends $id"
}

proc model::Iq {} {
    variable seq
    variable iqOpen
    set id hq-[incr seq]
    dict set iqOpen $id 1
    Send [dict create tag iq ns jabber:client attrs [dict create type get id $id] body {} tail {} \
        children [list [dict create tag query ns jabber:iq:version attrs {} body {} tail {} children {}]]] $id
    sim::say "host sends iq $id"
}

proc model::Withdraw {} {
    variable S
    variable iqOpen
    variable gotAnswer
    set open [lmap id [dict keys $iqOpen] { if {[dict exists $gotAnswer $id]} continue; set id }]
    if {![llength $open]} return
    set id [sim::pick $open]
    pump
    set n [tacky::xmpp::session::withdraw $S $id]
    dict unset iqOpen $id
    if {$n} { dict set ::model::withdrawnAt $id 1 }
    sim::say "host withdraws $id ($n taken off)"
}

proc model::Handle {k} {
    variable S
    variable inbound
    variable processed
    variable handledIds
    for {set i 0} {$i < $k && $processed < [llength $inbound]} {incr i} {
        lassign [lindex $inbound $processed] hh id
        incr processed
        tacky::xmpp::session::handled $S $hh
        lappend handledIds $id
    }
}

proc model::Durable {} {
    variable S
    variable handledIds
    foreach id $handledIds { dict set ::model::durable $id 1 }
    set handledIds {}
    tacky::xmpp::session::durable $S
}

# --- the loop -------------------------------------------------------------------

proc drain {} { for {set i 0} {$i < 4} {incr i} { update } }

# Let the session run and the server see what is on the wire; new dials are
# accepted. With $all, also deliver everything both ways until nothing moves.
proc pump {{all 0}} {
    drain
    srv::PullAll
    srv::Accept
    srv::Notice
    if {!$all} return
    for {set round 0} {$round < 400} {incr round} {
        set moved 0
        while {[srv::ReadOne]} { set moved 1 }
        while {[srv::WriteOne]} { set moved 1; drain; srv::PullAll }
        drain
        srv::PullAll
        srv::Accept
        srv::Notice
        if {!$moved} break
    }
}

# A connection the client cut (no footer), noticed once its bytes are read.
proc srv::Notice {} {
    variable conns
    dict for {h c} $conns {
        if {[dict get $c dead]} continue
        if {![mockstream::exists $h] || [dict get $::mockstream::H($h) closed]} {
            if {![llength [dict get $c inbox]]} {
                sim::say "  server noticed $h gone"
                Kill $h
            }
        }
    }
}

proc sim::nextEvent {} {
    set w {
        deliverIn 22 deliverOut 22 hostMsg 8 hostBurst 1 hostIq 3 hostWithdraw 1
        hostHandle 8 hostDurable 5 srvMsg 8 srvR 3 srvA 2 tick 8 wait 2 drop 2
        restart 0.4 hostClose 0.5 hostSuspend 0.5 hostConnect 3 lie 0.6 expire 0.4
    }
    set total 0
    foreach {k v} $w { set total [expr {$total + $v}] }
    set r [expr {([rnd] % 100000) / 100000.0 * $total}]
    foreach {k v} $w {
        set r [expr {$r - $v}]
        if {$r < 0} { return $k }
    }
    return tick
}

proc sim::step {ev} {
    set S $::model::S
    switch -- $ev {
        deliverIn { for {set i [between 1 4]} {$i > 0} {incr i -1} { srv::ReadOne } }
        deliverOut { for {set i [between 1 4]} {$i > 0} {incr i -1} { srv::WriteOne; drain; srv::PullAll } }
        hostMsg { model::Msg }
        hostBurst { for {set i [between 30 70]} {$i > 0} {incr i -1} { model::Msg } }
        hostIq { model::Iq }
        hostWithdraw { model::Withdraw }
        hostHandle { model::Handle [between 1 5] }
        hostDurable { model::Durable }
        srvMsg { for {set i [between 1 3]} {$i > 0} {incr i -1} { srv::Message } }
        srvR {
            set h [srv::Cur]
            if {$h ne "" && [dict get $::srv::conns $h enabled]} {
                srv::Out $h "<r xmlns='urn:xmpp:sm:3'/>"
                say "server asks <r/>"
            }
        }
        srvA {
            set h [srv::Cur]
            if {$h ne "" && [dict get $::srv::conns $h enabled] && [srv::P unasked]} {
                set sid [dict get $::srv::conns $h sid]
                srv::Out $h "<a xmlns='urn:xmpp:sm:3' h='[dict get $::srv::sessions $sid in_h]'/>"
            }
        }
        lie {
            set h [srv::Cur]
            if {[srv::P liar] && $h ne "" && [dict get $::srv::conns $h enabled]} {
                set sid [dict get $::srv::conns $h sid]
                set xml "<a xmlns='urn:xmpp:sm:3' h='[u32 [expr {[dict get $::srv::sessions $sid in_h] + 100000}]]'/>"
                dict set ::srv::conns $h lieA $xml
                srv::Out $h $xml
                say "server lies: $xml"
            }
        }
        tick { advance [between 5 400] }
        wait {
            # A long quiet: the link carries what is in flight first.
            pump 1
            advance [between 3000 120000]
        }
        drop {
            set h [srv::Cur]
            if {$h ne ""} {
                say "link cut under $h: [llength [dict get $::srv::conns $h inbox]] unread by the server, [llength [dict get $::srv::conns $h outbox]] by the client"
                srv::Kill $h
                if {[mockstream::exists $h] && ![dict get $::mockstream::H($h) closed]} {
                    mockstream::closed $h eof "the link went"
                }
            }
        }
        restart {
            say "server restart: every session forgotten"
            foreach h [dict keys $::srv::conns] {
                if {[dict get $::srv::conns $h dead]} continue
                srv::Kill $h
                if {[mockstream::exists $h] && ![dict get $::mockstream::H($h) closed]} {
                    mockstream::closed $h eof "the server restarted"
                }
            }
            dict for {sid s} $::srv::sessions { srv::EndSession $sid restart }
            set ::srv::sessions {}
        }
        expire {
            dict for {sid s} $::srv::sessions {
                if {[dict get $s conn] eq "" && ![dict get $s ended]} { srv::EndSession $sid "timed out" }
            }
        }
        hostClose {
            if {$::model::hostState eq "up"} {
                say "host closes"
                tacky::xmpp::session::close $S
                set ::model::hostState closed
            }
        }
        hostSuspend {
            if {$::model::hostState eq "up"} {
                say "host suspends"
                tacky::xmpp::session::suspend $S
                set ::model::hostState suspended
            }
        }
        hostConnect {
            if {$::model::hostState ne "up"} {
                say "host connects"
                tacky::xmpp::session::connect $S
                set ::model::hostState up
            }
        }
    }
    pump
}

# --- a seed ----------------------------------------------------------------------

proc sim::reset {seed} {
    variable findings {}
    variable log {}
    srand $seed
    set o $::sim::opts
    set nosm [expr {[dict get $o -nosm] ne "" ? [dict get $o -nosm] : [chance 0.08]}]
    set liar [expr {[dict get $o -liar] ne "" ? [dict get $o -liar] : [chance 0.15]}]
    set ::srv::profile [dict create max [pick {30 60 300 600}] sendMax [chance 0.7] \
        failedH [chance 0.7] lazy [chance 0.3] unasked [chance 0.5] liar $liar nosm $nosm]
    set ::srv::conns {}
    set ::srv::sessions {}
    set ::srv::offline {}
    set ::srv::recv {}
    set ::srv::firstOrder {}
    set ::srv::answered {}
    set ::srv::noResend {}
    set ::srv::faults 1
    set ::srv::msgSeq 0
    set ::srv::wrapAt [expr {[dict get $o -wrap] in {out both} ? [u32 [expr {-[between 1 40]}]] : ""}]
    set ::srv::wrapIn [expr {[dict get $o -wrap] eq "both"}]
    foreach v {sent acked withdrawnAt refused inbound durable handledIds gotAnswer srvSent
               delivered serverToldAcked iqOpen} { set ::model::$v {} }
    set ::model::sentIdx {}
    set ::model::lastAckIdx -1
    set ::model::processed 0
    set ::model::lastH ""
    set ::model::hiH ""
    set ::model::readySince 1
    set ::model::seq 0
    set ::model::hostState up
    set ::model::resumedStream 0
    set ::vt::timers {}
    say "seed $seed profile $::srv::profile wrap $::srv::wrapAt"
}

# A fresh session's counts set near 2^32 (-wrap): both ways, as if it had
# run that long, the host's own count left as it was.
proc sim::WrapHook {} {
    rename ::tacky::xmpp::session::sm::Settle ::tacky::xmpp::session::sm::_SettleOrig
    proc ::tacky::xmpp::session::sm::Settle {S resumed} {
        set r [_SettleOrig $S $resumed]
        if {!$resumed && $::srv::wrapAt ne "" && [G $S enabled]} {
            set w $::srv::wrapAt
            P $S outbound $w
            P $S sent_h $w
            if {$::srv::wrapIn} {
                P $S received $w
                P $S base_h [u32 [expr {[G $S base_h] - $w}]]
            }
        }
        return $r
    }
}

proc sim::run {seed nEvents} {
    reset $seed
    if {[info exists ::model::S] && $::model::S ne "" && [::tacky::xmpp::session::Exists $::model::S]} {
        catch {tacky::xmpp::session::destroy $::model::S}
    }
    array unset ::mockstream::H
    mockstream::install
    mockstream::clock virtual
    mockstream::orphans
    set ::vt::on 1
    set S [tacky::xmpp::session::open -command ::model::OnEvent]
    set ::model::S $S
    tacky::xmpp::session::configure $S -domain example.test -host 127.0.0.1 -port 1 \
        -username me -password secret -resource desk -autoreconnect 1 -backoff {100 400 1000}
    tacky::xmpp::session::connect $S
    pump
    for {set e 0} {$e < $nEvents} {incr e} {
        set ev [nextEvent]
        if {[catch {step $ev} err]} {
            fail error "$ev: $err [string range $::errorInfo 0 400]"
            break
        }
    }
    finish
}

# The end: faults off, the host up, the link up, everything delivered and
# made durable, the server asking <r/>, the clock run past the client's own
# <r/>; then nothing may be lost, owed or waiting.
proc sim::finish {} {
    set ::srv::faults 0
    set S $::model::S
    say "-- finish"
    if {$::model::hostState ne "up"} {
        tacky::xmpp::session::connect $S
        set ::model::hostState up
    }
    settleUp
    dict for {sid s} $::srv::sessions {
        if {[dict get $s conn] eq "" && ![dict get $s ended]} { srv::EndSession $sid "timed out" }
    }
    rounds
    # An <r/> the server ignored before the end is asked again only once
    # the client's ack timeout has run out: run the clock past it.
    set st [tacky::xmpp::session::status $S]
    if {[dict get $st unacked] || [dict get $st pending]} {
        say "-- finish: past the ack timeout"
        advance 65000
        settleUp
        rounds
    }
    check
}

proc sim::settleUp {} {
    for {set i 0} {$i < 30} {incr i} {
        pump 1
        if {[dict get [tacky::xmpp::session::status $::model::S] ready]} break
        advance 1000
    }
}

proc sim::rounds {} {
    for {set i 0} {$i < 4} {incr i} {
        pump 1
        model::Handle 1000000
        model::Durable
        pump 1
        set h [srv::Cur]
        if {$h ne "" && [dict get $::srv::conns $h enabled]} { srv::Out $h "<r xmlns='urn:xmpp:sm:3'/>" }
        pump 1
        advance 300
        pump 1
    }
}

proc sim::check {} {
    set S $::model::S
    set st [tacky::xmpp::session::status $S]
    set nosm [srv::P nosm]
    if {![dict get $st ready]} { fail never-ready "at the end the session is [dict get $st state]: [dict get $st last_error]" ; return }
    if {[dict get $st unacked]} { fail stuck-unacked "[dict get $st unacked] unacknowledged at the end" }
    if {[dict get $st pending]} { fail stuck-pending "[dict get $st pending] pending at the end" }
    # Outbound.
    set lost {}
    set unacked {}
    set answeredUnacked {}
    foreach id $::model::sent {
        if {[dict exists $::model::withdrawnAt $id] || [dict exists $::model::refused $id]} continue
        if {!$nosm && ![dict exists $::srv::recv $id]} { lappend lost $id }
        if {!$nosm && ![dict exists $::model::acked $id]} {
            # A request whose answer came on a stream since gone is left
            # out of a fresh session's replay (sm.tcl FreshReplay): told
            # apart, as the answer did reach the host.
            if {[dict exists $::model::gotAnswer $id]} { lappend answeredUnacked $id } else { lappend unacked $id }
        }
    }
    if {[llength $lost]} { fail lost "[llength $lost] never reached the server: [lrange $lost 0 9]" }
    if {[llength $unacked]} { fail never-acked "[llength $unacked] never acked: [lrange $unacked 0 9]" }
    if {[llength $answeredUnacked]} { fail answered-never-acked "[llength $answeredUnacked] requests answered and never acked nor refused: [lrange $answeredUnacked 0 9]" }
    set last -1
    foreach id $::srv::firstOrder {
        set i [dict get $::model::sentIdx $id]
        if {$i < $last} { fail out-of-order "$id (sent #$i) reached the server after sent #$last"; break }
        set last $i
    }
    # Inbound.
    if {!$nosm} {
        set missing {}
        foreach id [dict keys $::model::srvSent] {
            if {![dict exists $::model::delivered $id]} { lappend missing $id }
        }
        if {[llength $missing]} { fail undelivered "[llength $missing] of the server's messages never reached the host: [lrange $missing 0 9]" }
        set h [srv::Cur]
        if {$h ne "" && [dict get $::srv::conns $h enabled]} {
            set s [dict get $::srv::sessions [dict get $::srv::conns $h sid]]
            if {[dict get $s acked_h] != [dict get $s out_h]} {
                fail ack-short "everything durable, and the client's <a/> says [dict get $s acked_h] of [dict get $s out_h]"
            }
        }
    }
    say "end: sent [llength $::model::sent], server got [dict size $::srv::recv], acked [dict size $::model::acked], server sent [dict size $::model::srvSent], host got [dict size $::model::delivered]"
}

proc sim::seed {seed nEvents {opts {}}} {
    set ::sim::opts [dict merge {-wrap "" -liar "" -nosm ""} $opts]
    if {[catch {sim::run $seed $nEvents} err]} {
        sim::fail error "run: $err [string range $::errorInfo 0 600]"
    }
    set ::vt::on 0
    return $::sim::findings
}

sim::WrapHook
interp bgerror {} [list apply {{msg opts} {
    sim::fail error "bg: $msg"
    if {$::sim::verbose} { puts "BGERROR [dict get $opts -errorinfo]" }
}}]
if {[info exists ::FUZZ_LIB]} return

set opts $::FUZZ_OPTS
set ::sim::verbose [dict get $opts -v]
set seeds [expr {[dict get $opts -seed] ne "" ? [list [dict get $opts -seed]] \
    : [lseq [dict get $opts -from] [dict get $opts -to]]}]
set byCat [dict create]
set byFirst [dict create]
set bad 0
foreach seed $seeds {
    set found [sim::seed $seed [dict get $opts -events] [dict filter $opts key -wrap -liar -nosm]]
    if {[llength $found]} {
        incr bad
        set cats [lsort -unique [lmap f $found { lindex $f 0 }]]
        foreach c $cats { dict lappend byCat $c $seed }
        dict lappend byFirst [lindex $found 0 0] $seed
        puts "SEED $seed: [llength $found] findings ($cats): [lindex $found 0 1]"
    } elseif {![dict get $opts -quiet]} { puts "seed $seed ok" }
}
puts "done: [llength $seeds] seeds, $bad with findings"
puts "every finding, by category:"
dict for {c s} $byCat { puts "  $c: [llength $s] seeds, e.g. [lrange $s 0 9]" }
puts "first finding of each seed, by category:"
dict for {c s} $byFirst { puts "  $c: [llength $s] seeds, e.g. [lrange $s 0 9]" }
