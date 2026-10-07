# tacky-core

The native half under every host: the stream core (`src/stream/`: resolve,
connect, TLS, WebSocket, the bounded XML stream), the element view it hands
elements through (`src/view.rs`), the keyring's ABI and a sans-io TLS client;
and, in its `ffi` module (`src/ffi/`, the crate another-xmpp-ffi until
2026-09-29), the one C ABI every host links. The host runs the XMPP session
over a stream: authentication, binding, stream management and every stanza
are the host's (until 2026-10-07 the session was Rust, the crate tacky-xmpp).
libtacky's ext/core (the package `tacky::core`, the keyring's commands
among it) binds it for Tcl.

## The stream core (`src/stream/`)

One connection per handle. Its I/O thread resolves the domain (`srv.rs`:
RFC 6120 §3.2.1 and XEP-0368 SRV, merged and weighted, the `.` target
honoured; `hostmeta.rs`: XEP-0156's `wss://` endpoint), walks the candidates
(`transport.rs`: TCP, the STARTTLS preamble to `<proceed/>`, direct TLS with
the `xmpp-client` ALPN, WebSocket over tungstenite), verifies the
certificate against the platform's roots and the host's pins and exceptions
(`certtrust.rs`), and then only moves bytes, decrypted input into a bounded
buffer and the host's elements out, parked in `poll(2)` between them
(`wakeup.rs`). Parsing happens on the host's thread in its poll, with the
bounded reader of `xml.rs` (1 MiB a stanza, 100 levels, 65,536 elements, 256
attributes; both framings), so a stream restart resets the reader at the
element boundary. A failure of the dial carries its kind (`error.rs`), and
the connection's end is reported as one of io, tls, cert, timeout, resolve,
eof or refused from that kind, refused and resolve only when every candidate
failed so. Each connect step (a name and its addresses, tried RFC 8305's way
250 ms apart; the STARTTLS preamble; a TLS or WebSocket handshake) is bounded
by the step timeout as a whole; a polite close ends the TLS with close_notify,
and a server's TLS that ends without one before its XMPP footer is reported
as cut (io), after it as the end it is (eof). In the browser the same interface runs over
the page's WebSocket, XMLHttpRequest and timers (`browser/`), with no thread
and none of rustls, tungstenite or hickory.

## The C ABI (`src/ffi/`)

- **Stream** (`src/ffi/stream.rs`, header `include/tacky_core.h`, written
  by hand): `tacky_stream_new` / `_connect` / `_open` / `_send` / `_poll` /
  `_release` / `_close` / `_binding` / `_info` / `_stats` / `_destroy` and
  `tacky_stream_now_ms`, the events and the element as the plain C structs
  of the element view, the wake a data-less callback on the I/O thread.
- **XML** (`src/ffi/xml.rs`, the same header): `tacky_xml_parse` /
  `_root` / `_free` / `tacky_xml_write` / `tacky_xml_bytes_free`, the XML a
  stanza carries (an OMEMO envelope, a bookmark's extensions) to the
  element view and back, under the stream reader's bounds.
- **Keyring** (`src/ffi/keyring.rs`): `tacky_keyring_call(method, json) ->
  json`, one stateless call, no handle; the methods (`exists`, `new`,
  `info`, `unwrap`, `set_slot`, `clear_slot`, `set_autolock`,
  `set_pending_rekey`, `delete`, and the primitives `argon2id`, `seal`,
  `open`, `random`) and the `secret` object are the module's table. The
  store itself is the host's; this is the `.keys` file beside it
  (LOCALSTORE.md §3). JSON text, its bytes base64 inside it.
- **TLS** (`src/ffi/tls.rs`, the `net` feature; refuses otherwise):
  `tacky_tls_new` / `_new_trusting` / `_feed` / `_take` / `_write` /
  `_read` / `_state` / `_info` / `_close` / `_eof` / `_free` / `_destroy`,
  one `rustls::ClientConnection` per handle over the stream's own
  `tls_config`, its trust overrides and its info the structs of
  tacky_core.h, no socket: the host moves the bytes, and runs its own
  HTTP over it for https.
- **No crypto.** The stateless routines the crate carried until 2026-09-29
  (`axcrypto_*`: the push envelope, the X25519 keypair, the hashcash) went
  when tacky-core took the ABI in (the user's ruling: no crypto module under
  the core); they are the host's, over tacky-crypto in libtacky.
- **Errors** are integer codes; `tacky_stream_last_error()` (the same slot
  as `tacky_tls_last_error()` and `tacky_keyring_last_error()`) holds the
  message for the calling thread. A Rust panic below the ABI is caught at
  the boundary and comes back as `TACKY_STREAM_E_PANIC`,
  `TACKY_KEYRING_E_PANIC` or `TACKY_TLS_E_PANIC` with its message in the
  slot; nothing unwinds into the host and the handle stays valid (the crate
  docs, "Panics").

## Features

- `net` (default): the stream core over its I/O thread, and the TLS client.
  Off, the crate is the keyring and the fragment ABI alone (the TLS calls
  answer `TACKY_TLS_E_UNAVAILABLE`).
- `browser`: the stream core over the page's WebSocket, for
  `wasm32-unknown-emscripten`; built with `--no-default-features
  --features browser`.
- `bundled-roots`: Mozilla's roots compiled in beside the native store
  (iOS, which rustls-native-certs cannot read).

## The headers

`include/tacky_core.h` is written by hand (the stream, the fragments, the
view and their codes) and held to the Rust by `tools/check-core-header.py`;
`include/tacky_ffi.h` is **generated** from the Rust doc comments and
signatures with cbindgen and checked in, so a C reader and a Rust reader
see one reference.

```sh
make headers          # regenerate tacky_ffi.h (libtacky's root)
make check-headers    # fail if either header no longer matches
```

`make doc` runs the check.

## Tests

`cargo test`: the modules' own tests, and under `tests/` the
stream ABI end to end (`stream_*.rs`) against the TLS and WebSocket relay
of `examples/stream_relay.rs`, the view both ways, the transport's dial and
the host-meta reads. `examples/tls_test_server.rs` is the HTTPS peer of the
host's tests of the TLS client.

## Documentation

```sh
cargo doc --open
```

## Building

`cargo build` produces `libtacky_core.{a,so}`. A host links
the static archive (as `libtacky.a` does) or the shared object (as a host
whose several extensions load into one process does, sharing one copy).
Pure Rust throughout: no C library is linked beyond what aws-lc-rs builds,
and the same crate builds for the browser worker.

## License

GPL-3.0 (the repository's LICENSE, at libtacky's root).
