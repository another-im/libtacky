# Bundled build only. Inside libtacky.a (and the one-file executables)
# `tackycore`, `tackyxml` and `tackytls` are one static library registered by
# embed/tacky.c, whose Init provides all three, reached with `load {}
# Tackycore`. From a checkout the same packages are the shared object in
# _build/ext/tackycore/, so this index registers nothing there -- both
# saying `tackycore 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tackycore 0.1 [list load {} Tackycore]
    package ifneeded tackyxml 0.1 [list load {} Tackycore]
    package ifneeded tackytls 0.1 [list load {} Tackycore]
}
