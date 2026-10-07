# ROBOTS.md: for AI agents working in libtacky

The architecture first, then where things are, the rules (not optional),
how a XEP is added, the decisions behind the current shape and the work in
flight, how to work here efficiently, the open findings of the audits and
probes, and the details the human docs leave out. The handbook of the API a host speaks is [HANDBOOK.md](HANDBOOK.md).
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
   │              ::tacky::wire::boot with the host's sink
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
   ├── tackyomemo ─ tacky-ratchet (Rust): the OMEMO ratchet; device lists,
   │             bundles, trust and the stanzas are omemo.tcl's
   └── tacky::media: webrtc | datachannel | host | remote backend for calls
```

**One contract.** `schema/tacky.schema.json` lists every module, method,
argument, reply, event and type. The dispatch allow-list, the handbook
and a host's TypeScript or Swift bindings are generated from it; a method
not in the schema does not exist. Methods are `snake_case`, events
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
- `native/tacky-xmpp/src`: the XMPP session (stream, auth, SM, transport).
  `native/tacky-core/src`: runner, TLS, C ABI. `tacky-keyring`: the vault.
  `native/tacky-crypto`: the primitives (digests, HMAC, HKDF, PBKDF2, AES,
  X25519) the tackycrypto package, SQLCipher and the ratchet run on.
  `native/tacky-ratchet`: OMEMO 0.3's X3DH, Double Ratchet and XEdDSA,
  with a C ABI; everything else of OMEMO is `lib/taco/modules/omemo.tcl`.
- `ext/*`: the C Tcl bindings for the Rust crates, SQLCipher and TLS.
  `embed/`: the host-facing C API (`tacky.h`), the daemon `tackyd.c` that
  hosts it on stdin/stdout, and `tclimage.tcl`, which zips `lib/` into the
  archive.
- `schema/tacky.schema.json`: the wire contract. `tools/api/`: its checker and
  generators; `HANDBOOK.md` (the signatures from the schema, the prose from
  `docs/`) comes from it.
- `tests/taco/`: the Tcl suites (`mock_conn.tcl`, `fakepeer.tcl` and
  `xmlpeer.tcl` are the peers). The Rust tests are in each crate's
  `tests/`.

## Rules

1. **Build and test only in the container** (`docker/run.sh …`), with every
   core (`make -j$(nproc)`, `tests/run.tcl -j $(nproc)`). The gate is
   `docker/in-image.sh all test REQUIRE=1`: a missing prerequisite fails,
   it never skips.
2. **Never start real XMPP servers or other containers** unless asked. Use
   the in-process peers.
3. **The wire contract.** A method not in the schema does not exist. Add it
   to `schema/tacky.schema.json` with a doc string, run `make gen-api`, and
   commit the regenerated files.
   `make check-api` must pass. Every method is `snake_case` (the older camelCase
   ones were renamed before the API froze, and check-api refuses a new one),
   events `<PascalCase>`, types `PascalCase`. Generated files (`HANDBOOK.md`,
   `lib/tackywire/methods.tcl`, `tacky_ffi.h`) are never edited by hand.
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

## Decisions and direction

**The shape (2026-10-05 to 10-07).** `native/` holds the libraries and knows
no Tcl, not even in comments (`make check-native-neutral` enforces it).
Each native part has one binding directory under `ext/` with its C glue
and Tcl side by side; `lib/` is the Tcl packages; `embed/` is the C a host
links. The long-term rule: C is only glue between Tcl and Rust. The
superproject that once held clients and libraries is gone; separable parts
become their own repositories. Candidates to split out once their ABIs
settle: `native/tacky-crypto` and `native/tacky-ratchet`.

**libtacky does not know its hosts (2026-10-07).** No code, check or
generator here names a client application. The schema has no per-method
`hosts` list. `tools/api/api.py gen --ts FILE --swift FILE` writes typed
bindings for any host that asks; hosts run it from their own checkout of
libtacky. The generated TypeScript imports `Args` and `JsonValue` from
`../frames.js` and the Swift relies on a host-side `JSONValue` and
`TackyBackend`: that is the bindings' contract with a host, not knowledge
of one. `tests/taco/test_wire_surface.tcl` drives every request and notify
of the schema, with no client involved.

**The stream core rework (pending, started 2026-10-07).** The user's ruling:
putting the XMPP session in Rust was a mistake. Rust keeps only what Tcl
cannot do well: resolving (SRV, host-meta), connecting (TCP, STARTTLS,
direct TLS, WebSocket), TLS (rustls, pins, exporter bytes for channel
binding and FAST), the bounded XML reader and writer, a monotonic clock
(`tacky::stream now`), the keyring, the sans-io TLS object for HTTP.
Everything from stream features on moves to Tcl under `lib/taco/session/`:
SASL and SASL2, SCRAM, FAST, OAuth, bind and Bind 2, stream management,
CSI, liveness, reconnection, the console. The seam `tacky::session` keeps
its commands and event dicts field for field, so `connection.tcl` does not
change. Branch `feat/stream-core` (worktree `wt-stream`), contract in
`lib/taco/session/README.md` on that branch, ABI in
`native/tacky-core/include/tacky_stream.h`. Milestones: M1 the ABI and the
element view (no JSON at the Tcl boundary), M2 the Tcl session, M3 the
browser transport, M4 delete `native/tacky-xmpp`, the `Backend` trait and
the JSON tree commands, M5 the gate. The gate is the integration suite at
the merged develop's counts (Prosody 134/0/10, ejabberd 130/0/14), twice,
then an alpha bump. There is no switch between old and new: flip and delete
in one go. Until then do not invest in tacky-xmpp beyond keeping it
working; design new protocol work for Tcl. After the stream core, the
keyring's JSON boundary (`tackykeyring::call METHOD JSON`) becomes a typed
C ABI on its own branch, and tcllib's json leaves the archive.

**OMEMO (2026-10-07).** The ratchet is Rust, `native/tacky-ratchet`: X3DH,
the Double Ratchet, XEdDSA, OMEMO 0.3's framing and payload cipher, over
tacky-crypto, with a C ABI bound by `ext/tackyomemo`. Everything else (device
lists, bundles, trust, stanzas) is `lib/taco/modules/omemo.tcl`.
libomemo-c and the old C tacky-omemo are deleted; upgrading from them means
a new OMEMO identity. picomemo is not a dependency: it is the vendored test
oracle under `native/tacky-ratchet/tests/picomemo`, built only by
`cargo test --features oracle` (ask before removing it). Only the legacy
profile is spoken (`omemo.tcl`'s `PROFILES {legacy}`); OMEMO 2
(`urn:xmpp:omemo:2`) is designed for, including both profiles live under
one identity key, but postponed. The reserved `autotrust` module
(XEP-0450) was folded into `omemo auto_trust`, `omemo set_auto_trust` and
`omemo <TrustSynced>`.

**Crypto (2026-10-07).** `native/tacky-crypto` (RustCrypto: digests, HMAC,
HKDF, PBKDF2, AES-CBC/CTR/GCM, X25519, Ed25519 to X25519) under a C ABI
replaced LibreSSL for the `tackycrypto` package (`ext/tackycrypto`),
SQLCipher's provider and the ratchet. LibreSSL stays only for
libdatachannel's DTLS, built and patched privately inside
`native/tacky-media`; rustls has no DTLS. New crypto goes on tacky-crypto,
never on libcrypto calls. The bar for crypto code is 100 % line coverage.

**Media (2026-10-07).** The former another-rtc repository is folded back in
as `native/tacky-media`: two implementations of one C ABI,
`tacky_media.h`. `webrtc` is `libtackymedia_webrtc.so` over a prebuilt
libwebrtc, opened by path; `datachannel` is libtackymedia over
libdatachannel, rtc-ma (audio) and rtc-mv (video). One per build
(`MEDIA_BACKEND`); `ext/tackymedia` binds the header once for both. The
old names (another-rtc, fartc) are read as aliases for one release only.
libdatachannel's ICE URL parser cannot read bracketed IPv6; the fix is a
local patch under `native/tacky-media/patches/`, with no upstream PR (the
user's ruling). Re-check it when the submodule pin moves.

**Tools and docs (2026-10-07).** `tools/` is the minimum in use:
`api/api.py` (check, gen, format) with `tcl.py` (the Tcl reader and
`methods.tcl`), `docs.py` (HANDBOOK.md) and `bindings.py` (TS, Swift);
`stats.py` (the README's tables, REPORT.md); `doap.py`; `cov-union.py`;
`check-core-header.py`. There are no tests of the tools: check-api and the
`--check` modes are the guard. `docs/` is for people: short sections,
lists, examples, no cross-links and no asides. Dense detail lives here.
README stats: the total row splits code by language (Tcl, C/C++, Rust),
leaves *everything else* out, and lists components lib/, then ext/, then
the rest (`display_order`, `TOTAL_LANGS` in stats.py).

**Releases.** Tags `v1.0.0-alpha1` to `alpha5`; alpha5 (2026-10-07) is
pushed. The API is frozen except where the user accepts a break (it is
still alpha); a break bumps the alpha. Release native libraries (the
AppImage's above all) are built in a Rocky Linux image for an old glibc
floor (the user aims at 2.35; Rocky 9 gives 2.34); a Debian-built library
is not release material. Check with `objdump -T | grep GLIBC_`.

## Working here efficiently

- Everything that builds, tests or generates runs in the container
  (`docker/run.sh ...`), even a Python tool. Git runs on the host.
- Parallel work: one git worktree per task beside the checkout
  (`git worktree add -b <branch> ../wt-<name> develop`), seeded with
  `cp -a <a built checkout>/_build` (about 24 GB, a minute or two).
  `docker/run.sh` mounts the worktree it runs from at `/src`, so the baked
  `/src` paths in `_build` stay valid and builds stay incremental. Merge
  into develop afterwards and run the gate once on the merged tree.
- A worktree's `.git` file points outside `/src`, so git fails in the
  container and `tools/stats.py` falls back to counting files on disk (the
  wrong numbers). Mount the main checkout's `.git` at its own path:
  `LIBTACKY_RUN_ARGS="-v <main>/.git:<main>/.git:ro" docker/run.sh bash -c
  'git config --global --add safe.directory /src; ...'`.
- Tcl suites: `docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v
  -j 8 test_x.tcl'`. Rust: `cargo test --offline` with
  `CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target`;
  after a Rust change rebuild the binding (`docker/run.sh docker/in-image.sh
  tackycore`).
- Use every core: `JOBS` defaults to `nproc`; never pass a lower `-j`.
- Parallel shell calls share one working directory: use absolute paths and
  `git -C`, never a `cd` another call could race.
- Integration rigs (`tests/servers/with_prosody.sh`, `with_ejabberd.sh`) run
  on the host from the checkout root. `run.tcl -integration` takes one suite
  name and ignores the rest. The Prosody rig needs `PROSODY_MODULES_CACHE`
  in a directory you own. The two rigs run side by side with
  `XMPP_PORT=6222 XMPP_HTTP_PORT=6280` on the second. Server logs drop lines
  under load; trace from the client instead (`conn console_backlog 400`,
  then `conn console 1`). Prosody's community `mod_sasl2_bind2` advertises
  CSI inline without `mod_csi`; the session holds its CSI word briefly after
  a SASL2 success because of it.
- Timing in suites: assert bounds, not the clock. `make test` runs every
  suite at once, so wall-clock assertions fail under load.
- Commits are signed. If a repository's `user.signingkey` names a key you
  cannot read, point it at your own before committing. One descriptive
  paragraph per commit, no `Co-Authored-By` (rule 5).
- Work goes on `develop` or a branch off it. Leave other people's checkouts
  and branches with uncommitted work alone.

## Open findings

What remains open of the audits of 2026-10-02 and 2026-10-05 (both files
are folded in here and gone), re-checked against develop on 2026-10-07,
plus what the offline probes of that day found. Everything fixed or moot is
left out; tacky-xmpp's findings are left out too, since the stream core
rework replaces that code (its requirements R1..R24 carry them). Paths are
as of develop 9c23843b; line numbers drift. Each fix gets a failing-first
test (rule 4).

**Wire and probes.**
- `account link_device` and `account oauth_begin` stay silent for 1.5 s and
  more with junk string arguments (likely a network wait; unconfirmed).
- After `conn set_online 0`, `account disable` and similar, requests to that
  account wait instead of answering; decide whether the offline hold should
  answer a token.

**OMEMO, `lib/taco/modules/omemo.tcl`.**
- `accept_identity` pins `new_key`, the last key claimed, not the one the
  user was shown; it takes no fingerprint (~5182; `new_key` overwritten at
  SetBundle ~2490 and Unwrap ~2686).
- A key exchange from anyone who can send from the peer's JID flips the
  device to compromised (Unwrap ~2686); SetBundle ~2490 also overrides an
  explicit *untrusted* when a fetched bundle carries another key (reachable
  through `reset_sessions`). Undocumented.
- Duplicate device ids in a list are kept and wrapped twice
  (deviceListFromNode ~405, Encrypt ~2534).
- Signed pre-key rotation stops while the clock is behind the stamp
  (Maintain ~1158, no `now < Rotated` case); a clock stepped back also
  blocks heals for the whole step (Heal ~4111).
- Peer-chosen device ids grow state: Unwrap checks the sid's range only,
  never the sender's list (~2637), and each heal adds a HealAt entry kept
  across disconnects (~4115, ~1286).
- Own-device prunes bypass the bundle-before-list hold (FlushOwnPrunes
  ~2156, retireDevice ~1567).
- Room sends get no send-time bundle re-ask (EncryptRoom ~3978; only
  EncryptWith ~2873 has RefetchForSend).
- Two `<encrypted/>` of one namespace, or a malformed one, vanish in a live
  chat with a log line only (FindEncrypted ~3066, DispatchDecrypt ~3282); no
  placeholder.
- Header to-do: blind trust follows the server's device list (~2328);
  `media_encrypt_with` reuses the caller's key and IV (~143).

**OMEMO, `native/tacky-ratchet`, `ext/tackyomemo`, `ext/tackycrypto`.**
- Secrets not wiped: chain_step's HMAC Vecs (session.rs ~546), skipped keys
  (Zeroize without ZeroizeOnDrop, ~135), the `to_bytes` Vecs, unwrapped key
  material, `tackyomemo.c` PayloadSealCmd's stack `material[32]` (~630).
- `aead_seal` leaves nonce uniqueness to the caller, undocumented
  (`tackycrypto.c` ~29, AeadCmd ~282).

**Messages, drafts, push, social (`lib/taco/modules/`).**
- A retraction leaves the downloaded attachment and its key row on disk
  (messagestore.tcl applyRetract ~1091; callers message.tcl ~4451, ~5837).
- One room occupant can evict everyone's pending patches (cap 500 per chat,
  no per-sender cap; messagestore.tcl ~1024).
- A thread-scoped first open pages from the chat's oldest id (message.tcl
  ~4761).
- `reaction_is_one_emoji` accepts unassigned, private-use and lone-surrogate
  code points (message.tcl ~6420).
- `MentionsMe` does not strip an xmpp: URI's `?query` (message.tcl ~6318).
- The debug tap does not blank `<password/>` or `<secret/>` (debugtap.tcl
  ~56; `RedactXml` in jlog.tcl is used for the log file only).
- A replayed sealed draft comes back after a restart: `Cleared` is in memory
  only (chatsync.tcl ~221, ~747, ~829).
- Old drafts-key items are never retracted after an identity renewal
  (chatsync.tcl PublishOwnKey ~1077).
- A refused fpush enable is recorded as sent (push.tcl ~500, ~668).
- The default room push level discloses rooms and nicks to the App Server;
  undocumented (push.tcl ~62).
- PEP avatar-metadata and nick events from strangers are acted on
  (pubsub.tcl ~147, avatar.tcl ~342, nick.tcl ~136).
- IQ answer keys and the blocklist keep IDN A-labels while comparisons
  decode them (iq.tcl ~155, blocking.tcl ~91; register.tcl ~676 compares
  with `string equal -nocase`).

**Files and calls (`lib/taco/modules/`).**
- A download without `-from` combines every sender's expected hashes, so a
  stranger's bogus hash blocks a hash-less share; `uncache` never drops
  them (file.tcl ~985, ~2084).
- Room hash records are keyed by room/nick, so a reused nick is judged as
  the old sender (message.tcl ~7055, ~6135).
- Whole files are read into memory to verify and land (file.tcl ~833, ~456;
  jinglefile.tcl ~1691).
- A file offer's thumbnail is fetched from the offerer before acceptance,
  whatever the autofetch policy, and HandleSessionInitiate has no stranger
  check (jinglefile.tcl ~589, ~460; compare calls.tcl ~1609).
- The caller side of an ICE restart applies the responder's description as
  an offer (calls.tcl ~2564); the datachannel backend declares no
  `iceRestart` (tacky_media.h ~406).

**Media (`native/tacky-media`, `ext/tackymedia`, `lib/tackymedia`).**
- Logs unredacted: libwebrtc's (ICE pwd at info; webrtc/logging.cc ~68),
  libdatachannel's (ice-pwd, and a TURN URL with credentials at ERROR,
  which also becomes an error event's reason; src/tacky_media.c ~141, ~1353,
  ~155), and none in lib/tackymedia.
- webrtc: statics destroyed at exit under live threads (webrtc_backend.cc
  ~36, video.cc ~308); dataChannel open/dataLow can be emitted twice
  (~339, ~196); `GetStringUTFChars` unchecked (android.cc ~77); LocalObs may
  drop the last PeerConnection ref inside libwebrtc's callback (~94,
  unverified).
- libtackymedia: peer-created tracks and channels leak when the pc closes
  before poll (~930, ~839); capture starts before its volume is set, result
  ignored (~1760); a track with several VP8 payload types is refused
  (~1902); `log_level` unchecked at open (~1180); a log flood under a global
  lock on the audio thread during DTLS warm-up (rtc-ma/src/rtcma_track.c
  ~508).
- rtc-ma: Opus payloads over 1500 B dropped (counted; rtcma_internal.h
  ~120); about 46 KB of stack on the playback thread (rtcma_audio.c ~415).
- rtc-mv: the stream sweep disconnects a live reader, so a second backend
  on one frame dir freezes views (rtcmv_stream.c ~448); V4L2
  `bytesperline` unchecked (over-read; rtcmv_camera_v4l2.c ~284); REMB has
  no ceiling and is applied under the registry lock (rtcmv_sender.c ~76,
  rtcmv_reg.c ~69); keyframe-gate edge cases (rtcmv_receiver.c ~122, ~200);
  reordering across a frame boundary costs a frame (rtcmv_rtp.c ~360); any
  VP8 parse failure taken as padding (rtcmv_receiver.c ~239); attach chains
  handlers again and leaks on a thread-creation failure (~327, ~329,
  rtcmv_sender.c ~265); V4L2 error paths do not recover and the device
  path is cut at 63 bytes (rtcmv_camera_v4l2.c ~126, ~143, ~174, ~199); a
  mid-call camera unplug raises no host event; frame-size arithmetic could
  wrap on 32-bit (framestream_internal.h ~21).
- ext/tackymedia: `view.c` keeps g_views and g_next_id without a mutex
  (~58); the log sink re-registered from another thread runs queued lines
  in the wrong interp (tackymedia.c ~239, ~869); libdatachannel threads can
  log after Tcl_Finalize (~259).

**Build.** No `cargo audit` or `cargo deny` in the gate; no
`-D_FORTIFY_SOURCE` or `-fstack-protector` in any C build.

## Details the handbook leaves out

The handbook's prose (`docs/`) is kept short for people; what an agent needs
beyond it is here.

**The C API.** `libtacky.a` holds C++ (the archive's own runtime; the webrtc
backend is loaded at run time), hence the C++ linker. The backend defaults
to `-transient 1`, a profile deleted on exit. The emit callback's bytes are
invalid once it returns; it must not block. After `tacky_destroy` returns no
callback fires, so `ud` may be freed. `make host-swift` wraps the same three
functions for Swift.

**tackyd-json.** The count is bytes, not characters. A count that is not a
decimal number means the stream is out of step (a writer that counted
characters); the daemon says so on stderr and exits. On EOF or a signal
every session closes with a stream footer, then exit 0.

**The wire, in detail.** Only the schema's methods are dispatched. Dispatch
refuses, with an error reply on the token (or a Tcl error, which becomes
`error <MethodError>`, without one): an unknown module or method, a
callback-shaped key (`command`, `onerror`, `progress`, `*callback`), a
missing required argument (`null` and `""` count as missing), and a value
that is not of its type where the schema's type can be checked (int,
double, bool, list, a list of ints or of objects, dict; for an optional
argument `null` and `""` mean "not given" and skip the check). The required and typed
arguments are generated into `lib/tackywire/methods.tcl`. Other unknown
arguments pass through. `base64` arguments are
decoded to bytes before dispatch; `bool` takes `true`/`false`, `1`/`0` and
their string forms; otherwise the backend is untyped on the way in (`5` and
`"5"` are the same). A notify sent with a token gets an error reply only
when it fails synchronously; otherwise the token is never answered. `pull`
exists on `conn`, `message`, `omemo`, `otr` and `setting` and re-fires the
named event with the current value. In process (`tackydriver`), Tcl keys
take a `-` and event names `<>`, a reply goes to `-command`, an error to
`-onerror`, else to `error <MethodError>`; the schema's allow-list does not
apply there.

**Storage.** Roots are created mode 0700 where file modes exist. Each
account's store is `<jid>.aps`; the data key is sealed in `<store>.keys`
(Argon2id) under a passphrase, a PIN or a device key (the `storage`
module). `storage status` may also say `pending-encrypt` or
`pending-decrypt`: a requested migration runs first, reported by
`storage <MigrateProgress>`, dropped by `storage cancel_pending`.

**Sign-in, in detail.** `account add` stores the account before anything is
verified, hence `account remove` on `<AuthError>`. `<ConnError>` retries
show as `<State>` `waiting` with `retry_in`. `trust_certificate` pins that
exact certificate by `sha256`; `ignore_certificate_errors` accepts any on
that host for seven days. Registration is XEP-0077, one session per
`token`; `register connect` takes the server's `preauth` from an invitation.
A server behind a proof of work puts an XEP-0158 `SHA-256` field in the
form whose label is the hex suffix `sha256(from + counter)` must end with;
the native solver answers it. `account link_device` is XEP-0484 and answers
with the JID, mechanism and WebSocket URL as well as the URI; `account add`
with `token` and `token-mechanism` does the same as `add_from_uri`. After
the first session each device has its own FAST token. A refused token is
kept when `relink` is 1 (a server refusing by mistake must not lock the
device out); `add_from_uri` with a new link replaces it. `add_from_uri` also
takes an XEP-0445 invitation (`xmpp:domain?register;preauth=TOKEN`), held
for the next `register connect` to that domain, so no proof of work is
asked.

**Debugging, in detail.** The log is written through `jlog`, redacted by
`lib/taco/redact.tcl`; `log set_enabled` and `log get_file` exist too, and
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
(`sqlite3`, `tackykeyring`, `tackycore` with `tackyxml` and `tackytls`,
`tackycrypto` as the package `tackycrypto`, `tackyomemo` with the ratchet
linked in). The archive also carries LibreSSL's libssl and libcrypto for
the media stack's DTLS. The webrtc backend's libwebrtc is fetched by
checksum into `_build/webrtc/<release>`; the datachannel one builds from the
submodule `native/tacky-media/third_party/libdatachannel`. A suite whose
prerequisite is missing prints `skip:` and passes; `REQUIRE=1` makes it
fail. `make floor-clean` keeps fetched sources, `floor-distclean` drops
them.

**Tests, in detail.** `make test` is `floor-test`: `test-rust`, each
extension's suite, the media backend's, `test-tacky`, `test-tackyd-json`,
`test-tk-example`, `test-lib`, `test-build` and `check-api`.
`tests/run.tcl -skips` names every skipped test. The peers are
`mock_conn.tcl` (the server's side of the stream), `fakepeer.tcl`,
`xmlpeer.tcl` and `mock_rtc.tcl`. Integration suites
(`tests/taco_integration/`) are opt-in; `make test-integration` runs them
against a server already up (`XMPP_SERVER`, `SPOOF_SSL_CERT`, `XMPP_PORT`);
two rigs run side by side with their own `XMPP_PORT` and `XMPP_HTTP_PORT`
(say 6222 and 6280 for the second). `make coverage` counts each language
from its own tests; `coverage-all` instruments the extensions and merges.

**Hacking, in detail.** Give `lib/tackywire`'s reply table the reply's type
when it is not a string. A getter is a bare noun or `get_x`, a setter
`set_x`, a predicate `is_x` or `has_x`. The handbook's prose: `docs/using.md`,
`docs/building.md`, `docs/debugging.md`, `docs/hacking.md`;
`docs/modules/<module>.md` is spliced after that module's signatures (none
yet); `docs/guides/NN-title.md` are the guides, each starting with its
`## Title`; `docs/order` is the modules' order. Keep `docs/` plain: short
sections, lists and examples, no cross-links.
