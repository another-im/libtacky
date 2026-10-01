/* Camera pixel formats -> tightly packed I420. Scalar; correctness
 * first. A camera backend picks the closest native format and calls the
 * matching converter before handing frames to the encoder / preview. */

#include "rtcmv_internal.h"

#include <string.h>

/* YUYV422 (a.k.a. YUY2): [Y0 U Y1 V] per 2 px, one row = 2*w bytes.
 * Chroma is 4:2:2 -> vertically subsample by dropping odd rows. */
void rtcmv_i420_from_yuyv(const uint8_t *src, int src_stride,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h)
{
    if (src_stride <= 0) src_stride = 2 * w;
    const int cw = w / 2, ch = h / 2;

    for (int row = 0; row < h; row++) {
        const uint8_t *s = src + (size_t)row * src_stride;
        uint8_t *yd = y + (size_t)row * w;
        for (int x = 0; x < w; x += 2) {
            yd[x]     = s[0];
            yd[x + 1] = s[2];
            s += 4;
        }
    }
    for (int row = 0; row < ch; row++) {
        const uint8_t *s = src + (size_t)(row * 2) * src_stride;
        uint8_t *ud = u + (size_t)row * cw;
        uint8_t *vd = v + (size_t)row * cw;
        for (int x = 0; x < cw; x++) {
            ud[x] = s[1];
            vd[x] = s[3];
            s += 4;
        }
    }
}

/* NV12: full-res Y plane, then interleaved [U V] at 4:2:0. */
void rtcmv_i420_from_nv12(const uint8_t *sy, int sy_stride,
                          const uint8_t *suv, int suv_stride,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h)
{
    if (sy_stride <= 0)  sy_stride = w;
    if (suv_stride <= 0) suv_stride = w;
    const int cw = w / 2, ch = h / 2;

    for (int row = 0; row < h; row++)
        memcpy(y + (size_t)row * w, sy + (size_t)row * sy_stride, (size_t)w);

    for (int row = 0; row < ch; row++) {
        const uint8_t *s = suv + (size_t)row * suv_stride;
        uint8_t *ud = u + (size_t)row * cw;
        uint8_t *vd = v + (size_t)row * cw;
        for (int x = 0; x < cw; x++) {
            ud[x] = s[2 * x];
            vd[x] = s[2 * x + 1];
        }
    }
}

/* YV12 planar -> I420: identical layout, U and V planes swapped. */
void rtcmv_i420_from_yv12(const uint8_t *src_y, int sys,
                          const uint8_t *src_v, int svs,
                          const uint8_t *src_u, int sus,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h)
{
    if (sys <= 0) sys = w;
    if (svs <= 0) svs = w / 2;
    if (sus <= 0) sus = w / 2;
    const int cw = w / 2, ch = h / 2;

    for (int row = 0; row < h; row++)
        memcpy(y + (size_t)row * w, src_y + (size_t)row * sys, (size_t)w);
    for (int row = 0; row < ch; row++)
        memcpy(u + (size_t)row * cw, src_u + (size_t)row * sus, (size_t)cw);
    for (int row = 0; row < ch; row++)
        memcpy(v + (size_t)row * cw, src_v + (size_t)row * svs, (size_t)cw);
}
