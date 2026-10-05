# tacky-xmpp

The XMPP connection for one account: sans-io stream negotiation (STARTTLS,
SASL SCRAM, resource binding, XEP-0198 stream management), blocking transports
over rustls and WebSocket, and a `Runner` that owns the session across
connections -- the state machine, connect watchdog, reconnect backoff, resume
and replay, suspend/resume for a backgrounded host, XEP-0352 CSI -- with
inbound acks released by the host once it has made the stanzas durable
(`handled`, then `durable`).

Stanzas are `minidom::Element`. Hosts exchange elements and events; nothing
in the crate makes the host touch a socket, a handshake or XML text.

## Documentation

```sh
cargo doc -p tacky-xmpp --all-features --open
```

The front page maps the layers (`xmlstream`, `stream`, `auth`, `transport`,
`session`, `runner`, `browser`, `api`, `plugin`, `ffi`, `fakepeer`) and has
a complete runnable example that dials the in-process peer, authenticates
with real SCRAM, sends a message and closes.

## Features

- `net` (default): the blocking transports, the threaded `Runner`
  (`src/runner.rs`, the shell that gives `session::Session` a thread per
  dial and a timer thread) and the `fakepeer` test fixture. Off, the crate
  is pure sans-io -- `stream::Stream` takes bytes and returns bytes and
  events, `session::Session` takes bytes and a clock and returns bytes,
  orders and events -- for a host with its own event loop.
- `browser`: the browser shell of the same session (`src/browser.rs`), for
  `wasm32-unknown-emscripten`: the one `session::Session`, the same events
  in the same order, but bytes arrive from a WebSocket the page owns and
  time from `emscripten_set_timeout`, on one thread with no blocking. Pulls
  in no dependencies. The policy exists once (XMPPCUT.md §5 in the
  superproject): neither shell holds a line of it.
- `bundled-roots`: Mozilla's root store (`webpki-roots`) compiled into the
  TLS trust beside whatever the native store yields. For iOS, where
  `rustls-native-certs` has no backend; off elsewhere.

The runner's wait is one blocking primitive per platform (`src/wakeup.rs`):
`eventfd` + `poll` on Linux and Android, a pipe + `poll` on every other Unix
(macOS, iOS, the BSDs), a loopback TCP pair + `WSAPoll` on Windows.

## Documentation checks

Every public item is documented (`missing_docs` is a workspace lint) and the
docs build clean with `-D warnings` for the default, `--all-features` and
`--no-default-features` configurations; the front page adapts its links to
the features present. docs.rs builds with `--cfg docsrs`, which marks the
`net`-only modules as such.

## Tests

`cargo test -p tacky-xmpp`: the negotiation tests split the
transcript at every byte boundary; the runner and TLS tests dial `fakepeer`
on the loopback, which verifies SCRAM-SHA-256 for real, binds, enables and
resumes XEP-0198, serves a certificate
generated in the test (`rcgen`), and drops connections on command. Nothing
leaves the machine.

## License

GPL-3.0 (the file LICENSE beside this README, the same as libtacky's).
