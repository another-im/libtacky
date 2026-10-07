# lib/xmpp/component: `tacky::xmpp::component`, an XEP-0114 component host

A server-side program (a gateway, a directory, a bot) that speaks to an
XMPP server as an external component (XEP-0114, `jabber:component:accept`)
loads `package require tacky::xmpp::component`. It is Tcl over the same
`tacky::session` the client signs in with (lib/taco/session, `-mode
component`): the dial, the SHA-1 handshake, the namespace swap, reconnects,
backoff and the keepalive are the session's. This package adds what a
component does on top: the default `from`, the iq router (requests with
their answers and timeouts, handlers by type and namespace), the addressing
rule, and the XEP-0030 and XEP-0050 responders. Nothing here is in the wire
schema; this file is its contract. It needs `tacky::session`, `xmpp` and
`tackycrypto` (through the session), and nothing of taco, lib/storage,
lib/keyring or snit.

## Files

| file | holds |
|---|---|
| component.tcl | the public ensemble; a handle over one `tacky::session`; lifecycle and events; `send` with the default `from`; the iq router (ids, pending answers with timeouts, handlers by type and namespace, service-unavailable for the rest); the addressing check; the timers of every file (After/Cancel) |
| disco.tcl | the XEP-0030 responder: identities, features, XEP-0128 forms and items per node for the component's own JID; the entity callback for sub-JIDs |
| adhoc.tcl | the XEP-0050 responder: commands by node, sessions, stages, actions, cancel, timeouts, the commands list under disco#items |
| ../pkgIndex.tcl | `package ifneeded tacky::xmpp::component 0.1`, pointing in here (pkgUnknown looks only one level below lib/) |

component.tcl sources disco.tcl and adhoc.tcl when they are there, after
its own procs are defined. Each file is one `namespace eval
::tacky::xmpp::component::<file>` of procs taking the handle `H` first, each opened
with `namespace path ::tacky::xmpp::component`, so `Get`, `Set`, `component::Route`
and the rest resolve from any of them. No file keeps state outside
`::tacky::xmpp::component::State(H)`.

## Public commands

    tacky::xmpp::component new -domain D -secret S -host HOST -command CB
        ?-port 5347? ?-server SERVER? ?-name "Human name"? ?-reconnect 1?
        ?-connect-timeout MS? ?-backoff {MS ..}? ?-ping-interval MS?
        ?-ack-timeout MS? ?-request-timeout 30000? ?-session-timeout 600000?
        ?-max-sessions 1000?
            -> H (tackycomponentN)
    tacky::xmpp::component connect H      dial; nothing while connecting or connected
    tacky::xmpp::component close H        polite close, no reconnect; `disconnected` follows
    tacky::xmpp::component destroy H      close if needed, cancel every timer, forget H
    tacky::xmpp::component status H       -> dict state connected ready domain server attempt
                                       retry_in_ms last_error link pending requests sessions
    tacky::xmpp::component send H NODE    a message, presence or iq
    tacky::xmpp::component request H NODE -command CB ?-timeout MS?    -> the id
    tacky::xmpp::component reply H REQUEST ?PAYLOAD?
    tacky::xmpp::component error H REQUEST CONDITION ?-type T? ?-text T? ?-app NODE?
    tacky::xmpp::component handle H iq get|set NS CMD | unhandle H iq get|set NS
    tacky::xmpp::component handle H message CMD | handle H presence CMD
    tacky::xmpp::component unhandle H message | unhandle H presence
    tacky::xmpp::component fail CONDITION ?-type T? ?-text TEXT? ?-app NODE?
    tacky::xmpp::component disco H ...    (disco.tcl, when loaded)
    tacky::xmpp::component adhoc H ...    (adhoc.tcl, when loaded)

- `new` checks its options and creates the session with `-mode component
  -domain D -password S -host HOST -port PORT -username {} -resource {}
  -autoreconnect R -ping-to SERVER` and the timing options passed through;
  a word the session refuses (`-port`, `-backoff`, `-ping-interval` ...) is
  its error, in its words. Required: `-domain` (a bare domain), `-secret`,
  `-host`, `-command`. `-server` is the server's domain, by default `-domain`
  with its leftmost label removed (component.example.local ->
  example.local); a `-domain` with no dot needs `-server` ("-server is
  required when -domain has no parent").
- `send`: NODE is a node dict (`j message ...`, no `-ns` needed). It must
  carry a `to` (a stanza with none is refused: Prosody answers it with
  bad-request and ejabberd ends the stream with improper-addressing). A
  missing `from` becomes D; a `from` of D or `local@D`, with or without a
  resource, is kept; any other `from` is an error (a component may not
  spoof). Queued while not ready, like the session's send.
- `request`: NODE is an iq get or set with a `to`; its id is minted (16
  random bytes, hex) when it has none. CB is called once as `{*}CB DICT`:
  `{ok 1 node N}` for a result; `{ok 0 condition C type T text TXT node N}`
  for an error stanza; `{ok 0 condition timeout type wait text "no answer in
  MS ms" node ""}` after `-timeout` (default `-request-timeout`);
  `{ok 0 condition disconnected type cancel text REASON node ""}` when the
  stream ends, or the host closes, with it pending (`destroy` drops pending
  callbacks unanswered: the handle is gone). An answer
  counts only when its id and its `from` match: `from` must be the entity
  asked (prepared JIDs compared), except that a request to the server (its
  `to` the server domain) may be answered with no `from` or the server's.
- `reply`: an iq result for REQUEST (an inbound iq get/set node): to := its
  from, from := its to, the same id; PAYLOAD a child node or "".
- `error`: an iq error for REQUEST (RFC 6120 8.3), `<error type=T>` with the
  condition in `urn:ietf:params:xml:ns:xmpp-stanzas`, the optional `<text/>`
  and the application condition node `-app`. The default type is the RFC's
  for the condition (component.tcl's `Conditions`); a condition outside RFC
  6120 8.3.3 is a Tcl error.
- `handle H iq TYPE NS CMD`: the handler for iq TYPE whose payload (the one
  child element) is in NS; called as `{*}CMD H REQUEST`. It answers with
  `reply`, `error` or `fail`, now or later. One handler per (TYPE, NS); a
  second `handle` replaces it. `handle H message CMD` and `presence CMD`:
  `{*}CMD H NODE`; without one the stanza comes as an event.

## Events: `{*}CB H EVENT`

    {type state state connecting|connected|waiting|disconnected}
    {type ready domain D}
    {type message node N}                 when no message handler is registered
    {type presence node N}                when no presence handler is registered
    {type error reason R condition C retry_in_ms N fatal 0|1}
    {type disconnected reason R condition C}
    {type log level error|warn|info|debug text T}

Events are queued and delivered from the event loop, never from inside the
call that caused them, so a callback may call any command of the package.
An error in CB goes to `interp bgerror`, and delivery goes on.

A transport failure is `error` with `fatal 0` and the session's
`retry_in_ms` while `-reconnect` is 1 (the default; a component is a
daemon), then `state waiting`; with `-reconnect 0` it is `disconnected`.

`fatal 1` means the module stopped retrying on its own, because the server
refused the component: a `<stream:error/>` of not-authorized, host-unknown
or conflict while the stream was not ready (the handshake), improper-
addressing before the first ready, or the session's `auth_error` (a
conflict). The module then closes the session (no redial) and emits `error
... fatal 1` once, then `disconnected` with the same reason and condition.
`connect` starts over.

## The error rule

A handler (the host's, disco.tcl's or adhoc.tcl's) refuses a request by
raising `tacky::xmpp::component fail CONDITION ?-type T? ?-text TEXT? ?-app NODE?`,
which is

    return -code error -errorcode [list TACKY COMPONENT FAIL $cond $type $text $app] ...

(type "" means the condition's default). The dispatcher answers the request
with that iq error. Any other Tcl error in a handler answers
internal-server-error, emits `{type log level error text ...}` with the
message and the handler named, and never puts the message on the wire. A
handler that already answered (reply or error) before raising is not
answered twice. Errors in a message/presence handler are logged at error.

## The addressing rule (security)

Every inbound iq get/set is checked before dispatch: its `to` must be D, or
`local@D`, either with or without a resource (prepared JIDs compared). A
request to any other address (or with none) is answered `bad-request` and
logged at warn. An iq get/set without exactly one child element is
answered `bad-request`. An iq whose type is missing or not one of
get/set/result/error, and a stanza that is not message/presence/iq, is
logged and dropped. A result or error that matches no pending request is
logged at debug and dropped.

`from` is never trusted for authorisation beyond handing it to `-allow`
(adhoc) and the entity callback (disco) as a prepared bare JID
(`component::Bare`). No peer data reaches `eval`, `subst` or a command
prefix: every callback is a prefix the host registered, called with nodes
and dicts as arguments only. The secret is never logged (the session sends
only its digest).

## State: `::tacky::xmpp::component::State(H)`

One dict per handle, read with `[Get H key ?default?]` and written with
`[Set H key value]` (`Dget H key sub ?default?` / `Dset H key sub value` for
one key of a file's own dict). component.tcl's keys:

    cmd          the host's -command prefix
    session      the tacky::session handle
    domain       D, as given
    server       the server's domain
    opts         {name reconnect request_timeout session_timeout max_sessions}
    state        the module's state word (the last `state` event)
    ready        1 while the stream is ready
    ever_ready   1 once any dial of this connect has been ready
    fatal        1 after a fatal refusal, until the next connect
    pending      id -> {to CB timer} : requests waiting for their answer
    routes       {iq TYPE NS} -> CMD : the handler table
    handlers     message|presence -> CMD
    timers       timer id -> {after CMD} : every timer of every file
    tseq         the last timer number
    events deliver                      the event queue and its after id
    current      {key answered} of the request being dispatched

and the files' own:

    disco        disco.tcl's dict (its own layout; nobody else reads it)
    adhoc        adhoc.tcl's dict (likewise)

## Calls across files

component.tcl provides, in `::tacky::xmpp::component::component` (called as
`component::X` from the other files):

    Route H iq get|set NS CMD          register a handler (what `handle` uses);
                                       disco and adhoc register their
                                       namespaces through it like any host
    Unroute H iq get|set NS            drop it
    Reply H REQUEST ?PAYLOAD?          = `tacky::xmpp::component reply`
    Error H REQUEST COND ?-type T? ?-text T? ?-app NODE?
                                       = `tacky::xmpp::component error`
    Send H NODE                        = `tacky::xmpp::component send`
    Fail COND ?-type T? ?-text T? ?-app NODE?
                                       = `tacky::xmpp::component fail` (raises)
    Bare JID -> the prepared bare JID (`jid compared` of the bare JID), ""
                                       when JID is empty or not a JID
    Log H level text                   emit {type log level L text T}
    After H MS CMD -> ID               a timer; {*}CMD runs once after MS ms
                                       (an error in it is logged at error)
    Cancel H ID                        cancel it (an unknown or fired ID is fine)
    Domain H -> D;  Server H -> the server's domain
    Opt H KEY -> request_timeout | session_timeout | max_sessions | name | reconnect

Every timer of every file goes through After/Cancel, so `destroy` cancels
them all: after `destroy`, `after info` holds nothing of this package.

What component.tcl calls on the other files, each only when the proc
exists:

    disco::Cmd H ARGS                  `tacky::xmpp::component disco H ...`
    adhoc::Cmd H ARGS                  `tacky::xmpp::component adhoc H ...`
    disco::Destroy H, adhoc::Destroy H at `destroy`, before State(H) goes
                                       (their sessions die; their timers are
                                       cancelled by component.tcl anyway)
    adhoc::Count H -> live sessions    for `status`'s `sessions`

The ensemble's `disco` and `adhoc` subcommands exist only when those files
are loaded.

## Decisions (2026-10-07)

1. **Keepalive: an XEP-0199 ping to the server domain.** Both rigs were
   probed with a raw XEP-0114 client: Prosody 13 and ejabberd 26.09 answer
   `<iq type='get' from='component.example.local' to='example.local'><ping
   xmlns='urn:xmpp:ping'/></iq>` with `<iq type='result'
   from='example.local' to='component.example.local'/>`. So the session's
   liveness probes component streams under `-ping-interval` like client
   ones: the session has `-ping-to` (default "": the ping goes to
   `-domain`); a component's ping carries `from` = `-domain` and `to` =
   `-ping-to`, and only an answer from `-ping-to` counts (a missing `from`
   is not the server's on a component stream). A component session with no
   `-ping-to` is not probed. This module always passes `-ping-to` =
   `-server`.
2. **The server domain** is `-server`, by default `-domain` minus its
   leftmost label. It is the ping's target and "the server" of the answer
   rule above.
3. **No stanza without `to`.** The same probe found Prosody answers one with
   bad-request and ejabberd ends the stream with improper-addressing, so
   `send` and `request` refuse it, and everything the module sends itself
   carries a `to`.
4. **The fatal conditions.** Both servers answer a wrong secret with
   `<stream:error><not-authorized/>` and close. The session reports a stream
   error as a transport failure (a conflict as an auth one) and would redial
   for ever; the module recognises the refusal by its condition and stops
   (see Events). The session's retry policy is unchanged.
5. **Forms go out through `::tacky::forms::offer`** (serialize is the
   client's submit writer).
6. **No snit, Tcl over the session.** A handle is a dict in one array, as the
   session's is; nothing here needs taco's object system, and a component
   host loads no client.
