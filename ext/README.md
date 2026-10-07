# ext/ — the Tcl 9 extensions

The C that puts the native libraries in front of Tcl: four directories,
`core/`, `crypto/`, `media/` and `omemo/`, each one stubs-linked extension,
built by `deps.mk` into `_build/ext/<name>/` (`make <name>`, or `make floor`
for all of them; inside the build container with `docker/run.sh`), beside
the `sqlite3` package, which has no source directory here. Nothing under `_build/` is checked in, and nothing prebuilt
is dropped there: if it does not build from source it is not reproducible.

| source | package | built by | over |
|---|---|---|---|
| `common.h` | — | — | the header layer every binding shares |
| — | `sqlite3` | `make sqlite3` (into `_build/ext/sqlite3/`) | SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`, `SQLCIPHER_VER`), with our provider over `tacky-crypto` (`tacky-crypto/sqlcipher/sqlcipher_tacky.c`); its tests live under `core/tests/` (`test_sqlite3.tcl`, `test_sqlite3_provider.c`, `fixtures/`; `make test-sqlite3`) |
| `core/` | `tacky::core` | `make core` | the binding of `tacky-core`, one shared object (`core/README.md`) with `libtacky_core.so` beside it: the stream core (`tacky_core.h`, `tacky::core::stream`) with its delivery on the Tcl event loop, the XML fragments (`tacky_xml_*`), JSON (`tacky_json_*`), the keyring and the profile lock (`tacky_keyring_*`, `tacky::core::keyring::native::*`; the extension `tacky::keyring::native` in `keyring/` until 2026-10-07), a TCP connect by the stream core's dial handed over as a Tcl socket (`tacky_net_socket_*`, `tacky::core::net::socket::connect/cancel`; not in the browser build), and TLS as a Tcl stacked channel over the sans-io rustls (`tacky_net_tls_*`, `tacky::core::net::tls::*`; `tacky::core::tls` and `tacky_tls_*` until 2026-10-07) |
| `omemo/` | `tacky::omemo` | `make omemo` | the OMEMO ratchet of `tacky-omemo` (`tacky_omemo.h`), its archive linked in; one command per ABI function (`omemo/README.md`) |
| `crypto/` | `tacky::crypto` | `make crypto` | `tacky-crypto` (`tacky_crypto.h`, its static library linked in); `tackycrypto` until 2026-10-07 (README beside it) |
| `media/` | `tacky::media::rtc` (and `tacky::media::view`) | `make media` (`datachannel` or `webrtc`, whichever `MEDIA_BACKEND` names) | `tacky-media`'s C ABI, `tacky_media.h`: on `datachannel`, linked against libtackymedia (libdatachannel, rtc-ma and rtc-mv), installed by that directory's make first; on `webrtc`, built with no implementation linked in (`-DTACKYMEDIA_NO_LINKED`) and opening `dist/libtackymedia_webrtc.so` by path (`open -lib`), as either build can any library implementing the header; `media.c` is the binding (its header comment lists the commands), `view.c` the Tk viewer of a frame stream, built on datachannel where Tk's headers are and linked with rtc-mv's stream reader |

`tacky::xmpp::client` requires `sqlite3`, `tacky::core` (the keyring's
commands through `tacky::core::keyring`), `tacky::omemo` and `tacky::crypto`
at load time (tacky/core/storage.tcl; the client's storage.tcl,
connection.tcl, omemo.tcl, transfer.tcl, push.tcl), and the HTTP library
`tacky::http` (Tcl, `tacky/http/`), which dials with
`tacky::core::net::socket::connect` and wraps https with
`tacky::core::net::tls::import` by default (a pluggable `-tls`); see
`tacky/http/README.md`. (The interim engine `tacky::core::net::http`,
`tacky/core/net/http.tcl`, is the stepping stone the library replaces.)
`tacky::media::rtc`
is loaded by the native media backends only (`webrtc` or `datachannel`; a
build with neither has no `_build/ext/media/` at all). They are built under
`_build/ext/` rather than into `tacky/` because Tcl scans one level of
subdirectories of every `auto_path` entry, and `tacky/` is the script tree
tcl.mk bundles; the shared objects are the development form of what tcl.mk
links statically into `libtacky.a` (ROBOTS.md §7.5), and each `tacky/<name>/`
index registers the static package inside the image and nothing from a
checkout.

To use them:

    lappend auto_path {*}[glob -type d _build/ext/*]
    package require sqlite3; package require tacky::omemo      ;# tclsh9.0

`tests/run.tcl` does exactly that for the `tests/client/` and
`tests/integration/` suites, and `deps.mk`'s `test-core` runs the
`tests/tcl/*.tcl` ones; each extension's own suites are under its `tests/`
(`make test-<name>`; the keyring's are core's, run by `test-core`, and the
`sqlite3` package's are there too, run by `test-sqlite3`). Their fault halves
(`test_<name>_faults.tcl`) run under `tests/c/fault_shim.c`
(`deps.mk`'s `fault-shim`), preloaded so a suite reaches the binding's answer
to a panic below it rather than the real call.

`libtackymedia.so.1` and the `libdatachannel.so` it links live beside
`tackymedia.so`, whose RUNPATH is `$ORIGIN`, so `_build/ext/media/` can
move as a unit.
