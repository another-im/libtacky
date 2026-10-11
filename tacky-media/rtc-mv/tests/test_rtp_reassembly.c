/* Packetize a synthetic VP8-shaped frame, run the packets back through
 * parse + reassembly under clean / reordered / lossy / duplicated
 * delivery, and check the frame (and keyframe flag) come out intact. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- capture sink -------------------------------------------------- */

#define MAXF (600 * 1024)
static uint8_t  g_frame[MAXF];
static size_t   g_len;
static int      g_keyframe;
static uint32_t g_ts;
static int      g_frames;
static int      g_keyreq;

static void on_frame(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{
    (void)ud;
    assert(n <= MAXF);
    memcpy(g_frame, f, n);
    g_len = n; g_keyframe = kf; g_ts = ts; g_frames++;
}
static void on_keyreq(void *ud) { (void)ud; g_keyreq++; }

static void sink_reset(void)
{
    g_len = 0; g_keyframe = -1; g_ts = 0; g_frames = 0; g_keyreq = 0;
}

/* ---- packet capture --------------------------------------------------- */

typedef struct { uint8_t buf[RTCMV_RTP_MAX_PKT + 16]; size_t len; } Pkt;
#define MAXP 512
static Pkt   g_pkts[MAXP];
static int   g_npkts;

static void on_pkt(const uint8_t *p, size_t n, void *ud)
{
    (void)ud;
    assert(g_npkts < MAXP);
    assert(n <= sizeof(g_pkts[0].buf));
    memcpy(g_pkts[g_npkts].buf, p, n);
    g_pkts[g_npkts].len = n;
    g_npkts++;
}

/* Build a frame whose first byte encodes the key/interframe flag the
 * way RFC 7741 expects (bit0 = inverse key-frame flag). */
static void make_frame(uint8_t *dst, size_t n, int keyframe)
{
    for (size_t i = 0; i < n; i++) dst[i] = (uint8_t)(i * 7 + 3);
    dst[0] = keyframe ? (dst[0] & ~1u) : (dst[0] | 1u);
}

static int g_lost_lines;
static void count_lost_lines(rtcmvLogLevel level, const char *msg)
{
    if (level == RTCMV_LOG_WARNING && strstr(msg, "frame lost between frames"))
        g_lost_lines++;
}

static RtcmvReasm *fresh_reasm(void)
{
    RtcmvReasmSink s = { on_frame, on_keyreq, NULL };
    return rtcmv_reasm_new(&s);
}

static void feed(RtcmvReasm *r, const Pkt *p)
{
    RtcmvRtpView v;
    int rc = rtcmv_rtp_parse(p->buf, p->len, &v);
    assert(rc == 0);
    rtcmv_reasm_push(r, &v);
}

/* The receiver's keyframe gate in front of the capture sink, wired the
 * way rtcmv_receiver.c wires it: a keyframe request shuts it, an
 * admitted keyframe opens it, and interframes meanwhile are dropped. */
static atomic_int g_need_key;
static int        g_gate_drops;

static void on_frame_gated(const uint8_t *f, size_t n, int kf, uint32_t ts,
                           void *ud)
{
    if (!rtcmv_kfgate_admit(&g_need_key, kf)) { g_gate_drops++; return; }
    if (kf) rtcmv_kfgate_on_admit_keyframe(&g_need_key);
    on_frame(f, n, kf, ts, ud);
}
static void on_keyreq_gated(void *ud)
{
    rtcmv_kfgate_on_loss(&g_need_key);
    on_keyreq(ud);
}

static RtcmvReasm *gated_reasm(void)
{
    atomic_store(&g_need_key, 1);
    g_gate_drops = 0;
    RtcmvReasmSink s = { on_frame_gated, on_keyreq_gated, NULL };
    return rtcmv_reasm_new(&s);
}

/* Push one frame of RTCMV_REASM_MAX_FRAME + ~2400 bytes, timestamp ts,
 * sequence numbers from *seq on; returns with *seq past it. */
static void feed_oversized(RtcmvReasm *r, uint16_t *seq, uint32_t ts,
                           int keyframe)
{
    static uint8_t pay[1200 + 1];
    uint8_t pkt[12 + sizeof(pay)];
    const int n = RTCMV_REASM_MAX_FRAME / 1200 + 2;
    for (int i = 0; i < n; i++) {
        const uint16_t q = (*seq)++;
        memset(pkt, 0, 12);
        pkt[0] = 0x80;
        pkt[1] = (uint8_t)((i == n - 1 ? 0x80 : 0) | 96);
        pkt[2] = (uint8_t)(q >> 8); pkt[3] = (uint8_t)q;
        pkt[4] = (uint8_t)(ts >> 24); pkt[5] = (uint8_t)(ts >> 16);
        pkt[6] = (uint8_t)(ts >> 8);  pkt[7] = (uint8_t)ts;
        pkt[11] = 9;                                 /* ssrc 9 */
        pay[0] = i == 0 ? 0x10 : 0x00;               /* S on the first */
        memset(pay + 1, 0x42, sizeof(pay) - 1);
        /* first VP8 payload octet: bit 0 is the inverse keyframe flag */
        pay[1] = keyframe ? 0x40 : 0x41;
        memcpy(pkt + 12, pay, sizeof(pay));
        RtcmvRtpView v;
        assert(rtcmv_rtp_parse(pkt, sizeof(pkt), &v) == 0);
        rtcmv_reasm_push(r, &v);
    }
}

/* Packetize a frame of n bytes and push every packet. */
static void feed_frame(RtcmvReasm *r, uint16_t *seq, uint32_t ts,
                       size_t n, int keyframe)
{
    static uint8_t f[4000];
    assert(n <= sizeof(f));
    make_frame(f, n, keyframe);
    g_npkts = 0;
    rtcmv_rtp_packetize(f, n, keyframe, 9, 96, seq, ts, 1000, on_pkt, NULL);
    for (int i = 0; i < g_npkts; i++) feed(r, &g_pkts[i]);
}


int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);

    static uint8_t src[200000];
    const size_t FN = 137000;              /* forces many packets       */
    make_frame(src, FN, /*keyframe*/ 1);

    /* -- packetize -------------------------------------------------- */
    g_npkts = 0;
    uint16_t seq = 40000;                  /* near the 16-bit wrap      */
    int np = rtcmv_rtp_packetize(src, FN, 1, 0xDEADBEEF, 96, &seq,
                                 900000, RTCMV_DEFAULT_MTU_PAYLOAD,
                                 on_pkt, NULL);
    assert(np == g_npkts && np > 100);
    printf("packetized %d packets, seq wrapped %s\n", np,
           (uint16_t)(40000 + np) < 40000 ? "yes" : "no");

    /* every packet must re-parse */
    for (int i = 0; i < g_npkts; i++) {
        RtcmvRtpView v;
        assert(rtcmv_rtp_parse(g_pkts[i].buf, g_pkts[i].len, &v) == 0);
        assert(v.timestamp == 900000);
        assert(v.ssrc == 0xDEADBEEF);
        assert(v.start_of_partition == (i == 0));
        assert(v.marker == (i == g_npkts - 1));
    }

    /* -- clean, in order ----------------------------------------------- */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        for (int i = 0; i < g_npkts; i++) feed(r, &g_pkts[i]);
        assert(g_frames == 1);
        assert(g_len == FN);
        assert(memcmp(g_frame, src, FN) == 0);
        assert(g_keyframe == 1);
        assert(g_keyreq == 0);
        rtcmv_reasm_free(r);
        printf("clean in-order: frame recovered, keyframe=1\n");
    }

    /* -- light reorder (swap adjacent pairs) ------------------------- */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        for (int i = 0; i < g_npkts; i += 2) {
            if (i + 1 < g_npkts) { feed(r, &g_pkts[i + 1]); feed(r, &g_pkts[i]); }
            else feed(r, &g_pkts[i]);
        }
        assert(g_frames == 1);
        assert(g_len == FN && memcmp(g_frame, src, FN) == 0);
        assert(g_keyreq == 0);
        rtcmv_reasm_free(r);
        printf("adjacent-swap reorder: frame recovered\n");
    }

    /* -- duplicates are ignored ------------------------------------- */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        for (int i = 0; i < g_npkts; i++) { feed(r, &g_pkts[i]); feed(r, &g_pkts[i]); }
        assert(g_frames == 1);
        assert(g_len == FN && memcmp(g_frame, src, FN) == 0);
        rtcmv_reasm_free(r);
        printf("duplicate flood: single clean frame\n");
    }

    /* -- a dropped middle packet -> keyframe request, no frame ------ */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        const int drop = g_npkts / 2;
        for (int i = 0; i < g_npkts; i++) if (i != drop) feed(r, &g_pkts[i]);
        assert(g_frames == 0);
        assert(g_keyreq >= 1);
        rtcmv_reasm_free(r);
        printf("dropped packet: no frame, %d keyframe request(s)\n", g_keyreq);
    }

    /* -- two frames back to back ----------------------------------- */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();

        /* frame A (keyframe) */
        g_npkts = 0;
        make_frame(src, 5000, 1);
        rtcmv_rtp_packetize(src, 5000, 1, 1, 96, &seq, 1000, 400, on_pkt, NULL);
        int na = g_npkts;
        for (int i = 0; i < na; i++) feed(r, &g_pkts[i]);
        assert(g_frames == 1 && g_keyframe == 1 && g_len == 5000);

        /* frame B (interframe), different timestamp */
        static uint8_t src2[9000];
        g_npkts = 0;
        make_frame(src2, 9000, 0);
        rtcmv_rtp_packetize(src2, 9000, 0, 1, 96, &seq, 4000, 400, on_pkt, NULL);
        int nb = g_npkts;
        for (int i = 0; i < nb; i++) feed(r, &g_pkts[i]);
        assert(g_frames == 2 && g_keyframe == 0 && g_len == 9000);
        assert(memcmp(g_frame, src2, 9000) == 0);
        assert(g_ts == 4000);
        rtcmv_reasm_free(r);
        printf("two frames: A keyframe / B interframe, both intact\n");
    }

    /* -- a whole frame lost between frames ------------------------------ */
    {
        static uint8_t f[3000];
        const uint32_t ssrc = 7;
        /* A keyframe, then per mode what happens to the next frame, then C. */
        for (int mode = 0; mode < 4; mode++) {
            sink_reset();
            RtcmvReasm *r = fresh_reasm();
            uint16_t s = 100;
            make_frame(f, 3000, 1); g_npkts = 0;
            rtcmv_rtp_packetize(f, 3000, 1, ssrc, 96, &s, 10000, 400, on_pkt, NULL);
            for (int i = 0; i < g_npkts; i++) feed(r, &g_pkts[i]);
            switch (mode) {
            case 0: /* B lost: its packets never arrive */
                make_frame(f, 3000, 0); g_npkts = 0;
                rtcmv_rtp_packetize(f, 3000, 0, ssrc, 96, &s, 13000, 400, on_pkt, NULL);
                break;
            case 1: /* no B, only a padding packet in between, noted */
                rtcmv_reasm_note_seq(r, s++, ssrc);
                break;
            case 2: /* padding noted on another SSRC does not cover the gap */
                rtcmv_reasm_note_seq(r, s++, ssrc + 1);
                break;
            case 3: /* B lost, but C is a keyframe */
                s += 4;
                break;
            }
            make_frame(f, 3000, mode == 3); g_npkts = 0;
            rtcmv_rtp_packetize(f, 3000, mode == 3, ssrc, 96, &s, 16000, 400, on_pkt, NULL);
            for (int i = 0; i < g_npkts; i++) feed(r, &g_pkts[i]);
            const int want_req = (mode == 0 || mode == 2);
            assert((g_keyreq > 0) == want_req);
            assert(g_frames == 2);
            rtcmv_reasm_free(r);
        }
        printf("frame lost between frames: keyframe requested\n");
    }

    /* -- padding inside a frame takes its sequence number ----------- */
    {
        /* A sender that pads mid-frame: 500 501 [pad 502] 503 504. The
         * packet after the pad waits in the stash; noted, the pad closes
         * the hole and the frame completes, and a marker that comes while
         * the hole is still open waits for it, until the next frames'
         * packets are RTCMV_REASM_REORDER_TAIL on: then the frame is given
         * up and those frames come through. */
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        static uint8_t f[3996];
        make_frame(f, sizeof(f), 1);
        uint16_t s = 500;
        g_npkts = 0;
        rtcmv_rtp_packetize(f, sizeof(f), 1, 0x1234, 96, &s, 42000, 1000, on_pkt, NULL);
        assert(g_npkts == 4);
        for (int i = 2; i < g_npkts; i++) {
            const uint16_t q = (uint16_t)(500 + i + 1);
            g_pkts[i].buf[2] = (uint8_t)(q >> 8); g_pkts[i].buf[3] = (uint8_t)q;
        }
        static Pkt pk[4];                      /* feed_frame below reuses g_pkts */
        memcpy(pk, g_pkts, sizeof(pk));
        feed(r, &pk[0]);
        feed(r, &pk[1]);
        feed(r, &pk[2]);                       /* 503: stashed, 502 open  */
        rtcmv_reasm_note_seq(r, 502, 0x4321);  /* another SSRC: no effect */
        feed(r, &pk[3]);                       /* the marker, hole still open */
        assert(g_frames == 0 && g_keyreq == 0);
        uint16_t s2 = 505;
        for (int k = 0; k < 5; k++) feed_frame(r, &s2, 50000 + 3000 * (uint32_t)k, 4000, 1);
        assert(g_keyreq == 1);
        assert(g_frames == 5 && g_ts == 50000 + 3000 * 4 && g_len == 4000);
        rtcmv_reasm_free(r);

        /* The same with the pad noted before the marker arrives. */
        sink_reset();
        r = fresh_reasm();
        feed(r, &pk[0]);
        feed(r, &pk[1]);
        feed(r, &pk[2]);
        rtcmv_reasm_note_seq(r, 502, 0x1234);  /* drains 503 */
        assert(g_frames == 0);
        feed(r, &pk[3]);
        assert(g_frames == 1);
        assert(g_len == sizeof(f) && memcmp(g_frame, f, sizeof(f)) == 0);
        assert(g_keyreq == 0);
        rtcmv_reasm_free(r);
        printf("padding inside a frame: the frame completes\n");
    }

    /* -- reordered across the frame boundary, and the marker before the
     *    packet in front of it: both frames whole, no keyframe asked ---- */
    {
        static uint8_t fa[2300], fb[2300];   /* three packets each at 800 */
        static Pkt a[3], b[3];
        uint16_t s = 65534;                    /* across the 16-bit wrap */
        make_frame(fa, sizeof(fa), 1);
        g_npkts = 0;
        rtcmv_rtp_packetize(fa, sizeof(fa), 1, 5, 96, &s, 1000, 800, on_pkt, NULL);
        assert(g_npkts == 3);
        memcpy(a, g_pkts, sizeof(a));
        make_frame(fb, sizeof(fb), 0);
        g_npkts = 0;
        rtcmv_rtp_packetize(fb, sizeof(fb), 0, 5, 96, &s, 4000, 800, on_pkt, NULL);
        assert(g_npkts == 3);
        memcpy(b, g_pkts, sizeof(b));

        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        feed(r, &a[0]); feed(r, &a[1]);
        feed(r, &b[0]);                        /* B's start before A's end */
        feed(r, &b[1]);
        assert(g_frames == 0);
        feed(r, &a[2]);                        /* A ends: A, and B so far */
        assert(g_frames == 1 && g_ts == 1000 && g_len == sizeof(fa));
        assert(memcmp(g_frame, fa, sizeof(fa)) == 0);
        feed(r, &b[2]);
        assert(g_frames == 2 && g_ts == 4000 && g_len == sizeof(fb));
        assert(memcmp(g_frame, fb, sizeof(fb)) == 0);
        assert(g_keyreq == 0);
        rtcmv_reasm_free(r);

        sink_reset();
        r = fresh_reasm();
        feed(r, &a[0]); feed(r, &a[2]); feed(r, &a[1]);   /* marker first */
        assert(g_frames == 1 && g_len == sizeof(fa) && memcmp(g_frame, fa, sizeof(fa)) == 0);
        assert(g_keyreq == 0);
        rtcmv_reasm_free(r);
        printf("reordered across the frame boundary: both frames, no keyframe asked\n");
    }

    /* -- padding is told from a malformed packet: only padding takes its
     *    place in the sequence (the receiver notes it), a malformed one
     *    stays a hole and costs its frame --------------------------- */
    {
        uint8_t p[12 + 8] = {0};
        uint16_t q = 0;
        uint32_t ss = 0;
        rtcmv_rtp_build_header(p, 96, 4242, 9000, 0xABCD, 0);
        p[0] |= 0x20;                          /* P: the last octet counts */
        p[19] = 8;                             /* all 8 payload octets      */
        assert(rtcmv_rtp_padding_only(p, sizeof(p), &q, &ss) == 1 && q == 4242 && ss == 0xABCD);
        p[19] = 4;                             /* 4 octets of payload left  */
        assert(rtcmv_rtp_padding_only(p, sizeof(p), NULL, NULL) == 0);
        p[19] = 9;                             /* more than there is        */
        assert(rtcmv_rtp_padding_only(p, sizeof(p), NULL, NULL) == 0);
        p[19] = 0;
        assert(rtcmv_rtp_padding_only(p, sizeof(p), NULL, NULL) == 0);
        /* A VP8 packet whose descriptor runs out: malformed, not padding. */
        uint8_t m[12 + 2] = {0};
        rtcmv_rtp_build_header(m, 96, 4243, 9000, 0xABCD, 0);
        m[12] = 0x90;                          /* X and S, then nothing     */
        m[13] = 0x80;                          /* I: a PictureID that is not there */
        RtcmvRtpView v;
        assert(rtcmv_rtp_parse(m, sizeof(m), &v) != 0);
        assert(rtcmv_rtp_padding_only(m, sizeof(m), NULL, NULL) == 0);
        assert(rtcmv_rtp_padding_only(m, 11, NULL, NULL) == 0);   /* no header */
        m[0] = 0x40 | 0x20;                    /* version 1 */
        assert(rtcmv_rtp_padding_only(m, sizeof(m), NULL, NULL) == 0);
        printf("padding told from a malformed packet\n");
    }

    /* -- a frame over the reassembly cap is dropped, not emitted ----- */
    {
        sink_reset();
        RtcmvReasm *r = fresh_reasm();
        uint16_t s = 7000;
        feed_oversized(r, &s, 1, 1);
        assert(g_frames == 0);
        assert(g_keyreq == 1);           /* the drop asks for a keyframe */
        RtcmvReasmStats st;
        rtcmv_reasm_stats(r, &st);
        assert(st.frames_abandoned == 1 && st.keyframe_requests == 1);
        /* The next frame starts clean. */
        feed_frame(r, &s, 2, 2000, 1);
        assert(g_frames == 1 && g_len == 2000 && g_keyframe == 1);
        rtcmv_reasm_free(r);
        printf("oversized frame: dropped, the next one comes through\n");
    }

    /* -- an oversized frame shuts the gate: the interframes after it
     *    reference it and must not be decoded until a keyframe -------- */
    {
        sink_reset();
        RtcmvReasm *r = gated_reasm();
        uint16_t s = 20000;
        feed_frame(r, &s, 100, 3000, 1);         /* opens the gate      */
        feed_frame(r, &s, 200, 1500, 0);         /* decodes against it  */
        assert(g_frames == 2 && g_keyreq == 0 && g_gate_drops == 0);
        feed_oversized(r, &s, 300, 1);           /* the big keyframe    */
        assert(g_frames == 2);
        assert(g_keyreq == 1);
        feed_frame(r, &s, 400, 1500, 0);         /* refers to the lost one */
        assert(g_frames == 2 && g_gate_drops == 1);
        feed_frame(r, &s, 500, 3000, 1);         /* a keyframe reopens  */
        feed_frame(r, &s, 600, 1500, 0);
        assert(g_frames == 4 && g_keyframe == 0 && g_gate_drops == 1);
        assert(g_keyreq == 1);
        rtcmv_reasm_free(r);
        printf("oversized frame: keyframe requested, interframes gated\n");
    }

    /* An MTU larger than a packet can hold is clamped to it: the packet
     * buffer holds RTCMV_RTP_MAX_PKT after the header, and a bigger
     * mtu_payload wrote past it. */
    {
        static uint8_t f[9000];
        make_frame(f, sizeof(f), 1);
        uint16_t s = 1;
        g_npkts = 0;
        const int n = rtcmv_rtp_packetize(f, sizeof(f), 1, 9, 96, &s, 3, 4000,
                                          on_pkt, NULL);
        assert(n == g_npkts && n >= 6);
        for (int i = 0; i < g_npkts; i++)
            assert(g_pkts[i].len <= RTCMV_RTP_HDR_LEN + RTCMV_RTP_MAX_PKT);
        RtcmvReasm *r = fresh_reasm();
        sink_reset();
        for (int i = 0; i < g_npkts; i++) feed(r, &g_pkts[i]);
        assert(g_frames == 1 && g_len == sizeof(f));
        rtcmv_reasm_free(r);
        printf("an MTU over the packet size is clamped to it\n");
    }

    /* -- a peer losing every other frame: each loss is counted and asks
     * for a keyframe, but its WARN line is throttled (the first few,
     * then one a second), not one a frame through the host's sink ----- */
    {
        rtcmvInitLogger(RTCMV_LOG_WARNING, count_lost_lines);
        g_lost_lines = 0;
        RtcmvReasm *r = fresh_reasm();
        sink_reset();
        uint8_t f[300];
        uint16_t s = 100;
        for (int k = 0; k < 40; k++) {
            make_frame(f, sizeof(f), k == 0);
            g_npkts = 0;
            rtcmv_rtp_packetize(f, sizeof(f), k == 0, 0x5150, 96, &s,
                                5000 + 3000u * (uint32_t)k,
                                RTCMV_DEFAULT_MTU_PAYLOAD, on_pkt, NULL);
            assert(g_npkts == 1);
            feed(r, &g_pkts[0]);
            s++;                                /* the next frame's seq lost */
        }
        RtcmvReasmStats st;
        rtcmv_reasm_stats(r, &st);
        assert(st.frames_missing == 39);
        assert(g_lost_lines >= RTCMV_LOGRATE_BURST &&
               g_lost_lines <= RTCMV_LOGRATE_BURST + 1);
        rtcmv_reasm_free(r);
        rtcmvInitLogger(RTCMV_LOG_NONE, NULL);
        printf("a loss a frame is counted every time, logged throttled\n");
    }

    /* -- the throttle itself ------------------------------------------- */
    {
        RtcmvLogRate lr = {0};
        const int64_t sec = 1000000000LL, t0 = 5 * sec;
        for (int i = 0; i < RTCMV_LOGRATE_BURST; i++)
            assert(rtcmv_lograte(&lr, t0) == 0);        /* the burst */
        assert(rtcmv_lograte(&lr, t0 + 1) == -1);
        assert(rtcmv_lograte(&lr, t0 + sec / 2) == -1);
        assert(rtcmv_lograte(&lr, t0 + sec) == 2);      /* a second on */
        assert(rtcmv_lograte(&lr, t0 + sec + 1) == -1);
        assert(rtcmv_lograte(&lr, t0 + 3 * sec) == 1);
        assert(rtcmv_lograte(&lr, t0 + 5 * sec) == 0);  /* none held */
        printf("the log throttle: a burst, then one a second\n");
    }

    printf("test_rtp_reassembly: OK\n");
    return 0;
}
