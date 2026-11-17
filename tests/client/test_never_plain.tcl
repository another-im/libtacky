# file_never_plain (since 1.2.9): with the installation setting unset (on)
# every file we upload is encrypted (XEP-0454) in a chat without OMEMO
# too -- one-to-one, a room, a gateway's user -- and the share goes as its
# aesgcm:// body and OOB alone: no thumbnail, no hash, no XEP-0447 or
# SIMS source, the metadata only as legacy_file_metadata allows. At "0" a
# plain chat uploads in the clear as before.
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
    rename ::tacky_file::Snit_methodupload ::tacky_file::Snit_methodupload.real
    proc ::tacky_file::Snit_methodupload {type selfns win self args} {
        lappend ::uploads $args
    }
}
proc np_unstub_uploads {} {
    rename ::tacky_file::Snit_methodupload {}
    rename ::tacky_file::Snit_methodupload.real ::tacky_file::Snit_methodupload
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

test never-plain-one-to-one {unset, a plain one-to-one chat's file goes up encrypted and out as its aesgcm:// body and OOB alone; the row keeps the aesgcm:// url, unencrypted} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [np_send bob@example.com aesgcm://up.example/pic.png#$::np_key] enc stanza row
        list $enc {*}[np_shape $stanza] \
            [string match aesgcm://* [dict get [lindex [dict get $row content attachments] 0] url]] \
            [dict get $row encryption] [dict get $row server_status]
    } -result {1 1 1 0 0 0 0 1 {} pending}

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
    } -result {1 pic.png 0 0 0 0 -1}

test never-plain-room {a room's file goes up encrypted too, its groupchat message the aesgcm:// body and OOB} \
    {*}$common -body {
        np_join room@muc.example.com me
        $::_client omemo set_enabled -jid room@muc.example.com -value 0
        lassign [np_send room@muc.example.com?join aesgcm://up.example/pic.png#$::np_key] enc stanza row
        list $enc [xsearch $stanza -get @type] {*}[np_shape $stanza]
    } -result {1 groupchat 1 1 0 0 0 0}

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

test never-plain-retry-encrypts {retry_upload of a plain chat's failed file goes up encrypted} \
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
            list $failed [llength $::uploads] [dict get [lindex $::uploads 1] -encrypt]
        } finally {
            np_unstub_uploads
            file delete -force [file dirname $path]
        }
    } -result {failed 2 1}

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
    } -result {1 1 failed {an encrypted file cannot be sent to Telegram}}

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

cleanupTests
