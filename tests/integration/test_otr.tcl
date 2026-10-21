# OTR v3 secret chats (module otr) between two accounts on a real server:
# juliet asks romeo's device, romeo accepts, the AKE runs through the
# server, text goes both ways under OTR, SMP with a question verifies, and
# the end reaches the other side. What the server keeps is checked too: the
# archive it holds for juliet with romeo has the ordinary messages and
# nothing of the secret chat (the no-store hints at work).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::otr_int {
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable N 0
    variable START ""

    # Run SCRIPT and wait for one event of `module event` matching the
    # -key value pairs given; the event's arguments.
    proc await {module event match script} {
        variable TIMEOUT
        variable N
        set var [namespace current]::_ev[incr N]
        set $var ""
        set tag [tacky listen $module $event [list apply {{var match argsL} {
            foreach {k v} $match {
                if {![dict exists $argsL $k] || [dict get $argsL $k] ne $v} return
            }
            if {[set $var] eq ""} { set $var $argsL }
        }} $var $match]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable START
        # From here on: the archive query asks for this case's messages
        # only, as romeo and juliet's archive holds every earlier suite's
        # too and its first page (oldest first) has none of this one's.
        set START [clock format [expr {[clock seconds] - 2}] \
            -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        server_tacky
        foreach {user pass} {romeo romeopass juliet julietpass} {
            tacky account add -acc $user@$HOST -password $pass -domain $HOST -username $user
            tacky account enable -acc $user@$HOST
        }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO] \
            [list message <CatchupDone> -acc $JULIET]]
        # Contacts by history: one ordinary message each way, so neither is a
        # stranger to the other's secret chat rule.
        foreach {from to} [list $JULIET $ROMEO $ROMEO $JULIET] {
            [tacky client $from] omemo set_enabled -jid $to -value 0
            await message <New> [list -acc $to -jid $from] {
                tacky message send -acc $from -chat $to -body "hello, $to"
            }
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    proc full {acc} { [tacky client $acc] cget -jid }

    # juliet asks romeo's device; romeo accepts; both encrypted.
    proc ake {} {
        variable ROMEO
        variable JULIET
        set rfull [full $ROMEO]
        set jfull [full $JULIET]
        set req [await otr <Request> [list -acc $ROMEO -jid $jfull] {
            tacky otr start -acc $JULIET -jid $rfull
        }]
        await otr <State> [list -acc $JULIET -jid $rfull -state encrypted] {
            await otr <State> [list -acc $ROMEO -jid $jfull -state encrypted] {
                tacky otr accept -acc $ROMEO -jid $jfull
            }
        }
        return $req
    }

    set common {
        -constraints withServer
        -setup { ::test::otr_int::setup }
        -cleanup { ::test::otr_int::cleanup }
    }

    test otr-int-secret-chat-through-the-server \
        {a request, the AKE, text both ways and SMP with a question, between two accounts on a real server} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            set req [ake]
            set fpR [tacky otr fingerprint -acc $ROMEO]
            set seen [dict get [tacky otr state -acc $JULIET -jid $rfull] fingerprint]
            set got [await message <New> [list -acc $ROMEO -jid $jfull] {
                tacky message send -acc $JULIET -chat $rfull -body "wherefore art thou"
            }]
            set back [await message <New> [list -acc $JULIET -jid $rfull] {
                tacky message send -acc $ROMEO -chat $jfull -body "here, in the garden"
            }]
            set asked [await otr <Smp> [list -acc $ROMEO -jid $jfull -phase asked] {
                tacky otr smp_start -acc $JULIET -jid $rfull -secret "the balcony" -question "where?"
            }]
            await otr <Smp> [list -acc $JULIET -jid $rfull -phase succeeded] {
                tacky otr smp_respond -acc $ROMEO -jid $jfull -secret "the balcony"
            }
            set trust [dict get [tacky otr state -acc $JULIET -jid $rfull] trust]
            list [expr {[dict get $req -jid] eq $jfull}] [expr {$seen eq $fpR}] \
                [::test::helpers::msgText [dict get $got -message]] [dict get $got -message encryption] \
                [::test::helpers::msgText [dict get $back -message]] \
                [dict get $asked -question] $trust
        } -result {1 1 {wherefore art thou} otr {here, in the garden} where? smp}

    test otr-int-end-reaches-the-peer \
        {juliet ends; romeo's side is finished by the peer, and a new start encrypts again} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            ake
            set ended [await otr <State> [list -acc $ROMEO -jid $jfull -state finished] {
                tacky otr end -acc $JULIET -jid $rfull
            }]
            set req [await otr <Request> [list -acc $ROMEO -jid $jfull] {
                tacky otr start -acc $JULIET -jid $rfull
            }]
            list [dict get $ended -by] [expr {[dict get $req -jid] eq $jfull}]
        } -result {peer 1}

    test otr-int-the-server-keeps-nothing-of-it \
        {after a secret chat, juliet's archive with romeo holds the ordinary hello and no OTR body} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable START
            set rfull [full $ROMEO]
            ake
            await message <New> [list -acc $ROMEO -jid [full $JULIET]] {
                tacky message send -acc $JULIET -chat $rfull -body "not for the archive"
            }
            # The archive as the server hands it out since this case began,
            # every result stanza seen as it arrives (the client's
            # <Message>, before any module).
            set ::test::otr_int::archived {}
            set ::test::otr_int::done ""
            set client [tacky client $JULIET]
            $client bus subscribe otrspy <Message> [list apply {{args} {
                set stanza [lindex $args end]
                foreach m [xsearch $stanza result -ns urn:xmpp:mam:2 forwarded -ns urn:xmpp:forward:0 message] {
                    lappend ::test::otr_int::archived [xsearch $m body -get body]
                }
            }}]
            $client iq request -type set -payload [j query -ns urn:xmpp:mam:2 -queryid otrcheck {
                j x -ns jabber:x:data -type submit {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                    j field -var with { j value -body $ROMEO }
                    j field -var start { j value -body $START }
                }
                j set -ns http://jabber.org/protocol/rsm { j max -body 100 }
            }] -command [list apply {{args} { set ::test::otr_int::done 1 }}]
            wait_var ::test::otr_int::done 10000
            $client bus unsubscribe otrspy
            list [expr {"hello, $ROMEO" in $::test::otr_int::archived}] \
                [llength [lsearch -all -glob $::test::otr_int::archived {?OTR*}]]
        } -result {1 0}
}
