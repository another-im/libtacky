/*
 * Unit test for the speexdsp jitter adapter - no libdatachannel, no audio,
 * no opus. Payloads are opaque to the buffer, so the tests tag them with
 * their timestamp and check ordering, gap handling, and the depth the
 * buffer settles at.
 *
 * The depth tests drive a tick model: one put and one get per playback
 * period, which is what the audio device callback does. The ring this
 * replaced only ever grew its play-out depth, so those two guard against
 * a buffer that buys latency on the first bad patch of network and never
 * gives it back.
 */

#include "rtcma_internal.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

#define FRAME 960                 /* 20 ms at 48 kHz */

static void tag(uint8_t *buf, uint32_t ts)
{
    buf[0] = (uint8_t)(ts >> 24);
    buf[1] = (uint8_t)(ts >> 16);
    buf[2] = (uint8_t)(ts >> 8);
    buf[3] = (uint8_t)ts;
}

static bool tag_matches(const uint8_t *buf, int len, uint32_t ts)
{
    return len >= 4
        && buf[0] == (uint8_t)(ts >> 24)
        && buf[1] == (uint8_t)(ts >> 16)
        && buf[2] == (uint8_t)(ts >> 8)
        && buf[3] == (uint8_t)ts;
}

static bool put_at(RtcmaJitter *j, uint32_t ts)
{
    uint8_t payload[16];
    tag(payload, ts);
    return rtcma_jitter_put(j, ts, (uint16_t)(ts / FRAME), payload,
                            sizeof(payload), FRAME);
}

/* Distance from the point the buffer is playing from to the newest thing
 * it has been handed, which is the latency it is holding. */
static int depth(RtcmaJitter *j, uint32_t newest_ts)
{
    return (int)(newest_ts + FRAME
                 - (uint32_t)jitter_buffer_get_pointer_timestamp(j->jb));
}

/* Left by the last pull, so the calls that care about them can look
 * without every other call site declaring out-params it ignores. */
static int last_span, last_skip;

static RtcmaJitterResult pull(RtcmaJitter *j, uint8_t *buf, int cap, int *len)
{
    return rtcma_jitter_get(j, buf, cap, len, &last_span, &last_skip);
}

static void test_silent_until_first_packet(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint8_t buf[64]; int len = 0;
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_SILENT);
    assert(len == 0);

    rtcma_jitter_destroy(&j);
    printf("  silent_until_first_packet: ok\n");
}

static void test_in_order(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    for (uint32_t i = 0; i < 6; ++i) assert(put_at(&j, 48000 + i * FRAME));

    for (uint32_t i = 0; i < 6; ++i) {
        uint8_t buf[64]; int len = 0;
        assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
        assert(tag_matches(buf, len, 48000 + i * FRAME));
    }
    assert(j.stat_conceal == 0);

    rtcma_jitter_destroy(&j);
    printf("  in_order: ok\n");
}

static void test_reorder(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    const uint32_t base = 90000;
    const int order[] = { 0, 3, 1, 2, 5, 4 };
    for (int i = 0; i < 6; ++i) assert(put_at(&j, base + (uint32_t)order[i] * FRAME));

    for (uint32_t i = 0; i < 6; ++i) {
        uint8_t buf[64]; int len = 0;
        assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
        assert(tag_matches(buf, len, base + i * FRAME));
    }

    rtcma_jitter_destroy(&j);
    printf("  reorder: ok\n");
}

/* A lost frame comes back as one conceal, carrying the packet that follows
 * the gap so the caller can recover it from that packet's FEC data. The
 * packet must still play in its own right on the pull after that. */
static void test_gap_conceals(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    /* Everything but the third frame arrives. */
    const uint32_t base = 7000;
    for (uint32_t i = 0; i < 6; ++i) {
        if (i == 2) continue;
        assert(put_at(&j, base + i * FRAME));
    }

    uint8_t buf[64]; int len = 0;

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, base));
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, base + FRAME));

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_CONCEAL);
    assert(len > 0);
    assert(tag_matches(buf, len, base + 3 * FRAME));

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, base + 3 * FRAME));
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, base + 4 * FRAME));

    assert(j.stat_conceal == 1);
    assert(j.stat_conceal_fec == 1);

    rtcma_jitter_destroy(&j);
    printf("  gap_conceals: ok\n");
}

/* No packet after the gap means nothing to recover from, and the caller
 * must be told so rather than handed a stale payload. */
static void test_gap_without_successor(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    const uint32_t base = 60000;
    assert(put_at(&j, base));
    assert(put_at(&j, base + FRAME));

    uint8_t buf[64]; int len = 0;
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_CONCEAL);
    assert(len == 0);
    assert(j.stat_conceal_fec == 0);

    rtcma_jitter_destroy(&j);
    printf("  gap_without_successor: ok\n");
}

/* Recovering a gap needs the packet after it to be in hand at the moment
 * the gap is concealed. test_gap_conceals loads every packet up front, so
 * it cannot see whether that holds once packets arrive one at a time -
 * and it does not hold at all if the buffer plays at the live edge. Drive
 * arrivals a packet per period, the way a call does. */
static void test_gap_recoverable_when_streaming(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint32_t ts = 200000;
    for (int tick = 0; tick < 2000; ++tick) {
        if (tick % 97 != 0) assert(put_at(&j, ts));
        ts += FRAME;
        uint8_t buf[64]; int len = 0;
        pull(&j, buf, sizeof(buf), &len);
    }

    assert(j.stat_conceal > 10);
    /* Allow a couple of stragglers: the first gap lands before the buffer
     * has settled, and a gap can coincide with one the estimator makes. */
    assert(j.stat_conceal_fec + 3 >= j.stat_conceal);

    rtcma_jitter_destroy(&j);
    printf("  gap_recoverable_when_streaming: %llu/%llu gaps recoverable: ok\n",
           (unsigned long long)j.stat_conceal_fec,
           (unsigned long long)j.stat_conceal);
}

/* The play point does not have to land on a packet boundary once a peer
 * changes frame duration mid-stream. A packet that starts behind the play
 * point overlaps audio already emitted, and the caller is told how much of
 * the decoded frame to drop. */
static void test_late_packet_overlaps_play_point(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    const uint32_t base = 30000;
    uint8_t buf[64]; int len = 0;

    assert(put_at(&j, base));
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(last_skip == 0);

    /* Nothing for the next period, so it conceals and moves on. */
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_CONCEAL);
    assert(last_span == FRAME);

    /* The frame it gave up on now turns up as a 40 ms packet, straddling
     * the point playback has already reached. */
    uint8_t payload[16];
    tag(payload, base + FRAME);
    assert(rtcma_jitter_put(&j, base + FRAME, 1, payload, sizeof(payload),
                            2 * FRAME));

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, base + FRAME));
    assert(last_skip == FRAME);   /* its first 20 ms was already concealed */

    rtcma_jitter_destroy(&j);
    printf("  late_packet_overlaps_play_point: ok\n");
}

/* The mirror case: the next packet starts after the play point, leaving a
 * gap in front of it. The gap plays first and the packet must still be
 * delivered whole on the pull after that, not dropped. */
static void test_packet_after_play_point_is_held(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    const uint32_t base = 40000;
    uint8_t buf[64]; int len = 0;

    assert(put_at(&j, base));
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);

    /* Half a frame further on than the play point expects. */
    uint8_t payload[16];
    const uint32_t off_grid = base + FRAME + FRAME / 2;
    tag(payload, off_grid);
    assert(rtcma_jitter_put(&j, off_grid, 1, payload, sizeof(payload), FRAME));

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_CONCEAL);
    assert(last_span == FRAME / 2);

    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, off_grid));

    rtcma_jitter_destroy(&j);
    printf("  packet_after_play_point_is_held: ok\n");
}

/* A link that stalls and then delivers a burst. Each stall used to cost a
 * frame of permanent depth; the run must instead settle at a bounded
 * depth, and give it back once the stalls stop. */
static void test_stall_does_not_ratchet(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint32_t next_send = 300000;
    uint32_t newest    = next_send;
    uint32_t held      = 0;

    /* Long enough to outrun the floor the buffer keeps, so the stalls
     * still cost concealment and the depth still has to grow. */
    for (int tick = 0; tick < 1500; ++tick) {
        int stalled = (tick % 50) < 6;
        if (stalled) {
            held++;
        } else {
            for (uint32_t k = 0; k <= held; ++k) {
                newest = next_send;
                assert(put_at(&j, next_send));
                next_send += FRAME;
            }
            held = 0;
        }
        uint8_t buf[64]; int len = 0;
        pull(&j, buf, sizeof(buf), &len);
    }

    int stalled_depth = depth(&j, newest);
    assert(j.stat_conceal > 0);      /* the stalls did cost concealment */
    assert(stalled_depth <= 8 * FRAME);

    /* Link goes clean. The depth bought to ride out the stalls should come
     * back rather than staying for the rest of the call. */
    for (int tick = 0; tick < 3000; ++tick) {
        newest = next_send;
        assert(put_at(&j, next_send));
        next_send += FRAME;
        uint8_t buf[64]; int len = 0;
        pull(&j, buf, sizeof(buf), &len);
    }

    int clean_depth = depth(&j, newest);
    assert(clean_depth <= stalled_depth);
    assert(clean_depth <= 4 * FRAME);

    rtcma_jitter_destroy(&j);
    printf("  stall_does_not_ratchet: stalled=%d clean=%d samples: ok\n",
           stalled_depth, clean_depth);
}

/* Sender clock running fast: a surplus frame every so often, nothing ever
 * lost. The buffer has to shed the surplus, or the depth walks up until
 * packets fall off the end.
 *
 * One frame per 500 is 2000 ppm, an order of magnitude worse than any real
 * pair of crystals. The depth this settles at scales with the drift rate,
 * because the estimator works off a window of the last thousand or so
 * packets and monotonic drift always leaves it that far behind. */
static void test_fast_sender_sheds(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint32_t next_send = 5000;
    uint32_t newest    = next_send;

    for (int tick = 0; tick < 6000; ++tick) {
        int extra = (tick % 500 == 0) ? 1 : 0;
        for (int k = 0; k <= extra; ++k) {
            newest = next_send;
            assert(put_at(&j, next_send));
            next_send += FRAME;
        }
        uint8_t buf[64]; int len = 0;
        pull(&j, buf, sizeof(buf), &len);
    }

    /* The bound is the floor the buffer keeps plus room for the estimator
     * to sit above it; the point is that drift does not walk it upwards. */
    int settled = depth(&j, newest);
    assert(settled <= 5 * FRAME);
    assert(j.stat_conceal == 0);     /* shedding must not manufacture gaps */

    rtcma_jitter_destroy(&j);
    printf("  fast_sender_sheds: depth=%d samples: ok\n", settled);
}

/* A stall long enough for the buffer to give up and resync, then the whole
 * backlog at once: speexdsp stores every packet while it resyncs, up to
 * its own 200, so more land in the pool than any pull has taken out. The
 * pool used to be a ring of 64 that put wrote round regardless, so the
 * first packets of such a burst pointed at later packets' bytes by the
 * time they played, and the decoder got another packet's payload with the
 * wrong length. Every payload that comes out must be the one that went in
 * under that timestamp, byte for byte and at its own length. */
static void test_backlog_release_keeps_every_payload(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint8_t buf[64]; int len = 0;
    uint32_t ts = 500000;

    /* A stream in steady state, then the link goes dead for longer than
     * the buffer tolerates: it resyncs on the next put. */
    for (int tick = 0; tick < 50; ++tick) {
        assert(put_at(&j, ts));
        ts += FRAME;
        pull(&j, buf, sizeof(buf), &len);
    }
    for (int tick = 0; tick < 30; ++tick) pull(&j, buf, sizeof(buf), &len);

    /* The backlog arrives in one go: the buffer's whole capacity, tagged
     * with its timestamp and sized differently from its neighbours. */
    const int      burst = 200;
    const uint32_t first = ts;
    for (int i = 0; i < burst; ++i) {
        uint8_t payload[64];
        int     plen = 8 + (i % 23);
        memset(payload, (uint8_t)i, sizeof(payload));
        tag(payload, ts);
        assert(rtcma_jitter_put(&j, ts, (uint16_t)(ts / FRAME), payload,
                                plen, FRAME));
        ts += FRAME;
    }
    assert(j.stat_put_full == 0);

    /* It plays back from the start, each packet as itself. */
    for (int i = 0; i < burst; ++i) {
        uint32_t want = first + (uint32_t)i * FRAME;
        assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
        assert(tag_matches(buf, len, want));
        assert(len == 8 + (i % 23));
        for (int k = 4; k < len; ++k) assert(buf[k] == (uint8_t)i);
    }

    /* Nothing is held once everything has played: every slot went back. */
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) assert(!j.pool[i].live);

    rtcma_jitter_destroy(&j);
    printf("  backlog_release_keeps_every_payload: ok\n");
}

/* A packet too late to play is refused by speexdsp without a word to the
 * destroy callback. Its slot must come back all the same, or a lossy link
 * would bleed the pool dry one late packet at a time. */
static void test_late_packet_gives_its_slot_back(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint8_t buf[64]; int len = 0;
    uint32_t ts = 800000;
    for (int tick = 0; tick < 20; ++tick) {
        assert(put_at(&j, ts));
        ts += FRAME;
        pull(&j, buf, sizeof(buf), &len);
    }

    /* As many hopelessly late packets as the pool has slots, and one more. */
    for (int i = 0; i <= RTCMA_JITTER_SLOTS; ++i) {
        assert(put_at(&j, 800000 - (uint32_t)(10 + i) * FRAME));
    }
    assert(j.stat_put_full == 0);

    /* Only the depth the buffer keeps is still out; none of the late ones. */
    int live = 0;
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) live += j.pool[i].live;
    assert(live <= 8);

    rtcma_jitter_destroy(&j);
    printf("  late_packet_gives_its_slot_back: ok\n");
}

/* RTP timestamps start at random, so a stream crosses 0x80000000 as often
 * as anywhere else. speexdsp works out a late packet's lateness and a
 * packet's offset as differences of timestamps cast to signed, which wrap
 * there (jitter.c is built with -fwrapv for it). The same stream, with a
 * late packet from just before the boundary arriving once playback is past
 * it, plays out exactly as it does away from the boundary. */
#define CROSS_PULLS 12

static void cross_run(uint32_t base, int *res, int *frame_of)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    uint8_t buf[64]; int len = 0;
    for (uint32_t i = 0; i < 12; ++i) assert(put_at(&j, base + i * FRAME));
    for (int n = 0; n < CROSS_PULLS; ++n) {
        if (n == 6) assert(put_at(&j, base + 2 * FRAME));   /* late */
        res[n] = pull(&j, buf, sizeof(buf), &len);
        frame_of[n] = -1;
        for (uint32_t i = 0; i < 12; ++i)
            if (tag_matches(buf, len, base + i * FRAME)) frame_of[n] = (int)i;
    }
    rtcma_jitter_destroy(&j);
}

static void test_crosses_sign_boundary(void)
{
    int res_far[CROSS_PULLS], frame_far[CROSS_PULLS];
    int res_x[CROSS_PULLS], frame_x[CROSS_PULLS];
    cross_run(100000, res_far, frame_far);
    cross_run(0x80000000u - 3 * FRAME, res_x, frame_x);
    for (int n = 0; n < 6; ++n)
        assert(res_x[n] == RTCMA_JITTER_FRAME && frame_x[n] == n);
    for (int n = 0; n < CROSS_PULLS; ++n)
        assert(res_x[n] == res_far[n] && frame_x[n] == frame_far[n]);
    printf("  crosses_sign_boundary: ok\n");
}

/* Only the slot of a packet speexdsp refuses comes back on a put, never
 * one it still holds. Two packets stored during the resync, the second
 * ending just under 2^31 samples ahead of the first: speexdsp keeps the
 * second (its own expiry test says it lies ahead), and a reclaim test that
 * wraps the other way must not free its slot under it, or the next put
 * would store a second packet in the same buffer. */
static void test_far_ahead_slot_stays_held(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    const uint32_t a = 1000, b = a + 0x80000000u - 500;
    assert(put_at(&j, a));
    assert(put_at(&j, b));
    int b_slot = -1;
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i)
        if (j.pool[i].live && j.pool[i].ts == b) b_slot = i;
    assert(b_slot >= 0);

    uint8_t buf[64]; int len = 0;
    assert(pull(&j, buf, sizeof(buf), &len) == RTCMA_JITTER_FRAME);
    assert(tag_matches(buf, len, a));

    assert(put_at(&j, a + FRAME));
    assert(j.pool[b_slot].live);
    assert(tag_matches(j.pool[b_slot].data, j.pool[b_slot].len, b));

    rtcma_jitter_destroy(&j);
    printf("  far_ahead_slot_stays_held: ok\n");
}

static void test_oversized_payload_rejected(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    /* Over one MTU, as 120 ms of Opus packed in one packet is: kept whole. */
    static uint8_t large[3000], out[RTCMA_JITTER_MAX_PAYLOAD];
    for (size_t i = 0; i < sizeof(large); i++) large[i] = (uint8_t)(i * 13);
    assert(rtcma_jitter_put(&j, 1000, 1, large, sizeof(large), FRAME));
    int len = 0, span = 0, skip = 0;
    RtcmaJitterResult r = RTCMA_JITTER_SILENT;
    for (int k = 0; k < 50 && r != RTCMA_JITTER_FRAME; k++)
        r = rtcma_jitter_get(&j, out, (int)sizeof(out), &len, &span, &skip);
    assert(r == RTCMA_JITTER_FRAME && len == (int)sizeof(large));
    assert(memcmp(out, large, sizeof(large)) == 0);
    rtcma_jitter_destroy(&j);
    assert(rtcma_jitter_init(&j, FRAME) == 0);

    static uint8_t big[RTCMA_JITTER_MAX_PAYLOAD + 1];
    assert(!rtcma_jitter_put(&j, 1000, 1, big, sizeof(big), FRAME));
    assert(j.stat_put_reject == 1);
    assert(j.stat_put == 0);

    rtcma_jitter_destroy(&j);
    printf("  oversized_payload_rejected: ok\n");
}

/* A put that finds every slot still speexdsp's is refused and counted, and
 * the first such drop logged once, rather than writing over a slot that
 * may yet be returned. speexdsp never holds more than the pool less one,
 * so the state is built by hand: every slot marked live. */
static int g_full_logs;

static void count_full(rtcmaLogLevel level, const char *msg)
{
    if (level == RTCMA_LOG_ERROR && strstr(msg, "jitter pool has no free slot"))
        g_full_logs++;
}

static void test_pool_exhausted_drops_without_overwriting(void)
{
    RtcmaJitter j;
    assert(rtcma_jitter_init(&j, FRAME) == 0);
    rtcmaInitLogger(RTCMA_LOG_ERROR, count_full);

    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) {
        j.pool[i].live = true;
        tag(j.pool[i].data, 0xdead0000u + (uint32_t)i);
    }
    assert(!put_at(&j, 1000));
    assert(!put_at(&j, 1000 + FRAME));
    assert(j.stat_put_full == 2);
    assert(j.stat_put == 0);
    assert(g_full_logs == 1);       /* the second drop is counted only */
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i)
        assert(tag_matches(j.pool[i].data, 4, 0xdead0000u + (uint32_t)i));

    /* A slot given back is used again at once. */
    for (int i = 0; i < RTCMA_JITTER_SLOTS; ++i) j.pool[i].live = false;
    assert(put_at(&j, 1000 + 2 * FRAME));
    assert(j.stat_put == 1);

    rtcmaInitLogger(RTCMA_LOG_NONE, NULL);
    rtcma_jitter_destroy(&j);
    printf("  pool_exhausted_drops_without_overwriting: ok\n");
}

int main(void)
{
    printf("test_jitter:\n");
    test_silent_until_first_packet();
    test_in_order();
    test_reorder();
    test_gap_conceals();
    test_gap_without_successor();
    test_gap_recoverable_when_streaming();
    test_late_packet_overlaps_play_point();
    test_packet_after_play_point_is_held();
    test_stall_does_not_ratchet();
    test_fast_sender_sheds();
    test_backlog_release_keeps_every_payload();
    test_late_packet_gives_its_slot_back();
    test_crosses_sign_boundary();
    test_far_ahead_slot_stays_held();
    test_oversized_payload_rejected();
    test_pool_exhausted_drops_without_overwriting();
    printf("test_jitter: all ok\n");
    return 0;
}
