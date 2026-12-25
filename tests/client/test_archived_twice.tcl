# An archive (or an offline store beside it) that holds one message twice,
# under two archive ids, when the message was corrected or taken back:
# Openfire archives again what met a closing session. The second copy is
# known by its sender, its id and the words it had first, whatever the row
# says by now, and changes nothing on the row.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::twice {
    variable ACC user@test.example.com
    variable BOB bob@example.com
    variable ROOM room@muc.example.com

    proc stamp {n} {
        set us [expr {([clock seconds] - 300) * 1000000 + 635000 + $n * 1000}]
        string cat [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1] \
            [format .%03dZ [expr {$us / 1000 % 1000}]]
    }
    # One stanza of the talk: `first` the message, `fix` its correction,
    # `back` its retraction, `other` another text under the first's id.
    # $who: peer, own (another device of ours), room, roomother (another
    # occupant).
    proc stanza {who what} {
        variable ACC
        variable BOB
        variable ROOM
        set type chat
        switch -- $who {
            peer { set from $BOB/x; set to $ACC }
            own { set from $ACC/other; set to $BOB }
            room { set from $ROOM/alice; set to $ACC; set type groupchat }
            roomother { set from $ROOM/carol; set to $ACC; set type groupchat }
        }
        set id [dict get {first m1 other m1 fix m2 back m3} $what]
        j message -ns jabber:client -type $type -from $from -to $to -id $id {
            switch -- $what {
                first { j body -body tset }
                other { j body -body "something else" }
                fix {
                    j body -body test
                    j replace -ns urn:xmpp:message-correct:0 -id m1
                }
                back {
                    j retract -ns urn:xmpp:message-retract:1 -id [expr {$type eq "groupchat" ? "A1" : "m1"}]
                    j body -body "took a message back"
                    j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
                    j store -ns urn:xmpp:hints
                }
            }
            if {$type eq "groupchat"} {
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-[lindex [split $from /] 1]
            }
        }
    }
    # A page of {archive-id who what} ....
    proc page {entries} {
        set n 0
        lmap e $entries {
            lassign $e sid who what
            incr n
            j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [stamp [string range $sid 1 end]]
                    j #as-is [stanza $who $what]
                }
            }
        }
    }
    # In the room, which vouches for its occupant ids and stanza-ids.
    proc join {} {
        variable ROOM
        if {![catch {$::_client muc is_joined -jid $ROOM} in] && $in} return
        $::_client muc join -jid $ROOM -nick me
        foreach st [$::_client conn get_written] {
            if {[xsearch $st -get @to] eq $ROOM
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
        }
        $::_client conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} {
                    j feature -var $f
                }
            }
        }]
        $::_client conn feed [j presence -from $ROOM/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
    }
    proc archive {entries} {
        variable ROOM
        if {[string match room* [lindex $entries 0 1]]} {
            join
            $::_client message CatchupPage [dict create messages [page $entries] complete 1 first "" last ""] $ROOM?join
        } else {
            tacky_catchup_run [dict create messages [page $entries]]
        }
        update
    }
    # The offline store's: live, with the server's stamp and the archive's id.
    proc live {sid who what} {
        variable ACC
        set m [stanza $who $what]
        dict lappend m children [j delay -ns urn:xmpp:delay -from test.example.com \
            -stamp [stamp [string range $sid 1 end]]]
        dict lappend m children [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $ACC]
        $::_client conn feed $m
        update
    }
    proc chat {who} {
        variable BOB
        variable ROOM
        expr {[string match room* $who] ? "$ROOM?join" : $BOB}
    }
    # Each row: its words, whether taken back, who reacted.
    proc rows {who} {
        lmap m [dict get [$::_client message messagestore get latest [chat $who] 50] messages] {
            set r [$::_client message messagestore rowAt [chat $who] [dict get $m timestamp]]
            list [dict get $r body] [dict get $r retracted] [dict size [dict getdef $m reactions {}]]
        }
    }
    proc unread {who} { $::_client message messagestore unreadCount [chat $who] }
    variable env [tacky_env -mock conn -account user@test.example.com \
        -bound-jid user@test.example.com/res -extra-setup {
            $::_client setting set -key messages_from_strangers -value 1
            tacky_catchup_anchor
            $::_client conn fire_interrupted reset
            $::_client conn fire_ready 0
        }]

    foreach who {peer own room} {
        foreach {what now} {fix {test 0} back {{} 1}} {
            # The unread count beside: a line of ours counts none, nor does
            # one taken back.
            set n [expr {$who ne "own" && $what eq "fix"}]
            test archived-twice-$who-$what-in-one-page \
                "$who: the message, its $what and the message again on one page are one row, as the $what left it, counted once" \
                {*}$env -body [string map [list @W@ $who @D@ $what] {
                    ::twice::archive {{A1 @W@ first} {A2 @W@ @D@} {A3 @W@ first}}
                    list [::twice::rows @W@] [::twice::unread @W@]
                }] -result [list [list [list {*}$now 0]] $n]
            test archived-twice-$who-$what-in-a-later-page \
                "$who: the second copy in a later page, the change itself twice too: one row, its reaction kept, still read" \
                {*}$env -body [string map [list @W@ $who @D@ $what] {
                    ::twice::archive {{A1 @W@ first} {A2 @W@ @D@}}
                    set c [::twice::chat @W@]
                    set ts [dict get [lindex [dict get [$::_client message messagestore get latest $c 50] messages] 0] timestamp]
                    $::_client message messagestore applyReaction $c m1 carol@example.com Carol 0 "\u2764" 1
                    $::_client message messagestore markOwnRead $c $ts
                    set before [::twice::rows @W@]
                    ::twice::archive {{A3 @W@ first} {A4 @W@ @D@}}
                    list [expr {[::twice::rows @W@] eq $before}] [llength $before] [::twice::unread @W@]
                }] -result {1 1 0}
        }
    }
    foreach {what now} {fix {test 0} back {{} 1}} {
        test archived-twice-peer-$what-then-live \
            "the message and its $what from the archive, then the second copy from the server's offline store: one row, none told as new" \
            {*}$env -body [string map [list @D@ $what] {
                ::twice::archive {{A1 peer first} {A2 peer @D@}}
                set ::twice::new 0
                tacky listen message <New> {apply {{args} { incr ::twice::new }}}
                ::twice::live A3 peer first
                list [::twice::rows peer] $::twice::new
            }] -result [list [list [list {*}$now 0]] 0]
    }

    # The id is the sender's to choose: with other words it is a message of
    # its own, and so is another occupant's under the same id.
    test archived-twice-other-words-stay-a-message \
        {another text under the id of a line corrected, or taken back, is a row of its own; so is the same text of another occupant} \
        {*}$env -body {
            ::twice::archive {{A1 peer first} {A2 peer fix} {A3 peer other}}
            set out [list [::twice::rows peer]]
            ::twice::archive {{A1 room first} {A2 room back} {A3 room other} {A4 roomother first}}
            lappend out [::twice::rows room]
        } -result {{{test 0 0} {{something else} 0 0}} {{{} 1 0} {{something else} 0 0} {tset 0 0}}}
}

cleanupTests
