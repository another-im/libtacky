/* tacky_media.h -- the C ABI of tacky-media: a WebRTC media backend for a
 * calling application, as one C11 header. libtackymedia (this repository:
 * libdatachannel for ICE, DTLS-SRTP and SCTP, rtc-ma for audio devices, Opus
 * and the jitter buffer, rtc-mv for the camera, VP8 and frame streams)
 * implements it; so does libtackymedia_webrtc (webrtc/, over libwebrtc), so
 * a host links either and calls the same functions. What one backend cannot
 * do answers TACKY_MEDIA_E_UNSUPPORTED and its capability bit is 0. The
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
 * Every function that can fail returns an int: TACKY_MEDIA_OK (0) or a negative
 * TACKY_MEDIA_E_*. A negative return is a refusal: nothing was done and no event
 * is queued for it -- a NULL or closed handle, a bad argument, an operation
 * this backend does not have, a call out of turn. What goes wrong after a
 * call was accepted (an SDP libdatachannel rejects, a candidate it refuses, a
 * device that will not open, a track that will not attach) is an `error`
 * event, and the call returned TACKY_MEDIA_OK.
 * Nothing throws, longjmps or aborts.
 *
 * -- Events and threading -----------------------------------------------
 * Events of every pc of a backend go to the one callback given at
 * tacky_media_open, one tacky_media_event each, in the order the backend produced them.
 * By default they are delivered on the thread that calls tacky_media_poll, and
 * only there (a host with one event loop polls from it):
 * libdatachannel's, rtc-ma's and rtc-mv's threads only queue. With
 * TACKY_MEDIA_FLAG_EVENT_THREAD tacky-media starts a thread of its own that delivers
 * them instead, one at a time, and tacky_media_poll is refused.
 *
 * Every function but tacky_media_close may be called from any thread, and from
 * inside the event callback (calls are serialised by a lock per backend
 * that is never held while the callback runs). tacky_media_close may not be
 * called from inside the callback.
 *
 * The strings and bytes an event points to are owned by tacky-media and valid
 * only during the callback: copy what you keep. After tacky_media_close_peer
 * returns, no event of that pc is delivered, including ones already queued.
 * After tacky_media_close returns, no event at all.
 *
 * Each event carries `pc` (the caller's id) and `type`; the fields per
 * type (the names are also what tacky_media_event_type_name returns):
 *
 *   localDescription  sdp, sdp_type "offer"|"answer"
 *     The local SDP, to send to the peer. For an offer after
 *     tacky_media_set_local_description, for the answer after a remote offer
 *     (autoAnswer: the answer comes by itself), and for a data pc's offer
 *     right after tacky_media_open_data_channel.
 *   iceCandidate      candidate ("candidate:..." attribute form), mid
 *     One local candidate (trickleIce), to send to the peer.
 *   gatheringState    state new|inprogress|complete
 *   connectionState   state new|connecting|connected|disconnected|failed|closed
 *     failed: the pc is unusable (ICE gave up).
 *   track             track, kind audio|video, mid
 *     The peer added a track: `track` is the backend's name for it, the
 *     handle tacky_media_attach_audio and tacky_media_attach_video_receiver take.
 *   videoChannel      track, direction incoming|preview, mid, channel
 *     Video arrives (incoming, after tacky_media_attach_video_receiver) or the
 *     local camera shows (preview, after tacky_media_attach_video_sender) on the
 *     channel described: {kind stream, name} for a backend writing an rtc-mv
 *     frame stream in the frame directory (a reader connects to `name`; the
 *     wire format is rtc-mv's, rtc-mv/include/rtcmv.h), {kind host, id} for
 *     one rendering in the embedding app.
 *   deviceFallback    kind capture|playback|camera, id, reason
 *     A device id the backend could not open: it opened its default (or,
 *     for a camera swap, kept the camera it had) instead.
 *   error             op, reason, fatal 0|1 (+ kind, sdp_type: see below)
 *     `op` names the operation in camel case (setRemoteDescription,
 *     attachAudio, ...: the function's name without its tacky_media_ prefix).
 *     fatal 1: the pc is unusable; fatal 0: advisory, the call goes on. `kind` (capture|playback) is set for the audio ops' errors and
 *     `sdp_type` for setRemoteDescription's (rejecting an offer and
 *     rejecting an answer mean different things); both NULL otherwise.
 *   dataChannel       state open|closed, label
 *     The data channel of a data pc opened (tacky_media_send_data may be called)
 *     or closed.
 *   dataMessage       bytes, size
 *     One message, as sent. How a backend holds what the host has not
 *     polled yet is TACKY_MEDIA_CAP_DATA_BACKPRESSURE:
 *     1 (libtackymedia): messages wait in the engine until they are
 *       delivered (at most 64 per channel per tacky_media_poll round); a
 *       host that does not poll fills the engine's queue, and SCTP's flow
 *       control then holds the peer back (its buffered amount grows).
 *       Nothing is lost however slowly the host polls.
 *     0 (libtackymedia_webrtc: libwebrtc pushes every message as it
 *       arrives): the backend queues them, up to 16 MiB not yet delivered;
 *       past that the channel is closed with `error op dataChannel fatal 1`,
 *       so such a host must poll at the pace of the wire.
 *     Either way what the peer sent before it closed the channel is
 *     delivered before dataChannel closed.
 *   dataLow
 *     The send buffer fell below TACKY_MEDIA_DATA_LOW (64 KiB); once right after
 *     open too. Pacing is the caller's: at most TACKY_MEDIA_DATA_WINDOW bytes
 *     handed to tacky_media_send_data and not yet followed by a dataLow, in
 *     chunks of TACKY_MEDIA_DATA_CHUNK.
 *   deviceLost        kind capture|playback|camera, id, reason   (ABI 1.1; camera 1.3)
 *     The device an audio side had open stopped by itself mid-call (the
 *     headset `id` names was unplugged, "" for the system default; the
 *     audio server killed or suspended the stream; it stopped delivering
 *     audio; a resume from sleep invalidated the endpoint) and a restart did
 *     not bring it back. Both libraries restart such a side by themselves:
 *     reopened on its device (libtackymedia: a pinned one that no longer
 *     opens gives way to the default, said as deviceFallback;
 *     libtackymedia_webrtc: likewise one its sound server came back without)
 *     and started;
 *     a first restart that heals it says nothing. One that did not is this
 *     event, once per loss, and the restarts go on, 1 s doubling to 10 s,
 *     while the side is attached; meanwhile it sends or plays nothing and
 *     the stats say it is not running. tacky_media_set_audio_device for
 *     that kind (another id, or "" for the default) moves it at once. A
 *     caller whose config.abi names 1.0 gets, instead,
 *     `error op attachAudio kind <k> fatal 0` with the same reason.
 *     Kind camera: the video sender's camera stopped (unplugged); the sender
 *     stays attached and sends nothing until tacky_media_set_video_device
 *     opens one. A caller whose config.abi names 1.2 or older gets, instead,
 *     `error op attachVideoSender fatal 0` with the same reason.
 *     libtackymedia says it; libtackymedia_webrtc does not yet for a camera.
 *     Id TACKY_MEDIA_SCREEN_DEVICE (ABI 1.4): the shared screen ended (the
 *     user cancelled the picker or stopped sharing, the compositor went);
 *     every sender on it stays attached, sending nothing, until
 *     tacky_media_set_video_device names a camera or the screen again.
 *
 * -- Devices --------------------------------------------------------------
 * Device ids are opaque strings from the tacky_media_enumerate_* functions, and a
 * stored preference outlives the backend that produced it. A backend asked
 * for an id it does not know opens its default instead and reports
 * deviceFallback; it never refuses a call over a stale preference. An audio
 * side no device can serve is an advisory `error op attachAudio kind
 * capture|playback fatal 0`; the pc stays usable and
 * tacky_media_set_audio_device for that kind opens it.
 *
 * -- Versioning -----------------------------------------------------------
 * TACKY_MEDIA_ABI_MAJOR changes when anything here changes incompatibly (a
 * function, a struct layout, an enum value, a meaning); the library's
 * soname follows it (libtackymedia.so.<major>). TACKY_MEDIA_ABI_MINOR grows when
 * something is added: a function, an enum value, a field at the end of a
 * struct the caller passes with its size. A caller built against x.y runs
 * on any x.z with z >= y. tacky_media_open refuses a config whose abi names
 * another major or a later minor. An event type added in a minor is
 * delivered only to a backend whose config.abi names that minor or a later
 * one; an older caller is told the same thing in the events it knows.
 *
 *   1.0  the first
 *   1.1  deviceLost (TACKY_MEDIA_EV_DEVICE_LOST, tacky_media_event.u.device_lost);
 *        tacky_media_stats.audio_capture and audio_playback say whether the
 *        side runs, not only whether it is open
 *   1.2  TACKY_MEDIA_CAP_DATA_BACKPRESSURE (see dataMessage)
 *   1.3  deviceLost of kind camera
 *   1.4  TACKY_MEDIA_CAP_RENEGOTIATE (a pc that is up adds or loses a video
 *        m-section by a new offer and answer); TACKY_MEDIA_CAP_SCREEN_CAPTURE
 *        and the video device TACKY_MEDIA_SCREEN_DEVICE (a shared screen as
 *        the sender's source)
 *   1.5  tacky_media_peer_config.relay_only (ICE over TURN relays alone),
 *        read only from a backend opened with config.abi 1.5 or later
 *   1.6  MULTI_RECEIVE, RECVONLY_OFFER, SENDONLY, FRAME_TRANSFORM and their
 *        functions (below); tacky_media_stats.audio_level_sent and
 *        audio_level_received at its end
 *   1.7  tacky_media_stats' loss, jitter, round trip and video frame
 *        fields at its end
 *   1.8  TACKY_MEDIA_CAP_SIMULCAST and tacky_media_set_video_layers
 *   1.9  TACKY_MEDIA_CAP_CERTIFICATE, tacky_media_generate_certificate and
 *        tacky_media_peer_config.certificate (a DTLS certificate made
 *        before the pc, for a fingerprint bound in the signalling first)
 *   1.10 TACKY_MEDIA_CAP_SCREEN_TRACK, tacky_media_add_screen_track and
 *        tacky_media_remove_track (the shared screen on a sender of its
 *        own beside the camera's)
 *   1.11 tacky_media_set_screen_enabled (that track's picture on or black)
 *        and tacky_media_set_own_line (a video track on a line of its own)
 */

#ifndef TACKY_MEDIA_H
#define TACKY_MEDIA_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(TACKY_MEDIA_BUILDING)
#define TACKY_MEDIA_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define TACKY_MEDIA_API __attribute__((visibility("default")))
#else
#define TACKY_MEDIA_API
#endif

/* ------------------------------------------------------------------ */
/* Versions, status codes, names                                        */
/* ------------------------------------------------------------------ */

#define TACKY_MEDIA_ABI_MAJOR 1
#define TACKY_MEDIA_ABI_MINOR 11
#define TACKY_MEDIA_ABI_VERSION ((uint32_t)((TACKY_MEDIA_ABI_MAJOR << 16) | TACKY_MEDIA_ABI_MINOR))

/* The ABI the library implements: (major << 16) | minor. */
TACKY_MEDIA_API uint32_t tacky_media_abi_version(void);

#define TACKY_MEDIA_OK              0
#define TACKY_MEDIA_E_INVALID     (-1)  /* a NULL handle or string, a bad enum or size */
#define TACKY_MEDIA_E_CLOSED      (-2)  /* the pc (or the backend) is closed            */
#define TACKY_MEDIA_E_UNSUPPORTED (-3)  /* this backend has no such operation           */
#define TACKY_MEDIA_E_NOMEM       (-4)
#define TACKY_MEDIA_E_EXISTS      (-5)  /* a live pc or track has that id               */
#define TACKY_MEDIA_E_STATE       (-6)  /* out of turn: no data channel, poll with the
                                     event thread, close from the callback, ...  */
#define TACKY_MEDIA_E_VERSION     (-7)  /* the config's abi is not one this library has */
#define TACKY_MEDIA_E_FAILURE     (-8)  /* the engine refused (a pc that will not be
                                     created, an enumeration that failed)         */

/* A static English text for a status code ("unknown status" for others). */
TACKY_MEDIA_API const char *tacky_media_strerror(int status);

/* The data channel's pacing constants (see dataLow above). */
#define TACKY_MEDIA_DATA_CHUNK  16384
#define TACKY_MEDIA_DATA_WINDOW 262144
#define TACKY_MEDIA_DATA_LOW    65536

typedef enum {
    TACKY_MEDIA_LOG_NONE = 0, TACKY_MEDIA_LOG_FATAL, TACKY_MEDIA_LOG_ERROR, TACKY_MEDIA_LOG_WARNING,
    TACKY_MEDIA_LOG_INFO, TACKY_MEDIA_LOG_DEBUG, TACKY_MEDIA_LOG_VERBOSE
} tacky_media_log_level;

typedef enum { TACKY_MEDIA_AUDIO = 1, TACKY_MEDIA_VIDEO = 2 } tacky_media_media_kind;

typedef enum {
    TACKY_MEDIA_SENDRECV = 0, TACKY_MEDIA_SENDONLY, TACKY_MEDIA_RECVONLY, TACKY_MEDIA_INACTIVE
} tacky_media_direction;

typedef enum {
    TACKY_MEDIA_DEVICE_NONE = 0, TACKY_MEDIA_DEVICE_CAPTURE, TACKY_MEDIA_DEVICE_PLAYBACK, TACKY_MEDIA_DEVICE_CAMERA
} tacky_media_device_kind;

typedef enum {   /* libdatachannel's rtcState, value for value */
    TACKY_MEDIA_CONN_NEW = 0, TACKY_MEDIA_CONN_CONNECTING, TACKY_MEDIA_CONN_CONNECTED,
    TACKY_MEDIA_CONN_DISCONNECTED, TACKY_MEDIA_CONN_FAILED, TACKY_MEDIA_CONN_CLOSED
} tacky_media_connection_state;

typedef enum {
    TACKY_MEDIA_GATHERING_NEW = 0, TACKY_MEDIA_GATHERING_INPROGRESS, TACKY_MEDIA_GATHERING_COMPLETE
} tacky_media_gathering_state;

typedef enum {
    TACKY_MEDIA_SIGNALING_STABLE = 0, TACKY_MEDIA_SIGNALING_HAVE_LOCAL_OFFER,
    TACKY_MEDIA_SIGNALING_HAVE_REMOTE_OFFER, TACKY_MEDIA_SIGNALING_HAVE_LOCAL_PRANSWER,
    TACKY_MEDIA_SIGNALING_HAVE_REMOTE_PRANSWER
} tacky_media_signaling_state;

typedef enum { TACKY_MEDIA_VIDEO_INCOMING = 1, TACKY_MEDIA_VIDEO_PREVIEW } tacky_media_video_direction;
typedef enum { TACKY_MEDIA_CHANNEL_STREAM = 1, TACKY_MEDIA_CHANNEL_HOST } tacky_media_channel_kind;
typedef enum { TACKY_MEDIA_DATA_OPEN = 1, TACKY_MEDIA_DATA_CLOSED } tacky_media_data_state;

/* Who makes the offer on a pc. AUTO: the backend infers offer or answer
 * from its signaling state. OFFERER and ANSWERER make that the
 * default type of tacky_media_set_local_description, and an ANSWERER may not open
 * the data channel (that is the initiator's). */
typedef enum { TACKY_MEDIA_ROLE_AUTO = 0, TACKY_MEDIA_ROLE_OFFERER, TACKY_MEDIA_ROLE_ANSWERER } tacky_media_role;

/* The enums above as strings, for a host that passes them on as text
 * ("inprogress", "capture", "incoming", ...); NULL for a value out of range. */
TACKY_MEDIA_API const char *tacky_media_media_kind_name(tacky_media_media_kind);
TACKY_MEDIA_API const char *tacky_media_direction_name(tacky_media_direction);
TACKY_MEDIA_API const char *tacky_media_device_kind_name(tacky_media_device_kind);
TACKY_MEDIA_API const char *tacky_media_connection_state_name(tacky_media_connection_state);
TACKY_MEDIA_API const char *tacky_media_gathering_state_name(tacky_media_gathering_state);
TACKY_MEDIA_API const char *tacky_media_signaling_state_name(tacky_media_signaling_state);
TACKY_MEDIA_API const char *tacky_media_video_direction_name(tacky_media_video_direction);
TACKY_MEDIA_API const char *tacky_media_channel_kind_name(tacky_media_channel_kind);
TACKY_MEDIA_API const char *tacky_media_data_state_name(tacky_media_data_state);

/* ------------------------------------------------------------------ */
/* Capabilities (one bit each)                                          */
/* ------------------------------------------------------------------ */

typedef enum {
    TACKY_MEDIA_CAP_AUDIO_DEVICES  = 1u << 0,  /* enumerate and select capture / playback devices */
    TACKY_MEDIA_CAP_AUDIO_VOLUME   = 1u << 1,  /* per-kind gain */
    TACKY_MEDIA_CAP_CAMERAS        = 1u << 2,  /* enumerate cameras */
    TACKY_MEDIA_CAP_VIDEO_DEVICE   = 1u << 3,  /* select and hot-swap the camera */
    TACKY_MEDIA_CAP_VIDEO_CHANNEL  = 1u << 4,  /* video arrives as a channel descriptor */
    TACKY_MEDIA_CAP_AUTO_ANSWER    = 1u << 5,  /* a remote offer generates the answer by itself:
                                            the callee must not set its local description */
    TACKY_MEDIA_CAP_SDP_SANITIZE   = 1u << 6,  /* local SDP needs extmap / transport-cc stripped
                                            before it goes on the wire */
    TACKY_MEDIA_CAP_TRICKLE_ICE    = 1u << 7,  /* candidates arrive one at a time (iceCandidate) */
    TACKY_MEDIA_CAP_SHARED_CAPTURE = 1u << 8,  /* one mic and one camera feed several pcs at once */
    TACKY_MEDIA_CAP_DATA_CHANNEL   = 1u << 9,  /* data pcs (tacky_media_peer_config.data) */
    TACKY_MEDIA_CAP_AUDIO_CALLS    = 1u << 10, /* a sendrecv audio track to and from the peer */
    TACKY_MEDIA_CAP_VIDEO_CALLS    = 1u << 11, /* and a video one */
    TACKY_MEDIA_CAP_ICE_RESTART    = 1u << 12, /* a pc that is up takes a second remote offer with
                                            new ICE credentials and answers it */
    TACKY_MEDIA_CAP_PREVIEW        = 1u << 13, /* tacky_media_open_preview works (comes with
                                            SHARED_CAPTURE: one camera for all) */
    TACKY_MEDIA_CAP_DATA_BACKPRESSURE = 1u << 14 /* ABI 1.2: incoming data-channel messages
                                            wait in the engine and the peer is held back
                                            by flow control; nothing is lost however
                                            slowly the host polls (see dataMessage) */,
    TACKY_MEDIA_CAP_RENEGOTIATE    = 1u << 15  /* ABI 1.4: a pc that is up renegotiates: a
                                            video track added to it and
                                            tacky_media_set_local_description give a
                                            new offer whose answer may reject the new
                                            m-section (port 0); a remote offer that adds
                                            or rejects one is applied and answered. A
                                            rejected or removed video m-section lets
                                            its camera and its incoming stream go */,
    TACKY_MEDIA_CAP_SCREEN_CAPTURE = 1u << 16  /* ABI 1.4: the video device
                                            TACKY_MEDIA_SCREEN_DEVICE is a screen the
                                            user picks (the desktop portal on Linux):
                                            attach_video_sender and set_video_device
                                            take it. Whether the system can serve it
                                            is known only then: no portal or no
                                            PipeWire is `error op <that op> fatal 0` */,
    TACKY_MEDIA_CAP_MULTI_RECEIVE  = 1u << 17, /* ABI 1.6: every remote track of a pc
                                            is a `track` event (its mid, kind and
                                            the backend's id for it), however many
                                            the pc carries; attach_video_receiver
                                            takes each video one, a stream each,
                                            and every remote audio track plays,
                                            mixed, once attach_audio was called */
    TACKY_MEDIA_CAP_RECVONLY_OFFER = 1u << 18, /* ABI 1.6: a remote offer's line that
                                            only sends to us (sendonly, or one of a
                                            kind we send on another line already)
                                            gets no track of ours and is answered
                                            recvonly, without an error; a pc that
                                            is up takes an offer that adds or
                                            removes audio lines as it does video
                                            ones (RENEGOTIATE) */
    TACKY_MEDIA_CAP_SENDONLY       = 1u << 19, /* ABI 1.6: add_track's direction is
                                            the line's: sendonly sends and never
                                            receives (the peer's answer brings no
                                            track), recvonly receives and sends
                                            nothing */
    TACKY_MEDIA_CAP_FRAME_TRANSFORM = 1u << 20, /* ABI 1.6: tacky_media_set_frame_transform
                                            works */
    TACKY_MEDIA_CAP_SIMULCAST      = 1u << 21, /* ABI 1.8: tacky_media_set_video_layers
                                            works: a video track of ours is sent
                                            as 2 or 3 simulcast layers (an SFU's
                                            publisher) */
    TACKY_MEDIA_CAP_CERTIFICATE    = 1u << 22, /* ABI 1.9: tacky_media_generate_certificate
                                            works and a pc made with
                                            tacky_media_peer_config.certificate
                                            uses that certificate for DTLS */
    TACKY_MEDIA_CAP_SCREEN_TRACK   = 1u << 23  /* ABI 1.10: tacky_media_add_screen_track
                                            and tacky_media_remove_track work: a
                                            pc sends the shared screen on a
                                            second, send-only video track beside
                                            the camera's, added and removed while
                                            the pc is up (comes with
                                            SCREEN_CAPTURE, RENEGOTIATE and
                                            SENDONLY) */
} tacky_media_cap;
#define TACKY_MEDIA_CAP_COUNT 24

/* The name of one flag ("audioDevices", ...), NULL if it is not one. */
TACKY_MEDIA_API const char *tacky_media_capability_name(tacky_media_cap flag);

/* ------------------------------------------------------------------ */
/* Handles and events                                                   */
/* ------------------------------------------------------------------ */

typedef struct tacky_media_backend tacky_media_backend;
typedef struct tacky_media_pc      tacky_media_pc;

typedef enum {
    TACKY_MEDIA_EV_LOCAL_DESCRIPTION = 1,
    TACKY_MEDIA_EV_ICE_CANDIDATE,
    TACKY_MEDIA_EV_GATHERING_STATE,
    TACKY_MEDIA_EV_CONNECTION_STATE,
    TACKY_MEDIA_EV_TRACK,
    TACKY_MEDIA_EV_VIDEO_CHANNEL,
    TACKY_MEDIA_EV_DEVICE_FALLBACK,
    TACKY_MEDIA_EV_ERROR,
    TACKY_MEDIA_EV_DATA_CHANNEL,
    TACKY_MEDIA_EV_DATA_MESSAGE,
    TACKY_MEDIA_EV_DATA_LOW,
    TACKY_MEDIA_EV_DEVICE_LOST       /* ABI 1.1 */
} tacky_media_event_type;

/* The name of an event type ("localDescription", ...), or NULL. */
TACKY_MEDIA_API const char *tacky_media_event_type_name(tacky_media_event_type);

/* A video channel descriptor. kind STREAM: `name` is the frame stream's;
 * kind HOST: `id` is the embedding app's. The other is NULL. */
typedef struct {
    tacky_media_channel_kind kind;
    const char *name;
    const char *id;
} tacky_media_channel;

typedef struct tacky_media_event {
    tacky_media_event_type type;
    const char *pc;      /* the caller's id of the pc (or of the preview) */
    tacky_media_pc   *peer;    /* the pc; NULL for a preview's event            */
    void       *pc_user; /* tacky_media_peer_config.user of the pc              */
    union {
        struct { const char *sdp; const char *sdp_type; } local_description;
        struct { const char *candidate; const char *mid; } ice_candidate;
        struct { tacky_media_gathering_state state; } gathering_state;
        struct { tacky_media_connection_state state; } connection_state;
        struct { const char *track; tacky_media_media_kind kind; const char *mid; } track;
        struct {
            const char *track;
            tacky_media_video_direction direction;
            const char *mid;
            tacky_media_channel channel;
        } video_channel;
        struct { tacky_media_device_kind kind; const char *id; const char *reason; } device_fallback;
        struct {
            const char *op;
            const char *reason;
            int fatal;
            tacky_media_device_kind kind;  /* CAPTURE or PLAYBACK for the audio ops, else NONE */
            const char *sdp_type;    /* setRemoteDescription's type, else NULL */
        } error;
        struct { tacky_media_data_state state; const char *label; } data_channel;
        struct { const uint8_t *bytes; size_t size; } data_message;
        /* ABI 1.1; no larger than video_channel, so the union is the size it was */
        struct { tacky_media_device_kind kind; const char *id; const char *reason; } device_lost;
    } u;
} tacky_media_event;

typedef void (*tacky_media_event_fn)(void *user, const tacky_media_event *ev);

/* One log line, no newline, prefixed with its engine ("rtc: ", "rtcma: ",
 * "rtcmv: ", "datachannel: "). Called from any thread, at once (not queued); it
 * must not call tacky-media. */
typedef void (*tacky_media_log_fn)(void *user, tacky_media_log_level level, const char *line);

/* ------------------------------------------------------------------ */
/* The backend                                                          */
/* ------------------------------------------------------------------ */

/* Deliver events from tacky-media's own thread instead of tacky_media_poll's. */
#define TACKY_MEDIA_FLAG_EVENT_THREAD 0x1u
/* Strip a=extmap, a=extmap-allow-mixed and a=rtcp-fb:<pt> transport-cc from
 * every localDescription before it is delivered (what rtc-ma and rtc-mv
 * cannot honour), so the caller need not: TACKY_MEDIA_CAP_SDP_SANITIZE then
 * answers 0. Without it the SDP is libdatachannel's and the flag answers 1. */
#define TACKY_MEDIA_FLAG_SANITIZE_SDP 0x2u

typedef struct tacky_media_config {
    uint32_t       abi;        /* TACKY_MEDIA_ABI_VERSION, as the caller was built      */
    const char    *frame_dir;  /* where frame streams listen; NULL or "":
                                  $TMPDIR or /tmp                                */
    tacky_media_event_fn on_event;   /* required                                        */
    void          *user;       /* its first argument                              */
    tacky_media_log_fn   on_log;     /* NULL: no log                                    */
    void          *log_user;
    tacky_media_log_level log_level; /* the most verbose level passed to on_log         */
    uint32_t       flags;      /* TACKY_MEDIA_FLAG_*                                    */
} tacky_media_config;

/* Open a backend. The strings are copied. The log sink
 * is process-wide (libdatachannel, rtc-ma and rtc-mv log through one): the
 * last tacky_media_open with an on_log wins, and tacky_media_close of that backend
 * hands it to the newest other open backend opened with an on_log, at the
 * level then set, or silences it when there is none. A frame_dir given is
 * swept of the frame streams a process that died left there (tv-*.sock
 * sockets that refuse connections).
 * TACKY_MEDIA_E_VERSION for a config of another ABI, TACKY_MEDIA_E_INVALID
 * without on_event or with an on_log whose log_level is not a level. */
TACKY_MEDIA_API int tacky_media_open(const tacky_media_config *config, tacky_media_backend **out);

/* Close every pc (as tacky_media_close_peer) and free the backend; no event after
 * it returns. NULL is a no-op. TACKY_MEDIA_E_STATE from inside the event callback
 * (nothing is closed then). */
TACKY_MEDIA_API int tacky_media_close(tacky_media_backend *b);

/* Deliver the events queued when it is called, on this thread, waiting up
 * to timeout_ms (0: not at all, < 0: for ever) for the first if there is
 * none. Events the callbacks cause wait for the next call. Returns the
 * number delivered (0 on timeout or tacky_media_wakeup), or TACKY_MEDIA_E_STATE with
 * TACKY_MEDIA_FLAG_EVENT_THREAD or while another thread polls. */
TACKY_MEDIA_API int tacky_media_poll(tacky_media_backend *b, int timeout_ms);

/* A descriptor readable while events wait for tacky_media_poll, for a host's own
 * loop (select, poll, the host loop's file-handler API, a GSource). Owned by
 * tacky-media; do not read it. -1 with TACKY_MEDIA_FLAG_EVENT_THREAD or on a
 * platform without. */
TACKY_MEDIA_API int tacky_media_poll_fd(tacky_media_backend *b);

/* Make a tacky_media_poll that waits return now. Any thread. */
TACKY_MEDIA_API int tacky_media_wakeup(tacky_media_backend *b);

/* The log level, process-wide as tacky_media_open's. Called on a backend
 * opened with an on_log, that on_log becomes the sink if another was; on one
 * opened without, it is a no-op unless that backend holds the sink. */
TACKY_MEDIA_API int tacky_media_set_log_level(tacky_media_backend *b, tacky_media_log_level level);

/* The TACKY_MEDIA_CAP_* bits this backend declares, and one of them: 1 or 0, TACKY_MEDIA_E_INVALID for a value that is not one flag.
 * libtackymedia: AUDIO_DEVICES AUDIO_VOLUME CAMERAS VIDEO_DEVICE VIDEO_CHANNEL
 * AUTO_ANSWER SDP_SANITIZE (unless TACKY_MEDIA_FLAG_SANITIZE_SDP) TRICKLE_ICE
 * DATA_CHANNEL AUDIO_CALLS VIDEO_CALLS DATA_BACKPRESSURE SHARED_CAPTURE (since
 * 1.2.0 one camera capture shared by every pc's sender, each sender keeping a
 * preview stream of its own; a microphone per pc, which PipeWire, PulseAudio
 * and ALSA's dmix/plug share and a bare hw: device does not); not
 * ICE_RESTART, PREVIEW (tacky_media_open_preview is not there).
 * ICE_RESTART: libdatachannel's ICE agent (libjuice) refuses new ICE
 * credentials on a pc that is up ("ICE restart is not supported"), so a
 * restart is a new pc there; a caller asks this flag before it offers or
 * accepts one (its iceRestart capability is 0). Not RENEGOTIATE either: one
 * video pipeline per pc, set up from the first descriptions.
 * libtackymedia_webrtc (webrtc/README.md) declares RENEGOTIATE. */
TACKY_MEDIA_API int tacky_media_capabilities(tacky_media_backend *b, uint32_t *flags);
TACKY_MEDIA_API int tacky_media_capability(tacky_media_backend *b, tacky_media_cap flag);

/* The codecs the backend decodes, per kind, as
 * lower-case names in a static array: libtackymedia {opus} and {vp8}. An offered
 * codec not in it would arrive as noise. */
TACKY_MEDIA_API int tacky_media_codecs(tacky_media_backend *b, tacky_media_media_kind kind,
                           const char *const **names, size_t *count);

/* The payload types the backend sends, per kind, in order of preference
 * (what a multi-party conference is announced with, XEP-0272 Muji):
 * libtackymedia {111 opus 48000 2} and {96 VP8 90000 0}. One allocation: tacky_media_free. */
typedef struct {
    tacky_media_media_kind kind;
    int         id;
    const char *name;
    int         clockrate;
    int         channels;   /* audio; 0 for video */
} tacky_media_payload_type;
TACKY_MEDIA_API int tacky_media_payload_types(tacky_media_backend *b, tacky_media_media_kind kind,
                                  tacky_media_payload_type **out, size_t *count);

/* The backend as a whole. `size` is sizeof(tacky_media_status) as the caller knows
 * it; the implementation fills that much. Strings valid until tacky_media_close. */
typedef struct {
    uint32_t    abi;
    const char *name;          /* "datachannel" */
    uint32_t    capabilities;
    size_t      peers;         /* pcs open */
    int         event_thread;  /* TACKY_MEDIA_FLAG_EVENT_THREAD */
    const char *frame_dir;     /* "" for the default */
} tacky_media_status;
TACKY_MEDIA_API int tacky_media_status_get(tacky_media_backend *b, tacky_media_status *out, size_t size);

/* Free what a tacky_media_enumerate_* or tacky_media_payload_types call returned. NULL
 * is a no-op. */
TACKY_MEDIA_API void tacky_media_free(void *p);

/* ------------------------------------------------------------------ */
/* Peer connections                                                     */
/* ------------------------------------------------------------------ */

typedef struct tacky_media_peer_config {
    const char *const *ice_servers;  /* URLs: stun:host:port, turn:user:pass@host:port
                                        (credentials percent-encoded), turns:... */
    size_t      ice_server_count;    /* at most 64, each at most 1024 bytes in
                                        libtackymedia (TACKY_MEDIA_E_INVALID past it) */
    int         data;          /* 1: a data pc: one data channel, no media;
                                  needs TACKY_MEDIA_CAP_DATA_CHANNEL             */
    tacky_media_role  role;
    int         disable_video; /* 1: no video of ours on this pc: the video track and
                                  attach calls answer TACKY_MEDIA_E_STATE, and an offer's video
                                  lines get no track of ours */
    const char *bind_address;  /* libtackymedia: gather ICE on this local address only
                                  (libjuice's bind address); NULL: every address */
    void       *user;          /* handed back as tacky_media_event.pc_user */
    int         relay_only;    /* ABI 1.5: 1: the ICE transport policy relay: only
                                  candidates a TURN server of ice_servers relays are
                                  gathered, offered and used, never a host or a
                                  server-reflexive one, so the peer learns no
                                  address of ours; with no TURN server the pc
                                  gathers nothing and never connects. Read only
                                  from a backend whose config.abi names 1.5 or
                                  later (an older caller's struct ends before it) */
    const char *certificate;   /* ABI 1.9, TACKY_MEDIA_CAP_CERTIFICATE: the DTLS
                                  certificate and key as
                                  tacky_media_generate_certificate wrote them
                                  (PEM); the pc uses exactly it, so its
                                  descriptions carry the fingerprint generate
                                  gave. NULL: one of the pc's own. One that
                                  will not parse fails create_peer. Read
                                  only from a backend whose config.abi names
                                  1.9 or later */
} tacky_media_peer_config;

/* A DTLS certificate made now, before any pc (ABI 1.9,
 * TACKY_MEDIA_CAP_CERTIFICATE): *pem the certificate and its private key as
 * PEM, for tacky_media_peer_config.certificate; *fingerprint its SHA-256
 * fingerprint as a description's a=fingerprint carries it ("AB:CD:...", upper
 * case). A call binds that fingerprint in its signalling before the pc
 * exists. Two allocations: tacky_media_free each (the PEM holds a private
 * key: the caller clears it first). TACKY_MEDIA_E_UNSUPPORTED without the
 * capability. An optional symbol outside the ABI's table, as
 * tacky_media_restart_ice: a caller resolves it by name. */
TACKY_MEDIA_API int tacky_media_generate_certificate(tacky_media_backend *b, char **pem,
                                                     char **fingerprint);

/* Create pc `id`; NULL config: the defaults. The
 * strings are copied. TACKY_MEDIA_E_EXISTS while a live pc has the id,
 * TACKY_MEDIA_E_FAILURE when libdatachannel will not create it (an ICE server URL
 * it cannot parse). */
TACKY_MEDIA_API int tacky_media_create_peer(tacky_media_backend *b, const char *id,
                                const tacky_media_peer_config *config, tacky_media_pc **out);

/* The live pc named `id`, or NULL. */
TACKY_MEDIA_API tacky_media_pc *tacky_media_peer(tacky_media_backend *b, const char *id);
/* A pc's id; NULL for NULL. */
TACKY_MEDIA_API const char *tacky_media_peer_id(const tacky_media_pc *pc);

/* Close the pc and everything on it (closePeer): its audio, video, data
 * channel and tracks, in the order the engines need. The pointer stays
 * valid memory until tacky_media_close, and every other call on it answers
 * TACKY_MEDIA_E_CLOSED; closing it again is a no-op (TACKY_MEDIA_OK). Its id is free
 * for a new pc at once. Called on another thread than the one delivering
 * the backend's events, it waits for the event being delivered to return
 * (so none of the pc's follows): two event threads closing each other's
 * pcs from inside their callbacks would wait on each other. */
TACKY_MEDIA_API int tacky_media_close_peer(tacky_media_pc *pc);

/* Add a track of ours named `track` (addTrack). libtackymedia writes the m-line:
 * Opus stereo 48 kHz as payload type 111 (audio), VP8 90 kHz as 96 with
 * nack, pli, ccm fir and goog-remb feedback (video), mid "audio" / "video",
 * and an SSRC it announces and sends with. TACKY_MEDIA_E_EXISTS for a track name
 * the pc has, TACKY_MEDIA_E_STATE for video on a disable_video pc; libdatachannel
 * refusing the line is `error op addTrack fatal 1`. */
TACKY_MEDIA_API int tacky_media_add_track(tacky_media_pc *pc, const char *track,
                              tacky_media_media_kind kind, tacky_media_direction direction);

/* Make the local description (setLocalDescription): it arrives as
 * localDescription. `type` NULL or "" lets the backend infer offer or answer
 * (or takes the pc's role), else "offer" or "answer". `sdp` is for a backend
 * that applies caller-made SDP; libtackymedia generates its own and ignores it. A
 * data pc whose channel this side opened has its offer on the way already:
 * anything but "answer" is then a no-op. A failure is
 * `error op setLocalDescription fatal 1`. */
TACKY_MEDIA_API int tacky_media_set_local_description(tacky_media_pc *pc, const char *sdp, const char *type);

/* Apply the peer's description (setRemoteDescription); `type` is "offer",
 * "answer" or "pranswer". For an offer with more than one audio/video line,
 * each line libtackymedia decodes first gets a track of ours (the peer's line cut to
 * the one codec, direction mirrored, an SSRC of ours: libdatachannel demuxes
 * by announced SSRC once a pc has two lines), reported as `track` events
 * after the description applied; an offer with one line is libdatachannel's
 * own, which reports the peer's track itself. The answer follows as
 * localDescription (autoAnswer). An SDP libdatachannel rejects is
 * `error op setRemoteDescription fatal 1 sdp_type <type>`; so, in
 * libtackymedia, is one with more than 64 m-lines, and a line's codec at a
 * payload type past 127 is not one it decodes. */
TACKY_MEDIA_API int tacky_media_set_remote_description(tacky_media_pc *pc, const char *sdp, const char *type);

/* One candidate of the peer's (addRemoteCandidate); `mid` NULL or "" for the
 * bundle's first line. One libdatachannel refuses is
 * `error op addRemoteCandidate fatal 0`: the others may still connect. In
 * libtackymedia (since 1.3.5) so is one whose address is a host name other
 * than an mDNS <label>.local, an mDNS one on a relay_only pc, and any past
 * the pc's 256th: never handed to the ICE agent, which would look the
 * name up. */
TACKY_MEDIA_API int tacky_media_add_remote_candidate(tacky_media_pc *pc, const char *candidate, const char *mid);

/* ------------------------------------------------------------------ */
/* The data channel                                                     */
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
 * channel that arrives after ours closed replaces it. TACKY_MEDIA_E_STATE for
 * an ANSWERER pc. A failure is `error op openDataChannel fatal 1`; a channel
 * error later `error op dataChannel fatal 1`. */
TACKY_MEDIA_API int tacky_media_open_data_channel(tacky_media_pc *pc, const char *label);

/* One message, in order (sendData). TACKY_MEDIA_E_STATE without a data channel;
 * libdatachannel refusing it (the channel not open) is
 * `error op sendData fatal 0`. A send that leaves the buffer at or below
 * TACKY_MEDIA_DATA_LOW is followed by one dataLow, coalesced over the sends of one
 * tacky_media_poll round; one that fills it waits for the drain. */
TACKY_MEDIA_API int tacky_media_send_data(tacky_media_pc *pc, const void *bytes, size_t size);

/* Bytes handed to tacky_media_send_data and not yet sent. TACKY_MEDIA_E_STATE without a
 * data channel. */
TACKY_MEDIA_API int tacky_media_buffered_amount(tacky_media_pc *pc, size_t *out);

/* Close the data channel (closeData): dataChannel closed follows. A no-op
 * without one; tacky_media_close_peer closes it too. */
TACKY_MEDIA_API int tacky_media_close_data(tacky_media_pc *pc);

/* ------------------------------------------------------------------ */
/* Audio                                                                */
/* ------------------------------------------------------------------ */

typedef struct {
    const char *input;          /* capture device id; NULL or "": the default  */
    const char *output;         /* playback device id; NULL or "": the default */
    float       input_volume;   /* linear gain 0..1                            */
    float       output_volume;
} tacky_media_audio_options;
#define TACKY_MEDIA_AUDIO_OPTIONS_INIT { NULL, NULL, 1.0f, 1.0f }

/* Play the track's audio and send the microphone on it (attachAudio); NULL
 * options: TACKY_MEDIA_AUDIO_OPTIONS_INIT. One audio per pc: a second call is a
 * no-op. Unknown ids are deviceFallback (the default opens), a side no
 * device serves is `error op attachAudio kind <k> fatal 0`, a track that
 * will not attach (no such track, no Opus on it) `error op attachAudio
 * fatal 1`. */
TACKY_MEDIA_API int tacky_media_attach_audio(tacky_media_pc *pc, const char *track,
                                 const tacky_media_audio_options *options);

/* Move one side to device `id` ("" or NULL: the default) (setAudioDevice):
 * a side left closed at attach is opened (falling back as attach does), one
 * open is reopened and keeps its old device when the new one fails
 * (`error op setAudioDevice kind <k> fatal 0`). A no-op before
 * tacky_media_attach_audio. kind: CAPTURE or PLAYBACK. */
TACKY_MEDIA_API int tacky_media_set_audio_device(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id);

/* One side's linear gain, 0..1, click-free (setAudioVolume); kept for a side
 * not open yet. A value the engine refuses (out of range, NaN) is
 * `error op setAudioVolume kind <k> fatal 0`. A no-op before attach. */
TACKY_MEDIA_API int tacky_media_set_audio_volume(tacky_media_pc *pc, tacky_media_device_kind kind, float volume);

/* ------------------------------------------------------------------ */
/* Video                                                                */
/* ------------------------------------------------------------------ */

/* Camera -> VP8 -> RTP on the track (attachVideoSender), with a preview
 * stream of the camera: videoChannel direction preview. device_id NULL or
 * "": the default camera; an unknown one is deviceFallback kind camera; no
 * camera at all is `error op attachVideoSender fatal 0` and the sender waits
 * for tacky_media_set_video_device, or for its video to be turned off and on.
 * With the video off already (tacky_media_set_video_enabled 0) no device is
 * opened and no preview made: device_id is the one to open when it is on.
 * One sender per pc: a second call is a no-op.
 * No such track, or one without VP8, is `error op attachVideoSender
 * fatal 0`. TACKY_MEDIA_E_STATE on a disable_video pc. */
TACKY_MEDIA_API int tacky_media_attach_video_sender(tacky_media_pc *pc, const char *track, const char *device_id);

/* The video device that is no camera but a screen (ABI 1.4, with
 * TACKY_MEDIA_CAP_SCREEN_CAPTURE): attach_video_sender or set_video_device
 * with it shares a screen instead of the camera, on the same sender (no
 * renegotiation), and the preview stream shows the screen
 * (videoChannel direction preview, a stream of its own). The user picks the
 * screen or window (Linux: xdg-desktop-portal ScreenCast, frames over
 * PipeWire; libdbus-1 and libpipewire-0.3 are loaded when first asked for,
 * so a system without them links and answers `error op <op> fatal 0`).
 * set_video_device with a camera id goes back to the camera; with the video
 * off (tacky_media_set_video_enabled 0) the screen is let go at once and
 * the camera opened only when it is on. One screen for
 * the process, shared by every sender on it, as the camera is. */
#define TACKY_MEDIA_SCREEN_DEVICE "screen"

/* The shared screen on a sender of its own (ABI 1.10, with
 * TACKY_MEDIA_CAP_SCREEN_TRACK): a second, send-only video track named
 * `track` on the pc, beside the one tacky_media_add_track made for the
 * camera or with none, before the pc's first offer or while it is up; it is
 * in the pc's next offer (tacky_media_set_local_description, type offer) as
 * a line of its own, its msid's track id `track`, one layer whatever
 * tacky_media_set_video_layers said. It sends nothing until
 * tacky_media_attach_video_sender names it with TACKY_MEDIA_SCREEN_DEVICE
 * (the only device it takes): the user's pick then, the screen's preview
 * stream as videoChannel direction preview with this track's name, and the
 * camera's sender, device and preview untouched; tacky_media_set_video_enabled
 * and tacky_media_set_video_device stay the camera's sender's. A screen that
 * cannot be captured, and one that ends by itself, are deviceLost kind
 * camera id TACKY_MEDIA_SCREEN_DEVICE on the pc: the track sends nothing more
 * and the caller removes it. One screen track per pc, and not while the
 * camera's sender is on the screen (tacky_media_set_video_device):
 * TACKY_MEDIA_E_STATE; TACKY_MEDIA_E_EXISTS for a track name the pc has. The
 * frame transform and the codec preference of the pc apply to it. An
 * optional symbol outside the ABI's table, as tacky_media_set_screen_parent:
 * libtackymedia_webrtc has it, libtackymedia (one video sender, no
 * renegotiation) does not. */
TACKY_MEDIA_API int tacky_media_add_screen_track(tacky_media_pc *pc, const char *track);

/* Take the screen track tacky_media_add_screen_track made off the pc (ABI
 * 1.10): its capture is let go at once (the portal session ends unless
 * another pc shares the same screen), its sender leaves the pc and its line
 * is inactive in the pc's next offer, which the caller asks for; a later
 * tacky_media_add_screen_track is a new line. The camera's sender goes on
 * as it was. Also the video track tacky_media_add_track made on a line of
 * the pc's own (not one answering the peer's offer), for a camera added to
 * a pc that is up and not wanted after all: its camera is let go (closed
 * unless a preview or another pc holds it), its sender leaves the same way,
 * and a later tacky_media_add_track of that name is a new track and a new
 * line. TACKY_MEDIA_E_INVALID for any other track: audio tracks, and a
 * video track on the peer's line, stay for the pc's life. An optional
 * symbol, as tacky_media_add_screen_track. */
TACKY_MEDIA_API int tacky_media_remove_track(tacky_media_pc *pc, const char *track);

/* The picture of the pc's screen track (tacky_media_add_screen_track) sent, or
 * black frames in its place while the capture is kept (ABI 1.11): what a call
 * on hold needs, tacky_media_set_video_enabled being the camera's sender's.
 * Kept for a capture attached later. TACKY_MEDIA_E_INVALID on a pc with no
 * screen track. An optional symbol, as tacky_media_add_screen_track. */
TACKY_MEDIA_API int tacky_media_set_screen_enabled(tacky_media_pc *pc, int on);

/* Whether the next video tracks tacky_media_add_track adds to the pc go on a
 * line of their own (ABI 1.11): 1 so, 0 (the default) as the engine does,
 * which puts a new track on a line of its kind that never sent, one that
 * only brings the peer's video among them. What a call needs whose peer
 * shares its screen on such a line. An optional symbol, as
 * tacky_media_set_video_layers. */
TACKY_MEDIA_API int tacky_media_set_own_line(tacky_media_pc *pc, int on);

/* The window the screen picker comes up over (libtacky 1.3.0): the handle
 * xdg-desktop-portal's ScreenCast.Start takes as parent_window,
 * `wayland:<xdg-foreign handle>` or `x11:<XID in hex>`, printable ASCII of
 * at most 256 bytes; NULL or "" for none (the picker then comes up on its
 * own, wherever the desktop puts it). Kept for the next screen the process
 * asks for. TACKY_MEDIA_E_INVALID for another form. An optional symbol
 * outside the ABI's table: libtackymedia_webrtc has it, libtackymedia does
 * not, so a caller resolves it by name (dlsym) and goes on without. */
TACKY_MEDIA_API int tacky_media_set_screen_parent(tacky_media_pc *pc, const char *parent_window);

/* Restart ICE on a pc that is up (libtacky 1.3.0): the next offer the pc
 * makes (tacky_media_set_local_description, type offer) is under new ICE
 * credentials, gathers again, and connects anew once the peer's answer
 * with its own new ones is set (RFC 8445 §9, JSEP's restartIce). For a
 * caller whose media path broke: the peer follows a restart only with the
 * ICE_RESTART capability. An optional symbol outside the ABI's table, as
 * tacky_media_set_screen_parent: libtackymedia_webrtc has it, libtackymedia
 * (libjuice has no ICE restart) does not, so a caller resolves it by name
 * and goes on without. TACKY_MEDIA_E_CLOSED for a closed pc. */
TACKY_MEDIA_API int tacky_media_restart_ice(tacky_media_pc *pc);

/* Publish a track of ours anew on a pc that is up (libtacky 1.5.0): the
 * same track, device and state on a line of its own under new SSRCs in the
 * pc's next offer, the line it had going inactive. For an SFU that took the
 * track down and lets it in again: it knows a track by its SSRCs, and a
 * line that sent once keeps those for good. An optional symbol outside the
 * ABI's table, as tacky_media_set_screen_parent: libtackymedia_webrtc has
 * it, libtackymedia (no renegotiation) does not. TACKY_MEDIA_E_INVALID for
 * a track that is not there. */
TACKY_MEDIA_API int tacky_media_republish_track(tacky_media_pc *pc, const char *track);

/* Simulcast (ABI 1.8, TACKY_MEDIA_CAP_SIMULCAST): the video track the next
 * tacky_media_add_track makes on this pc is sent as `layers` layers, 2 or
 * 3, lowest first: rids "q", "h" (and "f"), each half the width and height
 * of the next, the last the source's own size; the offer names them (a=rid,
 * a=simulcast:send), for an SFU that forwards each subscriber one layer. 1:
 * one layer, the default, as before. Read when the track is added: said
 * before each add_track it is meant for (a camera with layers, a shared
 * screen with one). A track answering a remote offer's line has one layer.
 * TACKY_MEDIA_E_INVALID below 1 or above 3. An optional symbol outside the
 * ABI's table, as tacky_media_set_screen_parent: libtackymedia_webrtc has
 * it, libtackymedia does not. */
TACKY_MEDIA_API int tacky_media_set_video_layers(tacky_media_pc *pc, int layers);

/* RTP -> VP8 -> I420 into a frame stream (attachVideoReceiver):
 * videoChannel direction incoming, with the line's mid. One per pc; with
 * TACKY_MEDIA_CAP_MULTI_RECEIVE (ABI 1.6) one per remote video track, each
 * its own stream, and a track attached again is a no-op. Errors as the
 * sender's. */
TACKY_MEDIA_API int tacky_media_attach_video_receiver(tacky_media_pc *pc, const char *track);

/* Our video off or on (setVideoEnabled), 1 before the first call; said before
 * tacky_media_attach_video_sender it holds for that sender. No renegotiation
 * either way.
 *   0: the pc lets its camera go. The device closes unless another pc or a
 * preview holds it (libtackymedia_webrtc: just after the call returns), and
 * the pc's preview is over: its stream ends with the device (libtackymedia:
 * at once, each pc having one of its own) and its readers see the end; no
 * event says so, the caller asked for it. Nothing of the camera's is sent on:
 * libtackymedia_webrtc sends a few black frames a second in its place,
 * libtackymedia nothing. A shared screen in the camera's place
 * (TACKY_MEDIA_SCREEN_DEVICE) goes on being captured, sent as black.
 *   1: the camera the pc had, or the one tacky_media_set_video_device named
 * meanwhile, is opened again and sent from a keyframe on, with a new
 * videoChannel direction preview. One that will not open is as
 * tacky_media_set_video_device has it: deviceFallback, or none at all
 * `error op setVideoDevice fatal 0`; the pc goes on, and the next 0 then 1
 * tries again.
 * Without a sender only kept for one. */
TACKY_MEDIA_API int tacky_media_set_video_enabled(tacky_media_pc *pc, int on);

/* Swap the sender's camera (setVideoDevice). One that will not open is
 * deviceFallback kind camera: the default opens instead, or failing that the
 * camera it had; none at all is `error op setVideoDevice fatal 0`. With the
 * video off it is only noted, and opened when the video is on. A no-op
 * without a sender. */
TACKY_MEDIA_API int tacky_media_set_video_device(tacky_media_pc *pc, const char *id);

/* The self-view with no pc (openPreview / closePreview), for a backend
 * declaring TACKY_MEDIA_CAP_PREVIEW: `name` shares the pc namespace and its events
 * (videoChannel direction preview, deviceFallback kind camera,
 * `error op openPreview fatal 1`) carry it as `pc`, with peer NULL and
 * pc_user `user`. libtackymedia: TACKY_MEDIA_E_UNSUPPORTED (its senders share one camera,
 * but a preview with no pc is not there yet). */
TACKY_MEDIA_API int tacky_media_open_preview(tacky_media_backend *b, const char *name,
                                 const char *device_id, void *user);
TACKY_MEDIA_API int tacky_media_close_preview(tacky_media_backend *b, const char *name);

/* ------------------------------------------------------------------ */
/* Devices (process-global, not tied to a pc)                           */
/* ------------------------------------------------------------------ */

typedef struct {
    tacky_media_device_kind kind;   /* CAPTURE, PLAYBACK or CAMERA       */
    const char *id;           /* opaque; pass back as a device id  */
    const char *name;         /* for people                        */
    int         is_default;   /* audio: the system's default       */
    int         facing;       /* cameras: 0 unknown, 1 front, 2 back */
} tacky_media_device;

/* The capture devices then the playback devices the audio engine sees
 * (enumerateAudioDevices), and the cameras (enumerateCameras). One
 * allocation each: tacky_media_free. No device is success with *count 0.
 * TACKY_MEDIA_E_FAILURE when the engine cannot enumerate. */
TACKY_MEDIA_API int tacky_media_enumerate_audio_devices(tacky_media_backend *b, tacky_media_device **out, size_t *count);
TACKY_MEDIA_API int tacky_media_enumerate_cameras(tacky_media_backend *b, tacky_media_device **out, size_t *count);

/* ------------------------------------------------------------------ */
/* Encoded frames (ABI 1.6)                                             */
/* ------------------------------------------------------------------ */

/* The codec of an encoded frame. */
typedef enum {
    TACKY_MEDIA_CODEC_UNKNOWN = 0, TACKY_MEDIA_CODEC_OPUS, TACKY_MEDIA_CODEC_VP8,
    TACKY_MEDIA_CODEC_VP9, TACKY_MEDIA_CODEC_H264, TACKY_MEDIA_CODEC_AV1
} tacky_media_codec;

/* Which way a frame goes through a transform. */
typedef enum { TACKY_MEDIA_FRAME_SEND = 0, TACKY_MEDIA_FRAME_RECV = 1 } tacky_media_frame_direction;

/* One encoded frame handed to a transform. `in` is the frame as the encoder
 * made it (send) or as it was reassembled from the peer's packets (receive);
 * a transform that changes it writes the new frame to `out` (out_cap bytes,
 * at least in_len + 64) and its length to out_len. Valid during the call
 * only. */
#define TACKY_MEDIA_FRAME_ABI 1
#define TACKY_MEDIA_FRAME_SLACK 64
/* The frame and the transform's type are guarded by
 * TACKY_MEDIA_FRAME_TRANSFORM_ABI: a frame cipher's header that repeats them
 * (tacky_livekit.h) uses the same guard, so both headers meet in one
 * translation unit. */
#ifndef TACKY_MEDIA_FRAME_TRANSFORM_ABI
#define TACKY_MEDIA_FRAME_TRANSFORM_ABI 1
typedef struct tacky_media_frame {
    uint32_t       abi;            /* TACKY_MEDIA_FRAME_ABI                    */
    int            kind;           /* TACKY_MEDIA_AUDIO or TACKY_MEDIA_VIDEO   */
    int            codec;          /* tacky_media_codec                        */
    int            keyframe;       /* video: 1 for a key frame; audio: 0       */
    uint32_t       ssrc;
    uint32_t       rtp_timestamp;
    const uint8_t *in;
    size_t         in_len;
    uint8_t       *out;
    size_t         out_cap;
    size_t         out_len;
} tacky_media_frame;

/* A frame transform: 0 sends (or decodes) `out`, out_len bytes of it; 1
 * passes `in` on unchanged; < 0 drops the frame. `direction` is a
 * tacky_media_frame_direction; `track` names the track the frame is on: the
 * caller's name for one of ours (send), the backend's, as the `track` event
 * gave it, for the peer's (receive). It runs on a media thread, once per
 * encoded frame of every track of the pc, sending before packetisation and
 * receiving before the decoder; it must not block and must not call
 * tacky-media. An out_len past out_cap drops the frame. */
typedef int (*tacky_media_frame_transform_fn)(void *ctx, int direction, const char *track,
                                               tacky_media_frame *frame);
#endif

/* Put every encoded frame of the pc, both ways, through `fn` (with `ctx`
 * its first argument), from now on; NULL fn: none any more. Once it
 * returns, the transform it replaced is not running and is never called
 * again, so the caller may free that ctx; tacky_media_close_peer is the
 * same. The function is another native library's (a frame cipher, say):
 * tacky-media knows only this signature. With TACKY_MEDIA_CAP_FRAME_TRANSFORM;
 * TACKY_MEDIA_E_UNSUPPORTED without. */
TACKY_MEDIA_API int tacky_media_set_frame_transform(tacky_media_pc *pc,
                                                    tacky_media_frame_transform_fn fn, void *ctx);

/* The codecs of `kind` this pc offers or answers first, in that order
 * (lower-case names from tacky_media_codecs), the rest after them in the
 * backend's order; names the backend does not have are skipped, and count 0
 * restores its order. For the transceivers the pc has and the ones it gets
 * later, from the next offer or answer on (a line already negotiated keeps
 * the order it was negotiated with, as JSEP has it). TACKY_MEDIA_E_UNSUPPORTED from a
 * backend with one codec per kind (libtackymedia). */
TACKY_MEDIA_API int tacky_media_set_codec_preference(tacky_media_pc *pc, tacky_media_media_kind kind,
                                                     const char *const *names, size_t count);

/* ------------------------------------------------------------------ */
/* Stats                                                                */
/* ------------------------------------------------------------------ */

/* One pc now. `size` as for tacky_media_status_get. A counter a backend does not
 * keep is -1: libtackymedia counts no RTP (rtc-ma and rtc-mv send and receive it
 * below libdatachannel's media handlers). */
typedef struct {
    tacky_media_connection_state connection_state;
    tacky_media_gathering_state  gathering_state;
    tacky_media_signaling_state  signaling_state;
    char    local_candidate[256];   /* the selected pair, "" until connected */
    char    remote_candidate[256];
    char    local_address[64];      /* host:port of the pair, "" until connected */
    char    remote_address[64];
    size_t  tracks;                 /* ours and the peer's */
    int     audio_capture;          /* 1 while that side is open and its device runs
                                       (0 while its device is lost, until a restart
                                       or tacky_media_set_audio_device brings it back) */
    int     audio_playback;
    int     video_sender;           /* 1 while the pc sends a camera or a screen: 0 with
                                       the video off (tacky_media_set_video_enabled) */
    int     video_receiver;
    int     data_open;              /* the data channel is open */
    size_t  buffered_amount;
    int64_t data_messages_sent, data_bytes_sent;
    int64_t data_messages_received, data_bytes_received;
    int64_t rtp_packets_sent, rtp_bytes_sent;
    int64_t rtp_packets_received, rtp_bytes_received;
    /* ABI 1.6: the audio level now, 0 (silence) to 1 (full scale), linear
     * as WebRTC's audioLevel: of our capture as this pc sends it, and the
     * loudest of the peer's audio tracks this pc receives; -1 when the
     * backend does not measure it (libtackymedia) or no audio flows. A
     * caller passing a 1.4 struct's size gets neither. */
    double  audio_level_sent;
    double  audio_level_received;
    /* ABI 1.7: what RTP's own reports say, -1 where the backend keeps none
     * (libtackymedia) or none has come yet. Packets lost: the peer's that
     * never arrived (packetsLost of every inbound stream, summed), and ours
     * the peer's receiver reports count lost. Jitter: the inbound audio's
     * interarrival jitter, the largest stream's. The round trip: the
     * selected candidate pair's (its STUN checks), else RTCP's. Video: the
     * frames encoded and decoded, and the peer's video as decoded now (0 x 0
     * and 0 fps while none is). A caller passing a 1.6 struct's size gets
     * none of them. */
    int64_t rtp_packets_lost;
    int64_t rtp_remote_packets_lost;
    double  jitter_ms;
    double  rtt_ms;
    int64_t video_frames_sent;
    int64_t video_frames_received;
    int     video_width_received;
    int     video_height_received;
    double  video_fps_received;
} tacky_media_stats;
TACKY_MEDIA_API int tacky_media_pc_stats(tacky_media_pc *pc, tacky_media_stats *out, size_t size);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_MEDIA_H */
