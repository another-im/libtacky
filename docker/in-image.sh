#!/usr/bin/env bash
# another-rtc's build and tests inside its build image (docker/run.sh
# docker/in-image.sh, or docker/run.sh windows docker/in-image.sh). The build
# tree is _build/<profile>/ (linux or windows, as docker/run.sh says), so a
# container run never meets a host build's objects in the same checkout; the
# tarballs are one copy for both, _build/dl. The arguments are make goals and
# NAME=VALUE variables (default: lib, tcl-ext, then test -- the image has
# Tcl 9, so TCL=1 there; win-tcl-ext in the windows image).
#
#   docker/run.sh docker/in-image.sh                       build the library and the extensions, then `make test`
#   docker/run.sh docker/in-image.sh lib TCL=0             the C library alone, Tcl ignored
#   docker/run.sh docker/in-image.sh coverage              the coverage run
#   docker/run.sh docker/in-image.sh tcl-ext LIBRESSL_PREFIX=/opt/libressl
#   docker/run.sh windows docker/in-image.sh win-tcl-ext   the Windows DLLs
set -euo pipefail

profile=${ANOTHER_RTC_PROFILE:-linux}
build=/src/_build/$profile
mkdir -p "$build"
export CCACHE_DIR=/src/_build/.ccache

# One make per goal, in the order given, the NAME=VALUE variables passed to
# each -- never one `make tcl-ext test`: the Makefile runs its recipes in
# parallel, and a suite must not meet a tree another recipe is still writing
# (libtacky's in-image.sh has the history).
goals=() vars=()
for a in "$@"; do
    case $a in
        *=*) vars+=("$a") ;;
        *)   goals+=("$a") ;;
    esac
done
if [ "${#goals[@]}" -eq 0 ]; then
    if [ "$profile" = windows ]; then goals=(win-tcl-ext); else goals=(lib tcl-ext test); fi
fi

# The windows image builds only the win-* goals: their tree is the profile's
# (WIN_BUILD_DIR), and BUILD_DIR, the native rules' tree, is kept apart.
if [ "$profile" = windows ]; then
    trees=(WIN_BUILD_DIR="$build" BUILD_DIR="$build/native")
else
    trees=(BUILD_DIR="$build")
fi

run() {
    make -C /src \
        JOBS="$(nproc)" \
        "${trees[@]}" DL_DIR=/src/_build/dl \
        ${vars[@]+"${vars[@]}"} "$@"
}

for goal in "${goals[@]}"; do
    run "$goal"
done
