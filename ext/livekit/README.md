# tackylivekit

The Tcl 9 extension over `tacky-livekit`: its C ABI
(`include/tacky_livekit.h`) as three ensembles, converting arguments and
results and nothing more. The crate holds LiveKit's signalling as a state
machine, the frame cryptor with every participant's keys, and the
outbound key policy (MatrixRTC's); the call above them (membership, focus,
tokens, the WebSocket, the PeerConnections, the key transport) is
`tacky/xmpp`'s: matrixrtc.tcl for a Matrix call, muxvoice.tcl for a MUX
voice channel.

    package require tacky::livekit 0.1

The same library also provides `tacky::matrixrtc` (`Tackymatrixrtc_Init`):
the same three ensembles again under `::tacky::matrixrtc`, for the MatrixRTC
module. Only a build with `WITH_MATRIXRTC=1` registers it (deps.mk writes
`_build/ext/matrixrtc/pkgIndex.tcl`, which requires `tacky::livekit` and
calls its internal `::tacky::livekit::Matrixrtc`, Tcl loading one file under
one prefix per interpreter; `embed/extensions.h` calls `Tackymatrixrtc_Init`
with `TACKY_WITH_MATRIXRTC`), so that
`tacky::core::build has matrixrtc` stays the build's word.

## Values

- BYTES are byte arrays: WebSocket frames, media frames, key material.
- Events and actions are dicts, converted from the crate's records; their
  keys are the header's ("Events", "Actions"). Booleans are 0 and 1.
- PARTICIPANT `""` is our own key ring; any other name is a remote one.
- CODEC is `opus`, `vp8`, `vp9`, `h264`, `av1`, `h265` or its number (1 to 6,
  the frame hook's).
- Handles are `lksessionN`, `lkcryptorN` and `lkpolicyN`, the
  interpreter's own; each kind's `free` frees one, and the interpreter frees
  the rest when it is deleted.

## Commands

### Session

    tacky::livekit session new ?-protocol 17? ?-sdk S? ?-version V? ?-auto-subscribe B? -> SESSION
    tacky::livekit session connect_url SESSION BASE JWT ?-reconnect B? ?-sid S? -> URL
    tacky::livekit session feed SESSION BYTES ?NOW_MS?     -> {EVENT ...}
    tacky::livekit session tick SESSION NOW_MS             -> {EVENT ...}
    tacky::livekit session events SESSION                  -> {EVENT ...}
    tacky::livekit session out SESSION                     -> {BYTES ...}
    tacky::livekit session add_track SESSION -cid C -kind audio|video ?-name N?
        ?-source unknown|camera|microphone|screen_share|screen_share_audio|N?
        ?-width N? ?-height N? ?-muted B? ?-stereo B? ?-disable-dtx B? ?-encrypted B?
    tacky::livekit session offer SESSION SDP               -> ID
    tacky::livekit session answer SESSION SDP
    tacky::livekit session trickle SESSION publisher|subscriber|0|1 CANDIDATE ?-final?
    tacky::livekit session drop_track SESSION CID
    tacky::livekit session mute SESSION SID B
    tacky::livekit session subscribe SESSION SIDS B
    tacky::livekit session track_settings SESSION SID ?-disabled B? ?-quality 0-3? ?-width N? ?-height N?
    tacky::livekit session leave | sync_state | state | free SESSION

`feed` and `tick` return the events they caused; `events` returns any left.
`out` drains the frames to send, each one binary WebSocket message. A resume
is `connect_url ... -reconnect 1`: the session uses the sid of its own
`Joined` (`-sid` is accepted and not used). `NOW_MS` defaults to
`clock milliseconds`; `-encrypted` defaults to 1. `state` is `idle`,
`connecting`, `joined`, `resuming` or `closed`.

### Cryptor

    tacky::livekit cryptor new ?-keyring-size 256? ?-key-size 128? ?-ratchet-window 8?
        ?-failure-tolerance 10? ?-salt BYTES?                -> CRYPTOR
    tacky::livekit cryptor set_key CRYPTOR PARTICIPANT INDEX MATERIAL
    tacky::livekit cryptor use CRYPTOR INDEX
    tacky::livekit cryptor ratchet CRYPTOR PARTICIPANT INDEX -> BYTES (32)
    tacky::livekit cryptor drop CRYPTOR PARTICIPANT
    tacky::livekit cryptor bind_track | unbind_track CRYPTOR TRACK ?PARTICIPANT?
    tacky::livekit cryptor sif_trailer CRYPTOR BYTES
    tacky::livekit cryptor encrypt CRYPTOR CODEC KEYFRAME SSRC RTP_TS BYTES -> BYTES
    tacky::livekit cryptor decrypt CRYPTOR PARTICIPANT CODEC KEYFRAME BYTES -> BYTES
    tacky::livekit cryptor events CRYPTOR                  -> {EVENT ...}
    tacky::livekit cryptor transform CRYPTOR               -> {FN CTX}
    tacky::livekit cryptor release CTX
    tacky::livekit cryptor free CRYPTOR

Our key at an index is set with `set_key CRYPTOR "" INDEX KEY` and used
once `use` names it. `transform` gives the frame function and a context of
its own as two integers, for tacky::media's frame transform hook; the
context outlives `free` and is released by `release` once the hook is
cleared. In the browser build the page reaches the same function through
`tacky_wasm_frame_transform(fn, ctx, direction, track, kind, codec,
keyframe, ssrc, rtp_ts, in, in_len, out, out_cap)`, which fills the frame
struct itself and answers the frame's new length, -2 (pass) or -1 (drop).
`sif_trailer` takes `Joined`'s `sif_trailer`. `events` has
`{type undecryptable participant P index N}` when an index of P's failed
more often than the tolerance, and `{type decryptable participant P index
N}` when a frame opened under it again with no new key. Empty frames come back empty.

### Policy

    tacky::livekit policy new ?NOW_MS? ?-grace-ms 10000? ?-use-delay-ms 5000? ?-participant-limit 0? -> POLICY
    tacky::livekit policy membership POLICY NOW_MS MEMBERS -> {ACTION ...}
    tacky::livekit policy tick POLICY NOW_MS               -> {ACTION ...}
    tacky::livekit policy actions POLICY                   -> {ACTION ...}
    tacky::livekit policy current_index POLICY             -> N
    tacky::livekit policy free POLICY

MEMBERS are every other member device of the call, named so a rejoin is a
new name. Actions: `{type new_key index N}` (make 32 random bytes and
`set_key CRYPTOR "" N`), `{type send index N to MEMBERS}` (send to the member devices: MatrixRTC over Olm),
`{type use index N}` (`cryptor use`).

## Errors

A status of the ABI raises with `-errorcode {TACKY tacky::livekit STATUS
LIVEKIT NAME}`, STATUS the ABI's negative number and NAME its
`TACKY_LIVEKIT_E_*` name without the prefix: `RANDOM` -1, `ENCODING` -2,
`CRYPTO` -3, `STATE` -4, `NULL` -5, `LENGTH` -6, `INTERNAL` -7, `ARGUMENT`
-8, `UNSUPPORTED` -9, `OTHER` for a number it does not know. The message is
the command's full name and the status's words. An argument the binding
refuses before the ABI sees it raises `{TACKY tacky::livekit 1 ARG}`: a
handle this interpreter does not have, an unknown option, kind, source,
target or codec name, a number out of range. A wrong count of arguments, a
word that is no integer where one is wanted and a value that is no byte
array are Tcl's own errors.

## Building and testing

`make livekit` builds `_build/ext/livekit/tackylivekit.so` against the
crate's archive (and, with `WITH_MATRIXRTC=1`,
`_build/ext/matrixrtc/pkgIndex.tcl`); `libtacky.a` merges the same source as
`libtackylivekit.a`, and `embed/extensions.h` calls `Tackylivekit_Init` (and
`Tackymatrixrtc_Init`). `make test-livekit` runs `tests/test_livekit.tcl`
(every command and refusal, a join against a scripted server, a call's keys
from the policy into two cryptors, LiveKit's own frames, the
`tacky::matrixrtc` alias) and `tests/test_livekit_faults.tcl` under the
fault shim.
