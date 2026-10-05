# Bundled build only. Inside libtacky.a (and the one-file executables) `tclcrypto` is a
# static package registered by embed/tacky.c, reached with `load {} Tclcrypto`.
# From a checkout the same package is the shared object in _build/ext/tclcrypto/,
# so this index registers nothing there -- both saying `tclcrypto 0.1` would collide.
if {[string match //zipfs:* $dir]} {
    package ifneeded tclcrypto 0.1 [list load {} Tclcrypto]
}
