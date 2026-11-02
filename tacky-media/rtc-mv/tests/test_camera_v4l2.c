/* The V4L2 capture backend against a fake device (RtcmvV4l2Sys, only in a
 * build configured with RTCMV_TESTING=ON): every pixel format it reads,
 * canned frames played back through the mmap ring, and what a driver can
 * answer instead - a busy or absent device, a node that is not a capture
 * device, EINVAL for every format asked, an odd or absurd size, too few
 * buffers, a
 * failing QUERYBUF / mmap / QBUF / STREAMON, a short or oversized frame, a
 * buffer index past the ring, EINTR and EAGAIN, and the device vanishing
 * (ENODEV) under the capture thread. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include <linux/videodev2.h>

/* ---- the fake device ------------------------------------------------- */

#define FAKE_FD   100
#define MAXBUF    8

typedef struct { int err; unsigned index; unsigned bytesused; unsigned flags; } Step;

static struct {
    int       open_errno;          /* open fails with this                  */
    int       querycap_errno;      /* QUERYCAP fails with this              */
    uint32_t  caps;                /* capabilities QUERYCAP answers         */
    uint32_t  accept;              /* the one format S_FMT takes (0: none)  */
    uint32_t  substitute;          /* answered for a format it does not take
                                      (0: EINVAL instead)                   */
    int       drv_w, drv_h;        /* size S_FMT answers (0: as asked)      */
    unsigned  bpl;                 /* bytesperline it answers               */
    int       reqbufs_errno;
    unsigned  grant;               /* buffers REQBUFS grants                */
    int       querybuf_fail_at;    /* index QUERYBUF fails at (-1: never)   */
    int       mmap_fail_at;
    int       qbuf_errno;          /* QBUF fails (in start) with this       */
    int       qbuf_fail_from;      /* QBUFs from this many on fail (0: none) */
    char      opened[8192];        /* the path open was given               */
    int       streamon_errno;
    size_t    buflen;              /* each buffer's length                  */
    const Step *script;            /* DQBUF answers, then EAGAIN forever    */
    int       nscript;
    /* observed */
    int       pos;
    int       opens, closes, mapped, unmapped, streamons, streamoffs, qbufs;
    int       intr_left;           /* EINTRs answered before the script     */
    uint8_t  *bufs[MAXBUF];
    void    (*fill)(uint8_t *buf, size_t len);
} F;

static pthread_mutex_t F_lock = PTHREAD_MUTEX_INITIALIZER;

static void fake_reset(void)
{
    for (int i = 0; i < MAXBUF; i++) free(F.bufs[i]);
    memset(&F, 0, sizeof(F));
    F.caps = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING;
    F.accept = V4L2_PIX_FMT_YUYV;
    F.grant = 4;
    F.querybuf_fail_at = -1;
    F.mmap_fail_at = -1;
    F.buflen = 1 << 20;
}

static int fake_open(const char *path, int flags)
{
    (void)flags;
    assert(path);
    if (F.open_errno) { errno = F.open_errno; return -1; }
    snprintf(F.opened, sizeof(F.opened), "%s", path);
    F.opens++;
    return FAKE_FD;
}

static int fake_close(int fd)
{
    assert(fd == FAKE_FD);
    F.closes++;
    return 0;
}

static void *fake_mmap(size_t len, int fd, long off)
{
    assert(fd == FAKE_FD);
    int i = (int)(off / (long)F.buflen);
    assert(i >= 0 && i < MAXBUF);
    if (i == F.mmap_fail_at) { errno = ENOMEM; return MAP_FAILED; }
    F.bufs[i] = calloc(1, len);
    if (F.fill) F.fill(F.bufs[i], len);
    F.mapped++;
    return F.bufs[i];
}

static int fake_munmap(void *p, size_t len)
{
    (void)len;
    for (int i = 0; i < MAXBUF; i++)
        if (F.bufs[i] == p) { free(p); F.bufs[i] = NULL; F.unmapped++; return 0; }
    assert(!"munmap of a buffer never mapped");
    return -1;
}

static int fail(int e) { errno = e; return -1; }

static int fake_ioctl(int fd, unsigned long req, void *arg)
{
    assert(fd == FAKE_FD);
    switch (req) {
    case VIDIOC_QUERYCAP: {
        if (F.querycap_errno) return fail(F.querycap_errno);
        struct v4l2_capability *c = arg;
        snprintf((char *)c->card, sizeof(c->card), "Fake Cam");
        c->capabilities = F.caps;
        return 0;
    }
    case VIDIOC_S_FMT: {
        struct v4l2_format *f = arg;
        assert(f->type == V4L2_BUF_TYPE_VIDEO_CAPTURE);
        if (f->fmt.pix.pixelformat != F.accept) {
            if (!F.substitute) return fail(EINVAL);
            f->fmt.pix.pixelformat = F.substitute;   /* "MJPEG, take it" */
            return 0;
        }
        if (F.drv_w) f->fmt.pix.width = (unsigned)F.drv_w;
        if (F.drv_h) f->fmt.pix.height = (unsigned)F.drv_h;
        f->fmt.pix.bytesperline = F.bpl;
        return 0;
    }
    case VIDIOC_S_PARM:
        return 0;
    case VIDIOC_REQBUFS: {
        if (F.reqbufs_errno) return fail(F.reqbufs_errno);
        struct v4l2_requestbuffers *rb = arg;
        assert(rb->count == 4);
        rb->count = F.grant;
        return 0;
    }
    case VIDIOC_QUERYBUF: {
        struct v4l2_buffer *b = arg;
        if ((int)b->index == F.querybuf_fail_at) return fail(EINVAL);
        b->length = (unsigned)F.buflen;
        b->m.offset = (unsigned)(b->index * F.buflen);
        return 0;
    }
    case VIDIOC_QBUF: {
        pthread_mutex_lock(&F_lock);
        const int n = ++F.qbufs;
        pthread_mutex_unlock(&F_lock);
        if (F.qbuf_errno) return fail(F.qbuf_errno);
        if (F.qbuf_fail_from && n >= F.qbuf_fail_from) return fail(EINVAL);
        return 0;
    }
    case VIDIOC_STREAMON:
        if (F.streamon_errno) return fail(F.streamon_errno);
        F.streamons++;
        return 0;
    case VIDIOC_STREAMOFF:
        F.streamoffs++;
        return 0;
    case VIDIOC_DQBUF: {
        struct v4l2_buffer *b = arg;
        pthread_mutex_lock(&F_lock);
        int r = 0;
        if (F.intr_left > 0) { F.intr_left--; r = fail(EINTR); }
        else if (F.pos >= F.nscript) r = fail(EAGAIN);
        else {
            const Step *s = &F.script[F.pos++];
            if (s->err) r = fail(s->err);
            else { b->index = s->index; b->bytesused = s->bytesused; b->flags = s->flags; }
        }
        pthread_mutex_unlock(&F_lock);
        return r;
    }
    default:
        return fail(ENOTTY);
    }
}

static const RtcmvV4l2Sys fake_sys = {
    fake_open, fake_ioctl, fake_mmap, fake_munmap, fake_close
};

/* ---- canned frames --------------------------------------------------- */

enum { YV = 0x50, UV = 0x60, VV = 0x70 };

/* The test sizes (64x48, bytesperline as the driver says) are all well
 * inside one 1 MiB buffer; each fill writes a constant picture so every
 * converter's output is Y=0x50 U=0x60 V=0x70 everywhere. */
static int g_fill_w = 64, g_fill_h = 48, g_fill_bpl;

static void fill_yuyv(uint8_t *p, size_t len)
{
    (void)len;
    for (int r = 0; r < g_fill_h; r++)
        for (int x = 0; x < g_fill_w / 2; x++) {
            uint8_t *q = p + (size_t)r * g_fill_bpl + 4 * x;
            q[0] = YV; q[1] = UV; q[2] = YV; q[3] = VV;
        }
}

static void fill_nv12(uint8_t *p, size_t len)
{
    (void)len;
    for (int r = 0; r < g_fill_h; r++) memset(p + (size_t)r * g_fill_bpl, YV, (size_t)g_fill_w);
    uint8_t *uv = p + (size_t)g_fill_bpl * g_fill_h;
    for (int r = 0; r < g_fill_h / 2; r++)
        for (int x = 0; x < g_fill_w / 2; x++) {
            uv[(size_t)r * g_fill_bpl + 2 * x] = UV;
            uv[(size_t)r * g_fill_bpl + 2 * x + 1] = VV;
        }
}

/* At the driver's stride (its padding 0xEE): luma rows of g_fill_bpl,
 * chroma rows of half that, as V4L2 lays the planar formats out. */
static void fill_planar(uint8_t *p, int u_first)
{
    const size_t bpl = (size_t)g_fill_bpl, cbpl = bpl / 2;
    const size_t cw = (size_t)g_fill_w / 2, ch = (size_t)g_fill_h / 2;
    memset(p, 0xEE, bpl * g_fill_h + 2 * cbpl * ch);
    for (int r = 0; r < g_fill_h; r++) memset(p + r * bpl, YV, (size_t)g_fill_w);
    uint8_t *c1 = p + bpl * g_fill_h, *c2 = c1 + cbpl * ch;
    for (size_t r = 0; r < ch; r++) {
        memset(c1 + r * cbpl, u_first ? UV : VV, cw);
        memset(c2 + r * cbpl, u_first ? VV : UV, cw);
    }
}
static void fill_i420(uint8_t *p, size_t len) { (void)len; fill_planar(p, 1); }
static void fill_yv12(uint8_t *p, size_t len) { (void)len; fill_planar(p, 0); }

/* ---- the frame sink -------------------------------------------------- */

static atomic_int g_frames;
static atomic_int g_bad;
static int g_want_w, g_want_h;

static void on_frame(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                     int w, int h, int64_t mono_ns, void *ud)
{
    assert(ud == &g_frames);
    assert(mono_ns > 0);
    if (w != g_want_w || h != g_want_h) atomic_fetch_add(&g_bad, 1);
    for (int i = 0; i < w * h; i++) if (y[i] != YV) { atomic_fetch_add(&g_bad, 1); break; }
    for (int i = 0; i < (w / 2) * (h / 2); i++)
        if (u[i] != UV || v[i] != VV) { atomic_fetch_add(&g_bad, 1); break; }
    atomic_fetch_add(&g_frames, 1);
}

static void wait_until(int (*cond)(void), const char *what)
{
    for (int i = 0; i < 2000; i++) {          /* 4 s */
        if (cond()) return;
        usleep(2000);
    }
    fprintf(stderr, "timed out waiting for %s\n", what);
    abort();
}

static int script_done(void)
{
    pthread_mutex_lock(&F_lock);
    int d = F.pos >= F.nscript;
    pthread_mutex_unlock(&F_lock);
    return d;
}

static RtcmvCam *open_cam(const char *id, int w, int h)
{
    return rtcmv_cam_v4l2_open(id, w, h, 30, on_frame, &g_frames);
}

/* ---- the cases ------------------------------------------------------- */

/* Every way open can be refused; each fd it opened is closed again. */
static void test_refusals(void)
{
    fake_reset();
    F.open_errno = EBUSY;                     /* another program has it */
    assert(!open_cam("/dev/video7", 64, 48));
    F.open_errno = ENOENT;
    assert(!open_cam(NULL, 64, 48));          /* /dev/video0 by default */
    assert(F.opens == 0);

    fake_reset();
    F.querycap_errno = EINVAL;
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 1);

    fake_reset();
    F.caps = V4L2_CAP_STREAMING;              /* an output-only node */
    assert(!open_cam("/dev/video1", 64, 48));
    F.caps = V4L2_CAP_VIDEO_CAPTURE;          /* read() only, no streaming */
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 2);

    fake_reset();
    F.accept = V4L2_PIX_FMT_MJPEG;            /* EINVAL for every one asked */
    assert(!open_cam("/dev/video1", 64, 48));
    F.substitute = V4L2_PIX_FMT_MJPEG;        /* "yes" but answers MJPEG */
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 2);

    fake_reset();
    F.drv_w = 65;                             /* an odd driver size */
    assert(!open_cam("/dev/video1", 64, 48));
    F.drv_w = 64; F.drv_h = 47;
    assert(!open_cam("/dev/video1", 64, 48));
    F.drv_h = 0; F.drv_w = 0;                 /* a zero width, as asked */
    assert(!open_cam("/dev/video1", 0, 48));
    assert(F.closes == 3);

    /* A driver answering an absurd size: no memory for the frame. */
    fake_reset();
    F.drv_w = F.drv_h = 1 << 30;
    F.bpl = 4096;
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 1 && F.mapped == 0);

    fake_reset();
    F.reqbufs_errno = EBUSY;
    assert(!open_cam("/dev/video1", 64, 48));
    F.reqbufs_errno = 0; F.grant = 1;         /* one buffer is too few */
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 2);

    fake_reset();
    F.querybuf_fail_at = 1;
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.mapped == 1 && F.unmapped == 1 && F.closes == 1);

    fake_reset();
    F.mmap_fail_at = 2;                       /* buffers 0,1 mapped, 2 failed */
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.mapped == 2 && F.unmapped == 2 && F.closes == 1);

    /* A stride shorter than a row of the format would have every row read
     * into the next and the last past the frame; an absurd one is no
     * driver's either. */
    fake_reset();
    F.bpl = 100;                              /* YUYV, 64 wide: 128 at least */
    assert(!open_cam("/dev/video1", 64, 48));
    F.accept = V4L2_PIX_FMT_NV12;
    F.bpl = 32;                               /* NV12: 64 at least */
    assert(!open_cam("/dev/video1", 64, 48));
    F.accept = V4L2_PIX_FMT_YUV420;
    F.bpl = 1u << 20;
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 3 && F.mapped == 0);

    /* Buffers too small for a frame of the format: never mapped. */
    fake_reset();
    F.bpl = 128;
    F.buflen = 1000;
    assert(!open_cam("/dev/video1", 64, 48));
    assert(F.closes == 1 && F.mapped == 0);

    /* The device path whole: a long one reaches open as it is, one
     * longer than a path can be is refused before. */
    {
        static char id[5000];
        fake_reset();
        F.bpl = 128;
        memset(id, 'v', sizeof(id) - 1);
        memcpy(id, "/dev/", 5);
        id[100] = 0;
        RtcmvCam *c = open_cam(id, 64, 48);
        assert(c && strcmp(F.opened, id) == 0);
        rtcmv_cam_close(c);
        id[100] = 'v';
        assert(!open_cam(id, 64, 48));
        assert(F.opens == 1);
    }
    fake_reset();
}

/* One format through the ring: frames, a short one, one past the ring,
 * one claiming more than its buffer, EINTR and EAGAIN; stop and start
 * again; close while running. */
static void run_format(uint32_t fmt, void (*fill)(uint8_t *, size_t),
                       unsigned bpl, int expect_bpl, unsigned grant)
{
    fake_reset();
    F.accept = fmt;
    F.substitute = (fmt == V4L2_PIX_FMT_YUYV) ? 0 : V4L2_PIX_FMT_MJPEG;
    F.bpl = bpl;
    F.grant = grant;
    F.fill = fill;
    g_fill_w = 64; g_fill_h = 48; g_fill_bpl = expect_bpl;
    g_want_w = 64; g_want_h = 48;

    /* 63x47 asked: rounded up to even before the driver sees it. */
    RtcmvCam *c = open_cam("/dev/video2", 63, 47);
    assert(c);
    const int nb = grant < 4 ? (int)grant : 4;
    assert(F.mapped == nb);

    static const Step script[] = {
        { 0, 0, 0 },             /* bytesused 0: skipped (no frame) */
        { 0, 0, 1 << 30 },       /* more than the buffer: clamped, read */
        { EAGAIN, 0, 0 },
        { 0, 1, 1 << 20 },       /* a whole buffer */
        { 0, 7, 1 << 20 },       /* past the ring: ignored */
        { 0, 0, 16 },            /* a short frame: skipped */
    };
    F.script = script; F.nscript = 6;
    F.intr_left = 2;
    atomic_store(&g_frames, 0); atomic_store(&g_bad, 0);

    assert(rtcmv_cam_start(c) == 0);
    assert(rtcmv_cam_start(c) == 0);          /* already running */
    assert(F.qbufs >= nb && F.streamons == 1);
    wait_until(script_done, "the frame script");
    usleep(10000);
    assert(atomic_load(&g_frames) == 2);
    assert(atomic_load(&g_bad) == 0);
    assert(!rtcmv_cam_failed(c));

    assert(rtcmv_cam_stop(c) == 0);
    assert(rtcmv_cam_stop(c) == 0);           /* not running */
    assert(F.streamoffs == 1);

    /* Started again it reads on; closed while running it joins. */
    static const Step more[] = { { 0, 1, 1 << 20 } };
    pthread_mutex_lock(&F_lock);
    F.script = more; F.nscript = 1; F.pos = 0;
    pthread_mutex_unlock(&F_lock);
    assert(rtcmv_cam_start(c) == 0);
    wait_until(script_done, "the second script");
    usleep(10000);
    assert(atomic_load(&g_frames) == 3);
    rtcmv_cam_close(c);
    assert(F.unmapped == nb && F.closes == 1 && F.streamoffs == 2);
    fake_reset();
}

/* The device unplugged under the capture thread: the camera says it
 * failed, refuses to start again, and still closes cleanly. */
static void test_vanish(void)
{
    fake_reset();
    F.fill = fill_yuyv; g_fill_bpl = 128;
    F.bpl = 128;
    g_want_w = 64; g_want_h = 48;
    RtcmvCam *c = open_cam("/dev/video3", 64, 48);
    assert(c);
    static const Step script[] = { { 0, 0, 1 << 20 }, { ENODEV, 0, 0 } };
    F.script = script; F.nscript = 2;
    atomic_store(&g_frames, 0);
    assert(rtcmv_cam_start(c) == 0);
    wait_until(script_done, "ENODEV");
    for (int i = 0; i < 1000 && !rtcmv_cam_failed(c); i++) usleep(2000);
    assert(rtcmv_cam_failed(c));
    assert(atomic_load(&g_frames) == 1);
    assert(rtcmv_cam_start(c) == -1);         /* failed: not again */
    rtcmv_cam_close(c);                       /* joins the quit thread */
    assert(F.closes == 1);
    rtcmv_cam_fail(NULL, "no camera");        /* nothing to mark */
    fake_reset();
}

/* EIO from DQBUF restarts the stream, a few times in a row; a buffer
 * flagged as an error is given back unread; a QBUF refused costs that
 * buffer, and with none left the camera has failed. */
static int script_left_ok(void) { return script_done(); }
static void test_recovery(void)
{
    fake_reset();
    F.fill = fill_yuyv; g_fill_bpl = 128;
    F.bpl = 128;
    g_want_w = 64; g_want_h = 48;
    RtcmvCam *c = open_cam("/dev/video6", 64, 48);
    assert(c);
    static const Step eio[] = {
        { 0, 0, 1 << 20, 0 },
        { EIO, 0, 0, 0 },                     /* restarted */
        { 0, 1, 1 << 20, V4L2_BUF_FLAG_ERROR },  /* not shown */
        { 0, 1, 1 << 20, 0 },
    };
    F.script = eio; F.nscript = 4;
    atomic_store(&g_frames, 0); atomic_store(&g_bad, 0);
    assert(rtcmv_cam_start(c) == 0);
    wait_until(script_left_ok, "the EIO script");
    usleep(30000);
    assert(atomic_load(&g_frames) == 2 && atomic_load(&g_bad) == 0);
    assert(!rtcmv_cam_failed(c));
    assert(F.streamons == 2 && F.streamoffs == 1);
    assert(rtcmv_cam_stop(c) == 0);

    /* EIO again and again: given up after the retries. */
    static const Step eios[] = {
        { EIO, 0, 0, 0 }, { EIO, 0, 0, 0 }, { EIO, 0, 0, 0 },
        { EIO, 0, 0, 0 }, { EIO, 0, 0, 0 }, { EIO, 0, 0, 0 },
    };
    pthread_mutex_lock(&F_lock);
    F.script = eios; F.nscript = 6; F.pos = 0;
    pthread_mutex_unlock(&F_lock);
    assert(rtcmv_cam_start(c) == 0);
    for (int i = 0; i < 1000 && !rtcmv_cam_failed(c); i++) usleep(2000);
    assert(rtcmv_cam_failed(c));
    rtcmv_cam_close(c);
    assert(F.closes == 1);

    /* QBUF refused in the loop: each costs a buffer; the last one lost is
     * a failure, not a camera that waits for ever. */
    fake_reset();
    F.fill = fill_yuyv; F.bpl = 128;
    F.grant = 2;
    c = open_cam("/dev/video6", 64, 48);
    assert(c);
    static const Step two[] = { { 0, 0, 1 << 20, 0 }, { 0, 1, 1 << 20, 0 } };
    F.script = two; F.nscript = 2;
    F.qbuf_fail_from = 3;                     /* start's two pass */
    atomic_store(&g_frames, 0);
    assert(rtcmv_cam_start(c) == 0);
    for (int i = 0; i < 1000 && !rtcmv_cam_failed(c); i++) usleep(2000);
    assert(rtcmv_cam_failed(c));
    assert(atomic_load(&g_frames) == 2);
    rtcmv_cam_close(c);
    fake_reset();
}

/* QBUF or STREAMON refused at start. */
static void test_start_errors(void)
{
    fake_reset();
    F.qbuf_errno = EINVAL;
    RtcmvCam *c = open_cam("/dev/video4", 64, 48);
    assert(c);
    assert(rtcmv_cam_start(c) == -1);
    F.qbuf_errno = 0;
    F.streamon_errno = EBUSY;
    assert(rtcmv_cam_start(c) == -1);
    assert(rtcmv_cam_stop(c) == 0);           /* never ran */
    rtcmv_cam_close(c);
    assert(F.closes == 1 && F.unmapped == 4);
    fake_reset();
}

/* The dispatcher reaches V4L2 for a non-test id. */
static void test_dispatch(void)
{
    fake_reset();
    unsetenv("RTCMV_CAMERA");
    RtcmvCam *c = rtcmv_cam_open("/dev/video5", 0, 0, 0, on_frame, &g_frames);
    assert(c);
    int w = 0, h = 0;
    rtcmv_cam_geometry(c, &w, &h);
    assert(w == 640 && h == 480);             /* the defaults */
    rtcmv_cam_close(c);
    setenv("RTCMV_CAMERA", "test", 1);
    fake_reset();
}

/* Enumeration: /dev/video0..15 tried; the fake answers open for some,
 * QUERYCAP fails on one, one is not a capture device. */
static int g_enum_n;
static int enum_open(const char *path, int flags)
{
    (void)flags;
    int n = atoi(path + strlen("/dev/video"));
    g_enum_n = n;
    if (n > 3) { errno = ENOENT; return -1; }
    return FAKE_FD;
}
static int enum_ioctl(int fd, unsigned long req, void *arg)
{
    assert(fd == FAKE_FD && req == VIDIOC_QUERYCAP);
    struct v4l2_capability *c = arg;
    switch (g_enum_n) {
    case 0: return fail(EIO);
    case 1: c->capabilities = V4L2_CAP_VIDEO_OUTPUT | V4L2_CAP_STREAMING; return 0;
    case 2: c->capabilities = V4L2_CAP_VIDEO_CAPTURE; return 0;
    default:
        snprintf((char *)c->card, sizeof(c->card), "Fake %d", g_enum_n);
        c->capabilities = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING;
        return 0;
    }
}
static const RtcmvV4l2Sys enum_sys = {
    enum_open, enum_ioctl, fake_mmap, fake_munmap, fake_close
};

static void test_enumerate(void)
{
    fake_reset();
    rtcmv_v4l2_sys = &enum_sys;
    RtcmvCameraList l;
    memset(&l, 0, sizeof(l));
    int cap = 0;
    assert(rtcmv_cam_v4l2_enumerate(&l, &cap) == 1);
    assert(l.count == 1 && strcmp(l.items[0].id, "/dev/video3") == 0);
    assert(strcmp(l.items[0].name, "Fake 3") == 0);
    assert(F.closes == 4);
    rtcmv_camera_list_free(&l);

    /* Through the public call: the synthetic camera and the fake one. */
    setenv("RTCMV_CAMERA", "test", 1);
    assert(rtcmv_enumerate_cameras(&l) == 2);
    assert(strcmp(l.items[0].id, "test") == 0);
    assert(strcmp(l.items[1].id, "/dev/video3") == 0);
    rtcmv_camera_list_free(&l);
    rtcmv_v4l2_sys = &fake_sys;
    fake_reset();
}

/* One device shared by two senders (rtcmv_camshare.c): a driver takes one
 * streaming owner (a second REQBUFS is EBUSY), so a camera per sender
 * reached one leg of a mesh call; two shares open the device once, stream
 * it once, both get every frame, and it closes with the last. */
static void test_shared(void)
{
    fake_reset();
    unsetenv("RTCMV_CAMERA");
    F.fill = fill_yuyv;
    g_fill_w = 64; g_fill_h = 48; g_fill_bpl = 128;
    g_want_w = 64; g_want_h = 48;
    RtcmvCam *a = rtcmv_cam_share_open("/dev/video6", 64, 48, 30, on_frame, &g_frames);
    assert(a && F.opens == 1);
    F.reqbufs_errno = EBUSY;                  /* the device has its owner */
    assert(!open_cam("/dev/video6", 64, 48)); /* a camera of its own: refused */
    const int opens = F.opens, closes = F.closes;
    RtcmvCam *b = rtcmv_cam_share_open("/dev/video6", 64, 48, 30, on_frame, &g_frames);
    assert(b && F.opens == opens && rtcmv_cam_share_count(b) == 2);
    F.reqbufs_errno = 0;
    atomic_store(&g_frames, 0); atomic_store(&g_bad, 0);
    assert(rtcmv_cam_start(a) == 0 && rtcmv_cam_start(b) == 0);
    assert(F.streamons == 1);
    static const Step two[] = { { 0, 0, 1 << 20 }, { 0, 1, 1 << 20 } };
    pthread_mutex_lock(&F_lock);
    F.script = two; F.nscript = 2; F.pos = 0;
    pthread_mutex_unlock(&F_lock);
    wait_until(script_done, "the shared frame script");
    usleep(10000);
    assert(atomic_load(&g_frames) == 4);      /* each frame to both */
    assert(atomic_load(&g_bad) == 0);
    assert(rtcmv_cam_stop(a) == 0 && F.streamoffs == 0);
    assert(rtcmv_cam_stop(b) == 0 && F.streamoffs == 1);
    rtcmv_cam_close(a);
    assert(F.closes == closes);
    rtcmv_cam_close(b);
    assert(F.closes == closes + 1 && F.unmapped == 4);
    setenv("RTCMV_CAMERA", "test", 1);
    fake_reset();
}

/* A shared device whose capture failed but which is still there: the
 * first share closed (a sender's reopen) closes the device, so the next
 * open of it is not refused as the dead capture's (EBUSY), while the other
 * share, failed, still closes cleanly. */
static void test_shared_failed(void)
{
    fake_reset();
    unsetenv("RTCMV_CAMERA");
    F.fill = fill_yuyv;
    g_fill_w = 64; g_fill_h = 48; g_fill_bpl = 128;
    g_want_w = 64; g_want_h = 48;
    RtcmvCam *a = rtcmv_cam_share_open("/dev/video6", 64, 48, 30, on_frame, &g_frames);
    RtcmvCam *b = rtcmv_cam_share_open("/dev/video6", 64, 48, 30, on_frame, &g_frames);
    assert(a && b && F.opens == 1 && rtcmv_cam_share_count(b) == 2);
    assert(rtcmv_cam_start(a) == 0 && rtcmv_cam_start(b) == 0);
    static const Step script[] = { { 0, 0, 1 << 20 }, { EINVAL, 0, 0 } };
    pthread_mutex_lock(&F_lock);
    F.script = script; F.nscript = 2; F.pos = 0;
    pthread_mutex_unlock(&F_lock);
    wait_until(script_done, "the failing shared script");
    for (int i = 0; i < 1000 && !(rtcmv_cam_failed(a) && rtcmv_cam_failed(b)); i++) usleep(2000);
    assert(rtcmv_cam_failed(a) && rtcmv_cam_failed(b));
    rtcmv_cam_close(a);                       /* the reopen's close */
    assert(F.closes == 1 && F.unmapped == 4); /* the device is free */
    RtcmvCam *c = rtcmv_cam_share_open("/dev/video6", 64, 48, 30, on_frame, &g_frames);
    assert(c && F.opens == 2 && rtcmv_cam_share_count(c) == 1 && !rtcmv_cam_failed(c));
    assert(rtcmv_cam_start(b) == -1 && rtcmv_cam_stop(b) == 0);
    rtcmv_cam_close(b);
    assert(F.closes == 1);
    rtcmv_cam_close(c);
    assert(F.closes == 2);
    setenv("RTCMV_CAMERA", "test", 1);
    fake_reset();
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, NULL);
    rtcmv_v4l2_sys = &fake_sys;

    test_refusals();
    /* YUYV with the driver's stride and without (w*2 assumed). */
    run_format(V4L2_PIX_FMT_YUYV, fill_yuyv, 160, 160, 8);
    run_format(V4L2_PIX_FMT_YUYV, fill_yuyv, 0, 128, 4);
    /* NV12 with a padded stride and without (w assumed). */
    run_format(V4L2_PIX_FMT_NV12, fill_nv12, 80, 80, 3);
    run_format(V4L2_PIX_FMT_NV12, fill_nv12, 0, 64, 2);
    run_format(V4L2_PIX_FMT_YUV420, fill_i420, 64, 64, 4);
    run_format(V4L2_PIX_FMT_YVU420, fill_yv12, 64, 64, 4);
    /* The planar ones at a padded stride, its chroma rows half of it. */
    run_format(V4L2_PIX_FMT_YUV420, fill_i420, 96, 96, 4);
    run_format(V4L2_PIX_FMT_YVU420, fill_yv12, 96, 96, 4);
    test_vanish();
    test_recovery();
    test_start_errors();
    test_dispatch();
    test_enumerate();
    test_shared();
    test_shared_failed();

    rtcmv_v4l2_sys = NULL;
    puts("test_camera_v4l2: ok");
    return 0;
}
