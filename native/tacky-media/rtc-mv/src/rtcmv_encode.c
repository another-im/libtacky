/* VP8 encode via libvpx. Realtime, single temporal layer, CBR-ish. */

#include "rtcmv_internal.h"

#include <stdlib.h>
#include <string.h>

#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>

#ifdef RTCMV_TESTING
int (*rtcmv_test_vpx_fail)(const char *call);
#endif

struct RtcmvEnc {
    vpx_codec_ctx_t  ctx;
    /* The configuration libvpx runs with, kept so a retune can hand it
     * back whole: vpx_codec_enc_config_set replaces the encoder's entire
     * config with what it is given (vp8_cx_iface.c: ctx->cfg = *cfg), so
     * one built afresh from the defaults for a bitrate change would reset
     * the tuning below for the rest of the call. libvpx also keeps a
     * pointer to the init-time config in ctx.config.enc. */
    vpx_codec_enc_cfg_t cfg;
    vpx_image_t      img;          /* wraps caller planes, no copy        */
    int              w, h, fps;
    int              bitrate_kbps;
    int              have_ctx;
    unsigned int     pts;          /* frame counter, encoder timebase     */
};

RtcmvEnc *rtcmv_enc_new(int w, int h, int fps, int bitrate_bps)
{
    if (w <= 0 || h <= 0 || (w & 1) || (h & 1)) return NULL;
    if (fps <= 0) fps = 30;
    if (bitrate_bps <= 0) bitrate_bps = 600000;

    RtcmvEnc *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    e->w = w; e->h = h; e->fps = fps;
    e->bitrate_kbps = bitrate_bps / 1000;
    if (e->bitrate_kbps < 50) e->bitrate_kbps = 50;

    vpx_codec_enc_cfg_t *cfg = &e->cfg;
    if (RTCMV_VPX_FAILS("config_default") ||
        vpx_codec_enc_config_default(vpx_codec_vp8_cx(), cfg, 0)) {
        RTCMV_ERR("vpx enc_config_default failed");
        free(e);
        return NULL;
    }
    cfg->g_w = (unsigned)w;
    cfg->g_h = (unsigned)h;
    cfg->g_timebase.num = 1;
    cfg->g_timebase.den = fps;
    cfg->rc_target_bitrate = (unsigned)e->bitrate_kbps;
    cfg->rc_end_usage = VPX_CBR;
    cfg->g_pass = VPX_RC_ONE_PASS;
    cfg->g_lag_in_frames = 0;            /* realtime: no lookahead        */
    cfg->rc_min_quantizer = 4;
    cfg->rc_max_quantizer = 56;
    cfg->rc_buf_initial_sz = 500;
    cfg->rc_buf_optimal_sz = 600;
    cfg->rc_buf_sz = 1000;
    cfg->rc_dropframe_thresh = 0;
    cfg->rc_resize_allowed = 0;
    cfg->kf_mode = VPX_KF_AUTO;
    cfg->kf_min_dist = 0;
    cfg->kf_max_dist = 300;              /* ~10 s ceiling; PLI drives most */
    cfg->g_threads = 1;
    cfg->g_error_resilient = VPX_ERROR_RESILIENT_DEFAULT;

    if (vpx_codec_enc_init(&e->ctx, vpx_codec_vp8_cx(), cfg, 0)) {
        RTCMV_ERR("vpx_codec_enc_init: %s", vpx_codec_error(&e->ctx));
        free(e);
        return NULL;
    }
    e->have_ctx = 1;
    /* -8 == "realtime" (fastest); good enough while bringing this up. */
    vpx_codec_control(&e->ctx, VP8E_SET_CPUUSED, -8);
    vpx_codec_control(&e->ctx, VP8E_SET_STATIC_THRESHOLD, 1000);
    vpx_codec_control(&e->ctx, VP8E_SET_NOISE_SENSITIVITY, 0);
    vpx_codec_control(&e->ctx, VP8E_SET_TOKEN_PARTITIONS, 0);

    RTCMV_INFO("vp8 encoder %dx%d @%dfps %dkbps", w, h, fps, e->bitrate_kbps);
    return e;
}

void rtcmv_enc_free(RtcmvEnc *e)
{
    if (!e) return;
    if (e->have_ctx) vpx_codec_destroy(&e->ctx);
    free(e);
}

int rtcmv_enc_set_bitrate(RtcmvEnc *e, int bps)
{
    if (!e || bps < 50000) return -1;
    /* libvpx applies a runtime bitrate change through a whole config: the
     * one it runs with, with only the target changed. Until this was kept,
     * the first REMB of a call (libwebrtc sends one within seconds) put a
     * default-built config in its place, which quietly undid the tuning
     * rtcmv_enc_new set for the rest of the call: rc_max_quantizer 56 ->
     * 63, the rate-control buffers 500/600/1000 ms -> 4000/5000/6000 and
     * error resilience off (vp8_change_config takes those from a changed
     * config; kf_max_dist, also reset to 128, it reads at init only). */
    vpx_codec_enc_cfg_t c = e->cfg;
    c.rc_target_bitrate = (unsigned)(bps / 1000);
    if (RTCMV_VPX_FAILS("config_set") || vpx_codec_enc_config_set(&e->ctx, &c)) {
        RTCMV_WARN("enc_config_set(bitrate): %s", vpx_codec_error(&e->ctx));
        return -1;
    }
    e->cfg = c;
    e->bitrate_kbps = (int)c.rc_target_bitrate;
    return 0;
}

const struct vpx_codec_enc_cfg *rtcmv_enc_cfg(const RtcmvEnc *e)
{
    return e ? &e->cfg : NULL;
}

int rtcmv_enc_last_quantizer(RtcmvEnc *e)
{
    int q = -1;
    if (!e || vpx_codec_control(&e->ctx, VP8E_GET_LAST_QUANTIZER_64, &q)) return -1;
    return q;
}

int rtcmv_enc_is_size(const RtcmvEnc *e, int w, int h)
{
    return e && e->w == w && e->h == h;
}

int rtcmv_enc_bitrate(const RtcmvEnc *e)
{
    return e ? e->bitrate_kbps * 1000 : 0;
}

int rtcmv_enc_frame(RtcmvEnc *e, const uint8_t *y, const uint8_t *u,
                    const uint8_t *v, int w, int h, int force_kf,
                    rtcmv_enc_emit_fn emit, void *ud)
{
    if (!e || !y || !u || !v || !emit) return -1;
    if (w != e->w || h != e->h) {
        RTCMV_WARN("enc_frame: %dx%d != configured %dx%d", w, h, e->w, e->h);
        return -1;
    }

    vpx_image_t img;
    memset(&img, 0, sizeof(img));
    if (RTCMV_VPX_FAILS("img_wrap") ||
        !vpx_img_wrap(&img, VPX_IMG_FMT_I420, (unsigned)w, (unsigned)h, 1,
                      (unsigned char *)y)) {
        return -1;
    }
    img.planes[VPX_PLANE_Y] = (unsigned char *)y;
    img.planes[VPX_PLANE_U] = (unsigned char *)u;
    img.planes[VPX_PLANE_V] = (unsigned char *)v;
    img.stride[VPX_PLANE_Y] = w;
    img.stride[VPX_PLANE_U] = w / 2;
    img.stride[VPX_PLANE_V] = w / 2;

    const vpx_enc_frame_flags_t flags = force_kf ? VPX_EFLAG_FORCE_KF : 0;
    if (RTCMV_VPX_FAILS("encode") ||
        vpx_codec_encode(&e->ctx, &img, e->pts, 1, flags, VPX_DL_REALTIME)) {
        RTCMV_ERR("vpx_codec_encode: %s", vpx_codec_error(&e->ctx));
        return -1;
    }
    e->pts++;

    const vpx_codec_cx_pkt_t *pkt;
    vpx_codec_iter_t it = NULL;
    while ((pkt = vpx_codec_get_cx_data(&e->ctx, &it)) != NULL) {
        if (pkt->kind != VPX_CODEC_CX_FRAME_PKT) continue;
        const int kf = (pkt->data.frame.flags & VPX_FRAME_IS_KEY) ? 1 : 0;
        emit(pkt->data.frame.buf, pkt->data.frame.sz, kf, ud);
    }
    return 0;
}
