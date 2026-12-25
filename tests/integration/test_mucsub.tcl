# ejabberd's MUC/Sub (urn:xmpp:mucsub:0) against the real server: juliet
# subscribes to a room romeo sits in and never joins it, and the room's
# messages still reach her room chat, live as mucsub events and, after she
# was offline, from her own archive; she can send to the room unjoined;
# joining hands the traffic to the plain groupchat and leaving hands it
# back; a kick and an unsubscribe end the subscription (tacky/xmpp/modules/
# mucsub.tcl, the message and muc integration).
#
# Prosody has no MUC/Sub, so every test but the load is notProsody, and
# neither has MongooseIM (notMongoose) nor Openfire (notOpenfire). The rig
# (tests/servers/with_ejabberd.sh) turns allow_subscription on in the
# default room options and archives a subscriber's mucsub copies in the
# user's own archive (mod_mam default: always, user_mucsub_from_muc_archive
# false). Each test takes a room of its own, so no subscription, archive or
# occupant of an earlier test is in the way of the next.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mucsub_int {

    variable HOST "example.local"
    variable TIMEOUT 10000

    variable ROMEO "mucsa@example.local"
    variable JULIET "mucsb@example.local"
    variable ROOM ""
    variable CHAT ""
    variable roomSeq 0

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

    # Call a front-end method with -command and -onerror and return its
    # reply; a refusal is raised as "refused: <text>", so a test that fails
    # says what the room or the module said.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call_[incr [namespace current]::_awaitCounter]
        set ${var}_done 0
        set ${var}_err 0
        set $var ""
        tacky {*}$args \
            -command [list apply {{v d r} { set $v $r; set $d 1 }} $var ${var}_done] \
            -onerror [list apply {{v d e m} { set $v $m; set $e 1; set $d 1 }} \
                $var ${var}_done ${var}_err]
        wait_var ${var}_done $TIMEOUT
        if {[set ${var}_err]} { error "refused: [set $var]" }
        return [set $var]
    }

    # Every row of the room chat on $acc whose text is $body.
    proc count {acc body} {
        variable CHAT
        set n 0
        foreach m [dict get \
                [[tacky client $acc] message messagestore get latest $CHAT] messages] {
            if {[::test::helpers::msgText $m] eq $body} { incr n }
        }
        return $n
    }

    # Enter the event loop until $script is true or $ms pass; returns its
    # last value either way.
    proc pollUntil {script {ms 10000}} {
        set until [expr {[clock milliseconds] + $ms}]
        while {1} {
            set v [uplevel 1 [list expr $script]]
            if {$v || [clock milliseconds] >= $until} { return $v }
            set f [namespace current]::_poll_[incr [namespace current]::_awaitCounter]
            set $f 0
            after 200 [list set $f 1]
            vwait $f
            unset $f
        }
    }

    # Let the event loop run $ms, for "nothing more arrives" checks.
    proc settle {{ms 1500}} {
        set f [namespace current]::_settle_[incr [namespace current]::_awaitCounter]
        set $f 0
        after $ms [list set $f 1]
        vwait $f
        unset $f
    }

    # Join $acc to the test's room; $unlock submits the empty owner form
    # so the room a first joiner created opens (as test_muc_edit.tcl).
    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        variable TIMEOUT
        set ev [awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }]
        if {$unlock} {
            set done [namespace current]::_unlock_[incr [namespace current]::_awaitCounter]
            set ${done} 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        return $ev
    }

    # juliet subscribes to the room with nick juliet, the messages node
    # among the events, and the module says so with <Subscribed>.
    proc subscribe {} {
        variable JULIET
        variable ROOM
        awaitEvent mucsub <Subscribed> -acc $JULIET -jid $ROOM {
            call mucsub subscribe -acc $JULIET -jid $ROOM -nick juliet
        }
    }

    # romeo says $body in the room and juliet's room chat gets it.
    proc romeoSays {body} {
        variable ROMEO
        variable JULIET
        variable CHAT
        awaitEvent message <New> -acc $JULIET -jid $CHAT {
            [tacky client $ROMEO] message send -chat $CHAT -body $body
        }
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable JULIET

        server_tacky
        tacky account add -acc $ROMEO -password mucsapass \
            -domain $HOST -username mucsa
        tacky account add -acc $JULIET -password mucsbpass \
            -domain $HOST -username mucsb

        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET

        wait_events {
            {conn <State> -acc mucsa@example.local -state connected}
            {conn <State> -acc mucsb@example.local -state connected}
            {message <CatchupDone> -acc mucsa@example.local -jid ""}
            {message <CatchupDone> -acc mucsb@example.local -jid ""}
        }
    }

    # A fresh room per test, created and opened by romeo, who stays in it.
    proc setup {} {
        variable ROMEO
        variable ROOM
        variable CHAT
        variable roomSeq
        set ROOM "mucsub[clock seconds]-[incr roomSeq]@conference.example.local"
        set CHAT "$ROOM?join"
        bringUp
        joinRoom $ROMEO romeo 1
    }

    # Leave nothing subscribed behind: juliet's account is shared by every
    # suite, and a subscription would deliver this room to them all.
    proc cleanup {} {
        variable JULIET
        variable ROOM
        catch {call mucsub unsubscribe -acc $JULIET -jid $ROOM}
        catch {tacky destroy}
    }

    set common {
        -constraints {withServer notProsody notMongoose notOpenfire}
        -setup { ::test::mucsub_int::setup }
        -cleanup { ::test::mucsub_int::cleanup }
    }

    test mucsub-int-supported \
        {a room created with ejabberd's default options supports MUC/Sub} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            expr {!![call mucsub supported -acc $JULIET -jid $ROOM]}
        } -result 1

    # $who as $acc's `muc people` lists them in the room, or "".
    proc person {acc who} {
        variable ROOM
        foreach p [dict get [[tacky client $acc] muc people -jid $ROOM] people] {
            if {[dict get $p jid] eq $who} { return $p }
        }
        return ""
    }

    test mucsub-int-people-list-a-subscriber-not-in-the-room \
        {the room's owner, back in the room, lists a subscriber who never joined among its people: absent, subscribed, by real JID and nick, with the owner's verbs on them (ban, make admin, unsubscribe) and no role verb} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            subscribe
            awaitEvent muc <Left> -acc $ROMEO -jid $ROOM {
                [tacky client $ROMEO] muc leave -jid $ROOM
            }
            joinRoom $ROMEO romeo
            pollUntil {[person $::test::mucsub_int::ROMEO $::test::mucsub_int::JULIET] ne ""}
            set p [person $ROMEO $JULIET]
            list [dict get $p present] [dict get $p subscribed] [dict get $p nick] \
                [dict get $p group] [dict get $p affiliation] \
                [lmap k {ban make_admin make_owner grant_membership unsubscribe kick make_moderator} {
                    dict get $p caps $k
                }]
        } -result {0 1 juliet absent none {1 1 1 1 1 0 0}}

    # The user, 2026-11-24: a MUC/Sub room's offline members were listed
    # by address alone though the roster names them and the subscribers
    # list gives each a nick. The absent subscriber's `name` is the nick
    # the room's list gives, and the roster's name once there is one.
    test mucsub-int-people-name-an-absent-subscriber \
        {an absent subscriber is named by the nick the subscribers list gives, and by the owner's roster name for them once the roster has one} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            subscribe
            awaitEvent muc <Left> -acc $ROMEO -jid $ROOM {
                [tacky client $ROMEO] muc leave -jid $ROOM
            }
            joinRoom $ROMEO romeo
            pollUntil {[person $::test::mucsub_int::ROMEO $::test::mucsub_int::JULIET] ne ""}
            set before [dict get [person $ROMEO $JULIET] name]
            awaitEvent roster <Changed> -acc $ROMEO {
                [tacky client $ROMEO] roster item -jid $JULIET -name "Jules Capulet"
            }
            set after [dict get [person $ROMEO $JULIET] name]
            catch {[tacky client $ROMEO] roster remove -jid $JULIET}
            list $before $after
        } -result {juliet {Jules Capulet}}

    test mucsub-int-message-reaches-subscriber-without-join \
        {a subscriber that never joined gets the room's message in its room chat} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            subscribe
            set ev [romeoSays "to the subscribers"]
            settle
            list [::test::helpers::msgText [dict get $ev -message]] \
                [expr {!![call muc is_joined -acc $JULIET -jid $ROOM]}] \
                [expr {!![call mucsub subscribed -acc $JULIET -jid $ROOM]}] \
                [count $JULIET "to the subscribers"]
        } -result {{to the subscribers} 0 1 1}

    test mucsub-int-subscriber-sends-without-join \
        {a subscriber's message to the room goes out unjoined, reaches the occupant and is confirmed} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            subscribe
            set confirmed [namespace current]::_confirmed
            set $confirmed ""
            set tag [tacky listen message <Confirmed> -acc $JULIET -jid $CHAT \
                [list apply {{v argsL} { set $v $argsL }} $confirmed]]
            try {
                set ev [awaitEvent message <New> -acc $ROMEO -jid $CHAT {
                    [tacky client $JULIET] message send -chat $CHAT \
                        -body "from outside"
                }]
                wait_var $confirmed 10000
            } finally {
                tacky unlisten $tag
            }
            settle
            list [::test::helpers::msgText [dict get $ev -message]] \
                [count $ROMEO "from outside"] [count $JULIET "from outside"]
        } -result {{from outside} 1 1}

    # ejabberd 26.12 stamps occupant ids in every room. In one that stamps
    # none a line from outside waits for the join: test_room_unheard.tcl.

    # The room made private (members only, addresses shown), juliet its
    # member and following it without a join.
    proc privateFollowed {} {
        variable ROMEO
        variable JULIET
        variable ROOM
        call muc affiliation -acc $ROMEO -jid $ROOM -target $JULIET -affiliation member
        set form [call muc get_config -acc $ROMEO -jid $ROOM]
        call muc set_config -acc $ROMEO -jid $ROOM -form [::tacky::forms::apply $form \
            {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
        subscribe
        settle 3000
    }

    # {encryption status unreadable} of each row on $acc that says $body, or
    # that could not be read.
    proc sealedRows {acc body} {
        variable CHAT
        lmap r [[tacky client $acc] message messagestore rows $CHAT] {
            if {[dict get $r notice] ne "" || ([dict get $r body] ne $body && [dict get $r unreadable] eq "")} continue
            list [dict get $r encryption] [dict get $r server_status] [dict get $r unreadable]
        }
    }

    test mucsub-int-a-line-to-a-private-room-goes-encrypted \
        {a private room (members only, addresses shown) juliet follows without a join: her line asks for its members, goes encrypted, and romeo, whom no presence told who she is, reads it} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            privateFollowed
            [tacky client $JULIET] message send -chat $CHAT -body "sealed from outside"
            pollUntil {[count $ROMEO "sealed from outside"]} 40000
            list [sealedRows $JULIET "sealed from outside"] [sealedRows $ROMEO "sealed from outside"]
        } -result {{{omemo {} {}}} {{omemo {} {}}}}

    test mucsub-int-a-line-to-a-private-room-read-by-a-subscriber \
        {the same, romeo out of the room and following it too: he reads her line} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            privateFollowed
            awaitEvent mucsub <Subscribed> -acc $ROMEO -jid $ROOM {
                call mucsub subscribe -acc $ROMEO -jid $ROOM -nick romeo
            }
            awaitEvent muc <Left> -acc $ROMEO -jid $ROOM { tacky muc leave -acc $ROMEO -jid $ROOM }
            settle 2000
            [tacky client $JULIET] message send -chat $CHAT -body "to a subscriber"
            pollUntil {[count $ROMEO "to a subscriber"]} 40000
            sealedRows $ROMEO "to a subscriber"
        } -result {{omemo {} {}}}

    test mucsub-int-a-line-to-a-private-room-by-occupants-who-follow-it \
        {the same room, both in it and both following it, as an app does that follows every room it is in: a line each way, waits for nothing and is there once, read} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            privateFollowed
            awaitEvent mucsub <Subscribed> -acc $ROMEO -jid $ROOM {
                call mucsub subscribe -acc $ROMEO -jid $ROOM -nick romeo
            }
            joinRoom $JULIET juliet
            [tacky client $JULIET] message send -chat $CHAT -body "from her"
            [tacky client $ROMEO] message send -chat $CHAT -body "from him"
            pollUntil {[count $ROMEO "from her"] && [count $JULIET "from him"]} 20000
            settle 5000
            lmap acc [list $JULIET $ROMEO] { list [sealedRows $acc "from her"] [sealedRows $acc "from him"] }
        } -result {{{{omemo {} {}}} {{omemo {} {}}}} {{{omemo {} {}}} {{omemo {} {}}}}}

    test mucsub-int-a-line-to-a-private-room-read-from-its-archive \
        {the same, romeo away when she writes and in the room again after: he reads her line from the room's archive} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            privateFollowed
            awaitEvent conn <State> -acc $ROMEO -state disconnected { tacky account disable -acc $ROMEO }
            awaitEvent message <Confirmed> -acc $JULIET -jid $CHAT {
                [tacky client $JULIET] message send -chat $CHAT -body "while he was away"
            }
            awaitEvent message <CatchupDone> -acc $ROMEO -jid "" { tacky account enable -acc $ROMEO }
            joinRoom $ROMEO romeo
            pollUntil {[count $ROMEO "while he was away"]} 40000
            sealedRows $ROMEO "while he was away"
        } -result {{omemo {} {}}}

    test mucsub-int-offline-subscriber-catches-up-once \
        {what the room said while the subscriber was offline lands in its room chat exactly once} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            subscribe
            awaitEvent conn <State> -acc $JULIET -state disconnected {
                tacky account disable -acc $JULIET
            }
            foreach body {"while away one" "while away two"} {
                awaitEvent message <Confirmed> -acc $ROMEO -jid $CHAT {
                    [tacky client $ROMEO] message send -chat $CHAT -body $body
                }
            }
            awaitEvent message <CatchupDone> -acc $JULIET -jid "" {
                tacky account enable -acc $JULIET
            }
            # Both there within the suites' 30 s, not pollUntil's 10: on a
            # loaded ejabberd rig the second came later (2026-11-07). The
            # three seconds after are the window a second copy shows in.
            pollUntil {[count $JULIET "while away one"] && [count $JULIET "while away two"]} 30000
            settle 3000
            list [count $JULIET "while away one"] [count $JULIET "while away two"]
        } -result {1 1}

    # juliet's other device subscribed while this one was away: its rows do
    # not name the room when it signs in, and the walk of her archive does not
    # wait for the service's list.
    test mucsub-int-a-subscription-made-while-away-loses-no-message \
        {a room subscribed to from elsewhere while this device was off: what it said meanwhile is in its chat, once, after the sign-in} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            subscribe
            [tacky client $JULIET] mucsub Drop $ROOM
            awaitEvent conn <State> -acc $JULIET -state disconnected {
                tacky account disable -acc $JULIET
            }
            foreach body {"unheard one" "unheard two"} {
                awaitEvent message <Confirmed> -acc $ROMEO -jid $CHAT {
                    [tacky client $ROMEO] message send -chat $CHAT -body $body
                }
            }
            awaitEvent message <CatchupDone> -acc $JULIET -jid "" {
                tacky account enable -acc $JULIET
            }
            pollUntil {[count $JULIET "unheard one"] && [count $JULIET "unheard two"]} 30000
            settle 3000
            list [count $JULIET "unheard one"] [count $JULIET "unheard two"]
        } -result {1 1}

    # romeo answers in a thread and corrects the answer, as a bot appends
    # its timing (the 1.4.0-rc6 report); answers the thread's id.
    proc romeoAnswersAndCorrects {} {
        variable ROMEO
        variable CHAT
        set r [tacky client $ROMEO]
        # Each send's own <Confirmed> with its stanza-id (server_room_send):
        # the next one on the chat may be the ack's, or the root's again.
        set root [server_room_send $ROMEO $CHAT -body "is it in rc6?"]
        set thread [dict get [$r message thread_id -chat $CHAT -id [dict get $root -id]] thread]
        set reply [server_room_send $ROMEO $CHAT -body "yes, it is" -thread $thread]
        $r message edit -chat $CHAT -id [dict get $reply -id] -body "yes, it is\n— 39s, 3 steps"
        settle 2000
        return $thread
    }

    proc threadOf {acc thread} {
        variable CHAT
        set v [namespace current]::_hist_[incr [namespace current]::_awaitCounter]
        set $v ""
        [tacky client $acc] message history -chat $CHAT -limit 20 -thread $thread \
            -command [list apply {{v r} { set $v $r }} $v]
        wait_var $v 15000
        lmap m [set $v] { ::test::helpers::msgText $m }
    }

    test mucsub-int-offline-subscriber-a-corrected-thread-reply-once \
        {a corrected reply in a thread, caught up by an offline subscriber, is one row with the corrected words} \
        {*}$common \
        -body {
            variable JULIET
            subscribe
            awaitEvent conn <State> -acc $JULIET -state disconnected {
                tacky account disable -acc $JULIET
            }
            set thread [romeoAnswersAndCorrects]
            awaitEvent message <CatchupDone> -acc $JULIET -jid "" {
                tacky account enable -acc $JULIET
            }
            pollUntil {[llength [::test::mucsub_int::threadOf $::test::mucsub_int::JULIET $thread]]} 30000
            settle 3000
            threadOf $JULIET $thread
        } -result [list "yes, it is\n— 39s, 3 steps"]

    test mucsub-int-subscriber-a-corrected-thread-reply-once \
        {a corrected reply in a thread, sent to a subscriber that is online and not in the room, is one row with the corrected words} \
        {*}$common \
        -body {
            variable JULIET
            subscribe
            set thread [romeoAnswersAndCorrects]
            settle 2000
            threadOf $JULIET $thread
        } -result [list "yes, it is\n— 39s, 3 steps"]

    test mucsub-int-subscriptions-and-subscribers \
        {the account's subscriptions list the room with the nick; the owner sees juliet among its subscribers} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            subscribe
            set mine {}
            foreach s [call mucsub subscriptions -acc $JULIET] {
                if {[dict get $s jid] eq $ROOM} {
                    lappend mine [dict get $s nick] \
                        [expr {"messages" in [dict get $s events]}]
                }
            }
            set theirs {}
            foreach s [call mucsub subscribers -acc $ROMEO -jid $ROOM] {
                lappend theirs [list [jid bare [dict get $s jid]] [dict get $s nick]]
            }
            list $mine $theirs
        } -result {{juliet 1} {{mucsb@example.local juliet}}}

    # Issue 74: ejabberd keeps a subscription's own nick when its occupant
    # changes theirs; the subscription follows ours (mucsub FollowNick).
    proc subscriberNick {} {
        variable ROMEO
        variable ROOM
        variable JULIET
        foreach s [call mucsub subscribers -acc $ROMEO -jid $ROOM] {
            if {[jid bare [dict get $s jid]] eq $JULIET} { return [dict get $s nick] }
        }
        return ""
    }

    test mucsub-int-subscription-follows-our-nick \
        {issue 74: joined under another nick than the subscription's, and after a nick change in the room, the room lists our subscription under the nick we hold; the owner's people show us once} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            subscribe
            joinRoom $JULIET jules
            pollUntil {[::test::mucsub_int::subscriberNick] eq "jules"}
            set joined [list [subscriberNick] [[tacky client $JULIET] mucsub nick -jid $ROOM]]
            awaitEvent muc <NickChanged> -acc $JULIET -jid $ROOM {
                [tacky client $JULIET] muc nick -jid $ROOM -nick julia
            }
            pollUntil {[::test::mucsub_int::subscriberNick] eq "julia"}
            settle
            set rows [lmap p [dict get [[tacky client $ROMEO] muc people -jid $ROOM] people] {
                if {[dict get $p jid] ne $JULIET} continue
                list [dict get $p nick] [dict get $p present]
            }]
            list $joined [subscriberNick] [[tacky client $JULIET] mucsub nick -jid $ROOM] $rows
        } -result {{jules jules} julia julia {{julia 1}}}

    test mucsub-int-join-takes-over-and-leave-hands-back \
        {joined, the room's message arrives once by groupchat; after leaving, mucsub delivers again} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            subscribe
            joinRoom $JULIET juliet
            romeoSays "while joined"
            settle
            set joined [count $JULIET "while joined"]
            awaitEvent muc <Left> -acc $JULIET -jid $ROOM {
                [tacky client $JULIET] muc leave -jid $ROOM
            }
            romeoSays "after leaving"
            settle
            list $joined [count $JULIET "while joined"] \
                [count $JULIET "after leaving"] \
                [expr {!![call muc is_joined -acc $JULIET -jid $ROOM]}] \
                [expr {!![call mucsub subscribed -acc $JULIET -jid $ROOM]}]
        } -result {1 1 1 0 1}

    test mucsub-int-kick-unsubscribes \
        {a subscriber kicked from the room is unsubscribed: <Unsubscribed> and no row in subscriptions} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            subscribe
            joinRoom $JULIET juliet
            set ev [awaitEvent mucsub <Unsubscribed> -acc $JULIET -jid $ROOM {
                [tacky client $ROMEO] muc kick -jid $ROOM -nick juliet
            }]
            set listed 0
            foreach s [call mucsub subscriptions -acc $JULIET] {
                if {[dict get $s jid] eq $ROOM} { incr listed }
            }
            list [dict get $ev -reason] $listed \
                [expr {!![call mucsub subscribed -acc $JULIET -jid $ROOM]}]
        } -result {kicked 0 0}

    test mucsub-int-unsubscribe-stops-delivery \
        {unsubscribe removes the subscription and the room's messages stop arriving} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT
            subscribe
            romeoSays "before unsubscribing"
            awaitEvent mucsub <Unsubscribed> -acc $JULIET -jid $ROOM {
                call mucsub unsubscribe -acc $JULIET -jid $ROOM
            }
            set listed 0
            foreach s [call mucsub subscriptions -acc $JULIET] {
                if {[dict get $s jid] eq $ROOM} { incr listed }
            }
            awaitEvent message <Confirmed> -acc $ROMEO -jid $CHAT {
                [tacky client $ROMEO] message send -chat $CHAT \
                    -body "after unsubscribing"
            }
            settle 3000
            list $listed [count $JULIET "before unsubscribing"] \
                [count $JULIET "after unsubscribing"] \
                [expr {!![call mucsub subscribed -acc $JULIET -jid $ROOM]}]
        } -result {0 1 0 0}

    # interop #52: a room takes a private message from an occupant only.
    # ejabberd checks allowpm against the role of the sending full JID, so
    # with private messages for participants a resource that is not in the
    # room (only subscribed, or out of it since a fresh session) was
    # refused forbidden "You are not allowed to send private messages",
    # while the account's device in the room sent fine. libtacky joins the
    # room first (muc PmGate, message PmHeld).

    # romeo, the owner, lets only participants send private messages, and
    # with $extra (field value ...) sets more.
    proc allowPm {who {extra {}}} {
        variable ROMEO
        variable ROOM
        set form [call muc get_config -acc $ROMEO -jid $ROOM]
        set form [::tacky::forms::apply $form [list muc#roomconfig_allowpm $who {*}$extra]]
        call muc set_config -acc $ROMEO -jid $ROOM -form $form
    }

    # juliet's row of $body in her private chat with romeo:
    # {server_status fail_reason}, or "" when there is none.
    proc pmRow {body} {
        variable JULIET
        variable ROOM
        foreach m [dict get \
                [[tacky client $JULIET] message messagestore get latest $ROOM/romeo] messages] {
            if {[::test::helpers::msgText $m] eq $body} {
                return [list [dict get $m server_status] [dict getdef $m fail_reason ""]]
            }
        }
        return ""
    }

    # juliet sends romeo $body privately; romeo's copy, from $ROOM/juliet.
    proc julietWhispers {body} {
        variable ROMEO
        variable JULIET
        variable ROOM
        awaitEvent message <New> -acc $ROMEO -jid $ROOM/juliet {
            [tacky client $JULIET] message send -chat $ROOM/romeo -body $body
        }
    }

    proc dropBookmark {} {
        variable JULIET
        variable ROOM
        catch {[tacky client $JULIET] bookmarks remove -jid $ROOM}
    }

    test mucsub-int-pm-from-a-subscriber-joins-first \
        {a private message from a client only subscribed to a room that keeps private messages to participants joins the room first and reaches the occupant (interop #52)} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            allowPm participants
            subscribe
            set before [expr {!![call muc is_joined -acc $JULIET -jid $ROOM]}]
            set ev [julietWhispers "pm from a follower"]
            pollUntil {[lindex [::test::mucsub_int::pmRow "pm from a follower"] 0] eq ""}
            list $before [::test::helpers::msgText [dict get $ev -message]] \
                [expr {!![call muc is_joined -acc $JULIET -jid $ROOM]}] \
                [pmRow "pm from a follower"]
        } -result {0 {pm from a follower} 1 {{} {}}}

    test mucsub-int-pm-after-a-fresh-session \
        {a private message sent as soon as a fresh session is up, before or while the bookmark rejoins the room, waits for the room and reaches the occupant (interop #52)} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            allowPm participants
            awaitEvent muc <Joined> -acc $JULIET -jid $ROOM {
                [tacky client $JULIET] bookmarks item -jid $ROOM -nick juliet -autojoin 1
            }
            awaitEvent conn <State> -acc $JULIET -state disconnected {
                tacky account disable -acc $JULIET
            }
            set ev [awaitEvent message <New> -acc $::test::mucsub_int::ROMEO -jid $ROOM/juliet {
                awaitEvent conn <State> -acc $JULIET -state connected {
                    tacky account enable -acc $JULIET
                }
                [tacky client $JULIET] message send -chat $ROOM/romeo -body "pm after a reconnect"
            }]
            pollUntil {[lindex [::test::mucsub_int::pmRow "pm after a reconnect"] 0] eq ""}
            list [::test::helpers::msgText [dict get $ev -message]] \
                [pmRow "pm after a reconnect"]
        } -cleanup {
            ::test::mucsub_int::dropBookmark
            ::test::mucsub_int::cleanup
        } -result {{pm after a reconnect} {{} {}}}

    test mucsub-int-pm-room-refuses-the-join \
        {a private message from outside a members-only room the client cannot join fails as not-in-room, not with the room's forbidden (interop #52)} \
        {*}$common \
        -body {
            variable JULIET
            variable ROOM
            allowPm participants {muc#roomconfig_membersonly 1}
            [tacky client $JULIET] bookmarks item -jid $ROOM -nick juliet -autojoin 0
            pollUntil {[[tacky client $::test::mucsub_int::JULIET] bookmarks Row $::test::mucsub_int::ROOM] ne ""}
            set ev [awaitEvent message <Status> -acc $JULIET -jid $ROOM/romeo -server_status failed {
                [tacky client $JULIET] message send -chat $ROOM/romeo -body "pm from outside"
            }]
            list [dict get $ev -fail_reason] [pmRow "pm from outside"] \
                [expr {!![call muc is_joined -acc $JULIET -jid $ROOM]}]
        } -cleanup {
            ::test::mucsub_int::dropBookmark
            ::test::mucsub_int::cleanup
        } -result {not-in-room {failed not-in-room} 0}

    # The room made persistent by its owner, romeo, as anotherim-server's
    # rooms are by default (the rig's are not): a restart keeps it, and its
    # subscribers, rather than dropping a temporary room.
    proc makePersistent {} {
        variable ROMEO
        variable ROOM
        set form [call muc get_config -acc $ROMEO -jid $ROOM]
        set form [::tacky::forms::apply $form [list muc#roomconfig_persistentroom 1]]
        call muc set_config -acc $ROMEO -jid $ROOM -form $form
    }

    # ejabberd restarted through its HTTP API (mod_http_api; the rig lets
    # the loopback run every command but stop and start), as a server
    # upgrade or a crash would: every room process is gone, and comes back
    # from the database.
    proc restartServer {} {
        package require http
        set port [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne ""
            ? $::env(XMPP_HTTP_PORT) : 5280}]
        set tok [::http::geturl http://127.0.0.1:$port/api/restart \
            -type application/json -query "{}" -timeout 20000]
        try {
            set code [::http::ncode $tok]
            set body [::http::data $tok]
        } finally {
            ::http::cleanup $tok
        }
        if {$code != 200} { error "restart: HTTP $code: [string range $body 0 200]" }
    }

    # Both accounts down and connected again after the restart, the
    # catch-up and the domain walk (which asks the conference service for
    # the subscriptions) done.
    proc reconnected {} {
        variable ROMEO
        variable JULIET
        set ::test::mucsub_int::_states {}
        set tag [tacky listen conn <State> [list apply {{argsL} {
            lappend ::test::mucsub_int::_states [dict get $argsL -acc] [dict get $argsL -state]
        }}]]
        try {
            restartServer
            foreach acc [list $ROMEO $JULIET] {
                set ok [pollUntil {[::test::mucsub_int::cameBack $acc]} 120000]
                if {!$ok} { error "$acc did not connect again after the restart: $::test::mucsub_int::_states" }
            }
        } finally {
            tacky unlisten $tag
        }
        # The catch-up and the service walk after the connect.
        settle 5000
    }

    # Whether $acc went down and then connected again since the restart.
    proc cameBack {acc} {
        set down 0
        foreach {a st} $::test::mucsub_int::_states {
            if {$a ne $acc} continue
            if {$st ne "connected"} { set down 1 } elseif {$down} { return 1 }
        }
        return 0
    }

    # Whether $acc is in the test's room now.
    proc joined {acc} {
        variable ROOM
        expr {![catch {[tacky client $acc] muc is_joined -jid $ROOM} j] && $j}
    }

    # Last: it restarts the server under every client of the run.
    test mucsub-int-subscription-survives-a-server-restart \
        {after ejabberd restarts, the conference service still lists juliet's subscription to the persistent room, the module keeps it, and the room's next message reaches her without a join} \
        {*}$common \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT
            makePersistent
            subscribe
            reconnected
            # The room is not joined by anyone yet: the service must find
            # the subscription in its database, not among running rooms.
            set listed {}
            foreach s [call mucsub subscriptions -acc $JULIET] {
                if {[dict get $s jid] eq $ROOM} { lappend listed [dict get $s nick] }
            }
            set kept [expr {!![call mucsub subscribed -acc $JULIET -jid $ROOM]}]
            # romeo back in the room (muc rejoins it after a reconnect, or
            # we join it here), then a message that must reach juliet.
            if {![pollUntil {[::test::mucsub_int::joined $::test::mucsub_int::ROMEO]} 30000]} {
                joinRoom $ROMEO romeo
            }
            romeoSays "after the restart"
            list $listed $kept [count $JULIET "after the restart"]
        } \
        -cleanup {
            catch {call muc destroy_room -acc $::test::mucsub_int::ROMEO -jid $::test::mucsub_int::ROOM}
            ::test::mucsub_int::cleanup
        } \
        -result {juliet 1 1}
}
