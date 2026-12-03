# libtacky

An XMPP client library in Tcl 9, Rust and C. It holds the protocol, the
local store, end-to-end encryption, calls and file transfer. Apps talk to it
through one JSON API. Tcl programs and gateways load its packages directly.

Version 1.3.1. Licence GPL-3.0-or-later; a build with PQ-OMEMO2 (the
default, `WITH_OMEMO_PQ=1`) links Signal's spqr and is distributed under
AGPL-3.0-only. `WITH_OMEMO_PQ=0` builds it without, GPL alone.

## What you get

- `dist/libtacky.a`: the whole library, Tcl included, behind `embed/tacky.h`.
- `dist/tackyd-json`: the same library over stdin and stdout.
- A wasm build for a browser worker (`make wasm`).
- Builds for Linux, Windows, Android and iOS (`platforms/`).
- Tcl packages under `tacky::*`: session, client, component, HTTP, and
  the OTR, MTProto and Matrix protocol layers.
- `dist/tackyd`: runs a Tcl program with no Tcl installed.
- Native crates with C ABIs: tacky-core, tacky-crypto, tacky-keyring,
  tacky-omemo, tacky-olm, tacky-otr, tacky-mtproto, tacky-livekit,
  tacky-media.

The API is described once, in `schema/tacky.schema.json`: 78 modules, 699
methods, 238 events, 220 types. **[HANDBOOK.md](HANDBOOK.md)** documents all
of it, with the Tcl reference and the guides under `docs/`. The handbook
(`make handbook`) and the host bindings are generated from the schema.

## Features

- One SQLCipher store per account, keys in a sealed keyring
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
- Group chats (MUC), bookmarks, archive (MAM) with catch-up
- Room hats, mention notifications, invitation links, spaces
- Replies, reactions, corrections, retractions, mentions
- Polls (Fluux's `urn:fluux:poll:0`), stickers, silent and scheduled
  messages
- Publish-subscribe on any service, microblogging
- WebXDC apps, online meetings
- HTTP upload and Jingle file transfer, encrypted
- Audio and video calls, group calls (Muji)
- XEP-0114 components for gateways and bots

[docs/features.md](docs/features.md) has one row per specification with its
status. Our own extensions (`https://ns.another.im/*`) are specified under
[docs/protocol/](docs/protocol/README.md).

| status | meaning | specifications |
|---|---|---:|
| 🔵 MOSTLY | implemented and tested, not checked by hand against other software | 171 |
| 🟡 WIP | partly implemented or partly tested | 27 |
| 🔴 TODO | not implemented, at most reserved in the API | 9 |
| 🟢 DONE | checked by hand; set by a maintainer | 0 |
| ⛔ NOT SUPPORTED | deliberately not implemented | 1 |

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
   ├── tacky/core/storage   SQLCipher store per account
   ├── tacky::core::keyring tacky-keyring (Rust): the key vault
   ├── tacky::omemo         tacky-omemo (Rust): the OMEMO ratchet
   ├── tacky::olm           tacky-olm (Rust, vodozemac): Olm and Megolm
   ├── tacky::otr           tacky-otr (Rust): OTR v3's keys and SMP
   ├── tacky::mtproto       tacky-mtproto (Rust): MTProto 2.0 end-to-end
   ├── tacky/http           HTTP/1.1 in Tcl
   └── tacky::media         calls: webrtc | datachannel | host | remote

 tacky/xmpp/component      an XEP-0114 component, no client loaded; its lease for standby instances
```

- Rust reads untrusted bytes and holds keys: the stream, TLS, parsers,
  crypto, OMEMO.
- C binds each crate to Tcl, and runs media (libwebrtc or libdatachannel).
- Tcl is everything that means something: the session, the client, the
  store, HTTP.

Calls use one native media backend per build, chosen by `MEDIA_BACKEND`.
[ROBOTS.md](ROBOTS.md) has the full layout and the reasons behind it.

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| **core** | Tcl | `tacky/core`: the wire API dispatch, the per-account store, the keyring layer | 3,972 | 1,831 | 99.0 % procs |
|  | C | `ext/core`: the Tcl binding of tacky-core and the keyring; the SQLCipher crypto provider | 4,707 | 3,898 | 97.5 % lines |
|  | Rust | `tacky-core`: DNS, TCP, TLS (rustls), WebSocket, the XML stream, the C ABI; `tacky-keyring`: the key vault | 16,603 | 8,869 | 98.2 % lines |
| **crypto** | C | `ext/crypto`: the `tacky::crypto` binding | 739 | 593 | 97.5 % lines |
|  | Rust | `tacky-crypto`: hashes, HMAC, HKDF, PBKDF2, AES, X25519 with a C ABI | 886 | 1,638 | 99.8 % lines |
| **http** | Tcl | `tacky/http`: HTTP/1.1 client for uploads and downloads | 1,212 | 2,350 | 100.0 % procs |
| **livekit** | C | `ext/livekit`: the `tacky::livekit` binding of the LiveKit client (and `tacky::matrixrtc` over it) | 1,176 | 271 | 95.7 % lines |
|  | Rust | `tacky-livekit`: LiveKit's signalling, its frame end-to-end encryption and the outbound key policy, without I/O, with a C ABI | 3,071 | 1,480 | 98.0 % lines |
| **media** | Tcl | `tacky/media`: the call media contract and its backends | 1,664 | 2,393 | 97.0 % procs |
|  | C | `ext/media`: the binding; `tacky-media`: the media C API over libdatachannel, with audio (Opus) and video (VP8) engines | 10,172 | 11,337 | -- |
|  | C++ | `tacky-media/webrtc`: the same C API over libwebrtc | 5,405 | 429 | -- |
| **mtproto** | C | `ext/mtproto`: the `tacky::mtproto` binding; the secret chats' protocol is tacky/xmpp's | 346 | 192 | 97.6 % lines |
|  | Rust | `tacky-mtproto`: MTProto 2.0's end-to-end encryption (Telegram's secret chats), with a C ABI | 538 | 669 | 99.9 % lines |
| **olm** | C | `ext/olm`: the `tacky::olm` binding of Olm and Megolm; Matrix above it is the client's | 1,155 | 403 | 99.8 % lines |
|  | Rust | `tacky-olm`: Olm, Megolm, the SAS and Ed25519 keypairs for Matrix's end-to-end encryption over vodozemac, with a C ABI | 981 | 1,142 | 100.0 % lines |
| **omemo** | C | `ext/omemo`: the `tacky::omemo` binding | 1,049 | 440 | 98.8 % lines |
|  | Rust | `tacky-omemo`: X3DH, Double Ratchet, XEdDSA; OMEMO 0.3 and OMEMO 2 | 2,272 | 4,391 | 99.7 % lines |
| **otr** | C | `ext/otr`: the `tacky::otr` binding; the protocol is tacky/xmpp's | 662 | 154 | 99.1 % lines |
|  | Rust | `tacky-otr`: OTR version 3's DSA keys, AKE keys, data keys and SMP, with a C ABI | 1,530 | 1,073 | 99.6 % lines |
| **xmpp** | Tcl | `tacky/xmpp`: the session, the client modules, the XEP-0114 component, the in-process test driver | 117,437 | 214,869 | 98.5 % procs |
| everything else | C, Tcl, Python, sh, make, CMake | embed/, examples/, tools/, test runner, build files; not in the total | 13,106 | 7,630 | -- |
| **total** (without *everything else*) | Tcl 124,285 · C/C++ 25,411 · Rust 25,881 | | **175,577** | **258,422** | Tcl 98.5 % procs · Rust 98.6 % lines · C 97.7 % lines |

*code*: lines of code, no blanks, comments or generated files. *tests*: lines of test code for that part. The total leaves out *everything else*. *coverage*: Tcl counts procedures called, Rust and C count lines run, from the `make coverage-all` run on 2026-12-03 at commit `a2f56c678`.
<!-- /stats:architecture -->

The media C and C++ have no coverage figure: the coverage run uses the
default `webrtc` build, and libwebrtc is not measured.

## Status and tests

The API is stable. A change that breaks a host comes with a new major
version.

Unit suites run against in-process peers: a fake server with real SCRAM,
TLS and WebSocket, a stream relay, fault shims for the C bindings, and
reference vectors for the ratchet. Integration suites (`tests/integration`)
run against a real server in a container, with OMEMO echo bots beside it.

Integration results, measured on 1.3.0-rc1 (2026-11-23, Prosody and
ejabberd three rigs each, the gate's red suites again alone; MongooseIM
and Openfire two rigs each on 1.2.14, their room suites and test_oauth
run again on 1.3.0-rc1), the rigs' media library present, ejabberd's
rig serving STUN and TURN and answering XEP-0202, with anotherim-server's
modules speaking the https://ns.another.im/ names:

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody 13 | 556 | 0 | 73 |
| ejabberd 26.09 | 588 | 0 | 41 |
| MongooseIM 6.10.0 | 408 | 1 | 110 |
| Openfire 5.1.2 | 405 | 0 | 114 |

On 1.3.0-rc2 (2026-11-24) the call suites, test_calls_elsewhere (now
12 cases), test_calls and test_groupcall, ran again on one rig each:
Prosody 54 passed, 0 failed, 1 skipped; ejabberd 54, 0, 1. The table
above is still the 1.3.0-rc1 runs.

On 1.3.0-rc3 (2026-11-24) the new suite test_tags (the workspaces list
between two devices of one account, 3 cases) and test_chat_unread ran
on one rig each: Prosody 4 passed, 0 failed; ejabberd 4, 0.

On 1.3.1 (2026-12-03) every integration suite ran on three rigs per
server at 12881de7 (ejabberd 26.09 with anotherim-server's fx13 modules,
mux 0.2.1): Prosody 666 passed, 2 failed, 122 skipped; ejabberd 704
passed, 2 failed, 84 skipped. The failures: test_stickers' two OMEMO
cases on Prosody (timeouts) and test_file's upload-then-send-by-url on
ejabberd passed when both suites ran again on one rig per server, 19 of
19 each; test_retraction's OMEMO 2 case on ejabberd is the known flake.
On a2f56c67 (the Muji fix and the calls' late-joiner cases):
test_groupcall, test_groupcall_omemo and test_groupcall_video passed on
both (Prosody 48 of 48; ejabberd 47, 1 skipped), the Megolm and MUX
suites (tools/rig-megolm.sh) on both, test_megolm_voice 13/13 on both
and test_mux_voice 28/28 on ejabberd and on Prosody with XMPP_CSI=1
(its mux-voice-inactive cases need the server's CSI).

On 1.3.0 (2026-12-02) every integration suite ran on three rigs per
server at 675095c4 (ejabberd 26.09 with anotherim-server's modules of the
final review): Prosody 650 passed, 14 failed, 121 skipped; ejabberd 701
passed, 1 failed, 83 skipped, under a load of 19 to 27. Prosody's
failures (test_gateway_upload 3, test_matrix_gateway 9, test_stickers 2)
passed when their suites ran again on one rig, 24 of 24; ejabberd's
(test_mux_omemo's anonymous refusal, its event later than the case's
5 s) passed in the Megolm rigs' run, and the case now waits as long as
the suite's others. test_file passed 11 of 11 on both. The Megolm and
MUX suites (tools/rig-megolm.sh) passed on both servers, and
test_megolm_voice 12/12 and test_mux_voice 20/20 through the MUX service
on both.

On 1.3.0-rc11 (2026-11-30) every integration suite ran on three rigs per
server at 9c567ff5 (ejabberd 26.09 with anotherim-server's modules of
the final review): Prosody 659 passed, 1 failed, 121 skipped; ejabberd
696 passed, 2 failed, 83 skipped. The failures: test_file's
upload-then-send-by-url on both (it fails on rc10's tree too), and
test_retraction's OMEMO 2 case on ejabberd, a flake as frequent on rc10
(the first send can race the peer's OMEMO 2 device list). The stickers,
stream-error and test_otr reds of earlier runs are gone. The Megolm and
MUX suites (tools/rig-megolm.sh) passed on both servers, test_mux_omemo
with its guest cases rewritten for the MUX service's ruling, and
test_megolm_voice 12/12 and test_mux_voice 20/20 through the MUX service
on both.

On 1.3.0-rc10 (2026-11-30) every integration suite ran on three rigs per
server at 9a943d1d (ejabberd 26.09 with anotherim-server's modules):
Prosody 654 passed, 4 failed, 120 skipped; ejabberd 684 passed, 12
failed, 82 skipped. The failures: stickers' encrypted fallback, ejabberd's
stream-error replay loop and test_otr's case beside OMEMO history, known
before; test_matrix_gateway (9, ejabberd), test_avatar's JPEG with its PNG
and test_stickers' OMEMO room reply (Prosody), which passed when run
alone. The datachannel lane's test-media (the exit-order patch) passed
(test_media.tcl's libwebrtc frame-transform case failed twice under the
patch and passed on the next runs with and without it). The Megolm and
MUX suites (tools/rig-megolm.sh) passed on both servers, test_mux_voice
20/20, and test_megolm_voice through the MUX service 12/12 on both.

On 1.3.0-rc9 (2026-11-30) every integration suite ran on three rigs per
server at 3884429b (ejabberd 26.09 with anotherim-server's modules):
Prosody 655 passed, 3 failed, 120 skipped; ejabberd 682 passed, 14
failed, 82 skipped. The failures: stickers' encrypted fallback (both
servers), ejabberd's stream-error replay loop and test_otr's case beside
OMEMO history (both servers), known before; test_matrix_gateway (9,
ejabberd), test_file's slot name, test_groupcall's leave (ejabberd) and
test_mucservice's subject (Prosody), which passed when run alone. The
Megolm and MUX suites (tools/rig-megolm.sh, the MUX service from source,
ejabberd on anotherim-server's master image) passed on both servers,
test_mux_voice 20/20 with the voice channel's chat.

On 1.3.0-rc8 (2026-11-29) every integration suite ran on three rigs per
server at 59a54ed3 (the 1.3 clean-up, the sync store, mtproto/1 and their
review fixes; develop's later ICE restart, strangers' invites and build
changes were checked with test_calls, test_calls_elsewhere,
test_muc_invite and test_strangers on one rig each: Prosody 40 passed,
0 failed; ejabberd 43, 0): Prosody 588 passed, 2 failed, 87 skipped;
ejabberd 623 passed, 4 failed, 50 skipped. The failures: stickers'
encrypted fallback (both servers) and ejabberd's stream-error replay
loop, known before; test_otr's case beside OMEMO history, which fails
after some other suites on one rig on develop too; and test_groupcall's
three-way mesh (ejabberd) and test_muc_server_joins' second device
(Prosody), which passed when run alone.

On 1.3.0-rc7 (2026-11-28, the re-cut with OMEMO MUX channels, built
WITH_MLS=0) test_mls, test_muc_rejoin, test_mucsub, test_file,
test_muc_readers, test_flaky_send, test_chatstyle, test_tags,
test_profilestyle, test_mute_sync, test_catchup_rooms and test_identify
ran on one rig each, with the OMEMO echo bot (test_mls skips: no
tacky::mls): Prosody 77 passed, 0 failed, 23 skipped; ejabberd 92, 0, 8
skipped. test_mux_create (2 cases) and test_mux_omemo (6 of 7, the s2s
case skipped) passed on ejabberd with the mux component of 0.2.0-rc1's
tree.

On 1.3.0-rc6 (2026-11-27) test_mls, test_muc_rejoin, test_mucsub,
test_file, test_muc_readers, test_flaky_send and test_chatstyle ran on
one rig each, with the OMEMO echo bot: Prosody 54 passed, 1 failed (a
test_flaky_send case, 18 of 18 in two runs alone), 15 skipped; ejabberd
69, 0, 1 skipped. On the final tree test_muc_rejoin, test_mucsub,
test_flaky_send, test_mls and test_file: Prosody 55, 0, 14 skipped;
ejabberd 69, 0. test_mux_create and test_mux_mls_create passed on
ejabberd with the mux 0.1.2 component.

On 1.3.0-rc5 (2026-11-26) test_mls, test_tags, test_account_password,
test_muc_mention, test_profilestyle, test_special_jids, test_avatar,
test_muc_rejoin and test_mucsub ran on one rig each, with the OMEMO echo
bot: Prosody 45 passed, 0 failed, 15 skipped (ejabberd-only cases);
ejabberd 59, 0, 1 skipped.

On 1.3.0-rc4 (2026-11-24) test_mls, test_tags, test_cover, test_roster
and test_muc_membership ran on one rig each, with the OMEMO echo bot:
Prosody 15 passed, 0 failed; ejabberd 15, 0.

In the 1.3.0-rc1 runs test_otr secret-chat-beside-omemo-history (both
servers), Prosody's test_file upload-file-then-send-by-url and
test_muc_server_joins second-device-same-nick-prosody and ejabberd's
test_mls (two cases) failed under six rigs' load and pass alone.
test_flaky_send's ack-lost cases (Prosody) and test_muc_rejoin's
join-answer-lost cases (MongooseIM, Openfire) dropped the server's side
while the sign-in's writes, larger with MLS's key packages, still filled
stream management's byte window, so the case's stanza waited for an ack
it could not get; the cases now wait for the acks first and pass alone
on every rig. MongooseIM's test_muc_invite members-only-while-away
failed as before (below).
MongooseIM's test_muc_invite members-only-while-away counts two
pending requests where it expects one, as 1.2.14's library does on
the same rig; test_muc_membership expects no notice for an absent
member's affiliation change there and on Openfire, which do not
announce one.
ejabberd with production's room proof of work passes test_muc_captcha
and test_muc_ghost; test_mls passes on Prosody and ejabberd (MLS is in
every build now).
Openfire is built from the release tarball with the OF-3416 backport.
What MongooseIM and Openfire lack is marked off them by name in the
suites and said in their launchers' headers. Skips are features a
server or its rig lacks.

[docs/rigs.md](docs/rigs.md) has the matrix behind this table: per suite
and server, the cases that run and those skipped, with the reason, and the
cases no server runs. `make stats` regenerates it, from a
`tests/servers/sharded.sh all` run with `RIG_LOGS=_build/shards`.

Nothing has been checked by hand against public servers or other clients
yet. That is why no feature is DONE.

<!-- stats:summary -->
175,577 lines of code, 258,422 lines of tests (36,052 of them integration suites), 13,686 test cases. Coverage: Tcl 98.5 % procs · Rust 98.6 % lines · C 97.7 % lines (`make coverage-all` on 2026-12-03 at commit `a2f56c678`).
<!-- /stats:summary -->

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/http, tests/tcl) | 305 | 10256 |
| Tacky integration suites (tests/integration, need a server) | 122 | 779 |
| Rust: tacky-core | 67 | 517 |
| Rust: tacky-keyring | 6 | 54 |
| Rust: tacky-crypto | 10 | 74 |
| Rust: tacky-omemo | 16 | 189 |
| Rust: tacky-olm | 5 | 28 |
| Rust: tacky-otr | 11 | 44 |
| Rust: tacky-mtproto | 5 | 34 |
| Rust: tacky-livekit | 16 | 53 |
| Tcl extensions (ext/*) | 28 | 1611 |
| C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs) | 42 | 42 |
| C++: tacky-media: webrtc (ctest programs) | 6 | 5 |
| **total** | **639** | **13686** |
<!-- /stats:tests -->

`make docs` regenerates these numbers. Coverage comes from the last
`make coverage-all`; its full report is `_build/cov/REPORT.md`.

## Building

Everything builds in libtacky's container image. The machine needs git and
docker or podman.

```sh
git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
cd libtacky
make all test               # build, run every suite that needs no server
make all test REQUIRE=1     # the gate: a missing prerequisite fails
```

`MEDIA_BACKEND` is `webrtc` (default), `datachannel` or `none`.

Build options: each end-to-end protocol is a switch. `WITH_OMEMO`,
`WITH_OLM`, `WITH_OTR`, `WITH_MTPROTO`, `WITH_LIVEKIT` (the LiveKit client
for calls on a LiveKit SFU: MatrixRTC, MUX voice channels),
and `WITH_MATRIXRTC` (follows `WITH_OLM` and `WITH_LIVEKIT`) default to 1.
`make config` prints what a build carries. MLS (mls/0, mls/1), MIX
(XEP-0369 with 0403..0408), OpenPGP (XEP-0373/0374) and Delta Chat
(mail/0) are not in 1.3.0: they are parked for 1.4 (the tag
`park/mls-1.4`).

| target | what it does |
|---|---|
| `make`, `make dist` | build everything; `dist/libtacky.a` |
| `make tackyd-json`, `make tackyd` | the two executables |
| `make test` | every suite that needs no server |
| `make test-tacky-prosody`, `-ejabberd`, `-mongooseim`, `-openfire` | integration suites against a server in a container |
| `make coverage-all` | the coverage run behind the table above |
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
backend of the host's (tacky/xmpp/mucservice/README.md). The handbook,
[HANDBOOK.md](HANDBOOK.md), documents every method, event and Tcl command.
