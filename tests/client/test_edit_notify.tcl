# A room's XEP-0308 correction and the reader's attention (docs/corrections.md,
# app issue #287): a correction tells the reader only of what newly concerns
# them. In a room left to tell mentions only (a room's default) a correction
# that names us where the message did not, or turns it into a reply to ours,
# is told as a mention and counted among the mentions; any other is not told
# and is no mention, however late or much it changes. A room on every message
# tells it quietly; a silenced one tells nothing. A correction whose message
# is not here is never told and counts nowhere.
#
# The stanzas are shaped as a Matrix gateway relays a Matrix edit (matridge
# 0.x, captured 2026-12-21): the room's stanza-id is the Matrix event id, the
# correction has one of its own and names the message's in <replace/>, the
# room stamps every message with a <delay/> of its own, and a reply to us
# carries XEP-0461 with its quote marked as XEP-0428 fallback.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ROOM room@muc.example.com
set RCHAT room@muc.example.com?join

set ::en_skew 0
proc en_skew {ms} {
    tacky::clock shift [expr {$ms - $::en_skew}]
    set ::en_skew $ms
}

set en_env [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    set ::en_alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        lappend ::en_alerts [list [dict get $ev -body] [dict getdef $ev -edited 0] \
            [dict getdef $ev -quiet 0] [dict getdef $ev -mention 0]]
    }}}
} -extra-cleanup {
    en_skew 0
    unset -nocomplain ::en_alerts
}]

# Join the room as `me` with occupant id occ-me; the room vouches for ids.
proc en_join {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client muc join -jid $::ROOM -nick me
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} {
                j feature -var $f
            }
        }
    }]
    $::_client conn feed [j presence -from $::ROOM/bob {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
    }]
    $::_client conn feed [j presence -from $::ROOM/me {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid user@test.example.com/res
            j status -code 110
        }
    }]
    $::_client omemo set_enabled -jid $::ROOM -value 0
    set ::en_alerts {}
}

# The room's own stamp of now, as the gateway puts on each message.
proc en_stamp {} {
    set us [tacky::clock microseconds]
    return [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$us % 1000000}]]Z
}

# bob's message $id (its stanza-id the same, as the gateway's event id). $extra
# is a script of more children, its values in it already.
proc en_say {id body {extra {}}} {
    $::_client conn feed [j message -type groupchat -from $::ROOM/bob -id $id \
        "[list j stanza-id -ns urn:xmpp:sid:0 -id $id -by $::ROOM]
         [list j delay -ns urn:xmpp:delay -stamp [en_stamp] -from $::ROOM]
         $extra
         [list j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob]
         [list j body -body $body]"]
}
# bob's correction $id of the message $names.
proc en_fix {id names body {extra {}}} {
    en_say $id $body "$extra
        [list j replace -ns urn:xmpp:message-correct:0 -id $names]"
}
# A XEP-0461 reply to our message $to, its quote marked as the fallback.
proc en_reply_to {to quote} {
    set n [string length $quote]
    return "[list j reply -ns urn:xmpp:reply:0 -id $to -to $::ROOM/me]
        [list j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 [list j body -start 0 -end $n]]"
}
# A XEP-0372 mention of us over the text's first two characters.
proc en_mention {} {
    list j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 2 -uri xmpp:$::ROOM/me
}
# Our own message, reflected by the room under the stanza-id $sid.
proc en_own {sid body} {
    tacky message send -acc $::acc -chat $::RCHAT -body $body
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::ROOM} { set last $st }
    }
    dict set last attrs from $::ROOM/me
    dict unset last attrs to
    dict lappend last children [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me]
    dict lappend last children [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM]
    $::_client conn feed $last
}

proc en_rows {} {
    dict get [$::_client message messagestore get latest $::RCHAT] messages
}
proc en_row {body} {
    foreach m [en_rows] {
        if {[dict getdef [dict getdef $m content {}] body ""] eq $body} { return $m }
    }
    error "no row \"$body\""
}
proc en_read {body} {
    $::_client message mark_own_read -chat $::RCHAT -id [dict get [en_row $body] id]
    set ::en_alerts {}
}
proc en_flag {body} { dict getdef [en_row $body] unread_again - }
# {unread mentions again} as the store counts them, and as the chat list does.
proc en_tally {} {
    set t [$::_client message messagestore unreadTally $::RCHAT]
    list [dict get $t unread] [dict get $t mentions] [dict get $t again]
}
proc en_entry {} {
    foreach e [tacky chatlist get -acc $::acc] {
        if {[dict get $e jid] eq $::RCHAT} {
            return [list [dict get $e unread] [dict get $e unread_mentions] [dict get $e unread_again]]
        }
    }
    return none
}
proc en_edited_alerts {} {
    lmap a $::en_alerts { if {![lindex $a 1]} continue; set a }
}
set HOUR [expr {61 * 60000}]

# --- Mentions only (a room's default) ---------------------------------------

test edit-notify-a-late-unrelated-correction-is-no-mention {in a room left to tell mentions only, bob's correction of his own message read an hour ago, naming nobody, is told of not at all and is no mention: the row is unread again (late), counted unread, never among the mentions} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "the meeting is on monday"
        en_read "the meeting is on monday"
        en_skew $HOUR
        en_fix ev-e1 ev-m1 "the meeting is on tuesday"
        list [llength [en_rows]] [en_flag "the meeting is on tuesday"] [en_tally] [en_entry] $::en_alerts
    } -result {1 late {1 0 1} {1 0 1} {}}

test edit-notify-a-rewrite-is-no-mention {a rewrite within the hour (another number) in a room on mentions only: unread again (changed), no alert, no mention} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "we meet at 5"
        en_read "we meet at 5"
        en_fix ev-e1 ev-m1 "we meet at 6"
        list [en_flag "we meet at 6"] [en_tally] $::en_alerts
    } -result {changed {1 0 1} {}}

test edit-notify-a-late-correction-of-a-reply-to-us-is-not-news {bob's reply to our message, read, corrected an hour later, still a reply to us: nothing newly concerns us, so no alert and no mention; the row is unread again (late)} \
    {*}$en_env -body {
        en_join
        en_own ev-a1 "who brings the cake?"
        set quote "> me:\n> who brings the cake?\n"
        en_say ev-r1 "${quote}I do" [en_reply_to ev-a1 $quote]
        set mentioned [dict get [en_row "I do"] mentions_me]
        en_read "I do"
        en_skew $HOUR
        en_fix ev-e1 ev-r1 "${quote}I do, at 5" [en_reply_to ev-a1 $quote]
        list $mentioned [en_flag "I do, at 5"] [en_tally] $::en_alerts
    } -result {1 late {1 0 1} {}}

test edit-notify-a-correction-that-names-us-now-is-a-mention {a correction that adds a mention of us to a message read (words added at the end, no rewrite) is told as a mention, quietly, and counted among the mentions; the row is unread again as `mention` and names us} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "the meeting is on monday"
        en_read "the meeting is on monday"
        en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
        set m [en_row "me the meeting is on monday"]
        list [dict get $m unread_again] [dict get $m mentions_me] [en_tally] [en_entry] $::en_alerts
    } -result {mention 1 {1 1 1} {1 1 1} {{{me the meeting is on monday} 1 1 1}}}

test edit-notify-a-correction-that-makes-it-a-reply-to-us-is-a-mention {a correction that turns bob's message, read, into a reply to ours is told as a mention} \
    {*}$en_env -body {
        en_join
        en_own ev-a1 "who brings the cake?"
        en_say ev-m1 "I do"
        en_read "I do"
        set quote "> me:\n> who brings the cake?\n"
        en_fix ev-e1 ev-m1 "${quote}I do!" [en_reply_to ev-a1 $quote]
        list [en_flag "I do!"] [en_tally] [en_edited_alerts]
    } -result {mention {1 1 1} {{{I do!} 1 1 1}}}

test edit-notify-a-correction-that-names-us-again-is-not-news {a message that named us, read, corrected late still naming us: no alert, no mention; unread again (late)} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "me: the meeting is on monday" [en_mention]
        en_read "me: the meeting is on monday"
        en_skew $HOUR
        en_fix ev-e1 ev-m1 "me: the meeting is on tuesday" [en_mention]
        list [en_flag "me: the meeting is on tuesday"] [en_tally] $::en_alerts
    } -result {late {1 0 1} {}}

test edit-notify-an-unread-message-corrected-to-name-us {a message still unread, which told nothing in a room on mentions only, corrected to name us: told as a mention now and counted among the mentions; no unread-again mark (it is unread)} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "the meeting is on monday"
        set before $::en_alerts
        en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
        list $before [en_flag "me the meeting is on monday"] [en_tally] [en_entry] [en_edited_alerts]
    } -result {{} - {1 1 0} {1 1 0} {{{me the meeting is on monday} 1 1 1}}}

test edit-notify-a-correction-that-drops-the-mention {an unread message that named us, corrected to name nobody, is no longer among the mentions} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "me: the meeting is on monday" [en_mention]
        set before [en_tally]
        en_fix ev-e1 ev-m1 "the meeting is on monday, all"
        list $before [en_tally] [en_entry] [en_edited_alerts]
    } -result {{1 1 0} {1 0 0} {1 0 0} {}}

test edit-notify-a-correction-of-a-message-not-here {a correction whose message this device never had (older than its history) is never a message, never told and counts nowhere} \
    {*}$en_env -body {
        en_join
        en_say ev-m2 "something else"
        en_read "something else"
        en_skew $HOUR
        en_fix ev-e1 ev-old "me the meeting is on tuesday" [en_mention]
        list [llength [en_rows]] [en_tally] [en_entry] $::en_alerts
    } -result {1 {0 0 0} {0 0 0} {}}

# --- Every message; silenced -------------------------------------------------

test edit-notify-a-room-on-every-message-tells-it-quietly {a room set to tell every message tells a late unrelated correction once, quietly, and not as a mention} \
    {*}$en_env -body {
        en_join
        tacky notify set -acc $acc -chat $RCHAT -muted 0
        en_say ev-m1 "the meeting is on monday"
        en_read "the meeting is on monday"
        en_skew $HOUR
        en_fix ev-e1 ev-m1 "the meeting is on tuesday"
        list [en_tally] [en_edited_alerts]
    } -result {{1 0 1} {{{the meeting is on tuesday} 1 1 0}}}

test edit-notify-a-silenced-room-tells-nothing {a room silenced (no mentions through) tells nothing, not even a correction that names us; the counts are as ever} \
    {*}$en_env -body {
        en_join
        tacky notify set -acc $acc -chat $RCHAT -muted 1 -mentions 0
        en_say ev-m1 "the meeting is on monday"
        en_read "the meeting is on monday"
        en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
        list [en_flag "me the meeting is on monday"] [en_tally] $::en_alerts
    } -result {mention {1 1 1} {}}

cleanupTests
