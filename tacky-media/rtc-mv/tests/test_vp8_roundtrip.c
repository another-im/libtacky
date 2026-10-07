/* encode -> packetize -> parse -> reassemble -> decode, no network.
 * Checks the codec + framing chain end to end and that a forced
 * keyframe is flagged as such through reassembly. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define W 320
#define H 240

static uint8_t g_y[W * H], g_u[(W / 2) * (H / 2)], g_v[(W / 2) * (H / 2)];

static void gen(int frame_no)
{
    for (int r = 0; r < H; r++)
        for (int x = 0; x < W; x++)
            g_y[r * W + x] = (uint8_t)(x + r + frame_no * 3);
    for (int i = 0; i < (W / 2) * (H / 2); i++) {
        g_u[i] = (uint8_t)(128 + (i & 15));
        g_v[i] = (uint8_t)(128 - (i & 15));
    }
}

/* -- packetize target -- */
typedef struct { uint8_t b[RTCMV_RTP_MAX_PKT + 16]; size_t n; } Pkt;
static Pkt g_pk[512];
static int g_npk;
static void on_pkt(const uint8_t *p, size_t n, void *ud) {
    (void)ud; assert(g_npk < 512); memcpy(g_pk[g_npk].b, p, n); g_pk[g_npk].n = n; g_npk++;
}

/* -- reassembly target -- */
static int      g_dec_ok;
static int      g_dec_w, g_dec_h;
static int      g_last_kf;

static void on_dec(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                   int w, int h, void *ud)
{
    (void)y; (void)u; (void)v; (void)ud;
    g_dec_ok++; g_dec_w = w; g_dec_h = h;
}

static RtcmvDec *g_dec;
static void on_reasm_frame(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{
    (void)ts; (void)ud;
    g_last_kf = kf;
    int rc = rtcmv_dec_frame(g_dec, f, n, on_dec, NULL);
    assert(rc == 0);
}
static void on_reasm_key(void *ud) { (void)ud; }

/* -- encode target: packetize each encoded frame -- */
static uint16_t g_seq = 7;
static uint32_t g_ts;
static void on_enc(const uint8_t *data, size_t len, int kf, void *ud)
{
    (void)kf; (void)ud;
    g_npk = 0;
    int np = rtcmv_rtp_packetize(data, len, kf, 0xABCD1234, 96, &g_seq,
                                 g_ts, RTCMV_DEFAULT_MTU_PAYLOAD, on_pkt, NULL);
    assert(np == g_npk && np >= 1);
}

/* A keyframe whose header declares a picture over RTCMV_DEC_MAX_WIDTH x
 * RTCMV_DEC_MAX_HEIGHT must be refused before libvpx sizes its reference
 * buffers from it: a hostile peer could otherwise claim 16383x16383 and
 * cost the receiver ~1.6 GB and a second of CPU per frame. Only the ten
 * bytes in the clear are needed to trigger the allocation, so that is
 * what is fed in. A header inside the cap goes through to libvpx, which
 * fails the truncated frame as a decode error, not a refusal. */
static void on_dec_never(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                         int w, int h, void *ud)
{
    (void)y; (void)u; (void)v; (void)w; (void)h;
    *(int *)ud = 1;
}

static void keyframe_header(uint8_t hdr[10], unsigned w, unsigned h)
{
    /* frame tag: key frame (bit 0 clear), version 0, show_frame, first
     * partition size 0; then the sync code and the 14-bit dimensions. */
    hdr[0] = 0x10; hdr[1] = 0x00; hdr[2] = 0x00;
    hdr[3] = 0x9d; hdr[4] = 0x01; hdr[5] = 0x2a;
    hdr[6] = (uint8_t)(w & 0xff); hdr[7] = (uint8_t)((w >> 8) & 0x3f);
    hdr[8] = (uint8_t)(h & 0xff); hdr[9] = (uint8_t)((h >> 8) & 0x3f);
}

static void test_oversized_keyframe_refused(void)
{
    RtcmvDec *d = rtcmv_dec_new();
    assert(d);
    RtcmvDecStats st;
    uint8_t hdr[10];
    int emitted = 0;

    /* The largest VP8 can express: refused, emit never called. */
    keyframe_header(hdr, 16383, 16383);
    assert(rtcmv_dec_frame(d, hdr, sizeof(hdr), on_dec_never, &emitted) == -1);
    rtcmv_dec_stats(d, &st);
    assert(st.frames_refused == 1 && st.frames_failed == 1 && st.frames_ok == 0);

    /* One past the cap on either side alone is enough. */
    keyframe_header(hdr, RTCMV_DEC_MAX_WIDTH + 1, 16);
    assert(rtcmv_dec_frame(d, hdr, sizeof(hdr), on_dec_never, &emitted) == -1);
    keyframe_header(hdr, 16, RTCMV_DEC_MAX_HEIGHT + 1);
    assert(rtcmv_dec_frame(d, hdr, sizeof(hdr), on_dec_never, &emitted) == -1);
    rtcmv_dec_stats(d, &st);
    assert(st.frames_refused == 3 && st.frames_failed == 3);

    /* At the cap the header passes the gate; libvpx then fails the
     * truncated frame - a decode failure, not a refusal. */
    keyframe_header(hdr, RTCMV_DEC_MAX_WIDTH, RTCMV_DEC_MAX_HEIGHT);
    assert(rtcmv_dec_frame(d, hdr, sizeof(hdr), on_dec_never, &emitted) == -1);
    rtcmv_dec_stats(d, &st);
    assert(st.frames_refused == 3 && st.frames_failed == 4);

    assert(emitted == 0);
    rtcmv_dec_free(d);
    printf("oversized keyframe refused: OK\n");
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);

    test_oversized_keyframe_refused();

    RtcmvEnc *enc = rtcmv_enc_new(W, H, 30, 500000);
    assert(enc);
    g_dec = rtcmv_dec_new();
    assert(g_dec);

    RtcmvReasmSink sink = { on_reasm_frame, on_reasm_key, NULL };
    RtcmvReasm *re = rtcmv_reasm_new(&sink);
    assert(re);

    const int N = 30;
    for (int i = 0; i < N; i++) {
        gen(i);
        g_ts = (uint32_t)i * 3000;
        const int force_kf = (i == 0) || (i == 15);
        assert(rtcmv_enc_frame(enc, g_y, g_u, g_v, W, H, force_kf, on_enc, NULL) == 0);

        /* feed the packets we just produced through parse + reassembly */
        for (int p = 0; p < g_npk; p++) {
            RtcmvRtpView v;
            assert(rtcmv_rtp_parse(g_pk[p].b, g_pk[p].n, &v) == 0);
            rtcmv_reasm_push(re, &v);
        }
        if (i == 0)  assert(g_last_kf == 1);
        if (i == 15) assert(g_last_kf == 1);
    }

    /* A frame of another size than the encoder was made for is refused
     * (the sender makes a new encoder on a geometry change instead), and
     * the encoder carries on. */
    g_npk = 0;
    assert(rtcmv_enc_frame(enc, g_y, g_u, g_v, W / 2, H / 2, 0, on_enc, NULL) == -1);
    assert(rtcmv_enc_frame(enc, g_y, g_u, g_v, W, H, 0, NULL, NULL) == -1);
    assert(rtcmv_enc_frame(NULL, g_y, g_u, g_v, W, H, 0, on_enc, NULL) == -1);
    assert(g_npk == 0);
    assert(rtcmv_enc_frame(enc, g_y, g_u, g_v, W, H, 0, on_enc, NULL) == 0);
    assert(g_npk > 0);

    printf("frames encoded=%d decoded=%d (%dx%d)\n", N, g_dec_ok, g_dec_w, g_dec_h);
    assert(g_dec_ok >= N - 2);        /* allow the odd dropped frame */
    assert(g_dec_w == W && g_dec_h == H);

    rtcmv_reasm_free(re);
    rtcmv_dec_free(g_dec);
    rtcmv_enc_free(enc);
    printf("test_vp8_roundtrip: OK\n");
    return 0;
}
