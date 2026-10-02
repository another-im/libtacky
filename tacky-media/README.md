# tacky-media — the media library

Tacky's calls and direct files run on one of two in-process media backends,
both here, behind the backend-neutral API `tacky::media`
(`lib/tackymedia/media.tcl`, package `tackymedia`):

| backend | what | built as |
|---|---|---|
| `datachannel` | libdatachannel (ICE, DTLS-SRTP, SCTP) with our audio engine `rtc-ma/` (miniaudio, Opus, jitter buffer) and video engine `rtc-mv/` (V4L2 camera, VP8 over libvpx, a frame stream the front end reads) | three Tcl 9 extensions: the libdatachannel binding `tcl/` (package `tackymedia::datachannel::rtc`, commands `::tacky::media::datachannel::rtc::*`), `rtc-ma/tcl` (`tackymedia::datachannel::audio`, `::tacky::media::datachannel::audio::*`) and `rtc-mv/tcl` (`tackymedia::datachannel::video`, `::tacky::media::datachannel::video::*`; its Tk viewer `tackymedia::datachannel::view`); shared in `ext-tcl9/{rtc,rtcma,rtcmv}` for the suites, static in `libtacky.a` |
| `webrtc` | libwebrtc whole, from a pinned prebuilt: its codecs, echo cancellation and ICE | `webrtc/`, a library of its own, `libtacky_webrtc.so` (and its Android, Windows and macOS twins), loaded rather than linked: package `tackymedia::webrtc`, load prefix `Tackymediawebrtc`, commands `::tacky::media::webrtc::*`; `platforms/webrtc.mk` builds it |

The Tcl adapters over them are `lib/tackymedia/media_datachannel.tcl`
(package `tackymedia::datachannel`) and the wrapper itself; `host` (the
embedding app owns the media) and `remote` (the browser page does) are the
other two backends, in `lib/tackymedia` too.

Until 2026-09-29 this was the repository another-rtc (with rtc-ma and rtc-mv
as its submodules); the user ruled that the a/v stack cannot be used apart
from tacky, so it is a directory of libtacky with its history (subtree
merges). The packages were `rtc`, `rtcma`, `rtcmv`, `rtcmv_tk` and
`Tackywebrtc` then, the backend `rtc`; the old backend name is still taken by
`-media-backend` for the embedders that pass it.

## Choosing a backend

At build time, `MEDIA_BACKENDS` (deps.mk): a comma or space list out of
`datachannel` and `webrtc`, default both. Without `datachannel` the archive
carries no a/v natives and the shims compile with `-DTACKY_WITHOUT_AV` (as
iOS's always does: it runs on `host`); the Android, iOS and Windows builds
pick what they can (`platforms/*.mk`).

At run time, `-media-backend` (taco_type) names the primary. When the build
carries both in-process backends the other one is the fallback: it opens
when the primary fails to initialise (libtacky_webrtc missing or its init
failing, the datachannel natives absent), the fallback is logged, and `media
status` and `calls status` report it (`backend requested fallback reason`).
`tacky::media backends` lists what the build carries and how far along each
is (`open`, `available`, `loadable`); `tacky::media init -backend B
?-fallback F? ?-options {...}?` is the open-with-fallback the taco's media
module runs.

## What is here

| path | what |
|---|---|
| `tcl/` | the libdatachannel binding (it was libdatachannel-tcl, then another-tcl-libs/rtc; its own CMake project, generator `tools/gen.tcl`, tests) |
| `rtc-ma/` | the audio engine and its Tcl binding |
| `rtc-mv/` | the video engine, its Tcl binding and Tk viewer |
| `webrtc/` | the libwebrtc wrapper (its README says what it is built against) |
| `find-openssl.cmake` | a CMake project-include the static builds need (below) |
| `third_party/libdatachannel` | the one third-party source kept as a pinned submodule: `v0.24.3` (tag `c47f5d77`, commit `c6696d15`, an annotated tag object), with its `deps/` submodules |

Opus 1.6.1 (bundled statically into rtc-ma) and libvpx 1.15.2 (into rtc-mv)
are fetched by checksum into `_build/dl` the way LibreSSL is (`make
media-sources`; sha256 `6ffcb593…` and `26fcd3db…`); they were checked in
here until 2026-09-29. The libwebrtc prebuilt and its Chromium clang are
fetched by `platforms/webrtc.mk`, pinned by release and checksum.

## Build and test

```sh
make media                 # the datachannel natives: libdatachannel, rtc, rtcma, rtcmv into ext-tcl9/
make test-media            # the three load; rtcma sees the audio devices, rtcmv the cameras
make test-media-audio      # rtc-ma's ctest suite (the `audible` label left out)
make test-media-video      # rtc-mv's, over the synthetic camera
make webrtc                # libtacky_webrtc.so (fetches the pinned prebuilt)
make test-media-webrtc     # its fan-out ctest, loopback, peer handles, data-channel glare and ICE-server tests
```

Configuration, and why:

- **LibreSSL, not mbedtls.** `-DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF`, and
  `LIBRESSL_CMAKE_FLAGS` points libdatachannel's `find_package(OpenSSL)` at
  the LibreSSL prefix deps.mk builds from source for the whole tree: one
  crypto library (tacky-omemo and SQLCipher sit on the same one).
- **libdatachannel shared, installed to `MEDIA_BUILD/prefix`.** All three
  bindings consume it via `find_package(LibDataChannel)`; the `.so` is
  copied beside `rtc.so`. Bundling it into each extension would compile and
  link it three times into one process.
- **libdatachannel static too, installed to `MEDIA_BUILD/static/prefix`**,
  for the bundled interpreter, which cannot `load` a shared object: the
  Makefile builds the bindings' `*_tcl_static` targets (no stubs, against
  the bundled Tcl's headers) and folds them, the vendored juice, srtp2 and
  usrsctp, and the static opus and libvpx into `libtacky.a`.
  libdatachannel's installed export names `OpenSSL::SSL` without finding it,
  so the static configures pass `-DCMAKE_PROJECT_INCLUDE=find-openssl.cmake`.
- **`RUNPATH=$ORIGIN`** for `rtc.so`, `$ORIGIN/../rtc` for `rtcma.so` and
  `rtcmv.so`.
- **Explicit Tcl paths** (`TCL9_INCLUDE`, `TCL9_STUB`): the bindings'
  `find_library(tclstub)` cannot match a versioned `libtclstub9.0.a`.
- **`CMAKE_POLICY_VERSION_MINIMUM=3.5`** in the environment: CMake 4 refuses
  the old `cmake_minimum_required` of libdatachannel's submodules and opus,
  and the environment is the only form that reaches `ExternalProject`.
