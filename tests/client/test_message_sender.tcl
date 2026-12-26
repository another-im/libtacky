# Whose a room's message is, and who may correct or take back a stored one:
# message/sender.tcl's rules (resolveSender, SameAuthor, OccupantIdOf,
# RowOccupantId), asked as tables with the room's answers (muc's) put in. The
# whole ways are in test_muc_own_device, test_occupant_change,
# test_muc_pm_nick and test_message.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ROOM room@muc.example.com
set NS_OCC urn:xmpp:occupant-id:0

# What the room says, by muc's method: ::says(NAME), "" for nothing.
set ms_common [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
    array unset ::says
    array set ::says {TrustsOccupantId 1 my_occupant_id occ-me OccupantIsMe 0 OwnByRealJid "" my_nick me HereSince "" OccupantIdTaken ""}
    foreach m [array names ::says] {
        oo::objdefine $::_client.muc method $m {args} [string map [list @M@ $m] { return $::says(@M@) }]
        oo::objdefine $::_client.muc export $m
    }
    oo::objdefine $::_client.muc method SameOccupant {room a b} { expr {$a ne "" && $a eq $b} }
    oo::objdefine $::_client.muc export SameOccupant
}]

proc ms_line {nick occ args} {
    array set o {-type groupchat -id x1 -origin "" -delay 0 -archived 0 -from ""}
    array set o $args
    set from [expr {$o(-from) ne "" ? $o(-from) : "$::ROOM/$nick"}]
    set n [j message -type $o(-type) -from $from -id $o(-id) {
        j body -body x
        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
        if {$o(-origin) ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $o(-origin) }
        if {$o(-delay)} { j delay -ns urn:xmpp:delay -from $::ROOM -stamp 2026-11-06T17:41:00Z }
    }]
    if {$o(-archived)} { dict set n archived 1 }
    return $n
}
# resolveSender's {sender_id is_own ?more?} for LINE with the room saying SAYS.
proc ms_who {says line {chat ""}} {
    set was [array get ::says]
    array set ::says $says
    set d [$::_client message resolveSender [expr {$chat eq "" ? "$::ROOM?join" : $chat}] $line]
    array set ::says $was
    list [dict get $d sender_id] [dict get $d is_own] {*}[dict values [dict remove $d sender_id is_own]]
}

test sender-in-a-room-that-vouches \
    {by occupant id alone: ours under any nick, another's under ours though the room pairs the nick with our JID; ours not known yet, the live sender's real JID says, else nobody's line is ours, our nick or not} \
    {*}$ms_common -body {
        list [ms_who {} [ms_line phone occ-me]] \
            [ms_who {} [ms_line me occ-bob]] \
            [ms_who {OwnByRealJid 1} [ms_line me occ-bob]] \
            [ms_who {my_occupant_id "" OwnByRealJid 1} [ms_line me occ-x]] \
            [ms_who {my_occupant_id "" OwnByRealJid 0} [ms_line me occ-x]] \
            [ms_who {my_occupant_id ""} [ms_line me occ-x]] \
            [ms_who {OccupantIsMe 1} [ms_line phone occ-old]]
    } -result {{occ-me 1} {occ-bob 0} {occ-bob 0} {occ-x 1} {occ-x 0} {occ-x 0} {occ-old 1}}

test sender-in-a-room-that-vouches-for-nobody \
    {a live line under our nick is ours, unless the room shows another's JID for it; history under it is ours only by an id of a send of ours; anybody else is the nick present since, and nobody in history} \
    {*}$ms_common -body {
        array set ::says {TrustsOccupantId 0 my_occupant_id ""}
        $::_client message messagestore store [list [dict create timestamp 1000000 chat_jid $ROOM?join \
            from_jid $ROOM/me body x server_id "" own_id sent1 origin_id sent1]]
        list [ms_who {} [ms_line me occ-forged]] \
            [ms_who {OwnByRealJid 0} [ms_line me ""]] \
            [ms_who {} [ms_line me "" -delay 1]] \
            [ms_who {} [ms_line me "" -archived 1]] \
            [ms_who {} [ms_line me "" -archived 1 -id sent1]] \
            [ms_who {} [ms_line me "" -delay 1 -origin sent1]] \
            [ms_who {HereSince 500} [ms_line bob ""]] \
            [ms_who {HereSince 500} [ms_line bob "" -delay 1]] \
            [ms_who {HereSince 500} [ms_line bob "" -archived 1]] \
            [ms_who {} [ms_line bob ""]]
    } -result {{me 1} {{} 0} {{} 0} {{} 0} {me 1} {me 1} {bob 0 500} {{} 0} {{} 0} {{} 0}}

test sender-of-a-live-line-says-since-when-its-nick-is-theirs \
    {in a room that vouches, another's live line in the room's chat says since when the nick has been theirs, for a row the room stamped no id on; not a line of ours, of history, or of a private chat; a line with no id at all in such a room is nobody's} \
    {*}$ms_common -body {
        set ::says(HereSince) 500
        list [ms_who {} [ms_line bob occ-bob]] [ms_who {} [ms_line me occ-me]] \
            [ms_who {} [ms_line bob occ-bob -archived 1]] \
            [ms_who {} [ms_line bob occ-bob -type chat] $ROOM/bob] \
            [ms_who {} [ms_line bob ""]]
    } -result {{occ-bob 0 bob 500} {occ-me 1} {occ-bob 0} {occ-bob 0} {{} 0}}

test sender-outside-a-room-and-of-a-carrier-s \
    {in a one-to-one chat the bare JID, ours or theirs; a carrier's line by the author it signed, never ours by the room's word} \
    {*}$ms_common -body {
        list [ms_who {} [ms_line "" "" -type chat -from $acc/phone] ann@example.org] \
            [ms_who {} [ms_line "" "" -type chat -from Ann@example.org/x] ann@example.org] \
            [ms_who {} [dict replace [ms_line me occ-me] carrier_author @ann:mx.example]]
    } -result {{user@test.example.com 1} {ann@example.org 0} {@ann:mx.example 0}}

test sender-an-occupant-id-counts-where-the-room-vouches \
    {the element is read in a room that vouches, nowhere else; one handed on since reads as another; a carrier's author stands for it} \
    {*}$ms_common -body {
        set ask {{says line} {
            set was [array get ::says]; array set ::says $says
            set r [$::_client message OccupantIdOf $line]
            array set ::says $was
            return $r
        }}
        list [apply $ask {} [ms_line bob occ-bob]] [apply $ask {TrustsOccupantId 0} [ms_line bob occ-bob]] \
            [apply $ask {OccupantIdTaken since9} [ms_line bob occ-bob]] [apply $ask {} [ms_line bob ""]] \
            [apply $ask {} [dict replace [ms_line bob occ-bob] carrier_author @ann:mx.example]]
    } -result {occ-bob {} {occ-bob since9} {} @ann:mx.example}

test sender-our-nick-and-id-by-the-whole-room-s-word \
    {where a room does not say our nick or our occupant id itself, the one it is a channel of does (client ask); its word on the id counts only where the channel vouches for ids, and never over the channel's own} \
    {*}$ms_common -body {
        oo::objdefine $::_client.ask method of {q args} {
            if {$q in {ownNick ownOccupant}} { return whole-$q }
            next $q {*}$args
        }
        set out {}
        foreach {id nick trust} {occ-me me 1 "" "" 1 "" "" 0} {
            array set ::says [list my_occupant_id $id my_nick $nick TrustsOccupantId $trust]
            lappend out [$::_client message MyOccupantIdFor $ROOM] [$::_client message MyNickFor $ROOM]
        }
        set out
    } -result {occ-me me whole-ownOccupant whole-ownNick {} whole-ownNick}

test sender-a-row-s-occupant-id-off-its-stanza \
    {a peer's row stored without its occupant id has the one its stanza carries once the room vouches; not a row of ours, one of a private chat, nor in a room that does not} \
    {*}$ms_common -body {
        set xml [::tacky::core::xml::write [ms_line bob occ-bob]]
        set ask {{chat occ own trust xml} {
            set ::says(TrustsOccupantId) $trust
            $::_client message RowOccupantId $chat [dict create occupant_id $occ own_id $own raw_xml $xml]
        }}
        list [apply $ask $ROOM?join "" "" 1 $xml] [apply $ask $ROOM?join kept "" 1 $xml] [apply $ask $ROOM?join "" o1 1 $xml] \
            [apply $ask $ROOM/bob "" "" 1 $xml] [apply $ask $ROOM?join "" "" 0 $xml] [apply $ask $ROOM?join "" "" 1 ""]
    } -result {occ-bob kept {} {} {} {}}

# SameAuthor of a sender {sender_id S is_own O ...} and a row {occupant_id
# from_jid own? stamp}.
proc ms_same {chat sender row} { $::_client message SameAuthor $chat $sender {*}$row }

test sender-may-change-a-room-s-row \
    {ours ours; another's by the same occupant id, never by nick in a room that vouches; where the room stamped the row no id, or vouches for nobody, by the nick the sender has held since before the row came} \
    {*}$ms_common -body {
        set c $ROOM?join
        set bob $ROOM/bob
        set by {sender_id occ-bob is_own 0 from room@muc.example.com/bob}
        set live [dict merge $by {nick bob nick_since 500}]
        set nick {sender_id bob is_own 0 from room@muc.example.com/bob here_since 500}
        lmap {s row} [list \
            {sender_id occ-me is_own 1} [list "" $ROOM/me 1 900] \
            {sender_id occ-me is_own 1} [list occ-bob $bob 0 900] \
            $by [list occ-bob $ROOM/other 0 900] \
            $by [list occ-eve $bob 0 900] \
            $by [list "" $bob 0 900] \
            $live [list "" $bob 0 900] \
            $live [list "" $bob 0 400] \
            $live [list "" $ROOM/eve 0 900] \
            $live [list "" $bob 1 900] \
            $live [list occ-eve $bob 0 900] \
            $nick [list "" $bob 0 500] \
            $nick [list "" $bob 0 499] \
            $nick [list "" $bob 0 ""] \
            $nick [list "" $ROOM/eve 0 900] \
            $nick [list "" $bob 1 900] \
            $nick [list occ-bob $bob 0 900] \
            {sender_id "" is_own 0 from room@muc.example.com/bob here_since 500} [list "" $ROOM 0 900]] {
            ms_same $c $s $row
        }
    } -result {1 0 1 0 0 1 0 0 0 0 1 0 0 0 0 0 0}

test sender-may-change-a-private-chat-s-row \
    {the occupant the chat is with changes theirs and not ours, under another nick or with another occupant id not; our other device's carbon changes ours alone} \
    {*}$ms_common -body {
        set c $ROOM/bob
        set bob $ROOM/bob
        set by {sender_id occ-bob is_own 0 from room@muc.example.com/bob}
        set ours {sender_id user@test.example.com is_own 0 from user@test.example.com/phone}
        lmap {s row} [list \
            $by [list occ-bob $bob 0] $by [list "" $bob 0] $by [list occ-eve $bob 0] $by [list occ-bob $bob 1] \
            $by [list occ-bob $ROOM/robert 0] $by [list occ-eve $ROOM/robert 0] \
            [dict replace $by here_since 500 sender_id bob] [list occ-bob $bob 0] \
            [dict replace $by here_since 500 sender_id occ-bob] [list occ-bob $ROOM/robert 0] \
            $ours [list "" $ROOM/me 1] $ours [list occ-bob $bob 0] \
            {sender_id occ-bob is_own 0} [list occ-bob $bob 0]] {
            ms_same $c $s $row
        }
    } -result {1 1 0 0 1 0 1 0 1 0 0}

test sender-may-change-a-contact-s-row \
    {in a one-to-one chat the same bare JID} \
    {*}$ms_common -body {
        lmap from {ann@example.org/y eve@example.org/x} {
            ms_same ann@example.org [list sender_id [jid bare $from] is_own 0 from $from] [list "" ann@example.org/x 0]
        }
    } -result {1 0}

::tcltest::cleanupTests
