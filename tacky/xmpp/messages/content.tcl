# libtacky's own message content (since 1.1.5): contact cards, service
# messages, live locations, hidden links and spoilers, and the push hint,
# as pure procs over message nodes -- the wire forms of
# docs/protocol/contact-0.md, service-0.md, live-location-0.md, spans-0.md
# and hints-0.md. The message module calls them where it
# builds and parses a message; nothing here touches a client or a store.
#
# Public procs:
#   content::no_push_node kind        -> <no-push xmlns='https://ns.another.im/hints/0'/>
#   content::mention_sign any         -> <mention xmlns='https://ns.another.im/hints/0'/>
#                                        (hints-0.md), for beside a
#                                        message's encryption
#   content::contact_node card        -> <contact/> of a card {jid name tel}
#   content::contact_body card        -> the card's fallback body
#   content::parse_contact msgNode    -> {jid name tel} or ""
#   content::parse_live geolocParent  -> {live_until T heading H live_stopped S}
#                                        or "" (the <live/> beside a geoloc)
#   content::parse_service msgNode    -> {kind actor attrs} or ""
#   content::service_body service     -> the notice's English line
#   content::contact_card jid name tels -> a checked card, or ""
#   content::parse_spans msgNode body fbRanges
#                                     -> the spans of a body as kept
#   content::cover_spoilers text spans ?aligned?
#                                     -> text with the words each spoiler of
#                                        spans covers put out of sight, for a
#                                        preview tacky writes (a reply's quote,
#                                        an alert); the whole text when the
#                                        spans cannot be laid on it
#   content::spans_fallback msgNode body start end ?links?
#   content::link_ends msgNode -> what spans_fallback holds a range against
#                                     -> 1 when body's [start,end) is a hidden
#                                        link's ` (href)`, the only fallback
#                                        https://ns.another.im/spans/0 marks
#   content::fallback_node ns         -> the XEP-0428 whole-body fallback for ns
#   content::parse_markup msgNode body fbRanges
#                                     -> XEP-0394 marks over the body kept
#   content::markup_attr node name    -> an attribute, plain or in the markup ns

namespace eval content {
    variable NS_HINTS https://ns.another.im/hints/0
    variable NS_CONTACT https://ns.another.im/contact/0
    variable NS_LIVE https://ns.another.im/live-location/0
    variable NS_SERVICE https://ns.another.im/service/0
    variable NS_SPANS https://ns.another.im/spans/0
}

# <no-push/>: the push service skips the message (hints-0.md). Always
# written outside any encryption.
# <mention any='1|0'/>: what an encrypted group message says in the clear of
# whom it names, to the push services on its way: that somebody is (a
# mention of any kind, a reply), never who (hints-0.md §4.4).
proc content::mention_sign {any} {
    variable NS_HINTS
    j mention -ns $NS_HINTS -any [expr {$any ? 1 : 0}]
}

# Whether the content NODES (mentions.tcl MentionNodes) name somebody.
proc content::names_somebody {nodes} {
    foreach n $nodes {
        set tag [dict get $n tag]
        set ns [dict get $n ns]
        if {$tag eq "mention" && $ns eq "urn:xmpp:mentions:0"
                || $tag eq "reference" && $ns eq "urn:xmpp:reference:0"
                    && [xsearch $n -get @type] eq "mention"} { return 1 }
    }
    return 0
}

proc content::no_push_node {kind} {
    variable NS_HINTS
    j no-push -ns $NS_HINTS -kind $kind
}

# XEP-0428: the whole body stands in for the element of namespace $ns.
proc content::fallback_node {ns} {
    j fallback -ns urn:xmpp:fallback:0 -for $ns
}

# --- Contact cards (contact-0.md) ------------------------------------------

# The <contact/> of a card {jid name tel}.
proc content::contact_node {card} {
    variable NS_CONTACT
    set attrs {}
    if {[dict getdef $card jid ""] ne ""} { lappend attrs -jid [dict get $card jid] }
    if {[dict getdef $card name ""] ne ""} { lappend attrs -name [dict get $card name] }
    set tels [dict getdef $card tel {}]
    j contact -ns $NS_CONTACT {*}$attrs {
        foreach t $tels { j tel -body $t }
    }
}

# The fallback body: "👤 Name", each phone, the xmpp: URI.
proc content::contact_body {card} {
    set who [dict getdef $card name ""]
    if {$who eq ""} { set who [dict getdef $card jid ""] }
    if {$who eq ""} { set who [lindex [dict getdef $card tel {}] 0] }
    set lines [list "\U0001F464 $who"]
    foreach t [dict getdef $card tel {}] {
        if {$t ne $who} { lappend lines $t }
    }
    if {[dict getdef $card jid ""] ne ""} { lappend lines xmpp:[::tacky::XmppUriPath [dict get $card jid]] }
    join $lines \n
}

# A card's fields checked as contact-0.md §4 reads them: a bare JID or
# nothing, a name cut at 256, at most 8 phones of at most 64 characters.
# "" when it names neither a JID nor a phone.
proc content::contact_card {jid name tels} {
    set jid [string trim $jid]
    if {$jid ne "" && ([catch {jid valid $jid} ok] || !$ok || [jid resource $jid] ne "")} {
        set jid ""
    }
    if {$jid ne ""} { set jid [jid norm $jid] }
    set out {}
    foreach t $tels {
        set t [string trim $t]
        if {$t eq "" || [string length $t] > 64} continue
        lappend out $t
        if {[llength $out] == 8} break
    }
    if {$jid eq "" && ![llength $out]} { return "" }
    dict create jid $jid name [string range [string trim $name] 0 255] tel $out
}

# The card a message carries, or "".
proc content::parse_contact {msgNode} {
    variable NS_CONTACT
    set node [lindex [xsearch $msgNode contact -ns $NS_CONTACT] 0]
    if {$node eq ""} { return "" }
    contact_card [xsearch $node -get @jid] [xsearch $node -get @name] \
        [xsearch $node tel -gather body]
}

# --- Live location (live-location-0.md) -----------------------------------

# The live fields a <live/> beside the message's <geoloc/> adds to its
# location: {live_until US ?heading H? ?live_stopped 1?}, or "" for none or
# one with no readable `until`.
proc content::parse_live {msgNode} {
    variable NS_LIVE
    set node [lindex [xsearch $msgNode live -ns $NS_LIVE] 0]
    if {$node eq ""} { return "" }
    set until [ParseTimestamp [string trim [xsearch $node -get @until]]]
    if {$until eq ""} { return "" }
    set out [dict create live_until $until]
    set h [xsearch $node -get @heading]
    if {[::tacky::xmpp::isint $h] && $h >= 0 && $h < 360} { dict set out heading [expr {int($h)}] }
    if {[xsearch $node -get @stopped] in {1 true}} { dict set out live_stopped 1 }
    return $out
}

# --- Service messages (service-0.md) -----------------------------------------

# The attributes each kind keeps.
namespace eval content {
    variable SERVICE_ATTRS {period emoji text reason duration video}
}

# The service element of a message, {kind actor attrs}, or "".
proc content::parse_service {msgNode} {
    variable NS_SERVICE
    variable SERVICE_ATTRS
    set node [lindex [xsearch $msgNode service -ns $NS_SERVICE] 0]
    if {$node eq ""} { return "" }
    set kind [string range [string trim [xsearch $node -get @kind]] 0 63]
    if {$kind eq "" || ![regexp {^[a-z][a-z0-9-]*$} $kind]} { return "" }
    set actor [xsearch $node -get @actor]
    if {$actor ne "" && ([catch {jid valid $actor} ok] || !$ok)} { set actor "" }
    set attrs {}
    foreach a $SERVICE_ATTRS {
        set v [xsearch $node -get @$a]
        if {$v ne ""} { dict set attrs $a [string range $v 0 1023] }
    }
    dict create kind $kind actor $actor attrs $attrs
}

# A service notice's line in English, from its kind and attributes, for a
# notice that came without a body (one with a body keeps the gateway's own
# words); "" for a kind tacky does not word.
proc content::service_body {service} {
    set attrs [dict getdef $service attrs {}]
    set who [dict getdef $service actor ""]
    if {$who eq ""} { set who "Someone" } else { set who [jid username $who] }
    switch -- [dict getdef $service kind ""] {
        pin { return "$who pinned a message" }
        ttl {
            set p [dict getdef $attrs period 0]
            if {![::tacky::xmpp::isint $p] || $p == 0} { return "$who turned off auto-delete" }
            return "$who set messages to auto-delete after [content::duration_words $p]"
        }
        screenshot { return "$who took a screenshot" }
        joined { return "$who joined" }
        theme { return "$who changed the chat theme" }
        gift { return "$who sent a gift" }
        photo-suggested { return "$who suggested a profile photo" }
        custom { return [dict getdef $attrs text ""] }
    }
    return ""
}

proc content::duration_words {s} {
    foreach {unit n} {day 86400 hour 3600 minute 60} {
        if {$s >= $n && $s % $n == 0} {
            set k [expr {$s / $n}]
            return "$k $unit[expr {$k == 1 ? "" : "s"}]"
        }
    }
    return "$s seconds"
}

# --- Hidden links and spoilers (spans-0.md) -----------------------------------

namespace eval content {
    variable MAX_SPANS 64
    # Elements looked at for them, read or not: a sender's list has no more.
    variable MAX_LOOKED 512
    # What stands for a spoiler's words in a preview: one length for any, so
    # the preview does not tell how long they are either.
    variable SPOILER_COVER "\u2588\u2588\u2588"
}

# $text with the words every spoiler of $spans covers (spans-0.md, the row's
# `spans`, other kinds skipped) put out of sight, for the previews tacky
# writes itself: a reply's quote and an alert's body, which a host shows as
# they are. $aligned says the spans' offsets are $text's: 0 for words they
# were not counted on (a correction's earlier form, a caption cut from its
# file's body), where only the whole text can be covered, and so can it when
# a spoiler does not fit $text. Overlapping spoilers are one; the text
# around them stays as it is.
proc content::cover_spoilers {text spans {aligned 1}} {
    variable SPOILER_COVER
    if {[catch {llength $spans}]} { return $text }
    set ranges {}
    foreach s $spans {
        if {[catch {dict getdef $s kind ""} kind] || $kind ne "spoiler"} continue
        set b [dict getdef $s begin ""]
        set e [dict getdef $s end ""]
        if {!$aligned || ![::tacky::xmpp::isint $b] || ![::tacky::xmpp::isint $e]
                || $b < 0 || $e <= $b || $e > [string length $text]} {
            return $SPOILER_COVER
        }
        lappend ranges [list $b $e]
    }
    if {![llength $ranges]} { return $text }
    set out ""
    set at 0
    foreach r [lsort -integer -index 0 $ranges] {
        lassign $r b e
        if {$e <= $at} continue
        if {$b < $at} {
            set at $e
            continue
        }
        append out [string range $text $at [expr {$b - 1}]] $SPOILER_COVER
        set at $e
    }
    append out [string range $text $at end]
    return $out
}

# The spans a message carries, moved from the body as sent onto the body
# kept ($fbRanges, reply::fallback_ranges of every fallback stripped): a list
# of {kind link|spoiler begin B end E ?href H?}, those outside the kept body
# or inside a stripped range dropped, a link of another scheme dropped.
proc content::parse_spans {msgNode body fbRanges} {
    variable NS_SPANS
    variable MAX_SPANS
    variable MAX_LOOKED
    set node [lindex [xsearch $msgNode spans -ns $NS_SPANS] 0]
    if {$node eq ""} { return {} }
    set kept [string length [reply::strip_ranges $body $fbRanges]]
    set out {}
    foreach child [lrange [dict getdef $node children {}] 0 $MAX_LOOKED-1] {
        set kind [dict get $child tag]
        if {$kind ni {link spoiler}} continue
        set start [xsearch $child -get @start]
        set end [xsearch $child -get @end]
        if {![::tacky::xmpp::isint $start] || ![::tacky::xmpp::isint $end]
                || $start < 0 || $end <= $start} continue
        set b [reply::map_offset $fbRanges $start]
        set e [reply::map_offset $fbRanges [expr {$end - 1}]]
        if {$b < 0 || $e < 0} continue
        incr e
        if {$e > $kept} continue
        set span [dict create kind $kind begin $b end $e]
        if {$kind eq "link"} {
            set href [LinkHref $child]
            if {$href eq ""} continue
            dict set span href $href
        }
        lappend out $span
        if {[llength $out] >= $MAX_SPANS} break
    }
    return $out
}

# A <link/>'s href, trimmed, or "" when it is not one spans-0.md allows (an
# http, https, mailto, tel, geo or xmpp URI of at most 2048 characters).
proc content::LinkHref {link} {
    set href [string trim [xsearch $link -get @href]]
    if {[string length $href] > 2048
            || ![regexp -nocase {^(https?://|mailto:|tel:|geo:|xmpp:)\S+$} $href]} { return "" }
    return $href
}

# Whether [start,end) of the body as sent is a hidden link's fallback
# (spans-0.md 3): exactly " (href)", right after a <link/> of the message's
# spans that ends at start and whose href is one we keep. Any other range a
# sender marks for this namespace would hide words every other client
# shows, so it is not stripped. LINKS is link_ends of the message, for a
# caller with many ranges.
proc content::spans_fallback {msgNode body start end {links -}} {
    if {![::tacky::xmpp::isint $start] || ![::tacky::xmpp::isint $end]
            || $start < 1 || $end > [string length $body] || $end <= $start} { return 0 }
    if {$links eq "-"} { set links [link_ends $msgNode] }
    # " (" and ")" about an href of at most 2048.
    if {$end - $start > 2051} { return 0 }
    foreach href [dict getdef $links [expr {$start + 0}] {}] {
        if {[string range $body $start [expr {$end - 1}]] eq " ($href)"} { return 1 }
    }
    return 0
}

# Where the message's hidden links end: END -> their hrefs, each once.
proc content::link_ends {msgNode} {
    variable NS_SPANS
    variable MAX_LOOKED
    set out [dict create]
    set node [lindex [xsearch $msgNode spans -ns $NS_SPANS] 0]
    if {$node eq ""} { return $out }
    foreach child [lrange [dict getdef $node children {}] 0 $MAX_LOOKED-1] {
        if {[dict get $child tag] ne "link"} continue
        set e [xsearch $child -get @end]
        if {![::tacky::xmpp::isint $e]} continue
        set e [expr {$e + 0}]
        set href [LinkHref $child]
        if {$href eq "" || $href in [dict getdef $out $e {}]} continue
        dict lappend out $e $href
    }
    return $out
}

# --- XEP-0394 Message Markup, read -----------------------------------------

namespace eval content {
    variable NS_MARKUP urn:xmpp:markup:0
    # Its span types as XEP-0393's styles (styling.tcl).
    variable MARKUP_STYLES {emphasis italic strong bold deleted strike code mono}
}

# An attribute of a markup element, plain or (anotherim-desktop's way,
# 0394_message_markup.vala) in the markup namespace.
proc content::markup_attr {node name} {
    variable NS_MARKUP
    set attrs [dict get $node attrs]
    if {[dict exists $attrs $name]} { return [dict get $attrs $name] }
    dict getdef $attrs [list $NS_MARKUP $name] ""
}

# The XEP-0394 markup of a message as marks over the body kept: a list of
# {kind markup begin B end E styles {S ...}} for spans (emphasis, strong,
# deleted, code) and {kind bcode|bquote begin B end E} for blocks, moved
# past the stripped fallback ranges ($fbRanges of the body as sent). At most
# 64; one out of the body, or touching a stripped range, is dropped.
proc content::parse_markup {msgNode body fbRanges} {
    variable NS_MARKUP
    variable MARKUP_STYLES
    variable MAX_SPANS
    variable MAX_LOOKED
    set node [lindex [xsearch $msgNode markup -ns $NS_MARKUP] 0]
    if {$node eq ""} { return {} }
    set kept [string length [reply::strip_ranges $body $fbRanges]]
    set out {}
    foreach child [lrange [dict getdef $node children {}] 0 $MAX_LOOKED-1] {
        set tag [dict get $child tag]
        if {$tag ni {span bcode bquote}} continue
        set start [markup_attr $child start]
        set end [markup_attr $child end]
        if {![::tacky::xmpp::isint $start] || ![::tacky::xmpp::isint $end]
                || $start < 0 || $end <= $start} continue
        set b [reply::map_offset $fbRanges $start]
        set e [reply::map_offset $fbRanges [expr {$end - 1}]]
        if {$b < 0 || $e < 0} continue
        incr e
        if {$e > $kept} continue
        if {$tag eq "span"} {
            set styles {}
            foreach t [lrange [dict getdef $child children {}] 0 15] {
                set s [dict getdef $MARKUP_STYLES [dict get $t tag] ""]
                if {$s ne "" && $s ni $styles} { lappend styles $s }
            }
            if {![llength $styles]} continue
            lappend out [dict create kind markup begin $b end $e styles $styles]
        } else {
            lappend out [dict create kind $tag begin $b end $e]
        }
        if {[llength $out] >= $MAX_SPANS} break
    }
    return $out
}
