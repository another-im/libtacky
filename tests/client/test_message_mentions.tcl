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

test mentions-send-moves-past-the-characters-xml-cannot-carry \
    {a mention after a control character or a U+FFFE the body loses on the way out still marks the words it marked (XEP-0426 §2)} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set body "ctl\x01 nonchar\uFFFE @Bee end"
        set b [string first @Bee $body]
        tacky message send -acc $acc -chat alice@example.com -body $body \
            -mentions [list [dict create begin $b end [expr {$b + 4}] uri xmpp:bee@example.com]]
        set st [lindex [$::_client conn get_written] end]
        set wire [xsearch $st body -get body]
        set r [lindex [xsearch $st reference -ns urn:xmpp:reference:0] 0]
        set row [lindex [mn_latest alice@example.com] 0]
        set m [lindex [dict get $row mentions] 0]
        list $wire [string range $wire [xsearch $r -get @begin] [expr {[xsearch $r -get @end] - 1}]] \
             [string range [dict get $row content body] [dict get $m begin] [expr {[dict get $m end] - 1}]]
    } -result {{ctl nonchar @Bee end} @Bee @Bee}

test mentions-send-with-a-reply-moves-past-the-quote \
    {a mention in a reply is sent past the quote the wire body starts with, and kept against the body as typed} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id q1 -from alice@example.com/phone { j body -body "ask Bob" }]
        set ts [dict get [lindex [mn_latest alice@example.com] 0] timestamp]
        tacky message send -acc $acc -chat alice@example.com -body "ok Bob" -reply_ts $ts \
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
        list [nick_named_in {[bot]} {hi @[bot], go}] \
             [nick_named_in {a.} "ask a. now"] \
             [nick_named_in {-x-} "-x-: yes"] \
             [nick_named_in {bob} "Bob!"] \
             [nick_named_in {bob} "@bobby"] \
             [nick_named_in {a.} "ba.c"] \
             [nick_named_in {[bot]} {x[bot]y}]
    } -result {1 1 1 1 0 0 0}

# libtacky#55, the user's ruling of 2026-11-28: with muc_legacy_mentions on
# our nick counts as a whole word anywhere, caseless, but never inside a
# link or a code span.
test mentions-legacy-nick-anywhere-but-links-and-code \
    {"Privet, Max", "@max", "Max:" and a bare address name us; a link with the nick in it, `max`, a ``` block and "Maximum" do not} \
    -body {
        lmap body {
            "@max look" "  Max: look" "Privet, Max" "hey MAX!"
            "see https://example.com/max-bridge" "see https://social.example/@max"
            "www.example.com/max" "mail max@example.com" "Maximum: no" "Maxi"
            "xmpp:room@muc.example.com/max" "run `max --help`" "```\nmax\n```"
            "https://example.com/max-bridge, max" "`code` then max"
        } { nick_named_in Max $body }
    } -result {1 1 1 1 0 0 0 1 0 0 0 0 0 1 1}

# A spot where a longer present nick is written whole names that occupant:
# the longest nick at the spot wins.
test mentions-legacy-nick-is-the-longest-present-nick-at-its-spot \
    {"ann.bee", "Ann-Marie", "Ann Bee" with those occupants present name them, not ann; "ann, hi", "ann.bee" with no ann.bee present and "ann.bee and ann" still name ann} \
    -body {
        set others {ann ann.bee Ann-Marie {Ann Bee} carol}
        list [nick_named_in ann "@ann.bee can you look?" $others] \
             [nick_named_in ann "Ann-Marie ..." $others] \
             [nick_named_in ann "Ann Bee can you look?" $others] \
             [nick_named_in ann "ann, hi" $others] \
             [nick_named_in ann "@ann.bee can you look?" {ann carol}] \
             [nick_named_in ann "ann.bee and ann" $others] \
             [nick_named_in ann "ann.beetle" {ann ann.bee}]
    } -result {0 0 0 1 1 1 1}

# Unset (the default): our nick in the text is no mention at all, however
# it is written; what the sender marked still is.
test mentions-many-longer-nicks-cost-little {a body full of a longer nick, in a room with hundreds of those, is looked at once a spot (libtacky #157): nobody named, and in no time; our nick among them is still found} \
    -body {
        set others {}
        for {set i 0} {$i < 400} {incr i} { lappend others ann-x$i }
        set t0 [clock milliseconds]
        set out [list [nick_named_in ann [string repeat "ann-x399 " 200] $others] \
            [nick_named_in ann "[string repeat "ann-x399 " 200]ann" $others]]
        lappend out [expr {[clock milliseconds] - $t0 < 5000}]
    } -result {0 1 1}

test mentions-nick-in-text-is-none-by-default \
    {with muc_legacy_mentions unset, "@me", "me: look" and "privet, me" in a room are no mention, a reference to our occupant is} \
    {*}$common -body {
        mn_join room@muc.example.com me
        foreach {id body} {d1 "@me look" d2 "me: look" d3 "privet, me"} {
            $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/alice {
                j body -body $body
            }]
        }
        $::_client conn feed [j message -type groupchat -id d4 -from room@muc.example.com/alice {
            j body -body "@me look"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 3 -uri xmpp:room@muc.example.com/me
        }]
        lmap r [$::_client message messagestore rows room@muc.example.com?join] {
            if {[dict get $r kind] ne "message"} continue
            dict get $r mentions_me
        }
    } -result {0 0 0 1}

test mentions-legacy-nick-in-text-of-a-room \
    {with muc_legacy_mentions 1, "privet, me" and "@me and @bob" (with a mention of bob marked) name us; a link with our nick, "@ann.bee" while ann.bee is present and a noping mention of us do not} \
    {*}$common -body {
        tacky setting set -key muc_legacy_mentions -value 1
        try {
            mn_join room@muc.example.com me
            $::_client conn feed [j presence -from room@muc.example.com/me.bee {
                j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
            }]
            $::_client conn feed [j message -type groupchat -id l1 -from room@muc.example.com/alice {
                j body -body "privet, me"
            }]
            $::_client conn feed [j message -type groupchat -id l2 -from room@muc.example.com/alice {
                j body -body "@me and @bob"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 8 -end 12 -uri xmpp:room@muc.example.com/bob
            }]
            $::_client conn feed [j message -type groupchat -id l3 -from room@muc.example.com/alice {
                j body -body "https://example.com/me-bridge"
            }]
            $::_client conn feed [j message -type groupchat -id l4 -from room@muc.example.com/alice {
                j body -body "@me.bee can you look?"
            }]
            $::_client conn feed [j message -type groupchat -id l5 -from room@muc.example.com/alice {
                j body -body "me, look"
                j mention -ns urn:xmpp:mentions:0 -begin 0 -end 2 -jid user@test.example.com { j noping -ns urn:xmpp:mentions:0 }
            }]
            lmap r [$::_client message messagestore rows room@muc.example.com?join] {
                if {[dict get $r kind] ne "message"} continue
                dict get $r mentions_me
            }
        } finally {
            tacky setting set -key muc_legacy_mentions -value ""
        }
    } -result {1 1 0 0 0}

test mentions-reach-the-wire-as-numbers \
    {a row's mentions cross the JSON wire as objects with integer offsets} \
    -setup {package require tacky::core::wire} -body {
        ::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b \
            message [dict create timestamp 1 mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com]]]]
    } -result {{"jid":"a@b","message":{"timestamp":1,"mentions":[{"begin":3,"end":6,"uri":"xmpp:bob@example.com"}]}}}

# ---------------------------------------------------------------------------
# XEP-0513 explicit mentions, beside the XEP-0372 references.

# Join $room as $nick, the room answering its disco#info with $features
# (occupant ids vouched for by default) and our self-presence carrying $occ.
proc mn_join_room {room nick args} {
    array set o [list -occ occ-me -role participant \
        -features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}]
    array set o $args
    # One stream for every room of the test: a second <Ready> is a fresh
    # stream, and a room joined on the one before is no room we are in
    # (muc LineGate joins it again before a line goes).
    if {[catch {$::_client conn connected_since} up] || $up == 0} {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
    }
    $::_client muc join -jid $room -nick $nick
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f $o(-features) { j feature -var $f }
        }
    }]
    mn_occupant $room $nick $o(-occ) "" $o(-role) 1
    $::_client omemo set_enabled -jid $room -value 0
}

# Another occupant's presence: $occ its occupant id, $real its real JID
# (both may be "").
proc mn_occupant {room nick occ {real ""} {role participant} {self 0}} {
    set item [list -role $role -affiliation member]
    if {$real ne ""} { lappend item -jid $real }
    $::_client conn feed [j presence -from $room/$nick {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {$self} { j status -code 110 }
        }
    }]
}

# The last stanza written to $to, as {references mentions}: each
# reference {begin end uri}; each XEP-0513 0.1.1 <mention/> in a markup
# span as {start S end E type T ?target X?} (the span's offsets), then each
# 0.1.0 one under the message its attributes as a dict.
proc mn_wire {to} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $to} { set last $st }
    }
    set refs [lmap r [xsearch $last reference -ns urn:xmpp:reference:0] {
        xsearch $r -get {@begin @end @uri}
    }]
    set ms {}
    foreach span [xsearch $last markup -ns urn:xmpp:markup:0 span] {
        foreach m [xsearch $span mention -ns urn:xmpp:mentions:0] {
            set d [dict create start [xsearch $span -get @start] end [xsearch $span -get @end] \
                type [xsearch $m -get @type]]
            if {[xsearch $m -get @target] ne ""} { dict set d target [xsearch $m -get @target] }
            lappend ms $d
        }
    }
    foreach m [xsearch $last mention -ns urn:xmpp:mentions:0] {
        set d {}
        foreach a {begin end occupantid jid mentions} {
            set v [xsearch $m -get @$a]
            if {$v ne ""} { dict set d $a $v }
        }
        lappend ms $d
    }
    list $refs $ms
}

proc mn_room_rows {room} {
    lmap r [$::_client message messagestore rows $room?join] {
        if {[dict get $r kind] ne "message"} continue
        set r
    }
}

test mentions-explicit-send-names-the-occupant-id-the-caller-gave \
    {a mention with the caller's occupant_id goes out as a reference, a XEP-0513 0.1.1 #occupant <mention/> over its span and 0.1.0's <mention occupantid/> beside it, and the row keeps the id} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:room@muc.example.com/Alice \
                occupant_id occ-given]]
        set row [lindex [mn_room_rows room@muc.example.com] end]
        list [mn_wire room@muc.example.com] [dict get $row mentions]
    } -result {{{{3 8 xmpp:room@muc.example.com/Alice}} {{start 3 end 8 type urn:xmpp:mentions:0#occupant target occ-given} {begin 3 end 8 occupantid occ-given}}} {{begin 3 end 8 uri xmpp:room@muc.example.com/Alice occupant_id occ-given kind user}}}

test mentions-explicit-send-resolves-the-occupant-from-the-room \
    {with no id given, a mention of room/nick names the occupant id of whoever is there where the room vouches for ids, and where it does not no id (0.1.1 none, 0.1.0 the real JID a non-anonymous room shows)} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Alice occ-alice alice@example.com/phone
        mn_join_room plain@muc.example.com me -features {http://jabber.org/protocol/muc muc_nonanonymous}
        mn_occupant plain@muc.example.com Bob occ-bob bob@example.com/pc
        mn_occupant plain@muc.example.com Carol occ-carol
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:room@muc.example.com/Alice]]
        tacky message send -acc $acc -chat plain@muc.example.com?join -body "hi Bob, Carol" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:plain@muc.example.com/Bob] \
                            [dict create begin 8 end 13 uri xmpp:plain@muc.example.com/Carol]]
        list [lindex [mn_wire room@muc.example.com] 1] [lindex [mn_wire plain@muc.example.com] 1] \
            [llength [lindex [mn_wire plain@muc.example.com] 0]]
    } -result {{{start 3 end 8 type urn:xmpp:mentions:0#occupant target occ-alice} {begin 3 end 8 occupantid occ-alice}} {{begin 3 end 6 jid bob@example.com}} 2}

test mentions-explicit-send-names-someone-gone-by-the-id-they-last-had \
    {a mention by the real JID of a member who left a room that vouches for ids goes out with the occupant id the room last gave them} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Alice occ-alice alice@example.com/phone
        $::_client conn feed [j presence -from room@muc.example.com/Alice -type unavailable {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member -jid alice@example.com/phone
            }
        }]
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:room@muc.example.com/Alice \
                jid alice@example.com]]
        mn_wire room@muc.example.com
    } -result {{{3 8 xmpp:room@muc.example.com/Alice}} {{start 3 end 8 type urn:xmpp:mentions:0#occupant target occ-alice} {begin 3 end 8 occupantid occ-alice}}}

test mentions-explicit-send-never-repeats-a-real-jid-a-semi-anonymous-room-hides \
    {in a room that neither vouches for occupant ids nor is non-anonymous (or has not answered its disco#info), a moderator's mention of room/nick carries no jid even though presence showed them the real JID, and a caller's jid beside a room/nick uri is dropped; a bare-JID uri goes as its reference and 0.1.0's <mention jid/>} \
    {*}$common -body {
        mn_join_room semi@muc.example.com me -role moderator -features {http://jabber.org/protocol/muc}
        mn_occupant semi@muc.example.com Bob "" bob@example.com/pc
        tacky message send -acc $acc -chat semi@muc.example.com?join -body "hi Bob" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:semi@muc.example.com/Bob]]
        set a [mn_wire semi@muc.example.com]
        tacky message send -acc $acc -chat semi@muc.example.com?join -body "hi Bob" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:semi@muc.example.com/Bob \
                jid bob@example.com]]
        set b [mn_wire semi@muc.example.com]
        tacky message send -acc $acc -chat semi@muc.example.com?join -body "hi Carl" \
            -mentions [list [dict create begin 3 end 7 uri xmpp:carl@example.com]]
        set c [lindex [mn_wire semi@muc.example.com] 1]
        set row [lindex [mn_room_rows semi@muc.example.com] 1]
        list [lindex $a 1] [llength [lindex $a 0]] [lindex $b 1] $c \
            [string match *bob@example.com* [dict get $row mentions]]
    } -result {{} 1 {} {{begin 3 end 7 jid carl@example.com}} 0}

test mentions-explicit-send-everyone-and-a-role \
    {kind everyone goes out as #channel and kind role as the role's group, with no reference: as 0.1.0's <mention mentions/> (begin and end where it marks a span) and, over a span, in 0.1.1's markup too; the row's uri is the room's} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        tacky message send -acc $acc -chat room@muc.example.com?join -body "@all mods, look" \
            -mentions [list [dict create begin 0 end 4 kind everyone] \
                            [dict create kind role role moderator]]
        set row [lindex [mn_room_rows room@muc.example.com] end]
        list [mn_wire room@muc.example.com] [lmap m [dict get $row mentions] { dict get $m uri }]
    } -result {{{} {{start 0 end 4 type urn:xmpp:mentions:0#channel} {begin 0 end 4 mentions urn:xmpp:mentions:0#channel} {mentions urn:xmpp:mentions:0#moderators}}} {xmpp:room@muc.example.com xmpp:room@muc.example.com}}

test mentions-explicit-send-refuses-a-group-outside-a-room-and-a-bad-role \
    {kind everyone in a 1:1 chat, a role that is no room role, an unknown kind and a full JID as jid are errors and nothing is sent} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set errs {}
        foreach m [list [dict create kind everyone] \
                        [dict create kind role role owner] \
                        [dict create begin 0 end 2 uri xmpp:bob@example.com kind hats] \
                        [dict create begin 0 end 2 uri xmpp:bob@example.com jid bob@example.com/pc]] {
            lappend errs [catch {tacky message send -acc $acc -chat alice@example.com -body "hi Bob" \
                -mentions [list $m]}]
        }
        list $errs [llength [mn_latest alice@example.com]]
    } -result {{1 1 1 1} 0}

test mentions-explicit-send-in-a-chat-is-the-reference-and-a-jid-mention \
    {in a 1:1 chat a mention goes out as its reference and 0.1.0's <mention jid/> (XEP-0513 0.1.1 names no one by JID), and the row keeps the bare JID} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "ask Bob" \
            -mentions [list [dict create begin 4 end 7 uri xmpp:Bob@Example.com]]
        list [mn_wire alice@example.com] [dict get [lindex [dict get [lindex [mn_latest alice@example.com] 0] mentions] 0] jid]
    } -result {{{{4 7 xmpp:Bob@Example.com}} {{begin 4 end 7 jid bob@example.com}}} bob@example.com}

test mentions-explicit-our-occupant-id-mentions-us-where-the-room-vouches \
    {a <mention occupantid/> of our own id names us in a room that vouches for occupant ids, and not in one that does not} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_join_room plain@muc.example.com me -features {http://jabber.org/protocol/muc}
        foreach room {room@muc.example.com plain@muc.example.com} {
            $::_client conn feed [j message -type groupchat -from $room/alice {
                j body -body "look at this"
                j mention -ns urn:xmpp:mentions:0 -occupantid occ-me
            }]
        }
        list [lmap r [mn_room_rows room@muc.example.com] { dict get $r mentions_me }] \
             [lmap r [mn_room_rows plain@muc.example.com] { dict get $r mentions_me }] \
             [dict get [lindex [mn_room_rows room@muc.example.com] 0] mentions]
    } -result {1 0 {{begin 0 end 0 uri xmpp:room@muc.example.com/me occupant_id occ-me kind user}}}

test mentions-explicit-everyone-a-role-we-hold-and-our-jid-mention-us \
    {#channel names us, a role group only when we hold the role, a <mention jid/> of our bare JID names us} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com alice occ-alice "" moderator
        set n 0
        foreach {attr val} {
            -mentions urn:xmpp:mentions:0#channel
            -mentions urn:xmpp:mentions:0#participants
            -mentions urn:xmpp:mentions:0#moderators
            -jid user@test.example.com
            -jid bob@example.com
        } {
            $::_client conn feed [j message -type groupchat -id m[incr n] -from room@muc.example.com/alice {
                j body -body "hey $n"
                j mention -ns urn:xmpp:mentions:0 $attr $val
            }]
        }
        lmap r [mn_room_rows room@muc.example.com] { dict get $r mentions_me }
    } -result {1 1 0 1 0}

test mentions-explicit-groups-only-from-moderators-admins-and-owners \
    {#channel and a role group we hold name us only when the sender is a moderator or the room's admin or owner; a participant, a member and a sender the room has not shown us (a MAM page's, one gone) do not, while their mention of us does} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com mod occ-mod "" moderator
        mn_occupant room@muc.example.com plain occ-plain
        foreach {nick affil} {adm admin own owner} {
            $::_client conn feed [j presence -from room@muc.example.com/$nick {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role participant -affiliation $affil
                }
            }]
        }
        set n 0
        set out {}
        foreach nick {mod adm own plain ghost} {
            set row {}
            foreach {attr val} {
                -mentions urn:xmpp:mentions:0#channel
                -mentions urn:xmpp:mentions:0#participants
                -occupantid occ-me
            } {
                $::_client conn feed [j message -type groupchat -id m[incr n] -from room@muc.example.com/$nick {
                    j body -body "hey $n"
                    j mention -ns urn:xmpp:mentions:0 $attr $val
                }]
                lappend row [dict get [lindex [mn_room_rows room@muc.example.com] end] mentions_me]
            }
            lappend out $nick $row
        }
        set out
    } -result {mod {1 1 1} adm {1 1 1} own {1 1 1} plain {0 0 1} ghost {0 0 1}}

test mentions-explicit-noping-never-counts-and-active-does \
    {a mention of us marked <noping/> does not count, our nick in the text with it neither; one marked <active/> counts as a plain one; both are kept on the row} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        foreach mod {noping active} {
            $::_client conn feed [j message -type groupchat -id $mod -from room@muc.example.com/alice {
                j body -body "me, look ($mod)"
                j mention -ns urn:xmpp:mentions:0 -begin 0 -end 2 -occupantid occ-me { j $mod -ns urn:xmpp:mentions:0 }
            }]
        }
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "all of you"
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0#channel { j noping -ns urn:xmpp:mentions:0 }
        }]
        set rows [mn_room_rows room@muc.example.com]
        list [lmap r $rows { dict get $r mentions_me }] \
            [lmap r $rows { set m [lindex [dict get $r mentions] 0]; list [dict getdef $m noping 0] [dict getdef $m active 0] }]
    } -result {{0 1 0} {{1 0} {0 1} {1 0}}}

test mentions-explicit-and-a-reference-over-one-span-are-one \
    {a reference and a <mention/> naming one occupant over one span are kept as one mention with the room/nick uri and the id; several over one span pair only by uri} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Rosa occ-rosa
        mn_occupant room@muc.example.com Karl occ-karl
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hi Rosa"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 3 -end 7 -uri xmpp:room@muc.example.com/Rosa
            j mention -ns urn:xmpp:mentions:0 -begin 3 -end 7 -occupantid occ-rosa
        }]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "Hi Spartacists"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 3 -end 14 -uri xmpp:room@muc.example.com/Rosa
            j reference -ns urn:xmpp:reference:0 -type mention -begin 3 -end 14 -uri xmpp:room@muc.example.com/Karl
            j mention -ns urn:xmpp:mentions:0 -begin 3 -end 14 -occupantid occ-karl
            j mention -ns urn:xmpp:mentions:0 -begin 3 -end 14 -occupantid occ-rosa
            j mention -ns urn:xmpp:mentions:0 -begin 3 -end 14 -occupantid occ-clara
        }]
        lmap r [mn_room_rows room@muc.example.com] {
            lmap m [dict get $r mentions] { list [dict get $m uri] [dict getdef $m occupant_id ""] }
        }
    } -result {{{xmpp:room@muc.example.com/Rosa occ-rosa}} {{xmpp:room@muc.example.com/Rosa occ-rosa} {xmpp:room@muc.example.com/Karl occ-karl} {{} occ-clara}}}

test mentions-explicit-received-are-moved-past-the-reply-quote \
    {a <mention/> after a reply's quote is moved onto the body kept, as a reference is; one inside the quote is dropped} \
    {*}$common -body {
        set body "> Bob said\nhi Carol"
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body $body
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id x
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 11 }
            j mention -ns urn:xmpp:mentions:0 -begin 14 -end 19 -jid carol@example.com
            j mention -ns urn:xmpp:mentions:0 -begin 2 -end 5 -jid bob@example.com
        }]
        set row [lindex [mn_latest alice@example.com] 0]
        set m [lindex [dict get $row mentions] 0]
        list [llength [dict get $row mentions]] $m \
            [string range [dict get $row content body] [dict get $m begin] [expr {[dict get $m end] - 1}]]
    } -result {1 {begin 3 end 8 uri xmpp:carol@example.com jid carol@example.com kind user} Carol}

test mentions-explicit-send-with-a-reply-moves-past-the-quote \
    {a <mention/> in a reply is sent past the quote, its span at the reference's offsets} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Bob occ-bob
        $::_client conn feed [j message -type groupchat -id q1 -from room@muc.example.com/alice { j body -body "ask Bob" }]
        set ts [dict get [lindex [mn_room_rows room@muc.example.com] 0] timestamp]
        tacky message send -acc $acc -chat room@muc.example.com?join -body "ok Bob" -reply_ts $ts \
            -mentions [list [dict create begin 3 end 6 uri xmpp:room@muc.example.com/Bob]]
        lassign [mn_wire room@muc.example.com] refs ms
        set st [lindex [$::_client conn get_written] end]
        set wire [xsearch $st body -get body]
        set b [dict get [lindex $ms 0] start]
        set e [dict get [lindex $ms 0] end]
        list [string range $wire $b [expr {$e - 1}]] [expr {[lrange [lindex $refs 0] 0 1] eq [list $b $e]}]
    } -result {Bob 1}

test mentions-explicit-our-own-echo-is-no-mention \
    {our own message echoed by the room, by our occupant id, is no mention of us whatever it mentions} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -id mine -from room@muc.example.com/me {
            j body -body "everyone, me included"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0#channel
            j mention -ns urn:xmpp:mentions:0 -occupantid occ-me
        }]
        lmap r [mn_room_rows room@muc.example.com] { dict get $r mentions_me }
    } -result {0}

# A reply to a message of ours is an alert as a mention is, in every room:
# by the room's stanza-id of our send or of our occupant's message from
# another device; a reply to someone else's, or one naming our message by
# any other id, is not.
test mentions-a-reply-to-our-message-mentions-us \
    {a room reply whose id is the stanza-id of our send, or of our other device's message, names us; one to another's message or by our message's own id does not} \
    {*}$common -body {
        mn_join_room room@muc.example.com me -features {http://jabber.org/protocol/muc
            urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
        mn_occupant room@muc.example.com bob occ-bob
        $::_client conn clear
        $::_client message send -chat room@muc.example.com?join -body "from here"
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @type] eq "groupchat"} { set sent $st }
        }
        set oid [xsearch $sent -get @id]
        $::_client conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
            j body -body "from here"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id s-here
        }]
        $::_client conn feed [j message -type groupchat -id other -from room@muc.example.com/me {
            j body -body "from my phone"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id s-phone
        }]
        mn_occupant room@muc.example.com alice occ-alice
        $::_client conn feed [j message -type groupchat -id a1 -from room@muc.example.com/alice {
            j body -body "alice speaking"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id s-alice
        }]
        set n 0
        foreach id [list s-here s-phone s-alice $oid] {
            incr n
            $::_client conn feed [j message -type groupchat -id r$n -from room@muc.example.com/bob {
                j body -body "right $n"
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
                j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id s-r$n
                j reply -ns urn:xmpp:reply:0 -to room@muc.example.com/me -id $id
            }]
        }
        lmap r [mn_room_rows room@muc.example.com] {
            if {![string match "right*" [dict get $r body]]} continue
            dict get $r mentions_me
        }
    } -result {1 1 0 0}

test mentions-explicit-too-many-are-none \
    {a message with more than 64 <mention/>s is read as mentioning no one} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hey"
            j mention -ns urn:xmpp:mentions:0 -occupantid occ-me
            for {set i 0} {$i < 64} {incr i} { j mention -ns urn:xmpp:mentions:0 -occupantid occ-$i }
        }]
        set r [lindex [mn_room_rows room@muc.example.com] 0]
        list [dict get $r mentions_me] [dict getdef $r mentions {}]
    } -result {0 {}}

test mentions-explicit-the-feature-is-advertised \
    {urn:xmpp:mentions:0 and its #channel, #associations and #hats groups are among our disco features} \
    {*}$common -body {
        set f [dict get [$::_client caps own] features]
        lmap v {urn:xmpp:mentions:0 urn:xmpp:mentions:0#channel urn:xmpp:mentions:0#associations
                urn:xmpp:mentions:0#hats} { expr {$v in $f} }
    } -result {1 1 1 1}

test mentions-explicit-flags-reach-the-wire-as-booleans \
    {a row mention's noping and active cross the JSON wire as booleans} \
    -setup {package require tacky::core::wire} -body {
        ::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b \
            message [dict create timestamp 1 mentions [list [dict create begin 0 end 0 uri xmpp:r@m \
                kind everyone noping 1 active 1]]]]
    } -result {{"jid":"a@b","message":{"timestamp":1,"mentions":[{"begin":0,"end":0,"uri":"xmpp:r@m","kind":"everyone","noping":true,"active":true}]}}}

test mentions-served-rows-carry-mentions-me \
    {a served room row that names us by occupant id has mentions_me 1, our own echo 0 and a 1:1 row naming us 0, and it crosses the wire as a boolean} \
    -setup {package require tacky::core::wire} {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -id a1 -from room@muc.example.com/alice {
            j body -body "look"
            j mention -ns urn:xmpp:mentions:0 -occupantid occ-me
        }]
        $::_client conn feed [j message -type groupchat -id mine -from room@muc.example.com/me {
            j body -body "all of you"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0#channel
        }]
        $::_client conn feed [j message -type chat -id c1 -from alice@example.com/phone {
            j body -body "me, look"
            j mention -ns urn:xmpp:mentions:0 -jid user@test.example.com
        }]
        set room [lmap r [mn_latest room@muc.example.com?join] { dict get $r mentions_me }]
        set chat [dict get [lindex [mn_latest alice@example.com] 0] mentions_me]
        set json [::tacky::core::wire::jsonify convert message/<New> [dict create jid a@b \
            message [lindex [mn_latest room@muc.example.com?join] 0]]]
        list [lsort $room] $chat [string match {*"mentions_me":true*} $json]
    } -result {{0 1} 0 1}

test mentions-explicit-a-reference-and-a-mention-of-two-occupants-stay-two \
    {a reference to our occupant and a <mention/> resolving to another occupant over one span are two mentions, and ours still names us} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com bob occ-bob
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hey you"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 7 -uri xmpp:room@muc.example.com/me
            j mention -ns urn:xmpp:mentions:0 -begin 4 -end 7 -occupantid occ-bob
        }]
        set r [lindex [mn_room_rows room@muc.example.com] 0]
        list [dict get $r mentions_me] [lsort [lmap m [dict get $r mentions] { dict get $m uri }]]
    } -result {1 {xmpp:room@muc.example.com/bob xmpp:room@muc.example.com/me}}

test mentions-explicit-send-never-names-a-jid-where-the-room-vouches \
    {in a room that vouches for occupant ids a caller's jid, or a bare-JID uri, goes out as the occupant id of the occupant with that real JID, and as the reference alone when no one here has it} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Alice occ-alice alice@example.com/phone
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice, Bob" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:room@muc.example.com/Alice jid alice@example.com] \
                            [dict create begin 10 end 13 uri xmpp:bob@example.com]]
        set first [lindex [mn_wire room@muc.example.com] 1]
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:alice@example.com]]
        list $first [lindex [mn_wire room@muc.example.com] 1] \
            [llength [lindex [mn_wire room@muc.example.com] 0]]
    } -result {{{start 3 end 8 type urn:xmpp:mentions:0#occupant target occ-alice} {begin 3 end 8 occupantid occ-alice}} {{start 3 end 8 type urn:xmpp:mentions:0#occupant target occ-alice} {begin 3 end 8 occupantid occ-alice}} 1}

test mentions-explicit-a-spanless-mention-pairs-with-its-reference-by-uri \
    {a person's <mention/> with no offsets and a reference naming the same occupant are one mention, at the reference's span} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Rosa occ-rosa
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hi Rosa"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 3 -end 7 -uri xmpp:room@muc.example.com/Rosa
            j mention -ns urn:xmpp:mentions:0 -occupantid occ-rosa
        }]
        dict get [lindex [mn_room_rows room@muc.example.com] 0] mentions
    } -result {{begin 3 end 7 uri xmpp:room@muc.example.com/Rosa occupant_id occ-rosa kind user}}

test mentions-explicit-a-group-without-its-hash-is-no-group \
    {mentions='urn:xmpp:mentions:0channel' (no #) is not #channel and mentions no one} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "hey all"
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0channel
        }]
        set r [lindex [mn_room_rows room@muc.example.com] 0]
        list [dict get $r mentions_me] [dict getdef $r mentions {}]
    } -result {0 {}}

test mentions-explicit-send-refuses-another-rooms-group-and-an-occupant-id-in-a-chat \
    {a group mention whose uri names another room, and an occupant_id in a 1:1 chat, are errors and nothing is sent} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set n [llength [$::_client conn get_written]]
        list [catch {tacky message send -acc $acc -chat room@muc.example.com?join -body "all" \
                -mentions [list [dict create kind everyone uri xmpp:other@muc.example.com]]}] \
             [catch {tacky message send -acc $acc -chat alice@example.com -body "hi Bob" \
                -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com occupant_id occ1]]}] \
             [expr {[llength [$::_client conn get_written]] - $n}] [llength [mn_latest alice@example.com]]
    } -result {1 1 0 0}

test mentions-explicit-offsets-after-a-character-beyond-the-bmp \
    {offsets count code points: after an emoji outside the BMP a sent reference and a received <mention/> both mark the name} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set body "\U1F600 hi Bob"
        tacky message send -acc $acc -chat alice@example.com -body $body \
            -mentions [list [dict create begin 5 end 8 uri xmpp:bob@example.com]]
        lassign [lindex [mn_wire alice@example.com] 0 0] b e
        set sent [string range $body $b [expr {$e - 1}]]
        $::_client conn feed [j message -type chat -id e1 -from carol@example.com/phone {
            j body -body "\U1F600\U1F600 yo Dan"
            j mention -ns urn:xmpp:mentions:0 -begin 6 -end 9 -jid dan@example.com
        }]
        set row [lindex [mn_latest carol@example.com] 0]
        set rm [lindex [dict get $row mentions] 0]
        list $sent [string range [dict get $row content body] [dict get $rm begin] [expr {[dict get $rm end] - 1}]]
    } -result {Bob Dan}

test mentions-in-a-room-offsets-after-a-character-beyond-the-bmp \
    {in a room the sent <reference/> and <mention/> count code points after an emoji outside the BMP (a gateway turns them into its network's own units), and a received reference does too} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Alice occ-alice
        set body "\U1F600\U1F44D hi Alice"
        tacky message send -acc $acc -chat room@muc.example.com?join -body $body \
            -mentions [list [dict create begin 6 end 11 uri xmpp:room@muc.example.com/Alice]]
        lassign [mn_wire room@muc.example.com] refs ms
        lassign [lindex $refs 0] b e
        set sent [string range $body $b [expr {$e - 1}]]
        $::_client conn feed [j message -type groupchat -id g1 -from room@muc.example.com/Alice {
            j body -body "\U1F600 yo me"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 5 -end 7 \
                -uri xmpp:room@muc.example.com/me
        }]
        set row [lindex [mn_room_rows room@muc.example.com] end]
        set rm [lindex [dict get $row mentions] 0]
        list $refs $ms $sent \
            [string range [dict get $row body] [dict get $rm begin] [expr {[dict get $rm end] - 1}]] \
            [dict get $row mentions_me]
    } -result {{{6 11 xmpp:room@muc.example.com/Alice}} {{start 6 end 11 type urn:xmpp:mentions:0#occupant target occ-alice} {begin 6 end 11 occupantid occ-alice}} Alice me 1}

# Since 1.3.0 (libtacky#55) a message that marks mentions has said whom it
# names: our nick in its text, even addressed to us, counts no more.
test mentions-explicit-noping-on-everyone-and-our-nick-in-the-text-is-none \
    {a #channel marked <noping/> does not alert, nor does our nick in the text beside it} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -id n1 -from room@muc.example.com/alice {
            j body -body "all, and @me especially"
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0#channel { j noping -ns urn:xmpp:mentions:0 }
        }]
        $::_client conn feed [j message -type groupchat -id n2 -from room@muc.example.com/alice {
            j body -body "all of you"
            j mention -ns urn:xmpp:mentions:0 -mentions urn:xmpp:mentions:0#channel { j noping -ns urn:xmpp:mentions:0 }
        }]
        lmap r [mn_room_rows room@muc.example.com] { dict get $r mentions_me }
    } -result {0 0}

test mentions-uri-wire-form-is-rfc-5122 \
    {a mention uri goes out with its localpart and resourcepart percent-encoded as UTF-8, a plain JID unchanged, and reads back as the JID it names} \
    -body {
        set out {}
        foreach uri [list xmpp:bob@example.com xmpp:room@muc.example.com/Alice \
                         "xmpp:room@muc.example.com/Anna Bee" "xmpp:room@muc.example.com/No #1 100%" \
                         "xmpp:room@muc.example.com/Анна" xmpp:muc.example.com] {
            set w [MentionUriWire $uri]
            lappend out $w [expr {[MentionUriFromWire $w] eq $uri}]
        }
        set out
    } -result {xmpp:bob@example.com 1 xmpp:room@muc.example.com/Alice 1 xmpp:room@muc.example.com/Anna%20Bee 1 xmpp:room@muc.example.com/No%20%231%20100%25 1 xmpp:room@muc.example.com/%D0%90%D0%BD%D0%BD%D0%B0 1 xmpp:muc.example.com 1}

test mentions-uri-wire-keeps-a-localpart-that-reads-as-a-number \
    {a mention of a JID whose localpart reads as a number (007, 0x10) goes out and reads back with that localpart as written} \
    -body {
        lmap uri {xmpp:007@example.com xmpp:0x10@example.com xmpp:1e5@example.com/0b101} {
            set w [MentionUriWire $uri]
            list $w [MentionUriFromWire $w]
        }
    } -result {{xmpp:007@example.com xmpp:007@example.com} {xmpp:0x10@example.com xmpp:0x10@example.com} {xmpp:1e5@example.com/0b101 xmpp:1e5@example.com/0b101}}

test mentions-uri-off-the-wire-cuts-query-and-fragment-and-takes-the-raw-form \
    {a mention uri read off the wire loses its ?query and #fragment, decodes its parts, takes a part that does not decode as it is (the raw form of older senders), and names nobody when it decodes to a '?' or to no JID} \
    -body {
        lmap uri [list xmpp:room@muc.example.com/Anna%20Bee?message xmpp:room@muc.example.com/Anna#x \
                      "xmpp:room@muc.example.com/Anna Bee" xmpp:room@muc.example.com/100% \
                      xmpp:%62ob@example.com xmpp://me@example.com/bob@example.com \
                      xmpp:room@muc.example.com/Anna%3Fx xmpp:bob%40x@example.com https://example.com xmpp:] {
            MentionUriFromWire $uri
        }
    } -result {{xmpp:room@muc.example.com/Anna Bee} xmpp:room@muc.example.com/Anna {xmpp:room@muc.example.com/Anna Bee} xmpp:room@muc.example.com/100% xmpp:bob@example.com xmpp:bob@example.com {} {} {} {}}

test mentions-send-percent-encodes-a-nick-and-keeps-it-plain-on-the-row \
    {a mention of an occupant whose nick has a space, '#', '%' or letters beyond ASCII goes out as an RFC 5122 URI, still names their occupant id, and the row keeps the uri as the caller gave it} \
    {*}$common -body {
        set nick "Anna #1 100% А"
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com $nick occ-anna
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi $nick" \
            -mentions [list [dict create begin 3 end [expr {3 + [string length $nick]}] uri xmpp:room@muc.example.com/$nick]]
        set row [lindex [mn_room_rows room@muc.example.com] end]
        list [mn_wire room@muc.example.com] [dict get [lindex [dict get $row mentions] 0] uri]
    } -result {{{{3 17 xmpp:room@muc.example.com/Anna%20%231%20100%25%20%D0%90}} {{start 3 end 17 type urn:xmpp:mentions:0#occupant target occ-anna} {begin 3 end 17 occupantid occ-anna}}} {xmpp:room@muc.example.com/Anna #1 100% А}}

test mentions-an-encoded-reference-to-our-nick-mentions-us \
    {a reference to our occupant percent-encoded (RFC 5122) or raw (older senders) counts as a mention and the row keeps the nick decoded; one encoding a '?' names nobody, not the occupant before it} \
    {*}$common -body {
        mn_join room@muc.example.com {me too}
        set n 0
        foreach uri [list xmpp:room@muc.example.com/me%20too "xmpp:room@muc.example.com/me too" \
                         xmpp:room@muc.example.com/me%20too%3Fx] {
            $::_client conn feed [j message -type groupchat -id m[incr n] -from room@muc.example.com/alice {
                j body -body "hey you, $n"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 4 -end 7 -uri $uri
            }]
        }
        lmap r [mn_room_rows room@muc.example.com] {
            list [dict get $r mentions_me] [lmap m [dict get $r mentions] { dict get $m uri }]
        }
    } -result {{1 {{xmpp:room@muc.example.com/me too}}} {1 {{xmpp:room@muc.example.com/me too}}} {0 {}}}

# XEP-0513 0.1.1 (PA1 #4 of r14): mentions in XEP-0394 markup spans, typed.
proc mn_markup {args} {
    # {start end type target ?active?} ... as one <markup/>, a span each.
    j markup -ns urn:xmpp:markup:0 {
        foreach m $args {
            lassign $m start end type target active
            j span -start $start -end $end {
                set a [list -type urn:xmpp:mentions:0#$type]
                if {$target ne ""} { lappend a -target $target }
                if {$active ne ""} { lappend a -active $active }
                j mention -ns urn:xmpp:mentions:0 {*}$a
            }
        }
    }
}

test mentions-explicit-0-1-1-our-occupant-in-a-span-mentions-us \
    {a 0.1.1 #occupant <mention/> of our id in a markup span names us, its span the mention's; another's id does not; one with no target, and a #channel with a target, are no mentions} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com alice occ-alice "" moderator
        set n 0
        foreach m {
            {3 5 occupant occ-me}
            {3 5 occupant occ-bob}
            {3 5 occupant ""}
            {3 5 channel occ-me}
        } {
            $::_client conn feed [j message -type groupchat -id m[incr n] -from room@muc.example.com/alice {
                j body -body "hi there, $n"
                j #as-is [mn_markup $m]
            }]
        }
        lmap r [mn_room_rows room@muc.example.com] {
            list [dict get $r mentions_me] [lmap m [dict getdef $r mentions {}] {
                list [dict get $m begin] [dict get $m end] [dict get $m kind] [dict getdef $m occupant_id ""]}]
        }
    } -result {{1 {{3 5 user occ-me}}} {0 {{3 5 user occ-bob}}} {0 {}} {0 {}}}

test mentions-explicit-0-1-1-groups-name-us-by-role-affiliation-and-hat \
    {from a moderator, 0.1.1's #channel, a role and an affiliation we hold, and a hat we wear name us; an affiliation or a hat we have not, or any group from a participant, does not} \
    {*}$common -body {
        mn_join_room room@muc.example.com me \
            -features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:hats:0}
        # Our own presence again, now with a hat the room gave us.
        $::_client conn feed [j presence -from room@muc.example.com/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j hats -ns urn:xmpp:hats:0 { j hat -uri http://example.com/hats#red -title Red }
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        mn_occupant room@muc.example.com mod occ-mod "" moderator
        mn_occupant room@muc.example.com plain occ-plain
        set n 0
        set out {}
        foreach nick {mod plain} {
            set row {}
            foreach m {
                {0 2 channel ""} {0 2 participants ""} {0 2 moderators ""}
                {0 2 members ""} {0 2 owners ""} {0 2 none ""}
                {0 2 hats http://example.com/hats#red} {0 2 hats http://example.com/hats#blue}
            } {
                $::_client conn feed [j message -type groupchat -id m[incr n] -from room@muc.example.com/$nick {
                    j body -body "yo $n"
                    j #as-is [mn_markup $m]
                }]
                lappend row [dict get [lindex [mn_room_rows room@muc.example.com] end] mentions_me]
            }
            lappend out $nick $row
        }
        set last [lindex [mn_room_rows room@muc.example.com] end]
        list $out [lmap m [dict get $last mentions] { list [dict get $m kind] [dict getdef $m hat ""] [dict get $m uri] }]
    } -result {{mod {1 1 0 1 0 0 1 0} plain {0 0 0 0 0 0 0 0}} {{hat http://example.com/hats#blue xmpp:room@muc.example.com}}}

test mentions-explicit-0-1-1-active-is-kept-and-styles-in-the-span-stay \
    {a 0.1.1 mention marked active='true' counts and is kept active; a span that is a mention and emphasis both keeps its style for the row's marks} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        $::_client conn feed [j message -type groupchat -id a1 -from room@muc.example.com/alice {
            j body -body "me, now"
            j markup -ns urn:xmpp:markup:0 {
                j span -start 0 -end 2 {
                    j emphasis
                    j mention -ns urn:xmpp:mentions:0 -type urn:xmpp:mentions:0#occupant -target occ-me -active true
                }
            }
        }]
        set r [lindex [mn_room_rows room@muc.example.com] 0]
        set m [lindex [dict get $r mentions] 0]
        list [dict get $r mentions_me] [dict getdef $m active 0] \
            [lmap sp [dict getdef $r spans {}] { list [dict get $sp kind] [dict get $sp styles] }]
    } -result {1 1 {{markup italic}}}


# RV26 H2: during the move to 0.1.1 a sender says each mention in both forms.
test mentions-explicit-both-forms-are-one-mention \
    {a message carrying a mention as 0.1.0's <mention begin end/> and as 0.1.1's in a markup span over the same range (an @all, a role, a person by occupant id beside its reference) yields one mention each, a modifier of either kept} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com alice occ-alice "" moderator
        $::_client conn feed [j message -type groupchat -id b1 -from room@muc.example.com/alice {
            j body -body "@all mods me"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 10 -end 12 \
                -uri xmpp:room@muc.example.com/me
            j mention -ns urn:xmpp:mentions:0 -begin 0 -end 4 -mentions urn:xmpp:mentions:0#channel
            j mention -ns urn:xmpp:mentions:0 -begin 5 -end 9 -mentions urn:xmpp:mentions:0#participants {
                j noping -ns urn:xmpp:mentions:0
            }
            j mention -ns urn:xmpp:mentions:0 -begin 10 -end 12 -occupantid occ-me
            j #as-is [mn_markup {0 4 channel ""} {5 9 participants ""} {10 12 occupant occ-me}]
        }]
        set r [lindex [mn_room_rows room@muc.example.com] 0]
        lmap m [dict get $r mentions] {
            list [dict get $m begin] [dict get $m end] [dict get $m kind] [dict getdef $m role ""] \
                [dict getdef $m occupant_id ""] [dict getdef $m noping 0] [dict get $m uri]
        }
    } -result {{0 4 everyone {} {} 0 xmpp:room@muc.example.com} {5 9 role participant {} 1 xmpp:room@muc.example.com} {10 12 user {} occ-me 0 xmpp:room@muc.example.com/me}}

test mentions-explicit-what-we-send-reads-back-as-one-mention-each \
    {our own send of a person, an @all and a role, each over a span, read back as another occupant's message is one mention each and names us} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        mn_occupant room@muc.example.com Alice occ-alice "" moderator
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi Alice, @all mods" \
            -mentions [list [dict create begin 3 end 8 uri xmpp:room@muc.example.com/Alice] \
                            [dict create begin 10 end 14 kind everyone] \
                            [dict create begin 15 end 19 kind role role participant]]
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq "room@muc.example.com"} { set sent $st }
        }
        set kids [lmap c [dict get $sent children] {
            if {[dict get $c tag] ni {body reference mention markup}} continue
            set c
        }]
        $::_client conn feed [j message -type groupchat -id echo1 -from room@muc.example.com/Alice {
            foreach c $kids { j #as-is $c }
        }]
        set r [lindex [mn_room_rows room@muc.example.com] end]
        list [dict get $r mentions_me] [lmap m [dict get $r mentions] {
            list [dict get $m begin] [dict get $m end] [dict get $m kind]
        }]
    } -result {1 {{3 8 user} {10 14 everyone} {15 19 role}}}

# The owner's ruling of 2026-12-09: a mention goes in a room's body as the
# plain nick (XEP-0513's example 1), so a client without explicit mentions
# alerts on its nick in the text; "nick: " where it opens the message.
proc mn_wire_body {to} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $to} { set last $st }
    }
    xsearch $last body -get body
}

test mentions-send-plain-nick-mid-text \
    {a person's span over "@Alice" in a room goes out as "Alice", the reference and the row's span over the nick alone, a later span moved back} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        tacky message send -acc $acc -chat room@muc.example.com?join -body "hi @Alice and @Bob!" \
            -mentions [list [dict create begin 3 end 9 uri xmpp:room@muc.example.com/Alice] \
                            [dict create begin 14 end 18 uri xmpp:room@muc.example.com/Bob]]
        set body [mn_wire_body room@muc.example.com]
        set row [lindex [mn_room_rows room@muc.example.com] end]
        list $body [lindex [mn_wire room@muc.example.com] 0] [dict get $row body] \
            [lmap m [dict get $row mentions] {
                string range [dict get $row body] [dict get $m begin] [expr {[dict get $m end] - 1}]
            }]
    } -result {{hi Alice and Bob!} {{3 8 xmpp:room@muc.example.com/Alice} {13 16 xmpp:room@muc.example.com/Bob}} {hi Alice and Bob!} {Alice Bob}}

test mentions-send-plain-nick-opens-with-colon \
    {"@Alice hi" opening a room message goes out as "Alice: hi", the span over "Alice"; "Alice, hi" and a plain "Alice hi" go as given} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        set out {}
        foreach {body e} {"@Alice hi" 6 "@Alice" 6 "@Alice, hi" 6 "Alice hi" 5} {
            tacky message send -acc $acc -chat room@muc.example.com?join -body $body \
                -mentions [list [dict create begin 0 end $e uri xmpp:room@muc.example.com/Alice]]
            lappend out [mn_wire_body room@muc.example.com] [lindex [mn_wire room@muc.example.com] 0]
        }
        set out
    } -result {{Alice: hi} {{0 5 xmpp:room@muc.example.com/Alice}} Alice: {{0 5 xmpp:room@muc.example.com/Alice}} {Alice, hi} {{0 5 xmpp:room@muc.example.com/Alice}} {Alice hi} {{0 5 xmpp:room@muc.example.com/Alice}}}

test mentions-send-plain-nick-leaves-groups-and-chats \
    {"@all" (a group) keeps its "@" and moves with the body; a 1:1 chat's body goes as given} \
    {*}$common -body {
        mn_join_room room@muc.example.com me
        tacky message send -acc $acc -chat room@muc.example.com?join -body "@Bob and @all look" \
            -mentions [list [dict create begin 0 end 4 uri xmpp:room@muc.example.com/Bob] \
                            [dict create begin 9 end 13 kind everyone]]
        set a [list [mn_wire_body room@muc.example.com] [lindex [mn_wire room@muc.example.com] 1]]
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "@bob hi" \
            -mentions [list [dict create begin 0 end 4 uri xmpp:bob@example.com]]
        set st [lindex [$::_client conn get_written] end]
        lappend a [xsearch $st body -get body]
    } -result {{Bob: and @all look} {{start 9 end 13 type urn:xmpp:mentions:0#channel} {begin 9 end 13 mentions urn:xmpp:mentions:0#channel}} {@bob hi}}

# --- message edit ------------------------------------------------------------

# The last <message/> written, and its mentions as {begin end uri} of its
# references, the {begin end} of its XEP-0513 0.1.0 mentions and the
# {start end} of its 0.1.1 ones.
proc mn_last_message {} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message"} { set last $st }
    }
    return $last
}
proc mn_wire {st} {
    list [lmap r [xsearch $st reference -ns urn:xmpp:reference:0] {
        list [xsearch $r -get @begin] [xsearch $r -get @end] [xsearch $r -get @uri]
    }] [lmap m [xsearch $st mention -ns urn:xmpp:mentions:0] {
        list [xsearch $m -get @begin] [xsearch $m -get @end]
    }] [lmap s [xsearch $st markup -ns urn:xmpp:markup:0 span] {
        list [xsearch $s -get @start] [xsearch $s -get @end]
    }]
}
proc mn_row_mentions {jid} {
    lmap m [dict getdef [lindex [mn_latest $jid] end] mentions {}] {
        list [dict get $m begin] [dict get $m end] [dict get $m uri]
    }
}

test mentions-edit-sends-those-that-still-stand \
    {message edit carries the message's mentions whose words the new text still has, moved to where they are now, as a send marks them; one whose words are gone is dropped from the wire and the row, by each edit in turn} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi Bob and Carol" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com] \
                            [dict create begin 11 end 16 uri xmpp:carol@example.com]]
        set id [dict get [lindex [mn_latest alice@example.com] end] id]
        set out {}
        foreach body {"hello Bob, and Carol!" "Carol, hello!" "Caroline, hello!"} {
            tacky message edit -acc $acc -chat alice@example.com -id $id -body $body
            set st [mn_last_message]
            lappend out [mn_wire $st] [expr {[lindex [mn_wire $st] 0] eq [mn_row_mentions alice@example.com]}]
        }
        set out
    } -result {{{{6 9 xmpp:bob@example.com} {15 20 xmpp:carol@example.com}} {{6 9} {15 20}} {}} 1 {{{0 5 xmpp:carol@example.com}} {{0 5}} {}} 1 {{} {} {}} 1}

test mentions-edit-of-a-reply-keeps-both \
    {a correction of a reply that mentions someone names the reply and the mention, its offsets on the words alone (a correction quotes nothing)} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -from alice@example.com/x -id q1 { j body -body "who comes?" }]
        set q [dict get [lindex [mn_latest alice@example.com] end] id]
        tacky message send -acc $acc -chat alice@example.com -body "Bob does" -reply_to_id $q \
            -mentions [list [dict create begin 0 end 3 uri xmpp:bob@example.com]]
        set id [dict get [lindex [mn_latest alice@example.com] end] id]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "I think Bob does"
        set st [mn_last_message]
        list [xsearch $st body -get body] [xsearch $st reply -ns urn:xmpp:reply:0 -get @id] \
            [lindex [mn_wire $st] 0]
    } -result {{I think Bob does} q1 {{8 11 xmpp:bob@example.com}}}

test mentions-edit-refused-puts-the-mentions-back \
    {a correction that bounces puts the row's mentions back with its words} \
    {*}$common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi Bob" \
            -mentions [list [dict create begin 3 end 6 uri xmpp:bob@example.com]]
        set before [mn_row_mentions alice@example.com]
        set id [dict get [lindex [mn_latest alice@example.com] end] id]
        tacky message edit -acc $acc -chat alice@example.com -id $id -body "hi all"
        set edited [mn_row_mentions alice@example.com]
        $::_client conn feed [j message -type error -from alice@example.com \
            -id [xsearch [mn_last_message] -get @id] {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set row [lindex [mn_latest alice@example.com] end]
        list $edited [dict get $row content body] [expr {[mn_row_mentions alice@example.com] eq $before}]
    } -result {{} {hi Bob} 1}

test mentions-kept-across-a-correction \
    {KeptMentions: a mention stays where the texts are alike, moves with its words, is dropped with them or when they are only part of a word, and two of the same words stay two; one that marks no span stands} \
    {*}$common -body {
        set out {}
        foreach {old new spans} {
            "me come"        "me come!"          {{0 2}}
            "me come"        "please me come"    {{0 2}}
            "me come"        "the meeting"       {{0 2}}
            "bob, ask bob"   "so bob, ask bob?"  {{0 3} {9 12}}
            "bob, ask bob"   "ask bob"           {{0 3} {9 12}}
            "ann bee come"   "bee, ann, go"      {{0 3} {4 7}}
            "all come"       "come"              {{0 0}}
            "all come"       ""                  {{0 0}}
        } {
            lappend out [lmap m [KeptMentions $old $new [lmap s $spans {
                dict create begin [lindex $s 0] end [lindex $s 1] uri xmpp:x@example.com
            }]] { list [dict get $m begin] [dict get $m end] }]
        }
        set out
    } -result {{{0 2}} {{7 9}} {} {{3 6} {12 15}} {{4 7}} {{5 8} {0 3}} {{0 0}} {}}

test mentions-kept-across-a-correction-is-bounded \
    {KeptMentions on texts made to be slow (64 mentions, tens of thousands of places that match or nearly do) runs a bounded number of steps, not one per place and mention} \
    {*}$common -body {
        proc mn_count {args} { incr ::mn_steps }
        set marks {}
        for {set i 0} {$i < 64} {incr i} {
            lappend marks [dict create begin [expr {2 + 2*$i}] end [expr {3 + 2*$i}] uri xmpp:x@example.com]
        }
        # Each mention nearly half the text long, matching up to its last letter.
        set long {}
        for {set i 0} {$i < 64} {incr i} {
            lappend long [dict create begin [expr {$i + 1}] end 30002 uri xmpp:x@example.com]
        }
        set out {}
        foreach {old new ms} [list \
            "x [string repeat {a } 64]y" "z[string repeat a 60000]w" $marks \
            "x [string repeat {a } 64]y" "z[string repeat { a} 30000]w" $marks \
            "x[string repeat a 30000]by" "z[string repeat a 60000]w" $long] {
            set ::mn_steps 0
            trace add execution SameEdges enter mn_count
            set kept [KeptMentions $old $new $ms]
            trace remove execution SameEdges enter mn_count
            # The third's work is in the search itself: over 2 s without the
            # bound, well under 1 ms with it.
            set us [lindex [time {KeptMentions $old $new $ms}] 0]
            lappend out [llength $kept] [expr {$::mn_steps <= 64 * 256}] [expr {$us < 1000000}]
        }
        set out
    } -cleanup {
        catch {trace remove execution SameEdges enter mn_count}
        catch {rename mn_count {}}
        unset -nocomplain ::mn_steps
    } -result {0 1 1 64 1 1 0 1 1}

cleanupTests
