/* libdatachannel delivers every packet on the m-line's SSRC regardless
 * of payload type (rtc-ma's rtcma_parse_rtp has the same note for
 * audio) - an rtx/FID companion stream lands in the same callback as
 * the real VP8 packets. rtcmv_receiver.c filters on RtcmvRtpView.pt
 * before ever calling rtcmv_reasm_push; this drives the same parse +
 * filter + push sequence directly and shows a foreign-PT packet
 * colliding with the expected sequence number corrupts the frame when
 * unfiltered, and does not when filtered. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

#define VP8_PT  96
#define RTX_PT  97

static uint8_t  g_frame[8192];
static size_t   g_len;
static int      g_frames;

static void on_frame(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{
    (void)kf; (void)ts; (void)ud;
    memcpy(g_frame, f, n);
    g_len = n;
    g_frames++;
}
static void on_keyreq(void *ud) { (void)ud; }

typedef struct { uint8_t b[RTCMV_RTP_MAX_PKT + 16]; size_t n; } Pkt;
static Pkt g_pk[64];
static int g_np;
static void on_pkt(const uint8_t *p, size_t n, void *ud)
{ (void)ud; memcpy(g_pk[g_np].b, p, n); g_pk[g_np].n = n; g_np++; }

/* Feed one packet through parse (+ optional PT filter) into reasm. */
static void feed(RtcmvReasm *r, const Pkt *p, int filter_pt)
{
    RtcmvRtpView v;
    if (rtcmv_rtp_parse(p->b, p->n, &v) != 0) return;
    if (filter_pt >= 0 && v.pt != filter_pt) return;
    rtcmv_reasm_push(r, &v);
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_WARNING, NULL);

    static uint8_t frame[3000];
    for (size_t i = 0; i < sizeof(frame); i++) frame[i] = (uint8_t)(i * 7 + 3);
    frame[0] &= ~1u; /* keyframe */

    uint16_t seq = 50;
    g_np = 0;
    rtcmv_rtp_packetize(frame, sizeof(frame), 1, 0x1234, VP8_PT, &seq,
                        1000, RTCMV_DEFAULT_MTU_PAYLOAD, on_pkt, NULL);
    assert(g_np >= 3); /* enough packets to insert a collision in the middle */

    /* A foreign-PT packet built to collide with the real stream's next
     * expected sequence number - the shape RTX takes if its own SSRC's
     * sequence counter happens to line up, and exactly what a hand-rolled
     * reassembler with no PT/SSRC check cannot tell apart from the real
     * thing. */
    uint8_t rtx[64];
    const uint16_t collide_seq = (uint16_t)(50 + 1);
    rtcmv_rtp_build_header(rtx, RTX_PT, collide_seq, 1000, 0x5678, 0);
    rtx[RTCMV_RTP_HDR_LEN] = 0x00; /* VP8 descriptor: X=0,S=0 - continuation */
    memset(rtx + RTCMV_RTP_HDR_LEN + 1, 0xEE, 20);
    Pkt rtx_pkt; memcpy(rtx_pkt.b, rtx, RTCMV_RTP_HDR_LEN + 1 + 20);
    rtx_pkt.n = RTCMV_RTP_HDR_LEN + 1 + 20;

    /* -- unfiltered: the collision corrupts the frame -------------- */
    {
        RtcmvReasmSink sink = { on_frame, on_keyreq, NULL };
        RtcmvReasm *r = rtcmv_reasm_new(&sink);
        g_frames = 0; g_len = 0;

        feed(r, &g_pk[0], -1);      /* seq 50: starts the frame */
        feed(r, &rtx_pkt, -1);      /* seq 51 on the wrong PT: taken anyway */
        for (int i = 1; i < g_np; i++) feed(r, &g_pk[i], -1);

        assert(g_frames == 1);
        const int corrupted = g_len != sizeof(frame) ||
                              memcmp(g_frame, frame, sizeof(frame)) != 0;
        assert(corrupted);
        rtcmv_reasm_free(r);
        printf("unfiltered: frame corrupted as expected (len=%zu)\n", g_len);
    }

    /* -- filtered: the same collision is dropped before reasm sees it */
    {
        RtcmvReasmSink sink = { on_frame, on_keyreq, NULL };
        RtcmvReasm *r = rtcmv_reasm_new(&sink);
        g_frames = 0; g_len = 0;

        feed(r, &g_pk[0], VP8_PT);
        feed(r, &rtx_pkt, VP8_PT);  /* pt=97 != 96: dropped */
        for (int i = 1; i < g_np; i++) feed(r, &g_pk[i], VP8_PT);

        assert(g_frames == 1);
        assert(g_len == sizeof(frame));
        assert(memcmp(g_frame, frame, sizeof(frame)) == 0);
        rtcmv_reasm_free(r);
        printf("filtered: frame intact\n");
    }

    printf("test_pt_filter: OK\n");
    return 0;
}
