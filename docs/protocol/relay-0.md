# Stream relay test commands (`https://ns.another.im/relay/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/relay/0` |
| **Status** | Test-only. Spoken between the test suites and a test server on loopback; the library never sends it to a real server. No features.md row. |
| **Since** | libtacky v1.0.0-alpha6 (born under the `urn:` prefix of README.md's rename table; https://ns.another.im/ since v1.3.0-beta4) |
| **Code** | `tacky-core/examples/stream_relay.rs` (`NS_RELAY`, the echo loop), `tacky-core/tests/stream_support/mod.rs`, `tacky-core/tests/cov_conn.rs`, `ext/core/tests/test_stream.tcl` |
| **Disco feature** | none |
| **Depends on** | RFC 6120, RFC 7395 (the stream the relay serves) |

## 1. Purpose and requirements

The stream core (`tacky-core`) is tested against a relay: a small server
that speaks plain TCP, STARTTLS, direct TLS and WebSocket on 127.0.0.1, so a
suite in any language can test TLS, framing, stream restarts and bounds
without a real XMPP server. In echo mode the relay sends back every element
it reads, except a few commands in this namespace that make it do something
a test needs: cut the connection, write its footer, restart the stream,
send a burst or an oversized or malformed stanza, or report its view of the
TLS channel binding.

This is a test protocol. It is not shipped (the relay is a Cargo example,
so its server-side dependencies stay dev-dependencies), no library module
emits or reads it, and no XMPP peer should ever see it. It is documented
here only because the name is under `https://ns.another.im/`.

## 2. Version history

- `:0` (v1.0.0-alpha6): first and only version.

## 3. Wire format

Elements the test client sends, and what the relay does
(`stream_relay.rs`, the module header's table):

| element | the relay |
|---|---|
| `<drop/>` | cuts the connection |
| `<footer/>` | writes its stream footer, then goes on reading |
| `<restart/>` | answers `<restarted/>`, a new header and empty features in one write, then expects a new header |
| `<burst n='N'/>` | N `<message xmlns='jabber:client' id='bI'/>` in one write (or N frames) |
| `<big n='N'/>` | one `<message/>` whose `<body/>` holds N bytes |
| `<bottomless/>` | 200 nested `<a>` that never close |
| `<binding/>` | `<binding exporter='HEX' tls12-exporter='HEX' end-point='HEX'/>`, its view of the channel (lower-case hex; empty for what the connection has not) |
| `<garbage/>` | bytes that are not XML |
| `<wide n='N'/>` | one `<message/>` with N empty children |
| `<attrs n='N'/>` | one `<message/>` with N attributes |
| `<ping/>` | a WebSocket Ping, then `<pinged/>` |

Example, from `ext/core/tests/test_stream.tcl`:

```xml
<binding xmlns='https://ns.another.im/relay/0'/>
<!-- relay answers -->
<binding xmlns='https://ns.another.im/relay/0' exporter='9f3a...' tls12-exporter='' end-point='4c1d...'/>
```

## 4. Node and configuration

Not applicable.

## 5. Processing

Only the relay interprets these elements (`stream_relay.rs`, `Incoming::Stanza(el)
if el.ns() == NS_RELAY`); anything else is echoed back unchanged.

## 6. Business rules

1. The library MUST NOT send these elements to a server or a peer.
2. A new relay command is added to the relay's header table in the same
   change.

## 7. Security considerations

None for deployments: the relay listens on 127.0.0.1 only and is not part of
any release artefact.

## 8. Interoperability

Not applicable.
