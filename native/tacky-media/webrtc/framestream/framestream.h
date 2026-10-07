/* framestream.h - the webrtc backend's video frame stream writer.
 *
 * A frame libwebrtc decodes (and the local camera's preview) is published
 * into a frame stream that a frontend connects to and renders. The wire
 * format below is the one every client's reader takes; another-rtc's rtc-mv
 * writes the same format with its own code, and the two are kept to it by
 * the format, not by sharing a source: a change to the format bumps
 * TFS_FRAME_VERSION here and is made there too.
 */

#ifndef TFS_H
#define TFS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------------ */
/* Logging                                                            */
/* ------------------------------------------------------------------ */

typedef enum {
    TFS_LOG_NONE = 0,
    TFS_LOG_FATAL,
    TFS_LOG_ERROR,
    TFS_LOG_WARNING,
    TFS_LOG_INFO,
    TFS_LOG_DEBUG,
    TFS_LOG_VERBOSE
} tfsLogLevel;

typedef void (*tfsLogCallbackFunc)(tfsLogLevel level, const char *message);

/* Last-writer-wins; callable from any thread. NULL cb -> stderr. */
void tfsInitLogger(tfsLogLevel level, tfsLogCallbackFunc cb);

/* ------------------------------------------------------------------ */
/* Pixel format tag carried in each frame header (FourCC, LE)         */
/* ------------------------------------------------------------------ */

#define TFS_FMT_I420  0x30323449u  /* 'I','4','2','0' */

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
 *     0  u32  magic        TFS_FRAME_MAGIC
 *     4  u16  version      1
 *     6  u16  header_len   40; a reader skips any bytes past the 40 it knows
 *     8  u32  format       TFS_FMT_I420
 *    12  u32  flags        bit0 = keyframe
 *    16  u32  width
 *    20  u32  height
 *    24  u32  payload_len  Y (w*h), U, V ((w+1)/2 * (h+1)/2 each), packed
 *    28  u32  reserved     0
 *    32  i64  pts_ns
 *
 * The writer never blocks the publishing thread: a reader that falls
 * behind skips to the newest frame. */

#define TFS_FRAME_MAGIC        0x31465654u   /* 'T','V','F','1' */
#define TFS_FRAME_VERSION      1
#define TFS_FRAME_HEADER_BYTES 40
#define TFS_FRAME_MAX_PAYLOAD  (64u * 1024 * 1024)

typedef struct TfsStream TfsStream;

/* Start serving a new stream. POSIX: a socket at dir/tv-<hex>.sock, mode
 * 0600 (dir NULL/"" = $TMPDIR or /tmp); Windows: \\.\pipe\tv-<hex>,
 * current user only, dir ignored. NULL on failure. */
TfsStream *tfs_stream_create(const char *dir);
/* The name a reader connects to; valid until destroy. */
const char  *tfs_stream_name(const TfsStream *);
/* Queue one I420 frame, replacing any not yet sent. Planes may be
 * strided; they are packed on the wire. Returns 0, or -1 on bad
 * arguments or allocation failure. Never blocks on the reader. */
int          tfs_stream_publish(TfsStream *,
                                  const uint8_t *y, int sy,
                                  const uint8_t *u, int su,
                                  const uint8_t *v, int sv,
                                  int w, int h, int64_t pts_ns, int keyframe);
/* Disconnect the reader, stop serving, remove the socket file. */
void         tfs_stream_destroy(TfsStream *);
/* Remove socket files in dir left by a stream whose process died (they
 * refuse connections). Returns how many were removed; 0 on Windows. */
int          tfs_stream_sweep(const char *dir);

/* Reader side. Connect to a stream by name: returns a blocking fd on
 * POSIX, a HANDLE on Windows, or -1. The caller owns it. */
intptr_t     tfs_stream_connect(const char *name);

#ifdef __cplusplus
}
#endif

#endif /* TFS_H */
