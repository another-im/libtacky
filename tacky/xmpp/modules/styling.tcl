# XEP-0393 Message Styling: the parser, once, for every client.
#
# Public procs:
#   styling::parse body ?depth?   -> list of blocks (below)
#   styling::wants body           -> 1 iff the body has a character that can
#                                    be a styling directive: * _ ~ ` >
#   styling::unstyled_hint rawXml -> 1 iff the stored stanza carries the
#                                    <unstyled xmlns='urn:xmpp:styling:0'/>
#                                    hint that turns styling off (XEP §7)
#   styling::row_blocks text rawXml ?unstyled? -> the `styled` value for a
#                                    row, or "" when the row gets no key
#   styling::marked_blocks text rawXml unstyled marks
#                                 -> row_blocks with XEP-0394 marks over it
#                                    (content::parse_markup, since 1.1.5)
#   styling::flatten body         -> {text T entities {ENTITY ...}}: the body
#                                    with its directives taken out and the
#                                    styles as entities over T (since 1.1.5,
#                                    for a gateway: a network's entities)
#   styling::is_me body           -> 1 iff the body is a XEP-0245 /me action
#   styling::me_text body name    -> the action as one line for a preview:
#                                    "* <name> <rest>"
#
# The row contract (messagestore.tcl RowToDict adds it; both clients render
# from it, neither parses the body itself): a message row gains `styled` when
# the text it shows has at least one of * _ ~ ` > and the message did not
# carry the unstyled hint. Otherwise the key is absent and the client draws
# the plain body. `styled` is a list of blocks, in order:
#
#   {kind plain runs {RUN ...}}          one line of text (XEP §6.1.1)
#   {kind quote depth D blocks {BLOCK ...}}
#                                        a quotation (§6.1.3): the lines'
#                                        leading ">" and the one whitespace
#                                        after it are removed and the rest is
#                                        parsed again, so quotes nest; depth is
#                                        1 for an outermost quote, 2 inside it.
#                                        The markers are not in the tree: the
#                                        client draws the indent and the rule
#                                        the XEP recommends instead of them.
#   {kind pre text T lang L fence 1}     a preformatted block (§6.1.2): the
#                                        lines between the fences joined with
#                                        \n, the fences themselves not in
#                                        `text`; `lang` is what followed the
#                                        opening ``` (trimmed, "" for none).
#                                        A block nobody closed runs to the end
#                                        of its parent. `fence` is always 1 and
#                                        says the frame is the client's to draw.
#
#   RUN = {text T styles {STYLE ...} marker 0|1}
#     styles   the spans over this text, outermost first, from
#              bold (*), italic (_), strike (~), mono (`); nested spans
#              accumulate, a mono span carries no other style inside it and
#              its contents are not parsed (§6.2.5).
#     marker   1 for a directive character, which is its own run carrying the
#              styles of the span it opens or closes, so a client can dim it.
#              The XEP recommends directives stay visible (§8); the clients
#              dim them, never hide them.
#     Plain text between spans is a run with styles {}. An empty line is a
#     plain block with runs {}.
#
# The span rules are §6.2's, read as the XEP's author's parser (mellium.im
# styling) reads them where the text leaves room: a directive opens only at
# the start of the line or of the span it is inside (that is, right after
# the opening directive), or after a whitespace character; it must not be
# followed by whitespace or by itself (so ** *** **** style nothing); a
# span closes at the first later same directive not preceded by whitespace
# with some text between the two; a span never crosses a line; a directive
# that opens nothing and closes nothing is text. Whitespace is Tcl's
# `string is space`, Unicode White_Space.
#
# The unstyled hint has no column of its own. It lives in `raw_xml`, which
# holds the stanza for every row that has one (incoming, MAM, carbons, a
# correction's <replace/> stanza, an OMEMO message's readable record), so a
# stored row honours it as a live one does. A row with no raw_xml (a pending
# send of ours) is never one a peer marked unstyled.

namespace eval styling {
    namespace export parse wants unstyled_hint row_blocks is_me me_text
    variable NS urn:xmpp:styling:0
    variable Directives {* bold _ italic ~ strike ` mono}
    # A body longer than this gets no `styled` key at all: the parser is
    # linear now, but a row is parsed on every read, and no message a person
    # writes is this long (review 2026-09-24, finding 2).
    variable MaxBody 16384
    # Quotation nesting beyond this is text: each level re-parses the rest,
    # so ">" repeated N times would otherwise cost N passes over the body.
    variable MaxQuoteDepth 8
    # text -> its blocks, of the last KEPT texts read: a message coming in
    # is made a row some five times (told, listed, counted), and a chat
    # shown again shows the same ones.
    variable KEPT 64
    variable Read [dict create]
}

# The whole body as blocks. `depth` is the quotation depth the text is at,
# 0 for a body.
proc styling::parse {body {depth 0}} {
    variable MaxQuoteDepth
    # `split "" \n` is no lines at all; an empty body (or an empty quoted
    # line) is one empty line.
    set lines [if {$body eq ""} {list ""} else {split $body \n}]
    set n [llength $lines]
    set blocks {}
    set i 0
    while {$i < $n} {
        set line [lindex $lines $i]
        if {[string range $line 0 2] eq "```"} {
            set lang [string trim [string range $line 3 end]]
            set close -1
            for {set k [expr {$i + 1}]} {$k < $n} {incr k} {
                if {[string trimright [lindex $lines $k] \r] eq "```"} {
                    set close $k
                    break
                }
            }
            if {$close < 0} {
                set inner [lrange $lines [expr {$i + 1}] end]
                set i $n
            } else {
                set inner [lrange $lines [expr {$i + 1}] [expr {$close - 1}]]
                set i [expr {$close + 1}]
            }
            lappend blocks [dict create kind pre text [join $inner \n] lang $lang fence 1]
            continue
        }
        if {[string index $line 0] eq ">" && $depth < $MaxQuoteDepth} {
            set quoted {}
            while {$i < $n && [string index [lindex $lines $i] 0] eq ">"} {
                set rest [string range [lindex $lines $i] 1 end]
                if {[string is space -strict [string index $rest 0]]} {
                    set rest [string range $rest 1 end]
                }
                lappend quoted $rest
                incr i
            }
            lappend blocks [dict create kind quote depth [expr {$depth + 1}] \
                blocks [parse [join $quoted \n] [expr {$depth + 1}]]]
            continue
        }
        lappend blocks [dict create kind plain runs [Spans $line {}]]
        incr i
    }
    return $blocks
}

# One line (or the inside of a span) as runs; `styles` are the spans already
# over it. Index 0 of `text` is the start of the block or the character right
# after the opening directive of the enclosing span, which are the two places
# besides "after whitespace" where a directive may open.
proc styling::Spans {text styles} {
    variable Directives
    set len [string length $text]
    set runs {}
    set plainFrom 0
    # One pass collects, per directive, the positions that can close a span
    # (the character is not preceded by whitespace); Closer then walks each
    # list with a cursor that only moves forward, so the whole line costs
    # O(n) rather than a rescan to the end per directive character.
    array set closers {}
    array set cursor {}
    set prevSpace 1
    for {set j 0} {$j < $len} {incr j} {
        set ch [string index $text $j]
        if {$j > 0 && !$prevSpace && [dict exists $Directives $ch]} {
            lappend closers($ch) $j
        }
        set prevSpace [string is space -strict $ch]
    }
    foreach ch [array names closers] { set cursor($ch) 0 }
    set i 0
    while {$i < $len} {
        set ch [string index $text $i]
        if {![dict exists $Directives $ch]} { incr i; continue }
        set close [Closer $text $i $ch closers cursor]
        if {$close < 0} { incr i; continue }
        set style [dict get $Directives $ch]
        set inner [list {*}$styles $style]
        if {$i > $plainFrom} {
            lappend runs [Run [string range $text $plainFrom [expr {$i - 1}]] $styles 0]
        }
        lappend runs [Run $ch $inner 1]
        set body [string range $text [expr {$i + 1}] [expr {$close - 1}]]
        if {$style eq "mono"} {
            lappend runs [Run $body $inner 0]
        } else {
            lappend runs {*}[Spans $body $inner]
        }
        lappend runs [Run $ch $inner 1]
        set i [expr {$close + 1}]
        set plainFrom $i
    }
    if {$plainFrom < $len} {
        lappend runs [Run [string range $text $plainFrom end] $styles 0]
    }
    return $runs
}

# The index of the directive closing the span `ch` would open at `i`, or -1
# when `ch` there opens nothing: not at the start or after whitespace,
# followed by whitespace or by itself, or with no later `ch` that is
# preceded by something other than whitespace with text in between.
#
# `closersVar` holds, per directive, the ascending positions that can close
# a span (collected once by Spans); `cursorVar` the index of the first one
# not yet passed. `i` only grows within one Spans call, so a position once
# passed is never wanted again and the cursor never moves back.
proc styling::Closer {text i ch closersVar cursorVar} {
    upvar 1 $closersVar closers $cursorVar cursor
    if {$i > 0 && ![string is space -strict [string index $text [expr {$i - 1}]]]} {
        return -1
    }
    set next [string index $text [expr {$i + 1}]]
    if {$next eq "" || $next eq $ch || [string is space -strict $next]} {
        return -1
    }
    if {![info exists closers($ch)]} { return -1 }
    set positions $closers($ch)
    set n [llength $positions]
    set k $cursor($ch)
    set min [expr {$i + 2}]
    while {$k < $n && [lindex $positions $k] < $min} { incr k }
    set cursor($ch) $k
    if {$k >= $n} { return -1 }
    return [lindex $positions $k]
}

proc styling::Run {text styles marker} {
    dict create text $text styles $styles marker $marker
}

# Cheap gate before parsing: a body with none of the five characters cannot
# style anything and gets no `styled` key at all.
proc styling::wants {body} {
    regexp {[*_~`>]} $body
}

# XEP-0393 §7: <unstyled xmlns='urn:xmpp:styling:0'/> anywhere in the stanza.
# A substring test first, so the rows that matter pay for the pattern.
proc styling::unstyled_hint {rawXml} {
    variable NS
    if {[string first $NS $rawXml] < 0} { return 0 }
    set re {<(?:[^<>\s/]+:)?unstyled\s[^<>]*xmlns(?::[^=\s]+)?=["']NS["']}
    regexp -- [string map [list NS $NS] $re] $rawXml
}

# What a row's `styled` should be: the blocks, or "" for no key.
proc styling::row_blocks {text rawXml {unstyled 0}} {
    variable MaxBody
    if {$text eq "" || [string length $text] > $MaxBody || ![wants $text]} { return "" }
    if {$unstyled || [unstyled_hint $rawXml]} { return "" }
    variable Read
    variable KEPT
    if {[dict exists $Read $text]} { return [dict get $Read $text] }
    if {[dict size $Read] >= $KEPT} { dict unset Read [lindex [dict keys $Read] 0] }
    set blocks [parse $text]
    dict set Read $text $blocks
    return $blocks
}

# The RUNS of a line, which begins at AT of the text and is LEN long, with the
# styles of the inline MARKS over them; neighbours that come to look alike are
# one run. The styles change only where a mark begins or ends, so the line is
# cut there and nothing is asked of each character.
proc styling::MarkRuns {runs at len marks} {
    set here {}
    set cuts [list 0 $len]
    foreach m $marks {
        set b [expr {max(0, [dict get $m begin] - $at)}]
        set e [expr {min($len, [dict get $m end] - $at)}]
        if {$b >= $e} continue
        lappend here [list $b $e [dict get $m styles]]
        lappend cuts $b $e
    }
    set cuts [lsort -integer -unique $cuts]
    # What the marks add from each cut to the next, in their order.
    set adds {}
    foreach c [lrange $cuts 0 end-1] {
        set add {}
        foreach m $here {
            lassign $m b e styles
            if {$c < $b || $c >= $e} continue
            foreach s $styles { if {$s ni $add} { lappend add $s } }
        }
        lappend adds $add
    }
    set new {}
    set text ""
    set last {}
    set i 0
    set p 0
    foreach r $runs {
        set t [dict get $r text]
        set n [string length $t]
        set from 0
        while {$from < $n} {
            while {[lindex $cuts $i+1] <= $p && $i < [llength $adds] - 1} { incr i }
            set to $n
            if {$i < [llength $adds] - 1} { set to [expr {min($n, $from + [lindex $cuts $i+1] - $p)}] }
            set styles [dict get $r styles]
            foreach s [lindex $adds $i] { if {$s ni $styles} { lappend styles $s } }
            set look [list $styles [dict get $r marker]]
            if {$text ne "" && $look ne $last} {
                lappend new [Run $text {*}$last]
                set text ""
            }
            append text [string range $t $from [expr {$to - 1}]]
            set last $look
            incr p [expr {$to - $from}]
            set from $to
        }
    }
    if {$text ne ""} { lappend new [Run $text {*}$last] }
    return $new
}

# XEP-0394 Message Markup read into the same tree (since 1.1.5; the desktop
# sends it, from Ctrl+B and Ctrl+I, and renders both): `marks` are
# content::parse_markup's, offsets in code points of `text`. Inline marks
# {kind markup begin end styles} add their styles (bold, italic, strike,
# mono) to the characters they cover; the 0393 parse is kept and the marks
# go over it where every block of it is a line of its own (plain), else the
# 0393 tree stands alone. With no 0393 directive, a line wholly inside a
# {kind bcode} mark is a preformatted block and one inside {kind bquote} a
# quotation. "" when there is nothing to draw, as row_blocks.
proc styling::marked_blocks {text rawXml unstyled marks} {
    variable MaxBody
    if {![llength $marks]} { return [row_blocks $text $rawXml $unstyled] }
    if {$text eq "" || [string length $text] > $MaxBody} { return "" }
    if {$unstyled || [unstyled_hint $rawXml]} { set base "" } else { set base [row_blocks $text $rawXml 0] }
    set lines [split $text \n]
    if {$base eq ""} {
        set base [lmap l $lines { dict create kind plain runs [expr {$l eq "" ? {} : [list [Run $l {} 0]]}] }]
        set from0393 0
    } else {
        set from0393 1
    }
    foreach b $base { if {[dict get $b kind] ne "plain"} { return $base } }
    # Inline marks, line by line.
    set inline [lmap m $marks { if {[dict get $m kind] ne "markup"} continue; set m }]
    set out {}
    set at 0
    foreach block $base line $lines {
        set runs [dict get $block runs]
        if {[llength $inline] && [llength $runs]} {
            set runs [MarkRuns $runs $at [string length $line] $inline]
        }
        lappend out [dict create kind plain runs $runs]
        incr at [expr {[string length $line] + 1}]
    }
    if {$from0393} { return $out }
    # Blocks, with no 0393 directive in the way: whole lines in a bcode or
    # a bquote mark.
    set blocks {}
    set at 0
    set i 0
    set n [llength $lines]
    while {$i < $n} {
        set line [lindex $lines $i]
        set kind ""
        foreach m $marks {
            if {[dict get $m kind] in {bcode bquote} && $at >= [dict get $m begin]
                    && $at + [string length $line] <= [dict get $m end]} {
                set kind [dict get $m kind]
                set mark $m
                break
            }
        }
        if {$kind eq ""} {
            lappend blocks [lindex $out $i]
            incr at [expr {[string length $line] + 1}]
            incr i
            continue
        }
        set grouped {}
        while {$i < $n && $at + [string length [lindex $lines $i]] <= [dict get $mark end]} {
            lappend grouped $i
            incr at [expr {[string length [lindex $lines $i]] + 1}]
            incr i
        }
        if {$kind eq "bcode"} {
            lappend blocks [dict create kind pre text [join [lmap g $grouped { lindex $lines $g }] \n] \
                lang "" fence 1]
        } else {
            lappend blocks [dict create kind quote depth 1 blocks [lmap g $grouped { lindex $out $g }]]
        }
    }
    return $blocks
}

# A body as a gateway sends it to a network that styles by entities
# (content-spec.md §7.3): the text with every
# directive character, every pre block's fences and every quote's ">" taken
# out, and ENTITY = {type T offset O length L ?language G?} over that text,
# offsets and lengths in code points (the gateway counts them again in
# UTF-16): bold, italic, strikethrough and code from the spans (adjacent
# runs of one style one entity), pre (with its language, "" for none) and
# blockquote for blocks. A body with nothing to style is itself with none.
proc styling::flatten {body} {
    set text ""
    set ents {}
    if {[wants $body]} {
        FlattenBlocks [parse $body] text ents
    } else {
        set text $body
    }
    # Adjacent pieces of one inline style are one entity.
    set merged {}
    foreach e [lsort -integer -index 3 [lsort -index 1 $ents]] {
        set prev [lsearch -exact -index 1 [lreverse $merged] [dict get $e type]]
        if {$prev >= 0 && [dict get $e type] in {bold italic strikethrough code}} {
            set i [expr {[llength $merged] - 1 - $prev}]
            set p [lindex $merged $i]
            if {[dict get $p offset] + [dict get $p length] == [dict get $e offset]} {
                dict incr p length [dict get $e length]
                lset merged $i $p
                continue
            }
        }
        lappend merged $e
    }
    dict create text $text entities [lsort -integer -index 3 $merged]
}

proc styling::FlattenBlocks {blocks textVar entsVar} {
    upvar $textVar text $entsVar ents
    set first 1
    foreach b $blocks {
        if {!$first} { append text \n }
        set first 0
        switch -- [dict get $b kind] {
            plain {
                foreach r [dict get $b runs] {
                    if {[dict get $r marker]} continue
                    set start [string length $text]
                    append text [dict get $r text]
                    set n [string length [dict get $r text]]
                    if {$n == 0} continue
                    foreach s [dict get $r styles] {
                        set t [dict get {bold bold italic italic strike strikethrough mono code} $s]
                        lappend ents [dict create type $t offset $start length $n]
                    }
                }
            }
            pre {
                set start [string length $text]
                append text [dict get $b text]
                set n [expr {[string length $text] - $start}]
                if {$n > 0} {
                    lappend ents [dict create type pre offset $start length $n language [dict get $b lang]]
                }
            }
            quote {
                set start [string length $text]
                FlattenBlocks [dict get $b blocks] text ents
                set n [expr {[string length $text] - $start}]
                if {$n > 0} { lappend ents [dict create type blockquote offset $start length $n] }
            }
        }
    }
}

# XEP-0245 The /me Command: a body whose first characters are "/me " -- the
# space included, so "/me" alone, "/me" then a newline, and "/meh" are plain
# text -- is a third-person action, shown with the sender's name in the place
# of "/me". Only the start of the body counts (the command is the first
# line's), in a 1:1 chat, a room PM and a groupchat alike; a correction is
# judged by its new body like any other. The row says so as `me`
# (messagestore RowToDict), and its `styled` is then the text after "/me ".
proc styling::is_me {body} {
    string equal -length 4 "/me " $body
}

# The action as a notification or a chat list's last line reads it, the name
# standing where the command was: "/me waves" from Alice is "* Alice waves".
proc styling::me_text {body name} {
    return "* $name [string range $body 4 end]"
}
