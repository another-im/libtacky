# fartc (fucking awesome rtc)

The in-process media stack of libtacky: calls and direct files over
[libdatachannel](https://libdatachannel.org/) (ICE, DTLS-SRTP, SCTP), with
an audio engine of our own (miniaudio, Opus, a jitter buffer) and a video
engine of our own (V4L2 camera, VP8 over libvpx, a frame stream the front
end reads), each bound to Tcl 9.

fartc is libtacky's **optional native media backend**, chosen at build time
with `MEDIA_BACKEND=fartc`. The alternative is the **bundled webrtc
backend** (libwebrtc whole, from a pinned prebuilt, in libtacky's
`tacky-media/webrtc`), which stays in libtacky; libtacky builds fartc
through this repository's Makefile and loads the three extensions below
through `lib/tackymedia/media_datachannel.tcl`, unchanged.

Until 2026-10-05 this was `tacky-media/` in libtacky (and before 2026-09-29
the repository another-rtc); its history came along with `git subtree
split`.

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

## Layout

| path | what |
|---|---|
| `rtc-ma/` | the audio engine (C library `rtcma`) and its Tcl binding `rtc-ma/tcl` |
| `rtc-mv/` | the video engine (C library `rtcmv`), its Tcl binding `rtc-mv/tcl` and Tk viewer |
| `tcl/` | the libdatachannel binding `rtc`: a CMake project, its generator `tcl/tools/gen.tcl`, its tcltest suites `tcl/tests` |
| `third_party/libdatachannel` | the submodule (below) |
| `patches/libdatachannel-*.patch` | what we change in libdatachannel (below) |
| `find-openssl.cmake` | a CMake project-include for static builds against libdatachannel's installed export (below) |
| `tools/gcov-union.py` | one coverage row per source built into two objects |
| `tools/coverage-report.py` | the per-file coverage table |
| `Makefile` | everything below |

## The submodule

`third_party/libdatachannel` is libdatachannel **v0.24.3** (commit
`c6696d15`), with its own `deps/` submodules (libjuice, libsrtp, usrsctp,
plog, json). A fresh clone:

```sh
git clone <fartc>
git -C fartc submodule update --init --recursive --depth 1
```

The build never writes into it: `make` hard-links it into
`BUILD_DIR/libdatachannel-src` and applies the patches there.

## The patch

`patches/libdatachannel-dtls-bio-lock.patch`: libdatachannel 0.24.3's
OpenSSL `DtlsTransport::doRecv` wrote incoming records into the SSL's input
BIO without the SSL mutex while `start()` ran the first handshake under it;
a peer's first flight arriving during that handshake failed it at once
("Handshake failed: fatal I/O error"). The write now takes the mutex.

Every `patches/libdatachannel-*.patch` is applied, in name order, to the
hard-linked copy (`patch` replaces a file rather than writing through the
link). The stamp `BUILD_DIR/libdatachannel-src/.fartc-patched` is made
only once every patch applied, so a failed or partial patch leaves nothing
make would take as up to date; a new or changed patch rebuilds the copy and
starts libdatachannel's cmake trees afresh.

## Fetched sources

Opus **1.6.1** (into `rtcma.so`) and libvpx **1.15.2** (into `rtcmv.so`) are
release tarballs fetched into `DL_DIR` by `make sources`, each checked
against its sha256 (`6ffcb593…` and `26fcd3db…`, in the Makefile) before it
is kept: the download goes to `<name>.part`, and a mismatch deletes it.
`OFFLINE=1` (or libtacky's `TCL_OFFLINE=1`) turns a missing tarball into an
error instead of a download, for sandboxed builds that stage the tarballs
beforehand.

## Building and testing

```sh
make sources
make tcl-ext LIBRESSL_PREFIX=/path/to/libressl/prefix
make test
make coverage
```

### Goals

| goal | what |
|---|---|
| `help` | the goals and the variables' current values (the default goal) |
| `sources` | fetch the Opus and libvpx tarballs into `DL_DIR`, checksum checked |
| `codecs` | unpack them into `BUILD_DIR` (checked again first) |
| `tcl-ext` | libdatachannel (patched, shared), Opus, libvpx, rtc-ma, rtc-mv and the `rtc` binding, and install the three extensions into `EXT_DIR` |
| `libdatachannel` | the shared library alone, installed to `BUILD_DIR/prefix` |
| `libdatachannel-static` | the same library as PIC static archives (with juice, srtp2, usrsctp) in `BUILD_DIR/static/prefix`, for a host that links the bindings into one archive |
| `rtc`, `rtcma`, `rtcmv` | one extension each |
| `test` | `test-load`, `test-rtc`, `test-audio` and `test-video` |
| `test-load` | the three packages load from `EXT_DIR` under `TCLSH9`; rtcma enumerates audio devices and rtcmv cameras (none is fine) |
| `test-rtc` | the binding's tcltest suites (ctest) |
| `test-audio` | rtc-ma's ctest suite without the `audible` label (those open a real device); the headless tests run on miniaudio's null backend, in the test-only `rtcma_testnull` that `RTCMA_TEST_NULL_BACKEND=ON` builds beside the extension (the extension itself never carries it) |
| `test-video` | rtc-mv's ctest suite on the synthetic camera (`RTCMV_CAMERA=test`) |
| `coverage` | `coverage-build`, `coverage-run`, `coverage-report` |
| `coverage-build` | instrumented (`--coverage`, `-O0`) trees of the three under `COV_DIR/media`, rtc-ma with its null backend and rtc-mv with `RTCMV_TESTING=ON` (the seams its fake V4L2 device, libvpx failures and held decode thread need), installed into `COV_DIR/ext/{rtc,rtcma,rtcmv}` |
| `coverage-run` | the three ctest suites and the load check over that build; a failure is reported, not fatal (it still measured what it ran) |
| `coverage-report` | gcov into `COV_DIR/c/media-{rtc,rtcma,rtcmv}.gcov.txt`, the never-run lines into `COV_DIR/c/media-<tree>.missed`, and the per-file table |
| `generate` | regenerate `tcl/tcl/rtc_generated.{c,h}` from the submodule's `include/rtc/rtc.h` |
| `check-generated` | the checked-in generated files are what `generate` would write now |
| `clean` | the cmake trees, the patched copy, the prefixes, the unpacked codecs and the installed extensions |
| `distclean` | `clean` and the tarballs |

A host that wants its own suites to run against the instrumented build calls
`coverage-build`, points them at `COV_DIR/ext`, and then `coverage-run` and
`coverage-report`, as libtacky's `coverage-all` does.

### Variables

| variable | default | what |
|---|---|---|
| `BUILD_DIR` | `./_build` | every build tree: `libdatachannel-src/`, `libdatachannel/`, `prefix/`, `static/`, `opus-1.6.1/`, `libvpx-1.15.2/`, `rtc/`, `rtcma/`, `rtcmv/` |
| `EXT_DIR` | `BUILD_DIR/ext` | where `tcl-ext` installs `rtc/`, `rtcma/`, `rtcmv/` |
| `DL_DIR` | `BUILD_DIR/dl` | the tarballs |
| `COV_DIR` | `BUILD_DIR/cov` | `media/` (the instrumented trees), `ext/`, `c/` (the gcov output) |
| `LIBRESSL_PREFIX` | empty | the crypto library libdatachannel's DTLS-SRTP is built against: a prefix with `lib/libssl.a`, `lib/libcrypto.a` and `include/` (libtacky passes its LibreSSL). Empty: CMake's `find_package(OpenSSL)` finds the system's |
| `TCL9_INCLUDE` | `$ANOTHER_IM_TCL9_INCLUDE` or `/usr/include/tcl9.0` | Tcl 9 headers |
| `TCL9_STUB` | `$ANOTHER_IM_TCL9_STUB` or `/usr/lib/x86_64-linux-gnu/libtclstub9.0.a` | the stub library, by path: the bindings' `find_library(tclstub)` cannot match a versioned `libtclstub9.0.a` |
| `TCLSH9` | `$ANOTHER_IM_TCLSH9` or `tclsh9.0` | the interpreter the Tcl tests, the load check and the generator run under (given to the ctest suites by path) |
| `JOBS` | every thread but one | parallel build and test jobs |
| `BUILD_TYPE` | `Release` | libdatachannel's and the extensions' CMake build type |
| `VPX_TARGET` | native, or `generic-gnu` without nasm/yasm | libvpx's configure target |
| `CMAKE`, `NINJA`, `CTEST`, `GCOV`, `PYTHON3` | the names | the tools |
| `OFFLINE` | `$TCL_OFFLINE` | `1`: never download |

`CMAKE_POLICY_VERSION_MINIMUM=3.5` is set in the environment of every cmake
and ninja run: CMake 4 refuses the old `cmake_minimum_required` of
libdatachannel's submodules and Opus, and the environment is the only form
that reaches `ExternalProject` sub-builds.

### From libtacky

libtacky's build calls, with `MEDIA_BACKEND=fartc`,

```sh
make -C <fartc> tcl-ext EXT_DIR=<libtacky>/ext-tcl9 BUILD_DIR=<its media build tree> \
     DL_DIR=<its download dir> LIBRESSL_PREFIX=<its LibreSSL prefix> \
     TCL9_INCLUDE=… TCL9_STUB=… JOBS=…
```

and `test`, `coverage-build`/`coverage-run`/`coverage-report` the same way.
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
