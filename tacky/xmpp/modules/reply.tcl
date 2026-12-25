# XEP-0461 Message Replies + XEP-0428 Fallback Indication
#
# Public procs:
#   reply::parse msgNode          -> {id to}  ('' '' when not a reply)
#   reply::strip_fallback node b  -> body with the quoted-reply span(s) dropped
#   reply::fallback_ranges node b -> those spans, merged, as {start end} pairs
#   reply::fallback_explicit node -> whether a fallback names a span of its own
#   reply::map_offset ranges n    -> an offset into the body after stripping
#   reply::quote_end body end     -> where a reply's quote ends, `end` read
#                                     in the unit that closes a line
#   reply::echo_len body target   -> length of a leading quote of `target`
#                                     left in the body (unmarked, or twice)
#   reply::quote quoteBody        -> {prefix len}  outgoing "> " quote + its
#                                     codepoint length (the XEP-0428 fallback end)
#   reply::pick_id isMuc serverId originId ownId ?roomStamps? ?settled?
#                                 -> the id a peer resolves against
#
# quote and strip_fallback are inverses: quote prepends the fallback span,
# strip_fallback removes it.

namespace eval reply {
    namespace export parse strip_fallback fallback_ranges fallback_explicit strip_ranges map_offset quote pick_id quote_lines quote_end echo_len unmap_offset add_range
    # Spans read of one message (fallback_ranges).
    variable MAX_SPANS 256
}

# Extract {reply_id reply_to} from a <message> node, or {"" ""}.
proc reply::parse {msgNode} {
    set replyNode [lindex [xsearch $msgNode reply -ns urn:xmpp:reply:0] 0]
    if {$replyNode eq ""} {
        return [list "" ""]
    }
    list [xsearch $replyNode -get @id] [xsearch $replyNode -get @to]
}

# The XEP-0428 fallback spans of a body, for the `for` namespaces in
# `fors`, as a sorted list of disjoint {start end} pairs (codepoint indices,
# end-exclusive) clamped to the body. A <fallback/> with no child at all
# says the whole body is fallback (XEP-0428 §4), one naming only a
# <subject/> none of it; a <body/> with no start or
# end runs from the body's start or to its end. An offset that is not a
# non-negative integer makes its span unreadable, and it is skipped rather
# than guessed at. Overlapping and touching spans are merged, so that every
# span indexes the original body and removing one never shifts another.
#
# A <fallback/> that came in the clear beside a legacy OMEMO body (marked
# `outside` by omemo.tcl's SynthesisePlain) is the server's word, not the
# sender's: its spans count only when they are a reply's quote -- they
# begin the body and every line in them is a `>` line -- so it can hide the
# quote the reply banner shows and never the sender's own words.
#
# A https://ns.another.im/spans/0 span counts only when it is a hidden link's own
# ` (href)` (content::spans_fallback), and one naming no <body/> never: the
# namespace marks nothing else, and any other span would hide words every
# other client shows. Likewise a jabber:x:oob span counts only when its
# text, trimmed, is one of the message's OOB urls (reply::oob_span, RV26
# L21): the url a sender put in the body for a reader without OOB.
#
# A message naming more than MAX_SPANS spans, over all its <fallback/>s, has
# none of them read, so its body is shown whole: each span costs a walk of
# the body, and one message of a thousand held the client for minutes.
proc reply::fallback_ranges {msgNode body {fors urn:xmpp:reply:0}} {
    variable MAX_SPANS
    set len [string length $body]
    set ranges {}
    set fallbacks [xsearch $msgNode fallback -ns urn:xmpp:fallback:0]
    set named 0
    foreach fb $fallbacks { incr named [expr {max(1, [llength [dict get $fb children]])}] }
    if {$named > $MAX_SPANS} { return {} }
    # The one quote a reply has: another span from 0 is taken as sent.
    set quoted 0
    # What the spans are held against, read once for them all.
    set links -
    set urls -
    set ownQuote 0
    foreach fb $fallbacks {
        if {[xsearch $fb -get @for] ni $fors} continue
        set outside [dict exists $fb outside]
        set spans [expr {[xsearch $fb -get @for] eq "https://ns.another.im/spans/0"}]
        set oob [expr {[xsearch $fb -get @for] eq "jabber:x:oob"}]
        if {$spans && $links eq "-"} { set links [content::link_ends $msgNode] }
        if {$oob && $urls eq "-"} { set urls [reply::oob_urls $msgNode] }
        set bodies [xsearch $fb body]
        if {[llength $bodies] == 0} {
            # Only a childless <fallback/> covers the whole body: one that
            # names a <subject/> alone leaves the body as it is, and a spans
            # fallback naming no <body/> hides nothing.
            if {!$outside && !$spans && ![llength [dict get $fb children]]
                    && (!$oob || [reply::oob_span $urls $body 0 $len])} {
                lappend ranges [list 0 $len]
            }
            continue
        }
        foreach b $bodies {
            set start [xsearch $b -get @start]
            set end   [xsearch $b -get @end]
            if {$start eq ""} { set start 0 }
            if {$end eq ""}   { set end $len }
            if {![::tacky::xmpp::isint $start] || ![::tacky::xmpp::isint $end]
                    || $start < 0 || $end < 0} continue
            if {$spans && ![content::spans_fallback $msgNode $body $start $end $links]} continue
            if {$start == 0 && !$quoted && [xsearch $fb -get @for] eq "urn:xmpp:reply:0"} {
                set quoted 1
                set end [reply::quote_end $body $end]
            }
            if {$end > $len} { set end $len }
            if {$start >= $end} continue
            if {$oob && ![reply::oob_span $urls $body $start $end]} continue
            # The server's word on the quote: the first that names one stands.
            if {$outside} {
                if {$start != 0 || $ownQuote} continue
                set ownQuote 1
                if {![reply::quote_lines [string range $body 0 [expr {$end - 1}]]]} continue
            }
            lappend ranges [list $start $end]
        }
    }
    set merged {}
    foreach r [lsort -integer -index 0 $ranges] {
        lassign $r start end
        if {[llength $merged] && $start <= [lindex $merged end 1]} {
            set last [lindex $merged end]
            lset merged end [list [lindex $last 0] [expr {max($end, [lindex $last 1])}]]
        } else {
            lappend merged $r
        }
    }
    return $merged
}

# Whether the span [start, end) of `body`, trimmed, is one of `urls`
# (oob_urls).
proc reply::oob_span {urls body start end} {
    set text [string trim [string range $body $start [expr {$end - 1}]]]
    expr {$text ne "" && [dict exists $urls $text]}
}

# The urls of the message's XEP-0066 <x xmlns='jabber:x:oob'/>, trimmed, as a
# dict's keys: as many as a share has files (share.tcl FILES_MAX).
proc reply::oob_urls {msgNode} {
    set out [dict create]
    foreach url [lrange [xsearch $msgNode x -ns jabber:x:oob url -gather body] 0 63] {
        dict set out [string trim $url] 1
    }
    return $out
}

# Where a reply's quote ends in `body`, given the `end` its fallback names.
# XEP-0428 counts code points, and every room client but one does, so
# `end` stands when it closes a line of the body (the quote is whole
# lines, each client's ending in a newline). When it does not, it is read
# as UTF-16 code units (Kaidan's QString length, and QXmpp's) and then as
# UTF-8 bytes, and the first reading that closes a line is taken: counted
# in code points, a quote with emoji in it reached into the reply's own
# words, or past them all, and a reply whose text the span covered was
# dropped as having nothing to show. With no reading closing a line, `end`
# stands as sent.
proc reply::quote_end {body end} {
    set len [string length $body]
    if {$end > 0 && $end < $len && [string index $body [expr {$end - 1}]] eq "\n"} {
        return $end
    }
    # Counted otherwise only where the count differs: a body with nothing
    # past the BMP, or of ASCII alone, is walked for neither.
    set units {}
    if {[regexp {[\U00010000-\U0010FFFF]} $body]} { lappend units utf16 }
    if {![string is ascii $body]} { lappend units utf8 }
    foreach unit $units {
        set n 0
        set i 0
        foreach ch [split $body ""] {
            if {$n >= $end} break
            set c [scan $ch %c]
            if {$unit eq "utf16"} {
                incr n [expr {$c > 0xFFFF ? 2 : 1}]
            } else {
                incr n [expr {$c < 0x80 ? 1 : $c < 0x800 ? 2 : $c < 0x10000 ? 3 : 4}]
            }
            incr i
        }
        if {$n == $end && $i > 0 && $i < $len
                && [string index $body [expr {$i - 1}]] eq "\n"} {
            return $i
        }
    }
    return $end
}

# Whether `text` is nothing but quote lines: each non-empty line begins
# with `>`, and there is at least one.
proc reply::quote_lines {text} {
    set any 0
    foreach line [split [string trimright $text "\n"] \n] {
        if {$line eq ""} continue
        if {[string index $line 0] ne ">"} { return 0 }
        set any 1
    }
    return $any
}

# How much of `body` is a quote of `target` (the replied-to message's
# text) at its start, in code points: the `>` lines it opens with and the
# one blank line after them, when what they quote, one `>` level and its
# space taken off each line and whitespace collapsed, is where `target`
# begins. A sender may have cut the quote short ("..." or "…" at its end)
# and may have quoted the target's own quote too (nested `>` lines, tried
# without them as well). 0 when the body opens with no such quote, when
# the quote is of anything else (the sender's own words), when there is
# no target text to hold it against, or when nothing would be left. This
# is the quote a sender left unmarked, or put in a second time after the
# one it marked: the reply's banner already shows it.
proc reply::echo_len {body target} {
    if {![regexp {^(?:>[^\n]*(?:\n|$))+\n?} $body lead]} { return 0 }
    if {[string trim [string range $body [string length $lead] end]] eq ""} { return 0 }
    set t [reply::Squash $target]
    if {$t eq ""} { return 0 }
    set all {}
    set outer {}
    foreach line [split [string trimright $lead \n] \n] {
        regsub {^> ?} $line {} line
        lappend all $line
        if {[string index $line 0] ne ">"} { lappend outer $line }
    }
    foreach lines [list $all $outer] {
        set q [reply::Squash [join $lines \n]]
        regsub {\s*(?:…|\.\.\.)$} $q {} q
        if {$q ne "" && [string equal -length [string length $q] $q $t]} {
            return [string length $lead]
        }
    }
    return 0
}

# Text with every run of whitespace one space, trimmed.
proc reply::Squash {text} {
    string trim [regsub -all {\s+} $text " "]
}

# Where an offset into a body with `ranges` (fallback_ranges) stripped
# lies in the body as sent: map_offset turned back.
proc reply::unmap_offset {ranges offset} {
    foreach r $ranges {
        lassign $r start end
        if {$offset < $start} break
        incr offset [expr {$end - $start}]
    }
    return $offset
}

# `ranges` with the span [start, end) of the body as sent added, sorted and
# merged as fallback_ranges gives them.
proc reply::add_range {ranges start end} {
    set merged {}
    foreach r [lsort -integer -index 0 [linsert $ranges end [list $start $end]]] {
        lassign $r s e
        if {[llength $merged] && $s <= [lindex $merged end 1]} {
            set last [lindex $merged end]
            lset merged end [list [lindex $last 0] [expr {max($e, [lindex $last 1])}]]
        } else {
            lappend merged $r
        }
    }
    return $merged
}

# Drop the fallback span(s) from a body (fallback_ranges). The spans are
# disjoint and removed right-to-left, so each removal leaves the offsets of
# those before it valid.
# Whether a fallback for one of `fors` names a span of its own (a <body/>
# with a start or an end), as against declaring the whole body the fallback
# by naming none. A named span that covers everything is the sender's
# count gone wrong; a span-less fallback is the sender's word that there
# is nothing but the quote.
proc reply::fallback_explicit {msgNode {fors urn:xmpp:reply:0}} {
    foreach fb [xsearch $msgNode fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ni $fors} continue
        foreach b [xsearch $fb body] {
            if {[xsearch $b -get @start] ne "" || [xsearch $b -get @end] ne ""} { return 1 }
        }
    }
    return 0
}

proc reply::strip_fallback {msgNode body {fors urn:xmpp:reply:0}} {
    reply::strip_ranges $body [reply::fallback_ranges $msgNode $body $fors]
}

proc reply::strip_ranges {body ranges} {
    foreach r [lreverse $ranges] {
        lassign $r start end
        set body [string replace $body $start [expr {$end - 1}]]
    }
    return $body
}

# Where an offset into the original body lands once `ranges` are stripped
# (the ranges from fallback_ranges), or -1 when it falls inside one of them:
# a XEP-0372 reference indexes the body as sent, fallback and all.
proc reply::map_offset {ranges offset} {
    set shift 0
    foreach r $ranges {
        lassign $r start end
        if {$offset < $start} break
        if {$offset < $end} { return -1 }
        incr shift [expr {$end - $start}]
    }
    return [expr {$offset - $shift}]
}

# Build the "> "-prefixed quote of the replied-to body for the outgoing wire
# message. Returns {prefix len}: len is the prefix codepoint length, which is
# the end offset of the XEP-0428 fallback span.
proc reply::quote {quoteBody} {
    set prefix ""
    foreach line [split $quoteBody \n] {
        append prefix "> $line\n"
    }
    return [list $prefix [string length $prefix]]
}

# Reply id another client resolves against, by chat kind: a room's
# groupchat uses the stanza-id (server_id) the room stamped whenever the
# message has one: the other members resolve it first. A message the room
# gave no stanza-id has none to give, and XEP-0461 §3 then names it by the
# id its sender gave it, the origin-id (as Conversations does), decided per
# message whatever the room advertises (since 1.2.24: Prosody 13 lists
# urn:xmpp:sid:0 in a room's disco#info with archiving off but stamps
# nothing). The fallback needs to know no stanza-id is still to come:
# $settled 1 says the row is filed for good (one we received, or our own
# send the server took: server_status ""), or $roomStamps 0 says the room
# vouches for no stanza-id at all (no urn:xmpp:sid:0 or urn:xmpp:mam:2 in
# its disco#info; since 1.2.23). Otherwise (our own send the server has
# not taken yet, while the room stamps or its disco#info is not in) the
# answer is "": the room's echo may still bring the stanza-id, and nothing
# waits for it. 1:1 and a MUC PM use the origin-id, since the peer never
# sees our archive's id, falling through to the next id when one is
# absent.
proc reply::pick_id {isMuc serverId originId ownId {roomStamps 1} {settled 0}} {
    if {$isMuc && ($serverId ne "" || ($roomStamps ne "0" && !$settled))} {
        return $serverId
    }
    set ids [list $originId $ownId]
    if {!$isMuc} { lappend ids $serverId }
    foreach c $ids {
        if {$c ne ""} { return $c }
    }
    return ""
}
