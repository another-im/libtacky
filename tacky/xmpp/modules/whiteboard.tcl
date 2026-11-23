if 0 {
    tacky_whiteboard - shared SVG whiteboards over XEP-0284 Shared XML
    Editing (0.1.4, Deferred), since 1.3.0-rc2, experimental: off unless
    the installation setting `whiteboard_enabled` is "1" (while off a
    contact's proposal is claimed, so it never rings as a call, and
    dropped without an answer: another device of the user's may have
    boards on).

    One-to-one, the wire is Psi's (1.6, Iris's jingle-sxe.cpp, 2026): a
    Jingle session (XEP-0166) whose one content has the description
    urn:xmpp:jingle:apps:svg-whiteboard:0 and the SXE transport
    urn:xmpp:jingle:transports:sxe (its <host/> the initiator's full JID),
    proposed with XEP-0353 (<propose/> with that description alone, to the
    bare JID; ringing, proceed, reject, retract, finish), the sid of the
    session the proposal's id. A bare session-initiate (no proposal) is
    taken too. The payload is <sxe xmlns='urn:xmpp:sxe:0' session=SID
    id=N/> in a <message/> of no type to the peer's full JID with
    XEP-0334 <no-store/> and <no-copy/>; N counts from 1 per sender. The
    content's creator hosts: the joiner sends <connect/>, the host a
    <state-offer/> with the description, the joiner <accept-state/>, the
    host <document-begin/>, the records, <document-end/> (last-sender and
    last-id empty: the host sends a joiner no edit before its snapshot).
    Once a device of the peer's proposed or proceeded, only it ends the
    session (reject, retract, finish). In a room only occupants with
    voice edit (RoomEditor).
    Jingle senders are who may edit (Psi's rule): outside them nothing is
    sent and the peer's edits are ignored; `none` freezes the board.
    Neither urn:xmpp:sxe:0#connections nor #omemo is advertised, so Psi
    never offers its data channel or protected payload.

    In a room (our provisional design, round-notes WB-PROTOCOL.md 3.4;
    Psi has none) there is no Jingle: a participant names the board in its
    room presence (<sxe xmlns='urn:xmpp:sxe:0' session=SID name=TITLE>
    with the description inside, XEP-0284 "Advertising a Session"), a
    joiner sends <connect/> as groupchat, the board's starter answers with
    a <state-offer/> as a private message (type chat to the joiner's
    occupant JID, muc#user <x/>), every other synchronized participant
    only once the starter no longer names the board; the joiner takes an
    offer only from an occupant naming the board, the starter's first
    (another's waits STARTER_WAIT_MS), refuses the rest, and the snapshot
    goes privately too, its document-end naming the last groupchat <sxe/>
    it holds; edits go as groupchat with <no-store/>, our own reflections
    ignored. The board lives while somebody names it in presence. An
    occupant's presence names one board for us, and makes a new
    invitation at most once an INVITE_INTERVAL_MS; boards named that we
    have not joined do not count as live (MAX_ROOM_INVITES, a room's
    first MAX_ROOM_INVITES_A_ROOM kept), nor do occupants' own sessions
    with us not yet joined (MAX_PRIVATE_INVITES_A_ROOM). Only occupants
    with voice edit or offer state (a visitor's board is not editable for
    us either); the starter is bound to its XEP-0421 occupant id where the
    room vouches for ids, and a board's snapshots in a minute stay within
    twice its data whatever nicks ask. The trust model: any participant
    with voice can rewrite the board, as in SXE itself. A sender's <connect/> is answered once
    a CONNECT_INTERVAL_MS, MAX_OFFERS offers wait at most, and a joiner
    holds at most MAX_BUFFER_BYTES of edits.

    The host never sees SXE: a board is a flat list of elements with
    stable ids (the element records' rids), told as `whiteboard <Edit>`
    ops (add, set, move, remove; parents first, `before` the next sibling
    the host already has) and changed through `whiteboard edit`.
    Everything a host gets is sanitised here (AllowedElement,
    AllowedAttr): Psi's elements alone (svg, g, path, line, rect, circle,
    ellipse, polyline, polygon, image, and text for ours; others hidden
    with their subtrees, only a g holding elements), each element's
    attributes by exact name, every value one of its attribute's grammar
    (colours, numbers, lengths, path data, points, a transform of
    numbers, keywords; no url(), no function, backslash or quote; every
    number of a length, path data, points, a viewBox or a transform within
    MAX_NUMBER of 0, a verdict on a picture or a long value remembered), an
    image's href a data: PNG, JPEG, GIF or WebP whose header says at most
    MAX_IMAGE_SIDE pixels a side, so nothing on a board makes a client
    fetch anything or multiply what it draws. The bounds of sxe.tcl
    (records, depth through moves too, data, history) hold for every
    peer's edits; here at most MAX_LIVE boards not closed, MAX_KEPT kept,
    MAX_BUFFER payloads waiting for a snapshot and MAX_SXE_CHARS of edits
    per <sxe/>; a kept board's drawing is read when it is asked for, and a
    big one is written seldom (SaveSoon).

    A board is kept (module state `whiteboard`, its records under
    `whiteboard_doc`) when it closes and across a restart, which closes a
    live one (reason restart: neither Psi nor a room resumes a session).

    Tacky API: invite, accept, decline, leave, forget, sessions, document,
    edit, svg; events <Invite>, <State>, <Edit> (schema: module whiteboard).

    For the other modules:
        ClaimsJingle jingle sid from / OnJingleIq stanza jingle action sid from
            (calls.tcl OnJingleIq hands a whiteboard's IQs here)
        ClaimsJmi action child sid from / OnJmi stanza action child sid from
            (calls.tcl OnMessage hands a whiteboard's JMI here)
        OnMessage stanza   (client.tcl's message chain: <sxe/> payload)
        OnSetting key value (client SettingChanged: whiteboard_enabled)
}

namespace eval whiteboard {
    variable NS_SXE urn:xmpp:sxe:0
    variable NS_APP urn:xmpp:jingle:apps:svg-whiteboard:0
    variable NS_TRANSPORT urn:xmpp:jingle:transports:sxe
    variable NS_JINGLE urn:xmpp:jingle:1
    variable NS_JMI urn:xmpp:jingle-message:0
    variable NS_HINTS urn:xmpp:hints
    variable NS_MUC_USER http://jabber.org/protocol/muc#user
    variable NS_SVG http://www.w3.org/2000/svg
    variable NS_XLINK http://www.w3.org/1999/xlink
    variable NS_XML http://www.w3.org/XML/1998/namespace
    variable FEATURES {urn:xmpp:sxe:0 urn:xmpp:jingle:transports:sxe
        urn:xmpp:jingle:apps:svg-whiteboard:0}
    # What a host may see: Psi's profile (WB-PROTOCOL.md 1.7) and the text
    # we draw, nothing else (review WBR C1, H1): no use, symbol, pattern,
    # marker, mask, clipPath, defs or gradient (nothing to reference, no
    # instance to multiply), no script, foreignObject, style, animation,
    # link, filter or font.
    variable ELEMENTS {svg g path line rect circle ellipse polyline polygon text image}
    # The attributes each may carry (exact case), every one with a value
    # grammar of its own (ValueOk), COMMON on all of them.
    # No dashes: a tiny dash on a long path costs every paint millions of
    # strokes (review WBR2 H-B), and Psi draws none.
    variable COMMON {id transform fill fill-opacity fill-rule stroke stroke-width
        stroke-opacity stroke-linecap stroke-linejoin stroke-miterlimit
        opacity vector-effect}
    variable ATTRS {
        svg {version baseProfile viewBox width height preserveAspectRatio}
        g {}
        path {d}
        line {x1 y1 x2 y2}
        rect {x y width height rx ry}
        circle {cx cy r}
        ellipse {cx cy rx ry}
        polyline {points}
        polygon {points}
        text {x y font-size font-family font-weight font-style text-anchor}
        image {x y width height preserveAspectRatio href xlink:href}
    }
    variable ID_RE {^[A-Za-z0-9._:-]{1,64}$}
    variable NAME_RE {^[A-Za-z][A-Za-z0-9_.-]{0,63}$}
    # The longest value but a picture's (a long stroke's d).
    variable MAX_VALUE 262144
    # A picture's sides, at most (Psi scales to 1600).
    variable MAX_IMAGE_SIDE 4096
    # Every number of a length, path data, points, a viewBox or a
    # transform at most this far from 0 (review WBR3 H-D: a circle of
    # r=1e9 costs a paint seconds; Psi's coordinates are canvas pixels).
    variable MAX_NUMBER 1e5
    # A GIF of more blocks than this is refused (an honest 3 MB one has
    # about 12,000; 1-byte blocks make the walk slow).
    variable MAX_GIF_BLOCKS 65536
    # The verdicts on long values, by name and value (the value hashed in
    # C), so projecting a document never checks a picture or a long path
    # again; emptied past MAX_VERDICTS or MAX_VERDICT_CHARS of values kept.
    variable Verdicts {}
    variable VerdictChars 0
    variable MAX_VERDICTS 1024
    variable MAX_VERDICT_CHARS 67108864
    variable VERDICT_MIN_CHARS 256
    variable NUM {[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?}
    # CSS's named colours (and transparent): letters alone.
    variable COLOURS {aliceblue antiquewhite aqua aquamarine azure beige bisque black
        blanchedalmond blue blueviolet brown burlywood cadetblue chartreuse chocolate
        coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod
        darkgray darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange
        darkorchid darkred darksalmon darkseagreen darkslateblue darkslategray
        darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey
        dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold
        goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory
        khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral
        lightcyan lightgoldenrodyellow lightgray lightgreen lightgrey lightpink
        lightsalmon lightseagreen lightskyblue lightslategray lightslategrey
        lightsteelblue lightyellow lime limegreen linen magenta maroon
        mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen
        mediumslateblue mediumspringgreen mediumturquoise mediumvioletred
        midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive
        olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise
        palevioletred papayawhip peachpuff peru pink plum powderblue purple
        rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen
        seashell sienna silver skyblue slateblue slategray slategrey snow springgreen
        steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke
        yellow yellowgreen transparent}
}

# --- the sanitiser (pure) ----------------------------------------------

# The local name of an element a host may see, or "" for one it may not:
# no namespace or SVG's (Psi's children carry none), its name allow-listed.
proc whiteboard::AllowedElement {ns name} {
    variable ELEMENTS
    variable NS_SVG
    if {$ns ne "" && $ns ne $NS_SVG} { return "" }
    set parts [split $name :]
    if {[llength $parts] == 2} {
        if {$ns ne $NS_SVG} { return "" }
        set name [lindex $parts 1]
    } elseif {[llength $parts] != 1} {
        return ""
    }
    if {$name ni $ELEMENTS} { return "" }
    return $name
}

# The name a host sees an attribute of element $elem under, or "" when it
# is dropped: its name exactly as the allow-list has it (no case trick),
# no namespace but xlink's for an image's href, and its value one of the
# name's grammar (ValueOk).
proc whiteboard::AllowedAttr {elem ns name value} {
    variable NS_XLINK
    variable ATTRS
    variable COMMON
    if {$ns eq $NS_XLINK} {
        if {$name ni {xlink:href href}} { return "" }
        set name xlink:href
    } elseif {$ns ne "" || [string first : $name] >= 0} {
        return ""
    }
    if {![dict exists $ATTRS $elem]} { return "" }
    if {$name ni $COMMON && $name ni [dict get $ATTRS $elem]} { return "" }
    if {![whiteboard::ValueOk $name $value]} { return "" }
    return $name
}

# Whether $value may stand for attribute $name: its grammar (Grammar) and,
# for a numeric one, every number within MAX_NUMBER. A picture's verdict
# and a long value's are remembered (Verdicts).
proc whiteboard::ValueOk {name value} {
    variable Verdicts
    variable VerdictChars
    variable MAX_VERDICTS
    variable MAX_VERDICT_CHARS
    variable VERDICT_MIN_CHARS
    if {[string length $value] < $VERDICT_MIN_CHARS && $name ni {href xlink:href}} {
        return [whiteboard::Check $name $value]
    }
    set key [list $name $value]
    if {[dict exists $Verdicts $key]} { return [dict get $Verdicts $key] }
    set ok [whiteboard::Check $name $value]
    if {[dict size $Verdicts] >= $MAX_VERDICTS || $VerdictChars > $MAX_VERDICT_CHARS} {
        set Verdicts {}
        set VerdictChars 0
    }
    dict set Verdicts $key $ok
    incr VerdictChars [string length $value]
    return $ok
}

proc whiteboard::Check {name value} {
    if {![whiteboard::Grammar $name $value]} { return 0 }
    if {$name in {href xlink:href id fill stroke font-family}} { return 1 }
    whiteboard::NumbersOk $value
}

# Whether every number in $value is within MAX_NUMBER of 0 (an overflow,
# 1e99999, is not).
proc whiteboard::NumbersOk {value} {
    variable MAX_NUMBER
    foreach n [regexp -all -inline {(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?} $value] {
        if {[catch {expr {abs(double($n)) > $MAX_NUMBER}} far] || $far} { return 0 }
    }
    return 1
}

# Whether $value is one of attribute $name's grammar: a colour, a number,
# a length, path data, points, a transform of numbers, a keyword, a data:
# raster picture of bounded size. Nothing else: no backslash, quote,
# url(), image-set() or other function a CSS parser could fetch with.
proc whiteboard::Grammar {name value} {
    variable ID_RE
    variable MAX_VALUE
    variable NUM
    if {$name in {href xlink:href}} { return [whiteboard::PictureOk $value] }
    if {[string length $value] > $MAX_VALUE} { return 0 }
    # The value as it goes on, untrimmed (what is checked is what is drawn).
    set v $value
    set len "(?:$NUM)(?:px|em|ex|pt|pc|cm|mm|in|%)?"
    set sep {(?:[ \t\r\n]*,[ \t\r\n]*|[ \t\r\n]+)}
    switch -- $name {
        id { return [regexp $ID_RE $v] }
        fill - stroke { return [whiteboard::ColourOk $v] }
        fill-opacity - stroke-opacity - opacity { return [regexp "^${NUM}%?\$" $v] }
        stroke-miterlimit - version { return [regexp "^$NUM\$" $v] }
        stroke-width - x - y - x1 - y1 - x2 - y2 - width - height -
        rx - ry - cx - cy - r - font-size {
            return [regexp "^$len\$" $v]
        }
        fill-rule { return [expr {$v in {nonzero evenodd inherit}}] }
        stroke-linecap { return [expr {$v in {butt round square inherit}}] }
        stroke-linejoin { return [expr {$v in {miter miter-clip round bevel arcs inherit}}] }
        vector-effect { return [expr {$v in {none non-scaling-stroke}}] }
        baseProfile { return [expr {$v in {none full basic tiny}}] }
        font-weight { return [expr {$v in {normal bold bolder lighter 100 200 300 400 500 600 700 800 900}}] }
        font-style { return [expr {$v in {normal italic oblique}}] }
        text-anchor { return [expr {$v in {start middle end}}] }
        font-family { return [regexp {^[A-Za-z0-9 ,-]{1,100}$} $v] }
        d { return [regexp {^[MmLlHhVvCcSsQqTtAaZz0-9eE.,+ \t\r\n-]*$} $v] }
        points { return [regexp {^[0-9eE.,+ \t\r\n-]*$} $v] }
        viewBox { return [regexp "^$NUM$sep$NUM$sep$NUM$sep$NUM\$" $v] }
        preserveAspectRatio {
            return [regexp {^(?:none|x(?:Min|Mid|Max)Y(?:Min|Mid|Max))(?:[ \t]+(?:meet|slice))?$} $v]
        }
        transform {
            if {[string length $v] > 4096} { return 0 }
            set fn "(?:matrix|translate|scale|rotate|skewX|skewY)\[ \t\r\n\]*\\(\[ \t\r\n\]*${NUM}(?:${sep}${NUM}){0,5}\[ \t\r\n\]*\\)"
            return [regexp "^${fn}(?:(?:\[ \t\r\n\]*,\[ \t\r\n\]*|\[ \t\r\n\]*)${fn})*\$" $v]
        }
    }
    return 0
}

proc whiteboard::ColourOk {v} {
    variable COLOURS
    if {$v eq "none" || [string tolower $v] eq "currentcolor"} { return 1 }
    if {[regexp {^#(?:[0-9A-Fa-f]{3,4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$} $v]} { return 1 }
    expr {[string tolower $v] in $COLOURS && [regexp {^[A-Za-z]+$} $v]}
}

# A data: URI of a PNG, JPEG, GIF or WebP picture, base64, at most
# sxe's MAX_CHDATA, its header that of its type and its sides at most
# MAX_IMAGE_SIDE (a small file can decode to gigabytes).
proc whiteboard::PictureOk {value} {
    variable MAX_IMAGE_SIDE
    if {[string length $value] > $::sxe::MAX_CHDATA} { return 0 }
    if {![regexp -nocase {^data:image/(png|jpeg|gif|webp);base64,([A-Za-z0-9+/=\s]*)$} $value -> type b64]} {
        return 0
    }
    set dims [whiteboard::PictureSize [string tolower $type] $b64]
    if {[llength $dims] != 2} { return 0 }
    lassign $dims w h
    expr {$w > 0 && $h > 0 && $w <= $MAX_IMAGE_SIDE && $h <= $MAX_IMAGE_SIDE}
}

# {width height} from a picture's header ($b64 its base64), "" when it is
# not one of $type or none is found. A JPEG's frame header may come after
# its metadata: the rest is read when the first 64 KiB do not hold it.
proc whiteboard::PictureSize {type b64} {
    # A GIF is walked whole: every frame's bounds count (GifSize).
    if {$type eq "gif"} { return [whiteboard::GifSize [whiteboard::Unbase64 $b64 -1]] }
    set head [whiteboard::Unbase64 $b64 65536]
    set dims [whiteboard::SizeOf $type $head]
    if {$dims eq "" && $type eq "jpeg" && [string length $b64] > 65536} {
        set dims [whiteboard::SizeOf $type [whiteboard::Unbase64 $b64 -1]]
    }
    return $dims
}

proc whiteboard::Unbase64 {b64 chars} {
    if {$chars >= 0} { set b64 [string range $b64 0 [expr {$chars + 1023}]] }
    regsub -all {\s} $b64 {} b64
    if {$chars >= 0} { set b64 [string range $b64 0 $chars-1] }
    if {$chars >= 0} { set b64 [string range $b64 0 [expr {[string length $b64] / 4 * 4 - 1}]] }
    if {[catch {binary decode base64 $b64} bytes]} { return "" }
    return $bytes
}

# A GIF's size as a browser draws it: the logical screen grown to every
# frame's bounds (offset plus size; review WBR2 H-C: a 1x1 screen can hold
# a 16000x16000 first frame). Its blocks are walked (extensions and colour
# tables skipped, image data by its sub-blocks) to the trailer or the end
# of the bytes; "" when it is no GIF or no frame is found.
proc whiteboard::GifSize {b} {
    variable GifBlocks
    set GifBlocks 0
    if {[string range $b 0 5] ni {GIF87a GIF89a}} { return "" }
    if {[binary scan $b @6susucu w h packed] != 3} { return "" }
    set n [string length $b]
    set i 13
    if {$packed & 0x80} { incr i [expr {3 << (($packed & 7) + 1)}] }
    set frames 0
    while {$i < $n} {
        binary scan $b @${i}cu tag
        switch -- $tag {
            59 { break }
            33 {
                # An extension: its label, then sub-blocks.
                set i [whiteboard::GifSkipBlocks $b [expr {$i + 2}]]
                if {$i == -2} { return "" }
                if {$i < 0} break
            }
            44 {
                if {[binary scan $b @[expr {$i + 1}]susususucu left top fw fh fp] != 5} break
                set w [expr {max($w, $left + $fw)}]
                set h [expr {max($h, $top + $fh)}]
                incr frames
                incr i 10
                if {$fp & 0x80} { incr i [expr {3 << (($fp & 7) + 1)}] }
                # The LZW code size, then the data's sub-blocks.
                set i [whiteboard::GifSkipBlocks $b [expr {$i + 1}]]
                if {$i == -2} { return "" }
                if {$i < 0} break
            }
            default { break }
        }
    }
    if {!$frames} { return "" }
    list $w $h
}

# The index after the sub-blocks starting at $i (a zero size ends them),
# -1 past the end of the bytes.
proc whiteboard::GifSkipBlocks {b i} {
    variable GifBlocks
    variable MAX_GIF_BLOCKS
    set n [string length $b]
    while {$i < $n} {
        # Too many blocks: refused as one that ends early.
        if {[incr GifBlocks] > $MAX_GIF_BLOCKS} { return -2 }
        binary scan $b @${i}cu size
        incr i
        if {$size == 0} { return $i }
        incr i $size
    }
    return -1
}

proc whiteboard::SizeOf {type b} {
    switch -- $type {
        png {
            if {[string range $b 0 7] ne "\x89PNG\r\n\x1a\n" || [string range $b 12 15] ne "IHDR"} { return "" }
            if {[binary scan $b @16IuIu w h] != 2} { return "" }
            return [list $w $h]
        }
        gif { return [whiteboard::GifSize $b] }
        webp {
            if {[string range $b 0 3] ne "RIFF" || [string range $b 8 11] ne "WEBP"} { return "" }
            switch -- [string range $b 12 15] {
                "VP8 " {
                    if {[string range $b 23 25] ne "\x9d\x01\x2a"
                            || [binary scan $b @26susu w h] != 2} { return "" }
                    return [list [expr {$w & 0x3fff}] [expr {$h & 0x3fff}]]
                }
                VP8L {
                    if {[string index $b 20] ne "\x2f" || [binary scan $b @21iu bits] != 1} { return "" }
                    return [list [expr {($bits & 0x3fff) + 1}] [expr {(($bits >> 14) & 0x3fff) + 1}]]
                }
                VP8X {
                    if {[binary scan $b @24cucucu@27cucucu w0 w1 w2 h0 h1 h2] != 6} { return "" }
                    return [list [expr {($w0 | $w1 << 8 | $w2 << 16) + 1}] [expr {($h0 | $h1 << 8 | $h2 << 16) + 1}]]
                }
            }
            return ""
        }
        jpeg {
            if {[string range $b 0 1] ne "\xff\xd8"} { return "" }
            set i 2
            set n [string length $b]
            while {$i + 4 <= $n} {
                if {[binary scan $b @${i}cucu ff m] != 2 || $ff != 0xff} { return "" }
                # Fill bytes, then the markers with no length.
                if {$m == 0xff} { incr i; continue }
                if {$m == 0x01 || ($m >= 0xd0 && $m <= 0xd7)} { incr i 2; continue }
                if {[binary scan $b @[expr {$i + 2}]Su len] != 1 || $len < 2} { return "" }
                if {$m >= 0xc0 && $m <= 0xcf && $m ni {196 200 204}} {
                    if {[binary scan $b @[expr {$i + 5}]SuSu h w] != 2} { return "" }
                    return [list $w $h]
                }
                if {$m == 0xd9 || $m == 0xda} { return "" }
                incr i [expr {2 + $len}]
            }
            return ""
        }
    }
    return ""
}

# A host's attribute of element $elem as it would be sent, refused with
# WHITEBOARD BAD_OP when the sanitiser would drop it.
proc whiteboard::CheckOpAttr {elem name value} {
    if {[whiteboard::AllowedAttr $elem [whiteboard::AttrNs $name] $name $value] eq ""} {
        return -code error -errorcode {WHITEBOARD BAD_OP} \
            "whiteboard edit: attribute $name is not allowed on $elem (or its value is)"
    }
}

proc whiteboard::AttrNs {name} {
    variable NS_XLINK
    variable NS_XML
    switch -glob -- $name {
        xlink:* { return $NS_XLINK }
        xml:* { return $NS_XML }
    }
    return ""
}

proc whiteboard::XmlEsc {s} {
    string map {& &amp; < &lt; > &gt; \" &quot; ' &apos;} $s
}

# --- the projection (pure): a document's elements as a host sees them --

# The host's view of $doc: dict elemId -> {parent P name N attrs A text T
# weight W}, the root's id under `root` (its attrs under rootAttrs).
proc whiteboard::Project {doc} {
    set view [dict create elems {} root "" rootAttrs {} owner {}]
    set root [sxe::root $doc]
    if {$root eq "" || [whiteboard::AllowedElement [sxe::get $doc $root ns] \
            [sxe::get $doc $root name]] ne "svg"} {
        return $view
    }
    dict set view root $root
    lassign [whiteboard::AttrsOf $doc $root svg] attrs owned
    dict set view rootAttrs $attrs
    foreach r $owned { dict set view owner $r $root }
    whiteboard::ProjectKids $doc $root "" view
    return $view
}

# Only a g holds elements a host sees (the root aside).
proc whiteboard::ProjectKids {doc rid hostParent viewVar} {
    upvar 1 $viewVar view
    foreach k [sxe::children $doc $rid] {
        set e [whiteboard::ElementOf $doc $k $hostParent]
        if {$e eq ""} continue
        dict set view elems $k [dict get $e elem]
        foreach r [dict get $e owned] { dict set view owner $r $k }
        if {[dict get $e elem name] eq "g"} { whiteboard::ProjectKids $doc $k $k view }
    }
}

# {elem {...} owned {rids}} for an element record a host may see under
# $hostParent, "" otherwise.
proc whiteboard::ElementOf {doc rid hostParent} {
    set rec [sxe::get $doc $rid]
    if {$rec eq "" || [dict get $rec type] ne "element"} { return "" }
    set name [whiteboard::AllowedElement [dict get $rec ns] [dict get $rec name]]
    if {$name eq "" || $name eq "svg"} { return "" }
    lassign [whiteboard::AttrsOf $doc $rid $name] attrs owned
    # A <text>'s own character data, nobody else's.
    set text ""
    foreach k [sxe::children $doc $rid] {
        if {[sxe::get $doc $k type] eq "text"} {
            if {$name eq "text"} { append text [sxe::get $doc $k chdata] }
            lappend owned $k
        }
    }
    dict create elem [dict create parent $hostParent name $name attrs $attrs text $text \
        weight [dict get $rec weight]] owned $owned
}

proc whiteboard::AttrsOf {doc rid elem} {
    set attrs {}
    set owned {}
    foreach a [sxe::attrs $doc $rid] {
        lappend owned $a
        set value [sxe::get $doc $a chdata]
        set name [whiteboard::AllowedAttr $elem [sxe::get $doc $a ns] [sxe::get $doc $a name] $value]
        if {$name eq ""} continue
        dict set attrs $name $value
    }
    list $attrs $owned
}

# The name a host sees element $rid under ("" for none).
proc whiteboard::NameOf {doc rid} {
    set rec [sxe::get $doc $rid]
    if {$rec eq "" || [dict get $rec type] ne "element"} { return "" }
    whiteboard::AllowedElement [dict get $rec ns] [dict get $rec name]
}

# Whether element $rid is one a host sees: allowed, under the SVG root
# through g elements alone.
proc whiteboard::Visible {doc rid} {
    set root [sxe::root $doc]
    if {$rid eq "" || $rid eq $root} { return 0 }
    set name [whiteboard::NameOf $doc $rid]
    if {$name eq "" || $name eq "svg"} { return 0 }
    set n 0
    set p [sxe::get $doc $rid parent]
    while {$p ne $root} {
        if {$p eq "" || [whiteboard::NameOf $doc $p] ne "g" || [incr n] > $::sxe::MAX_DEPTH} { return 0 }
        set p [sxe::get $doc $p parent]
    }
    return 1
}

# The elements of a view in document order (parents first, siblings
# bottom to top).
proc whiteboard::Ordered {doc view} {
    set out {}
    set root [dict get $view root]
    if {$root ne ""} { whiteboard::OrderedKids $doc $view $root out }
    return $out
}

proc whiteboard::OrderedKids {doc view rid outVar} {
    upvar 1 $outVar out
    foreach k [sxe::children $doc $rid] {
        if {![dict exists $view elems $k]} continue
        lappend out $k
        whiteboard::OrderedKids $doc $view $k out
    }
}

# The ops turning view $old into $new for a host that has $old: adds and
# moves in document order (each `before` the next sibling the host already
# has in place), then sets, then removes (the topmost only: a remove takes
# the subtree). {} when nothing a host sees changed.
proc whiteboard::Diff {doc old new authors} {
    set oe [dict get $old elems]
    set ne [dict get $new elems]
    set ops {}
    set placed {}
    set moved {}
    dict for {id e} $ne {
        if {![dict exists $oe $id]} {
            dict set moved $id add
        } elseif {[dict get $oe $id parent] ne [dict get $e parent]
                || [dict get $oe $id weight] != [dict get $e weight]} {
            dict set moved $id move
        }
    }
    if {[dict size $moved]} {
        foreach id [whiteboard::Ordered $doc $new] {
            if {![dict exists $moved $id]} continue
            set e [dict get $ne $id]
            set before ""
            set sibs [lmap k [sxe::children $doc [whiteboard::DocParent $doc $new $id]] {
                if {![dict exists $ne $k]} continue
                set k
            }]
            set i [lsearch -exact $sibs $id]
            foreach s [lrange $sibs $i+1 end] {
                if {[dict exists $oe $s] && ![dict exists $moved $s]} { set before $s; break }
            }
            if {[dict get $moved $id] eq "add"} {
                lappend ops [dict create op add id $id parent [dict get $e parent] before $before \
                    name [dict get $e name] attrs [dict get $e attrs] text [dict get $e text] \
                    author [dict getdef $authors $id ""]]
            } else {
                lappend ops [dict create op move id $id parent [dict get $e parent] before $before]
            }
        }
    }
    dict for {id e} $ne {
        if {![dict exists $oe $id]} continue
        set o [dict get $oe $id]
        set set [whiteboard::AttrDelta [dict get $o attrs] [dict get $e attrs]]
        if {[dict get $o text] ne [dict get $e text]} { dict set set text [dict get $e text] }
        if {[dict size $set]} { lappend ops [dict merge [dict create op set id $id] $set] }
    }
    if {[dict get $old root] eq [dict get $new root] && [dict get $new root] ne ""} {
        set set [whiteboard::AttrDelta [dict get $old rootAttrs] [dict get $new rootAttrs]]
        if {[dict size $set]} {
            lappend ops [dict merge [dict create op set id [dict get $new root]] $set]
        }
    }
    dict for {id o} $oe {
        if {[dict exists $ne $id]} continue
        set p [dict get $o parent]
        if {$p ne "" && [dict exists $oe $p] && ![dict exists $ne $p]} continue
        lappend ops [dict create op remove id $id]
    }
    return $ops
}

# The record parent of a viewed element (its host parent, or the root).
proc whiteboard::DocParent {doc view id} {
    set p [dict get $view elems $id parent]
    if {$p eq ""} { return [dict get $view root] }
    return $p
}

proc whiteboard::AttrDelta {old new} {
    set out {}
    set changed {}
    dict for {k v} $new {
        if {![dict exists $old $k] || [dict get $old $k] ne $v} { dict set changed $k $v }
    }
    set gone {}
    dict for {k v} $old {
        if {![dict exists $new $k]} { lappend gone $k }
    }
    if {[dict size $changed]} { dict set out attrs $changed }
    if {[llength $gone]} { dict set out unset $gone }
    return $out
}

# The (sanitised) SVG text of a view.
proc whiteboard::Svg {doc view} {
    variable NS_SVG
    variable NS_XLINK
    set out "<svg xmlns=\"$NS_SVG\" xmlns:xlink=\"$NS_XLINK\""
    dict for {k v} [dict get $view rootAttrs] {
        if {$k in {xmlns}} continue
        append out " $k=\"[whiteboard::XmlEsc $v]\""
    }
    append out ">"
    if {[dict get $view root] ne ""} {
        whiteboard::SvgKids $doc $view [dict get $view root] out
    }
    append out "</svg>\n"
}

proc whiteboard::SvgKids {doc view rid outVar} {
    upvar 1 $outVar out
    foreach k [sxe::children $doc $rid] {
        if {![dict exists $view elems $k]} continue
        set e [dict get $view elems $k]
        append out "<[dict get $e name]"
        dict for {a v} [dict get $e attrs] {
            append out " $a=\"[whiteboard::XmlEsc $v]\""
        }
        append out ">[whiteboard::XmlEsc [dict get $e text]]"
        whiteboard::SvgKids $doc $view $k out
        append out "</[dict get $e name]>"
    }
}

# The document a new board starts with: Psi's (Iris emptyWhiteboardDocument).
proc whiteboard::EmptyDoc {} {
    variable NS_SVG
    set doc [sxe::new]
    set root [sxe::local_new doc element [dict create ns $NS_SVG name svg weight 0]]
    set w 0
    foreach {k v} {version 1.2 viewBox {0 0 600 400} baseProfile tiny} {
        sxe::local_new doc attr [dict create parent $root name $k chdata $v weight $w]
        incr w
    }
    sxe::take_queue doc
    sxe::take_touched doc
    return $doc
}

snit::type tacky_whiteboard {
    option -client -readonly yes
    variable client

    # sid -> the board (see NewSession).
    variable Sessions {}
    # Every board not closed at most (a room's invitation aside); more
    # invites are ignored.
    typevariable MAX_LIVE 16
    # Boards rooms name that we have not joined: at most this many, of a
    # room at most MAX_ROOM_INVITES_A_ROOM, of an occupant one; the newest
    # kept.
    typevariable MAX_ROOM_INVITES 8
    typevariable MAX_ROOM_INVITES_A_ROOM 2
    # A <connect/> of a sender answered at most once in this long.
    typevariable CONNECT_INTERVAL_MS 60000
    # State offers waiting for an accept, at most.
    typevariable MAX_OFFERS 16
    # A room joiner's wait for the board's starter's offer before it takes
    # another announcer's.
    typevariable STARTER_WAIT_MS 3000
    # Bytes of payload a joiner holds while its snapshot comes, at most.
    typevariable MAX_BUFFER_BYTES 8388608
    # A room board's snapshots in CONNECT_INTERVAL_MS, at most twice its
    # data or this many characters, whichever is more (a nick change buys
    # no other one).
    typevariable SNAPSHOT_MIN_BUDGET 1048576
    # A room occupant's own sessions with us (kind private) not yet joined,
    # at most this many a room; not counted as live.
    typevariable MAX_PRIVATE_INVITES_A_ROOM 2
    # An occupant's presence makes a new invitation at most this often.
    typevariable INVITE_INTERVAL_MS 60000
    # room/nick (or the occupant id) -> when its presence last made one.
    variable InviteTimes {}
    # Closed boards kept at most (the oldest go).
    typevariable MAX_KEPT 100
    # Payloads a joiner holds while its snapshot comes, at most.
    typevariable MAX_BUFFER 4000
    # (from, id) pairs remembered per board for duplicates, at most.
    typevariable MAX_SEEN 4096
    # Characters of edits per <sxe/> (Iris's MaxSxePayload).
    typevariable MAX_SXE_CHARS 16384
    # A joiner's wait for the state, and an accepted proposal's for the
    # session-initiate.
    typevariable SYNC_WAIT_MS 30000
    # A board's records are written this long after a change, and one
    # more millisecond for every SAVE_MS_PER_CHARS characters of its data,
    # at most SAVE_MAX_DELAY_MS: a big drawing is written seldom.
    typevariable SAVE_DELAY_MS 2000
    typevariable SAVE_MS_PER_CHARS 1024
    typevariable SAVE_MAX_DELAY_MS 60000
    # A host's ops per edit call, at most.
    typevariable MAX_OPS 2000
    variable Loaded 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
        $client bus subscribe $self muc:presence [mymethod OnRoomPresence]
        $client bus subscribe $self muc:<Unavailable> [mymethod OnOccupantGone]
        $client bus subscribe $self muc:<Left> [mymethod OnRoomLeft]
        $client bus subscribe $self muc:<Destroyed> [mymethod OnRoomLeft]
        $self Advertise
    }

    destructor {
        catch {$client bus unsubscribe $self}
        # What is not written yet (every other board is).
        dict for {sid s} $Sessions {
            if {[dict get $s save] ne ""} { catch {$self SaveNow $sid} }
        }
        cancel_instance_timers $selfns
    }

    # =====================================================================
    # Enabled, features
    # =====================================================================

    method Enabled {} {
        expr {[tacky_setting_get $client whiteboard_enabled 0] eq "1"}
    }

    method Advertise {} {
        foreach f $::whiteboard::FEATURES {
            if {[$self Enabled]} {
                $client caps addFeature $f
            } else {
                $client caps removeFeature $f
            }
        }
    }

    # client.tcl SettingChanged: on, the features advertised; off, them
    # withdrawn and every live board left.
    method OnSetting {key value} {
        if {$key ne "whiteboard_enabled"} return
        $self Advertise
        if {[$self Enabled]} return
        foreach sid [dict keys $Sessions] {
            if {[dict get $Sessions $sid state] ne "closed"} {
                catch {$self Leave $sid left}
            }
        }
    }

    method Refuse {what} {
        if {![$self Enabled]} {
            return -code error -errorcode {WHITEBOARD DISABLED} \
                "whiteboard $what: whiteboards are off (setting whiteboard_enabled)"
        }
    }

    # =====================================================================
    # Boards
    # =====================================================================

    proc NewId {} {
        if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
            set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
        }
        return $id
    }

    method NewSession {sid chat kind args} {
        set now [clock microseconds]
        set s [dict create sid $sid chat $chat kind $kind peer "" from "" mine 0 \
            state invited reason "" title "" started $now updated $now senders both \
            host 0 jmi 0 jingle 0 initiator "" content whiteboard creator initiator \
            hosts {} sync offline peer_synced 0 counter 0 seen {} buffer {} \
            rev 0 authors {} last_sender "" last_id "" announcers {} offers {} \
            timer "" save "" held "" loaded 1 buffered 0 connects {} fallback "" \
            wait "" connect_at 0 starter_id "" snapshots {} self_editable ""]
        set s [dict merge $s $args]
        dict set s doc [sxe::new]
        dict set s view [whiteboard::Project [dict get $s doc]]
        dict set Sessions $sid $s
        return $s
    }

    # The boards not closed, a room's invitation not counted (those have
    # their own bound, RoomInviteAllowed).
    method LiveCount {} {
        set n 0
        dict for {sid s} $Sessions {
            if {[dict get $s state] eq "closed"} continue
            if {[dict get $s state] eq "invited"
                    && ([dict get $s kind] eq "muc" || [jid resource [dict get $s chat]] ne "")} continue
            incr n
        }
        return $n
    }

    # The chat a host names (webxdc.tcl Chat): a room's ?join kept, a bare
    # JID that is a room we know made one, a room PM's room/nick kept.
    method Chat {jid} {
        if {[string match {*\?join} $jid]} {
            regsub {\?join$} $jid {} room
            return "[jid norm [jid bare $room]]?join"
        }
        if {[jid resource $jid] ne ""} { return "[jid norm [jid bare $jid]]/[jid resource $jid]" }
        set bare [jid norm [jid bare $jid]]
        if {[$client has message] && ![catch {$client message IsKnownRoom $bare} known] && $known} {
            return ${bare}?join
        }
        return $bare
    }

    proc RoomOf {chat} {
        regsub {\?join$} $chat {} room
        return $room
    }

    method Lookup {what args} {
        set sid [dict get $args -sid]
        if {![dict exists $Sessions $sid]} {
            $self Load
        }
        if {![dict exists $Sessions $sid]} {
            return -code error -errorcode {WHITEBOARD UNKNOWN} "whiteboard $what: no board $sid"
        }
        if {[dict exists $args -jid] && [dict get $args -jid] ne ""
                && [$self Chat [dict get $args -jid]] ne [dict get $Sessions $sid chat]} {
            return -code error -errorcode {WHITEBOARD UNKNOWN} "whiteboard $what: no board $sid in that chat"
        }
        return $sid
    }

    method Public {sid} {
        set s [dict get $Sessions $sid]
        set editable [expr {[dict get $s state] eq "open" && [$self MayEdit $sid 1]}]
        dict create jid [dict get $s chat] sid $sid from [dict get $s from] \
            mine [dict get $s mine] state [dict get $s state] editable $editable \
            started [dict get $s started] updated [dict get $s updated] \
            title [dict get $s title] reason [dict get $s reason] \
            kind [ApiKind $s] clear_in_encrypted_chat [$self ClearInEncrypted $s]
    }

    # Where a board is, as the host files it: chat (a contact's), room (a
    # room's, named in presence) or private (a room occupant's own session
    # with us, Psi's direct one: the occupant's private chat, never the
    # room's).
    proc ApiKind {s} {
        if {[dict get $s kind] eq "muc"} { return room }
        if {[jid resource [dict get $s chat]] ne ""} { return private }
        return chat
    }

    # 1 when the board's chat is end-to-end encrypted (OMEMO on for it) and
    # the board is not (no #omemo payload is spoken): the host says so.
    method ClearInEncrypted {s} {
        if {![$client has omemo] || [ApiKind $s] eq "private"} { return 0 }
        if {[catch {$client omemo IsEnabled [dict get $s chat]} on] || !$on} { return 0 }
        return 1
    }

    method EmitState {sid} {
        dict set Sessions $sid updated [clock microseconds]
        $client emit whiteboard <State> {*}[Dashed [$self Public $sid]]
        $self SaveSoon $sid
    }

    proc Dashed {d} {
        set out {}
        dict for {k v} $d { lappend out -$k $v }
        return $out
    }

    method Close {sid reason} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s timer] ne ""} { catch {after cancel [dict get $s timer]} }
        if {[dict get $s wait] ne ""} { catch {after cancel [dict get $s wait]} }
        if {[dict get $s state] eq "closed"} return
        dict set Sessions $sid timer ""
        dict set Sessions $sid wait ""
        dict set Sessions $sid offers {}
        dict set Sessions $sid connects {}
        dict set Sessions $sid buffered 0
        dict set Sessions $sid state closed
        dict set Sessions $sid reason $reason
        dict set Sessions $sid sync offline
        dict set Sessions $sid buffer {}
        if {[dict get $s kind] eq "muc"} {
            catch {$client muc SetPresenceExtension [RoomOf [dict get $s chat]] whiteboard:$sid {}}
        }
        $self EmitState $sid
        $self SaveNow $sid
        $self Trim
    }

    # Who may edit: Jingle senders (Psi's rule); a room's participants all.
    # $ours 1 for us, 0 for the peer.
    method MayEdit {sid ours} {
        set s [dict get $Sessions $sid]
        # In a room: an occupant with voice (others ignore a visitor's
        # edits, RoomEditor), we as the room has us now.
        if {[dict get $s kind] eq "muc"} {
            if {!$ours} { return 1 }
            set nick [$self MyNick $sid]
            if {$nick eq ""} { return 0 }
            return [$self RoomEditor $sid "[RoomOf [dict get $s chat]]/$nick"]
        }
        set senders [dict get $s senders]
        if {$senders eq "both"} { return 1 }
        if {$senders eq "none"} { return 0 }
        set weInitiated [expr {[dict get $s initiator] ne ""
            && [jid norm [dict get $s initiator]] eq [jid norm [$client cget -jid]]}]
        set role [expr {$ours == $weInitiated ? "initiator" : "responder"}]
        expr {$senders eq $role}
    }

    # =====================================================================
    # Persistence
    # =====================================================================

    method SaveSoon {sid} {
        if {![dict exists $Sessions $sid] || [dict get $Sessions $sid save] ne ""} return
        set chars [dict getdef $Sessions $sid doc chars 0]
        set ms [expr {min($SAVE_MAX_DELAY_MS, $SAVE_DELAY_MS + $chars / $SAVE_MS_PER_CHARS)}]
        dict set Sessions $sid save [after $ms [mymethod SaveNow $sid]]
    }

    # The board's row and, when its drawing is in memory and has records,
    # the drawing (sxe::serialize: no history, so at most the document's
    # bounded data).
    method SaveNow {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s save] ne ""} {
            catch {after cancel [dict get $s save]}
            dict set Sessions $sid save ""
        }
        set withDoc [dict get $s loaded]
        # An invitation never joined has no drawing to keep.
        if {$withDoc && ![dict size [dict get $s doc records]]} return
        set meta [dict create chat [dict get $s chat] kind [dict get $s kind] \
            from [dict get $s from] mine [dict get $s mine] state [dict get $s state] \
            reason [dict get $s reason] title [dict get $s title] \
            started [dict get $s started] updated [dict get $s updated] \
            rev [dict get $s rev] authors [dict get $s authors] ts [dict get $s updated]]
        set acc [$client account_id]
        set ops [list [::tacky::core::storage::op_module_put_text $acc whiteboard $sid $meta]]
        if {$withDoc} {
            lappend ops [::tacky::core::storage::op_module_put_text $acc whiteboard_doc $sid \
                [sxe::serialize [dict get $s doc]]]
        }
        catch {[$client store] commit $ops}
    }

    method Drop {sid} {
        set acc [$client account_id]
        catch {[$client store] commit [list \
            [::tacky::core::storage::op_module_delete $acc whiteboard $sid] \
            [::tacky::core::storage::op_module_delete $acc whiteboard_doc $sid]]}
        if {[dict exists $Sessions $sid]} {
            catch {after cancel [dict get $Sessions $sid save]}
            catch {after cancel [dict get $Sessions $sid timer]}
            catch {after cancel [dict get $Sessions $sid wait]}
            dict unset Sessions $sid
        }
    }

    # The kept boards' rows, once: a board live when the process ended is
    # closed (reason restart). Their drawings stay in the store until one
    # is asked for (Drawing). A row that cannot be read is skipped and
    # logged; the others load.
    method Load {} {
        if {$Loaded} return
        set Loaded 1
        if {[catch {[$client store] module_prefix [$client account_id] whiteboard} rows]} return
        foreach {sid raw} $rows {
            if {[dict exists $Sessions $sid]} continue
            if {[catch {$self LoadRow $sid $raw} err]} {
                jlog warn "whiteboard: kept board $sid not loaded: $err"
                catch {dict unset Sessions $sid}
            }
        }
    }

    method LoadRow {sid raw} {
        set meta [encoding convertfrom utf-8 $raw]
        dict size $meta
        set state [dict getdef $meta state closed]
        set reason [dict getdef $meta reason ""]
        if {$state ne "closed"} { set state closed; set reason restart }
        $self NewSession $sid [dict getdef $meta chat ""] [dict getdef $meta kind chat] \
            from [dict getdef $meta from ""] mine [dict getdef $meta mine 0] \
            state $state reason $reason title [dict getdef $meta title ""] \
            started [dict getdef $meta started 0] updated [dict getdef $meta updated 0] \
            rev [dict getdef $meta rev 0] authors [dict getdef $meta authors {}] loaded 0
        if {[dict getdef $meta state closed] ne "closed"} { $self SaveSoon $sid }
    }

    # A kept board's drawing into memory, the first time it is asked for; a
    # drawing that cannot be read is an empty one (logged).
    method Drawing {sid} {
        if {[dict get $Sessions $sid loaded]} return
        dict set Sessions $sid loaded 1
        set text ""
        catch {set text [[$client store] module_get_text [$client account_id] whiteboard_doc $sid]}
        if {[catch {
            set doc [sxe::deserialize $text]
            set view [whiteboard::Project $doc]
        } err]} {
            jlog warn "whiteboard: the drawing of $sid not read: $err"
            set doc [sxe::new]
            set view [whiteboard::Project $doc]
        }
        dict set Sessions $sid doc $doc
        dict set Sessions $sid view $view
    }

    method Trim {} {
        set closed {}
        dict for {sid s} $Sessions {
            if {[dict get $s state] eq "closed"} { lappend closed [list [dict get $s updated] $sid] }
        }
        if {[llength $closed] <= $MAX_KEPT} return
        foreach e [lrange [lsort -integer -index 0 $closed] 0 end-$MAX_KEPT] {
            $self Drop [lindex $e 1]
        }
    }

    # =====================================================================
    # The host's view and edits
    # =====================================================================

    # After records changed (theirs, ours, a snapshot): the host's view
    # moved on, told as one <Edit> when anything it sees changed.
    method Publish {sid from mine {reset 0}} {
        set s [dict get $Sessions $sid]
        set doc [dict get $s doc]
        sxe::take_touched doc
        dict set Sessions $sid doc $doc
        set new [whiteboard::Project $doc]
        # Another root is another drawing: the host starts over.
        if {[dict get $s view root] ne [dict get $new root]} { set reset 1 }
        set authors [dict filter [dict get $s authors] script {k v} {
            dict exists $new elems $k
        }]
        dict set Sessions $sid authors $authors
        if {$reset} {
            set ops [whiteboard::Diff $doc [dict create elems {} root "" rootAttrs {}] $new $authors]
        } else {
            set ops [whiteboard::Diff $doc [dict get $s view] $new $authors]
        }
        dict set Sessions $sid view $new
        if {!$reset && ![llength $ops]} { return [dict get $s rev] }
        set rev [expr {[dict get $s rev] + 1}]
        dict set Sessions $sid rev $rev
        dict set Sessions $sid updated [clock microseconds]
        set extra {}
        if {$reset} {
            lappend extra -root [dict create id [dict get $new root] attrs [dict get $new rootAttrs]]
        }
        $client emit whiteboard <Edit> -jid [dict get $s chat] -sid $sid -from $from \
            -mine $mine -rev $rev -reset $reset -ops $ops {*}$extra
        $self SaveSoon $sid
        return $rev
    }

    # The authors of elements a peer's batch made.
    method NoteAuthors {sid state from} {
        foreach e [dict getdef $state children {}] {
            if {[dict get $e tag] ne "new" || [dict getdef $e attrs type ""] ne "element"} continue
            set rid [dict getdef $e attrs rid ""]
            if {$rid ne "" && [dict exists $Sessions $sid doc records $rid]} {
                dict set Sessions $sid authors $rid $from
            }
        }
    }

    # One op of a host's `edit` applied to $docVar's records (queued as
    # edits); answers the new element's id for an add.
    method ApplyOp {docVar op} {
        upvar 1 $docVar doc
        set NS_SVG $::whiteboard::NS_SVG
        if {[catch {dict size $op}]} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: an op is no map"
        }
        set root [sxe::root $doc]
        set view [dict create root $root]
        if {$root eq "" || [whiteboard::AllowedElement [sxe::get $doc $root ns] [sxe::get $doc $root name]] ne "svg"} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: the board has no SVG root"
        }
        set kind [dict getdef $op op ""]
        switch -- $kind {
            add {
                set name [dict getdef $op name ""]
                if {![regexp $::whiteboard::NAME_RE $name]
                        || [whiteboard::AllowedElement "" $name] eq "" || $name eq "svg"} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: element $name is not allowed"
                }
                set parent [$self OpParent $view [dict getdef $op parent ""]]
                if {[sxe::depth $doc $parent] >= $::sxe::MAX_DEPTH} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: nested too deep"
                }
                set before [$self OpBefore $doc $view $parent [dict getdef $op before ""]]
                set id [dict getdef $op id ""]
                if {$id ne ""} {
                    if {![regexp $::whiteboard::ID_RE $id] || [dict exists $doc records $id]
                            || [dict exists $doc removed $id]} {
                        return -code error -errorcode {WHITEBOARD BAD_OP} \
                            "whiteboard edit: id $id is taken, was used before or is not an id"
                    }
                }
                set attrs [dict getdef $op attrs {}]
                if {[catch {dict size $attrs}]} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: attrs is no map"
                }
                dict for {k v} $attrs { whiteboard::CheckOpAttr $name $k $v }
                if {[dict getdef $op text ""] ne "" && $name ne "text"} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: only a text has text"
                }
                set w [sxe::weight_after $doc $parent $before]
                set rid [sxe::local_new doc element [dict create parent $parent weight $w \
                    ns $NS_SVG name $name] $id]
                if {$rid eq ""} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: the board is full"
                }
                set i 0
                dict for {k v} $attrs {
                    sxe::local_new doc attr [dict create parent $rid weight $i \
                        ns [whiteboard::AttrNs $k] name $k chdata $v]
                    incr i
                }
                set text [dict getdef $op text ""]
                if {$text ne ""} {
                    sxe::local_new doc text [dict create parent $rid weight 0 chdata $text]
                }
                return $rid
            }
            set {
                set id [$self OpTarget $view [dict getdef $op id ""] 1]
                set attrs [dict getdef $op attrs {}]
                if {[catch {dict size $attrs}]} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: attrs is no map"
                }
                set elem [whiteboard::NameOf $doc $id]
                dict for {k v} $attrs { whiteboard::CheckOpAttr $elem $k $v }
                set have {}
                foreach a [sxe::attrs $doc $id] {
                    dict set have [sxe::get $doc $a name] $a
                }
                dict for {k v} $attrs {
                    if {[dict exists $have $k]} {
                        if {[sxe::get $doc [dict get $have $k] chdata] ne $v} {
                            sxe::local_set doc [dict get $have $k] [dict create chdata $v]
                        }
                    } else {
                        set n [llength [sxe::attrs $doc $id]]
                        sxe::local_new doc attr [dict create parent $id weight $n \
                            ns [whiteboard::AttrNs $k] name $k chdata $v]
                    }
                }
                foreach k [dict getdef $op unset {}] {
                    if {[dict exists $have $k]} { sxe::local_remove doc [dict get $have $k] }
                }
                if {[dict exists $op text] && $elem ne "text" && [dict get $op text] ne ""} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: only a text has text"
                }
                if {[dict exists $op text] && $elem eq "text"} {
                    set texts [lmap k [sxe::children $doc $id] {
                        if {[sxe::get $doc $k type] ne "text"} continue
                        set k
                    }]
                    set text [dict get $op text]
                    if {![llength $texts]} {
                        if {$text ne ""} {
                            sxe::local_new doc text [dict create parent $id weight 0 chdata $text]
                        }
                    } else {
                        if {[sxe::get $doc [lindex $texts 0] chdata] ne $text} {
                            sxe::local_set doc [lindex $texts 0] [dict create chdata $text]
                        }
                        foreach k [lrange $texts 1 end] { sxe::local_remove doc $k }
                    }
                }
                return ""
            }
            remove {
                set id [$self OpTarget $view [dict getdef $op id ""] 0]
                sxe::local_remove doc $id
                return ""
            }
            move {
                set id [$self OpTarget $view [dict getdef $op id ""] 0]
                set parent [sxe::get $doc $id parent]
                if {[dict exists $op parent]} {
                    set parent [$self OpParent $view [dict get $op parent]]
                }
                if {[sxe::IsAncestorOrSelf $doc $id $parent]} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: $id cannot go inside itself"
                }
                if {[sxe::depth $doc $parent] + 1 + [sxe::height $doc $id] > $::sxe::MAX_DEPTH} {
                    return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: nested too deep"
                }
                set before [$self OpBefore $doc $view $parent [dict getdef $op before ""]]
                if {$before eq $id} { return "" }
                # The weight among the siblings without the moved element.
                set probe $doc
                dict unset probe kids [sxe::get $doc $id parent] $id
                set w [sxe::weight_after $probe $parent $before]
                set changes [dict create weight $w]
                if {$parent ne [sxe::get $doc $id parent]} { dict set changes parent $parent }
                sxe::local_set doc $id $changes
                return ""
            }
            default {
                return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: unknown op $kind"
            }
        }
    }

    method OpParent {view parent} {
        upvar 1 doc doc
        if {$parent eq ""} { return [dict get $view root] }
        if {![whiteboard::Visible $doc $parent] || [whiteboard::NameOf $doc $parent] ne "g"} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: no element $parent"
        }
        return $parent
    }

    method OpBefore {doc view parent before} {
        if {$before eq ""} { return "" }
        if {![whiteboard::Visible $doc $before] || [sxe::get $doc $before parent] ne $parent} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: $before is no child there"
        }
        return $before
    }

    method OpTarget {view id rootOk} {
        upvar 1 doc doc
        if {$rootOk && $id ne "" && $id eq [dict get $view root]} { return $id }
        if {![whiteboard::Visible $doc $id]} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: no element $id"
        }
        return $id
    }

    # =====================================================================
    # The wire API
    # =====================================================================

    tackymethod invite {args} {
        $self Refuse invite
        $self Load
        set chat [$self Chat [dict get $args -jid]]
        if {[$self LiveCount] >= $MAX_LIVE} {
            return -code error -errorcode {WHITEBOARD BUSY} "whiteboard invite: too many boards open"
        }
        set title [string range [dict getdef $args -title ""] 0 199]
        set doc ""
        set copy [dict getdef $args -copy_of ""]
        if {$copy ne "" } {
            set copy [$self Lookup invite -sid $copy]
            $self Drawing $copy
            # The drawing as it stands, a new session: nothing removed yet,
            # our own rids under a fresh prefix.
            set doc [sxe::deserialize [sxe::serialize [dict get $Sessions $copy doc]]]
            dict set doc removed {}
            dict set doc prefix [sxe::RandomPrefix]
            dict set doc counter 0
        } else {
            set doc [whiteboard::EmptyDoc]
        }
        set sid [NewId]
        set me [jid bare [$client cget -jid]]
        if {[string match {*\?join} $chat]} {
            set room [RoomOf $chat]
            if {[catch {$client muc is_joined -jid $room} in] || !$in} {
                return -code error -errorcode {WHITEBOARD NOT_READY} "whiteboard invite: not in $room"
            }
            $self NewSession $sid $chat muc mine 1 state open title $title sync synchronized host 1
        } elseif {[jid resource $chat] ne ""} {
            # A room occupant (Psi: direct to the occupant's full JID).
            $self NewSession $sid $chat chat mine 1 state pending title $title peer $chat host 1
        } else {
            $self NewSession $sid $chat chat mine 1 state pending title $title host 1 jmi 1
        }
        dict set Sessions $sid doc $doc
        dict set Sessions $sid view [whiteboard::Project $doc]
        dict for {rid _} [dict get $Sessions $sid view elems] {
            dict set Sessions $sid authors $rid $me
        }
        set kind [dict get $Sessions $sid kind]
        if {$kind eq "muc"} {
            $self Announce $sid
        } elseif {[dict get $Sessions $sid jmi]} {
            $client write [$self JmiMessage $chat propose $sid]
            dict set Sessions $sid timer [after [tacky_offer_timeout_ms $client] [mymethod OnRingTimeout $sid]]
        } else {
            $self SendInitiate $sid
        }
        $self EmitState $sid
        $self Publish $sid $me 1 1
        return $sid
    }

    tackymethod accept {args} {
        $self Refuse accept
        set sid [$self Lookup accept {*}$args]
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "invited"} {
            return -code error -errorcode {WHITEBOARD NOT_READY} "whiteboard accept: $sid is [dict get $s state], not an invitation"
        }
        dict set Sessions $sid state connecting
        if {[dict get $s kind] eq "muc"} {
            $self Connect $sid
        } elseif {[dict get $s held] ne ""} {
            # A session-initiate is in hand (no proposal, or it came early).
            $self SendAccept $sid
        } else {
            $client write [$self JmiMessage [dict get $s peer] proceed $sid]
            dict set Sessions $sid timer [after $SYNC_WAIT_MS [mymethod OnSyncTimeout $sid]]
        }
        $self EmitState $sid
        return ""
    }

    tackymethod decline {args} {
        set sid [$self Lookup decline {*}$args]
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "invited"} {
            return -code error -errorcode {WHITEBOARD NOT_READY} "whiteboard decline: $sid is no invitation"
        }
        if {[dict get $s kind] ne "muc"} {
            if {[dict get $s jmi]} {
                $client write [$self JmiMessage [dict get $s peer] reject $sid decline]
            }
            if {[dict get $s held] ne ""} {
                $self SendTerminate $sid decline
            }
        }
        $self Close $sid declined
        return ""
    }

    tackymethod leave {args} {
        set sid [$self Lookup leave {*}$args]
        $self Leave $sid left
        return ""
    }

    method Leave {sid reason} {
        set s [dict get $Sessions $sid]
        switch -- [dict get $s state] {
            closed { return }
            invited {
                if {[dict get $s kind] ne "muc"} {
                    if {[dict get $s jmi]} {
                        $client write [$self JmiMessage [dict get $s peer] reject $sid decline]
                    }
                    if {[dict get $s held] ne ""} { $self SendTerminate $sid decline }
                }
                $self Close $sid declined
                return
            }
        }
        if {[dict get $s kind] ne "muc"} {
            if {[dict get $s jingle]} {
                $self SendTerminate $sid success
                if {[dict get $s jmi]} {
                    $client write [$self JmiMessage [dict get $s peer] finish $sid success]
                }
            } elseif {[dict get $s jmi] && [dict get $s mine]} {
                $client write [$self JmiMessage [dict get $s chat] retract $sid cancel]
            } elseif {[dict get $s jmi]} {
                $client write [$self JmiMessage [dict get $s peer] finish $sid cancel]
            }
        }
        $self Close $sid $reason
    }

    tackymethod forget {args} {
        set sid [$self Lookup forget {*}$args]
        if {[dict get $Sessions $sid state] ne "closed"} { $self Leave $sid left }
        $self Drop $sid
        return ""
    }

    tackymethod sessions {args} {
        $self Load
        set want ""
        if {[dict getdef $args -jid ""] ne ""} { set want [$self Chat [dict get $args -jid]] }
        set rows {}
        dict for {sid s} $Sessions {
            if {$want ne "" && [dict get $s chat] ne $want} continue
            lappend rows [list [dict get $s started] [$self Public $sid]]
        }
        lmap r [lsort -integer -decreasing -index 0 $rows] { lindex $r 1 }
    }

    tackymethod document {args} {
        set sid [$self Lookup document {*}$args]
        $self Drawing $sid
        set s [dict get $Sessions $sid]
        set doc [dict get $s doc]
        set view [dict get $s view]
        set authors [dict get $s authors]
        set elements [lmap id [whiteboard::Ordered $doc $view] {
            set e [dict get $view elems $id]
            dict create id $id parent [dict get $e parent] name [dict get $e name] \
                attrs [dict get $e attrs] text [dict get $e text] \
                author [dict getdef $authors $id ""]
        }]
        dict create rev [dict get $s rev] \
            root [dict create id [dict get $view root] attrs [dict get $view rootAttrs]] \
            elements $elements
    }

    tackymethod svg {args} {
        set sid [$self Lookup svg {*}$args]
        $self Drawing $sid
        whiteboard::Svg [dict get $Sessions $sid doc] [dict get $Sessions $sid view]
    }

    tackymethod edit {args} {
        set sid [$self Lookup edit {*}$args]
        set s [dict get $Sessions $sid]
        switch -- [dict get $s state] {
            closed {
                return -code error -errorcode {WHITEBOARD CLOSED} "whiteboard edit: $sid is closed"
            }
            open {}
            default {
                return -code error -errorcode {WHITEBOARD NOT_READY} "whiteboard edit: $sid is [dict get $s state]"
            }
        }
        if {![$self MayEdit $sid 1]} {
            return -code error -errorcode {WHITEBOARD FROZEN} "whiteboard edit: $sid is frozen"
        }
        set ops [dict getdef $args -ops {}]
        if {[llength $ops] > $MAX_OPS} {
            return -code error -errorcode {WHITEBOARD BAD_OP} "whiteboard edit: more than $MAX_OPS ops"
        }
        # All or nothing: the ops go on a copy, which replaces the board
        # only when every one of them took.
        set doc [dict get $s doc]
        set ids {}
        foreach op $ops {
            set rid [$self ApplyOp doc $op]
            if {$rid ne ""} { lappend ids $rid }
        }
        set edits [sxe::take_queue doc]
        dict set Sessions $sid doc $doc
        set me [jid bare [$client cget -jid]]
        if {[dict get $s kind] eq "muc"} { set me [$self MyNick $sid] }
        foreach rid $ids { dict set Sessions $sid authors $rid $me }
        $self SendEdits $sid $edits
        set rev [$self Publish $sid $me 1]
        dict create rev $rev ids $ids
    }

    # =====================================================================
    # Payload out
    # =====================================================================

    method NextSxe {sid} {
        set n [expr {[dict get $Sessions $sid counter] + 1}]
        dict set Sessions $sid counter $n
        j sxe -ns $::whiteboard::NS_SXE -session $sid -id $n
    }

    # One <sxe/> carrying $child (connect, state-offer...) to the peer, or
    # in a room to $to (an occupant, privately) or the room.
    method SendElement {sid child {to ""}} {
        set sxe [$self NextSxe $sid]
        dict set sxe children [list $child]
        $self Ship $sid $sxe $to
    }

    # Edits as <state/>s within the payload bound, $begin first and $end
    # last, nothing interleaved.
    method SendState {sid edits {begin ""} {end ""} {to ""}} {
        set batches {}
        set cur {}
        set size 0
        if {$begin ne ""} { lappend cur $begin; incr size [EditSize $begin] }
        foreach e $edits {
            set es [EditSize $e]
            if {$size > 0 && $size + $es > $MAX_SXE_CHARS} {
                lappend batches $cur
                set cur {}
                set size 0
            }
            lappend cur $e
            incr size $es
        }
        if {$end ne ""} { lappend cur $end }
        if {[llength $cur]} { lappend batches $cur }
        set s [dict get $Sessions $sid]
        foreach b $batches {
            set sxe [$self NextSxe $sid]
            # In a room the snapshot we give names the last <sxe/> it holds:
            # ours too, as the room orders it for a joiner.
            if {[dict get $s kind] eq "muc" && $to eq ""} {
                dict set Sessions $sid last_sender \
                    [jid norm "[RoomOf [dict get $s chat]]/[$self MyNick $sid]"]
                dict set Sessions $sid last_id [dict get $sxe attrs id]
            }
            dict set sxe children [list [j state -ns $::whiteboard::NS_SXE {
                foreach e $b { j #as-is $e }
            }]]
            $self Ship $sid $sxe $to
        }
    }

    # A held <state/>'s size: its edits' (EditSize).
    proc PayloadSize {state} {
        set n 0
        foreach e [dict getdef $state children {}] { incr n [EditSize $e] }
        return $n
    }

    proc EditSize {e} {
        set n 32
        dict for {k v} [dict getdef $e attrs {}] { incr n [expr {[string length $v] + 16}] }
        return $n
    }

    method Ship {sid sxe to} {
        set s [dict get $Sessions $sid]
        set hints [list [j no-store -ns $::whiteboard::NS_HINTS]]
        if {[dict get $s kind] eq "muc"} {
            set room [RoomOf [dict get $s chat]]
            if {$to eq ""} {
                set m [j message -to $room -type groupchat -id [NewId]]
            } else {
                set m [j message -to $to -type chat -id [NewId]]
                lappend hints [j x -ns $::whiteboard::NS_MUC_USER]
            }
        } else {
            set m [j message -to [dict get $s peer] -id [NewId]]
            lappend hints [j no-copy -ns $::whiteboard::NS_HINTS]
        }
        dict set m children [list $sxe {*}$hints]
        $client write $m
    }

    # Our edits to the board's peers: in a room to the room; one-to-one
    # once the peer has the state (a host) or we have it (a joiner).
    method SendEdits {sid edits} {
        if {![llength $edits]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s kind] ne "muc"} {
            if {[dict get $s host] && ![dict get $s peer_synced]} return
            if {![dict get $s host] && [dict get $s sync] ne "synchronized"} return
            if {![$self MayEdit $sid 1]} return
        }
        $self SendState $sid $edits
    }

    method SendSnapshot {sid {to ""}} {
        set s [dict get $Sessions $sid]
        set doc [dict get $s doc]
        set begin [j document-begin -ns $::whiteboard::NS_SXE \
            -prolog [sxe::encode_prolog [dict get $doc prolog]]]
        set end [j document-end -ns $::whiteboard::NS_SXE]
        dict set end attrs [dict create last-sender [dict get $s last_sender] \
            last-id [dict get $s last_id]]
        $self SendState $sid [sxe::snapshot $doc] $begin $end $to
    }

    # =====================================================================
    # Payload in
    # =====================================================================

    # client.tcl's message chain: a message carrying <sxe xmlns=sxe:0/>
    # of a board we hold (1, claimed), else 0. One with a body is never
    # claimed: its payload is taken and the message goes on down the chain
    # to be shown, as every client without whiteboards shows it.
    method OnMessage {stanza} {
        set took [$self TakePayload $stanza]
        if {$took && [xsearch $stanza body] ne ""} { return 0 }
        return $took
    }

    # A message carried as it came (MAM results, client.tcl's mam step, and
    # carbons arrive unwrapped by then, never as a wrapper).
    method TakePayload {stanza} {
        set sxe [xsearch $stanza sxe -ns $::whiteboard::NS_SXE -get node]
        if {$sxe eq ""} { return 0 }
        set sid [xsearch $sxe -get @session]
        set from [xsearch $stanza -get @from]
        set type [xsearch $stanza -get @type]
        if {![$self Enabled]} { return 0 }
        if {![dict exists $Sessions $sid] || ![jid valid $from]} {
            # A room's payload of a board we never joined: nobody's row.
            if {$type eq "groupchat" || [xsearch $stanza x -ns $::whiteboard::NS_MUC_USER] ne ""} {
                return 1
            }
            return 0
        }
        set s [dict get $Sessions $sid]
        if {$type eq "error"} {
            if {[dict get $s kind] ne "muc" && [dict get $s state] ne "closed"
                    && [jid norm $from] eq [jid norm [dict get $s peer]]} {
                jlog inform "whiteboard $sid: the peer is gone ([xsearch $stanza error * -get tag])"
                $self Close $sid failed
            }
            return 1
        }
        if {[dict get $s state] eq "closed" || [dict get $s state] eq "invited"} { return 1 }
        if {[dict get $s kind] eq "muc"} {
            set room [RoomOf [dict get $s chat]]
            if {![jid matches-bare $from $room] || [jid resource $from] eq ""} { return 1 }
            # The room's history replayed at a join (a room that kept it
            # despite <no-store/>): over, and never applied twice.
            if {[xsearch $stanza delay -ns urn:xmpp:delay] ne ""} { return 1 }
            # Our own reflection.
            if {[jid resource $from] eq [$self MyNick $sid]} { return 1 }
            set private [expr {$type ne "groupchat"}]
            $self OnSxe $sid $sxe [jid norm $from] $private
            return 1
        }
        if {[jid norm $from] ne [jid norm [dict get $s peer]]} { return 1 }
        # A copy to a sibling device of ours is not for us.
        set to [xsearch $stanza -get @to]
        if {$to ne "" && [jid resource $to] ne "" && [jid norm $to] ne [jid norm [$client cget -jid]]} {
            return 1
        }
        $self OnSxe $sid $sxe [jid norm $from] 1
        return 1
    }

    method OnSxe {sid sxe from private} {
        set id [xsearch $sxe -get @id]
        if {$id ne ""} {
            set key "$from\n$id"
            if {[dict exists $Sessions $sid seen $key]} return
            dict set Sessions $sid seen $key 1
            # Past MAX_SEEN the newest half is kept (a dict keeps the order
            # keys came in).
            set seen [dict get $Sessions $sid seen]
            if {[dict size $seen] > $MAX_SEEN} {
                set keep [lrange [dict keys $seen] end-[expr {$MAX_SEEN / 2 - 1}] end]
                dict set Sessions $sid seen [dict filter $seen script {k v} {
                    expr {$k in $keep}
                }]
            }
        }
        foreach el [dict getdef $sxe children {}] {
            if {![dict exists $Sessions $sid]} return
            if {[dict getdef $el ns ""] ne $::whiteboard::NS_SXE} continue
            switch -- [dict get $el tag] {
                connect      { $self OnConnect $sid $from $private }
                state-offer  { $self OnStateOffer $sid $el $from $private }
                accept-state { $self OnAcceptState $sid $from $private }
                refuse-state { $self OnRefuseState $sid $from $private }
                state        { $self OnState $sid $el $from $id $private }
            }
        }
    }

    # Whether we hold the state to give: a host; in a room the board's
    # starter, or anyone synchronized once the starter no longer names it
    # (so one <connect/> costs one snapshot, not one per participant).
    method CanOffer {sid} {
        set s [dict get $Sessions $sid]
        if {[dict get $s state] ne "open"} { return 0 }
        if {[dict get $s kind] eq "muc"} {
            if {[dict get $s sync] ne "synchronized"} { return 0 }
            return [expr {[dict get $s mine] || ![$self StarterAnnounces $sid]}]
        }
        dict get $s host
    }

    # A sender's <connect/> is answered once in CONNECT_INTERVAL_MS (each
    # one costs a snapshot); 1 to answer this one.
    method ConnectAllowed {sid from} {
        if {[dict get $Sessions $sid kind] eq "muc"} { set from [$self RateKey $sid $from] }
        set now [clock milliseconds]
        set seen [dict get $Sessions $sid connects]
        if {[dict exists $seen $from] && $now - [dict get $seen $from] < $CONNECT_INTERVAL_MS} { return 0 }
        set seen [dict filter $seen script {k t} { expr {$now - $t < $CONNECT_INTERVAL_MS} }]
        dict set seen $from $now
        dict set Sessions $sid connects $seen
        return 1
    }

    # A room board's snapshot budget: what was sent in CONNECT_INTERVAL_MS
    # and one more must stay within twice its data (SNAPSHOT_MIN_BUDGET
    # at least), whoever asks under whatever nick.
    method SnapshotAllowed {sid} {
        set now [clock milliseconds]
        set chars [dict get $Sessions $sid doc chars]
        set recent [lmap e [dict get $Sessions $sid snapshots] {
            if {$now - [lindex $e 0] >= $CONNECT_INTERVAL_MS} continue
            set e
        }]
        dict set Sessions $sid snapshots $recent
        set sent 0
        foreach e $recent { incr sent [lindex $e 1] }
        expr {$sent + $chars <= max($SNAPSHOT_MIN_BUDGET, 2 * $chars)}
    }

    # Who a room occupant is for a rate: its XEP-0421 occupant id where
    # the room vouches for them, else room/nick.
    method RateKey {sid from} {
        set id [$self OccupantIdOf $sid [jid resource $from]]
        if {$id ne ""} { return "id:$id" }
        return $from
    }

    # The occupant id of $nick in the board's room, "" when the room does
    # not vouch for occupant ids (muc TrustsOccupantId) or has none for it.
    method OccupantIdOf {sid nick} {
        set room [jid norm [RoomOf [dict get $Sessions $sid chat]]]
        if {[catch {$client muc TrustsOccupantId $room} trusts] || !$trusts} { return "" }
        if {[catch {$client muc OccupantsOf $room} occs] || ![dict exists $occs $nick]} { return "" }
        dict getdef [dict get $occs $nick] occupant_id ""
    }

    # The nick the board's starter has now: by its occupant id when it was
    # taken with one (a nick change keeps it, another occupant taking the
    # old nick is not it), else the nick it started under; "" when gone.
    method StarterNick {sid} {
        set s [dict get $Sessions $sid]
        set id [dict get $s starter_id]
        if {$id eq ""} { return [dict get $s from] }
        set room [jid norm [RoomOf [dict get $s chat]]]
        if {[catch {$client muc OccupantsOf $room} occs]} { return "" }
        dict for {nick occ} $occs {
            if {[dict getdef $occ occupant_id ""] eq $id} { return $nick }
        }
        return ""
    }

    method StarterAnnounces {sid} {
        set nick [$self StarterNick $sid]
        expr {$nick ne "" && [dict exists $Sessions $sid announcers $nick]}
    }

    # The offers made in a room that are still waiting, the stale ones
    # (SYNC_WAIT_MS) forgotten.
    method LiveOffers {sid} {
        set now [clock milliseconds]
        set offers [dict filter [dict get $Sessions $sid offers] script {k t} {
            expr {$now - $t < $SYNC_WAIT_MS}
        }]
        dict set Sessions $sid offers $offers
        return $offers
    }

    method OnConnect {sid from private} {
        if {![$self CanOffer $sid]} return
        set s [dict get $Sessions $sid]
        set offer [j state-offer -ns $::whiteboard::NS_SXE {
            j description -ns $::whiteboard::NS_APP
        }]
        if {[dict get $s kind] eq "muc"} {
            # One offer waiting per occupant, MAX_OFFERS in all.
            set offers [$self LiveOffers $sid]
            if {[dict exists $offers $from] || [dict size $offers] >= $MAX_OFFERS} return
            if {![$self SnapshotAllowed $sid]} return
            if {![$self ConnectAllowed $sid $from]} return
            # A visitor may only reach us privately; anyone else's is a
            # groupchat. Either way we answer privately.
            dict set Sessions $sid offers $from [clock milliseconds]
            $self SendElement $sid $offer $from
        } else {
            if {![$self ConnectAllowed $sid $from]} return
            dict set Sessions $sid peer_synced 0
            $self SendElement $sid $offer
        }
    }

    method OnStateOffer {sid el from private} {
        set s [dict get $Sessions $sid]
        set desc [xsearch $el description -ns $::whiteboard::NS_APP -get node]
        if {[dict get $s kind] eq "muc"} {
            if {!$private} return
            # Only an occupant naming the board offers its state, the
            # board's starter first: another's offer waits STARTER_WAIT_MS
            # for the starter's (one such waits, the rest are refused).
            # A visitor's state would be no one else's: it must have voice.
            set nick [jid resource $from]
            if {[dict get $s sync] ne "connecting" || $desc eq ""
                    || ![dict exists $s announcers $nick] || ![$self RoomEditor $sid $from]} {
                $self SendElement $sid [j refuse-state -ns $::whiteboard::NS_SXE] $from
                return
            }
            set starter [$self StarterNick $sid]
            if {($starter ne "" && $nick eq $starter) || ![$self StarterAnnounces $sid]
                    || [clock milliseconds] - [dict get $s connect_at] >= $STARTER_WAIT_MS} {
                $self TakeOffer $sid $from
            } elseif {[dict get $s fallback] eq ""} {
                dict set Sessions $sid fallback $from
            } else {
                $self SendElement $sid [j refuse-state -ns $::whiteboard::NS_SXE] $from
            }
            return
        }
        if {[dict get $s sync] eq "connecting" && $desc ne "" && ![dict get $s host]} {
            dict set Sessions $sid sync receiving
            dict set Sessions $sid offered_by $from
            $self SendElement $sid [j accept-state -ns $::whiteboard::NS_SXE]
        } else {
            $self SendElement $sid [j refuse-state -ns $::whiteboard::NS_SXE]
        }
    }

    # A room joiner takes $from's offer; a waiting one of another is
    # refused.
    method TakeOffer {sid from} {
        set fallback [dict get $Sessions $sid fallback]
        dict set Sessions $sid fallback ""
        if {[dict get $Sessions $sid wait] ne ""} {
            catch {after cancel [dict get $Sessions $sid wait]}
            dict set Sessions $sid wait ""
        }
        dict set Sessions $sid sync receiving
        dict set Sessions $sid offered_by $from
        $self SendElement $sid [j accept-state -ns $::whiteboard::NS_SXE] $from
        if {$fallback ne "" && $fallback ne $from} {
            $self SendElement $sid [j refuse-state -ns $::whiteboard::NS_SXE] $fallback
        }
    }

    # The starter's offer did not come in time: the waiting one is taken.
    method OnStarterWait {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid wait ""
        set fallback [dict get $Sessions $sid fallback]
        if {[dict get $Sessions $sid sync] eq "connecting" && $fallback ne ""} {
            $self TakeOffer $sid $fallback
        }
    }

    method OnAcceptState {sid from private} {
        set s [dict get $Sessions $sid]
        if {![$self CanOffer $sid]} return
        if {[dict get $s kind] eq "muc"} {
            if {!$private || ![dict exists [$self LiveOffers $sid] $from]} return
            dict unset Sessions $sid offers $from
            # The budget again: many offers may wait, the snapshots go
            # within it (review WBR3 L-f).
            if {![$self SnapshotAllowed $sid]} return
            dict set Sessions $sid snapshots [linsert [dict get $Sessions $sid snapshots] end \
                [list [clock milliseconds] [dict get $Sessions $sid doc chars]]]
            $self SendSnapshot $sid $from
            return
        }
        # Edits made before the peer had the state ride in the snapshot.
        set doc [dict get $Sessions $sid doc]
        sxe::take_queue doc
        dict set Sessions $sid doc $doc
        $self SendSnapshot $sid
        dict set Sessions $sid peer_synced 1
    }

    method OnRefuseState {sid from private} {
        set s [dict get $Sessions $sid]
        if {[dict get $s kind] eq "muc"} {
            dict unset Sessions $sid offers $from
            return
        }
        if {[dict get $s host]} {
            jlog inform "whiteboard $sid: the peer refused the state"
            $self SendTerminate $sid failed-application
            $self Close $sid failed
        }
    }

    method OnState {sid state from id private} {
        set s [dict get $Sessions $sid]
        set kind [dict get $s kind]
        set sync [dict get $s sync]
        set who [$self Who $sid $from]
        if {$kind ne "muc" && [dict get $s host]} {
            # Edits of a peer outside the senders are ignored.
            if {[dict get $s peer_synced] && [$self MayEdit $sid 0]} {
                $self ApplyRemote $sid $state $who
            }
            return
        }
        # In a room an edit counts only from an occupant with voice (a
        # participant or moderator): a visitor's, or one from a nick not in
        # the room, is ignored by every participant alike.
        if {$kind eq "muc" && !$private && ![$self RoomEditor $sid $from]} return
        if {$sync eq "synchronized"} {
            if {$kind eq "muc" && $private} return
            if {$kind eq "muc" || [$self MayEdit $sid 0]} {
                $self ApplyRemote $sid $state $who
                if {$kind eq "muc"} {
                    dict set Sessions $sid last_sender $from
                    dict set Sessions $sid last_id $id
                }
            }
            return
        }
        if {$sync ni {connecting receiving}} return
        set doc [dict get $s doc]
        set begin [xsearch $state document-begin -ns $::whiteboard::NS_SXE -get node]
        set fromOffer [expr {$kind ne "muc" || ($private && $from eq [dict getdef $s offered_by ""])}]
        if {$sync ne "receiving" || !$fromOffer || (![dict get $doc importing] && $begin eq "")} {
            # A live edit while the state comes: held, replayed after it.
            if {$kind eq "muc" && $private} return
            set size [PayloadSize $state]
            if {[llength [dict get $s buffer]] >= $MAX_BUFFER
                    || [dict get $s buffered] + $size > $MAX_BUFFER_BYTES} {
                jlog warn "whiteboard $sid: too many edits while the state came; failed"
                $self Leave $sid failed
                return
            }
            dict set Sessions $sid buffer [linsert [dict get $Sessions $sid buffer] end \
                [list $from $id $state $who]]
            dict set Sessions $sid buffered [expr {[dict get $s buffered] + $size}]
            return
        }
        if {![dict get $doc importing]} {
            sxe::begin_import doc [sxe::decode_prolog [xsearch $begin -get @prolog]]
        }
        sxe::apply doc $state
        dict set Sessions $sid doc $doc
        set end [lindex [xsearch $state document-end -ns $::whiteboard::NS_SXE] end]
        if {$end eq ""} return
        sxe::end_import doc
        sxe::take_queue doc
        dict set Sessions $sid doc $doc
        dict set Sessions $sid authors {}
        set lastSender [xsearch $end -get @last-sender]
        set lastId [xsearch $end -get @last-id]
        set pending [dict get $Sessions $sid buffer]
        dict set Sessions $sid buffer {}
        dict set Sessions $sid buffered 0
        if {$lastId ne ""} {
            set i 0
            foreach p $pending {
                lassign $p pf pid
                if {$pid eq $lastId && [jid valid $lastSender] && [jid valid $pf]
                        && [jid norm $pf] eq [jid norm $lastSender]} {
                    set pending [lrange $pending $i+1 end]
                    break
                }
                incr i
            }
        }
        dict set Sessions $sid sync synchronized
        if {[dict get $Sessions $sid timer] ne ""} {
            catch {after cancel [dict get $Sessions $sid timer]}
            dict set Sessions $sid timer ""
        }
        dict set Sessions $sid state open
        # In a room the host learns whose state it is.
        set supplier [expr {$kind eq "muc" ? [$self Who $sid [dict getdef $s offered_by ""]] : ""}]
        $self Publish $sid $supplier 0 1
        foreach p $pending {
            lassign $p pf pid pstate pwho
            $self ApplyRemote $sid $pstate $pwho
            if {$kind eq "muc"} {
                dict set Sessions $sid last_sender $pf
                dict set Sessions $sid last_id $pid
            }
        }
        if {$kind eq "muc"} { $self Announce $sid }
        $self EmitState $sid
    }

    # Whether room occupant $from (room/nick) may edit a room's board: in
    # the room with voice, its role participant or moderator.
    method RoomEditor {sid from} {
        set room [jid norm [RoomOf [dict get $Sessions $sid chat]]]
        set nick [jid resource $from]
        if {[catch {$client muc OccupantsOf $room} occs] || ![dict exists $occs $nick]} { return 0 }
        expr {[dict getdef [dict get $occs $nick] role ""] in {participant moderator}}
    }

    # Who a payload is from as the host sees it: the peer's bare JID, a
    # room occupant's nick.
    method Who {sid from} {
        if {[dict get $Sessions $sid kind] eq "muc"} { return [jid resource $from] }
        jid bare $from
    }

    method ApplyRemote {sid state who} {
        set doc [dict get $Sessions $sid doc]
        sxe::apply doc $state
        set queued [sxe::take_queue doc]
        dict set Sessions $sid doc $doc
        $self NoteAuthors $sid $state $who
        # The XEP's removes for a removed node's children, ours to send.
        if {[llength $queued]} { $self SendEdits $sid $queued }
        $self Publish $sid $who 0
    }

    # =====================================================================
    # One-to-one: XEP-0353 and Jingle
    # =====================================================================

    method JmiMessage {to action sid {reason ""}} {
        set m [j message -to $to -type chat -id [NewId] {
            j $action -ns $::whiteboard::NS_JMI -id $sid {
                if {$action eq "propose"} {
                    j description -ns $::whiteboard::NS_APP
                }
                if {$reason ne ""} {
                    j reason -ns $::whiteboard::NS_JINGLE { j $reason }
                }
            }
            j store -ns $::whiteboard::NS_HINTS
        }]
        return $m
    }

    # calls.tcl OnMessage: whether a JMI message is a whiteboard's: a
    # proposal of the whiteboard description alone, or any action on a sid
    # of ours.
    method ClaimsJmi {action child sid from} {
        if {[dict exists $Sessions $sid] && [dict get $Sessions $sid kind] ne "muc"} { return 1 }
        # Claimed while whiteboards are off too (and dropped, OnJmi): a
        # whiteboard's proposal must never ring as a call.
        if {$action ne "propose"} { return 0 }
        set descs [xsearch $child description]
        expr {[llength $descs] == 1
            && [dict getdef [lindex $descs 0] ns ""] eq $::whiteboard::NS_APP}
    }

    method OnJmi {stanza action child sid from} {
        if {![jid valid $from]} return
        set mine [jid matches-bare $from [$client cget -jid]]
        if {$action eq "propose"} {
            if {$mine || [dict exists $Sessions $sid]} return
            # While off a proposal is claimed (never a call) and dropped
            # without a word: a <reject/> would end it on the user's other
            # devices that have boards on (review WBR2 H-A).
            if {![$self Enabled]} return
            $self OnPropose $stanza $sid $from
            return
        }
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] eq "closed"} return
        # Another device of ours answered the proposal.
        if {$mine} {
            if {[jid norm $from] ne [jid norm [$client cget -jid]]
                    && [dict get $s state] eq "invited" && $action in {proceed reject}} {
                $self Close $sid elsewhere
            }
            return
        }
        if {![jid matches-bare $from [dict get $s chat]]} return
        # Once a device of the peer's is the session's (it proposed, or
        # proceeded), only that device ends it; before that any may answer.
        if {[dict get $s peer] ne "" && [jid norm $from] ne [jid norm [dict get $s peer]]
                && $action in {reject retract finish}} return
        switch -- $action {
            ringing {}
            proceed {
                if {![dict get $s mine] || [dict get $s state] ne "pending"
                        || [jid resource $from] eq "" || [dict get $s jingle]} return
                dict set Sessions $sid peer [jid norm $from]
                $self SendInitiate $sid
            }
            reject {
                if {[dict get $s mine] && [dict get $s state] eq "pending"} {
                    $self Close $sid declined
                }
            }
            retract {
                if {![dict get $s mine] && [dict get $s state] in {invited connecting}} {
                    $self Close $sid cancelled
                }
            }
            finish {
                if {[dict get $s state] ne "closed"} { $self Close $sid ended }
            }
        }
    }

    method OnPropose {stanza sid from} {
        if {[jid resource $from] eq ""} return
        # An offline or archived proposal is over (Psi ignores spooled ones).
        if {[xsearch $stanza delay -ns urn:xmpp:delay] ne ""} return
        if {![regexp $::whiteboard::ID_RE $sid]} return
        set bare [jid norm [jid bare $from]]
        # A room's occupant proposes nothing (Psi starts a session with one
        # directly, OnInitiate): the room's JID is no contact.
        if {[$client has message] && ![catch {$client message IsKnownRoom $bare} room] && $room} return
        if {[$self Stranger $bare $stanza]} return
        if {[$self LiveCount] >= $MAX_LIVE} return
        $self Load
        $self NewSession $sid $bare chat from $bare peer [jid norm $from] jmi 1 host 0
        $client write [$self JmiMessage [jid norm $from] ringing $sid]
        dict set Sessions $sid timer [after [tacky_offer_timeout_ms $client] [mymethod OnRingTimeout $sid]]
        $self EmitInvite $sid
    }

    # The call rule (calls_from_strangers, message CallStrangerBlocked):
    # nobody outside it learns from our <ringing/> that we are here.
    method Stranger {bare stanza} {
        if {![$client has message]} { return 0 }
        if {![catch {$client message CallStrangerBlocked $bare $stanza} blocked] && $blocked} {
            $client emit message <Blocked> -from $bare -reason stranger
            return 1
        }
        return 0
    }

    method EmitInvite {sid} {
        set s [dict get $Sessions $sid]
        $client emit whiteboard <Invite> -jid [dict get $s chat] -sid $sid \
            -from [dict get $s from] -title [dict get $s title] -kind [ApiKind $s]
        $self EmitState $sid
    }

    method OnRingTimeout {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid timer ""
        set s [dict get $Sessions $sid]
        if {[dict get $s state] eq "pending"} {
            $client write [$self JmiMessage [dict get $s chat] retract $sid timeout]
            $self Close $sid timeout
        } elseif {[dict get $s state] eq "invited"} {
            $self Close $sid timeout
        }
    }

    method OnSyncTimeout {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid timer ""
        if {[dict get $Sessions $sid state] eq "connecting"} {
            jlog inform "whiteboard $sid: no state came"
            $self Leave $sid failed
        }
    }

    # The session's content; its transport's hosts the session's (the
    # initiator's) unless $hosts names others (our session-accept: our own).
    method Content {sid {withTransport 1} {hosts ""}} {
        set s [dict get $Sessions $sid]
        if {$hosts eq ""} { set hosts [dict get $s hosts] }
        j content -creator [dict get $s creator] -name [dict get $s content] \
            -senders [dict get $s senders] {
            j description -ns $::whiteboard::NS_APP
            if {$withTransport} {
                j transport -ns $::whiteboard::NS_TRANSPORT {
                    foreach h $hosts { j host -body $h }
                }
            }
        }
    }

    method SendInitiate {sid} {
        set me [$client cget -jid]
        dict set Sessions $sid initiator $me
        dict set Sessions $sid hosts [list $me]
        dict set Sessions $sid jingle 1
        if {[dict get $Sessions $sid timer] ne ""} {
            catch {after cancel [dict get $Sessions $sid timer]}
            dict set Sessions $sid timer ""
        }
        set content [$self Content $sid]
        set jingle [j jingle -ns $::whiteboard::NS_JINGLE -action session-initiate \
            -initiator $me -sid $sid { j #as-is $content }]
        $client iq request -type set -to [dict get $Sessions $sid peer] -payload $jingle \
            -command [mymethod OnInitiateAck $sid]
        dict set Sessions $sid timer [after [tacky_offer_timeout_ms $client] [mymethod OnRingTimeout $sid]]
    }

    method OnInitiateAck {sid stanza} {
        if {![dict exists $Sessions $sid]} return
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog inform "whiteboard $sid: session-initiate refused ([xsearch $stanza error * -get tag])"
            $self Close $sid failed
        }
    }

    method SendAccept {sid} {
        set s [dict get $Sessions $sid]
        set held [dict get $s held]
        dict set Sessions $sid held ""
        # The responder's transport names the responder as host
        # (WB-PROTOCOL.md 1.3).
        set content [$self Content $sid 1 [list [$client cget -jid]]]
        set jingle [j jingle -ns $::whiteboard::NS_JINGLE -action session-accept \
            -initiator [dict get $s initiator] -responder [$client cget -jid] -sid $sid {
                j #as-is $content
            }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle \
            -command [mymethod OnAcceptAck $sid]
        if {[dict get $Sessions $sid timer] ne ""} { catch {after cancel [dict get $Sessions $sid timer]} }
        dict set Sessions $sid timer [after $SYNC_WAIT_MS [mymethod OnSyncTimeout $sid]]
    }

    # Our session-accept taken: the joiner asks for the state.
    method OnAcceptAck {sid stanza} {
        if {![dict exists $Sessions $sid] || [dict get $Sessions $sid state] ne "connecting"} return
        if {[xsearch $stanza -get @type] eq "error"} {
            $self Close $sid failed
            return
        }
        $self Connect $sid
    }

    # A joiner's <connect/>: one-to-one to the host, in a room to the room.
    method Connect {sid} {
        dict set Sessions $sid sync connecting
        dict set Sessions $sid buffer {}
        dict set Sessions $sid buffered 0
        dict set Sessions $sid connect_at [clock milliseconds]
        dict set Sessions $sid fallback ""
        if {[dict get $Sessions $sid kind] eq "muc"} {
            catch {after cancel [dict get $Sessions $sid wait]}
            dict set Sessions $sid wait [after $STARTER_WAIT_MS [mymethod OnStarterWait $sid]]
        }
        $self SendElement $sid [j connect -ns $::whiteboard::NS_SXE]
        set t [dict get $Sessions $sid timer]
        if {$t ne ""} { catch {after cancel $t} }
        dict set Sessions $sid timer [after $SYNC_WAIT_MS [mymethod OnSyncTimeout $sid]]
    }

    method SendTerminate {sid reason} {
        set s [dict get $Sessions $sid]
        set to [dict get $s peer]
        if {$to eq ""} return
        set jingle [j jingle -ns $::whiteboard::NS_JINGLE -action session-terminate -sid $sid {
            j reason { j $reason }
        }]
        $client iq request -type set -to $to -payload $jingle
    }

    # calls.tcl OnJingleIq: whether a Jingle IQ is a whiteboard's: one of
    # a session we hold, or an initiate whose every content is a
    # whiteboard (one that also carries a call is the call's, and rings).
    method ClaimsJingle {jingle sid from} {
        if {[dict exists $Sessions $sid] && [dict get $Sessions $sid kind] ne "muc"
                && [dict get $Sessions $sid jingle]} { return 1 }
        # Claimed while whiteboards are off too: refused, never a call.
        if {[xsearch $jingle -get @action] ne "session-initiate"} { return 0 }
        set contents [xsearch $jingle content]
        set boards [lmap c $contents {
            if {[xsearch $c description -ns $::whiteboard::NS_APP] eq ""} continue
            set c
        }]
        expr {[llength $boards] > 0 && [llength $boards] == [llength $contents]}
    }

    method OnJingleIq {stanza jingle action sid from} {
        if {$action eq "session-initiate"} {
            $self OnInitiate $stanza $jingle $sid $from
            return
        }
        if {![dict exists $Sessions $sid] || ![jid valid $from]
                || [dict get $Sessions $sid peer] eq ""
                || [jid norm $from] ne [jid norm [dict get $Sessions $sid peer]]} {
            $self IqError $stanza unknown-session
            return
        }
        set s [dict get $Sessions $sid]
        switch -- $action {
            session-accept {
                if {![dict get $s mine] || [dict get $s state] ne "pending"} {
                    $self IqError $stanza out-of-order
                    return
                }
                set content [lindex [xsearch $jingle content] 0]
                if {$content eq "" || [xsearch $content description -ns $::whiteboard::NS_APP] eq ""
                        || [xsearch $content transport -ns $::whiteboard::NS_TRANSPORT] eq ""
                        || [xsearch $content transport -ns $::whiteboard::NS_TRANSPORT -get @encryption] ne ""} {
                    $self IqError $stanza bad-request
                    $self SendTerminate $sid failed-transport
                    $self Close $sid failed
                    return
                }
                $self AckIq $stanza
                set t [dict get $s timer]
                if {$t ne ""} { catch {after cancel $t}; dict set Sessions $sid timer "" }
                set senders [xsearch $content -get @senders]
                if {$senders in {initiator responder none}} { dict set Sessions $sid senders $senders }
                dict set Sessions $sid state open
                dict set Sessions $sid sync synchronized
                dict set Sessions $sid peer_synced 0
                $self EmitState $sid
            }
            session-terminate {
                $self AckIq $stanza
                set why [xsearch $jingle reason * -get tag]
                set reason [switch -- $why {
                    decline { string cat declined }
                    success { string cat ended }
                    busy { string cat busy }
                    cancel - timeout - expired { string cat cancelled }
                    default { string cat [expr {$why eq "" ? "ended" : "failed"}] }
                }]
                $self Close $sid $reason
            }
            content-modify {
                $self AckIq $stanza
                set senders [xsearch $jingle content -get @senders]
                if {$senders in {both initiator responder none}} {
                    dict set Sessions $sid senders $senders
                    $self EmitState $sid
                }
            }
            content-add {
                # One whiteboard per session (Iris), nothing else here.
                $self AckIq $stanza
                set refs [lmap c [xsearch $jingle content] {
                    list [expr {[xsearch $c -get @creator] eq "responder" ? "responder" : "initiator"}] \
                        [xsearch $c -get @name]
                }]
                $client iq request -type set -to [dict get $s peer] -payload \
                    [j jingle -ns $::whiteboard::NS_JINGLE -action content-reject -sid $sid {
                        foreach r $refs { j content -creator [lindex $r 0] -name [lindex $r 1] }
                        j reason { j incompatible-parameters }
                    }]
            }
            content-remove {
                $self AckIq $stanza
                $self Close $sid ended
            }
            transport-info - session-info {
                $self AckIq $stanza
            }
            transport-replace {
                # We never advertise a transport to replace ours with.
                $self AckIq $stanza
                $client iq request -type set -to [dict get $s peer] -payload \
                    [j jingle -ns $::whiteboard::NS_JINGLE -action transport-reject -sid $sid {
                        j #as-is [$self Content $sid 0]
                    }]
            }
            default {
                $self IqError $stanza feature-not-implemented
            }
        }
    }

    method OnInitiate {stanza jingle sid from} {
        if {![$self Enabled] || ![jid valid $from] || [jid resource $from] eq ""} {
            $self IqError $stanza service-unavailable
            return
        }
        set contents [xsearch $jingle content]
        set content [lindex $contents 0]
        set transport [xsearch $content transport -ns $::whiteboard::NS_TRANSPORT -get node]
        set hosts [lmap h [xsearch $transport host -gather body] {
            set h [string trim $h]
            if {$h eq "" || ![jid valid $h]} continue
            set h
        }]
        if {[llength $contents] != 1 || $transport eq "" || ![llength $hosts]
                || [xsearch $transport -get @encryption] ne ""
                || ![regexp $::whiteboard::ID_RE $sid]} {
            $self IqError $stanza bad-request
            return
        }
        set full [jid norm $from]
        set creator [expr {[xsearch $content -get @creator] eq "responder" ? "responder" : "initiator"}]
        set name [xsearch $content -get @name]
        set senders [xsearch $content -get @senders]
        if {$senders ni {both initiator responder none}} { set senders both }
        if {[dict exists $Sessions $sid]} {
            set s [dict get $Sessions $sid]
            # The session our accepted proposal asked for.
            if {[dict get $s kind] eq "muc" || [dict get $s jingle] || [dict get $s mine]
                    || [dict get $s peer] ne $full} {
                $self IqError $stanza conflict
                return
            }
            $self AckIq $stanza
            dict set Sessions $sid jingle 1
            dict set Sessions $sid initiator $full
            dict set Sessions $sid hosts $hosts
            dict set Sessions $sid content $name
            dict set Sessions $sid creator $creator
            dict set Sessions $sid senders $senders
            dict set Sessions $sid held $stanza
            if {[dict get $s state] eq "connecting"} { $self SendAccept $sid }
            return
        }
        # No proposal: a bare session-initiate (Psi's, for a room occupant
        # or a resource it was told to use).
        set bare [jid norm [jid bare $full]]
        set chat $bare
        if {[$client has muc] && ![catch {$client muc is_joined -jid $bare} in] && $in} {
            set chat $full
            # A room's occupants' own sessions: MAX_PRIVATE_INVITES_A_ROOM
            # not yet joined, outside the live bound.
            set waiting 0
            dict for {osid o} $Sessions {
                if {[dict get $o state] eq "invited" && [dict get $o kind] eq "chat"
                        && [jid resource [dict get $o chat]] ne ""
                        && [jid norm [jid bare [dict get $o chat]]] eq $bare} { incr waiting }
            }
            if {$waiting >= $MAX_PRIVATE_INVITES_A_ROOM} {
                $self IqError $stanza resource-constraint
                return
            }
        } elseif {[$self Stranger $bare $stanza]} {
            $self IqError $stanza service-unavailable
            return
        }
        if {[$self LiveCount] >= $MAX_LIVE} {
            $self IqError $stanza resource-constraint
            return
        }
        $self Load
        $self AckIq $stanza
        $self NewSession $sid $chat chat from [expr {$chat eq $bare ? $bare : [jid resource $full]}] \
            peer $full jingle 1 initiator $full hosts $hosts content $name creator $creator \
            senders $senders held $stanza
        dict set Sessions $sid timer [after [tacky_offer_timeout_ms $client] [mymethod OnRingTimeout $sid]]
        $self EmitInvite $sid
    }

    method AckIq {stanza} {
        lassign [xsearch $stanza -get {@from @id}] from id
        set a [list -type result -id $id]
        if {$from ne ""} { lappend a -to $from }
        $client write [j iq {*}$a]
    }

    typevariable JINGLE_ERRORS {
        out-of-order     {unexpected-request wait}
        unknown-session  {item-not-found cancel}
    }

    method IqError {stanza condition} {
        set jcond ""
        set type [expr {$condition eq "resource-constraint" ? "wait" : "cancel"}]
        if {[dict exists $JINGLE_ERRORS $condition]} {
            set jcond $condition
            lassign [dict get $JINGLE_ERRORS $condition] condition type
        }
        set payload [j error -type $type {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$jcond ne ""} { j $jcond -ns urn:xmpp:jingle:errors:1 }
        }]
        $client iq respond -type error -for $stanza -payload $payload
    }

    # A fresh stream: our full JID may be another, no session survives.
    # A room's board too: the room is joined again on a fresh stream, and
    # the board's presence and sync with it are gone.
    method OnFreshStream {args} {
        dict for {sid s} $Sessions {
            if {[dict get $s state] ne "closed"} { $self Close $sid failed }
        }
    }

    # =====================================================================
    # Rooms
    # =====================================================================

    method MyNick {sid} {
        set room [RoomOf [dict get $Sessions $sid chat]]
        if {[catch {$client muc my_nick -jid $room} nick]} { return "" }
        return $nick
    }

    # Our presence in the room names the board while we are on it.
    method Announce {sid} {
        set s [dict get $Sessions $sid]
        set node [j sxe -ns $::whiteboard::NS_SXE -session $sid -name [dict get $s title] {
            j description -ns $::whiteboard::NS_APP
        }]
        catch {$client muc SetPresenceExtension [RoomOf [dict get $s chat]] whiteboard:$sid [list $node]}
    }

    # Every available presence of a room (muc:presence): the boards an
    # occupant names.
    method OnRoomPresence {args} {
        if {![$self Enabled]} return
        set room [jid norm [dict get $args -jid]]
        set nick [dict get $args -nick]
        set chat ${room}?join
        if {[dict get $args -self]} {
            $self OnOwnRole $chat
            return
        }
        set stanza [dict get $args -stanza]
        set named {}
        foreach node [xsearch $stanza sxe -ns $::whiteboard::NS_SXE] {
            set sid [xsearch $node -get @session]
            if {![regexp $::whiteboard::ID_RE $sid]} continue
            # A board of another kind is not ours to show.
            set d [xsearch $node description -get ns]
            if {$d ne "" && $d ne $::whiteboard::NS_APP} continue
            dict set named $sid [string range [xsearch $node -get @name] 0 199]
        }
        # One board an occupant (the first it names).
        if {[dict size $named] > 1} { set named [dict create {*}[lrange $named 0 1]] }
        dict for {sid title} $named {
            if {[dict exists $Sessions $sid]} {
                set s [dict get $Sessions $sid]
                if {[dict get $s chat] ne $chat} continue
                dict set Sessions $sid announcers $nick 1
                continue
            }
            $self Load
            if {[dict exists $Sessions $sid]} continue
            if {![$self RoomInviteAllowed $chat $room/$nick]} continue
            $self NewSession $sid $chat muc from $nick title $title announcers [dict create $nick 1]
            set oid ""
            catch {
                if {[$client muc TrustsOccupantId $room]} {
                    set oid [dict getdef [dict get [$client muc OccupantsOf $room] $nick] occupant_id ""]
                }
            }
            dict set Sessions $sid starter_id $oid
            $self EmitInvite $sid
        }
        # Boards this occupant named before and no longer does.
        dict for {sid s} $Sessions {
            if {[dict get $s chat] ne $chat || [dict exists $named $sid]} continue
            if {[dict exists $s announcers $nick]} { $self Unannounced $sid $nick }
        }
    }

    # Whether occupant $who's presence may make a new invitation in $chat:
    # the room has fewer than MAX_ROOM_INVITES_A_ROOM, all rooms fewer than
    # MAX_ROOM_INVITES (the ones there are kept: a nick naming fresh boards
    # never pushes a room's real invitation out), and the occupant made
    # none in INVITE_INTERVAL_MS (by its occupant id where the room has
    # one).
    method RoomInviteAllowed {chat who} {
        set inRoom 0
        set all 0
        dict for {sid s} $Sessions {
            if {[dict get $s kind] ne "muc" || [dict get $s state] ne "invited"} continue
            incr all
            if {[dict get $s chat] eq $chat} { incr inRoom }
        }
        if {$inRoom >= $MAX_ROOM_INVITES_A_ROOM || $all >= $MAX_ROOM_INVITES} { return 0 }
        set key $who
        set room [jid bare $who]
        catch {
            if {[$client muc TrustsOccupantId $room]} {
                set id [dict getdef [dict get [$client muc OccupantsOf $room] [jid resource $who]] occupant_id ""]
                if {$id ne ""} { set key "$room id:$id" }
            }
        }
        set now [clock milliseconds]
        set InviteTimes [dict filter $InviteTimes script {k t} { expr {$now - $t < $INVITE_INTERVAL_MS} }]
        if {[dict exists $InviteTimes $key]} { return 0 }
        dict set InviteTimes $key $now
        return 1
    }

    # Our own room presence: a board there whose editability changed (our
    # role: a visitor's edits nobody takes) is told again.
    method OnOwnRole {chat} {
        dict for {sid s} $Sessions {
            if {[dict get $s chat] ne $chat || [dict get $s state] ne "open"} continue
            set e [$self MayEdit $sid 1]
            if {$e ne [dict get $s self_editable]} {
                dict set Sessions $sid self_editable $e
                $self EmitState $sid
            }
        }
    }

    method Unannounced {sid nick} {
        dict unset Sessions $sid announcers $nick
        set s [dict get $Sessions $sid]
        if {[dict size [dict get $s announcers]] == 0 && [dict get $s state] in {invited connecting}} {
            $self Close $sid ended
        }
    }

    method OnOccupantGone {args} {
        set room [jid norm [dict get $args -jid]]
        set nick [dict getdef $args -nick ""]
        set chat ${room}?join
        dict for {sid s} $Sessions {
            if {[dict get $s chat] eq $chat && [dict exists $s announcers $nick]} {
                $self Unannounced $sid $nick
            }
        }
    }

    method OnRoomLeft {args} {
        set chat "[jid norm [dict get $args -jid]]?join"
        dict for {sid s} $Sessions {
            if {[dict get $s chat] eq $chat && [dict get $s state] ne "closed"} {
                $self Close $sid ended
            }
        }
    }
}
