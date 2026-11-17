# XEP-0369 MIX against a real MIX service (mix.tcl): romeo creates a channel
# on mix.example.local, both accounts join it through their own server
# (XEP-0405 MIX-PAM), the roster marks it, a message goes each way with the
# channel's reflection confirming the sender's row, the participants node
# lists both, the channel's archive gives the history, a retraction
# tombstones the row, a nick is changed, and both leave before romeo
# destroys it.
#
# ejabberd 26.09's mod_mix (XEP-0369 0.14.1) and mod_mix_pam (XEP-0405) on
# the ejabberd rig (with_ejabberd.sh). What mod_mix keeps is the messages
# and participants nodes alone: no information node (its items answer
# service-unavailable, and `mix info` answers what the account knows), no
# presence node (a join asking for it is answered without it, and no
# presence is relayed), no XEP-0406 config, allowed or banned nodes and no
# XEP-0407 (an <invite/>, a nick <register/>, both refused); a retraction
# is relayed as any message, and the library's own rule (the author's alone)
# applies it. Its answers carry two quirks the module reads: the
# <client-join/> answer is named urn:xmpp:mix:core:1, and the <mix/> on
# relayed messages urn:xmpp:mix:core:0. The rig runs mod_mix with one fix
# (tests/servers/ejabberd/mod_mix.erl: 26.09 crashes on every <create/>),
# and a join of a channel destroyed meanwhile is never answered (the
# server's PAM leaves the iq without a reply), which no case relies on.
# Prosody 13 has no MIX at all, nor do the MongooseIM and
# Openfire rigs' configurations: every case is notProsody, notMongoose and
# notOpenfire.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mix_int {
    variable HOST "example.local"
    variable SVC "mix.example.local"
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
            {message <CatchupDone> -acc juliet@example.local}
        }
        foreach acc [list $ROMEO $JULIET] { [tacky client $acc] conn console_backlog 400 }
    }

    # MIX_INT_TRACE=1: the accounts' stanzas naming MIX, printed at each
    # case's end.
    proc dump {} {
        if {![info exists ::env(MIX_INT_TRACE)]} return
        variable ROMEO
        variable JULIET
        foreach acc [list $ROMEO $JULIET] {
            foreach l [[tacky client $acc] conn console 1] {
                if {[string match *mix* [dict get $l xml]]} { puts "CONSOLE $acc [dict get $l dir] [dict get $l xml]" }
            }
        }
    }

    proc cleanup {} {
        catch dump
        variable ROMEO
        variable JULIET
        foreach acc [list $ROMEO $JULIET] {
            foreach c [lindex [list [catch {tacky mix list -acc $acc} l] $l] 1] {
                if {[catch {dict get $c jid} jid]} continue
                catch {wait_call tacky mix leave -acc $acc -channel $jid}
            }
        }
        catch {server_tacky_destroy}
    }

    # A channel of romeo's, unique to the case.
    proc newChannel {} {
        variable ROMEO
        variable SVC
        wait_call tacky mix create -acc $ROMEO -service $SVC -channel coven[clock microseconds]
    }

    # The chat's rows as {nick body outgoing has-stanza-id status retracted},
    # sorted.
    proc rows {acc chat} {
        lsort [lmap m [dict get [[tacky client $acc] message messagestore get latest $chat 50] messages] {
            list [jid resource [dict get $m from_jid]] [dict getdef [dict getdef $m content {}] body ""] \
                [dict get $m is_outgoing] [expr {[dict get $m server_id] ne ""}] \
                [dict get $m server_status] [dict getdef $m retracted 0]
        }]
    }

    # Wait until $script (run in the caller's frame) answers $want.
    proc until {want script {timeout 10000}} {
        set end [expr {[clock milliseconds] + $timeout}]
        while 1 {
            set got [uplevel 1 $script]
            if {$got eq $want || [clock milliseconds] > $end} { return $got }
            after 100 [list set ::test::mix_int::tick 1]
            vwait ::test::mix_int::tick
        }
    }

    set common {
        -constraints {withServer notProsody notMongoose notOpenfire}
        -setup { ::test::mix_int::setup }
        -cleanup { ::test::mix_int::cleanup }
    }

    test mix-int-create-join-and-the-roster \
        {romeo creates a channel and joins it through his server: mix list has it with his participant id, the roster marks it (roster get leaves it out), the chat list has its chat of kind mix; another sign-in still knows it from the roster's marks} \
        {*}$common -body {
            variable ROMEO
            set ch [newChannel]
            set joined [wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo -presence 1]
            set mine [lindex [lmap c [tacky mix list -acc $ROMEO] {
                if {[dict get $c jid] ne $ch} continue; set c }] 0]
            set kind ""
            foreach e [tacky chatlist get -acc $ROMEO] {
                if {[dict get $e jid] eq "$ch?join"} { set kind [dict get $e kind] }
            }
            set inRoster [expr {$ch in [lmap i [tacky roster get -acc $ROMEO] { dict get $i jid }]}]
            # The roster's own word: a fresh get with <annotate/> marks it.
            wait_call tacky roster request -acc $ROMEO
            set again [expr {$ch in [lmap c [tacky mix list -acc $ROMEO] { dict get $c jid }]}]
            list [string match coven*@mix.example.local $ch] \
                [expr {[dict get $joined participant_id] ne ""}] \
                [expr {[dict get $mine participant_id] eq [dict get $joined participant_id]}] \
                [dict get $joined nick] [dict get $joined nodes] $kind $inRoster $again
        } -result {1 1 1 romeo {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants} mix 0 1}

    test mix-int-a-message-each-way \
        {romeo's message reaches juliet as a row of the channel's chat from channel/romeo, his own row confirmed by the channel's reflection (one row, the channel's id); juliet's answer reaches romeo} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set ch [newChannel]
            wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo
            wait_call tacky mix join -acc $JULIET -channel $ch -nick juliet
            set seen [expect_events [list [list message <New> -acc $JULIET -jid $ch?join]]]
            tacky message send -acc $ROMEO -chat $ch?join -body {Wherefore art thou}
            wait_expected $seen
            set mine [until {{romeo {Wherefore art thou} 1 1 {} 0}} {
                rows $::test::mix_int::ROMEO $ch?join
            }]
            tacky message send -acc $JULIET -chat $ch?join -body {Here I am}
            set back [until 2 { llength [rows $::test::mix_int::ROMEO $ch?join] }]
            set hers [until {{juliet {Here I am} 1 1 {} 0} {romeo {Wherefore art thou} 0 1 {} 0}} {
                rows $::test::mix_int::JULIET $ch?join
            }]
            list $mine $hers $back [lmap r [rows $ROMEO $ch?join] { lrange $r 0 2 }]
        } -result {{{romeo {Wherefore art thou} 1 1 {} 0}} {{juliet {Here I am} 1 1 {} 0} {romeo {Wherefore art thou} 0 1 {} 0}} 2 {{juliet {Here I am} 0} {romeo {Wherefore art thou} 1}}}

    test mix-int-participants-history-and-nick \
        {the participants node lists both by nick and JID; juliet reads romeo's message from the channel's archive (mix messages); romeo's set_nick is the channel's answer; mix info answers what the account knows where mod_mix keeps no information node} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set ch [newChannel]
            wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo
            tacky message send -acc $ROMEO -chat $ch?join -body {Before she came}
            until 1 { llength [rows $::test::mix_int::ROMEO $ch?join] }
            after 300
            wait_call tacky mix join -acc $JULIET -channel $ch -nick juliet
            set ps [lsort [lmap p [wait_call tacky mix participants -acc $JULIET -channel $ch] {
                list [dict get $p nick] [dict getdef $p jid ""] }]]
            set hist [lmap m [wait_call tacky mix messages -acc $JULIET -channel $ch -max 10] {
                list [jid resource [dict get $m from_jid]] [dict get $m content body] [dict get $m is_outgoing] }]
            set nick [wait_call tacky mix set_nick -acc $ROMEO -channel $ch -nick montague]
            set info [wait_call tacky mix info -acc $ROMEO -channel $ch]
            list $ps $hist $nick [dict get $info nick] [dict get $info name]
        } -result [list {{juliet juliet@example.local} {romeo romeo@example.local}} \
            {{romeo {Before she came} 0}} montague montague {}]

    test mix-int-a-retraction-by-its-author \
        {romeo retracts his message: juliet's row of it becomes a retracted one and stays} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set ch [newChannel]
            wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo
            wait_call tacky mix join -acc $JULIET -channel $ch -nick juliet
            set seen [expect_events [list [list message <New> -acc $JULIET -jid $ch?join]]]
            tacky message send -acc $ROMEO -chat $ch?join -body {Too hasty}
            wait_expected $seen
            set sid [until 1 { expr {[dict get [lindex [dict get [[tacky client $::test::mix_int::JULIET] message messagestore get latest $ch?join 5] messages] 0] server_id] ne ""} }]
            set sid [dict get [lindex [dict get [[tacky client $JULIET] message messagestore get latest $ch?join 5] messages] 0] server_id]
            wait_call tacky mix retract -acc $ROMEO -channel $ch -id $sid
            set r [until 1 { lindex [rows $::test::mix_int::JULIET $ch?join] 0 5 }]
            list $r [llength [rows $JULIET $ch?join]]
        } -result {1 1}

    test mix-int-what-mod-mix-does-not-keep \
        {mod_mix keeps no presence node (a join asking for it is answered without it), no XEP-0406 config or banned node and no XEP-0407 invite: each is refused in the service's words} \
        {*}$common -body {
            variable ROMEO
            set ch [newChannel]
            set j [wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo -presence 1]
            set out [list [expr {"urn:xmpp:mix:nodes:presence" in [dict get $j nodes]}]]
            foreach call [list [list config -channel $ch] [list access -channel $ch -list banned] \
                    [list invite -channel $ch -invitee juliet@example.local]] {
                lappend out [expr {[wait_call_error tacky mix {*}[lindex $call 0] -acc $ROMEO {*}[lrange $call 1 end]] ne ""}]
            }
            set out
        } -result {0 1 1 1}

    test mix-int-leave-and-destroy \
        {juliet leaves (the channel goes from her list and roster, its chat's rows stay), romeo leaves and destroys the channel} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set ch [newChannel]
            wait_call tacky mix join -acc $ROMEO -channel $ch -nick romeo
            wait_call tacky mix join -acc $JULIET -channel $ch -nick juliet
            set seen [expect_events [list [list message <New> -acc $JULIET -jid $ch?join]]]
            tacky message send -acc $ROMEO -chat $ch?join -body {Parting}
            wait_expected $seen
            wait_call tacky mix leave -acc $JULIET -channel $ch
            set hers [lmap c [tacky mix list -acc $JULIET] { dict get $c jid }]
            wait_call tacky mix leave -acc $ROMEO -channel $ch
            set d [wait_call tacky mix destroy -acc $ROMEO -channel $ch]
            list [expr {$ch in $hers}] [llength [rows $JULIET $ch?join]] $d
        } -result {0 1 {}}
}
