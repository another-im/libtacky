# Tcl 9 extensions — build output

Everything in here is built from source by `deps.mk` (`make <target>` in
this repository, or `make <target>` from the superproject, either
inside the build container); nothing is checked in. Do not drop prebuilt binaries here: if it doesn't build from
source it isn't reproducible.

| Directory | Package | Built by | Source, over |
|---|---|---|---|
| `sqlite3/` | `sqlite3` | `make sqlite3` | `ext/sqlite3`: SQLCipher's amalgamation and `tclsqlite.c` from the pinned tarball (`deps.mk`, `SQLCIPHER_VER`), with our LibreSSL provider and libcrypto linked in; the package version is SQLite's (LOCALSTORE.md §2) |
| `tackykeyring/` | `tackykeyring` | `make tackykeyring` | `ext/tackykeyring`, over `tacky-core` (the keyring, Rust); `libtacky_core.so` lands beside it and `tackyxml`/`tackytls`/`tackycore` share that one copy through an `$ORIGIN/../tackykeyring` RUNPATH |
| `tackyxml/` | `tackyxml` | `make tackyxml` | `ext/tackyxml`, the XML boundary of `tacky-xmpp` |
| `tackytls/` | `tackytls` | `make tackytls` | `ext/tackytls`, TLS as a Tcl stacked channel over `tacky-core`'s sans-io rustls (`tacky_tls_*`) |
| `tackycore/` | `tackycore` | `make tackycore` | `ext/tackycore`, over `tacky-core` through the FFI |
| `tackyomemo/` | `tackyomemo` | `make tackyomemo` | `tacky-omemo/tcl`, with libomemo-c and LibreSSL's libcrypto linked in |
| `tclcrypto/` | `tclcrypto` | `make tclcrypto` | `ext/tclcrypto` (standalone, its own Makefile), LibreSSL's libcrypto linked in |
| `rtc/` | `tackymedia::datachannel::rtc` | `make another-rtc` (`MEDIA_BACKEND=another-rtc`) | the another-rtc repository's libdatachannel binding, through its `make tcl-ext` (`deps.mk`, `ANOTHER_RTC_DIR`); `libdatachannel.so` lives beside it |
| `rtcma/` | `tackymedia::datachannel::audio` | likewise | another-rtc's rtc-ma with bundled Opus |
| `rtcmv/` | `tackymedia::datachannel::video` | likewise | another-rtc's rtc-mv with bundled libvpx |

`taco` requires `sqlite3`, `tackykeyring`, `tackycore`, `tackyxml`, `tackyomemo`
and `tclcrypto` at load time (tackystorage.tcl, storage.tcl, connection.tcl, omemo.tcl, transfer.tcl,
push.tcl), and `tackyhttp` (Tcl, lib/tackyhttp) loads `tackytls` at
its first https request; the
a/v three, only on a `MEDIA_BACKEND=another-rtc` build, are loaded by the
`another-rtc` media backend (a webrtc build has none of them: its backend is
`dist/libtacky_webrtc.so`). They live here rather than
in `lib/` because Tcl scans one level of subdirectories of every `auto_path`
entry, and `lib/` is the script tree tcl.mk bundles; the shared objects
are the development form of what tcl.mk links statically into
`libtacky.a` (ROBOTS.md §7.5).

To use them:

    lappend auto_path {*}[glob -type d ext-tcl9/*]
    package require sqlite3; package require tackyomemo      ;# tclsh9.0

`tests/run.tcl` does exactly that for the `tests/taco/` and
`tests/taco_integration/` suites, and `deps.mk`'s `test-tackykeyring` / `test-tackycore`
run the `tests/tcl/*.tcl` ones.

`libdatachannel.so` lives beside `rtc.so`, and the three a/v extensions
another-rtc installs carry an `$ORIGIN`-relative RUNPATH (`rtcma`/`rtcmv`: `$ORIGIN/../rtc`), so the
directory can move as a unit.
