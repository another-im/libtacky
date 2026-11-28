# The archive's copy of a row stored already, as a catch-up page meets it:
# a duplicate by its archive id alone, told before anything of its payload
# is read (ParseResultNode's fast path), unless the row is a sealed
# placeholder, whose copy is read to open it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set dd_common [tacky_env -mock conn -account $acc]

# A MAM <result/> of archive id $id at $stamp: a chat message from $from.
proc dd_result {id stamp from body {type chat}} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -from $from -to $::acc -type $type -id m-$id {
                j body -body $body
            }
        }
    }
}

# Run $script counting the Classify calls it makes.
proc dd_classified {script} {
    set ::_dd_classify 0
    set probe {apply {{cmd op} {incr ::_dd_classify}}}
    mock_trace add ::tacky_message Classify enter $probe
    try {
        uplevel 1 $script
    } finally {
        mock_trace remove ::tacky_message Classify enter $probe
    }
    return $::_dd_classify
}

# A catch-up run on the wire whose walk brings $results; with $room (a
# room's bare JID), the room's archive answering its join with them, the
# room left first when it was joined (helpers.tcl).
proc dd_page {results {room ""}} {
    if {$room eq ""} {
        tacky_catchup_run [dict create complete 1 messages $results]
        return
    }
    if {[tacky_room_query $room] ne ""} {
        $::_client conn feed [j presence -type unavailable -from $room/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member
                j status -code 110
            }
        }]
        update
    }
    tacky_room_page $room $results
}

proc dd_bodies {jid} {
    lmap m [dict get [$::_client message messagestore get latest $jid] messages] {
        dict get $m content body
    }
}

test message-dedup-page-walked-twice \
    {a page walked a second time is all duplicates: nothing classified, nothing stored} \
    {*}$dd_common \
    -body {
        set page [list \
            [dd_result a1 2024-01-01T00:00:01Z alice@example.com/phone one] \
            [dd_result a2 2024-01-01T00:00:02Z alice@example.com/phone two] \
            [dd_result b1 2024-01-01T00:00:03Z bob@example.com/pc three]]
        set first [dd_classified { dd_page $page }]
        set second [dd_classified { dd_page $page }]
        list $first $second [dd_bodies alice@example.com] [dd_bodies bob@example.com]
    } -result {3 0 {one two} three}

# A row stored live (or by another path) under the same archive id is the
# same message: its archive copy is a duplicate too.
test message-dedup-row-stored-live \
    {a row stored before with the archive's id is the archive copy's duplicate, unread} \
    {*}$dd_common \
    -body {
        $::_client message messagestore store [list [dict create timestamp 1704067201000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body "live words" \
            server_id a1]]
        set n [dd_classified { dd_page [list [dd_result a1 2024-01-01T00:00:01Z alice@example.com/phone "archived words"]] }]
        list $n [dd_bodies alice@example.com]
    } -result {0 {{live words}}}

# A sealed placeholder (the newest page could not open it) is read again
# when its copy comes: the walk opens it in order.
test message-dedup-sealed-is-read \
    {the copy of a sealed placeholder goes to Classify, which says it is sealed} \
    {*}$dd_common \
    -body {
        $::_client message messagestore store [list [dict create timestamp 1704067201000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body "" \
            server_id a1 unreadable sealed encryption omemo]]
        set ::_dd_verdicts {}
        set probe {apply {{cmd code result op} { lappend ::_dd_verdicts [dict get $result verdict] [dict getdef $result sealed ""] }}}
        mock_trace add ::tacky_message ParseResultNode leave $probe
        try {
            set n [dd_classified { dd_page [list [dd_result a1 2024-01-01T00:00:01Z alice@example.com/phone words]] }]
        } finally {
            mock_trace remove ::tacky_message ParseResultNode leave $probe
        }
        list $n $::_dd_verdicts
    } -result {1 {duplicate 1}}

# A room's archive: the fast path keys on the room's id, after the check
# that the result speaks for the room. One from someone else under a
# stored id is dropped, as it always was, not taken for the stored row.
test message-dedup-room-archive \
    {a room's page walked twice is all duplicates; a result not from the room is still dropped first} \
    {*}$dd_common \
    -body {
        set room room@muc.example.com
        set page [list \
            [dd_result r1 2024-01-01T00:00:01Z room@muc.example.com/bob one groupchat] \
            [dd_result r2 2024-01-01T00:00:02Z room@muc.example.com/eve two groupchat]]
        set first [dd_classified { dd_page $page $room }]
        set ::_dd_verdicts {}
        set probe {apply {{cmd code result op} { lappend ::_dd_verdicts [dict get $result verdict] }}}
        mock_trace add ::tacky_message ParseResultNode leave $probe
        try {
            set second [dd_classified { dd_page [concat $page \
                [list [dd_result r1 2024-01-01T00:00:01Z alice@example.com/phone forged]]] $room }]
        } finally {
            mock_trace remove ::tacky_message ParseResultNode leave $probe
        }
        list $first $second $::_dd_verdicts [dd_bodies $room?join]
    } -result {2 0 {duplicate duplicate drop} {one two}}

cleanupTests
