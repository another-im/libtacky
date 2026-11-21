# The account's own pinned messages (https://ns.another.im/pins/0, chatsync.tcl) between
# two devices of one account through a real server: a pin made on device A
# shows on device B live and after B was away, and a pin names its message
# by every id it has, so a message B sent itself (no stanza-id there in a
# 1:1 chat) is found by the origin-id the pin carries beside the stanza-id
# A's carbon brought.
#
# Accounts no other suite uses (pinsync, twice; pinpeer, its contact;
# tests/servers/_lib.sh). Device A is the `tacky` account, device B a
# second libtacky client of pinsync beside it with a store of its own, as
# test_two_devices.tcl makes it. Each test writes bodies of its own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::pins_sync_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME pinsync@example.local
    variable PEER pinpeer@example.local
    variable B ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Another session of pinsync outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username pinsync \
            -password pinsyncpass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # The <PinnedMessages> device B told, newest last: {jid {id ts}...}.
    variable BEvents {}
    proc onB {args} {
        variable BEvents
        lappend BEvents [list [dict get $args -jid] [lmap p [dict get $args -pins] {
            list [dict get $p id] [dict get $p timestamp]
        }]]
    }

    proc setup {} {
        variable HOST
        variable ME
        variable PEER
        variable B
        variable BEvents
        variable TIMEOUT
        server_tacky
        tacky account add -acc $ME -password pinsyncpass -domain $HOST -username pinsync
        tacky account add -acc $PEER -password pinpeerpass -domain $HOST -username pinpeer
        tacky account enable -acc $ME
        tacky account enable -acc $PEER
        wait_events [list \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $PEER -jid ""]] $TIMEOUT
        foreach {acc peer} [list $ME $PEER $PEER $ME] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        if {[tacky roster subscription -acc $ME -jid $PEER] ne "both"} {
            server_befriend $ME $PEER
            waitUntil {[tacky roster subscription -acc $ME -jid $PEER] eq "both"
                       && [tacky roster subscription -acc $PEER -jid $ME] eq "both"}
        }
        set BEvents {}
        set B [twin devb devb-[clock microseconds]]
        $B omemo set_enabled -jid $PEER -value 0
        $B bus subscribe [namespace current] chats:<PinnedMessages> [namespace current]::onB
        # B's own catch-up walk, and A sealing its synced lists again to B,
        # the device that just joined.
        settle 3000
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    # The stamp of client $c's row in $chat whose text is $body, or "".
    proc stamp {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return [dict get $m timestamp] }
        }
        return ""
    }

    # Whether device B shows a pin of $chat at stamp $ts: by the answer and
    # by the newest <PinnedMessages> it told.
    proc pinnedOnB {chat ts} {
        variable B
        variable BEvents
        set got [lmap p [$B chatsync pinned_messages -jid $chat] { dict get $p timestamp }]
        set told {}
        foreach e $BEvents {
            if {[lindex $e 0] eq $chat} { set told [lmap p [lindex $e 1] { lindex $p 1 }] }
        }
        expr {$ts in $got && $ts in $told}
    }

    proc body {what} { return "$what [clock microseconds]" }

    set common {
        -constraints withServer
        -setup { ::test::pins_sync_int::setup }
        -cleanup { ::test::pins_sync_int::cleanup }
    }

    test pins-sync-int-a-pin-shows-on-the-other-device-live \
        {a message pinned on device A shows pinned on device B, both online} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set text [body live]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[stamp [tacky client $ME] $PEER $text] ne "" && [stamp $B $PEER $text] ne ""}
            tacky chats pin_message -acc $ME -jid $PEER -id [row_id $ME $PEER [stamp [tacky client $ME] $PEER $text]]
            waitUntil {[pinnedOnB $PEER [stamp $B $PEER $text]]}
            set ok 1
        } -result 1

    test pins-sync-int-a-message-sent-on-b-is-found-by-its-origin-id \
        {B sends a message (its row has no stanza-id), A pins it by the stanza-id of the carbon it got, and B finds it by the origin-id the pin carries} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set text [body fromb]
            $B message send -chat $PEER -body $text
            waitUntil {[stamp [tacky client $ME] $PEER $text] ne "" && [stamp $B $PEER $text] ne ""}
            settle 1000
            set ts [stamp [tacky client $ME] $PEER $text]
            set pins [tacky chats pin_message -acc $ME -jid $PEER -id [row_id $ME $PEER $ts]]
            waitUntil {[pinnedOnB $PEER [stamp $B $PEER $text]]}
            set ok 1
        } -result 1

    test pins-sync-int-a-pin-made-while-b-was-away-shows-after-it-reconnects \
        {a message that reached the account and was pinned on A while device B was offline shows pinned on B once B is back: the pin and the message both come with the catch-up} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            variable BEvents
            $B disconnect
            waitUntil {![$B conn isReady]}
            set text [body away]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[stamp [tacky client $ME] $PEER $text] ne ""}
            tacky chats pin_message -acc $ME -jid $PEER -id [row_id $ME $PEER [stamp [tacky client $ME] $PEER $text]]
            settle 1500
            set BEvents {}
            $B connect
            waitUntil {[stamp $B $PEER $text] ne ""}
            waitUntil {[pinnedOnB $PEER [stamp $B $PEER $text]]}
            set ok 1
        } -result 1

    test pins-sync-int-a-message-b-lacks-is-fetched-from-the-archive \
        {a pin on A names a message B no longer holds (B cleared the chat): B asks the account's archive for it by the pin's stanza-id alone and shows it pinned (ejabberd refused the whole query when the pin's origin-id rode beside it in the ids field, RV26 H3)} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set text [body archived]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[stamp [tacky client $ME] $PEER $text] ne "" && [stamp $B $PEER $text] ne ""}
            $B message messagestore clearChat $PEER
            waitUntil {[stamp $B $PEER $text] eq ""}
            tacky chats pin_message -acc $ME -jid $PEER -id [row_id $ME $PEER [stamp [tacky client $ME] $PEER $text]]
            waitUntil {[stamp $B $PEER $text] ne "" && [pinnedOnB $PEER [stamp $B $PEER $text]]}
            set ok 1
        } -result 1
}
