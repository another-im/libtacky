/*
 * tacky_livekit.h - C ABI of a LiveKit client: LiveKit signalling, LiveKit
 * frame end-to-end encryption, and the outbound key policy.
 *
 * A call on a LiveKit SFU -- a Matrix call (MatrixRTC, MSC4143), a MUX
 * voice channel -- runs its media through one WebSocket and two
 * PeerConnections per participant. This library is the part of a
 * participant's device that is binary, hot or rule-heavy, and does no I/O:
 * no socket, no clock, no thread.
 *
 *   - The session (tacky_livekit_session_*): LiveKit's signalling,
 *     protocol 17, as a state machine. The caller opens the WebSocket at
 *     the URL it is given, feeds every binary frame it receives, sends every
 *     frame it is handed, and acts on every event. SDP is the media
 *     engine's; the session carries it in LiveKit's order.
 *   - The cryptor (tacky_livekit_cryptor_*): every key of a call, ours and
 *     each remote participant's, in LiveKit's frame format (the
 *     client-sdk-js e2ee worker Element Call runs): AES-GCM under an HKDF
 *     key per participant and key index, the codec's header bytes in clear,
 *     the IV and key index in a trailer, a ratchet window, the frames the
 *     SFU injects. The media engine calls tacky_livekit_frame_transform
 *     per frame, native to native.
 *   - The policy (tacky_livekit_policy_*): when to make, send and start
 *     using our own key (matrix-js-sdk's RTCEncryptionManager), as actions
 *     the caller carries out: 32 random bytes into the cryptor, the key to
 *     the member devices (MatrixRTC: over Olm), the cryptor switched to an
 *     index.
 *
 * Nothing of the protocol that hands out the token is here: Matrix's
 * membership JSON, to-device keys and Olm, a focus's choice, a MUX
 * channel's IQs and every token are the caller's.
 *
 * Conventions, tacky_omemo.h's, for every function below:
 *   - Bytes are passed as a pointer and a length. A NULL pointer with a
 *     length of 0 is the empty string; a NULL pointer with a length above 0
 *     is TACKY_LIVEKIT_E_NULL.
 *   - Text is NUL-terminated UTF-8 in; out, a URL is its bytes with no NUL.
 *     Text that is not UTF-8 is TACKY_LIVEKIT_E_ENCODING.
 *   - Results of a length only the call knows take `out`, its capacity
 *     `out_cap` and a `size_t *out_len`. The length is stored in `*out_len`
 *     on success, and on TACKY_LIVEKIT_E_LENGTH from a too small `out_cap`
 *     too, with nothing written to `out`. `out_cap` 0 (and `out` NULL) asks
 *     for the size. A refused next_event, next_frame or next_action keeps
 *     its record for the next call; a refused connect_url changes nothing.
 *   - Statuses are 0 for success, 1 where a function says so, or a negative
 *     TACKY_LIVEKIT_E_* code.
 *   - An output buffer must not overlap an input.
 *   - Handles come from a _new and go to the matching _free, which ignores
 *     NULL. A session or policy handle is used by one thread at a time. A
 *     cryptor handle may be used from any thread while a media engine calls
 *     tacky_livekit_frame_transform on its own: the cryptor is locked for
 *     each call. No function keeps a pointer past its return but a
 *     transform context, which is a counted reference of its own.
 *   - Keys and key material live in the library only, wiped when replaced
 *     and when the last reference to the cryptor goes.
 *
 * Records. Events and actions come out as records: one value in a small
 * self-describing format a binding turns into its own values without
 * knowing each event. A value is a tag byte and its payload:
 *     's' u32 length, UTF-8 bytes        text
 *     'b' u32 length, bytes              bytes
 *     'i' 8 bytes                        a signed 64-bit integer
 *     'l' u32 count, values              a list
 *     'd' u32 count, (u32 length, UTF-8 key, value) pairs   a dictionary
 * every u32 and the integer little-endian. A record is a dictionary whose
 * "type" names it; booleans are the integers 0 and 1.
 */
#ifndef TACKY_LIVEKIT_H
#define TACKY_LIVEKIT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A frame call left the frame as it was (an empty frame): use the input. */
#define TACKY_LIVEKIT_PASS          (1)
/* The operating system gave no random bytes. */
#define TACKY_LIVEKIT_E_RANDOM      (-1)
/* Bytes or text that are not what they claim to be: a WebSocket frame that
 * is not LiveKit's protobuf, a URL the session cannot use, an empty token,
 * a frame too short for its codec's header and the trailer, a trailer that
 * names another IV length, a frame with the SFU's trailer that is not one
 * of its placeholders, text that is not UTF-8. */
#define TACKY_LIVEKIT_E_ENCODING    (-2)
/* A frame did not decrypt under any key the ring holds or ratchets to. */
#define TACKY_LIVEKIT_E_CRYPTO      (-3)
/* The state does not allow the call: a session not connected, or closed; a
 * resume with no session to resume; no key to send with, or at the index
 * a frame names; an index marked invalid; a participant with no keys; a
 * track not bound; a policy with no key yet. */
#define TACKY_LIVEKIT_E_STATE       (-4)
/* A NULL pointer where a handle, a string or a place for a result was
 * expected. */
#define TACKY_LIVEKIT_E_NULL        (-5)
/* An `out_cap` too small for the result. */
#define TACKY_LIVEKIT_E_LENGTH      (-6)
/* An internal failure (a Rust panic, caught before it reaches the caller). */
#define TACKY_LIVEKIT_E_INTERNAL    (-7)
/* A parameter out of range: a ring size, key size or salt; a key index
 * beyond the ring; key material empty or over 256 bytes; an empty
 * participant or track; a codec number not below; a repeated pending cid;
 * a negative delay. */
#define TACKY_LIVEKIT_E_ARGUMENT    (-8)
/* A codec the frame encryption does not support (AV1, as LiveKit's SDK). */
#define TACKY_LIVEKIT_E_UNSUPPORTED (-9)

/* Codecs, as tacky-media's frame transform hook numbers them
 * (TACKY_MEDIA_CODEC_*, ABI 1.6); H.265 after them. */
#define TACKY_LIVEKIT_CODEC_OPUS 1
#define TACKY_LIVEKIT_CODEC_VP8  2
#define TACKY_LIVEKIT_CODEC_VP9  3
#define TACKY_LIVEKIT_CODEC_H264 4
#define TACKY_LIVEKIT_CODEC_AV1  5
#define TACKY_LIVEKIT_CODEC_H265 6

/* ---- the session --------------------------------------------------------
 *
 * Events (tacky_livekit_session_next_event), by "type", with their keys:
 *   Joined       sid identity room room_sid server_version participants
 *                ice_servers subscriber_primary sif_trailer(bytes)
 *                codecs(list of MIME types) ping_interval_ms ping_timeout_ms
 *   SubscriberOffer  sdp id mids    the server offers the subscriber
 *                                   connection (mids: mid -> track sid)
 *   PublisherAnswer  sdp id mids    the server answers our publisher offer
 *   Trickle      target(0 publisher, 1 subscriber) candidate(JSON) final
 *   TrackPublished    cid track     one of ours is published
 *   TrackUnpublished  cid sid               the server took our track down (the
 *                                           permission to publish it withdrawn);
 *                                           cid "" for none of ours
 *   TrackRefused      cid reason    the server publishes one of ours not, for
 *                                   another reason than our permission:
 *                                   LIMIT_EXCEEDED, UNSUPPORTED_TYPE or
 *                                   RequestResponse.Reason's number
 *   TrackSubscribed   sid
 *   ParticipantUpdate participants  joined, changed or left
 *   Mute         sid muted          the server mutes one of ours
 *   Leave        reason action(DISCONNECT|RESUME|RECONNECT) can_reconnect
 *   Reconnected  ice_servers        a resume worked
 *   RefreshToken jwt                the token for the next reconnect
 *   Pong         rtt_ms
 *   Speakers     speakers: {sid level(per mille) active}...
 *   Quality      quality: {sid quality score(per mille)}...
 *   Timeout                         no pong for the ping timeout
 * A participant is {sid identity name state(JOINING|JOINED|ACTIVE|
 * DISCONNECTED) kind metadata publisher tracks}; a track {sid
 * kind(audio|video) name muted source mime mid width height encrypted}; an
 * ICE server {urls username credential}.
 *
 * The order LiveKit wants: after Joined the server offers the subscriber
 * connection, the caller answers and trickles. To publish: add_track for
 * each track, then the publisher offer, which the session holds until
 * every pending add_track is published. tick sends the pings. A resume
 * (leave with action resume, or a dropped socket): connect_url with resume
 * 1, feed the reconnect response, and once the connections are up again
 * sync_state; action reconnect is a full join (connect_url with resume 0). */
typedef struct tacky_livekit_session tacky_livekit_session_t;

/* A session that has not connected. `sdk` and `version` are what the URL
 * says of the client (NULL: "tacky" and the library's version);
 * `auto_subscribe` non-zero subscribes to every track as it is published. */
int tacky_livekit_session_new(const char *sdk, const char *version, int auto_subscribe,
                                tacky_livekit_session_t **out);
void tacky_livekit_session_free(tacky_livekit_session_t *session);

/* The WebSocket URL to open: `base` the SFU's URL (wss://, ws://, or https://
 * and http://, which become wss:// and ws://; no query or fragment), `jwt`
 * the access token. `resume` non-zero for a resume of the session joined
 * before (its sid in the URL; E_STATE when it never joined); zero starts
 * the session afresh, whatever it held. Frames queued and not sent are
 * dropped either way. Whether ws:// or a host is acceptable is the caller's
 * policy. */
int tacky_livekit_session_connect_url(tacky_livekit_session_t *session, const char *base, const char *jwt,
                                        int resume, char *out, size_t out_cap, size_t *out_len);
/* One binary WebSocket frame from the server, received at `now_ms` (any
 * monotonic clock in milliseconds, the same for tick). A frame that does not
 * parse is E_ENCODING and changes nothing; before connect_url or after the
 * end, E_STATE. */
int tacky_livekit_session_feed(tacky_livekit_session_t *session, const uint8_t *data, size_t len,
                                 int64_t now_ms);
/* The next event as a record: 1, or 0 when there is none (`*out_len` 0). */
int tacky_livekit_session_next_event(tacky_livekit_session_t *session, uint8_t *out, size_t out_cap,
                                       size_t *out_len);
/* The next frame to send (binary): 1, or 0 when there is none. */
int tacky_livekit_session_next_frame(tacky_livekit_session_t *session, uint8_t *out, size_t out_cap,
                                       size_t *out_len);
/* A track we will publish: `cid` our id for it until TrackPublished names
 * its sid, `video` non-zero for video (one layer of width x height,
 * no simulcast), `source` LiveKit's TrackSource (camera 1, microphone 2,
 * screen 3, screen audio 4), `stereo` and `disable_dtx` for audio,
 * `encrypted` non-zero for GCM, this library's frame encryption. */
int tacky_livekit_session_add_track(tacky_livekit_session_t *session, const char *cid, const char *name,
                                      int video, int source, uint32_t width, uint32_t height, int muted,
                                      int stereo, int disable_dtx, int encrypted);
/* The same, a video track sent as `layers` simulcast layers (1 to 3; audio
 * takes 1 alone): the request names them lowest first, as the publisher's
 * encodings go (rids q, h, f), quality LOW, MEDIUM, HIGH by their place,
 * each half the width and height of the next, the last width x height. */
int tacky_livekit_session_add_track_layers(tacky_livekit_session_t *session, const char *cid,
                                             const char *name, int video, int source, uint32_t width,
                                             uint32_t height, int muted, int stereo, int disable_dtx,
                                             int encrypted, uint32_t layers);
/* Our publisher offer; `*id` its id, which the server's answer repeats. */
int tacky_livekit_session_offer(tacky_livekit_session_t *session, const char *sdp, uint32_t *id);
/* Our answer to the server's last subscriber offer. */
int tacky_livekit_session_answer(tacky_livekit_session_t *session, const char *sdp);
/* A local candidate (RTCIceCandidateInit JSON) of the subscriber connection
 * (`subscriber` non-zero) or the publisher's; `last` non-zero at the end. */
int tacky_livekit_session_trickle(tacky_livekit_session_t *session, int subscriber, const char *candidate,
                                    int last);
/* An add_track that waits for our permission to publish is not sent when it
 * comes; nothing for one sent already. */
int tacky_livekit_session_drop_track(tacky_livekit_session_t *session, const char *cid);
int tacky_livekit_session_mute(tacky_livekit_session_t *session, const char *sid, int muted);
/* Subscribes to `n` tracks (or unsubscribes, `subscribe` zero). */
int tacky_livekit_session_subscribe(tacky_livekit_session_t *session, const char **sids, size_t n,
                                      int subscribe);
/* What we want of a subscribed track: paused, and LiveKit's VideoQuality
 * (low 0, medium 1, high 2, off 3) or a size. */
int tacky_livekit_session_track_settings(tacky_livekit_session_t *session, const char *sid, int disabled,
                                           int quality, uint32_t width, uint32_t height);
/* We leave: the request is queued and the session closes. */
int tacky_livekit_session_leave(tacky_livekit_session_t *session);
/* After a resume: the subscriber connection's last offer and answer, the
 * subscriptions asked for, our tracks and those we paused. */
int tacky_livekit_session_sync_state(tacky_livekit_session_t *session);
/* The clock: a ping when the interval is up, and one Timeout event when
 * no pong came for the timeout (the server's, else 30 s and 60 s). */
int tacky_livekit_session_tick(tacky_livekit_session_t *session, int64_t now_ms);
/* Idle 0, connecting 1, joined 2, resuming 3, closed 4. */
int tacky_livekit_session_state(tacky_livekit_session_t *session);

/* ---- the cryptor --------------------------------------------------------
 *
 * Participants are named by the caller (MatrixRTC: the LiveKit identity);
 * NULL names our own ring. Our current index moves only by use_key, so a
 * new key can be set and sent before it is used; a remote participant's
 * moves to each key set. A frame names its key's index in its last byte;
 * when it does not decrypt, the key is ratcheted up to the ratchet window
 * and the ratchet kept once it works. After more failures in a row than the
 * tolerance the index is invalid: its frames are tried with no ratchet and
 * are E_STATE until one opens or a key is set there again. next_event then
 * has {type undecryptable participant P index N}, once per crossing, and
 * {type decryptable participant P index N} when one opened. */
typedef struct tacky_livekit_cryptor tacky_livekit_cryptor_t;

/* A cryptor: `keyring_size` slots per ring (1 to 256; Element Call 256),
 * `key_size` bits (128, 192 or 256; Element Call 128), `ratchet_window`
 * (8), `failure_tolerance` (10; negative: never invalid), the HKDF salt
 * (NULL or empty: "LKFrameEncryptionKey"). */
int tacky_livekit_cryptor_new(size_t keyring_size, size_t key_size, uint32_t ratchet_window,
                                int failure_tolerance, const uint8_t *salt, size_t salt_len,
                                tacky_livekit_cryptor_t **out);
/* Frees the handle; the cryptor itself lives on while a transform context
 * holds it. */
void tacky_livekit_cryptor_free(tacky_livekit_cryptor_t *cryptor);
/* Key material (1 to 256 bytes; MatrixRTC sends 32) at `index`. */
int tacky_livekit_cryptor_set_key(tacky_livekit_cryptor_t *cryptor, const char *participant, uint8_t index,
                                    const uint8_t *material, size_t len);
/* Our frames go out under our key at `index` from now on (E_STATE: none). */
int tacky_livekit_cryptor_use_key(tacky_livekit_cryptor_t *cryptor, uint8_t index);
/* Ratchets the key at `index` one step, keeps it, and writes the new
 * material (32 bytes; E_LENGTH below that, before anything changes). */
int tacky_livekit_cryptor_ratchet(tacky_livekit_cryptor_t *cryptor, const char *participant, uint8_t index,
                                    uint8_t *out, size_t out_cap, size_t *out_len);
/* Forgets a participant's keys and tracks (a leaver's). */
int tacky_livekit_cryptor_remove_participant(tacky_livekit_cryptor_t *cryptor, const char *participant);
/* Frames received on `track` (the id the media engine passes the
 * transform) are `participant`'s. */
int tacky_livekit_cryptor_bind_track(tacky_livekit_cryptor_t *cryptor, const char *track,
                                       const char *participant);
int tacky_livekit_cryptor_unbind_track(tacky_livekit_cryptor_t *cryptor, const char *track);
/* The SFU's trailer of injected frames (Joined's sif_trailer). */
int tacky_livekit_cryptor_set_sif_trailer(tacky_livekit_cryptor_t *cryptor, const uint8_t *trailer,
                                            size_t len);
/* Encrypts one of our frames under our current key: 0, or PASS for an empty
 * frame (`*out_len` 0). The output is at most the input + 30 bytes for
 * every codec but H.264/H.265, whose escaping can add more. Each call uses
 * an IV of its own, a refused one too. */
int tacky_livekit_cryptor_encrypt(tacky_livekit_cryptor_t *cryptor, int codec, int keyframe, uint32_t ssrc,
                                    uint32_t rtp_timestamp, const uint8_t *data, size_t len, uint8_t *out,
                                    size_t out_cap, size_t *out_len);
/* Decrypts a participant's frame: 0, or PASS for an empty frame. The output
 * is never longer than the input. A frame with the SFU's trailer is one of
 * its placeholders, returned without the trailer, or E_ENCODING. */
int tacky_livekit_cryptor_decrypt(tacky_livekit_cryptor_t *cryptor, const char *participant, int codec,
                                    int keyframe, const uint8_t *data, size_t len, uint8_t *out, size_t out_cap,
                                    size_t *out_len);
/* The next cryptor event as a record: 1, or 0 when there is none. */
int tacky_livekit_cryptor_next_event(tacky_livekit_cryptor_t *cryptor, uint8_t *out, size_t out_cap,
                                       size_t *out_len);
/* A transform context for tacky_livekit_frame_transform: a reference of
 * its own to the cryptor (NULL for a NULL handle). Hand it with the
 * function to the media engine; once the engine no longer calls it (the
 * hook cleared, the connection closed), release it. */
void *tacky_livekit_cryptor_transform_ctx(tacky_livekit_cryptor_t *cryptor);
void tacky_livekit_transform_ctx_release(void *ctx);

/* ---- the frame transform -------------------------------------------------
 *
 * tacky-media's frame transform hook (tacky_media.h, ABI 1.6), repeated
 * here verbatim so neither library includes the other's header, behind
 * the guard tacky_media.h puts on them as well. */
#ifndef TACKY_MEDIA_FRAME_TRANSFORM_ABI
#define TACKY_MEDIA_FRAME_TRANSFORM_ABI 1
typedef struct tacky_media_frame {
    uint32_t  abi;            /* 1 */
    int       kind;           /* TACKY_MEDIA_AUDIO / TACKY_MEDIA_VIDEO */
    int       codec;          /* TACKY_MEDIA_CODEC_OPUS, _VP8, _VP9, _H264, _AV1 */
    int       keyframe;       /* video only */
    uint32_t  ssrc, rtp_timestamp;
    const uint8_t *in;  size_t in_len;
    uint8_t   *out;     size_t out_cap, out_len;   /* out_cap >= in_len + 64 */
} tacky_media_frame;
/* return 0 = use out, 1 = pass in unchanged, <0 = drop the frame */
typedef int (*tacky_media_frame_transform_fn)(void *ctx, int direction /*0 send,1 recv*/, const char *track, tacky_media_frame *f);
#endif

/* The transform, of type tacky_media_frame_transform_fn: `ctx` from
 * tacky_livekit_cryptor_transform_ctx. A frame we send (direction 0) is
 * encrypted under our current key; a frame we receive (1) is decrypted
 * under the keys of the participant its `track` is bound to. 0: `out` holds
 * the frame; 1: pass it on (empty); -1: drop it (no key, a frame that does
 * not decrypt, an unbound track, an unknown codec or one it cannot encrypt,
 * a frame struct of another abi, no room in `out`). */
int tacky_livekit_frame_transform(void *ctx, int direction, const char *track, tacky_media_frame *f);

/* ---- the key policy -----------------------------------------------------
 *
 * Actions (tacky_livekit_policy_next_action), by "type":
 *   new_key  index     make 32 random bytes and set them as our key there
 *                      (tacky_livekit_cryptor_set_key, participant NULL)
 *   send     index to  send our key at index to these members (Olm)
 *   use      index     tacky_livekit_cryptor_use_key
 * The first key (index 0) is used at once and sent to every member. A
 * joiner gets the current key when it is younger than the grace period;
 * otherwise, and whenever a member leaves, a new key (index + 1, modulo
 * 256) goes to every member and is used after the use delay; changes in
 * the meantime wait for it. From `participant_limit` members on (ourselves
 * included; 0 no limit) nothing rotates. When the last other member leaves
 * the next joiner gets a fresh key. Members are the caller's names, one per
 * device membership: a rejoin is a new name. */
typedef struct tacky_livekit_policy tacky_livekit_policy_t;

/* A policy: grace 10000 and use delay 5000 ms are the js-sdk's (Element Call
 * sets a delay of 1000). */
int tacky_livekit_policy_new(int64_t grace_ms, int64_t use_delay_ms, size_t participant_limit,
                               tacky_livekit_policy_t **out);
void tacky_livekit_policy_free(tacky_livekit_policy_t *policy);
/* The call's members other than ourselves, all of them, at `now_ms`. */
int tacky_livekit_policy_membership(tacky_livekit_policy_t *policy, int64_t now_ms, const char **members,
                                      size_t n);
/* The clock: a waiting key is used once its delay is up. */
int tacky_livekit_policy_tick(tacky_livekit_policy_t *policy, int64_t now_ms);
/* The next action as a record: 1, or 0 when there is none. */
int tacky_livekit_policy_next_action(tacky_livekit_policy_t *policy, uint8_t *out, size_t out_cap,
                                       size_t *out_len);
/* Our key's index (0 to 255), or E_STATE before the first membership. */
int tacky_livekit_policy_current_index(tacky_livekit_policy_t *policy);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_LIVEKIT_H */
