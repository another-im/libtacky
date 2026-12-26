# Tests for XEP-0439 Quick Responses in a room's chat (since 1.4.0;
# quickresponses.tcl ParseQuick with $room, message.tcl select_action, PressHolder,
# ActionPmBounced): a room occupant's actions on the room's row (its
# responses and web app marks left out), pressed with a private message to
# that occupant (XEP-0045 7.5) only while the same occupant holds its nick,
# refused by the room as <ActionRefused>, replaced by its corrections; the
# occupant's answer an ordinary private message; nothing but XEP-0439 read.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set qrr_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    c omemo set_enabled -jid bot@gw.example -value 0
}]

set ROOM -100123@gw.example
set CHAT -100123@gw.example?join
set NS_QR urn:xmpp:tmp:quick-response

# Join $::ROOM as `me`, the bot `QuizBot` (occupant id bot-occ) in it.
proc qrr_join {{ids 1}} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Group
            foreach f [if {$ids} {list http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} {list http://jabber.org/protocol/muc urn:xmpp:sid:0}] { j feature -var $f }
        }
    }]
    qrr_occupant QuizBot [if {$ids} {string cat bot-occ}]
    c.conn feed [j presence -from $::ROOM/me {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id my-occ
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    update idletasks
}

# $nick's presence in $::ROOM, with occupant id $occ (none for ""), or
# its leaving ($type unavailable).
proc qrr_occupant {nick occ {type ""}} {
    set attrs [list -from $::ROOM/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    c.conn feed [j presence {*}$attrs {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role [expr {$type eq "unavailable" ? "none" : "participant"}] -affiliation member
        }
    }]
}

# The bot's message in the room: Yes/No callbacks, a link line, and a reply
# keyboard a room must not keep. Body offsets: "Ready?\n\n" 0-8, "[Yes]
# [No]\n" 8-19 (the button line and its line break, the fallback's range),
# "Docs: https://example.org/docs" 19-49, a plain link line.
proc qrr_room_message {{id g1} {replace ""}} {
    c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id $id {
        j body -body "Ready?\n\n\[Yes\] \[No\]\nDocs: https://example.org/docs"
        j action -ns $::NS_QR -id 4711:eWVz -label Yes
        j action -ns $::NS_QR -id 4711:bm8 -label No
        j response -ns $::NS_QR -value Menu
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 19 }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::ROOM
        if {$replace ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $replace }
    }]
}

proc qrr_rows {chat} { dict get [c message messagestore get latest $chat] messages }
proc qrr_row {chat} { lindex [qrr_rows $chat] end }
proc qrr_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne $name} continue
        lrange $e 2 end
    }
}


test qrr-room-row-keeps-actions-not-responses {an occupant's message in a room keeps its actions, no responses, the button lines gone and the link line kept} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message
        set m [qrr_row $::CHAT]
        list [dict get $m content body] [dict get $m actions] [dict exists $m responses]
    } -result [list "Ready?\n\nDocs: https://example.org/docs" {{id 4711:eWVz label Yes} {id 4711:bm8 label No}} 0]

test qrr-no-custom-layout-is-read {a <keyboard/> beside the actions (the retired https://ns.another.im/keyboard/1) is not read: no keyboard on the row, the lines its fallback names kept} \
    {*}$qrr_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k1 {
            j body -body "See\nSite: https://example.org"
            j action -ns $::NS_QR -id 1:YQ -label A
            j keyboard -ns https://ns.another.im/keyboard/1 { j row { j button -url https://example.org -label Site } }
            j fallback -ns urn:xmpp:fallback:0 -for https://ns.another.im/keyboard/1 { j body -start 3 -end 29 }
        }]
        set m [qrr_row bot@gw.example]
        list [dict get $m content body] [dict exists $m keyboard] [dict get $m actions]
    } -result [list "See\nSite: https://example.org" 0 {{id 1:YQ label A}}]

test qrr-room-correction-replaces-and-takes-away {the bot's correction in the room replaces the actions; one with none takes them away} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message g1
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id g2 {
            j body -body "Ready?\n\n\[Done\]"
            j action -ns $::NS_QR -id 4711:ZG9uZQ -label Done
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 14 }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
            j replace -ns urn:xmpp:message-correct:0 -id g1
        }]
        set m [qrr_row $::CHAT]
        set r1 [list [llength [qrr_rows $::CHAT]] [dict get $m actions]]
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id g3 {
            j body -body "Ready? Thanks."
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
            j replace -ns urn:xmpp:message-correct:0 -id g1
        }]
        set m [qrr_row $::CHAT]
        list {*}$r1 [dict get $m content body] [dict exists $m actions]
    } -result {1 {{id 4711:ZG9uZQ label Done}} {Ready? Thanks.} 0}

test qrr-room-answer-is-an-ordinary-private-message {the occupant's answer to our press is an ordinary private message, stored and told as <New>, whatever it carries} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message
        set mid [row_id_of c $::CHAT [dict get [qrr_row $::CHAT] timestamp]]
        c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz
        set ::_emitted {}
        c.conn feed [j message -type chat -from $::ROOM/QuizBot -to user@test.example.com/res -id a1 {
            j body -body "You voted Yes"
            j answer -ns https://ns.another.im/keyboard/1 -action 4711:eWVz -alert 1
            j x -ns http://jabber.org/protocol/muc#user
        }]
        list [lmap m [qrr_rows $::ROOM/QuizBot] { dict get $m content body }] \
            [expr {[llength [qrr_events <New>]] > 0}] [llength [qrr_events <ActionAnswered>]]
    } -result {{{You voted Yes}} 1 0}

test qrr-room-press-is-a-private-message {select_action on a room's row sends the occupant a bodiless private message with the muc#user x, never the room, and stores nothing} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message
        set ts [dict get [qrr_row $::CHAT] timestamp]
        c.conn clear
        c message select_action -chat $::CHAT -message_id [row_id_of c $::CHAT $ts] -id 4711:bm8
        set st [lindex [c.conn get_written] end]
        list [llength [c.conn get_written]] [xsearch $st -get @to] [xsearch $st -get @type] \
            [llength [xsearch $st body]] [xsearch $st action-selected -ns $::NS_QR -get @id] \
            [llength [xsearch $st x -ns http://jabber.org/protocol/muc#user]] [llength [qrr_rows $::CHAT]]
    } -result [list 1 $::ROOM/QuizBot chat 0 4711:bm8 1 1]

test qrr-room-press-bounced-is-told {the room refusing the press (nobody under the nick) is told once as <ActionRefused>; an error from another occupant is not} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message
        set ts [dict get [qrr_row $::CHAT] timestamp]
        set mid [row_id_of c $::CHAT $ts]
        c.conn clear
        c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz
        set wid [xsearch [lindex [c.conn get_written] end] -get @id]
        set ::_emitted {}
        set bounce [list apply {{from wid} {
            c.conn feed [j message -type error -from $from -to user@test.example.com/res -id $wid {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }}]
        {*}$bounce $::ROOM/mallory $wid
        {*}$bounce $::ROOM/QuizBot $wid
        {*}$bounce $::ROOM/QuizBot $wid
        set r [qrr_events <ActionRefused>]
        set d [lindex $r 0]
        list [llength $r] [expr {[dict get $d -chat] eq $::CHAT}] [expr {[dict get $d -message_id] eq $mid}] \
            [dict get $d -id] [dict get $d -condition]
    } -result {1 1 1 4711:eWVz item-not-found}

test qrr-room-press-refused-when-the-nick-changed-hands {after the bot leaves and another occupant comes in under its nick with another occupant id, select_action refuses in words and writes nothing; with nobody under the nick too} \
    {*}$qrr_env -body {
        qrr_join
        qrr_room_message
        set mid [row_id_of c $::CHAT [dict get [qrr_row $::CHAT] timestamp]]
        qrr_occupant QuizBot bot-occ unavailable
        c.conn clear
        set r1 [list [catch {c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz} e1] \
            [string match "*no longer in the room*" $e1]]
        qrr_occupant QuizBot mallory-occ
        set r2 [list [catch {c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz} e2] \
            [string match "*no longer in the room*" $e2]]
        list {*}$r1 {*}$r2 [llength [c.conn get_written]]
    } -result {1 1 1 1 0}

test qrr-room-without-occupant-ids-goes-by-presence {in a room that gives no occupant ids a press goes while the nick's holder has been there since the row, and is refused once the nick was left and taken again} \
    {*}$qrr_env -body {
        qrr_join 0
        after 2
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id n1 {
            j body -body "Go?"
            j action -ns $::NS_QR -id 1:Z28 -label Go
        }]
        set mid [row_id_of c $::CHAT [dict get [qrr_row $::CHAT] timestamp]]
        c.conn clear
        c message select_action -chat $::CHAT -message_id $mid -id 1:Z28
        set n1 [llength [c.conn get_written]]
        qrr_occupant QuizBot "" unavailable
        after 2
        qrr_occupant QuizBot ""
        c.conn clear
        list $n1 [catch {c message select_action -chat $::CHAT -message_id $mid -id 1:Z28}] [llength [c.conn get_written]]
    } -result {1 1 0}

test qrr-room-buttons-open-no-web-app {a room message's web app marks are not applied to its actions} \
    {*}$qrr_env -body {
        qrr_join
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id w1 {
            j body -body "Shop"
            j action -ns $::NS_QR -id 5:app-0 -label Shop
            j webapps -ns https://ns.another.im/mtproto/1 { j app -action 5:app-0 -ref eyJrIjoxfQ }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
        }]
        set row [c message messagestore rowAt $::CHAT [dict get [qrr_row $::CHAT] timestamp]]
        dict get [dict get $row quick] actions
    } -result {{id 5:app-0 label Shop}}
