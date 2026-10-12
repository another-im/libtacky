/* Two libdatachannel peer connections wired to each other in-process,
 * one VP8 sendrecv video track. RtcmvSender (synthetic camera) on the
 * offerer, RtcmvReceiver on the answerer; assert decoded frames come out
 * of the receiver's frame stream.
 *
 * This is the end-to-end proof that raw RFC 3550/7741 packets shipped
 * with rtcSendMessage on a handler-less track traverse DTLS-SRTP and
 * reassemble/decode on the far side - the rtc-ma model, for video. */

#include "rtcmv.h"
#include "rtcmv_internal.h"

#include <assert.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>

#include <rtc/rtc.h>

static int   pc_off, pc_ans;
static int   tr_off = -1;
/* Set on libdatachannel\'s threads, polled by main: atomic. */
static _Atomic int tr_ans = -1;
static _Atomic int off_connected, ans_connected;

static void off_desc(int pc, const char *sdp, const char *type, void *p)
{
    (void)pc; (void)p;
    rtcSetRemoteDescription(pc_ans, sdp, type);
}
static void ans_desc(int pc, const char *sdp, const char *type, void *p)
{
    (void)pc; (void)p;
    rtcSetRemoteDescription(pc_off, sdp, type);
}
static void off_cand(int pc, const char *c, const char *mid, void *p)
{
    (void)pc; (void)p;
    rtcAddRemoteCandidate(pc_ans, c, mid);
}
static void ans_cand(int pc, const char *c, const char *mid, void *p)
{
    (void)pc; (void)p;
    rtcAddRemoteCandidate(pc_off, c, mid);
}
static void off_state(int pc, rtcState s, void *p)
{ (void)pc; (void)p; if (s == RTC_CONNECTED) off_connected = 1; }
static void ans_state(int pc, rtcState s, void *p)
{ (void)pc; (void)p; if (s == RTC_CONNECTED) ans_connected = 1; }

static void ans_track(int pc, int tr, void *p)
{ (void)pc; (void)p; tr_ans = tr; }

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_INFO, NULL);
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
    ti.ssrc        = 42424242;
    ti.mid         = "video";
    ti.name        = "rtcmv-loopback";
    tr_off = rtcAddTrackEx(pc_off, &ti);
    assert(tr_off >= 0);

    rtcSetLocalDescription(pc_off, NULL);

    for (int i = 0; i < 500 && !(off_connected && ans_connected && tr_ans >= 0); i++)
        usleep(10000);
    assert(off_connected && ans_connected);
    assert(tr_ans >= 0);
    printf("loopback PC connected, answerer track=%d\n", tr_ans);

    RtcmvSenderConfig sc;
    memset(&sc, 0, sizeof(sc));
    sc.device_id = "test";
    sc.width = 320; sc.height = 240; sc.fps = 20;
    sc.start_bitrate = 400000;
    RtcmvSender *snd = rtcmv_sender_new(&sc);
    assert(snd);

    RtcmvReceiverConfig rc;
    memset(&rc, 0, sizeof(rc));
    RtcmvReceiver *rcv = rtcmv_receiver_new(&rc);
    assert(rcv);

    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);
    assert(rtcmv_sender_attach(snd, tr_off) == 0);

    const char *name = rtcmv_receiver_stream(rcv);
    assert(name && name[0] == '/');
    printf("receiver stream: %s\n", name);

    const int fd = (int)rtcmv_stream_connect(name);
    assert(fd >= 0);
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    RtcmvFrameReader *rd = rtcmv_frame_reader_new();

    assert(rtcmv_sender_start(snd) == 0);
    assert(rtcmv_receiver_start(rcv) == 0);

    static uint8_t chunk[1 << 16];
    RtcmvFrameMeta m;
    int frames = 0, kf = 0;
    for (int i = 0; i < 800 && frames < 15; i++) {
        ssize_t n;
        while ((n = read(fd, chunk, sizeof(chunk))) > 0)
            assert(rtcmv_frame_reader_feed(rd, chunk, (size_t)n) >= 0);
        if (rtcmv_frame_reader_take(rd, &m)) {
            frames++;
            if (m.keyframe) kf++;
            if (frames == 1)
                printf("first decoded frame %dx%d\n", m.width, m.height);
            assert(m.width == 320 && m.height == 240);
        }
        usleep(10000);
    }
    printf("decoded %d frames through the loopback (kf=%d)\n", frames, kf);
    assert(frames >= 10);

    /* Teardown race: detach + destroy the receiver while the sender is
     * still pushing packets and the rtc worker is delivering them. The
     * live crash was a use-after-free here. Under ASan this asserts the
     * cb_lock / stopping guard actually closes the window. */
    close(fd);
    rtcmv_frame_reader_free(rd);
    rtcmv_receiver_detach(rcv);        /* mid-stream */
    usleep(30000);
    rtcmv_receiver_destroy(rcv);
    usleep(30000);                     /* let any straggler callback fire */
    rtcmv_sender_destroy(snd);

    rtcDeletePeerConnection(pc_off);
    rtcDeletePeerConnection(pc_ans);
    rtcCleanup();
    printf("test_loopback: OK (survived mid-stream receiver teardown)\n");
    return 0;
}
