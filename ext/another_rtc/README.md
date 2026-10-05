# ext/another_rtc -- the another-rtc backend's Tcl 9 bindings

The three packages the `another-rtc` media backend loads
(`lib/tackymedia/media_another_rtc.tcl`), one directory each, over the
another-rtc repository's C (the submodule `native/tacky-media/another-rtc`,
pinned to its v0.3.0; C alone since that release, these bindings were its
`ext/` until then):

| directory | package | over | into |
|---|---|---|---|
| `rtc/` | `another_rtc::rtc` 0.1.0 | libdatachannel's C API, `rtc/rtc.h` (`gen.tcl` writes `rtc_generated.{c,h}` from it; `rtc_special.c` is the rest, `rtc_runtime.c` the queue and callback plumbing) | `_build/ext/another_rtc/rtc/`: `rtc.so`, `pkgIndex.tcl`, `libdatachannel.so*` |
| `audio/` | `another_rtc::audio` 0.1.0 | rtc-ma, `rtcma.h` (`librtcma.a`, Opus bundled) | `_build/ext/another_rtc/audio/`: `rtcma.so`, `pkgIndex.tcl` |
| `video/` | `another_rtc::video` 0.1.0, `another_rtc::view` 0.1.0 | rtc-mv, `rtcmv.h` (`librtcmv.a`, libvpx bundled); the viewer needs Tk 9's headers | `_build/ext/another_rtc/video/`: `rtcmv.so`, `rtcmv_tk.so` (with Tk), `pkgIndex.tcl` |

`CMakeLists.txt` is the one project that builds them; `deps.mk`'s
`another-rtc` (`make another-rtc`, part of `media` and the floor of a
`MEDIA_BACKEND=another-rtc` build) first runs another-rtc's own `make engines
libdatachannel` in `_build/another-rtc/`, then configures this project
against what that left (`rtcma/librtcma.a`, `rtcmv/librtcmv.a`, the codecs
beside them, the libdatachannel prefix) and installs into `_build/ext/`.
Every module is a stubs build and loads into any Tcl 9.x; `rtc.so`'s
RUNPATH is `$ORIGIN` and the other two's `$ORIGIN/../rtc`, so
`_build/ext/another_rtc/` moves as a unit. The load prefixes are
`Anotherrtc`, `Anotherrtcaudio`, `Anotherrtcvideo` and `Anotherrtcview`.

`make test-media` runs another-rtc's C suites, then these bindings' (ctest
over the project's tree: the rtc binding's two tcltest files, the audio
binding on miniaudio's null backend, the video binding on the synthetic
camera, the viewer under `xvfb-run`), then a load check. `make
another-rtc-generate` rewrites `rtc/rtc_generated.{c,h}` from the submodule's
`rtc.h`; `make another-rtc-check-generated` checks them. `coverage-all`
(coverage.mk) builds the project a second time, instrumented, against
another-rtc's instrumented engine trees, so the Tcl suites count into the
bindings as `c/another_rtc-tcl.gcov.txt`.

Each directory's README has its command reference.
