# conn and bareconn over a recording stand-in for `tacky::xmpp::session`: what
# the Tcl side does with the session's events, with no socket. The session
# itself -- negotiation, SM, timeouts, retries -- is tacky/xmpp/session's and
# is tested in tests/client/test_session_*.tcl and in test_session.tcl; the two types together against a
# real loopback peer are test_conn_peer.tcl.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::mocksession

# Callbacks are command prefixes ({*}-expanded), so we use apply lambdas that
# write to global variables visible from the test body.
set common {
    -setup {
        mocksession::install
        set _tready {}
        set _tbound 0
        set _tauth_err {}
        set _tconflict 0
        set _tdisconnect {}
        set _tstanzas {}
        set _temitted {}
        set _tsm {}
        set _tdebug {}
        set _tfast {}
        set _tfast_rejected {}
        set _tfast_used {}
        jlog configure -logproc {apply {{msg} {}}}
        conn c \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res \
            -onfasttoken  {apply {{token mech expiry} {lappend ::_tfast [list $token $mech $expiry]}}} \
            -onfasttokenrejected {apply {{condition token} {lappend ::_tfast_rejected $condition}}} \
            -onfasttokenused {apply {{token count} {lappend ::_tfast_used [list $token $count]}}} \
            -emit         {apply {{args} {lappend ::_temitted $args}}} \
            -onacked      {apply {{stanzas} {lappend ::_tsm [list sm <Ack> -stanzas $stanzas]}}} \
            -onrefused    {apply {{st tl err cond} {
                lappend ::_tsm [list sm <Refused> -stanzas [list $st] -too_large $tl -error $err -condition $cond]
            }}} \
            -onbound      {apply {{} {incr ::_tbound}}} \
            -onready      {apply {{resumed} {lappend ::_tready $resumed}}} \
            -onautherror  {apply {{message} {lappend ::_tauth_err $message}}} \
            -ondisconnect {apply {{message} {lappend ::_tdisconnect $message}}} \
            -onstanza     {apply {{stanza} {lappend ::_tstanzas $stanza}}}
    }
    -cleanup {
        catch {c destroy}
        jlog configure -logproc ""
        mocksession::uninstall
    }
}

# The handle conn opened, after its first connect.
proc h {} { return [mocksession::last] }

proc emitted {event key} { return [found $::_temitted $event $key] }
# What conn -onacked and -onrefused handed the modules (recorded as the
# client's bus has them: sm <Ack>, <Refused>), never the host.
proc sm_told {event key} { return [found $::_tsm $event $key] }
proc found {events event key} {
    set found {}
    foreach ev $events {
        if {[lindex $ev 1] eq $event} {
            set idx [lsearch -exact $ev $key]
            lappend found [lindex $ev [expr {$idx + 1}]]
        }
    }
    return $found
}

proc drive_to_ready {{resumed 0}} {
    mocksession::event [h] {type state state authenticating}
    mocksession::event [h] {type state state binding}
    mocksession::event [h] {type state state connected}
    mocksession::event [h] [list type ready jid user@test.example.com/res resumed $resumed]
}

# -- connecting -----------------------------------------------------------------

test conn-connect-configures-and-dials {connect hands every option to the session and dials} \
    {*}$common \
    -body {
        c connect
        array set cfg [mocksession::config [h]]
        list [c state] [mocksession::calls [h]] \
            $cfg(-domain) $cfg(-host) $cfg(-port) $cfg(-username) $cfg(-password) $cfg(-resource) \
            $cfg(-autoreconnect) $cfg(-connect-timeout)
    } -result {connecting {configure connect} test.example.com test.example.com 5222 user pass res 0 20000}

test conn-sm-option-reaches-the-session {-sm (default 1) is handed to the session; 0 asks it to enable no stream management} \
    {*}$common \
    -body {
        c connect
        set on [dict get [mocksession::config [h]] -sm]
        c configure -sm 0
        c connect
        list $on [dict get [mocksession::config [h]] -sm]
    } -result {1 0}

test conn-url-dials-a-websocket {-url hands the session a WebSocket endpoint; the host stays the domain} \
    {*}$common \
    -body {
        c configure -url wss://test.example.com/xmpp-websocket -connect-host 127.0.0.1
        c connect
        set ep [mocksession::config [h]]
        list [c state] [dict get $ep -domain] [dict get $ep -url] \
            [dict exists $ep -host] [dict exists $ep -port] \
            [dict get $ep -username] [dict get $ep -password] [dict get $ep -resource]
    } -result {connecting test.example.com wss://test.example.com/xmpp-websocket 0 0 user pass res}

test conn-url-cleared-dials-tcp-again {clearing -url puts the next connect back on host:port} \
    {*}$common \
    -body {
        c configure -url wss://test.example.com/xmpp-websocket
        c connect
        c configure -url ""
        c connect
        set ep [mocksession::config [h]]
        list [dict exists $ep -url] [dict get $ep -host] [dict get $ep -port]
    } -result {0 test.example.com 5222}

# Where the session is told to dial, for each way of saying it (the
# account module's host/port/tls columns arrive here as -connect-host,
# -port and -tls; connection.tcl's header has the rules).

test conn-nothing-named-leaves-the-lookup-to-the-session {no URL, host or port: the session gets the domain alone and resolves it (SRV)} \
    {*}$common \
    -body {
        c configure -port ""
        c connect
        set ep [mocksession::config [h]]
        list [c state] [dict get $ep -domain] [dict exists $ep -host] [dict exists $ep -port] \
            [dict exists $ep -url] [dict exists $ep -tls]
    } -result {connecting test.example.com 0 0 0 0}

test conn-port-alone-dials-the-domain {a port with no host dials the domain on it, STARTTLS} \
    {*}$common \
    -body {
        c configure -port 15222
        c connect
        set ep [mocksession::config [h]]
        list [dict get $ep -host] [dict get $ep -port] [dict get $ep -tls]
    } -result {test.example.com 15222 starttls}

test conn-direct-tls-defaults-to-5223 {-tls direct with no port picks 5223 and says direct} \
    {*}$common \
    -body {
        c configure -port "" -tls direct
        c connect
        set ep [mocksession::config [h]]
        list [dict get $ep -host] [dict get $ep -port] [dict get $ep -tls]
    } -result {test.example.com 5223 direct}

test conn-connect-host-alone-dials-5222 {a dial override with no port takes 5222 and STARTTLS} \
    {*}$common \
    -body {
        c configure -port "" -connect-host xmpp.example.com
        c connect
        set ep [mocksession::config [h]]
        list [dict get $ep -domain] [dict get $ep -host] [dict get $ep -port] [dict get $ep -tls]
    } -result {test.example.com xmpp.example.com 5222 starttls}

test conn-connect-host-port-and-tls {all three named: dialled as given, the domain untouched} \
    {*}$common \
    -body {
        c configure -port 5224 -connect-host xmpp.example.com -tls direct
        c connect
        set ep [mocksession::config [h]]
        list [dict get $ep -domain] [dict get $ep -host] [dict get $ep -port] [dict get $ep -tls]
    } -result {test.example.com xmpp.example.com 5224 direct}

test conn-url-outranks-the-tcp-endpoint {a URL beside a host, port and TLS mode is what gets dialled} \
    {*}$common \
    -body {
        c configure -url wss://test.example.com/xmpp-websocket -connect-host xmpp.example.com -port 5223 -tls direct
        c connect
        set ep [mocksession::config [h]]
        list [dict get $ep -url] [dict exists $ep -host] [dict exists $ep -port] [dict exists $ep -tls]
    } -result {wss://test.example.com/xmpp-websocket 0 0 0}

test conn-trust-anchor-is-read-at-connect {a -tls-ca file's PEM goes to the session, and none means none} \
    {*}$common \
    -body {
        set pem [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" anchor.pem]
        c connect
        set before [dict get [mocksession::config [h]] -tls-ca-pem]
        c configure -tls-ca $pem
        c connect
        set after [dict get [mocksession::config [h]] -tls-ca-pem]
        removeFile anchor.pem
        list $before [string trim $after]
    } -result [list "" "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----"]

test conn-trust-anchors-add-up {-tls-ca takes more than one file, and the session gets every certificate} \
    {*}$common \
    -body {
        set one [makeFile "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n" one.pem]
        set two [makeFile "# the user's own\n-----BEGIN CERTIFICATE-----\nBgcICQ==\n-----END CERTIFICATE-----\n" two.pem]
        c configure -tls-ca [list $one $two]
        c connect
        set pem [dict get [mocksession::config [h]] -tls-ca-pem]
        removeFile one.pem
        removeFile two.pem
        list [regexp -all -- {BEGIN CERTIFICATE} $pem] [string match "*AAECAwQF*BgcICQ==*" $pem]
    } -result {2 1}

test conn-connect-host-dials-elsewhere {-connect-host is where the socket goes; -host stays the domain} \
    {*}$common \
    -body {
        c connect
        set plain [mocksession::config [h]]
        c configure -connect-host 127.0.0.1
        c connect
        set routed [mocksession::config [h]]
        list [dict get $plain -domain] [dict get $plain -host] \
             [dict get $routed -domain] [dict get $routed -host]
    } -result {test.example.com test.example.com test.example.com 127.0.0.1}

test conn-mode-reaches-the-session {-mode is client unless told component, and the session is told} \
    {*}$common \
    -body {
        c connect
        set client [dict get [mocksession::config [h]] -mode]
        c configure -mode component -host gw.example.com -password hunter2
        c connect
        set mcfg [mocksession::config [h]]
        list $client [dict get $mcfg -mode] [dict get $mcfg -domain] [dict get $mcfg -password]
    } -result {client component gw.example.com hunter2}

test conn-status-is-the-sessions {status is empty before connect and the session's dict after} \
    {*}$common \
    -body {
        set before [c status]
        c connect
        list $before [dict get [c status] sm_enabled] [dict exists [c status] resumable]
    } -result {{} 0 1}

test conn-connect-emits-connecting {connect emits <State> connecting} \
    {*}$common \
    -body {
        c connect
        emitted <State> -state
    } -result {connecting}

test conn-reconfigure-then-connect {new credentials and resource reach the next connect} \
    {*}$common \
    -body {
        c connect
        c configure -password new -resource other
        c connect
        array set cfg [mocksession::config [h]]
        list $cfg(-password) $cfg(-resource) [llength [lsearch -all [mocksession::calls [h]] connect]]
    } -result {new other 2}

test conn-durable-reaches-the-session {durable is the session's durable, once per call} \
    {*}$common \
    -body {
        c connect
        c durable
        c durable
        list [mocksession::durables [h]] [lsearch -all -inline [mocksession::calls [h]] durable]
    } -result {2 {durable durable}}

test conn-durable-before-connect-is-nothing {durable with no session yet opens none and says nothing} \
    {*}$common \
    -body {
        list [c durable] [mocksession::last]
    } -result {{} {}}

test conn-autoreconnect-and-timeout-pass-through {-autoreconnect and -connect-timeout are the session's policy} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -connect-timeout 5000
        c connect
        array set cfg [mocksession::config [h]]
        list $cfg(-autoreconnect) $cfg(-connect-timeout) $cfg(-backoff)
    } -result {1 5000 {1000 2000 3000 5000 10000 15000 30000}}

# -- states ----------------------------------------------------------------------

test conn-state-events-flow {state events become <State> emits and `state`} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c state] [c isReady] [emitted <State> -state]
    } -result {connected 1 {connecting authenticating binding connected}}

test conn-state-dedups {a state the type already reports is not emitted twice} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type state state connecting}
        emitted <State> -state
    } -result {connecting}

# -- ready -----------------------------------------------------------------------

test conn-ready-fires-onbound-then-onready {a fresh ready sets -bound-jid, fires -onbound then -onready 0} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c cget -bound-jid] $_tbound $_tready
    } -result {user@test.example.com/res 1 0}

test conn-ready-resumed-skips-onbound {a resumed ready fires -onready 1 and not -onbound} \
    {*}$common \
    -body {
        c connect
        drive_to_ready 1
        list $_tbound $_tready
    } -result {0 1}

# -- stanzas ---------------------------------------------------------------------

test conn-stanza-delivered-and-handled {an inbound stanza reaches -onstanza and is reported handled} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set node [j message -from a@b -id 7 {j body -body hi}]
        mocksession::event [h] [list type stanza h 3 node $node]
        list [llength $_tstanzas] [xsearch [lindex $_tstanzas 0] -get @id] [mocksession::handled [h]]
    } -result {1 7 3}

test conn-stanza-handled-even-if-handler-errors {a failing handler still reports the stanza handled} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c configure -onstanza {apply {{stanza} {error boom}}}
        set ::_bg {}
        set saved [interp bgerror {}]
        interp bgerror {} {apply {{msg opts} {lappend ::_bg $msg}}}
        try {
            mocksession::event [h] [list type stanza h 4 node [j message]]
            # The error is reported in the background, not swallowed.
            update
        } finally {
            interp bgerror {} $saved
        }
        list [mocksession::handled [h]] $::_bg
    } -result {4 boom}

test conn-stanza-deferred-is-handled-on-release {a stanza the handler only holds ("defer": a stream handed over, tacky_client HoldStanza) is not reported handled until ReleaseDeferred, which reports the last such count; -drop 1 forgets it (the review's A-L2)} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c configure -onstanza {apply {{stanza} { return defer }}}
        mocksession::event [h] [list type stanza h 5 node [j message -id a]]
        mocksession::event [h] [list type stanza h 6 node [j message -id b]]
        set before [mocksession::handled [h]]
        c ReleaseDeferred
        set after [mocksession::handled [h]]
        mocksession::event [h] [list type stanza h 7 node [j message -id c]]
        c ReleaseDeferred -drop 1
        set held [::tacky_client::HoldStanza ::conn-test-held [j message]]
        unset -nocomplain ::tacky_client::Held(::conn-test-held)
        list $before $after [mocksession::handled [h]] $held
    } -result {{} 6 6 defer}

test conn-write-sends {write, writeStanza and writeImmediate all queue with the session} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c write [j message -id 1]
        c writeStanza [j message -id 2]
        c writeImmediate [j message -id 3]
        lmap s [mocksession::sent [h]] {xsearch $s -get @id}
    } -result {1 2 3}

test conn-write-before-ready-still-queues {a write before ready goes to the session, which buffers it} \
    {*}$common \
    -body {
        c connect
        c write [j message -id early]
        lmap s [mocksession::sent [h]] {xsearch $s -get @id}
    } -result {early}

test conn-debug-tap {-ondebugstanza sees both directions} \
    {*}$common \
    -body {
        c configure -ondebugstanza {apply {{dir stanza} {lappend ::_tdebug [list $dir [dict get $stanza tag]]}}}
        c connect
        drive_to_ready
        c write [j presence]
        mocksession::event [h] [list type stanza h 1 node [j iq]]
        set _tdebug
    } -result {{out presence} {in iq}}

test conn-acked-calls-onacked {an acked event goes to -onacked (the client's sm <Ack>, which message.tcl listens for), never to -emit's host} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set s1 [j message -id a]; set s2 [j message -id b]
        mocksession::event [h] [list type acked stanzas [list $s1 $s2]]
        set acks [sm_told <Ack> -stanzas]
        list [lmap s [lindex $acks 0] {xsearch $s -get @id}] [emitted <Ack> -stanzas]
    } -result {{a b} {}}

test conn-acked-and-refused-stay-inside {sm <Ack> and <Refused> carry our stanzas as sent to the modules (the ids they read, and a password change's own password unredacted), and the host's -emit hears neither (since 1.3.0; until then it heard them redacted, interop S13)} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set pw [j iq -type set -id pw1 -to example.com {
            j query -ns jabber:iq:register { j username -body me; j password -body NewSecret1 }
        }]
        set join [j presence -id j1 -to room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc { j password -body RoomSecret2 }
        }]
        mocksession::event [h] [list type acked stanzas [list $pw $join]]
        mocksession::event [h] [list type refused node $pw op 1 too_large 1 text "over the 4096"]
        set acks [lindex [sm_told <Ack> -stanzas] 0]
        set refused [lindex [sm_told <Refused> -stanzas] 0]
        list [lmap s $acks {xsearch $s -get @id}] [lmap s $refused {xsearch $s -get @id}] \
            [xsearch [lindex $acks 0] query password -get body] \
            [lsearch -all -inline -index 0 $::_temitted sm]
    } -result {{pw1 j1} pw1 NewSecret1 {}}

test conn-refused-calls-onrefused {a stanza the session refused at its flush goes to -onrefused with its stanza, too_large and text} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        mocksession::event [h] [list type refused node [j message -id big] op 7 too_large 1 text "over the 4096"]
        list [lmap s [lindex [sm_told <Refused> -stanzas] 0] {xsearch $s -get @id}] \
            [sm_told <Refused> -too_large] [sm_told <Refused> -error]
    } -result {big 1 {{over the 4096}}}

test conn-refused-carries-the-stream-error-condition {a stanza the server ended the stream over goes to -onrefused with the stream error's condition; a flush refusal carries none} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        mocksession::event [h] [list type refused node [j message -id forged] op 3 too_large 0 \
            text "stream error: invalid-from" condition invalid-from]
        mocksession::event [h] [list type refused node [j message -id big] op 7 too_large 1 text "over the 4096"]
        sm_told <Refused> -condition
    } -result {invalid-from {}}

# -- failures --------------------------------------------------------------------

test conn-conn-error-emits-and-keeps-going {a retried failure emits <ConnError> and no -ondisconnect} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {connection reset}}
        mocksession::event [h] {type state state waiting}
        list [emitted <ConnError> -message] $_tdisconnect [c state]
    } -result {{{connection reset}} {} waiting}

test conn-disconnected-fires-ondisconnect {a final failure emits <Disconnected> and fires -ondisconnect} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type disconnected reason {read failed}}
        mocksession::event [h] {type state state disconnected}
        list [emitted <Disconnected> -message] $_tdisconnect [c state]
    } -result {{{read failed}} {{read failed}} disconnected}

test conn-auth-error-fires-onautherror {an auth failure emits <AuthError> and fires -onautherror} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
        mocksession::event [h] {type state state disconnected}
        list [emitted <AuthError> -message] $_tauth_err [c state]
    } -result {{{authentication failed: not-authorized}} {{authentication failed: not-authorized}} disconnected}

test conn-anonymous-is-handed-to-the-session {-anonymous 1 reaches the session's settings (SASL ANONYMOUS, since 1.3.0-rc1); a conn that is not anonymous says nothing of it} \
    {*}$common \
    -body {
        c connect
        set before [dict exists [mocksession::config [h]] -anonymous]
        c configure -anonymous 1 -username "" -password ""
        c connect
        set scfg [mocksession::config [h]]
        list $before [dict get $scfg -anonymous] [dict get $scfg -username] [dict get $scfg -password]
    } -result {0 1 {} {}}

test conn-auth-error-code-no-anonymous {an anonymous session's server that offers no ANONYMOUS (the session's condition no-anonymous) is <AuthError> -code NO_ANONYMOUS, for a host to say guests cannot join there; every other refusal carries -code ""} \
    {*}$common \
    -body {
        c configure -anonymous 1 -username "" -password ""
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: the server offers no ANONYMOUS (RFC 4505), and this account signs in anonymously} condition no-anonymous}
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
        emitted <AuthError> -code
    } -result {NO_ANONYMOUS {}}

test conn-auth-error-code-cert-pinned-only {since 1.3.8: the session's condition pinned-certificate (a certificate only a pin let through, and nothing offered the pin allows) is <AuthError> -code CERT_PINNED_ONLY} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: the server's certificate is accepted only by a pin; no password or token goes out over it as it is, only SCRAM or a channel-bound token, and the server offers PLAIN} condition pinned-certificate}
        emitted <AuthError> -code
    } -result {CERT_PINNED_ONLY}

test conn-pow-events-and-codes {an anonymous login's proof of work: the session's pow events are conn <PowProgress> (state, difficulty, tries, elapsed_ms), and its conditions pow-required and pow-rejected are <AuthError> -code POW_REQUIRED and POW_REJECTED} \
    {*}$common \
    -body {
        c configure -anonymous 1 -username "" -password ""
        c connect
        mocksession::event [h] {type pow state solving difficulty 5 tries 0 elapsed_ms 0}
        mocksession::event [h] {type pow state solved difficulty 5 tries 812345 elapsed_ms 930}
        mocksession::event [h] {type auth_error reason {authentication failed: the server refused the proof of work (not-authorized)} condition pow-rejected}
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: the server requires a proof of work} condition pow-required}
        set prog {}
        foreach ev $::_temitted {
            if {[lindex $ev 1] eq "<PowProgress>"} { lappend prog [lrange $ev 2 end] }
        }
        list $prog [emitted <AuthError> -code]
    } -result {{{-state solving -difficulty 5 -tries 0 -elapsed_ms 0} {-state solved -difficulty 5 -tries 812345 -elapsed_ms 930}} {POW_REJECTED POW_REQUIRED}}

test conn-conflict-fires-onresourceconflict {a bind <conflict/> fires -onresourceconflict, not -onautherror} \
    {*}$common \
    -body {
        c configure -onresourceconflict {apply {{} {incr ::_tconflict}}}
        c connect
        mocksession::event [h] {type auth_error reason {resource binding failed: conflict} condition conflict}
        list $_tconflict [llength $_tauth_err] [emitted <AuthError> -message]
    } -result {1 0 {}}

test conn-conflict-without-handler-is-an-auth-error {a bind <conflict/> with no handler is an ordinary auth error} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type auth_error reason {resource binding failed: conflict} condition conflict}
        llength $_tauth_err
    } -result {1}

# -- close -----------------------------------------------------------------------

test conn-close-closes-and-resets {close asks the session to close and is disconnected at once} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c close
        set calls [mocksession::calls [h]]
        # The session's own later state event changes nothing.
        mocksession::event [h] {type state state disconnected}
        list [c state] [c isReady] [lindex $calls end] [emitted <State> -state]
    } -result {disconnected 0 close {connecting authenticating binding connected disconnected}}

test conn-close-while-disconnected-noop {close on disconnected is a no-op} \
    {*}$common \
    -body {
        c close
        list [c state] [mocksession::last]
    } -result {disconnected {}}

test conn-destroy-destroys-the-session {destroying conn destroys its session handle} \
    {*}$common \
    -body {
        c connect
        set handle [h]
        c destroy
        catch {tacky::xmpp::session::status $handle} err
        set err
    } -result {no such session: mocksession*} -match glob

# -- the phone's lifecycle -------------------------------------------------------
#
# suspend / resume / network_changed / set_active are the four things an app
# delegate calls when the OS freezes and thaws it; features is what the server
# offered the session. The session does the work (tacky/xmpp/session,
# test_session_liveness.tcl); this is what conn does with the answers.

test conn-suspend-asks-the-session {suspend hands the session the no-footer drop and is suspended at once} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set did [c suspend]
        # The session's own state event follows through the loop; the type
        # already says so, and does not say it twice.
        mocksession::event [h] {type state state suspended}
        list $did [c state] [c isReady] [lindex [mocksession::calls [h]] end] [emitted <State> -state]
    } -result {1 suspended 0 suspend {connecting authenticating binding connected suspended}}

test conn-suspend-when-idle-is-nothing {suspend before connect, or once disconnected, asks nothing} \
    {*}$common \
    -body {
        set a [c suspend]
        c connect
        drive_to_ready
        c close
        set b [c suspend]
        list $a $b [lsearch -exact [mocksession::calls [h]] suspend]
    } -result {0 0 -1}

test conn-suspend-takes-the-routed-acc {the -acc the dispatcher routes by is accepted and ignored} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c suspend -acc user@test.example.com
    } -result 1

test conn-resume-connects-again {resume from suspended dials again with the options as they stand} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c suspend
        c configure -password newer
        set did [c resume]
        list $did [c state] [dict get [mocksession::config [h]] -password] \
            [lrange [mocksession::calls [h]] end-3 end]
    } -result {1 connecting newer {suspend configure configure connect}}

test conn-resume-while-live-is-nothing {resume on a live session leaves it alone} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c resume] [c state]
    } -result {0 connected}

test conn-network-changed-asks-the-session {network_changed on a live session is the session's probe} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c network_changed] [lindex [mocksession::calls [h]] end]
    } -result {1 network_changed}

test conn-network-changed-when-idle-is-nothing {network_changed when disconnected or suspended asks nothing} \
    {*}$common \
    -body {
        set a [c network_changed]
        c connect
        drive_to_ready
        c suspend
        set b [c network_changed]
        list $a $b [lsearch -exact [mocksession::calls [h]] network_changed]
    } -result {0 0 -1}

test conn-set-active-reaches-the-session {set_active is handed to the session, before connect too} \
    {*}$common \
    -body {
        c set_active 0
        set before [mocksession::active [h]]
        c connect
        drive_to_ready
        c set_active 1
        list $before [mocksession::active [h]]
    } -result {0 1}

test conn-set-active-rejects-garbage {set_active wants a boolean} \
    {*}$common \
    -body {
        catch {c set_active maybe} err
        set err
    } -result {set_active: expected a boolean, got "maybe"}

test conn-set-active-as-options {the wire's -acc/-active form is read by name, in either order} \
    {*}$common \
    -body {
        c set_active -active 0 -acc user@example.com
        set a [mocksession::active [h]]
        c set_active -acc user@example.com -active 1
        set b [mocksession::active [h]]
        catch {c set_active -acc user@example.com} err
        list $a $b $err
    } -result {0 1 {conn set_active: -active is required}}

test conn-set-online-reaches-the-session {set_online is handed to the session, before connect too, and says what the session did} \
    {*}$common \
    -body {
        set before [c set_online 0]
        set a [lindex [mocksession::calls [h]] end]
        c connect
        drive_to_ready
        set during [c set_online -online 1]
        list $before $a $during [lrange [mocksession::calls [h]] end-1 end]
    } -result {0 online 1 {connect online}}

test conn-set-online-rejects-garbage {set_online wants a boolean, and the wire form wants -online} \
    {*}$common \
    -body {
        catch {c set_online sometimes} a
        catch {c set_online -acc user@example.com} b
        list $a $b
    } -result {{set_online: expected a boolean, got "sometimes"} {conn set_online: -online is required}}

test conn-offline-state-is-quiet {an offline state is emitted with no countdown, keeps going, and interrupts the modules once} \
    {*}$common \
    -body {
        set ::_tint {}
        c configure -autoreconnect 1 -oninterrupted {apply {{msg} {lappend ::_tint $msg}}}
        c connect
        drive_to_ready
        mocksession::event [h] {type state state offline}
        set st [c state]
        set em [lsearch -inline -all -index 3 $::_temitted offline]
        # A pull mid-offline repeats the state bare.
        set ::_temitted {}
        c pull -event <State>
        list $st $em $::_temitted $_tdisconnect [emitted <ConnError> -message] $::_tint
    } -result {offline {{conn <State> -state offline}} {{conn <State> -state offline}} {} {} {{no network}}}

test conn-offline-after-an-error-interrupts-once {the conn_error already told the modules; offline does not tell them again} \
    {*}$common \
    -body {
        set ::_tint {}
        c configure -autoreconnect 1 -oninterrupted {apply {{msg} {lappend ::_tint $msg}}}
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {resolving h: no route}}
        mocksession::event [h] {type state state offline}
        list [c state] $::_tint
    } -result {offline {{resolving h: no route}}}

test conn-features-from-ready {ready carries the server's features; they are emitted and readable until the stream ends} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/res resumed 0 \
            features {urn:ietf:params:xml:ns:xmpp-bind urn:xmpp:sm:3 urn:xmpp:csi:0}}
        set during [list [c features] [c csi_supported] [emitted <Features> -features]]
        mocksession::event [h] {type state state waiting}
        list {*}$during [c features] [c csi_supported]
    } -result {{urn:ietf:params:xml:ns:xmpp-bind urn:xmpp:sm:3 urn:xmpp:csi:0} 1 {{urn:ietf:params:xml:ns:xmpp-bind urn:xmpp:sm:3 urn:xmpp:csi:0}} {} 0}

test conn-features-absent-is-none {a ready without features (an older extension) reads as none} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c features] [c csi_supported] [emitted <Features> -features]
    } -result {{} 0 {{}}}

# -- the bound JID ------------------------------------------------------------
#
# bound_jid and conn <Bound>: the full JID of the current stream's session,
# set at every ready (whatever resource the server bound, kept by a resume),
# "" from the moment the stream goes. The session's side, the JID a ready
# carries for a bind, a Bind 2 bind and a resume, is test_session_bind.tcl's
# and test_session_sm.tcl's.

test conn-bound-jid-empty-before-ready {no stream yet: bound_jid is "", and nothing is said} \
    {*}$common \
    -body {
        set a [c bound_jid]
        c connect
        mocksession::event [h] {type state state authenticating}
        mocksession::event [h] {type state state binding}
        list $a [c bound_jid] [emitted <Bound> -jid]
    } -result {{} {} {}}

test conn-bound-jid-fresh-bind {a fresh ready: bound_jid is the JID it carries, said once as conn <Bound>} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        list [c bound_jid] [emitted <Bound> -jid]
    } -result {user@test.example.com/res user@test.example.com/res}

test conn-bound-jid-server-chosen-resource {a Bind 2 server that binds another resource than the one asked for: bound_jid is the server's, not -resource} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/srv-7f3a resumed 0 inline {urn:xmpp:sm:3}}
        list [c cget -resource] [c bound_jid] [emitted <Bound> -jid]
    } -result {res user@test.example.com/srv-7f3a user@test.example.com/srv-7f3a}

test conn-bound-jid-cleared-when-the-stream-goes {waiting, offline, suspended and disconnected each clear it, said once as "" before the <State>} \
    {*}$common \
    -body {
        set out {}
        foreach how {waiting offline suspend close} {
            set ::_temitted {}
            c connect
            drive_to_ready
            switch -- $how {
                suspend { c suspend }
                close { c close }
                default { mocksession::event [h] [list type state state $how] }
            }
            set seq [lmap ev $::_temitted {
                if {[lindex $ev 1] ni {<Bound> <State>}} continue
                list [lindex $ev 1] [lindex $ev 3]
            }]
            lappend out [c bound_jid] [lrange $seq end-1 end]
            # A second state with no stream says nothing more.
            mocksession::event [h] {type state state connecting}
            lappend out [llength [emitted <Bound> -jid]]
            c close
        }
        set out
    } -result {{} {{<Bound> {}} {<State> waiting}} 2 {} {{<Bound> {}} {<State> offline}} 2 {} {{<Bound> {}} {<State> suspended}} 2 {} {{<Bound> {}} {<State> disconnected}} 2}

test conn-bound-jid-resume-keeps-it {a resume's ready carries the JID bound before; bound_jid is it again, said again} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/srv-1 resumed 0}
        mocksession::event [h] {type conn_error reason {connection reset}}
        mocksession::event [h] {type state state waiting}
        set gap [c bound_jid]
        mocksession::event [h] {type state state connecting}
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/srv-1 resumed 1}
        list $gap [c bound_jid] [emitted <Bound> -jid] $_tready
    } -result {{} user@test.example.com/srv-1 {user@test.example.com/srv-1 {} user@test.example.com/srv-1} {0 1}}

test conn-bound-jid-reconnect-changes-it {a reconnect that binds afresh (the resume refused, or a new connect) takes the new JID} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/srv-1 resumed 0}
        c close
        c connect
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/srv-2 resumed 0}
        list [c bound_jid] [c cget -bound-jid] [emitted <Bound> -jid]
    } -result {user@test.example.com/srv-2 user@test.example.com/srv-2 {user@test.example.com/srv-1 {} user@test.example.com/srv-2}}

test conn-bound-jid-option-outlives-the-stream {-bound-jid, which the modules address from, keeps the last JID while the stream is down; bound_jid does not} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        drive_to_ready
        mocksession::event [h] {type state state waiting}
        list [c cget -bound-jid] [c bound_jid]
    } -result {user@test.example.com/res {}}

test conn-bound-jid-wire-form {the wire's request form: -acc is taken, -command gets the answer} \
    {*}$common \
    -body {
        set ::_tans {}
        c connect
        drive_to_ready
        set r [c bound_jid -acc user@test.example.com -command {lappend ::_tans}]
        list $r $::_tans
    } -result {{} user@test.example.com/res}

test conn-bound-jid-pull {pull -event <Bound> re-sends the current JID, "" with no stream} \
    {*}$common \
    -body {
        c pull -acc user@test.example.com -event <Bound>
        c connect
        drive_to_ready
        c pull -acc user@test.example.com -event <Bound>
        emitted <Bound> -jid
    } -result {{} user@test.example.com/res user@test.example.com/res}

test conn-session-since-moves-at-a-fresh-bind-alone \
    {session_since and conn <Bound>'s -session_since are 0 with no stream, a resume's are the bind's, also where connected_since moved, and a fresh bind to the same JID gives new ones} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        set out [c session_since]
        c connect
        drive_to_ready
        set bound [c session_since]
        set since [c connected_since]
        mocksession::event [h] {type state state waiting}
        lappend out [c session_since]
        after 5
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/res resumed 1}
        lappend out [expr {[c session_since] == $bound}] [expr {[c connected_since] > $since}]
        c pull -acc user@test.example.com -event <Bound>
        mocksession::event [h] {type state state waiting}
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/res resumed 0}
        lappend out [expr {[c session_since] > $bound}]
        set told [emitted <Bound> -session_since]
        lappend out [lmap t $told { expr {$t == 0 ? 0 : $t == $bound ? "bind" : $t == [c session_since] ? "new" : "?"} }]
    } -result {0 0 1 1 1 {bind 0 bind bind 0 new}}

# -- XEP-0388 / XEP-0484: the device's id and its FAST token ------------------

test conn-device-options-reach-the-session {the user-agent id, device name, token and requested mechanism go to the session} \
    {*}$common \
    -body {
        c configure -user-agent-id 0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60 -device-name bench \
            -fast-token tok -fast-token-mechanism HT-SHA-256-NONE \
            -fast-request-mechanism HT-SHA-256-NONE
        c connect
        array set cfg [mocksession::config [h]]
        list $cfg(-user-agent-id) $cfg(-device-name) $cfg(-fast-token) \
            $cfg(-fast-token-mechanism) $cfg(-fast-request-mechanism)
    } -result {0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60 bench tok HT-SHA-256-NONE HT-SHA-256-NONE}

test conn-device-name-defaults-to-the-host {an unnamed device is called after the machine, never nothing} \
    {*}$common \
    -body {
        c connect
        set name [dict get [mocksession::config [h]] -device-name]
        list [expr {$name ne ""}] [dict get [mocksession::config [h]] -fast-token]
    } -result {1 {}}

test conn-device-name-is-no-hostname-over-tor-i2p-or-a-proxy {an unnamed device on an account dialled through a proxy, or whose server, host or WebSocket is a .onion or .i2p name, is called libtacky, never after the machine; a name the host gives is kept (audit 2026-12-07 I5)} \
    {*}$common \
    -body {
        set out {}
        foreach opts {
            {-proxy {host 127.0.0.1 port 9050}}
            {-connect-host abcdefghijklmnop.onion}
            {-url ws://xmppserver.i2p/ws}
        } {
            c configure -proxy "" -connect-host "" -url "" {*}$opts
            c connect
            lappend out [dict get [mocksession::config [h]] -device-name]
            c close
        }
        c configure -proxy {host 127.0.0.1 port 9050} -connect-host "" -url "" -device-name Desk
        c connect
        lappend out [dict get [mocksession::config [h]] -device-name]
    } -result {libtacky libtacky libtacky Desk}

# -- XEP-0493: an OAuth token, and the dial that discovers where to get one ---

test conn-oauth-options-reach-the-session {an OAuth token and a discovery dial go to the session, and neither is named when unset} \
    {*}$common \
    -body {
        c connect
        set before [dict keys [mocksession::config [h]]]
        c configure -oauth-token bearer1 -oauth-discover 1
        c connect
        array set cfg [mocksession::config [h]]
        list [expr {"-oauth-token" in $before}] [expr {"-oauth-discover" in $before}] \
            $cfg(-oauth-token) $cfg(-oauth-discover)
    } -result {0 0 bearer1 1}

test conn-oauth-discovery-reports-and-ends-quietly {oauth_discovery calls -onoauthdiscovery with the URL and scope, and the discovery dial's closing auth error is no failure} \
    {*}$common \
    -body {
        set ::_tdisc {}
        c configure -oauth-discover 1 \
            -onoauthdiscovery {apply {{url scope} {lappend ::_tdisc $url $scope}}}
        c connect
        mocksession::event [h] {type oauth_discovery url https://auth.example/.well-known/oauth-authorization-server scope {xmpp openid}}
        mocksession::event [h] {type auth_error reason {authentication failed: OAuth discovery complete: the server answered not-authorized} condition not-authorized}
        list $::_tdisc $_tauth_err [emitted <AuthError> -message]
    } -result {{https://auth.example/.well-known/oauth-authorization-server {xmpp openid}} {} {}}

test conn-oauth-discovery-message-fails-an-ordinary-dial {the same auth error on a dial that is not a discovery is a failure as any other} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: OAuth discovery complete: the server answered not-authorized} condition not-authorized}
        list $_tauth_err [emitted <AuthError> -message]
    } -result {{{authentication failed: OAuth discovery complete: the server answered not-authorized}} {{authentication failed: OAuth discovery complete: the server answered not-authorized}}}

test conn-oauth-token-rejected-forgets-the-token {oauth_token_rejected drops the token, so the next connect presents none, and calls -onoauthtokenrejected with the condition} \
    {*}$common \
    -body {
        set ::_trej {}
        c configure -oauth-token bearer1 \
            -onoauthtokenrejected {apply {{condition} {lappend ::_trej $condition}}}
        c connect
        mocksession::event [h] {type oauth_token_rejected condition invalid-token}
        c connect
        list $::_trej [c cget -oauth-token] [dict exists [mocksession::config [h]] -oauth-token]
    } -result {invalid-token {} 0}

test conn-fast-token-is-kept-and-reported {a fast_token event reaches -onfasttoken and the next connect presents it} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        mocksession::event [h] {type fast_token token t1 mechanism HT-SHA-256-EXPR expiry 2027-01-01T00:00:00Z}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        list $_tfast $cfg(-fast-token) $cfg(-fast-token-mechanism)
    } -result {{{t1 HT-SHA-256-EXPR 2027-01-01T00:00:00Z}} t1 HT-SHA-256-EXPR}

test conn-fast-token-without-expiry {a token the server put no expiry on reports an empty one} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type fast_token token t2 mechanism HT-SHA-256-NONE expiry {}}
        set _tfast
    } -result {{t2 HT-SHA-256-NONE {}}}

test conn-fast-token-is-acknowledged-once-stored {the session hears a token is stored only after -onfasttoken has returned} \
    {*}$common \
    -body {
        c configure -onfasttoken {apply {{token mech expiry} {
            lappend ::_tfast [list $token [mocksession::stored [mocksession::last]]]
        }}}
        c connect
        mocksession::event [h] {type fast_token token t1 mechanism HT-SHA-256-NONE expiry {}}
        list $_tfast [mocksession::stored [h]] [c cget -fast-token]
    } -result {{{t1 {}}} t1 t1}

test conn-fast-token-not-stored-is-not-acknowledged {a token -onfasttoken could not store is neither handed to the session nor kept in the options} \
    {*}$common \
    -body {
        c configure -fast-token old -fast-token-mechanism HT-SHA-256-NONE \
            -onfasttoken {apply {{token mech expiry} {error "disk full"}}}
        c connect
        mocksession::event [h] {type fast_token token t1 mechanism HT-SHA-256-NONE expiry {}}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        list [mocksession::stored [h]] $cfg(-fast-token)
    } -result {{} old}

test conn-fast-token-without-a-store-is-acknowledged {with no -onfasttoken the options are the store, and the session is told at once} \
    {*}$common \
    -body {
        c configure -onfasttoken ""
        c connect
        mocksession::event [h] {type fast_token token t1 mechanism HT-SHA-256-NONE expiry {}}
        list [mocksession::stored [h]] [c cget -fast-token]
    } -result {t1 t1}

test conn-fast-token-used-names-the-token {a count reported for a token no longer held goes to -onfasttokenused with that token and leaves the options' count alone} \
    {*}$common \
    -body {
        c configure -fast-token new -fast-token-mechanism HT-SHA-256-NONE -fast-token-count 2
        c connect
        mocksession::event [h] {type fast_token_used count 5 token old}
        set a [list [c cget -fast-token-count] $_tfast_used]
        mocksession::event [h] {type fast_token_used count 3 token new}
        list $a [c cget -fast-token-count] $_tfast_used
    } -result {{2 {{old 5}}} 3 {{old 5} {new 3}}}

test conn-auth-error-says-relink {an auth error the session marks relink emits <AuthError> -relink 1, any other -relink 0} \
    {*}$common \
    -body {
        c configure -fast-token only -fast-token-mechanism HT-SHA-256-NONE -password ""
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized relink true}
        mocksession::event [h] {type auth_error reason {authentication failed: temporary-auth-failure} condition temporary-auth-failure relink false}
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
        list [emitted <AuthError> -relink] [c cget -fast-token]
    } -result {{1 0 0} only}

test conn-auth-error-says-token-unusable {the session's token-unusable (a linked device's token this server cannot take) is <AuthError> -code TOKEN_UNUSABLE, which no wrong password is} \
    {*}$common \
    -body {
        c configure -fast-token only -fast-token-mechanism HT-SHA-256-NONE -password ""
        c connect
        mocksession::event [h] {type auth_error reason {authentication failed: the server offers none} condition token-unusable relink 0}
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
        list [emitted <AuthError> -code] [c cget -fast-token]
    } -result {{TOKEN_UNUSABLE {}} only}

test conn-conn-error-says-token-unusable {the same on the resolver's WebSocket fallback, which the session retries, is <ConnError> -code TOKEN_UNUSABLE; any other <ConnError> has no code} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -fast-token only -fast-token-mechanism HT-SHA-256-NONE -password ""
        c connect
        mocksession::event [h] {type conn_error reason {cannot offer} condition token-unusable retry_in_ms 1000}
        mocksession::event [h] {type conn_error reason {connection reset} condition "" retry_in_ms 1000}
        lmap e $::_temitted { if {[lindex $e 1] ne "<ConnError>"} continue; lrange $e 2 end }
    } -result {{-message {cannot offer} -code TOKEN_UNUSABLE} {-message {connection reset}}}

test conn-auth-error-says-replaced {an auth error the session marks replaced (given up after streams that took this one's place) emits <AuthError> -replaced 1, any other -replaced 0 (RV26 H1)} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type auth_error reason {stream error: conflict; replaced by another session 3 times within 5 minutes: not reconnecting} condition conflict relink 0 replaced 1}
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized relink 0 replaced 0}
        mocksession::event [h] {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
        list [emitted <AuthError> -replaced] [llength $_tauth_err] $_tconflict
    } -result {{1 0 0} 3 0}

test conn-a-replaced-stream-asks-onreplaced-and-leaves-the-redial-to-the-session {the session's resource_replaced fires -onreplaced, and the resource the handler sets reaches the session at once, for the redial it makes itself: conn does not connect again (RV26 H1)} \
    {*}$common \
    -body {
        set ::_treplaced 0
        c configure -onreplaced {apply {{} { incr ::_treplaced; c configure -resource {res 2} }}}
        c connect
        drive_to_ready
        set before [llength [lsearch -all [mocksession::calls [h]] connect*]]
        mocksession::event [h] {type resource_replaced reason {stream error: conflict}}
        list $::_treplaced [dict get [mocksession::config [h]] -resource] \
            [expr {[llength [lsearch -all [mocksession::calls [h]] connect*]] == $before}]
    } -result {1 {res 2} 1}

test conn-a-new-password-reaches-the-sessions-own-redial {a password set on a connected account signed in by its token is the session's at once, for the redial it makes itself; the live stream is left alone} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -fast-token only -fast-token-mechanism HT-SHA-256-NONE -password ""
        c connect
        drive_to_ready
        set was [dict get [mocksession::config [h]] -password]
        set before [llength [lsearch -all [mocksession::calls [h]] connect*]]
        c configure -password {new one}
        set now [mocksession::config [h]]
        list $was [dict get $now -password] [dict get $now -fast-token] [c state] \
            [expr {[llength [lsearch -all [mocksession::calls [h]] connect*]] == $before}]
    } -result {{} {new one} only connected 1}

test conn-fast-token-rejected-is-forgotten {a fast_token_rejected event clears the token and reaches -onfasttokenrejected} \
    {*}$common \
    -body {
        c configure -fast-token old -fast-token-mechanism HT-SHA-256-NONE
        c connect
        mocksession::event [h] {type fast_token_rejected condition not-authorized}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        list $_tfast_rejected $cfg(-fast-token) $cfg(-fast-token-mechanism)
    } -result {not-authorized {} {}}

test conn-fast-token-rejected-names-the-token {a refusal of a token no longer held leaves the newer one} \
    {*}$common \
    -body {
        c configure -fast-token old -fast-token-mechanism HT-SHA-256-NONE
        c connect
        mocksession::event [h] {type fast_token token new mechanism HT-SHA-256-NONE expiry {}}
        mocksession::event [h] {type fast_token_rejected condition not-authorized token old}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        list $_tfast_rejected $cfg(-fast-token) $cfg(-fast-token-mechanism)
    } -result {not-authorized new HT-SHA-256-NONE}

test conn-fast-token-count-expiry-and-invalidate-reach-the-session {the token's count, expiry and invalidate go to the session, and follow the events} \
    {*}$common \
    -body {
        c configure -fast-token tok -fast-token-mechanism HT-SHA-256-NONE \
            -fast-token-count 4 -fast-token-expiry 2036-01-01T00:00:00Z -fast-token-invalidate 1
        c connect
        array set cfg [mocksession::config [h]]
        set first [list $cfg(-fast-token-count) $cfg(-fast-token-expiry) $cfg(-fast-token-invalidate)]
        mocksession::event [h] {type fast_token_used count 5}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        set used [list $cfg(-fast-token-count) $cfg(-fast-token-invalidate) $_tfast_used]
        mocksession::event [h] {type fast_token token t2 mechanism HT-SHA-256-NONE expiry 2037-01-01T00:00:00Z}
        c close
        c connect
        array set cfg [mocksession::config [h]]
        list $first $used [list $cfg(-fast-token) $cfg(-fast-token-count) $cfg(-fast-token-expiry)]
    } -result {{4 2036-01-01T00:00:00Z 1} {5 0 {{tok 5}}} {t2 0 2037-01-01T00:00:00Z}}

test conn-inline-from-ready {ready carries what Bind 2 enabled inline; it is readable until the stream ends} \
    {*}$common \
    -body {
        c connect
        set before [c inline]
        mocksession::event [h] {type state state connected}
        mocksession::event [h] {type ready jid user@test.example.com/res resumed 0 \
            features {urn:xmpp:sm:3} inline {urn:xmpp:sm:3 urn:xmpp:carbons:2}}
        set during [c inline]
        mocksession::event [h] {type state state waiting}
        list $before $during [c inline]
    } -result {{} {urn:xmpp:sm:3 urn:xmpp:carbons:2} {}}

test conn-inline-absent-is-none {a ready without inline (the RFC 6120 path, or an older extension) reads as none} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c inline
    } -result {}

test conn-suspended-destructor-is-not-polite {destroying a suspended conn does not close the session it left for the server} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        c suspend
        c destroy
        list [lsearch -exact [mocksession::lastcalls] close] [lindex [mocksession::lastcalls] end]
    } -result {-1 destroy}

# -- pull ------------------------------------------------------------------------

test conn-pull-state {pull -event <State> re-emits the state as it stands} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set ::_temitted {}
        c pull -event <State>
        set ::_temitted
    } -result {{conn <State> -state connected}}

test conn-pull-connerror {pull -event <ConnError> re-emits the standing error} \
    {*}$common \
    -body {
        c connect
        mocksession::event [h] {type disconnected reason {read failed}}
        set ::_temitted {}
        c pull -event <ConnError>
        set ::_temitted
    } -result {{conn <ConnError> -message {read failed}}}

test conn-connected-clears-error {reaching connected clears the standing error} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        mocksession::event [h] {type conn_error reason {lost}}
        drive_to_ready
        set ::_temitted {}
        c pull -event <ConnError>
        set ::_temitted
    } -result {}

test conn-pull-rejects-autherror {pull -event <AuthError> errors} \
    {*}$common \
    -body {
        catch {c pull -event <AuthError>} err
        set err
    } -result {conn pull: event <AuthError> is not pullable}

# -- logging -----------------------------------------------------------------------

proc conn_capture_log {} {
    set ::_tlog {}
    jlog setLevel ::c verbose
    jlog configure -logproc {apply {{rec} {lappend ::_tlog $rec}}}
}

proc conn_logged {level} {
    set out {}
    foreach rec $::_tlog {
        if {[dict get $rec -level] eq $level} {
            lappend out [dict get $rec -text]
        }
    }
    return $out
}

test conn-connect-logs-endpoint {connect records what it dialled} \
    {*}$common \
    -body {
        conn_capture_log
        c connect
        conn_logged info
    } -result {{connecting to test.example.com:5222}}

test conn-transport-error-logs {a transport error names the endpoint and the reason} \
    {*}$common \
    -body {
        c connect
        conn_capture_log
        mocksession::event [h] {type disconnected reason {Connect failed: connection refused}}
        conn_logged warning
    } -result {{test.example.com:5222: Connect failed: connection refused}}

test conn-reconnect-logs-backoff {a scheduled reconnect records its attempt and delay beside the error} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        conn_capture_log
        mocksession::event [h] {type conn_error reason {read failed}}
        mocksession::event [h] {type state state waiting}
        conn_logged warning
    } -result {{test.example.com:5222: read failed} {reconnect attempt 1 in 1000ms}}

test conn-auth-error-logs {an auth failure logs at error level} \
    {*}$common \
    -body {
        c connect
        conn_capture_log
        mocksession::event [h] {type auth_error reason {SASL authentication failed} condition not-authorized}
        conn_logged error
    } -result {{SASL authentication failed}}

# The stanza dumps at the most verbose level, into the --debug-file a host
# names: a message that carries an aesgcm:// URL in the clear (a peer's,
# or one replayed from an archive) is dumped in and out without the URL's
# key, in the file and in what `log read` hands the host.
test conn-stanza-dumps-carry-no-aesgcm-key {a stanza in or out with an aesgcm:// URL is dumped to the debug file without its fragment} \
    {*}$common \
    -body {
        set frag [string repeat 0a 12][string repeat 1b 32]
        set path [file join [temporaryDirectory] conn-aesgcm.log]
        file delete -force $path
        set saved [jlog cget -defaultlevel]
        jlog configureDebug -debug-level verbose -debug-file $path
        try {
            c connect
            mocksession::event [h] {type state state connected}
            mocksession::event [h] [list type stanza h 1 node [j message \
                -from romeo@montague.lit/garden -to user@test.example.com/res -type chat {
                    j body -body "aesgcm://up.example/in.png#$frag"
                }]]
            c writeStanza [j message -to romeo@montague.lit -type chat {
                j body -body "aesgcm://up.example/out.png#$frag"
                j x -ns jabber:x:oob { j url -body "aesgcm://up.example/out.png#$frag" }
            }]
            set fh [open $path r]; set text [read $fh]; close $fh
            list [regexp $frag $text] [regexp $frag [dict get [jlog read] text]] \
                [regexp {stanza in\n<message[^\n]*aesgcm://up.example/in.png#<redacted>} $text] \
                [regexp {stanza out\n<message[^\n]*aesgcm://up.example/out.png#<redacted>} $text]
        } finally {
            jlog configure -defaultlevel $saved
            jlog set_file -path ""
            file delete -force $path
        }
    } -result {0 0 1 1}

# -- bareconn --------------------------------------------------------------------

set bare {
    -setup {
        mocksession::install
        set _bready 0
        set _bstanzas {}
        set _bdisconnect {}
        jlog configure -logproc {apply {{msg} {}}}
        bareconn b \
            -onready      {apply {{} {incr ::_bready}}} \
            -onstanza     {apply {{stanza} {lappend ::_bstanzas $stanza}}} \
            -ondisconnect {apply {{message} {lappend ::_bdisconnect $message}}}
    }
    -cleanup {
        catch {b destroy}
        jlog configure -logproc ""
        mocksession::uninstall
    }
}

test bareconn-connect-is-bare-mode {connect configures a bare stream to the host} \
    {*}$bare \
    -body {
        b connect example.com 5222
        array set cfg [mocksession::config [h]]
        list [b state] $cfg(-domain) $cfg(-port) $cfg(-mode) [mocksession::calls [h]]
    } -result {connecting example.com 5222 bare {configure connect}}

test bareconn-connect-host-dials-elsewhere {a bare stream to the domain can dial another host} \
    {*}$bare \
    -body {
        b configure -connect-host 127.0.0.1
        b connect example.com 5222
        array set cfg [mocksession::config [h]]
        list $cfg(-domain) $cfg(-host) $cfg(-mode)
    } -result {example.com 127.0.0.1 bare}

test bareconn-url-dials-a-websocket {a bare stream can go over a WebSocket too} \
    {*}$bare \
    -body {
        b configure -url wss://example.com/xmpp-websocket
        b connect example.com 5222
        set ep [mocksession::config [h]]
        list [dict get $ep -domain] [dict get $ep -url] [dict exists $ep -host] [dict get $ep -mode]
    } -result {example.com wss://example.com/xmpp-websocket 0 bare}

test bareconn-ready-and-features {ready fires -onready; the features follow as a stanza and are handled} \
    {*}$bare \
    -body {
        b connect example.com 5222
        mocksession::event [h] {type ready jid {} resumed 0}
        mocksession::event [h] [list type stanza h 0 node [j features {j register -ns http://jabber.org/features/iq-register}]]
        list [b isReady] $_bready [dict get [lindex $_bstanzas 0] tag] [mocksession::handled [h]]
    } -result {1 1 features 0}

test bareconn-write-and-disconnect {writeStanza queues; a failure fires -ondisconnect} \
    {*}$bare \
    -body {
        b connect example.com 5222
        b writeStanza [j iq -id r1]
        mocksession::event [h] {type disconnected reason {gone}}
        list [xsearch [lindex [mocksession::sent [h]] 0] -get @id] $_bdisconnect [b state]
    } -result {r1 gone disconnected}


# -- the reconnect wait, for a client's countdown ------------------------------------

# The argument dicts of every <State> emit whose -state is $state.
proc state_emits {state} {
    set out {}
    foreach ev $::_temitted {
        if {[lindex $ev 1] eq "<State>" && [dict get [lrange $ev 2 end] -state] eq $state} {
            lappend out [lrange $ev 2 end]
        }
    }
    return $out
}

test conn-waiting-carries-the-sessions-wait {the waiting <State> carries the wait conn_error announced and the attempt count} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {connection reset} retry_in_ms 2000}
        mocksession::event [h] {type state state waiting}
        set w [lindex [state_emits waiting] 0]
        list [dict get $w -retry_in] [dict get $w -attempt]
    } -result {2000 1}

test conn-waiting-mirrors-backoff-without-the-sessions-wait {an extension that announces no wait gets -backoff's entry for the attempt} \
    {*}$common \
    -body {
        c configure -autoreconnect 1 -backoff {700 1500}
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {connection reset}}
        mocksession::event [h] {type state state waiting}
        mocksession::event [h] {type state state connecting}
        mocksession::event [h] {type conn_error reason {connection reset}}
        mocksession::event [h] {type state state waiting}
        lmap w [state_emits waiting] {dict get $w -retry_in}
    } -result {700 1500}

test conn-pull-state-resends-the-remaining-wait {pull -event <State> while waiting re-sends -retry_in reduced by the time waited, and -attempt} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {connection reset} retry_in_ms 5000}
        mocksession::event [h] {type state state waiting}
        set ::_temitted {}
        c pull -event <State>
        set w [lindex [state_emits waiting] 0]
        set left [dict get $w -retry_in]
        list [expr {$left > 0 && $left <= 5000}] [dict get $w -attempt]
    } -result {1 1}

test conn-pull-state-outside-waiting-carries-no-wait {pull -event <State> in any other state carries only the state} \
    {*}$common \
    -body {
        c connect
        drive_to_ready
        set ::_temitted {}
        c pull -event <State>
        lindex $::_temitted 0
    } -result {conn <State> -state connected}

test conn-leaving-waiting-forgets-the-wait {a state after waiting emits without the wait fields} \
    {*}$common \
    -body {
        c configure -autoreconnect 1
        c connect
        drive_to_ready
        mocksession::event [h] {type conn_error reason {connection reset} retry_in_ms 2000}
        mocksession::event [h] {type state state waiting}
        set ::_temitted {}
        mocksession::event [h] {type state state connecting}
        lindex $::_temitted 0
    } -result {conn <State> -state connecting}

# -- the session's own log lines -------------------------------------------------------

test conn-log-event-is-filed-under-the-session {a log event is written through jlog at its level, under ::tacky::xmpp::session, with the endpoint in front} \
    {*}$common \
    -body {
        c connect
        conn_capture_log
        jlog setLevel ::tacky::xmpp::session verbose
        mocksession::event [h] {type log level verbose text {tcp 192.0.2.1:5222: connected in 3ms}}
        mocksession::event [h] {type log level info text {connected to starttls test.example.com:5222}}
        set got [list [conn_logged verbose] [conn_logged info]]
        jlog setLevel ::tacky::xmpp::session warning
        set got
    } -result {{{test.example.com:5222: tcp 192.0.2.1:5222: connected in 3ms}} {{test.example.com:5222: connected to starttls test.example.com:5222}}}

test conn-log-event-obeys-jlogs-level {a log line under jlog's level for ::tacky::xmpp::session is dropped} \
    {*}$common \
    -body {
        c connect
        conn_capture_log
        jlog setLevel ::tacky::xmpp::session warning
        mocksession::event [h] {type log level verbose text {tcp 192.0.2.1:5222: connected in 3ms}}
        mocksession::event [h] {type log level warning text {something worth a warning}}
        list [conn_logged verbose] [conn_logged warning]
    } -result {{} {{test.example.com:5222: something worth a warning}}}

test conn-close-tells-onclosed {close says so through -onclosed, and -ondisconnect keeps meaning a failure} \
    {*}$common \
    -body {
        set ::_tclosed 0
        c configure -onclosed {apply {{} {incr ::_tclosed}}}
        c connect
        drive_to_ready
        c close
        mocksession::event [h] {type state state disconnected}
        c close
        list $::_tclosed $_tdisconnect
    } -result {1 {}}

test conn-suspend-tells-onsuspended {a suspend the session took is told through -onsuspended; one with nothing to suspend is not} \
    {*}$common \
    -body {
        set ::_tsusp 0
        c configure -onsuspended {apply {{} {incr ::_tsusp}}}
        c suspend
        c connect
        drive_to_ready
        c suspend
        c suspend
        set ::_tsusp
    } -result {1}
