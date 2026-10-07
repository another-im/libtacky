/* Synthetic camera: a moving pattern generated on a timer thread at the
 * requested fps. Used by tests and by `-device-id test`. Deterministic
 * enough that a decode round-trip can be checked structurally. */

#include "rtcmv_internal.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    RtcmvCam  base;
    pthread_t th;
    int       running;
    int       stop;
    uint8_t  *y, *u, *v;
    int       cw, ch;
    long      period_ns;
    uint64_t  n;
    uint64_t  unplug_after;   /* "test:unplug=N": frames before it fails */
} TestCam;

static void render(TestCam *c)
{
    const int w = c->base.w, h = c->base.h;
    const uint64_t t = c->n;

    for (int row = 0; row < h; row++) {
        uint8_t *yr = c->y + (size_t)row * w;
        for (int x = 0; x < w; x++) {
            /* diagonal sweep + vertical bars */
            int v = (x + row + (int)(t * 4)) & 0xFF;
            if (((x / 32) + (int)t) & 1) v = (uint8_t)(v ^ 0x80);
            yr[x] = (uint8_t)v;
        }
    }
    for (int row = 0; row < c->ch; row++) {
        uint8_t *ur = c->u + (size_t)row * c->cw;
        uint8_t *vr = c->v + (size_t)row * c->cw;
        for (int x = 0; x < c->cw; x++) {
            ur[x] = (uint8_t)(128 + 64 * ((x + (int)t) & 1 ? 1 : -1));
            vr[x] = (uint8_t)(128 + (row * 3 + (int)t * 2));
        }
    }
    c->n++;
}

static void *run(void *arg)
{
    TestCam *c = arg;
    struct timespec next;
    clock_gettime(CLOCK_MONOTONIC, &next);
    while (!__atomic_load_n(&c->stop, __ATOMIC_ACQUIRE)) {
        if (c->unplug_after && c->n >= c->unplug_after) {
            /* As a V4L2 device's DQBUF failing with ENODEV. */
            rtcmv_cam_fail(&c->base, "the test camera was unplugged");
            break;
        }
        render(c);
        c->base.cb(c->y, c->u, c->v, c->base.w, c->base.h, rtcmv_now_ns(),
                   c->base.ud);
        next.tv_nsec += c->period_ns;
        while (next.tv_nsec >= 1000000000L) { next.tv_nsec -= 1000000000L; next.tv_sec++; }
#if defined(__APPLE__)
        /* Darwin has no clock_nanosleep. Sleeping to an absolute deadline is
           what keeps the frame clock from drifting, so sleep the remaining
           interval measured against now rather than a fixed period. */
        {
            struct timespec now, d;
            clock_gettime(CLOCK_MONOTONIC, &now);
            d.tv_sec  = next.tv_sec  - now.tv_sec;
            d.tv_nsec = next.tv_nsec - now.tv_nsec;
            if (d.tv_nsec < 0) { d.tv_nsec += 1000000000L; d.tv_sec -= 1; }
            if (d.tv_sec >= 0) { nanosleep(&d, NULL); }
        }
#else
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL);
#endif
    }
    return NULL;
}

static void tc_close(RtcmvCam *base)
{
    TestCam *c = (TestCam *)base;
    if (c->running) {
        __atomic_store_n(&c->stop, 1, __ATOMIC_RELEASE);
        pthread_join(c->th, NULL);
    }
    free(c->y); free(c->u); free(c->v);
    free(c);
}

static int tc_start(RtcmvCam *base)
{
    TestCam *c = (TestCam *)base;
    if (rtcmv_cam_failed(base)) return -1;
    if (c->running) return 0;
    c->stop = 0;
    if (pthread_create(&c->th, NULL, run, c) != 0) return -1;
    c->running = 1;
    return 0;
}

static int tc_stop(RtcmvCam *base)
{
    TestCam *c = (TestCam *)base;
    if (!c->running) return 0;
    __atomic_store_n(&c->stop, 1, __ATOMIC_RELEASE);
    pthread_join(c->th, NULL);
    c->running = 0;
    return 0;
}

RtcmvCam *rtcmv_cam_test_open(const char *id, int w, int h, int fps,
                              RtcmvCamFrameFn cb, void *ud)
{
    /* "test:WxH" is a camera whose native size is W x H whatever was
     * asked for, as a driver answers S_FMT with its nearest size: how a
     * suite switches to a camera of another size mid-call. "test:unplug=N"
     * fails after N frames, as a camera unplugged mid-call does. */
    int nw, nh;
    unsigned long long unplug = 0;
    if (id && sscanf(id, "test:%dx%d", &nw, &nh) == 2 && nw > 0 && nh > 0 &&
        nw <= RTCMV_MAX_DIM && nh <= RTCMV_MAX_DIM) {
        w = nw;
        h = nh;
    }
    if (id && sscanf(id, "test:unplug=%llu", &unplug) == 1 && unplug == 0) unplug = 1;
    if (w & 1) w++;
    if (h & 1) h++;
    TestCam *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->base.close_fn = tc_close;
    c->base.start_fn = tc_start;
    c->base.stop_fn  = tc_stop;
    c->base.w = w; c->base.h = h; c->base.fps = fps;
    c->base.cb = cb; c->base.ud = ud;
    c->cw = w / 2; c->ch = h / 2;
    c->period_ns = 1000000000L / fps;
    c->unplug_after = unplug;
    c->y = malloc((size_t)w * h);
    c->u = malloc((size_t)c->cw * c->ch);
    c->v = malloc((size_t)c->cw * c->ch);
    if (!c->y || !c->u || !c->v) { free(c->y); free(c->u); free(c->v); free(c); return NULL; }
    RTCMV_INFO("test camera %dx%d @%dfps", w, h, fps);
    return &c->base;
}

int rtcmv_cam_test_enumerate(RtcmvCameraList *out, int *cap)
{
    const char *e = getenv("RTCMV_CAMERA");
    if (!(e && strcmp(e, "test") == 0)) return 0;
    rtcmv_cam_list_add(out, cap, "Test pattern", "test", 0);
    return 1;
}
