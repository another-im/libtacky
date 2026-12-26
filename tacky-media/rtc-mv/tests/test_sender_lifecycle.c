/* A video call's sender and receiver across the changes a call goes
 * through, over two libdatachannel peer connections wired to each other
 * in-process (test_rtcp_feedback's rig):
 *
 *   - switching to a camera of another native size mid-call keeps the
 *     far end's picture moving, at the new size;
 *   - a sender that lets its camera go holds none and has no preview
 *     stream, until it is opened again, another camera then;
 *   - a sender detached and attached again hears PLI and REMB again;
 *   - a receiver detached and attached again decodes again, on one
 *     decode thread;
 *   - a PLI inside the sender when the sender is destroyed holds the
 *     destroy until it is out: the sender is not freed under it.
 *
 * The rtcmv log is the observation point, as in test_rtcp_feedback: it is
 * also where the last case parks a PLI, since the log line is written from
 * inside the callback. */

#include "rtcmv.h"
#include "rtcmv_internal.h"

#include <assert.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <rtc/rtc.h>

static int pc_off, pc_ans;
static int tr_off = -1, tr_ans = -1;
static atomic_int off_connected, ans_connected;

static void off_desc(int pc, const char *sdp, const char *type, void *p)
{ (void)pc; (void)p; rtcSetRemoteDescription(pc_ans, sdp, type); }
static void ans_desc(int pc, const char *sdp, const char *type, void *p)
{ (void)pc; (void)p; rtcSetRemoteDescription(pc_off, sdp, type); }
static void off_cand(int pc, const char *c, const char *mid, void *p)
{ (void)pc; (void)p; rtcAddRemoteCandidate(pc_ans, c, mid); }
static void ans_cand(int pc, const char *c, const char *mid, void *p)
{ (void)pc; (void)p; rtcAddRemoteCandidate(pc_off, c, mid); }
static void off_state(int pc, rtcState s, void *p)
{ (void)pc; (void)p; if (s == RTC_CONNECTED) off_connected = 1; }
static void ans_state(int pc, rtcState s, void *p)
{ (void)pc; (void)p; if (s == RTC_CONNECTED) ans_connected = 1; }
static void ans_track(int pc, int tr, void *p)
{ (void)pc; (void)p; tr_ans = tr; }

/* ---- the log ------------------------------------------------------- */

static atomic_int g_remb;          /* "applying REMB" lines seen          */
static atomic_int g_remb_any;      /* REMBs heard, before they are applied */
static atomic_int g_capped;        /* "applying REMB bitrate=4000000"     */
static atomic_int g_park;          /* park the next PLI inside the sender */
static atomic_int g_parked;        /* a PLI is parked                     */
static atomic_int g_released;      /* ... and has left the sender         */

static void on_log(rtcmvLogLevel level, const char *msg)
{
    (void)level;
    if (strstr(msg, "applying REMB bitrate=250000")) atomic_fetch_add(&g_remb, 1);
    if (strstr(msg, "REMB received bitrate=")) atomic_fetch_add(&g_remb_any, 1);
    if (strstr(msg, "applying REMB bitrate=4000000")) atomic_fetch_add(&g_capped, 1);
    if (strstr(msg, "PLI received") && atomic_exchange(&g_park, 0)) {
        atomic_store(&g_parked, 1);
        usleep(300000);
        atomic_store(&g_released, 1);
    }
}

/* ---- the receiver's frame stream ------------------------------------- */

static int g_fd = -1;
static RtcmvFrameReader *g_rd;
static int g_frames, g_last_w;

static void pump(int ms)
{
    static uint8_t chunk[1 << 16];
    for (int i = 0; i < ms / 10; i++) {
        ssize_t n;
        while ((n = read(g_fd, chunk, sizeof(chunk))) > 0)
            assert(rtcmv_frame_reader_feed(g_rd, chunk, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        while (rtcmv_frame_reader_take(g_rd, &m)) { g_frames++; g_last_w = m.width; }
        usleep(10000);
    }
}

/* Frames decoded within ms (at width w when w > 0), pumping as we go. */
static int frames_within(int want, int w, int ms)
{
    int got = 0;
    for (int i = 0; i < ms / 50 && got < want; i++) {
        const int before = g_frames;
        pump(50);
        if (g_frames > before && (w <= 0 || g_last_w == w)) got += g_frames - before;
    }
    return got;
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, on_log);
    setenv("RTCMV_CAMERA", "test", 1);
    rtcInitLogger(RTC_LOG_WARNING, NULL);

    rtcConfiguration cfg;
    memset(&cfg, 0, sizeof(cfg));
    pc_off = rtcCreatePeerConnection(&cfg);
    pc_ans = rtcCreatePeerConnection(&cfg);
    assert(pc_off >= 0 && pc_ans >= 0);
    rtcSetLocalDescriptionCallback(pc_off, off_desc);
    rtcSetLocalDescriptionCallback(pc_ans, ans_desc);
    rtcSetLocalCandidateCallback(pc_off, off_cand);
    rtcSetLocalCandidateCallback(pc_ans, ans_cand);
    rtcSetStateChangeCallback(pc_off, off_state);
    rtcSetStateChangeCallback(pc_ans, ans_state);
    rtcSetTrackCallback(pc_ans, ans_track);

    rtcTrackInit ti;
    memset(&ti, 0, sizeof(ti));
    ti.direction   = RTC_DIRECTION_SENDRECV;
    ti.codec       = RTC_CODEC_VP8;
    ti.payloadType = 96;
    ti.ssrc        = 31313131;
    ti.mid         = "video";
    ti.name        = "rtcmv-lifecycle";
    tr_off = rtcAddTrackEx(pc_off, &ti);
    assert(tr_off >= 0);

    rtcSetLocalDescription(pc_off, NULL);
    for (int i = 0; i < 1500 && !(off_connected && ans_connected && tr_ans >= 0); i++)
        usleep(10000);
    assert(off_connected && ans_connected && tr_ans >= 0);

    RtcmvSenderConfig sc;
    memset(&sc, 0, sizeof(sc));
    sc.device_id = "test:160x120";
    sc.width = 160; sc.height = 120; sc.fps = 30;
    sc.start_bitrate = 300000;
    sc.want_preview = 1;
    sc.no_camera = 1;              /* video off from the start */
    RtcmvSender *snd = rtcmv_sender_new(&sc);
    assert(snd);

    RtcmvReceiverConfig rc;
    memset(&rc, 0, sizeof(rc));
    RtcmvReceiver *rcv = rtcmv_receiver_new(&rc);
    assert(rcv);
    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);
    assert(rtcmv_sender_attach(snd, tr_off) == 0);

    g_fd = (int)rtcmv_stream_connect(rtcmv_receiver_stream(rcv));
    assert(g_fd >= 0);
    fcntl(g_fd, F_SETFL, fcntl(g_fd, F_GETFL) | O_NONBLOCK);
    g_rd = rtcmv_frame_reader_new();

    assert(rtcmv_sender_start(snd) == -1);   /* no camera, but armed */
    assert(rtcmv_receiver_start(rcv) == 0);
    assert(!rtcmv_sender_preview_stream(snd));
    assert(frames_within(1, 0, 500) == 0);
    printf("no camera asked for, none sent\n");
    assert(rtcmv_sender_reopen(snd, NULL) == 0);
    assert(rtcmv_sender_preview_stream(snd));
    assert(frames_within(5, 160, 8000) >= 5);
    printf("stream up at 160x120\n");

    /* A camera of another native size: the picture keeps moving, at it. */
    assert(rtcmv_sender_reopen(snd, "test:320x240") == 0);
    assert(frames_within(5, 320, 8000) >= 5);
    printf("camera switched to 320x240, the far end follows\n");

    /* Let go, the preview's readers at the end; opened again, another. */
    const intptr_t view = rtcmv_stream_connect(rtcmv_sender_preview_stream(snd));
    assert(view >= 0);
    assert(rtcmv_sender_release_camera(snd) == 0);
    assert(rtcmv_sender_release_camera(snd) == 0);
    assert(!rtcmv_sender_preview_stream(snd));
    fcntl((int)view, F_SETFL, fcntl((int)view, F_GETFL) | O_NONBLOCK);
    char rest[4096];
    ssize_t n;
    int tries = 0;
    while ((n = read((int)view, rest, sizeof(rest))) != 0 && tries < 200)
        if (n < 0) { tries++; usleep(10000); }
    assert(n == 0);
    close((int)view);
    pump(300);
    assert(frames_within(1, 0, 500) == 0);
    assert(rtcmv_sender_reopen(snd, "test:160x120") == 0);
    assert(rtcmv_sender_preview_stream(snd));
    assert(frames_within(5, 160, 8000) >= 5);
    printf("camera let go and another opened, the far end follows\n");

    /* The sender detached and attached again hears feedback again. */
    assert(rtcmv_sender_detach(snd) == 0);
    assert(rtcmv_sender_attach(snd, tr_off) == 0);
    assert(rtcmv_sender_start(snd) == 0);
    atomic_store(&g_remb, 0);
    atomic_store(&g_remb_any, 0);
    assert(rtcRequestBitrate(tr_ans, 250000) == 0);
    for (int i = 0; i < 300 && !atomic_load(&g_remb); i++) usleep(10000);
    assert(atomic_load(&g_remb));
    /* Heard once: its handlers were chained on the first attach only. */
    usleep(300000);
    assert(atomic_load(&g_remb_any) == 1);
    printf("sender re-attached, REMB applied, heard once\n");

    /* A REMB past the ceiling is applied at it. */
    assert(rtcRequestBitrate(tr_ans, 3000000000u) == 0);
    for (int i = 0; i < 300 && !atomic_load(&g_capped); i++) usleep(10000);
    assert(atomic_load(&g_capped) == 1);
    printf("REMB of 3 Gbps applied at the 4 Mbps ceiling\n");

    /* The receiver detached and attached again decodes again. */
    assert(rtcmv_receiver_detach(rcv) == 0);
    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);
    assert(rtcRequestKeyframe(tr_ans) == 0);
    assert(frames_within(5, 0, 8000) >= 5);
    printf("receiver re-attached, frames decoded\n");

    /* A PLI parked inside the sender while it is destroyed: the destroy
     * waits for it rather than freeing the sender under it. */
    atomic_store(&g_park, 1);
    assert(rtcRequestKeyframe(tr_ans) == 0);
    for (int i = 0; i < 300 && !atomic_load(&g_parked); i++) usleep(10000);
    assert(atomic_load(&g_parked));
    rtcmv_sender_destroy(snd);
    assert(atomic_load(&g_released));
    printf("sender destroyed after the PLI inside it had left\n");

    close(g_fd);
    rtcmv_frame_reader_free(g_rd);
    rtcmv_receiver_destroy(rcv);
    rtcDeletePeerConnection(pc_off);
    rtcDeletePeerConnection(pc_ans);
    rtcCleanup();
    printf("test_sender_lifecycle: OK\n");
    return 0;
}
