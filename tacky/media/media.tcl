# The backend-neutral media API: the one boundary tacky_calls, tacky_audio and
# tacky_video talk to. Two in-process backends, one per build, both
# tacky-media's under the one binding ext/media
# (tacky/media/media_native.tcl): `webrtc` (libtackymedia_webrtc.so over
# libwebrtc, wherever libwebrtc is bundled) or `datachannel` (libtackymedia,
# libdatachannel + rtc-ma + rtc-mv, for a build without it). `host` (media
# owned by the embedding app) and `remote` (the browser page's) plug in the
# same way. The media library's C ABI, tacky-media/include/
# tacky_media.h, is this file's contract in C.
#
# Shape is RTCPeerConnection's: peer connections, tracks, local/remote
# descriptions, candidates, state. Every command is asynchronous - none
# returns a value the caller needs. The caller names the peer connections it
# creates and the tracks it adds; the backend names the tracks the peer adds.
# Only strings and dicts cross the boundary, so the same conversation carries
# over JSON, JNI, JS and Objective-C.
#
# Events for a pc go to the -command it was created with, one dict each. Every
# dict carries `pc` and `type`:
#
#   localDescription  sdp <s> sdpType offer|answer
#   iceCandidate      candidate <c> mid <m>
#   gatheringState    state new|inprogress|complete
#   connectionState   state new|connecting|connected|disconnected|failed|closed
#   track             track <handle> kind audio|video mid <m>
#   videoChannel      track <h> direction incoming|preview mid <m> channel <desc>
#   deviceFallback    kind capture|playback|camera id <requested> reason <t>
#   deviceLost        kind capture|playback|camera id <open> reason <t>
#   error             op <command> reason <text> fatal 0|1
#
# An event may be delivered before the command that caused it returns, so
# re-check your own state after every call. `error` with fatal 1 means the pc
# is unusable; fatal 0 is advisory and the call goes on.
#
# A video channel descriptor is opaque to the caller and always carries a
# `kind`: {kind stream name <n>} for a backend writing an rtc-mv frame stream,
# {kind host id <i>} for one rendering in the embedding app. Open takes
# -frame-dir, the directory frame streams listen in.
#
# Device ids are opaque strings from enumerate*, and a stored preference
# outlives the backend that produced it. A backend asked for an id it does
# not know opens its default instead and reports `deviceFallback`; it never
# fails a call over a stale preference. An audio side no device can serve is
# an advisory `error op attachAudio kind capture|playback fatal 0`; the pc
# stays usable and setAudioDevice for that kind opens it. An audio device that
# stops by itself mid-call (a headset unplugged, a resume from sleep) is
# restarted by the backend, datachannel and webrtc alike: reopened on its
# device (datachannel: a pinned one gone gives way to the default, said as
# `deviceFallback`) and started, quietly when the first restart brings the
# sound back. One that did not is `deviceLost`, once, its id "" for the
# default, and the restarts go on (1 s doubling to 10 s) until the sound is
# back; setAudioDevice moves the side at once. A camera unplugged mid-call
# is `deviceLost` of kind camera (datachannel); the sender stays attached,
# sending nothing, until setVideoDevice opens one.
#
# Capabilities (`tacky::media capabilities` -> flag -> 0|1) let callers skip
# what a backend cannot do:
#
#   audioDevices  enumerate and select capture / playback devices
#   audioVolume   per-kind gain
#   cameras       enumerate cameras
#   videoDevice   select and hot-swap the camera
#   videoChannel  video arrives as a channel descriptor
#   autoAnswer    setRemoteDescription(offer) also generates the answer, so
#                 the callee must not call setLocalDescription itself
#   sdpSanitize   local SDP needs extmap / transport-cc stripped before it
#                 goes on the wire
#   trickleIce    candidates arrive one at a time as iceCandidate events
#   sharedCapture one microphone and one camera can feed several peer
#                 connections at once (a mesh group call). webrtc opens one
#                 camera for the process, held while any sender with its
#                 video on or any preview uses it, and declares 1, as do
#                 the page and the app, which own their devices; datachannel shares one capture of each
#                 camera among every pc's sender since 1.2.0 (rtc-mv's
#                 camshare) and declares 1 too; a backend that leaves it 0
#                 sends a group call's camera to one leg
#   preview       openPreview works: the camera shows as a self-view with
#                 no pc (a group call's, which outlives every leg), on the
#                 one camera every pc's sender shares (so it comes with
#                 sharedCapture)
#   audioCalls    the backend can carry an audio call: a sendrecv audio
#                 track to and from the peer
#   videoCalls    and a video one
#   iceRestart    a pc that is up takes new ICE credentials: either side may
#                 set a new offer, and the caller applies the peer's answer
#                 to it (webrtc); without it (datachannel: libjuice has no
#                 ICE restart) the caller does not try
#   restartIce    a caller may start a restart itself: setLocalDescription
#                 -type offer -ice-restart 1 sets an offer under new ICE
#                 credentials (webrtc's tacky_media_restart_ice since 1.3.0;
#                 the host app's restartIce(), opened with -ice-restart 1);
#                 without it a call only follows the peer's
#   renegotiate   a pc that is up renegotiates (since 1.2.0): it may
#                 report a new local offer mid-call (a video content added
#                 or stopped: the page's own, or a video track added and
#                 setLocalDescription -type offer asked on webrtc), takes a
#                 remote offer that adds or rejects an m-section and answers
#                 it, and takes a remote answer with an m-section rejected
#                 (port 0), letting that m-section's camera and stream go;
#                 what a call's content-add, content-accept, content-reject
#                 and content-remove need (calls.tcl, "Renegotiation").
#                 remote and webrtc declare it, and host opened with
#                 -renegotiate 1 (its offers are the app's own: Tacky adds
#                 no track to its pcs). Without it a peer's content-add is
#                 rejected
#   screenCapture the video device id `screen` is a screen the user picks
#                 (since 1.2.0): attachVideoSender -device-id screen
#                 and setVideoDevice -id screen share it on the same sender,
#                 a camera's id goes back; its end by itself (the picker
#                 cancelled, the share stopped from the system) is
#                 deviceLost kind camera id screen. webrtc on desktop Linux
#                 declares it (xdg-desktop-portal and PipeWire, loaded when
#                 first asked for: a system without them answers an error
#                 event then)
#   dataBackpressure  incoming data-channel messages wait in the backend
#                 and the peer is held back by flow control, so nothing is
#                 lost however slowly the caller takes them (datachannel);
#                 without it (webrtc) the backend queues up to 16 MiB not
#                 yet delivered and closes the channel past that, so the
#                 caller takes them at the pace of the wire, as the event
#                 loop does
#   multiReceive  every remote track of a pc is a `track` event (an SFU's
#                 subscriber pc carries many), and attachVideoReceiver
#                 takes each video one, a stream each (webrtc)
#   recvonlyOffer a remote offer's line the peer only sends on gets no
#                 track of ours and is answered recvonly, without an error;
#                 audio lines renegotiate as video ones do (webrtc)
#   sendonly      addTrack -direction sendonly|recvonly is the line's (webrtc)
#                 The host app and the page declare these three as they
#                 announce them (opened with -sfu-caps naming them, since
#                 1.3.0); unsaid, 0
#   simulcast     addTrack -kind video -layers 2|3 sends the track as that
#                 many simulcast layers, lowest first (rids q, h, f; each
#                 half the size of the next), for an SFU's publisher
#                 (webrtc: tacky_media_set_video_layers, tacky-media ABI
#                 1.8; since 1.3.0-rc9). Asked only of a backend that
#                 declares it
#   screenTrack   the shared screen goes on a video track of its own beside
#                 the camera's (since 1.5.0; tacky-media ABI 1.10): addTrack
#                 -kind video -direction sendonly -source screen on a pc,
#                 before its first offer or while it is up, then
#                 attachVideoSender -device-id screen on that track starts
#                 the capture (the screen's preview is videoChannel
#                 direction preview with that track's name), removeTrack
#                 takes it off and lets the capture go, and the caller asks
#                 for the pc's next offer either time; the camera's sender
#                 and setVideoEnabled / setVideoDevice are untouched. A
#                 screen that cannot be captured or that ends by itself is
#                 deviceLost kind camera id screen, after which the caller
#                 removes the track. webrtc declares it where it declares
#                 screenCapture (desktop Linux). The page has shared its
#                 screen beside its camera on an SFU publisher since 1.3.0
#                 (<MediaAddScreen>) without this flag, which is about the
#                 backends in this process
#   twoVideos     a call's pc takes the peer's shared screen on a video line
#                 of its own beside its camera's and shows the two apart
#                 (since 1.5.0, calls.tcl "Two videos"): the native webrtc
#                 backend and the page, each only when opened with -sfu-caps
#                 naming it, by which the host says that it shows the second
#                 picture; the page then also shares its own that way
#                 (<MediaAddScreen> on a call's pc)
#   frameTransform  every encoded frame of a pc passes through a transform
#                 the caller sets (setFrameTransform, since 1.3.0): a C
#                 function and its context, tacky-media's frame transform
#                 ABI 1.6, called before packetisation and after reassembly.
#                 The host app and the page declare it when their stack
#                 lets them call it per frame (opened with -frame-e2ee
#                 naming transform)
#   frameCryptor  the backend's own stack encrypts and decrypts frames in
#                 LiveKit's frame E2EE format (since 1.3.0: the host app's
#                 RTCFrameCryptor, the page's e2ee worker), keyed by the
#                 caller: openKeyRing, setFrameKey, setFrameCryptor below.
#                 Host and page only (-frame-e2ee naming cryptor). A caller
#                 with both uses frameTransform, which keeps the keys in
#                 the library
#
# Commands:
#
#   tacky::media register <name> <cmdprefix>   ;# a backend offers itself
#   tacky::media loader <name> <probe> <load>  ;# a backend compiled in but not
#                                              ;# registered until loaded (webrtc)
#   tacky::media available                     -> list of registered names
#   tacky::media backends                      -> dict name -> open|available|loadable:
#                                              ;# every backend compiled into this build
#   tacky::media open <name> ?-opt val ...?    ;# throws if it will not start
#   tacky::media init -backend <b> ?-requested <r>? ?-options {name {-opt v ...} ...}?
#                                              ;# open b (loading it first when
#                                              ;# it is a loader's); -> the name
#                                              ;# opened. r is what the embedder
#                                              ;# named (auto), for `status`
#   tacky::media unavailable <requested> <reason>
#                                              ;# no backend: close the open one
#                                              ;# and record why for `status`
#                                              ;# (backend "", the reason), what
#                                              ;# a backend that will not open
#                                              ;# at startup leaves
#   tacky::media status                        -> dict backend requested fallback reason
#   tacky::media backend                       -> open backend's name, "" if none
#   tacky::media capabilities                  -> dict of flag -> 0|1
#   tacky::media capability <flag>             -> 0|1
#   tacky::media codecs                        -> {audio {...} video {...}}
#   tacky::media payloadTypes                  -> {audio {PT ...} video {PT ...}}
#     ;# what the backend sends, each PT a dict {id <n> name <codec>
#     ;# clockrate <hz> ?channels <n>?} (channels for audio only), in order
#     ;# of preference; what a Muji conference is announced with (XEP-0272:
#     ;# the room agrees on one map, the intersection of everyone's). A kind
#     ;# the backend cannot send has an empty list. Every backend answers.
#   tacky::media close                         ;# drop everything
#   tacky::media redact <text>                 -> text with ICE passwords and ufrags
#                                              ;# and TURN/STUN credentials as ***
#
#   tacky::media createPeer <pc> -command <cb> ?-ice-servers <list>? ?-relay-only 0|1?
#                           ?-opt v ...?
#     ;# -relay-only 1 (ice_relay_only): the ICE transport policy relay, only
#     ;# TURN-relayed candidates gathered and used, on every backend (native:
#     ;# tacky_media_peer_config.relay_only, tacky-media ABI 1.5: relay_only;
#     ;# host: createPeer's relayOnly; remote: <MediaOpen>'s relay_only)
#     ;# further options reach the backend as they are, for what its
#     ;# events need beyond the API (see media_remote.tcl); one ignores
#     ;# what it does not know. -sfu publisher|subscriber (since 1.3.0)
#     ;# names an SFU call's leg for the host and the page (createPeer's
#     ;# `sfu`, <MediaOpen>'s -sfu); the native backends ignore it.
#     ;# -e2ee 1 (since 1.3.0): the pc is of a call whose frames are
#     ;# encrypted, so a pc whose frame hook never came must not carry
#     ;# media (createPeer's `e2ee`, <MediaOpen>'s -e2ee); the native
#     ;# backends ignore it
#     ;# -candidate-channel 1 (since 1.5.0): the pc is of a call with a
#     ;# Delta Chat app, for the page and the app to speak its candidate
#     ;# channel (media_remote.tcl; createPeer's `candidateChannel`,
#     ;# <MediaOpen>'s -candidate_channel); the native backends ignore it
#     ;# -certificate <pem> (since 1.3.5, the `certificate` capability):
#     ;# the DTLS certificate generateCertificate made, used by the pc
#   tacky::media generateCertificate         -> {pem P fingerprint F}
#     ;# (since 1.3.5, the `certificate` capability: the native backends)
#     ;# a DTLS certificate made before its pc, F its SHA-256 fingerprint
#   tacky::media closePeer  <pc>
#   tacky::media addTrack   <pc> <track> -kind audio|video ?-direction <d>?
#                           ?-source screen? ?-own-line 1?
#     ;# -own-line 1 (since 1.5.0, a backend that declares twoVideos): the
#     ;# video track on a line of its own, never on one that only brings the
#     ;# peer's, where libwebrtc would put it (calls.tcl, "Two videos")
#     ;# -source screen (since 1.5.0, the `screenTrack` capability): the
#     ;# shared screen's own send-only video track beside the camera's
#   tacky::media removeTrack <pc> <track>
#     ;# since 1.3.0: take our track off a pc that is up and renegotiate,
#     ;# what an SFU call's shared screen needs to stop. The page takes it
#     ;# for the track `screen` of an SFU publisher (<MediaRemoveScreen>)
#     ;# and reports its new offer; a native backend declaring
#     ;# `screenTrack` (since 1.5.0) takes it for the track addTrack
#     ;# -source screen made and for a video track it added on a line of
#     ;# its own (a camera added to an SFU publisher and not sent after
#     ;# all: its camera is let go), and the caller asks for the new offer
#     ;# (setLocalDescription -type offer); the page also forgets a camera
#     ;# it was asked for and did not add (`video`), so it can be asked
#     ;# again. The other native tracks stay for the pc's life, and the
#     ;# host app (no renegotiation) throws
#   tacky::media republishTrack <pc> <track>
#     ;# since 1.5.0: a track of ours on a line of its own under new SSRCs
#     ;# in the pc's next offer, the line it had inactive, for an SFU
#     ;# publisher whose track was taken down and is let in again. webrtc
#     ;# alone; the others throw
#   tacky::media setLocalDescription  <pc> ?-sdp <s>? ?-type offer|answer?
#   tacky::media setRemoteDescription <pc> -sdp <s> -type offer|answer
#   tacky::media addRemoteCandidate   <pc> -candidate <c> ?-mid <m>?
#     ;# a peer's candidate (in the SDP's a=candidate lines or trickled) is
#     ;# passed on only when its address is an IP literal, or an mDNS
#     ;# name (<label>.local) on a pc that is not relay-only, and only the
#     ;# first REMOTE_CANDIDATES of a pc (since 1.3.5): an ICE agent looks
#     ;# a host name up, which tells the resolver (or the local network)
#     ;# who we are about to talk to, under ice_relay_only too. One left
#     ;# out is a non-fatal `error` event (op addRemoteCandidate) for a
#     ;# trickled one, a line dropped from the SDP for the others
#
#   tacky::media attachAudio <pc> <track> ?-input <id>? ?-output <id>?
#                                         ?-input-volume <v>? ?-output-volume <v>?
#   tacky::media setAudioDevice <pc> -kind capture|playback -id <id>
#   tacky::media setAudioVolume <pc> -kind capture|playback -volume <v>
#   tacky::media attachVideoSender   <pc> <track> ?-device-id <id>?
#   tacky::media attachVideoReceiver <pc> <track>
#   tacky::media setVideoEnabled <pc> -on 0|1
#     ;# our video off or on, also before attachVideoSender. A backend of
#     ;# this process (webrtc, datachannel) lets the camera go while it is
#     ;# off, since 1.5.0: the device closes unless another pc's sender or a
#     ;# preview holds it, and the pc's preview is over with no event of its
#     ;# own; on opens the camera last chosen again, with a new videoChannel
#     ;# direction preview, or says deviceFallback or `error op
#     ;# setVideoDevice`. The app gets the command, the page follows the call
#   tacky::media setVideoDevice  <pc> -id <id>
#   tacky::media setScreenEnabled <pc> -on 0|1
#     ;# since 1.5.0: the picture of the screen's own track (addTrack
#     ;# -source screen) sent, or black with the capture kept (a call on
#     ;# hold); setVideoEnabled is the camera's alone. Nothing on a backend
#     ;# without that track; the page's screen is the page's to pause
#
#   tacky::media audioLevel <pc>  -> dict local <L> remote <L>
#     ;# since 1.3.0, the audio level now, 0 (silence) to 1 (full scale),
#     ;# linear as WebRTC's audioLevel: of our capture as the pc sends it,
#     ;# and the loudest audio it receives; -1 when unknown. The native
#     ;# backends measure it when asked (webrtc's stats; datachannel
#     ;# answers -1); the host app and the page may report it as the pc
#     ;# event audioLevel {local L remote L} (media host_event, calls
#     ;# audio_level), as often as they like (four a second is plenty),
#     ;# which is kept here and answered, never passed to the pc's caller
#
#   tacky::media rtpReceived <pc>  -> the RTP packets the pc received so far
#     ;# (since 1.3.0), every stream; -1 where the backend does not count
#     ;# them (datachannel, the host app's, the page's) or for a pc gone.
#     ;# What says media flows, where a connected state alone does not
#
#   tacky::media stats <pc>  -> dict, what the backend knows of the pc now
#     ;# since 1.3.0: the native backends' tacky_media_stats as the binding
#     ;# names it (tacky::media::rtc::stats: connectionState, localCandidate
#     ;# and remoteCandidate, rtpPacketsSent ... rtpBytesReceived,
#     ;# rtpPacketsLost, rtpRemotePacketsLost, jitterMs, rttMs,
#     ;# audioLevelSent, audioLevelReceived, the video frame counts; -1 a
#     ;# counter the backend does not keep); the host app's and the page's
#     ;# only the audio levels they last reported (audioLevel above), as
#     ;# audioLevelSent and audioLevelReceived; an empty dict for a pc that
#     ;# is gone or a backend that knows nothing of it
#
#   tacky::media setCodecPreference <pc> -kind audio|video -codecs <names>
#     ;# those codecs first in the pc's next offer or answer; an empty list
#     ;# is the backend's order again. A backend that cannot choose
#     ;# (datachannel, one codec per kind) throws; the host's and the
#     ;# page's choose their own and ignore it
#
#   tacky::media setScreenParent <pc> -window <handle>
#     ;# (since 1.3.0-rc1) the window the screen picker comes up over, for a
#     ;# backend that declares screenCapture: xdg-desktop-portal's
#     ;# parent_window, `wayland:<xdg-foreign handle>` or `x11:<XID in hex>`,
#     ;# "" for none; kept for the next screen asked for. Nothing elsewhere
#
#   tacky::media enumerateAudioDevices -command <cb>  ;# {capture {...} playback {...}}
#   tacky::media enumerateCameras      -command <cb>  ;# list of {name id facing}
#
# The self-view with no pc, for a group call's own tile. Only a backend
# declaring `preview` takes openPreview; the others throw.
#
#   tacky::media openPreview  <name> -command <cb> ?-device-id <id>? ?-opt v ...?
#     ;# further options reach the backend as they are, as createPeer's do
#     ;# (media_remote.tcl needs -emit, and takes -room / -participant)
#   tacky::media closePreview <name>                 ;# twice is harmless
#
# <name> shares the pc namespace (it must not be a live pc's) and its events
# go to <cb> in the pc events' shape, with `pc` the preview's name:
#   videoChannel  track "" direction preview mid "" channel <desc>
#                 ;# once, from a backend declaring videoChannel; the
#                 ;# descriptor a sender's preview carries too, since the
#                 ;# camera is one
#   deviceFallback kind camera id <requested> reason <t>
#   error          op openPreview reason <text> fatal 1   ;# no camera opened
# The camera stays open while the preview or any pc's sender holds it.
#
# The data channel (tacky-media/include/tacky_media.h). A pc created with `-data 1` carries one
# data channel and no media: the initiator opens it before its offer, the
# responder learns of it from the event. Only a backend declaring the
# `dataChannel` capability accepts `-data 1`; the others throw at createPeer.
#
#   tacky::media createPeer <pc> -command <cb> ?-ice-servers L? -data 1
#   tacky::media openDataChannel <pc> ?-label file?  ;# initiator only
#   tacky::media sendData <pc> <bytes>               ;# one message, in order
#   tacky::media closeData <pc>                      ;# closePeer closes it too
#
# events:
#   dataChannel  state open|closed   ;# open: sendData may be called
#   dataMessage  bytes <binary>      ;# one message, as sent
#   dataLow                          ;# the send buffer fell below the low mark
#                                    ;# (64 KiB), and once right after open
#
# Pacing is the caller's: at most DATA_WINDOW bytes handed to sendData and
# not yet followed by a dataLow; the chunk is DATA_CHUNK.
#
# Frame E2EE (since 1.3.0). Only a backend declaring the capability takes
# these; the others throw. With frameTransform:
#
#   tacky::media setFrameTransform <pc> -fn <addr> -ctx <addr>
#     ;# every frame of the pc through fn(ctx, ...), as decimal addresses
#     ;# in this process (as the native library that owns it hands them to
#     ;# Tcl); -fn 0 takes it off, and once that returns fn is not called
#     ;# again
#
# With frameCryptor, a key ring (one per call; <ring> shares no namespace
# with pcs) holds each participant's keys, and each track's cryptor names
# its ring and participant:
#
#   tacky::media openKeyRing <ring> ?-ratchet-window 8? ?-failure-tolerance 10?
#                                   ?-key-ring-size 256? ?-opt v ...?
#     ;# LiveKit's KeyProvider, salt "LKFrameEncryptionKey", per-participant
#     ;# keys; further options reach the backend (the page's needs -emit)
#   tacky::media setFrameKey      <ring> -participant <id> -index <n> -key <bytes>
#     ;# the 32 bytes of key material for that index (HKDF input)
#   tacky::media setFrameKeyIndex <ring> -participant <id> -index <n>
#     ;# the index that participant's frames are encrypted with: ours once
#     ;# every peer has the key, a peer's as its key arrives
#   tacky::media ratchetFrameKey  <ring> -participant <id> -index <n>
#   tacky::media setSifTrailer    <ring> -trailer <bytes>
#     ;# the SFU's marker for frames it injects in the clear (passed, never
#     ;# decrypted)
#   tacky::media closeKeyRing     <ring>   ;# the keys go; twice is harmless
#   tacky::media setFrameCryptor  <pc> <track> -ring <ring> -participant <id>
#                                 -direction send|recv ?-mid <m>? ?-enabled 0|1?
#     ;# our track's sender (send) or the peer's track's receiver (recv)
#     ;# encrypts or decrypts with that participant's keys; -enabled 0
#     ;# passes its frames unchanged
#
# event, to the pc's -command:
#   frameCryptorState track <t> participant <id> state <s>
#     ;# s: new ok encryptionFailed decryptionFailed missingKey keyRatcheted
#     ;# internalError (LiveKit's FrameCryptionState), on each change
#
# Backends implement the same verbs, capitalised, behind their command prefix
# (Open, CreatePeer, AddTrack, ...) and push events with ::tacky::media::emit.

package provide tacky::media 0.1

namespace eval ::tacky::media {
    variable Backends {}   ;# name -> command prefix
    variable Loaders {}    ;# name -> {probe load}: compiled in, loaded on demand
    variable Status {backend "" requested "" fallback 0 reason ""}
    variable Active ""     ;# name of the open backend, "" when none
    variable ActiveCmd ""
    variable Caps {}
    variable PcCb          ;# pc -> event callback
    array set PcCb {}
    variable Previews      ;# preview name -> 1: the PcCb entries that are no pc
    array set Previews {}
    variable Levels        ;# pc -> {local L remote L}, the last audioLevel event
    array set Levels {}
    variable Remote        ;# pc -> {relay 0|1 n N}: relay-only, candidates taken
    array set Remote {}
    # The most remote candidates a pc takes (addRemoteCandidate).
    variable REMOTE_CANDIDATES 256

    # Every flag any backend may declare. An omitted one is 0; an unknown one
    # is a typo and throws at open time.
    variable CAPABILITIES {
        audioDevices audioVolume cameras videoDevice videoChannel
        autoAnswer sdpSanitize trickleIce sharedCapture dataChannel
        audioCalls videoCalls iceRestart restartIce preview dataBackpressure
        renegotiate screenCapture multiReceive recvonlyOffer sendonly frameTransform frameCryptor
        simulcast certificate screenTrack twoVideos
    }

    # Key rings opened (frameCryptor): ring -> 1.
    variable Rings
    array set Rings {}

    # What a frame cryptor may report (frameCryptorState), LiveKit's
    # FrameCryptionState in camelCase.
    variable FRAME_STATES {
        new ok encryptionFailed decryptionFailed missingKey keyRatcheted
        internalError
    }

    # The data channel's pacing constants, shared by every sender over it.
    variable DATA_CHUNK  16384
    variable DATA_WINDOW 262144
    variable DATA_LOW    65536

    namespace export register loader backends init unavailable status available open backend capabilities capability \
        redact \
        codecs payloadTypes close createPeer generateCertificate closePeer addTrack removeTrack \
        republishTrack setLocalDescription \
        setRemoteDescription addRemoteCandidate attachAudio setAudioDevice \
        setAudioVolume attachVideoSender attachVideoReceiver setVideoEnabled \
        setVideoDevice openPreview closePreview enumerateAudioDevices enumerateCameras \
        openDataChannel sendData closeData \
        setFrameTransform openKeyRing setFrameKey setFrameKeyIndex ratchetFrameKey \
        setSifTrailer closeKeyRing setFrameCryptor setCodecPreference audioLevel stats rtpReceived \
        setScreenParent setScreenEnabled
    namespace ensemble create -command ::tacky::media
}

# ==========================================================================
# Backend registry
# ==========================================================================

proc ::tacky::media::register {name cmdprefix} {
    variable Backends
    dict set Backends $name $cmdprefix
    return
}

proc ::tacky::media::available {} {
    variable Backends
    return [lsort [dict keys $Backends]]
}

# A backend this build carries but that registers itself only once loaded
# (webrtc: libtackymedia_webrtc beside the executable). $probe returns "" when it
# can be loaded and the reason when it cannot; $load loads it, after which it
# is registered like any other.
proc ::tacky::media::loader {name probe load} {
    variable Loaders
    dict set Loaders $name [list $probe $load]
    return
}

# Is $name in this build? A loader's backend is when its probe finds
# nothing wrong, asked again even once it is registered, since what the
# probe looks for may have moved (webrtc's library, named per backend); a
# registered backend with no loader, or whose loader went with its backend, is
# unless it says otherwise (the native adapter answers `Compiled` 0 in a
# build without the implementation). Returns "" or the reason it is not.
proc ::tacky::media::Missing {name} {
    variable Backends
    variable Loaders
    set probed [expr {[dict exists $Loaders $name]
        && [catch {{*}[lindex [dict get $Loaders $name] 0]} why] == 0}]
    if {$probed} { return $why }
    if {[dict exists $Backends $name]} {
        set cmd [dict get $Backends $name]
        if {[catch {{*}$cmd Compiled} compiled]} { return "" }
        if {$compiled} { return "" }
        return "its native binding is not in this build"
    }
    if {[dict exists $Loaders $name]} { return $why }
    return "not in this build"
}

# Every backend compiled into this build, and how far along it is: open (the
# one calls run on), available (registered, ready to open), loadable (in the
# build, registered once loaded).
proc ::tacky::media::backends {} {
    variable Backends
    variable Loaders
    variable Active
    set out {}
    foreach name [lsort -unique [concat [dict keys $Backends] [dict keys $Loaders]]] {
        if {[Missing $name] ne ""} continue
        if {$name eq $Active} {
            dict set out $name open
        } elseif {[dict exists $Backends $name]} {
            dict set out $name available
        } else {
            dict set out $name loadable
        }
    }
    return $out
}

# Open $backend -- loading it first when it is a loader's. -options gives
# each backend its own open arguments; -requested is what the embedder named
# when that was not $backend itself (`auto`), for `status`. Returns the name
# opened; throws with the reason it will not open. There is no fallback: one
# native backend per build, and a backend that will not open is the
# embedder's error to see (tacky/xmpp/calls/media.tcl). What happened is
# `status`: the backend open, the one asked for, `fallback` (always 0,
# kept in the API: there is no fallback) and why it would not open.
proc ::tacky::media::init {args} {
    variable Status
    set opts [dict merge {-backend "" -requested "" -options {}} $args]
    set name [dict get $opts -backend]
    if {$name eq ""} { error "media init: -backend is required" }
    set requested [dict get $opts -requested]
    if {$requested eq ""} { set requested $name }
    set Status [dict create backend "" requested $requested fallback 0 reason ""]
    if {[catch {InitOne $name [dict get $opts -options]} reason]} {
        dict set Status reason $reason
        error $reason
    }
    dict set Status backend $name
    return $name
}

# Load a loader's backend (it registers itself); a registered one is left as
# it is. Throws when it is not in this build or loading it registers nothing.
proc ::tacky::media::Load {name} {
    variable Backends
    variable Loaders
    if {[dict exists $Backends $name]} return
    set why [Missing $name]
    if {$why ne ""} { error $why }
    {*}[lindex [dict get $Loaders $name] 1]
    if {![dict exists $Backends $name]} {
        error "loading it registered no backend"
    }
    return
}

proc ::tacky::media::InitOne {name options} {
    variable Backends
    set why [Missing $name]
    if {$why ne ""} { error $why }
    Load $name
    set openArgs {}
    if {[dict exists $options $name]} { set openArgs [dict get $options $name] }
    open $name {*}$openArgs
    return
}

# Media unavailable: what tacky_media leaves when the backend it was asked
# for will not open (tacky/xmpp/calls/media.tcl), so that the client still
# starts. Nothing is open afterwards, and `status` says what was asked for
# and why it is not there.
proc ::tacky::media::unavailable {requested reason} {
    variable Status
    close
    set Status [dict create backend "" requested $requested fallback 0 reason $reason]
    return
}

proc ::tacky::media::status {} {
    variable Status
    return $Status
}

proc ::tacky::media::backend {} {
    variable Active
    return $Active
}

# Throws if $name was never registered or its Open refuses; the caller decides
# whether that is fatal or worth falling back from.
proc ::tacky::media::open {name args} {
    variable Backends
    variable Active
    variable ActiveCmd
    variable Caps
    variable CAPABILITIES
    if {![dict exists $Backends $name]} {
        error "no such media backend: $name"
    }
    if {$Active ne ""} { close }
    set cmd [dict get $Backends $name]
    {*}$cmd Open {*}$args
    set declared [{*}$cmd Capabilities]
    foreach flag [dict keys $declared] {
        if {$flag ni $CAPABILITIES} {
            catch {{*}$cmd Close}
            error "media backend $name declares unknown capability: $flag"
        }
    }
    set Caps {}
    foreach flag $CAPABILITIES {
        dict set Caps $flag [expr {
            [dict exists $declared $flag] && [dict get $declared $flag] ? 1 : 0}]
    }
    set Active $name
    set ActiveCmd $cmd
    return
}

proc ::tacky::media::close {} {
    variable Active
    variable ActiveCmd
    variable Caps
    variable PcCb
    variable Previews
    variable Rings
    variable Remote
    if {$Active eq ""} return
    catch {{*}$ActiveCmd Close}
    array unset PcCb
    array unset Remote
    array unset Previews
    array unset Rings
    array unset Levels
    set Active ""
    set ActiveCmd ""
    set Caps {}
    return
}

proc ::tacky::media::capabilities {} {
    variable Caps
    return $Caps
}

# Codec names a backend can actually decode, per media kind. An empty list
# means "no opinion" - don't filter. Callers use it to keep a negotiation
# honest: a codec offered but not decodable arrives as noise.
proc ::tacky::media::codecs {} {
    return [Dispatch Codecs]
}

# The payload types the backend sends with, per media kind (the header has
# the shape). Each session still negotiates its own ids; this is the map a
# Muji conference is announced with.
proc ::tacky::media::payloadTypes {} {
    return [Dispatch PayloadTypes]
}

proc ::tacky::media::capability {flag} {
    variable Caps
    variable CAPABILITIES
    if {$flag ni $CAPABILITIES} { error "no such media capability: $flag" }
    if {![dict exists $Caps $flag]} { return 0 }
    return [dict get $Caps $flag]
}

# ==========================================================================
# Dispatch
# ==========================================================================

proc ::tacky::media::Dispatch {op args} {
    variable ActiveCmd
    if {$ActiveCmd eq ""} { error "no media backend is open" }
    return [{*}$ActiveCmd $op {*}$args]
}

# Backends call this; it routes to the pc's own callback. A pc that has
# already been closed swallows its late events rather than throwing on a dead
# callback - the backend's queue can outlive closePeer. An error's reason is
# an engine's text, which the caller logs: redacted.
proc ::tacky::media::emit {pc type args} {
    variable PcCb
    variable Levels
    if {![info exists PcCb($pc)]} return
    if {$type eq "audioLevel"} {
        # A host's or the page's measure, answered by audioLevel.
        set l {}
        foreach k {local remote} {
            set v [expr {[dict exists $args $k] ? [dict get $args $k] : -1}]
            if {![string is double -strict $v] || $v < 0} { set v -1 }
            dict set l $k [expr {$v > 1 ? 1.0 : $v}]
        }
        set Levels($pc) $l
        return
    }
    set ev [dict create pc $pc type $type {*}$args]
    if {$type eq "error" && [dict exists $ev reason]} {
        dict set ev reason [redact [dict get $ev reason]]
    }
    uplevel #0 [list {*}$PcCb($pc) $ev]
}

# $text with what would let a reader of the log into a call put out of
# sight, as tacky-media's ar_redact does for the engines' own lines:
# the value of an ICE password (a=ice-pwd:, ice_pwd=, "icePwd":), a password
# or a credential, of an ICE ufrag where a password is on the line too, the
# ufrag and pwd of a candidate as libwebrtc logs it (Cand[...:<ufrag>:<pwd>:
# <network id>:<cost>:<generation>]), and the user:pass@ of a STUN or TURN
# URL (turn:user:pass@host, turns://user:pass@host), each as "***".
proc ::tacky::media::redact {text} {
    set value {[^][:space:]"',;\})<>&]+}
    set sep {["']?[ \t]*[:=][ \t]*["']?}
    set pwd {ice-pwd|ice_pwd|icepwd|pwd|passwd|password|credential}
    set ufrag {ice-ufrag|ice_ufrag|iceufrag|ufrag|usernamefragment}
    set keys $pwd
    if {[regexp -nocase "(?:^|\[^\[:alnum:\]_-\])(?:$pwd)$sep$value" $text]} {
        append keys |$ufrag
    }
    regsub -all -nocase "(^|\[^\[:alnum:\]_-\])((?:$keys)$sep)$value" $text {\1\2***} text
    regsub -all -nocase {(^|[^[:alnum:]])((?:turns?|stuns?):(?://)?)[^][:space:]"',;\})<>&]+@} \
        $text {\1\2***@} text
    regsub -all {(Cand\[[^[:space:]]*:)[^:[:space:]]*:[^:[:space:]]*(:[^:[:space:]]*:[^:[:space:]]*:[^:[:space:]\]]*\])} \
        $text {\1***:***\2} text
    return $text
}

# ==========================================================================
# Peer connections
# ==========================================================================

proc ::tacky::media::createPeer {pc args} {
    variable PcCb
    set opts [dict merge {-command "" -ice-servers {} -data 0} $args]
    if {[dict get $opts -command] eq ""} {
        error "createPeer: -command required"
    }
    if {[dict get $opts -data] && ![capability dataChannel]} {
        error "createPeer: the [backend] media backend has no data channel"
    }
    set PcCb($pc) [dict get $opts -command]
    if {[catch {Dispatch CreatePeer $pc {*}[dict remove $opts -command]} err]} {
        unset -nocomplain PcCb($pc)
        error $err
    }
    variable Remote
    set relay [expr {[dict exists $opts -relay-only] && [string is true -strict [dict get $opts -relay-only]]}]
    set Remote($pc) [dict create relay $relay n 0]
    return
}

# A DTLS certificate made before its pc (the `certificate` capability, the
# native backends): {pem P fingerprint F}, F as a description's
# a=fingerprint carries it. createPeer -certificate P makes the pc use it,
# so a call can bind F in its signalling first (calls.tcl, "The SAS
# commitment").
proc ::tacky::media::generateCertificate {} {
    if {![capability certificate]} {
        error "generateCertificate: the [backend] media backend makes no certificate ahead"
    }
    return [Dispatch GenerateCertificate]
}

proc ::tacky::media::closePeer {pc} {
    variable PcCb
    variable Levels
    variable Remote
    catch {Dispatch ClosePeer $pc}
    unset -nocomplain PcCb($pc) Levels($pc) Remote($pc)
    return
}

proc ::tacky::media::addTrack {pc track args} {
    Dispatch AddTrack $pc $track \
        {*}[dict merge {-kind audio -direction sendrecv} $args]
    return
}

proc ::tacky::media::removeTrack {pc track} {
    Dispatch RemoveTrack $pc $track
    return
}

proc ::tacky::media::republishTrack {pc track} {
    Dispatch RepublishTrack $pc $track
    return
}

# No caller-supplied type by default: the backend infers offer or answer from
# its own signaling state, the way setLocalDescription() does.
proc ::tacky::media::setLocalDescription {pc args} {
    Dispatch SetLocalDescription $pc {*}[dict merge {-sdp "" -type ""} $args]
    return
}

proc ::tacky::media::setRemoteDescription {pc args} {
    set opts [dict merge {-sdp "" -type ""} $args]
    # The SDP's own candidates, held to addRemoteCandidate's rules.
    set out {}
    foreach line [split [dict get $opts -sdp] \n] {
        set l [string trimright $line \r]
        if {[string match a=candidate:* $l] && [RemoteCandidateRefused $pc [string range $l 2 end]] ne ""} continue
        lappend out $line
    }
    dict set opts -sdp [join $out \n]
    Dispatch SetRemoteDescription $pc {*}$opts
    return
}

proc ::tacky::media::addRemoteCandidate {pc args} {
    set opts [dict merge {-candidate "" -mid ""} $args]
    set why [RemoteCandidateRefused $pc [dict get $opts -candidate]]
    if {$why ne ""} {
        emit $pc error op addRemoteCandidate reason $why fatal 0
        return
    }
    Dispatch AddRemoteCandidate $pc {*}$opts
    return
}

# Why a peer's candidate for PC is not passed on (addRemoteCandidate), ""
# when it is, and then counted. Its address (the fifth word, after an
# optional "candidate:") must be an IPv4 or IPv6 literal, or an mDNS name
# where the pc is not relay-only. One with fewer words is the backend's to
# refuse.
proc ::tacky::media::RemoteCandidateRefused {pc cand} {
    variable Remote
    variable REMOTE_CANDIDATES
    if {[string match candidate:* $cand]} { set cand [string range $cand 10 end] }
    set f [regexp -inline -all {\S+} $cand]
    set relay [expr {[info exists Remote($pc)] && [dict get $Remote($pc) relay]}]
    if {[llength $f] >= 5} {
        set addr [lindex $f 4]
        if {![IsIpLiteral $addr]} {
            if {![regexp -nocase {^[a-z0-9-]{1,63}\.local$} $addr]} {
                return "a candidate whose address is a host name is not looked up"
            }
            if {$relay} { return "an mDNS candidate on a relay-only pc is not looked up" }
        }
    }
    if {[info exists Remote($pc)]} {
        if {[dict get $Remote($pc) n] >= $REMOTE_CANDIDATES} {
            return "more than $REMOTE_CANDIDATES candidates from the peer"
        }
        dict incr Remote($pc) n
    }
    return ""
}

proc ::tacky::media::IsIpLiteral {addr} {
    if {[regexp {^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$} $addr -> a b c d]} {
        foreach x [list $a $b $c $d] { if {[scan $x %d] > 255} { return 0 } }
        return 1
    }
    # IPv6: hex groups and colons, an IPv4 tail allowed; no zone.
    return [expr {[string first : $addr] >= 0 && [string length $addr] <= 45
                  && [regexp {^[0-9A-Fa-f:.]+$} $addr]}]
}

# ==========================================================================
# The data channel
# ==========================================================================

proc ::tacky::media::openDataChannel {pc args} {
    Dispatch OpenDataChannel $pc {*}[dict merge {-label file} $args]
    return
}

proc ::tacky::media::sendData {pc bytes} {
    Dispatch SendData $pc $bytes
    return
}

proc ::tacky::media::closeData {pc} {
    Dispatch CloseData $pc
    return
}

# ==========================================================================
# Media attachment
# ==========================================================================

proc ::tacky::media::attachAudio {pc track args} {
    Dispatch AttachAudio $pc $track {*}[dict merge \
        {-input "" -output "" -input-volume 1.0 -output-volume 1.0} $args]
    return
}

proc ::tacky::media::setAudioDevice {pc args} {
    Dispatch SetAudioDevice $pc {*}[dict merge {-kind "" -id ""} $args]
    return
}

proc ::tacky::media::setAudioVolume {pc args} {
    Dispatch SetAudioVolume $pc {*}[dict merge {-kind "" -volume 1.0} $args]
    return
}

proc ::tacky::media::attachVideoSender {pc track args} {
    Dispatch AttachVideoSender $pc $track {*}[dict merge {-device-id ""} $args]
    return
}

proc ::tacky::media::attachVideoReceiver {pc track args} {
    Dispatch AttachVideoReceiver $pc $track {*}$args
    return
}

proc ::tacky::media::setVideoEnabled {pc args} {
    Dispatch SetVideoEnabled $pc {*}[dict merge {-on 1} $args]
    return
}

proc ::tacky::media::setVideoDevice {pc args} {
    Dispatch SetVideoDevice $pc {*}[dict merge {-id ""} $args]
    return
}

proc ::tacky::media::setScreenEnabled {pc args} {
    if {![capability screenTrack]} return
    Dispatch SetScreenEnabled $pc {*}[dict merge {-on 1} $args]
    return
}

# What the backend measures (AudioLevel, the native ones), else what the
# host or the page last reported for the pc, else unknown.
proc ::tacky::media::audioLevel {pc} {
    variable PcCb
    variable Levels
    set none {local -1 remote -1}
    if {![info exists PcCb($pc)]} { return $none }
    if {[info exists Levels($pc)]} { return $Levels($pc) }
    if {[catch {Dispatch AudioLevel $pc} l] || [catch {dict size $l}]} { return $none }
    return [dict merge $none $l]
}

# The RTP packets the pc received (RtpReceived, the native ones), else -1.
proc ::tacky::media::rtpReceived {pc} {
    variable PcCb
    if {![info exists PcCb($pc)]} { return -1 }
    if {[catch {Dispatch RtpReceived $pc} n] || ![string is wide -strict $n]} { return -1 }
    return $n
}

# What the backend knows of the pc now (Stats, the native ones), with the
# levels the host or the page last reported in place of the backend's.
proc ::tacky::media::stats {pc} {
    variable PcCb
    variable Levels
    if {![info exists PcCb($pc)]} { return {} }
    if {[catch {Dispatch Stats $pc} st] || [catch {dict size $st}]} { set st {} }
    if {[info exists Levels($pc)]} {
        dict set st audioLevelSent [dict get $Levels($pc) local]
        dict set st audioLevelReceived [dict get $Levels($pc) remote]
    }
    return $st
}

# The window the screen picker comes up over (since 1.3.0-rc1), for a backend
# that captures a screen itself (screenCapture): the portal's parent_window,
# `wayland:<handle>` or `x11:<XID>`, "" for none. Nothing elsewhere.
proc ::tacky::media::setScreenParent {pc args} {
    if {![capability screenCapture]} return
    Dispatch SetScreenParent $pc {*}[dict merge {-window ""} $args]
    return
}

proc ::tacky::media::setCodecPreference {pc args} {
    Dispatch SetCodecPreference $pc {*}[dict merge {-kind video -codecs {}} $args]
    return
}

# ==========================================================================
# The self-view with no pc
# ==========================================================================

proc ::tacky::media::openPreview {name args} {
    variable PcCb
    variable Previews
    set opts [dict merge {-command "" -device-id ""} $args]
    if {[dict get $opts -command] eq ""} {
        error "openPreview: -command required"
    }
    if {![capability preview]} {
        error "openPreview: the [backend] media backend has no preview"
    }
    # A live pc's name: the preview would take over its callback.
    if {[info exists PcCb($name)] && ![info exists Previews($name)]} {
        error "openPreview: $name is in use"
    }
    set PcCb($name) [dict get $opts -command]
    set Previews($name) 1
    if {[catch {Dispatch OpenPreview $name {*}[dict remove $opts -command]} err]} {
        unset -nocomplain PcCb($name) Previews($name)
        error $err
    }
    return
}

proc ::tacky::media::closePreview {name} {
    variable PcCb
    variable Previews
    # Not a preview (a pc's name, or one closed already): nothing to close.
    if {![info exists Previews($name)]} return
    if {[capability preview]} { catch {Dispatch ClosePreview $name} }
    unset -nocomplain PcCb($name) Previews($name)
    return
}

# ==========================================================================
# Frame E2EE (since 1.3.0)
# ==========================================================================

proc ::tacky::media::NeedCapability {flag verb} {
    if {![capability $flag]} {
        error "$verb: the [backend] media backend has no $flag"
    }
    return
}

# An address is a decimal integer, 0 for none: what a binding hands over
# for a C pointer.
proc ::tacky::media::Address {verb opt value} {
    if {![regexp {^[0-9]+$} $value]} {
        error "$verb: $opt must be an address (a decimal integer), not $value"
    }
    return [expr {[scan $value %lld]}]
}

proc ::tacky::media::setFrameTransform {pc args} {
    variable PcCb
    NeedCapability frameTransform setFrameTransform
    set opts [dict merge {-fn 0 -ctx 0} $args]
    if {![info exists PcCb($pc)]} { error "setFrameTransform: no such pc $pc" }
    set fn [Address setFrameTransform -fn [dict get $opts -fn]]
    set ctx [Address setFrameTransform -ctx [dict get $opts -ctx]]
    if {$fn == 0} { set ctx 0 }
    Dispatch SetFrameTransform $pc -fn $fn -ctx $ctx
    return
}

# A key index is 0..255 (the trailer's byte), a participant any non-empty
# text the backend files keys under (the SFU's identity for it).
proc ::tacky::media::KeyArgs {verb ring args} {
    variable Rings
    NeedCapability frameCryptor $verb
    if {![info exists Rings($ring)]} { error "$verb: no key ring $ring" }
    set opts [dict merge {-participant "" -index 0} $args]
    if {[dict get $opts -participant] eq ""} {
        error "$verb: -participant required"
    }
    set index [dict get $opts -index]
    if {![string is integer -strict $index] || $index < 0 || $index > 255} {
        error "$verb: -index must be 0..255, not $index"
    }
    return $opts
}

proc ::tacky::media::openKeyRing {ring args} {
    variable Rings
    NeedCapability frameCryptor openKeyRing
    if {[info exists Rings($ring)]} { error "openKeyRing: $ring is open" }
    set opts [dict merge {-ratchet-window 8 -failure-tolerance 10 -key-ring-size 256} $args]
    foreach {opt lo hi} {-ratchet-window 0 255 -failure-tolerance -1 1000000 -key-ring-size 1 256} {
        set v [dict get $opts $opt]
        if {![string is integer -strict $v] || $v < $lo || $v > $hi} {
            error "openKeyRing: $opt must be $lo..$hi, not $v"
        }
    }
    Dispatch OpenKeyRing $ring {*}$opts
    set Rings($ring) 1
    return
}

proc ::tacky::media::setFrameKey {ring args} {
    set opts [KeyArgs setFrameKey $ring {*}[dict merge {-key ""} $args]]
    if {[string length [dict get $opts -key]] != 32} {
        error "setFrameKey: -key must be 32 bytes"
    }
    Dispatch SetFrameKey $ring {*}$opts
    return
}

proc ::tacky::media::setFrameKeyIndex {ring args} {
    Dispatch SetFrameKeyIndex $ring {*}[KeyArgs setFrameKeyIndex $ring {*}$args]
    return
}

proc ::tacky::media::ratchetFrameKey {ring args} {
    Dispatch RatchetFrameKey $ring {*}[KeyArgs ratchetFrameKey $ring {*}$args]
    return
}

proc ::tacky::media::setSifTrailer {ring args} {
    variable Rings
    NeedCapability frameCryptor setSifTrailer
    if {![info exists Rings($ring)]} { error "setSifTrailer: no key ring $ring" }
    Dispatch SetSifTrailer $ring {*}[dict merge {-trailer ""} $args]
    return
}

proc ::tacky::media::closeKeyRing {ring} {
    variable Rings
    if {![info exists Rings($ring)]} return
    unset Rings($ring)
    catch {Dispatch CloseKeyRing $ring}
    return
}

proc ::tacky::media::setFrameCryptor {pc track args} {
    variable PcCb
    variable Rings
    NeedCapability frameCryptor setFrameCryptor
    set opts [dict merge {-ring "" -participant "" -direction "" -mid "" -enabled 1} $args]
    if {![info exists PcCb($pc)]} { error "setFrameCryptor: no such pc $pc" }
    if {![info exists Rings([dict get $opts -ring])]} {
        error "setFrameCryptor: no key ring [dict get $opts -ring]"
    }
    if {[dict get $opts -participant] eq ""} {
        error "setFrameCryptor: -participant required"
    }
    if {[dict get $opts -direction] ni {send recv}} {
        error "setFrameCryptor: -direction must be send or recv"
    }
    dict set opts -enabled [expr {[dict get $opts -enabled] ? 1 : 0}]
    Dispatch SetFrameCryptor $pc $track {*}$opts
    return
}

# ==========================================================================
# Device enumeration (process-global, not tied to a pc)
# ==========================================================================

proc ::tacky::media::enumerateAudioDevices {args} {
    set opts [dict merge {-command ""} $args]
    if {[dict get $opts -command] eq ""} {
        error "enumerateAudioDevices: -command required"
    }
    Dispatch EnumerateAudioDevices {*}$opts
    return
}

proc ::tacky::media::enumerateCameras {args} {
    set opts [dict merge {-command ""} $args]
    if {[dict get $opts -command] eq ""} {
        error "enumerateCameras: -command required"
    }
    Dispatch EnumerateCameras {*}$opts
    return
}
