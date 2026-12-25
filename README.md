# libtacky

An XMPP client library in Tcl 9, Rust and C. It holds the protocol, the
local store, end-to-end encryption, calls and file transfer. Apps talk to it
through one JSON API. Tcl programs and gateways load its packages directly.

Version 1.5.0-rc2. Licence GPL-3.0-or-later.

## What you get

- `dist/libtacky.a`: the whole library, Tcl included, behind `embed/tacky.h`.
- `dist/tackyd-json`: the same library over stdin and stdout.
- A wasm build for a browser worker (`make wasm`).
- Builds for Linux, Windows, Android and iOS (`platforms/`).
- Tcl packages under `tacky::*`: session, client, component, HTTP, and
  the OTR, MTProto and Matrix protocol layers.
- `dist/tackyd`: runs a Tcl program with no Tcl installed.
- Native crates with C ABIs: tacky-core, tacky-crypto, tacky-keyring,
  tacky-omemo, tacky-olm, tacky-otr, tacky-mtproto, tacky-livekit, tacky-openpgp,
  tacky-media.

The API is described once, in `schema/tacky.schema.json`: 74 modules, 716
methods, 267 events, 270 types. **[HANDBOOK.md](HANDBOOK.md)** documents all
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
| 🔵 MOSTLY | implemented and tested, not checked by hand against other software | 167 |
| 🟡 WIP | partly implemented or partly tested | 22 |
| 🔴 TODO | not implemented, at most reserved in the API | 0 |
| 🟢 DONE | checked by hand; set by a maintainer | 20 |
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
   ├── tacky/core/storage   SQLCipher store per account
   ├── tacky::core::keyring tacky-keyring (Rust): the key vault
   ├── tacky::omemo         tacky-omemo (Rust): the OMEMO ratchet
   ├── tacky::olm           tacky-olm (Rust, vodozemac): Olm and Megolm
   ├── tacky::otr           tacky-otr (Rust): OTR v3's keys and SMP
   ├── tacky::mtproto       tacky-mtproto (Rust): MTProto 2.0 end-to-end
   ├── tacky::openpgp       tacky-openpgp (Rust, rPGP): OpenPGP keys and messages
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
| **core** | Tcl | `tacky/core`: the wire API dispatch, the per-account store, the keyring layer | 4,730 | 1,974 | 99.6 % procs |
|  | C | `ext/core`: the Tcl binding of tacky-core and the keyring; the SQLCipher crypto provider | 4,925 | 3,944 | 97.4 % lines |
|  | Rust | `tacky-core`: DNS, TCP, TLS (rustls), WebSocket, the XML stream, the C ABI; `tacky-keyring`: the key vault | 16,857 | 9,084 | 98.1 % lines |
| **crypto** | C | `ext/crypto`: the `tacky::crypto` binding | 782 | 611 | 97.7 % lines |
|  | Rust | `tacky-crypto`: hashes, HMAC, HKDF, PBKDF2, AES, X25519 with a C ABI | 886 | 1,638 | 99.8 % lines |
| **http** | Tcl | `tacky/http`: HTTP/1.1 client for uploads and downloads | 1,227 | 2,373 | 100.0 % procs |
| **livekit** | C | `ext/livekit`: the `tacky::livekit` binding of the LiveKit client (and `tacky::matrixrtc` over it) | 1,189 | 272 | 95.8 % lines |
|  | Rust | `tacky-livekit`: LiveKit's signalling, its frame end-to-end encryption and the outbound key policy, without I/O, with a C ABI | 3,277 | 1,704 | 98.0 % lines |
| **media** | Tcl | `tacky/media`: the call media contract and its backends | 1,861 | 2,482 | 94.4 % procs |
|  | C | `ext/media`: the binding; `tacky-media`: the media C API over libdatachannel, with audio (Opus) and video (VP8) engines | 10,662 | 13,250 | -- |
|  | C++ | `tacky-media/webrtc`: the same C API over libwebrtc | 7,019 | 870 | -- |
| **mtproto** | C | `ext/mtproto`: the `tacky::mtproto` binding; the secret chats' protocol is tacky/xmpp's | 346 | 192 | 97.6 % lines |
|  | Rust | `tacky-mtproto`: MTProto 2.0's end-to-end encryption (Telegram's secret chats), with a C ABI | 538 | 669 | 99.9 % lines |
| **olm** | C | `ext/olm`: the `tacky::olm` binding of Olm and Megolm; Matrix above it is the client's | 1,155 | 403 | 99.8 % lines |
|  | Rust | `tacky-olm`: Olm, Megolm, the SAS and Ed25519 keypairs for Matrix's end-to-end encryption over vodozemac, with a C ABI | 981 | 1,142 | 100.0 % lines |
| **omemo** | C | `ext/omemo`: the `tacky::omemo` binding | 1,049 | 440 | 98.8 % lines |
|  | Rust | `tacky-omemo`: X3DH, Double Ratchet, XEdDSA; OMEMO 0.3 and OMEMO 2 | 2,289 | 4,444 | 99.7 % lines |
| **openpgp** | C | `ext/openpgp`: the `tacky::openpgp` binding; the protocol is tacky/xmpp's | 596 | 171 | 91.8 % lines |
|  | Rust | `tacky-openpgp`: OpenPGP over rPGP for XEP-0373 and XEP-0374, with a bound on what a hostile key or message costs, with a C ABI | 1,304 | 1,206 | 95.0 % lines |
| **otr** | C | `ext/otr`: the `tacky::otr` binding; the protocol is tacky/xmpp's | 662 | 154 | 99.1 % lines |
|  | Rust | `tacky-otr`: OTR version 3's DSA keys, AKE keys, data keys and SMP, with a C ABI | 1,537 | 1,115 | 99.6 % lines |
| **xmpp** | Tcl | `tacky/xmpp`: the session, the client modules, the XEP-0114 component, the in-process test driver | 147,254 | 277,670 | 98.7 % procs |
| everything else | C, Tcl, Python, sh, make, CMake | embed/, examples/, tools/, test runner, build files; not in the total | 14,106 | 10,349 | -- |
| **total** (without *everything else*) | Tcl 155,072 · C/C++ 28,385 · Rust 27,669 | | **211,126** | **325,808** | Tcl 98.6 % procs · Rust 98.5 % lines · C 97.3 % lines |

*code*: lines of code, no blanks, comments or generated files. *tests*: lines of test code for that part. The total leaves out *everything else*. *coverage*: Tcl counts procedures called, Rust and C count lines run, from the `make coverage-all` run on 2026-12-25 at commit `88232b2f1`.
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

Integration results for 1.5.0-rc2, 2026-12-25, every suite on each server,
several rigs side by side, with anotherim-server's modules beside ejabberd
and Prosody:

| server | passed | failed | skipped |
|---|---:|---:|---:|
| ejabberd 26.12 | 741 | 0 | 197 |
| ejabberd 26.09 | 737 | 0 | 201 |
| Prosody 13 | 693 | 0 | 245 |
| Openfire, anotherim-server's build | 725 | 0 | 215 |
| Openfire 5.1.2, as released | 553 | 6 | |
| MongooseIM 6.10.0 (on 1.2.14, not run since) | 408 | 1 | 110 |

- Prosody: five cases failed in the whole run on a loaded machine and passed
  three times of three by themselves; they are counted as passed.
- Our Openfire: one room case is red in two runs of three on its newest image:
  the server refuses to resume a session it promised to keep. The client signs
  in anew and the message arrives.
- Skipped are the cases for what a server does not have, and those that need
  another program beside it (a MUX service, a second server, TURN).
- Released Openfire was run on a code some hours older. One of its failures
  was ours and is mended since (an old wording shown again beside its
  correction); the others are put down to the server, the tests or the
  machine's load, not each of them proven.
- Delta Chat's own core was tried through a mail gateway on ejabberd and
  Prosody: chats, groups, files, strangers. Calls with sound were not.

[docs/rigs.md](docs/rigs.md) has the matrix behind this table: per suite
and server, the cases that run and those skipped, with the reason, and the
cases no server runs. `make stats` regenerates it, from a
`tests/servers/sharded.sh all` run with `RIG_LOGS=_build/shards`.

Of the specifications, 20 are marked DONE: a maintainer has checked them by
hand. The others are tested by the suites above alone.

<!-- stats:summary -->
211,126 lines of code, 325,808 lines of tests (43,342 of them integration suites), 16,481 test cases. Coverage: Tcl 98.6 % procs · Rust 98.5 % lines · C 97.3 % lines (`make coverage-all` on 2026-12-25 at commit `88232b2f1`).
<!-- /stats:summary -->

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/http, tests/tcl) | 371 | 12734 |
| Tacky integration suites (tests/integration, need a server) | 138 | 905 |
| Rust: tacky-core | 67 | 530 |
| Rust: tacky-keyring | 6 | 54 |
| Rust: tacky-crypto | 10 | 74 |
| Rust: tacky-omemo | 16 | 191 |
| Rust: tacky-olm | 5 | 28 |
| Rust: tacky-otr | 11 | 46 |
| Rust: tacky-mtproto | 5 | 34 |
| Rust: tacky-openpgp | 7 | 48 |
| Rust: tacky-livekit | 16 | 61 |
| Tcl extensions (ext/*) | 29 | 1726 |
| C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs) | 45 | 44 |
| C++: tacky-media: webrtc (ctest programs) | 8 | 6 |
| **total** | **734** | **16481** |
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
`WITH_MATRIXRTC` (follows `WITH_OLM` and `WITH_LIVEKIT`), `WITH_OPENPGP`
(XEP-0373/0374) and `WITH_CHATMAIL` (Delta Chat, follows `WITH_OPENPGP`).
Since 1.5.0 only OMEMO is on by default, beside media and one-to-one calls;
`WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1 WITH_LIVEKIT=1 WITH_OPENPGP=1` builds
them all. OpenPGP and Delta Chat are off at run time too, until an account turns them on.
`make config` prints what a build carries. MLS (mls/0, mls/1), MIX
(XEP-0369 with 0403..0408) are not in 1.3, 1.4 or 1.5: they are parked for
2.0 (the tag `park/mls-1.4`).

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

## Settings

Set at run time with `setting set`, read with `setting get`; kept in the
installation's store:

```json
["setting", "set", {"key": "message_max_kib", "value": "512"}, 1]
```

Those marked *account* also take `acc`, for one account alone. Yes/no
settings are `1` and `0`.

**Privacy**

| key | default | what it does |
|---|---|---|
| `messages_from_strangers` | 0 | accept messages from people who are not contacts (*account*) |
| `calls_from_strangers` | as messages | let strangers ring (*account*) |
| `send_chat_markers` | 1 | send read receipts (*account*) |
| `room_markers_public` | 0 | send them to public rooms too (*account*) |
| `send_chat_states` | 1 | send "typing" (*account*) |
| `send_idle`, `contacts_first` | 1, 0 | carried for the app: idle time, ask to be added before writing (*account*) |
| `privacy_local` | 0 | do not share these choices with the account's other devices (*account*) |
| `room_presence_status` | 1 | show status text and idle time in rooms |
| `ice_relay_only` | 0 | calls through TURN only, so the other side does not see the address |
| `software_version_private` | 1 | do not tell the software version |
| `software_info_public` | 0 | tell the software and system in service discovery |

**Encryption**

| key | default | what it does |
|---|---|---|
| `omemo.blind_trust` | 1 | trust a contact's new devices until one is verified (*account*) |
| `omemo.device_label` | client's name | name of this device (*account*) |
| `openpgp_enabled` | 0 | OpenPGP (*account*) |
| `chatmail_enabled` | 0 | Delta Chat through a mail gateway (*account*) |
| `otr_enabled` | 1 | OTR secret chats |
| `mtproto_enabled` | 1 | Telegram-style secret chats |
| `matrix_e2e_enabled` | 1 | Matrix encryption |
| `matrix_encrypt_dms` | 1 | encrypt new Matrix direct chats |
| `legacy_file_metadata` | 0 | show a file's name, size and type outside OMEMO 0.3 |
| `retract_hint` | 1 | tell the server that a message was retracted (*account*) |
| `keep_attachments_decrypted` | 0 | keep downloaded files unencrypted on disk |

A protocol that is not built in stays off whatever its setting says.

**Messages and files**

| key | default | what it does |
|---|---|---|
| `message_max_kib` | 256 | largest message read, in KiB (10 to 1024, 0 for 1 MiB) |
| `first_sync_days` | 30 | how many days of history a new account reads |
| `preserve_history` | 1 | keep earlier versions of edited messages; 0 deletes them |
| `edit_attention_minutes` | 60 | an edit later than this marks the message unread; 0 is off |
| `edit_attention_percent` | 30 | so does one that changes more of the text than this; 0 is off |
| `muc_legacy_mentions` | 0 | our nick anywhere in a room message is a mention |
| `link_previews` | `sender` | `never`, `sender` (show what others send), `always` (make them too) |
| `attachment_autofetch` | `contacts` | download files from `contacts`, `anyone` or `never` |
| `attachment_autofetch_stickers` | `contacts` | the same for stickers |
| `attachment_autofetch_max` | 5242880 | largest file downloaded by itself, in bytes |
| `attachment_autofetch_foreign` | 0 | also from servers other than our own |
| `file_transfer_p2p` | 0 | send files directly first |
| `file_direct_fallback` | 1 | send directly when the upload fails |
| `file_transfer_ports` | any | ports for direct transfers, `lo-hi` |
| `profile_styles` | 1 | show contacts' avatars, moods and activities |
| `tune_notify` | 1 | show what contacts listen to (*account*) |

**Notifications and calls**

| key | default | what it does |
|---|---|---|
| `notify_delay_ms` | 500 | wait this long for a read on another device |
| `notify_grace_ms` | 120000 | stay quiet this long after activity on another device |
| `push_mute_debounce_ms` | 2000 | wait before telling the server of a changed mute |
| `offer_timeout` | 60 | how long a call rings, in seconds |
| `video_camera` | system's | camera for calls |

**Connection and debugging**

| key | default | what it does |
|---|---|---|
| `happy_eyeballs` | 1 | try several servers at once |
| `iap` | 0 | send the sign-in in one go when reconnecting |
| `tls_ca_file` | none | an additional CA file |
| `language` | system's | language told to the server |
| `matrix_rtc_private_focus` | 0 | allow Matrix call servers on private addresses, for tests |
| `xml_console_backlog` | 0 | how many stanzas the XML console keeps |

Proxy, Tor and I2P are set per account (`account add`, `account set`).
Directories, the media backend and other start options are arguments of
`tacky_create` ([docs/using.md](docs/using.md)); what is built in is chosen
with the options under [Building](#building). The full description of each
setting is in the [handbook](HANDBOOK.md#setting).
