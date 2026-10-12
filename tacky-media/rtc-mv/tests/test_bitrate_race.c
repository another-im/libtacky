/* Regression test for a race between camera-thread encode and a
 * REMB-driven bitrate change hitting the same vpx_codec_ctx_t.
 * Meaningful only under ThreadSanitizer + a TSan-built libvpx (a plain
 * run can't observe the bug either way - the corruption was silent). */

#include "rtcmv.h"
#include "rtcmv_internal.h"

#include <assert.h>
#include <stdatomic.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <rtc/rtc.h>

static int pc_off, pc_ans;
static int tr_off = -1;
/* Set on libdatachannel\'s threads, polled by main: atomic. */
static _Atomic int tr_ans = -1;
static _Atomic int off_connected, ans_connected;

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
static void ans_track(int pc, int tr, void *p) { (void)pc; (void)p; tr_ans = tr; }

static RtcmvSender *g_snd;
static atomic_int   g_run;

/* Drives the same call on_remb makes, directly instead of via RTCP. */
static void *bitrate_hammer(void *arg)
{
    (void)arg;
    static const int bitrates[] = { 100000, 250000, 400000, 600000, 800000 };
    int i = 0;
    while (atomic_load(&g_run)) {
        rtcmv_sender_set_bitrate(g_snd, bitrates[i % 5]);
        i++;
    }
    return NULL;
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);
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
    ti.ssrc        = 24242424;
    ti.mid         = "video";
    ti.name        = "rtcmv-bitrate-race";
    tr_off = rtcAddTrackEx(pc_off, &ti);
    assert(tr_off >= 0);

    rtcSetLocalDescription(pc_off, NULL);

    for (int i = 0; i < 500 && !(off_connected && ans_connected && tr_ans >= 0); i++)
        usleep(10000);
    assert(off_connected && ans_connected);
    assert(tr_ans >= 0);

    RtcmvSenderConfig sc;
    memset(&sc, 0, sizeof(sc));
    sc.device_id = "test";
    sc.width = 320; sc.height = 240; sc.fps = 30;
    sc.start_bitrate = 400000;
    g_snd = rtcmv_sender_new(&sc);
    assert(g_snd);

    RtcmvReceiverConfig rc;
    memset(&rc, 0, sizeof(rc));
    RtcmvReceiver *rcv = rtcmv_receiver_new(&rc);
    assert(rcv);

    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);
    assert(rtcmv_sender_attach(g_snd, tr_off) == 0);
    assert(rtcmv_sender_start(g_snd) == 0);
    assert(rtcmv_receiver_start(rcv) == 0);

    /* Give the track a moment to actually open (DTLS-SRTP) so on_cam_frame
     * starts encoding for real, then race a bitrate-set thread against it. */
    usleep(200000);

    atomic_store(&g_run, 1);
    pthread_t th;
    assert(pthread_create(&th, NULL, bitrate_hammer, NULL) == 0);

    usleep(2000000);   /* ~2s of encode-vs-bitrate-set contention */

    atomic_store(&g_run, 0);
    pthread_join(th, NULL);

    rtcmv_receiver_detach(rcv);
    usleep(30000);
    rtcmv_receiver_destroy(rcv);
    rtcmv_sender_destroy(g_snd);

    rtcDeletePeerConnection(pc_off);
    rtcDeletePeerConnection(pc_ans);
    rtcCleanup();
    printf("test_bitrate_race: OK (no crash; meaningful only under TSan "
           "+ an instrumented libvpx)\n");
    return 0;
}
