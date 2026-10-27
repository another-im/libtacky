# XEP-0514 Emoji Markup, version 0.1.1 (2026-06-02): a skeleton since 1.1.6.
#
# A custom emoji is a XEP-0394 <span/> of the body (start and end; equal
# ones insert at that index) holding an <emoji xmlns='urn:xmpp:markup:emoji:0'
# name=..> with one or more XEP-0300 hashes, which name the picture among
# the message's XEP-0447 <file-sharing/> elements (or XEP-0385
# <media-sharing/>, not read here). These are the wire forms as pure procs
# over message nodes; nothing calls them yet: the message module does not
# read the markup (content::parse_markup skips a span with no style),
# `message send -custom_emoji` answers "not implemented: message send
# -custom_emoji (XEP-0514; reserved in the API at 1.1.6)" (reserved.tcl),
# Message.custom_emoji is never set, and urn:xmpp:markup:emoji:0 is not
# advertised. The sticker packs (stickers.tcl,
# XEP-0449) are where the emoji will come from, as the XEP allows.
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
