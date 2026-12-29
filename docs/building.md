## Building

Everything builds in libtacky's container image. The machine needs git and
podman or docker.

    git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
    cd libtacky
    make all tackyd-json    # dist/libtacky.a and dist/tackyd-json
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

`make tackyd-json` and `make tackyd` add the JSON daemon and the Tcl one.

The Rust is built in release unless `CARGO_PROFILE=debug` says otherwise
(the default was debug until 1.3.0). A debug tacky-core is several times
slower at sync; the dist line says which one the archive merged.

The media backend is chosen with `MEDIA_BACKEND`:

| value | what |
|---|---|
| `webrtc` (default) | `dist/libtackymedia_webrtc.so`, over a prebuilt libwebrtc |
| `datachannel` | libtackymedia, over libdatachannel |
| `none` | no media |

Each end-to-end encryption protocol is a switch, 1 or 0 (since 1.3.0).
Since 1.5.0 only OMEMO is on by default, which with media and one-to-one
Jingle calls makes a plain XMPP client; before, all were:

| variable | default | protocol |
|---|---|---|
| `WITH_OMEMO` | 1 | OMEMO, 0.3 and 2 (0.9) together |
| `WITH_OLM` | 0 | Matrix encryption (Olm, Megolm) |
| `WITH_OTR` | 0 | OTR secret chats |
| `WITH_MTPROTO` | 0 | Telegram-style secret chats (MTProto) |
| `WITH_LIVEKIT` | 0 | the LiveKit client: calls on a LiveKit SFU (MatrixRTC, MUX voice channels) |
| `WITH_MATRIXRTC` | with `WITH_OLM` and `WITH_LIVEKIT` | MatrixRTC calls (needs both) |
| `WITH_OPENPGP` | 0 | OpenPGP (XEP-0373, XEP-0374), and Delta Chat with it; 4.3 MB of a Linux program, 3 MB of a browser's |
| `WITH_CHATMAIL` | as `WITH_OPENPGP` | Delta Chat through a mail gateway (needs OpenPGP) |

The whole set, as every build had it before 1.5.0:

    make all WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1 WITH_LIVEKIT=1 WITH_OPENPGP=1

MLS (RFC 9420) is not in 1.3.0 and later; it is parked for 2.0 (the tag
`park/mls-1.4`). `WITH_MLS=0` is still accepted; `WITH_MLS=1` is an error.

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
| `make release` | the release packages and `SHA256SUMS` (below) |

An Apple host (macOS or iOS) links the archive with zlib and the
CoreFoundation and SystemConfiguration frameworks (since 1.2.11: the SRV
lookup reads the resolver configuration from SystemConfiguration). The iOS
package's `Package.swift` names them; a macOS host adds
`-lz -framework CoreFoundation -framework SystemConfiguration` itself.

## Packaging

A front-end can build against libtacky built apart, by version, instead
of building this tree itself. `make release` writes, under `dist/release/`,
`libtacky-<version>-linux-x86_64/` and its `.tar.zst`: an install prefix
with `include/tacky/tacky.h` (and the Rust core's two headers),
`lib/libtacky.a` (the release profile), `lib/libtacky/libtackymedia_webrtc.so`
(the media library a host ships or finds there), `lib/pkgconfig/libtacky.pc`,
`lib/cmake/libtacky/` (`find_package(libtacky)`, target `tacky::tacky`) and
`share/libtacky/`: `manifest.json`, the schema, the script tree `tcl/`, the
browser backend `wasm/` (when emcc is there; `WASM=0` leaves it out) and
`SHA256SUMS`. Beside it `libtacky-<version>-wasm.tar.zst`, the browser
backend alone, and `tackyd-json-<version>-linux-x86_64`. `make
release-android` and `make release-windows` package what `android-lib`
with `webrtc-android`, or `docker-windows`, left in `dist/`. `make
release-tackyd-windows` adds the daemon for Windows alone,
`tackyd-json-<version>-windows-x86_64.exe`, one file with no DLL beside it;
calls need `libtackymedia_webrtc.dll` of the Windows package
(`--webrtc-lib`).

The Linux files run on glibc 2.34 and later (Debian 12, Ubuntu 22.04,
EL9). `make release` builds them in an image of its own, Rocky Linux 9
(`docker/el9.Dockerfile`), and stops when one of them asks for a newer
glibc; `RELEASE_GLIBC_MAX` is the limit.

Every package has `share/doc/libtacky/THIRD-PARTY`: the licences of the
third-party code in its binaries, collected from the sources they were
built from. `tackyd-json` has its own beside it,
`tackyd-json-<version>-linux-x86_64.THIRD-PARTY`. Ship the file with an app
that carries the prebuilt library. A component without a licence text stops
the release. `make release-android` and `make release-windows` read the
crates' sources of this clone, so `make fetch` goes before them. `make
install` leaves the file out: a distribution has its own place for
licences.

`manifest.json` says what the tree is: `version` (LibraryVersion),
`commit`, `platform`, `abi` (`TACKY_ABI_VERSION` in `tacky.h`), `wire`
(the schema's version), the build switches (`MEDIA_BACKEND`, `WITH_*`, the
protocols) and where each part lies. `libtacky.pc` carries the same as
variables (`pkg-config --variable=manifest libtacky`). A front-end pins
version, abi and wire.

A distribution package installs the same tree:

    make HOST=1 release-build
    make HOST=1 PREFIX=/usr LIBDIR=/usr/lib64 DESTDIR="$pkgdir" install

`PREFIX` defaults to `/usr/local`, `LIBDIR` to `$(PREFIX)/lib`.

Every download is pinned and checked: the Tcl and tcllib tarballs,
LibreSSL, SQLCipher, the crates of each `Cargo.lock`, and on a webrtc build
the libwebrtc prebuilt, Chromium's clang and the libc++ sources. `make
fetch` makes them all ahead of the build, and `OFFLINE=1` then builds with
no network. `make vendor` packs them as `libtacky-<version>-vendor.tar.zst`;
unpacked over a source tree, `make HOST=1 OFFLINE=1
CARGO_HOME=$PWD/_build/cargo release-build` needs no network
(`VENDOR_WEBRTC=0` leaves the webrtc part out). The browser backend needs
emsdk, which is a toolchain, not a download.

A release attaches the packages to its forge page, from the host, once the
page exists:

    make release vendor
    tools/release/upload.sh --prune v<version>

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
