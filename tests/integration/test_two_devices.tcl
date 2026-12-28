# Two devices of one account over a real server's XEP-0280 carbons, for
# plain 1:1 messages: what one device sends is the other's as its own
# (outgoing, not unread), what the contact sends lands on both, a message
# marked private (XEP-0280 §6 with XEP-0334 no-copy) stays on the device
# that sent it, and the contact sees both devices as resources of the one
# account. The suites that run two devices (MDS, ephemeral, OTR) lean on
# carbons as a means; here they are the subject.
#
# Accounts no other suite uses (twodev, twice; twopeer, its contact;
# tests/servers/_lib.sh). Device A is the `tacky` account, device B a
# second libtacky client of twodev beside it with a store of its own, as
# test_mds.tcl makes it. Each test writes bodies of its own.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::two_devices_int {

    variable HOST example.local
    variable TIMEOUT 20000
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

    # Another session of twodev outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username twodev \
            -password twodevpass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable HOST
        variable ME
        variable PEER
        variable B
        variable TIMEOUT
        server_tacky
        tacky account add -acc $ME -password twodevpass -domain $HOST -username twodev
        tacky account add -acc $PEER -password twopeerpass -domain $HOST -username twopeer
        tacky account enable -acc $ME
        tacky account enable -acc $PEER
        wait_events [list \
            [list message <CatchupDone> -acc $ME -jid ""] \
            [list message <CatchupDone> -acc $PEER -jid ""]] $TIMEOUT
        if {[tacky roster subscription -acc $ME -jid $PEER] ne "both"} {
            server_befriend $ME $PEER
            waitUntil {[tacky roster subscription -acc $ME -jid $PEER] eq "both"
                       && [tacky roster subscription -acc $PEER -jid $ME] eq "both"}
        }
        set B [twin devb devb-[clock microseconds]]
        # Plain messages, as the header says: a chat is OMEMO's by default,
        # and a message sent before the others know B's fresh device is one B
        # cannot read, never the row a test waits for.
        foreach {c chat} [list [tacky client $ME] $PEER [tacky client $PEER] $ME $B $PEER] {
            $c omemo set_enabled -jid $chat -value 0
        }
        # B's own catch-up walk, so what comes next is live.
        settle 1500
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        server_tacky_destroy
    }

    # The row of client $c in $chat whose text is $body, or "".
    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    proc body {what} { return "$what [clock microseconds]" }

    set common {
        -constraints withServer
        -setup { ::test::two_devices_int::setup }
        -cleanup { ::test::two_devices_int::cleanup }
    }

    test two-devices-int-a-sent-message-is-ours-on-the-other-device \
        {what device A sends reaches device B as a carbon, filed in the contact's chat as outgoing and not unread} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set text [body sent]
            [tacky client $ME] message send -chat $PEER -body $text
            waitUntil {[row $B $PEER $text] ne ""}
            waitUntil {[row [tacky client $PEER] $ME $text] ne ""}
            set r [row $B $PEER $text]
            list [dict get $r is_outgoing] [$B message messagestore unreadCount $PEER]
        } -result {1 0}

    test two-devices-int-a-received-message-lands-on-both \
        {what the contact sends to the account lands on both devices as incoming} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set text [body received]
            [tacky client $PEER] message send -chat $ME -body $text
            waitUntil {[row [tacky client $ME] $PEER $text] ne "" && [row $B $PEER $text] ne ""}
            list [dict get [row [tacky client $ME] $PEER $text] is_outgoing] \
                [dict get [row $B $PEER $text] is_outgoing]
        } -result {0 0}

    # Not on Openfire (`notOpenfire`): 5.1.2 carbon-copies a <private/>
    # message to the other resource all the same (XEP-0280 §6 says it MUST
    # NOT), with the <private/> taken out of the copy.
    test two-devices-int-a-private-message-stays-on-its-device \
        {a message marked private and no-copy goes to the contact but is not carbon-copied to the other device} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            variable ME
            variable PEER
            variable B
            set secret [body private]
            set fence [body fence]
            [tacky client $ME] conn writeImmediate [j message -type chat -to $PEER -id p[clock microseconds] {
                j body -body $secret
                j private -ns urn:xmpp:carbons:2
                j no-copy -ns urn:xmpp:hints
            }]
            # A plain message behind it, on the same stream: once B has the
            # fence, a carbon of the private one would have come before it.
            [tacky client $ME] message send -chat $PEER -body $fence
            waitUntil {[row $B $PEER $fence] ne ""}
            waitUntil {[row [tacky client $PEER] $ME $secret] ne ""}
            list [expr {[row $B $PEER $secret] eq ""}] \
                [expr {[row [tacky client $PEER] $ME $secret] ne ""}]
        } -result {1 1}

    test two-devices-int-the-contact-sees-both-devices \
        {the contact's presence holds both of the account's resources, A's and B's} \
        {*}$common \
        -body {
            variable ME
            variable PEER
            variable B
            set a [jid resource [[tacky client $ME] cget -jid]]
            set b [jid resource [$B cget -jid]]
            waitUntil {[dict exists [[tacky client $PEER] presence resources -jid $ME] $a]
                       && [dict exists [[tacky client $PEER] presence resources -jid $ME] $b]}
            set res [dict keys [[tacky client $PEER] presence resources -jid $ME]]
            list [expr {$a in $res}] [expr {$b in $res}]
        } -result {1 1}

    # The rows of $chat on $c among $texts: {text untrusted_reason ours}.
    proc marked {c chat texts} {
        set out {}
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] ni $texts} continue
            lappend out [list [lsearch $texts [::test::helpers::msgText $m]] \
                [dict getdef $m untrusted_sender 0][dict getdef $m untrusted_reason -] [dict get $m is_outgoing]]
        }
        return $out
    }

    # The account's first device and the contact are offline when a second
    # device (the phone) signs in, writes and signs out for good, off the
    # account's device lists. Both read what it wrote, marked, and keep no
    # such device; what the phone says of its own message then does not act.
    foreach mode {legacy modern} {
        test two-devices-int-a-device-signed-out-since-is-read-and-marked-$mode \
            "what a device wrote before it left the account's OMEMO device lists is read, and marked, on the account's other device and by the contact, both offline meanwhile (omemo mode $mode)" \
            {*}$common \
            -body {
                variable ME
                variable PEER
                foreach {c chat} [list [tacky client $ME] $PEER [tacky client $PEER] $ME] {
                    $c omemo set_enabled -jid $chat -value 1
                    waitUntil {[$c omemo listed_device_id] != 0}
                }
                # Heard before they go: each other's lists, as in a chat in use.
                [tacky client $ME] omemo encrypt_message $PEER warm
                settle 2000
                set devs [list [[tacky client $ME] omemo device_id] [[tacky client $PEER] omemo device_id]]
                foreach acc [list $ME $PEER] { tacky account disable -acc $acc }
                settle 500
                set phone [twin phone[clock microseconds] phone-[clock microseconds]]
                waitUntil {[$phone omemo listed_device_id] != 0}
                set dev [$phone omemo device_id]
                $phone omemo set_enabled -jid $PEER -value 1
                $phone omemo set_mode -jid $PEER -mode $mode
                set texts [list [body first] [body second] [body corrected]]
                foreach t [lrange $texts 0 1] { $phone message send -chat $PEER -body $t }
                waitUntil {[llength [lmap t [lrange $texts 0 1] {
                    if {[dict getdef [row $phone $PEER $t] server_status pending] in {pending failed}} continue
                    set t
                }]] == 2}
                $phone message edit -chat $PEER -id [row_id_of $phone $PEER [dict get [row $phone $PEER [lindex $texts 1]] timestamp]] -body [lindex $texts 2]
                waitUntil {[row $phone $PEER [lindex $texts 2]] ne ""}
                settle 1500
                $phone omemo retireDevice
                settle 2000
                $phone destroy
                foreach acc [list $ME $PEER] { tacky account enable -acc $acc }
                set out {}
                foreach {acc chat} [list $ME $PEER $PEER $ME] {
                    set c [tacky client $acc]
                    if {[catch {waitUntil {[llength [marked $c $chat $texts]] == 3} 40000} err opts]} {
                        # What stands there instead, for the log.
                        puts stderr "two-devices $acc: phone $dev, list [$c omemo ListOf $ME v2] /\
                            [$c omemo ListOf $ME legacy], rows [lmap r [$c message messagestore rows $chat] {
                                list [string range [dict get $r body] 0 40] [dict getdef $r unreadable {}] [dict getdef $r sender_fp {}]
                            }]"
                        return -options $opts $err
                    }
                    lappend out [marked $c $chat $texts] [expr {$dev in [$c omemo ListOf $ME v2]}] [$c omemo Row $ME $dev]
                }
                # The others' devices are the ones they were.
                lappend out [expr {$devs eq [list [[tacky client $ME] omemo device_id] [[tacky client $PEER] omemo device_id]]}]
            } -result {{{0 1unlisted 1} {1 1unlisted 1} {2 1unlisted 1}} 0 {} {{0 1unlisted 0} {1 1unlisted 0} {2 1unlisted 0}} 0 {} 1}
    }

    # The phone comes back: on the lists again its lines lose the mark, and
    # what it writes next to both, offline again, is read by the session its
    # marked lines made (which each has in its store alone by then).
    foreach mode {legacy modern} {
        test two-devices-int-a-device-back-on-its-list-is-read-on-$mode \
            "a device off its account's OMEMO lists wrote, and is listed again: its lines lose the mark, and the next one, read after a restart, opens (omemo mode $mode)" \
            {*}$common \
            -body {
                variable ME
                variable PEER
                foreach {c chat} [list [tacky client $ME] $PEER [tacky client $PEER] $ME] {
                    $c omemo set_enabled -jid $chat -value 1
                    waitUntil {[$c omemo listed_device_id] != 0}
                }
                # The peer's keys are asked for by the first try.
                waitUntil {![catch {[tacky client $ME] omemo encrypt_message $PEER warm}]}
                settle 2000
                foreach acc [list $ME $PEER] { tacky account disable -acc $acc }
                settle 500
                set phone [twin phone[clock microseconds] phone-[clock microseconds]]
                waitUntil {[$phone omemo listed_device_id] != 0}
                $phone omemo set_enabled -jid $PEER -value 1
                $phone omemo set_mode -jid $PEER -mode $mode
                set texts [list [body away] [body back]]
                foreach t $texts state {1unlisted 0-} {
                    $phone message send -chat $PEER -body $t
                    waitUntil {[dict getdef [row $phone $PEER $t] server_status pending] ni {pending failed}}
                    settle 1500
                    if {$state eq "1unlisted"} { $phone omemo retireDevice; settle 2000 }
                    $phone disconnect
                    foreach acc [list $ME $PEER] { tacky account enable -acc $acc }
                    foreach {acc chat} [list $ME $PEER $PEER $ME] {
                        if {[catch {waitUntil {[lindex [marked [tacky client $acc] $chat $texts] end 1] eq $state
                                && [llength [marked [tacky client $acc] $chat [list $t]]] == 1} 40000} err opts]} {
                            puts stderr "two-devices $acc: rows [lmap r [[tacky client $acc] message messagestore rows $chat] {
                                list [string range [dict get $r body] 0 60] [dict getdef $r unreadable {}] [dict getdef $r sender_fp {}]}]"
                            return -options $opts $err
                        }
                    }
                    if {$state eq "0-"} break
                    $phone connect
                    waitUntil {[$phone conn isReady] && [$phone omemo listed_device_id] != 0}
                    foreach {acc chat} [list $ME $PEER $PEER $ME] {
                        waitUntil {[lindex [marked [tacky client $acc] $chat $texts] end 1] eq "0-"} 40000
                    }
                    settle 1500
                    foreach acc [list $ME $PEER] { tacky account disable -acc $acc }
                    settle 500
                    # As a restart has it: what is not in the store is gone.
                    foreach acc [list $ME $PEER] { [tacky client $acc] omemo OnRolledBack }
                }
                $phone destroy
                list [marked [tacky client $ME] $PEER $texts] [marked [tacky client $PEER] $ME $texts]
            } -result {{{0 0- 1} {1 0- 1}} {{0 0- 0} {1 0- 0}}}
    }

    # What the server answers a disco#items of the account's own (on $node
    # when given): the $attr of each item.
    proc named {c attr {node ""}} {
        set v [namespace current]::_named[incr [namespace current]::Seq]
        $c iq request -type get -to $::test::two_devices_int::ME \
            -payload [j query -ns http://jabber.org/protocol/disco#items {*}[expr {$node eq "" ? {} : [list -node $node]}]] \
            -command [list set $v]
        vwait $v
        xsearch [set $v] query item -gather @$attr
    }

    # Issue #125's check rests on these two answers; a server that names
    # neither (MongooseIM, Openfire: no PEP node is listed) has each bundle
    # fetched once a day instead (CheckOwnBundles).
    test two-devices-int-the-server-names-our-bundles \
        {disco#items on the account names the other device's 0.3 bundle node, and on the OMEMO 2 bundles node its item} \
        {*}$common -constraints {withServer notMongoose notOpenfire} \
        -body {
            variable ME
            variable B
            set a [tacky client $ME]
            waitUntil {[$B omemo listed_device_id] != 0}
            set dev [$B omemo device_id]
            list [expr {[::xmpp::client::omemo::bundlesNode legacy $dev] in [named $a node]}] \
                [expr {$dev in [named $a name [::xmpp::client::omemo::bundlesNode v2]]}]
        } -result {1 1}

    test two-devices-int-a-retired-device-leaves-the-lists \
        {omemo retire on one device (issue #119): the other sees it on neither list and with no bundle, itself still on both} \
        {*}$common \
        -body {
            variable ME
            variable B
            set a [tacky client $ME]
            set v [namespace current]::_retired[incr [namespace current]::Seq]
            waitUntil {[$a omemo listed_device_id] != 0 && [$B omemo listed_device_id] != 0}
            set dev [$B omemo device_id]
            set mine [$a omemo device_id]
            $B omemo retire -command [list set $v] -onerror [list set $v]
            vwait $v
            waitUntil {$dev ni [$a omemo device_list -jid $ME]}
            set o [namespace current]::_own[incr [namespace current]::Seq]
            $a omemo own_devices -command [list set $o] -onerror [list set $o]
            vwait $o
            list [dict get [set $v] ok] \
                [lmap r [set $o] {
                    if {[dict get $r device] == $dev} { string cat still-there
                    } elseif {[dict get $r device] == $mine} { dict get $r lists
                    } else continue
                }]
        } -result {1 {{legacy v2}}}
}
