# framestream

The webrtc backend's video frame stream writer: a frame libwebrtc decodes,
and the local camera's preview, are published into a stream (`{kind stream
name <n>}`, a Unix socket per stream on POSIX, a named pipe on Windows) that
the frontend connects to and renders. `framestream.h` is the API and the
format; `framestream.c` the writer, `framestream_log.c` its log hook into
libwebrtc's (`../src/logging.cc`). The wrapper's CMakeLists compiles them in;
`OpOpen` sweeps the streams a crashed run left in the frame directory.

It began as rtc-mv's writer (2026-10-05, then under rtc-mv's names), and is
the backend's own since the webrtc and another-rtc backends were separated:
a webrtc build needs nothing of another-rtc. What the two share is the
format, not a source -- every client's reader takes it, and another-rtc's
rtc-mv writes it with its own code:

- the frame header in `framestream.h`: magic `TVF1`, `TFS_FRAME_VERSION`,
  `header_len`, format, flags, width, height, payload length, pts, all
  little-endian, then the I420 payload;
- a change to it bumps `TFS_FRAME_VERSION` here and is made in rtc-mv's
  writer and in the readers too, never in one alone.
