/* The encoder's error paths: sizes and rates libvpx refuses at init, and
 * - through the RTCMV_TESTING seam rtcmv_test_vpx_fail, as libvpx answers
 * out of memory or for a configuration it will not take - a failing
 * config_default, config_set (a bitrate change), image wrap and encode.
 * After each failure the encoder keeps working: the bitrate it runs at is
 * unchanged by a refused retune, and the next frame, a requested
 * keyframe, still encodes and decodes; a corrupted copy of it does not.
 * The same seam fails the decoder's vpx_codec_dec_init. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

#define W 64
#define H 48

static uint8_t g_y[W * H], g_u[(W / 2) * (H / 2)], g_v[(W / 2) * (H / 2)];

static const char *g_fail;         /* the call to fail, or NULL */
static int g_failed;
static int fail_call(const char *call)
{
    if (g_fail && strcmp(call, g_fail) == 0) { g_failed++; return 1; }
    return 0;
}

static int g_pkts, g_kf;
static uint8_t g_last[1 << 16];
static size_t g_last_len;
static void on_enc(const uint8_t *d, size_t n, int kf, void *ud)
{
    (void)ud;
    assert(n <= sizeof(g_last));
    memcpy(g_last, d, n);
    g_last_len = n;
    g_pkts++;
    g_kf += kf;
}

static int g_dec;
static void on_dec(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                   int w, int h, void *ud)
{
    (void)y; (void)u; (void)v; (void)ud;
    assert(w == W && h == H);
    g_dec++;
}

static int encode(RtcmvEnc *e, int kf)
{
    return rtcmv_enc_frame(e, g_y, g_u, g_v, W, H, kf, on_enc, NULL);
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, NULL);
    for (int i = 0; i < W * H; i++) g_y[i] = (uint8_t)(i * 7);
    memset(g_u, 100, sizeof(g_u));
    memset(g_v, 150, sizeof(g_v));

    /* What libvpx itself refuses at init: VP8 carries 14 bits of width,
     * and a timebase denominator past 1e9. */
    assert(!rtcmv_enc_new(16384, 16, 30, 300000));
    assert(!rtcmv_enc_new(64, 48, 2000000000, 300000));
    /* And what rtcmv refuses before libvpx sees it. */
    assert(!rtcmv_enc_new(63, 48, 30, 300000));
    assert(!rtcmv_enc_new(0, 48, 30, 300000));

    rtcmv_test_vpx_fail = fail_call;

    g_fail = "config_default";
    assert(!rtcmv_enc_new(W, H, 30, 300000));
    assert(g_failed == 1);
    g_fail = NULL;

    /* Defaults: 30 fps and 600 kbps when none are given. */
    RtcmvEnc *e = rtcmv_enc_new(W, H, 0, 0);
    assert(e);
    assert(rtcmv_enc_bitrate(e) == 600000);
    assert(encode(e, 1) == 0 && g_pkts == 1 && g_kf == 1);

    /* A retune libvpx refuses leaves the bitrate as it was. */
    g_fail = "config_set";
    assert(rtcmv_enc_set_bitrate(e, 250000) == -1);
    assert(rtcmv_enc_bitrate(e) == 600000);
    g_fail = NULL;
    assert(rtcmv_enc_set_bitrate(e, 250000) == 0);
    assert(rtcmv_enc_bitrate(e) == 250000);
    assert(rtcmv_enc_set_bitrate(e, 49999) == -1);   /* below the floor */
    assert(rtcmv_enc_set_bitrate(NULL, 250000) == -1);

    /* A frame that cannot be wrapped or encoded emits nothing. */
    const int before = g_pkts;
    g_fail = "img_wrap";
    assert(encode(e, 0) == -1);
    g_fail = "encode";
    assert(encode(e, 1) == -1);
    assert(g_pkts == before);
    assert(g_failed == 4);
    g_fail = NULL;

    /* The wrong size, or a plane missing, is refused before libvpx. */
    assert(rtcmv_enc_frame(e, g_y, g_u, g_v, W + 2, H, 0, on_enc, NULL) == -1);
    assert(rtcmv_enc_frame(e, g_y, NULL, g_v, W, H, 0, on_enc, NULL) == -1);

    /* Still working: an interframe, then a keyframe asked for. */
    assert(encode(e, 0) == 0);
    const int kf_before = g_kf;
    assert(encode(e, 1) == 0);
    assert(g_kf == kf_before + 1);
    assert(rtcmv_enc_last_quantizer(e) >= 0);
    assert(rtcmv_enc_last_quantizer(NULL) == -1);

    /* That keyframe decodes; a corrupted copy of it does not, and the
     * intact one decodes again after. */
    RtcmvDec *d = rtcmv_dec_new();
    assert(d);
    assert(rtcmv_dec_frame(d, g_last, g_last_len, on_dec, NULL) == 0);
    static uint8_t bad[sizeof(g_last)];
    memcpy(bad, g_last, g_last_len);
    bad[1] = 0xFF; bad[2] = 0xFF;      /* first partition far past the end */
    assert(rtcmv_dec_frame(d, bad, g_last_len, on_dec, NULL) == -1);
    assert(rtcmv_dec_frame(d, g_last, g_last_len, on_dec, NULL) == 0);
    assert(g_dec == 2);
    RtcmvDecStats st;
    rtcmv_dec_stats(d, &st);
    assert(st.frames_ok == 2 && st.frames_failed == 1);
    rtcmv_dec_free(d);

    /* A decoder libvpx cannot make. */
    g_fail = "dec_init";
    assert(!rtcmv_dec_new());
    g_fail = NULL;

    rtcmv_enc_free(e);
    rtcmv_enc_free(NULL);
    rtcmv_test_vpx_fail = NULL;
    puts("test_enc_errors: ok");
    return 0;
}
