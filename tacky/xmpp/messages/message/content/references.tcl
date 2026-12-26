# XEP-0372 References: a mention as <reference type='mention'/>. It is
# written beside XEP-0513's (mentions.tcl MentionNodes).

# The mentions a message carries (XEP-0372 <reference type='mention'/>), as
# {begin end uri} dicts indexing the body we keep: offsets into $wireBody
# (code points, end exclusive), moved past the fallback spans $fbRanges
# stripped from it (reply::fallback_ranges). A reference whose span is not a
# range of the body, falls inside a stripped span, or names anything but an
# xmpp: JID is not a mention and is left out.
proc ParseMentions {msgNode wireBody fbRanges} {
    set len [string length $wireBody]
    set out {}
    set looked 0
    foreach ref [xsearch $msgNode reference -ns urn:xmpp:reference:0] {
        if {[xsearch $ref -get @type] ne "mention"} continue
        # As many as the other spans of a message are looked at (content.tcl).
        if {[incr looked] > $::content::MAX_LOOKED} break
        set b [xsearch $ref -get @begin]
        set e [xsearch $ref -get @end]
        set uri [xsearch $ref -get @uri]
        if {![::tacky::xmpp::isint $b] || ![::tacky::xmpp::isint $e]
                || $b < 0 || $e <= $b || $e > $len} continue
        set uri [MentionUriFromWire $uri]
        if {$uri eq ""} continue
        set nb [reply::map_offset $fbRanges $b]
        set ne [reply::map_offset $fbRanges [expr {$e - 1}]]
        if {$nb < 0 || $ne < 0} continue
        lappend out [dict create begin $nb end [expr {$ne + 1}] uri $uri]
        if {[llength $out] >= 64} break
    }
    return $out
}

# The <reference/> of a person's mention $m, over $span: {-begin B -end E}
# in the body as sent, or {} for one that marks no words.
proc ReferenceNode {m span} {
    j reference -ns urn:xmpp:reference:0 -type mention {*}$span \
        -uri [MentionUriWire [dict get $m uri]]
}
