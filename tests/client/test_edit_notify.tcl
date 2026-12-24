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

# bob's presence and our own, as the room sends them at a join.
proc en_presences {} {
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
}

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
    en_presences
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

# --- The room's disco#info still out; its archive ----------------------------
# On a new stream a correction with an occupant id waits for the room's
# disco#info (issue #102); a catch-up tells of the unread rows itself.

# The stream lost and a new one up, in the room again; its disco#info out.
proc en_rejoin {} {
    $::_client conn fire_interrupted "connection reset"
    $::_client conn fire_ready 0
    update
    $::_client muc join -jid $::ROOM -nick me
    en_presences
    update
}
# Its answer: as en_join's, and an archive (XEP-0313).
proc en_info {} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} {
                j feature -var $f
            }
        }
    }]
    update
}
proc en_query {} {
    set iq [tacky_room_query $::ROOM]
    if {$iq eq "" || [tacky_mam_answered $iq]} { return "" }
    return $iq
}
# bob's message $id in the room's archive, stamped now; $names as en_fix's.
proc en_archived {id body {extra {}} {names ""}} {
    set stamp [en_stamp]
    # The next one's stamp is a later one.
    after 2
    set node [j message -type groupchat -from $::ROOM/bob -id $id \
        "[list j stanza-id -ns urn:xmpp:sid:0 -id $id -by $::ROOM]
         $extra
         [if {$names ne ""} {list j replace -ns urn:xmpp:message-correct:0 -id $names}]
         [list j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob]
         [list j body -body $body]"]
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $node
        }
    }
}
# The room's catch-up: the pages it asks answered with $args in turn (the
# newest page first, then the walk from what we have), then nothing more;
# the account's own archive, which goes before the walk, empty; its read
# points in.
proc en_catchup {args} {
    set last [expr {[llength $args] - 1}]
    for {set i 0} {$i <= $last} {incr i} {
        set iq [en_query]
        if {$iq eq ""} { error "the room's archive was not asked for page $i" }
        tacky_mam_answer $iq [lindex $args $i] [expr {$i == $last ? "true" : "false"}]
        tacky_mam_until_quiet tacky_account_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
    }
    tacky_mam_until_quiet en_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
    $::_client bus publish message:<ReadPointsIn>
    update
}
# Rows from before this device's first connect alert no one: let these.
proc en_no_floor {} {
    [$::_client cget -owner] setting set -key notify_floor -value 1
}

foreach late {0 1} {
    test edit-notify-a-correction-that-waited-names-us-late$late "a correction that names us in a message read, [expr {$late ? {over an hour late, } : {}}]come before the room's disco#info answered on the new stream: a mention once it did, told and counted" \
        {*}$en_env -body {
            en_join
            en_say ev-m1 "the meeting is on monday"
            en_read "the meeting is on monday"
            en_rejoin
            if {$::late} { en_skew $HOUR }
            en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
            set waiting [en_tally]
            en_info
            list $waiting [en_flag "me the meeting is on monday"] [en_tally] $::en_alerts
        } -result {{0 0 0} mention {1 1 1} {{{me the meeting is on monday} 1 1 1}}}
}

test edit-notify-a-correction-that-waited-drops-the-mention {an unread message that named us, corrected to name nobody before the room's disco#info answered, is no mention once it did} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "me: the meeting is on monday" [en_mention]
        en_rejoin
        en_fix ev-e1 ev-m1 "the meeting is on monday"
        en_info
        list [en_tally] [dict exists [en_row "the meeting is on monday"] mentions]
    } -result {{1 0 0} 0}

foreach {mode muted alert} {mentions 1 {0 0 1} all 0 {0 0 1}} {
    test edit-notify-a-catchup-tells-a-corrected-message-once-$mode "a message and the correction that names us in it, both on a catch-up's page, are one alert, the message's ($mode)" \
        {*}$en_env -body {
            en_no_floor
            en_join
            if {!$::muted} { tacky notify set -acc $acc -chat $RCHAT -muted 0 }
            en_say ev-m0 "zero"
            en_read "zero"
            en_rejoin
            en_info
            en_catchup [list [en_archived ev-m1 "the meeting is on monday"] \
                [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]]
            list [en_tally] $::en_alerts
        } -result [list {1 1 0} [list [list "me the meeting is on monday" {*}$alert]]]

    test edit-notify-a-correction-on-an-earlier-page-$mode "a catch-up that reads the correction that names us on its first page, the newest, and its message on the walk after it: one row, one alert, a mention ($mode)" \
        {*}$en_env -body {
            en_no_floor
            en_join
            if {!$::muted} { tacky notify set -acc $acc -chat $RCHAT -muted 0 }
            en_say ev-m0 "zero"
            en_read "zero"
            en_rejoin
            en_info
            set m [en_archived ev-m1 "the meeting is on monday"]
            set e [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]
            en_catchup [list $e] [list $m $e]
            list [lmap r [en_rows] { dict get $r content body }] [en_tally] $::en_alerts
        } -result [list {zero {me the meeting is on monday}} {1 1 0} [list [list "me the meeting is on monday" {*}$alert]]]

    test edit-notify-a-live-edit-told-is-not-told-again-$mode "a correction of an unread message told live is not told again by the next stream's catch-up ($mode)" \
        {*}$en_env -body {
            en_no_floor
            en_join
            if {!$::muted} { tacky notify set -acc $acc -chat $RCHAT -muted 0 }
            en_say ev-m1 "the meeting is on monday"
            set ::en_alerts {}
            en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
            # Past the burst of corrections one alert stands for.
            en_skew [expr {6 * 60000}]
            en_rejoin
            en_info
            en_catchup [list [en_archived ev-m2 "other"]]
            lsearch -all -inline -index 0 $::en_alerts "me *"
        } -result {{{me the meeting is on monday} 1 1 1}}
}

test edit-notify-a-correction-before-the-page-paged-back {a room's newest page holds the correction that names us and the page the view pages back into its message: a mention, counted; paging back alerts no one, the next catch-up once} \
    {*}$en_env -body {
        en_no_floor
        en_join
        en_rejoin
        en_info
        set m [en_archived ev-m1 "the meeting is on monday"]
        set e [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]
        tacky_mam_answer [en_query] [list $e [en_archived ev-m2 "other"]] false
        tacky_mam_until_quiet en_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
        set before [en_tally]
        tacky message history -acc $acc -chat $RCHAT -limit 10 \
            -before [dict get [en_row "other"] timestamp] -command {apply {{r} {}}}
        update
        tacky_mam_answer [en_query] [list $m] true
        set paged [list [lmap r [en_rows] { dict get $r content body }] [en_tally] $::en_alerts]
        for {set n 0} {$n < 2} {incr n} {
            en_rejoin
            en_info
            en_catchup {}
        }
        list $before $paged $::en_alerts
    } -result {{1 0 0} {{{me the meeting is on monday} other} {2 1 0} {}} {{{me the meeting is on monday} 0 0 1}}}

test edit-notify-a-catchup-tells-the-edit-of-a-message-passed {a message told already, still unread, corrected while we were away to name us: the catch-up tells it once, as the edit it is} \
    {*}$en_env -body {
        en_no_floor
        en_join
        tacky notify set -acc $acc -chat $RCHAT -muted 0
        en_say ev-m1 "the meeting is on monday"
        en_say ev-m2 "other"
        set ::en_alerts {}
        en_rejoin
        en_info
        en_catchup [list [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]]
        set once $::en_alerts
        en_rejoin
        en_info
        en_catchup {}
        list $once [expr {$::en_alerts eq $once}]
    } -result {{{{me the meeting is on monday} 1 1 1}} 1}

# --- A correction that says less than the message ----------------------------

test edit-notify-a-typo-fixed-with-no-markup {many clients correct with the words and <replace/> alone: an unread message that named us still does while the words of the mention stand, the row's mentions moved with them} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "me come here" [en_mention]
        set before [en_tally]
        en_fix ev-e1 ev-m1 "hey me come here!"
        set m [lindex [dict get [en_row "hey me come here!"] mentions] 0]
        set moved [list [en_tally] [dict get $m begin] [dict get $m end]]
        en_fix ev-e2 ev-m1 "hey men, come here!"
        list $before $moved [en_tally] [dict exists [en_row "hey men, come here!"] mentions]
    } -result {{1 1 0} {{1 1 0} 4 6} {1 0 0} 0}

test edit-notify-a-correction-that-names-another {a correction that marks its mentions is taken at its word: ours is gone though the words stand} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "me and bob" [en_mention]
        en_fix ev-e1 ev-m1 "me and bob!" [list j reference -ns urn:xmpp:reference:0 \
            -type mention -begin 7 -end 10 -uri xmpp:$ROOM/bob]
        list [en_tally] [lmap m [dict get [en_row "me and bob!"] mentions] { dict get $m uri }]
    } -result {{1 0 0} xmpp:room@muc.example.com/bob}

test edit-notify-a-correction-that-leaves-out-the-reply {a reply to us corrected with no <reply/> is a reply to us still, and one corrected with it again is no news} \
    {*}$en_env -body {
        en_join
        en_own ev-a1 "who brings the cake?"
        set quote "> me:\n> who brings the cake?\n"
        en_say ev-r1 "${quote}I do" [en_reply_to ev-a1 $quote]
        set tallies [list [en_tally]]
        set ::en_alerts {}
        en_fix ev-e1 ev-r1 "I do!"
        lappend tallies [en_tally]
        en_fix ev-e2 ev-r1 "${quote}I do!!" [en_reply_to ev-a1 $quote]
        lappend tallies [en_tally]
        list $tallies $::en_alerts
    } -result {{{1 1 0} {1 1 0} {1 1 0}} {}}

# --- Named, then not ---------------------------------------------------------

test edit-notify-named-then-not-is-read-again {a message read, corrected to name us and then back to what was read: no mention, and nothing left to read} \
    {*}$en_env -body {
        en_join
        en_say ev-m1 "the meeting is on monday"
        en_read "the meeting is on monday"
        en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
        set named [en_tally]
        en_fix ev-e2 ev-m1 "the meeting is on monday"
        list $named [en_flag "the meeting is on monday"] [en_tally] [en_entry] [llength $::en_alerts]
    } -result {{1 1 1} - {0 0 0} {0 0 0} 1}

test edit-notify-named-then-not-but-rewritten {a message read, corrected to name us and then to name nobody with other words than were read: unread again as `changed`, over an hour later as `late`, and no mention} \
    {*}$en_env -body {
        en_join
        foreach n {1 2} {
            en_say ev-m$n "meeting $n is on monday"
            en_read "meeting $n is on monday"
            en_fix ev-a$n ev-m$n "me meeting $n is on monday" [en_mention]
        }
        en_fix ev-b1 ev-m1 "meeting 1 is not on monday"
        en_skew $HOUR
        en_fix ev-b2 ev-m2 "meeting 2 is on monday"
        list [en_flag "meeting 1 is not on monday"] [en_flag "meeting 2 is on monday"] [en_tally] [en_entry]
    } -result {changed late {2 0 2} {2 0 2}}

# --- The re-review -------------------------------------------------------------

test edit-notify-a-correction-that-waited-past-the-catchup {a correction on the room's page that waits for its disco#info is applied after the catch-up ended: told then, once, not at the next catch-up nor again there} \
    {*}$en_env -body {
        en_no_floor
        en_join
        en_say ev-m0 "zero"
        en_read "zero"
        en_say ev-m1 "the meeting is on monday"
        en_say ev-m2 "me look" [en_mention]
        set ::en_alerts {}
        en_rejoin
        en_catchup [list [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]]
        set waiting $::en_alerts
        en_info
        set told $::en_alerts
        en_rejoin
        en_info
        en_catchup {}
        list $waiting $told [expr {$::en_alerts eq $told}] [en_tally]
    } -result {{} {{{me the meeting is on monday} 1 1 1}} 1 {2 2 0}}

test edit-notify-a-correction-that-waited-into-the-catchup {the disco#info answered while the room's catch-up is still to end: one alert all the same} \
    {*}$en_env -body {
        en_no_floor
        en_join
        en_say ev-m1 "the meeting is on monday"
        en_say ev-m2 "me look" [en_mention]
        set ::en_alerts {}
        en_rejoin
        en_fix ev-e1 ev-m1 "me the meeting is on monday" [en_mention]
        en_info
        en_catchup [list [en_archived ev-e1 "me the meeting is on monday" [en_mention] ev-m1]]
        lsearch -all -inline -index 0 $::en_alerts "me the*"
    } -result {{{me the meeting is on monday} 1 1 1}}

foreach {to fixed extra alerts} {
    named "me the meeting is on monday" 1 {{{me the meeting is on monday} 0 0 1}}
    plain "the meeting is on tuesday" 0 {{{the meeting is on tuesday} 0 0 0}}
} {
    test edit-notify-corrected-before-its-alert-$to "a live message of a room on every message, corrected ($to) while its alert waits out notify_delay_ms, is one alert, of the message as it is then" \
        {*}$en_env -body {
            en_join
            tacky notify set -acc $acc -chat $RCHAT -muted 0
            [$::_client cget -owner] setting set -key notify_delay_ms -value 60
            en_say ev-m1 "the meeting is on monday"
            en_fix ev-e1 ev-m1 $::fixed [if {$::extra} {en_mention}]
            set early $::en_alerts
            after 200 {set ::en_waited 1}
            vwait ::en_waited
            list $early $::en_alerts
        } -result [list {} $alerts]
}

test edit-notify-unnamed-before-its-alert {a mention's alert still waiting when a correction names us no more is not told in a room on mentions only} \
    {*}$en_env -body {
        en_join
        [$::_client cget -owner] setting set -key notify_delay_ms -value 60
        en_say ev-m1 "me come here" [en_mention]
        en_fix ev-e1 ev-m1 "all come here"
        after 200 {set ::en_waited 1}
        vwait ::en_waited
        set ::en_alerts
    } -result {}

test edit-notify-a-reply-added-stays {a correction that makes the message a reply to ours makes the row that reply, so a typo fixed after it with no <reply/> is still a mention} \
    {*}$en_env -body {
        en_join
        en_own ev-a1 "who brings the cake?"
        en_say ev-m1 "I do"
        set quote "> me:\n> who brings the cake?\n"
        en_fix ev-e1 ev-m1 "${quote}I do!" [en_reply_to ev-a1 $quote]
        set out [list [en_tally]]
        en_fix ev-e2 ev-m1 "I do!!"
        set row [en_row "I do!!"]
        lappend out [en_tally] [dict getdef $row reply_id -] [dict getdef $row reply_body -] \
            [dict getdef $row reply_fallback -] [llength $::en_alerts]
    } -result {{1 1 0} {1 1 0} ev-a1 {who brings the cake?} 1 1}

cleanupTests
