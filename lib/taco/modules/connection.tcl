# connection.tcl - the Tcl face of the connection layer.
#
# Since Phase 2 (ROBOTS.md §7.3) the connection is tacky-xmpp's:
# Rust owns the socket, TLS, the XML stream, SASL, binding, XEP-0198
# (counters, acks gated on storage durability, resumption and replay), the
# connect watchdog, the reconnect schedule and the unified state machine.
# Since 2026-09-29 (ARCHITECTURE.md §8.5 step 2) it is reached through the
# core: a session is an XMPP account on a tacky::core handle (the
# `tackycore` extension over tacky-core), driven with the frames of
# ARCHITECTURE.md §2.1 for the module `core` -- account.add, .configure,
# .connect, .close, .suspend, network.*, send, handled, status -- and its
# events come back as ["event","core",Name,{acc ...}]. Nothing here opens a
# socket, parses XML, keeps SM state or schedules a retry. What is left is
# the outward surface the other modules were written against -- the options
# and callbacks below -- mapped onto the session's events, plus the log
# lines and `emit`s the UI listens for.
#
# The mapping itself is the `tacky::session` namespace below: one handle
# per session (an account on a core), the commands the conn types call on
# it, and each core event turned into the event dict they read ({type state
# state S}, {type stanza h N node NODE}, ...). A taco keeps one core for
# its accounts (-core); a session given none shares the interpreter's.
#
#   bareconn   A pre-authentication stream: TLS if the server offers it, then
#              the server's <features/> and everything after it are handed
#              over as stanzas. XEP-0077 in-band registration's shape.
#
#   conn       Full client session: authentication, binding, stream
#              management, auto-reconnect with exponential backoff.
#
# Common options:
#   -onready               Transport ready (bareconn) / session ready (conn)
#   -ondisconnect cmd      Called with message string on transport error/EOF
#   -onstanza cmd          Called with each stanza dict
#   -ondebugstanza cmd     Debug tap: {*}$cmd in|out $stanza
#
# Common methods:
#   connect ...            Start connecting (bareconn: host port; conn: none)
#   close                  Tear down; conn also stops retrying
#   suspend                conn only: drop the socket with NO footer and stop
#                          retrying, so the server hibernates the XEP-0198
#                          session and `resume` picks it up; for a host the OS
#                          is about to freeze (a phone going to the background).
#                          Returns 1 when there was a connection to suspend.
#   resume                 conn only: connect again -- a resume when a session
#                          is held, a fresh bind otherwise
#   network_changed        conn only: the host's network changed; a waiting
#                          reconnect dials now, a connected stream is probed
#                          and replaced if silent. Returns 1 when anything
#                          was done
#   set_active 0|1          conn only: XEP-0352, whether the user is looking;
#                          sent when the server offers urn:xmpp:csi:0, on this
#                          connection and every later one
#   set_online 0|1          conn only: whether the host has a network at all
#                          (LIVENESS.md §9). 0: a waiting reconnect or a dial
#                          under way becomes `offline` (the session held, no
#                          <ConnError>, no attempt counted) and a connected
#                          stream is probed; 1: an offline or waiting session
#                          dials at once. Returns 1 when anything was done
#   features               conn only: the namespaces the server's post-auth
#                          <stream:features/> offered on the current session
#                          ({} before ready) as Ready carried them -- over
#                          SASL2 + Bind 2, the bind's inline features;
#                          `csi_supported` is the one test of them a module
#                          asks for, and also sees features the server sent
#                          after Ready (through `status`)
#   isReady                True when stanzas may be sent
#   status                 conn only: the session's status dict (sm_enabled,
#                          encrypted, resumable, unacked, ..., and `link`: the
#                          transport and negotiation of the current connection,
#                          tacky-xmpp's LinkInfo), {} before connect
#   connected_since        conn only: when the current stream became ready
#                          (clock milliseconds), 0 when it is not
#   console 0|1            conn only: the XML console. While on, every element
#                          the session writes or reads goes to -onconsole as
#                          {*}$cmd in|out $xml $bytes, credentials redacted and
#                          the text bounded by the session (tacky-xmpp's
#                          console.rs); remembered across connections, off
#                          at start. Turned on, it answers the backlog: the
#                          elements the session kept before (console_backlog),
#                          oldest first, {dir xml bytes ts} each (ts clock
#                          milliseconds); off, {}
#   console_backlog N      conn only: keep the last N elements written or
#                          read (CONSOLE_BACKLOG_BYTES of text at most) in
#                          the session's memory, console on or off, for the
#                          next `console 1`; 0 (the default) keeps nothing
#                          and drops what was kept. Answers N. Remembered
#                          across connections; never stored, never logged
#   writeStanza stanza     Queue a stanza dict
#   state                  Current connection state
#
# Common options, continued:
#   -url wss://...         An RFC 7395 WebSocket endpoint. When set it is what
#                          is dialled and -port/-connect-host are ignored; the
#                          host stays the XMPP domain. "" (default) dials TCP.
#                          The browser client can only connect this way.
#
# conn-only options:
#   -host                  The XMPP domain: the stream's `to`, and what the
#                          certificate must name
#   -connect-host, -port, -tls   Where to dial for it, when someone said:
#                          -connect-host in place of the domain; -port
#                          (default "" = 5222, or 5223 under -tls direct);
#                          -tls starttls (default) or direct (XEP-0368, TLS
#                          from the first byte). With none of the three set
#                          and no -url, the session looks the domain's SRV
#                          records up (RFC 6120 §3.2.1) and falls back to
#                          the domain on 5222.
#   -username, -password   SASL credentials (SCRAM; PLAIN only under TLS)
#   -resource              Requested resource for binding
#   -onbound cmd           Called after a fresh bind, before -onready
#   -onautherror cmd       Called with message on SASL/bind failure
#   -onresourceconflict cmd  Called instead when the bind fails with <conflict/>
#   -autoreconnect bool    Retry transport failures with backoff (default off)
#   -connect-timeout ms    Give up a dial that goes nowhere (default 20000)
#   -ack-timeout ms        Give up a stream whose <r/> behind a sent stanza
#                          goes unanswered this long (default 60000)
#   -probe-grace ms        How long a probe <r/> -- a network change, a clock
#                          jump, the idle keepalive -- waits for its <a/>
#                          before the link is dead (default 1000)
#   -resume-timeout ms     How long a redial with a resume id may take to
#                          reach <resumed/>; past it the id is dropped and
#                          the next dial binds afresh, at once (default 5000)
#   -ping-interval ms      The idle keepalive: nothing read for this long and
#                          a probe <r/> goes out (default 90000; 0 disables)
#                          The four are LIVENESS.md §3's.
#   -oninterrupted cmd     Called with the message on every transport failure
#                          the session retries by itself (a conn_error, or a
#                          `waiting` state), i.e. the interruptions
#                          -ondisconnect never sees under -autoreconnect 1.
#                          Once per interruption.
#   -tls-ca paths          PEM files (a list; one is the usual case) whose
#                          certificates are trusted in addition to the
#                          machine's store: a private CA, or the certificate
#                          of a server a test just started. Never instead of
#                          the store; nothing here turns verification off.
#                          bareconn takes it too.
#   -tls-overrides list    conn and bareconn: the certificates the user accepted
#                          although they do not verify (CERTPIN), a list of
#                          dicts {host H ?sha256 S? ?ignore_until SECONDS?}:
#                          the pin of one exact leaf, and/or an exception
#                          until a moment (account.tcl keeps them per
#                          account). Consulted by the session only after the
#                          normal verification refused; the handshake
#                          signature is always checked. Read at each connect.
#                          bareconn takes the registration's (register.tcl).
#   -oncertificate cmd     conn and bareconn: called with the report dict when the
#                          session refused the server's certificate, just
#                          before the failure it caused: host reason sha256
#                          subject issuer not_before not_after detail
#   -core handle           The tacky::core handle (tacky::session::core_open) the
#                          session is an account on; "" shares the
#                          interpreter's. Read at the first connect.
#
#   $conn durable          The ack contract (docs/LOCALSTORE.md §4): the
#                          session defers the <a/> for every inbound stanza
#                          reported handled until the host says everything
#                          handed to it so far is on disk. This says it, for
#                          every account of the conn's core at once
#                          (tacky::core durable). The client calls it after
#                          each batch of inbound stanzas its modules have
#                          handled (client.tcl); nothing is acked without it.
#                          Nothing before the first connect.
#   -bound-jid             Full JID assigned by the server (read-only)
#   -emit cmd              Event callback: {*}$cmd conn <Event> ...
#   -user-agent-id uuid    XEP-0388: this device's id for this account, made
#                          once and kept (account.tcl user_agent_id). FAST
#                          tokens are issued per id, so it is never shared.
#   -software text         The client's name: XEP-0388 <software/> and the
#                          Bind 2 <tag/> (taco's -client-name).
#   -device-name text      XEP-0388 <device/>: what the user sees the session
#                          as in a session list; the hostname when ""
#   -fast-token t          XEP-0484: a token to sign in with, tried before
#   -fast-token-mechanism m   the password (which may then be ""), under the
#                          HT-SHA-256-* mechanism it was issued for. The
#                          session holds its own copy: a rotated token is
#                          what its automatic reconnects present once it is
#                          stored (below), and one refused as dead is
#                          dropped there when a password or an OAuth token
#                          stands behind it, so a redial never offers it
#                          again. Both options follow the events too
#                          (`fast_token` replaces them once -onfasttoken has
#                          stored the new one, `fast_token_rejected` clears
#                          them when they are the token that died), so the
#                          next `connect` hands the session the same token
#                          it holds. A token that is the account's only
#                          credential is never dropped: its refusal is an
#                          auth error with -relink 1.
#   -fast-token-count n    How many times the token was presented (XEP-0484
#                          count; "" for none): the next presentation sends
#                          one more. Follows `fast_token_used`.
#   -fast-token-expiry t   When the server said the token ends (XEP-0082);
#                          the session does not present it after that.
#   -fast-token-invalidate 0|1  Present the token once with invalidate='true'
#                          and ask for a replacement (a token thought
#                          leaked); cleared once it has gone out.
#   -fast-request-mechanism m  Ask for a new token under this mechanism and
#                          no other; for a token that leaves for another
#                          device (account.tcl link_device), which can only
#                          present HT-SHA-256-NONE. "" asks for the strongest.
#   -onfasttoken cmd       Called with token mechanism expiry when the server
#                          issues or rotates the token. It stores it; once
#                          it has returned without an error the session is
#                          told (tacky::session::fast_token_stored) and its
#                          own redials present the new token from then on --
#                          until then they present the one stored before,
#                          which the server still honours, so a process
#                          killed in between keeps a token that works. One
#                          that raises leaves the session on the old token.
#                          Without -onfasttoken the options are the store.
#   -onfasttokenrejected cmd  Called with the condition and the token when
#                          the token presented is dead and the session has
#                          dropped it: refused by the server while a
#                          password or an OAuth token stands behind it, or
#                          invalidated. Not for the account's only
#                          credential (that is <AuthError> -relink 1)
#   -onfasttokenused cmd   Called with the token and the count it was just
#                          presented with, for the host to store beside it
#   -oauth-token t         XEP-0493: an OAuth 2.0 access token (RFC 6750
#                          bearer) to sign in with by OAUTHBEARER (RFC 7628;
#                          X-OAUTH2 on ejabberd), tried after the FAST token
#                          and before the password, which may then be "".
#                          Cleared when `oauth_token_rejected` says it died.
#   -oauth-discover 0|1    Dial only to learn where the server's
#                          authorization server is: OAUTHBEARER with an empty
#                          token, whose failure (RFC 7628 §3.2.2) names the
#                          RFC 8414 metadata URL; `oauth_discovery` reports
#                          it, and the auth error the session then ends with
#                          ("...OAuth discovery complete...") is expected, so it
#                          reaches neither -onautherror nor <AuthError>
#                          (account.tcl oauth_begin).
#   -onoauthdiscovery cmd  Called with the metadata URL and the scope the
#                          server suggested ("" for none)
#   -onoauthtokenrejected cmd  Called with the condition when the server
#                          refused -oauth-token; the session falls back to
#                          the password when it has one
#   inline                 conn only: what XEP-0386 Bind 2 enabled inside the
#                          authentication on the current session
#                          (urn:xmpp:carbons:2, urn:xmpp:sm:3); {} on the
#                          RFC 6120 path, on a resume, and before ready. A
#                          module that enables something after ready checks
#                          here first, or enables it twice.
#
# conn states, as `state` returns them and `-emit conn <State>` reports them:
#   disconnected | connecting | authenticating | binding | connected | waiting
#   | suspended | offline
#
# `offline` is `waiting` for a host that said there is no network (set_online
# 0): nothing is counted down and nothing is counted, so it carries no
# -retry_in and no -attempt; the session dials when the host says the network
# is back, on `network_changed`, or on its own every minute. It is an
# interruption like `waiting` for -oninterrupted's purposes.
#
# conn emits, besides <State>: conn <ConnError> -message (a failure being
# retried), conn <Disconnected> -message (a final one), conn <AuthError>
# -message -relink (relink 1: the account's only credential, its FAST token,
# was refused as dead and kept -- the device needs linking again; 0 for any
# other refusal), conn <Features> -features (the server's post-auth feature
# namespaces, on every ready), and sm <Ack> -stanzas (the stanzas the server
# just acknowledged, which message.tcl turns into delivery status).
#
# A probe that goes unanswered, and a resume the server never answers, are
# redialled at once: the state goes to `connecting` straight from `connected`
# (the conn_error before it carries retry_in_ms 0), never through `waiting`.
#
# The `waiting` <State> carries two more fields for a client that wants to say
# "reconnecting in N s": -retry_in, the wait in ms the session announced with
# the conn_error before it (its backoff entry for this attempt), and -attempt,
# the count of consecutive failures. `pull -event <State>` re-sends them with
# -retry_in reduced by the time already waited, so a client attaching mid-wait
# counts down from the right number. A `network_changed` ends the wait at once
# and the next <State> is connecting.
#
# The session's own diagnostic lines (what it resolved, which address it
# dialled and why that failed, the TLS upgrade, the bind, the schedule) arrive
# as `Log` events and are filed with jlog under ::tacky::core (the core that
# runs the session; ::axs until 2026-09-29), prefixed with the endpoint, at the level the
# session gave them. jlog's level for ::tacky::core -- the default, so
# `--debug-level verbose` or the client's log-level setting -- is what
# decides how much of it is kept; nothing else has to be switched on.
#
# Usage:
#
#   conn create c \
#       -host example.com -port 5222 \
#       -connect-host 10.0.0.5 \          ;# optional: dial this instead of -host
#       -username alice -password secret \
#       -onready       {apply {{resumed} {puts "ready (resumed=$resumed)"}}} \
#       -ondisconnect  {apply {{msg} {puts "disconnected: $msg"}}} \
#       -onautherror   {apply {{msg} {puts "auth failed: $msg"}}} \
#       -autoreconnect 1
#   c connect

package require tackycore
package require json::write

# -- sessions on a core --------------------------------------------------------
#
#   tacky::session::core_open                -> core handle (tacky::core open)
#   tacky::session::core_close CORE          destroy it and every session on it
#   tacky::session::open -command CB ?-core CORE?   -> session handle
#   tacky::session::configure H ?-domain D ...?   the settings (tacky::core settings)
#   tacky::session::connect H | close H | destroy H
#   tacky::session::send H NODE | handled H N | durable H
#   tacky::session::suspend H | network_changed H      -> 0|1
#   tacky::session::active H 0|1 | online H 0|1         (online -> 0|1)
#   tacky::session::status H                 -> the session's status dict
#   tacky::session::fast_token_stored H T    the host has stored FAST token T
#                                            (a fast_token event's): the
#                                            session's redials may present it
#
# CB is called as {*}CB H EVENT, EVENT one of
#   {type state state S}  {type ready jid J resumed 0|1 features {..} inline {..}}
#   {type stanza h N node NODE}  {type acked stanzas {NODE ..} ops {..}}
#   {type conn_error reason R condition C retry_in_ms N}
#   {type disconnected reason R condition C}
#   {type auth_error reason R condition C relink 0|1}
#   {type log level L text T}
#   {type fast_token token T mechanism M expiry E}
#   {type fast_token_rejected condition C token T}  {type fast_token_used count N token T}
#   {type oauth_discovery url U scope S}  {type oauth_token_rejected condition C}
#   {type certificate_untrusted host H reason R sha256 S subject S issuer I
#         not_before N not_after N detail D}
# -- the core's State, Ready, Stanza, Acked, ConnError, Disconnected,
# AuthError, Log and the xmpp Event FastToken / FastTokenRejected / FastTokenUsed /
# OAuthDiscovery / OAuthTokenRejected / CertificateUntrusted, field for
# field. A core error reply raises with -errorcode {ATCL tackycore 1 ERROR};
# an unknown session handle with {ATCL tackycore -1 BAD_HANDLE}.
namespace eval ::tacky::session {
    variable N 0
    variable Seq 0
    # The interpreter's own core, for a session opened without one.
    variable Default ""
    # Per session handle: its core, its callback, its name as JSON.
    variable Core
    variable Cmd
    variable Accj
    array set Core {}
    array set Cmd {}
    array set Accj {}
}

proc ::tacky::session::core_open {} {
    return [tacky::core open -command ::tacky::session::OnFrame]
}

proc ::tacky::session::core_close {core} {
    variable Core
    variable Cmd
    variable Accj
    variable Default
    foreach h [array names Core] {
        if {$Core($h) eq $core} {
            unset Core($h) Cmd($h) Accj($h)
        }
    }
    if {$Default eq $core} { set Default "" }
    tacky::core destroy $core
}

proc ::tacky::session::Get {h} {
    variable Core
    if {![info exists Core($h)]} {
        return -code error -errorcode {ATCL tackycore -1 BAD_HANDLE} "no such session: $h"
    }
    return $Core($h)
}

# One request with a token; the result, or the core's error raised.
proc ::tacky::session::Call {core method argsJson} {
    variable Seq
    set tok [incr Seq]
    set reply [tacky::core call $core "\[\"core\",\"$method\",$argsJson,$tok\]"]
    if {$reply eq ""} {
        return -code error -errorcode {ATCL tackycore 1 ERROR} "core.$method: no reply"
    }
    set f [tacky::core decode $reply]
    if {[lindex $f 0] eq "result"} { return [lindex $f 2] }
    return -code error -errorcode {ATCL tackycore 1 ERROR} [lindex $f 2]
}

# A method whose args are the session's acc and `extra` (JSON members).
proc ::tacky::session::On {h method {extra ""}} {
    variable Accj
    set core [Get $h]
    set a "\{\"acc\":$Accj($h)"
    if {$extra ne ""} { append a ,$extra }
    append a "\}"
    return [Call $core $method $a]
}

proc ::tacky::session::open {args} {
    variable N
    variable Default
    variable Core
    variable Cmd
    variable Accj
    if {[llength $args] % 2} {
        return -code error -errorcode {ATCL tackycore 1 ARG} \
            "wrong # args: should be \"tacky::session::open -command prefix ?-core handle?\""
    }
    set command ""
    set core ""
    foreach {k v} $args {
        switch -- $k {
            -command { set command $v }
            -core    { set core $v }
            default {
                return -code error -errorcode {ATCL tackycore 1 ARG} "expected -command or -core"
            }
        }
    }
    if {$command eq ""} {
        return -code error -errorcode {ATCL tackycore 1 ARG} "-command is required"
    }
    if {$core eq ""} {
        if {$Default eq ""} { set Default [core_open] }
        set core $Default
    }
    set h tackysession[incr N]
    set accj [::json::write string $h]
    Call $core account.add "\{\"acc\":$accj,\"kind\":\"xmpp\"\}"
    set Core($h) $core
    set Cmd($h) $command
    set Accj($h) $accj
    return $h
}

proc ::tacky::session::configure {h args} {
    set cfg [tacky::core settings {*}$args]
    On $h account.configure "\"config\":$cfg"
    return
}

proc ::tacky::session::connect {h} { On $h account.connect; return }
proc ::tacky::session::close {h} { On $h account.close; return }

proc ::tacky::session::send {h node} {
    On $h send "\"node\":[tacky::core tree $node]"
    return
}

proc ::tacky::session::handled {h n} {
    if {![string is entier -strict $n] || $n < 0} {
        return -code error -errorcode {ATCL tackycore 1 ARG} "handled: expected a count, got \"$n\""
    }
    On $h handled "\"h\":$n"
    return
}

# Everything handed to the host so far is on disk: the core releases the
# deferred acks of every account on the session's core (LOCALSTORE.md §4).
proc ::tacky::session::durable {h} {
    tacky::core durable [Get $h]
    return
}

# The same for every core any open session sits on, once per core: the call
# a host that owns the receipt makes (the browser worker after a successful
# IndexedDB sync, LOCALSTORE.md §4) without reaching into this file's arrays.
proc ::tacky::session::durable_all {} {
    variable Core
    foreach core [lsort -unique [dict values [array get Core]]] {
        tacky::core durable $core
    }
    return
}

proc ::tacky::session::suspend {h} {
    return [expr {[dict get [On $h account.suspend] did] ? 1 : 0}]
}

proc ::tacky::session::network_changed {h} {
    return [expr {[dict get [On $h network.changed] did] ? 1 : 0}]
}

proc ::tacky::session::active {h on} {
    On $h network.active "\"active\":[expr {$on ? "true" : "false"}]"
    return
}

proc ::tacky::session::online {h on} {
    return [expr {[dict get [On $h network.online "\"online\":[expr {$on ? "true" : "false"}]"] did] ? 1 : 0}]
}

# The XML console on or off. Turned on, it answers what the session's
# backlog (console_ring) held before, oldest first, as a list of {dir xml
# bytes ts} dicts, taken in the same step as the console went on; off, {}.
proc ::tacky::session::console {h on} {
    return [dict get [On $h account.console "\"on\":[expr {$on ? "true" : "false"}]"] backlog]
}

# The console's backlog: the session keeps the last `count` elements it
# wrote or read, `bytes` bytes of their text at most (the core's 2 MiB when
# ""), redacted as the console's, in memory, whether the console is on or
# not. 0 keeps nothing and drops what was kept.
proc ::tacky::session::console_ring {h count {bytes ""}} {
    if {![string is entier -strict $count] || $count < 0} {
        return -code error -errorcode {ATCL tackycore 1 ARG} "console_ring: expected a count, got \"$count\""
    }
    set a "\"count\":$count"
    if {$bytes ne ""} {
        if {![string is entier -strict $bytes] || $bytes < 0} {
            return -code error -errorcode {ATCL tackycore 1 ARG} "console_ring: expected a byte count, got \"$bytes\""
        }
        append a ",\"bytes\":$bytes"
    }
    On $h account.console_ring $a
    return
}

# What the backlog holds, as `console` answers it; it keeps holding it.
proc ::tacky::session::console_backlog {h} {
    return [dict get [On $h account.console_backlog] backlog]
}

proc ::tacky::session::status {h} {
    return [dict get [On $h status] detail]
}

# The FAST token a `fast_token` event named is on disk (the core's
# account.credential_stored; tacky-xmpp's session docs, FAST tokens).
proc ::tacky::session::fast_token_stored {h token} {
    On $h account.credential_stored "\"token\":[::json::write string $token]"
    return
}

proc ::tacky::session::destroy {h} {
    variable Core
    variable Cmd
    variable Accj
    set core [Get $h]
    set accj $Accj($h)
    unset Core($h) Cmd($h) Accj($h)
    Call $core account.remove "\{\"acc\":$accj\}"
    return
}

# The core's frames, on the interpreter's thread (tackycore's delivery).
proc ::tacky::session::OnFrame {core frame} {
    variable Cmd
    set f [tacky::core decode $frame]
    if {[lindex $f 0] ne "event" || [lindex $f 1] ne "core"} return
    set a [lindex $f 3]
    if {![dict exists $a acc]} return
    set h [dict get $a acc]
    if {![info exists Cmd($h)]} return
    set a [dict remove $a acc]
    switch -- [lindex $f 2] {
        State        { set ev [dict create type state {*}$a] }
        Ready        { set ev [dict create type ready {*}$a] }
        Stanza       { set ev [dict create type stanza {*}$a] }
        Acked        { set ev [dict create type acked {*}$a] }
        ConnError    { set ev [dict create type conn_error {*}$a] }
        Disconnected { set ev [dict create type disconnected {*}$a] }
        AuthError    { set ev [dict create type auth_error {*}$a] }
        Log          { set ev [dict create type log {*}$a] }
        Event {
            switch -- [dict get $a module]/[dict get $a name] {
                xmpp/FastToken         { set ev [dict create type fast_token {*}[dict get $a args]] }
                xmpp/FastTokenRejected { set ev [dict create type fast_token_rejected {*}[dict get $a args]] }
                xmpp/FastTokenUsed     { set ev [dict create type fast_token_used {*}[dict get $a args]] }
                xmpp/OAuthDiscovery    { set ev [dict create type oauth_discovery {*}[dict get $a args]] }
                xmpp/OAuthTokenRejected { set ev [dict create type oauth_token_rejected {*}[dict get $a args]] }
                xmpp/CertificateUntrusted { set ev [dict create type certificate_untrusted {*}[dict get $a args]] }
                xmpp/Console           { set ev [dict create type console {*}[dict get $a args]] }
                default return
            }
        }
        default return
    }
    {*}$Cmd($h) $h $ev
}


# The host a session dials: the -connect-host override when set, else the
# domain itself. Used once a TCP endpoint is being named at all; when nothing
# is, conn names none and the session's SRV lookup finds the host (see
# `connect`).
proc dial_host {connectHost host} {
    if {$connectHost ne ""} { return $connectHost }
    return $host
}

# The PEM text behind -tls-ca's paths, or "" for none. Read here rather than in
# C so the extension stays free of file I/O; an unreadable file is an error at
# connect, which is where a wrong path should be noticed.
# The XEP-0388 <device/> name: what the host said, else the machine's own
# name -- a session list the user reads should say something, and the
# hostname is the one name every host has.
proc device_name {name} {
    if {$name ne ""} { return $name }
    set host [info hostname]
    return [expr {$host eq "" ? "libtacky" : $host}]
}

proc tls_ca_pem {paths} {
    set out {}
    foreach path $paths {
        if {$path eq ""} continue
        set f [open $path r]
        try {
            lappend out [string trim [read $f]]
        } finally {
            close $f
        }
    }
    return [join $out "\n"]
}

# A pre-authentication stream. Ready as soon as the server's features have
# arrived (they are delivered through -onstanza right after -onready).
snit::type bareconn {
    # Where to dial, when it is not the domain itself: a manual server
    # setting, or a test server that answers on 127.0.0.1 for a domain
    # nothing resolves. The stream, SASL and the TLS name check still use
    # the domain; only the socket goes elsewhere.
    option -connect-host -default ""
    # See the header: a WebSocket endpoint instead of `connect`'s host:port.
    option -url -default ""

    option -onready -default ""
    option -ondisconnect -default ""
    option -onstanza -default ""
    option -ondebugstanza -default ""
    # Accepted for compatibility; the stream header is Rust's business now
    # and nothing observes it from Tcl.
    option -header-command -default ""
    option -footer-command -default ""
    # Extra trust anchors, PEM files; see the header.
    option -tls-ca -default ""
    # The certificates the user accepted although they do not verify, and
    # who hears of one refused; see the header (CERTPIN): an in-band
    # registration's answers (register.tcl).
    option -tls-overrides -default {}
    option -oncertificate -default ""
    # Permit SASL on a starttls connection whose server never offers
    # <starttls/>; see taco.tcl's -allow-plain. Off by default.
    option -allow-plain -default 0
    # The tacky::core the session is an account on; "" shares the
    # interpreter's (see tacky::session).
    option -core -default ""

    variable Handle ""
    # disconnected | connecting | connected
    variable connState disconnected

    constructor {args} {
        $self configurelist $args
    }

    destructor {
        # Leave the stream politely before the handle goes: a socket dropped
        # mid-stream is a session the server keeps for resumption (5 minutes
        # under Prosody's SM) and goes on delivering to.
        if {$Handle ne ""} {
            if {$connState ne "disconnected"} { catch {tacky::session::close $Handle} }
            catch {tacky::session::destroy $Handle}
        }
    }

    method Handle {} {
        if {$Handle eq ""} {
            set Handle [tacky::session::open -command [mymethod OnEvent] -core $options(-core)]
        }
        return $Handle
    }

    method state {} { return $connState }
    method connState {} { return $connState }
    method isReady {} { return [expr {$connState eq "connected"}] }

    method connect {host port} {
        # A second connect on a live stream is a no-op, as it was when Tcl
        # owned the socket; the full conn restarts instead (see below).
        if {$connState ne "disconnected"} return
        set connState connecting
        if {$options(-url) ne ""} {
            set endpoint [list -url $options(-url)]
        } else {
            set endpoint [list -host [dial_host $options(-connect-host) $host] -port $port]
        }
        tacky::session::configure [$self Handle] -domain $host {*}$endpoint -mode bare \
            -allow-plain $options(-allow-plain) \
            -tls-ca-pem [tls_ca_pem $options(-tls-ca)] \
            -tls-overrides $options(-tls-overrides)
        tacky::session::connect $Handle
    }

    method close {} {
        if {$Handle ne ""} { catch {tacky::session::close $Handle} }
        set connState disconnected
    }

    method writeStanza {stanza} {
        if {$options(-ondebugstanza) ne ""} {
            {*}$options(-ondebugstanza) out $stanza
        }
        jlog debug "stanza out" -stanza $stanza
        tacky::session::send [$self Handle] $stanza
    }

    method OnEvent {h ev} {
        switch -- [dict get $ev type] {
            ready {
                set connState connected
                if {$options(-onready) ne ""} {
                    {*}$options(-onready)
                }
            }
            stanza {
                set stanza [dict get $ev node]
                if {$options(-ondebugstanza) ne ""} {
                    {*}$options(-ondebugstanza) in $stanza
                }
                jlog debug "stanza in" -stanza $stanza
                try {
                    if {$options(-onstanza) ne ""} {
                        {*}$options(-onstanza) $stanza
                    }
                } finally {
                    catch {tacky::session::handled $h [dict get $ev h]}
                }
            }
            disconnected - conn_error - auth_error {
                set connState disconnected
                set msg [dict get $ev reason]
                jlog warn "transport error: $msg"
                if {$options(-ondisconnect) ne ""} {
                    {*}$options(-ondisconnect) $msg
                }
            }
            log {
                jlog log [dict get $ev level] [dict get $ev text] -obj ::tacky::core
            }
            certificate_untrusted {
                # As conn's: the failure it caused follows as a disconnected
                # or conn_error, and the owner decides what to ask.
                set report [dict remove $ev type]
                jlog warn "bareconn: the certificate of [dict get $report host] was refused ([dict get $report reason], [dict get $report sha256])"
                if {$options(-oncertificate) ne ""} {
                    {*}$options(-oncertificate) $report
                }
            }
        }
    }
}

# Full XMPP client session. Everything between `connect` and `-onready` --
# TLS, SASL, bind, SM enable or resume, timeouts and retries -- happens in
# Rust; this type reports it.
snit::type conn {
    option -host -default ""
    # "" is "not named": 5222, or 5223 under -tls direct, once a TCP endpoint
    # is being named; see `connect` for when it is not.
    option -port -default ""
    # starttls (RFC 6120) or direct (XEP-0368); anything else reads as starttls.
    option -tls -default starttls
    # Dial this host for -host's domain (see bareconn); "" dials -host.
    option -connect-host -default ""
    # An RFC 7395 WebSocket endpoint (wss://host/xmpp-websocket); see the
    # header. Read at each connect, as the account row is: account.tcl sets
    # it on enable, so a URL saved while connected reaches the next dial.
    option -url -default ""
    option -username -default ""
    option -password -default ""
    option -resource -default ""
    # XEP-0388 / XEP-0484; see the header. Read at each connect, as the
    # password is, so a token stored while connected is what the next dial
    # presents.
    option -user-agent-id -default ""
    option -device-name -default ""
    # The client's name (taco's -client-name): <software/> in the SASL2
    # user agent and the Bind 2 tag. "" leaves the library's default.
    option -software -default ""
    option -fast-token -default ""
    option -fast-token-mechanism -default ""
    option -fast-token-count -default ""
    option -fast-token-expiry -default ""
    option -fast-token-invalidate -default 0
    option -fast-request-mechanism -default ""
    # Called with token mechanism expiry when the server issues a token
    option -onfasttoken -default ""
    # Called with the condition and the token when the token held is dead
    option -onfasttokenrejected -default ""
    # Called with the token and the count it was presented with
    option -onfasttokenused -default ""
    # XEP-0493; see the header.
    option -oauth-token -default ""
    option -oauth-discover -default 0
    option -onoauthdiscovery -default ""
    option -onoauthtokenrejected -default ""

    # Called after auth + bind + SM are complete; receives boolean (0=fresh, 1=resumed)
    option -onready -default ""
    # Called after a fresh bind, before -onready. Not on a resume: the
    # session, and the presence sent at bind, are still there.
    option -onbound -default ""
    # Called on SASL/bind failure; receives message string
    option -onautherror -default ""
    # Called when the server rejects the bind with <conflict/>; the handler
    # is expected to pick a new resource and reconnect
    option -onresourceconflict -default ""
    # Called when conn gives up (autoreconnect off + transport error); receives message
    option -ondisconnect -default ""
    # Called with the message on every interruption the session retries on
    # its own (see the header): what a module with a query in flight needs
    # to hear, since -ondisconnect stays silent under -autoreconnect 1.
    option -oninterrupted -default ""
    # Called with no arguments when `close` ends the session (the session
    # reports only its state then, no disconnect, and -ondisconnect keeps
    # meaning a failure), and when `suspend` hands it to the server to hold:
    # a client's modules and its IQ clock hear that the stream is gone.
    option -onclosed -default ""
    option -onsuspended -default ""
    # Called with each received stanza dict
    option -onstanza -default ""
    # Debug hook: called as {*}$cmd $dir $stanza for in/out stanzas
    option -ondebugstanza -default ""
    # The XML console's: {*}$cmd in|out $xml $bytes, while `console 1`
    option -onconsole -default ""

    # Whether to auto-reconnect on transport errors (not auth errors)
    option -autoreconnect -default 0
    # client: a full session (TLS, SASL, bind, SM). component: an XEP-0114
    # external component -- -host is the component's own domain, -password
    # is the shared secret, -username and -resource are ignored, and the
    # stream carries no TLS, SASL or SM. Stanzas look the same to -onstanza
    # either way (jabber:client); the namespace swap is the stream's.
    option -mode -default client
    # Give up an in-progress connect after this many ms; 0 disables
    option -connect-timeout -default 20000
    # Reconnect backoff in ms; the last value repeats
    option -backoff -default {1000 2000 3000 5000 10000 15000 30000}
    # The liveness knobs (LIVENESS.md §3; the header says what each bounds).
    # The defaults are the contract's for every host; a test shortens them.
    option -ack-timeout -default 60000
    option -probe-grace -default 1000
    option -resume-timeout -default 5000
    option -ping-interval -default 90000
    # Permit SASL on a starttls connection whose server never offers
    # <starttls/>; see taco.tcl's -allow-plain. Off by default.
    option -allow-plain -default 0
    # Extra trust anchors, PEM files; see the header. Read at each connect,
    # so the files are what count, not what they said when the option was set.
    option -tls-ca -default ""
    # The certificates the user accepted although they do not verify, and
    # who hears of one refused; see the header (CERTPIN). A change reaches a
    # session already configured at once (SetTlsOverrides): its own
    # automatic reconnects dial with the stored settings, so a pin the user
    # took back would otherwise stay accepted until the next `connect`.
    option -tls-overrides -default {} -configuremethod SetTlsOverrides
    option -oncertificate -default ""
    # The tacky::core the session is an account on (a taco's own, handed
    # down through taco_client); "" shares the interpreter's. Read when the
    # session handle is first opened, i.e. at the first connect.
    option -core -default ""

    # Event callback: {*}$cmd conn <Event> ...
    option -emit -default ""

    # The full JID assigned by the server after binding (read-only)
    option -bound-jid -default ""

    variable Handle ""
    # The XML console is on (`console`); handed to each session handle.
    variable ConsoleOn 0
    # The console's backlog, in elements (`console_backlog`); handed to each
    # session handle.
    variable ConsoleBacklog 0
    # The backlog's bound in bytes of text, whatever the count.
    typevariable CONSOLE_BACKLOG_BYTES [expr {2 * 1024 * 1024}]
    # When the current stream became ready (clock milliseconds), 0 when none.
    variable ReadyAt 0
    # disconnected | connecting | authenticating | binding | connected | waiting
    # | suspended
    variable connState disconnected
    # Last failure message, "" once connected; pulled by `tacky observe`.
    variable lastError ""
    # The reconnect wait the session announced with its last conn_error, in
    # ms, and the moment (clock milliseconds) it is up; "" outside `waiting`.
    variable retryIn ""
    variable retryAt ""
    # The namespaces the server's post-auth <stream:features/> offered, from
    # the last ready event; {} before the first and after a close.
    variable Features {}
    # What Bind 2 enabled inline on the current session (see the header).
    variable Inline {}
    # Whether -oninterrupted has been told about the interruption under way:
    # the conn_error says it first, the `waiting` state that follows must
    # not say it again, and an extension that skips the error still says it
    # once. Cleared at `connected`.
    variable interruptedTold 0

    constructor {args} {
        $self configurelist $args
    }

    destructor {
        # As bareconn's: the footer goes out before the handle does. Not from
        # a suspended session, though: that one was left without a footer on
        # purpose, so the server keeps it, and a close here would end it
        # after all (the destructor runs at `storage lock` and at exit).
        if {$Handle ne ""} {
            if {$connState ni {disconnected suspended}} { catch {tacky::session::close $Handle} }
            catch {tacky::session::destroy $Handle}
        }
    }

    method Handle {} {
        if {$Handle eq ""} {
            set Handle [tacky::session::open -command [mymethod OnEvent] -core $options(-core)]
            if {$ConsoleBacklog} {
                tacky::session::console_ring $Handle $ConsoleBacklog $CONSOLE_BACKLOG_BYTES
            }
            if {$ConsoleOn} { tacky::session::console $Handle 1 }
        }
        return $Handle
    }

    # The XML console (see the header). Before the first connect it is only
    # remembered, and the session is told when its handle is made.
    method console {on} {
        if {![string is boolean -strict $on]} {
            error "console: expected a boolean, got \"$on\""
        }
        set ConsoleOn [expr {!!$on}]
        if {$Handle eq ""} { return {} }
        return [tacky::session::console $Handle $ConsoleOn]
    }

    # The console's backlog (see the header).
    method console_backlog {n} {
        if {![string is entier -strict $n] || $n < 0} {
            error "console_backlog: expected a count, got \"$n\""
        }
        set ConsoleBacklog [expr {$n + 0}]
        if {$Handle ne ""} {
            tacky::session::console_ring $Handle $ConsoleBacklog $CONSOLE_BACKLOG_BYTES
        }
        return $ConsoleBacklog
    }

    method connected_since {} {
        if {$connState ne "connected"} { return 0 }
        return $ReadyAt
    }

    # The ack contract (the header, LOCALSTORE.md §4): everything the
    # session handed to the host is on disk, so the acks it has been
    # deferring go out. Nothing before the first connect: no session, no
    # deferred acks.
    method durable {args} {
        if {$Handle eq ""} return
        tacky::session::durable $Handle
        return
    }

    # The endpoint for a log line: host:port when a port is named, the
    # domain alone when the session is looking it up.
    method Where {} {
        if {$options(-port) eq ""} { return $options(-host) }
        return "$options(-host):$options(-port)"
    }

    # Whether the session has been handed its settings (the first connect).
    variable Configured 0

    method SetTlsOverrides {option value} {
        set options($option) $value
        # Stored for the session's next dial, its own retries included; the
        # live connection is left alone (tacky-xmpp's Session::configure).
        if {$Configured && $Handle ne ""} { $self ConfigureSession 0 }
    }

    # Start (or restart) a connection with the current options. A live
    # connection is abandoned, a scheduled reconnect cancelled.
    method connect {} {
        $self ConfigureSession 1
        $self SetConnState connecting
        tacky::session::connect $Handle
    }

    # Hand the session the current options; $announce logs where it dials.
    method ConfigureSession {announce} {
        set tls [expr {$options(-tls) eq "direct" ? "direct" : "starttls"}]
        if {$options(-url) ne ""} {
            # A WebSocket endpoint outranks any TCP one named beside it.
            if {$announce} { jlog inform "connecting to $options(-host) at $options(-url)" }
            set endpoint [list -url $options(-url)]
        } elseif {$options(-connect-host) eq "" && $options(-port) eq "" && $tls eq "starttls"} {
            # Nothing named: hand the session no endpoint, and it looks the
            # domain's SRV records up, falling back to the domain on 5222.
            if {$announce} { jlog inform "connecting to $options(-host) (looking the server up)" }
            set endpoint {}
        } else {
            set dial [dial_host $options(-connect-host) $options(-host)]
            set port $options(-port)
            if {$port eq ""} { set port [expr {$tls eq "direct" ? 5223 : 5222}] }
            set how [expr {$tls eq "direct" ? " (direct TLS)" : ""}]
            if {$dial eq $options(-host)} {
                if {$announce} { jlog inform "connecting to $dial:$port$how" }
            } else {
                if {$announce} { jlog inform "connecting to $options(-host) at $dial:$port$how" }
            }
            set endpoint [list -host $dial -port $port -tls $tls]
        }
        # Only when set, so a session that uses neither takes the settings
        # an older extension knows.
        set oauth {}
        if {$options(-oauth-token) ne ""} { lappend oauth -oauth-token $options(-oauth-token) }
        if {$options(-oauth-discover)} { lappend oauth -oauth-discover 1 }
        tacky::session::configure [$self Handle] \
            -domain $options(-host) {*}$endpoint \
            -username $options(-username) -password $options(-password) \
            -resource $options(-resource) \
            -mode $options(-mode) \
            -autoreconnect $options(-autoreconnect) \
            -connect-timeout $options(-connect-timeout) \
            -backoff $options(-backoff) \
            -ack-timeout $options(-ack-timeout) \
            -probe-grace $options(-probe-grace) \
            -resume-timeout $options(-resume-timeout) \
            -ping-interval $options(-ping-interval) \
            -allow-plain $options(-allow-plain) \
            -tls-ca-pem [tls_ca_pem $options(-tls-ca)] \
            -tls-overrides $options(-tls-overrides) \
            -user-agent-id $options(-user-agent-id) \
            -device-name [device_name $options(-device-name)] \
            -software $options(-software) \
            -fast-token $options(-fast-token) \
            -fast-token-mechanism $options(-fast-token-mechanism) \
            -fast-token-count $options(-fast-token-count) \
            -fast-token-expiry $options(-fast-token-expiry) \
            -fast-token-invalidate $options(-fast-token-invalidate) \
            -fast-request-mechanism $options(-fast-request-mechanism) \
            {*}$oauth
        set Configured 1
    }

    # Gracefully shut down and stop retrying. No-op if already disconnected.
    # From `suspended` there is no socket to be polite on: what a close
    # does there is drop the resume id, so the next connect binds afresh and
    # the server's hibernated copy expires on its own.
    method close {} {
        if {$connState eq "disconnected"} return
        if {$Handle ne ""} { catch {tacky::session::close $Handle} }
        set Features {}
        set Inline {}
        $self SetConnState disconnected
        if {$options(-onclosed) ne ""} { {*}$options(-onclosed) }
    }

    # The phone's lifecycle. All four take (and ignore) the -acc the JSON
    # dispatcher routes them by, so `conn suspend {acc}` reaches them as is.

    # Drop the socket without a footer and stop retrying; see the header.
    method suspend {args} {
        if {$Handle eq "" || $connState in {disconnected suspended}} { return 0 }
        set did [tacky::session::suspend $Handle]
        if {$did} {
            jlog inform "suspended; the server keeps the session"
            # The session reports `state suspended` too, but through the
            # event loop; the state is set here so a caller reading it right
            # after `suspend` sees the truth.
            $self SetConnState suspended
            if {$options(-onsuspended) ne ""} { {*}$options(-onsuspended) }
        }
        return $did
    }

    # Come back: a resume of the hibernated session when one is held, a fresh
    # session otherwise (the server's window expired, or nothing was
    # suspended). `connect` re-reads every option, so a password or URL that
    # changed in between reaches this dial.
    method resume {args} {
        if {$connState ni {disconnected suspended}} { return 0 }
        jlog inform "resuming"
        $self connect
        return 1
    }

    # The host's network changed; see the header. Nothing when disconnected
    # or suspended -- those are the host's own decisions.
    method network_changed {args} {
        if {$Handle eq "" || $connState in {disconnected suspended}} { return 0 }
        set did [tacky::session::network_changed $Handle]
        if {$did} { jlog inform "network changed; checking the connection" }
        return $did
    }

    # XEP-0352. Remembered by the session and re-sent on every ready stream,
    # so it may be called before connect and survives a resume.
    # Two callers: taco's fan-out passes the flag alone (`set_active 1`), the
    # wire's `conn set_active -acc A -active 1` arrives as options, in any
    # order.
    method set_active {args} {
        if {[llength $args] == 1} {
            set on [lindex $args 0]
        } elseif {[dict exists $args -active]} {
            set on [dict get $args -active]
        } else {
            error "conn set_active: -active is required"
        }
        if {![string is boolean -strict $on]} {
            error "set_active: expected a boolean, got \"$on\""
        }
        tacky::session::active [$self Handle] $on
        return
    }

    # LIVENESS.md §9: whether the host has a network. Same two spellings as
    # set_active. Remembered by the session across connections; returns what
    # the session did with it (0 when it only remembered the word).
    method set_online {args} {
        if {[llength $args] == 1} {
            set on [lindex $args 0]
        } elseif {[dict exists $args -online]} {
            set on [dict get $args -online]
        } else {
            error "conn set_online: -online is required"
        }
        if {![string is boolean -strict $on]} {
            error "set_online: expected a boolean, got \"$on\""
        }
        set did [tacky::session::online [$self Handle] $on]
        if {$did} {
            jlog inform [expr {$on ? "network back; reconnecting" : "no network; holding the session"}]
        }
        return $did
    }

    method features {args} { return $Features }
    method inline {args} { return $Inline }

    # Whether the current session's server offered XEP-0352. $Features is
    # what Ready carried (over SASL2 + Bind 2, the bind's inline features);
    # a <stream:features/> the server sends once the stream is ready comes
    # with no event, so the session's status, which reads the stream's
    # current list, is asked as well.
    method csi_supported {args} {
        if {"urn:xmpp:csi:0" in $Features} { return 1 }
        if {$connState ne "connected" || $Handle eq ""} { return 0 }
        set st {}
        catch {set st [tacky::session::status $Handle]}
        return [expr {[dict exists $st csi] && [string is true -strict [dict get $st csi]]}]
    }

    method state {args} {
        return $connState
    }

    method isReady {} {
        return [expr {$connState eq "connected"}]
    }

    # The session's own account of itself, as the core's `status` gives it: state,
    # connected, ready, sm_enabled, encrypted, resumable, unacked,
    # pending, durable_h, attempt, last_error. Empty before the first connect.
    # What the integration suites read where they once had `[c sm] getInfo`.
    method status {args} {
        if {$Handle eq ""} { return {} }
        return [tacky::session::status $Handle]
    }

    # Re-emit current state for `tacky observe` (initial-state sync on attach).
    method pull {args} {
        if {$options(-emit) eq ""} return
        array set opts $args
        switch -- $opts(-event) {
            <State> {
                set extra {}
                if {$connState eq "waiting" && $retryAt ne ""} {
                    set attempt 0
                    catch {set attempt [dict get [tacky::session::status $Handle] attempt]}
                    set extra [list -retry_in [expr {max($retryAt - [clock milliseconds], 0)}] \
                        -attempt $attempt]
                }
                {*}$options(-emit) conn <State> -state $connState {*}$extra
            }
            <ConnError> {
                if {$lastError ne ""} {
                    {*}$options(-emit) conn <ConnError> -message $lastError
                }
            }
            default {
                return -code error \
                    "conn pull: event $opts(-event) is not pullable"
            }
        }
    }

    # The session is retrying a transport failure on its own: tell the
    # modules once per interruption (see interruptedTold).
    method Interrupted {msg} {
        if {$interruptedTold} return
        set interruptedTold 1
        if {$options(-oninterrupted) ne ""} {
            {*}$options(-oninterrupted) $msg
        }
    }

    # `args` ride on the emit: the waiting state's -retry_in and -attempt.
    method SetConnState {s args} {
        if {$s eq $connState} return
        set connState $s
        if {$s eq "connected"} {
            set lastError ""
            set interruptedTold 0
        }
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <State> -state $s {*}$args
        }
    }

    # All three go the same way now: the session buffers before ready and
    # tracks under SM after it, so there is nothing to bypass.
    method write {stanza} { $self writeStanza $stanza }
    method writeImmediate {stanza} { $self writeStanza $stanza }

    method writeStanza {stanza} {
        if {$options(-ondebugstanza) ne ""} {
            {*}$options(-ondebugstanza) out $stanza
        }
        jlog debug "stanza out" -stanza $stanza
        tacky::session::send [$self Handle] $stanza
    }

    method OnEvent {h ev} {
        switch -- [dict get $ev type] {
            state {
                set s [dict get $ev state]
                if {$s ne "connected" && $connState eq "connected"} {
                    # Whatever the stream offered is gone with the stream.
                    set Features {}
                    set Inline {}
                }
                if {$s eq "waiting"} {
                    set attempt [dict get [tacky::session::status $h] attempt]
                    if {$retryIn eq ""} {
                        # An extension from before the wait was announced:
                        # its schedule is -backoff, mirrored here.
                        set idx [expr {min(max($attempt - 1, 0), [llength $options(-backoff)] - 1)}]
                        set retryIn [lindex $options(-backoff) $idx]
                    }
                    set retryAt [expr {[clock milliseconds] + $retryIn}]
                    # At the level of the error it answers: a "connection
                    # closed" warning with nothing after it reads as a loss,
                    # when the session is kept and the reconnect is scheduled.
                    jlog warn "reconnect attempt $attempt in ${retryIn}ms"
                    $self SetConnState waiting -retry_in $retryIn -attempt $attempt
                    $self Interrupted $lastError
                } elseif {$s eq "offline"} {
                    # The host said there is no network: held, not counted,
                    # nothing to count down. An interruption all the same.
                    set retryIn ""
                    set retryAt ""
                    jlog inform "no network; holding the session"
                    $self SetConnState offline
                    $self Interrupted [expr {$lastError ne "" ? $lastError : "no network"}]
                } else {
                    set retryIn ""
                    set retryAt ""
                    $self SetConnState $s
                }
            }
            ready {
                set resumed [dict get $ev resumed]
                set ReadyAt [clock milliseconds]
                set options(-bound-jid) [dict get $ev jid]
                # An older extension has no features key; {} then, as before.
                set Features {}
                if {[dict exists $ev features]} {
                    set Features [dict get $ev features]
                }
                set Inline {}
                if {[dict exists $ev inline]} {
                    set Inline [dict get $ev inline]
                }
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <Features> -features $Features
                }
                if {!$resumed && $options(-onbound) ne ""} {
                    {*}$options(-onbound)
                }
                if {$options(-onready) ne ""} {
                    {*}$options(-onready) $resumed
                }
            }
            stanza {
                set stanza [dict get $ev node]
                if {$options(-ondebugstanza) ne ""} {
                    {*}$options(-ondebugstanza) in $stanza
                }
                jlog debug "stanza in" -stanza $stanza
                # Report the stanza handled however the handler fares: an
                # error is a bug to surface, not a reason to have the server
                # resend it forever.
                try {
                    if {$options(-onstanza) ne ""} {
                        {*}$options(-onstanza) $stanza
                    }
                } finally {
                    catch {tacky::session::handled $h [dict get $ev h]}
                }
            }
            acked {
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) sm <Ack> -stanzas [dict get $ev stanzas]
                }
            }
            console {
                # Redacted and bounded already (tacky-xmpp's console.rs);
                # never logged here: the console is the user's to look at.
                # A line the session queued before `console 0` is dropped:
                # off is off from the moment it is said.
                if {$ConsoleOn && $options(-onconsole) ne ""} {
                    {*}$options(-onconsole) [dict get $ev dir] [dict get $ev xml] [dict get $ev bytes]
                }
            }
            fast_token {
                # The server issued or rotated this device's token. The host
                # stores it for the next process through -onfasttoken first;
                # only then do the options follow (so the next `connect`
                # hands the session the same) and is the session told, and
                # only then do its own redials present it. Until then they
                # present the token stored before, which the server honours
                # until this one has been used: a process killed before the
                # store comes back with a token that works.
                set expiry ""
                if {[dict exists $ev expiry]} { set expiry [dict get $ev expiry] }
                set token [dict get $ev token]
                set mechanism [dict get $ev mechanism]
                jlog inform "FAST token issued for $mechanism"
                if {$options(-onfasttoken) ne ""} {
                    if {[catch {{*}$options(-onfasttoken) $token $mechanism $expiry} err]} {
                        jlog error "the FAST token issued could not be stored, the one before stays in use: $err"
                        return
                    }
                }
                set options(-fast-token) $token
                set options(-fast-token-mechanism) $mechanism
                set options(-fast-token-count) 0
                set options(-fast-token-expiry) $expiry
                set options(-fast-token-invalidate) 0
                if {[catch {tacky::session::fast_token_stored $h $token} err]} {
                    jlog warn "the session did not take the stored FAST token: $err"
                }
            }
            fast_token_rejected {
                # The session has dropped the token already (and fallen back
                # to the password when it has one). Forget it here too -- but
                # only that token: one issued since is the live credential.
                set condition ""
                if {[dict exists $ev condition]} { set condition [dict get $ev condition] }
                set token ""
                if {[dict exists $ev token]} { set token [dict get $ev token] }
                if {$token eq "" || $token eq $options(-fast-token)} {
                    set options(-fast-token) ""
                    set options(-fast-token-mechanism) ""
                    set options(-fast-token-count) ""
                    set options(-fast-token-expiry) ""
                    set options(-fast-token-invalidate) 0
                }
                jlog warn "FAST token refused ($condition)"
                if {$options(-onfasttokenrejected) ne ""} {
                    {*}$options(-onfasttokenrejected) $condition $token
                }
            }
            fast_token_used {
                # Presented with this count: the next presentation, the
                # next process's included, counts on from it -- for the
                # token presented, which the options may have moved past.
                set count [dict get $ev count]
                set token $options(-fast-token)
                if {[dict exists $ev token] && [dict get $ev token] ne ""} {
                    set token [dict get $ev token]
                }
                if {$token eq $options(-fast-token)} {
                    set options(-fast-token-count) $count
                    set options(-fast-token-invalidate) 0
                }
                if {$options(-onfasttokenused) ne ""} {
                    {*}$options(-onfasttokenused) $token $count
                }
            }
            oauth_discovery {
                # The server named its authorization server (XEP-0493);
                # the session ends with an auth error behind this, which
                # auth_error below keeps to itself.
                set scope ""
                if {[dict exists $ev scope]} { set scope [dict get $ev scope] }
                jlog inform "OAuth authorization server: [dict get $ev url]"
                if {$options(-onoauthdiscovery) ne ""} {
                    {*}$options(-onoauthdiscovery) [dict get $ev url] $scope
                }
            }
            oauth_token_rejected {
                # The session has dropped the token (and fallen back to the
                # password when it has one); so does the next `connect`.
                set condition ""
                if {[dict exists $ev condition]} { set condition [dict get $ev condition] }
                set options(-oauth-token) ""
                jlog warn "OAuth token refused ($condition)"
                if {$options(-onoauthtokenrejected) ne ""} {
                    {*}$options(-onoauthtokenrejected) $condition
                }
            }
            certificate_untrusted {
                # The server's certificate was refused (CERTPIN); the failure
                # it caused follows as a conn_error or a disconnected. The
                # owner decides what to ask the user.
                set report [dict remove $ev type]
                jlog warn "[$self Where]: the certificate of [dict get $report host] was refused ([dict get $report reason], [dict get $report sha256])"
                if {$options(-oncertificate) ne ""} {
                    {*}$options(-oncertificate) $report
                }
            }
            conn_error {
                # Retried silently by the session; the UI still gets the reason.
                set msg [dict get $ev reason]
                set lastError $msg
                # The wait before the retry, for the `waiting` state that
                # follows this event.
                set retryIn ""
                if {[dict exists $ev retry_in_ms]} {
                    set retryIn [dict get $ev retry_in_ms]
                }
                jlog warn "[$self Where]: $msg"
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <ConnError> -message $msg
                }
                $self Interrupted $msg
            }
            disconnected {
                set msg [dict get $ev reason]
                set lastError $msg
                jlog warn "[$self Where]: $msg"
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <Disconnected> -message $msg
                }
                if {$options(-ondisconnect) ne ""} {
                    {*}$options(-ondisconnect) $msg
                }
            }
            auth_error {
                set msg [dict get $ev reason]
                set lastError $msg
                if {[dict get $ev condition] eq "conflict" && $options(-onresourceconflict) ne ""} {
                    jlog inform "resource conflict; asking for another resource"
                    {*}$options(-onresourceconflict)
                    return
                }
                # The end of a discovery dial is the way it ends, not a failure
                # ("authentication failed: OAuth discovery complete: ...").
                if {$options(-oauth-discover) && [string match "*OAuth discovery complete*" $msg]} {
                    jlog debug $msg
                    return
                }
                # Louder than a transport error: nothing retries this one.
                # relink: the account's only credential, its FAST token, was
                # refused as dead; the session kept it, and so do we -- the
                # device needs linking again, unless the server was wrong.
                set relink 0
                if {[dict exists $ev relink] && [string is true -strict [dict get $ev relink]]} {
                    set relink 1
                }
                jlog error $msg
                if {$relink} {
                    jlog error "the FAST token, this account's only credential, was refused: the device needs linking again"
                }
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <AuthError> -message $msg -relink $relink
                }
                if {$options(-onautherror) ne ""} {
                    {*}$options(-onautherror) $msg
                }
            }
            log {
                # The session's own diagnostics, under ::tacky::core and prefixed
                # with the endpoint so a log with two accounts tells them
                # apart; jlog's level for ::tacky::core decides what is kept.
                jlog log [dict get $ev level] "[$self Where]: [dict get $ev text]" -obj ::tacky::core
            }
        }
    }
}
