# Tests and coverage

## The last runs against servers

The table is in the [README](../README.md#status-and-tests).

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

[rigs.md](rigs.md) has the matrix behind that table: per suite
and server, the cases that run and those skipped, with the reason, and the
cases no server runs. `make stats` regenerates it, from a
`tests/servers/sharded.sh all` run with `RIG_LOGS=_build/shards`.

## Code and coverage by component

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| **core** | Tcl | `tacky/core`: the wire API dispatch, the per-account store, the keyring layer | 4,731 | 1,974 | 99.6 % procs |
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
| **xmpp** | Tcl | `tacky/xmpp`: the session, the client modules, the XEP-0114 component, the in-process test driver | 148,001 | 279,742 | 98.7 % procs |
| everything else | C, Tcl, Python, sh, make, CMake | embed/, examples/, tools/, test runner, build files; not in the total | 14,118 | 10,621 | -- |
| **total** (without *everything else*) | Tcl 155,820 · C/C++ 28,385 · Rust 27,669 | | **211,874** | **327,880** | Tcl 98.6 % procs · Rust 98.5 % lines · C 97.3 % lines |

*code*: lines of code, no blanks, comments or generated files. *tests*: lines of test code for that part. The total leaves out *everything else*. *coverage*: Tcl counts procedures called, Rust and C count lines run, from the `make coverage-all` run on 2026-12-25 at commit `88232b2f1`.
<!-- /stats:architecture -->

The media C and C++ have no coverage figure: the coverage run uses the
default `webrtc` build, and libwebrtc is not measured.

## Test cases

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/http, tests/tcl) | 371 | 12776 |
| Tacky integration suites (tests/integration, need a server) | 140 | 932 |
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
| **total** | **736** | **16550** |
<!-- /stats:tests -->

`make docs` regenerates these numbers. Coverage comes from the last
`make coverage-all`; its full report is `_build/cov/REPORT.md`.
