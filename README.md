# libtacky

An XMPP client library in Tcl 9, Rust and C. It holds the protocol, the
local store, end-to-end encryption, calls and file transfer. Apps talk to it
through one JSON API. Tcl programs and gateways load its packages directly.

Version 1.5. Licence GPL-3.0-only.

Copyright (c) 2026 Another Foundation MTÜ. Code from other projects and
contributors stays under its authors' own notices.

## What you get

- `dist/libtacky.a`: the whole library, Tcl included, behind `embed/tacky.h`.
- `dist/tackyd-json`: the same library over stdin and stdout; for Windows
  `dist/tackyd-json.exe` (`make docker-windows`).
- A wasm build for a browser worker (`make wasm`).
- Builds for Linux, Windows, Android and iOS (`platforms/`).
- Tcl packages under `tacky::*`: session, client, component, HTTP, and
  the OTR, MTProto and Matrix protocol layers.
- `dist/tackyd`: runs a Tcl program with no Tcl installed.
- Native crates with C ABIs: tacky-core, tacky-crypto, tacky-keyring,
  tacky-omemo, tacky-olm, tacky-otr, tacky-mtproto, tacky-livekit, tacky-openpgp,
  tacky-media.

The API is described once, in `schema/tacky.schema.json`: 74 modules, 720
methods, 272 events, 273 types. **[HANDBOOK.md](HANDBOOK.md)** documents all
methods, 272 events, 273 types. **[HANDBOOK.md](HANDBOOK.md)** documents all
of it, with the Tcl reference and the guides under `docs/`. The handbook
(`make handbook`) and the host bindings are generated from the schema.

## Features

- One store per account, encrypted (SQLCipher, keys in a sealed keyring) once
  the app calls `storage encrypt`; before that it is plain SQLite, passwords
  included
- A message is acknowledged only after it is stored
- SASL2, Bind 2, FAST, SCRAM with channel binding
- Stream management with resume, CSI, reconnects
- Entity Capabilities 2.0, Happy Eyeballs, authentication pipelining
- TLS through rustls, certificate pins, no plaintext fallback
- STARTTLS, direct TLS and WebSocket
- SOCKS5 proxy, Tor and I2P per account
- OMEMO 0.3 and OMEMO 2 under one identity
- OMEMO automatic trust management (XEP-0450)
- OTR v3 secret chats with SMP, announced to the contact's devices
- Telegram secret chats through a gateway
- Matrix end-to-end encryption (Olm, Megolm, SAS verification) through a
  gateway
- OpenPGP (XEP-0373, XEP-0374), and Delta Chat through a mail gateway:
  experimental, off until an account turns them on
- Group chats (MUC), bookmarks, archive (MAM) with catch-up
- Room hats, mention notifications, invitation links, spaces
- Replies, reactions, corrections, retractions, mentions
- Polls (Fluux's `urn:fluux:poll:0`), stickers, silent messages
- Publish-subscribe on any service, microblogging
- WebXDC apps, online meetings
- HTTP upload and Jingle file transfer, encrypted
- Audio and video calls, group calls (Muji)
- XEP-0114 components for gateways and bots

[docs/features.md](docs/features.md) has one row per specification with its
status. The gateways to Matrix and to mail (Delta Chat) are programs of their
own and are not released yet. Our own extensions (`https://ns.another.im/*`) are specified under
[docs/protocol/](docs/protocol/README.md); [docs/out-of-standard.md](docs/out-of-standard.md)
tells in plain words what we do outside the standards.

| status | meaning | specifications |
|---|---|---:|
| 🔵 MOSTLY | implemented and tested, not checked by hand against other software | 163 |
| 🟡 WIP | partly implemented or partly tested | 16 |
| 🔴 TODO | not implemented, at most reserved in the API | 0 |
| 🟢 DONE | checked by hand; set by a maintainer | 30 |
| ⛔ NOT SUPPORTED | deliberately not implemented | 2 |

## How it fits together

```
 app (libtacky.a), tackyd-json, or a browser worker (wasm)
   │  JSON  ["module","method",{args},token] →   ["result"|"error",token,…] ←
   ▼
 embed/tacky.c      one backend thread, one Tcl interpreter
   ▼
 tacky/core/wire    dispatch through the schema's allow-list
   ▼
 tacky/xmpp/client  one module per area (account, roster, message, muc, …)
   ├── tacky/xmpp/session   the XMPP session, in Tcl
   │     └── tacky::core    tacky-core (Rust): DNS, connect, TLS, XML
   ├── tacky/core/storage   one store per account, SQLCipher once encrypted
   ├── tacky::core::keyring tacky-keyring (Rust): the key vault
   ├── tacky::omemo         tacky-omemo (Rust): the OMEMO ratchet
   ├── tacky::olm           tacky-olm (Rust, vodozemac): Olm and Megolm
   ├── tacky::otr           tacky-otr (Rust): OTR v3's keys and SMP
   ├── tacky::mtproto       tacky-mtproto (Rust): MTProto 2.0 end-to-end
   ├── tacky::openpgp       tacky-openpgp (Rust, rPGP): OpenPGP keys and messages
   ├── tacky/http           HTTP/1.1 in Tcl
   └── tacky::media         calls: webrtc | datachannel | host | remote

 tacky/xmpp/services/component  an XEP-0114 component, no client loaded; its lease for standby instances
```

- Rust reads untrusted bytes and holds keys: the stream, TLS, parsers,
  crypto, OMEMO.
- C binds each crate to Tcl, and runs media (libwebrtc or libdatachannel).
- Tcl is everything that means something: the session, the client, the
  store, HTTP.

Calls use one native media backend per build, chosen by `MEDIA_BACKEND`.
[ROBOTS.md](ROBOTS.md) has the full layout and the reasons behind it.

## Status and tests

The API is stable. A change that breaks a host comes with a new major
version.

Unit suites run against in-process peers: a fake server with real SCRAM,
TLS and WebSocket, a stream relay, fault shims for the C bindings, and
reference vectors for the ratchet. Integration suites (`tests/integration`)
run against a real server in a container, with OMEMO echo bots beside it.

Integration results for 1.5, 2027-01-02, every suite on each server,
several rigs side by side, with anotherim-server's modules beside ejabberd and
Prosody:

| server | passed | failed | skipped |
|---|---:|---:|---:|
| ejabberd 26.12 | 955 | 0 | 121 |
| Prosody 13 | 901 | 0 | 175 |
| Openfire, anotherim-server's build | 814 | 1 | 275 |
| MongooseIM 6.13.0 | 779 | 1 | 310 |

The one on Openfire is a limit of that server. The one on MongooseIM passed in
three repeats. Two small mends of the library came after most of this run: the
suites of what they touch were run with them, voice channels on ejabberd and
Prosody, encrypted rooms on all four servers, and none failed.

[docs/tests.md](docs/tests.md) says more of these runs and has the figures by
component: code, tests, coverage. [docs/rigs.md](docs/rigs.md) has the suites
run and skipped on each server.

Of the specifications, 30 are marked DONE: a maintainer has checked them by
hand. The others are tested by the suites above alone.

<!-- stats:overview -->
| language | what it is | code | share | tests | coverage |
|---|---|---:|---:|---:|---:|
| **Tcl** | the client: everything it does, over the parts below | **176,629** | **76 %** | 329,912 | 98.9 % |
| | – messages, chats, files, notifications | 48,053 | 21 % | | 99.7 % |
| | – encryption: devices, trust and keys, over the crates | 28,737 | 12 % | | 98.6 % |
| | – rooms, MUX | 16,706 | 7 % | | 96.9 % |
| | – calls | 14,986 | 6 % | | 99.8 % |
| | – gateways and other networks | 10,189 | 4 % | | 97.7 % |
| | – accounts, session, storage, contacts, the rest | 57,958 | 25 % | | 99.2 % |
| **Rust: core** | `tacky-core`, `tacky-keyring`: network, TLS, the XML stream, the key vault | **16,854** | **7 %** | 9,084 | 98.1 % |
| **Rust: separate crates** | `tacky-crypto`, `tacky-livekit`, `tacky-mtproto`, `tacky-olm`, `tacky-omemo`, `tacky-openpgp`, `tacky-otr`: a C ABI each, usable without libtacky | **10,830** | **5 %** | 11,940 | 98.9 % |
| **C: bindings** | `ext/`: the core and the crates as Tcl commands | **10,704** | **5 %** | 6,179 | 97.4 % |
| **C, C++: media** | `tacky-media`, `ext/media`: sound and video, over libwebrtc or libdatachannel | **18,007** | **8 %** | 14,526 | -- |
| **total** | | **233,024** | | **371,641** | |
<!-- /stats:overview -->

Lines of code without blanks, comments and generated files. Coverage by the
tests: procedures called for Tcl, lines run for Rust and C; sound and video
are not measured.

<!-- stats:summary -->
233,024 lines of code, 371,641 lines of tests (48,268 of them integration suites), 18,366 test cases. Coverage: Tcl 98.9 % procs · Rust 98.5 % lines · C 97.3 % lines (`make coverage-all` on 2027-01-01 at commit `v1.5-rc9-30-g190ce2f14`).
<!-- /stats:summary -->

## Building

Everything builds in libtacky's container image. The machine needs git and
docker or podman.

```sh
git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
cd libtacky
make all test               # build, run every suite that needs no server
make all test REQUIRE=1     # the gate: a missing prerequisite fails
```

### Options

Pass them to `make`, for example `make all WITH_OLM=1 WITH_LIVEKIT=1`.

| option | default | what it adds |
|---|---|---|
| `MEDIA_BACKEND` | `webrtc` | calls: `webrtc`, `datachannel` or `none` |
| `WITH_OMEMO` | 1 | OMEMO |
| `WITH_OPENPGP` | 0 | OpenPGP |
| `WITH_CHATMAIL` | as `WITH_OPENPGP` | Delta Chat; needs `WITH_OPENPGP` |
| `WITH_OLM` | 0 | Matrix encryption |
| `WITH_LIVEKIT` | 0 | calls over a LiveKit server, MUX voice channels |
| `WITH_MATRIXRTC` | 1 if both are on | Matrix calls; needs `WITH_OLM` and `WITH_LIVEKIT` |
| `WITH_OTR` | 0 | OTR secret chats |
| `WITH_MTPROTO` | 0 | Telegram secret chats |

An account has OpenPGP and Delta Chat off until they are turned on for it.
`make config` prints what a build has in it.

### Targets

| target | what it does |
|---|---|
| `make`, `make dist` | build everything; `dist/libtacky.a` |
| `make tackyd-json`, `make tackyd` | the two executables |
| `make test` | every suite that needs no server |
| `make test-tacky-prosody`, `-ejabberd`, `-mongooseim`, `-openfire` | integration suites against a server in a container |
| `make coverage-all` | the coverage run behind [docs/tests.md](docs/tests.md) |
| `make audit` | every `Cargo.lock` against the RustSec advisory database (`audit.toml` is the allow-list); in `make gate` |
| `make docs` | handbook, README numbers, DOAP file, Rust API docs |
| `make handbook` | [HANDBOOK.md](HANDBOOK.md), from the schema and `docs/` |
| `make help` | every target |

More in [docs/building.md](docs/building.md).

## Using it

An app links `embed/tacky.h` and speaks JSON:

```c
tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud);
void   tacky_send(tacky *t, const char *json, size_t len);   /* ["module","method",{args},token] */
void   tacky_destroy(tacky *t);                              /* replies and events arrive at emit */
void   tacky_destroy_wait(tacky *t, unsigned int max_ms);
```

An app that keeps its data turns the store's encryption on at its first
start: `["storage", "encrypt", {"key": "<32 bytes, base64>"}, 1]`
([docs/using.md](docs/using.md), Storage layout). The library does not do it
by itself.

A Tcl program loads the packages, from a built checkout or through
`dist/tackyd`:

```tcl
package require tacky::xmpp::component
set h [tacky::xmpp::component new -domain gateway.example.org -secret $secret \
           -host 127.0.0.1 -port 5347 -command onEvent]
tacky::xmpp::component connect $h
```

`examples/component/echo.tcl` is a complete component;
`tacky::xmpp::mucservice` makes one a multi-user chat service over a
backend of the host's (tacky/xmpp/services/mucservice/README.md). The handbook,
[HANDBOOK.md](HANDBOOK.md), documents every method, event and Tcl command.

The settings, with their defaults, are in [docs/settings.md](docs/settings.md).
