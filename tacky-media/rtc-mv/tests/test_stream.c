/* Frame stream: frames arrive whole and in order, any size, a stalled
 * reader never blocks publish and catches up to the newest frame, a
 * reconnecting reader gets the last frame again, a newcomer replaces the
 * current reader, destroy and sweep leave no socket files, and the
 * parser takes split, oversized-header and malformed input. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#endif

static int64_t now_ms(void)
{
#ifdef _WIN32
    return (int64_t)GetTickCount64();
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
#endif
}

static void sleep_ms(int ms)
{
#ifdef _WIN32
    Sleep(ms);
#else
    usleep(ms * 1000);
#endif
}

static void conn_close(intptr_t h)
{
#ifdef _WIN32
    CloseHandle((HANDLE)h);
#else
    close((int)h);
#endif
}

/* >0 bytes read, 0 end of stream, -1 nothing within timeout_ms. */
static int read_some(intptr_t h, uint8_t *buf, size_t cap, int timeout_ms)
{
#ifdef _WIN32
    const int64_t until = now_ms() + timeout_ms;
    for (;;) {
        DWORD avail = 0, got = 0;
        if (!PeekNamedPipe((HANDLE)h, NULL, 0, NULL, &avail, NULL)) return 0;
        if (avail) {
            if (!ReadFile((HANDLE)h, buf, avail < cap ? avail : (DWORD)cap, &got, NULL))
                return 0;
            return (int)got;
        }
        if (now_ms() >= until) return -1;
        Sleep(1);
    }
#else
    struct pollfd p = { (int)h, POLLIN, 0 };
    if (poll(&p, 1, timeout_ms) <= 0) return -1;
    const ssize_t n = read((int)h, buf, cap);
    return n < 0 ? 0 : (int)n;
#endif
}

static uint8_t g_chunk[1 << 16];

/* The next complete frame, or NULL on timeout / end of stream. */
static const uint8_t *next_frame(intptr_t h, RtcmvFrameReader *rd,
                                 RtcmvFrameMeta *m, int timeout_ms, int *eof)
{
    const int64_t until = now_ms() + timeout_ms;
    if (eof) *eof = 0;
    for (;;) {
        const uint8_t *f = rtcmv_frame_reader_take(rd, m);
        if (f) return f;
        const int left = (int)(until - now_ms());
        if (left <= 0) return NULL;
        const int n = read_some(h, g_chunk, sizeof(g_chunk), left);
        if (n == 0) { if (eof) *eof = 1; return NULL; }
        if (n < 0) return NULL;
        assert(rtcmv_frame_reader_feed(rd, g_chunk, (size_t)n) >= 0);
    }
}

static void make_i420(uint8_t *buf, int w, int h, uint8_t tag)
{
    const size_t n = rtcmv_i420_bytes(w, h);
    for (size_t i = 0; i < n; i++) buf[i] = (uint8_t)(tag + i * 7);
    buf[0] = tag;
}

static int publish(RtcmvStream *s, uint8_t *buf, int w, int h, uint8_t tag,
                   int64_t pts, int kf)
{
    const int cw = (w + 1) / 2, ch = (h + 1) / 2;
    const size_t ys = (size_t)w * h, cs = (size_t)cw * ch;
    make_i420(buf, w, h, tag);
    return rtcmv_stream_publish(s, buf, w, buf + ys, cw, buf + ys + cs, cw, w, h, pts, kf);
}

static void expect_frame(intptr_t h, RtcmvFrameReader *rd, const uint8_t *src,
                         int w, int ht, int64_t pts, int kf)
{
    RtcmvFrameMeta m;
    const uint8_t *f = next_frame(h, rd, &m, 3000, NULL);
    assert(f);
    assert(m.width == w && m.height == ht);
    assert(m.pts_ns == pts && m.keyframe == kf);
    assert(m.format == RTCMV_FMT_I420);
    assert(memcmp(f, src, rtcmv_i420_bytes(w, ht)) == 0);
}

/* A frame in wire form, built independently of the writer. */
static size_t encode(uint8_t *out, int w, int h, uint16_t hlen, uint32_t magic,
                     uint32_t plen_delta, uint8_t fill)
{
    const uint32_t plen = (uint32_t)rtcmv_i420_bytes(w, h) + plen_delta;
    memset(out, 0, hlen);
    const uint32_t f[] = { magic, 1u | ((uint32_t)hlen << 16), RTCMV_FMT_I420, 1,
                           (uint32_t)w, (uint32_t)h, plen, 0, 42, 0 };
    for (int i = 0; i < 10; i++)
        for (int b = 0; b < 4; b++) out[i * 4 + b] = (uint8_t)(f[i] >> (8 * b));
    memset(out + hlen, fill, plen);
    return hlen + plen;
}

static void test_parser(void)
{
    static uint8_t wire[3 * 4096];
    RtcmvFrameReader *rd = rtcmv_frame_reader_new();
    RtcmvFrameMeta m;

    /* byte at a time */
    size_t n = encode(wire, 6, 4, 40, RTCMV_FRAME_MAGIC, 0, 0x5a);
    for (size_t i = 0; i < n; i++) {
        const int r = rtcmv_frame_reader_feed(rd, wire + i, 1);
        assert(r == (i + 1 == n ? 1 : 0));
    }
    const uint8_t *f = rtcmv_frame_reader_take(rd, &m);
    assert(f && m.width == 6 && m.height == 4 && m.pts_ns == 42 && m.keyframe);
    assert(f[0] == 0x5a && f[rtcmv_i420_bytes(6, 4) - 1] == 0x5a);
    assert(!rtcmv_frame_reader_take(rd, &m));

    /* a longer header is skipped; two frames in one feed, newest wins */
    n = encode(wire, 5, 3, 48, RTCMV_FRAME_MAGIC, 0, 1);
    n += encode(wire + n, 4, 2, 40, RTCMV_FRAME_MAGIC, 0, 2);
    assert(rtcmv_frame_reader_feed(rd, wire, n) == 2);
    f = rtcmv_frame_reader_take(rd, &m);
    assert(f && m.width == 4 && m.height == 2 && f[0] == 2);
    rtcmv_frame_reader_free(rd);

    const struct { uint32_t magic, delta; int w, h; } bad[] = {
        { 0xdeadbeef, 0, 4, 2 },               /* magic */
        { RTCMV_FRAME_MAGIC, 1, 4, 2 },        /* payload_len != w*h I420 */
        { RTCMV_FRAME_MAGIC, 0, 0, 2 },        /* zero width */
        { RTCMV_FRAME_MAGIC, 0, 20000, 2 },    /* absurd width */
    };
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        rd = rtcmv_frame_reader_new();
        encode(wire, 4, 2, 40, bad[i].magic, bad[i].delta, 0);
        if (bad[i].w != 4) {                  /* patch the width field only */
            for (int b = 0; b < 4; b++) wire[16 + b] = (uint8_t)((uint32_t)bad[i].w >> (8 * b));
        }
        assert(rtcmv_frame_reader_feed(rd, wire, RTCMV_FRAME_HEADER_BYTES) == -1);
        rtcmv_frame_reader_free(rd);
    }
    printf("parser: split, long header, back-to-back, malformed: OK\n");
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);
    test_parser();

    const char *dir = NULL;
#ifndef _WIN32
    char tmpl[] = "/tmp/rtcmv-stream-XXXXXX";
    dir = mkdtemp(tmpl);
    assert(dir);
#endif

    static uint8_t buf[3840 * 2160 * 2];
    RtcmvStream *s = rtcmv_stream_create(dir);
    assert(s);
    const char *name = rtcmv_stream_name(s);
    printf("stream %s\n", name);
#ifdef _WIN32
    assert(strncmp(name, "\\\\.\\pipe\\tv-", 12) == 0);
#else
    struct stat st;
    assert(stat(name, &st) == 0 && S_ISSOCK(st.st_mode));
    assert((st.st_mode & 0777) == 0600);
#endif

    /* In order, whole, any size. */
    intptr_t a = rtcmv_stream_connect(name);
    assert(a != -1);
    RtcmvFrameReader *rd = rtcmv_frame_reader_new();
    const int sizes[][2] = { {320, 240}, {640, 480}, {2560, 1440}, {3840, 2160},
                             {17, 9}, {1080, 1920}, {320, 240} };
    for (int k = 0; k < (int)(sizeof(sizes) / sizeof(sizes[0])); k++) {
        const int w = sizes[k][0], h = sizes[k][1];
        assert(publish(s, buf, w, h, (uint8_t)k, k * 1000, k == 0) == 0);
        expect_frame(a, rd, buf, w, h, k * 1000, k == 0);
    }
    printf("resolution changes incl. 3840x2160 and odd/portrait: OK\n");

    /* Planes with a row stride wider than the picture (a decoder's or a
     * camera's padded buffers) arrive packed: the padding is left out. */
    {
        enum { W = 20, H = 6, CW = 10, CH = 3, SY = 32, SC = 24 };
        static uint8_t py[SY * H], pu[SC * CH], pv[SC * CH], want[W * H + 2 * CW * CH];
        memset(py, 0xEE, sizeof(py)); memset(pu, 0xEE, sizeof(pu)); memset(pv, 0xEE, sizeof(pv));
        uint8_t *wy = want, *wu = want + W * H, *wv = wu + CW * CH;
        for (int r = 0; r < H; r++)
            for (int c = 0; c < W; c++) py[r * SY + c] = wy[r * W + c] = (uint8_t)(r * 16 + c);
        for (int r = 0; r < CH; r++)
            for (int c = 0; c < CW; c++) {
                pu[r * SC + c] = wu[r * CW + c] = (uint8_t)(100 + r * 10 + c);
                pv[r * SC + c] = wv[r * CW + c] = (uint8_t)(200 + r * 10 + c);
            }
        assert(rtcmv_stream_publish(s, py, SY, pu, SC, pv, SC, W, H, 777, 1) == 0);
        expect_frame(a, rd, want, W, H, 777, 1);
    }
    printf("padded strides are packed: OK\n");

    /* A stalled reader: publish never blocks, reader skips ahead. */
    int64_t worst = 0;
    const int burst = 60;
    for (int k = 0; k < burst; k++) {
        const int64_t t0 = now_ms();
        assert(publish(s, buf, 1920, 1080, (uint8_t)(100 + k), 5000 + k, 0) == 0);
        const int64_t dt = now_ms() - t0;
        if (dt > worst) worst = dt;
    }
    assert(worst < 2000);     /* a publish that waited on the reader would hang */
    int got = 0;
    RtcmvFrameMeta m;
    const uint8_t *f;
    do {
        f = next_frame(a, rd, &m, 3000, NULL);
        assert(f);
        got++;
    } while (m.pts_ns != 5000 + burst - 1);
    assert(got < burst);
    make_i420(buf, 1920, 1080, (uint8_t)(100 + burst - 1));
    assert(memcmp(f, buf, rtcmv_i420_bytes(1920, 1080)) == 0);
    printf("stalled reader: worst publish %lldms, caught up after %d of %d frames\n",
           (long long)worst, got, burst);

    /* Reconnect: the last frame again, without a new publish. */
    conn_close(a);
    rtcmv_frame_reader_free(rd);
    sleep_ms(50);
    a = rtcmv_stream_connect(name);
    assert(a != -1);
    rd = rtcmv_frame_reader_new();
    f = next_frame(a, rd, &m, 3000, NULL);
    assert(f && m.pts_ns == 5000 + burst - 1);
    printf("reconnecting reader gets the last frame: OK\n");

    /* A newcomer replaces the current reader. */
    intptr_t b = rtcmv_stream_connect(name);
    assert(b != -1);
    RtcmvFrameReader *rdb = rtcmv_frame_reader_new();
    f = next_frame(b, rdb, &m, 3000, NULL);
    assert(f && m.pts_ns == 5000 + burst - 1);
    int eof = 0;
    assert(publish(s, buf, 64, 48, 7, 7777, 0) == 0);
    expect_frame(b, rdb, buf, 64, 48, 7777, 0);
    while (next_frame(a, rd, &m, 3000, &eof)) {}
    assert(eof);
    printf("newcomer replaces the current reader: OK\n");
    conn_close(a);
    rtcmv_frame_reader_free(rd);

    /* Destroy ends the reader and removes the name. */
    char name_copy[128];
    snprintf(name_copy, sizeof(name_copy), "%s", name);
    rtcmv_stream_destroy(s);
    while (next_frame(b, rdb, &m, 3000, &eof)) {}
    assert(eof);
    conn_close(b);
    rtcmv_frame_reader_free(rdb);
    assert(rtcmv_stream_connect(name_copy) == -1);
#ifndef _WIN32
    assert(stat(name_copy, &st) != 0);
#endif
    printf("destroy: reader sees end of stream, name gone: OK\n");

#ifndef _WIN32
    /* Sweep: only dead sockets go. */
    char stale[100], plain[100];
    snprintf(stale, sizeof(stale), "%s/tv-dead.sock", dir);
    snprintf(plain, sizeof(plain), "%s/tv-file.sock", dir);
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", stale);
    const int sfd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(bind(sfd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    close(sfd);                               /* bound, never unlinked */
    fclose(fopen(plain, "w"));
    RtcmvStream *live = rtcmv_stream_create(dir);
    assert(live);
    /* A live stream's reader stays its reader through the sweep's probe
     * (another backend opening on this frame directory sweeps it). */
    intptr_t r = rtcmv_stream_connect(rtcmv_stream_name(live));
    assert(r != -1);
    RtcmvFrameReader *rdr = rtcmv_frame_reader_new();
    assert(publish(live, buf, 32, 16, 1, 1, 1) == 0);
    expect_frame(r, rdr, buf, 32, 16, 1, 1);
    assert(rtcmv_stream_sweep(dir) == 1);
    assert(stat(stale, &st) != 0);
    assert(stat(plain, &st) == 0);
    assert(stat(rtcmv_stream_name(live), &st) == 0);
    assert(rtcmv_stream_sweep(dir) == 0);
    sleep_ms(300);                            /* past the hold of a newcomer */
    assert(publish(live, buf, 32, 16, 2, 2, 0) == 0);
    expect_frame(r, rdr, buf, 32, 16, 2, 0);
    conn_close(r);
    rtcmv_frame_reader_free(rdr);
    rtcmv_stream_destroy(live);
    unlink(plain);
    printf("sweep removes only dead sockets, a live one's reader stays: OK\n");

    /* A listener that never accepts, its backlog full, neither holds the
     * sweep nor goes (the probe is non-blocking; a blocking connect waited
     * on it for ever). */
    char stuck[100];
    snprintf(stuck, sizeof(stuck), "%s/tv-stuck.sock", dir);
    snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", stuck);
    const int lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(bind(lfd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    assert(listen(lfd, 0) == 0);
    int fill[4];
    for (int i = 0; i < 4; i++) {
        fill[i] = socket(AF_UNIX, SOCK_STREAM, 0);
        fcntl(fill[i], F_SETFL, fcntl(fill[i], F_GETFL) | O_NONBLOCK);
        (void)connect(fill[i], (struct sockaddr *)&sa, sizeof(sa));
    }
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    assert(rtcmv_stream_sweep(dir) == 0);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    assert((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000 < 2000);
    assert(stat(stuck, &st) == 0);
    for (int i = 0; i < 4; i++) close(fill[i]);
    close(lfd);
    unlink(stuck);
    printf("sweep does not block on a listener that never accepts: OK\n");

    /* A directory too deep for sun_path fails cleanly. */
    char deep[300];
    memset(deep, 'd', sizeof(deep) - 1);
    deep[0] = '/';
    deep[sizeof(deep) - 1] = 0;
    assert(rtcmv_stream_create(deep) == NULL);
    /* So does one that does not exist (bind fails, nothing is left). */
    assert(rtcmv_stream_create("/nonexistent-rtcmv-dir") == NULL);
    rmdir(dir);
#endif

    printf("test_stream: OK\n");
    return 0;
}
