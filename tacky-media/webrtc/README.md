# webrtc — tacky_media.h over libwebrtc

`libtackymedia_webrtc.so`: the second implementation of `include/tacky_media.h`,
over the prebuilt libwebrtc, beside the libdatachannel one in `src/`. A host
links either and calls the same functions. It exports the `tacky_media_*`
functions of the header and the test hooks of `src/test_hooks.h`, nothing
else; libwebrtc and its bundled libc++ stay private, so it loads next to
libstdc++ (Qt). It has no soname: a host loads it by path.

This directory is the previous wrapper over libwebrtc, imported with its
history and given the header's functions and events; the libwebrtc side --
threads, observers, the data-channel glare rule and receive budget, the
camera's fan-out, the microphone gain policy, the frame stream writer -- is
what it was.

## What differs from libtackymedia

Both keep the header; where the header leaves room, this one does:

- Capabilities: `sharedCapture`, `preview`, `iceRestart` and `renegotiate`
  (one camera for the process, held while any sender with its video on or
  any preview uses it, and closed off the ops' lock when the last lets go; a
  sender with its video off sends black, 5 frames a second;
  libwebrtc answers a second offer with new ICE credentials; a video track
  added to a pc that is up and a new offer, or a remote offer adding or
  rejecting a video m-section, renegotiate, and a rejected or removed one
  lets its camera and incoming stream go; offers that cross roll back, as
  `enable_implicit_rollback`); and on desktop Linux `screenCapture`
  (`src/screen_portal.cc`: xdg-desktop-portal's ScreenCast over libdbus-1
  and the PipeWire node it opens, both loaded with dlopen when a screen is
  first asked for, so the library needs neither to link or load; the pod
  and portal formats are written out in `src/screen_pod.h`, its own ctest;
  `TACKY_MEDIA_WEBRTC_FAKE_SCREEN=1`, or `end:<ms>`, stands a synthetic
  screen in for the suites); no `autoAnswer` (the callee calls
  `tacky_media_set_local_description` for its answer) and no `sdpSanitize`
  (`TACKY_MEDIA_FLAG_SANITIZE_SDP` is accepted and changes nothing), and no
  `dataBackpressure` (below). `tacky_media_status.name` is `webrtc`.
- `tacky_media_restart_ice` (an optional symbol, as
  `tacky_media_set_screen_parent`): the pc's next offer is under new ICE
  credentials (`PeerConnection::RestartIce`), for a caller whose media
  path broke.
- `tacky_media_republish_track` (an optional symbol): one of our tracks on
  a new line in the next offer, for an SFU publisher whose track was taken
  down and is let in again. libwebrtc keeps a line's SSRCs for good once it
  sent, inactive or not, and an SFU knows a track by them; LiveKit's own
  client publishes on a new line each time too.
- ABI 1.11: `tacky_media_set_screen_enabled` (optional), the screen
  track's picture on or black with the capture kept, for a call on hold;
  `tacky_media_set_own_line` (optional), a video track never on a line the pc
  has, where the caller asks for it
- ABI 1.10: `screenTrack`, where `screenCapture` is
  (`tacky_media_add_screen_track`, `tacky_media_remove_track`, optional
  symbols): the shared screen on a send-only video track of its own beside
  the camera's, added and removed while the pc is up. The track sits on a
  relay source of its own (`ScreenRelay`, `src/video.cc`), so it exists
  under the caller's name before a screen is picked;
  `tacky_media_attach_video_sender` with `screen` makes the relay one more
  sink of the process's one capture, and removal takes the sink off, lets
  the capture go and removes the sender (its line inactive in the next
  offer; a later share is a new line, as LiveKit's clients publish). The
  camera's sender, `tacky_media_set_video_enabled` and
  `tacky_media_set_video_device` are untouched; a pc has one screen, on that
  track or on the camera's sender, never both. A capture that will not start
  or that ends is `deviceLost` kind camera id `screen`.
- ABI 1.8: `simulcast` (`tacky_media_set_video_layers` 2 or 3, an
  optional symbol): the next video track added goes as that many layers, rids `q`, `h`, `f`
  lowest first, each half the size of the next
  (`AddTrack` with `RtpEncodingParameters`), named in the offer
  (`a=rid`, `a=simulcast:send`); the frame transform sees every layer's
  frames. A track answering an offer keeps one layer.
- ABI 1.7: `tacky_media_pc_stats` also fills the loss (inbound
  packetsLost summed, and remote-inbound's for ours), the inbound audio's
  jitter, the round trip (the selected pair's currentRoundTripTime, else
  RTCP's) and the video frames encoded and decoded with the largest
  received picture's size and rate, all from the same GetStats.
- ABI 1.6: `frameTransform` (`src/transform.cc`: a
  `FrameTransformerInterface` on every sender and receiver of a pc once a
  transform is set, each frame through the caller's function under the
  pc's lock, so a clear or a close waits for the call running);
  `multiReceive` (a stream per remote video track attached);
  `recvonlyOffer` (a remote line marked sendonly or inactive gets no track
  of ours, nor does a second video line once one sends our camera; audio
  lines a description stops leave the pc's tracks) and `sendonly`;
  `tacky_media_set_codec_preference` through `SetCodecPreferences`. A second
  camera sender per pc is not there (one camera per pc; the screen's own
  track is ABI 1.10's, above); the contract suite plays an SFU's several
  video lines through a test hook.
- Codecs: audio `opus`, video `vp8 vp9 av1` (H.264 is off in the prebuilt);
  payload types are libwebrtc's defaults, 111 opus 48000/2, 96 VP8, 98 VP9,
  35 AV1. The SDP is libwebrtc's own: every codec it has, with header
  extensions and transport-cc.
- The audio device module is the process's, and plays every remote audio
  track by itself: `tacky_media_attach_audio` checks the track and sets the
  devices and levels, `tacky_media_set_audio_device` moves every pc's audio.
  Mute is the track disabled; the OS microphone level is written only for a
  new positive level (`src/mic_gain.h`). An id the module does not know, or
  that will not open, is `deviceFallback`, as at attach. `deviceLost` comes
  from a watch of the module (`src/audio_watch.h`, `.cc`, since 2026-12-07):
  the module forwarded through one that counts its audio callbacks, and a
  side libwebrtc started whose callbacks stop for 2 s (Windows' render
  thread ended by a resume's invalidated endpoint, Playing() still true), or
  that no longer runs, is stopped, its device chosen again (the one picked,
  else the default, on Windows the communications endpoint as it is now),
  initialised and started. A first restart that heals it says nothing; one
  that did not is `deviceLost` on every pc with audio, once, and the
  restarts go on (1 s doubling to 10 s) until the sound is back. Not on
  Android, which routes its own audio.
- A sound server that restarts (Linux; since 1.5.0-rc1) takes libwebrtc's
  PulseAudio module with it, which connects once in its life. The watch puts
  a new module in its place, for the same call: a thread of its own asks for
  a server (at once, then 500 ms doubling to 3 s, for as long as a pc is
  open), connects a new module to the one that answers, gives it up to 3 s
  to list its devices, and hands it to the worker thread, which opens the
  devices picked, or the default with a `deviceFallback` for one no longer
  there, and starts the sides that ran. Nothing of the call's waits
  meanwhile: a side started or stopped, a device picked and a microphone
  level set without a server are noted and done on the next. The level set
  last is written again when the server comes back with the microphone at
  full; one that remembers it is left alone. libwebrtc's PulseAudio module
  has no device ids, so an id is a place in the list
  `tacky_media_enumerate_audio_devices` gave last (or, never asked, in the
  module's own at the pick), and the device is found again by its name; a
  place picked without a server and with no list to name it gives way to the
  default, it could be any device's. The call's end ends the module the
  thread is making too (`SoundServer::End`), so a server that hangs after it
  answered holds up no hang-up. A call that began without its server gets it the same
  way.
- When no platform module
  opens at all (no sound server), libwebrtc's dummy stands in so calls still
  connect; it moves no audio, so every `tacky_media_attach_audio` says
  `error op attachAudio kind capture` and `kind playback fatal 0`, and the
  stats' audio sides are 0.
- `tacky_media_peer_config.bind_address` is ignored: libwebrtc gathers on
  every interface it uses (loopback not among them).
- The peer's tracks are named by libwebrtc's track id (the peer's msid).
- `tacky_media_set_local_description` makes libwebrtc's implicit
  description (offer or answer by the signaling state); the `sdp` argument
  is not applied. A data pc's first `tacky_media_open_data_channel` makes the
  offer by itself, as libdatachannel does, and a later
  `tacky_media_set_local_description` other than `answer` is then a no-op.
- Incoming data messages: no `dataBackpressure`
  (`TACKY_MEDIA_CAP_DATA_BACKPRESSURE`, ABI 1.2). libwebrtc hands each
  message to the channel's observer as it arrives and has no way to pause
  it, so messages cannot wait in the engine with the peer held back by flow
  control, as they do in libdatachannel. They wait in the backend's queue,
  counted against the channel's receive budget (16 MiB,
  `src/recv_budget.h`); past it the channel is closed with
  `error op dataChannel fatal 1`, after an unbroken prefix of the stream. A
  host that stops polling for long loses the transfer, never a piece of it:
  it must poll at the pace of the wire.
- `tacky_media_pc_stats` counts RTP (libwebrtc's stats, at most 5 s for its
  answer) and reports the selected candidate pair in attribute form.
- A preview that finds no camera says `error op openPreview fatal 1` under
  its name, which stays taken until `tacky_media_close_preview`.

## Threads

libwebrtc's network, worker and signaling threads, its device module and
factory, and the shared camera are one engine for the process: the first
`tacky_media_open` starts it, the last `tacky_media_close` stops it, and every
backend open in between uses it. The factory and its device module live only
while a pc is open: the first `tacky_media_create_peer` makes them and the
last pc's close drops them (and stops the module's watch), so a host with no
call holds no audio device; `tacky_media_enumerate_audio_devices` with no pc
makes a module of its own for the list and drops it. Each backend has its
own event queue, pcs and frame directory.

The queue is `src/common.c`'s, the libdatachannel implementation's own:
libwebrtc's threads only copy what they have into an item and push it;
`tacky_media_poll` on the caller's thread, or the backend's thread with
`TACKY_MEDIA_FLAG_EVENT_THREAD`, delivers it. An item is addressed by its
pc's tag through a registry, and a tag leaves the registry before its pc is
torn down, so a libwebrtc callback that comes after the pc (or its backend)
closed finds nothing and is dropped.

Every call that touches a pc or the engine holds one lock (`g_ops`), so
calls run one at a time from whatever thread the host makes them: the
engine and the camera are the process's. It is never held while the event callback runs and never
taken on a libwebrtc thread, so a call may wait on one of them (the
device module's calls on the worker, `SetRemoteDescription`'s offer, which
waits up to 5 s for the description to apply before sending on the offered
lines, `GetStats`). The enumerations run without it: PulseAudio's round
trips and the V4L2 scan took seconds on some systems.

The audio log is the one periodic job: every 10 s, on the signaling thread,
one line per pc on incoming audio and one on the device's playout delay, to
the host's `on_log` (prefix `webrtc: `), which takes libwebrtc's log and the
frame stream writer's, never stderr. libwebrtc's info and verbose lines are
the host's debug (a host at info sees its warnings and errors only).

## Test hooks

`src/test_hooks.h`, exported as `tacky_media_test_*`, are for
`tests/test_contract.c`'s `hooks`: `tacky_media_test_drive` queues any event
as if libwebrtc had made it, `tacky_media_test_recv_cap` lowers the receive
budget of new channels, `tacky_media_test_camera` reports the shared camera
and `tacky_media_test_streams` a pc's frame counts; a pc's RTP counters are
`tacky_media_pc_stats`'s.

On Linux libwebrtc's PulseAudio module gets libpulse through
`src/pulse_guard.cc` (the library is linked with `--wrap=dlsym`): the module
waits without end, under its lock, for a stream to become ready, so one the
sound server refused or failed hung libwebrtc's worker thread and every later
call (issue #106). Such a stream now counts as started and moves nothing, and
the device watch restarts it and says the device is lost. The guard also
notes when a module's connection ends, for the watch to replace the module,
and gives it empty names where a server just up has no default device yet,
which crashed it. And it copies a recording's data
at the peek: the module kept libpulse's shared memory across threads, and a
server that went in that moment left both waiting for each other.
`test_contract_webrtc_pulse` plays it over a libpulse of its own
(`tests/fakepulse.c`), and `make test-sound-server`
(`../tests/test_sound_server.c`, in the `sound` image, by hand) kills and
starts a real PulseAudio and a real PipeWire under a call. Look at the guard again with every libwebrtc pin.

A video sender with a frame transform sends from a task queue of its own in
libwebrtc, and a call closed while a transformed frame waited there let that
queue go on its own thread, which joined itself and aborted the process. The
engine's `Environment` makes that queue through `src/transform_queue.cc`,
which parks one deleted from itself and ends its thread with the next such
queue, or before `tacky_media_close` of the last backend returns.
`test_contract_webrtc transform_close` closes calls with frames waiting. The
queue is known by its name, `VideoFrameTransformerQueue`: look at it, too,
with every libwebrtc pin (the test fails when the name is another).

`TACKY_MEDIA_WEBRTC_DUMMY_AUDIO=1` puts a null audio module in place of the
platform's (`src/null_adm.cc`; a container has no sound server): one device
each way, "null", which takes silence in and plays out on a 10 ms clock, as
rtc-ma's null backend does, so audio really flows over libwebrtc and the
stats say it runs (libwebrtc's own dummy moves nothing, and the prebuilt
carries no TestAudioDeviceModule). `TACKY_MEDIA_WEBRTC_TONE_AUDIO=HZ` (since
1.3.0-rc7) is the same module recording a sine of HZ at a quarter of full
scale instead of silence, for a rig whose receiver must tell decoded sound
from nothing (an encrypted SFU call's end to end). Both are test switches:
nothing in libtacky or an app sets them, the microphone is never opened
while one is set, and the backend says so in its log (a warning) -- an
environment left with one by hand is visible there. And `TACKY_MEDIA_WEBRTC_FAKE_CAMERA=1`, or the camera id
`test`, opens a synthetic 640x480 camera; the value `none` is a machine whose
cameras do not open (all but the id `test`), and `stall:<ms>` one whose
camera takes that long to close.

## third_party/

Not in git. The repository's `webrtc.mk` fetches and checksums each piece
and symlinks it in here under the names below (`make webrtc-stage`);
building this directory standalone means unpacking them by hand instead.

The four webrtc archives are assets of one release,
<https://github.com/shiguredo-webrtc-build/webrtc-build/releases/tag/m154.8037.1.1>.
Chromium's clang comes from
<https://commondatastorage.googleapis.com/chromium-browser-clang/Linux_x64/clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz>
(`third_party/update.py`, Chromium's own script, downloads that same package);
the macOS build takes the `Mac_arm64` package of the same name, since the
compiler has to run on the machine doing the building.
xwin is <https://github.com/Jake-Shadle/xwin/releases>, and its splat writes the
MSVC CRT and Windows SDK into place. The libc++ sources are
<https://chromium.googlesource.com/external/github.com/llvm/llvm-project/libcxx>,
`.../libcxxabi` and `https://chromium.googlesource.com/chromium/src/buildtools`.

- `webrtc/`: shiguredo webrtc-build m154.8037.1.1,
  `webrtc.ubuntu-22.04_x86_64.tar.gz`, sha256
  `e750206be6eed2b8b3dd91bd497112eb104a77fa9fafde6fa8d1fb126b8b2201`
- `webrtc-android/`: the same release's `webrtc.android.tar.gz`, sha256
  `4bd95b1d850613d54921e4daeddce5a248c8dc68e1570d1f1f65fa94f2fc48df`
- `webrtc-windows/`: the same release's `webrtc.windows_x86_64.zip`, sha256
  `7ed43bad348830f8d70e8d2be414274aa5bd07c0838cb8086162990c8c8671c9`
- `webrtc-macos/`: the same release's `webrtc.macos_arm64.tar.gz`, sha256
  `ece889e21009d7c545d61bfcd5f86a73b632744c5c398501a9a18421c1bd94b3`
  (its `Frameworks/WebRTC.xcframework` is not unpacked: the library links
  `lib/libwebrtc.a`, as on every other platform)
- `xwin/`: the MSVC CRT and Windows SDK, from xwin 0.10.0:
  `xwin --accept-license --arch x86_64 splat --output third_party/xwin`
- `clang/`: Chromium clang `clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz`,
  sha256 `86d53b33007a35695645e3867589a20f6f8aeedd146331e1a2ec8fd371e05ea2`
  for `Linux_x64`, `50946ba4d9fef901a4a5f7cbf3893103ef4c82c569d088082f5497c7ae038515`
  for `Mac_arm64`
- `libcxx/`, `libcxxabi/`: sources at the commits in `webrtc/VERSIONS`
- `buildtools-libcxx/`: `third_party/libc++` from buildtools at the commit in
  `webrtc/VERSIONS`

## Build

    cmake -S . -B build -G Ninja
    cmake --build build

in the repository's image (`docker/run.sh linux ...`; `make webrtc` does this
into `_build/webrtc`): a host build takes the host's glibc floor. Chromium's
clang compiles it all, against the libc++ the archive was built with; it
compiles `../src/common.c` in, with `../include` and `../src` on the include
path. The video frame stream writer is this directory's own (`framestream/`,
rtc-mv's wire format): nothing of rtc-mv is linked.

`-DWEBRTC_ANDROID_NDK=<ndk>` builds for Android arm64-v8a against
`third_party/webrtc-android`. The app must ship
`webrtc-android/jar/webrtc.jar`, load the library with `System.loadLibrary`,
and call `org.webrtc.ContextUtils.initialize` before `tacky_media_open`: audio
and the camera go through libwebrtc's Java classes. `JNI_OnLoad` and the
archive's `Java_*` natives are exported beside `tacky_media_*`.

`-DWEBRTC_MACOS=ON` builds `libtackymedia_webrtc.dylib` for macOS arm64
against `third_party/webrtc-macos`. It runs on a Mac and nowhere else:
`src/macos_camera.mm` is Objective-C++ against AVFoundation, which is the
camera on this platform because libwebrtc's own `modules/video_capture` has
no macOS implementation at all. The link takes `ld` from `xcrun` by absolute
path -- an older ld64 earlier on PATH does not synthesise the
`_objc_msgSend$` stubs this clang emits -- and the app that loads the
library must be a bundle whose Info.plist carries `NSCameraUsageDescription`,
or macOS refuses the camera without ever asking the person. `src/common.c`
asks for `pthread_condattr_setclock`, which macOS does not have: that wants
a fix there before this branch builds.

`-DWEBRTC_WINDOWS_SDK=third_party/xwin` builds `libtackymedia_webrtc.dll`
with clang-cl against the static MSVC runtime; it imports only system DLLs.
It is pending: `src/common.c` is pthreads, which that runtime does not have,
so the branch needs a pthreads for it (winpthreads built against the MSVC
runtime, or a shim over SRWLOCK and CONDITION_VARIABLE) first.

## Tests

    ctest --test-dir build --output-on-failure

runs the three C++ programs of `tests/`, which need no libwebrtc: each holds
a header of `src/` to its contract. `fanout_test.cc`: the camera's fan-out to
its sinks (`src/fanout.h`, what libwebrtc's VideoBroadcaster does) returns
from `RemoveSink` only once no delivery to that sink is in progress, since
`PeerConnection::Close` destroys the encoder straight after detaching it.
`mic_gain_test.cc`: mute and hold never write the OS microphone level
(`src/mic_gain.h`). `mic_gate_test.cc`: a call that comes up muted sends
nothing of the microphone (`src/mic_gate.h`). `recv_budget_test.cc`: the receive budget counts what
waits for the host, trips once and refuses after (`src/recv_budget.h`).

The library itself is held to the header by the repository's C tests
(`tests/`, built against it by path: `make test-webrtc`), the same programs
that test libtackymedia, with the hooks above for what only this one has.
