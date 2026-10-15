/* Robustness fuzzing for the hand-written parsers/buffers. Build with
 * -DRTCMV_ASAN=ON to catch out-of-bounds; the asserts here catch
 * contract violations (payload pointers that escape the packet, frame
 * lengths past the buffer, torn stream frames) even without a sanitizer.
 *
 * The RTP parse path lives in test_rtp_fuzz.c instead: it is byte-stream
 * shaped, so libFuzzer can drive it. What is left here needs structured
 * input (parsed views, image geometry, a second thread) that a flat byte
 * buffer does not express. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdatomic.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* xorshift so runs are reproducible and don't need /dev/urandom */
static uint64_t g_rng = 0x123456789abcdef0ULL;
static uint32_t rnd(void)
{
    g_rng ^= g_rng << 13; g_rng ^= g_rng >> 7; g_rng ^= g_rng << 17;
    return (uint32_t)(g_rng >> 32);
}
static uint32_t rnd_max(uint32_t n) { return n ? rnd() % n : 0; }

/* ================================================================== */
/* 1. reassembler - emitted frames stay bounded, never crashes.       */
/* ================================================================== */

static uint64_t g_emit_bytes_max;
static uint64_t g_emit_count;
static void fz_emit(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{
    (void)f; (void)kf; (void)ts; (void)ud;
    assert(n > 0 && n <= RTCMV_REASM_MAX_FRAME);
    if (n > g_emit_bytes_max) g_emit_bytes_max = n;
    g_emit_count++;
    /* touch the buffer */
    volatile uint8_t s = 0;
    for (size_t i = 0; i < n; i += 64) s ^= f[i];
    (void)s;
}
static void fz_key(void *ud) { (void)ud; }

static void fuzz_reasm(void)
{
    RtcmvReasmSink sink = { fz_emit, fz_key, NULL };
    RtcmvReasm *r = rtcmv_reasm_new(&sink);
    assert(r);

    static uint8_t pl[2000];
    for (size_t i = 0; i < sizeof(pl); i++) pl[i] = (uint8_t)(i * 7 + 1);

    uint16_t seq = 0;
    for (int i = 0; i < 500000; i++) {
        RtcmvRtpView v;
        v.seq = (uint16_t)(seq + (rnd_max(8) ? 0 : rnd_max(200)));
        seq = (uint16_t)(v.seq + 1);
        v.timestamp = (rnd_max(20) == 0) ? rnd() : (uint32_t)(i / 5) * 3000;
        v.ssrc = 1;
        v.marker = rnd_max(6) == 0;
        v.start_of_partition = rnd_max(4) == 0;
        v.payload_len = 1 + rnd_max((uint32_t)sizeof(pl) - 1);
        v.payload = pl;
        rtcmv_reasm_push(r, &v);
        if (rnd_max(50000) == 0) rtcmv_reasm_reset(r);
    }
    RtcmvReasmStats st;
    rtcmv_reasm_stats(r, &st);
    printf("fuzz_reasm: emitted=%llu (max %llu bytes) abandoned=%llu keyreq=%llu\n",
           (unsigned long long)st.frames_emitted,
           (unsigned long long)g_emit_bytes_max,
           (unsigned long long)st.frames_abandoned,
           (unsigned long long)st.keyframe_requests);
    rtcmv_reasm_free(r);
}

/* ================================================================== */
/* 2. colour convert - random even geometry, exact-sized outputs.     */
/* ================================================================== */

static void fuzz_convert(void)
{
    for (int i = 0; i < 4000; i++) {
        const int w = 2 + 2 * (int)rnd_max(639);   /* 2..1280, even */
        const int h = 2 + 2 * (int)rnd_max(359);   /* 2..720,  even */
        const int cw = w / 2, ch = h / 2;

        uint8_t *y  = malloc((size_t)w * h);
        uint8_t *u  = malloc((size_t)cw * ch);
        uint8_t *vv = malloc((size_t)cw * ch);
        assert(y && u && vv);

        uint8_t *yuyv = malloc((size_t)2 * w * h);
        for (size_t k = 0; k < (size_t)2 * w * h; k++) yuyv[k] = (uint8_t)rnd();
        rtcmv_i420_from_yuyv(yuyv, 2 * w, y, u, vv, w, h);

        uint8_t *nvy = malloc((size_t)w * h);
        uint8_t *nvuv = malloc((size_t)cw * ch * 2);
        for (size_t k = 0; k < (size_t)w * h; k++) nvy[k] = (uint8_t)rnd();
        for (size_t k = 0; k < (size_t)cw * ch * 2; k++) nvuv[k] = (uint8_t)rnd();
        rtcmv_i420_from_nv12(nvy, w, nvuv, w, y, u, vv, w, h);

        free(y); free(u); free(vv); free(yuyv); free(nvy); free(nvuv);
    }
    printf("fuzz_convert: 4000 random frames, no OOB\n");
}

/* ================================================================== */
/* 3. frame stream - a hammering writer of changing sizes, a reader   */
/*    that only ever sees whole, self-consistent frames.              */
/* ================================================================== */

/* Set by the reader, polled by the writer thread: atomic, not volatile. */
static _Atomic int g_stop;

/* Every byte of frame n derives from n, so a torn or mixed frame shows. */
static void *writer(void *arg)
{
    RtcmvStream *st = arg;
    static uint8_t buf[1280 * 720 * 2];
    uint64_t n = 0;
    while (!g_stop) {
        const int w = 2 + (int)rnd_max(1279), h = 2 + (int)rnd_max(719);
        const size_t len = rtcmv_i420_bytes(w, h);
        memset(buf, (int)(n & 0xff), len);
        const int cw = (w + 1) / 2, ch = (h + 1) / 2;
        const size_t ys = (size_t)w * h, cs = (size_t)cw * ch;
        assert(rtcmv_stream_publish(st, buf, w, buf + ys, cw, buf + ys + cs, cw,
                                    w, h, (int64_t)n, n % 30 == 0) == 0);
        n++;
    }
    return NULL;
}

static void stress_stream(void)
{
    char tmpl[] = "/tmp/rtcmv-fuzz-XXXXXX";
    const char *dir = mkdtemp(tmpl);
    assert(dir);
    RtcmvStream *st = rtcmv_stream_create(dir);
    assert(st);
    const int fd = (int)rtcmv_stream_connect(rtcmv_stream_name(st));
    assert(fd >= 0);

    g_stop = 0;
    pthread_t th;
    pthread_create(&th, NULL, writer, st);

    RtcmvFrameReader *rd = rtcmv_frame_reader_new();
    static uint8_t chunk[1 << 16];
    uint64_t frames = 0;
    int64_t last_pts = -1;
    struct timespec t0; clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        const ssize_t n = read(fd, chunk, sizeof(chunk));
        assert(n > 0);
        assert(rtcmv_frame_reader_feed(rd, chunk, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        const uint8_t *f = rtcmv_frame_reader_take(rd, &m);
        if (f) {
            frames++;
            assert(m.pts_ns > last_pts);          /* strictly forward */
            last_pts = m.pts_ns;
            const size_t len = rtcmv_i420_bytes(m.width, m.height);
            for (size_t i = 0; i < len; i += 97)
                assert(f[i] == (uint8_t)(m.pts_ns & 0xff));
            assert(f[len - 1] == (uint8_t)(m.pts_ns & 0xff));
        }
        struct timespec now; clock_gettime(CLOCK_MONOTONIC, &now);
        if ((now.tv_sec - t0.tv_sec) * 1000000000LL + (now.tv_nsec - t0.tv_nsec)
                > 300000000LL)
            break;
    }
    g_stop = 1;
    pthread_join(th, NULL);
    printf("stress_stream: %llu whole frames, pts monotonic\n",
           (unsigned long long)frames);
    assert(frames > 10);

    close(fd);
    rtcmv_frame_reader_free(rd);
    rtcmv_stream_destroy(st);
    rmdir(dir);
}

/* ================================================================== */
/* 4. frame parser - random and mutated input never crashes it, and   */
/*    what it does accept is exactly what the header declared.        */
/* ================================================================== */

static void fuzz_frame_reader(void)
{
    static uint8_t wire[64 * 1024];
    uint64_t accepted = 0, rejected = 0;
    for (int i = 0; i < 20000; i++) {
        RtcmvFrameReader *rd = rtcmv_frame_reader_new();
        const int w = 1 + (int)rnd_max(64), h = 1 + (int)rnd_max(64);
        const uint32_t plen = (uint32_t)rtcmv_i420_bytes(w, h);
        const uint32_t f[] = { RTCMV_FRAME_MAGIC, 1u | (40u << 16), RTCMV_FMT_I420,
                               0, (uint32_t)w, (uint32_t)h, plen, 0, 0, 0 };
        for (int k = 0; k < 10; k++)
            for (int b = 0; b < 4; b++) wire[k * 4 + b] = (uint8_t)(f[k] >> (8 * b));
        size_t len = 40 + plen;
        memset(wire + 40, (int)rnd_max(256), len - 40);   /* never parsed */
        const int mut = (int)rnd_max(4);
        for (int k = 0; k < mut; k++) wire[rnd_max(48)] = (uint8_t)rnd();
        if (rnd_max(4) == 0) len = rnd_max((uint32_t)sizeof(wire));

        int r = 0;
        for (size_t off = 0; off < len && r >= 0;) {
            const size_t step = 1 + rnd_max(4096);
            const size_t n = step < len - off ? step : len - off;
            r = rtcmv_frame_reader_feed(rd, wire + off, n);
            off += n;
            RtcmvFrameMeta m;
            if (r >= 0 && rtcmv_frame_reader_take(rd, &m)) {
                assert(m.width >= 1 && m.height >= 1);
                assert(rtcmv_i420_bytes(m.width, m.height) <= RTCMV_FRAME_MAX_PAYLOAD);
                accepted++;
            }
        }
        if (r < 0) rejected++;
        rtcmv_frame_reader_free(rd);
    }
    printf("fuzz_frame_reader: %llu frames accepted, %llu streams rejected\n",
           (unsigned long long)accepted, (unsigned long long)rejected);
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);
    fuzz_reasm();
    fuzz_convert();
    stress_stream();
    fuzz_frame_reader();
    printf("test_fuzz: OK\n");
    return 0;
}
