/* V4L2 capture: mmap streaming, YUYV / NV12 / YV12 -> I420. MJPEG-only
 * devices are rejected (no JPEG decoder here yet). */

#include "rtcmv_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <linux/videodev2.h>

#ifdef RTCMV_TESTING
/* See RtcmvV4l2Sys in rtcmv_internal.h: a test swaps in a fake device. */
const RtcmvV4l2Sys *rtcmv_v4l2_sys;
#define V_SYS(fn, real, ...) \
    (rtcmv_v4l2_sys ? rtcmv_v4l2_sys->fn(__VA_ARGS__) : real)
#define V_OPEN(p, f)        V_SYS(open_fn, open(p, f), p, f)
#define V_IOCTL(fd, r, a)   V_SYS(ioctl_fn, ioctl(fd, r, a), fd, r, a)
#define V_MMAP(len, fd, o)  V_SYS(mmap_fn, \
    mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, o), len, fd, (long)(o))
#define V_MUNMAP(p, len)    V_SYS(munmap_fn, munmap(p, len), p, len)
#define V_CLOSE(fd)         V_SYS(close_fn, close(fd), fd)
#else
#define V_OPEN(p, f)        open(p, f)
#define V_IOCTL(fd, r, a)   ioctl(fd, r, a)
#define V_MMAP(len, fd, o)  mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, o)
#define V_MUNMAP(p, len)    munmap(p, len)
#define V_CLOSE(fd)         close(fd)
#endif

#define NBUF 4   /* buffers asked for; the driver may grant fewer (2 at least) */

typedef struct {
    RtcmvCam  base;
    int       fd;
    uint32_t  pixfmt;
    int       bytesperline;
    int       nbuf;             /* buffers the driver granted, <= NBUF */
    void     *bufs[NBUF];
    size_t    lens[NBUF];
    pthread_t th;
    int       running, stop;
    uint8_t  *y, *u, *v;
    int       cw, ch;
} V4l2Cam;

static int xioctl(int fd, unsigned long req, void *arg)
{
    int r;
    do { r = V_IOCTL(fd, req, arg); } while (r == -1 && errno == EINTR);
    return r;
}

/* The bytes a frame of the chosen format takes at this size, with the
 * plane layout read below; a buffer holding fewer (a short frame the
 * driver flagged with a small bytesused, or none at all) is skipped
 * rather than read past. */
static size_t frame_bytes(const V4l2Cam *c)
{
    const size_t w = (size_t)c->base.w, h = (size_t)c->base.h;
    const size_t bpl = (size_t)c->bytesperline;
    switch (c->pixfmt) {
    case V4L2_PIX_FMT_YUYV:   return bpl * h;
    case V4L2_PIX_FMT_NV12:   return bpl * h + bpl * (h / 2);
    case V4L2_PIX_FMT_YUV420:
    case V4L2_PIX_FMT_YVU420: return w * h + 2 * (w / 2) * (h / 2);
    default:                  return 0;
    }
}

static void convert_and_emit(V4l2Cam *c, const uint8_t *src, size_t n)
{
    const int w = c->base.w, h = c->base.h;
    const size_t need = frame_bytes(c);
    if (!need || n < need) {
        RTCMV_DBG("v4l2: short frame, %zu of %zu bytes", n, need);
        return;
    }
    switch (c->pixfmt) {
    case V4L2_PIX_FMT_YUYV:
        rtcmv_i420_from_yuyv(src, c->bytesperline, c->y, c->u, c->v, w, h);
        break;
    case V4L2_PIX_FMT_NV12: {
        const uint8_t *sy = src;
        const uint8_t *suv = src + (size_t)c->bytesperline * h;
        rtcmv_i420_from_nv12(sy, c->bytesperline, suv, c->bytesperline,
                             c->y, c->u, c->v, w, h);
        break;
    }
    case V4L2_PIX_FMT_YUV420: {           /* I420 already - plain copy */
        const uint8_t *sy = src;
        const uint8_t *su = sy + (size_t)w * h;
        const uint8_t *sv = su + (size_t)(w / 2) * (h / 2);
        memcpy(c->y, sy, (size_t)w * h);
        memcpy(c->u, su, (size_t)(w / 2) * (h / 2));
        memcpy(c->v, sv, (size_t)(w / 2) * (h / 2));
        break;
    }
    case V4L2_PIX_FMT_YVU420: {           /* YV12 */
        const uint8_t *sy = src;
        const uint8_t *sv = sy + (size_t)w * h;
        const uint8_t *su = sv + (size_t)(w / 2) * (h / 2);
        rtcmv_i420_from_yv12(sy, w, sv, w / 2, su, w / 2, c->y, c->u, c->v, w, h);
        break;
    }
    default:
        return;
    }
    c->base.cb(c->y, c->u, c->v, w, h, rtcmv_now_ns(), c->base.ud);
}

static void *run(void *arg)
{
    V4l2Cam *c = arg;
    while (!__atomic_load_n(&c->stop, __ATOMIC_ACQUIRE)) {
        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        if (xioctl(c->fd, VIDIOC_DQBUF, &b) == -1) {
            if (errno == EAGAIN) { usleep(2000); continue; }
            /* The device is gone (unplugged: ENODEV) or the driver gave
             * up: no frame will come again. Say so where the sender can
             * see it; running stays set so stop/close join this thread. */
            char why[128];
            snprintf(why, sizeof(why), "VIDIOC_DQBUF: %s", strerror(errno));
            rtcmv_cam_fail(&c->base, why);
            break;
        }
        if (b.index < (unsigned)c->nbuf) {
            /* A driver's bytesused never exceeds the mapping; one that
             * says so is not read past it. */
            size_t n = b.bytesused;
            if (n > c->lens[b.index]) n = c->lens[b.index];
            convert_and_emit(c, c->bufs[b.index], n);
        }
        xioctl(c->fd, VIDIOC_QBUF, &b);
    }
    return NULL;
}

static void v4_close(RtcmvCam *base)
{
    V4l2Cam *c = (V4l2Cam *)base;
    if (c->running) { __atomic_store_n(&c->stop, 1, __ATOMIC_RELEASE); pthread_join(c->th, NULL); }
    if (c->fd >= 0) {
        enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        xioctl(c->fd, VIDIOC_STREAMOFF, &t);
        for (int i = 0; i < c->nbuf; i++)
            if (c->bufs[i] && c->bufs[i] != MAP_FAILED) V_MUNMAP(c->bufs[i], c->lens[i]);
        V_CLOSE(c->fd);
    }
    free(c->y); free(c->u); free(c->v);
    free(c);
}

static int v4_start(RtcmvCam *base)
{
    V4l2Cam *c = (V4l2Cam *)base;
    if (rtcmv_cam_failed(base)) return -1;
    if (c->running) return 0;
    for (int i = 0; i < c->nbuf; i++) {
        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        b.index = i;
        if (xioctl(c->fd, VIDIOC_QBUF, &b) == -1) { RTCMV_ERR("QBUF: %s", strerror(errno)); return -1; }
    }
    enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    if (xioctl(c->fd, VIDIOC_STREAMON, &t) == -1) { RTCMV_ERR("STREAMON: %s", strerror(errno)); return -1; }
    c->stop = 0;
    if (pthread_create(&c->th, NULL, run, c) != 0) return -1;
    c->running = 1;
    return 0;
}

static int v4_stop(RtcmvCam *base)
{
    V4l2Cam *c = (V4l2Cam *)base;
    if (!c->running) return 0;
    __atomic_store_n(&c->stop, 1, __ATOMIC_RELEASE);
    pthread_join(c->th, NULL);
    enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    xioctl(c->fd, VIDIOC_STREAMOFF, &t);
    c->running = 0;
    return 0;
}

RtcmvCam *rtcmv_cam_v4l2_open(const char *id, int w, int h, int fps,
                              RtcmvCamFrameFn cb, void *ud)
{
    char path[64];
    if (id && *id) snprintf(path, sizeof(path), "%s", id);
    else           snprintf(path, sizeof(path), "/dev/video0");
    if (w & 1) w++;
    if (h & 1) h++;

    int fd = V_OPEN(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { RTCMV_ERR("open(%s): %s", path, strerror(errno)); return NULL; }

    struct v4l2_capability cap;
    memset(&cap, 0, sizeof(cap));
    if (xioctl(fd, VIDIOC_QUERYCAP, &cap) == -1 ||
        !(cap.capabilities & V4L2_CAP_VIDEO_CAPTURE) ||
        !(cap.capabilities & V4L2_CAP_STREAMING)) {
        RTCMV_ERR("%s: not a streaming capture device", path);
        V_CLOSE(fd);
        return NULL;
    }

    const uint32_t tries[] = { V4L2_PIX_FMT_YUYV, V4L2_PIX_FMT_NV12,
                               V4L2_PIX_FMT_YUV420, V4L2_PIX_FMT_YVU420 };
    struct v4l2_format fmt;
    uint32_t chosen = 0;
    for (size_t i = 0; i < sizeof(tries) / sizeof(tries[0]); i++) {
        memset(&fmt, 0, sizeof(fmt));
        fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        fmt.fmt.pix.width = (unsigned)w;
        fmt.fmt.pix.height = (unsigned)h;
        fmt.fmt.pix.pixelformat = tries[i];
        fmt.fmt.pix.field = V4L2_FIELD_ANY;
        if (xioctl(fd, VIDIOC_S_FMT, &fmt) == 0 &&
            fmt.fmt.pix.pixelformat == tries[i]) {
            chosen = tries[i];
            break;
        }
    }
    if (!chosen) {
        RTCMV_ERR("%s: no supported pixel format (need YUYV/NV12/I420/YV12)", path);
        V_CLOSE(fd);
        return NULL;
    }
    /* The driver's nearest size may be odd, and everything after this
     * takes an even one: the chroma planes below are (w/2) x (h/2) while
     * the preview reads (w+1)/2 x (h+1)/2 of them, the encoder refuses an
     * odd size, and the plane offsets of the formats read here are the
     * driver's. Such a camera is refused rather than read past. */
    w = (int)fmt.fmt.pix.width;
    h = (int)fmt.fmt.pix.height;
    if (w <= 0 || h <= 0 || (w & 1) || (h & 1)) {
        RTCMV_ERR("%s: driver size %dx%d is not an even one", path, w, h);
        V_CLOSE(fd);
        return NULL;
    }

    struct v4l2_streamparm sp;
    memset(&sp, 0, sizeof(sp));
    sp.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    sp.parm.capture.timeperframe.numerator = 1;
    sp.parm.capture.timeperframe.denominator = (unsigned)fps;
    xioctl(fd, VIDIOC_S_PARM, &sp);

    /* The driver answers with the count it granted, which may be fewer
     * than asked for (two is the least this runs with) or more; only
     * the ones mapped below are queued and dequeued. */
    struct v4l2_requestbuffers rb;
    memset(&rb, 0, sizeof(rb));
    rb.count = NBUF;
    rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    rb.memory = V4L2_MEMORY_MMAP;
    if (xioctl(fd, VIDIOC_REQBUFS, &rb) == -1 || rb.count < 2) {
        RTCMV_ERR("REQBUFS: %s", strerror(errno));
        V_CLOSE(fd);
        return NULL;
    }
    const int nbuf = rb.count < NBUF ? (int)rb.count : NBUF;

    V4l2Cam *c = calloc(1, sizeof(*c));
    if (!c) { V_CLOSE(fd); return NULL; }
    c->base.close_fn = v4_close;
    c->base.start_fn = v4_start;
    c->base.stop_fn  = v4_stop;
    c->base.w = w; c->base.h = h; c->base.fps = fps;
    c->base.cb = cb; c->base.ud = ud;
    c->fd = fd;
    c->pixfmt = chosen;
    c->bytesperline = fmt.fmt.pix.bytesperline ? (int)fmt.fmt.pix.bytesperline
                    : (chosen == V4L2_PIX_FMT_YUYV ? w * 2 : w);
    c->nbuf = nbuf;
    c->cw = w / 2; c->ch = h / 2;
    c->y = malloc((size_t)w * h);
    c->u = malloc((size_t)c->cw * c->ch);
    c->v = malloc((size_t)c->cw * c->ch);
    if (!c->y || !c->u || !c->v) {
        RTCMV_ERR("%s: out of memory for a %dx%d frame", path, w, h);
        v4_close(&c->base);
        return NULL;
    }

    for (int i = 0; i < nbuf; i++) {
        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        b.index = i;
        if (xioctl(fd, VIDIOC_QUERYBUF, &b) == -1) { v4_close(&c->base); return NULL; }
        c->lens[i] = b.length;
        c->bufs[i] = V_MMAP(b.length, fd, b.m.offset);
        if (c->bufs[i] == MAP_FAILED) { v4_close(&c->base); return NULL; }
    }

    RTCMV_INFO("v4l2 %s %dx%d fmt=%.4s bpl=%d buffers=%d", path, w, h,
               (char *)&chosen, c->bytesperline, nbuf);
    return &c->base;
}

int rtcmv_cam_v4l2_enumerate(RtcmvCameraList *out, int *cap)
{
    int added = 0;
    for (int i = 0; i < 16; i++) {
        char path[32];
        snprintf(path, sizeof(path), "/dev/video%d", i);
        int fd = V_OPEN(path, O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        struct v4l2_capability vc;
        memset(&vc, 0, sizeof(vc));
        if (xioctl(fd, VIDIOC_QUERYCAP, &vc) == 0 &&
            (vc.capabilities & V4L2_CAP_VIDEO_CAPTURE) &&
            (vc.capabilities & V4L2_CAP_STREAMING)) {
            rtcmv_cam_list_add(out, cap, (const char *)vc.card, path, 0);
            added++;
        }
        V_CLOSE(fd);
    }
    return added;
}
