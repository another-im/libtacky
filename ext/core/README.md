# ext/core -- the Tcl 9 binding of tacky-core

One stubs-linked extension over the C ABI of `tacky-core`
(`tacky_core.h`, and `tacky_ffi.h`, which includes it), providing one
package, `tacky::core` 0.1, from its one Init, `Tackycore_Init`. Its errors
are `{TACKY tacky::core <code> <NAME>}`. Until 2026-10-07 it provided three
packages, `tackycore`, `tackyxml` and `tackytls` (the last two extensions
of their own until earlier that day), with the commands `tacky::stream`,
`tacky::xml::*` and `tacky::tls::*` and errorcodes `{ATCL <package> ...}`;
the codes and names are unchanged. The keyring was the extension
`tacky::keyring::native` (`ext/keyring/`, `tackykeyring.so`,
`Tackykeyring_Init`, `make keyring`) until the core/net regrouping later that
day; it is `keyring.c` here now and provides no package of its own.

| file | commands | over |
|---|---|---|
| `core.c` | `tacky::core::stream new/connect/open/send/close/binding/info/stats/destroy/now` | the stream core (`tacky_stream_*`), each handle an event source of its thread |
| `xml.c` | `tacky::core::xml::parse`, `tacky::core::xml::write` | the XML fragments (`tacky_xml_*`) |
| `json.c` | `tacky::core::json::parse`, `tacky::core::json::string/object/array` | JSON read through the crate's serde_json (`tacky_json_*`), written by quoting |
| `keyring.c` | `tacky::core::keyring::native::call`, `::lock_profile`, `::unlock_profile` | the keyring (`tacky_keyring_call`, one stateless JSON call per method) and the profile lock (a kernel advisory lock on the profile directory's `.lock`) |
| `tls.c` | `tacky::core::tls::import/socket/handshake/status` | the sans-io TLS object (`tacky_tls_*`) |
| `view.c` | -- | the element view to and from a node dict, the certificate report, link and counters as dicts, for the others |

`deps.mk`'s `core` (`make core`) builds `_build/ext/core/`:
`tackycore.so`, linked against `libtacky_core.so`, the crate's cdylib,
copied beside it (RUNPATH `$ORIGIN`; one shared copy of the Rust library
for whatever in the process links it), and a `pkgIndex.tcl`
that names `tacky::core`, loaded as `Tackycore`. In
`libtacky.a` it is one static library, `libtackycore.a` of six objects,
registered by `embed/tacky.c` directly (`embed/extensions.h`'s
`TACKY_EXTENSIONS` list), so `package require` finds it already provided
with no index at all. The browser build (`platforms/wasm.mk`) compiles
`core.c`, `xml.c`, `json.c`, `keyring.c` and `view.c` with `-DTACKY_WITHOUT_TLS`, which
means only "no `tacky::core::tls`": the browser's core has no sans-io TLS object
(the page's WebSocket does the TLS), so `tls.c` is left out, while
`tacky::core::stream` is there as everywhere, over the browser's stream core
under the same ABI. No JSON crosses into the binding: an element is the
element view both ways. Until 2026-10-07 the extension also carried the
Rust session's frame commands, over the same delivery; the Tcl session
(`tacky/xmpp/session/`) took their place.

`make test-core` runs the five suites under `tests/`, each followed
by its fault suite under `tests/c/fault_shim.c` (what no input makes
the FFI say), then Tacky's `tests/tcl/test_session.tcl` and the store's
suites (`test_storage_package.tcl`, `test_boot.tcl`,
`test_profile_lock.tcl`, `test_driver.tcl`; `test-keyring`'s until
2026-10-07). Each suite is a plain script that takes the extension's
directory:

    tclsh9.0 tests/test_stream.tcl  _build/ext/core ?<relay>?
    tclsh9.0 tests/test_xml.tcl     _build/ext/core
    tclsh9.0 tests/test_json.tcl    _build/ext/core
    tclsh9.0 tests/test_keyring.tcl _build/ext/core
    tclsh9.0 tests/test_tls.tcl     _build/ext/core <tls-test-server>

`tests/` also holds the `sqlite3` package's suites (`ext/sqlite3/tests/`
until 2026-10-07), which `make test-sqlite3` runs against
`_build/ext/sqlite3/`: `test_sqlite3.tcl` through SQL, with the reference
databases in `fixtures/`, and `test_sqlite3_provider.c`, SQLCipher's
crypto provider called through its table.

## tacky::core::keyring::native: the keyring and the profile lock

    tacky::core::keyring::native::call METHOD JSON          -> JSON
    tacky::core::keyring::native::lock_profile DIR ?LABEL?  -> handle (tackykeyringlockN)
    tacky::core::keyring::native::unlock_profile HANDLE

`call` is the whole binding to the keyring: `tacky_keyring_call(method,
json_in, &json_out)`, the `.keys` file, Argon2id, XChaCha20-Poly1305 and
random bytes, one stateless call per method; the typing (dicts in and out,
base64 for bytes) is the Tcl package `tacky::core::keyring`'s. Its errors are
`{TACKY tacky::core::keyring::native <code> <NAME>}`: ARG, IO, WRONG_SECRET,
TAMPERED, PANIC, OTHER. `lock_profile` takes a kernel advisory lock on the
profile directory's `.lock` and stamps it with the label and pid; a second
holder is LOCK_HELD naming the first, any other failure LOCK_IO;
`unlock_profile` releases it, and an interpreter's deletion releases what it
held.

## tacky::core::stream: the stream

    tacky::core::stream new -command PREFIX            -> handle (tackystreamN)
    tacky::core::stream connect H CONFIG
    tacky::core::stream open H ATTRS                   the header; again to restart
    tacky::core::stream send H NODE                    -> bytes on the wire
    tacky::core::stream close H ?polite?               polite (1) writes the footer
    tacky::core::stream binding H exporter|tls12-exporter|end-point   -> bytes
    tacky::core::stream info H                         -> link dict
    tacky::core::stream stats H                        -> {bytes_in bytes_out last_read_ms queued_out}
    tacky::core::stream destroy H
    tacky::core::stream now                            -> ms on a monotonic clock

One handle is one connection of the stream core (`tacky_core.h`): it
resolves, connects, secures and turns bytes into elements and back; what an
element means is the Tcl session's (`tacky/xmpp/session/`). CONFIG is a dict
of `tacky_stream_config_t`'s fields: `domain`, `endpoint srv|tcp|websocket`
(srv), `host`, `port`, `url`, `direct_tls`, `tls required|prefer|none`
(required), `ca_pem`, `overrides` (a list of `{host H sha256 HEX
ignore_until SECONDS}`), `discover_websocket`, `step_timeout_ms`. ATTRS are
the header's attributes, `xmlns` among them. A NODE is the `{tag ns attrs
children body tail}` dict of `tacky/xmpp`; it crosses as the core's element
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
raises UNAVAILABLE. Errors: `{TACKY tacky::core <code> <NAME>}` with the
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

## tacky::core::xml: the XML boundary

    tacky::core::xml::parse TEXT   -> node
    tacky::core::xml::write NODE   -> text

The XML a stanza carries rather than the stream (an OMEMO SCE envelope, a
bookmark's extension blob, a decrypted push payload), parsed under the
stream reader's bounds and written by its writer, the node crossing as the
element view as `tacky::core::stream`'s do. A node is the `{tag ns attrs children
body tail}` dict of `tacky/xmpp`. Errors: `{TACKY tacky::core <code> <NAME>}`,
ARG (1), PANIC (4), the numbers these calls had before 2026-10-07; a value
that is no node is Tcl's own error.

## tacky::core::json: JSON

    tacky::core::json::parse TEXT              -> value
    tacky::core::json::string S                -> "S", quoted
    tacky::core::json::object ?KEY JSON ...?   -> {"KEY":JSON,...}
    tacky::core::json::array ?JSON ...?        -> [JSON,...]

`parse` reads exactly one JSON value with tacky-core's serde_json and
builds the Tcl value from the crate's view (`tacky_json_node_t`): an object
is a dict (a repeated key keeps its first place and its last value), an
array a list, a string its text, a number its text (an integer as written,
any other number the shortest text of the same double: `1.50` is `1.5`),
`true`, `false` and `null` the words; a lone surrogate escape (what
JavaScript's `JSON.stringify` writes for a string cut inside a pair) reads
as U+FFFD. Past 128 levels, a number too large for a double or anything
that is not JSON is ARG.
The writers take values that are JSON already, so a number or a word is
written as itself and a string goes through `string`, which escapes the
quote, the backslash and the controls, and U+0000 and a lone surrogate as
`\uXXXX`; nothing is indented. They replace tcllib's `json::json2dict` and
`json::write`, which left the archive with them.

## tacky::core::tls: the TLS channel

    tacky::core::tls::import CHAN -servername HOST ?-cafile PATH? ?-pin SHA256?
                            ?-ignore-until SECONDS? ?-close-wait-ms MS?   -> CHAN
    tacky::core::tls::socket ?options...? HOST PORT                             -> CHAN
    tacky::core::tls::handshake CHAN   -> 1 done, 0 in progress
    tacky::core::tls::status CHAN      -> dict

TLS as a stacked channel over any byte channel, in the manner of `zlib
push`, with the XMPP connection's roots and the user's accepted
certificates (`-pin`, `-ignore-until`; CERTPIN): the transport of
tacky/net's https (HTTP-TCL.md §2), which loads it at its first https
request. `socket` is `::socket` and then `import`, what `http::register
https 443 tacky::core::tls::socket` calls. Non-blocking mode and the readable
and writable events work as on a socket; a TLS failure is a channel error with
`-errorcode {TACKY tacky::core 2 TLS}`, and the commands raise
`{TACKY tacky::core <code> <NAME>}`: ARG, TLS, PANIC, UNAVAILABLE, IO,
BAD_CHANNEL. The suite (`tests/test_tls.tcl`) runs against
tacky-core's `tls-test-server` (`make tls-test-server`).

The object below never blocks or touches a descriptor, so the Tcl event loop
drives it exactly as it drives a plain socket: the channel reads ciphertext
from the layer below, feeds it, and writes out what the object hands back.
The object is not synchronised (one thread at a time); a Tcl channel lives
on one thread, so the channel needs no lock of its own.
