# Helpers shared by the integration suites: the ones that dial a real server.
#
# Backported from legacy-tacky/tests/tacky_integration (2026-09-18). The
# servers come from tests/servers/with_prosody.sh and with_ejabberd.sh, which
# put the server's name in XMPP_SERVER and the PEM of the certificate they
# generated for it in SPOOF_SSL_CERT; tests/run.tcl -integration turns the
# first into the `withServer`/`notProsody`/`notEjabberd` constraints, and
# `server_tacky` below turns the second into `backend -tls-ca`, which is how the
# client comes to trust a certificate no store has heard of. Nothing in the
# backend reads either variable.
package provide tacky::testhelpers::integration 0.1

package require tacky::testwait
package require snit

namespace eval ::test::helpers {}

# The server every suite talks to, as with_*.sh sets it up.
namespace eval ::test::server {
    variable HOST   example.local
    # The launcher's port (tests/servers/_lib.sh exports XMPP_PORT), 5222
    # when none is set.
    variable PORT   [expr {[info exists ::env(XMPP_PORT)] && $::env(XMPP_PORT) ne "" ? $::env(XMPP_PORT) : 5222}]
    # And its HTTP port (XMPP_HTTP_PORT: Prosody's OAuth endpoints), 5280.
    variable HTTP_PORT [expr {[info exists ::env(XMPP_HTTP_PORT)] && $::env(XMPP_HTTP_PORT) ne "" ? $::env(XMPP_HTTP_PORT) : 5280}]
    variable DOMAIN example.local
    # The XEP-0114 component listener (_lib.sh exports XMPP_COMPONENT_PORT
    # and XMPP_COMPONENT_SECRET), 5347 and the rig's fixed secret when unset.
    variable COMPONENT_PORT [expr {[info exists ::env(XMPP_COMPONENT_PORT)] && $::env(XMPP_COMPONENT_PORT) ne "" ? $::env(XMPP_COMPONENT_PORT) : 5347}]
    variable COMPONENT_SECRET [expr {[info exists ::env(XMPP_COMPONENT_SECRET)] && $::env(XMPP_COMPONENT_SECRET) ne "" ? $::env(XMPP_COMPONENT_SECRET) : "tacky-component-secret"}]
}

# The binding (tacky::media::rtc) is built with libtackymedia linked in.
proc server_datachannel {} {
    return [expr {![catch {package require tacky::media::rtc}] && $::tacky::media::rtc::linked}]
}
::tcltest::testConstraint datachannel [server_datachannel]

# This build's libtackymedia_webrtc.so: $TACKY_WEBRTC_LIB, else dist/,
# where `make webrtc` puts it; "" when there is none or no binding to open
# it.
namespace eval ::test::server {
    variable WEBRTC_LIB [expr {[info exists ::env(TACKY_WEBRTC_LIB)]
        ? $::env(TACKY_WEBRTC_LIB)
        : [file join [file dirname [file dirname [file dirname \
            [file normalize [info script]]]]] dist libtackymedia_webrtc.so]}]
}
proc server_webrtc_lib {} {
    set lib $::test::server::WEBRTC_LIB
    expr {[file exists $lib] && ![catch {package require tacky::media::rtc}] ? $lib : ""}
}

# The real media stack this build runs calls on: datachannel when it is
# linked into the binding (MEDIA_BACKEND=datachannel), webrtc when its
# library is built (MEDIA_BACKEND=webrtc, the default), else remote, which
# needs nothing native and carries no call's media. The call suites need a
# real one (`realMedia`) and test the backend-agnostic tacky::media contract
# over it, so they run on whichever of the two this build has.
proc server_media_backend {} {
    if {[server_datachannel]} { return datachannel }
    if {[server_webrtc_lib] ne ""} { return webrtc }
    return remote
}
::tcltest::testConstraint realMedia [expr {[server_media_backend] ne "remote"}]

# Create the `tacky` front end for a suite: transient (no store on disk
# between runs), dialling the launcher's address and trusting its
# certificate, with backend's bgerror (tacky_init) so a background error fails a test
# instead of vanishing. Any further tacky_type options are passed through.
proc server_tacky {args} {
    # The media backend is the embedder's to name: `auto`, handed this
    # build's libtackymedia_webrtc.so when it has one, so a webrtc build
    # runs on webrtc and a datachannel build on datachannel; remote on a
    # build with neither, unless a suite says otherwise. webrtc runs on its
    # fake camera and dummy audio device: the container has neither a camera
    # nor a sound card, and the media still flows end to end.
    if {"-media-backend" ni $args && "-media" ni $args} {
        switch -- [server_media_backend] {
            webrtc {
                set ::env(TACKY_MEDIA_WEBRTC_FAKE_CAMERA) 1
                set ::env(TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) 1
                lappend args -media-backend auto -webrtc-lib [server_webrtc_lib]
            }
            datachannel  { lappend args -media-backend auto }
            default { lappend args -media-backend remote }
        }
    }
    tacky_init -transient 1 {*}[server_args backend] {*}$args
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

# The rig's external component, as a dict {domain D port P secret S}: the
# domain the server accepts a component for (component.<domain>), the
# listener's port and the handshake secret. The address to dial is
# server_address.
proc server_component {} {
    return [dict create domain component.$::test::server::DOMAIN \
        port $::test::server::COMPONENT_PORT \
        secret $::test::server::COMPONENT_SECRET]
}

# What the launcher's environment says about reaching the server: `-tls-ca
# PATH` and `-connect-host ADDR`, each only when set, and the port when it
# is not 5222 -- for a `conn` or a client as `-port`, for a backend
# (`server_args backend`: `tacky_env -backend-args`, tacky_init) as
# `-connect-port`, and not at all for a `bareconn` (`server_args bare`),
# whose port is the one its `connect HOST PORT` names.
proc server_args {{for conn}} {
    set args {}
    set ca [server_tls_ca]
    if {$ca ne ""} { lappend args -tls-ca $ca }
    set host [server_connect_host]
    if {$host ne ""} { lappend args -connect-host $host }
    if {$for ne "bare" && $::test::server::PORT != 5222} {
        lappend args [expr {$for eq "backend" ? "-connect-port" : "-port"}] $::test::server::PORT
    }
    return $args
}

# Make $a and $b (two connected accounts of the one `tacky`) subscribed to
# each other both ways: each asks, and each approves once the other's
# request has arrived, as a user would. An approval sent before the request
# is a pre-approval (RFC 6121 §3.4), which a server need not keep and
# MongooseIM drops; ejabberd and Prosody happened to take it. A side whose
# roster already says `from` or `both` (an earlier test's) has nothing to
# approve. Call it with the presence <Changed> waits already armed.
proc server_befriend {a b {timeout 10000}} {
    set ns ::test::helpers::befriend
    set tags {}
    foreach {acc peer} [list $a $b $b $a] {
        set ${ns}($acc) 0
        lappend tags [tacky listen roster <Subscribe> -acc $acc -jid $peer -type subscribe \
            [list apply {{var args} { set $var 1 }} ${ns}($acc)]]
    }
    try {
        tacky roster subscribe -acc $a -jid $b
        tacky roster subscribe -acc $b -jid $a
        foreach {acc peer} [list $a $b $b $a] {
            set deadline [expr {[clock milliseconds] + $timeout}]
            while {![set ${ns}($acc)]
                    && [tacky roster subscription -acc $acc -jid $peer] ni {from both}} {
                if {[clock milliseconds] > $deadline} {
                    error "no subscription request from $peer reached $acc"
                }
                after 50 [list set ${ns}(tick) 1]
                vwait ${ns}(tick)
            }
            tacky roster approve -acc $acc -jid $peer
        }
    } finally {
        foreach tag $tags { catch {tacky unlisten $tag} }
    }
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
