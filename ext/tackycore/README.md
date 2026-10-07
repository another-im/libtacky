# ext/tackycore -- the Tcl 9 binding of tacky-core

One stubs-linked extension over the C ABI of `native/tacky-core`
(`tacky_core.h` and the `tacky_ffi.h` it includes), with three packages
from its one Init, `Tackycore_Init`: a `package require` of any of them
loads the one shared object and provides all three. tackyxml and tackytls
were extensions of their own until 2026-10-07; their package names,
commands and error codes are unchanged.

| file | package | commands | over |
|---|---|---|---|
| `tackycore.c` | `tackycore` 0.1 | `tacky::core open/call/poll/destroy/durable/settings/tree/decode` | the core's frames (`tacky_core_*`) |
| `tackyxml.c` | `tackyxml` 0.1 | `tacky::xml::parse`, `tacky::xml::write` | the XML boundary (`axs_*`) |
| `tackytls.c` | `tackytls` 0.1 | `tacky::tls::import/socket/handshake/status` | the sans-io TLS object (`tacky_tls_*`) |

`deps.mk`'s `tackycore` (`make tackycore`) builds `_build/ext/tackycore/`:
`tackycore.so`, linked against the one `libtacky_core.so` beside
tackykeyring.so (RUNPATH `$ORIGIN/../tackykeyring`), and a `pkgIndex.tcl`
that names the three packages, each loaded as `Tackycore`. In
`libtacky.a` it is one static library, `libtackycore.a` of three objects,
registered by `embed/tacky.c` and reached through `lib/tackycore`'s
zipfs-only index. The browser build (`platforms/wasm.mk`) compiles
`tackycore.c` and `tackyxml.c` alone with `-DTACKY_WITHOUT_TLS`: its core
is built without `net` and has no TLS object, so there is no `tackytls`
there. The node and JSON conversions all three use are
`../common/atcl_json.h`'s.

`make test-tackycore` runs the three suites under `tests/`, each followed
by its fault suite under `../common/tests/fault_shim.c` (what no input makes
the FFI say), then Tacky's `tests/tcl/test_session.tcl`. Each suite is a
plain script that takes the extension's directory:

    tclsh9.0 tests/test_tackycore.tcl _build/ext/tackycore
    tclsh9.0 tests/test_tackyxml.tcl  _build/ext/tackycore
    tclsh9.0 tests/test_tackytls.tcl  _build/ext/tackycore <tls-test-server>

## tackycore: the core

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
bookmark's extension blob, a decrypted push payload), parsed and written by
the same minidom the wire uses. A node is the `{tag ns attrs children body
tail}` dict xmpprw defines. Errors: `{ATCL tackyxml <code> <NAME>}`, ARG,
CLOSED, IO, PANIC.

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
