# connection.tcl - the Tcl face of the connection layer.
#
# The session behind it is tacky/xmpp/session/: `tacky::xmpp::session`,
# in Tcl over the stream core's tacky::core::stream, owns SASL, binding, XEP-0198
# (counters, acks gated on storage durability, resumption and replay), the
# connect watchdog, the reconnect schedule and the unified state machine,
# and the stream core owns the socket, TLS and the XML stream. Nothing here
# opens a socket, parses XML, keeps SM state or schedules a retry. What is
# left is the outward surface the other modules were written against -- the
# options and callbacks below -- mapped onto the session's events, plus the
# log lines and `emit`s the UI listens for. One session handle per conn;
# the commands it calls and the event dicts it reads ({type state state S},
# {type stanza h N node NODE}, ...) are tacky/xmpp/session/README.md's.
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
#   connect ...            Start connecting (bareconn: domain ?port?; conn: none)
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
#                          (session/liveness.tcl). 0: a waiting reconnect or a dial
#                          under way becomes `offline` (the session held, no
#                          <ConnError>, no attempt counted) and a connected
#                          stream is probed; 1: an offline or waiting session
#                          dials at once. Returns 1 when anything was done
#   features               conn only: the namespaces the server's post-auth
#                          <stream:features/> offered on the current session
#                          ({} before ready) as Ready carried them -- over
#                          SASL2 + Bind 2, the bind's inline features and
#                          what the pre-auth ones offered the session --
#                          and as the server's own replace them when they
#                          come after Ready; `csi_supported` is the one
#                          test of them a module asks for
#   isReady                True when stanzas may be sent
#   status                 conn only: the session's status dict (sm_enabled,
#                          encrypted, resumable, unacked, ..., and `link`: the
#                          transport and negotiation of the current connection,
#                          the session's link dict), {} before connect
#   connected_since        conn only: when the current stream became ready
#                          (clock milliseconds), 0 when it is not
#   session_since          conn only: when the server's session this stream
#                          carries was bound (clock milliseconds): unchanged
#                          by a resume (XEP-0198) and by a tier switch, new
#                          at each fresh bind; 0 when not connected
#   console 0|1            conn only: the XML console. While on, every element
#                          the session writes or reads goes to -onconsole as
#                          {*}$cmd in|out $xml $bytes, credentials redacted and
#                          the text bounded by the session (console.tcl);
#                          remembered across connections, off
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
#   -connect-host, -port, -tls   Where to dial for the domain, when someone
#                          said: -connect-host in place of the domain; -port
#                          (default "" = 5222, or 5223 under -tls direct);
#                          -tls starttls (default) or direct (XEP-0368, TLS
#                          from the first byte). With none of the three set
#                          and no -url, the session looks the domain's SRV
#                          records up (RFC 6120 §3.2.1) and falls back to
#                          the domain on 5222 (dial_endpoint). bareconn's
#                          -port outranks the port its `connect` names.
#
# conn-only options:
#   -host                  The XMPP domain: the stream's `to`, and what the
#                          certificate must name (bareconn: `connect`'s)
#   -username, -password   SASL credentials (SCRAM; PLAIN only under TLS)
#   -anonymous 0|1         Sign in with SASL ANONYMOUS (RFC 4505) and nothing
#                          else: no username or password, the server picks
#                          the JID, -bound-jid tells it (since 1.3.0-rc1)
#   -resource              Requested resource for binding
#   -onbound cmd           Called after a fresh bind, before -onready
#   -onacked cmd           Called with the list of our stanzas the server
#                          acknowledged (an <a/>, or without SM the answer
#                          to a ping behind them), as sent: message.tcl
#                          confirms delivery from it
#   -onrefused cmd         Called with stanza too_large error condition for
#                          one of ours dropped unsent: queued while no
#                          stream was ready and over the next stream's size
#                          limit (too_large 1), or one the server ended the
#                          stream over (its stream error's condition); never
#                          to be acked
#   -onautherror cmd       Called with message on SASL/bind failure
#   -onresourceconflict cmd  Called instead when the bind fails with <conflict/>
#   -onreplaced cmd        Called when the server ended the stream with
#                          <conflict/> for one that bound our resource, the
#                          first time in the session's window: the handler
#                          sets another -resource, which the session's own
#                          redial binds (no connect of its own)
#   -autoreconnect bool    Retry transport failures with backoff (default off)
#   -connect-timeout ms    Give up a dial that goes nowhere (default 20000)
#   -ack-timeout ms        Give up a stream whose <r/> (or ping) behind a sent stanza
#                          goes unanswered this long (default 60000)
#   -probe-grace ms        How long a probe <r/> -- a network change, a clock
#                          jump, the idle keepalive -- waits for its <a/>
#                          before the link is dead (default 1000)
#   -resume-timeout ms     How long a redial with a resume id may take to
#                          reach <resumed/>; past it the id is dropped and
#                          the next dial binds afresh, at once (default 5000)
#   -ping-interval ms      The idle keepalive: nothing read for this long and
#                          a probe <r/> goes out (default 90000; 0 disables)
#                          What the four do: session/liveness.tcl.
#   -sm 0|1                0 asks for no stream management (XEP-0198) even
#                          when the server offers it (default 1): for tests
#                          of the path without it, and for a server whose SM
#                          misbehaves. Either way a send is confirmed (sm
#                          <Ack>): by the server's <a/>, or without SM by the
#                          answer to a ping behind it (RFC 6120 §10.1).
#   -happy-eyeballs 0|1    XEP-0495: the targets of one SRV priority raced
#                          together (session -happy-eyeballs; default 1)
#   -iap 0|1               XEP-0509: a redial's SASL2 authenticate sent with
#                          the stream open when the server advertised a config
#                          version (session -iap; default 0)
#   -iap-kept dict         XEP-0509: the config version and offer a stream
#                          of an earlier process kept (session -iap-kept;
#                          default none). Follows the session's `iap_kept`.
#   -oniapkept cmd         Called with the kept dict ("" once dropped) when
#                          the session's changes (`iap_kept`), for the host
#                          to store and hand back as -iap-kept.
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
#                          dicts {host H ?sha256 S? ?ignore_until SECONDS?
#                          ?ignore_sha256 S?}: the pin of one exact leaf,
#                          and/or an exception for one exact leaf until a
#                          moment (account.tcl keeps them per
#                          account). Consulted by the session only after the
#                          normal verification refused; the handshake
#                          signature is always checked. Read at each connect.
#   -proxy dict            conn and bareconn: "" dials directly; else
#                          {host H port N ?username U? ?password W?}, a
#                          SOCKS5 proxy every dial goes through, the server
#                          named to it and never looked up here (no SRV, no
#                          host-meta: the domain on 5222, or the host named).
#                          Nothing is dialled around it. account.tcl's
#                          ProxyRoute makes it from the account's proxy,
#                          tor and i2p. Read at each connect.
#                          bareconn takes the registration's (register.tcl).
#   -oncertificate cmd     conn and bareconn: called with the report dict when the
#                          session refused the server's certificate, just
#                          before the failure it caused: host reason sha256
#                          subject issuer not_before not_after detail
#   -core handle           Accepted and ignored since the session left the
#                          core; gone after one release.
#
#   $conn durable          The ack contract: the
#                          session defers the <a/> for every inbound stanza
#                          reported handled until the host says everything
#                          handed to it so far is on disk. This says it for
#                          this conn's session (tacky::xmpp::session::durable_all
#                          says it for every one). The client calls it after
#                          each batch of inbound stanzas its modules have
#                          handled (client.tcl); nothing is acked without it.
#                          Nothing before the first connect.
#   -bound-jid             Full JID assigned by the server (read-only): the
#                          last one bound, kept while the stream is down
#   bound_jid              conn only: the full JID the current stream's
#                          session is bound to (RFC 6120 bind, Bind 2, whose
#                          server may pick another resource, or kept by a
#                          resume), "" while there is no stream. conn
#                          <Bound> -jid says it on every ready and says ""
#                          once when the stream goes; `pull -event <Bound>`
#                          re-sends it.
#   -emit cmd              Event callback: {*}$cmd conn <Event> ...
#   -sasl2 auto|require|off  Which SASL to sign in with (the session's
#                          -sasl2, sasl.tcl's header; since 1.3.7): auto
#                          SASL2 when offered (an account's default since
#                          1.3.8, held to its -sasl-pin), require SASL2 or
#                          nothing (account.tcl's `sasl2` 1), off RFC 6120
#                          SASL always. Read at each connect.
#   -sasl-pin dict         What the account signed in with before (the
#                          session's -sasl-pin, sasl.tcl's header; since
#                          1.3.8): an offer below it is refused before
#                          anything is sent (<AuthError> -code
#                          DOWNGRADE_REFUSED). Follows the session's
#                          `sasl_pin`, which only grows.
#   -onsaslpin cmd         Called with the pin when a sign-in grew it, for
#                          the host to store and hand back as -sasl-pin.
#   -check-only 0|1        Ask the server whether it takes -password and stop
#                          there (the session's -check-only; since 1.5.0):
#                          one sign-in, nothing bound, no FAST token, no
#                          device. Ends in -onauthenticated, or -onautherror
#                          (`auth_failure` has the server's words) or
#                          -ondisconnect; never in -onready.
#   -onauthenticated cmd   Called with no arguments when -check-only's
#                          password was taken; the stream closes by itself
#   auth_failure           The last refused sign-in: {condition C text T}, C
#                          the <failure/>'s condition or the session's own
#                          word, T the server's text ("" for none)
#   -user-agent-id uuid    XEP-0388: this device's id for this account, made
#                          once and kept (account.tcl user_agent_id). FAST
#                          tokens are issued per id, so it is never shared.
#   -software text         The client's name: XEP-0388 <software/> and the
#                          Bind 2 <tag/> (backend's -client-name).
#   -bind-tag text         The Bind 2 <tag/> where the user chose a resource
#                          (account.tcl), else "": -software.
#   -lang tag              The user's language, a BCP 47 tag: xml:lang on the
#                          stream header (RFC 6120 §4.7.4), so the server's
#                          error texts come in it; "" for none. The client
#                          sets it at each connect from the `language`
#                          setting, else the environment's locale.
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
#                          told (tacky::xmpp::session::fast_token_stored) and its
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
#                          server suggested ("" for none); with "" and "" when
#                          the server offers ejabberd's X-OAUTH2 and no
#                          OAUTHBEARER (its own authorization page, no
#                          discovery)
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
# is back, on `network_changed`, or on its own: every minute (ten while
# away), and sooner -- 5, 10, 20 s, then each minute -- while a resume id is
# held and the server still holds the session (liveness.tcl OFFLINE_HOLD).
# It is an interruption like `waiting` for -oninterrupted's purposes.
#
# conn emits, besides <State>: conn <ConnError> -message (a failure being
# retried; since 1.5.0 with -code TOKEN_UNUSABLE where only the WebSocket
# fallback was reached and cannot take a linked device's token), conn <Disconnected> -message (a final one), conn <AuthError>
# -message -relink (relink 1: the account's only credential, its FAST token,
# was refused as dead and kept -- the device needs linking again; 0 for any
# other refusal), conn <Features> -features (the server's post-auth feature
# namespaces, on every ready and again when the server's own come after
# it), conn <Bound> -jid -session_since (the bound full JID, on
# every ready, and "" when the stream goes; see bound_jid above). What the
# server acknowledged and what was dropped unsent are -onacked's and
# -onrefused's, the modules' alone (the client's bus: sm <Ack>, <Refused>):
# message.tcl turns the one into delivery status and fails a row on the
# other, too-large when it is over the server's limit, else with the
# condition.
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
# as `log` events and are filed with jlog under ::tacky::xmpp::session (the stream
# core's lines among them), prefixed with the endpoint, at the level the
# session gave them. jlog's level for ::tacky::xmpp::session -- the default, so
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

package require tacky::core

# -- the session ---------------------------------------------------------------
#
# The `tacky::xmpp::session` commands these types call (open, configure, connect,
# send, withdraw, handled, durable, close, suspend, network_changed, active, online,
# console, console_ring, console_backlog, status, fast_token_stored,
# destroy) and the event dicts they read ({type state state S}, {type
# stanza h N node NODE}, ...) are tacky/xmpp/session/'s, sourced by tacky/xmpp/client/installation.tcl
# before this file; its README is the contract. `-core` is still
# taken by `open` and ignored, and so are these two, which made and
# ended the Rust session's core: core_open answers a name that
# names nothing (tests/integration/test_groupcall.tcl still passes one
# as -core), core_close does nothing. Both go with `-core`.
proc ::tacky::xmpp::session::core_open {} {
    return tackycore[incr ::tacky::xmpp::session::CoreN]
}
proc ::tacky::xmpp::session::core_close {core} {}

# The host a session dials: the -connect-host override when set, else the
# domain itself. Used once a TCP endpoint is being named at all; when nothing
# is, conn names none and the session's SRV lookup finds the host (see
# `connect`).
proc dial_host {connectHost host} {
    if {$connectHost ne ""} { return $connectHost }
    return $host
}

# Where a session dials for the domain, as the session's configure takes it,
# and the line that says so; conn and bareconn alike. A WebSocket URL
# outranks any TCP endpoint named beside it. With no host, no port and no
# direct TLS named, nothing: the session looks the domain's SRV records up
# (_xmpps-client, _xmpp-client) and falls back to the domain on 5222. Else
# the host (or the domain) on the port (5222, or 5223 under -tls direct).
proc dial_endpoint {domain url connectHost port tls} {
    set tls [expr {$tls eq "direct" ? "direct" : "starttls"}]
    if {$url ne ""} {
        return [list [list -url $url] "connecting to $domain at $url"]
    }
    if {$connectHost eq "" && $port eq "" && $tls eq "starttls"} {
        return [list {} "connecting to $domain (looking the server up)"]
    }
    set dial [dial_host $connectHost $domain]
    if {$port eq ""} { set port [expr {$tls eq "direct" ? 5223 : 5222}] }
    set how [expr {$tls eq "direct" ? " (direct TLS)" : ""}]
    if {$dial eq $domain} {
        set line "connecting to $dial:$port$how"
    } else {
        set line "connecting to $domain at $dial:$port$how"
    }
    return [list [list -host $dial -port $port -tls $tls] $line]
}

# The PEM text behind -tls-ca's paths, or "" for none. Read here rather than in
# C so the extension stays free of file I/O; an unreadable file is an error at
# connect, which is where a wrong path should be noticed.
# The XEP-0388 <device/> name: what the host said, else the machine's own
# name -- a session list the user reads should say something, and the
# hostname is the one name every host has. HIDDEN (device_hidden): an
# account reached through a proxy or over Tor or I2P, where the machine's
# name would say who is behind it (audit 2026-12-07 I5): libtacky then.
proc device_name {name {hidden 0}} {
    if {$name ne ""} { return $name }
    set host [if {$hidden} {string cat ""} else {info hostname}]
    return [if {$host eq ""} {string cat libtacky} else {string cat $host}]
}

# Whether an account's route hides where it comes from: a proxy, or a
# server, host or WebSocket URL that is a .onion or .i2p name.
proc device_hidden {proxy args} {
    if {$proxy ne ""} { return 1 }
    foreach h $args {
        regexp {^[a-zA-Z]+://(?:[^@/]*@)?([^:/?#]*)} $h -> h
        if {[regexp -nocase {\.(onion|i2p)\.?$} $h]} { return 1 }
    }
    return 0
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
tacky::type bareconn {
    # Where to dial, when it is not the domain itself: a manual server
    # setting, or a test server that answers on 127.0.0.1 for a domain
    # nothing resolves. The stream, SASL and the TLS name check still use
    # the domain; only the socket goes elsewhere.
    option -connect-host -default ""
    # The port to dial (an account's, or backend's -connect-port, which its
    # accounts dial too); "" is `connect`'s port when it names one. With
    # none of -connect-host, a port and -tls direct the session looks the
    # domain up, as conn's does (dial_endpoint).
    option -port -default ""
    # starttls (RFC 6120) or direct (XEP-0368), as conn's.
    option -tls -default starttls
    # See the header: a WebSocket endpoint instead of `connect`'s host:port.
    option -url -default ""

    option -onready -default ""
    option -ondisconnect -default ""
    option -onstanza -default ""
    option -ondebugstanza -default ""
    # Extra trust anchors, PEM files; see the header.
    option -tls-ca -default ""
    # The certificates the user accepted although they do not verify, and
    # who hears of one refused; see the header (CERTPIN): an in-band
    # registration's answers (register.tcl).
    option -tls-overrides -default {}
    # A SOCKS5 proxy in front of the dial; see the header.
    option -proxy -default ""
    option -oncertificate -default ""
    # Permit SASL on a starttls connection whose server never offers
    # <starttls/>; see tacky/xmpp/client/installation.tcl's -allow-plain. Off by default.
    option -allow-plain -default 0
    # Accepted and ignored since the session left the core; gone after one
    # release.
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
            if {$connState ne "disconnected"} { catch {tacky::xmpp::session::close $Handle} }
            catch {tacky::xmpp::session::destroy $Handle}
        }
    }

    # The session's status (conn's `status`), {} before the first connect.
    method status {args} {
        if {$Handle eq ""} { return {} }
        return [tacky::xmpp::session::status $Handle]
    }

    method Handle {} {
        if {$Handle eq ""} {
            set Handle [tacky::xmpp::session::open -command [mymethod OnEvent] -core $options(-core)]
        }
        return $Handle
    }

    method state {} { return $connState }
    method connState {} { return $connState }
    method isReady {} { return [expr {$connState eq "connected"}] }

    method connect {host {port ""}} {
        # A second connect on a live stream is a no-op, as it was when Tcl
        # owned the socket; the full conn restarts instead (see below).
        if {$connState ne "disconnected"} return
        set connState connecting
        if {$options(-port) ne ""} { set port $options(-port) }
        lassign [dial_endpoint $host $options(-url) $options(-connect-host) $port $options(-tls)] \
            endpoint line
        jlog inform $line
        tacky::xmpp::session::configure [$self Handle] -domain $host {*}$endpoint -mode bare \
            -allow-plain $options(-allow-plain) \
            -tls-ca-pem [tls_ca_pem $options(-tls-ca)] \
            -tls-overrides $options(-tls-overrides) \
            -proxy $options(-proxy)
        tacky::xmpp::session::connect $Handle
    }

    method close {} {
        if {$Handle ne ""} { catch {tacky::xmpp::session::close $Handle} }
        set connState disconnected
    }

    method writeStanza {stanza} {
        if {$options(-ondebugstanza) ne ""} {
            {*}$options(-ondebugstanza) out $stanza
        }
        jlog debug "stanza out" -stanza $stanza
        tacky::xmpp::session::send [$self Handle] $stanza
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
                    catch {tacky::xmpp::session::handled $h [dict get $ev h]}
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
                jlog log [dict get $ev level] [dict get $ev text] -obj ::tacky::xmpp::session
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
tacky::type conn {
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
    # Handed to a configured session at once, as -resource is: a server may end
    # the streams of an account whose password changed and drop its FAST
    # tokens, and the session's own redial must have the new password then.
    option -password -default "" -configuremethod SetLive
    option -anonymous -default 0
    option -sasl2 -default auto
    option -sasl-pin -default ""
    option -onsaslpin -default ""
    option -check-only -default 0
    option -onauthenticated -default ""
    # Handed to a configured session at once, for its own redial (-onreplaced).
    option -resource -default "" -configuremethod SetLive
    # XEP-0388 / XEP-0484; see the header. Read at each connect, as the
    # password is, so a token stored while connected is what the next dial
    # presents.
    option -user-agent-id -default ""
    option -device-name -default ""
    # The client's name (backend's -client-name): <software/> in the SASL2
    # user agent and the Bind 2 tag. "" leaves the library's default.
    option -software -default ""
    option -bind-tag -default "" -configuremethod SetLive
    # RFC 6120 §4.7.4: the user's language (a BCP 47 tag) as the stream
    # header's xml:lang; "" for none. Read at each connect.
    option -lang -default ""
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
    # Our stanzas the server acknowledged, as sent: {*}$cmd $stanzas. And
    # one dropped unsent: {*}$cmd $stanza $tooLarge $error $condition. The
    # modules' alone; the host does not hear them.
    option -onacked -default ""
    option -onrefused -default ""
    # Called on SASL/bind failure; receives message string
    option -onautherror -default ""
    # Called when the server rejects the bind with <conflict/>; the handler
    # is expected to pick a new resource and reconnect
    option -onresourceconflict -default ""
    # Called with no arguments when another stream took this one's place
    # (a stream <conflict/>), once per window; see the header
    option -onreplaced -default ""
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
    # The liveness knobs (session/liveness.tcl; the header says what each bounds).
    # The defaults are the contract's for every host; a test shortens them.
    option -ack-timeout -default 60000
    option -probe-grace -default 1000
    option -resume-timeout -default 5000
    option -ping-interval -default 90000
    # 0: no stream management, even when offered (see the header).
    option -sm -default 1
    # XEP-0495 Happy Eyeballs over the SRV targets (see the header).
    option -happy-eyeballs -default 1
    # XEP-0509 Initial Authentication Pipelining (see the header).
    option -iap -default 0
    option -iap-kept -default ""
    option -oniapkept -default ""
    # Permit SASL on a starttls connection whose server never offers
    # <starttls/>; see tacky/xmpp/client/installation.tcl's -allow-plain. Off by default.
    option -allow-plain -default 0
    # Extra trust anchors, PEM files; see the header. Read at each connect,
    # so the files are what count, not what they said when the option was set.
    option -tls-ca -default ""
    # The certificates the user accepted although they do not verify, and
    # who hears of one refused; see the header (CERTPIN). A change reaches a
    # session already configured at once (SetLive): its own
    # automatic reconnects dial with the stored settings, so a pin the user
    # took back would otherwise stay accepted until the next `connect`.
    option -tls-overrides -default {} -configuremethod SetLive
    # A SOCKS5 proxy in front of the dial; see the header. Read at each
    # connect: account.tcl restarts a live connection whose route changed.
    option -proxy -default ""
    option -oncertificate -default ""
    # Accepted and ignored since the session left the core; gone after one
    # release.
    option -core -default ""

    # Event callback: {*}$cmd conn <Event> ...
    option -emit -default ""

    # The full JID assigned by the server after binding (read-only). The
    # last one bound, kept while the stream is down for the modules that
    # address from it; `bound_jid` is the live one.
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
    # When the session was bound: ReadyAt of its first stream, never the
    # same for two.
    variable BoundAt 0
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
    # The old session's room joins a fresh session held back instead of
    # replaying them (sm.tcl FreshReplay), as its ready event had them, for
    # muc.tcl to take at <Ready> (TakeRejoins).
    variable Rejoins {}
    # Whether -oninterrupted has been told about the interruption under way:
    # the conn_error says it first, the `waiting` state that follows must
    # not say it again, and an extension that skips the error still says it
    # once. Cleared at `connected`.
    variable interruptedTold 0
    # The full JID of the current stream's session, as the last ready gave
    # it; "" from the moment the stream goes. `bound_jid` answers it and
    # conn <Bound> says each change (see the header).
    variable BoundJid ""

    constructor {args} {
        $self configurelist $args
    }

    destructor {
        # As bareconn's: the footer goes out before the handle does. Not from
        # a suspended session, though: that one was left without a footer on
        # purpose, so the server keeps it, and a close here would end it
        # after all (the destructor runs at `storage lock` and at exit).
        if {$Handle ne ""} {
            if {$connState ni {disconnected suspended}} { catch {tacky::xmpp::session::close $Handle} }
            catch {tacky::xmpp::session::destroy $Handle}
        }
    }

    method Handle {} {
        if {$Handle eq ""} {
            set Handle [tacky::xmpp::session::open -command [mymethod OnEvent] -core $options(-core)]
            if {$ConsoleBacklog} {
                tacky::xmpp::session::console_ring $Handle $ConsoleBacklog $CONSOLE_BACKLOG_BYTES
            }
            if {$ConsoleOn} { tacky::xmpp::session::console $Handle 1 }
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
        return [tacky::xmpp::session::console $Handle $ConsoleOn]
    }

    # The console's backlog (see the header).
    method console_backlog {n} {
        if {![string is entier -strict $n] || $n < 0} {
            error "console_backlog: expected a count, got \"$n\""
        }
        set ConsoleBacklog [expr {$n + 0}]
        if {$Handle ne ""} {
            tacky::xmpp::session::console_ring $Handle $ConsoleBacklog $CONSOLE_BACKLOG_BYTES
        }
        return $ConsoleBacklog
    }

    # See the header.
    variable AuthFailure {condition "" text ""}
    method auth_failure {} { return $AuthFailure }

    method connected_since {} {
        if {$connState ne "connected"} { return 0 }
        return $ReadyAt
    }

    method session_since {} {
        if {$connState ne "connected"} { return 0 }
        return $BoundAt
    }

    # A request (an iq get or set, by its id and its `to`, "" for the
    # server) the host gave up on: off the session's queues, so it is not
    # written when the link returns nor replayed (session withdraw). How
    # many came off, {unwritten written}: the second may have arrived.
    method withdraw {id {to ""}} {
        if {$Handle eq ""} { return {0 0} }
        return [tacky::xmpp::session::withdraw $Handle $id $to]
    }

    # The ack contract (the header): everything the
    # session handed to the host is on disk, so the acks it has been
    # deferring go out. Nothing before the first connect: no session, no
    # deferred acks.
    method durable {args} {
        if {$Handle eq ""} return
        tacky::xmpp::session::durable $Handle
        return
    }

    # The count of the last stanza a handler deferred (OnEvent), "" for
    # none: handed to the session as handled now that what was held has
    # been through its handler, so a Durable can cover it.
    variable DeferredH ""
    method ReleaseDeferred {args} {
        set h $DeferredH
        set DeferredH ""
        if {[dict getdef $args -drop 0]} return
        if {$h eq "" || $Handle eq ""} return
        catch {tacky::xmpp::session::handled $Handle $h}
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

    method SetLive {option value} {
        set options($option) $value
        # Stored for the session's next dial, its own retries included; the
        # live connection is left alone (the session's configure).
        if {$Configured && $Handle ne ""} { $self ConfigureSession 0 }
    }

    # Start (or restart) a connection with the current options. A live
    # connection is abandoned, a scheduled reconnect cancelled.
    method connect {} {
        $self ConfigureSession 1
        $self SetConnState connecting
        tacky::xmpp::session::connect $Handle
    }

    # Hand the session the current options; $announce logs where it dials.
    method ConfigureSession {announce} {
        lassign [dial_endpoint $options(-host) $options(-url) $options(-connect-host) \
            $options(-port) $options(-tls)] endpoint line
        if {$announce} { jlog inform $line }
        # Only when set, so a session that uses neither takes the settings
        # an older extension knows.
        set oauth {}
        if {$options(-oauth-token) ne ""} { lappend oauth -oauth-token $options(-oauth-token) }
        if {$options(-oauth-discover)} { lappend oauth -oauth-discover 1 }
        if {$options(-lang) ne ""} { lappend oauth -lang $options(-lang) }
        if {$options(-anonymous)} { lappend oauth -anonymous 1 }
        if {$options(-check-only)} { lappend oauth -check-only 1 }
        lappend oauth -sasl2 $options(-sasl2) -sasl-pin $options(-sasl-pin)
        tacky::xmpp::session::configure [$self Handle] \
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
            -sm $options(-sm) \
            -happy-eyeballs $options(-happy-eyeballs) \
            -iap $options(-iap) \
            -iap-kept $options(-iap-kept) \
            -allow-plain $options(-allow-plain) \
            -tls-ca-pem [tls_ca_pem $options(-tls-ca)] \
            -tls-overrides $options(-tls-overrides) \
            -proxy $options(-proxy) \
            -user-agent-id $options(-user-agent-id) \
            -device-name [device_name $options(-device-name) [device_hidden $options(-proxy) \
                $options(-host) $options(-connect-host) $options(-url)]] \
            -software $options(-software) \
            -bind-tag $options(-bind-tag) \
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
        if {$Handle ne ""} { catch {tacky::xmpp::session::close $Handle} }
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
        set did [tacky::xmpp::session::suspend $Handle]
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
        set did [tacky::xmpp::session::network_changed $Handle]
        if {$did} { jlog inform "network changed; checking the connection" }
        return $did
    }

    # XEP-0352. Remembered by the session and re-sent on every ready stream,
    # so it may be called before connect and survives a resume.
    # The client's set_active passes the flag alone (`set_active 1`), for the
    # backend's fan-out and for the wire's `conn set_active -acc A -active 1`
    # alike; a Tcl caller may still pass it as options, in any order.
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
        tacky::xmpp::session::active [$self Handle] $on
        return
    }

    # Whether the host has a network. Same two spellings as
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
        set did [tacky::xmpp::session::online [$self Handle] $on]
        if {$did} {
            jlog inform [expr {$on ? "network back; reconnecting" : "no network; holding the session"}]
        }
        return $did
    }

    method features {args} { return $Features }
    method inline {args} { return $Inline }

    # The room joins the fresh session held back (Rejoins), taken off: each
    # is handed to the room module once.
    method TakeRejoins {} {
        set r $Rejoins
        set Rejoins {}
        return $r
    }

    # The full JID the current session is bound to, "" with no stream (see
    # the header). A request on the wire: -command gets the answer.
    method bound_jid {args} {
        if {[dict exists $args -command]} {
            {*}[dict get $args -command] $BoundJid
            return
        }
        return $BoundJid
    }

    # The bind the JID said is from: 0 with no stream.
    method BoundSince {} { expr {$BoundJid eq "" ? 0 : $BoundAt} }

    # Says the bound JID when it changed, or on every ready ($always).
    method SetBound {jid {always 0}} {
        if {$jid eq $BoundJid && !$always} return
        set BoundJid $jid
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <Bound> -jid $jid -session_since [$self BoundSince]
        }
    }

    # Whether the current session's server offered XEP-0352. $Features is
    # the last list the session reported (over SASL2 + Bind 2, the bind's
    # inline features until the server's own come), and the session's
    # status, which reads the stream's current list, is asked as well.
    method csi_supported {args} {
        if {"urn:xmpp:csi:0" in $Features} { return 1 }
        if {$connState ne "connected" || $Handle eq ""} { return 0 }
        set st {}
        catch {set st [tacky::xmpp::session::status $Handle]}
        return [expr {[dict exists $st csi] && [string is true -strict [dict get $st csi]]}]
    }

    method state {args} {
        return $connState
    }

    method isReady {} {
        return [expr {$connState eq "connected"}]
    }

    # The session's own account of itself, as tacky::xmpp::session::status gives it:
    # state, connected, ready, sm_enabled, encrypted, resumable, csi, unacked,
    # pending, durable_h, attempt, retry_in_ms, last_error, last_heard_ms,
    # slept and link. Empty
    # before the first connect.
    # What the integration suites read where they once had `[c sm] getInfo`.
    method status {args} {
        if {$Handle eq ""} { return {} }
        return [tacky::xmpp::session::status $Handle]
    }

    # Re-emit current state for `tacky observe` (initial-state sync on attach).
    # A notify in the schema: the answer is the event, and a host's binding
    # sends it without a token.
    method pull {args} {
        if {$options(-emit) eq ""} return
        array set opts $args
        switch -- $opts(-event) {
            <State> {
                set extra {}
                if {$connState eq "waiting" && $retryAt ne ""} {
                    set attempt 0
                    catch {set attempt [dict get [tacky::xmpp::session::status $Handle] attempt]}
                    set extra [list -retry_in [expr {max($retryAt - [tacky::clock milliseconds], 0)}] \
                        -attempt $attempt]
                }
                {*}$options(-emit) conn <State> -state $connState {*}$extra
            }
            <ConnError> {
                if {$lastError ne ""} {
                    {*}$options(-emit) conn <ConnError> -message $lastError
                }
            }
            <Bound> {
                {*}$options(-emit) conn <Bound> -jid $BoundJid -session_since [$self BoundSince]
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
        # The stream is gone with any state but connected: so is its JID,
        # said before the state, so a host reading `bound_jid` on <State>
        # reads "".
        if {$s ne "connected"} { $self SetBound "" }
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
        tacky::xmpp::session::send [$self Handle] $stanza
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
                    set attempt [dict get [tacky::xmpp::session::status $h] attempt]
                    if {$retryIn eq ""} {
                        # An extension from before the wait was announced:
                        # its schedule is -backoff, mirrored here.
                        set idx [expr {min(max($attempt - 1, 0), [llength $options(-backoff)] - 1)}]
                        set retryIn [lindex $options(-backoff) $idx]
                    }
                    set retryAt [expr {[tacky::clock milliseconds] + $retryIn}]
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
                    $self Interrupted [if {$lastError ne ""} {string cat $lastError} else {string cat "no network"}]
                } else {
                    set retryIn ""
                    set retryAt ""
                    $self SetConnState $s
                }
            }
            ready {
                set resumed [dict get $ev resumed]
                set ReadyAt [tacky::clock milliseconds]
                if {!$resumed || $BoundAt == 0} { set BoundAt [expr {max($ReadyAt, $BoundAt + 1)}] }
                set options(-bound-jid) [dict get $ev jid]
                $self SetBound [dict get $ev jid] 1
                # An older extension has no features key; {} then.
                set Features {}
                if {[dict exists $ev features]} {
                    set Features [dict get $ev features]
                }
                set Inline {}
                if {[dict exists $ev inline]} {
                    set Inline [dict get $ev inline]
                }
                set Rejoins [dict getdef $ev rejoins {}]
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
            features {
                # The server's own features once the stream is ready (Bind 2
                # signs in before them): they replace what Ready carried.
                set Features [dict get $ev features]
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <Features> -features $Features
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
                # resend it forever. A handler that only holds the stanza for
                # someone else (a stream handed over, tacky_client
                # HoldStanza) answers "defer": its count waits for
                # `ReleaseDeferred`, once the stanza has been handled.
                set said ""
                try {
                    if {$options(-onstanza) ne ""} {
                        set said [{*}$options(-onstanza) $stanza]
                    }
                } finally {
                    if {$said eq "defer"} {
                        set DeferredH [dict get $ev h]
                    } else {
                        catch {tacky::xmpp::session::handled $h [dict get $ev h]}
                    }
                }
            }
            acked {
                if {$options(-onacked) ne ""} {
                    {*}$options(-onacked) [dict get $ev stanzas]
                }
            }
            refused {
                # A queued stanza the new stream refused when it flushed
                # (its server's limit smaller than the one it was checked
                # against), or one the server ended the stream over (the
                # condition of its stream error): dropped, never to be acked.
                if {$options(-onrefused) ne ""} {
                    {*}$options(-onrefused) [dict get $ev node] [dict get $ev too_large] \
                        [dict get $ev text] [dict getdef $ev condition ""]
                }
            }
            console {
                # Redacted and bounded already (the session's console.tcl);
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
                if {[catch {tacky::xmpp::session::fast_token_stored $h $token} err]} {
                    jlog warn "the session did not take the stored FAST token: $err"
                }
            }
            sasl_pin {
                # The account's sign-in reached more than its pin said:
                # here for the next configure, through -onsaslpin for the
                # account's row. A store that fails leaves the row's pin
                # where it was, never lower.
                set options(-sasl-pin) [dict get $ev pin]
                if {$options(-onsaslpin) ne ""} {
                    if {[catch {{*}$options(-onsaslpin) $options(-sasl-pin)} err]} {
                        jlog warn "the sign-in pin could not be stored: $err"
                    }
                }
            }
            iap_kept {
                # XEP-0509: what the session keeps for its next dial, here
                # for the next configure and through -oniapkept for the next
                # process. A store that fails costs a later process one
                # round trip, nothing more.
                set options(-iap-kept) [dict get $ev kept]
                if {$options(-oniapkept) ne ""} {
                    if {[catch {{*}$options(-oniapkept) $options(-iap-kept)} err]} {
                        jlog warn "the config version kept (XEP-0509) could not be stored: $err"
                    }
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
                # No URL: ejabberd, which offers its own X-OAUTH2 and no
                # OAUTHBEARER to discover with (sasl.tcl PickFailed).
                if {[dict get $ev url] eq ""} {
                    jlog inform "OAuth: the server offers X-OAUTH2 and no OAUTHBEARER (ejabberd)"
                } else {
                    jlog inform "OAuth authorization server: [dict get $ev url]"
                }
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
                # The one failure of these a person can do something about:
                # a linked device whose token the WebSocket fallback cannot
                # take (sasl.tcl Unusable), retried in case the XMPP ports
                # are back.
                set code {}
                if {[dict getdef $ev condition ""] eq "token-unusable"} { set code {-code TOKEN_UNUSABLE} }
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <ConnError> -message $msg {*}$code
                }
                $self Interrupted $msg
            }
            resource_replaced {
                jlog inform "[$self Where]: replaced by another stream on our resource; asking for another resource"
                if {$options(-onreplaced) ne ""} {
                    {*}$options(-onreplaced)
                }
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
            authenticated {
                if {$options(-onauthenticated) ne ""} { {*}$options(-onauthenticated) }
            }
            auth_error {
                set msg [dict get $ev reason]
                set lastError $msg
                set AuthFailure [dict create condition [dict getdef $ev condition ""] \
                    text [dict getdef $ev text ""]]
                # A bind refused with <conflict/>: another resource is the
                # answer. A stream ended with <conflict/> ("stream error:
                # conflict ...") that the session gave up on after being
                # replaced again and again is an auth end like any other.
                if {[dict get $ev condition] eq "conflict" && $options(-onresourceconflict) ne ""
                        && ![string match "stream error:*" $msg]} {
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
                # replaced: given up after other streams took this one's place
                # again and again (signed in elsewhere), not a refused sign-in.
                set replaced 0
                if {[dict exists $ev replaced] && [string is true -strict [dict get $ev replaced]]} {
                    set replaced 1
                }
                # code: what a host matches on rather than the message's
                # text, since 1.3.0-rc1: NO_ANONYMOUS for an anonymous
                # session on a server that offers no SASL ANONYMOUS;
                # POW_REQUIRED when its server asks for a proof of work
                # none was sent for (or this client could not solve it),
                # POW_REJECTED when the one sent was refused. Since 1.3.7:
                # SASL2_REQUIRED for an account that requires SASL2 (its
                # `sasl2`, on by default) on a server that offers none,
                # nothing sent; SASL2_ONLY for one with `sasl2` off on a
                # server that offers SASL2 alone. Since 1.3.8
                # DOWNGRADE_REFUSED for an offer below what the account
                # signed in with before (its pin), nothing sent; since
                # 1.5-rc7 also for a SCRAM challenge that names another offer
                # or TLS version than ours (XEP-0474, XEP-0515), no proof sent.
                # CERT_PINNED_ONLY when the certificate only a pin let
                # through and the offer has nothing the pin allows (sasl.tcl's
                # certificate-pin rule: SCRAM, or PLAIN with `sasl2` 0), nothing sent.
                # Since 1.5.0 TOKEN_UNUSABLE for a linked device (a FAST token
                # and no other credential) whose token this stream cannot
                # take, no SASL2 or no FAST offered: nothing sent, token kept.
                set code ""
                switch -- [dict getdef $ev condition ""] {
                    no-anonymous { set code NO_ANONYMOUS }
                    downgrade { set code DOWNGRADE_REFUSED }
                    pinned-certificate { set code CERT_PINNED_ONLY }
                    sasl2-required { set code SASL2_REQUIRED }
                    sasl2-only { set code SASL2_ONLY }
                    token-unusable { set code TOKEN_UNUSABLE }
                    pow-required { set code POW_REQUIRED }
                    pow-rejected { set code POW_REJECTED }
                }
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <AuthError> -message $msg -relink $relink -replaced $replaced \
                        -code $code
                }
                if {$options(-onautherror) ne ""} {
                    {*}$options(-onautherror) $msg
                }
            }
            pow {
                # An anonymous login's proof of work (sasl.tcl, since
                # 1.3.0-rc1): solving, progress, solved or failed.
                if {$options(-emit) ne ""} {
                    {*}$options(-emit) conn <PowProgress> -state [dict get $ev state] \
                        -difficulty [dict get $ev difficulty] -tries [dict get $ev tries] \
                        -elapsed_ms [dict get $ev elapsed_ms]
                }
            }
            log {
                # The session's own diagnostics, under ::tacky::xmpp::session and
                # prefixed with the endpoint so a log with two accounts tells
                # them apart; jlog's level for ::tacky::xmpp::session decides what
                # is kept.
                jlog log [dict get $ev level] "[$self Where]: [dict get $ev text]" -obj ::tacky::xmpp::session
            }
        }
    }
}
