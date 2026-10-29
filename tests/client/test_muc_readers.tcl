# Unit tests for a room's readers: the occupants' XEP-0333 displayed markers
# kept per reader (chat_reader), `message readers`, `message <Readers>`, and
# the markers we send a room (message.tcl RoomMarker, RoomDisplayed).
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
    lmap r [c message readers -chat $::CHAT -timestamp $ts] {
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

proc rd_sent_displayed {} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "message"} continue
        set id [xsearch $st displayed -ns urn:xmpp:chat-markers:0 -get @id]
        if {$id ne ""} { lappend out [list [xsearch $st -get @to] [xsearch $st -get @type] $id] }
    }
    return $out
}

test muc-readers-reading-a-room-marks-newest-markable \
    {reading a room sends one groupchat displayed for the newest markable message of others, once} \
    {*}$readers_env -body {
        rd_join
        rd_incoming alice occ-a "hi" s1
        rd_send "mine" s2
        c message mark_displayed -chat $::CHAT -timestamp [rd_ts s2]
        c message mark_displayed -chat $::CHAT -timestamp [rd_ts s2]
        rd_sent_displayed
    } -result {{room@muc.example.com groupchat s1}}

test muc-readers-unmarkable-message-not-marked \
    {a room message that did not ask for markers gets none} \
    {*}$readers_env -body {
        rd_join
        c.conn feed [j message -type groupchat -id plain -from $::ROOM/alice {
            j body -body "no markable"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by $::ROOM
        }]
        c message mark_displayed -chat $::CHAT -timestamp [rd_ts s1]
        rd_sent_displayed
    } -result {}

test muc-readers-markers-off-sends-none \
    {send_chat_markers=0 stops the room's displayed marker} \
    {*}$readers_env -body {
        rd_join
        # The client's owner, as a backend answers it: the setting off.
        proc [c cget -owner] {args} {
            if {$args eq {setting get -key send_chat_markers}} { return 0 }
            error "no $args"
        }
        rd_incoming alice occ-a "hi" s1
        c message mark_displayed -chat $::CHAT -timestamp [rd_ts s1]
        set sent [rd_sent_displayed]
        rename [c cget -owner] {}
        set sent
    } -result {}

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
