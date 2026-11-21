# tacky-livekit

A LiveKit client for a native device, as one Rust crate with a C ABI and no
I/O. A call on a LiveKit SFU -- a Matrix call (MatrixRTC, MSC4143), a MUC2
voice channel -- runs its media through it: each participant opens a
WebSocket for signalling and two PeerConnections, and may encrypt every
encoded frame with a key of its own that it gives the others (MatrixRTC:
over Olm). This crate is the part of that which is binary, hot or
rule-heavy. It was split out of tacky-matrixrtc in 1.3.0: MatrixRTC has no
native code beyond it (its Matrix side, the membership, the token, the keys
over Olm, is the library's Tcl), and a MUC2 voice channel uses it with no
Matrix at all.

- **LiveKit's signalling**, protocol 17: the protobuf a client needs, written
  and read without a schema compiler, and a state machine that takes the
  server's WebSocket frames and gives back frames to send and events.
- **LiveKit's frame encryption**, as its JavaScript SDK's e2ee worker makes
  it (the one Element Call runs): AES-GCM under a key HKDF derives from each
  participant's material, the codec's header bytes in clear and
  authenticated, the IV and key index in a trailer, a key ring with a
  ratchet window, and the frames the SFU injects.
- **The key policy** of matrix-js-sdk's `RTCEncryptionManager`: when to make
  a key, whom to send it to, when to start using it.

It opens no socket, reads no clock and starts no thread. The caller passes
the time, carries every byte, sends the keys, and owns the membership and
the token (Matrix's events and focus, or a MUC2 channel's IQs).

## Layout

| file | what |
|---|---|
| `src/lib.rs` | `Error` |
| `src/livekit/proto.rs` | the protobuf subset: `SignalRequest`, `SignalResponse`, `JoinResponse`, `ParticipantInfo`, `TrackInfo`, `SessionDescription`, `AddTrackRequest`, `SyncState` and the rest; unknown fields skipped |
| `src/livekit/session.rs` | `Session`, `Event`, `connect_url`: join, the held publisher offer, trickle, pings, resume and sync state |
| `src/e2ee/frame.rs` | the frame format as pure functions: `encrypt`, `decrypt`, `iv`, `derive_key`, `ratchet`, the clear bytes per codec |
| `src/e2ee/nalu.rs` | H.264 and H.265: where the clear header ends, start codes, emulation prevention |
| `src/e2ee/mod.rs` | `Cryptor`: our ring and each participant's, the ratchet window, failure tolerance, the SFU's frames, tracks bound to participants |
| `src/keys.rs` | `Policy`: the outbound key rules as actions over a clock the caller passes |
| `src/record.rs` | the self-describing records events and actions cross the C ABI as |
| `src/ffi.rs`, `include/tacky_livekit.h` | the C ABI: session, cryptor and policy handles, status codes, every result into a caller's buffer |
| `src/transform.rs` | `tacky_livekit_frame_transform`, with the signature of tacky-media's frame transform hook (ABI 1.6) |
| `tests/vectors.rs`, `tests/vectors/` | LiveKit's own frames: `gen-livekit-e2ee.mjs` runs livekit-client 2.23.0's worker under Node and wrote `livekit-e2ee.json` |
| `tests/session.rs` | the state machine against a scripted server |
| `tests/ffi.rs` | the C ABI as C calls it, the transform as a media engine calls it, the header held to the source and compiled |
| `fuzz/` | `livekit_signal` and `livekit_frame` (the repository's `fuzz.mk`) |

## The frame transform

The media engine calls one function per encoded frame, native to native:

```c
int tacky_livekit_frame_transform(void *ctx, int direction, const char *track, tacky_media_frame *f);
```

`ctx` comes from `tacky_livekit_cryptor_transform_ctx` and holds the
cryptor until `tacky_livekit_transform_ctx_release`. Frames we send are
encrypted under our current key; frames we receive are decrypted under the
keys of the participant their track was bound to. The struct and the
function type are repeated in the header from tacky-media's, so neither
library includes the other's. Codecs: Opus 1, VP8 2, VP9 3, H.264 4, AV1 5
(refused, as LiveKit refuses it), H.265 6.

## Where it differs from LiveKit's JavaScript

- The ratchet window ratchets up to its size in steps. The worker re-derives
  one step from the stored key on every attempt, so it recovers a sender one
  ratchet ahead only (the vector `vp8-ratcheted-3` shows it).
- An H.264 key frame is encrypted once. Newer worker code encrypts again with
  a fresh IV until the PPS id still reads right; receivers do not depend on it.
- When the last other member leaves, the next joiner gets a fresh key
  whatever the key's age (the js-sdk makes a key then and never uses it).

## Building and testing

`cargo test` here, or `make test-rust` from the repository's root. The
library is `libtacky_livekit.a`, built by `deps.mk`; the Tcl binding is
`ext/livekit` (the package `tacky::livekit`, and `tacky::matrixrtc` over it
for the MatrixRTC module).

Licence: GPL-3.0-or-later, like the rest of the repository.
