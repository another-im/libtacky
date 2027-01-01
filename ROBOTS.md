# ROBOTS.md: for AI agents working in libtacky

The architecture first, then where things are, the rules (not optional),
how a XEP is added, the decisions behind the current shape and the work in
flight, how to work here efficiently, the open findings of the audits and
probes, and the details the human docs leave out. The handbook of the API a
host speaks is generated and committed: `make handbook` writes it to
`HANDBOOK.md`.
Dates are when a decision was made; check `git log` for what landed since.

## Architecture

```
 host (an app or tackyd-json, over libtacky.a;
       a browser worker, over platforms/wasm.mk's build)
   │  JSON frames   ["module","method",{args},token]  →
   │                ["result"|"error",token,…]  ["event","module","Name",{…}]  ←
   ▼
 embed/tacky.c ── one backend thread with its own Tcl interpreter: every
   │              extension's *_Init (embed/extensions.h), then
   │              ::tacky::core::wire::boot with the host's sink
   ▼
 tacky/core/wire   dispatch: only methods in the schema (tacky/core/methods.tcl,
   │             generated); arguments typed; replies and events jsonified
   ▼
 tacky/xmpp/client the client object, over tacky/xmpp: one module
   │             per area (account, connection, roster, message, muc, omemo,
   │             calls, groupcall, file, …), the XEP modules a component
   │             (tacky/xmpp/services/component) loads too
   ├── tacky/xmpp/session: the XMPP session, Tcl
   │     └── tacky::core ─ tacky-core (Rust): the stream core, one connection
   │                      per handle (resolve, connect, TLS, XML)
   ├── tacky::core::keyring ─ tacky-keyring (Rust): the key vault
   ├── sqlite3 (SQLCipher) ─ tacky/core/storage.tcl: one encrypted store per account
   ├── tacky::core::net ─ three children: socket (tacky-core (Rust): resolve,
   │             RFC 8305 dial, cancel), tls (rustls, the sans-io client)
   │             and ws (a WebSocket client, tungstenite on a thread)
   ├── tacky::http ─ tacky/http (Tcl library): HTTP/1.1 uploads and downloads,
   │             several at once, over tacky::core::net::socket, TLS plugged
   │             in (default tacky::core::net::tls::import)
   ├── tacky::omemo ─ tacky-omemo (Rust): the OMEMO ratchet; device lists,
   │             bundles, trust and the stanzas are omemo.tcl's
   ├── tacky::otr ─ tacky-otr (Rust): OTR version 3's keys, DSA and SMP;
   │             the protocol is tacky/xmpp/encryption/otr/otr-protocol.tcl's
   ├── tacky::mtproto ─ tacky-mtproto (Rust): MTProto 2.0's end-to-end
   │             encryption; the secret chats' protocol is tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl's
   ├── tacky::olm ─ tacky-olm (Rust, over vodozemac): Olm, Megolm, the SAS
   │             and Ed25519 for Matrix chats through a gateway
   ├── tacky::livekit ─ tacky-livekit (Rust, sans-I/O): the LiveKit client,
   │             LiveKit signalling, frame E2EE and the key policy, for
   │             MatrixRTC (tacky::matrixrtc, the same binding) and MUX voice
   └── tacky::media: webrtc | datachannel | host | remote backend for calls
```

**One contract.** `schema/tacky.schema.json` lists every module, method,
argument, reply, event and type. The dispatch allow-list, the handbook
and a host's TypeScript, Swift or Rust bindings are generated from it; a method
not in the schema does not exist. Methods are `snake_case`, events
`<PascalCase>`, types `PascalCase`.

**The session is Tcl, the stream is Rust.** tacky-core's stream core owns
one connection per handle: it resolves the domain (SRV, XEP-0156
host-meta), walks the candidates (STARTTLS, direct TLS, WebSocket),
verifies the certificate (rustls, the system roots plus the user's pins
and exceptions), and turns bytes into elements and back under bounds,
handing them to Tcl as plain C structs (`tacky::core::stream`). The XMPP session
is `tacky/xmpp/session/` in Tcl over it: stream negotiation, SASL and SASL2,
Bind 2, FAST, SCRAM with channel binding, stream management with resume,
CSI, the liveness rules and reconnects, the XML console (the Rust session,
tacky-xmpp, did this until 2026-10-07). The bound on what goes out is the
writer's, where the bytes are counted: its own 1 MiB always, and the
server's XEP-0478 limit, which the session sets on each dial's stream
(see "Stanza bounds" below); and the outbox's, 8 MiB not yet on the
wire. Everything above the session (messages, archive, rooms,
encryption, calls, files) is backend's Tcl too.

**The store.** Each account has its own SQLCipher database (`<jid>.aps`); a
data key sealed in the keyring (`<store>.keys`, Argon2id) unlocks them.
Acks to the server are released only after a stanza is stored.

**HTTP.** `tacky::core::net` has two children, `socket` (connect, cancel:
the stream core's own resolve, happy eyeballs and deadline, since
2026-10-07) and `tls` (rustls, the connection's roots and the user's
anchor). Every HTTP exchange is Tacky's own, over the Tcl library
`tacky::http` (`tacky/http/`): HTTP/1.1 dialled through
`tacky::core::net::socket`, https wrapped through a pluggable TLS plug
(the handle's `-tls`, `tacky::core::net::tls::import` by default), plain
http sent only to this machine and https never followed down to http. One
handle runs any number of transfers at once, each its own socket (and, for
https, its own TLS channel), driven by the event loop rather than blocking
it. A Tcl program calls its one-call verbs (`tacky::http::get`, `post`,
`put`, `cancel ID`); see `tacky/http/README.md` for the handle API, the
request spec and the events. (The engine was `tacky::core::net::http`, a
third child of `net`, `tacky/core/net/http.tcl`, until the library
replaced it with a rewrite for readability, documentation and tests.)
The library moves at most 64 KiB per event-loop turn (`CHUNK` in
`tacky/http/transfer.tcl`: one read, one text-body write or one `fcopy
-size`), so transfers side by side never stall the interpreter;
`tests/http/test_http_parallel.tcl` measures the worst stall under its
`WORST_STALL_MS` bound of 50 ms (0 to 9 ms measured). `tests/run.tcl` runs
tests/client and tests/http; `run.tcl http` runs that directory, `run.tcl
http/test_x.tcl` one suite, and the suites never call `cleanupTests`,
which would zero the counts the runner reads.
Tacky's own transfers
(file.tcl) use it through the
transfer object's `builtin` backend, and a host makes its own through the
`http` module: `http upload` (a file or bytes, PUT or POST), `http
download` (to a file or into the answer, with a size cap), `http request`
(a text exchange such as the SSO token), `http cancel` and `http
<Progress>`. So the certificate answers (an account's pins and exceptions,
or the installation's), https-only, an upload's same-origin redirect rule
and the automatic-fetch host gate hold for the hosts' requests too. The
one exception is the browser tab: its worker has no sockets (`-transfer
memory`) and the page keeps its own fetch, under the browser's TLS and
trust; what Tacky itself must ask over HTTP and keeps in memory (OAuth's
discovery, registration and token, ejabberd's page) is handed to the page
as `file <Transfer>`, and a transfer of a file is refused -- except, with
`-transfer-sealed 1` (since 1.3.0), a sealed one (httptransfer.tcl `-sealed`):
the ciphertext of a Megolm or Matrix file that matrix.tcl uploads
(`file UploadSealed`) or file.tcl fetches for a keyed mxc:// or
megolm+https:// url, handed over by its path in the worker's file system
for the page to PUT or GET there. The key stays in Tacky; message
HostUploads stays 0, so the page's seam for every other file is unchanged.

**WebSocket.** `tacky::core::net::ws` (since 1.3, for MatrixRTC's
LiveKit signalling and any later `wss://` need) is a generic RFC 6455
client: `connect URL ?-headers? ?-protocols? ?-timeout? ?-proxy? ?-cafile?
?-overrides? -command CB ?-event EV` answers a command H at once; CB gets
`{ok 1 protocol peer port tls exception pinned}` or `{ok 0 kind error}`
(kinds resolve, refused, timeout, tls, handshake, io, cancelled), EV the
`text`, `binary`, `pong`, at most one `error` and last one `close {code
reason clean}`, after which H is gone; `$H send -text|-binary`, `$H ping
?bytes?`, `$H close ?code? ?reason?`, `$H destroy` (no close frame, no
more callbacks). The work is Rust (`tacky-core/src/net/ws.rs`,
`net/ws/{session,native,browser}.rs`, ABI `tacky_net_ws_*` in
`src/ffi/net/ws.rs`, binding `ext/core/ws.c`): natively one thread per
connection dials with `net::socket::connect_via` (SOCKS5 included, the
proxy resolving), wraps TLS with the stream core's `tls_config_flagged`
(roots + `-cafile` + the CERTPIN overrides, ALPN http/1.1; `exception`
and `pinned` reported like the stream's link), runs the Upgrade under one
deadline (`StepGuard`), then goes non-blocking and waits with
`stream::wakeup::wait_rw` on the socket and its wakeup. tungstenite does
framing, masking, fragments, the automatic pong and the close handshake;
`permessage-deflate` is never offered. Bounds: 1 MiB per message and frame
(1009 past it), 125-byte pings, close codes 1000 or 3000-4999 and 123-byte
reasons, `OUTPUT_CAP` 8 MiB unsent (FULL), `INPUT_CAP` 16 MiB unpolled
(the thread stops reading, within one message of it since 1.3.5), `CLOSE_WAIT` 5 s for the server's close frame
(then 1006). The browser build (`browser` on Emscripten) is the page's
WebSocket through `emscripten/websocket.h` (`net/ws/browser/sys.rs`, its
logic tested natively over `browser/fake.rs`): the same events and ABI;
`-headers`, `-proxy`, `-cafile`, `-overrides` and `ping` answer
UNAVAILABLE there, timeouts and the close wait are page timers. Design
§4.5 of the MatrixRTC note shows `-tls prefix`; there is no TLS plug here,
TLS being rustls inside the connection's thread, so the trust options are
the stream's (`-cafile`, `-overrides`). Tests: Rust `net/ws/tests.rs` and
`ffi/net/ws/tests.rs` (in-process tungstenite servers, rcgen TLS, a
SOCKS5 of their own), `ext/core/tests/test_ws.tcl` against
`examples/ws_test_server.rs` (`make ws-test-server`, test-core), fuzz
target `core_ws` (`Session::raw` over split server bytes). `tacky/http`
still refuses Upgrade (its own client headers and a 101 answer,
test_http_spec.tcl and test_https.tcl).

**Media.** Calls are Jingle in Tcl; the media engine is the backend the
host names (`-media-backend`): one of tacky-media's two
implementations of `tacky_media.h` under the one binding `ext/media`
-- libwebrtc as `libtackymedia_webrtc.so`, opened by path (`webrtc`), or
libdatachannel with rtc-ma/rtc-mv as the linked libtackymedia
(`datachannel`) -- or the host's or the page's own (`host`, `remote`). A
build carries one native backend, webrtc or datachannel, never both
(deps.mk's `MEDIA_BACKEND`); Android, iOS and Windows are webrtc-only. A group call (groupcall.tcl, XEP-0272 Muji with
XEP-0482 invites) is a MUC room and a mesh of those calls' legs, one per
pair of participants; calls.tcl carries the legs, groupcall decides who
calls whom. RTCP is multiplexed where the peer does it, on its own ICE
component where it does not (webrtc's rtcp_mux_policy negotiate, since
1.2.4: Kaidan 0.16 answers with no `<rtcp-mux/>`); the caller holds RTCP
candidates until the answer says which. Since 1.2.4 a call's first answer
the backend refuses fails the call (`<Failed>` with `session-accept
rejected: …`, session-terminate `<failed-application/>` to the peer)
instead of ringing on. A file goes by HTTP upload unless `file_transfer_p2p` is "1"
(message.tcl DirectTarget, since 1.1.0-rc3), or the server takes no upload
of it (no XEP-0363 service, or over its limit), in a one-to-one chat with
a contact; "0" and unset alike leave only that fallback, "0" besides
opening no SOCKS5 listener of ours. Since 1.2.9 an upload that fails for
any reason but a cancel goes direct the same way while `file_direct_fallback`
is unset or "1"; at "0" the row fails with `<Status>` `-direct` 1/0 and
`message send_direct` sends it when the host asks (files/httpupload.tcl `done`,
files/directs.tcl `fallsBack`); a file over the known limit is not tried. A file goes up
encrypted (XEP-0454) exactly when its message is (OMEMO; UploadEncrypt):
since 1.4.0 `file_never_plain` is no longer read, and a chat in the clear
uploads in the clear. A direct file (jinglefile.tcl) tries the data channel, then
SOCKS5 (XEP-0260 over XEP-0065, s5b.tcl: plain Tcl sockets, a listener only
on the address of the route to the server and only while a session wants
it, none with `file_transfer_p2p` "0"), then IBB, each failure a
transport-replace to the next and the last an upload; through an
account's proxy nothing is direct (no listener, no direct candidate, only
the peer's proxy candidates, every connection through the account's proxy).

**Builds.** The native archive is `dist/libtacky.a` (Tcl, the extensions
and the Rust core, statically linked); the browser build is
`platforms/wasm.mk` (Emscripten); iOS is `platforms/ios.mk`
(an xcframework). All run in the container image. Every end-to-end
encryption protocol is a build option (`protocols.mk`: `WITH_OMEMO`,
`WITH_OLM`, `WITH_OTR`, `WITH_MTPROTO`, `WITH_LIVEKIT`, `WITH_MATRIXRTC`,
`WITH_OPENPGP`, `WITH_CHATMAIL`; since 1.5.0 only OMEMO on by
default; "Optional protocols" below); `make config` says what a build
carries.

**Trust.** Peers' `from`, delay stamps, hashes and ids are checked before
use; secrets are redacted from logs; a certificate that fails verification
is reported to the host, which may pin that exact certificate or accept
failures for the host for 7 days. The crypto, keyring and OMEMO crates
wipe what they hold, but that ends at the ABI: key material and plaintext
handed to Tcl live in Tcl values, which cannot be wiped; the control
there is the stores' encryption at rest (SQLCipher, the sealed keyring).

## Where things are

- `tacky/xmpp/`: the client's modules and the protocol helpers, in folders by
  subject (`messages/`, `rooms/`, `calls/`, `encryption/omemo/` ...), each with
  a README.md that says what every file is and where which XEP lives.
  `tacky/xmpp/modules.tcl` lists the modules the client loads: a new one has
  its line there and in its folder's README (`tests/client/test_layout.tcl`
  holds both, and a file to 10,000 lines of code). Most features are Tcl.
- `tacky/xmpp/session/*.tcl`: the XMPP session (stream, SASL, bind, FAST, SM,
  CSI, liveness, console); its README is the contract with connection.tcl.
- `tacky/xmpp/base/`: JIDs (RFC 7622), the stanza node (`j`), `xsearch` and
  the XEP-0004 data form dict (`::tacky::forms::*`) -- pure protocol
  helpers with no client, shared by backend and by `tacky/xmpp/services/component`.
  `tacky/xmpp/base/sce.tcl` is the package `tacky::xmpp::sce` beside them (it
  needs `tacky::core`'s XML and `tacky::crypto`'s randomness): XEP-0420's
  envelope as OMEMO 2 uses it, `wrap`/`serialize`/`parse`/`unwrap`, its
  vectors from Python and QXmpp in `tests/client/fixtures/sce/`.
  `tacky/xmpp/files/share.tcl` (since 1.5.0) reads and writes the files a message
  shares; message.tcl's readers and message/shares.tcl stand on it.
  `tacky/xmpp/base/nicktables.tcl` is generated (`tools/nicktables.py`, from RFC 3454) and
  read only when `jid nick-safe` needs it.
  `tacky/xmpp/services/component/`: the XEP-0114 component host (`tacky::xmpp::component`),
  a handle over one `tacky::xmpp::session` with no client loaded; its README is
  the contract between its files.
- `protocols.mk`: the end-to-end encryption protocols' build knobs
  (`WITH_*`), read by deps.mk and `platforms/*.mk`; `tacky/core/build.tcl`
  (`tacky::core::build`) is what a build carries, at run time.
- `tacky/core/`: core's Tcl beside the `tacky::core` extension: the wire
  (`wire.tcl`, `tacky::core::wire`, with the generated `methods.tcl`), the
  store (`storage.tcl`, `tacky::core::storage`, `tacky_store`), the
  keyring's typed layer (`keyring.tcl`, `tacky::core::keyring`), the link to
  a child process in JSON lines (`child.tcl`, `tacky::core::child`, for
  server-side programs). Sockets, TLS and WebSocket are the binding's own
  (`tacky::core::net::socket`, `tls`, `ws`).
- `tacky/http/`: the HTTP/1.1 library, package `tacky::http`
  (`::tacky::http::*`), over `tacky::core::net::socket` with TLS plugged
  in (`-tls`, default `tacky::core::net::tls::import`); concurrent
  transfers, nothing of it blocks the event loop. See
  `tacky/http/README.md`.
- `tacky-core/src`: the stream core (`stream/`: resolve, connect,
  TLS, the XML reader), the net subsystem (`net/`: a host's own TCP
  connect by the same resolve and RFC 8305 dial, and the sans-io TLS
  client), the element view, the C ABI (`ffi/`, headers
  `include/tacky_core.h` and `tacky_ffi.h`). `tacky-keyring`: the vault.
  `tacky-crypto`: the primitives (digests, HMAC, HKDF, PBKDF2, AES,
  X25519) the tacky::crypto package, SQLCipher, the ratchet, OTR and MTProto
  run on; primitives only since 1.3. `tacky-otr`: OTR version 3's keys, DSA
  and SMP the OTR secret chats run on. `tacky-mtproto`: MTProto 2.0's
  end-to-end encryption, Telegram's secret chats. Both were tacky-crypto's
  modules (`src/otr/`, `src/mtproto.rs`) until 1.3.
  `tacky-omemo`: OMEMO 0.3's and OMEMO 2's X3DH, Double Ratchet and XEdDSA,
  with a C ABI; everything else of OMEMO is `tacky/xmpp/encryption/omemo/omemo.tcl`.
  `tacky-olm`: Olm, Megolm, the SAS and Ed25519 keypairs of Matrix's
  end-to-end encryption, a C ABI over vodozemac (Apache-2.0, `NOTICE`).
  `tacky-openpgp`: OpenPGP over rPGP for XEP-0373/0374 and Delta Chat's mail,
  with a bound on what a hostile key or message costs.
  `tacky-livekit`: the LiveKit client without I/O, LiveKit's signalling
  (protocol 17) as a state machine, its frame encryption with the key ring,
  and the outbound key policy, a C ABI over tacky-crypto; the per-frame
  entry point has tacky-media's frame transform signature. Split out of
  tacky-matrixrtc in 1.3.0 (the user, 2026-11-22): MatrixRTC's Matrix side is
  Tcl (matrixrtc.tcl), and a MUX voice channel (muxvoice.tcl) uses the
  client with no Matrix at all.
- `ext/*`: nine stubs-linked Tcl extensions over one shared header layer
  (`common.h`), built by `deps.mk` into `_build/ext/<name>/` (`make <name>`,
  or `make floor` for all of them); nothing under `_build/` is checked in
  and nothing prebuilt is dropped there -- what does not build from source
  is not reproducible:

  | source | package | built by | over |
  |---|---|---|---|
  | -- | `sqlite3` | `make sqlite3` (`_build/ext/sqlite3/`) | SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`'s `SQLCIPHER_VER`), with Tacky's own provider over `tacky-crypto` (`tacky-crypto/sqlcipher/sqlcipher_tacky.c`) |
  | `core/` | `tacky::core` | `make core` | `tacky-core`, one shared object: the stream (`core.c`), the XML fragments (`xml.c`), JSON (`json.c`), the keyring and the profile lock (`keyring.c`), a TCP connect handed over as a Tcl socket (`net.c`, not in the browser build) and the TLS channel (`tls.c`), with `view.c` converting the element view and the reports for the rest |
  | `crypto/` | `tacky::crypto` | `make crypto` | `tacky-crypto`, its static library linked in |
  | `media/` | `tacky::media::rtc` (and `::view`) | `make media` (`datachannel` or `webrtc`, whichever `MEDIA_BACKEND` names) | `tacky-media`'s C ABI: on `datachannel`, linked against libtackymedia; on `webrtc`, opened by path at `dist/libtackymedia_webrtc.so` (built with `-DTACKYMEDIA_NO_LINKED`; the Android and Windows archives carry it so too, Windows opening the DLL through `media.c`'s LoadLibraryW shim and polling from a timer, since 2026-10-24); `media.c` is the binding, `view.c` the Tk viewer of a frame stream |
  | `omemo/` | `tacky::omemo` | `make omemo` | the OMEMO ratchet of `tacky-omemo`, one command per ABI function |
  | `olm/` | `tacky::olm` | `make olm` | Olm and Megolm of `tacky-olm`, one command per ABI function (in the browser build since 1.3.0) |
  | `otr/` | `tacky::otr` | `make otr` | OTR version 3's objects of `tacky-otr` (`tacky::crypto::otr::*` until 1.3) |
  | `mtproto/` | `tacky::mtproto` | `make mtproto` | MTProto 2.0's calls of `tacky-mtproto` (`tacky::crypto::mtproto::*` until 1.3) |
  | `openpgp/` | `tacky::openpgp` | `make openpgp` | OpenPGP of `tacky-openpgp`, one ensemble (since 1.5.0) |
  | `livekit/` | `tacky::livekit` (and `tacky::matrixrtc`) | `make livekit` | `tacky-livekit`: `session`, `cryptor` and `policy` ensembles; events and actions arrive as dicts converted from the crate's records (in the browser build since 1.3.0, with `tacky_wasm_frame_transform` for the page); `Tackymatrixrtc_Init` provides the same ensembles as `tacky::matrixrtc` for the MatrixRTC module, registered only with `WITH_MATRIXRTC=1` (`_build/ext/matrixrtc/pkgIndex.tcl`) |

  `ext/core/tests` also holds the `sqlite3` package's suites (`test_sqlite3.tcl`,
  `test_sqlite3_provider.c`, `fixtures/`; `make test-sqlite3`, against
  `_build/ext/sqlite3/`). `tacky::xmpp::client` requires `sqlite3`,
  `tacky::core`, `tacky::omemo`, `tacky::crypto` and `tacky::otr` at load
  time (`tacky::mtproto` when the mtproto module starts), and the
  Tcl library `tacky::http`; `tacky::media::rtc` loads only when a native
  media backend is built (a build with neither has no `_build/ext/media/`
  at all). The extensions build under `_build/ext/` rather than into
  `tacky/` because Tcl's `auto_path` scans one level of subdirectories and
  `tacky/` is the script tree `tcl.mk` bundles: the shared objects are the
  development form of what `tcl.mk` links statically into `libtacky.a`
  (one static library per extension, registered by `embed/tacky.c` directly
  via `embed/extensions.h`'s `TACKY_EXTENSIONS` list, so `package require`
  finds it already provided with no index at all), and each `tacky/<name>/`
  index registers the static package inside the image, nothing from a
  checkout. A Tcl program outside the image loads the built extensions by
  hand (what `tests/run.tcl` does for `tests/client/` and
  `tests/integration/`):

      lappend auto_path {*}[glob -type d _build/ext/*]
      package require sqlite3; package require tacky::omemo

  The browser build (`platforms/wasm.mk`) compiles `core.c`, `xml.c`,
  `json.c`, `keyring.c`, `ws.c` and `view.c` with `-DTACKY_WITHOUT_TLS` (no
  `tacky::core::net::tls`: the page's WebSocket does the TLS) and leaves
  `net.c` out under `__EMSCRIPTEN__` (no sockets either); `tacky::core::stream`
  is there as everywhere, over the browser's stream core under the same
  ABI. `libtackymedia.so.1` and the `libdatachannel.so` it links live
  beside `tackymedia.so`, whose RUNPATH is `$ORIGIN`, so `_build/ext/media/`
  can move as a unit.
  `embed/`: the host-facing C API (`tacky.h`), the daemon `tackyd.c` that
  hosts it on stdin/stdout, `tackyd_main.c`, which runs a Tcl program (a host's
  own extensions: `tackyd.h`), and `tclimage.tcl`, which zips `tacky/` into the
  archive.
- `schema/tacky.schema.json`: the wire contract. `tools/api/`: its checker and
  generators; the handbook (the signatures from the schema, the prose from
  `docs/`) comes from it, written by `make handbook` to `HANDBOOK.md` and
  committed.
- `docs/protocol/`: the specifications of our own `https://ns.another.im/*` extensions,
  one file each, indexed in `docs/protocol/README.md`; `docs/proposals/`:
  the ones written up for the XSF. Neither is part of the handbook, so
  unlike the rest of `docs/` they link each other.
- `tests/client/`: the Tcl suites (`mock_conn.tcl`, `fakepeer.tcl` and
  `xmlpeer.tcl` are the peers). The Rust tests are in each crate's
  `tests/`.

## Rules

1. **Build and test only in the container** (`docker/run.sh …`), with every
   core (`make -j$(nproc)`, `tests/run.tcl -j $(nproc)`). The gate is
   `docker/in-image.sh all test REQUIRE=1`: a missing prerequisite fails,
   it never skips. From the host, `make gate` (`docker/gate.sh`) runs it in
   both MEDIA_BACKEND lanes at once, webrtc in `_build/` and datachannel in
   `_build-dc/` (mounted over `/src/_build` in its container, seeded from
   `_build/` once), then the integration rigs (`make test-tacky-rigs`);
   logs in `_build/gate/` and `_build/shards/`.
2. **Never start real XMPP servers or other containers** unless asked. Use
   the in-process peers.
3. **The wire contract.** A method not in the schema does not exist. Add it
   to `schema/tacky.schema.json` with a doc string, run `make gen-api`, and
   commit the regenerated files.
   `make check-api` must pass. Every method is `snake_case` (the older camelCase
   ones were renamed before the API froze, and check-api refuses a new one),
   events `<PascalCase>`, types `PascalCase`. Generated files (`tacky/core/methods.tcl`,
   `tacky_ffi.h`, the handbook `HANDBOOK.md`) are never edited by hand.
   The handbook's Tcl reference is generated from the `tacky::*` package
   file headers (`tools/api/tclref.py`), and check-api fails when a public
   command is missing from its header or a header names one that does not
   exist.
4. **Every fix gets a test that fails without it.** Tests are named as
   sentences, in the style of the suite beside them.
5. **Commits.** Small, one per change. The message is one descriptive
   paragraph saying what changed and why. No `Co-Authored-By`.
6. **Security.** Never trust a peer's `from`, `<delay>` stamp, hash or id
   unchecked. Never log secrets (use `redact`). Never accept a certificate
   except through the pin or the 7-day exception. Never run peer data
   through `eval`, `subst` or a command prefix.
7. **XMPP only.** No Telegram, Matrix or mail code comes back.
8. **Our own extensions.** Every protocol extension of libtacky's own lives
   under `https://ns.another.im/<name>/<version>` (never `urn:libtacky:`). A new
   `https://ns.another.im/` namespace, or a new version of one, ships with its
   specification in `docs/protocol/` and its row in
   `docs/protocol/README.md` in the same commit; a change to what one sends
   or accepts updates its spec in that commit too.

## Adding a XEP, in short

1. Write a module in the folder of its subject, `tacky/xmpp/<folder>/<name>.tcl`
   (a `tacky::type` like its neighbours), give it a line in
   `tacky/xmpp/modules.tcl` and in the folder's README.md, and add its disco
   feature (`caps addFeature`, `tacky/xmpp/discovery/caps.tcl`).
2. Handle stanzas through the client bus (`OnMessage` / IQ handlers). Check
   who sent each one.
3. Expose methods and events in the schema, run `make gen-api`, and give
   tacky::core::wire the reply types.
4. Test with `mock_conn` in `tests/client/test_<name>.tcl`: the happy path, a
   spoofed sender, and errors.
5. Run `make test` and `make check-api` in the container.

XEP-0333 chat markers are a complete worked example: inbound parsing,
storage, the `message mark_displayed` method and the `<OwnRead>` event are
in `tacky/xmpp/messages/message.tcl` and its part
`message/markers.tcl`, and their tests are in
`tests/client/test_message*.tcl`.

## Decisions and direction

**The types are TclOO, through tacky::core::type (2026-11-20).** Every
`snit::type` became `tacky::type` (tacky/core/type.tcl): the same body,
built into a plain TclOO class. Snit is still bundled but not loaded:
type.tcl has Tcl's `unknown` load it on the first `snit::type` (or macro,
method, ...), so a module written on a branch from before this, which says
`snit::type` without requiring snit, still works; new code uses
`tacky::type` or plain TclOO, and once those branches are in, the entries
and snit's bundling (Makefile's TCLLIB_INCLUDE, platforms/wasm.mk's
TCLLIB_MODULES) go. Snit's first-call method lookups, per-method prologs
(prolog.tcl trimmed them; it is gone) and type compilation were a large
share of the suites' time, and of the backend's own: on the move the Tcl
suites ran in about two thirds of their time. A method call costs about
half what it did under snit, creating an instance about a third and
destroying one about a seventh, and snit is no longer loaded at start.
Under snit a
method ran in the type's namespace with $self, $type, $selfns and $win as
its arguments; here it runs in the instance's namespace and those are
locals set at its start, `mymethod` is TclOO's (`${selfns}::my M ...`), and
an unknown method says "unknown method", not "unknown subcommand". A suite
reaches a method through tacky::testhelpers::mock (tests/client/mock_method.tcl:
mock_rename, mock_proc, mock_trace, mock_wrap), not through the
::TYPE::Snit_methodNAME procs that no longer exist.

**The shape (2026-10-05 to 10-07).** The Rust crates and C libraries sit at
the repository's root, one directory per part (`tacky-core`, `tacky-crypto`,
`tacky-keyring`, `tacky-media`, `tacky-omemo`, `tacky-olm`, `tacky-otr`,
`tacky-mtproto`), each its own standalone
crate with its own `Cargo.toml` and `Cargo.lock` and no workspace tying them
together, building into one shared target tree; none of them knows Tcl, not
even in comments (`make check-native-neutral` enforces it, today's
reorganisation included: a `tacky-*/` directory may not include `tcl.h` or
`tk.h`, name a `Tcl_` or `Tk_` identifier, or point into `ext/` or `tacky/`).
Each native part has one binding directory under `ext/` with its C glue and
Tcl side by side (the keyring's binding is part of core's since 2026-10-07); `tacky/` is the Tcl packages; `embed/` is the C a host
links. The long-term rule: C is only glue between Tcl and Rust. The
superproject that once held clients and libraries is gone; separable parts
become their own repositories. Build outputs land only under `_build/` and
`dist/`. Candidates to split out once their ABIs settle: `tacky-crypto` and
`tacky-omemo`.

**Primitives and protocols (2026-11-11, 1.3).** The user: "split otr and
mtproto out in 1.3". tacky-crypto holds primitives only, thin faces over
RustCrypto; every whole protocol is a crate of its own over it, as
tacky-omemo and tacky-olm are: OTR's `src/otr/` became `tacky-otr` and
`src/mtproto.rs` `tacky-mtproto`, the same code and vectors, each with its
header (`tacky_otr.h`, `tacky_mtproto.h`: the function names unchanged, the
status codes `TACKY_OTR_E_*` and `TACKY_MTPROTO_E_*` with the old values),
its binding (`ext/otr`, `ext/mtproto`: the packages `tacky::otr` and
`tacky::mtproto`, the commands `tacky::crypto::otr::*` and
`tacky::crypto::mtproto::*` renamed to `tacky::otr::*` and
`tacky::mtproto::*`, errorcodes `{TACKY tacky::otr ...}` and
`{TACKY tacky::mtproto ...}`), its fuzz target (`otr`, `mtproto`) and its
archive in every link set. New crypto still goes on tacky-crypto when it is
a primitive; a protocol gets a crate.

**Optional protocols (2026-11-11, 1.3).** The user: "make all the e2ee
protocols optional, incl. matrixrtc, mtproto, otr and olm -- during
configuration/building, and it should report enabled protocols". Each is a
knob in `protocols.mk` (included by deps.mk and every `platforms/*.mk`).
OMEMO is `?= 1`, the others `?= 0` since 1.5.0 (the user,
2026-12-25; all were 1 before): a tree built without words prunes the
others' bindings from `_build/ext/`, so for their suites build with
`WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1 WITH_LIVEKIT=1 WITH_OPENPGP=1`, as the gate's two
full lanes do (its third is the default set). The knobs: `WITH_OMEMO`, `WITH_OLM`, `WITH_OTR`, `WITH_MTPROTO`, `WITH_LIVEKIT`
(since 1.3.0, the user 2026-11-22: the LiveKit client split out of
tacky-matrixrtc, so a build without MatrixRTC keeps MUX voice channels),
and `WITH_MATRIXRTC`, which follows `WITH_OLM` and `WITH_LIVEKIT` unless
named (its call keys go over Olm's to-device messages, its calls run on the
LiveKit client; `WITH_MATRIXRTC=1` with `WITH_OLM=0` or `WITH_LIVEKIT=0` is
a make error). The LiveKit client counts as built when `tacky-livekit/` and
`ext/livekit/livekit.c` are in the tree (`LIVEKIT_IN_TREE`, so a checkout
without them still configures), its rules hang on `PROTO_LIVEKIT` and its
Init on `TACKY_WITH_LIVEKIT`; MatrixRTC has no crate or binding of its own:
`PROTO_MATRIXRTC` writes `_build/ext/matrixrtc/pkgIndex.tcl` (requiring
`tacky::livekit` and calling its internal `Matrixrtc`) and `TACKY_WITH_MATRIXRTC`
calls `Tackymatrixrtc_Init` (embed/extensions.h); the browser build
(platforms/wasm.mk) carries the same set, Olm and MatrixRTC included since
1.3.0, and says it in `include/tacky_build.h` and `VERSION`. A protocol at 0 has no crate, binding, archive member,
Init (`-DTACKY_WITHOUT_<P>` in EMBED_CFLAGS), fuzz target or suite in the
build, and `prune-off-exts` removes its `_build/ext/` directory. tacky-crypto
and SQLCipher are never optional. What the build carries is said four ways:
`make config` (and the same block at the start of `make all`), `library
version` on the wire (`protocols`, `known`), `tacky_protocols()` in
embed/tacky.h (`TACKY_PROTOCOL_*` bits) and `tacky::core::build`
(`protocols`, `has`), which reads the shim's `::tacky::core::build::compiled`
in libtacky.a and asks whether the binding loads anywhere else. At run time
a protocol left out is as in a client without it: every method of its wire
module (omemo, otr, mtproto, matrix for olm) answers errorcode `{TACKY
NOT_BUILT <protocol>}` (installation.tcl `_routeToClient`, before any account; a
tokenless notify is dropped by the wire), the omemo, otr and matrix modules
stay but are inert (nothing advertised, published or subscribed, the
settings ignored; an OMEMO or OTR message is the foreign-encryption
notice), the mtproto and matrixrtc modules are not installed (as mtproto in
the browser worker: no `https://ns.another.im/matrix-rtc/0` in caps, and groupcall's
`start` and `join` on a Matrix chat answer `{TACKY NOT_BUILT matrixrtc}`,
groupcall.tcl `Way`, instead of making a Muji call there;
`test_matrixrtc_off.tcl`). The rig's `device-nortc` profile
(design §7) is the server lane's.
The schema is the same in every build. Soft dependency: the sealed PEP
lists (pte_seal: the chat list, tags, drafts, Matrix's secrets) are signed
by the OMEMO identity, so without OMEMO they are not synced. A suite that
needs a protocol says `# protocols: <p>` in its header and `tests/run.tcl`
does not run it where the binding is missing; a test says `-constraints
<p>Built` (or `<p>Off`, helpers.tcl). `test_build_protocols.tcl` and
embed_host's `protocols` case hold the reported set to the one make built
(`TACKY_EXPECT_PROTOCOLS`).

**The crate mirrors (2026-10-07).** The crates (seven with tacky-otr and
tacky-mtproto since 1.3) are published as
standalone repositories, ssh://git@dev.another.im:3022/another-im/<crate>.git,
by `tools/subtree.sh` (`make subtree-push`, on the host, from a clean tree):
`git subtree split --prefix=<crate> -b split/<crate>`, pushed as the
mirror's `main` with a lease on that ref alone (the value `git ls-remote`
read just before), never on a libtacky branch. They are published mirrors,
not places to commit: a change goes into libtacky and the next push carries
it; a commit made in a mirror is overwritten. `make subtree-dry-run` splits
and prints without pushing. tacky-media carries its libdatachannel
submodule as a gitlink, and `tacky-media/.gitmodules` (the same URL, its
path relative to tacky-media) becomes the mirror's own; libtacky reads only
its root `.gitmodules`, so that nested file changes nothing here.

**libtacky does not know its hosts (2026-10-07).** No code, check or
generator here names a client application. The schema has no per-method
`hosts` list. `tools/api/api.py gen --ts FILE --swift FILE --rust FILE` writes typed
bindings for any host that asks; hosts run it from their own checkout of
libtacky. The generated TypeScript imports `Args` and `JsonValue` from
`../frames.js` and the Swift relies on a host-side `JSONValue` and
`TackyBackend`; the Rust is a module body needing only serde and
serde_json (the host sends the frames its `TackyMethod` structs describe):
that is the bindings' contract with a host, not knowledge of one. `tests/client/test_wire_surface.tcl` drives every request and notify
of the schema, with no client involved.

**The stream core rework (done 2026-10-07, branch `feat/stream-core`).**
The user's ruling: putting the XMPP session in Rust was a mistake. Rust
keeps only what Tcl cannot do well, in tacky-core's `stream/`: resolving
(SRV, host-meta), connecting (TCP, STARTTLS, direct TLS, WebSocket, and the
page's WebSocket in the browser build), TLS (rustls, pins, exporter bytes
for channel binding and FAST), the bounded XML reader and writer, a
monotonic clock (`tacky::core::stream now`), the keyring, the sans-io TLS object
for HTTP. Everything from stream features on is Tcl under
`tacky/xmpp/session/` (its README is the contract between its files): SASL
and SASL2, SCRAM, FAST, OAuth, bind and Bind 2, stream management, CSI,
liveness, reconnection, the console. The seam `tacky::xmpp::session` kept its
commands and event dicts field for field, so `connection.tcl`'s conn and
bareconn did not change. No JSON crosses the Tcl boundary: the binding
builds node dicts from the ABI's C element view (`ext/core/view.c`).
tacky-xmpp, the `Backend` trait, the JSON tree commands and
`ext/common/atcl_json.h` are deleted; the gate was the integration suite at
develop's counts (Prosody 134/0/10, ejabberd 130/0/14), twice. Still to
come: the keyring's JSON boundary (`tacky::core::keyring::native::call METHOD JSON`)
becomes a typed C ABI on its own branch (done 2026-10-08: `tacky_keyring_*`,
one call per method, and one native command per call). tcllib's json has left the
archive: JSON is read by tacky-core's serde_json through a C view
(`tacky_json_*`, the same shape as the element view) and written by quoting
in C, the commands `tacky::core::json::parse|string|object|array`
(`ext/core/json.c`).

**The component host (2026-10-07).** `tacky/xmpp/services/component` (`tacky::xmpp::component`)
is Tcl over the same `tacky::xmpp::session` a client signs in with (`-mode
component`): the dial, the SHA-1 handshake, the namespace swap, reconnects
and backoff are the session's; the package adds the handle, the default
`from`, the iq router, the addressing rule and the XEP-0030 and XEP-0050
responders. Nothing of it is in the wire schema -- a component is a Tcl
package for server-side programs, not a tackyd method, so `schema/tacky.schema.json`
and `make check-api` know nothing of it, and its README is the whole
contract. No snit: a handle is a dict in one array, as the session's own
is, and a component host loads no client to need backend's object system.
Both rigs (Prosody 13.0, ejabberd 26.09) answer an XEP-0199 ping from a
component to its server domain, so the session's liveness probes a
component stream under `-ping-interval` exactly like a client one's,
through `-ping-to` (the component's `-server`, by default its domain minus
its leftmost label); a component with no `-ping-to` is not probed.

**The LiveKit crate (2026-11-11 as tacky-matrixrtc; tacky-livekit since
2026-11-22).** `tacky-livekit` holds what of a call on a LiveKit SFU is
binary, hot or rule-heavy (design: matrixrtc-design-1.3, section 4.1): `livekit::proto` (a hand-written subset of livekit_rtc.proto,
unknown fields skipped), `livekit::Session` (bytes in, frames and events
out, the publisher offer held until every `add_track` is published; one our
`ParticipantPermission` does not allow is parked and sent when it does, and
a track the SFU took down is announced again by livekit.tcl OurTrackGone and
sent on a new m-line, libwebrtc keeping a line's SSRCs for good, since 1.5.0),
`e2ee` (the frame format of livekit-client's e2ee worker, held byte for
byte to vectors that worker made, `tests/vectors/gen-livekit-e2ee.mjs`) and
`keys` (matrix-js-sdk's RTCEncryptionManager rules over a fake clock).
Membership JSON, Olm, tokens and timers stay Tcl's. Events and actions
cross the C ABI as self-describing records (`src/record.rs`), so the
binding converts them without knowing each one. The frame transform takes
the cryptor's mutex per frame; its context is an `Arc`, released by
`tacky_livekit_transform_ctx_release`. Two differences from LiveKit's
JavaScript, both supersets: the ratchet window really ratchets up to N steps
(the worker's re-derives one step each attempt), and the policy rotates for
the next joiner after the last member left. Codec numbers are the frame
hook's: Opus 1, VP8 2, VP9 3, H.264 4, AV1 5 (refused), H.265 6.

**Olm and Megolm (2026-10-25).** Matrix's end-to-end encryption, for
chats with Matrix users through a gateway that holds no key, is the crate
`tacky-olm`: a C ABI over vodozemac (matrix-org's, Apache-2.0, audited;
`tacky-olm/NOTICE`), bound by `ext/olm` as `tacky::olm`. A crate of its own,
not part of tacky-omemo (the OMEMO ratchet over tacky-crypto alone, a
publication candidate) nor of tacky-crypto (stateless primitives): one
native part, one binding. vodozemac is pinned at 0.11.2, the fix of
RUSTSEC-2026-0451 (the Olm root ratchet's keys left in freed heap); it was
0.10.0 until the 1.91 toolchain floor allowed 0.11. Up to 0.11.1 its
`Ed25519PublicKey::from_base64` panicked on 44 characters of unpadded base64,
so `tacky_olm_verify` decodes keys itself (the fuzz target `olm` found
it). Pickles are vodozemac's JSON with no pickle key: secrets at rest are
the store's encryption, as OMEMO's. The ABI is frozen with the Matrix
design (its section 3.1, plus the cross-signing `keypair` commands); the
browser build has `tacky::olm` since 1.3.0 (vodozemac's randomness there is
getrandom over Emscripten's getentropy, the page's crypto.getRandomValues). Everything above the ratchets (JSON,
devices, key sharing, trust) is Tcl.

**OMEMO (2026-10-07).** The ratchet is Rust, `tacky-omemo`: X3DH,
the Double Ratchet, XEdDSA, OMEMO 0.3's framing and payload cipher, over
tacky-crypto, with a C ABI bound by `ext/omemo`. Everything else (device
lists, bundles, trust, stanzas) is `tacky/xmpp/encryption/omemo/omemo.tcl`.
libomemo-c and the old C OMEMO glue over it (native/tacky-omemo, a
different, deleted crate that once held this name) are deleted; upgrading
from them means a new OMEMO identity. picomemo is not a dependency: it is
the vendored test oracle under `tacky-omemo/tests/picomemo`, built only by
`cargo test --features oracle` (ask before removing it). Both profiles
are spoken (2026-10-10, `omemo.tcl`'s `PROFILES {v2 legacy}`) under one
identity key: the binding's commands take `-profile v2`, a device's row pins the key's 0.3 (X25519) encoding whichever
profile brought it (`pinOf`, `identity_convert`), sessions are kept per
profile (`session/<p>/...`), and `Plan` gives each device one key under
the best profile it is listed under that the chat's `mode` allows, the
double envelope for mixed devices, with the downgrade rule (`Downgraded`).
A :2 bundle verifies as XEP-0384 0.9 has it (Ed25519 under the published
key, over the 32-byte signed pre-key) or as libomemo-c signs (V2::verify's
fallback); one in OMEMO 0.3's form (a 33-byte 0x05 identity key and
libsignal's signature over the 33-byte key), which this library's builds
before 2026-09-30 published under :2 over a 0.3 ratchet, is refused by
name (2026-10-12, SetBundle), not taken as speaking OMEMO 2.
The version indicator (2026-10-10): a row's `omemo_profiles` column is
the profile that decrypted it (SynthesisePlain's `omemo_profile`, set only
when the message opened) or the profiles of the `<encrypted/>` elements
its stanza went out in (envelopes.tcl `StanzaProfiles`, at the send, a
correction, and every RetrySend, which says so in `<Status>`); `''` is
unknown, and old stores gain it in place after the version steps,
whether at v3 or v4 (storage.tcl `OMEMO_COLUMNS`).
`chat_state`'s `profiles` and `legacy_jids` (`ChatProfiles`,
`DeviceProfile`, read-only twins of Plan's choice, peers only) are
re-emitted through `RefreshChatState` against `ChatShown`, the state the
host was last told, from EmitTrustList, EmitRoomStatus and set_mode.
A row's `notice` column (2026-10-12, added in place like
`omemo_profiles`, NOTICE_COLUMNS) is a notice tacky writes into a chat,
content type `omemo_session` so far: a recipient's device wrote its first
message to us in a new OMEMO 0.3 session, under mode auto
(omemo.tcl `LegacyStarted`, bus `omemo:<LegacySession>`,
callrows.tcl `omemoSession`). Since 2026-10-23 (the user: "should be only one
that we received message from, and only single message in session"): a
0.3 session Plan starts from a bundle, or a device's key exchange starts
(any DoDecrypt), goes into `LegacyPending` ({jid device} -> 1); the
device's first message with a payload on a message path (DispatchDecrypt,
decryptForwarded, RoomDecrypt pass DoDecrypt a `noticeChat`; key
transports, call seals, JET keys and PTE items pass none) takes it out and
tells the chat, once per {chat jid} per connection (`LegacyTold`); a room
PM is told in room/nick (NoticeChatOf). `LegacyTold` is emptied in
OnDisconnect; `LegacyPending` is kept across reconnects (a reply may come
on the next connection), in memory only, and loses an entry when its device
is told or forgotten (ForgetDevice); `direction` stays on the wire, always
`in`. Never
unread, notified, a preview, a chat's recency or backed up. Suites that read
a chat's rows skip it (test_omemo_client.tcl `said`, test_omemo_muc.tcl
`::t::rows`, the integration listeners).
OMEMO 2's payload is a XEP-0420 envelope, `tacky::xmpp::sce` (Contract B).
A call's sealed DTLS fingerprint (`encryptFor`, for the one device in the
call, whose key alone it waits for: #206) and XEP-0396 key transports
(`keyTransport`) stay 0.3, which carries an `<iv/>`. A peer's call may seal
the whole XEP-0320 `<fingerprint/>` as an OMEMO 2 envelope's one element: hash
and setup are then the sealed ones, anything else in the envelope ends the
call (jingleseal.tcl `jingle_sealed_fingerprint`, since 1.5.0). JET-OMEMO 2
(`https://ns.another.im/jingle/jet-omemo/2`, docs/proposals/jet-omemo-2.md) carries
the file's key and IV as a `<secret sid name cipher/>` in a full OMEMO 2
message's envelope (`encrypt_content` / `decrypt_content`, never the empty
message), bound to the Jingle session, content and cipher; jinglefile
seals a data channel's DTLS fingerprint (`https://ns.another.im/jingle/dtls-omemo/0`)
under OMEMO 2 the same way (its envelope's `<body/>`) to a device that
advertises JET-OMEMO 2 in a chat that writes OMEMO 2, else with `encrypt`. The unit suites run
OMEMO 2 over `tests/client/omemo_v2_standin.tcl` when the loaded binding
or SCE package lacks those forms (a test-only stand-in over the 0.3
ratchet; it installs nothing once the real ones are there). The reserved `autotrust` module
(XEP-0450) was folded into `omemo auto_trust`, `omemo set_auto_trust` and
`omemo <TrustSynced>`. Trust messages (XEP-0434/0450) stay OMEMO 2's alone
(2026-11-17, r13): their keys are OMEMO 2 Ed25519 identities and a 0.3
message has no SCE envelope to carry one, and the XEP defines no 0.3
profile, so a device known under 0.3 alone neither sends nor receives
them, by design. Since 1.3.0 the catch-up reads the archive's trust
messages as live ones (decryptForwarded), each stanza once by its
SignalKeys (AtmOnce, row `seen` of omemo_atm), and `urn:xmpp:tm:1` and
`urn:xmpp:atm:1` are advertised while auto trust is on (AtmAdvertise).
Since 1.4.0-rc2 (owner, 2026-12-13: contacts should not have to verify
a new device of ours again, until an OMEMO trust chain exists) auto trust
is on by default: AtmEnabled is the omemo_atm row `enabled` not "0", so a
store with no row (new, or from before, never set) is on and only the
user's explicit off stays off; no store migration. A refused own device
also goes to each contact with an authenticated device (AtmTellContacts,
§4.3.1). OWN_VERIFY and §5.2 (a contact speaks for its own keys alone) are
untouched; the rig suite is integration/test_omemo_atm.tcl.
A choice made for a listed device whose key is not in yet (issue #5,
2026-10-16): `trust -state trusted`, blind or not, is refused
(`{OMEMO TRUST_NO_KEY}`), since the key that lands is one the user never
saw; `untrusted` is kept in the `pending/<jid>/<dev>` row of module `omemo`
(PendingTrust, loaded with the device rows, carried by a backup like them),
reported as OmemoTrust's `pending`, and made the trust of the device row
whichever path first records its key (`NewRowTrust`, from SetBundle and
Unwrap); `Save` drops the pending row in the commit that writes the device
row, and `undecided` takes it back. A failed fetch leaves it pending.

**A room's word is no key (2026-10-27, audit round 2 H1).** A room
message, and a room's private message, is read as the occupant's real JID
the room gives (RoomSender), and only the room vouches for that: Unwrap's
`$relayed` (omemo.tcl invariant 6). Such a message never moves what we
believe about a device: another key than the pin is never taken (no
AutoAcceptKey, blind trust or not) and makes no device compromised (no
KeyChanged); it is `untrusted`, and the key is only recorded as `new_key`
where the row holds none (ClaimedKey, no <FingerprintChanged> or
<TrustChanged>). A key exchange from a device with no row is never pinned
from it and spends no pre-key: `unlisted` when the owner's own list does
not name it, else `no_key` (placeholder "no key for this device yet"; since
1.5.0-rc1 either waits first, a `sealed` row read again when the list or
the key is in: omemo.tcl KeyWait, message.tcl ReadKeyWaits), and
the bundle (or the list) is asked for, for a room message only when the
JID is a member of a room of ours; the device's next key exchange, which it
repeats until answered, is read under the bundle's key. No heal goes out
on a room's word to a device we hold no session with. Keys come from the
JID's own PEP (device list, bundles) and from 1:1 traffic its own server
delivered. Device-list +notify events are taken only from our account, a
roster contact (subscription to/from/both, or a transport's user), a member
of a room of ours or a JID whose list we asked for this connection
(pubsub `handler -allowed`), and a list names at most MAX_LIST_DEVICES
(128) ids (M1).

**Warm-up fetches (2026-11-01).** A device list arriving (ApplyDevicelist,
every contact at every connect) fetches the bundles of listed devices with
no session (WarmBundles), but a peer's device whose key a row pins and that
showed it speaks the profile (`proven`; under :2 with `key_v2`) is skipped
(`Known`): bundles are not kept across connections, and refetching them was
most of a reconnect's traffic. A send still fetches what Plan names in
`missing_bundles`, urgently, so a first send to a known sessionless device
waits one round trip; a changed key, a gone bundle (PeerBundleUnavailable)
or a :2 bundle that fails (ChatProfiles, Downgraded) of such a device is
learnt at that send or its next message rather than at connect. Our own
known devices are checked once a day with one disco#items per profile
(CheckOwnBundles, since 1.5.0; before, each bundle was fetched at every
start): what the answer does not name is fetched, and that fetch alone
says gone (OwnBundleGone).
Since 1.5.0-rc2 the warm-ups wait for the account's catch-up
(ReleaseWarm: its settle, a resume after a drop that settled it, or
WARM_HOLD_MS, 10 s, from its start): on Prosody, which answers one stanza
of a stream at a time and scans a node's list for each item id asked,
the bundles of an account's some 40 devices stood between the archive's
pages. Whoever needs a key asks by itself, held or not: a send (Plan,
urgent), KeyWait, and the sync store, whose answers are judged only once
their signers' keys are in (sync.tcl SignersIn, omemo `OwnKeys`). Our own
:2 bundles still to fetch are then one request for the node's newest
(FetchOwnNode, `max_items`), those it leaves out one by one; the seal's
new-recipient pass waits for all of them (`WarmingOwn`, <SelfReady>). The
OMEMO keys of the devices a contact's Megolm devices are bound to
(matrix.tcl BindingOf) are warm-ups too, asked under one version, the other
only where that has none (`WarmKey`). An item of a sync tier only a verified
device signs is left out by its signer's name, no key asked (sync.tcl Open).
On an aged Prosody rig (50 own devices, 530 archived messages) a sign-in's
catch-up was over after 2.1 to 2.6 s and 100 requests, before it 4.5 to 7.1 s and 226. The
unit harness has WARM_HOLD_MS 0: its server answers no archive query.

**A destroyed room no longer reads as joined (2026-11-10, since 1.2.7,
anotherim-js#95, interop vm/batch-2 item 14).** muc tells a destroy as
`<Destroyed>` alone (RoomDestroyed: CleanupRoom, no `<Left>`), and
bookmarks' fold of the join state (mucStatus) heard only `<Left>`, so after
the room's `<destroy/>` presence, ours or another owner's, `bookmarks get`,
`<RoomState>` and the chat list's row kept `room_state` `joined` until the
next session, and a host that marks a destroyed room only when it is not
joined never marked it. Now bookmarks OnMucDestroyed, after clearing the
bookmark's autojoin, sets the room left and tells `<RoomState>` (`idle`,
`disconnected` if the autojoin could not be cleared), which re-emits the
row as chatlist `<Item>`. The modules that drop a room's state on muc `<Left>` drop it on
`<Destroyed>` too, a destroy being a leave for good (no -involuntary):
author (presence-only occupants), avatar (the room's occupants' rows and
parked hashes), message (join history, room walk, frontier), omemo (the
room and its occupant ids), push (muted rooms recomputed), groupcall
(muc and mucHidden: a call room's end) and captcha (a join's proof of work
stopped); test_muc_destroyed_cleanup.tcl. No `<Left>` is added after
`<Destroyed>`: bookmarks would read an involuntary one as a removal to
rejoin, and a host would hear the end twice. `<Destroyed>` itself is
unchanged: told once,
with -acc, in ejabberd's order too (the room's bare unavailable presence,
our self presence with `<destroy/>`, then the destroy's answer;
test_bookmarks_gone.tcl, rig test_bookmarks_autojoin.tcl).

**Joins and nicks as Prosody and ejabberd answer them (2026-11-10, since
1.2.8; the MUC fuzzer tests/client/muc_fuzz.tcl, the servers' sources read
and checked on the rigs in integration/test_muc_server_joins.tcl).** A
presence without the muc `<x/>` from a non-occupant is no nick change:
Prosody 13 refuses it item-not-found ("You are not currently connected to
this chat"), ejabberd 26.09 takes it for a join, password-less and with the
whole history (groupchat 1.0); neither sends XEP-0045 7.2.20's 333 kick. So
`nick` and `status` write to a room we are in only: a room still joining
takes them once its self-presence is in (Rooms wantNick, owed), one we are
not in is left alone. A join presence carries an id (Rooms joinId), and a
refusal under the join's nick carrying none of the join's ids (Rooms
joinIds: a retry's too) answers some other
presence (a status the fresh stream's replay put ahead of the resent join)
and leaves the join pending. While a join is pending, a self-presence or
our unavailable under another nick, without 210, is an earlier join's or
stay's answer come late (one timed out, one superseded) and neither
completes nor ends it; both servers put the join's id on the self-presence
that answers it and a leave's id (ml<N>) on its echo (the rigs), so where
an id is on it, the id judges, under the same nick too. `join` on a room joined on this stream does nothing
under its nick (answered as done: no resynchronisation, no second
`<Joined>`) and is a nick change under another (answered by the room's
self-presence under it or its refusal); a room still marked joined from a
stream gone is joined for real. A join that ends without `<Joined>` after
the room told an occupant (Rooms told) ends with `<Left> -failed 1` ahead
of its `<Error>`; bookmarks does not rejoin on it. A join unanswered after
JoinTimeoutMs is asked once more (Rooms retried) before it is given up:
ejabberd's temporary room drops a join queued as its last occupant leaves
(about one in ten on the rig). Prosody's "you are joining pre-existing
session" unavailable (role none, no 110) for the nick our nick change goes
into (Rooms nickTo), held by another device of ours, is no departure.
A room we think we are in that answers a presence of ours item-not-found
does not have us (Prosody's "You are not currently connected to this chat"
to a non-occupant; ejabberd's for a room not running): SelfLeft,
involuntary. `join` while a leave of ours is unanswered joins for real.
bookmarks RejoinAfterRemoval reads 307 beside 333 as no kick (XEP-0045,
"Service removes user because of error response"). Two devices of one
account under one nick are let in by both servers unconditionally: what
keeps a second device out is a room's password per device, ejabberd's
max_users counting every session, or Prosody's lock on a room a join made
until its owner configures it (muc_room_locking, on by default, 5 minutes,
item-not-found to anyone else, our own other device under our nick too;
the rig's conference service has it off, lockedconf.example.local on).

**A room that lost us unheard (r14, 2026-11-18).** ejabberd gives a
MUC/Sub subscriber no message or subject event while any resource of its
account is an occupant (mod_muc_room get_users_and_subscribers_aux; the
subscribers node alone goes to every subscriber), and takes a subscriber's
groupchat although it is no occupant, reflecting it to no one of ours. A
device out of the room unheard (a room process that came back from its
database, a lost unavailable) while another device of the account is in
hears nothing at all and its sends still land. So: a MUC/Sub message or
subject from a room we think we are in self-pings it at once (muc
HeardAsSubscriber), and so does a groupchat of ours nothing from the room
followed within ReflectWaitMs, 20 s (NoteOwnGroupchat, from client.tcl
write); one hint ping per room per PingRetryMs. A failed join of an
autojoin room is asked again after JoinRetryMs (30 s doubling to 30 min,
5 and 15 s first where its service is not there, since 1.5.0;
bookmarks RetryJoinLater; a resumed stream keeps the timers) unless the
room decided it: forbidden, registration-required, conflict,
item-not-found, gone, jid-malformed, not-acceptable, not-allowed,
bad-request, feature-not-implemented, or not-authorized with a password
(ejabberd's CAPTCHA limiter answers resource-constraint, a CAPTCHA that
failed or expired not-authorized). A room put out of after MUC/Sub rows
newer than its last occupant traffic (muc HeardAt) walks from the row it
was last heard with (message RoomOutFrom), not after the newest. A MUC/Sub
event from a room of our domain's service missing in our rows is held
while that service is asked for our subscriptions (mucsub OnUnknown), at
most once per five minutes a room, and read if it lists the room.
integration/test_muc_ghost.tcl drives all of it on two devices of one
account (a privacy list keeps the room's presences from a device while it
leaves raw); run it on the production beams (XMPP_IMAGE with the patched
mod_muc_room and ejabberd_captcha, XMPP_NO_CAPTCHA_CMD=1) and, for the
limiter case, with XMPP_CAPTCHA_LIMIT=1 and captcha_cmd.

**What is written to a room we are out of (2026-12-24, since 1.5.0).**
A room's service comes back later than its server after a restart; its
rooms refuse the autojoin and bookmarks asks again. A line written in
between used to go (a MUX channel's, a bookmark's without a nick) and be
refused, the refusal dropped because `joined` was 0; or it failed with the
join; a Megolm line failed on its member list. Now, for a room we mean to
be in (muc Meant: its bookmark's autojoin, unless ended, below), message.tcl "Rooms we are out
of" keeps the row pending (AwaitRoom) and FlushRoomRetry sends it after the
room's catch-up, oldest first, over a restart too. The rules it rests on:
silence is never sent again on; an error with our id proves that this copy
was not taken, no more (RoomCopies counts the copies out, a resume adds
one); whether another got in is the room's to say, by its reflection
(RoomHas), its archive, or, without one, a join history that reaches back
past the row (RoomProven), and where nothing says, the row fails `delivery`.
The server's ack of a refused copy settles nothing (RefusedUnacked).
bookmarks:<JoinOver> (the bus's alone) is the last word on a room and fails
what waited, as leaving it does and RoomWaitMs (30 min), counted from the
first connect that found the room out, over streams and restarts
(RoomSince); at a connect the room's answer to the join comes first, and
before rows fail at the bound the room is asked once more out of turn, unless
it refused us within the last minute (RoomAsks), as bookmarks' own joins are
up to half an hour apart by then. Not held: a room
that takes a line from outside (muc TakesFromOutside): MUC/Sub, and a MUX
room whose member we are, whose service sends the sender nothing back, so
the server's ack and the archive are all there is. A refusal for what the
line is, not where it came from (muc RefusedAsItIs: an encrypted MUX
channel's to a clear body), is no reason to wait. It is known by its words:
ejabberd's "Only occupants are allowed" and mucservice's "You are not in this
room" are not-acceptable of type modify as it is. In a room we take ourselves
to be in, a line refused not-acceptable is held and the room asked with a
self-ping at once (RefusedInRoom): out, it waits for the join and goes once;
in, it fails with the room's words (RefusedStands). A line is held so three
times at most (HoldLine): refused after that it fails, whatever the words,
and a room that took us is not joined again within a minute of it (JoinedAt),
so a room that takes the join and not the line can not make us join and send
at its speed (842c44ace did). A kick, a ban, a refusal for good, a leave, the
bookmark or its autojoin gone end the wish to be there: bookmarks CancelRoom
stops every timer of the room, and Unwanted keeps everything that joins by
itself off it until somebody joins it again. The server's word that
the service is not there (remote-server-not-found, -timeout) puts us out by
itself. A line written or refused so
asks for the join at once (bookmarks JoinSoon, JoinAgainMs after the last
failure at the soonest); a service that is not there is tried after 5 and
15 s before JoinRetryMs, each wait spread by chance (JoinSpread). Waits for
what only the join brings count from the join (muc OutForNow: omemo
ChannelWait, matrix NativeWait). Corrections, retractions and reactions wait
as below ("Changes that wait"); a chat state is
not sent, a read marker waited already (RoomHeld). Unit: test_room_out.tcl,
whose service counts what it took; rig: integration/test_mucservice.tcl.

**Changes that wait (since 1.5.0-rc2).** A correction, a retraction or a
reaction has no row to be pending, so each is kept by message.tcl until the
server has it: corrections and retractions in `Ops` (module_state
`message_ops`; rc1's `message_room_ops` is read once), reactions in
`reactions_held`. Kept is what the user did, built and sealed
when it leaves. `Wired` (changes.tcl, memory) says which the session has; the rest wait.
Over: SM's ack or, without SM, the write (`done`); its id seen in the
archive or a room (`seen`); refused or never to be encrypted, undone
(`refused`); the message deleted or taken back here (`cancel`), or edited
since by another device (TryEdit). FlushHeld sends lines and changes by time
(LineBefore, changes `pump`), after the chat's archive is read (Quiet) for what
was made before this stream. A later correction or set replaces one that has
not left (`Recall`: `conn withdraw` while there is no stream), and a chat put
under encryption meanwhile takes the clear ones back so (`recallClear`). A line
never built (NeverBuilt) takes its correction in and is not sent once taken
back. Matrix, Delta Chat, OTR and mtproto chats go by their modules, OpenPGP
by this. Unit: test_offline_changes.tcl, test_room_out.tcl.

**The newest page is asked once (since 1.5-rc7).** The catch-up's peek and
the walk that comes up to it cover the same results. The walk's second copy
is needed (sealed rows open in the archive's order, a correction finds its
line, the sweep proves the holes false), but not from the server: accountwalk
and roomwalks keep the peek's results (`PeekKept`, archivepage.tcl KeptOf), and
where a page of the walk ends on one of them NextPage files those after it from
memory, down the same road as an answer. The page before the peek is asked no
longer than the peek's `<count/>` says is left (UpToPeek). The archive always
has the last word: the walk asks once more after the peek's last id, for what
came since. An archive whose ids are not one order (`mam ordered`: coarse
stamps, ids not vouched for, pages by time) is walked to the end as before.
Unit: test_catchup_meets_peek.tcl.

**A room's history torn after an absence (the report of 2026-12-09, since
1.3.8).** discuss@conference.another.im on a PC back after eight hours:
the phone's own messages and what was said around them missing, others
there. Two causes, both in message.tcl. One: our own archive holds a
followed room's MUC/Sub events only for the moments no device of the
account was an occupant, the account's walk files them in the room's chat
(CatchupPage, roomCopy) before the room is joined again, and
MucWalkStart, after the chat's newest stored row, then started above
everything said while the phone was in the room; nothing read it, nothing
marked it. PinRoomStart now keeps the room's walk start (RoomFrontier:
after the newest row stored below the copy) before the first such copy is
stored, an archived one or a live one of a room we are not in; the
frontier goes as ever (the walk's complete end, a peek with no gap, our
leave). A store torn before this is not mended by it: nothing in it says
where. Two: a stream that drops and resumes keeps the rooms joined, so no
<Joined> asked a room again, and the peek or walk the drop cut
(DropRoomWalks, settleStale) was not asked again on that session, hours
or days under a server that keeps sessions that long; a link that froze
every 20-60 s walked the account at every resume and no room. OnDisconnect
now notes the rooms cut (RoomsCut) and OnResumed asks those we are still
in again (roomwalks.tcl `resumed`), each from its frontier. With it OnMucPeek
asks a room again whose peek was answered after a leave and a rejoin (the
<Joined> had found the bracket open and asked nothing).
integration/test_catchup_gaps.tcl drives both on ejabberd: a second
device of the account in the room during the absence, and a link cut
three times during a room's catch-up (a proxy), each cut resumed.

**Room read markers, back (r14, 2026-11-18, since 1.2.20).** The user:
"bring it back" -- 1.1.14's outgoing room markers (ccce2e05), which
41d935e4 took out before any tag shipped them. What we send a room is
`<markable/>` again (no receipt request: a groupchat has none), and
`message mark_displayed` in a room sends one groupchat `<displayed/>` with
`<store/>` (message RoomDisplayed) beside the XEP-0490 publish: it names
the room's stanza-id of the newest message up to our read point that is
not ours and is markable, looking back past at most 50 newer unmarkable
ones (messagestore inboundServerIds), once per message and never behind
the last (RoomMarked, memory only), and only while `send_chat_markers` is
not "0". It goes at once like a 1:1 marker (f5154e17: a host's read is
never held for a sync). Gateways' rooms get it too, as their contacts get
1:1 markers: a Telegram gateway (Telegram's read history) and a Matrix
gateway (m.read) each take a room's `displayed` as the user's read on their network
and mark their rooms' messages markable, so it is no junk there.
A room's private chat is a 1:1 chat (its marker type chat, to the
occupant); our own marker reflected by the room makes no reader
(RoomMarker `own`). Rig: integration/test_muc_readers.tcl.

**Room read markers, private rooms only (r14, 2026-11-18, since 1.2.22).**
The user's ruling: our room markers go, by default, only to a private
room -- its disco#info lists muc_membersonly and muc_nonanonymous, as
Conversations decides -- so a public room is not told who read what; the
installation setting `room_markers_public` "1" (unset "0") sends them to
every room (message RoomMarkersAllowed). A room at a gateway the account
is registered with (file AtGateway: tackygram, deltagram, the Matrix
gateway) is the user's own group on the other network and counts as
private unless its disco#info this session says muc_public (the Matrix
gateway's rooms anyone may join) or muc_semianonymous; tackygram's rooms
say muc_open, but only the gateway's members are in them, and get them.
A read made while the room's disco#info is not known (other rooms: never
said, live or kept; a gateway's room: not this session) is held
(RoomHeld) and marked when it answers (OnMucRoomInfo -> ReleaseRoomMarker)
at the newest markable message read by then, under RM's rules (once per
message, never back). `send_chat_markers` "0" still sends none anywhere.
Our room messages stay `<markable/>` in every room: it only asks, the
answer is each occupant's client's choice, and the readers we count come
from whoever sends markers, in any room. Rig: integration/test_muc_readers.tcl
(a private room; a public room gets none, then the setting sends it).

**1:1 markers to a gateway's users (#53, 2026-11-23, since 1.3.0-rc1).**
A receipt or a 1:1 `displayed` goes only to a party that sees our
presence (message SeesOurPresence: from/both, a room's occupant, ourselves)
or, now, to a user of a gateway the account is registered with (roster
transportUser) whose domain says it is one (roster IfGateway, the shared
disco answer): message IfMarkerParty, the send held until the domain
answers. tackygram pushes its contacts at none, and reads a Telegram chat
on our `<displayed/>`, so chats read here stayed unread there. The gateway
is the user's own bridge: nothing new learns we are online. A plain
server the account is subscribed to, and any other stranger, get none;
`send_chat_markers` "0" still sends none. Unit: test_message.tcl.

**When a reader read, and a 1:1 chat's reader (r14, 2026-11-18, since
1.2.22).** The user's rulings: the readers list shows WHEN each person
read, and a 1:1 chat answers its peer as its one reader. chat_reader keeps
`read_at` beside `read_ts` (added in place by storage Migrate, no version
step): the time of the marker that last moved the reader forward --
Classify's stamp for a room's or an archived one (the room's history or
the archive's XEP-0203/MAM stamp, else the arrival), TrustedStamp or now
for a live 1:1 one -- clamped to now (messagestore noteReader); a marker
that does not move the read point leaves it, a row kept before answers 0.
A 1:1 peer's `displayed` (HandleMarker live, ApplyMarkerVerdict from the
archive) moves reader `jid:<chat>` to the stamp of our message it names
(messagestore markerTargetTs: ownTargetTs, else the message a correction
of ours under that id corrected; PeerRead), told as `<Readers>` (held for a
sync's end like a room's); its nick and real_jid are filled when told or
listed (PeerReaderRow: the roster's name, else the localpart), not kept.
A chat read before 1.2.22 with no reader kept answers the peer at its
newest `read` row with read_at 0 (newestReadOwnTs). A receipt makes no
reader, and a room's private chat keeps none (its reader is the row's
remote_status), so a PM is not keyed by an occupant's full JID.

**What the MUC fuzzer turned up next (2026-11-11, since 1.2.10).** No
XEP-0410 self-ping between a nick change and the room's answer (Rooms
nickTo, nickSince): the ping waits for the answer (NickSettled) or
PingRetryMs of a live stream (a resume restarts the wait). Our presence
(`status`, a module's extension) waits for that answer too (SendOwn, Rooms
owed): to the old nick the room reads it as a change back, to the new one as
the change asked again. The ids of joins given up on a stream -- superseded,
refused, timed out, or of a stay the room ended (a retry can reach it after
a kick) -- are kept (Abandoned): a room that answers one late has us without
the host knowing, and is left: at once when we no longer track the room;
when a join is pending there, only if that join fails (Rooms stray; leaving
at once would take the new nick out too: Prosody routes an unavailable to
the occupant whatever nick it names). While a join is pending a 110 removal
before the join's own answer ends an earlier stay, not the join -- a room
answers a join with roster and self-presence in one go and refuses with an
error -- unless a leave of ours is out, the room is destroyed (under the
join's nick) or the service shuts down (332); without 303 it drops what that
stay showed (`<Left> -failed 1`). A destruction told to another nick than
the pending join's ends that old stay only; the room answers the join itself.
An unavailable with no status code from the pending join's nick is the
occupant there before us (Prosody's "pre-existing session" again, a join
read as a nick change into our other device's nick), not us. A join
replacing a pending one keeps the occupants that one was shown: if the room
took it, it reads the new join as a nick change, which brings no roster. A
fresh stream drops what pending joins were shown on the old session.
ejabberd's legacy join (a status to a room we left, groupchat 1.0) is still
followed by nothing: whether to leave a room that shows us 110 untracked and
without an id of ours is open.

**Bookmarks against the rooms (2026-11-11, since 1.2.10; muc_fuzz.tcl
-bookmarks 1, which models the account's PEP bookmarks beside the rooms).**
A join left before the room answered anything ends at its timer, never asked
again (a room that never had us does not echo the leave), and as the echo
would have ended it (EndLeftJoin: <Left> -involuntary 0, so bookmarks' state
leaves joining). A library join (JoinIfExists) left while it waits for the
room's disco#info ends the same way, its presence never sent. No bookmarks
event of a room is acted on while a write of ours of it is on the wire or
queued (Writing: Busy or Next): the echo of our own earlier publish is older
than that write, and read as another device's change it joined a room the
user had just left; a purge keeps the rows of such rooms. bookmarks
InOrJoining reads a room we are leaving (muc IsLeaving) as out, so autojoin
turned on before the leave's echo joins again. An abandoned join's stay is
followed through the room's renames (Rooms stray). Rejoins after a removal
are spaced (RejoinSpacingMs, 60 s per room; one sooner waits for the
spacing, RejoinLater) instead of one per stream, which a fresh stream's own
rejoin used up. The rule these were weighed by: a race is a bug when its
outcome is one neither an earlier nor a later timing of the same actions
would give, however narrow the window. Open: a fresh session replays the
old session's directed presence (sm.tcl FreshReplay) -- a room status or
nick change -- to rooms it is not in, which ejabberd takes for a join (most
of the fuzzer's ejabberd ghosts).

**A fault stays with its message (2026-11-11, since 1.2.14).** A live
stanza whose handling raises was already its own: session.tcl Deliver
reports it through bgerror and goes on, connection.tcl acks it either way.
What was not is a batch: one stored row RowToDict could not read failed
every history page and chat-list update it was on (2f4d273b, a whole chat
unreadable), and one archive result CatchupPage could not file took its
whole page back. Now such a row is read as messagestore FaultRow has it, in
its place: `fault` read, its plain columns only, its body as stored when it
is a plain text message (never a file's, which may be an aesgcm:// URL with
its key), else "This message could not be displayed." The row is kept as
stored, so the fix reads it in full. Each archive result is its own
savepoint, and one that raises takes back its own writes alone. Both are
logged and recorded once per row (messagestore Fault). They are a net for
users, not a fix, and there is one mode: the suites and fuzzers run what a
user's library runs and read the record (`tacky_messagestore TakeFaults`).
tacky_env's cleanup fails a test that left a fault in it, with its trace
(a test that meets one on purpose takes it itself, as
test_messagestore_fault.tcl does); catchup_fuzz.tcl and muc_fuzz.tcl report
each fault a seed met as a finding and go on. Not done: a live stanza that raises before it is stored is acked and lost
to the view (a fault row there would freeze half-done state, and its ids
would make the archive's copy a duplicate); a quarantine of such stanzas,
replayed by the version that fixes them, is the follow-up.
Review r12 (FL-REVIEW H1/M3/L4/L5): an error of the storage's own is no
fault (messagestore StorageError: a closed store's errorcode, or SQLite's
words for busy, locked, full, I/O, corrupt, memory, interrupt, which
tclsqlite gives as text with no errorcode). It raises in CatchupPage and
RowToDict as before 1.2.14, so a page that met a lock held by a `storage
export` is not committed, its frontier not moved, and the next connect
walks it again; making it a fault had lost those messages for good. A
faulted result bounds and counts nothing (CatchupPage puts back what the
page had gathered before it) and leaves a row in its place
(FaultPlaceholder: stamp, sender, archive id, the result in raw_xml, notice
`{type fault}`, which RowToDict reads as FaultRow with `fault filed`; as a
notice it is no last message, unread or alert, and the archive's copy is
its duplicate). FaultText is English and only the fallback: hosts key on
`fault`. messagestore transaction passes a `return` in its script on to
the caller, as the sqlite3 command's own does, and CatchupPage raises a
result body's return again, so it leaves the page as it reads.

**Invites keep the room password out of sight (2026-11-10, since 1.2.6,
interop vm/batch-2, issue 28).** ejabberd writes the room's password into
the body of an invite it relays ("..., the password is 'P'"), and an invite
row kept that body, so the password reached the row, the chat list's
preview and the alert. An invite row's body is now always InviteBody's
words (message.tcl), whatever body came; the password stays in the stored
invite for `muc accept_invite` and in `muc <Invite>`'s `-password`, as
before (the row's raw_xml, for the XML view, is the stanza as it came). A
host that opened the room's bare JID as a 1:1 chat paged our archive `with`
the room and filed the relayed invite there, a "contact" chat with the
room: a 1:1 page (history, jump, fetch, search; not a room's, not a
gateway's) now drops a result whose InviteChat is not "" (ParseResultNode);
the account catch-up and the live path file it under room?join as before.
`muc affiliation -target` is sent bare (XEP-0045 9.1, 9.3): a host passed
an occupant's full real JID, which Prosody refuses (jid-malformed), so a
ban silently did not happen.
The user's rulings of 2026-11-10 on top: "View XML" (`message raw_xml`)
of an invite must not show the password, so a room invite's raw_xml is the
stanza with the <password/>, the XEP-0249 password attribute and the
body's words of it as `[hidden]` (RedactInvitePassword); and a one-time
tidy at the client's start (message TidyInvites, marked done as module
state message invites_tidied) redacts the invite rows an older build kept
and removes a plain chat with a room's own JID when it holds the room's
relayed invites and nothing else and the room is on record (bookmark,
known, subscribed, or rows in room?join): clearChat (archived under
preserve_history, never deleted) and chatlist <Remove>. Any other row, an
archived row, or no record of the room keeps the chat.
Since 1.2.8 (an Android QA run of 2026-11-10, app 0.8.0 on 1.2.7: a room
seen as a 1:1 contact, "Not available", no Join, sends refused "Only
occupants are allowed..."): the call tier tells a room's relayed
invitation as `notify <Sealed>` kind `invite`, chat room?join (it was kind
`chat` naming the room's bare JID, so the host's notice opened a 1:1 chat
with the room); and once per client, after the account archive's first
catch-up (SettleCatchup), message TidyRoomChats takes back a plain chat
with a room's JID holding only that room's relayed invites to itself, our
own sends and holes, when the JID is a room on record or, holding the
room's invites, answers disco#info as a conference: its invites filed in
room?join (our words, no password, their state), the 1:1 chat cleared
(archived) and <Remove>d. Anyone else's row, a non-conference answer or
none keeps it.
Since 1.2.20 (r14, the user's report of 2026-11-18: a room's notice on
Android opened a 1:1 chat with room@conference.example.org holding the
room's words of June and August): for a JID that is a room on record
(a bookmark, known, subscribed, or rows in room?join; TidyRoomChats also
takes the plain chats of rooms with room?join rows as candidates,
messagestore plainChatsOfRooms) every row from the chat's own JID is the
room's traffic, not someone's word (onlyRoomChatRows $known), so such a
chat comes back too; message/tidying.tcl `GiveBack` archives it whatever
preserve_history says (clearChat $keep). How the rows got there, now
closed: gwhistory paged a bookmarked room on a subscribed transport's
domain as a contact's archive (capable now refuses a KnownRoom), and a
1:1 page asked of a room's bare JID filed a groupchat or the MUC/Sub
event our archive keeps as a 1:1 row (ParseResultNode drops either on a
page that is not a room's).
Also since 1.2.8 (user GO, round r11): `muc direct_invite` sends a body
beside the XEP-0249 <x/> ("<account> invites you to the room <room>", the
reason in brackets, never the password) marked the XEP-0428 whole-body
fallback for jabber:x:conference, for clients without XEP-0249 and so
archives and offline stores keep it (Conversations and Gajim send none).
A receiver files it as before: one row in the inviter's chat, in our
words (InviteBody), never a chat with the room's JID. A sender's direct
and mediated invitation are still two rows (the inviter's chat and
room?join), live as from the archive; both read joined once the room is.
The call tier (callinbox notice) tells a direct invitation, bodied or
bodyless (Conversations, Gajim), as `notify <Sealed>` kind `invite`, chat
the inviter's bare JID, where the full client files it; it used to be kind
`chat` with a body and nothing without one, so a locked Android missed the
app's grant-plus-direct invitation (r11).

**An invitation into a private MUX room goes through it (2026-12-24,
anotherim-server issue #8).** The owner's ruling: `muc direct_invite`
without a password into a MUX room that hides itself (neither muc_public
nor join-model open, its disco#info asked at each invitation) is the
XEP-0045 mediated one, since Gajim asks disco#info first and drops what is
item-not-found; the invitee being a member before consenting is the
accepted cost. A channel with a privacy of its own stays direct with a
scoped token: the service's OnInvite makes a member of the room and opens
no channel (a legacy client still cannot enter that one). The room's copy
goes to the invitee alone, so ours is a local row (StoreOwnInvite), on
this device only. The service pre-adds with no subscription, so
accept_invite's native join asks for the lobby at `all`.

**A MUX lobby's mode, and an address that has not said (2026-12-24, since
1.5.0-rc1).** A room's own address may be an OMEMO channel (mux-0 §6.4).
mux.tcl keeps its mode where a channel's is (module state `mux_mode`: clear,
encrypted, sealed, unsupported), from four places of the room's own service:
the `encryption` of its disco#info, its space item, `<created/>` and
`<joined/>`. Clear to encrypted is silent, encrypted is for good
(`<ModeConflict>`). An address on a service known as MUX (`mux_domain`, in
the backup too) with no mode kept is pending: MustEncrypt is 1 until
`mux:<ModeSettled>`, so nothing goes in the clear to a lobby after an
upgrade, a restore or a conversion before the room has answered. A domain
stops being MUX by its own disco#info alone. A dot in an address says
nothing: `a.b@D` is a channel of `a@D` when its service says so. A room known
as a plain MUC one and encrypted in, whose lobby turns out clear, goes on
encrypting; the host may ask once (`LobbyChoice`). Its subscription, `none`
after a conversion and chosen by nobody, is set once from the chat's alert
level (`SetLevel`); a MUC/Sub subscription does not follow the nick on a MUX
service, where a subscribe is a choice of the level.

**A room that has never said what it is (2026-12-24, since 1.5.0-rc1).**
The same pending state holds for any `room?join` this device has not heard
from: no disco#info of this connection, no kept `muc_features` (a backup
has them), no refusal (muc `Heard`), no gateway known to serve it, no
switch set by the user (omemo `RoomUnheard`, asked by mux `Unsaid`; a guest
and a build without OMEMO never wait). A fresh device knows a room by its
bookmark alone, and what it wrote before the room's first answer went, and
its files went up, in the clear. Now the row is stamped `omemo` under a
mark, uploads and a host's `upload_slot`/`upload_file` wait (lobby.tcl `defer`),
and the room's word decides (mux `RoomHeard` to `mux:<ModeSettled>`,
lobby.tcl `rejudge`): private encrypted, any other in the clear, in order. An
error is an answer only as feature-not-implemented or service-unavailable
while we are in the room (a room that does not do disco#info can tell
nobody that it is private); item-not-found, forbidden, a timeout and our
server's remote-server-* are silence. Silence for omemo CHANNEL_WAIT_MS of
a live stream fails the row `room_unknown` (not `encrypt`; a lobby's too),
and an upload with words ending in `{MESSAGE ROOM_UNKNOWN}`. `set_enabled
0` is the way out at once (LineGate lets the line pass too). `chat_state`
says `mode_pending`, `room_status` enabled with reasons `unknown`, and
both are told when it ends, changed or not (TellRoomNow).
ChatEntry.mux_encryption says `unknown` on a known MUX service only.
And a pending row is judged when it leaves, not when it was written
(sealing.tcl `encryptsNow` in RetrySend, WriteOrFail, PmReplay): written
in the clear for a room where OMEMO is on now, it is stamped and sent
under OMEMO; one whose own file went up unencrypted fails `encrypt` with
a word. `resend -plaintext 1` stays the user's way to the clear. The other
direction is not opened: a row written as encrypted falls to the clear by
`rejudge`'s mark alone.
While something waits the room is asked again inside the wait (omemo
ReAsk: 5, 10, 20 s, and at the join; muc AskInfoAgain), since muc's own
retries follow an error or the iq's 60 s. A marked row's stamp stays
`omemo` for the library, which reads it back in many places, and a host
is shown `unknown` (messagestore RowToDict `encryption_shown`, written as
`encryption` by tacky::core::wire alone; `<Status>` names what it goes
under when judged). A row failed `room_unknown` is judged by the room at
the user's retry (lobby.tcl `retried`). A room whose switch the user has on
is not pending (the switch is before the rule), and one that never says what
it is ends the same way, in PlanRoom, its words naming the switch; a row
written so is not `retried`'s: it never goes in the clear by itself.

**A room's bare address is no chat (since 1.5.0-rc2).** message
`RefuseRoomAddress` refuses what is written to the bare JID of a known room
(muc, bookmarks, MUC/Sub, mux `IsRoomHere`), `{TACKY_MESSAGE ROOM_ADDRESS}`,
naming `<room>?join`. Not by the domain, which a gateway's people share, and
never for a contact in the roster.

**"Who reads the room is not known" is not "nobody" (2026-12-24, since
1.5.0-rc1).** muc `MemberList` answers `presence` or `partial` (lists
refused: the members are those the presences show) only while we are in
the room on this stream (`Here`); before the join, and for a channel
followed without one, such a list is `none`, and no affiliation list is
asked of a room that does not have us yet (`FetchMembers`): a stranger is
refused, and the refusal read as an empty room sealed a line for our own
devices alone. omemo PlanRoom and matrix NativeFacts wait on `none`; a
channel fails after CHANNEL_WAIT_MS with a word. The last gate is
message `AloneGate` in WriteOrFail: a stanza whose OMEMO keys are all our
own (omemo `SealedForUsAlone`) is written only where the room is known to
hold nobody else (`RoomOthers` alone), else made again, and failed
`encrypt` the second time. A room on (a channel, an encrypted lobby) whose
features are not heard says `mode_pending` in chat_state too.

**A room-relayed invite naming its own occupant (2026-11-10, since 1.2.6,
interop vm/batch-2 C).** A semi-anonymous room relays a member's mediated
invitation naming the inviter by occupant JID (`<invite from='room/nick'/>`,
Prosody), which matches no contact, so an invitation from a room we did not
know was told as `message <Blocked>` with the room's JID: no card, and the
room shown as a person to add. Now (muc.tcl NamesOccupant) such an inviter
gets the contact-named path's treatment (VetInvite: the room's disco#info
must say conference, one question per room at a time), and the invitation
comes as `muc <Invite>` with `-request 1` and its row in `room?join`, like
a stranger's contact request: shown for the user to accept or decline,
never joined unasked. A room that answers as no conference, or not at all,
drops it with no `<Blocked>` (a room's JID is never a stranger's notice).
An inviter named by another room's occupant JID, or a stranger, is dropped
as before; `messages_from_strangers` open still admits all of them at once
(`-request 0`). Two more in the same release: an
invitation of either kind the account archive kept while we were away is
no longer dropped by the catch-up (CatchupPage hands it to muc
ArchivedInvite): the room is asked the same way, and once it answers as a
conference the archived result is filed as its page would have filed it
(message FileVettedInvites, CatchupPage's replay), a row in `room?join`
rung by nothing, as history is; from the archive nothing is ever told as
`<Blocked>`. And a room's request merges what follows it: while the room's
question is out, or while its invitation row is pending (neither accepted
nor declined: messagestore pendingInvite, muc RequestPending), another
invitation from it, live or archived, makes no new row and no new
`<Invite>` (a burst in the archive keeps its newest). Once the user
declines (the chat goes, holding declined invitations alone), the next
invitation is a new request.

**Call answers the way the invite came (2026-11-10, since 1.2.6, interop
vm/batch-2 G).** Since 1.2.1 every XEP-0482 invite and answer in a chat
whose OMEMO is on went sealed in an OMEMO 2 envelope or was withheld; a
peer on OMEMO 0.3 alone (Dino) inviting in the clear never got our
accept, reject or left, and kept ringing. Now a call invite stored with no
OMEMO around it is marked `clear 1` in its row's invite dict (message.tcl,
not host-visible), and `groupcall join` (from the row, or by `-chat`/`-id`:
InviteClear), `decline` and the leave's `<left/>` answer it in the clear
(SendToChat's `clear`). An answer to a sealed invite, and everything of a
call we started (invite, retract, left), stay sealed or withheld as
before. Rows stored before 1.2.6 carry no mark and answer as before.

**A Jingle call invite rings as a propose (2026-11-17, since 1.3.0, round
r13 lane CAL).** XEP-0482's `<invite><jingle sid jid?/></invite>` is a 1:1
call, not a group call: message.tcl stores it as a `call_invite` row with
the sid and no room, and calls.tcl (OnInviteRing) rings it as a XEP-0353
propose would, through `calls <Incoming>` (the event a host already rings
1:1 calls by), not groupcall's `<Invited>`, which names a room. `accept`
answers XEP-0482's `<accept/>` instead of `<proceed/>` and waits for the
initiate the same way; nothing answers a ring that does not happen (no
busy word in XEP-0482). Inbound only: an outbound one would need the
peer's `<accept/>` read as a proceed, and no client sends or reads them.

**Meeting invitations sealed as call invites are (2026-11-17, since 1.3.0,
round r13 lane CAL).** XEP-0483's invitations and answers in a chat whose
OMEMO is on were refused (`MEETINGS ENCRYPTED`) since 1.2.1. They now go
through groupcall's one sealing path (groupcall Post, which Deliver wraps):
the same Seal verdict (clear, seal, wait, or refused where no device reads
an envelope), the invitation with its OOB and body fallbacks inside the
envelope (a namespace-less `<body/>` sealed as jabber:client's) and XEP-0384's
fallback body beside the ciphertext, the answers bodiless, the origin-id
beside both forms. An invitation is read where it was opened (message.tcl
ObserveMeeting: a sealed one in Open, never what lies beside its
ciphertext), and remembers whether it came in the clear, so its accept,
reject and left go the same way. A meeting message withheld after its keys
never came is only logged: meetings has no `<Warning>` of its own.
`meetings services` stays the list of types (now the union over the server
and the providers its items walk to); `meetings providers` names each
provider with its types, and `create -to` asks one, by default the
provider the last walk found for the type, else the server (CAL-2: a
listed provider is no use if `create` can only ask the server). XEP-0298's
bounds stay coin.tcl's of 1.2.0, 256 users, 16 endpoints and 16 media each,
not tightened to 8 endpoints (CAL-1).

**A room's moderation kept on the row (2026-11-10, since 1.2.6, interop
vm/batch-2 item 9).** XEP-0425's moderator and reason rode only on the live
`message <Retracted>` (-moderated_by, -reason), so a reload, or a moderation
that came through MAM (catch-up, a room's walk, a pending patch applied when
its message arrives), left a host only "Message retracted". Now
ApplyRetractVerdict hands them to Retract → messagestore applyRetractAt,
which writes them with the tombstone (chat_message `moderated_by`,
`retract_reason`, added in place as MODERATION_COLUMNS), and RowToDict
serves them as Message.moderated_by / retract_reason, each only on a
tombstone that has it. A sender's own retraction names none (ParseRetraction
clears both for anything but the bare room's broadcast); a row already a
tombstone keeps the moderator it has and takes one only when it names
none. A backup document carries them as the `<row/>` attributes
`moderated-by` and `retract-reason` (backup.tcl, docs/protocol/pie-0.md).

**A verification taken back syncs (2026-11-09, since 1.2.5, interop C42).**
The app's "Accepted" is `omemo trust -state trusted -blind 1`, and a blind
trust was never recorded, so Verified → Accepted → Verified published
nothing: the earlier `trusted` stayed kept and done, the second Verified
deduped against it, and the other devices kept a verification the user had
withdrawn. Now a blind trust of a device that was verified (or whose kept
decision is a `trusted` for its key) records `undecided` with `blind 1`
(`<device … state='undecided' blind='1'/>`); a reader holding the key
trusted makes it trusted blind (no longer verified, TakeBackBlind), one not
trusting it makes it undecided, never trusted, and a reader before 1.2.5
takes it as a plain `undecided`: every reading a downgrade. RecordDecision
also publishes a decision equal to the kept one when the row's level
(verified, blind, untrusted, undecided: TrustLevel) moved, so a row changed
without a decision cannot hide the next one. A blind trust of a device never
verified still syncs nothing, and no XEP-0450 trust message goes for the
take-back (AtmDecided is not called for blind).

**Mark as unread (2026-11-09, since 1.2.4).** The user: "add to libtacky
1.2.4 the feature 'mark as unread'". `chatlist mark_unread {acc, jid, on}`
sets ChatEntry.marked_unread, a flag beside `unread`, which stays the real
count (no fake count: tags, badges and notifications keep reading the real
one). No XEP carries it, and a read point moved back (XEP-0490, XEP-0333)
would show other clients old messages arriving unread, so the marks are a
sealed list of ours on https://ns.another.im/chatunread/0 (pte_seal, as the pins; a
separate node rather than a field of https://ns.another.im/chatpins/0, whose whole-list
replace by a 1.2.3 device would drop the marks), each with the moment it
was made. The mark goes on a read here (`mark_own_read`, `chats view`,
moved or not: bus message:<ReadHere>) and on our read point moving past
that moment (message:<OwnRead>: a message of ours, another device's
XEP-0490 point), never on a point short of it, so a device catching up on
reads made before the mark keeps it. A secret chat's mark stays here.
Whether the built-in `unread` tag should take marked chats is the hosts'
call (they apply TagFilter themselves); not done. Since 1.4.0 the marks, like
the pins, are entries of the sync store's open tier (`unread/<chat>`,
`chatpin/<chat>`; sync-0.md section 7.4), the old nodes read once to move
them in.

**1.5 supports no 1.3 device beside it (2026-12-24, since 1.5.0, lane
drop13).** The owner: "on 1.5 we must stop supporting the 1.3 branch",
the update kept. A store of 1.3 still updates straight to 1.5, every
owner's move (sync-0.md 7.5 steps 1-3) is as it was. What went is living
together: a node a 1.3 device puts back is deleted again (sync.tcl
OldSweep: one disco#items a session, one try a node), and history/0's
`<pending/>`, `<ready/>` and `<Waiting>`. The rule for every delete is in
sync.tcl OldRun: never before the node was read (`old_read`) and the
tier, its head included, is on the server. Do not turn mute/0's
retraction into a `<delete/>`: a 1.3 device without OMEMO unmutes
everything at that event, and Prosody sends it.

**Chat styles (2026-11-18, since 1.3.0).** The user: "synced per-chat
selectable wallpapers/styles, signed and sealed; where do we store the
wallpaper?" (round r13, lane CS). One
synced list of pte_seal's, https://ns.another.im/chatstyle/0, kept by mute.tcl
beside the mute list and the pins: always sealed, signed, read under
`-signer verified`, last stamp wins. The picture is not in PEP: an item is
bounded by the stanza and read by every device at every connect, so the
bytes go encrypted (a fresh AES-256-GCM key, as an OMEMO media share) to
the account's XEP-0363 service, and only the aesgcm:// URL rides in the
sealed item; a fetch takes only a host of the account's own services,
checks the hash and keeps the file as any OMEMO file. Own-account only: a "set for both"
would be a message payload and another trust question, not asked. The row
carries the chat's own style; the default stays a separate entry the host
folds in (no copy of the default on every row).

**Privacy choices are the account's (2026-12-16, issue #88, lane r140f).**
The rows of "Unknown users" and "What the people you talk to see"
(`messages_from_strangers`, `calls_from_strangers`, `send_chat_markers`,
`room_markers_public`, `send_chat_states`, the hosts' `contacts_first`
and `send_idle`) were installation settings: one account's devices
disagreed and two accounts in one client could not differ. privacy.tcl
(module `privacy`) makes each an account setting carried as
`privacy/<key>` in the sync store's verified tier (no new namespace: a
device the user did not verify cannot write it), the gates reading the
account's value before the installation's (tacky_privacy_value). An
installation write still sets every account's (hosts of before). The
first read after the update takes the more private value per key
(sync-0.md 7.6); `privacy_local` keeps a device apart and, turned off,
takes the account's without putting any; `privacy-device/<dev>` markers
let `setting privacy_status` name devices on older builds. Not done: the
issue's "ask the user about an unverified device's change" (its entries
are never opened as values; the verify reminder is the way). "What sites
and servers see" and encryption stay on the device.

**One upload service (2026-12-02, since 1.3.0).** The owner: "We follow
the standards as far as possible; quotas we can check locally." The
personal storage (https://ns.another.im/storage/0: a second XEP-0363
service with a `keep` command) is gone: no server offered it, and since
1.3.0-rc8 refusing `-personal 1` without it broke Saved messages and
every picture the hosts keep. file.tcl probes until the first XEP-0363
item and sends every file there; its max-file-size is the quota, checked
before any slot (OnServiceForUpload, SlotAt). `-personal` is taken and
ignored with a log line (DropPersonal) for one release; drop it after
1.3.

**A Conversations backup is imported whole (2026-12-06, since 1.3.6).**
`account import_conversations_backup` (conversations-import.tcl) reads the .ceb that
Conversations and its forks write per account -- the format read from
Conversations' own source, not guessed: PBKDF2-HMAC-SHA1 of the account's
password at 1024 iterations into a 128-bit key (not 256), AES-GCM, gzip,
and inside JSON rows (version 2) or INSERT statements (version 1, which
Conversations itself no longer reads; tokenised as data, never run). The
OMEMO device moves too, against the XEP-0227 backup's rule that a restored
install is a new device: a user leaving Conversations keeps the device its
peers have sessions with. libsignal's records become tacky-omemo's here, in
Tcl, and go through `store from_bytes` / `session from_bytes` before
anything is written, so the ratchet vouches for every record; skipped
message keys and older receiving chains do not convert (libsignal keeps
derived keys, tacky-omemo seeds) and are lost. A different identity on the
account is replaced only on `omemo replace` / `replace_omemo` (the user's
word); on `omemo keep` (since 1.4.1) only the messages and chats come and
no OMEMO row is written, so the identity, sessions and trust here stay
byte for byte; with neither the import is refused (OMEMO_CONFLICT). The
same one is kept as it is here. A peer device pinned here to another key keeps
its pin and trust, the backup's key recorded as new_key and its session
left out (omemo.tcl invariant 1). The account is disabled while its store is written
(omemo reloadIdentity reads the rows again) and enabled after. It runs
as a job (account.tcl CebJob, a coroutine, the request answered at the
end like link_device's): conversations-import.tcl's loops call Tick, which yields
every SliceMs and tells <ConversationsImportProgress> at most every
ProgressMs; a host waits for the reply untimed. Tested
against fixtures written as Conversations writes them and a stand-in
device whose sessions go on after the move, not a real Conversations file.

**Social feeds (2026-11-17, since 1.3.0).** Round r13's lane SOC. The
posts of the feeds the account reads as its own (its microblog, a
contact's, one followed) are kept in the existing pep_items table (the
feed's service as publisher; our own microblog's payload the `<entry/>`,
which the XEP-0227 backup exports, any other the `<item/>` with its
publisher stamp), 512 a feed: no new table, no schema version. `<Post>`
is told once per post and version. `posts` keeps its list reply and takes
`-after`; the RSM `<set/>` echo is `posts_page`'s (MicroblogPage), so no
host breaks. A post's xhtml is sanitised to XEP-0071's recommended profile
both ways, never rendered. deliver_payloads false goes on the community
feeds `create_feed` makes, not on our PEP microblog. XEP-0501 stories
(stories.tcl, with its sealed viewed list https://ns.another.im/stories-viewed/0)
are out of 1.3.0 and parked for 2.0 (tag park/mls-1.4, one revertible
commit); microblog's SOCIAL_TYPES keep the stories node type, since
`feeds` lists a service's social feeds whatever reads them, and the store
drops module stories' module_state rows at its open.

**Interactive verification of an own device (2026-12-12, since 1.4.0,
lane V).** https://ns.another.im/verify/0 (verify.tcl,
docs/protocol/verify-0.md). No XEP compares OMEMO keys interactively, so
ours. Decisions: sealed iqs between two full JIDs of the account (pte_seal
under the context {NS sid}), the other device need not be trusted (its
pinned key is what is compared); the initiator commits to its nonce
before the responder's comes, the emoji are eight of sas.tcl's table
(`verify_sas`, not a second table) over both pinned fingerprints and both
nonces; verified (`omemo SetTrust`, not blind: the host's `omemo trust` refuses
an own device since the second ruling) only with both users' confirm
and the pin unchanged; the code adds `verify` and a one-time `vsec` to
the Conversations URI, and the scanner's HMAC under it verifies the
scanner on the shown device. Glare: the lower device id's request stands.
The reminder (`undecided`, `<Undecided>`) targets own devices whose trust
is `undecided`, or whose key changed (compromised or `new_fingerprint`:
`start` re-pins the claimed key, undecided, then runs over it), told once
per coming online; a resource is named by OMEMO's `resource`, else verify/0's
`<info/>`.

**The archive of one's own devices (2026-11-29, since 1.3.0, lane HS).**
The user: "isn't history-relay just history-transfer with a limited set of
ids? ... let's build something universal, like a p2p MAM", and "why do we
need any confirmation for a history transfer beyond OMEMO verification?".
https://ns.another.im/history/0 (devicehistory.tcl, docs/protocol/history-0.md)
replaced both protocols below, whose modules, tests and docs are gone: one
sealed iq query in three forms (a literal XEP-0313 `<query/>` with its form
and RSM for a range of one chat, `<msg/>` by ids, `<chats/>`), one gzipped
page sealed to the query's one-time key. Decisions: the gate is
OwnDeviceVerified both ways, never blind trust, and no code; the user then
asked for one question on the device that is asked ("Allow to fetch
encrypted history from this device?", for the QR link, which verifies
without a look at a fingerprint), so a holder of 1.3.0 to 1.3.10 answers a
verified device only after `history allow` (`<pending/>` beside the
`<forbidden/>` for a verified device nobody decided about, `<ready/>` when
the user says yes), or with the setting `history_sync` "auto". In 1.4.0
the owner dropped the question ("verified both ways = may sync"): `allow`,
`deny`, `<Asked>` and the stored yes/no are gone, the holder answers every
verified device; since 1.5.0 the asker does not read an older holder's
`<pending/>` and `<ready/>` either. Biometry before a link is the host's. The same day the owner ruled
that for OWN devices "trusted" = "verified": OwnDeviceVerified is the
row's trust `trusted`, used by history/0 and every `-signer verified` /
`-recipients verified` list (since 1.4.0 the sync store's verified and
secret tiers; since 1.5.0 the secret tier's signer and recipients are
`compared`, OwnDeviceCompared = omemo OwnCompared: what opens older messages
never goes by a tap of before 1.4.0); OwnVerified (what ends blind trust for our
own devices), AnyVerified and trust_list's `verified` keep the compared
key. His second ruling of that day: own devices are trusted ONLY through
the verify window. The host's `omemo trust -state trusted` (blind or not)
and `accept_identity` refuse an own device ({OMEMO OWN_VERIFY}); the
paths that compare (verify.tcl, apply_trust_uri, link.tcl,
MegolmVerified) call `omemo SetTrust`, which the wire does not dispatch;
a synced non-blind decision and XEP-0450 write rows themselves; a synced
`blind` for an own device is not applied; AcceptKey leaves an own device
undecided (`verify start` on a key-changed own device re-pins with
AcceptOwnKey first). Own devices trusted before 1.4.0 by a bare tap keep
counting (no re-verification); that residual risk is written into
history-0.md, omemo-trust-0.md, sealed-1.md and verify-0.md. A
Conversations backup's TRUSTED own device comes in undecided. `<info/>`
stays (which device a resource is), cached per session. By ids keeps
`<msg/>` rather than XEP-0313's `ids` field, which cannot name a message
without a stanza-id nor span chats. A cursor is the holder's row stamp. A
pull is per holder, kept in the module store (`history` `pull`), `end` the
moment it began, chats newest first, each from its newest page back; a
chat this device holds as many rows of as the holder counts is passed
over. Pages go in iqs: about 250 messages per page under a 96 KiB gzip
bound, so a history moves at the server's stanza shaper's pace; a Jingle
stream for the bulk (the user asked) is section 7's next step, as are the
merged catch-up and cleartext for an expired server archive. The MLS
channel members' relay went with the old module and is parked with MLS.
The two entries below are history.

**History handed to another own device (2026-11-17, since 1.3.0, round
r13 lane HT13).** Contributed as PR #40 (https://ns.another.im/history-transfer/0,
historytransfer.tcl, docs/protocol/history-transfer-0.md) and taken into
1.3 with the review's must-fix list. The
coordinator's ruling on its H2: "They match" is the transfer's own check
and never calls `omemo trust`. One verified own device ends blind trust
for every other own device (omemo Usable, pte_seal OwnDeviceTrusted), so
a transfer between two devices would quietly cut a third out of messages
and sealed drafts; the transfer leaves OMEMO trust and the other devices'
blind state untouched.
The rest of the list, decided here: the code is a Matrix-style SAS over a
committed per-transfer X25519 exchange (`<request commit/>`, `<accepted
key/>`, `<reveal key/>`; HKDF-SHA256 with the sid, both device ids, both
identity fingerprints and both transfer keys in its info), the parts' key
bound to that exchange; tacky::crypto gained `x25519` and `hkdf` for it
(the olm package's SAS is optional, crypto is everywhere). The events
carry the code as calls <Security> does (`sas` indices, `sas_emoji`,
`sas_names`). Rows go by an allow-list (`encryption = 'omemo'`, no secret
chat on either side); a kept row has `transferred_from` and no
`sender_fp`, so it never wears a trust mark. A device whose requests end
unconfirmed is backed off, 30 s doubling to an hour, per device and per
session. Still `:0`: none of the PR's wire ever shipped.
Lane TR closed the review's L1: the read mark after a transfer moves up to
the newest kept row but never past a message this device received itself
and has not read (`messagestore markTransferredRead`, not `markOwnRead`).
The allow-list names `mls` beside `omemo` (design 1.3 §2.4), a value only
rows a 1.3 beta stored carry (MLS is not in 1.3.0).

**Messages asked of a verified own device (2026-11-17, since 1.3.0, round
r13 lane RL).** Contributed by asxpi (feat/history-relay 3002b52:
https://ns.another.im/history-relay/0, historyrelay.tcl, docs/protocol/history-relay-0.md)
and taken into 1.3 with changes.
The answer, which carries the bodies, is sealed to a one-time X25519 key
the asker draws per request (`key` on the signed `<ask/>`) and forgets when
the request ends; the request stays sealed to the holder's long-lived seal
key, since it names only chats and stanza-ids the server archives anyway,
and sealed-1 needed no change (`<key rid>` is box_seal to any X25519 key).
Both texts end in XEP-0420's `<rpad/>` (1 KiB steps for the ask, 16 KiB for
the answer), the standard element rather than one of ours. A device that
answered nothing usable is deaf for 10 minutes and one at its bound for an
hour, not for the session, since a sleeping phone answers nothing and must
be asked again later; nothing wakes it (no push hint for iqs, no
phone-home). The holder's bound is 2000 messages an hour per asker (the
fork had 5000): a stolen verified device drains less in an hour, a new
device of the user's still gets what it needs. Only `verified` counts
(OwnDeviceVerified), never blind trust or a transfer's compared code; the
`<info/>` goes to no resource while no own device is verified, since
nothing maps a resource to its OMEMO device before it answers. The relay waits while a history transfer runs
(`historytransfer active`) and asks once when it ends. Kept rows carry
`transferred_from` (the holder, last hop only) and the chats are told as a
transfer tells them, message <CatchupDone> with the count included (lane PT,
after asxpi's field report that an open chat did not reload on the chats and
chatlist events alone); the relay does not take a <CatchupDone> it tells
itself as a catch-up to ask after.

**Auto-download from mutual contacts (2026-11-09, since 1.2.5).** The
user: "auto download from contacts should work if it's mutual contact".
Under `attachment_autofetch` `contacts` a sender must be at subscription
`both` (autofetch.tcl SenderIsContact with `mutual`, read by AutofetchAllowed
and http.tcl AutofetchRefusal); to or from alone is refused like a
stranger. The account itself, a service of its own server and the room
rules are unchanged. Everything behind AutofetchAllowed follows: `file
download -auto` and `http download -auto`, a XEP-0234 offer's thumbnail
(jinglefile; the offer's auto-accept is gone since 1.2.13, see below),
and a cid thumbnail asked with XEP-0231
(message.tcl MayFetchThumbnail). `attachment_autofetch_stickers` is its
own setting and follows the same rule (StickerRefusal, the user: "yes,
stickers too"); the sticker catalogue on our own server's pubsub service
still counts as a contact. The stranger rule (`messages_from_strangers`),
muc.tcl's and pubsub.tcl's IsContact are other procs and unchanged.

**One offer timeout (2026-11-18, since 1.2.21; the user's ruling on
libtacky #41).** How long an offer waits for the other side's accept is
one installation setting for calls and direct files: `offer_timeout`,
seconds, 10 to 600, unset 60 (setting.tcl tacky_offer_timeout_ms). A
call's ring (calls.tcl RingMs: ArmRingTimer, and the age past which an
offline propose never rings) and a direct file's offer (offers.tcl
OfferWaitMs: ArmOfferWait from the session-initiate to the
session-accept) read it at each offer; the transport's minute
(CONNECT_TIMEOUT_MS) starts at the accept and is apart from it. Before,
the sender's connect minute ran from the offer and went on into transport
retries while the receiver still showed Accept. An offer not taken in
time is ended `timeout` and the file goes through the server on the same
row (OnP2pOutcome's upload fallback); the receiver's row ends `expired`
(HandleSessionTerminate), and its own expiry is the timeout and
OFFER_SLACK_MS more, so the sender's word ends it first. The suites' seams
are the typevariables RING_TIMEOUT_MS, OFFER_WAIT_MS and OFFER_TTL_MS
("" reads the setting). matrixcall.tcl's invite LIFETIME_MS stays 60 s
(the Matrix spec's field, set at the invite).

**One clock: the device's (2026-11-18, since 1.2.23).** The user's iPhone
ran two minutes fast against a server whose clock was right. Two faults
from one cause: a propose the server had held ten seconds read as 130 s
old at a lock-screen wake (calls.tcl TrustedAge: `[clock microseconds]`
less the server's stamp) and was missed without a ring; and a sticker the
catch-up brought, stamped by the server, sorted two minutes under the four
messages that had come live before it and were stamped by the device
(anotherim-swift #68). The row domain is now the device's clock, and
every stamp our server or the archive wrote -- the server's clock -- is
moved onto it by the XEP-0202 offset where it becomes a row time or an
age: `::tacky_message::trusted_stamp` takes `server_offset_us` in its
window (the floors then compare on one clock too), ParseResultNode and
FaultPlaceholder go through message.tcl FromServerClock, calls.tcl's
ObserveArchive the same, and the call tier's kept rows are stamped
ToServerClock at the replay so they read back at their arrival. The
device's clock is the domain, not the server's, because our own sends are
stamped by it and their stamp is their id (they could not be moved), and
because it is the clock the person reads the times against; the archive's
`start` bounds go the other way as before (walkstarts.tcl `serverBound`). The offset was
learnt only before a walk from a stamp; it is asked at every fresh
`<Ready>` now, before the archive is, and kept in the account's store and
in accounts.db (module_state `message/server_offset` of the account's
row), which the call tier has open: its calls module reads that copy at
first need (CallTierOffset) and measures its own at each fresh `<Ready>`
(LearnCallTierOffset, written back for the next wake). The flush that
carries a propose follows our presence and reaches us before or after the
time answer as the server pleases, so the stale verdict is exact only once
this session's answer is in (OffsetFresh): until then it forgives
StaleSkewAllowanceUs (5 minutes, message.tcl's ResumeSkewUs) on top of
the ring (StaleLimitUs) -- a stored offset is the best guess for the stamp
but a clock set since outdates it, and none at all leaves the whole skew.
A propose within the allowance rings; one whose caller gave up has its
retract in the same flush. The anti-spoof intent stands: outside the
windows a <delay/> naming our domain is the caller's claim and the propose
rings; inside them a caller can log a missed call without a ring only by
backdating past the limit, as past the ring before. The archive path's
ring-left arithmetic keeps no allowance (its propose rang through the
flush when live). With no offset ever learnt (the first session, a server
without urn:xmpp:time) a stamp is taken as written, as before: nothing is
worse than it was. Rows stored before by a device whose clock was off stay
where they were filed; the offset that would move them is unknown. The
suites' seam is the time IQ the session writes at <Ready>, answered with a
clock so far from ours (helpers.tcl tacky_server_time), or an offset an
earlier session kept (tacky_kept_server_offset); the call tier's is the
time IQ it writes at <Ready> too (test_calls_tier's tier_answer_time).

Revised by the review of #49 (2026-11-18, fix/r14-clock-skew-review),
which found the catch-up suites red on Prosody and, once 5dd6fc27 let
ejabberd answer, there too: the offset moved by its measurement's noise
(milliseconds) between two pages of one archive run and a burst of one
chat came out of order. The rules now: a measured offset within
OffsetDeadbandUs (5 s) of none is none, and within it of the one in hand
keeps that one (serverclock.tcl settle_offset); one beyond OffsetMaxUs (12 h) is
not believed, measured or kept (plausible_offset); an answer that moves
the offset while any archive run is out is held (serverclock PendingUs) and goes
in when the last run settles or at the next fresh <Ready>, so a run files
every page by one offset. A propose's age is judged by this session's
answer even while the rows wait for it (VerdictOffset, ServerOffsetAnswered),
and the stale bound is the ring after the shift once any offset is known;
StaleSkewAllowanceUs stands only while none ever was, in the flush and in
ObserveArchive alike (a server that keeps no propose offline hands it to
the archive path alone), its ring left forgiving the same; a kept positive
offset is not believed for the verdict until this session's answer. A
lookup that found no offset is not repeated per row (serverclock.tcl).
The bounds asked of an archive from a row's stamp (gwhistory, the pages,
goto) go through ToServerClock, gwhistory's reached-below test through
FromServerClock, and a mention's stamp and the call tier's archive cursor
are on our clock.

**No silent direct file, and relay-only (2026-11-12, since 1.2.13).**
The network audit (NA-REPORT C4-C7, H4): accepting a XEP-0234 offer
stands a transport up that tells the sender this device's public and LAN
addresses and dials the sender's server's proxy, so no offer is accepted
by itself any more, whatever `attachment_autofetch` says (jinglefile
HandleSessionInitiate; the thumbnail over BoB still follows the policy).
The installation setting `ice_relay_only` (extdisco.tcl relayOnly, read
at each call and transfer) makes every pc relay-only: calls.tcl and
datachannel.tcl RelayServers keep the TURN URLs alone and pass
`-relay-only 1` to `tacky::media createPeer`, which each backend honours
(native: tacky_media_peer_config.relay_only, ABI 1.5, refused by the
binding below it; host: createPeer relayOnly; remote: <MediaOpen>
relay_only); OnMediaEvent drops any candidate that is no relay's and
hides a relay's raddr (extdisco_relay_candidate, extdisco_relay_sdp). No
TURN: a call fails `relay-unavailable`; a file's data channel is skipped
(NoRelayToOffer) or replaced with IBB (StartAnswer -> ReplaceWithIbb);
SOCKS5 offers no listener and dials only our own server's proxy
(S5bDialAll, file OwnService). Tests tap offers through `file accept`
(tests/client/helpers.tcl tacky_tap_offers). The ejabberd rig serves
STUN/TURN (with_ejabberd.sh: ejabberd_stun use_turn, mod_stun_disco), and
its cases calls-int-relay-only-connects-through-turn and
p2p-int-relay-only-crosses-the-turn-relay prove relay-only over a real
relay; Prosody's rig has none.

**A room member no key reaches is left out (2026-11-02, issue 12).** A
room message no longer fails closed when one member cannot be encrypted to
(no device listed, every device untrusted or undecided past blind trust,
held back by the downgrade rule, no bundle to be had): PlanRoom plans the
others, leaves that member out and says so, `<MembersUnreachable> -sent 1`,
OmemoRoomStatus `unreachable` (with `unreachable_sent` true since
1.2.0, so a host reading the status later still tells "not delivered
to" from "not sent"), and the row's `omemo_left_out` (column of
OMEMO_COLUMNS, recorded from `omemo last_left_out` right after
BuildMessageStanza wire, by send, RetrySend (so FlushHeld's rows too)
and forward; a retry's `<Status>` carries it). Only a send that reaches no member but us fails, as
before (`-sent 0`). Conversations holds the whole send behind its trust
screen instead; the tester's ask (bmt, app 0.7.18) was delivery to the
members with usable keys. Trust still decides what is sent: no key goes
to a device a chat would not send to, a downgraded device is still not
written in 0.3, and nothing goes in the clear. 1:1 sends are unchanged.

**What OMEMO cannot read here (2026-10-10).** A message not encrypted for
this device (`not_for_us`) or keyed for it and not decrypting (`crypto`) is
not a placeholder row each any more (the user: hundreds of them after a
catch-up were "trashing chats"): omemo.tcl marks the synthesised node
`omemo_unreadable`, Classify answers verdict `unreadable`, and
messagestore `absorbUnreadable` counts it in the chat's one run row per
local day (`chat_message.unreadable` 'run', counts in `unreadable_run`,
its timestamp the newest counted message's), keeping its ids and stamp in
`chat_unreadable_msg` (store v4) for dedup and for the catch-up's cursor.
Only a live one is still its placeholder row (`unreadable` its reason),
folded into the run when the next live one from the same sender follows
it the same day. Runs and placeholders are never a preview, unread or
notified, but since 1.5.0 (anotherim-js #271, the owner's ruling) for the
`not_for_us` and `crypto` ones that came live in a 1:1 chat (message.tcl
CountsUnreadable): each is marked, `chat_message.unreadable_live` or,
counted by a run, `chat_unreadable_msg.live`, and counts, previews the chat
(messagestore `liveUnreadable`) and alerts once a chat until it is read
(notify.tcl Unreadable). A run is told as `<New>`, `<Edited>`, or `<Removed>` plus `<New>`
when it moves (message.tcl FlushRuns). Since alpha12 a room's message (or
a room private message) whose sender the room did not name
(`unknown_sender`) folds the same way: the placeholder's `unreadable` is
`unknown_sender`, the run's content counts it in `unknown_sender` (a key
in the same `unreadable_run` dict, no new column; an older run reads 0).
The field name and value are a contract the apps implement. Every other
failure keeps its placeholder.
A chat whose every message is one of these (a new device's first walk
over OMEMO chats) is still in the chat list (anotherim-js #26): no
`last_message`, `last_activity` the newest run's or placeholder's stamp
(messagestore `lastUnreadable`), re-emitted on the `<Tail>` FlushRuns
gives; a chat with a readable message keeps that one's stamp.

**The active chats' peek (since 1.4.0, libtacky#82).** A new account's
first walk reads the account archive newest first and stops at 1,000
items (20 pages of 50, the last 30 days), every item counting, so one busy
chat with its markers and receipts took the whole of it within hours and a
contact whose newest message lay below had no row. XEP-0313 has no filter
for messages with a body and no "latest message per conversation", and no
server of ours has an inbox (XEP-0430), so the walk no longer decides who
is in the list: once it has ended each one-to-one chat known by other
means that holds no row -- a roster contact, a chat our other devices'
read points name (XEP-0490 `urn:xmpp:mds:displayed:0`) -- is asked for its
own newest page (`with` the contact, 10 results, the walk's `start`
bound; one page of 50 before it when the first brought markers alone),
four queries at a time (chatpeek.tcl StartChatPeeks); the walk and its
`<CatchupDone>` are as they were, the peeks follow. A pass lasts 20 s at
most (ChatPeekBudgetMs), the chats our read points name asked first: a
`with` query is an index read on ejabberd with SQL and a scan of the
whole archive on Prosody's internal store. The rig fixtures switch the
peeks off (tests/integration/helpers.tcl server_tacky), as the unit
fixtures do; test_active_chats.tcl and test_history_late_device.tcl
switch them on. The walk keeps its 1,000 items:
a smaller one lists the same chats (measured: 4 pages at half the bytes
on a busy account), but an account with fewer items than the cap would
no longer have its whole window read in the first run. A peeked page is filed as the page
a chat's first open brings: no `<New>`, a `<Tail>`, an `older` hole under
its rows, the read point from the XEP-0490 item when its message is on
the page, else from our newest message there. Once per store
(module_state `message/chat_peek`): a store from before 1.4.0 is peeked
once after its first catch-up, a pass a drop or a failed query cut runs
again at the next connect. Not asked: rooms (their own archive and
catch-up), secret chats, a chat with rows, one the user cleared. A sender
who is in neither list is found by the walk, and by another device of
ours once the two are verified: a pull of its history (history/0) asks
its list of chats with `all='true'`, every chat it has a message of, and
those inside the window with no row here are peeked the same way
(message.tcl KnownChats), in the pass in flight or one of their own. A
pass that asked anything kicks the history module, so what a peeked page
left closed (OMEMO from before this device had a key) is asked of our
other devices by ids at once. The window is
the installation setting `first_sync_days` (1 to 3650, unset 30), the
first walk's too.

**Bodyless signals under OMEMO 2 (2026-11-09, since 1.2.4, interop#9 S14,
S15).** A retraction in a chat on OMEMO 2 goes inside a :2 envelope
(changes.tcl `WriteRetraction`, `omemo encrypt_bodiless`); a chat with a
device of the peer side on 0.3 alone gets it as a correction goes there
since issue 75 (2026-12-06; before, in the clear, which Conversations
and Monocles refuse: they check a retraction's encryption against the
message's): `omemo encrypt_message` seals the fallback body under 0.3
(and all of it in the :2 element of a double envelope), the `<retract/>`
and its `<fallback/>` beside the ciphertext whatever `retract_hint`
says, which outside.tcl LEGACY_OUTSIDE reads on the way in with a
`<reactions/>`, only beside a 0.3 ciphertext that opened
(LEGACY_PATCHES). Our own 0.3-only devices do not count for the :2-only
form (since 1.2.8, interop#25 S14: they are left out of the envelope and
apply the bare `<retract/>` by carbon). One whose keys are not there is
held like a parked message (TryRetraction, RetractionHoldMs live) and then
goes as the bare `<retract/>`. The user: "keep it, but add a privacy
setting which is on by default": the account setting `retract_hint`
(unset or not `0`: on) keeps the bare `<retract id/>` beside the
ciphertext, which ejabberd's mod_mam deletes the archived original by; at
`0` nothing stands outside and an unsealable retraction is not sent.
Receipts and chat markers in a 1:1 OMEMO 2 chat are sealed
(SealedSignal) only when both our server and the peer's name
`https://ns.another.im/hints/0#sealed-signals` (or, until the release after
1.4.0, the old `https://ns.another.im/push/sealed-signals/0`) in their disco#info (asked through
`disco ask`, kept per stream): a push service that does not counts any
OMEMO payload as a message, and anotherim-server's mod_apush names the
feature once it no longer does. The user: "apushd already supports
payload encryption, so use it while we can, otherwise stay as is."
Otherwise, and in rooms and room PMs, they stay in the clear as before.
No rig server names the feature: the sealed path is unit-tested only.

**Reactions under OMEMO 2 (2026-12-24, since 1.5.0).** The owner: a
reaction is sealed wherever everybody who has to read it has OMEMO 2, in
rooms and MUX channels too. message.tcl SendReactions plans it as a
message (`omemo encrypt_bodiless`) and asks no server; one device on 0.3
alone, ours among them, sends it in the clear, once -- unless our set on that
message went sealed before (`message_reaction.seal`, `reactions_held`'s `sealed`):
readers of that take no clear one in its place, so it goes sealed for the
OMEMO 2 devices with the clear set beside it for the rest, one stanza without
the XEP-0380 marker, as a shared pin does (ReactionForm). A reader that opens
the envelope (1.4 too) drops what is beside it. It has no `<body/>`
beside the envelope, as a sealed retraction or timer has none: mod_apush
and lockedinbox.tcl count an OMEMO 2 message with a body as a new message.
changes.tcl keeps what waits for keys, in the store. What comes in the
clear the server can have written, so (since 1.5.0-rc2, the owner: the
forging ends) `message_reaction.seal` keeps who sealed each set (message.tcl
SealedBy) and messagestore applyReaction lets a sealed set replace a clear
one, never a clear one a sealed one, and a sealed one only one of the same
JID, in whatever order they come. A clear one where that person sealed none
on that message is still taken, since 1.4 and 1.5.0-beta1 send every room
reaction so and any version does in a chat with a 0.3 device, and told in
`Reaction.unsealed`. Neither a device list, disco#info nor caps lets a clear
one past: the server writes or withholds all three. Nor does "this person
seals in this chat" refuse the clear ones on other messages: it would lose
those of their 1.4 device, of a chat a 0.3 device joined, and all from before
their upgrade that a new device reads in the archive. The price, known: a
sealed reaction changed or taken back later in the clear (on a 1.4 device,
or in a chat whose encryption was switched off since) stands for those who
read the sealed one.

**The record of an own OMEMO send (2026-11-09, since 1.2.5, interop#9
C41).** The stored readable record (`raw_xml`, the XML view) of a message
we sent under OMEMO is the wire stanza with its ciphertext opened
(compose.tcl SealedRecord, made when the wire
stanza is built): the body and, when an OMEMO 2 element went out, the
nodes its envelope sealed in place of the `<encrypted/>` elements; the
XEP-0384 fallback body left out; the marker, the hints and whatever a 0.3
reader gets beside its ciphertext as they went. It was a second build in
the clear, which showed a file as SIMS with an aesgcm:// url-data where
the envelope carried the XEP-0448 share. A record written before any wire
stanza (an upload's, a parked send's) is still that build until the wire
is built (RetrySend rewrites it). Tested stored-record-vs-wire in
test_omemo_client.tcl.

**XEP-0448 aes-256-cbc-pkcs7 (2026-11-09, since 1.2.5, interop#9 C40).**
Kaidan (QXmpp) encrypts its files with AES-256-CBC and PKCS #7, which a
`aesgcm://` url cannot carry. esfs_url turns such a source into an
`aescbc://` url of our own (urls.tcl `aescbc_url`/`aescbc_parse`: the
https source, hex(iv) || hex(key), 96 digits), Kaidan 0.16's 32-byte iv
cut to its first 16 bytes (XEP-0448 §4 says 128 bits; the first 16 are
what its files decrypt under). The download fetches the https form, opens
it in memory (`tacky::crypto::aes_cbc_decrypt`) and keeps it only when a
hash its share advertised matches the plaintext (`AnyHashVerdict`: the url
names the key, so only a holder of the share could have recorded hashes
for it): CBC has no tag, and a file with no hash we compute is refused.
At rest it is kept as a Matrix file is (`KeepOpened`; `is_aescbc_url` in
Settle and Seal). `is_media_key_url` (aesgcm or aescbc) is what every
"this url holds a key" check asks: forward into the clear (uploaded again),
`keep`, RowCarriesAesgcm, ForwardPlainBody, the album's late sources; the
log redaction and EsfsSource (a forward into OMEMO sends the cbc source
back out as it came) know the scheme too. A XEP-0448 source we cannot open
still makes the share an attachment: no url, `unreadable` `cipher` or
`source`, never the OOB or body url beside it, which is the ciphertext's
(Attachment.unreadable).

**Crypto (2026-10-07).** `tacky-crypto` (RustCrypto: digests, HMAC,
HKDF, PBKDF2, AES-CBC/CTR/GCM, X25519, Ed25519 to X25519) under a C ABI
replaced LibreSSL for the `tacky::crypto` package (`ext/crypto`),
SQLCipher's provider and the ratchet. LibreSSL stays only for
libdatachannel's DTLS, built and patched privately inside
`tacky-media`; rustls has no DTLS. New crypto goes on tacky-crypto,
never on libcrypto calls. The bar for crypto code is 100 % line coverage.

**OTR secret chats (2026-10-21, since 1.1.0-beta1).** The user: "OTR and OMEMO are
separate features ... we start OTRv3 secret chat with verification with SMP
protocol and this chat is truly off the record and won't sync between
devices"; "rewrite OTR in TCL using crypto primitives in rust". Three layers:
`tacky-crypto/src/otr/` (the crate `tacky-otr` since 1.3) holds every key and secret behind four objects
(`tacky_otr_dsa_t`: DSA-1024, domain parameters by crypto-primes, signatures
over a MAC taken mod q with RFC 6979's nonce; `tacky_otr_dh_t`: a 1536-bit
MODP pair with the AKE's commitment r and derived keys used by name;
`tacky_otr_keys_t`: a data-phase pairing; `tacky_otr_smp_t`: SMP's four
steps), all on crypto-bigint's constant-time arithmetic and wiped on drop,
`tacky::crypto::otr::*` binding them (`tacky::otr::*`, `ext/otr`, since 1.3); `tacky/xmpp/encryption/otr/otr-protocol.tcl`
(`tacky::xmpp::otr`) speaks the protocol (AKE, data messages, re-keying,
MAC reveal, fragments, TLVs, SMP's state machine, heartbeat, instance tags;
version 3 only) with no XMPP, so the interop harness drives it bare; and
`tacky/xmpp/encryption/otr/otr.tcl` is the secret chat: a chat of its own keyed by
the peer's full JID (so chatlist, author, chatsync, notify, backup and
message.tcl ask `otr isSecretChat` wherever a JID with a resource would read
as a room PM), every stanza off the record on the wire (XEP-0334 hints,
`<private/>`, XEP-0380, `<no-push kind='otr'/>` since 1.2.0 (hints/0 since 1.4.0), no
receipts, markers or chat states), its rows
`encryption otr` kept out of the full-text index (storage.tcl's
FTS_TRIGGERS), backups, the chat sync and notification text, an incoming
offer a pending request (`-accept 0` holds it in the engine) the user
accepts, never started alone. Sessions live in memory; the accepted chats
and the DSA key are kept (module_state `otr`, otr_key). Interop is the gate:
`docker/run.sh otr make test-otr-interop` (docker/otr.Dockerfile, a test-only
image) runs libotr 4.1.1 and AG Projects' python3-otr 2.1 against
`tests/otr-interop/tacky_peer.tcl` both ways; python-potr 1.0.2 speaks
version 2 only and is the refusal check. python3-otr 2.1.0 cannot reassemble
fragments under Python 3 (it matches a str pattern against bytes); its peer
converts at that seam.

**Sound servers that restart (2026-12-24, since 1.5.0-rc1).** libwebrtc's
PulseAudio module connects once in its life, so `tacky-media/webrtc/src/
audio_watch.cc` replaces the module, for the same call, when
`pulse_guard.cc` sees its connection end; the webrtc README says how.
`test_contract_webrtc_pulse` holds it over a libpulse of the test's own in the
gate; `docker/run.sh sound make test-sound-server` (docker/sound.Dockerfile, a
test-only image) kills and starts a real PulseAudio and a real PipeWire under
calls of both media libraries, never the machine's own. Run it after a change
of the audio device code or a new libwebrtc pin.

**Telegram secret chats (2026-10-25, since 1.1.3).** The user: "Let's
implement telegram secret chats"; then "typing notifications do at first
phase also", stickers and GIFs in the first phase, incoming files fetched
lazily, the offline nudge kept, the gateway's queue unlimited by default.
Three layers again: `tacky-crypto/src/mtproto.rs` (the crate `tacky-mtproto`
since 1.3; `tacky::crypto::mtproto::*`, `tacky::mtproto::*` since 1.3:
the DH checks and agreement, the KDF, seal and open, streaming AES-IGE, the
file fingerprint), `tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl` (`tacky::xmpp::mtproto`: TL
layer 144, peers from 73, sequence numbers with Resend, re-keying, TTL;
no XMPP, its state a dict the caller stores; the emojiSecret table is
there) and `tacky/xmpp/encryption/mtproto/mtproto.tcl`, the chat: the wire is
`https://ns.another.im/mtproto/1` (docs/protocol/mtproto-1.md over
-0.md's iqs), iqs between
the owning device's full JID and the gateway, so nothing reaches an archive,
a carbon or an offline store; a chat's JID is a bare JID of its own at the
gateway, `<peer>+e2e-<id>@D` (version 0's `<peer>@D/e2e-<id>` chats are
not carried over: their state deleted once, cleanup.tcl), so a push, a
notification, a read state and a block are the chat's by bare JID; its row
`kind mtproto`. `client privateChat JID` names the module that keeps a
private chat (`otr`, `mtproto` or ""): message.tcl, chatlist, author,
chatsync, notify and backup ask it instead of `otr isSecretChat`, and
mtproto answers for every `+e2e-` JID of a transport's user (`Claims`), a
chat another device owns too, so nothing is ever sent to one in clear. The
engine's state, the module's bookkeeping (gateway seq, pending sends, each
message's date and TTL) are one blob in `mtproto_chat`, file keys in
`mtproto_file` (storage.tcl, made in place, the main tier); a delivery is
answered after the engine's state and its rows commit in one transaction.
Two choices of the module's own: a message the engine seals again for the
peer's Resend is sent with its `<file/>` again (the gateway uploads anew; a
url it can no longer fetch fails the row), and a re-key of ours unanswered
for a day is aborted (AbortKey, the exchange forgotten, RekeyTimeout).
Browser build: no module (its store is lost on a reload, and with it a
chat's key and counters). `tests/client/test_mtproto.tcl` runs two real
engines through a fake gateway; `tests/integration/test_mtproto_gateway.tcl`
runs one on the rig against a component whose Telegram user is the engine.
The direct mode (secret chats between two XMPP devices, mtproto-direct/0,
1.2.0 to 1.3.0-rc7) is parked to 2.0 (tag park/mls-1.4; the user,
2026-11-29): no handler, no caps feature; a stored chat of it loads ended,
reason `parked` (LoadChats).

**Silent and scheduled messages (2026-10-26, for 1.1.4; scheduled removed in 1.4.0).** The user: "tell
my friend at night ... so I'll send silently" and "set to send after 8
hours", Telegram's native ways for a Telegram contact, a small ejabberd
module for the rest.
Silent is `<silent/>` of `https://ns.another.im/hints/0` (hints-0.md, since 1.4.0 one
namespace with `<no-push/>` and `#sealed-signals`; the old silent/0, push-hint/0
and push/sealed-signals/0 are read until the release after 1.4.0, the old names
in message.tcl OLD_HINTS and outside.tcl SERVER_SIDE): a marker beside the payload,
never inside an envelope (outside.tcl SERVER_SIDE), added by WriteOrFail to
every stanza of a row with `silent` 1, read in Classify off the stanza as
it came; XEP-0334's proposed `<no-notify/>` is read, never written.
Scheduled (`https://ns.another.im/schedule/0`, the module `schedule.tcl`,
the server's `mod_schedule`) was removed in 1.4.0 (the owner, 2026-12-12:
"отложенная отправка нам не нужна. лишнее", KISS): no module, no `-at` on
the sends, no `scheduled_message` table in a new store. An old store's
rows move into the history once at message.tcl's construction
(messagestore `adoptScheduled`): released ones as sent, the rest failed
`delivery` (`upload` with the file's path when one was not up), never sent
on their own; the table is then dropped. schedule-0.md keeps the protocol
as 1.1.4 to 1.3.10 spoke it.

**Albums, captions and richer content (2026-10-26, for 1.1.5).** The
wire API (schema) and the docs/protocol
pages were committed first for the app and tackygram. Albums go in
anotherim-desktop's form in the clear (announcement, per-file source
messages, caption: AlbumAnnouncement, SendAttachTail), the one-message form
only read (the scheduled album's, until 1.4.0); encrypted ones go file by file, the caption
attached to the last (no encrypted album, no grouping marker). Our media
row's caption and sources wait in the row's `attach` dict until its message
is out (a room: its reflection, HandleConfirmation; a connect:
FlushAttachTails). A caption is a row of its own (`attach_to`) folded into
the media row by `attached_ts` (FoldCaption, OnInserted, AttachAuthorOk);
folded rows are hidden by `attached_ts=0` in the page, unread, chat-list
and tail queries and by `get ids`, so every emitter of a row guards an empty
answer and EmitMessagePatch/EmitRetracted redirect a caption to its media
row. Late sources wait in message_patch (kind `sources`, the table rebuilt
in place for its CHECK). The content kinds live in messages/content.tcl
(pure procs), polls.tcl and new chat_message columns (`poll contact
spans`, CONTENT_COLUMNS; 1.1.5-rc1's `dice` stays in its stores, unread:
https://ns.another.im/dice/0 was removed for 1.1.5, a die is the text of its body); `send` and `edit` take an internal `-content`
{nodes columns outside}; a correction carries columns (ParseCorrection) and
`norevision` for a live move or a poll's state. Polls are ProcessOne's
urn:fluux:poll:0 since 1.2.0 (the user, 2026-11-02: "Fluux only";
https://ns.another.im/poll/0 and its poll_vote table are gone): a vote is the voter's
XEP-0444 reaction set, tallied at read time by poll_view over
messagestore reactionSets (Fluux's §7, last option on a single-answer
poll); a <poll-closed/> is a row of its own whose poll column `closes` the
poll, checked against it in polls OnStored/Verify (AttachAuthorOk, title,
emojis) when either is stored, the poll asked of the archive by the
{urn:xmpp:mam:2}ids field (mam query -ids, message/pages.tcl `storeFetched`) while it
is missing (docs/protocol/poll-fluux-0.md). Service messages are notice
rows taken only from the chat's own JID. XEP-0394 marks share the spans
column and are drawn by styling::marked_blocks. https://ns.another.im/hints/0's
`<no-push/>` (anotherim-server's mod_apush) goes beside the envelope.
Suites: test_album.tcl, test_caption.tcl, test_content.tcl, test_polls.tcl.

**Matrix end-to-end encryption (2026-10-25, since 1.2.0).** The user: "let's
start the Matrix plan which involves fork of mod_matrix_gw, olm/megolm rust
library include", then "just go" (every recommendation of the design taken:
DMs and rooms together, own devices verified through the OMEMO device link
and sealed seeds, new DMs encrypted, keys shared with unverified devices as
Element does, no key backup in v1, text, replies, edits and redactions only).
Three layers: `tacky-olm` (`tacky::olm`, above), `tacky/xmpp/encryption/olm/olm-protocol.tcl`
(`tacky::xmpp::matrix`: its own typed JSON reader and canonical writer --
a value keeps its JSON type, which signatures need --, signing, device keys,
cross-signing from three Ed25519 seeds, the Olm and Megolm payload checks,
the SAS machine for both roles and both transports; no XMPP, no clock) and
`tacky/xmpp/encryption/olm/matrix.tcl`, the chats: since 1.3.0 the wire is
`https://ns.another.im/megolm/0` (docs/protocol/megolm-0.md; matrix-e2e/0 is
retired, neither spoken nor read since 1.3.0-rc9, megolm-0 §11), with
`tacky/xmpp/encryption/olm/megolm-rules.tcl` (`tacky::xmpp::megolm`, the rules that need no
XMPP: the user id of a JID, the computed device id, items, the OMEMO
binding's bytes). It needs no
gateway: the device's keys are items of the account's open PEP node,
to-device messages go to the bare JID (carbons, the archive), one-time
keys by the account's claim service (the server, or the lowest JID with
`megolm/0#claim` among its disco#items: `ChooseClaim`; a claimer finds a
peer's the same way, `ClaimListed`), a live claim or the fallback key, and Megolm
runs in 1:1 chats, members-only non-anonymous rooms and MUX Megolm
channels. A gateway whose disco#info has the feature and `gateway/matrix`
only translates (megolm-0 §10): nothing is registered with it. The rig
suites are tests/integration/test_megolm_*.tcl (tools/rig-megolm.sh runs
them with the gateway and MUX suites on one server start). Unlike OTR and
MTProto a Matrix chat is no private chat (`client privateChat` answers ""):
room events ride on messages, so carbons and the archive serve our other
devices, which get every room key. The opened event becomes an ordinary
plaintext node (`matrix_decrypted`, its event id as origin-id) handed to
message.tcl from the message chain (before OMEMO), from muc.tcl's room path
and from Classify for the archive, so replies, XEP-0308 corrections and
dedup are the store's own; omemo.tcl leaves such a node alone. A missing
room key makes a placeholder (`unreadable` `matrix_key`, the event kept in
raw_xml) decrypted in place by `messagestore matrixOpened` when the key
comes; nothing is deleted (redactions retract). A Matrix event id is never
taken for a duplicate by content (messagestore IsDuplicate). State is
module_state rows of module `matrix` (the main tier), loaded at start and
written through; gateway items are stored before their iq is answered and
worked through at once. The cross-signing seeds and the verified users are
two pte_seal lists (`https://ns.another.im/matrix-secrets/0`,
`https://ns.another.im/matrix-verified/0`, `-signer verified`) instead of the design's
one node with two items: the list machinery is what pte_seal offers. Inert
without `tacky::olm` (a build with `WITH_OLM=0`). `tests/client/test_matrix.tcl`
runs two devices against a fake gateway whose Matrix user is scripted over
`tacky::olm` and the protocol package; `test_matrix_protocol.tcl` holds the
libolm vectors (which caught the SAS emoji read six bits low);
`tests/client/matrix_olm_standin.tcl` stands in for `tacky::olm` when no
binding loads. Files (phase 2, the same day: "Please let the two Fable in
parallel implement calls 1:1 and media in mod_matrix_gw and its support in
libtacky"): Matrix's EncryptedFile, encrypted on the device
(`encrypt_file`, AES-256-CTR by `tacky::crypto::aes_ctr`), the ciphertext
uploaded to the account's own XEP-0363 store as plain bytes and named by an
mxc the gateway mints (`<media-id/>`), the key inside the Megolm event; a
received file is a XEP-0447 share whose `mxc://` url carries the key in its
fragment (redacted from logs like aesgcm's) and which file.tcl resolves
through the module (`<media-fetch/>`: the gateway re-hosts a remote file on
the store once), checks and decrypts (matrix `OpenFile`), and keeps at
rest as the attachment mode says, as a secret chat's file (`KeepOpened`;
`is_mxc_keyed_url` in Settle, Seal and the sweep, and before sealing a file
with no key row `mxc_plain` checks the bytes are the plaintext: CTR under
the url's key gives the hash the url names). The gateway holds no key; the
upload store holds ciphertext. An album in an encrypted Matrix chat is
each file its own event; since 1.3.0 a caption is Matrix's own (MSC2530:
the file event's `body` beside its `filename`, the row's body here, the
album's on its last file; until 1.2 SendFile sent a `-caption` as a text
of its own after the file), and a received `body` beside a `filename` that
differs is the row's caption. Since 1.3.0 (lane MXC of r13): on by
default (`olm_enabled` unset is 1, nothing advertised or
registered until a gateway is found, `matrix Advertised`; after the Fable
review of r13, H3, the gateway is the server's first listed one
(`ChooseGateway`, the services walk's `ServerGw`), a roster transport only
when that walk listed none, and `A gw` once registered never moves by
itself); forwards,
`m.location` and `m.sticker` are carried; and a reaction is taken back from
any device. For that last the least new wire was chosen: the gateway's
existing `<sent/>` goes to every device of the account bound to it, not
the sender's alone (a server's carbon cannot be annotated by a gateway
that is a separate service, and it is made before the event id exists);
a device keeps another device's reaction under its carbon's XMPP id until
that `<sent/>` (or an `<event-id/>` asked at take-back) names its event
id (matrix OwnEventId, KnowOwnEvent). The four branches came onto develop for
1.2.0 (2026-11-02), 274 commits late; what they said was "since 1.1.3"
never shipped.

**Matrix 1:1 calls (2026-10-25, phase 2, since 1.2.0).** The user: "Please
let the two Fable in parallel implement calls 1:1 and media in
mod_matrix_gw and its support in libtacky". A call with a Matrix user is
`tacky_calls`'s call -- the same record, states, methods and events, so a
host's call screen needs nothing new -- with the Matrix VoIP module's room
events (spec v1.19, `m.call.*` version 1) as its signalling.
A device off the stream when a call came (its app killed, a session not
resumed) never gets the propose live; the push alone rang it. The account
walk's pages (message.tcl ArchivedCalls, from OnPeek and OnCatchup) and the
call tier's (client.tcl OnCallInboxWalk) go through `calls
ObserveArchive`: a propose younger than a ring (RingMs, the `offer_timeout`
setting) that the archive
shows taken or declined by a sibling, finished or retracted to us ends at
once with `<Ended>` (other_device or missed) and its row, never rung; one
still open rings for what is left of the ring (ArmRingTimer's remainder).
`Settled` keeps the sids Finish ended for two rings, so no propose for them
rings again (a resent queue, the archive).
`calls.tcl` has one seam ("The signalling seam", a driver per call since
1.5.0): a module registers a driver (`calls AddDriver NAME CMD LABEL`), a
call's `driver` names it ("" for the stream), and every JMI message and
Jingle iq of a call leaves through `SendJmi`/`SendJingle`, a driven call's
to its driver: `tacky/xmpp/networks/matrix/matrixcall.tcl` (`tacky_matrixcall`,
owned by the matrix module) for a Matrix chat, `deltachatcall.tcl` for a
mail contact (deltachat.tcl Open hands it every mail whose protected
Chat-Content is call, call-accepted or call-ended; it keeps `call/<id>` in
the chatmail module's store, rings by the signed Date held against the
arrival, holds a start that did not come live until `message Quiet` is
over, and leaves its gateways as `sealed` in the call tier's hints, where
there is no driver and a propose in the clear from them is ignored;
`tests/client/test_chatmail_calls.tcl`). A driver feeds synthesized JMI
and Jingle back through `OnMessage`/`OnJingleIq` marked `driver_call` with
its name (no ack or error on the wire for them); a description the driver feeds carries
the peer's SDP as it came (`remote_sdp`), applied after the Jingle checks,
and our own SDP (`local_sdp`) goes out as the backend made it, because
jinglesdp's rendering has no `a=msid`. Our propose is proceeded at once
(Matrix rings with the offer); `OnSetupTimeout` makes an unanswered
Matrix invite `unanswered` (hangup `invite_timeout`); `ForeignEnd` ends a
call answered elsewhere. The events ride the chat's queue (`matrix
SendEvent`: Megolm in an encrypted DM, the plain `<event/>` otherwise) and
come back from `Open`/`Plaintext` (`CallEvent`, never from the archive or
a decryption in place); the message chain opens a Matrix event before
`calls OnMessage`. Discovery adds one feature to the wire,
`https://ns.another.im/megolm/0#calls` (`matrix Callable`, chatlist's `callable`);
the peer's MXID is read off the chat's JID when the room is not known yet.
Since 1.5.0 that is an encrypted DM's call. In a DM that is not
encrypted a call is ordinary XEP-0353 and Jingle, the gateway translating:
`matrix CallWay` decides per call, as `start` places it, after the chat's
`<room-info/>` where the encryption is not known or not fresh (a chat not
begun counts as encrypted, as its first message would make it). The plain
events are left for a gateway that announces `#calls` while the contact's
disco#info has no XEP-0353. The call's `matrix` field is the one truth: a
call takes only its own kind of signalling (`OtherWay`: an iq on the stream
never moves a call of the events), a `<propose/>` on the stream in a chat
known encrypted is dropped, and `ShipDescription` opens no Jingle session in
a chat encrypted since the propose. `matrix Callable` asks one user of a
gateway, in an unencrypted DM, for the rows of all.
What is not mapped: Element Call / MatrixRTC, calls in rooms, DTMF,
transfer, screen share, a direction-only `m.call.negotiate` (read as hold,
not answered); the call tier cannot open a Matrix event (no matrix module,
the store shut), so a Matrix invite on a sleeping phone rings when the full
client replays the call inbox. Unit suite
`tests/client/test_matrix_calls.tcl` on the matrix fixture
(`tests/client/matrix_fixture.tcl`, shared with test_matrix.tcl) and
`tacky::mockmedia`; the rig scenario in
`tests/integration/test_matrix_gateway.tcl`.

**Matrix key backup (2026-11-17, since 1.3.0, WIP).** The design's 3.6
had none in v1; the r13 brief: the device side of
`m.megolm_backup.v1.curve25519-aes-sha2` and the wire to a gateway that
proxies the homeserver's `/room_keys` (docs/protocol/matrix-e2e-0.md, "Key
backup", since 1.3.0 under megolm/0, §10; the gateway half is
anotherim-server's). Decided: **on by default
while Matrix E2EE is on**, as Element has it, with no setting of its own:
the first cross-signed device that finds no backup, once it has read the
account's secrets list, makes one, and its private key travels to the
account's verified devices inside the matrix-secrets item (a `<backup/>`
child beside the seeds, the item's stamp the newer of the two), never to a
device blind trust takes; the recovery key is shown only when the host asks
(`backup_recovery_key`). A device never replaces a backup whose key it does
not hold unless the user says so (`backup_enable`); `backup_disable` deletes
the version and seals "off" so no other device makes one. The module is
`tacky/xmpp/networks/matrix/matrixbackup.tcl` (`tacky_matrixbackup`, a component of
the matrix module as the call driver is, its own module_state rows of module
`matrixbackup`, outside backup.tcl's whitelist); matrix.tcl hands it every
session stored (`Noted`, from OnRoomKey and Outbound) and every placeholder
asked for (`Wanted`, from MaybeRequest), and a session restored goes back
through `OnRoomKey ... 1 1`, the forwarded path with its session-id check: a
session_data is not authenticated (the scheme's MAC covers nothing, the
spec's flaw), so that check, not the MAC, keeps a planted one from opening
another sender's events. Decided after the Fable review of r13 (H1, M6): a
restored session is a backup's copy (`backup 1` on the record), bound to no
device whatever keys it claims, its rows `sender_fp backup` and
`untrusted_sender` (Element's "authenticity cannot be guaranteed"); it never
replaces a record that came over Olm or from a verified forward, another
backup copy only at a lower first index of its own handle, and any real key
replaces it; it is not forwarded to our own devices (withheld
`m.unavailable`), which would take it as a verified device's. A correction
of such a row is not held to a sender_fp. The crypto is `tacky::olm backup` (vodozemac's
`pk_encryption`, which needs its `insecure-pk-encryption` feature and with
it libolm-compat in the library; the ABI calls none of libolm-compat's
importers). `tests/client/test_matrix_backup.tcl` on the matrix fixture,
whose gateway answers `<backup/>` feature-not-implemented unless a suite
turns `::mxg::BackupOn` on; `tests/integration/test_matrix_key_backup.tcl`
on the rigs.

**MLS (removed in 1.3.0, parked for 2.0).** MLS for rooms (mls/0) and MUX
channels (mls/1), tacky-mls over OpenMLS, came with 1.3.0-beta and was
removed before the final by the owner's ruling of 2026-11-29: the tag
`park/mls-1.4` (develop 09a7f683) holds it whole, and the removal is one
commit (code, build, tests) plus one for the docs, so 1.4 brings it back
with `git revert`. `TACKY_PROTOCOL_MLS` (0x40) stays reserved and is never
reused. `WITH_MLS=0` is still accepted, `WITH_MLS=1` stops the build. What
a 1.3 beta stored is mapped: `encryption` `mls` rows stay readable (the
transfer and relay allow-lists keep the value); an `mls` row still pending
fails `encrypt` rather than going in the clear; the module's module_state
rows are dropped at the store's open; a voice channel's `mls` pin reads as
pairwise; the account's key-package node (https://ns.another.im/mls/0) is
deleted once (pubsub DropMlsNode). A MUX channel whose `requires` names
mls/1 has no XEP-0045 face and is refused feature-not-implemented.

**Delta Chat (back in 1.5.0, off by default).** The device side of Delta
Chat through the domain's mail gateway (https://ns.another.im/mail/0): the
module `chatmail`, the package `tacky::xmpp::chatmail` (MIME, Autocrypt,
SecureJoin, groups; no XMPP, a gateway uses it too), docs/protocol/mail-0.md.
It was in the 1.3 betas and parked (tag `park/mls-1.4`). What to know:
- Three switches: the build's (`WITH_CHATMAIL`, needs `WITH_OPENPGP`; no
  crate or binding, `tacky::chatmail` is an empty package that says it is
  built), the account's (`chatmail_enabled`, off), and none in the core:
  client.tcl's table `OPTIONAL` makes and destroys the module as the
  setting says (and the modules it needs, `ox`), so off is no object.
- message.tcl does not name it. A module that carries chats its own way
  enrols as a *carrier* (message.tcl "Carriers", the list of what it must
  answer); every verb asks `CarrierOf CHAT`, which raises {MESSAGE
  CARRIER_OFF mod} for a chat once sealed (`MarkCarried`, module_state
  `carried`) whose module is off or does not know it, and client.tcl's
  `write` refuses a <message/> with content to a carried chat that its
  carrier did not make (`Passes`). A new way to send in message.tcl needs
  its CarrierOf line; the `write` net catches a forgotten one.
- A big file of core's is two mails (`Halves`): the first to come is the row,
  the other patches it as a XEP-0447 late source does (`attach-to`; message.tcl
  `ParseLateSources` takes the file and the words of a node with
  `carrier_files`). Joined by signer and chat, never by the metadata, which is
  for showing alone. `half/*` in the module's state is what a restart needs.
- A placeholder that may open later is a node with `carrier_waits` 1, a row
  with unreadable `waiting` whose raw_xml keeps the wire stanza;
  `OpenWaiting CHAT TS NODE` opens it in place as the peek's sealed rows are.
  A node's `carrier_at` says when it is from (`CarrierAt`: only ever earlier,
  by a week at most); the opened row moves there.
- What a mail teaches it teaches once (`Fresh`, by Message-ID) and by its
  signed Date, from the archive as from the stream: do not add a "live only".
- Who may say what of a group: `KnownKey`/`Speaks`. A key first seen in the
  very mail, or one a contact changed to by itself, states nothing; a key
  known by gossip (`keys` in the group's record) speaks in that group alone.
  The outer envelope never decides it: today's Delta Chat names no group there.
- What a group mail of ours states of the list (`GroupState`: To, past
  members, times, keys) others merge, so `times` in the record must be as
  core keeps it: 0 for what nobody said, the later of added and removed
  (`Stamped`), never the moment we heard of it. Where a mail states times
  they alone decide who is in.
- A Message-ID of ours names no group; a receipt's group is the chat our row
  is in (`GroupOfOwn`).
- A person is a key (`who/<FPR>`, `Person`), by what they signed or SecureJoin
  alone: never by a header in the clear, by gossip or by an address in a key's
  list. After `Open` has the signer, `sender` is the contact and `envelope` the
  address the mail came from; only the SecureJoin `asked` goes by the latter.
  `relays/<FPR>` is the newest signed list; an unsigned keyupdate moves that and
  never the key. It says where mail goes only with `who` for that address
  (`Reach`).
- SecureJoin v3 (1:1): the first two steps are mails under a passphrase
  (`SealedStep`), tried with every open join and invite, so only the cheap form
  (`securejoin sealed`); from the inviter's key on it is the classic exchange
  (`InviterAnswered`). Its request names no key: the invite's `asked` has "".
- A verified key changes by `accept_key` and `join -replace_key` alone.
- `Admit` (a carrier's) sees every incoming node before message.tcl reads
  anything of it: clear markers, reactions and timers stop there.
- The gateway is the adversary: nothing of the envelope but the sender,
  which must be the chat's contact. chatmail::decrypt says who signed;
  `step_signer` is for SecureJoin alone (a contact with a new key).
- One hostile mail is bounded in networks/deltachat/mime.tcl over the whole message;
  tests/client/test_chatmail_mime.tcl has the shapes that were slow.
- A 1.3 beta's module_state rows are read again as they are.
- Mail filed while the module was off (the XEP-0380 notice of OpenPGP;
  omemo.tcl SynthesiseUnreadable keeps the `<mail/>` in the row, openpgp.tcl's
  own walk leaves such a row alone) opens in place once the module is on and
  the key here (deltachat.tcl `OpenOld`): per chat at a gateway the archive is
  read again from the oldest notice on (`message FileAgain`: the account's
  own mails, which no notice stands for, and the envelope of a row filed by
  a version before 1.5.0 final), then the notices, oldest first, ten a turn.
  The archive first, because KnownKey asks whether we wrote; 20 pages a chat
  and turn, 200 a session, the notices opened as far as was read and the place
  kept (`oldpos`). A step's error ends the walk (`OldStep`). The store's
  entry `old` is `done` after it; `chatmail::Off` (client.tcl SwitchOptional)
  and a gateway newly found take it away. tests/client/test_chatmail_history.tcl.

**OpenPGP (1.3.0 betas; back in 1.5.0).** XEP-0373 and XEP-0374 came with
1.3.0-beta, went before 1.3.0 (the tag `park/mls-1.4`) and are back by the
owner's ruling of 2026-12-24 ("as nicely modular and optional as OTR and
Megolm"), reshaped:
- A protocol like the others: the crate `tacky-openpgp` (rPGP pinned; it was
  tacky-crypto's feature), the binding `ext/openpgp` (`tacky::openpgp`, was
  `tacky::crypto::openpgp`), `WITH_OPENPGP` (default 0; 1 up to 1.5.0-rc1), the bit
  `TACKY_PROTOCOL_OPENPGP` (0x20) again. tacky-crypto's codes -7 to -11 stay
  reserved. The two forms of the XML are `tacky::xmpp::ox` (`tacky/xmpp/encryption/openpgp/openpgp-protocol.tcl`,
  XEP-0374 and XEP-0027), no session and no store, for a gateway too.
- At run time an *optional module* (client.tcl `OPTIONAL`, module ->
  {protocol setting}): `ox` is made only while the account's
  `openpgp_enabled` is "1" (default off) and destroyed when it is not
  (`SwitchOptional`); a method of it is refused {TACKY MODULE_OFF ox}. Its
  key goes off PEP with it (`ox::Leave`, also run by pubsub at a connect
  with the module off, for a 1.3 beta's leftover).
- rPGP is 0.22.1, not 0.23 (2026-12-24): 0.23 needs pre-release crates.
  Its two advisories (RUSTSEC-2023-0071 in rsa 0.9, RUSTSEC-2026-0620 in
  curve25519-dalek 4.1.3) are in audit.toml with why neither is within
  reach; `test_build.sh` holds every other crate to versions without them
  and tacky-openpgp to no pre-release. Move to 0.23 when its three are out.
- Bounds are in the crate (tacky-openpgp/src/lib.rs header, tests/hostile.rs),
  the fuzz target `openpgp`; module-side: 8 keys read of a list, 32 kept, a
  signer's list asked at most once a minute and only of a contact.
- Sending is message.tcl's one path with a second word for an encryption:
  `encryption` `openpgp`, `Encrypts`, `SealAs`, `sealerOf`; openpgp.tcl answers what
  omemo.tcl answers for an OMEMO 2 envelope alone and raises the same two
  errorcodes (TACKY_OMEMO_NOT_READY, TACKY_OMEMO_TERMINAL). The chat's choice
  is the setting `openpgp.chat.<bare JID>`, read by message.tcl itself, so a
  chat set to OpenPGP fails closed when the module is off or not built.
  A correction or a retraction goes as its message did (`encMode`).
  Every door asks it (`notOpenpgp`), a row written before the choice is
  restamped when it is sent (`stamp`), and `client write` is the last
  gate (`message OpenpgpRefuses`): a new message with content for a contact
  goes through `Sealer` or `groupcall Post`, or it is refused there.
- What was filed as a notice before the key was here opens in place
  (openpgp.tcl `OpenOld`, `message OpenWaiting`), chat by chat, oldest first, the
  contact's keys read first, ten a turn; the envelope is the row's own
  (omemo.tcl keeps it), or, for a row a version before 1.5.0 final filed, the
  archive's. The store's entry `old` names the key all were tried with; another key of
  the account goes over them once more. 4 ms a message
  (2026-12-24). tests/client/test_ox_history.tcl.
- Not done: rooms, syncing the chats' choice and the trust between devices,
  a real server and another client (the rigs), the browser build's figures.

**MatrixRTC calls (2026-11-11, since 1.3.0, WIP).** A call in a Matrix chat is a
*group call* to the host: groupcall.tcl's verbs on a Matrix chat go to
`tacky/xmpp/networks/matrix/matrixrtc.tcl` (`Way` -> `matrixrtc Handles`; the
module's own methods are capitalised, `Start`, `JoinVerb`, `Get`, ... so
check-api reads no wire verb in it), and its events carry `-kind
matrixrtc`, which groupcall's `<State>` builder skips. The wire is
`https://ns.another.im/matrix-rtc/0` (docs/protocol/matrix-rtc-0.md), the gateway
named by `matrix GatewayHas`; the gateway's `<state/>` messages are taken
in the message chain before muc (a room's comes as a bodiless groupchat).
Membership is held in memory per chat (events from `<state/>` and
`<room-state/>`, both generations), never stored; module_state rows
`rtc/<room>/m.call` keep only the delayed leave's id, fired at the next
`<Ready>`. Keys: olmsessions.tcl's `OpenOlm` hands
`io.element.call.encryption_keys` to `matrixrtc OnKey` (so a key in the
clear never arrives), a Megolm ring or decline goes to `OnRoomEvent`. The
native seam is three methods: `Lk` (`tacky::matrixrtc session|cryptor|
policy ...`), `WsConnect` (`tacky::core::net::ws::connect URL
-timeout -command -event`, callbacks `CB H DICT`; only the socket the
session holds is listened to, `close` ends it) and `Media` (`tacky::media`);
the JWT POST is the namespace variable `HttpPost` (tacky::http, public
addresses unless `matrix_rtc_private_focus`, no redirect, 10 s, 16 KiB).
The frames go through `tacky::media::e2ee` on every backend: `open` at the
JoinResponse (`-self` our SFU identity, `-cryptor` the adapter
`matrixrtc::Cryptor` over our `tacky::matrixrtc cryptor`, `-emit` for the
page), `bind` of our tracks (send) and of each subscribed track whose
participant has a live membership (recv; any other track is not played),
`set_key`/`use_key` from the policy and OnKey (keys before the
JoinResponse wait in `pending_keys`), `close` in Teardown before the pcs
close. A subscribed track whose participant is not known yet (before the
SFU's ParticipantUpdate or the member's Matrix membership) is held,
`HOLD_MAX` 32 for `HOLD_MS` 10 s, and played once both are there
(`RetryHeld` on each update, membership and tick); a LiveKit participant
unsubscribed for having no membership is subscribed again when its
membership comes (`Resubscribe`). Frame health: the host's and the page's
cryptors report `frameCryptorState`; in transform mode the tick polls our
cryptor's `events` (undecryptable -> decryptionFailed, decryptable ->
ok) and a bound track whose participant's key has not come in
`KEY_WAIT_MS` is missingKey, a key coming back makes it ok; on a participant gone bad (`OnFrameState`) our
current key is sent to that member's device again, once in `RESEND_MS`
(MatrixRTC has no key request message). Both pcs prefer VP8 and Opus
(`CODECS`, setCodecPreference; the datachannel backend refuses, the host
and the page choose their own). The SFU's socket and the JWT POST take the
account's way out (`Net`: the client's `-proxy` route, the first `-tls-ca`
anchor file, `-tls-overrides`); with a route the POST goes through it and
is not public-only (that check would dial around it), and calls are
refused under a route anyway (calls Blocked), a route arriving during a
call leaving it (groupcall `LeaveAll` -> `matrixrtc LeaveAll`). `open` answering "" is the `no-e2ee` Warning. The adapter maps our
identity to the crate's own ring (participant ""), ignores `-sid` on
`connect_url` (the session resumes with its own), and releases every
`transform` context at `close`, after the driver cleared the hooks. The
pcs' sids are `<chat>#sub` and `<chat>#pub`; calls.tcl's RemotePc asks
`matrixrtc RemotePc` for the page's reports. tests/client/test_matrixrtc.tcl
stubs the native parts in the real shapes over the matrix fixture, whose
gateway it extends with this extension's iqs; test_matrixrtc_frames.tcl
runs the real cryptor through the webrtc backend's hook end to end.
MSC4310 decline (2026-11-17): `org.matrix.msc4310.rtc.decline` with
`m.relates_to` an m.reference to the ring (js-sdk's IRTCDeclineContent),
sent in the clear through `<send/>` as our ring is, with no
`msc4354_sticky_key` (the gateway sends no sticky event in 1.3.0); the
ring's event id rides in the invite row's dict (`ring`), ours in the
session (`ring_id`, from `<sent/>`). A DM peer's decline of our ring
ends our call with reason `declined` (call row declined, outgoing), a
room member's only marks them (`declined` in the state).
Legacy and MatrixRTC calls crossing in one DM (2026-11-17, replacing the
design's "the newer wins"): the first one rings and the second is turned
away (`matrixrtc Crossing`/`Busy`, `matrixcall Invited`/`LiveIn`/
`BusyReject`): a legacy invite meeting an RTC call (ours or a ring here)
is answered `m.call.hangup user_busy` unrung, an RTC ring meeting a
legacy call is declined (MSC4310); our unanswered legacy invite gives way
to the peer's RTC ring, which is joined, since Element X speaks nothing
else. Each says `groupcall <Warning> -code call-crossed`.
MatrixRTC screen sharing (2026-11-17): LiveKit's alone (AddTrackRequest
`source` screen_share on the publisher's track `screen`, cid = msid track
id), no Matrix event. tacky-media's native backends have one video sender
per pc (`tacky_media_attach_video_sender`'s second call a no-op) and no
track removal, and their C++ is not this lane's: on webrtc the screen
device goes on the publisher's only sender, so only in a call joined
without the camera (AddCamera refused after), and off is the track muted
at the SFU with the device switched back (calls.tcl's way of releasing a
screen). The page gets `<MediaAddScreen>`/`<MediaRemoveScreen>`
(media_remote AddTrack/RemoveTrack of `screen` on an open SFU publisher);
the host app is refused, as for the camera (livekit AddsTracks).
A participant's screen is the ParticipantUpdate track with source 3,
unmuted (`TheirScreen`); its video goes to the state's `screen`, found
through the subscriber offer's msid track sid (`MsidTrack`).
Camera and screen together (issue #101, 2026-12-24, 1.5.0-rc1):
tacky-media ABI 1.10 gives webrtc a screen track of its own beside the
camera's (`tacky_media_add_screen_track`, `tacky_media_remove_track`,
capability `screenTrack`, declared with `screenCapture`: desktop Linux).
Where it is declared livekit.tcl's SetScreenShare takes the page's path
on webrtc too (addTrack `-source screen`, removeTrack, the state's
`own 1`; `native 1` is the old one-sender way, kept for a library without
the track), the screen's self-view is the state's `screen_preview`, and
`calls status` says `screen_with_camera` for a host to read. The
publisher's offers go one at a time (`PubOffer`, `pub_next`,
PUB_WAIT_MS): a second sender made the overlap of two unanswered offers
a real fault. In a one-to-one Jingle call and a Muji leg since beta3
(calls.tcl "Two videos", docs/protocol/jingle-two-videos-0.md): the camera
keeps `vtrack`, `vsend`, `vsource`, the screen beside it has `share*` and
`peer_screen*`, and a content of `screen` us|peer is left out of
everything that asks about the camera (ContentsOf, ContentAllows,
VideoSenders, CategoryField). It is off until the host says `twoVideos` in
-media-sfu-caps (the capability of that name): a host that does not show
the second picture must not announce it. `two` is the peer's word (its caps,
or a disco#info per call), never a guess. ScreenStop is the only way out and takes the track
off first. What finds the pc busy waits in RenegNext, and so does every new
line while the media path is broken (PathDown): libwebrtc never sends on one
made then, with no word about it. libwebrtc's AddTrack
reuses a line that never sent, so a screen is added with AddTransceiver
(video.cc AddOwnLine), and with two videos on a camera too, on a pc that has
such a line (addTrack -own-line 1).

**The LiveKit engine (2026-11-22).** The SFU half of a call
(WebSocket, session, pcs, tracks, mute, camera, screen share, deafening,
speakers, the subscription gate, `<State>`) is `tacky/xmpp/calls/livekit.tcl`,
a snit macro (`livekit_engine NS`) that matrixrtc.tcl and muxvoice.tcl each
expand, keeping their own `Sess` and constants (NS) and answering its hooks
(`Live`, `SelfKey`, `PeerJid`, `LeftMember`, `JoinE2ee`, `SessJoined`,
`SessPeers`, `TickHook`, `LeaveSignal`, `LeaveDone`, `GetKeys`, `StateExtra`, ...,
listed in its header). It sorts before both module files, so it is defined
first. A MUX voice channel uses it through `tacky::livekit` alone, so a
`WITH_MATRIXRTC=0` build keeps voice channels.

**A LiveKit call's media connections are watched from the join on
(2027-01-01, #208).** livekit.tcl MediaWatch, one outage in Sess `media`,
kept over a resume and a rejoin so that they end. A leg counts only once it
has something to connect with: the native session holds the offer of a
listener who may publish nothing (session.rs release_offer), so that
publisher never connects and is not down; the SFU's word that it took a
track or an offer (PubWent) is what starts its watch. The subscriber of an
empty channel does connect (LiveKit offers its data channels at once). Live:
tests/integration/test_mux_voice_blocked.tcl, in a pod (with_pod.sh), its
head says how.

**Media (2026-10-07).** The former another-rtc repository is folded back in
as `tacky-media`: two implementations of one C ABI,
`tacky_media.h`. `webrtc` is `libtackymedia_webrtc.so` over a prebuilt
libwebrtc, opened by path; `datachannel` is libtackymedia over
libdatachannel, rtc-ma (audio) and rtc-mv (video). One per build
(`MEDIA_BACKEND`); `ext/media` binds the header once for both. The
old names (another-rtc, fartc) are read as aliases for one release only.
libdatachannel's ICE URL parser cannot read bracketed IPv6; the fix is a
local patch under `tacky-media/patches/`, with no upstream PR (the
user's ruling). Re-check it when the submodule pin moves.
ABI 1.6 (2026-11-11, for MatrixRTC): `tacky_media_set_frame_transform`
(a native function and context, handed from one binding to another as two
integers: `tacky::media setFrameTransform PC -fn F -ctx C`, never a Tcl
callback), `multiReceive`, `recvonlyOffer`, `sendonly` and
`tacky_media_set_codec_preference`, webrtc only; datachannel answers
UNSUPPORTED (its share is a later lane). The webrtc contract suite plays an
SFU's several video lines with the test hook `tacky_media_test_add_video`;
`ext/media/tests/toyxform.c` is the toy transform the binding's suite uses.

**Frame E2EE on host and remote (2026-11-11, the user: "add ios and
browser e2ee to 1.3").** An SFU call keyed by the library (LiveKit's frame
format, MatrixRTC) runs on the app's or the page's WebRTC too. Two
capabilities, announced by the host with `-media-frame-e2ee` (tacky_type;
`-frame-e2ee` to the backend's open): `frameTransform`, the backend calls a
C function per encoded frame (tacky-media's frame transform ABI 1.6, the
same verb `setFrameTransform` a native backend takes; keys never leave
the library), and `frameCryptor`, the host's own LiveKit-format cryptor
fed keys through key ring verbs (`openKeyRing`, `setFrameKey`,
`setFrameKeyIndex`, `ratchetFrameKey`, `setSifTrailer`, `closeKeyRing`,
`setFrameCryptor`; state back as `frameCryptorState`). On the host they
are `<HostCommand>` ops; on the page `calls <MediaKeyRingOpen>`,
`<MediaFrameKey>`, `<MediaFrameKeyIndex>`, `<MediaFrameRatchet>`,
`<MediaSifTrailer>`, `<MediaKeyRingClose>`, `<MediaFrameCryptor>`,
`<MediaFrameTransform>` with `calls frame_state` back (found by sid in
media_remote.tcl, so any module's pc reports). `tacky::media::e2ee`
(media_e2ee.tcl) is the one API a call module uses: it picks transform
(given the library's cryptor as `-cryptor`) over cryptor, answers "" for
neither (the caller warns and refuses an encrypted call), feeds keys and
bindings, and reports a participant's frames going bad and back once each
(`-on-state`, for the key policy to ask again). On the host the transform's
context outlives the hook (since 1.3.5, audit M3 of 2026-12-07): a hook
taken off (setFrameTransform 0, a replacement, closePeer) owes a
`host_event` `frameTransformOff`, and the cryptor's close waits for every
one owed (media_host.tcl WhenUnhooked; counted per pc, so a pc named
again by the next call is not freed by the last call's answer). Research of 2026-11-11:
stock WebRTC builds for iOS (stasel, Google's ObjC SDK) have neither; LiveKit's `LiveKitWebRTC`
xcframework (MIT, LKRTC* classes) has `LKRTCFrameCryptor`, which needs HKDF
and keyRingSize 256 passed (its defaults PBKDF2 and 16 do not interoperate),
so iOS runs `cryptor`; browsers run `cryptor` over livekit-client's e2ee
worker (Apache-2.0, fed raw keys without a Room; RTCRtpScriptTransform in
Chromium 141, Firefox 117, Safari 15.4; WebKitGTK has no WebRTC at all).
`transform` on the page: the browser build carries tacky-livekit and
`tacky_wasm_frame_transform(fn, ctx, direction, track, kind, codec, keyframe,
ssrc, rtp_ts, in, in_len, out, out_cap)` (ext/livekit, `__EMSCRIPTEN__`),
which the page's RTCRtpScriptTransform glue calls per frame with the
`<MediaFrameTransform>` integers; it answers the new length, -2 pass or -1
drop. Without sockets (`-transfer memory`) the JWT POST goes through the
host's transfer (matrixrtc.tcl `HttpPostHost`: a redirect or an answer over
16 KiB refused after the fact, the public-address rule the URL check's
alone), and the SFU's WebSocket is the page's (core::net::ws browser).
Unit suite `tests/client/test_media_frame_e2ee.tcl`.
SFU legs (lane F13, 2026-11-11): `createPeer -sfu publisher|subscriber`
reaches the app as createPeer's `sfu` and the page as `<MediaOpen> -sfu`
(the publisher sends our media only, the subscriber adds none and only
receives); the native backends ignore it. The app and the page announce `multiReceive`, `recvonlyOffer`
and `sendonly` with tacky_type's `-media-sfu-caps` (`-sfu-caps` to the
backend's open); unsaid they are 0 as before. matrixrtc.tcl's publisher
attaches the microphone and camera (its `Publish`, as calls.tcl's
AttachMedia/AttachVideoSender: preferred devices, the camera off before
it is attached when set_video said so while joining, so that a backend in
this process opens none), set_video also mutes our video
track at the SFU once TrackPublished gave its sid, the subscriber's
`videoChannel` fills `participants[].stream` (the publisher's preview fills
`preview`), and the JoinResponse's RTCIceServer dicts become the
stun:/turn: URLs every backend takes (credentials percent-encoded into a
TURN URL; media_remote.tcl splits them out again for the page). Before
that a non-empty `ice_servers` failed createPeer on every backend.
Grid follow-ups (lane L13, 2026-11-11, since 1.3.0). Speaking indicator:
`groupcall <AudioLevels> -jid -self -levels {nick jid level}...` (0..1
linear, `%.2f`, only when changed). Muji: groupcall's LevelTick polls
each leg's `calls AudioLevel` (= `tacky::media audioLevel pc`) every
LEVEL_MS 250 while StateX($room) exists. `audioLevel` is the native
backends' `rtc stats` audioLevelSent/Received (tacky_media_stats ABI 1.6
`audio_level_sent`/`_received`: webrtc from RTCAudioSourceStats and the
loudest audio RTCInboundRtpStreamStats, datachannel -1; the binding
passes a 1.4 library the 1.4 size), else the last `audioLevel` pc event a
host (`media host_event`) or the page (`calls audio_level`) reported,
which media.tcl's emit keeps and swallows. MatrixRTC: LiveKit's
SpeakersChanged (`Speakers`, per mille, only changes) kept per SFU sid
and said through SayLevels at most once per LEVEL_MS; not the media
layer, since the subscriber pc's stats mix every participant. Mute:
LegX's audio_muted/video_muted from calls `<PeerState>` (XEP-0167), and
matrixrtc's `mutes` from ParticipantUpdate track `muted`, both in the
State rows. Page subscriber tracks: `calls media_track` ->
media_remote's `track` report; without the `videoChannel` capability
PlayTrack sets the stream to the page's track id. Camera mid-call:
matrixrtc AddCamera (needs `renegotiate`: webrtc and the page; the page
gets `<MediaAddVideo>` from media_remote's AddTrack on an opened SFU
publisher; the host backend warns, `renegotiate` or not: livekit
AddsTracks). The host app's `renegotiate` (2026-12-15, `open -renegotiate
1`, tacky_type's `-media-renegotiate`) is the app's own offers and its
answers to the peer's, the Jingle path the page takes (calls.tcl
"Renegotiation", autoAnswer 0 as for its first answer); Tacky never adds
a track to the app's pc that is up, nor takes one off. Since
1.3.0-rc9 a Muji leg renegotiates as a 1:1 call does (calls
"Renegotiation"); a Matrix call does not (RenegBlocked); a gateway's
renegotiates as any peer's.

**The direct start (2026-12-24, since 1.5.0, issue #133).** `callable` does
not ask for `urn:xmpp:jingle-message:0`. A call still opens with the
`<propose/>`; only where no device of the contact announces XEP-0353 and
nothing answers for `DIRECT_START_MS` does the session-initiate go to the
best device (calls.tcl "The direct start", tests/client/test_calls_direct.tcl).
Until its accept the call is `proposed` with `direct` 1 and its peer latched:
a path that ends or moves such a call goes through `DropDirect`, which makes
it a plain proposed call again, or ends in Finish, which retracts the propose
instead of sending a finish. It goes unsealed, so it must not be a way to
downgrade a call: `DirectForbidden` rules it out for a contact whose calls
were sealed before or with a verified device. An error to the
session-initiate (since 1.5) moves the call to the next such device, waits
for one that rang or is asked by the `<propose/>` alone, and with none left
(`DirectOthers`) fails it there and then; a device that ends the session with
a session-terminate for a fault is still waited past, until the ring runs out.

**Jingle has no place for an fmtp without names (2026-12-26, since 1.5, issue
#133).** XEP-0167's schema requires `name` and `value` of a `<parameter/>`,
and Psi (iris, jingle-rtp-description.cpp) answers the whole session
bad-request for one that lacks either. `FmtpToParams` so leaves out an fmtp
that is no list of pairs, as Conversations and Movim do, and gives a bare flag
an empty value. libwebrtc uses audio RED only where both sides have its
`111/111`: `RedFmtps` puts it back on reading. A peer that does not (libtacky
before 1.5, Conversations) goes on with plain Opus.

**Tools and docs (2026-10-07).** `tools/` is the minimum in use:
`api/api.py` (check, gen, format, handbook) with `tcl.py` (the Tcl reader
and `methods.tcl`), `docs.py` (the handbook), `tclref.py` (its Tcl
reference, from the package file headers: the package table, the static
parse of the public commands, the header check) and `bindings.py` (TS,
Swift, Rust);
`stats.py` (the README's figures, docs/tests.md's tables, REPORT.md); `doap.py`; `cov-union.py`;
`check-core-header.py`. There are no tests of the tools: check-api and the
`--check` modes are the guard, and `make test-api-rust` (in floor-test) for
the Rust bindings, compiled and driven by tools/api/rust's tests. `docs/` is for people: short sections,
lists, examples, no cross-links and no asides. Dense detail lives here.
README stats: one group of rows per component, alphabetical, one row per
language (`COMPONENTS` in stats.py); the total row splits code by language
(Tcl, C/C++, Rust, `TOTAL_LANGS`) and leaves *everything else* out.

**One tree under `tacky::*` (2026-10-07).** The Tcl tree was renamed in one
pass; internal identifiers (the `tacky_*` snit types, the `::xmpp::client::`
namespace, proc names, State keys) and package versions did not change. The
tree itself, lib/ until then, is tacky/ since the evening of that day (the
user's ruling: it holds the whole `tacky::` namespace), so the new names
below are under tacky/; the zipfs image keeps the name lib/ inside the
archive (embed/tclimage.tcl). The
old names, each used until that date, and the new: lib/backend/session/
(`tacky::session`) is tacky/xmpp/session/ (`tacky::xmpp::session`, package and
namespace); lib/backend/ (backend.tcl, redact.tcl, modules/; package `backend`) is
tacky/xmpp/client/ (client.tcl, redact.tcl; `tacky::xmpp::client`), its modules
tacky/xmpp/ (tacky/xmpp/client/modules/ until the shared-modules work of
2026-10-07);
the package `xmpp` is `tacky::xmpp`; tests/backend/ and tests/tacky_integration/
are tests/client/ and tests/integration/. tacky/xmpp/pkgIndex.tcl registers
`tacky::xmpp` and its three subpackages, since pkgUnknown looks only one
level below tacky/. lib/http/client.tcl (`tacky::http`, `::tacky::http::*`,
handles httpN) became tacky/https (`tacky::https`: https.tcl sourcing
client.tcl, the engine; `::tacky::https::*`, handles httpsN; plus the
one-call verbs get, post, put and cancel by id over one shared handle), its
suite tests/client/test_https.tcl -- renamed the same day to tacky/net
(`tacky::net`, the library's network protocols, https being the only one so
far; commands `::tacky::net::https::*`), then, still that day, folded into
the C extension's own namespace as `tacky::core::net` (tacky/core/net/,
net.tcl sourcing http.tcl; net/ cannot carry its own pkgIndex.tcl for the
one-level-below rule above, so tacky/core/pkgIndex.tcl registers it too, as
it does the wire, storage and keyring packages): the engine's commands
became `::tacky::core::net::http::*`, and https became just http dialed
over the C extension's own `tacky::core::net::socket::connect` and wrapped
in TLS by its `tacky::core::net::tls::import` (pluggable, the handle's
`-tls`) rather than a plain Tcl `socket -async`; the suite kept its name,
test_https.tcl. HTTP then leaves `tacky::core::net` again, for a Tcl
library of its own, `tacky::http` (`tacky/http/`) -- the name
`lib/http/client.tcl` held at the very start of this chain -- speaking
HTTP/1.1 over `tacky::core::net::socket` with TLS still plugged in by
`tacky::core::net::tls::import` by default. Unlike every rename before it,
this one is a rewrite for readability, documentation and tests, not a
plain move: `tacky::core::net::http` (`tacky/core/net/http.tcl`) was the
reference for behaviour, and test_https.tcl stayed the conformance suite
(99 cases, unchanged but for names), and `tacky::core::net` keeps only `socket` and
`tls` from here on. See `tacky/http/README.md`. The package `tackywire`
(lib/wire/tackywire.tcl) is `tacky::wire` (tacky/wire/wire.tcl); `tackymedia`
and `tackymedia::native`, `::host` and `::remote` are `tacky::media` and
`tacky::media::native`, `::host` and `::remote` (the files keep their
names); lib/storage/tackystorage.tcl and lib/keyring/tackykeyring.tcl are
storage.tcl and keyring.tcl (the packages `tacky::storage` and
`tacky::keyring` as before). After alpha6 the wire, the store and the
keyring's layer moved into tacky/core/ (wire.tcl with the generated
methods.tcl, storage.tcl, keyring.tcl; one pkgIndex.tcl), as the packages
`tacky::core::wire`, `tacky::core::storage` and `tacky::core::keyring`
(namespaces likewise; the snit type `tacky_store` kept its name). The in-process driver
tests/driver/tackydriver.tcl (`tackydriver`) is tests/driver/driver.tcl
(`tacky::driver`). The suites named after those packages follow them:
test_tackywire*.tcl are test_wire*.tcl, test_tackydriver*.tcl
test_driver*.tcl, test_tackykeyring_layer.tcl test_keyring_layer.tcl, and
test_tackystorage*.tcl test_storage_package*.tcl (test_storage*.tcl being
the client module's); the bindings' suites under ext/ keep theirs. The C
bindings provide packages named after their crates: tackycore, tackyxml and
tackytls are the one package `tacky::core` (commands `tacky::core::stream`,
`tacky::core::xml::*`, `tacky::core::net::socket::*` -- `connect`/`cancel`
-- and, since 2026-10-07, TLS under net too, `tacky::core::net::tls::*`
(`tacky::core::tls::*` until then); `tacky::core::net::http::*` was the
third child of `tacky::core::net`, Tcl and not this binding's, until HTTP
moved out again into the separate library `tacky::http` (`tacky/http/`)),
tackycrypto is
`tacky::crypto`, tackyomemo `tacky::omemo` (`tacky::omemo::ratchet`),
tackymedia::rtc and ::view `tacky::media::rtc` and `::view`, tackykeyring
`tacky::keyring::native` (the typed layer's commands `::tacky::keyring::*`);
every errorcode is `{TACKY <package> <code> <NAME>}` (ATCL until then), and
the .so names and Init symbols stayed. The binding directories lost their
prefix with their outputs and goals: ext/tackycore is ext/core
(`_build/ext/core/`, `make core`, `test-core`, its suites test_stream,
test_tls and test_xml). ext/tackycrypto is ext/crypto (`_build/ext/crypto/`,
the fault build `_build/fault/crypto/`, `make crypto`, `test-crypto`, its
suites test_crypto and test_crypto_faults). ext/tackykeyring is ext/keyring
(`_build/ext/keyring/`, where libtacky_core.so lands and tackycore.so's
RUNPATH `$ORIGIN/../keyring` points, `make keyring`, `test-keyring`, its
suites test_keyring and test_keyring_faults). ext/tackyomemo is ext/omemo
(`_build/ext/omemo/`, `make omemo`, `test-omemo`, its suites test_omemo and
test_omemo_faults). ext/tackymedia is ext/media (`_build/ext/media/`, its
suite test_media; the goals `media` and `test-media` were already so).
Later that day ext/ became core, crypto, media and omemo: ext/keyring is
ext/core/keyring.c, compiled into tackycore.so, whose Init creates
`::tacky::core::keyring::native::{call,lock_profile,unlock_profile}`
(errorcode `{TACKY tacky::core::keyring::native ...}`) with no package of
its own; tackykeyring.so, Tackykeyring_Init and the goals `keyring` and
`test-keyring` are gone, libtacky_core.so lands in `_build/ext/core/`
(tackycore.so's RUNPATH `$ORIGIN`), and test_keyring and
test_keyring_faults run under `test-core`, which also runs the store's
suites test-keyring ran. ext/sqlite3/tests is ext/core/tests
(test_sqlite3.tcl, test_sqlite3_provider.c, fixtures/), still run by
`test-sqlite3` against `_build/ext/sqlite3/`.

**Spaces kept and checked (2026-11-17, r13, since 1.3.0).** spaces.tcl
keeps what a session's first `spaces list` read (Kept, in memory) and lays
the space nodes' notifications over it; it takes them as pubsub's generic
client does (`pubsub Remember SERVICE NODE spaces` on list, create and
join, `pubsub kind spaces`), so only the service and node we hold a
subscription to are believed, and a space node named like a PEP node
steals nothing from that node's handler. A disconnect makes the next list
ask again (notifications missed). §5.5's check is kept beside the claim,
not instead of it: `ChatEntry.space` stays the room's word (so a host that
showed it still does) and `space_verified` says whether the space's items
list the room; the check reads a kept space or asks the space's items once
a session (at most MaxChecks 200 spaces), on muc's `<RoomInfo>` and
`<Space>`. Those items are asked only of our own server's pubsub service
(FABLE-REVIEW M9, overturning RMT-2): the claim is the room owner's to
write, and asking the service it names, on every connection, would show
any JID they chose our full JID and each time we come online (no
phone-home). A claim of another service's space is decided from a kept
space alone, else stays `space_verified` false with nothing sent. XEP-0462's feature is `urn:xmpp:pubsub-filter:0`
(the specification's name).
**XEP-0518 parked (2026-11-29, 1.3.0).** Payment Required (payment.tcl,
the payer's side since 1.2.0) is out of 1.3.0 and parked for 2.0 (tag
park/mls-1.4; the removal is one commit, revertible). Its couplings went
with it rather than staying dead: client.tcl's Outgoing/Observe hooks,
captcha.tcl's payment field (OfferPayment, AnswerPaid), message.tcl's
payment-required condition, and iq.tcl's hold/unhold/answerHeld/take/peek
machinery with the -payable option and tacky_call's ::tacky_host_calls
counter, which nothing else used. The store drops module payment's
module_state rows at its open.

**WebXDC under OMEMO 2 (2026-11-17, since 1.3.0, lane OTH of r13).** An
app's updates and realtime data in a chat or room whose OMEMO is on go in
an OMEMO 2 envelope (omemo encrypt_envelope, keyed for :2 devices alone,
as groupcall.tcl's), bodiless, the hints and origin-id outside; a chat with
no :2 device to reach refuses them (`WEBXDC ENCRYPTED`), never the clear.
An update waits for keys being fetched as a call message does, realtime
data is dropped. The bodiless OMEMO 2 message may still wake a push
service that counts every OMEMO payload as a message (see "Bodyless
signals under OMEMO 2"); an app's updates are rare enough to accept it.
**MIX channels (removed in 1.3.0, parked for 2.0).** XEP-0369 with
XEP-0403..0408 (module `mix`, joined through the account's server by
XEP-0405 PAM) came with 1.3.0-beta and was removed before the final by
the owner's ruling of 2026-11-29: the tag `park/mls-1.4` (develop
09a7f683) holds it whole, and the removal is one commit (code, schema,
tests, the rig's mod_mix and its fixed mod_mix.erl, docs) so 2.0 brings
it back with `git revert`. message.tcl's `MixChannel` paths, chatlist's
kind and source `mix`, roster's `<annotate/>` and channel filtering,
omemo's `mix` reason and the client's presence and message hooks went
with it. What a 1.3 beta stored: a channel's `channel?join` rows stay
readable as a room's history (a `free` row); the module's module_state
rows are left alone (no key material; 1.4 reads them again); a channel
the server keeps in the roster is an ordinary item. `roster identify`
still says protocol `mix` for a MIX service or channel, so a host does
not try a MUC join there.

**XEP-0463 for followed rooms has no iq (2026-11-17, 1.3.0, lane RMT of
r13).** XEP-0463 0.2.0's only request is the `<mav/>` of a join presence
(§5.1); there is no iq form (the brief's "§4.3" does not exist), and none
is invented. A room followed over MUC/Sub but not joined is remembered from
its disco#info (the feature keeps the row, the next join bootstraps), and a
version kept from an earlier join moves on with the stamped change messages
MUC/Sub relays (§5.2.2's broadcast to non-occupants); a change since
another version forgets the list. A never-joined room gets its first list
at its first join, and `muc members` of a followed room still asks, since
nothing confirms the list without a self-presence (RMT-1).

**Happy eyeballs on by default (2026-11-17, 1.3.0).** XEP-0495's race is
on unless the installation setting `happy_eyeballs` is `0`: unset, or any
other value, is on, the way `preserve_history` reads (it was on only at
`1` in 1.2). connOptions hands both `-happy-eyeballs` and `-iap` to every
client always, since a conn's default is now 1 and an omitted `0` would
not reach it. The core's own `happy_eyeballs` (the C config's int) stays 0
by default: the session sets it on every SRV dial, and a zeroed struct is
off. A losing attempt is cut once the race ends (transport.rs `Losers`, a
never-drained wakeup the attempts poll beside their socket); on Windows
the connect is std's and lasts until its bound. A proxy never races.

**XEP-0509's kept version persisted (2026-11-17, 1.3.0).** The session
tells each change of what pipelining.tcl keeps as an `iap_kept` event (the kept
dict, "" once dropped); conn keeps it as `-iap-kept` and hands it to
`-oniapkept`, which the client stores in the account's row of the
installation store (module state `account` `iap`, beside the FAST token's
row), and `account enable` hands it back. The dict names the server it
came from (`for`: the lowered domain and the configured endpoint), so a
changed domain, host, port or URL drops it at configure and tells "" (the
store forgets it); a dict that does not read is dropped the same way. A
session that already keeps one prefers its own to the option. A mismatch
answered before the features clears it, features with a new version
replace it. No schema change: the host stores nothing new.
**JID preparation by the core's tables (1.3.0, lane SWP of r13).** Tcl 9
has no Unicode normalisation or property tables, so tacky-core carries
them (ICU4X's `icu_normalizer` and `icu_properties`, already in its lock
under `idna`; src/text.rs, `tacky_text_*`, `tacky::core::text::normalize`
and `::precis` in ext/core/xml.c). jid.tcl applies NFC after its width and
case mappings in every part and refuses a prepared part with a code point
PRECIS FreeformClass refuses, and a localpart with a compatibility form
(its NFKC differs); without the core both steps are skipped, as before.
A localpart is deliberately NOT held to IdentifierClass's ban on symbols
and punctuation: ejabberd and Prosody prepare with nodeprep, which lets
`♚` or `¿` into a registered name, and a stricter check here would refuse
every stanza from such a user. The Rust `text::precis_check` does
IdentifierClass strictly for a host that wants it. The PRECIS check is
for what WE write, never the receive gate (FABLE-REVIEW M1, extending SWP
A1): `jid valid`, which ~230 receive paths ask, refuses only what
stringprep refuses as well (controls, noncharacters, the separators, the
lengths), since nodeprep and resourceprep pass a middle dot outside
`l·l`, a katakana middle dot without kana, a tatweel, a Hangul filler and
code points newer than the tables, and 1.2 showed such occupants; `jid
why` and `valid-account` (account add, sign-in, invitation links) and our
own nick at `muc join` apply it. A host method's JID argument
(TackyNormJid) stays on `valid`: it is mostly an address the host was
told, and refusing it would leave such a contact unreachable. NFC applies
everywhere.

**`-timestamp` removed (1.3.0, lane SWP of r13).** A method names a stored
message by `-id` (Message.id) alone; message.tcl's RowArgs refuses a
caller's `-timestamp` and puts the row's stamp under `-timestamp` itself
for the method's body and the handlers it hands on to (otr, mtproto,
matrix), so module code below the public methods still works on stamps.
Internal callers of a public method pass the row's id (`messagestore
idAt`). Kept on purpose: the events' `-timestamp` (beside `-id`), a
reply's stamp, which since 1.3.0 is only the internal `-reply_ts` (the
host's `-reply_to_ts` is refused by RowArgs; ReplyTsOut hands the stamp to
otr, mtproto and matrix as their `-reply_to_ts`), and `geoloc
publish`'s stamp. Tests name rows with `row_id ACC CHAT TS` /
`row_id_of CLIENT CHAT TS` (tests/*/helpers.tcl).

**XEP-0198's location and close ack (2026-11-18, 1.3.0, lane SM of r13).**
The `location` of an `<enabled/>` (§3, §5) is honoured: the next resume
dial goes there, once, read like a `<see-other-host/>` against the
configured endpoint (STARTTLS stays STARTTLS, the certificate is still
checked against the account's domain, a proxy still carries it), and a dial
there that does not reach Ready is followed at once by one to the configured
endpoint ("the standard XMPP connection algorithm applies"); a resume puts
it back in play, a fresh session takes its own `<enabled/>`'s. A host's own
`connect` while a location is untried spends it. Not for a WebSocket URL.
Since the audit of 2026-12-07 (B6) a location's dial, like a redirect's,
goes with the stream core's `public_only` (none of the target's loopback,
private, link-local or unique-local addresses) unless the configured
endpoint is itself private (stream.tcl ServerNamed, PrivateHost).
The `<a/>` §4 recommends before a graceful close carries the durable count,
as every `<a/>` does (the ack is the host's to release): the server sends
again what was not stored rather than this device losing it. An SM-ID over
4000 bytes (§5's SHOULD NOT) is not kept rather than truncated. The send
window (5,000 stanzas, 32 KiB) stays: the XEP sets none.

**This device in XEP-0494's list (2026-11-18, 1.3.0, lane SM of r13).**
`clients list` marks each row `self`: 2 when one of its
https://ns.another.im/client-access/0 sessions has the bound resource, else 1 for the
one connected row naming the software and device this session's SASL2
`<user-agent/>` sent (two or more such rows: none marked, a guess between
them is no help), else 0. `clients revoke` asks the list first and refuses
a row of 1 or 2 in words unless `force`; a list refused lets the revoke go
(it says nothing of this device). Nothing is done after a forced revoke of
this device: the server ends the stream, the host decides. No
`<ClientsChanged>` event: the XEP has no notification, and a host lists
again (standard XMPP first).

**A line sent again stands where the server has it (2026-12-28, 1.5-rc7).**
A line of ours that a room refused with the app dead goes again after the
restart (message/roomlost.tcl), and its writer then sees it below lines
written after it. Left so on purpose: the room has it there, its archive and
everyone in it read it there, and a row kept at the writer's stamp would show
the writer a talk nobody else saw, and stand outside the archive's order that
the walks, the holes and the pages by id go by. Until the room shows it, it
stands, pending, where it was written. In a 1:1 chat no one but us sees the
order of our screen: the server's ack keeps the writer's stamp
(`confirmByOwnIds`), and the archive's copy of a row acked does not move it.
A row still pending whose copy only the archive brings does take the
archive's stamp (`ConfirmPending`): nothing else says when it went.

**Releases.** Tags `v1.0.0-alpha1` to `alpha5`; alpha5 (2026-10-07) is
pushed. The API is frozen except where the user accepts a break (it is
still alpha); a break bumps the alpha. Release native libraries are
built in a Rocky Linux 9 image for its old glibc, 2.34 (`make release`:
`docker/el9.Dockerfile`, tree `_build/el9`, after the browser backend in
the linux image; the AppImage's in anotherim-js's own); a Debian-built
library is not release material, and `release-glibc`
(`tools/release/glibc-floor.sh`, `RELEASE_GLIBC_MAX`) refuses one, a static
archive too, by linking all of it.
Each package's `THIRD-PARTY` is
`tools/release/notices.py`'s, from the pinned tarballs, libwebrtc's NOTICE
and cargo's sources: a library newly merged into the archive or the media
library needs a `--part` in release.mk's `NOTICES_*` (crates come by
themselves).

## Upgrading a host pin past v1.0.0-alpha6

Facts for a host moving its libtacky pin past `v1.0.0-alpha6`, read from
`git log v1.0.0-alpha6..HEAD` rather than guessed:

- **ext goals and output dirs.** The `keyring` and `test-keyring` make
  goals are gone, folded into `core`/`test-core`; there is no more
  `ext/keyring/` or `_build/ext/keyring/`. The Rust cdylib now lands at
  `_build/ext/core/libtacky_core.so`, beside `tackycore.so` (RUNPATH
  `$ORIGIN`): one shared copy of the library for whatever else in the
  process links it, not a static copy baked into each extension.
- **The C ABI renamed.** `tacky_tls_*` is `tacky_net_tls_*` (every
  function, the handle `tacky_net_tls_t` that was `TackyTls`, the codes
  and state bits `TACKY_NET_TLS_*`, `tacky_net_tls_last_error`). A new
  family, `tacky_net_socket_*` (`_new`/`_poll`/`_cancel`/`_release`/
  `_destroy`, the types `tacky_net_socket_t` and
  `tacky_net_socket_event_t`, `tacky_net_last_error`), gives a host its
  own TCP connect over the stream core's resolve and RFC 8305 dial. The
  header `tacky_stream.h` is `tacky_core.h` now (the stream, the XML
  view, JSON, and net's and TLS's types together); a host that included
  the old name switches.
- **Tcl packages and namespaces moved.** `tacky::wire`, `tacky::storage`
  and `tacky::keyring` are `tacky::core::wire`, `tacky::core::storage` and
  `tacky::core::keyring` (all under `tacky/core/`, one `pkgIndex.tcl`).
  The keyring's binding, `tacky::keyring::native`, is
  `tacky::core::keyring::native` (no package of its own any more;
  `ext/keyring` is gone). `tacky::core::tls` is `tacky::core::net::tls`.
  HTTP's package has moved more than once since: `tacky::https`
  (`tacky/https/`) became `tacky::net` (`tacky::net::https::*`), then
  `tacky::core::net::http` (`tacky/core/net/http.tcl`, for one day),
  and then the standalone library `tacky::http`
  (`tacky/http/`, over `tacky::core::net::socket` with TLS plugged in) --
  see `tacky/http/README.md` once it lands.
- **Errorcodes follow each move.** A command's errorcode names its own
  package in place of `tacky::core` (so `tacky::core::net::tls::import`
  raises `{TACKY tacky::core::net::tls ...}`, not `{TACKY tacky::core
  ...}`). Separately, the generic `TACO` errorcode word used by the
  client's own Tcl errors is `TACKY` now (`{TACKY STORAGE ..}`,
  `{TACKY BACKUP ..}`, `{TACKY NOT_IMPLEMENTED}`, `TACKY_PTE`,
  `TACKY_OMEMO_*`); the wire itself never passes an errorcode to a host,
  so this matters only to the in-process driver and a direct Tcl caller.
- **Also since alpha6, unrelated to core/net:** the zipfs image mounts
  the bundled Tcl library at `//zipfs:/libtacky` (it was
  `//zipfs:/app`); the client's process object a host's stop script
  destroys is `::tacky::backend` now (`::tacky::backend destroy`; it was
  the bare `taco` command); every `taco_` identifier is `tacky_` and
  every `::taco::` namespace is `::xmpp::client::`; the XEP modules
  shared between a client and a component live under `tacky/xmpp/`
  (not `tacky/xmpp/client/modules/`); and the project's own namespaces
  are no longer `urn:libtacky:` (today `https://ns.another.im/`, docs/protocol/README.md). Keyring file format 2 is
  **not** one of these changes -- it was already in place at the
  `v1.0.0-alpha6` tag, not since.
- **The keyring's C ABI is typed (2026-10-08).** `tacky_keyring_call(method,
  json) -> json` and `tacky_keyring_free(char *)` are gone: one call per
  method instead (`tacky_keyring_exists`, `_new`, `_info`, `_unwrap`,
  `_set_slot`, `_clear_slot`, `_set_autolock`, `_set_pending_rekey`,
  `_delete`, `_argon2id`, `_seal`, `_open`, `_random`, `_params`), paths
  and text as `tacky_str_t`, a secret as `tacky_keyring_secret_t` (kind
  `TACKY_KEYRING_SECRET_*`), slots as `TACKY_KEYRING_SLOT_*` bits, results
  as `tacky_keyring_info_t` / `tacky_keyring_params_t`, caller arrays of 32
  bytes for a DEK or key, and a sealed or opened message in a buffer freed
  (and zeroed) by `tacky_keyring_free(p, len)`, which now takes a length.
  The codes `TACKY_KEYRING_E_*` and `tacky_keyring_last_error` are
  unchanged. `tacky_keyring_unwrap` answers `autolock_verified`;
  `_clear_slot` and `_set_autolock` take the DEK or NULL. In Tcl the
  native side is one command per call
  (`::tacky::core::keyring::native::<method>`; `native::call` is gone),
  `tacky::core::keyring` is 0.2, its `unwrap` answers `{dek ..
  autolock_verified ..}` rather than the DEK, and `clear_slot` and
  `set_autolock` take an optional DEK.
- **No auto-lock timer in libtacky (2026-10-08).** The user: "timers etc
  - remove. purely client job". The storage module runs no inactivity
  timer any more and `storage touch` is gone (the wire no longer calls it
  before every request); `<Locked>`'s reason is `manual` or `startup`,
  never `autolock`. A host that wants the store to lock after inactivity
  runs its own timer, reading the delay from `storage info`'s `autolock`
  (still stored in the keyring by `storage set_autolock`, readable while
  locked), and calls `storage lock` when it fires.
- **The autolock policy is reported (2026-10-08).** The keyring's policy
  covers the delay in effect (a `null` delay is 900 s beside a pin slot, 0
  without), and a format 1 file's delay, or a delay set while locked, is
  never vouched for. The storage module sets the delay with the key while
  unlocked and clears slots with it; `storage info` carries
  `autolockVerified`, and whether to trust a false one is the host's. An
  alpha6 keyring's policy counts only for a `null` delay beside a pin
  slot, so after the pin bump most existing keyrings report
  `autolockVerified` false until the delay is set again while unlocked. No
  file format change: the file is still version 2 and an alpha6 build
  reads what this one writes.
- **Argon2 bounds lowered (2026-10-08).** A keyring slot or a backup may
  ask for at most 256 MiB and 8 passes (1 GiB and 32 before); no build
  ever wrote more than 64 MiB and 3.

## Working here efficiently

- Everything that builds, tests or generates runs in the container
  (`docker/run.sh ...`), even a Python tool. Git runs on the host.
- Parallel work: one git worktree per task beside the checkout
  (`git worktree add -b <branch> ../wt-<name> develop`), seeded with
  `cp -a <a built checkout>/_build` (about 24 GB, a minute or two).
  `docker/run.sh` mounts the worktree it runs from at `/src`, so the baked
  `/src` paths in `_build` stay valid and builds stay incremental. Merge
  into develop afterwards and run the gate once on the merged tree.
- Never build in a checkout whose tests are running: not a second gate
  lane in the same build tree (`make gate` gives the datachannel lane its
  own), not a second rig (its `make test-tacky-*` builds the integration
  tree first), not another session's make. Build once, then run the rigs,
  or give each its own worktree. Since 2026-10-22 every library the build
  installs is written beside its target and renamed over it, so a process
  that has the old one mapped keeps it; before that a `cp -f` or a link in
  place truncated the mapped inode, the kernel dropped every mapping's
  pages of it and the process's next call through a relocated slot jumped
  to the file's unrelocated address (the tclsh segfaults at tiny addresses
  of 2026-10-19..22). A suite started mid-build can still load a mix.
- A worktree's `.git` file points outside `/src`, so git fails in the
  container and `tools/stats.py` falls back to counting files on disk (the
  wrong numbers). Mount the main checkout's `.git` at its own path:
  `LIBTACKY_RUN_ARGS="-v <main>/.git:<main>/.git:ro" docker/run.sh bash -c
  'git config --global --add safe.directory /src; ...'`.
- Tcl suites: `docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v
  -j 8 test_x.tcl'`. A client suite's run also compares
  every event it hears with the schema, nested types too, and fails for an
  event or a field the schema lacks, or for a dict replied where the schema
  says `string`, `int` or `bool` (`tests/eventcheck.tcl`, since 1.5.0;
  `TACKY_EVENT_CHECK=0` leaves it out): document it, typed as the wire
  sends it. Rust: `cargo test --offline` with
  `CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target`;
  after a Rust change rebuild the binding (`docker/run.sh docker/in-image.sh
  core`).
- Use every core: `JOBS` defaults to `nproc`; never pass a lower `-j`.
- Parallel shell calls share one working directory: use absolute paths and
  `git -C`, never a `cd` another call could race.
- Integration rigs (`tests/servers/with_prosody.sh`, `with_ejabberd.sh`,
  `with_mongooseim.sh`, `with_openfire.sh`) run on the host from the checkout root. `run.tcl -integration` takes suites
  by path (`integration/test_x.tcl`, several at once). The Prosody rig needs `PROSODY_MODULES_CACHE`
  in a directory you own. `tests/servers/sharded.sh -n N -base PORT prosody
  ejabberd` (`make test-tacky-rigs`, SHARDS=3, PORT_BASE=20000) runs N rigs
  per server at once, a block of a thousand ports each, the suites split by
  their times in `_build/suite-times.tsv` (`run.tcl -plan N`); a suite's
  time depends on what earlier suites left on its rig's server (romeo's and
  juliet's bookmarks: without them every bring-up that waits for
  `<CatchupDone>` waits FirstWalkWaitMs, 3 s). The two rigs run side by side with
  `XMPP_PORT=6222 XMPP_HTTP_PORT=6280 XMPP_COMPONENT_PORT=6347` on the
  second; a rig refuses to start while one of its ports is taken. The
  MongooseIM rig (`make test-tacky-mongooseim`, 17222/17280/17347 and
  17443 for uploads by default) is MongooseIM 6.10.0 built from its source
  tag on first use (`tests/servers/mongooseim/Dockerfile`; the later
  releases are not on a public registry), with PostgreSQL and RustFS (S3,
  for XEP-0363) in one network namespace that only its ports leave; its
  header lists what MongooseIM lacks and the faults the suites hit
  (`notMongoose` marks each skip with its reason). It is not in
  `docker/gate.sh`'s rigs: on 2026-11-07 a whole run on two rigs took
  430 s (ejabberd's 1152 s) with 277 passed, 2 intermittent failures and
  83 skipped, not yet stable enough to gate a release. The Openfire rig
  (`make test-tacky-openfire`, 18222/18280/18347 and 18443 by default;
  `sharded.sh openfire`) is Openfire 5.1.2 from its release tarball with
  the monitoring, httpfileupload, pushnotification and restAPI plugins,
  set up once at image build (`tests/servers/openfire/`), one container in
  a namespace of its own; its component is `gateway.example.local`
  (`XMPP_COMPONENT_DOMAIN`: Openfire keeps `component.<domain>` for
  itself), the image carries one upstream fix (`patches/`), and its header
  lists what Openfire lacks and its faults (`notOpenfire`).
  `XMPP_PULL=0` makes any rig take a server image already pulled (Docker
  Hub's anonymous limit); an image pinned by digest is never pulled again
  once here, and a tag whose pull fails runs on the local copy. The
  ejabberd rig grants its component XEP-0356 privileges (roster, outgoing
  messages, roster presence, pubsub iqs) only with `XMPP_COMPONENT_PRIVILEGE=1`, since
  the grant arrives as a `<message>` on every connect. Server logs drop lines
  under load; trace from the client instead (`conn console_backlog 400`,
  then `conn console 1`). Prosody's community `mod_sasl2_bind2` advertises
  CSI inline without `mod_csi`; the session holds its CSI word briefly after
  a SASL2 success because of it.
- The rigs run with stream management on. A test of the path without
  XEP-0198 turns it off for its own session (`conn configure -sm 0`, before
  the account is enabled); `tests/servers/with_prosody.sh --no-sm` sweeps a
  whole suite without it.
- Fuzzing and ThreadSanitizer are two lanes beside the gate, never in it
  (`fuzz.mk`). `docker/run.sh docker/in-image.sh fuzz FUZZ_SECONDS=600`
  runs every libFuzzer target at once (`fuzz-list` names them,
  `fuzz-<target>` runs one): the Rust ones are each crate's `fuzz/`
  staticlib, instrumented by SanitizerCoverage on the image's stable rustc
  and linked by clang under `tools/fuzz/shim.c` (no cargo-fuzz, nothing
  fetched; Rust code gets no ASan, its heap does), the C ones
  `tacky-media/fuzz/` with ASan and UBSan. Corpora, crashes and logs land
  in `_build/fuzz/`; the checked-in seeds are each target's
  `fuzz/corpus/<target>/` (`make fuzz-seeds` writes them again), and a
  minimised crash goes to `fuzz/regressions/<target>/`, which
  `make fuzz-regress` replays with `TACKY_FUZZ_STRICT=1` (a harness steps
  around an open finding only without it). `make test-tsan` builds
  libdatachannel, rtc-ma, rtc-mv and libtackymedia with
  `-fsanitize=thread` in `_build/tsan` and runs tacky-media's ctest suites;
  `tacky-media/tsan.supp` holds third-party suppressions only, each
  explained. Rust under TSan needs `-Zsanitizer` and a std built with it
  (nightly and rust-src), which the image does not have: not covered.
- Timing in suites: assert bounds, not the clock. `make test` runs every
  suite at once, so wall-clock assertions fail under load.
- Commits are signed. If a repository's `user.signingkey` names a key you
  cannot read, point it at your own before committing. One descriptive
  paragraph per commit, no `Co-Authored-By` (rule 5).
- Work goes on `develop` or a branch off it. Leave other people's checkouts
  and branches with uncommitted work alone.

## Open findings

What remains of the audits of 2026-10-02 and 2026-10-05 and the offline
probes of 2026-10-07, after the fix round of 2026-10-07 (each fix landed
with a test that fails without it). tacky-xmpp's findings are left out: the
stream core rework replaces that code, and its requirements R1..R24 carry
them. Line numbers drift.

- **The sign-in pin is trust on first use** (2026-12-07, left on
  purpose; sasl.tcl's header): the first sign-in of an account (a new one,
  and every account at its first sign-in after 1.3.8) records what it
  reached, so a downgrade already in place then is recorded as the norm,
  and a pin is lowered only by the host (`reset_sasl_pin`, an endpoint
  change, `sasl2` 0 with `confirm_downgrade`). On the resolver's
  host-meta WebSocket fallback (a network blocking the XMPP ports) a TCP
  pin holds only as far as that transport can: the mechanism floor capped
  at SCRAM, no SASL2, -PLUS, channel binding or h= asked (ejabberd 26.09
  offers no SASL2 there and a WebSocket binds to nothing; h= because
  Prosody 13 sends none over its WebSocket, ejabberd 26.09 does, 2026-12-08),
  and nothing recorded from it; so whoever can block the ports and serve that
  WebSocket with a valid certificate gets SCRAM without the binding. The
  fallback itself is not a rig case (no rig serves the domain's
  host-meta); test_sasl2_switch dials the rig's wss:// as one. Over a
  WebSocket the account names (`websocket_url`, the browser build)
  `sasl2` 1 still falls back to RFC 6120 SASL when SASL2 is not offered,
  since ejabberd 26.09 offers no SASL2 on its WebSocket listener and that
  TLS binds to nothing; the pin holds there. The LDAP shape (PLAIN alone
  with channel-binding types named) is the session suite's only: no rig
  server offers it.
- **A publisher grows a line per permission given back** (2026-12-24, left
  on purpose): a microphone or camera the LiveKit SFU took down and lets in
  again goes out on a new m-line (tacky_media_republish_track), the old one
  staying inactive for the pc's life, as LiveKit's own client leaves it; a
  member muted and let speak many times in one call has as many lines in
  every offer, until the next full rejoin of the SFU.
- **A LAN server behind a public name cannot redirect inside the LAN**
  (2026-12-07, B6, left on purpose): a redirect's or `<enabled location/>`'s
  target is dialled public-only unless the configured endpoint is private
  by its own text (an address literal, a local name); a configured domain
  whose SRV or A records point into the LAN is not told apart, so its
  server's redirect to a private address fails as a resolve and the next
  dial takes the configured endpoint.
- **A second audio content is still taken** (the audit of 2026-12-07,
  H1, left on purpose): a peer's content-add of audio beside the call's
  audio is answered with a second microphone line. Since the fix round
  of 2026-12-07 it starts muted with the call and hold reaches it, so
  nothing leaks; refusing it would turn away a peer that means it.
- **Encrypted files are opened whole.** A plain download is hashed and
  landed in 64 KiB pieces (`tacky::crypto::digest_file`), but an OMEMO or
  aesgcm one is still decrypted in memory, since the AES-GCM open is
  one-shot (file.tcl OnDownloaded, `p2p_land`). Needs a streaming open in
  tacky-crypto.
- **Store renames (MoveStore) and a second process.** The Tcl review of
  2026-11-07 (E-L4; its other edge, a split pair, is fixed in 1.2.1): the
  profile lock is tacky_type's, so a second process of an older build, or
  a host that opens a store outside it, can rename files a first one has
  open; SQLite still locks the same inodes, but a DELETE-journal
  transaction of the first (Rekey) writes `<old>.aps-journal`, which the
  second never sees as hot, and an older build under the old name makes an
  empty `<old>.aps`. Needs two processes.
- **Prosody's mod_proxy65 holds a relayed stream's tail** (interop#88
  bug 8, 2026-12-06; not ours). libtacky receiving 7000 bytes that
  slixmpp wrote in one piece through Prosody 13.0.7's proxy stopped at
  4096, then "no byte moved for 60 s". mod_proxy65 links the two ends
  with net.server_epoll's `link(from, to, 4096)`: `onincoming` pauses
  `from` and writes to `to`, and `to`'s drain resumes `from` with
  `set(true)` alone, while LuaSocket's `receive(4096)` had read up to its
  8 KiB buffer from the socket; the rest waits in that buffer
  (`conn:dirty()`, checked in `onreadable` only while reading is wanted,
  which the pause has just turned off) until the sender's socket is
  readable again: more bytes, or its close. The receiver's read path is
  the same as 1.2.12's (S5bReady, S5bReadable), the same run's T1 took
  8000 bytes in one write directly, and the stand's proxy (ejabberd)
  passes; 1.2.12's pass was timing (the bytes reaching Prosody in more
  than one read). Nothing on the receiving side moves them; as the
  sender libtacky writes 4 KiB at a time and half-closes after the last
  byte (S5B_WRITE, S5bHalfClose, since 1.2.10), and a sender that writes
  more at once and waits for `<received/>` before closing stalls there.
  test_jinglefile_s5b's s5b-mediated-receive-in-pieces-* hold the
  receiver to taking a relayed stream in any number of pieces. Worth a
  report to Prosody (server_epoll `resume` could check `dirty()` as
  `pausefor` does).
- **A cleartext retraction of an OMEMO row (audit 2026-12-07 E3, left
  on purpose).** RetractionAllowed takes a `<retract/>` in the clear for
  an OMEMO row from its author, where CorrectionAllowed asks a
  correction for the row's encryption and sending device. The clear form
  is the documented fallback ("Bodyless signals under OMEMO 2" above):
  ours goes bare after RetractionHoldMs when the chat's keys never came,
  `retract_hint` keeps a bare `<retract id/>` beside the ciphertext for
  the server's archive, and other clients send one; a bare retraction
  names no device, so asking for the row's would refuse all of them. It
  hides a message (a tombstone, the text kept as a revision), never
  shows forged words.
- **A correction id first used by someone else (audit 2026-12-07 M-3,
  the rest).** message_alias keeps the first original an id named
  (addAlias): another occupant can no longer re-point it, but one who
  sends a correction under an id before its author's own correction of
  that id is applied here (held while its target is not stored) takes it
  first. Keying the table by author needs a migration.
- **Lane NET of 2026-12-07, left open.** A host media app that never
  answers `frameTransformOff` keeps every call's LiveKit cryptor, keys
  included, until the process ends (media_host.tcl WhenUnhooked): the
  apps must send it (outside this tree). The peer's candidates in a
  remote SDP are filtered in Tcl (tacky::media setRemoteDescription, for
  every backend); libtackymedia's own check covers trickled ones only.
  Untested: a peer's frame key under our own LiveKit identity being
  dropped (matrixrtc.tcl, muxvoice.tcl: no fixture sends an Olm key
  from our own device), and the stream reader's release_temporaries
  after a skip. The audit's unconfirmed std::regex overflow did not
  reproduce at 1100 bytes; URLs are capped at 1024 anyway.
- **By design, noted.** `account link_device` and `oauth_begin` with junk
  device or client names dial and answer after the 20 s connect timeout.
  The 16-sender cap on expected hashes fails open to "unverified"
  (file.tcl). Room eligibility and membership rest on the room's word
  (omemo.tcl header); so does a MUX channel's `<guest/>` mark, which lifts
  manual trust for that JID's devices in that channel's sends alone (muc
  IsGuest, omemo IsGuestIn; since the fix of 2026-12-07, H1). A trust row that does not decode is pinned afresh at
  the next sighting (omemo.tcl LoadDevices).
- **Media, untested parts of the fixes.** webrtc's LocalObs release on the
  signaling thread has no ASAN test; the log sink's cross-thread case is
  untested (the image has no Thread package); `view.c` and `android.cc` are
  not built in the image. libtackymedia_webrtc does not raise a camera
  `deviceLost` yet. The log sink still runs under `g_log_lock`, which is
  what makes `tacky_media_close` wait for a line in progress. rtc-mv's
  tests behind the RTCMV_TESTING seams (`test_camera_v4l2`,
  `test_receiver_queue`, `test_enc_errors`) run in the coverage build only,
  not in `make test`.
- **Build.** `make audit` (tools/cargo-audit.sh, 2026-10-27) checks every
  `tacky-*/Cargo.lock` and `tacky-*/fuzz/Cargo.lock` against the RustSec
  database, fetched into `_build/advisory-db` at each run (`AUDIT_OFFLINE=1`
  uses that copy); cargo-audit 0.22.2 is pinned in docker/linux.Dockerfile.
  A vulnerability fails, unmaintained/unsound/yanked warn (online, cargo-audit
  refreshes the index entries the yanked check reads). docker/gate.sh runs it before the lanes
  (`GATE_AUDIT=0` leaves it out). An `audit.toml` entry needs id, reason and
  date. Since 2026-10-27 it passes: rustls 0.23.46, rustls-webpki 0.103.16,
  webpki-roots 1.0.10 and tokio 1.53.3 taken. Since 1.2.0 (the Rust bump:
  image Rust 1.99.1 from rustup, wasm included on emsdk 6.0.13, crates'
  rust-version 1.91, every lock file `cargo update`d within it, the
  dev-only time and rcgen taken past it) time is 0.3.55 and its -0009 is gone. Since 1.2.11
  hickory-resolver is 0.26 (hickory-proto -0119, -0487, -0489, -0490 and
  -0491 gone): its async resolver runs on a current-thread tokio runtime
  per lookup (src/stream/srv.rs), and hickory's system-config is used
  everywhere but Android: on Apple it reads the SystemConfiguration dynamic
  store, so iOS (no /etc/resolv.conf) gets SRV, and Apple hosts link
  `-framework SystemConfiguration` (tcl.mk TCL_SYSLIBS, ios.mk's
  Package.swift, docs/building.md); Android reads /etc/resolv.conf in
  srv.rs as 0.24 did after netd, not over JNI (ndk-context). One
  advisory stays allowed in audit.toml because its fix is no mechanical
  lift: crypto-bigint
  -0387 (0.7.10: a new API over rand_core 0.10, with the RustCrypto 0.11
  generation; the fixed leaks are 0.7-line code). libtacky's own C is built with `_FORTIFY_SOURCE=2` and
  `-fstack-protector-strong` (deps.mk `HARDEN_O2`); vendored CMake builds
  and the wasm and MinGW targets are not.
- **Room service and lease, left by the fix round of 2026-12-07.** The
  component lease's file backend breaks a dead holder's lock by a hard
  link claimed under the lock's token and age (lease.tcl Lock), but a
  holder that stalls past 10 s inside its few-millisecond section can
  still find its lock broken and taken (the lock is a timeout lock; the
  SQLite backend has no such window). A breaker's claim link left by a
  crash is removed after 10 s by a check-then-delete. mux: a JID first
  seen in a room's space node is kept as that room's channel until its
  own disco#info says otherwise; only a JID already known as another
  room's (or as a room) is refused (mux.tcl LearnItem). mucservice's 322
  removal is the service's only without `-judge backend`.
- **Conversations backup import, left by the review of 2026-12-07** (M1,
  a pinned key moved by the backup, and L1, a same-key row losing its
  OMEMO 2 state, are fixed in conversations-import.tcl WriteOmemo). L2: an account
  that exists is imported into without checking the backup's password
  against its own, and an account with no identity yet takes the
  backup's without `replace_omemo`, so a .ceb under a password its author
  chose installs an identity that author knows (social engineering: the
  user picks the file and types the password). L3: the TACKY CEB codes
  do not reach a host over the wire (CebJob's `-onerror` passes the
  message alone): keep the messages stable. L4: the PBKDF2/AES-GCM open
  of up to 256 MiB is one call and inspect reads the whole file for its
  header (since 1.4.2 the content is inflated and parsed a slice at a
  time, a plan's message row is a list, and memory follows the messages
  kept: about 0.8 KiB a message). L5: a 1:1 incoming row's `counterpart` is
  not checked against the chat's JID. L6: an account removed during the
  decrypt or read yields is made again; `::tacky_ceb::Job` is
  namespace-global while CebBusy is per instance; an outgoing row with
  no uuid and no remoteMsgId counts as incoming for the read point. L7:
  not checked whether `replace_omemo` takes the replaced device's id out
  of our PEP device list. L8: the backup's `hostname` is taken without
  validation for a new account.

## Details the handbook leaves out

The handbook's prose (`docs/`) is kept short for people; what an agent needs
beyond it is here.

**expr's ?: is for numbers.** `expr` answers a result that reads as a
number as that number: `[expr {$c ? $body : ""}]` gives `16` for a body of
`0x10`, `7` for `007`, `100000.0` for `1e5`, `42` for ` 42 `, and throws on
`NaN`. A value that can be text (a body, a name, a nick, an id, a JID, a
password, an error's words, an attribute) is chosen with `if`, which
answers its branch as it is: `[if {$c} {string cat $body}]`,
`[if {$c} {string cat $a} else {Cmd x}]`; `dict getdef` for a dict's
default. A notification once showed an EVM address (`0xb0fe...`) as its
decimal value this way.
`==` and `!=` read their sides as numbers too ("1.0" == "1"): texts are
compared with `eq` and `ne`. tests/client/test_expr_text.tcl reads every
source for both (tests/exprtext.tcl) and names the place; one that can hold
nothing but a number, a flag, a fixed word, a dict or a tree goes into
tests/exprtext-allowed.txt.

**The C API.** `libtacky.a` holds C++ (the archive's own runtime; the webrtc
backend is loaded at run time), hence the C++ linker. The backend defaults
to `-transient 1`, a profile deleted on exit. The emit callback's bytes are
invalid once it returns; it must not block. After `tacky_destroy` returns no
callback fires, so `ud` may be freed. It waits two seconds for the backend
and leaves a slower destroy to finish on its own; a host about to end its
process calls `tacky_destroy_wait` with a generous bound of its own (15 s,
say), or the exit runs under a destroy still writing its store. Its 0 is no
bound, and never returns from a destroy that never ends. The bound is
measured on the clock, not counted in wake-ups (an emit wakes the wait).
`make host-swift` wraps `embed/tacky.h` for Swift.

**The version on the wire.** XEP-0092 and XEP-0232 answer
`::tacky::LibraryVersion` (disco.tcl), unless a build or host sets
`::tacky::version`; a release bumps it with the README's "Version" line
(test_caps holds the two equal). The caps node is the library's home,
`https://dev.another.im/another-im/libtacky`. Since 1.2.1; before, every
build answered 0.1 and a placeholder node.

**tackyd-json.** The count is bytes, not characters. A count that is not a
decimal number means the stream is out of step (a writer that counted
characters); the daemon says so on stderr and exits. On EOF or a signal
every session closes with a stream footer, then exit 0.

**The wire, in detail.** Only the schema's methods are dispatched. Dispatch
refuses, with an error reply on the token (or a Tcl error, which becomes
`error <MethodError>`, without one): an unknown module or method, a
callback-shaped key (`command`, `onerror`, `progress`, `*callback`), a
missing required argument (one sent as `null` is missing), and a value
that is not of its type where the schema's type can be checked (int,
double, bool, list, a list of ints or of objects, dict). An argument sent
as `null` is not given: dispatch parses with `json::parse -null`, so it
tells a JSON null from the string "null", and drops the member; a null
inside an argument's value is still the word `null`. `""` is a value (a
draft's text, a setting's, a room subject cleared; `[]` and `{}` read as
it too, the empty list and object), but for an int, double or bool, where
it is missing when required and skips the check when optional. The required and typed
arguments are generated into `tacky/core/methods.tcl`. Other unknown
arguments pass through. `base64` arguments are
decoded to bytes before dispatch; `bool` takes `true`/`false`, `1`/`0` and
their string forms; otherwise the backend is untyped on the way in (`5` and
`"5"` are the same). A notify sent with a token gets an error reply only
when it fails synchronously; otherwise the token is never answered. `pull`
exists on `conn`, `message`, `omemo`, `otr` and `setting` and re-fires the
named event with the current value. In process (`tacky::driver`), Tcl keys
take a `-` and event names `<>`, a reply goes to `-command`, an error to
`-onerror`, else to `error <MethodError>`; the schema's allow-list does not
apply there.

**Storage.** Roots are created mode 0700 where file modes exist. Each
account's store is `<jid>.aps`; the data key is sealed in `<store>.keys`
(Argon2id) under a passphrase, a PIN or a device key (the `storage`
module); `storage encrypt -key` makes the device key the first and only
slot (no passphrase: the host keeps the 32 bytes in the platform's key
store, libtacky has no OS keyring of its own). `storage status` may also say `pending-encrypt` or
`pending-decrypt`: a requested migration runs first, reported by
`storage <MigrateProgress>`, dropped by `storage cancel_pending`.
Since 1.0.4 (2026-10-20) a store may be split into two tiers (`storage
split`, a staged migration like encrypt): the call tier is accounts.db
under its DEK and `accounts.db.keys`, unchanged, whose device slot is the
host's ungated key (K1), so a lock-screen call can sign in; the main tier
is every `<jid>.aps` under a second DEK in `data.keys` beside it, whose
device and PIN slots take a key the platform releases only with the person
present (K2: `-mainKey`, `-mainDeviceKey`). Split is a fact of the files
(`data.keys` exists); a store never split behaves exactly as before. An
unlock with no main-tier secret lands in status `call`: accounts.db open,
`rawkey` "" (it is the .aps key, `callkey` accounts.db's), and tacky_type
builds call-tier clients; a later unlock with the main secret promotes them
(`PromoteClients`) without dropping a call. A PIN or passphrase sent from
`call` is checked against `accounts.db.keys` even when `-mainKey` beside it
is what opens data.keys, and a key that opens the call tier is never
written into data.keys (split, set_pin and set_device_key refuse it, an
unlock's slot healing skips it; review of 2026-10-20). A call-tier
client seals every message calls does not take (notify/lockedinbox.tcl):
the stanza as it came, with its arrival time, box_seal'ed to the account's
inbox key, whose public half is in accounts.db and private half in the
.aps, written to accounts.db's module_state (callinbox/q:<seq>) before the
ack; the next full client opens the rows after its <Ready> (the archive
walk's anchor taken first), feeds them through HandleStanza with a
<delay/> of their arrival from our domain, commits a done mark with the
batch and then deletes them; `notify <Sealed>` tells who wrote, never
what, and `notify <SealedRead>` that a chat was read or written on another
device (`callinbox::read_by_us`: a sent carbon with content or
`<displayed/>`, a XEP-0490 event of ours). Since 1.5.0 `callinbox::tell`
filters and marks the notice by the hints DemoteClients has each full
client write (tacky_client CallInboxHints, module_state callinbox/hints:
the two stranger rules' settings, the admitted JIDs and, once
message DomainsTold, the known bare domains (message KnownDomains), the OMEMO device, our
nick and occupant id per known room, muc_legacy_mentions; keyed hashes,
the addresses' cut to 24 bits), the call tier adding whom we write to,
whom a roster push admits and the rooms our own bookmarks events name in
the commit that seals the row (the host is told before it: twice, never
not at all); the walk tells
its pages (CallPageNotices) once the XEP-0490 node has answered, nothing
read elsewhere and nothing in callinbox/told, the keyed record of what was
told or filed before the lock. A 1:1 message with no key for this device is
told each time, `quiet` from the second on until the chat is read, for a
host's count. A stranger's propose is refused there by the same hints
(`calls`, `callinbox::stranger_caller`; hints without it, beta1's, ring):
a caller they do not name waits in calls' Deferred for a roster get, sent
only then (tacky_client CallRosterAsk), and the walk's end, ROSTER_WAIT_MS
at most, and is then judged by what is known, whatever was not read
(2026-12-24). Refused while the hints may lack
the caller (`CallersSure` 0), the call is kept sealed (callinbox/c:<caller>:<sid>
hashes, `keep_call`, one a caller, CALLS_MAX) for the unlock to judge by
its own rule (CallInboxCalls: a missed call for whom CallStrangerBlocked
admits, nothing for a stranger, and nothing said before this session's
roster and archive are in, CallJudge), and rings after all when a later answer admits its
caller within the ring (calls Rejudge). The refused propose itself is
not sealed: like every JMI message it is the archive's to bring back.
A full inbox still reads whom we write to and bookmark into the hints
(CallHintsLearn).
It still acks and drops, logged and counted at info when the client goes,
where it cannot seal: no inbox key yet (no full client since 1.1.3), the
inbox past 50,000 rows or 64 MiB, a stranger past his share of it
(STRANGER*_ROWS/_BYTES, tallied in callinbox/s:<hash>), no accounts.db
handed in (-call-store). In the two cases of a cap the host is told of the
message all the same, and the walk of a full inbox tells its pages.
`storage close_main` (since 1.1.3, the host's device lock) goes back from
`unlocked` to `call`: tacky_type DemoteClients commits, acks and destroys
every client, DekMain is dropped, `<Locked> -reason main`, and `connect`
builds the call tier; it waits while MainTierBusy says call or transfer
(calls live_count, file and jinglefile live_count), polling every 2 s,
dropped by `-cancel 1`, unlock, lock and destroy.
A request for a module a call-tier client lacks (chats, avatar, message,
`gateway` = search, ...: all but CALL_MODULES) is refused by tacky_type
_routeToClient with "<module> <method>: the main tier is closed ..." and
errorcode `TACKY TIER call <module>` (since 1.2.6; before, snit's
"delegates method ... to undefined component"), and wire dispatch drops a
tokenless frame refused so at debug instead of raising it into bgerror: a
page's `chats hide` as the phone locks, its `chats show` and `avatar
visible` before the reopen (`tacky_client lacks`, test_storage_call_state's
callstate-a-*).
`storage info`
adds `split`, `tier`, `mainSlots`, `mainHardware`; its `autolock` is the
shorter of the two files' and `autolockVerified` holds only when both are
vouched and equal. `set_pin`, `set_device_key` (which needs `-mainKey` once split),
`clear_*` and `set_autolock` write both keyrings, `<Unlocked>` carries
`-tier call|main`, backups read each tier with its key and restore unsplit.
The design and every rule are in storage.tcl's header and doc comments;
`tests/client/test_storage_tiers.tcl` is the suite.
`chat_message`'s indexes on `server_id`, `own_id`, `origin_id` (and
`chat_unreadable_msg`'s) are partial (`WHERE col != ''`), and SQLite takes a
partial index only for a statement that states its condition: a lookup by
one of those ids spells `col != '' AND col = $x`, one per id rather than an
`OR` of them, ordered by `+timestamp` if at all (ordered by `timestamp` the
planner walks the primary key instead). Each miss walked the whole chat
before 2026-10-12; `test_messagestore.tcl`'s
`messagestore-id-lookups-take-the-indexes-not-the-chat` counts the VM's
instructions.

**History from a contact's own archive (since 1.1.0-rc2).** contactarchive.tcl
(`tacky_gwhistory`, the message module's `gwhistory` component) reads a 1:1
chat's history from the contact's JID when that JID answers XEP-0313: a
gateway's user (XEP-0100), whose gateway serves the other network's history
there. Generic: no domain or gateway is named; the signal is caps
`peerHas $jid urn:xmpp:mam:2` (clients do not advertise MAM; bare-JID
disco#info is not used, since servers answer it with the account's own MAM
feature), or `has 1` kept from an earlier answer; rooms, PMs, our own JID
and contacts the stranger rule drops are never asked. Backward: OnFetch's
terminal `complete` page going older calls `ownFloor` (records `floor`, the
stamp below which our archive has nothing), and when nothing stored is left
to answer, `back` pages the contact (`end` = cursor - 1 us with
`<before/>`, then `<before>oldest_id`; up to 3 pages through duplicates;
`back_done` on complete); `history -before` at or under `floor` with
nothing stored and no hole goes to `back` directly. Forward: a cursorless
`history` calls `opened`; `fill` asks `start` = newest stored - 1 s plus
RSM `<after>newest_id`, at most 4 pages of 50, once per chat per connection
(`reset` at OnDisconnect), inside `CatchupStart`/`CatchupSettled` for the
chat jid (the host's `<CatchupStarted>`/`<CatchupDone> -count`). The
first fill of a chat (no `filled` in its state, since 1.1.0-rc3) is
`OnFirst` instead: `<before/>` from the archive's newest, then `<before>`
each page's first id, 4 pages of 50 at most, stopping on complete or on a
page whose oldest delay stamp is at or under the oldest stored row's
(`minTimestamp` when the fill began); page 1's `last` is `newest_id`, the
walk's last `first` becomes `oldest_id` only when it reached below the
stored rows or completed (and none was held), complete sets `back_done`,
and `filled 1` is set when it settles (an error leaves it unset, so the next
connection tries again; an rc2 state without `filled` gets one such walk);
during
the account catch-up it waits, and `CatchupSettled ""` (while `Live`) runs
`afterCatchup` for the last 8 opened chats. Pages go through
`IngestMamBatch $chat $res 1` -> `ParseResultNode ... gateway 1`, which
passes `-server_id ""`: the contact archive's result id never becomes a
server_id, a cursor, or a hole bound, and neither walk adds or sweeps holes.
Dedup is the store's `IsDuplicate` (origin-id/@id + from_jid + resource; our
own id for ours), which works because the gateway gives archived messages
their live ids. forbidden, feature-not-implemented, not-allowed,
registration-required set `off_until` (a day); item-not-found clears the id
cursor; anything else falls back quietly to what is stored. State is
module_state `gwhistory`/<chat> (a Tcl dict), dropped by `clear_history`.
Limit: a message missing between two stored ones (above our archive's start
and below the newest row) is found only by a chat's first fill, and only
within its 200 newest messages.

**A chat's sends leave in order (issue 13, 2026-11-02).** message.tcl's
`Held` keeps, in memory, our sends kept off the wire: parked for OMEMO keys
(NOT_READY), waiting on a XEP-0511 preview or an encrypted sticker's
fallback, a forward's file going up again in the clear. A send, a forward or
a retry to a chat with an earlier one held is held too, without being
encrypted, and `FlushHeld` sends the held ones oldest first as each before
them leaves or fails; a fresh send to the chat nudges it as well, so a
held row deleted or confirmed meanwhile holds nothing up. Before, keys
arriving between the sends of a forward of several let the later ones
overtake the parked earlier ones. Plain `send_file` uploads are not held
and do not hold (a text after a big file still goes first).

**A correction is applied in place and may make a read message unread
again (2026-12-14, since 1.4.0; docs/corrections.md).** XEP-0308 limits
neither when nor how much. The first design, a late correction as a new
reply row, was dropped by the owner the same day (a checklist ticked
off over two weeks became a row per edit). What stands: one row,
rewritten whenever the correction comes; a peer's correction more than
`edit_attention_minutes` (60) after a message already read, or a
rewrite (message.tcl `ChangedMuch`: over `edit_attention_percent` (30)
by edit distance, another number, a negation; never words added at the
end alone), sets `chat_message.unread_again` (message.tcl `UnreadAgain`,
called from `ApplyEditVerdict`, the one place every XMPP and Matrix
correction passes). It is a set beside the read point: `chat_own_read`
never moves back, nothing is published or marked, and it does not sync
(mentions have no state of their own either). Counted by messagestore
`unreadTally`/`unreadTallies` into unread and mentions, read by
`mark_own_read` naming the row, told once a burst by notify
`OnUnreadAgain`. Not marked: our own rows, a row above the read point,
a correction stamped at or before it (so an archive's old corrections
mark nothing on a new device). A correction naming an earlier
correction's id stays followed to the original (message_alias) and is
applied there by the same rules; refusing it as XEP-0308's sender rule
would have it was tried and reverted the same day (the owner: never a
separate message, never dropped). A
reply's quote is the form its target had at the reply's stamp
(messagestore `bodyAsOf`).

**A message is never deleted while `preserve_history` is on (since
1.1.3).** The user's rule: "we are never deleting messages in any protocol.
Any retracting is just editing to 'Message retracted', but we keeping its
history and can view if we wish", and then: "setting preserve_history should
not be ignored and it should be master killswitch (default is on,
preserve)". On (unset is on): every correction and retraction (XEP-0308,
XEP-0424 both ways, XEP-0425, pending ones, MAM catch-up, OTR) goes through
messagestore `applyEditAt` / `applyRetractAt`, which `KeepRevision` first;
the row stays with `retracted` 1 and is told as `<Retracted>`, never
`<Removed>`, and its downloaded files stay. A correction is applied once:
one whose ids (stanza-id, origin-id, our own id) already alias its row
(messagestore `aliasesRow`; `addAlias` files them as each is applied, and
`message edit` files ours) is ignored, since the same correction comes
again after a reconnect -- our own from the archive or as a carbon, the
peer's replayed by a fresh session after its `<a/>` was lost -- and was
kept as a second edit with the same words until 2026-11-02. `clear_history` (and `otr
forget`, a declined room invite's chat, and a Telegram secret chat's
clearing, FlushHistory, deleted history and `mtproto forget`) moves the rows to `message_archive`
(messagestore `clearChat`/`archived`). Off (`0`): a correction overwrites, a
retraction leaves only the tombstone and message.tcl `Retract` uncaches its
files, `clearChat` deletes (`ClearDelete`). Turning it off purges, at once and with no undo (the schema's setting doc says so plainly; the host confirms with the user, libtacky does not ask)
(`purgeKept`: revisions, archived rows, files only a kept form named) in
every loaded account (installation.tcl `SettingChanged` -> message `PurgeKept`),
and each client sweeps its own store as it starts (message `SweepKept`,
after idle, once the file module is in). A secret chat's deletions and
self-destruct timers retract (mtproto.tcl `RetractByRid`). What still
deletes regardless: account removal (the cascade). A new code path keys every keep or
delete to messagestore `preserving`, never to its own reading of the key.

**A transport's users ask for presence (since 1.1.0-rc3).** ejabberd stores
a gateway's XEP-0356-pushed roster items at none and has no pre-approval, so
the gateway sends `subscribe` from each user. roster.tcl `transportUser
$bare` (node present, domain a bare domain JID in the roster at to/both) is
the one test, shared with message.tcl StrangerBlocked; OnSubscription
approves such a `subscribe` (`TransportAsks`: not when `blocking covers`
the JID, which matches the full JID, bare JID, domain/resource or domain
entry), sends `subscribe` back unless the item is at to/both or has
`ask=subscribe`, and emits `<Subscribe> -preauth 1` (skipping the
repeat-suppression), as for an invitation. Other types, gateways at
from/none and other domains are unchanged. Tests at the end of
`tests/client/test_roster.tcl`.
`tests/client/test_message_gateway_history.tcl` is the suite.

**The disappearing timer's negotiation is sealed (issue #17, the owner's
ruling, since 1.5.0).** ephemeral.tcl `Form`: `omemo encrypt_bodiless ...
all`, the clear copy beside for a 0.3-only device, clear where no OMEMO 2
device is reached; held for keys (`Held`, FlushHeld; kept over a
restart, sent only once the chat's archive is read and, for a room, we are
in it, dropped when we leave it), refused on TERMINAL.
A clear copy for old readers (before 1.2.0-rc3) is not sent.

**No clear marker of a sealed mention (issue #58, the owner's ruling).** A
mention inside an OMEMO 2 or MLS room message is invisible to the server, so
mod_apush pushes nothing for it from a mentions-only room. A marker beside
the envelope would name to the server whom the message mentions: do not add
one.

**A bare domain is a stranger unless known (issue #141, since 1.5.0).**
Until then every sender without a node passed the stranger rule, so any
domain could ring and be answered `<ringing/>`. message.tcl KnownDomain
admits our own server and its subdomains (nobody else runs one, and it
covers a service it hides or added since), what its disco#items last listed
(search.tcl `listed`, module state `search listed`: a whole answer replaces
the kept list, one cut short or refused adds to it), a domain in the roster
at any subscription, and the service of a room we are in, joining,
subscribed to or have bookmarked (strangers.tcl `roomServices`, MUX's too); any other is
judged as a user is (written to, asked for). Decided at once, never held: a
stanza is acked once the chain had it. Until a whole list and a roster were
ever here (DomainsTold) an unknown domain's message passes, while its call
or file offer (IsStranger's `answered`) is not answered. What was dropped
from a domain that is known later (a new list, the roster, a bookmark, a
join) is asked of the archive then (strangers.tcl `domainsChanged`, StrangerDropped). A CAPTCHA from the
server of someone we wrote to, whom its form names, is still taken
(captcha.tcl AsksForReached).

**Stickers (XEP-0449 0.2.0, 1.0.6).** stickers.tcl keeps the account's
packs in two tables made in place (STICKER_SQL, and chat_message's
`sticker`/`sticker_pack` in STICKER_COLUMNS), so the version stays 5 and a
1.0.5 build still opens the store; a pack row holds the `<pack/>` as
verified, which is what is republished, so the hash never moves under it.
The pack hash is §4.3.2 read to the letter (`PackHash`): each name/summary
as element name, xml:lang, text, each followed by 0x1f, then 0x1e; each
item as desc then 0x1e, then its hashes as algo, text, each followed by
0x1f, then 0x1e, sorted, then 0x1d; each half sorted bytewise, joined and
closed by 0x1c; text untrimmed. The XEP's example cannot check it (its
pack's `<!-- ... -->` hides items), so `test_stickers.tcl` pins it to an
independent reading in Python. moxxmpp (Moxxy, xep_0449.dart, read
2026-10-21) serialises exactly so (name and summary with an empty
xml:lang, i;octet sorts); no published vector exists. A pack is kept under
the hash its publisher declares and only logged when ours differs
(ParsePack `verified`); refused only without a <hash/> or when its item id
is not that hash's first 24 characters. A sticker goes out through
`message send -sticker` (internal), its nodes as content (`extra`), so it
rides inside the OMEMO 2 envelope and a retry rebuilds it from the row
(`StickerNodes`, the attachment's `hashes`, dropped from served rows).
Since 1.1.3 (2026-10-25, the user seeing our stickers in Conversations as
bubbles of their names) its wire body is a picture for a client without
XEP-0449 (`StickerFallbackWire`): in the clear the sticker's https url with
an OOB `<x/>` (url == body, `<desc/>` the name), under OMEMO the aesgcm://
url of a copy `PrepareStickerFallback` uploads encrypted per send (bytes
from `file plain_copy`, else fetched; no OOB, since it would be cleartext),
both marked XEP-0428 whole-body fallbacks for `urn:xmpp:sfs:0` and
`urn:xmpp:stickers:0`. An OMEMO sticker is therefore stored unbuilt and sent
by `RetrySend` once the upload answers (`StickerFallbacks`, memory-only:
after a restart it uploads again); a failed fetch or upload sends it with
the name as body, as before. The row's body stays the name, and the receive
side puts the share's `<desc/>` back as the body of a sticker whose body
is such a fallback.
Since 1.0.8 (2026-10-21) a sticker row carries `sticker_pack_uri`
(chat_message column, STICKER_COLUMNS in place): stickershare.tcl
`StickerPackUri` of the `<sticker/>`'s pack with its `jid` attribute
(ParseSticker drops one that is no JID), else the sender as callanswers.tcl `inviter`
reads it (the bare JID in a 1:1, the real JID a room shows
in a room, none in a room's private chat, so ''), and its `node` (default the XEP's); the
JID keeps `@`, the node `:/@`, the item is `::tacky::UriEncode`d (`+` as
`%2B`, as the XEP's example). Our own sends name our node, and in a room's
groupchat our `<sticker/>` carries `jid` = our bare JID (`StickerJid`, at
the send and every RetrySend). `fetch_pack` and `import_pack` share
`Retrieve`; `fetch_pack` answers `PackView` (the StickerPack with `uri`
and `held`) and keeps nothing. Public packs are a catalogue, not a
registry (none exists for XEP-0449): node `urn:xmpp:stickers:0` on the
server's pubsub service; `catalogue` reads it uncached (its `refresh`
does nothing), an absent service or node is `{}` (`Absent` conditions).
`create_pack` reads every file first (`ReadImage`), uploads them one by
one through `file upload`, builds the pack with `MakePack`/`NewItem`;
its internal `-catalogue JID` (no wire argument) creates the node with
`CatalogueConfig` (a conflict is taken as there; another error retries
once without max_items) and publishes the item there instead of keeping
it: what `tacky/programs/stickers.tcl` (`tackyd stickers publish`) calls
after booting the wire on a transient profile with `-media-backend
remote`; its `-tls-ca` is set as the profile's `tls_ca_file` too, since
transfers trust that setting and not the sessions' `-tls-ca`. XEP-0363
refuses a plain-http slot, so the ejabberd rig serves mod_http_upload on
an https listener on 127.0.0.1 (`XMPP_UPLOAD_PORT`, default the HTTP port
plus 163) and `tests/integration/test_stickers.tcl` sets `tls_ca_file` to
the rig's CA. `XMPP_UPLOAD_HOST` (both rigs, default 127.0.0.1) is the host
the slots name: the domain, as `tools/rig-megolm.sh` sets it, makes them
the account's own server, where an automatic download may go (a received
Megolm picture's thumbnail); `tests/servers/in_image.sh` resolves that name
to the loopback in the client's container. The XEP's example id `EpRv28DHHzFrE4zd+xaNpVb4` still cannot
be checked (its items are elided); `MakePack` is pinned to the suite's
independent hash of the two printed items. Since 1.1.0-beta1 a pack row has
`published` and `replaces` (STICKER_PACK_COLUMNS, in place; a row from
before counts as 0): `published` is 1 only once the server took the
publish (`Published`), so the sign-in read of the own node (OnOwnItems)
forgets only published rows the node lacks and publishes the others again
(an import is answered before its publish, and a server may refuse it, e.g.
ejabberd's 250000-byte `max_payload_size` against a 1 MiB pack); an
item-not-found node forgets nothing. `replaces` is the id `add` moved a
pack from while the new one is not on the node: that item is not taken
back at sign-in, and is retracted once the new one is published. Backups
carry both as attributes of `<sticker-pack/>`.
Since 1.1.2 (anotherim-js #38, #39) `add_files -paths` adds several files
(AddNext uploads in turn, then AddImages, the one builder add goes through
too, republishes once, answering `{ids pack_id}`, the pack's id after the
add); `add` still answers the sticker's id alone, a string (1.1's stable
API: other hosts read it so);
`remove` takes one item out (WithoutItem) through the same Replace and
Publish, refusing the last one; `create_pack` emits `<CreateProgress>`
once at done 0 and after each upload.

**Sign-in, in detail.** `account add` stores the account before anything is
verified, hence `account remove` on `<AuthError>`. `<ConnError>` retries
show as `<State>` `waiting` with `retry_in`. `trust_certificate` pins that
exact certificate by `sha256`; `ignore_certificate_errors` accepts any on
that host for seven days. Registration is XEP-0077, one session per
`token`; `register connect` takes the server's `preauth` from an invitation.
A server behind a proof of work puts an XEP-0158 `SHA-256` field in the
form whose label is the hex suffix `sha256(from + counter)` must end with;
the native solver answers it. A form offering both a proof of work and a human
challenge (ejabberd with `captcha_pow` and `captcha_cmd`: `SHA-256` beside
`ocr`) is answered by the proof of work unless `register connect
-challenge captcha` or `register set_challenge` chose the other; the
fields of the challenge not answered are left out of the form the host
sees and of the submit, and `<Form>` carries `-challenges` (offered) and
`-challenge` (answered). The solver is hashcash.tcl's (`::tacky::hashcash`
problem/solve/cancel: label caps, native slices, a deadline), shared with
captcha.tcl: a challenge in a message whose form has `SHA-256`, from our
server or a room whose join is in flight (muc IsJoining), is solved and answered there (an IQ set with the
hidden fields and the solution, prefix the form's `from`, which for a room
must name that room, asked from its bare JID or our occupant JID in it,
else a hostile room could have us solve another server's registration) with no
`captcha <Challenge>`, the join held meanwhile and the solve stopped when
the join ends (muc <Joined>/<Left>/<Error>, or `leave`'s internal
muc:<Leaving>); an image-only challenge, an unknown asker, a room we are
in already or have only bookmarked, a room's form naming someone else in `from`, a refused label or prefix (a room's past 6 hex digits, our server's past
hashcash's 20, as a registration's), a solve past 90 s (a room's past 60 s) or a refused answer is
the host's `<Challenge>`, without `SHA-256` when a field for a person sits
beside it. A room's join challenge told to the host is marked in the
store (module state `captcha asked:<room>`, seconds; after 1.4.2): until
the room takes us, our own leave or 7 days after its last challenge
(ASKED_HOLD_SECS), bookmarks neither retries its failed join nor
autojoins it on a fresh stream (CaptchaWaits; anotherim-js #300, a
challenge at every reload and restart); force_join and `item` turning
autojoin on still join. A room's challenge to our MUC/Sub subscribe with no join in flight
(since 1.2.15) is neither: captcha drops it and `mucsub ChallengedSubscribe`
fails the subscribes out ("The room asks a CAPTCHA to subscribe") and holds
the room for a day (module state `mucsub captcha:<room>`), since ejabberd
26.09 kills a room that lets a subscriber through its CAPTCHA (handle_info
captcha_succeed keeps add_new_user's IQ reply as the state); a subscribe
to a room we are joining waits for the join (the room keeps one held
stanza per full JID: the subscribe displaced the join). callinbox notice
tells no challenge; TidyRoomChats takes back a 1:1 chat holding a room's
own challenges. ejabberd 26.09's own rooms never send the proof of work
(mod_muc_room uses create_captcha, image only; captcha_pow reaches only
create_captcha_x, registration), so integration/test_muc_captcha.tcl plays
the room as a component. OAuth on ejabberd: no OAUTHBEARER, so the
discovery dial reports `oauth_discovery` with no URL when X-OAUTH2 is
offered (sasl.tcl PickFailed) and `oauth_begin` answers ejabberd's page,
the implicit grant (account.tcl's header); the token comes back in the
redirect's query, which `oauth_finish -url` reads, and the log redaction
blanks `access_token`/`code` parameters of any URL. `account link_device` is XEP-0484 and answers
with the JID, mechanism and WebSocket URL as well as the URI; with an
OMEMO identity the URI also carries this device's id, fingerprint and a
one-time secret (`;omemo=;ofp=;osec=`, 32 bytes base64url, kept in the
account's store for a day, at most eight), and the two devices verify each
other (link.tcl: the new device checks the key our server serves for
that id, then publishes its own id and key under HMAC-SHA-256 of the
secret on `https://ns.another.im/omemo-link/0`; the old one checks the MAC in constant
time, spends the secret, retracts the claim and checks the key; `omemo
<LinkVerified>` or `<LinkVerifyFailed>`, a verification counting as the
user's own, so it ends blind trust for our devices); `account add`
with `token` and `token-mechanism` does the same as `add_from_uri`. After
the first session each device has its own FAST token. A refused token is
kept when `relink` is 1 (a server refusing by mistake must not lock the
device out); `add_from_uri` with a new link replaces it. `add_from_uri` also
takes an XEP-0445 invitation (`xmpp:domain?register;preauth=TOKEN`), held
for the next `register connect` to that domain, so no proof of work is
asked.

**Registering with a service (2026-10-25).** The user: "please use standard
things wherever possible" -- a host links a gateway through XEP-0077 rather
than its ad-hoc `register`. `gateway registration`, `register` and
`unregister` (search.tcl) are jabber:iq:register towards a JID; the form is
forms.tcl's `fromRegister` (a data form, else the 3.1 legacy fields, shared
with register.tcl) and goes back by `toRegister` the way it came (the
elements when `registerForm` marked it `legacy`, else a data form, FORM_TYPE
or not, since 1.5.0). A registration that takes more than one
round (a login code sent after the first form) comes back as an error
carrying the next form in its query, XEP-0077 3.3's shape, and `register`
answers it as `registered` 0 with that form, not as an error. On a result,
for a gateway (the domain's discovery or a disco#info asked), XEP-0100 4.1:
the gateway is added and subscribed to, its own subscribe approved ahead
(roster `Expect`: pre-approval, else on arrival, as an accepted
invitation's inviter); a completed ad-hoc `register` does the same. On
`unregister`'s result, 4.3 step 6: the gateway and every item at its domain
leave the roster. tests/client/test_gateway_register.tcl and
tests/integration/test_gateway_register.tcl (a two-round gateway in the
test on the component port).

**Stanza bounds (2026-10-08).** Inbound, the stream core's reader holds
every element to 1 MiB, 100 levels, 65,536 elements and 256 attributes in
a start tag. On the live server stream (`Reader::new_stream`, the native
`conn` and the browser), a top-level stanza that breaches one of these is
*skipped*, not fatal: the reader counts it to its foot without building its
tree and hands back a flagged stub -- the stanza's name, namespace and the
attributes read before the cap, plus a `<refused xmlns='https://ns.another.im/refused/0'
cap='depth|attributes|elements|bytes'/>` child -- which the session
(stream.tcl's `Deliver`/`Refused`, sm.tcl's `Skipped`) counts for
XEP-0198, takes as handled and durable when everything before it is, and
drops with one debug line. A breach inside a start tag (the byte cap on an
attribute) waits for the head's close, the rest of the head dropped, so the
skip counts that element's foot. Before (reader audit 2026-11-07, H1) a breach was CLOSED io
with no stream error: the server kept the session, replayed the unacked
stanza on resume, and the stream died again -- and after the resume window
offline storage, MAM, carbons and MUC history replayed it at every login,
so one such stanza from any sender looped every device of the account. A
stanza past a hard 16 MiB skip ceiling, or with one token (a name, an
attribute value) over 1 MiB, which rxml cannot read past, still ends the
stream, as CLOSED oversize (8, `Reader::refused_oversize`): counting a
single entity that large is itself the resource the caps defend, and the
session drops its resume id on that code (stream.tcl's `closed`), so the
next stream binds afresh and the server does not replay it (the audit's
M1, for this case only: not well-formed input stays CLOSED io and is
resumed, test_chaos.tcl's chaos-malformed-stanza). `parse_element` (carried XML: SCE envelopes, bookmark blobs) and the
STARTTLS preamble keep the hard refusal (`Reader::new`), since there is no
stream to keep up and a breach there is a genuine error. Outbound, the
writer holds itself
to the same (`check_written` in tacky-core/src/stream/xml.rs, asked by the
stream's `send` native and browser and by `tacky_xml_write`), and per
stream to the server's XEP-0478 `<max-bytes/>` (`check_sent`, the
handle's `set_max_bytes`, `tacky_stream_set_max_bytes`, Tcl `tacky::core::stream
limit H BYTES`, 0 none). The session (stream.tcl's `Limits`) sets it from
every set of stream features it reads -- the pre-authentication set, the
post-authentication set that replaces it (a SASL2 sign-in announces none
after itself, so its first set stands), the server's own after Ready, a
resumed stream's -- and sets 262,144 (256 KiB) when the features
advertise none or a value that is no positive count: Prosody's default
c2s stanza limit and the `max_stanza_size` of ejabberd's shipped
configuration (the user's ruling of 2026-10-08; 64 KiB, ejabberd's
documented recommendation, was the first choice and refused ordinary
avatars). A longer element is ARG at `send`
with nothing written and the message naming both lengths; the session's
`send` raises it to its caller with the errorcode `{TACKY tacky::core 1
ARG TOO_LARGE}` (the fifth word tells it from a node the writer could not
write; `trap {TACKY tacky::core 1 ARG}` still matches), and checks a
stanza it holds while no stream is ready against the last limit (the
fallback before any). The message module's WriteOrFail fails the row of a
message so refused with fail_reason `too-large` (since rc5; upstream
4c773f1) rather than leave it pending to be refused on every reconnect. A
request through `iq request` that is refused so is answered at once with
a `policy-violation` error stanza carrying the reason (and its timer
dropped), so every caller's error branch reports it; other send failures
still raise. A stanza refused only when a held queue is flushed onto a
stream with a lower limit is dropped with a warning (session.tcl Flush),
as before. The component (`-mode component`) reads no features and is
never limited beyond the writer's own 1 MiB. `idle-seconds` is not read:
the keepalive watches reads, not writes. What the fallback refuses on a
server that advertises nothing, measured 2026-10-08 on photographs: an
XEP-0084 data item past about 196,428 raw bytes (base64 plus some 240
bytes of iq), so PNG avatars up to 256 px (at most 174 KB measured) and
JPEGs at 512 px (at most 103 KB) pass, while a PNG at 384 px (median 198
KB, 8 of 15 over) or 512 px (median 289 KB, 12 of 15 over) is refused;
the vCard mirror and a room's vCard avatar alike; an OMEMO message to more
than about 1,630 devices with sessions (160 bytes a key) or 940 needing a
pre-key (278 bytes); a text body past some 256 KB, or 192 KB under OMEMO.
A XEP-0231 thumbnail (64 KiB raw at most, some 88 KB in base64), IBB
blocks, Jingle offers and bookmarks lists all fit. The outbox holds 8 MiB
not yet on the wire (`OUTPUT_CAP` in common.rs, `queued_out` in stats; the
browser's `bufferedAmount`): a send that would pass it is CLOSED at the
call and ends the stream, CLOSED io "the server is not reading", which the
session redials like any transport end, the stanza kept for the replay
(session.tcl Write). Writes have no timeout: the liveness rules end a
stalled stream, and a close or destroy cuts the socket under a parked
write. The session's Flush (the replay at Ready and the held queue) is
paced so a backlog on a slow link cannot reach the cap: it sends while
`queued_out` is under 1 MiB (FLUSH_LOW_WATER) and looks again 50 ms on,
through liveness's deadlines; a host's send goes out at once only
under the same mark, else it queues and the same recheck sends it. A
polite close does not send what is held: it waits, in order, for the
next session's Ready.

**Debugging, in detail.** The log is written through `jlog`, redacted by
`tacky/xmpp/base/redact.tcl`; `log set_enabled` and `log get_file` exist too, and
the native levels have `-<source>-debug-level` constructor options. The XML
console redacts credentials and includes stream headers and SASL. Its
backlog (`xml_console_backlog`, 0 by default) is per account, in memory
only, at most 2 MiB of text, returned as `backlog` (`{dir, xml, bytes,
ts}`, oldest first) in `xml_console`'s reply. `debugtap on` gives
`<Stanza>` events and `debugtap write` sends a raw stanza. Uncaught
callback errors reach `jlog` through `bgerror`. A dependency that will not
build is named by the goal that owns it (`make help`). A certificate
problem on a test server is `<CertificateUntrusted>` with its reason and
`sha256`.

**Builds, in detail.** A `make` goal typed on the host runs in the image
(`docker/run.sh docker/in-image.sh <goals>`); `HOST=1` runs it on the host.
Build trees are under `_build/` (`_build/linux/` in the container), outputs
under `dist/`. The floor (`make floor`) is the Rust crates, tacky-crypto,
the media backend and the shared extensions under `_build/ext/`
(`sqlite3`, `tackycore` as the package `tacky::core` 0.1 (one `Init`,
`Tackycore_Init`) with the keyring's commands,
`tackycrypto` as the package `tacky::crypto`, `tackyomemo` as the package `tacky::omemo` with the ratchet
linked in, `tackyolm`, `tackyotr` and `tackymtproto` as `tacky::olm`,
`tacky::otr` and `tacky::mtproto`). The archive also carries LibreSSL's libssl and libcrypto for
the media stack's DTLS. The webrtc backend's libwebrtc is fetched by
checksum into `_build/webrtc/<release>`; the datachannel one builds from the
submodule `tacky-media/third_party/libdatachannel`. A suite whose
prerequisite is missing prints `skip:` and passes; `REQUIRE=1` makes it
fail. `make floor-clean` keeps fetched sources, `floor-distclean` drops
them.

**Tests, in detail.** `make test` is `floor-test`: `test-rust`, each
extension's suite, the media backend's, `test-tacky`, `test-tackyd-json`,
`test-tk-example`, `test-lib`, `test-build` and `check-api`. `test-core`
runs six suites under `ext/core/tests/` (`test_stream`, `test_xml`,
`test_json`, `test_keyring`, `test_tls`, `test_net`, each a plain script
taking the extension's directory, e.g. `tclsh9.0 ext/core/tests/test_stream.tcl
_build/ext/core ?<relay>?`), each followed by its fault half under
`tests/c/fault_shim.c` (`deps.mk`'s `fault-shim`, preloaded so a suite
reaches the binding's answer to a panic below it rather than the real
call), then `tests/tcl/test_session.tcl` and the store's suites
(`test_storage_package.tcl`, `test_boot.tcl`, `test_profile_lock.tcl`,
`test_driver.tcl`). `test-sqlite3` runs `test_sqlite3.tcl` through SQL
against the reference databases in `ext/core/tests/fixtures/`, and
`test_sqlite3_provider.c`, SQLCipher's crypto provider called through its
table. `tests/run.tcl -skips` names every skipped test. The peers are
`mock_conn.tcl` (the server's side of the stream), `fakepeer.tcl`,
`xmlpeer.tcl` and `mock_rtc.tcl`. `tests/integration/bench_catchup.tcl` is
a benchmark, not a suite (run by name on the ejabberd rig; its header has
the command and the BENCH_* knobs): a catch-up of some 5,000 archived
stanzas with a phone's mix, timed stage by stage. `bench_reconnect.tcl`
beside it times a reconnect from `account enable` to the account's and
every room's `<CatchupDone>`, with nothing missed and with a backlog over
ten chats and a few rooms, as a timeline of events and IQ round trips; and
`tests/client/bench_catchup_page.tcl` is the walk's CPU per archived result
through mock_conn, no server, quick enough to run after every change (each
header has its command and knobs). `tests/client/catchup_fuzz.tcl` is the
catch-up's model-based fuzzer (a simulated server and archive against one
client; `test_catchup_fuzz.tcl` replays the seeds that once lost
messages). Its default events never start a walk from a stamp of ours (a
pending send, a wake), so a server clock behind ours could not cost a row
there and RVL-TCL M1 (2026-11-07) went unseen; `-wake 1` adds a sleep with
the link dead under it, a send the link lost, and room trims, and each run
counts its walks from a stamp (`fromStart`, the sweep's last line). What
it still does not model: SM, OMEMO, MUC/Sub, two rooms, gateways.
`tests/client/sm_fuzz.tcl` is stream management's (XEP-0198, sm.tcl):
a simulated server against one session, links cut with bytes in flight
either way, resumes granted or refused with or without an h, the host
handling and making durable at its own pace; `test_sm_fuzz.tcl` replays
the seeds that once had findings. Open there: answered-never-acked (a
fresh session drops an answered request from its replay and nothing says
`acked` for it).
Integration suites
(`tests/integration/`) are opt-in; `make test-integration` runs them
against a server already up (`XMPP_SERVER`, `SPOOF_SSL_CERT`, `XMPP_PORT`);
two rigs run side by side with their own `XMPP_PORT` and `XMPP_HTTP_PORT`
(say 6222 and 6280 for the second). `make coverage` counts each language
from its own tests; `coverage-all` instruments the extensions and merges.

**Hacking, in detail.** Give `tacky/core/wire.tcl`'s reply table the reply's type
when it is not a string. A getter is a bare noun or `get_x`, a setter
`set_x`, a predicate `is_x` or `has_x`. The handbook's prose: `docs/using.md`,
`docs/building.md`, `docs/debugging.md`, `docs/hacking.md`;
`docs/modules/<module>.md` is spliced after that module's signatures (none
yet); `docs/guides/NN-title.md` are the guides, each starting with its
`## Title`; `docs/order` is the modules' order. Keep `docs/` plain: short
sections, lists and examples, no cross-links.
