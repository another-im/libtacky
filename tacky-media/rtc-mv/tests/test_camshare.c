/* One camera for every sender (rtcmv_camshare.c), on the synthetic camera:
 *
 *   - two opens of one device at one size share one capture, and both
 *     shares get its frames;
 *   - a share stopped gets no more, the other goes on; one closed leaves
 *     the other's frames coming; the last closed ends the capture, and the
 *     next open is a capture of its own;
 *   - another device, or another size, is a capture of its own;
 *   - a camera that fails tells every share, and a new open after it is
 *     a new capture, not a share of the failed one;
 *   - a share whose lost callback is set after the camera failed is told
 *     then, once; one opened and told while another share's capture runs
 *     is told when it fails (both under ThreadSanitizer in make test-tsan);
 *   - two senders on one camera (the mesh call's legs) both start. */

#include "rtcmv.h"
#include "rtcmv_internal.h"

#include <assert.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static atomic_int g_frames[4];
static atomic_int g_lost[4];

static void on_frame(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                     int w, int h, int64_t ns, void *ud)
{
    (void)y; (void)u; (void)v; (void)ns;
    assert(w > 0 && h > 0);
    atomic_fetch_add(&g_frames[(intptr_t)ud], 1);
}

static void on_lost(void *ud, const char *why)
{
    (void)why;
    atomic_fetch_add(&g_lost[(intptr_t)ud], 1);
}

static int wait_frames(int i, int n)
{
    for (int k = 0; k < 300; k++) {
        if (atomic_load(&g_frames[i]) >= n) return 1;
        usleep(10000);
    }
    return 0;
}

static void reset(void)
{
    for (int i = 0; i < 4; i++) { atomic_store(&g_frames[i], 0); atomic_store(&g_lost[i], 0); }
}

int main(void)
{
    /* Two shares of one capture. */
    RtcmvCam *a = rtcmv_cam_share_open("test", 320, 240, 30, on_frame, (void *)0);
    RtcmvCam *b = rtcmv_cam_share_open("test", 320, 240, 30, on_frame, (void *)1);
    assert(a && b && a != b);
    assert(rtcmv_cam_share_count(a) == 2 && rtcmv_cam_share_count(b) == 2);
    int w = 0, h = 0;
    rtcmv_cam_geometry(b, &w, &h);
    assert(w == 320 && h == 240);
    assert(rtcmv_cam_start(a) == 0);
    assert(wait_frames(0, 3));
    assert(atomic_load(&g_frames[1]) == 0);            /* b not started yet */
    assert(rtcmv_cam_start(b) == 0);
    assert(rtcmv_cam_start(b) == 0);                   /* again: a no-op */
    assert(wait_frames(1, 3));
    printf("two shares of one capture both get frames\n");

    /* b stopped: no more for b, a goes on. */
    assert(rtcmv_cam_stop(b) == 0);
    int fb = atomic_load(&g_frames[1]), fa = atomic_load(&g_frames[0]);
    assert(wait_frames(0, fa + 3));
    assert(atomic_load(&g_frames[1]) == fb);
    printf("a share stopped gets none, the other goes on\n");

    /* a closed: b, started again, still gets frames. */
    assert(rtcmv_cam_start(b) == 0);
    rtcmv_cam_close(a);
    assert(rtcmv_cam_share_count(b) == 1);
    fb = atomic_load(&g_frames[1]);
    assert(wait_frames(1, fb + 3));
    rtcmv_cam_close(b);
    printf("one share closed leaves the other's frames coming\n");

    /* The last closed: the next open is a capture of its own. */
    RtcmvCam *c = rtcmv_cam_share_open("test", 320, 240, 30, on_frame, (void *)2);
    assert(c && rtcmv_cam_share_count(c) == 1);
    /* Another size, another device: their own captures. */
    RtcmvCam *d = rtcmv_cam_share_open("test", 160, 120, 30, on_frame, (void *)3);
    RtcmvCam *e = rtcmv_cam_share_open("test:640x360", 320, 240, 30, on_frame, (void *)3);
    assert(d && e && rtcmv_cam_share_count(c) == 1 && rtcmv_cam_share_count(d) == 1
           && rtcmv_cam_share_count(e) == 1);
    rtcmv_cam_geometry(e, &w, &h);
    assert(w == 640 && h == 360);
    rtcmv_cam_close(c);
    rtcmv_cam_close(d);
    rtcmv_cam_close(e);
    printf("another size or device is its own capture\n");

    /* A camera that fails tells every share. */
    reset();
    a = rtcmv_cam_share_open("test:unplug=5", 320, 240, 30, on_frame, (void *)0);
    b = rtcmv_cam_share_open("test:unplug=5", 320, 240, 30, on_frame, (void *)1);
    rtcmv_cam_on_lost(a, on_lost, (void *)0);
    rtcmv_cam_on_lost(b, on_lost, (void *)1);
    assert(rtcmv_cam_share_count(a) == 2);
    assert(rtcmv_cam_start(a) == 0 && rtcmv_cam_start(b) == 0);
    for (int k = 0; k < 300 && !(atomic_load(&g_lost[0]) && atomic_load(&g_lost[1])); k++)
        usleep(10000);
    assert(atomic_load(&g_lost[0]) == 1 && atomic_load(&g_lost[1]) == 1);
    assert(rtcmv_cam_failed(a) && rtcmv_cam_failed(b));
    assert(rtcmv_cam_start(b) == -1);
    c = rtcmv_cam_share_open("test:unplug=5", 320, 240, 30, on_frame, (void *)2);
    assert(c && rtcmv_cam_share_count(c) == 1 && !rtcmv_cam_failed(c));
    rtcmv_cam_close(a);
    rtcmv_cam_close(b);
    rtcmv_cam_close(c);
    printf("a failed camera tells every share; a new open is a new capture\n");

    /* A share failed before it had a lost callback is told when it gets
     * one, and once: the failure is not lost on it. */
    reset();
    a = rtcmv_cam_share_open("test:unplug=3", 320, 240, 30, on_frame, (void *)0);
    b = rtcmv_cam_share_open("test:unplug=3", 320, 240, 30, on_frame, (void *)1);
    rtcmv_cam_on_lost(a, on_lost, (void *)0);
    assert(rtcmv_cam_start(a) == 0);
    for (int k = 0; k < 300 && !atomic_load(&g_lost[0]); k++) usleep(10000);
    assert(atomic_load(&g_lost[0]) == 1 && rtcmv_cam_failed(b));
    assert(atomic_load(&g_lost[1]) == 0);
    rtcmv_cam_on_lost(b, on_lost, (void *)1);
    assert(atomic_load(&g_lost[1]) == 1);
    rtcmv_cam_on_lost(b, on_lost, (void *)1);         /* again: told once */
    rtcmv_cam_on_lost(a, on_lost, (void *)0);
    assert(atomic_load(&g_lost[0]) == 1 && atomic_load(&g_lost[1]) == 1);
    rtcmv_cam_close(a);
    rtcmv_cam_close(b);
    printf("a share failed before its callback is told once it has one\n");

    /* A share joins a capture already running, and its callback is set from
     * this thread while the capture thread delivers (the sender's open):
     * both are told when it fails. */
    reset();
    a = rtcmv_cam_share_open("test:unplug=20", 320, 240, 30, on_frame, (void *)0);
    rtcmv_cam_on_lost(a, on_lost, (void *)0);
    assert(rtcmv_cam_start(a) == 0);
    assert(wait_frames(0, 2));
    b = rtcmv_cam_share_open("test:unplug=20", 320, 240, 30, on_frame, (void *)1);
    rtcmv_cam_on_lost(b, on_lost, (void *)1);
    if (rtcmv_cam_share_count(b) == 2) assert(rtcmv_cam_start(b) == 0 || rtcmv_cam_failed(b));
    else assert(rtcmv_cam_start(b) == 0);           /* a failed in between */
    for (int k = 0; k < 300 && !(atomic_load(&g_lost[0]) && atomic_load(&g_lost[1])); k++)
        usleep(10000);
    assert(atomic_load(&g_lost[0]) == 1 && atomic_load(&g_lost[1]) == 1);
    rtcmv_cam_close(a);
    rtcmv_cam_close(b);
    printf("a share joined mid-capture is told when it fails\n");

    /* Never opens: no share. */
    assert(rtcmv_cam_share_open("test", 320, 240, 30, NULL, NULL) == NULL);
    printf("ok\n");
    return 0;
}
