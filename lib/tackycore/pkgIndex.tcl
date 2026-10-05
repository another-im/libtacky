# Bundled build only. Inside libtacky.a (and the one-file executables)
# `tackycore` is a static package registered by embed/tacky.c, reached with
# `load {} Tackycore`. From a checkout the same package is the shared object
# in _build/ext/tackycore/, so this index registers nothing there -- both
# saying `tackycore 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tackycore 0.1 [list load {} Tackycore]
}
