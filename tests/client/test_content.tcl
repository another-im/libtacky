# libtacky's own content (1.1.5, content-spec.md): contact cards
# (urn:tacky:contact:0), polls (urn:tacky:poll:0),
# service messages (urn:tacky:service:0), hidden links and spoilers
# (urn:tacky:spans:0), venues and live locations (XEP-0080 with
# urn:tacky:live-location:0), and the push hint (urn:tacky:push-hint:0).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

proc ct_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc ct_last {chat} { lindex [ct_rows $chat] end }
proc ct_written {} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}
proc ct_plain {jid} { $::_client omemo set_enabled -jid $jid -value 0 }

# --- contact cards -----------------------------------------------------------

test content-contact-send-and-row \
    {send_contact writes a <contact/> with jid, name and phones, its fallback body marked whole; the row is a contact} \
    {*}$common -body {
        ct_plain bob@example.com
        $::_client conn clear
        tacky message send_contact -acc $acc -jid bob@example.com \
            -contact_jid 4711@telegram.example.org -name "Reed Bauer" -tel {{+49 30 1234567}}
        set st [lindex [ct_written] end]
        set c [dict get [ct_last bob@example.com] content]
        list [xsearch $st contact -ns urn:tacky:contact:0 -get @jid] \
             [xsearch $st contact -ns urn:tacky:contact:0 tel -gather body] \
             [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for] \
             [xsearch $st body -get body] \
             [dict get $c type] [dict get $c jid] [dict get $c name] [dict get $c tel]
    } -result [list 4711@telegram.example.org {{+49 30 1234567}} urn:tacky:contact:0 \
        "\U0001F464 Reed Bauer\n+49 30 1234567\nxmpp:4711@telegram.example.org" \
        contact 4711@telegram.example.org {Reed Bauer} {{+49 30 1234567}}]

test content-contact-needs-a-jid-or-a-phone \
    {a card with neither is refused; a full JID is no card's JID} \
    {*}$common -body {
        list [catch {tacky message send_contact -acc $acc -jid bob@example.com -name X} e] $e \
             [content::contact_card a@b/c "" {}] \
             [content::contact_card "" "" [lrepeat 10 123]]
    } -result [list 1 {message send_contact: a card names a JID or a phone} {} \
        [dict create jid "" name "" tel [lrepeat 8 123]]]

test content-contact-received \
    {a received card is a contact row; one with a bad JID keeps its phones} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id k1 -from bob@example.com/pc {
            j body -body "card"
            j contact -ns urn:tacky:contact:0 -jid "not a jid@" -name Ann { j tel -body 555 }
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:contact:0
        }]
        set c [dict get [ct_last bob@example.com] content]
        list [dict get $c type] [dict get $c jid] [dict get $c name] [dict get $c tel] [dict get $c body]
    } -result {contact {} Ann 555 card}

# --- dice, gone ------------------------------------------------------------------

# urn:tacky:dice:0 was 1.1.5-rc1's and is gone: no method sends one, the
# feature is not advertised, and a received <dice/> is its body's text.

test content-dice-is-gone \
    {no send_dice, no urn:tacky:dice:0 feature, and a received die is a text row of its body} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id d1 -from bob@example.com/pc {
            j body -body "🎲 4"
            j dice -ns urn:tacky:dice:0 -emoji 🎲 -value 4
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:dice:0
        }]
        set c [dict get [ct_last bob@example.com] content]
        list [catch {tacky message send_dice -acc $acc -jid bob@example.com -emoji 🎲}] \
             [expr {"urn:tacky:dice:0" in [dict get [$::_client caps own] features]}] \
             [expr {"urn:tacky:contact:0" in [dict get [$::_client caps own] features]}] \
             [dict get $c type] [dict get $c body] [dict exists $c emoji] [dict exists $c value]
    } -result {1 0 1 text {🎲 4} 0 0}

# --- polls --------------------------------------------------------------------

test content-poll-send-row-and-wire \
    {polls send writes the poll with its options and fallback; the row is a poll with no votes} \
    {*}$common -body {
        ct_plain bob@example.com
        $::_client conn clear
        set ts [tacky polls send -acc $acc -jid bob@example.com -question Lunch? \
            -options {Pizza Ramen} -multiple 1]
        set st [lindex [ct_written] end]
        set row [ct_last bob@example.com]
        set p [dict get $row content poll]
        list [expr {[dict get $row timestamp] == $ts}] \
             [xsearch $st poll -ns urn:tacky:poll:0 option -gather body] \
             [xsearch $st poll -ns urn:tacky:poll:0 -get @multiple] \
             [xsearch $st body -get body] \
             [dict get $p question] [dict get $p options] [dict get $p multiple] \
             [dict get $p counts] [dict get $p total] [dict get $p results] \
             [expr {[dict get $p id] eq [dict get $row origin_id]}]
    } -result [list 1 {Pizza Ramen} 1 "\U0001F4CA Lunch?\n1. Pizza\n2. Ramen\n(several answers allowed)" \
        Lunch? {Pizza Ramen} 1 {0 0} 0 0 1]

test content-poll-votes-fold-in \
    {votes from bob are folded per voter, the last one winning; an empty one withdraws; none is a row} \
    {*}$common -body {
        ct_plain bob@example.com
        tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b c}
        set pid [dict get [ct_last bob@example.com] content poll id]
        set ::updates {}
        tacky listen polls <Updated> -jid bob@example.com \
            {apply {{ev} { lappend ::updates [dict get $ev -poll counts] }}}
        foreach {id ch} {v1 2 v2 1} {
            $::_client conn feed [j message -type chat -id $id -from bob@example.com/pc {
                j vote -ns urn:tacky:poll:0 -poll $pid { j choice -body $ch }
            }]
        }
        set mid [dict get [ct_last bob@example.com] content poll]
        $::_client conn feed [j message -type chat -id v3 -from bob@example.com/pc {
            j vote -ns urn:tacky:poll:0 -poll $pid
        }]
        list [llength [ct_rows bob@example.com]] [dict get $mid counts] [dict get $mid votes] \
             [dict get [ct_last bob@example.com] content poll counts] $::updates
    } -result {1 {0 1 0} {bob@example.com 1} {0 0 0} {{0 0 1} {0 1 0} {0 0 0}}}

test content-poll-our-vote-goes-out \
    {polls vote sends a bodyless vote naming the poll, with <store/> and <no-push/>; our choice is in my_choices} \
    {*}$common -body {
        ct_plain bob@example.com
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j body -body "📊 Q"
            j poll -ns urn:tacky:poll:0 {
                j question -body Q
                j option -id 0 -body x
                j option -id 1 -body y
            }
        }]
        $::_client conn clear
        tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {1}
        set st [lindex [ct_written] end]
        set p [dict get [ct_last bob@example.com] content poll]
        list [llength [xsearch $st body]] [xsearch $st vote -ns urn:tacky:poll:0 -get @poll] \
             [xsearch $st vote -ns urn:tacky:poll:0 choice -gather body] \
             [llength [xsearch $st store -ns urn:xmpp:hints]] \
             [xsearch $st no-push -ns urn:tacky:push-hint:0 -get @kind] \
             [dict get $p my_choices] [dict get $p counts] \
             [catch {tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {0 1}}]
    } -result {0 P1 1 1 vote 1 {0 1} 1}

test content-poll-vote-before-the-poll-waits \
    {a vote that comes before its poll is kept and counts once the poll is stored} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id v9 -from bob@example.com/pc {
            j vote -ns urn:tacky:poll:0 -poll P9 { j choice -body 0 }
        }]
        set before [llength [ct_rows bob@example.com]]
        $::_client conn feed [j message -type chat -id P9 -from bob@example.com/pc {
            j body -body "📊 Q"
            j poll -ns urn:tacky:poll:0 {
                j question -body Q
                j option -id 0 -body x
                j option -id 1 -body y
            }
        }]
        list $before [dict get [ct_last bob@example.com] content poll counts]
    } -result {0 {1 0}}

test content-poll-orphan-cap-spares-votes-on-stored-polls \
    {votes naming polls not stored are capped at 100 per voter and 500 per chat, and the cap never deletes a vote on a stored poll, ours or a contact's (the audit of 2026-10-26 #10)} \
    {*}$common -body {
        ct_plain bob@example.com
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j body -body "📊 Q"
            j poll -ns urn:tacky:poll:0 {
                j question -body Q
                j option -id 0 -body x
                j option -id 1 -body y
            }
        }]
        tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {1}
        $::_client conn feed [j message -type chat -id v1 -from bob@example.com/pc {
            j vote -ns urn:tacky:poll:0 -poll P1 { j choice -body 0 }
        }]
        set ts [expr {[clock microseconds] + 1000000}]
        foreach voter {bob@example.com eve1@x eve2@x eve3@x eve4@x eve5@x} {
            for {set i 0} {$i < 130} {incr i} {
                $::_client message messagestore applyVote bob@example.com fake-$voter-$i $voter 0 0 [incr ts] "" ""
            }
        }
        set p [dict get [ct_last bob@example.com] content poll]
        set db [[$::_client message messagestore cget -store] db]
        list [dict get $p counts] [dict get $p my_choices] \
            [$db eval {SELECT count(*) FROM poll_vote WHERE poll_id LIKE 'fake-%'}] \
            [$db eval {SELECT count(*) FROM poll_vote WHERE poll_id LIKE 'fake-eve5@%'}]
    } -result {{1 1} 1 500 100}

test content-poll-close-and-results \
    {polls close corrects our poll closed; later votes do not count; a gateway's results correction is the count} \
    {*}$common -body {
        ct_plain bob@example.com
        tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b}
        set row [ct_last bob@example.com]
        set pid [dict get $row content poll id]
        $::_client conn clear
        tacky polls close -acc $acc -jid bob@example.com -id $pid
        set st [lindex [ct_written] end]
        $::_client conn feed [j message -type chat -id late -from bob@example.com/pc {
            j vote -ns urn:tacky:poll:0 -poll $pid { j choice -body 0 }
        }]
        set p [dict get [ct_last bob@example.com] content poll]
        # bob's poll, with the gateway's results as its correction
        $::_client conn feed [j message -type chat -id G1 -from bob@example.com/pc {
            j body -body "📊 R"
            j poll -ns urn:tacky:poll:0 {
                j question -body R
                j option -id 0 -body x
                j option -id 1 -body y
            }
        }]
        $::_client conn feed [j message -type chat -id G2 -from bob@example.com/pc {
            j body -body "📊 R (closed)"
            j replace -ns urn:xmpp:message-correct:0 -id G1
            j poll -ns urn:tacky:poll:0 -closed 1 {
                j question -body R
                j option -id 0 -body x
                j option -id 1 -body y
                j results -total 7 {
                    j option -id 0 -voters 2
                    j option -id 1 -voters 5 -chosen 1 -correct 1
                }
            }
        }]
        set g [dict get [ct_last bob@example.com] content poll]
        list [expr {[xsearch $st replace -ns urn:xmpp:message-correct:0 -get @id] eq $pid}] \
             [xsearch $st poll -ns urn:tacky:poll:0 -get @closed] \
             [xsearch $st no-push -ns urn:tacky:push-hint:0 -get @kind] \
             [dict get $p closed] [dict get $p counts] \
             [dict get $g closed] [dict get $g counts] [dict get $g total] \
             [dict get $g results] [dict get $g my_choices] [dict get $g correct] \
             [dict getdef [ct_last bob@example.com] has_history 0]
    } -result {1 1 poll-results 1 {0 0} 1 {2 5} 7 1 1 1 0}

test content-poll-chosen-marks-our-choice-in-a-1-1-chat-only \
    {a results correction's `chosen` is a gateway's word for our own vote in a 1:1 chat; in a room it is the author's say-so and marks nothing (the audit of 2026-10-26 #36)} \
    {*}$common -body {
        set poll [$::_client polls ParsePoll [j message {
            j poll -ns urn:tacky:poll:0 {
                j question -body Q
                j option -id 0 -body x
                j option -id 1 -body y
                j results -total 3 { j option -id 0 -voters 1; j option -id 1 -voters 2 -chosen 1 }
            }
        }]]
        set out {}
        foreach chat {bob@example.com room@muc.example.com?join} {
            set row [dict create poll $poll chat_jid $chat server_id s1 origin_id "" own_id "" encryption ""]
            lappend out [dict get [poll_view $row {}] my_choices]
        }
        set out
    } -result {1 {}}

test content-poll-room-vote-needs-an-occupant-id \
    {a room vote with no occupant id is dropped (ParseVote)} \
    {*}$common -body {
        $::_client polls ParseVote room@muc.example.com?join [j message -type groupchat \
            -from room@muc.example.com/x { j vote -ns urn:tacky:poll:0 -poll p { j choice -body 0 } }]
    } -result {}

# --- service messages ------------------------------------------------------------

test content-service-pin-from-the-peer \
    {a service message from the peer is a notice row with its kind, never unread; a pin's reply is resolved} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id tg-1 -from 4711@gw.example.org {
            j body -body "see you at 8"
        }]
        $::_client conn feed [j message -type chat -id tg-2 -from 4711@gw.example.org {
            j body -body {Reed pinned "see you at 8"}
            j service -ns urn:tacky:service:0 -kind pin -actor 4711@gw.example.org
            j reply -ns urn:xmpp:reply:0 -id tg-1 -to 4711@gw.example.org
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:service:0
        }]
        set row [ct_last 4711@gw.example.org]
        set c [dict get $row content]
        list [dict get $c type] [dict get $c kind] [dict get $c actor] [dict get $c body] \
             [expr {[dict get $row reply_to_ts] == [dict get [lindex [ct_rows 4711@gw.example.org] 0] timestamp]}] \
             [$::_client message messagestore unreadCount 4711@gw.example.org]
    } -result {service pin 4711@gw.example.org {Reed pinned "see you at 8"} 1 1}

test content-service-from-someone-else-is-text \
    {a service element from anyone but the chat itself is ignored} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id s1 -from bob@example.com/pc {
            j body -body "fake"
            j service -ns urn:tacky:service:0 -kind pin
        }]
        $::_client message ServiceFromChat room@muc.example.com?join room@muc.example.com/mallory
    } -result 0

test content-service-call-is-a-call-record \
    {kind call is a call record: missed with no length, or ended with its length} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id c1 -from 4711@gw.example.org {
            j body -body "Missed call"
            j service -ns urn:tacky:service:0 -kind call -reason missed
        }]
        set a [dict get [ct_last 4711@gw.example.org] content]
        $::_client conn feed [j message -type chat -id c2 -from 4711@gw.example.org {
            j body -body "Call, 2 min"
            j service -ns urn:tacky:service:0 -kind call -reason hangup -duration 120 -video 1
        }]
        set b [dict get [ct_last 4711@gw.example.org] content]
        list [dict get $a type] [dict get $a state] [dict get $b state] [dict get $b duration_ms] [dict get $b video]
    } -result {call missed ended 120000 1}

test content-service-english-without-body \
    {a bodyless service message reads tacky's own line} \
    -body {
        list [content::service_body {kind ttl actor 4711@gw.example.org attrs {period 86400}}] \
             [content::service_body {kind screenshot attrs {}}] \
             [content::service_body {kind joined actor 4711@gw.example.org attrs {}}]
    } -result {{4711 set messages to auto-delete after 1 day} {Someone took a screenshot} {4711 joined}}

test content-service-joined-keeps-the-gateways-words \
    {a joined notice with a body reads the gateway's body, tacky's neutral line only without one} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id j1 -from 4711@gw.example.org {
            j body -body "Reed joined the network"
            j service -ns urn:tacky:service:0 -kind joined -actor 4711@gw.example.org
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:service:0
        }]
        set a [dict get [ct_last 4711@gw.example.org] content]
        $::_client conn feed [j message -type chat -id j2 -from 4711@gw.example.org {
            j service -ns urn:tacky:service:0 -kind joined -actor 4711@gw.example.org
        }]
        set b [dict get [ct_last 4711@gw.example.org] content]
        list [dict get $a kind] [dict get $a body] [dict get $b kind] [dict get $b body]
    } -result {joined {Reed joined the network} joined {4711 joined}}

# --- spans ------------------------------------------------------------------------

test content-spans-link-and-spoiler \
    {a hidden link's fallback range goes from the body and the spans move onto it} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id sp1 -from bob@example.com/pc {
            j body -body "Read the docs (https://ex.org/d) now, ending: the butler did it"
            j spans -ns urn:tacky:spans:0 {
                j link -start 0 -end 13 -href https://ex.org/d
                j spoiler -start 46 -end 63
                j link -start 0 -end 4 -href javascript:alert(1)
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:spans:0 { j body -start 13 -end 32 }
        }]
        set row [ct_last bob@example.com]
        list [dict get $row content body] [dict get $row spans]
    } -result {{Read the docs now, ending: the butler did it} {{kind link begin 0 end 13 href https://ex.org/d} {kind spoiler begin 27 end 44}}}

# --- locations --------------------------------------------------------------------

test content-location-venue-send-and-read \
    {send_location -name -address writes <description/> and <text/>, "Name, Address" over the geo: URI and the geoloc fallback} \
    {*}$common -body {
        ct_plain bob@example.com
        $::_client conn clear
        tacky message send_location -acc $acc -jid bob@example.com -lat 52.5163 -lon 13.3777 \
            -name "Brandenburg Gate" -address "Pariser Platz, Berlin"
        set st [lindex [ct_written] end]
        set c [dict get [ct_last bob@example.com] content]
        list [xsearch $st body -get body] [xsearch $st geoloc -ns http://jabber.org/protocol/geoloc description -get body] \
             [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for] \
             [dict get $c name] [dict get $c address]
    } -result [list "Brandenburg Gate, Pariser Platz, Berlin\ngeo:52.5163,13.3777" {Brandenburg Gate} \
        http://jabber.org/protocol/geoloc {Brandenburg Gate} {Pariser Platz, Berlin}]

test content-location-live-moves-keep-no-revision \
    {a live location's corrections move it and stop it, with no revision kept} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id L1 -from bob@example.com/pc {
            j body -body geo:1,2
            j geoloc -ns http://jabber.org/protocol/geoloc { j lat -body 1; j lon -body 2 }
            j live -ns urn:tacky:live-location:0 -until 2099-01-01T00:00:00Z -heading 90
        }]
        set a [dict get [ct_last bob@example.com] content]
        $::_client conn feed [j message -type chat -id L2 -from bob@example.com/pc {
            j body -body geo:3,4
            j replace -ns urn:xmpp:message-correct:0 -id L1
            j geoloc -ns http://jabber.org/protocol/geoloc { j lat -body 3; j lon -body 4 }
            j live -ns urn:tacky:live-location:0 -until 2099-01-01T00:00:00Z -stopped 1
        }]
        set row [ct_last bob@example.com]
        set b [dict get $row content]
        list [dict get $a heading] [expr {[dict get $a live_until] > 0}] \
             [dict get $b lat] [dict get $b lon] [dict get $b live_stopped] \
             [dict getdef $row has_history 0] [llength [ct_rows bob@example.com]]
    } -result {90 1 3.0 4.0 1 0 1}

test content-correction-to-a-poll-or-live-place-keeps-a-revision \
    {a correction that turns words into a poll or a live location, or rewrites a poll's question, keeps a revision under preserve_history; only a tally, a close or a live move keeps none (the audit of 2026-10-26 #13)} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id T1 -from bob@example.com/pc {
            j body -body "I owe you 500"
        }]
        $::_client conn feed [j message -type chat -id T2 -from bob@example.com/pc {
            j body -body "ok"
            j replace -ns urn:xmpp:message-correct:0 -id T1
            j poll -ns urn:tacky:poll:0 { j question -body ok; j option -id 0 -body x; j option -id 1 -body y }
        }]
        set a [dict getdef [ct_last bob@example.com] has_history 0]
        $::_client conn feed [j message -type chat -id T3 -from bob@example.com/pc {
            j body -body "see you"
        }]
        $::_client conn feed [j message -type chat -id T4 -from bob@example.com/pc {
            j body -body geo:3,4
            j replace -ns urn:xmpp:message-correct:0 -id T3
            j geoloc -ns http://jabber.org/protocol/geoloc { j lat -body 3; j lon -body 4 }
            j live -ns urn:tacky:live-location:0 -until 2099-01-01T00:00:00Z
        }]
        set b [dict getdef [ct_last bob@example.com] has_history 0]
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j body -body "Q"
            j poll -ns urn:tacky:poll:0 { j question -body Q; j option -id 0 -body x; j option -id 1 -body y }
        }]
        $::_client conn feed [j message -type chat -id P2 -from bob@example.com/pc {
            j body -body "Q2"
            j replace -ns urn:xmpp:message-correct:0 -id P1
            j poll -ns urn:tacky:poll:0 { j question -body Q2; j option -id 0 -body x; j option -id 1 -body y }
        }]
        set c [dict getdef [ct_last bob@example.com] has_history 0]
        # The same poll with a new tally and the fallback marked whole keeps
        # none; the same poll beside words that are not its fallback is a
        # rewrite of what was said and keeps one (the audit of 2026-10-27 N6).
        $::_client conn feed [j message -type chat -id P3 -from bob@example.com/pc {
            j body -body "📊 Q2"
            j poll -ns urn:tacky:poll:0 { j question -body Q2; j option -id 0 -body x; j option -id 1 -body y }
        }]
        $::_client conn feed [j message -type chat -id P5 -from bob@example.com/pc {
            j body -body "Q2 tally: 1"
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:poll:0
            j replace -ns urn:xmpp:message-correct:0 -id P3
            j poll -ns urn:tacky:poll:0 { j question -body Q2; j option -id 0 -body x; j option -id 1 -body y
                j results -total 1 { j option -id 0 -voters 1 } }
        }]
        set d [dict getdef [ct_last bob@example.com] has_history 0]
        $::_client conn feed [j message -type chat -id P4 -from bob@example.com/pc {
            j body -body "I owe you nothing"
            j replace -ns urn:xmpp:message-correct:0 -id P3
            j poll -ns urn:tacky:poll:0 { j question -body Q2; j option -id 0 -body x; j option -id 1 -body y
                j results -total 2 { j option -id 0 -voters 2 } }
        }]
        set e [dict getdef [ct_last bob@example.com] has_history 0]
        list $a $b $c $d $e
    } -result {1 1 1 0 1}

test content-geoloc-venue-fields \
    {geoloc_parse keeps a venue's description, address parts and an http(s) page} \
    -body {
        set loc [geoloc_parse [j geoloc -ns http://jabber.org/protocol/geoloc {
            j lat -body 1; j lon -body 2
            j description -body Cafe; j street -body "Main St 1"; j locality -body Town
            j uri -body javascript:x
        }]]
        list [dict get $loc description] [dict get $loc street] [dict exists $loc uri]
    } -result {Cafe {Main St 1} 0}

# --- forwards ----------------------------------------------------------------------

test content-forward-carries-the-originals-id \
    {a forward of ours names the original's id on the inner message} \
    {*}$common -body {
        ct_plain bob@example.com
        ct_plain carol@example.com
        $::_client conn feed [j message -type chat -id ORIG1 -from bob@example.com/pc { j body -body hello }]
        set row [ct_last bob@example.com]
        $::_client conn clear
        tacky message forward -acc $acc -chat bob@example.com -timestamp [dict get $row timestamp] \
            -to carol@example.com
        set st [lindex [ct_written] end]
        list [xsearch $st forwarded -ns urn:xmpp:forward:0 message -get @id] \
             [xsearch $st forwarded -ns urn:xmpp:forward:0 message -get @from]
    } -result {ORIG1 bob@example.com}

test content-forward-from-a-name-alone \
    {a forward whose inner message has no from and a XEP-0172 nick shows that name as the author} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id F1 -from bob@example.com/pc {
            j body -body "↪ Forwarded from Channel (Ann)\n\nnews"
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 { j body -start 0 -end 33 }
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-10-26T10:00:00Z
                j message -type chat -id tg-9-5 {
                    j body -body news
                    j nick -ns http://jabber.org/protocol/nick -body "Channel (Ann)"
                }
            }
        }]
        set row [ct_last bob@example.com]
        list [dict get $row forward_author] [dict get $row forward_from] [dict get $row content body]
    } -result {{Channel (Ann)} {} news}

# --- XEP-0394 markup, read --------------------------------------------------------

test content-markup-0394-into-styled \
    {the desktop's XEP-0394 strong and emphasis spans (its attributes in the markup namespace) style the row's text} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id M1 -from bob@example.com/pc {
            j body -body "hello world"
            j markup -ns urn:xmpp:markup:0 {
                j span -ns urn:xmpp:markup:0 -start 0 -end 5 { j strong -ns urn:xmpp:markup:0 }
                j span -start 6 -end 11 { j emphasis }
            }
        }]
        set row [ct_last bob@example.com]
        list [lmap r [dict get [lindex [dict get $row styled] 0] runs] { list [dict get $r text] [dict get $r styles] }] \
             [dict exists $row spans]
    } -result {{{hello bold} {{ } {}} {world italic}} 0}

test content-markup-over-0393 \
    {XEP-0394 marks go over a XEP-0393 parse of plain lines} \
    -body {
        set b [styling::marked_blocks "a *b* c" "" 0 {{kind markup begin 6 end 7 styles strike}}]
        lmap r [dict get [lindex $b 0] runs] { list [dict get $r text] [dict get $r styles] [dict get $r marker] }
    } -result {{{a } {} 0} {* bold 1} {b bold 0} {* bold 1} {{ } {} 0} {c strike 0}}

test content-markup-bcode-block \
    {with no XEP-0393 directive, lines wholly in a bcode mark are a preformatted block} \
    -body {
        set b [styling::marked_blocks "intro\nx = 1\ny = 2" "" 0 {{kind bcode begin 6 end 17}}]
        list [lmap x $b { dict get $x kind }] [dict get [lindex $b 1] text]
    } -result {{plain pre} {x = 1
y = 2}}

# --- XEP-0012, asked ------------------------------------------------------------

test content-last-activity-asks-and-reads \
    {roster last_activity asks jabber:iq:last and answers seconds and status; an error reaches -onerror in words} \
    {*}$common -body {
        $::_client conn clear
        set ::la {}
        $::_client roster last_activity -jid 4711@gw.example.org \
            -command {apply {{r} { lappend ::la $r }}} -onerror {apply {{e} { lappend ::la err:$e }}}
        set q [lindex [$::_client conn get_written] end]
        $::_client iq feed [j iq -type result -id [xsearch $q -get @id] -from 4711@gw.example.org {
            j query -ns jabber:iq:last -seconds 903 -body "Gone fishing"
        }]
        $::_client conn clear
        $::_client roster last_activity -jid x@gw.example.org \
            -command {apply {{r} { lappend ::la $r }}} -onerror {apply {{e} { lappend ::la err }}}
        set q2 [lindex [$::_client conn get_written] end]
        $::_client iq feed [j iq -type error -id [xsearch $q2 -get @id] -from x@gw.example.org {
            j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [xsearch $q -get @to] [xsearch $q query -get ns] $::la
    } -result {4711@gw.example.org jabber:iq:last {{seconds 903 status {Gone fishing}} err}}

test content-styling-flatten-for-a-gateway \
    {styling::flatten takes the directives out and gives the styles as entities over the plain text} \
    -body {
        set f [styling::flatten "a *bold _both_* and `x`\n> quoted\n```py\ncode\n```"]
        list [dict get $f text] [dict get $f entities]
    } -result {{a bold both and x
quoted
code} {{type bold offset 2 length 9} {type italic offset 7 length 4} {type code offset 16 length 1} {type blockquote offset 18 length 6} {type pre offset 25 length 4 language py}}}

test content-styling-flatten-plain \
    {a body with no directive is itself with no entities} \
    -body { styling::flatten "2 + 2" } -result {text {2 + 2} entities {}}

test content-poll-encrypted-vote-has-words \
    {an encrypted vote carries its words as the body for a reader of OMEMO 0.3 alone; a received vote with words is still a vote, no row} \
    {*}$common -body {
        set p {question Lunch? options {Pizza Ramen} multiple 1}
        set a [::tacky_polls::VoteBody $p {0 1}]
        set b [::tacky_polls::VoteBody $p {}]
        $::_client conn feed [j message -type chat -id P5 -from bob@example.com/pc {
            j body -body "📊 Q"
            j poll -ns urn:tacky:poll:0 { j question -body Q; j option -id 0 -body x; j option -id 1 -body y }
        }]
        $::_client conn feed [j message -type chat -id V5 -from bob@example.com/pc {
            j body -body "📊 Voted: y (on: Q)"
            j vote -ns urn:tacky:poll:0 -poll P5 { j choice -body 1 }
            j fallback -ns urn:xmpp:fallback:0 -for urn:tacky:poll:0
        }]
        list $a $b [llength [ct_rows bob@example.com]] [dict get [ct_last bob@example.com] content poll counts]
    } -result [list "\U0001F4CA Voted: Pizza, Ramen (on: Lunch?)" "\U0001F4CA Withdrew my vote on: Lunch?" 1 {0 1}]
