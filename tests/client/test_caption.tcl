# Captions attached to a file (XEP-0367 <attach-to/>, the caption the body;
# builds before 1.4.0-beta2 and anotherim-desktop 87f20b54 marked the whole
# body the XEP-0428 sfs fallback, issue #80) and the album's other half: received ones
# folded into the media row they name, late sources and captions that come
# before their file, send_file -caption and set_caption.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc cap_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc cap_written {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}

set ::HASH [binary encode base64 [string repeat C 32]]

# anotherim-desktop's announcement of one file from bob: no body, no source.
proc cap_announce {id fsid {from bob@example.com/pc}} {
    j message -type chat -id $id -from $from {
        j file-sharing -ns urn:xmpp:sfs:0 -id $fsid {
            j file -ns urn:xmpp:file:metadata:0 {
                j name -body IMG_1.jpg
                j media-type -body image/jpeg
                j size -body 1234
                j desc -body "the caption"
                j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $::HASH
                j thumbnail -ns urn:xmpp:thumbs:1 \
                    -uri {data:image/png;base64,iVBORw0KGgo=} -media-type image/png -width 8 -height 6
            }
        }
        j store -ns urn:xmpp:hints
    }
}
proc cap_source {target fsid url {from bob@example.com/pc}} {
    j message -type chat -id src-[incr ::capn] -from $from {
        j body -body $url
        j x -ns jabber:x:oob { j url -body $url }
        j attach-to -ns urn:xmpp:message-attaching:1 -id $target
        j sources -ns urn:xmpp:sfs:0 -id $fsid {
            j url-data -ns http://jabber.org/protocol/url-data -target $url
        }
    }
}
# A caption in the old form (the whole body the sfs fallback), or with
# $fb 0 in the new one: <attach-to/> and the words alone (issue #80).
proc cap_caption {id target text {from bob@example.com/pc} {fb 1}} {
    j message -type chat -id $id -from $from {
        j body -body $text
        j attach-to -ns urn:xmpp:message-attaching:1 -id $target
        if {$fb} { j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body } }
    }
}
# Every <fallback/> of $st, beside any envelope, as their `for`s.
proc cap_fallbacks {st} {
    xsearch $st fallback -ns urn:xmpp:fallback:0 -gather @for
}

test caption-desktop-single-file-folds \
    {the desktop's announcement, source and caption make one row: the file, its url, its thumbnail and the caption under it} \
    {*}$common -body {
        $::_client conn feed [cap_announce A1 F1]
        set pending [dict get [lindex [cap_rows bob@example.com] 0] content attachments]
        $::_client conn feed [cap_source A1 F1 https://up.example/IMG_1.jpg]
        $::_client conn feed [cap_caption C1 A1 "the caption"]
        set rows [cap_rows bob@example.com]
        set row [lindex $rows 0]
        set att [lindex [dict get $row content attachments] 0]
        list [dict get [lindex $pending 0] url] [llength $rows] \
             [dict get $att url] [string match data:image/png* [dict get $att thumb]] \
             [dict get $att desc] [dict get $row content caption] \
             [expr {[dict get $row caption_ts] > [dict get $row timestamp]}]
    } -result {{} 1 https://up.example/IMG_1.jpg 1 {} {the caption} 1}

test caption-before-its-file-is-folded-later \
    {a caption whose file is not stored yet is a text row, folded away (<Removed>) when the file comes} \
    {*}$common -body {
        $::_client conn feed [cap_caption C2 A2 "late words"]
        set before [lmap r [cap_rows bob@example.com] { dict get $r content type }]
        set ::removed {}
        tacky listen message <Removed> -jid bob@example.com \
            {apply {{ev} { lappend ::removed [dict get $ev -timestamp] }}}
        $::_client conn feed [cap_announce A2 F2]
        set rows [cap_rows bob@example.com]
        list $before [llength $rows] [dict get [lindex $rows 0] content caption] [llength $::removed]
    } -result {text 1 {late words} 1}

test caption-sources-before-their-share-wait \
    {sources whose share is not stored yet are kept, never a file row of their own, and fill the share when it comes} \
    {*}$common -body {
        $::_client conn feed [cap_source A3 F3 https://up.example/x.jpg]
        set before [llength [cap_rows bob@example.com]]
        $::_client conn feed [cap_announce A3 F3]
        set rows [cap_rows bob@example.com]
        list $before [llength $rows] \
            [dict get [lindex [dict get [lindex $rows 0] content attachments] 0] url]
    } -result {0 1 https://up.example/x.jpg}

test caption-from-another-author-stays-text \
    {a caption naming someone else's file is not folded: it stays a text row} \
    {*}$common -body {
        $::_client conn feed [cap_announce A4 F4]
        $::_client conn feed [cap_caption C4 A4 "not mine" mallory@example.com/x]
        list [llength [cap_rows bob@example.com]] [llength [cap_rows mallory@example.com]] \
             [dict get [lindex [cap_rows bob@example.com] 0] content caption]
    } -result {1 1 {}}

# An encrypted Matrix file (matrix.tcl) takes no caption and no sources in
# the clear: the gateway that carries the chat could write them as the
# peer, as it could a correction (ParseCorrection's check already holds
# Matrix rows to Matrix corrections; the audit of 2026-11-02, W2-7).
test caption-a-matrix-file-takes-no-plaintext-caption \
    {a media row encrypted under Matrix keeps a caption in the clear from the same JID as a text row of its own} \
    {*}$common -body {
        $::_client conn feed [cap_announce A9 F9]
        set ts [dict get [lindex [cap_rows bob@example.com] 0] timestamp]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET encryption='matrix' WHERE chat_jid='bob@example.com' AND timestamp=$ts
        }
        $::_client conn feed [cap_caption C9 A9 "the gateway's words"]
        lmap r [cap_rows bob@example.com] { list [dict get $r content type] [dict getdef [dict get $r content] caption ""] }
    } -result {{media {}} {text {}}}

# An MLS media row likewise, whatever its sender_fp says (one opened with
# no OMEMO key for its device has none).
test caption-an-mls-file-takes-no-plaintext-caption \
    {a media row encrypted under MLS, sender_fp empty, keeps a caption in the clear from the same JID as a text row of its own} \
    {*}$common -body {
        $::_client conn feed [cap_announce A10 F10]
        set ts [dict get [lindex [cap_rows bob@example.com] 0] timestamp]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET encryption='mls', sender_fp='' WHERE chat_jid='bob@example.com' AND timestamp=$ts
        }
        $::_client conn feed [cap_caption C10 A10 "the server's words"]
        lmap r [cap_rows bob@example.com] { list [dict get $r content type] [dict getdef [dict get $r content] caption ""] }
    } -result {{media {}} {text {}}}

test caption-correction-changes-the-media-row \
    {a correction of the caption message redraws the media row with the new caption} \
    {*}$common -body {
        $::_client conn feed [cap_announce A5 F5]
        $::_client conn feed [cap_caption C5 A5 first]
        set ::edited {}
        tacky listen message <Edited> -jid bob@example.com \
            {apply {{ev} { lappend ::edited [dict get $ev -message content caption] }}}
        $::_client conn feed [j message -type chat -id C5b -from bob@example.com/pc {
            j body -body second
            j replace -ns urn:xmpp:message-correct:0 -id C5
        }]
        set row [lindex [cap_rows bob@example.com] 0]
        list [llength [cap_rows bob@example.com]] [dict get $row content caption] \
             [lindex $::edited end] [dict get $row edited]
    } -result {1 second second 1}

test caption-retraction-keeps-the-file \
    {retracting the caption takes the words off; the file stays} \
    {*}$common -body {
        $::_client conn feed [cap_announce A6 F6]
        $::_client conn feed [cap_caption C6 A6 words]
        $::_client conn feed [j message -type chat -id R6 -from bob@example.com/pc {
            j retract -ns urn:xmpp:message-retract:1 -id C6
        }]
        set row [lindex [cap_rows bob@example.com] 0]
        list [llength [cap_rows bob@example.com]] [dict get $row retracted] \
             [dict get $row content caption] [dict exists $row caption_ts]
    } -result {1 0 {} 0}

test caption-album-retraction-takes-the-caption \
    {retracting the file retracts its folded caption too} \
    {*}$common -body {
        $::_client conn feed [cap_announce A7 F7]
        $::_client conn feed [cap_caption C7 A7 words]
        $::_client conn feed [j message -type chat -id R7 -from bob@example.com/pc {
            j retract -ns urn:xmpp:message-retract:1 -id A7
        }]
        set rows [$::_client message messagestore rows bob@example.com]
        lsort [lmap r $rows { list [dict get $r attach_to] [dict get $r retracted] }]
    } -result {{A7 1} {{} 1}}

test caption-reactions-and-replies-land-on-the-file \
    {a reaction to the caption's id is the file's, a reply to it answers the file} \
    {*}$common -body {
        $::_client conn feed [cap_announce A8 F8]
        $::_client conn feed [cap_caption C8 A8 words]
        $::_client conn feed [j message -type chat -id X8 -from bob@example.com/pc {
            j reactions -ns urn:xmpp:reactions:0 -id C8 { j reaction -body 👍 }
        }]
        $::_client conn feed [j message -type chat -id Y8 -from bob@example.com/pc {
            j body -body "about it"
            j reply -ns urn:xmpp:reply:0 -id C8 -to bob@example.com
        }]
        set rows [lsort -integer -index 1 -stride 2 [concat {*}[lmap r [cap_rows bob@example.com] {
            list $r [dict get $r timestamp]
        }]]]
        set file [lindex [cap_rows bob@example.com] 0]
        set reply [lindex [cap_rows bob@example.com] end]
        list [dict keys [dict get $file reactions]] \
             [expr {[dict get $reply reply_to_ts] == [dict get $file timestamp]}] \
             [dict get $reply reply_kind] [dict get $reply reply_body]
    } -result {👍 1 image words}

test caption-legacy-omemo-attach-to-is-kept \
    {a legacy OMEMO message's attach-to outside the ciphertext is a pointer kept, as reply is} \
    -body {
        dict exists $::xmpp::client::omemo::LEGACY_OUTSIDE urn:xmpp:message-attaching:1
    } -result 1

test caption-send-file-attaches-the-caption \
    {send_file -caption: the file's message, then the caption attached to it by its id; one row with the caption} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/f.jpg -name f.jpg -mime image/jpeg -caption "  hello  "]
        lassign [cap_written] f c
        set row [lindex [cap_rows bob@example.com] 0]
        list [llength [cap_written]] [xsearch $f body -get body] [xsearch $c body -get body] \
             [expr {[xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq [xsearch $f -get @id]}] \
             [cap_fallbacks $c] \
             [llength [cap_rows bob@example.com]] [dict get $row content caption] \
             [expr {[dict get $row timestamp] == $ts}]
    } -result {2 https://up.example/f.jpg hello 1 {} 1 hello 1}

test caption-80-peer-without-fallback-folds \
    {issue #80: a peer's caption with <attach-to/> and no fallback at all folds into its file, the words the caption} \
    {*}$common -body {
        $::_client conn feed [cap_announce A80 F80]
        $::_client conn feed [cap_source A80 F80 https://up.example/IMG_80.jpg]
        $::_client conn feed [cap_caption C80 A80 "new form" bob@example.com/pc 0]
        set rows [cap_rows bob@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content caption]
    } -result {1 {new form}}

test caption-80-old-whole-body-fallback-still-shows-the-words \
    {issue #80: a caption from 1.3.x or 1.4.0-beta1 (the whole body marked the sfs fallback) still folds and its words are shown, before its file and after} \
    {*}$common -body {
        $::_client conn feed [cap_announce A81 F81]
        $::_client conn feed [cap_caption C81 A81 "old form"]
        $::_client conn feed [cap_caption C82 A82 "old, early"]
        set early [lmap r [cap_rows bob@example.com] {
            if {[dict get $r content type] ne "text"} continue; dict get $r content body }]
        $::_client conn feed [cap_announce A82 F82]
        list $early [lmap r [cap_rows bob@example.com] { dict get $r content caption }]
    } -result {{{old, early}} {{old form} {old, early}}}

test caption-80-clear-caption-has-no-fallback-and-the-push-hint \
    {issue #80: send_file -caption and set_caption in the clear write <attach-to/> with no XEP-0428 fallback, and the no-push hint the service told a clear caption by before} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/p.jpg -name p.jpg -mime image/jpeg -caption "words"
        set c1 [lindex [cap_written] end]
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/q.jpg -name q.jpg -mime image/jpeg]
        tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption more
        set c2 [lindex [cap_written] end]
        lmap c [list $c1 $c2] {
            list [xsearch $c body -get body] [llength [xsearch $c attach-to -ns urn:xmpp:message-attaching:1]] \
                 [cap_fallbacks $c] [xsearch $c no-push -ns https://ns.another.im/push-hint/0 -get @kind]
        }
    } -result {{words 1 {} caption} {more 1 {} caption}}

test caption-80-edit-and-retry-carry-no-fallback \
    {issue #80: a correction of a caption (set_caption) and a retry of a failed caption carry no sfs fallback; the retry keeps <attach-to/>} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/r.jpg -name r.jpg -mime image/jpeg -caption one]
        $::_client conn clear
        tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption two
        set edit [lindex [cap_written] end]
        set cap [$::_client message messagestore captionOf bob@example.com $ts]
        $::_client message messagestore markFailed bob@example.com [dict get $cap own_id] delivery
        $::_client conn clear
        tacky message retry -acc $acc -chat bob@example.com -id [dict get $cap id]
        set again [lindex [cap_written] end]
        list [llength [xsearch $edit replace -ns urn:xmpp:message-correct:0]] [cap_fallbacks $edit] \
             [xsearch $again body -get body] [llength [xsearch $again attach-to -ns urn:xmpp:message-attaching:1]] \
             [cap_fallbacks $again]
    } -result {1 {} two 1 {}}

# set_caption on our file in an OMEMO chat with the ratchet stood in for,
# under profile $p: what encrypt was handed ({plaintext extra-tags
# extra-fallback-fors}) and the stanza written.
proc cap_under_omemo {p} {
    set ::_enc_seen {}
    set ::_enc_profile $p
    mock_rename ::tacky_omemo encrypt_message encrypt_message.real
    mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
        set ::_enc_seen [list $plaintext [lsort [lmap n $extra { dict get $n tag }]] \
            [lmap n $extra { if {[dict get $n tag] ne "fallback"} continue; xsearch $n -get @for }]]
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    }
    try {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set ts [tacky message send_file -acc $::acc -chat bob@example.com \
            -url https://up.example/s.jpg -name s.jpg -mime image/jpeg]
        $::_client omemo set_enabled -jid bob@example.com -value 1
        $::_client conn clear
        tacky message set_caption -acc $::acc -chat bob@example.com -id [row_id $::acc bob@example.com $ts] -caption sealed
        return [list {*}$::_enc_seen [lindex [cap_written] end]]
    } finally {
        mock_rename ::tacky_omemo encrypt_message {}
        mock_rename ::tacky_omemo encrypt_message.real encrypt_message
    }
}

test caption-80-omemo-2-caption-has-no-fallback-inside \
    {issue #80: an OMEMO 2 caption carries <attach-to/> inside the envelope and no XEP-0428 fallback inside or beside it; the push hint beside} -constraints omemoBuilt \
    {*}$common -body {
        lassign [cap_under_omemo v2] plain tags fors stanza
        list $plain [expr {"attach-to" in $tags}] $fors [cap_fallbacks $stanza] \
             [llength [xsearch $stanza attach-to -ns urn:xmpp:message-attaching:1]] \
             [xsearch $stanza no-push -ns https://ns.another.im/push-hint/0 -get @kind]
    } -result {sealed 1 {} {} 0 caption}

test caption-80-legacy-omemo-caption-has-no-fallback-beside \
    {issue #80: a legacy OMEMO caption carries <attach-to/> beside the ciphertext and no XEP-0428 fallback anywhere} -constraints omemoBuilt \
    {*}$common -body {
        lassign [cap_under_omemo legacy] plain tags fors stanza
        list $plain $fors [cap_fallbacks $stanza] \
             [llength [xsearch $stanza attach-to -ns urn:xmpp:message-attaching:1]]
    } -result {sealed {} {} 1}

test caption-send-file-reply-without-caption-rides-the-file \
    {send_file as a reply with no caption puts the reply on the file's message} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn feed [j message -type chat -id Q1 -from bob@example.com/pc { j body -body question }]
        set q [lindex [cap_rows bob@example.com] 0]
        $::_client conn clear
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/g.jpg -name g.jpg -mime image/jpeg -reply_ts [dict get $q timestamp]
        set f [lindex [cap_written] 0]
        list [llength [cap_written]] [xsearch $f reply -ns urn:xmpp:reply:0 -get @id]
    } -result {1 Q1}

test caption-set-caption-adds-edits-removes \
    {set_caption on our own file: a new attached caption, then a correction of it, then its retraction} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/h.jpg -name h.jpg -mime image/jpeg]
        $::_client conn clear
        set capTs [tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption one]
        set add [lindex [cap_written] end]
        set c1 [dict get [lindex [cap_rows bob@example.com] 0] content caption]
        tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption two
        set edit [lindex [cap_written] end]
        set c2 [dict get [lindex [cap_rows bob@example.com] 0] content caption]
        tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption ""
        set gone [lindex [cap_written] end]
        set row [lindex [cap_rows bob@example.com] 0]
        list [expr {$capTs > $ts}] [llength [xsearch $add attach-to -ns urn:xmpp:message-attaching:1]] \
             $c1 [expr {[xsearch $edit replace -ns urn:xmpp:message-correct:0 -get @id] eq [xsearch $add -get @id]}] \
             $c2 [expr {[xsearch $gone retract -ns urn:xmpp:message-retract:1 -get @id] eq [xsearch $add -get @id]}] \
             [dict get $row content caption] [dict get $row retracted] [llength [cap_rows bob@example.com]]
    } -result {1 1 one 1 two 1 {} 0 1}

test caption-send-file-caption-carries-its-mentions \
    {send_file -caption -mentions: the caption message carries the mentions (XEP-0372), offsets moved past the trimmed space} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/m.jpg -name m.jpg -mime image/jpeg -caption "  hi bob" \
            -mentions {{begin 5 end 8 uri xmpp:bob@example.com}}
        lassign [cap_written] f c
        set ref [lindex [xsearch $c reference -ns urn:xmpp:reference:0] 0]
        list [xsearch $c body -get body] [llength [lsearch -all [lmap r [xsearch $f reference -ns urn:xmpp:reference:0] {xsearch $r -get @type}] mention]] \
             [xsearch $ref -get @begin] [xsearch $ref -get @end] [xsearch $ref -get @uri]
    } -result {{hi bob} 0 3 6 xmpp:bob@example.com}

test caption-mentions-move-past-the-characters-xml-cannot-carry \
    {a caption mention after a control character the caption loses on the way out still marks the words it marked} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/q.jpg -name q.jpg -mime image/jpeg -caption " \x1Bhi\x01 bob" \
            -mentions {{begin 6 end 9 uri xmpp:bob@example.com}}
        lassign [cap_written] f c
        set ref [lindex [xsearch $c reference -ns urn:xmpp:reference:0] 0]
        set body [xsearch $c body -get body]
        list $body [string range $body [xsearch $ref -get @begin] [expr {[xsearch $ref -get @end] - 1}]]
    } -result {{hi bob} bob}

test caption-mentions-out-of-the-caption-send-nothing \
    {a mention outside the caption is an error, and no file goes} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        list [catch {tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/n.jpg -name n.jpg -mime image/jpeg -caption hi \
            -mentions {{begin 0 end 9 uri xmpp:bob@example.com}}}] \
             [llength [cap_written]] [llength [cap_rows bob@example.com]]
    } -result {1 0 0}

test caption-set-caption-carries-its-mentions \
    {set_caption -mentions on a file with no caption: the new caption message carries them} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/o.jpg -name o.jpg -mime image/jpeg]
        $::_client conn clear
        tacky message set_caption -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -caption "see bob" \
            -mentions {{begin 4 end 7 uri xmpp:bob@example.com}}
        set c [lindex [cap_written] end]
        set ref [lindex [xsearch $c reference -ns urn:xmpp:reference:0] 0]
        list [llength [xsearch $c attach-to -ns urn:xmpp:message-attaching:1]] [xsearch $ref -get @begin] [xsearch $ref -get @end]
    } -result {1 4 7}

test caption-reply-kind-album \
    {a reply to a row of two pictures quotes it as an album, with its caption} \
    -body {
        ReplyMedia [dict create retracted 0 body "" sticker 0 attachments [list \
            [dict create mime image/jpeg url u1] [dict create mime video/mp4 url u2]]] trip
    } -result {album trip}

# Forwarding a captioned file (anotherim-js #133): the caption is a row of
# its own folded into the file's, so the file's own body is its url or
# nothing; the forward takes the caption, as the view shows it, inside
# <forwarded/>, and the target row shows it under the file.
proc cap_fwd_inner {stanza} {
    xsearch $stanza forwarded -ns urn:xmpp:forward:0 message body -get body
}

test caption-forward-received-file-keeps-its-caption \
    {a received file with a folded caption forwards with the caption inside <forwarded/> and under the target row's file} \
    {*}$common -body {
        $::_client omemo set_enabled -jid carol@example.com -value 0
        $::_client conn feed [cap_announce F10 S10]
        $::_client conn feed [cap_source F10 S10 https://up.example/IMG_10.jpg]
        $::_client conn feed [cap_caption C10 F10 "the roof at dawn"]
        set ts [dict get [lindex [cap_rows bob@example.com] 0] timestamp]
        $::_client conn clear
        tacky message forward -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -to carol@example.com
        set out [cap_written]
        set row [lindex [cap_rows carol@example.com] 0]
        set back [$::_client message ParseMessage [dict replace [lindex $out 0] attrs \
            [dict merge [dict get [lindex $out 0] attrs] [list from $acc/res]]] \
            -chat_jid $acc -timestamp 9000000 -server_id ""]
        list [llength $out] [cap_fwd_inner [lindex $out 0]] [xsearch [lindex $out 0] body -get body] \
             [dict get $row content caption] \
             [dict get [lindex [dict get $row content attachments] 0] url] \
             [dict get $back body]
    } -result {1 {the roof at dawn} https://up.example/IMG_10.jpg {the roof at dawn} https://up.example/IMG_10.jpg {the roof at dawn}}

test caption-forward-own-file-keeps-its-caption \
    {our own file sent with -caption forwards with that caption} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client omemo set_enabled -jid carol@example.com -value 0
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/own.jpg -name own.jpg -mime image/jpeg -caption "mine, with words"]
        $::_client conn clear
        tacky message forward -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -to carol@example.com
        set out [cap_written]
        list [llength $out] [cap_fwd_inner [lindex $out 0]] \
             [dict get [lindex [cap_rows carol@example.com] 0] content caption]
    } -result {1 {mine, with words} {mine, with words}}

test caption-forward-album-sends-every-file \
    {a received album (one row, two files, a folded caption) forwards as one forward per file, the caption with the last, the original's id on the first only} \
    {*}$common -body {
        $::_client omemo set_enabled -jid carol@example.com -value 0
        $::_client conn feed [j message -type chat -id A11 -from bob@example.com/pc {
            foreach {fsid name} {S11a one.jpg S11b two.jpg} {
                j file-sharing -ns urn:xmpp:sfs:0 -id $fsid {
                    j file -ns urn:xmpp:file:metadata:0 {
                        j name -body $name
                        j media-type -body image/jpeg
                        j size -body 1234
                        j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $::HASH
                    }
                }
            }
            j store -ns urn:xmpp:hints
        }]
        $::_client conn feed [cap_source A11 S11a https://up.example/one.jpg]
        $::_client conn feed [cap_source A11 S11b https://up.example/two.jpg]
        $::_client conn feed [cap_caption C11 A11 "two of them"]
        set src [lindex [cap_rows bob@example.com] 0]
        $::_client conn clear
        set ts [tacky message forward -acc $acc -chat bob@example.com \
            -id [row_id $acc bob@example.com [dict get $src timestamp]] -to carol@example.com]
        lassign [cap_written] f1 f2
        set rows [lsort -integer -index 0 [lmap r [cap_rows carol@example.com] {
            list [dict get $r timestamp] [dict get $r content caption] \
                [lmap a [dict get $r content attachments] { dict get $a url }]
        }]]
        list [llength [dict get $src content attachments]] [llength [cap_written]] \
             [cap_fwd_inner $f1] [cap_fwd_inner $f2] \
             [xsearch $f1 forwarded -ns urn:xmpp:forward:0 message -get @id] \
             [xsearch $f2 forwarded -ns urn:xmpp:forward:0 message -get @id] \
             [lmap r $rows { lrange $r 1 end }] \
             [expr {$ts == [lindex $rows end 0]}]
    } -result {2 2 https://up.example/one.jpg {two of them} A11 {} {{{} https://up.example/one.jpg} {{two of them} https://up.example/two.jpg}} 1}
