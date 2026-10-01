#!/usr/bin/env bash
# libtacky's build and gate, inside docker/linux.Dockerfile (docker/run.sh
# docker/in-image.sh). Every build tree goes under _build/linux/, so a
# container run never meets a host build's objects in the same checkout; the
# arguments are extra make goals and variables (default: all test).
#
#   docker/run.sh docker/in-image.sh                  build, then `make test`
#   docker/run.sh docker/in-image.sh all test release  and the release archives
#   docker/run.sh docker/in-image.sh test-tacky        one corner of the gate
set -euo pipefail

build=/src/_build/linux
mkdir -p "$build"
export CARGO_HOME=$build/.cargo
export CCACHE_DIR=$build/.ccache
export EM_CACHE=$build/.emcache
if [ ! -e "$EM_CACHE/sysroot_install.stamp" ]; then
    mkdir -p "$EM_CACHE"
    cp -a /usr/share/emscripten/cache/. "$EM_CACHE"/
fi

goals=("$@")
[ "${#goals[@]}" -gt 0 ] || goals=(all test)

exec make -C /src \
    JOBS="$(nproc)" \
    CARGO_TARGET_DIR="$build/target" \
    OMEMO_BUILD="$build/omemo" LIBOMEMO_BUILD="$build/libomemo-c" \
    MEDIA_BUILD="$build/media" LIBRESSL_BUILD="$build/libressl" \
    BUILDDIR="$build/tacky" DEPSDIR="$build/deps" \
    WASM_CARGO="$ANOTHER_IM_WASM_CARGO" WASM_RUSTC="$ANOTHER_IM_WASM_RUSTC" \
    WASM_TARGET_DIR="$build/target-wasm" \
    "${goals[@]}"
