/* With RTCMV_CAMERA=test the synthetic backend must enumerate one
 * device and stream I420 frames of the requested geometry. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int      g_frames;
static int      g_w, g_h;
static int64_t  g_last_ns;

static void on_frame(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                     int w, int h, int64_t mono_ns, void *ud)
{
    (void)u; (void)v; (void)ud;
    assert(y);
    g_frames++; g_w = w; g_h = h;
    assert(mono_ns >= g_last_ns);
    g_last_ns = mono_ns;
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);
    setenv("RTCMV_CAMERA", "test", 1);

    RtcmvCameraList l;
    int n = rtcmv_enumerate_cameras(&l);
    printf("enumerated %d camera(s)\n", n);
    assert(n >= 1);
    int saw_test = 0;
    for (int i = 0; i < l.count; i++)
        if (strcmp(l.items[i].id, "test") == 0) saw_test = 1;
    assert(saw_test);
    rtcmv_camera_list_free(&l);

    RtcmvCam *c = rtcmv_cam_open("test", 424, 240, 20, on_frame, NULL);
    assert(c);
    int cw, ch;
    rtcmv_cam_geometry(c, &cw, &ch);
    assert(cw == 424 && ch == 240);

    assert(rtcmv_cam_start(c) == 0);
    usleep(300000);                       /* ~6 frames at 20 fps */
    assert(rtcmv_cam_stop(c) == 0);
    int after_stop = g_frames;
    usleep(120000);
    assert(g_frames == after_stop);       /* stop really stops */

    printf("captured %d frames %dx%d\n", g_frames, g_w, g_h);
    assert(g_frames >= 3);
    assert(g_w == 424 && g_h == 240);

    rtcmv_cam_close(c);
    printf("test_camera_enumerate: OK\n");
    return 0;
}
