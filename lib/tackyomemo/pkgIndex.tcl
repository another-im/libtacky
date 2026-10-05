# Bundled build only. Inside libtacky.a (and the one-file executables) `tackyomemo` is a
# static package registered by embed/tacky.c, reached with `load {} Tackyomemo`.
# From a checkout the same package is the shared object in _build/ext/tackyomemo/, so
# this index registers nothing there -- both saying `tackyomemo 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tackyomemo 0.1 [list load {} Tackyomemo]
}
