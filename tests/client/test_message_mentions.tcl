# XEP-0372 mentions: sending them with a message, reading them off one, and
# whether a room message names us (MentionsMe).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc mn_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

proc mn_join {room nick} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

test mentions-send-puts-references-on-the-wire-and-the-row \
    {message send -mentions sends a <reference type='mention'/> per mention and keeps them on the row} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi Bob and Carol" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com] \
                            [dict create begin 11 end 16 uri xmpp:carol@example.com]]
        set st [lindex [$::_client conn get_written] end]
        set refs [lmap r [xsearch $st reference -ns urn:xmpp:reference:0] {
            list [xsearch $r -get @type] [xsearch $r -get @begin] [xsearch $r -get @end] [xsearch $r -get @uri]
        }]
        set row [lindex [mn_latest alice@example.com] 0]
        list $refs [lmap m [dict get $row mentions] { dict get $m uri }]
    } -result {{{mention 3 6 xmpp:bob@example.com} {mention 11 16 xmpp:carol@example.com}} {xmpp:bob@example.com xmpp:carol@example.com}}

test mentions-send-refuses-a-range-outside-the-body \
    {a mention that is not a range of the body, or names no xmpp: JID, is an error and nothing is stored or sent} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set errs {}
        foreach m [list [dict create begin 0 end 99 uri xmpp:bob@example.com] \
                        [dict create begin 3 end 3 uri xmpp:bob@example.com] \
                        [dict create begin 0 end 2 uri https://bob.example] \
                        [dict create begin 0 end 2]] {
            lappend errs [catch {tacky message send -acc $acc -chat alice@example.com -body "hi Bob" \
                -mentions [list $m]}]
        }
        list $errs [llength [mn_latest alice@example.com]] [llength [$::_client conn get_written]]
    } -result {{1 1 1 1} 0 0}

test mentions-send-with-a-reply-moves-past-the-quote \
    {a mention in a reply is sent past the quote the wire body starts with, and kept against the body as typed} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id q1 -from alice@example.com/phone { j body -body "ask Bob" }]
        set ts [dict get [lindex [mn_latest alice@example.com] 0] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body "ok Bob" -reply_to_ts $ts \
            -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com]]
        set st [lindex [$::_client conn get_written] end]
        set wire [xsearch $st body -get body]
        set r [lindex [xsearch $st reference -ns urn:xmpp:reference:0] 0]
        set b [xsearch $r -get @begin]
        set e [xsearch $r -get @end]
        set row [lindex [mn_latest alice@example.com] end]
        list [string range $wire $b [expr {$e - 1}]] [dict get [lindex [dict get $row mentions] 0] begin]
    } -result {Bob 3}

test mentions-received-are-kept-against-the-stripped-body \
    {a received mention after a reply's quote is moved onto the body kept; one inside the quote, or out of range, is dropped} \
    {*}$common -body {
        set body "> Bob said\nhi Carol"
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body $body
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 11 }
            j reference -ns urn:xmpp:reference:0 -type mention -begin 14 -end 19 -uri xmpp:carol@example.com
            j reference -ns urn:xmpp:reference:0 -type mention -begin 2 -end 5 -uri xmpp:bob@example.com
            j reference -ns urn:xmpp:reference:0 -type mention -begin 14 -end 99 -uri xmpp:dan@example.com
            j reference -ns urn:xmpp:reference:0 -type data -begin 14 -end 19 -uri xmpp:erin@example.com
            j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 2 -uri javascript:alert(1)
        }]
        set row [lindex [mn_latest alice@example.com] 0]
        set m [lindex [dict get $row mentions] 0]
        list [llength [dict get $row mentions]] [dict get $m uri] \
            [string range [dict get $row content body] [dict get $m begin] [expr {[dict get $m end] - 1}]]
    } -result {1 xmpp:carol@example.com Carol}

test mentions-a-reference-to-our-occupant-mentions-us \
    {a room message whose reference names our occupant counts as a mention even without our nick in the text} \
    {*}$common -body {
        mn_join room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hey you"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 7 -uri xmpp:room@muc.example.com/me
        }]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hey there"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 9 -uri xmpp:room@muc.example.com/bob
        }]
        lmap r [$::_client message messagestore rows room@muc.example.com?join] {
            if {[dict get $r kind] ne "message"} continue
            dict get $r mentions_me
        }
    } -result {1 0}

test mentions-a-reference-with-a-uri-query-still-mentions-us \
    {a reference to our occupant or our account whose xmpp: URI carries a ?query counts as a mention; another occupant's does not} \
    {*}$common -body {
        mn_join room@muc.example.com me
        foreach {uri text} {
            xmpp:room@muc.example.com/me?message "hey you, one"
            xmpp:user@test.example.com?message "hey you, two"
            xmpp:room@muc.example.com/bob?message "hey bob, three"
        } {
            $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
                j body -body $text
                j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 7 -uri $uri
            }]
        }
        lmap r [$::_client message messagestore rows room@muc.example.com?join] {
            if {[dict get $r kind] ne "message"} continue
            dict get $r mentions_me
        }
    } -result {1 1 0}

test mentions-nick-with-punctuation-at-its-ends-is-found \
    {a nick that starts or ends with punctuation is named as a whole word; inside a longer word it is not} \
    -body {
        list [nick_named_in {[bot]} {hi [bot], go}] \
             [nick_named_in {a.} "ask a. now"] \
             [nick_named_in {-x-} "-x-"] \
             [nick_named_in {bob} "Bob!"] \
             [nick_named_in {bob} "bobby"] \
             [nick_named_in {a.} "ba.c"] \
             [nick_named_in {[bot]} {x[bot]y}]
    } -result {1 1 1 1 0 0 0}

test mentions-reach-the-wire-as-numbers \
    {a row's mentions cross the JSON wire as objects with integer offsets} \
    -setup {package require tacky::core::wire} -body {
        ::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b \
            message [dict create timestamp 1 mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com]]]]
    } -result {{"jid":"a@b","message":{"timestamp":1,"mentions":[{"begin":3,"end":6,"uri":"xmpp:bob@example.com"}]}}}
