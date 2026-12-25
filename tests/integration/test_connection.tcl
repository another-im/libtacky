# Backported from legacy-tacky/tests/tacky_integration/test_connection.tcl on
# 2026-09-18. The tests, their names, descriptions and constraints are the
# legacy ones; the bodies changed only where the Phase 2 backend (Rust owns
# the stream, connection.tcl is a face over the session
# library, today through the `tackycore` extension) took away what they held
# on to:
#
#   - Every conn/bareconn is built with {*}[server_args]: the servers the
#     launchers start use a self-signed certificate, and the backend never
#     turns verification off, so the PEM in SPOOF_SSL_CERT has to be trusted
#     explicitly.
#   - bareconn has no `write` method and there is no `::jab::header`: in bare
#     mode Rust sends the stream header itself and hands the server's
#     <features/> over as the first -onstanza stanza, right after -onready;
#     nothing in Tcl sees the header. barebones-int-002 therefore checks that the first
#     stanza after ready is `features` (the stream is open and the server has
#     answered our header), and -003 looks for the SASL mechanisms in that
#     same stanza instead of waiting for a header first.
#   - barebones-int-004 (write buffering before connect) has no raw header to
#     write any more. A send before connect queues the stanza and sends it
#     once the stream is ready, so the test now queues an XEP-0077
#     registration query -- the one thing a pre-authentication stream is for,
#     and the one iq a server answers before SASL, if only with an error --
#     before `connect`, and asserts the connection comes up, the features
#     arrive first, and the queued iq draws a reply with its id. A presence
#     would not do: an unauthenticated presence earns a not-authorized stream
#     error, not a buffered send.
#   - authorized-int-003: `[c sm] getInfo` is gone with the Tcl SM module; the
#     session's own `status` dict carries `sm_enabled`, which is what the test
#     now reads.
#
# Everything else -- the conn tests' vwait on `done`, the write-before-ready
# presence, the bad-credentials path -- is verbatim.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::bareconn {

    # Test configuration - matches with_prosody.sh
    variable HOST "example.local"
    variable PORT $::test::server::PORT

    # Test state
    variable ready 0
    variable stanzas {}
    variable earlyReply {}

    proc reset {} {
        variable ready
        variable stanzas
        variable earlyReply

        set ready 0
        set stanzas {}
        set earlyReply {}
    }

    proc onReady {} {
        variable ready
        set ready 1
    }

    proc onStanza {stanza} {
        variable stanzas
        variable earlyReply
        lappend stanzas $stanza
        # The reply to the iq barebones-int-004 queued before connecting.
        if {[dict get $stanza tag] eq "iq" && [xsearch $stanza -get @id] eq "early"} {
            set earlyReply $stanza
        }
    }

    proc onError {msg} {
        puts "Error: $msg"
    }

    # Common setup/cleanup for most tests
    set common {
        -constraints withServer
        -setup {
            variable HOST
            variable PORT
            reset
            set conn [bareconn c \
                {*}[server_args bare] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code onError] \
                -onstanza [namespace code onStanza]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
        }
    }

    test barebones-int-001 {Connect with automatic TLS} {*}$common -body {
        c connect $HOST $PORT
        # First connect against a freshly-started prosody includes cold-cache
        # TLS handshake setup; allow more than the default budget.
        wait_var [namespace current]::ready 5000
        expr {[c state] eq "connected"}
    } -result 1

    test barebones-int-002 {Receive stream header after connect} {*}$common -body {
        c connect $HOST $PORT
        wait_var [namespace current]::ready
        # The header exchange is Rust's; what reaches Tcl is its outcome, the
        # server's <features/> as the first stanza.
        wait_var [namespace current]::stanzas
        dict get [lindex $stanzas 0] tag
    } -result features

    test barebones-int-003 {Features include SASL mechanisms after TLS} {*}$common -body {
        c connect $HOST $PORT
        wait_var [namespace current]::ready
        wait_var [namespace current]::stanzas
        set features [lindex $stanzas 0]
        expr {[xsearch $features mechanisms mechanism] ne ""}
    } -result 1

    test barebones-int-004 {Write buffering before connect} {*}$common -body {
        # Write before connecting - should buffer until the stream is ready
        c writeStanza [j iq -type get -id early {j query -ns jabber:iq:register}]
        c connect $HOST $PORT
        wait_var [namespace current]::ready
        wait_var [namespace current]::earlyReply
        list [dict get [lindex $stanzas 0] tag] [xsearch $earlyReply -get @id]
    } -result {features early}

    test barebones-int-005 {Connect while already connected is a no-op} {*}$common -body {
        c connect $HOST $PORT
        wait_var [namespace current]::ready
        # Second connect should silently return
        c connect $HOST $PORT
        expr {[c state] eq "connected"}
    } -result 1
}

namespace eval ::test::conn {

    # Test configuration - matches with_prosody.sh
    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable USER "test"
    variable PASS "testpass"

    # Test state
    variable ready 0
    variable errorMsg ""
    variable done 0

    proc reset {} {
        variable ready
        variable errorMsg
        variable done

        set ready 0
        set errorMsg ""
        set done 0
    }

    proc onReady {resumed} {
        variable ready
        variable done
        set ready 1
        set done 1
    }

    proc onError {kind msg} {
        variable errorMsg
        variable done
        set errorMsg $msg
        set done 1
    }

    set common {
        -constraints withServer
        -setup {
            variable HOST
            variable PORT
            variable USER
            variable PASS
            reset
            set conn [conn c \
                {*}[server_args] \
                -host $HOST \
                -port $PORT \
                -username $USER \
                -password $PASS \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code {onError transport}] \
                -onautherror  [namespace code {onError auth}]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
        }
    }

    test authorized-int-001 {Connect and authenticate} {*}$common -body {
        c connect
        vwait [namespace current]::done
        expr {$ready && [c isReady]}
    } -result 1

    test authorized-int-002 {Gets bound JID after connect} {*}$common -body {
        c connect
        vwait [namespace current]::done
        set jid [c cget -bound-jid]
        expr {[string match "*@$HOST*" $jid]}
    } -result 1

    test authorized-int-003 {SM is enabled after connect} {*}$common -body {
        c connect
        vwait [namespace current]::done
        # The session reports XEP-0198 in its status dict now; 1 when the
        # server enabled it.
        expr {[dict get [c status] sm_enabled] ? 1 : 0}
    } -result 1

    test authorized-int-004 {Invalid credentials trigger error} -constraints withServer -setup {
        variable HOST
        variable PORT
        reset
        set conn [conn c \
            {*}[server_args] \
            -host $HOST \
            -port $PORT \
            -username "baduser" \
            -password "badpass" \
            -onready [namespace code onReady] \
            -ondisconnect [namespace code {onError transport}] \
            -onautherror  [namespace code {onError auth}]]
    } -cleanup {
        catch {c close}
        catch {c destroy}
    } -body {
        c connect
        vwait [namespace current]::done
        expr {$errorMsg ne "" && !$ready}
    } -result 1

    test authorized-int-005 {Write buffering before ready} {*}$common -body {
        # Queue a presence stanza before connecting
        c write [j presence]
        c connect
        vwait [namespace current]::done
        # If we got here without error, buffered write was sent
        expr {$ready && [c isReady]}
    } -result 1
}

# A stream error over a stanza of ours (RFC 6120 4.9.3.9 <invalid-from/>,
# which ejabberd answers a forged 'from' with): the stream ends, the resume
# after it is refused, and the stanza must not be written again on the new
# stream -- until 1.2.0-rc4 the replay drew the same error on every stream,
# a reconnect a second for ever (the interop runs of 2026-11-04). A server
# that rewrites the 'from' instead (Prosody) ends nothing; either way the
# stanza goes out once and the account settles.
namespace eval ::test::StreamErrorReplay {
    variable HOST "example.local"

    proc reset {} {
        variable readies 0
        variable connErrors {}
        variable refused {}
        variable forgedOut 0
    }
    proc onReady {args} { variable readies; incr readies }
    proc onEmit {module event args} {
        variable connErrors
        if {"$module/$event" eq "conn/<ConnError>"} { lappend connErrors [dict get $args -message] }
    }
    # A stanza dropped unsent is conn's -onrefused since 1.3.0-rc5
    # (05d91e767 took sm <Refused> off -emit).
    proc onRefused {node tooLarge text condition} {
        variable refused
        lappend refused $condition
    }
    proc onDebug {dir stanza} {
        variable forgedOut
        if {$dir eq "out" && [dict getdef [dict get $stanza attrs] id ""] eq "serr-forged"} {
            incr forgedOut
        }
    }
    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    test stream-error-no-replay-loop {a stanza with a forged 'from' that draws a stream error is written once: one stream error at most, one reconnect after it, and the account connected again with nothing left to replay} -constraints withServer -setup {
        reset
        conn sec {*}[server_args] -host $HOST -username test -password testpass \
            -resource serr {*}[server_no_fast] -autoreconnect 1 -backoff {1000 2000 4000} \
            -onready [namespace code onReady] -emit [namespace code onEmit] \
            -onrefused [namespace code onRefused] -ondebugstanza [namespace code onDebug]
    } -cleanup {
        catch {sec close}
        catch {sec destroy}
    } -body {
        variable readies
        variable connErrors
        variable refused
        variable forgedOut
        sec connect
        for {set i 0} {$i < 100 && $readies < 1} {incr i} { pause 200 }
        set full [sec cget -bound-jid]
        sec writeStanza [j message -from nobody@$HOST/forged -to $full -id serr-forged -type chat {
            j body -body forged
        }]
        # Long enough for a loop to show: the old one redialled each second.
        pause 15000
        set n [llength $connErrors]
        list [expr {$n <= 1}] $forgedOut [expr {$readies == 1 + $n}] [sec state] \
            [dict get [sec status] unacked] \
            [expr {$n == 0 || ([string match "*invalid-from*" [lindex $connErrors 0]] && $refused eq "invalid-from")}]
    } -result {1 1 1 connected 0 1}
}

# Two devices of one account on one resource (one -client-name, the app's
# "another.im (Js)" everywhere): the server binds the second and ends the
# first's stream with <conflict/>, which asks for another resource once
# (conn -onreplaced, as client.tcl's OnReplaced answers it) and redials
# with it; the two must end online side by side, not replace each other
# until one gives up (RV26 H1). On a server that binds inside SASL2 (both
# rigs) the resource is the server's, the Bind 2 tag plus a part of its own
# from the device's XEP-0388 user-agent id, so the devices are apart from
# the start; on one with RFC 6120's bind alone the reroll is what does it.
namespace eval ::test::OneResource {
    variable HOST "example.local"

    proc reset {} {
        variable readies {d1 0 d2 0}
        variable replaced {d1 0 d2 0}
        variable authErrors {}
        variable connErrors {}
    }
    proc onReady {who args} { variable readies; dict incr readies $who }
    proc onReplaced {who} {
        variable replaced
        dict incr replaced $who
        $who configure -resource "Rig (Js) [expr {[dict get $replaced $who] + 1}]"
    }
    proc onEmit {who module event args} {
        variable authErrors
        variable connErrors
        switch -- $module/$event {
            conn/<AuthError> { lappend authErrors $who [dict get $args -message] }
            conn/<ConnError> { lappend connErrors $who [dict get $args -message] }
        }
    }
    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }
    # A device's XEP-0388 user-agent id (a UUID v4, as account.tcl makes one).
    proc uuid {} {
        set h ""
        for {set i 0} {$i < 16} {incr i} { append h [format %02x [expr {int(rand() * 256)}]] }
        return "[string range $h 0 7]-[string range $h 8 11]-4[string range $h 13 15]-a[string range $h 17 19]-[string range $h 20 31]"
    }

    test two-devices-on-one-resource-both-stay-online {two devices of one account that ask for one resource both end online on distinct full JIDs, neither given up as replaced (RV26 H1)} -constraints withServer -setup {
        reset
        foreach who {d1 d2} {
            conn $who {*}[server_args] -host $HOST -username test -password testpass \
                -resource "Rig (Js)" -software "Rig (Js)" -user-agent-id [uuid] \
                -autoreconnect 1 -backoff {1000 2000 4000} \
                -onready [namespace code [list onReady $who]] \
                -onreplaced [namespace code [list onReplaced $who]] \
                -emit [namespace code [list onEmit $who]]
        }
    } -cleanup {
        foreach who {d1 d2} {
            catch {$who close}
            catch {$who destroy}
        }
    } -body {
        variable readies
        variable authErrors
        variable connErrors
        d1 connect
        for {set i 0} {$i < 100 && [dict get $readies d1] < 1} {incr i} { pause 100 }
        d2 connect
        for {set i 0} {$i < 100 && [dict get $readies d2] < 1} {incr i} { pause 100 }
        # Long enough for a ping-pong to show: each redial is under 4 s.
        pause 10000
        set j1 [d1 cget -bound-jid]
        set j2 [d2 cget -bound-jid]
        list [d1 state] [d2 state] [expr {$j1 ne "" && $j2 ne "" && $j1 ne $j2}] \
            [expr {[jid bare $j1] eq [jid bare $j2]}] $authErrors [expr {[llength $connErrors] <= 2}]
    } -result {connected connected 1 1 {} 1}
}
