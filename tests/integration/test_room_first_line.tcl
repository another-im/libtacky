# The first line into a private room, as the room's archive has it (issue
# #158): written with the join, after it, into a room just made or just
# made private, before any join, and while the account was off. Whatever
# the moment, no word of it stands in the archive in the clear; it is there
# once, under OMEMO, and the owner reads it. The control is an open room,
# whose archive has the word. (The room that answers late is played by hand
# in tests/client/test_room_unheard.tcl.)
#
# Two accounts no other suite uses (firsta, firstb; tests/servers/_lib.sh),
# a fresh room per test: firsta owns it, or firstb where it is a new one.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::room_first_line {

    variable HOST example.local
    variable A firsta@example.local
    variable B firstb@example.local
    variable ROOM ""
    variable CHAT ""
    variable Seq 0
    variable PRIVATE {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 50
        }
        error "never true within ${ms} ms: $script"
    }

    proc c {acc} { tacky client $acc }

    # A request answered: its result; an error is raised.
    proc call {args} {
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var 15000
        lassign [set $var] how r
        if {$how eq "error"} { error "[lrange $args 1 2]: $r" }
        return $r
    }

    proc joined {acc} {
        variable ROOM
        waitUntil {[[c $acc] muc is_joined -jid $ROOM]}
    }

    # The owner's form of the room with $values, sent; $then runs in the
    # answer's own turn.
    proc configure {acc values {then {}}} {
        variable ROOM
        set form [call [c $acc] muc get_config -jid $ROOM]
        set var [namespace current]::_conf[incr [namespace current]::Seq]
        set $var ""
        [c $acc] muc set_config -jid $ROOM -form [::tacky::forms::apply $form $values] \
            -command [list apply {{var then args} { eval $then; set $var ok }} $var $then] \
            -onerror [list apply {{var m} { set $var $m }} $var]
        wait_var $var 15000
        if {[set $var] ne "ok"} { error "set_config: [set $var]" }
    }

    # firsta's room, made and configured, firstb a member of it.
    proc room {values} {
        variable A; variable B; variable ROOM
        [c $A] muc join -jid $ROOM -nick owner
        joined $A
        configure $A $values
        call [c $A] muc affiliation -jid $ROOM -target $B -affiliation member
        settle 500
    }

    proc say {word} {
        variable B; variable CHAT
        [c $B] message send -chat $CHAT -body $word
    }

    # Our row that says $word: {server_status encryption fail_reason}.
    proc row {acc word} {
        variable CHAT
        foreach m [dict get [[c $acc] message messagestore get latest $CHAT] messages] {
            if {[::test::helpers::msgText $m] eq $word} {
                return [list [dict get $m server_status] [dict get $m encryption] [dict getdef $m fail_reason ""]]
            }
        }
        return none
    }

    # What the room's archive holds: {copies with $word in them, copies
    # under OMEMO from firstb's nick}, as $acc reads it off the wire.
    proc archive {acc word} {
        variable ROOM
        set got [namespace current]::_got[incr [namespace current]::Seq]
        set $got {}
        set cl [c $acc]
        $cl conn configure -onconsole [list apply {{got dir xml args} {
            if {$dir eq "in" && [string match *<result* $xml]} { lappend $got $xml }
        }} $got]
        $cl conn console 1
        set done [namespace current]::_done[incr [namespace current]::Seq]
        set $done 0
        $cl iq request -type set -to $ROOM -payload [j query -ns urn:xmpp:mam:2 -queryid first$done {
            j set -ns http://jabber.org/protocol/rsm { j max -body 50 }
        }] -command [list apply {{v args} { set $v 1 }} $done]
        waitUntil "\$$done"
        settle 200
        $cl conn console 0
        list [llength [lsearch -all [set $got] *$word*]] \
            [llength [lsearch -all -regexp [set $got] {/guest.*<encrypted}]]
    }

    # The line has left: what the archive has of it, and that firsta (when
    # in the room) reads it.
    proc settled {word {reader ""}} {
        variable A; variable B
        waitUntil {[lindex [row $::test::room_first_line::B $word] 0] ni {pending uploading}}
        settle 500
        set out [list [row $B $word] [archive $B $word]]
        if {$reader ne ""} { waitUntil {[row $reader $word] ne "none"}; lappend out read }
        return $out
    }

    proc bookmark {} {
        variable B; variable ROOM
        [c $B] bookmarks item -jid $ROOM -autojoin 1 -nick guest
    }

    proc setup {} {
        variable HOST; variable A; variable B; variable ROOM; variable CHAT
        server_tacky
        foreach acc [list $A $B] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        set ROOM first-[clock microseconds]@conference.$HOST
        set CHAT $ROOM?join
    }

    proc cleanup {} { server_tacky_destroy }

    set common {
        -constraints withServer
        -setup { ::test::room_first_line::setup }
        -cleanup { ::test::room_first_line::cleanup }
    }

    test room-first-line-open-room-is-the-control {an open room's first line, written with the join, is in the archive as it was written} \
        {*}$common -body {
            room {muc#roomconfig_membersonly 0}
            bookmark
            say wordcontrol
            settled wordcontrol $A
        } -result {{{} {} {}} {1 0} read}

    test room-first-line-written-with-the-join {an invited member's bookmark (autojoin) and a line at once, the room never seen by this device: under OMEMO} \
        {*}$common -body {
            room $PRIVATE
            bookmark
            say wordjoin
            settled wordjoin $A
        } -result {{{} omemo {}} {0 1} read}

    test room-first-line-written-as-the-join-is-told {the line written in the turn of <Joined>, whatever of the room's description is in by then: under OMEMO} \
        {*}$common -body {
            room $PRIVATE
            set tag [tacky listen muc <Joined> -acc $B -jid $ROOM [list apply {{args} {
                ::test::room_first_line::say wordjoined
            }}]]
            bookmark
            joined $B
            tacky unlisten $tag
            settled wordjoined $A
        } -result {{{} omemo {}} {0 1} read}

    test room-first-line-of-a-room-just-made {a room we made and configured private: a line in the turn of set_config's answer, nobody added yet, is under OMEMO; so is one written while the submit is out} \
        {*}$common -body {
            [c $B] muc join -jid $ROOM -nick guest
            joined $B
            configure $B $PRIVATE { ::test::room_first_line::say wordmade }
            set out [settled wordmade]
            set ROOM second-$ROOM
            set CHAT $ROOM?join
            [c $B] muc join -jid $ROOM -nick guest
            joined $B
            set form [call [c $B] muc get_config -jid $ROOM]
            [c $B] muc set_config -jid $ROOM -form [::tacky::forms::apply $form $PRIVATE]
            say wordout
            lappend out {*}[settled wordout]
        } -result {{{} omemo {}} {0 1} {{} omemo {}} {0 1}}

    test room-first-line-after-a-room-is-made-private {our room, open and in use, made private: a line in the turn of set_config's answer, or while the submit is out, is under OMEMO} \
        {*}$common -body {
            [c $B] muc join -jid $ROOM -nick guest
            joined $B
            configure $B {muc#roomconfig_membersonly 0}
            settle 1000
            set form [call [c $B] muc get_config -jid $ROOM]
            [c $B] muc set_config -jid $ROOM -form [::tacky::forms::apply $form $PRIVATE] \
                -command [list apply {{args} { ::test::room_first_line::say wordanswered }}]
            say wordout
            waitUntil {[row $B wordanswered] ne "none"}
            list {*}[settled wordout] {*}[settled wordanswered]
        } -result {{{} omemo {}} {0 2} {{} omemo {}} {0 2}}

    test room-first-line-after-another-made-the-room-private {an open room we are in is made private by its owner: our line in the turn of <ConfigChanged> is under OMEMO} \
        {*}$common -body {
            room {muc#roomconfig_membersonly 0}
            [c $B] muc join -jid $ROOM -nick guest
            joined $B
            settle 1000
            set tag [tacky listen muc <ConfigChanged> -acc $B -jid $ROOM [list apply {{args} {
                ::test::room_first_line::say wordchanged
            }}]]
            configure $A $PRIVATE
            waitUntil {[row $B wordchanged] ne "none"}
            tacky unlisten $tag
            settled wordchanged $A
        } -result {{{} omemo {}} {0 1} read}

    test room-first-line-to-an-open-room-not-joined {the room is open and not joined: it refuses the line, which is told as failed, not as sent} \
        {*}$common -body {
            room {muc#roomconfig_membersonly 0}
            say wordrefused
            settled wordrefused
        } -result {{failed {} not-in-room} {0 0}}

    test room-first-line-written-while-the-account-is-off {a line to a room never seen, written while the account is disabled; the account enabled, the room joined: it goes once, under OMEMO} \
        {*}$common -body {
            room $PRIVATE
            tacky account disable -acc $B
            settle 1000
            tacky message send -acc $B -chat $CHAT -body wordoff
            settle 1000
            tacky account enable -acc $B
            waitUntil {[[c $B] conn isReady]}
            [c $B] muc join -jid $ROOM -nick guest
            settled wordoff $A
        } -result {{{} omemo {}} {0 1} read}
}
