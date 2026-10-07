# ext/ — the Tcl 9 extensions

The C that puts the native libraries in front of Tcl: each directory is one
stubs-linked extension, built by `deps.mk` into `_build/ext/<name>/` (`make
<name>`, or `make floor` for all of them; inside the build container with
`docker/run.sh`). Nothing under `_build/` is checked in, and nothing prebuilt
is dropped there: if it does not build from source it is not reproducible.

| source | package | built by | over |
|---|---|---|---|
| `common/` | — | — | the header layer the bindings share: `another_tcl.h`, `atcl_json.h`, and the fault shim their fault suites preload |
| `sqlite3/` | `sqlite3` | `make sqlite3` | SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`, `SQLCIPHER_VER`), with our LibreSSL provider (`sqlcipher_libressl.c`) |
| `tackycore/` | `tackycore` | `make tackycore` | `native/tacky-core` through the FFI (`tacky_core.h`) |
| `tackykeyring/` | `tackykeyring` | `make tackykeyring` | `native/tacky-core`'s keyring (`tacky_keyring_*`); `libtacky_core.so` lands beside it |
| `tackyxml/` | `tackyxml` | `make tackyxml` | the XML boundary of `native/tacky-xmpp` |
| `tackytls/` | `tackytls` | `make tackytls` | TLS as a Tcl stacked channel over `native/tacky-core`'s sans-io rustls (`tacky_tls_*`) |
| `tclcrypto/` | `tclcrypto` | `make tclcrypto` | LibreSSL's libcrypto (standalone: its own Makefile, README and tests) |
| `tclemnotify/` | `tclemnotify` | the wasm build (`platforms/wasm.mk`) | the browser's event notifier (standalone, like tclcrypto) |
| `tackymedia/` | `tackymedia::rtc` (and `tackymedia::view`) | `make media` (`another-rtc` or `webrtc`, whichever `MEDIA_BACKEND` names) | `native/tacky-media`'s C ABI, `another_rtc.h`: on `another-rtc`, linked against libanother_rtc (libdatachannel, rtc-ma and rtc-mv), installed by that directory's make first; on `webrtc`, built with no implementation linked in (`-DTACKYMEDIA_NO_LINKED`) and opening `dist/libanother_rtc_webrtc.so` by path (`open -lib`), as either build can any library implementing the header; `tackymedia.c` is the binding (its header comment lists the commands), `view.c` the Tk viewer of a frame stream, built on another-rtc where Tk's headers are and linked with rtc-mv's stream reader |

One more extension is built from outside this directory into the same
`_build/ext/`: `tackyomemo` from `native/tacky-omemo/tcl` (`make tackyomemo`,
with libomemo-c and LibreSSL's libcrypto linked in).

`taco` requires `sqlite3`, `tackykeyring`, `tackycore`, `tackyxml`,
`tackyomemo` and `tclcrypto` at load time (tackystorage.tcl, storage.tcl,
connection.tcl, omemo.tcl, transfer.tcl, push.tcl), and `tackyhttp` (Tcl,
lib/tackyhttp) loads `tackytls` at its first https request; `tackymedia::rtc`
is loaded by the native media backends only (`webrtc` or `another-rtc`; a
build with neither has no `_build/ext/tackymedia/` at all). They are built under
`_build/ext/` rather than into `lib/` because Tcl scans one level of
subdirectories of every `auto_path` entry, and `lib/` is the script tree
tcl.mk bundles; the shared objects are the development form of what tcl.mk
links statically into `libtacky.a` (ROBOTS.md §7.5), and each `lib/<name>/`
index registers the static package inside the image and nothing from a
checkout.

To use them:

    lappend auto_path {*}[glob -type d _build/ext/*]
    package require sqlite3; package require tackyomemo      ;# tclsh9.0

`tests/run.tcl` does exactly that for the `tests/taco/` and
`tests/taco_integration/` suites, and `deps.mk`'s `test-tackykeyring` /
`test-tackycore` run the `tests/tcl/*.tcl` ones; each extension's own suite
is under its `tests/` (`make test-<name>`).

`libanother_rtc.so.1` and the `libdatachannel.so` it links live beside
`tackymedia.so`, whose RUNPATH is `$ORIGIN`, so `_build/ext/tackymedia/` can
move as a unit.
