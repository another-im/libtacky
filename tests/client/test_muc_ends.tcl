# How a stay in a room, a join of one and what waits for either end where the
# room, the link or the server does the unexpected (muc.tcl): each case here
# was a fault once.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
source [file join [file dirname [info script]] muc_rig.tcl]

# A MUX channel followed over MUC/Sub alone, its member lists asked as omemo
# asks them (muc SubChannel).
set ends_channel $::ms::subEnv
dict append ends_channel -setup "\nset ::ms::was \[info class definition ::tacky_mux IsOmemoChannel\]\nmock_proc tacky_mux IsOmemoChannel {jid} { return 1 }"
dict set ends_channel -cleanup "mock_proc tacky_mux IsOmemoChannel {*}\$::ms::was\n[dict get $ends_channel -cleanup]"

test muc-ends-followed-channel-private-again-asks-its-readers \
    {a channel followed alone that opens and closes again: its readers are not known until its lists are in again, never read as nobody} \
    {*}$ends_channel -body {
        c muc FollowChannel $::ms::ROOM
        ::ms::says $::ms::PRIVATE
        ::ms::lists {member {bob@example.com}}
        set r [list [::ms::reads]]
        c muc OnSubscribedConfig $::ms::ROOM [::ms::changed]
        ::ms::says $::ms::OPEN
        lappend r [::ms::reads]
        c.conn clear
        c muc OnSubscribedConfig $::ms::ROOM [::ms::changed]
        ::ms::says $::ms::PRIVATE
        lappend r "[::ms::reads] asked [::ms::listsAsked] others [c omemo RoomOthers $::ms::ROOM]"
        ::ms::lists {member {carol@example.com}}
        lappend r "[::ms::reads] others [c omemo RoomOthers $::ms::ROOM]"
        join $r \n
    } -result {{} heard 1 complete {bob@example.com member}
{not_members_only anonymous} heard 1 none {}
{} heard 1 pending {} asked 3 others unknown
{} heard 1 complete {carol@example.com member} others others}

test muc-ends-left-with-the-link-down \
    {a room left while the link was down is told as left by us at the fresh stream, and not joined again} \
    {*}$::ms::env -body {
        ::ms::bookmark 1
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence me self 1]
        ::ms::linkLost
        c muc leave -jid $::ms::ROOM
        set ::ms::events {}
        c.conn clear
        ::ms::up 0
        list [::ms::told {Left Joining} -involuntary] [::ms::wrote] [c muc IsKnown $::ms::ROOM]
    } -result {{{Left 0}} {} 0}

set ends_guest [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222 -username user -password pass -resource res -anonymous 1
} -bound-jid user@test.example.com/res -extra-setup {tacky::clock freeze; ::ms::watch}]

foreach how {fresh disconnect} {
    test muc-ends-guest-left-then-$how "a room a guest left is not joined again on the next stream ($how); one they were in is" \
        {*}$ends_guest -body {
            ::ms::in
            c muc join -jid other@muc.example.com -nick me
            c.conn feed [j presence -from other@muc.example.com/me {
                j x -ns http://jabber.org/protocol/muc#user { j item -role participant; j status -code 110 }
            }]
            if {$how eq "fresh"} { ::ms::linkLost }
            c muc leave -jid $::ms::ROOM
            if {$how eq "disconnect"} { c.conn fire_disconnect gone; update }
            c.conn clear
            ::ms::up 0
            list [::ms::wrote] [c muc IsKnown $::ms::ROOM] [c muc IsJoining other@muc.example.com]
        } -result {{} 0 1}
}

foreach how {closed throws no} {
    test muc-ends-guest-rejoins-plainly-$how \
        "a guest's room on a new stream, its way of its own $how: joined as a room is" \
        {*}$ends_guest -body {
            ::ms::in
            c ask answer roomWay mux [list apply {{how room} {
                if {$how eq "closed"} { error "no store" }
                list apply {{how verb args} { if {$how eq "throws"} { error shut }; return 0 }} $how
            }} $how]
            c.conn fire_disconnect gone; update
            c.conn clear
            ::ms::up 0
            list [::ms::wrote] [c muc IsJoining $::ms::ROOM]
        } -result {{join me} 1}
}

test muc-ends-join-nick-the-server-rewrites \
    {our presence under the join's nick as the server writes it (no 210, no id) is the join's answer; under another it is not} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick "\uFF21nna"
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence Bob self 1]
        set r [c muc is_joined -jid $::ms::ROOM]
        c.conn feed [::ms::presence Anna self 1]
        lappend r [c muc is_joined -jid $::ms::ROOM] [c muc my_nick -jid $::ms::ROOM]
    } -result {0 1 Anna}

test muc-ends-nick-change-the-server-rewrites \
    {a nick change the server writes its own way (NFKC, no 210) is the change made: the join under it is answered, our presence goes on} \
    {*}$::ms::env -body {
        ::ms::in
        set ::ms::answer {}
        c muc join -jid $::ms::ROOM -nick "\uFF21nna" -command {lappend ::ms::answer} -onerror {lappend ::ms::answer err}
        c.conn feed [::ms::presence me self 1 type unavailable codes 303 to Anna]
        c.conn feed [::ms::presence Anna self 1]
        c.conn clear
        c muc status -jid $::ms::ROOM -show away
        update
        list $::ms::answer [::ms::wrote]
    } -result {{{jid room@muc.example.com nick Anna}} {presence Anna}}

test muc-ends-nick-change-never-answered \
    {a nick change the room never answers is over after two minutes of a live link: the join under it is refused, what waited goes under the nick we have} \
    {*}$::ms::env -body {
        ::ms::in
        set ::ms::answer {}
        c muc join -jid $::ms::ROOM -nick Anna -onerror {lappend ::ms::answer}
        c muc status -jid $::ms::ROOM -show away
        ::ms::linkLost
        ::ms::pass 90000
        ::ms::up 1
        c.conn clear
        ::ms::pass 119000
        set r [list $::ms::answer [::ms::wrote]]
        ::ms::pass 2000
        lappend r $::ms::answer [::ms::wrote]
    } -result {{} {} {{The room did not answer the nick change}} {presence me}}

test muc-ends-captcha-hold-over-a-lost-link \
    {a join a CAPTCHA holds keeps what is left of the challenge's time over a link lost and resumed} \
    {*}$::ms::running -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says $::ms::OPEN
        c muc HoldJoin $::ms::ROOM 600000
        ::ms::pass 100000
        ::ms::linkLost
        ::ms::pass 150000
        ::ms::up 1
        c.conn clear
        ::ms::pass 345000
        set r [list [::ms::wrote] [c muc IsJoining $::ms::ROOM]]
        ::ms::pass 10000
        lappend r [::ms::wrote]
    } -result {{} 1 {join me}}

test muc-ends-captcha-hold-ends-with-its-stream \
    {on a fresh stream the join is asked again, on the room's usual time: the challenge went with the stream it came on} \
    {*}$::ms::running -body {
        c muc join -jid $::ms::ROOM -nick me
        ::ms::says $::ms::OPEN
        c muc HoldJoin $::ms::ROOM 600000
        ::ms::linkLost
        c.conn clear
        ::ms::up 0
        set r [list [::ms::wrote]]
        ::ms::pass 61000
        lappend r [::ms::wrote]
    } -result {{join me} {join me join me}}

test muc-ends-join-from-a-callback-is-the-hosts \
    {a join made from inside the answer or the events of the library's own (JoinIfExists, JoinHidden) is a plain one} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick me -onerror {apply {{t} { c muc join -jid new@muc.example.com -nick me }}}
        c.conn clear
        c muc JoinIfExists -jid $::ms::ROOM -nick other
        c bus subscribe ::ends mucHidden:<Joining> {apply {{args} {
            c bus unsubscribe ::ends
            c muc join -jid third@muc.example.com -nick me
        }}}
        c muc JoinHidden -jid call@muc.example.com -nick x -command list
        list [lmap st [c.conn get_written] {
            if {[dict get $st tag] ne "presence"} continue
            jid bare [xsearch $st -get @to]
        }] [c muc IsHidden third@muc.example.com] [c muc IsHidden call@muc.example.com]
    } -result {{new@muc.example.com call@muc.example.com third@muc.example.com} 0 1}

test muc-ends-channel-with-requirements-has-no-room-state \
    {a channel that refuses the join with <requires/> keeps no failed join: its bookmark reads idle, and no join waits} \
    {*}$::ms::env -body {
        ::ms::bookmark 1
        ::ms::says $::ms::OPEN
        c.conn feed [j presence -from $::ms::ROOM/me -type error {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j requires -ns https://ns.another.im/mux/0
            }
        }]
        list [::ms::told Error -error] [c bookmarks RoomState $::ms::ROOM] [c bookmarks JoinWaits $::ms::ROOM]
    } -result {{{Error feature-not-implemented}} idle 0}

foreach {how want} {
    disconnect disconnected shutdown removed destroy destroyed leave left timeout remote-server-timeout
} {
    test muc-ends-hidden-join-answered-$how "a hidden join that ends before the room has us ($how) is answered, once" \
        {*}$::ms::running -body {
            set ::ms::answer {}
            c muc JoinHidden -jid $::ms::ROOM -nick me -command {lappend ::ms::answer}
            switch $how {
                disconnect { c.conn fire_disconnect gone }
                shutdown { c.conn feed [::ms::presence me self 1 type unavailable codes 332] }
                destroy {
                    c.conn feed [j presence -type unavailable -from $::ms::ROOM/me {
                        j x -ns http://jabber.org/protocol/muc#user { j destroy; j status -code 110 }
                    }]
                }
                leave {
                    c muc leave -jid $::ms::ROOM
                    c.conn feed [::ms::presence me self 1 type unavailable]
                }
                timeout { ::ms::pass 130000 }
            }
            update
            list $::ms::answer [c muc IsKnown $::ms::ROOM]
        } -result [list [list [list error $want]] 0]
}

test muc-ends-an-occupant-of-an-invisible-nick-leaves \
    {an occupant whose nick is nothing but what a server's mapping drops is no nick change of ours: they leave as anybody does} \
    {*}$::ms::env -body {
        ::ms::in
        c.conn feed [::ms::presence \u200d]
        c.conn feed [::ms::presence \u200d type unavailable]
        list [llength [::ms::told Unavailable]] [llength [c muc occupants -jid $::ms::ROOM]]
    } -result {1 1}

test muc-ends-hidden-join-superseded \
    {a second join of a hidden room over the first, or a host's own, answers the first's caller {error superseded}, and the second's as it ends} \
    {*}$::ms::env -body {
        set ::ms::answer {}
        c muc JoinHidden -jid $::ms::ROOM -nick a1 -command {lappend ::ms::answer one}
        c muc JoinHidden -jid $::ms::ROOM -nick b2 -command {lappend ::ms::answer two}
        c.conn feed [::ms::presence b2 self 1]
        set r [list $::ms::answer]
        set ::ms::answer {}
        c muc JoinHidden -jid call@muc.example.com -nick a1 -command {lappend ::ms::answer one}
        catch { c muc join -jid call@muc.example.com -nick me }
        lappend r $::ms::answer [c muc IsHidden call@muc.example.com]
    } -result {{one {error superseded} two {jid room@muc.example.com nick b2 created 0}} {one {error superseded}} 0}

test muc-ends-hidden-join-with-a-bad-nick-leaves-the-one-before \
    {a hidden join refused before it is written (its nick is none) is answered itself, and the one that is out goes on} \
    {*}$::ms::env -body {
        set ::ms::answer {}
        c muc JoinHidden -jid $::ms::ROOM -nick a1 -command {lappend ::ms::answer one}
        c muc JoinHidden -jid $::ms::ROOM -nick "" -command {lappend ::ms::answer two}
        c.conn feed [::ms::presence a1 self 1]
        set ::ms::answer
    } -result {two {error jid-malformed} one {jid room@muc.example.com nick a1 created 0}}

foreach how {leave destroy disconnect} {
    test muc-ends-hidden-room-joined-again-from-its-end-$how \
        "a hidden room joined again by a listener of its end ($how): the old join is told superseded, never that the new one ended" \
        {*}$::ms::env -body {
            set ::ms::answer {}
            c muc JoinHidden -jid $::ms::ROOM -nick a1 -command {lappend ::ms::answer}
            foreach ev {<Left> <Destroyed>} {
                c bus subscribe ::ends mucHidden:$ev {apply {{args} {
                    c bus unsubscribe ::ends
                    c muc JoinHidden -jid $::ms::ROOM -nick b2 -command {lappend ::ms::answer}
                }}}
            }
            switch $how {
                leave {
                    c muc leave -jid $::ms::ROOM
                    c.conn feed [::ms::presence a1 self 1 type unavailable]
                }
                destroy {
                    c.conn feed [j presence -type unavailable -from $::ms::ROOM/a1 {
                        j x -ns http://jabber.org/protocol/muc#user { j destroy; j status -code 110 }
                    }]
                }
                disconnect {
                    c.conn fire_disconnect gone
                    c muc JoinHidden -jid $::ms::ROOM -nick b2 -command {lappend ::ms::answer}
                }
            }
            update
            set r [list $::ms::answer]
            c.conn feed [::ms::presence b2 self 1]
            lappend r [lindex $::ms::answer end]
        } -result {{{error superseded}} {jid room@muc.example.com nick b2 created 0}}
}

foreach {how args want} {
    leave {} {{Left me 0}}
    destroy {} {{Destroyed - -}}
} {
    test muc-ends-join-under-a-rewritten-nick-$how \
        "a join out under a nick the server writes its own way, no id echoed, ends with the room's word to that nick ($how), not with its clock" \
        {*}$::ms::env -body {
            c muc join -jid $::ms::ROOM -nick "\uFF21nna"
            ::ms::says $::ms::OPEN
            if {$how eq "leave"} { c muc leave -jid $::ms::ROOM }
            c.conn feed [j presence -type unavailable -from $::ms::ROOM/Anna {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation none
                    if {$how eq "destroy"} { j destroy }
                    j status -code 110
                }
            }]
            list [c muc IsKnown $::ms::ROOM] [lmap e [::ms::told {Left Destroyed}] { lindex $e 0 }]
        } -result [list 0 [lindex $want 0 0]]
}

test muc-ends-an-occupant-of-a-like-nick-leaves \
    {in a room we are in, another occupant whose nick is ours but for its letters' form (no 110) leaves alone} \
    {*}$::ms::env -body {
        c muc join -jid $::ms::ROOM -nick Anna
        ::ms::says $::ms::OPEN
        c.conn feed [::ms::presence \uFF21nna]
        c.conn feed [::ms::presence Anna self 1]
        c.conn feed [::ms::presence \uFF21nna type unavailable]
        list [c muc is_joined -jid $::ms::ROOM] [llength [::ms::told Unavailable]]
    } -result {1 1}

# The room's own notice that $real has $affil now.
proc ::ms::affiliated {real affil} {
    variable ROOM
    j message -from $ROOM { j x -ns http://jabber.org/protocol/muc#user { j item -affiliation $affil -jid $real } }
}

test muc-ends-followed-channel-after-a-stay-asks-its-readers \
    {a channel followed alone, then joined, its members changed meanwhile, then left: the list from before the stay is not read again, nobody is taken for known} \
    {*}$ends_channel -body {
        c muc FollowChannel $::ms::ROOM
        ::ms::says $::ms::PRIVATE
        ::ms::lists {member {bob@example.com}}
        set r [list [::ms::reads]]
        ::ms::in $::ms::PRIVATE affil member jid $::ms::ME
        ::ms::lists {member {bob@example.com user@test.example.com}}
        c.conn feed [::ms::affiliated bob@example.com none]
        c.conn feed [::ms::affiliated carol@example.com member]
        lappend r [::ms::reads]
        c muc leave -jid $::ms::ROOM
        c.conn feed [::ms::presence me self 1 type unavailable]
        lappend r "[::ms::reads] others [c omemo RoomOthers $::ms::ROOM]"
        c.conn clear
        c muc FollowChannel $::ms::ROOM
        ::ms::lists {member {carol@example.com user@test.example.com}}
        lappend r [::ms::reads]
        join $r \n
    } -result {{} heard 1 complete {bob@example.com member}
{} heard 1 complete {user@test.example.com member carol@example.com member}
{} heard 1 none {} others unknown
{} heard 1 complete {carol@example.com member user@test.example.com member}}

foreach how {refused unanswered} {
    test muc-ends-join-from-the-end-of-one-$how \
        "a join made by a listener of the <Left -failed> of one $how stands: that one's end does not take it away" \
        {*}$::ms::running -body {
            set ::ms::answer {}
            c muc join -jid $::ms::ROOM -nick me
            ::ms::says $::ms::OPEN
            c.conn feed [::ms::presence bob]
            c bus subscribe ::ends muc:<Left> {apply {{args} {
                c bus unsubscribe ::ends
                c muc join -jid $::ms::ROOM -nick two -command {lappend ::ms::answer}
            }}}
            if {$how eq "refused"} { ::ms::refuse conflict } else { ::ms::pass 121000 }
            set r [c muc IsKnown $::ms::ROOM]
            c.conn feed [::ms::presence two self 1]
            list $r $::ms::answer
        } -result {1 {{jid room@muc.example.com nick two}}}
}

test muc-ends-somebody-back-ends-the-leaves-that-were-theirs \
    {a leave in its grace ends with whoever comes back by nick, real JID or occupant id; every other one stays, and none is left behind} \
    {*}$::ms::env -body {
        ::ms::in $::ms::PRIVATE affil owner jid $::ms::ME
        foreach {nick real occ} {a a@example.com/1 oa a2 a@example.com/2 oa b b@example.com/1 ob d d@example.com/1 od e e@example.com/1 oe} {
            c.conn feed [::ms::presence $nick affil member jid $real occ $occ]
        }
        foreach {nick real occ} {a a@example.com/1 oa a2 a@example.com/2 oa b b@example.com/1 ob d d@example.com/1 od e e@example.com/1 oe} {
            c.conn feed [::ms::presence $nick affil member jid $real occ $occ type unavailable]
        }
        update
        c bus subscribe ::ms muc:<PeopleChanged> {::ms::note PeopleChanged}
        # a's JID under another nick, b's id alone, d's nick alone
        c.conn feed [::ms::presence new affil member jid a@example.com/3 occ ox]
        c.conn feed [::ms::presence other affil member occ ob]
        c.conn feed [::ms::presence d affil member]
        update
        set r [lsort [lmap p [dict get [c muc people -jid $::ms::ROOM] people] {
            if {![dict get $p present]} continue
            dict get $p nick
        }]]
        set ::ms::events {}
        ::ms::pass 6000
        list $r [llength [::ms::told PeopleChanged]] [info exists [lindex [c.muc.absentees info vars LeavingBy] 0](room@muc.example.com)]
    } -result {{d e me new other} 1 0}

set ends_store /tmp/muc-ends-[pid].aps
set ends_key [::tacky::crypto::random 32]
proc ends_client {name} {
    tacky_client $name -host test.example.com -username user -password pass -resource res \
        -store-path $::ends_store -rawkey $::ends_key
}

test muc-ends-the-roster-of-the-absent-is-written-once-a-second \
    {the first change of a room's roster is written with its turn, those of the next second together; what is due is written at once as the stream or the client ends} \
    {*}$::ms::env -body {
        proc ::ms::stored {{of c}} {
            set text [[$of store] module_get_text [$of account_id] muc_people $::ms::ROOM]
            lsort [dict keys $text]
        }
        proc ::ms::belongs {who {of c}} {
            $of muc AbsentPut $::ms::ROOM [dict create jid $who@example.com affiliation member]
            update
        }
        ::ms::belongs a
        set r [list [::ms::stored]]
        ::ms::belongs b
        ::ms::belongs d
        lappend r [::ms::stored]
        ::ms::pass 1000
        lappend r [::ms::stored]
        ::ms::belongs e
        c.conn fire_disconnect gone
        lappend r [::ms::stored]
        # The client closed before the second is over, opened again.
        ends_client ::ends1
        foreach who {a b} { ::ms::belongs $who ::ends1 }
        lappend r [::ms::stored ::ends1]
        ::ends1 destroy
        ends_client ::ends2
        lappend r [::ms::stored ::ends2]
        ::ends2 destroy
        join $r \n
    } -cleanup "[dict get $::ms::env -cleanup]\nforeach f \[glob -nocomplain \$::ends_store*\] { file delete \$f }" \
    -result {a@example.com
a@example.com
a@example.com b@example.com d@example.com
a@example.com b@example.com d@example.com e@example.com
a@example.com
a@example.com b@example.com}

# The room's answer to the iq of ours.
proc ::ms::reply {iq body} {
    variable ROOM
    c.conn feed [j iq -type result -from $ROOM -id [xsearch $iq -get @id] $body]
}

foreach how {gone unanswered refused notroom removed destroyed} {
    test muc-ends-join-again-from-the-answer-of-one-$how \
        "a caller that joins the same room again from inside its join's refusal ($how) has that join: the end of the first does not take it away" \
        {*}$::ms::running -body {
            set ::ms::answer {}
            set again {apply {{text} {
                c muc join -jid $::ms::ROOM -nick two -command {lappend ::ms::answer}
            }}}
            c muc [expr {$how eq "gone" ? "JoinIfExists" : "join"}] -jid $::ms::ROOM -nick me -onerror $again
            switch $how {
                refused { ::ms::says $::ms::OPEN; ::ms::refuse conflict }
                gone { ::ms::says "" item-not-found }
                unanswered { ::ms::says $::ms::OPEN; ::ms::pass 121000 }
                notroom {
                    ::ms::reply [lindex [::ms::asked get http://jabber.org/protocol/disco#info] end] {
                        j query -ns http://jabber.org/protocol/disco#info { j identity -category account -type registered }
                    }
                }
                removed { c.conn feed [::ms::presence me self 1 type unavailable codes 332] }
                destroyed {
                    c.conn feed [j presence -type unavailable -from $::ms::ROOM/me {
                        j x -ns http://jabber.org/protocol/muc#user { j destroy; j status -code 110 }
                    }]
                }
            }
            c.conn feed [::ms::presence two self 1]
            set ::ms::answer
        } -result {{jid room@muc.example.com nick two}}
}

test muc-ends-join-from-the-end-of-an-earlier-stay \
    {a listener of the <Left -failed> told as an earlier stay ends, joining the room under another nick: that join keeps the occupants it hears of, and one that leaves makes no entry of the room again} \
    {*}$::ms::env -body {
        set r {}
        foreach how {join gone} {
            c muc join -jid $::ms::ROOM -nick me
            c.conn feed [::ms::presence bob]
            c bus subscribe ::ends muc:<Left> [list apply {{how args} {
                c bus unsubscribe ::ends
                if {$how eq "join"} {
                    c muc join -jid $::ms::ROOM -nick two
                } else {
                    c muc CleanupRoom $::ms::ROOM
                }
            }} $how]
            if {[catch { c.conn feed [::ms::presence me self 1 type unavailable codes 307] } err]} { lappend r $err }
            lappend r [c muc IsKnown $::ms::ROOM]
            if {[catch { c muc status -jid $::ms::ROOM -show away } err]} { lappend r $err }
            catch { c muc CleanupRoom $::ms::ROOM }
        }
        set r
    } -result {1 0}

test muc-ends-hidden-channel-with-requirements-is-the-buss-alone \
    {a hidden room that refuses the join with <requires/> is told on the bus as hidden, never to the host} \
    {*}$::ms::env -body {
        foreach bus {muc mucHidden} {
            c bus subscribe ::ends $bus:<Error> [list apply {{bus args} { lappend ::ms::answer $bus }} $bus]
        }
        set ::ms::answer {}
        c muc JoinHidden -jid $::ms::ROOM -nick me -command list
        c.conn feed [j presence -from $::ms::ROOM/me -type error {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j requires -ns https://ns.another.im/mux/0
            }
        }]
        list $::ms::answer [c muc IsHidden $::ms::ROOM]
    } -result {mucHidden 0}

test muc-ends-invitation-refused-joins-by-the-bookmark-there-was \
    {an accepted invitation refused for good gives back the bookmark there was, and the join that one asks for, made inside the refusal, stands} \
    {*}$::ms::env -body {
        c bookmarks item -jid $::ms::ROOM -autojoin 1 -nick me -password old -onerror list
        ::ms::says $::ms::OPEN
        ::ms::refuse not-authorized auth
        c message ingestLive $::ms::ROOM?join [j message -from $::ms::ROOM -id i1 {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from friend@example.com
                j password -body fresh
            }
        }]
        set row [lindex [dict get [c message messagestore get latest $::ms::ROOM?join] messages] end]
        c muc accept_invite -chat $::ms::ROOM?join -id [dict get $row id]
        ::ms::says $::ms::OPEN
        set r [c muc IsJoining $::ms::ROOM]
        c.conn clear
        ::ms::refuse forbidden auth
        set pw {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "presence"} continue
            lappend pw [xsearch $st x -ns http://jabber.org/protocol/muc password -get body]
        }
        list $r [dict get [c bookmarks Row $::ms::ROOM] password] $pw [c muc IsKnown $::ms::ROOM] [c muc IsJoining $::ms::ROOM]
    } -result {1 old old 1 1}

test muc-ends-in-before-the-room-is-asked-is-sent-no-join \
    {our presence under the join's nick comes while the room is still being asked what it is: at its answer no join is written and no clock runs (our presence as it stands goes, which that join had not told it), and the caller has been answered} \
    {*}$::ms::running -body {
        set ::ms::answer {}
        c muc JoinIfExists -jid $::ms::ROOM -nick me -command {lappend ::ms::answer ok} -onerror {lappend ::ms::answer}
        c.conn feed [::ms::presence me self 1]
        ::ms::says $::ms::OPEN
        set r [::ms::wrote]
        ::ms::pass 121000
        list $r [::ms::wrote] [lindex $::ms::answer 0] [c muc is_joined -jid $::ms::ROOM] [::ms::told {Error Left} -error]
    } -result {{} {presence me} ok 1 {}}

test muc-ends-in-before-the-room-is-asked-hidden-or-left \
    {the same, the room's answer being that it is not there: it has us and stays; and left meanwhile, the room's echo ends it, not the answer} \
    {*}$::ms::env -body {
        set r {}
        foreach how {hides left} {
            c muc JoinIfExists -jid $::ms::ROOM -nick me
            c.conn feed [::ms::presence me self 1]
            if {$how eq "left"} { c muc leave -jid $::ms::ROOM }
            ::ms::says "" item-not-found
            lappend r [c muc IsKnown $::ms::ROOM]
            c.conn feed [::ms::presence me self 1 type unavailable]
            lappend r [c muc IsKnown $::ms::ROOM]
        }
        lappend r [::ms::told {Gone Error Left} -involuntary]
    } -result {1 0 1 0 {{Left 1} {Left 0}}}

# The last self-ping written, answered not-acceptable: the room has not got us.
proc ends_ping_says_out {} {
    set q ""
    foreach st [c.conn get_written] {
        if {[xsearch $st ping -ns urn:xmpp:ping] ne ""} { set q $st }
    }
    if {$q eq ""} { error "no self-ping" }
    c.conn feed [j iq -type error -from $::ms::ROOM/me -id [xsearch $q -get @id] {
        j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}

foreach {name how want} {
    a-room-that-had-lost-us leave {{{Left 0}} 0 0}
    just-before-the-link-dropped drop {{{Left 0}} 0 0}
    by-nobody none {{{Joining -} {Left 1}} 1 1}
} {
    test muc-ends-left-$name \
        "a room whose self-ping finds us out of it ($how): one we were leaving is left by us and never joined again by itself, one nobody was leaving is" \
        {*}$::ms::env -body {
            ::ms::bookmark 1
            ::ms::says $::ms::OPEN
            c.conn feed [::ms::presence me self 1]
            if {$how ne "none"} { c muc leave -jid $::ms::ROOM }
            if {$how eq "drop"} { ::ms::linkLost; ::ms::pass 5000; ::ms::up 1 }
            c.conn clear
            set ::ms::events {}
            ::ms::pass 600500
            ends_ping_says_out
            set r [list [::ms::told {Left Joining} -involuntary] [c muc IsKnown $::ms::ROOM]]
            ::ms::pass 3600000
            lappend r [c muc IsKnown $::ms::ROOM]
        } -result $want
}

test muc-ends-room-made-anew-before-its-destroy-is-answered \
    {a room we destroyed and joined again on its <Destroyed>, before the answer to our destroy: that answer is of the room before} \
    {*}$::ms::env -body {
        ::ms::in
        c muc destroy_room -jid $::ms::ROOM -command list
        set q [lindex [::ms::asked set http://jabber.org/protocol/muc#owner] end]
        c.conn feed [j presence -type unavailable -from $::ms::ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user { j destroy; j status -code 110 }
        }]
        c muc join -jid $::ms::ROOM -nick me
        c.conn feed [j iq -type result -from $::ms::ROOM -id [xsearch $q -get @id]]
        set r [c muc IsJoining $::ms::ROOM]
        c.conn feed [::ms::presence me self 1]
        list $r [c muc is_joined -jid $::ms::ROOM] [llength [::ms::told Destroyed]]
    } -result {1 1 1}

test muc-ends-room-made-anew-before-its-submit-is-answered \
    {a room we made, left and made anew, each time with a submit: the answer to the first one is of the room before, and a line waits for the second's} \
    {*}$::ms::env -body {
        ::ms::in "" codes 201
        c muc create_instant -jid $::ms::ROOM
        c muc leave -jid $::ms::ROOM
        c.conn feed [::ms::presence me self 1 type unavailable]
        ::ms::in "" codes 201
        c muc create_instant -jid $::ms::ROOM
        set subs [::ms::asked set http://jabber.org/protocol/muc#owner]
        set ::ms::answer {}
        set r [list [llength $subs] [c muc LineGate $::ms::ROOM {lappend ::ms::answer ok} {lappend ::ms::answer}]]
        foreach q $subs {
            c.conn feed [j iq -type result -from $::ms::ROOM -id [xsearch $q -get @id]]
            update
            catch {::ms::says $::ms::OPEN}
            update
            lappend r $::ms::answer
        }
        set r
    } -result {2 wait {} ok}

foreach how {disconnect fresh} {
    test muc-ends-lists-of-the-absent-are-asked-on-every-stream-$how \
        "the lists that say who belongs to a room and is not here are asked once a stream: again after a rejoin on the next ($how)" \
        {*}$::ms::env -body {
            set r {}
            foreach n {1 2} {
                c.conn clear
                ::ms::in "" affil owner
                c muc people -jid $::ms::ROOM
                update
                c muc people -jid $::ms::ROOM
                update
                lappend r [::ms::listsAsked]
                if {$how eq "disconnect"} { c.conn fire_disconnect gone; update } else { ::ms::linkLost }
                ::ms::up 0
            }
            set r
        } -result {3 3}
}
