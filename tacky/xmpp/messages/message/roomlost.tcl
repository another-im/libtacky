if 0 {
    tacky_message_roomlost - a line the server took and the room refused with
    nobody there to hear it: the message module's part `roomlost`.

    The server's ack of a line comes before the room's answer to it. A
    process killed (or a stream lost) between the two has a row that says
    sent, and a room that refused it, for its rate say, whose error went
    nowhere. So once the room's catch-up is over, the rows of the last
    MaxAgeUs that an earlier stream sent, that were acked and that the room
    never showed, are looked for in its archive, WaitMs later, as an archive
    may be written with a delay. One that is not there waits again and goes
    out under its own id (message RowWaits, AwaitRoom).

    A resumed stream has the same doubt: what was not acked went out again,
    and of a line whose second copy the room refused the first may be in, or
    was refused on the link that broke (message RoomSaysWait). It is looked
    for likewise, on this stream.

    Only a sure absence counts: the archive read to its end from MarginUs
    before the oldest such row, in PagesMax pages at most, and another line of
    ours in it under the id we gave it, as a room may give its own. A line
    the room has shown is in, whatever its archive has: one shown without a
    stanza-id (the archive did not take it) is marked so on its row
    (messagestore markRoomShown).

    The face:
      wrote ID          a copy of our line ID goes to a room on this stream
      fresh IDS         a new stream is up, on which IDS were written already
      settled CHAT      the catch-up of the room's CHAT is over
      doubt CHAT ID     a copy of our line ID was refused, an earlier one of
                        this stream may be in
}

tacky::type tacky_message_roomlost {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable messagestore

    typevariable WaitMs 10000
    typevariable MaxAgeUs [expr {24 * 3600 * 1000000}]
    typevariable MarginUs [expr {5 * 60 * 1000000}]
    typevariable PageMax 100
    typevariable PagesMax 5

    # id -> 1: written on this stream, whose refusal we would hear.
    variable Written {}
    # id -> 1: looked for in this process already.
    variable Asked {}
    # chat -> {id 1 ..}: `doubt`.
    variable Doubted {}
    # chat -> timer
    variable Timers {}
    # Counts the streams: an answer asked for on an earlier one is dropped.
    variable Stream 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set messagestore $options(-store)
    }
    destructor { $self stop }

    method stop {} {
        dict for {chat timer} $Timers { tacky::clock after cancel $timer }
        set Timers {}
    }

    method wrote {id} { dict set Written $id 1 }

    method fresh {ids} {
        incr Stream
        $self stop
        set Written {}
        set Doubted {}
        foreach id $ids { dict set Written $id 1 }
    }

    method doubt {chatJid id} {
        dict set Doubted $chatJid $id 1
        dict unset Asked $id
        $self settled $chatJid
    }

    # The room has not shown our row, and nothing else has settled it.
    method Unseen {row} {
        expr {$row ne "" && [dict get $row server_id] eq "" && [dict get $row server_status] in {pending ""}
            && ![dict getdef $row retracted 0]
            && ![$messagestore roomShown [dict get $row chat_jid] [dict get $row own_id]]}
    }

    # The rows to look for, oldest first.
    method Candidates {chatJid} {
        set doubted [dict getdef $Doubted $chatJid {}]
        set rows [lmap id [dict keys $doubted] {
            set row [$messagestore rowByOwnId $chatJid $id]
            if {[dict exists $Asked $id] || ![$self Unseen $row]} continue
            set row
        }]
        foreach row [$messagestore ackedUnseen $chatJid [expr {[tacky::clock microseconds] - $MaxAgeUs}]] {
            set id [dict get $row own_id]
            if {[dict exists $Written $id] || [dict exists $Asked $id] || [dict exists $doubted $id]} continue
            lappend rows $row
        }
        lsort -integer -index 1 [lmap row $rows { list $row [dict get $row timestamp] }]
    }

    method settled {chatJid} {
        if {[dict exists $Timers $chatJid] || ![llength [$self Candidates $chatJid]]} return
        dict set Timers $chatJid [tacky::clock after $WaitMs [mymethod Look $chatJid]]
    }

    method InRoom {chatJid} {
        if {![$message IsLive]} { return 0 }
        expr {![catch {$client muc is_joined -jid [regsub {\?join$} $chatJid {}]} in] && $in}
    }

    method Look {chatJid} {
        dict unset Timers $chatJid
        set rows [$self Candidates $chatJid]
        if {![llength $rows] || ![$self InRoom $chatJid]} return
        set from [expr {[lindex $rows 0 1] - $MarginUs}]
        $client mam queryChat $chatJid -start [FormatTimestampISO [$message ToServerClock $from]] -max $PageMax \
            -command [mymethod OnPage $Stream $chatJid [lmap r $rows { dict get [lindex $r 0] own_id }] 1 {}]
    }

    method OnPage {stream chatJid ids page seen result} {
        if {$stream ne $Stream || [dict exists $result error]} return
        foreach m [dict getdef $result messages {}] {
            foreach id [list [xsearch $m forwarded message -get @id] \
                    [xsearch $m forwarded message origin-id -ns urn:xmpp:sid:0 -get @id]] {
                if {$id ne ""} { dict set seen $id 1 }
            }
        }
        if {![dict get $result complete]} {
            set last [dict getdef $result last ""]
            if {$last eq "" || $page >= $PagesMax} return
            $client mam queryChat $chatJid -after $last -max $PageMax \
                -command [mymethod OnPage $stream $chatJid $ids [expr {$page + 1}] $seen]
            return
        }
        foreach id $ids { dict set Asked $id 1 }
        set doubted [dict getdef $Doubted $chatJid {}]
        foreach id $ids { if {[dict exists $doubted $id]} { dict unset Doubted $chatJid $id } }
        set ours 0
        foreach id [dict keys $seen] {
            if {[$messagestore rowByOwnId $chatJid $id] ne ""} { set ours 1; break }
        }
        if {!$ours} return
        foreach id $ids {
            if {[dict exists $seen $id] || ([dict exists $Written $id] && ![dict exists $doubted $id])} continue
            set row [$messagestore rowByOwnId $chatJid $id]
            if {![$self Unseen $row]} continue
            jlog warn "$chatJid: our message $id was taken by the server and is not in the room's archive; it is sent again"
            $message RowWaits $chatJid $row
            $message AwaitRoom $chatJid $id
        }
    }
}

namespace eval ::tacky_message_roomlost { namespace path [list ::tacky_message {*}[namespace path]] }
