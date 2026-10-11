/* RFC 7741 (VP8) payload descriptor and RTP framing, both ways, plus a
 * bounded-reorder frame reassembler. The RFC 3550 header itself is
 * parsed by the vendored rtp_hdr.h, shared with rtc-ma. No external
 * deps - this is the same "build the packets ourselves, no
 * libdatachannel media handler" approach rtc-ma uses for Opus. */

#include "rtcmv_internal.h"
#include "rtp_hdr.h"

#include <stdlib.h>
#include <string.h>

/* ---------------------------------------------------------------- */
/* Header build + packetize                                         */
/* ---------------------------------------------------------------- */

void rtcmv_rtp_build_header(uint8_t out[RTCMV_RTP_HDR_LEN],
                            uint8_t pt, uint16_t seq, uint32_t ts,
                            uint32_t ssrc, int marker)
{
    out[0] = 0x80;                                   /* V=2, P=0, X=0, CC=0 */
    out[1] = (uint8_t)((marker ? 0x80 : 0x00) | (pt & 0x7F));
    out[2] = (uint8_t)(seq >> 8);
    out[3] = (uint8_t)(seq & 0xFF);
    out[4] = (uint8_t)(ts >> 24);
    out[5] = (uint8_t)(ts >> 16);
    out[6] = (uint8_t)(ts >> 8);
    out[7] = (uint8_t)(ts & 0xFF);
    out[8]  = (uint8_t)(ssrc >> 24);
    out[9]  = (uint8_t)(ssrc >> 16);
    out[10] = (uint8_t)(ssrc >> 8);
    out[11] = (uint8_t)(ssrc & 0xFF);
}

int rtcmv_rtp_packetize(const uint8_t *frame, size_t frame_len,
                        int is_keyframe, uint32_t ssrc, uint8_t pt,
                        uint16_t *seq_io, uint32_t timestamp,
                        size_t mtu_payload,
                        rtcmv_emit_fn emit, void *ud)
{
    (void)is_keyframe;   /* keyframe flag is derivable from the payload  */
    if (!frame || !seq_io || !emit || frame_len == 0) return -1;
    if (mtu_payload <= RTCMV_VP8_DESC_MIN + 8) mtu_payload = RTCMV_DEFAULT_MTU_PAYLOAD;
    /* pkt holds a header and RTCMV_RTP_MAX_PKT after it. */
    if (mtu_payload > RTCMV_RTP_MAX_PKT) mtu_payload = RTCMV_RTP_MAX_PKT;

    const size_t media_per_pkt = mtu_payload - RTCMV_VP8_DESC_MIN;
    uint8_t pkt[RTCMV_RTP_HDR_LEN + RTCMV_RTP_MAX_PKT];
    size_t  off = 0;
    int     count = 0;

    while (off < frame_len) {
        size_t chunk = frame_len - off;
        if (chunk > media_per_pkt) chunk = media_per_pkt;
        const int last = (off + chunk >= frame_len);

        rtcmv_rtp_build_header(pkt, pt, *seq_io, timestamp, ssrc, last);
        /* VP8 descriptor: X=0,R=0,N=0, S = start-of-frame, PID = 0. */
        pkt[RTCMV_RTP_HDR_LEN] = (off == 0) ? 0x10 : 0x00;
        memcpy(pkt + RTCMV_RTP_HDR_LEN + RTCMV_VP8_DESC_MIN, frame + off, chunk);

        emit(pkt, RTCMV_RTP_HDR_LEN + RTCMV_VP8_DESC_MIN + chunk, ud);
        (*seq_io)++;
        off += chunk;
        count++;
    }
    return count;
}

/* ---------------------------------------------------------------- */
/* Parse                                                            */
/* ---------------------------------------------------------------- */

int rtcmv_rtp_padding_only(const uint8_t *pkt, size_t len, uint16_t *seq, uint32_t *ssrc)
{
    if (!pkt || len < RTCMV_RTP_HDR_LEN || (pkt[0] >> 6) != 2 || !(pkt[0] & 0x20)) return 0;
    size_t hdr = RTCMV_RTP_HDR_LEN + (size_t)(pkt[0] & 0x0F) * 4;
    if (len < hdr) return 0;
    if (pkt[0] & 0x10) {
        if (len - hdr < 4) return 0;
        const size_t words = ((size_t)pkt[hdr + 2] << 8) | pkt[hdr + 3];
        if ((len - hdr - 4) / 4 < words) return 0;
        hdr += 4 + words * 4;
    }
    const size_t pad = pkt[len - 1];
    if (len <= hdr || pad == 0 || len - hdr != pad) return 0;
    if (seq) *seq = (uint16_t)(((uint16_t)pkt[2] << 8) | pkt[3]);
    if (ssrc) *ssrc = ((uint32_t)pkt[8] << 24) | ((uint32_t)pkt[9] << 16) |
                      ((uint32_t)pkt[10] << 8) | pkt[11];
    return 1;
}

int rtcmv_rtp_parse(const uint8_t *pkt, size_t len, RtcmvRtpView *out)
{
    if (!out) return -1;

    RtpHdr h;
    if (rtp_hdr_parse(pkt, len, &h) != 0) return -1;
    if (h.payload_len < RTCMV_VP8_DESC_MIN) return -1;

    const uint8_t *pd = pkt + h.payload_off;
    size_t         pdlen = h.payload_len;

    /* VP8 payload descriptor (RFC 7741 4.2). Every branch bounds-checks
     * `d` against pdlen *before* it can advance past it - an off-by-one
     * here underflows payload_len and walks memcpy off the end. */
    size_t d = 1;
    const uint8_t b0 = pd[0];
    if (b0 & 0x80) {                                   /* X: extension    */
        if (pdlen < 2) return -1;
        const uint8_t b1 = pd[1];
        d = 2;
        if (b1 & 0x80) {                               /* I: PictureID    */
            if (pdlen < d + 1) return -1;
            const size_t pid = (pd[d] & 0x80) ? 2 : 1; /* M bit -> 15-bit */
            if (pdlen < d + pid) return -1;
            d += pid;
        }
        if (b1 & 0x40) { if (pdlen < d + 1) return -1; d += 1; } /* L: TL0PICIDX */
        if (b1 & 0x30) { if (pdlen < d + 1) return -1; d += 1; } /* T and/or K   */
    }
    if (d >= pdlen) return -1;                         /* empty / overrun */

    const size_t payload_len = pdlen - d;
    if (payload_len > RTCMV_RTP_MAX_PKT) return -1;    /* absurd - reject  */

    out->seq        = h.seq;
    out->timestamp  = h.timestamp;
    out->ssrc       = h.ssrc;
    out->pt         = h.pt;
    out->marker     = h.marker;
    out->start_of_partition = ((b0 & 0x10) && (b0 & 0x07) == 0) ? 1 : 0;
    out->payload     = pd + d;
    out->payload_len = payload_len;
    return 0;
}

/* ---------------------------------------------------------------- */
/* Reassembly - in-order fast path + bounded reorder stash.         */
/* ---------------------------------------------------------------- */

struct RtcmvReasm {
    RtcmvReasmSink sink;

    int      have;              /* a frame is in progress                */
    uint32_t ts;
    uint16_t next_seq;          /* seq we expect to append next          */
    uint8_t  buf[RTCMV_REASM_MAX_FRAME];
    size_t   len;
    int      overflow;          /* frame exceeded MAX_FRAME - drop it    */

    /* reorder stash - also holds continuation packets that arrived
     * before this frame's start packet. */
    struct {
        int      valid;
        uint16_t seq;
        uint32_t ts;
        int      marker;
        int      start;         /* a frame's first packet                */
        uint8_t  data[RTCMV_RTP_MAX_PKT];
        size_t   dlen;
    } pend[RTCMV_REASM_WINDOW];
    int pend_count;
    uint8_t  replay[RTCMV_RTP_MAX_PKT];   /* a stashed packet, pushed again */

    int      idle_nostart;      /* consecutive mid-frame pkts w/o a start */

    int      have_prev;         /* prev_next is where the next frame starts */
    uint16_t prev_next;
    uint32_t ssrc;
    RtcmvReasmStats stats;
    RtcmvLogRate lr_lost, lr_cap;   /* the peer-driven WARN lines below */
};

/* How many packets past the hole we'll wait for a straggler before
 * declaring the frame lost and asking for a keyframe. */
#define RTCMV_REASM_REORDER 32
/* The same once the hole is the frame's last gap: its marker came, or the
 * next frame's packets do (reordered across the frame boundary). Those
 * are held, and the frame given up only this many packets on; the held
 * ones then start the next frame. */
#define RTCMV_REASM_REORDER_TAIL 16

static int seq_cmp(uint16_t a, uint16_t b) { return (int16_t)(a - b); }

int rtcmv_kf_throttle(int64_t *last_ns, int64_t now_ns, int64_t min_gap_ns)
{
    if (!last_ns) return 1;
    if (*last_ns != 0 && now_ns - *last_ns < min_gap_ns) return 0;
    *last_ns = now_ns;
    return 1;
}

long long rtcmv_lograte(RtcmvLogRate *r, int64_t now_ns)
{
    if (++r->count > RTCMV_LOGRATE_BURST && now_ns - r->last_ns < 1000000000LL) {
        r->held++;
        return -1;
    }
    const long long held = (long long)r->held;
    r->held    = 0;
    r->last_ns = now_ns;
    return held;
}

void rtcmv_reasm_stats(const RtcmvReasm *r, RtcmvReasmStats *out)
{
    if (r && out) *out = r->stats;
}

static void reasm_req_key(RtcmvReasm *r)
{
    r->stats.keyframe_requests++;
    if (r->sink.request_keyframe) r->sink.request_keyframe(r->sink.ud);
}

RtcmvReasm *rtcmv_reasm_new(const RtcmvReasmSink *sink)
{
    RtcmvReasm *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    if (sink) r->sink = *sink;
    return r;
}

void rtcmv_reasm_free(RtcmvReasm *r) { free(r); }

static void reasm_clear_pend(RtcmvReasm *r)
{
    for (int i = 0; i < RTCMV_REASM_WINDOW; i++) r->pend[i].valid = 0;
    r->pend_count = 0;
}

void rtcmv_reasm_reset(RtcmvReasm *r)
{
    if (!r) return;
    r->have_prev = 0;
    r->have = 0;
    r->len = 0;
    r->overflow = 0;
    r->idle_nostart = 0;
    reasm_clear_pend(r);
}

/* The frame in progress is over, emitted or given up: what the stash
 * holds of it, or from before it, goes; a later frame's packets stay for
 * reasm_replay. */
static void reasm_end_frame(RtcmvReasm *r)
{
    for (int i = 0; i < RTCMV_REASM_WINDOW; i++) {
        if (r->pend[i].valid &&
            (r->pend[i].ts == r->ts || seq_cmp(r->pend[i].seq, r->next_seq) < 0)) {
            r->pend[i].valid = 0;
            r->pend_count--;
        }
    }
    r->have_prev = 0;
    r->have = 0;
    r->len = 0;
    r->overflow = 0;
    r->idle_nostart = 0;
}

static void reasm_give_up(RtcmvReasm *r)
{
    if (r->have) r->stats.frames_abandoned++;
    reasm_end_frame(r);
    reasm_req_key(r);
}

static void reasm_emit(RtcmvReasm *r)
{
    const uint16_t next = r->next_seq;
    const int complete = !r->overflow && r->len > 0;
    const int overflow = r->overflow;
    if (!r->overflow && r->len > 0 && r->sink.emit_frame) {
        /* RFC 7741 6.1: bit 0 of the first payload octet is the inverse
         * key-frame flag (0 => key frame). */
        const int keyframe = (r->buf[0] & 0x01) == 0;
        r->stats.frames_emitted++;
        r->sink.emit_frame(r->buf, r->len, keyframe, r->ts, r->sink.ud);
    }
    reasm_end_frame(r);
    if (complete) {
        r->have_prev = 1;
        r->prev_next = next;
    } else if (overflow) {
        /* A frame over the cap is a lost frame like any other: the
         * interframes after it reference it, and the reset above cleared
         * have_prev, so the gap check at the next start can't catch it.
         * Asking here shuts the receiver's gate until a keyframe is
         * admitted and sends the PLI; without it they decode against a
         * stale reference, silently, until the sender's next keyframe. */
        RTCMV_WARN_RATED(&r->lr_cap,
                         "frame ts=%u over the %d-byte reassembly cap: dropped",
                         r->ts, RTCMV_REASM_MAX_FRAME);
        r->stats.frames_abandoned++;
        reasm_req_key(r);
    }
}

static void reasm_append(RtcmvReasm *r, const uint8_t *p, size_t n)
{
    /* n is checked first, and against the buffer size not the remaining
     * space, so a wild n can't wrap r->len + n back into range. */
    if (n > RTCMV_REASM_MAX_FRAME || r->len > RTCMV_REASM_MAX_FRAME - n) {
        r->overflow = 1;
        return;
    }
    memcpy(r->buf + r->len, p, n);
    r->len += n;
}

/* Drop any stash entry of an earlier frame than the one starting at
 * `start` - one we can no longer place. A later frame's (held across the
 * frame boundary) stays. */
static void reasm_purge_foreign(RtcmvReasm *r, uint16_t start)
{
    for (int i = 0; i < RTCMV_REASM_WINDOW; i++) {
        if (r->pend[i].valid && r->pend[i].ts != r->ts && seq_cmp(r->pend[i].seq, start) < 0) {
            r->pend[i].valid = 0;
            r->pend_count--;
        }
    }
}

/* Pull the packet with seq == r->next_seq out of the stash and fold it
 * in, repeating while the chain is contiguous. */
static void reasm_drain_pend(RtcmvReasm *r)
{
    for (;;) {
        int hit = -1;
        for (int i = 0; i < RTCMV_REASM_WINDOW; i++) {
            if (r->pend[i].valid && r->pend[i].ts == r->ts &&
                r->pend[i].seq == r->next_seq) { hit = i; break; }
        }
        if (hit < 0) return;
        reasm_append(r, r->pend[hit].data, r->pend[hit].dlen);
        const int marker = r->pend[hit].marker;
        r->pend[hit].valid = 0;
        r->pend_count--;
        r->next_seq++;
        if (marker) { reasm_emit(r); return; }
    }
}

static void reasm_stash(RtcmvReasm *r, const RtcmvRtpView *v)
{
    if (v->payload_len > RTCMV_RTP_MAX_PKT) return;
    if (r->pend_count >= RTCMV_REASM_WINDOW) {
        if (r->have) reasm_give_up(r);   /* window blown mid-frame - reset */
        else         rtcmv_reasm_reset(r);
        return;
    }
    for (int i = 0; i < RTCMV_REASM_WINDOW; i++) {
        if (!r->pend[i].valid) {
            r->pend[i].valid  = 1;
            r->pend[i].seq    = v->seq;
            r->pend[i].ts     = v->timestamp;
            r->pend[i].marker = v->marker;
            r->pend[i].start  = v->start_of_partition;
            r->pend[i].dlen   = v->payload_len;
            memcpy(r->pend[i].data, v->payload, v->payload_len);
            r->pend_count++;
            return;
        }
    }
}

void rtcmv_reasm_note_seq(RtcmvReasm *r, uint16_t seq, uint32_t ssrc)
{
    if (!r || ssrc != r->ssrc) return;
    if (r->have) {
        if (seq == r->next_seq) {
            r->next_seq++;
            reasm_drain_pend(r);
        }
        return;
    }
    if (r->have_prev && seq == r->prev_next) r->prev_next++;
}

static void reasm_push1(RtcmvReasm *r, const RtcmvRtpView *v);

/* No frame in progress: the earliest frame start the stash holds (a later
 * frame's packets held while the one before waited for a straggler) is
 * pushed again, and with it the rest of that frame. */
static void reasm_replay(RtcmvReasm *r)
{
    while (!r->have && r->pend_count > 0) {
        int best = -1;
        for (int i = 0; i < RTCMV_REASM_WINDOW; i++)
            if (r->pend[i].valid && r->pend[i].start &&
                (best < 0 || seq_cmp(r->pend[i].seq, r->pend[best].seq) < 0))
                best = i;
        if (best < 0) return;
        RtcmvRtpView v;
        memset(&v, 0, sizeof(v));
        v.seq = r->pend[best].seq;
        v.timestamp = r->pend[best].ts;
        v.ssrc = r->ssrc;
        v.marker = r->pend[best].marker;
        v.start_of_partition = 1;
        v.payload_len = r->pend[best].dlen;
        memcpy(r->replay, r->pend[best].data, v.payload_len);
        v.payload = r->replay;
        r->pend[best].valid = 0;
        r->pend_count--;
        reasm_push1(r, &v);
    }
}

void rtcmv_reasm_push(RtcmvReasm *r, const RtcmvRtpView *v)
{
    if (!r || !v) return;
    reasm_push1(r, v);
    reasm_replay(r);
}

static void reasm_push1(RtcmvReasm *r, const RtcmvRtpView *v)
{
    if (!r->have) {
        if (!v->start_of_partition) {
            /* Stash continuation packets that beat their own start
             * packet; ask for a keyframe if that keeps happening. */
            reasm_stash(r, v);
            if (++r->idle_nostart >= 8) {
                r->idle_nostart = 0;
                reasm_req_key(r);
            }
            return;
        }
        r->idle_nostart = 0;
        /* An interframe after a gap depends on a frame we never got. */
        if (r->have_prev && v->ssrc == r->ssrc &&
            seq_cmp(v->seq, r->prev_next) > 0 && (v->payload[0] & 0x01)) {
            RTCMV_WARN_RATED(&r->lr_lost,
                             "frame lost between frames: seq %u, expected %u",
                             v->seq, r->prev_next);
            r->stats.frames_missing++;
            reasm_req_key(r);
        }
        r->have_prev = 0;
        r->ssrc     = v->ssrc;
        r->have     = 1;
        r->ts       = v->timestamp;
        r->next_seq = (uint16_t)(v->seq + 1);
        r->len      = 0;
        r->overflow = 0;
        reasm_purge_foreign(r, v->seq);
        reasm_append(r, v->payload, v->payload_len);
        if (v->marker) { reasm_emit(r); return; }
        reasm_drain_pend(r);
        return;
    }

    /* A frame is in progress. */
    const int rel = seq_cmp(v->seq, r->next_seq);
    if (v->timestamp != r->ts) {
        /* A later frame's packet with this one still open: a straggler of
         * this one may be on its way, reordered across the boundary, so
         * the packet is held for a few; past that, or one that cannot be
         * placed after this frame, and this frame is given up (its marker
         * lost, or a packet). What was held then starts the next. */
        if (rel > 0 && rel < RTCMV_REASM_REORDER_TAIL && v->ssrc == r->ssrc) {
            reasm_stash(r, v);
            return;
        }
        reasm_give_up(r);
        reasm_replay(r);
        reasm_push1(r, v);               /* re-evaluate as a fresh packet */
        return;
    }

    if (rel == 0) {
        reasm_append(r, v->payload, v->payload_len);
        r->next_seq++;
        if (v->marker) { reasm_emit(r); return; }
        reasm_drain_pend(r);
    } else if (rel > 0) {
        /* Future packet - reorder. Stash and wait, but not forever: a
         * straggler that never arrives (real loss) must not stall the
         * pipeline. Once we're well past the hole, or we've already
         * seen this frame's marker with the hole still open, give up
         * and ask for a keyframe. */
        reasm_stash(r, v);
        if (!r->have) return;                 /* stash reset us          */
        if (rel >= RTCMV_REASM_REORDER) { reasm_give_up(r); return; }
        /* The marker with the hole still open waits for the straggler
         * too, as long as the next frame's packets are held (above). */
        if (v->marker) reasm_drain_pend(r);
    }
    /* rel < 0: duplicate / already consumed - ignore. */
}
