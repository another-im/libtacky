# Captions (XEP-0367) seen from every side the same account has: the
# sender in a room, where the caption names the room's stanza-id and goes
# after the reflection; another device of ours in that room, live and with
# the archive read backwards; another device of ours in a one-to-one, by
# the sent carbons (XEP-0280). Two captioned files one after the other,
# each caption on its own file.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

set ::ROOM room@muc.example.com
set ::CHAT room@muc.example.com?join
set ::CD_HASH [binary encode base64 [string repeat D 32]]

proc cd_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc cd_written {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}
# The rows as {caption url} pairs, oldest first: what a page would draw.
proc cd_shape {chat} {
    lmap r [cd_rows $chat] {
        set c [dict get $r content]
        if {[dict get $c type] eq "media"} {
            list [dict getdef $c caption ""] [file tail [dict get [lindex [dict get $c attachments] 0] url]]
        } else {
            list text [dict get $c body]
        }
    }
}

# Join $::ROOM as `me`: the room vouches for occupant ids and stanza-ids
# and keeps an archive, as muc.xmpp.org and ejabberd 26.09 do.
proc cd_join {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    # On a live stream: a file sent with none waits for the next one.
    if {[$::_client conn connected_since] == 0} { $::_client conn fire_ready 0; update }
    $::_client muc join -jid $::ROOM -nick me
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} {
                j feature -var $f
            }
        }
    }]
    $::_client conn feed [j presence -from $::ROOM/me {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# A file message's children as our client sends one in the clear
# (send_file): the url as the body and OOB, the XEP-0447 share with its
# source, the body marked as the share's fallback. A list of nodes: `j`
# appends to its caller's frame, so a helper splices them with #as-is.
proc cd_file_children {id url} {
    list [j body -body $url] \
         [j origin-id -ns urn:xmpp:sid:0 -id $id] \
         [j x -ns jabber:x:oob { j url -body $url }] \
         [j file-sharing -ns urn:xmpp:sfs:0 -id fs-$id {
             j file -ns urn:xmpp:file:metadata:0 {
                 j name -body [file tail $url]
                 j media-type -body image/jpeg
                 j size -body 1234
                 j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $::CD_HASH
             }
             j sources -ns urn:xmpp:sfs:0 { j url-data -ns http://jabber.org/protocol/url-data -target $url }
         }] \
         [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }] \
         [j store -ns urn:xmpp:hints]
}
# A caption as builds before 1.4.0-beta2 sent it ($fb 1: the whole body
# marked the share's XEP-0428 fallback), or as they send it now ($fb 0:
# <attach-to/> and the words alone, issue #80).
proc cd_caption_children {id target text {fb 1}} {
    set nodes [list [j body -body $text] \
         [j origin-id -ns urn:xmpp:sid:0 -id $id] \
         [j attach-to -ns urn:xmpp:message-attaching:1 -id $target]]
    if {$fb} { lappend nodes [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }] }
    lappend nodes [j store -ns urn:xmpp:hints]
}

# The room's copy of our other device's message: our occupant id, the
# room's stanza-id $sid.
proc cd_room_file {id sid url} {
    j message -type groupchat -id $id -from $::ROOM/me {
        foreach n [cd_file_children $id $url] { j #as-is $n }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id $sid
    }
}
proc cd_room_caption {id sid target text {fb 1}} {
    j message -type groupchat -id $id -from $::ROOM/me {
        foreach n [cd_caption_children $id $target $text $fb] { j #as-is $n }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id $sid
    }
}

# The room's reflection of a message this device just wrote ($st, as
# written), with the room's stanza-id $sid.
proc cd_reflect {st sid} {
    set id [xsearch $st -get @id]
    $::_client conn feed [j message -type groupchat -id $id -from $::ROOM/me {
        foreach n [dict get $st children] { j #as-is $n }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id $sid
    }]
}

# A sent carbon of our other device's one-to-one message to bob.
proc cd_carbon {inner} {
    j message -from user@test.example.com -to user@test.example.com/res {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner }
        }
    }
}

test caption-devices-room-sender-two-files \
    {the sender in a room: two files with captions one after the other, each caption named by its own file's stanza-id after the reflection, two rows with their own words} \
    {*}$common -body {
        cd_join
        $::_client conn clear
        tacky message send_file -acc $acc -chat $::CHAT \
            -url https://up.example/1.jpg -name 1.jpg -mime image/jpeg -caption "one"
        set f1 [lindex [cd_written] end]
        cd_reflect $f1 SID-1
        set c1 [lindex [cd_written] end]
        cd_reflect $c1 SID-C1
        tacky message send_file -acc $acc -chat $::CHAT \
            -url https://up.example/2.jpg -name 2.jpg -mime image/jpeg -caption "two"
        set f2 [lindex [cd_written] end]
        cd_reflect $f2 SID-2
        set c2 [lindex [cd_written] end]
        cd_reflect $c2 SID-C2
        list [llength [cd_written]] \
             [xsearch $c1 attach-to -ns urn:xmpp:message-attaching:1 -get @id] \
             [xsearch $c2 attach-to -ns urn:xmpp:message-attaching:1 -get @id] \
             [cd_shape $::CHAT]
    } -result {4 SID-1 SID-2 {{one 1.jpg} {two 2.jpg}}}

test caption-devices-room-caption-carries-no-sfs-fallback \
    {issue #80: the sender's caption in a room is <attach-to/> and its words, no XEP-0428 fallback for the share (Dino hid the caption), and its reflection still folds into the file} \
    {*}$common -body {
        cd_join
        $::_client conn clear
        tacky message send_file -acc $acc -chat $::CHAT \
            -url https://up.example/1.jpg -name 1.jpg -mime image/jpeg -caption "one"
        cd_reflect [lindex [cd_written] end] SID-1
        set c [lindex [cd_written] end]
        cd_reflect $c SID-C1
        list [xsearch $c body -get body] [xsearch $c attach-to -ns urn:xmpp:message-attaching:1 -get @id] \
             [llength [xsearch $c fallback -ns urn:xmpp:fallback:0]] [cd_shape $::CHAT]
    } -result {one SID-1 0 {{one 1.jpg}}}

test caption-devices-room-other-device-caption-without-fallback \
    {issue #80: another device of ours in the room sending the caption without the sfs fallback (1.4.0-beta2 on), live and from the archive: one row with the caption} \
    {*}$common -body {
        cd_join
        $::_client conn feed [cd_room_file n1 SID-71 https://up.example/1.jpg]
        $::_client conn feed [cd_room_caption n1c SID-71C SID-71 "one" 0]
        cd_shape $::CHAT
    } -result {{one 1.jpg}}

test caption-devices-room-other-device-live \
    {another device of ours in the room, live: the file and its caption from our own occupant make one row, twice} \
    {*}$common -body {
        cd_join
        $::_client conn feed [cd_room_file d1 SID-11 https://up.example/1.jpg]
        $::_client conn feed [cd_room_caption d1c SID-11C SID-11 "one"]
        $::_client conn feed [cd_room_file d2 SID-12 https://up.example/2.jpg]
        $::_client conn feed [cd_room_caption d2c SID-12C SID-12 "two"]
        set rows [cd_rows $::CHAT]
        list [cd_shape $::CHAT] [lmap r $rows { dict get $r is_outgoing }] \
             [lmap r $rows { expr {[dict get $r caption_ts] > 0} }]
    } -result {{{one 1.jpg} {two 2.jpg}} {1 1} {1 1}}

test caption-devices-room-other-device-text-between \
    {a plain message of ours between two captioned files is a text row of its own, never a caption} \
    {*}$common -body {
        cd_join
        $::_client conn feed [cd_room_file e1 SID-21 https://up.example/1.jpg]
        $::_client conn feed [cd_room_caption e1c SID-21C SID-21 "one"]
        $::_client conn feed [j message -type groupchat -id e-t -from $::ROOM/me {
            j body -body "just words"
            j origin-id -ns urn:xmpp:sid:0 -id e-t
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id SID-21T
        }]
        $::_client conn feed [cd_room_file e2 SID-22 https://up.example/2.jpg]
        $::_client conn feed [cd_room_caption e2c SID-22C SID-22 "two"]
        cd_shape $::CHAT
    } -result {{one 1.jpg} {text {just words}} {two 2.jpg}}

test caption-devices-room-other-device-backwards \
    {the room's archive read newest first (the second caption, its file, the first caption, its file): each caption still lands on its own file} \
    {*}$common -body {
        cd_join
        $::_client conn feed [cd_room_caption g2c SID-32C SID-32 "two"]
        $::_client conn feed [cd_room_file g2 SID-32 https://up.example/2.jpg]
        $::_client conn feed [cd_room_caption g1c SID-31C SID-31 "one"]
        $::_client conn feed [cd_room_file g1 SID-31 https://up.example/1.jpg]
        set shape [cd_shape $::CHAT]
        list [lsort -index 0 $shape] [llength $shape]
    } -result {{{one 1.jpg} {two 2.jpg}} 2}

test caption-devices-room-caption-naming-the-origin-id-stays-text \
    {in a room an <attach-to/> names the room's stanza-id (XEP-0367 §4.1): one naming the file's origin-id or message id is a text row, live and read backwards} \
    {*}$common -body {
        cd_join
        $::_client conn feed [cd_room_file h1 SID-51 https://up.example/1.jpg]
        $::_client conn feed [cd_room_caption h1c SID-51C h1 "one"]
        $::_client conn feed [cd_room_caption h2c SID-52C h2 "two"]
        $::_client conn feed [cd_room_file h2 SID-52 https://up.example/2.jpg]
        set shape [cd_shape $::CHAT]
        list [lsort $shape] [llength $shape]
    } -result {{{text one} {text two} {{} 1.jpg} {{} 2.jpg}} 4}

test caption-devices-one-to-one-sent-carbons \
    {another device of ours in a one-to-one: the sent carbons of two captioned files, each caption naming its file's origin-id, two rows with their own words} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn feed [cd_carbon [j message -type chat -id k1 \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_file_children k1 https://up.example/1.jpg] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id k1c \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_caption_children k1c k1 "one"] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id k2 \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_file_children k2 https://up.example/2.jpg] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id k2c \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_caption_children k2c k2 "two"] { j #as-is $n } }]]
        set rows [cd_rows bob@example.com]
        list [cd_shape bob@example.com] [lmap r $rows { dict get $r is_outgoing }]
    } -result {{{one 1.jpg} {two 2.jpg}} {1 1}}

test caption-devices-one-to-one-sent-carbons-without-fallback \
    {issue #80: the sent carbons of our other device's captioned files in the new form (no sfs fallback) and the old one (the whole body the fallback) both fold, the words shown} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn feed [cd_carbon [j message -type chat -id m1 \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_file_children m1 https://up.example/1.jpg] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id m1c \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_caption_children m1c m1 "one" 0] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id m2 \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_file_children m2 https://up.example/2.jpg] { j #as-is $n } }]]
        $::_client conn feed [cd_carbon [j message -type chat -id m2c \
            -from user@test.example.com/pc -to bob@example.com { foreach n [cd_caption_children m2c m2 "two" 1] { j #as-is $n } }]]
        cd_shape bob@example.com
    } -result {{one 1.jpg} {two 2.jpg}}

test caption-devices-one-to-one-sender-two-files \
    {the sender in a one-to-one: two files with captions one after the other, each caption on its own file} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/1.jpg -name 1.jpg -mime image/jpeg -caption "one"
        tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/2.jpg -name 2.jpg -mime image/jpeg -caption "two"
        lassign [cd_written] f1 c1 f2 c2
        list [llength [cd_written]] \
             [expr {[xsearch $c1 attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq [xsearch $f1 -get @id]}] \
             [expr {[xsearch $c2 attach-to -ns urn:xmpp:message-attaching:1 -get @id] eq [xsearch $f2 -get @id]}] \
             [cd_shape bob@example.com]
    } -result {4 1 1 {{one 1.jpg} {two 2.jpg}}}

# The room's archive page: $results is a list of {rid stamp script}, each
# script a `j message ...` of the room's copy, fed as the catch-up's
# results, then the fin.
proc cd_room_archive {results} {
    set iq ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns urn:xmpp:mam:2] ne ""
                && [xsearch $st -get @to] eq $::ROOM} { set iq $st }
    }
    if {$iq eq ""} { error "no MAM query to the room was written" }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    foreach {rid stamp script} $results {
        set inner [uplevel 1 $script]
        $::_client mam onResultMessage [j message -from $::ROOM {
            j result -ns urn:xmpp:mam:2 -id $rid -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $inner
                }
            }
        }]
    }
    $::_client iq feed [j iq -type result -id [xsearch $iq -get @id] -from $::ROOM {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body [lindex $results 0]
                j last -body [lindex $results end-2]
            }
        }
    }]
}

test caption-devices-room-other-device-archive \
    {another device of ours reads both the file and its caption from the room's archive: one row with the caption} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        cd_join
        cd_room_archive {
            SID-41 2026-10-28T17:30:00Z { cd_room_file h1 SID-41 https://up.example/1.jpg }
            SID-41C 2026-10-28T17:30:01Z { cd_room_caption h1c SID-41C SID-41 "one" }
        }
        set rows [cd_rows $::CHAT]
        list [cd_shape $::CHAT] [lmap r $rows { dict get $r is_outgoing }]
    } -result {{{one 1.jpg}} 1}

test caption-devices-room-other-device-file-live-caption-archived \
    {the file came live, the caption with the archive after a reconnect: still one row with the caption} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        cd_join
        $::_client conn feed [cd_room_file i1 SID-51 https://up.example/1.jpg]
        cd_room_archive {
            SID-51C 2026-10-28T17:30:01Z { cd_room_caption i1c SID-51C SID-51 "one" }
        }
        set rows [cd_rows $::CHAT]
        list [cd_shape $::CHAT] [lmap r $rows { dict get $r is_outgoing }]
    } -result {{{one 1.jpg}} 1}

test caption-devices-room-other-device-file-archived-caption-live \
    {the file came with the archive, the caption live: still one row with the caption} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        cd_join
        cd_room_archive {
            SID-61 2026-10-28T17:30:00Z { cd_room_file k1 SID-61 https://up.example/1.jpg }
        }
        $::_client conn feed [cd_room_caption k1c SID-61C SID-61 "one"]
        set rows [cd_rows $::CHAT]
        list [cd_shape $::CHAT] [lmap r $rows { dict get $r is_outgoing }]
    } -result {{{one 1.jpg}} 1}

# A ready stream, as test_message.tcl's msg_ready.
proc cd_ready {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
}
proc cd_stamp {{ago 60}} {
    clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC
}

test caption-devices-file-read-at-a-wake-keeps-its-caption-when-moved \
    {a file and its caption read from the kernel's buffer at a wake are stored at the wake; the server's stamped copies move the file row to its stamp (Relocate), and the caption goes with it rather than naming a stamp no row has} \
    {*}$common -body {
        cd_ready
        set wake [clock microseconds]
        set fileNodes [cd_file_children w1 https://up.example/1.jpg]
        set capNodes [cd_caption_children w1c w1 "one"]
        $::_client conn feed [j message -type chat -id w1 -from bob@example.com/pc {
            foreach n $fileNodes { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id arch-w1 -by $acc
        }]
        $::_client conn feed [j message -type chat -id w1c -from bob@example.com/pc {
            foreach n $capNodes { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id arch-w1c -by $acc
        }]
        set before [cd_shape bob@example.com]
        set stored [dict get [lindex [cd_rows bob@example.com] 0] timestamp]
        $::_client conn set_heard [expr {[clock milliseconds] - 2 * 3600 * 1000}] 1
        $::_client conn fire_disconnect gone
        $::_client conn set_heard [clock milliseconds] 0
        cd_ready
        $::_client conn feed [j message -type chat -id w1 -from bob@example.com/pc {
            foreach n $fileNodes { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id arch-w1 -by $acc
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [cd_stamp 3600]
        }]
        $::_client conn feed [j message -type chat -id w1c -from bob@example.com/pc {
            foreach n $capNodes { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id arch-w1c -by $acc
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [cd_stamp 3599]
        }]
        set rows [cd_rows bob@example.com]
        set r [lindex $rows 0]
        list $before [expr {$stored >= $wake}] [llength $rows] \
             [expr {[dict get $r timestamp] < $wake}] [cd_shape bob@example.com] \
             [expr {[dict get $r caption_ts] > 0}]
    } -result {{{one 1.jpg}} 1 1 1 {{one 1.jpg}} 1}

test caption-devices-pending-file-confirmed-later-keeps-its-caption \
    {the sender's file with its caption attached at once (a one-to-one), confirmed later by the server's copy and moved to its stamp (ConfirmPending): the caption goes with it} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        cd_ready
        $::_client conn clear
        set ts [tacky message send_file -acc $acc -chat bob@example.com \
            -url https://up.example/1.jpg -name 1.jpg -mime image/jpeg -caption "hello"]
        set f [lindex [cd_written] 0]
        set status [dict get [lindex [cd_rows bob@example.com] 0] server_status]
        set before [cd_shape bob@example.com]
        # The archive's copy of the file, stamped a minute ago, as the
        # next walk hands it back before any ack settled the send.
        $::_client conn feed [cd_carbon [j message -type chat -id [xsearch $f -get @id] \
            -from user@test.example.com/res -to bob@example.com {
                foreach n [dict get $f children] { j #as-is $n }
                j delay -ns urn:xmpp:delay -from test.example.com -stamp [cd_stamp 60]
            }]]
        set rows [cd_rows bob@example.com]
        set r [lindex $rows 0]
        list $status $before [llength $rows] [dict get $r server_status] \
             [expr {[dict get $r timestamp] != $ts}] [cd_shape bob@example.com] \
             [expr {[dict get $r caption_ts] > 0}]
    } -result {pending {{hello 1.jpg}} 1 {} 1 {{hello 1.jpg}} 1}

cleanupTests
