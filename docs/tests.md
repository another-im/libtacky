# Tests and coverage

## The last runs against servers

The table is in the [README](../README.md#status-and-tests).

Of 1.5-rc6's runs (the cases by name are in [rigs.md](rigs.md), Measured):

- All of one commit, the version's own. After it came the mend of the store's
  head below, tests, the figures and the documents. With the mend the unit
  suites were run whole again, and against each of the four servers the suites
  of the account's store: all passed.
- A run of the unit suites after that ended one of them with a crash (the
  webrtc media library, a timer's task while its thread was being closed; as
  old as the timer). Made to happen at once with the timer sped up, mended,
  and 45,000 openings and closings without one after. The builds were made and
  tested again with it, and the call suites run again on ejabberd.
  There one case failed (`test_groupcall`: a row still read as live after all
  three had left), as it had with rc1 and rc2; the suite passed three times
  after. The cause is not known.
- `test_chatlist_sync`, on ejabberd and on MongooseIM: a fault of the library,
  older than this version. The head of the account's store stayed unsent until
  the next change when another device's could not be read. Mended; the suite
  passed eight times of eight on ejabberd after.
- `test_apps`, on all four: the test expected no row for the info of an app's
  update, which is one now. Mended, and passed on all four.
- Openfire, `test_push_wakes`: anotherim-server wakes a phone that has signed
  out for the rooms its account follows alone, not for bookmarked ones. The
  test expects that now, and has a case for a followed room.
- Openfire, `test_stream_caps`: this server refuses messages of more than 64
  levels, so the one the case needs never reaches the archive. Not changed.
- Openfire, `test_catchup_rooms`: two lines of a room stood in the wrong order
  at the edge between two pages of the archive. Twice in seven runs; not mended.
- MongooseIM, `test_two_devices`: a new device counted three older messages as
  unread after its owner had answered them elsewhere. Passed three times after;
  not mended.
- ejabberd, `test_calls`: a call through the TURN relay did not connect in time.
  Passed twice after; the cause is not known.
- Rooms that limit how fast a user may write need a rig of their own
  (`test_room_rate`, skipped in the table); last run for 1.5-rc5.
- Skipped are the cases for what a server does not have, and those that need
  another program beside it (a second server, TURN).
- Openfire as released was not run for this version.

[rigs.md](rigs.md) has the matrix behind that table: per suite
and server, the cases that run and those skipped, with the reason, and the
cases no server runs. `make stats` regenerates it, from a
`tests/servers/sharded.sh all` run with `RIG_LOGS=_build/shards`.

## Code and coverage by component

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| **core** | Tcl | `tacky/core`: the wire API dispatch, the per-account store, the keyring layer | 4,761 | 1,974 | 99.6 % procs |
|  | C | `ext/core`: the Tcl binding of tacky-core and the keyring; the SQLCipher crypto provider | 4,925 | 3,934 | 97.4 % lines |
|  | Rust | `tacky-core`: DNS, TCP, TLS (rustls), WebSocket, the XML stream, the C ABI; `tacky-keyring`: the key vault | 16,854 | 9,084 | 98.2 % lines |
| **crypto** | C | `ext/crypto`: the `tacky::crypto` binding | 782 | 611 | 97.7 % lines |
|  | Rust | `tacky-crypto`: hashes, HMAC, HKDF, PBKDF2, AES, X25519 with a C ABI | 886 | 1,638 | 99.8 % lines |
| **http** | Tcl | `tacky/http`: HTTP/1.1 client for uploads and downloads | 1,234 | 2,422 | 100.0 % procs |
| **livekit** | C | `ext/livekit`: the `tacky::livekit` binding of the LiveKit client (and `tacky::matrixrtc` over it) | 1,189 | 274 | 95.8 % lines |
|  | Rust | `tacky-livekit`: LiveKit's signalling, its frame end-to-end encryption and the outbound key policy, without I/O, with a C ABI | 3,282 | 1,716 | 98.0 % lines |
| **media** | Tcl | `tacky/media`: the call media contract and its backends | 1,865 | 2,496 | 96.7 % procs |
|  | C | `ext/media`: the binding; `tacky-media`: the media C API over libdatachannel, with audio (Opus) and video (VP8) engines | 10,715 | 13,512 | -- |
|  | C++ | `tacky-media/webrtc`: the same C API over libwebrtc | 7,190 | 870 | -- |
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
| **xmpp** | Tcl | `tacky/xmpp`: the session, the client modules, the XEP-0114 component, the in-process test driver | 164,708 | 311,189 | 98.9 % procs |
| everything else | C, Tcl, Python, sh, make, CMake | embed/, examples/, tools/, test runner, build files; not in the total | 14,239 | 11,978 | -- |
| **total** (without *everything else*) | Tcl 172,568 · C/C++ 28,609 · Rust 27,684 | | **228,861** | **359,666** | Tcl 98.9 % procs · Rust 98.5 % lines · C 97.3 % lines |

*code*: lines of code, no blanks, comments or generated files. *tests*: lines of test code for that part. The total leaves out *everything else*. *coverage*: Tcl counts procedures called, Rust and C count lines run, from the `make coverage-all` run on 2026-12-27 at commit `v1.5-rc5-11-g55551febf`.
<!-- /stats:architecture -->

The media C and C++ have no coverage figure: the coverage run uses the
default `webrtc` build, and libwebrtc is not measured.

## Test cases

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/http, tests/tcl) | 403 | 14095 |
| Tacky integration suites (tests/integration, need a server) | 145 | 976 |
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
| C++: tacky-media: webrtc (ctest programs) | 8 | 6 |
| **total** | **773** | **17916** |
<!-- /stats:tests -->

`make docs` regenerates these numbers. Coverage comes from the last
`make coverage-all`; its full report is `_build/cov/REPORT.md`.
