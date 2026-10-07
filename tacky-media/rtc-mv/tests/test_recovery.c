/* Loss-recovery behaviour:
 *  1. the VP8 decoder tears down + reinits after a run of failures, and
 *     a fresh keyframe decodes cleanly afterwards;
 *  2. a reset whose re-init fails (out of memory) is retried on the next
 *     frame, so the decoder comes back instead of failing every frame
 *     for the rest of the call;
 *  3. the reassembler keeps asking for keyframes while every start
 *     packet is being lost, and emits a frame the moment loss stops -
 *     it never wedges.
 */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>

#define W 160
#define H 120

/* -- 1. decoder reset ------------------------------------------------- */

static int g_dec_frames;
static void on_dec(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                   int w, int h, void *ud)
{
    (void)y; (void)u; (void)v; (void)w; (void)h; (void)ud;
    g_dec_frames++;
}

static uint8_t g_kf[64 * 1024];
static size_t  g_kflen;
static void kf_emit(const uint8_t *d, size_t n, int kf, void *ud)
{
    (void)kf; (void)ud;
    memcpy(g_kf + g_kflen, d, n);
    g_kflen += n;
}

static void make_keyframe(RtcmvEnc *e, uint8_t **out, size_t *outlen)
{
    static uint8_t y[W * H], u[(W / 2) * (H / 2)], v[(W / 2) * (H / 2)];
    for (int i = 0; i < W * H; i++) y[i] = (uint8_t)(i * 5 + 1);
    memset(u, 110, sizeof(u));
    memset(v, 140, sizeof(v));

    g_kflen = 0;
    assert(rtcmv_enc_frame(e, y, u, v, W, H, 1, kf_emit, NULL) == 0);
    *out = g_kf;
    *outlen = g_kflen;
}

static void test_decoder_reset(void)
{
    RtcmvEnc *e = rtcmv_enc_new(W, H, 15, 200000);
    assert(e);
    RtcmvDec *d = rtcmv_dec_new();
    assert(d);

    uint8_t *kf; size_t kflen;
    make_keyframe(e, &kf, &kflen);

    /* A good keyframe decodes. */
    g_dec_frames = 0;
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == 0);
    assert(g_dec_frames == 1);

    RtcmvDecStats st;
    rtcmv_dec_stats(d, &st);
    assert(st.frames_ok == 1 && st.resets == 0);

    /* Now a long run of garbage: the decoder must reset itself. */
    uint8_t junk[400];
    for (size_t i = 0; i < sizeof(junk); i++) junk[i] = (uint8_t)(i * 37 + 9);
    for (int i = 0; i < 40; i++)
        rtcmv_dec_frame(d, junk, sizeof(junk), on_dec, NULL);

    rtcmv_dec_stats(d, &st);
    printf("decoder: ok=%llu failed=%llu resets=%llu\n",
           (unsigned long long)st.frames_ok, (unsigned long long)st.frames_failed,
           (unsigned long long)st.resets);
    assert(st.resets >= 1);
    assert(st.frames_failed >= 12);

    /* A fresh keyframe still decodes after all that. */
    make_keyframe(e, &kf, &kflen);
    g_dec_frames = 0;
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == 0);
    assert(g_dec_frames == 1);

    rtcmv_dec_free(d);
    rtcmv_enc_free(e);
    printf("test_decoder_reset: OK\n");
}

/* -- 2. a failed re-init is retried on the next frame ---------------- */

static void test_decoder_reinit_retry(void)
{
    RtcmvEnc *e = rtcmv_enc_new(W, H, 15, 200000);
    assert(e);
    RtcmvDec *d = rtcmv_dec_new();
    assert(d);

    uint8_t *kf; size_t kflen;
    make_keyframe(e, &kf, &kflen);
    g_dec_frames = 0;
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == 0);
    assert(g_dec_frames == 1);

    /* Garbage up to the reset, with the re-init made to fail once: the
     * old context is gone and no new one came. */
    uint8_t junk[400];
    for (size_t i = 0; i < sizeof(junk); i++) junk[i] = (uint8_t)(i * 37 + 9);
    rtcmv_dec_fail_init_for_test = 1;
    for (int i = 0; i < 12; i++)
        assert(rtcmv_dec_frame(d, junk, sizeof(junk), on_dec, NULL) == -1);
    assert(rtcmv_dec_fail_init_for_test == 0);     /* it was asked */
    RtcmvDecStats st;
    rtcmv_dec_stats(d, &st);
    assert(st.resets == 0 && st.frames_failed == 12);

    /* The next frame re-inits the decoder and decodes. Until the retry,
     * it and every frame after it went to the destroyed context, and
     * the reset branch never ran again (it was guarded on having one). */
    make_keyframe(e, &kf, &kflen);
    g_dec_frames = 0;
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == 0);
    assert(g_dec_frames == 1);
    rtcmv_dec_stats(d, &st);
    assert(st.resets == 1 && st.frames_ok == 2);

    /* A retry that fails again fails only that frame; the one after
     * tries once more. */
    for (int i = 0; i < 12; i++)
        rtcmv_dec_frame(d, junk, sizeof(junk), on_dec, NULL);
    rtcmv_dec_stats(d, &st);
    assert(st.resets == 2);
    rtcmv_dec_fail_init_for_test = 2;
    for (int i = 0; i < 12; i++)
        rtcmv_dec_frame(d, junk, sizeof(junk), on_dec, NULL);
    make_keyframe(e, &kf, &kflen);
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == -1);  /* retry failed */
    assert(rtcmv_dec_fail_init_for_test == 0);
    g_dec_frames = 0;
    assert(rtcmv_dec_frame(d, kf, kflen, on_dec, NULL) == 0);   /* retried */
    assert(g_dec_frames == 1);
    rtcmv_dec_stats(d, &st);
    assert(st.resets == 3);

    rtcmv_dec_free(d);
    rtcmv_enc_free(e);
    printf("test_decoder_reinit_retry: OK\n");
}

/* -- 3. reassembler does not wedge under start-packet loss ---------- */

static int      g_frames;
static int      g_keyreqs;
static void rf_frame(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{ (void)f; (void)n; (void)kf; (void)ts; (void)ud; g_frames++; }
static void rf_key(void *ud) { (void)ud; g_keyreqs++; }

typedef struct { uint8_t b[RTCMV_RTP_MAX_PKT + 16]; size_t n; } Pkt;
static Pkt g_pk[256];
static int g_np;
static void on_pkt(const uint8_t *p, size_t n, void *ud)
{ (void)ud; memcpy(g_pk[g_np].b, p, n); g_pk[g_np].n = n; g_np++; }

static void feed(RtcmvReasm *r, const Pkt *p)
{
    RtcmvRtpView v;
    if (rtcmv_rtp_parse(p->b, p->n, &v) == 0) rtcmv_reasm_push(r, &v);
}

static void test_reasm_no_wedge(void)
{
    RtcmvReasmSink sink = { rf_frame, rf_key, NULL };
    RtcmvReasm *r = rtcmv_reasm_new(&sink);
    assert(r);

    static uint8_t frame[40000];
    for (size_t i = 0; i < sizeof(frame); i++) frame[i] = (uint8_t)(i * 3 + 7);
    frame[0] &= ~1u; /* keyframe flag */

    uint16_t seq = 100;
    g_frames = g_keyreqs = 0;

    /* 20 frames where the start (S=1, PID=0) packet is always dropped. */
    for (int fr = 0; fr < 20; fr++) {
        g_np = 0;
        rtcmv_rtp_packetize(frame, 12000, 1, 7, 96, &seq, (uint32_t)fr * 3000,
                            RTCMV_DEFAULT_MTU_PAYLOAD, on_pkt, NULL);
        for (int i = 1; i < g_np; i++) feed(r, &g_pk[i]); /* skip [0] */
    }
    RtcmvReasmStats rs;
    rtcmv_reasm_stats(r, &rs);
    printf("under start-loss: frames=%d keyframe_requests=%llu\n",
           g_frames, (unsigned long long)rs.keyframe_requests);
    assert(g_frames == 0);
    assert(rs.keyframe_requests >= 5); /* kept asking, did not give up */

    /* Loss stops: the next full frame must come through. */
    g_np = 0;
    rtcmv_rtp_packetize(frame, 12000, 1, 7, 96, &seq, 99000,
                        RTCMV_DEFAULT_MTU_PAYLOAD, on_pkt, NULL);
    for (int i = 0; i < g_np; i++) feed(r, &g_pk[i]);
    assert(g_frames == 1);

    rtcmv_reasm_free(r);
    printf("test_reasm_no_wedge: OK\n");
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);
    test_decoder_reset();
    test_decoder_reinit_retry();
    test_reasm_no_wedge();
    printf("test_recovery: OK\n");
    return 0;
}
