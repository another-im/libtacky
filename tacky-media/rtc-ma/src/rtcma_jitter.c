#include "rtcma_internal.h"

#include <stddef.h>
#include <string.h>

/* speexdsp calls this whenever it lets go of a packet it was holding: one
 * it dropped as too old on a put, one it evicted for room, or every one on
 * a reset. The payload is a pool slot, so letting go of it means marking
 * the slot free; the callback also has to exist, since a non-NULL destroy
 * is what selects zero-copy mode. Only ever called from inside a
 * jitter_buffer_* call, so under the adapter's lock. */
static void slot_release(void *data)
{
    RtcmaJitterSlot *s = (RtcmaJitterSlot *)((char *)data
                                             - offsetof(RtcmaJitterSlot, data));
    s->live = false;
}

/* Signed timestamp comparisons, as speexdsp's LT32 / GE32 / LE32. */
static bool ts_lt(uint32_t a, uint32_t b) { return (int32_t)(a - b) < 0; }

/* A slot speexdsp is no longer holding, or -1. Starts the search where the
 * last one ended, so a stream in steady state finds one at once. */
static int free_slot(RtcmaJitter *j)
{
    for (int n = 0; n < RTCMA_JITTER_SLOTS; ++n) {
        int i = (j->next_slot + n) % RTCMA_JITTER_SLOTS;
        if (!j->pool[i].live) {
            j->next_slot = (i + 1) % RTCMA_JITTER_SLOTS;
            return i;
        }
    }
    return -1;
}

/* Find the payload stamped `timestamp` among the packets we still hold, so
 * a concealed gap can be recovered from the FEC data in the packet that
 * follows it. Reads the pool directly rather than asking speexdsp for the
 * packet: a second jitter_buffer_get would move the play head, and on a
 * miss it would move it over audio nobody ever emitted. Copies out because
 * the slot goes back to the pool once speexdsp lets go of the packet. */
static int lookahead_payload(RtcmaJitter *j, uint32_t timestamp,
                             uint8_t *out_buf, int out_buf_cap)
{
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) {
        if (!j->pool[i].live || j->pool[i].ts != timestamp) continue;
        int len = j->pool[i].len;
        if (len > out_buf_cap) return 0;
        memcpy(out_buf, j->pool[i].data, (size_t)len);
        return len;
    }
    return 0;
}

/* Closest stored timestamp to `wanted`, for working out whether a failed
 * lookahead means the packet is absent or means our play grid has drifted
 * off the peer's. Returns false when the pool is empty. */
static bool nearest_payload_ts(RtcmaJitter *j, uint32_t wanted,
                               uint32_t *out_ts, int32_t *out_delta)
{
    bool    found    = false;
    int32_t best     = 0;
    int64_t best_mag = 0;
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) {
        if (!j->pool[i].live) continue;
        int32_t d   = (int32_t)(j->pool[i].ts - wanted);
        int64_t mag = d < 0 ? -(int64_t)d : (int64_t)d;
        if (!found || mag < best_mag) {
            best     = d;
            best_mag = mag;
            *out_ts  = j->pool[i].ts;
            found    = true;
        }
    }
    *out_delta = best;
    return found;
}

int rtcma_jitter_init(RtcmaJitter *j, int frame_samples)
{
    memset(j, 0, sizeof(*j));
    pthread_mutex_init(&j->lock, NULL);

    j->frame_samples = frame_samples;
    j->jb = RTCMA_FAULT(RTCMA_FAULT_JITTER_INIT)
        ? NULL : jitter_buffer_init(frame_samples);
    if (!j->jb) {
        pthread_mutex_destroy(&j->lock);
        return -1;
    }
    jitter_buffer_ctl(j->jb, JITTER_BUFFER_SET_DESTROY_CALLBACK,
                      (void *)slot_release);

    /* A floor under whatever depth the estimator picks. At the default of
     * zero it plays at the live edge with about one frame of lookahead, so
     * any interruption in delivery starves it at once - measured on a real
     * call, every concealed gap was the queue running empty rather than a
     * packet going missing, in runs of one to seventeen frames.
     *
     * Three frames covers the short runs outright, which beats concealing
     * them however well. It does not touch the occasional multi-hundred
     * millisecond stall: buying those would cost more latency than the
     * glitch does. */
    spx_int32_t margin = 3 * frame_samples;
    jitter_buffer_ctl(j->jb, JITTER_BUFFER_SET_MARGIN, &margin);
    return 0;
}

void rtcma_jitter_destroy(RtcmaJitter *j)
{
    if (j->jb) {
        jitter_buffer_destroy(j->jb);
        j->jb = NULL;
    }
    pthread_mutex_destroy(&j->lock);
}

bool rtcma_jitter_put(RtcmaJitter *j, uint32_t timestamp, uint16_t seq,
                      const uint8_t *payload, int len, int span)
{
    pthread_mutex_lock(&j->lock);

    if (len <= 0 || len > RTCMA_JITTER_MAX_PAYLOAD || span <= 0) {
        j->stat_put_reject++;
        pthread_mutex_unlock(&j->lock);
        return false;
    }

    int idx = free_slot(j);
    if (idx < 0) {
        /* Every slot is still speexdsp's. It never holds more than the
         * pool less one, so this is a bookkeeping fault, not load; the
         * packet is dropped rather than written over one it may still
         * return. */
        j->stat_put_full++;
        bool first = !j->logged_full;
        j->logged_full = true;
        pthread_mutex_unlock(&j->lock);
        if (first) {
            rtcma_log(RTCMA_LOG_ERROR,
                      "jitter pool has no free slot: dropping seq=%u ts=%u "
                      "(further drops are counted, not logged)",
                      (unsigned)seq, timestamp);
        }
        return false;
    }
    RtcmaJitterSlot *slot = &j->pool[idx];
    memcpy(slot->data, payload, (size_t)len);
    slot->ts   = timestamp;
    slot->len  = len;
    slot->span = span;
    slot->live = true;

    JitterBufferPacket p;
    p.data      = (char *)slot->data;
    p.len       = (spx_uint32_t)len;
    p.timestamp = timestamp;
    p.span      = (spx_uint32_t)span;
    p.sequence  = seq;
    p.user_data = 0;
    jitter_buffer_put(j->jb, &p);
    j->stat_put++;

    uint32_t play_ts = (uint32_t)jitter_buffer_get_pointer_timestamp(j->jb);
    int32_t  ahead   = (int32_t)(timestamp - play_ts);

    /* speexdsp stores a packet only if it is not hopelessly late, that is
     * if timestamp + span + delay_step reaches its play point, and when it
     * refuses one it does not call destroy: the slot would stay live for
     * ever. Take back the slot of this packet alone, by the negation of
     * that same test (speexdsp's GE32, on the same play point: a put does
     * not move it). Every other live slot is one speexdsp holds, or gave
     * back through destroy, and is left alone: a sweep over the whole pool
     * by this test freed a packet speexdsp had stored during a resync that
     * ends within delay_step of 2^31 samples ahead of the play point, where
     * speexdsp's own expiry test and this one disagree under int32 wrap,
     * and the next put then reused the slot under it. While the buffer is
     * resynchronising after a reset (play point zero) it stores everything,
     * so there is nothing to take back then. */
    if (play_ts != 0 && slot->live) {
        spx_int32_t step = 0;
        jitter_buffer_ctl(j->jb, JITTER_BUFFER_GET_DELAY_STEP, &step);
        if (ts_lt(timestamp + (uint32_t)span + (uint32_t)step, play_ts))
            slot->live = false;
    }

    pthread_mutex_unlock(&j->lock);

    rtcma_log(RTCMA_LOG_VERBOSE,
              "put seq=%u ts=%u span=%d len=%d, %+d samples from the play "
              "point", (unsigned)seq, timestamp, span, len, (int)ahead);
    return true;
}

RtcmaJitterResult rtcma_jitter_get(RtcmaJitter *j, uint8_t *out_buf,
                                   int out_buf_cap, int *out_len,
                                   int *out_span, int *out_skip)
{
    *out_len  = 0;
    *out_span = 0;
    *out_skip = 0;

    pthread_mutex_lock(&j->lock);

    /* A packet held back by the previous call plays now. Its clock already
     * counted that packet as audio we were sitting on, so report the
     * handover instead of ticking a fresh period. */
    if (j->held) {
        int len = j->held_len;
        if (len > out_buf_cap) len = out_buf_cap;
        memcpy(out_buf, j->held_buf, (size_t)len);
        *out_len = len;
        j->held  = false;
        jitter_buffer_remaining_span(j->jb, 0);
        j->stat_frame++;
        pthread_mutex_unlock(&j->lock);
        return RTCMA_JITTER_FRAME;
    }

    /* Tracing state, gathered under the lock and emitted once it is
     * released so the audio thread never logs while holding it. */
    bool     diag_miss = false, diag_have_near = false, diag_tick = false;
    uint32_t diag_want = 0, diag_near = 0, diag_at = 0;
    int32_t  diag_delta = 0;
    int      diag_queued = 0, diag_depth = 0;

    JitterBufferPacket p;
    memset(&p, 0, sizeof(p));
    spx_int32_t offset = 0;

    int rc = jitter_buffer_get(j->jb, &p, j->frame_samples, &offset);
    jitter_buffer_tick(j->jb);

    RtcmaJitterResult result;
    if (rc == JITTER_BUFFER_OK) {
        /* In zero-copy mode the packet comes back as the slot pointer and
         * speexdsp forgets it without a destroy call, so the slot is ours
         * now: take what is needed and free it. */
        int len = (int)p.len;
        if (len > out_buf_cap) len = out_buf_cap;
        memcpy(out_buf, p.data, (size_t)len);
        *out_len = len;

        if (offset > 0) {
            /* The packet starts after the point we are playing from, so
             * there is a gap in front of it. Conceal the gap now and keep
             * the packet for the next pull. It is also what carries the
             * gap's FEC data, which is why it goes out now as well. */
            memcpy(j->held_buf, p.data, (size_t)len);
            j->held     = true;
            j->held_len = len;
            *out_span   = offset;
            j->stat_conceal++;
            j->stat_conceal_fec++;
            result = RTCMA_JITTER_CONCEAL;
        } else {
            /* A packet that starts before the play point overlaps audio
             * already emitted; the decoder still has to run over the whole
             * frame, so the caller drops the overlap afterwards. */
            *out_skip = -offset;
            j->stat_frame++;
            result = RTCMA_JITTER_FRAME;
        }
        slot_release(p.data);
    } else if (rc == JITTER_BUFFER_INSERTION) {
        *out_span = (int)p.span;
        j->stat_stretch++;
        result = RTCMA_JITTER_STRETCH;
    } else {
        /* JITTER_BUFFER_MISSING. A span of zero means the buffer has
         * nothing at all yet and has not picked a play point, which is
         * silence rather than a gap in a stream. */
        *out_span = (int)p.span;
        if (*out_span <= 0) {
            result = RTCMA_JITTER_SILENT;
        } else {
            j->stat_conceal++;
            /* p.timestamp is where the gap starts; the packet after it is
             * one span further on. */
            uint32_t want = p.timestamp + (uint32_t)*out_span;
            *out_len = lookahead_payload(j, want, out_buf, out_buf_cap);
            if (*out_len > 0) {
                j->stat_conceal_fec++;
            } else {
                /* Distinguish a gap in a stream that is still flowing from
                 * one where the queue has run dry. Dry means the successor
                 * is not here yet, which on a real link is usually delivery
                 * running late rather than the packet being lost, so depth
                 * helps where FEC cannot. */
                spx_int32_t queued = 0;
                jitter_buffer_ctl(j->jb, JITTER_BUFFER_GET_AVAILABLE_COUNT,
                                  &queued);
                if (queued <= 0) j->stat_conceal_dry++;

                diag_miss      = true;
                diag_want      = want;
                diag_queued    = (int)queued;
                diag_at        = p.timestamp;
                diag_have_near = nearest_payload_ts(j, want,
                                                    &diag_near, &diag_delta);
            }
            result = RTCMA_JITTER_CONCEAL;
        }
    }

    /* Every 250 pulls is about five seconds of playback. */
    if (++j->gets % 250 == 0) {
        spx_int32_t queued = 0;
        jitter_buffer_ctl(j->jb, JITTER_BUFFER_GET_AVAILABLE_COUNT, &queued);
        uint32_t near_ts = 0;
        int32_t  near_d  = 0;
        diag_tick   = true;
        diag_queued = (int)queued;
        diag_at     = (uint32_t)jitter_buffer_get_pointer_timestamp(j->jb);
        diag_depth  = nearest_payload_ts(j, diag_at, &near_ts, &near_d)
                    ? near_d : 0;
    }

    pthread_mutex_unlock(&j->lock);

    if (diag_miss) {
        if (diag_have_near) {
            rtcma_log(RTCMA_LOG_DEBUG,
                      "conceal at ts=%u: want successor ts=%u, absent; "
                      "queued=%d nearest stored ts=%u (%+d samples)",
                      diag_at, diag_want, diag_queued, diag_near,
                      (int)diag_delta);
        } else {
            rtcma_log(RTCMA_LOG_DEBUG,
                      "conceal at ts=%u: want successor ts=%u, pool empty; "
                      "queued=%d",
                      diag_at, diag_want, diag_queued);
        }
    }
    if (diag_tick) {
        rtcma_log(RTCMA_LOG_DEBUG,
                  "jitter at ts=%u: queued=%d nearest%+d samples away; "
                  "frame=%llu conceal=%llu fec=%llu dry=%llu stretch=%llu",
                  diag_at, diag_queued, (int)diag_depth,
                  (unsigned long long)j->stat_frame,
                  (unsigned long long)j->stat_conceal,
                  (unsigned long long)j->stat_conceal_fec,
                  (unsigned long long)j->stat_conceal_dry,
                  (unsigned long long)j->stat_stretch);
    }
    return result;
}
