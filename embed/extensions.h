/*
 * extensions.h - the C extensions libtacky.a links in, as one X-macro list.
 *
 * embed/tacky.c calls each one's <Name>_Init on every backend interp before
 * the boot, so `package require <pkg>` finds the package already provided and
 * the image needs no index for any of them. A new extension is a line here
 * and its archive in the Makefile's EXT_STATIC_LIBS (and in the cross
 * builds' lists); nothing else names it.
 *
 *   X(Sqlite3)       sqlite3: SQLCipher over tacky-crypto, the store (deps.mk's
 *                    sqlite3; its suites in ext/core/tests)
 *   X(Tackycore)     the package tacky::core: tacky::core::stream, the Rust
 *                    stream core, tacky::core::xml (the carried stanzas'
 *                    XML), tacky::core::json, tacky::core::keyring::native
 *                    (the keyring and the profile lock; the extension
 *                    Tackykeyring until 2026-10-07) and tacky::core::tls
 *                    (TLS as a stacked channel) (ext/core)
 *   X(Tackyomemo)    the OMEMO ratchet's commands over tacky-omemo (ext/omemo)
 *   X(Tackyolm)      the package tacky::olm, Olm and Megolm (Matrix's end-to-end
 *                    encryption) over tacky-olm (ext/olm)
 *   X(Tackyotr)      the package tacky::otr, OTR version 3's cryptography over
 *                    tacky-otr (ext/otr)
 *   X(Tackymtproto)  the package tacky::mtproto, MTProto 2.0's end-to-end
 *                    encryption (Telegram's secret chats) over tacky-mtproto
 *                    (ext/mtproto)
 *   X(Tackymatrixrtc) the package tacky::matrixrtc, MatrixRTC's media side
 *                    (LiveKit signalling, frame encryption, key policy) over
 *                    tacky-matrixrtc (ext/matrixrtc)
 *   X(Tackycrypto)     the tacky::crypto package, hashes and ciphers over
 *                    tacky-crypto (ext/crypto)
 *   X(Tackymedia)    tacky::media::rtc, the media binding with no
 *                    implementation linked in, which opens
 *                    libtackymedia_webrtc by path (ext/media); only in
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
    X(Tackycore)            \
    X(Tackyomemo)           \
    X(Tackyolm)             \
    X(Tackyotr)             \
    X(Tackymtproto)         \
    X(Tackymatrixrtc)       \
    X(Tackycrypto)            \
    TACKY_EXTENSIONS_AV(X)
