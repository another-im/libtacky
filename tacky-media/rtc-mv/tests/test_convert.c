/* Colour conversion -> I420: exact-value checks on tiny frames. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

#define W 4
#define H 4

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);

    uint8_t y[W * H], u[(W / 2) * (H / 2)], v[(W / 2) * (H / 2)];

    /* -- YUYV: [Y0 U Y1 V] per pixel pair ------------------------- */
    {
        uint8_t src[2 * W * H];
        for (int row = 0; row < H; row++)
            for (int p = 0; p < W / 2; p++) {
                uint8_t *s = src + (size_t)row * 2 * W + (size_t)p * 4;
                s[0] = (uint8_t)(10 + row * 16 + p * 2);       /* Y0 */
                s[1] = (uint8_t)(100 + row);                   /* U  */
                s[2] = (uint8_t)(11 + row * 16 + p * 2);       /* Y1 */
                s[3] = (uint8_t)(200 + row);                   /* V  */
            }
        rtcmv_i420_from_yuyv(src, 2 * W, y, u, v, W, H);

        for (int row = 0; row < H; row++)
            for (int x = 0; x < W; x++)
                assert(y[row * W + x] == (uint8_t)(10 + row * 16 + x));

        /* chroma sampled from even rows only */
        for (int row = 0; row < H / 2; row++)
            for (int x = 0; x < W / 2; x++) {
                assert(u[row * (W / 2) + x] == (uint8_t)(100 + row * 2));
                assert(v[row * (W / 2) + x] == (uint8_t)(200 + row * 2));
            }
        printf("YUYV->I420: OK\n");
    }

    /* -- NV12: Y plane then interleaved UV ---------------------------- */
    {
        uint8_t sy[W * H], suv[(W / 2) * (H / 2) * 2];
        for (int i = 0; i < W * H; i++) sy[i] = (uint8_t)(i + 1);
        for (int i = 0; i < (W / 2) * (H / 2); i++) {
            suv[2 * i]     = (uint8_t)(0x30 + i);
            suv[2 * i + 1] = (uint8_t)(0x80 + i);
        }
        rtcmv_i420_from_nv12(sy, W, suv, W, y, u, v, W, H);
        for (int i = 0; i < W * H; i++) assert(y[i] == (uint8_t)(i + 1));
        for (int i = 0; i < (W / 2) * (H / 2); i++) {
            assert(u[i] == (uint8_t)(0x30 + i));
            assert(v[i] == (uint8_t)(0x80 + i));
        }
        printf("NV12->I420: OK\n");
    }

    /* -- YV12: planar, U/V swapped on input ------------------------- */
    {
        uint8_t sy[W * H], su[(W / 2) * (H / 2)], sv[(W / 2) * (H / 2)];
        for (int i = 0; i < W * H; i++) sy[i] = (uint8_t)(i * 3);
        for (int i = 0; i < (W / 2) * (H / 2); i++) { su[i] = (uint8_t)(i);   sv[i] = (uint8_t)(i + 50); }
        rtcmv_i420_from_yv12(sy, W, sv, W / 2, su, W / 2, y, u, v, W, H);
        for (int i = 0; i < W * H; i++) assert(y[i] == (uint8_t)(i * 3));
        for (int i = 0; i < (W / 2) * (H / 2); i++) {
            assert(u[i] == (uint8_t)(i));
            assert(v[i] == (uint8_t)(i + 50));
        }
        printf("YV12->I420: OK\n");
    }

    printf("test_convert: OK\n");
    return 0;
}
