# XEP-0085 Chat State Notifications end to end through a real server.
# statea and stateb are no contacts of each other (no presence, so no
# caps). A message of stateb's carries <active/>, which statea is told,
# but statea's own typing never reaches stateb: a standalone chat state
# goes only to a party that sees our presence, as a receipt does (since
# 1.3.5); a message with a body and no state at all says the peer's
# client takes none (§5.1).
# statec and stated are contacts, and stated's caps name the chatstates
# feature, which is enough; statee only follows statef (statef does not
# see statee's presence), so statee's typing does not reach it. In a room
# every occupant's client decides, so a state goes to a joined room at
# once. send_chat_states 0 sends none.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::chatstates_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A statea@example.local
    variable B stateb@example.local
    variable ROOM ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var argsL} { set $var $argsL }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } on error {msg} {
            error "no [lrange $spec 0 1] within $TIMEOUT ms ($spec): $msg"
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    # A request with -command, waited for: its result, or an error.
    proc call {args} {
        variable TIMEOUT
        set v [namespace current]::_call[incr [namespace current]::Seq]
        set $v ""
        tacky {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how what
        if {$how eq "error"} { error $what }
        return $what
    }

    proc rows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 200] messages
    }

    # Every row of $acc's $chat whose shown text is one of $bodies.
    proc rowsOf {acc chat args} {
        lmap m [rows $acc $chat] {
            if {[::test::helpers::msgText $m] ni $args} continue
            set m
        }
    }

    proc row {acc chat body} {
        set found [rowsOf $acc $chat $body]
        if {![llength $found]} { error "$acc has no row \"$body\" in $chat" }
        lindex $found end
    }

    proc revs {acc chat id} {
        lmap r [tacky message revisions -acc $acc -chat $chat -id $id] {
            list [dict get $r kind] [dict get $r body]
        }
    }

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {} {
        variable A
        variable B
        variable ROOM
        variable TIMEOUT
        server_tacky
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        foreach {acc peer} [list $A $B $B $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        # A room of its own for every case, so no case reads another's
        # archive.
        set ROOM state[clock milliseconds]@conference.example.local
    }

    proc cleanup {} {
        catch {tacky setting set -key send_chat_states -value 1}
        server_tacky_destroy
    }

    # $acc joins ROOM as $nick; the first joiner creates it (an instant
    # room: the empty owner form unlocks it for the second). It returns
    # once the join's catch-up of the room is over: a state that lands
    # while a sync runs is not told (message-chatstate-in-not-told-during-
    # sync), so a case typing earlier would race it.
    proc joinRoom {acc nick {create 0}} {
        variable ROOM
        variable TIMEOUT
        awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }
        if {$create} {
            set done [namespace current]::_unlock[incr [namespace current]::Seq]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        [tacky client $acc] omemo set_enabled -jid $ROOM?join -value 0
        set c [tacky client $acc]
        waitUntil {![$c message Syncing $ROOM?join] && ![$c message RoomSyncing $ROOM?join]}
    }


    variable C statec@example.local
    variable D stated@example.local

    # Every <ChatState> $acc is told for $chat while $script runs and $ms
    # after, as {state nick} pairs (nick "" outside a room).
    proc statesDuring {acc chat ms script} {
        set var [namespace current]::_cs[incr [namespace current]::Seq]
        set $var {}
        set tag [tacky listen message <ChatState> -acc $acc -jid $chat [list apply {{var argsL} {
            lappend $var [list [dict get $argsL -state] [dict getdef $argsL -nick ""]]
        }} $var]]
        try {
            uplevel 1 $script
            settle $ms
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc sendWait {from to chat peerChat body} {
        awaitEvent message <New> -acc $to -jid $peerChat {
            awaitEvent message <Confirmed> -acc $from -jid $chat {
                tacky message send -acc $from -chat $chat -body $body
            }
        }
    }

    # statec and stated up as contacts both ways, each with the other's
    # caps in hand.
    proc setupContacts {} {
        variable C
        variable D
        variable TIMEOUT
        server_tacky
        account $C
        account $D
        wait_events [list \
            [list message <CatchupDone> -acc $C -jid ""] \
            [list message <CatchupDone> -acc $D -jid ""]] $TIMEOUT
        server_befriend $C $D
        foreach {acc peer} [list $C $D $D $C] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        waitUntil {![catch {[tacky client $C] caps peerHas $D http://jabber.org/protocol/chatstates} has] && $has} 20000
    }

    variable E statee@example.local
    variable F statef@example.local

    # statee follows statef (statee's roster says `to`, statef's `from`):
    # statee sees statef's presence and caps, statef does not see statee's.
    proc setupFollower {} {
        variable E
        variable F
        variable TIMEOUT
        server_tacky
        account $E
        account $F
        wait_events [list \
            [list message <CatchupDone> -acc $E -jid ""] \
            [list message <CatchupDone> -acc $F -jid ""]] $TIMEOUT
        set asked [namespace current]::_asked[incr [namespace current]::Seq]
        set $asked 0
        set tag [tacky listen roster <Subscribe> -acc $F -jid $E -type subscribe \
            [list apply {{var args} { set $var 1 }} $asked]]
        try {
            tacky roster subscribe -acc $E -jid $F
            waitUntil {[set $asked]}
            tacky roster approve -acc $F -jid $E -reciprocate 0
        } finally {
            tacky unlisten $tag
        }
        foreach {acc peer} [list $E $F $F $E] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        waitUntil {[tacky roster subscription -acc $E -jid $F] eq "to"
            && [tacky roster subscription -acc $F -jid $E] eq "from"}
        waitUntil {![catch {[tacky client $E] caps peerHas $F http://jabber.org/protocol/chatstates} has] && $has} 20000
    }

    set common {
        -constraints withServer
        -setup { ::test::chatstates_int::setup }
        -cleanup { ::test::chatstates_int::cleanup }
    }

    # stateb's message carries <active/> and statea is told it, but
    # statea's typing does not reach stateb, a stranger who does not see
    # statea's presence, before or after.
    test chatstates-int-typing-never-reaches-a-stranger \
        {typing does not reach a stranger, even after its message carried a chat state} \
        {*}$common \
        -body {
            variable A
            variable B
            set before [statesDuring $B $A 1500 {
                tacky message chat_state -acc $A -chat $B -state composing
            }]
            set told [statesDuring $A $B 500 {
                sendWait $B $A $A $B "I take chat states"
            }]
            set after [statesDuring $B $A 1500 {
                tacky message chat_state -acc $A -chat $B -state composing
                tacky message chat_state -acc $A -chat $B -state paused
            }]
            list $before $told $after
        } -result {{} {{active {}}} {}}

    # A message with a body and no state from stateb's side says its
    # client has none (§5.1): statea goes quiet again.
    test chatstates-int-a-message-without-a-state-stops-ours \
        {after the peer's message without any chat state our typing is not sent} \
        {*}$common \
        -body {
            variable A
            variable B
            sendWait $B $A $A $B "with a state"
            [tacky client $B] conn writeImmediate [j message -type chat -to $A -id nostate-1 {
                j body -body "no state here"
            }]
            waitUntil {[llength [rowsOf $A $B "no state here"]]}
            statesDuring $B $A 1500 {
                tacky message chat_state -acc $A -chat $B -state composing
            }
        } -result {}

    # A contact's caps name the feature: no message needed first.
    test chatstates-int-a-contacts-caps-are-enough \
        {typing reaches a contact whose caps advertise chat states before any message} \
        -constraints withServer \
        -setup { ::test::chatstates_int::setupContacts } \
        -cleanup { ::test::chatstates_int::cleanup } \
        -body {
            variable C
            variable D
            statesDuring $D $C 1500 {
                tacky message chat_state -acc $C -chat $D -state composing
            }
        } -result {{composing {}}}

    # Following a contact is not enough: statef does not see statee's
    # presence, so statee's typing would tell it statee is online.
    test chatstates-int-typing-never-reaches-whom-we-only-follow \
        {typing does not reach a contact who does not see our presence, though its caps name the feature} \
        -constraints withServer \
        -setup { ::test::chatstates_int::setupFollower } \
        -cleanup { ::test::chatstates_int::cleanup } \
        -body {
            variable E
            variable F
            statesDuring $F $E 1500 {
                tacky message chat_state -acc $E -chat $F -state composing
            }
        } -result {}

    # In a room the state goes to the room at once, and the other occupant
    # is told it under the writer's nick; a late state the room replays
    # with history would carry <delay/> and is not told (unit tests).
    test chatstates-int-a-room-state-reaches-the-occupant-under-a-nick \
        {a chat state in a room reaches the other occupant with the writer's nick} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A statea 1
            joinRoom $B stateb
            set chat $ROOM?join
            statesDuring $B $chat 1500 {
                tacky message chat_state -acc $A -chat $chat -state composing
            }
        } -result {{composing statea}}

    # send_chat_states 0: neither a room nor a peer that takes them is
    # sent a state.
    test chatstates-int-off-sends-none \
        {with send_chat_states 0 no chat state leaves, to a room or to a peer that takes them} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A statea 1
            joinRoom $B stateb
            set chat $ROOM?join
            sendWait $B $A $A $B "states welcome"
            tacky setting set -key send_chat_states -value 0
            list [statesDuring $B $chat 1200 {
                tacky message chat_state -acc $A -chat $chat -state composing
            }] [statesDuring $B $A 1200 {
                tacky message chat_state -acc $A -chat $B -state composing
            }]
        } -result {{} {}}
}

cleanupTests
