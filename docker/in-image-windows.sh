#!/usr/bin/env bash
# libtacky for Windows x64, inside docker/windows.Dockerfile (`make
# docker-windows`, which runs it through docker/run.sh windows):
#
#   1. platforms/windows.mk libtacky-win: LibreSSL, tacky-omemo, the
#      tacky-core staticlib and a static libdatachannel cross-built with
#      MinGW-w64, then the Makefile's win-lib -> dist/libtacky-win.a
#   2. platforms/webrtc.mk win-dll: the libwebrtc media backend, clang-cl
#      over the MSVC CRT that xwin lays down -> dist/libtacky_webrtc-win.dll
#
# Every build tree, download and cache goes under _build/windows/ (WIN=...
# moves it): nothing is shared with a native build in the same checkout or
# read from outside it, so a fresh recursive clone is all it needs. The
# arguments are extra goals: `deps` stops after windows-deps, `lib` after
# the archive, `webrtc` builds only the DLL (the archive's Tcl sources must
# be unpacked already); none runs both steps.
set -euo pipefail
cd /src

W=${WIN:-/src/_build/windows}
J=${JOBS:-$(nproc)}
mkdir -p "$W"
export CCACHE_DIR=$W/.ccache TZ=UTC LC_ALL=C.UTF-8
echo "==> Windows x64 build under $W, JOBS=$J"

# What windows.mk and the Makefile are told. The tarballs' names keep their
# pins' versions ($(...) is expanded in the sub-make, where they are
# defined); a command-line variable reaches every recursive make, so the
# Makefile's win-lib and deps.mk's media-sources see the same paths.
winmk=(make -f platforms/windows.mk TACKY_DIR=/src JOBS="$J"
    WIN_OUT="$W/deps" WIN_BUILD="$W/tacky" WIN_DEPS_DIR="$W/deps-src"
    WIN_TCLSH=/usr/local/bin/tclsh9.0
    W_CARGO_HOME="$W/.cargo"
    SQLCIPHER_BUILD="$W/sqlcipher" MEDIA_DL="$W/dl"
    'LIBRESSL_TAR='"$W"'/dl/libressl-$(LIBRESSL_VER).tar.gz'
    'OPUS_TAR='"$W"'/dl/opus-$(OPUS_VER).tar.gz'
    'VPX_TAR='"$W"'/dl/libvpx-$(VPX_VER).tar.gz')

goal=${1:-all}
case $goal in
    all|deps|lib|webrtc) ;;
    *) echo "in-image-windows.sh: unknown goal $goal (all, deps, lib, webrtc)" >&2; exit 2 ;;
esac

if [ "$goal" != webrtc ]; then
    echo "==> the dependencies (platforms/windows.mk windows-deps)"
    "${winmk[@]}" windows-deps
    "${winmk[@]}" verify-windows
    [ "$goal" = deps ] && exit 0
    echo "==> the archive (platforms/windows.mk libtacky-win)"
    "${winmk[@]}" libtacky-win
    [ "$goal" = lib ] && { ls -l dist/libtacky-win.a; exit 0; }
fi

echo "==> the webrtc media backend (platforms/webrtc.mk win-dll)"
tcl_src=$(ls -d "$W"/deps-src/tcl9.*/ 2>/dev/null | head -1)
[ -n "$tcl_src" ] || { echo "in-image-windows.sh: no Tcl source tree under $W/deps-src (run the archive first)" >&2; exit 1; }
webrtcmk=(make -f platforms/webrtc.mk TACKY_DIR=/src JOBS="$J"
    'WEBRTC_PREBUILT='"$W"'/webrtc/$(WEBRTC_RELEASE)'
    WEBRTC_WINDOWS_BUILD="$W/webrtc-build"
    WEBRTC_TCL_SRC="${tcl_src%/}")
"${webrtcmk[@]}" win-dll
"${webrtcmk[@]}" verify-windows

echo "==> done"
ls -l dist/libtacky-win.a dist/libtacky_webrtc-win.dll
sha256sum dist/libtacky-win.a dist/libtacky_webrtc-win.dll
