## Building

Everything builds and tests in libtacky's container image; the machine
needs git and podman or docker, nothing else. Every `make` goal typed on
the host runs inside the image (`docker/run.sh docker/in-image.sh <goals>`,
the command line's variables passed along); `HOST=1` runs one on the host
anyway, and `docker/run.sh bash` opens a shell in the toolchain. The
build trees are under `_build/` (`_build/linux/` for the container's), the
outputs under `dist/`.

    git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
    cd libtacky
    make                    # dist/libtacky.a, dist/tackyd-json, the shared extensions in _build/ext/
    make test               # every suite that needs no server
    make all test REQUIRE=1 # the gate: a missing prerequisite fails instead of skipping

What `make` produces, bottom up:

- **the floor** (`make floor`): the three Rust crates (`make rust`),
  tacky-crypto's static library (`make tacky-crypto`), the one media backend
  `MEDIA_BACKEND` names (`make media`), and the shared Tcl 9 extensions a
  machine's own `tclsh9.0` can load, one directory each under `_build/ext/`
  (`sqlite3`, `tackykeyring`, `tackycore` (with its packages `tackyxml` and
  `tackytls`), `tackycrypto` (the package `tclcrypto`), and `tackyomemo`,
  which links the OMEMO ratchet of `native/tacky-ratchet` in;
  `ext/README.md`). The suites load these.
- **the archive** (`make dist`): `dist/libtacky.a`, the interpreter with
  the script tree as a zipfs image, every extension linked statically, the
  Rust core, tacky-crypto, the OMEMO ratchet, and LibreSSL's libssl and
  libcrypto for the media stack's DTLS; `embed/tacky.h` is its ABI. `make
  tackyd-json` adds `dist/tackyd-json`, the daemon: a small C host of the
  archive (`embed/tackyd.c`) speaking the wire on stdin/stdout.
- **the media backend**: both implementations of one C ABI,
  `tacky_media.h`, live in `native/tacky-media` (its own Makefile and
  `webrtc.mk`, which deps.mk calls), under one Tcl binding of that header,
  `ext/tackymedia` (`tackymedia::rtc`, in `_build/ext/tackymedia`).
  `MEDIA_BACKEND=webrtc` (the default) builds `dist/libtackymedia_webrtc.so`
  over a pinned prebuilt libwebrtc fetched by checksum into
  `_build/webrtc/<release>`, opened by path at run time beside the archive,
  which merges the binding. `MEDIA_BACKEND=datachannel` builds instead
  libtackymedia (libdatachannel, rtc-ma and rtc-mv), the binding linked
  against it, from the submodule
  `native/tacky-media/third_party/libdatachannel` (`git submodule update
  --init --recursive native/tacky-media/third_party/libdatachannel`, which
  the build runs itself where it can). One backend per build, never both;
  `none` leaves media to the host or the page.

The other platforms, each its own makefile under `platforms/` and its own
build tree under `_build/<platform>/`:

| goal | what | where it runs |
|---|---|---|
| `make docker-windows` | `dist/libtacky-win.a` (MinGW-w64) and `dist/libtackymedia_webrtc-win.dll` | the Windows image, `docker/windows.Dockerfile` |
| `make webrtc-android` | `dist/libtackymedia_webrtc-android.so` and `dist/webrtc-android.jar` | an image with the NDK (a client's) |
| `make webrtc-macos` | `dist/libtackymedia_webrtc.dylib` | a Mac with Xcode |
| `make wasm` | `dist/wasm/`: Tcl, the packages, the OMEMO ratchet, the Rust core and tacky-crypto for `wasm32-unknown-emscripten`, which anotherim-js's worker links | the Linux image |
| `make -f platforms/android.mk libtacky-android` | the Android arm64 archive | an image with the NDK (a client's) |
| `make -f platforms/ios.mk libtacky-ios` | `dist/ios/AnotherTacky.xcframework` | a Mac with Xcode |
| `make host-web`, `make host-swift` | everything one client builds against, then `gen-api` into that client's checkout beside this one | as above |
| `make release` | the release archives and `SHA256SUMS` under `dist/release/` | the Linux image |

`make help` lists every goal and where each one runs; `make floor-clean`
removes what the floor built and keeps what it fetched, `floor-distclean`
drops the fetched sources too.

## Testing

`make test` is `floor-test`: `cargo test` over the workspace and over
tacky-crypto (`test-rust`),
each extension's own suite (`test-tackykeyring`, `test-tackycore`,
`test-tackyomemo`, `test-sqlite3`, `test-tackycrypto`), the media backend's
(`test-media-webrtc`, or `test-media` on a datachannel build), Tacky's own
4,000-odd Tcl tests (`test-tacky`), the daemon and the Tk example coming up
(`test-tackyd-json`, `test-tk-example`), the C ABI (`test-lib`), the
makefiles' own suite (`test-build`), the stats and DOAP tools'
(`test-stats`) and `check-api`.
A suite whose prerequisite is missing prints `skip: <why>` and passes;
`REQUIRE=1` turns every skip into a failure, which is the gate.

Tacky's Tcl suites are `tests/taco/test_*.tcl`, one interpreter per suite,
all cores at once:

    tclsh9.0 tests/run.tcl                 # every suite
    tclsh9.0 tests/run.tcl -v test_roster  # one suite, each failure's expected and actual result
    tclsh9.0 tests/run.tcl -skips          # name every skipped test and its constraint

They need no server: `mock_conn.tcl` is the server's side of the stream,
`fakepeer.tcl` and `xmlpeer.tcl` stand in for peers, `mock_rtc.tcl` for the
media natives. The suites that dial a real server are `tests/taco_integration/`,
opt-in: `make test-tacky-prosody` and `make test-tacky-ejabberd` start that
server in a container with the OMEMO bot beside it, run them and tear
everything down; `make test-integration` runs them against a server already
up (`XMPP_SERVER`, `SPOOF_SSL_CERT`, `XMPP_PORT` in the environment). The two
rigs run side by side when each is given its own ports: `XMPP_PORT` for the
client port (5222) and `XMPP_HTTP_PORT` for the server's HTTP port (5280,
Prosody's OAuth endpoints), say 6222 and 6280 for the second.

Coverage: `make coverage` counts each language from its own tests; `make
coverage-all` builds the extensions instrumented, runs every suite against
that tree and merges, writing `_build/cov/REPORT.md`; `make stats` then
puts the figures into the README's tables.
