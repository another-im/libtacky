#!/usr/bin/env bash
# Run a command inside libtacky's build image, with this checkout -- and only
# this checkout -- mounted at /src.
#
#   docker/run.sh <command...>            e.g. docker/run.sh docker/in-image.sh
#   docker/run.sh make JOBS=$(nproc) test
#   docker/run.sh bash                    an interactive toolchain shell
#   docker/run.sh windows docker/in-image-windows.sh   the Windows cross-build
#   docker/run.sh el9 docker/in-image.sh release WASM=0   the Linux release
#                                         packages alone (all of them: make release)
#
# One Dockerfile per image, the first argument naming the profile when it is
# one of them: `linux` (the default, docker/linux.Dockerfile: the native
# build, the gate and the wasm floor), `el9` (docker/el9.Dockerfile: Rocky
# Linux 9, the released Linux binaries' old glibc), `windows`
# (docker/windows.Dockerfile: MinGW-w64, Rust's windows-gnu std and xwin, for
# dist/libtacky-win.a and the webrtc DLL), `otr` and `sound` (test-only). Each is built as
# libtacky-build:<profile> when the one already here is not the one its
# Dockerfile describes (its hash rides along as a label, so an unchanged file
# never rebuilds). The tags are this repository's own: a workspace that also
# builds another-im-build:* images never retags or thrashes these.
#
# Nothing outside the checkout is visible inside: the backend builds from its
# own clone, so a path that reaches
# `../` fails here rather than quietly working on one machine. The command
# runs at /src as the invoking user, so nothing lands root-owned; HOME is /tmp.
# Either podman or docker will do; $CONTAINER_ENGINE picks one outright.
# LIBTACKY_RUN_ARGS adds `run` flags (split on spaces).
set -euo pipefail

profile=linux
case ${1-} in
    linux|el9|windows|otr|sound) profile=$1; shift ;;
esac
if [ "$#" -lt 1 ]; then
    echo "usage: docker/run.sh [linux|el9|windows|otr|sound] <command...>" >&2
    exit 2
fi

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
tag=libtacky-build:$profile
dockerfile=$here/$profile.Dockerfile

# The engine: $CONTAINER_ENGINE (a name or a path; CONTAINER_RUNTIME, the
# server launchers' older name, too), else podman, else docker -- the same
# choice as tests/servers/_lib.sh and the clients' docker/run.sh, so every
# script on a machine with both uses one image store. What it is is asked of
# the engine itself rather than read off its name, so docker as a shim over
# podman (podman-docker) counts as podman.
engine=${CONTAINER_ENGINE:-${CONTAINER_RUNTIME-}}
if [ -z "$engine" ]; then
    for e in podman docker; do
        if command -v "$e" >/dev/null 2>&1; then engine=$e; break; fi
    done
fi
[ -n "$engine" ] && command -v "$engine" >/dev/null 2>&1 \
    || { echo "docker/run.sh: no container engine (podman or docker) on PATH; CONTAINER_ENGINE names one" >&2; exit 1; }
case $("$engine" --version 2>/dev/null) in
    *[Pp]odman*) engine_kind=podman ;;
    *)           engine_kind=docker ;;
esac

want=$(sha256sum "$dockerfile" | cut -d' ' -f1)
have=$("$engine" image inspect -f '{{index .Config.Labels "libtacky.dockerfile"}}' "$tag" 2>/dev/null || true)
if [ "$want" != "$have" ]; then
    DOCKER_BUILDKIT=1 "$engine" build -t "$tag" --label "libtacky.dockerfile=$want" \
        -f "$dockerfile" "$here" >&2
fi

tty_flags=()
if [ -t 0 ] && [ -t 1 ]; then tty_flags=(-t -i); fi

# As the invoking user, so nothing lands owned by anyone else: rootless
# podman maps that user in (keep-id); rootful docker or podman runs as the
# uid outright; rootless docker already maps its container root to the
# invoking user, where a --user would land files on a subordinate uid.
user_args=(--user "$(id -u):$(id -g)")
if [ "$engine_kind" = podman ]; then
    if [ "$("$engine" info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ]; then
        # A container joining a rig's pod (tests/servers/with_pod.sh,
        # RIG_POD) takes the pod's user namespace, where no keep-id is to
        # be had: it runs as the namespace's root, which is the invoking
        # user on the host, so what it writes is still theirs.
        if [ -n "${RIG_POD-}" ]; then
            user_args=(--user 0:0)
        else
            user_args=(--userns=keep-id "${user_args[@]}")
        fi
    fi
elif "$engine" info --format '{{println .SecurityOptions}}' 2>/dev/null | grep -q rootless; then
    user_args=()
fi

run_args=()
for a in ${LIBTACKY_RUN_ARGS-}; do run_args+=("$a"); done

# --init: make as PID 1 ignores the signal it re-raises at itself and spins
# for ever once interrupted; an init reaps it and the orphans a suite leaves.
# CCACHE_DIR: the image puts ccache in front of gcc (/usr/lib/ccache on
# PATH), but under HOME=/tmp in a --rm container its cache died with every
# run, so the SQLCipher amalgamation (one 250,000-line translation unit, one
# cc1 for minutes) was compiled from scratch each time. _build/ is the
# clone's own, gitignored. Every array is expanded as ${a[@]+"${a[@]}"}:
# macOS's bash 3.2 calls an empty one unbound under set -u (no terminal, so
# no tty_flags; rootless docker, so no user_args).
# The command runs with its open-file limit raised to the hard one: Docker
# 29 (containerd 2) hands a container a soft RLIMIT_NOFILE of 1024, and
# test_media_dtls_race.tcl's 64 pairs of libwebrtc peer connections need
# more than that (at 1024 descriptors, past about 28 pcs, the rest never
# leave `new`; at the hard limit all 128 connect in under a second,
# 2026-11-20). Raised inside rather than by --ulimit, which names a number
# the engine's own hard limit may be below.
# What the release packages say they were built from (release.mk's
# RELEASE_COMMIT and RELEASE_DESCRIBE): git in the container cannot see a
# worktree's git directory, so it is asked here. A value already in the
# environment wins.
: "${LIBTACKY_COMMIT:=$(git -C "$root" rev-parse HEAD 2>/dev/null || true)}"
: "${LIBTACKY_DESCRIBE:=$(git -C "$root" describe --tags --long --always --dirty 2>/dev/null || true)}"

exec "$engine" run --rm --init ${tty_flags[@]+"${tty_flags[@]}"} \
    ${user_args[@]+"${user_args[@]}"} \
    -e HOME=/tmp \
    -e LIBTACKY_IN_CONTAINER=1 \
    -e LIBTACKY_COMMIT="$LIBTACKY_COMMIT" -e LIBTACKY_DESCRIBE="$LIBTACKY_DESCRIBE" \
    -e CCACHE_DIR=/src/_build/.ccache \
    ${run_args[@]+"${run_args[@]}"} \
    -v "$root:/src" -w /src \
    "$tag" sh -c 'ulimit -n "$(ulimit -Hn)" 2>/dev/null; exec "$@"' sh "$@"
