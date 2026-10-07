/* test_hooks.h -- what libanother_rtc_webrtc.so exports beside another_rtc.h,
 * for tests only: the hooks libtacky's Tcl tests drove the wrapper's Op with
 * (test-drive, test-recv-cap, test-camera, test-streams; test-stats is
 * another_rtc_pc_stats's RTP counters now). Not part of the ABI: no host
 * calls them, and they may change with the library. */

#ifndef ANOTHER_RTC_WEBRTC_TEST_HOOKS_H
#define ANOTHER_RTC_WEBRTC_TEST_HOOKS_H

#include "another_rtc.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Queue `ev` on `pc` as if libwebrtc had produced it, to be delivered as any
 * event is (another_rtc_poll or the event thread): plays the peer for a test
 * of the caller's side. The strings and bytes are copied; ev->pc, peer and
 * pc_user are ignored and filled in from `pc`. ANOTHER_RTC_E_INVALID for an
 * unknown type, ANOTHER_RTC_E_CLOSED for a closed pc. */
ANOTHER_RTC_API int another_rtc_test_drive(another_rtc_pc *pc, const another_rtc_event *ev);

/* The receive cap of the data channels made from now on, in bytes queued and
 * not yet delivered (default 16 MiB): past it the channel is closed with
 * `error op dataChannel fatal 1`. cap > 0 sets it, 0 restores the default,
 * < 0 only asks. Returns the cap in force. Process-wide. */
ANOTHER_RTC_API int64_t another_rtc_test_recv_cap(int64_t cap);

/* The shared camera: open now, times it was opened, how many pcs and
 * previews hold it, frames published into its preview stream. Process-wide. */
typedef struct {
    int      open;
    int      opens;
    int      users;
    uint64_t preview_frames;
} another_rtc_test_camera_state;
ANOTHER_RTC_API void another_rtc_test_camera(another_rtc_test_camera_state *out);

/* Frames published into the pc's preview stream (while it holds the camera)
 * and its incoming stream. ANOTHER_RTC_E_CLOSED for a closed pc. */
ANOTHER_RTC_API int another_rtc_test_streams(another_rtc_pc *pc, uint64_t *preview, uint64_t *incoming);

#ifdef __cplusplus
}
#endif

#endif
