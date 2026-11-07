# XEP-0203 Delayed Delivery and the offline store, end to end through a
# real server. delaya writes while delayb is signed out; when delayb signs
# in, the message comes with the server's stamp (the offline flush, or the
# catch-up's archive walk, whichever brings it) and its row keeps the time
# it was sent, not the time it arrived. A stamp is trusted by how the
# stanza came, never by what its sender wrote: a live message carrying a
# <delay/> of delaya's own making is stored at its arrival.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::delay_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A delaya@example.local
    variable B delayb@example.local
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
        set ROOM delay[clock milliseconds]@conference.example.local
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


    proc nowUs {} { clock microseconds }

    set common {
        -constraints withServer
        -setup { ::test::delay_int::setup }
        -cleanup { ::test::delay_int::cleanup }
    }

    test delay-int-an-offline-message-keeps-its-send-time \
        {a message sent while the recipient was out is stored at its send time, not at the sign-in} \
        {*}$common \
        -body {
            variable A
            variable B
            variable TIMEOUT
            # One exchange first, so delayb's catch-up has an anchor to walk to.
            awaitEvent message <New> -acc $B -jid $A {
                tacky message send -acc $A -chat $B -body "before the gap"
            }
            tacky account disable -acc $B
            settle 500
            set sentAt [nowUs]
            set confirmed [awaitEvent message <Confirmed> -acc $A -jid $B {
                tacky message send -acc $A -chat $B -body "while you were out"
            }]
            settle 3000
            set back [nowUs]
            set seen [expect_events [list [list message <CatchupDone> -acc $B -jid ""]]]
            tacky account enable -acc $B
            wait_expected $seen $TIMEOUT
            waitUntil {[llength [rowsOf $B $A "while you were out"]]}
            set ts [dict get [row $B $A "while you were out"] timestamp]
            list [llength [rowsOf $B $A "while you were out"]] \
                [expr {$ts < $back}] [expr {abs($ts - $sentAt) < 2000000}]
        } -result {1 1 1}

    # Live, delaya's stanza says it was written in 2001 (a <delay/> from
    # our own server's domain, even): the stamp is not taken, and the row
    # is at its arrival, the newest of the chat.
    test delay-int-a-senders-delay-on-a-live-message-is-not-trusted \
        {a live message with a sender-written delay stamp is stored at its arrival} \
        {*}$common \
        -body {
            variable A
            variable B
            set before [nowUs]
            [tacky client $A] conn writeImmediate [j message -type chat -to $B -id forged-delay-1 {
                j body -body "written in 2001, honestly"
                j delay -ns urn:xmpp:delay -stamp 2001-01-01T00:00:00Z -from example.local
            }]
            waitUntil {[llength [rowsOf $B $A "written in 2001, honestly"]]}
            set ts [dict get [row $B $A "written in 2001, honestly"] timestamp]
            list [expr {$ts >= $before - 1000000}] [expr {$ts <= [nowUs]}]
        } -result {1 1}

    # Several sent while out come back in the order they were sent, each at
    # its own time.
    test delay-int-offline-messages-come-back-in-send-order \
        {three messages sent while the recipient was out are stored in their send order and times} \
        {*}$common \
        -body {
            variable A
            variable B
            variable TIMEOUT
            awaitEvent message <New> -acc $B -jid $A {
                tacky message send -acc $A -chat $B -body "anchor for order"
            }
            tacky account disable -acc $B
            settle 500
            set sent {}
            foreach n {1 2 3} {
                set c [awaitEvent message <Confirmed> -acc $A -jid $B {
                    tacky message send -acc $A -chat $B -body "out $n"
                }]
                lappend sent [nowUs]
                settle 1100
            }
            set seen [expect_events [list [list message <CatchupDone> -acc $B -jid ""]]]
            tacky account enable -acc $B
            wait_expected $seen $TIMEOUT
            waitUntil {[llength [rowsOf $B $A "out 3"]]}
            set ts [lmap n {1 2 3} { dict get [row $B $A "out $n"] timestamp }]
            list [expr {$ts eq [lsort -integer $ts]}] \
                [expr {[lindex $ts 1] - [lindex $ts 0] > 500000}] \
                [expr {[lindex $ts 2] - [lindex $ts 1] > 500000}]
        } -result {1 1 1}
}

cleanupTests
