/* One camera for every sender (sharedCapture): a sender opens its camera
 * here, not on the backend, and every sender that asks for the same device
 * at the same size and rate gets a share of one capture. A V4L2 device
 * takes one streaming owner (a second REQBUFS is EBUSY), so with a camera
 * per sender a mesh group call's camera reached the first leg alone.
 *
 * A share looks like any RtcmvCam (its own close/start/stop): the real
 * camera starts with the first share started and stops with the last one
 * stopped, each frame goes to every started share in turn on the capture
 * thread, a camera that fails tells every share, and the camera closes
 * with its last share. A failed camera takes no new shares: the next open
 * of that device is a capture of its own.
 *
 * Locks: g_lock (the registry) orders open, close, start and stop, and is
 * held across the real camera's start, stop (which joins the capture
 * thread) and close; the capture thread never takes it. Each hub's
 * frame_lock guards its share list and started flags against the capture
 * thread, so a share stopped is out of the fan-out when stop returns, as a
 * camera of its own was once its thread was joined. The capture thread
 * marks the hub failed and tells the shares under frame_lock, and a share
 * joins the list, and sets its lost callback, under frame_lock too: a share
 * is in the list before the failure, and told, or sees `failed` and goes
 * to a capture of its own; a callback set after the failure is told at
 * once (each share is told once). A failed hub's real camera closes with
 * the first of its shares closed, so the device (its buffers, the
 * streaming owner) is free for the next open of it, a sender's reopen. */

#include "rtcmv_internal.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct CamHub CamHub;

typedef struct CamShare {
    RtcmvCam         base;       /* first: a share is an RtcmvCam */
    CamHub          *hub;
    int              started;    /* under hub->frame_lock */
    int              told;       /* its lost callback ran; under frame_lock */
    struct CamShare *next;
} CamShare;

struct CamHub {
    char            id[256];
    int             w, h, fps;   /* as asked: the key */
    RtcmvCam       *cam;         /* NULL once a failed one is closed; g_lock */
    int             running;     /* under g_lock */
    atomic_int      failed;      /* stored under frame_lock */
    char            why[128];    /* why it failed; under frame_lock */
    pthread_mutex_t frame_lock;
    CamShare       *shares;
    CamHub         *next;
};

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static CamHub *g_hubs;

/* Capture thread. */
static void hub_frame(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                      int w, int h, int64_t mono_ns, void *ud)
{
    CamHub *hub = ud;
    pthread_mutex_lock(&hub->frame_lock);
    for (CamShare *s = hub->shares; s; s = s->next)
        if (s->started) s->base.cb(y, u, v, w, h, mono_ns, s->base.ud);
    pthread_mutex_unlock(&hub->frame_lock);
}

/* Capture thread, once, as it quits on an error. */
static void hub_lost(void *ud, const char *why)
{
    CamHub *hub = ud;
    pthread_mutex_lock(&hub->frame_lock);
    snprintf(hub->why, sizeof(hub->why), "%s", why ? why : "capture thread quit");
    atomic_store(&hub->failed, 1);
    for (CamShare *s = hub->shares; s; s = s->next) {
        s->told = s->base.lost != NULL;
        rtcmv_cam_fail(&s->base, hub->why);
    }
    pthread_mutex_unlock(&hub->frame_lock);
}

/* rtcmv_cam_on_lost on a share, from its owner's thread: under frame_lock,
 * against hub_lost; a share failed before it had a callback is told now. */
static void share_on_lost(RtcmvCam *base, void (*fn)(void *, const char *), void *ud)
{
    CamShare *s = (CamShare *)base;
    CamHub *hub = s->hub;
    pthread_mutex_lock(&hub->frame_lock);
    base->lost = fn;
    base->lost_ud = ud;
    if (fn && atomic_load(&base->failed) && !s->told) {
        s->told = 1;
        fn(ud, hub->why);
    }
    pthread_mutex_unlock(&hub->frame_lock);
}

static int share_start(RtcmvCam *base)
{
    CamShare *s = (CamShare *)base;
    CamHub *hub = s->hub;
    if (rtcmv_cam_failed(base)) return -1;
    pthread_mutex_lock(&g_lock);
    int rc = 0;
    if (!hub->running) {
        rc = rtcmv_cam_start(hub->cam);
        if (rc == 0) hub->running = 1;
    }
    if (rc == 0) {
        pthread_mutex_lock(&hub->frame_lock);
        s->started = 1;
        pthread_mutex_unlock(&hub->frame_lock);
    }
    pthread_mutex_unlock(&g_lock);
    return rc == 0 ? 0 : -1;
}

/* Under g_lock. */
static void share_stop_locked(CamShare *s)
{
    CamHub *hub = s->hub;
    int others = 0;
    pthread_mutex_lock(&hub->frame_lock);
    s->started = 0;
    for (CamShare *o = hub->shares; o; o = o->next) others += o->started;
    pthread_mutex_unlock(&hub->frame_lock);
    if (!others && hub->running) {
        rtcmv_cam_stop(hub->cam);
        hub->running = 0;
    }
}

static int share_stop(RtcmvCam *base)
{
    pthread_mutex_lock(&g_lock);
    share_stop_locked((CamShare *)base);
    pthread_mutex_unlock(&g_lock);
    return 0;
}

static void share_close(RtcmvCam *base)
{
    CamShare *s = (CamShare *)base;
    CamHub *hub = s->hub;
    pthread_mutex_lock(&g_lock);
    share_stop_locked(s);
    pthread_mutex_lock(&hub->frame_lock);
    for (CamShare **p = &hub->shares; *p; p = &(*p)->next)
        if (*p == s) { *p = s->next; break; }
    const int last = hub->shares == NULL;
    const int failed = atomic_load(&hub->failed);
    pthread_mutex_unlock(&hub->frame_lock);
    if (failed && hub->cam) {
        /* Its capture thread has quit: the device goes now, not with the
         * last share, so a reopen of it is not refused (EBUSY). */
        rtcmv_cam_close(hub->cam);
        hub->cam = NULL;
        hub->running = 0;
    }
    if (last) {
        for (CamHub **p = &g_hubs; *p; p = &(*p)->next)
            if (*p == hub) { *p = hub->next; break; }
        rtcmv_cam_close(hub->cam);
        pthread_mutex_destroy(&hub->frame_lock);
        free(hub);
    }
    pthread_mutex_unlock(&g_lock);
    free(s);
}

RtcmvCam *rtcmv_cam_share_open(const char *device_id, int w, int h, int fps,
                               RtcmvCamFrameFn cb, void *ud)
{
    if (!cb) return NULL;
    const char *id = device_id ? device_id : "";
    if (strlen(id) >= sizeof(((CamHub *)0)->id)) return NULL;
    CamShare *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    pthread_mutex_lock(&g_lock);
    CamHub *hub;
again:
    hub = g_hubs;
    while (hub && (atomic_load(&hub->failed) || strcmp(hub->id, id) != 0 ||
                   hub->w != w || hub->h != h || hub->fps != fps))
        hub = hub->next;
    if (!hub) {
        hub = calloc(1, sizeof(*hub));
        if (!hub) goto fail;
        snprintf(hub->id, sizeof(hub->id), "%s", id);
        hub->w = w; hub->h = h; hub->fps = fps;
        pthread_mutex_init(&hub->frame_lock, NULL);
        hub->cam = rtcmv_cam_open(device_id, w, h, fps, hub_frame, hub);
        if (!hub->cam) {
            pthread_mutex_destroy(&hub->frame_lock);
            free(hub);
            goto fail;
        }
        rtcmv_cam_on_lost(hub->cam, hub_lost, hub);
        hub->next = g_hubs;
        g_hubs = hub;
    } else {
        RTCMV_INFO("camera %s shared", *id ? id : "(default)");
    }
    s->base.close_fn = share_close;
    s->base.start_fn = share_start;
    s->base.stop_fn  = share_stop;
    s->base.on_lost_fn = share_on_lost;
    s->base.w = hub->cam->w; s->base.h = hub->cam->h; s->base.fps = hub->cam->fps;
    s->base.cb = cb; s->base.ud = ud;
    s->hub = hub;
    pthread_mutex_lock(&hub->frame_lock);
    if (atomic_load(&hub->failed)) {
        /* It failed since it was picked: its shares are told already, this
         * one would not be. Another, or one of its own (a hub failed is
         * passed over, so this ends). */
        pthread_mutex_unlock(&hub->frame_lock);
        goto again;
    }
    s->next = hub->shares;
    hub->shares = s;
    pthread_mutex_unlock(&hub->frame_lock);
    pthread_mutex_unlock(&g_lock);
    return &s->base;
fail:
    pthread_mutex_unlock(&g_lock);
    free(s);
    return NULL;
}

int rtcmv_cam_share_count(const RtcmvCam *base)
{
    if (!base || base->close_fn != share_close) return 0;
    const CamHub *hub = ((const CamShare *)base)->hub;
    int n = 0;
    pthread_mutex_lock(&g_lock);
    for (const CamShare *s = hub->shares; s; s = s->next) n++;
    pthread_mutex_unlock(&g_lock);
    return n;
}
