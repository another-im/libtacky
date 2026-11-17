# Tests for XEP-0439 Quick Responses (urn:xmpp:tmp:quick-response,
# message.tcl ParseQuick, select_action, QuickOnlyEdit; messagestore.tcl
# applyQuickAt): the actions and responses a received message offers, their
# fallback lines left out of the body, kept across a reload, replaced by the
# sender's corrections, and an action pressed as a body-less message.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_QR urn:xmpp:tmp:quick-response

set qr_common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client omemo set_enabled -jid bot@gw.example -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
}]

proc qr_rows {} {
    dict get [$::_client message messagestore get latest bot@gw.example] messages
}
proc qr_row {} { lindex [qr_rows] end }
# The stored row as the table holds it.
proc msg_quick_raw {} {
    $::_client message messagestore rowAt bot@gw.example [dict get [qr_row] timestamp]
}
proc msg_emitted_quick {module event} {
    lmap e $::_emitted { if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue; set e }
}

# The gateway's inline keyboard (the wire contract of tackygram 0.3.8).
proc qr_feed_keyboard {{id k1}} {
    $::_client conn feed [j message -type chat -from bot@gw.example -id $id {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j body -body "Pick one:\n\n\[Yes\] \[No\]\nDocs: https://example.org/docs"
        j action -ns $::NS_QR -id 55:WWVz -label Yes
        j action -ns $::NS_QR -id 55:Tm8 -label No
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 11 -end 22 }
    }]
}

test quickresponse-actions-on-the-row-fallback-lines-gone {a message's actions are on its row in order, and the button lines its fallback marks are not in the body} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set m [qr_row]
        list [dict get $m content body] [dict get $m actions] [dict exists $m responses]
    } -result [list "Pick one:\n\nDocs: https://example.org/docs" \
        {{id 55:WWVz label Yes} {id 55:Tm8 label No}} 0]

test quickresponse-responses-on-the-row {a reply keyboard's responses are on the row, a label defaulting to the value, the trailing blank line gone with the buttons} \
    {*}$qr_common -body {
        $::_client conn feed [j message -type chat -from bot@gw.example -id r1 {
            j body -body "Which size?\n\n\[Small\] \[Large\]"
            j response -ns $::NS_QR -value Small
            j response -ns $::NS_QR -value Large -label "Large one"
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 13 -end 28 }
        }]
        set m [qr_row]
        list [dict get $m content body] [dict get $m responses] [dict exists $m actions]
    } -result {{Which size?} {{value Small label Small} {value Large label {Large one}}} 0}

test quickresponse-buttons-alone-are-a-message {a message whose body is only its buttons' lines is a row with an empty body and its actions} \
    {*}$qr_common -body {
        $::_client conn feed [j message -type chat -from bot@gw.example -id b1 {
            j body -body "\[Go\]"
            j action -ns $::NS_QR -id go -label Go
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 0 -end 4 }
        }]
        set m [qr_row]
        list [llength [qr_rows]] [dict get $m content body] [dict get $m actions]
    } -result {1 {} {{id go label Go}}}

test quickresponse-bad-entries-left-out {an action with no id or one with a bidi override, a response with no value, and unknown elements of the namespace are left out; a label is cleaned} \
    {*}$qr_common -body {
        $::_client conn feed [j message -type chat -from bot@gw.example -id x1 {
            j body -body "menu"
            j action -ns $::NS_QR -label Nothing
            j action -ns $::NS_QR -id "a\u202eb" -label Bad
            j action -ns $::NS_QR -id ok -label "  two\n  lines "
            j response -ns $::NS_QR -label Empty
            j row-break -ns $::NS_QR
        }]
        set m [qr_row]
        list [dict get $m content body] [dict get $m actions] [dict exists $m responses]
    } -result {menu {{id ok label {two lines}}} 0}

test quickresponse-not-in-a-room {a room's chat keeps no actions, and its fallback lines stay in the body} \
    {*}$qr_common -body {
        set row [$::_client message ParseMessage [j message -type groupchat \
                -from room@muc.example/bot -id g1 {
            j body -body "Pick: \[Yes\]"
            j action -ns $::NS_QR -id y -label Yes
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 6 -end 11 }
        }] -chat_jid room@muc.example?join -timestamp 1 -server_id "" -own_id "" -origin_id ""]
        list [dict get $row body] [dict get $row quick]
    } -result {{Pick: [Yes]} {}}

test quickresponse-kept-across-a-reload {the actions are read back from the store as they came} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set raw [dict get [msg_quick_raw] quick]
        list [dict get $raw actions] [lindex [dict get [qr_row] actions] 0]
    } -result {{{id 55:WWVz label Yes} {id 55:Tm8 label No}} {id 55:WWVz label Yes}}

test quickresponse-correction-replaces-keyboard-without-a-revision {a correction changing only the keyboard replaces the actions, keeps no revision and leaves the row unedited} \
    {*}$qr_common -body {
        qr_feed_keyboard
        $::_client conn feed [j message -type chat -from bot@gw.example -id k2 {
            j replace -ns urn:xmpp:message-correct:0 -id k1
            j body -body "Pick one:\n\n\[Maybe\]\nDocs: https://example.org/docs"
            j action -ns $::NS_QR -id 55:TWF5 -label Maybe
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 11 -end 19 }
        }]
        set m [qr_row]
        list [llength [qr_rows]] [dict get $m content body] [dict get $m actions] \
            [dict get $m edited] [dict getdef $m has_history 0] \
            [llength [msg_emitted_quick message <Edited>]]
    } -result [list 1 "Pick one:\n\nDocs: https://example.org/docs" {{id 55:TWF5 label Maybe}} 0 0 1]

test quickresponse-correction-without-buttons-takes-them-away {a correction of the words with no actions takes the buttons away and is an edit like any other} \
    {*}$qr_common -body {
        qr_feed_keyboard
        $::_client conn feed [j message -type chat -from bot@gw.example -id k2 {
            j replace -ns urn:xmpp:message-correct:0 -id k1
            j body -body "You chose Yes."
        }]
        set m [qr_row]
        list [dict get $m content body] [dict exists $m actions] [dict get $m edited]
    } -result {{You chose Yes.} 0 1}

test quickresponse-correction-changing-words-and-keyboard {a correction changing the words and the keyboard is an edit carrying the new actions} \
    {*}$qr_common -body {
        qr_feed_keyboard
        $::_client conn feed [j message -type chat -from bot@gw.example -id k2 {
            j replace -ns urn:xmpp:message-correct:0 -id k1
            j body -body "Page 2:\n\n\[Back\]"
            j action -ns $::NS_QR -id back -label Back
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 9 -end 15 }
        }]
        set m [qr_row]
        list [dict get $m content body] [dict get $m actions] [dict get $m edited]
    } -result {{Page 2:} {{id back label Back}} 1}

test quickresponse-older-keyboard-correction-loses {a keyboard correction older than the one applied (an archive walked backwards) changes nothing} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        set ms $::_client
        $ms message messagestore applyQuickAt bot@gw.example $ts \
            {actions {{id new label New}} responses {}} 2000
        list [$ms message messagestore applyQuickAt bot@gw.example $ts \
                {actions {{id old label Old}} responses {}} 1000] \
            [dict get [qr_row] actions]
    } -result {{} {{id new label New}}}

test quickresponse-select-action-sends-a-bodyless-message {select_action sends the chat a message with <action-selected/> and no body, in the clear, and stores nothing} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        $::_client conn clear
        tacky message select_action -acc $acc -chat bot@gw.example -message_id [row_id $acc bot@gw.example $ts] -id 55:Tm8
        set st [lindex [$::_client conn get_written] end]
        list [llength [$::_client conn get_written]] [xsearch $st -get @to] [xsearch $st -get @type] \
            [llength [xsearch $st body]] [llength [xsearch $st encrypted]] \
            [xsearch $st action-selected -ns $::NS_QR -get @id] [llength [qr_rows]]
    } -result {1 bot@gw.example chat 0 0 55:Tm8 1}

test quickresponse-select-action-under-omemo-stays-clear {with OMEMO on for the chat an action a cleartext message offered still goes in the clear} \
    {*}$qr_common -body {
        qr_feed_keyboard
        $::_client omemo set_enabled -jid bot@gw.example -value 1
        set ts [dict get [qr_row] timestamp]
        $::_client conn clear
        tacky message select_action -acc $acc -chat bot@gw.example -message_id [row_id $acc bot@gw.example $ts] -id 55:WWVz
        set st [lindex [$::_client conn get_written] end]
        list [llength [xsearch $st encrypted]] [xsearch $st action-selected -ns $::NS_QR -get @id]
    } -result {0 55:WWVz}

test quickresponse-select-action-of-an-encrypted-message-is-refused {an action an encrypted message offered is refused, nothing written: its id would go in the clear (AUDIT final L9)} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET encryption='omemo' WHERE chat_jid='bot@gw.example' AND timestamp=$ts
        }
        $::_client conn clear
        list [catch {tacky message select_action -acc $acc -chat bot@gw.example -message_id [row_id $acc bot@gw.example $ts] -id 55:Tm8} err] \
            [string match *encrypted* $err] [llength [$::_client conn get_written]]
    } -result {1 1 0}

test quickresponse-select-action-refusals {an id the message does not offer, a message not stored and a room's chat are refused, nothing sent} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        $::_client conn clear
        list [catch {tacky message select_action -acc $acc -chat bot@gw.example -message_id [row_id $acc bot@gw.example $ts] -id nope}] \
            [catch {tacky message select_action -acc $acc -chat bot@gw.example -message_id [row_id $acc bot@gw.example 7] -id 55:Tm8}] \
            [catch {tacky message select_action -acc $acc -chat room@muc.example?join -message_id [row_id $acc room@muc.example?join $ts] -id 55:Tm8}] \
            [llength [$::_client conn get_written]]
    } -result {1 1 1 0}

test quickresponse-feature-advertised {urn:xmpp:tmp:quick-response is among our disco features} \
    {*}$qr_common -body {
        expr {"urn:xmpp:tmp:quick-response" in [xsearch [$::_client disco query] feature -gather @var]}
    } -result 1
