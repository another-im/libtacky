# megolm/0 in a XEP-0045 room on a real server (docs/protocol/megolm-0.md
# §5, §7): mga's members-only, non-anonymous room on the rig's MUC service,
# mgb and mgc members, mgd a newcomer. No gateway.
#
#   megolm-room-three         §5 Megolm on in the room; each of three members
#                             writes and the other two read; events are
#                             groupchat stanzas with the Megolm <event/>
#   megolm-room-removed       §7 mgc's membership taken: mga's next message is
#                             under a new outbound session (rotation), keyed to
#                             no device of mgc, and mgc reads nothing after
#   megolm-room-newcomer      §7 mgd made a member after some messages: it
#                             reads what comes after its join, nothing before
#                             (the archive and the room's history hand it the
#                             old events; no key opens them)
#   megolm-room-mention       §6 whom a text names goes inside the event, and
#                             names mgb there and not mgc; over the archive too
#   megolm-room-anonymous     §5 a semi-anonymous room has no Megolm
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_room {
    variable A mga@example.local
    variable B mgb@example.local
    variable C mgc@example.local
    variable D mgd@example.local

    proc up {} {
        variable A
        variable B
        variable C
        variable D
        foreach acc [list $A $B $C $D] { ::mg::purge $acc }
        server_tacky
        foreach acc [list $A $B $C $D] { ::mg::account $acc }
    }

    proc joinAs {acc room nick} {
        set c [::mg::c $acc]
        $c muc join -jid $room -nick $nick
        ::mg::waitUntil {[$c muc is_joined -jid $room]} 15000
    }

    # mga's fresh room: members-only and non-anonymous unless ANON (then
    # semi-anonymous, open), MEMBERS made members and joined.
    proc room {members {anon 0}} {
        variable A
        set room "mg-[clock microseconds]@$::mg::MUC"
        joinAs $A $room mga
        set c [::mg::c $A]
        wait_call $c muc create_instant -jid $room
        set form [wait_call $c muc get_config -jid $room]
        set cfg [expr {$anon ? {muc#roomconfig_membersonly 0 muc#roomconfig_whois moderators}
                             : {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}}]
        wait_call $c muc set_config -jid $room -form [::tacky::forms::apply $form $cfg]
        foreach m $members {
            wait_call $c muc affiliation -jid $room -target $m -affiliation member
            joinAs $m $room [jid username $m]
        }
        return $room
    }

    proc on {acc room} { ::mg::on $acc $room }

    # The session ids of the Megolm events ACC wrote to ROOM, in order.
    proc sessions {acc room} {
        lmap e [::mg::eventsOut $acc $room] { ::mg::M jval [dict get $e json] session_id }
    }
    # The devices ACC sent a room key to (m.room.encrypted to-device), per
    # bare JID: a dict jid -> {dev ...}.
    proc keyedSince {acc n} {
        set out [dict create]
        foreach t [lrange [::mg::toDeviceOut $acc] $n end] {
            if {[dict get $t type] ne "m.room.encrypted"} continue
            dict lappend out [dict get $t to] {*}[dict get $t devices]
        }
        return $out
    }

    set common {
        -constraints {withServer megolm}
        -setup { ::test::megolm_room::up }
        -cleanup { ::mg::down }
    }

    test megolm-room-three {§5: in mga's members-only non-anonymous room with mgb and mgc, Megolm on by each (an event no longer switches a room whose OMEMO is on, since 1.3.0): each member's text is a groupchat Megolm event the other two read} \
        {*}$common -body {
            variable A
            variable B
            variable C
            set room [room [list $B $C]]
            set r [on $A $room]
            on $B $room
            on $C $room
            set out {}
            foreach w [list $A $B $C] {
                set t [::mg::say "from [jid username $w]"]
                [::mg::c $w] message send -chat $room?join -body $t
                foreach o [list $A $B $C] {
                    if {$o eq $w} continue
                    lappend out [dict get [::mg::waitRow $o $room?join $t] encryption]
                }
            }
            set ev [lindex [::mg::eventsOut $A $room] end]
            list [lindex $r 0] [lsort -unique $out] [dict get $ev type] [dict get $ev evtype] \
                [dict get [[::mg::c $C] matrix state -jid $room] encrypted]
        } -result {ok matrix groupchat m.room.encrypted 1}

    test megolm-room-removed {§7: mgc's membership taken: mga's next text is under a new session, keyed to mgb and to no device of mgc, and mgc reads nothing more; mgb still reads} \
        {*}$common -body {
            variable A
            variable B
            variable C
            set room [room [list $B $C]]
            on $A $room
            set t1 [::mg::say "all three"]
            [::mg::c $A] message send -chat $room?join -body $t1
            ::mg::waitRow $C $room?join $t1
            ::mg::waitRow $B $room?join $t1
            set s1 [lindex [sessions $A $room] end]
            set n [llength [::mg::toDeviceOut $A]]
            wait_call [::mg::c $A] muc affiliation -jid $room -target $C -affiliation none
            # mgc is no member any more: out of the room (members-only).
            ::mg::waitUntil {![[::mg::c $C] muc is_joined -jid $room]} 15000
            set t2 [::mg::say "two of us"]
            [::mg::c $A] message send -chat $room?join -body $t2
            ::mg::waitRow $B $room?join $t2
            set s2 [lindex [sessions $A $room] end]
            set keyed [keyedSince $A $n]
            # mgc comes back in on its own (it cannot: members-only), and
            # anything the archive gave it stays unread.
            catch {[::mg::c $C] muc join -jid $room -nick mgc}
            ::mg::settle 3000
            set cRow [::mg::rowWith $C $room?join $t2]
            list [expr {$s1 ne $s2}] [dict exists $keyed $B] [dict exists $keyed $C] \
                [expr {$cRow eq ""}]
        } -result {1 1 0 1}

    test megolm-room-mention {§6: mga names mgb, then corrects the text: mgb's row marks the words and counts as naming it, mgc's marks them alone, nothing of it stands outside the event} \
        {*}$common -body {
            variable A
            variable B
            variable C
            set room [room [list $B $C]]
            on $A $room
            set t [::mg::say "@mgb look"]
            set ts [[::mg::c $A] message send -chat $room?join -body $t \
                -mentions [list [dict create begin 0 end 4 uri xmpp:$room/mgb]]]
            set out {}
            foreach o [list $B $C] {
                set r [::mg::waitRow $o $room?join $t]
                lappend out [dict get $r mentions_me] [lmap m [dict get $r mentions] {
                    string range [dict get $r body] [dict get $m begin] [dict get $m end]-1 }]
            }
            set t2 "see, $t"
            [::mg::c $A] message edit -chat $room?join -id [row_id_of [::mg::c $A] $room?join $ts] -body $t2
            set r [::mg::waitRow $B $room?join $t2]
            lappend out [dict get $r mentions_me] [lmap m [dict get $r mentions] {
                string range [dict get $r body] [dict get $m begin] [dict get $m end]-1 }]
            set raw [::mg::wire $A out *<message*]
            lappend out [llength [lsearch -all -glob $raw *urn:xmpp:mentions:0*]] \
                [llength [lsearch -all -glob $raw *urn:xmpp:reference:0*]]
        } -result {1 @mgb 0 @mgb 1 @mgb 0 0}

    test megolm-room-newcomer {§7: mgd, made a member after two texts, joins: the room's history and archive give it the old events and no key opens them; it reads the text that follows} \
        {*}$common -body {
            variable A
            variable B
            variable D
            set room [room [list $B]]
            on $A $room
            set old [list [::mg::say "before you 1"] [::mg::say "before you 2"]]
            foreach t $old {
                [::mg::c $A] message send -chat $room?join -body $t
                ::mg::waitRow $B $room?join $t
            }
            wait_call [::mg::c $A] muc affiliation -jid $room -target $D -affiliation member
            joinAs $D $room mgd
            ::mg::settle 3000
            set t3 [::mg::say "welcome"]
            [::mg::c $A] message send -chat $room?join -body $t3
            set r3 [::mg::waitRow $D $room?join $t3]
            # Every row mgd has from before its join is a placeholder, none the text.
            set before [lmap r [::mg::rows $D $room?join] {
                if {[dict get $r body] in $old} { set r } else continue }]
            set placeholders [llength [lmap r [::mg::rows $D $room?join] {
                if {[dict get $r unreadable] ne ""} { set r } else continue }]]
            list [dict get $r3 encryption] [llength $before] [expr {$placeholders <= 2}]
        } -result {matrix 0 1}

    test megolm-room-the-author-is-whom-the-room-shows {FR13 C6: mgb writes a groupchat naming mgc in its own <x muc#user><item jid/>; whether the server strips it is logged, and mga takes mgb, whom the room's presence showed behind the nick, as the author} \
        {*}$common -body {
            variable A
            variable B
            variable C
            set room [room [list $B $C]]
            set mark [::mg::say "forged"]
            [::mg::c $B] write [j message -to $room -type groupchat -id c6-[clock microseconds] {
                j body -body $mark
                j x -ns http://jabber.org/protocol/muc#user { j item -jid $C }
            }]
            ::mg::waitUntil {[llength [::mg::wire $A in "*$mark*"]]} 15000
            set n [::mg::parse [lindex [::mg::wire $A in "*$mark*"] 0]]
            set item [xsearch $n x -ns http://jabber.org/protocol/muc#user item -get @jid]
            puts "FR13 C6: the member's <x muc#user><item jid/> as relayed: '$item'"
            list [[::mg::c $A] matrix NativeAuthor $n $room?join]
        } -result [list [::mg::userId $::test::megolm_room::B]]

    test megolm-room-anonymous {§5: a semi-anonymous room has no Megolm: turning it on is refused and matrix state says why (anonymous_room)} \
        {*}$common -body {
            variable A
            variable B
            set room [room [list $B] 1]
            set r [on $A $room]
            set st [[::mg::c $A] matrix state -jid $room]
            list [lindex $r 0] [dict get $st encrypted] [dict get $st can_encrypt] [dict get $st reason]
        } -result {error 0 0 anonymous_room}
}

namespace delete ::test::megolm_room
cleanupTests
