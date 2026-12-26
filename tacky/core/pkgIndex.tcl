set dir [file dirname [info script]]
# core's Tcl half, beside the C extension `tacky::core` (ext/core/): the
# wire a host's calls go through, the store and the keyring's typed layer,
# one package each. Until 2026-10-07 these were `tacky::wire`,
# `tacky::storage` and `tacky::keyring` in tacky/wire/, tacky/storage/ and
# tacky/keyring/ (and before that `tackywire`, `tackystorage` and
# `tackykeyring`). The keyring's native commands are the core extension's
# own (`::tacky::core::keyring::native::*`), with no package of their own:
# from a checkout that is the shared object in _build/ext/core/, inside
# libtacky.a and the browser worker the core extension's static Init.
package ifneeded tacky::core::wire 0.1 [list source [file join $dir wire.tcl]]
package ifneeded tacky::core::storage 0.1 [list source [file join $dir storage.tcl]]
package ifneeded tacky::core::keyring 0.2 [list source [file join $dir keyring.tcl]]
# `tacky::core::net` (socket and tls) is the C extension's alone and is not
# listed here; HTTP is the library tacky/http, with its own pkgIndex.tcl.
# What this build carries (build.tcl): the end-to-end encryption protocols
# built in, since 1.3.0.
package ifneeded tacky::core::build 0.1 [list source [file join $dir build.tcl]]
# snit's type language over TclOO (type.tcl): what the backend's types are
# defined with since 2026-11-20.
package ifneeded tacky::core::type 0.1 [list source [file join $dir type.tcl]]
# The process's clock (clock.tcl): what the library reads the time and sets
# its timers through, so that a suite can stop it; since 2026-11-26.
package ifneeded tacky::core::clock 0.1 [list source [file join $dir clock.tcl]]
# A bounded reader of a zip archive in memory (zip.tcl): what a WebXDC
# app's .xdc is read with; since 1.4.0.
package ifneeded tacky::core::zip 0.1 [list source [file join $dir zip.tcl]]
# A child process speaking JSON lines (child.tcl): requests matched to their
# answers under bounds, an orderly stop; for a server-side program; since 1.5.0.
package ifneeded tacky::core::child 0.1 [list source [file join $dir child.tcl]]
