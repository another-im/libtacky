# XEP-0428 Fallback Indication, the whole body's: a <fallback/> that names no
# range of it. The ranges are read by reply.tcl (reply::fallback_ranges) and
# cut from a received body in parse.tcl (Body, ShareWords, Forward).

# A reply's body with its quoted fallback dropped. A named span that would
# leave nothing is the sender's count gone wrong, not a reply with no words:
# the body is kept whole rather than lose the message. A fallback naming no
# span (the whole body declared the quote) leaves "", as it says.
proc ReplyBody {msgNode body} {
    set stripped [reply::strip_fallback $msgNode $body]
    if {[string trim $stripped] eq "" && $body ne "" && [reply::fallback_explicit $msgNode]} {
        return $body
    }
    return $stripped
}

# Whether $node marks its whole body as the fallback for $ns (XEP-0428: a
# <fallback for=$ns/> with no <body start end/> range under it).
proc WholeFallbackFor {node ns} {
    foreach fb [xsearch $node fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ne $ns} continue
        set ranged 0
        foreach b [xsearch $fb body] {
            if {[xsearch $b -get @start] ne "" || [xsearch $b -get @end] ne ""} { set ranged 1 }
        }
        if {!$ranged} { return 1 }
    }
    return 0
}

# XEP-0428 for XEP-0447: a <fallback for='urn:xmpp:sfs:0'/> whose <body/>
# names no range says the whole body stands in for the share -- the url, for
# a reader without XEP-0447 -- and is not text to show beside it. $for names
# another feature's fallback (urn:xmpp:stickers:0, a sticker's).
proc sfs_fallback_is_whole_body {msgNode {for urn:xmpp:sfs:0}} {
    foreach fb [xsearch $msgNode fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $fb -get @for] ne $for} continue
        foreach b [xsearch $fb body] {
            if {[xsearch $b -get @start] eq "" && [xsearch $b -get @end] eq ""} {
                return 1
            }
        }
    }
    return 0
}

# The quote a stored reply of ours starts with (its record $xml), as the
# XEP-0428 mark beside it measures it; "" for none.
proc QuoteOf {xml} {
    if {$xml eq "" || [catch {::tacky::core::xml::parse "<w xmlns='jabber:client'>$xml</w>"} wrap]} { return "" }
    set node [lindex [dict get $wrap children] 0]
    if {$node eq ""} { return "" }
    set body [xsearch $node body -get body]
    foreach f [xsearch $node fallback -ns urn:xmpp:fallback:0] {
        if {[xsearch $f -get @for] ne "urn:xmpp:reply:0"} continue
        set end [xsearch $f body -get @end]
        if {![string is entier -strict $end] || $end < 1 || $end > [string length $body]
                || [xsearch $f body -get @start] ne "0"} continue
        return [string range $body 0 [expr {$end - 1}]]
    }
    return ""
}
