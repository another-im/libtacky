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
 *   X(Tackylivekit)  the package tacky::livekit, the LiveKit client
 *                    (LiveKit signalling, frame encryption, key policy) over
 *                    tacky-livekit (ext/livekit)
 *   X(Tackymatrixrtc) the package tacky::matrixrtc, the same commands for
 *                    the MatrixRTC module (ext/livekit, Tackymatrixrtc_Init)
 *   X(Tackyopenpgp)  the package tacky::openpgp, OpenPGP over tacky-openpgp
 *                    (ext/openpgp)
 *   X(Tackycrypto)     the tacky::crypto package, hashes and ciphers over
 *                    tacky-crypto (ext/crypto)
 *   X(Tackymedia)    tacky::media::rtc, the media binding with no
 *                    implementation linked in, which opens
 *                    libtackymedia_webrtc by path (ext/media); only in
 *                    an archive built without TACKY_WITHOUT_AV, which the
 *                    Makefile defines for every build but webrtc's
 *   X(Tackylivekit)  only with TACKY_WITH_LIVEKIT, which the Makefile
 *                    defines once tacky-livekit is in the tree and
 *                    WITH_LIVEKIT=1
 *   X(Tackymatrixrtc) only with TACKY_WITH_MATRIXRTC, which the Makefile
 *                    defines with TACKY_WITH_LIVEKIT and WITH_MATRIXRTC=1
 *
 * The end-to-end encryption protocols are build options (deps.mk's
 * WITH_OMEMO, WITH_OLM, WITH_OTR, WITH_MTPROTO, WITH_LIVEKIT, WITH_MATRIXRTC, WITH_OPENPGP): the
 * Makefile defines TACKY_WITHOUT_<P> for each one left out, and its Init
 * is then not called (nor linked: its archives are not merged). Without
 * any of these defines the list is the full one. TACKY_PROTOCOLS is the
 * same set as tacky_protocols() answers it (embed/tacky.h's
 * TACKY_PROTOCOL_* bits).
 */
#ifdef TACKY_WITHOUT_AV
#define TACKY_EXTENSIONS_AV(X)
#else
#define TACKY_EXTENSIONS_AV(X) X(Tackymedia)
#endif

#ifdef TACKY_WITHOUT_OMEMO
#define TACKY_EXTENSIONS_OMEMO(X)
#define TACKY_PROTOCOLS_OMEMO 0u
#else
#define TACKY_EXTENSIONS_OMEMO(X) X(Tackyomemo)
#define TACKY_PROTOCOLS_OMEMO TACKY_PROTOCOL_OMEMO
#endif
#ifdef TACKY_WITHOUT_OLM
#define TACKY_EXTENSIONS_OLM(X)
#define TACKY_PROTOCOLS_OLM 0u
#else
#define TACKY_EXTENSIONS_OLM(X) X(Tackyolm)
#define TACKY_PROTOCOLS_OLM TACKY_PROTOCOL_OLM
#endif
#ifdef TACKY_WITHOUT_OTR
#define TACKY_EXTENSIONS_OTR(X)
#define TACKY_PROTOCOLS_OTR 0u
#else
#define TACKY_EXTENSIONS_OTR(X) X(Tackyotr)
#define TACKY_PROTOCOLS_OTR TACKY_PROTOCOL_OTR
#endif
#ifdef TACKY_WITHOUT_MTPROTO
#define TACKY_EXTENSIONS_MTPROTO(X)
#define TACKY_PROTOCOLS_MTPROTO 0u
#else
#define TACKY_EXTENSIONS_MTPROTO(X) X(Tackymtproto)
#define TACKY_PROTOCOLS_MTPROTO TACKY_PROTOCOL_MTPROTO
#endif
#ifdef TACKY_WITH_LIVEKIT
#define TACKY_EXTENSIONS_LIVEKIT(X) X(Tackylivekit)
#define TACKY_PROTOCOLS_LIVEKIT TACKY_PROTOCOL_LIVEKIT
#else
#define TACKY_EXTENSIONS_LIVEKIT(X)
#define TACKY_PROTOCOLS_LIVEKIT 0u
#endif
#ifdef TACKY_WITH_MATRIXRTC
#define TACKY_EXTENSIONS_MATRIXRTC(X) X(Tackymatrixrtc)
#define TACKY_PROTOCOLS_MATRIXRTC TACKY_PROTOCOL_MATRIXRTC
#else
#define TACKY_EXTENSIONS_MATRIXRTC(X)
#define TACKY_PROTOCOLS_MATRIXRTC 0u
#endif

#ifdef TACKY_WITHOUT_OPENPGP
#define TACKY_EXTENSIONS_OPENPGP(X)
#define TACKY_PROTOCOLS_OPENPGP 0u
#else
#define TACKY_EXTENSIONS_OPENPGP(X) X(Tackyopenpgp)
#define TACKY_PROTOCOLS_OPENPGP TACKY_PROTOCOL_OPENPGP
#endif

/* Delta Chat has no extension of its own (Tcl over OpenPGP's):
 * TACKY_WITHOUT_CHATMAIL (WITH_CHATMAIL=0) only clears its bit. */
#ifdef TACKY_WITHOUT_CHATMAIL
#define TACKY_PROTOCOLS_CHATMAIL 0u
#else
#define TACKY_PROTOCOLS_CHATMAIL TACKY_PROTOCOL_CHATMAIL
#endif

/* The protocols built in, as tacky_protocols() answers them. */
#define TACKY_PROTOCOLS (TACKY_PROTOCOLS_OMEMO | TACKY_PROTOCOLS_OLM | TACKY_PROTOCOLS_OTR | \
                         TACKY_PROTOCOLS_MTPROTO | TACKY_PROTOCOLS_LIVEKIT | TACKY_PROTOCOLS_MATRIXRTC | \
                         TACKY_PROTOCOLS_OPENPGP | TACKY_PROTOCOLS_CHATMAIL)

#define TACKY_EXTENSIONS(X) \
    X(Sqlite3)              \
    X(Tackycore)            \
    TACKY_EXTENSIONS_OMEMO(X) \
    TACKY_EXTENSIONS_OLM(X) \
    TACKY_EXTENSIONS_OTR(X) \
    TACKY_EXTENSIONS_MTPROTO(X) \
    TACKY_EXTENSIONS_LIVEKIT(X) \
    TACKY_EXTENSIONS_MATRIXRTC(X) \
    TACKY_EXTENSIONS_OPENPGP(X) \
    X(Tackycrypto)          \
    TACKY_EXTENSIONS_AV(X)
