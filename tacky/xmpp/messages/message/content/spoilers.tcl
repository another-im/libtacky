# XEP-0382 Spoiler messages: read, asked for by a host, and written.

# XEP-0382 spoiler messages (urn:xmpp:spoiler:0), whole messages only: the
# <spoiler/> a message carries, its text the hint shown in place of the
# hidden words. Content, so under OMEMO 2 it rides inside the envelope
# with the body; 0.3 has no envelope, and its readers find it beside the
# ciphertext (outside.tcl LEGACY_OUTSIDE), hint and all: no client we know
# sends one there (Conversations, Dino and Gajim list no XEP-0382), and the
# reactions and the pointers a 0.3 chat shows the server already stand there.
# A hint is at most 256 characters, cut at the bound.
proc SpoilerHint {hint} {
    string range [string trim [XmlText $hint]] 0 255
}

proc SpoilerNode {hint} {
    if {$hint eq ""} { return [j spoiler -ns urn:xmpp:spoiler:0] }
    j spoiler -ns urn:xmpp:spoiler:0 -body $hint
}

# {flag hint} of a message: {0 ""} without a <spoiler/> as a direct child,
# else {1 H}, H the first one's text with a hint (several may differ by
# xml:lang), "" for none.
proc ParseSpoiler {msgNode} {
    set found 0
    set hint ""
    foreach c [dict getdef $msgNode children {}] {
        if {[dict get $c tag] ne "spoiler" || [dict get $c ns] ne "urn:xmpp:spoiler:0"} continue
        set found 1
        set h [SpoilerHint [dict getdef $c body ""]]
        if {$h ne ""} { set hint $h; break }
    }
    list $found $hint
}

# $more with a stored row's XEP-0382 spoiler added (compose wire's
# `spoiler`), as it is for a row that is none.
proc SpoilerMore {row {more {}}} {
    if {$row ne "" && [string is true -strict [dict getdef $row spoiler 0]]
            && [dict getdef $row spoiler 0]} {
        dict set more spoiler [dict getdef $row spoiler_hint ""]
    }
    return $more
}

# A received message's XEP-0382 spoiler as the row's columns: {spoiler 0|1
# spoiler_hint H}.
proc SpoilerColumns {msgNode} {
    lassign [ParseSpoiler $msgNode] flag hint
    list spoiler $flag spoiler_hint $hint
}

# A send's -spoiler and -spoiler_hint, taken out of the options array
# $optsVar: {flag hint}, the hint only with the flag.
proc SpoilerArgs {optsVar} {
    upvar 1 $optsVar opts
    set flag [expr {[info exists opts(-spoiler)] && [string is true -strict $opts(-spoiler)]
        && $opts(-spoiler) ? 1 : 0}]
    set hint ""
    if {$flag && [info exists opts(-spoiler_hint)]} { set hint [SpoilerHint $opts(-spoiler_hint)] }
    array unset opts -spoiler
    array unset opts -spoiler_hint
    list $flag $hint
}
