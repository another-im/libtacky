# sm.tcl - XEP-0198 stream management for a session.
#
# The counts both ways, the queue of stanzas sent and not yet acknowledged
# (each with the op id the host's `send` was given, for the `acked` event),
# the acks the host releases, resumption and the replay after it, and the
# checks on what the server says it handled.
#
# Inbound, the ack is the host's to release (ROBOTS.md's "The store"): a stanza
# reported `handled` is not acknowledged until the host says everything it
# handled is on disk (`durable`), and only then does an <a/> carry it. The
# count the host sees is one count across every session of the account: the
# stream's own h starts over on each fresh bind, and a host still working
# through the old stream's stanzas when the new one is up would otherwise
# report old numbers against the new count. `base_h` is the host's count at
# the start of the current session; the stream's h is the host's minus it,
# and a resume keeps it. An <r/> answered short of what was received leaves
# an <a/> owed, sent as soon as the durable count moves.
#
# Outbound, a stanza is asked about by one <r/> R_DELAY after the first
# stanza not yet asked about, or at once on the R_BATCH-th, so a burst is
# one request and not one per stanza; a probe asks about everything before
# it too, and a replay is asked about at once. At most MAX_UNACKED stanzas,
# and no more than WINDOW_BYTES written, are out unacknowledged; the rest,
# the host's sends and a replay alike, waits in the pending queue and goes
# as the server's acks free room. The window is back-pressure, never an
# end: a send past it waits, it does not end the stream (ending it
# would have the resume replay a full window, so the next send ended
# that one too: a reconnect every few seconds). And it is counted
# in bytes as well as stanzas because a server reads a client through its
# shaper: what the client has written and the server has not read yet
# stands in front of the client's own <a/>s, and a server that sees no
# <a/> for long enough ends the stream for too many unacked stanzas of its
# own (ejabberd's max_ack_queue, 5000) -- 5000 stanzas in flight at 3000 B/s
# are minutes of them.
#
# Without stream management (none offered, the <enable/> refused, or the
# host's -sm 0) a client stream keeps its sends the same way, on the same
# schedule, and asks about them with an XEP-0199 ping to its server in place
# of <r/>: a server handles one stream's stanzas in order (RFC 6120 §10.1),
# so the answer to the ping, a result or an error, covers everything written
# before it, and the same `acked` event goes out for them. Nothing of it
# outlives the connection: there is no resume, so what the stream took and
# never confirmed is dropped with it, not replayed (the host settles its
# own records against the archive).
#
# A resume id is given up only when the server refuses it (<failed/>), when
# the host closes, when the resume deadline passes, or when the server's
# count cannot be true: an h above everything the session ever sent (resends
# included) on <resumed/> or <failed/> is the stream error XEP-0198 §4 names,
# confirms nothing, and the next dial binds afresh and replays the whole
# queue. On a live stream's <a/> the same error ends the connection and the
# id is kept, as the Rust session kept it.
#
# The dict, Get $S sm:
#   across connections: id, durable_h, handled_h, base_h, delivered_h,
#     top_h (the furthest delivered_h has been: a resume can take
#     delivered_h back, never this), failed_h (the h of a <failed/>, kept
#     until the fresh session's Settle has taken it),
#     unacked {{seq node op} ..}, sent_h (every stanza sent on this
#     session, on every stream of it, resends included: the bound on any h
#     the server reports), window (the resumption time the <enabled/> of
#     the id held offered, in ms, "" when it named none), location (the
#     endpoint its <enabled location/> named, "" for none: Where),
#     top_op (the highest op written on any stream: one queued with none
#     above it was written before, and waits to be replayed),
#     struck {op 1 ..}
#     (the ops of stanzas out unacknowledged when a stream error over a
#     stanza ended a stream, StreamError)
#   per connection: enabled, received, outbound, newid, newloc, max, r_pending,
#     last_op (the op of the host's last element written, "" when it was
#     no stanza),
#     ack_owed, last_acked, unrequested {t0 n} or "", asks (the count
#     each <r/> out covers, oldest first: Answered), reasked (a stale <a/>
#     had the request asked again), resume (the id this
#     dial offers), resume_sent, resume_refused, pinging (the
#     stream confirms by ping), pings {id outbound ..} (those not answered,
#     each with the count it covers)
#   the session's: ping_seq (the ids of the pings)

namespace eval ::tacky::xmpp::session::sm {
    namespace path ::tacky::xmpp::session
    variable NS urn:xmpp:sm:3
    variable NS_STREAM http://etherx.jabber.org/streams
    variable NS_STREAMS urn:ietf:params:xml:ns:xmpp-streams
    # How many stanzas may be out unacknowledged: a half-open connection
    # never acks, and without a bound the queue grows until the process does.
    variable MAX_UNACKED 5000
    # ... nor more than this many bytes written: what stands, unread by a
    # shaped server, in front of the client's <a/>s and <r/>s (11 s at
    # ejabberd's 3000 B/s, a third of the ack timeout at 1000 B/s). One
    # stanza goes out whatever its size when nothing is out.
    variable WINDOW_BYTES 32768
    # XEP-0198 §5: an SM-ID SHOULD NOT be longer than 4000 bytes. One
    # longer is not kept (the stream runs without resumption): an id is
    # held across connections and offered on every resume.
    variable MAX_ID 4000
    # The <r/> behind a send waits this long for more sends to cover.
    variable R_DELAY 100
    # ... or goes at once on this many sends without one.
    variable R_BATCH 50
}

proc ::tacky::xmpp::session::sm::Init {S} {
    variable MAX_UNACKED
    variable WINDOW_BYTES
    Set $S sm [dict create id "" durable_h 0 handled_h 0 base_h 0 delivered_h 0 top_h 0 \
        unacked {} unacked_bytes 0 sent_h 0 window "" max_unacked $MAX_UNACKED window_bytes $WINDOW_BYTES \
        enabled 0 received 0 outbound 0 newid "" max "" r_pending 0 ack_owed 0 \
        last_acked "" unrequested "" resume "" resume_sent 0 resume_refused 0 failed_h "" \
        asks {} reasked 0 \
        pinging 0 pings {} ping_seq 0 answered {} struck {} last_op "" top_op 0 location "" newloc ""]
}

# 32-bit arithmetic: whether `a` is at or ahead of `b`, and by how much.
proc ::tacky::xmpp::session::sm::Ahead {a b} {
    return [expr {($a - $b) & 0xFFFFFFFF}]
}

proc ::tacky::xmpp::session::sm::G {S k} { return [dict get $::tacky::xmpp::session::State($S) sm $k] }
proc ::tacky::xmpp::session::sm::P {S k v} { dict set ::tacky::xmpp::session::State($S) sm $k $v }

# The per-connection books, empty: at every dial and every abandon. Not
# failed_h: a <failed h/> confirms what the server had of the old session,
# and the link may die before the fresh session it led to is bound; the
# next dial's fresh session takes it (Settle), else everything it confirmed
# is written again (sm_fuzz resent-after-failed-h, seeds 12 185 283 302).
proc ::tacky::xmpp::session::sm::Reset {S} {
    Unconfirmed $S
    foreach {k v} {enabled 0 received 0 outbound 0 newid "" max "" r_pending 0 ack_owed 0
                   last_acked "" unrequested "" resume "" resume_sent 0 resume_refused 0
                   asks {} reasked 0
                   pinging 0 pings {} last_op "" newloc ""} {
        P $S $k $v
    }
}

# The connection is open: a client holding an id offers it, with the count
# the host has made durable.
proc ::tacky::xmpp::session::sm::Connected {S} {
    set id [G $S id]
    if {[Get $S mode] eq "client" && $id ne ""} {
        set h [SessionDurable $S]
        P $S resume [dict create id $id h $h]
        P $S received $h
        # What was handled and never made durable (a burst whose commit
        # failed and was rolled back, client.tcl AckHeld) comes again from
        # the server: the count handled goes back to the durable one, else
        # the first durable on the resumed stream would ack every stanza up
        # to the old handled count before it is handled again.
        P $S handled_h [G $S durable_h]
        # The id is not logged: it is no credential (a server resumes it
        # only for the account it authenticated, stream.tcl OnFeatures), but
        # it ties this connection to the session before it; its length says
        # one is held, nothing more.
        session::Log $S verbose "resuming session (id of [string length $id] chars) with inbound h=$h"
    } else {
        session::Log $S verbose "fresh session: no resume id"
    }
}

proc ::tacky::xmpp::session::sm::Resumable {S} { return [expr {[G $S id] ne "" && [Wanted $S]}] }
proc ::tacky::xmpp::session::sm::Enabled {S} { return [G $S enabled] }
proc ::tacky::xmpp::session::sm::Unacked {S} { return [llength [G $S unacked]] }
proc ::tacky::xmpp::session::sm::ResumeSent {S} { return [G $S resume_sent] }
proc ::tacky::xmpp::session::sm::ResumeRefused {S} { return [G $S resume_refused] }
# How long the server holds the session of the id held for a resume, in
# ms (its <enabled max/>), or "" when it did not say.
proc ::tacky::xmpp::session::sm::Window {S} { return [G $S window] }

# Whether the host lets the session ask for stream management (-sm).
proc ::tacky::xmpp::session::sm::Wanted {S} {
    set cfg [Get $S config]
    return [expr {$cfg eq "" || [dict get $cfg -sm]}]
}

# What a stream without stream management sent and had not had confirmed
# goes with it: nothing resumes it.
proc ::tacky::xmpp::session::sm::Unconfirmed {S} {
    if {[G $S pinging]} {
        P $S unacked {}
        P $S unacked_bytes 0
        P $S pings {}
        P $S struck {}
    }
}

# Forget the resume id: the host closed, or the session cannot be resumed.
# The unacknowledged queue stays, for the next fresh session (FreshReplay):
# a close is the host's sign-out (`account disable`, a lock that shuts the
# main tier), not a word that what it sent may be lost, and the server may
# not have had a message of it -- the next session sends it again, and a
# duplicate the server did have is the receiver's to drop (its id). What
# the replay leaves out is what a fresh session says afresh: its own
# presence, the answered requests, the room joins (held for muc.tcl).
proc ::tacky::xmpp::session::sm::Drop {S} {
    P $S id ""
    P $S location ""
}

# XEP-0198 §3: the endpoint the <enabled location/> of the id held named,
# where a resume is tried first (session.tcl Dial), "" for none.
proc ::tacky::xmpp::session::sm::Location {S} { return [G $S location] }

# A resume dial to the location failed: the next goes where the session
# always dials.
proc ::tacky::xmpp::session::sm::ForgetLocation {S} { P $S location "" }

# The endpoint an <enabled location/> names, read as a <see-other-host/>
# is, against the dial it came on (stream.tcl RedirectHost: the same
# domain in the header and on the certificate, STARTTLS stays STARTTLS,
# direct TLS stays direct): "" when it names none, or one not followed
# (any on a WebSocket stream, which has no host:port to name). A cluster
# names the node that holds the session, where a resume is cheap, and the
# configured endpoint may land on another, which answers <failed/>.
proc ::tacky::xmpp::session::sm::Where {S text} {
    set text [string trim $text]
    if {$text eq "" || [Get $S framed]} { return "" }
    lassign [stream::RedirectHost [Get $S dialled] $text] ok ep
    if {$ok ne "ok"} {
        session::Log $S debug "the <enabled/> location \"$text\" is not followed: $ep"
        return ""
    }
    return $ep
}

# What the host has made durable, in the current session's count: what an
# <a/> may carry. Nothing of this session yet while the host is still on
# the old one's stanzas.
proc ::tacky::xmpp::session::sm::SessionDurable {S} {
    set d [Ahead [G $S durable_h] [G $S base_h]]
    return [expr {$d < 0x80000000 ? $d : 0}]
}

proc ::tacky::xmpp::session::sm::Handled {S n} {
    if {[Ahead $n [G $S handled_h]] < 0x80000000} { P $S handled_h $n }
}

# Everything handled is on disk: what the next <a/> may carry moves.
proc ::tacky::xmpp::session::sm::Durable {S} {
    set h [G $S handled_h]
    set d [Ahead $h [G $S durable_h]]
    if {$d != 0 && $d < 0x80000000} { P $S durable_h $h }
}

# A stanza the core refused over a parser cap (a stub, stream.tcl's
# Refused), which never reaches the host: counted as any inbound stanza,
# and, when the host has handled and stored everything before it, taken as
# handled and durable at once, so the next <a/> covers it and the server
# does not replay it on a resume. Otherwise the host's next `handled`, of a
# stanza behind it, covers it.
proc ::tacky::xmpp::session::sm::Skipped {S node} {
    set prior [expr {([G $S base_h] + [G $S received]) & 0xFFFFFFFF}]
    Count $S $node
    if {[G $S handled_h] == $prior && [G $S durable_h] == $prior} {
        set h [expr {($prior + 1) & 0xFFFFFFFF}]
        P $S handled_h $h
        P $S durable_h $h
    }
}

# An inbound stanza (message, presence, iq) on this stream. The id of an
# IQ's answer (result or error) is noted while requests wait in the
# unacked queue: a fresh session does not replay a request already answered
# (FreshReplay). Bounded: past MAX_ANSWERED the notes start again, which
# at worst replays an answered request.
variable ::tacky::xmpp::session::sm::MAX_ANSWERED 4096
proc ::tacky::xmpp::session::sm::Count {S node} {
    variable MAX_ANSWERED
    P $S received [expr {([G $S received] + 1) & 0xFFFFFFFF}]
    if {[dict get $node tag] eq "iq" && [llength [G $S unacked]]} {
        set attrs [dict get $node attrs]
        if {[dict getdef $attrs type ""] in {result error} && [dict getdef $attrs id ""] ne ""
                && [AnswersOurs $S [dict get $attrs id] [dict getdef $attrs from ""]]} {
            set answered [G $S answered]
            if {[dict size $answered] >= $MAX_ANSWERED} { set answered {} }
            dict set answered [dict get $attrs id] 1
            P $S answered $answered
        }
    }
}

# Whether an iq answer with $id from $from answers a request in the unacked
# queue: one the queue holds with that id, sent to $from (bare or full, as
# it was addressed), or to nobody (our own account or server), which our
# bare JID, our server or no sender answers. Anyone else's `result` with
# our id is noise, not an answer: it would make a fresh session skip the
# request (FreshReplay) and the host wait out the iq timeout for nothing.
proc ::tacky::xmpp::session::sm::AnswersOurs {S id from} {
    set from [string tolower $from]
    set bound [string tolower [Get $S bound_jid]]
    set bare [lindex [split $bound /] 0]
    set domain [lindex [split $bare @] end]
    foreach e [G $S unacked] {
        set node [lindex $e 1]
        if {[dict get $node tag] ne "iq"} continue
        set attrs [dict get $node attrs]
        if {[dict getdef $attrs id ""] ne $id || [dict getdef $attrs type ""] ni {get set}} continue
        set to [string tolower [dict getdef $attrs to ""]]
        if {$to eq ""} { return [expr {$from in [list "" $bare $domain]}] }
        if {$from eq $to} { return 1 }
        # A request to a bare JID answered by the account's server or a
        # resource of it; one to a full JID by its bare.
        if {[string first / $to] < 0 && [lindex [split $from /] 0] eq $to} { return 1 }
        if {[string first / $from] < 0 && [lindex [split $to /] 0] eq $from} { return 1 }
        return 0
    }
    return 0
}

# The h of the stanza being handed to the host, in the host's count.
proc ::tacky::xmpp::session::sm::Delivered {S} {
    set h [expr {([G $S base_h] + [G $S received]) & 0xFFFFFFFF}]
    P $S delivered_h $h
    set d [Ahead $h [G $S top_h]]
    if {$d != 0 && $d < 0x80000000} { P $S top_h $h }
    return $h
}

# How many more stanzas the window takes now: none while what is out
# unacknowledged has reached the byte window, else what the count leaves.
proc ::tacky::xmpp::session::sm::Room {S} {
    if {![G $S enabled]} { return 1000000000 }
    set n [llength [G $S unacked]]
    if {$n && [G $S unacked_bytes] >= [G $S window_bytes]} { return 0 }
    return [expr {max(0, [G $S max_unacked] - $n)}]
}

# A stanza of the host's went onto the stream ($bytes of it written):
# counted, kept for its ack, and the <r/> behind it scheduled.
proc ::tacky::xmpp::session::sm::Sent {S node op {bytes 0}} {
    # A server counts stanzas only (XEP-0198 §4): any other top-level
    # element (a console's own) is neither asked about, counted toward h,
    # nor kept for a replay. The last one written is noted either way
    # (StreamError).
    if {![IsStanza $node]} {
        P $S last_op ""
        return
    }
    P $S last_op $op
    if {$op > [G $S top_op]} { P $S top_op $op }
    set u [G $S unrequested]
    if {$u eq ""} {
        P $S unrequested [list [liveness::Now] 1]
    } else {
        P $S unrequested [list [lindex $u 0] [expr {[lindex $u 1] + 1}]]
    }
    set enabled [G $S enabled]
    if {!$enabled && ![G $S pinging]} return
    set seq [expr {([G $S outbound] + 1) & 0xFFFFFFFF}]
    P $S outbound $seq
    if {$enabled} { P $S sent_h [expr {([G $S sent_h] + 1) & 0xFFFFFFFF}] }
    # Appended in place: the queue may hold thousands, and a copy per send
    # would make a burst quadratic.
    upvar #0 ::tacky::xmpp::session::State($S) st
    set sm [dict get $st sm]
    dict set st sm {}
    dict lappend sm unacked [list $seq $node $op $bytes]
    dict incr sm unacked_bytes $bytes
    dict set st sm $sm
    unset sm
    # The callers send only into Room; past it is a bug of theirs, not a
    # reason to end the stream.
    set n [llength [G $S unacked]]
    if {$n > [G $S max_unacked]} {
        session::Log $S warning "a stanza went out past the SM window: $n unacknowledged"
    }
}

# Whether $node is the request (an iq get or set) with $id addressed to $to
# ("" for none: the server), as session::withdraw names one, or the message.
proc ::tacky::xmpp::session::sm::IsRequest {node id to} {
    set attrs [dict get $node attrs]
    if {[dict get $node tag] eq "message"} {
        return [expr {[dict getdef $attrs id ""] eq $id && [dict getdef $attrs to ""] eq $to}]
    }
    if {[dict get $node tag] ne "iq"} { return 0 }
    return [expr {[dict getdef $attrs type ""] in {get set}
        && [dict getdef $attrs id ""] eq $id && [dict getdef $attrs to ""] eq $to}]
}

# The request $id to $to the host withdrew (session::withdraw), off the
# unacknowledged queue with its bytes, so neither a resume nor a fresh
# session writes it again. The rest keep their seq: Pop goes by them, and
# the server's h counts what it received, withdrawn or not. How many came
# off.
proc ::tacky::xmpp::session::sm::Withdraw {S id to} {
    set unacked [G $S unacked]
    set keep {}
    set n 0
    set freed 0
    foreach e $unacked {
        if {[IsRequest [lindex $e 1] $id $to]} {
            incr n
            incr freed [lindex $e 3]
            continue
        }
        lappend keep $e
    }
    if {$n} {
        P $S unacked $keep
        P $S unacked_bytes [expr {max(0, [G $S unacked_bytes] - $freed)}]
    }
    return $n
}

# Whether a node is a stanza of the client namespace (RFC 6120 §8): a
# message, presence or iq, its namespace jabber:client or left to the
# stream's default.
proc ::tacky::xmpp::session::sm::IsStanza {node} {
    return [expr {[dict get $node tag] in {message presence iq}
        && [dict get $node ns] in {"" jabber:client}}]
}

# The <enable/> this session asks with: resumable, but for an anonymous
# session (-anonymous 1, since 1.3.0-rc1), which asks for acks alone. A
# resume signs in first, and an anonymous sign-in is a new user, so the
# server finds no previous session of it (ejabberd 26.09: "Previous session
# not found") while it keeps the old one waiting for a resume out to its
# timeout -- in the rooms too, where the ghost holds the guest's nick and
# its join again is refused with <conflict/>. Not resumable, the old
# session ends with its connection and the guest comes back at once
# (streams.tcl GuestRejoin).
proc ::tacky::xmpp::session::sm::EnableNode {S} {
    set cfg [Get $S config]
    if {$cfg ne "" && [dict getdef $cfg -anonymous 0]} { return [Node enable {}] }
    return [Node enable [dict create resume true]]
}

# What the sign-in inlines (XEP-0388, XEP-0386): <resume/> when an id is
# held and not refused, which counts as sent once this returns it (call it
# only for what goes out), else <enable/> for the Bind 2 request.
proc ::tacky::xmpp::session::sm::Request {S} {
    set r [G $S resume]
    if {$r ne "" && ![G $S resume_refused]} {
        P $S resume_sent 1
        return [Node resume [dict create h [dict get $r h] previd [dict get $r id]]]
    }
    return [EnableNode $S]
}

proc ::tacky::xmpp::session::sm::Node {tag attrs} {
    variable NS
    return [dict create tag $tag ns $NS attrs $attrs body {} tail {} children {}]
}

# <r/> now, covering everything sent before it; without stream management,
# a ping to the server, which covers the same.
proc ::tacky::xmpp::session::sm::AskNow {S} {
    if {[G $S enabled]} {
        session::Send $S [Node r {}]
        # A server that never answers ends on the ack timeout; without one
        # the list keeps its newest 256.
        P $S asks [lrange [linsert [G $S asks] end [G $S outbound]] end-255 end]
    } elseif {[G $S pinging]} {
        set seq [expr {[G $S ping_seq] + 1}]
        P $S ping_seq $seq
        set id tacky-confirm-$seq
        upvar #0 ::tacky::xmpp::session::State($S) st
        dict set st sm pings $id [G $S outbound]
        session::Send $S [dict create tag iq ns jabber:client \
            attrs [dict create type get id $id] body {} tail {} \
            children [list [dict create tag ping ns urn:xmpp:ping attrs {} body {} tail {} children {}]]]
    } else {
        return 0
    }
    P $S unrequested ""
    return 1
}

# The answer to one of AskNow's pings, a result or an error, from our
# server (no `from`, our domain or our bare JID, RFC 6120 §8.1.2.1): it
# confirms everything sent before the ping, and so answers every earlier
# ping too. 1 when it was such an answer; anything else is the host's.
proc ::tacky::xmpp::session::sm::PingAnswer {S node} {
    if {![G $S pinging] || [dict get $node tag] ne "iq"} { return 0 }
    set a [dict get $node attrs]
    if {![dict exists $a type] || [dict get $a type] ni {result error}} { return 0 }
    if {![dict exists $a id] || ![dict exists [G $S pings] [dict get $a id]]} { return 0 }
    if {[dict exists $a from] && ![FromServer $S [dict get $a from]]} { return 0 }
    set h [dict get [G $S pings] [dict get $a id]]
    set left {}
    dict for {id covers} [G $S pings] {
        if {[Ahead $h $covers] >= 0x80000000} { dict set left $id $covers }
    }
    P $S pings $left
    liveness::Acked $S
    set acked [Pop $S $h]
    if {[llength $acked]} { EmitAcked $S $acked }
    return 1
}

proc ::tacky::xmpp::session::sm::FromServer {S from} {
    set domain [dict get [Get $S config] -domain]
    set bare [lindex [split [Get $S bound_jid] /] 0]
    return [expr {[string equal -nocase $from $domain]
        || ($bare ne "" && [string equal -nocase $from $bare])}]
}

# A probe on a ready stream: <r/> under stream management, else the ping
# AskNow confirms by, covering every send before it either way. 0 when
# there is nothing to probe with (a component stream).
proc ::tacky::xmpp::session::sm::Probe {S} {
    if {![Get $S ready]} { return 0 }
    return [AskNow $S]
}

# The <r/> behind the sends, when its window is up or the batch is full.
proc ::tacky::xmpp::session::sm::Due {S now} {
    variable R_DELAY
    variable R_BATCH
    set u [G $S unrequested]
    if {$u eq "" || (![G $S enabled] && ![G $S pinging])} return
    lassign $u t0 n
    if {$n >= $R_BATCH || $now - $t0 >= $R_DELAY} {
        AskNow $S
        liveness::AckAsked $S $now
    }
}

# When the <r/> behind the sends is due, or "".
proc ::tacky::xmpp::session::sm::Deadline {S} {
    variable R_DELAY
    set u [G $S unrequested]
    if {$u eq "" || (![G $S enabled] && ![G $S pinging])} { return "" }
    return [expr {[lindex $u 0] + $R_DELAY}]
}

# Send the <a/> owed for what the host has released: one the server asked
# for, or one answered short before and now able to say more.
proc ::tacky::xmpp::session::sm::Release {S} {
    variable NS
    if {![G $S enabled] || ![Get $S opened]} return
    set dh [SessionDurable $S]
    set moved [expr {[G $S last_acked] ne $dh}]
    if {[G $S r_pending] || ([G $S ack_owed] && $moved)} {
        session::Send $S [Node a [dict create h $dh]]
        P $S last_acked $dh
        P $S r_pending 0
        P $S ack_owed [expr {$dh != [G $S received]}]
    }
}

# A graceful close (session.tcl Close): one last <a/> with the count the
# host has made durable, right before the footer (XEP-0198 §4 RECOMMENDED),
# so the server neither resends what was handled nor bounces it back to
# its sender as undelivered; what the host has not stored yet is not
# counted, and the server's offline handling keeps it.
proc ::tacky::xmpp::session::sm::Final {S} {
    if {![G $S enabled] || ![Get $S opened]} return
    set dh [SessionDurable $S]
    session::Send $S [Node a [dict create h $dh]]
    P $S last_acked $dh
    P $S r_pending 0
}

# RFC 6120 path: after the post-authentication features (an id held) or
# after the bind. <resume/>, else <enable/>, else Ready without stream
# management.
proc ::tacky::xmpp::session::sm::Begin {S} {
    if {[Get $S mode] ne "client" || ![Offered $S] || ![Wanted $S]} {
        session::Ready $S 0
        return
    }
    stream::Phase $S sm
    set r [G $S resume]
    if {$r ne "" && ![G $S resume_refused]} {
        P $S resume_sent 1
        session::Send $S [Node resume [dict create h [dict get $r h] previd [dict get $r id]]]
        return
    }
    session::Send $S [EnableNode $S]
}

# Whether the stream's features offered XEP-0198.
proc ::tacky::xmpp::session::sm::Offered {S} {
    variable NS
    if {[Get $S provisional]} { return [expr {$NS in [Get $S features]}] }
    set f [Get $S features]
    if {$f eq "" || [catch {dict get $f children} kids]} { return 0 }
    foreach c $kids {
        if {[dict get $c tag] eq "sm" && [dict get $c ns] eq $NS} { return 1 }
    }
    return 0
}

proc ::tacky::xmpp::session::sm::Attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}

proc ::tacky::xmpp::session::sm::U32 {v} {
    if {[regexp {^[0-9]+$} $v] && $v <= 4294967295} { return [expr {$v + 0}] }
    return ""
}

# An element in the XEP-0198 namespace, at any phase: 1 when it was ours.
proc ::tacky::xmpp::session::sm::Handle {S node} {
    variable NS
    if {[dict get $node ns] ne $NS} { return 0 }
    switch -- [dict get $node tag] {
        enabled - resumed - failed {
            if {[Get $S phase] ne "sm"} { return 1 }
            set r [Setup $S $node]
            if {![Get $S conn]} { return 1 }
            switch -- $r {
                enabled  { session::Ready $S 0 }
                resumed  { session::Ready $S 1 }
                refused  { session::Ready $S 0 }
                failed   {
                    # The window expired: not an error, the way into a fresh
                    # bind. The server will not repeat its features, so the
                    # bind goes on the ones it sent.
                    stream::Phase $S bind
                    bind::Begin $S [Get $S features]
                }
            }
            return 1
        }
        r {
            if {[Get $S phase] ne "ready"} { return 1 }
            # Not answered here: what may go out is what the host has made
            # durable (Release, from the settle after this element).
            P $S r_pending 1
            Release $S
            return 1
        }
        a {
            if {[Get $S phase] ne "ready"} { return 1 }
            set raw [Attr $node h]
            set h [U32 $raw]
            if {$h eq ""} {
                stream::Fail $S "the server's <a/> carries no count: h=\"$raw\""
                return 1
            }
            if {[TooHigh $S $h]} {
                session::End $S transport [CountError $S $h] undefined-condition
                return 1
            }
            # XEP-0198 §4: an <a/> answers the <r/>s whose count it reaches.
            # One that reaches none of them and confirms nothing new -- an h
            # at or below the last one, a stale or forged count -- is no
            # sign of the link: the requests stay unanswered (their timeout
            # runs on) and the oldest is asked again, once.
            set answered [Answered $S $h]
            set acked [Pop $S $h]
            if {!$answered && ![llength $acked] && [Ahead [G $S outbound] $h] != 0} {
                session::Log $S debug "the server's <a h='$h'/> confirms nothing new\
                    (sent [G $S outbound]): not taken as an answer"
                if {[llength [G $S asks]] && ![G $S reasked]} {
                    P $S reasked 1
                    AskNow $S
                }
                return 1
            }
            P $S reasked 0
            liveness::Acked $S
            if {[llength $acked]} { EmitAcked $S $acked }
            session::Flush $S
            return 1
        }
    }
    return 0
}

# <enabled/>, <resumed/> or <failed/>, alone (Handle) or inside a SASL2
# success (Inline): the stream's books follow, and what it was is returned:
# enabled, resumed, failed (a resume refused: bind afresh), refused (the
# enable refused: go on without), or "" when <resumed/> could not be taken
# and the connection has ended on it.
proc ::tacky::xmpp::session::sm::Setup {S node} {
    switch -- [dict get $node tag] {
        enabled {
            variable MAX_ID
            P $S enabled 1
            set resumable [expr {[Attr $node resume] in {true 1}}]
            set id [Attr $node id]
            if {$resumable && [string length [encoding convertto utf-8 $id]] > $MAX_ID} {
                session::Log $S warning "the server's stream management id is longer than\
                    XEP-0198's 4000 bytes: not kept, this stream cannot be resumed"
                set resumable 0
            }
            P $S newid [if {$resumable} {string cat $id}]
            P $S max [expr {$resumable ? [Attr $node max] : ""}]
            set max [U32 [G $S max]]
            P $S window [expr {$max ne "" && $max > 0 ? $max * 1000 : ""}]
            P $S newloc [if {$resumable} {Where $S [Attr $node location]}]
            return enabled
        }
        resumed {
            set r [G $S resume]
            set previd [Attr $node previd]
            if {$r eq "" || $previd eq "" || $previd ne [dict get $r id]} {
                P $S resume_refused 1
                stream::Fail $S "the server resumed a session other than the one asked for"
                return ""
            }
            set h [U32 [Attr $node h]]
            if {$h eq ""} {
                P $S resume_refused 1
                stream::Fail $S "the server's <resumed/> carries no count"
                return ""
            }
            P $S enabled 1
            P $S outbound $h
            P $S newid [dict get $r id]
            P $S newloc [G $S location]
            return resumed
        }
        failed {
            # §6: the stanza error condition it carries, for the log.
            set cond ""
            foreach c [dict get $node children] {
                if {[dict get $c ns] eq "urn:ietf:params:xml:ns:xmpp-stanzas"} {
                    set cond [dict get $c tag]
                    break
                }
            }
            if {$cond eq ""} { set cond "no condition given" }
            if {[G $S resume_sent] && ![G $S resume_refused]} {
                session::Log $S info "the server refused the resume ($cond): a fresh session"
                P $S failed_h [U32 [Attr $node h]]
                P $S resume_refused 1
                P $S received 0
                P $S id ""
                P $S location ""
                return failed
            }
            session::Log $S info "the server refused stream management ($cond): going on without it"
            P $S enabled 0
            return refused
        }
    }
    return ""
}

# The same elements arriving inline in a SASL2 <success/> (sasl.tcl calls
# it, then Ready itself). Returns what Setup did.
proc ::tacky::xmpp::session::sm::Inline {S node} {
    return [Setup $S $node]
}

# Whether `h` acknowledges more than this session was ever sent.
proc ::tacky::xmpp::session::sm::TooHigh {S h} {
    set ahead [Ahead $h [G $S sent_h]]
    return [expr {$ahead != 0 && $ahead < 0x80000000}]
}

# XEP-0198 §4: <undefined-condition/> with <handled-count-too-high/>, then
# the connection ends with the reason this returns.
proc ::tacky::xmpp::session::sm::CountError {S h} {
    variable NS
    variable NS_STREAM
    variable NS_STREAMS
    set sent [G $S sent_h]
    # The error must reach the server before the socket goes, the footer
    # behind it: the end that follows is polite.
    Set $S polite_end 1
    session::Send $S [dict create tag error ns $NS_STREAM attrs {} body {} tail {} children [list \
        [dict create tag undefined-condition ns $NS_STREAMS attrs {} body {} tail {} children {}] \
        [dict create tag handled-count-too-high ns $NS attrs [dict create h $h send-count $sent] \
            body {} tail {} children {}]]]
    return "stream error: undefined-condition: handled-count-too-high: the server reports $h handled, $sent were sent"
}

# Whether h answers one of the <r/>s out (asks: the count each covers,
# oldest first): those it reaches are answered and dropped.
proc ::tacky::xmpp::session::sm::Answered {S h} {
    set asks [G $S asks]
    set i 0
    foreach c $asks {
        if {[Ahead $h $c] >= 0x80000000} break
        incr i
    }
    if {$i} { P $S asks [lrange $asks $i end] }
    return [expr {$i > 0}]
}

# Every stanza the server's h confirms, oldest first, off the queue, as
# {node op} pairs.
proc ::tacky::xmpp::session::sm::Pop {S h} {
    set unacked [G $S unacked]
    set i 0
    set acked {}
    set freed 0
    foreach e $unacked {
        if {[Ahead $h [lindex $e 0]] >= 0x80000000} break
        lappend acked [lrange $e 1 2]
        incr freed [lindex $e 3]
        incr i
    }
    if {$i} {
        P $S unacked [lrange $unacked $i end]
        P $S unacked_bytes [expr {max(0, [G $S unacked_bytes] - $freed)}]
        set struck [G $S struck]
        if {[dict size $struck]} {
            foreach a $acked { dict unset struck [lindex $a 1] }
            P $S struck $struck
        }
    }
    # Nothing waits any more: no answer is worth remembering.
    if {$i == [llength $unacked]} { P $S answered {} }
    return $acked
}

proc ::tacky::xmpp::session::sm::EmitAcked {S acked} {
    set nodes {}
    set ops {}
    foreach a $acked {
        lappend nodes [lindex $a 0]
        lappend ops [lindex $a 1]
    }
    session::Emit $S [dict create type acked stanzas $nodes ops $ops]
}

# At Ready: every h the server reports for the old stream goes through
# here -- the one on <resumed/>, or the one a <failed/> carried before the
# fresh bind. One past what was ever sent is refused (the error is raised
# with the reason; the id is gone); else the stanzas it confirms come back.
# A fresh session counts from zero both ways; the host's count does not.
proc ::tacky::xmpp::session::sm::Settle {S resumed} {
    set old [expr {$resumed ? [G $S outbound] : [G $S failed_h]}]
    P $S failed_h ""
    if {$old ne "" && [TooHigh $S $old]} {
        P $S id ""
        return -code error [CountError $S $old]
    }
    P $S id [if {[G $S enabled]} {G $S newid}]
    P $S location [if {[G $S id] ne ""} {G $S newloc}]
    if {!$resumed} {
        # The new session's count starts past every h the host has been
        # given or reported, not at the last one delivered: a resume takes
        # delivered_h back to what was durable, and the host, still
        # working through what the old stream gave it, reports counts
        # above it. Started at delivered_h, the new session's <a/> would
        # cover its first stanzas with those old numbers, before the host
        # had them (sm_fuzz ack-before-durable and client-h-too-high,
        # seeds 36 115 365 369): the server drops them, lost.
        set base [G $S delivered_h]
        foreach k {top_h handled_h durable_h} {
            set d [Ahead [G $S $k] $base]
            if {$d != 0 && $d < 0x80000000} { set base [G $S $k] }
        }
        P $S base_h $base
        P $S sent_h 0
        # A fresh session counts inbound from zero too, whatever the resume
        # this dial offered said: a SASL2 <success/> may bind afresh without
        # answering the <resume/> at all, which refuses it as surely as
        # <failed/> does.
        P $S received 0
        if {[G $S resume] ne ""} { P $S resume_refused 1 }
    }
    # A client stream without stream management confirms by ping from
    # here on (AskNow).
    P $S pinging [expr {![G $S enabled] && [Get $S mode] eq "client"}]
    if {$old eq ""} { return {} }
    return [Pop $S $old]
}

# The queue to replay, taken off: {node op} pairs, oldest first.
proc ::tacky::xmpp::session::sm::TakeUnacked {S} {
    set out {}
    foreach e [G $S unacked] { lappend out [lrange $e 1 2] }
    P $S unacked {}
    P $S unacked_bytes 0
    return $out
}

# The ids of the requests answered on the old stream, taken off (Count).
proc ::tacky::xmpp::session::sm::TakeAnswered {S} {
    set a [G $S answered]
    P $S answered {}
    return $a
}

# What of the old session's queue a fresh session replays: all of it but
# the presence it broadcast (no `to`). A fresh session
# has a presence of its own, the host's current one (client.tcl), and the
# old one is stale at best -- an `unavailable` would sign the new session
# out -- and at worst ahead of what the host means to say first: Prosody
# hands the offline store to a session at its initial presence unless the
# session has asked the archive before, so a dead stream's presence
# replayed at the head of the new one would have the whole offline
# store flushed live ahead of the catch-up that was to bring it. Other
# directed presence (to a contact, a room's status, a nick change, a
# room's leave) is the old session's to repeat.
#
# Nor a room's join (a directed presence with XEP-0045's <x/>), when
# $holdJoins (a client stream): it is held, not replayed, and handed up
# with the ready event (`rejoins`, oldest first), for the client's room
# module to judge. The fresh session joins its rooms itself (bookmarks,
# with the history rule of muc.tcl's join), so the raw join repeated was a
# second join, for which the room replayed its history again -- 20 lines
# of up to 50 KB in a busy room, at every unlock of a phone whose
# stream closes at each lock. A leave in the queue after a join to
# the same room takes the join back: the leave is replayed and the join
# never handed up.
#
# Nor a request (an IQ get or set) the old stream already had answered
# (Count noted the answer's id, $answered): its answer reached the host,
# and asking again only makes the server do it twice -- a second MAM page, a
# second upload slot, a second publish.
#
# Messages are always replayed, all but a room's (type groupchat to the
# room's bare JID) when $holdJoins: that one is held and handed up with the
# joins, in `rejoins` too, for the room module to write once the fresh
# session is in the room again. A room takes a message only from an
# occupant, and the fresh session is none until it has rejoined: where the
# server binds a new resource to every session (MongooseIM's Bind 2,
# <tag>/<random>) the message replayed ahead of the join was refused
# (not-acceptable) and its row failed, though the room had the first copy
# (test_flaky_send.tcl's flaky-room-ack-lost-fresh). A room's private
# message (to room/nick, carrying XEP-0045's muc#user <x/>, as
# message.tcl writes every one) is held so too: the room checks the
# sender's role in the room, and ahead of the rejoin the fresh session has
# none -- ejabberd refuses it forbidden, Prosody not-acceptable.
# Returns {replay rejoins}, both lists of {node op}
# pairs.
proc ::tacky::xmpp::session::sm::FreshReplay {replay {answered {}} {holdJoins 0}} {
    set out {}
    set held {}
    set roomSends {}
    foreach e $replay {
        set node [lindex $e 0]
        set tag [dict get $node tag]
        set attrs [dict get $node attrs]
        if {$tag eq "presence" && ![dict exists $attrs to]} continue
        if {$tag eq "iq" && [dict getdef $attrs type ""] in {get set}
                && [dict exists $answered [dict getdef $attrs id ""]]} continue
        if {$holdJoins && $tag eq "message" && ([RoomPm $node] || [RoomLine $node])} {
            lappend roomSends $e
            continue
        }
        if {$holdJoins && $tag eq "presence"} {
            set room [string tolower [lindex [split [dict get $attrs to] /] 0]]
            switch -- [RoomPresence $node] {
                join {
                    lappend held $room $e
                    continue
                }
                leave {
                    set keep {}
                    foreach {r h} $held { if {$r ne $room} { lappend keep $r $h } }
                    set held $keep
                }
            }
        }
        lappend out $e
    }
    set rejoins {}
    foreach {- h} $held { lappend rejoins $h }
    return [list $out [concat $rejoins $roomSends]]
}

# Whether $node is a room's private message: a message to a full JID
# that carries XEP-0045's muc#user <x/> (XEP-0045 7.5), not an error.
proc ::tacky::xmpp::session::sm::RoomPm {node} {
    set attrs [dict get $node attrs]
    if {[dict get $node tag] ne "message" || [dict getdef $attrs type ""] eq "error"
            || [string first / [dict getdef $attrs to ""]] < 0} { return 0 }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq "x" && [dict get $c ns] eq "http://jabber.org/protocol/muc#user"} {
            return 1
        }
    }
    return 0
}

# What the host queued while no stream was up ($pending, {node op} pairs),
# on a fresh session of a client: its rooms' private messages (RoomPm)
# and, since 1.3.0, its rooms' lines (RoomLine) are taken out and handed
# up with the rejoins, as FreshReplay's are, for the room module to write
# once this session is in the room; the rest stays queued: written while
# the link was down, it would go out first thing on the new stream,
# ahead of the rejoin, and the room refuse it.
# Returns {pending held}.
proc ::tacky::xmpp::session::sm::HoldRoomPms {pending} {
    set keep {}
    set held {}
    foreach e $pending {
        if {[RoomPm [lindex $e 0]] || [RoomLine [lindex $e 0]]} {
            lappend held $e
        } else {
            lappend keep $e
        }
    }
    return [list $keep $held]
}

# Whether $node is a room's line: a groupchat message to a bare JID.
proc ::tacky::xmpp::session::sm::RoomLine {node} {
    set attrs [dict get $node attrs]
    expr {[dict get $node tag] eq "message" && [dict getdef $attrs type ""] eq "groupchat"
        && [dict getdef $attrs to ""] ne "" && [string first / [dict get $attrs to]] < 0}
}

# join for a directed available presence to room/nick carrying XEP-0045's
# <x xmlns='http://jabber.org/protocol/muc'/>, leave for an unavailable one
# to a full JID, "" for anything else.
proc ::tacky::xmpp::session::sm::RoomPresence {node} {
    set attrs [dict get $node attrs]
    set to [dict getdef $attrs to ""]
    if {[string first / $to] < 0} { return "" }
    switch -- [dict getdef $attrs type ""] {
        "" {
            foreach c [dict get $node children] {
                if {[dict get $c tag] eq "x" && [dict get $c ns] eq "http://jabber.org/protocol/muc"} {
                    return join
                }
            }
        }
        unavailable { return leave }
    }
    return ""
}

# The server ended the stream over a stanza of ours (a stream error
# StanzaCondition names): which of the unacknowledged ones go with it,
# taken off the queue and returned as {node op} pairs, oldest first. A
# server reads one stream in order and stops at the element it ends it
# for, so the host's element written last is the likeliest and goes now
# (when it was no stanza it is in no queue: nothing goes for it); the
# rest are struck, replayed once more, and go too if they are still out
# when the next such error comes. Without this the replay that follows a
# refused resume writes the same stanza on every new stream and draws the
# same error, a reconnect a second for ever.
#
# When the caller can tell the offender by what it says ($sure, a command
# prefix answering 1 for a node that surely drew the error: a 'from' not
# ours for <invalid-from/>), the unacknowledged stanzas it names go alone
# and the rest are neither dropped nor struck: a server may end the stream
# a second after the stanza, with others written behind it.
proc ::tacky::xmpp::session::sm::StreamError {S {sure {}}} {
    set unacked [G $S unacked]
    set n [llength $unacked]
    if {!$n} { return {} }
    set struck [G $S struck]
    if {[llength $sure]} {
        set keep {}
        set dropped {}
        set freed 0
        foreach e $unacked {
            if {[{*}$sure [lindex $e 1]]} {
                lappend dropped [lrange $e 1 2]
                incr freed [lindex $e 3]
                dict unset struck [lindex $e 2]
            } else {
                lappend keep $e
            }
        }
        if {[llength $dropped]} {
            P $S unacked $keep
            P $S unacked_bytes [expr {max(0, [G $S unacked_bytes] - $freed)}]
            P $S struck $struck
            return $dropped
        }
    }
    set last [G $S last_op]
    set keep {}
    set dropped {}
    set freed 0
    set i 0
    foreach e $unacked {
        set op [lindex $e 2]
        if {([incr i] == $n && $op eq $last) || [dict exists $struck $op]} {
            lappend dropped [lrange $e 1 2]
            incr freed [lindex $e 3]
            dict unset struck $op
        } else {
            lappend keep $e
            dict set struck $op 1
        }
    }
    P $S unacked $keep
    P $S unacked_bytes [expr {max(0, [G $S unacked_bytes] - $freed)}]
    P $S struck $struck
    return $dropped
}

# The stream error conditions a server ends a stream with over what one
# stanza of ours said (RFC 6120 §4.9.3); the others (a shutdown, a
# timeout, a reset) are no word on what was written. A policy-violation
# whose text says the server's own queue to us overflowed (ejabberd's "Too
# many unacked stanzas", over its max_ack_queue) is about what it sent, not
# what we wrote: our last stanza may well have been delivered.
proc ::tacky::xmpp::session::sm::StanzaCondition {condition {text ""}} {
    if {$condition eq "policy-violation" && [string match -nocase *unacked* $text]} { return 0 }
    return [expr {$condition in {bad-format improper-addressing invalid-from
        invalid-namespace invalid-xml not-well-formed policy-violation
        restricted-xml unsupported-stanza-type}}]
}

# The replay is asked about at once: it is what the server is to confirm
# before anything else.
proc ::tacky::xmpp::session::sm::AfterReplay {S} {
    # The strikes of stanzas the replay left out (a broadcast presence, an
    # answered request) or that went since go with them.
    set struck [G $S struck]
    if {[dict size $struck]} {
        set live {}
        foreach e [G $S unacked] { dict set live [lindex $e 2] 1 }
        foreach p [Get $S pending] { dict set live [lindex $p 1] 1 }
        dict for {op -} $struck {
            if {![dict exists $live $op]} { dict unset struck $op }
        }
        P $S struck $struck
    }
    if {[G $S unrequested] ne "" && ([G $S enabled] || [G $S pinging])} {
        AskNow $S
        liveness::AckAsked $S [liveness::Now]
    }
}

# The connection ended. Only a stream that settled the question keeps an
# answer: one that reached Ready has its id already; one refused keeps
# none; one that died between the socket and <resumed/> leaves the id as it
# was, the server still holding that session.
proc ::tacky::xmpp::session::sm::Ended {S ready} {
    if {!$ready && [G $S resume_refused]} { P $S id "" }
    Unconfirmed $S
    P $S pinging 0
    P $S enabled 0
    P $S unrequested ""
}
