# libtacky's own build image: the backend compiled and tested against Debian
# stable with nothing of the machine it runs on (the backend is
# self-contained and depends on nothing outside this repository). The toolchain layers of the workspace's
# docker/linux.Dockerfile, without the clients' (no Qt, no AppImage tooling,
# no Go, no PostgreSQL):
#
#   build-essential, cmake, ninja, ccache   the C and C++ halves (LibreSSL,
#                        tacky-omemo, libdatachannel, rtc-ma, rtc-mv, the Tcl
#                        extensions) and the bundled interpreter
#   rustc, cargo         Rust 1.99.1 from rustup (pinned below) with
#                        llvm-tools and the wasm32-unknown-emscripten std,
#                        one toolchain for the native tree and the wasm
#                        floor; the crates claim 1.91 (rust-version)
#   tcl9.0, tcl9.0-dev   the interpreter the suites and _build/ext/ run on
#   tdom, tcllib         tests/client/xmlpeer.tcl plays the server with tdom
#   tk9.0, xvfb, xauth   the Tk half of rtc-mv's viewer and the Tk client's
#                        smoke test, headless
#   nasm, patch, zip     libvpx's assembly, the interpreter build's patches,
#                        Tk's configure
#   libx11-dev & co.     Tk built into the bundled interpreter (tacky-tk)
#   libspeexdsp-dev      rtc-ma includes <speex/speex_jitter.h>
#   no libssl-dev: the crypto library is LibreSSL, built from its pinned
#   tarball by deps.mk; leaving OpenSSL out proves nothing reaches for it.
#   emsdk, nodejs        the wasm floor (make release's libtacky-wasm) and
#                        tclemnotify's suite, which runs a wasm Tcl under node:
#                        emsdk's emscripten 6.0.13 (pinned below), Debian's node
#   clang-19             fuzz.mk's compiler, with libclang-rt-19-dev
#
# Driven by docker/run.sh; the image is libtacky-build:linux, never the
# workspace's another-im-build tags.
FROM docker.io/library/debian:trixie-slim@sha256:d7e12182ce18b85b93007c1dedf31f2d29e01ccf3182cc4017c709b6259bc132

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential pkg-config cmake ninja-build ccache \
        git curl ca-certificates zip unzip xz-utils bzip2 file patch \
        diffutils nasm python3 \
        tcl9.0 tcl9.0-dev tdom tcllib tk9.0 xvfb xauth \
        zlib1g-dev libspeexdsp-dev \
        libx11-dev libxext-dev libxss-dev libxft-dev libxcursor-dev \
        libfontconfig-dev libfreetype-dev \
        nodejs \
        clang-19 llvm-19 \
    && rm -rf /var/lib/apt/lists/*

# The interpreter the makefiles read (deps.mk: TCLSH9, TCL9_INCLUDE,
# TCL9_STUB default to these when set). Debian stable is a minor version
# behind the reference machine's 9.1, which is the point: every extension is a
# stubs build and must load into either.
ENV ANOTHER_IM_TCLSH9=/usr/bin/tclsh9.0
ENV ANOTHER_IM_TCL9_INCLUDE=/usr/include/tcl9.0
ENV ANOTHER_IM_TCL9_STUB=/usr/lib/x86_64-linux-gnu/libtclstub9.0.a
ENV PATH=/usr/lib/ccache:$PATH

# Rust from rustup (until 2026-10-28 Debian's own rustc 1.85 built the native
# tree; the "libtacky rust bump" of 1.2.0 took it to the current stable):
# RUST_VERSION for everything native, with llvm-tools for coverage-rust (its
# llvm-profdata and llvm-cov are this rustc's LLVM; Debian's llvm-19 cannot
# read a newer rustc's profiles), its bin/ on PATH directly so no rustup
# proxy needs a CARGO_HOME of its own (docker/in-image.sh points CARGO_HOME
# under the build tree), and with the wasm32-unknown-emscripten std, so the
# wasm floor is built by the same toolchain. Until 1.2.0 the wasm build had a
# second one, 1.85.1, the newest Rust that linked with Debian's emscripten
# (3.1.69, binaryen 120): a newer Rust's emscripten std uses wasm exceptions,
# which that pair could not link (emcc handed wasm-opt
# --enable-bulk-memory-opt, which it did not know), and 1.90's refused -C
# panic=abort there (tried 2026-10-28). emsdk's emscripten (below) links
# 1.99.1's with -C panic=abort, as anotherim-js's web image does since
# 2026-11-02, which is what let the crates' rust-version leave 1.85 for
# 1.91, the floor anotherim-js declares too. ANOTHER_IM_WASM_CARGO / ANOTHER_IM_WASM_RUSTC (the names
# platforms/wasm.mk and docker/in-image.sh read) name that toolchain by path.
ARG RUST_VERSION=1.99.1
ENV RUSTUP_HOME=/opt/rust/rustup
# rustup-init itself pinned by version and checksum, as common.Dockerfile
# pins it (until 2026-09-29 this ran https://sh.rustup.rs, whatever it served
# that day: the review's M5).
ARG RUSTUP_VERSION=1.29.2
ARG RUSTUP_SHA256=5be191e8c70a5007074254cb74d78dbfdd25cd5a61c27de7b8e5410122ec24f4
RUN curl -fsSL -o /tmp/rustup-init \
        https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init \
    && printf '%s  %s\n' "${RUSTUP_SHA256}" /tmp/rustup-init | sha256sum -c - \
    && chmod +x /tmp/rustup-init \
    && CARGO_HOME=/opt/rust/cargo RUSTUP_INIT_SKIP_PATH_CHECK=yes \
       /tmp/rustup-init -y --no-modify-path \
        --profile minimal --default-toolchain ${RUST_VERSION} --component llvm-tools \
        --target wasm32-unknown-emscripten \
    && rm -f /tmp/rustup-init \
    && rm -rf /opt/rust/cargo/registry /opt/rust/cargo/git \
    && chmod -R a+rX /opt/rust
ENV PATH=/opt/rust/rustup/toolchains/${RUST_VERSION}-x86_64-unknown-linux-gnu/bin:$PATH
ENV ANOTHER_IM_RUST_LLVM_BIN=/opt/rust/rustup/toolchains/${RUST_VERSION}-x86_64-unknown-linux-gnu/lib/rustlib/x86_64-unknown-linux-gnu/bin
ENV ANOTHER_IM_WASM_CARGO=/opt/rust/rustup/toolchains/${RUST_VERSION}-x86_64-unknown-linux-gnu/bin/cargo
ENV ANOTHER_IM_WASM_RUSTC=/opt/rust/rustup/toolchains/${RUST_VERSION}-x86_64-unknown-linux-gnu/bin/rustc

# Emscripten from emsdk, pinned by its release tag and the commit that tag
# names, the same pair as anotherim-js's web image: emsdk then installs that
# release's LLVM, binaryen and emscripten (and the node it runs them on),
# whose hashes the tag's emscripten-releases-tags.json fixes. Until 1.2.0
# this was Debian's emscripten 3.1.69 (binaryen 120), which held the wasm
# build's Rust at 1.85.1 (above).
#
# The cache is complete for this tree's builds: emsdk's prebuilt sysroot and
# the zlib port Tcl links with -sUSE_ZLIB=1 (platforms/wasm.mk,
# tests/emnotify), built here (its build tree dropped), so no build fetches
# or compiles a library at run time. It is left world-writable because emcc
# keeps memo files there (symbol lists, compiled JS libraries) as the
# invoking user; those last only as long as the container. With the cache
# usable as it is, docker/in-image.sh no longer seeds a copy under the build
# tree (that was for Debian's read-only, frozen one), and EM_CONFIG is
# emsdk's own.
ARG EMSDK_VERSION=6.0.13
ARG EMSDK_COMMIT=35659964bc2762fffec0d257997fb61475f765b7
RUN git clone --depth 1 --branch ${EMSDK_VERSION} https://github.com/emscripten-core/emsdk /opt/emsdk \
    && test "$(git -C /opt/emsdk rev-parse HEAD)" = "${EMSDK_COMMIT}" \
    && cd /opt/emsdk && ./emsdk install ${EMSDK_VERSION} && ./emsdk activate ${EMSDK_VERSION} \
    && rm -rf /opt/emsdk/.git /opt/emsdk/downloads/* \
    && EM_CONFIG=/opt/emsdk/.emscripten /opt/emsdk/upstream/emscripten/embuilder build zlib \
    && rm -rf /opt/emsdk/upstream/emscripten/cache/build \
    && chmod -R a+rX /opt/emsdk && chmod -R a+rwX /opt/emsdk/upstream/emscripten/cache
ENV EMSDK=/opt/emsdk
ENV EM_CONFIG=/opt/emsdk/.emscripten
ENV PATH=/opt/emsdk/upstream/emscripten:$PATH

# clang-19's compiler-rt (libclang_rt.fuzzer, .asan, .ubsan_standalone,
# .tsan) for fuzz.mk's `make fuzz` and `make test-tsan`, which are not part
# of the gate: clang-19 is installed above (until 1.2.0 it came in with
# Debian's emscripten), its runtime libraries are not. A layer of its own,
# so the ones above stay cached.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libclang-rt-19-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src

# cargo-audit for `make audit` (tools/cargo-audit.sh, the user's 2026-10-27
# ruling): every Cargo.lock against the RustSec advisory database, which the
# audit fetches at run time. The project's static musl release, pinned by
# version and checksum (Debian's 1.85, the image's Rust until 2026-10-28,
# could not build it from source).
ARG CARGO_AUDIT_VERSION=0.22.2
ARG CARGO_AUDIT_SHA256=7fb9497f8594b389e5fce5ef9b92db08432996895b2e0c5a0167a69ed445c428
RUN cd /tmp \
    && name=cargo-audit-x86_64-unknown-linux-musl-v${CARGO_AUDIT_VERSION} \
    && curl -fsSL -o $name.tgz \
        https://github.com/rustsec/rustsec/releases/download/cargo-audit%2Fv${CARGO_AUDIT_VERSION}/$name.tgz \
    && printf '%s  %s\n' "${CARGO_AUDIT_SHA256}" $name.tgz | sha256sum -c - \
    && tar xzf $name.tgz \
    && install -m755 $name/cargo-audit /usr/local/bin/cargo-audit \
    && rm -rf /tmp/$name /tmp/$name.tgz \
    && cargo-audit --version
