# framestream

rtc-mv's video frame stream writer, the part of it the webrtc backend
compiles in: `include/rtcmv.h`, `src/rtcmv_stream.c`, `src/rtcmv_log.c` and
the `src/rtcmv_internal.h` they include, the same files under the same names
as in another-rtc's `rtc-mv/`. A frame from libwebrtc reaches the same channel
(`{kind stream name <n>}`, a Unix socket or a named pipe per stream) that
the another-rtc backend writes and the clients read, so a host renders video the
same way on either backend.

`platforms/webrtc.mk` points the wrapper at this directory (`RTCMV_SRC`),
so the webrtc build needs no another-rtc checkout. The rest of rtc-mv -- the
codec, the camera, RTP, the reader -- left with the in-process stack for the
another-rtc repository on 2026-10-05.

The stream's format (the frame header in `rtcmv.h`: magic `TVF1`,
`RTCMV_FRAME_VERSION`, the fields after it) is shared with another-rtc's rtc-mv
and with every client's reader: a change to it is made in both copies, with
the version bumped in step, never in one alone.
