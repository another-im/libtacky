# XEP-0444 Message Reactions end to end through a real server, in a 1:1
# chat and in a room. reacta writes, reactb reacts: each `message react`
# toggles one emoji in reactb's set, and the whole set goes out every time
# (XEP-0444 §3: a reaction stanza replaces the sender's earlier one), so
# reacta's row holds what reactb's set is now, per sender, last writer
# wins. reactb's own row says which are its own (`mine`). A fresh store
# walking the archive comes to the same reactions.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::reactions_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A reacta@example.local
    variable B reactb@example.local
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
        set ROOM react[clock milliseconds]@conference.example.local
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # $acc joins ROOM as $nick; the first joiner creates it (an instant
    # room: the empty owner form unlocks it for the second).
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
    }


    # $from writes $body to $chat ($peerChat on $to's side) and waits for
    # $to to have it; answers {the writer's id, the reader's id}.
    proc sendWait {from to chat peerChat body} {
        set heard [awaitEvent message <New> -acc $to -jid $peerChat {
            set sent [awaitEvent message <Confirmed> -acc $from -jid $chat {
                tacky message send -acc $from -chat $chat -body $body
            }]
        }]
        list [dict get $sent -id] [dict get $heard -message id]
    }

    # $acc toggles $emoji on the row $id of $chat, and $watcher's
    # <Reactions> for $watchChat follows; answers that event's reactions.
    proc reactWait {acc chat id emoji watcher watchChat} {
        set ev [awaitEvent message <Reactions> -acc $watcher -jid $watchChat {
            tacky message react -acc $acc -chat $chat -id $id -emoji $emoji
        }]
        dict get $ev -reactions
    }

    # A reactions map as {emoji count mine} triples, sorted by emoji.
    proc shape {reactions} {
        set out {}
        foreach e [lsort [dict keys $reactions]] {
            set r [dict get $reactions $e]
            lappend out [list $e [llength [dict get $r reactors]] [dict get $r mine]]
        }
        return $out
    }

    set common {
        -constraints withServer
        -setup { ::test::reactions_int::setup }
        -cleanup { ::test::reactions_int::cleanup }
    }

    # Two emoji, then the first toggled off: reacta's row follows each
    # whole set, and reactb's own row marks both as its own, then one.
    test reactions-int-a-toggle-replaces-the-peers-whole-set \
        {each react sends the reactor's whole set; toggling one off leaves the other on both sides} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "react to me"] aid bid
            set one [reactWait $B $A $bid 👍 $A $B]
            set two [reactWait $B $A $bid ❤️ $A $B]
            set off [reactWait $B $A $bid 👍 $A $B]
            list [shape $one] [shape $two] [shape $off] \
                [shape [dict get [row $A $B "react to me"] reactions]] \
                [shape [dict get [row $B $A "react to me"] reactions]]
        } -result {{{👍 1 0}} {{❤️ 1 0} {👍 1 0}} {{❤️ 1 0}} {{❤️ 1 0}} {{❤️ 1 1}}}

    # Both react with the same emoji to reacta's own message: one emoji,
    # two reactors, reacta's among them (mine) on reacta's side.
    test reactions-int-both-sides-on-one-emoji \
        {the writer and the reader reacting with one emoji count two reactors, each side marking its own} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "both of us"] aid bid
            reactWait $B $A $bid 🎉 $A $B
            reactWait $A $B $aid 🎉 $B $A
            list [shape [dict get [row $A $B "both of us"] reactions]] \
                [shape [dict get [row $B $A "both of us"] reactions]]
        } -result {{{🎉 2 1}} {{🎉 2 1}}}

    # In a room a reaction names the room's stanza-id and its sender is the
    # occupant (XEP-0444 §4.1); the writer's row shows it.
    test reactions-int-a-room-reaction-reaches-the-writer \
        {an occupant's reaction in a room shows on the writer's row, and a toggle off clears it} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A reacta 1
            joinRoom $B reactb
            set chat $ROOM?join
            lassign [sendWait $A $B $chat $chat "room react"] aid bid
            set on [reactWait $B $chat $bid 👀 $A $chat]
            set off [reactWait $B $chat $bid 👀 $A $chat]
            list [shape $on] [shape $off] [shape [dict getdef [row $A $chat "room react"] reactions {}]]
        } -result {{{👀 1 0}} {} {}}

    # A fresh store of reacta's comes to the reactions through the archive
    # alone: the reaction stanza is archived (it carries <store/>) and the
    # walk applies it to the message it names. Not on Openfire 5.1.2
    # (`notOpenfire`): its archive keeps no bodiless message, <store/> or
    # not, so reacta's whole archive (asked without `with`, complete) holds
    # her three messages and none of reactb's reactions (probe of
    # 2026-11-07).
    test reactions-int-a-fresh-store-applies-the-archived-reaction \
        {after a fresh store's catch-up reacta's message carries reactb's reaction} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            variable A
            variable B
            variable TIMEOUT
            lassign [sendWait $A $B $B $A "react in the archive"] aid bid
            reactWait $B $A $bid 🔥 $A $B
            server_tacky_destroy
            server_tacky
            account $A
            wait_events [list [list message <CatchupDone> -acc $A -jid ""]] $TIMEOUT
            call message history -acc $A -chat $B -limit 50
            waitUntil {[llength [rowsOf $A $B "react in the archive"]]}
            shape [dict getdef [row $A $B "react in the archive"] reactions {}]
        } -result {{🔥 1 0}}

    # XEP-0444 §3: the reaction is to one message, by one person; a
    # reaction naming a message that is not in the chat changes no row.
    test reactions-int-a-reaction-to-no-message-changes-nothing \
        {a reaction naming an id the chat does not hold leaves every row without reactions} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "untouched"] aid bid
            [tacky client $B] conn writeImmediate [j message -type chat -to $A -id stray-r-1 {
                j reactions -ns urn:xmpp:reactions:0 -id no-such-message {
                    j reaction -body 💥
                }
                j store -ns urn:xmpp:hints
            }]
            lassign [sendWait $B $A $A $B "after the stray"] -> -
            settle 300
            list [shape [dict getdef [row $A $B "untouched"] reactions {}]] \
                [llength [rowsOf $A $B "untouched"]]
        } -result {{} 1}
}

cleanupTests
