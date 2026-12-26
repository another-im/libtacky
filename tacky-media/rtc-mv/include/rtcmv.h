/* rtcmv.h - libdatachannel + libvpx video adapter.
 *
 * Sibling of rtc-ma. Binds a libdatachannel track id (the int from
 * rtcAddTrack) to a local camera and a VP8
 * codec: outbound frames become RFC 3550 + RFC 7741 RTP packets shipped
 * with rtcSendMessage (no media handler on the track, exactly like
 * rtc-ma); inbound RTP is reassembled, decoded, and published into a
 * frame stream that a frontend connects to and renders.
 *
 * VP8 only. I420 frames only. Everything in this header is the stable
 * C API: libtackymedia and any host binding are thin lifecycle wrappers
 * over it, and a renderer reads the frames with the frame stream reader
 * (RtcmvFrameReader, below).
 */

#ifndef RTCMV_H
#define RTCMV_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------------ */
/* Logging - identical contract to rtc-ma's rtcmaInitLogger.          */
/* ------------------------------------------------------------------ */

typedef enum {
    RTCMV_LOG_NONE = 0,
    RTCMV_LOG_FATAL,
    RTCMV_LOG_ERROR,
    RTCMV_LOG_WARNING,
    RTCMV_LOG_INFO,
    RTCMV_LOG_DEBUG,
    RTCMV_LOG_VERBOSE
} rtcmvLogLevel;

typedef void (*rtcmvLogCallbackFunc)(rtcmvLogLevel level, const char *message);

/* Last-writer-wins; callable from any thread. NULL cb -> stderr. */
void rtcmvInitLogger(rtcmvLogLevel level, rtcmvLogCallbackFunc cb);

/* ------------------------------------------------------------------ */
/* Pixel format tag carried in each frame header (FourCC, LE)         */
/* ------------------------------------------------------------------ */

#define RTCMV_FMT_I420  0x30323449u  /* 'I','4','2','0' */

/* ------------------------------------------------------------------ */
/* Frame stream                                                       */
/* ------------------------------------------------------------------ */

/* Frames reach a frontend over a byte stream: a Unix socket at a path
 * on POSIX, a named pipe on Windows. One reader at a time; a newly
 * connected reader replaces the current one and is first sent the last
 * frame published. Each frame is a header followed by its payload, all
 * little-endian:
 *
 *   off size field
 *     0  u32  magic        RTCMV_FRAME_MAGIC
 *     4  u16  version      1
 *     6  u16  header_len   40; a reader skips any bytes past the 40 it knows
 *     8  u32  format       RTCMV_FMT_I420
 *    12  u32  flags        bit0 = keyframe
 *    16  u32  width
 *    20  u32  height
 *    24  u32  payload_len  Y (w*h), U, V ((w+1)/2 * (h+1)/2 each), packed
 *    28  u32  reserved     0
 *    32  i64  pts_ns
 *
 * The writer never blocks the publishing thread: a reader that falls
 * behind skips to the newest frame. */

#define RTCMV_FRAME_MAGIC        0x31465654u   /* 'T','V','F','1' */
#define RTCMV_FRAME_VERSION      1
#define RTCMV_FRAME_HEADER_BYTES 40
#define RTCMV_FRAME_MAX_PAYLOAD  (64u * 1024 * 1024)

typedef struct RtcmvStream RtcmvStream;

/* Start serving a new stream. POSIX: a socket at dir/tv-<hex>.sock, mode
 * 0600 (dir NULL/"" = $TMPDIR or /tmp); Windows: \\.\pipe\tv-<hex>,
 * current user only, dir ignored. NULL on failure. */
RtcmvStream *rtcmv_stream_create(const char *dir);
/* The name a reader connects to; valid until destroy. */
const char  *rtcmv_stream_name(const RtcmvStream *);
/* Queue one I420 frame, replacing any not yet sent. Planes may be
 * strided; they are packed on the wire. Returns 0, or -1 on bad
 * arguments or allocation failure. Never blocks on the reader. */
int          rtcmv_stream_publish(RtcmvStream *,
                                  const uint8_t *y, int sy,
                                  const uint8_t *u, int su,
                                  const uint8_t *v, int sv,
                                  int w, int h, int64_t pts_ns, int keyframe);
/* Disconnect the reader, stop serving, remove the socket file. */
void         rtcmv_stream_destroy(RtcmvStream *);
/* Remove socket files in dir left by a stream whose process died (they
 * refuse connections). Only sockets owned by the effective uid are
 * probed, without blocking (100 ms at most each). Returns how many were
 * removed; 0 on Windows. */
int          rtcmv_stream_sweep(const char *dir);

/* Reader side. Connect to a stream by name: returns a blocking fd on
 * POSIX, a HANDLE on Windows, or -1. The caller owns it. */
intptr_t     rtcmv_stream_connect(const char *name);

typedef struct {
    int64_t  pts_ns;
    int      width, height;
    int      keyframe;
    uint32_t format;
} RtcmvFrameMeta;

/* Incremental parser for the bytes read off a stream. */
typedef struct RtcmvFrameReader RtcmvFrameReader;

RtcmvFrameReader *rtcmv_frame_reader_new(void);
void              rtcmv_frame_reader_free(RtcmvFrameReader *);
/* Consume `len` bytes. Returns how many frames they completed, or -1 on
 * a malformed stream (the connection has no resync point: drop it). */
int               rtcmv_frame_reader_feed(RtcmvFrameReader *,
                                          const uint8_t *data, size_t len);
/* The newest completed frame not yet taken, or NULL. The planes stay
 * valid until the next feed. */
const uint8_t    *rtcmv_frame_reader_take(RtcmvFrameReader *, RtcmvFrameMeta *meta);

/* ------------------------------------------------------------------ */
/* Cameras                                                            */
/* ------------------------------------------------------------------ */

typedef struct {
    char        name[256];
    const char *id;        /* opaque, pass back as device_id            */
    int         facing;    /* 0 unknown, 1 front, 2 back                */
} RtcmvCamera;

typedef struct {
    RtcmvCamera *items;
    int          count;
} RtcmvCameraList;

int  rtcmv_enumerate_cameras(RtcmvCameraList *out);
void rtcmv_camera_list_free(RtcmvCameraList *);

/* ------------------------------------------------------------------ */
/* Sender: camera -> VP8 -> RTP on a libdatachannel track             */
/* ------------------------------------------------------------------ */

typedef struct RtcmvSender RtcmvSender;

typedef struct {
    const char *device_id;     /* NULL / "" = system default; "test" = synthetic */
    int width, height;         /* capture request; 0 = 640x480          */
    int fps;                   /* 0 = 30                                 */
    int start_bitrate;         /* bps; 0 = 400000                       */
    int want_preview;          /* also expose a pre-encode preview stream */
    const char *stream_dir;    /* see rtcmv_stream_create                */
    /* The camera stopped by itself (unplugged): called once per camera
     * opened, on its capture thread, which must not call back into the
     * sender; rtcmv_sender_reopen brings one back. NULL: not told. */
    void (*on_camera_lost)(void *user, const char *why);
    void *camera_lost_user;
    /* 1: rtcmv_sender_attach opens no camera and makes no preview stream (a
     * sender whose video is off); rtcmv_sender_reopen does both later. */
    int no_camera;
} RtcmvSenderConfig;

RtcmvSender *rtcmv_sender_new(const RtcmvSenderConfig *);
void         rtcmv_sender_destroy(RtcmvSender *);   /* implicit detach   */

/* Resolve the "VP8" payload type off the track, chain the inbound
 * PLI/REMB handlers, wire the RTP send path, open the camera. A camera
 * that does not open leaves the sender attached (0), with nothing to
 * send until rtcmv_sender_reopen opens one. */
int rtcmv_sender_attach(RtcmvSender *, int rtc_track);
int rtcmv_sender_detach(RtcmvSender *);
/* Start sending. -1 when not attached, when the camera has stopped, or
 * when none is open: then the sender is still armed, and a camera
 * rtcmv_sender_reopen opens starts at once. */
int rtcmv_sender_start(RtcmvSender *);
int rtcmv_sender_reopen(RtcmvSender *, const char *device_id);
/* The camera let go (its device closes unless another sender shares it) and
 * the preview stream ended, the sender attached and started as it was:
 * rtcmv_sender_reopen brings a camera back, with a preview stream of a new
 * name. */
int rtcmv_sender_release_camera(RtcmvSender *);
int rtcmv_sender_set_enabled(RtcmvSender *, int on);  /* frames sent or not */
int rtcmv_sender_set_bitrate(RtcmvSender *, int bps);
int rtcmv_sender_request_keyframe(RtcmvSender *);
/* Name of the preview stream, or NULL before attach, without preview, and
 * while the camera is released. */
const char *rtcmv_sender_preview_stream(RtcmvSender *);
/* 1 when the camera open has stopped by itself (on_camera_lost), 0 when it
 * runs or none is open. */
int rtcmv_sender_camera_failed(RtcmvSender *);

/* The most a REMB from the peer sets the encoder to, in bps: past it the
 * encoder spends bits the picture does not need, and an absurd value is
 * not taken as it is. */
#define RTCMV_REMB_MAX_BPS 4000000

/* ------------------------------------------------------------------ */
/* Receiver: RTP -> VP8 -> I420 -> frame stream                       */
/* ------------------------------------------------------------------ */

typedef struct RtcmvReceiver RtcmvReceiver;

typedef struct {
    const char *stream_dir;      /* see rtcmv_stream_create */
} RtcmvReceiverConfig;

RtcmvReceiver *rtcmv_receiver_new(const RtcmvReceiverConfig *);
void           rtcmv_receiver_destroy(RtcmvReceiver *);

int rtcmv_receiver_attach(RtcmvReceiver *, int rtc_track);
int rtcmv_receiver_detach(RtcmvReceiver *);
int rtcmv_receiver_start(RtcmvReceiver *);
/* Name of the decoded-frame stream, or NULL before attach. */
const char *rtcmv_receiver_stream(RtcmvReceiver *);

#ifdef __cplusplus
}
#endif

#endif /* RTCMV_H */
