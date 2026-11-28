# chaospeer.tcl - a seeded, scripted-fault XMPP peer for the chaos suite
# (test_chaos.tcl), over the in-process peer the suites already use
# (fakepeer.tcl).
#
# The peer plays a server whose link is bad and whose behaviour is legal but
# unkind: it cuts the socket mid-stanza or on the Nth stanza, holds a burst
# back and flushes it in one write, answers a resume with a wrong h or
# refuses it, delivers stanzas twice, reorders them within a window, sends
# thousands of messages, presences, carbons and MAM pages in one go, and
# slips a malformed stanza in. Everything it decides comes from one PRNG
# seeded per scenario (chaosrng), so a failure replays exactly, and it keeps
# a ledger of what it sent and what it received so the suite can check
# invariants afterwards instead of scripting expectations.
#
# What it stands on: XEP-0198 (the counters, <r/>/<a/>, resumption with h on
# <resumed/> and <failed/>, replay of the unacknowledged), RFC 6120 §4.9.3.13
# (a not-well-formed stream is torn down), XEP-0280 carbons, XEP-0313 MAM with
# XEP-0059 paging, XEP-0359 stanza-ids -- the ids the client deduplicates on.
#
#   chaospeer create ::chaos -seed N ?-domain D? ?-username U? ?-resource R?
#                            ?-contacts K?
#   $chaos peer                 the fakepeer underneath (wait, events, drop,
#                               ack, request-ack, forget, configure, send)
#   $chaos port                 the loopback port to dial
#   $chaos rng                  the chaosrng, for a scenario's own choices
#   $chaos contacts             the K contact JIDs bursts draw from
#
# Faults, armed before the traffic they act on:
#   $chaos hold / release       buffer every byte to the client, then write
#                               it all at once (a stall that ends in a flood)
#   $chaos drop-after-bytes N   cut the socket once N more bytes have gone
#                               out, mid-stanza; the session is kept
#   $chaos drop-on-stanza N ?lost?  cut it when the client's Nth stanza of
#                               the session has been counted, forgetting the
#                               last `lost` (they were never handled)
#   $chaos drop ?lost?          cut it now
#   $chaos withhold-acks        answer no <r/> until the next drop, so the
#                               client's sends until then can be "lost"
#   $chaos resume-h MODE ?delta?  honest | high | low | omit: what the h on
#                               <resumed/> (or <failed/>) claims
#   $chaos answer-iqs 0|1       answer the client's iqs (default 1): an empty
#                               result, or a MAM page and <fin/> from the
#                               archive below
#   $chaos mam-archive N ?chats?  N archived messages, oldest first, served
#                               in XEP-0059 pages to the client's queries
#
# Traffic:
#   $chaos burst ?-messages N? ?-presences P? ?-carbons C? ?-sent-carbons S?
#                ?-ack-every M? ?-reorder W? ?-dup P? ?-malformed-at K?
#                ?-stanza-ids 1? ?-chats LIST?
#                               N chat messages round-robin over the chats,
#                               P presences, C received and S sent carbons
#                               interleaved at seeded places, an <r/> every
#                               M items, windows of W shuffled, each item
#                               duplicated with probability P, a broken
#                               stanza at position K; -stanza-ids 0 leaves
#                               the XEP-0359 ids off (a server without them)
#
# The ledger, for the invariants (::chaos::check_*):
#   $chaos ledger               every message sent to the client, in wire
#                               order: {kind id sid_by chat body n sid own}
#   $chaos acked                sid -> the highest h the client acknowledged
#                               for that session (<a/> and <resume h/>)
#   $chaos received             the client's stanzas the peer handled and
#                               kept (those it "lost" are not here)
#   $chaos client-messages      message @id -> how many times it arrived
#   $chaos last-ack / sent-count / handled-count
package provide tacky::chaospeer 0.1
package require tacky::core::type
package require tacky::fakepeer

# A small, seeded generator (xorshift32): the same seed gives the same
# sequence in every interpreter, which `expr rand()` does not promise and
# an unseeded one cannot give at all.
tacky::type chaosrng {
    option -seed -default 1 -readonly yes
    variable S 1

    constructor {args} {
        $self configurelist $args
        set S [expr {($options(-seed) * 2654435761) & 0xFFFFFFFF}]
        if {$S == 0} { set S 0x9E3779B9 }
    }

    method next {} {
        set x $S
        set x [expr {($x ^ ($x << 13)) & 0xFFFFFFFF}]
        set x [expr {($x ^ ($x >> 17)) & 0xFFFFFFFF}]
        set x [expr {($x ^ ($x << 5)) & 0xFFFFFFFF}]
        set S $x
        return $x
    }

    # 0 .. n-1
    method int {n} {
        if {$n <= 1} { return 0 }
        return [expr {[$self next] % $n}]
    }

    # True with probability p (0..1).
    method chance {p} {
        return [expr {([$self next] % 1000000) < int($p * 1000000)}]
    }

    method pick {list} { return [lindex $list [$self int [llength $list]]] }

    method shuffle {list} {
        set n [llength $list]
        for {set i [expr {$n - 1}]} {$i > 0} {incr i -1} {
            set k [$self int [expr {$i + 1}]]
            if {$k != $i} {
                set tmp [lindex $list $i]
                lset list $i [lindex $list $k]
                lset list $k $tmp
            }
        }
        return $list
    }
}

tacky::type chaospeer {
    option -seed -default 1 -readonly yes
    option -domain -default 127.0.0.1 -readonly yes
    option -username -default me -readonly yes
    option -resource -default desk -readonly yes
    option -contacts -default 8 -readonly yes

    component peer -public peer
    component rng -public rng

    # -- fault state ----------------------------------------------------------
    variable Holding 0
    variable Held ""
    variable DropAtBytes -1
    variable BytesSeen 0
    variable DropOnStanza -1
    variable DropOnStanzaLost 0
    variable ResumeMode honest
    variable ResumeDelta 0
    variable AnswerIqs 1
    variable RestoreAcks 0
    # -- the ledger -----------------------------------------------------------
    variable Ledger {}
    variable Received {}
    variable Lost {}
    variable Archive {}
    variable Seq 0

    constructor {args} {
        $self configurelist $args
        install rng using chaosrng $self.rng -seed $options(-seed)
        install peer using fakepeer $self.peer \
            -username $options(-username) -domain $options(-domain) \
            -replay 1 \
            -resume-h-command [mymethod ResumeH] \
            -on-stanza [mymethod OnClientStanza] \
            -on-write [mymethod OnWrite]
    }

    destructor {
        catch {$peer destroy}
        catch {$rng destroy}
    }

    method port {} { return [$peer port] }
    # The last h the client acknowledged on the current session, -1 for none
    # yet (an ack from an earlier session answers an earlier count).
    method last-ack {} {
        set sid [$peer sid]
        set last -1
        foreach ev [$peer events] {
            if {[lindex $ev 0] eq "ack" && [lindex $ev 2] eq $sid} { set last [lindex $ev 1] }
        }
        return $last
    }
    # Bytes waiting behind `hold`, so a cut can be aimed inside them.
    method held-bytes {} { return [string length [encoding convertto utf-8 $Held]] }
    method sent-count {} { return [$peer sent-count] }
    method handled-count {} { return [$peer handled-count] }
    method ledger {} { return $Ledger }
    method received {} { return $Received }
    method lost {} { return $Lost }

    method me {} { return $options(-username)@$options(-domain) }
    method full {} { return [$self me]/$options(-resource) }

    method contacts {} {
        set out {}
        for {set i 1} {$i <= $options(-contacts)} {incr i} {
            lappend out c$i@$options(-domain)
        }
        return $out
    }

    # -- faults ---------------------------------------------------------------

    method hold {} { set Holding 1 }

    method release {} {
        set Holding 0
        set xml $Held
        set Held ""
        if {$xml ne ""} { $peer send-xml $xml }
    }

    method drop-after-bytes {n} {
        set DropAtBytes $n
        set BytesSeen 0
    }

    method drop-on-stanza {n {lost 0}} {
        set DropOnStanza $n
        set DropOnStanzaLost $lost
    }

    # Forget the last `lost` client stanzas (the peer never handled them),
    # then cut the socket keeping the session. A stanza this peer already
    # acknowledged cannot be lost: the client rightly holds it delivered, so
    # `lost` is capped at what no <a/> has covered.
    method drop {{lost 0}} {
        set unacked [expr {[$peer handled-count] - max([$peer last-sent-ack], 0)}]
        set lost [expr {max(min($lost, $unacked), 0)}]
        for {set i 0} {$i < $lost && [llength $Received]} {incr i} {
            lappend Lost [lindex $Received end]
            set Received [lrange $Received 0 end-1]
        }
        $peer drop $lost
        if {$RestoreAcks} {
            set RestoreAcks 0
            $peer configure -answer-r 1
        }
    }

    # Leave the client's <r/> unanswered until the next drop: what it sends
    # from now until then stays unacknowledged, so a `lost` at the drop can
    # cover it. The next session answers again, as every server does.
    method withhold-acks {} {
        set RestoreAcks 1
        $peer configure -answer-r 0
    }

    method resume-h {mode {delta 0}} {
        if {$mode ni {honest high low omit}} {
            error "resume-h: expected honest, high, low or omit, got \"$mode\""
        }
        set ResumeMode $mode
        set ResumeDelta $delta
    }

    method answer-iqs {on} { set AnswerIqs [expr {!!$on}] }

    method ResumeH {kind honest} {
        switch -- $ResumeMode {
            high  { return [expr {($honest + $ResumeDelta) & 0xFFFFFFFF}] }
            low   { return [expr {max($honest - $ResumeDelta, 0)}] }
            omit  { return "" }
            default { return $honest }
        }
    }

    method OnWrite {xml} {
        if {$Holding} {
            append Held $xml
            return ""
        }
        if {$DropAtBytes >= 0} {
            set len [string length [encoding convertto utf-8 $xml]]
            if {$BytesSeen + $len >= $DropAtBytes} {
                set cut [expr {$DropAtBytes - $BytesSeen}]
                set DropAtBytes -1
                $peer drop-after-write 0
                # A cut inside a multi-byte character would only make the
                # loss more realistic; string range is by character, which
                # is close enough for the ASCII the bursts are made of.
                return [string range $xml 0 [expr {$cut - 1}]]
            }
            incr BytesSeen $len
        }
        return $xml
    }

    # -- the client's stanzas -------------------------------------------------

    method OnClientStanza {node handled} {
        lappend Received [list $handled $node]
        if {$DropOnStanza >= 0 && $handled >= $DropOnStanza} {
            set DropOnStanza -1
            # Not inside the reader's callback: the peer's parser is still
            # walking this chunk.
            after 0 [mymethod drop $DropOnStanzaLost]
            return
        }
        if {$AnswerIqs && [dict get $node tag] eq "iq"
                && [dict get $node attrs type] in {get set}} {
            $self AnswerIq $node
        }
        # A broadcast presence (no `to`, no type) comes back to the
        # session that sent it, as a server reflects one (RFC 6121 4.2.2).
        if {[dict get $node tag] eq "presence" && ![dict exists $node attrs to]
                && ![dict exists $node attrs type]} {
            $peer send-stanza "<presence from='[$self full]' to='[$self full]'/>"
        }
    }

    method AnswerIq {node} {
        set id [dict get $node attrs id]
        set q [xsearch $node query -ns urn:xmpp:mam:2 -get node]
        if {$q ne ""} {
            $self ServeMam $id $q
            return
        }
        $peer send-stanza "<iq type='result' id='[xesc $id]' to='[$self full]'/>"
    }

    # message @id -> arrivals the peer kept
    method client-messages {} {
        set counts {}
        foreach entry $Received {
            set node [lindex $entry 1]
            if {[dict get $node tag] ne "message"} continue
            if {![dict exists $node attrs id]} continue
            dict incr counts [dict get $node attrs id]
        }
        return $counts
    }

    # sid -> highest h the client acknowledged for it
    method acked {} {
        set out {}
        foreach ev [$peer events] {
            switch -- [lindex $ev 0] {
                ack    { lassign $ev - h sid }
                resume { lassign $ev - h sid }
                default continue
            }
            if {$sid eq ""} continue
            if {![dict exists $out $sid] || [dict get $out $sid] < $h} {
                dict set out $sid $h
            }
        }
        return $out
    }

    # -- XEP-0313 -------------------------------------------------------------

    # N archived 1:1 messages, oldest first, one minute apart, ending an hour
    # ago; every other one from us.
    method mam-archive {n {chats ""}} {
        if {$chats eq ""} { set chats [$self contacts] }
        set Archive {}
        set base [expr {[clock seconds] - 3600 - 60 * $n}]
        for {set i 0} {$i < $n} {incr i} {
            set chat [lindex $chats [expr {$i % [llength $chats]}]]
            set own [expr {$i % 2}]
            lappend Archive [dict create \
                id arch-$i chat $chat own $own body "a-$i" \
                stamp [clock format [expr {$base + 60 * $i}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]
        }
        return [llength $Archive]
    }

    method ServeMam {iqId q} {
        set queryId [xsearch $q -get @queryid]
        set rsm [xsearch $q set -ns http://jabber.org/protocol/rsm -get node]
        set max 50
        set hasBefore 0
        set before ""
        set after ""
        if {$rsm ne ""} {
            set m [xsearch $rsm max -get body]
            if {$m ne ""} { set max $m }
            set b [xsearch $rsm before -get node]
            if {$b ne ""} {
                set hasBefore 1
                set before [dict get $b body]
            }
            set after [xsearch $rsm after -get body]
        }
        set n [llength $Archive]
        # Indices [lo, hi) of the page.
        set ids [lmap a $Archive {dict get $a id}]
        if {$hasBefore} {
            set hi $n
            if {$before ne ""} {
                set idx [lsearch -exact $ids $before]
                if {$idx >= 0} { set hi $idx }
            }
            set lo [expr {max($hi - $max, 0)}]
        } else {
            set lo 0
            if {$after ne ""} {
                set idx [lsearch -exact $ids $after]
                if {$idx >= 0} { set lo [expr {$idx + 1}] }
            }
            set hi [expr {min($lo + $max, $n)}]
        }
        set page [lrange $Archive $lo [expr {$hi - 1}]]
        foreach a $page {
            $self Emit mam [$self MamResult $queryId $a] \
                [dict create id "" sid_by [dict get $a id] chat [dict get $a chat] \
                     body [dict get $a body] own [dict get $a own]]
        }
        set complete [expr {$hasBefore ? ($lo == 0) : ($hi == $n)}]
        set set ""
        if {[llength $page]} {
            set set "<set xmlns='http://jabber.org/protocol/rsm'><first>[dict get [lindex $page 0] id]</first>\
                <last>[dict get [lindex $page end] id]</last><count>$n</count></set>"
        }
        $peer send-stanza "<iq type='result' id='[xesc $iqId]' to='[$self full]'>\
            <fin xmlns='urn:xmpp:mam:2' complete='[expr {$complete ? "true" : "false"}]'>$set</fin></iq>"
    }

    method MamResult {queryId a} {
        set chat [dict get $a chat]
        if {[dict get $a own]} {
            set from [$self me]/other
            set to $chat
        } else {
            set from $chat/phone
            set to [$self me]
        }
        return "<message to='[$self full]'><result xmlns='urn:xmpp:mam:2' queryid='[xesc $queryId]' id='[dict get $a id]'>\
            <forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='[dict get $a stamp]'/>\
            <message from='$from' to='$to' type='chat' id='[dict get $a id]-o'><body>[xesc [dict get $a body]]</body></message>\
            </forwarded></result></message>"
    }

    # -- traffic --------------------------------------------------------------

    # Write a counted stanza and remember it.
    method Emit {kind xml meta} {
        $peer send-stanza $xml
        lappend Ledger [dict merge [dict create kind $kind id "" sid_by "" chat "" body "" own 0] \
            $meta [dict create n [$peer sent-count] sid [$peer sid]]]
    }

    method StanzaId {id withIds} {
        if {!$withIds} { return "" }
        return "<stanza-id xmlns='urn:xmpp:sid:0' by='[$self me]' id='sid-$id'/>"
    }

    # A 1:1 message from a contact.
    method Message {chat seq withIds} {
        set id in-[incr Seq]
        set body "m-$seq"
        set xml "<message from='$chat/phone' to='[$self full]' type='chat' id='$id'>\
            <body>[xesc $body]</body>[$self StanzaId $id $withIds]</message>"
        return [list $xml [dict create id $id sid_by [expr {$withIds ? "sid-$id" : ""}] chat $chat body $body]]
    }

    # XEP-0280: a message a contact sent to another of our resources
    # (received), or one another of our devices sent to the contact (sent).
    method Carbon {kind chat withIds} {
        set id [expr {$kind eq "sent" ? "sc" : "rc"}]-[incr Seq]
        set body "$id"
        if {$kind eq "sent"} {
            set inner "<message from='[$self me]/other' to='$chat' type='chat' id='$id'>\
                <body>[xesc $body]</body>[$self StanzaId $id $withIds]</message>"
        } else {
            set inner "<message from='$chat/phone' to='[$self me]/other' type='chat' id='$id'>\
                <body>[xesc $body]</body>[$self StanzaId $id $withIds]</message>"
        }
        set xml "<message from='[$self me]' to='[$self full]' type='chat'>\
            <$kind xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>$inner</forwarded></$kind></message>"
        return [list $xml [dict create id $id sid_by [expr {$withIds ? "sid-$id" : ""}] chat $chat body $body \
            own [expr {$kind eq "sent"}]]]
    }

    method Presence {chat} {
        set res [$rng pick {phone laptop tablet}]
        if {[$rng chance 0.3]} {
            return "<presence from='$chat/$res' to='[$self full]' type='unavailable'/>"
        }
        set show [$rng pick {"" away dnd xa chat}]
        set body "<priority>[$rng int 10]</priority>"
        if {$show ne ""} { append body "<show>$show</show>" }
        if {[$rng chance 0.5]} { append body "<status>s[$rng int 1000]</status>" }
        return "<presence from='$chat/$res' to='[$self full]'>$body</presence>"
    }

    # RFC 6120 §4.9.3.13: not well-formed. The tag mismatch is what a
    # corrupted link produces; the client has to close the stream.
    method Malformed {} {
        return "<message from='[$rng pick [$self contacts]]/phone' to='[$self full]' type='chat'><body>oops</message>"
    }

    method burst {args} {
        array set o {
            -messages 0 -presences 0 -carbons 0 -sent-carbons 0
            -ack-every 0 -reorder 0 -dup 0.0 -malformed-at -1 -stanza-ids 1 -chats ""
        }
        array set o $args
        set chats [expr {$o(-chats) ne "" ? $o(-chats) : [$self contacts]}]
        set nchats [llength $chats]

        # Messages in order, round-robin over the chats: per chat, m-<k>
        # ascending is the order the store must show.
        set items {}
        for {set i 0} {$i < $o(-messages)} {incr i} {
            set chat [lindex $chats [expr {$i % $nchats}]]
            lappend items [list message {*}[$self Message $chat $i $o(-stanza-ids)]]
        }
        # Everything else lands at seeded places between them.
        set others {}
        for {set i 0} {$i < $o(-presences)} {incr i} {
            lappend others [list presence [$self Presence [$rng pick $chats]] {}]
        }
        for {set i 0} {$i < $o(-carbons)} {incr i} {
            lappend others [list carbon-received {*}[$self Carbon received [$rng pick $chats] $o(-stanza-ids)]]
        }
        for {set i 0} {$i < $o(-sent-carbons)} {incr i} {
            lappend others [list carbon-sent {*}[$self Carbon sent [$rng pick $chats] $o(-stanza-ids)]]
        }
        foreach other $others {
            set at [$rng int [expr {[llength $items] + 1}]]
            set items [linsert $items $at $other]
        }
        # Reorder within windows of W.
        if {$o(-reorder) > 1} {
            set out {}
            for {set i 0} {$i < [llength $items]} {incr i $o(-reorder)} {
                lappend out {*}[$rng shuffle [lrange $items $i [expr {$i + $o(-reorder) - 1}]]]
            }
            set items $out
        }

        set idx 0
        foreach item $items {
            if {$idx == $o(-malformed-at)} {
                $peer send-xml [$self Malformed]
            }
            lassign $item kind xml meta
            if {$kind eq "presence"} {
                $peer send-stanza $xml
            } else {
                $self Emit $kind $xml $meta
                if {$o(-dup) > 0 && [$rng chance $o(-dup)]} {
                    # The same stanza again, as a server that replays what
                    # it thinks was lost does. Counted again on the wire; the
                    # ledger keeps the first copy.
                    $peer send-stanza $xml
                }
            }
            incr idx
            if {$o(-ack-every) > 0 && $idx % $o(-ack-every) == 0} {
                $peer request-ack
            }
        }
        if {$o(-ack-every) > 0 && [llength $items] % $o(-ack-every) != 0} {
            $peer request-ack
        }
        return [llength $items]
    }
}

# ---------------------------------------------------------------------------
# The invariants, checked after a run. Each returns a list of violations, so
# a passing scenario returns {} and a failing one says what it saw.

namespace eval ::chaos {}

# Block in the event loop until $script is true, or $timeout ms of *loop
# time* pass; 1 if it came true. Loop time: the wait is $timeout/5 passes of
# a 5 ms tick, and a pass the client spends ingesting a burst -- the session
# extension drains every queued event in one callback, and a thousand
# stanzas hold the interpreter for seconds -- counts as one pass, not as the
# seconds it took. A deadline on the wall clock expired inside such a pass
# before the peer had had a turn, and blamed the client for it.
proc ::chaos::until {script {timeout 10000}} {
    set passes [expr {max($timeout / 5, 1)}]
    while {![uplevel 1 [list expr $script]]} {
        if {[incr passes -1] < 0} { return 0 }
        set ::chaos::_tick_[incr ::chaos::_tickn] 0
        after 5 [list set ::chaos::_tick_$::chaos::_tickn 1]
        vwait ::chaos::_tick_$::chaos::_tickn
        unset -nocomplain ::chaos::_tick_$::chaos::_tickn
    }
    return 1
}

# Wait until nothing has moved for $quiet ms of loop time (10 ms passes):
# the host's event list, the peer's, the session's queues. Bounded by
# $timeout, in loop time too.
proc ::chaos::settle {chaos client {quiet 150} {timeout 10000}} {
    set passes [expr {max($timeout / 10, 1)}]
    set need [expr {max($quiet / 10, 1)}]
    set last ""
    set still 0
    while {[incr passes -1] >= 0} {
        set st [$client conn status]
        set now [list [llength $::_emitted] [llength [$chaos peer events]] \
            [expr {[dict exists $st unacked] ? [dict get $st unacked] : ""}] \
            [expr {[dict exists $st pending] ? [dict get $st pending] : ""}]]
        if {$now ne $last} {
            set last $now
            set still 0
        } elseif {[incr still] >= $need} {
            return 1
        }
        set ::chaos::_tick_[incr ::chaos::_tickn] 0
        after 10 [list set ::chaos::_tick_$::chaos::_tickn 1]
        vwait ::chaos::_tick_$::chaos::_tickn
        unset -nocomplain ::chaos::_tick_$::chaos::_tickn
    }
    return 0
}

# The scenario's seed: TACKY_CHAOS_SEED replays one across every scenario.
proc ::chaos::seed {default} {
    if {[info exists ::env(TACKY_CHAOS_SEED)] && $::env(TACKY_CHAOS_SEED) ne ""} {
        return $::env(TACKY_CHAOS_SEED)
    }
    return $default
}

proc ::chaos::rss_kb {} {
    if {[catch {
        set f [open /proc/self/status r]
        set text [read $f]
        close $f
    }]} { return 0 }
    if {[regexp {VmRSS:\s+(\d+)} $text -> kb]} { return $kb }
    return 0
}

# Every message the client acknowledged is in the store exactly once, none
# is there twice, and within a chat the live ones sit in wire order.
proc ::chaos::check_inbound {chaos rows} {
    set acked [$chaos acked]
    set v {}
    set byId {}
    foreach r $rows {
        if {[dict get $r kind] ne "message"} continue
        set s [dict get $r server_id]
        if {$s ne ""} { dict lappend byId $s $r }
    }
    set seen {}
    set perChat {}
    set pos 0
    foreach e [$chaos ledger] {
        incr pos
        set s [dict get $e sid_by]
        if {$s eq ""} continue
        if {[dict exists $seen $s]} continue
        dict set seen $s 1
        set hits [expr {[dict exists $byId $s] ? [dict get $byId $s] : {}}]
        set n [llength $hits]
        set sid [dict get $e sid]
        set isAcked [expr {[dict exists $acked $sid] && [dict get $acked $sid] >= [dict get $e n]}]
        if {$n > 1} {
            lappend v "stored $n times: $s ([dict get $e kind] [dict get $e body] to [dict get $e chat])"
        }
        if {$isAcked && $n == 0} {
            lappend v "acked (h=[dict get $e n] of $sid, client acked [dict get $acked $sid]) but missing: $s ([dict get $e kind] [dict get $e body])"
        }
        if {$n >= 1} {
            set r [lindex $hits 0]
            if {[dict get $r chat_jid] ne [dict get $e chat]} {
                lappend v "$s stored under [dict get $r chat_jid], expected [dict get $e chat]"
            }
            if {[dict get $r body] ne [dict get $e body]} {
                lappend v "$s stored with body \"[dict get $r body]\", expected \"[dict get $e body]\""
            }
            if {[dict get $e kind] ne "mam"} {
                dict lappend perChat [dict get $e chat] [list $pos [dict get $r timestamp] $s]
            }
        }
    }
    dict for {chat entries} $perChat {
        set prev ""
        foreach entry $entries {
            lassign $entry pos ts s
            if {$prev ne "" && $ts <= [lindex $prev 1]} {
                lappend v "order in $chat: $s (wire #$pos) stored at $ts, after [lindex $prev 2] (wire #[lindex $prev 0]) at [lindex $prev 1]"
            }
            set prev $entry
        }
    }
    return $v
}

# Every message the client sent reached the server exactly once -- resent
# after a resume when the server never counted it, never when it did -- and
# its row ended up confirmed.
proc ::chaos::check_outbound {chaos rows bodies} {
    set counts [$chaos client-messages]
    set v {}
    foreach body $bodies {
        set row ""
        foreach r $rows {
            if {[dict get $r kind] eq "message" && [dict get $r body] eq $body
                    && [dict get $r own_id] ne ""} {
                set row $r
                break
            }
        }
        if {$row eq ""} {
            lappend v "no row for our own \"$body\""
            continue
        }
        set id [dict get $row own_id]
        set k [expr {[dict exists $counts $id] ? [dict get $counts $id] : 0}]
        if {$k != 1} {
            lappend v "\"$body\" (id $id) reached the server $k times"
        }
        if {[dict get $row server_status] ne ""} {
            lappend v "\"$body\" (id $id) is still [dict get $row server_status], server got it $k times"
        }
    }
    return $v
}

# What the host was told about the chat list, folded, equals what a fresh
# `chatlist get` computes from the store.
proc ::chaos::check_chatlist {client} {
    set folded {}
    foreach ev $::_emitted {
        if {[lindex $ev 0] ne "chatlist"} continue
        set args [lrange $ev 2 end]
        switch -- [lindex $ev 1] {
            <Item>   { dict set folded [dict get $args -jid] [dict get $args -item] }
            <Remove> { dict unset folded [dict get $args -jid] }
        }
    }
    set v {}
    set fresh {}
    foreach entry [$client chatlist get] {
        dict set fresh [dict get $entry jid] $entry
    }
    dict for {jid entry} $fresh {
        if {![dict exists $folded $jid]} {
            lappend v "chatlist: $jid is in the store but the host was never told"
            continue
        }
        set told [dict get $folded $jid]
        foreach key {unread unread_mentions} {
            if {[dict get $told $key] ne [dict get $entry $key]} {
                lappend v "chatlist: $jid $key told [dict get $told $key], store says [dict get $entry $key]"
            }
        }
        set toldTs [expr {[dict exists $told last_message timestamp] ? [dict get $told last_message timestamp] : ""}]
        set freshTs [expr {[dict exists $entry last_message timestamp] ? [dict get $entry last_message timestamp] : ""}]
        if {$toldTs ne $freshTs} {
            lappend v "chatlist: $jid last message told $toldTs, store says $freshTs"
        }
    }
    dict for {jid told} $folded {
        if {![dict exists $fresh $jid]} {
            lappend v "chatlist: the host holds $jid, the store has no such chat"
        }
    }
    return $v
}

# The event stream is coherent: a patch names a row the host has seen, and
# nothing claims a live session while the connection is down (sm <Ack>, the
# modules' own, is in ::_emitted from the client's bus: test_chaos.tcl).
proc ::chaos::check_events {} {
    set v {}
    set state disconnected
    set seen {}
    foreach ev $::_emitted {
        lassign $ev module event
        set args [lrange $ev 2 end]
        switch -- "$module $event" {
            "conn <State>" { set state [dict get $args -state] }
            "conn <Features>" - "sm <Ack>" {
                if {$state in {disconnected waiting suspended}} {
                    lappend v "$module $event while $state"
                }
            }
            "message <New>" {
                set m [dict get $args -message]
                dict set seen [list [dict get $args -jid] [dict get $m timestamp]] 1
            }
            "message <Confirmed>" {
                set key [list [dict get $args -jid] [dict get $args -timestamp]]
                if {![dict exists $seen $key]} {
                    lappend v "message <Confirmed> for $key, which the host never saw"
                }
                dict set seen [list [dict get $args -jid] [dict get $args -newtimestamp]] 1
            }
            "message <Status>" - "message <Edited>" - "message <Retracted>" - "message <Reactions>" {
                if {[dict exists $args -timestamp]} {
                    set key [list [dict get $args -jid] [dict get $args -timestamp]]
                    if {![dict exists $seen $key]} {
                        lappend v "$module $event for $key, which the host never saw"
                    }
                }
            }
        }
    }
    return $v
}

# The connection ends connected within a bounded number of attempts, with
# nothing left in the session's queues.
proc ::chaos::check_conn {client maxWaits} {
    set v {}
    set states {}
    foreach ev $::_emitted {
        if {[lrange $ev 0 1] eq {conn <State>}} { lappend states [dict get $ev -state] }
    }
    if {[$client conn state] ne "connected"} {
        lappend v "ended [$client conn state], states: $states"
    }
    set waits [llength [lsearch -all -exact $states waiting]]
    if {$waits > $maxWaits} {
        lappend v "$waits reconnect waits, at most $maxWaits expected: $states"
    }
    set st [$client conn status]
    foreach key {unacked pending} {
        if {[dict exists $st $key] && [dict get $st $key] != 0} {
            lappend v "$key is [dict get $st $key] at the end"
        }
    }
    return $v
}

# The intervals between refused dials never shrink and each is at least the
# backoff step it follows (the runner sleeps, then dials).
proc ::chaos::check_backoff {chaos backoff} {
    set v {}
    set times {}
    foreach ev [$chaos peer events] {
        if {[lindex $ev 0] eq "refused"} { lappend times [lindex $ev 1] }
    }
    set intervals {}
    for {set i 1} {$i < [llength $times]} {incr i} {
        lappend intervals [expr {[lindex $times $i] - [lindex $times [expr {$i - 1}]]}]
    }
    # The first refusal follows the drop after backoff[0]; the gap between
    # refusals i and i+1 is attempt i+1's step.
    set prev 0
    set i 0
    foreach gap $intervals {
        set step [lindex $backoff [expr {min($i + 1, [llength $backoff] - 1)}]]
        if {$gap < $step * 0.8} {
            lappend v "dial $i came ${gap}ms after the one before, backoff step is ${step}ms"
        }
        if {$gap < $prev - 15} {
            lappend v "dial $i came ${gap}ms after the one before, the previous gap was ${prev}ms: the backoff shrank"
        }
        set prev $gap
        incr i
    }
    return [list $v $intervals]
}
