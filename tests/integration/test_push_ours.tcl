# What anotherim-server's push module (mod_apush, on its ejabberd and its
# Prosody) wakes a phone for, by the phone's own word of it: the mute lists,
# a room on mentions only, in the clear and encrypted (sealedMentions), a
# read elsewhere that takes the notice back, a room no session of his is in,
# the server started again, the push service away for long. The rig is
# XMPP_APUSH=1 (tests/servers/with_ejabberd.sh, with_prosody.sh); without it
# every case skips (`apushRig`). What stock servers do is test_push_wakes.tcl,
# which runs on this rig too. The module's own rules have their tests beside
# it; here is what our client makes of them.
#
# RIG_RESTARTS=DIR lets a case have the server started again (`restartRig`),
# PUSH_AWAY_S=600 has the push service gone that long (else 20 s).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::push

namespace eval ::test::push_wakes {

    set common {
        -constraints {withServer apushRig}
        -setup { ::test::push_wakes::setup }
        -cleanup { ::test::push_wakes::cleanup }
    }

    # What the phone made of each push since the last `cell` began: the
    # summary's keys KEYS, those it has.
    proc summaries {args} {
        variable Publishes
        lmap p $Publishes {
            set s [lindex $p 2]
            concat {*}[lmap k $args { if {![dict exists $s $k]} continue; list [dict get $s $k] }]
        }
    }

    # ROOM's line of juliet's, naming romeo with NAMES 1.
    proc line {room body {names 0}} {
        variable JULIET
        set opts {}
        if {$names} { set opts [list -mentions [list [dict create begin 0 end 6 uri xmpp:$room/romeo]]] }
        tacky message send -acc $JULIET -chat $room?join -body $body {*}$opts
    }

    proc rowsOf {who room} {
        lmap r [[$who] message messagestore rows $room?join] {
            list [string range [dict get $r body] 0 60] [dict get $r encryption] [dict get $r server_status] \
                [dict get $r fail_reason] [dict get $r unreadable]
        }
    }

    # The room made private and encrypted (OMEMO), the first line read.
    proc sealedRoom {level} {
        variable JULIET
        variable ROMEO
        # Private from the start: a room tells nobody again who is in it when
        # it becomes one that shows addresses.
        set room [room $level {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
        settle 2000
        foreach c [list [juliet] [romeo]] { $c omemo set_enabled -jid $room -value 1 }
        foreach c [list [juliet] [romeo]] {
            set v [namespace current]::_prep[incr [namespace current]::_counter]
            set $v 0
            $c omemo prepare_chat -jid $room -command [list apply {{v args} { set $v 1 }} $v]
            waitFor {[set $v]}
        }
        set b [uniq warm]
        line $room $b
        if {[held $room?join [list $b]] ne {0 0}} {
            error "the room's first encrypted line was not read: romeo [rowsOf romeo $room], juliet [rowsOf juliet $room]"
        }
        return $room
    }

    foreach how {held gone out} {
        test push-ours-muted-$how "a muted chat, $how: no wake, the message there; unmuted, it wakes" {*}$common -body [string map [list %H $how] {
            [romeo] notify set -chat $JULIET -muted 1
            settle 2500
            set b [uniq muted]
            set out [list [cell muted %H $JULIET [list $b] { say $b }]]
            [romeo] notify set -chat $JULIET -muted 0
            settle 2500
            set b [uniq unmuted]
            lappend out [cell unmuted %H $JULIET [list $b] { say $b }] [summaries kind chat]
        }] -result {{woken 0 lost 0 twice 0} {woken 1 lost 0 twice 0} {{message pushjuliet@example.local}}}
    }

    test push-ours-room-on-mentions "a room on mentions only, his session held: a plain line is silent, one that names him wakes and says so" {*}$common -body {
        set room [room mentions]
        set b [uniq plain]
        set out [list [cell mentions-plain held $room?join [list $b] { line $room $b }]]
        set b "romeo: [uniq named]"
        lappend out [cell mentions-named held $room?join [list $b] { line $room $b 1 }] \
            [string map [list $room ROOM] [summaries kind chat mention]]
    } -result {{woken 0 lost 0 twice 0} {woken 1 lost 0 twice 0} {{message ROOM true}}}

    test push-ours-sealed-room-on-mentions "the same in an encrypted room, the phone declared with sealedMentions: a plain line is silent; one that names him, which the server cannot read, wakes it with no words, naming the room" {*}$common -body {
        set room [sealedRoom mentions]
        set b [uniq plain]
        set out [list [cell sealed-plain held $room?join [list $b] { line $room $b }]]
        set b "romeo: [uniq named]"
        lappend out [cell sealed-named held $room?join [list $b] { line $room $b 1 }] \
            [string map [list $room ROOM] [summaries kind chat any fetch]] \
            [dict get [lindex [lmap r [[romeo] message messagestore rows $room?join] { if {[dict get $r body] ne $b} continue; set r }] 0] encryption]
    } -result {{woken 0 lost 0 twice 0} {woken 1 lost 0 twice 0} {{sealed ROOM true true}} omemo}

    foreach {how names} {gone 0 gone 1 out 1} {
        test push-ours-room-no-session-$how-$names "no session of his is in the room (his phone's is over: $how), another device of his stands in it: a line there (naming him: $names) wakes the phone once" {*}$common -body [string map [list %H $how %N $names] {
            set room [room all]
            set d [desk]
            $d muc join -jid $room -nick romeo
            waitFor {[$d muc is_joined -jid $room]}
            settle 2000
            set b "romeo: [uniq line]"
            cell room-desk-%N %H $room?join [list $b] { line $room $b %N }
        }] -result {woken 1 lost 0 twice 0}
    }

    test push-ours-room-followed-gone "a room followed over MUC/Sub (ejabberd), no device in it: a line wakes" {*}$common \
        -constraints {withServer apushRig ejabberdRig} -body {
            set room [room all]
            wait_call [romeo] mucsub subscribe -jid $room -nick romeo
            set b [uniq followed]
            list [cell room-followed gone $room?join [list $b] { line $room $b }] [string map [list $room ROOM] [summaries kind chat]]
        } -result {{woken 1 lost 0 twice 0} {{message ROOM}}}

    foreach how {held gone out} {
        test push-ours-read-elsewhere-$how "a message wakes the phone ($how); his other device reads it: one more push takes the notice of that chat back, and he has it read" {*}$common -body [string map [list %H $how] {
            # Past the two minutes in which the module holds back a push for a
            # chat he was in on another device: the case before was that.
            settle 125000
            set d [desk]
            set b [uniq both]
            set out [cell read-back %H $JULIET [list $b] {
                say $b
                waitFor {[set at [lindex [lmap m [dict get [$d message messagestore get latest $JULIET 20] messages] {
                    if {[::test::helpers::msgText $m] ne $b} continue
                    dict get $m timestamp }] 0]] ne ""}
                settle 2000
                set id [row_id_of $d $JULIET $at]
                $d message mark_own_read -chat $JULIET -id $id
                $d message mark_displayed -chat $JULIET -id $id
            } phone1 6000]
            waitFor {[dict get [[romeo] message messagestore unreadTally $JULIET] unread] == 0} 10000
            list $out [summaries kind chat] [dict get [[romeo] message messagestore unreadTally $JULIET] unread]
        }] -result {{woken 2 lost 0 twice 0} {{message pushjuliet@example.local} {read pushjuliet@example.local}} 0}
    }

    test push-ours-server-restarted "the server is started again while he is away: his registration stands and the next message wakes; nothing of before or after is lost" {*}$common \
        -constraints {withServer apushRig restartRig} -body {
            variable C
            set b1 [uniq before]
            set b2 [uniq after]
            # (`late`: the restart is in between.)
            set out [dict remove [cell restarted held $JULIET [list $b1 $b2] {
                say $b1
                waitFor {[llength $Publishes]} 8000
                set dir [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] $::env(RIG_RESTARTS)]
                if {![file isdirectory $dir]} { set dir /src/$::env(RIG_RESTARTS) }
                close [open $dir/req w]
                if {![waitFor {[file exists $dir/ack]} 180000]} { error "the server was not started again" }
                file delete $dir/ack
                componentUp
                if {![waitFor {[[juliet] conn state] eq "connected" && [[juliet] conn isReady]} 60000]} { error "juliet did not come back" }
                settle 2000
                set n [llength $Publishes]
                say $b2
                waitFor {[llength $Publishes] > $n} 25000
            }] late]
            list $out [llength $Publishes]
        } -result {{woken 2 lost 0 twice 0} 2}

    test push-ours-service-away "the push service is gone for a while (PUSH_AWAY_S), messages come, it is back: the phone is woken for what waits once it is, the next message wakes, nothing is lost" {*}$common -body {
        variable C
        set s [expr {[info exists ::env(PUSH_AWAY_S)] && $::env(PUSH_AWAY_S) ne "" ? $::env(PUSH_AWAY_S) : 20}]
        set b1 [uniq early]
        set b2 [uniq late]
        set b3 [uniq after]
        set out [dict remove [cell away-$s held $JULIET [list $b1 $b2 $b3] {
            tacky::xmpp::component close $C
            settle 2000
            say $b1
            settle [expr {$s * 1000 - 10000}]
            say $b2
            settle 8000
            componentUp
            set woken [waitFor {[llength $Publishes]} 15000]
            settle 25000
            set n [llength $Publishes]
            say $b3
            set again [waitFor {[llength $Publishes] > $n} 25000]
        }] late woken]
        list $out $woken $again
    } -result {{lost 0 twice 0} 1 1}

    test push-ours-component-goes {the stand-in goes} -constraints {withServer apushRig} -body {
        variable C
        catch {tacky::xmpp::component destroy $C}
        set C ""
    } -result ""
}

cleanupTests
