# ROBOTS.md: for AI agents working in libtacky

The architecture first, then where things are, the rules (not optional) and
how a XEP is added. The handbook of the API a host speaks is
[HANDBOOK.md](HANDBOOK.md); the same contract as tables is [docs/API.md](docs/API.md).

## Architecture

```
 host (Tauri shell / anotherim-swift / tackyd-json, over libtacky.a;
       the anotherim-js worker, over platforms/wasm.mk's build)
   │  JSON frames   ["module","method",{args},token]  →
   │                ["result"|"error",token,…]  ["event","module","Name",{…}]  ←
   ▼
 embed/tacky.c ── one backend thread with its own Tcl interpreter: every
   │              extension's *_Init (embed/extensions.h), then
   │              ::tacky::wire::boot with the host's sink
   ▼
 lib/tackywire   dispatch: only methods in the schema (lib/tackywire/methods.tcl,
   │             generated); arguments typed; replies and events jsonified
   ▼
 lib/taco        the client object and one module per area (account, connection,
   │             roster, message, muc, omemo, calls, groupcall, file, …)
   ├── lib/taco/session: the XMPP session, Tcl
   │     └── tackycore  ─ tacky-core (Rust): the stream core, one connection
   │                      per handle (resolve, connect, TLS, XML)
   ├── tackykeyring ─ tacky-keyring (Rust): the key vault
   ├── sqlite3 (SQLCipher) ─ lib/tackystorage: one encrypted store per account
   ├── tackytls ─ lib/tackyhttp: HTTP uploads and downloads
   ├── tackyomemo ─ tacky-ratchet (Rust): the OMEMO ratchet; device lists,
   │             bundles, trust and the stanzas are omemo.tcl's
   └── tacky::media: webrtc | datachannel | host | remote backend for calls
```

**One contract.** `schema/tacky.schema.json` lists every module, method,
argument, reply, event and type. The hosts' bindings (`api.ts`,
`TackyWire.swift`) and the dispatch allow-list are generated from it; a
method not in the schema does not exist. Methods are `snake_case`, events
`<PascalCase>`, types `PascalCase`.

**The session is Tcl, the stream is Rust.** tacky-core's stream core owns
one connection per handle: it resolves the domain (SRV, XEP-0156
host-meta), walks the candidates (STARTTLS, direct TLS, WebSocket),
verifies the certificate (rustls, the system roots plus the user's pins
and exceptions), and turns bytes into elements and back under bounds,
handing them to Tcl as plain C structs (`tacky::stream`). The XMPP session
is `lib/taco/session/` in Tcl over it: stream negotiation, SASL and SASL2,
Bind 2, FAST, SCRAM with channel binding, stream management with resume,
CSI, the liveness rules and reconnects, the XML console (the Rust session,
tacky-xmpp, did this until 2026-10-07). Everything above the session
(messages, archive, rooms, encryption, calls, files) is taco's Tcl too.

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
host names (`-media-backend`): one of native/tacky-media's two
implementations of `tacky_media.h` under the one binding `ext/tackymedia`
-- libwebrtc as `libtackymedia_webrtc.so`, opened by path (`webrtc`), or
libdatachannel with rtc-ma/rtc-mv as the linked libtackymedia
(`datachannel`) -- or the host's or the page's own (`host`, `remote`). A
build carries one native backend, webrtc or datachannel, never both
(deps.mk's `MEDIA_BACKEND`); Android, iOS and Windows are webrtc-only. A group call (groupcall.tcl, XEP-0272 Muji with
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

## Where things are

- `lib/taco/modules/*.tcl`: one module per protocol area. Most features
  are Tcl.
- `lib/taco/session/*.tcl`: the XMPP session (stream, SASL, bind, FAST, SM,
  CSI, liveness, console); its README is the contract with connection.tcl.
- `native/tacky-core/src`: the stream core (`stream/`: resolve, connect,
  TLS, the XML reader), the element view, the C ABI (`ffi/`, headers
  `include/tacky_stream.h` and `tacky_ffi.h`). `tacky-keyring`: the vault.
  `native/tacky-crypto`: the primitives (digests, HMAC, HKDF, PBKDF2, AES,
  X25519) the tclcrypto package, SQLCipher and the ratchet run on.
  `native/tacky-ratchet`: OMEMO 0.3's X3DH, Double Ratchet and XEdDSA,
  with a C ABI; everything else of OMEMO is `lib/taco/modules/omemo.tcl`.
- `ext/*`: the C Tcl bindings for the Rust crates, SQLCipher and TLS.
  `embed/`: the host-facing C API (`tacky.h`), the daemon `tackyd.c` that
  hosts it on stdin/stdout, and `tclimage.tcl`, which zips `lib/` into the
  archive.
- `schema/tacky.schema.json`: the wire contract. `tools/api/`: its checker and
  generators; `docs/API.md` (tables) and `HANDBOOK.md` (the handbook: the
  signatures from the schema, the prose from `docs/`) come from it.
- `tests/taco/`: the Tcl suites (`mock_conn.tcl`, `mock_stream.tcl`,
  `fakepeer.tcl` and `xmlpeer.tcl` are the stand-ins and peers; the
  session's own suites are `test_session_*.tcl`). The Rust tests are in
  each crate's `tests/`.

## Rules

1. **Build and test only in the container** (`docker/run.sh …`), with every
   core (`make -j$(nproc)`, `tests/run.tcl -j $(nproc)`). The gate is
   `docker/in-image.sh all test REQUIRE=1`: a missing prerequisite fails,
   it never skips.
2. **Never start real XMPP servers or other containers** unless asked. Use
   the in-process peers.
3. **The wire contract.** A method not in the schema does not exist. Add it
   to `schema/tacky.schema.json` with a doc string, run `make gen-api`, and
   commit the regenerated files (in libtacky and in the clients beside it).
   `make check-api` must pass. Every method is `snake_case` (the older camelCase
   ones were renamed before the API froze, and check-api refuses a new one),
   events `<PascalCase>`, types `PascalCase`. Generated files (`docs/API.md`, `HANDBOOK.md`,
   `lib/tackywire/methods.tcl`, `tacky_ffi.h`, the surfaces, the clients'
   `api.ts` and `TackyWire.swift`) are never edited by hand.
4. **Every fix gets a test that fails without it.** Tests are named as
   sentences, in the style of the suite beside them.
5. **Commits.** Small, one per change. The message is one descriptive
   paragraph saying what changed and why. No `Co-Authored-By`.
6. **Security.** Never trust a peer's `from`, `<delay>` stamp, hash or id
   unchecked. Never log secrets (use `redact`). Never accept a certificate
   except through the pin or the 7-day exception. Never run peer data
   through `eval`, `subst` or a command prefix.
7. **XMPP only.** No Telegram, Matrix or mail code comes back.

## Adding a XEP, in short

1. Write a module in `lib/taco/modules/<name>.tcl` (a snit type like its
   neighbours), register it in `lib/taco/taco.tcl`, and add its disco
   feature to `caps.tcl`.
2. Handle stanzas through the client bus (`OnMessage` / IQ handlers). Check
   who sent each one.
3. Expose methods and events in the schema, run `make gen-api`, and give
   tackywire the reply types.
4. Test with `mock_conn` in `tests/taco/test_<name>.tcl`: the happy path, a
   spoofed sender, and errors.
5. Run `make test` and `make check-api` in the container.

XEP-0333 chat markers are a complete worked example: inbound parsing,
storage, the `message mark_displayed` method and the `<OwnRead>` event are
all in `lib/taco/modules/message.tcl`, and their tests are in
`tests/taco/test_message*.tcl`.
