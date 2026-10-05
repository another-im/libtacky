/*
 * tacky_core.h - the C ABI of the core (tacky-core), in libtacky_core.
 *
 * Written by hand: src/tackycore.rs is kept out of cbindgen's
 * tacky_ffi.h, and this file follows its doc comments. Keep the two
 * in step when either changes.
 *
 * Two calls, one word about the disk, and a lifecycle. A host speaks the frames of ROBOTS.md (Architecture)
 * §2.1 to the module "core":
 *
 *   request  ["core","method",{args}]          notify, no reply
 *            ["core","method",{args},token]    request, exactly one reply
 *   reply    ["result",token,data] | ["error",token,"message"]
 *   event    ["event","core","Name",{args}]
 *
 * tacky_core_call hands in one request and returns its reply;
 * tacky_core_poll drains events. The methods,
 * arguments and events are the module docs of tacky-core's src/host.rs.
 *
 * Conventions (those of tacky_ffi.h):
 *   - Every function returning int returns TACKY_CORE_OK or an error code;
 *     tacky_core_last_error() then holds a NUL-terminated message for the
 *     calling thread (the same slot as axs_last_error).
 *   - Buffers handed out (uint8_t **out, size_t *out_len) are freed with
 *     tacky_core_free(p, len), exactly once. A null *out means "nothing".
 *   - The handle is internally synchronised; only tacky_core_destroy must
 *     not overlap another call on it.
 *   - The notify runs on whatever thread queued a frame (a transport thread,
 *     or the caller's own inside tacky_core_call). It
 *     must only wake the host's event loop and must not call back into
 *     tacky_core_*. It is never called once tacky_core_destroy has returned,
 *     so its user data may be freed right after.
 *   - A Rust panic inside any call is caught and reported as
 *     TACKY_CORE_E_PANIC; the handle stays valid.
 *   - Frames are UTF-8 JSON, not NUL-terminated, carrying their length.
 */
#ifndef TACKY_CORE_H
#define TACKY_CORE_H

#include <stddef.h>
#include <stdint.h>

#include "tacky_ffi.h"

#define TACKY_CORE_OK 0
/* A null pointer, or a frame that is not UTF-8. */
#define TACKY_CORE_E_ARG 1
/* A Rust panic below the ABI, caught at the boundary. */
#define TACKY_CORE_E_PANIC 2

typedef struct TackyCore TackyCore;

/* "Frames are waiting, come and poll." */
typedef void (*TackyCoreNotifyFn)(void *ud);

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Open a core in the client role (["core","role",{"role":"component"}]
 * changes it). `notify` may be NULL for a host that polls on its own
 * schedule. NULL on failure, with the message in tacky_core_last_error().
 */
TackyCore *tacky_core_open(TackyCoreNotifyFn notify, void *ud);

/*
 * Handle one request frame. *out receives the reply frame, or NULL for a
 * notify. A malformed frame is answered with
 * ["error", token-or-null, "..."], not refused.
 */
int tacky_core_call(TackyCore *c, const uint8_t *json, size_t len,
                    uint8_t **out, size_t *out_len);

/* The next event in *out, or NULL when there is none. */
int tacky_core_poll(TackyCore *c, uint8_t **out, size_t *out_len);

/*
 * Everything the host has `handled` on every account is on disk: each
 * account releases the acks it was holding and sends the <a/> it owes
 * (LOCALSTORE.md §4). Call it after each batch of inbound stanzas has been
 * written and committed with a real fsync behind it (in the browser worker,
 * after a sync to IndexedDB that returned). The frame
 * ["core","durable",{}] is the same call.
 */
int tacky_core_durable(TackyCore *c);

/* Free a buffer from tacky_core_call or tacky_core_poll (zeroed first). */
void tacky_core_free(uint8_t *p, size_t len);

/*
 * Close every connection without ceremony and free the handle. The notify is never called after this returns.
 */
void tacky_core_destroy(TackyCore *c);

/* The last error on this thread, NUL-terminated; "" when there was none. */
const char *tacky_core_last_error(void);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_CORE_H */
