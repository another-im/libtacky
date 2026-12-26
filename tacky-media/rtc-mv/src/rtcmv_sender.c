/* RtcmvSender: camera -> I420 -> VP8 -> RFC 3550/7741 RTP shipped with
 * rtcSendMessage. No media handler on the track (rtc-ma's model); an
 * inbound PLI is caught via rtcChainPliHandler and forces a keyframe. */

#include "rtcmv_internal.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>

#include <rtc/rtc.h>

struct RtcmvSender {
    RtcmvSenderConfig cfg;
    char       dev_id[256];       /* owned copy; cfg.device_id points here */

    RtcmvCam  *cam;
    RtcmvEnc  *enc;
    int        track;
    int        pt;
    uint32_t   ssrc;
    uint16_t   seq;
    int        pace_us;          /* per-packet spacing while paced; 0 = off */

    atomic_int enabled;
    atomic_int want_kf;
    atomic_int started;
    int64_t    first_ns;

    RtcmvStream   *preview;
    char           stream_dir[256];

    pthread_mutex_t send_lock;   /* serialise encode+send across frames  */

    /* Guards the rtc-worker callbacks (on_pli / on_remb) against detach
     * freeing the encoder / struct under them. */
    pthread_mutex_t cb_lock;
    int             stopping;

    atomic_uint sent_ok, sent_fail;
    /* The bitrate the last REMB asked for, 0 when taken: set on
     * libdatachannel's thread with the registry held, applied on the
     * capture thread, which holds send_lock for the encoder anyway. */
    atomic_uint remb_bps;
};

/* ---- PLI ------------------------------------------------------------- */

/* Both run with the registry held (rtcmv_reg_with_sender): the sender was
 * looked up by track id, and detach unregisters it before destroy frees
 * it, so it stays alive for the whole body. Looking it up and using it
 * after the lookup's lock was dropped was a use-after-free against a
 * ClosePeer that destroys the sender while PLIs are still arriving. */
static void pli_locked(RtcmvSender *s, void *arg)
{
    RTCMV_INFO("PLI received (track=%d)", *(int *)arg);
    pthread_mutex_lock(&s->cb_lock);
    if (!s->stopping) atomic_store(&s->want_kf, 1);
    pthread_mutex_unlock(&s->cb_lock);
}

static void on_pli(int tr, void *ptr)
{
    (void)ptr;
    rtcmv_reg_with_sender(tr, pli_locked, &tr);
}

struct remb_arg { int track; unsigned int bitrate; };

/* Only noted, under the registry: the encoder is retuned on the capture
 * thread (apply_remb), where it waited for an encode in progress with the
 * registry held, and every track's PLI and REMB with it. Capped at
 * RTCMV_REMB_MAX_BPS: a peer's 2^32-1 would wrap the encoder's int. */
static void remb_locked(RtcmvSender *s, void *arg)
{
    const struct remb_arg *a = arg;
    unsigned int bitrate = a->bitrate;
    RTCMV_DBG("REMB received bitrate=%u (track=%d)", bitrate, a->track);
    pthread_mutex_lock(&s->cb_lock);
    if (!s->stopping && bitrate >= 50000) {
        if (bitrate > RTCMV_REMB_MAX_BPS) {
            RTCMV_INFO("REMB bitrate=%u above the %d ceiling, capped", bitrate, RTCMV_REMB_MAX_BPS);
            bitrate = RTCMV_REMB_MAX_BPS;
        }
        atomic_store(&s->remb_bps, bitrate);
    } else if (bitrate < 50000) {
        RTCMV_WARN("REMB bitrate=%u below 50000 floor, ignored", bitrate);
    }
    pthread_mutex_unlock(&s->cb_lock);
}

/* The bitrate a REMB asked for, if one did since: under send_lock. */
static void apply_remb(RtcmvSender *s)
{
    const unsigned int bitrate = atomic_exchange(&s->remb_bps, 0);
    if (!bitrate || !s->enc) return;
    RTCMV_INFO("applying REMB bitrate=%u", bitrate);
    rtcmv_enc_set_bitrate(s->enc, (int)bitrate);
}

static void on_remb(int tr, unsigned int bitrate, void *ptr)
{
    (void)ptr;
    struct remb_arg a = { tr, bitrate };
    rtcmv_reg_with_sender(tr, remb_locked, &a);
}

/* ---- RTP emit ------------------------------------------------------- */

static void emit_rtp(const uint8_t *pkt, size_t len, void *ud)
{
    RtcmvSender *s = ud;
    int rc = rtcSendMessage(s->track, (const char *)pkt, (int)len);
    if (rc >= 0) {
        atomic_fetch_add(&s->sent_ok, 1);
    } else {
        atomic_fetch_add(&s->sent_fail, 1);
        RTCMV_WARN("rtcSendMessage failed rc=%d len=%zu", rc, len);
    }
    /* Spread a large frame's packets out so the keyframe burst that
     * follows a PLI doesn't self-congest the path and trigger another. */
    if (s->pace_us > 0) usleep(s->pace_us);
}

struct enc_ctx { RtcmvSender *s; uint32_t ts; };

/* Encoded VP8 frames much bigger than a steady-state interframe are
 * keyframes; pace those. ~8 KB is well above a 400 kbps @ 20 fps delta
 * (~2.5 KB) and well below a 640x480 keyframe (20-40 KB). */
#define RTCMV_PACE_FRAME_BYTES 8000
#define RTCMV_PACE_US          400

static void emit_encoded(const uint8_t *data, size_t len, int keyframe, void *ud)
{
    struct enc_ctx *c = ud;
    RTCMV_DBG("encoded frame ts=%u len=%zu keyframe=%d first_byte=0x%02x",
             c->ts, len, keyframe, len ? data[0] : 0);
    c->s->pace_us = (keyframe || len > RTCMV_PACE_FRAME_BYTES) ? RTCMV_PACE_US : 0;
    rtcmv_rtp_packetize(data, len, keyframe, c->s->ssrc, (uint8_t)c->s->pt,
                        &c->s->seq, c->ts, RTCMV_DEFAULT_MTU_PAYLOAD,
                        emit_rtp, c->s);
    c->s->pace_us = 0;
}

/* ---- camera frame ------------------------------------------------- */

static void on_cam_frame(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                         int w, int h, int64_t mono_ns, void *ud)
{
    RtcmvSender *s = ud;
    if (!atomic_load(&s->started)) return;

    if (s->preview)
        rtcmv_stream_publish(s->preview, y, w, u, w / 2, v, w / 2, w, h,
                             s->first_ns ? mono_ns - s->first_ns : 0, 1);

    if (!atomic_load(&s->enabled)) return;
    /* DTLS-SRTP isn't necessarily up yet when capture starts; a keyframe
     * sent before the track opens is just dropped, and nothing re-arms
     * want_kf until the peer notices and PLIs us - which is the multi-second
     * black screen this avoids. */
    if (!rtcIsOpen(s->track)) {
        RTCMV_DBG("track not open yet, dropping camera frame %dx%d", w, h);
        return;
    }

    pthread_mutex_lock(&s->send_lock);
    /* A camera switched mid-call (reopen) may run at another native size
     * than the one the encoder was made for -- V4L2 gives the driver's
     * nearest -- and the encoder refuses every frame of another size, so
     * the peer would see a frozen picture for the rest of the call. A new
     * encoder at the new size, at the bitrate the old one had reached,
     * starting on a keyframe. */
    int bitrate = s->cfg.start_bitrate ? s->cfg.start_bitrate : 400000;
    if (s->enc && !rtcmv_enc_is_size(s->enc, w, h)) {
        RTCMV_INFO("camera size now %dx%d: new encoder", w, h);
        bitrate = rtcmv_enc_bitrate(s->enc);
        rtcmv_enc_free(s->enc);
        s->enc = NULL;
    }
    if (!s->enc) {
        s->enc = rtcmv_enc_new(w, h, s->cfg.fps ? s->cfg.fps : 30, bitrate);
        if (!s->enc) {
            RTCMV_ERR("encoder creation failed for %dx%d", w, h);
            pthread_mutex_unlock(&s->send_lock);
            return;
        }
        if (!s->first_ns) s->first_ns = mono_ns;
        atomic_store(&s->want_kf, 1);
        RTCMV_INFO("encoder created %dx%d", w, h);
    }

    apply_remb(s);
    const int64_t rel = mono_ns - s->first_ns;
    const uint32_t ts = (uint32_t)((rel < 0 ? 0 : rel) * 9 / 100000);  /* 90 kHz */
    const int force_kf = atomic_exchange(&s->want_kf, 0);
    if (force_kf) RTCMV_INFO("forcing keyframe on next encode");

    struct enc_ctx c = { s, ts };
    rtcmv_enc_frame(s->enc, y, u, v, w, h, force_kf, emit_encoded, &c);
    pthread_mutex_unlock(&s->send_lock);
}

/* ---- the camera lost ------------------------------------------------ */

/* From the camera's capture thread as it quits (rtcmv_cam_fail). */
static void on_cam_lost(void *ud, const char *why)
{
    RtcmvSender *s = ud;
    if (s->cfg.on_camera_lost) s->cfg.on_camera_lost(s->cfg.camera_lost_user, why);
}

static RtcmvCam *open_cam(RtcmvSender *s)
{
    RtcmvCam *c = rtcmv_cam_share_open(s->cfg.device_id, s->cfg.width, s->cfg.height,
                                 s->cfg.fps, on_cam_frame, s);
    rtcmv_cam_on_lost(c, on_cam_lost, s);
    return c;
}

/* ---- public API -------------------------------------------------- */

RtcmvSender *rtcmv_sender_new(const RtcmvSenderConfig *cfg)
{
    RtcmvSender *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    if (cfg) s->cfg = *cfg;
    if (cfg && cfg->device_id) snprintf(s->dev_id, sizeof(s->dev_id), "%s", cfg->device_id);
    s->cfg.device_id = s->dev_id[0] ? s->dev_id : NULL;
    if (cfg && cfg->stream_dir)
        snprintf(s->stream_dir, sizeof(s->stream_dir), "%s", cfg->stream_dir);
    s->cfg.stream_dir = s->stream_dir;
    if (s->cfg.width  <= 0) s->cfg.width  = 640;
    if (s->cfg.height <= 0) s->cfg.height = 480;
    if (s->cfg.fps    <= 0) s->cfg.fps    = 30;
    s->track = -1;
    atomic_init(&s->enabled, 1);
    atomic_init(&s->want_kf, 1);
    atomic_init(&s->started, 0);
    pthread_mutex_init(&s->send_lock, NULL);
    pthread_mutex_init(&s->cb_lock, NULL);

    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    s->ssrc = (uint32_t)(t.tv_nsec ^ ((uint64_t)t.tv_sec << 12) ^ (uintptr_t)s);
    if (!s->ssrc) s->ssrc = 0x565738u;
    s->seq  = (uint16_t)(t.tv_nsec ^ ((uintptr_t)s >> 4));
    return s;
}

void rtcmv_sender_destroy(RtcmvSender *s)
{
    if (!s) return;
    rtcmv_sender_detach(s);
    if (s->cam) rtcmv_cam_close(s->cam);
    if (s->enc) rtcmv_enc_free(s->enc);
    rtcmv_stream_destroy(s->preview);
    pthread_mutex_destroy(&s->send_lock);
    pthread_mutex_destroy(&s->cb_lock);
    free(s);
}

int rtcmv_sender_attach(RtcmvSender *s, int rtc_track)
{
    if (!s || rtc_track < 0 || s->track >= 0) return -1;

    /* Room for every payload type there is: a line may carry VP8 at
     * several (libwebrtc offers it with and without a profile), and a
     * smaller array than they need is no answer at all. The first. */
    int pts[128] = {0};
    int n = rtcGetTrackPayloadTypesForCodec(rtc_track, "VP8", pts, 128);
    if (n <= 0) {
        RTCMV_ERR("no VP8 payload type on track %d (rc=%d)", rtc_track, n);
        return -1;
    }
    s->pt = pts[0];
    /* A sender detached before is attached again: detach left stopping set,
     * which would keep every PLI and REMB from reaching it. */
    pthread_mutex_lock(&s->cb_lock);
    s->stopping = 0;
    s->track = rtc_track;
    pthread_mutex_unlock(&s->cb_lock);
    /* Send with the SSRC the m-line announced, when it announced one: a
     * peer that demuxes by SSRC (libdatachannel does, once a connection
     * carries more than one track) has only the SDP to go by, and a
     * random SSRC it was never told about is dropped on arrival. */
    uint32_t announced[4];
    int n_announced = rtcGetSsrcsForTrack(rtc_track, announced, 4);
    if (n_announced > 0 && announced[0] != 0) s->ssrc = announced[0];
    rtcmv_reg_set_sender(rtc_track, s);
    /* Answer NACKs from the peer by retransmitting from a small cache -
     * a big win against libwebrtc, which NACKs aggressively. (Our own
     * receiver doesn't generate NACKs yet, so the other direction still
     * leans on keyframe requests.) The responder is an outgoing-chain
     * handler; our hand-built RTP passes through it unmodified. */
    /* Once for the track: chained again on a re-attach, each PLI and
     * REMB would reach the sender once per chain. */
    if (rtcmv_reg_chain_once(rtc_track, RTCMV_CHAIN_SENDER)) {
        rtcChainRtcpNackResponder(rtc_track, 512);
        rtcChainPliHandler(rtc_track, on_pli);
        rtcChainRembHandler(rtc_track, on_remb);
    }

    if (s->cfg.want_preview && !s->preview && !s->cfg.no_camera)
        s->preview = rtcmv_stream_create(s->stream_dir);

    if (!s->cam && !s->cfg.no_camera) {
        s->cam = open_cam(s);
        if (!s->cam) { RTCMV_ERR("camera open failed"); }
    }
    RTCMV_INFO("sender attached track=%d pt=%d ssrc=%u preview=%d",
               rtc_track, s->pt, s->ssrc, s->preview != NULL);
    return 0;
}

int rtcmv_sender_detach(RtcmvSender *s)
{
    if (!s) return -1;
    RTCMV_INFO("sender stats: sent_ok=%u sent_fail=%u",
              atomic_load(&s->sent_ok), atomic_load(&s->sent_fail));
    pthread_mutex_lock(&s->cb_lock);
    s->stopping = 1;
    const int id = s->track;
    pthread_mutex_unlock(&s->cb_lock);
    if (id < 0) return -1;
    /* Stop (and join) the capture thread before clearing s->track - it
     * reads s->track unlocked via rtcIsOpen(), so clearing it earlier
     * races with a still-running on_cam_frame. */
    if (s->cam) rtcmv_cam_stop(s->cam);
    atomic_store(&s->started, 0);
    pthread_mutex_lock(&s->cb_lock);
    s->track = -1;
    pthread_mutex_unlock(&s->cb_lock);
    rtcmv_reg_set_sender(id, NULL);
    return 0;
}

int rtcmv_sender_start(RtcmvSender *s)
{
    if (!s || s->track < 0) return -1;
    /* A camera whose capture thread quit (the device unplugged) delivers
     * nothing more; starting it again is refused, so the caller knows to
     * reopen rather than wait on a black picture. */
    if (s->cam && rtcmv_cam_failed(s->cam)) {
        RTCMV_ERR("camera %s has stopped; reopen it",
                  s->cfg.device_id ? s->cfg.device_id : "(default)");
        return -1;
    }
    atomic_store(&s->started, 1);
    if (s->cam) return rtcmv_cam_start(s->cam);
    /* No camera opened (attach said why): nothing will be sent, and the
     * caller hears so rather than success. The sender stays armed: a
     * camera rtcmv_sender_reopen opens later starts at once. */
    return -1;
}

int rtcmv_sender_reopen(RtcmvSender *s, const char *device_id)
{
    if (!s) return -1;
    const int was_started = atomic_load(&s->started);
    if (s->cam) { rtcmv_cam_close(s->cam); s->cam = NULL; }
    snprintf(s->dev_id, sizeof(s->dev_id), "%s", device_id ? device_id : "");
    s->cfg.device_id = s->dev_id[0] ? s->dev_id : NULL;
    s->cam = open_cam(s);
    if (!s->cam) return -1;
    /* Released, or never made (no_camera): no frame comes before the start. */
    if (s->track >= 0 && s->cfg.want_preview && !s->preview)
        s->preview = rtcmv_stream_create(s->stream_dir);
    return was_started ? rtcmv_cam_start(s->cam) : 0;
}

int rtcmv_sender_release_camera(RtcmvSender *s)
{
    if (!s) return -1;
    /* No frame callback of ours runs once the share is closed. */
    if (s->cam) { rtcmv_cam_close(s->cam); s->cam = NULL; }
    rtcmv_stream_destroy(s->preview);
    s->preview = NULL;
    return 0;
}

int rtcmv_sender_set_enabled(RtcmvSender *s, int on)
{
    if (!s) return -1;
    atomic_store(&s->enabled, on ? 1 : 0);
    if (on) atomic_store(&s->want_kf, 1);
    return 0;
}

int rtcmv_sender_set_bitrate(RtcmvSender *s, int bps)
{
    if (!s) return -1;
    pthread_mutex_lock(&s->send_lock);
    const int rc = s->enc ? rtcmv_enc_set_bitrate(s->enc, bps) : -1;
    pthread_mutex_unlock(&s->send_lock);
    return rc;
}

int rtcmv_sender_request_keyframe(RtcmvSender *s)
{
    if (!s) return -1;
    atomic_store(&s->want_kf, 1);
    return 0;
}

const char *rtcmv_sender_preview_stream(RtcmvSender *s)
{
    return s ? rtcmv_stream_name(s->preview) : NULL;
}

int rtcmv_sender_camera_failed(RtcmvSender *s)
{
    return s && s->cam ? rtcmv_cam_failed(s->cam) : 0;
}
