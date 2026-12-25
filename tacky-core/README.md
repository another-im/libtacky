# tacky-core

The native half under every host: the stream core (`src/stream/`: resolve,
connect, TLS, WebSocket, the bounded XML stream), the element view it hands
elements through (`src/view.rs`), the net subsystem (`src/net/`: a connect
for a host's own sockets, a sans-io TLS client and a WebSocket client) and
the keyring's ABI;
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
- **JSON** (`src/ffi/json.rs`, the same header): `tacky_json_parse` /
  `_root` / `_free`, JSON text parsed by the crate's serde_json into the
  same kind of plain-C-struct view (`tacky_json_node_t`) the element view
  uses, so a host needs no parser of its own; writing stays the host's
  (quoting a string is all it takes).
- **Keyring** (`src/ffi/keyring.rs`): one typed stateless call per method,
  no handle: `tacky_keyring_exists`, `_new`, `_info`, `_unwrap`,
  `_set_slot`, `_clear_slot`, `_set_autolock`, `_set_pending_rekey`,
  `_delete`, and the primitives `_argon2id`, `_seal`, `_open`, `_random`,
  `_params`; a path is a `tacky_str_t`, a secret a
  `tacky_keyring_secret_t`, results plain structs (`tacky_keyring_info_t`,
  `tacky_keyring_params_t`), arrays the caller sizes, or a buffer
  `tacky_keyring_free` wipes. The store itself is the host's; this is the
  `.keys` file beside it (tacky-keyring/README.md). It was one JSON call,
  `tacky_keyring_call(method, json) -> json`, until 2026-10-08.
- **Net** (`src/ffi/net/`, over `src/net/`): what a host needs for a
  protocol of its own, over the stream core's resolver, dial and trust.
  - **Socket** (`socket.rs`; the `net` feature, not in the browser
    build): `tacky_net_socket_new(host, port, timeout_ms, wake, ud)` /
    `_poll` / `_cancel` / `_release` / `_destroy` and
    `tacky_net_last_error`, one TCP connect per handle by the stream
    core's resolve and RFC 8305 dial within one timeout (30 s by default),
    on a thread of its own behind the stream's wake; its one event, DONE
    (`tacky_net_socket_event_t`: `ok`, the socket `fd`, `peer`, `port`, or a
    `TACKY_NET_K_*` kind and the reason), hands the socket over
    non-blocking, the host's from then on.
  - **TLS** (`tls.rs`; the `net` feature, refuses otherwise):
    `tacky_net_tls_new` / `_new_trusting` / `_feed` / `_take` / `_write` /
    `_read` / `_state` / `_info` / `_close` / `_eof` / `_free` /
    `_destroy`, one `rustls::ClientConnection` per handle over the
    stream's own `tls_config`, its trust overrides and its info
    (`tacky_net_tls_info_t`) the structs of tacky_core.h, no socket: the
    host moves the bytes (over the connect's socket or its own). It was
    `tacky_tls_*` until 2026-10-07.
  - **WebSocket** (`ws.rs`; every build): `tacky_net_ws_new(config,
    wake, ud, &h)` / `_send` / `_ping` / `_close` / `_poll` / `_release` /
    `_destroy` and `tacky_net_ws_last_error`, one RFC 6455 client
    connection per handle (`tacky_net_ws_config_t`: the URL, extra headers,
    subprotocols, a timeout, a SOCKS5 proxy, a PEM anchor file, the trust
    overrides). Natively a thread per connection dials as the socket
    does, wraps TLS by the stream's `tls_config` and runs tungstenite (no
    compression; 1 MiB messages); in the browser build the page's
    WebSocket. Its events (`tacky_net_ws_event_t`: OPEN or FAILED, TEXT,
    BINARY, PONG, ERROR, CLOSE with its code) are polled behind the
    stream's wake.
- **No crypto.** The stateless routines the crate carried until 2026-09-29
  (`axcrypto_*`: the push envelope, the X25519 keypair, the hashcash) went
  when tacky-core took the ABI in (the user's ruling: no crypto module under
  the core); they are the host's, over tacky-crypto in libtacky.
- **Errors** are integer codes; `tacky_stream_last_error()` (the same slot
  as `tacky_net_last_error()`, `tacky_net_tls_last_error()` and
  `tacky_keyring_last_error()`) holds the
  message for the calling thread. A Rust panic below the ABI is caught at
  the boundary and comes back as `TACKY_STREAM_E_PANIC`,
  `TACKY_KEYRING_E_PANIC`, `TACKY_NET_E_PANIC`, `TACKY_NET_TLS_E_PANIC` or
  `TACKY_NET_WS_E_PANIC` with
  its message in the
  slot; nothing unwinds into the host and the handle stays valid (the crate
  docs, "Panics").

## Features

- `net` (default): the stream core over its I/O thread, the connect and the
  TLS client. Off, the crate is the keyring and the fragment ABI alone (the
  TLS calls answer `TACKY_NET_TLS_E_UNAVAILABLE`; there is no connect).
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
the host-meta reads; the connect against loopback listeners (a closed port,
a black hole, a slow lookup cancelled, literal IPv4 and IPv6, `localhost`)
in `src/net/socket/tests.rs` and through its ABI in
`src/ffi/net/socket/tests.rs`; the WebSocket client against in-process
servers (plain, TLS, through a SOCKS5 proxy) and the browser backend
against a fake page in `src/net/ws/tests.rs`, and through its ABI in
`src/ffi/net/ws/tests.rs`. `examples/tls_test_server.rs` is the HTTPS
peer of the host's tests of the TLS client, `examples/ws_test_server.rs`
the WebSocket peer of its tests of the WebSocket client.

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

GPL-3.0-only (the repository's LICENSE, at libtacky's root).
