#!/usr/bin/env bash
# libtacky's build and gate, inside docker/linux.Dockerfile (docker/run.sh
# docker/in-image.sh), and the Linux release, inside docker/el9.Dockerfile
# (`make release` runs it with docker/run.sh el9: _build/el9 instead of
# _build/linux, sharing only the crates' sources). Every build tree goes
# under _build/linux/, so a container run never meets a host build's objects
# in the same checkout; the arguments are extra make goals and variables (default: all, then test).
#
#   docker/run.sh docker/in-image.sh                  build, then `make test`
#   docker/run.sh docker/in-image.sh test-tacky        one corner of the gate
#   docker/run.sh docker/in-image.sh all test MEDIA_BACKEND=datachannel
#                     the datachannel backend instead of webrtc, from the libdatachannel
#                     submodule once it is checked out (deps.mk, MEDIA_BACKEND)
set -euo pipefail

tree=${LIBTACKY_BUILD_TREE:-linux}
build=/src/_build/$tree
mkdir -p "$build"
export CARGO_HOME=/src/_build/linux/.cargo
# Beside the tree, so dist/ keeps the gate's.
[ "$tree" = linux ] || export WEBRTC_SO=$build/libtackymedia_webrtc.so
export CCACHE_DIR=$build/.ccache
# Emscripten's cache is the image's own (emsdk's, complete and writable,
# docker/linux.Dockerfile); until 1.2.0 a copy of Debian's frozen one was
# seeded under $build/.emcache here.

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
# SQLCipher's sources and objects too are the image's own: the release's first
# run unpacks them anew, under whatever the linux image builds meanwhile.
[ "$tree" = linux ] || vars=("SQLCIPHER_BUILD=$build/sqlcipher" ${vars[@]+"${vars[@]}"})

run() {
    make -C /src \
        JOBS="$(nproc)" \
        CARGO_TARGET_DIR="$build/target" \
        TACKY_MEDIA_BUILD="$build/tacky-media" LIBRESSL_BUILD="$build/libressl" \
        BUILDDIR="$build/tacky" DEPSDIR="$build/deps" \
        WASM_CARGO="${ANOTHER_IM_WASM_CARGO-}" WASM_RUSTC="${ANOTHER_IM_WASM_RUSTC-}" \
        WASM_TARGET_DIR="$build/target-wasm" \
        "${vars[@]}" "$@"
}

for goal in "${goals[@]}"; do
    run "$goal"
done
