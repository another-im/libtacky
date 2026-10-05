/* fartc.h -- the C ABI of fartc (fucking awesome rtc): libtacky's media
 * backend API, lib/tackymedia/media.tcl's contract, as one C header that
 * either native backend implements -- fartc (libdatachannel + rtc-ma +
 * rtc-mv, this repository's libfartc) or libtacky's webrtc backend
 * (libwebrtc). Nothing in it is fartc's own but the names; what one backend
 * cannot do answers FARTC_E_UNSUPPORTED and its capability 0.
 *
 * Shape is RTCPeerConnection's: peer connections, tracks, local/remote
 * descriptions, candidates, state. The caller names the peer connections it
 * creates and the tracks it adds; the backend names the tracks the peer adds.
 * Every operation is asynchronous: it validates its arguments, starts the
 * work and returns. Its outcome arrives as events. No function blocks on the
 * network, and none calls back into the caller before it returns.
 *
 * -- Return values ------------------------------------------------------
 * Every function that can fail returns an int: FARTC_OK (0) or a negative
 * FARTC_E_*. A negative return is a refusal: nothing was done and no event
 * is queued for it -- a NULL or closed handle, a bad argument, an operation
 * this backend does not have, a call out of turn. Everything media.tcl's
 * backends report as an `error` event (an SDP libdatachannel rejects, a
 * candidate it refuses, a device that will not open, a track that will not
 * attach) is an `error` event here too, and the call returns FARTC_OK.
 * Nothing throws, longjmps or aborts.
 *
 * -- Events and threading -----------------------------------------------
 * Events of every pc of a backend go to the one callback given at
 * fartc_open, one fartc_event each, in the order the backend produced them.
 * By default they are delivered on the thread that calls fartc_poll, and
 * only there (every host of libtacky is single-threaded at this boundary):
 * libdatachannel's, rtc-ma's and rtc-mv's threads only queue. With
 * FARTC_FLAG_EVENT_THREAD fartc starts a thread of its own that delivers
 * them instead, one at a time, and fartc_poll is refused.
 *
 * Every function but fartc_close may be called from any thread, and from
 * inside the event callback (calls are serialised by a lock per backend
 * that is never held while the callback runs). fartc_close may not be
 * called from inside the callback.
 *
 * The strings and bytes an event points to are owned by fartc and valid
 * only during the callback: copy what you keep. After fartc_close_peer
 * returns, no event of that pc is delivered, including ones already queued.
 * After fartc_close returns, no event at all.
 *
 * Each event carries `pc` (the caller's id) and `type`; the fields per type
 * are media.tcl's dict keys:
 *
 *   localDescription  sdp, sdp_type "offer"|"answer"
 *     The local SDP, to send to the peer. For an offer after
 *     fartc_set_local_description, for the answer after a remote offer
 *     (autoAnswer: the answer comes by itself), and for a data pc's offer
 *     right after fartc_open_data_channel.
 *   iceCandidate      candidate ("candidate:..." attribute form), mid
 *     One local candidate (trickleIce), to send to the peer.
 *   gatheringState    state new|inprogress|complete
 *   connectionState   state new|connecting|connected|disconnected|failed|closed
 *     failed: the pc is unusable (ICE gave up).
 *   track             track, kind audio|video, mid
 *     The peer added a track: `track` is the backend's name for it, the
 *     handle fartc_attach_audio and fartc_attach_video_receiver take.
 *   videoChannel      track, direction incoming|preview, mid, channel
 *     Video arrives (incoming, after fartc_attach_video_receiver) or the
 *     local camera shows (preview, after fartc_attach_video_sender) on the
 *     channel described: {kind stream, name} for a backend writing an rtc-mv
 *     frame stream in the frame directory (a reader connects to `name`; the
 *     wire format is rtc-mv's, rtc-mv/include/rtcmv.h), {kind host, id} for
 *     one rendering in the embedding app.
 *   deviceFallback    kind capture|playback|camera, id, reason
 *     A device id the backend could not open: it opened its default (or,
 *     for a camera swap, kept the camera it had) instead.
 *   error             op, reason, fatal 0|1 (+ kind, sdp_type: see below)
 *     `op` is media.tcl's command name (setRemoteDescription, attachAudio,
 *     ...). fatal 1: the pc is unusable; fatal 0: advisory, the call goes
 *     on. `kind` (capture|playback) is set for the audio ops' errors and
 *     `sdp_type` for setRemoteDescription's (rejecting an offer and
 *     rejecting an answer mean different things); both NULL otherwise.
 *   dataChannel       state open|closed, label
 *     The data channel of a data pc opened (fartc_send_data may be called)
 *     or closed.
 *   dataMessage       bytes, size
 *     One message, as sent.
 *   dataLow
 *     The send buffer fell below FARTC_DATA_LOW (64 KiB); once right after
 *     open too. Pacing is the caller's: at most FARTC_DATA_WINDOW bytes
 *     handed to fartc_send_data and not yet followed by a dataLow, in
 *     chunks of FARTC_DATA_CHUNK.
 *
 * -- Devices --------------------------------------------------------------
 * Device ids are opaque strings from the fartc_enumerate_* functions, and a
 * stored preference outlives the backend that produced it. A backend asked
 * for an id it does not know opens its default instead and reports
 * deviceFallback; it never refuses a call over a stale preference. An audio
 * side no device can serve is an advisory `error op attachAudio kind
 * capture|playback fatal 0`; the pc stays usable and
 * fartc_set_audio_device for that kind opens it.
 *
 * -- Versioning -----------------------------------------------------------
 * FARTC_ABI_MAJOR changes when anything here changes incompatibly (a
 * function, a struct layout, an enum value, a meaning); the library's
 * soname follows it (libfartc.so.<major>). FARTC_ABI_MINOR grows when
 * something is added: a function, an enum value, a field at the end of a
 * struct the caller passes with its size. A caller built against x.y runs
 * on any x.z with z >= y. fartc_open refuses a config whose abi names
 * another major or a later minor.
 */

#ifndef FARTC_H
#define FARTC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(FARTC_BUILDING)
#define FARTC_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define FARTC_API __attribute__((visibility("default")))
#else
#define FARTC_API
#endif

/* ------------------------------------------------------------------ */
/* Versions, status codes, names                                        */
/* ------------------------------------------------------------------ */

#define FARTC_ABI_MAJOR 1
#define FARTC_ABI_MINOR 0
#define FARTC_ABI_VERSION ((uint32_t)((FARTC_ABI_MAJOR << 16) | FARTC_ABI_MINOR))

/* The ABI the library implements: (major << 16) | minor. */
FARTC_API uint32_t fartc_abi_version(void);

#define FARTC_OK              0
#define FARTC_E_INVALID     (-1)  /* a NULL handle or string, a bad enum or size */
#define FARTC_E_CLOSED      (-2)  /* the pc (or the backend) is closed            */
#define FARTC_E_UNSUPPORTED (-3)  /* this backend has no such operation           */
#define FARTC_E_NOMEM       (-4)
#define FARTC_E_EXISTS      (-5)  /* a live pc or track has that id               */
#define FARTC_E_STATE       (-6)  /* out of turn: no data channel, poll with the
                                     event thread, close from the callback, ...  */
#define FARTC_E_VERSION     (-7)  /* the config's abi is not one this library has */
#define FARTC_E_FAILURE     (-8)  /* the engine refused (a pc that will not be
                                     created, an enumeration that failed)         */

/* A static English text for a status code ("unknown status" for others). */
FARTC_API const char *fartc_strerror(int status);

/* The data channel's pacing constants (media.tcl's DATA_*). */
#define FARTC_DATA_CHUNK  16384
#define FARTC_DATA_WINDOW 262144
#define FARTC_DATA_LOW    65536

typedef enum {
    FARTC_LOG_NONE = 0, FARTC_LOG_FATAL, FARTC_LOG_ERROR, FARTC_LOG_WARNING,
    FARTC_LOG_INFO, FARTC_LOG_DEBUG, FARTC_LOG_VERBOSE
} fartc_log_level;

typedef enum { FARTC_AUDIO = 1, FARTC_VIDEO = 2 } fartc_media_kind;

typedef enum {
    FARTC_SENDRECV = 0, FARTC_SENDONLY, FARTC_RECVONLY, FARTC_INACTIVE
} fartc_direction;

typedef enum {
    FARTC_DEVICE_NONE = 0, FARTC_DEVICE_CAPTURE, FARTC_DEVICE_PLAYBACK, FARTC_DEVICE_CAMERA
} fartc_device_kind;

typedef enum {   /* libdatachannel's rtcState, value for value */
    FARTC_CONN_NEW = 0, FARTC_CONN_CONNECTING, FARTC_CONN_CONNECTED,
    FARTC_CONN_DISCONNECTED, FARTC_CONN_FAILED, FARTC_CONN_CLOSED
} fartc_connection_state;

typedef enum {
    FARTC_GATHERING_NEW = 0, FARTC_GATHERING_INPROGRESS, FARTC_GATHERING_COMPLETE
} fartc_gathering_state;

typedef enum {
    FARTC_SIGNALING_STABLE = 0, FARTC_SIGNALING_HAVE_LOCAL_OFFER,
    FARTC_SIGNALING_HAVE_REMOTE_OFFER, FARTC_SIGNALING_HAVE_LOCAL_PRANSWER,
    FARTC_SIGNALING_HAVE_REMOTE_PRANSWER
} fartc_signaling_state;

typedef enum { FARTC_VIDEO_INCOMING = 1, FARTC_VIDEO_PREVIEW } fartc_video_direction;
typedef enum { FARTC_CHANNEL_STREAM = 1, FARTC_CHANNEL_HOST } fartc_channel_kind;
typedef enum { FARTC_DATA_OPEN = 1, FARTC_DATA_CLOSED } fartc_data_state;

/* Who makes the offer on a pc. AUTO is media.tcl's: the backend infers offer
 * or answer from its signaling state. OFFERER and ANSWERER make that the
 * default type of fartc_set_local_description, and an ANSWERER may not open
 * the data channel (that is the initiator's). */
typedef enum { FARTC_ROLE_AUTO = 0, FARTC_ROLE_OFFERER, FARTC_ROLE_ANSWERER } fartc_role;

/* media.tcl's strings for the enums above, as its event dicts carry them
 * ("inprogress", "capture", "incoming", ...); NULL for a value out of range. */
FARTC_API const char *fartc_media_kind_name(fartc_media_kind);
FARTC_API const char *fartc_direction_name(fartc_direction);
FARTC_API const char *fartc_device_kind_name(fartc_device_kind);
FARTC_API const char *fartc_connection_state_name(fartc_connection_state);
FARTC_API const char *fartc_gathering_state_name(fartc_gathering_state);
FARTC_API const char *fartc_signaling_state_name(fartc_signaling_state);
FARTC_API const char *fartc_video_direction_name(fartc_video_direction);
FARTC_API const char *fartc_channel_kind_name(fartc_channel_kind);
FARTC_API const char *fartc_data_state_name(fartc_data_state);

/* ------------------------------------------------------------------ */
/* Capabilities (media.tcl's flags, one bit each)                       */
/* ------------------------------------------------------------------ */

typedef enum {
    FARTC_CAP_AUDIO_DEVICES  = 1u << 0,  /* enumerate and select capture / playback devices */
    FARTC_CAP_AUDIO_VOLUME   = 1u << 1,  /* per-kind gain */
    FARTC_CAP_CAMERAS        = 1u << 2,  /* enumerate cameras */
    FARTC_CAP_VIDEO_DEVICE   = 1u << 3,  /* select and hot-swap the camera */
    FARTC_CAP_VIDEO_CHANNEL  = 1u << 4,  /* video arrives as a channel descriptor */
    FARTC_CAP_AUTO_ANSWER    = 1u << 5,  /* a remote offer generates the answer by itself:
                                            the callee must not set its local description */
    FARTC_CAP_SDP_SANITIZE   = 1u << 6,  /* local SDP needs extmap / transport-cc stripped
                                            before it goes on the wire */
    FARTC_CAP_TRICKLE_ICE    = 1u << 7,  /* candidates arrive one at a time (iceCandidate) */
    FARTC_CAP_SHARED_CAPTURE = 1u << 8,  /* one mic and one camera feed several pcs at once */
    FARTC_CAP_DATA_CHANNEL   = 1u << 9,  /* data pcs (fartc_peer_config.data) */
    FARTC_CAP_AUDIO_CALLS    = 1u << 10, /* a sendrecv audio track to and from the peer */
    FARTC_CAP_VIDEO_CALLS    = 1u << 11, /* and a video one */
    FARTC_CAP_ICE_RESTART    = 1u << 12, /* a pc that is up takes a second remote offer with
                                            new ICE credentials and answers it */
    FARTC_CAP_PREVIEW        = 1u << 13  /* fartc_open_preview works (comes with
                                            SHARED_CAPTURE: one camera for all) */
} fartc_cap;
#define FARTC_CAP_COUNT 14

/* media.tcl's name of one flag ("audioDevices", ...), NULL if it is not one. */
FARTC_API const char *fartc_capability_name(fartc_cap flag);

/* ------------------------------------------------------------------ */
/* Handles and events                                                   */
/* ------------------------------------------------------------------ */

typedef struct fartc_backend fartc_backend;
typedef struct fartc_pc      fartc_pc;

typedef enum {
    FARTC_EV_LOCAL_DESCRIPTION = 1,
    FARTC_EV_ICE_CANDIDATE,
    FARTC_EV_GATHERING_STATE,
    FARTC_EV_CONNECTION_STATE,
    FARTC_EV_TRACK,
    FARTC_EV_VIDEO_CHANNEL,
    FARTC_EV_DEVICE_FALLBACK,
    FARTC_EV_ERROR,
    FARTC_EV_DATA_CHANNEL,
    FARTC_EV_DATA_MESSAGE,
    FARTC_EV_DATA_LOW
} fartc_event_type;

/* media.tcl's name of an event type ("localDescription", ...), or NULL. */
FARTC_API const char *fartc_event_type_name(fartc_event_type);

/* A video channel descriptor. kind STREAM: `name` is the frame stream's;
 * kind HOST: `id` is the embedding app's. The other is NULL. */
typedef struct {
    fartc_channel_kind kind;
    const char *name;
    const char *id;
} fartc_channel;

typedef struct fartc_event {
    fartc_event_type type;
    const char *pc;      /* the caller's id of the pc (or of the preview) */
    fartc_pc   *peer;    /* the pc; NULL for a preview's event            */
    void       *pc_user; /* fartc_peer_config.user of the pc              */
    union {
        struct { const char *sdp; const char *sdp_type; } local_description;
        struct { const char *candidate; const char *mid; } ice_candidate;
        struct { fartc_gathering_state state; } gathering_state;
        struct { fartc_connection_state state; } connection_state;
        struct { const char *track; fartc_media_kind kind; const char *mid; } track;
        struct {
            const char *track;
            fartc_video_direction direction;
            const char *mid;
            fartc_channel channel;
        } video_channel;
        struct { fartc_device_kind kind; const char *id; const char *reason; } device_fallback;
        struct {
            const char *op;
            const char *reason;
            int fatal;
            fartc_device_kind kind;  /* CAPTURE or PLAYBACK for the audio ops, else NONE */
            const char *sdp_type;    /* setRemoteDescription's type, else NULL */
        } error;
        struct { fartc_data_state state; const char *label; } data_channel;
        struct { const uint8_t *bytes; size_t size; } data_message;
    } u;
} fartc_event;

typedef void (*fartc_event_fn)(void *user, const fartc_event *ev);

/* One log line, no newline, prefixed with its engine ("rtc: ", "rtcma: ",
 * "rtcmv: ", "fartc: "). Called from any thread, at once (not queued); it
 * must not call fartc. */
typedef void (*fartc_log_fn)(void *user, fartc_log_level level, const char *line);

/* ------------------------------------------------------------------ */
/* The backend                                                          */
/* ------------------------------------------------------------------ */

/* Deliver events from fartc's own thread instead of fartc_poll's. */
#define FARTC_FLAG_EVENT_THREAD 0x1u
/* Strip a=extmap, a=extmap-allow-mixed and a=rtcp-fb:<pt> transport-cc from
 * every localDescription before it is delivered (what rtc-ma and rtc-mv
 * cannot honour), so the caller need not: FARTC_CAP_SDP_SANITIZE then
 * answers 0. Without it the SDP is libdatachannel's and the flag answers 1,
 * as media_fartc.tcl's does. */
#define FARTC_FLAG_SANITIZE_SDP 0x2u

typedef struct fartc_config {
    uint32_t       abi;        /* FARTC_ABI_VERSION, as the caller was built      */
    const char    *frame_dir;  /* where frame streams listen (media.tcl's
                                  -frame-dir); NULL or "": $TMPDIR or /tmp        */
    fartc_event_fn on_event;   /* required                                        */
    void          *user;       /* its first argument                              */
    fartc_log_fn   on_log;     /* NULL: no log                                    */
    void          *log_user;
    fartc_log_level log_level; /* the most verbose level passed to on_log         */
    uint32_t       flags;      /* FARTC_FLAG_*                                    */
} fartc_config;

/* Open a backend (media.tcl's `open`). The strings are copied. The log sink
 * is process-wide (libdatachannel, rtc-ma and rtc-mv log through one): the
 * last fartc_open with an on_log wins, and fartc_close of that backend
 * silences it. FARTC_E_VERSION for a config of another ABI, FARTC_E_INVALID
 * without on_event. */
FARTC_API int fartc_open(const fartc_config *config, fartc_backend **out);

/* Close every pc (as fartc_close_peer) and free the backend; no event after
 * it returns. NULL is a no-op. FARTC_E_STATE from inside the event callback
 * (nothing is closed then). */
FARTC_API int fartc_close(fartc_backend *b);

/* Deliver the events queued when it is called, on this thread, waiting up
 * to timeout_ms (0: not at all, < 0: for ever) for the first if there is
 * none. Events the callbacks cause wait for the next call. Returns the
 * number delivered (0 on timeout or fartc_wakeup), or FARTC_E_STATE with
 * FARTC_FLAG_EVENT_THREAD or while another thread polls. */
FARTC_API int fartc_poll(fartc_backend *b, int timeout_ms);

/* A descriptor readable while events wait for fartc_poll, for a host's own
 * loop (select, poll, Tcl_CreateFileHandler, a GSource). Owned by fartc; do
 * not read it. -1 with FARTC_FLAG_EVENT_THREAD or on a platform without. */
FARTC_API int fartc_poll_fd(fartc_backend *b);

/* Make a fartc_poll that waits return now. Any thread. */
FARTC_API int fartc_wakeup(fartc_backend *b);

/* The log level, process-wide as fartc_open's. */
FARTC_API int fartc_set_log_level(fartc_backend *b, fartc_log_level level);

/* The FARTC_CAP_* bits this backend declares (media.tcl's `capabilities`),
 * and one of them: 1 or 0, FARTC_E_INVALID for a value that is not one flag.
 * fartc: AUDIO_DEVICES AUDIO_VOLUME CAMERAS VIDEO_DEVICE VIDEO_CHANNEL
 * AUTO_ANSWER SDP_SANITIZE (unless FARTC_FLAG_SANITIZE_SDP) TRICKLE_ICE
 * DATA_CHANNEL AUDIO_CALLS VIDEO_CALLS; not SHARED_CAPTURE (a camera per
 * pc), ICE_RESTART (libdatachannel has none), PREVIEW (needs the shared
 * camera). */
FARTC_API int fartc_capabilities(fartc_backend *b, uint32_t *flags);
FARTC_API int fartc_capability(fartc_backend *b, fartc_cap flag);

/* The codecs the backend decodes, per kind (media.tcl's `codecs`), as
 * lower-case names in a static array: fartc {opus} and {vp8}. An offered
 * codec not in it would arrive as noise. */
FARTC_API int fartc_codecs(fartc_backend *b, fartc_media_kind kind,
                           const char *const **names, size_t *count);

/* The payload types the backend sends, per kind, in order of preference
 * (media.tcl's `payloadTypes`, what a Muji conference is announced with):
 * fartc {111 opus 48000 2} and {96 VP8 90000 0}. One allocation: fartc_free. */
typedef struct {
    fartc_media_kind kind;
    int         id;
    const char *name;
    int         clockrate;
    int         channels;   /* audio; 0 for video */
} fartc_payload_type;
FARTC_API int fartc_payload_types(fartc_backend *b, fartc_media_kind kind,
                                  fartc_payload_type **out, size_t *count);

/* The backend as a whole. `size` is sizeof(fartc_status) as the caller knows
 * it; fartc fills that much. Strings valid until fartc_close. */
typedef struct {
    uint32_t    abi;
    const char *name;          /* "fartc" */
    uint32_t    capabilities;
    size_t      peers;         /* pcs open */
    int         event_thread;  /* FARTC_FLAG_EVENT_THREAD */
    const char *frame_dir;     /* "" for the default */
} fartc_status;
FARTC_API int fartc_status_get(fartc_backend *b, fartc_status *out, size_t size);

/* Free what a fartc_enumerate_* or fartc_payload_types call returned. NULL
 * is a no-op. */
FARTC_API void fartc_free(void *p);

/* ------------------------------------------------------------------ */
/* Peer connections                                                     */
/* ------------------------------------------------------------------ */

typedef struct fartc_peer_config {
    const char *const *ice_servers;  /* URLs: stun:host:port, turn:user:pass@host:port
                                        (credentials percent-encoded), turns:... */
    size_t      ice_server_count;    /* at most 64 */
    int         data;          /* 1: a data pc (media.tcl's -data 1): one data channel,
                                  no media; needs FARTC_CAP_DATA_CHANNEL */
    fartc_role  role;
    int         disable_video; /* 1: no video of ours on this pc: the video track and
                                  attach calls answer FARTC_E_STATE, and an offer's video
                                  lines get no track of ours */
    const char *bind_address;  /* fartc: gather ICE on this local address only
                                  (libjuice's bind address); NULL: every address */
    void       *user;          /* handed back as fartc_event.pc_user */
} fartc_peer_config;

/* Create pc `id` (media.tcl's createPeer); NULL config: the defaults. The
 * strings are copied. FARTC_E_EXISTS while a live pc has the id,
 * FARTC_E_FAILURE when libdatachannel will not create it (an ICE server URL
 * it cannot parse). */
FARTC_API int fartc_create_peer(fartc_backend *b, const char *id,
                                const fartc_peer_config *config, fartc_pc **out);

/* The live pc named `id`, or NULL. */
FARTC_API fartc_pc *fartc_peer(fartc_backend *b, const char *id);
/* A pc's id; NULL for NULL. */
FARTC_API const char *fartc_peer_id(const fartc_pc *pc);

/* Close the pc and everything on it (closePeer): its audio, video, data
 * channel and tracks, in the order the engines need. The pointer stays
 * valid memory until fartc_close, and every other call on it answers
 * FARTC_E_CLOSED; closing it again is a no-op (FARTC_OK). Its id is free
 * for a new pc at once. Called on another thread than the one delivering
 * the backend's events, it waits for the event being delivered to return
 * (so none of the pc's follows): two event threads closing each other's
 * pcs from inside their callbacks would wait on each other. */
FARTC_API int fartc_close_peer(fartc_pc *pc);

/* Add a track of ours named `track` (addTrack). fartc writes the m-line:
 * Opus stereo 48 kHz as payload type 111 (audio), VP8 90 kHz as 96 with
 * nack, pli, ccm fir and goog-remb feedback (video), mid "audio" / "video",
 * and an SSRC it announces and sends with. FARTC_E_EXISTS for a track name
 * the pc has, FARTC_E_STATE for video on a disable_video pc; libdatachannel
 * refusing the line is `error op addTrack fatal 1`. */
FARTC_API int fartc_add_track(fartc_pc *pc, const char *track,
                              fartc_media_kind kind, fartc_direction direction);

/* Make the local description (setLocalDescription): it arrives as
 * localDescription. `type` NULL or "" lets the backend infer offer or answer
 * (or takes the pc's role), else "offer" or "answer". `sdp` is for a backend
 * that applies caller-made SDP; fartc generates its own and ignores it. A
 * data pc whose channel this side opened has its offer on the way already:
 * anything but "answer" is then a no-op. A failure is
 * `error op setLocalDescription fatal 1`. */
FARTC_API int fartc_set_local_description(fartc_pc *pc, const char *sdp, const char *type);

/* Apply the peer's description (setRemoteDescription); `type` is "offer",
 * "answer" or "pranswer". For an offer with more than one audio/video line,
 * each line fartc decodes first gets a track of ours (the peer's line cut to
 * the one codec, direction mirrored, an SSRC of ours: libdatachannel demuxes
 * by announced SSRC once a pc has two lines), reported as `track` events
 * after the description applied; an offer with one line is libdatachannel's
 * own, which reports the peer's track itself. The answer follows as
 * localDescription (autoAnswer). An SDP libdatachannel rejects is
 * `error op setRemoteDescription fatal 1 sdp_type <type>`. */
FARTC_API int fartc_set_remote_description(fartc_pc *pc, const char *sdp, const char *type);

/* One candidate of the peer's (addRemoteCandidate); `mid` NULL or "" for the
 * bundle's first line. One libdatachannel refuses is
 * `error op addRemoteCandidate fatal 0`: the others may still connect. */
FARTC_API int fartc_add_remote_candidate(fartc_pc *pc, const char *candidate, const char *mid);

/* ------------------------------------------------------------------ */
/* The data channel (JINGLE-FT.md §2)                                   */
/* ------------------------------------------------------------------ */

/* Open the data channel, label NULL for "file" (openDataChannel; the
 * initiator's, before its offer: libdatachannel negotiates by itself and the
 * offer arrives as localDescription). A second call is a no-op while the
 * channel is not closed; a closed one is replaced (the next transfer's). The
 * responder's channel arrives as dataChannel open; a second channel from the
 * peer while ours is not closed is closed, one after ours closed replaces
 * it. FARTC_E_STATE for an ANSWERER pc. A failure is
 * `error op openDataChannel fatal 1`; a channel error later
 * `error op dataChannel fatal 1`. */
FARTC_API int fartc_open_data_channel(fartc_pc *pc, const char *label);

/* One message, in order (sendData). FARTC_E_STATE without a data channel;
 * libdatachannel refusing it (the channel not open) is
 * `error op sendData fatal 0`. A send that leaves the buffer at or below
 * FARTC_DATA_LOW is followed by one dataLow, coalesced over the sends of one
 * fartc_poll round; one that fills it waits for the drain. */
FARTC_API int fartc_send_data(fartc_pc *pc, const void *bytes, size_t size);

/* Bytes handed to fartc_send_data and not yet sent. FARTC_E_STATE without a
 * data channel. */
FARTC_API int fartc_buffered_amount(fartc_pc *pc, size_t *out);

/* Close the data channel (closeData): dataChannel closed follows. A no-op
 * without one; fartc_close_peer closes it too. */
FARTC_API int fartc_close_data(fartc_pc *pc);

/* ------------------------------------------------------------------ */
/* Audio                                                                */
/* ------------------------------------------------------------------ */

typedef struct {
    const char *input;          /* capture device id; NULL or "": the default  */
    const char *output;         /* playback device id; NULL or "": the default */
    float       input_volume;   /* linear gain 0..1                            */
    float       output_volume;
} fartc_audio_options;
#define FARTC_AUDIO_OPTIONS_INIT { NULL, NULL, 1.0f, 1.0f }

/* Play the track's audio and send the microphone on it (attachAudio); NULL
 * options: FARTC_AUDIO_OPTIONS_INIT. One audio per pc: a second call is a
 * no-op. Unknown ids are deviceFallback (the default opens), a side no
 * device serves is `error op attachAudio kind <k> fatal 0`, a track that
 * will not attach (no such track, no Opus on it) `error op attachAudio
 * fatal 1`. */
FARTC_API int fartc_attach_audio(fartc_pc *pc, const char *track,
                                 const fartc_audio_options *options);

/* Move one side to device `id` ("" or NULL: the default) (setAudioDevice):
 * a side left closed at attach is opened (falling back as attach does), one
 * open is reopened and keeps its old device when the new one fails
 * (`error op setAudioDevice kind <k> fatal 0`). A no-op before
 * fartc_attach_audio. kind: CAPTURE or PLAYBACK. */
FARTC_API int fartc_set_audio_device(fartc_pc *pc, fartc_device_kind kind, const char *id);

/* One side's linear gain, 0..1, click-free (setAudioVolume); kept for a side
 * not open yet. A value the engine refuses (out of range, NaN) is
 * `error op setAudioVolume kind <k> fatal 0`. A no-op before attach. */
FARTC_API int fartc_set_audio_volume(fartc_pc *pc, fartc_device_kind kind, float volume);

/* ------------------------------------------------------------------ */
/* Video                                                                */
/* ------------------------------------------------------------------ */

/* Camera -> VP8 -> RTP on the track (attachVideoSender), with a preview
 * stream of the camera: videoChannel direction preview. device_id NULL or
 * "": the default camera; an unknown one is deviceFallback kind camera; no
 * camera at all is `error op attachVideoSender fatal 0` and the sender waits
 * for fartc_set_video_device. One sender per pc: a second call is a no-op.
 * No such track, or one without VP8, is `error op attachVideoSender
 * fatal 0`. FARTC_E_STATE on a disable_video pc. */
FARTC_API int fartc_attach_video_sender(fartc_pc *pc, const char *track, const char *device_id);

/* RTP -> VP8 -> I420 into a frame stream (attachVideoReceiver):
 * videoChannel direction incoming. One per pc; errors as the sender's. */
FARTC_API int fartc_attach_video_receiver(fartc_pc *pc, const char *track);

/* Camera mute (setVideoEnabled): 0 stops sending frames, 1 resumes on a
 * keyframe. A no-op without a sender. */
FARTC_API int fartc_set_video_enabled(fartc_pc *pc, int on);

/* Swap the sender's camera (setVideoDevice). One that will not open is
 * deviceFallback kind camera: the default opens instead, or failing that the
 * camera it had; none at all is `error op setVideoDevice fatal 0`. A no-op
 * without a sender. */
FARTC_API int fartc_set_video_device(fartc_pc *pc, const char *id);

/* The self-view with no pc (openPreview / closePreview), for a backend
 * declaring FARTC_CAP_PREVIEW: `name` shares the pc namespace and its events
 * (videoChannel direction preview, deviceFallback kind camera,
 * `error op openPreview fatal 1`) carry it as `pc`, with peer NULL and
 * pc_user `user`. fartc: FARTC_E_UNSUPPORTED (a camera per pc, no shared
 * one to show). */
FARTC_API int fartc_open_preview(fartc_backend *b, const char *name,
                                 const char *device_id, void *user);
FARTC_API int fartc_close_preview(fartc_backend *b, const char *name);

/* ------------------------------------------------------------------ */
/* Devices (process-global, not tied to a pc)                           */
/* ------------------------------------------------------------------ */

typedef struct {
    fartc_device_kind kind;   /* CAPTURE, PLAYBACK or CAMERA       */
    const char *id;           /* opaque; pass back as a device id  */
    const char *name;         /* for people                        */
    int         is_default;   /* audio: the system's default       */
    int         facing;       /* cameras: 0 unknown, 1 front, 2 back */
} fartc_device;

/* The capture devices then the playback devices the audio engine sees
 * (enumerateAudioDevices), and the cameras (enumerateCameras). One
 * allocation each: fartc_free. No device is success with *count 0.
 * FARTC_E_FAILURE when the engine cannot enumerate. */
FARTC_API int fartc_enumerate_audio_devices(fartc_backend *b, fartc_device **out, size_t *count);
FARTC_API int fartc_enumerate_cameras(fartc_backend *b, fartc_device **out, size_t *count);

/* ------------------------------------------------------------------ */
/* Stats                                                                */
/* ------------------------------------------------------------------ */

/* One pc now. `size` as for fartc_status_get. A counter a backend does not
 * keep is -1: fartc counts no RTP (rtc-ma and rtc-mv send and receive it
 * below libdatachannel's media handlers). */
typedef struct {
    fartc_connection_state connection_state;
    fartc_gathering_state  gathering_state;
    fartc_signaling_state  signaling_state;
    char    local_candidate[256];   /* the selected pair, "" until connected */
    char    remote_candidate[256];
    char    local_address[64];      /* host:port of the pair, "" until connected */
    char    remote_address[64];
    size_t  tracks;                 /* ours and the peer's */
    int     audio_capture;          /* 1 while that side is open */
    int     audio_playback;
    int     video_sender;
    int     video_receiver;
    int     data_open;              /* the data channel is open */
    size_t  buffered_amount;
    int64_t data_messages_sent, data_bytes_sent;
    int64_t data_messages_received, data_bytes_received;
    int64_t rtp_packets_sent, rtp_bytes_sent;
    int64_t rtp_packets_received, rtp_bytes_received;
} fartc_stats;
FARTC_API int fartc_pc_stats(fartc_pc *pc, fartc_stats *out, size_t size);

#ifdef __cplusplus
}
#endif

#endif /* FARTC_H */
