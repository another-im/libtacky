/* The receiver's keyframe gate and its decode queue, over two
 * libdatachannel peer connections wired to each other in-process
 * (test_rtcp_feedback's rig), with hand-built one-packet frames:
 *
 *   - an interframe before any keyframe is dropped at the gate;
 *   - with the decode thread held (the RTCMV_TESTING hook
 *     rtcmv_test_before_decode) the queue of eight fills; an interframe
 *     arriving at a full queue flushes it, closes the gate and asks for a
 *     keyframe; a keyframe arriving at a full queue flushes it and is
 *     queued itself, the gate open behind it;
 *   - released, the decode thread drains what is queued (garbage that
 *     fails to decode, which asks for a keyframe again) and the receiver
 *     tears down cleanly;
 *   - no memory for a keyframe's room in the queue (RTCMV_FAULT_QUEUE_ALLOC):
 *     dropped, the gate shut and a keyframe asked for, not left open for
 *     the interframes after it;
 *   - a decode thread that does not start: the attach undone, the track
 *     no receiver's, and a second attach works.
 *
 * The rtcmv log is the observation point, as in test_rtcp_feedback. */

#include "rtcmv.h"
#include "rtcmv_internal.h"

#include <assert.h>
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

/* ---- the log --------------------------------------------------------- */

static const char *const kWatch[] = {
    "gate dropped interframe",
    "reassembled frame ts=",
    "decode queue full",
    "requesting keyframe",
    "decode FAILED",
    "no memory for a",
};
enum { W_GATE, W_FRAME, W_FULL, W_KFREQ, W_DECFAIL, W_NOMEM, W_N };
static atomic_int g_seen[W_N];

static void on_log(rtcmvLogLevel level, const char *msg)
{
    (void)level;
    for (int i = 0; i < W_N; i++)
        if (strstr(msg, kWatch[i])) atomic_fetch_add(&g_seen[i], 1);
    /* A request inside 250 ms of the last is throttled: still asked. */
    if (strstr(msg, "keyframe request throttled")) atomic_fetch_add(&g_seen[W_KFREQ], 1);
}

static void wait_count(int w, int n, const char *what)
{
    for (int i = 0; i < 500 && atomic_load(&g_seen[w]) < n; i++) usleep(10000);
    if (atomic_load(&g_seen[w]) < n) {
        fprintf(stderr, "timed out: %s (%d of %d)\n", what, atomic_load(&g_seen[w]), n);
        abort();
    }
}

/* ---- the decode thread, held ---------------------------------------- */

static atomic_int g_hold, g_entered;

static void before_decode(void)
{
    atomic_fetch_add(&g_entered, 1);
    while (atomic_load(&g_hold)) usleep(1000);
}

/* ---- packets --------------------------------------------------------- */

static const uint32_t g_ssrc = 0x0BADF00Du;
static uint16_t g_seq = 100;
static uint32_t g_ts = 9000;

/* One whole frame in one packet: S set, marker set; a keyframe's first
 * payload byte has bit 0 clear. The payload is not real VP8. */
static void send_frame_n(int keyframe, int n)
{
    uint8_t b[12 + 1 + 400];
    assert(n >= 10 && n <= 400);
    const uint16_t seq = g_seq++;
    const uint32_t ts = (g_ts += 3000);
    b[0] = 0x80;
    b[1] = (uint8_t)(0x80 | 96);
    b[2] = (uint8_t)(seq >> 8); b[3] = (uint8_t)seq;
    b[4] = (uint8_t)(ts >> 24); b[5] = (uint8_t)(ts >> 16);
    b[6] = (uint8_t)(ts >> 8);  b[7] = (uint8_t)ts;
    b[8] = (uint8_t)(g_ssrc >> 24); b[9] = (uint8_t)(g_ssrc >> 16);
    b[10] = (uint8_t)(g_ssrc >> 8); b[11] = (uint8_t)g_ssrc;
    b[12] = 0x10;
    b[13] = keyframe ? 0x00 : 0x01;
    for (int i = 1; i < n; i++) b[13 + i] = (uint8_t)(0x40 + i);
    assert(rtcSendMessage(tr_off, (const char *)b, 13 + n) >= 0);
}
static void send_frame(int keyframe) { send_frame_n(keyframe, 10); }

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, on_log);
    rtcInitLogger(RTC_LOG_WARNING, NULL);
    unsetenv("RTCMV_DUMP_IVF");
    rtcmv_test_before_decode = before_decode;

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
    ti.ssrc        = 42424242;
    ti.mid         = "video";
    ti.name        = "rtcmv-queue";
    tr_off = rtcAddTrackEx(pc_off, &ti);
    assert(tr_off >= 0);

    rtcSetLocalDescription(pc_off, NULL);
    for (int i = 0; i < 1500 && !(off_connected && ans_connected && tr_ans >= 0); i++)
        usleep(10000);
    assert(off_connected && ans_connected && tr_ans >= 0);
    for (int i = 0; i < 500 && !rtcIsOpen(tr_off); i++) usleep(10000);
    assert(rtcIsOpen(tr_off));

    RtcmvReceiverConfig rc;
    memset(&rc, 0, sizeof(rc));
    RtcmvReceiver *rcv = rtcmv_receiver_new(&rc);
    assert(rcv);
    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);

    /* No keyframe yet: an interframe goes no further than the gate. */
    send_frame(0);
    wait_count(W_GATE, 1, "the gate dropping an interframe");
    assert(atomic_load(&g_seen[W_FRAME]) == 0);

    /* The decode thread takes the first keyframe and is held there. */
    atomic_store(&g_hold, 1);
    send_frame(1);
    for (int i = 0; i < 500 && !atomic_load(&g_entered); i++) usleep(10000);
    assert(atomic_load(&g_entered) == 1);

    /* Eight more fill the queue. */
    for (int i = 0; i < 8; i++) send_frame(1);
    wait_count(W_FRAME, 9, "nine keyframes reassembled");
    assert(atomic_load(&g_seen[W_FULL]) == 0);

    /* An interframe at a full queue: flushed, gate shut, keyframe asked. */
    const int kfreq = atomic_load(&g_seen[W_KFREQ]);
    send_frame(0);
    wait_count(W_FULL, 1, "the queue overflowing on an interframe");
    wait_count(W_KFREQ, kfreq + 1, "a keyframe request");
    /* Shut: the next interframe stops at the gate. */
    send_frame(0);
    wait_count(W_GATE, 2, "the gate shut after the flush");

    /* Eight keyframes fill it again; a ninth at the full queue flushes
     * it and is queued itself, the gate open behind it. */
    for (int i = 0; i < 9; i++) send_frame(1);
    wait_count(W_FULL, 2, "the queue overflowing on a keyframe");
    send_frame(0);
    wait_count(W_FRAME, 20, "an interframe admitted behind the keyframe");
    assert(atomic_load(&g_seen[W_GATE]) == 2);
    assert(atomic_load(&g_entered) == 1);

    /* Released: the held frame and the two queued are decoded (and fail:
     * the payload is not VP8). */
    atomic_store(&g_hold, 0);
    wait_count(W_DECFAIL, 1, "the garbage failing to decode");
    for (int i = 0; i < 300 && atomic_load(&g_entered) < 3; i++) usleep(10000);
    assert(atomic_load(&g_entered) == 3);

    /* No room for a keyframe bigger than any before it: dropped, and the
     * gate stays shut rather than open for the interframes after it; the
     * next keyframe opens it. The decode thread held meanwhile, so no
     * failed decode of this garbage shuts the gate instead. */
    const int gate = atomic_load(&g_seen[W_GATE]), frames = atomic_load(&g_seen[W_FRAME]);
    const int entered = atomic_load(&g_entered);
    atomic_store(&g_hold, 1);
    send_frame(1);                            /* opens the gate */
    for (int i = 0; i < 500 && atomic_load(&g_entered) == entered; i++) usleep(10000);
    assert(atomic_load(&g_entered) == entered + 1);
    atomic_store(&rtcmv_test_receiver_faults, RTCMV_FAULT_QUEUE_ALLOC);
    send_frame_n(1, 300);
    wait_count(W_NOMEM, 1, "the queue out of memory");
    atomic_store(&rtcmv_test_receiver_faults, 0);
    send_frame(0);
    wait_count(W_GATE, gate + 1, "the gate shut behind the dropped keyframe");
    send_frame_n(1, 300);
    send_frame(0);
    wait_count(W_FRAME, frames + 4, "a keyframe and an interframe through again");
    assert(atomic_load(&g_seen[W_GATE]) == gate + 1);
    atomic_store(&g_hold, 0);

    assert(rtcmv_receiver_detach(rcv) == 0);
    rtcmv_receiver_destroy(rcv);

    /* A decode thread that will not start: the attach undone. */
    RtcmvReceiver *again = rtcmv_receiver_new(&rc);
    assert(again);
    atomic_store(&rtcmv_test_receiver_faults, RTCMV_FAULT_DECODE_THREAD);
    assert(rtcmv_receiver_attach(again, tr_ans) == -1);
    atomic_store(&rtcmv_test_receiver_faults, 0);
    assert(rtcmv_reg_receiver(tr_ans) == NULL);
    assert(rtcmv_receiver_attach(again, tr_ans) == 0);
    assert(rtcmv_reg_receiver(tr_ans) == again);
    rtcmv_receiver_destroy(again);
    rtcDeletePeerConnection(pc_off);
    rtcDeletePeerConnection(pc_ans);
    rtcCleanup();
    rtcmv_test_before_decode = NULL;
    puts("test_receiver_queue: ok");
    return 0;
}
