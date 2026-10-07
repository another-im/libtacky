/* rtcmv_internal.h - shared internals, not installed. */
#ifndef RTCMV_INTERNAL_H
#define RTCMV_INTERNAL_H

#include "rtcmv.h"

#include <stdatomic.h>
#include <stdint.h>
#include <stddef.h>

/* ---- logging ---------------------------------------------------------- */
void rtcmv_log(rtcmvLogLevel level, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));

#define RTCMV_LOGF(lvl, ...) rtcmv_log((lvl), __VA_ARGS__)
#define RTCMV_ERR(...)  RTCMV_LOGF(RTCMV_LOG_ERROR,   __VA_ARGS__)
#define RTCMV_WARN(...) RTCMV_LOGF(RTCMV_LOG_WARNING, __VA_ARGS__)
#define RTCMV_INFO(...) RTCMV_LOGF(RTCMV_LOG_INFO,    __VA_ARGS__)
#define RTCMV_DBG(...)  RTCMV_LOGF(RTCMV_LOG_DEBUG,   __VA_ARGS__)

/* ==================================================================== */
/* RTP - RFC 3550 fixed header + RFC 7741 VP8 payload descriptor.        */
/* ==================================================================== */

#define RTCMV_RTP_HDR_LEN      12
#define RTCMV_VP8_DESC_MIN     1       /* X=0,I=0,L=0,T=0,K=0 => 1 byte  */
#define RTCMV_RTP_MAX_PKT      1500
#define RTCMV_DEFAULT_MTU_PAYLOAD 1200 /* bytes of media after headers   */

/* Build a 12-byte header. marker != 0 sets the M bit. */
void rtcmv_rtp_build_header(uint8_t out[RTCMV_RTP_HDR_LEN],
                            uint8_t pt, uint16_t seq, uint32_t ts,
                            uint32_t ssrc, int marker);

/* Packetize one encoded VP8 frame. Calls `emit(pkt, len, ud)` once per
 * RTP packet, in order, marker set on the last. `seq_io` is advanced by
 * the number of packets emitted. Returns packet count, or -1. */
typedef void (*rtcmv_emit_fn)(const uint8_t *pkt, size_t len, void *ud);
int rtcmv_rtp_packetize(const uint8_t *frame, size_t frame_len,
                        int is_keyframe, uint32_t ssrc, uint8_t pt,
                        uint16_t *seq_io, uint32_t timestamp,
                        size_t mtu_payload,
                        rtcmv_emit_fn emit, void *ud);

/* Parsed view of one inbound RTP/VP8 packet. `payload` points into the
 * caller's buffer (past the RTP header + VP8 descriptor). */
typedef struct {
    uint16_t       seq;
    uint32_t       timestamp;
    uint32_t       ssrc;
    uint8_t        pt;
    int            marker;
    int            start_of_partition;   /* VP8 S bit on partition 0     */
    const uint8_t *payload;
    size_t         payload_len;
} RtcmvRtpView;

/* 0 on success, -1 malformed / not VP8-shaped. */
int rtcmv_rtp_parse(const uint8_t *pkt, size_t len, RtcmvRtpView *out);

/* ---- frame reassembly ---------------------------------------------- */

#define RTCMV_REASM_MAX_FRAME   (512 * 1024)
#define RTCMV_REASM_WINDOW      128     /* packets held before we give up */

typedef struct RtcmvReasm RtcmvReasm;

/* emit_frame(frame, len, keyframe, timestamp, ud) is called once per
 * fully reassembled frame, in timestamp order. request_keyframe(ud) is
 * called when a gap makes the current frame unrecoverable. */
typedef struct {
    void (*emit_frame)(const uint8_t *frame, size_t len, int keyframe,
                       uint32_t timestamp, void *ud);
    void (*request_keyframe)(void *ud);
    void  *ud;
} RtcmvReasmSink;

RtcmvReasm *rtcmv_reasm_new(const RtcmvReasmSink *sink);
void        rtcmv_reasm_free(RtcmvReasm *);
void        rtcmv_reasm_reset(RtcmvReasm *);
/* Feed one parsed packet. */
void        rtcmv_reasm_push(RtcmvReasm *, const RtcmvRtpView *v);
/* A packet with no VP8 in it (padding) still takes a sequence number. */
void        rtcmv_reasm_note_seq(RtcmvReasm *, uint16_t seq, uint32_t ssrc);

typedef struct {
    uint64_t frames_emitted;
    uint64_t frames_abandoned;   /* incomplete frame given up on           */
    uint64_t frames_missing;     /* whole frame lost between two frames     */
    uint64_t keyframe_requests;  /* sink->request_keyframe invocations      */
} RtcmvReasmStats;
void rtcmv_reasm_stats(const RtcmvReasm *, RtcmvReasmStats *out);

/* Rate-limit an event to at most once per min_gap_ns. *last_ns holds the
 * last-allowed time (0 = never). Returns 1 and updates *last_ns when the
 * event is allowed, 0 otherwise. Used to throttle keyframe requests. */
int rtcmv_kf_throttle(int64_t *last_ns, int64_t now_ns, int64_t min_gap_ns);

/* ==================================================================== */
/* Frame stream.                                                        */
/* ==================================================================== */

/* Tight I420 size; chroma rounds up for odd sizes. */
static inline size_t rtcmv_i420_bytes(int w, int h)
{
    return (size_t)w * h + 2 * ((size_t)((w + 1) / 2) * ((h + 1) / 2));
}

/* ==================================================================== */
/* Colour conversion -> tightly packed I420.                            */
/* ==================================================================== */

/* dst planes must hold w*h (Y) and (w/2)*(h/2) (U,V). w,h even. */
void rtcmv_i420_from_yuyv(const uint8_t *src, int src_stride,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h);
void rtcmv_i420_from_nv12(const uint8_t *sy, int sy_stride,
                          const uint8_t *suv, int suv_stride,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h);
/* YV12 == I420 with U/V swapped. */
void rtcmv_i420_from_yv12(const uint8_t *src_y, int sys,
                          const uint8_t *src_v, int svs,
                          const uint8_t *src_u, int sus,
                          uint8_t *y, uint8_t *u, uint8_t *v, int w, int h);

/* ==================================================================== */
/* VP8 encode / decode (libvpx). Only compiled when !RTCMV_CORE_ONLY.    */
/* ==================================================================== */

typedef struct RtcmvEnc RtcmvEnc;

RtcmvEnc *rtcmv_enc_new(int w, int h, int fps, int bitrate_bps);
void      rtcmv_enc_free(RtcmvEnc *);
int       rtcmv_enc_set_bitrate(RtcmvEnc *, int bps);
/* 1 when the encoder was configured for w x h. */
int       rtcmv_enc_is_size(const RtcmvEnc *, int w, int h);
/* The bitrate it runs at now, in bps. */
int       rtcmv_enc_bitrate(const RtcmvEnc *);
/* The configuration libvpx runs with: what rtcmv_enc_new tuned, with the
 * bitrate set_bitrate last applied. A test reads it back; the caller
 * does not include libvpx's headers for it. */
struct vpx_codec_enc_cfg;
const struct vpx_codec_enc_cfg *rtcmv_enc_cfg(const RtcmvEnc *);
/* The quantizer the last frame was encoded at, on libvpx's 0..63 scale
 * (the one rc_min/max_quantizer use), as libvpx reports it; -1 when it
 * does not. */
int       rtcmv_enc_last_quantizer(RtcmvEnc *);

/* Encode one tightly-packed I420 frame. force_kf != 0 forces a keyframe.
 * emit(data, len, keyframe, ud) is called once per output packet (VP8:
 * one per frame). Returns 0, or -1. */
typedef void (*rtcmv_enc_emit_fn)(const uint8_t *data, size_t len,
                                  int keyframe, void *ud);
int rtcmv_enc_frame(RtcmvEnc *, const uint8_t *y, const uint8_t *u,
                    const uint8_t *v, int w, int h, int force_kf,
                    rtcmv_enc_emit_fn emit, void *ud);

typedef struct RtcmvDec RtcmvDec;

RtcmvDec *rtcmv_dec_new(void);
void      rtcmv_dec_free(RtcmvDec *);

/* The largest picture a keyframe may declare before it is refused unread.
 * libvpx sizes its reference buffers from the keyframe header's 14-bit
 * width and height, so without a cap a single hostile keyframe claiming
 * 16383x16383 costs the receiver ~1.6 GB and a second of one core per
 * frame. 4096 on each side is well past anything a call renders and
 * bounds the decoder plus the repack buffer at ~100 MB. */
#define RTCMV_DEC_MAX_WIDTH   4096
#define RTCMV_DEC_MAX_HEIGHT  4096

/* Decode one complete VP8 frame; on success calls emit with tight I420.
 * Returns 0, or -1 (emit not called). A keyframe declaring more than
 * RTCMV_DEC_MAX_WIDTH x RTCMV_DEC_MAX_HEIGHT is refused before libvpx
 * sees it (frames_refused, and frames_failed, count it). After several
 * consecutive decode failures the libvpx decoder is destroyed and
 * re-created, so a corrupt-stream wedge clears once a fresh keyframe
 * arrives. */
typedef void (*rtcmv_dec_emit_fn)(const uint8_t *y, const uint8_t *u,
                                  const uint8_t *v, int w, int h, void *ud);
int rtcmv_dec_frame(RtcmvDec *, const uint8_t *data, size_t len,
                    rtcmv_dec_emit_fn emit, void *ud);

typedef struct {
    uint64_t frames_ok;
    uint64_t frames_failed;      /* includes frames_refused                 */
    uint64_t frames_refused;     /* keyframes over RTCMV_DEC_MAX_*, unread  */
    uint64_t resets;             /* decoder torn down + reinited            */
} RtcmvDecStats;
void rtcmv_dec_stats(const RtcmvDec *, RtcmvDecStats *out);
/* Test seam: while > 0 the decoder's (re)init fails, counting down one
 * per attempt; a reset whose re-init failed is retried on the next frame. */
extern int rtcmv_dec_fail_init_for_test;

/* Keyframe gate: a dropped frame (reassembly loss) or a decode failure
 * leaves libvpx's reference state stale. The next interframe can still
 * reassemble cleanly and decode without error - it just comes out
 * decoded against the wrong reference, which is corrupted output rather
 * than a caught failure. So once either happens, nothing but a keyframe
 * is let through until one is admitted. Plain functions on an
 * atomic_int the caller owns, so the receiver's real state and a test's
 * synthetic one go through the same logic.
 *
 * The gate opens on admission (the rtc thread) and only shuts on the
 * decode thread, never opens there. Admission is what the interframes
 * queued behind a keyframe depend on, so it is where the gate opens; and
 * a decode that opened it too would reopen it after a loss that came in
 * between: keyframe K admitted and queued, interframe I2 lost (gate shut,
 * keyframe asked for), K decoded - and the intact I3, depending on I2,
 * admitted and decoded against a stale reference: corruption until the
 * keyframe already asked for lands. */
static inline int rtcmv_kfgate_admit(atomic_int *need_keyframe, int is_keyframe)
{
    return is_keyframe || !atomic_load(need_keyframe);
}
/* Frames queued behind a keyframe depend on it: open on admission, not decode. */
static inline void rtcmv_kfgate_on_admit_keyframe(atomic_int *need_keyframe)
{
    atomic_store(need_keyframe, 0);
}
static inline void rtcmv_kfgate_on_loss(atomic_int *need_keyframe)
{
    atomic_store(need_keyframe, 1);
}
/* A failed decode (keyframe or not) leaves the reference stale: shut. A
 * successful one changes nothing, whatever the frame was. */
static inline void rtcmv_kfgate_on_decode(atomic_int *need_keyframe, int decode_ok)
{
    if (!decode_ok) atomic_store(need_keyframe, 1);
}

/* ==================================================================== */
/* Camera capture. Backends: v4l2 (Linux), test (synthetic).            */
/* ==================================================================== */

/* Delivered on the backend's capture thread. Planes are tightly packed
 * I420 valid only for the duration of the call. mono_ns is a
 * CLOCK_MONOTONIC capture timestamp. */
typedef void (*RtcmvCamFrameFn)(const uint8_t *y, const uint8_t *u,
                                const uint8_t *v, int w, int h,
                                int64_t mono_ns, void *ud);

/* Common prefix every backend's cam struct begins with; the backend
 * allocates sizeof(its own struct) and fills the fn pointers. */
struct RtcmvCam {
    void (*close_fn)(struct RtcmvCam *);
    int  (*start_fn)(struct RtcmvCam *);
    int  (*stop_fn)(struct RtcmvCam *);
    int  w, h, fps;
    RtcmvCamFrameFn cb;
    void *ud;
    /* Set once (rtcmv_cam_fail) when the backend's capture thread quit on
     * an error it cannot recover from - the device unplugged - so the
     * frame callback will not fire again; start refuses such a camera
     * and the sender says so. The synthetic camera never sets it. */
    atomic_int failed;
};
typedef struct RtcmvCam RtcmvCam;

void rtcmv_cam_list_add(RtcmvCameraList *l, int *cap,
                        const char *name, const char *id, int facing);
/* A backend's capture thread has stopped for good: logs why, once, and
 * marks the camera failed. */
void rtcmv_cam_fail(RtcmvCam *, const char *why);

RtcmvCam *rtcmv_cam_open(const char *device_id, int w, int h, int fps,
                         RtcmvCamFrameFn cb, void *ud);
void      rtcmv_cam_close(RtcmvCam *);
int       rtcmv_cam_start(RtcmvCam *);
int       rtcmv_cam_stop(RtcmvCam *);
void      rtcmv_cam_geometry(RtcmvCam *, int *w, int *h);
/* 1 once the camera's capture thread has quit on an error (see failed). */
int       rtcmv_cam_failed(const RtcmvCam *);

/* Backend enumerate hooks - each translation unit that is linked in
 * contributes; the dispatcher calls whichever exist. Return count added. */
int rtcmv_cam_v4l2_enumerate(RtcmvCameraList *out, int *cap);
int rtcmv_cam_test_enumerate(RtcmvCameraList *out, int *cap);
RtcmvCam *rtcmv_cam_v4l2_open(const char *id, int w, int h, int fps,
                              RtcmvCamFrameFn cb, void *ud);
RtcmvCam *rtcmv_cam_test_open(const char *id, int w, int h, int fps,
                              RtcmvCamFrameFn cb, void *ud);

#ifdef RTCMV_TESTING
/* The V4L2 backend's system calls, replaceable by a test (a fake device
 * that plays back canned frames and answers with the driver's errors).
 * Only in a build configured with RTCMV_TESTING=ON (the coverage build);
 * NULL, the default, is the real calls. */
typedef struct {
    int   (*open_fn)(const char *path, int flags);
    int   (*ioctl_fn)(int fd, unsigned long req, void *arg);
    void *(*mmap_fn)(size_t len, int fd, long offset);
    int   (*munmap_fn)(void *p, size_t len);
    int   (*close_fn)(int fd);
} RtcmvV4l2Sys;
extern const RtcmvV4l2Sys *rtcmv_v4l2_sys;

/* A test makes one libvpx call fail, as libvpx can (out of memory, a
 * configuration it refuses): called with the call's name (the encoder's
 * "config_default", "config_set", "img_wrap", "encode", the decoder's
 * "dec_init"), nonzero fails it. NULL, the default, fails nothing. */
extern int (*rtcmv_test_vpx_fail)(const char *call);
#define RTCMV_VPX_FAILS(call) (rtcmv_test_vpx_fail && rtcmv_test_vpx_fail(call))

/* Called on the receiver's decode thread before each frame it decodes:
 * a test holds the thread there to let the queue in front of it fill. */
extern void (*rtcmv_test_before_decode)(void);
#else
#define RTCMV_VPX_FAILS(call) 0
#endif

int64_t rtcmv_now_ns(void);   /* CLOCK_MONOTONIC nanoseconds */

/* ==================================================================== */
/* track id -> {sender, receiver} registry. A sendrecv video track has  */
/* one id shared by both; libdatachannel's single user-pointer slot     */
/* isn't enough, and PLI/message callbacks only get the id, so route    */
/* through here.                                                        */
/* ==================================================================== */

void           rtcmv_reg_set_sender(int track, RtcmvSender *s);
void           rtcmv_reg_set_receiver(int track, RtcmvReceiver *r);
RtcmvSender   *rtcmv_reg_sender(int track);
RtcmvReceiver *rtcmv_reg_receiver(int track);

/* Run fn(sender, arg) with the registry held, so a sender cannot be
 * unregistered -- and then freed -- while fn is inside it: the PLI and
 * REMB callbacks, which arrive on libdatachannel's thread with only the
 * track id, go through here. Returns 0 when a sender was found. */
int            rtcmv_reg_with_sender(int track,
                                     void (*fn)(RtcmvSender *, void *),
                                     void *arg);

#endif /* RTCMV_INTERNAL_H */
