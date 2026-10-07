/*
 * The public Player / Capturer API end to end on miniaudio's null
 * backend: no sound card, no sound, the same data callbacks.
 *
 * Linked against rtcma_testnull, the test-only build that keeps
 * miniaudio's null backend (the shipped rtcma is MA_NO_NULL and fails
 * instead, test_no_backend), so here miniaudio falls back to its null
 * device when no real backend opens (a container, a CI box). The null device runs its data callback on
 * a timer at the configured rate, so everything the audio thread does
 * - capture accumulation, opus encode, rtcSendMessage, jitter pull,
 * opus decode, channel mixing, leftover spill - runs exactly as it
 * would on hardware, just silently. On a machine with a real backend
 * the test skips (exit 77): opening the real mic and speakers there is
 * the `audible` tests' business.
 *
 * Two libdatachannel peers loop in-process. A's Capturer feeds the
 * sendrecv track, B's Player plays the inbound one. Three rounds, one
 * per codec shape, so both mixing directions run on both sides, and a
 * third where device and codec agree:
 *
 *   mono opus:   capturer 2ch -> 1ch encoder, player 1ch decoder -> 2ch
 *   stereo opus: capturer 1ch -> 2ch encoder, player 2ch decoder -> 1ch
 *   matched:     capturer 1ch -> 1ch encoder, player 1ch decoder -> 1ch
 *
 * and a fourth, matched, on a device period of 1000 frames (the seam
 * rtcma_test_period_frames) instead of the null device's 10 ms.
 *
 * What went through is read back from the adapter's own logger: the
 * capturer's destroy summary (frames pushed, sends that succeeded) and
 * the recv track's detach summary (packets queued, frames decoded).
 */

#define _GNU_SOURCE
#include "rtcma.h"
#include "rtcma_internal.h"   /* rtcma_test_period_frames */

#include <opus/opus.h>
#include <rtc/rtc.h>

#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define SKIP 77

/* -- the adapter's log lines ------------------------------------------ */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static unsigned long long g_cap_frames, g_send_ok, g_put, g_frame;
static int g_already_attached;
static int g_capturer_stats, g_recv_stats;

static void log_cb(rtcmaLogLevel level, const char *msg)
{
    (void)level;
    unsigned long long a, b, c, d;
    pthread_mutex_lock(&g_log_lock);
    const char *s;
    if ((s = strstr(msg, "capturer stats: ")) &&
        sscanf(s, "capturer stats: cap_frames=%llu cap_drops=%llu "
                  "send_ok=%llu send_fail=%llu", &a, &b, &c, &d) == 4) {
        g_cap_frames = a;
        g_send_ok    = c;
        g_capturer_stats++;
    } else if ((s = strstr(msg, "recv jitter stats: ")) &&
               sscanf(s, "recv jitter stats: put=%llu reject=%llu "
                         "full=%llu frame=%llu", &a, &b, &c, &d) == 4) {
        g_put   = a;
        g_frame = d;
        g_recv_stats++;
    } else if (strstr(msg, "already attached")) {
        g_already_attached++;
    }
    pthread_mutex_unlock(&g_log_lock);
}

static void sleep_ms(int ms)
{
    struct timespec ts = { .tv_sec = ms / 1000,
                           .tv_nsec = (long)(ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

/* -- the loopback pair ------------------------------------------------ */

typedef struct {
    int         pc_a, pc_b, track_a;
    _Atomic int track_b;
    _Atomic int connected_a, connected_b;
} Pair;

static void a_on_desc(int pc, const char *sdp, const char *type, void *u)
{ (void)pc; rtcSetRemoteDescription(((Pair *)u)->pc_b, sdp, type); }
static void a_on_cand(int pc, const char *cand, const char *mid, void *u)
{ (void)pc; rtcAddRemoteCandidate(((Pair *)u)->pc_b, cand, mid); }
static void b_on_desc(int pc, const char *sdp, const char *type, void *u)
{ (void)pc; rtcSetRemoteDescription(((Pair *)u)->pc_a, sdp, type); }
static void b_on_cand(int pc, const char *cand, const char *mid, void *u)
{ (void)pc; rtcAddRemoteCandidate(((Pair *)u)->pc_a, cand, mid); }
static void a_on_state(int pc, rtcState s, void *u)
{ (void)pc; if (s == RTC_CONNECTED) atomic_store(&((Pair *)u)->connected_a, 1); }
static void b_on_state(int pc, rtcState s, void *u)
{ (void)pc; if (s == RTC_CONNECTED) atomic_store(&((Pair *)u)->connected_b, 1); }
static void b_on_track(int pc, int tr, void *u)
{ (void)pc; atomic_store(&((Pair *)u)->track_b, tr); }

static int pair_open(Pair *x, const char *profile)
{
    memset(x, 0, sizeof(*x));
    rtcConfiguration cfg = {0};
    x->pc_a = rtcCreatePeerConnection(&cfg);
    x->pc_b = rtcCreatePeerConnection(&cfg);
    assert(x->pc_a >= 0 && x->pc_b >= 0);
    rtcSetUserPointer(x->pc_a, x);
    rtcSetUserPointer(x->pc_b, x);
    rtcSetLocalDescriptionCallback(x->pc_a, a_on_desc);
    rtcSetLocalCandidateCallback(x->pc_a, a_on_cand);
    rtcSetStateChangeCallback(x->pc_a, a_on_state);
    rtcSetLocalDescriptionCallback(x->pc_b, b_on_desc);
    rtcSetLocalCandidateCallback(x->pc_b, b_on_cand);
    rtcSetStateChangeCallback(x->pc_b, b_on_state);
    rtcSetTrackCallback(x->pc_b, b_on_track);

    rtcTrackInit tinit = {
        .direction   = RTC_DIRECTION_SENDRECV,
        .codec       = RTC_CODEC_OPUS,
        .payloadType = 111,
        .mid         = "audio0",
        .profile     = profile,
    };
    x->track_a = rtcAddTrackEx(x->pc_a, &tinit);
    assert(x->track_a >= 0);
    assert(rtcSetLocalDescription(x->pc_a, NULL) == 0);
    for (int i = 0; i < 100 && atomic_load(&x->track_b) <= 0; ++i) sleep_ms(20);
    if (atomic_load(&x->track_b) <= 0) return -1;
    assert(rtcSetLocalDescription(x->pc_b, NULL) == 0);
    for (int i = 0; i < 250; ++i) {
        if (atomic_load(&x->connected_a) && atomic_load(&x->connected_b))
            return 0;
        sleep_ms(20);
    }
    return -1;
}

static void pair_close(Pair *x)
{
    int tb = atomic_load(&x->track_b);
    if (tb > 0) rtcDeleteTrack(tb);
    rtcDeleteTrack(x->track_a);
    rtcDeletePeerConnection(x->pc_a);
    rtcDeletePeerConnection(x->pc_b);
}

/* One call's worth of audio through a pair: the capturer and the
 * player are started before they are bound, so both callbacks also run
 * their unbound paths (captured audio dropped, silence played). */
static int run_round(const char *what, const char *profile,
                     int capture_channels, int playback_channels,
                     unsigned period_frames)
{
    atomic_store(&rtcma_test_period_frames, period_frames);
    Pair x;
    if (pair_open(&x, profile) != 0) {
        fprintf(stderr, "FAIL (%s): the loopback pair never connected\n", what);
        pair_close(&x);
        return 1;
    }

    RtcmaCapturerConfig ccfg = { .channels = capture_channels };
    RtcmaCapturer *c = rtcma_capturer_new(&ccfg);
    RtcmaPlayerConfig pcfg = { .channels = playback_channels };
    RtcmaPlayer *p = rtcma_player_new(&pcfg);
    assert(c && p);

    assert(rtcma_capturer_start(c) == 0);
    assert(rtcma_player_start(p) == 0);
    sleep_ms(60);   /* a few unbound callbacks on each side */

    assert(rtcma_capturer_attach(c, x.track_a) == 0);
    assert(rtcma_player_attach(p, atomic_load(&x.track_b)) == 0);

    /* A second bind is refused and leaves the first one working. */
    assert(rtcma_capturer_attach(c, x.track_a) == -1);
    assert(rtcma_player_attach(p, atomic_load(&x.track_b)) == -1);

    sleep_ms(700);

    /* A reopen mid-call swaps the device under a bound handle; audio
     * keeps flowing on the new one. */
    assert(rtcma_capturer_reopen(c, NULL) == 0);
    assert(rtcma_player_reopen(p, "null:0") == 0);
    assert(rtcma_player_set_volume(p, 0.25f) == 0);
    assert(rtcma_capturer_set_volume(c, 0.5f) == 0);
    sleep_ms(500);

    /* Detach the player first so its jitter summary is logged, then
     * destroy both while their devices still run. */
    pthread_mutex_lock(&g_log_lock);
    g_recv_stats = g_capturer_stats = 0;
    pthread_mutex_unlock(&g_log_lock);
    assert(rtcma_player_detach(p) == 0);
    assert(rtcma_player_detach(p) == 0);   /* twice is fine */
    rtcma_player_destroy(p);
    rtcma_capturer_destroy(c);

    pthread_mutex_lock(&g_log_lock);
    int ok = g_recv_stats == 1 && g_capturer_stats == 1
          && g_cap_frames >= 20 && g_send_ok >= 20
          && g_put >= 10 && g_frame >= 10;
    fprintf(stderr, "%s: cap_frames=%llu send_ok=%llu put=%llu frame=%llu\n",
            what, g_cap_frames, g_send_ok, g_put, g_frame);
    pthread_mutex_unlock(&g_log_lock);

    pair_close(&x);
    atomic_store(&rtcma_test_period_frames, 0);
    if (!ok) {
        fprintf(stderr, "FAIL (%s): audio did not make it across\n", what);
        return 1;
    }
    return 0;
}

/* RTP built here rather than by a Capturer, so its packets can be
 * anything: of every four, one carries another payload type (13, comfort
 * noise, which shares an m-line with opus) and one the negotiated type
 * but no opus (a code-3 packet of zero frames). Both are dropped as they
 * arrive, before the jitter buffer, and the opus around them plays. */
static void rtp(unsigned char *pkt, int pt, uint16_t seq, uint32_t ts)
{
    pkt[0] = 0x80; pkt[1] = (unsigned char)pt;
    pkt[2] = (unsigned char)(seq >> 8); pkt[3] = (unsigned char)seq;
    pkt[4] = (unsigned char)(ts >> 24); pkt[5] = (unsigned char)(ts >> 16);
    pkt[6] = (unsigned char)(ts >> 8);  pkt[7] = (unsigned char)ts;
    pkt[8] = 0x0b; pkt[9] = 0xad; pkt[10] = 0xf0; pkt[11] = 0x0d;
}

static int run_not_opus(void)
{
    Pair x;
    if (pair_open(&x, "useinbandfec=1") != 0) {
        fprintf(stderr, "FAIL (not opus): the loopback pair never connected\n");
        pair_close(&x);
        return 1;
    }
    RtcmaPlayerConfig pcfg = { .channels = 1 };
    RtcmaPlayer *p = rtcma_player_new(&pcfg);
    assert(p);
    assert(rtcma_player_start(p) == 0);
    assert(rtcma_player_attach(p, atomic_load(&x.track_b)) == 0);

    int err;
    OpusEncoder *enc = opus_encoder_create(48000, 1, OPUS_APPLICATION_VOIP, &err);
    assert(enc && err == OPUS_OK);
    int16_t pcm[960];
    for (int i = 0; i < 960; ++i) pcm[i] = (int16_t)((i % 96) * 200 - 9600);

    unsigned long long opus_sent = 0, junk_sent = 0;
    uint16_t seq = 1000;
    uint32_t ts = 50000;
    for (int i = 0; i < 80; ++i, ++seq) {
        unsigned char pkt[12 + 1500];
        int len;
        bool junk = i % 4 == 1 || i % 4 == 3;
        if (i % 4 == 1) {           /* comfort noise: a level byte */
            rtp(pkt, 13, seq, ts);
            pkt[12] = 0x40;
            len = 13;
        } else if (i % 4 == 3) {    /* PT 111, not opus */
            rtp(pkt, 111, seq, ts);
            pkt[12] = 0x03; pkt[13] = 0x00;
            len = 14;
        } else {
            rtp(pkt, 111, seq, ts);
            ts += 960;
            int n = opus_encode(enc, pcm, 960, pkt + 12, 1500);
            assert(n > 0);
            len = 12 + n;
        }
        if (rtcSendMessage(x.track_a, (const char *)pkt, len) >= 0) {
            if (junk) junk_sent++; else opus_sent++;
        }
        if (!junk) sleep_ms(20);
    }
    sleep_ms(100);
    opus_encoder_destroy(enc);

    pthread_mutex_lock(&g_log_lock);
    g_recv_stats = 0;
    pthread_mutex_unlock(&g_log_lock);
    assert(rtcma_player_detach(p) == 0);
    rtcma_player_destroy(p);

    pthread_mutex_lock(&g_log_lock);
    fprintf(stderr, "not opus: sent opus=%llu junk=%llu, put=%llu frame=%llu\n",
            opus_sent, junk_sent, g_put, g_frame);
    int ok = g_recv_stats == 1 && junk_sent >= 10
          && g_put >= 10 && g_put <= opus_sent && g_frame >= 10;
    pthread_mutex_unlock(&g_log_lock);
    pair_close(&x);
    if (!ok) {
        fprintf(stderr, "FAIL (not opus): the packets that are no opus reached "
                        "the jitter buffer, or the opus did not\n");
        return 1;
    }
    return 0;
}

/* The handle contract with no track involved: bad configs, bad ids,
 * idempotent start, the volume range, reopen's test-then-swap. */
static int run_handles(void)
{
    assert(rtcma_player_new(NULL) == NULL);
    assert(rtcma_capturer_new(NULL) == NULL);
    RtcmaPlayerConfig bad_p = { .channels = 3 };
    assert(rtcma_player_new(&bad_p) == NULL);
    RtcmaCapturerConfig bad_c = { .channels = -1 };
    assert(rtcma_capturer_new(&bad_c) == NULL);

    /* An id of the right backend with an unparseable payload, and one of
     * another backend: both refused before miniaudio sees them. */
    RtcmaPlayerConfig pbad = { .device_id = "null:first" };
    assert(rtcma_player_new(&pbad) == NULL);
    RtcmaCapturerConfig cbad = { .device_id = "pulse:alsa_input.foo" };
    assert(rtcma_capturer_new(&cbad) == NULL);

    RtcmaPlayerConfig pcfg = { .channels = 0, .device_id = "" };  /* defaults */
    RtcmaPlayer *p = rtcma_player_new(&pcfg);
    RtcmaCapturerConfig ccfg = { .channels = 0, .device_id = "null:0" };
    RtcmaCapturer *c = rtcma_capturer_new(&ccfg);
    assert(p && c);

    assert(rtcma_player_start(NULL) == -1);
    assert(rtcma_capturer_start(NULL) == -1);
    assert(rtcma_player_start(p) == 0);
    assert(rtcma_player_start(p) == 0);        /* idempotent */
    assert(rtcma_capturer_start(c) == 0);
    assert(rtcma_capturer_start(c) == 0);

    assert(rtcma_player_set_volume(NULL, 0.5f) == -1);
    assert(rtcma_player_set_volume(p, -0.01f) == -1);
    assert(rtcma_player_set_volume(p, 1.01f) == -1);
    assert(rtcma_player_set_volume(p, NAN) == -1);
    assert(rtcma_player_set_volume(p, 0.0f) == 0);
    assert(rtcma_capturer_set_volume(NULL, 0.5f) == -1);
    assert(rtcma_capturer_set_volume(c, 2.0f) == -1);
    assert(rtcma_capturer_set_volume(c, NAN) == -1);
    assert(rtcma_capturer_set_volume(c, 1.0f) == 0);

    /* Reopen: to the default, pinned, and a refused id that leaves the
     * handle on its old device (still started, still destroyable). */
    assert(rtcma_player_reopen(NULL, NULL) == -1);
    assert(rtcma_capturer_reopen(NULL, NULL) == -1);
    assert(rtcma_player_reopen(p, NULL) == 0);
    assert(rtcma_player_reopen(p, "null:0") == 0);
    assert(rtcma_player_reopen(p, "alsa:default") == -1);
    assert(rtcma_capturer_reopen(c, "") == 0);
    assert(rtcma_capturer_reopen(c, "null:0") == 0);
    assert(rtcma_capturer_reopen(c, "null:") == -1);

    /* A handle that was never started reopens without starting. */
    RtcmaPlayer *idle = rtcma_player_new(&pcfg);
    assert(idle);
    assert(rtcma_player_reopen(idle, NULL) == 0);
    RtcmaCapturer *cidle = rtcma_capturer_new(&ccfg);
    assert(cidle);
    assert(rtcma_capturer_reopen(cidle, NULL) == 0);

    /* Binding to a track that does not exist fails and leaves the
     * handle unbound; detach on an unbound handle is a no-op. */
    assert(rtcma_player_attach(NULL, 1) == -1);
    assert(rtcma_capturer_attach(NULL, 1) == -1);
    assert(rtcma_player_attach(idle, 987654) == -1);
    assert(rtcma_capturer_attach(cidle, 987654) == -1);
    assert(rtcma_player_detach(NULL) == -1);
    assert(rtcma_capturer_detach(NULL) == -1);
    assert(rtcma_player_detach(idle) == 0);
    assert(rtcma_capturer_detach(cidle) == 0);

    sleep_ms(50);
    rtcma_player_destroy(idle);
    rtcma_capturer_destroy(cidle);
    rtcma_player_destroy(p);
    rtcma_capturer_destroy(c);
    rtcma_player_destroy(NULL);
    rtcma_capturer_destroy(NULL);
    return 0;
}

int main(void)
{
    rtcmaInitLogger(RTCMA_LOG_VERBOSE, log_cb);

    /* The first pinned open resolves the active backend on its own (no
     * enumerate has run yet). Only the null backend accepts "null:0". */
    RtcmaPlayerConfig probe_cfg = { .channels = 2, .device_id = "null:0" };
    RtcmaPlayer *probe = rtcma_player_new(&probe_cfg);
    if (!probe) {
        RtcmaDeviceList list = {0};
        int null_backend = rtcma_enumerate_devices(&list) == 0
            && list.playback_count > 0
            && strncmp(list.playback[0].id, "null:", 5) == 0;
        rtcma_device_list_free(&list);
        if (null_backend) {
            fprintf(stderr, "FAIL: the null backend refused null:0\n");
            return 1;
        }
        fprintf(stderr, "skip: a real audio backend is active "
                        "(the audible tests cover it)\n");
        return SKIP;
    }
    rtcma_player_destroy(probe);

    RtcmaDeviceList list = {0};
    assert(rtcma_enumerate_devices(NULL) == -1);
    assert(rtcma_enumerate_devices(&list) == 0);
    assert(list.playback_count >= 1 && list.capture_count >= 1);
    assert(strcmp(list.playback[0].id, "null:0") == 0);
    assert(list.playback[0].is_default);
    rtcma_device_list_free(&list);
    assert(list.playback == NULL && list.playback_count == 0);
    rtcma_device_list_free(NULL);

    if (run_handles() != 0) return 1;
    assert(g_already_attached == 0);

    if (run_round("mono opus", "minptime=10;useinbandfec=1", 2, 2, 0) != 0)
        return 1;
    if (run_round("stereo opus", "stereo=1;sprop-stereo=1", 1, 1, 0) != 0)
        return 1;
    if (run_round("matched", "useinbandfec=1", 1, 1, 0) != 0)
        return 1;
    /* A device period that is no divisor of the 20 ms frame (miniaudio's
     * null device otherwise runs at 10 ms): the player takes whole frames
     * and spills part of one, the capturer carries part of a frame over
     * between callbacks. */
    if (run_round("odd period", "useinbandfec=1", 1, 1, 1000) != 0)
        return 1;
    assert(g_already_attached == 8);
    if (run_not_opus() != 0)
        return 1;

    rtcCleanup();
    printf("test_headless_audio: all three channel layouts played through the null "
           "device\n");
    return 0;
}
