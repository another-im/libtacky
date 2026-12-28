# What an account's server wakes a phone for, by XEP-0357 as a stock server
# has it (the owner's goal: on every server no worse than another client). The
# rig's external component stands in for the App Server and its push service:
# it answers libtacky's registration, takes each publish and writes down when
# it came and for which node. romeo is the phone, registered with
# `push set_public_target` as on a server that is not ours; he goes away one
# of three ways, juliet does something, and once he is back everything she
# wrote must be there, once.
#
#   held   the link is lost, the server still holds the session (XEP-0198)
#   gone   the link is lost and the held session was ended by the server
#   out    signed out in order
#
# Each case answers {woken N lost L twice T}, N the publishes for the node
# while he was away; and `late` when the first took over SOON ms. What N is on
# a server is that server's word (Want below, with the reason where it is not
# what one would want). PUSH_WAKES_LOG=FILE appends a line a case with the
# milliseconds, for a table.
#
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::push

namespace eval ::test::push_wakes {

    # What a case answers on a server where it is not {woken N lost 0 twice 0}
    # as wanted, by "SERVER CASE": the server's own word.
    # Seen on the stock servers on 2026-12-25 (ejabberd 26.12's mod_push,
    # Prosody 13's mod_cloud_notify, Openfire 5.1.2's pushnotification 1.1.1
    # with its offline store on):
    #   a room's line wakes nobody whose session is over, on any: it is in no
    #     archive of his own. ejabberd's MUC/Sub is the way there.
    #   ejabberd wakes a held session for typing too, and forgets the
    #     registration for good when one publish fails (the client renews it
    #     when it resumes, push.tcl RENEW_MS).
    #   Prosody wakes for typing in either state, and a held session twice for
    #     a call: at once and a second later.
    #   Openfire wakes for no call.
    #   MongooseIM 6.13.0 (its default push plugin) counts a held session as
    #     online: it wakes for one only when the app had said it was in the
    #     background (XEP-0352), or once the server ends it (resume_timeout,
    #     600 s unless set). And it wakes for nothing with no body: no call.
    #     Its push rules, which an admin may set instead, do both (pushRules).
    #     It forgets a registration whose publish came back refused.
    #     And it asks for the account, not the phone: with another device of
    #     his online and active nobody is woken, whether the phone's session
    #     is held or over (mod_event_pusher_push_plugin_defaults:
    #     should_publish({online, _}) is false but for an inactive client;
    #     push-wakes-desk-active-or-not has both).
    variable Known
    array set Known {
        {ejabberd room-gone}      {woken 0 lost 0 twice 0}
        {ejabberd room-out}       {woken 0 lost 0 twice 0}
        {ejabberd typing-held}    {woken 2 lost 0 twice 0}
        {ejabberd service-away}   {woken 0 lost 0 twice 0}
        {ejabberd service-fails}  {woken 1 lost 0 twice 0}
        {prosody room-gone}       {woken 0 lost 0 twice 0}
        {prosody room-out}        {woken 0 lost 0 twice 0}
        {prosody call-held}       {woken 3 lost 0 twice 0}
        {prosody typing-held}     {woken 1 lost 0 twice 0}
        {prosody typing-gone}     {woken 2 lost 0 twice 0}
        {openfire room-out}       {woken 0 lost 0 twice 0}
        {openfire call-held}      {woken 0 lost 0 twice 0}
        {openfire call-out}       {woken 0 lost 0 twice 0}
        {mongoose clear-held}         {woken 0 lost 0 twice 0}
        {mongoose burst-held}         {woken 0 lost 0 twice 0}
        {mongoose room-held}          {woken 0 lost 0 twice 0}
        {mongoose call-held}          {woken 0 lost 0 twice 0}
        {mongoose omemo-legacy-held}  {woken 0 lost 0 twice 0}
        {mongoose omemo-modern-held}  {woken 0 lost 0 twice 0}
        {mongoose read-held}          {woken 0 lost 0 twice 0}
        {mongoose read-gone}          {woken 0 lost 0 twice 0}
        {mongoose room-gone}          {woken 0 lost 0 twice 0}
        {mongoose room-out}           {woken 0 lost 0 twice 0}
        {mongoose call-gone}          {woken 0 lost 0 twice 0}
        {mongoose call-out}           {woken 0 lost 0 twice 0}
        {mongoose service-away}       {woken 0 lost 0 twice 0}
        {mongoose service-fails}      {woken 1 lost 0 twice 0}
    }
    proc ofOurs {} { expr {[info exists ::env(XMPP_OPENFIRE_OURS)] && $::env(XMPP_OPENFIRE_OURS) eq "1"} }
    proc want {case n} {
        variable Known
        set k "[expr {[info exists ::env(TACKY_SERVER)] ? $::env(TACKY_SERVER) : ""}] $case"
        # anotherim-server's own Openfire wakes for a room and for a call.
        # So does its mod_apush, but for a room whose session is over, and it
        # wakes for typing never.
        if {[apush] && $case in {room-gone room-out}} { return {woken 0 lost 0 twice 0} }
        if {[apush] && $case in {service-away service-fails}} { return {woken many lost 0 twice 0} }
        if {[apush]} { set k ours }
        # MongooseIM by rules: a held session is woken at once and a call
        # wakes, by its <propose/> alone. A session that is both, in the
        # background and held, is woken for each: no rule can tell them apart
        # (unack_msg has no client_state).
        if {[::tcltest::testConstraint pushRules]} {
            return [list woken [switch $case {
                room-gone - room-out - read-gone - service-away { string cat 0 }
                call-held - call-gone - call-out - service-fails { string cat 1 }
                clear-background - omemo-modern-background { string cat 2 }
                default { set n }
            }] lost 0 twice 0]
        }
        # Since 2026.12-3 it wakes a phone whose account has nobody in the room
        # for a room the account follows (room-followed-out), not for one it
        # has bookmarked alone.
        if {[ofOurs]} {
            if {$case eq "room-out"} { return {woken 0 lost 0 twice 0} }
            set k ours
        }
        expr {[info exists Known($k)] ? $Known($k) : [list woken $n lost 0 twice 0]}
    }

    # With mod_apush two messages of a chat within its twenty seconds are one
    # wake or two, as the first one's push was held or failed: 1 or more is
    # what `want` asks for as N.
    proc oneAtLeast {out} {
        if {[apush] && [dict get $out woken] >= 1} { dict set out woken many }
        return $out
    }

    set common {
        -constraints {withServer}
        -setup { ::test::push_wakes::setup }
        -cleanup { ::test::push_wakes::cleanup }
    }

    proc needs {how} { list withServer {*}[if {$how eq "gone"} {string cat kickRig}] }
    foreach how {held gone out} {
        test push-wakes-clear-$how "a message in the clear, $how: one wake, the message there" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set b [uniq clear]
            cell clear %H $JULIET [list $b] { say $b }
        }] -result [want clear-$how 1]

        test push-wakes-burst-$how "twenty messages at once, $how: woken, and all twenty there once" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set bs [lmap i {1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20} { uniq "b$i" }]
            # How many wakes twenty messages make is the server's (one to
            # twenty); the App Server holds them together.
            set r [cell burst %H $JULIET $bs { foreach b $bs { say $b } }]
            dict set r woken [expr {[dict get $r woken] >= 1 && [dict get $r woken] <= 20}]
        }] -result [want burst-$how 1]

        test push-wakes-room-$how "a line in a members' room he stood in, $how" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set room [room]
            set b [uniq room]
            cell room %H $room?join [list $b] { tacky message send -acc $JULIET -chat $room?join -body $b }
        }] -result [want room-$how 1]

        test push-wakes-call-$how "a call proposed and taken back three seconds later, $how: woken for the call" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            set sid [uniq sid]
            cell call %H $JULIET {} { jmi propose $sid; settle 3000; jmi retract $sid }
        }] -result [want call-$how 2]
    }
    foreach mode {legacy modern} {
        foreach how {held gone out} {
            test push-wakes-omemo-$mode-$how "an encrypted message (OMEMO, $mode), $how: one wake, the message read" {*}$common -constraints [needs $how] -body [string map [list %H $how %M $mode] {
                omemo %M
                set b [uniq sealed]
                cell omemo-%M %H $JULIET [list $b] { say $b }
            }] -result [want omemo-$mode-$how 1]
        }
    }
    foreach mode {clear omemo-modern} {
        test push-wakes-$mode-background "the app in the background, said to the server (XEP-0352), and its link lost: a message wakes, $mode" {*}$common \
            -constraints {withServer mongooseRig} -body [string map [list %M $mode] {
                if {"%M" ne "clear"} { omemo modern }
                set b [uniq background]
                cell %M background $JULIET [list $b] { say $b }
            }] -result [want $mode-background 1]
    }
    test push-wakes-held-to-its-end "the link lost with the app open, a message, and nobody back before the server ends the held session: woken then, the message there once" {*}$common \
        -constraints {withServer mongooseRig} -body {
            variable Publishes
            set b [uniq expired]
            dict remove [cell expired held $JULIET [list $b] {
                say $b
                waitFor {[llength $Publishes] > 0} 90000
            }] late
        } -result [want held-to-its-end 1]
    # With mod_apush a chat he was in on another device is held back for two
    # minutes: test_push_ours.tcl reads there.
    ::tcltest::testConstraint noApush [expr {![apush]}]
    foreach how {held gone} {
        test push-wakes-typing-$how "juliet types and stops, $how: no wake" {*}$common -constraints [needs $how] -body [string map [list %H $how] {
            cell typing %H $JULIET {} {
                foreach st {composing paused} {
                    [juliet] write [j message -to $ROMEO -type chat { j $st -ns http://jabber.org/protocol/chatstates }]
                }
            }
        }] -result [want typing-$how 0]

        test push-wakes-read-$how "his other device is online, gets the message and reads it, $how: woken, and the message there once" {*}$common -constraints [concat noApush [needs $how]] -body [string map [list %H $how] {
            set d [desk]
            set b [uniq both]
            # A held session is woken for the reading too: by ejabberd for
            # what the other device's stream copies here (four in all), by
            # Prosody twice more; not by Openfire.
            set r [cell read %H $JULIET [list $b] {
                say $b
                waitFor {[set at [lindex [lmap m [dict get [$d message messagestore get latest $JULIET 20] messages] {
                    if {[::test::helpers::msgText $m] ne $b} continue
                    dict get $m timestamp }] 0]] ne ""}
                set id [row_id_of $d $JULIET $at]
                $d message mark_own_read -chat $JULIET -id $id
                $d message mark_displayed -chat $JULIET -id $id
            }]
            dict set r woken [expr {[dict get $r woken] >= 1 && [dict get $r woken] <= 6}]
        }] -result [want read-$how 1]
    }
    # What MongooseIM's word on read-held and read-gone (Known) comes from.
    test push-wakes-desk-active-or-not "the phone's session over, his other device online: a message wakes nobody while that one is active, and wakes the phone once it has said it is not (XEP-0352)" {*}$common \
        -constraints {withServer mongooseRig} -body {
            set d [desk]
            set b1 [uniq active]
            set out [list [cell desk-active gone $JULIET [list $b1] { say $b1 }]]
            $d set_active 0
            settle 1000
            set b2 [uniq inactive]
            lappend out [cell desk-inactive gone $JULIET [list $b1 $b2] { say $b2 }]
        } -result {{woken 0 lost 0 twice 0} {woken 1 lost 0 twice 0}}

    test push-wakes-room-followed-gone "the same room followed over MUC/Sub (ejabberd's), gone: its line wakes" {*}$common \
        -constraints {withServer ejabberdRig} -body {
            set room [room]
            wait_call [romeo] mucsub subscribe -jid $room -nick romeo
            set b [uniq followed]
            cell room-followed gone $room?join [list $b] { tacky message send -acc $JULIET -chat $room?join -body $b }
        } -result [want room-followed-gone 1]

    ::tcltest::testConstraint followRig [expr {[::tcltest::testConstraint ejabberdRig] || [ofOurs] || [apush]}]
    test push-wakes-room-followed-out "the same room followed, out: its line wakes, on ejabberd and on anotherim-server's Prosody and Openfire" {*}$common \
        -constraints {withServer followRig} -body {
            set room [room]
            wait_call [romeo] mucsub subscribe -jid $room -nick romeo
            set b [uniq followed]
            cell room-followed out $room?join [list $b] { tacky message send -acc $JULIET -chat $room?join -body $b }
        } -result [want room-followed-out 1]

    # A link lost with the session held, as a wake is to follow it: on
    # MongooseIM with the app in the background (Known).
    proc lost {} { if {[::tcltest::testConstraint mongooseRig] && ![::tcltest::testConstraint pushRules]} { return background }; return held }
    test push-wakes-new-token "the phone's token changed: the new node is woken, the old one is not" {*}$common -body {
        register_phone phone2 -replaces phone1
        settle 1000
        set b [uniq token]
        cell token [lost] $JULIET [list $b] { say $b } phone2
    } -result [want new-token 1]

    test push-wakes-service-away "the push service away for a message and back for the next: the next wakes, nothing is lost" {*}$common -body {
        variable C
        set b1 [uniq away]
        set b2 [uniq again]
        # (`late` counts from the first message.)
        oneAtLeast [dict remove [cell service-away [lost] $JULIET [list $b1 $b2] {
            tacky::xmpp::component close $C
            settle 1500
            say $b1
            settle 5000
            componentUp
            settle 1000
            say $b2
        }] late]
    } -result [want service-away 1]

    test push-wakes-service-fails "the push service refuses one publish for the moment (internal-server-error): the next message wakes" {*}$common -body {
        variable Answer
        set b1 [uniq failed]
        set b2 [uniq next]
        oneAtLeast [cell service-fails [lost] $JULIET [list $b1 $b2] {
            set Answer internal-server-error
            say $b1
            settle 3000
            set Answer ok
            say $b2
        }]
    } -result [want service-fails 2]

    test push-wakes-registration-renewed "a publish failed and the server may have dropped the registration unsaid: the session, resumed ten minutes and more after its enable, is woken again" {*}$common -body {
        variable Answer
        set b1 [uniq failed]
        cell renewed-before [lost] $JULIET [list $b1] {
            set Answer internal-server-error
            say $b1
            settle 2000
            set Answer ok
        }
        set was $::tacky_push::RENEW_MS
        set ::tacky_push::RENEW_MS 0
        try {
            [romeo] conn suspend
            waitFor {[[romeo] conn state] eq "suspended"}
            back [lost]
            settle 2000
        } finally { set ::tacky_push::RENEW_MS $was }
        set b2 [uniq renewed]
        cell renewed [lost] $JULIET [list $b2] { say $b2 }
    } -result [want registration-renewed 1]

    test push-wakes-component-goes {the stand-in goes} -constraints {withServer} -body {
        variable C
        catch {tacky::xmpp::component destroy $C}
        set C ""
    } -result ""
}

cleanupTests
