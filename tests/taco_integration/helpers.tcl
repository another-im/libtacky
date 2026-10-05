# Helpers shared by the integration suites: the ones that dial a real server.
#
# Backported from legacy-tacky/tests/taco_integration (2026-09-18). The
# servers come from tests/servers/with_prosody.sh and with_ejabberd.sh, which
# put the server's name in XMPP_SERVER and the PEM of the certificate they
# generated for it in SPOOF_SSL_CERT; tests/run.tcl -integration turns the
# first into the `withServer`/`notProsody`/`notEjabberd` constraints, and
# `server_tacky` below turns the second into `taco -tls-ca`, which is how the
# client comes to trust a certificate no store has heard of. Nothing in the
# backend reads either variable.
package provide tacky::testhelpers::integration 0.1

package require tacky::testwait
package require snit

namespace eval ::test::helpers {}

# The server every suite talks to, as with_*.sh sets it up.
namespace eval ::test::server {
    variable HOST   example.local
    variable PORT   5222
    variable DOMAIN example.local
}

# The fartc backend's natives are the real extensions, not the lib/stubs
# stand-ins (version 0.0).
proc server_fartc {} {
    foreach pkg {tackymedia::datachannel::rtc tackymedia::datachannel::audio
                 tackymedia::datachannel::video} {
        if {[catch {package require $pkg} v] || $v eq "0.0"} { return 0 }
    }
    return 1
}
::tcltest::testConstraint fartc [server_fartc]

# Create the `tacky` front end for a suite: transient (no store on disk
# between runs), dialling the launcher's address and trusting its
# certificate, with `installBgerror` so a background error fails a test
# instead of vanishing. Any further taco_type options are passed through.
proc server_tacky {args} {
    # The media backend is the embedder's to name (no chooser since
    # 2026-09-24): fartc when this build has its extensions
    # (MEDIA_BACKEND=fartc), else remote, which needs nothing native,
    # unless a suite says otherwise. The call suites that need a real
    # stack run under the `fartc` constraint.
    if {"-media-backend" ni $args && "-media" ni $args} {
        lappend args -media-backend [expr {[server_fartc] ? "fartc" : "remote"}]
    }
    tacky_init -transient 1 {*}[server_args] {*}$args
    # The stranger rule (message.tcl and calls.tcl StrangerBlocked) is
    # closed unless set, and the rig's accounts are no roster contacts of
    # each other: a message, a call propose or a room's invite between them
    # would be dropped. tacky_env opens it for the in-process fixtures; the
    # rule has suites of its own there.
    tacky setting set -key messages_from_strangers -value 1
}

# The certificate the launcher generated, as a PEM path; "" when no launcher
# set one (a load-only run, where every test is skipped anyway).
proc server_tls_ca {} {
    if {[info exists ::env(SPOOF_SSL_CERT)]} { return $::env(SPOOF_SSL_CERT) }
    return ""
}

# The address the launcher says to dial for the test domain, or "" when it
# set none (the domain is then expected to resolve by itself).
proc server_connect_host {} {
    if {[info exists ::env(XMPP_CONNECT_HOST)]} { return $::env(XMPP_CONNECT_HOST) }
    return ""
}

# The address a test's own socket dials to reach the server: the launcher's
# connect host, else the domain (for a proxy that stands between the client
# and the server, which cannot take -connect-host for it).
proc server_address {} {
    set host [server_connect_host]
    if {$host ne ""} { return $host }
    return $::test::server::HOST
}

# What the launcher's environment says about reaching the server: `-tls-ca
# PATH` and `-connect-host ADDR`, each only when set. For a bare
# `conn`/`bareconn`, or `tacky_env -taco-args [server_args]`.
proc server_args {} {
    set args {}
    set ca [server_tls_ca]
    if {$ca ne ""} { lappend args -tls-ca $ca }
    set host [server_connect_host]
    if {$host ne ""} { lappend args -connect-host $host }
    return $args
}

# Displayed text of a derived message dict: the text body or a media caption.
# "" for a retracted tombstone, which carries no content.
proc ::test::helpers::msgText {msg} {
    if {![dict exists $msg content]} { return "" }
    set content [dict get $msg content]
    switch -- [dict get $content type] {
        media { return [dict get $content caption] }
        text  { return [dict get $content body] }
    }
    return ""
}

# TcpProxy - transparent byte-level TCP proxy with kill switch
#
# Sits between client and server, forwarding raw bytes. TLS handshakes
# pass through end-to-end (the proxy never terminates TLS). Calling
# "kill" abruptly severs both sides, causing the client's reader to
# see EOF -- same as a real network drop from the server.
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
