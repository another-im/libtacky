# XEP-0514 Emoji Markup, version 0.1.1 (2026-06-02): a skeleton since 1.1.6,
# sent and read since 1.1.9.
#
# A custom emoji is a XEP-0394 <span/> of the body (start and end; equal
# ones insert at that index) holding an <emoji xmlns='urn:xmpp:markup:emoji:0'
# name=..> with one or more XEP-0300 hashes, which name the picture among
# the message's XEP-0447 <file-sharing/> elements (XEP-0385 <media-sharing/>
# is not read). The text the span covers (a :shortcode:, or a Unicode emoji)
# is what a reader without the XEP shows.
#
# How the message module uses it (message.tcl):
#   - `message send -custom_emoji {..}`: each entry names a sticker of a
#     held pack (pack_id, sticker_id: XEP-0449 packs are where custom emoji
#     come from, as the XEP allows) or the picture itself (algo, hash, url,
#     ...); the <markup/> and one <file-sharing/> per picture are content
#     (inside an OMEMO 2 envelope, dropped under the legacy profile, whose
#     reader gets the text), and the row keeps them in its spans column as
#     {kind emoji ..} entries (`spans`, below), so a retry or a scheduled
#     send builds them again.
#   - received (ParseMessage, and a correction): `read` takes the emoji
#     whose span fits the body kept, the shares their hashes name are no
#     attachments of the row (`strip`), and the file module is told what
#     each picture hashes to under its url and sender (ExpectHashes), so the
#     host's fetch of it through `http download -auto 1 -sticker 1 -from
#     SENDER` (https, public addresses only, 512 KiB, a body that does not
#     hash to it refused) is judged as a sticker's is. Nothing is fetched
#     here.
#   - the row's `custom_emoji` (messagestore RowToDict, `host`).
# urn:xmpp:markup:emoji:0 is advertised.
#
# Public procs:
#   emojimarkup::markup spans       -> <markup xmlns='urn:xmpp:markup:0'/> of
#                                      the spans, each {begin B end E name N
#                                      hashes {ALGO BASE64 ..}}
#   emojimarkup::file_sharing file  -> <file-sharing xmlns='urn:xmpp:sfs:0'/>
#                                      of {id I media_type M name N size S
#                                      width W height H hashes {..} url U}
#                                      (empty fields left out)
#   emojimarkup::parse msgNode      -> the message's custom emoji in body
#                                      order, each {begin B end E name N
#                                      hashes {ALGO BASE64 ..} file F}, F the
#                                      matching file-sharing's dict as
#                                      file_sharing takes it, "" when none
#                                      matches; at most 64
#   emojimarkup::read msgNode body fbRanges
#                                   -> the emoji as a row keeps them, offsets
#                                      moved past the stripped fallback ranges
#                                      of the body as sent: {kind emoji begin B
#                                      end E name N hashes {ALGO BASE64 ..} url
#                                      U media_type M size S width W height H},
#                                      hashes and metadata the matching file's
#                                      (the emoji's own hashes, url "", when
#                                      none matches), url https only
#   emojimarkup::strip msgNode      -> msgNode without the <file-sharing/>s
#                                      an emoji names
#   emojimarkup::nodes spans shift  -> the <markup/> and <file-sharing/>s of
#                                      a row's emoji entries (kind emoji), their
#                                      offsets moved by shift (a reply's quote)
#   emojimarkup::host span          -> a row's entry as Message.custom_emoji
#                                      has it (CustomEmoji)

namespace eval emojimarkup {
    variable NS_MARKUP urn:xmpp:markup:0
    variable NS urn:xmpp:markup:emoji:0
    variable NS_HASH urn:xmpp:hashes:2
    variable NS_SFS urn:xmpp:sfs:0
    variable NS_FILE urn:xmpp:file:metadata:0
    variable NS_URL http://jabber.org/protocol/url-data
    variable MAX 64
}

proc emojimarkup::Hashes {hashes} {
    variable NS_HASH
    set out {}
    foreach {algo value} $hashes {
        lappend out [j hash -ns $NS_HASH -algo $algo -body $value]
    }
    return $out
}

proc emojimarkup::markup {spans} {
    variable NS_MARKUP
    variable NS
    set markup [j markup -ns $NS_MARKUP]
    foreach s $spans {
        set b [dict get $s begin]
        set e [dict get $s end]
        if {![string is entier -strict $b] || ![string is entier -strict $e]
                || $b < 0 || $e < $b} {
            error "emoji span must have 0 <= begin <= end: $b $e"
        }
        if {![llength [dict getdef $s hashes {}]]} {
            error "an emoji names its picture by at least one hash"
        }
        set emoji [j emoji -ns $NS]
        if {[dict getdef $s name ""] ne ""} { dict set emoji attrs name [dict get $s name] }
        dict set emoji children [Hashes [dict get $s hashes]]
        set span [j span -ns $NS_MARKUP -start $b -end $e]
        dict lappend span children $emoji
        dict lappend markup children $span
    }
    return $markup
}

proc emojimarkup::file_sharing {file} {
    variable NS_SFS
    variable NS_FILE
    variable NS_URL
    set fs [j file-sharing -ns $NS_SFS]
    if {[dict getdef $file id ""] ne ""} { dict set fs attrs id [dict get $file id] }
    set meta [j file -ns $NS_FILE]
    foreach {key tag} {media_type media-type name name size size width width height height} {
        set v [dict getdef $file $key ""]
        if {$v ne ""} { dict lappend meta children [j $tag -ns $NS_FILE -body $v] }
    }
    dict lappend meta children {*}[Hashes [dict getdef $file hashes {}]]
    dict lappend fs children $meta
    set sources [j sources -ns $NS_SFS]
    if {[dict getdef $file url ""] ne ""} {
        dict lappend sources children [j url-data -ns $NS_URL -target [dict get $file url]]
    }
    dict lappend fs children $sources
    return $fs
}

# A <hash/> list's {ALGO BASE64 ...}.
proc emojimarkup::ReadHashes {node} {
    variable NS_HASH
    set out {}
    foreach h [dict getdef $node children {}] {
        if {[dict get $h tag] ne "hash" || [dict get $h ns] ne $NS_HASH} continue
        set algo [dict getdef [dict get $h attrs] algo ""]
        set value [string trim [dict get $h body]]
        if {$algo eq "" || $value eq ""} continue
        lappend out $algo $value
    }
    return $out
}

# The message's XEP-0447 files, as file_sharing takes them.
proc emojimarkup::Files {msgNode} {
    variable NS_SFS
    variable NS_FILE
    variable NS_URL
    set out {}
    foreach fs [dict getdef $msgNode children {}] {
        if {[dict get $fs tag] ne "file-sharing" || [dict get $fs ns] ne $NS_SFS} continue
        set file [dict create id [dict getdef [dict get $fs attrs] id ""] \
            media_type "" name "" size "" width "" height "" hashes {} url ""]
        foreach child [dict getdef $fs children {}] {
            set tag [dict get $child tag]
            if {$tag eq "file" && [dict get $child ns] eq $NS_FILE} {
                foreach m [dict getdef $child children {}] {
                    if {[dict get $m ns] ne $NS_FILE} continue
                    switch -- [dict get $m tag] {
                        media-type { dict set file media_type [string trim [dict get $m body]] }
                        name - size - width - height {
                            dict set file [dict get $m tag] [string trim [dict get $m body]]
                        }
                        dimensions {
                            # XEP-0446's WxH, as XEP-0449's examples write it.
                            if {[regexp {^\s*([0-9]+)x([0-9]+)\s*$} [dict get $m body] -> w h]} {
                                dict set file width $w
                                dict set file height $h
                            }
                        }
                    }
                }
                dict set file hashes [ReadHashes $child]
            } elseif {$tag eq "sources" && [dict get $child ns] eq $NS_SFS} {
                foreach src [dict getdef $child children {}] {
                    if {[dict get $src tag] eq "url-data" && [dict get $src ns] eq $NS_URL} {
                        dict set file url [dict getdef [dict get $src attrs] target ""]
                        break
                    }
                }
            }
        }
        lappend out $file
    }
    return $out
}

proc emojimarkup::parse {msgNode} {
    variable NS_MARKUP
    variable NS
    variable MAX
    set files [Files $msgNode]
    set out {}
    foreach markup [dict getdef $msgNode children {}] {
        if {[dict get $markup tag] ne "markup" || [dict get $markup ns] ne $NS_MARKUP} continue
        foreach span [dict getdef $markup children {}] {
            if {[dict get $span tag] ne "span"} continue
            set b [content::markup_attr $span start]
            set e [content::markup_attr $span end]
            if {![string is entier -strict $b] || ![string is entier -strict $e]
                    || $b < 0 || $e < $b} continue
            foreach emoji [dict getdef $span children {}] {
                if {[dict get $emoji tag] ne "emoji" || [dict get $emoji ns] ne $NS} continue
                set hashes [ReadHashes $emoji]
                if {![llength $hashes]} continue
                set match ""
                foreach f $files {
                    foreach {algo value} $hashes {
                        if {[dict exists [dict get $f hashes] $algo]
                                && [dict get $f hashes $algo] eq $value} {
                            set match $f
                            break
                        }
                    }
                    if {$match ne ""} break
                }
                lappend out [dict create begin [expr {$b}] end [expr {$e}] \
                    name [dict getdef [dict get $emoji attrs] name ""] \
                    hashes $hashes file $match]
                if {[llength $out] >= $MAX} { return $out }
                break
            }
        }
    }
    return $out
}

# A name as kept: no control characters, 100 characters at most.
proc emojimarkup::Name {name} {
    string range [regsub -all {[\u0000-\u001f\u007f-\u009f]} [string trim $name] ""] 0 99
}

proc emojimarkup::Int {v} {
    expr {[string is entier -strict $v] && $v >= 0 && $v < 2**53 ? $v : 0}
}

proc emojimarkup::read {msgNode body fbRanges} {
    set kept [string length [reply::strip_ranges $body $fbRanges]]
    set out {}
    foreach e [parse $msgNode] {
        set b [dict get $e begin]
        set end [dict get $e end]
        set mb [reply::map_offset $fbRanges $b]
        if {$mb < 0} continue
        if {$end == $b} {
            set me $mb
        } else {
            set me [reply::map_offset $fbRanges [expr {$end - 1}]]
            if {$me < 0} continue
            incr me
        }
        if {$me > $kept || $mb > $kept} continue
        set f [dict get $e file]
        set span [dict create kind emoji begin $mb end $me \
            name [Name [dict get $e name]] hashes [dict get $e hashes] \
            url "" media_type "" size 0 width 0 height 0]
        if {$f ne ""} {
            if {[llength [dict get $f hashes]]} { dict set span hashes [dict get $f hashes] }
            if {[regexp -nocase {^https://[^/?#\s]+[^\s]*$} [dict get $f url]]} {
                dict set span url [dict get $f url]
            }
            set mt [string trim [dict get $f media_type]]
            if {[regexp {^image/[A-Za-z0-9.+-]+$} $mt]} { dict set span media_type $mt }
            foreach k {size width height} { dict set span $k [Int [dict get $f $k]] }
            if {[dict get $span name] eq ""} { dict set span name [Name [dict get $f name]] }
        }
        lappend out $span
    }
    return $out
}

# The <file-sharing/>s some emoji's hash names: the emoji's pictures, which
# are not the message's attachments.
proc emojimarkup::strip {msgNode} {
    variable NS_SFS
    set pictures [parse $msgNode]
    if {![llength $pictures]} { return $msgNode }
    set hashes {}
    foreach e $pictures {
        foreach {algo value} [dict get $e hashes] { lappend hashes [list $algo $value] }
    }
    set kept {}
    foreach child [dict getdef $msgNode children {}] {
        if {[dict get $child tag] eq "file-sharing" && [dict get $child ns] eq $NS_SFS} {
            set mine 0
            foreach f [Files [dict create children [list $child]]] {
                foreach {algo value} [dict get $f hashes] {
                    if {[list $algo $value] in $hashes} { set mine 1 }
                }
            }
            if {$mine} continue
        }
        lappend kept $child
    }
    dict set msgNode children $kept
    return $msgNode
}

proc emojimarkup::nodes {spans {shift 0}} {
    set marks {}
    set files {}
    set seen {}
    foreach s $spans {
        if {[dict getdef $s kind ""] ne "emoji"} continue
        set hashes [dict getdef $s hashes {}]
        if {![llength $hashes]} continue
        lappend marks [dict create begin [expr {[dict get $s begin] + $shift}] \
            end [expr {[dict get $s end] + $shift}] name [dict getdef $s name ""] hashes $hashes]
        set key [lrange $hashes 0 1]
        if {$key in $seen || [dict getdef $s url ""] eq ""} continue
        lappend seen $key
        set f [dict create hashes $hashes url [dict get $s url] name [dict getdef $s name ""] \
            media_type [dict getdef $s media_type ""]]
        foreach k {size width height} {
            set v [dict getdef $s $k 0]
            if {[string is entier -strict $v] && $v > 0} { dict set f $k $v }
        }
        lappend files [file_sharing $f]
    }
    if {![llength $marks]} { return {} }
    return [list [markup $marks] {*}$files]
}

# A row's entry as the host sees it: the picture's hash named by its first
# function (sha-256 when the share states one), the rest as kept.
proc emojimarkup::host {span} {
    set hashes [dict getdef $span hashes {}]
    lassign [lrange $hashes 0 1] algo hash
    foreach {a v} $hashes {
        if {$a eq "sha-256"} { set algo $a; set hash $v; break }
    }
    dict create begin [dict get $span begin] end [dict get $span end] \
        name [dict getdef $span name ""] algo $algo hash $hash \
        url [dict getdef $span url ""] media_type [dict getdef $span media_type ""] \
        size [dict getdef $span size 0] width [dict getdef $span width 0] \
        height [dict getdef $span height 0]
}

# The {{algo base64} ..} pairs of a row's entry, as the file module takes
# them (ExpectHashes).
proc emojimarkup::pairs {span} {
    set out {}
    foreach {a v} [dict getdef $span hashes {}] { lappend out [list $a $v] }
    return $out
}
