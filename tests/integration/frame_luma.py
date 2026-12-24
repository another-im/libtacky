"""The brightest luma sample of a frame stream's pictures over some seconds:
"FRAMES MAX", MAX -1 with no frame. What tests/integration/
test_groupcall_video.tcl tells a picture from the black of a muted camera by.

    python3 frame_luma.py SOCKET SECONDS

The format is tacky-media/webrtc/framestream/framestream.h's.
"""
import socket
import struct
import sys
import time


def main(path, seconds):
    frames, brightest, buf = 0, -1, b""
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(path)
        end = time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            s.settimeout(left)
            try:
                got = s.recv(1 << 20)
            except TimeoutError:
                break
            if not got:
                break
            buf += got
            while len(buf) >= 40:
                magic, _, header, _, _, w, h, payload = struct.unpack_from("<IHHIIIII", buf)
                if magic != 0x31465654:
                    raise SystemExit("not a frame stream")
                if len(buf) < header + payload:
                    break
                frames += 1
                brightest = max(brightest, max(buf[header:header + w * h]))
                buf = buf[header + payload:]
    print(frames, brightest)


main(sys.argv[1], float(sys.argv[2]))
