# Two devices of one account in a room, against a real server, after one of
# them changes its nick there: what the other device files from the room is
# still ours. romeo's device A (the `tacky` account) and device B (a second
# libtacky client of romeo beside it, with a store of its own) are in the
# room juliet owns, both as "romeo"; A takes another nick and writes. The
# room stamps a XEP-0421 occupant id from the bare JID, the same for both
# devices, so B files A's messages as its own: outgoing, never unread.
#
# Both ways a message reaches B: live, and from the room's archive after B
# was out of the room while A wrote (the phone's walk once it is back).
# And the nick itself follows: A changing it through its bookmark, B renames
# itself in the room on the bookmark's notification (XEP-0402), as it joins
# under it when it was not in the room.
#
# MongooseIM's rooms stamp no occupant id (no XEP-0421 in its mod_muc), so
# B cannot tell A's messages under another nick from a stranger's: the two
# message cases are `notMongoose`; the bookmark's rename needs none and runs
# there.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_own_nick_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable ROOM ""
    variable B ""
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

    # Another session of romeo outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable B
        variable TIMEOUT
        variable Seq
        # A room of its own per case: no case sees another's archive.
        set ROOM ownnick[clock milliseconds][incr Seq]@conference.example.local
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        set B [twin devb devb]
        settle 1500
        set v [namespace current]::_joined
        set $v 0
        set t [tacky listen muc <Joined> -acc $JULIET -jid $ROOM [list apply {{v ev} { set $v 1 }} $v]]
        [tacky client $JULIET] muc join -jid $ROOM -nick juliet
        wait_var $v $TIMEOUT
        tacky unlisten $t
        set d [namespace current]::_inst
        set $d 0
        [tacky client $JULIET] muc create_instant -jid $ROOM \
            -command [list apply {{d args} { set $d 1 }} $d]
        wait_var $d $TIMEOUT
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    # With $oid, until B knows the room vouches for occupant ids, and its
    # own (the bookmark's rename needs none, and runs where rooms stamp
    # none).
    proc joinBoth {{oid 1}} {
        variable ROMEO
        variable ROOM
        variable B
        foreach c [list [tacky client $ROMEO] $B] {
            $c muc join -jid $ROOM -nick romeo
            waitUntil {[$c muc is_joined -jid $ROOM]}
        }
        if {$oid} { waitUntil {[$B muc my_occupant_id -jid $ROOM] ne ""} }
        settle 500
    }

    # The row of client $c in the room whose body is $body, or "".
    proc row {c body} {
        variable ROOM
        foreach m [dict get [$c message messagestore get latest $ROOM?join] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    # A takes $nick in the room; answers once A, and B when it is in the
    # room, see it there.
    proc renameA {nick} {
        variable ROMEO
        variable ROOM
        variable B
        set a [tacky client $ROMEO]
        $a muc nick -jid $ROOM -nick $nick
        waitUntil {[$a muc my_nick -jid $ROOM] eq $nick}
        if {[$B muc is_joined -jid $ROOM]} {
            waitUntil {[$B muc occupant -jid $ROOM -nick $nick] ne ""}
        }
    }

    set common {
        -setup { ::test::muc_own_nick_int::setup }
        -cleanup { ::test::muc_own_nick_int::cleanup }
    }

    # Not on Openfire (`notOpenfire`): two sessions of one account under one
    # nick are one occupant there, and A's nick change renames B too (B's
    # own nick becomes A's new one), so "B still under the old one" never
    # holds; B files A's message as its own all the same.
    test muc-own-nick-int-live-message-under-another-nick-is-ours-on-the-other-device \
        {A takes another nick and writes; B, still under the old one, files it live as its own: outgoing, not unread, under A's nick} \
        {*}$common -constraints {withServer notOpenfire notMongoose} -body {
            variable ROMEO
            variable ROOM
            variable B
            joinBoth
            renameA "romeo the second"
            set body "live [clock milliseconds]"
            [tacky client $ROMEO] message send -chat $ROOM?join -body $body
            waitUntil {[set r [row $B $body]] ne "" && [dict get $r server_id] ne ""}
            list [dict get $r is_outgoing] [$B message messagestore unreadCount $ROOM?join] \
                [$B muc my_nick -jid $ROOM]
        } -result {1 0 romeo}

    test muc-own-nick-int-archived-message-under-another-nick-is-ours-on-the-other-device \
        {B out of the room while A, under another nick, writes; back in, B's walk of the room's archive files it as its own} \
        {*}$common -constraints {withServer notMongoose} -body {
            variable ROMEO
            variable ROOM
            variable B
            joinBoth
            $B muc leave -jid $ROOM
            waitUntil {![$B muc is_joined -jid $ROOM]}
            renameA "romeo away"
            set body "archived [clock milliseconds]"
            [tacky client $ROMEO] message send -chat $ROOM?join -body $body
            waitUntil {[set r [row [tacky client $ROMEO] $body]] ne "" && [dict get $r server_id] ne ""}
            # No discussion history at the join: the room's archive is
            # what brings it, as to a device that was away longer.
            $B muc join -jid $ROOM -nick romeo -history {maxstanzas 0}
            waitUntil {[set r [row $B $body]] ne ""}
            settle 500
            set r [row $B $body]
            list [dict get $r is_outgoing] [$B message messagestore unreadCount $ROOM?join]
        } -result {1 0}

    test muc-own-nick-int-bookmark-nick-renames-the-other-device \
        {A changes its nick through the room's bookmark; B, in the room under the old nick, takes the new one from the bookmark's notification} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable ROOM
            variable B
            set a [tacky client $ROMEO]
            set d [namespace current]::_bm
            set $d 0
            $a bookmarks item -jid $ROOM -nick romeo -autojoin 0 \
                -command [list apply {{d args} { set $d 1 }} $d]
            wait_var $d 20000
            joinBoth 0
            waitUntil {[set bm [$B bookmarks Row $ROOM]] ne "" && [dict get $bm nick] eq "romeo"}
            $a bookmarks nick -jid $ROOM -nick "romeo renamed"
            waitUntil {[$B muc my_nick -jid $ROOM] eq "romeo renamed"}
            list [$a muc my_nick -jid $ROOM] [$B muc my_nick -jid $ROOM]
        } -result {{romeo renamed} {romeo renamed}}

    # An emoji nick with VS16 (what phone keyboards write after U+2764):
    # the join goes out and the room takes it (resourceprep maps VS16 to
    # nothing, and the room names us so), juliet hears what it says.
    test muc-own-nick-int-joins-under-an-emoji-nick-with-vs16 \
        {romeo joins as "romeo ❤️" (VS16): joined, and his message reaches juliet from the room under the nick as the server prepared it} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            set a [tacky client $ROMEO]
            set ::emoji_err ""
            $a muc join -jid $ROOM -nick "romeo \u2764\uFE0F" -onerror [list apply {{e} { set ::emoji_err $e }}]
            waitUntil {[$a muc is_joined -jid $ROOM] || $::emoji_err ne ""}
            set body "emoji [clock milliseconds]"
            $a message send -chat $ROOM?join -body $body
            waitUntil {[row [tacky client $JULIET] $body] ne ""}
            set r [row [tacky client $JULIET] $body]
            list $::emoji_err [$a muc is_joined -jid $ROOM] [jid resource [dict get $r from_jid]]
        } -result [list {} 1 "romeo \u2764"]

    # A ZWJ emoji (code points newer than stringprep's Unicode 3.2): the
    # join goes out; the servers refuse it (Prosody: jid-malformed,
    # "Nickname must pass strict validation"), from the nick as their
    # resourceprep wrote it, and the join fails with that answer instead
    # of waiting it out: nick_not_accepted since 1.3.8.
    test muc-own-nick-int-a-refused-emoji-nick-fails-the-join \
        {romeo joins as "dev 👩‍💻" (ZWJ, emoji after Unicode 3.2): the room's refusal fails the join at once as nick_not_accepted, nothing left joined} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable ROOM
            set a [tacky client $ROMEO]
            set ::emoji_err ""
            $a muc join -jid $ROOM -nick "dev \U0001F469\u200D\U0001F4BB" -onerror [list apply {{e} { set ::emoji_err $e }}]
            waitUntil {[$a muc is_joined -jid $ROOM] || $::emoji_err ne ""} 10000
            list $::emoji_err [$a muc is_joined -jid $ROOM]
        } -result {nick_not_accepted 0}

    # The report of 2026-12-08: a join as "🪚" (U+1FA9A, Unicode 13).
    # ejabberd 26.09's c2s cannot read the presence's `to` and answers
    # bad-request ("Bad value of attribute 'to' in tag <presence/> ...");
    # Prosody jid-malformed. Either is told as nick-not-accepted, the
    # room's row with it, and the nick goes out as asked.
    test muc-own-nick-int-a-nick-the-server-cannot-read-is-nick-not-accepted \
        {romeo joins as "🪚": the join fails nick_not_accepted, <Error> and the room's state say nick-not-accepted, the server's own answer a bad-request or jid-malformed} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable ROOM
            set a [tacky client $ROMEO]
            set ::emoji_err ""
            set ::emoji_ev {}
            set t [tacky listen muc <Error> -acc $ROMEO -jid $ROOM [list apply {{ev} { set ::emoji_ev $ev }}]]
            $a conn console_backlog 200
            $a muc join -jid $ROOM -nick \U0001FA9A -onerror [list apply {{e} { set ::emoji_err $e }}]
            waitUntil {[$a muc is_joined -jid $ROOM] || ($::emoji_err ne "" && $::emoji_ev ne "")} 10000
            tacky unlisten $t
            set sent ""
            foreach st [$a conn console 1] {
                if {[dict get $st dir] eq "out" && [string match "<presence*<x xmlns='http://jabber.org/protocol/muc'/>*" [dict get $st xml]]} {
                    set sent [dict get $st xml]
                }
            }
            $a conn console 0
            $a conn console_backlog 0
            list [string match "*to='$ROOM/\U0001FA9A'*" $sent] $::emoji_err [$a muc is_joined -jid $ROOM] [dict get $::emoji_ev -error] \
                [expr {[dict get [stanza_error [dict get $::emoji_ev -stanza]] condition] in {bad-request jid-malformed}}] \
                [$a bookmarks ResolveMucError $ROOM]
        } -result {1 nick_not_accepted 0 nick-not-accepted 1 nick-not-accepted}
}

cleanupTests
