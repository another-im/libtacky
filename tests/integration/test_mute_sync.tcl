# The account's chat levels (chatsync.tcl, notify.tcl) between two devices
# of one account through a real server, carried since 1.4.0 by the sync
# store's open tier (https://ns.another.im/sync/0, one entry mute/<chat>
# per chat, docs/protocol/sync-0.md section 7.4): a mute on device A
# arrives on device B; two devices muting different chats at once keep
# both; the quiet level (libtacky#57): a chat made quiet on device A is
# quiet on device B, whose alert for the contact's next message says
# -quiet 1; a mute on A ends it on B, and the chat back on every message
# on A is loud on B again. And the move: an old list on
# https://ns.another.im/mute/0, sealed as 1.3.10 sealed it, is taken into
# the store by a device at its first session after the update, which then
# deletes the node once: a 1.3.10 device putting it back is not deleted
# again at that device's next session.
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
    variable OldItem ""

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
        # A and B are new devices in every test, so the store holds buckets
        # of the earlier ones, gone for good, that neither can open. What
        # changes there waits their grace, two minutes, which a test does
        # not: a chat falls into such a bucket by its name's hash.
        variable Grace $::tacky_sync::UNREAD_GRACE_MS
        set ::tacky_sync::UNREAD_GRACE_MS 10000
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
        variable Grace
        set ::tacky_sync::UNREAD_GRACE_MS $Grace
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

    # A chat JID of no one's, for a mute that touches no other case.
    proc chat {what} { return "$what-[clock microseconds]@example.local" }

    proc mutedOn {c jid} { dict get [$c notify get -chat $jid] muted }

    proc onA {jid} {
        variable ME
        mutedOn [tacky client $ME] $jid
    }

    # The old node's item as the server holds it ("" for none), read by A.
    proc oldItem {} {
        variable ME
        variable OldItem
        set OldItem pending
        [tacky client $ME] iq request -type get -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node https://ns.another.im/mute/0
        }] -command [list apply {{st} {
            set ::test::mute_sync_int::OldItem [lindex [xsearch $st pubsub items item] 0]
        }}]
        waitUntil {$::test::mute_sync_int::OldItem ne "pending"}
        return $OldItem
    }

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

    test mute-sync-int-a-mute-arrives-on-the-other-device \
        {a mute on device A arrives on device B through the store's entry, and the old node is not written} \
        {*}$common \
        -body {
            variable ME
            variable B
            set chat [chat arrives]
            set before [oldItem]
            tacky chats mute -acc $ME -jid $chat
            waitUntil {[mutedOn $B $chat] == 1}
            set e [[$B sync tier open] own_get mute/$chat]
            list [dict get $e value] [expr {[oldItem] eq $before}]
        } -result {{{"muted":true,"mentions":true,"until":"never","unset":"before"}} 1}

    test mute-sync-int-a-level-taken-away-is-gone-on-the-other-device \
        {a room's level set on device A and taken away there (notify forget) is gone on device B, and a mute of a few seconds of a room with none, which ends on both at once, leaves none on either, told as over once on B (issue #149)} \
        {*}$common \
        -body {
            variable ME
            variable B
            variable Ended {}
            set room [chat forget]?join
            tacky notify set -acc $ME -chat $room -muted 0
            waitUntil {[$B chatsync hasPolicy $room]}
            tacky notify forget -acc $ME -chat $room
            waitUntil {![$B chatsync hasPolicy $room]}
            set out [dict get [$B notify get -chat $room] source]
            $B bus subscribe [namespace current]::ended notify:<Settings> [list apply {{ns room args} {
                if {[dict get $args -jid] eq $room} { lappend ${ns}::Ended [dict get $args -mentions] }
            }} [namespace current] $room]
            tacky chats mute -acc $ME -jid $room -until 8
            waitUntil {[$B chatsync hasPolicy $room]}
            waitUntil {![$B chatsync hasPolicy $room]}
            settle 3000
            $B bus unsubscribe [namespace current]::ended
            lappend out [dict get [$B notify get -chat $room] source] \
                [dict get [tacky notify get -acc $ME -chat $room] source] $Ended
        } -result {default default default {0 1}}

    test mute-sync-int-two-devices-muting-different-chats-keep-both \
        {device A and device B muting a chat each at the same moment both keep both mutes: one's change never takes the other's back} \
        {*}$common \
        -body {
            variable ME
            variable B
            set x [chat x]
            set y [chat y]
            tacky chats mute -acc $ME -jid $x
            $B notify set -chat $y -muted 1 -until never
            waitUntil {[mutedOn $B $x] == 1 && [onA $y] == 1}
            settle 3000
            list [onA $x] [onA $y] [mutedOn $B $x] [mutedOn $B $y]
        } -result {1 1 1 1}

    test mute-sync-int-the-old-list-moves-in-once \
        {an old mute list sealed on https://ns.another.im/mute/0 as 1.3.10 did, by device A, is read by device B at its first session after the update (as a 1.3.10 device that held a list), put into the store at the list's stamp, reaches device A from there; B then retracts it (never writing the node), and when A puts it back as a 1.3 device would, B's next session retracts it again, unread} \
        {*}$common \
        -body {
            variable ME
            variable B
            set a [tacky client $ME]
            set bdev [$B omemo device_id]
            waitUntil {$bdev in [lmap r [$a pte_seal SealRecipients] { lindex $r 0 }]}
            # Both are new devices, and each retracts the old node once in its
            # first session, when its own store is up: after the grace of the
            # earlier cases' buckets, so at any moment of this one. Such a
            # retract took the list put here before B had read it, or the one
            # put back below. Both are over before anything is put.
            foreach c [list $a $B] {
                waitUntil {[$c setting get -key sync_old_deleted:mute] eq "1"}
            }
            set old [chat old]
            set ts [expr {[clock microseconds] + 1000000}]
            set xml [::tacky::core::xml::write [j chats -ns https://ns.another.im/mute/0 {
                j chat -jid $old -muted 1 -mentions 1 -until never
            }]]
            set sealed [$a pte_seal seal https://ns.another.im/mute/0 current $ts $xml]
            set ::test::mute_sync_int::Published pending
            $a pubsub publishPrivate https://ns.another.im/mute/0 [j item -id current { j #as-is $sealed }] \
                [::xmpp::client::pte_seal::privateOptions 1] \
                [list apply {{st} { set ::test::mute_sync_int::Published [xsearch $st -get @type] }}]
            waitUntil {$::test::mute_sync_int::Published ne "pending"}
            set item [oldItem]
            # B as a 1.3.10 device that held a list, at its first session
            # after the update.
            $B disconnect
            settle 500
            $B setting set -key sync_moved:mute -value ""
            $B setting set -key sync_old_deleted:mute -value ""
            $B setting set -key chatsync_mutes_ts -value 1
            $B connect
            waitUntil {[$B sync moved mute]}
            set e [[$B sync tier open] own_get mute/$old]
            waitUntil {[onA $old] == 1}
            waitUntil {[$B setting get -key sync_old_deleted:mute] eq "1"}
            set gone [oldItem]
            # A puts the node back, as a 1.3.10 device does at its next session.
            set ::test::mute_sync_int::Published pending
            $a pubsub publishPrivate https://ns.another.im/mute/0 [j item -id current { j #as-is $sealed }] \
                [::xmpp::client::pte_seal::privateOptions 1] \
                [list apply {{st} { set ::test::mute_sync_int::Published [xsearch $st -get @type] }}]
            waitUntil {$::test::mute_sync_int::Published ne "pending"}
            set back [oldItem]
            $B disconnect
            settle 500
            $B connect
            waitUntil {[$B conn isReady]}
            # B looks for such a node in the list of the account's nodes
            # (sync.tcl OldSweep), and MongooseIM leaves this one out of it: the
            # item stays there, read by no device that has moved.
            set last ""
            if {[::tcltest::testConstraint notMongoose]} {
                waitUntil {[oldItem] eq ""}
                set last [oldItem]
            }
            list $::test::mute_sync_int::Published [mutedOn $B $old] [expr {[dict get $e ts] == $ts}] \
                [onA $old] [expr {$item ne ""}] $gone [expr {$back ne ""}] $last
        } -result {result 1 1 1 1 {} 1 {}}

}
