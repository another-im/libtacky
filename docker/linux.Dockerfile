# another-rtc's own build image: the library and its extensions compiled and
# tested against Debian stable with nothing of the machine they run on. The
# toolchain is the one libtacky's docker/linux.Dockerfile carries for the
# same sources, and nothing else of it (no Rust, no emscripten, no Tk client):
#
#   build-essential, cmake, ninja, ccache   libdatachannel, LibreSSL, Opus,
#                        libvpx, rtc-ma, rtc-mv, libanother_rtc, the extensions
#   nasm                 libvpx's x86 assembly (without it the C-only target)
#   patch, diffutils     the libdatachannel and LibreSSL patches, check-generated
#   curl, ca-certificates   the pinned tarballs (make sources), checked by sha256
#   python3              tools/gcov-union.py, tools/coverage-report.py, tools/stats.py
#   tcl9.0, tcl9.0-dev   the Tcl extensions (TCL=1 in the image), their suites
#                        and the binding's generator; the Makefile reads the
#                        ANOTHER_IM_TCL* names below
#   tk9.0-dev, xvfb, xauth   rtc-mv's Tk viewer (RTCMV_BUILD_TK) and its
#                        headless test, when a caller turns it on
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
        tcl9.0 tcl9.0-dev tk9.0 tk9.0-dev xvfb xauth \
    && rm -rf /var/lib/apt/lists/*

# The interpreter the Makefile reads (TCLSH9, TCL9_INCLUDE, TCL9_STUB default
# to these when set). Debian stable's 9.0 rather than the newest 9.x is the
# point: every extension is a stubs build and must load into either.
ENV ANOTHER_IM_TCLSH9=/usr/bin/tclsh9.0
ENV ANOTHER_IM_TCL9_INCLUDE=/usr/include/tcl9.0
ENV ANOTHER_IM_TCL9_STUB=/usr/lib/x86_64-linux-gnu/libtclstub9.0.a
ENV PATH=/usr/lib/ccache:$PATH

WORKDIR /src
