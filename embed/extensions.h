/*
 * extensions.h - the C extensions libtacky.a links in, as one X-macro list.
 *
 * embed/tacky.c calls each one's <Name>_Init on every backend interp before
 * the boot, so `package require <pkg>` finds the package already provided and
 * the image needs no index for any of them. A new extension is a line here
 * and its archive in the Makefile's EXT_STATIC_LIBS (and in the cross
 * builds' lists); nothing else names it.
 *
 *   X(Sqlite3)       sqlite3: SQLCipher over tacky-crypto, the store (ext/sqlite3)
 *   X(Tackykeyring)  the keyring over the Rust core (ext/tackykeyring)
 *   X(Tackycore)     tacky::core, the Rust core's call/poll, with the
 *                    packages tackyxml (tacky::xml, the carried stanzas'
 *                    XML) and tackytls (TLS as a stacked channel, for
 *                    lib/tackyhttp) from the same Init (ext/tackycore)
 *   X(Tackyomemo)    the OMEMO ratchet's commands over tacky-ratchet (ext/tackyomemo)
 *   X(Tackycrypto)     the tackycrypto package, hashes and ciphers over
 *                    tacky-crypto (ext/tackycrypto)
 *   X(Tackymedia)    tackymedia::rtc, the media binding with no
 *                    implementation linked in, which opens
 *                    libtackymedia_webrtc by path (ext/tackymedia); only in
 *                    an archive built without TACKY_WITHOUT_AV, which the
 *                    Makefile defines for every build but webrtc's
 */
#ifdef TACKY_WITHOUT_AV
#define TACKY_EXTENSIONS_AV(X)
#else
#define TACKY_EXTENSIONS_AV(X) X(Tackymedia)
#endif

#define TACKY_EXTENSIONS(X) \
    X(Sqlite3)              \
    X(Tackykeyring)         \
    X(Tackycore)            \
    X(Tackyomemo)           \
    X(Tackycrypto)            \
    TACKY_EXTENSIONS_AV(X)
