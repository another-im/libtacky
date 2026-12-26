# Files in a chat whose message goes in the clear. From 1.2.9 to
# 1.4.0-rc4 the installation setting file_never_plain (unset = on)
# uploaded them encrypted (XEP-0454) there too, the aesgcm:// key in the
# clear beside the link; since 1.4.0 the setting is no longer read and a
# file goes up encrypted exactly when its message is (OMEMO): a plain
# one-to-one chat or room uploads in the clear, with its https body, OOB,
# XEP-0447 share and SIMS. An aesgcm:// url a host hands to send_file
# -url in such a chat still goes as its body and OOB alone: no hash, no
# XEP-0447 or SIMS source, the metadata only as legacy_file_metadata
# allows, and of thumbnails only the host's tiny PNG (thumb-png of at most
# 32 px and 2 KiB) in a sourceless SIMS.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc np_rows {chat} {
    lsort -integer -command {apply {{a b} {
        expr {[dict get $a timestamp] - [dict get $b timestamp]}
    }}} [dict get [$::_client message messagestore get latest $chat] messages]
}
proc np_row {chat} { lindex [np_rows $chat] end }

proc np_messages {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}

# Record the file module's uploads instead of asking a server for slots;
# the test finishes each by calling its -command.
proc np_stub_uploads {} {
    set ::uploads {}
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {
        lappend ::uploads $args
    }
}
proc np_unstub_uploads {} {
    mock_rename ::tacky_file upload {}
    mock_rename ::tacky_file upload.real upload
}

proc np_file {name} {
    set dir [file join /tmp never_plain_[pid]]
    file mkdir $dir
    set f [open $dir/$name w]; puts -nonewline $f data; close $f
    return $dir/$name
}

set ::np_thumb "data:image/png;base64,[binary encode base64 [binary decode hex 89504e470d0a1a0a0000000d49484452]]"
set ::np_key [string repeat 11 44]

proc np_join {room nick} {
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# Send one file to $chat, finish its upload with $url; answers
# {encrypt stanza row}.
proc np_send {chat url args} {
    set path [np_file pic.png]
    $::_client conn clear
    np_stub_uploads
    try {
        tacky message send_file -acc $::acc -chat $chat -path $path \
            -thumb $::np_thumb -thumb-width 4 -thumb-height 4 {*}$args
        set up [lindex $::uploads 0]
        {*}[dict get $up -command] $url
        return [list [dict get $up -encrypt] [lindex [np_messages] end] [np_row $chat]]
    } finally {
        np_unstub_uploads
        file delete -force [file dirname $path]
    }
}

proc np_shape {stanza} {
    list [string match aesgcm://* [xsearch $stanza body -get body]] \
        [string match aesgcm://* [xsearch $stanza x -ns jabber:x:oob url -get body]] \
        [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
        [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
        [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
        [llength [xsearch $stanza encrypted]]
}

# Owner's report of 2026-12-15: an album with a caption pasted into a room
# without OMEMO went out as aesgcm:// links after "Send unencrypted".
test never-plain-one-to-one {a plain one-to-one chat's file goes up in the clear, file_never_plain 1 notwithstanding (no longer read since 1.4.0): its https body and OOB, XEP-0447 share and SIMS} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky setting set -key file_never_plain -value 1
        try {
            lassign [np_send bob@example.com https://up.example/pic.png] enc stanza row
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        list $enc {*}[np_shape $stanza] [xsearch $stanza x -ns jabber:x:oob url -get body] \
            [dict get [lindex [dict get $row content attachments] 0] url] \
            [dict get $row encryption] [dict get $row server_status]
    } -result {0 0 0 1 1 1 0 https://up.example/pic.png https://up.example/pic.png {} pending}

test never-plain-upload-encrypt {upload_encrypt and upload_slot's encrypt say 0 for a plain chat or room and 1 under OMEMO, whatever file_never_plain says} \
    {*}$common -body {
        np_join room@muc.example.com me
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client omemo set_enabled -jid room@muc.example.com -value 0
        $::_client omemo set_enabled -jid carol@example.com -value 1
        try {
            lmap v {"" 1 0} {
                tacky setting set -key file_never_plain -value $v
                lmap chat {bob@example.com room@muc.example.com carol@example.com} {
                    tacky message upload_encrypt -acc $acc -chat $chat
                }
            }
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
    } -result {{0 0 1} {0 0 1} {0 0 1}}

test never-plain-aesgcm-url-one-to-one {an aesgcm:// url in a plain one-to-one chat (a host's) goes out as its body and OOB alone; the row keeps it, unencrypted} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key] enc stanza row
        list $enc {*}[np_shape $stanza] \
            [string match aesgcm://* [dict get [lindex [dict get $row content attachments] 0] url]] \
            [dict get $row encryption] [dict get $row server_status]
    } -result {0 1 1 0 0 0 0 1 {} pending}

test never-plain-legacy-metadata {with legacy_file_metadata 1 the share's name, size and type ride beside it as SIMS, with no thumbnail, hash or source} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky setting set -key legacy_file_metadata -value 1
        try {
            lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key] enc stanza row
        } finally {
            tacky setting set -key legacy_file_metadata -value ""
        }
        set ref [xsearch $stanza reference -ns urn:xmpp:reference:0 -get node]
        list $enc [xsearch $ref media-sharing file name -get body] \
            [llength [xsearch $ref media-sharing file thumbnail]] \
            [llength [xsearch $ref media-sharing file hash]] \
            [llength [xsearch $ref media-sharing sources]] \
            [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
            [string first $::np_key [::tacky::core::xml::write $ref]]
    } -result {0 pic.png 0 0 0 0 -1}

test never-plain-room {a room without OMEMO uploads its file in the clear: the groupchat message's https body and OOB, XEP-0447 share and SIMS} \
    {*}$common -body {
        np_join room@muc.example.com me
        $::_client omemo set_enabled -jid room@muc.example.com -value 0
        lassign [np_send room@muc.example.com?join https://up.example/pic.png] enc stanza row
        list $enc [xsearch $stanza -get @type] {*}[np_shape $stanza] \
            [xsearch $stanza x -ns jabber:x:oob url -get body]
    } -result {0 groupchat 0 0 1 1 1 0 https://up.example/pic.png}

test never-plain-off {at 0 a plain chat uploads in the clear with its SIMS, XEP-0447 share and thumbnail, as before 1.2.9} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky setting set -key file_never_plain -value 0
        try {
            lassign [np_send bob@example.com https://up.example/pic.png] enc stanza row
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        list $enc [xsearch $stanza body -get body] \
            [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
            [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
            [llength [xsearch $stanza data -ns urn:xmpp:bob]]
    } -result {0 https://up.example/pic.png 1 1 1}

test never-plain-retry-plain {retry_upload of a plain chat's failed file goes up in the clear too} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set path [np_file r.png]
        np_stub_uploads
        try {
            tacky message send_file -acc $acc -chat bob@example.com -path $path
            {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
            set ts [dict get [np_row bob@example.com] timestamp]
            set failed [dict get [np_row bob@example.com] server_status]
            tacky message retry_upload -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts]
            list $failed [llength $::uploads] [dict get [lindex $::uploads 0] -encrypt] \
                [dict get [lindex $::uploads 1] -encrypt]
        } finally {
            np_unstub_uploads
            file delete -force [file dirname $path]
        }
    } -result {failed 2 0 0}

# A gateway that cannot open aesgcm:// (tackygram before 0.4.3) refuses
# the message: the row fails with the gateway's own words, nothing lost.
test never-plain-gateway-refusal-fails-the-row {a gateway user's aesgcm:// share bounced with an error fails the row, the gateway's text its error} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid telegram.example.com -subscription both]
        $::_client roster StoreItem [j item -jid 12345@telegram.example.com -subscription both]
        $::_client omemo set_enabled -jid 12345@telegram.example.com -value 0
        lassign [np_send 12345@telegram.example.com aesgcm://up.example/pic.png#$::np_key] enc stanza row
        set id [xsearch $stanza -get @id]
        $::_client conn feed [j message -type error -from 12345@telegram.example.com -id $id {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "an encrypted file cannot be sent to Telegram"
            }
        }]
        update
        set row [np_row 12345@telegram.example.com]
        list $enc [string match aesgcm://* [xsearch $stanza body -get body]] \
            [dict get $row server_status] [dict getdef $row error ""]
    } -result {0 1 failed {an encrypted file cannot be sent to Telegram}}

test never-plain-received-plain-aesgcm-is-a-file {a plain message whose body and OOB are an aesgcm:// url is read as the encrypted file it is} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
        set url aesgcm://up.example/x/pic.png#$::np_key
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in1 {
            j body -body $url
            j x -ns jabber:x:oob { j url -body $url }
        }]
        update
        set row [np_row alice@example.com]
        expr {[dict get [lindex [dict get $row content attachments] 0] url] eq $url}
    } -result 1

# ---- the tiny PNG thumbnail (since 1.3.0) ----
#
# The key is in the clear in the same message, so the host's tiny PNG (at
# most 32 px a side and 2 KiB) rides along, inline in a sourceless SIMS
# <file/> with the original's pixel size; never the JPEG, the hash, a BoB
# or XEP-0447. Our reader takes the body as the source and the PNG as the
# thumbnail.

# A real 3x3 PNG (Dino's, interop 184517).
set ::np_tiny {data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAMAAAADCAIAAADZSiLoAAAAA3NCSVQICAjb4U/gAAAAIUlEQVQImWPU1m4IYWAI+c/AwhDCAAEsDKEMDAwMDP8ZAEhTBC+NgREaAAAAAElFTkSuQmCC}
# A PNG header of $w x $h and $pad bytes of padding after it.
proc np_png {w h {pad 0}} {
    set ihdr [binary format IuIuccccc $w $h 8 2 0 0 0]
    set bytes "\x89PNG\r\n\x1a\n[binary format Iu 13]IHDR$ihdr[binary format Iu 0][string repeat x $pad]"
    return "data:image/png;base64,[binary encode base64 $bytes]"
}
proc np_sims_file {stanza} {
    xsearch $stanza reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1 \
        file -get node
}
# What of a never_plain stanza's SIMS <file/> is seen: its child tags in
# order, its thumbnails as {uri type w h}, and whether a JPEG, a BoB, a
# hash, XEP-0447 or a <sources/> is anywhere.
proc np_tiny_shape {stanza} {
    set f [np_sims_file $stanza]
    list [lmap c [dict get $f children] { dict get $c tag }] \
        [lmap t [xsearch $f thumbnail -ns urn:xmpp:thumbs:1] {
            list [string equal [xsearch $t -get @uri] $::np_tiny] [xsearch $t -get @media-type] \
                [xsearch $t -get @width] [xsearch $t -get @height]
        }] \
        [string match *image/jpeg* $stanza] [string match *cid:* $stanza] \
        [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
        [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
        [llength [xsearch $f hash]] \
        [llength [xsearch $stanza reference media-sharing sources]]
}
set ::np_jpeg "data:image/jpeg;base64,[binary encode base64 [string repeat j 200]]"

test never-plain-tiny-thumb {an aesgcm:// share (a host's url) in a plain chat carries the host's tiny PNG and the original's size alone in a sourceless SIMS (legacy_file_metadata unset): no name, size, type, JPEG, cid, BoB, hash, XEP-0447 or source} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key \
            -thumb $::np_jpeg -thumb-png $::np_tiny -width 640 -height 480] enc stanza row
        list $enc {*}[np_tiny_shape $stanza] \
            [string first $::np_key [::tacky::core::xml::write [np_sims_file $stanza]]]
    } -result {0 {width height thumbnail} {{1 image/png 3 3}} 0 0 0 0 0 0 -1}

test never-plain-tiny-thumb-legacy-metadata {with legacy_file_metadata 1 the SIMS carries the metadata and the tiny PNG, still no JPEG, hash or source} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky setting set -key legacy_file_metadata -value 1
        try {
            lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key \
                -thumb $::np_jpeg -thumb-png $::np_tiny -width 640 -height 480] enc stanza row
        } finally {
            tacky setting set -key legacy_file_metadata -value ""
        }
        list $enc {*}[np_tiny_shape $stanza]
    } -result {0 {media-type name size width height thumbnail} {{1 image/png 3 3}} 0 0 0 0 0 0}

test never-plain-tiny-thumb-refused {a PNG over 32 px a side or 2048 bytes, or a JPEG as thumb-png, sends no thumbnail and (legacy_file_metadata unset) no SIMS at all} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lmap png [list [np_png 33 10] [np_png 10 33] [np_png 10 10 2100] $::np_jpeg] {
            lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key \
                -thumb $::np_jpeg -thumb-png $png -width 640 -height 480] enc stanza row
            list [llength [xsearch $stanza reference]] [string match *thumbs:1* $stanza]
        }
    } -result {{0 0} {0 0} {0 0} {0 0}}

test never-plain-tiny-thumb-limits {thumb_tiny_parts takes a PNG of 32 px and 2048 bytes, not one more} -body {
    list [lrange [thumb_tiny_parts [np_png 32 32]] 1 2] \
        [llength [thumb_tiny_parts [np_png 32 32 [expr {2048 - 33}]]]] \
        [llength [thumb_tiny_parts [np_png 32 32 [expr {2049 - 33}]]]] \
        [thumb_tiny_parts [np_png 33 1]] [thumb_tiny_parts ""]
} -result {{32 32} 3 0 {} {}}

test never-plain-tiny-thumb-read-back {our reader of such a stanza, live, keeps the aesgcm:// body as the source and the PNG as the thumbnail with its size and the original's} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key \
            -thumb $::np_jpeg -thumb-png $::np_tiny -width 640 -height 480] enc stanza row
        set url aesgcm://up.example/pic.png#$::np_key
        set a [lindex [ExtractAttachments $stanza $url] 0]
        $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
        set in [dict replace $stanza attrs [dict create type chat from alice@example.com/phone id tiny1]]
        $::_client conn feed $in
        update
        set got [lindex [dict get [np_row alice@example.com] content attachments] 0]
        lmap x [list $a $got] {
            list [expr {[dict get $x url] eq $url}] [expr {[dict get $x thumb] eq $::np_tiny}] \
                [dict get $x thumb_width] [dict get $x thumb_height] \
                [dict get $x width] [dict get $x height] [dict get $x type]
        }
    } -result {{1 1 3 3 640 480 image} {1 1 3 3 640 480 image}}

test never-plain-tiny-thumb-retry {retry_upload of a failed file keeps thumb-png, and an aesgcm:// url its upload answers: the retried message carries the tiny PNG} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set path [np_file r.png]
        $::_client conn clear
        np_stub_uploads
        try {
            tacky message send_file -acc $acc -chat bob@example.com -path $path \
                -thumb $::np_jpeg -thumb-png $::np_tiny -width 640 -height 480
            {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
            set ts [dict get [np_row bob@example.com] timestamp]
            tacky message retry_upload -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts]
            {*}[dict get [lindex $::uploads 1] -command] aesgcm://up.example/r.png#$::np_key
            lrange [np_tiny_shape [lindex [np_messages] end]] 0 1
        } finally {
            np_unstub_uploads
            file delete -force [file dirname $path]
        }
    } -result {{width height thumbnail} {{1 image/png 3 3}}}

test never-plain-retry-in-a-chat-encrypted-since {retry_upload of a file that failed in the clear, the chat under OMEMO since: it goes up encrypted} \
    {*}$common -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set path [np_file r.png]
    np_stub_uploads
    try {
        tacky message send_file -acc $acc -chat bob@example.com -path $path
        {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
        set row [np_row bob@example.com]
        $::_client omemo set_enabled -jid bob@example.com -value 1
        tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get $row id]
        lmap u $::uploads { dict get $u -encrypt }
    } finally { np_unstub_uploads; file delete -force [file dirname $path] }
} -result {0 1}

test never-plain-forward-retried-is-still-a-forward {a forward whose upload into the clear failed, retried: the message carries the forward} \
    {*}$common -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set path [np_file f.png]
    $::_client message messagestore store [list [dict create timestamp 5000000 chat_jid carol@example.com \
      from_jid $acc body "aesgcm://up.example/f.png#$::np_key" server_id s own_id o1 origin_id o1 encryption omemo server_status "" \
      attachments [list [dict create url "aesgcm://up.example/f.png#$::np_key" name f.png path $path size 4 mime image/png]]]]
    np_stub_uploads
    try {
        $::_client conn clear
        tacky message forward -acc $acc -chat carol@example.com -id [row_id $acc carol@example.com 5000000] -to bob@example.com
        {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
        tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get [np_row bob@example.com] id]
        {*}[dict get [lindex $::uploads end] -command] https://up.example/f.png
        set m [lindex [np_messages] end]
        list [xsearch $m body -get body] [llength [xsearch $m forwarded]]
    } finally { np_unstub_uploads; file delete -force [file dirname $path] }
} -result {https://up.example/f.png 1}

foreach {here words} {1 {} 0 {the chat is encrypted now*}} {
    test never-plain-switched-while-the-file-goes-up-$here "OMEMO switched on while a file goes up in the clear: its link is told to nobody; the file goes up again, encrypted, where it is still on the device ($here), else the row fails and says why" \
        {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set path [np_file s.png]
        np_stub_uploads
        try {
            tacky message send_file -acc $acc -chat bob@example.com -path $path
            $::_client omemo set_enabled -jid bob@example.com -value 1
            if {!$here} { file delete $path }
            $::_client conn clear
            {*}[dict get [lindex $::uploads 0] -command] https://up.example/s.png
            set row [np_row bob@example.com]
            list [lmap u $::uploads { dict get $u -encrypt }] [llength [np_messages]] [dict get $row server_status] \
                [string match $words [dict getdef $row error ""]]
        } finally { np_unstub_uploads; file delete -force [file dirname $path] }
    } -result [list [if {$here} {list 0 1} else {list 0}] 0 [expr {$here ? "uploading" : "failed"}] 1]
}

test never-plain-switched-off-stays-off {a file that failed in a chat in the clear, sent again there: in the clear, as the user has the chat} \
    {*}$common -body {
    $::_client omemo set_enabled -jid bob@example.com -value 1
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set path [np_file o.png]
    np_stub_uploads
    try {
        tacky message send_file -acc $acc -chat bob@example.com -path $path
        {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
        tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get [np_row bob@example.com] id]
        lmap u $::uploads { dict get $u -encrypt }
    } finally { np_unstub_uploads; file delete -force [file dirname $path] }
} -result {0 0}

test never-plain-forward-into-a-chat-encrypted-since {a forward whose upload into the clear failed, retried in a chat under OMEMO since: it goes up encrypted, and its row keeps the original's words and header} \
    {*}$common -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set path [np_file g.png]
    $::_client message messagestore store [list [dict create timestamp 5000000 chat_jid carol@example.com \
      from_jid $acc body "look at this" server_id s own_id o1 origin_id o1 encryption omemo server_status "" \
      attachments [list [dict create url "aesgcm://up.example/g.png#$::np_key" name g.png path $path size 4 mime image/png]]]]
    np_stub_uploads
    try {
        tacky message forward -acc $acc -chat carol@example.com -id [row_id $acc carol@example.com 5000000] -to bob@example.com
        {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 500"
        $::_client omemo set_enabled -jid bob@example.com -value 1
        $::_client conn clear
        tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get [np_row bob@example.com] id]
        {*}[dict get [lindex $::uploads end] -command] "aesgcm://up.example/g2.png#$::np_key"
        set raw [lindex [$::_client message messagestore rows bob@example.com] end]
        list [lmap u $::uploads { dict get $u -encrypt }] [llength [np_messages]] [dict get $raw body] \
            [expr {[dict get $raw forward] ne ""}] [dict get $raw encryption]
    } finally { np_unstub_uploads; file delete -force [file dirname $path] }
} -result {{0 1} 0 {look at this} 1 omemo}

foreach {on enc} {1 omemo 0 {}} {
    test never-plain-a-line-written-before-the-switch-$on "a line written in the clear that has not left; the chat is put under OMEMO ($on): it goes as the chat does now" \
        {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client message messagestore store [list [dict create timestamp 6000000 chat_jid bob@example.com \
          from_jid $acc body "an early word" server_id "" own_id w1 origin_id w1 encryption "" server_status pending]]
        $::_client omemo set_enabled -jid bob@example.com -value $on
        $::_client conn clear
        $::_client message RetrySend {chat_jid bob@example.com own_id w1 body "an early word" encryption ""}
        list [dict get [lindex [$::_client message messagestore rows bob@example.com] end] encryption] \
            [lmap m [np_messages] { xsearch $m body -get body }]
    } -result [list $enc [if {!$on} {list "an early word"}]]
}

test never-plain-a-line-queued-offline-before-the-switch {a line typed in the clear with no stream, which the session holds; the chat is put under OMEMO: it comes off the session's queue and waits to go encrypted} \
    {*}$common -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    tacky message send -acc $acc -chat bob@example.com -body "typed offline"
    set oid [xsearch [lindex [np_messages] end] -get @id]
    $::_client conn clear
    $::_client omemo set_enabled -jid bob@example.com -value 1
    update
    list [expr {[list $oid bob@example.com] in [$::_client.conn get_withdrawn]}] \
        [dict get [lindex [$::_client message messagestore rows bob@example.com] end] encryption] [llength [np_messages]]
} -result {1 omemo 0}

cleanupTests

# The questions a file's upload asks before it goes: encrypted, and never to the
# contact's gateway, wherever its message is encrypted.
test never-plain-every-upload-of-an-encrypted-chat-is-encrypted-and-ours \
    {under OMEMO a file sent, one of an album and one put up ahead for a user of a gateway that takes files itself: each asked for encrypted, its name hidden, the gateway not named; in the clear each names the chat, for the gateway} \
    {*}$common -body {
        set chat 42@tg.example.org
        $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
        set path [np_file one.png]
        set two [np_file two.png]
        np_stub_uploads
        try {
            lmap on {1 0} {
                $::_client omemo set_enabled -jid $chat -value $on
                set ::uploads {}
                tacky message send_file -acc $acc -chat $chat -path $path
                tacky message send_album -acc $acc -chat $chat -files [list [dict create path $path] [dict create path $two]]
                $::_client message upload_file -chat $chat -path $path -id -4 -command list -onerror list
                lsort -unique [lmap u $::uploads {
                    list [dict get $u -encrypt] [expr {[dict get $u -hide] ne "0"}] [dict get $u -peer] }]
            }
        } finally {
            np_unstub_uploads
            file delete -force [file dirname $path]
        }
    } -result {{{1 1 {}}} {{0 0 42@tg.example.org}}}

test never-plain-a-host-s-finished-upload-goes-by-its-row \
    {uploaded for a row under OMEMO: the link, which holds the file's key, is written in no message in the clear} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        set path [np_file h.png]
        np_stub_uploads
        try {
            tacky message send_file -acc $acc -chat bob@example.com -path $path
            $::_client conn clear
            tacky message uploaded -acc $acc -chat bob@example.com -id [dict get [np_row bob@example.com] id] \
                -url aesgcm://up.example/h.png#$::np_key
            list [string match *aesgcm* [lmap s [$::_client conn get_written] { ::tacky::core::xml::write $s }]] \
                [dict get [np_row bob@example.com] encryption]
        } finally {
            np_unstub_uploads
            file delete -force [file dirname $path]
        }
    } -result {0 omemo}
