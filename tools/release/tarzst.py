#!/usr/bin/env python3
"""DIR as OUT.tar.zst: the release packages' archive (release.mk). Members
sorted by name, owned by 0:0 with no names, so one tree gives one
archive. zstd -19 when the zstd program is there, else the same through
libzstd (the build image carries the library and not the program).
Standard library only.

    python3 tools/release/tarzst.py PARENT NAME OUT

archives PARENT/NAME as NAME/... into OUT.
"""

import ctypes
import ctypes.util
import io
import os
import shutil
import subprocess
import sys
import tarfile


def tar_bytes(parent, name):
    buf = io.BytesIO()

    def reset(ti):
        ti.uid = ti.gid = 0
        ti.uname = ti.gname = ""
        return ti

    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as t:
        root = os.path.join(parent, name)
        t.add(root, arcname=name, recursive=False, filter=reset)
        for d, dirs, files in os.walk(root):
            dirs.sort()
            for n in sorted(dirs + files):
                full = os.path.join(d, n)
                if os.path.isdir(full) and not os.path.islink(full):
                    t.add(full, arcname=os.path.relpath(full, parent), recursive=False, filter=reset)
                elif n in files:
                    t.add(full, arcname=os.path.relpath(full, parent), recursive=False, filter=reset)
    return buf.getvalue()


def compress(data, level=19):
    if shutil.which("zstd"):
        return subprocess.run(["zstd", f"-{level}", "-T0", "-q", "-c"], input=data,
                              stdout=subprocess.PIPE, check=True).stdout
    lib = ctypes.CDLL(ctypes.util.find_library("zstd") or "libzstd.so.1")
    lib.ZSTD_compressBound.restype = ctypes.c_size_t
    lib.ZSTD_compressBound.argtypes = [ctypes.c_size_t]
    lib.ZSTD_compress.restype = ctypes.c_size_t
    lib.ZSTD_compress.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int]
    lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
    bound = lib.ZSTD_compressBound(len(data))
    out = ctypes.create_string_buffer(bound)
    n = lib.ZSTD_compress(out, bound, data, len(data), level)
    if lib.ZSTD_isError(n):
        sys.exit("tarzst.py: libzstd failed")
    return out.raw[:n]


def main():
    parent, name, out = sys.argv[1:4]
    data = compress(tar_bytes(parent, name))
    with open(out + ".part", "wb") as f:
        f.write(data)
    os.replace(out + ".part", out)


if __name__ == "__main__":
    main()
