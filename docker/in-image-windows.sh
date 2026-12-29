#!/usr/bin/env bash
# libtacky for Windows x64, inside docker/windows.Dockerfile (`make
# docker-windows`, which runs it through docker/run.sh windows):
#
#   1. platforms/windows.mk libtacky-win: LibreSSL and the tacky-core,
#      tacky-crypto, tacky-omemo, tacky-olm, tacky-otr and tacky-mtproto
#      staticlibs cross-built with MinGW-w64, then the
#      Makefile's win-lib -> dist/libtacky-win.a (Windows is webrtc-only
#      since 2026-10-05; the archive carries the binding tacky::media::rtc,
#      which opens the DLL of step 2 by path); then win-tackyd, the JSON
#      daemon over it -> dist/tackyd-json.exe
#   2. tacky-media's win-webrtc: libtackymedia_webrtc, the libwebrtc
#      implementation of the media header, clang-cl over the MSVC CRT that
#      xwin lays down -> dist/libtackymedia_webrtc-win.dll
#
# Every build tree, download and cache goes under _build/windows/ (WIN=...
# moves it): nothing is shared with a native build in the same checkout or
# read from outside it, so a fresh recursive clone is all it needs. The
# arguments are extra goals: `deps` stops after windows-deps, `lib` after
# the archive, `webrtc` builds only the DLL; none runs both steps.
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
# Makefile's win-lib sees the same paths.
winmk=(make -f platforms/windows.mk TACKY_DIR=/src JOBS="$J"
    WIN_OUT="$W/deps" WIN_BUILD="$W/tacky" WIN_DEPS_DIR="$W/deps-src"
    WIN_TCLSH=/usr/local/bin/tclsh9.0
    W_CARGO_HOME="$W/.cargo"
    SQLCIPHER_BUILD="$W/sqlcipher"
    'LIBRESSL_TAR='"$W"'/dl/libressl-$(LIBRESSL_VER).tar.gz')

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
    # The media binding is in the archive (anotherim-js #33: without it
    # `-media-backend webrtc` found no tacky::media::rtc and calls were
    # unavailable). nm's output is read whole, as objdump's below.
    nm_out=$(x86_64-w64-mingw32-nm dist/libtacky-win.a 2>/dev/null)
    grep -q ' T Tackymedia_Init$' <<<"$nm_out" \
        || { echo "in-image-windows.sh: dist/libtacky-win.a has no Tackymedia_Init (tacky::media::rtc)" >&2; exit 1; }
    # And the shim calls it: the binding's archive defines Tackymedia_Init
    # whether or not the shim was compiled to register it, so a stale shim
    # (one built without the media flags) passed the line above (AUDIT
    # 2026-10-25 #27). nm prints each member as "\nNAME:" then its symbols.
    awk '/^$/ {m=""} /^[^ ].*:$/ {m=$0} m=="shim.o:" && / U Tackymedia_Init$/ {f=1} END {exit !f}' <<<"$nm_out" \
        || { echo "in-image-windows.sh: the archive's shim.o does not call Tackymedia_Init (a stale shim)" >&2; exit 1; }
    echo "==> the daemon (win-tackyd)"
    make HOST=1 JOBS="$J" WIN_BUILD="$W/tacky" win-tackyd
    # One file: nothing but Windows' own DLLs is asked for.
    exe_p=$(x86_64-w64-mingw32-objdump -p dist/tackyd-json.exe)
    ! grep -iq 'DLL Name: \(libstdc++\|libgcc\|libwinpthread\|libssp\|zlib\)' <<<"$exe_p" \
        || { echo "in-image-windows.sh: dist/tackyd-json.exe asks for a MinGW runtime DLL" >&2; exit 1; }
    # The licence texts of what -static put into it (release.mk NOTICES_MINGW).
    for p in crt winpthreads gcc; do
        mkdir -p "$W/licences/$p"
        cp -f "/usr/share/licenses/mingw64-$p"/* "$W/licences/$p/"
    done
    rpm -q --qf '%{VERSION}' mingw64-crt > "$W/licences/VERSION"
    rpm -q --qf '%{VERSION}' mingw64-gcc > "$W/licences/VERSION.gcc"
    [ "$goal" = lib ] && { ls -l dist/libtacky-win.a; exit 0; }
fi

echo "==> the webrtc media library (tacky-media win-webrtc)"
make -C tacky-media win-webrtc JOBS="$J" BUILD_DIR="$W/tacky-media" DL_DIR="$W/dl" \
    'WEBRTC_PREBUILT='"$W"'/webrtc/$(WEBRTC_RELEASE)'
dll=dist/libtackymedia_webrtc-win.dll
mkdir -p dist
cp -f "$W/tacky-media/windows/webrtc/libtackymedia_webrtc.dll" "$dll"
# What the DLL is: a PE32+ for x86-64 exporting the header's functions,
# importing no C or C++ runtime DLL (the MSVC runtime is linked statically,
# /MT, as in webrtc.lib itself; the ucrt, api-ms-win-*, is Windows' own).
# objdump's output is read whole first: piped into grep -q under pipefail, an
# early match kills objdump with SIGPIPE and the pipeline reports failure.
pe_f=$(x86_64-w64-mingw32-objdump -f "$dll")
pe_p=$(x86_64-w64-mingw32-objdump -p "$dll")
grep -q 'file format pei-x86-64' <<<"$pe_f" \
    || { echo "in-image-windows.sh: $dll is not a PE32+ x86-64 DLL" >&2; exit 1; }
grep -q ' tacky_media_open$' <<<"$pe_p" \
    || { echo "in-image-windows.sh: $dll does not export tacky_media_open" >&2; exit 1; }
! grep -iq 'DLL Name: \(msvcp\|vcruntime\|libstdc++\|libgcc\|libwinpthread\)' <<<"$pe_p" \
    || { echo "in-image-windows.sh: $dll imports a C or C++ runtime DLL; it is meant to carry its own" >&2; exit 1; }

echo "==> done"
out=("$dll")
[ "$goal" = webrtc ] || out=(dist/libtacky-win.a dist/tackyd-json.exe "$dll")
ls -l "${out[@]}"
sha256sum "${out[@]}"
