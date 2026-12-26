# OpenPGP for XMPP (XEP-0373 and XEP-0374, tacky/xmpp/encryption/openpgp/openpgp.tcl) over a
# real server's PEP, carbons and archive: the keys published and read, a
# message each way, the second device given the key by the backup code and
# reading what came to the first, and the key gone from the server once
# OpenPGP is turned off on both.
#
# The accounts of test_two_devices.tcl (twodev, twice; twopeer, its contact;
# tests/servers/_lib.sh), so the two never run at once on one rig. Written
# with 1.5.0-rc1; run by the rigs, not by the client suites.
# protocols: openpgp
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::ox_int {
    variable HOST example.local
    variable ME twodev@example.local
    variable PEER twopeer@example.local
    variable B ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }
    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }
    # The answer of an `ox` request of client $c, an error raised.
    proc ask {c args} {
        set v [namespace current]::_asked[incr [namespace current]::Seq]
        set method [lindex $args 0]
        $c ox $method {*}[lrange $args 1 end] -command [list set $v] \
            -onerror [list apply {{v e} { set $v [list ERROR $e] }} $v]
        vwait $v
        if {[lindex [set $v] 0] eq "ERROR"} { error "ox $method: [lindex [set $v] 1]" }
        return [set $v]
    }
    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }
    proc setup {} {
        variable HOST
        variable ME
        variable PEER
        variable B
        server_tacky
        tacky account add -acc $ME -password twodevpass -domain $HOST -username twodev
        tacky account add -acc $PEER -password twopeerpass -domain $HOST -username twopeer
        tacky account enable -acc $ME
        tacky account enable -acc $PEER
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $PEER -jid ""]] 20000
        if {[tacky roster subscription -acc $ME -jid $PEER] ne "both"} {
            server_befriend $ME $PEER
            waitUntil {[tacky roster subscription -acc $ME -jid $PEER] eq "both"
                       && [tacky roster subscription -acc $PEER -jid $ME] eq "both"}
        }
        set B [tacky_client [namespace current]::devb -username twodev -password twodevpass \
            -host $HOST -resource devb-[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $B connect
        waitUntil {[jid resource [$B cget -jid]] ne "" && [$B conn isReady]}
        foreach c [list [tacky client $ME] [tacky client $PEER] $B] {
            $c setting set -key openpgp_enabled -value 1
        }
        settle 1500
    }
    proc cleanup {} {
        variable B
        variable ME
        variable PEER
        # Off the server, so the next run starts with no key.
        foreach c [list $B [tacky client $ME] [tacky client $PEER]] {
            catch {$c setting set -key openpgp_enabled -value 0}
        }
        settle 1500
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    test ox-int-a-message-each-way-and-a-second-device {
        both accounts make a key and write to each other under OpenPGP, each row signed and trusted; the account's other device, given the key by the backup code, reads the next message from its carbon or the archive and shows what the first wrote as its own
    } -constraints withServer -setup { ::test::ox_int::setup } -cleanup { ::test::ox_int::cleanup } -body {
        variable ME
        variable PEER
        variable B
        set a [tacky client $ME]
        set p [tacky client $PEER]
        ask $a ensure -new 1
        ask $p ensure -new 1
        $a ox set_enabled -jid $PEER -value 1
        $p ox set_enabled -jid $ME -value 1
        set one "to the peer [clock microseconds]"
        $a message send -chat $PEER -body $one
        waitUntil {[row $p $ME $one] ne ""}
        set r [row $p $ME $one]
        set out [list [dict get $r encryption] [dict getdef $r untrusted_sender 0]]
        set code [dict get [ask $a backup] code]
        lappend out [expr {[ask $B restore -code $code] eq [$a ox fingerprint]}]
        set two "to both devices [clock microseconds]"
        $p message send -chat $ME -body $two
        waitUntil {[row $a $PEER $two] ne "" && [row $B $PEER $two] ne ""}
        lappend out [dict get [row $B $PEER $two] encryption]
        set three "from the first device [clock microseconds]"
        $a message send -chat $PEER -body $three
        waitUntil {[row $B $PEER $three] ne ""}
        lappend out [dict get [row $B $PEER $three] is_outgoing] \
            [dict getdef [row $B $PEER $three] untrusted_sender 0]
    } -result {openpgp 0 1 openpgp 1 0}

    test ox-int-a-contact-that-publishes-later {
        a chat set to OpenPGP whose contact has no key: the message fails and says so; once the contact publishes one the server tells us, and the same message tried again goes, though the contact's keys were read a moment ago
    } -constraints withServer -setup { ::test::ox_int::setup } -cleanup { ::test::ox_int::cleanup } -body {
        variable ME
        variable PEER
        set a [tacky client $ME]
        set p [tacky client $PEER]
        ask $a ensure -new 1
        $a ox set_enabled -jid $PEER -value 1
        set one "too early [clock microseconds]"
        $a message send -chat $PEER -body $one
        waitUntil {[dict get [row $a $PEER $one] server_status] eq "failed"}
        set out [list [dict get [row $a $PEER $one] fail_reason] [dict get [$a ox chat_state -jid $PEER] reason]]
        ask $p ensure -new 1
        settle 1000
        $a message retry -chat $PEER -id [dict get [row $a $PEER $one] id]
        waitUntil {[row $p $ME $one] ne ""}
        lappend out [dict get [row $p $ME $one] encryption]
    } -result {encrypt peer_no_key openpgp}

    # Openfire 5.1.2 archives no message without a body, a reaction among
    # them: the new device never hears of it there.
    test ox-int-the-key-after-the-archive {
        a new device of the account reads the chat's archive with OpenPGP off: notices; it is turned on and the key restored: the notices become the messages where they stand, in order, once each, signed, the edit and the reaction applied, and the archive read again adds nothing
    } -constraints withServer -setup {
        ::test::ox_int::setup
        set C ""
    } -cleanup {
        if {$C ne ""} {
            catch {$C setting set -key openpgp_enabled -value 0}
            ::test::ox_int::settle 500
            catch {$C destroy}
        }
        ::test::ox_int::cleanup
    } -body {
        variable HOST
        variable ME
        variable PEER
        set a [tacky client $ME]
        set p [tacky client $PEER]
        ask $a ensure -new 1
        ask $p ensure -new 1
        $a ox set_enabled -jid $PEER -value 1
        $p ox set_enabled -jid $ME -value 1
        set tag [clock microseconds]
        foreach {from to chat words} [list $a $p $PEER one $p $a $ME two $a $p $PEER three] {
            $from message send -chat $chat -body "$words $tag"
            waitUntil {[row $to [expr {$from eq $a ? $ME : $PEER}] "$words $tag"] ne ""}
        }
        $a message edit -chat $PEER -id [dict get [row $a $PEER "one $tag"] id] -body "one edited $tag"
        waitUntil {[row $p $ME "one edited $tag"] ne ""}
        $p message react -chat $ME -id [dict get [row $p $ME "three $tag"] id] -emoji 👍
        waitUntil {[dict size [dict getdef [row $a $PEER "three $tag"] reactions {}]] > 0}
        settle 1000
        set C [tacky_client [namespace current]::devc -username twodev -password twodevpass \
            -host $HOST -resource devc-[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $C connect
        waitUntil {[jid resource [$C cget -jid]] ne "" && [$C conn isReady]}
        set texts [list apply {{c chat tag} {
            lmap m [dict get [$c message messagestore get latest $chat 90] messages] {
                set t [::test::helpers::msgText $m]
                if {![string match "*$tag" $t]} continue
                list [string range $t 0 end-[expr {[string length $tag] + 1}]] [dict getdef $m encryption ""] \
                    [dict getdef $m untrusted_sender 0] [dict size [dict getdef $m reactions {}]]
            }
        }} $C $PEER $tag]
        proc unread {c chat} {
            llength [lsearch -all [lmap m [dict get [$c message messagestore get latest $chat 90] messages] {
                dict getdef $m encryption "" }] unreadable:urn:xmpp:openpgp:0]
        }
        set got ""
        $C message history -chat $PEER -limit 90 -command [list set [namespace current]::hist]
        waitUntil {[unread $C $PEER] >= 3}
        set out [list [{*}$texts]]
        $C setting set -key openpgp_enabled -value 1
        set code [dict get [ask $a backup] code]
        lappend out [expr {[ask $C restore -code $code] eq [$a ox fingerprint]}]
        waitUntil {[llength [{*}$texts]] == 3}
        settle 1500
        lappend out [{*}$texts]
        $C message history -chat $PEER -limit 90 -command [list set [namespace current]::hist]
        settle 1500
        lappend out [llength [{*}$texts]]
    } -result [list {} 1 [list {{one edited} openpgp 0 0} {two openpgp 0 0} \
        [list three openpgp 0 [::tcltest::testConstraint notPlainOpenfire]]] 3]
}
