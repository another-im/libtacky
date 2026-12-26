# The words of a message: what a body may hold, the links in it, where a
# search matched, and what is cut off its end.

# $text without the characters XML 1.0 has no place for (production [2]:
# C0 controls other than tab, LF and CR, lone surrogates, U+FFFE and U+FFFF),
# for a body the user typed or pasted. tacky-core refuses a tree holding one
# (view.rs check_text), so a send with an ESC in it would be refused
# whole (or, parked for OMEMO, at every retry); dropped here, the rest of what was
# typed goes out, and the row keeps what was sent.
proc XmlText {text} {
    regsub -all {[\x00-\x08\x0B\x0C\x0E-\x1F\uD800-\uDFFF\uFFFE\uFFFF]} $text {}
}

# OTR's whitespace tag (OTR v3, "Tagged plaintext messages": 16 bytes of
# spaces and tabs, then an 8-byte tag per version offered) ending a body,
# cut off: the protocol says it is stripped before the message is shown,
# and the row would keep it. Only a tag at the end (what
# the clients that send one do) is cut, so no offset into the body moves.
proc StripOtrTag {body} {
    set base " \t  \t\t\t\t \t \t \t  "
    set at [string last $base $body]
    if {$at < 0} { return $body }
    set rest [string range $body [expr {$at + 16}] end]
    if {[string length $rest] % 8} { return $body }
    for {set i 0} {$i < [string length $rest]} {incr i 8} {
        if {[string range $rest $i [expr {$i + 7}]] ni
                [list " \t \t  \t " "  \t\t  \t " "  \t\t  \t\t"]} { return $body }
    }
    string range $body 0 [expr {$at - 1}]
}

# The http(s), mailto: and geo: URLs a body names, in order, trailing
# punctuation dropped. The rule the `link` kind and a browser's Links tab
# share.
proc body_links {body} {
    # Kept in a dict for the dedup, in the order first seen: a list's `ni`
    # looked at every link found before each one.
    set out [dict create]
    foreach url [regexp -all -inline {(?:https?://|mailto:|geo:)[^\s<>"']+} $body] {
        regexp {^(?:https?://|mailto:|geo:)} $url scheme
        set url [TrimLinkTail $url]
        # A scheme with nothing after it (the trim may have taken its colon).
        if {[string length $url] <= [string length $scheme]} continue
        dict set out $url 1
    }
    return [dict keys $out]
}

# Punctuation that ends the sentence rather than the link, and a closing
# bracket the link never opened: "(see https://example.com/a)" leaves the
# paren out, "https://example.com/a_(b)" keeps it.
# One walk back from the end, the brackets counted once and a closing one
# taken off the count as it goes, then one cut: a range and two splits of
# the whole URL per character trimmed made a long run of punctuation
# quadratic.
proc TrimLinkTail {url} {
    set pairs [dict create ) ( \] \[ \} \{]
    set end [expr {[string length $url] - 1}]
    set counted 0
    while {$end >= 0} {
        set ch [string index $url $end]
        if {$ch in {. , ; : ! ?}} {
            incr end -1
            continue
        }
        if {[dict exists $pairs $ch]} {
            if {!$counted} {
                foreach c {( ) [ ] \{ \}} { set n($c) 0 }
                foreach c [regexp -all -inline {[][(){}]} [string range $url 0 $end]] {
                    incr n($c)
                }
                set counted 1
            }
            if {$n($ch) > $n([dict get $pairs $ch])} {
                incr n($ch) -1
                incr end -1
                continue
            }
        }
        break
    }
    return [string range $url 0 $end]
}

# Character ranges where $query matched $text, as a flat {offset length ...}
# list, offsets in characters (code points) into the string they index.
# Mirrors the store's match: each query word against the start of a body word,
# folded as unicode61 folds. Diacritics are the one thing it can't follow, so
# a hit found only through those is marked nowhere rather than wrongly.
proc search_match_ranges {text query} {
    if {$text eq ""} { return {} }
    set haystack [string tolower $text]
    set ranges {}
    foreach word [search_query_words $query] {
        set needle [string tolower $word]
        set len [string length $needle]
        set pos 0
        while {[set at [string first $needle $haystack $pos]] >= 0} {
            set before [string index $haystack [expr {$at - 1}]]
            if {$at == 0 || ![string is alnum -strict $before]} {
                lappend ranges [list $at $len]
            }
            set pos [expr {$at + 1}]
        }
    }
    # Repeated or prefix-overlapping query words can land on one spot.
    return [concat {*}[lsort -integer -index 0 [lsort -unique $ranges]]]
}
