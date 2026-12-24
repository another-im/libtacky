# The release image of the Linux packages: Rocky Linux 9, glibc 2.34. `make
# release` builds tackyd-json, libtacky.a and libtackymedia_webrtc.so here
# (docker/run.sh el9), since a binary runs on no glibc older than the one it
# was built on: built on Debian trixie (docker/linux.Dockerfile, which stays
# the image of everything else) 1.4.2's files asked for GLIBC_2.38 and did
# not start on Debian 12 or Ubuntu 22.04 (issue #127). release.mk's
# RELEASE_GLIBC_MAX holds the result to 2.34.
#
# Not here: emsdk (the browser backend is built in the linux image and
# staged from its output) and a system Tcl 9, which EL9 lacks (`make lib`
# uses the interpreter it builds).
#
# Pinned by digest; a new one is the amd64 manifest's of
# `skopeo inspect --raw docker://quay.io/rockylinux/rockylinux:9`.
FROM quay.io/rockylinux/rockylinux:9@sha256:ed654c694190a670bb5c33f68995b862214fc96ffbdca95e07a8935ba0a3717d

# nasm is in CRB, ccache in EPEL.
RUN dnf -y install dnf-plugins-core epel-release \
    && dnf config-manager --set-enabled crb \
    && dnf -y install \
        gcc gcc-c++ cmake ninja-build ccache make pkgconf-pkg-config \
        git tar xz bzip2 file patch perl diffutils findutils nasm which python3 \
        zlib-devel \
    && dnf clean all && rm -rf /var/cache/dnf

# The Rust of docker/linux.Dockerfile: the same version (test-build holds the
# two together) through the same pinned rustup-init, without the wasm std.
ARG RUST_VERSION=1.99.1
ENV RUSTUP_HOME=/opt/rust/rustup
ARG RUSTUP_VERSION=1.29.2
ARG RUSTUP_SHA256=5be191e8c70a5007074254cb74d78dbfdd25cd5a61c27de7b8e5410122ec24f4
RUN curl -fsSL -o /tmp/rustup-init \
        https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init \
    && printf '%s  %s\n' "${RUSTUP_SHA256}" /tmp/rustup-init | sha256sum -c - \
    && chmod +x /tmp/rustup-init \
    && CARGO_HOME=/opt/rust/cargo RUSTUP_INIT_SKIP_PATH_CHECK=yes \
       /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain ${RUST_VERSION} \
    && rm -f /tmp/rustup-init \
    && chmod -R a+rX /opt/rust
ENV PATH=/opt/rust/rustup/toolchains/${RUST_VERSION}-x86_64-unknown-linux-gnu/bin:$PATH

# EL9's GCC is not built with --enable-default-pie and Debian's is, and the
# archive's C (the shim, Tcl, LibreSSL) names no PIC flag of its own, so a
# host's PIE link would refuse its objects (R_X86_64_32). A specs file beside
# libgcc gives this GCC Debian's defaults, each only where the caller chose
# nothing. ccache does not hash the specs file by itself. As anotherim-js's
# AppImage image does it.
ENV CCACHE_EXTRAFILES=/usr/lib/gcc/x86_64-redhat-linux/11/specs
RUN d=$(dirname "$(gcc -print-libgcc-file-name)") \
    && [ "$d/specs" = "$CCACHE_EXTRAFILES" ] \
    && gcc -dumpspecs > "$d/specs" \
    && sed -i \
        -e '/^\*cc1_options:$/{n;s/^/%{!fno-pie:%{!fno-PIE:%{!fpie:%{!fPIE:%{!fpic:%{!fPIC:-fPIE}}}}}} /}' \
        -e '/^\*self_spec:$/{n;s/^/%{!no-pie:%{!shared:%{!static:%{!static-pie:%{!r:%{!pie:%{!c:%{!S:%{!E:-pie}}}}}}}}} /}' \
        "$d/specs" \
    && printf 'int x; int f(void) { return x; } int main(void) { return f(); }\n' > /tmp/pie.c \
    && gcc -c /tmp/pie.c -o /tmp/pie.o && ! readelf -r /tmp/pie.o | grep -q 'R_X86_64_32\b' \
    && gcc /tmp/pie.c -o /tmp/pie && file /tmp/pie | grep -q 'pie executable' \
    && rm -f /tmp/pie /tmp/pie.c /tmp/pie.o
ENV PATH=/usr/lib64/ccache:$PATH

# docker/in-image.sh's build tree, _build/el9: objects of two glibcs never mix.
ENV LIBTACKY_BUILD_TREE=el9

WORKDIR /src
