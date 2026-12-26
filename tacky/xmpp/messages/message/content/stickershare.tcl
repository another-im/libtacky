# XEP-0449 Stickers, in a message: the <sticker/> beside its share, read and
# written, and where its pack is. The encrypted copy for a reader that knows
# no stickers is message/files/stickercopy.tcl's; the packs are
# tacky/xmpp/files/stickers.tcl.

# A received message is a XEP-0449 sticker when a <sticker/> rides beside a
# <file-sharing/> that itself made the row's attachment (not a sourceless
# share beside an OOB or SIMS link, which would make a sticker of that
# file): {1 pack jid node} then, the pack the sticker's pack attribute
# names ("" for none), the JID its jid attribute names ("" for none or one
# that is no JID) and its node attribute (urn:xmpp:stickers:0 for none),
# else {0 "" "" ""}. Our own reader takes the nodes where the message
# module takes every share's: the message, or the OMEMO 2 envelope
# synthesised onto it.
proc ParseSticker {msgNode body attachments} {
    set node [lindex [xsearch $msgNode sticker -ns urn:xmpp:stickers:0] 0]
    if {$node eq "" || [llength $attachments] == 0} { return {0 "" "" ""} }
    set sfs [lmap a [ExtractSfsAttachments $msgNode $body] { dict get $a url }]
    if {[lsearch -exact $sfs [dict get [lindex $attachments 0] url]] < 0
            || [dict get [lindex $attachments 0] url] eq ""} {
        return {0 "" "" ""}
    }
    set pack [string trim [xsearch $node -get @pack]]
    # An item id is base64; anything else is not one we could look up.
    if {[string length $pack] > 128 || ![regexp {^[A-Za-z0-9+/=_-]*$} $pack]} { set pack "" }
    set jid [string trim [xsearch $node -get @jid]]
    if {$jid ne "" && ([string length $jid] > 3071 || ![jid valid $jid])} { set jid "" }
    set pnode [string trim [xsearch $node -get @node]]
    if {[string length $pnode] > 256 || [regexp {[\x00-\x20\x7f]} $pnode]} { set pnode "" }
    if {$pnode eq ""} { set pnode urn:xmpp:stickers:0 }
    list 1 $pack $jid $pnode
}

# XEP-0449: a sticker as it goes out (stickers send, RetrySend) -- the
# <sticker/> naming its pack (no attribute for none) and the XEP-0447
# <file-sharing/> whose XEP-0446 metadata is the pack item's: media type,
# description (the sticker's name), size, <dimensions/> WxH as the XEP's
# examples write them, and the hashes; one <url-data/> source. $att is
# the row's attachment: url, mime, desc, size, width, height and `hashes`,
# a list of {algo base64}. $jid, when not "", is the <sticker/>'s jid
# attribute: where the pack is, when not on the sender's own node as its
# readers would find it (StickerJid).
proc StickerNodes {pack att {jid ""}} {
    set sticker [expr {$pack ne ""
        ? [j sticker -ns urn:xmpp:stickers:0 -pack $pack]
        : [j sticker -ns urn:xmpp:stickers:0]}]
    if {$pack ne "" && $jid ne ""} { dict set sticker attrs jid $jid }
    set share [j file-sharing -ns urn:xmpp:sfs:0 {
        j file -ns urn:xmpp:file:metadata:0 {
            if {[dict getdef $att mime ""] ne ""} { j media-type -body [dict get $att mime] }
            if {[dict getdef $att desc ""] ne ""} { j desc -body [dict get $att desc] }
            set size [dict getdef $att size ""]
            if {[string is entier -strict $size] && $size >= 0} { j size -body $size }
            set w [dict getdef $att width 0]
            set h [dict getdef $att height 0]
            if {[string is entier -strict $w] && [string is entier -strict $h] && $w > 0 && $h > 0} {
                j dimensions -body ${w}x$h
            }
            foreach pair [dict getdef $att hashes {}] {
                lassign $pair algo value
                j hash -ns urn:xmpp:hashes:2 -algo $algo -body $value
            }
        }
        j sources {
            j url-data -ns http://jabber.org/protocol/url-data -target [dict get $att url]
        }
    }]
    list $sticker $share
}

# A sticker's fallback for a reader without XEP-0449, the standard way:
# the body is the picture's url, and a XEP-0428 <fallback/> for both the
# XEP-0447 share and the sticker says the whole body stands in for them, so
# a reader of either (ours, Dino's) draws the share and not the url. In the
# clear ($oob 1) the url is the sticker's own https one with a XEP-0066
# <x/> beside it (its <desc/> the sticker's name): body == OOB url is what
# Conversations, Monal, Gajim and Cheogram draw as a picture. Under OMEMO
# ($oob 0) it is the aesgcm:// url of an encrypted copy
# (PrepareStickerFallback), which they draw with no OOB, as their own.
# Answers {body nodes}: $body and no nodes when $att's url is no such url.
proc StickerFallbackWire {att body oob} {
    set url [dict getdef $att url ""]
    set scheme [expr {$oob ? {^https?://} : {^aesgcm://}}]
    if {![regexp -nocase $scheme $url]} { return [list $body {}] }
    set nodes {}
    if {$oob} {
        set desc [dict getdef $att desc ""]
        lappend nodes [j x -ns jabber:x:oob {
            j url -body $url
            if {$desc ne ""} { j desc -body $desc }
        }]
    }
    foreach fbFor {urn:xmpp:sfs:0 urn:xmpp:stickers:0} {
        lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for $fbFor { j body }]
    }
    return [list $url $nodes]
}

# The jid attribute our own <sticker/> carries in $chatJid: our bare JID
# $own in a room's groupchat, whose occupants cannot tell whose node the
# pack is on; "" everywhere else, where the sender is who we are.
proc StickerJid {chatJid own} {
    if {[IsRoomChatJid $chatJid]} {string cat $own} else {string cat ""}
}

# The XEP-0449 import URI of pack $item on node $node of $jid:
# xmpp:JID?pubsub;action=retrieve;node=NODE;item=ID, the id percent-encoded
# as the XEP's example has it (+ as %2B), the JID and the node with every
# character an IRI query or path does not take as it is escaped too.
proc StickerPackUri {jid node item} {
    if {$node eq ""} { set node urn:xmpp:stickers:0 }
    return "xmpp:[StickerUriPart $jid {@}]?pubsub;action=retrieve;node=[StickerUriPart $node {:/@}];item=[::tacky::UriEncode $item]"
}

# $s percent-encoded but for RFC 3986's unreserved characters and those in
# $keep.
proc StickerUriPart {s keep} {
    set out ""
    foreach byte [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {^[A-Za-z0-9._~-]$} $byte] || [string first $byte $keep] >= 0} {
            append out $byte
        } else {
            binary scan $byte cu n
            append out [format %%%02X $n]
        }
    }
    return $out
}
