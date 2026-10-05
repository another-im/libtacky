# another-rtc

Formerly fartc (fucking awesome rtc): the name is what it sounded like, we fart on WebRTC ☺

The in-process media stack of libtacky: calls and direct files over
[libdatachannel](https://libdatachannel.org/) (ICE, DTLS-SRTP, SCTP), with
an audio engine of our own (miniaudio, Opus, a jitter buffer) and a video
engine of our own (V4L2 camera, VP8 over libvpx, a frame stream the front
end reads), each bound to Tcl 9.

another-rtc is libtacky's **optional native media backend**, chosen at build time
with `MEDIA_BACKEND=another-rtc`. The alternative is the **bundled webrtc
backend** (libwebrtc whole, from a pinned prebuilt, in libtacky's
`tacky-media/webrtc`), which stays in libtacky; libtacky builds another-rtc
through this repository's Makefile and loads the three extensions below
through `lib/tackymedia/media_datachannel.tcl`, unchanged.

Until 2026-10-05 this was `tacky-media/` in libtacky (and before 2026-09-29
the repository another-rtc); its history came along with `git subtree
split`.

The same stack is also a C library, **libanother_rtc**, behind
[`include/another_rtc.h`](include/another_rtc.h): libtacky's media backend API in C, for
programs outside tacky and anything that binds C (below, "C API").

## What it builds

Three Tcl 9 extensions, stubs-linked, installed under `EXT_DIR`:

| directory | files | package | commands |
|---|---|---|---|
| `EXT_DIR/rtc/` | `rtc.so`, `pkgIndex.tcl`, `libdatachannel.so*` | `tackymedia::datachannel::rtc` 0.1.0 | `::tacky::media::datachannel::rtc::*` |
| `EXT_DIR/rtcma/` | `rtcma.so`, `pkgIndex.tcl` | `tackymedia::datachannel::audio` 0.1.0 | `::tacky::media::datachannel::audio::*` |
| `EXT_DIR/rtcmv/` | `rtcmv.so`, `pkgIndex.tcl` | `tackymedia::datachannel::video` 0.1.0 | `::tacky::media::datachannel::video::*` |

`rtc.so`'s RUNPATH is `$ORIGIN` (libdatachannel is copied beside it) and
`rtcma.so`'s and `rtcmv.so`'s is `$ORIGIN/../rtc`, so the three directories
load from wherever `EXT_DIR` is moved, as long as they stay siblings. Opus
is linked statically into `rtcma.so` and libvpx into `rtcmv.so`.

For Windows x64, `make win-tcl-ext` cross-builds the same three as DLLs
(MinGW-w64) into `WIN_EXT_DIR/{rtc,rtcma,rtcmv}/`: `rtc.dll`, `rtcma.dll`,
`rtcmv.dll`, each with its `pkgIndex.tcl` (the same file: it loads
`<name>[info sharedlibextension]`) and a copy of `libdatachannel.dll`
(LibreSSL linked in statically). Every DLL links its GCC runtime statically,
so they import only Windows' own DLLs and `libdatachannel.dll`; Tcl's `load`
searches the DLL's own directory, and Windows takes a module already loaded
under the same name, so the three share one libdatachannel whichever loads
first. rtc-mv has no Windows camera backend yet (receive-only, as in
libtacky's Windows archive). They are built and checked (`win-verify`: PE32+
x86-64, the imports) but not run here: there is no Windows in the image.

## C API (another_rtc.h)

`include/another_rtc.h` is libtacky's media backend API -- the contract of
`lib/tackymedia/media.tcl`, RTCPeerConnection-shaped -- as one C11 header,
and `libanother_rtc` (`make lib`) implements it over this repository's engines:
libdatachannel's C API for peers, tracks and data channels, rtc-ma for audio
devices, Opus and jitter, rtc-mv for the camera, VP8 and frame streams. It is
`lib/tackymedia/media_another_rtc.tcl` (libtacky's Tcl adapter over the three
extensions) in C: the same m-lines and payload types, the same pre-added
tracks for a multi-line offer, the same device fallback, the same data
channel pacing and teardown order. There is no Tcl in it. libtacky's webrtc
backend (libwebrtc, `tacky-media/webrtc` in libtacky) implements the same
header, so a host links either and calls the same functions; what one backend
cannot do answers `ANOTHER_RTC_E_UNSUPPORTED` and its capability bit is 0. The Tcl
packages here stay as they are; rebinding them (and libtacky's adapters) onto
another_rtc.h is what makes the header usable from Tcl too, and is the next step.

media.tcl's commands are its functions, one each:

| media.tcl | another_rtc.h | another-rtc |
|---|---|---|
| `open -frame-dir`, `close` | `another_rtc_open` (`another_rtc_config`), `another_rtc_close` | yes |
| `capabilities`, `capability` | `another_rtc_capabilities`, `another_rtc_capability` | `sharedCapture`, `iceRestart`, `preview` are 0 |
| `codecs`, `payloadTypes` | `another_rtc_codecs`, `another_rtc_payload_types` | opus / vp8; 111 opus/48000/2, 96 VP8/90000 |
| `createPeer -ice-servers -data`, `closePeer` | `another_rtc_create_peer` (`another_rtc_peer_config`), `another_rtc_close_peer` | yes |
| `addTrack -kind -direction` | `another_rtc_add_track` | yes |
| `setLocalDescription`, `setRemoteDescription`, `addRemoteCandidate` | `another_rtc_set_local_description`, `another_rtc_set_remote_description`, `another_rtc_add_remote_candidate` | yes (autoAnswer, trickle) |
| `openDataChannel`, `sendData`, `closeData` | `another_rtc_open_data_channel`, `another_rtc_send_data`, `another_rtc_close_data`, and `another_rtc_buffered_amount` | yes |
| `attachAudio`, `setAudioDevice`, `setAudioVolume` | `another_rtc_attach_audio`, `another_rtc_set_audio_device`, `another_rtc_set_audio_volume` | yes |
| `attachVideoSender`, `attachVideoReceiver`, `setVideoEnabled`, `setVideoDevice` | `another_rtc_attach_video_sender`, `another_rtc_attach_video_receiver`, `another_rtc_set_video_enabled`, `another_rtc_set_video_device` | yes (a camera per pc) |
| `openPreview`, `closePreview` | `another_rtc_open_preview`, `another_rtc_close_preview` | `ANOTHER_RTC_E_UNSUPPORTED`: no camera shared by every pc |
| `enumerateAudioDevices`, `enumerateCameras` | `another_rtc_enumerate_audio_devices`, `another_rtc_enumerate_cameras` | yes, synchronous (`another_rtc_free`) |
| `status`, the test hooks' stats | `another_rtc_status_get`, `another_rtc_pc_stats` | RTP counters -1 |

**Events and threads.** Every call returns at once with `ANOTHER_RTC_OK` or a
negative `ANOTHER_RTC_E_*` and never blocks on the network; a negative return is a
refusal (a NULL or closed pc, a bad argument, out of turn) with nothing
queued. The outcome comes as events: one callback per backend, given to
`another_rtc_open`, receives a `another_rtc_event` per media.tcl event dict
(`localDescription`, `iceCandidate`, `gatheringState`, `connectionState`,
`track`, `videoChannel`, `deviceFallback`, `error`, `dataChannel`,
`dataMessage`, `dataLow`), its strings valid during the call. By default
events are delivered only on the thread that calls `another_rtc_poll(b,
timeout_ms)` -- libdatachannel's, rtc-ma's and rtc-mv's threads only queue --
so a single-threaded host (every host of libtacky is one at this boundary)
polls, or waits on `another_rtc_poll_fd` in its own loop and polls when it is
readable. With `ANOTHER_RTC_FLAG_EVENT_THREAD` another-rtc delivers from a thread of its
own instead. Calls may come from any thread and from inside the callback;
after `another_rtc_close_peer` returns no event of that pc is delivered. The log
(libdatachannel's, rtc-ma's, rtc-mv's and another-rtc's lines) goes to a callback
of its own, from any thread.

**An offer:**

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

**Linking.** `make install PREFIX=<dir>` installs `lib/libanother_rtc.so.1` (rtc-ma,
rtc-mv, Opus and libvpx inside, only `another_rtc_*` exported, RUNPATH `$ORIGIN`),
`lib/libanother_rtc.a` (the same objects in one archive), the patched
`libdatachannel.so*` both link, `include/another_rtc.h` and
`lib/pkgconfig/another_rtc.pc` (relocatable: its prefix is the file's own place):

```sh
export PKG_CONFIG_PATH=<dir>/lib/pkgconfig
cc offer.c $(pkg-config --cflags --libs another_rtc) -Wl,-rpath,$(pkg-config --variable=libdir another_rtc)
cc offer.c $(pkg-config --cflags another_rtc) <dir>/lib/libanother_rtc.a $(pkg-config --static --libs-only-L another_rtc) \
   -ldatachannel -lpthread -ldl -lm      # static: libdatachannel stays shared
```

On a Linux host `make install` runs in the container, where only this
checkout is mounted: give a `PREFIX` inside it (e.g. `_build/linux/stage`)
and copy from there, or install with `HOST=1` on a machine set up to build.

**Versioning.** `ANOTHER_RTC_ABI_MAJOR` changes with any incompatible change (a
function, a struct layout, an enum value, a meaning) and is the soname
(`libanother_rtc.so.1`); `ANOTHER_RTC_ABI_MINOR` grows with additions only (a function, an
enum value, a field at the end of a struct passed with its size). A program
built against x.y runs on any x.z with z >= y: it puts `ANOTHER_RTC_ABI_VERSION`
in `another_rtc_config.abi`, and `another_rtc_open` refuses another major or a later
minor with `ANOTHER_RTC_E_VERSION`. `another_rtc_abi_version()` says what the library
has. The library's version is the ABI's (`1.0.0`).

**Tests.** `make test-another-rtc` (part of `make test`) runs `tests/test_another_rtc.c`
-- two backends in one process on rtc-ma's null backend and rtc-mv's test
camera: a loopback call (offer/answer and trickle ICE through the events,
audio both ways, video one way read back off the frame stream), a data
channel round trip, devices and `deviceFallback`, every refusal and error
event, close in every order -- and `tests/test_another_rtc_shared.c`, the shared
library through another_rtc.h alone. `make coverage` counts `src/another_rtc.c` with the
engines.

## Layout

| path | what |
|---|---|
| `include/another_rtc.h`, `src/another_rtc.c` | the C API and libanother_rtc (above) |
| `CMakeLists.txt`, `cmake/` | libanother_rtc's CMake project (`make lib` configures it), its archive merge and `another_rtc.pc` |
| `tests/` | libanother_rtc's tests |
| `rtc-ma/` | the audio engine (C library `rtcma`) and its Tcl binding `rtc-ma/tcl` |
| `rtc-mv/` | the video engine (C library `rtcmv`), its Tcl binding `rtc-mv/tcl` and Tk viewer |
| `tcl/` | the libdatachannel binding `rtc`: a CMake project, its generator `tcl/tools/gen.tcl`, its tcltest suites `tcl/tests` |
| `third_party/libdatachannel` | the submodule (below) |
| `patches/libdatachannel-*.patch` | what we change in libdatachannel (below) |
| `find-openssl.cmake` | a CMake project-include for static builds against libdatachannel's installed export (below) |
| `tools/gcov-union.py` | one coverage row per source built into two objects |
| `tools/coverage-report.py` | the per-file coverage table |
| `docker/run.sh` | runs a command in libtacky's build image, this checkout at `/src` (below) |
| `docker/in-image.sh` | the build inside it: one make per goal, the tree under `_build/<linux\|windows>` |
| `patches/libressl-*.patch` | what we change in LibreSSL, when we build it (below) |
| `Makefile` | everything below |

## The submodule

`third_party/libdatachannel` is libdatachannel **v0.24.3** (commit
`c6696d15`), with its own `deps/` submodules (libjuice, libsrtp, usrsctp,
plog, json). A fresh clone:

```sh
git clone <another-rtc>
git -C another-rtc submodule update --init --recursive --depth 1
```

The build never writes into it: `make` hard-links it into
`BUILD_DIR/libdatachannel-src` and applies the patches there.

## The patches

`patches/libdatachannel-dtls-bio-lock.patch`: libdatachannel 0.24.3's
OpenSSL `DtlsTransport::doRecv` wrote incoming records into the SSL's input
BIO without the SSL mutex while `start()` ran the first handshake under it;
a peer's first flight arriving during that handshake failed it at once
("Handshake failed: fatal I/O error"). The write now takes the mutex.

`patches/libdatachannel-export-media-api.patch`: five functions of `rtc.h`'s
media section (`rtcGetTrackPayloadTypesForCodec`, `rtcGetSsrcsForTrack`,
`rtcGetCNameForSsrc`, `rtcGetSsrcsForType`, `rtcSetSsrcForType`) lacked
`RTC_C_EXPORT`. Nothing changes on ELF or Mach-O, but a Windows DLL exports
only what is marked, so `rtcma.dll` could not link against
`libdatachannel.dll` without it.

`patches/libressl-dtls-no-query-mtu.patch` (libtacky's, applied when another-rtc
builds LibreSSL itself: `make libressl` and `win-libressl`): LibreSSL 4.3.2
cut the DTLS MTU to the BIO's fallback (0 under libdatachannel) after two
unanswered retransmissions even with `SSL_OP_NO_QUERY_MTU`, and the third
one aborted the process.

Every `patches/libdatachannel-*.patch` is applied, in name order, to the
hard-linked copy (`patch` replaces a file rather than writing through the
link). The stamp `BUILD_DIR/libdatachannel-src/.another-rtc-patched` is made
only once every patch applied, so a failed or partial patch leaves nothing
make would take as up to date; a new or changed patch rebuilds the copy and
starts libdatachannel's cmake trees afresh.

## Fetched sources

Opus **1.6.1** (into `rtcma.so`) and libvpx **1.15.2** (into `rtcmv.so`) are
release tarballs fetched into `DL_DIR` by `make sources`, each checked
against its sha256 (`6ffcb593…` and `26fcd3db…`, in the Makefile) before it
is kept: the download goes to `<name>.part`, and a mismatch deletes it.
LibreSSL **4.3.2** (`edf01aee…`, for `make libressl` and the Windows build)
and Tcl **9.0.3** (`2537ba0c…`, the Windows build's headers and MinGW stub
library) are fetched the same way when a goal needs them.
`OFFLINE=1` (or libtacky's `TCL_OFFLINE=1`) turns a missing tarball into an
error instead of a download, for sandboxed builds that stage the tarballs
beforehand.

## Building

Where `make` runs depends on the machine, as in libtacky:

- **Linux**: in a container. On a Linux host every goal but `help` starts
  libtacky's build image through `docker/run.sh` and runs there, through
  `docker/in-image.sh` (one make per goal, the command line's variables
  passed along, every tree under `_build/linux`). The `win-*` goals run in
  libtacky's **windows** image instead, under `_build/windows`. Both share
  the tarballs in `_build/dl` and ccache's cache in `_build/.ccache`.
- **Windows**: cross-built in that windows image (`make win-tcl-ext`); there
  is no native Windows build.
- **macOS**: on the host, unchanged (`uname` is `Darwin`): Xcode's
  toolchain, the system's or a given LibreSSL, nothing in a container.

```sh
make                   # help: the goals, the variables, and where each goal runs
make tcl-ext           # Linux: in libtacky-build:linux, into _build/linux/ext
make test              # rtc 2/2, rtc-ma 11/11, rtc-mv 21/21, another-rtc 2/2 ctest suites and the load check
make lib               # libanother_rtc.so.1 and libanother_rtc.a into _build/linux/another_rtc
make install PREFIX=_build/linux/stage
make coverage
make win-tcl-ext       # Windows x64 DLLs, in libtacky-build:windows, into _build/windows/ext
```

`make -n <goal>` on a Linux host shows the delegation
(`docker/run.sh docker/in-image.sh <goal> <vars>`). Nothing delegates when
make already runs in a container (`ANOTHER_RTC_IN_CONTAINER`, which
`docker/run.sh` sets, libtacky's `LIBTACKY_IN_CONTAINER`, or `/.dockerenv`
and `/run/.containerenv`), when it is a sub-make (libtacky's build calling
this Makefile), or with `HOST=1`, for a Linux machine set up to build
without containers. `docker/run.sh` also runs anything else in the image:
`docker/run.sh bash` for a shell, `docker/run.sh make tcl-ext test` for one
make with the default `BUILD_DIR=_build`, `docker/run.sh windows …` for the
windows image.

### The container engine

`docker/run.sh` takes `$CONTAINER_ENGINE` (a name or a path; the older
`CONTAINER_RUNTIME` too), else `podman`, else `docker` -- libtacky's own
choice, so both repositories use one image store. The command runs at `/src`
(this checkout, and only it, is mounted) as the invoking user: rootless
podman with `--userns=keep-id`, rootful docker or podman with
`--user uid:gid`, rootless docker as its mapped root, so nothing lands
owned by anyone else; `HOME` is `/tmp`. `ANOTHER_RTC_RUN_ARGS` adds `run` flags
(split on spaces), e.g. a LibreSSL prefix built elsewhere:

```sh
ANOTHER_RTC_RUN_ARGS="-v /path/to/libressl/prefix:/opt/libressl:ro" \
    make tcl-ext LIBRESSL_PREFIX=/opt/libressl
```

### The images

another-rtc has no image of its own: it builds in **libtacky's**, so its
extensions come out of the toolchain libtacky's archive does.

| profile | image | from libtacky's | what another-rtc uses of it |
|---|---|---|---|
| `linux` | `libtacky-build:linux` | `docker/linux.Dockerfile` (Debian) | gcc, cmake, ninja, nasm, ccache, Tcl 9 (`ANOTHER_IM_TCL*` in the environment); no OpenSSL |
| `windows` | `libtacky-build:windows` | `docker/windows.Dockerfile` (Rocky 9) | MinGW-w64 (gcc 14, posix threads, winpthreads-static), cmake, ninja, nasm, a native `tclsh9.0` |

They are not published to a registry; libtacky builds them, and another-rtc only
uses what is in the engine's store. To get them, from a libtacky checkout:

```sh
docker/run.sh true             # builds libtacky-build:linux
docker/run.sh windows true     # builds libtacky-build:windows
```

or from here, pointing at one (built exactly as libtacky's `docker/run.sh`
would, with its tag and Dockerfile-hash label, so libtacky then takes it as
current):

```sh
LIBTACKY_DIR=/path/to/libtacky docker/run.sh true
LIBTACKY_DIR=/path/to/libtacky docker/run.sh windows true
```

A missing image is an error saying the same. `ANOTHER_RTC_IMAGE=<tag>` runs in
another image with the same toolchain. another-rtc's build itself needs no libtacky
checkout: only the images.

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
| `sources` | fetch the Opus and libvpx tarballs into `DL_DIR`, checksum checked |
| `codecs` | unpack them into `BUILD_DIR` (checked again first) |
| `libressl` | LibreSSL 4.3.2, static and PIC, `patches/libressl-*.patch` applied, into `BUILD_DIR/libressl/prefix` (what `LIBRESSL_PREFIX=own` uses) |
| `tcl-ext` | libdatachannel (patched, shared), Opus, libvpx, rtc-ma, rtc-mv and the `rtc` binding, and install the three extensions into `EXT_DIR` |
| `libdatachannel` | the shared library alone, installed to `BUILD_DIR/prefix` |
| `libdatachannel-static` | the same library as PIC static archives (with juice, srtp2, usrsctp) in `BUILD_DIR/static/prefix`, for a host that links the bindings into one archive |
| `rtc`, `rtcma`, `rtcmv` | one extension each |
| `lib` | libanother_rtc (another_rtc.h's library), shared and static, into `BUILD_DIR/another_rtc`, from rtc-ma's and rtc-mv's trees |
| `install` | libanother_rtc, the libdatachannel it links, `another_rtc.h` and `another_rtc.pc` into `PREFIX` |
| `test` | `test-load`, `test-rtc`, `test-audio`, `test-video` and `test-another-rtc` |
| `test-load` | the three packages load from `EXT_DIR` under `TCLSH9`; rtcma enumerates audio devices and rtcmv cameras (none is fine) |
| `test-rtc` | the binding's tcltest suites (ctest) |
| `test-audio` | rtc-ma's ctest suite without the `audible` label (those open a real device); the headless tests run on miniaudio's null backend, in the test-only `rtcma_testnull` that `RTCMA_TEST_NULL_BACKEND=ON` builds beside the extension (the extension itself never carries it) |
| `test-video` | rtc-mv's ctest suite on the synthetic camera (`RTCMV_CAMERA=test`) |
| `test-another-rtc` | libanother_rtc's ctest suite: `test_another_rtc` (rtc-ma's null backend, rtc-mv's test camera) and `test_another_rtc_shared` |
| `coverage` | `coverage-build`, `coverage-run`, `coverage-report` |
| `coverage-build` | instrumented (`--coverage`, `-O0`) trees of the three and of libanother_rtc under `COV_DIR/media`, rtc-ma with its null backend and rtc-mv with `RTCMV_TESTING=ON` (the seams its fake V4L2 device, libvpx failures and held decode thread need), installed into `COV_DIR/ext/{rtc,rtcma,rtcmv}` |
| `coverage-run` | the four ctest suites and the load check over that build; a failure is reported, not fatal (it still measured what it ran) |
| `coverage-report` | gcov into `COV_DIR/c/media-{rtc,rtcma,rtcmv,another_rtc}.gcov.txt`, the never-run lines into `COV_DIR/c/media-<tree>.missed`, and the per-file table |
| `generate` | regenerate `tcl/tcl/rtc_generated.{c,h}` from the submodule's `include/rtc/rtc.h` |
| `check-generated` | the checked-in generated files are what `generate` would write now |
| `win-tcl-ext` | the three extensions as Windows x64 DLLs into `WIN_EXT_DIR`, then `win-verify` (windows image) |
| `win-libressl`, `win-tclstub`, `win-libdatachannel`, `win-codecs` | its parts: LibreSSL for MinGW, Tcl's MinGW `libtclstub.a` (from Tcl's own `win/configure`) and headers, `libdatachannel.dll`, the unpacked codecs |
| `win-verify` | every DLL under `WIN_EXT_DIR` is PE32+ x86-64 and imports only Windows' DLLs and `libdatachannel.dll` |
| `win-clean` | drop `WIN_BUILD_DIR` |
| `clean` | the cmake trees, the patched copy, the prefixes (our LibreSSL's too), the unpacked codecs and the installed extensions |
| `distclean` | `clean` and the tarballs |

A host that wants its own suites to run against the instrumented build calls
`coverage-build`, points them at `COV_DIR/ext`, and then `coverage-run` and
`coverage-report`, as libtacky's `coverage-all` does.

### Variables

| variable | default | what |
|---|---|---|
| `BUILD_DIR` | `./_build` | every build tree: `libdatachannel-src/`, `libdatachannel/`, `prefix/`, `static/`, `opus-1.6.1/`, `libvpx-1.15.2/`, `rtc/`, `rtcma/`, `rtcmv/`, `another_rtc/` |
| `EXT_DIR` | `BUILD_DIR/ext` | where `tcl-ext` installs `rtc/`, `rtcma/`, `rtcmv/` |
| `DL_DIR` | `BUILD_DIR/dl` | the tarballs |
| `COV_DIR` | `BUILD_DIR/cov` | `media/` (the instrumented trees), `ext/`, `c/` (the gcov output) |
| `LIBRESSL_PREFIX` | `own` in the container, else empty | the crypto library libdatachannel's DTLS-SRTP is built against: a prefix with `lib/libssl.a`, `lib/libcrypto.a` and `include/` (libtacky passes its LibreSSL). `own`: `make libressl`'s. Empty: CMake's `find_package(OpenSSL)` finds the system's |
| `TCL9_INCLUDE` | `$ANOTHER_IM_TCL9_INCLUDE` or `/usr/include/tcl9.0` | Tcl 9 headers |
| `TCL9_STUB` | `$ANOTHER_IM_TCL9_STUB` or `/usr/lib/x86_64-linux-gnu/libtclstub9.0.a` | the stub library, by path: the bindings' `find_library(tclstub)` cannot match a versioned `libtclstub9.0.a` |
| `TCLSH9` | `$ANOTHER_IM_TCLSH9` or `tclsh9.0` | the interpreter the Tcl tests, the load check and the generator run under (given to the ctest suites by path) |
| `JOBS` | every thread but one | parallel build and test jobs |
| `BUILD_TYPE` | `Release` | libdatachannel's and the extensions' CMake build type |
| `VPX_TARGET` | native, or `generic-gnu` without nasm/yasm | libvpx's configure target |
| `CMAKE`, `NINJA`, `CTEST`, `GCOV`, `PYTHON3` | the names | the tools |
| `OFFLINE` | `$TCL_OFFLINE` | `1`: never download |
| `WIN_BUILD_DIR` | `BUILD_DIR/windows` (`_build/windows` in the image) | the Windows trees: `prefix/` (LibreSSL, libdatachannel), `tcl9.0.3/`, `tclstub/`, `rtc/`, `rtcma/`, `rtcmv/` |
| `WIN_EXT_DIR` | `WIN_BUILD_DIR/ext` | where `win-tcl-ext` installs |
| `WIN_TRIPLE`, `WIN_SYSROOT` | `x86_64-w64-mingw32`, `/usr/<triple>/sys-root/mingw` | the MinGW toolchain (Fedora's layout) |
| `WIN_VPX_TARGET` | `x86_64-win64-gcc` | libvpx's configure target for Windows |
| `PREFIX` | `/usr/local` | where `install` puts libanother_rtc |
| `HOST` | empty | `1`: run every goal here, never in a container |

`CMAKE_POLICY_VERSION_MINIMUM=3.5` is set in the environment of every cmake
and ninja run: CMake 4 refuses the old `cmake_minimum_required` of
libdatachannel's submodules and Opus, and the environment is the only form
that reaches `ExternalProject` sub-builds.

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
`load` a shared object) compiles the bindings' `*_tcl_static` targets from
`rtc-ma/`, `rtc-mv/` and `tcl/` against `make libdatachannel-static`'s
prefix and the unpacked codecs (`make codecs`), passing
`-DCMAKE_PROJECT_INCLUDE=find-openssl.cmake`: libdatachannel's installed
export names `OpenSSL::SSL` without finding it, which a shared consumer never
notices and a static one fails on. libtacky's webrtc backend compiles rtc-mv's
frame-stream sources too (its `RTCMV_SRC`).

## The binding's generator

`tcl/tools/gen.tcl` reads libdatachannel's `rtc.h` and writes
`tcl/tcl/rtc_generated.c` and `tcl/tcl/rtc_generated.h`: one Tcl command per
`rtc*` function that fits its four patterns (the receiver class from the
first int argument, out-strings, callback setters, plain int methods); the
rest is hand-written in `tcl/tcl/rtc_special.c`. After moving the submodule:

```sh
make generate            # rewrites the two files from third_party/libdatachannel/include/rtc/rtc.h
make check-generated     # or only check that they are current
```

## License

GPL-3.0-or-later; see `LICENSE`. libdatachannel is MPL-2.0, Opus BSD,
libvpx BSD, miniaudio public domain or MIT-0, and rtc-ma's vendored
speexdsp jitter buffer BSD.
