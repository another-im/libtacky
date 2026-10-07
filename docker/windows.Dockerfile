# libtacky's Windows x64 cross-build image: what platforms/windows.mk
# (dist/libtacky-win.a, MinGW-w64) and native/tacky-media's win-webrtc
# (dist/libanother_rtc_webrtc-win.dll, Chromium's clang-cl over the MSVC CRT) need,
# and nothing of the clients. Driven by docker/run.sh windows (the tag is
# libtacky-build:windows) and docker/in-image-windows.sh; anotherim-js's
# docker/windows.Dockerfile builds FROM it, so the shell and the archive it
# links come out of one Rust and one MinGW (two Rust stds in one link fail
# on a duplicate rust_eh_personality).
#
# Rocky 9 rather than the Debian of linux.Dockerfile, and pinned the same
# way as the workspace's docker/common.Dockerfile, whose Windows half this
# is: Fedora's mingw64 packages are the toolchain the archive has been built
# and linked with since 2026-09-22 (posix threads, which libdatachannel
# wants; libstdc++-6.dll, libgcc_s_seh-1.dll and libwinpthread-1.dll, which a
# client ships beside its exe, from mingw64-libstdc++ and
# mingw64-winpthreads), and the sysroot layout
# (/usr/x86_64-w64-mingw32/sys-root/mingw) is platforms/windows.mk's
# W_SYSROOT default.
#
#   gcc, cmake, ninja, ccache, nasm   the native half: the host Tcl below,
#                        SQLCipher's amalgamation, and the cmake/ninja runs
#                        that drive the cross compilers; nasm for libvpx
#   mingw64-*            the cross toolchain (CRB)
#   tclsh9.0             a native Tcl 9 built from its pinned tarball: tcl.mk
#                        runs one as a build tool for the MinGW Tcl, and
#                        SQLCipher's configure generates the amalgamation with
#                        it; /usr/local/bin/tclsh9.0 is windows.mk's WIN_TCLSH
#   rustup               one pinned toolchain with the x86_64-pc-windows-gnu
#                        std, for tacky-core's staticlib
#   xwin                 lays the MSVC CRT and Windows SDK down for the webrtc
#                        DLL, at build time and into the build tree (licensed
#                        material, never baked into the image;
#                        native/tacky-media/webrtc.mk says more)
#
# No OpenSSL: the crypto library is LibreSSL, built from its tarball by
# windows.mk. Everything is pinned: the base by digest, the userspace by the
# vault snapshot, every download by version and sha256.
FROM docker.io/library/rockylinux:9@sha256:d7be1c094cc5845ee815d4632fe377514ee6ebcf8efaed6892889657e5ddaaa6

# The vault's frozen point-release snapshot instead of the live 9 stream, so
# the installed set is a function of this file (common.Dockerfile has the
# whole argument, including why the repos are named per dnf call).
ARG ROCKY_VAULT=9.7
RUN vault=https://dl.rockylinux.org/vault/rocky/${ROCKY_VAULT} \
    && for r in BaseOS AppStream CRB extras; do \
        printf '[vault-%s]\nname=Rocky %s - %s (vault)\nbaseurl=%s/%s/$basearch/os/\ngpgcheck=1\nenabled=1\ngpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-Rocky-9\n\n' \
            "$r" "${ROCKY_VAULT}" "$r" "$vault" "$r" \
            >> /etc/yum.repos.d/vault.repo; \
       done \
    && dnf -y --disablerepo='*' --enablerepo='vault-*' update \
    && dnf -y --disablerepo='*' --enablerepo='vault-*' install epel-release \
    && dnf clean all

# ninja and ccache from EPEL (it has no snapshot; neither reaches an
# artifact), everything else from the vault. curl is the base image's
# curl-minimal, which the full package would conflict with.
RUN dnf -y --disablerepo='*' --enablerepo='vault-*' --enablerepo=epel install \
        gcc gcc-c++ make patch cmake ninja-build ccache \
        git file zip unzip xz bzip2 tar ca-certificates pkgconf-pkg-config \
        python3 zlib-devel nasm diffutils which findutils \
        mingw64-gcc mingw64-gcc-c++ mingw64-winpthreads-static mingw64-libstdc++ \
    && dnf clean all \
    && sed -i 's/^enabled=1/enabled=0/' /etc/yum.repos.d/rocky*.repo

ARG TCL_VERSION=9.0.3
ARG TCL_SHA256=2537ba0c86112c8c953f7c09d33f134dd45c0fb3a71f2d7f7691fd301d2c33a6
RUN curl -fsSL -o /tmp/tcl.tar.gz \
        https://prdownloads.sourceforge.net/tcl/tcl${TCL_VERSION}-src.tar.gz \
    && printf '%s  %s\n' "${TCL_SHA256}" /tmp/tcl.tar.gz | sha256sum -c - \
    && tar xzf /tmp/tcl.tar.gz -C /tmp \
    && cd /tmp/tcl${TCL_VERSION}/unix \
    && ./configure --prefix=/usr/local --disable-shared \
    && make -j"$(nproc)" && make install \
    && rm -rf /tmp/tcl.tar.gz /tmp/tcl${TCL_VERSION}

# Rust: the host target and x86_64-pc-windows-gnu from one rustup-init call,
# so both are the one toolchain version. RUSTUP_HOME and CARGO_HOME are
# world-readable and the binaries on PATH; docker/run.sh points CARGO_HOME
# under the build tree for the registry, since the container runs as the
# invoking user.
ARG RUSTUP_VERSION=1.29.1
ARG RUSTUP_SHA256=dda7234360b7f578ca8b0ddcb80145646fa61a67c1720a5abc7051b35c9fcb71
ARG RUST_VERSION=1.98.1
ENV RUSTUP_HOME=/opt/rustup
RUN curl -fsSL -o /tmp/rustup-init \
        https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init \
    && printf '%s  %s\n' "${RUSTUP_SHA256}" /tmp/rustup-init | sha256sum -c - \
    && chmod +x /tmp/rustup-init \
    && CARGO_HOME=/opt/cargo /tmp/rustup-init -y --no-modify-path --profile minimal \
        --default-toolchain ${RUST_VERSION} --target x86_64-pc-windows-gnu \
    && rm -f /tmp/rustup-init \
    && rm -rf /opt/cargo/registry /opt/cargo/git \
    && chmod -R a+rX /opt/rustup /opt/cargo

ARG XWIN_VERSION=0.10.0
ARG XWIN_SHA256=d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88
RUN curl -fsSL -o /tmp/xwin.tar.gz \
        https://github.com/Jake-Shadle/xwin/releases/download/${XWIN_VERSION}/xwin-${XWIN_VERSION}-x86_64-unknown-linux-musl.tar.gz \
    && printf '%s  %s\n' "${XWIN_SHA256}" /tmp/xwin.tar.gz | sha256sum -c - \
    && tar xzf /tmp/xwin.tar.gz -C /tmp \
    && install -m 755 /tmp/xwin-${XWIN_VERSION}-x86_64-unknown-linux-musl/xwin /usr/local/bin/xwin \
    && rm -rf /tmp/xwin.tar.gz /tmp/xwin-${XWIN_VERSION}-x86_64-unknown-linux-musl \
    && xwin --version

# The ccache shims first (they cover x86_64-w64-mingw32-gcc/g++ too), then
# the host tclsh9.0 and Rust.
ENV PATH=/usr/lib64/ccache:/usr/local/bin:/opt/cargo/bin:$PATH
WORKDIR /src
