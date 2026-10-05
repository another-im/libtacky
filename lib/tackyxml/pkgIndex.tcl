# Bundled build only. Inside libtacky.a (and the one-file executables) `tackyxml` is a
# static package registered by embed/tacky.c, reached with `load {} Tackyxml`.
# From a checkout the same package is the shared object in _build/ext/tackyxml/, so
# this index registers nothing there -- both saying `tackyxml 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tackyxml 0.1 [list load {} Tackyxml]
}
