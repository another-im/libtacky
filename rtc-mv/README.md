# rtc-mv - libdatachannel + libvpx video adapter

Sibling of [rtc-ma](../rtc-ma). Same idea, camera instead of mic: binds a
libdatachannel track to a camera and VP8 rather than a mic and Opus. Camera
-> encode -> RTP out; RTP -> decode -> a frame stream a frontend connects to
and renders. No libdatachannel media handler on the track - raw RTP, same
model rtc-ma uses. The `<VideoTrack>` control event (the stream's name)
travels over the host's own channel; only pixels use the stream. The frame
layout is documented in `include/rtcmv.h`.

## Build

```
cmake -S . -B build -G Ninja      # RTCMV_CORE_ONLY=ON by default
cmake --build build
ctest --test-dir build
```

`RTCMV_CORE_ONLY=ON` builds just the dependency-free core (RTP framing, the
frame stream, colour conversion) - no libvpx, no libdatachannel. Turn it off for
the full codec/transport layer; see CMakeLists.txt for the libvpx,
libdatachannel build options. Hosts reach rtc-mv through `another_rtc.h`
and read its frame streams with `RtcmvFrameReader` (libtacky's Tk viewer,
`tackymedia::view`, does); from v0.2 until that binding its Tcl binding was
libtacky's `ext/another_rtc/video`.

## Status

Full pipeline works: camera capture, VP8 encode/decode, RTP framing and
reassembly, the frame stream (Unix socket, or a named pipe on Windows), and
a host's renderer reading the stream (libtacky's Tk viewer). Verified against a real libdatachannel loopback
and, live, against Conversations. Windows/macOS camera backends aren't
implemented yet.

## Debugging

`RTCMV_DUMP_IVF=<path>` writes every received VP8 frame handed to the decoder to
an IVF file (`vpxdec`, `ffmpeg` read it).
