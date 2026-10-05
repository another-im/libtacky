#!/usr/bin/env bash
# Run a command inside libtacky's build image, with this checkout -- and only
# this checkout -- mounted at /src.
#
#   docker/run.sh <command...>            e.g. docker/run.sh docker/in-image.sh
#   docker/run.sh make JOBS=$(nproc) test
#   docker/run.sh bash                    an interactive toolchain shell
#   docker/run.sh windows docker/in-image-windows.sh   the Windows cross-build
#
# Two images, one Dockerfile each, the first argument naming the profile
# when it is one of the two: `linux` (the default, docker/linux.Dockerfile:
# the native build, the gate and the wasm floor) and `windows`
# (docker/windows.Dockerfile: MinGW-w64, Rust's windows-gnu std and xwin, for
# dist/libtacky-win.a and the webrtc DLL). Each is built as
# libtacky-build:<profile> when the one already here is not the one its
# Dockerfile describes (its hash rides along as a label, so an unchanged file
# never rebuilds). The tags are this repository's own: a workspace that also
# builds another-im-build:* images never retags or thrashes these.
#
# Nothing outside the checkout is visible inside: the backend builds from its
# own clone (ARCHITECTURE.md §9.2 in the workspace), so a path that reaches
# `../` fails here rather than quietly working on one machine. The command
# runs at /src as the invoking user, so nothing lands root-owned; HOME is /tmp.
# Either docker or podman will do; $CONTAINER_ENGINE picks one outright.
# LIBTACKY_RUN_ARGS adds `run` flags (split on spaces).
set -euo pipefail

profile=linux
case ${1-} in
    linux|windows) profile=$1; shift ;;
esac
if [ "$#" -lt 1 ]; then
    echo "usage: docker/run.sh [linux|windows] <command...>" >&2
    exit 2
fi

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
tag=libtacky-build:$profile
dockerfile=$here/$profile.Dockerfile

engine=${CONTAINER_ENGINE-}
if [ -z "$engine" ]; then
    for e in docker podman; do
        if command -v "$e" >/dev/null 2>&1; then engine=$e; break; fi
    done
fi
[ -n "$engine" ] || { echo "docker/run.sh: neither docker nor podman is on PATH" >&2; exit 1; }

want=$(sha256sum "$dockerfile" | cut -d' ' -f1)
have=$($engine image inspect -f '{{index .Config.Labels "libtacky.dockerfile"}}' "$tag" 2>/dev/null || true)
if [ "$want" != "$have" ]; then
    DOCKER_BUILDKIT=1 $engine build -t "$tag" --label "libtacky.dockerfile=$want" \
        -f "$dockerfile" "$here" >&2
fi

tty_flags=()
if [ -t 0 ] && [ -t 1 ]; then tty_flags=(-t -i); fi

user_args=(--user "$(id -u):$(id -g)")
if [ "$engine" = podman ] && \
   [ "$($engine info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ]; then
    user_args=(--userns=keep-id "${user_args[@]}")
fi

run_args=()
for a in ${LIBTACKY_RUN_ARGS-}; do run_args+=("$a"); done

# --init: make as PID 1 ignores the signal it re-raises at itself and spins
# for ever once interrupted; an init reaps it and the orphans a suite leaves.
# CCACHE_DIR: the image puts ccache in front of gcc (/usr/lib/ccache on
# PATH), but under HOME=/tmp in a --rm container its cache died with every
# run, so the SQLCipher amalgamation (one 250,000-line translation unit, one
# cc1 for minutes) was compiled from scratch each time. _build/ is the
# clone's own, gitignored.
exec $engine run --rm --init "${tty_flags[@]}" \
    "${user_args[@]}" \
    -e HOME=/tmp \
    -e LIBTACKY_IN_CONTAINER=1 \
    -e CCACHE_DIR=/src/_build/.ccache \
    ${run_args[@]+"${run_args[@]}"} \
    -v "$root:/src" -w /src \
    "$tag" "$@"
