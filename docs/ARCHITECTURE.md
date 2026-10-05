# Architecture

```
 host (anotherim-js worker / Tauri shell / anotherim-swift / tackyd-json / tacky-tk)
   │  JSON frames   ["module","method",{args},token]  →
   │                ["result"|"error",token,…]  ["event","module","Name",{…}]  ←
   ▼
 embed/tacky.c ── one backend thread with its own Tcl interpreter
   ▼
 lib/tackywire   dispatch: only methods in the schema (lib/tackywire/methods.tcl,
   │             generated); arguments typed; replies and events jsonified
   ▼
 lib/taco        the client object and one module per area (account, connection,
   │             roster, message, muc, omemo, calls, groupcall, file, …)
   ├── tackycore  ─ tacky-core (Rust)  ─ tacky-xmpp: the XMPP session, sans-io
   ├── tackykeyring ─ tacky-keyring (Rust): the key vault
   ├── sqlite3 (SQLCipher) ─ lib/tackystorage: one encrypted store per account
   ├── tackytls ─ lib/tackyhttp: HTTP uploads and downloads
   ├── tackyomemo: end-to-end encryption
   └── tacky::media: webrtc | another-rtc | host | remote backend for calls
```

**One contract.** `schema/tacky.schema.json` lists every module, method,
argument, reply, event and type. The hosts' bindings (`api.ts`,
`TackyWire.swift`) and the dispatch allow-list are generated from it; a
method not in the schema does not exist. Methods are `snake_case`, events
`<PascalCase>`, types `PascalCase`.

**The session is Rust, the client is Tcl.** tacky-xmpp is a sans-io state
machine (stream negotiation, SASL2, Bind 2, FAST, SCRAM with channel
binding, stream management with resume). tacky-core's runner owns the
socket and TLS (rustls, the system roots plus user pins) and hands stanzas
to Tcl as JSON trees. Everything above the stream (messages, archive,
rooms, encryption, calls, files) is taco's Tcl.

**The store.** Each account has its own SQLCipher database (`<jid>.aps`); a
data key sealed in the keyring (`<store>.keys`, Argon2id) unlocks them.
Acks to the server are released only after a stanza is stored.

**HTTP.** Every HTTP exchange is Tacky's: lib/tackyhttp (HTTP/1.1 in Tcl)
over tacky::tls (rustls, the connection's roots and the user's anchor).
Tacky's own transfers (file.tcl, the directory) use it through the
transfer object's `builtin` backend, and a host makes its own through the
`http` module: `http upload` (a file or bytes, PUT or POST), `http
download` (to a file or into the answer, with a size cap), `http request`
(a text exchange such as the SSO token), `http cancel` and `http
<Progress>`. So the certificate answers (an account's pins and exceptions,
or the installation's), https-only, an upload's same-origin redirect rule
and the automatic-fetch host gate hold for the hosts' requests too. The
one exception is the browser tab: its worker has no sockets (`-transfer
none`) and the page keeps its own fetch, under the browser's TLS and trust.

**Media.** Calls are Jingle in Tcl; the media engine is the backend the
host names (`-media-backend`): libwebrtc as a loaded `libtacky_webrtc.so`
(`webrtc`), the another-rtc repository's libdatachannel with rtc-ma/rtc-mv
(`another-rtc`), or the host's or the page's own (`host`, `remote`). A build
carries one native backend, webrtc or another-rtc, never both (deps.mk's
`MEDIA_BACKEND`); Android, iOS and Windows are webrtc-only. A group call (groupcall.tcl, XEP-0272 Muji with
XEP-0482 invites) is a MUC room and a mesh of those calls' legs, one per
pair of participants; calls.tcl carries the legs, groupcall decides who
calls whom.

**Builds.** The native archive is `dist/libtacky.a` (Tcl, the extensions
and the Rust core, statically linked); the browser build is
`platforms/wasm.mk` (Emscripten); iOS is `platforms/ios.mk`
(an xcframework). All run in the container image.

**Trust.** Peers' `from`, delay stamps, hashes and ids are checked before
use; secrets are redacted from logs; a certificate that fails verification
is reported to the host, which may pin that exact certificate or accept
failures for the host for 7 days.
