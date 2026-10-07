# ext/ — the Tcl 9 extensions

The C that puts the native libraries in front of Tcl: each directory is one
stubs-linked extension, built by `deps.mk` into `_build/ext/<name>/` (`make
<name>`, or `make floor` for all of them; inside the build container with
`docker/run.sh`). Nothing under `_build/` is checked in, and nothing prebuilt
is dropped there: if it does not build from source it is not reproducible.

| source | package | built by | over |
|---|---|---|---|
| `common/` | — | — | the header layer the bindings share: `another_tcl.h`, `atcl_json.h`, and the fault shim their fault suites preload |
| `sqlite3/` | `sqlite3` | `make sqlite3` | SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`, `SQLCIPHER_VER`), with our provider over `native/tacky-crypto` (`sqlcipher_tacky.c`) |
| `tackycore/` | `tackycore` | `make tackycore` | `native/tacky-core` through the FFI (`tacky_core.h`) |
| `tackykeyring/` | `tackykeyring` | `make tackykeyring` | `native/tacky-core`'s keyring (`tacky_keyring_*`); `libtacky_core.so` lands beside it |
| `tackyxml/` | `tackyxml` | `make tackyxml` | the XML boundary of `native/tacky-xmpp` |
| `tackytls/` | `tackytls` | `make tackytls` | TLS as a Tcl stacked channel over `native/tacky-core`'s sans-io rustls (`tacky_tls_*`) |
| `tackycrypto/` | `tclcrypto` | `make tackycrypto` | `native/tacky-crypto` (`tacky_crypto.h`, its static library linked in); the package keeps the name it had over LibreSSL (README beside it) |
| `tclemnotify/` | `tclemnotify` | the wasm build (`platforms/wasm.mk`) | the browser's event notifier (standalone: its own Makefile, README and tests) |

| `another_rtc/` | `another_rtc::rtc`, `another_rtc::audio`, `another_rtc::video` (and `another_rtc::view`) | `make another-rtc` (a `MEDIA_BACKEND=another-rtc` build) | the another-rtc repository's libdatachannel, rtc-ma (Opus bundled) and rtc-mv (libvpx bundled), from the submodule `native/tacky-media/another-rtc` (pinned to its v0.3.0), built by its own make first; the bindings are `another_rtc/{rtc,audio,video}/` here, one CMake project (`another_rtc/README.md`), into `_build/ext/another_rtc/{rtc,audio,video}/` |

One more extension is built from outside this directory into the same
`_build/ext/`: `tackyomemo` from `native/tacky-omemo/tcl` (`make tackyomemo`,
with libomemo-c and LibreSSL's libcrypto linked in).

`taco` requires `sqlite3`, `tackykeyring`, `tackycore`, `tackyxml`,
`tackyomemo` and `tclcrypto` at load time (tackystorage.tcl, storage.tcl,
connection.tcl, omemo.tcl, transfer.tcl, push.tcl), and `tackyhttp` (Tcl,
lib/tackyhttp) loads `tackytls` at its first https request; the a/v three
are loaded by the `another-rtc` media backend only (a webrtc build has none
of them: its backend is `dist/libtacky_webrtc.so`; a webrtc build's tree has
no `_build/ext/another_rtc/` at all). They are built under
`_build/ext/` rather than into `lib/` because Tcl scans one level of
subdirectories of every `auto_path` entry, and `lib/` is the script tree
tcl.mk bundles; the shared objects are the development form of what tcl.mk
links statically into `libtacky.a` (ROBOTS.md §7.5), and each `lib/<name>/`
index registers the static package inside the image and nothing from a
checkout.

To use them:

    lappend auto_path {*}[glob -type d _build/ext/* _build/ext/another_rtc/*]
    package require sqlite3; package require tackyomemo      ;# tclsh9.0

`tests/run.tcl` does exactly that for the `tests/taco/` and
`tests/taco_integration/` suites, and `deps.mk`'s `test-tackykeyring` /
`test-tackycore` run the `tests/tcl/*.tcl` ones; each extension's own suite
is under its `tests/` (`make test-<name>`).

`libdatachannel.so` lives beside `rtc.so`, and the three a/v extensions
carry an `$ORIGIN`-relative RUNPATH (`audio`/`video`: `$ORIGIN/../rtc`), so
`_build/ext/another_rtc/` can move as a unit.
