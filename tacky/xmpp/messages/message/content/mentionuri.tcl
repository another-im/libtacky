# The uri of a mention (an xmpp: URI, RFC 5122), which XEP-0372's
# <reference/> carries and a row keeps for every mention of a person.

# A mention's uri has two forms. The row, the host's -mentions and every
# comparison here keep it as xmpp: and the JID as it is: room@service/nick
# with the nick's spaces, '#', '%' and letters untouched (MentionUriJid
# reads it, a ?query cut off as libtacky's JIDs cut one). The wire carries
# an RFC 5122 URI: the localpart and the resourcepart percent-encoded as
# UTF-8 (MentionUriWire), so a nick such as "Anna Bee" or "No #1" names
# that occupant for every RFC 5122 reader; what arrives is parsed as one
# (MentionUriFromWire): the ?query and #fragment cut off, the parts
# decoded. A part whose percent-encoding does not decode is taken as it
# is, the raw form older senders wrote (a '%' in a nick); a
# raw nick's spaces and letters need no decoding and read as they did.
#
# The JID a mention uri of the row's form names, without the ?query a URI
# may add, or "" when it names none.
proc MentionUriJid {uri} {
    if {![regexp -nocase {^xmpp:(.+)$} $uri -> who]} { return "" }
    set who [lindex [split $who ?] 0]
    if {$who eq "" || ![jid valid $who]} { return "" }
    return $who
}

# A JID's localpart, domain and resourcepart (a resourcepart may hold '/'
# and '@'), and whether it has a resource at all: split as RFC 7622 3.1
# splits one, at the first '/' and then the first '@' before it.
proc MentionJidParts {who} {
    set slash [string first / $who]
    if {$slash >= 0} {
        set bare [string range $who 0 [expr {$slash - 1}]]
        set res [string range $who [expr {$slash + 1}] end]
    } else {
        set bare $who
        set res ""
    }
    set at [string first @ $bare]
    set node [if {$at >= 0} {string range $bare 0 [expr {$at - 1}]}]
    list $node [string range $bare [expr {$at + 1}] end] $res [expr {$slash >= 0}]
}

# The RFC 5122 URI a mention of the row's form goes out as: the localpart
# and resourcepart percent-encoded (everything but RFC 3986's unreserved
# characters, which RFC 5122 lets any part hold encoded), the domain as it
# is. A plain JID (bob@example.com, room@service/Alice) is unchanged.
proc MentionUriWire {uri} {
    set who [MentionUriJid $uri]
    if {$who eq ""} { return $uri }
    lassign [MentionJidParts $who] node domain res hasRes
    set out xmpp:
    if {$node ne ""} { append out [::tacky::UriEncode $node] @ }
    append out $domain
    if {$hasRes} { append out / [::tacky::UriEncode $res] }
    return $out
}

# A mention uri off the wire (RFC 5122, or the raw form of older senders)
# in the row's form, xmpp: and the JID decoded, or "" when it names no JID.
# The authority form (xmpp://account/jid) names the JID after it. A part
# that decodes to a '?' ("Anna%3Fx") names nobody the row's form can say
# (a JID's '?' starts its query here, as in room@service?join): such a
# reference is left out rather than read as room/Anna, someone else.
proc MentionUriFromWire {uri} {
    if {![regexp -nocase {^xmpp:([^?#]*)} [string trim $uri] -> path]} { return "" }
    if {[string range $path 0 1] eq "//"} {
        set slash [string first / $path 2]
        if {$slash < 0} { return "" }
        set path [string range $path [expr {$slash + 1}] end]
    }
    lassign [MentionJidParts $path] node domain res hasRes
    set parts {}
    foreach p [list $node $domain $res] {
        if {[catch {::tacky::UriDecode $p} d]} { set d $p }
        lappend parts $d
    }
    lassign $parts node domain res
    set who [if {$node ne ""} {string cat $node@$domain} else {string cat $domain}]
    if {$hasRes} { append who /$res }
    if {$who eq "" || [MentionUriJid xmpp:$who] ne $who} { return "" }
    return xmpp:$who
}

# A mention uri compared as its JID: normalised, without the ?query.
proc MentionUriKey {uri} {
    set who [MentionUriJid $uri]
    if {$who eq "" || [catch {jid norm $who} n]} { return $uri }
    return $n
}

# Whether a mention uri names an occupant of $room (room@service/nick).
proc MentionUriInRoom {uri room} {
    if {$room eq ""} { return 0 }
    set who [MentionUriJid $uri]
    expr {$who ne "" && ![catch {jid norm [jid bare $who]} bare] && $bare eq $room
          && [jid resource $who] ne ""}
}

# An xmpp: URI naming a JID (RFC 5122), without the query a URI may add.
proc MentionUriOk {uri} {
    expr {[MentionUriJid $uri] ne ""}
}
