/* rtc-mv's frame stream reader (rtcmv_stream_reader.c), the parser a
 * renderer -- tacky::media::view among them -- runs over the bytes it
 * reads off a stream socket. The writer is ours, but the socket is a
 * file anyone of the same uid can bind first. fuzz.mk builds it with ASan
 * and UBSan; a sanitizer report or a failed assert is a finding.
 *
 * Input: [n] [n x u16 LE split points] then the stream's bytes, fed in
 * the pieces the points cut (reads fall anywhere), a frame taken after
 * every piece. What is taken must be as rtcmv.h describes: an I420 frame
 * of the size its header gave, inside the bounds the reader enforces. The
 * same bytes fed whole complete as many frames, and the last is the same. */
#include "rtcmv_internal.h"

#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

typedef struct {
    int      frames;
    int      failed;
    int      have;
    RtcmvFrameMeta meta;
    uint64_t sum;
} Run;

static void check(const uint8_t *frame, const RtcmvFrameMeta *m, Run *r)
{
    assert(m->width > 0 && m->height > 0 && m->width <= 16384 && m->height <= 16384);
    assert(m->format == RTCMV_FMT_I420);
    const size_t n = rtcmv_i420_bytes(m->width, m->height);
    assert(n > 0 && n <= RTCMV_FRAME_MAX_PAYLOAD);
    /* Touch the first and last byte of the planes: the sanitizer sees a
     * buffer shorter than the header said. */
    r->sum += frame[0] + frame[n - 1];
    r->have = 1;
    r->meta = *m;
}

static void run(const uint8_t *bytes, size_t len, const size_t *cuts, int ncuts, Run *r)
{
    memset(r, 0, sizeof(*r));
    RtcmvFrameReader *rd = rtcmv_frame_reader_new();
    assert(rd);
    size_t at = 0;
    for (int i = 0; i <= ncuts && !r->failed; i++) {
        const size_t end = i < ncuts ? cuts[i] : len;
        /* Exact-sized pieces, as a read() fills them. */
        uint8_t *piece = malloc(end - at ? end - at : 1);
        assert(piece);
        memcpy(piece, bytes + at, end - at);
        const int got = rtcmv_frame_reader_feed(rd, piece, end - at);
        free(piece);
        if (got < 0) {
            r->failed = 1;
            break;
        }
        r->frames += got;
        RtcmvFrameMeta m;
        const uint8_t *frame = rtcmv_frame_reader_take(rd, &m);
        assert((frame != NULL) == (got > 0));
        if (frame) check(frame, &m, r);
        assert(rtcmv_frame_reader_take(rd, &m) == NULL);
        at = end;
    }
    rtcmv_frame_reader_free(rd);
}

static int cmp(const void *a, const void *b)
{
    const size_t x = *(const size_t *)a, y = *(const size_t *)b;
    return x < y ? -1 : x > y;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    if (size < 1) return 0;
    int n = data[0] % 16;
    data++; size--;
    if (size < (size_t)n * 2) return 0;
    size_t cuts[16];
    const uint8_t *bytes = data + n * 2;
    const size_t len = size - (size_t)n * 2;
    for (int i = 0; i < n; i++)
        cuts[i] = len ? (((size_t)data[2 * i] | ((size_t)data[2 * i + 1] << 8)) % (len + 1)) : 0;
    qsort(cuts, (size_t)n, sizeof(cuts[0]), cmp);

    Run split, whole;
    run(bytes, len, cuts, n, &split);
    run(bytes, len, NULL, 0, &whole);
    /* A malformed header ends the stream wherever it falls; before it, the
     * same frames completed either way. */
    assert(split.failed == whole.failed);
    if (!whole.failed) {
        assert(split.frames == whole.frames);
        assert(split.have == whole.have);
        if (whole.have)
            assert(memcmp(&split.meta, &whole.meta, sizeof(whole.meta)) == 0);
    }
    return 0;
}
