# XEP-0280 Message Carbons with two devices of one account, end to end
# through a real server, and XEP-0359's ids keeping one row per message
# where carbons and the archive both bring it. carba's device 1 is the
# `tacky` account, its device 2 a second libtacky client of carba with a
# store of its own; carbb writes to and is written to. A send on one device
# is an outgoing row on the other (the sent carbon), a message to carba
# reaches both (the received carbon), and a walk of the archive after
# either brings no second row. A carbon is taken only from our own bare
# JID: carbb wrapping a "sent" carbon of its own making changes nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::carbons_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A carba@example.local
    variable B carbb@example.local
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
        set ROOM carb[clock milliseconds]@conference.example.local
    }

    proc cleanup {} {
        variable A2
        if {$A2 ne ""} { catch {$A2 destroy} }
        set A2 ""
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


    variable A2 ""

    # carba's second device, connected, with carbons on (the client enables
    # them at once on a session, Bind 2 or not).
    proc twin {} {
        variable HOST
        variable A2
        set A2 [tacky_client [namespace current]::devtwo -username carba \
            -password carbapass -host $HOST -resource devtwo -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $A2 connect
        waitUntil {[jid resource [$A2 cget -jid]] ne "" && [$A2 conn isReady]} 20000
        $A2 omemo set_enabled -jid carbb@example.local -value 0
        # Its carbons and its catch-up settled before a case writes.
        settle 1500
        return $A2
    }

    proc setupTwo {} {
        setup
        twin
    }

    # Rows of client $c in $chat whose text is $body.
    proc clientRows {c chat body} {
        lmap m [dict get [$c message messagestore get latest $chat 200] messages] {
            if {[::test::helpers::msgText $m] ne $body} continue
            set m
        }
    }

    proc outgoing {rows} { lmap m $rows { dict get $m is_outgoing } }

    set common {
        -constraints withServer
        -setup { ::test::carbons_int::setupTwo }
        -cleanup { ::test::carbons_int::cleanup }
    }

    test carbons-int-a-send-on-one-device-is-ours-on-the-other \
        {device 2's send reaches carbb and is one outgoing row on device 1} \
        {*}$common \
        -body {
            variable A
            variable A2
            variable B
            $A2 message send -chat $B -body "from device two"
            waitUntil {[llength [rowsOf $B $A "from device two"]]
                && [llength [rowsOf $A $B "from device two"]]}
            settle 500
            list [outgoing [rowsOf $A $B "from device two"]] \
                [outgoing [rowsOf $B $A "from device two"]]
        } -result {1 0}

    test carbons-int-a-message-to-us-reaches-both-devices \
        {carbb's message is one incoming row on each of carba's devices} \
        {*}$common \
        -body {
            variable A
            variable A2
            variable B
            tacky message send -acc $B -chat $A -body "to both of you"
            waitUntil {[llength [rowsOf $A $B "to both of you"]]
                && [llength [clientRows $A2 $B "to both of you"]]}
            settle 500
            list [outgoing [rowsOf $A $B "to both of you"]] \
                [outgoing [clientRows $A2 $B "to both of you"]]
        } -result {0 0}

    # Both came to device 1 live, one by carbon; its walk of the archive
    # after a reconnect pages over both again (the archive keeps our sends
    # and what we got), and XEP-0359's ids make them the rows it has.
    test carbons-int-a-reconnect-walk-keeps-one-row-each \
        {after a reconnect's catch-up device 1 still has one row for the carbon-copied send and one for the reply} \
        {*}$common \
        -body {
            variable A
            variable A2
            variable B
            variable TIMEOUT
            $A2 message send -chat $B -body "sent elsewhere"
            waitUntil {[llength [rowsOf $A $B "sent elsewhere"]] && [llength [rowsOf $B $A "sent elsewhere"]]}
            tacky message send -acc $B -chat $A -body "answered here"
            waitUntil {[llength [rowsOf $A $B "answered here"]]}
            tacky account disable -acc $A
            settle 500
            set seen [expect_events [list [list message <CatchupDone> -acc $A -jid ""]]]
            tacky account enable -acc $A
            wait_expected $seen $TIMEOUT
            call message history -acc $A -chat $B -limit 50
            list [llength [rowsOf $A $B "sent elsewhere"]] [llength [rowsOf $A $B "answered here"]]
        } -result {1 1}

    # A fresh installation of carba's pages the archive: device 2's send is
    # ours there too (it went out from our account), once.
    test carbons-int-a-fresh-store-sees-the-other-devices-send-as-ours \
        {a fresh store's history holds device 2's send once, outgoing} \
        {*}$common \
        -body {
            variable A
            variable A2
            variable B
            variable TIMEOUT
            $A2 message send -chat $B -body "for the archive"
            waitUntil {[llength [rowsOf $B $A "for the archive"]]}
            catch {$A2 destroy}
            set A2 ""
            server_tacky_destroy
            server_tacky
            account $A
            wait_events [list [list message <CatchupDone> -acc $A -jid ""]] $TIMEOUT
            call message history -acc $A -chat $B -limit 50
            outgoing [rowsOf $A $B "for the archive"]
        } -result {1}

    # XEP-0280 §11: a carbon is believed only when it comes from our own
    # bare JID. carbb sends carba a <sent/> wrapper holding a message "from
    # carba": no row of carba's says carba wrote it.
    test carbons-int-a-forged-carbon-is-not-ours \
        {a sent carbon written by the peer makes no outgoing row} \
        {*}$common \
        -body {
            variable A
            variable B
            [tacky client $B] conn writeImmediate [j message -to $A -id forged-carbon-1 {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j message -ns jabber:client -type chat -from $A/devtwo -to $B -id inner-forged-1 {
                            j body -body "words put in our mouth"
                        }
                    }
                }
            }]
            tacky message send -acc $B -chat $A -body "after the forged carbon"
            waitUntil {[llength [rowsOf $A $B "after the forged carbon"]]}
            settle 300
            list [outgoing [rowsOf $A $B "words put in our mouth"]] \
                [outgoing [clientRows $::test::carbons_int::A2 $B "words put in our mouth"]]
        } -result {{} {}}
}

cleanupTests
