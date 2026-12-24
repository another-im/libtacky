# share.tcl - `::tacky::xmpp::share::*`: the files a message shares, read from
# its node and written into one, with no client, no store and no transfer:
# XEP-0447 with XEP-0446's metadata, XEP-0385 (SIMS), XEP-0066, and the
# sticker of XEP-0449.
#
#   ::tacky::xmpp::share::read NODE ?-schemes {https http}?   -> {FILE ..}
#       What the message NODE shares: its XEP-0447 shares; when it has none,
#       its XEP-0385 ones; when none either, its XEP-0066 addresses (but a
#       meeting's, XEP-0483). So a file that is said three times over, as
#       senders do for older readers, is one. FILE is a dict that has only
#       the keys that were said and are sound:
#         url          the first source whose scheme is among -schemes
#         encrypted    1: a XEP-0448 share with no other source (no url)
#         name mime desc    texts, trimmed; mime one that is type/subtype
#         size         bytes
#         width height pixels (the <dimensions/> of older XEP-0446 too)
#         duration     milliseconds
#         hashes       {{ALGO BASE64} ..}, one of an algorithm
#         id           XEP-0447's
#         disposition  inline | attachment
#         animation    1: https://ns.another.im/animation/0
#         sticker      {?pack P? ?jid J? ?node N?}: the message is this sticker
#       With aesgcm among -schemes an address of XEP-0454 counts, and a body
#       that is nothing but one is a file too. A share with nothing to fetch
#       that is not `encrypted` is left out. At most FILES_MAX files.
#       Nothing is fetched, no name is made up for a file without one, and
#       which hosts may be asked is the caller's to say: every word here is a
#       stranger's.
#   ::tacky::xmpp::share::nodes FILE ?-id I? ?-sources 0|1? ?-oob 0|1?
#       ?-sticker STICKER? ?-fallback whole|none|{START END}?   -> {NODE ..}
#       The elements that share FILE (read's dict; `url` is needed unless
#       -sources is 0): the <file-sharing/>; with -oob 1 (the default for a
#       file with sources) XEP-0066's <x/> before it; with -sticker, which may
#       be {}, the <sticker/>; and XEP-0428's <fallback/> for the share, and
#       for the sticker, over the whole body (the default), a range of it, or
#       none. Without a `disposition` a picture and a sticker are inline.
#   ::tacky::xmpp::share::node FILE ?-id I? ?-sources NODES? ?-thumbnails NODES?
#       ?-dimensions 0|1?   -> the <file-sharing/> alone, with the <sources/>
#       given in place of the url's ({} for none), and with the <dimensions/>
#       XEP-0449 shows in place of <width/> and <height/>
#   ::tacky::xmpp::share::metadata FILENODE  -> what a <file/> says, XEP-0446's
#       or the XEP-0234 one of SIMS: read's keys name .. animation, and
#       `date` as it is written. The numbers are checked, the texts are as
#       they came, unbounded and untrimmed.
#   ::tacky::xmpp::share::hashes NODE        -> the {ALGO BASE64} pairs of its
#       XEP-0300 <hash/> children, the first of an algorithm
#   ::tacky::xmpp::share::mime V             -> V when it is type/subtype, else ""

namespace eval ::tacky::xmpp::share {
    variable SFS urn:xmpp:sfs:0
    variable META urn:xmpp:file:metadata:0
    variable SIMS urn:xmpp:sims:1
    variable OOB jabber:x:oob
    variable URLDATA http://jabber.org/protocol/url-data
    variable ESFS urn:xmpp:esfs:0
    variable HASHES urn:xmpp:hashes:2
    variable STICKERS urn:xmpp:stickers:0
    variable FALLBACK urn:xmpp:fallback:0
    variable ANIMATION https://ns.another.im/animation/0
    # What `read` takes of a stranger's message.
    variable FILES_MAX 64
    variable SOURCES_MAX 16
    variable HASHES_MAX 16
    variable URL_MAX 8192
    variable TEXT_MAX 4096
    variable PIXELS_MAX 999999
}

# -- reading ------------------------------------------------------------------------

proc ::tacky::xmpp::share::read {node args} {
    variable FILES_MAX
    set schemes {https http}
    foreach {k v} $args {
        if {$k ne "-schemes"} { error "unknown option $k: should be \"share::read NODE ?-schemes LIST?\"" }
        set schemes [lmap s $v { string tolower $s }]
    }
    set files [Shares $node $schemes]
    if {![llength $files]} { set files [Sims $node $schemes] }
    if {![llength $files]} { set files [Oob $node $schemes] }
    if {![llength $files] && "aesgcm" in $schemes} {
        set url [Url [xsearch $node body -get body] aesgcm]
        if {$url ne ""} { set files [list [dict create url $url]] }
    }
    return $files
}

proc ::tacky::xmpp::share::Shares {node schemes} {
    variable SFS
    variable URLDATA
    variable ESFS
    variable STICKERS
    variable FILES_MAX
    variable SOURCES_MAX
    set files {}
    foreach fs [xsearch $node file-sharing -ns $SFS] {
        if {[llength $files] >= $FILES_MAX} break
        set url ""
        foreach target [lrange [xsearch $fs sources url-data -ns $URLDATA -gather @target] 0 $SOURCES_MAX-1] {
            if {[set url [Url $target $schemes]] ne ""} break
        }
        if {$url eq "" && ![llength [xsearch $fs sources encrypted -ns $ESFS]]} continue
        set f [expr {$url ne "" ? [dict create url $url] : [dict create encrypted 1]}]
        set f [dict merge $f [Said [lindex [xsearch $fs file] 0]]]
        set id [xsearch $fs -get @id]
        if {$id ne "" && [string length $id] <= 1024} { dict set f id $id }
        set disposition [xsearch $fs -get @disposition]
        if {$disposition in {inline attachment}} { dict set f disposition $disposition }
        lappend files $f
    }
    # One share is the sticker, the first.
    set sticker [lindex [xsearch $node sticker -ns $STICKERS] 0]
    if {$sticker ne "" && [llength $files]} { lset files 0 [dict replace [lindex $files 0] sticker [Sticker $sticker]] }
    return $files
}

proc ::tacky::xmpp::share::Sims {node schemes} {
    variable SIMS
    variable FILES_MAX
    variable SOURCES_MAX
    set files {}
    foreach ms [lrange [xsearch $node reference -ns urn:xmpp:reference:0 media-sharing -ns $SIMS] 0 $FILES_MAX-1] {
        foreach uri [lrange [xsearch $ms sources reference -gather @uri] 0 $SOURCES_MAX-1] {
            set url [Url $uri $schemes]
            if {$url eq ""} continue
            lappend files [dict merge [dict create url $url] [Said [lindex [xsearch $ms file] 0]]]
            break
        }
    }
    return $files
}

proc ::tacky::xmpp::share::Oob {node schemes} {
    variable OOB
    variable FILES_MAX
    set meetings [lmap u [xsearch $node invite -ns urn:xmpp:call-invites:0 \
        external -ns urn:xmpp:call-invites:0 -gather @uri] { string trim $u }]
    set files {}
    foreach u [lrange [xsearch $node x -ns $OOB url -gather body] 0 $FILES_MAX-1] {
        set url [Url $u $schemes]
        if {$url ne "" && $url ni $meetings} { lappend files [dict create url $url] }
    }
    return $files
}

# U when it is an address of one of SCHEMES that a request can be made of.
proc ::tacky::xmpp::share::Url {u schemes} {
    variable URL_MAX
    if {[string length $u] > $URL_MAX} { return "" }
    set u [string trim $u]
    if {![regexp {^([A-Za-z][A-Za-z0-9+.-]*)://[^\s/?#\x00-\x1f\x7f][^\s\x00-\x1f\x7f]*$} $u -> scheme]
            || [string tolower $scheme] ni $schemes} {
        return ""
    }
    return $u
}

# A <file/>'s metadata as `read` gives it: trimmed, within bounds.
proc ::tacky::xmpp::share::Said {file} {
    variable TEXT_MAX
    variable HASHES_MAX
    set f [metadata $file]
    dict unset f date
    foreach k {name desc} {
        if {![dict exists $f $k]} continue
        set v [string trim [string range [dict get $f $k] 0 $TEXT_MAX-1]]
        if {$v eq ""} { dict unset f $k } else { dict set f $k $v }
    }
    if {[dict exists $f mime]} {
        set v [mime [dict get $f mime]]
        if {$v eq ""} { dict unset f mime } else { dict set f mime $v }
    }
    if {[dict exists $f hashes]} {
        set pairs [lmap p [lrange [dict get $f hashes] 0 $HASHES_MAX-1] {
            if {[string length $p] > 256 || ![regexp {^[A-Za-z0-9+/]+={0,2}$} [lindex $p 1]]} continue
            set p
        }]
        if {[llength $pairs]} { dict set f hashes $pairs } else { dict unset f hashes }
    }
    return $f
}

proc ::tacky::xmpp::share::Sticker {node} {
    set s {}
    foreach k {pack jid node} {
        set v [string trim [xsearch $node -get @$k]]
        if {$v eq "" || [string length $v] > 3071 || ($k eq "jid" && ![jid valid $v])} continue
        dict set s $k $v
    }
    return $s
}

proc ::tacky::xmpp::share::mime {v} {
    set v [string trim [string range $v 0 1023]]
    if {[regexp {^[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}$} $v]} { return $v }
    return ""
}

proc ::tacky::xmpp::share::metadata {file} {
    variable ANIMATION
    variable PIXELS_MAX
    set f {}
    if {$file eq ""} { return $f }
    foreach {k tag} {name name mime media-type desc desc date date} {
        set v [xsearch $file $tag -get body]
        if {$v ne ""} { dict set f $k $v }
    }
    set size [::tacky::xmpp::uint [string trim [xsearch $file size -get body]]]
    if {$size ne ""} { dict set f size $size }
    foreach {k tag max} [list width width $PIXELS_MAX height height $PIXELS_MAX duration length 9223372036854775807] {
        set v [::tacky::xmpp::uint [string trim [xsearch $file $tag -get body]] $max]
        if {$v ni {"" 0}} { dict set f $k $v }
    }
    # XEP-0446 before 0.2, and XEP-0449's examples: <dimensions>WxH</...>.
    if {[regexp {^\s*([0-9]{1,6})x([0-9]{1,6})\s*$} [xsearch $file dimensions -get body] -> w h]} {
        lassign [list [::tacky::xmpp::uint $w] [::tacky::xmpp::uint $h]] w h
        if {$w && $h} { set f [dict merge [dict create width $w height $h] $f] }
    }
    set hashes [hashes $file]
    if {[llength $hashes]} { dict set f hashes $hashes }
    if {[llength [xsearch $file animation -ns $ANIMATION]]} { dict set f animation 1 }
    return $f
}

proc ::tacky::xmpp::share::hashes {node} {
    variable HASHES
    set out {}
    # A share with no <file/> (a peer's, malformed) has no hashes.
    if {$node eq ""} { return $out }
    foreach h [xsearch $node hash -ns $HASHES] {
        set algo [string tolower [xsearch $h -get @algo]]
        set value [string trim [xsearch $h -get body]]
        if {$algo eq "" || $value eq "" || [dict exists $out $algo]} continue
        dict set out $algo $value
    }
    set pairs {}
    dict for {algo value} $out { lappend pairs [list $algo $value] }
    return $pairs
}

# -- writing ------------------------------------------------------------------------

proc ::tacky::xmpp::share::nodes {file args} {
    variable SFS
    variable OOB
    variable STICKERS
    variable FALLBACK
    set o [dict create -id "" -sources 1 -oob "" -fallback whole]
    foreach {k v} $args {
        if {$k ni {-id -sources -oob -sticker -fallback}} { error "unknown option $k" }
        dict set o $k $v
    }
    set url [dict getdef $file url ""]
    if {[dict get $o -sources] && $url eq ""} { error "a file shared with its sources needs a url" }
    if {[dict get $o -oob] eq ""} { dict set o -oob [expr {[dict get $o -sources] ? 1 : 0}] }
    set how [list -id [dict get $o -id]]
    if {![dict get $o -sources]} { lappend how -sources {} }
    set out {}
    if {[dict get $o -oob]} {
        if {$url eq ""} { error "-oob needs a url" }
        lappend out [j x -ns $OOB {
            j url -body $url
            if {[dict exists $o -sticker] && [dict getdef $file desc ""] ne ""} { j desc -body [dict get $file desc] }
        }]
    }
    set features [list $SFS]
    if {[dict exists $o -sticker]} {
        set attrs {}
        foreach k {pack jid node} {
            set v [dict getdef [dict get $o -sticker] $k ""]
            if {$v ne ""} { lappend attrs -$k $v }
        }
        lappend out [j sticker -ns $STICKERS {*}$attrs]
        lappend features $STICKERS
        lappend how -dimensions 1
        if {![dict exists $file disposition]} { dict set file disposition inline }
    }
    lappend out [node $file {*}$how]
    set range [dict get $o -fallback]
    if {$range eq "none"} { return $out }
    if {$range eq "whole"} {
        set body [j body]
    } elseif {[llength $range] == 2 && [::tacky::xmpp::uint [lindex $range 0]] ne ""
            && [::tacky::xmpp::uint [lindex $range 1]] ne ""} {
        set body [j body -start [lindex $range 0] -end [lindex $range 1]]
    } else {
        error "-fallback must be whole, none or {START END}, not \"$range\""
    }
    foreach feature $features { lappend out [j fallback -ns $FALLBACK -for $feature { j #as-is $body }] }
    return $out
}

proc ::tacky::xmpp::share::node {file args} {
    variable SFS
    variable META
    variable HASHES
    variable URLDATA
    variable ANIMATION
    set o [dict create -id "" -thumbnails {} -dimensions 0]
    foreach {k v} $args {
        if {$k ni {-id -sources -thumbnails -dimensions}} { error "unknown option $k" }
        dict set o $k $v
    }
    if {[dict exists $o -sources]} {
        set sources [dict get $o -sources]
    } else {
        set sources [list [j url-data -ns $URLDATA -target [dict get $file url]]]
    }
    set disposition [dict getdef $file disposition \
        [expr {[string match -nocase image/* [dict getdef $file mime ""]] ? "inline" : "attachment"}]]
    set attrs [expr {$disposition eq "" ? {} : [list -disposition $disposition]}]
    if {[dict get $o -id] ne ""} { lappend attrs -id [dict get $o -id] }
    set w [Number $file width]
    set h [Number $file height]
    set size [::tacky::xmpp::uint [dict getdef $file size ""]]
    return [j file-sharing -ns $SFS {*}$attrs {
        j file -ns $META {
            if {[dict getdef $file mime ""] ne ""} { j media-type -body [dict get $file mime] }
            if {[dict getdef $file name ""] ne ""} { j name -body [dict get $file name] }
            if {[dict getdef $file date ""] ne ""} { j date -body [dict get $file date] }
            if {[dict getdef $file desc ""] ne ""} { j desc -body [dict get $file desc] }
            if {![dict get $o -dimensions]} {
                if {$w ne ""} { j width -body $w }
                if {$h ne ""} { j height -body $h }
            }
            if {$size ne ""} { j size -body $size }
            if {[dict get $o -dimensions] && $w ne "" && $h ne ""} { j dimensions -body ${w}x$h }
            if {[set ms [Number $file duration]] ne ""} { j length -body $ms }
            foreach pair [dict getdef $file hashes {}] {
                j hash -ns $HASHES -algo [lindex $pair 0] -body [lindex $pair 1]
            }
            foreach n [dict get $o -thumbnails] { j #as-is $n }
            if {[dict getdef $file animation 0]} { j animation -ns $ANIMATION }
        }
        if {[llength $sources]} {
            j sources { foreach n $sources { j #as-is $n } }
        }
    }]
}

# FILE's positive number KEY, "" for none.
proc ::tacky::xmpp::share::Number {file key} {
    set v [::tacky::xmpp::uint [dict getdef $file $key ""]]
    if {$v eq "0"} { return "" }
    return $v
}
