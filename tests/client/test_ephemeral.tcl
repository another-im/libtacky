# Tests for XEP-0466 Ephemeral Messages (ephemeral.tcl, with message.tcl
# Classify and WriteOrFail and messagestore's expiry): the timer set and
# negotiated, the newest message naming one deciding it (the peer, a room,
# our other devices), the element on our sends, the countdowns (ours from
# the send, received ones from the display), the rows' end obeying
# preserve_history (on: retracted, kept as history; off: deleted), and what
# is not stored at all.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set NS_EPH urn:xmpp:ephemeral:0

set eph_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client omemo set_enabled -jid 42@tg.example.com -value 0
    $::_client conn clear
    set ::eph_events {}
    tacky listen -tag eph1 ephemeral <TimerChanged> {apply {{ev} {
        lappend ::eph_events [list timer [dict get $ev -jid] [dict get $ev -seconds] [dict get $ev -by]]
    }}}
    tacky listen -tag eph2 message <Expired> {apply {{ev} {
        lappend ::eph_events [list expired [dict get $ev -jid] [dict get $ev -id] [dict get $ev -timestamp]]
    }}}
    tacky listen -tag eph4 message <Retracted> {apply {{ev} {
        lappend ::eph_events [list retracted [dict get $ev -jid] [dict get $ev -timestamp]]
    }}}
    tacky listen -tag eph3 message <Edited> {apply {{ev} {
        lappend ::eph_events [list edited [dict get $ev -jid] [dict get [dict get $ev -message] timestamp]]
    }}}
}]

proc eph_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc eph_messages {chat} {
    lmap r [eph_rows $chat] { if {[dict get $r content type] ne "text"} continue; set r }
}
proc eph_notices {chat} {
    lmap r [eph_rows $chat] {
        if {[dict get $r content type] ne "ephemeral_timer"} continue
        list [dict get $r content seconds] [dict get $r content by] [dict get $r content own] \
            [dict get $r content body]
    }
}
# The message stanzas written since the last clear.
proc eph_written {} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }
}
proc eph_db {} { [$::_client message messagestore cget -store] db }

# A peer's live chat message, with a timer when $timer is not "".
proc eph_from_alice {id body timer {resource phone}} {
    $::_client conn feed [j message -type chat -id $id -from alice@example.com/$resource \
            -to user@test.example.com/res {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        if {$body ne ""} { j body -body $body }
        if {$timer ne ""} { j ephemeral -ns $::NS_EPH -timer $timer }
        if {$body eq ""} { j store -ns urn:xmpp:hints }
    }]
    update
}

# A carbon of a message our other device sent to alice, stamped $stamp
# (ISO) on the wrapper when not "".
proc eph_sent_carbon {id body timer {stamp ""} {from user@test.example.com}} {
    $::_client conn feed [j message -from $from -to user@test.example.com/res {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id $id -from user@test.example.com/pc -to alice@example.com {
                    j origin-id -ns urn:xmpp:sid:0 -id $id
                    if {$body ne ""} { j body -body $body }
                    if {$timer ne ""} { j ephemeral -ns $::NS_EPH -timer $timer }
                }
            }
        }
        if {$stamp ne ""} { j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp }
    }]
    update
}

test ephemeral-set-timer-sends-the-implicit-negotiation \
    {set_timer sends a bodiless chat message with <ephemeral timer/>, an origin-id and <store/>, and answers its id} \
    {*}$eph_common -body {
        set id [tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 86400]
        set m [lindex [eph_written] end]
        list [xsearch $m -get @to] [xsearch $m -get @type] \
            [xsearch $m ephemeral -ns $::NS_EPH -get @timer] \
            [llength [xsearch $m body]] [llength [xsearch $m store -ns urn:xmpp:hints]] \
            [expr {[xsearch $m origin-id -ns urn:xmpp:sid:0 -get @id] eq $id}] \
            [expr {[xsearch $m -get @id] eq $id}]
    } -result {alice@example.com chat 86400 0 1 1 1}

test ephemeral-set-timer-is-the-chats-timer-with-a-notice-and-an-event \
    {after set_timer get_timer answers it, a notice row says we set it, and <TimerChanged> names our bare JID} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid Alice@Example.com -seconds 86400
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] \
            [eph_notices alice@example.com] $::eph_events
    } -result {86400 {{86400 user@test.example.com 1 {You set disappearing messages to 1 day}}} {{timer alice@example.com 86400 user@test.example.com}}}

test ephemeral-the-same-timer-again-is-sent-but-no-second-notice \
    {setting the timer the chat already has sends the negotiation again but writes no notice and emits no event} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 3600
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 3600
        list [llength [eph_written]] [llength [eph_notices alice@example.com]] [llength $::eph_events]
    } -result {2 1 1}

test ephemeral-off-sends-timer-zero \
    {turning the timer off sends timer='0', and the notice says it is off} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 60
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 0
        list [xsearch [lindex [eph_written] end] ephemeral -ns $::NS_EPH -get @timer] \
            [tacky ephemeral get_timer -acc $acc -jid alice@example.com] \
            [lindex [eph_notices alice@example.com] end 3]
    } -result {0 0 {You turned disappearing messages off}}

test ephemeral-set-timer-refuses-what-is-no-unsigned-int \
    {a negative timer, one past xs:unsignedInt or not a number is an error, and nothing is sent or changed} \
    {*}$eph_common -body {
        set codes {}
        foreach s {-1 4294967296 soon} {
            lappend codes [catch {tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds $s}]
        }
        list $codes [llength [eph_written]] [tacky ephemeral get_timer -acc $acc -jid alice@example.com]
    } -result {{1 1 1} 0 0}

test ephemeral-a-send-carries-the-timer-and-counts-down-from-the-send \
    {a message sent while the timer runs carries <ephemeral timer/> outside the body, and its row has ttl and expires_at = its stamp + ttl} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 600
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "gone soon"
        set m [lindex [eph_written] end]
        set row [lindex [eph_messages alice@example.com] end]
        list [xsearch $m body -get body] [xsearch $m ephemeral -ns $::NS_EPH -get @timer] \
            [dict get $row ttl] [expr {[dict get $row expires_at] - [dict get $row timestamp]}]
    } -result {{gone soon} 600 600 600000000}

test ephemeral-a-send-with-the-timer-off-carries-nothing \
    {with no timer a send carries no <ephemeral/> and its row has no ttl or expires_at} \
    {*}$eph_common -body {
        tacky message send -acc $acc -chat alice@example.com -body plain
        set row [lindex [eph_messages alice@example.com] end]
        list [llength [xsearch [lindex [eph_written] end] ephemeral -ns $::NS_EPH]] \
            [dict exists $row ttl] [dict exists $row expires_at]
    } -result {0 0 0}

test ephemeral-the-peers-negotiation-sets-the-timer \
    {a bodiless message from the peer with <ephemeral timer/> sets the chat's timer, as a notice naming them, and stores no message} \
    {*}$eph_common -body {
        eph_from_alice n1 "" 432000
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] \
            [eph_notices alice@example.com] [llength [eph_messages alice@example.com]] $::eph_events
    } -result {432000 {{432000 alice@example.com 0 {alice@example.com set disappearing messages to 5 days}}} 0 {{timer alice@example.com 432000 alice@example.com}}}

test ephemeral-a-peers-message-with-another-timer-changes-it \
    {a body message carrying a timer other than the chat's changes the chat's timer too (XEP-0466 4.1)} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 604800
        eph_from_alice m1 "I see you changed the settings slightly..." 432000
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] \
            [dict get [lindex [eph_messages alice@example.com] end] ttl]
    } -result {432000 432000}

test ephemeral-a-message-without-the-element-changes-nothing \
    {a message with no <ephemeral/> (a client without the XEP) leaves the timer as it was and is no ephemeral row} \
    {*}$eph_common -body {
        eph_from_alice n1 "" 3600
        eph_from_alice m2 "plain words" ""
        set row [lindex [eph_messages alice@example.com] end]
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] [dict exists $row ttl]
    } -result {3600 0}

test ephemeral-an-older-message-does-not-turn-the-timer-back \
    {a message naming a timer that is older than the one that set it (the archive's page walked back) changes nothing} \
    {*}$eph_common -body {
        eph_from_alice n1 "" 3600
        set old [j message -type chat -id old1 -from alice@example.com/phone {
            j ephemeral -ns $::NS_EPH -timer 60
        }]
        $::_client ephemeral Observe alice@example.com $old [ParseTimestamp 2024-01-01T00:00:00Z]
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] [llength [eph_notices alice@example.com]]
    } -result {3600 1}

test ephemeral-our-other-devices-change-is-ours \
    {a negotiation our other device sent (a carbon) sets the timer here, the notice ours} \
    {*}$eph_common -body {
        eph_sent_carbon c1 "" 86400
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] \
            [eph_notices alice@example.com] $::eph_events
    } -result {86400 {{86400 user@test.example.com 1 {You set disappearing messages to 1 day}}} {{timer alice@example.com 86400 user@test.example.com}}}

test ephemeral-a-forged-carbon-changes-nothing \
    {a sent carbon from someone not our account is no carbon: alice's chat's timer stays off} \
    {*}$eph_common -body {
        eph_sent_carbon f1 "" 60 "" mallory@evil.example
        list [tacky ephemeral get_timer -acc $acc -jid alice@example.com] [llength $::eph_events]
    } -result {0 0}

test ephemeral-a-received-message-counts-down-once-displayed \
    {a peer's message under a timer has ttl and no expires_at until it is displayed; our read point passing it (mark_own_read) starts it and the row comes again as <Edited>} \
    {*}$eph_common -body {
        eph_from_alice m1 "read me" 300
        set row [lindex [eph_messages alice@example.com] end]
        set ts [dict get $row timestamp]
        set before [list [dict get $row ttl] [dict exists $row expires_at]]
        set t0 [clock microseconds]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set row [lindex [eph_messages alice@example.com] end]
        set d [expr {[dict get $row expires_at] - $t0}]
        list $before [expr {$d >= 300000000 && $d < 302000000}] \
            [expr {[list edited alice@example.com $ts] in $::eph_events}]
    } -result {{300 0} 1 1}

test ephemeral-our-sent-carbon-counts-down-from-its-stamp \
    {our own message from another device carries its timer and counts down from its stamp, not from a display} \
    {*}$eph_common -body {
        eph_sent_carbon c2 "from the desktop" 3600
        set row [lindex [eph_messages alice@example.com] end]
        list [dict get $row is_outgoing] [dict get $row ttl] \
            [expr {[dict get $row expires_at] - [dict get $row timestamp]}]
    } -result {1 3600 3600000000}

test ephemeral-an-expired-copy-is-not-stored \
    {with preserve_history off a copy of a message whose time ended before it is stored (ours, or one read already: the archive's copy of one long gone) is not stored} \
    {*}$eph_common -body {
        tacky setting set -key preserve_history -value 0
        set old [ParseTimestamp 2024-01-01T00:00:00Z]
        set ms [list $::_client message messagestore]
        {*}$ms markOwnRead alice@example.com [expr {$old + 10}]
        set r [{*}$ms store [list \
            [dict create timestamp $old chat_jid alice@example.com from_jid user@test.example.com/pc \
                own_id o1 body "ours, long gone" eph_ttl 60] \
            [dict create timestamp [expr {$old + 5}] chat_jid alice@example.com \
                from_jid alice@example.com/phone body "read, long gone" eph_ttl 60] \
            [dict create timestamp [expr {$old + 20}] chat_jid alice@example.com \
                from_jid alice@example.com/phone body "unread, waits" eph_ttl 60]]]
        list [llength [dict get $r inserted]] [lmap m [eph_messages alice@example.com] { dict get $m content body }]
    } -result {1 {{unread, waits}}}

test ephemeral-an-expired-copy-is-kept-retracted-with-preserve-history \
    {with preserve_history on (the default) a copy whose time ended before it came is stored and retracted at once by the sweep, what it said kept as its history (the user's ruling of 2026-10-27)} \
    {*}$eph_common -body {
        set old [ParseTimestamp 2024-01-01T00:00:00Z]
        set ms [list $::_client message messagestore]
        set r [{*}$ms store [list \
            [dict create timestamp $old chat_jid alice@example.com from_jid user@test.example.com/pc \
                own_id o1 body "ours, long gone" eph_ttl 60]]]
        set ts [lindex [dict get $r inserted] 0]
        $::_client ephemeral Sweep
        set m [lindex [eph_rows alice@example.com] end]
        list [llength [dict get $r inserted]] [dict get $m retracted] [dict get $m ttl] \
            [lmap v [{*}$ms revisions alice@example.com $ts] { list [dict get $v kind] [dict get $v body] }]
    } -result {1 1 60 {{original {ours, long gone}} {retract {}}}}

test ephemeral-the-sweep-keeps-the-row-with-preserve-history \
    {with preserve_history on (the default) the row is retracted at its end, not deleted: its words, its edit and its reactions kept, the retraction last, its ttl and expires_at still on it, and <Retracted> names it (the user's ruling of 2026-10-27)} \
    {*}$eph_common -body {
        eph_from_alice m1 "edit me" 300
        set ts [dict get [lindex [eph_messages alice@example.com] end] timestamp]
        $::_client conn feed [j message -type chat -id m1e -from alice@example.com/phone {
            j body -body "edited"
            j replace -ns urn:xmpp:message-correct:0 -id m1
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
        }]
        update
        set db [eph_db]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        $db eval {UPDATE chat_message SET eph_expires = 1 WHERE eph_ttl != 0}
        $::_client ephemeral Sweep
        set m [lindex [eph_rows alice@example.com] end]
        set again [$::_client message messagestore ephemeralNext]
        list [dict get $m retracted] [dict get $m ttl] [dict get $m expires_at] \
            [lmap v [$::_client message messagestore revisions alice@example.com $ts] { list [dict get $v kind] [dict get $v body] }] \
            [$db onecolumn {SELECT count(*) FROM message_reaction}] \
            [expr {[list retracted alice@example.com $ts] in $::eph_events}] \
            [lsearch -index 0 $::eph_events expired] $again
    } -result {1 300 1 {{original {edit me}} {edit edited} {retract {}}} 1 1 -1 {}}

test ephemeral-the-sweep-deletes-the-row-with-what-names-it \
    {with preserve_history off the row goes at its end with its revisions and reactions, and <Expired> names it} \
    {*}$eph_common -body {
        eph_from_alice m1 "edit me" 300
        set ts [dict get [lindex [eph_messages alice@example.com] end] timestamp]
        $::_client conn feed [j message -type chat -id m1e -from alice@example.com/phone {
            j body -body "edited"
            j replace -ns urn:xmpp:message-correct:0 -id m1
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
        }]
        update
        set db [eph_db]
        set before [list [$db onecolumn {SELECT count(*) FROM message_revision}] \
            [$db onecolumn {SELECT count(*) FROM message_reaction}]]
        # Turned off, the kept revisions go at once (purgeKept): counted
        # first, with it on.
        tacky setting set -key preserve_history -value 0
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        $db eval {UPDATE chat_message SET eph_expires = 1 WHERE eph_ttl != 0}
        $::_client ephemeral Sweep
        list $before [llength [eph_messages alice@example.com]] \
            [$db onecolumn {SELECT count(*) FROM message_revision}] \
            [$db onecolumn {SELECT count(*) FROM message_reaction}] \
            [expr {[lsearch -inline -index 0 $::eph_events expired] eq [list expired alice@example.com m1 $ts]}]
    } -result {{2 1} 0 0 0 1}

test ephemeral-an-expired-tail-leaves-the-chat-list-preview \
    {with preserve_history off a chat whose newest message expires comes again as chatlist <Item>, its preview the message before} \
    {*}$eph_common -body {
        eph_from_alice m0 "stays" ""
        eph_from_alice m1 "goes" 300
        set ts [dict get [lindex [eph_messages alice@example.com] end] timestamp]
        update
        tacky setting set -key preserve_history -value 0
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set ::eph_items {}
        tacky listen -tag eph5 chatlist <Item> {apply {{ev} {
            if {[dict get $ev -jid] ne "alice@example.com"} return
            set item [dict get $ev -item]
            lappend ::eph_items [expr {[dict exists $item last_message]
                ? [dict get $item last_message content body] : ""}]
        }}}
        [eph_db] eval {UPDATE chat_message SET eph_expires = 1 WHERE eph_ttl != 0}
        $::_client ephemeral Sweep
        tacky unlisten eph5
        lindex $::eph_items end
    } -result stays

test ephemeral-a-row-expires-on-its-own-when-its-time-is-up \
    {with a one-second timer and preserve_history off our sent row is deleted about a second later by the armed sweep, unasked} \
    {*}$eph_common -body {
        tacky setting set -key preserve_history -value 0
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 1
        tacky message send -acc $acc -chat alice@example.com -body "one second"
        set n [llength [eph_messages alice@example.com]]
        set ::eph_wait 0
        set guard [after 4000 {set ::eph_wait timeout}]
        trace add variable ::eph_events write {apply {{args} {
            if {[lsearch -index 0 $::eph_events expired] >= 0} { set ::eph_wait done }
        }}}
        vwait ::eph_wait
        after cancel $guard
        list $n $::eph_wait [llength [eph_messages alice@example.com]]
    } -result {1 done 0}

test ephemeral-a-cleared-chat-keeps-its-ephemeral-rows \
    {clearing a chat with preserve_history on archives its ephemeral rows with the rest (the user's ruling of 2026-10-27)} \
    {*}$eph_common -body {
        eph_from_alice m1 "kept" ""
        eph_from_alice m2 "not kept" 3600
        $::_client message messagestore clearChat alice@example.com
        lmap r [$::_client message messagestore archived alice@example.com] {
            if {[dict get $r notice] ne ""} continue
            dict get $r body
        }
    } -result {kept {not kept}}

# Join room@muc.example.com as "me" (a participant), with bob there in
# $bobRole.
proc eph_join_room {{bobRole moderator} {bobAffil member}} {
    # The room has said what it is here before, as any room joined once
    # has: one never heard takes nothing with content until it has
    # (test_room_unheard.tcl).
    $::_client muc KeepFeatures room@muc.example.com {muc_open}
    $::_client muc join -jid room@muc.example.com -nick me
    $::_client conn feed [j presence -from room@muc.example.com/bob {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role $bobRole -affiliation $bobAffil
        }
    }]
    $::_client conn feed [j presence -from room@muc.example.com/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    room_asked_over $::_client room@muc.example.com
    update
}
proc eph_room_msg {id from timer {body ""}} {
    $::_client conn feed [j message -type groupchat -id $id -from $from {
        if {$body ne ""} { j body -body $body }
        j ephemeral -ns $::NS_EPH -timer $timer
        if {$body eq ""} { j store -ns urn:xmpp:hints }
    }]
    update
}

test ephemeral-a-rooms-negotiation-names-the-occupant \
    {in a room a moderator's groupchat negotiation sets the room's timer, by room/nick, and set_timer on a room sends groupchat to it} \
    {*}$eph_common -body {
        eph_join_room moderator
        eph_room_msg g1 room@muc.example.com/bob 7200
        set got [list [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join] \
            [lindex $::eph_events end]]
        $::_client conn clear
        tacky ephemeral set_timer -acc $acc -jid room@muc.example.com?join -seconds 60
        set m [lindex [eph_written] end]
        lappend got [xsearch $m -get @to] [xsearch $m -get @type]
    } -result {7200 {timer room@muc.example.com?join 7200 room@muc.example.com/bob} room@muc.example.com groupchat}

test ephemeral-a-participants-timer-leaves-the-room-alone \
    {a plain participant's (or a visitor's, or an absent nick's) timer='1' leaves the room's timer at 0, no notice (AUDIT final-js #2, final-libtacky M4)} \
    {*}$eph_common -body {
        eph_join_room participant
        eph_room_msg g1 room@muc.example.com/bob 1
        eph_room_msg g2 room@muc.example.com/ghost 1
        list [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join] \
            [llength [eph_notices room@muc.example.com?join]] $::eph_events
    } -result {0 0 {}}

test ephemeral-a-participant-cannot-turn-a-rooms-timer-off \
    {after a moderator set the room's timer a participant's timer='0' changes nothing} \
    {*}$eph_common -body {
        eph_join_room moderator
        $::_client conn feed [j presence -from room@muc.example.com/eve {
            j x -ns http://jabber.org/protocol/muc#user { j item -role visitor -affiliation none }
        }]
        eph_room_msg g1 room@muc.example.com/bob 3600
        eph_room_msg g2 room@muc.example.com/eve 0
        tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join
    } -result 3600

test ephemeral-an-owner-or-the-room-itself-sets-the-timer \
    {an owner (whatever its role) and the room's own JID set the room's timer} \
    {*}$eph_common -body {
        eph_join_room participant owner
        eph_room_msg g1 room@muc.example.com/bob 600
        set a [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join]
        set m [j message -type groupchat -id g2 -from room@muc.example.com {
            j ephemeral -ns $::NS_EPH -timer 86400
        }]
        $::_client ephemeral Observe room@muc.example.com?join $m [clock microseconds]
        list $a [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join]
    } -result {600 86400}

test ephemeral-a-moderators-plain-message-does-not-set-a-rooms-timer \
    {in a room only the negotiation form counts: a moderator's message with a body and a timer keeps its own ttl but leaves the room's timer} \
    {*}$eph_common -body {
        eph_join_room moderator
        eph_room_msg m1 room@muc.example.com/bob 3600 "hello"
        list [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join] \
            [dict get [lindex [eph_messages room@muc.example.com?join] end] ttl]
    } -result {0 3600}

test ephemeral-a-moderators-timer-from-history-is-not-taken-without-occupant-ids \
    {a delayed (history) negotiation in a room that vouches for no occupant ids is not taken: whoever holds the nick now may not have sent it} \
    {*}$eph_common -body {
        eph_join_room moderator
        $::_client conn feed [j message -type groupchat -id h1 -from room@muc.example.com/bob {
            j ephemeral -ns $::NS_EPH -timer 3600
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2026-01-01T00:00:00Z
        }]
        update
        tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join
    } -result 0

test ephemeral-a-room-pm-has-its-own-timer \
    {a PM's negotiation sets the timer of that PM alone, not the room's nor a 1:1 chat with the room (AUDIT final-libtacky L7)} \
    {*}$eph_common -body {
        eph_join_room participant
        $::_client conn feed [j message -type chat -id p1 -from room@muc.example.com/bob {
            j x -ns http://jabber.org/protocol/muc#user
            j ephemeral -ns $::NS_EPH -timer 3600
            j store -ns urn:xmpp:hints
        }]
        update
        list [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com/bob] \
            [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com/carol] \
            [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com] \
            [tacky ephemeral get_timer -acc $acc -jid room@muc.example.com?join]
    } -result {3600 0 0 0}

test ephemeral-a-peers-tiny-timer-is-the-chats-and-ours-count-down-the-minimum \
    {a peer's timer under 60 s is the chat's as named and our next send carries it (XEP-0466 3.3), no renegotiation; our own row counts down 60 s here; a timer we set ourselves may be shorter (audit delta D3)} \
    {*}$eph_common -body {
        eph_from_alice n1 "" 5
        set a [tacky ephemeral get_timer -acc $acc -jid alice@example.com]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set m [lindex [eph_written] end]
        set row [lindex [eph_messages alice@example.com] end]
        set b [list [xsearch $m ephemeral -ns $::NS_EPH -get @timer] [dict get $row ttl] \
            [expr {([dict get $row expires_at] - [dict get $row timestamp]) / 1000000}] \
            [llength [eph_notices alice@example.com]]]
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 5
        tacky message send -acc $acc -chat alice@example.com -body "mine again"
        set row [lindex [eph_messages alice@example.com] end]
        list $a $b [expr {([dict get $row expires_at] - [dict get $row timestamp]) / 1000000}]
    } -result {5 {5 5 60 1} 5}

test ephemeral-a-strangers-negotiation-makes-no-chat \
    {a bodiless timer from a stranger (no subscription, no chat yet) is ignored, so no notice-only chat appears; once we have a chat with them it counts (final audit L13)} \
    {*}$eph_common -body {
        tacky setting set -key messages_from_strangers -value 1
        $::_client conn feed [j message -type chat -id s1 -from stranger@else.example/r {
            j ephemeral -ns $::NS_EPH -timer 3600
            j store -ns urn:xmpp:hints
        }]
        update
        set a [list [tacky ephemeral get_timer -acc $acc -jid stranger@else.example] \
            [$::_client message messagestore hasChat stranger@else.example]]
        tacky message send -acc $acc -chat stranger@else.example -body "hello"
        $::_client conn feed [j message -type chat -id s2 -from stranger@else.example/r {
            j ephemeral -ns $::NS_EPH -timer 3600
            j store -ns urn:xmpp:hints
        }]
        update
        list $a [tacky ephemeral get_timer -acc $acc -jid stranger@else.example]
    } -result {{0 0} 3600}

test ephemeral-a-third-partys-message-filed-in-a-chat-changes-nothing \
    {a timer the peer did not send (Observe called for alice's chat with mallory's message) changes nothing} \
    {*}$eph_common -body {
        set m [j message -type chat -id x1 -from mallory@evil.example/r { j ephemeral -ns $::NS_EPH -timer 3600 }]
        $::_client ephemeral Observe alice@example.com $m [clock microseconds]
        tacky ephemeral get_timer -acc $acc -jid alice@example.com
    } -result 0

test ephemeral-the-feature-is-advertised \
    {our disco features carry urn:xmpp:ephemeral:0 (XEP-0466 3.1)} \
    {*}$eph_common -body {
        expr {"urn:xmpp:ephemeral:0" in [dict get [$::_client caps own] features]}
    } -result 1

test ephemeral-the-timer-is-kept-in-the-store \
    {a chat's timer is written to the account's module state, where a client made later reads it} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 120
        set st [$::_client store]
        dict get [$st module_get_text [$::_client account_id] ephemeral chat:alice@example.com] seconds
    } -result 120

test ephemeral-the-wire-types-the-notice-and-the-expiry \
    {as tacky::core::wire serialises them: <Expired>'s timestamp a number, a row's ttl and expires_at numbers} \
    {*}$eph_common -body {
        tacky ephemeral set_timer -acc $acc -jid alice@example.com -seconds 600
        tacky message send -acc $acc -chat alice@example.com -body x
        set row [lindex [eph_messages alice@example.com] end]
        set j [::tacky::core::wire::jsonify convert message/<New> [dict create message $row]]
        list [regexp {"ttl":600[,\}]} $j] [regexp {"expires_at":[0-9]+[,\}]} $j] \
            [::tacky::core::wire::jsonify convert message/<Expired> {jid a@b id x timestamp 5}]
    } -result {1 1 {{"jid":"a@b","id":"x","timestamp":5}}}

# == A gateway's contacts (tackygram, Telegram's auto-delete) ===============

# Answer every disco#info asked so far: a domain in $gateways a gateway.
proc eph_answer_disco {gateways} {
    set answered {}
    while 1 {
        set more 0
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] eq ""} continue
            set id [xsearch $st -get @id]
            if {$id in $answered} continue
            lappend answered $id
            set to [xsearch $st -get @to]
            set cat [expr {$to in $gateways ? "gateway" : "server"}]
            $::_client conn feed [j iq -type result -id $id -from $to {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category $cat -type telegram
                }
            }]
            update
            set more 1
        }
        if {!$more} break
    }
}

# A message from tackygram's contact 42@tg.example.com, the gateway
# registered (a bare-domain roster item at both: roster transportUser).
proc eph_from_tg {id body timer {extra {}}} {
    $::_client roster StoreItem [j item -jid tg.example.com -subscription both]
    $::_client conn feed [j message -type chat -id $id -from 42@tg.example.com \
            -to user@test.example.com/res {
        if {$body ne ""} { j body -body $body }
        if {$timer ne ""} { j ephemeral -ns $::NS_EPH -timer $timer }
        foreach n $extra { j #as-is $n }
    }]
    update
}

test ephemeral-a-gateways-change-with-its-words-is-a-negotiation \
    {a message whose body is only the fallback of the change (fallback for urn:xmpp:ephemeral:0 over the whole body, with tackygram's service element) sets the timer, is our notice and stores no message} \
    {*}$eph_common -body {
        eph_from_tg t1 "Alice set messages to auto-delete after 1 day" 86400 [list \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:ephemeral:0] \
            [j store -ns urn:xmpp:hints] \
            [j service -ns https://ns.another.im/service/0 -kind ttl -period 86400] \
            [j fallback -ns urn:xmpp:fallback:0 -for https://ns.another.im/service/0]]
        list [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com] \
            [lmap r [eph_rows 42@tg.example.com] { dict get $r content type }]
    } -result {86400 ephemeral_timer}

test ephemeral-a-fallback-over-part-of-the-body-is-a-message \
    {a body only partly covered by an ephemeral fallback is a message under the timer, stored with its ttl} \
    {*}$eph_common -body {
        eph_from_tg t2 {(1 day) hello there} 86400 [list \
            [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:ephemeral:0 { j body -start 0 -end 8 }]]
        lmap r [eph_rows 42@tg.example.com] { list [dict get $r content type] [dict getdef $r ttl 0] }
    } -result {{ephemeral_timer 0} {text 86400}}

test ephemeral-a-bodiless-share-is-no-negotiation \
    {a bodiless message under a timer that shares a file (XEP-0447, an album's announcement) is that share, not an implicit negotiation; without the share it is one} \
    -body {
        set share [j message -type chat -from alice@example.com/phone {
            j store -ns urn:xmpp:hints
            j file-sharing -ns urn:xmpp:sfs:0 -disposition inline -id sfs-1 {
                j file -ns urn:xmpp:file:metadata:0 { j name -body a.jpg }
            }
            j ephemeral -ns $::NS_EPH -timer 600
        }]
        set bare [j message -type chat -from alice@example.com/phone {
            j store -ns urn:xmpp:hints
            j ephemeral -ns $::NS_EPH -timer 600
        }]
        list [ephemeral::negotiation $share] [ephemeral::negotiation $bare]
    } -result {0 1}

# The disco#info questions to $to written so far.
proc eph_disco_to {to} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $to
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] ne ""} { incr n }
    }
    return $n
}

test ephemeral-an-archived-timer-asks-the-gateway-once-the-walk-settles \
    {a timer the account's catch-up brings from a contact asks nothing of its domain while the walk runs, and whether it is a gateway once the walk settles} \
    {*}$eph_common -body {
        $::_client roster StoreItem [j item -jid 42@tg.example.com -subscription both]
        $::_client conn fire_ready 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq ""} { set q $st }
        }
        set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
        set stamp [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        $::_client conn feed [j message -from user@test.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id a1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j message -type chat -id t9 -from 42@tg.example.com -to user@test.example.com {
                        j body -body "from the archive"
                        j ephemeral -ns $::NS_EPH -timer 86400
                    }
                }
            }
        }]
        $::_client conn feed [j iq -type result -id [xsearch $q -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete false {
                j set -ns http://jabber.org/protocol/rsm { j first -body a1; j last -body a1 }
            }
        }]
        update
        set during [eph_disco_to tg.example.com]
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq ""} { set q $st }
        }
        $::_client conn feed [j iq -type result -id [xsearch $q -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        update
        list [llength [eph_messages 42@tg.example.com]] $during [eph_disco_to tg.example.com]
    } -result {1 0 1}

test ephemeral-a-gateways-messages-count-down-from-their-stamps \
    {once the contact's domain says it is a gateway, a received row counts down from its stamp unread, the one stored before the answer included (Telegram deletes from the send)} \
    {*}$eph_common -body {
        eph_from_tg t3 "first" 86400
        set r1 [lindex [eph_messages 42@tg.example.com] end]
        set before [dict exists $r1 expires_at]
        eph_answer_disco tg.example.com
        eph_from_tg t4 "second" 86400
        set out [list $before]
        foreach r [eph_messages 42@tg.example.com] {
            lappend out [expr {[dict get $r expires_at] - [dict get $r timestamp]}]
        }
        set out
    } -result {0 86400000000 86400000000}

test ephemeral-a-plain-servers-contact-still-counts-from-the-read \
    {a contact whose domain is no gateway keeps the XEP's rule: no countdown until read} \
    {*}$eph_common -body {
        eph_from_alice m1 "hello" 600
        eph_answer_disco {}
        eph_from_alice m2 "again" 600
        lmap r [eph_messages alice@example.com] { dict exists $r expires_at }
    } -result {0 0}

test ephemeral-a-refused-negotiation-puts-the-timer-back \
    {an error message bouncing our negotiation's id (a gateway's not-acceptable) puts the chat's timer back to what it was, told as <TimerChanged>} \
    {*}$eph_common -body {
        eph_from_tg t0 "" 86400
        set id [tacky ephemeral set_timer -acc $acc -jid 42@tg.example.com -seconds 1000]
        set mid [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com]
        $::_client conn feed [j message -type error -id $id -from 42@tg.example.com {
            j ephemeral -ns $::NS_EPH -timer 1000
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list $mid [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com] [lindex $::eph_events end]
    } -result {1000 86400 {timer 42@tg.example.com 86400 42@tg.example.com}}

# The final audit of 2026-10-27, M1: our negotiation's id is known to every
# occupant and both servers, so a bounce counts only from where it went and
# only for a while; a revert is a notice too.
proc eph_bounce {id from} {
    $::_client conn feed [j message -type error -id $id -from $from {
        j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}

test ephemeral-a-bounce-from-another-address-changes-nothing \
    {an error naming our negotiation's id from anyone but the address it went to leaves the timer as set; the real bounce after it still puts it back} \
    {*}$eph_common -body {
        eph_from_tg t0 "" 86400
        set id [tacky ephemeral set_timer -acc $acc -jid 42@tg.example.com -seconds 1000]
        eph_bounce $id x@evil.example
        eph_bounce $id 43@tg.example.com/res
        set mid [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com]
        eph_bounce $id 42@tg.example.com/bot
        list $mid [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com]
    } -result {1000 86400}

test ephemeral-a-late-bounce-changes-nothing \
    {a bounce of our negotiation past the bounce window leaves the timer as set} \
    {*}$eph_common -body {
        eph_from_tg t0 "" 86400
        set id [tacky ephemeral set_timer -acc $acc -jid 42@tg.example.com -seconds 1000]
        set saved $::tacky_ephemeral::BOUNCE_WINDOW_US
        set ::tacky_ephemeral::BOUNCE_WINDOW_US -1
        try {
            eph_bounce $id 42@tg.example.com
        } finally {
            set ::tacky_ephemeral::BOUNCE_WINDOW_US $saved
        }
        set a [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com]
        eph_bounce $id 42@tg.example.com
        list $a [tacky ephemeral get_timer -acc $acc -jid 42@tg.example.com]
    } -result {1000 1000}

test ephemeral-a-rooms-bounce-comes-from-the-room \
    {a room's negotiation is put back by the room's own error, not by an occupant's, and the revert is a notice} \
    {*}$eph_common -body {
        set chat room@muc.example.com?join
        # (A room heard before: eph_join_room.)
        $::_client muc KeepFeatures room@muc.example.com {muc_open}
        set id [tacky ephemeral set_timer -acc $acc -jid $chat -seconds 600]
        eph_bounce $id room@muc.example.com/mallory
        set a [tacky ephemeral get_timer -acc $acc -jid $chat]
        eph_bounce $id room@muc.example.com
        list $a [tacky ephemeral get_timer -acc $acc -jid $chat] [lrange [lindex [eph_notices $chat] end] 0 2]
    } -result {600 0 {0 room@muc.example.com 0}}

test ephemeral-a-patch-after-the-end-is-dropped \
    {with preserve_history off a correction, a reaction or a retraction naming an ephemeral row after its end is not kept as a pending patch (the final audit of 2026-10-27, L8)} \
    {*}$eph_common -body {
        tacky setting set -key preserve_history -value 0
        eph_from_alice m1 "short lived" 300
        set ts [dict get [lindex [eph_messages alice@example.com] end] timestamp]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set db [eph_db]
        $db eval {UPDATE chat_message SET eph_expires = 1 WHERE eph_ttl != 0}
        $::_client ephemeral Sweep
        $::_client conn feed [j message -type chat -id m1e -from alice@example.com/phone {
            j body -body "the edit the end was to take"
            j replace -ns urn:xmpp:message-correct:0 -id m1
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
        }]
        update
        list [llength [eph_messages alice@example.com]] \
            [$db onecolumn {SELECT count(*) FROM message_patch}] \
            [$db onecolumn {SELECT count(*) FROM message_reaction}]
    } -result {0 0 0}
