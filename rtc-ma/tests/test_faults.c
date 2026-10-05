/*
 * The failures a working machine does not produce, on rtcma_testnull's
 * seams (src/rtcma_internal.h, RTCMA_FAULT_*), each checked for what the
 * caller sees and for the state it leaves behind:
 *
 *   1. miniaudio cannot make a context: enumeration fails, and so does a
 *      pinned open, which needs the active backend to read its id.
 *   2. miniaudio cannot list the devices, or an id cannot be serialised:
 *      enumeration fails and hands back an empty list.
 *   3. A device that will not start: start fails and leaves the handle
 *      stopped and startable; a reopen of a started handle installs the
 *      new device stopped and says so, and a later start runs it.
 *   4. miniaudio's own log lines reach the adapter's logger at their
 *      level, trailing newlines trimmed.
 *   5. The track adapter: opus cannot make a decoder or an encoder,
 *      speexdsp cannot make its buffer, libdatachannel refuses the
 *      message callback, opus cannot encode a frame. Each attach fails
 *      leaving the track unbound and attachable; the failed push sends
 *      nothing and the next one does.
 *
 * Runs on the null backend only; elsewhere it skips (77).
 */

#define _GNU_SOURCE
#include "rtcma_internal.h"
#include "rtcma_device_id.h"

#include <rtc/rtc.h>

#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SKIP 77

/* What the adapter logged since the last arm(); lines come from the
 * audio and libdatachannel threads too. */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static char            g_lines[1024][256];
static rtcmaLogLevel   g_levels[1024];
static int             g_n;

static void log_cb(rtcmaLogLevel level, const char *msg)
{
    pthread_mutex_lock(&g_lock);
    if (g_n < 1024) {
        g_levels[g_n] = level;
        snprintf(g_lines[g_n], sizeof(g_lines[g_n]), "%s", msg);
        g_n++;
    }
    pthread_mutex_unlock(&g_lock);
}

/* The level of the first line containing `s`, or -1. */
static int heard(const char *s)
{
    int level = -1;
    pthread_mutex_lock(&g_lock);
    for (int i = 0; i < g_n && level < 0; ++i)
        if (strstr(g_lines[i], s)) level = (int)g_levels[i];
    pthread_mutex_unlock(&g_lock);
    return level;
}

static void arm(unsigned faults)
{
    atomic_store(&rtcma_test_faults, faults);
    pthread_mutex_lock(&g_lock);
    g_n = 0;
    pthread_mutex_unlock(&g_lock);
}

/* -- 1, 2 -------------------------------------------------------------- */

/* First thing in the process: the active backend is resolved once and
 * then remembered, so only a cold open asks miniaudio for a context. A
 * refused resolution is not remembered. */
static void cold_pinned_open(void)
{
    arm(RTCMA_FAULT_CONTEXT_INIT);
    RtcmaPlayerConfig pinned = { .device_id = "null:0" };
    assert(rtcma_player_new(&pinned) == NULL);
    assert(heard("player ma_device_init failed") == RTCMA_LOG_ERROR);
    RtcmaCapturerConfig cpinned = { .device_id = "null:0" };
    assert(rtcma_capturer_new(&cpinned) == NULL);
    assert(heard("capturer ma_device_init failed") == RTCMA_LOG_ERROR);
    arm(0);
}

static void enumeration(void)
{
    arm(RTCMA_FAULT_CONTEXT_INIT);
    RtcmaDeviceList list;
    memset(&list, 0xAB, sizeof(list));
    assert(rtcma_enumerate_devices(&list) == -1);
    assert(heard("enumerate ma_context_init failed") == RTCMA_LOG_ERROR);
    assert(list.playback == NULL && list.playback_count == 0);

    arm(RTCMA_FAULT_GET_DEVICES);
    assert(rtcma_enumerate_devices(&list) == -1);
    assert(heard("ma_context_get_devices failed") == RTCMA_LOG_ERROR);
    assert(list.playback == NULL && list.capture == NULL);

    arm(RTCMA_FAULT_DEVICE_ID);
    assert(rtcma_enumerate_devices(&list) == -1);
    assert(list.playback == NULL && list.playback_count == 0);
    assert(list.capture == NULL && list.capture_count == 0);

    /* Nothing is left armed: the same calls work. */
    arm(0);
    assert(rtcma_enumerate_devices(&list) == 0);
    assert(list.playback_count >= 1 && list.capture_count >= 1);
    rtcma_device_list_free(&list);
}

/* -- 3 ----------------------------------------------------------------- */

static void device_start(void)
{
    RtcmaPlayerConfig pcfg = { .channels = 2 };
    RtcmaCapturerConfig ccfg = { .channels = 1 };
    RtcmaPlayer   *p = rtcma_player_new(&pcfg);
    RtcmaCapturer *c = rtcma_capturer_new(&ccfg);
    assert(p && c);

    arm(RTCMA_FAULT_DEVICE_START);
    assert(rtcma_player_start(p) == -1);
    assert(heard("player ma_device_start failed") == RTCMA_LOG_ERROR);
    assert(rtcma_capturer_start(c) == -1);
    assert(heard("capturer ma_device_start failed") == RTCMA_LOG_ERROR);

    /* A never-started handle reopens without starting, so the fault does
     * not touch it. */
    assert(rtcma_player_reopen(p, NULL) == 0);
    assert(rtcma_capturer_reopen(c, NULL) == 0);

    arm(0);
    assert(rtcma_player_start(p) == 0);
    assert(rtcma_capturer_start(c) == 0);

    /* A started handle whose new device will not start: the swap is
     * done, the handle stopped. */
    arm(RTCMA_FAULT_DEVICE_START);
    assert(rtcma_player_reopen(p, "null:0") == -1);
    assert(heard("player reopen ma_device_start failed") == RTCMA_LOG_WARNING);
    assert(heard("player reopened pinned") == RTCMA_LOG_INFO);
    assert(rtcma_capturer_reopen(c, "") == -1);
    assert(heard("capturer reopen ma_device_start failed") == RTCMA_LOG_WARNING);
    assert(heard("capturer reopened default") == RTCMA_LOG_INFO);

    /* Stopped, so a start starts it again, and a second is a no-op. */
    arm(0);
    assert(rtcma_player_start(p) == 0);
    assert(rtcma_capturer_start(c) == 0);
    assert(heard("ma_device_start failed") == -1);
    assert(rtcma_player_set_volume(p, 0.5f) == 0);
    assert(rtcma_capturer_set_volume(c, 0.5f) == 0);

    rtcma_player_destroy(p);
    rtcma_capturer_destroy(c);
}

/* -- 4 ----------------------------------------------------------------- */

static void miniaudio_log(void)
{
    ma_log *log = rtcma_ma_context_config()->pLog;
    assert(log);
    arm(0);
    assert(ma_log_post(log, MA_LOG_LEVEL_ERROR, "an error\n") == MA_SUCCESS);
    assert(ma_log_post(log, MA_LOG_LEVEL_WARNING, "a warning\r\n") == MA_SUCCESS);
    assert(ma_log_post(log, MA_LOG_LEVEL_INFO, "some info") == MA_SUCCESS);
    assert(g_n == 3);
    assert(g_levels[0] == RTCMA_LOG_ERROR);
    assert(strcmp(g_lines[0], "rtcma: miniaudio: an error") == 0);
    assert(g_levels[1] == RTCMA_LOG_WARNING);
    assert(strcmp(g_lines[1], "rtcma: miniaudio: a warning") == 0);
    assert(g_levels[2] == RTCMA_LOG_INFO);
    assert(strcmp(g_lines[2], "rtcma: miniaudio: some info") == 0);
}

/* -- 5 ----------------------------------------------------------------- */

static void track(void)
{
    rtcConfiguration cfg = {0};
    int pc = rtcCreatePeerConnection(&cfg);
    assert(pc >= 0);
    rtcTrackInit tinit = {
        .direction   = RTC_DIRECTION_SENDRECV,
        .codec       = RTC_CODEC_OPUS,
        .payloadType = 111,
        .mid         = "audio0",
    };
    int tr = rtcAddTrackEx(pc, &tinit);
    assert(tr >= 0);

    static const struct { unsigned fault; const char *line; } recv_faults[] = {
        { RTCMA_FAULT_OPUS_CREATE,  "opus_decoder_create failed" },
        { RTCMA_FAULT_JITTER_INIT,  "jitter_buffer_init failed" },
        { RTCMA_FAULT_SET_CALLBACK, "rtcSetMessageCallback failed" },
    };
    for (size_t i = 0; i < sizeof(recv_faults) / sizeof(recv_faults[0]); ++i) {
        RtcmaRecvTrack r = { .rtc_track_id = -1 };
        arm(recv_faults[i].fault);
        assert(rtcma_recv_track_attach(&r, tr, 0, 0) == -1);
        assert(heard(recv_faults[i].line) == RTCMA_LOG_ERROR);
        assert(r.rtc_track_id == -1 && r.dec == NULL);
        assert(r.payload_type == 0 && r.channels == 0);
        arm(0);
        assert(rtcma_recv_track_attach(&r, tr, 0, 0) == 0);
        rtcma_recv_track_detach(&r);
    }

    /* The Player's attach passes the failure on and stays unbound. */
    RtcmaPlayerConfig pcfg = { .channels = 1 };
    RtcmaPlayer *p = rtcma_player_new(&pcfg);
    assert(p);
    arm(RTCMA_FAULT_SET_CALLBACK);
    assert(rtcma_player_attach(p, tr) == -1);
    arm(0);
    assert(rtcma_player_attach(p, tr) == 0);
    assert(rtcma_player_detach(p) == 0);
    rtcma_player_destroy(p);

    RtcmaSendTrack s = { .rtc_track_id = -1 };
    arm(RTCMA_FAULT_OPUS_CREATE);
    assert(rtcma_send_track_attach(&s, tr, 0, 0) == -1);
    assert(heard("opus_encoder_create failed") == RTCMA_LOG_ERROR);
    assert(s.rtc_track_id == -1 && s.enc == NULL);
    RtcmaCapturerConfig ccfg = { .channels = 1 };
    RtcmaCapturer *c = rtcma_capturer_new(&ccfg);
    assert(c);
    assert(rtcma_capturer_attach(c, tr) == -1);
    arm(0);
    assert(rtcma_capturer_attach(c, tr) == 0);
    assert(rtcma_capturer_detach(c) == 0);
    rtcma_capturer_destroy(c);

    assert(rtcma_send_track_attach(&s, tr, 0, 0) == 0);
    int16_t pcm[RTCMA_FRAME_SAMPLES] = {0};
    uint16_t seq = s.next_seq;
    arm(RTCMA_FAULT_OPUS_ENCODE);
    assert(rtcma_send_track_push_pcm(&s, pcm, RTCMA_FRAME_SAMPLES) == -1);
    assert(heard("opus_encode failed") == RTCMA_LOG_ERROR);
    assert(s.next_seq == seq);
    assert(atomic_load(&s.diag_send_ok) == 0 && atomic_load(&s.diag_send_fail) == 0);
    arm(0);
    /* Unconnected, so the send itself fails, but it gets that far. */
    (void)rtcma_send_track_push_pcm(&s, pcm, RTCMA_FRAME_SAMPLES);
    assert(atomic_load(&s.diag_send_ok) + atomic_load(&s.diag_send_fail) == 1);
    rtcma_send_track_detach(&s);

    rtcDeleteTrack(tr);
    rtcDeletePeerConnection(pc);
}

int main(void)
{
    rtcmaInitLogger(RTCMA_LOG_VERBOSE, log_cb);

    /* Fails on any backend, so it runs before the probe below. */
    cold_pinned_open();

    /* The null backend accepts "null:0" and nothing real does. */
    RtcmaPlayerConfig probe_cfg = { .device_id = "null:0" };
    RtcmaPlayer *probe = rtcma_player_new(&probe_cfg);
    if (!probe) {
        fprintf(stderr, "skip: a real audio backend is active\n");
        return SKIP;
    }
    rtcma_player_destroy(probe);

    enumeration();
    device_start();
    miniaudio_log();
    track();

    rtcmaInitLogger(RTCMA_LOG_NONE, NULL);
    rtcCleanup();
    printf("test_faults: ok\n");
    return 0;
}
