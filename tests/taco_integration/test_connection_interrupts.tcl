# Backported from legacy-tacky/tests/taco_integration/test_connection_interrupts.tcl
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
# that binds inline (Bind 2, ejabberd), where `binding` never appears.
#
# TcpProxy - transparent byte-level TCP proxy with kill switch
#
# Sits between client and server, forwarding raw bytes. TLS handshakes
# pass through end-to-end (the proxy never terminates TLS). Calling
# "kill" abruptly severs both sides, causing the client's reader to
# see EOF -- same as a real network drop from the server.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require libtacky
package require taco

snit::type TcpProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0

    constructor {shost sport} {
        set serverHost $shost
        set serverPort $sport
        set listenSock [socket -server [mymethod OnAccept] 0]
        set localPort [lindex [fconfigure $listenSock -sockname] 2]
    }

    method port {} { return $localPort }

    method OnAccept {chan addr port} {
        set clientSock $chan
        set serverSock [socket $serverHost $serverPort]
        foreach s [list $clientSock $serverSock] {
            fconfigure $s -blocking 0 -buffering none -translation binary
        }
        fileevent $clientSock readable [mymethod Fwd clientSock serverSock]
        fileevent $serverSock readable [mymethod Fwd serverSock clientSock]
    }

    method Fwd {fromVar toVar} {
        set from [set $fromVar]
        set to [set $toVar]
        if {[catch {set data [read $from]}] || [eof $from]} {
            $self kill
            return
        }
        catch {puts -nonewline $to $data; flush $to}
    }

    method kill {} {
        foreach sock {clientSock serverSock} {
            if {[set $sock] ne ""} {
                catch {fileevent [set $sock] readable {}}
                catch {close [set $sock]}
                set $sock ""
            }
        }
    }

    destructor {
        $self kill
        if {$listenSock ne ""} {
            catch {close $listenSock}
        }
    }
}

namespace eval ::test::BareInterrupt {

    variable HOST "example.local"
    variable PORT 5222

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
                {*}[server_args] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code onTransportError]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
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
    variable PORT 5222
    variable USER "test"
    variable PASS "testpass"

    variable ready 0
    variable errorMsg ""
    variable done 0
    variable lastState ""

    proc reset {} {
        variable ready 0
        variable errorMsg ""
        variable done 0
        variable lastState ""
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
        variable lastState
        set event [lindex $args 1]
        if {$event eq "<State>"} {
            set idx [lsearch -exact $args -state]
            set lastState [lindex $args [expr {$idx + 1}]]
        }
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

    # ejabberd binds inline in SASL2 (Bind 2): the client is never in a
    # separate `binding` state there, so there is no binding to interrupt.
    test auth-int-interrupt-004 {onerror fires on loss during binding} \
        {*}$common -constraints {withServer notEjabberd} -body {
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
    variable PORT 5222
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
                -autoreconnect 1 \
                -emit [namespace code onEmit] \
                -onready [namespace code onReady] \
                -ondisconnect [namespace code {onError transport}] \
                -onautherror  [namespace code {onError auth}]]
        }
        -cleanup {
            catch {c close}
            catch {c destroy}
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
        # ejabberd binds inline in SASL2 (Bind 2), so no `binding` state
        # comes between authenticating and connected there.
        if {[info exists ::env(XMPP_SERVER)] && $::env(XMPP_SERVER) eq "ejabberd"} {
            return [expr {$stateLog eq {connecting authenticating connected waiting connecting authenticating connected}}]
        }
        expr {$stateLog eq {connecting authenticating binding connected waiting connecting authenticating binding connected}}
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
