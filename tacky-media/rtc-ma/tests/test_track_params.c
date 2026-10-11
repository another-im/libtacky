/*
 * The track adapter's edges that need a libdatachannel track but no
 * connection and no audio device:
 *
 *   1. Send attach honours every opus fmtp parameter the offer carries:
 *      maxaveragebitrate caps the bitrate, maxplaybackrate caps the
 *      encoder bandwidth (one rate per OPUS_BANDWIDTH_* step), usedtx
 *      and cbr switch DTX on and VBR off. Read back from the encoder.
 *   2. Attach refuses, and leaves the track unbound, when the probe
 *      cannot answer: a track id that does not exist (with and without
 *      a pinned payload type), a track that carries no opus, a channel
 *      override out of range, a second attach on a bound track.
 *   3. pull_pcm's decode paths that a well-behaved peer never takes:
 *      a packet opus cannot decode (as a frame and as the FEC source for
 *      a gap, and a stream of them, whose failures are logged throttled),
 *      and a packet overlapping audio already played, whose overlap is
 *      dropped - all of it when the whole packet was played.
 *   4. The logger: the level filter, a callback, and the stderr sink.
 */

#define _GNU_SOURCE
#include "rtcma_internal.h"

#include <opus/opus.h>
#include <rtc/rtc.h>

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char g_last_line[512];
static int  g_lines;

/* libdatachannel's lines about a track (rtcInitLogger): its own threads
 * may say other things meanwhile. */
static atomic_int g_ldc_lines;
static void RTC_API ldc_cb(rtcLogLevel level, const char *msg)
{
    (void)level;
    if (strstr(msg, "Track")) atomic_fetch_add(&g_ldc_lines, 1);
}

static void log_cb(rtcmaLogLevel level, const char *msg)
{
    (void)level;
    g_lines++;
    strncpy(g_last_line, msg, sizeof(g_last_line) - 1);
}

static int add_track(int pc, rtcCodec codec, int pt, const char *mid,
                     const char *profile)
{
    rtcTrackInit tinit = {
        .direction   = RTC_DIRECTION_SENDRECV,
        .codec       = codec,
        .payloadType = pt,
        .mid         = mid,
        .profile     = profile,
    };
    int tr = rtcAddTrackEx(pc, &tinit);
    assert(tr >= 0);
    return tr;
}

/* -- 1 ----------------------------------------------------------------- */

static void send_params(int pc)
{
    static const struct { const char *profile; int bitrate, bandwidth, dtx, vbr; } cases[] = {
        { "maxplaybackrate=48000;maxaveragebitrate=32000;usedtx=1;cbr=1",
          32000, OPUS_BANDWIDTH_FULLBAND, 1, 0 },
        { "maxplaybackrate=24000", 128000, OPUS_BANDWIDTH_SUPERWIDEBAND, 0, 1 },
        { "maxplaybackrate=16000", 128000, OPUS_BANDWIDTH_WIDEBAND,      0, 1 },
        { "maxplaybackrate=12000", 128000, OPUS_BANDWIDTH_MEDIUMBAND,    0, 1 },
        { "maxplaybackrate=8000;maxaveragebitrate=500000",
          128000, OPUS_BANDWIDTH_NARROWBAND, 0, 1 },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char mid[16];
        snprintf(mid, sizeof(mid), "a%zu", i);
        int tr = add_track(pc, RTC_CODEC_OPUS, 111, mid, cases[i].profile);

        RtcmaSendTrack t = { .rtc_track_id = -1 };
        assert(rtcma_send_track_attach(&t, tr, 0, 0) == 0);
        assert(t.payload_type == 111 && t.channels == 1);
        opus_int32 v;
        assert(opus_encoder_ctl(t.enc, OPUS_GET_BITRATE(&v)) == OPUS_OK);
        assert(v == cases[i].bitrate);
        assert(opus_encoder_ctl(t.enc, OPUS_GET_MAX_BANDWIDTH(&v)) == OPUS_OK);
        assert(v == cases[i].bandwidth);
        assert(opus_encoder_ctl(t.enc, OPUS_GET_DTX(&v)) == OPUS_OK);
        assert(v == cases[i].dtx);
        assert(opus_encoder_ctl(t.enc, OPUS_GET_VBR(&v)) == OPUS_OK);
        assert(v == cases[i].vbr);

        /* Bound: a second attach is refused, the first stays. */
        assert(rtcma_send_track_attach(&t, tr, 0, 0) == -1);
        assert(t.rtc_track_id == tr);

        /* Not connected: the frame encodes, the send fails, and the
         * sequence does not advance; nothing goes to libdatachannel, so it
         * logs nothing (a line a frame during DTLS warm-up, until the
         * track is open). Wrong frame sizes never encode. */
        int16_t pcm[RTCMA_FRAME_SAMPLES] = {0};
        uint16_t seq = t.next_seq;
        rtcInitLogger(RTC_LOG_ERROR, ldc_cb);
        atomic_store(&g_ldc_lines, 0);
        assert(rtcma_send_track_push_pcm(&t, pcm, RTCMA_FRAME_SAMPLES) == -1);
        assert(atomic_load(&g_ldc_lines) == 0);
        rtcInitLogger(RTC_LOG_NONE, NULL);
        assert(t.next_seq == seq);
        assert(atomic_load(&t.diag_send_fail) == 1);
        assert(rtcma_send_track_push_pcm(&t, pcm, 480) == -1);
        assert(rtcma_send_track_push_pcm(&t, NULL, RTCMA_FRAME_SAMPLES) == -1);
        assert(rtcma_send_track_push_pcm(NULL, pcm, RTCMA_FRAME_SAMPLES) == -1);

        rtcma_send_track_detach(&t);
        assert(t.rtc_track_id == -1 && t.enc == NULL);
        assert(rtcma_send_track_push_pcm(&t, pcm, RTCMA_FRAME_SAMPLES) == -1);
    }
}

/* -- 2 ----------------------------------------------------------------- */

static void attach_refusals(int pc)
{
    int opus = add_track(pc, RTC_CODEC_OPUS, 111, "r0", "sprop-stereo=1");
    int pcmu = add_track(pc, RTC_CODEC_PCMU, 0, "r1", NULL);
    const int missing = 987654;

    RtcmaRecvTrack r = { .rtc_track_id = -1 };
    RtcmaSendTrack s = { .rtc_track_id = -1 };

    assert(rtcma_recv_track_attach(NULL, opus, 0, 0) == -1);
    assert(rtcma_recv_track_attach(&r, -1, 0, 0) == -1);
    assert(rtcma_send_track_attach(NULL, opus, 0, 0) == -1);
    assert(rtcma_send_track_attach(&s, -1, 0, 0) == -1);

    /* No such track: the payload-type probe fails, and with the type
     * pinned the description probe does. */
    g_lines = 0;
    assert(rtcma_recv_track_attach(&r, missing, 0, 0) == -1);
    assert(strstr(g_last_line, "rtcGetTrackPayloadTypesForCodec"));
    assert(rtcma_recv_track_attach(&r, missing, 0, 111) == -1);
    assert(strstr(g_last_line, "rtcGetTrackDescription"));
    assert(rtcma_send_track_attach(&s, missing, 0, 0) == -1);
    assert(rtcma_send_track_attach(&s, missing, 0, 111) == -1);

    /* A track with no opus on its m-line never binds - no silent PT=111. */
    assert(rtcma_recv_track_attach(&r, pcmu, 0, 0) == -1);
    assert(rtcma_send_track_attach(&s, pcmu, 0, 0) == -1);

    /* Channels are 1 or 2 whatever the override says. */
    assert(rtcma_recv_track_attach(&r, opus, 3, 0) == -1);
    assert(strstr(g_last_line, "out of range"));
    assert(rtcma_send_track_attach(&s, opus, -1, 0) == -1);
    assert(r.rtc_track_id == -1 && s.rtc_track_id == -1);

    /* And the good track still binds after all that; bound twice fails. */
    assert(rtcma_recv_track_attach(&r, opus, 0, 0) == 0);
    assert(r.channels == 2 && r.payload_type == 111);
    assert(rtcma_recv_track_attach(&r, opus, 0, 0) == -1);
    rtcma_recv_track_detach(&r);
    rtcma_recv_track_detach(NULL);

    /* A media section longer than 4 KB (a peer's many codecs, rtcp-fb
     * lines and extmaps): the description is fetched whole, so its fmtp
     * still counts, rather than the attach failing on a fixed buffer. */
    static char longp[6000];
    int lp = snprintf(longp, sizeof(longp), "sprop-stereo=1;x-pad=");
    memset(longp + lp, 'p', sizeof(longp) - (size_t)lp - 1);
    int big = add_track(pc, RTC_CODEC_OPUS, 111, "r2", longp);
    assert(rtcGetTrackDescription(big, NULL, 0) > 4096);
    assert(rtcma_recv_track_attach(&r, big, 0, 0) == 0);
    assert(r.channels == 2);
    rtcma_recv_track_detach(&r);
    assert(rtcma_send_track_attach(&s, big, 0, 0) == 0);
    rtcma_send_track_detach(&s);

    /* Detached: pull is silence, and argument errors are errors. */
    int16_t pcm[RTCMA_DECODE_MAX_SAMPLES * 2];
    assert(rtcma_recv_track_pull_pcm(&r, pcm, sizeof(pcm) / 2) == 0);
    assert(rtcma_recv_track_pull_pcm(&r, NULL, 0) == -1);
    assert(rtcma_recv_track_pull_pcm(NULL, pcm, sizeof(pcm) / 2) == -1);
    assert(g_lines > 0);
}

/* -- 3 ----------------------------------------------------------------- */

/* A recv track bound to no libdatachannel track, as test_recv_decode
 * builds it: rtc_track_id 0 passes the "attached" gate. */
static void fake_recv(RtcmaRecvTrack *t)
{
    int err = 0;
    memset(t, 0, sizeof(*t));
    t->payload_type = 111;
    t->channels     = 1;
    t->dec = opus_decoder_create(RTCMA_SAMPLE_RATE, 1, &err);
    assert(t->dec && err == OPUS_OK);
    assert(rtcma_jitter_init(&t->jitter, RTCMA_FRAME_SAMPLES) == 0);
}

static void free_recv(RtcmaRecvTrack *t)
{
    opus_decoder_destroy(t->dec);
    rtcma_jitter_destroy(&t->jitter);
}

static int g_decode_lines;
static void count_decode_lines(rtcmaLogLevel level, const char *msg)
{
    if (level == RTCMA_LOG_ERROR && strstr(msg, "opus_decode")) g_decode_lines++;
}

static void decode_paths(void)
{
    int err = 0;
    OpusEncoder *enc = opus_encoder_create(RTCMA_SAMPLE_RATE, 1,
                                           OPUS_APPLICATION_VOIP, &err);
    assert(enc && err == OPUS_OK);
    int16_t tone[RTCMA_FRAME_SAMPLES];
    for (int i = 0; i < RTCMA_FRAME_SAMPLES; ++i)
        tone[i] = (int16_t)(((i % 96) - 48) * 200);
    uint8_t good[1500];
    int good_len = opus_encode(enc, tone, RTCMA_FRAME_SAMPLES, good, sizeof(good));
    assert(good_len > 0);

    /* TOC 0x01: SILK narrowband 10 ms, code 1 (two frames of equal size).
     * The header promises 960 samples, but one byte cannot split into two
     * equal frames, so opus_decode refuses it. */
    static const uint8_t broken[] = { 0x01, 0xAA };
    assert(opus_packet_get_nb_samples(broken, sizeof(broken),
                                      RTCMA_SAMPLE_RATE) == RTCMA_FRAME_SAMPLES);

    int16_t out[RTCMA_DECODE_MAX_SAMPLES];
    const size_t cap = sizeof(out) / sizeof(out[0]);
    RtcmaRecvTrack t;

    /* As a frame. */
    fake_recv(&t);
    assert(rtcma_jitter_put(&t.jitter, 0, 0, broken, sizeof(broken), 960));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == -1);
    free_recv(&t);

    /* As the packet after a gap, whose FEC copy would fill it. */
    fake_recv(&t);
    assert(rtcma_jitter_put(&t.jitter, 0,    0, good,   good_len,       960));
    assert(rtcma_jitter_put(&t.jitter, 1920, 2, broken, sizeof(broken), 960));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == 960);
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == -1);
    free_recv(&t);

    /* Overlap: after [0, 960) played, a packet at 480 is half old; only
     * its second half comes out. */
    fake_recv(&t);
    assert(rtcma_jitter_put(&t.jitter, 0,   0, good, good_len, 960));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == 960);
    assert(rtcma_jitter_put(&t.jitter, 480, 1, good, good_len, 960));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == 480);
    free_recv(&t);

    /* A packet claiming more than it holds: queued at 0 for 1920 samples
     * after [0, 960) played, it decodes to 960, all already played, so
     * nothing comes out rather than old audio twice. */
    fake_recv(&t);
    assert(rtcma_jitter_put(&t.jitter, 0, 0, good, good_len, 960));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == 960);
    assert(rtcma_jitter_put(&t.jitter, 0, 1, good, good_len, 1920));
    assert(rtcma_recv_track_pull_pcm(&t, out, cap) == 0);
    free_recv(&t);

    /* A peer sending such packets steadily: every pull fails, but only
     * the first few failures are logged, then one line a second at most,
     * so the host's sink is not hit from the audio thread 50 times a
     * second. All of them are counted. */
    fake_recv(&t);
    rtcmaInitLogger(RTCMA_LOG_VERBOSE, count_decode_lines);
    g_decode_lines = 0;
    int fails = 0;
    for (uint32_t i = 0; i < 40; ++i)
        assert(rtcma_jitter_put(&t.jitter, i * 960, (uint16_t)i, broken,
                                sizeof(broken), 960));
    for (int i = 0; i < 40; ++i)
        fails += rtcma_recv_track_pull_pcm(&t, out, cap) == -1;
    assert(fails >= 20 && t.decode_fail == (uint64_t)fails);
    assert(g_decode_lines >= RTCMA_DECODE_FAIL_BURST
           && g_decode_lines <= RTCMA_DECODE_FAIL_BURST + 1);
    rtcmaInitLogger(RTCMA_LOG_VERBOSE, log_cb);
    free_recv(&t);

    opus_encoder_destroy(enc);
}

/* -- 4 ----------------------------------------------------------------- */

static void logger(void)
{
    rtcmaInitLogger(RTCMA_LOG_WARNING, log_cb);
    g_lines = 0;
    rtcma_log(RTCMA_LOG_NONE,    "never");
    rtcma_log(RTCMA_LOG_INFO,    "filtered");
    assert(g_lines == 0);
    rtcma_log(RTCMA_LOG_WARNING, "kept %d", 7);
    assert(g_lines == 1 && strcmp(g_last_line, "rtcma: kept 7") == 0);

    /* No callback: the line goes to stderr, and the callback hears
     * nothing. */
    rtcmaInitLogger(RTCMA_LOG_ERROR, NULL);
    rtcma_log(RTCMA_LOG_ERROR, "to stderr (expected in this test's output)");
    assert(g_lines == 1);

    rtcmaInitLogger(RTCMA_LOG_VERBOSE, log_cb);
}

int main(void)
{
    logger();

    rtcConfiguration cfg = {0};
    int pc = rtcCreatePeerConnection(&cfg);
    assert(pc >= 0);

    send_params(pc);
    attach_refusals(pc);
    decode_paths();

    rtcDeletePeerConnection(pc);
    rtcCleanup();
    printf("test_track_params: fmtp honoured, refusals clean, "
           "odd packets handled\n");
    return 0;
}
