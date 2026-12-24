# Membership notices against a real server (muc.tcl, "membership notices",
# since 1.3.0): in a members-only room the owner's changes to who belongs,
# a kick, a ban and a new nick are notice rows (content type muc_membership)
# in every member's room chat; a join, a rejoin and a plain leave are none.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_membership_int {

    variable HOST "example.local"
    variable TIMEOUT 30000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass \
            -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_membership_int::setup }
        -cleanup { ::test::muc_membership_int::cleanup }
    }

    proc until {script {ms 5000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $end} {
            if {[uplevel 1 [list expr $script]]} { return 1 }
            after 50 { set ::test::muc_membership_int::_tick 1 }
            vwait ::test::muc_membership_int::_tick
        }
        return 0
    }

    proc joinAs {acc room nick} {
        set c [tacky client $acc]
        $c muc join -jid $room -nick $nick
        if {![until {[$c muc is_joined -jid $room]} 10000]} {
            error "$acc did not get into $room"
        }
    }

    # Juliet's fresh members-only room, every occupant's real JID shown.
    proc privateRoom {} {
        variable JULIET
        set room "mn-[clock microseconds]@conference.example.local"
        joinAs $JULIET $room juliet
        set c [tacky client $JULIET]
        wait_call $c muc create_instant -jid $room
        set form [wait_call $c muc get_config -jid $room]
        wait_call $c muc set_config -jid $room -form [::tacky::forms::apply $form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
        # The room's disco#info again, as the config change has it asked.
        until {[dict get [$c muc PrivacyOf $room] members_only]}
        return $room
    }

    # $acc's notices in $room as {kind nick jid ?new_nick?}, oldest first.
    proc notices {acc room} {
        set out {}
        foreach m [dict get [[tacky client $acc] message messagestore get latest ${room}?join] messages] {
            set ct [dict getdef $m content {}]
            if {[dict getdef $ct type ""] ne "muc_membership"} continue
            set row [list [dict get $ct kind] [dict get $ct nick] [dict get $ct jid]]
            if {[dict exists $ct new_nick]} { lappend row [dict get $ct new_nick] }
            lappend out $row
        }
        return $out
    }

    proc settle {acc room} {
        wait_call [tacky client $acc] iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info]
    }

    # Whether the room tells its occupants of an affiliation change for
    # someone not in it (the room's own message, from its bare JID, with
    # <item jid affiliation/>): Prosody and ejabberd do; MongooseIM 6.10 and
    # Openfire 5.1 only answer the owner's muc#admin set, so there the
    # membership given (twice) and the ban while away are no notices.
    variable ABSENT_TOLD [expr {![info exists ::env(XMPP_SERVER)]
        || $::env(XMPP_SERVER) ni {mongoose openfire}}]

    test muc-membership-int-owner-changes \
        {in a members-only room: membership given, a nick change, a kick, membership taken from an occupant, given again and a ban are notices in the owner's chat, none in the member's about themselves} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set room [privateRoom]
            set j [tacky client $JULIET]
            set r [tacky client $ROMEO]

            wait_call $j muc affiliation -jid $room -target $ROMEO -affiliation member
            settle $JULIET $room
            set added [notices $JULIET $room]

            joinAs $ROMEO $room romeo
            settle $JULIET $room
            set afterJoin [notices $JULIET $room]

            $r muc nick -jid $room -nick romy
            until {[llength [notices $JULIET $room]] > [llength $afterJoin]}
            set n [llength [notices $JULIET $room]]

            wait_call $j muc kick -jid $room -nick romy
            until {[llength [notices $JULIET $room]] > $n}
            until {![$r muc is_joined -jid $room]}

            joinAs $ROMEO $room romeo
            set n [llength [notices $JULIET $room]]
            wait_call $j muc affiliation -jid $room -target $ROMEO -affiliation none
            until {[llength [notices $JULIET $room]] > $n}

            wait_call $j muc affiliation -jid $room -target $ROMEO -affiliation member
            settle $JULIET $room
            set n [llength [notices $JULIET $room]]
            wait_call $j muc affiliation -jid $room -target $ROMEO -affiliation outcast
            if {$::test::muc_membership_int::ABSENT_TOLD} {
                until {[llength [notices $JULIET $room]] > $n}
            } else {
                settle $JULIET $room
            }

            list $added $afterJoin [notices $JULIET $room] [notices $ROMEO $room] \
                [$j message messagestore unreadCount ${room}?join]
        } -result [expr {$ABSENT_TOLD
            ? {{{joined {} romeo@example.local}} {{joined {} romeo@example.local}} {{joined {} romeo@example.local} {renamed romeo romeo@example.local romy} {removed romy romeo@example.local} {left romeo romeo@example.local} {joined {} romeo@example.local} {banned {} romeo@example.local}} {} 0}
            : {{} {} {{renamed romeo romeo@example.local romy} {removed romy romeo@example.local} {left romeo romeo@example.local}} {} 0}}]

    test muc-membership-int-rejoin-and-leave-are-none \
        {a member's join, a plain leave, a stream ended without a leave and the join after a restart are no notices} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set room [privateRoom]
            set j [tacky client $JULIET]
            wait_call $j muc affiliation -jid $room -target $ROMEO -affiliation member
            settle $JULIET $room
            set before [notices $JULIET $room]

            joinAs $ROMEO $room romeo
            [tacky client $ROMEO] muc leave -jid $room
            until {![[tacky client $ROMEO] muc is_joined -jid $room]}
            joinAs $ROMEO $room romeo
            settle $JULIET $room

            # Romeo's app restarted: his stream ends without a word to the
            # room, and his next join sees Juliet there again.
            tacky account disable -acc $ROMEO
            until {[llength [lsearch -all -index 0 [lmap o [$j muc occupants -jid $room] {
                list [dict get $o nick]}] romeo]] == 0} 30000
            tacky account enable -acc $ROMEO
            wait_events {{message <CatchupDone> -acc romeo@example.local -jid ""}} 30000
            joinAs $ROMEO $room romeo
            settle $JULIET $room
            settle $ROMEO $room
            list [expr {$before eq [notices $JULIET $room]}] [notices $ROMEO $room]
        } -result {1 {}}
}

