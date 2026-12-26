# The states of our being in a room (muc.tcl), and every way from one to
# another: out, joining (asked, held by a CAPTCHA, waiting for the room's
# disco#info), in, leaving, followed over MUC/Sub, and what a link lost, a
# resume or a fresh stream makes of each. The single behaviours have their
# cases in test_muc.tcl; here are the pairs of them that nothing else holds.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

source [file join [file dirname [info script]] muc_rig.tcl]

# -- in and out, one state after the other -----------------------------------

test muc-states-the-plain-way {out, joining, in, leaving, out: what each question says of us} \
    {*}$::ms::env -body {
        set r [list [::ms::state]]
        c muc join -jid $::ms::ROOM -nick me
        lappend r [::ms::state]
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence me self 1]
        update
        lappend r [::ms::state]
        c muc leave -jid $::ms::ROOM
        lappend r [::ms::state]
        c.conn feed [::ms::presence me self 1 type unavailable]
        lappend r [::ms::state]
        list [join $r \n] [::ms::told {Joining Joined Left} -involuntary] [::ms::wrote]
    } -result {{joined 0 joining 0 leaving 0 known 0 now 0
joined 0 joining 1 leaving 0 known 1 now 0
joined 1 joining 0 leaving 0 known 1 now 1
joined 1 joining 0 leaving 1 known 1 now 0
joined 0 joining 0 leaving 0 known 0 now 0} {{Joining -} {Joined -} {Left 0}} {join me leave me}}

# How the room's word ends a stay, by the state it finds us in: the events,
# -involuntary, and whether we are in, joining or out after it.
foreach {name codes in joining leaving} {
    kick 307 {{Kicked - -} {Left 1 307} out} {joining} {{Kicked - -} {Left 0 307} out}
    ban 301 {{Banned - -} {Left 1 301} out} {joining} {{Banned - -} {Left 0 301} out}
    no-longer-a-member 321 {{Left 1 321} out} {joining} {{Left 0 321} out}
    members-only-now 322 {{Left 1 322} out} {joining} {{Left 0 322} out}
    shutdown 332 {{Left 1 332} out} {{Left 1 332} out} {{Left 0 332} out}
    technical-error {307 333} {{Left 1 {307 333}} out} {joining} {{Left 0 {307 333}} out}
} {
    foreach from {in joining leaving} {
        test muc-states-$name-while-$from "a removal with $codes while we are $from" \
            {*}$::ms::env -body {
                if {$from eq "joining"} {
                    c muc join -jid $::ms::ROOM -nick me
                    ::ms::says $::ms::OPEN
                } else {
                    ::ms::in
                }
                if {$from eq "leaving"} { c muc leave -jid $::ms::ROOM }
                set ::ms::events {}
                c.conn feed [::ms::presence me self 1 type unavailable codes $codes]
                update
                # (110 stands in every list of codes; not said here)
                set got [lmap e [::ms::told {Kicked Banned Left} -involuntary -codes] {
                    lreplace $e 2 2 [lsearch -all -inline -not -exact [lindex $e 2] 110]
                }]
                lappend got [expr {[c muc IsJoining $::ms::ROOM] ? "joining"
                    : [c muc is_joined -jid $::ms::ROOM] ? "in" : "out"}]
            } -result [set $from]
    }
}

foreach from {in joining leaving} {
    test muc-states-destroy-while-$from "the room destroyed while we are $from: told once, no <Left>, a join answered" \
        {*}$::ms::env -body {
            set ::ms::answer {}
            if {$from eq "joining"} {
                c muc join -jid $::ms::ROOM -nick me -command {lappend ::ms::answer ok} -onerror {lappend ::ms::answer}
                ::ms::says $::ms::OPEN
            } else {
                ::ms::in
            }
            if {$from eq "leaving"} { c muc leave -jid $::ms::ROOM }
            set ::ms::events {}
            c.conn feed [j presence -type unavailable -from $::ms::ROOM/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation none
                    j destroy -jid next@muc.example.com { j reason -body moved }
                    j status -code 110
                }
            }]
            update
            list [::ms::told {Left Destroyed} -altRoom -reason] $::ms::answer [c muc IsKnown $::ms::ROOM]
        } -result [list {{Destroyed next@muc.example.com moved}} \
            [expr {$from eq "joining" ? "{The room was destroyed}" : ""}] 0]
}

test muc-states-leave-before-the-join-went-out \
    {a leave while the join waits for the room's disco#info: no join presence follows it, and the join is answered} \
    {*}$::ms::env -body {
        set ::ms::answer {}
        c muc JoinIfExists -jid $::ms::ROOM -nick me -onerror {lappend ::ms::answer}
        c muc leave -jid $::ms::ROOM
        ::ms::says $::ms::OPEN
        update
        list [::ms::wrote] $::ms::answer [::ms::told {Joining Joined Left Error} -involuntary] [c muc IsKnown $::ms::ROOM]
    } -result {{leave me} {{Left the room}} {{Joining -} {Left 0}} 0}

# -- the link lost, and what follows -----------------------------------------

test muc-states-joining-link-lost-resumed \
    {a join out when the link went is not written again on a resumed stream: the room's answer comes behind it} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says $::ms::OPEN
        ::ms::linkLost
        c.conn clear
        ::ms::up 1
        set r [list [::ms::wrote] [::ms::state]]
        c.conn feed [::ms::presence me self 1]
        lappend r [c muc is_joined -jid $::ms::ROOM]
    } -result {{} {joined 0 joining 1 leaving 0 known 1 now 0} 1}

test muc-states-in-link-lost-resumed \
    {a stay is asked after once on a resumed stream, and holds; nothing is told of it} \
    {*}$::ms::env -body {
        ::ms::in
        ::ms::linkLost
        set r [list [::ms::state]]
        c.conn clear
        set ::ms::events {}
        ::ms::up 1
        lappend r [::ms::state] [::ms::wrote] [::ms::told {Left Joining Joined}] \
            [llength [lsearch -all [c.conn get_written] *urn:xmpp:ping*]]
    } -result {{joined 1 joining 0 leaving 0 known 1 now 1} {joined 1 joining 0 leaving 0 known 1 now 1} {} {} 1}

test muc-states-in-link-lost-fresh \
    {a stay of the old session ends on a fresh stream, <Left> -involuntary 1 with no code, and a room with no bookmark is not joined again} \
    {*}$::ms::env -body {
        ::ms::in
        ::ms::linkLost
        c.conn clear
        set ::ms::events {}
        ::ms::up 0
        list [::ms::state] [::ms::wrote] [::ms::told {Left Joining} -involuntary -codes]
    } -result {{joined 0 joining 0 leaving 0 known 0 now 0} {} {{Left 1 {}}}}

test muc-states-disconnect-while-in-and-joining \
    {a <Disconnect> answers the join, and drops the stay without a <Left>} \
    {*}$::ms::env -body {
        ::ms::in
        set ::ms::answer {}
        c muc join -jid other@muc.example.com -nick me -onerror {lappend ::ms::answer}
        set ::ms::events {}
        c.conn fire_disconnect gone
        update
        list $::ms::answer [::ms::told {Left Error Destroyed}] [c muc IsKnown $::ms::ROOM] \
            [c muc IsKnown other@muc.example.com]
    } -result {Disconnected {} 0 0}

test muc-states-captcha-hold-outlasts-the-join {a CAPTCHA holds the join its own time, and its answer gives the room the usual one again} \
    {*}$::ms::running -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says $::ms::OPEN
        c muc HoldJoin $::ms::ROOM 300000
        c.conn clear
        ::ms::pass 299000
        set r [list [::ms::wrote] [c muc IsJoining $::ms::ROOM]]
        c muc ResumeJoin $::ms::ROOM
        ::ms::pass 59000
        lappend r [::ms::wrote]
        ::ms::pass 2000
        lappend r [::ms::wrote]
        ::ms::pass 61000
        lappend r [::ms::wrote] [c muc IsKnown $::ms::ROOM]
    } -result {{} 1 {} {join me} {join me leave me} 0}

# -- followed over MUC/Sub ---------------------------------------------------

test muc-states-followed-then-joined-then-left \
    {a room followed over MUC/Sub answers from its events, from the stay while we are in, and from its events after it} \
    {*}$::ms::subEnv -body {
        proc ::ms::sees {} {
            list [c muc get_subject -jid $::ms::ROOM] [lsort [lmap o [c muc occupants -jid $::ms::ROOM] { dict get $o nick }]] \
                [c muc my_nick -jid $::ms::ROOM] [c muc is_joined -jid $::ms::ROOM]
        }
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence bob]
        ::ms::says $::ms::OPEN
        c muc OnSubscribedSubject $::ms::ROOM [j message -type groupchat -from $::ms::ROOM/bob { j subject -body one }]
        set r [list [::ms::sees]]
        c muc join -jid $::ms::ROOM -nick other
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence carol]
        c.conn feed [::ms::presence other self 1]
        c.conn feed [j message -type groupchat -from $::ms::ROOM/carol { j subject -body two }]
        lappend r [::ms::sees]
        c muc leave -jid $::ms::ROOM
        c.conn feed [::ms::presence other self 1 type unavailable]
        lappend r [::ms::sees]
    } -result {{one bob me 0} {two {carol other} other 1} {two bob me 0}}

foreach {how args told gone sub} {
    kicked {codes 307} {{Kicked bob}} {{room@muc.example.com kicked}} 1
    banned {codes 301 affil outcast} {{Banned bob}} {{room@muc.example.com banned}} 0
} {
    test muc-states-followed-$how "our removal ($how) told to a follower: mucsub hears it, the room's state [expr {$sub ? "kept" : "dropped"}]" \
        {*}$::ms::subEnv -body {
            c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol]
            ::ms::says $::ms::OPEN
            set ::ms::events {}
            c muc OnSubscribedPresence $::ms::ROOM [::ms::presence bob self 1 type unavailable jid $::ms::ME {*}$args]
            list [::ms::told {Kicked Banned Left Unavailable} -nick] [mockmucsub::gone] \
                [llength [c muc occupants -jid $::ms::ROOM]]
        } -result [list $told $gone $sub]
}

test muc-states-followed-others-come-and-go \
    {what a follower is told of others: an affiliation of ours once, a ban, a member made in the room} \
    {*}$::ms::subEnv -body {
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol jid carol@example.com/r]
        ::ms::says $::ms::PRIVATE
        set ::ms::events {}
        foreach p [list [::ms::presence "x" affil admin jid $::ms::ME] [::ms::presence "x" affil admin jid $::ms::ME] \
                [::ms::presence carol affil member jid carol@example.com/r] \
                [::ms::presence carol affil outcast jid carol@example.com/r type unavailable codes 301]] {
            c muc OnSubscribedPresence $::ms::ROOM $p
        }
        list [::ms::told {AffiliationChanged} -target -affiliation] [::ms::told {Presence Banned Unavailable} -nick] \
            [dict get [c muc MemberList $::ms::ROOM] members]
    } -result {{{AffiliationChanged user@test.example.com admin}} {{Presence carol} {Banned carol} {Unavailable carol}} {}}

# -- what the other modules ask, state by state --------------------------------
#
# message.tcl and omemo.tcl decide by these whether a line goes, waits or
# fails. One table: a state, and each question's answer in it.

namespace eval ::ms {
    variable reach {
        no-stream { ::ms::bookmark 1; ::ms::says $::ms::OPEN; c.conn feed [::ms::presence me self 1]; ::ms::linkLost }
        unknown {}
        bookmarked { ::ms::bookmark 0 }
        autojoin { ::ms::bookmark 1; ::ms::refuse forbidden }
        autojoin-waits { ::ms::bookmark 1; ::ms::refuse resource-constraint wait }
        left {
            ::ms::in
            c muc leave -jid $::ms::ROOM
            c.conn feed [::ms::presence me self 1 type unavailable]
        }
        joining { c muc join -jid $::ms::ROOM -nick me; ::ms::says $::ms::OPEN }
        in { ::ms::in }
        in-gap { ::ms::in; ::ms::linkLost; c.conn fire_state connected }
        in-stale { ::ms::in; ::ms::linkLost; ::ms::upNoIdle }
        leaving { ::ms::in; c muc leave -jid $::ms::ROOM }
    }
}

# {InRoomNow WaitsOutside OutForNow MeantOrIn AwayOpen OnlyWasOpen Heard Restating}
foreach {name want} {
    no-stream       {1 0 0 1 1 1 1 0}
    unknown         {0 0 0 0 0 0 0 0}
    bookmarked      {0 0 0 0 0 0 0 0}
    autojoin        {0 0 0 0 0 0 0 0}
    autojoin-waits  {0 1 1 1 0 0 0 0}
    left            {0 0 0 0 1 1 1 0}
    joining         {0 1 0 1 0 1 1 0}
    in              {1 0 0 1 0 1 1 0}
    in-gap          {1 0 0 1 1 1 1 0}
    in-stale        {0 0 0 1 1 1 1 0}
    leaving         {0 0 0 0 0 1 1 0}
} {
    test muc-states-asked-$name "what the other modules are told of a room: $name" \
        {*}$::ms::env -body {
            eval [dict get $::ms::reach $name]
            lmap q {InRoomNow WaitsOutside OutForNow MeantOrIn AwayOpen OnlyWasOpen Heard Restating} {
                c muc $q $::ms::ROOM
            }
        } -result $want
}

# The two gates: what each answers, whether it made a join, and what became of
# the ask once a room that takes us has taken us.
foreach {name pm line replay} {
    no-stream       {go {} {}} {go {} {}} {go {} {}}
    unknown         {wait {} {{You are not in this room}}} {go {} {}} {absent {} {}}
    bookmarked      {wait {join me} ok} {wait {join me} ok} {wait {join me} ok}
    autojoin        {wait {join me} ok} {wait {join me} ok} {wait {join me} ok}
    autojoin-waits  {hold {} {}} {hold {} {}} {hold {} {}}
    left            {wait {join me} ok} {wait {join me} ok} {absent {} {}}
    joining         {wait {} ok} {wait {} ok} {wait {} ok}
    in              {go {} {}} {go {} {}} {go {} {}}
    in-gap          {wait {} {}} {wait {} {}} {wait {} {}}
    in-stale        {wait {join me} ok} {wait {join me} ok} {wait {join me} ok}
    leaving         {refuse {} {}} {refuse {} {}} {refuse {} {}}
} {
    foreach {gate want} [list PmGate $pm LineGate $line {LineGate replay} $replay] {
        test muc-states-[string map {{ } -} $gate]-$name "a message at the gate of a room: $name ($gate)" \
            {*}$::ms::env -body {
                eval [dict get $::ms::reach $name]
                c.conn clear
                set ::ms::answer {}
                set said [c muc [lindex $gate 0] $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer} \
                    {*}[expr {[llength $gate] == 2 ? 1 : ""}]]
                update
                catch { ::ms::says $::ms::OPEN }
                set joins [::ms::wrote]
                if {$name ne "no-stream"} { c.conn feed [::ms::presence me self 1] }
                update
                list $said $joins $::ms::answer
            } -result $want
    }
}

# -- what the room's privacy decides -------------------------------------------
#
# Who reads a room (members-only, addresses shown) is what omemo.tcl seals for
# and what lets a line go in the clear: no answer may say more than is known.

test muc-states-private-open-private \
    {a private room opened and closed again while we are in it: its readers are forgotten, and asked for anew; until it has said what it is now, it is not heard} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil owner jid $::ms::ME
        set r [list [::ms::reads]]
        ::ms::lists {owner {user@test.example.com} member {bob@example.com}}
        lappend r [::ms::reads]
        foreach what [list $::ms::OPEN $::ms::PRIVATE] {
            c.conn clear
            c.conn feed [::ms::changed]
            lappend r [::ms::reads]
            ::ms::says $what
            update
            lappend r "[::ms::reads] asked [::ms::listsAsked]"
        }
        list [join $r \n] [::ms::told PrivacyChanged -was -reasons]
    } -result {{{} heard 1 pending {user@test.example.com owner}
{} heard 1 complete {user@test.example.com owner bob@example.com member}
{} heard 1 complete {user@test.example.com owner bob@example.com member}
{not_members_only anonymous} heard 1 none {} asked 0
{not_members_only anonymous} heard 0 none {}
{} heard 1 pending {user@test.example.com owner} asked 3} {{PrivacyChanged unknown {}} {PrivacyChanged {} {not_members_only anonymous}} {PrivacyChanged {not_members_only anonymous} {}}}}

test muc-states-followed-open-made-private \
    {a room followed over MUC/Sub alone that says its configuration changed is not heard until it has said what it is} \
    {*}$::ms::subEnv -body {
        c muc OnSubscribedPresence $::ms::ROOM [::ms::presence carol]
        ::ms::says $::ms::OPEN
        set r [list [::ms::reads]]
        c muc OnSubscribedConfig $::ms::ROOM [::ms::changed]
        lappend r [::ms::reads]
        ::ms::says "" remote-server-timeout
        lappend r [::ms::reads]
        c muc OnSubscribedConfig $::ms::ROOM [::ms::changed]
        ::ms::says $::ms::PRIVATE
        lappend r [::ms::reads]
        join $r \n
    } -result {{not_members_only anonymous} heard 1 none {}
{not_members_only anonymous} heard 0 none {}
{not_members_only anonymous} heard 0 none {}
{} heard 1 none {}}

test muc-states-refused-lists-are-known-only-from-inside \
    {the lists refused, the readers are those the presences show, while the room has us on this stream; read otherwise as not known, never as nobody} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil member jid $::ms::ME
        foreach q [::ms::asked get http://jabber.org/protocol/muc#admin] {
            c.conn feed [j iq -type error -from $::ms::ROOM -id [xsearch $q -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r]
        set r [list [::ms::reads]]
        ::ms::linkLost
        ::ms::upNoIdle
        lappend r [::ms::reads]
        update
        lappend r [::ms::reads]
        join $r \n
    } -result {{} heard 1 presence {user@test.example.com member bob@example.com member}
{} heard 1 none {user@test.example.com member bob@example.com member}
{} heard 1 none {}}

test muc-states-a-list-asked-before-the-room-opened-is-not-taken \
    {the answers to lists asked of a private room come after it opened: no reader is made of them} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil owner jid $::ms::ME
        set old [::ms::asked get http://jabber.org/protocol/muc#admin]
        c.conn feed [::ms::changed 172]
        ::ms::says $::ms::OPEN
        ::ms::lists {member {bob@example.com}}
        ::ms::reads
    } -result {{not_members_only anonymous} heard 1 none {}}

test muc-states-kept-privacy-outlives-the-stay \
    {what a room said it is is kept past the stay and the stream: a private one left reads as private, its members as not known} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil owner jid $::ms::ME
        ::ms::lists {member {bob@example.com}}
        c muc leave -jid $::ms::ROOM
        c.conn feed [::ms::presence me self 1 type unavailable]
        set r [list [::ms::reads]]
        c muc join -jid $::ms::ROOM -nick me
        lappend r [::ms::reads]
        c.conn feed [::ms::presence bob affil member jid bob@example.com/r]
        lappend r [::ms::reads]
        ::ms::says "" service-unavailable
        c.conn feed [::ms::presence me self 1 affil owner jid $::ms::ME]
        update
        lappend r [::ms::reads]
        join $r \n
    } -result {{} heard 1 none {}
{} heard 1 none {}
{} heard 1 none {bob@example.com member}
{} heard 1 pending {bob@example.com member user@test.example.com owner}}
