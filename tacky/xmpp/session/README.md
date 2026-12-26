# tacky/xmpp/session: the XMPP session in Tcl

The session is Tcl, the stream is Rust. Rust (tacky-core, the stream
core) turns a secured connection into elements and back: resolving (SRV,
host-meta), connecting (TCP, STARTTLS, direct TLS, WebSocket), TLS (rustls,
pins and exceptions inside the verifier, channel-binding bytes), the bounded
XML reader and writer. Everything an element *means* is here: the stream
header and its checks, SASL and SASL2, SCRAM, FAST, OAuth, bind and Bind 2,
stream management, CSI, liveness, redirects, the component handshake, the
console. The design of record is the stream-core design of 2026-10-07; this
file is the contract between the files of this directory.

## The seam: `tacky::xmpp::session` does not change

connection.tcl's `conn` and `bareconn` talk to `::tacky::xmpp::session` alone, and
keep doing so. The commands and the event dicts are those the Rust session
answered to, field for field (connection.tcl's header of the seam, and
tests/client/mock_session.tcl); the namespace was `::tacky::session` until
2026-10-07, and only its name changed:

    tacky::xmpp::session::open -command CB            -> handle (tackysessionN)
    tacky::xmpp::session::configure H ?-option value ...?
    tacky::xmpp::session::connect H | close H | destroy H
    tacky::xmpp::session::send H NODE ?QUEUE? | withdraw H ID ?TO? -> N | handled H N | durable H | durable_all
    tacky::xmpp::session::suspend H | network_changed H       -> 0|1
    tacky::xmpp::session::active H 0|1 | online H 0|1          (online -> 0|1)
    tacky::xmpp::session::console H 0|1 -> backlog | console_ring H COUNT ?BYTES?
    tacky::xmpp::session::console_backlog H -> list of {dir xml bytes ts}
    tacky::xmpp::session::status H -> dict state connected ready sm_enabled encrypted
                                     cert_exception resumable csi unacked pending durable_h attempt
                                     retry_in_ms last_error last_heard_ms slept address {..} link {..}
    tacky::xmpp::session::fast_token_stored H TOKEN
    tacky::xmpp::session::finishing SCRIPT

`destroy` lets a polite close already under way finish first (the core's
`tacky::core::stream finish`: what was queued and the footer written, the
server's footer read, so the server has read ours, waited for until shortly
before the bound, and the TLS close_notify written), blocking
`CLOSE_WAIT_MS` (1000) at most, then cuts; a stream nobody closed is cut at
once. Inside `finishing SCRIPT` every destroy shares one such deadline, so a
host quitting with several accounts closes them all and then destroys them
within `CLOSE_WAIT_MS` in all (tacky_type's destructor does). The bound sits
under the embed API's own (tacky_destroy's TACKY_REAP_MS, 2 s; tackyd's stop,
15 s), which the stores' close must fit in too.

    CB is called as {*}CB H EVENT, EVENT one of
      {type state state S}
      {type ready jid J resumed 0|1 features {..} inline {..} rejoins {NODE ..}}
      {type features features {..}}   the server's own, after Ready
      {type stanza h N node NODE}
      {type acked stanzas {NODE ..} ops {..}}
      {type refused node NODE op OP too_large 0|1 text T condition C}
      {type conn_error reason R condition C retry_in_ms N}
      {type disconnected reason R condition C}
      {type auth_error reason R condition C relink 0|1 replaced 0|1 ?text T?}
                                      text: the server's words in its <failure/>, when it sent any
      {type authenticated}            -check-only: the password was taken; the stream closes
      {type resource_replaced reason R}   the first stream <conflict/> of a
                                      window: bind another resource next
      {type log level L text T}
      {type pow state solving|progress|solved|failed difficulty N tries N elapsed_ms N}
                                      an anonymous login's proof of work (sasl.tcl)
      {type fast_token token T mechanism M expiry E}
      {type fast_token_rejected condition C token T}
      {type fast_token_used count N token T}
      {type oauth_discovery url U scope S}
      {type oauth_token_rejected condition C}
      {type certificate_untrusted host H reason R sha256 S subject S issuer I
            not_before N not_after N detail D}
      {type console dir in|out xml X bytes N ts T}

`close` (a host's sign-out, `account disable`) and a resume the server
refuses drop the resume id, never the unacknowledged queue: what the server
may not have had -- a message above all -- goes out again on the next fresh
session, as a message is never dropped. Not all of it: not the presence the
old session broadcast, nor a request the old stream had answered, nor a
room's join on a client stream: the joins are held and handed up as the
ready event's `rejoins` (oldest first; a leave queued after a join to the
same room takes it back and is replayed), for the room module to judge
(muc.tcl OnFreshStream), since the fresh session joins its rooms itself
and a second join has the room replay its history once more (sm.tcl
FreshReplay). A room's message (groupchat, to the room) goes up there too,
after the joins, for the room module to write once the session is an
occupant again: a server may bind the fresh session a new resource, and a
room refuses a message from a non-occupant. So does a room's private
message (to room/nick, with XEP-0045's muc#user <x/>), whether it was out
unacknowledged or queued while no stream was up (sm.tcl HoldRoomPms). Nor a request the host
withdrew (`withdraw H ID ?TO?`: its iq timeout answered the caller, so the
server is not to get it later), which comes off the pending and the
unacknowledged queue alike.

`send H NODE 0` (since 1.5.0) keeps nothing for a later stream: 1 when the
stanza was handed to this ready one, 0 when it was dropped for want of one.

The `-option`s of `configure` are the ones the Rust session's settings took
(ext/core/tackycore.c's SettingsCmd until 2026-10-07), with the same names,
defaults and words for what is wrong; the session reads them from its own dict
now. tests/tcl/test_session.tcl is the contract suite: green on the Rust session
before, green on this one after. `-core` is accepted and ignored by `open`, and
`core_open` and `core_close` are no-op stubs in connection.tcl, for one release.
Two words are the Tcl session's own: `-mode component` needs `-port` (no
fallback to 5222), and `-ping-to DOMAIN` (default "": the keepalive's ping
goes to `-domain`) names where the XEP-0199 ping goes; a component stream,
whose `-domain` is its own, is pinged only when it is set, the ping carries
`from` = `-domain`, and only an answer from DOMAIN counts. `-addresses
{{HOST PORT} ..}` (since 1.5.0) stands in for `-host` and `-port`: several
addresses of one server, a dial that ends before Ready followed at once by
one to the next, the backoff once each has been tried, a stream error that
refuses (`REFUSALS`) staying at the address that said it (session.tcl
NextAddress); `status`'s `address` is the one in use or dialled next,
`{host H port P}`, "" for an SRV or WebSocket dial. `-sm 0` (default
1) asks for no XEP-0198 even when the server offers it: no `<enable/>` and
no `<resume/>`, on either path. `-iap` (XEP-0509 Initial Authentication
Pipelining, pipelining.tcl) and `-happy-eyeballs` (XEP-0495, eyeballs.tcl) are
booleans, 0 by default: `-happy-eyeballs 1` has the core race each SRV
priority's targets, and `-iap 1` sends a redial's SASL2 `<authenticate/>`
with the stream open where an earlier stream advertised a config version
(both since 1.2.0). `-anonymous 1` (since 1.3.0-rc1) signs in with SASL
ANONYMOUS (RFC 4505) and nothing else, over SASL2 with an inline Bind 2
where the SASL2 offer lists ANONYMOUS, else RFC 6120 SASL and the bind
after the restart, never FAST, no username or password, no `from` in the
header, a proof of work the features ask for solved first: Ready
checks only the bound JID's domain, the server having picked the
localpart, and an offer without ANONYMOUS ends in `auth_error` with the
condition `no-anonymous` (sasl.tcl's header); its `<enable/>` asks for no
resumption (sm.tcl EnableNode). `-sasl2` (since 1.3.7) picks the SASL:
`auto` (the default) SASL2 when offered, else RFC 6120 SASL; `require`
SASL2 or an `auth_error` with the condition `sasl2-required` before any
credential goes out; `off` RFC 6120 SASL even when SASL2 is offered
(`sasl2-only` when it alone is), never pipelined. An anonymous or
OAuth-discovery dial is `auto` whatever it says, and `require` is `auto`
on a WebSocket stream (ejabberd offers no SASL2 there; sasl.tcl's header).
`-check-only 1` (since 1.5.0) is a dial that asks whether the server takes
the password: under the same mechanism, pin and channel-binding rules, tried
as a sign-in tries it (a password SASLprep changes once more as it is), with
no `<user-agent/>`, FAST token request, XEP-0480 upgrade, resume
or bind, and at the `<success/>` it emits `authenticated` and closes.

## Files and owners

| file | holds |
|---|---|
| session.tcl | `::tacky::xmpp::session`: the public commands above; per-handle state (`disconnected connecting authenticating binding connected waiting suspended offline`, Rust's eight); the pending send queue, flushed paced against the stream's `queued_out`; Ready; the end of a connection split into transport and auth outcomes; `status`; the `link` dict; event emission in the order the hosts rely on (a credential event before `disconnected`, `conn_error` before `waiting`) |
| stream.tcl | one dial over `tacky::core::stream`: the generation guard (a dying handle's events are ignored), the header and its checks (R21), the restart after `<success/>`, dispatch of inbound elements by phase, `<stream:error/>` with `see-other-host` and `see-other-uri` (R19), the component handshake (R22), bare mode |
| sasl.tcl | RFC 6120 SASL and XEP-0388 SASL2: mechanism policy (R2), XEP-0440 types, XEP-0474 (R4), XEP-0515's TLS version, PLAIN only under TLS, the exception rule (R3), OAUTHBEARER and X-OAUTH2 with discovery (R8), XEP-0480 tasks (R9), `<user-agent/>`, the one-round-trip `<authenticate/>` carrying Bind 2 and the SM request (R1) |
| scram.tcl | SCRAM-SHA-1 and SCRAM-SHA-256 with -PLUS (R5): pure procedures over tacky::crypto |
| fast.tcl | XEP-0484: HT-SHA-256-{EXPR,ENDP,NONE} proofs (R6), which token to ask for, the stored and issued lifecycle (R7) |
| bind.tcl | RFC 6120 bind and the Bind 2 request (XEP-0386: tag, inline `<enable/>`, carbons, `<inactive/>`), the bound-JID check and `<conflict/>` (R10), the inline features and their provisional status (R16) |
| sm.tcl | XEP-0198: counters, the unacked queue with op ids, `handled`, `durable` and `base_h` (R11), `<r/>` coalescing (R12), the window (R13), resume and replay (R14), h sanity (R15); without it, a client stream's sends confirmed by the answer to an XEP-0199 ping on the same schedule (RFC 6120 §10.1), the same `acked` event, nothing kept past the connection |
| csi.tcl | XEP-0352: the active word, said inline, after Ready, again on resume, held while features are provisional (R16) unless the server's own said earlier in the session |
| liveness.tcl | the watchdog, backoff, offline hold and hedges, the fast-failure cap, probes with SRTT grace, idle keepalive, the wake check (5 s in front, 30 s away, none in the offline hold; the wall clock ahead of the monotonic one by over 10 s: the process slept, a stalled loop is none), when the link was last heard and whether the process slept since (`status`: last_heard_ms, slept), redial at once, `network_changed`, `online` (R17, R18) |
| pipelining.tcl | XEP-0509, a skeleton since 1.1.6: the `<config-version/>` feature and element, the mismatch failure, empty hooks; called from no dial |
| eyeballs.tcl | XEP-0495, a skeleton since 1.1.6: SRV priority groups and RFC 8305's family interleave as pure procs, an identity hook; called from no dial (the dial is the stream core's) |
| proxy.tcl | not in the package, the client loads it: the account's SOCKS5 proxy, for its stream and its HTTP transfers |
| console.tcl | redaction on nodes, the 64 KiB cut, the ring by count and bytes (R23); nothing is kept or emitted while off; no credential ever in a log (R24) |

The directory is the package `tacky::xmpp::session` (session_pkg.tcl names
its files; tacky/xmpp/pkgIndex.tcl points at it), which
tacky/xmpp/client/installation.tcl requires before the client's modules and a
component host requires alone. Every file is one
`namespace eval ::tacky::xmpp::session::<file>` of procs taking the session handle
`S` first; none keeps global state outside `::tacky::xmpp::session::State(S)`.

## The internal contract

A session handle `S` is `tackysessionN`. Its state is one dict,
`::tacky::xmpp::session::State($S)`, read with `[Get $S key]` and written with
`[Set $S key value]` (session.tcl). The keys every file may read:

    config      the configure dict (-domain, -username, -password, -resource,
                -device-name, -fast-token ..., as settings.rs names them)
    stream      the live tacky::core::stream handle, "" when none
    generation  the dial's generation; an event for another is dropped
    link        [tacky::core::stream info]: transport host port tls_version cipher
                encrypted exception pinned certificate ...
    phase       "" (before OPEN) | header | features | handshake | sasl | bind | sm | ready
    features    the current <stream:features/> node, or the Bind 2 inline list
                while provisional (bind.tcl says which; csi.tcl reads it)
    provisional 1 while `features` stands in for the server's own
    jid         the bound JID after bind, "" before
    sm          sm.tcl's dict (id, durable_h, handled_h, base_h, delivered_h, unacked,
                sent_h across dials; enabled, received, outbound, resume flags per dial)
    fast        fast.tcl's dict (stored token, issued token, mechanism, expiry, count)
    liveness    liveness.tcl's dict (deadlines against [tacky::core::stream now], attempt, srtt)
    console     console.tcl's dict (on, ring, count, bytes)
    inline      what Bind 2 enabled inside the authentication, a list of namespaces
                (bind.tcl sets it; {} on the RFC 6120 path, on a resume, before Ready)
    auth        what the sign-in negotiated, for `status`'s link: a dict of
                sasl_mechanism channel_binding sasl2 fast bind2 (sasl.tcl and
                bind.tcl set the keys they know; session.tcl clears it per dial)
    scramkeys   sasl.tcl's {hash salt iterations} -> {ClientKey ServerKey} for the
                configured password (fast::Configure drops it when -password changes)
    mode        client | bare | component, from `config` (-mode)
    encrypted   1 when the link is under TLS (the `open` event's link says)
    max_bytes   the server's XEP-0478 limit this dial's last features set
                (stream.tcl's Limits; 262144 when they advertised none), "" before
                any; cleared at each dial
    held_max    max_bytes as the last stream to become Ready had it (and its
                features after Ready), what `send` checks a held stanza against;
                "" (the fallback) before any

Namespaces: the seam's commands and `Get`/`Set` are `::tacky::xmpp::session::*`
(session.tcl); every other call above lives in its file's namespace, session.tcl's
own in `::tacky::xmpp::session::session`. Each file opens its namespace with
`namespace path ::tacky::xmpp::session`, so `Get $S k`, `session::End $S ...`,
`sm::Count $S $node` resolve from any of them (Tcl 9 resolves a relative
qualified name through the path).

Calls across files (each file implements the ones under its name; a caller
may assume them):

    session.tcl   Emit S EVENT                 deliver one event dict to the host's CB
                  Send S NODE                  write one element now (no SM counting;
                                               negotiation traffic); -> wire bytes
                  Queue S NODE ?OP?            a stanza to count and send under SM, or
                                               to hold while not ready (the pending queue)
                  End S transport|auth REASON CONDITION ?RELINK?
                                               the connection is over: liveness decides
                                               the next step, the right events go out
                  Ready S RESUMED              bound or resumed: features/inline known,
                                               the host gets {type ready ...}
    stream.tcl    Dial S                       a new tacky::core::stream from `config`; events
                                               arrive at OnStream S GEN H KIND DATA
                  Restart S                    tacky::core::stream open after <success/>
                  Phase S PHASE                set `phase`; dispatch follows it
                  Header S ATTRS               the header node to open with (component and
                                               bare modes included)
                  Limits S FEATURES            XEP-0478: the features' <max-bytes/>, else
                                               262144, set on the stream (`limit`) and kept
                                               as `max_bytes`; called at every set of
                                               features (OnFeatures, sasl's PostAuth, the
                                               server's own after Ready), never for a
                                               component
    sasl.tcl      Begin S FEATURES -> 0|1      pre-auth features seen: start SASL2 or SASL (a
                                               policy refusal is End S auth REASON); 0 when the
                                               features offer neither, for the caller to end the
                                               stream (client) or hand them over (bare)
                  Handle S NODE -> 0|1         an inbound element during `phase sasl`
                                               (1 consumed), the post-auth features after a SASL2
                                               <success/> that bound nothing included. Outcomes:
                                                 bind::Inline S SUCCESS (a SASL2 <success/> that
                                                                         resumed or bound)
                                                 sm::Inline S FAILED   (<failed/> in a <success/>
                                                                        that bound nothing)
                                                 fast::Issued S NODE | fast::Invalidated S
                                                 session::End S auth REASON CONDITION ?RELINK?
                                                 stream::Restart S     (RFC 6120 <success/>)
                                                 sm::Begin S | bind::Begin S FEATURES (the post-auth
                                                                         features after SASL2: the
                                                                         resume when Resumable and
                                                                         <sm/> is offered, else bind)
                                               It calls sm::Request S for the inline <resume/> only
                                               when sm::Resumable and the offer's <inline/> has <sm/>
                  Mechanisms S FEATURES -> MECH | {error REASON}  the policy's pick, for tests
                  sasl keeps oauth_dead (the OAuth token a server refused) across dials
    scram.tcl     (pure procedures, no session state; HASH is sha-1|sha-256)
                  Hash MECH -> HASH; Nonce; Name USER (n='s escapes)
                  ClientFirst HASH USER NONCE GS2 -> message (GS2 the flag: n | y | p=TYPE)
                  ClientFinal HASH PASSWORD CLIENTFIRST SERVERFIRST CBDATA ?KEYS?
                                 -> {message serversig keys}: KEYS {ClientKey ServerKey} given
                                 back skip PBKDF2; sasl.tcl keeps them in `scramkeys`
                  Verify SERVERFINAL SERVERSIG -> 0|1      (constant time, tacky::crypto equal)
                  Iterations SERVERFIRST -> N|""; IterationsOk N; Salt SERVERFIRST;
                  Salted HASH PASSWORD SALT N (XEP-0480); iterations outside 1..1000000 refused
    fast.tcl      Present S MECHS -> TOKEN|""      the stored token to present under the <fast/>
                                               mechanisms, its count +1 and binding bytes in it
                  Request S MECHS -> MECH|""       the mechanism to ask a new token for
                  Proof S TOKEN -> initiator bytes; Check S DATA -> 0|1 (responder proof)
                  Used S (after the <authenticate/> went out: fast_token_used)
                  Issued S TOKENNODE; Invalidated S; Stored S TOKEN (fast_token_stored)
                  Rejected S COND SOLE -> keep|relink|retry|end; Dead COND -> 0|1; Held S -> MECH|""
                  Mechanisms OFFER -> the HT mechanisms under the SASL2 offer's <fast/>
                  Configure S NEW -> NEW         session::configure hands it the new config dict
                                               before storing it: the higher count of a token
                                               held again, the issued token acknowledged or
                                               dropped (R7); returns the dict to store
                  The stored token is the config's -fast-token* options (fast.tcl rewrites them
                  as tokens are stored, used and dropped); `fast` holds {issued presented requested}
    bind.tcl      Request S OFFER -> NODE        the Bind 2 <bind/> for the SASL2 <authentication/>
                                               OFFER (or "" when it has none): the tag, sm::Request's
                                               <enable/> (a plain one when Resumable: the <resume/>
                                               goes beside it), carbons, csi::Inline's word
                  Begin S FEATURES               RFC 6120 bind: send the iq (phase bind)
                  Handle S NODE -> 0|1           the bind iq result or error during `phase bind`;
                                               after a result, sm::Begin S (which says Ready)
                  Inline S SUCCESS               a SASL2 <success/>: <failed/> and <resumed/> to
                                               sm::Inline, then Ready 1; or <bound/>: `jid` from the
                                               authorization-identifier, `inline`, sm::Inline on its
                                               <enabled/>, then Ready 0. `features` becomes the
                                               offer's Bind 2 inline list (a list of namespaces) and
                                               `provisional` 1. The bound-JID check is Ready's
                  Features S NODE                the server's own features after Ready replace them
                  `bind` holds {carbons csi bound id}
    sm.tcl        Request S -> NODE | ""         <enable/> or <resume/> to inline (Bind 2)
                  Begin S                        RFC 6120: <resume/> when an id is held and not
                                               refused on this stream, else <enable/>, else
                                               (no <sm/> in `features`, or not a client)
                                               session::Ready S 0 at once. stream.tcl calls it
                                               at the post-auth features when an id is held,
                                               bind.tcl after a bind result; a <failed/>
                                               resume calls bind::Begin S FEATURES itself
                  Handle S NODE -> 0|1           an element in XEP-0198's namespace (1 consumed):
                                               <enabled/> <resumed/> <failed/> acted on in
                                               phase sm, <a/> <r/> in phase ready
                  Inline S NODE                  the same, arriving inside SASL2 (bind.tcl calls it
                                               for <failed/>, <resumed/> and each child of <bound/>
                                               in XEP-0198's namespace; it says no Ready and starts
                                               no bind: bind.tcl says Ready after it)
                  Count S NODE                   an inbound stanza was handed to the host (h++)
                  Sent S NODE OP                 an outbound stanza went out (queue it)
                  Handled S N; Durable S; Resumable S -> 0|1; Drop S (forget the id)
                  Probe S                        an <r/> now (liveness); Unacked S -> count
                  Reset S                        the per-dial books emptied (session::Dial, Abandon)
    csi.tcl       Word S -> active|inactive; Inline S -> NODE|""; AfterReady S RESUMED
                  (a held word goes at its delay to whatever features the stream has then)
                  Learn S (the server's own features say CSI for the session); Forget S
                  (a fresh SASL2 bind); Known S -> 1|0|"" (stands in the provisional list)
    liveness.tcl  Dialling S RESUMING; Connected S; Ready S; Inbound S;
                  Ended S transport|auth -> auth | {offline HEDGE} | {redial DELAY ATONCE ATTEMPT} | stop
                  NetworkChanged S -> 0|1; Online S 0|1 -> 0|1; Active S 0|1; Stop S
                  Settle S (after every command and event); Now -> ms ([tacky::core::stream now]);
                  constants R17 as `variable`s
    console.tcl   On S 0|1 -> backlog; Ring S COUNT BYTES; Backlog S; Record S in|out NODE BYTES

An element the phase does not expect is ignored, as the Rust stream ignored
it; only a <stream:error/> ends the stream wherever it comes. The one stream
error the session writes itself is XEP-0198's handled-count-too-high, and the
end that follows it is polite, so the error and the footer reach the server.
No file reads another file's dict key except through the calls above.

## What the session asks of `tacky::core::stream` besides (session.tcl, stream.tcl)

tests/client/mock_stream.tcl speaks the binding as the next section gives it.
Two things the session relies on that the section leaves open:

    connect's DICT: domain, endpoint srv|tcp|websocket, host, port, url,
      direct_tls 0|1, tls required|prefer|none, ca_pem, overrides,
      discover_websocket 0|1, step_timeout_ms
    open's LINK carries `opened 1` when the core opened the stream itself
      (tls prefer and a server that offered no <starttls/>: the HEADER and the
      features ELEMENT it read in the clear follow), and the session then does
      not call `open` for that dial; without it the session answers `open`
      with `tacky::core::stream open H ATTRS` (to, from, version, xmlns)

## What `tacky::core::stream` delivers (the binding, ext/core)

`tacky::core::stream new -command PREFIX` calls `{*}PREFIX H KIND DATA`, KIND and DATA:

    open     link dict {transport host port endpoint_source direct_tls encrypted
             tls_version cipher exception pinned opened certificate}
    header   the server's header as a childless node dict (attrs include xmlns)
    element  a node dict {tag ns body tail attrs children}
    footer   the node dict of a WebSocket <close/>, else ""
    cert     {host reason detail sha256 subject issuer not_before not_after}
             (sha256 AA:BB:.. upper case; an unknown time is 0)
    log      {level error|warn|info|debug text T}
    trace    {dir in|out text T}
    closed   {reason io|tls|cert|timeout|resolve|eof|refused text T}

`open H ATTRS` takes the header's attribute dict alone (the binding makes the tag
`stream` in the streams namespace); `send H NODE` returns the wire byte count,
and raises ARG, nothing written, for a node longer written than `limit H BYTES`
set (the server's XEP-0478 limit; 0 none; the writer's own 1 MiB always);
`close H ?polite?` defaults to polite 1; `binding H TYPE` raises
`{TACKY tacky::core -5 UNAVAILABLE}` when the link is not bindable; `connect H DICT`'s
`overrides` is a list of dicts {host H sha256 HEX ignore_until N}, the entries
tacky/xmpp/client keeps for -tls-overrides (`sha256_hex` is accepted as an alias).
