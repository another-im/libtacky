#ifndef RTCMA_INTERNAL_H
#define RTCMA_INTERNAL_H

#include "rtcma.h"  // IWYU pragma: keep
#include "speex/speex_jitter.h"

#include <opus/opus.h>
#include <pthread.h>
#include <rtc/rtc.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

/* -- Logging (rtcma_log.c) --------------------------------------------
 *
 * Internal counterpart to the public rtcmaInitLogger API. All adapter
 * code that previously wrote to stderr directly should go through this
 * with an appropriate level - the caller decides what to keep via
 * rtcmaInitLogger.
 *
 * The "rtcma: " prefix is added automatically; callers pass only the
 * message body and no trailing newline. */
void rtcma_log(rtcmaLogLevel level, const char *fmt, ...)
#if defined(__GNUC__) || defined(__clang__)
    __attribute__((format(printf, 2, 3)))
#endif
    ;

/* -- RTP demux (rtcma_track.c) ----------------------------------------
 *
 * Pure RFC 3550 / 8285 RTP header parser. Extracted from on_track_message
 * so it can be unit-tested without libdatachannel handles. libdatachannel
 * delivers every RTP packet on a given SSRC to the track callback - it
 * does NOT filter by payload type - so the m-line's other PTs (CN=13,
 * telephone-event=110, RED=63, ...) reach us alongside opus(111). Without
 * a PT filter those non-opus payloads get pushed into the jitter ring
 * and fail opus_decode with OPUS_INVALID_PACKET. */

typedef enum {
    RTCMA_RTP_ACCEPT,     /* parse ok, PT matches expected_pt          */
    RTCMA_RTP_SKIP,       /* parse ok, PT does not match (CN/DTMF/RED) */
    RTCMA_RTP_MALFORMED,  /* truncated / wrong version / bad lengths   */
} RtcmaRtpParse;

/* msg/size: raw RTP packet from libdatachannel. expected_pt: the PT we
 * negotiated for this track (caller's t->payload_type). On ACCEPT,
 * *out_seq is the 16-bit seq, *out_timestamp the 32-bit RTP timestamp
 * (48 kHz sample units for opus), *out_payload points into msg at the
 * start of the codec payload, and *out_payload_len is its length with
 * any RTP padding stripped. Outputs are untouched on SKIP / MALFORMED. */
RtcmaRtpParse rtcma_parse_rtp(const uint8_t *msg, int size, int expected_pt,
                              uint16_t *out_seq,
                              uint32_t *out_timestamp,
                              const uint8_t **out_payload,
                              int *out_payload_len);

/* -- Device-id serialisation (rtcma_audio.c) --------------------------
 *
 * Exposed for unit testing. The C public API only ever exchanges
 * "backend:payload" strings; the union form (ma_device_id) stays
 * internal. Tests treat the union as an opaque byte buffer.
 *
 *   rtcma_internal_id_buffer_size()      -> sizeof(ma_device_id)
 *   rtcma_internal_backend_from_tag(s)   -> ma_backend enum int, or -1
 *   rtcma_internal_id_to_string(b, buf)  -> malloc'd ASCII or NULL
 *   rtcma_internal_id_from_string(s,b,b) -> 0 on success, -1 on reject
 */
size_t  rtcma_internal_id_buffer_size(void);
int     rtcma_internal_backend_from_tag(const char *tag);
char   *rtcma_internal_id_to_string(int backend, const void *id_buf);
int     rtcma_internal_id_from_string(const char *s, int backend,
                                      void *out_buf);

/* opus_decode at 48 kHz can return up to 120 ms per packet = 5760
 * samples per channel. Most WebRTC senders use 20 ms (960 samples)
 * but libwebrtc switches to 40/60 ms under bandwidth adaptation and
 * `opus_decode` returns OPUS_BUFFER_TOO_SMALL (-2) if the caller's
 * buffer can't hold the actual frame. Decoder-side buffers (here,
 * audio.c on_playback, and RtcmaPlayer.pb_leftover) must be sized to
 * RTCMA_DECODE_MAX_SAMPLES x channels. */
#define RTCMA_DECODE_MAX_SAMPLES 5760

/* -- Jitter buffer ----------------------------------------------------
 *
 * speexdsp's adaptive jitter buffer (src/speexdsp) behind a thin adapter.
 * It runs in RTP timestamp units, which for opus are 48 kHz samples, and
 * stores opaque payloads: the only codec-specific step is asking opus how
 * many samples a payload spans before handing it over.
 *
 * It picks its own play-out depth from the arrival timings it sees,
 * trading latency against the number of packets a given delay would
 * strand. Surplus depth is shed internally with no signal to the caller;
 * too little produces a stretch request.
 *
 * Producer is libdatachannel's worker thread inside on_track_message;
 * consumer is the audio device callback. speexdsp does no locking of its
 * own and a put can reset the whole buffer, so every entry point here
 * takes the lock.
 *
 * Payloads live in `pool` and are handed over by pointer. The destroy
 * callback is what selects that zero-copy mode; without one, speexdsp
 * calloc()s on every put and free()s on every get, and get runs on the
 * audio thread.
 *
 * A slot is owned by speexdsp from the put that hands it over until one
 * of three things gives it back: speexdsp drops the packet (the destroy
 * callback, slot_release, which clears the slot's `live` flag), get
 * returns it (the payload is copied out under the lock, the packet held
 * for the next pull into `held_buf`, and the slot freed at once), or put
 * finds speexdsp never stored it - a packet too late to play is refused
 * without a destroy call, the one path that drops a packet silently, and
 * the sweep after every put reclaims those. A put with no free slot is
 * refused and counted rather than overwriting a live one, and cannot
 * happen in practice: speexdsp holds at most SPEEX_JITTER_MAX_BUFFER_SIZE
 * packets (200, jitter.c) and the pool has one slot more. The round-robin
 * ring this replaced reused a slot after 64 further puts, so a backlog of
 * more than 64 packets released after a stall left the first ones pointing
 * at later packets' bytes. */

/* The largest Opus payload kept: libjuice reads no datagram longer than
 * 4096 bytes (its conn_* BUFFER_SIZE), so no RTP packet libdatachannel
 * hands over carries more. One MTU is 20 ms of Opus, but a peer may pack
 * 60 or 120 ms of high-rate frames into one packet (RFC 6716 3.2.5), which
 * at 1500 were dropped. */
#define RTCMA_JITTER_MAX_PAYLOAD 4096
#define RTCMA_JITTER_SLOTS       201    /* SPEEX_JITTER_MAX_BUFFER_SIZE + 1 */

typedef struct {
    bool     live;      /* handed to speexdsp and not yet given back */
    int      len;
    int      span;
    uint32_t ts;
    uint8_t  data[RTCMA_JITTER_MAX_PAYLOAD];
} RtcmaJitterSlot;

typedef enum {
    RTCMA_JITTER_SILENT,    /* nothing playable yet; caller fills silence  */
    RTCMA_JITTER_FRAME,     /* payload in out_buf; decode it               */
    RTCMA_JITTER_CONCEAL,   /* gap; conceal *out_span samples              */
    RTCMA_JITTER_STRETCH,   /* depth too low; conceal *out_span samples    */
} RtcmaJitterResult;

typedef struct {
    JitterBuffer    *jb;
    pthread_mutex_t  lock;
    int              frame_samples;  /* chunk we ask for on each get */

    RtcmaJitterSlot  pool[RTCMA_JITTER_SLOTS];
    int              next_slot;         /* where the free-slot search starts */

    /* Packet the buffer returned with a gap in front of it. The gap plays
     * first as a conceal; this plays on the pull after that. A copy, so
     * the slot it came in goes back to the pool at once. */
    bool             held;
    int              held_len;
    uint8_t          held_buf[RTCMA_JITTER_MAX_PAYLOAD];

    uint64_t         gets;              /* pulls so far, for periodic tracing */

    uint64_t         stat_put;
    uint64_t         stat_put_reject;   /* no span from opus, or oversized */
    uint64_t         stat_put_full;     /* no free slot: dropped, not overwritten */
    bool             logged_full;       /* that drop is logged once */
    uint64_t         stat_frame;
    uint64_t         stat_conceal;
    uint64_t         stat_conceal_fec;  /* conceals with a recovery source */
    uint64_t         stat_conceal_dry;  /* conceals with nothing buffered at
                                           all, so no successor can exist */
    uint64_t         stat_stretch;
} RtcmaJitter;

/* frame_samples is the nominal frame at the decoder's rate (960 for 20 ms
 * at 48 kHz). It seeds both the adjustment quantum and the concealment
 * granularity, so concealment spans come back as whole frames. Returns 0,
 * or -1 if speexdsp could not allocate. */
int  rtcma_jitter_init(RtcmaJitter *j, int frame_samples);
void rtcma_jitter_destroy(RtcmaJitter *j);

/* span is the packet's duration in the same units as timestamp. Returns
 * false if the payload is too large to store. Packets that are too late
 * to play are accepted here and dropped inside speexdsp, which still
 * counts their lateness towards the delay estimate. */
bool rtcma_jitter_put(RtcmaJitter *j, uint32_t timestamp, uint16_t seq,
                      const uint8_t *payload, int len, int span);

/* Produce one playback chunk. On FRAME, out_buf/out_len hold the payload
 * and *out_skip is how many leading samples of the decoded frame have
 * already been played and must be dropped. On CONCEAL and STRETCH,
 * *out_span is how many samples to conceal.
 *
 * On CONCEAL only, a non-zero *out_len means out_buf holds the packet that
 * comes immediately after the gap. That is not audio to play: opus carries
 * a copy of the previous frame inside the next packet, so the caller can
 * recover the gap from it instead of extrapolating. The packet stays
 * queued and a later call returns it as a FRAME.
 *
 * Advances the buffer's clock, so call it exactly once per playback
 * period. */
RtcmaJitterResult rtcma_jitter_get(RtcmaJitter *j, uint8_t *out_buf,
                                   int out_buf_cap, int *out_len,
                                   int *out_span, int *out_skip);

/* -- SDP probe (rtcma_sdp.c) ------------------------------------------
 * Pure SDP parser. Pulls the opus fmtp parameters tacky needs to honour
 * for inter-op with non-tacky XMPP/Jingle clients (gajim, Dino,
 * Conversations, ...). Exposed so it can be unit-tested without
 * libdatachannel handles.
 *
 * Defaults follow RFC 7587 sec.7: mono, no FEC, no DTX. Unspecified
 * rate/bitrate fields stay at 0 - callers treat zero as "no cap." */
typedef struct {
    int channels;            /* 1 or 2 - sprop-stereo=1 -> 2, else 1   */
    int useinbandfec;        /* fmtp useinbandfec=1                    */
    int usedtx;              /* fmtp usedtx=1                          */
    int cbr;                 /* fmtp cbr=1                             */
    int maxplaybackrate;     /* Hz, 0 = unspecified                    */
    int maxaveragebitrate;   /* bits/sec, 0 = unspecified              */
    int minptime;            /* ms, 0 = unspecified                    */
} RtcmaOpusParams;

void rtcma_opus_params_from_sdp(const char *sdp, int pt,
                                RtcmaOpusParams *out);

/* Legacy thin wrapper, retained because test_sdp_parse.c still
 * exercises the channels-only contract directly. */
int  rtcma_opus_channels_from_sdp(const char *sdp, int pt);

/* -- Per-track adapter (rtcma_track.c) --------------------------------
 *
 * One instance per attached track id. The Player owns the recv-side
 * adapter; the Capturer owns the send-side adapter. They are independent
 * even when bound to the same rtc_track_id - sendrecv tracks just have
 * one of each.
 *
 * Lifetime / threading:
 *  - rtcma_recv_track_attach installs rtcSetMessageCallback. After that,
 *    on_track_message fires on libdatachannel worker threads and pushes
 *    into the jitter ring.
 *  - rtcma_recv_track_pull_pcm is called from the audio data callback;
 *    it pulls one slot, opus-decodes, returns one 20 ms frame. Decode
 *    is driven by the audio device clock - do NOT call this on a timer.
 *  - rtcma_send_track_push_pcm is called from the audio data callback
 *    once a full 20 ms accumulator is ready; it opus-encodes and calls
 *    rtcSendMessage. enc_lock serialises multiple senders in case a
 *    future API exposes external PCM push.
 *  - detach calls rtcSetMessageCallback(id, NULL) which blocks until any
 *    in-flight on_track_message returns (libdatachannel's
 *    synchronized_callback mutex). So tearing down jitter / decoder /
 *    encoder immediately after detach is safe.
 */

typedef struct {
    int              rtc_track_id;    /* -1 when not attached */
    int              payload_type;
    int              channels;

    OpusDecoder     *dec;
    RtcmaJitter      jitter;

    /* Samples of a conceal or stretch span still to be played out. One
     * decode produces at most RTCMA_DECODE_MAX_SAMPLES, and the jitter
     * buffer's clock has already counted the whole span, so the rest is
     * served on the following pulls without asking the buffer again. */
    int              pending_conceal;
    /* The payload rtcma_recv_track_pull_pcm takes off the buffer: here,
     * not on the audio thread's stack. */
    uint8_t          opus_buf[RTCMA_JITTER_MAX_PAYLOAD];
    /* The decode-failure log's throttle (rtcma_track.c): failures since
     * attach, those not logged since the last line, and when that line
     * was. Audio thread only. */
    uint64_t         decode_fail;
    uint64_t         decode_fail_held;
    int64_t          decode_fail_log_ns;
} RtcmaRecvTrack;

/* A peer's packet whose TOC parses but whose body does not decode fails
 * on every pull, 50 times a second: the first RTCMA_DECODE_FAIL_BURST
 * failures are logged, then at most one line a second, saying how many
 * went unlogged. */
#define RTCMA_DECODE_FAIL_BURST 4

typedef struct {
    int              rtc_track_id;    /* -1 when not attached */
    int              payload_type;
    int              channels;

    /* SSRC, RTP sequence number, and RTP timestamp for the *next*
     * outgoing packet. We build the 12-byte RFC 3550 header ourselves
     * in rtcma_send_track_push_pcm and ship it via rtcSendMessage with
     * NO media handler installed on the track, so libdatachannel's
     * transport path SRTP-encrypts our bytes verbatim - sidestepping
     * libdatachannel's OpusRtpPacketizer entirely.
     *
     * Why bypass: the C API for rtcSetOpusPacketizer has no MID/extmap
     * setter and the packetizer hard-codes marker=1 on every audio
     * packet (it computes mark = i == payloads.size()-1 and Opus is
     * always a single payload). Libwebrtc-based receivers drop streams
     * whose RTP shape doesn't match what the negotiated extmaps and
     * audio profile imply.
     *
     * Initial seq and timestamp are randomised per RFC 3550 sec.5.1; both
     * advance by exactly one frame on every successful send. */
    uint32_t         ssrc;
    uint16_t         next_seq;
    uint32_t         next_timestamp;

    OpusEncoder     *enc;
    pthread_mutex_t  enc_lock;        /* serialises encode + rtcSendMessage */

    /* Send-path diagnostic counters. Log first N attempts, transitions
     * between rc=fail and rc=ok, and an aggregate count on detach so a
     * silent send-side failure (closed track, missing transport, malformed
     * packet rejected by packetizer) is visible. */
    _Atomic int      diag_send_logged;     /* # of calls already verbose-logged */
    _Atomic uint64_t diag_send_ok;         /* rtcSendMessage rc >= 0           */
    _Atomic uint64_t diag_send_fail;       /* rtcSendMessage rc <  0           */
    _Atomic int      diag_last_rc;         /* last seen rc (for change-detect) */
} RtcmaSendTrack;

/* Receive: resolve PT + channels (config override or SDP probe),
 * create decoder, install rtcSetMessageCallback + RTCP receiving
 * session, store track id. channels_override / pt_override of 0 means
 * "probe SDP." Returns 0 on success; -1 on probe failure, decoder
 * failure, or libdatachannel error. On failure the recv track is left
 * unattached and the libdatachannel callback slot is untouched. */
int  rtcma_recv_track_attach(RtcmaRecvTrack *t, int rtc_track_id,
                             int channels_override, int pt_override);
void rtcma_recv_track_detach(RtcmaRecvTrack *t);

/* Pull one chunk of PCM. Returns 0 (caller fills silence) while the
 * jitter buffer has nothing to play yet; otherwise the per-channel sample
 * count decoded, whether from a real packet or concealment (typically 960
 * for 20 ms, up to RTCMA_DECODE_MAX_SAMPLES when the peer sends
 * 40/60/120 ms); -1 on decode error. pcm capacity must be at least
 * RTCMA_DECODE_MAX_SAMPLES * channels int16. */
int  rtcma_recv_track_pull_pcm(RtcmaRecvTrack *t, int16_t *pcm,
                               size_t pcm_capacity_samples);

/* Conceal `span` samples: as much of it as one decode can produce now,
 * rounded down to opus's 2.5 ms grid, the rest left in pending_conceal
 * for the pulls that follow. fec/fec_len, if any, is the packet after the
 * gap, whose redundant copy of the lost frame is decoded instead of an
 * extrapolation when it covers exactly what is concealed now. Returns the
 * per-channel sample count produced, 0 when there was less than 2.5 ms
 * to conceal, -1 on a decode error. pull_pcm's conceal path; exposed for
 * its test. */
int  rtcma_recv_track_conceal(RtcmaRecvTrack *t, int span,
                              const uint8_t *fec, int fec_len, int16_t *pcm);

/* Send: resolve PT + channels (config override or SDP probe), apply
 * encoder ctls from SDP fmtp (useinbandfec, usedtx, cbr,
 * maxaveragebitrate, maxplaybackrate), store track id. channels / pt of
 * 0 means "probe SDP." Mirrors rtcma_recv_track_attach. Does NOT
 * install any libdatachannel callback. Returns 0 / -1. */
int  rtcma_send_track_attach(RtcmaSendTrack *t, int rtc_track_id,
                             int channels_override, int pt_override);
void rtcma_send_track_detach(RtcmaSendTrack *t);

/* Encode one 20 ms frame and rtcSendMessage it. samples_per_channel
 * MUST equal RTCMA_FRAME_SAMPLES. Returns 0 / -1. */
int  rtcma_send_track_push_pcm(RtcmaSendTrack *t, const int16_t *pcm,
                               size_t samples_per_channel);

/* -- Test-only seams ---------------------------------------------------
 *
 * rtcma_testnull, the variant only the headless tests link (CMakeLists.txt,
 * RTC_MA_TEST_NULL_BACKEND), lets a test make the calls below fail that a
 * working machine never fails -- a device that will not start, a context
 * or a device list miniaudio cannot produce, an allocation in opus or
 * speexdsp, libdatachannel refusing a callback -- so the cleanup each
 * failure takes is run rather than trusted, and lets it pick the null
 * device's period, which is otherwise a fixed 10 ms. Everywhere else
 * RTCMA_FAULT() is the constant 0 and the period is miniaudio's choice:
 * nothing shipped has either. */
enum {
    RTCMA_FAULT_CONTEXT_INIT = 1u << 0,  /* ma_context_init               */
    RTCMA_FAULT_GET_DEVICES  = 1u << 1,  /* ma_context_get_devices        */
    RTCMA_FAULT_DEVICE_ID    = 1u << 2,  /* serialising an enumerated id  */
    RTCMA_FAULT_DEVICE_START = 1u << 3,  /* ma_device_start               */
    RTCMA_FAULT_OPUS_CREATE  = 1u << 4,  /* opus_{en,de}coder_create      */
    RTCMA_FAULT_JITTER_INIT  = 1u << 5,  /* jitter_buffer_init            */
    RTCMA_FAULT_SET_CALLBACK = 1u << 6,  /* rtcSetMessageCallback         */
    RTCMA_FAULT_OPUS_ENCODE  = 1u << 7,  /* opus_encode                   */
    RTCMA_FAULT_DEVICE_STALL = 1u << 8,  /* the data callbacks do nothing,
                                            as under a killed pulse stream */
    RTCMA_FAULT_NOTIFY       = 1u << 9,  /* miniaudio's notifications are
                                            not heard, as on a backend that
                                            posts none for a lost device  */
    RTCMA_FAULT_WATCH_THREAD = 1u << 10, /* the watchdog will not start    */
};
#ifdef RTC_MA_TEST_NULL_BACKEND
extern _Atomic unsigned rtcma_test_faults;        /* RTCMA_FAULT_* bits armed */
extern _Atomic unsigned rtcma_test_period_frames; /* 0: miniaudio's default */
extern _Atomic unsigned rtcma_test_stall_ms;      /* 0: RTCMA_DEVICE_STALL_MS */
#define RTCMA_FAULT(f) ((atomic_load(&rtcma_test_faults) & (f)) != 0)

/* What miniaudio does when a device goes away, which the null device
 * never does: a notification of one of the types below posted as from
 * the device's thread (RTCMA_TEST_NOTIFY_*, miniaudio's
 * ma_device_notification_type values), and the device stopped behind the
 * handle's back (ma_device_stop, which on the null backend posts its own
 * `stopped` notification from the device's thread). */
enum {
    RTCMA_TEST_NOTIFY_STARTED = 0, RTCMA_TEST_NOTIFY_STOPPED, RTCMA_TEST_NOTIFY_REROUTED,
    RTCMA_TEST_NOTIFY_INTERRUPTION_BEGAN, RTCMA_TEST_NOTIFY_INTERRUPTION_ENDED,
    RTCMA_TEST_NOTIFY_UNLOCKED
};
void rtcma_test_player_notify(RtcmaPlayer *p, int type);
void rtcma_test_capturer_notify(RtcmaCapturer *c, int type);
void rtcma_test_player_stop_device(RtcmaPlayer *p);
void rtcma_test_capturer_stop_device(RtcmaCapturer *c);
#else
#define RTCMA_FAULT(f) 0
#endif

#endif /* RTCMA_INTERNAL_H */
