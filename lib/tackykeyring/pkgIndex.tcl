# Two packages. `tacky::keyring` is the typed Tcl layer, tackykeyring.tcl
# beside this file, and is registered from any directory. `tackykeyring` is
# the extension it requires: inside libtacky.a (and the bundled binaries) a
# static package registered by embed/tacky.c, reached with `load {}
# Tackykeyring`, so that is registered here for a zipfs image only. From a
# checkout the same package is the shared object in _build/ext/tackykeyring/,
# whose own index names it -- both saying `tackykeyring 0.1` would collide.
set dir [file dirname [info script]]
package ifneeded tacky::keyring 0.1 [list source [file join $dir tackykeyring.tcl]]
if {[string match //zipfs:* $dir]} {
    package ifneeded tackykeyring 0.1 [list load {} Tackykeyring]
}
