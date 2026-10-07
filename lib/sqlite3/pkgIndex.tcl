# Bundled build only. Inside libtacky.a and the executables `sqlite3` (SQLCipher
# over tacky-crypto, ext/sqlite3/) is a static package registered by embed/tacky.c
# and embed/tackyd_static.c, reached with `load {} Sqlite3`. From a checkout the
# same package is the shared object in _build/ext/sqlite3/, so this index
# registers nothing there -- both saying `sqlite3 3.51.3` would collide. The
# version is the amalgamation's SQLITE_VERSION, which Tcl_PkgProvide reports;
# a bump of the SQLCipher pin (deps.mk SQLCIPHER_VER) changes it here too.
if {[string match //zipfs:* $dir]} {
    package ifneeded sqlite3 3.51.3 [list load {} Sqlite3]
}
