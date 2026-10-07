/*
 * extensions.h - the C extensions libtacky.a links in, as one X-macro list.
 *
 * embed/tacky.c calls each one's <Name>_Init on every backend interp before
 * the boot, so `package require <pkg>` finds the package already provided and
 * the image needs no index for any of them. A new extension is a line here
 * and its archive in the Makefile's EXT_STATIC_LIBS (and in the cross
 * builds' lists); nothing else names it.
 *
 *   X(Sqlite3)       sqlite3: SQLCipher over LibreSSL, the store (ext/sqlite3)
 *   X(Tackykeyring)  the keyring over the Rust core (ext/tackykeyring)
 *   X(Tackyxml)      tacky::xml, the carried stanzas' XML (ext/tackyxml)
 *   X(Tackytls)      TLS as a stacked channel, for lib/tackyhttp (ext/tackytls)
 *   X(Tackycore)     tacky::core, the Rust core's call/poll (ext/tackycore)
 *   X(Tackyomemo)    OMEMO over tacky-omemo (native/tacky-omemo/tcl)
 *   X(Tclcrypto)     hashes and ciphers over LibreSSL (ext/tclcrypto)
 */
#define TACKY_EXTENSIONS(X) \
    X(Sqlite3)              \
    X(Tackykeyring)         \
    X(Tackyxml)             \
    X(Tackytls)             \
    X(Tackycore)            \
    X(Tackyomemo)           \
    X(Tclcrypto)
