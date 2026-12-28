# XEP-0297 Stanza Forwarding, a message passed on to another chat: what of a
# row goes with it. The forwarding itself is files/forwarding.tcl's; one that
# comes in is read in parse.tcl (Forward).

# The shares a forward carries on, one forward each (an album's files):
# the row's attachments that have a url, in their order, each with every
# key a share dict is read by; {} when the row has none. `kind` and
# `duration` go with it, so a voice note forwards as a voice note, and so
# does `path`: the local copy the target chat draws without fetching, and
# what a forward re-uploads when the url cannot be reused.
proc ForwardShares {row} {
    if {![dict exists $row attachments]} { return {} }
    set out {}
    foreach att [dict get $row attachments] {
        if {[dict exists $att url] && [dict get $att url] ne ""} {
            lappend out [dict merge {url "" path "" type file name "" size "" mime "" \
                thumb "" thumb_width 0 thumb_height 0 kind "" duration 0} $att]
        }
    }
    return $out
}

# A forwarded body as it may go out in the clear: without the share's url
# (a XEP-0454 share's body is its aesgcm:// url, which a fresh url replaces)
# and without any other aesgcm:// url, whose fragment is a media key. What
# is left, trimmed, is the caption; "" when the body was only urls. A body
# with no aesgcm:// url in it and no share url is returned as it is.
proc ForwardPlainBody {body shareUrl} {
    set out $body
    if {$shareUrl ne "" && [is_media_key_url $shareUrl]} {
        set out [string map [list $shareUrl ""] $out]
    }
    if {[regexp -nocase {aes(?:gcm|cbc)://} $out]} {
        regsub -all -nocase {aes(?:gcm|cbc)://[^\s<>"']+} $out "" out
    }
    if {$out eq $body} { return $body }
    return [string trim $out]
}

# The name a forward's author goes by where the JID $from stays out: $name,
# unless it tells the address after all (a JID, a phone number, the JID's own
# localpart, in whatever case). "someone" then, the word tackygram's hidden author has: with
# neither name nor JID a reader would take the words for the forwarder's.
proc ForwardNameShown {name from} {
    if {[string trim $name] eq "" || [regexp {\S(?:@|\\40)\S} $name]
            || [regexp {^\s*\+?[\d\s().-]{6,}$} $name]
            || ($from ne "" && [string tolower [string trim $name]] eq [string tolower [jid username $from]])} { return someone }
    return $name
}

# The XEP-0297 wrapper: the original as a <message/> under <forwarded/>,
# a <delay/> with the time it was written, and the XEP-0428 marker saying
# what of the body beside it stands in for the wrapper: its first
# $fbEnd characters, or all of it when $fbEnd is 0 (a share's url). The
# inner message is in jabber:client, said on it (XEP-0297 §3.2): with
# no xmlns of its own it would be in urn:xmpp:forward:0, which a reader
# that goes by namespace takes for no message at all. It carries
# the original text -- or, for a share with no caption, its url -- and
# its author as `from`; a room participant's `room/nick`, so the reader
# sees who spoke rather than which room. An author with no `from` (hidden:
# forwarding.tcl Shown) is named by a XEP-0172 <nick/>. The share itself sits on the
# outer message, where ExtractAttachments reads it on the way back in.
proc ForwardNodes {header origBody share {fbEnd 0}} {
    set from [dict get $header from]
    set stamp [clock format [dict get $header date] \
        -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    set innerBody $origBody
    if {$innerBody eq "" && [dict size $share] > 0} {
        set innerBody [dict get $share url]
    }
    set innerType [expr {[string match */* $from] ? "groupchat" : "chat"}]
    set innerAttrs [list -type $innerType]
    if {$from ne ""} { set innerAttrs [list -from $from {*}$innerAttrs] }
    if {[dict getdef $header orig_id ""] ne ""} { lappend innerAttrs -id [dict get $header orig_id] }
    set origSid [dict getdef $header orig_sid ""]
    set origBy [dict getdef $header orig_by ""]
    set nameOnly [if {$from eq ""} {string cat [dict getdef $header name ""]} else {string cat ""}]
    return [list \
        [j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -ns jabber:client {*}$innerAttrs {
                if {$innerBody ne ""} { j body -body $innerBody }
                if {$origSid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by $origBy -id $origSid }
                if {$nameOnly ne ""} { j nick -ns http://jabber.org/protocol/nick -body $nameOnly }
            }
        }] \
        [expr {$fbEnd > 0
            ? [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
                  j body -start 0 -end $fbEnd
              }]
            : [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0]}]]
}

# The header of a forward received (ParseMessage), the same dict forward
# stores for one sent: {name from date peer id}. `date` is the
# <forwarded/>'s XEP-0203 stamp in seconds, read as every stamp is
# (ParseTimestamp: fractional seconds and an offset are XEP-0082 too),
# 0 when there is none. The author is the inner message's `from`: a room
# participant's room/nick for a groupchat original, whose `name` is the
# nick, else the bare JID, named only by the forwarder's own <nick/>:
# never by our roster's name for it, which would dress the forwarder's
# unverified claim (XEP-0297 §6) as our contact's word. `peer` is the
# chat the original went to, when the inner message says (its `to`),
# and `id` stays "": a forward names no message of ours. All of it is
# the forwarder's word, and a view shows it as such.
proc ForwardHeader {fwd inner} {
    set us [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
    set date [expr {$us eq "" ? 0 : $us / 1000000}]
    set innerFrom [xsearch $inner -get @from]
    set name ""
    # An author known by a name alone (a gateway network's
    # hidden author, a channel's signature) is a XEP-0172 <nick/> on an inner
    # message with no from; a nick beside a from names it too.
    set nick [string range [string trim [xsearch $inner nick -ns http://jabber.org/protocol/nick -get body]] 0 255]
    if {$innerFrom eq "" || ![jid valid $innerFrom]} {
        set from ""
        set name $nick
    } elseif {[xsearch $inner -get @type] eq "groupchat" && [jid resource $innerFrom] ne ""} {
        set from $innerFrom
        set name [jid resource $innerFrom]
    } else {
        set from [jid bare $innerFrom]
    }
    if {$name eq "" && $nick ne ""} { set name $nick }
    set peer [xsearch $inner -get @to]
    set peer [if {$peer ne "" && [jid valid $peer]} {jid bare $peer}]
    # The original's id as the forwarder gave it (the inner message's),
    # its word, for a gateway that forwards natively.
    set origId [string range [xsearch $inner -get @id] 0 255]
    dict create name $name from $from date $date peer $peer id "" orig_id $origId
}
