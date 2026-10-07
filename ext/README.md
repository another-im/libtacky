# ext/ — the Tcl 9 extensions

The C that puts the native libraries in front of Tcl: each directory is one
stubs-linked extension, built by `deps.mk` into `_build/ext/<name>/` (`make
<name>`, or `make floor` for all of them; inside the build container with
`docker/run.sh`). Nothing under `_build/` is checked in, and nothing prebuilt
is dropped there: if it does not build from source it is not reproducible.

| source | package | built by | over |
|---|---|---|---|
| `common.h` | — | — | the header layer every binding shares |
| `sqlite3/` | `sqlite3` | `make sqlite3` | SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`, `SQLCIPHER_VER`), with our provider over `tacky-crypto` (`tacky-crypto/sqlcipher/sqlcipher_tacky.c`) |
| `tackycore/` | `tackycore`, `tackyxml`, `tackytls` | `make tackycore` | the binding of `tacky-core`, one shared object (`tackycore/README.md`): the stream core (`tacky_stream.h`, `tacky::stream`) with its delivery on the Tcl event loop, the XML fragments (`tacky_xml_*`), and TLS as a Tcl stacked channel over the sans-io rustls (`tacky_tls_*`) |
| `tackykeyring/` | `tackykeyring` | `make tackykeyring` | `tacky-core`'s keyring (`tacky_keyring_*`); `libtacky_core.so` lands beside it |
| `tackyomemo/` | `tackyomemo` | `make tackyomemo` | the OMEMO ratchet of `tacky-omemo` (`tacky_omemo.h`), its archive linked in; one command per ABI function (`tackyomemo/README.md`) |
| `tackycrypto/` | `tackycrypto` | `make tackycrypto` | `tacky-crypto` (`tacky_crypto.h`, its static library linked in); `tackycrypto` until 2026-10-07 (README beside it) |
| `tackymedia/` | `tackymedia::rtc` (and `tackymedia::view`) | `make media` (`datachannel` or `webrtc`, whichever `MEDIA_BACKEND` names) | `tacky-media`'s C ABI, `tacky_media.h`: on `datachannel`, linked against libtackymedia (libdatachannel, rtc-ma and rtc-mv), installed by that directory's make first; on `webrtc`, built with no implementation linked in (`-DTACKYMEDIA_NO_LINKED`) and opening `dist/libtackymedia_webrtc.so` by path (`open -lib`), as either build can any library implementing the header; `tackymedia.c` is the binding (its header comment lists the commands), `view.c` the Tk viewer of a frame stream, built on datachannel where Tk's headers are and linked with rtc-mv's stream reader |

`tacky::xmpp::client` requires `sqlite3`, `tackykeyring`, `tackycore`, `tackyxml`,
`tackyomemo` and `tackycrypto` at load time (lib/storage/storage.tcl; the
client's storage.tcl, connection.tcl, omemo.tcl, transfer.tcl, push.tcl), and `tacky::https::request` (Tcl,
lib/https) loads `tackytls` at its first https request
(`tackycore`, `tackyxml` and `tackytls` are one shared object, so the
first of them to be required provides the other two); `tackymedia::rtc`
is loaded by the native media backends only (`webrtc` or `datachannel`; a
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

`tests/run.tcl` does exactly that for the `tests/client/` and
`tests/integration/` suites, and `deps.mk`'s `test-tackykeyring` /
`test-tackycore` run the `tests/tcl/*.tcl` ones; each extension's own suite
is under its `tests/` (`make test-<name>`). Their fault halves
(`test_<name>_faults.tcl`) run under `tests/c/fault_shim.c`
(`deps.mk`'s `fault-shim`), preloaded so a suite reaches the binding's answer
to a panic below it rather than the real call.

`libtackymedia.so.1` and the `libdatachannel.so` it links live beside
`tackymedia.so`, whose RUNPATH is `$ORIGIN`, so `_build/ext/tackymedia/` can
move as a unit.
