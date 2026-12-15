# Tests for a bot's keyboard beyond the flat XEP-0439 list (since 1.4.0;
# message.tcl ParseQuick, KeyboardRows, QuickFors, select_action,
# ActionPmBounced, ActionAnswered; messagestore.tcl's Message.keyboard;
# docs/protocol/keyboard-1.md): a room occupant's actions on the room's row
# (its responses left out), pressed with a private message to that
# occupant and refused by the room as <ActionRefused>; the
# https://ns.another.im/keyboard/1 layout read into rows with link buttons,
# its link lines gone from the body only when every link was taken, a
# correction replacing it; and a sender's <answer/> to a press of ours told
# as <ActionAnswered> instead of a row.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set kb_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    c omemo set_enabled -jid bot@gw.example -value 0
}]

set ROOM -100123@gw.example
set CHAT -100123@gw.example?join
set NS_QR urn:xmpp:tmp:quick-response
set NS_KB https://ns.another.im/keyboard/1

# Join $::ROOM as `me`, the bot `QuizBot` (occupant id bot-occ) in it.
proc kb_join {{ids 1}} {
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
    kb_occupant QuizBot [if {$ids} {string cat bot-occ}]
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
proc kb_occupant {nick occ {type ""}} {
    set attrs [list -from $::ROOM/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    c.conn feed [j presence {*}$attrs {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role [expr {$type eq "unavailable" ? "none" : "participant"}] -affiliation member
        }
    }]
}

# The bot's message in the room: Yes/No callbacks in a row, a link row, and
# a reply keyboard a room must not keep. Body offsets: "Ready?\n\n" 0-8,
# "[Yes] [No]" 8-18, "\n" 18, "Docs: https://example.org/docs" 19-49.
proc kb_room_message {{id g1} {replace ""}} {
    c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id $id {
        j body -body "Ready?\n\n\[Yes\] \[No\]\nDocs: https://example.org/docs"
        j action -ns $::NS_QR -id 4711:eWVz -label Yes
        j action -ns $::NS_QR -id 4711:bm8 -label No
        j response -ns $::NS_QR -value Menu
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 18 }
        j keyboard -ns $::NS_KB {
            j row { j button -action 4711:eWVz; j button -action 4711:bm8 }
            j row { j button -url https://example.org/docs -label Docs }
        }
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_KB { j body -start 18 -end 49 }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::ROOM
        if {$replace ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $replace }
    }]
}

proc kb_rows {chat} { dict get [c message messagestore get latest $chat] messages }
proc kb_row {chat} { lindex [kb_rows $chat] end }
proc kb_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne $name} continue
        lrange $e 2 end
    }
}

test keyboard-room-row-keeps-actions-and-rows-not-responses {an occupant's message in a room keeps its actions and keyboard rows, no responses, and goes without both fallbacks' lines} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set m [kb_row $::CHAT]
        list [dict get $m content body] [dict get $m actions] [dict exists $m responses] [dict get $m keyboard]
    } -result [list Ready? {{id 4711:eWVz label Yes} {id 4711:bm8 label No}} 0 \
        {{buttons {{action 4711:eWVz} {action 4711:bm8}}} {buttons {{url https://example.org/docs label Docs}}}}]

test keyboard-one-to-one-rows-and-bad-buttons {a 1:1 keyboard's rows: a button naming no action, an action named twice and links that are not http(s), carry userinfo or a space are left out; a link left out keeps the link lines in the body} \
    {*}$kb_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k1 {
            j body -body "Pick\n\n\[A\]\nJS: javascript:alert(1)"
            j action -ns $::NS_QR -id a -label A
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 6 -end 9 }
            j keyboard -ns $::NS_KB {
                j row { j button -action a; j button -action a; j button -action ghost }
                j row { j button -url javascript:alert(1) -label JS }
                j row { j button -url https://good.example@evil.example/ -label Spoof }
                j row { j button -url "https://a.example/x y" -label Space }
                j row { j button -url HTTP://ok.example/p?q=1 }
                j row { j button -label nothing }
            }
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_KB { j body -start 9 -end 32 }
        }]
        set m [kb_row bot@gw.example]
        list [dict get $m content body] [dict get $m keyboard]
    } -result [list "Pick\n\n\nJS: javascript:alert(1)" \
        {{buttons {{action a}}} {buttons {{url HTTP://ok.example/p?q=1 label HTTP://ok.example/p?q=1}}}}]

test keyboard-links-alone-are-a-keyboard {a message offering only link buttons keeps them as its keyboard, the link lines gone} \
    {*}$kb_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k2 {
            j body -body "See\nSite: https://example.org"
            j keyboard -ns $::NS_KB { j row { j button -url https://example.org -label Site } }
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_KB { j body -start 3 -end 29 }
        }]
        set m [kb_row bot@gw.example]
        list [dict get $m content body] [dict exists $m actions] [dict get $m keyboard]
    } -result {See 0 {{buttons {{url https://example.org label Site}}}}}

test keyboard-limits {at most 8 buttons a row and 100 buttons in all are kept (16 rows at most)} \
    {*}$kb_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k3 {
            j body -body "many"
            j keyboard -ns $::NS_KB {
                for {set r 0} {$r < 20} {incr r} {
                    j row { for {set b 0} {$b < 10} {incr b} { j button -url https://x.example/$r/$b } }
                }
            }
        }]
        set kb [dict get [kb_row bot@gw.example] keyboard]
        list [llength $kb] [llength [dict get [lindex $kb 0] buttons]]
    } -result {13 8}

test keyboard-room-correction-replaces-and-takes-away {the bot's correction in the room replaces the keyboard; one with no buttons takes actions and keyboard away} \
    {*}$kb_env -body {
        kb_join
        kb_room_message g1
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id g2 {
            j body -body "Ready?\n\n\[Done\]"
            j action -ns $::NS_QR -id 4711:ZG9uZQ -label Done
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 14 }
            j keyboard -ns $::NS_KB { j row { j button -action 4711:ZG9uZQ } }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
            j replace -ns urn:xmpp:message-correct:0 -id g1
        }]
        set m [kb_row $::CHAT]
        set r1 [list [llength [kb_rows $::CHAT]] [dict get $m actions] [dict get $m keyboard]]
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id g3 {
            j body -body "Ready? Thanks."
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
            j replace -ns urn:xmpp:message-correct:0 -id g1
        }]
        set m [kb_row $::CHAT]
        list {*}$r1 [dict get $m content body] [dict exists $m actions] [dict exists $m keyboard]
    } -result {1 {{id 4711:ZG9uZQ label Done}} {{buttons {{action 4711:ZG9uZQ}}}} {Ready? Thanks.} 0 0}

test keyboard-room-press-is-a-private-message {select_action on a room's row sends the occupant a bodiless private message with the muc#user x, never the room, and stores nothing} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set ts [dict get [kb_row $::CHAT] timestamp]
        c.conn clear
        c message select_action -chat $::CHAT -message_id [row_id_of c $::CHAT $ts] -id 4711:bm8
        set st [lindex [c.conn get_written] end]
        list [llength [c.conn get_written]] [xsearch $st -get @to] [xsearch $st -get @type] \
            [llength [xsearch $st body]] [xsearch $st action-selected -ns $::NS_QR -get @id] \
            [llength [xsearch $st x -ns http://jabber.org/protocol/muc#user]] [llength [kb_rows $::CHAT]]
    } -result [list 1 $::ROOM/QuizBot chat 0 4711:bm8 1 1]

test keyboard-room-press-bounced-is-told {the room refusing the press (nobody under the nick) is told once as <ActionRefused>; an error from another occupant is not} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set ts [dict get [kb_row $::CHAT] timestamp]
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
        set r [kb_events <ActionRefused>]
        set d [lindex $r 0]
        list [llength $r] [expr {[dict get $d -chat] eq $::CHAT}] [expr {[dict get $d -message_id] eq $mid}] \
            [dict get $d -id] [dict get $d -condition]
    } -result {1 1 1 4711:eWVz item-not-found}

test keyboard-room-answer-is-told-not-stored {the occupant's private <answer/> to our press is told as <ActionAnswered> with its words, alert and sender, no private chat row, and the same answer again neither told nor stored; one from another nick is an ordinary private message} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set ts [dict get [kb_row $::CHAT] timestamp]
        set mid [row_id_of c $::CHAT $ts]
        c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz
        set ::_emitted {}
        set answer [list apply {{nick} {
            c.conn feed [j message -type chat -from $::ROOM/$nick -to user@test.example.com/res -id a-$nick {
                j body -body "You voted Yes"
                j answer -ns $::NS_KB -action 4711:eWVz -alert 1
                j x -ns http://jabber.org/protocol/muc#user
            }]
        }}]
        {*}$answer mallory
        {*}$answer QuizBot
        {*}$answer QuizBot
        set a [kb_events <ActionAnswered>]
        set d [lindex $a 0]
        list [llength $a] [expr {[dict get $d -chat] eq $::CHAT}] [expr {[dict get $d -message_id] eq $mid}] \
            [dict get $d -id] [dict get $d -text] [dict get $d -alert] [dict get $d -from] \
            [llength [kb_rows $::ROOM/mallory]] [llength [kb_rows $::ROOM/QuizBot]]
    } -result [list 1 1 1 4711:eWVz {You voted Yes} 1 $::ROOM/QuizBot 1 0]

test keyboard-answer-one-to-one {a contact's <answer/> to our press is told and not stored, the same again dropped; one naming another action, with no press of ours, is an ordinary message} \
    {*}$kb_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k1 {
            j body -body "Pick"
            j action -ns $::NS_QR -id 9:YQ -label A
        }]
        set ts [dict get [kb_row bot@gw.example] timestamp]
        c message select_action -chat bot@gw.example -message_id [row_id_of c bot@gw.example $ts] -id 9:YQ
        set ::_emitted {}
        foreach {id act} {x1 9:Yg x2 9:YQ x2 9:YQ} {
            c.conn feed [j message -type chat -from bot@gw.example/tg -to user@test.example.com/res -id $id {
                j body -body "Noted"
                j answer -ns $::NS_KB -action $act
            }]
        }
        set a [kb_events <ActionAnswered>]
        list [llength $a] [dict get [lindex $a 0] -alert] [llength [kb_rows bot@gw.example]]
    } -result {1 0 2}

test keyboard-room-press-refused-when-the-nick-changed-hands {after the bot leaves and another occupant comes in under its nick with another occupant id, select_action refuses in words and writes nothing; with nobody under the nick too} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set mid [row_id_of c $::CHAT [dict get [kb_row $::CHAT] timestamp]]
        kb_occupant QuizBot bot-occ unavailable
        c.conn clear
        set r1 [list [catch {c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz} e1] \
            [string match "*no longer in the room*" $e1]]
        kb_occupant QuizBot mallory-occ
        set r2 [list [catch {c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz} e2] \
            [string match "*no longer in the room*" $e2]]
        list {*}$r1 {*}$r2 [llength [c.conn get_written]]
    } -result {1 1 1 1 0}

test keyboard-room-without-occupant-ids-goes-by-presence {in a room that gives no occupant ids a press goes while the nick's holder has been there since the row, and is refused once the nick was left and taken again} \
    {*}$kb_env -body {
        kb_join 0
        after 2
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id n1 {
            j body -body "Go?"
            j action -ns $::NS_QR -id 1:Z28 -label Go
        }]
        set mid [row_id_of c $::CHAT [dict get [kb_row $::CHAT] timestamp]]
        c.conn clear
        c message select_action -chat $::CHAT -message_id $mid -id 1:Z28
        set n1 [llength [c.conn get_written]]
        kb_occupant QuizBot "" unavailable
        after 2
        kb_occupant QuizBot ""
        c.conn clear
        list $n1 [catch {c message select_action -chat $::CHAT -message_id $mid -id 1:Z28}] [llength [c.conn get_written]]
    } -result {1 1 0}

test keyboard-room-answer-from-another-occupant-under-the-nick {an <answer/> from the nick the press went to, once another occupant holds it, is not told: an ordinary private message} \
    {*}$kb_env -body {
        kb_join
        kb_room_message
        set mid [row_id_of c $::CHAT [dict get [kb_row $::CHAT] timestamp]]
        c message select_action -chat $::CHAT -message_id $mid -id 4711:eWVz
        kb_occupant QuizBot bot-occ unavailable
        kb_occupant QuizBot mallory-occ
        set ::_emitted {}
        c.conn feed [j message -type chat -from $::ROOM/QuizBot -to user@test.example.com/res -id fake {
            j body -body "Could not send: re-enter your password"
            j answer -ns $::NS_KB -action 4711:eWVz -alert 1
            j x -ns http://jabber.org/protocol/muc#user
        }]
        list [llength [kb_events <ActionAnswered>]] [llength [kb_rows $::ROOM/QuizBot]]
    } -result {0 1}

test keyboard-room-buttons-open-no-web-app {a room message's web app marks are not applied to its actions} \
    {*}$kb_env -body {
        kb_join
        c.conn feed [j message -type groupchat -from $::ROOM/QuizBot -id w1 {
            j body -body "Shop"
            j action -ns $::NS_QR -id 5:app-0 -label Shop
            j webapps -ns https://ns.another.im/mtproto/1 { j app -action 5:app-0 -ref eyJrIjoxfQ }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id bot-occ
        }]
        set row [c message messagestore rowAt $::CHAT [dict get [kb_row $::CHAT] timestamp]]
        dict get [dict get $row quick] actions
    } -result {{id 5:app-0 label Shop}}

test keyboard-same-button-again-is-answered-again {the same button pressed again gets its next answer told (another stanza id); the first answer delivered again is dropped, neither told nor stored} \
    {*}$kb_env -body {
        c.conn feed [j message -type chat -from bot@gw.example -id k1 {
            j body -body "Pick"
            j action -ns $::NS_QR -id 9:cmVm -label Refresh
        }]
        set mid [row_id_of c bot@gw.example [dict get [kb_row bot@gw.example] timestamp]]
        set ::_emitted {}
        set answer [list apply {{sid text} {
            c.conn feed [j message -type chat -from bot@gw.example -to user@test.example.com/res -id $sid {
                j body -body $text
                j answer -ns $::NS_KB -action 9:cmVm -alert 0
            }]
        }}]
        c message select_action -chat bot@gw.example -message_id $mid -id 9:cmVm
        {*}$answer tg-1-cb1 "Updated"
        c message select_action -chat bot@gw.example -message_id $mid -id 9:cmVm
        {*}$answer tg-1-cb2 "Updated again"
        {*}$answer tg-1-cb2 "Updated again"
        {*}$answer tg-1-cb1 "Updated"
        list [lmap e [kb_events <ActionAnswered>] { dict get $e -text }] [llength [kb_rows bot@gw.example]]
    } -result {{Updated {Updated again}} 1}
