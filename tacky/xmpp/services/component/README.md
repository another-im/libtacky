# tacky/xmpp/services/component: `tacky::xmpp::component`, an XEP-0114 component host

A server-side program (a gateway, a directory, a bot) that speaks to an
XMPP server as an external component (XEP-0114, `jabber:component:accept`)
loads `package require tacky::xmpp::component`. It is Tcl over the same
`tacky::xmpp::session` the client signs in with (tacky/xmpp/session, `-mode
component`): the dial, the SHA-1 handshake, the namespace swap, reconnects,
backoff and the keepalive are the session's. This package adds what a
component does on top: the default `from`, the iq router (requests with
their answers and timeouts, handlers by type and namespace), the addressing
rule, and the entity on which the XEP modules shared with the client
(under tacky/xmpp/: XEP-0030, XEP-0050 and the rest the parts load) run.
Nothing here is in the wire schema; this file is its contract. It needs
`tacky::xmpp::session`, `tacky::xmpp`, `tackycrypto` (through the session)
and tacky::core::type (the entity and the modules are its types), and nothing of the
client package (`tacky::xmpp::client`), tacky/core/storage.tcl or
tacky/core/keyring.tcl: the module files it loads are sourced one by one.

## Files

| file | holds |
|---|---|
| component.tcl | the public ensemble; a handle over one `tacky::xmpp::session`; lifecycle and events; `send` with the default `from`; the iq router (ids, pending answers with timeouts, handlers by type and namespace, service-unavailable for the rest); the addressing check; the timers of every file (After/Cancel); the parts' hooks |
| entity.tcl | the entity: one tacky::type object per handle, the `-client` of the shared modules (below) |
| component-disco.tcl | the XEP-0030 responder: identities, features, XEP-0128 forms and items per node for the component's own JID; the entity callback for sub-JIDs |
| upload.tcl | XEP-0363 slots: the service found, slots asked for, a queue while there is no stream |
| component-adhoc.tcl | the XEP-0050 responder: commands by node, sessions, stages, actions, cancel, timeouts, the commands list under disco#items |
| lease.tcl | `tacky::xmpp::component::lease`, its own package: which instance of a component holds the connection (The lease, below); its file header is its contract |
| ../pkgIndex.tcl | `package ifneeded tacky::xmpp::component 0.1`, pointing in here (pkgUnknown looks only one level below tacky/) |

component.tcl sources entity.tcl, then component-disco.tcl, component-bob.tcl and component-adhoc.tcl
(the *parts*) when they are there, in that order, after its own procs are
defined. Each file is one `namespace eval
::tacky::xmpp::component::<file>` of procs taking the handle `H` first, each opened
with `namespace path ::tacky::xmpp::component`, so `Get`, `Set`, `Route`
and the rest resolve from any of them. No file keeps state outside
`::tacky::xmpp::component::State(H)`, except component.tcl's
`Retired` array: the sessions of destroyed handles still in their polite
close's grace (`destroy` below), and the entity, a tacky::type object named
`::tacky::xmpp::component::entity::H`, with its modules.

## The entity

Each handle has one entity, the object a module under tacky/xmpp/ is
handed as `-client`. The client's `tacky_client` (client/client.tcl) is the
other kind of entity; a module that calls only what both have is *shared*:
the same file serves an account's client and a component. The interface
(entity.tcl's header has it in full):

    $E kind                                   -> component (a client: client)
    $E cget -jid                              -> D (a client: its full JID)
    $E write NODE                             = send: `from` defaulted, no spoofing
    $E iq request -type get|set -to J -payload P ?-command CB? ?-timeout MS? ?-id ID?
                                              CB gets the answer stanza; a
                                              timeout or the stream's end is
                                              <remote-server-timeout/> from J
    $E iq handler get|set NS CMD | iq unhandler get|set NS
                                              {*}CMD STANZA, through the router
                                              (addressing check, the error rule)
    $E iq respond -for STANZA ?-type result|error? ?-payload P?
    $E bus subscribe|unsubscribe|publish ..   <Ready>, <Disconnect>, <Message> N,
                                              <Presence> N (a stanza no host
                                              `handle` took), MODULE:EVENT
    $E emit MODULE EVENT ?-key value ..?      the host event {type module module M
                                              event E key value ..}
    $E after MS SCRIPT -> TOKEN | cancel TOKEN    timers destroy cancels
    $E log LEVEL TEXT                         a `log` event
    $E MODULE ...                             a module loaded on the entity

A module that needs more (the store, MUC, OMEMO, settings) is client-only
and no part loads it. A shared module's file uses tacky::type, `j`, `xsearch`,
`jid`, `::tacky::forms`, `::tacky::bob`, `::tacky::xmpp::fail`,
`::tacky::xmpp::stanza_error`, the bus type and `tackymethod` (entity.tcl
defines a plain one when the client is not loaded), and logs and emits
through the entity, never through the client's `jlog` or `tacky emit`.

## Public commands

    tacky::xmpp::component new -domain D -secret S -host HOST -command CB
        ?-port 5347? ?-server SERVER? ?-name "Human name"? ?-reconnect 1?
        ?-connect-timeout MS? ?-backoff {MS ..}? ?-ping-interval MS?
        ?-ack-timeout MS? ?-request-timeout 30000? ?-session-timeout 600000?
        ?-max-sessions 1000? ?-max-sessions-per-jid 10? ?-defer-timeout 30000?
        ?-standby 0? ?-warming 0? ?-warming-presence drop|refuse? ?-warming-hold 0?
        ?-warming-text "The service is starting; try again shortly."?
        ?-answer-policy CMD? ?-addressing deliver|mark|drop?
            -> H (tackycomponentN)
    tacky::xmpp::component connect H      dial; nothing while connecting or connected
    tacky::xmpp::component close H        polite close, no reconnect; `disconnected` follows
    tacky::xmpp::component destroy H      polite close if up, cancel every timer, forget H
    tacky::xmpp::component status H       -> dict state connected ready domain server attempt
                                       retry_in_ms last_error link address pending requests sessions
                                       standby warming held
    tacky::xmpp::component send H NODE ?-queue 0|1?    a message, presence or iq
    tacky::xmpp::component request H NODE -command CB ?-timeout MS?    -> the id
    tacky::xmpp::component reply H REQUEST ?PAYLOAD?
    tacky::xmpp::component error H REQUEST CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?
    tacky::xmpp::component handle H iq get|set NS CMD ?-while-warming 1? | unhandle H iq get|set NS
    tacky::xmpp::component warming H ?BOOL? ?-pass {NS ..}?    -> 1|0
    tacky::xmpp::component handle H message CMD | handle H presence CMD
    tacky::xmpp::component unhandle H message | unhandle H presence
    tacky::xmpp::component handler H iq get|set NS | handler H message | handler H presence
                                          -> the command prefix there is, "" for none
    tacky::xmpp::component fail CONDITION ?-type T? ?-text TEXT? ?-app NODE? ?-uri U?
    tacky::xmpp::component disco H ...    (component-disco.tcl, when loaded)
    tacky::xmpp::component adhoc H ...    (component-adhoc.tcl, when loaded)
    tacky::xmpp::component upload H ...   (upload.tcl, when loaded)

A process may have any number of these handles, each with its own name, secret
and server: they share no state, one's end leaves the others as they are, and
every answer goes out under the name that was asked.

- `new` checks its options and creates the session with `-mode component
  -domain D -password S -host HOST -port PORT -username {} -resource {}
  -autoreconnect R -ping-to SERVER` and the timing options passed through;
  a word the session refuses (`-port`, `-backoff`, `-ping-interval` ...) is
  its error, in its words. Required: `-domain` (a bare domain), `-secret`,
  `-host`, `-command`. `-server` is the server's domain, by default `-domain`
  with its leftmost label removed (component.example.local ->
  example.local); a `-domain` with no dot needs `-server` ("-server is
  required when -domain has no parent").
- `-host` is a list of addresses, one of them as a rule (Several addresses,
  below); `-answer-policy` is asked before the package answers a request by
  itself (The answer policy, below).
- `connect` reads the session's own state, not the last `state` event:
  a `close` and a `connect` in one call stack dial again. A connect also
  cancels a conflict's redial (Events) and starts its count over.
- `close` emits `disconnected` and then `state disconnected` at once (not
  when the session's queued event arrives), and a second close emits
  nothing.
- `destroy` of a component whose stream is up (state `connected`) closes
  it politely, the footer written, and keeps the session for the
  session's grace for that close (`tacky::xmpp::session`'s DYING_MS, 3 s)
  before destroying it; H is gone at once and nothing of H is left in
  `after info`, the session's own timers and component.tcl's `Reap` of it
  being the only ones until the grace is over. Any other destroy drops
  the session at once.
- `send`: NODE is a node dict (`j message ...`, no `-ns` needed). It must
  carry a `to` (a stanza with none is refused: Prosody answers it with
  bad-request and ejabberd ends the stream with improper-addressing). A
  missing `from` becomes D; a `from` of D or `local@D`, with or without a
  resource, is kept; any other `from` is an error (a component may not
  spoof). Queued while not ready, like the session's send, and returns
  nothing. With `-queue 0` (since 1.5.0) it is for the stream there is now or
  for none, for a host that keeps a log of its own and sends again by it: 1
  when the stanza was handed to a ready stream, 0 when it was dropped because
  there is none, which is so too while a stream is up but not ready yet
  (`connecting`: the handshake). A stanza that got 1 never goes out on a later
  stream.
- **What was written may still be lost.** A component's stream has no stream
  management (XEP-0198 is a client's), so what was written to a stream that is
  dying is lost without a word: the end is seen later than it happens. A
  component that must know asks after what it sent: the server handles a
  stream in order, so a ping (XEP-0199, a `request` to the server) that is
  answered says that the server had every stanza written before it. It says
  nothing of what became of them behind the server.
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
  6120 8.3.3 is a Tcl error. `-uri U` (since 1.5.0), for `gone` and `redirect`
  alone, is the new address, written as the condition element's own text
  (8.3.3.5, 8.3.3.14): a JID, which goes out as its xmpp: URI with what a URI
  cannot hold escaped, or a URI as it is; anything else is a Tcl error.
- `handle H iq TYPE NS CMD`: the handler for iq TYPE whose payload (the one
  child element) is in NS; called as `{*}CMD H REQUEST`. It answers with
  `reply`, `error` or `fail`, now or later. One handler per (TYPE, NS); a
  second `handle` replaces it. `handle H message CMD` and `presence CMD`:
  `{*}CMD H NODE`; without one the stanza comes as an event.
- `handler` (since 1.5.0) reads what `handle` would replace, the package's own
  handlers too (disco#info, disco#items, commands, whatever a part serves). A
  host that wants some of a namespace's requests puts its handler there and
  calls the one there was, as `{*}PREV H REQUEST`, for the rest: that one
  answers, or raises `fail` for the router to answer by. Read it after
  whoever else registers (`mucservice serve`), and before your own `handle`.
- `-addressing` (since 1.5.0) says what becomes of a message or presence whose
  `to` is not D or `local@D`, with or without a resource, or is missing: the
  check that requests always have (The addressing rule). `deliver`, the
  default, hands it over as it is; `mark` hands it over with the key
  `misaddressed 1` in its node; `drop` drops it, logged at debug.

## Events: `{*}CB H EVENT`

    {type state state connecting|connected|waiting|disconnected|standby}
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
refused the component: a `<stream:error/>` of not-authorized or
host-unknown while the stream was not ready (the handshake), improper-
addressing before the first ready, or a fourth conflict in a row. The
module then closes the session (no redial) and emits `error ... fatal 1`
once, then `disconnected` with the same reason and condition, then `state
disconnected`. `connect` starts over.

`conflict` (a stream error, which the session reports as `auth_error` and
does not redial) is often the server still holding this component's own
old stream: a daemon restarted before the server noticed the dead one. So
under `-reconnect 1` the module redials it itself, under `-backoff` (its
first wait for the first conflict, the next for the next), three times in
a row: each is `error ... fatal 0` with `retry_in_ms`, then `state
waiting`. A ready stream starts the count over; the fourth conflict in a
row is fatal. Under `-reconnect 0` a conflict is fatal at once.

## Several addresses (since 1.5.0)

    tacky::xmpp::component new ... -host {xmpp1.lan xmpp2.lan:5348 [2001:db8::3]:5347} -port 5347

`-host` is a list of addresses of one server, a cluster's nodes, each
`HOST`, `HOST:PORT` or `[V6]:PORT`; one that names no port is dialled at
`-port`. (Brackets are Tcl's too: write the list in braces or build it with
`list`.) A single host is a list of one, and everything is as it was.

- A dial that does not get to `ready` is followed at once by one to the next
  address, until each has been tried: that is one attempt. Only then comes
  the wait, `-backoff`'s next entry, and the round goes on from the address
  after the last. Each such failure is `error ... retry_in_ms 0 fatal 0` with
  the reason, and `state` stays `connecting`; the session's info log names
  each address dialled.
- A stream that was ready and ended is followed by the next address, after
  the wait there always was (`-backoff`'s first entry). The first address is
  not preferred: a component stays where it is as long as that works.
- `-connect-timeout` (20 s) is per address, dial to ready: a node that is off
  and answers nothing costs that much, so set it lower with several.
- A server that answers and refuses (`not-authorized`, `host-unknown`,
  `conflict`, `improper-addressing`) is not an address that is down: the next
  one is not tried, and the refusal is fatal, or the conflict retried at the
  same address, as Events says.
- Under `-reconnect 0` a `connect` tries each address once, then says
  `disconnected`; a stream that was ready and ended is `disconnected` at once.
- `status`'s `address` is `{host H port P}`: the address in use, or, while
  there is no connection, the one dialled next. `link` says what the open
  connection is made of, as before.

The stream is what it was at every address: XEP-0114 in the clear to a host
the operator named, the header naming `-domain`, so there is no certificate
to check. Under a lease the holder alone dials, whichever address it is at;
two instances may sit at different nodes.

## JIDs a gateway makes

Not this package's, but loaded with it or beside it:

- `jid escape TEXT` and `jid unescape LOCALPART` (since 1.5.0): XEP-0106 as it
  is written, for a localpart made of somebody's name (tacky/xmpp/base/jid.tcl).
- `package require tacky::xmpp::megolm` (tacky/xmpp/encryption/olm/megolm-rules.tcl): `user_id BARE`
  and its reverse `user_jid MXID` for the server's own users, and
  `gateway_jid MXID GATEWAY` and its reverse `gateway_user_id BARE` for a
  Matrix user behind a gateway, `u%srv@G`, and `gateway_room_jid ID GATEWAY`
  and `gateway_room_id BARE` for a room or an alias there, whose escaping is megolm/0's own
  (docs/protocol/megolm-0.md §1.1) and not XEP-0106's (all but `user_id`
  since 1.5.0). Each answers "" for what has none.

## The answer policy (since 1.5.0)

    tacky::xmpp::component new ... -answer-policy CMD
    {*}CMD H FROM TO NS TYPE  ->  serve | CONDITION | {CONDITION TEXT}

Asked before the package answers an iq by itself: ping, version and time
(when served), disco#info and disco#items, bob, ad-hoc commands (each stage).
FROM is the asker's JID and TO the address asked, both prepared and with
their resource when they have one (FROM the server's domain when the request
names nobody); NS the payload's namespace; TYPE `get` or `set`. `serve`
answers as ever; anything else refuses with that stanza error condition (RFC
6120 8.3.3, its default type) and TEXT.

    proc policy {H from to ns type} {
        if {[known [jid bare $from]]} { return serve }
        return {forbidden "Register first."}
    }

- `tacky::xmpp::component fail ...` raised in CMD refuses as it says. Any
  other error, or an answer that is neither `serve` nor a condition, refuses
  with internal-server-error and is logged at error: never served.
- CMD answers at once; it cannot wait for something. The asker waits for it
  and so does every other stanza.
- Not asked: for a request the host has its own `handle` for; for one nobody
  handles (service-unavailable) or that fails the addressing check
  (bad-request); while warming up, for one answered `wait`; for a request to
  a room of `tacky::xmpp::mucservice`, or for the service's list of rooms.
- With no CMD nothing is asked and nothing costs more.

## Standby and warming up

ejabberd routes a component's domain to every stream connected for it (the
local node's streams first, a random one per stanza; ejabberd_router's
balancing_route), so of several instances of one component only one may
hold a stream: the others wait in standby until they own the lease (below).
After a takeover the new instance has its state to load, and until then it
must not answer as if a room or a user were unknown (item-not-found makes
clients drop bookmarks): it answers that it is busy, typed `wait`, which
clients take as passing and ask again.

- `-standby 1`: `new` never dials in any case; a standby handle also says
  so: its state is `standby` (status, and the first `state` event a close
  emits) until `connect`, and a `close` (or a transport failure under
  `-reconnect 0`) puts it back in `standby`, emitting `disconnected` (when
  it was connected) and `state standby`. No conflict redial or reconnect
  is left running after a close. A refusal of the server (fatal 1) still
  ends in `disconnected`.
- `warming H 1` (or `-warming 1` at `new`) starts warming, `warming H 0`
  ends it; `warming H` answers whether it is on. `-pass {NS ..}` replaces
  the namespaces whose requests are answered normally while warming (none
  by default; e.g. the disco namespaces when the host's disco answers do not
  depend on what it loads).
- While warming, an inbound iq get or set that passes the addressing check
  and has a handler is answered `<error type='wait'><resource-constraint/>
  <text>TEXT</text></error>` (TEXT `-warming-text`; empty: no text) unless
  its handler was registered with `handle H iq TYPE NS CMD -while-warming 1`
  or NS is in `-pass`. A request no handler takes is service-unavailable
  as ever. Answers to the component's own requests are not touched.
- A presence while warming is dropped (`-warming-presence drop`, the
  default). Under `refuse` an available presence (no type) from a JID to an
  address of ours is answered with a presence of type error, from its `to`
  to its `from`, its id kept, carrying `<x xmlns='http://jabber.org/protocol/muc'/>`
  and `<error type='wait'><resource-constraint/><text/></error>`: a MUC
  join's error, which a client retries (the library's bookmarks join again
  after any wait-typed join error). Other presences are dropped.
- A message while warming is held, at most `-warming-hold` of them (default
  0: every message is dropped, no error sent); one more than that is
  dropped and logged at warn. `warming H 0` delivers the held ones, in
  order, from the event loop to the message handler (or as events), as if
  they came then; `close` drops them (logged at info). `status`'s `held`
  counts them.

## The lease

`package require tacky::xmpp::component::lease` (lease.tcl; its header is
the full contract): one lease per component domain, shared by its
instances, held by one of them. The host makes its handle with `-standby 1`
and a lease with `-handle H`; the lease connects H when it wins
(`<Acquired>`, after `warming H 1` under `-warm 1`) and closes it at once
when it stops being sure it holds the lease (`<Lost>`); the host loads its
state and calls `warming H 0`.

    set H [tacky::xmpp::component new -domain D -secret S -host HOST -command CB -standby 1]
    set L [tacky::xmpp::component::lease new -handle $H -warm 1 -command LEASECB \
        -backend [tacky::xmpp::component::lease sqlite /var/lib/x/lease.db -name D]]
    tacky::xmpp::component::lease start $L

The holder renews every `-renew` ms and owns it for `-ttl` after each
renew; `-ttl` is at least three times `-renew`, and a holder whose renew is
late by more than `-ttl / 2` (its last confirmed renew older than `-renew +
-ttl / 2`) gives up before the store can hand the lease to another (a stalled process, a store it cannot reach). The
expiry is written by the store's clock (`-clock` on one host; the database's
`now()` for a shared server), so the instances' clocks need not agree.

The file backend serves instances on one host (and tests); the SQLite one
instances sharing a file on one host. A shared database across hosts takes
the same statements; there is no PostgreSQL binding in the package's image,
so a host brings its own backend (a command prefix answering `acquire`,
`renew`, `release`), for PostgreSQL:

    CREATE TABLE IF NOT EXISTS component_lease (
        name text PRIMARY KEY, holder text NOT NULL, expires timestamptz NOT NULL);
    -- acquire HOLDER TTL: ok when one row changed, else held
    INSERT INTO component_lease VALUES ($name, '', 'epoch') ON CONFLICT DO NOTHING;
    UPDATE component_lease SET holder = $holder, expires = now() + $ttl * interval '1 ms'
        WHERE name = $name AND (holder = $holder OR expires <= now());
    -- renew HOLDER TTL: ok when one row changed, else lost
    UPDATE component_lease SET expires = now() + $ttl * interval '1 ms'
        WHERE name = $name AND holder = $holder AND expires > now();
    -- release HOLDER
    UPDATE component_lease SET holder = '', expires = 'epoch'
        WHERE name = $name AND holder = $holder;

## The error rule

A handler (the host's, a part's or a module's) refuses a request by
raising `tacky::xmpp::component fail CONDITION ?-type T? ?-text TEXT? ?-app NODE? ?-uri U?`
or `::tacky::xmpp::fail` with the same arguments (tacky/xmpp/base/fail.tcl, the
rule the client's iq.tcl follows too), which is

    return -code error -errorcode [list TACKY XMPP FAIL $cond $type $text $app ?$uri?] ...

(TACKY COMPONENT FAIL, its name before 2026-10-07, is still read). The
dispatcher answers the request with that iq error. Any other Tcl error in a handler answers
internal-server-error, emits `{type log level error text ...}` with the
message and the handler named, and never puts the message on the wire. A
handler that already answered (reply or error) before raising is not
answered twice. Errors in a message/presence handler are logged at error.

## The addressing rule (security)

Messages and presences are the host's to check, or `-addressing`'s (Public
commands). Every inbound iq get/set is checked before dispatch: its `to` must be D, or
`local@D`, either with or without a resource (prepared JIDs compared). A
request to any other address (or with none) is answered `bad-request` and
logged at warn. An iq get/set without exactly one child element is
answered `bad-request`. An iq whose type is missing or not one of
get/set/result/error, and a stanza that is not message/presence/iq, is
logged and dropped. A result or error that matches no pending request is
logged at debug and dropped.

`from` is never trusted for authorisation beyond handing it to `-allow`
(adhoc) and the entity callback (disco) as a prepared bare JID
(`Bare`). No peer data reaches `eval`, `subst` or a command
prefix: every callback is a prefix the host registered, called with nodes
and dicts as arguments only. The secret is never logged (the session sends
only its digest).

## Numbers off the wire

What a stanza carries is any stranger's, and Tcl reads a text of digits as a
number however long it is, in time that grows with the square of its length
(`string is integer`, `==`, `<`, `min`, `scan %d`, `incr`, and the result of
`expr {$c ? $text : ""}`): seconds for one attribute of 250,000 digits. A host
asks the package `tacky::xmpp` first, which this one loads:

- `tacky::xmpp::isint V`: 1 when V is an integer of at most 19 digits, within
  64 bits, a sign and white space around it allowed; else 0.
- `tacky::xmpp::isdecimal V`: 1 when V is a decimal number of at most 64
  characters.
- `tacky::xmpp::uint V ?MAX?`: V as a number when it is an integer from 0 to MAX
  (2^63-1 by default), else `""`.

Texts are compared with `eq`, `ne` and `string compare`, never with `==` or `<`.
`tacky::xmpp::mucservice` reads its queries' numbers so.

## State: `::tacky::xmpp::component::State(H)`

One dict per handle, read with `[Get H key ?default?]` and written with
`[Set H key value]` (`Dget H key sub ?default?` / `Dset H key sub value` for
one key of a file's own dict). component.tcl's keys:

    cmd          the host's -command prefix
    session      the tacky::xmpp::session handle
    domain       D, as given
    server       the server's domain
    opts         {name reconnect request_timeout session_timeout max_sessions
                  max_sessions_per_jid defer_timeout backoff standby
                  warming_presence warming_hold warming_text answer_policy addressing}
    warming      1 while warming up
    pass         the namespaces answered while warming (`warming -pass`)
    wflags       {TYPE NS} -> 1 : the handlers marked -while-warming
    held replay  the messages held while warming, and the timer delivering them
    state        the module's state word (the last `state` event)
    ready        1 while the stream is ready
    ever_ready   1 once any dial of this connect has been ready
    fatal        1 after a fatal refusal, until the next connect
    conflicts    conflicts in a row since the last ready or connect
    redial redial_at   the timer of a conflict's redial and when it fires
    pending      id -> {to WANT server 0|1 cmd CB timer TID} : requests
                 waiting for their answer (WANT the prepared `to`; server 1
                 when it is the server domain, see `request`)
    routes       {iq TYPE NS} -> CMD : the handler table
    handlers     message|presence -> CMD
    timers       timer id -> {after CMD} : every timer of every file
    tseq         the last timer number
    events deliver                      the event queue and its after id
    current      {key answered} of the request being dispatched
    entity       the entity's command (entity.tcl)

The parts keep no key of their own: disco's table, the ad-hoc sessions and
the served blobs are the shared modules' (tacky/xmpp/discovery/disco.tcl
and adhoc.tcl, tacky/xmpp/base/bob.tcl), loaded on the entity; the parts are wiring.

## Calls across files

component.tcl provides, in `::tacky::xmpp::component` itself (called by name
from the parts, whose namespace path is it):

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
    Opt H KEY -> request_timeout | session_timeout | max_sessions |
                 max_sessions_per_jid | defer_timeout | name | reconnect | backoff
    Entity H -> E                      the handle's entity
    LoadModule H NAME ?-opt value ..? -> the module's command
                                       the module tacky_NAME on the entity,
                                       made once with -client E and the
                                       options (its NAME.tcl, found
                                       by tacky/xmpp/modules.tcl,
                                       sourced when tacky_NAME is not defined
                                       yet); a second call returns it as it is
    Publish H EVENT ?ARG ..?           an event on the entity's bus
    Request H NODE CB MS -> id         send an iq get/set that has its `to`
                                       and `id` and call {*}CB RESULT with its
                                       answer (as `request`); MS 0 waits for ever
    Respond H REQUEST result|error PAYLOAD
                                       an answer whose payload is the node
                                       given (for an error, the <error/>)

Every timer of every file goes through After/Cancel, so `destroy` cancels
them all: after `destroy`, `after info` holds nothing of this handle, and
nothing of this package once a retired session's grace is over (above).

What component.tcl calls on the parts (PART one of disco, bob, adhoc, upload, in
that order), each only when the proc exists:

    PART::New H                        at `new`, once the entity exists: the
                                       part loads its modules
                                       (`LoadModule H NAME ..`)
                                       and sets up what it needs; an error
                                       fails `new` and takes the handle
    PART::Cmd H ARGS                   `tacky::xmpp::component PART H ...`
    PART::Destroy H                    at `destroy`, the last part first,
                                       before the entity (its modules, the
                                       last loaded first, then its timers)
                                       and State(H) go
    disco::EnsureRoutes H              at `new`, after the parts' New
    adhoc::Count H -> live sessions    for `status`'s `sessions`

The ensemble's subcommand of a part exists only when that part is loaded
and has a Cmd.

The ad-hoc module puts its commands node and each command's own node on
disco through the disco module itself, the same on a client and a
component (`$E disco identity|feature ... -node N`, `$E disco listing
-command CMD -node N`, `$E disco remove identity|feature|listing ...`):
additive and removable one identity, one feature or one node's items at a
time, leaving the host's own registrations alone; a node left with nothing
is item-not-found again, as if never registered.

## Service discovery (XEP-0030)

    tacky::xmpp::component disco H identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?
    tacky::xmpp::component disco H feature VAR ?VAR ..? ?-node NODE?
    tacky::xmpp::component disco H form FORMDICT ?-node NODE?     XEP-0128
    tacky::xmpp::component disco H items LIST|CMD ?-node NODE?
    tacky::xmpp::component disco H entity CMD
    tacky::xmpp::component disco H remove feature VAR ?VAR ..? ?-node NODE?
    tacky::xmpp::component disco H remove identity CATEGORY TYPE ?-node NODE?
    tacky::xmpp::component disco H remove form FORM_TYPE ?-node NODE?
    tacky::xmpp::component disco H remove items ?-node NODE?
    tacky::xmpp::component disco H forget ?-node NODE?
    tacky::xmpp::component disco H query ?-node NODE? ?-features {VAR ..}?    -> NODE
    tacky::xmpp::component disco H alias NODE | unalias NODE
    tacky::xmpp::component disco H serve ping|version|time ?-option V ..? | unserve ping|version|time

- `remove` (since 1.5.0) takes registrations back one by one, whoever made
  them: a feature, the identities of a category and type, the forms whose
  FORM_TYPE is the one named, a node's items. One that is not there is no
  error. `forget` drops all a node has.
- `query` (since 1.5.0) is the `<query/>` D answers now for NODE, as a node,
  with the features of `-features` among its own: what the ver of a
  component's own XEP-0115 `<c/>` is made of. `alias` makes NODE answer
  disco#info as D itself does, for that ver's `node#ver`; `unalias` takes it
  back. A node nobody registered is a Tcl error.
- **A disco#info of D that depends on who asks** (a feature for some accounts
  alone) is made of these two: put a handler of your own before the package's
  and answer what is yours with `query`; there is no callback for it.

      set prev [tacky::xmpp::component handler $H iq get http://jabber.org/protocol/disco#info]
      tacky::xmpp::component handle $H iq get http://jabber.org/protocol/disco#info [list onInfo $prev]
      proc onInfo {prev H req} {
          set node [xsearch $req query -get @node]
          if {$node ne "" || ![special $H $req]} { return [{*}$prev $H $req] }
          tacky::xmpp::component reply $H $req [tacky::xmpp::component disco $H query -features {urn:x}]
      }

  A request answered so is the host's: `-answer-policy` is asked for those
  passed on alone.
- `serve` (since 1.5.0) has the package answer pings, the version (`-name`,
  `-version`, `-os`, `-allow`) or the time (`-allow`) and advertise it; the
  options are the disco module's (tacky/xmpp/discovery/disco.tcl). With it
  everything a host does with that module has a public command: `Entity` is the
  package's own.
- disco#info answers a node's identities sorted by category, type, lang and
  name (`-lang` is written as `xml:lang`, as caps.tcl writes its own),
  its features sorted and unique, and each form through
  `::tacky::forms::offer` as a result form. A node nobody registered is
  item-not-found; disco#items on the root with nothing registered is an
  empty list.
- `form`: FORMDICT is offered (as a result) once at registration, and one
  `::tacky::forms::offer` cannot write is refused there as an ARG error
  ("form: FORMDICT cannot be offered: ..."), so a bad form never turns
  the node's (or the root's) disco#info into internal-server-error.
- **The root** (D with no node) always lists the features
  `http://jabber.org/protocol/disco#info` and `disco#items`, and while no
  identity is registered there it carries `category component type
  generic`, named by new's `-name` (no name attribute without one). Any
  identity registered on the root replaces that default. Other nodes and
  the entity callback's answers get neither.
- `items`: LIST is `{{jid J ?name N? ?node X?} ..}`: empty, or every element
  a dict whose keys are among jid, name and node, with a non-empty jid.
  Anything else is CMD, a command prefix called `{*}CMD H FROM NODE -> LIST`
  (FROM the prepared bare JID), which may `fail`. The shape test is a
  security rule: a LIST misread as a prefix would be run with the
  requester's data as arguments.
- `entity`: a disco request to anything but D itself (user@D, D/res) goes to
  `{*}CMD H info|items TO NODE FROM`; for info it returns a dict
  `{identities {..} features {..} forms {..}}` in which any key may be left
  out (empty), and an identity's name and lang too; for items a LIST. It may
  `fail`. Without an entity callback those requests are item-not-found.
- The disco module is loaded when the handle is made (component-disco.tcl's New;
  `disco::EnsureRoutes` only makes sure of it): every entity answers
  disco#info, so a component whose host registers nothing
  answers with the default identity and the two disco features.

## Ad-hoc commands (XEP-0050)

    tacky::xmpp::component adhoc H command NODE -name NAME -command CMD
        ?-allow CMD? ?-at CMD? ?-features {VAR ..}?
    tacky::xmpp::component adhoc H forget NODE
    tacky::xmpp::component adhoc H items FROM TO                          -> LIST
    tacky::xmpp::component adhoc H resume TICKET STAGE                    -> 1|0
    tacky::xmpp::component adhoc H fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?  -> 1|0

CMD is called once per stage, `{*}CMD H REQ -> STAGE`:

    REQ   {node N sessionid S action execute|next|prev|complete|cancel
           from JID to JID first 0|1 form FORMDICT|"" values {var {v ..} ..}
           state X ticket T}
    STAGE {status executing|completed|canceled|deferred actions {next prev complete ..}
           default ACTION form FORMDICT|"" notes {{type info|warn|error text T} ..}
           data {CID ..} state X}

- **Where a command lives.** Without `-at`, a command lives at D alone (D
  with or without a resource). With `-at`, `{*}AT H FROM NODE TO -> 0|1`
  (FROM and TO prepared bare JIDs, TO the address the request went to)
  decides each address, D included: a gateway offers commands on the
  entities it serves (a room `room@D`: leave, invite link, mute) and keeps
  them off D. A request to an address the command does not live at is
  `item-not-found`, as for an unknown node, before `-allow` is asked; an
  `-at` that throws or answers no boolean denies, logged at warn. REQ's
  `to` is the request's `to` as it came (the timeout's REQ included), and a
  session is bound to its address as to its requester: continued at
  another address it is `bad-request` with `<bad-sessionid/>`. The
  commands node at D lists the commands living at D; another address's
  commands node reaches the entity callback (disco), which answers it with
  `adhoc H items FROM TO`: `{{jid TO name N node X} ..}`, the commands
  living at TO that FROM's `-allow` admits, `jid` TO as given.
- A `<command/>` iq set with no sessionid is a fresh run (`first 1`), gated
  by the command's own registration and `-allow` (`{*}CMD H FROM NODE ->
  0|1`, FROM the prepared bare JID, default allows everyone; a denial
  answers `forbidden`). With a sessionid it must name a live session of the
  same requester on the same node. One of that requester's on that node
  that has ended (completed, canceled or timed out; remembered for
  `-session-timeout` ms, at most `-max-sessions` of them) is `not-allowed`
  with `<session-expired/>`; anything else is `bad-request` with
  `<bad-sessionid/>` (XEP-0050 4.6), both with a `<text/>` that says to run
  the command again. An unknown node is `item-not-found`.
  `action` (default `execute`) outside the five XEP-0050 actions is
  `bad-request` with `<malformed-action/>` (not understood); a first
  request with anything but `execute` or `cancel`, or a continuation with
  an action the last stage did not list, is `bad-request` with
  `<bad-action/>` (not accepted now). Within a session `execute` is the
  last stage's default action (XEP-0050 3.4: `<actions execute=DEFAULT/>`
  names it), and CMD hears that action. An `-allow` that throws or answers
  no boolean denies, logged at warn, and the commands list still shows the
  others.
- `cancel` always reaches CMD, whatever the last stage allowed (even a
  fresh one with no session yet: REQ's `first 1`, `sessionid ""`); the
  reply's status is forced to `canceled` regardless of what CMD returns,
  without any form or data STAGE carries (STAGE's notes go out; no canceled reply,
  a resumed one included, carries a form), and the session, if any, is
  gone after.
- `state` is opaque to the module, kept per session and handed back with
  the next REQ exactly as the previous STAGE set it (`""` on a fresh
  `execute`). A STAGE's `actions` while `executing`, if given, is drawn
  from `{next prev complete}` (never `execute`, never `cancel`: both are
  implicit; `execute` among the actions, or as the default of real
  actions, is refused as a STAGE the wire cannot carry, below); left empty or out entirely, it is XEP-0050 3.4's single-stage
  command, `{execute}` with default `execute` for what the module checks
  the next action against, and no `<actions/>` element goes on the wire at
  all (the client half's own default, read back the same way). A session
  open past `-session-timeout` ms of silence calls CMD with `action
  cancel` and `timeout 1` in REQ so it can clean up, and sends nothing; a
  fresh `execute` past `-max-sessions` live sessions in all, or past
  `-max-sessions-per-jid` live sessions of the same requester (its
  prepared bare JID, any resource), is `resource-constraint`; a fresh run
  deferred and not answered yet counts as a session for both (`status`'s
  `sessions` still counts live sessions only).
- The reply is `<command xmlns='http://jabber.org/protocol/commands'
  node=N sessionid=S status=..>` with `<actions execute=DEFAULT>` (only
  when STAGE named real actions), one `<note type=..>` per STAGE note, and
  STAGE's form through `::tacky::forms::offer` (never `serialize`, the
  client's submit writer), then one XEP-0231 `<data xmlns='urn:xmpp:bob'/>`
  per cid of STAGE's `data`, in order: blobs the host put with
  `tacky::xmpp::component bob H put TYPE BYTES ?-max-age S?` (which returns
  the cid), so the bytes a form field's XEP-0221 media names travel with
  it. A cid the bob part does not serve is the host's bug (a Tcl error,
  internal-server-error), checked before any session opens or moves. The session id is 16 random bytes, hex
  (`tacky::crypto::random`), minted once per session (a fresh run) and
  kept for every stage of it.
  Validating a submitted form against `forms::validate` is CMD's own
  choice, not the module's: a command may accept a partial form on `prev`.
  A STAGE the wire cannot carry (an unknown status or action, `execute`
  among the actions or as their default, a default it does not list, a note type outside info/warn/error, a form that is not a
  form dict: one with `fields`, or a result built by hand with only
  `reported` and `items`) is the host's bug: a Tcl error, so internal-server-error under
  the error rule, the reason only in a `log error` event. REQ's `from` is
  the requester's JID as it came (the full JID), the timeout's REQ included;
  only `-allow` and the session binding use the prepared bare JID.
- **Deferred stages.** A CMD that cannot answer at once (it waits on
  another process, a network call) returns `{status deferred}` and answers
  later with `adhoc H resume TICKET STAGE`, TICKET being REQ's `ticket` (32
  hex characters, minted per request; a `cancel` REQ has none and cannot be
  deferred). Until then the request is open: nothing is sent.
  - `resume` does what returning STAGE would have done (the session opened,
    moved on or closed, its timer restarted, the reply sent) and returns 1;
    it returns 0, sending nothing, for a ticket that is unknown, already
    answered, cancelled or timed out. A STAGE the wire cannot carry, or one
    deferred again, answers the request internal-server-error and is a Tcl
    error, as from CMD.
  - `fail TICKET CONDITION ..` answers the request with that iq error, as
    `fail` from CMD would have, and returns 1 (0 as for resume). A condition
    outside RFC 6120 8.3.3 is a Tcl error that leaves the ticket open.
  - A ticket not answered within `-defer-timeout` ms (default 30000, under
    common client iq timeouts) is answered remote-server-timeout (type
    wait) and logged at warn.
  - While a continuing session has a ticket open it is busy: its
    `-session-timeout` is suspended; any action but `cancel` on it is
    bad-request and CMD is not called; `cancel` reaches CMD as always,
    after the open request is answered `canceled`. A session whose ticket
    is failed or timed out stays at its last stage, and a fresh run's
    makes no session.
  - `destroy` drops open tickets unanswered, like pending requests.
  - A deferred stage meets every rule above: a resumed STAGE is checked as
    one CMD returns (`execute` among its actions refused), a session a
    resumed STAGE ends (completed, canceled) or that a busy `cancel` ends
    is remembered for `<session-expired/>`, a timed-out ticket leaves its
    session to its own `-session-timeout` (and that to session-expired),
    and open fresh tickets count against `-max-sessions` and
    `-max-sessions-per-jid`.
- Disco: the commands node (`http://jabber.org/protocol/commands`) gets
  identity `automation`/`command-list`, its own feature, and `disco#items`
  with one entry per command the requester's `-allow` admits (`jid` the
  component's domain, `name` and `node` as registered); the component's
  root gets the commands feature; each command's own node gets identity
  `automation`/`command-node` and features (its own `-features` plus the
  commands namespace and `jabber:x:data`) -- all added the first time a
  command (or, for the commands node and the root, the first command of
  any) is registered, through the disco module (above), and removed the
  same way once `forget` leaves none.
  Registering a command again under its node replaces its `-features`.

## Upload slots (XEP-0363, since 1.5.0)

    tacky::xmpp::component upload H service {JID ..} ?-allow-http 1?
    tacky::xmpp::component upload H service      -> {state idle|asking|found|none jid J max N}
    tacky::xmpp::component upload H slot NAME SIZE TYPE CMD ?-from JID? ?-wait 600000?
    tacky::xmpp::component upload H limit        -> bytes, "" while unknown or not said

It finds the service and gets slots; it neither fetches nor puts a file.

- `service` names the addresses to ask, in turn, for XEP-0363; the first that
  advertises it is used, with the largest file its disco#info names. It is
  looked for at every `ready`, and again for the next slot once five minutes
  have passed since none was found. Several addresses because of ejabberd's
  mod_privilege, which drops an iq a component sends to a bare domain it has
  no privileges at: `{upload.example.org/gw upload.example.org}` asks at a full
  JID first, which ejabberd's service answers, then at the bare one, which
  Prosody's does.
- `slot` calls `{*}CMD RESULT` once, from the event loop:
  `{ok 1 put URL get URL headers {NAME VALUE ..}}`, or
  `{ok 0 condition C text T max N}` with `max` the service's bound when that is
  the reason (`""` otherwise). A file over the bound is refused
  (`not-acceptable`) without asking. `-from` is who asks, D by default.
- A slot waits while the stream is down or the service is not found yet, and
  one lost with its stream is asked for again at the next `ready`, three times
  in all; after `-wait` ms altogether it is `timeout`. With no service it is
  `service-unavailable`, and with 1024 waiting `resource-constraint`.
- Both addresses must be https (`-allow-http 1` lets http pass, for a server of
  one's own on a closed network), and of the headers only Authorization, Cookie
  and Expires are handed on, without line ends. Whether to trust the hosts is
  the caller's to say.

## Decisions (2026-10-07)

1. **Keepalive: an XEP-0199 ping to the server domain.** Both rigs were
   probed with a raw XEP-0114 client: Prosody 13.0 and ejabberd 26.09 (the rig's :latest image then, labelled 26.09; the rig pins :26.09 since) answer
   `<iq type='get' from='component.example.local' to='example.local'><ping
   xmlns='urn:xmpp:ping'/></iq>` with `<iq type='result'
   from='example.local' to='component.example.local'/>`. So the session's
   liveness probes component streams under `-ping-interval` like client
   ones: the session has `-ping-to` (default "": the ping goes to
   `-domain`); a component's ping carries `from` = `-domain` and `to` =
   `-ping-to`, and only an answer from `-ping-to` counts (a missing `from`
   is not the server's on a component stream). A component session with no
   `-ping-to` is not probed. The interval counts from the last read or the
   last write, whichever is longer ago: a server may close a component it
   reads nothing from (Openfire, six minutes, with no ping of its own),
   however much it told it meanwhile. This module always passes `-ping-to` =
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
   (see Events). The session's retry policy is unchanged. A conflict is
   retried three times first (an audit, 2026-10-07: Prosody refuses a
   restarted component with conflict while it still holds the old stream,
   and a daemon that stopped for good there would stay down).
5. **Forms go out through `::tacky::forms::offer`** (serialize is the
   client's submit writer).
6. **No snit, Tcl over the session.** A handle is a dict in one array, as the
   session's is; nothing here needs backend's object system, and a component
   host loads no client.
7. **The root's disco answer is conformant without the host's help.**
   XEP-0030 3.1 asks every entity for at least one identity, and section 8
   for the disco#info feature (and disco#items when it answers items, which
   the root always does). So disco#info on D always lists both disco
   features and, until the host registers an identity there, carries
   `component generic` named by `-name`. Nodes and the entity callback's
   answers are the host's (or component-adhoc.tcl's) as given.
