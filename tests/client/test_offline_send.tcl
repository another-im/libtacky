# What the user writes while the account is off by their own word (`account
# disconnect`, `disable`: tacky_client disable), not by a cut link: it leaves
# at the next connect all the same, once. Until 1.5.0 the client dropped the
# stanza (client.tcl write, -enabled 0) while the message module took the
# session to hold it: the row stayed pending until the process ended, and a
# correction, a retraction or a reaction, shown here as made, never went.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::off {
    variable ROOM room@muc.example.com
}

set off_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

proc ::off::up {} {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn set_sm 1
    c.conn fire_ready 0
    # Plain chats: OMEMO's own case is below.
    c omemo set_enabled -jid bob@example.com -value 0
    update
}
# `account disconnect`, and the same `account connect` later.
proc ::off::away {} {
    c disable "account disconnected"
    update
    # The push targets' answer, where one is waited for.
    c DisableClose [set [c info vars Disabling]] "account disconnected"
    # As the real conn says it at its close.
    c.conn fire_state disconnected
    update
    c.conn clear
}
proc ::off::back {} {
    c configure -enabled 1
    c connect
    up
}
# What reached the session for ADDRESS, as {body or the payload's tag}.
proc ::off::sent {to} {
    set out {}
    foreach s [c.conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $to} continue
        set what [xsearch $s body -get body]
        foreach k {replace retract reactions encrypted} { if {[llength [xsearch $s $k]]} { append what " <$k>" } }
        lappend out $what
    }
    return $out
}
proc ::off::ids {to} {
    lmap s [c.conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $to} continue
        xsearch $s -get @id
    }
}
proc ::off::state {chat} { lmap r [c message messagestore rows $chat] { list [dict get $r body] [dict get $r server_status] } }
proc ::off::ack {} { {*}[c.conn cget -onacked] [c.conn get_written]; update }

test offline-send-a-call-started-off-line-rings-nobody-later \
    {a call started after `account disconnect`: its <propose/> and what follows it are not held, so nothing rings at the next connect; a line written then goes all the same} \
    {*}$off_common -body {
        ::off::up
        ::off::away
        catch {c calls start -to bob@example.com -video 0}
        update
        c message send -chat bob@example.com -body "written off line"
        update
        set calls 0
        foreach s [c.conn get_written] {
            foreach child [dict get $s children] {
                if {[dict get $child ns] in {urn:xmpp:jingle-message:0 urn:xmpp:call-invites:0}} { incr calls }
            }
        }
        list $calls [::off::sent bob@example.com]
    } -result {0 {{written off line}}}

test offline-send-a-line-goes-at-the-next-connect \
    {a one-to-one line written after `account disconnect` is held by the session as after a cut link, and sent once its ack comes} \
    {*}$off_common -body {
        ::off::up
        ::off::away
        c message send -chat bob@example.com -body "written off line"
        update
        set held [::off::sent bob@example.com]
        ::off::back
        c message RetryPending
        update
        ::off::ack
        list $held [::off::sent bob@example.com] [::off::state bob@example.com]
    } -result {{{written off line}} {{written off line}} {{{written off line} {}}}}

test offline-send-a-room-line-goes-at-the-next-connect \
    {a line to a room we were in, the same} \
    {*}$off_common -body {
        ::off::up
        c muc KeepFeatures $::off::ROOM {muc_open}
        c bookmarks item -jid $::off::ROOM -autojoin 1 -nick me
        ::off::away
        c message send -chat $::off::ROOM?join -body "to the room"
        update
        list [::off::sent $::off::ROOM] [::off::state $::off::ROOM?join]
    } -result {{{to the room}} {{{to the room} pending}}}

test offline-send-a-correction-a-retraction-a-reaction \
    {a correction, a retraction and a reaction made while the account is off reach the session, each once} \
    {*}$off_common -body {
        ::off::up
        foreach b {one two} { c message send -chat bob@example.com -body $b }
        update
        ::off::ack
        c.conn feed [j message -type chat -from bob@example.com/r -id in1 { j body -body hello }]
        update
        set id {}
        foreach r [c message messagestore rows bob@example.com] { dict set id [dict get $r body] [dict get $r id] }
        ::off::away
        c message edit -chat bob@example.com -id [dict get $id one] -body "one, corrected"
        c message retract -chat bob@example.com -id [dict get $id two]
        c message react -chat bob@example.com -id [dict get $id hello] -emoji "\U1F44D"
        update
        ::off::sent bob@example.com
    } -result {{one, corrected <replace>} {This message was retracted. <retract>} { <reactions>}}

test offline-send-nothing-of-the-teardown-is-held \
    {what the modules write while the account goes off (a <Closing> handler, an answer to failAll), a presence or a request, a chat state, are still not held for the next session} \
    {*}$off_common -body {
        ::off::up
        c bus subscribe off_test <Disconnect> [list apply {{args} {
            c write [j message -to bob@example.com -type chat { j body -body "from the teardown" }]
        }}]
        ::off::away
        c bus unsubscribe off_test
        c write [j presence]
        c write [j message -to bob@example.com -type chat {
            j composing -ns http://jabber.org/protocol/chatstates
            j no-store -ns urn:xmpp:hints
        }]
        update
        list [llength [c.conn get_written]] [::off::sent bob@example.com]
    } -result {0 {}}

# An OMEMO line whose keys are here (juliet and romeo of
# test_omemo_client.tcl's kind): sealed at once, off line too.
namespace eval ::off::sealed {}
set off_omemo [tacky_env -mock conn \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        omemo_client_probe create probe -client c
    } -extra-cleanup {
        probe destroy
        srv destroy
    }]
if {[info commands omemo_client_probe] eq ""} {
    tacky::type omemo_client_probe {
        option -client -default ""
        method written {} { return [$options(-client) conn get_written] }
        method feed {stanza} { $options(-client) conn feed $stanza }
        method clear {} { $options(-client) conn clear }
    }
}
proc ::off::sealed::settle {} {
    for {set i 0} {$i < 20} {incr i} {
        update
        if {![srv answer probe juliet@capulet.lit]} return
    }
}

test offline-send-a-sealed-line-goes-at-the-next-connect \
    {an OMEMO line with warm keys, written while the account is off, is not sealed then: it waits, and leaves sealed, once, at the next connect} \
    {*}$off_omemo -body {
        set P [lindex $::xmpp::client::omemo::PROFILES 0]
        set h [omemo_peer romeo@montague.lit 11]
        srv put romeo@montague.lit [::xmpp::client::omemo::devicesNode $P] current \
            [::xmpp::client::omemo::deviceListToNode $P 11]
        srv put romeo@montague.lit [::xmpp::client::omemo::bundlesNode $P 11] \
            [expr {$P eq "v2" ? 11 : "current"}] \
            [::xmpp::client::omemo::bundleToNode [$h bundle $P]]
        c.conn configure -bound-jid juliet@capulet.lit/balcony
        c.conn set_sm 1
        c.conn fire_ready 0
        ::off::sealed::settle
        c omemo set_enabled -jid romeo@montague.lit -value 1
        c message send -chat romeo@montague.lit -body warm
        ::off::sealed::settle
        set warm [llength [::off::ids romeo@montague.lit]]
        ::off::away
        c message send -chat romeo@montague.lit -body "sealed off line"
        update
        set off [::off::sent romeo@montague.lit]
        c configure -enabled 1
        c connect
        c.conn fire_ready 0
        ::off::sealed::settle
        c message RetryPending
        ::off::sealed::settle
        list $warm $off [llength [::off::ids romeo@montague.lit]] \
            [string match *<encrypted> [lindex [::off::sent romeo@montague.lit] 0]]
    } -result {1 {} 1 1}

cleanupTests
