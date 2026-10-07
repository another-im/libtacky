#!/usr/bin/env bash
# libtacky's build and gate, inside docker/linux.Dockerfile (docker/run.sh
# docker/in-image.sh). Every build tree goes under _build/linux/, so a
# container run never meets a host build's objects in the same checkout; the
# arguments are extra make goals and variables (default: all, then test).
#
#   docker/run.sh docker/in-image.sh                  build, then `make test`
#   docker/run.sh docker/in-image.sh all test release  and the release archives
#   docker/run.sh docker/in-image.sh test-tacky        one corner of the gate
#   docker/run.sh docker/in-image.sh all test MEDIA_BACKEND=datachannel
#                     the datachannel backend instead of webrtc, from the libdatachannel
#                     submodule once it is checked out (deps.mk, MEDIA_BACKEND)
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

# One make per goal, in the order given, the NAME=VALUE variables passed to
# each; the default is `all` and then `test`. Never one `make all test`: the
# Makefile runs its recipes in parallel, and one make building the tree while
# the suites run beside it had test-build's scratch makes and Tcl's configure
# meet the tree half-built (a conftest gone mid-run), the webrtc ctest meet
# linux-so mid-relink ("no test tree"), the embed host a scripts.zip still
# being written ("Tcl_Init failed") and test-lib's recursive make the
# archives the top-level was writing ("ar: libtackycore.a: No such file").
goals=() vars=()
for a in "$@"; do
    case $a in
        *=*) vars+=("$a") ;;
        *)   goals+=("$a") ;;
    esac
done
[ "${#goals[@]}" -gt 0 ] || goals=(all test)

run() {
    make -C /src \
        JOBS="$(nproc)" \
        CARGO_TARGET_DIR="$build/target" \
        OMEMO_BUILD="$build/omemo" LIBOMEMO_BUILD="$build/libomemo-c" \
        TACKY_MEDIA_BUILD="$build/tacky-media" LIBRESSL_BUILD="$build/libressl" \
        BUILDDIR="$build/tacky" DEPSDIR="$build/deps" \
        WASM_CARGO="$ANOTHER_IM_WASM_CARGO" WASM_RUSTC="$ANOTHER_IM_WASM_RUSTC" \
        WASM_TARGET_DIR="$build/target-wasm" \
        "${vars[@]}" "$@"
}

for goal in "${goals[@]}"; do
    run "$goal"
done
