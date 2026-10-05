# ::another_rtc::video:: and ::another_rtc::view:: - Tcl 9 bindings for rtc-mv

A thin lifecycle wrapper over rtc-mv's `rtcmv.h` (the another-rtc
submodule's video engine: cameras, VP8 over libvpx, RTP, the frame stream a
renderer reads): `rtcmv_tcl.c` is `another_rtc::video`, and `rtcmv_tk.c` is
`another_rtc::view`, a Tk photo sink that paints a frame stream into a photo
image, for a wish that renders the frames itself.

## Build

libtacky's `deps.mk` builds them (`make another-rtc`, a
`MEDIA_BACKEND=another-rtc` build): the CMake project one directory up
compiles `rtcmv_tcl.c` against the submodule's `librtcmv.a` (libvpx inside)
and libdatachannel into `_build/ext/another_rtc/video/rtcmv.so`, RUNPATH
`$ORIGIN/../rtc`, with `pkgIndex.tcl` beside it. `rtcmv_tk.so` is built only
where Tk 9's headers are (`TK9_INCLUDE`, `TK9_STUB` in deps.mk); the
pkgIndex offers `another_rtc::view` only when the object is there. Until
another-rtc's v0.2 these were its `ext/rtcmv`.

```
lappend auto_path _build/ext/another_rtc/video
package require another_rtc::video      ;# 0.1.0
package require another_rtc::view       ;# with Tk
```

## Commands

`::another_rtc::video::enumerate-cameras`, `set-log-level`, the sender and
receiver lifecycle (`sender-new` ... `receiver-destroy`), the frame stream
names a receiver publishes and `::another_rtc::view::*` to paint one: the
command list is `rtcmv_tcl.c`'s `Anotherrtcvideo_Init` and `rtcmv_tk.c`'s
`Anotherrtcview_Init`; libtacky's adapter over them is
`lib/tackymedia/media_another_rtc.tcl`, which is the one caller.

## Interpreter lifetime

The log sink set with `set-log-level` belongs to the interpreter that
set it. When that interpreter is deleted the binding drops the sink
(the logger goes back to stderr at the same level) and the lines still
queued for it, so a line logged later from one of rtc-mv's threads
(several of them on what the peer sends) never reaches a deleted
interpreter. A view belongs to the interpreter that opened it, and is
closed with it: its channel handler stops and its stream is
disconnected. Senders, receivers and streams are process handles and
outlive the interpreter that made them; destroy them yourself.

## Tests

`tests/test_tcl_rtcmv.tcl` loads `rtcmv.so` by path and runs it on the
synthetic camera; `tests/test_tk_view.tcl` needs a display and the viewer
(deps.mk's `test-media` runs ctest under `xvfb-run` where there is one).
