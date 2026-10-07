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
package ifneeded tacky::core::keyring 0.1 [list source [file join $dir keyring.tcl]]
