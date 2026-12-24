# tacky-media

A WebRTC media stack as a C library. Peer connections, ICE, DTLS-SRTP and
SCTP data channels come from [libdatachannel](https://libdatachannel.org/);
the audio engine (miniaudio devices, Opus, a jitter buffer) and the video
engine (a V4L2 camera, VP8 over libvpx, a frame stream a renderer reads) are
this repository's own. One C11 header, `include/tacky_media.h`, is the whole
API: RTCPeerConnection-shaped, every call asynchronous, every outcome an
event. Programs that use it are *hosts*; none of them speaks libdatachannel,
Opus or libvpx itself.

- **a C program**, or anything that binds C: links `libtackymedia` (shared or
  static) and includes `tacky_media.h` ("From C" below).
- **a host that loads by path**: resolves the header's functions from
  either implementation, `libtackymedia.so.1` or
  `libtackymedia_webrtc.so`, with `dlopen` and `dlsym`, so one binding of
  the header serves both ("From a host's build").

History: until v0.2 this directory carried Tcl bindings of its engines
(`ext/`), which moved to libtacky as `ext/another_rtc` and gave way there to
one Tcl binding of the header, `ext/media`, on 2026-10-07; the
libwebrtc implementation in `webrtc/` was libtacky's Tcl extension
`libtacky_webrtc.so` until the same day. Since then nothing here is Tcl.

Release 0.3.0 (tag `v0.3.0`; ABI 1.1). The C ABI
is versioned apart, 1.1 (`TACKY_MEDIA_ABI_MAJOR.MINOR`, the soname's
major): a program built against 1.y runs on any 1.z with z >= y, whatever
the release. Licence GPL-3.0-or-later
(`LICENSE`). This directory was the another-rtc repository until 2026-10-07
(libanother_rtc, `another_rtc.h`, the `another_rtc_` prefix) and fartc
(fucking awesome rtc) before that: the name is what it sounded like, we
fart on WebRTC ☺. Until 2026-10-05 the code was
`tacky-media/` in libtacky; its history came along with `git subtree split`.

## Architecture

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| `include/`, `src/` | C | libtackymedia: the C API over libdatachannel, rtc-ma and rtc-mv | 2,352 | 2,431 | C 100.0 % lines |
| `rtc-ma/` | C, CMake | the audio engine: miniaudio devices, Opus, the jitter buffer, RTP | 2,253 | 2,632 | C 99.9 % lines |
| `rtc-mv/` | C, CMake | the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams | 2,972 | 3,529 | C 98.8 % lines |
| `webrtc/` | C++, C, CMake | libtackymedia_webrtc: the same C API over libwebrtc, with its frame stream writer | 3,850 | 271 | -- |
| everything else | make, Python, CMake, sh, Docker | the Makefile, the CMake projects, docker/, tools/ | 1,402 | 0 | -- |
| **total** (without *everything else*) | C 8,251 · C++ 2,598 | | **11,427** | **8,863** | C 99.5 % lines |

*code*: lines of code, without blank lines, comments, the vendored sources (libdatachannel, speexdsp, miniaudio); the total counts the components alone, by language in its second column, and leaves the *everything else* row out. *tests*: the lines of test code that exercise the component. *coverage*: the lines of the component's C that `make coverage` ran, on 2026-10-05 at commit `780be5a`.
<!-- /stats:architecture -->

| path | what |
|---|---|
| `include/tacky_media.h`, `src/tacky_media.c` | the C API and libtackymedia: the peers, tracks and data channels over libdatachannel's C API, the engines attached to them, one event queue |
| `rtc-ma/` | the audio engine, a C library (`rtcma.h`): capture and playback devices through miniaudio, Opus, RTP in and out, the speexdsp jitter buffer |
| `rtc-mv/` | the video engine, a C library (`rtcmv.h`): the V4L2 and synthetic cameras, VP8 encode and decode, RTP packetisation with NACK, PLI and REMB, the frame stream and its reader |
| `CMakeLists.txt`, `cmake/` | libtackymedia's CMake project, its archive merge and `tacky_media.pc` |
| `tests/` | libtackymedia's tests; the engines' are in their own `tests/` |
| `third_party/libdatachannel` | the submodule (v0.24.6, unpatched); `patches/` the one LibreSSL patch |
| `Makefile`, `webrtc.mk`, `docker/` | the build, on the host or in this repository's own images |
| `tools/` | coverage and statistics scripts |

How the pieces fit: a host opens a *backend* with one event callback, creates
*peer connections* by name, adds *tracks* and *data channels* to them, and
hands SDP and ICE candidates in and out through its own signalling. Audio
tracks are attached to rtc-ma, which decodes into a playback device and
encodes a capture device; video tracks to rtc-mv, which decodes into a frame
stream in `frame_dir` (a Unix socket a host's renderer connects to) and
encodes a camera. libdatachannel's, rtc-ma's
and rtc-mv's threads only queue; events are delivered on the thread that
calls `tacky_media_poll`, or from a thread of the library's own.

## Supported features

Status, per feature:

- 🔴 **TODO**: not implemented yet (at most stubbed or referenced).
- 🟡 **WIP**: implemented but not finished, or not fully covered by tests.
- 🔵 **MOSTLY**: implemented and its tests pass, but not verified by hand against other WebRTC stacks and real devices on every platform.
- 🟢 **DONE**: verified and stabilised. Only a maintainer sets this, by hand.

| Area | Feature | Status |
|---|---|---|
| Peers | **Offer, answer, trickle ICE.** `tacky_media_set_local_description` makes the offer (or the answer to a remote offer, by itself: `autoAnswer`); candidates arrive as `iceCandidate` events and go in with `tacky_media_add_remote_candidate`. Roles AUTO, OFFERER, ANSWERER. STUN and TURN servers per pc, a bind address for ICE. | 🔵 MOSTLY |
| Peers | **ICE restart.** libdatachannel has none; `TACKY_MEDIA_CAP_ICE_RESTART` is 0. | 🔴 TODO |
| Peers | **SDP sanitising.** `TACKY_MEDIA_FLAG_SANITIZE_SDP` strips `extmap`, `extmap-allow-mixed` and `transport-cc` from local SDP for peers that choke on them. | 🔵 MOSTLY |
| Peers | **Pre-added tracks.** A multi-line remote offer gets a track of ours per line, the peer's line cut to the one codec we decode, direction mirrored, reported as `track` events before the answer. | 🔵 MOSTLY |
| Peers | **Stats.** Per-pc states, the selected candidate pair, the open sides (an audio side whose device was lost counts as not running) and data counters; RTP packet counters, and ABI 1.7's loss, jitter, round trip and video frame fields, are -1 (rtc-ma and rtc-mv do not expose them). | 🟡 WIP |
| Audio | **Opus, stereo, 48 kHz** as payload type 111, both directions, over rtc-ma's RTP; a speexdsp jitter buffer on receive. | 🔵 MOSTLY |
| Audio | **Devices.** Enumeration, selection and hot swap of capture and playback devices, per-kind volume, stable device ids across backends; an unknown id opens the default and says `deviceFallback`; a side no device serves is advisory; a device that stops by itself mid-call (a pinned headset unplugged, the stream killed or stalled, a resume from sleep) is restarted by the backend (`src/audio_recover.h`, since 2026-12-08: reopened on its device, a pinned one gone giving way to the default with `deviceFallback`), quietly when the first restart heals it; one that did not says `deviceLost` once and the restarts go on, 1 s doubling to 10 s; `tacky_media_set_audio_device` moves the side at once. | 🔵 MOSTLY |
| Audio | **Headless.** rtc-ma's test build runs on miniaudio's null backend, which is how every suite runs in a container; the shipped engine never carries it. | 🔵 MOSTLY |
| Audio | **Echo cancellation, noise suppression.** None: miniaudio has none and nothing is added. | 🔴 TODO |
| Video | **VP8 over libvpx**, payload type 96, 90 kHz, with NACK, PLI, CCM FIR and REMB; keyframes on request, throttled; the encoder retuned to the peer's REMB. | 🔵 MOSTLY |
| Video | **Cameras.** V4L2 on Linux with enumeration, selection and hot swap (a swap that fails keeps the camera it had), and a synthetic test camera (`RTCMV_CAMERA=test`). No camera on Windows yet: receive-only there. | 🟡 WIP |
| Video | **Frame streams.** Decoded I420 frames into a shared-memory ring behind a Unix socket in `frame_dir`, with a reader (`rtc-mv/src/rtcmv_stream_reader.c`); the `videoChannel` event names the stream. A frame *callback* in the C API, for a host that renders in-process, is not there yet. | 🟡 WIP |
| Video | **Shared capture, preview.** Since 1.2.0 every pc's sender on one camera (same device, size and rate) shares one capture of it (`rtc-mv/src/rtcmv_camshare.c`: started with the first sender, stopped with the last, each frame to every sender, a camera lost told to all), so a mesh group call's camera reaches every leg where a V4L2 device's one streaming owner kept it to the first; `sharedCapture` is 1. Each sender keeps a preview stream of its own (`videoChannel direction preview`). Missing: `tacky_media_open_preview` (a preview with no pc) answers `TACKY_MEDIA_E_UNSUPPORTED`, `preview` 0; the microphone is still opened per pc (shared by PipeWire, PulseAudio and ALSA's dmix/plug, not by a bare `hw:` device). | 🟡 WIP |
| Data | **Data channels.** A data pc (one channel, no media) with open, close, binary messages, the buffered amount and `dataLow` pacing; incoming messages wait in libdatachannel until the host polls, so a host that stalls holds the peer back through SCTP flow control instead of buffering without bound; a closed channel is replaced by the next one (glare handled as libwebrtc does). | 🔵 MOSTLY |
| Host | **Events and threads.** One callback per backend; delivery on the polling thread by default (`tacky_media_poll`, `tacky_media_poll_fd` for a host's own loop) or from the library's thread (`TACKY_MEDIA_FLAG_EVENT_THREAD`); calls from any thread and from inside the callback; no event of a pc after `tacky_media_close_peer` returns. | 🔵 MOSTLY |
| Host | **Logging.** One process-wide sink for libdatachannel's, rtc-ma's, rtc-mv's and the library's lines, with a level. | 🔵 MOSTLY |
| Host | **Linking.** `libtackymedia.so.1` (engines, Opus and libvpx inside, only `tacky_media_*` exported, RUNPATH `$ORIGIN`) and `libtackymedia.a`, both against a shared libdatachannel; `tacky_media.pc`. No CMake package config yet. | 🟡 WIP |
| Platforms | **Linux** (x86-64; glibc) built and tested in the container. **macOS** builds on the host with Xcode's toolchain (miniaudio's CoreAudio; no camera backend). **Windows x64** cross-built as `libtackymedia.dll` (`win-lib`), receive-only video, not run here. No Android or iOS build of this stack: libtacky's mobile builds use its libwebrtc backend. | 🟡 WIP |
| Peers | **ABI 1.6: frame transform, several tracks per pc, codec choice.** `tacky_media_set_frame_transform` (every encoded frame through a caller's function), `multiReceive`, `recvonlyOffer`, `sendonly` and `tacky_media_set_codec_preference` are the webrtc implementation's (`webrtc/README.md`); here the two functions answer `TACKY_MEDIA_E_UNSUPPORTED` and the four flags are 0. | 🔴 TODO |
| Host | **Either implementation by path.** Both libraries export the same `tacky_media_*` functions and nothing else of the header's, so a host that resolves them by name from a path takes either one; `tacky_media_abi_version` before `tacky_media_open` tells it the ABI it got. | 🔵 MOSTLY |

## Status and tests

<!-- stats:summary -->
11,427 lines of code and 8,863 lines of tests (the table under Architecture); 41 test cases defined (below). Coverage: C 99.5 % lines (the `make coverage` run on 2026-10-05 at commit `780be5a`).
<!-- /stats:summary -->

`make test` runs the engines' ctest suites and libtackymedia's, all
headless (a host's binding suites run in the host): audio on miniaudio's null backend, video on the synthetic camera,
a loopback call between two backends in one process (offer/answer and
trickle ICE through the events, audio both ways, video one way read back
off the frame stream, a data channel round trip, every refusal and error
event, close in every order). Nothing here has been verified by hand
against other WebRTC stacks on every platform, which is why no row above is
DONE. On 2026-10-05, in the Linux image:

| suite | what ran | result |
|---|---|---:|
| rtc-ma (ctest, `-LE audible`) | the engine's headless tests on the null backend | 10 of 10 passed |
| rtc-mv (ctest, `RTCMV_CAMERA=test`) | the engine's tests on the synthetic camera | 20 of 20 passed |
| libtackymedia (ctest) | `test_tacky_media`, `test_tacky_media_shared` | 2 of 2 passed |
| `win-lib`, `win-verify` | `libtackymedia.dll` over `libdatachannel.dll`, PE32+ x86-64, system imports only | built, verified |

`make coverage` the same day: libtackymedia 100.0 % of its lines, rtc-ma 99.9 %, rtc-mv 98.8 %, 99.5 % over the 4,184 lines of our C (the per-component column above).

The figures in the tables are generated by `tools/stats.py` (`make docs`);
the coverage ones come from the last `make coverage` (`make docs
COV=_build/linux/cov` after one), whose per-file table `coverage-report`
prints and whose never-run lines are `COV_DIR/c/<tree>.missed`. The test
cases the tree defines, per suite family (a C test program is one ctest
case):

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| C: libtackymedia (tests/, ctest programs) | 3 | 3 |
| C: rtc-ma (ctest programs) | 15 | 15 |
| C: rtc-mv (ctest programs) | 23 | 23 |
| **total** | **41** | **41** |
<!-- /stats:tests -->

## How to use it

### From C: tacky_media.h

Every call returns at once with `TACKY_MEDIA_OK` or a negative
`TACKY_MEDIA_E_*` and never blocks on the network; a negative return is a
refusal (a NULL or closed pc, a bad argument, out of turn) with nothing
queued. The outcome comes as events: one callback per backend, given to
`tacky_media_open`, receives a `tacky_media_event` per happening
(`localDescription`, `iceCandidate`, `gatheringState`, `connectionState`,
`track`, `videoChannel`, `deviceFallback`, `error`, `dataChannel`,
`dataMessage`, `dataLow`), its strings valid during the call. The header
documents every function and every event field.

| what a host does | functions |
|---|---|
| open and close a backend | `tacky_media_open` (`tacky_media_config`: the event callback, a log sink, `frame_dir`, flags), `tacky_media_close` |
| ask what it can do | `tacky_media_capabilities`, `tacky_media_capability`, `tacky_media_codecs`, `tacky_media_payload_types` |
| make and tear down a peer | `tacky_media_create_peer` (`tacky_media_peer_config`: ICE servers, a data pc, the role, no video, a bind address), `tacky_media_close_peer` |
| negotiate | `tacky_media_add_track`, `tacky_media_set_local_description`, `tacky_media_set_remote_description`, `tacky_media_add_remote_candidate` |
| send data | `tacky_media_open_data_channel`, `tacky_media_send_data`, `tacky_media_buffered_amount`, `tacky_media_close_data` |
| hear and speak | `tacky_media_attach_audio`, `tacky_media_set_audio_device`, `tacky_media_set_audio_volume`, `tacky_media_enumerate_audio_devices` |
| see and show | `tacky_media_attach_video_sender`, `tacky_media_attach_video_receiver`, `tacky_media_set_video_enabled`, `tacky_media_set_video_device`, `tacky_media_enumerate_cameras`; `tacky_media_open_preview`, `tacky_media_close_preview` (unsupported here) |
| run the loop | `tacky_media_poll`, `tacky_media_poll_fd`, `tacky_media_wakeup`, or `TACKY_MEDIA_FLAG_EVENT_THREAD` |
| look | `tacky_media_status_get`, `tacky_media_pc_stats`, `tacky_media_strerror`, the `*_name` functions for every enum |

An offer:

```c
#include <tacky_media.h>
#include <stdio.h>

static void on_event(void *user, const tacky_media_event *ev)
{
    (void)user;
    switch (ev->type) {
    case TACKY_MEDIA_EV_LOCAL_DESCRIPTION:   /* send it to the peer */
        printf("%s: %s\n%s", ev->pc, ev->u.local_description.sdp_type, ev->u.local_description.sdp);
        break;
    case TACKY_MEDIA_EV_ICE_CANDIDATE:       /* and each candidate */
        printf("%s: a=%s (mid %s)\n", ev->pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid);
        break;
    default:
        printf("%s: %s\n", ev->pc, tacky_media_event_type_name(ev->type));
    }
}

int main(void)
{
    tacky_media_config cfg = { .abi = TACKY_MEDIA_ABI_VERSION, .on_event = on_event };
    tacky_media_backend *b;
    if (tacky_media_open(&cfg, &b) != TACKY_MEDIA_OK) return 1;
    const char *stun[] = { "stun:stun.l.google.com:19302" };
    tacky_media_peer_config pcfg = { .ice_servers = stun, .ice_server_count = 1 };
    tacky_media_pc *pc;
    tacky_media_create_peer(b, "call-1", &pcfg, &pc);
    tacky_media_add_track(pc, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV);
    tacky_media_attach_audio(pc, "mic", NULL);          /* the default mic and speaker */
    tacky_media_set_local_description(pc, NULL, "offer");
    for (int i = 0; i < 30; i++) tacky_media_poll(b, 100);   /* 3 s of events, here */
    tacky_media_close(b);
    return 0;
}
```

**Linking.** `make install PREFIX=<dir>` installs `lib/libtackymedia.so.1`
(rtc-ma, rtc-mv, Opus and libvpx inside, only `tacky_media_*` exported,
RUNPATH `$ORIGIN`), `lib/libtackymedia.a` (the same objects in one archive),
the `libdatachannel.so*` both link, `include/tacky_media.h` and
`lib/pkgconfig/tacky_media.pc` (relocatable: its prefix is the file's own
place):

```sh
export PKG_CONFIG_PATH=<dir>/lib/pkgconfig
cc offer.c $(pkg-config --cflags --libs tacky_media) -Wl,-rpath,$(pkg-config --variable=libdir tacky_media)
cc offer.c $(pkg-config --cflags tacky_media) <dir>/lib/libtackymedia.a $(pkg-config --static --libs-only-L tacky_media) \
   -ldatachannel -lpthread -ldl -lm      # static: libdatachannel stays shared
```

On a Linux host `make install` runs in the container, where only this
checkout is mounted: give a `PREFIX` inside it (e.g. `_build/linux/stage`)
and copy from there, or install with `HOST=1` on a machine set up to build.

**Versioning.** `TACKY_MEDIA_ABI_MAJOR` changes with any incompatible change
(a function, a struct layout, an enum value, a meaning) and is the soname
(`libtackymedia.so.1`); `TACKY_MEDIA_ABI_MINOR` grows with additions only (a
function, an enum value, a field at the end of a struct passed with its
size). A program puts `TACKY_MEDIA_ABI_VERSION` in `tacky_media_config.abi`,
and `tacky_media_open` refuses another major or a later minor with
`TACKY_MEDIA_E_VERSION`; `tacky_media_abi_version()` says what the library
has. An event added in a minor reaches only a program whose
`tacky_media_config.abi` names that minor or later (1.1: `deviceLost`; a
1.0 program hears a lost device as the advisory `error op attachAudio`);
`tacky_media.h` keeps the list.

### From a host's build

A host builds this directory through its own make, as a sub-make (which
never starts a container of its own: it runs where the host's make runs):

```sh
make -C <this directory> install PREFIX=<its stage> BUILD_DIR=<its media build tree> \
     DL_DIR=<its download dir> LIBRESSL_PREFIX=<its LibreSSL prefix> JOBS=…
make -C <this directory> webrtc BUILD_DIR=… WEBRTC_PREBUILT=<its prebuilt dir>
```

and compiles against the staged `tacky_media.h`: linking `libtackymedia.so`,
copied beside it with the libdatachannel it links (RUNPATH `$ORIGIN`), or
loading `BUILD_DIR/webrtc/libtackymedia_webrtc.so` by path. A renderer of
the frame streams links rtc-mv's archive (`BUILD_DIR/rtcmv/librtcmv.a`) for
its reader. A host's own suites can link `src/tacky_media.c` and
`src/common.c` once more against `librtcma_testnull.a` (rtc-ma's null
backend) for an implementation that needs no sound card; `test`,
`test-webrtc`, `coverage-build`, `coverage-run` and `coverage-report` run
here the same way.

## Building

Where `make` runs depends on the machine, as in libtacky:

- **Linux**: in a container. On a Linux host every goal but `help` and
  `docs` starts this repository's build image through `docker/run.sh` and
  runs there, through `docker/in-image.sh` (one make per goal, the command
  line's variables passed along, every tree under `_build/linux`). The
  `win-*` goals run in the **windows** image instead, under `_build/windows`.
  Both share the tarballs in `_build/dl` and ccache's cache in `_build/.ccache`.
- **Windows**: cross-built in that windows image (`make win-lib`); there is
  no native Windows build.
- **macOS**: on the host, unchanged (`uname` is `Darwin`): Xcode's
  toolchain, the system's or a given LibreSSL, nothing in a container.

```sh
make                   # help: the goals, the variables, and where each goal runs
make lib               # libtackymedia.so.1 and libtackymedia.a into _build/linux/tacky_media
make install PREFIX=_build/linux/stage
make test              # the engines' and libtackymedia's ctest suites
make coverage          # the instrumented build, the suites, the per-file table
make docs COV=_build/linux/cov   # README.md's tables from that run (on the host)
make win-lib           # libtackymedia.dll, in the windows image, into _build/windows/lib
```

`make -n <goal>` on a Linux host shows the delegation
(`docker/run.sh docker/in-image.sh <goal> <vars>`). Nothing delegates when
make already runs in a container (`TACKY_MEDIA_IN_CONTAINER`, which
`docker/run.sh` sets, libtacky's `LIBTACKY_IN_CONTAINER`, or `/.dockerenv`
and `/run/.containerenv`), when it is a sub-make (libtacky's build calling
this Makefile), or with `HOST=1`, for a Linux machine set up to build
without containers. `docker/run.sh` also runs anything else in the image:
`docker/run.sh bash` for a shell, `docker/run.sh make lib test` for one make
with the default `BUILD_DIR=_build`, `docker/run.sh windows …` for the
windows image.

### The container engine

`docker/run.sh` takes `$CONTAINER_ENGINE` (a name or a path; the older
`CONTAINER_RUNTIME` too), else `podman`, else `docker` -- libtacky's own
choice, so both repositories use one image store. The command runs at `/src`
(this checkout, and only it, is mounted) as the invoking user: rootless
podman with `--userns=keep-id`, rootful docker or podman with
`--user uid:gid`, rootless docker as its mapped root, so nothing lands
owned by anyone else; `HOME` is `/tmp`. `TACKY_MEDIA_RUN_ARGS` adds `run` flags
(split on spaces), e.g. a LibreSSL prefix built elsewhere, or a ccache
directory shared with other builds:

```sh
TACKY_MEDIA_RUN_ARGS="-v /path/to/libressl/prefix:/opt/libressl:ro" \
    make lib LIBRESSL_PREFIX=/opt/libressl
TACKY_MEDIA_RUN_ARGS="-v /var/cache/ccache:/ccache -e CCACHE_DIR=/ccache" make lib
```

### The images

tacky-media builds in images of its own, one Dockerfile each under
`docker/`, built by `docker/run.sh` when the one in the engine's store is
missing or not the one its Dockerfile describes (the file's hash rides along
as a label):

| profile | image | from | what is in it |
|---|---|---|---|
| `linux` | `tacky-media-build:linux` | `docker/linux.Dockerfile` (Debian trixie, pinned by digest) | gcc, cmake, ninja, ccache, nasm, python3; no OpenSSL |
| `windows` | `tacky-media-build:windows` | `docker/windows.Dockerfile` (Rocky 9, the vault snapshot) | MinGW-w64 (Fedora's packages: gcc, posix threads, winpthreads-static), cmake, ninja, nasm, unzip, xwin 0.10.0 (the MSVC CRT and SDK for `win-webrtc`) |

The toolchains are the ones libtacky's own images carry for the same
sources (the same Debian digest, the same Rocky snapshot and MinGW
packages), so the engines built here and libtacky's bindings over them come
out of one compiler. `TACKY_MEDIA_IMAGE=<tag>` runs in another image with the same
toolchain and builds nothing. Nothing of libtacky is needed to build: only
this checkout, with its submodule.

### LibreSSL

libdatachannel's DTLS-SRTP links a crypto library, `LIBRESSL_PREFIX`.
libtacky passes its own LibreSSL. In the container the default is `own`:
the image carries no OpenSSL, so `make libressl` builds LibreSSL 4.4.1
(patched, static, PIC) into `BUILD_DIR/libressl/prefix` first. On the host
the default stays empty, the system's OpenSSL through CMake's
`find_package(OpenSSL)`; `LIBRESSL_PREFIX=own` builds ours there too. The
Windows build always builds its own (`win-libressl`).

### The webrtc implementation

`webrtc/` builds `libtackymedia_webrtc.so`, the other implementation of
`tacky_media.h`, over libwebrtc. Nothing else reaches it -- not `lib`, not
`test`, not `coverage` -- because its first build downloads 1.4 GB:

```sh
make webrtc            # fetch, stage, build: _build/linux/webrtc/libtackymedia_webrtc.so
make test-webrtc       # its ctest suite
make webrtc-verify     # its exports, what it links, its glibc floor
```

What it is built from, and why (`webrtc.mk`):

- **libwebrtc**, prebuilt and static, never from source (that is a 30 GB
  depot_tools checkout and hours of compiling): the release assets of
  [shiguredo webrtc-build](https://github.com/shiguredo-webrtc-build/webrtc-build/releases/tag/m154.8037.1.1)
  **m154.8037.1.1**, each pinned by sha256 in `webrtc.mk`:
  `webrtc.ubuntu-22.04_x86_64.tar.gz` (`e750206b…`; the oldest Ubuntu they
  build, for the oldest glibc), `webrtc.android.tar.gz` (`4bd95b1d…`, with
  libwebrtc's `webrtc.jar`), `webrtc.windows_x86_64.zip` (`7ed43bad…`) and
  `webrtc.macos_arm64.tar.gz` (`ece889e2…`).
- **Chromium's clang**, `clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz` from
  `commondatastorage.googleapis.com/chromium-browser-clang/` (`Linux_x64`,
  `86d53b33…`; `Mac_arm64`, `50946ba4…`), and **the libc++ sources**
  (`libcxx`, `libcxxabi`, buildtools' `third_party/libc++`) from
  `chromium.googlesource.com` at the commits the prebuilt's own `VERSIONS`
  names. libwebrtc.a carries its own libc++, built with Chromium's
  `__config_site` (`std::__Cr`, ABI v2), so `webrtc/` is compiled by that
  clang against those headers and linked `-nostdlib++`: with the image's
  gcc it does not link, with another libc++ it links and disagrees about
  every `std::string`. The library needs no C++ runtime of the system's,
  so it loads beside Qt's libstdc++. The gitiles tarballs are generated per
  request and carry no stable checksum: the commit is their pin.

`webrtc-fetch` downloads them into `_build/webrtc/m154.8037.1.1/`
(`WEBRTC_PREBUILT`; one directory per release, shared by both images,
checked by sha256 before a tarball is kept and again before each unpack;
`OFFLINE=1` applies). An existing directory of that layout is taken as it
is -- libtacky's `_build/webrtc/m154.8037.1.1`, copied in or mounted with
`TACKY_MEDIA_RUN_ARGS` -- its tarballs' checksums checked again.
`webrtc-stage` symlinks it into `webrtc/third_party/` (gitignored) under
the names `webrtc/CMakeLists.txt` looks for; the links are absolute, `/src/…`
when made in the container, and followed there. `webrtc` configures
`webrtc/` with CMake and Ninja into `BUILD_DIR/webrtc` and builds it; the
library has no soname (a host loads it by path). The image needs nothing
more: the clang package
brings its own `ld.lld`, and the unwinder is the system's shared
`libgcc_s.so.1`, not the static `libgcc_eh.a`: EL9 carries `_dl_find_object`
in its glibc 2.34 under the 2.35 version name and its `libgcc_eh.a` calls it,
so a library built on Rocky 9 asked for GLIBC_2.35 and did not load on an
older Rocky 9. `webrtc-verify` refuses a floor above `WEBRTC_GLIBC_MAX`, by
default the building machine's glibc; the `unwind` ctest throws through a
probe linked as the library is.

The other platforms carry over as lanes of their own, each with a fetch, a
stage and a build goal: **Android** arm64-v8a (`webrtc-android`, in the linux
image with an NDK mounted, `ANDROID_NDK=`; the NDK gives the sysroot, the
clang is still Chromium's; a debug-stripped copy and `webrtc.jar` land in
`BUILD_DIR/webrtc-android/out`), **Windows** x64 (`win-webrtc`, in the
windows image: Chromium's clang as clang-cl with lld-link, the static MSVC
runtime as in `webrtc.lib`, over the MSVC CRT and Windows SDK that xwin lays
down from Microsoft's feed -- running it accepts Microsoft's licence; the
CRT 14.44.17.14 and SDK 10.0.26100 are pinned) and **macOS** arm64
(`webrtc-macos`, on the Mac, against Xcode's SDK).

## Goals and variables

### Goals

| goal | what |
|---|---|
| `help` | the goals, the variables' current values and where each goal runs (the default goal; always on the host) |
| `docs` | README.md's generated tables from `tools/stats.py`; `COV=<dir>` takes the coverage column from that run; `DOCS_CHECK=1` only checks (always on the host) |
| `sources` | fetch the Opus and libvpx tarballs into `DL_DIR`, checksum checked |
| `codecs` | unpack them into `BUILD_DIR` (checked again first) |
| `libressl` | LibreSSL 4.4.1, static and PIC, `patches/libressl-*.patch` applied, into `BUILD_DIR/libressl/prefix` (what `LIBRESSL_PREFIX=own` uses) |
| `libdatachannel` | the shared library, installed to `BUILD_DIR/prefix` |
| `libdatachannel-static` | the same library as PIC static archives (with juice, srtp2, usrsctp) in `BUILD_DIR/static/prefix`, for a host that links the bindings into one archive |
| `engines` | rtc-ma and rtc-mv configured and built as archives in their own trees (`BUILD_DIR/rtcma`, `BUILD_DIR/rtcmv`), Opus and libvpx bundled (what libtacky's bindings link) |
| `lib` | libtackymedia (tacky_media.h's library), shared and static, into `BUILD_DIR/tacky_media`, from the engines' archives |
| `install` | libtackymedia, the libdatachannel it links, `tacky_media.h` and `tacky_media.pc` into `PREFIX` |
| `test` | `test-audio`, `test-video`, `test-tacky-media` |
| `test-audio` | rtc-ma's ctest suite without the `audible` label (those open a real device); the headless tests run on miniaudio's null backend, in the test-only `rtcma_testnull` built beside the engine (the engine itself never carries it) |
| `test-video` | rtc-mv's ctest suite on the synthetic camera (`RTCMV_CAMERA=test`) |
| `test-tacky-media` | libtackymedia's ctest suite: `test_tacky_media` (rtc-ma's null backend, rtc-mv's test camera), `test_contract` (the header's contract, the same suite `test-webrtc` runs against the libwebrtc implementation) and `test_tacky_media_shared` |
| `coverage` | `coverage-build`, `coverage-run`, `coverage-report` |
| `coverage-build` | instrumented (`--coverage`, `-O0`) trees of the engines and libtackymedia under `COV_DIR/media`, rtc-ma with its null backend and rtc-mv with `RTCMV_TESTING=ON` (the seams its fake V4L2 device, libvpx failures and held decode thread need) |
| `coverage-run` | the ctest suites over that build; a failure is reported, not fatal (it still measured what it ran) |
| `coverage-report` | gcov into `COV_DIR/c/{rtcma,rtcmv,tacky_media}.gcov.txt`, the never-run lines into `COV_DIR/c/<tree>.missed`, and the per-file table |
| `win-lib` | `libtackymedia.dll` and `libtackymedia.a` (MinGW-w64), with `libdatachannel.dll` and `tacky_media.h`, into `W_LIB_DIR`, then `win-verify` (windows image) |
| `win-engines`, `win-libressl`, `win-libdatachannel`, `win-codecs` | its parts: the engines' archives for MinGW, LibreSSL for MinGW, `libdatachannel.dll`, the unpacked codecs |
| `win-verify` | every DLL under `W_LIB_DIR` is PE32+ x86-64 and imports only Windows' DLLs and `libdatachannel.dll` |
| `win-clean` | drop `WIN_BUILD_DIR` |
| `webrtc-fetch` | the Linux prebuilt libwebrtc, Chromium's clang and the libc++ sources into `WEBRTC_PREBUILT`; an existing one is kept, its tarballs checked again |
| `webrtc-stage` | link them into `WEBRTC_SRC/third_party/{webrtc,clang,libcxx,libcxxabi,buildtools-libcxx}` |
| `webrtc` | `libtackymedia_webrtc.so` into `BUILD_DIR/webrtc` (after `webrtc-stage`) |
| `test-webrtc` | that tree's ctest suite, the library on the tests' library path |
| `webrtc-verify` | the library's exports (`tacky_media_*` alone), its `NEEDED` (no C++ runtime) and its glibc floor, refused above `WEBRTC_GLIBC_MAX` (default: the building machine's glibc) |
| `webrtc-clean` | drop the webrtc build trees (not `WEBRTC_PREBUILT`) |
| `webrtc-android-fetch`, `webrtc-android-stage`, `webrtc-android` | the same for Android arm64-v8a into `BUILD_DIR/webrtc-android` (`ANDROID_NDK=`) |
| `win-webrtc-fetch`, `win-webrtc-stage`, `win-webrtc` | the same for Windows x64, with xwin's CRT and SDK, `libtackymedia_webrtc.dll` into `WIN_BUILD_DIR/webrtc` (windows image) |
| `webrtc-macos-fetch`, `webrtc-macos-stage`, `webrtc-macos` | the same for macOS arm64, `libtackymedia_webrtc.dylib` into `BUILD_DIR/webrtc-macos` (on a Mac) |
| `clean` | the cmake trees, the hard-linked libdatachannel copy, the prefixes (our LibreSSL's too) and the unpacked codecs |
| `distclean` | `clean` and the tarballs |

A host that wants its own suites to run against the instrumented build calls
`coverage-build`, builds and runs its own against the trees under
`COV_DIR/media`, and then `coverage-run` and `coverage-report`, as libtacky's
`coverage-all` does with its bindings.

### Variables

| variable | default | what |
|---|---|---|
| `BUILD_DIR` | `./_build` | every build tree: `libdatachannel-src/`, `libdatachannel/`, `prefix/`, `static/`, `opus-1.6.1/`, `libvpx-1.15.2/`, `rtcma/`, `rtcmv/`, `tacky_media/` |
| `DL_DIR` | `BUILD_DIR/dl` | the tarballs |
| `COV_DIR` | `BUILD_DIR/cov` | `media/` (the instrumented trees), `c/` (the gcov output) |
| `PREFIX` | `/usr/local` | where `install` puts libtackymedia |
| `LIBRESSL_PREFIX` | `own` in the container, else empty | the crypto library libdatachannel's DTLS-SRTP is built against: a prefix with `lib/libssl.a`, `lib/libcrypto.a` and `include/` (libtacky passes its LibreSSL). `own`: `make libressl`'s. Empty: CMake's `find_package(OpenSSL)` finds the system's |
| `JOBS` | every thread but one | parallel build and test jobs |
| `BUILD_TYPE` | `Release` | libdatachannel's, the engines' and libtackymedia's CMake build type |
| `VPX_TARGET` | native, or `generic-gnu` without nasm/yasm | libvpx's configure target |
| `CMAKE`, `NINJA`, `CTEST`, `GCOV`, `PYTHON3` | the names | the tools |
| `OFFLINE` | `$TCL_OFFLINE` | `1`: never download |
| `COV`, `DOCS_CHECK` | empty | `docs`: the coverage run to read, and check-only |
| `WIN_BUILD_DIR` | `BUILD_DIR/windows` (`_build/windows` in the image) | the Windows trees: `prefix/` (LibreSSL, libdatachannel), `rtcma/`, `rtcmv/`, `tacky_media/` |
| `W_LIB_DIR` | `WIN_BUILD_DIR/lib` | where `win-lib` puts the DLLs, the archive and the header |
| `WIN_TRIPLE`, `WIN_SYSROOT` | `x86_64-w64-mingw32`, `/usr/<triple>/sys-root/mingw` | the MinGW toolchain (Fedora's layout) |
| `WIN_VPX_TARGET` | `x86_64-win64-gcc` | libvpx's configure target for Windows |
| `WEBRTC_PREBUILT` | `_build/webrtc/<release>` | the fetched libwebrtc, clang and libc++ sources; any existing directory of that layout |
| `WEBRTC_SRC` | `webrtc` | the CMake project the webrtc goals stage into and build |
| `WEBRTC_CMAKE_FLAGS` | empty | extra `-D` flags for it |
| `WEBRTC_RELEASE` and the `WEBRTC_*_ASSET`, `WEBRTC_*_SHA256`, `WEBRTC_CLANG_*` pins | `m154.8037.1.1`, … | the prebuilt and the clang; a new release moves the libc++ commits with it |
| `ANDROID_NDK` | empty | the NDK `webrtc-android` takes its sysroot from |
| `XWIN_CRT_VERSION`, `XWIN_SDK_VERSION` | `14.44.17.14`, `10.0.26100` | the MSVC CRT and Windows SDK `win-webrtc-fetch` lays down |
| `HOST` | empty | `1`: run every goal here, never in a container |

`CMAKE_POLICY_VERSION_MINIMUM=3.5` is set in the environment of every cmake
and ninja run: CMake 4 refuses the old `cmake_minimum_required` of
libdatachannel's submodules and Opus, and the environment is the only form
that reaches `ExternalProject` sub-builds.

## The submodule

`third_party/libdatachannel` is libdatachannel **v0.24.6** (commit
`6b1e2e62`), with its own `deps/` submodules (libjuice, libsrtp, usrsctp,
plog, json). A fresh clone:

```sh
git -C <libtacky> submodule update --init --recursive --depth 1 tacky-media/third_party/libdatachannel
```

The build never writes into it: `make` hard-links it into
`BUILD_DIR/libdatachannel-src` and applies the patches there.

## The patches

One patch is left, and it is LibreSSL's, not libdatachannel's:
`patches/libressl-dtls-no-query-mtu.patch`, applied when tacky-media builds
LibreSSL itself (`make libressl` and `win-libressl`) and, from the same
file, when libtacky's `deps.mk` builds its own LibreSSL
(`$(LIBRESSL_PATCHES)`, a glob of `tacky-media/patches/libressl-*.patch`):
one copy of the patch, two builds. LibreSSL's (4.3.2 to 4.4.1)
`dtls1_check_timeout_num` cuts the DTLS MTU to the BIO's fallback (0 under
libdatachannel) after two unanswered retransmissions even when the caller
set `SSL_OP_NO_QUERY_MTU` and its own MTU, so the third retransmission of a
handshake nobody answers (a call leg to a peer that went away) asserts in
`dtls1_do_write` and `_exit(1)`s the whole process. The patch adds the same
option check OpenSSL has, two lines. It is an upstream bug, still in
OpenBSD's `d1_lib.c` r1.70 (2026-09-21) and unreported as of 2026-10-05;
`patches/README.md` carries the report and the diff against OpenBSD's tree,
ready to send, and says what to do here once upstream takes it. Until then
any LibreSSL that libdatachannel's DTLS is built on needs the patch. A
build against the system's OpenSSL (`LIBRESSL_PREFIX` empty, the host
default) needs no patch at all.

Until 2026-10-05 two libdatachannel patches sat beside it, for the OpenSSL
DTLS input BIO written without the SSL mutex and for five `rtc.h` media
functions missing `RTC_C_EXPORT`; libdatachannel 0.24.4 fixed both
upstream ("fix: OpenSSL DTLS input BIO synchronization", "Export remaining
C-API symbols for the Windows DLL"), 0.24.6 fixed DTLS start ordering and a
handshake deadlock on the ICE callback thread, and the submodule now points
at 0.24.6. The mechanism stays: every `patches/libdatachannel-*.patch`, if
one appears again, is applied, in name order, to the hard-linked copy
(`patch` replaces a file rather than writing through the link). The stamp
`BUILD_DIR/libdatachannel-src/.tacky-media-patched` is made only once every
patch applied, so a failed or partial patch leaves nothing make would take
as up to date; a new or changed patch rebuilds the copy and starts
libdatachannel's cmake trees afresh.

## Fetched sources

Opus **1.6.1** (into rtc-ma) and libvpx **1.15.2** (into rtc-mv) are
release tarballs fetched into `DL_DIR` by `make sources`, each checked
against its sha256 (`6ffcb593…` and `26fcd3db…`, in the Makefile) before it
is kept: the download goes to `<name>.part`, and a mismatch deletes it.
LibreSSL **4.4.1** (`290cdf1b…`, for `make libressl` and the Windows build)
is fetched the same way when a goal needs it.
`OFFLINE=1` (or libtacky's `TCL_OFFLINE=1`) turns a missing tarball into an
error instead of a download, for sandboxed builds that stage the tarballs
beforehand.

## License

GPL-3.0-or-later; see `LICENSE`. libdatachannel is MPL-2.0, Opus BSD,
libvpx BSD, miniaudio public domain or MIT-0, and rtc-ma's vendored
speexdsp jitter buffer BSD.
