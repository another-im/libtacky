# tacky-core

The messenger core under every host (`src/`: the `Backend` trait, the XMPP
backend over tacky-xmpp, `Core` and its frame dispatcher;
the crate docs and libtacky's README say what each holds) and, in its
`ffi` module (`src/ffi/`, the crate another-xmpp-ffi until 2026-09-29), the
one C ABI every host links.

## The C ABI (`src/ffi/`)

The C ABI over the core (`tacky_core_*`), the keyring of `tacky-keyring`
(`tacky_keyring_*`), the XML boundary of `tacky-xmpp` (`axs_*`) and a
sans-io TLS client (`tacky_tls_*`): opaque
handles plus JSON, or plain bytes where there is no handle. One crate for all
of it, because two Rust static libraries each carry a copy of the standard
library and collide when linked into one binary.

- **Core** (`src/ffi/tackycore.rs`, header `include/tacky_core.h`):
  `tacky_core_open` / `_call` / `_poll` / `_durable` / `_free` /
  `_destroy`: accounts on every backend behind two calls over the frames of
  ARCHITECTURE.md §2.1 (tacky-core's `host` module docs). An XMPP account
  there is what the `axs_*` session handle was until 2026-09-29. Acks are
  the host's to release: `handled` (a frame) records what it has written,
  `tacky_core_durable` (or the `durable` frame) says it is on disk and every
  account sends the `<a/>` it owes (LOCALSTORE.md §4).
- **Keyring** (`src/ffi/keyring.rs`): `tacky_keyring_call(method, json) ->
  json`, one stateless call, no handle; the methods (`exists`, `new`,
  `info`, `unwrap`, `set_slot`, `clear_slot`, `set_autolock`,
  `set_pending_rekey`, `delete`, and the primitives `argon2id`, `seal`,
  `open`, `random`) and the `secret` object are the module's table. The
  store itself is Tcl's (the `sqlite3` package); this is the `.keys` file
  beside it (LOCALSTORE.md §3).
- **XML** (`src/ffi/session.rs`): `axs_parse_element` / `axs_write_element`
  convert between XML text a stanza carries and the JSON tree in the
  `{tag ns attrs body tail children}` shape; `axs_free` frees what they
  return.
- **TLS** (`src/ffi/tls.rs`, the `net` feature; refuses otherwise):
  `tacky_tls_new` / `_feed` / `_take` / `_write` / `_read` / `_state` /
  `_info` / `_close` / `_eof` / `_free` / `_destroy`, one
  `rustls::ClientConnection` per handle over the session crate's
  `tls_config`, no socket: the host moves the bytes. It is the TLS under the
  Tcl channel `tacky::tls` (ext/tackytls), which the transfers' HTTP client
  (lib/tackyhttp, Tcl) stacks on its socket for https. The crate's own HTTP
  client (`axh_*`, src/http.rs) went on 2026-09-29 (HTTP-TCL.md §4).
- **No crypto.** The stateless routines the crate carried until 2026-09-29
  (`axcrypto_*`: the push envelope, the X25519 keypair, the hashcash) went
  when tacky-core took the ABI in (the user's ruling: no crypto module under
  the core); the `tclcrypto` package (ext/tackycrypto, over
  native/tacky-crypto) is what Tacky calls.
- **Errors** are integer codes; `axs_last_error()` holds the message for the
  calling thread, shared by every prefix. A Rust panic below the ABI
  is caught at the boundary and comes back as `TACKY_CORE_E_PANIC`,
  `TACKY_KEYRING_E_PANIC`, `AXS_E_PANIC` or `TACKY_TLS_E_PANIC` with its message in the slot; nothing unwinds into
  the host and the handle stays valid (the crate docs, "Panics").

## Features

- `net` (default): the core's XMPP accounts over the blocking `Runner`.
  Off, the crate is the keyring and XML ABI alone (the TLS calls answer
  `TACKY_TLS_E_UNAVAILABLE`).
- `browser`: the core's XMPP accounts over `tacky-xmpp`'s browser driver,
  for `wasm32-unknown-emscripten`; built with `--no-default-features
  --features browser`.
- `bundled-roots`: passes the session crate's feature through (iOS).

## The header

`include/tacky_ffi.h` is **generated** from the Rust doc comments and
signatures with cbindgen and checked in. It is the same text `cargo doc`
shows for each function, so a C reader and a Rust reader see one reference.

```sh
cargo install cbindgen
make -f deps.mk headers          # regenerate (libtacky's root)
make -f deps.mk check-headers    # fail if the checked-in header is stale
```

`make -f deps.mk doc` runs the check. The build container has no cbindgen,
so recent additions (the keyring ABI included) were written into the header
by hand in cbindgen's shape; `check-headers` on a machine with one confirms
or corrects them.

## Documentation

```sh
cargo doc -p tacky-core --open
```

The `keyring` and `session` module pages describe the JSON shapes
and byte layouts: the method table, the tree; the `host` module the frames.

## Building

`cargo build -p tacky-core` produces `libtacky_core.{a,so}`. A
host links the static archive (as `libtacky.a` does) or the shared object
(as the `tackykeyring`, `tackyxml`, `tackytls` and `tackycore` Tcl extensions do, sharing one copy).
Pure Rust throughout: no C library is linked, and the same crate builds
for the browser worker.

## License

GPL-3.0 (the workspace's LICENSE, at libtacky's root).
