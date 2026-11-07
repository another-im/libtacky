# XEP-0198's send window on a real server (tacky/xmpp/session/sm.tcl), the
# reconnect loop of #53's bench (2026-10-29): a client that keeps sending
# faster than its server reads it.
#
# sm-window-past-the-count runs on any rig: the session's stanza window
# made small (40) and three hundred messages sent at once. Until 2026-10-30
# the 41st send ended the stream ("SM queue full"), and a host sending on
# after the resume ended the resumed one too; now the rest waits for the
# server's acks and the stream stays up.
#
# sm-window-shaped-server needs the rig's shaper and a small server queue,
# so it runs only when the rig was started with them:
#
#   XMPP_C2S_RATE=4000 XMPP_C2S_BURST=4000 XMPP_SM_MAX_ACK_QUEUE=40 \
#     tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration \
#     integration/test_sm_window.tcl
#
# The server reads the sender at XMPP_C2S_RATE bytes a second while a peer
# writes to it two messages a second. With a window of 5000 stanzas the
# sender put some 150 KB on a link that drains 4000 B/s, its own <a/>s
# behind them, and ejabberd ended the stream once 40 of its stanzas to the
# sender went unacknowledged ("Too many unacked stanzas"); with the window
# also bounded in bytes (32 KiB) the <a/>s stay seconds behind and the
# stream stays up. Before, the server's cut and the resumes after it also delivered
# some of the burst twice and left the peer's messages short.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::smwin {
    variable HOST example.local
    variable A smwina
    variable B smwinb

    proc env {k} { expr {[info exists ::env($k)] ? $::env($k) : ""} }
    ::tcltest::testConstraint smShaped [expr {[env XMPP_SM_MAX_ACK_QUEUE] ne "" && [env XMPP_C2S_RATE] ne ""}]

    proc onStanza {who c stanza} {
        variable got
        if {[dict get $stanza tag] eq "presence"} { set ::test::smwin::available($who) 1 }
        if {[dict get $stanza tag] eq "message"} {
            set body [xsearch $stanza body -get body]
            if {$body ne ""} { lappend got($who) [lindex $body 0] }
        }
        # The host's ack contract: nothing is acked until it says durable.
        $c durable
    }
    # Every ready, the first and each one after a reconnect: a conn with
    # -autoreconnect says nothing to -ondisconnect while it retries.
    proc onReady {who args} {
        variable readies
        incr readies($who)
        set ::test::smwin::ready($who) 1
    }

    proc dial {name user} {
        variable HOST
        variable got
        variable readies
        set got($name) {}
        set readies($name) 0
        set ::test::smwin::ready($name) 0
        conn $name {*}[server_args] -host $HOST -username $user -password ${user}pass \
            -resource win -autoreconnect 1 -backoff {500} \
            -onready [list ::test::smwin::onReady $name] \
            -onstanza [list ::test::smwin::onStanza $name $name]
        set ::test::smwin::available($name) 0
        $name connect
        wait_value ::test::smwin::ready($name) 1 20000
        $name write [j presence]
        # Available once the server has taken the initial presence (its
        # copy back to us says so): a message to the bare JID before that
        # finds no available resource (RFC 6121 8.5.2), and with no offline
        # store, as on the rigs, it is gone -- Openfire, slower to take the
        # presence than the peer's first sends, lost the burst's first one
        # or two that way.
        wait_value ::test::smwin::available($name) 1 20000
        return $name
    }
    proc hangup {args} {
        foreach c $args { catch {$c close}; catch {$c destroy} }
    }
    # Wait until $who has $n messages, or $ms pass.
    proc await {who n ms} {
        variable got
        set end [expr {[clock milliseconds] + $ms}]
        while {[llength $got($who)] < $n && [clock milliseconds] < $end} {
            after 200 [list set ::test::smwin::tick 1]
            vwait ::test::smwin::tick
        }
        return [llength $got($who)]
    }
    proc text {tag i} { return "$tag-$i [string repeat w 120]" }
    # Each of 1..n once, in order.
    proc inorder {list tag n} {
        set want {}
        for {set i 1} {$i <= $n} {incr i} { lappend want $tag-$i }
        expr {$list eq $want}
    }
}

test sm-window-past-the-count {a burst of 300 sends against a window of 40 stanzas: the stream stays up, the server's acks let the rest go, and the peer gets each message once and in order} -constraints withServer -body {
    namespace eval ::test::smwin {
        variable got
        variable readies
        variable HOST
        set a [dial wa $A]
        set b [dial wb $B]
        ::tacky::xmpp::session::Dset [$a Handle] sm max_unacked 40
        for {set i 1} {$i <= 300} {incr i} {
            $a write [j message -to $B@$HOST -type chat -id pc$i { j body -body [text pc $i] }]
        }
        set n [await wb 300 60000]
        set out [list $n [inorder $got(wb) pc 300] $readies(wa) \
            [dict get [tacky::xmpp::session::status [$a Handle]] unacked] \
            [dict get [tacky::xmpp::session::status [$a Handle]] pending]]
        hangup wa wb
        set out
    }
} -result {300 1 1 0 0}

test sm-window-shaped-server {the sender read through a shaper while its peer writes to it: the sender's acks are not stuck behind minutes of its own stanzas, the server keeps the stream, and both ways every message arrives once and in order} -constraints {withServer smShaped} -body {
    namespace eval ::test::smwin {
        variable got
        variable readies
        variable HOST
        set a [dial sa $A]
        set b [dial sb $B]
        # The sender's burst: some 150 KB written at once.
        for {set i 1} {$i <= 600} {incr i} {
            $a write [j message -to $B@$HOST -type chat -id sh$i { j body -body [text sh $i] }]
        }
        # The peer writes to the sender two a second meanwhile.
        for {set i 1} {$i <= 60} {incr i} {
            $b write [j message -to $A@$HOST -type chat -id fl$i { j body -body [text fl $i] }]
            after 500 [list set ::test::smwin::tick 1]
            vwait ::test::smwin::tick
        }
        set nb [await sb 600 180000]
        set na [await sa 60 30000]
        set out [list $nb $na [inorder $got(sb) sh 600] [inorder $got(sa) fl 60] $readies(sa) $readies(sb)]
        hangup sa sb
        set out
    }
} -result {600 60 1 1 1 1}

cleanupTests
