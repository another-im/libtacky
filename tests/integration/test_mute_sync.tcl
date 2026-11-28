# The account's chat levels (https://ns.another.im/mute/0, chatsync.tcl,
# notify.tcl) between two devices of one account through a real server,
# for the quiet level (libtacky#57): a chat made quiet on device A is quiet
# on device B, whose alert for the contact's next message says -quiet 1; a
# mute on A ends it on B, and the chat back on every message on A is loud
# on B again.
#
# Accounts no other suite uses (mutesync, twice; mutepeer, its contact;
# tests/servers/_lib.sh). Device A is the `tacky` account, device B a
# second libtacky client of mutesync beside it with a store of its own, as
# test_pins_sync.tcl makes it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mute_sync_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME mutesync@example.local
    variable PEER mutepeer@example.local
    variable B ""
    variable Seq 0
    # What device B told: its <Settings> for PEER ({muted quiet}) and its
    # <Notify> for PEER ({body quiet}), oldest first.
    variable BSettings {}
    variable BNotify {}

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

    # Another session of mutesync outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username mutesync \
            -password mutesyncpass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc onSettings {args} {
        variable BSettings
        variable PEER
        if {[dict get $args -jid] ne $PEER} return
        lappend BSettings [list [dict get $args -muted] [dict get $args -quiet]]
    }

    proc onNotify {args} {
        variable BNotify
        variable PEER
        if {[dict get $args -jid] ne $PEER} return
        lappend BNotify [list [dict get $args -body] [dict getdef $args -quiet 0]]
    }

    proc setup {} {
        variable HOST
        variable ME
        variable PEER
        variable B
        variable BSettings
        variable BNotify
        variable TIMEOUT
        server_tacky
        tacky account add -acc $ME -password mutesyncpass -domain $HOST -username mutesync
        tacky account add -acc $PEER -password mutepeerpass -domain $HOST -username mutepeer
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
        # A level left by an earlier run: the chat on every message, loud.
        tacky notify set -acc $ME -chat $PEER -muted 0 -quiet 0
        set BSettings {}
        set BNotify {}
        set B [twin devb devb-[clock microseconds]]
        $B omemo set_enabled -jid $PEER -value 0
        $B bus subscribe [namespace current] notify:<Settings> [namespace current]::onSettings
        $B bus subscribe [namespace current] notify:<Notify> [namespace current]::onNotify
        # B's own catch-up walk and its alert grace, and A sealing its synced
        # lists again to B, the device that just joined.
        settle 4000
    }

    proc cleanup {} {
        variable B
        variable ME
        variable PEER
        catch {tacky notify set -acc $ME -chat $PEER -muted 0 -quiet 0}
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    proc onB {key} {
        variable B
        variable PEER
        dict get [$B notify get -chat $PEER] $key
    }

    # Whether B told an alert for $body, and with which -quiet ("" none yet).
    proc toldQuiet {body} {
        variable BNotify
        foreach n $BNotify {
            if {[lindex $n 0] eq $body} { return [lindex $n 1] }
        }
        return ""
    }

    proc body {what} { return "$what [clock microseconds]" }

    set common {
        -constraints withServer
        -setup { ::test::mute_sync_int::setup }
        -cleanup { ::test::mute_sync_int::cleanup }
    }

    test mute-sync-int-a-quiet-chat-is-quiet-on-the-other-device \
        {a chat made quiet on device A is quiet on device B (notify get, <Settings>), and B alerts for the contact's next message with -quiet 1} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable BSettings
            tacky notify set -acc $ME -chat $PEER -muted 0 -quiet 1
            waitUntil {[onB quiet] == 1}
            waitUntil {[lindex $BSettings end] eq {0 1}}
            set text [body quiet]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[toldQuiet $text] ne ""}
            list [onB muted] [toldQuiet $text]
        } -result {0 1}

    test mute-sync-int-a-mute-ends-quiet-and-all-is-loud-again \
        {a mute on device A ends the quiet on device B; the chat back on every message on A is unmuted, not quiet and alerts loud on B} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            tacky notify set -acc $ME -chat $PEER -muted 0 -quiet 1
            waitUntil {[onB quiet] == 1}
            tacky chats mute -acc $ME -jid $PEER
            waitUntil {[onB muted] == 1}
            set muted [list [onB muted] [onB quiet]]
            tacky notify set -acc $ME -chat $PEER -muted 0 -quiet 0
            waitUntil {[onB muted] == 0}
            set text [body loud]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[toldQuiet $text] ne ""}
            list $muted [onB quiet] [toldQuiet $text]
        } -result {{1 0} 0 0}

}
