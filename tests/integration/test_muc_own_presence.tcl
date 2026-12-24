# Our presence in a room, against a real server (the protocol audit of
# 2026-11-19, PA1 #1, PA2 M9 and L16): juliet's room, romeo in it. The join
# carries romeo's show and status, and a later `presence set` reaches the
# room on its own (XEP-0045 7.7: a room hears only the presence sent to it),
# so juliet sees romeo away with his status text, and his caps ver
# (XEP-0115 8.3) on his occupant presence.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_own_presence_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable ROOM ""
    variable Seq 0

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable TIMEOUT
        variable Seq
        set ROOM ownpres[clock milliseconds][incr Seq]@conference.example.local
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        set j [tacky client $JULIET]
        $j muc join -jid $ROOM -nick juliet
        waitUntil {[$j muc is_joined -jid $ROOM]}
        set d [namespace current]::_inst
        set $d 0
        $j muc create_instant -jid $ROOM -command [list apply {{d args} { set $d 1 }} $d]
        wait_var $d $TIMEOUT
    }

    proc cleanup {} {
        catch {[tacky client $::test::muc_own_presence_int::ROMEO] presence set -show available -status ""}
        server_tacky_destroy
    }

    # romeo as juliet sees him in the room: {show status}, {} while absent.
    proc seen {} {
        variable ROOM
        variable JULIET
        set occ [[tacky client $JULIET] muc occupant -jid $ROOM -nick romeo]
        if {$occ eq ""} { return {} }
        list [dict get $occ show] [dict get $occ status]
    }

    set common {
        -setup { ::test::muc_own_presence_int::setup }
        -cleanup { ::test::muc_own_presence_int::cleanup }
    }

    test muc-own-presence-int-the-join-carries-our-show-and-status \
        {romeo set to dnd before he joins is dnd with his status text in the room from the start} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable ROOM
            set r [tacky client $ROMEO]
            $r presence set -show dnd -status "in a meeting"
            $r muc join -jid $ROOM -nick romeo
            waitUntil {[seen] ne ""}
            seen
        } -result {dnd {in a meeting}}

    # romeo's caps ver on the last presence of his juliet's client heard
    # in the room (the bus's raw muc:presence).
    variable HeardVer ""
    proc heard {args} {
        variable HeardVer
        if {[dict get $args -nick] ne "romeo"} return
        set HeardVer [xsearch [dict get $args -stanza] c -ns http://jabber.org/protocol/caps -get @ver]
    }

    test muc-own-presence-int-a-later-change-reaches-the-room \
        {romeo in the room sets away with a status; juliet sees it on his occupant, with his caps ver, then back to available} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable HeardVer
            set r [tacky client $ROMEO]
            set HeardVer ""
            [tacky client $JULIET] bus subscribe ::test::muc_own_presence_int muc:presence \
                ::test::muc_own_presence_int::heard
            $r muc join -jid $ROOM -nick romeo
            waitUntil {[seen] ne ""}
            set first [seen]
            $r presence set -show away -status "back soon"
            waitUntil {[lindex [seen] 0] eq "away"}
            set away [seen]
            set ver [expr {$HeardVer eq [dict get [$r caps own] ver]}]
            $r presence set -show available -status ""
            waitUntil {[lindex [seen] 0] ne "away"}
            catch {[tacky client $JULIET] bus unsubscribe ::test::muc_own_presence_int}
            list $first $away $ver [seen]
        } -result {{{} {}} {away {back soon}} 1 {{} {}}}
}

cleanupTests
