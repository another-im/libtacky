# Tests and coverage

## The last runs against servers

The table is in the [README](../README.md#status-and-tests).

Of 1.5-rc9's runs (the cases by name are in [rigs.md](rigs.md), Measured):

- All of commit 875e3fb45. After it came mends of the library: the camera of
  a call answered, the reads of the read points, a new device's first bundle,
  the resource; besides them the version, the figures and the documents. With
  the mends the unit suites were run whole again, and on all four servers the
  suites of the calls and those of encryption, sign-in and read state.
  Openfire was the release as it is for these, with one fix from its main
  branch. Two cases failed there and passed when repeated on their server
  (Prosody `test_groupcall`, MongooseIM `test_wake_unread`), and one is
  Openfire's `test_tier_keep`: an unlock reads a few lines of the archive once
  more, as with 1.5-rc8.
- A new device's first sign-in was run on Openfire without that fix too
  (`XMPP_OPENFIRE_STOCK=1`): the fix hid a fault of 1.5-rc7 and rc8.
- Prosody `test_mood_geoloc`, ejabberd `test_pep_statuses`, one case each: a
  contact's mood or activity had not come as their status within the test's
  10 seconds. The one on ejabberd passed in five repeats, the one on
  Prosody in three; it has failed now and then in earlier versions.
- Prosody `test_mux_voice`, one case: with camera and screen shared at once
  the viewer had not got the camera's stream within the test's 20 seconds.
  The suite passed in three repeats.
- MongooseIM `test_chat_unread` and `test_two_devices`, one case each: both
  passed in three repeats.
- Openfire, `test_groupcall`, one case: the test waited for one side only.
  Mended.
- MongooseIM resumes a session on a FAST token without proving that it knows
  the token (XEP-0484). The library refuses such an answer and signs in with
  the password. `test_connection_interrupts` tries the resume without a token
  there.
- Openfire, `test_stream_caps`: this server refuses messages of more than 64
  levels, so the one the case needs never reaches the archive. Not changed.
- Rooms that limit how fast a user may write need a rig of their own
  (`test_room_rate`, skipped in the table); last run for 1.5-rc5.
- Skipped are the cases for what a server does not have, and those that need
  another program beside it (a second server, TURN).
- Openfire as released was run for the suites named above alone.

[rigs.md](rigs.md) has the matrix behind that table: per suite
and server, the cases that run and those skipped, with the reason, and the
cases no server runs. `make stats` regenerates it, from a
`tests/servers/sharded.sh all` run with `RIG_LOGS=_build/shards`.

## Code and coverage by component

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| **core** | Tcl | `tacky/core`: the wire API dispatch, the per-account store, the keyring layer | 4,785 | 2,001 | 99.6 % procs |
|  | C | `ext/core`: the Tcl binding of tacky-core and the keyring; the SQLCipher crypto provider | 4,925 | 3,934 | 97.4 % lines |
|  | Rust | `tacky-core`: DNS, TCP, TLS (rustls), WebSocket, the XML stream, the C ABI; `tacky-keyring`: the key vault | 16,854 | 9,084 | 98.2 % lines |
| **crypto** | C | `ext/crypto`: the `tacky::crypto` binding | 782 | 611 | 97.7 % lines |
|  | Rust | `tacky-crypto`: hashes, HMAC, HKDF, PBKDF2, AES, X25519 with a C ABI | 886 | 1,638 | 99.8 % lines |
| **http** | Tcl | `tacky/http`: HTTP/1.1 client for uploads and downloads | 1,234 | 2,422 | 100.0 % procs |
| **livekit** | C | `ext/livekit`: the `tacky::livekit` binding of the LiveKit client (and `tacky::matrixrtc` over it) | 1,189 | 274 | 95.8 % lines |
|  | Rust | `tacky-livekit`: LiveKit's signalling, its frame end-to-end encryption and the outbound key policy, without I/O, with a C ABI | 3,282 | 1,716 | 98.0 % lines |
| **media** | Tcl | `tacky/media`: the call media contract and its backends | 1,865 | 2,496 | 96.7 % procs |
|  | C | `ext/media`: the binding; `tacky-media`: the media C API over libdatachannel, with audio (Opus) and video (VP8) engines | 10,715 | 13,617 | -- |
|  | C++ | `tacky-media/webrtc`: the same C API over libwebrtc | 7,292 | 909 | -- |
| **mtproto** | C | `ext/mtproto`: the `tacky::mtproto` binding; the secret chats' protocol is tacky/xmpp's | 346 | 192 | 97.6 % lines |
|  | Rust | `tacky-mtproto`: MTProto 2.0's end-to-end encryption (Telegram's secret chats), with a C ABI | 538 | 669 | 99.9 % lines |
| **olm** | C | `ext/olm`: the `tacky::olm` binding of Olm and Megolm; Matrix above it is the client's | 1,155 | 403 | 99.8 % lines |
|  | Rust | `tacky-olm`: Olm, Megolm, the SAS and Ed25519 keypairs for Matrix's end-to-end encryption over vodozemac, with a C ABI | 981 | 1,142 | 100.0 % lines |
| **omemo** | C | `ext/omemo`: the `tacky::omemo` binding | 1,049 | 440 | 98.8 % lines |
|  | Rust | `tacky-omemo`: X3DH, Double Ratchet, XEdDSA; OMEMO 0.3 and OMEMO 2 | 2,302 | 4,454 | 99.7 % lines |
| **openpgp** | C | `ext/openpgp`: the `tacky::openpgp` binding; the protocol is tacky/xmpp's | 596 | 171 | 91.8 % lines |
|  | Rust | `tacky-openpgp`: OpenPGP over rPGP for XEP-0373 and XEP-0374, with a bound on what a hostile key or message costs, with a C ABI | 1,304 | 1,206 | 95.0 % lines |
| **otr** | C | `ext/otr`: the `tacky::otr` binding; the protocol is tacky/xmpp's | 662 | 154 | 99.1 % lines |
|  | Rust | `tacky-otr`: OTR version 3's DSA keys, AKE keys, data keys and SMP, with a C ABI | 1,537 | 1,115 | 99.6 % lines |
| **xmpp** | Tcl | `tacky/xmpp`: the session, the client modules, the XEP-0114 component, the in-process test driver | 166,940 | 317,046 | 98.9 % procs |
| everything else | C, Tcl, Python, sh, make, CMake | embed/, examples/, tools/, test runner, build files; not in the total | 14,468 | 12,005 | -- |
| **total** (without *everything else*) | Tcl 174,824 · C/C++ 28,711 · Rust 27,684 | | **231,219** | **365,694** | Tcl 98.9 % procs · Rust 98.5 % lines · C 97.3 % lines |

*code*: lines of code, no blanks, comments or generated files. *tests*: lines of test code for that part. The total leaves out *everything else*. *coverage*: Tcl counts procedures called, Rust and C count lines run, from the `make coverage-all` run on 2026-12-30 at commit `v1.5-rc8-27-g870907948`.
<!-- /stats:architecture -->

The media C and C++ have no coverage figure: the coverage run uses the
default `webrtc` build, and libwebrtc is not measured.

## Test cases

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/http, tests/tcl) | 406 | 14275 |
| Tacky integration suites (tests/integration, need a server) | 147 | 993 |
| Rust: tacky-core | 67 | 530 |
| Rust: tacky-keyring | 6 | 54 |
| Rust: tacky-crypto | 10 | 74 |
| Rust: tacky-omemo | 16 | 192 |
| Rust: tacky-olm | 5 | 28 |
| Rust: tacky-otr | 11 | 46 |
| Rust: tacky-mtproto | 5 | 34 |
| Rust: tacky-openpgp | 7 | 48 |
| Rust: tacky-livekit | 16 | 61 |
| Tcl extensions (ext/*) | 29 | 1728 |
| C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs) | 45 | 44 |
| C++: tacky-media: webrtc (ctest programs) | 9 | 7 |
| **total** | **779** | **18114** |
<!-- /stats:tests -->

`make docs` regenerates these numbers. Coverage comes from the last
`make coverage-all`; its full report is `_build/cov/REPORT.md`.
