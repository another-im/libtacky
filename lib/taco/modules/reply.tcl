# XEP-0461 Message Replies + XEP-0428 Fallback Indication
#
# Public procs:
#   reply::parse msgNode          -> {id to}  ('' '' when not a reply)
#   reply::strip_fallback node b  -> body with the quoted-reply span(s) dropped
#   reply::fallback_ranges node b -> those spans, merged, as {start end} pairs
#   reply::map_offset ranges n    -> an offset into the body after stripping
#   reply::quote quoteBody        -> {prefix len}  outgoing "> " quote + its
#                                     codepoint length (the XEP-0428 fallback end)
#   reply::pick_id isMuc serverId originId ownId -> the id a peer resolves against
#
# quote and strip_fallback are inverses: quote prepends the fallback span,
# strip_fallback removes it.

namespace eval reply {
    namespace export parse strip_fallback fallback_ranges strip_ranges map_offset quote pick_id quote_lines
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
# end-exclusive) clamped to the body. A <fallback/> naming no <body/> at all
# says the whole body is fallback (XEP-0428 §4); a <body/> with no start or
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
proc reply::fallback_ranges {msgNode body {fors urn:xmpp:reply:0}} {
    set len [string length $body]
    set ranges {}
    foreach fb [xsearch $msgNode fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ni $fors} continue
        set outside [dict exists $fb outside]
        set bodies [xsearch $fb body]
        if {[llength $bodies] == 0} {
            if {!$outside} { lappend ranges [list 0 $len] }
            continue
        }
        foreach b $bodies {
            set start [xsearch $b -get @start]
            set end   [xsearch $b -get @end]
            if {$start eq ""} { set start 0 }
            if {$end eq ""}   { set end $len }
            if {![string is entier -strict $start] || ![string is entier -strict $end]
                    || $start < 0 || $end < 0} continue
            if {$end > $len} { set end $len }
            if {$start >= $end} continue
            if {$outside && ($start != 0 || ![reply::quote_lines [string range $body 0 [expr {$end - 1}]]])} continue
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

# Drop the fallback span(s) from a body (fallback_ranges). The spans are
# disjoint and removed right-to-left, so each removal leaves the offsets of
# those before it valid.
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
# groupchat uses the stanza-id (server_id) the room stamped; 1:1 and a MUC
# PM use the origin-id, since the peer never sees our archive's id. Falls through to the next id when one is absent (our own pending
# send has no server_id yet).
proc reply::pick_id {isMuc serverId originId ownId} {
    if {$isMuc} {
        set candidates [list $serverId $originId $ownId]
    } else {
        set candidates [list $originId $ownId $serverId]
    }
    foreach c $candidates {
        if {$c ne ""} { return $c }
    }
    return ""
}
