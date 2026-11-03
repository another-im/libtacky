# A tier switch on a real server (2026-11-03): `storage close_main` (the
# phone locking) and the unlock of the main tier hand the account's stream
# from one client to the next (tacky_client HandOver, -adopt) instead of
# closing it and binding afresh. Against ejabberd: one bound resource across
# a lock and an unlock, no ready of a new session, no presence of ours the
# peer sees, a message the peer sent while locked filed at the unlock, the
# peer online in the full client the moment it exists, and a message sent
# right after the unlock delivered at once.
#
# The suite also writes what each switch cost on the wire -- stanzas out and
# in, readies, the peer's presences from us, the send's latency -- to
# _build/tierkeep-measure.txt, which the lane report quotes (run on the code
# before the change, the same file says what a fresh bind cost).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::tierkeep {
    variable HOST example.local
    variable A tierkeepa@example.local
    variable B tierkeepb@example.local
    variable got {}
    variable bReady 0
    # The counters of a window (Count): out.TAG, in.TAG, ready, peerpres.
    variable N
    array set N {}
    variable bHandle ""
    variable counting 0

    proc settle {ms} {
        set v ::test::tierkeep::_tick
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 20
        }
        return 1
    }

    # B's stanzas: messages' bodies, and our presences while counting.
    proc onB {stanza} {
        variable got
        variable A
        variable counting
        variable N
        switch -- [dict get $stanza tag] {
            message {
                set body [xsearch $stanza body -get body]
                if {$body ne ""} { lappend got [list [clock milliseconds] $body] }
            }
            presence {
                if {$counting && [jid bare [xsearch $stanza -get @from]] eq $A} {
                    incr N(peerpres)
                }
                if {[xsearch $stanza -get @type] eq "subscribe"} {
                    ::tk_b write [j presence -to [jid bare [xsearch $stanza -get @from]] -type subscribed]
                }
            }
        }
        ::tk_b durable
    }
    proc onBReady {args} { set ::test::tierkeep::bReady 1 }

    proc onSend {cmd op} {
        variable counting
        variable bHandle
        variable N
        if {!$counting} return
        if {[lindex $cmd 1] eq $bHandle} return
        incr N(out.[dict get [lindex $cmd 2] tag])
    }
    proc onEvent {cmd op} {
        variable counting
        variable bHandle
        variable N
        if {!$counting} return
        set h [lindex $cmd end-1]
        if {$h eq $bHandle} return
        set ev [lindex $cmd end]
        switch -- [dict get $ev type] {
            stanza { incr N(in.[dict get [dict get $ev node] tag]) }
            ready  { incr N(ready) }
        }
    }
    proc start {} {
        variable N
        variable counting
        array unset N
        array set N {ready 0 peerpres 0 out.message 0 out.iq 0 out.presence 0
            in.message 0 in.iq 0 in.presence 0}
        set counting 1
    }
    proc stop {} {
        variable N
        variable counting
        set counting 0
        set out [list out [expr {$N(out.message) + $N(out.iq) + $N(out.presence)}] \
            out_iq $N(out.iq) out_presence $N(out.presence) \
            in [expr {$N(in.message) + $N(in.iq) + $N(in.presence)}] \
            in_presence $N(in.presence) readies $N(ready) peer_presences $N(peerpres)]
        return $out
    }
    proc measure {line} {
        set f [open [file join [file dirname [info script]] .. .. _build tierkeep-measure.txt] a]
        puts $f "[clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S] $line"
        close $f
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable bHandle
        variable cfg
        variable K1
        variable K2
        set cfg [file tempdir tacky-tierkeep]
        file mkdir [file join $cfg data] [file join $cfg cache]
        tacky_init -transient 0 -config-dir $cfg -data-dir [file join $cfg data] \
            -cache-dir [file join $cfg cache] -media-backend remote {*}[server_args backend]
        tacky setting set -key messages_from_strangers -value 1
        # The backend itself, for the storage calls a host makes with keys.
        interp alias {} ::test::tierkeep::backend {} [set [info object namespace ::tacky]::Backend]
        tacky account add -acc $A -password tierkeepapass -domain $HOST -username tierkeepa
        tacky account enable -acc $A
        wait_events [list [list conn <State> -acc $A -state connected]] 20000
        set K1 [::tacky::core::keyring::random 32]
        set K2 [::tacky::core::keyring::random 32]
        backend storage encrypt -passphrase hunter2
        backend storage split -passphrase hunter2 -mainKey $K2
        backend storage set_device_key -key $K1 -mainKey $K2
        backend storage lock
        backend storage unlock -key $K1 -mainKey $K2
        until {[[tacky client $A] conn state] eq "connected"} 20000

        conn ::tk_b {*}[server_args] -host $HOST -username tierkeepb -password tierkeepbpass \
            -resource peer -autoreconnect 1 \
            -onready ::test::tierkeep::onBReady -onstanza ::test::tierkeep::onB
        ::tk_b connect
        wait_value ::test::tierkeep::bReady 1 20000
        set bHandle [::tk_b Handle]
        # Subscribed both ways: B asks and answers A's ask (onB).
        set a [tacky client $A]
        $a roster subscribe -jid $B
        ::tk_b write [j presence -to $A -type subscribe]
        settle 1000
        $a roster approve -jid $B
        until {[$a roster subscription -jid $B] eq "both"} 10000
        ::tk_b write [j presence]
        until {[[tacky client $A] presence is_online -jid $B]} 10000
        $a omemo set_enabled -jid $B -value 0
        settle 500

        trace add execution ::tacky::xmpp::session::send enter ::test::tierkeep::onSend
        trace add execution ::conn::Snit_methodOnEvent enter ::test::tierkeep::onEvent
    }

    proc cleanup {} {
        variable cfg
        catch {trace remove execution ::tacky::xmpp::session::send enter ::test::tierkeep::onSend}
        catch {trace remove execution ::conn::Snit_methodOnEvent enter ::test::tierkeep::onEvent}
        catch {::tk_b close}
        catch {::tk_b destroy}
        catch {server_tacky_destroy}
        catch {file delete -force $cfg}
    }
}

test tierkeep-lock-and-unlock-keep-one-stream \
    {close_main and the unlock on ejabberd: the same session and bound resource throughout, no new ready, no presence of ours the peer sees, the peer's message from the locked time filed, the peer online at once, and a message right after the unlock delivered at once} \
    -constraints withServer \
    -setup ::test::tierkeep::setup -cleanup ::test::tierkeep::cleanup -body {
        namespace upvar ::test::tierkeep A A B B K2 K2 got got
        set a [tacky client $A]
        set jid0 [$a conn bound_jid]
        set h0 [$a conn Handle]

        ::test::tierkeep::start
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set lock [::test::tierkeep::stop]
        set c [tacky client $A]
        set callTier [list [$c tier] [expr {[$c conn Handle] eq $h0}] [expr {[$c conn bound_jid] eq $jid0}]]

        ::tk_b write [j message -to $A -type chat -id tk1 { j body -body "while locked" }]
        ::test::tierkeep::settle 1000

        ::test::tierkeep::start
        set t0 [clock milliseconds]
        ::test::tierkeep::backend storage unlock -mainKey $K2
        set f [tacky client $A]
        set onlineAtOnce [$f presence is_online -jid $B]
        set got {}
        tacky message send -acc $A -chat $B -body "right after"
        ::test::tierkeep::until {[llength $got] > 0} 20000
        set latency [expr {[lindex $got 0 0] - $t0}]
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set unlock [::test::tierkeep::stop]
        set filed [lmap m [$f message messagestore rows $B] { dict get $m body }]
        ::test::tierkeep::measure "lock {$lock} unlock {$unlock} send_latency_ms $latency online_at_once $onlineAtOnce"

        list $callTier [$f tier] [expr {[$f conn Handle] eq $h0}] \
            [expr {[$f conn bound_jid] eq $jid0}] \
            [dict get $lock readies] [dict get $lock peer_presences] \
            [dict get $unlock readies] [dict get $unlock peer_presences] \
            $onlineAtOnce [expr {"while locked" in $filed}] [expr {$latency < 2000}]
    } -result {{call 1 1} full 1 1 0 0 0 0 1 1 1}

cleanupTests
