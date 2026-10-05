/* VP8 decode via libvpx. */

#include "rtcmv_internal.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <vpx/vpx_decoder.h>
#include <vpx/vp8dx.h>

/* Consecutive decode failures before we tear the codec down and reinit.
 * A run of losses can leave the VP8 decoder in a state a later keyframe
 * won't clear; a fresh context does. */
#define RTCMV_DEC_RESET_AFTER 12

struct RtcmvDec {
    vpx_codec_ctx_t ctx;
    int             have_ctx;   /* 0 between a reset's destroy and a re-init that worked */
    int             consec_fail;
    RtcmvDecStats   stats;

    /* Tight-plane repack of the decoded image, grown to the largest frame
     * seen (at most RTCMV_DEC_MAX_WIDTH x RTCMV_DEC_MAX_HEIGHT x 1.5) and
     * released with the decoder. This was a _Thread_local that nothing
     * freed: the decode thread exits at detach, so every receiver leaked
     * its peak buffer for the life of the process. */
    uint8_t        *repack;
    size_t          repack_cap;
};

void rtcmv_dec_stats(const RtcmvDec *d, RtcmvDecStats *out)
{
    if (d && out) *out = d->stats;
}

/* Test seam: while > 0, each dec_init_ctx fails (and counts one down),
 * as vpx_codec_dec_init does out of memory. Nothing but a test sets it. */
int rtcmv_dec_fail_init_for_test;

static int dec_init_ctx(RtcmvDec *d)
{
    vpx_codec_dec_cfg_t cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.threads = 1;
    if (rtcmv_dec_fail_init_for_test > 0) {
        rtcmv_dec_fail_init_for_test--;
        RTCMV_ERR("vpx_codec_dec_init: failed for the test");
        return -1;
    }
    if (RTCMV_VPX_FAILS("dec_init") ||
        vpx_codec_dec_init(&d->ctx, vpx_codec_vp8_dx(), &cfg, 0)) {
        RTCMV_ERR("vpx_codec_dec_init: %s", vpx_codec_error(&d->ctx));
        return -1;
    }
    d->have_ctx = 1;
    return 0;
}

RtcmvDec *rtcmv_dec_new(void)
{
    RtcmvDec *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    if (dec_init_ctx(d) != 0) { free(d); return NULL; }
    return d;
}

void rtcmv_dec_free(RtcmvDec *d)
{
    if (!d) return;
    if (d->have_ctx) vpx_codec_destroy(&d->ctx);
    free(d->repack);
    free(d);
}

/* A keyframe carries its dimensions in the clear (RFC 6386 sec. 9.1), so
 * they can be checked before libvpx allocates for them. Interframes and
 * anything too short to carry the header are left to the decoder, which
 * fails them on its own terms; the cap only guards the one path that
 * sizes allocations from peer-supplied numbers. Returns 1 to refuse. */
static int keyframe_too_large(const uint8_t *data, size_t len)
{
    vpx_codec_stream_info_t si;
    memset(&si, 0, sizeof(si));
    si.sz = sizeof(si);
    if (len > UINT32_MAX) return 1;
    if (vpx_codec_peek_stream_info(vpx_codec_vp8_dx(), data,
                                   (unsigned int)len, &si) != VPX_CODEC_OK)
        return 0;
    if (!si.is_kf) return 0;
    return si.w > RTCMV_DEC_MAX_WIDTH || si.h > RTCMV_DEC_MAX_HEIGHT;
}

int rtcmv_dec_frame(RtcmvDec *d, const uint8_t *data, size_t len,
                    rtcmv_dec_emit_fn emit, void *ud)
{
    if (!d || !data || len == 0 || !emit) return -1;

    if (keyframe_too_large(data, len)) {
        RTCMV_WARN("refusing keyframe over %dx%d (len=%zu)",
                   RTCMV_DEC_MAX_WIDTH, RTCMV_DEC_MAX_HEIGHT, len);
        d->stats.frames_refused++;
        d->stats.frames_failed++;
        /* The codec was never touched, so this is not a wedge to reset
         * out of; the caller's keyframe gate handles the stream. */
        return -1;
    }

    /* A reset whose re-init failed left no decoder: try again now. Until
     * this did, every later frame was fed to the destroyed context and
     * failed, and the reset branch below - guarded on have_ctx - never
     * ran again, so the receiver stayed blind for the rest of the call. */
    if (!d->have_ctx) {
        if (dec_init_ctx(d) != 0) {
            d->stats.frames_failed++;
            return -1;
        }
        d->stats.resets++;
    }

    if (vpx_codec_decode(&d->ctx, data, (unsigned int)len, NULL, 0)) {
        RTCMV_DBG("vpx_codec_decode: %s", vpx_codec_error(&d->ctx));
        d->stats.frames_failed++;
        if (++d->consec_fail >= RTCMV_DEC_RESET_AFTER) {
            RTCMV_WARN("%d consecutive decode failures - resetting VP8 decoder",
                       d->consec_fail);
            vpx_codec_destroy(&d->ctx);
            d->have_ctx = 0;
            if (dec_init_ctx(d) == 0) d->stats.resets++;
            d->consec_fail = 0;
        }
        return -1;
    }
    d->consec_fail = 0;

    vpx_codec_iter_t it = NULL;
    vpx_image_t *img;
    int got = 0;
    while ((img = vpx_codec_get_frame(&d->ctx, &it)) != NULL) {
        if (img->fmt != VPX_IMG_FMT_I420) {
            RTCMV_WARN("decoder produced fmt %d, expected I420", img->fmt);
            continue;
        }
        const int w = (int)img->d_w, h = (int)img->d_h;
        const int cw = (w + 1) / 2, ch = (h + 1) / 2;

        /* Repack to tight planes for the ring. */
        const size_t need = (size_t)w * h + 2 * (size_t)cw * ch;
        if (need > d->repack_cap) {
            uint8_t *nb = realloc(d->repack, need);
            if (!nb) return -1;
            d->repack = nb; d->repack_cap = need;
        }
        uint8_t *buf = d->repack;
        uint8_t *y = buf, *u = buf + (size_t)w * h, *v = u + (size_t)cw * ch;
        for (int r = 0; r < h; r++)
            memcpy(y + (size_t)r * w,
                   img->planes[VPX_PLANE_Y] + (size_t)r * img->stride[VPX_PLANE_Y], w);
        for (int r = 0; r < ch; r++)
            memcpy(u + (size_t)r * cw,
                   img->planes[VPX_PLANE_U] + (size_t)r * img->stride[VPX_PLANE_U], cw);
        for (int r = 0; r < ch; r++)
            memcpy(v + (size_t)r * cw,
                   img->planes[VPX_PLANE_V] + (size_t)r * img->stride[VPX_PLANE_V], cw);

        emit(y, u, v, w, h, ud);
        got = 1;
    }
    if (got) d->stats.frames_ok++;
    return got ? 0 : -1;
}
