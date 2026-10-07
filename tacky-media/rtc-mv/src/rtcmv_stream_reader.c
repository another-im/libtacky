/* Incremental parser for a frame stream (layout in rtcmv.h). Keeps the
 * newest completed frame; one being filled reuses the other buffer. */

#include "rtcmv_internal.h"

#include <stdlib.h>
#include <string.h>

enum { PH_HEADER, PH_SKIP, PH_BODY };

struct RtcmvFrameReader {
    int            phase;
    uint8_t        hdr[RTCMV_FRAME_HEADER_BYTES];
    size_t         hdr_got;
    size_t         skip;

    RtcmvFrameMeta cur_meta;
    uint8_t       *cur;
    size_t         cur_cap, cur_len, cur_got;

    RtcmvFrameMeta done_meta;
    uint8_t       *done;
    size_t         done_cap;
    int            have_new;
};

static uint16_t get_u16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t get_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}
static uint64_t get_u64(const uint8_t *p)
{
    return (uint64_t)get_u32(p) | ((uint64_t)get_u32(p + 4) << 32);
}

RtcmvFrameReader *rtcmv_frame_reader_new(void)
{
    return calloc(1, sizeof(RtcmvFrameReader));
}

void rtcmv_frame_reader_free(RtcmvFrameReader *r)
{
    if (!r) return;
    free(r->cur);
    free(r->done);
    free(r);
}

static int parse_header(RtcmvFrameReader *r)
{
    const uint8_t *h = r->hdr;
    const uint16_t hlen = get_u16(h + 6);
    const uint32_t w = get_u32(h + 16), ht = get_u32(h + 20);
    const uint32_t plen = get_u32(h + 24);
    if (get_u32(h) != RTCMV_FRAME_MAGIC || get_u16(h + 4) != RTCMV_FRAME_VERSION ||
        hlen < RTCMV_FRAME_HEADER_BYTES || get_u32(h + 8) != RTCMV_FMT_I420 ||
        w == 0 || ht == 0 || w > 16384 || ht > 16384 ||
        plen > RTCMV_FRAME_MAX_PAYLOAD || plen != rtcmv_i420_bytes((int)w, (int)ht))
        return -1;
    if (plen > r->cur_cap) {
        uint8_t *nb = realloc(r->cur, plen);
        if (!nb) return -1;
        r->cur = nb;
        r->cur_cap = plen;
    }
    r->cur_meta.format   = RTCMV_FMT_I420;
    r->cur_meta.keyframe = (get_u32(h + 12) & 1u) ? 1 : 0;
    r->cur_meta.width    = (int)w;
    r->cur_meta.height   = (int)ht;
    r->cur_meta.pts_ns   = (int64_t)get_u64(h + 32);
    r->cur_len = plen;
    r->cur_got = 0;
    r->skip = hlen - RTCMV_FRAME_HEADER_BYTES;
    return 0;
}

int rtcmv_frame_reader_feed(RtcmvFrameReader *r, const uint8_t *data, size_t len)
{
    if (!r || (!data && len)) return -1;
    int frames = 0;
    while (len > 0) {
        size_t n;
        switch (r->phase) {
        case PH_HEADER:
            n = RTCMV_FRAME_HEADER_BYTES - r->hdr_got;
            if (n > len) n = len;
            memcpy(r->hdr + r->hdr_got, data, n);
            r->hdr_got += n;
            if (r->hdr_got == RTCMV_FRAME_HEADER_BYTES) {
                if (parse_header(r) != 0) return -1;
                r->hdr_got = 0;
                r->phase = r->skip ? PH_SKIP : PH_BODY;
            }
            break;
        case PH_SKIP:
            n = r->skip < len ? r->skip : len;
            r->skip -= n;
            if (!r->skip) r->phase = PH_BODY;
            break;
        default:
            n = r->cur_len - r->cur_got;
            if (n > len) n = len;
            memcpy(r->cur + r->cur_got, data, n);
            r->cur_got += n;
            if (r->cur_got == r->cur_len) {
                uint8_t *tb = r->done;
                size_t   tc = r->done_cap;
                r->done = r->cur;
                r->done_cap = r->cur_cap;
                r->done_meta = r->cur_meta;
                r->cur = tb;
                r->cur_cap = tc;
                r->have_new = 1;
                r->phase = PH_HEADER;
                frames++;
            }
            break;
        }
        data += n;
        len -= n;
    }
    return frames;
}

const uint8_t *rtcmv_frame_reader_take(RtcmvFrameReader *r, RtcmvFrameMeta *meta)
{
    if (!r || !r->have_new) return NULL;
    r->have_new = 0;
    if (meta) *meta = r->done_meta;
    return r->done;
}
