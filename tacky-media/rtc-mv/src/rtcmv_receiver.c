/* RtcmvReceiver: rtcSetMessageCallback -> RTP parse -> frame reassembly
 * -> (decode thread) VP8 decode -> I420 published into the frame stream.
 * Decode is kept off the libdatachannel worker thread. */

#include "rtcmv_internal.h"

#include <pthread.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#include <rtc/rtc.h>

#define DECODE_Q 8

#ifdef RTCMV_TESTING
void (*rtcmv_test_before_decode)(void);
atomic_uint rtcmv_test_receiver_faults;
#endif

typedef struct {
    uint8_t *buf;
    size_t   len, cap;
    int      keyframe;
    uint32_t ts;
    unsigned kf_gen;      /* keyframes admitted when it was (kf_gen below) */
} EncFrame;

struct RtcmvReceiver {
    RtcmvReceiverConfig cfg;
    /* atomic: the decode thread reads it unlocked, detach() writes it */
    atomic_int  track;
    /* the negotiated VP8 payload types, any of which may come (a line can
     * carry several); none known: every one is taken */
    uint8_t     pt_ok[128];
    int         pt_known;

    RtcmvReasm *reasm;
    RtcmvDec   *dec;

    RtcmvStream   *stream;
    char           stream_dir[256];

    /* encoded-frame handoff to the decode thread */
    pthread_mutex_t q_lock;
    pthread_cond_t  q_cv;
    EncFrame        q[DECODE_Q];
    int             q_head, q_count;
    pthread_t       dec_th;
    atomic_int      run;

    /* Keyframe-request throttle: the reassembler and the decode thread
     * both ask on loss; without a cap that becomes a PLI storm the peer
     * starts ignoring. */
    pthread_mutex_t kf_lock;
    int64_t         kf_last_ns;

    /* Held for the whole body of the rtc message callback and around
     * teardown, so detach() cannot free state out from under an
     * in-flight on_msg on the libdatachannel worker thread. */
    pthread_mutex_t cb_lock;
    int             stopping;
    FILE           *dump;         /* RTCMV_DUMP_IVF */
    int             dump_tried;

    /* A dropped frame leaves libvpx's reference state stale; a later
     * interframe still reassembles clean and decodes without error, but
     * against the wrong reference, so it comes out corrupted rather than
     * failing. Gate on this so nothing but a keyframe gets decoded once
     * that happens. */
    atomic_int  need_keyframe;
    atomic_uint kf_gen;       /* keyframes admitted (rtcmv_kfgate_*_gen) */

    atomic_uint frames_in, frames_dec;

    /* The WARN lines a peer drives once a packet or a frame, throttled
     * (RTCMV_WARN_RATED); all under cb_lock. */
    RtcmvLogRate lr_gate, lr_loss, lr_parse;
};

/* At most one keyframe request per 250 ms. */
#define RTCMV_KF_MIN_GAP_NS (250 * 1000000LL)

static void receiver_request_keyframe(RtcmvReceiver *r)
{
    pthread_mutex_lock(&r->kf_lock);
    const int go = rtcmv_kf_throttle(&r->kf_last_ns, rtcmv_now_ns(),
                                     RTCMV_KF_MIN_GAP_NS);
    pthread_mutex_unlock(&r->kf_lock);
    if (!go) {
        RTCMV_DBG("keyframe request throttled");
        return;
    }
    const int track = atomic_load(&r->track);
    RTCMV_INFO("requesting keyframe (track=%d)", track);
    if (track >= 0) rtcRequestKeyframe(track);
}

/* ---- decode thread ------------------------------------------------- */

static void on_decoded(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                       int w, int h, void *ud)
{
    RtcmvReceiver *r = ud;
    if (!r->stream) return;
    rtcmv_stream_publish(r->stream, y, w, u, (w + 1) / 2, v, (w + 1) / 2,
                         w, h, 0, 0);
    atomic_fetch_add(&r->frames_dec, 1);
}

static void *decode_loop(void *arg)
{
    RtcmvReceiver *r = arg;
    while (atomic_load(&r->run)) {
        pthread_mutex_lock(&r->q_lock);
        while (r->q_count == 0 && atomic_load(&r->run))
            pthread_cond_wait(&r->q_cv, &r->q_lock);
        if (!atomic_load(&r->run)) { pthread_mutex_unlock(&r->q_lock); break; }
        EncFrame f = r->q[r->q_head];
        r->q[r->q_head].buf = NULL;      /* hand ownership to us */
        r->q[r->q_head].len = r->q[r->q_head].cap = 0;
        r->q_head = (r->q_head + 1) % DECODE_Q;
        r->q_count--;
        pthread_mutex_unlock(&r->q_lock);

        if (f.buf && f.len) {
#ifdef RTCMV_TESTING
            if (rtcmv_test_before_decode) rtcmv_test_before_decode();
#endif
            const int ok = rtcmv_dec_frame(r->dec, f.buf, f.len, on_decoded, r) == 0;
            /* Under the queue's lock, as admission: a keyframe admitted
             * after this frame keeps the gate open (rtcmv_internal.h). */
            pthread_mutex_lock(&r->q_lock);
            rtcmv_kfgate_on_decode_gen(&r->need_keyframe, ok, f.kf_gen, &r->kf_gen);
            pthread_mutex_unlock(&r->q_lock);
            RTCMV_DBG("decode %s ts=%u len=%zu keyframe=%d first_byte=0x%02x",
                     ok ? "ok" : "FAILED", f.ts, f.len, f.keyframe,
                     f.len ? f.buf[0] : 0);
            if (!ok) receiver_request_keyframe(r);
        }
        free(f.buf);
    }
    return NULL;
}

/* ---- reassembly sink (runs on the rtc worker thread) ------------- */

/* RTCMV_DUMP_IVF=<path> writes the decoder's input to an IVF file. */
static void put_le(FILE *f, uint64_t v, int n)
{
    for (int i = 0; i < n; i++) fputc((int)((v >> (8 * i)) & 0xFF), f);
}

static void dump_frame(RtcmvReceiver *r, const uint8_t *frame, size_t len, uint32_t ts)
{
    if (!r->dump_tried) {
        r->dump_tried = 1;
        const char *path = getenv("RTCMV_DUMP_IVF");
        if (!path || !*path) return;
        r->dump = fopen(path, "wb");
        if (!r->dump) { RTCMV_WARN("RTCMV_DUMP_IVF: cannot open %s", path); return; }
        fwrite("DKIF", 1, 4, r->dump);
        put_le(r->dump, 0, 2);        /* version                        */
        put_le(r->dump, 32, 2);       /* header size                    */
        fwrite("VP80", 1, 4, r->dump);
        put_le(r->dump, 0, 2);        /* width, height: in the bitstream */
        put_le(r->dump, 0, 2);
        put_le(r->dump, 90000, 4);    /* timebase = RTP clock            */
        put_le(r->dump, 1, 4);
        put_le(r->dump, 0, 4);        /* frame count, unknown up front   */
        put_le(r->dump, 0, 4);
        RTCMV_INFO("dumping decoder input to %s", path);
    }
    if (!r->dump) return;
    put_le(r->dump, len, 4);
    put_le(r->dump, ts, 8);
    fwrite(frame, 1, len, r->dump);
    fflush(r->dump);
}

static void reasm_on_frame(const uint8_t *frame, size_t len, int keyframe,
                           uint32_t ts, void *ud)
{
    RtcmvReceiver *r = ud;
    atomic_fetch_add(&r->frames_in, 1);

    /* This frame is intact, but a still-open request means an earlier one
     * wasn't - decoding it would just extend the corruption to the screen
     * instead of leaving the last good frame up. */
    if (!rtcmv_kfgate_admit(&r->need_keyframe, keyframe)) {
        RTCMV_WARN_RATED(&r->lr_gate,
                         "gate dropped interframe ts=%u len=%zu (waiting for keyframe)",
                         ts, len);
        return;
    }
    RTCMV_DBG("reassembled frame ts=%u len=%zu keyframe=%d", ts, len, keyframe);
    dump_frame(r, frame, len, ts);

    pthread_mutex_lock(&r->q_lock);
    if (r->q_count == DECODE_Q) {
        /* Dropping an encoded frame corrupts every frame after it: flush and
         * wait for a keyframe. Slots keep their allocations. */
        RTCMV_WARN("decode queue full (%d frames): flushing, waiting for keyframe",
                   DECODE_Q);
        for (int i = 0; i < DECODE_Q; i++) r->q[i].len = 0;
        r->q_head = 0;
        r->q_count = 0;
        rtcmv_kfgate_on_loss(&r->need_keyframe);
        if (!keyframe) {
            pthread_mutex_unlock(&r->q_lock);
            receiver_request_keyframe(r);
            return;
        }
    }
    int slot = (r->q_head + r->q_count) % DECODE_Q;
    EncFrame *e = &r->q[slot];
    if (e->cap < len) {
        uint8_t *nb = RTCMV_RECEIVER_FAULT(RTCMV_FAULT_QUEUE_ALLOC) ? NULL : realloc(e->buf, len);
        if (!nb) {
            /* A frame dropped for want of room is a lost frame: the gate
             * shuts (a keyframe's admission opened nothing yet). */
            RTCMV_WARN("no memory for a %zu-byte frame: dropped, waiting for a keyframe", len);
            rtcmv_kfgate_on_loss(&r->need_keyframe);
            pthread_mutex_unlock(&r->q_lock);
            receiver_request_keyframe(r);
            return;
        }
        e->buf = nb; e->cap = len;
    }
    memcpy(e->buf, frame, len);
    /* The gate opens once the keyframe is queued, which is what the
     * interframes after it need. */
    e->kf_gen = keyframe ? rtcmv_kfgate_on_admit_keyframe_gen(&r->need_keyframe, &r->kf_gen)
                         : atomic_load(&r->kf_gen);
    e->len = len; e->keyframe = keyframe; e->ts = ts;
    r->q_count++;
    pthread_cond_signal(&r->q_cv);
    pthread_mutex_unlock(&r->q_lock);
}

static void reasm_want_key(void *ud)
{
    RtcmvReceiver *r = ud;
    RTCMV_WARN_RATED(&r->lr_loss, "frame loss detected by reassembler");
    rtcmv_kfgate_on_loss(&r->need_keyframe);
    receiver_request_keyframe(r);
}

/* ---- message callback ------------------------------------------------- */

static void on_msg(int id, const char *msg, int size, void *ptr)
{
    (void)id;
    RtcmvReceiver *r = ptr ? ptr : rtcmv_reg_receiver(id);
    if (!r || size <= 0) return;

    pthread_mutex_lock(&r->cb_lock);
    if (!r->stopping && size > 0) {
        RtcmvRtpView v;
        /* libdatachannel delivers everything on the m-line regardless of
         * PT (rtc-ma's rtcma_parse_rtp has the same note) - an rtx/FID
         * companion stream feeding straight into reassembly alongside
         * VP8 is a much better fit for "corruption with no detected
         * loss" than actual bit errors ever are. */
        uint16_t pad_seq;
        uint32_t pad_ssrc;
        if (rtcmv_rtp_padding_only((const uint8_t *)msg, (size_t)size, &pad_seq, &pad_ssrc)) {
            /* Padding-only packets still take a sequence number. */
            RTCMV_DBG("padding-only packet seq=%u", pad_seq);
            rtcmv_reasm_note_seq(r->reasm, pad_seq, pad_ssrc);
        } else if (rtcmv_rtp_parse((const uint8_t *)msg, (size_t)size, &v) != 0) {
            /* Malformed: its sequence number stays a hole, so the frame
             * it belonged to is given up, not completed without it. */
            RTCMV_WARN_RATED(&r->lr_parse, "rtp parse failed, size=%d", size);
        } else if (r->pt_known && !r->pt_ok[v.pt & 0x7f]) {
            RTCMV_DBG("dropping packet pt=%u (not VP8's) seq=%u", v.pt, v.seq);
            rtcmv_reasm_note_seq(r->reasm, v.seq, v.ssrc);
        } else {
            rtcmv_reasm_push(r->reasm, &v);
        }
    }
    pthread_mutex_unlock(&r->cb_lock);
}

/* ---- public API -------------------------------------------------- */

RtcmvReceiver *rtcmv_receiver_new(const RtcmvReceiverConfig *cfg)
{
    RtcmvReceiver *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    if (cfg && cfg->stream_dir)
        snprintf(r->stream_dir, sizeof(r->stream_dir), "%s", cfg->stream_dir);
    r->cfg.stream_dir = r->stream_dir;
    atomic_init(&r->track, -1);
    atomic_init(&r->need_keyframe, 1);
    pthread_mutex_init(&r->q_lock, NULL);
    pthread_mutex_init(&r->kf_lock, NULL);
    pthread_mutex_init(&r->cb_lock, NULL);
    pthread_cond_init(&r->q_cv, NULL);

    RtcmvReasmSink sink = { reasm_on_frame, reasm_want_key, r };
    r->reasm = rtcmv_reasm_new(&sink);
    r->dec   = rtcmv_dec_new();
    if (!r->reasm || !r->dec) { rtcmv_receiver_destroy(r); return NULL; }
    return r;
}

void rtcmv_receiver_destroy(RtcmvReceiver *r)
{
    if (!r) return;
    rtcmv_receiver_detach(r);
    if (atomic_exchange(&r->run, 0)) {
        pthread_mutex_lock(&r->q_lock);
        pthread_cond_signal(&r->q_cv);
        pthread_mutex_unlock(&r->q_lock);
        pthread_join(r->dec_th, NULL);
    }
    for (int i = 0; i < DECODE_Q; i++) free(r->q[i].buf);
    if (r->reasm) rtcmv_reasm_free(r->reasm);
    if (r->dec)   rtcmv_dec_free(r->dec);
    rtcmv_stream_destroy(r->stream);
    if (r->dump)  fclose(r->dump);
    pthread_mutex_destroy(&r->q_lock);
    pthread_mutex_destroy(&r->kf_lock);
    pthread_mutex_destroy(&r->cb_lock);
    pthread_cond_destroy(&r->q_cv);
    free(r);
}

int rtcmv_receiver_attach(RtcmvReceiver *r, int rtc_track)
{
    if (!r || rtc_track < 0 || atomic_load(&r->track) >= 0) return -1;

    if (!r->stream) r->stream = rtcmv_stream_create(r->stream_dir);
    if (!r->stream) return -1;

    int pts[128] = {0};   /* room for every payload type there is */
    int n = rtcGetTrackPayloadTypesForCodec(rtc_track, "VP8", pts, 128);
    memset(r->pt_ok, 0, sizeof(r->pt_ok));
    for (int i = 0; i < n; i++) r->pt_ok[pts[i] & 0x7f] = 1;
    r->pt_known = n > 0;
    if (n <= 0) RTCMV_WARN("no VP8 payload type on track %d (rc=%d); "
                          "accepting any PT", rtc_track, n);

    /* A receiver detached before is attached again: detach left stopping
     * set (on_msg would drop every packet), and the decode thread it
     * started the first time is still running -- a second one would
     * overwrite dec_th, and destroy would join one and free the struct
     * under the other. The picture restarts on a keyframe. */
    pthread_mutex_lock(&r->cb_lock);
    r->stopping = 0;
    pthread_mutex_unlock(&r->cb_lock);
    atomic_store(&r->need_keyframe, 1);

    atomic_store(&r->track, rtc_track);
    rtcmv_reg_set_receiver(rtc_track, r);
    /* Once for the track, as the sender's handlers (rtcmv_sender.c). */
    if (rtcmv_reg_chain_once(rtc_track, RTCMV_CHAIN_RECEIVER))
        rtcChainRtcpReceivingSession(rtc_track);
    rtcSetUserPointer(rtc_track, r);
    rtcSetMessageCallback(rtc_track, on_msg);

    if (!atomic_exchange(&r->run, 1)
            && (RTCMV_RECEIVER_FAULT(RTCMV_FAULT_DECODE_THREAD) ||
                pthread_create(&r->dec_th, NULL, decode_loop, r) != 0)) {
        /* Nothing to decode with: the attach undone, the track the
         * receiver's no more. */
        RTCMV_ERR("receiver: the decode thread did not start");
        atomic_store(&r->run, 0);
        rtcmv_receiver_detach(r);
        return -1;
    }
    RTCMV_INFO("receiver attached track=%d stream=%s", rtc_track,
               rtcmv_stream_name(r->stream));
    return 0;
}

int rtcmv_receiver_detach(RtcmvReceiver *r)
{
    if (!r) return -1;
    RTCMV_INFO("receiver stats: frames_in=%u frames_dec=%u",
              atomic_load(&r->frames_in), atomic_load(&r->frames_dec));
    /* Take cb_lock first: an on_msg already inside its body finishes
     * before we proceed; one that hasn't started yet will see stopping
     * and bail. rtcSetMessageCallback(NULL) then guarantees no new call
     * is dispatched. Safe to free everything after this returns. */
    pthread_mutex_lock(&r->cb_lock);
    r->stopping = 1;
    pthread_mutex_unlock(&r->cb_lock);
    const int id = atomic_exchange(&r->track, -1);

    if (id >= 0) {
        rtcSetMessageCallback(id, NULL);
        rtcSetUserPointer(id, NULL);
        rtcmv_reg_set_receiver(id, NULL);
    }
    return 0;
}

int rtcmv_receiver_start(RtcmvReceiver *r)
{
    (void)r;   /* decode thread + callback already live from attach */
    return r ? 0 : -1;
}

const char *rtcmv_receiver_stream(RtcmvReceiver *r)
{
    return r ? rtcmv_stream_name(r->stream) : NULL;
}
