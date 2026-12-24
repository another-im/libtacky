# Backported from legacy-tacky/tests/tacky_integration/test_muc_removal.tcl on
# 2026-09-18. What changed and why:
#
# - `tacky_init` in bringUp became `server_tacky`, which makes the front end
#   transient and hands it the test server's certificate
#   (`-tls-ca $::env(SPOOF_SSL_CERT)`); without it no connection completes
#   against the launcher's self-signed server.
# - sqlite is gone from the tree (ROBOTS.md 2.1) and `$client db eval/
#   onecolumn` with it. The three SQL sites are re-expressed on the
#   messagestore and bookmarks modules, which answer from the same store:
#     rowCount            -> `message messagestore count $chatJid`, every row
#                            under the chat whatever its kind, as the
#                            `SELECT count(*) ... WHERE chat_jid=` was;
#     the body count      -> a scan of `message messagestore rows` (every row
#                            of the account, as plain column dicts) for
#                            body = 'this cannot land', as the unfiltered
#                            `SELECT count(*) ... WHERE body=` was;
#     bookmarkAutojoin    -> `bookmarks Put`, the module's own local write,
#                            which stores the row and nothing else -- the
#                            `INSERT OR REPLACE INTO bookmark` also touched no
#                            wire and told no one. `bookmarks item` would
#                            publish to PEP and emit <Changed>, which the
#                            legacy test never did.
# Test names, descriptions, constraints and assertions are as they were.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# End-to-end cover for being put out of a room by a real server, and for what
# its error stanzas do to us.
#
# The bug behind it: a room's undeliverable broadcast came back as type=error
# with the "you are out" notice folded in; we filed its echoed body as a
# private message from the room, and left the room marked joined.
namespace eval ::test::muc_removal_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM "mucremoval@conference.example.local"
    variable CHAT "mucremoval@conference.example.local?join"

    variable _awaitCounter 0

    # Register a listener, run $script (its last arg), and return the event's
    # argument list once it fires. Errors on timeout.
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]

        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""

        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]

        uplevel 1 $script

        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }

        tacky unlisten $tag
        return [set $var]
    }

    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        set ev [awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }]
        if {$unlock} {
            variable TIMEOUT
            set done [namespace current]::_unlock_[incr [namespace current]::_awaitCounter]
            set ${done} 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        return $ev
    }

    # Round-trip an IQ to the room and wait for its answer. Anything the room
    # sent earlier is in front of that answer on the same stream, so this
    # settles without a sleep.
    proc settleWithRoom {acc} {
        variable ROOM
        variable TIMEOUT
        set done [namespace current]::_settle_[incr [namespace current]::_awaitCounter]
        set ${done} 0
        [tacky client $acc] iq request -type get -to $ROOM \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [list apply {{dv args} { set $dv 1 }} $done]
        wait_var $done $TIMEOUT
    }

    # Rows stored under a chat jid, whatever kind.
    proc rowCount {acc chatJid} {
        return [[tacky client $acc] message messagestore count $chatJid]
    }

    # Rows of the whole account whose stored body is exactly $body, whatever
    # chat they were filed under.
    proc bodyCount {acc body} {
        set n 0
        foreach row [[tacky client $acc] message messagestore rows] {
            if {[dict get $row body] eq $body} { incr n }
        }
        return $n
    }

    # Store a bookmark locally, as the GUI's saved state would be; nothing is
    # published and no <Changed> is emitted.
    proc bookmarkAutojoin {acc jid flag} {
        [tacky client $acc] bookmarks Put [dict create \
            jid $jid name "Removal room" autojoin $flag \
            nick juliet password "" extensions ""]
    }

    proc bringUp {} {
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

        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        } 30000
    }

    proc setup {} {
        variable ROMEO
        variable JULIET
        bringUp
        joinRoom $ROMEO romeo 1
        joinRoom $JULIET juliet
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_removal_int::setup }
        -cleanup { ::test::muc_removal_int::cleanup }
    }

    test muc-int-kick-is-an-involuntary-left \
        {a real kick puts us out and says the server did it} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM

            set ev [awaitEvent muc <Left> -acc $JULIET -jid $ROOM {
                [tacky client $ROMEO] muc kick -jid $ROOM -nick juliet
            }]
            list [dict get $ev -involuntary] \
                 [expr {307 in [dict get $ev -codes]}] \
                 [[tacky client $JULIET] muc is_joined -jid $ROOM]
        } -result {1 1 0}

    test muc-int-kick-is-not-rejoined \
        {a kick is an answer, so an autojoin room is not re-entered} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM

            bookmarkAutojoin $JULIET $ROOM 1
            awaitEvent muc <Left> -acc $JULIET -jid $ROOM {
                [tacky client $ROMEO] muc kick -jid $ROOM -nick juliet
            }
            settleWithRoom $JULIET
            [tacky client $JULIET] muc is_joined -jid $ROOM
        } -result 0

    test muc-int-bounced-groupchat-is-not-a-chat \
        {a room's error bounce never becomes a conversation with the room} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT

            # Put Juliet out, then have her send anyway: the room bounces it
            # back as type=error with the body echoed. That echo used to be
            # stored as an incoming message from the room's bare jid.
            awaitEvent muc <Left> -acc $JULIET -jid $ROOM {
                [tacky client $ROMEO] muc kick -jid $ROOM -nick juliet
            }
            [tacky client $JULIET] write \
                [j message -to $ROOM -type groupchat -id bounce-me {
                    j body -body "this cannot land"
                }]
            settleWithRoom $JULIET
            list [rowCount $JULIET $ROOM] \
                 [bodyCount $JULIET "this cannot land"]
        } -result {0 0}
}
