/* test_hooks.h -- what libtackymedia_webrtc.so exports beside tacky_media.h,
 * for tests only (tests/test_contract.c's `hooks`): playing the peer, the
 * data channels' receive cap, the shared camera's state, a pc's frame
 * counts. Not part of the ABI: no host calls them, and they may change with
 * the library. */

#ifndef TACKY_MEDIA_WEBRTC_TEST_HOOKS_H
#define TACKY_MEDIA_WEBRTC_TEST_HOOKS_H

#include "tacky_media.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Queue `ev` on `pc` as if libwebrtc had produced it, to be delivered as any
 * event is (tacky_media_poll or the event thread): plays the peer for a test
 * of the caller's side. The strings and bytes are copied; ev->pc, peer and
 * pc_user are ignored and filled in from `pc`. TACKY_MEDIA_E_INVALID for an
 * unknown type, TACKY_MEDIA_E_CLOSED for a closed pc. */
TACKY_MEDIA_API int tacky_media_test_drive(tacky_media_pc *pc, const tacky_media_event *ev);

/* The receive cap of the data channels made from now on, in bytes queued and
 * not yet delivered (default 16 MiB): past it the channel is closed with
 * `error op dataChannel fatal 1`. cap > 0 sets it, 0 restores the default,
 * < 0 only asks. Returns the cap in force. Process-wide. */
TACKY_MEDIA_API int64_t tacky_media_test_recv_cap(int64_t cap);

/* The shared camera: open now, times it was opened, how many pcs and
 * previews hold it, frames published into its preview stream. Process-wide. */
typedef struct {
    int      open;
    int      opens;
    int      users;
    uint64_t preview_frames;
} tacky_media_test_camera_state;
TACKY_MEDIA_API void tacky_media_test_camera(tacky_media_test_camera_state *out);

/* The shared screen (device "screen"): its capture running now (the portal
 * session and PipeWire stream, or the synthetic one), how many pcs hold it.
 * Process-wide. */
TACKY_MEDIA_API void tacky_media_test_screen(int *open, int *users);

/* Frames published into the pc's preview stream (while it holds the camera)
 * and its incoming stream. TACKY_MEDIA_E_CLOSED for a closed pc. */
TACKY_MEDIA_API int tacky_media_test_streams(tacky_media_pc *pc, uint64_t *preview, uint64_t *incoming);

#ifdef __cplusplus
}
#endif

#endif
