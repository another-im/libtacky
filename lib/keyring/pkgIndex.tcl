# `tacky::keyring`, the typed Tcl layer over the `tackykeyring` extension
# (the package `tacky::keyring::native`):
# from a checkout that is the shared object in _build/ext/tackykeyring/,
# whose own index names it; inside libtacky.a and the browser worker the host
# calls Tackykeyring_Init, which provides it.
set dir [file dirname [info script]]
package ifneeded tacky::keyring 0.1 [list source [file join $dir keyring.tcl]]
