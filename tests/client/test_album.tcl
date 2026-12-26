# Albums (message send_album): several files as one album, since 1.1.5 in
# anotherim-desktop's form (7db7a0bc) in the clear -- one row with every
# attachment; on the wire an announcement with a XEP-0447 <file-sharing/>
# per file and no source, a source message per file attached to it
# (XEP-0367), then the caption as a message of its own attached to it.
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
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {
        lappend ::uploads $args
    }
}

proc album_unstub_uploads {} {
    mock_rename ::tacky_file upload {}
    mock_rename ::tacky_file upload.real upload
}

# Two files the host uploaded itself, each with its SHA-256.
set ::H1 [binary encode base64 [string repeat A 32]]
set ::H2 [binary encode base64 [string repeat B 32]]
proc album_files {} {
    list [dict create url https://up.example/a.jpg name a.jpg size 10 mime image/jpeg hash $::H1] \
         [dict create url https://up.example/b.png name b.png size 20 mime image/png hash $::H2]
}

proc album_join {room nick} {
    # The room has said what it is here before, as any room joined once
    # has: one never heard takes nothing with content until it has
    # (test_room_unheard.tcl).
    if {[$::_client muc KeptFeatures $room] eq ""} { $::_client muc KeepFeatures $room {muc_open} }
    # On a live stream: what is uploaded with none waits for the next one.
    if {[$::_client conn connected_since] == 0} { $::_client conn fire_ready 0; update }
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    if {[llength [uplevel 1 {info locals features}]]} return
    room_asked_over $::_client $room
}

# A room whose disco#info answers $features once joined.
proc album_join_with {room nick features} {
    $::_client conn clear
    album_join $room $nick
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $room
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        $::_client conn feed [j iq -type result -from $room -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f [list http://jabber.org/protocol/muc {*}$features] { j feature -var $f }
            }
        }]
    }
    update
}

# The room's reflection of every groupchat message written so far, each
# with a stanza-id of its own (a caption there names the last file's).
proc album_reflect {room} {
    foreach m [album_messages] {
        if {[xsearch $m -get @type] ne "groupchat"} continue
        set id [xsearch $m -get @id]
        if {[info exists ::album_reflected($id)]} continue
        set ::album_reflected($id) 1
        $::_client conn feed [j message -type groupchat -id $id -from $room/me {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j stanza-id -ns urn:xmpp:sid:0 -by $room -id SID-$id
            j body -body [xsearch $m body -get body]
        }]
    }
    update
}

test album-plain-goes-in-the-desktops-form \
    {two uploaded files: an announcement with two hashed shares and no sources, then one source message per file attached to it; since 1.4.0 the announcement has a stand-in body marked whole as XEP-0447's fallback, so an archive that keeps only messages with a body (Openfire's) keeps it} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        lassign [album_messages] a s1 s2
        set row [album_row bob@example.com]
        set aid [xsearch $a -get @id]
        set fs [xsearch $a file-sharing -ns urn:xmpp:sfs:0]
        list [llength [album_messages]] \
             [xsearch $a body -get body] \
             [xsearch $a fallback -ns urn:xmpp:fallback:0 -get @for] \
             [llength [xsearch $a fallback -ns urn:xmpp:fallback:0 body -get @start]] [llength $fs] \
             [llength [xsearch $a file-sharing -ns urn:xmpp:sfs:0 sources]] \
             [xsearch $a file-sharing -ns urn:xmpp:sfs:0 file hash -gather body] \
             [llength [xsearch $a store -ns urn:xmpp:hints]] \
             [expr {[xsearch $a origin-id -ns urn:xmpp:sid:0 -get @id] eq $aid}] \
             [lmap s [list $s1 $s2] { xsearch $s body -get body }] \
             [lmap s [list $s1 $s2] { xsearch $s x -ns jabber:x:oob url -get body }] \
             [lmap s [list $s1 $s2] { expr {[xsearch $s attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq $aid} }] \
             [expr {[lmap s [list $s1 $s2] { xsearch $s sources -ns urn:xmpp:sfs:0 -get @id }]
                    eq [lmap f $fs { xsearch $f -get @id }]}] \
             [lmap s [list $s1 $s2] { xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind }] \
             [dict get $row server_status] [llength [dict get $row content attachments]] \
             [dict get $row content caption] [llength [album_rows bob@example.com]]
    } -result [list 3 {An album of 2 files} urn:xmpp:sfs:0 0 2 0 [list $::H1 $::H2] 1 1 \
        {https://up.example/a.jpg https://up.example/b.png} \
        {https://up.example/a.jpg https://up.example/b.png} {1 1} 1 {sources sources} \
        pending 2 {} 1]

test album-animation-file-carries-the-hint \
    {a file with animation 1 (since 1.3.0): its share in the announcement carries https://ns.another.im/animation/0, the other's not; the row's attachment is kind animation} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        lassign [album_files] f1 f2
        set f2 [dict create url https://up.example/c.mp4 name c.mp4 size 30 mime video/mp4 \
            hash $::H2 animation 1]
        tacky message send_album -acc $acc -chat bob@example.com -files [list $f1 $f2]
        set a [lindex [album_messages] 0]
        set row [album_row bob@example.com]
        list [lmap fs [xsearch $a file-sharing -ns urn:xmpp:sfs:0] {
                llength [xsearch $fs file animation -ns https://ns.another.im/animation/0] }] \
             [lmap att [dict get $row content attachments] { dict get $att kind }]
    } -result {{0 1} {{} animation}}

test album-source-messages-mark-their-url-body-as-the-sfs-fallback \
    {each source message's url body is marked as XEP-0447's fallback (XEP-0447 3.3, interop C14), and since 1.3.0 the OOB's too (XEP-0428)} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        lassign [album_messages] a s1 s2
        lmap s [list $s1 $s2] {
            list [lsort [xsearch $s fallback -ns urn:xmpp:fallback:0 -gather @for]] \
                [llength [xsearch $s fallback -ns urn:xmpp:fallback:0 body]]
        }
    } -result {{{jabber:x:oob urn:xmpp:sfs:0} 2} {{jabber:x:oob urn:xmpp:sfs:0} 2}}

test album-caption-is-a-message-attached-to-the-announcement \
    {the caption goes last, attached to the announcement with no sfs fallback (issue #80); the row shows it and the history has one row} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] \
            -caption "  our trip  "
        set msgs [album_messages]
        set a [lindex $msgs 0]
        set c [lindex $msgs end]
        set row [album_row bob@example.com]
        list [llength $msgs] [xsearch $c body -get body] \
             [expr {[xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq [xsearch $a -get @id]}] \
             [xsearch $c fallback -ns urn:xmpp:fallback:0 -get @for] \
             [llength [xsearch $c fallback -ns urn:xmpp:fallback:0 body]] \
             [llength [xsearch $a file-sharing -ns urn:xmpp:sfs:0 file desc]] \
             [dict get $row content caption] [expr {[dict getdef $row caption_ts 0] > [dict get $row timestamp]}] \
             [llength [album_rows bob@example.com]]
    } -result {4 {our trip} 1 {} 0 0 {our trip} 1 1}

test album-desktop-form-reads-back-as-one-album \
    {our own announcement, sources and caption, read back as another device would, make one row with both files and the caption} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set msgs [album_messages]
        # The same stanzas from bob, into a chat with him.
        foreach st $msgs {
            dict set st attrs from bob@example.com/pc
            dict set st attrs to $acc/res
            dict unset st attrs type
            dict set st attrs type chat
            $::_client conn feed $st
        }
        # Our own row and bob's: two rows, his with both urls and the caption.
        set rows [album_rows bob@example.com]
        set his [lindex [lmap r $rows { if {[dict get $r is_outgoing]} continue; set r }] 0]
        list [llength $rows] \
             [lmap a [dict get $his content attachments] { dict get $a url }] \
             [dict get $his content caption]
    } -result {2 {https://up.example/a.jpg https://up.example/b.png} hi}

test album-desktop-form-under-a-timer-reads-back-as-one-album \
    {in a chat with a XEP-0466 timer the album's announcement and caption carry it, and the bodiless announcement is a share, no implicit timer negotiation: read back as another device would, one row with both files and the caption, under the timer} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky ephemeral set_timer -acc $acc -jid bob@example.com -seconds 600
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set msgs [album_messages]
        set timed [llength [lmap st $msgs {
            if {[xsearch $st ephemeral -ns urn:xmpp:ephemeral:0 -get @timer] ne "600"} continue
            set st
        }]]
        foreach st $msgs {
            dict set st attrs from bob@example.com/pc
            dict set st attrs to $acc/res
            dict set st attrs type chat
            $::_client conn feed $st
        }
        set his [lmap r [album_rows bob@example.com] {
            if {[dict get $r is_outgoing] || [dict get $r content type] ne "media"} continue
            set r
        }]
        set row [lindex $his 0]
        list $timed [llength $his] \
             [lmap a [dict get $row content attachments] { dict get $a url }] \
             [dict get $row content caption] [dict getdef $row ttl 0] \
             [tacky ephemeral get_timer -acc $acc -jid bob@example.com]
    } -result {2 1 {https://up.example/a.jpg https://up.example/b.png} hi 600 600}

test album-paths-upload-one-after-another \
    {each file goes up under the row's id in turn, hashed before; the announcement waits for the last} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set dir [file join /tmp album_[pid]]
        file mkdir $dir
        foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
        $::_client conn clear
        album_stub_uploads
        tacky setting set -key file_never_plain -value 0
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
            # The local copies may go once they are up: the hashes were taken.
            file delete $dir/one.jpg $dir/two.jpg
            {*}[dict get $second -command] https://up.example/two.jpg
            lassign [album_messages] a s1 s2
            set row [album_row bob@example.com]
            list $before $middle [llength [album_messages]] \
                [llength [xsearch $a file-sharing -ns urn:xmpp:sfs:0 file hash]] \
                [lmap s [list $s1 $s2] { xsearch $s sources -ns urn:xmpp:sfs:0 url-data -get @target }] \
                [dict get $row server_status] \
                [lmap a [dict get $row content attachments] {dict get $a url}]
        } finally {
            tacky setting set -key file_never_plain -value ""
            album_unstub_uploads
            file delete -force $dir
        }
    } -result [list [list 1 /tmp/album_[pid]/one.jpg 1 0 0 uploading] \
        [list 2 /tmp/album_[pid]/two.jpg 0] 3 2 \
        {https://up.example/one.jpg https://up.example/two.jpg} pending \
        {https://up.example/one.jpg https://up.example/two.jpg}]

# A chat whose message goes in the clear uploads its album in the clear,
# in the desktop's form, the caption attached (the owner's report of
# 2026-12-15: an album with a caption pasted into a room without OMEMO
# went as aesgcm:// links). From 1.2.9 to 1.4.0-rc4 file_never_plain
# (unset = on) encrypted every file there and sent them one by one; the
# setting is no longer read.
foreach np {"" 1} {
    test album-plain-chat-uploads-in-the-clear-never-plain-[expr {$np eq "" ? "unset" : "on"}] \
        "an album of paths with a caption in a plain chat goes up in the clear, file_never_plain \"$np\": one row, the announcement with its hashes, the https sources and the caption, no aesgcm:// anywhere" \
        {*}$common -body {
            $::_client omemo set_enabled -jid bob@example.com -value 0
            set dir [file join /tmp album_np_[pid]]
            file mkdir $dir
            foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
            $::_client conn clear
            album_stub_uploads
            tacky setting set -key file_never_plain -value $np
            try {
                tacky message send_album -acc $acc -chat bob@example.com -caption "the trip" \
                    -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
                {*}[dict get [lindex $::uploads 0] -command] https://up.example/one.jpg
                {*}[dict get [lindex $::uploads 1] -command] https://up.example/two.jpg
                set msgs [album_messages]
                lassign $msgs a s1 s2 c
                list [llength [album_rows bob@example.com]] \
                    [lmap u $::uploads { dict get $u -encrypt }] [llength $msgs] \
                    [llength [xsearch $a file-sharing -ns urn:xmpp:sfs:0 file hash]] \
                    [lmap m [list $s1 $s2] { xsearch $m sources -ns urn:xmpp:sfs:0 url-data -get @target }] \
                    [xsearch $c body -get body] [string match *aesgcm* $msgs] \
                    [lmap a [dict get [album_row bob@example.com] content attachments] {dict get $a url}]
            } finally {
                tacky setting set -key file_never_plain -value ""
                album_unstub_uploads
                file delete -force $dir
            }
        } -result {1 {0 0} 4 2 {https://up.example/one.jpg https://up.example/two.jpg} {the trip} 0 {https://up.example/one.jpg https://up.example/two.jpg}}
}

# R1-24 of the gateway review: an album of paths to a user behind a
# registered gateway names the chat to every upload (the gateway's own
# service when it has one), one row in its form: the gateway takes the
# files in the clear, and one it does not take goes to our service in the
# clear too, as the chat's message goes (file_never_plain, unset or 0, no
# longer read since 1.4.0).
foreach {alb_np alb_enc} {0 0 "" 0} {
    test album-to-a-gateway-user-keeps-its-form-never-plain-[expr {$alb_np eq "" ? "unset" : "off"}] \
        "an album of paths to a registered gateway's user is one row whose uploads name the chat, -encrypt $alb_enc" \
        {*}$common -body {
            $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
            $::_client omemo set_enabled -jid 42@tg.example.org -value 0
            set dir [file join /tmp album_gw_[pid]]
            file mkdir $dir
            foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
            $::_client conn clear
            album_stub_uploads
            tacky setting set -key file_never_plain -value $alb_np
            try {
                tacky message send_album -acc $acc -chat 42@tg.example.org \
                    -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
                set n [llength [album_rows 42@tg.example.org]]
                {*}[dict get [lindex $::uploads 0] -command] https://tg.example/u/one.jpg
                {*}[dict get [lindex $::uploads 1] -command] https://tg.example/u/two.jpg
                list $n [lmap u $::uploads { dict get $u -peer }] \
                    [lmap u $::uploads { dict get $u -encrypt }] [llength [album_messages]] \
                    [dict get [album_row 42@tg.example.org] server_status]
            } finally {
                tacky setting set -key file_never_plain -value ""
                album_unstub_uploads
                file delete -force $dir
            }
        } -result [list 1 {42@tg.example.org 42@tg.example.org} [list $alb_enc $alb_enc] 3 pending]
}

test album-file-by-file-caption-follows-every-file \
    {sent file by file, the caption goes after every file's message, not only the last's: a first file whose upload ends last still goes before it (interop #29 wave 3, hint-2), and one that fails lets it go} \
    {*}$common -body {
        # A room with an archive and no stable ids: its album goes file by
        # file (album-in-a-room-that-says-stable-id-goes-in-the-desktops-form).
        $::_client conn configure -bound-jid user@test.example.com/res
        album_join_with plain@muc.example.com me urn:xmpp:mam:2
        set dir [file join /tmp album_cap_[pid]]
        file mkdir $dir
        foreach n {one.jpg two.jpg three.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
        set out {}
        album_stub_uploads
        try {
            # The second file is up first, the first after; then the
            # first's upload fails in a second album.
            foreach failFirst {0 1} {
                $::_client conn clear
                set ::uploads {}
                tacky message send_album -acc $acc -chat plain@muc.example.com?join -caption "the trip" \
                    -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]]
                lassign $::uploads first second
                {*}[dict get $second -command] https://up.example/two.jpg
                update
                album_reflect plain@muc.example.com
                set early [lmap m [album_messages] { xsearch $m body -get body }]
                if {$failFirst} {
                    {*}[dict get $first -onerror] "upload refused"
                } else {
                    {*}[dict get $first -command] https://up.example/one.jpg
                }
                update
                album_reflect plain@muc.example.com
                lappend out $early [lmap m [album_messages] {
                    set b [xsearch $m body -get body]
                    expr {[string match https://* $b] ? [file tail $b] : $b}
                }]
            }
        } finally {
            album_unstub_uploads
            file delete -force $dir
        }
        set out
    } -result {https://up.example/two.jpg {two.jpg one.jpg {the trip}} https://up.example/two.jpg {two.jpg {the trip}}}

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
            tacky message retry_upload -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com [dict get $row timestamp]]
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

test album-retry-send-rebuilds-the-announcement \
    {RetrySend of a pending album sends the announcement again, its stand-in body too; its sources and caption went once} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set row [album_row bob@example.com]
        $::_client conn clear
        $::_client message ClearWired [dict get $row own_id]
        $::_client message RetrySend [dict create chat_jid bob@example.com \
            body "" own_id [dict get $row own_id] encryption ""]
        set msgs [album_messages]
        set st [lindex $msgs end]
        list [llength $msgs] [llength [xsearch $st file-sharing -ns urn:xmpp:sfs:0]] \
             [llength [xsearch $st body]] [llength [xsearch $st x -ns jabber:x:oob]]
    } -result {1 2 1 0}

test album-needs-two-files {one file is send_file's} \
    {*}$common -body {
        catch {tacky message send_album -acc $acc -chat bob@example.com \
            -files [lrange [album_files] 0 0]} err
        set err
    } -result {send_album: an album is two files or more}

test album-into-omemo-goes-file-by-file \
    {an encrypted chat gets a message per file, the caption attached to the last, and the album is one row here (interop#88 bug 9)} -constraints omemoBuilt \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set rows [album_rows bob@example.com]
        lmap r $rows {
            list [dict get $r content type] [llength [dict getdef [dict get $r content] attachments {}]] \
                [dict get $r content caption]
        }
    } -result {{media 2 hi}}

test album-url-file-without-hash-goes-file-by-file \
    {a url file with no hash cannot be announced (the desktop would show nothing): the files go one by one, the caption attached to the last} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        set files [list [dict create url https://up.example/a.jpg name a.jpg mime image/jpeg] \
                        [dict create url https://up.example/b.png name b.png mime image/png hash $::H2]]
        tacky message send_album -acc $acc -chat bob@example.com -files $files -caption hi
        set msgs [album_messages]
        set c [lindex $msgs end]
        list [llength $msgs] [lmap m [lrange $msgs 0 1] { xsearch $m body -get body }] \
             [xsearch $c body -get body] \
             [expr {[xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id]
                    eq [xsearch [lindex $msgs 1] -get @id]}] \
             [lmap r [album_rows bob@example.com] { dict get $r content caption }]
    } -result {3 {https://up.example/a.jpg https://up.example/b.png} hi 1 {{} hi}}

test album-in-a-room-waits-for-the-reflection \
    {in a room the sources and the caption wait for the announcement's reflection and name its stanza-id} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        album_join room@muc.example.com me
        $::_client conn clear
        tacky message send_album -acc $acc -chat room@muc.example.com?join -files [album_files] \
            -caption hi
        set msgs [album_messages]
        set a [lindex $msgs 0]
        set before [llength $msgs]
        set aid [xsearch $a -get @id]
        $::_client conn feed [j message -type groupchat -id $aid -from room@muc.example.com/me {
            j origin-id -ns urn:xmpp:sid:0 -id $aid
            j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id SID-A
            foreach n [xsearch $a file-sharing -ns urn:xmpp:sfs:0] { j #as-is $n }
        }]
        set msgs [lrange [album_messages] $before end]
        set row [album_row room@muc.example.com?join]
        list $before [llength $msgs] \
             [lsort -unique [lmap m $msgs { xsearch $m attach-to -ns urn:xmpp:message-attaching:1 -get @id }]] \
             [lmap m $msgs { xsearch $m -get @type }] \
             [dict get $row content caption]
    } -result {1 3 SID-A {groupchat groupchat groupchat} hi}

# A room says it stamps stanza-ids by urn:xmpp:sid:0 or, as XEP-0045 has
# it (MongooseIM's rooms, which Conversations reads), by muc#stable_id;
# either with an archive takes the album form. A room with an archive and
# neither goes file by file.
test album-in-a-room-that-says-stable-id-goes-in-the-desktops-form \
    {a room advertising muc#stable_id and mam:2 gets the announcement first; one with mam:2 alone gets the files one by one} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        set out {}
        foreach {room features} {
            stable@muc.example.com {http://jabber.org/protocol/muc#stable_id urn:xmpp:mam:2}
            sid@muc.example.com {urn:xmpp:sid:0 urn:xmpp:mam:2}
            plain@muc.example.com {urn:xmpp:mam:2}
        } {
            album_join_with $room me $features
            $::_client conn clear
            tacky message send_album -acc $acc -chat $room?join -files [album_files] -caption hi
            set msgs [album_messages]
            lappend out [llength $msgs] \
                [llength [xsearch [lindex $msgs 0] file-sharing -ns urn:xmpp:sfs:0]]
        }
        set out
    } -result {1 2 1 2 2 1}

test album-retract-retracts-its-n-plus-2 \
    {retracting our album retracts the announcement, the caption and each source message} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files] -caption hi
        set ids [lmap m [album_messages] { xsearch $m -get @id }]
        set row [album_row bob@example.com]
        $::_client conn clear
        tacky message retract -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com [dict get $row timestamp]]
        set named [lmap m [album_messages] { xsearch $m retract -ns urn:xmpp:message-retract:1 -get @id }]
        list [llength $named] [expr {[lsort $named] eq [lsort $ids]}] \
             [dict get [album_row bob@example.com] retracted] [llength [album_rows bob@example.com]]
    } -result {4 1 1 1}

test album-sources-survive-a-stream-lost-without-resume \
    {the source messages wait for the server's ack: a stream lost with them unacked and not held sends them again, the same ids, on the next connect; acked, they go no more} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        lassign [album_messages] a s1 s2
        set ids [list [xsearch $s1 -get @id] [xsearch $s2 -get @id]]
        set row [album_row bob@example.com]
        set pending [llength [dict get [$::_client message messagestore rowAt bob@example.com \
            [dict get $row timestamp]] attach src_pending]]
        # The stream went and its session with it: nothing holds them.
        foreach id $ids { $::_client message ClearWired $id }
        $::_client conn clear
        $::_client message FlushAttachTails
        set again [lmap m [album_messages] { xsearch $m -get @id }]
        set same [lmap m [album_messages] { xsearch $m sources -ns urn:xmpp:sfs:0 url-data -get @target }]
        # The server acks them now (SM, or the session's ping without it).
        $::_client message OnSmAck -stanzas [album_messages]
        foreach id $ids { $::_client message ClearWired $id }
        $::_client conn clear
        $::_client message FlushAttachTails
        list $pending [expr {$again eq $ids}] $same [llength [album_messages]] \
            [llength [dict get [$::_client message messagestore rowAt bob@example.com \
                [dict get $row timestamp]] attach src_pending]]
    } -result {2 1 {https://up.example/a.jpg https://up.example/b.png} 0 0}

test album-sources-go-again-after-a-fresh-stream \
    {through a fresh stream's catch-up: the sources the session no longer holds go again once the archive walk settles} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        set ids [lmap m [lrange [album_messages] 1 end] { xsearch $m -get @id }]
        foreach id $ids { $::_client message ClearWired $id }
        $::_client conn clear
        $::_client conn fire_ready 0
        set q ""
        foreach s [$::_client conn get_written] {
            if {[xsearch $s query -ns urn:xmpp:mam:2] ne ""} { set q $s }
        }
        $::_client iq feed [j iq -type result -id [dict get $q attrs id] {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm
            }
        }]
        set sent [lmap m [album_messages] {
            if {[xsearch $m sources -ns urn:xmpp:sfs:0] eq ""} continue
            xsearch $m -get @id
        }]
        expr {[lsort $sent] eq [lsort $ids]}
    } -result 1

# A fresh stream's catch-up to its end: fire <Ready> and answer the MAM
# query it asks with an empty, complete page.
proc album_fresh_stream {} {
    $::_client conn clear
    $::_client conn fire_ready 0
    set q ""
    foreach s [$::_client conn get_written] {
        if {[xsearch $s query -ns urn:xmpp:mam:2] ne ""} { set q $s }
    }
    $::_client iq feed [j iq -type result -id [dict get $q attrs id] {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm
        }
    }]
    lmap m [album_messages] {
        if {[xsearch $m sources -ns urn:xmpp:sfs:0] eq ""} continue
        xsearch $m -get @id
    }
}

test album-sources-without-sm-go-once \
    {on a stream without SM a source message written is sent: no ack will come, and later connects do not send it again (the audit of 2026-10-26 #14); one the session replayed onto such a stream is sent too} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn set_sm 0
        album_fresh_stream
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        set row [album_row bob@example.com]
        set written [llength [album_messages]]
        set pending [llength [dict get [$::_client message messagestore rowAt bob@example.com \
            [dict get $row timestamp]] attach src_pending]]
        set again1 [album_fresh_stream]
        set again2 [album_fresh_stream]
        # Written while no stream is up: the session holds it and replays
        # it onto the next one, which has no SM either.
        $::_client conn fire_disconnect gone
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [album_files]
        set again3 [album_fresh_stream]
        set again4 [album_fresh_stream]
        list $written $pending $again1 $again2 $again3 $again4
    } -result {3 0 {} {} {} {}}

test album-in-a-room-acked-before-the-reflection \
    {SM's ack of the announcement coming before the room's reflection: the reflection still brings the stanza-id, and the sources and caption go then} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        album_join room2@muc.example.com me
        $::_client conn clear
        tacky message send_album -acc $acc -chat room2@muc.example.com?join -files [album_files] \
            -caption hi
        set a [lindex [album_messages] 0]
        set aid [xsearch $a -get @id]
        $::_client message OnSmAck -stanzas [list $a]
        set before [llength [album_messages]]
        $::_client conn feed [j message -type groupchat -id $aid -from room2@muc.example.com/me {
            j origin-id -ns urn:xmpp:sid:0 -id $aid
            j stanza-id -ns urn:xmpp:sid:0 -by room2@muc.example.com -id SID-B
            foreach n [xsearch $a file-sharing -ns urn:xmpp:sfs:0] { j #as-is $n }
        }]
        set msgs [lrange [album_messages] $before end]
        list $before [llength $msgs] \
             [lsort -unique [lmap m $msgs { xsearch $m attach-to -ns urn:xmpp:message-attaching:1 -get @id }]] \
             [dict get [album_row room2@muc.example.com?join] server_id]
    } -result {1 3 SID-B SID-B}
# -- encrypted or not at all (-require_encryption, since 1.5-rc3) ----------------

set ::KEYED "aesgcm://up.example/GET/a.jpg#[string repeat 0a 12][string repeat 1b 32]"
# What a send of WHAT (file, keyed, album, albumkeyed) into bob's chat does:
# its error's code, "" for none.
proc sealed_send {what dir args} {
    set code ""
    set cmd [switch $what {
        file { list send_file -path $dir/one.jpg }
        keyed { list send_file -url $::KEYED -name a.jpg -size 10 -mime image/jpeg }
        album { list send_album -files [list [dict create path $dir/one.jpg] [dict create path $dir/two.jpg]] -caption words }
        albumkeyed { list send_album -files [list [dict create url $::KEYED name a.jpg size 1 mime image/jpeg hash $::H1] \
            [dict create url $::KEYED name b.jpg size 1 mime image/jpeg hash $::H2]] }
    }]
    if {[catch {tacky message {*}$cmd -acc $::acc -chat bob@example.com {*}$args} r o]} { set code [dict get $o -errorcode] }
    return $code
}
proc sealed_env {body} {
    set dir [file join /tmp album_sealed_[pid]]
    file mkdir $dir
    foreach n {one.jpg two.jpg} { set f [open $dir/$n w]; puts -nonewline $f data; close $f }
    album_stub_uploads
    $::_client conn clear
    try { uplevel 1 [list set dir $dir]; uplevel 1 $body } finally {
        album_unstub_uploads
        file delete -force $dir
    }
}
# Every word written since, and what a wire must never have.
proc sealed_leaks {} {
    set all [join [lmap s [$::_client conn get_written] { ::tacky::core::xml::write $s }]]
    list [llength [album_messages]] [regexp {aesgcm|1b1b1b} $all]
}

foreach what {file keyed album albumkeyed} {
    test album-sealed-only-refused-$what \
        "require_encryption ($what): in a chat in the clear and in one that has not said what it is, the call fails, nothing is stored, put up or written" \
        {*}$common -body [string map [list @WHAT@ $what] {
            sealed_env {
                $::_client omemo set_enabled -jid bob@example.com -value 0
                set out [list [sealed_send @WHAT@ $dir -require_encryption 1]]
                $::_client omemo set_enabled -jid bob@example.com -value 1
                mock_rename ::tacky_omemo ChatState ChatState.real
                mock_proc ::tacky_omemo ChatState {jid} { return {enabled 1 reason mode_pending} }
                try { lappend out [sealed_send @WHAT@ $dir -require_encryption 1] } finally {
                    mock_rename ::tacky_omemo ChatState {}
                    mock_rename ::tacky_omemo ChatState.real ChatState
                }
                lappend out [llength [album_rows bob@example.com]] [llength $::uploads] [sealed_leaks]
            }
            set out
        }] -result {{TACKY_MESSAGE SEND NOT_ENCRYPTED} {TACKY_MESSAGE SEND NOT_ENCRYPTED} 0 0 {0 0}}
}

test album-sealed-only-the-store-fails-on-the-first-look {
    require_encryption: after a restart the store fails as the kept marks are
    read: the retry is an error each time, not once and then in the clear; the
    store well again, the file is still one that goes encrypted or not at all
} {*}$common -body {
    sealed_env {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        sealed_send file $dir -require_encryption 1
        $::_client omemo set_enabled -jid bob@example.com -value 0
        {*}[dict get [lindex $::uploads 0] -command] $::KEYED
        set row [lindex [album_rows bob@example.com] 0]
        set marks [$::_client message httpupload info vars SealedOnlyRows]
        set var [$::_client message httpupload info vars store]
        set store [set $var]
        set $marks -
        proc ::sealed_store_fails {args} { error "disk I/O error" }
        set out {}
        set $var ::sealed_store_fails
        try {
            foreach _ {1 2} { lappend out [catch {$::_client message httpupload SealedRows}] [set $marks] }
        } finally {
            set $var $store
            rename ::sealed_store_fails {}
        }
        set n [llength $::uploads]
        tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get $row id]
        lappend out [dict get [lindex [album_rows bob@example.com] 0] server_status] [expr {[llength $::uploads] - $n}] [sealed_leaks]
    }
    set out
} -result {1 - 1 - failed 0 {0 0}}

foreach what {file album} {
    foreach {when restart} {at-once 0 after-a-restart 1} {
        test album-sealed-only-$what-looked-at-again-$when \
            "require_encryption ($what): OMEMO switched off while the file went up: the row fails and holds its link here, nothing is written; a retry in the clear chat fails too ($when); with OMEMO on again it goes up encrypted" \
            {*}$common -body [string map [list @WHAT@ $what @RESTART@ $restart] {
                sealed_env {
                    $::_client omemo set_enabled -jid bob@example.com -value 1
                    set out [list [sealed_send @WHAT@ $dir -require_encryption 1]]
                    lappend out [dict get [lindex $::uploads 0] -encrypt]
                    $::_client omemo set_enabled -jid bob@example.com -value 0
                    {*}[dict get [lindex $::uploads 0] -command] $::KEYED
                    set row [lindex [album_rows bob@example.com] 0]
                    lappend out [dict get $row server_status] [dict get $row fail_reason] [sealed_leaks]
                    if {@RESTART@} { set [$::_client message httpupload info vars SealedOnlyRows] - }
                    set n [llength $::uploads]
                    tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get $row id]
                    lappend out [dict get [lindex [album_rows bob@example.com] 0] server_status] [expr {[llength $::uploads] - $n}]
                    $::_client omemo set_enabled -jid bob@example.com -value 1
                    tacky message retry_upload -acc $acc -chat bob@example.com -id [dict get $row id]
                    lappend out [dict get [lindex $::uploads end] -encrypt] [lindex [sealed_leaks] 1]
                }
                set out
            }] -result {{} 1 failed upload {0 0} failed 0 1 0}
    }
}

test album-sealed-only-file-held-after-a-wait \
    {require_encryption (file): it is up in the clear and waits for the chat to say what it is; OMEMO is switched off meanwhile: asked again it fails and nothing is written} \
    {*}$common -body {
        sealed_env {
            $::_client omemo set_enabled -jid bob@example.com -value 1
            set out [list [sealed_send file $dir -require_encryption 1]]
            set row [lindex [album_rows bob@example.com] 0]
            set ::held {}
            mock_rename ::tacky_message_httpupload clearStops clearStops.real
            mock_proc ::tacky_message_httpupload clearStops {chatJid oid ts att again} {
                if {$::held ne {}} { return 0 }
                set ::held $again
                return 1
            }
            try {
                $::_client message OnUploaded bob@example.com [dict get $row own_id] [dict get $row timestamp] \
                    [dict create path $dir/one.jpg name one.jpg mime image/jpeg size 4] "" https://up.example/GET/plain.jpg
                lappend out [expr {$::held ne {}}]
                $::_client omemo set_enabled -jid bob@example.com -value 0
                {*}$::held
                lappend out [dict get [lindex [album_rows bob@example.com] 0] server_status] [sealed_leaks]
            } finally {
                mock_rename ::tacky_message_httpupload clearStops {}
                mock_rename ::tacky_message_httpupload clearStops.real clearStops
            }
        }
        set out
    } -result {{} 1 failed {0 0}}

foreach what {file album} {
    test album-sealed-only-$what-last-look \
        "require_encryption ($what): its row in the clear by the time its files are up, though the chat reads as encrypted and nothing else stops it: it fails and no link is written; one that goes as it should is held no longer, here and in the store" \
        {*}$common -body [string map [list @WHAT@ $what] {
            sealed_env {
                $::_client omemo set_enabled -jid bob@example.com -value 1
                set marks {llength [[$::_client store] module_prefix [$::_client account_id] message_sealed_only ""]}
                sealed_send @WHAT@ $dir -require_encryption 1
                set out [eval $marks]
                set row [lindex [album_rows bob@example.com] 0]
                set ts [dict get $row timestamp]
                set oid [dict get [$::_client message messagestore rowAt bob@example.com $ts] own_id]
                mock_rename ::tacky_message_sealing encryptsNow encryptsNow.real
                mock_proc ::tacky_message_sealing encryptsNow {args} { return 0 }
                try {
                    if {"@WHAT@" eq "file"} {
                        $::_client message OnUploaded bob@example.com $oid $ts \
                            [dict create path $dir/one.jpg name one.jpg mime image/jpeg size 4] "" https://up.example/GET/plain.jpg
                    } else {
                        $::_client message messagestore setEncryption bob@example.com $ts ""
                        foreach i {0 1} { $::_client message OnAlbumUploaded bob@example.com $oid $ts $i https://up.example/GET/$i.jpg }
                    }
                } finally {
                    mock_rename ::tacky_message_sealing encryptsNow {}
                    mock_rename ::tacky_message_sealing encryptsNow.real encryptsNow
                }
                lappend out [dict get [lindex [album_rows bob@example.com] 0] server_status] [llength [album_messages]]
                set ::uploads {}
                set n [eval $marks]
                sealed_send @WHAT@ $dir -require_encryption 1
                for {set i 0} {$i < [llength $::uploads]} {incr i} { {*}[dict get [lindex $::uploads $i] -command] $::KEYED }
                lappend out [expr {[eval $marks] - $n}]
            }
            set out
        }] -result {2 failed 0 0}
}

test album-sealed-only-off-is-as-before \
    {without the option a link with a key goes into a chat in the clear as it always did, and one asked for with 0 too} \
    {*}$common -body {
        sealed_env {
            $::_client omemo set_enabled -jid bob@example.com -value 0
            set out [list [sealed_send keyed $dir] [sealed_send keyed $dir -require_encryption 0] [sealed_leaks]]
        }
        set out
    } -result {{} {} {2 1}}

test album-of-links-with-a-key-in-the-clear-names-no-file \
    {an album the host put up encrypted, into a chat in the clear: no announcement, whose hashes and thumbnails would tell of the files; each goes as send_file sends such a link, alone in its message} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_album -acc $acc -chat bob@example.com -files [list \
            [dict create url $::KEYED name a.jpg size 1 mime image/jpeg hash $::H1] \
            [dict create url $::KEYED name b.jpg size 1 mime image/jpeg hash $::H2]]
        list [llength [album_rows bob@example.com]] \
            [lmap m [album_messages] { expr {[xsearch $m body -get body] eq $::KEYED} }] \
            [lsort -unique [lmap m [album_messages] {
                list [llength [xsearch $m file-sharing]] [llength [xsearch $m sources]] \
                    [regexp "a.jpg.*$::H1|$::H1|$::H2" [::tacky::core::xml::write $m]]
            }]]
    } -result {2 {1 1} {{0 0 0}}}

test album-sealed-only-holds-every-file-of-one-that-goes-as-rows-of-their-own \
    {require_encryption on an album that goes file by file as rows of their own: each row is held to it, so OMEMO switched off meanwhile fails each and puts nothing up in the clear} \
    {*}$common -body {
        set out {}
        sealed_env {
            $::_client omemo set_enabled -jid bob@example.com -value 1
            mock_rename ::tacky_message_writers carried carried.real
            mock_proc ::tacky_message_writers carried {chat} { return 1 }
            try {
                sealed_send album $dir -require_encryption 1
            } finally {
                mock_rename ::tacky_message_writers carried {}
                mock_rename ::tacky_message_writers carried.real carried
            }
            $::_client omemo set_enabled -jid bob@example.com -value 0
            set n [llength $::uploads]
            foreach u $::uploads { {*}[dict get $u -command] $::KEYED }
            set out [list $n [lmap r [album_rows bob@example.com] { dict get $r server_status }] [sealed_leaks]]
        }
        set out
    } -result {2 {failed failed} {0 0}}
