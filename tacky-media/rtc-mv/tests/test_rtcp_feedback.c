/* The feedback paths of a live call, over two libdatachannel peer
 * connections wired to each other in-process (test_loopback's rig):
 *
 *   - a PLI from the receiving side reaches the sender and forces a
 *     keyframe; REMB above the 50 kbps floor retunes the encoder and one
 *     below it is ignored; once the sender is detached neither reaches it;
 *   - packets the receiver cannot use (another payload type, a
 *     padding-only packet) are dropped without breaking the stream;
 *   - loss the reassembler detects asks for a keyframe, a second ask
 *     inside 250 ms is throttled, the interframes before the keyframe are
 *     gated, and the stream recovers;
 *   - reopening the camera mid-call keeps frames flowing, a V4L2 path that
 *     is no capture device fails the reopen, a track with no VP8 on it is
 *     refused, frames captured before the track opens are dropped, and a
 *     sender whose camera did not open still attaches and starts;
 *   - the sender's preview stream shows the camera;
 *   - RTCMV_DUMP_IVF writes the decoder's input as an IVF file.
 *
 * The rtcmv log is how most of these are observed: the effect of a PLI or
 * REMB on the far side has no other outlet. */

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

/* ---- the log as an observation point -------------------------------- */

static const char *const kWatch[] = {
    "PLI received",
    "applying REMB bitrate=250000",
    "below 50000 floor",
    "dropping packet pt=100",
    "padding-only packet",
    "frame loss detected by reassembler",
    "requesting keyframe",
    "keyframe request throttled",
    "gate dropped interframe",
    "dumping decoder input",
    "open(/nonexistent/video9)",
    "/dev/null: not a streaming capture device",
    "no VP8 payload type on track",
    "forcing keyframe on next encode",
    "decode ok",                       /* with keyframe=1: see on_log */
    "track not open yet",
    "camera open failed",
};
enum { W_PLI, W_REMB, W_REMB_LOW, W_PT, W_PARSE, W_LOSS, W_KFREQ, W_THROTTLE,
       W_GATE, W_DUMP, W_NODEV, W_NOTCAP, W_NOVP8, W_FORCE, W_KFDEC,
       W_NOTOPEN, W_NOCAM, W_N };
static atomic_int g_seen[W_N];

static void on_log(rtcmvLogLevel level, const char *msg)
{
    (void)level;
    for (int i = 0; i < W_N; i++)
        if (strstr(msg, kWatch[i]) && (i != W_KFDEC || strstr(msg, "keyframe=1")))
            atomic_fetch_add(&g_seen[i], 1);
}

static int wait_seen(int w, int ms)
{
    for (int i = 0; i < ms / 10 && !atomic_load(&g_seen[w]); i++) usleep(10000);
    return atomic_load(&g_seen[w]);
}

/* ---- the receiver's frame stream ------------------------------------- */

static int g_fd = -1;
static RtcmvFrameReader *g_rd;
static int g_frames;

static void pump(int ms)
{
    static uint8_t chunk[1 << 16];
    for (int i = 0; i < ms / 10; i++) {
        ssize_t n;
        while ((n = read(g_fd, chunk, sizeof(chunk))) > 0)
            assert(rtcmv_frame_reader_feed(g_rd, chunk, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        while (rtcmv_frame_reader_take(g_rd, &m)) g_frames++;
        usleep(10000);
    }
}

/* Frames decoded within ms, pumping as we go. */
static int frames_within(int want, int ms)
{
    const int start = g_frames;
    for (int i = 0; i < ms / 50 && g_frames - start < want; i++) pump(50);
    return g_frames - start;
}

/* ---- hand-built packets --------------------------------------------- */

/* Not the sender's SSRC: SRTP keeps a replay window per SSRC, and a
 * packet numbered off the sender's sequence would put the sender's own
 * stream behind that window. */
static const uint32_t g_ssrc = 0x0BADF00Du;

static void put_hdr(uint8_t *b, int padding, int marker, int pt, uint16_t seq, uint32_t ts)
{
    b[0] = (uint8_t)(0x80 | (padding ? 0x20 : 0));
    b[1] = (uint8_t)((marker ? 0x80 : 0) | (pt & 0x7F));
    b[2] = (uint8_t)(seq >> 8); b[3] = (uint8_t)seq;
    b[4] = (uint8_t)(ts >> 24); b[5] = (uint8_t)(ts >> 16);
    b[6] = (uint8_t)(ts >> 8);  b[7] = (uint8_t)ts;
    b[8] = (uint8_t)(g_ssrc >> 24); b[9] = (uint8_t)(g_ssrc >> 16);
    b[10] = (uint8_t)(g_ssrc >> 8); b[11] = (uint8_t)g_ssrc;
}

/* A VP8 packet: descriptor (S bit as asked) + a few payload bytes, bit 0
 * of the first one set (an interframe). */
static void send_vp8(int start, int pt, uint16_t seq, uint32_t ts)
{
    uint8_t b[12 + 1 + 8];
    put_hdr(b, 0, 0, pt, seq, ts);
    b[12] = start ? 0x10 : 0x00;
    for (int i = 0; i < 8; i++) b[13 + i] = (uint8_t)(0x31 + i);
    assert(rtcSendMessage(tr_off, (const char *)b, (int)sizeof(b)) >= 0);
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, on_log);
    setenv("RTCMV_CAMERA", "test", 1);
    rtcInitLogger(RTC_LOG_WARNING, NULL);

    char dump[] = "/tmp/rtcmv-feedback-XXXXXX";
    const int dfd = mkstemp(dump);
    assert(dfd >= 0);
    close(dfd);
    setenv("RTCMV_DUMP_IVF", dump, 1);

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
    ti.name        = "rtcmv-feedback";
    tr_off = rtcAddTrackEx(pc_off, &ti);
    assert(tr_off >= 0);

    /* A track with no VP8 on it: an audio m-line on a peer connection of
     * its own. The sender refuses it; the receiver would take any PT. */
    const int pc_audio = rtcCreatePeerConnection(&cfg);
    rtcTrackInit ai;
    memset(&ai, 0, sizeof(ai));
    ai.direction   = RTC_DIRECTION_SENDONLY;
    ai.codec       = RTC_CODEC_OPUS;
    ai.payloadType = 111;
    ai.ssrc        = 7;
    ai.mid         = "audio";
    const int tr_audio = rtcAddTrackEx(pc_audio, &ai);
    assert(tr_audio >= 0);

    rtcSetLocalDescription(pc_off, NULL);
    for (int i = 0; i < 1500 && !(off_connected && ans_connected && tr_ans >= 0); i++)
        usleep(10000);
    assert(off_connected && ans_connected && tr_ans >= 0);

    RtcmvSenderConfig sc;
    memset(&sc, 0, sizeof(sc));
    sc.device_id = "test";
    sc.width = 160; sc.height = 120; sc.fps = 30;
    sc.start_bitrate = 300000;
    RtcmvSender *snd = NULL;

    /* A VP8 track whose peer connection never connects: the camera runs
     * and its frames are dropped until the track opens. */
    const int pc_idle = rtcCreatePeerConnection(&cfg);
    rtcTrackInit vi = ti;
    vi.mid = "idle";
    const int tr_idle = rtcAddTrackEx(pc_idle, &vi);
    assert(tr_idle >= 0);
    RtcmvSender *idle = rtcmv_sender_new(&sc);
    assert(idle);
    assert(rtcmv_sender_attach(idle, tr_idle) == 0);
    assert(rtcmv_sender_start(idle) == 0);
    assert(wait_seen(W_NOTOPEN, 3000));
    rtcmv_sender_destroy(idle);

    /* A camera that does not open leaves the sender attached; starting
     * it reports the failure instead of success, and leaves it armed, so
     * a camera opened later runs at once. */
    unsetenv("RTCMV_CAMERA");
    RtcmvSenderConfig nc = sc;
    nc.device_id = "/nonexistent/video9";
    RtcmvSender *blind = rtcmv_sender_new(&nc);
    assert(blind);
    assert(rtcmv_sender_attach(blind, tr_idle) == 0);
    assert(atomic_load(&g_seen[W_NOCAM]) && atomic_load(&g_seen[W_NODEV]));
    assert(rtcmv_sender_start(blind) == -1);
    setenv("RTCMV_CAMERA", "test", 1);
    assert(rtcmv_sender_reopen(blind, "") == 0);
    assert(rtcmv_sender_camera_failed(blind) == 0);
    assert(rtcmv_sender_start(blind) == 0);
    rtcmv_sender_destroy(blind);
    atomic_store(&g_seen[W_NODEV], 0);
    rtcDeletePeerConnection(pc_idle);

    RtcmvSender *wrong = rtcmv_sender_new(&sc);
    assert(wrong);
    assert(rtcmv_sender_attach(wrong, tr_audio) == -1);
    assert(atomic_load(&g_seen[W_NOVP8]));
    /* Nothing attached, so nothing to start and no encoder to retune. */
    assert(rtcmv_sender_start(wrong) == -1);
    assert(rtcmv_sender_set_bitrate(wrong, 300000) == -1);
    rtcmv_sender_destroy(wrong);

    char pdir[] = "/tmp/rtcmv-preview-XXXXXX";
    assert(mkdtemp(pdir));
    RtcmvSenderConfig pc = sc;
    pc.want_preview = 1;
    pc.stream_dir = pdir;
    snd = rtcmv_sender_new(&pc);
    assert(snd);
    assert(!rtcmv_sender_preview_stream(snd));         /* not before attach */

    RtcmvReceiverConfig rc;
    memset(&rc, 0, sizeof(rc));
    RtcmvReceiver *rcv = rtcmv_receiver_new(&rc);
    assert(rcv);
    assert(rtcmv_receiver_attach(rcv, tr_ans) == 0);
    assert(rtcmv_receiver_attach(rcv, tr_ans) == -1);        /* already */
    assert(rtcmv_sender_attach(snd, tr_off) == 0);
    assert(rtcmv_sender_attach(snd, tr_off) == -1);          /* already */

    g_fd = (int)rtcmv_stream_connect(rtcmv_receiver_stream(rcv));
    assert(g_fd >= 0);
    fcntl(g_fd, F_SETFL, fcntl(g_fd, F_GETFL) | O_NONBLOCK);
    g_rd = rtcmv_frame_reader_new();

    assert(rtcmv_sender_start(snd) == 0);
    assert(rtcmv_receiver_start(rcv) == 0);
    assert(frames_within(5, 8000) >= 5);
    printf("stream up: %d frames\n", g_frames);
    {
        const char *pv = rtcmv_sender_preview_stream(snd);
        assert(pv && strncmp(pv, pdir, strlen(pdir)) == 0);
        const int pfd = (int)rtcmv_stream_connect(pv);
        assert(pfd >= 0);
        RtcmvFrameReader *prd = rtcmv_frame_reader_new();
        static uint8_t chunk[1 << 16];
        RtcmvFrameMeta m;
        int got = 0;
        for (int i = 0; i < 300 && !got; i++) {
            fcntl(pfd, F_SETFL, fcntl(pfd, F_GETFL) | O_NONBLOCK);
            ssize_t n;
            while ((n = read(pfd, chunk, sizeof(chunk))) > 0)
                assert(rtcmv_frame_reader_feed(prd, chunk, (size_t)n) >= 0);
            if (rtcmv_frame_reader_take(prd, &m)) got = 1;
            else usleep(10000);
        }
        assert(got && m.width == 160 && m.height == 120 && m.keyframe);
        close(pfd);
        rtcmv_frame_reader_free(prd);
        printf("preview stream shows the camera\n");
    }
    assert(wait_seen(W_DUMP, 1000));

    /* PLI: the sender forces a keyframe and the receiver decodes one,
     * well inside the encoder's own 300-frame keyframe interval. (The
     * receiver's frame stream does not carry the keyframe flag, so the
     * decode log is where it shows.) */
    atomic_store(&g_seen[W_FORCE], 0);
    atomic_store(&g_seen[W_KFDEC], 0);
    assert(rtcRequestKeyframe(tr_ans) == 0);
    assert(wait_seen(W_PLI, 3000));
    assert(wait_seen(W_FORCE, 3000));
    assert(wait_seen(W_KFDEC, 3000));
    printf("PLI answered with a keyframe\n");

    /* REMB, above and below the floor. */
    assert(rtcRequestBitrate(tr_ans, 250000) == 0);
    assert(wait_seen(W_REMB, 3000));
    assert(rtcRequestBitrate(tr_ans, 20000) == 0);
    assert(wait_seen(W_REMB_LOW, 3000));
    assert(rtcmv_sender_set_bitrate(snd, 350000) == 0);

    /* Packets the receiver cannot use. */
    send_vp8(1, 100, 1000, 12345);
    assert(wait_seen(W_PT, 3000));
    {
        uint8_t b[12 + 4] = {0};
        put_hdr(b, 1, 0, 96, 1001, 12345);
        b[15] = 4;                    /* the last 4 octets are padding */
        assert(rtcSendMessage(tr_off, (const char *)b, (int)sizeof(b)) >= 0);
    }
    assert(wait_seen(W_PARSE, 3000));
    assert(frames_within(3, 5000) >= 3);

    /* Loss: continuation packets whose frame never started. Whether they
     * land between the sender's frames (8 in a row ask for a keyframe) or
     * inside one (a foreign timestamp abandons it), the reassembler asks,
     * and a burst asks twice inside the throttle's 250 ms. */
    for (int i = 0; i < 24; i++) send_vp8(0, 96, (uint16_t)(2000 + 2 * i), 777 + (uint32_t)i);
    assert(wait_seen(W_LOSS, 3000));
    assert(wait_seen(W_KFREQ, 3000));
    assert(wait_seen(W_THROTTLE, 3000));
    assert(frames_within(3, 8000) >= 3);
    printf("recovered from injected loss (gate drops seen: %d)\n",
           atomic_load(&g_seen[W_GATE]));

    /* Reopen mid-call: the synthetic camera again, then two V4L2 paths
     * that are not capture devices, then back. */
    assert(rtcmv_sender_reopen(snd, "test") == 0);
    assert(frames_within(3, 5000) >= 3);
    unsetenv("RTCMV_CAMERA");
    assert(rtcmv_sender_reopen(snd, "/nonexistent/video9") == -1);
    assert(atomic_load(&g_seen[W_NODEV]));
    assert(rtcmv_sender_reopen(snd, "/dev/null") == -1);
    assert(atomic_load(&g_seen[W_NOTCAP]));
    setenv("RTCMV_CAMERA", "test", 1);
    assert(rtcmv_sender_reopen(snd, "test") == 0);
    assert(frames_within(3, 5000) >= 3);

    /* Detached, the sender hears no more feedback. */
    assert(rtcmv_sender_detach(snd) == 0);
    assert(rtcmv_sender_detach(snd) == -1);
    atomic_store(&g_seen[W_PLI], 0);
    atomic_store(&g_seen[W_REMB], 0);
    assert(rtcRequestKeyframe(tr_ans) == 0);
    assert(rtcRequestBitrate(tr_ans, 250000) == 0);
    usleep(300000);
    assert(!atomic_load(&g_seen[W_PLI]));
    assert(!atomic_load(&g_seen[W_REMB]));
    /* A camera reopened while not started stays stopped. */
    assert(rtcmv_sender_reopen(snd, "test") == 0);

    close(g_fd);
    rtcmv_frame_reader_free(g_rd);
    rtcmv_receiver_destroy(rcv);
    rtcmv_sender_destroy(snd);
    rmdir(pdir);
    rtcDeletePeerConnection(pc_audio);
    rtcDeletePeerConnection(pc_off);
    rtcDeletePeerConnection(pc_ans);
    rtcCleanup();

    /* The dump: an IVF header for VP8, then frames. */
    FILE *f = fopen(dump, "rb");
    assert(f);
    uint8_t h[32 + 12];
    assert(fread(h, 1, sizeof(h), f) == sizeof(h));
    fclose(f);
    assert(memcmp(h, "DKIF", 4) == 0);
    assert(h[6] == 32 && h[7] == 0);
    assert(memcmp(h + 8, "VP80", 4) == 0);
    assert((h[16] | h[17] << 8 | h[18] << 16) == 90000);
    const uint32_t first_len = (uint32_t)h[32] | (uint32_t)h[33] << 8 |
                               (uint32_t)h[34] << 16 | (uint32_t)h[35] << 24;
    assert(first_len > 0);
    unlink(dump);

    printf("test_rtcp_feedback: OK\n");
    return 0;
}
