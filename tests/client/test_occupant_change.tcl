# A room service may give everybody new XEP-0421 occupant ids once
# (ejabberd 26.12 does with its update). What one person did under the old
# id and does under the new one is theirs only where the room showed whose
# both are; elsewhere nothing is guessed, and no message is lost: a
# correction that cannot be proven its author's is a message of its own.
# And a nick or an id taken over by somebody else gains nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ROOM room@muc.example.com
set CHAT $ROOM?join
set oc_common [tacky_env -mock conn -account $acc -bound-jid $acc/res]

proc oc_feed {st} { $::_client conn feed $st; update }

# A room presence of $nick under occupant id $occ, $jid shown unless "".
proc oc_presence {nick occ {jid ""} {self 0} {type ""}} {
    oc_feed [j presence -from $::ROOM/$nick {*}[if {$type ne ""} {list -type $type}] {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member {*}[if {$jid ne ""} {list -jid $jid}]
            if {$self} { j status -code 110 }
        }
    }]
}

proc oc_info {} {
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st query -get @node] eq ""} { set q $st }
    }
    oc_feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0
                urn:xmpp:mam:2} { j feature -var $f }
        }
    }]
}

# In the room on a fresh stream, the occupants' ids of $gen (old, new);
# $bob the JID the room shows for bob, "" for a semi-anonymous room, which
# shows us our own all the same.
proc oc_up {gen bob {answer 1}} {
    $::_client conn configure -bound-jid $::acc/res
    if {$gen eq "new"} { $::_client conn fire_interrupted reset }
    $::_client conn clear
    $::_client conn fire_ready 0
    update
    if {![$::_client muc IsJoining $::ROOM]} { $::_client muc join -jid $::ROOM -nick me }
    if {$answer} { oc_info }
    oc_presence bob $gen-bob $bob
    oc_presence me $gen-me $::acc/res 1
}

# A room message from $nick under $occ: body, or $args -replace, -retract,
# -react {target emoji ...}, -extra (a node).
proc oc_node {nick occ id body args} {
    array set o {-replace "" -retract "" -react "" -extra "" -to ""}
    array set o $args
    j message -type groupchat -from $::ROOM/$nick -id $id {
        if {$body ne ""} { j body -body $body }
        if {$o(-replace) ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $o(-replace) }
        if {$o(-retract) ne ""} { j retract -ns urn:xmpp:message-retract:1 -id $o(-retract) }
        if {$o(-to) ne ""} {
            j reactions -ns urn:xmpp:reactions:0 -id $o(-to) {
                foreach e $o(-react) { j reaction -body $e }
            }
        }
        if {$o(-extra) ne ""} { j #as-is $o(-extra) }
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::ROOM
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
    }
}
proc oc_say {args} { oc_feed [oc_node {*}$args] }

# The room's rows, oldest first: {body edited ours}, `gone` when retracted.
proc oc_store {} {
    lmap r [$::_client message messagestore rows $::CHAT] {
        if {[dict get $r kind] ne "message"} continue
        set r
    }
}
proc oc_rows {} {
    lmap r [oc_store] {
        if {[dict get $r retracted]} { string cat gone } else {
            list [dict get $r body] [expr {[dict get $r edited_ts] ni {"" 0}}] [expr {[dict get $r own_id] ne ""}]
        }
    }
}
# {emoji reactors mine} of each reaction to the message with $body.
proc oc_reactions {body} {
    foreach r [oc_store] {
        if {[dict get $r body] ne $body} continue
        set agg [$::_client message messagestore reactionsForMessage $::CHAT [dict get $r timestamp]]
        return [lmap {e v} $agg { list $e [dict get $v reactors] [dict get $v mine] }]
    }
}
set BOB bob@example.org/pc

test occupant-change-the-author-by-the-jid-the-room-showed \
    {in a room that shows JIDs the author's edit and deletion under the new id reach the rows of the old one, and a changed reaction replaces the old} \
    {*}$oc_common -body {
        oc_up old $BOB
        oc_say bob old-bob m1 "helo"
        oc_say bob old-bob m2 "wrong room"
        oc_say me old-me m3 "ours"
        oc_say bob old-bob r1 "" -to s-m3 -react 👍
        oc_up new $BOB
        oc_say bob new-bob m4 "hello" -replace m1
        oc_say bob new-bob m5 "" -retract m2
        oc_say bob new-bob r2 "" -to s-m3 -react 🎉
        list [oc_rows] [oc_reactions ours]
    } -result {{{hello 1 0} gone {ours 0 1}} {{🎉 bob 0}}}

test occupant-change-nothing-is-guessed-where-no-jid-shows \
    {in a semi-anonymous room an edit under the new id is a message of its own, the sender's next edits of the same message go onto it, a copy of one that did adds nothing; a deletion does nothing and the old reaction stays} \
    {*}$oc_common -body {
        oc_up old ""
        oc_say bob old-bob m1 "helo"
        oc_say bob old-bob r1 "" -to s-m1 -react 👍
        oc_up new ""
        oc_say bob new-bob m2 "hello" -replace m1
        set one [oc_rows]
        oc_say bob new-bob m3 "hello all" -replace m1
        oc_say bob new-bob m4 "" -retract m1
        oc_say bob new-bob r2 "" -to s-m1 -react 🎉
        set two [oc_rows]
        # Nothing remembers the first any more (a start later): the copies.
        set max $::tacky_message::MaxRefusedEdits
        set ::tacky_message::MaxRefusedEdits 0
        oc_say eve new-eve e1 "eve's" -replace m1
        set ::tacky_message::MaxRefusedEdits $max
        oc_say bob new-bob m2 "hello" -replace m1
        oc_say bob new-bob m3 "hello all" -replace m1
        list $one $two [oc_rows] [oc_reactions helo]
    } -result {{{helo 0 0} {hello 0 0}} {{helo 0 0} {{hello all} 1 0}} {{helo 0 0} {{hello all} 1 0} {eve's 0 0}} {{👍 bob 0} {🎉 bob 0}}}

test occupant-change-our-own-old-id-is-ours \
    {a message our other device sent under our old id, read after the change, is ours in a semi-anonymous room too, since the room showed us our own JID; its edit under the new id reaches it} \
    {*}$oc_common -body {
        oc_up old ""
        oc_up new ""
        oc_say me old-me m1 "from the laptop"
        oc_say other old-me m2 "under another nick"
        oc_say me old-bob m3 "bob, once under our nick"
        oc_say me new-me m4 "from the laptop!" -replace m1
        oc_rows
    } -result {{{from the laptop!} 1 1} {{under another nick} 0 1} {{bob, once under our nick} 0 0}}

test occupant-change-our-own-reaction-can-be-taken-back \
    {our reaction of before the change is ours by its own mark: toggled it goes, another joins it in one set, and the archive's copy of the old one does not come back} \
    {*}$oc_common -body {
        oc_up old ""
        oc_say bob old-bob m1 "news"
        set id [dict get [lindex [oc_store] 0] id]
        $::_client message messagestore applyReaction $CHAT s-m1 old-me me 1 👍 100 server
        $::_client message messagestore noteArchiveTs $CHAT 1000
        oc_up new ""
        $::_client message react -chat $CHAT -id $id -emoji 🎉
        set both [oc_reactions news]
        $::_client message react -chat $CHAT -id $id -emoji 👍
        $::_client message messagestore applyReaction $CHAT s-m1 old-me me 1 👍 100 server
        list $both [oc_reactions news]
    } -result {{{👍 me 1} {🎉 me 1}} {{🎉 me 1}}}

foreach {room bob eve} [list shown $BOB eve@example.net/pc hidden "" ""] {
    test occupant-change-a-nick-taken-over-gains-nothing-$room \
        "after the change somebody else under bob's nick (JIDs $room) edits, deletes and reacts for him: his message stands, his reaction stays, the words are theirs; a JID named inside a message proves nothing" \
        {*}$oc_common -body {
            oc_up old $::bob
            oc_say bob old-bob m1 "bob's"
            oc_say bob old-bob r1 "" -to s-m1 -react 👍
            oc_up new $::bob
            oc_presence bob new-bob "" 0 unavailable
            oc_presence bob new-eve $::eve
            oc_say bob new-eve m2 "forged" -replace m1 -extra [j x -ns http://jabber.org/protocol/muc#user {
                j item -jid bob@example.org -affiliation member -role participant
            }]
            oc_say bob new-eve m3 "" -retract m1
            oc_say bob new-eve r2 "" -to s-m1 -react 🎉
            list [oc_rows] [llength [oc_reactions "bob's"]]
        } -result {{{bob's 0 0} {forged 0 0}} 2}
}

test occupant-change-an-id-taken-over-gains-nothing \
    {bob's own occupant id on somebody whose JID the room shows as another's: no edit, deletion or reaction for bob, and ours is not theirs either} \
    {*}$oc_common -body {
        oc_up old $BOB
        oc_say bob old-bob m1 "bob's"
        oc_say me old-me m2 "ours"
        oc_say bob old-bob r1 "" -to s-m2 -react 👍
        oc_presence eve old-bob eve@example.net/pc
        oc_presence mallory old-me mallory@example.net/pc
        oc_say eve old-bob m3 "forged" -replace m1
        oc_say eve old-bob m4 "" -retract m1
        oc_say eve old-bob r2 "" -to s-m2 -react 🎉
        oc_say mallory old-me m5 "also forged" -replace m2
        oc_say mallory old-me m6 "" -retract m2
        list [oc_rows] [lsort [lmap r [oc_reactions ours] { lindex $r 1 }]]
    } -result {{{bob's 0 0} {ours 0 1} {forged 0 0} {{also forged} 0 0}} {bob eve}}

foreach {room bob rows} [list hidden "" {{hello 0 0} {helo 0 0}} shown $BOB {{hello 1 0}}] {
    test occupant-change-an-edit-that-came-first-is-not-lost-$room \
        "an edit under the new id that came before its message (JIDs $room): where the room shows none it is a message of its own once the message is in, else it edits" \
        {*}$oc_common -body {
            oc_up old $::bob
            oc_up new $::bob
            oc_say bob new-bob e1 "hello" -replace m1
            set before [llength [oc_rows]]
            oc_say bob old-bob m1 "helo"
            list $before [expr {[lsort [oc_rows]] eq [lsort $::rows] ? "ok" : [oc_rows]}]
        } -result {0 ok}
}

test occupant-change-an-edit-that-waited-for-the-room-is-not-lost \
    {an edit under the new id that came before the room's disco#info answered is a message of its own once it has, under OMEMO 2 one that says so} \
    {*}$oc_common -body {
        oc_up old ""
        oc_say bob old-bob m1 "helo"
        oc_up new "" 0
        oc_say bob new-bob m2 "hello" -replace m1
        set before [llength [oc_rows]]
        oc_info
        set after [oc_rows]
        $::_client message FileRefusedEdit $CHAT [tacky::clock microseconds] [dict create target_id zz \
            sender {sender_id new-bob is_own 0} alias_ids {q1 s-q1} ids {s-q1 {} q1} encryption omemo \
            sender_fp aabb omemo_profiles v2 raw_xml [::tacky::core::xml::write [oc_node bob new-bob q1 "sealed" -replace zz]]]
        set r [lindex [oc_store] end]
        list $before $after [dict get $r body] [dict get $r encryption] [dict get $r omemo_profiles]
    } -result {1 {{helo 0 0} {hello 0 0}} sealed omemo v2}

proc oc_attach {a b {aj ""} {bj ""}} {
    $::_client message AttachAuthorOk $::CHAT \
        [dict create own_id "" occupant_id $a from_jid $::ROOM/bob encryption "" sender_fp ""] \
        [dict create own_id "" occupant_id $b from_jid $::ROOM/bob encryption "" sender_fp ""]
}

test occupant-change-a-caption-and-a-polls-close \
    {what goes by the author of two rows (a caption, a poll's close) takes both ids where the room showed the JID, and not otherwise} \
    {*}$oc_common -body {
        oc_up old $BOB
        oc_up new $BOB
        oc_presence eve new-eve eve@example.net/pc
        oc_presence carol old-carol
        oc_presence carol new-carol
        list [oc_attach new-bob old-bob] [oc_attach new-eve old-bob] [oc_attach new-carol old-carol] \
            [oc_attach new-carol unseen] [oc_attach "" old-bob]
    } -result {1 0 0 0 0}

cleanupTests
