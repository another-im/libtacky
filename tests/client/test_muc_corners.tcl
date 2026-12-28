# The corners of muc.tcl that no other suite turns (by the branch coverage of
# 2026-12-25): held sends and gates over a lost stream, the room asked again
# and again, membership notices told twice, the roster of the absent folded,
# what a MUC/Sub follower is not to believe, and refusals worded.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
source [file join [file dirname [info script]] muc_rig.tcl]

namespace eval ::ms {
    variable HATS urn:xmpp:hats:0
    # An iq result or error to the last iq written that $script finds.
    proc lastIq {type ns} { lindex [asked $type $ns] end }
    proc answer {iq body} {
        variable ROOM
        c.conn feed [j iq -type result -from $ROOM -id [xsearch $iq -get @id] $body]
    }
    proc heldJoin {nick} {
        variable ROOM
        j presence -to $ROOM/$nick -id old1 { j x -ns http://jabber.org/protocol/muc }
    }
    proc heldLine {id} {
        variable ROOM
        j message -type groupchat -to $ROOM -id $id { j body -body "held $id" }
    }
    # The ids of the messages written to the room.
    proc lines {} {
        variable ROOM
        lmap st [c.conn get_written] {
            if {[dict get $st tag] ne "message" || [xsearch $st -get @to] ne $ROOM} continue
            xsearch $st -get @id
        }
    }
    # The membership notices of the room's chat, oldest first: {kind nick jid}.
    proc notices {} {
        variable ROOM
        lmap m [dict get [c message messagestore get latest $ROOM?join] messages] {
            set ct [dict getdef $m content {}]
            if {[dict getdef $ct type ""] ne "muc_membership"} continue
            list [dict get $ct kind] [dict get $ct nick] [dict get $ct jid]
        }
    }
    # The room's own notice that $real has $affil now.
    proc affiliated {real affil {stamp ""}} {
        variable ROOM
        j message -from $ROOM {
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation $affil -jid $real }
            if {$stamp ne ""} { j delay -ns urn:xmpp:delay -stamp $stamp -from $ROOM }
        }
    }
    proc people {args} {
        variable ROOM
        lmap p [dict get [c muc people -jid $ROOM {*}$args] people] {
            list [dict get $p key] [dict get $p nick] [dict get $p group] [dict get $p affiliation]
        }
    }
    # The sent copy of a normal message of ours to the room, from the room's side.
    proc fromUs {body} {
        variable ME
        j message -from $ME/other -to $ME { j x -ns http://jabber.org/protocol/muc#user $body }
    }
}

# -- the old session's stanzas, and the gates ---------------------------------

test muc-corners-held-join-and-line-of-one-room \
    {the old session's join still awaited and a line it held: the join written once, the line once the room has us} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says $::ms::OPEN
        ::ms::linkLost
        c.conn clear
        c.conn set_rejoins [list [::ms::heldJoin me] [::ms::heldLine l1]]
        ::ms::up 0
        set r [list [::ms::wrote] [::ms::lines]]
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence me self 1]
        update
        lappend r [::ms::lines]
    } -result {{join me} {} l1}

foreach {name autojoin want} {
    of-an-autojoin-room 1 {{} 0}
    of-a-room-nobody-else-joins 0 {{join old} 1}
} {
    test muc-corners-held-join-$name "the old session's join $name: made again here only where bookmarks does not join by itself" \
        {*}$::ms::env -body {
            ::ms::bookmark $autojoin
            if {$autojoin} { ::ms::refuse forbidden }
            ::ms::linkLost
            c.conn clear
            c.conn set_rejoins [list [::ms::heldJoin old]]
            ::ms::up 0
            catch { ::ms::says $::ms::OPEN }
            list [::ms::wrote] [c muc IsJoining $::ms::ROOM]
        } -result $want
}

test muc-corners-one-held-line-taken-the-others-stay \
    {a held line sent again by its row takes its own copy out of the room's held ones and no other} \
    {*}$::ms::env -body {
        ::ms::bookmark 1
        ::ms::linkLost
        c.conn clear
        c.conn set_rejoins [list [::ms::heldLine l1] [::ms::heldLine l2]]
        ::ms::up 0
        c muc TakeHeldPm $::ms::ROOM l1
        catch { ::ms::says $::ms::OPEN }
        c.conn feed [::ms::presence me self 1]
        update
        ::ms::lines
    } -result {l2}

test muc-corners-gate-asked-in-the-gap-then-disconnected \
    {a line asked at the gate between the link's return and its <Ready> is failed "Disconnected" when the stream goes for good first} \
    {*}$::ms::env -body {
        ::ms::in
        ::ms::linkLost
        c.conn fire_state connected
        set ::ms::answer {}
        c muc LineGate $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer}
        c muc PmGate $::ms::ROOM/bob {lappend ::ms::answer ok} {lappend ::ms::answer}
        c.conn fire_disconnect gone
        update
        set ::ms::answer
    } -result {Disconnected Disconnected}

test muc-corners-line-in-a-changed-room-that-answers-an-error \
    {a line waiting to hear what an open room is now goes on to its next judge when the room answers with an error: the room is still not heard} \
    {*}$::ms::env -body {
        ::ms::in
        c.conn feed [::ms::changed]
        set ::ms::answer {}
        set said [c muc LineGate $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer}]
        set r [list $said $::ms::answer]
        ::ms::says "" internal-server-error
        lappend r $::ms::answer [c muc Heard $::ms::ROOM] [c muc Restating $::ms::ROOM]
    } -result {wait {} ok 0 1}

test muc-corners-the-room-is-asked-six-times \
    {a room that answers its disco#info with an error at the join and once we are in is asked again after 30 s, 2, 10 and 30 minutes, and then no more} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says "" internal-server-error
        c.conn feed [::ms::presence me self 1]
        ::ms::says "" internal-server-error
        set r {}
        foreach s {4 2 31 121 601 1801 7200} {
            c.conn clear
            ::ms::pass [expr {$s * 1000}]
            set n [llength [::ms::asked get http://jabber.org/protocol/disco#info]]
            lappend r $n
            if {$n} { ::ms::says "" internal-server-error }
        }
        set r
    } -result {0 0 1 1 1 1 0}

test muc-corners-a-contact-found-out-while-in \
    {a JID we are "in" whose later disco#info names a user's account: out of it, told as <Left> and <Error>, no room any more} \
    {*}$::ms::env -body {
        ::ms::in
        c.conn feed [::ms::changed]
        set ::ms::events {}
        c.conn clear
        set q [::ms::lastIq get http://jabber.org/protocol/disco#info]
        c muc AskInfoAgain $::ms::ROOM
        ::ms::answer [::ms::lastIq get http://jabber.org/protocol/disco#info] {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category account -type registered }
        }
        list [::ms::told {Left Error} -involuntary -error] [::ms::wrote] [c muc IsKnown $::ms::ROOM] [c muc Heard $::ms::ROOM]
    } -result {{{Left 1 -} {Error - not-acceptable}} {leave me} 0 0}

test muc-corners-channel-with-requirements-refuses-the-join \
    {a join refused with <requires/> is no refusal of the room's: feature-not-implemented, and nothing tried again} \
    {*}$::ms::env -body {
        ::ms::bookmark 1
        ::ms::says $::ms::OPEN
        set ::ms::events {}
        c.conn feed [j presence -from $::ms::ROOM/me -type error {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j requires -ns https://ns.another.im/mux/0
            }
        }]
        c.conn clear
        ::ms::pass 3600000
        list [::ms::told {Error Left} -error] [c muc IsKnown $::ms::ROOM] [::ms::wrote] \
            [c bookmarks RoomState $::ms::ROOM]
    } -result {{{Error feature-not-implemented}} 0 {} idle}

test muc-corners-channel-for-accounts-alone-refuses-with-its-words \
    {a channel's refusal whose <requires/> names OMEMO alone, an anonymous login's (MUX 0.4), is told as the service's not-acceptable with its words; one that asks anything more is a channel this client cannot join} \
    {*}$::ms::env -body {
        set out {}
        foreach asked {urn:xmpp:omemo:2 {urn:xmpp:omemo:2 urn:x:feeds}} {
            set ::ms::events {}
            set ::ms::refused {}
            c muc join -jid $::ms::ROOM -nick me -onerror {apply {args { lappend ::ms::refused {*}$args }}}
            c.conn feed [j presence -from $::ms::ROOM/me -type error {
                j error -type cancel {
                    j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "join it with an account"
                    j requires -ns https://ns.another.im/mux/0 { foreach v $asked { j feature -var $v } }
                }
            }]
            lappend out [::ms::told Error -error] [string match "*join it with an account*" $::ms::refused]
        }
        set out
    } -result {{{Error not-acceptable}} 1 {{Error feature-not-implemented}} 0}

test muc-corners-a-room-somebody-else-asked \
    {the disco#info of a room asked by another module is kept as the room's word; an account's and an error's are not} \
    {*}$::ms::env -body {
        set r [list [c muc RoomReasons $::ms::ROOM]]
        foreach {category type} {account result conference error conference result} {
            c muc LearnFeatures $::ms::ROOM [j iq -type $type -from $::ms::ROOM {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category $category
                    foreach f $::ms::PRIVATE { j feature -var $f }
                }
            }]
            lappend r [c muc RoomReasons $::ms::ROOM]
        }
        lappend r [::ms::told PrivacyChanged -was -reasons]
    } -result {unknown unknown unknown {} {{PrivacyChanged unknown {}}}}

# -- membership notices --------------------------------------------------------

test muc-corners-membership-told-once \
    {a change told twice, one older than the last told, one of a class held already and one of ourselves are no second notice; a change back is} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil owner jid $::ms::ME
        ::ms::lists {owner {user@test.example.com}}
        set r {}
        c.conn feed [::ms::affiliated bob@example.com member]
        c.conn feed [::ms::affiliated bob@example.com member]
        lappend r [::ms::notices]
        c.conn feed [::ms::affiliated $::ms::ME admin]
        c.conn feed [::ms::affiliated carol@example.com none]
        lappend r [::ms::notices]
        ::ms::pass 1000
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r]
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r type unavailable codes 307]
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r]
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r type unavailable codes 307]
        lappend r [::ms::notices]
        ::ms::pass 1000
        c.conn feed [::ms::affiliated bob@example.com none]
        ::ms::pass 1000
        c.conn feed [::ms::affiliated bob@example.com member]
        lappend r [::ms::notices]
        join $r \n
    } -result {{joined {} bob@example.com}
{joined {} bob@example.com}
{joined {} bob@example.com} {removed bob bob@example.com}
{joined {} bob@example.com} {removed bob bob@example.com} {left {} bob@example.com} {joined {} bob@example.com}}

test muc-corners-membership-kept-for-the-newest \
    {what a follower is told late (a delayed change older than the last one told) makes no notice, and the kept classes are the newest five hundred} \
    {*}$::ms::subEnv -body {
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence me affil member jid $::ms::ME]
        ::ms::says $::ms::PRIVATE
        for {set i 0} {$i < 503} {incr i} {
            c muc KeepMembership $::ms::ROOM m$i@example.com in [expr {1000 + $i}]
        }
        set kept [c muc MembershipState $::ms::ROOM]
        set r [list [dict size $kept] [dict exists $kept m2@example.com] [dict exists $kept m3@example.com]]
        c muc OnSubscribedPresence $::ms::ROOM [::ms::affiliated bob@example.com member]
        c muc OnSubscribedPresence $::ms::ROOM [::ms::affiliated bob@example.com none 2020-01-01T00:00:00Z]
        lappend r [::ms::notices]
    } -result {500 0 1 {{joined {} bob@example.com}}}

# -- the absent ----------------------------------------------------------------

test muc-corners-a-subscriber-folded-into-one-known-by-id \
    {a subscriber named by nick alone and somebody known by occupant id are one person once an occupant shows both: the higher affiliation stands} \
    {*}$::ms::subEnv -body {
        ::ms::in $::ms::OPEN
        c muc AbsentPut $::ms::ROOM {nick old occupant_id occ-b affiliation member}
        c muc AbsentPut $::ms::ROOM {nick bob affiliation admin subscribed 1}
        c.conn feed [::ms::presence bob occ occ-b]
        c muc people -jid $::ms::ROOM
        dict map {k e} [c muc AbsentOf $::ms::ROOM] {
            list [dict get $e nick] [dict get $e affiliation] [dict get $e subscribed]
        }
    } -result {occ:occ-b {bob admin 1}}

test muc-corners-the-roster-of-the-absent-is-bounded \
    {past AbsentMax nobody new is taken; who is there is still changed} \
    {*}$::ms::env -body {
        set max $::tacky_muc::AbsentMax
        set ::tacky_muc::AbsentMax 2
        try {
            set r [lmap u {a b c} { c muc AbsentPut $::ms::ROOM [dict create jid $u@example.com affiliation member] }]
            lappend r [c muc AbsentPut $::ms::ROOM {jid a@example.com affiliation admin}] \
                [lsort [dict keys [c muc AbsentOf $::ms::ROOM]]]
        } finally {
            set ::tacky_muc::AbsentMax $max
        }
    } -result {1 1 0 1 {a@example.com b@example.com}}

test muc-corners-subscribers-gone-from-the-list \
    {the room's subscriber list read again: who is not on it any more and has no affiliation goes} \
    {*}$::ms::subEnv -body {
        ::ms::in [list {*}$::ms::OPEN urn:xmpp:mucsub:0]
        c muc AbsentPut $::ms::ROOM {nick gone subscribed 1}
        c muc AbsentPut $::ms::ROOM {jid stays@example.com affiliation member subscribed 1}
        set r [mockmucsub::answer_subscribers $::ms::ROOM {{jid "" nick new events {}}}]
        update
        lappend r [dict map {k e} [c muc AbsentOf $::ms::ROOM] { dict get $e subscribed }]
    } -result {1 {nick:new 1 stays@example.com 0}}

test muc-corners-a-hat-destroyed-is-off-the-absent \
    {a hat destroyed by us goes from those not in the room as well, their other hats stay, and people is told} \
    {*}$::ms::env -body {
        ::ms::in [list {*}$::ms::OPEN $::ms::HATS]
        c muc AbsentPut $::ms::ROOM {jid a@example.com affiliation member hats {{uri h1 title One} {uri h2 title Two}}}
        c muc AbsentPut $::ms::ROOM {jid b@example.com affiliation member hats {{uri h2 title Two}}}
        update
        set ::ms::events {}
        c bus subscribe ::ms muc:<PeopleChanged> {::ms::note PeopleChanged}
        c muc HatGone $::ms::ROOM h1
        update
        list [dict map {k e} [c muc AbsentOf $::ms::ROOM] { lmap h [dict get $e hats] { dict get $h uri } }] \
            [llength [::ms::told PeopleChanged]]
    } -result {{a@example.com h2 b@example.com h2} 1}

# -- followed over MUC/Sub: what is not to be believed ------------------------

test muc-corners-followed-foreign-words \
    {an event whose inner stanza comes from elsewhere than the room says nothing; a subject with a thread names the thread, not the room; a message is no presence} \
    {*}$::ms::subEnv -body {
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol]
        ::ms::says $::ms::OPEN
        set ::ms::events {}
        set evil evil@muc.example.com
        c muc OnSubscribedPresence $::ms::ROOM [j presence -from $evil/x { j x -ns http://jabber.org/protocol/muc#user { j item -role participant } }]
        c muc OnSubscribedConfig $::ms::ROOM [j message -from $evil { j x -ns http://jabber.org/protocol/muc#user { j destroy } }]
        c muc OnSubscribedSubject $::ms::ROOM [j message -from $evil/x -type groupchat { j subject -body taken }]
        c muc OnSubscribedSubject $::ms::ROOM [j message -from $::ms::ROOM/carol -type groupchat { j subject -body Trip; j thread -body t1 }]
        c muc OnSubscribedPresence $::ms::ROOM [j message -from $::ms::ROOM/carol { j x -ns http://jabber.org/protocol/muc#user { j item -role moderator } }]
        list $::ms::events [c muc get_subject -jid $::ms::ROOM] [lmap o [c muc occupants -jid $::ms::ROOM] { dict get $o role }]
    } -result {{} {} participant}

test muc-corners-followed-event-is-no-sign-of-the-stay \
    {a presence relayed over MUC/Sub while we are in is read as the room's, but the room is not heard from by it: the self-ping's clock is not put on} \
    {*}$::ms::subEnv -body {
        ::ms::in
        set heard [c muc HeardAt $::ms::ROOM]
        ::ms::pass 5000
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol]
        list [expr {[c muc HeardAt $::ms::ROOM] == $heard}] [lsort [lmap o [c muc occupants -jid $::ms::ROOM] { dict get $o nick }]]
    } -result {1 {carol me}}

test muc-corners-held-for-the-rooms-word-is-bounded \
    {the messages of a followed room that has not said what it is are held to SUB_HELD_MAX, in order, and let go by its answer, an error too} \
    {*}$::ms::subEnv -body {
        set max $::tacky_muc::SUB_HELD_MAX
        set ::tacky_muc::SUB_HELD_MAX 2
        try {
            c muc SubRoom $::ms::ROOM
            set ::ms::answer {}
            set r [lmap i {1 2 3} { c muc HoldForSubRoomInfo $::ms::ROOM [list lappend ::ms::answer $i] }]
            lappend r $::ms::answer
            ::ms::says "" service-unavailable
            lappend r $::ms::answer [c muc HoldForSubRoomInfo $::ms::ROOM {lappend ::ms::answer 4}]
        } finally {
            set ::tacky_muc::SUB_HELD_MAX $max
        }
    } -result {1 1 0 {} {1 2} 0}

# -- outside the room ----------------------------------------------------------

test muc-corners-banned-while-out \
    {the room's word (101) that we are outcast while we are out of it is a ban: the subscription hears of it} \
    {*}$::ms::subEnv -body {
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol]
        ::ms::says $::ms::OPEN
        c.conn feed [j message -from $::ms::ROOM {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation outcast -jid $::ms::ME
                j status -code 101
            }
        }]
        list [::ms::told AffiliationChanged -target -affiliation] [mockmucsub::gone] [c muc occupants -jid $::ms::ROOM]
    } -result {{{AffiliationChanged user@test.example.com outcast}} {{room@muc.example.com banned}} {}}

test muc-corners-moderator-without-110 \
    {our own presence without 110 that makes us a moderator tells every occupant again with what we may do now} \
    {*}$::ms::env -body {
        ::ms::in
        c.conn feed [::ms::presence bob role visitor]
        set ::ms::events {}
        c.conn feed [::ms::presence me role moderator]
        list [::ms::told Presence -nick] [dict get [c muc occupant -jid $::ms::ROOM -nick bob] caps grant_voice]
    } -result {{{Presence me} {Presence bob}} 1}

test muc-corners-an-invitation-not-undone-by-a-passing-refusal \
    {the bookmark of an accepted invitation stands through a refusal that may pass; one that stays puts back the bookmark there was} \
    {*}$::ms::env -body {
        c bookmarks item -jid $::ms::ROOM -autojoin 0 -nick me -password old -onerror list
        c message ingestLive $::ms::ROOM?join [j message -from $::ms::ROOM -id i1 {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from friend@example.com
                j password -body fresh
            }
        }]
        set row [lindex [dict get [c message messagestore get latest $::ms::ROOM?join] messages] end]
        c muc accept_invite -chat $::ms::ROOM?join -id [dict get $row id]
        ::ms::says $::ms::OPEN
        set r {}
        foreach {cond type} {resource-constraint wait forbidden auth} {
            ::ms::refuse $cond $type
            set b [c bookmarks Row $::ms::ROOM]
            lappend r [list [dict get $b autojoin] [dict get $b password]]
            c muc join -jid $::ms::ROOM -nick me
        }
        set r
    } -result {{1 fresh} {0 old}}


# -- small answers -------------------------------------------------------------

test muc-corners-a-count-in-a-rooms-name \
    {a service that writes "Name (12)" (ejabberd) has the room's name and its occupants told apart} \
    {*}$::ms::env -body {
        set ::ms::answer {}
        c muc discover_rooms -jid muc.example.com -command {lappend ::ms::answer}
        set q [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -from muc.example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid a@muc.example.com -name "Trips (12)"
                j item -jid b@muc.example.com -name "Trips (to Rome)"
            }
        }]
        set ::ms::answer
    } -result {{{jid a@muc.example.com name Trips occupants 12} {jid b@muc.example.com name {Trips (to Rome)} occupants {}}}}

test muc-corners-the-rooms-avatar-taken-off \
    {set_avatar with no data keeps the rest of the room's vCard, writes no PHOTO, and our copy is forgotten} \
    {*}$::ms::env -body {
        ::ms::in
        set ::ms::answer {}
        c.conn clear
        c muc set_avatar -jid $::ms::ROOM -command {lappend ::ms::answer} -onerror {lappend ::ms::answer err}
        set q [lindex [c.conn get_written] end]
        ::ms::answer $q { j vCard -ns vcard-temp { j FN -body Room; j PHOTO { j BINVAL -body AAAA } } }
        set s [lindex [c.conn get_written] end]
        c.conn clear
        c.conn feed [j iq -type result -from $::ms::ROOM -id [xsearch $s -get @id]]
        list [xsearch $s -get @type] [lmap n [xsearch $s vCard *] { dict get $n tag }] $::ms::answer [llength [c.conn get_written]]
    } -result {set FN {{}} 0}

test muc-corners-hats-sessions-that-end-otherwise \
    {a listing shown while its session is open is the answer; a second form after ours is not taken for one} \
    {*}$::ms::env -body {
        ::ms::in [list {*}$::ms::OPEN $::ms::HATS]
        set ::ms::answer {}
        c muc hats -jid $::ms::ROOM -command {lappend ::ms::answer ok} -onerror {lappend ::ms::answer err}
        ::ms::answer [lindex [c.conn get_written] end] {
            j command -ns http://jabber.org/protocol/commands -node urn:xmpp:hats:commands:list -sessionid s1 -status executing {
                j x -ns jabber:x:data -type result { j field -var FORM_TYPE { j value -body urn:xmpp:hats:commands } }
            }
        }
        c muc create_hat -jid $::ms::ROOM -uri h1 -title One -command {lappend ::ms::answer ok} -onerror {lappend ::ms::answer err}
        foreach - {1 2} {
            ::ms::answer [lindex [c.conn get_written] end] {
                j command -ns http://jabber.org/protocol/commands -node urn:xmpp:hats:commands:create -sessionid s2 -status executing {
                    j actions { j complete }
                    j x -ns jabber:x:data -type form { j field -var hats#uri -type text-single }
                }
            }
        }
        set ::ms::answer
    } -result {ok {} err {The room did not complete the hats command (executing)}}

# -- asked of others, and nobody can say (client/ask.tcl) -----------------------

foreach {how cmd} {
    throws {apply {{args} { error "no store" }}}
    talks-nonsense {apply {{args} { return -1 }}}
    is-gone {::ends_nobody_here say}
} {
    test muc-corners-asked-of-one-that-$how \
        "an owner that $how is no yes: a line to a room we are out of waits for its join, what waits to hear what an open room is now waits on, and bookmarks' walk joins every room" \
        {*}$::ms::env -body {
            foreach q {takesFromOutside everClear holdsJoin} { c ask answer $q bad $cmd }
            ::ms::bookmark 0
            set ::ms::answer {}
            set r [c muc LineGate $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer}]
            lappend r $::ms::answer
            ::ms::says $::ms::OPEN
            c.conn feed [::ms::presence me self 1]
            lappend r $::ms::answer
            c.conn feed [::ms::changed]
            lappend r [c muc Restating $::ms::ROOM] \
                [c muc LineGate $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer}]
            foreach room {one two} {
                c bookmarks StoreItem $room@muc.example.com \
                    [j item -id $room@muc.example.com { j conference -ns urn:xmpp:bookmarks:1 -autojoin true { j nick -body me } }]
            }
            c bookmarks AutojoinAll
            lappend r [lmap room {one two} { c muc IsKnown $room@muc.example.com }]
        } -result {wait {} ok 1 wait {1 1}}
}

test muc-corners-a-room-said-ordinary \
    {a room is ordinary by its own word alone, said on this stream: not before it answered and has let us in, not as a MUX or a gateway's room (a form of ours whose kind cannot be read too), not while it is asked anew, not by an error, and not by the word of the stream before; nonsense is a no} \
    {*}$::ms::env -body {
        set says {{features kind} {
            set id [xsearch [lindex [::ms::asked get http://jabber.org/protocol/disco#info] end] -get @id]
            c.conn feed [j iq -type result -from $::ms::ROOM -id $id {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text
                    foreach f $features { j feature -var $f }
                    if {$kind ne ""} {
                        j x -ns jabber:x:data -type result {
                            j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/room/1 }
                            j field -var kind { j value -body $kind }
                        }
                    }
                }
            }]
        }}
        set r [list never [c muc SaidOrdinary $::ms::ROOM]]
        foreach {how features kind} [list open $::ms::OPEN "" ours [list {*}$::ms::OPEN https://ns.another.im/mux/0] "" \
                gateway $::ms::OPEN channel unread $::ms::OPEN {no kind} \
                field $::ms::OPEN {a word, https://ns.another.im/x/0}] {
            c muc join -jid $::ms::ROOM -nick me
            lappend r $how [c muc SaidOrdinary $::ms::ROOM]
            apply $says $features $kind
            lappend r [c muc SaidOrdinary $::ms::ROOM]
            c.conn feed [::ms::presence me self 1]
            lappend r [c muc SaidOrdinary $::ms::ROOM]
            if {$how eq "open"} {
                c.conn feed [::ms::changed]
                lappend r [c muc SaidOrdinary $::ms::ROOM]
                apply $says $features $kind
                lappend r [c muc SaidOrdinary $::ms::ROOM]
                ::ms::linkLost
                c.conn fire_state connected
                ::ms::up 0
                lappend r [c muc SaidOrdinary $::ms::ROOM]
            }
            c muc leave -jid $::ms::ROOM
            c.conn feed [::ms::presence me self 1 type unavailable]
        }
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says "" forbidden
        c.conn feed [::ms::presence me self 1]
        lappend r error [c muc SaidOrdinary $::ms::ROOM] nonsense [c muc SaidOrdinary ""] [c muc SaidOrdinary "a b@@"]
    } -result {never 0 open 0 0 1 0 1 0 ours 0 0 0 gateway 0 0 0 unread 0 0 0 field 0 0 0 error 0 nonsense 0 0}

test muc-corners-a-followed-room-said-ordinary \
    {a room followed over MUC/Sub alone is ordinary by its answer of this stream: not before it, not while it is asked again over a change (its earlier answer stands beside the question), and not on the next stream} \
    {*}$::ms::env -body {
        set private {muc_membersonly muc_nonanonymous}
        c muc SubRoom $::ms::ROOM
        set r [c muc SaidOrdinary $::ms::ROOM]
        ::ms::says $private
        lappend r [c muc SaidOrdinary $::ms::ROOM]
        c muc OnSubscribedConfig $::ms::ROOM [::ms::changed]
        lappend r [c muc Restating $::ms::ROOM] [dict get [c muc InfoOf $::ms::ROOM] fetched] [c muc SaidOrdinary $::ms::ROOM]
        ::ms::says $private
        lappend r [c muc SaidOrdinary $::ms::ROOM]
        ::ms::linkLost
        ::ms::up 0
        lappend r [c muc SaidOrdinary $::ms::ROOM]
    } -result {0 1 0 1 0 1 0}

foreach {where query} {
    a-feature { j feature -var https://ns.another.im/x/0 }
    an-identity { j identity -category conference -type https://ns.another.im/x/0 }
    a-form { j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/x/0 } } }
    a-field-of-roominfo { j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roominfo }
        j field -var {{https://ns.another.im/x/0}kind} { j value -body channel } } }
    its-value { j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roominfo }
        j field -var muc#roominfo_x { j value -body https://ns.another.im/x/0 } } }
    nothing-of-ours { j feature -var urn:example:x }
} {
    test muc-corners-a-room-that-names-us-by-$where \
        "a room we are in is ordinary if its answer names nothing of https://ns.another.im/ anywhere ($where)" \
        {*}$::ms::env -body {
            c muc join -jid $::ms::ROOM -nick me
            set id [xsearch [lindex [::ms::asked get http://jabber.org/protocol/disco#info] end] -get @id]
            c.conn feed [j iq -type result -from $::ms::ROOM -id $id {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text
                    foreach f $::ms::OPEN { j feature -var $f }
                    eval $query
                }
            }]
            c.conn feed [::ms::presence me self 1]
            c muc SaidOrdinary $::ms::ROOM
        } -result [expr {$where eq "nothing-of-ours"}]
}

# -- a way of its own into a room (client/ask.tcl roomWay) ----------------------
#
# WAY is what stands for the module that may have one: `closed` cannot say,
# `throws` fails in the verb, `no` hands the matter back at once, `later` takes
# it and finds the room an ordinary one, `takes` takes it for good.
proc corners_way {how args} {
    if {$how eq "closed"} { error "no store" }
    return [list corners_verb $how]
}
proc corners_verb {how verb room args} {
    lappend ::ms::verbs $verb
    switch -- $how {
        throws { error "the way is shut" }
        no { return 0 }
        takes { return 1 }
        later {
            switch -- $verb {
                accept { set plain [lindex $args 3] }
                invite { set plain [list {*}[lindex $args 1] {*}[lindex $args 0]] }
                byLink { set plain [lindex $args end] }
                rejoin { return 0 }
            }
            tacky::clock after 0 $plain
            return 1
        }
    }
}
# What three of the roads did: link, the room joined and what the caller
# heard; invite, whether the call failed and how many went; accept, the room
# joined, the refusals heard, the invitation still pending, a bookmark made.
proc corners_roads {how} {
    c ask answer roomWay mux [list corners_way $how]
    set ::ms::verbs {}
    set out {}
    # a link
    set ::ms::answer {}
    c muc join_by_link -uri "xmpp:$::ms::ROOM?join;password=TOKEN" -nick me \
        -command {lappend ::ms::answer ok} -onerror {lappend ::ms::answer}
    ::ms::pass 1
    lappend out link [c muc IsKnown $::ms::ROOM] $::ms::answer
    # an invitation of ours
    c.conn clear
    set failed [catch {c muc direct_invite -jid other@muc.example.com -to bob@example.com} err]
    ::ms::pass 1
    lappend out invite $failed [llength [lsearch -all -inline -index 1 [lmap st [c.conn get_written] {
        list - [expr {[xsearch $st x -ns jabber:x:conference] ne ""}]
    }] 1]]
    # one taken
    c message ingestLive third@muc.example.com?join [j message -from third@muc.example.com -id i1 {
        j x -ns http://jabber.org/protocol/muc#user {
            j invite -from friend@example.com
            j password -body fresh
        }
    }]
    set row [lindex [dict get [c message messagestore get latest third@muc.example.com?join] messages] end]
    set ::ms::answer {}
    c muc accept_invite -chat third@muc.example.com?join -id [dict get $row id] \
        -command list -onerror {lappend ::ms::answer}
    ::ms::pass 1
    lappend out accept [c muc IsKnown third@muc.example.com] [llength $::ms::answer] \
        [c message messagestore pendingInvite third@muc.example.com?join] \
        [expr {[c bookmarks Row third@muc.example.com] ne ""}]
    return $out
}

foreach {how want} {
    closed {link 0 1 invite 1 0 accept 0 1 1 0 {}}
    throws {link 0 {{the way is shut}} invite 1 0 accept 0 1 1 0 {byLink invite accept}}
    no     {link 1 {} invite 0 1 accept 1 0 1 1 {byLink invite accept}}
    later  {link 1 {} invite 0 1 accept 1 0 1 1 {byLink invite accept}}
    takes  {link 0 {} invite 0 0 accept 0 0 1 0 {byLink invite accept}}
} {
    test muc-corners-a-way-of-its-own-$how \
        "a room's way of its own that $how: one that fails fails the command, and nothing is written nor the invitation spent; one that hands the matter back, at once or later, has it done XEP-0045's way, once" \
        {*}$::ms::env -body {
            set r [corners_roads $how]
            # (the words of a question nobody could answer are ask's)
            if {$how eq "closed"} { lset r 2 [llength [lindex $r 2]] }
            list {*}$r $::ms::verbs
        } -result $want
}

foreach {how answer lines notices} {
    throws   {{args} { error "no store" }} 1 {- left}
    nonsense {{args} { if {[llength $args] == 2} { return "" }; return -1 }} 0 left
} {
test muc-corners-who-would-know-the-room-$how \
    {the module that knows such rooms broken: a line of the room it might open is not read, sealed or not, and where it raised the line stands unopened (message Unopened); a guest's mark counts for nothing; a notice that we were named is told as a mention; the room's own event is no notice, and a change of who belongs is filed from the presences} \
    {*}$::ms::env -body {
        foreach q {openedIn marksGuests takesMention tellsMembers} {
            c ask answer $q bad [list apply $answer]
        }
        ::ms::in $::ms::PRIVATE affil member
        c bookmarks item -jid other@muc.example.com -autojoin 0 -nick me -onerror list
        set said {}
        tacky listen message <Mentioned> {apply {{ev} { lappend ::ms::said [dict get $ev -body] }}}
        set ::ms::said {}
        catch {c.conn feed [j message -type groupchat -from $::ms::ROOM/ann -id l1 { j body -body "a line" }]}
        set lines [llength [dict get [c message messagestore get latest $::ms::ROOM?join] messages]]
        c.conn feed [j presence -from $::ms::ROOM/ann {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -jid ann@example.com/a {
                    j guest -ns https://ns.another.im/mux/0
                }
            }
        }]
        set guest [c muc IsGuest $::ms::ROOM ann@example.com]
        c.conn feed [j message -from other@muc.example.com {
            j mentions -ns urn:xmpp:mmn:0 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -ns jabber:client -type groupchat -from other@muc.example.com/bob -id m1 {
                        j body -body "me: hello"
                    }
                }
            }
        }]
        c.conn feed [j presence -type unavailable -from $::ms::ROOM/ann {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none -jid ann@example.com/a
                j status -code 321
            }
        }]
        set notices [lmap m [dict get [c message messagestore get latest $::ms::ROOM?join] messages] {
            dict getdef [dict getdef $m content {}] kind -
        }]
        c ask forget mux
        c ask owns https://ns.another.im/mux/0 bad {apply {{args} { error "no store" }}}
        ::tacky_messagestore TakeFaults
        list $lines $guest $::ms::said $notices [c muc OwnEvent $::ms::ROOM [j message -type groupchat -from $::ms::ROOM/ann {
            j event -ns https://ns.another.im/mux/0 -type joined
        }]]
    } -result [list $lines 0 {{me: hello}} $notices {}]
}
