/* another_rtc.h -- the C ABI of another-rtc: a WebRTC media backend for a
 * calling application, as one C11 header. libanother_rtc (this repository:
 * libdatachannel for ICE, DTLS-SRTP and SCTP, rtc-ma for audio devices, Opus
 * and the jitter buffer, rtc-mv for the camera, VP8 and frame streams)
 * implements it; so does libanother_rtc_webrtc (webrtc/, over libwebrtc), so
 * a host links either and calls the same functions. What one backend cannot
 * do answers ANOTHER_RTC_E_UNSUPPORTED and its capability bit is 0. The
 * header is the C form of the backend contract a host's media layer speaks
 * to its WebRTC engine, which is where its event and operation names come
 * from; nothing in it assumes a particular host or language.
 *
 * Shape is RTCPeerConnection's: peer connections, tracks, local/remote
 * descriptions, candidates, state. The caller names the peer connections it
 * creates and the tracks it adds; the backend names the tracks the peer adds.
 * Every operation is asynchronous: it validates its arguments, starts the
 * work and returns. Its outcome arrives as events. No function blocks on the
 * network, and none calls back into the caller before it returns.
 *
 * -- Return values ------------------------------------------------------
 * Every function that can fail returns an int: ANOTHER_RTC_OK (0) or a negative
 * ANOTHER_RTC_E_*. A negative return is a refusal: nothing was done and no event
 * is queued for it -- a NULL or closed handle, a bad argument, an operation
 * this backend does not have, a call out of turn. What goes wrong after a
 * call was accepted (an SDP libdatachannel rejects, a candidate it refuses, a
 * device that will not open, a track that will not attach) is an `error`
 * event, and the call returned ANOTHER_RTC_OK.
 * Nothing throws, longjmps or aborts.
 *
 * -- Events and threading -----------------------------------------------
 * Events of every pc of a backend go to the one callback given at
 * another_rtc_open, one another_rtc_event each, in the order the backend produced them.
 * By default they are delivered on the thread that calls another_rtc_poll, and
 * only there (a host with one event loop polls from it):
 * libdatachannel's, rtc-ma's and rtc-mv's threads only queue. With
 * ANOTHER_RTC_FLAG_EVENT_THREAD another-rtc starts a thread of its own that delivers
 * them instead, one at a time, and another_rtc_poll is refused.
 *
 * Every function but another_rtc_close may be called from any thread, and from
 * inside the event callback (calls are serialised by a lock per backend
 * that is never held while the callback runs). another_rtc_close may not be
 * called from inside the callback.
 *
 * The strings and bytes an event points to are owned by another-rtc and valid
 * only during the callback: copy what you keep. After another_rtc_close_peer
 * returns, no event of that pc is delivered, including ones already queued.
 * After another_rtc_close returns, no event at all.
 *
 * Each event carries `pc` (the caller's id) and `type`; the fields per
 * type (the names are also what another_rtc_event_type_name returns):
 *
 *   localDescription  sdp, sdp_type "offer"|"answer"
 *     The local SDP, to send to the peer. For an offer after
 *     another_rtc_set_local_description, for the answer after a remote offer
 *     (autoAnswer: the answer comes by itself), and for a data pc's offer
 *     right after another_rtc_open_data_channel.
 *   iceCandidate      candidate ("candidate:..." attribute form), mid
 *     One local candidate (trickleIce), to send to the peer.
 *   gatheringState    state new|inprogress|complete
 *   connectionState   state new|connecting|connected|disconnected|failed|closed
 *     failed: the pc is unusable (ICE gave up).
 *   track             track, kind audio|video, mid
 *     The peer added a track: `track` is the backend's name for it, the
 *     handle another_rtc_attach_audio and another_rtc_attach_video_receiver take.
 *   videoChannel      track, direction incoming|preview, mid, channel
 *     Video arrives (incoming, after another_rtc_attach_video_receiver) or the
 *     local camera shows (preview, after another_rtc_attach_video_sender) on the
 *     channel described: {kind stream, name} for a backend writing an rtc-mv
 *     frame stream in the frame directory (a reader connects to `name`; the
 *     wire format is rtc-mv's, rtc-mv/include/rtcmv.h), {kind host, id} for
 *     one rendering in the embedding app.
 *   deviceFallback    kind capture|playback|camera, id, reason
 *     A device id the backend could not open: it opened its default (or,
 *     for a camera swap, kept the camera it had) instead.
 *   error             op, reason, fatal 0|1 (+ kind, sdp_type: see below)
 *     `op` names the operation in camel case (setRemoteDescription,
 *     attachAudio, ...: the function's name without its another_rtc_ prefix).
 *     fatal 1: the pc is unusable; fatal 0: advisory, the call goes on. `kind` (capture|playback) is set for the audio ops' errors and
 *     `sdp_type` for setRemoteDescription's (rejecting an offer and
 *     rejecting an answer mean different things); both NULL otherwise.
 *   dataChannel       state open|closed, label
 *     The data channel of a data pc opened (another_rtc_send_data may be called)
 *     or closed.
 *   dataMessage       bytes, size
 *     One message, as sent. How a backend holds what the host has not
 *     polled yet is ANOTHER_RTC_CAP_DATA_BACKPRESSURE:
 *     1 (libanother_rtc): messages wait in the engine until they are
 *       delivered (at most 64 per channel per another_rtc_poll round); a
 *       host that does not poll fills the engine's queue, and SCTP's flow
 *       control then holds the peer back (its buffered amount grows).
 *       Nothing is lost however slowly the host polls.
 *     0 (libanother_rtc_webrtc: libwebrtc pushes every message as it
 *       arrives): the backend queues them, up to 16 MiB not yet delivered;
 *       past that the channel is closed with `error op dataChannel fatal 1`,
 *       so such a host must poll at the pace of the wire.
 *     Either way what the peer sent before it closed the channel is
 *     delivered before dataChannel closed.
 *   dataLow
 *     The send buffer fell below ANOTHER_RTC_DATA_LOW (64 KiB); once right after
 *     open too. Pacing is the caller's: at most ANOTHER_RTC_DATA_WINDOW bytes
 *     handed to another_rtc_send_data and not yet followed by a dataLow, in
 *     chunks of ANOTHER_RTC_DATA_CHUNK.
 *   deviceLost        kind capture|playback, id, reason          (ABI 1.1)
 *     The device an audio side had open stopped by itself mid-call: the
 *     headset `id` names was unplugged ("" for the system default), the
 *     audio server killed or suspended the stream, it stopped delivering
 *     audio. The side stays attached but sends or plays nothing, and the
 *     stats say it is not running; another_rtc_set_audio_device for that
 *     kind (the same id once it is back, another, or "" for the default)
 *     brings it back. A caller whose config.abi names 1.0 gets, instead,
 *     `error op attachAudio kind <k> fatal 0` with the same reason.
 *
 * -- Devices --------------------------------------------------------------
 * Device ids are opaque strings from the another_rtc_enumerate_* functions, and a
 * stored preference outlives the backend that produced it. A backend asked
 * for an id it does not know opens its default instead and reports
 * deviceFallback; it never refuses a call over a stale preference. An audio
 * side no device can serve is an advisory `error op attachAudio kind
 * capture|playback fatal 0`; the pc stays usable and
 * another_rtc_set_audio_device for that kind opens it.
 *
 * -- Versioning -----------------------------------------------------------
 * ANOTHER_RTC_ABI_MAJOR changes when anything here changes incompatibly (a
 * function, a struct layout, an enum value, a meaning); the library's
 * soname follows it (libanother_rtc.so.<major>). ANOTHER_RTC_ABI_MINOR grows when
 * something is added: a function, an enum value, a field at the end of a
 * struct the caller passes with its size. A caller built against x.y runs
 * on any x.z with z >= y. another_rtc_open refuses a config whose abi names
 * another major or a later minor. An event type added in a minor is
 * delivered only to a backend whose config.abi names that minor or a later
 * one; an older caller is told the same thing in the events it knows.
 *
 *   1.0  the first
 *   1.1  deviceLost (ANOTHER_RTC_EV_DEVICE_LOST, another_rtc_event.u.device_lost);
 *        another_rtc_stats.audio_capture and audio_playback say whether the
 *        side runs, not only whether it is open
 *   1.2  ANOTHER_RTC_CAP_DATA_BACKPRESSURE (see dataMessage)
 */

#ifndef ANOTHER_RTC_H
#define ANOTHER_RTC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(ANOTHER_RTC_BUILDING)
#define ANOTHER_RTC_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define ANOTHER_RTC_API __attribute__((visibility("default")))
#else
#define ANOTHER_RTC_API
#endif

/* ------------------------------------------------------------------ */
/* Versions, status codes, names                                        */
/* ------------------------------------------------------------------ */

#define ANOTHER_RTC_ABI_MAJOR 1
#define ANOTHER_RTC_ABI_MINOR 2
#define ANOTHER_RTC_ABI_VERSION ((uint32_t)((ANOTHER_RTC_ABI_MAJOR << 16) | ANOTHER_RTC_ABI_MINOR))

/* The ABI the library implements: (major << 16) | minor. */
ANOTHER_RTC_API uint32_t another_rtc_abi_version(void);

#define ANOTHER_RTC_OK              0
#define ANOTHER_RTC_E_INVALID     (-1)  /* a NULL handle or string, a bad enum or size */
#define ANOTHER_RTC_E_CLOSED      (-2)  /* the pc (or the backend) is closed            */
#define ANOTHER_RTC_E_UNSUPPORTED (-3)  /* this backend has no such operation           */
#define ANOTHER_RTC_E_NOMEM       (-4)
#define ANOTHER_RTC_E_EXISTS      (-5)  /* a live pc or track has that id               */
#define ANOTHER_RTC_E_STATE       (-6)  /* out of turn: no data channel, poll with the
                                     event thread, close from the callback, ...  */
#define ANOTHER_RTC_E_VERSION     (-7)  /* the config's abi is not one this library has */
#define ANOTHER_RTC_E_FAILURE     (-8)  /* the engine refused (a pc that will not be
                                     created, an enumeration that failed)         */

/* A static English text for a status code ("unknown status" for others). */
ANOTHER_RTC_API const char *another_rtc_strerror(int status);

/* The data channel's pacing constants (see dataLow above). */
#define ANOTHER_RTC_DATA_CHUNK  16384
#define ANOTHER_RTC_DATA_WINDOW 262144
#define ANOTHER_RTC_DATA_LOW    65536

typedef enum {
    ANOTHER_RTC_LOG_NONE = 0, ANOTHER_RTC_LOG_FATAL, ANOTHER_RTC_LOG_ERROR, ANOTHER_RTC_LOG_WARNING,
    ANOTHER_RTC_LOG_INFO, ANOTHER_RTC_LOG_DEBUG, ANOTHER_RTC_LOG_VERBOSE
} another_rtc_log_level;

typedef enum { ANOTHER_RTC_AUDIO = 1, ANOTHER_RTC_VIDEO = 2 } another_rtc_media_kind;

typedef enum {
    ANOTHER_RTC_SENDRECV = 0, ANOTHER_RTC_SENDONLY, ANOTHER_RTC_RECVONLY, ANOTHER_RTC_INACTIVE
} another_rtc_direction;

typedef enum {
    ANOTHER_RTC_DEVICE_NONE = 0, ANOTHER_RTC_DEVICE_CAPTURE, ANOTHER_RTC_DEVICE_PLAYBACK, ANOTHER_RTC_DEVICE_CAMERA
} another_rtc_device_kind;

typedef enum {   /* libdatachannel's rtcState, value for value */
    ANOTHER_RTC_CONN_NEW = 0, ANOTHER_RTC_CONN_CONNECTING, ANOTHER_RTC_CONN_CONNECTED,
    ANOTHER_RTC_CONN_DISCONNECTED, ANOTHER_RTC_CONN_FAILED, ANOTHER_RTC_CONN_CLOSED
} another_rtc_connection_state;

typedef enum {
    ANOTHER_RTC_GATHERING_NEW = 0, ANOTHER_RTC_GATHERING_INPROGRESS, ANOTHER_RTC_GATHERING_COMPLETE
} another_rtc_gathering_state;

typedef enum {
    ANOTHER_RTC_SIGNALING_STABLE = 0, ANOTHER_RTC_SIGNALING_HAVE_LOCAL_OFFER,
    ANOTHER_RTC_SIGNALING_HAVE_REMOTE_OFFER, ANOTHER_RTC_SIGNALING_HAVE_LOCAL_PRANSWER,
    ANOTHER_RTC_SIGNALING_HAVE_REMOTE_PRANSWER
} another_rtc_signaling_state;

typedef enum { ANOTHER_RTC_VIDEO_INCOMING = 1, ANOTHER_RTC_VIDEO_PREVIEW } another_rtc_video_direction;
typedef enum { ANOTHER_RTC_CHANNEL_STREAM = 1, ANOTHER_RTC_CHANNEL_HOST } another_rtc_channel_kind;
typedef enum { ANOTHER_RTC_DATA_OPEN = 1, ANOTHER_RTC_DATA_CLOSED } another_rtc_data_state;

/* Who makes the offer on a pc. AUTO: the backend infers offer or answer
 * from its signaling state. OFFERER and ANSWERER make that the
 * default type of another_rtc_set_local_description, and an ANSWERER may not open
 * the data channel (that is the initiator's). */
typedef enum { ANOTHER_RTC_ROLE_AUTO = 0, ANOTHER_RTC_ROLE_OFFERER, ANOTHER_RTC_ROLE_ANSWERER } another_rtc_role;

/* The enums above as strings, for a host that passes them on as text
 * ("inprogress", "capture", "incoming", ...); NULL for a value out of range. */
ANOTHER_RTC_API const char *another_rtc_media_kind_name(another_rtc_media_kind);
ANOTHER_RTC_API const char *another_rtc_direction_name(another_rtc_direction);
ANOTHER_RTC_API const char *another_rtc_device_kind_name(another_rtc_device_kind);
ANOTHER_RTC_API const char *another_rtc_connection_state_name(another_rtc_connection_state);
ANOTHER_RTC_API const char *another_rtc_gathering_state_name(another_rtc_gathering_state);
ANOTHER_RTC_API const char *another_rtc_signaling_state_name(another_rtc_signaling_state);
ANOTHER_RTC_API const char *another_rtc_video_direction_name(another_rtc_video_direction);
ANOTHER_RTC_API const char *another_rtc_channel_kind_name(another_rtc_channel_kind);
ANOTHER_RTC_API const char *another_rtc_data_state_name(another_rtc_data_state);

/* ------------------------------------------------------------------ */
/* Capabilities (one bit each)                                          */
/* ------------------------------------------------------------------ */

typedef enum {
    ANOTHER_RTC_CAP_AUDIO_DEVICES  = 1u << 0,  /* enumerate and select capture / playback devices */
    ANOTHER_RTC_CAP_AUDIO_VOLUME   = 1u << 1,  /* per-kind gain */
    ANOTHER_RTC_CAP_CAMERAS        = 1u << 2,  /* enumerate cameras */
    ANOTHER_RTC_CAP_VIDEO_DEVICE   = 1u << 3,  /* select and hot-swap the camera */
    ANOTHER_RTC_CAP_VIDEO_CHANNEL  = 1u << 4,  /* video arrives as a channel descriptor */
    ANOTHER_RTC_CAP_AUTO_ANSWER    = 1u << 5,  /* a remote offer generates the answer by itself:
                                            the callee must not set its local description */
    ANOTHER_RTC_CAP_SDP_SANITIZE   = 1u << 6,  /* local SDP needs extmap / transport-cc stripped
                                            before it goes on the wire */
    ANOTHER_RTC_CAP_TRICKLE_ICE    = 1u << 7,  /* candidates arrive one at a time (iceCandidate) */
    ANOTHER_RTC_CAP_SHARED_CAPTURE = 1u << 8,  /* one mic and one camera feed several pcs at once */
    ANOTHER_RTC_CAP_DATA_CHANNEL   = 1u << 9,  /* data pcs (another_rtc_peer_config.data) */
    ANOTHER_RTC_CAP_AUDIO_CALLS    = 1u << 10, /* a sendrecv audio track to and from the peer */
    ANOTHER_RTC_CAP_VIDEO_CALLS    = 1u << 11, /* and a video one */
    ANOTHER_RTC_CAP_ICE_RESTART    = 1u << 12, /* a pc that is up takes a second remote offer with
                                            new ICE credentials and answers it */
    ANOTHER_RTC_CAP_PREVIEW        = 1u << 13, /* another_rtc_open_preview works (comes with
                                            SHARED_CAPTURE: one camera for all) */
    ANOTHER_RTC_CAP_DATA_BACKPRESSURE = 1u << 14 /* ABI 1.2: incoming data-channel messages
                                            wait in the engine and the peer is held back
                                            by flow control; nothing is lost however
                                            slowly the host polls (see dataMessage) */
} another_rtc_cap;
#define ANOTHER_RTC_CAP_COUNT 15

/* The name of one flag ("audioDevices", ...), NULL if it is not one. */
ANOTHER_RTC_API const char *another_rtc_capability_name(another_rtc_cap flag);

/* ------------------------------------------------------------------ */
/* Handles and events                                                   */
/* ------------------------------------------------------------------ */

typedef struct another_rtc_backend another_rtc_backend;
typedef struct another_rtc_pc      another_rtc_pc;

typedef enum {
    ANOTHER_RTC_EV_LOCAL_DESCRIPTION = 1,
    ANOTHER_RTC_EV_ICE_CANDIDATE,
    ANOTHER_RTC_EV_GATHERING_STATE,
    ANOTHER_RTC_EV_CONNECTION_STATE,
    ANOTHER_RTC_EV_TRACK,
    ANOTHER_RTC_EV_VIDEO_CHANNEL,
    ANOTHER_RTC_EV_DEVICE_FALLBACK,
    ANOTHER_RTC_EV_ERROR,
    ANOTHER_RTC_EV_DATA_CHANNEL,
    ANOTHER_RTC_EV_DATA_MESSAGE,
    ANOTHER_RTC_EV_DATA_LOW,
    ANOTHER_RTC_EV_DEVICE_LOST       /* ABI 1.1 */
} another_rtc_event_type;

/* The name of an event type ("localDescription", ...), or NULL. */
ANOTHER_RTC_API const char *another_rtc_event_type_name(another_rtc_event_type);

/* A video channel descriptor. kind STREAM: `name` is the frame stream's;
 * kind HOST: `id` is the embedding app's. The other is NULL. */
typedef struct {
    another_rtc_channel_kind kind;
    const char *name;
    const char *id;
} another_rtc_channel;

typedef struct another_rtc_event {
    another_rtc_event_type type;
    const char *pc;      /* the caller's id of the pc (or of the preview) */
    another_rtc_pc   *peer;    /* the pc; NULL for a preview's event            */
    void       *pc_user; /* another_rtc_peer_config.user of the pc              */
    union {
        struct { const char *sdp; const char *sdp_type; } local_description;
        struct { const char *candidate; const char *mid; } ice_candidate;
        struct { another_rtc_gathering_state state; } gathering_state;
        struct { another_rtc_connection_state state; } connection_state;
        struct { const char *track; another_rtc_media_kind kind; const char *mid; } track;
        struct {
            const char *track;
            another_rtc_video_direction direction;
            const char *mid;
            another_rtc_channel channel;
        } video_channel;
        struct { another_rtc_device_kind kind; const char *id; const char *reason; } device_fallback;
        struct {
            const char *op;
            const char *reason;
            int fatal;
            another_rtc_device_kind kind;  /* CAPTURE or PLAYBACK for the audio ops, else NONE */
            const char *sdp_type;    /* setRemoteDescription's type, else NULL */
        } error;
        struct { another_rtc_data_state state; const char *label; } data_channel;
        struct { const uint8_t *bytes; size_t size; } data_message;
        /* ABI 1.1; no larger than video_channel, so the union is the size it was */
        struct { another_rtc_device_kind kind; const char *id; const char *reason; } device_lost;
    } u;
} another_rtc_event;

typedef void (*another_rtc_event_fn)(void *user, const another_rtc_event *ev);

/* One log line, no newline, prefixed with its engine ("rtc: ", "rtcma: ",
 * "rtcmv: ", "another-rtc: "). Called from any thread, at once (not queued); it
 * must not call another-rtc. */
typedef void (*another_rtc_log_fn)(void *user, another_rtc_log_level level, const char *line);

/* ------------------------------------------------------------------ */
/* The backend                                                          */
/* ------------------------------------------------------------------ */

/* Deliver events from another-rtc's own thread instead of another_rtc_poll's. */
#define ANOTHER_RTC_FLAG_EVENT_THREAD 0x1u
/* Strip a=extmap, a=extmap-allow-mixed and a=rtcp-fb:<pt> transport-cc from
 * every localDescription before it is delivered (what rtc-ma and rtc-mv
 * cannot honour), so the caller need not: ANOTHER_RTC_CAP_SDP_SANITIZE then
 * answers 0. Without it the SDP is libdatachannel's and the flag answers 1. */
#define ANOTHER_RTC_FLAG_SANITIZE_SDP 0x2u

typedef struct another_rtc_config {
    uint32_t       abi;        /* ANOTHER_RTC_ABI_VERSION, as the caller was built      */
    const char    *frame_dir;  /* where frame streams listen; NULL or "":
                                  $TMPDIR or /tmp                                */
    another_rtc_event_fn on_event;   /* required                                        */
    void          *user;       /* its first argument                              */
    another_rtc_log_fn   on_log;     /* NULL: no log                                    */
    void          *log_user;
    another_rtc_log_level log_level; /* the most verbose level passed to on_log         */
    uint32_t       flags;      /* ANOTHER_RTC_FLAG_*                                    */
} another_rtc_config;

/* Open a backend. The strings are copied. The log sink
 * is process-wide (libdatachannel, rtc-ma and rtc-mv log through one): the
 * last another_rtc_open with an on_log wins, and another_rtc_close of that backend
 * silences it. A frame_dir given is swept of the frame streams a process
 * that died left there (tv-*.sock sockets that refuse connections).
 * ANOTHER_RTC_E_VERSION for a config of another ABI, ANOTHER_RTC_E_INVALID
 * without on_event. */
ANOTHER_RTC_API int another_rtc_open(const another_rtc_config *config, another_rtc_backend **out);

/* Close every pc (as another_rtc_close_peer) and free the backend; no event after
 * it returns. NULL is a no-op. ANOTHER_RTC_E_STATE from inside the event callback
 * (nothing is closed then). */
ANOTHER_RTC_API int another_rtc_close(another_rtc_backend *b);

/* Deliver the events queued when it is called, on this thread, waiting up
 * to timeout_ms (0: not at all, < 0: for ever) for the first if there is
 * none. Events the callbacks cause wait for the next call. Returns the
 * number delivered (0 on timeout or another_rtc_wakeup), or ANOTHER_RTC_E_STATE with
 * ANOTHER_RTC_FLAG_EVENT_THREAD or while another thread polls. */
ANOTHER_RTC_API int another_rtc_poll(another_rtc_backend *b, int timeout_ms);

/* A descriptor readable while events wait for another_rtc_poll, for a host's own
 * loop (select, poll, the host loop's file-handler API, a GSource). Owned by
 * another-rtc; do not read it. -1 with ANOTHER_RTC_FLAG_EVENT_THREAD or on a
 * platform without. */
ANOTHER_RTC_API int another_rtc_poll_fd(another_rtc_backend *b);

/* Make a another_rtc_poll that waits return now. Any thread. */
ANOTHER_RTC_API int another_rtc_wakeup(another_rtc_backend *b);

/* The log level, process-wide as another_rtc_open's. */
ANOTHER_RTC_API int another_rtc_set_log_level(another_rtc_backend *b, another_rtc_log_level level);

/* The ANOTHER_RTC_CAP_* bits this backend declares, and one of them: 1 or 0, ANOTHER_RTC_E_INVALID for a value that is not one flag.
 * another-rtc: AUDIO_DEVICES AUDIO_VOLUME CAMERAS VIDEO_DEVICE VIDEO_CHANNEL
 * AUTO_ANSWER SDP_SANITIZE (unless ANOTHER_RTC_FLAG_SANITIZE_SDP) TRICKLE_ICE
 * DATA_CHANNEL AUDIO_CALLS VIDEO_CALLS DATA_BACKPRESSURE; not SHARED_CAPTURE
 * (a camera per pc), ICE_RESTART (libdatachannel has none), PREVIEW (needs
 * the shared camera). */
ANOTHER_RTC_API int another_rtc_capabilities(another_rtc_backend *b, uint32_t *flags);
ANOTHER_RTC_API int another_rtc_capability(another_rtc_backend *b, another_rtc_cap flag);

/* The codecs the backend decodes, per kind, as
 * lower-case names in a static array: another-rtc {opus} and {vp8}. An offered
 * codec not in it would arrive as noise. */
ANOTHER_RTC_API int another_rtc_codecs(another_rtc_backend *b, another_rtc_media_kind kind,
                           const char *const **names, size_t *count);

/* The payload types the backend sends, per kind, in order of preference
 * (what a multi-party conference is announced with, XEP-0272 Muji):
 * another-rtc {111 opus 48000 2} and {96 VP8 90000 0}. One allocation: another_rtc_free. */
typedef struct {
    another_rtc_media_kind kind;
    int         id;
    const char *name;
    int         clockrate;
    int         channels;   /* audio; 0 for video */
} another_rtc_payload_type;
ANOTHER_RTC_API int another_rtc_payload_types(another_rtc_backend *b, another_rtc_media_kind kind,
                                  another_rtc_payload_type **out, size_t *count);

/* The backend as a whole. `size` is sizeof(another_rtc_status) as the caller knows
 * it; another-rtc fills that much. Strings valid until another_rtc_close. */
typedef struct {
    uint32_t    abi;
    const char *name;          /* "another-rtc" */
    uint32_t    capabilities;
    size_t      peers;         /* pcs open */
    int         event_thread;  /* ANOTHER_RTC_FLAG_EVENT_THREAD */
    const char *frame_dir;     /* "" for the default */
} another_rtc_status;
ANOTHER_RTC_API int another_rtc_status_get(another_rtc_backend *b, another_rtc_status *out, size_t size);

/* Free what a another_rtc_enumerate_* or another_rtc_payload_types call returned. NULL
 * is a no-op. */
ANOTHER_RTC_API void another_rtc_free(void *p);

/* ------------------------------------------------------------------ */
/* Peer connections                                                     */
/* ------------------------------------------------------------------ */

typedef struct another_rtc_peer_config {
    const char *const *ice_servers;  /* URLs: stun:host:port, turn:user:pass@host:port
                                        (credentials percent-encoded), turns:... */
    size_t      ice_server_count;    /* at most 64 */
    int         data;          /* 1: a data pc: one data channel, no media;
                                  needs ANOTHER_RTC_CAP_DATA_CHANNEL             */
    another_rtc_role  role;
    int         disable_video; /* 1: no video of ours on this pc: the video track and
                                  attach calls answer ANOTHER_RTC_E_STATE, and an offer's video
                                  lines get no track of ours */
    const char *bind_address;  /* another-rtc: gather ICE on this local address only
                                  (libjuice's bind address); NULL: every address */
    void       *user;          /* handed back as another_rtc_event.pc_user */
} another_rtc_peer_config;

/* Create pc `id`; NULL config: the defaults. The
 * strings are copied. ANOTHER_RTC_E_EXISTS while a live pc has the id,
 * ANOTHER_RTC_E_FAILURE when libdatachannel will not create it (an ICE server URL
 * it cannot parse). */
ANOTHER_RTC_API int another_rtc_create_peer(another_rtc_backend *b, const char *id,
                                const another_rtc_peer_config *config, another_rtc_pc **out);

/* The live pc named `id`, or NULL. */
ANOTHER_RTC_API another_rtc_pc *another_rtc_peer(another_rtc_backend *b, const char *id);
/* A pc's id; NULL for NULL. */
ANOTHER_RTC_API const char *another_rtc_peer_id(const another_rtc_pc *pc);

/* Close the pc and everything on it (closePeer): its audio, video, data
 * channel and tracks, in the order the engines need. The pointer stays
 * valid memory until another_rtc_close, and every other call on it answers
 * ANOTHER_RTC_E_CLOSED; closing it again is a no-op (ANOTHER_RTC_OK). Its id is free
 * for a new pc at once. Called on another thread than the one delivering
 * the backend's events, it waits for the event being delivered to return
 * (so none of the pc's follows): two event threads closing each other's
 * pcs from inside their callbacks would wait on each other. */
ANOTHER_RTC_API int another_rtc_close_peer(another_rtc_pc *pc);

/* Add a track of ours named `track` (addTrack). another-rtc writes the m-line:
 * Opus stereo 48 kHz as payload type 111 (audio), VP8 90 kHz as 96 with
 * nack, pli, ccm fir and goog-remb feedback (video), mid "audio" / "video",
 * and an SSRC it announces and sends with. ANOTHER_RTC_E_EXISTS for a track name
 * the pc has, ANOTHER_RTC_E_STATE for video on a disable_video pc; libdatachannel
 * refusing the line is `error op addTrack fatal 1`. */
ANOTHER_RTC_API int another_rtc_add_track(another_rtc_pc *pc, const char *track,
                              another_rtc_media_kind kind, another_rtc_direction direction);

/* Make the local description (setLocalDescription): it arrives as
 * localDescription. `type` NULL or "" lets the backend infer offer or answer
 * (or takes the pc's role), else "offer" or "answer". `sdp` is for a backend
 * that applies caller-made SDP; another-rtc generates its own and ignores it. A
 * data pc whose channel this side opened has its offer on the way already:
 * anything but "answer" is then a no-op. A failure is
 * `error op setLocalDescription fatal 1`. */
ANOTHER_RTC_API int another_rtc_set_local_description(another_rtc_pc *pc, const char *sdp, const char *type);

/* Apply the peer's description (setRemoteDescription); `type` is "offer",
 * "answer" or "pranswer". For an offer with more than one audio/video line,
 * each line another-rtc decodes first gets a track of ours (the peer's line cut to
 * the one codec, direction mirrored, an SSRC of ours: libdatachannel demuxes
 * by announced SSRC once a pc has two lines), reported as `track` events
 * after the description applied; an offer with one line is libdatachannel's
 * own, which reports the peer's track itself. The answer follows as
 * localDescription (autoAnswer). An SDP libdatachannel rejects is
 * `error op setRemoteDescription fatal 1 sdp_type <type>`. */
ANOTHER_RTC_API int another_rtc_set_remote_description(another_rtc_pc *pc, const char *sdp, const char *type);

/* One candidate of the peer's (addRemoteCandidate); `mid` NULL or "" for the
 * bundle's first line. One libdatachannel refuses is
 * `error op addRemoteCandidate fatal 0`: the others may still connect. */
ANOTHER_RTC_API int another_rtc_add_remote_candidate(another_rtc_pc *pc, const char *candidate, const char *mid);

/* ------------------------------------------------------------------ */
/* The data channel (JINGLE-FT.md §2)                                   */
/* ------------------------------------------------------------------ */

/* Open the data channel, label NULL for "file" (openDataChannel; the
 * initiator's, before its offer: libdatachannel negotiates by itself and the
 * offer arrives as localDescription). A second call is a no-op while the
 * channel is not closed; a closed one is replaced (the next transfer's). The
 * responder's channel arrives as dataChannel open. When both sides open one
 * (glare), each side keeps the channel with the lower SCTP stream id and
 * drops the other quietly (no event of it), so both agree without a word
 * between them; the one kept is reported as dataChannel open with its
 * label, which may be the peer's and may follow an open of our own. A peer's
 * channel that arrives after ours closed replaces it. ANOTHER_RTC_E_STATE for
 * an ANSWERER pc. A failure is `error op openDataChannel fatal 1`; a channel
 * error later `error op dataChannel fatal 1`. */
ANOTHER_RTC_API int another_rtc_open_data_channel(another_rtc_pc *pc, const char *label);

/* One message, in order (sendData). ANOTHER_RTC_E_STATE without a data channel;
 * libdatachannel refusing it (the channel not open) is
 * `error op sendData fatal 0`. A send that leaves the buffer at or below
 * ANOTHER_RTC_DATA_LOW is followed by one dataLow, coalesced over the sends of one
 * another_rtc_poll round; one that fills it waits for the drain. */
ANOTHER_RTC_API int another_rtc_send_data(another_rtc_pc *pc, const void *bytes, size_t size);

/* Bytes handed to another_rtc_send_data and not yet sent. ANOTHER_RTC_E_STATE without a
 * data channel. */
ANOTHER_RTC_API int another_rtc_buffered_amount(another_rtc_pc *pc, size_t *out);

/* Close the data channel (closeData): dataChannel closed follows. A no-op
 * without one; another_rtc_close_peer closes it too. */
ANOTHER_RTC_API int another_rtc_close_data(another_rtc_pc *pc);

/* ------------------------------------------------------------------ */
/* Audio                                                                */
/* ------------------------------------------------------------------ */

typedef struct {
    const char *input;          /* capture device id; NULL or "": the default  */
    const char *output;         /* playback device id; NULL or "": the default */
    float       input_volume;   /* linear gain 0..1                            */
    float       output_volume;
} another_rtc_audio_options;
#define ANOTHER_RTC_AUDIO_OPTIONS_INIT { NULL, NULL, 1.0f, 1.0f }

/* Play the track's audio and send the microphone on it (attachAudio); NULL
 * options: ANOTHER_RTC_AUDIO_OPTIONS_INIT. One audio per pc: a second call is a
 * no-op. Unknown ids are deviceFallback (the default opens), a side no
 * device serves is `error op attachAudio kind <k> fatal 0`, a track that
 * will not attach (no such track, no Opus on it) `error op attachAudio
 * fatal 1`. */
ANOTHER_RTC_API int another_rtc_attach_audio(another_rtc_pc *pc, const char *track,
                                 const another_rtc_audio_options *options);

/* Move one side to device `id` ("" or NULL: the default) (setAudioDevice):
 * a side left closed at attach is opened (falling back as attach does), one
 * open is reopened and keeps its old device when the new one fails
 * (`error op setAudioDevice kind <k> fatal 0`). A no-op before
 * another_rtc_attach_audio. kind: CAPTURE or PLAYBACK. */
ANOTHER_RTC_API int another_rtc_set_audio_device(another_rtc_pc *pc, another_rtc_device_kind kind, const char *id);

/* One side's linear gain, 0..1, click-free (setAudioVolume); kept for a side
 * not open yet. A value the engine refuses (out of range, NaN) is
 * `error op setAudioVolume kind <k> fatal 0`. A no-op before attach. */
ANOTHER_RTC_API int another_rtc_set_audio_volume(another_rtc_pc *pc, another_rtc_device_kind kind, float volume);

/* ------------------------------------------------------------------ */
/* Video                                                                */
/* ------------------------------------------------------------------ */

/* Camera -> VP8 -> RTP on the track (attachVideoSender), with a preview
 * stream of the camera: videoChannel direction preview. device_id NULL or
 * "": the default camera; an unknown one is deviceFallback kind camera; no
 * camera at all is `error op attachVideoSender fatal 0` and the sender waits
 * for another_rtc_set_video_device. One sender per pc: a second call is a no-op.
 * No such track, or one without VP8, is `error op attachVideoSender
 * fatal 0`. ANOTHER_RTC_E_STATE on a disable_video pc. */
ANOTHER_RTC_API int another_rtc_attach_video_sender(another_rtc_pc *pc, const char *track, const char *device_id);

/* RTP -> VP8 -> I420 into a frame stream (attachVideoReceiver):
 * videoChannel direction incoming. One per pc; errors as the sender's. */
ANOTHER_RTC_API int another_rtc_attach_video_receiver(another_rtc_pc *pc, const char *track);

/* Camera mute (setVideoEnabled): 0 stops sending frames, 1 resumes on a
 * keyframe. A no-op without a sender. */
ANOTHER_RTC_API int another_rtc_set_video_enabled(another_rtc_pc *pc, int on);

/* Swap the sender's camera (setVideoDevice). One that will not open is
 * deviceFallback kind camera: the default opens instead, or failing that the
 * camera it had; none at all is `error op setVideoDevice fatal 0`. A no-op
 * without a sender. */
ANOTHER_RTC_API int another_rtc_set_video_device(another_rtc_pc *pc, const char *id);

/* The self-view with no pc (openPreview / closePreview), for a backend
 * declaring ANOTHER_RTC_CAP_PREVIEW: `name` shares the pc namespace and its events
 * (videoChannel direction preview, deviceFallback kind camera,
 * `error op openPreview fatal 1`) carry it as `pc`, with peer NULL and
 * pc_user `user`. another-rtc: ANOTHER_RTC_E_UNSUPPORTED (a camera per pc, no shared
 * one to show). */
ANOTHER_RTC_API int another_rtc_open_preview(another_rtc_backend *b, const char *name,
                                 const char *device_id, void *user);
ANOTHER_RTC_API int another_rtc_close_preview(another_rtc_backend *b, const char *name);

/* ------------------------------------------------------------------ */
/* Devices (process-global, not tied to a pc)                           */
/* ------------------------------------------------------------------ */

typedef struct {
    another_rtc_device_kind kind;   /* CAPTURE, PLAYBACK or CAMERA       */
    const char *id;           /* opaque; pass back as a device id  */
    const char *name;         /* for people                        */
    int         is_default;   /* audio: the system's default       */
    int         facing;       /* cameras: 0 unknown, 1 front, 2 back */
} another_rtc_device;

/* The capture devices then the playback devices the audio engine sees
 * (enumerateAudioDevices), and the cameras (enumerateCameras). One
 * allocation each: another_rtc_free. No device is success with *count 0.
 * ANOTHER_RTC_E_FAILURE when the engine cannot enumerate. */
ANOTHER_RTC_API int another_rtc_enumerate_audio_devices(another_rtc_backend *b, another_rtc_device **out, size_t *count);
ANOTHER_RTC_API int another_rtc_enumerate_cameras(another_rtc_backend *b, another_rtc_device **out, size_t *count);

/* ------------------------------------------------------------------ */
/* Stats                                                                */
/* ------------------------------------------------------------------ */

/* One pc now. `size` as for another_rtc_status_get. A counter a backend does not
 * keep is -1: another-rtc counts no RTP (rtc-ma and rtc-mv send and receive it
 * below libdatachannel's media handlers). */
typedef struct {
    another_rtc_connection_state connection_state;
    another_rtc_gathering_state  gathering_state;
    another_rtc_signaling_state  signaling_state;
    char    local_candidate[256];   /* the selected pair, "" until connected */
    char    remote_candidate[256];
    char    local_address[64];      /* host:port of the pair, "" until connected */
    char    remote_address[64];
    size_t  tracks;                 /* ours and the peer's */
    int     audio_capture;          /* 1 while that side is open and its device runs
                                       (0 after deviceLost until it is brought back) */
    int     audio_playback;
    int     video_sender;
    int     video_receiver;
    int     data_open;              /* the data channel is open */
    size_t  buffered_amount;
    int64_t data_messages_sent, data_bytes_sent;
    int64_t data_messages_received, data_bytes_received;
    int64_t rtp_packets_sent, rtp_bytes_sent;
    int64_t rtp_packets_received, rtp_bytes_received;
} another_rtc_stats;
ANOTHER_RTC_API int another_rtc_pc_stats(another_rtc_pc *pc, another_rtc_stats *out, size_t size);

#ifdef __cplusplus
}
#endif

#endif /* ANOTHER_RTC_H */
