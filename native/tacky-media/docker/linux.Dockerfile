# another-rtc's own build image: the library compiled and tested against
# Debian stable with nothing of the machine it runs on. The
# toolchain is the one libtacky's docker/linux.Dockerfile carries for the
# same sources, and nothing else of it (no Rust, no emscripten, no client):
#
#   build-essential, cmake, ninja, ccache   libdatachannel, LibreSSL, Opus,
#                        libvpx, rtc-ma, rtc-mv, libanother_rtc
#   nasm                 libvpx's x86 assembly (without it the C-only target)
#   patch, diffutils     the libdatachannel and LibreSSL patches
#   curl, ca-certificates   the pinned tarballs (make sources), checked by sha256
#   python3              tools/gcov-union.py, tools/coverage-report.py, tools/stats.py
#   no libssl-dev: the crypto library is LibreSSL, built from its pinned
#   tarball (make libressl, the default LIBRESSL_PREFIX=own in a container);
#   leaving OpenSSL out proves nothing reaches for it.
#
# Driven by docker/run.sh; the image is another-rtc-build:linux. The base is
# pinned by digest (the same debian:trixie-slim libtacky's image stands on),
# so the two toolchains stay one.
FROM docker.io/library/debian:trixie-slim@sha256:d7e12182ce18b85b93007c1dedf31f2d29e01ccf3182cc4017c709b6259bc132

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential pkg-config cmake ninja-build ccache \
        git curl ca-certificates file patch diffutils nasm python3 \
    && rm -rf /var/lib/apt/lists/*

ENV PATH=/usr/lib/ccache:$PATH

WORKDIR /src
