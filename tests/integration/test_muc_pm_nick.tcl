# A room's private chat follows its occupant to a new nick, against a real
# server (message.tcl "A room's private chat follows its occupant"; the
# report of 2026-12-09: a private message after a nick change opened a new
# chat). juliet owns the room, romeo is in it; juliet writes to romeo in
# private, takes another nick and writes again: romeo has one chat, under
# her new nick. romeo's own nick change moves no chat of his. And when
# romeo was out of the room while juliet renamed (no 303 seen), her next
# private message joins the chat by her XEP-0421 occupant-id, where the
# room stamps one on private messages.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_pm_nick_int {

    variable HOST example.local
    variable TIMEOUT 20000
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

    # A request's answer: {ok result} or {error message}.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable TIMEOUT
        variable Seq
        set ROOM pmnick[clock milliseconds][incr Seq]@conference.example.local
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
        # Persistent: Prosody ends a room whose one occupant takes another
        # nick (her old self leaving empties it), and the third case has
        # juliet alone in it.
        lassign [call $j muc get_config -jid $ROOM] ok form
        if {$ok ne "ok"} { error "no configuration form for $ROOM: $form" }
        lassign [call $j muc set_config -jid $ROOM -form [::tacky::forms::apply $form \
            {muc#roomconfig_persistentroom 1}]] ok err
        if {$ok ne "ok"} { error "$ROOM was not configured: $err" }
        set r [tacky client $ROMEO]
        $r muc join -jid $ROOM -nick romeo
        waitUntil {[$r muc is_joined -jid $ROOM]}
        waitUntil {[$j muc occupant -jid $ROOM -nick romeo] ne ""}
        settle 500
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # The bodies of $acc's private chat with room/$nick, sorted.
    proc bodies {acc nick} {
        variable ROOM
        lsort [lmap m [dict get [[tacky client $acc] message messagestore get latest $ROOM/$nick] messages] {
            ::test::helpers::msgText $m
        }]
    }

    # $acc writes $body in private to room/$nick.
    proc pm {acc nick body} {
        variable ROOM
        [tacky client $acc] message send -chat $ROOM/$nick -body $body
    }

    # $acc takes $nick in the room; answers once $other sees it there.
    proc rename {acc nick other} {
        variable ROOM
        set c [tacky client $acc]
        $c muc nick -jid $ROOM -nick $nick
        waitUntil {[$c muc my_nick -jid $ROOM] eq $nick}
        waitUntil {[[tacky client $other] muc occupant -jid $ROOM -nick $nick] ne ""}
    }

    set common {
        -setup { ::test::muc_pm_nick_int::setup }
        -cleanup { ::test::muc_pm_nick_int::cleanup }
    }

    test muc-pm-nick-int-303-moves-the-chat \
        {juliet writes to romeo in private, renames and writes again: romeo has one chat, under her new nick} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            set t [tacky listen chatlist <Moved> -acc $ROMEO [list apply {{ev} {
                lappend ::test::muc_pm_nick_int::_moves [list [dict get $ev -from] [dict get $ev -to]]
            }}]]
            set ::test::muc_pm_nick_int::_moves {}
            pm $JULIET romeo "before"
            waitUntil {[bodies $ROMEO juliet] eq {before}}
            rename $JULIET jules $ROMEO
            pm $JULIET romeo "after"
            waitUntil {[llength [bodies $ROMEO jules]] == 2}
            settle 500
            tacky unlisten $t
            list [bodies $ROMEO juliet] [bodies $ROMEO jules] \
                [llength $::test::muc_pm_nick_int::_moves]
        } -result {{} {after before} 1}

    test muc-pm-nick-int-our-nick-change-keeps-the-chat \
        {romeo writes to juliet in private, takes another nick; her answer lands in the same chat on his side} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            pm $ROMEO juliet "hello"
            waitUntil {[bodies $JULIET romeo] eq {hello}}
            rename $ROMEO "romeo 2" $JULIET
            pm $JULIET "romeo 2" "hi"
            waitUntil {[llength [bodies $ROMEO juliet]] == 2}
            list [bodies $ROMEO juliet] [bodies $JULIET romeo] [bodies $JULIET "romeo 2"]
        } -result {{hello hi} {} {hello hi}}

    test muc-pm-nick-int-missed-303-joins-by-occupant-id \
        {romeo out of the room while juliet renames; back in, her private message under the new nick joins their chat by her occupant-id} \
        {*}$common -constraints {withServer notMongoose} -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            pm $JULIET romeo "before"
            waitUntil {[bodies $ROMEO juliet] eq {before}}
            set r [tacky client $ROMEO]
            $r muc leave -jid $ROOM
            waitUntil {![$r muc is_joined -jid $ROOM]}
            set j [tacky client $JULIET]
            $j muc nick -jid $ROOM -nick jules
            waitUntil {[$j muc my_nick -jid $ROOM] eq "jules"}
            $r muc join -jid $ROOM -nick romeo
            waitUntil {[$r muc is_joined -jid $ROOM]}
            waitUntil {[$j muc occupant -jid $ROOM -nick romeo] ne ""}
            pm $JULIET romeo "after"
            waitUntil {[llength [bodies $ROMEO jules]] >= 1}
            settle 500
            list [bodies $ROMEO juliet] [bodies $ROMEO jules]
        } -result {{} {after before}}
}

cleanupTests
