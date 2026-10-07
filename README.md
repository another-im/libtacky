# libtacky

An XMPP client library in Tcl 9, Rust and C. The protocol, the local store,
end-to-end encryption, calls and file transfer live here, behind one JSON
wire API that apps speak, and as Tcl packages that programs and gateways
load directly. No client of libtacky speaks XMPP itself.

Version 1.0.0, alpha: the wire API is frozen but may still change before
1.0.0 proper. Licence GPL-3.0 (`LICENSE`).

## What you get

- **A backend for apps.** `dist/libtacky.a` is the whole library with its
  Tcl interpreter inside, driven through three C functions
  (`embed/tacky.h`) with JSON requests, replies and events.
  `dist/tackyd-json` is the same backend over stdin and stdout, for a host
  that would rather spawn a process than link. `platforms/wasm.mk` builds
  it for a browser worker. The contract is `schema/tacky.schema.json`; the
  handbook generated from it (`make handbook`, `dist/HANDBOOK.md`) documents
  every module, method, event and type, and the hosts' bindings are
  generated from the same file.
- **Packages for Tcl programs.** The `tacky::*` packages under `tacky/` load
  without the client's apps: `tacky::xmpp::session` and
  `tacky::xmpp::client`; `tacky::xmpp::component` for an XEP-0114 external
  component, which is how a gateway or a service bot is written;
  `tacky::https` for HTTPS; `tacky::core` for the stream, TLS, XML and JSON
  primitives. `dist/tackyd` runs such a program on a machine with no Tcl,
  either a script or the `main.tcl` of a zip appended to a copy of it. The
  handbook's Tcl reference lists every public command.
- **The native parts** as crates with C ABIs: `tacky-core` (the stream
  core, Rust), `tacky-crypto`, `tacky-keyring` and `tacky-omemo` (Rust), and
  `tacky-media` (C and C++) for calls.

## Architecture

```
 app or tackyd-json over libtacky.a; a browser worker over the wasm build
   │  JSON  ["module","method",{args},token] →   ["result"|"error",token,…] ←
   ▼
 embed/tacky.c      one backend thread, one Tcl interpreter
   ▼
 tacky/wire         dispatch through the schema's allow-list; replies and events
   ▼
 tacky/xmpp/client  the client: one module per area (account, roster, message,
   │                muc, omemo, calls, groupcall, file, …)
   ├── tacky/xmpp/session   the XMPP session, in Tcl
   │     └── tacky::core    tacky-core (Rust): resolve, connect, TLS, XML, JSON
   ├── tacky/storage        one SQLCipher store per account (ext/sqlite3)
   ├── tacky::keyring       tacky-keyring (Rust): the key vault
   ├── tacky::omemo         tacky-omemo (Rust): the OMEMO ratchet
   ├── tacky/https          HTTP/1.1 over tacky::core::tls
   └── tacky::media         calls: webrtc | datachannel | host | remote

 tacky/xmpp/component      an XEP-0114 component over the same session,
                           with no client loaded
```

**The session is Tcl, the stream is Rust.** tacky-core owns one connection
per handle: it resolves the domain (SRV, XEP-0156 host-meta), walks the
candidates (STARTTLS, direct TLS, WebSocket), verifies the certificate
(rustls, the system roots plus the user's pins and exceptions) and turns
bytes into elements and back under bounds, handing them to Tcl as plain C
structs. Everything an element means is Tcl: stream negotiation, SASL and
SASL2, Bind 2, FAST, SCRAM with channel binding, stream management with
resume, CSI, liveness and reconnects, and above the session every feature
of a client.

**One contract.** The schema lists every module, method, argument, reply,
event and type. A method not in the schema does not exist; the dispatch
allow-list, the handbook and the hosts' bindings are generated from it.

**The store.** Each account has its own SQLCipher database, unlocked by a
data key sealed in the keyring with Argon2id. A stanza is acknowledged to
the server only after it is stored.

**HTTP.** Every HTTP exchange is the library's own, over the connection's
TLS roots and the user's pins: plain http goes only to this machine, and
https never downgrades. Apps reach it through the `http` module, Tcl
programs through `tacky::https::get`, `post` and `put`.

**Media.** Calls are Jingle in Tcl; the media engine is one of tacky-media's
two implementations of one C API, libwebrtc (`webrtc`, the default) or
libdatachannel with the rtc-ma and rtc-mv engines (`datachannel`), or the
host's own (`host`, `remote`). A build carries one native backend. Group
calls are XEP-0272 Muji: a room and a mesh of one-to-one legs.

**Trust.** A peer's `from`, delay stamps, hashes and ids are checked before
they are believed; a certificate is accepted only through verification, a
pin or a time-limited exception; secrets never reach a log.

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| `tacky/https` | Tcl | HTTP/1.1 over libtacky's TLS channel | 820 | 1,205 | Tcl 100.0 % procs |
| `tacky/media` | Tcl | the `tacky::media` contract calls run on, and its backends: the native adapter over `ext/media` (`webrtc` or `datachannel`, one per build), `host` and `remote` | 990 | 1,769 | Tcl 96.3 % procs |
| `tacky/storage`, `ext/sqlite3` | Tcl, C | the store: SQLCipher through the `sqlite3` package | 864 | 1,024 | Tcl 100.0 % procs |
| `tacky/wire` | Tcl | the wire: dispatch through the schema's allow-list, replies, events | 705 | 753 | Tcl 95.7 % procs |
| `tacky/xmpp`, `tests/driver` | Tcl | JIDs (RFC 7622) and the stanza node, and taco driven in process for the test suites and the Tk example | 832 | 327 | Tcl 100.0 % procs |
| `tacky/xmpp/client` | Tcl 9 | the client: accounts, roster, messages, MUC, OMEMO, calls, files; one module per area | 37,110 | 66,800 | Tcl 99.8 % procs |
| `tacky/xmpp/component` | Tcl | the XEP-0114 component host: a handle over one `tacky::xmpp::session`, the iq router and addressing rule, and the XEP-0030 and XEP-0050 responders, with no client loaded | 1,587 | 1,852 | Tcl 98.5 % procs |
| `tacky/xmpp/session` | Tcl 9 | the XMPP session over the stream core: SASL2, Bind 2, FAST, SCRAM, stream management, CSI, liveness and reconnects, the XML console | 3,481 | 4,341 | Tcl 100.0 % procs |
| `ext/core`, `ext/keyring`, `ext/omemo` | C, Tcl | the Tcl bindings of tacky-core (the stream, the XML fragments, the TLS channel), tacky-keyring and tacky-omemo, and the header and fault shim they share | 3,202 | 2,288 | Tcl 100.0 % procs · C 97.9 % lines |
| `ext/crypto`, `tacky-crypto` | C, Rust | the crypto the store and the `tacky::crypto` package run on: SHA-1/2/3, HMAC, HKDF, PBKDF2, AES (CBC, CTR, GCM) and X25519 over the RustCrypto crates with a C ABI, and the Tcl binding (the push envelope, boxes, AEAD, hashcash, digests, HMAC, PBKDF2); the SQLCipher provider (`sqlcipher/sqlcipher_tacky.c`) counts here too, by path | 1,282 | 1,782 | Rust 91.5 % lines · C 96.9 % lines |
| `ext/media` | C, Tcl | the native media backends' Tcl 9 binding: `tacky::media::rtc` over tacky-media's C ABI (`tacky_media.h`, either implementation, linked or loaded by path), and the Tk viewer of a frame stream `tacky::media::view` | 1,491 | 698 | -- |
| `embed/` | C, Tcl | `tacky.h`: the three functions a host links against, the daemon `tackyd.c` that hosts them on stdin/stdout, the image builder `tclimage.tcl`, and the browser host's event notifier (`tclemnotify.c`, compiled into the wasm binary) | 707 | 875 | C 96.1 % lines |
| `tacky-core` | Rust | the stream core: SRV and host-meta, TCP, STARTTLS, direct TLS and WebSocket over rustls, the certificate verdicts, the bounded XML stream; sans-io TLS and the C ABI | 8,803 | 5,235 | Rust 97.7 % lines |
| `tacky-keyring` | Rust | the key vault: Argon2id, XChaCha20-Poly1305 | 764 | 781 | Rust 99.8 % lines |
| `tacky-media/include`, `src` | C | libtackymedia: the media library's C API (`tacky_media.h`) over libdatachannel, rtc-ma and rtc-mv; its tests hold both implementations to the header | 2,481 | 2,834 | -- |
| `tacky-media/rtc-ma` | C | the audio engine: miniaudio devices, Opus, the jitter buffer, RTP | 2,255 | 2,654 | -- |
| `tacky-media/rtc-mv` | C | the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams | 3,253 | 3,758 | -- |
| `tacky-media/webrtc` | C++, C | libtackymedia_webrtc: the same C API over libwebrtc, with its frame stream writer | 3,907 | 271 | -- |
| `tacky-omemo` | Rust | the OMEMO ratchet: X3DH, the Double Ratchet, XEdDSA, the wire framing and payload cipher of OMEMO 0.3, with a C ABI | 1,514 | 2,437 | Rust 97.2 % lines |
| everything else | Tcl, Python, sh, make, CMake | examples/, tools/, the test runner and server scripts, the build files (tacky-media's among them); not in the total | 7,864 | 1,763 | -- |
| **total** (without *everything else*) | Tcl 46,598 · C/C++ 17,470 · Rust 11,166 | | **76,048** | **101,684** | Tcl 99.6 % procs · Rust 97.3 % lines · C 97.6 % lines |

*code*: lines of code, without blank lines, comments and generated files; the total counts the components alone, by language in its second column, and leaves the *everything else* row out. *tests*: the lines of test code that exercise the component (tools/stats.py's `COMPONENTS` and `TEST_RULES` say which go where). The total and the summary count the library alone, its Tcl, C, C++ and Rust and their tests; the *everything else* row is shown but not counted. *coverage*: Tcl the procedures of tacky/ some suite called, Rust and C the lines run, from the `make coverage-all` run on 2026-10-07 at commit `835ccc80`.
<!-- /stats:architecture -->

The architecture in detail, the decisions behind it and the rules for
agents working here are in [ROBOTS.md](ROBOTS.md). The handbook's prose is
under `docs/`.

## Features

Every specification the library touches has a row in
[docs/features.md](docs/features.md), with what is implemented, what is
missing and a status. The same table is a part of the handbook and is what
`schema/tacky.doap` (XEP-0453) is generated from.

| status | meaning | specifications |
|---|---|---:|
| 🔵 MOSTLY | implemented and its tests pass; not yet verified by hand against real servers and clients | 109 |
| 🟡 WIP | implemented but not finished, or not fully covered by tests | 18 |
| 🔴 TODO | not implemented; at most reserved in the API | 35 |
| 🟢 DONE | verified and stabilised, set by a maintainer by hand | 0 |

Two things worth knowing before the table: OMEMO is OMEMO 0.3 alone, both
ways, since the ratchet speaks that profile and OMEMO 2 is not implemented;
and the rows marked "reserved in the API" are methods that exist in the
schema and answer "not implemented", so a host can be written against them
today.

## Status and tests

Alpha: breaking changes may still be made. Every layer is tested against
in-process peers: a fake server with real SCRAM, TLS and WebSocket on
loopback, a scripted stream relay, the fault shims of the C bindings, and
the picomemo oracle and libsignal's vectors for the ratchet. The
integration suites (`tests/integration`) run the client against a real
server in a container, with an independent OMEMO 0.3 echo bot beside it.
The two rigs run side by side on their own ports; on the tree tagged
v1.0.0-alpha6:

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody 13 | 140 | 0 | 10 (`notProsody`: MUC/Sub; `separateBind`: neither rig server binds separately) |
| ejabberd 26.09 | 136 | 0 | 14 (`notEjabberd`: OAuth, XEP-0494, a shared-nick case; `separateBind`) |

Nothing has yet been verified by hand against public servers or other
clients, which is why no feature row is DONE.

<!-- stats:summary -->
76,048 lines of code and 101,684 lines of tests (the table under Architecture), 5,170 of them the integration suites run against a real server; 6,180 test cases defined (below). Coverage: Tcl 99.6 % procs · Rust 97.3 % lines · C 97.6 % lines (the `make coverage-all` run on 2026-10-07 at commit `835ccc80`).
<!-- /stats:summary -->

The figures here and under Architecture are generated by `tools/stats.py`
(`make docs`); the coverage ones come from the last `make coverage-all`,
whose full report is `_build/cov/REPORT.md`.

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/tcl) | 160 | 4636 |
| Tacky integration suites (tests/integration, need a server) | 22 | 148 |
| Rust: tacky-core | 40 | 297 |
| Rust: tacky-keyring | 5 | 41 |
| Rust: tacky-crypto | 9 | 64 |
| Rust: tacky-omemo | 13 | 113 |
| Tcl extensions (ext/*) | 17 | 837 |
| C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs) | 41 | 41 |
| C++: tacky-media: webrtc (ctest programs) | 3 | 3 |
| **total** | **310** | **6180** |
<!-- /stats:tests -->

## Building

Everything builds and tests in libtacky's container image; the machine
needs only git and docker or podman. Every `make` target on the host runs
inside the image.

```sh
git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
cd libtacky
make all test               # build everything, run every suite that needs no server
make all test REQUIRE=1     # the gate: a missing prerequisite fails instead of skipping
```

`MEDIA_BACKEND` picks the one native media backend of a build: `webrtc`
(the default, a pinned prebuilt libwebrtc), `datachannel` (libdatachannel
with Opus and VP8 in process, the submodule under `tacky-media/third_party`
checked out) or `none`.

| target | what it does |
|---|---|
| `make`, `make dist` | build everything; `dist/libtacky.a` |
| `make tackyd-json` | `dist/tackyd-json`, the backend behind length-prefixed JSON on stdin and stdout |
| `make tackyd` | `dist/tackyd`, the interpreter running a Tcl program on the `tacky::` packages |
| `make test` | every suite that needs no server: Rust, the bindings, the Tcl suites, test-build, check-api |
| `make test-tacky-prosody`, `make test-tacky-ejabberd` | the integration suites against a server the target starts in a container |
| `make coverage-all` | the whole-tree coverage run; `make stats` then writes the README's numbers |
| `make docs` | the handbook, the README's generated sections, the DOAP file, the Rust API docs |
| `make host-web`, `make host-swift` | what the browser and Apple hosts build against |
| `make help` | every target, and where each one runs |

## Using it

An app links `embed/tacky.h` and speaks JSON:

```c
tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud);
void   tacky_send(tacky *t, const char *json, size_t len);   /* ["module","method",{args},token] */
void   tacky_destroy(tacky *t);                              /* replies and events arrive at emit */
```

A Tcl program loads the packages, from a built checkout (`tacky/` and the
built extensions under `_build/ext/*` on `auto_path`) or through
`dist/tackyd`, and needs nothing of the apps' side:

```tcl
package require tacky::xmpp::component
set h [tacky::xmpp::component new -domain gateway.example.org -secret $secret \
           -host 127.0.0.1 -port 5347 -command onEvent]
tacky::xmpp::component connect $h
```

The handbook (`make handbook`) has the wire API and the Tcl reference;
`examples/component/echo.tcl` is a complete small component; `ROBOTS.md` is
the map of the tree.
