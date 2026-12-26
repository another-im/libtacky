# Tests for XEP-0439 Quick Responses (urn:xmpp:tmp:quick-response,
# quickresponses.tcl ParseQuick, message.tcl select_action, QuickOnlyEdit; revisions.tcl
# applyQuickAt): the actions and responses a received message offers, their
# fallback lines left out of the body, kept across a reload, replaced by the
# sender's corrections, and an action pressed as a body-less message; since
# 1.3.0 the sending side (QuickFromArgs, QuickWire, QuickRoute, edit;
# messagestore ownActionRow): send -responses/-actions with their fallback
# lines, in the clear and inside the OMEMO 2 envelope, a retry, an edit's
# keep/replace/take-away, the refusals, and a peer's press told as
# <ActionSelected>, with a two-client round trip.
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

test quickresponse-room-keeps-actions-not-responses {since 1.4.0 a room's chat keeps an occupant's actions, its fallback lines gone, and never its responses} \
    {*}$qr_common -body {
        set row [$::_client message ParseMessage [j message -type groupchat \
                -from room@muc.example/bot -id g1 {
            j body -body "Pick: \[Yes\]"
            j action -ns $::NS_QR -id y -label Yes
            j response -ns $::NS_QR -value Menu
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 6 -end 11 }
        }] -chat_jid room@muc.example?join -timestamp 1 -server_id "" -own_id "" -origin_id ""]
        list [dict get $row body] [dict get $row quick]
    } -result {Pick: {actions {{id y label Yes}} responses {}}}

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

proc qr_refused {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<ActionRefused>"} continue
        set d [lrange $e 2 end]
        list [dict get $d -chat] [dict get $d -id] [dict get $d -message_id] [dict get $d -condition] [dict get $d -text]
    }
}

test quickresponse-select-action-bounced-is-told {the chat bouncing a press of ours is told once as <ActionRefused> with the message's id, the action, the condition and the words; the same bounce from another JID, or again, is not, and no row fails} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        set mid [row_id $acc bot@gw.example $ts]
        $::_client conn clear
        tacky message select_action -acc $acc -chat bot@gw.example -message_id $mid -id 55:Tm8
        set wid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        set ::_emitted {}
        set bounce [list apply {{from wid} {
            $::_client conn feed [j message -type error -from $from -to user@test.example.com/res -id $wid {
                j error -type cancel {
                    j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "The message is gone."
                }
            }]
        }}]
        {*}$bounce mallory@evil.example $wid
        {*}$bounce bot@gw.example $wid
        {*}$bounce bot@gw.example $wid
        list [expr {[qr_refused] eq [list [list bot@gw.example 55:Tm8 $mid item-not-found "The message is gone."]]}] \
            [dict getdef [qr_row] fail_reason ""] [llength [qr_rows]]
    } -result {1 {} 1}

test quickresponse-correction-brings-a-file-to-a-notice {a sender's correction carrying a file (XEP-0447, OOB) onto its notice that held none makes the row that file, the stand-in body gone and the action with it; one onto a row with a file of its own leaves the file} \
    {*}$qr_common -body {
        $::_client conn feed [j message -type chat -from bot@gw.example -id tg-1-7 {
            j body -body "\[Photo, 3 KB: could not be bridged\]"
            j action -ns $::NS_QR -id 7:media-photo -label Retry
        }]
        set url https://up.example/p.jpg
        set fix [list apply {{id url} {
            $::_client conn feed [j message -type chat -from bot@gw.example -id $id-fix {
                j body -body $url
                j x -ns jabber:x:oob { j url -body $url }
                j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
                    j file -ns urn:xmpp:file:metadata:0 { j media-type -body image/jpeg; j name -body p.jpg; j size -body 3500 }
                    j sources { j url-data -ns http://jabber.org/protocol/url-data -target $url }
                }
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
                j replace -ns urn:xmpp:message-correct:0 -id $id
            }]
        }}]
        {*}$fix tg-1-7 $url
        set m [qr_row]
        set a [lindex [dict get $m content attachments] 0]
        set r1 [list [llength [qr_rows]] [dict get $m content type] [dict getdef [dict get $m content] caption ""] [dict get $a url] [dict exists $m actions]]
        {*}$fix tg-1-7 https://up.example/other.jpg
        set a [lindex [dict get [qr_row] content attachments] 0]
        list {*}$r1 [dict get $a url]
    } -result {1 media {} https://up.example/p.jpg 0 https://up.example/p.jpg}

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

test quickresponse-select-action-refusals {an id the message does not offer, a message not stored and a room's chat with no such message are refused, nothing sent} \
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

# --- sending them (message send -responses / -actions, since 1.3.0) ----------

# The last stanza written.
proc qr_written {} { lindex [$::_client conn get_written] end }
# Our own newest row in $chat.
proc qr_own {{chat bot@gw.example}} {
    lindex [dict get [$::_client message messagestore get latest $chat] messages] end
}
# A method of $type stood in for by $body for the script $script.
proc qr_stub {type method params body script} {
    mock_rename ::$type $method $method.real
    mock_proc ::$type $method $params $body
    try {
        uplevel 1 $script
    } finally {
        mock_rename ::$type $method {}
        mock_rename ::$type $method.real $method
    }
}

test quickresponse-send-writes-the-elements-and-fallback-lines {a send with responses and actions writes them beside the body, their lines after a blank line with the XEP-0428 fallback naming exactly those lines; our row keeps them and the words alone} \
    {*}$qr_common -body {
        $::_client conn clear
        tacky message send -acc $acc -chat bot@gw.example -body "Deploy?" \
            -responses {Yes No} -actions {{id go-42 label Ship} {id stop-42}}
        set st [qr_written]
        set body [xsearch $st body -get body]
        set fb [lindex [xsearch $st fallback -ns urn:xmpp:fallback:0] 0]
        set start [xsearch $fb body -get @start]
        set end [xsearch $fb body -get @end]
        set m [qr_own]
        list $body [xsearch $fb -get @for] [string range $body $start [expr {$end - 1}]] \
            [xsearch $st response -ns $::NS_QR -gather @value] \
            [xsearch $st action -ns $::NS_QR -gather @id] [xsearch $st action -ns $::NS_QR -gather @label] \
            [dict get $m content body] [dict get $m actions] [dict get $m responses]
    } -result [list "Deploy?\n\n\[Yes\] \[No\]\n\[Ship\] \[stop-42\]" $NS_QR "\[Yes\] \[No\]\n\[Ship\] \[stop-42\]" \
        {Yes No} {go-42 stop-42} {Ship stop-42} Deploy? \
        {{id go-42 label Ship} {id stop-42 label stop-42}} {{value Yes label Yes} {value No label No}}]

test quickresponse-send-is-read-back-as-sent {a second client reading what we sent keeps the same actions and responses and the words without the button lines} \
    {*}$qr_common -body {
        $::_client conn clear
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" \
            -responses {A B} -actions {{id x1 label X}}
        set st [qr_written]
        dict set st attrs from user@test.example.com/res
        set row [$::_client message ParseMessage $st -chat_jid user@test.example.com \
            -timestamp 1 -server_id "" -own_id "" -origin_id ""]
        list [dict get $row body] [dict get $row quick]
    } -result {Pick {actions {{id x1 label X}} responses {{value A label A} {value B label B}}}}

test quickresponse-send-buttons-alone {a send with no words is its button lines alone, the fallback from 0} \
    {*}$qr_common -body {
        $::_client conn clear
        tacky message send -acc $acc -chat bot@gw.example -body "" -actions {{id go label Go}}
        set st [qr_written]
        list [xsearch $st body -get body] [xsearch $st fallback -ns urn:xmpp:fallback:0 body -get @start] \
            [xsearch $st fallback -ns urn:xmpp:fallback:0 body -get @end] [dict get [qr_own] content body]
    } -result {{[Go]} 0 4 {}}

test quickresponse-send-a-reply-counts-the-quote {a reply's quote is part of the body the fallback offsets count in} \
    {*}$qr_common -body {
        qr_feed_keyboard
        set ts [dict get [qr_row] timestamp]
        $::_client conn clear
        tacky message send -acc $acc -chat bot@gw.example -body "ok" \
            -reply_to_id [row_id $acc bot@gw.example $ts] -responses {Fine}
        set st [qr_written]
        set body [xsearch $st body -get body]
        set fb [lindex [lmap f [xsearch $st fallback -ns urn:xmpp:fallback:0] {
            if {[xsearch $f -get @for] ne $::NS_QR} continue; set f }] 0]
        string range $body [xsearch $fb body -get @start] [expr {[xsearch $fb body -get @end] - 1}]
    } -result {[Fine]}

test quickresponse-send-refuses-bad-sets {too many, too long, a control character, a duplicate value, id or label, and a malformed action are refused in words, nothing stored or written} \
    {*}$qr_common -body {
        $::_client conn clear
        set many [lmap i [lrepeat 65 x] { incr n }]
        set errs {}
        foreach a [list [list -responses $many] [list -responses [list [string repeat a 65]]] \
                [list -responses [list "a‮b"]] [list -responses {Yes Yes}] \
                [list -actions {{id a label L} {id a label M}}] \
                [list -actions {{id a label L} {id b label L}}] \
                [list -actions {{label NoId}}] [list -actions [list [list id x label [string repeat y 65]]]]] {
            lappend errs [catch {tacky message send -acc $acc -chat bot@gw.example -body hi {*}$a}]
        }
        list $errs [llength [$::_client conn get_written]] [llength [qr_rows]]
    } -result {{1 1 1 1 1 1 1 1} 0 0}

test quickresponse-send-label-is-cleaned {an action's label is cleaned of line breaks and runs of spaces as a reader cleans it; a response is its value as given} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body hi \
            -actions [list [list id a label "  two\n lines "]]
        list [xsearch [qr_written] action -ns $::NS_QR -get @label] [dict get [qr_own] actions]
    } -result {{two lines} {{id a label {two lines}}}}

test quickresponse-send-refused-in-a-room {a room's chat is refused, nothing written: no reader of ours keeps a room's buttons} \
    {*}$qr_common -body {
        $::_client conn clear
        list [catch {tacky message send -acc $acc -chat room@muc.example?join -body hi -responses {Yes}} err] \
            [string match "*in a room*" $err] [llength [$::_client conn get_written]]
    } -result {1 1 0}

test quickresponse-send-refused-in-secret-chats {an OTR and an MTProto secret chat refuse them in words with their REFUSED codes, before their module stores a row} \
    {*}$qr_common -body {
        set out {}
        foreach kind {otr mtproto} {
            set ::_qr_kind $kind
            qr_stub tacky_message_writers private {chatJid} { return $::_qr_kind } {
                lappend out [catch {tacky message send -acc $acc -chat bob@x.example/s -body hi \
                    -actions {{id a label A}}} err opts] [lrange [dict get $opts -errorcode] 0 2]
                lappend out [catch {tacky message edit -acc $acc -chat bob@x.example/s -id 1 -body hi \
                    -actions {{id a label A}}}]
            }
        }
        set out
    } -result {1 {OTR REFUSED secret} 1 1 {MTPROTO REFUSED quick} 1}

test quickresponse-send-matrix-gets-the-fallback-lines {an encrypted Matrix chat is handed the body with the button lines and no buttons} \
    {*}$qr_common -body {
        set ::_qr_mx {}
        qr_stub tacky_message_writers of {chatJid} { return matrix } {
            qr_stub tacky_matrix Send {args} { set ::_qr_mx $args; return 7 } {
                tacky message send -acc $acc -chat "!r@matrix.example" -body "Go?" \
                    -responses {Yes No}
            }
        }
        list [dict get $::_qr_mx -body] [dict exists $::_qr_mx -responses] [dict exists $::_qr_mx -actions]
    } -result [list "Go?\n\n\[Yes\] \[No\]" 0 0]

test quickresponse-retry-sends-them-again {a failed send retried carries the buttons and their lines again} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -actions {{id p label P}}
        set m [qr_own]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET server_status='failed' WHERE chat_jid='bot@gw.example'
        }
        $::_client conn clear
        tacky message retry -acc $acc -chat bot@gw.example -id [dict get $m id]
        set st [qr_written]
        list [xsearch $st body -get body] [xsearch $st action -ns $::NS_QR -get @id] \
            [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for]
    } -result [list "Pick\n\n\[P\]" p $NS_QR]

# Under OMEMO, the ratchet stood in for: profile $p (v2 or legacy).
proc qr_under_omemo {p script} {
    set ::_enc_seen {}
    set ::_enc_plain ""
    set ::_enc_profile $p
    qr_stub tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
        set ::_enc_seen $extra
        set ::_enc_plain $plaintext
        return [list [j encrypted -ns [::xmpp::client::omemo::ns $::_enc_profile] { j payload -body ZmFrZQ== }]]
    } {
        $::_client omemo set_enabled -jid bot@gw.example -value 1
        uplevel 1 $script
    }
}

test quickresponse-send-under-omemo-2-inside-the-envelope {an encrypted send hands the buttons and their fallback to the envelope, the lines in the encrypted body, and writes none of them beside the ciphertext} \
    -constraints omemoBuilt {*}$qr_common -body {
        qr_under_omemo v2 {
            $::_client conn clear
            tacky message send -acc $acc -chat bot@gw.example -body "Pick" \
                -responses {Yes} -actions {{id a1 label A}}
        }
        set st [qr_written]
        list [lmap n $::_enc_seen { if {[dict get $n ns] ne $::NS_QR && [dict get $n tag] ne "fallback"} continue
                  dict get $n tag }] \
            $::_enc_plain [llength [xsearch $st * -ns $::NS_QR]] \
            [llength [xsearch $st fallback -ns urn:xmpp:fallback:0]] [dict get [qr_own] actions]
    } -result [list {response action fallback} "Pick\n\n\[Yes\]\n\[A\]" 0 0 {{id a1 label A}}]

test quickresponse-edit-keeps-them-when-not-given {an edit of the words without -actions sends the buttons again and the row keeps them, marked edited} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -actions {{id a label A}}
        set m [qr_own]
        $::_client conn clear
        tacky message edit -acc $acc -chat bot@gw.example -id [dict get $m id] -body "Pick one"
        set st [qr_written]
        set m [qr_own]
        list [xsearch $st body -get body] [xsearch $st action -ns $::NS_QR -get @id] \
            [dict get $m content body] [dict get $m actions] [dict get $m edited]
    } -result [list "Pick one\n\n\[A\]" a {Pick one} {{id a label A}} 1]

test quickresponse-edit-replaces-and-takes-away {an edit with new actions replaces them, keeping the responses not named; one with empty lists takes them all away and its correction carries none} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -responses {Y} -actions {{id a label A}}
        set id [dict get [qr_own] id]
        tacky message edit -acc $acc -chat bot@gw.example -id $id -body "Pick2" -actions {{id b label B}}
        set m [qr_own]
        set out [list [dict get $m actions] [dict get $m responses]]
        $::_client conn clear
        tacky message edit -acc $acc -chat bot@gw.example -id $id -body "Done" -actions {} -responses {}
        set st [qr_written]
        set m [qr_own]
        lappend out [xsearch $st body -get body] [llength [xsearch $st * -ns $::NS_QR]] \
            [dict exists $m actions] [dict exists $m responses]
    } -result {{{id b label B}} {{value Y label Y}} Done 0 0 0}

test quickresponse-edit-of-the-buttons-alone-is-no-revision {an edit changing only the buttons keeps no revision and leaves the row unedited, as its reader does} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -actions {{id a label A}}
        set id [dict get [qr_own] id]
        $::_client conn clear
        tacky message edit -acc $acc -chat bot@gw.example -id $id -body "Pick" -actions {{id b label B}}
        set st [qr_written]
        set m [qr_own]
        list [expr {[xsearch $st replace -ns urn:xmpp:message-correct:0 -get @id] ne ""}] \
            [xsearch $st action -ns $::NS_QR -get @id] [dict get $m actions] [dict get $m edited] \
            [dict getdef $m has_history 0]
    } -result {1 b {{id b label B}} 0 0}

# --- a press of ours told (message <ActionSelected>, since 1.3.0) -------------

proc qr_selected {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<ActionSelected>"} continue
        set d [lrange $e 2 end]
        list [dict get $d -chat] [dict get $d -id] [dict get $d -message_id] [dict get $d -from]
    }
}
proc qr_press {from id} {
    $::_client conn feed [j message -type chat -from $from -to user@test.example.com/res -id p[incr ::_qr_p] {
        j action-selected -ns $::NS_QR -id $id
    }]
}

test quickresponse-action-selected-from-the-peer {the chat's peer pressing an action of a message of ours is told once with the message's id; the same press again is not told twice, another action is; nothing is stored} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -actions {{id y label Yes} {id n label No}}
        set mid [dict get [qr_own] id]
        set ::_emitted {}
        qr_press bot@gw.example/kb y
        qr_press bot@gw.example/kb y
        qr_press bot@gw.example/kb n
        list [expr {[qr_selected] eq [list [list bot@gw.example y $mid bot@gw.example/kb] \
                [list bot@gw.example n $mid bot@gw.example/kb]]}] [llength [qr_rows]]
    } -result {1 1}

test quickresponse-action-selected-names-the-newest-offering-it {an id two messages of ours offer names the newer} \
    {*}$qr_common -body {
        tacky message send -acc $acc -chat bot@gw.example -body "One" -actions {{id ok label OK}}
        tacky message send -acc $acc -chat bot@gw.example -body "Two" -actions {{id ok label OK}}
        set mid [dict get [qr_own] id]
        set ::_emitted {}
        qr_press bot@gw.example ok
        expr {[lindex [qr_selected] 0 2] eq $mid}
    } -result 1

test quickresponse-action-selected-spoofed-or-unknown-is-ignored {a press from anyone but the chat's peer (another JID, our own bare JID), of an id no message of ours offers, of a received message's action, or with a body beside it is not told} \
    {*}$qr_common -body {
        qr_feed_keyboard
        tacky message send -acc $acc -chat bot@gw.example -body "Pick" -actions {{id y label Yes}}
        set ::_emitted {}
        qr_press mallory@evil.example/x y
        qr_press user@test.example.com/other y
        qr_press bot@gw.example nope
        qr_press bot@gw.example 55:WWVz
        $::_client conn feed [j message -type chat -from bot@gw.example -id pb {
            j body -body y
            j action-selected -ns $::NS_QR -id y
        }]
        llength [qr_selected]
    } -result 0

test quickresponse-two-clients-press-and-tell {A sends actions, B's row has them as A's message offers them, B presses one, A is told which of its messages and by whom} \
    {*}$qr_common -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        $::_client conn clear
        tacky message send -acc $acc -chat bob@test.example.com -body "Lunch?" \
            -actions {{id l-1 label Pizza} {id l-2 label Soup}}
        set mid [dict get [qr_own bob@test.example.com] id]
        set st [qr_written]
        tacky account add -acc bob@test.example.com
        set b [tacky client bob@test.example.com]
        $b configure -enabled 1
        $b omemo set_enabled -jid user@test.example.com -value 0
        $b conn configure -bound-jid bob@test.example.com/phone
        $b conn fire_ready 0
        dict set st attrs from user@test.example.com/res
        dict set st attrs to bob@test.example.com/phone
        $b conn feed $st
        set brow [lindex [dict get [$b message messagestore get latest user@test.example.com] messages] end]
        set out [list [dict get $brow content body] [dict get $brow actions]]
        $b conn clear
        tacky message select_action -acc bob@test.example.com -chat user@test.example.com \
            -message_id [dict get $brow id] -id l-2
        set press [lindex [$b conn get_written] end]
        dict set press attrs from bob@test.example.com/phone
        dict set press attrs to user@test.example.com/res
        set ::_emitted {}
        $::_client conn feed $press
        lappend out [expr {[qr_selected] eq [list [list bob@test.example.com l-2 $mid bob@test.example.com/phone]]}]
    } -result {Lunch? {{id l-1 label Pizza} {id l-2 label Soup}} 1}

