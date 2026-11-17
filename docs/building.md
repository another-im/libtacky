## Building

Everything builds in libtacky's container image. The machine needs git and
podman or docker.

    git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
    cd libtacky
    make                    # dist/libtacky.a and dist/tackyd-json
    make test               # every suite that needs no server
    make all test REQUIRE=1 # the release gate

`make help` lists every goal. `docker/run.sh bash` opens a shell in the
toolchain.

Rust: the image pins Rust 1.99.1 (rustup, `docker/linux.Dockerfile` and
`docker/windows.Dockerfile`) for everything, the wasm build included, which
links against emsdk's emscripten 6.0.13 (pinned by tag and commit in
`docker/linux.Dockerfile`). The crates are edition 2024 and claim
`rust-version = "1.91"`, which the libraries and their tests build on
(the same floor anotherim-js declares).
Debian's own emscripten (3.1.69) links only a Rust up to 1.85.1 for the
wasm build, so a host that builds the wasm floor wants emsdk.

What `make` builds:

- the Rust crates, the Tcl extensions and one media backend
- `dist/libtacky.a`, the archive a host links
- `dist/tackyd-json`, the JSON daemon

The media backend is chosen with `MEDIA_BACKEND`:

| value | what |
|---|---|
| `webrtc` (default) | `dist/libtackymedia_webrtc.so`, over a prebuilt libwebrtc |
| `datachannel` | libtackymedia, over libdatachannel |
| `none` | no media |

Each end-to-end encryption protocol can be left out (since 1.3.0); all
are on by default but MLS, which is asked for:

| variable | protocol |
|---|---|
| `WITH_OMEMO=0` | OMEMO |
| `WITH_OLM=0` | Matrix encryption (Olm, Megolm) |
| `WITH_OTR=0` | OTR secret chats |
| `WITH_MTPROTO=0` | Telegram-style secret chats (MTProto) |
| `WITH_MATRIXRTC=0` | MatrixRTC calls (needs Olm; not built yet) |
| `WITH_OPENPGP=0` | OpenPGP (Delta Chat, XEP-0373) |
| `WITH_MLS=1` | MLS for rooms, experimental: the one protocol off by default (native and Android builds only) |

A protocol left out is not in the library at all: its methods answer an
error, nothing of it goes on the wire, and what arrives of it reads as it
would in a client without it. `make config` prints what a build carries;
`make all` prints the same first. The library says it too: `library
version` on the wire, `tacky_protocols()` in `tacky.h`.

Other platforms:

| goal | output |
|---|---|
| `make docker-windows` | `dist/libtacky-win.a`, `dist/libtackymedia_webrtc-win.dll` |
| `make wasm` | `dist/wasm/` |
| `make -f platforms/android.mk libtacky-android` | the Android arm64 archive |
| `make -f platforms/ios.mk libtacky-ios` | `dist/ios/AnotherTacky.xcframework` (needs a Mac) |
| `make webrtc-android` | the webrtc backend for Android |
| `make webrtc-macos` | the webrtc backend for macOS (needs a Mac) |
| `make release` | the release archives and `SHA256SUMS` |

An Apple host (macOS or iOS) links the archive with zlib and the
CoreFoundation and SystemConfiguration frameworks (since 1.2.11: the SRV
lookup reads the resolver configuration from SystemConfiguration). The iOS
package's `Package.swift` names them; a macOS host adds
`-lz -framework CoreFoundation -framework SystemConfiguration` itself.

## Testing

    make test                                  # everything that needs no server
    tclsh9.0 tests/run.tcl                     # the Tcl suites
    tclsh9.0 tests/run.tcl -v test_roster      # one suite, verbose
    make test-tacky-prosody                    # against a real Prosody
    make test-tacky-ejabberd                   # against a real ejabberd
    make test-tacky-mongooseim                 # against a real MongooseIM
    make test-tacky-openfire                   # against a real Openfire

The Tcl suites need no server; in-process peers stand in for it.

Coverage:

    make coverage-all      # writes _build/cov/REPORT.md
    make stats             # updates the README's tables
