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
libdatachannel build options. Hosts reach rtc-mv through `tacky_media.h`
and read its frame streams with `RtcmvFrameReader` (a host's renderer
links it alone).

## Status

Full pipeline works: camera capture, VP8 encode/decode, RTP framing and
reassembly, the frame stream (Unix socket, or a named pipe on Windows), and
a host's renderer reading the stream. Verified against a real libdatachannel loopback
and, live, against Conversations. Windows/macOS camera backends aren't
implemented yet.

## One camera, several senders

A sender opens its camera through `rtcmv_camshare.c`: every sender on the
same device at the same size and rate shares one capture (a V4L2 device
takes one streaming owner), started with the first sender started, stopped
with the last, each frame handed to every started sender in turn on the
capture thread. A mesh group call's legs all send the camera.
A sender whose video is off holds no camera (`rtcmv_sender_release_camera`):
its share is closed and its preview stream ended until
`rtcmv_sender_reopen`.

## Debugging

`RTCMV_DUMP_IVF=<path>` writes every received VP8 frame handed to the decoder to
an IVF file (`vpxdec`, `ffmpeg` read it).
