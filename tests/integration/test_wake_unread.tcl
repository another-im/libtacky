# A second device of the account wakes after a chat was held on the first
# (the owner's report, 2026-12-08: the phone, idle for hours, showed one
# notice of "62 messages" for a 1:1 chat answered all along on the laptop).
# romeo's device B is the `tacky` account, with its store (the phone);
# device A is a second libtacky client of romeo beside it (the laptop,
# its window on the chat). juliet writes; A reads each message as the
# desktop does with the chat on screen (mark_own_read and mark_displayed,
# which publishes the XEP-0490 item) and replies. B is away for all of it:
# its account off (a fresh stream after), or connected but inactive
# (XEP-0352). When B is back and its catch-up is done, the chat is read on
# B up to A's read point and B alerts for none of it: ejabberd answers B's
# archive walk before the fetch of the node made beside it, and until
# 2026-12-08 the walk's end alerted ten times with -unread 20 before the
# node's answer read the chat (notify.tcl now waits for that answer).
# With mark_own_read alone on A, A's replies publish the message above
# them (message.tcl ReadBySend, which until 2026-12-08 published nothing
# once mark_own_read had moved the read point), so B ends read the same.
# A brand-new B (its store empty) takes the node's item as well.
#
# B's grace period (notify_grace_ms) is off: hours later none is running.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::wake_unread {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable A ""
    variable C ""
    variable Seq 0
    variable Alerts {}
    variable N 20

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat 400] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    proc twin {name resource} {
        variable HOST
        tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]
    }

    proc ready {c} {
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
    }

    # Every <Notify> of client $c for juliet: {unread body}.
    proc hear {c} {
        $c bus subscribe ::test::wake_unread::hear notify:<Notify> [list apply {{args} {
            if {[dict get $args -jid] ne $::test::wake_unread::JULIET} return
            lappend ::test::wake_unread::Alerts \
                [list [dict get $args -unread] [dict get $args -body]]
        }}]
    }

    proc prepare {c peer} {
        variable TIMEOUT
        set done [namespace current]::_prep[incr [namespace current]::Seq]
        set $done 0
        $c omemo prepare_chat -jid $peer -command [list apply {{v args} { set $v 1 }} $done]
        wait_var $done $TIMEOUT
    }

    proc setup {omemo} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable A
        variable TIMEOUT
        variable Alerts {}
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        set B [tacky client $ROMEO]
        $B setting set -key notify_grace_ms -value 0
        set A [twin desk desk]
        ready $A
        if {$omemo} {
            settle 1500
            prepare $A $JULIET
            prepare [tacky client $JULIET] $ROMEO
            prepare $B $JULIET
        } else {
            foreach c [list [tacky client $JULIET] $A $B] peer [list $ROMEO $JULIET $JULIET] {
                $c omemo set_enabled -jid $peer -value 0
            }
        }
        hear $B
        settle 1500
    }

    proc cleanup {} {
        variable A
        variable C
        catch {[tacky client $::test::wake_unread::ROMEO] bus unsubscribe ::test::wake_unread::hear}
        foreach c [list $A $C] {
            if {$c ne ""} { catch {$c destroy} }
        }
        set A ""
        set C ""
        server_tacky_destroy
    }

    # juliet writes $body; answers A's row of it once it has a stanza-id.
    proc say {body} {
        variable ROMEO
        variable JULIET
        variable A
        [tacky client $JULIET] message send -chat $ROMEO -body $body
        waitUntil {[set r [row $A $JULIET $body]] ne "" && [dict get $r server_id] ne ""}
        return $r
    }

    # The desktop with the chat on screen: read up to the newest row.
    # $displayed: 1 mark_own_read and mark_displayed, 0 mark_own_read
    # alone, view the desktop's own path (chats show once, chats view on
    # every arrival: chats.tcl Read, the same two calls).
    proc readOnA {r displayed} {
        variable A
        variable JULIET
        set id [row_id_of $A $JULIET [dict get $r timestamp]]
        if {$displayed eq "view"} {
            $A chats show -jid $JULIET
            $A chats view -jid $JULIET -id $id
            return
        }
        $A message mark_own_read -chat $JULIET -id $id
        if {$displayed} { $A message mark_displayed -chat $JULIET -id $id }
    }

    # The conversation: juliet's $N messages, each read on A (displayed
    # or not) and answered from A; the last word is A's.
    proc converse {tag displayed} {
        variable A
        variable JULIET
        variable N
        for {set i 1} {$i <= $N} {incr i} {
            set r [say "j$i $tag"]
            readOnA $r $displayed
            $A message send -chat $JULIET -body "a$i $tag"
            waitUntil {[row [tacky client $JULIET] $::test::wake_unread::ROMEO "a$i $tag"] ne ""}
        }
    }

    # The stanza-id the account's XEP-0490 node has for juliet, read by $c.
    proc nodeItem {c} {
        variable JULIET
        variable TIMEOUT
        set v [namespace current]::_item[incr [namespace current]::Seq]
        set $v ""
        $c iq request -type get -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:mds:displayed:0
        }] -command [list apply {{v s} { set $v $s }} $v]
        wait_var $v $TIMEOUT
        foreach it [xsearch [set $v] pubsub items item] {
            if {[xsearch $it -get @id] ne $JULIET} continue
            return [xsearch $it displayed stanza-id -ns urn:xmpp:sid:0 -get @id]
        }
        return ""
    }

    # B's state for juliet once it holds the conversation's end:
    # {unread-on-B alerts-heard largest-unread-alerted read-point-at
    # node-names-jN unread-after-one-more}. The point stands at A's last line
    # aN, as A's own does (since 1.5-rc7 a line of ours from another device
    # reads what is above it; before, at jN, the message the node's item
    # names); the item names juliet's last, never a line of ours; and what
    # she writes next is unread.
    proc verdict {c tag} {
        variable JULIET
        variable N
        variable Alerts
        waitUntil {[row $c $JULIET "a$N $tag"] ne "" && [row $c $JULIET "j$N $tag"] ne ""}
        # notify_delay_ms (500) and the read items' resolution.
        settle 3000
        set jN [row $c $JULIET "j$N $tag"]
        set own [$c message own_read -chat $JULIET]
        set max 0
        foreach a $Alerts { if {[lindex $a 0] > $max} { set max [lindex $a 0] } }
        set out [list [dict get $own unread] [llength $Alerts] $max]
        set at none
        foreach w [list j$N a$N] {
            if {[dict get [row $c $JULIET "$w $tag"] timestamp] == [dict get $own timestamp]} { set at $w }
        }
        lappend out $at [expr {[dict get $jN server_id] ne "" && [nodeItem $c] eq [dict get $jN server_id]}]
        say "next $tag"
        waitUntil {[row $c $JULIET "next $tag"] ne ""}
        settle 300
        lappend out [dict get [$c message own_read -chat $JULIET] unread]
    }

    # A warm-up message B saw and A read, so B's chat has a read point
    # from before it went away.
    proc warmUp {tag} {
        variable ROMEO
        variable JULIET
        set B [tacky client $ROMEO]
        set r [say "pre $tag"]
        waitUntil {[row $B $JULIET "pre $tag"] ne ""}
        readOnA $r 1
        set rb [row $B $JULIET "pre $tag"]
        waitUntil {[dict get [$B message own_read -chat $JULIET] timestamp] == [dict get $rb timestamp]}
    }

    proc offline {displayed} {
        variable ROMEO
        variable TIMEOUT
        set tag [clock milliseconds]
        warmUp $tag
        set ::test::wake_unread::Alerts {}
        tacky account disable -acc $ROMEO
        settle 500
        converse $tag $displayed
        set seen [expect_events [list [list message <CatchupDone> -acc $ROMEO -jid ""]]]
        tacky account enable -acc $ROMEO
        wait_expected $seen $TIMEOUT
        verdict [tacky client $ROMEO] $tag
    }

    proc inactive {displayed} {
        variable ROMEO
        set B [tacky client $ROMEO]
        set tag [clock milliseconds]
        warmUp $tag
        set ::test::wake_unread::Alerts {}
        $B set_active 0
        settle 500
        converse $tag $displayed
        settle 1000
        $B set_active 1
        verdict $B $tag
    }

    # notOpenfire: Openfire 5.1.2 stamps no XEP-0359 stanza-id on a
    # one-to-one message it delivers (with_openfire.sh), and a XEP-0490
    # read point names one; nothing on its rig has a read point to share.
    set plain {
        -constraints {withServer notPlainOpenfire}
        -setup { ::test::wake_unread::setup 0 }
        -cleanup { ::test::wake_unread::cleanup }
    }

    test wake-unread-offline-displayed \
        {B off while A reads (displayed) and answers 20 messages: after B's catch-up the chat is read to A's point, no alert} \
        {*}$plain -body { ::test::wake_unread::offline 1 } -result {0 0 0 a20 1 1}

    test wake-unread-offline-view \
        {as wake-unread-offline-displayed, A reading as the desktop does (chats show, chats view)} \
        {*}$plain -body { ::test::wake_unread::offline view } -result {0 0 0 a20 1 1}

    test wake-unread-inactive-displayed \
        {B connected and inactive while A reads (displayed) and answers: once B is active the chat is read to A's point, no alert} \
        {*}$plain -body { ::test::wake_unread::inactive 1 } -result {0 0 0 a20 1 1}

    test wake-unread-offline-replies-only \
        {B off while A reads with mark_own_read alone and replies: A's replies publish the read point, B ends read, no alert} \
        {*}$plain -body { ::test::wake_unread::offline 0 } -result {0 0 0 a20 1 1}

    test wake-unread-inactive-replies-only \
        {B connected and inactive while A reads with mark_own_read alone and replies: B ends read, no alert} \
        {*}$plain -body { ::test::wake_unread::inactive 0 } -result {0 0 0 a20 1 1}

    # A third device of romeo, its store empty, signing in after the
    # conversation: the node's item reads the chat for it.
    test wake-unread-fresh-device \
        {a brand-new device of romeo signing in after the conversation: read to A's point, no alert} \
        {*}$plain -body {
            variable C
            variable JULIET
            tacky account disable -acc $::test::wake_unread::ROMEO
            set tag [clock milliseconds]
            ::test::wake_unread::converse $tag 1
            set C [::test::wake_unread::twin fresh fresh]
            $C setting set -key notify_grace_ms -value 0
            ::test::wake_unread::hear $C
            ::test::wake_unread::ready $C
            ::test::wake_unread::verdict $C $tag
        } -result {0 0 0 a20 1 1}

    test wake-unread-offline-displayed-omemo \
        {as wake-unread-offline-displayed, the chat OMEMO-encrypted} \
        -constraints {withServer notPlainOpenfire} \
        -setup { ::test::wake_unread::setup 1 } \
        -cleanup { ::test::wake_unread::cleanup } \
        -body { ::test::wake_unread::offline 1 } -result {0 0 0 a20 1 1}

    cleanupTests
}
