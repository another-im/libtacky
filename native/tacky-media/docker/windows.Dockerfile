# another-rtc's Windows x64 cross-build image: what `make win-lib`
# (libanother_rtc.dll over a MinGW-w64 libdatachannel and LibreSSL)
# needs, and nothing else. It is the toolchain half of libtacky's
# docker/windows.Dockerfile, without its Rust: the same Fedora
# mingw64 packages (posix threads, which libdatachannel wants; the
# libstdc++-6.dll, libgcc_s_seh-1.dll and libwinpthread-1.dll a client ships
# are linked in statically here, see the Makefile), the same sysroot layout
# (/usr/x86_64-w64-mingw32/sys-root/mingw, the Makefile's WIN_SYSROOT), so
# a DLL built here and libtacky's archive come out of one compiler.
#
#   gcc, cmake, ninja, ccache, nasm   the native half: the cmake/ninja
#                        runs that drive the cross compilers; nasm for
#                        libvpx's x86 assembly
#   mingw64-*            the cross toolchain (CRB)
#   xwin                 lays the MSVC CRT and Windows SDK down for
#                        libanother_rtc_webrtc.dll (win-webrtc-fetch), at build
#                        time and into the build tree: licensed material,
#                        never baked into the image (webrtc.mk says more)
#
# No OpenSSL: the crypto library is LibreSSL, built from its tarball
# (win-libressl). Everything is pinned: the base by digest, the userspace by
# the vault snapshot, every download by version and sha256. Driven by
# docker/run.sh windows; the image is another-rtc-build:windows.
FROM docker.io/library/rockylinux:9@sha256:d7be1c094cc5845ee815d4632fe377514ee6ebcf8efaed6892889657e5ddaaa6

# The vault's frozen point-release snapshot instead of the live 9 stream, so
# the installed set is a function of this file.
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
# xwin.
ENV PATH=/usr/lib64/ccache:/usr/local/bin:$PATH
WORKDIR /src
