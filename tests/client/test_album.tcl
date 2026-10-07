# Albums (message send_album): several files as one message, as
# anotherim-desktop 7db7a0b sends them -- one row with every attachment, one
# <message/> with a XEP-0447 <file-sharing/> per file, the caption as body.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

# The rows in $chat as a view gets them, oldest first.
proc album_rows {chat} {
    lsort -integer -command {apply {{a b} {
        expr {[dict get $a timestamp] - [dict get $b timestamp]}
    }}} [dict get [$::_client message messagestore get latest $chat] messages]
}

# The newest row in $chat.
proc album_row {chat} { lindex [album_rows $chat] end }

proc album_messages {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}

# Record the file module's uploads instead of asking a server for slots;
# the test finishes each by calling its -command.
proc album_stub_uploads {} {
    set ::uploads {}
    rename ::tacky_file::Snit_methodupload ::tacky_file::Snit_methodupload.real
    proc ::tacky_file::Snit_methodupload {type selfns win self args} {
        lappend ::uploads $args
    }
}

proc album_unstub_uploads {} {
    rename ::tacky_file::Snit_methodupload {}
    rename ::tacky_file::Snit_methodupload.real ::tacky_file::Snit_methodupload
}

proc album_files {} {
    list [dict create url https://up.example/a.jpg name a.jpg size 10 mime image/jpeg] \
         [dict create url https://up.example/b.png name b.png size 20 mime image/png]
}

test album-urls-go-out-as-one-message \
    {two uploaded files: one stanza, two shares, the urls as the whole stand-in body} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        set msgs [album_messages]
        set st [lindex $msgs 0]
        set row [album_row bob@example.com]
        list [llength $msgs] \
             [llength [xsearch $st file-sharing -ns urn:xmpp:sfs:0]] \
             [xsearch $st file-sharing -ns urn:xmpp:sfs:0 sources url-data -gather @target] \
             [string equal [xsearch $st body -get body] "https://up.example/a.jpg\nhttps://up.example/b.png"] \
             [llength [xsearch $st fallback -ns urn:xmpp:fallback:0 body]] \
             [xsearch $st fallback -ns urn:xmpp:fallback:0 body -get @start] \
             [llength [xsearch $st x -ns jabber:x:oob]] \
             [dict get $row server_status] [llength [dict get $row content attachments]] \
             [dict get $row content caption]
    } -result {1 2 {https://up.example/a.jpg https://up.example/b.png} 1 1 {} 0 pending 2 {}}

test album-caption-reads-back-alone \
    {the caption leads the body; a reader of XEP-0447 keeps it and both shares} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] \
            -caption "  our trip  "
        set st [lindex [album_messages] 0]
        set fb [lindex [xsearch $st fallback -ns urn:xmpp:fallback:0 body] 0]
        dict set st attrs from $acc/res
        set m [$::_client message ParseMessage $st \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        list [string equal [xsearch $st body -get body] \
                "our trip\n\nhttps://up.example/a.jpg\nhttps://up.example/b.png"] \
             [xsearch $fb -get @start] [xsearch $fb -get @end] \
             [dict get $m body] [lmap a [dict get $m attachments] {dict get $a url}] \
             [dict get [album_row bob@example.com] content caption]
    } -result {1 10 59 {our trip} {https://up.example/a.jpg https://up.example/b.png} {our trip}}

test album-paths-upload-one-after-another \
    {each file goes up under the row's id in turn; the message waits for the last} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set dir [file join /tmp album_[pid]]
        file mkdir $dir
        foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
        $::_client conn clear
        album_stub_uploads
        try {
            tacky message send_album -acc $acc -chat bob@example.com \
                -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
            set row [album_row bob@example.com]
            set ts [dict get $row timestamp]
            set first [lindex $::uploads 0]
            set before [list [llength $::uploads] [dict get $first -path] \
                [expr {[dict get $first -id] == $ts}] [dict get $first -encrypt] \
                [llength [album_messages]] [dict get $row server_status]]
            {*}[dict get $first -command] https://up.example/one.jpg
            set second [lindex $::uploads 1]
            set middle [list [llength $::uploads] [dict get $second -path] [llength [album_messages]]]
            {*}[dict get $second -command] https://up.example/two.jpg
            set st [lindex [album_messages] 0]
            set row [album_row bob@example.com]
            list $before $middle [llength [album_messages]] \
                [xsearch $st file-sharing -ns urn:xmpp:sfs:0 sources url-data -gather @target] \
                [dict get $row server_status] \
                [lmap a [dict get $row content attachments] {dict get $a url}]
        } finally {
            album_unstub_uploads
            file delete -force $dir
        }
    } -result [list [list 1 /tmp/album_[pid]/one.jpg 1 0 0 uploading] \
        [list 2 /tmp/album_[pid]/two.jpg 0] 1 \
        {https://up.example/one.jpg https://up.example/two.jpg} pending \
        {https://up.example/one.jpg https://up.example/two.jpg}]

test album-failed-file-retries-from-where-it-stopped \
    {a failed upload fails the row; retry_upload goes on with the file still without a url} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set dir [file join /tmp album_[pid]]
        file mkdir $dir
        foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
        album_stub_uploads
        try {
            tacky message send_album -acc $acc -chat bob@example.com \
                -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
            {*}[dict get [lindex $::uploads 0] -command] https://up.example/one.jpg
            {*}[dict get [lindex $::uploads 1] -command] ""
            set row [album_row bob@example.com]
            set failed [dict get $row server_status]
            tacky message retry_upload -acc $acc -chat bob@example.com -timestamp [dict get $row timestamp]
            set again [lindex $::uploads 2]
            list $failed [llength $::uploads] [dict get $again -path] \
                [dict get [album_row bob@example.com] server_status]
        } finally {
            album_unstub_uploads
            file delete -force $dir
        }
    } -result [list failed 3 /tmp/album_[pid]/two.jpg uploading]

test album-pending-uploads-names-every-file \
    {pending_uploads keeps each file of an album still to go} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set dir [file join /tmp album_[pid]]
        file mkdir $dir
        foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
        album_stub_uploads
        try {
            tacky message send_album -acc $acc -chat bob@example.com \
                -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
            lmap p [tacky message pending_uploads -acc $acc] { file tail [dict get $p path] }
        } finally {
            album_unstub_uploads
            file delete -force $dir
        }
    } -result {one.jpg two.jpg}

test album-retry-send-rebuilds-the-album \
    {RetrySend of a pending album sends every share and the caption again} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set row [album_row bob@example.com]
        $::_client conn clear
        $::_client message ClearWired [dict get $row own_id]
        $::_client message RetrySend [dict create chat_jid bob@example.com \
            body [dict get $row content caption] own_id [dict get $row own_id] encryption ""]
        set st [lindex [album_messages] end]
        list [llength [xsearch $st file-sharing -ns urn:xmpp:sfs:0]] \
             [string equal [xsearch $st body -get body] \
                "hi\n\nhttps://up.example/a.jpg\nhttps://up.example/b.png"] \
             [llength [xsearch $st x -ns jabber:x:oob]]
    } -result {2 1 0}

test album-needs-two-files {one file is send_file's} \
    {*}$common -body {
        catch {tacky message send_album -acc $acc -chat bob@example.com \
            -files [lrange [album_files] 0 0]} err
        set err
    } -result {send_album: an album is two files or more}

test album-into-omemo-goes-file-by-file \
    {an encrypted chat gets a message per file and the caption after them} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set rows [album_rows bob@example.com]
        lmap r $rows {
            list [dict get $r content type] [llength [dict getdef [dict get $r content] attachments {}]]
        }
    } -result {{media 1} {media 1} {text 0}}
