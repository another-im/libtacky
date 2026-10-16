/*
 * tacky.h - C ABI for driving the tacky XMPP backend as a linked library.
 *
 * The library runs a Tcl interpreter (the backend and the tacky::core::wire JSON
 * contract) on a dedicated backend thread. The host talks to it purely in JSON:
 *
 *   - tacky_send()  feeds a request  ["module","method",{args}]        (or +token)
 *   - the emit callback delivers replies ["result",token,data] /
 *     ["error",token,msg] and events ["event",module,"Event",{args}]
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
 * milliseconds, or until the backend has finished when `max_ms` is 0, and
 * then behaves as tacky_destroy does at its bound. For a host about to end
 * its process: a backend left to finish on its own is still running when
 * the process exits, and `exit` tears down state its destructor still uses
 * (a store's last encrypted commit crashed under a desktop app's exit, its
 * three accounts' destroy past the two seconds). A host quitting waits
 * for the destroy to end; one destroying a backend and carrying on keeps
 * tacky_destroy's bound. tacky_destroy(t) is tacky_destroy_wait(t,
 * TACKY_REAP_MS). */
void tacky_destroy_wait(tacky *t, unsigned int max_ms);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_H */
