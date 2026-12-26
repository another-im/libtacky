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

/* Whether the device let go last is still being closed (it closes on a thread
 * of its own, off every op). Process-wide. */
TACKY_MEDIA_API int tacky_media_test_camera_closing(void);

/* The shared screen (device "screen"): its capture running now (the portal
 * session and PipeWire stream, or the synthetic one), how many pcs hold it.
 * Process-wide. */
TACKY_MEDIA_API void tacky_media_test_screen(int *open, int *users);

/* Frames published into the pc's preview stream (while it holds the camera)
 * and its incoming stream. TACKY_MEDIA_E_CLOSED for a closed pc. */
TACKY_MEDIA_API int tacky_media_test_streams(tacky_media_pc *pc, uint64_t *preview, uint64_t *incoming);

/* Add a further video track of ours named `track`, on the shared camera,
 * beside the pc's one sender (tacky-media sends one camera per pc): what an
 * SFU's offer carries, several video lines, played for a test of the
 * receiving side. Sent once the camera is open (attach_video_sender on any
 * pc). TACKY_MEDIA_E_EXISTS for a track the pc has, TACKY_MEDIA_E_FAILURE
 * when libwebrtc refuses it. */
TACKY_MEDIA_API int tacky_media_test_add_video(tacky_media_pc *pc, const char *track,
                                               tacky_media_direction direction);

/* The pc's own tracks (the caller's and those sent on the peer's lines),
 * by kind: how many, and how many of them enabled (sending what they
 * capture). TACKY_MEDIA_E_CLOSED for a closed pc. */
TACKY_MEDIA_API int tacky_media_test_tracks(tacky_media_pc *pc, int *audio_on, int *audio,
                                            int *video_on, int *video);

/* The device module's watch (src/audio_watch.h) of one side, capture
 * nonzero for recording: the audio callbacks the module made so far,
 * whether libwebrtc wants the side running and the module says it runs,
 * the restarts the watch made and the losses it said (deviceLost).
 * TACKY_MEDIA_E_FAILURE when no module is watched (no engine, Android, the
 * dummy module). */
typedef struct {
    uint64_t beats;
    int      wanted;
    int      running;
    int      restarts;
    int      lost;
    int      polls;     /* times the watch asked the module whether the side runs */
} tacky_media_test_audio_side;
TACKY_MEDIA_API int tacky_media_test_audio(int capture, tacky_media_test_audio_side *out);

/* The factory's device module: whether one is held now (*exists), and how
 * many were made since the process started (*made). None is made before a
 * pc, and the last pc's close drops it. Process-wide. */
TACKY_MEDIA_API void tacky_media_test_adm(int *exists, uint64_t *made);

/* The frames a video sender has transformed leave late by `ms` each (0 as
 * they come, < 0 only asks), on the thread libwebrtc has for them: so some
 * are waiting there whenever a pc closes, as a loaded machine has it.
 * Returns how many of those threads' queues were let go by their own last
 * frame since the process started (src/transform_queue.cc). Process-wide. */
TACKY_MEDIA_API int tacky_media_test_transform_late(int ms);

/* The watch's stall: 0 its default (2 s), > 0 that many ms, < 0 no watch at
 * all (as before 2026-12-07: a side that stops stays silent). Process-wide. */
TACKY_MEDIA_API void tacky_media_test_audio_watch(int stall_ms);

/* TACKY_MEDIA_WEBRTC_DUMMY_AUDIO's module plays a device that goes, for one
 * side (capture nonzero for recording): dead nonzero, its callbacks stop
 * while the module still says it runs (Windows' render thread ended by
 * AUDCLNT_E_DEVICE_INVALIDATED after a resume); the side's next
 * `refuse_inits` inits fail (the endpoint not back yet), and the first init
 * that succeeds brings the callbacks back. Process-wide; nothing on the
 * platform modules. */
TACKY_MEDIA_API void tacky_media_test_audio_fault(int capture, int dead, int refuse_inits);

#ifdef __cplusplus
}
#endif

#endif
