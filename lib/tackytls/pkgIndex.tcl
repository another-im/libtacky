# Bundled build only. Inside libtacky.a (and the one-file executables) `tackytls` is a
# static package registered by embed/tacky.c, reached with `load {} Tackytls`.
# From a checkout the same package is the shared object in _build/ext/tackytls/, so
# this index registers nothing there -- both saying `tackytls 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tackytls 0.1 [list load {} Tackytls]
}
