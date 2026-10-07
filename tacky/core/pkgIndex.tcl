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
# net/ cannot carry its own pkgIndex.tcl: Tcl's pkgUnknown scans only one
# directory level below each auto_path entry, so this index registers it
# too (as tacky/xmpp/pkgIndex.tcl does for session/, client/ and
# component/). `tacky::core::net` (net/net.tcl, sourcing net/http.tcl) is
# the HTTP engine, dialing over the extension's own
# ::tacky::core::net::socket::connect and wrapping an https URL's channel
# in ::tacky::core::net::tls::import (the handle's -tls, pluggable); the
# net package was `tacky::net` in tacky/net/ for part of 2026-10-07.
package ifneeded tacky::core::net 0.2 [list source [file join $dir net net.tcl]]
