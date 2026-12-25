# A sender's own id (origin-id or @id) used again for another message, as a
# script that numbers its messages from 1 each run does, on a server that
# stamps no stanza-id (Openfire).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
set acc user@test.example.com
set common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key messages_from_strangers -value 1
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    set ::alerts {}
    tacky listen notify <Notify> {apply {{ev} { lappend ::alerts [dict get $ev -body] }}}
    $::_client conn configure -bound-jid $::acc/res
}]
proc timed {env body result} {
    dict set env -cleanup "tacky::clock thaw -drop; [dict get $env -cleanup]"
    list {*}$env -body "tacky::clock freeze; $body" -result $result
}
proc hours {n} { tacky::clock advance [expr {$n * 3600000}] }
proc inc {body id args} {
    $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone { j body -body $body; foreach c $args { j #as-is $c } }]
    update
}
proc bodies {{chat alice@example.com}} {
    lmap m [dict get [$::_client message messagestore get latest $chat] messages] { dict getdef $m content body "" }
}
proc sids {{chat alice@example.com}} {
    lmap m [dict get [$::_client message messagestore get latest $chat] messages] { dict getdef $m server_id "" }
}
proc arch {sid us id body args} {
    j result -ns urn:xmpp:mam:2 -id $sid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $us]
            j message -type chat -id $id -from alice@example.com/phone -to user@test.example.com {
                j body -body $body; foreach c $args { j #as-is $c }
            }
        }
    }
}
proc now {} { tacky::clock microseconds }
test reused-id-two-messages {two messages of a sender under one id of its own, no archive id on either: both are rows} \
    {*}[timed $common {
        inc "see you at five" m1; tacky::clock advance 20
        inc "no, at six, and bring the keys" m1
        bodies
    } {{see you at five} {no, at six, and bring the keys}}]

test reused-id-next-day {the same the next day} \
    {*}[timed $common {
        inc "see you at five" 1; hours 24
        inc "the house is on fire" 1
        bodies
    } {{see you at five} {the house is on fire}}]

test reused-id-the-same-words-next-day {the same id and the same words a day later are a second message} \
    {*}[timed $common {
        inc "disk 80 %" 1; hours 24
        inc "disk 80 %" 1
        bodies
    } {{disk 80 %} {disk 80 %}}]

test reused-id-a-replay-after-a-night {the stream drops, the device sleeps ten hours and resumes: the replay, with no delay, is the row it has} \
    {*}[timed $common {
        inc "see you at five" m1
        $::_client conn fire_interrupted "link lost"; hours 10; $::_client conn fire_ready 1
        inc "see you at five" m1
        bodies
    } {{see you at five}}]

test reused-id-the-bound {the same words under one id: eleven hours apart one message, thirteen hours apart two} \
    {*}[timed $common {
        inc "disk 80 %" 1; hours 11
        inc "disk 80 %" 1
        set r [llength [bodies]]; hours 2
        inc "disk 80 %" 1
        list $r [llength [bodies]]
    } {1 2}]

test reused-id-a-replay-stamped {handed over from the server's offline store two days later, its delay saying when it came: one row} \
    {*}[timed $common {
        set at [now]
        inc "see you at five" m1
        $::_client conn fire_interrupted "link lost"; hours 48; $::_client conn fire_ready 0
        inc "see you at five" m1 [j delay -ns urn:xmpp:delay -from test.example.com -stamp [FormatTimestampISO $at]]
        bodies
    } {{see you at five}}]

test reused-id-corrected {a corrected row is known by its first words, live and from the archive; other words under its id are another message} \
    {*}[timed $common {
        set at [now]; inc "see you at five" 1; hours 1
        inc "see you at six" 2 [j replace -ns urn:xmpp:message-correct:0 -id 1]; hours 1
        inc "see you at five" 1
        tacky_catchup_run [dict create messages [list [arch A $at 1 "see you at five"]]]
        set r [list [bodies]]
        inc "the house is on fire" 1
        lappend r [bodies]
    } {{{see you at six}} {{see you at six} {the house is on fire}}}]

test reused-id-retracted {so is a retracted one: its first form does not come back, a new message under its id does show} \
    {*}[timed $common {
        set at [now]; inc "see you at five" 1; hours 1
        inc "" 2 [j retract -ns urn:xmpp:message-retract:1 -id 1]; hours 1
        inc "see you at five" 1
        tacky_catchup_run [dict create messages [list [arch A $at 1 "see you at five"]]]
        set r [llength [bodies]]
        inc "the house is on fire" 1
        list $r [llength [bodies]] [lindex [bodies] end]
    } {1 2 {the house is on fire}}]

test reused-id-archives-copy {the archive's copy of the second, met first there: its own row} \
    {*}[timed $common {
        inc "see you at five" 1
        tacky_catchup_run [dict create messages [list [arch arch2 [expr {[now] + 5000000}] 1 "the house is on fire"]]]
        bodies
    } {{see you at five} {the house is on fire}}]

test reused-id-the-archives-ids-find-their-rows {two live rows with one id and one text, a day apart: each takes the id of its own archive copy, and nothing doubles} \
    {*}[timed $common {
        set a [now]; inc "disk 80 %" 1; hours 24
        set b [now]; inc "disk 80 %" 1; hours 1
        tacky_catchup_run [dict create messages [list [arch A $a 1 "disk 80 %"] [arch B $b 1 "disk 80 %"]]]
        list [bodies] [sids]
    } {{{disk 80 %} {disk 80 %}} {A B}}]

test reused-id-two-archived-with-the-same-words {two messages of the archive with one id and one text, a day apart, are two rows} \
    {*}[timed $common {
        set a [now]; hours 24; set b [now]; hours 1
        tacky_catchup_run [dict create messages [list [arch A $a 1 "disk 80 %"] [arch B $b 1 "disk 80 %"]]]
        list [bodies] [sids]
    } {{{disk 80 %} {disk 80 %}} {A B}}]

test reused-id-after-a-deletion {a message deleted here does not come back by a replay or the archive's copy; a later one under its id does show} \
    {*}[timed $common {
        set at [now]; inc "see you at five" 1
        set id [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] id]
        $::_client message delete -chat alice@example.com -ids [list $id]
        hours 1
        inc "see you at five" 1
        tacky_catchup_run [dict create messages [list [arch A $at 1 "see you at five"]]]
        set r [list [bodies]]
        inc "the house is on fire" 1
        hours 24
        inc "see you at five" 1
        lappend r [bodies]
    } {{} {{the house is on fire} {see you at five}}}]

test reused-id-after-a-corrected-one-was-deleted {the archive's first form of a message corrected and then deleted does not come back} \
    {*}[timed $common {
        set at [now]; inc "see you at five" 1; hours 1
        inc "see you at six" 2 [j replace -ns urn:xmpp:message-correct:0 -id 1]
        set id [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] id]
        hours 1
        $::_client message delete -chat alice@example.com -ids [list $id]
        tacky_catchup_run [dict create messages [list [arch A $at 1 "see you at five"]]]
        bodies
    } {}]

test reused-id-room {a room's occupant under one id twice, the room stamping no stanza-id} \
    {*}[timed $common {
        set room room@muc.example.com
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -from $room/me { j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 } }]
        $::_client conn feed [j message -type groupchat -from $room { j subject }]
        foreach {h words} {0 "disk 80 %" 1 "disk 100 %, database down" 24 "disk 80 %"} {
            hours $h
            $::_client conn feed [j message -type groupchat -id 1 -from $room/bot { j body -body $words }]
        }
        bodies $room?join
    } {{disk 80 %} {disk 100 %, database down} {disk 80 %}}]

# -- sealed rows ---------------------------------------------------------------

proc row {args} {
    dict merge {timestamp 100000000000 chat_jid alice@example.com from_jid alice@example.com from_resource phone
        origin_id 1 server_id "" own_id "" body one encryption omemo unreadable ""} $args
}
proc file_rows {args} {
    foreach r $args { $::_client message messagestore store [list $r] }
    bodies
}
test reused-id-sealed {two opened OMEMO messages under one id, other words: two rows} {*}$common -body {
    file_rows [row] [row body two timestamp 100005000000]
} -result {one two}
test reused-id-sealed-copy-not-read {the copy whose key was spent is the opened row's all the same} {*}$common -body {
    file_rows [row] [row body "cannot be read" unreadable crypto server_id A timestamp 100005000000]
} -result {one}
test reused-id-sealed-live {the same live, both with an archive id: two rows} {*}$common -body {
    file_rows [row server_id A] [row body two server_id B live 1 timestamp 100005000000]
} -result {one two}

# -- copies whose words are no judge -------------------------------------------

test reused-id-contact-archive {a contact's own archive words a message otherwise: the row's copy within the bound, another message past it} {*}$common -body {
    set r [list [file_rows [row encryption "" server_id s1] \
        [row encryption "" body "one, as a gateway words it" contact_archive 1 timestamp 100001000000]]]
    lappend r [file_rows [row encryption "" body later contact_archive 1 timestamp 200000000000]]
} -result {one {one later}}
test reused-id-no-words {a copy with no words is the row's, though a caption came to it since; past the bound it is another message} {*}$common -body {
    list [file_rows [row encryption ""] [row encryption "" body "" timestamp 100005000000]] \
        [file_rows [row encryption "" body "" timestamp 200000000000]]
} -result {one {one {}}}

# -- words changed here since ---------------------------------------------------

proc unpreserved {env} { dict set env -setup "[dict get $env -setup]\n\[\$::_client cget -owner\] setting set -key preserve_history -value 0"; return $env }
foreach {how change left} {
    corrected {inc "see you at six" 2 [j replace -ns urn:xmpp:message-correct:0 -id 1]} {{see you at six}}
    retracted {inc "" 2 [j retract -ns urn:xmpp:message-retract:1 -id 1]} {{}}
} {
    test reused-id-$how-no-first-form {preserve_history off: the archive's first form of a corrected or retracted message, and its replay, are the row, and nothing is told} \
        {*}[timed [unpreserved $common] [string map [list @CHANGE@ $change] {
            set at [now]; inc "see you at five" 1; hours 1
            @CHANGE@
            set ::alerts {}; hours 1
            tacky_catchup_run [dict create messages [list [arch A $at 1 "see you at five"]]]
            inc "see you at five" 1
            list [bodies] $::alerts
        }] [list $left {}]]
}

test reused-id-one-file-taken-off {one file of a message deleted here does not come back by the archive's copy, nor a file message as a second row} \
    {*}[timed $common {
        set at [now]
        set words "look https://h.example/a.png https://h.example/b.png"
        file_rows [row timestamp $at encryption "" body $words raw_xml "<message><body>$words</body></message>" \
            attachments {{url https://h.example/a.png} {url https://h.example/b.png}}]
        set row [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0]
        # (As message.tcl hands it the files that stay.)
        $::_client message messagestore dropFiles alice@example.com [dict get $row timestamp] \
            [lrange [dict get $row content attachments] 1 end]
        hours 1
        tacky_catchup_run [dict create messages [list [arch A $at 1 $words]]]
        inc $words 1
        list [llength [bodies]] [dict get [$::_client message messagestore rowAt alice@example.com [dict get $row timestamp]] body]
    } {1 {look  https://h.example/b.png}}]

test reused-id-deleted-corrected-replay {a corrected message deleted here does not come back by a replay of its first form} \
    {*}[timed $common {
        inc "see you at five" 1; hours 1
        inc "see you at six" 2 [j replace -ns urn:xmpp:message-correct:0 -id 1]
        set id [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] id]
        $::_client message delete -chat alice@example.com -ids [list $id]
        hours 1
        inc "see you at five" 1
        bodies
    } {}]

test reused-id-deleted-by-an-older-store {a deletion that kept no hash of the words: a replay within the bound does not come back, a message past it shows} \
    {*}[timed $common {
        inc "see you at five" 1
        set id [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] id]
        $::_client message delete -chat alice@example.com -ids [list $id]
        [[$::_client message messagestore cget -store] db] eval {UPDATE message_deleted SET body_hash=''}
        hours 1
        inc "see you at five" 1
        set r [llength [bodies]]; hours 24
        inc "see you at five" 1
        list $r [llength [bodies]]
    } {0 1}]

test reused-id-deleted-sealed {a deleted message whose kept stanza has no words (a sealed one's): its replay does not come back, another message under its id does show at once} \
    {*}[timed $common {
        file_rows [row timestamp [now] raw_xml "<message><encrypted/></message>"]
        set id [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0] id]
        $::_client message delete -chat alice@example.com -ids [list $id]
        hours 1
        list [file_rows [row timestamp [now]]] [file_rows [row timestamp [now] body two]]
    } {{} two}]

# -- a room that stamps no stanza-id ---------------------------------------------

proc room_join {history} {
    set room room@muc.example.com
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me { j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 } }]
    foreach {at id words} $history {
        $::_client conn feed [j message -type groupchat -id $id -from $room/bot { j body -body $words
            j delay -ns urn:xmpp:delay -from $room -stamp [FormatTimestampISO $at] }]
    }
    $::_client conn feed [j message -type groupchat -from $room { j subject }]
}
test reused-id-room-history-at-each-join {a room's history replayed at each join, two days old by its delay: no join adds a row, live lines and lines first met as history alike} \
    {*}[timed $common {
        set room room@muc.example.com
        set old [expr {[now] - 200000000000}]
        room_join [list $old 1 "disk 70 %"]
        set at [now]
        $::_client conn feed [j message -type groupchat -id 1 -from $room/bot { j body -body "disk 80 %" }]
        set r {}
        foreach h {48 48} {
            $::_client conn fire_disconnect "link lost"; hours $h; $::_client conn fire_ready 0
            room_join [list $old 1 "disk 70 %" $at 1 "disk 80 %"]
            lappend r [bodies $room?join]
        }
        set r
    } {{{disk 70 %} {disk 80 %}} {{disk 70 %} {disk 80 %}}}]

# -- the store and the notices together --------------------------------------------

test reused-id-told {each of a sender's messages under one id is told once: other words at once, the same the next day; a replay is not} \
    {*}[timed $common {
        inc "disk 80 %" 1; tacky::clock advance 20
        inc "disk 100 %, database down" 1; hours 1
        inc "disk 100 %, database down" 1; hours 24
        inc "disk 80 %" 1
        list [bodies] $::alerts
    } {{{disk 80 %} {disk 100 %, database down} {disk 80 %}} {{disk 80 %} {disk 100 %, database down} {disk 80 %}}}]

cleanupTests
