# ext/tackycore -- the Tcl 9 binding of tacky-core

One stubs-linked extension over the C ABI of `native/tacky-core`
(`tacky_stream.h`, and `tacky_core.h` with the `tacky_ffi.h` it includes),
with three packages
from its one Init, `Tackycore_Init`: a `package require` of any of them
loads the one shared object and provides all three. tackyxml and tackytls
were extensions of their own until 2026-10-07; their package names,
commands and error codes are unchanged.

| file | package | commands | over |
|---|---|---|---|
| `tackycore.c` | `tackycore` 0.1 | `tacky::stream new/connect/open/send/close/binding/info/stats/destroy/now`; `tacky::core open/call/poll/destroy/durable/settings/tree/decode` | the stream core (`tacky_stream_*`); the core's frames (`tacky_core_*`, until the Tcl session replaces them) |
| `tackyxml.c` | `tackyxml` 0.1 | `tacky::xml::parse`, `tacky::xml::write` | the XML fragments (`tacky_xml_*`) |
| `tackytls.c` | `tackytls` 0.1 | `tacky::tls::import/socket/handshake/status` | the sans-io TLS object (`tacky_tls_*`) |
| `view.c` | -- | -- | the element view to and from a node dict, the certificate report, link and counters as dicts, for the other three |

`deps.mk`'s `tackycore` (`make tackycore`) builds `_build/ext/tackycore/`:
`tackycore.so`, linked against the one `libtacky_core.so` beside
tackykeyring.so (RUNPATH `$ORIGIN/../tackykeyring`), and a `pkgIndex.tcl`
that names the three packages, each loaded as `Tackycore`. In
`libtacky.a` it is one static library, `libtackycore.a` of four objects,
registered by `embed/tacky.c` and reached through `lib/tackycore`'s
zipfs-only index. The browser build (`platforms/wasm.mk`) compiles
`tackycore.c`, `tackyxml.c` and `view.c` with `-DTACKY_WITHOUT_TLS`, which
means only "no `tackytls`": the browser's core has no sans-io TLS object
(the page's WebSocket does the TLS), so `tackytls.c` is left out, while
`tacky::stream` is there as everywhere, over the browser's stream core
under the same ABI. No JSON crosses into the binding
any more except the `tacky::core` frames, whose conversions are
`../common/atcl_json.h`'s and go with them.

`make test-tackycore` runs the four suites under `tests/`, each followed
by its fault suite under `../common/tests/fault_shim.c` (what no input makes
the FFI say), then Tacky's `tests/tcl/test_session.tcl`. Each suite is a
plain script that takes the extension's directory:

    tclsh9.0 tests/test_tackycore.tcl   _build/ext/tackycore
    tclsh9.0 tests/test_tackystream.tcl _build/ext/tackycore ?<relay>?
    tclsh9.0 tests/test_tackyxml.tcl    _build/ext/tackycore
    tclsh9.0 tests/test_tackytls.tcl    _build/ext/tackycore <tls-test-server>

## tackycore: the stream

    tacky::stream new -command PREFIX            -> handle (tackystreamN)
    tacky::stream connect H CONFIG
    tacky::stream open H ATTRS                   the header; again to restart
    tacky::stream send H NODE                    -> bytes on the wire
    tacky::stream close H ?polite?               polite (1) writes the footer
    tacky::stream binding H exporter|tls12-exporter|end-point   -> bytes
    tacky::stream info H                         -> link dict
    tacky::stream stats H                        -> {bytes_in bytes_out last_read_ms queued_out}
    tacky::stream destroy H
    tacky::stream now                            -> ms on a monotonic clock

One handle is one connection of the stream core (`tacky_stream.h`): it
resolves, connects, secures and turns bytes into elements and back; what an
element means is the Tcl session's (`lib/taco/session/`). CONFIG is a dict
of `tacky_stream_config_t`'s fields: `domain`, `endpoint srv|tcp|websocket`
(srv), `host`, `port`, `url`, `direct_tls`, `tls required|prefer|none`
(required), `ca_pem`, `overrides` (a list of `{host H sha256 HEX
ignore_until SECONDS}`), `discover_websocket`, `step_timeout_ms`. ATTRS are
the header's attributes, `xmlns` among them. A NODE is the `{tag ns attrs
children body tail}` dict of `lib/xmpp`; it crosses as the core's element
view, built in one walk with its strings pointing at the Tcl values' own,
and a node the core refuses (past 100 levels or 65,536 elements, a name
that is no NCName, an `xmlns` attribute, text XML cannot carry -- Tcl 9's
`C0 80` for U+0000 among it) is ARG before a byte is written.

Events are delivered on the event loop as `{*}PREFIX H KIND DATA`, sixteen
at a time with the loop's timers and file events served between batches,
each DATA built from the core's view before the next poll:

    open     link {transport host port endpoint_source direct_tls encrypted
             tls_version cipher exception pinned opened certificate}
    header   the server's header as a childless node (xmlns among its attrs)
    element  a node
    footer   a WebSocket <close/> as a node, else ""
    cert     {host reason detail sha256 subject issuer not_before not_after}
    log      {level error|warn|info|debug text T}
    trace    {dir in|out text T}
    closed   {reason io|tls|cert|timeout|resolve|eof|refused text T}

`binding` hands out the channel-binding bytes, which no event carries, or
raises UNAVAILABLE. Errors: `{ATCL tackycore <code> <NAME>}` with the
header's names, ARG, STATE, CLOSED, LENGTH, UNAVAILABLE, PANIC, OTHER
(a code the binding does not know, with its number), and BAD_HANDLE.
Destroying a handle (or the interpreter, which destroys all of its
streams) cuts the connection; a handle destroyed from its own callback
delivers nothing more. A poll that fails in the delivery pass (a panic
caught below) is a background error with the core's message, then the
stream's `closed {reason io text "poll failed: ..."}`, and the handle is
polled no more. Events arrive between callbacks: a callback that runs
`vwait` or `update` gets no further event of its own stream until it
returns, though other handles and the loop's timers go on.

## tackycore: the core's frames (until the Tcl session replaces them)

    tacky::core open ?-command PREFIX?     -> handle
    tacky::core call HANDLE FRAME          -> reply frame | ""
    tacky::core poll HANDLE                -> frame | ""
    tacky::core destroy HANDLE
    tacky::core durable HANDLE             release the acks
    tacky::core settings ?-domain D ...?   -> settings JSON
    tacky::core tree NODE                  -> tree JSON
    tacky::core decode FRAME               -> Tcl list

A FRAME is a request of ARCHITECTURE.md §2.1 as JSON text for the module
`core`; the methods and events are tacky-core's (its `src/host.rs`). With
`-command` the core's notify wakes the interpreter's thread and the frames
are delivered on the event loop as `{*}PREFIX HANDLE FRAME`, sixteen at a
time with the loop's timers and file events served between batches;
without it the script polls. `durable` is the ack contract of
docs/LOCALSTORE.md §4. `settings`, `tree` and `decode` are the conversions
a Tcl caller needs to speak frames: the account settings object from the
options lib/taco's conn takes, a node dict as the JSON tree `send` takes,
and a frame as a Tcl list with the core's stanzas as node dicts. Errors:
`{ATCL tackycore <code> <NAME>}`, ARG, PANIC, BAD_HANDLE. The suite
(`tests/test_tackycore.tcl`) drives XMPP accounts end to end against the
Tcl peer beside it, `tests/peer.tcl`.

## tackyxml: the XML boundary

    tacky::xml::parse TEXT   -> node
    tacky::xml::write NODE   -> text

The XML a stanza carries rather than the stream (an OMEMO SCE envelope, a
bookmark's extension blob, a decrypted push payload), parsed under the
stream reader's bounds and written by its writer, the node crossing as the
element view as `tacky::stream`'s do. A node is the `{tag ns attrs children
body tail}` dict of `lib/xmpp`. Errors: `{ATCL tackyxml <code> <NAME>}`,
ARG (1), PANIC (4), the numbers the `axs_*` calls had; a value that is no
node is Tcl's own error.

## tackytls: the TLS channel

    tacky::tls::import CHAN -servername HOST ?-cafile PATH? ?-pin SHA256?
                            ?-ignore-until SECONDS? ?-close-wait-ms MS?   -> CHAN
    tacky::tls::socket ?options...? HOST PORT                             -> CHAN
    tacky::tls::handshake CHAN   -> 1 done, 0 in progress
    tacky::tls::status CHAN      -> dict

TLS as a stacked channel over any byte channel, in the manner of `zlib
push`, with the XMPP connection's roots and the user's accepted
certificates (`-pin`, `-ignore-until`; CERTPIN): the transport of
lib/tackyhttp's https (HTTP-TCL.md §2), which loads it at its first https
request. `socket` is `::socket` and then `import`, what `http::register
https 443 tacky::tls::socket` calls. Non-blocking mode and the readable and
writable events work as on a socket; a TLS failure is a channel error with
`-errorcode {ATCL tackytls 2 TLS}`, and the commands raise
`{ATCL tackytls <code> <NAME>}`: ARG, TLS, PANIC, UNAVAILABLE, IO,
BAD_CHANNEL. The suite (`tests/test_tackytls.tcl`) runs against
tacky-core's `tls-test-server` (`make tls-test-server`).

The object below never blocks or touches a descriptor, so the Tcl event loop
drives it exactly as it drives a plain socket: the channel reads ciphertext
from the layer below, feeds it, and writes out what the object hands back.
The object is not synchronised (one thread at a time); a Tcl channel lives
on one thread, so the channel needs no lock of its own.
