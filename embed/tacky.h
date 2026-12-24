/*
 * tacky.h - C ABI for driving the tacky XMPP backend as a linked library.
 *
 * The library runs a Tcl interpreter (the backend and the tacky::core::wire JSON
 * contract) on a dedicated backend thread. The host talks to it purely in JSON:
 *
 *   - tacky_send()  feeds a request  ["module","method",{args}]        (or +token)
 *   - the emit callback delivers replies ["result",token,data] /
 *     ["error",token,msg] and events ["event",module,"Event",{args}];
 *     with the option "-error-detail", "1" an error reply may have a fourth
 *     element, an object with the stanza error's condition and type or the
 *     library's own code (since 1.5.0)
 *
 * Threading contract (TDLib-style):
 *   - The emit callback fires on the BACKEND thread, not the caller's. Copy the
 *     bytes out, hand them to your own thread/loop, and return promptly. Do NOT
 *     block inside it and do NOT re-enter tacky (no tacky_send/destroy from it).
 *     It can fire before tacky_create() returns - have `ud` fully initialized
 *     before calling.
 *   - tacky_send() is safe to call from any thread; it queues the request onto
 *     the backend thread and returns immediately.
 *   - Create/destroy should be driven from a single owning thread.
 */
#ifndef TACKY_H
#define TACKY_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The version of this ABI: the functions below and the framing of the JSON
 * they carry (one request or one message per call, the shapes above). It
 * moves only when a host built against an older header would break; the
 * wire API's methods and events have their own version (schema/
 * tacky.schema.json's "version") and the release its own (LibraryVersion).
 * A release package's share/libtacky/manifest.json and libtacky.pc carry
 * all three (abi, wire, version). Since 1.3.0. */
#define TACKY_ABI_VERSION 1

typedef struct tacky tacky;

/* Delivers one JSON message from the backend. `json` is UTF-8, `len` bytes, and
 * is NOT valid after the callback returns - copy what you need. `ud` is the
 * opaque pointer passed to tacky_create(). */
typedef void (*tacky_emit_fn)(void *ud, const char *json, size_t len);

/* Start the backend thread and construct the backend. `backend_args` is a NULL-
 * terminated array of C strings forwarded to its constructor (may be NULL
 * for none). Returns as soon as requests can be queued; the backend
 * initializes asynchronously and processes queued requests, in order, once it
 * is up. Returns NULL only if the backend thread cannot be started.
 * If initialization fails, the backend emits
 * ["event","backend","Dead",{"error":...}] and goes dead: no replies ever
 * arrive, and the handle must still be passed to tacky_destroy(). */
tacky *tacky_create(const char *const *backend_args,
                    tacky_emit_fn emit, void *ud);

/* Queue a JSON request onto the backend thread. `json` is UTF-8, `len` bytes
 * (an invalid sequence reaches the backend as U+FFFD); the bytes are copied,
 * so the caller keeps ownership. */
void tacky_send(tacky *t, const char *json, size_t len);

/* Tear down: stop the backend (its destructor runs on the backend thread,
 * after any request still running there has returned) and free the handle.
 * Waits for the backend to finish, up to a bound (two seconds unless the
 * library was built with another TACKY_REAP_MS); a backend that takes
 * longer is left to finish on its own, with the callback disarmed and its
 * handle leaked. Either way no callback is running when this returns and
 * none fires afterwards, so `ud` may be freed at once: a callback already
 * running at the bound is waited for, which is why it must not block. */
void tacky_destroy(tacky *t);

/* tacky_destroy with the host's own bound: waits up to `max_ms`
 * milliseconds for the backend to finish, then behaves as tacky_destroy
 * does at its bound. 0 is no bound: it returns only once the backend has
 * finished, and never if its destroy never ends. A host about to end its
 * process passes a generous bound (say 15000): a backend left running
 * when the process exits is torn down under its destructor, a store
 * commit included. tacky_destroy(t) is tacky_destroy_wait(t,
 * TACKY_REAP_MS). */
void tacky_destroy_wait(tacky *t, unsigned int max_ms);

/* The end-to-end encryption protocols this library was built with, one bit
 * each (since 1.3.0): each is a build option (libtacky's protocols.mk, WITH_OMEMO
 * and the rest), and one left out is not in the library at all -- its
 * methods answer an error with errorcode {TACKY NOT_BUILT <name>} and
 * nothing of it goes on the wire. The same set as the wire's `library
 * version` answers in `protocols`, by the names in brackets. A bit this
 * header does not name may be set by a later library: ignore it. Callable
 * at any time from any thread, with or without a handle. */
#define TACKY_PROTOCOL_OMEMO     0x01u /* [omemo] OMEMO (XEP-0384), 0.3 and 2 */
#define TACKY_PROTOCOL_OLM       0x02u /* [olm] Matrix's Olm and Megolm, through a gateway */
#define TACKY_PROTOCOL_OTR       0x04u /* [otr] OTR version 3 secret chats */
#define TACKY_PROTOCOL_MTPROTO   0x08u /* [mtproto] MTProto 2.0 secret chats */
#define TACKY_PROTOCOL_MATRIXRTC 0x10u /* [matrixrtc] MatrixRTC calls (over the LiveKit client) */
#define TACKY_PROTOCOL_OPENPGP   0x20u /* [openpgp] OpenPGP (XEP-0373, XEP-0374, Delta Chat mail), since 1.5.0 */
#define TACKY_PROTOCOL_MLS       0x40u /* reserved: MLS (RFC 9420), not built since 1.3.0 (parked for 2.0); never set, never reused */
#define TACKY_PROTOCOL_LIVEKIT   0x80u /* [livekit] the LiveKit client: calls on a LiveKit SFU (MatrixRTC, MUX voice channels), since 1.3.0-beta6 */
#define TACKY_PROTOCOL_CHATMAIL  0x100u /* [chatmail] Delta Chat through the domain's mail gateway (over OpenPGP), since 1.5.0 */
unsigned int tacky_protocols(void);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_H */
