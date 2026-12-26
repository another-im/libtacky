# XEP-0444 Message Reactions: what a reaction may be.

# Whether a string is one emoji, as a XEP-0444 <reaction/> must be: one
# grapheme of pictographs, at most 16 code points and 64 bytes. A sequence
# counts as one when its parts are joined by ZWJ (U+200D) or are modifiers
# of the one before -- the variation selectors, the skin tones, the keycap
# mark, the tag characters of a subdivision flag -- and two regional
# indicators are one flag. Letters, digits, punctuation, spaces and control
# characters are not emoji, save a keycap's base (0-9 # *) before its mark
# and the five emoji Unicode files under punctuation or letters (‼ ⁉ ℹ 〰 〽).
# Nor is a code point Tcl's Unicode tables call no graphic character: an
# unassigned one, a private-use one (whose picture is the sender's font's
# guess), a lone surrogate (which no UTF-8 encodes).
proc reaction_is_one_emoji {e} {
    set n [string length $e]
    if {$n == 0 || $n > 16 || [catch {encoding convertto utf-8 $e} bytes]
            || [string length $bytes] > 64} { return 0 }
    set clusters 0
    set joined 0
    set ri 0
    set keycapBase 0
    set keycap 0
    foreach ch [split $e ""] {
        scan $ch %c cp
        if {$cp == 0x200D} {
            if {$clusters == 0 || $joined} { return 0 }
            set joined 1
            continue
        }
        if {$cp == 0xFE0E || $cp == 0xFE0F || ($cp >= 0x1F3FB && $cp <= 0x1F3FF)
                || ($cp >= 0xE0020 && $cp <= 0xE007F) || $cp == 0x20E3} {
            if {$clusters == 0} { return 0 }
            if {$cp == 0x20E3} { set keycap 1 }
            continue
        }
        if {$cp >= 0x1F1E6 && $cp <= 0x1F1FF} {
            # The second of a pair completes a flag; any other starts one.
            if {$ri % 2 == 1 && !$joined} { incr ri; continue }
            incr ri
        } elseif {$ch in {0 1 2 3 4 5 6 7 8 9 # *}} {
            set keycapBase 1
        } elseif {$cp == 0x203C || $cp == 0x2049 || $cp == 0x2139
                  || $cp == 0x3030 || $cp == 0x303D} {
            # Emoji=Yes (emoji-data.txt), though Po, Ll or Pd.
        } elseif {$cp < 0xA9 || [string is space $ch] || [string is control $ch]
                  || [string is alnum $ch] || [string is punct $ch]
                  || ![string is graph $ch]} {
            return 0
        }
        if {$joined} {
            set joined 0
            continue
        }
        incr clusters
        if {$clusters > 1} { return 0 }
    }
    if {$joined} { return 0 }
    # A digit, # or * alone is text; with the keycap mark it is an emoji.
    if {$keycapBase && !$keycap} { return 0 }
    return [expr {$clusters == 1}]
}
