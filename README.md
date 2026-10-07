# another-rtc

A WebRTC media stack as a C library. Peer connections, ICE, DTLS-SRTP and
SCTP data channels come from [libdatachannel](https://libdatachannel.org/);
the audio engine (miniaudio devices, Opus, a jitter buffer) and the video
engine (a V4L2 camera, VP8 over libvpx, a frame stream a renderer reads) are
this repository's own. One C11 header, `include/another_rtc.h`, is the whole
API: RTCPeerConnection-shaped, every call asynchronous, every outcome an
event. Programs that use it are *hosts*; none of them speaks libdatachannel,
Opus or libvpx itself.

- **a C program**, or anything that binds C: links `libanother_rtc` (shared or
  static) and includes `another_rtc.h` ("From C" below).
- **libtacky**: the XMPP client library builds its Tcl 9 bindings over the
  engines and libdatachannel (`another_rtc::rtc`, `another_rtc::audio`,
  `another_rtc::video`, its `ext/another_rtc`) against this repository's
  `engines` and `libdatachannel`, as its optional native media backend,
  `MEDIA_BACKEND=another-rtc`, beside its bundled libwebrtc one ("From
  libtacky"). Until v0.2 those bindings were this repository's `ext/`.

Release 0.3.0 (tag `v0.3.0`, what libtacky pins its submodule to; ABI 1.1): C alone,
no Tcl anywhere. The C ABI
is versioned apart, 1.1 (`ANOTHER_RTC_ABI_MAJOR.MINOR`, the soname's
major): a program built against 1.y runs on any 1.z with z >= y, whatever
the release. Licence GPL-3.0-or-later
(`LICENSE`). Formerly fartc (fucking awesome rtc): the name is what it
sounded like, we fart on WebRTC ☺. Until 2026-10-05 the code was
`tacky-media/` in libtacky; its history came along with `git subtree split`.

## Architecture

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| `include/`, `src/` | C | libanother_rtc: the C API over libdatachannel, rtc-ma and rtc-mv | 1,981 | 1,546 | C 100.0 % lines |
| `rtc-ma/` | C, CMake | the audio engine: miniaudio devices, Opus, the jitter buffer, RTP | 2,253 | 2,632 | C 99.9 % lines |
| `rtc-mv/` | C, CMake | the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams | 2,972 | 3,529 | C 98.8 % lines |
| `webrtc/` | C++, C, CMake | libanother_rtc_webrtc: the same C API over libwebrtc, with its frame stream writer | 3,703 | 271 | -- |
| everything else | Python, make, CMake, sh, Docker | the Makefile, the CMake projects, docker/, tools/ | 1,237 | 0 | -- |
| **total** (without *everything else*) | C 7,860 · C++ 2,471 | | **10,909** | **7,978** | C 99.5 % lines |

*code*: lines of code, without blank lines, comments, the vendored sources (libdatachannel, speexdsp, miniaudio); the total counts the components alone, by language in its second column, and leaves the *everything else* row out. *tests*: the lines of test code that exercise the component. *coverage*: the lines of the component's C that `make coverage` ran, on 2026-10-05 at commit `780be5a`.
<!-- /stats:architecture -->

| path | what |
|---|---|
| `include/another_rtc.h`, `src/another_rtc.c` | the C API and libanother_rtc: the peers, tracks and data channels over libdatachannel's C API, the engines attached to them, one event queue |
| `rtc-ma/` | the audio engine, a C library (`rtcma.h`): capture and playback devices through miniaudio, Opus, RTP in and out, the speexdsp jitter buffer |
| `rtc-mv/` | the video engine, a C library (`rtcmv.h`): the V4L2 and synthetic cameras, VP8 encode and decode, RTP packetisation with NACK, PLI and REMB, the frame stream and its reader |
| `CMakeLists.txt`, `cmake/` | libanother_rtc's CMake project, its archive merge and `another_rtc.pc` |
| `tests/` | libanother_rtc's tests; the engines' are in their own `tests/` |
| `third_party/libdatachannel` | the submodule (v0.24.6, unpatched); `patches/` the one LibreSSL patch |
| `Makefile`, `webrtc.mk`, `docker/` | the build, on the host or in this repository's own images |
| `tools/` | coverage and statistics scripts |

How the pieces fit: a host opens a *backend* with one event callback, creates
*peer connections* by name, adds *tracks* and *data channels* to them, and
hands SDP and ICE candidates in and out through its own signalling. Audio
tracks are attached to rtc-ma, which decodes into a playback device and
encodes a capture device; video tracks to rtc-mv, which decodes into a frame
stream in `frame_dir` (a Unix socket a renderer connects to; the Tk viewer and
libtacky's hosts read it) and encodes a camera. libdatachannel's, rtc-ma's
and rtc-mv's threads only queue; events are delivered on the thread that
calls `another_rtc_poll`, or from a thread of the library's own.

## Supported features

Status, per feature:

- 🔴 **TODO**: not implemented yet (at most stubbed or referenced).
- 🟡 **WIP**: implemented but not finished, or not fully covered by tests.
- 🔵 **MOSTLY**: implemented and its tests pass, but not verified by hand against other WebRTC stacks and real devices on every platform.
- 🟢 **DONE**: verified and stabilised. Only a maintainer sets this, by hand.

| Area | Feature | Status |
|---|---|---|
| Peers | **Offer, answer, trickle ICE.** `another_rtc_set_local_description` makes the offer (or the answer to a remote offer, by itself: `autoAnswer`); candidates arrive as `iceCandidate` events and go in with `another_rtc_add_remote_candidate`. Roles AUTO, OFFERER, ANSWERER. STUN and TURN servers per pc, a bind address for ICE. | 🔵 MOSTLY |
| Peers | **ICE restart.** libdatachannel has none; `ANOTHER_RTC_CAP_ICE_RESTART` is 0. | 🔴 TODO |
| Peers | **SDP sanitising.** `ANOTHER_RTC_FLAG_SANITIZE_SDP` strips `extmap`, `extmap-allow-mixed` and `transport-cc` from local SDP for peers that choke on them. | 🔵 MOSTLY |
| Peers | **Pre-added tracks.** A multi-line remote offer gets a track of ours per line, the peer's line cut to the one codec we decode, direction mirrored, reported as `track` events before the answer. | 🔵 MOSTLY |
| Peers | **Stats.** Per-pc states, the selected candidate pair, the open sides (an audio side whose device was lost counts as not running) and data counters; RTP packet counters are -1 (rtc-ma and rtc-mv do not expose them). | 🟡 WIP |
| Audio | **Opus, stereo, 48 kHz** as payload type 111, both directions, over rtc-ma's RTP; a speexdsp jitter buffer on receive. | 🔵 MOSTLY |
| Audio | **Devices.** Enumeration, selection and hot swap of capture and playback devices, per-kind volume, stable device ids across backends; an unknown id opens the default and says `deviceFallback`; a side no device serves is advisory; a device that stops by itself mid-call (a pinned headset unplugged, the stream killed or stalled) says `deviceLost` and `another_rtc_set_audio_device` brings the side back. | 🔵 MOSTLY |
| Audio | **Headless.** rtc-ma's test build runs on miniaudio's null backend, which is how every suite runs in a container; the shipped engine never carries it. | 🔵 MOSTLY |
| Audio | **Echo cancellation, noise suppression.** None: miniaudio has none and nothing is added. | 🔴 TODO |
| Video | **VP8 over libvpx**, payload type 96, 90 kHz, with NACK, PLI, CCM FIR and REMB; keyframes on request, throttled; the encoder retuned to the peer's REMB. | 🔵 MOSTLY |
| Video | **Cameras.** V4L2 on Linux with enumeration, selection and hot swap (a camera per pc; a swap that fails keeps the camera it had), and a synthetic test camera (`RTCMV_CAMERA=test`). No camera on Windows yet: receive-only there. | 🟡 WIP |
| Video | **Frame streams.** Decoded I420 frames into a shared-memory ring behind a Unix socket in `frame_dir`, with a reader (`rtc-mv/src/rtcmv_stream_reader.c`) and a Tk viewer; the `videoChannel` event names the stream. A frame *callback* in the C API, for a host that renders in-process, is not there yet. | 🟡 WIP |
| Video | **Preview, shared capture.** `another_rtc_open_preview` wants one camera shared by every pc, and another-rtc opens one per pc: `ANOTHER_RTC_E_UNSUPPORTED`, capabilities 0. The per-pc preview stream (`videoChannel direction preview`) works. | 🔴 TODO |
| Data | **Data channels.** A data pc (one channel, no media) with open, close, binary messages, the buffered amount and `dataLow` pacing; incoming messages wait in libdatachannel until the host polls, so a host that stalls holds the peer back through SCTP flow control instead of buffering without bound; a closed channel is replaced by the next one (glare handled as libwebrtc does). | 🔵 MOSTLY |
| Host | **Events and threads.** One callback per backend; delivery on the polling thread by default (`another_rtc_poll`, `another_rtc_poll_fd` for a host's own loop) or from the library's thread (`ANOTHER_RTC_FLAG_EVENT_THREAD`); calls from any thread and from inside the callback; no event of a pc after `another_rtc_close_peer` returns. | 🔵 MOSTLY |
| Host | **Logging.** One process-wide sink for libdatachannel's, rtc-ma's, rtc-mv's and the library's lines, with a level. | 🔵 MOSTLY |
| Host | **Linking.** `libanother_rtc.so.1` (engines, Opus and libvpx inside, only `another_rtc_*` exported, RUNPATH `$ORIGIN`) and `libanother_rtc.a`, both against a shared libdatachannel; `another_rtc.pc`. No CMake package config yet. | 🟡 WIP |
| Platforms | **Linux** (x86-64; glibc) built and tested in the container. **macOS** builds on the host with Xcode's toolchain (miniaudio's CoreAudio; no camera backend). **Windows x64** cross-built as `libanother_rtc.dll` (`win-lib`), receive-only video, not run here. No Android or iOS build of this stack: libtacky's mobile builds use its libwebrtc backend. | 🟡 WIP |
| Tcl | **The bindings** are libtacky's since v0.2 (`ext/another_rtc`: `another_rtc::rtc`, every `rtc*` function of libdatachannel's `rtc.h` that fits its generator's patterns plus hand-written queue and callback plumbing; `another_rtc::audio` and `another_rtc::video` over the engines; the Tk viewer `another_rtc::view`), built against this repository's `engines` and `libdatachannel`. They bind the engines directly rather than `another_rtc.h`; rebinding them onto the C API, as one extension, is the planned next step. | 🔵 MOSTLY |

## Status and tests

<!-- stats:summary -->
10,909 lines of code and 7,978 lines of tests (the table under Architecture); 40 test cases defined (below). Coverage: C 99.5 % lines (the `make coverage` run on 2026-10-05 at commit `780be5a`).
<!-- /stats:summary -->

`make test` runs the engines' ctest suites and libanother_rtc's, all
headless (the Tcl bindings' suites run in libtacky, `make test-media` there): audio on miniaudio's null backend, video on the synthetic camera,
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
| libanother_rtc (ctest) | `test_another_rtc`, `test_another_rtc_shared` | 2 of 2 passed |
| `win-lib`, `win-verify` | `libanother_rtc.dll` over `libdatachannel.dll`, PE32+ x86-64, system imports only | built, verified |

`make coverage` the same day: libanother_rtc 100.0 % of its lines, rtc-ma 99.9 %, rtc-mv 98.8 %, 99.5 % over the 4,184 lines of our C (the per-component column above).

The figures in the tables are generated by `tools/stats.py` (`make docs`);
the coverage ones come from the last `make coverage` (`make docs
COV=_build/linux/cov` after one), whose per-file table `coverage-report`
prints and whose never-run lines are `COV_DIR/c/<tree>.missed`. The test
cases the tree defines, per suite family (a C test program is one ctest
case):

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| C: libanother_rtc (tests/, ctest programs) | 2 | 2 |
| C: rtc-ma (ctest programs) | 15 | 15 |
| C: rtc-mv (ctest programs) | 23 | 23 |
| **total** | **40** | **40** |
<!-- /stats:tests -->

## How to use it

### From C: another_rtc.h

Every call returns at once with `ANOTHER_RTC_OK` or a negative
`ANOTHER_RTC_E_*` and never blocks on the network; a negative return is a
refusal (a NULL or closed pc, a bad argument, out of turn) with nothing
queued. The outcome comes as events: one callback per backend, given to
`another_rtc_open`, receives a `another_rtc_event` per happening
(`localDescription`, `iceCandidate`, `gatheringState`, `connectionState`,
`track`, `videoChannel`, `deviceFallback`, `error`, `dataChannel`,
`dataMessage`, `dataLow`), its strings valid during the call. The header
documents every function and every event field.

| what a host does | functions |
|---|---|
| open and close a backend | `another_rtc_open` (`another_rtc_config`: the event callback, a log sink, `frame_dir`, flags), `another_rtc_close` |
| ask what it can do | `another_rtc_capabilities`, `another_rtc_capability`, `another_rtc_codecs`, `another_rtc_payload_types` |
| make and tear down a peer | `another_rtc_create_peer` (`another_rtc_peer_config`: ICE servers, a data pc, the role, no video, a bind address), `another_rtc_close_peer` |
| negotiate | `another_rtc_add_track`, `another_rtc_set_local_description`, `another_rtc_set_remote_description`, `another_rtc_add_remote_candidate` |
| send data | `another_rtc_open_data_channel`, `another_rtc_send_data`, `another_rtc_buffered_amount`, `another_rtc_close_data` |
| hear and speak | `another_rtc_attach_audio`, `another_rtc_set_audio_device`, `another_rtc_set_audio_volume`, `another_rtc_enumerate_audio_devices` |
| see and show | `another_rtc_attach_video_sender`, `another_rtc_attach_video_receiver`, `another_rtc_set_video_enabled`, `another_rtc_set_video_device`, `another_rtc_enumerate_cameras`; `another_rtc_open_preview`, `another_rtc_close_preview` (unsupported here) |
| run the loop | `another_rtc_poll`, `another_rtc_poll_fd`, `another_rtc_wakeup`, or `ANOTHER_RTC_FLAG_EVENT_THREAD` |
| look | `another_rtc_status_get`, `another_rtc_pc_stats`, `another_rtc_strerror`, the `*_name` functions for every enum |

An offer:

```c
#include <another_rtc.h>
#include <stdio.h>

static void on_event(void *user, const another_rtc_event *ev)
{
    (void)user;
    switch (ev->type) {
    case ANOTHER_RTC_EV_LOCAL_DESCRIPTION:   /* send it to the peer */
        printf("%s: %s\n%s", ev->pc, ev->u.local_description.sdp_type, ev->u.local_description.sdp);
        break;
    case ANOTHER_RTC_EV_ICE_CANDIDATE:       /* and each candidate */
        printf("%s: a=%s (mid %s)\n", ev->pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid);
        break;
    default:
        printf("%s: %s\n", ev->pc, another_rtc_event_type_name(ev->type));
    }
}

int main(void)
{
    another_rtc_config cfg = { .abi = ANOTHER_RTC_ABI_VERSION, .on_event = on_event };
    another_rtc_backend *b;
    if (another_rtc_open(&cfg, &b) != ANOTHER_RTC_OK) return 1;
    const char *stun[] = { "stun:stun.l.google.com:19302" };
    another_rtc_peer_config pcfg = { .ice_servers = stun, .ice_server_count = 1 };
    another_rtc_pc *pc;
    another_rtc_create_peer(b, "call-1", &pcfg, &pc);
    another_rtc_add_track(pc, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV);
    another_rtc_attach_audio(pc, "mic", NULL);          /* the default mic and speaker */
    another_rtc_set_local_description(pc, NULL, "offer");
    for (int i = 0; i < 30; i++) another_rtc_poll(b, 100);   /* 3 s of events, here */
    another_rtc_close(b);
    return 0;
}
```

**Linking.** `make install PREFIX=<dir>` installs `lib/libanother_rtc.so.1`
(rtc-ma, rtc-mv, Opus and libvpx inside, only `another_rtc_*` exported,
RUNPATH `$ORIGIN`), `lib/libanother_rtc.a` (the same objects in one archive),
the `libdatachannel.so*` both link, `include/another_rtc.h` and
`lib/pkgconfig/another_rtc.pc` (relocatable: its prefix is the file's own
place):

```sh
export PKG_CONFIG_PATH=<dir>/lib/pkgconfig
cc offer.c $(pkg-config --cflags --libs another_rtc) -Wl,-rpath,$(pkg-config --variable=libdir another_rtc)
cc offer.c $(pkg-config --cflags another_rtc) <dir>/lib/libanother_rtc.a $(pkg-config --static --libs-only-L another_rtc) \
   -ldatachannel -lpthread -ldl -lm      # static: libdatachannel stays shared
```

On a Linux host `make install` runs in the container, where only this
checkout is mounted: give a `PREFIX` inside it (e.g. `_build/linux/stage`)
and copy from there, or install with `HOST=1` on a machine set up to build.

**Versioning.** `ANOTHER_RTC_ABI_MAJOR` changes with any incompatible change
(a function, a struct layout, an enum value, a meaning) and is the soname
(`libanother_rtc.so.1`); `ANOTHER_RTC_ABI_MINOR` grows with additions only (a
function, an enum value, a field at the end of a struct passed with its
size). A program puts `ANOTHER_RTC_ABI_VERSION` in `another_rtc_config.abi`,
and `another_rtc_open` refuses another major or a later minor with
`ANOTHER_RTC_E_VERSION`; `another_rtc_abi_version()` says what the library
has. An event added in a minor reaches only a program whose
`another_rtc_config.abi` names that minor or later (1.1: `deviceLost`; a
1.0 program hears a lost device as the advisory `error op attachAudio`);
`another_rtc.h` keeps the list.

### From Tcl

The Tcl 9 bindings are libtacky's `ext/another_rtc` since v0.2: `rtc/`
(`another_rtc::rtc`, over libdatachannel's `rtc.h`, most of it written by
its `gen.tcl`), `audio/` (`another_rtc::audio`, over rtc-ma) and `video/`
(`another_rtc::video` over rtc-mv, and the Tk viewer `another_rtc::view`).
libtacky builds them against this repository's `engines` and
`libdatachannel` into its `_build/ext/another_rtc/{rtc,audio,video}`; its
`ext/another_rtc/README.md` says what the commands are. Until v0.2 they were
this repository's `ext/{rtc,rtcma,rtcmv}` and `make tcl-ext`; until
2026-10-05 the packages were `tackymedia::datachannel::*`.

### From libtacky

libtacky's build calls, with `MEDIA_BACKEND=another-rtc`,

```sh
make -C <another-rtc> engines libdatachannel BUILD_DIR=<its media build tree> \
     DL_DIR=<its download dir> LIBRESSL_PREFIX=<its LibreSSL prefix> JOBS=…
```

and then compiles its `ext/another_rtc` against what those left: the
engines' archives (`BUILD_DIR/rtcma/librtcma.a` with `vendor/lib/libopus.a`,
`BUILD_DIR/rtcmv/librtcmv.a` with `vendor/lib/libvpx.a`, and
`librtcma_testnull.a` for its audio suite) and the libdatachannel prefix
(`BUILD_DIR/prefix`). Its `test-media` runs `test` here and its own binding
suites; its `coverage-all` runs `coverage-build`, `coverage-run` and
`coverage-report` the same way, building its bindings against the
instrumented trees under `COV_DIR/media` in between. That make is a sub-make
(and normally already in libtacky's image), so it runs where libtacky's make
runs and never starts a container of its own. libtacky's webrtc backend
compiles rtc-mv's frame-stream sources too (its `RTCMV_SRC`); its adapter over
the three packages is `lib/tackymedia/media_another_rtc.tcl`.

That is the arrangement being replaced. Since 2026-10-07 libtacky's libwebrtc
wrapper (its `native/tacky-media/webrtc`, a Tcl extension) is this
repository's `webrtc/`, turned into a second implementation of
`another_rtc.h`: `libanother_rtc_webrtc.so`, the same `another_rtc_*`
symbols over libwebrtc ("The webrtc implementation" below). libtacky is to
bind `another_rtc.h` once, as one extension, and load either library by
path, `libanother_rtc.so.1` or `libanother_rtc_webrtc.so`, as it loaded
`libtacky_webrtc.so`; which one is still the build's choice, one per build,
with no fallback from one to the other.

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
make lib               # libanother_rtc.so.1 and libanother_rtc.a into _build/linux/another_rtc
make install PREFIX=_build/linux/stage
make test              # the engines' and libanother_rtc's ctest suites
make coverage          # the instrumented build, the suites, the per-file table
make docs COV=_build/linux/cov   # README.md's tables from that run (on the host)
make win-lib           # libanother_rtc.dll, in the windows image, into _build/windows/lib
```

`make -n <goal>` on a Linux host shows the delegation
(`docker/run.sh docker/in-image.sh <goal> <vars>`). Nothing delegates when
make already runs in a container (`ANOTHER_RTC_IN_CONTAINER`, which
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
owned by anyone else; `HOME` is `/tmp`. `ANOTHER_RTC_RUN_ARGS` adds `run` flags
(split on spaces), e.g. a LibreSSL prefix built elsewhere, or a ccache
directory shared with other builds:

```sh
ANOTHER_RTC_RUN_ARGS="-v /path/to/libressl/prefix:/opt/libressl:ro" \
    make lib LIBRESSL_PREFIX=/opt/libressl
ANOTHER_RTC_RUN_ARGS="-v /var/cache/ccache:/ccache -e CCACHE_DIR=/ccache" make lib
```

### The images

another-rtc builds in images of its own, one Dockerfile each under
`docker/`, built by `docker/run.sh` when the one in the engine's store is
missing or not the one its Dockerfile describes (the file's hash rides along
as a label):

| profile | image | from | what is in it |
|---|---|---|---|
| `linux` | `another-rtc-build:linux` | `docker/linux.Dockerfile` (Debian trixie, pinned by digest) | gcc, cmake, ninja, ccache, nasm, python3 (Tcl 9.0 and Tk 9.0 with their headers are still in it from the time the bindings were here; nothing uses them); no OpenSSL |
| `windows` | `another-rtc-build:windows` | `docker/windows.Dockerfile` (Rocky 9, the vault snapshot) | MinGW-w64 (Fedora's packages: gcc, posix threads, winpthreads-static), cmake, ninja, nasm, unzip, xwin 0.10.0 (the MSVC CRT and SDK for `win-webrtc`; and a native `tclsh9.0`, unused since v0.2) |

The toolchains are the ones libtacky's own images carry for the same
sources (the same Debian digest, the same Rocky snapshot and MinGW
packages), so the engines built here and libtacky's bindings over them come
out of one compiler. `ANOTHER_RTC_IMAGE=<tag>` runs in another image with the same
toolchain and builds nothing. Nothing of libtacky is needed to build: only
this checkout, with its submodule.

### LibreSSL

libdatachannel's DTLS-SRTP links a crypto library, `LIBRESSL_PREFIX`.
libtacky passes its own LibreSSL. In the container the default is `own`:
the image carries no OpenSSL, so `make libressl` builds LibreSSL 4.3.2
(patched, static, PIC) into `BUILD_DIR/libressl/prefix` first. On the host
the default stays empty, the system's OpenSSL through CMake's
`find_package(OpenSSL)`; `LIBRESSL_PREFIX=own` builds ours there too. The
Windows build always builds its own (`win-libressl`).

### The webrtc implementation

`webrtc/` builds `libanother_rtc_webrtc.so`, the other implementation of
`another_rtc.h`, over libwebrtc. Nothing else reaches it -- not `lib`, not
`test`, not `coverage` -- because its first build downloads 1.4 GB:

```sh
make webrtc            # fetch, stage, build: _build/linux/webrtc/libanother_rtc_webrtc.so
make test-webrtc       # its ctest suite
make webrtc-verify     # its exports, what it links, its glibc floor
```

What it is built from, and why, is libtacky's recipe (its
`platforms/webrtc.mk`) without the Tcl, now `webrtc.mk` here:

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
`ANOTHER_RTC_RUN_ARGS` -- its tarballs' checksums checked again.
`webrtc-stage` symlinks it into `webrtc/third_party/` (gitignored) under
the names `webrtc/CMakeLists.txt` looks for; the links are absolute, `/src/…`
when made in the container, and followed there. `webrtc` configures
`webrtc/` with CMake and Ninja into `BUILD_DIR/webrtc` and builds it; the
library has no soname (a host loads it by path, as libtacky loaded
`libtacky_webrtc.so`). The image needs nothing more: the clang package
brings its own `ld.lld`, and the static unwinder is gcc's `libgcc_eh.a`.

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
| `libressl` | LibreSSL 4.3.2, static and PIC, `patches/libressl-*.patch` applied, into `BUILD_DIR/libressl/prefix` (what `LIBRESSL_PREFIX=own` uses) |
| `libdatachannel` | the shared library, installed to `BUILD_DIR/prefix` |
| `libdatachannel-static` | the same library as PIC static archives (with juice, srtp2, usrsctp) in `BUILD_DIR/static/prefix`, for a host that links the bindings into one archive |
| `engines` | rtc-ma and rtc-mv configured and built as archives in their own trees (`BUILD_DIR/rtcma`, `BUILD_DIR/rtcmv`), Opus and libvpx bundled (what libtacky's bindings link) |
| `lib` | libanother_rtc (another_rtc.h's library), shared and static, into `BUILD_DIR/another_rtc`, from the engines' archives |
| `install` | libanother_rtc, the libdatachannel it links, `another_rtc.h` and `another_rtc.pc` into `PREFIX` |
| `test` | `test-audio`, `test-video`, `test-another-rtc` |
| `test-audio` | rtc-ma's ctest suite without the `audible` label (those open a real device); the headless tests run on miniaudio's null backend, in the test-only `rtcma_testnull` built beside the engine (the engine itself never carries it) |
| `test-video` | rtc-mv's ctest suite on the synthetic camera (`RTCMV_CAMERA=test`) |
| `test-another-rtc` | libanother_rtc's ctest suite: `test_another_rtc` (rtc-ma's null backend, rtc-mv's test camera) and `test_another_rtc_shared` |
| `coverage` | `coverage-build`, `coverage-run`, `coverage-report` |
| `coverage-build` | instrumented (`--coverage`, `-O0`) trees of the engines and libanother_rtc under `COV_DIR/media`, rtc-ma with its null backend and rtc-mv with `RTCMV_TESTING=ON` (the seams its fake V4L2 device, libvpx failures and held decode thread need); with Tcl the extensions installed into `COV_DIR/ext/{rtc,rtcma,rtcmv}` |
| `coverage-run` | the ctest suites over that build; a failure is reported, not fatal (it still measured what it ran) |
| `coverage-report` | gcov into `COV_DIR/c/{rtcma,rtcmv,another_rtc}.gcov.txt`, the never-run lines into `COV_DIR/c/<tree>.missed`, and the per-file table |
| `win-lib` | `libanother_rtc.dll` and `libanother_rtc.a` (MinGW-w64), with `libdatachannel.dll` and `another_rtc.h`, into `W_LIB_DIR`, then `win-verify` (windows image) |
| `win-engines`, `win-libressl`, `win-libdatachannel`, `win-codecs` | its parts: the engines' archives for MinGW, LibreSSL for MinGW, `libdatachannel.dll`, the unpacked codecs |
| `win-verify` | every DLL under `W_LIB_DIR` is PE32+ x86-64 and imports only Windows' DLLs and `libdatachannel.dll` |
| `win-clean` | drop `WIN_BUILD_DIR` |
| `webrtc-fetch` | the Linux prebuilt libwebrtc, Chromium's clang and the libc++ sources into `WEBRTC_PREBUILT`; an existing one is kept, its tarballs checked again |
| `webrtc-stage` | link them into `WEBRTC_SRC/third_party/{webrtc,clang,libcxx,libcxxabi,buildtools-libcxx}` |
| `webrtc` | `libanother_rtc_webrtc.so` into `BUILD_DIR/webrtc` (after `webrtc-stage`) |
| `test-webrtc` | that tree's ctest suite, the library on the tests' library path |
| `webrtc-verify` | the library's exports (`another_rtc_*` alone), its `NEEDED` (no C++ runtime) and its glibc floor |
| `webrtc-clean` | drop the webrtc build trees (not `WEBRTC_PREBUILT`) |
| `webrtc-android-fetch`, `webrtc-android-stage`, `webrtc-android` | the same for Android arm64-v8a into `BUILD_DIR/webrtc-android` (`ANDROID_NDK=`) |
| `win-webrtc-fetch`, `win-webrtc-stage`, `win-webrtc` | the same for Windows x64, with xwin's CRT and SDK, `libanother_rtc_webrtc.dll` into `WIN_BUILD_DIR/webrtc` (windows image) |
| `webrtc-macos-fetch`, `webrtc-macos-stage`, `webrtc-macos` | the same for macOS arm64, `libanother_rtc_webrtc.dylib` into `BUILD_DIR/webrtc-macos` (on a Mac) |
| `clean` | the cmake trees, the hard-linked libdatachannel copy, the prefixes (our LibreSSL's too) and the unpacked codecs |
| `distclean` | `clean` and the tarballs |

A host that wants its own suites to run against the instrumented build calls
`coverage-build`, builds and runs its own against the trees under
`COV_DIR/media`, and then `coverage-run` and `coverage-report`, as libtacky's
`coverage-all` does with its bindings.

### Variables

| variable | default | what |
|---|---|---|
| `BUILD_DIR` | `./_build` | every build tree: `libdatachannel-src/`, `libdatachannel/`, `prefix/`, `static/`, `opus-1.6.1/`, `libvpx-1.15.2/`, `rtcma/`, `rtcmv/`, `another_rtc/` |
| `DL_DIR` | `BUILD_DIR/dl` | the tarballs |
| `COV_DIR` | `BUILD_DIR/cov` | `media/` (the instrumented trees), `c/` (the gcov output) |
| `PREFIX` | `/usr/local` | where `install` puts libanother_rtc |
| `LIBRESSL_PREFIX` | `own` in the container, else empty | the crypto library libdatachannel's DTLS-SRTP is built against: a prefix with `lib/libssl.a`, `lib/libcrypto.a` and `include/` (libtacky passes its LibreSSL). `own`: `make libressl`'s. Empty: CMake's `find_package(OpenSSL)` finds the system's |
| `JOBS` | every thread but one | parallel build and test jobs |
| `BUILD_TYPE` | `Release` | libdatachannel's, the engines' and libanother_rtc's CMake build type |
| `VPX_TARGET` | native, or `generic-gnu` without nasm/yasm | libvpx's configure target |
| `CMAKE`, `NINJA`, `CTEST`, `GCOV`, `PYTHON3` | the names | the tools |
| `OFFLINE` | `$TCL_OFFLINE` | `1`: never download |
| `COV`, `DOCS_CHECK` | empty | `docs`: the coverage run to read, and check-only |
| `WIN_BUILD_DIR` | `BUILD_DIR/windows` (`_build/windows` in the image) | the Windows trees: `prefix/` (LibreSSL, libdatachannel), `rtcma/`, `rtcmv/`, `another_rtc/` |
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
git clone <another-rtc>
git -C another-rtc submodule update --init --recursive --depth 1
```

The build never writes into it: `make` hard-links it into
`BUILD_DIR/libdatachannel-src` and applies the patches there.

## The patches

One patch is left, and it is LibreSSL's, not libdatachannel's:
`patches/libressl-dtls-no-query-mtu.patch`, applied when another-rtc builds
LibreSSL itself (`make libressl` and `win-libressl`). LibreSSL 4.3.2's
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
`BUILD_DIR/libdatachannel-src/.another-rtc-patched` is made only once every
patch applied, so a failed or partial patch leaves nothing make would take
as up to date; a new or changed patch rebuilds the copy and starts
libdatachannel's cmake trees afresh.

## Fetched sources

Opus **1.6.1** (into rtc-ma) and libvpx **1.15.2** (into rtc-mv) are
release tarballs fetched into `DL_DIR` by `make sources`, each checked
against its sha256 (`6ffcb593…` and `26fcd3db…`, in the Makefile) before it
is kept: the download goes to `<name>.part`, and a mismatch deletes it.
LibreSSL **4.3.2** (`edf01aee…`, for `make libressl` and the Windows build)
and Tcl **9.0.3** (`2537ba0c…`, the Windows build's headers and MinGW stub
library) are fetched the same way when a goal needs them.
`OFFLINE=1` (or libtacky's `TCL_OFFLINE=1`) turns a missing tarball into an
error instead of a download, for sandboxed builds that stage the tarballs
beforehand.

## License

GPL-3.0-or-later; see `LICENSE`. libdatachannel is MPL-2.0, Opus BSD,
libvpx BSD, miniaudio public domain or MIT-0, and rtc-ma's vendored
speexdsp jitter buffer BSD.
