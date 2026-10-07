#!/usr/bin/env bash
# Run a command inside another-rtc's build image, with this checkout -- and
# only this checkout -- mounted at /src.
#
#   docker/run.sh <command...>            e.g. docker/run.sh docker/in-image.sh lib test
#   docker/run.sh make lib test           make in the image (ANOTHER_RTC_IN_CONTAINER=1: no re-delegation)
#   docker/run.sh bash                    an interactive toolchain shell
#   docker/run.sh windows docker/in-image.sh win-lib       the Windows cross-build
#
# Two images, one Dockerfile each, the first argument naming the profile
# when it is one of the two: `linux` (the default, docker/linux.Dockerfile:
# Debian, the native build and the suites) and `windows`
# (docker/windows.Dockerfile: Rocky with Fedora's MinGW-w64, for the DLLs).
# Each is built as another-rtc-build:<profile> when the one already in the
# engine's store is not the one its Dockerfile describes (the file's hash
# rides along as a label, so an unchanged file never rebuilds).
# ANOTHER_RTC_IMAGE=<tag> runs in another image with the same toolchain
# instead, and builds nothing.
#
# The command runs at /src as the invoking user, so nothing lands root-owned;
# HOME is /tmp. Nothing outside the checkout is visible inside: a path that
# reaches `../` fails here rather than quietly working on one machine
# (ANOTHER_RTC_RUN_ARGS adds `run` flags, split on spaces -- a -v for a LibreSSL
# prefix built elsewhere, say). Either podman or docker will do;
# $CONTAINER_ENGINE picks one outright.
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
tag=${ANOTHER_RTC_IMAGE:-another-rtc-build:$profile}
dockerfile=$here/$profile.Dockerfile

# The engine: $CONTAINER_ENGINE (a name or a path; CONTAINER_RUNTIME, the
# older name, too), else podman, else docker -- libtacky's choice (its
# docker/run.sh), so both repositories use one image store on a machine with
# both engines. What it is is asked of the engine itself rather than read off
# its name, so docker as a shim over podman (podman-docker) counts as podman.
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

# The image: built from its Dockerfile when missing or stale, unless the
# caller named one.
if [ -z "${ANOTHER_RTC_IMAGE-}" ]; then
    want=$(sha256sum "$dockerfile" | cut -d' ' -f1)
    have=$("$engine" image inspect -f '{{index .Config.Labels "another-rtc.dockerfile"}}' "$tag" 2>/dev/null || true)
    if [ "$want" != "$have" ]; then
        echo "docker/run.sh: building $tag from $dockerfile" >&2
        DOCKER_BUILDKIT=1 "$engine" build -t "$tag" --label "another-rtc.dockerfile=$want" \
            -f "$dockerfile" "$here" >&2
    fi
elif ! "$engine" image inspect "$tag" >/dev/null 2>&1; then
    echo "docker/run.sh: no image $tag (ANOTHER_RTC_IMAGE) in $engine's store" >&2
    exit 1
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
        user_args=(--userns=keep-id "${user_args[@]}")
    fi
elif "$engine" info --format '{{println .SecurityOptions}}' 2>/dev/null | grep -q rootless; then
    user_args=()
fi

run_args=()
for a in ${ANOTHER_RTC_RUN_ARGS-}; do run_args+=("$a"); done

# --init: make as PID 1 ignores the signal it re-raises at itself and spins
# for ever once interrupted; an init reaps it and the orphans a suite leaves.
# CCACHE_DIR: both images put ccache in front of the compilers, and under
# HOME=/tmp in a --rm container its cache would die with every run; _build/
# is gitignored. ANOTHER_RTC_PROFILE tells docker/in-image.sh which tree to use.
exec "$engine" run --rm --init "${tty_flags[@]}" \
    "${user_args[@]}" \
    -e HOME=/tmp \
    -e ANOTHER_RTC_IN_CONTAINER=1 \
    -e ANOTHER_RTC_PROFILE="$profile" \
    -e CCACHE_DIR=/src/_build/.ccache \
    ${run_args[@]+"${run_args[@]}"} \
    -v "$root:/src" -w /src \
    "$tag" "$@"
