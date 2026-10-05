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
- **Tcl 9**: with Tcl on the build machine the same engines are also three
  loadable extensions, `another_rtc::rtc`, `another_rtc::audio` and
  `another_rtc::video` ("From Tcl").
- **libtacky**: the XMPP client library loads those three as its optional
  native media backend, `MEDIA_BACKEND=another-rtc`, beside its bundled
  libwebrtc one ("From libtacky").

Release 0.1.2 (tag `v0.1.2`, what libtacky pins its submodule to). The C ABI
is versioned apart, 1.0 (`ANOTHER_RTC_ABI_MAJOR.MINOR`, the soname's
major): a program built against 1.y runs on any 1.z with z >= y, whatever
the release. Licence GPL-3.0-or-later
(`LICENSE`). Formerly fartc (fucking awesome rtc): the name is what it
sounded like, we fart on WebRTC ☺. Until 2026-10-05 the code was
`tacky-media/` in libtacky; its history came along with `git subtree split`.

## Architecture

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| `include/`, `src/` | C | libanother_rtc: the C API over libdatachannel, rtc-ma and rtc-mv | 2,094 | 1,264 | C 100.0 % lines |
| `rtc-ma/` | C, CMake | the audio engine: miniaudio devices, Opus, the jitter buffer, RTP | 1,968 | 2,559 | C 99.9 % lines |
| `rtc-mv/` | C, CMake | the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams | 2,977 | 3,493 | C 99.1 % lines |
| `ext/rtc/` | C, Tcl, CMake | the Tcl 9 binding of libdatachannel, `another_rtc::rtc`, and its generator | 1,252 (+ 730 generated) | 669 | C 98.4 % lines |
| `ext/rtcma/` | C, CMake, Tcl | rtc-ma's Tcl 9 binding, `another_rtc::audio` | 580 | 276 | C 100.0 % lines |
| `ext/rtcmv/` | C, CMake, Tcl | rtc-mv's Tcl 9 binding, `another_rtc::video`, and the Tk viewer `another_rtc::view` | 722 | 150 | C 97.0 % lines |
| everything else | make, Python, CMake, sh | the Makefile, the CMake projects, docker/, tools/ | 932 | 0 | -- |
| **total** (without *everything else*) | C 8,590 · Tcl 400 | | **9,593** | **8,411** | C 99.3 % lines |

*code*: lines of code, without blank lines, comments, the vendored sources (libdatachannel, speexdsp, miniaudio) and the generated binding; the total counts the components alone, by language in its second column, and leaves the *everything else* row out. *tests*: the lines of test code that exercise the component. *coverage*: the lines of the component's C that `make coverage` ran, on 2026-10-05 at commit `ced38eb`.
<!-- /stats:architecture -->

| path | what |
|---|---|
| `include/another_rtc.h`, `src/another_rtc.c` | the C API and libanother_rtc: the peers, tracks and data channels over libdatachannel's C API, the engines attached to them, one event queue |
| `rtc-ma/` | the audio engine, a C library (`rtcma.h`): capture and playback devices through miniaudio, Opus, RTP in and out, the speexdsp jitter buffer |
| `rtc-mv/` | the video engine, a C library (`rtcmv.h`): the V4L2 and synthetic cameras, VP8 encode and decode, RTP packetisation with NACK, PLI and REMB, the frame stream and its reader |
| `ext/` | the Tcl 9 extensions, as libtacky lays its own out: `ext/rtc` the libdatachannel binding `another_rtc::rtc` (`ext/rtc/tools/gen.tcl` writes most of it from libdatachannel's `rtc.h`, `ext/rtc/tcl/rtc_special.c` is the rest), `ext/rtcma` and `ext/rtcmv` the engines' bindings and the Tk viewer, each with its tests |
| `CMakeLists.txt`, `cmake/` | libanother_rtc's CMake project, its archive merge and `another_rtc.pc` |
| `tests/` | libanother_rtc's tests; the engines' and the bindings' are in their own `tests/` |
| `third_party/libdatachannel` | the submodule (v0.24.6, unpatched); `patches/` the one LibreSSL patch |
| `Makefile`, `docker/` | the build, on the host or in this repository's own images |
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
| Peers | **Stats.** Per-pc states, the selected candidate pair, the open sides and data counters; RTP packet counters are -1 (rtc-ma and rtc-mv do not expose them). | 🟡 WIP |
| Audio | **Opus, stereo, 48 kHz** as payload type 111, both directions, over rtc-ma's RTP; a speexdsp jitter buffer on receive. | 🔵 MOSTLY |
| Audio | **Devices.** Enumeration, selection and hot swap of capture and playback devices, per-kind volume, stable device ids across backends; an unknown id opens the default and says `deviceFallback`; a side no device serves is advisory. | 🔵 MOSTLY |
| Audio | **Headless.** rtc-ma's test build runs on miniaudio's null backend, which is how every suite runs in a container; the shipped engine never carries it. | 🔵 MOSTLY |
| Audio | **Echo cancellation, noise suppression.** None: miniaudio has none and nothing is added. | 🔴 TODO |
| Video | **VP8 over libvpx**, payload type 96, 90 kHz, with NACK, PLI, CCM FIR and REMB; keyframes on request, throttled; the encoder retuned to the peer's REMB. | 🔵 MOSTLY |
| Video | **Cameras.** V4L2 on Linux with enumeration, selection and hot swap (a camera per pc; a swap that fails keeps the camera it had), and a synthetic test camera (`RTCMV_CAMERA=test`). No camera on Windows yet: receive-only there. | 🟡 WIP |
| Video | **Frame streams.** Decoded I420 frames into a shared-memory ring behind a Unix socket in `frame_dir`, with a reader (`rtc-mv/src/rtcmv_stream_reader.c`) and a Tk viewer; the `videoChannel` event names the stream. A frame *callback* in the C API, for a host that renders in-process, is not there yet. | 🟡 WIP |
| Video | **Preview, shared capture.** `another_rtc_open_preview` wants one camera shared by every pc, and another-rtc opens one per pc: `ANOTHER_RTC_E_UNSUPPORTED`, capabilities 0. The per-pc preview stream (`videoChannel direction preview`) works. | 🔴 TODO |
| Data | **Data channels.** A data pc (one channel, no media) with open, close, binary messages, the buffered amount and `dataLow` pacing; a closed channel is replaced by the next one (glare handled as libwebrtc does). | 🔵 MOSTLY |
| Host | **Events and threads.** One callback per backend; delivery on the polling thread by default (`another_rtc_poll`, `another_rtc_poll_fd` for a host's own loop) or from the library's thread (`ANOTHER_RTC_FLAG_EVENT_THREAD`); calls from any thread and from inside the callback; no event of a pc after `another_rtc_close_peer` returns. | 🔵 MOSTLY |
| Host | **Logging.** One process-wide sink for libdatachannel's, rtc-ma's, rtc-mv's and the library's lines, with a level. | 🔵 MOSTLY |
| Host | **Linking.** `libanother_rtc.so.1` (engines, Opus and libvpx inside, only `another_rtc_*` exported, RUNPATH `$ORIGIN`) and `libanother_rtc.a`, both against a shared libdatachannel; `another_rtc.pc`. No CMake package config yet. | 🟡 WIP |
| Platforms | **Linux** (x86-64; glibc) built and tested in the container. **macOS** builds on the host with Xcode's toolchain (miniaudio's CoreAudio; no camera backend). **Windows x64** cross-built as the three Tcl DLLs (`win-tcl-ext`), receive-only video, not run here. No Android or iOS build of this stack: libtacky's mobile builds use its libwebrtc backend. | 🟡 WIP |
| Tcl | **The extensions.** `another_rtc::rtc` (every `rtc*` function of libdatachannel's `rtc.h` that fits the generator's patterns, plus hand-written queue and callback plumbing), `another_rtc::audio`, `another_rtc::video` and the Tk viewer `another_rtc::view`, stubs-linked, one `pkgIndex.tcl` each; libtacky's `media_datachannel.tcl` drives them. They bind the engines directly rather than `another_rtc.h`; rebinding them onto the C API, as one extension, is the planned next step. | 🔵 MOSTLY |

## Status and tests

<!-- stats:summary -->
9,593 lines of code and 8,411 lines of tests (the table under Architecture); 87 test cases defined (below). Coverage: C 99.3 % lines (the `make coverage` run on 2026-10-05 at commit `ced38eb`).
<!-- /stats:summary -->

`make test` runs the engines' ctest suites and libanother_rtc's, and with
Tcl the extensions' load check and the `rtc` binding's tcltest suites, all
headless: audio on miniaudio's null backend, video on the synthetic camera,
a loopback call between two backends in one process (offer/answer and
trickle ICE through the events, audio both ways, video one way read back
off the frame stream, a data channel round trip, every refusal and error
event, close in every order). Nothing here has been verified by hand
against other WebRTC stacks on every platform, which is why no row above is
DONE. On 2026-10-05, in the Linux image:

| suite | what ran | result |
|---|---|---:|
| rtc-ma (ctest, `-LE audible`) | the engine's headless tests on the null backend, its Tcl binding's | 11 of 11 passed |
| rtc-mv (ctest, `RTCMV_CAMERA=test`) | the engine's tests on the synthetic camera, its Tcl binding's | 21 of 21 passed |
| libanother_rtc (ctest) | `test_another_rtc`, `test_another_rtc_shared` | 2 of 2 passed |
| `ext/rtc` (ctest) | the binding's two tcltest suites | 2 of 2 passed |
| load check | the three packages load, devices and cameras enumerate | ok |
| `check-generated` | `ext/rtc/tcl/rtc_generated.{c,h}` are what the generator writes | current |
| `win-tcl-ext`, `win-verify` | the three DLLs over `libdatachannel.dll`, PE32+ x86-64, system imports only | built, verified |

`make coverage` the same day: libanother_rtc 100.0 % of its 1,283 lines, rtc-ma 99.9 %, rtc-mv 99.1 %, the Tcl bindings 98.5 %, 99.3 % over the 5,414 lines of our C (the per-component column above).

The figures in the tables are generated by `tools/stats.py` (`make docs`);
the coverage ones come from the last `make coverage` (`make docs
COV=_build/linux/cov` after one), whose per-file table `coverage-report`
prints and whose never-run lines are `COV_DIR/c/<tree>.missed`. The test
cases the tree defines, per suite family (a C test program is one ctest
case; the Tcl files' tcltest cases are counted):

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| C: libanother_rtc (tests/, ctest programs) | 2 | 2 |
| C: rtc-ma (ctest programs) | 15 | 15 |
| C: rtc-mv (ctest programs) | 23 | 23 |
| Tcl: the bindings (ext/*/tests, tcltest and scripts) | 6 | 47 |
| **total** | **46** | **87** |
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
has.

### From Tcl

With Tcl 9 on the build machine (`TCL=1`, the default when `tcl.h` is under
`TCL9_INCLUDE`; always in the Linux image), `make tcl-ext` installs three
stubs-linked extensions under `EXT_DIR`:

| directory | files | package | commands |
|---|---|---|---|
| `EXT_DIR/rtc/` | `rtc.so`, `pkgIndex.tcl`, `libdatachannel.so*` | `another_rtc::rtc` 0.1.0 | `::another_rtc::rtc::*` |
| `EXT_DIR/rtcma/` | `rtcma.so`, `pkgIndex.tcl` | `another_rtc::audio` 0.1.0 | `::another_rtc::audio::*` |
| `EXT_DIR/rtcmv/` | `rtcmv.so`, `pkgIndex.tcl` | `another_rtc::video` 0.1.0 | `::another_rtc::video::*` |

`rtc.so`'s RUNPATH is `$ORIGIN` (libdatachannel is copied beside it) and
`rtcma.so`'s and `rtcmv.so`'s is `$ORIGIN/../rtc`, so the three directories
load from wherever `EXT_DIR` is moved, as long as they stay siblings. Opus is
linked statically into `rtcma.so` and libvpx into `rtcmv.so`. Put the three
directories on `auto_path` (or `TCLLIBPATH`) and `package require` them;
`ext/rtc/README.md`, `ext/rtcma/README.md` and `rtc-mv/README.md` say what the
commands are. Each binding also builds as a static archive
(`*_tcl_static`) for a host that links the packages into its own
interpreter; the init functions are `Anotherrtc_Init`,
`Anotherrtcaudio_Init`, `Anotherrtcvideo_Init` and `Anotherrtcview_Init`.
Until 2026-10-05 the packages were `tackymedia::datachannel::*` and the
namespaces `::tacky::media::datachannel::*`.

For Windows x64, `make win-tcl-ext` cross-builds the same three as DLLs
(MinGW-w64) into `WIN_EXT_DIR/{rtc,rtcma,rtcmv}/`: `rtc.dll`, `rtcma.dll`,
`rtcmv.dll`, each with its `pkgIndex.tcl` (the same file: it loads
`<name>[info sharedlibextension]`) and a copy of `libdatachannel.dll`
(LibreSSL linked in statically). Every DLL links its GCC runtime statically,
so they import only Windows' own DLLs and `libdatachannel.dll`; Tcl's `load`
searches the DLL's own directory, and Windows takes a module already loaded
under the same name, so the three share one libdatachannel whichever loads
first. They are built and checked (`win-verify`: PE32+ x86-64, the imports)
but not run here: there is no Windows in the image.

### From libtacky

libtacky's build calls, with `MEDIA_BACKEND=another-rtc`,

```sh
make -C <another-rtc> tcl-ext EXT_DIR=<libtacky>/ext-tcl9 BUILD_DIR=<its media build tree> \
     DL_DIR=<its download dir> LIBRESSL_PREFIX=<its LibreSSL prefix> \
     TCL9_INCLUDE=… TCL9_STUB=… JOBS=…
```

and `test`, `coverage-build`/`coverage-run`/`coverage-report` the same way.
That make is a sub-make (and normally already in libtacky's image), so it
runs where libtacky's make runs and never starts a container of its own.
Its archive build (`libtacky.a`, for the bundled interpreter, which cannot
`load` a shared object) compiles the bindings' `*_tcl_static` targets (the
engines' trees build `ext/rtcma`'s and `ext/rtcmv`'s; `ext/rtc` is its own
project) against `make libdatachannel-static`'s
prefix and the unpacked codecs (`make codecs`), passing
`-DCMAKE_PROJECT_INCLUDE=find-openssl.cmake`: libdatachannel's installed
export names `OpenSSL::SSL` without finding it, which a shared consumer never
notices and a static one fails on. libtacky's webrtc backend compiles rtc-mv's
frame-stream sources too (its `RTCMV_SRC`). libtacky's adapter over the
three packages is `lib/tackymedia/media_datachannel.tcl`; it has to follow
the package rename above when libtacky moves to this repository.

## Building

Where `make` runs depends on the machine, as in libtacky:

- **Linux**: in a container. On a Linux host every goal but `help` and
  `docs` starts this repository's build image through `docker/run.sh` and
  runs there, through `docker/in-image.sh` (one make per goal, the command
  line's variables passed along, every tree under `_build/linux`). The
  `win-*` goals run in the **windows** image instead, under `_build/windows`.
  Both share the tarballs in `_build/dl` and ccache's cache in `_build/.ccache`.
- **Windows**: cross-built in that windows image (`make win-tcl-ext`); there
  is no native Windows build.
- **macOS**: on the host, unchanged (`uname` is `Darwin`): Xcode's
  toolchain, the system's or a given LibreSSL, nothing in a container.

```sh
make                   # help: the goals, the variables, and where each goal runs
make lib               # libanother_rtc.so.1 and libanother_rtc.a into _build/linux/another_rtc
make install PREFIX=_build/linux/stage
make test              # the engines' and libanother_rtc's ctest suites (+ the Tcl ones with TCL=1)
make tcl-ext           # the three Tcl extensions into _build/linux/ext (TCL=1)
make coverage          # the instrumented build, the suites, the per-file table
make docs COV=_build/linux/cov   # README.md's tables from that run (on the host)
make win-tcl-ext       # Windows x64 DLLs, in the windows image, into _build/windows/ext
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

### Tcl is optional

`TCL=1` builds the engines' trees with their Tcl bindings and makes
`tcl-ext`, `test-load`, `test-rtc`, `generate` and `check-generated`
available; `TCL=0` builds the C library alone, and those goals stop with a
message. The default is what the machine has: `tcl.h` under `TCL9_INCLUDE`.
`make lib`, `make install` and `make test` work either way (with `TCL=0`,
`test` runs the C suites alone). Flipping `TCL` reconfigures the engines'
trees; nothing else changes.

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
    make tcl-ext LIBRESSL_PREFIX=/opt/libressl
ANOTHER_RTC_RUN_ARGS="-v /var/cache/ccache:/ccache -e CCACHE_DIR=/ccache" make lib
```

### The images

another-rtc builds in images of its own, one Dockerfile each under
`docker/`, built by `docker/run.sh` when the one in the engine's store is
missing or not the one its Dockerfile describes (the file's hash rides along
as a label):

| profile | image | from | what is in it |
|---|---|---|---|
| `linux` | `another-rtc-build:linux` | `docker/linux.Dockerfile` (Debian trixie, pinned by digest) | gcc, cmake, ninja, ccache, nasm, python3, Tcl 9.0 and Tk 9.0 with their headers (`ANOTHER_IM_TCL*` in the environment), xvfb; no OpenSSL |
| `windows` | `another-rtc-build:windows` | `docker/windows.Dockerfile` (Rocky 9, the vault snapshot) | MinGW-w64 (Fedora's packages: gcc, posix threads, winpthreads-static), cmake, ninja, nasm, a native `tclsh9.0` built from the pinned tarball |

The toolchains are the ones libtacky's own images carry for the same
sources (the same Debian digest, the same Rocky snapshot and MinGW
packages), so an extension built here and libtacky's archive come out of
one compiler. `ANOTHER_RTC_IMAGE=<tag>` runs in another image with the same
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
| `engines` | rtc-ma and rtc-mv configured and built as archives in their own trees (`BUILD_DIR/rtcma`, `BUILD_DIR/rtcmv`), Opus and libvpx bundled; with `TCL=1` the trees carry the bindings' targets too |
| `lib` | libanother_rtc (another_rtc.h's library), shared and static, into `BUILD_DIR/another_rtc`, from the engines' archives |
| `install` | libanother_rtc, the libdatachannel it links, `another_rtc.h` and `another_rtc.pc` into `PREFIX` |
| `tcl-ext` | the three extensions into `EXT_DIR` (`TCL=1`) |
| `rtc`, `rtcma`, `rtcmv` | one extension each |
| `test` | `test-audio`, `test-video`, `test-another-rtc`, and with `TCL=1` `test-load` and `test-rtc` |
| `test-audio` | rtc-ma's ctest suite without the `audible` label (those open a real device); the headless tests run on miniaudio's null backend, in the test-only `rtcma_testnull` built beside the engine (the engine itself never carries it); with Tcl its binding's tests too |
| `test-video` | rtc-mv's ctest suite on the synthetic camera (`RTCMV_CAMERA=test`); with Tcl its binding's test too |
| `test-another-rtc` | libanother_rtc's ctest suite: `test_another_rtc` (rtc-ma's null backend, rtc-mv's test camera) and `test_another_rtc_shared` |
| `test-load` | the three packages load from `EXT_DIR` under `TCLSH9`; rtcma enumerates audio devices and rtcmv cameras (none is fine) |
| `test-rtc` | the `rtc` binding's tcltest suites (ctest) |
| `coverage` | `coverage-build`, `coverage-run`, `coverage-report` |
| `coverage-build` | instrumented (`--coverage`, `-O0`) trees of the engines, libanother_rtc and (with Tcl) the `rtc` binding under `COV_DIR/media`, rtc-ma with its null backend and rtc-mv with `RTCMV_TESTING=ON` (the seams its fake V4L2 device, libvpx failures and held decode thread need); with Tcl the extensions installed into `COV_DIR/ext/{rtc,rtcma,rtcmv}` |
| `coverage-run` | the ctest suites (and with Tcl the load check) over that build; a failure is reported, not fatal (it still measured what it ran) |
| `coverage-report` | gcov into `COV_DIR/c/{rtcma,rtcmv,another_rtc,rtc}.gcov.txt`, the never-run lines into `COV_DIR/c/<tree>.missed`, and the per-file table |
| `generate` | regenerate `ext/rtc/tcl/rtc_generated.{c,h}` from the submodule's `include/rtc/rtc.h` (`TCL=1`) |
| `check-generated` | the checked-in generated files are what `generate` would write now (`TCL=1`) |
| `win-tcl-ext` | the three extensions as Windows x64 DLLs into `WIN_EXT_DIR`, then `win-verify` (windows image) |
| `win-libressl`, `win-tclstub`, `win-libdatachannel`, `win-codecs` | its parts: LibreSSL for MinGW, Tcl's MinGW `libtclstub.a` (from Tcl's own `win/configure`) and headers, `libdatachannel.dll`, the unpacked codecs |
| `win-verify` | every DLL under `WIN_EXT_DIR` is PE32+ x86-64 and imports only Windows' DLLs and `libdatachannel.dll` |
| `win-clean` | drop `WIN_BUILD_DIR` |
| `clean` | the cmake trees, the hard-linked libdatachannel copy, the prefixes (our LibreSSL's too), the unpacked codecs and the installed extensions |
| `distclean` | `clean` and the tarballs |

A host that wants its own suites to run against the instrumented build calls
`coverage-build`, points them at `COV_DIR/ext`, and then `coverage-run` and
`coverage-report`, as libtacky's `coverage-all` does.

### Variables

| variable | default | what |
|---|---|---|
| `BUILD_DIR` | `./_build` | every build tree: `libdatachannel-src/`, `libdatachannel/`, `prefix/`, `static/`, `opus-1.6.1/`, `libvpx-1.15.2/`, `rtcma/`, `rtcmv/`, `another_rtc/`, `rtc/` |
| `EXT_DIR` | `BUILD_DIR/ext` | where `tcl-ext` installs `rtc/`, `rtcma/`, `rtcmv/` |
| `DL_DIR` | `BUILD_DIR/dl` | the tarballs |
| `COV_DIR` | `BUILD_DIR/cov` | `media/` (the instrumented trees), `ext/`, `c/` (the gcov output) |
| `PREFIX` | `/usr/local` | where `install` puts libanother_rtc |
| `TCL` | `1` when `TCL9_INCLUDE/tcl.h` exists, else `0` | whether the Tcl bindings and the Tcl goals are built (above) |
| `TCL9_INCLUDE` | `$ANOTHER_IM_TCL9_INCLUDE` or `/usr/include/tcl9.0` | Tcl 9 headers |
| `TCL9_STUB` | `$ANOTHER_IM_TCL9_STUB` or `/usr/lib/x86_64-linux-gnu/libtclstub9.0.a` | the stub library, by path: the bindings' `find_library(tclstub)` cannot match a versioned `libtclstub9.0.a` |
| `TCLSH9` | `$ANOTHER_IM_TCLSH9` or `tclsh9.0` | the interpreter the Tcl tests, the load check and the generator run under (given to the ctest suites by path) |
| `LIBRESSL_PREFIX` | `own` in the container, else empty | the crypto library libdatachannel's DTLS-SRTP is built against: a prefix with `lib/libssl.a`, `lib/libcrypto.a` and `include/` (libtacky passes its LibreSSL). `own`: `make libressl`'s. Empty: CMake's `find_package(OpenSSL)` finds the system's |
| `JOBS` | every thread but one | parallel build and test jobs |
| `BUILD_TYPE` | `Release` | libdatachannel's, the engines' and the extensions' CMake build type |
| `VPX_TARGET` | native, or `generic-gnu` without nasm/yasm | libvpx's configure target |
| `CMAKE`, `NINJA`, `CTEST`, `GCOV`, `PYTHON3` | the names | the tools |
| `OFFLINE` | `$TCL_OFFLINE` | `1`: never download |
| `COV`, `DOCS_CHECK` | empty | `docs`: the coverage run to read, and check-only |
| `WIN_BUILD_DIR` | `BUILD_DIR/windows` (`_build/windows` in the image) | the Windows trees: `prefix/` (LibreSSL, libdatachannel), `tcl9.0.3/`, `tclstub/`, `rtc/`, `rtcma/`, `rtcmv/` |
| `WIN_EXT_DIR` | `WIN_BUILD_DIR/ext` | where `win-tcl-ext` installs |
| `WIN_TRIPLE`, `WIN_SYSROOT` | `x86_64-w64-mingw32`, `/usr/<triple>/sys-root/mingw` | the MinGW toolchain (Fedora's layout) |
| `WIN_VPX_TARGET` | `x86_64-win64-gcc` | libvpx's configure target for Windows |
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

## The binding's generator

`ext/rtc/tools/gen.tcl` reads libdatachannel's `rtc.h` and writes
`ext/rtc/tcl/rtc_generated.c` and `ext/rtc/tcl/rtc_generated.h`: one Tcl command per
`rtc*` function that fits its four patterns (the receiver class from the
first int argument, out-strings, callback setters, plain int methods); the
rest is hand-written in `ext/rtc/tcl/rtc_special.c`. After moving the submodule:

```sh
make generate            # rewrites the two files from third_party/libdatachannel/include/rtc/rtc.h
make check-generated     # or only check that they are current
```

## License

GPL-3.0-or-later; see `LICENSE`. libdatachannel is MPL-2.0, Opus BSD,
libvpx BSD, miniaudio public domain or MIT-0, and rtc-ma's vendored
speexdsp jitter buffer BSD.
