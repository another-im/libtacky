# Backported from legacy-tacky/tests/tacky_integration/test_connection_interrupts.tcl
# on 2026-09-18. Names, descriptions, constraints and bodies are the legacy
# ones. Two changes. Every conn/bareconn is built with {*}[server_args]: the
# servers the launchers start present a certificate from a CA of their own
# and the Phase 2 backend never turns verification off, so the CA in
# SPOOF_SSL_CERT has to be trusted explicitly; and the launcher's connect
# host makes the client dial 127.0.0.1 for the domain, which reaches the
# proxy as it does the server. TLS still passes through the proxy end to
# end; the certificate is the server's, not the proxy's, so trusting it works
# through the proxy as well. The proxy's own upstream socket is a plain Tcl
# `socket` that resolves nothing by itself, so it dials [server_address], the
# same connect host, rather than the domain name.
#
# What the tests observe is unchanged by the backend move: -ondisconnect still
# fires on a lost transport, -emit still reports `conn <State> -state X` with
# the same six states, and a resume goes through `binding` as a fresh bind
# does, so reconnect-002's state sequence is the same -- except on a server
# that binds inline in SASL2 (XEP-0386 Bind 2), where `binding` never
# appears. Both rig servers do (ejabberd; Prosody 13 with mod_sasl2_bind2,
# which with_prosody.sh loads), so the `separateBind` constraint below is
# learnt from one connection at load, not assumed from the server's name:
# until 2026-10-05 the two cases were written for Prosody binding in a
# step of its own and failed on every run (the README called it a rig
# timing).
#
# The drops are TcpProxy's (helpers.tcl): it sits between client and
# server, and its kill severs both sides, as a real network drop would.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::BareInterrupt {

    variable HOST "example.local"
    variable PORT $::test::server::PORT

    variable ready 0
    variable transportError ""
    variable done 0

    proc reset {} {
        variable ready 0
        variable transportError ""
        variable done 0
    }

    proc onReady {} {
        variable ready; variable done
        set ready 1; set done 1
    }

    proc onTransportError {msg} {
        variable transportError; variable done
        set transportError $msg; set done 1
    }

    set common {
        -constraints withServer
        -setup {
            variable HOST; variable PORT
            reset
            set proxy [TcpProxy proxy [server_address] $PORT]
            set proxyPort [proxy port]
            set conn [bareconn c \
                {*}[server_args bare] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code onTransportError]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
            catch {proxy drain}
            catch {proxy destroy}
        }
    }

    test bare-int-interrupt-001 {Error callback fires on connection loss} \
        {*}$common -body {
        c connect $HOST $proxyPort
        wait_var [namespace current]::done
        set done 0
        proxy kill
        wait_var [namespace current]::done
        expr {$transportError ne ""}
    } -result 1

    test bare-int-interrupt-002 {State is disconnected after connection loss} \
        {*}$common -body {
        c connect $HOST $proxyPort
        wait_var [namespace current]::done
        set done 0
        proxy kill
        wait_var [namespace current]::done
        # Current implementation auto-closes transport on error
        expr {[c state] eq "disconnected"}
    } -result 1
}

namespace eval ::test::AuthInterrupt {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable USER "test"
    variable PASS "testpass"

    variable ready 0
    variable errorMsg ""
    variable done 0
    variable lastState ""
    variable stateLog {}

    proc reset {} {
        variable ready 0
        variable errorMsg ""
        variable done 0
        variable lastState ""
        variable stateLog {}
    }

    proc onReady {resumed} {
        variable ready; variable done
        set ready 1; set done 1
    }

    proc onError {kind msg} {
        variable errorMsg; variable done
        set errorMsg $msg; set done 1
    }

    proc onEmit {args} {
        variable lastState; variable stateLog
        set event [lindex $args 1]
        if {$event eq "<State>"} {
            set idx [lsearch -exact $args -state]
            set lastState [lindex $args [expr {$idx + 1}]]
            lappend stateLog $lastState
        }
    }

    # `separateBind`: the server binds the resource in a step of its own
    # after SASL (RFC 6120 bind), so the client passes through `binding`;
    # false when it binds inline in SASL2 (Bind 2), where there is no
    # binding to interrupt and no `binding` in a state sequence. One plain
    # connection at load tells, so the cases below are skipped rather than
    # failed on a Bind 2 server.
    if {[::tcltest::testConstraint withServer]} {
        reset
        conn c {*}[server_args] -host $HOST -port $PORT \
            -username $USER -password $PASS \
            -emit [namespace code onEmit] \
            -onready [namespace code onReady] \
            -ondisconnect [namespace code {onError transport}] \
            -onautherror  [namespace code {onError auth}]
        c connect
        catch {wait_var [namespace current]::done 6000}
        ::tcltest::testConstraint separateBind [expr {"binding" in $stateLog}]
        catch {c close}
        catch {c destroy}
        reset
    }

    # Common setup: proxy + conn through the proxy
    set common {
        -constraints withServer
        -setup {
            variable HOST; variable PORT; variable USER; variable PASS
            reset
            set proxy [TcpProxy proxy [server_address] $PORT]
            set proxyPort [proxy port]
            set conn [conn c \
                {*}[server_args] \
                -host $HOST \
                -port $proxyPort \
                -username $USER \
                -password $PASS \
                -emit [namespace code onEmit] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code {onError transport}] \
                -onautherror  [namespace code {onError auth}]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
            catch {proxy drain}
            catch {proxy destroy}
        }
    }

    # ---- While fully connected ----

    test auth-int-interrupt-001 {onerror fires on loss while ready} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done
        if {!$ready} { error "did not reach ready" }
        set done 0
        proxy kill
        wait_var [namespace current]::done
        expr {$errorMsg ne ""}
    } -result 1

    test auth-int-interrupt-002 {isReady false after loss while ready} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done
        set done 0
        proxy kill
        wait_var [namespace current]::done
        expr {![c isReady]}
    } -result 1

    # ---- During SASL authentication ----

    test auth-int-interrupt-003 {onerror fires on loss during authentication} \
        {*}$common -body {
        c connect
        wait_value [namespace current]::lastState authenticating
        proxy kill
        wait_var [namespace current]::done
        expr {$errorMsg ne "" && !$ready}
    } -result 1

    # ---- During resource binding ----

    # A Bind 2 server binds inline in SASL2: the client is never in a
    # separate `binding` state there, so there is no binding to interrupt
    # (the `separateBind` probe above).
    test auth-int-interrupt-004 {onerror fires on loss during binding} \
        {*}$common -constraints {withServer separateBind} -body {
        c connect
        wait_value [namespace current]::lastState binding
        proxy kill
        wait_var [namespace current]::done
        expr {$errorMsg ne "" && !$ready}
    } -result 1

    # ---- Cleanup after loss ----

    test auth-int-interrupt-005 {Close after loss during auth is safe} \
        {*}$common -body {
        c connect
        wait_value [namespace current]::lastState authenticating
        proxy kill
        wait_var [namespace current]::done
        c close
        expr {![c isReady]}
    } -result 1
}

namespace eval ::test::AutoReconnect {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable USER "test"
    variable PASS "testpass"

    variable readyCount 0
    variable errorKind ""
    variable errorMsg ""
    variable stateLog {}
    variable lastState ""
    variable done 0

    proc reset {} {
        variable readyCount 0
        variable errorKind ""
        variable errorMsg ""
        variable stateLog {}
        variable lastState ""
        variable done 0
    }

    proc onReady {resumed} {
        variable readyCount; variable done
        incr readyCount
        set done 1
    }

    proc onError {kind msg} {
        variable errorKind; variable errorMsg
        set errorKind $kind
        set errorMsg $msg
    }

    proc onEmit {args} {
        variable stateLog; variable lastState
        set event [lindex $args 1]
        if {$event eq "<State>"} {
            set idx [lsearch -exact $args -state]
            set s [lindex $args [expr {$idx + 1}]]
            lappend stateLog $s
            set lastState $s
        }
    }

    # Common setup: proxy + conn with -autoreconnect 1
    set common {
        -constraints withServer
        -setup {
            variable HOST; variable PORT; variable USER; variable PASS
            reset
            set proxy [TcpProxy proxy [server_address] $PORT]
            set proxyPort [proxy port]
            set conn [conn c \
                {*}[server_args] \
                -host $HOST \
                -port $proxyPort \
                -username $USER \
                -password $PASS \
                {*}[server_no_fast] \
                -autoreconnect 1 \
                -emit [namespace code onEmit] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code {onError transport}] \
                -onautherror  [namespace code {onError auth}]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
            catch {proxy drain}
            catch {proxy destroy}
        }
    }

    test reconnect-001 {Auto-reconnect succeeds after proxy kill} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        set done 0
        proxy kill
        wait_var [namespace current]::done 6000
        list $readyCount [c isReady] [c state]
    } -result {2 1 connected}

    test reconnect-002 {state sequence is correct through reconnect} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        set done 0
        proxy kill
        wait_var [namespace current]::done 6000
        # A Bind 2 server binds inline in SASL2, so no `binding` state
        # comes between authenticating and connected there (the
        # `separateBind` probe at the top of the file).
        if {[::tcltest::testConstraint separateBind]} {
            return [expr {$stateLog eq {connecting authenticating binding connected waiting connecting authenticating binding connected}}]
        }
        expr {$stateLog eq {connecting authenticating connected waiting connecting authenticating connected}}
    } -result 1

    test reconnect-003 {state reaches waiting before reconnect} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        proxy kill
        wait_value [namespace current]::lastState waiting
        c state
    } -result waiting

    test reconnect-004 {close during waiting cancels reconnect} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        proxy kill
        wait_value [namespace current]::lastState waiting
        c close
        list [c state] $readyCount
    } -result {disconnected 1}

    test reconnect-005 {Second reconnect also succeeds (backoff resets)} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        # First reconnect cycle
        set done 0
        proxy kill
        wait_var [namespace current]::done 6000
        # Second reconnect cycle
        set done 0
        proxy kill
        wait_var [namespace current]::done 6000
        set readyCount
    } -result 3

    test reconnect-006 {isReady is false during waiting state} \
        {*}$common -body {
        c connect
        wait_var [namespace current]::done 6000
        proxy kill
        wait_value [namespace current]::lastState waiting
        c isReady
    } -result 0
}

# XEP-0352 across a resume. ejabberd offers CSI only in the features it
# sends after a Bind 2 login, never inline and not at all after a resume,
# and its resumed stream starts active again: the session has to remember
# the server's word from the first stream and tell the resumed one the
# host's. Prosody's community mod_sasl2_bind2 lists CSI inline without
# mod_csi (with_prosody.sh loads none), and such a server is never told.
# `serverCsi` (or `noServerCsi`) is learnt at load from one connection:
# whether the server's own features offered CSI on a fresh login.
namespace eval ::test::CsiResume {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable USER "test"
    variable PASS "testpass"

    variable readyCount 0

    proc onReady {resumed} { variable readyCount; incr readyCount }

    # Run the loop until SCRIPT is true or MS have passed; whether it is.
    proc poll {script {ms 6000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 $script]} {
            if {[clock milliseconds] > $end} { return 0 }
            after 50 {set ::test::CsiResume::tick 1}
            vwait ::test::CsiResume::tick
        }
        return 1
    }

    proc csi {} { dict get [c status] csi }

    if {[::tcltest::testConstraint withServer]} {
        set readyCount 0
        conn c {*}[server_args] -host $HOST -port $PORT -username $USER -password $PASS \
            -onready [namespace code onReady]
        c connect
        set offered [expr {[poll {expr {$readyCount > 0}}] && [poll {csi} 2000]}]
        ::tcltest::testConstraint serverCsi $offered
        ::tcltest::testConstraint noServerCsi [expr {!$offered}]
        catch {c close}
        catch {c destroy}
    }

    set common {
        -setup {
            variable HOST; variable PORT; variable USER; variable PASS
            variable readyCount 0
            set proxy [TcpProxy proxy [server_address] $PORT]
            conn c {*}[server_args] -host $HOST -port [proxy port] \
                -username $USER -password $PASS -autoreconnect 1 \
                -onready [namespace code onReady]
            c console_backlog 400
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
            catch {proxy drain}
            catch {proxy destroy}
        }
    }

    # Away on a fresh stream, the link killed, the session resumed: status
    # csi, and the CSI words written after the <resumed/> (from the console's
    # backlog).
    proc away_and_resume {} {
        variable readyCount
        c connect
        poll {expr {$readyCount > 0}}
        poll {csi} 2000
        c set_active 0
        proxy kill
        poll {expr {$readyCount > 1 && [c isReady]}}
        # R16's hold, should the session still hold its word, is 100 ms.
        poll {expr 0} 500
        set words {}
        set resumed 0
        foreach r [c console 1] {
            set xml [dict get $r xml]
            if {[dict get $r dir] eq "in" && [string match *<resumed* $xml]} { set resumed 1; set words {} }
            if {$resumed && [dict get $r dir] eq "out" && [regexp {^<(active|inactive) xmlns=.urn:xmpp:csi:0.} $xml -> w]} {
                lappend words $w
            }
        }
        list [dict get [c status] link resumed] [csi] $words
    }

    test csi-resume-001 {a resumed stream on a server whose own features offered CSI reports CSI and is told the host's word} \
        -constraints {withServer serverCsi} {*}$common -body {
        away_and_resume
    } -result {1 1 inactive}

    test csi-resume-002 {a resumed stream on a server whose own features did not offer CSI, whatever its inline list says, is told nothing} \
        -constraints {withServer noServerCsi} {*}$common -body {
        away_and_resume
    } -result {1 0 {}}
}

# A link that goes silent instead of breaking, as a phone's does when its
# network is taken down under it (2026-11-03): the server hears no end and
# keeps the old stream open, writing into it. The host says "no network";
# the session's probe gets no answer and the connection ends into the hold;
# "network back" dials, and the resume must find the session the server
# still holds through the stream it never saw end. The times of the fresh
# connect and of the resume go to stderr (`deadlink:`); timing is not
# asserted (ROBOTS.md).
namespace eval ::test::DeadLink {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable USER "test"
    variable PASS "testpass"

    variable readies {}

    proc onReady {resumed} { variable readies; lappend readies $resumed }

    proc poll {script {ms 6000}} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 $script]} {
            if {[clock milliseconds] > $end} { return 0 }
            after 20 {set ::test::DeadLink::tick 1}
            vwait ::test::DeadLink::tick
        }
        return 1
    }

    set common {
        -constraints withServer
        -setup {
            variable HOST; variable PORT; variable USER; variable PASS
            variable readies {}
            set proxy [TcpProxy proxy [server_address] $PORT]
            conn c {*}[server_args] -host $HOST -port [proxy port] \
                -username $USER -password $PASS -autoreconnect 1 \
                -onready [namespace code onReady]
            # MongooseIM resumes on a FAST token it does not prove to know
            # (unprovenFast): that answer is refused, and the session it had
            # given up already may be gone by the dial with the password.
            if {![::tcltest::testConstraint notMongoose]} { c configure -sasl2 off }
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
            catch {proxy drain}
            catch {proxy destroy}
        }
    }

    test deadlink-001 {a link gone silent under the host's "no network": the probe ends it into the hold, and "network back" resumes the session the server kept} \
        {*}$common -body {
        set t0 [clock milliseconds]
        c connect
        poll {expr {[llength $readies] > 0}}
        set fresh [expr {[clock milliseconds] - $t0}]
        c set_active 0
        # What is on its way when the link goes silent lands first.
        poll {expr 0} 500
        proxy freeze
        poll {expr 0} 200
        c set_online 0
        set held [poll {expr {[c state] eq "offline"}} 15000]
        set t1 [clock milliseconds]
        c set_online 1
        poll {expr {[llength $readies] > 1}} 20000
        set resume [expr {[clock milliseconds] - $t1}]
        puts stderr "deadlink: fresh connect ${fresh}ms, resume after a dead link ${resume}ms"
        list $held [c state] [lindex $readies 1]
    } -result {1 connected 1}

    # The same with the server writing to the silent link all the while:
    # romeo sends 400 messages of 2 KB to the frozen session, which the
    # old stream holds (unacknowledged, its socket's buffers full) when the
    # resume comes for it.
    test deadlink-002 {a link gone silent while the server writes to it: the resume finds the session} \
        {*}$common -body {
        variable HOST
        variable PORT
        c connect
        poll {expr {[llength $readies] > 0}}
        set rr 0
        conn r {*}[server_args] -host $HOST -port $PORT -username romeo -password romeopass \
            -onready [list apply {{v args} { set $v 1 }} [namespace current]::rr]
        r connect
        poll {set rr}
        c set_active 0
        poll {expr 0} 500
        proxy freeze
        poll {expr 0} 200
        c set_online 0
        set held [poll {expr {[c state] eq "offline"}} 15000]
        set pad [string repeat x 2000]
        for {set i 0} {$i < 400} {incr i} {
            r write [dict create tag message ns jabber:client \
                attrs [dict create type chat to test@example.local id dl$i] body {} tail {} \
                children [list [dict create tag body ns jabber:client attrs {} body $pad tail {} children {}]]]
        }
        poll {expr 0} 2000
        set t1 [clock milliseconds]
        c set_online 1
        poll {expr {[llength $readies] > 1}} 30000
        set resume [expr {[clock milliseconds] - $t1}]
        puts stderr "deadlink: resume after a dead link the server wrote 800 KB into: ${resume}ms"
        catch {r close}
        catch {r destroy}
        list $held [c state] [lindex $readies 1]
    } -result {1 connected 1}
}
