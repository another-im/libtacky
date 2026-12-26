# A room's private chat follows its occupant (pmchats.tcl,
# since 1.3.9): a 303 nick change moves the
# chat room/old to room/new; a private message whose XEP-0421 occupant-id
# (or, where the room shows it, real JID) is the other side of another
# chat of the room joins that chat; a nick alone joins nothing; our own
# nick change moves nothing. The report of 2026-12-09: a private message
# after a nick change opened a new chat.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set pmn_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com
set WITH_IDS {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0}
set NONANON {http://jabber.org/protocol/muc muc_nonanonymous}

# Join $ROOM as `me` (occupant-id occ-me where the room vouches for ids),
# the room's disco#info naming $features.
proc pmn_join {features} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq"
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    c.conn feed [pmn_presence me -self 1 -occ occ-me]
}

# An occupant's presence: -occ its occupant-id, -jid its real JID, -type
# unavailable with -codes and -nick (a 303's new nick).
proc pmn_presence {nick args} {
    set o [dict merge {-self 0 -occ "" -jid "" -type "" -codes {} -nick ""} $args]
    set attrs [list -from $::ROOM/$nick]
    if {[dict get $o -type] ne ""} { lappend attrs -type [dict get $o -type] }
    set item [list -role participant -affiliation member]
    if {[dict get $o -jid] ne ""} { lappend item -jid [dict get $o -jid] }
    if {[dict get $o -nick] ne ""} { lappend item -nick [dict get $o -nick] }
    j presence {*}$attrs {
        if {[dict get $o -occ] ne ""} {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id [dict get $o -occ]
        }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {[dict get $o -self]} { j status -code 110 }
            foreach code [dict get $o -codes] { j status -code $code }
        }
    }
}

# A private message from $nick, its occupant-id $occ ("" for none).
proc pmn_pm {nick id occ body} {
    j message -type chat -id $id -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j body -body $body
    }
}

# $nick's 303 to $new, then their presence under it.
proc pmn_rename {nick new occ {real ""}} {
    c.conn feed [pmn_presence $nick -type unavailable -codes 303 -nick $new -occ $occ -jid $real]
    c.conn feed [pmn_presence $new -occ $occ -jid $real]
}

# The bodies of the chat room/$nick, oldest first, with each one's sender.
proc pmn_chat {nick} {
    set out {}
    foreach m [dict get [c message messagestore get latest $::ROOM/$nick] messages] {
        lappend out [list [dict get $m content body] [jid resource [dict get $m from_jid]]]
    }
    lsort -index 0 $out
}

proc pmn_moved {} {
    set ::pmn_moves {}
    tacky listen chatlist <Moved> {apply {{ev} {
        lappend ::pmn_moves [list [dict get $ev -from] [dict get $ev -to]]
    }}}
}

test muc-pm-nick-303-moves-the-chat \
    {an occupant's 303 moves its private chat to the new nick, pin with it: one chat, the old message still from the old nick} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        c chatlist pin -jid $ROOM/bob
        pmn_moved
        pmn_rename bob robert occ-bob
        c.conn feed [pmn_pm robert m2 occ-bob "again"]
        list [pmn_chat bob] [pmn_chat robert] $::pmn_moves \
            [c setting get -key chatlist_pinned]
    } -result [list {} {{again robert} {hi bob}} \
        [list [list room@muc.example.com/bob room@muc.example.com/robert]] \
        room@muc.example.com/robert]

test muc-pm-nick-303-twice-and-back \
    {renamed twice and back, the chat follows each time and a copy of an old message is no message of a chat of its own} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        pmn_rename bob robert occ-bob
        pmn_rename robert rob occ-bob
        # The first message again, as from the nick it was written under.
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        set mid [list [pmn_chat bob] [pmn_chat robert] [pmn_chat rob]]
        pmn_rename rob bob occ-bob
        c.conn feed [pmn_pm bob m3 occ-bob "back"]
        list $mid [pmn_chat rob] [pmn_chat bob]
    } -result {{{} {} {{hi bob}}} {} {{back bob} {hi bob}}}

test muc-pm-occupant-id-joins-after-a-missed-303 \
    {a private message under a new nick with the occupant-id of another chat's other side moves that chat to the nick it is from} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        # Out and in again under another nick: no 303 to go by.
        c.conn feed [pmn_presence bob -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence robert -occ occ-bob]
        pmn_moved
        c.conn feed [pmn_pm robert m2 occ-bob "again"]
        list [pmn_chat bob] [pmn_chat robert] $::pmn_moves
    } -result [list {} {{again robert} {hi bob}} \
        [list [list room@muc.example.com/bob room@muc.example.com/robert]]]

test muc-pm-a-nick-taken-after-a-leave-joins-nothing \
    {someone else under a nick the chat's person held before (another occupant-id) has a chat of their own} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        pmn_rename bob robert occ-bob
        c.conn feed [pmn_presence bob -occ occ-carol]
        c.conn feed [pmn_pm bob m2 occ-carol "I am carol"]
        list [pmn_chat bob] [pmn_chat robert]
    } -result {{{{I am carol} bob}} {{hi bob}}}

test muc-pm-no-identity-no-merge \
    {in a room with neither occupant ids nor real JIDs a nick after a leave and a join is a chat of its own} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" "hi"]
        c.conn feed [pmn_presence bob -type unavailable]
        c.conn feed [pmn_presence robert]
        c.conn feed [pmn_pm robert m2 "" "who?"]
        list [pmn_chat bob] [pmn_chat robert]
    } -result {{{hi bob}} {{who? robert}}}

test muc-pm-303-without-occupant-ids-moves-the-chat \
    {the 303 alone moves the chat where the room vouches for no occupant ids} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" "hi"]
        pmn_rename bob robert ""
        c.conn feed [pmn_pm robert m2 "" "again"]
        list [pmn_chat bob] [pmn_chat robert]
    } -result {{} {{again robert} {hi bob}}}

test muc-pm-real-jid-joins-after-a-missed-303 \
    {in a non-anonymous room the real JID is the person: their chat follows them to a nick taken after a leave and a join} \
    {*}$pmn_env -body {
        pmn_join $NONANON
        c.conn feed [pmn_presence bob -jid bob@example.com/a]
        c.conn feed [pmn_pm bob m1 "" "hi"]
        c.conn feed [pmn_presence bob -type unavailable -jid bob@example.com/a]
        c.conn feed [pmn_presence robert -jid bob@example.com/a]
        c.conn feed [pmn_pm robert m2 "" "again"]
        c.conn feed [pmn_presence carol -jid carol@example.com/a]
        c.conn feed [pmn_pm carol m3 "" "carol here"]
        list [pmn_chat bob] [pmn_chat robert] [pmn_chat carol]
    } -result {{} {{again robert} {hi bob}} {{{carol here} carol}}}

test muc-pm-303-onto-another-persons-chat-moves-nothing \
    {a 303 to a nick whose chat holds another person's messages leaves both chats as they are} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence robert -occ occ-other]
        c.conn feed [pmn_pm robert m0 occ-other "first robert"]
        c.conn feed [pmn_presence robert -type unavailable -occ occ-other]
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        pmn_moved
        pmn_rename bob robert occ-bob
        list [pmn_chat bob] [pmn_chat robert] $::pmn_moves
    } -result {{{hi bob}} {{{first robert} robert}} {}}

test muc-pm-our-own-nick-change-keeps-the-chat \
    {our own 303 moves no chat: our private message and the answer to it under our new nick are one chat} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c message send -chat $ROOM/bob -body "hello bob"
        pmn_moved
        c muc nick -jid $ROOM -nick me2
        c.conn feed [pmn_presence me -type unavailable -self 1 -codes 303 -nick me2 -occ occ-me]
        c.conn feed [pmn_presence me2 -self 1 -occ occ-me]
        c.conn feed [pmn_pm bob m1 occ-bob "hi me2"]
        list [lsort [lmap m [pmn_chat bob] {lindex $m 0}]] $::pmn_moves \
            [c muc my_nick -jid $ROOM]
    } -result {{{hello bob} {hi me2}} {} me2}

test muc-pm-303-moves-mute-and-unread-mark \
    {the chat's mute and its unread mark go with it} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        c notify set -chat $ROOM/bob -muted 1
        c chatlist mark_unread -jid $ROOM/bob -on 1
        pmn_rename bob robert occ-bob
        list [dict get [c notify get -chat $ROOM/robert] muted] \
            [dict get [c notify get -chat $ROOM/bob] muted] \
            [dict keys [c setting get -key chatlist_unread]]
    } -result {1 0 room@muc.example.com/robert}

test muc-pm-correction-after-a-nick-change \
    {a correction under the new nick, with the occupant-id the original carried, patches the original} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "helo"]
        pmn_rename bob robert occ-bob
        c.conn feed [j message -type chat -id m2 -from $ROOM/robert {
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello"
        }]
        pmn_chat robert
    } -result {{hello bob}}

test muc-pm-303-moves-what-waits \
    {a line that waits in the chat and the reaction made behind it go with it, to the new nick} \
    {*}$pmn_env -body {
        # A live stream, its archive read.
        set ::_client c
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        update
        while {[set iq [tacky_account_query]] ne "" && ![tacky_mam_answered $iq]} {
            tacky_mam_answer $iq {} true ::c
            update
        }
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "hi"]
        update
        c omemo set_enabled -jid $ROOM/bob -value 0
        # The line waits for its preview.
        mock_rename ::tacky_linkmeta Refusal Refusal.real
        mock_proc ::tacky_linkmeta Refusal {url} { return "" }
        c linkmeta configure -fetchcmd [list apply {{url max ms path command} { set ::pmn_page $command }}]
        try {
            set hi [dict get [lindex [c message messagestore rows $ROOM/bob] 0] id]
            c message send -chat $ROOM/bob -body "see https://ex.example/p"
            c message react -chat $ROOM/bob -id $hi -emoji "\U1F44D"
            c.conn clear
            pmn_rename bob robert occ-bob
            {*}$::pmn_page [dict create status error code 0 error x message x]
            update
        } finally {
            mock_rename ::tacky_linkmeta Refusal {}
            mock_rename ::tacky_linkmeta Refusal.real Refusal
        }
        set out {}
        foreach s [c.conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            lappend out [list [jid resource [xsearch $s -get @to]] [xsearch $s body -get body] \
                [xsearch $s reactions reaction -get body]]
        }
        set out
    } -result [list {robert {see https://ex.example/p} {}} [list robert {} "\U1F44D"]]

# What the section above keeps in memory, forgotten as by a restart: what is
# read next is the store's word.
proc pmn_forget {} {
    foreach v {Aliases Peers Seen} { set [lindex [c message pmchats info vars $v] 0] {} }
}
# A copy of a message under the nick it came from, with the ids $args alone
# (id, sid, origin).
proc pmn_copy {nick body args} {
    set a [list -type chat -from $::ROOM/$nick]
    if {[dict exists $args id]} { lappend a -id [dict get $args id] }
    j message {*}$a {
        j x -ns http://jabber.org/protocol/muc#user
        j body -body $body
        if {[dict exists $args sid]} {
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id [dict get $args sid]
        }
        if {[dict exists $args origin]} { j origin-id -ns urn:xmpp:sid:0 -id [dict get $args origin] }
    }
}
# A message of $nick's in its chat, stored; and the alias the store keeps.
proc pmn_row {nick id occ at} {
    c message messagestore store [list [dict create timestamp $at chat_jid $::ROOM/$nick \
        from_jid $::ROOM/$nick body $id server_id "" own_id "" origin_id $id occupant_id $occ]]
}
proc pmn_alias {nick} {
    set to ""
    catch {set to [[c store] module_get_text [c account_id] pm_alias $::ROOM/$nick]}
    lindex [split $to /] 1
}

test muc-pm-a-copy-under-an-old-nick-goes-to-the-moved-chat \
    {the 303s alone, twice; a copy that names the first nick is the moved chat's by its stanza-id, its origin-id or its id, after a restart too; one with another id is a chat of its own} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" hi]
        pmn_rename bob robert ""
        pmn_rename robert rob ""
        c message messagestore store [list [dict create timestamp 1000 chat_jid $ROOM/rob \
            from_jid $ROOM/bob body two server_id s2 own_id "" origin_id o2]]
        set out {}
        foreach forget {0 1} {
            foreach ids {{id m1} {sid s2} {origin o2} {id other}} {
                if {$forget} pmn_forget
                lappend out [jid resource [c message pmchats chatOf $ROOM bob [pmn_copy bob x {*}$ids]]]
            }
        }
        set out
    } -result {rob rob rob bob rob rob rob bob}

test muc-pm-back-under-an-old-nick-the-chat-has-no-alias \
    {bob is robert and bob again: the chat is no alias of robert's, kept so in the store} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" hi]
        pmn_rename bob robert ""
        pmn_rename robert bob ""
        list [pmn_alias bob] [pmn_alias robert]
    } -result {{} bob}

test muc-pm-a-nick-another-person-wrote-under-keeps-its-chat \
    {robert's chat is occ-eve's; bob comes back as robert, no 303 seen: his message goes on in his own chat, hers holds hers alone} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence robert -occ occ-eve]
        c.conn feed [pmn_pm robert e1 occ-eve eve]
        c.conn feed [pmn_presence robert -type unavailable -occ occ-eve]
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        c.conn feed [pmn_presence bob -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence robert -occ occ-bob]
        c.conn feed [pmn_pm robert m2 occ-bob again]
        list [pmn_chat robert] [pmn_chat bob]
    } -result {{{eve robert}} {{again robert} {hi bob}}}

test muc-pm-back-under-the-first-nick-with-no-303 \
    {bob is robert by a 303, then out and in again as bob: the chat comes back with him} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        pmn_rename bob robert occ-bob
        c.conn feed [pmn_presence robert -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m2 occ-bob again]
        list [pmn_chat robert] [pmn_chat bob]
    } -result {{} {{again bob} {hi bob}}}

test muc-pm-two-chats-of-one-person-become-one \
    {two chats of one occupant from before nicks were followed, who is here under a third: both go there} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        pmn_row bob b1 occ-bob 1000
        pmn_row robert r1 occ-bob 2000
        c.conn feed [pmn_presence rob -occ occ-bob]
        set to [c message pmchats chatOf $ROOM robert [pmn_pm robert m3 occ-bob x]]
        list [jid resource $to] [pmn_chat bob] [pmn_chat robert] [pmn_chat rob]
    } -result {rob {} {} {{b1 bob} {r1 robert}}}

test muc-pm-what-another-device-of-ours-sent-moves-nothing \
    {the carbon of our own message to a nick files there: who is under it is asked of what they write} \
    {*}$pmn_env -body {
        pmn_join $NONANON
        c.conn feed [pmn_presence bob -jid bob@example.com/a]
        c.conn feed [pmn_pm bob m1 "" hi]
        c.conn feed [pmn_presence bob -type unavailable -jid bob@example.com/a]
        c.conn feed [pmn_presence robert -jid bob@example.com/a]
        set stanza [j message -type chat -id o1 -from user@test.example.com/phone -to $ROOM/robert {
            j x -ns http://jabber.org/protocol/muc#user
            j body -body "from the phone"
        }]
        list [jid resource [c message PeerChat $ROOM/robert $stanza]] [pmn_chat bob]
    } -result {robert {{hi bob}}}

test muc-pm-a-real-jid-s-chat-is-remembered-over-a-restart \
    {the real JID's chat is read from the store; one that holds nothing any more is not gone back to} \
    {*}$pmn_env -body {
        pmn_join $NONANON
        c.conn feed [pmn_presence bob -jid bob@example.com/a]
        c.conn feed [pmn_pm bob m1 "" hi]
        c.conn feed [pmn_presence bob -type unavailable -jid bob@example.com/a]
        c.conn feed [pmn_presence robert -jid bob@example.com/a]
        pmn_forget
        c.conn feed [pmn_pm robert m2 "" again]
        set out [list [pmn_chat bob] [pmn_chat robert]]
        c message messagestore moveChat $ROOM/robert $ROOM/gone
        c.conn feed [pmn_presence robert -type unavailable -jid bob@example.com/a]
        c.conn feed [pmn_presence rob -jid bob@example.com/a]
        c.conn feed [pmn_pm rob m3 "" third]
        lappend out [pmn_chat robert] [pmn_chat rob]
    } -result {{} {{again robert} {hi bob}} {} {{third rob}}}

test muc-pm-a-real-jid-with-another-occupant-id-joins-nothing \
    {the remembered chat's other side wrote under another occupant id than this message: two chats} \
    {*}$pmn_env -body {
        pmn_join [list {*}$WITH_IDS muc_nonanonymous]
        c.conn feed [pmn_presence bob -occ occ-old -jid bob@example.com/a]
        c.conn feed [pmn_pm bob m1 occ-old hi]
        c.conn feed [pmn_presence bob -type unavailable -occ occ-old -jid bob@example.com/a]
        c.conn feed [pmn_presence robert -occ occ-new -jid bob@example.com/a]
        c.conn feed [pmn_pm robert m2 occ-new again]
        list [pmn_chat bob] [pmn_chat robert]
    } -result {{{hi bob}} {{again robert}}}

test muc-pm-a-303-that-moves-nothing \
    {our own from a nick whose chat is there, an occupant's with no chat, and one onto another's chat where nobody is vouched for: no chat moves and no alias is kept} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        pmn_moved
        pmn_row me x1 "" 1000
        c.conn feed [pmn_presence me -type unavailable -self 1 -codes 303 -nick me2]
        c.conn feed [pmn_presence me2 -self 1]
        c.conn feed [pmn_presence ann]
        pmn_rename ann anna ""
        pmn_row bob b1 "" 1000
        pmn_row robert r1 "" 1000
        c.conn feed [pmn_presence bob]
        pmn_rename bob robert ""
        list $::pmn_moves [pmn_chat me] [pmn_chat bob] [pmn_chat robert] \
            [lmap nick {me ann bob} { pmn_alias $nick }]
    } -result {{} {{x1 me}} {{b1 bob}} {{r1 robert}} {{} {} {}}}

test muc-pm-303-moves-what-the-account-and-the-host-hold-of-it \
    {the account's own entry of the chat's mute and the chat's being on the screen go to the new nick} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        c notify set -chat $ROOM/bob -muted 1
        c chats show -jid $ROOM/bob
        pmn_rename bob robert occ-bob
        list [c chatsync policyChats] [dict keys [set [lindex [c chats info vars Shown] 0]]]
    } -result {room@muc.example.com/robert room@muc.example.com/robert}

test storage-move-chat-merges-by-the-jid-migration-rules \
    {move_chat keeps a message both chats hold once and moves one at the same instant a microsecond on} \
    -setup {
        tacky_store ::_movechat -path ""
    } -cleanup {
        ::_movechat destroy
    } -body {
        set a [::_movechat account_id u@example.com]
        set db [::_movechat db]
        foreach {chat ts sid body} {
            r@m/a 10 s1 one   r@m/a 20 s2 two   r@m/b 20 s3 three   r@m/b 30 s1 one
        } {
            $db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, server_id, body)
                VALUES ($a, $chat, $ts, $sid, $body)}
        }
        $db transaction { tacky::core::storage::move_chat $db $a r@m/a r@m/b }
        $db eval {SELECT chat_jid, timestamp, body FROM chat_message ORDER BY timestamp}
    } -result {r@m/b 10 one r@m/b 20 three r@m/b 21 two}

test muc-pm-a-message-is-taken-back-by-its-occupant-alone \
    {a private message of the occupant occ-bob; bob leaves and another occupant (occ-eve) takes the nick: neither its correction nor its retraction of that message changes the row} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob "bob's words"]
        c.conn feed [pmn_presence bob -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence bob -occ occ-eve]
        set row {apply {{} {
            set m [lindex [dict get [c message messagestore get latest $::ROOM/bob] messages] 0]
            list [dict getdef $m content body ""] [dict getdef $m retracted ""]
        }}}
        set out [list [{*}$row]]
        c.conn feed [j message -type chat -id c1 -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-eve
            j body -body "eve's words"
            j replace -ns urn:xmpp:message-correct:0 -id m1
        }]
        lappend out [{*}$row]
        c.conn feed [j message -type chat -id r1 -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-eve
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        lappend out [{*}$row]
    } -result {{{bob's words} 0} {{bob's words} 0} {{bob's words} 0}}

test muc-pm-a-retraction-follows-the-occupant-as-a-correction-does \
    {a private message is taken back by its occupant under a new nick, and one of ours by our other device alone} \
    {*}$pmn_env -body {
        proc pmn_retract {from id occ} {
            c.conn feed [j message -type chat -id r$id -from $from -to [expr {[string match user@* $from] ? "$::ROOM/bob" : "user@test.example.com/res"}] {
                j x -ns http://jabber.org/protocol/muc#user
                if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
                j retract -ns urn:xmpp:message-retract:1 -id $id
            }]
        }
        proc pmn_gone {nick} {
            lmap m [dict get [c message messagestore get latest $::ROOM/$nick] messages] { string is true -strict [dict getdef $m retracted 0] }
        }
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob one]
        pmn_rename bob rob occ-bob
        pmn_retract $ROOM/rob m1 occ-bob
        set out [list [pmn_gone rob]]
        # Ours: the occupant cannot, our other device can.
        c.conn feed [pmn_presence ann -occ occ-ann]
        c message messagestore store [list [dict create timestamp 1000000 chat_jid $ROOM/ann from_jid $ROOM/me \
            body mine server_id "" own_id own1 origin_id own1]]
        pmn_retract $ROOM/ann own1 occ-ann
        lappend out [pmn_gone ann]
        set row [lindex [c message messagestore rows $ROOM/ann] 0]
        foreach from [list user@test.example.com/phone $ROOM/ann] {
            lappend out [c message RetractionAllowed $ROOM/ann [dict create target_id own1 from $from \
                sender [c message resolveSender $ROOM/ann [j message -type chat -from $from]] encryption ""] $row]
        }
        set out
    } -result {1 0 1 0}

test muc-pm-a-retraction-goes-by-the-nick-where-nobody-is-vouched-for \
    {in a room without occupant ids the holder of the nick takes a private message back, as before} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" one]
        c.conn feed [j message -type chat -id r1 -from $ROOM/bob {
            j x -ns http://jabber.org/protocol/muc#user
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        lmap m [dict get [c message messagestore get latest $ROOM/bob] messages] { string is true -strict [dict getdef $m retracted 0] }
    } -result 1

# Markers in a private chat whose nick changed hands. pmn_ours stores ours sent
# to room/bob at $at; pmn_mark has the nick's holder mark one; pmn_status
# reads the status of each of ours, oldest first.
proc pmn_ours {id at} {
    c message messagestore store [list [dict create timestamp $at chat_jid $::ROOM/bob \
        from_jid $::ROOM/me body $id server_id "" own_id $id origin_id $id]]
}
proc pmn_mark {id occ {what displayed}} {
    c.conn feed [j message -type chat -id k$id -from $::ROOM/bob {
        j x -ns http://jabber.org/protocol/muc#user
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j $what -ns urn:xmpp:chat-markers:0 -id $id
    }]
}
proc pmn_status {} {
    lmap m [c message messagestore rows $::ROOM/bob] {
        if {[dict get $m own_id] eq ""} continue
        dict get $m remote_status
    }
}

test muc-pm-a-marker-is-its-occupants-alone \
    {ours to occ-bob, who leaves; occ-eve takes the nick: her receipt and marker for it move nothing, bob's own would} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        pmn_ours own1 [clock microseconds]
        after 5
        c.conn feed [pmn_presence bob -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence bob -occ occ-eve]
        pmn_mark own1 occ-eve received
        pmn_mark own1 occ-eve
        set out [list [pmn_status]]
        pmn_mark own1 occ-bob
        lappend out [pmn_status]
    } -result {none read}

test muc-pm-a-marker-covers-what-its-occupant-was-sent \
    {ours to occ-bob and, once occ-eve has the nick, ours to her: her marker for the second leaves the first as it was, whether she wrote or not} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        pmn_ours own1 [clock microseconds]
        after 5
        c.conn feed [pmn_presence bob -type unavailable -occ occ-bob]
        c.conn feed [pmn_presence bob -occ occ-eve]
        after 5
        pmn_ours own2 [clock microseconds]
        pmn_mark own2 occ-eve
        set out [list [pmn_status]]
        after 5
        c.conn feed [pmn_pm bob m2 occ-eve hello]
        pmn_ours own3 [clock microseconds]
        pmn_mark own3 occ-eve
        lappend out [pmn_status]
    } -result {{none read} {none read read}}

test muc-pm-an-archived-marker-is-its-occupants-alone \
    {the same from the archive, where nobody says since when the nick was hers: from her first message on} \
    {*}$pmn_env -body {
        pmn_join $WITH_IDS
        c.conn feed [pmn_presence bob -occ occ-bob]
        c.conn feed [pmn_pm bob m1 occ-bob hi]
        pmn_ours own1 [clock microseconds]
        after 5
        proc pmn_archived {id occ} {
            c message ApplyMarkerVerdict $::ROOM/bob [c message ParseMarker $::ROOM/bob \
                [dict replace [j message -type chat -id k$id -from $::ROOM/bob {
                    j x -ns http://jabber.org/protocol/muc#user
                    j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
                    j displayed -ns urn:xmpp:chat-markers:0 -id $id
                }] archived 1] [clock microseconds]]
        }
        pmn_archived own1 occ-eve
        set out [list [pmn_status]]
        c.conn feed [pmn_pm bob m2 occ-eve hello]
        pmn_ours own2 [clock microseconds]
        pmn_archived own2 occ-eve
        lappend out [pmn_status]
        pmn_archived own1 occ-bob
        lappend out [pmn_status]
    } -result {none {none read} {read read}}

test muc-pm-a-marker-goes-by-the-nick-where-nobody-is-vouched-for \
    {with no occupant ids a marker covers all before it, as before} \
    {*}$pmn_env -body {
        pmn_join {http://jabber.org/protocol/muc}
        c.conn feed [pmn_presence bob]
        c.conn feed [pmn_pm bob m1 "" hi]
        pmn_ours own1 [clock microseconds]
        pmn_ours own2 [expr {[clock microseconds] + 10}]
        pmn_mark own2 ""
        pmn_status
    } -result {read read}

cleanupTests

# ---- what is remembered of a chat goes with it --------------------------------

# A private message from $nick that asks for markers and says it takes chat
# states.
proc pmn_asking {nick id occ body} {
    j message -type chat -id $id -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j body -body $body
        j markable -ns urn:xmpp:chat-markers:0
        j active -ns http://jabber.org/protocol/chatstates
    }
}

# What went to the occupants since the last clear: {nick tag id} of each
# chat state and marker.
proc pmn_told {} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "message"} continue
        foreach tag {composing displayed} {
            foreach n [xsearch $st $tag] {
                lappend out [list [jid resource [xsearch $st -get @to]] $tag [dict getdef [dict get $n attrs] id ""]]
            }
        }
    }
    return $out
}

# The id a host names the newest row of room/$nick by.
proc pmn_newest {nick} {
    c message messagestore idAt $::ROOM/$nick [c message max_timestamp -chat $::ROOM/$nick]
}

foreach {how nick} {the-same-nick bob a-303 robert} {
    test muc-pm-chat-states-go-on-after-$how \
        "an occupant that sent a chat state is told ours, its chat under the nick $nick" \
        {*}$pmn_env -body [string map [list @NICK@ $nick] {
            pmn_join $WITH_IDS
            c.conn feed [pmn_presence bob -occ occ-bob]
            c.conn feed [pmn_asking bob m1 occ-bob hi]
            if {"@NICK@" ne "bob"} { pmn_rename bob @NICK@ occ-bob }
            c.conn clear
            c message chat_state -chat $ROOM/@NICK@ -state composing
            pmn_told
        }] -result [list [list $nick composing {}]]

    test muc-pm-a-read-not-told-yet-is-told-after-$how \
        "a message this device read without a marker is marked by our answer, its chat under the nick $nick" \
        {*}$pmn_env -body [string map [list @NICK@ $nick] {
            pmn_join $WITH_IDS
            c.conn feed [pmn_presence bob -occ occ-bob]
            c.conn feed [pmn_asking bob m1 occ-bob hi]
            c message mark_own_read -chat $ROOM/bob -id [pmn_newest bob]
            if {"@NICK@" ne "bob"} { pmn_rename bob @NICK@ occ-bob }
            c.conn clear
            c message send -chat $ROOM/@NICK@ -body answer
            pmn_told
        }] -result [list [list $nick displayed m1]]

    test muc-pm-a-message-marked-is-not-marked-again-after-$how \
        "a message marked displayed is not marked again by our answer, its chat under the nick $nick" \
        {*}$pmn_env -body [string map [list @NICK@ $nick] {
            pmn_join $WITH_IDS
            c.conn feed [pmn_presence bob -occ occ-bob]
            c.conn feed [pmn_asking bob m1 occ-bob hi]
            c.conn clear
            c message mark_displayed -chat $ROOM/bob -id [pmn_newest bob]
            set first [pmn_told]
            if {"@NICK@" ne "bob"} { pmn_rename bob @NICK@ occ-bob }
            c.conn clear
            c message send -chat $ROOM/@NICK@ -body answer
            list $first [pmn_told]
        }] -result {{{bob displayed m1}} {}}
}

# What a sync's markers moved is held for its end; the chat may have another
# address by then.
foreach {how nick} {the-same-nick bob a-303 robert} {
    test muc-pm-what-a-sync-holds-is-told-after-$how \
        "their marker and our other device's, read out of the archive while the sync runs, are told at its end where the chat is then, under the nick $nick" \
        {*}$pmn_env -body [string map [list @NICK@ $nick] {
            c.conn configure -bound-jid user@test.example.com/res
            c.conn fire_ready 0
            pmn_join $WITH_IDS
            c.conn feed [pmn_presence bob -occ occ-bob]
            c.conn feed [pmn_pm bob m1 occ-bob hi]
            pmn_ours own1 [clock microseconds]
            set ::pmn_ev {}
            foreach ev {<Status> <OwnRead>} {
                tacky listen -tag held message $ev [list apply {{name ev} {
                    if {$name eq "<Status>" && ![dict exists $ev -remote_status]} return
                    lappend ::pmn_ev [list $name [jid resource [dict get $ev -jid]] [dict get $ev -timestamp]]
                }} $ev]
            }
            foreach {target own} {own1 0 m1 1} {
                c message ApplyMarkerVerdict $ROOM/bob [dict create verdict marker \
                    timestamp [clock microseconds] tier read target_id $target own $own] 1
            }
            set during $::pmn_ev
            if {"@NICK@" ne "bob"} { pmn_rename bob @NICK@ occ-bob }
            foreach st [c.conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { tacky_mam_answer $st {} true c }
            }
            tacky unlisten held
            set rows [dict create]
            foreach m [c message messagestore rows $ROOM/@NICK@] {
                dict set rows [dict get $m timestamp] [dict get $m body]
            }
            list $during [lmap e $::pmn_ev { lreplace $e 2 2 [dict getdef $rows [lindex $e 2] none] }]
        }] -result [list {} [list [list <Status> $nick own1] [list <OwnRead> $nick hi]]]
}
