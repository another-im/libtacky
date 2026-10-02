/* A bitrate retune keeps the encoder's tuning. vpx_codec_enc_config_set
 * replaces the whole configuration with the one it is handed, so a
 * config built from the defaults for the new bitrate - what
 * rtcmv_enc_set_bitrate did until it kept the init-time one - undid, for
 * the rest of the call, what rtcmv_enc_new had set: error resilience
 * off, rc_max_quantizer 56 -> 63, the rate-control buffers 500/600/1000
 * ms -> 4000/5000/6000, kf_max_dist 300 -> 128. The first REMB of a call
 * (libwebrtc sends one within seconds) did that to every call.
 *
 * Two observations: the configuration read back off the encoder after a
 * retune, field by field, and libvpx's own behaviour - starved (noise at
 * the 50 kbps floor) its rate control runs to the worst quantizer it is
 * allowed, 56 with the tuning kept and 63 with the defaults. (libvpx's
 * vp8_change_config takes the quantizer range, the buffers and error
 * resilience from a changed config; kf_max_dist it reads at init only,
 * so that one is checked as a value, not by counting keyframes.) */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>

#define W 160
#define H 120

static uint8_t g_y[W * H], g_u[(W / 2) * (H / 2)], g_v[(W / 2) * (H / 2)];

/* Noise, fresh every frame: nothing for prediction to work with, so a
 * starved encoder has only its quantizer to give. */
static void gen(int frame_no)
{
    uint32_t s = 0x9E3779B9u * (uint32_t)(frame_no + 1);
    for (int i = 0; i < W * H; i++) {
        s = s * 1664525u + 1013904223u;
        g_y[i] = (uint8_t)(s >> 24);
    }
    for (int i = 0; i < (W / 2) * (H / 2); i++) {
        s = s * 1664525u + 1013904223u;
        g_u[i] = (uint8_t)(s >> 24);
        g_v[i] = (uint8_t)(s >> 16);
    }
}

static int g_frames;
static void on_enc(const uint8_t *data, size_t len, int kf, void *ud)
{
    (void)data; (void)len; (void)kf; (void)ud;
    g_frames++;
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);

    RtcmvEnc *e = rtcmv_enc_new(W, H, 30, 300000);
    assert(e);
    assert(rtcmv_enc_cfg(NULL) == NULL);

    /* What rtcmv_enc_new tuned, as libvpx was given it. */
    const vpx_codec_enc_cfg_t before = *rtcmv_enc_cfg(e);
    assert(before.rc_target_bitrate == 300);
    assert(before.g_error_resilient == VPX_ERROR_RESILIENT_DEFAULT);
    assert(before.rc_max_quantizer == 56);
    assert(before.rc_min_quantizer == 4);
    assert(before.rc_buf_initial_sz == 500);
    assert(before.rc_buf_optimal_sz == 600);
    assert(before.rc_buf_sz == 1000);
    assert(before.rc_dropframe_thresh == 0);
    assert(before.kf_max_dist == 300);
    /* ...and that these are not what the defaults would give, or the
     * check below would not tell a kept config from a default one. */
    vpx_codec_enc_cfg_t def;
    assert(vpx_codec_enc_config_default(vpx_codec_vp8_cx(), &def, 0) == 0);
    assert(def.g_error_resilient != before.g_error_resilient);
    assert(def.rc_max_quantizer != before.rc_max_quantizer);
    assert(def.rc_buf_sz != before.rc_buf_sz);
    assert(def.kf_max_dist != before.kf_max_dist);

    /* A retune - what a REMB does through rtcmv_sender's remb_locked -
     * changes the target bitrate and nothing else. */
    assert(rtcmv_enc_set_bitrate(e, 250000) == 0);
    assert(rtcmv_enc_bitrate(e) == 250000);
    const vpx_codec_enc_cfg_t *after = rtcmv_enc_cfg(e);
    assert(after->rc_target_bitrate == 250);
    assert(after->g_error_resilient == before.g_error_resilient);
    assert(after->rc_max_quantizer == before.rc_max_quantizer);
    assert(after->rc_min_quantizer == before.rc_min_quantizer);
    assert(after->rc_buf_initial_sz == before.rc_buf_initial_sz);
    assert(after->rc_buf_optimal_sz == before.rc_buf_optimal_sz);
    assert(after->rc_buf_sz == before.rc_buf_sz);
    assert(after->rc_dropframe_thresh == before.rc_dropframe_thresh);
    assert(after->kf_max_dist == before.kf_max_dist);
    assert(after->kf_mode == before.kf_mode);
    assert(after->g_w == before.g_w && after->g_h == before.g_h);
    assert(after->g_timebase.den == before.g_timebase.den);
    assert(after->rc_end_usage == before.rc_end_usage);
    assert(after->g_lag_in_frames == before.g_lag_in_frames);
    assert(after->g_threads == before.g_threads);

    /* A second retune starts from the first, not from the defaults, and
     * one below the floor changes nothing. */
    assert(rtcmv_enc_set_bitrate(e, 20000) == -1);
    assert(rtcmv_enc_bitrate(e) == 250000);
    assert(rtcmv_enc_set_bitrate(e, 400000) == 0);
    assert(rtcmv_enc_bitrate(e) == 400000);
    assert(rtcmv_enc_cfg(e)->rc_target_bitrate == 400);
    assert(rtcmv_enc_cfg(e)->kf_max_dist == 300);
    assert(rtcmv_enc_cfg(e)->g_error_resilient == VPX_ERROR_RESILIENT_DEFAULT);
    printf("config read back after a retune: unchanged but the bitrate\n");

    /* libvpx's side of it: retuned down to the floor and fed noise, the
     * rate control runs to the worst quantizer the configuration allows.
     * Kept, that is rc_max_quantizer 56; a config built from the defaults
     * let it run to 63. */
    assert(rtcmv_enc_set_bitrate(e, 50000) == 0);
    int worst = -1;
    g_frames = 0;
    for (int i = 0; i < 60; i++) {
        gen(i);
        assert(rtcmv_enc_frame(e, g_y, g_u, g_v, W, H, 0, on_enc, NULL) == 0);
        const int q = rtcmv_enc_last_quantizer(e);
        if (q > worst) worst = q;
    }
    printf("starved at 50 kbps: %d frames, worst quantizer %d\n", g_frames, worst);
    assert(g_frames == 60);
    assert(worst >= 50);        /* it did starve, or this proves nothing */
    assert(worst <= 56);

    rtcmv_enc_free(e);
    printf("test_enc_retune: OK\n");
    return 0;
}
