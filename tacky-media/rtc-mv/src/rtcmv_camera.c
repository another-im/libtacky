/* Camera dispatcher + shared helpers. Picks a backend from the
 * device_id / RTCMV_CAMERA env and forwards through a tiny vtable the
 * backends fill in (see rtcmv_cam_base in rtcmv_internal.h consumers). */

#include "rtcmv_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

int64_t rtcmv_now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int want_test(const char *id)
{
    if (id && (strcmp(id, "test") == 0 || strncmp(id, "test:", 5) == 0)) return 1;
    const char *e = getenv("RTCMV_CAMERA");
    return e && strcmp(e, "test") == 0;
}

RtcmvCam *rtcmv_cam_open(const char *device_id, int w, int h, int fps,
                         RtcmvCamFrameFn cb, void *ud)
{
    if (!cb) return NULL;
    if (w <= 0) w = 640;
    if (h <= 0) h = 480;
    if (fps <= 0) fps = 30;

    if (want_test(device_id))
        return rtcmv_cam_test_open(device_id, w, h, fps, cb, ud);

#if defined(__linux__) && !defined(__ANDROID__)
    return rtcmv_cam_v4l2_open(device_id, w, h, fps, cb, ud);
#else
    RTCMV_ERR("no camera backend for this platform yet");
    return NULL;
#endif
}

void rtcmv_cam_close(RtcmvCam *c)     { if (c && c->close_fn) c->close_fn(c); }
int  rtcmv_cam_start(RtcmvCam *c)     { return (c && c->start_fn) ? c->start_fn(c) : -1; }
int  rtcmv_cam_stop(RtcmvCam *c)      { return (c && c->stop_fn)  ? c->stop_fn(c)  : -1; }
int  rtcmv_cam_failed(const RtcmvCam *c) { return c ? atomic_load(&c->failed) : 0; }

void rtcmv_cam_fail(RtcmvCam *c, const char *why)
{
    if (!c) return;
    if (!atomic_exchange(&c->failed, 1)) {
        RTCMV_ERR("camera stopped delivering frames: %s (reopen it)",
                  why ? why : "capture thread quit");
        if (c->lost) c->lost(c->lost_ud, why ? why : "capture thread quit");
    }
}

void rtcmv_cam_on_lost(RtcmvCam *c, void (*fn)(void *ud, const char *why), void *ud)
{
    if (!c) return;
    if (c->on_lost_fn) { c->on_lost_fn(c, fn, ud); return; }
    c->lost = fn;
    c->lost_ud = ud;
}

void rtcmv_cam_geometry(RtcmvCam *c, int *w, int *h)
{
    if (!c) { if (w) *w = 0; if (h) *h = 0; return; }
    if (w) *w = c->w;
    if (h) *h = c->h;
}

/* ---- public enumerate ------------------------------------------------ */

int rtcmv_enumerate_cameras(RtcmvCameraList *out)
{
    if (!out) return -1;
    memset(out, 0, sizeof(*out));
    int cap = 0;

    rtcmv_cam_test_enumerate(out, &cap);
#if defined(__linux__) && !defined(__ANDROID__)
    rtcmv_cam_v4l2_enumerate(out, &cap);
#endif
    return out->count;
}

void rtcmv_camera_list_free(RtcmvCameraList *l)
{
    if (!l || !l->items) return;
    for (int i = 0; i < l->count; i++) free((void *)l->items[i].id);
    free(l->items);
    l->items = NULL;
    l->count = 0;
}

/* Shared helper for backends: append one entry, growing items[]. */
void rtcmv_cam_list_add(RtcmvCameraList *l, int *cap,
                        const char *name, const char *id, int facing)
{
    if (l->count >= *cap) {
        int nc = *cap ? *cap * 2 : 4;
        RtcmvCamera *ni = realloc(l->items, (size_t)nc * sizeof(*ni));
        if (!ni) return;
        l->items = ni;
        *cap = nc;
    }
    RtcmvCamera *e = &l->items[l->count];
    memset(e, 0, sizeof(*e));
    snprintf(e->name, sizeof(e->name), "%s", name ? name : "camera");
    e->id = id ? strdup(id) : strdup("");
    e->facing = facing;
    l->count++;
}
