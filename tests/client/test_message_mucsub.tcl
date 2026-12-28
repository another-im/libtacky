# ejabberd's MUC/Sub (urn:xmpp:mucsub:0) at the message module: a room we
# are subscribed to and not joined. Its messages come unwrapped from the
# mucsub module (OnSubscribedRoomMessage) and are the room's messages as a
# joined room's live ones are; a send goes out at once and the service's
# echo confirms it; the copies the service archives under our own JID land
# in the room's chat. The mucsub module itself is faked (mock_conn.tcl's
# mockmucsub): only what it answers matters here.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set room room@muc.example.com

set sub_common [tacky_env -mock conn -account $acc \
    -extra-setup {mockmucsub::install; mockmucsub::subscribe room@muc.example.com me} \
    -extra-cleanup {mockmucsub::uninstall; array unset ::sub_info_answered}]

# The room's message as the mucsub module hands it over: from room/$nick,
# with the room's stanza-id $sid, and -origin / -occ / -replace when given.
proc sub_msg {nick body sid args} {
    array set o {-origin "" -occ "" -replace "" -id "" -thread ""}
    array set o $args
    set attrs [list -type groupchat -from $::room/$nick -to $::acc/res]
    if {$o(-id) ne ""} { lappend attrs -id $o(-id) }
    j message {*}$attrs {
        j body -body $body
        if {$sid ne ""} { j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::room }
        if {$o(-origin) ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $o(-origin) }
        if {$o(-occ) ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $o(-occ) }
        if {$o(-replace) ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $o(-replace) }
        if {$o(-thread) ne ""} { j thread -body $o(-thread) }
    }
}

proc sub_deliver {stanza} {
    $::_client message OnSubscribedRoomMessage $::room $stanza
    sub_answer_info
}

# Answer the room's disco#info that muc SubRoom asked, if one is
# unanswered: with $features, or with an error (the room says nothing, so
# it vouches for no occupant id) when none are given. A subscribed room's
# messages wait for that answer (muc HoldForSubRoomInfo).
proc sub_answer_info {{features {}}} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $::room
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set id [xsearch $st -get @id]
        if {[info exists ::sub_info_answered($id)]} continue
        set ::sub_info_answered($id) 1
        if {$features eq ""} {
            $::_client iq feed [j iq -type error -id $id -from $::room {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        } else {
            $::_client iq feed [j iq -type result -id $id -from $::room {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text -name Room
                    foreach f $features { j feature -var $f }
                }
            }]
        }
    }
}

proc sub_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}

proc sub_ready {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
}

# The MAM query written to $to ("" for our own archive), the last one.
proc sub_mam_iq {{to ""}} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $to} {
            set found $st
        }
    }
    return $found
}

# Answer MAM query $iq with $msgNodes (each wrapped in a result with its
# archive id), complete.
proc sub_mam_answer {iq results} {
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set to [xsearch $iq -get @to]
    set archive [expr {$to ne "" ? $to : $::acc}]
    foreach {id msgNode} $results {
        $::_client mam onResultMessage [j message -from $archive {
            j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-10-01T10:00:00Z
                    j #as-is $msgNode
                }
            }
        }]
    }
    set fin [list -type result -id [dict get $iq attrs id]]
    if {$to ne ""} { lappend fin -from $to }
    $::_client iq feed [j iq {*}$fin {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm
        }
    }]
}

# The groupchat stanzas written to the room.
proc sub_sent {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::room
                && [xsearch $st -get @type] eq "groupchat"} {
            lappend out $st
        }
    }
    return $out
}

test message-mucsub-message-is-stored-and-told-as-a-live-room-message \
    {a subscribed room's message from the mucsub module is stored in room?join with the room's stanza-id and told as <New>, without a join} \
    {*}$sub_common -body {
        set ::news {}
        tacky listen message <New> {apply {{ev} {
            lappend ::news [dict get $ev -jid] [dict get [dict get $ev -message] content body]
        }}}
        sub_deliver [sub_msg alice "hello subscribers" s1]
        set row [lindex [sub_rows $::room?join] 0]
        list [$::_client muc is_joined -jid $::room] $::news \
            [dict get $row server_id] [dict get $row is_outgoing] \
            [llength [sub_rows $::room]] [llength [sub_rows $::room/alice]]
    } -result {0 {room@muc.example.com?join {hello subscribers}} s1 0 0 0}

test message-mucsub-message-from-another-room-is-dropped \
    {an inner message whose sender is not the subscribed room is not stored} \
    {*}$sub_common -body {
        $::_client message OnSubscribedRoomMessage $::room [j message -type groupchat \
            -from other@muc.example.com/alice { j body -body "not yours" }]
        list [llength [sub_rows $::room?join]] [llength [sub_rows other@muc.example.com?join]]
    } -result {0 0}

test message-mucsub-same-message-live-archived-and-subscribed-is-stored-once \
    {one room message arriving through mucsub, our own archive and the joined room's live replay is one row} \
    {*}$sub_common -body {
        sub_ready
        sub_deliver [sub_msg alice "only once" r1 -origin a-1]
        # Our archive's copy: its own id u1, the room's stanza-id inside.
        sub_mam_answer [sub_mam_iq] [list u1 [sub_msg alice "only once" r1 -origin a-1]]
        # Joined later, the room replays it live.
        $::_client muc join -jid $::room -nick me
        $::_client conn feed [j presence -from $::room/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        $::_client conn feed [sub_msg alice "only once" r1 -origin a-1]
        list [llength [sub_rows $::room?join]] [llength [sub_rows $::room/alice]] \
            [llength [sub_rows $::room]]
    } -result {1 0 0}

test message-mucsub-send-goes-out-at-once-and-the-echo-confirms-it \
    {a send to a subscribed unjoined room is written to the room at once, and its echo through mucsub confirms the row} \
    {*}$sub_common -body {
        # The room has said what it is here before: one never heard takes
        # nothing until it has (test_room_unheard.tcl; the case below).
        $::_client muc KeepFeatures $::room {muc_open}
        set ::conf {}
        tacky listen message <Confirmed> {apply {{ev} { lappend ::conf [dict get $ev -jid] }}}
        $::_client message send -chat $::room?join -body "from outside"
        set sent [lindex [sub_sent] end]
        set oid [xsearch $sent origin-id -ns urn:xmpp:sid:0 -get @id]
        set before [dict get [lindex [sub_rows $::room?join] 0] server_status]
        # The service's echo; the nick alone would not do (another may hold it).
        sub_deliver [sub_msg someone "from outside" s9 -origin $oid -id $oid]
        set row [lindex [sub_rows $::room?join] 0]
        list [llength [sub_sent]] $before [dict get $row server_status] \
            [dict get $row server_id] [llength [sub_rows $::room?join]] $::conf
    } -result {1 pending {} s9 1 room@muc.example.com?join}

test message-mucsub-confirmed-origin-id-copied-is-not-ours \
    {an occupant's message carrying the origin-id of a send of ours already confirmed is theirs, not ours} \
    {*}$sub_common -body {
        # The room has said what it is here before: one never heard takes
        # nothing until it has (test_room_unheard.tcl; the case below).
        $::_client muc KeepFeatures $::room {muc_open}
        $::_client message send -chat $::room?join -body "mine"
        set oid [xsearch [lindex [sub_sent] end] origin-id -ns urn:xmpp:sid:0 -get @id]
        sub_deliver [sub_msg me "mine" s1 -origin $oid -id $oid -occ o-me]
        sub_deliver [sub_msg mallory "forged" s2 -origin $oid -id $oid -occ o-evil]
        lsort [lmap r [sub_rows $::room?join] {
            list [dict get $r server_id] [dict get $r is_outgoing]
        }]
    } -result {{s1 1} {s2 0}}

test message-mucsub-pending-send-is-retried-after-the-catch-up-without-a-join \
    {a send to a subscribed room still pending at the next connect goes out again after the catch-up, not at a join} \
    {*}$sub_common -body {
        # The room has said what it is here before: one never heard takes
        # nothing until it has (test_room_unheard.tcl; the case below).
        $::_client muc KeepFeatures $::room {muc_open}
        sub_ready
        sub_mam_answer [sub_mam_iq] {}
        $::_client message send -chat $::room?join -body "again"
        # A fresh stream: the archive did not have it, so it is sent again.
        sub_ready
        sub_mam_answer [sub_mam_iq] {}
        llength [sub_sent]
    } -result {2}

test message-mucsub-send-to-a-room-never-heard-waits-for-what-it-is \
    {a send to a subscribed, unjoined room that has never said what it is on this device (since 1.5.0-rc1): not written, the room's disco#info is asked for it; the room answers that it is open and the line goes in the clear, the next at once} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] {}
        $::_client message send -chat $::room?join -body "first words"
        update
        set held [llength [sub_sent]]
        set asked [llength [lmap st [$::_client conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $::room
                    || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set st }]]
        sub_answer_info {http://jabber.org/protocol/muc muc_open}
        update
        set went [lmap st [sub_sent] { xsearch $st body -get body }]
        $::_client message send -chat $::room?join -body "more"
        list $held [expr {$asked > 0}] $went [llength [sub_sent]]
    } -result {0 1 {{first words}} 2}

test message-mucsub-user-archive-copy-lands-in-the-room-chat \
    {a subscribed room's message in our own archive is filed in room?join under the room's stanza-id} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] [list u7 [sub_msg alice "archived for me" r7]]
        sub_answer_info
        set row [lindex [sub_rows $::room?join] 0]
        list [dict get $row content body] [dict get $row server_id] \
            [llength [sub_rows $::room/alice]] [llength [sub_rows $::room]]
    } -result {{archived for me} r7 0 0}

# The event as ejabberd archives it under our JID: the room's pubsub#event
# wrapper, from its bare JID and with no type, round the groupchat.
proc sub_archived_event {inner} {
    j message -from $::room -to $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:messages {
                j item -id [xsearch $inner stanza-id -get @id] {
                    j #as-is $inner
                }
            }
        }
    }
}

test message-mucsub-archived-event-wrapper-lands-once-in-the-room-chat \
    {a mucsub event our archive keeps whole is unwrapped into room?join under the room's stanza-id, and the live event after it is the same row} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] [list u8 [sub_archived_event [sub_msg alice "while away" r8 -origin a-8]]]
        sub_answer_info
        set first [llength [sub_rows $::room?join]]
        sub_deliver [sub_msg alice "while away" r8 -origin a-8]
        set row [lindex [sub_rows $::room?join] 0]
        list $first [llength [sub_rows $::room?join]] [dict get $row server_id] \
            [llength [sub_rows $::room]]
    } -result {1 1 r8 0}

test message-mucsub-archived-event-of-an-unsubscribed-room-is-not-unwrapped \
    {a mucsub wrapper in our archive from a room we are not subscribed to files nothing in the room chat} \
    {*}$sub_common -body {
        mockmucsub::subscribe $::room ""
        sub_ready
        sub_mam_answer [sub_mam_iq] [list u8 [sub_archived_event [sub_msg alice "while away" r8]]]
        llength [sub_rows $::room?join]
    } -result {0}

# A channel made while the app was off (finding 101): its event is in our
# archive, and the service's list, which names it, comes after the page.
test message-mucsub-archived-event-before-the-subscription-is-known \
    {an archived mucsub event of a room not listed yet waits: the list that names the room files it once and tells of it, the mention rings; one the list does not name is let go} \
    {*}$sub_common -body {
        mockmucsub::subscribe $::room ""
        tacky setting set -key notify_floor -value 1
        tacky setting set -key muc_legacy_mentions -value 1
        set ::rung {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::rung [dict get $ev -jid] [dict get $ev -body] [dict get $ev -mention] }}}
        set ::done {}
        tacky listen message <CatchupDone> {apply {{ev} { if {[dict get $ev -jid] ne ""} { lappend ::done [dict get $ev -jid] [dict get $ev -count] } }}}
        sub_ready
        set other [dict replace [sub_archived_event [sub_msg alice "not ours" r7]] \
            attrs [list from other@muc.example.com to $::acc]]
        sub_mam_answer [sub_mam_iq] [list u7 $other u8 [sub_archived_event [sub_msg alice "me: while away" r8 -origin a-8]]]
        set before [list [llength [sub_rows $::room?join]] $::rung [dict size [set [$::_client message unlisted info vars Unlisted]]]]
        mockmucsub::subscribe $::room me
        $::_client mucsub Replace [list muc.example.com [list [dict create jid $::room nick me events messages]]]
        sub_answer_info
        update
        $::_client notify ReleaseHeld
        list $before [lmap m [sub_rows $::room?join] { dict get $m content body }] $::done $::rung \
            [dict size [set [$::_client message unlisted info vars Unlisted]]] [llength [sub_rows other@muc.example.com?join]]
    } -result {{0 {} 2} {{me: while away}} {room@muc.example.com?join 1} {room@muc.example.com?join {me: while away} 1} 0 0}

test message-mucsub-archived-events-before-the-subscription-are-bounded \
    {no more than UnlistedMax are kept, and of rooms nothing here speaks for a quarter; an event that is no message is not} \
    {*}$sub_common -body {
        mockmucsub::subscribe $::room ""
        set saved $::tacky_message::UnlistedMax
        set ::tacky_message::UnlistedMax 8
        try {
            for {set i 0} {$i < 5} {incr i} {
                set msg [sub_archived_event [sub_msg alice "line $i" s$i]]
                lappend took [$::_client message HoldUnlisted [j result -ns urn:xmpp:mam:2 -id u$i { j forwarded -ns urn:xmpp:forward:0 { j #as-is $msg } }] $msg]
            }
            set plain [sub_msg alice "a line" s9]
            lappend took [$::_client message HoldUnlisted $plain $plain]
        } finally { set ::tacky_message::UnlistedMax $saved }
        set took
    } -result {1 1 0 0 0 0}

test message-mucsub-archived-events-before-the-subscription-are-each-room-s \
    {what waits for the list is a room's own: the room that is listed has its events filed and no other's, a service's list lets go of that service's rooms alone, and an event from an occupant or a service is not kept} \
    {*}$sub_common -body {
        mockmucsub::subscribe $::room ""
        proc sub_hold {id from} {
            set msg [sub_archived_event [sub_msg alice "line $id" $id]]
            dict set msg attrs [dict replace [dict get $msg attrs] from $from]
            $::_client message HoldUnlisted [j result -ns urn:xmpp:mam:2 -id $id { j forwarded -ns urn:xmpp:forward:0 { j #as-is $msg } }] $msg
        }
        set out {}
        foreach {id from} {w1 room@muc.example.com w2 other@muc.example.com w3 far@muc.example.net
                w4 room@muc.example.com/alice w5 muc.example.com} { lappend out [sub_hold $id $from] }
        set v [$::_client message unlisted info vars Unlisted]
        # The room is listed: its own go to be filed.
        $::_client message OnMucsubListed -jid $::room
        lappend out [lsort [dict keys [set $v]]]
        $::_client message DropUnlisted muc.example.com [list $::room]
        lappend out [dict keys [set $v]]
    } -result {1 1 1 0 0 {w2 w3} w3}

# Whose a subscribed room's message is (SubscribedOwnId), {body own_id ours} a row.
proc sub_whose {} {
    lmap r [$::_client message messagestore rows $::room?join] {
        if {[dict get $r kind] ne "message"} continue
        list [dict get $r body] [dict get $r own_id]
    }
}

test message-mucsub-in-a-room-that-stamps-nobody-the-nick-says-whose \
    {a subscribed room that vouches for no occupant id: what comes from the nick we subscribed with is ours, by its id, else its origin-id; another nick's is not} \
    {*}$sub_common -body {
        sub_deliver [sub_msg me one s1 -id x1 -origin o1]
        sub_deliver [sub_msg me two s2 -origin o2]
        sub_deliver [sub_msg alice three s3 -id x3 -origin o3]
        sub_whose
    } -result {{one x1} {two o2} {three {}}}

test message-mucsub-an-occupant-id-says-whose-whatever-the-nick \
    {in a subscribed room that vouches for occupant ids, the echo of a send of ours teaches us ours: what carries it is ours under any nick, and another's message under our nick is not} \
    {*}$sub_common -body {
        $::_client muc SubRoom $::room
        sub_answer_info {urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        tacky message send -acc $acc -chat $::room?join -body mine
        set oid [xsearch [lindex [sub_sent] end] origin-id -ns urn:xmpp:sid:0 -get @id]
        sub_deliver [sub_msg me mine s1 -id $oid -origin $oid -occ occ-me]
        sub_deliver [sub_msg phone "from the phone" s2 -id p2 -occ occ-me]
        sub_deliver [sub_msg me "not me" s3 -id p3 -occ occ-other]
        lmap w [sub_whose] { list [lindex $w 0] [expr {[lindex $w 1] eq $oid ? "sent" : [lindex $w 1]}] }
    } -result {{mine sent} {{from the phone} p2} {{not me} {}}}

test message-mucsub-a-page-waits-only-for-an-answer-that-may-come \
    {a page with a subscribed room's messages is handed on once the room has answered; one that is an error, and one whose rooms have answered, are handed on at once} \
    {*}$sub_common -body {
        set ::got {}
        set page [dict create complete 1 messages [list [j result -ns urn:xmpp:mam:2 -id u1 {
            j forwarded -ns urn:xmpp:forward:0 { j #as-is [sub_archived_event [sub_msg alice hi s1]] }
        }]]]
        set take {apply {{name result} { lappend ::got $name }}}
        $::_client message RoomInfoFirst [list {*}$take held] $page
        $::_client message RoomInfoFirst [list {*}$take error] [dict merge $page {error gone}]
        set before $::got
        sub_answer_info {urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        update
        set after $::got
        $::_client message RoomInfoFirst [list {*}$take known] $page
        list $before $after $::got
    } -result {error {error held} {error held known}}

test message-mucsub-correction-edits-the-message-it-corrects \
    {in a subscribed room that vouches for occupant ids, a correction through mucsub edits its author's message} \
    {*}$sub_common -body {
        # The room's disco#info, asked on its first event.
        $::_client muc SubRoom $::room
        foreach st [$::_client conn get_written] {
            if {[xsearch $st -get @to] eq $::room
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        $::_client conn feed [j iq -type result -from $::room -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var urn:xmpp:occupant-id:0
                j feature -var urn:xmpp:sid:0
            }
        }]
        sub_deliver [sub_msg alice "helo" s1 -origin a-1 -occ occ-a]
        sub_deliver [sub_msg alice "hello" s2 -origin a-2 -occ occ-a -replace a-1]
        set rows [sub_rows $::room?join]
        list [llength $rows] [lmap r $rows { dict get $r content body }]
    } -result {1 hello}

test message-mucsub-first-message-waits-for-the-rooms-answer \
    {the first message of a subscribed room, before its disco#info answers, waits for it and keeps its occupant id, so the author's correction edits it (interop #29 B7-8)} \
    {*}$sub_common -body {
        $::_client message OnSubscribedRoomMessage $::room [sub_msg alice "helo" s1 -origin a-1 -id a-1 -occ occ-a]
        set before [llength [sub_rows $::room?join]]
        sub_answer_info {urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        set occ [dict get [lindex [sub_rows $::room?join] 0] occupant_id]
        sub_deliver [sub_msg alice "hello" s2 -origin a-2 -occ occ-a -replace a-1]
        set rows [sub_rows $::room?join]
        list $before $occ [llength $rows] [lmap r $rows { dict get $r content body }]
    } -result {0 occ-a 1 hello}

test message-mucsub-held-messages-go-when-the-room-says-nothing \
    {messages held for a subscribed room's disco#info are read in order when it answers an error, and when the stream drops before it answers} \
    {*}$sub_common -body {
        $::_client message OnSubscribedRoomMessage $::room [sub_msg alice "one" s1]
        $::_client message OnSubscribedRoomMessage $::room [sub_msg bob "two" s2]
        set held [llength [sub_rows $::room?join]]
        sub_answer_info
        set after [lmap r [sub_rows $::room?join] { dict get $r content body }]
        # Asked again on the next stream, and released unanswered when
        # that one drops.
        $::_client conn fire_disconnect gone
        sub_ready
        $::_client message OnSubscribedRoomMessage $::room [sub_msg carol "three" s3]
        set held2 [llength [sub_rows $::room?join]]
        $::_client conn fire_disconnect gone
        list $held [lsort $after] $held2 [llength [sub_rows $::room?join]]
    } -result {0 {one two} 2 3}

# A thread's rows as a threaded view pages them (`history -thread`).
proc sub_thread {thread} {
    set ::sub_hist ""
    $::_client message history -chat $::room?join -thread $thread -limit 20 \
        -command {apply {{r} { set ::sub_hist $r }}}
    lmap m $::sub_hist { dict get $m content body }
}

test message-mucsub-archived-correction-waits-for-the-rooms-answer \
    {a page of our archive with a subscribed room's reply in a thread and its correction waits for the room's disco#info, then files one row with the corrected words and the occupant id (the 1.4.0-rc6 thread view showing a bot's answer twice)} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] [list \
            u1 [sub_archived_event [sub_msg bot "yes, it is" r1 -origin b-1 -id b-1 -occ occ-b -thread T]] \
            u2 [sub_archived_event [sub_msg bot "yes, it is (39s)" r2 -origin b-2 -id b-2 -occ occ-b -thread T -replace b-1]]]
        set before [llength [sub_rows $::room?join]]
        sub_answer_info {urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        set rows [sub_rows $::room?join]
        list $before [llength $rows] [lmap r $rows { dict get $r occupant_id }] [sub_thread T]
    } -result {0 1 occ-b {{yes, it is (39s)}}}

test message-mucsub-archived-page-goes-when-the-room-says-nothing \
    {a page of our archive held for a subscribed room's disco#info is filed when the room answers an error, and at once when the room has answered already} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] [list u1 [sub_archived_event [sub_msg bot "one" r1 -thread T]]]
        set held [llength [sub_rows $::room?join]]
        sub_answer_info
        set after [llength [sub_rows $::room?join]]
        sub_ready
        sub_mam_answer [sub_mam_iq] [list u2 [sub_archived_event [sub_msg bot "two" r2 -thread T]]]
        list $held $after [llength [sub_rows $::room?join]] [sub_thread T]
    } -result {0 1 2 {one two}}

test message-mucsub-a-row-read-before-the-room-vouched-takes-its-authors-correction \
    {a room message stored while the room vouched for no occupant id is corrected by its author once the room does (its stanza's occupant id), not shown again as a message of its own} \
    {*}$sub_common -body {
        sub_deliver [sub_msg bot "yes, it is" r1 -origin b-1 -id b-1 -occ occ-b -thread T]
        set occ [dict get [lindex [sub_rows $::room?join] 0] occupant_id]
        # The next stream asks the room again, and now it vouches.
        $::_client conn fire_disconnect gone
        sub_ready
        $::_client message OnSubscribedRoomMessage $::room \
            [sub_msg bot "yes, it is (39s)" r2 -origin b-2 -id b-2 -occ occ-b -thread T -replace b-1]
        sub_answer_info {urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        # Another occupant naming the same message changes nothing in it:
        # its words are a message of their own.
        $::_client message OnSubscribedRoomMessage $::room \
            [sub_msg eve "forged" r3 -origin e-1 -id e-1 -occ occ-e -thread T -replace b-1]
        list [list $occ] [sub_thread T]
    } -result {{{}} {{yes, it is (39s)} forged}}

# What opens a subscribed room's message fails, an error in it and no missing
# key (message.tcl Unopened): on the way in (decryptRoomMessage), or as the
# message is read (decryptForwarded), where whatever OMEMO is not asked of first
# is opened.
foreach {where fails} {on-the-way-in decryptRoomMessage as-it-is-read decryptForwarded} {
    test message-mucsub-a-message-whose-opener-fails-is-filed-$where \
        "a sealed message of a subscribed room whose opener raises ($where) has its row, says that it is not opened, and is read in place once the opener works" \
        {*}$sub_common -body [string map [list @FAILS@ $fails] {
            sub_ready
            foreach m {decryptRoomMessage decryptForwarded} {
                mock_rename ::tacky_omemo $m $m.real
                set asIs [expr {$m eq "@FAILS@" ? {error "a fault of ours"} : {return $stanza}}]
                if {$m eq "decryptRoomMessage"} {
                    mock_proc ::tacky_omemo $m {room stanza} $asIs
                } else {
                    mock_proc ::tacky_omemo $m {stanza args} "if {\[llength \[xsearch \$stanza encrypted\]\]} {$asIs}; return \$stanza"
                }
            }
            try {
                set msg [sub_msg nurse "" sid-sealed]
                dict lappend msg children [j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 7 }] [j body -body OMEMO]
                catch {sub_deliver $msg}
                update
                set out [list [lmap r [$::_client message messagestore rows ${::room}?join] { list [dict get $r body] [dict get $r unreadable] }]]
            } finally {
                foreach m {decryptRoomMessage decryptForwarded} {
                    mock_rename ::tacky_omemo $m {}
                    mock_rename ::tacky_omemo $m.real $m
                }
            }
            ::tacky_messagestore TakeFaults
            set out
        }] -result {{{{Message not opened yet: something went wrong here} sealed}}}
}

test message-mucsub-a-decline-is-no-stranger-when-subscribed \
    {the stranger rule lets a subscribed room through as it does a joined one} \
    {*}$sub_common -body {
        tacky setting set -key messages_from_strangers -value 0
        $::_client message StrangerBlocked $::room [j message -type groupchat -from $::room/alice]
    } -result {0}

# r14 (the report of 2026-11-18): out of a room we thought we were in, the
# room's MUC/Sub events stored rows above what it never sent us; the next
# walk, after the newest row, left that span unread for good. A <Left> of
# a room last heard as an occupant before our newest rows starts the next
# walk (and the hole) from where it was last heard.
test message-mucsub-a-ghost-room-walks-from-where-it-was-last-heard \
    {put out of a room after its MUC/Sub events stored rows newer than its last occupant traffic, the room's next walk starts after the row it was last heard with, not after the newest, from the first such event on} \
    {*}$sub_common -body {
        set old $::tacky_message::OutSlackUs
        set ::tacky_message::OutSlackUs 100000
        try {
            sub_ready
            $::_client muc join -jid $::room -nick me
            $::_client conn feed [j presence -from $::room/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -affiliation none -role participant
                    j status -code 110
                }
            }]
            update idletasks
            set q [sub_mam_iq $::room]
            if {$q ne ""} { sub_mam_answer $q {} }
            $::_client conn feed [sub_msg alice "heard in the room" s1]
            update idletasks
            after 300 {set ::sub_waited 1}; vwait ::sub_waited
            sub_deliver [sub_msg bob "came over MUC/Sub" s2]
            update idletasks
            set before [dict get [$::_client message MucWalkStart $::room?join] value]
            $::_client muc SelfLeft $::room 1 {}
            set start [$::_client message MucWalkStart $::room?join]
            set again [$::_client message MucWalkStart $::room?join]
            list $before [dict get $start mode] [dict get $start value] [dict get $again value]
        } finally {
            set ::tacky_message::OutSlackUs $old
        }
    } -result {s1 after s1 s1}

# The report of 2026-12-09 (discuss@conference.another.im on a PC back after
# eight hours): our archive holds the room's MUC/Sub events only for the
# moments no device of ours was in the room, a few rows of the absence. The
# account's walk files them in the room's chat before the room is joined
# again, and the room's walk, after the newest stored row, then started
# above everything the room said while the phone was in it: the phone's own
# messages and what was said around them, never read. The room's walk start
# is kept (RoomFrontier) before the first such copy is stored.

# Answer MAM query $iq with {id stamp msgNode ...}, complete.
proc sub_mam_answer_at {iq results} {
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set to [xsearch $iq -get @to]
    set archive [expr {$to ne "" ? $to : $::acc}]
    foreach {id stamp msgNode} $results {
        $::_client mam onResultMessage [j message -from $archive {
            j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $msgNode
                }
            }
        }]
    }
    set fin [list -type result -id [dict get $iq attrs id]]
    if {$to ne ""} { lappend fin -from $to }
    $::_client iq feed [j iq {*}$fin {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm
        }
    }]
}

# The room's chat holds one row read from the room, id $sid at $stamp.
proc sub_room_row {sid stamp} {
    $::_client message messagestore store [list [dict create \
        timestamp [expr {[clock scan $stamp -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}] \
        chat_jid $::room?join from_jid $::room/alice body "read in the room" \
        server_id $sid own_id "" raw_xml ""]]
}

proc sub_join {} {
    $::_client muc join -jid $::room -nick me
    $::_client conn feed [j presence -from $::room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role participant
            j status -code 110
        }
    }]
    update idletasks
}

# The `after` cursor and the `start` bound of a MAM query.
proc sub_mam_after {iq} {
    xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm after -get body
}
proc sub_mam_start {iq} {
    set qnode [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
    foreach f [xsearch $qnode x field] {
        if {[xsearch $f -get @var] eq "start"} { return [xsearch $f value -get body] }
    }
    return ""
}

test message-mucsub-archived-copies-do-not-move-the-rooms-walk-start \
    {MUC/Sub copies the account's walk files in a room's chat before the room is joined leave the room's walk starting after the last row read from the room, not after the newest copy} \
    {*}$sub_common -body {
        sub_room_row s1 2026-10-01T02:00:00Z
        sub_ready
        sub_mam_answer_at [sub_mam_iq] [list \
            u7 2026-10-01T08:49:00Z [sub_archived_event [sub_msg bob "while nobody was in" r7]] \
            u8 2026-10-01T10:09:00Z [sub_archived_event [sub_msg bob "again nobody in" r8]]]
        sub_answer_info
        set bodies [lmap m [sub_rows $::room?join] {dict get $m content body}]
        set frontier [$::_client message RoomFrontier $::room?join get]
        sub_join
        sub_answer_info
        set peek [sub_mam_iq $::room]
        list [llength $bodies] [dict get $frontier value] \
            [dict get [$::_client message MucWalkStart $::room?join] value] \
            [sub_mam_start $peek]
    } -result {3 s1 s1 2026-10-01T01:55:00Z}

test message-mucsub-archived-copies-gap-is-walked-at-the-join \
    {the room's peek not reaching the row last read from the room, its walk goes on after that row and brings what the room said between the MUC/Sub copies} \
    {*}$sub_common -body {
        sub_room_row s1 2026-10-01T02:00:00Z
        sub_ready
        sub_mam_answer_at [sub_mam_iq] [list \
            u7 2026-10-01T08:49:00Z [sub_archived_event [sub_msg bob "while nobody was in" r7]]]
        sub_answer_info
        sub_join
        sub_answer_info
        # The peek: the room's newest rows, short of s1.
        set peek [sub_mam_iq $::room]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        $::_client mam onResultMessage [j message -from $::room {
            j result -ns urn:xmpp:mam:2 -id r9 -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-10-01T10:30:00Z
                    j #as-is [sub_msg bob "the newest" r9]
                }
            }
        }]
        $::_client iq feed [j iq -type result -id [dict get $peek attrs id] -from $::room {
            j fin -ns urn:xmpp:mam:2 {
                j set -ns http://jabber.org/protocol/rsm { j first -body r9; j last -body r9 }
            }
        }]
        update idletasks
        set walk [sub_mam_iq $::room]
        set after [sub_mam_after $walk]
        sub_mam_answer_at $walk [list \
            r2 2026-10-01T02:27:00Z [sub_msg me "from the phone" r2] \
            r7 2026-10-01T08:49:00Z [sub_msg bob "while nobody was in" r7] \
            r5 2026-10-01T09:04:00Z [sub_msg me "from the phone again" r5] \
            r9 2026-10-01T10:30:00Z [sub_msg bob "the newest" r9]]
        list $after [lmap m [sub_rows $::room?join] {dict get $m content body}] \
            [$::_client message RoomFrontier $::room?join get] \
            [llength [$::_client message messagestore hole list $::room?join]]
    } -result {s1 {{read in the room} {from the phone} {while nobody was in} {from the phone again} {the newest}} {} 0}

test message-mucsub-live-copy-out-of-the-room-keeps-the-rooms-walk-start \
    {a live MUC/Sub message of a room we are not in leaves the room's next walk starting after the last row read from the room} \
    {*}$sub_common -body {
        sub_room_row s1 2026-10-01T02:00:00Z
        sub_ready
        sub_mam_answer [sub_mam_iq] {}
        sub_deliver [sub_msg bob "came over MUC/Sub" s2]
        update idletasks
        list [llength [sub_rows $::room?join]] \
            [dict get [$::_client message MucWalkStart $::room?join] value]
    } -result {2 s1}

# The user, 2026-11-18 (app 0.8.11): a room's notice opened a 1:1 chat with
# the room's bare JID, and its page asked our archive with=room: ejabberd
# answers the MUC/Sub events it keeps for us (and a groupchat any archive
# kept), which were filed as the room's 1:1 messages.
test message-mucsub-a-1to1-page-of-the-rooms-bare-jid-files-none-of-its-traffic \
    {a 1:1 history page asked of a subscribed room's bare JID files neither the MUC/Sub event wrapper nor a groupchat as a 1:1 row, and the page answers empty} \
    {*}$sub_common -body {
        sub_ready
        sub_mam_answer [sub_mam_iq] {}
        set ::got none
        $::_client message history -chat $::room -command {apply {{m} {set ::got [llength $m]}}}
        set iq [sub_mam_iq]
        sub_mam_answer $iq [list u9 [sub_archived_event [sub_msg alice "while away" r9 -origin a-9]] \
            u10 [sub_msg bob "plain groupchat" r10]]
        # The page waits for the room's disco#info, as any page with its
        # copies does (message RoomInfoFirst).
        sub_answer_info
        list [lmap f [xsearch $iq query -ns urn:xmpp:mam:2 x field] { xsearch $f -get @var }] $::got \
            [llength [sub_rows $::room]] [llength [sub_rows $::room/bob]]
    } -result {{FORM_TYPE with} 0 0 0}

# === held for the room's answer, and not stored ===

# The room's event as the server sends and archives it, and a contact's line.
proc held_event {id body} {
    set st [sub_archived_event [sub_msg ann $body r$id -id g$id]]
    dict set st attrs id e$id
    dict lappend st children [j stanza-id -ns urn:xmpp:sid:0 -id s$id -by $::acc]
    return $st
}
proc held_line {id} {
    j message -type chat -id o$id -from alice@example.com/p -to $::acc {
        j body -body n$id
        j stanza-id -ns urn:xmpp:sid:0 -id s$id -by $::acc
    }
}
proc held_archive {stanza} {
    lappend ::held_archive [xsearch $stanza stanza-id -get @id] [tacky::clock microseconds] $stanza
}
proc held_live {id body} {
    set st [held_event $id $body]
    held_archive $st
    $::_client message OnSubscribedRoomMessage $::room [lindex [xsearch $st event items item message] 0]
    update
}
# $n lines of a contact's, ten seconds apart.
proc held_lines {n} {
    for {set i 0} {$i < $n} {incr i} {
        tacky::clock advance 10000
        set st [held_line [incr ::held_seq]]
        held_archive $st
        $::_client conn feed $st
    }
    update
}
proc held_start {} { expr {[$::_client message LostStart ""] ne ""} }
proc held_bodies {} { lmap r [$::_client message messagestore rows $::room?join] { dict get $r body } }
# What a new process on the same store does not have (the room's part of muc
# has it where muc is in parts).
proc held_forget {} {
    foreach {who names} {{message} {HeldCopies HeldStart HeldLost} {muc} {SubHeld SubInfoPending} {muc followed} {SubHeld SubInfoPending}} {
        foreach name $names {
            if {[catch { $::_client {*}$who info vars $name } var] || $var eq ""} continue
            switch $name {
                HeldCopies - HeldLost { set $var 0 }
                HeldStart { set $var "" }
                default { array unset $var }
            }
        }
    }
}
# The next login, its walk and the room's answer.
proc held_login {} {
    tacky::clock advance 600000
    $::_client conn fire_disconnect lost
    tacky::clock advance 600000
    $::_client conn fire_ready 0
    foreach _ {1 2 3} {
        tacky_mam_serve $::held_archive
        sub_answer_info
        update
    }
}
set held_common [dict merge $sub_common [dict create \
    -setup [dict get $sub_common -setup]\n[string cat {
        tacky::clock freeze
        set ::held_archive {}
        set ::held_seq 100
        set ::held_fail 0
        mock_rename ::tacky_messagestore store store.real
        mock_proc ::tacky_messagestore store {args} {
            if {$::held_fail > 0} { incr ::held_fail -1; error "database is locked" }
            $self store.real {*}$args
        }
        held_archive [held_line 0]
        sub_ready
        tacky_mam_serve $::held_archive
        tacky::clock advance 600000
    }] \
    -cleanup [string cat {
        tacky::clock thaw -drop
        mock_rename ::tacky_messagestore store {}
        mock_rename ::tacky_messagestore store.real store
    }]\n[dict get $sub_common -cleanup]]]

test message-mucsub-a-held-message-the-store-failed-is-walked-to \
    {the store locked as a held message is read, and more lines after it than the peek reads: the next login's walk starts below it, brings it once, and the start is gone} \
    {*}$held_common -body {
        held_live 1 held
        set ::held_fail 1
        sub_answer_info
        set out [list [held_bodies] [held_start]]
        held_lines 150
        held_login
        lappend out [held_bodies] [held_start]
    } -result {{} 1 held 0}

test message-mucsub-a-held-message-of-a-process-that-ended-is-walked-to \
    {the process ends while a message is held: its start was on disk already, and the next process's walk brings it} \
    {*}$held_common -body {
        held_live 1 held
        # (Before the lines: their time would end the wait for the room.)
        held_forget
        set out [list [held_bodies] [held_start]]
        held_lines 150
        held_login
        lappend out [held_bodies] [held_start]
    } -result {{} 1 held 0}

test message-mucsub-held-messages-stored-leave-no-start \
    {held, read once the room answered, or as the stream dropped: no start is left for a walk} \
    {*}$held_common -body {
        held_live 1 one
        held_live 2 two
        set out [list [held_start]]
        sub_answer_info
        lappend out [held_bodies] [held_start]
        # The room has answered: nothing is held, nothing written.
        held_live 3 three
        lappend out [held_start]
        $::_client conn fire_disconnect lost
        $::_client conn fire_ready 1
        held_live 4 four
        lappend out [held_start]
        $::_client conn fire_disconnect lost
        lappend out [held_bodies] [held_start]
    } -result {1 {one two} 0 0 1 {one two three four} 0}

test message-mucsub-one-of-two-held-that-fails-keeps-the-start \
    {of two held the first is not stored, the second is: the start stays, and the walk brings the first, once} \
    {*}$held_common -body {
        held_live 1 one
        held_live 2 two
        set ::held_fail 1
        sub_answer_info
        set out [list [held_bodies] [held_start]]
        held_lines 150
        held_login
        lappend out [lsort [held_bodies]] [held_start]
    } -result {two 1 {one two} 0}

test message-mucsub-a-start-that-stood-before-stays \
    {a start was there for a loss before: messages held and stored after it do not take it away} \
    {*}$held_common -body {
        $::_client message KeepLostStarts [$::_client message LostStarts {} [tacky::clock microseconds]]
        set was [lrange [$::_client message LostStart ""] 0 3]
        held_live 1 held
        sub_answer_info
        list [held_bodies] [expr {[lrange [$::_client message LostStart ""] 0 3] eq $was}]
    } -result {held 1}

# A room's message that comes while the account's walk is out, and that the
# walk's page, read before, does not hold.
proc held_in_walk {id body} {
    set st [held_event $id $body]
    $::_client message OnSubscribedRoomMessage $::room [lindex [xsearch $st event items item message] 0]
    update
    tacky_mam_serve $::held_archive
    held_archive $st
}
proc held_next {} {
    tacky::clock advance 600000
    $::_client conn fire_disconnect lost
    tacky::clock advance 600000
    $::_client conn fire_ready 0
}
# Whether the next walk goes on after the newest line stored.
proc held_from_top {} {
    set top [lindex [lsort -integer [lmap r [$::_client message messagestore rows alice@example.com] { dict get $r timestamp }]] end]
    expr {[lindex [$::_client message CatchupAnchor] 2] == $top}
}

test message-mucsub-a-start-of-before-goes-though-rooms-speak-at-sign-in \
    {a start stands from a loss before; at each sign-in a room's message is held while the walk is out, and is stored after its end: the first walk takes that start away, and no sign-in after it walks from there} \
    {*}$held_common -body {
        $::_client message KeepLostStarts [$::_client message LostStarts {} [tacky::clock microseconds]]
        set old [lrange [$::_client message LostStart ""] 0 3]
        set out {}
        foreach id {1 2 3} {
            held_lines 60
            held_next
            held_in_walk $id held$id
            # The walk is over and the message still held: a start, not the old one.
            lappend out [expr {[held_start] && [lrange [$::_client message LostStart ""] 0 3] ne $old}]
            sub_answer_info
            lappend out [held_start] [held_from_top]
        }
        lappend out [held_bodies]
    } -result {1 0 1 1 0 1 1 0 1 {held1 held2 held3}}

test message-mucsub-a-message-held-over-the-walks-end-is-walked-to \
    {the walk that began from a start of before ends while a message is held, and the process ends then: the start noted in its place brings the message} \
    {*}$held_common -body {
        $::_client message KeepLostStarts [$::_client message LostStarts {} [tacky::clock microseconds]]
        held_lines 60
        held_next
        held_in_walk 1 held
        held_forget
        set out [list [held_bodies] [held_start]]
        held_lines 150
        held_login
        lappend out [held_bodies] [held_start] [held_from_top]
    } -result {{} 1 held 0 1}

foreach {what fails} {the-line 0 both 1} {
test message-mucsub-a-loss-beside-a-held-message-$what \
    {a contact's line the store fails while a room's message is held (and, for `both`, the held one too): the start stays for what was lost, one walk brings it, once, and the next starts from the top} \
    {*}$held_common -body [string map [list @F@ $fails] {
        held_live 1 held
        set st [held_line 90]
        held_archive $st
        set ::held_fail 1
        catch { $::_client conn feed $st }
        update
        set ::held_fail @F@
        sub_answer_info
        set ::held_fail 0
        set out [list [held_bodies] [held_start]]
        held_lines 150
        held_login
        lappend out [held_bodies] [held_start] [held_from_top] \
            [llength [lsearch -all -exact [lmap r [$::_client message messagestore rows alice@example.com] { dict get $r body }] n90]]
        held_login
        lappend out [held_start] [held_from_top]
    }] -result [list [if {$fails} {string cat ""} else {string cat held}] 1 held 0 1 1 0 1]
}

test message-mucsub-a-fault-in-the-fresh-start-does-not-cut-the-walks-end \
    {the walk from a start of before ends with a message held, and noting its start fails by a fault of ours: the walk settles all the same, the fault is kept, the old start stays, and the next walk takes it away} \
    {*}$held_common -body {
        $::_client message KeepLostStarts [$::_client message LostStarts {} [tacky::clock microseconds]]
        set old [$::_client message LostStart ""]
        held_lines 60
        held_next
        ::tacky_messagestore TakeFaults
        mock_rename ::tacky_message LostStarts LostStarts.real
        mock_proc ::tacky_message LostStarts {args} { error "a fault of ours" }
        try {
            catch { held_in_walk 1 held }
        } finally {
            mock_rename ::tacky_message LostStarts {}
            mock_rename ::tacky_message LostStarts.real LostStarts
        }
        set out [list [$::_client message Syncing ""] [lmap f [::tacky_messagestore TakeFaults] { dict get $f what }] \
            [expr {[$::_client message LostStart ""] eq $old}]]
        sub_answer_info
        held_login
        lappend out [held_start] [held_from_top]
    } -result {0 {{the start of what is held}} 1 0 1}
