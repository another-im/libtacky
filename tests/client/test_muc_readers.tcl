# Unit tests for a room's readers: the occupants' XEP-0333 displayed markers
# kept per reader (chat_reader), `message readers`, `message <Readers>`
# (markers.tcl RoomMarker), and the markers we send a room (RoomDisplayed,
# since 1.2.20; since 1.2.22 private rooms alone unless room_markers_public
# is "1", RoomMarkersAllowed).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set readers_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com
set CHAT room@muc.example.com?join

proc rd_presence {nick occ {real ""} {self 0}} {
    j presence -from $::ROOM/$nick {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            if {$real ne ""} {
                j item -role participant -affiliation member -jid $real
            } else {
                j item -role participant -affiliation member
            }
            if {$self} { j status -code 110 }
        }
    }
}

# Join $::ROOM as `me` (occupant id occ-me when the room vouches for ids).
proc rd_join {{features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0}}} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    set occ [expr {"urn:xmpp:occupant-id:0" in $features ? "occ-me" : ""}]
    c.conn feed [rd_presence me $occ "" 1]
}

# Send `body` and feed its echo back with the room's stanza-id $sid.
proc rd_send {body sid} {
    c message send -chat $::CHAT -body $body
    set st [lindex [c.conn get_written] end]
    set oid [xsearch $st -get @id]
    c.conn feed [j message -type groupchat -id $oid -from $::ROOM/me {
        j body -body $body
        j origin-id -ns urn:xmpp:sid:0 -id $oid
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM
    }]
    return $st
}

# An occupant's message, markable, with the room's stanza-id $sid.
proc rd_incoming {nick occ body sid} {
    c.conn feed [j message -type groupchat -id m-$sid -from $::ROOM/$nick {
        j body -body $body
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j markable -ns urn:xmpp:chat-markers:0
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM
    }]
}

proc rd_displayed {nick occ sid} {
    c.conn feed [j message -type groupchat -id d-$nick-$sid -from $::ROOM/$nick {
        j displayed -ns urn:xmpp:chat-markers:0 -id $sid
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
    }]
}

proc rd_ts {sid} { c message messagestore serverIdTs $::CHAT $sid }

proc rd_readers {{ts 0}} {
    lmap r [c message readers -chat $::CHAT -id [row_id_of c $::CHAT $ts]] {
        list [dict get $r reader] [dict get $r nick] [dict get $r real_jid]
    }
}

proc rd_status {sid} {
    dict get [c message messagestore rowAt $::CHAT [rd_ts $sid]] remote_status
}

proc rd_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 1] ne $name} continue
        set a [lrange $e 2 end]
        if {$name eq "<Readers>"} {
            list [dict get $a -reader] [dict get $a -nick]
        } else {
            list [dict get $a -timestamp] [dict get $a -remote_status]
        }
    }
}

test muc-readers-marker-counts-occupant-and-reads-ours \
    {an occupant's displayed marker on our room message makes them its reader and the message read} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "hello room" s1
        set ::_emitted {}
        rd_displayed alice occ-a s1
        list [rd_readers [rd_ts s1]] [rd_status s1] [rd_events <Readers>] \
            [llength [rd_events <Status>]]
    } -result {{{occ:occ-a alice {}}} read {{occ:occ-a alice}} 1}

test muc-readers-later-marker-covers-earlier-messages \
    {a marker on someone else's later message counts its sender as a reader of ours before it} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        c.conn feed [rd_presence bob occ-b]
        rd_send "one" s1
        rd_send "two" s2
        rd_incoming alice occ-a "from alice" s3
        rd_displayed bob occ-b s3
        rd_displayed alice occ-a s1
        list [llength [rd_readers [rd_ts s1]]] [llength [rd_readers [rd_ts s2]]] \
            [rd_readers [rd_ts s3]] [rd_status s2]
    } -result {2 1 {{occ:occ-b bob {}}} read}

test muc-readers-leave-out-the-author \
    {a message's readers leave out its author, whose marker on a later line covers their own: by occupant id, and by nick in a room without ids (interop #40)} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        c.conn feed [rd_presence bob occ-b]
        rd_incoming alice occ-a "from alice" s1
        rd_incoming bob occ-b "from bob" s2
        rd_displayed alice occ-a s2
        rd_displayed bob occ-b s2
        list [rd_readers [rd_ts s1]] [rd_readers [rd_ts s2]] [llength [rd_readers]]
    } -result {{{occ:occ-b bob {}}} {{occ:occ-a alice {}}} 2}

test muc-readers-leave-out-the-author-without-occupant-ids \
    {in a room without occupant ids the author is left out by nick, whether the room named them by real JID or by nick} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:sid:0}
        c.conn feed [rd_presence alice "" alice@example.org/phone]
        c.conn feed [rd_presence carol ""]
        rd_incoming alice "" "from alice" s1
        rd_incoming carol "" "from carol" s2
        rd_incoming carol "" "again" s3
        rd_displayed alice "" s3
        rd_displayed carol "" s3
        list [rd_readers [rd_ts s1]] [rd_readers [rd_ts s2]]
    } -result {{{nick:carol carol {}}} {{jid:alice@example.org alice alice@example.org}}}

test muc-readers-move-only-forward \
    {an older marker after a newer one from the same reader changes nothing and tells nothing} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_send "two" s2
        rd_displayed alice occ-a s2
        set ::_emitted {}
        rd_displayed alice occ-a s1
        list [rd_readers [rd_ts s2]] [rd_events <Readers>]
    } -result {{{occ:occ-a alice {}}} {}}

test muc-readers-one-person-under-two-nicks \
    {a reader who changed nick is one reader, by the occupant id the room vouches for} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_send "two" s2
        rd_displayed alice occ-a s1
        c.conn feed [rd_presence alicia occ-a]
        rd_displayed alicia occ-a s2
        rd_readers
    } -result {{occ:occ-a alicia {}}}

test muc-readers-real-jid-without-occupant-ids \
    {in a room without occupant ids a reader is the real JID the room shows} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:sid:0}
        c.conn feed [rd_presence alice "" alice@example.org/phone]
        c.conn feed [rd_presence carol ""]
        rd_send "one" s1
        rd_displayed alice "" s1
        rd_displayed carol "" s1
        lsort [rd_readers]
    } -result {{jid:alice@example.org alice alice@example.org} {nick:carol carol {}}}

test muc-readers-own-marker-is-no-reader \
    {our own displayed marker reflected by the room makes us no reader} \
    {*}$readers_env -body {
        rd_join
        rd_send "one" s1
        rd_displayed me occ-me s1
        list [rd_readers] [expr {[rd_status s1] eq "read"}]
    } -result {{} 0}

test muc-readers-unknown-target-ignored \
    {a marker naming a message we do not hold counts no one} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_displayed alice occ-a nowhere
        rd_readers
    } -result {}

test muc-readers-marker-by-our-own-id-counts \
    {a marker that names our message by the id we gave it, though the room stamped it, counts as one by the room's} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        set oid [xsearch [rd_send "one" s1] -get @id]
        rd_displayed alice occ-a $oid
        list [rd_readers [rd_ts s1]] [rd_status s1]
    } -result {{{occ:occ-a alice {}}} read}

# A `displayed` of an occupant as the room's archive has it.
proc rd_archived_displayed {queryid id nick occ sid} {
    j result -ns urn:xmpp:mam:2 -id $id -queryid $queryid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2026-11-01T10:00:00Z
            j message -type groupchat -id d-$id -from $::ROOM/$nick {
                j displayed -ns urn:xmpp:chat-markers:0 -id $sid
                j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
            }
        }
    }
}

test muc-readers-of-the-rooms-archive-are-told-when-it-settles \
    {markers read out of the room's archive are told when its page is in: each reader once, however many of theirs it held, and each row once} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
        rd_send "one" s1
        rd_send "two" s2
        set iq ""
        foreach st [c.conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $::ROOM} { set iq $st }
        }
        set q [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set ::_emitted {}
        tacky_mam_answer $iq [list [rd_archived_displayed $q a1 alice occ-a s1] \
            [rd_archived_displayed $q a2 alice occ-a s2] [rd_archived_displayed $q a3 bob occ-b s1]] false c
        set names [dict create [rd_ts s1] s1 [rd_ts s2] s2]
        list [rd_status s1] [rd_status s2] [rd_events <Readers>] \
            [lmap e [rd_events <Status>] { lreplace $e 0 0 [dict get $names [lindex $e 0]] }]
    } -result {read read {{occ:occ-a alice} {occ:occ-b bob}} {{s1 read} {s2 read}}}

test muc-readers-marker-not-stored-as-message \
    {a room's bodyless marker is no row of the chat} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_displayed alice occ-a s1
        llength [c message messagestore rows $::CHAT]
    } -result 1

test muc-readers-none-for-a-1to1-chat \
    {a 1:1 chat answers no readers} \
    {*}$readers_env -body {
        c message readers -chat juliet@example.com
    } -result {}

test muc-readers-our-room-message-is-markable \
    {what we send a room asks for read markers and no receipt} \
    {*}$readers_env -body {
        rd_join
        set st [rd_send "one" s1]
        list [llength [xsearch $st markable -ns urn:xmpp:chat-markers:0]] \
            [llength [xsearch $st request -ns urn:xmpp:receipts]]
    } -result {1 0}

# A private room's disco#info (members-only, non-anonymous): since 1.2.22
# the rooms that get our markers by default.
set PRIVATE {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0
    muc_membersonly muc_nonanonymous}

proc rd_sent_displayed {} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "message"} continue
        set id [xsearch $st displayed -ns urn:xmpp:chat-markers:0 -get @id]
        if {$id ne ""} {
            lappend out [list [xsearch $st -get @to] [xsearch $st -get @type] $id \
                [llength [xsearch $st store -ns urn:xmpp:hints]]]
        }
    }
    return $out
}

# The client's owner, as a backend answers it: send_chat_markers "0".
proc rd_markers_off {} {
    proc [c cget -owner] {args} {
        if {$args eq {setting get -key send_chat_markers}} { return 0 }
        error "no $args"
    }
}

# The client's owner, as a backend answers it: room_markers_public "1".
proc rd_public_on {} {
    proc [c cget -owner] {args} {
        if {$args eq {setting get -key room_markers_public}} { return 1 }
        error "no $args"
    }
}

test muc-readers-reading-a-room-marks-newest-markable \
    {reading a room sends one groupchat displayed with <store/> for the newest markable message of others, once} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_incoming alice occ-a "hi" s1
        rd_send "mine" s2
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        rd_sent_displayed
    } -result {{room@muc.example.com groupchat s1 1}}

test muc-readers-later-read-marks-again-never-back \
    {a later message read is marked again; an earlier one after it is not} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_incoming alice occ-a "one" s1
        rd_incoming bob occ-b "two" s2
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        lmap d [rd_sent_displayed] { lindex $d 2 }
    } -result {s1 s2}

# A private room keeping no archive: no urn:xmpp:sid:0, no stanza-ids.
set PRIVATE_NOARCHIVE {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0
    muc_membersonly muc_nonanonymous}

test muc-readers-no-archive-room-marks-by-the-message-id \
    {in a room that gives no stanza-id our displayed marker names the message by the id its sender gave it, its origin-id, else its id attribute (since 1.3.0)} \
    {*}$readers_env -body {
        rd_join $::PRIVATE_NOARCHIVE
        c.conn feed [j message -type groupchat -id a-1 -from $::ROOM/alice {
            j body -body "one"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
            j markable -ns urn:xmpp:chat-markers:0
        }]
        set t1 [c message messagestore maxTimestamp $::CHAT]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT $t1]
        c.conn feed [j message -type groupchat -id b-2 -from $::ROOM/bob {
            j body -body "two"
            j origin-id -ns urn:xmpp:sid:0 -id o-2
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j markable -ns urn:xmpp:chat-markers:0
        }]
        set t2 [c message messagestore maxTimestamp $::CHAT]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT $t2]
        lmap d [rd_sent_displayed] { lindex $d 2 }
    } -result {a-1 o-2}

test muc-readers-no-archive-room-takes-markers-by-the-message-id \
    {in a room that gives no stanza-id an occupant's marker naming our message's id, or another occupant's origin-id, counts its reader and reads ours; it never lands on a message the room gave a stanza-id (since 1.3.0)} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}
        c.conn feed [rd_presence alice occ-a]
        c.conn feed [rd_presence bob occ-b]
        c message send -chat $::CHAT -body "mine"
        set oid [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [j message -type groupchat -id $oid -from $::ROOM/me {
            j body -body "mine"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        }]
        set mine [c message messagestore maxTimestamp $::CHAT]
        c.conn feed [j message -type groupchat -id b-1 -from $::ROOM/bob {
            j body -body "from bob"
            j origin-id -ns urn:xmpp:sid:0 -id o-b1
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
        }]
        set bobs [c message messagestore maxTimestamp $::CHAT]
        rd_displayed alice occ-a $oid
        set first [list [rd_readers $mine] [dict get [c message messagestore rowAt $::CHAT $mine] remote_status]]
        rd_displayed alice occ-a o-b1
        list {*}$first [rd_readers $bobs]
    } -result {{{occ:occ-a alice {}}} read {{occ:occ-a alice {}}}}

test muc-readers-unmarkable-message-not-marked \
    {a room message that did not ask for markers gets none} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        c.conn feed [j message -type groupchat -id plain -from $::ROOM/alice {
            j body -body "no markable"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by $::ROOM
        }]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        rd_sent_displayed
    } -result {}

test muc-readers-marks-the-markable-one-behind-an-unmarkable \
    {a newer message of a client that asks for no markers does not hide the markable one before it} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_incoming alice occ-a "markable" s1
        c.conn feed [j message -type groupchat -id plain -from $::ROOM/bob {
            j body -body "no markable"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j stanza-id -ns urn:xmpp:sid:0 -id s2 -by $::ROOM
        }]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        lmap d [rd_sent_displayed] { lindex $d 2 }
    } -result {s1}

test muc-readers-markers-off-sends-none \
    {send_chat_markers=0 stops the room's displayed marker} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_markers_off
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        set sent [rd_sent_displayed]
        rename [c cget -owner] {}
        set sent
    } -result {}

# Since 1.2.22 (the user's ruling of 2026-11-18): by default only a
# private room (members-only and non-anonymous) gets our markers.
test muc-readers-open-room-sends-none \
    {an open non-anonymous room gets no displayed marker by default} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 muc_open muc_nonanonymous muc_public}
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        rd_sent_displayed
    } -result {}

test muc-readers-semi-anonymous-room-sends-none \
    {a members-only room that hides real JIDs gets no displayed marker by default} \
    {*}$readers_env -body {
        rd_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 muc_membersonly muc_semianonymous}
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        rd_sent_displayed
    } -result {}

test muc-readers-public-setting-on-sends \
    {room_markers_public "1" sends the marker to a room that is not private} \
    {*}$readers_env -body {
        rd_join
        rd_public_on
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        set sent [rd_sent_displayed]
        rename [c cget -owner] {}
        set sent
    } -result {{room@muc.example.com groupchat s1 1}}

test muc-readers-markers-off-beats-public-setting \
    {send_chat_markers "0" sends no room marker even with room_markers_public "1"} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        proc [c cget -owner] {args} {
            switch -- $args {
                {setting get -key send_chat_markers} { return 0 }
                {setting get -key room_markers_public} { return 1 }
            }
            error "no $args"
        }
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        set sent [rd_sent_displayed]
        rename [c cget -owner] {}
        set sent
    } -result {}

# Join $::ROOM as `me` without answering the room's disco#info yet: the
# disco#info request is returned, for rd_join_answer.
proc rd_join_begin {} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    return $q
}

proc rd_join_answer {q features} {
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    c.conn feed [rd_presence me occ-me "" 1]
}

test muc-readers-unknown-room-held-then-sent \
    {a read before the room says what it is is held, and marked once it says it is private, at the newest read} \
    {*}$readers_env -body {
        set q [rd_join_begin]
        rd_incoming alice occ-a "one" s1
        rd_incoming bob occ-b "two" s2
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        set before [rd_sent_displayed]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        rd_join_answer $q $::PRIVATE
        set after [rd_sent_displayed]
        list $before [lmap d $after { lindex $d 2 }]
    } -result {{} s2}

test muc-readers-a-held-read-is-told-once \
    {a read held until the room answered is told then and no more held: another answer of the room tells nothing the host has not marked} \
    {*}$readers_env -body {
        set q [rd_join_begin]
        rd_incoming alice occ-a "one" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        rd_join_answer $q $::PRIVATE
        rd_incoming bob occ-b "two" s2
        c message mark_own_read -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        c bus publish muc:<RoomInfo> -jid $::ROOM -info [c muc room_info -jid $::ROOM]
        lmap d [rd_sent_displayed] { lindex $d 2 }
    } -result {s1}

test muc-readers-unknown-room-held-then-dropped-when-public \
    {a held read is not marked when the room then says it is not private} \
    {*}$readers_env -body {
        set q [rd_join_begin]
        rd_incoming alice occ-a "one" s1
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        rd_join_answer $q {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 muc_open}
        rd_sent_displayed
    } -result {}

test muc-readers-gateway-public-room-sends-none \
    {a gateway's room whose disco#info says muc_public (a Matrix room anyone may join) gets no marker by default} \
    {*}$readers_env -body {
        c roster StoreItem [j item -jid matrix.example.com -name Matrix -subscription both]
        set ::ROOM r-1@matrix.example.com
        set ::CHAT $::ROOM?join
        try {
            rd_join {http://jabber.org/protocol/muc muc_open muc_public muc_nonanonymous urn:xmpp:sid:0}
            rd_incoming alice "" "from Matrix" m1
            c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts m1]]
            list [c file AtGateway $::ROOM] [rd_sent_displayed]
        } finally {
            set ::ROOM room@muc.example.com
            set ::CHAT $::ROOM?join
        }
    } -result {1 {}}

test muc-readers-gateway-room-held-until-its-disco \
    {a gateway's room read before its disco#info answers this session is held, then marked} \
    {*}$readers_env -body {
        c roster StoreItem [j item -jid telegram.example.com -name Telegram -subscription both]
        set ::ROOM tg-200@telegram.example.com
        set ::CHAT $::ROOM?join
        try {
            set q [rd_join_begin]
            rd_incoming alice occ-a "from Telegram" 4712
            c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts 4712]]
            set before [rd_sent_displayed]
            rd_join_answer $q {http://jabber.org/protocol/muc muc_hidden muc_nonanonymous muc_open urn:xmpp:sid:0}
            list $before [rd_sent_displayed]
        } finally {
            set ::ROOM room@muc.example.com
            set ::CHAT $::ROOM?join
        }
    } -result {{} {{tg-200@telegram.example.com groupchat 4712 1}}}

test muc-readers-not-in-the-room-held-until-joined \
    {a private room read while we are not its occupant (followed over MUC/Sub, or the join lost) gets no groupchat displayed; the read is marked once the room takes us (r14 review L4)} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_incoming alice occ-a "one" s1
        # Out of the room, as a ghost is: the room's unavailable for us.
        c.conn feed [j presence -type unavailable -from $::ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member
                j status -code 110
                j status -code 333
            }
        }]
        set in [c muc is_joined -jid $::ROOM]
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s1]]
        set before [rd_sent_displayed]
        c.conn clear
        rd_join $::PRIVATE
        list $in $before [lmap d [rd_sent_displayed] { lindex $d 2 }]
    } -result {0 {} s1}

test muc-readers-own-reflected-marker-ignored \
    {our marker reflected by the room makes no reader and reads nothing of ours} \
    {*}$readers_env -body {
        rd_join $::PRIVATE
        rd_send "mine" s1
        rd_incoming alice occ-a "hi" s2
        c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts s2]]
        set ::_emitted {}
        rd_displayed me occ-me s2
        list [rd_readers] [rd_status s1] [llength [rd_events <Readers>]]
    } -result {{} none 0}

test muc-readers-gateway-room-gets-the-marker \
    {a room at a gateway we are registered with (Telegram's, say, muc_open as tackygram says) counts as private and gets the groupchat displayed: the gateway reads it as the user's read} \
    {*}$readers_env -body {
        c roster StoreItem [j item -jid telegram.example.com -name Telegram -subscription both]
        set ::ROOM tg-100@telegram.example.com
        set ::CHAT $::ROOM?join
        try {
            rd_join {http://jabber.org/protocol/muc muc_hidden muc_persistent muc_nonanonymous
                muc_open urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
            rd_incoming alice occ-a "from Telegram" 4711
            c message mark_displayed -chat $::CHAT -id [row_id_of c $::CHAT [rd_ts 4711]]
            list [c file AtGateway $::ROOM] [rd_sent_displayed]
        } finally {
            set ::ROOM room@muc.example.com
            set ::CHAT $::ROOM?join
        }
    } -result {1 {{tg-100@telegram.example.com groupchat 4711 1}}}

test muc-readers-room-pm-gets-a-1to1-marker \
    {reading a room's private chat sends a chat displayed to the occupant, no groupchat one} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [j message -type chat -id pm1 -from $::ROOM/alice {
            j body -body "psst"
            j markable -ns urn:xmpp:chat-markers:0
            j x -ns http://jabber.org/protocol/muc#user
        }]
        set pm $::ROOM/alice
        set ts [dict get [lindex [c message messagestore rows $pm] end] timestamp]
        c message mark_displayed -chat $pm -id [row_id_of c $pm $ts]
        rd_sent_displayed
    } -result {{room@muc.example.com/alice chat pm1 1}}

test muc-readers-cleared-with-the-chat \
    {clearing a room's history forgets its readers} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_displayed alice occ-a s1
        c message messagestore clearChat $::CHAT
        rd_readers
    } -result {}

# --- When each reader read (read_at, since 1.2.22) -------------------

# An occupant's displayed marker for $sid as the archive's copy hands it
# in (message ApplyMarkerVerdict, archive 1), its stamp $stamp: the time
# Classify reads off the archive's result or its XEP-0203 delay.
proc rd_displayed_at {nick occ sid stamp} {
    c message ApplyMarkerVerdict $::CHAT [dict create verdict marker \
        timestamp [rd_us $stamp] tier read target_id $sid own 0 room 1 \
        reader occ:$occ nick $nick real_jid ""] 1
}

proc rd_us {stamp} { expr {[clock scan $stamp -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000} }

proc rd_read_at {} {
    lmap r [c message readers -chat $::CHAT] { list [dict get $r nick] [dict get $r read_at] }
}

test muc-readers-read-at-live-is-arrival \
    {a live marker's reader read when it came: read_at is its arrival time, in the list and in <Readers>} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        set ::_emitted {}
        set before [clock microseconds]
        rd_displayed alice occ-a s1
        set after [clock microseconds]
        set at [dict get [lindex [c message readers -chat $::CHAT] 0] read_at]
        set ev [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Readers>"} continue
            dict get [lrange $e 2 end] -read_at
        }]
        list [expr {$at >= $before && $at <= $after}] [expr {$ev eq [list $at]}]
    } -result {1 1}

test muc-readers-read-at-archived-is-the-delay-stamp \
    {a marker from the archive reads at its stamp} \
    {*}$readers_env -body {
        rd_join
        rd_send "one" s1
        rd_displayed_at alice occ-a s1 2026-11-01T10:00:00Z
        expr {[rd_read_at] eq [list [list alice [rd_us 2026-11-01T10:00:00Z]]]}
    } -result 1

test muc-readers-read-at-moves-forward-only \
    {a newer read moves read_at to its marker's time; an older marker after it changes nothing} \
    {*}$readers_env -body {
        rd_join
        rd_send "one" s1
        rd_send "two" s2
        rd_displayed_at alice occ-a s1 2026-11-01T10:00:00Z
        set first [rd_read_at]
        rd_displayed_at alice occ-a s2 2026-11-01T11:00:00Z
        set second [rd_read_at]
        rd_displayed_at alice occ-a s1 2026-11-01T12:00:00Z
        list [expr {$first eq [list [list alice [rd_us 2026-11-01T10:00:00Z]]]}] \
            [expr {$second eq [list [list alice [rd_us 2026-11-01T11:00:00Z]]]}] \
            [expr {[rd_read_at] eq $second}]
    } -result {1 1 1}

test muc-readers-read-at-never-in-the-future \
    {a marker stamped later than now reads as now} \
    {*}$readers_env -body {
        rd_join
        rd_send "one" s1
        rd_displayed_at alice occ-a s1 2099-01-01T00:00:00Z
        set at [lindex [lindex [rd_read_at] 0] 1]
        expr {$at > 0 && $at <= [clock microseconds]}
    } -result 1

test muc-readers-read-at-old-row-answers-zero \
    {a reader kept before read_at (the column's default) answers 0} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [rd_presence alice occ-a]
        rd_send "one" s1
        rd_displayed alice occ-a s1
        [[c store] db] eval {UPDATE chat_reader SET read_at = 0}
        lindex [lindex [rd_read_at] 0] 1
    } -result 0

# --- A 1:1 chat's reader, its peer (since 1.2.22) --------------------

set PEER alice@example.com

# Send $body to the peer; answers {own_id timestamp} of its row.
proc pr_send {body} {
    c message send -chat $::PEER -body $body
    set m [lindex [dict get [c message messagestore get latest $::PEER] messages] end]
    list [dict get $m own_id] [dict get $m timestamp]
}

proc pr_displayed {oid {stamp ""}} {
    c.conn feed [j message -type chat -from $::PEER/phone {
        j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        if {$stamp ne ""} { j delay -ns urn:xmpp:delay -stamp $stamp -from example.com }
    }]
}

proc pr_readers {{ts 0}} {
    lmap r [c message readers -chat $::PEER -id [row_id_of c $::PEER $ts]] {
        list [dict get $r reader] [dict get $r nick] [dict get $r real_jid] [dict get $r timestamp]
    }
}

test readers-1to1-peer-reads-live \
    {a 1:1 peer's displayed marker makes them the chat's one reader, read_at its arrival, told as <Readers>} \
    {*}$readers_env -body {
        lassign [pr_send "one"] oid ts
        set ::_emitted {}
        set before [clock microseconds]
        pr_displayed $oid
        set after [clock microseconds]
        set r [lindex [c message readers -chat $::PEER -id [row_id_of c $::PEER $ts]] 0]
        set ev [lmap e $::_emitted {
            if {[lindex $e 1] ne "<Readers>"} continue
            set a [lrange $e 2 end]
            list [dict get $a -jid] [dict get $a -reader] [dict get $a -nick] \
                [expr {[dict get $a -read_at] == [dict get $r read_at]}]
        }]
        list [lrange [lindex [pr_readers $ts] 0] 0 2] [expr {$ts == [lindex [lindex [pr_readers] 0] 3]}] \
            [expr {[dict get $r read_at] >= $before && [dict get $r read_at] <= $after}] $ev
    } -result {{jid:alice@example.com alice alice@example.com} 1 1 {{alice@example.com jid:alice@example.com alice 1}}}

test readers-1to1-nick-is-the-roster-name \
    {the 1:1 reader's nick is the name the roster gives the peer} \
    {*}$readers_env -body {
        c roster StoreItem [j item -jid $::PEER -name "Alice A." -subscription both]
        lassign [pr_send "one"] oid ts
        pr_displayed $oid
        lindex [lindex [pr_readers] 0] 1
    } -result {Alice A.}

test readers-1to1-covers-earlier-not-later \
    {the peer's read point covers our earlier messages and not a later one} \
    {*}$readers_env -body {
        lassign [pr_send "one"] oid1 ts1
        lassign [pr_send "two"] oid2 ts2
        lassign [pr_send "three"] oid3 ts3
        pr_displayed $oid2
        list [llength [pr_readers $ts1]] [llength [pr_readers $ts2]] [llength [pr_readers $ts3]]
    } -result {1 1 0}

test readers-1to1-a-marker-naming-our-correction-reads-the-message \
    {a displayed marker naming the id of our correction reads the peer up to the message it corrected, live and from the archive} \
    {*}$readers_env -body {
        c omemo set_enabled -jid $::PEER -value 0
        lassign [pr_send "one"] oid1 ts1
        lassign [pr_send "two"] oid2 ts2
        lassign [pr_send "three"] oid3 ts3
        set out {}
        foreach ts [list $ts1 $ts2] {
            c message edit -chat $::PEER -id [row_id_of c $::PEER $ts] -body "fixed"
            lappend cids [xsearch [lindex [c.conn get_written] end] -get @id]
        }
        pr_displayed [lindex $cids 0]
        lappend out [llength [pr_readers $ts1]] [llength [pr_readers $ts2]]
        c message ApplyMarkerVerdict $::PEER [dict create verdict marker \
            timestamp [rd_us 2026-11-01T10:00:00Z] tier read target_id [lindex $cids 1] own 0] 1
        lappend out [llength [pr_readers $ts2]] [llength [pr_readers $ts3]]
    } -result {1 0 1 0}

test readers-1to1-archived-marker-read-at-its-stamp \
    {a marker from the archive reads at the archive's stamp; a later read moves it, an older marker after it does not} \
    {*}$readers_env -body {
        lassign [pr_send "one"] oid1 ts1
        lassign [pr_send "two"] oid2 ts2
        set t1 [rd_us 2026-11-01T10:00:00Z]
        set t2 [rd_us 2026-11-01T11:00:00Z]
        c message ApplyMarkerVerdict $::PEER [dict create verdict marker timestamp $t1 \
            tier read target_id $oid1 own 0] 1
        set first [dict get [lindex [c message readers -chat $::PEER] 0] read_at]
        c message ApplyMarkerVerdict $::PEER [dict create verdict marker timestamp $t2 \
            tier read target_id $oid2 own 0] 1
        set second [dict get [lindex [c message readers -chat $::PEER] 0] read_at]
        c message ApplyMarkerVerdict $::PEER [dict create verdict marker timestamp [expr {$t2 + 1000000}] \
            tier read target_id $oid1 own 0] 1
        set third [dict get [lindex [c message readers -chat $::PEER] 0] read_at]
        list [expr {$first == $t1}] [expr {$second == $t2}] [expr {$third == $t2}] \
            [expr {[lindex [lindex [pr_readers] 0] 3] == $ts2}]
    } -result {1 1 1 1}

test readers-1to1-a-receipt-makes-no-reader \
    {a delivery receipt moves remote_status, not a reader} \
    {*}$readers_env -body {
        lassign [pr_send "one"] oid ts
        c.conn feed [j message -type chat -from $::PEER/phone {
            j received -ns urn:xmpp:receipts -id $oid
        }]
        pr_readers
    } -result {}

test readers-1to1-read-before-1.2.22-answers-read-at-zero \
    {a chat whose rows were read before readers were kept answers the peer at the newest read row, read_at 0} \
    {*}$readers_env -body {
        lassign [pr_send "one"] oid1 ts1
        lassign [pr_send "two"] oid2 ts2
        pr_displayed $oid1
        [[c store] db] eval {DELETE FROM chat_reader}
        set r [lindex [c message readers -chat $::PEER] 0]
        list [dict get $r reader] [expr {[dict get $r timestamp] == $ts1}] [dict get $r read_at] \
            [llength [pr_readers $ts2]]
    } -result {jid:alice@example.com 1 0 0}

test readers-room-pm-answers-none \
    {a room's private chat keeps no reader: a marker there moves only remote_status} \
    {*}$readers_env -body {
        rd_join
        set pm $::ROOM/alice
        c message send -chat $pm -body "psst"
        set m [lindex [dict get [c message messagestore get latest $pm] messages] end]
        c.conn feed [j message -type chat -from $pm {
            j displayed -ns urn:xmpp:chat-markers:0 -id [dict get $m own_id]
            j x -ns http://jabber.org/protocol/muc#user
        }]
        list [c message readers -chat $pm] \
            [dict get [lindex [dict get [c message messagestore get latest $pm] messages] end] remote_status]
    } -result {{} read}
