# platforms/windows.mk -- libtacky's Windows x64 archive (MinGW-w64): the
# dependencies cross-built, then the Makefile's win-lib merges them.
#
#   make docker-windows                           from the host: this file and
#                                                 webrtc.mk's win-dll in
#                                                 docker/windows.Dockerfile
#   make -f platforms/windows.mk windows-deps     every archive libtacky-win.a will merge
#   make -f platforms/windows.mk verify-windows   that each one is PE/COFF x86-64, with sizes
#   make -f platforms/windows.mk libtacky-win     those, then win-lib -> dist/libtacky-win.a
#   make -f platforms/windows.mk help
#
# Run it in libtacky's Windows image (docker/windows.Dockerfile, `docker/run.sh
# windows ...`; docker/in-image-windows.sh drives it with every tree under
# _build/windows/). The host has no MinGW, and nothing here is meant to build
# outside an image that has.
#
# Moved here from the workspace's windows.mk on 2026-09-29 (ARCHITECTURE.md
# §9.2 there): the paths are inside this repository, the build tree is
# _build/windows/ (WIN_OUT), the MinGW toolchain file is
# platforms/mingw-w64-toolchain.cmake (a copy of the one in
# anotherim-desktop/cmake). The a/v inputs are tacky-media's.
#
# WHY A FILE OF ITS OWN, rather than targets in build.mk -- the reason
# android.mk gives. build.mk `export`s OPENSSL_ROOT_DIR, OPENSSL_LIB_DIR,
# PKG_CONFIG_PATH and friends at the top level, pointing at the *host*
# LibreSSL, because every native recipe wants them. A cross build has to point
# the same names somewhere else, and an exported variable is global to the
# makefile. A separate file inherits none of it, so each recipe below states
# its own environment and no host header or host archive can reach a PE object.
#
# WHAT IS HERE: the same set libtacky.a merges on the desktop, cross-built.
#
#   LibreSSL          libssl.a libcrypto.a libtls.a       cmake, MinGW toolchain file
#   libomemo-c        libomemo-c.a                        cmake
#   tacky-omemo     libtacky-omemo.a
#                     libprotobuf-c-runtime.a             cmake
#   Rust FFI          libtacky_core.a                     cargo --target x86_64-pc-windows-gnu
#   libdatachannel    libdatachannel.a libjuice.a
#                     libsrtp2.a libusrsctp.a             cmake, static, over the LibreSSL above
#   opus, libvpx      sources unpacked, checksummed       for the rtc/rtcma/rtcmv bindings
#
# WHAT IS NOT HERE: the archive itself. libtacky's `win-lib` (since
# 2026-09-22; see docs/DEPLOY.md) takes every path below the way `android-lib`
# takes android.mk's, compiles the Tcl extensions and the a/v bindings against
# the MinGW Tcl tcl.mk builds, and merges the lot into
# another-tacky/dist/libtacky-win.a. Nothing in this file runs libtacky's
# make. The webrtc media backend DLL is webrtc.mk's `win-dll`, a different
# toolchain altogether (clang-cl over the MSVC CRT), and is not merged either.
#
# The Rust FFI archive is tacky-core's: the keyring and the session (its
# `net` feature, since tacky-xmpp's runner got a Windows wakeup and wait,
# src/wakeup.rs); see "The Rust FFI archive" below for what is checked. The
# store is not in it: since 2026-09-29 (LOCALSTORE.md) it is the sqlite3 Tcl
# package, SQLCipher over the LibreSSL above, which the Makefile's win-lib
# compiles from the shared amalgamation and the archive links LibreSSL's
# crypto for, as it did for the storage crate -- see SQLCIPHER_BUILD below.

WIN_TRIPLE  ?= x86_64-w64-mingw32
RUST_TRIPLE ?= x86_64-pc-windows-gnu
JOBS        ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))

# The cross toolchain, by bare name: the image's ccache shims sit first on
# PATH and cover x86_64-w64-mingw32-gcc/g++ as well, which is wanted.
# Defined before every simply-expanded path (:=) below: they would otherwise
# see an empty root and land under /.
TACKY_DIR    ?= .
W_CC      := $(WIN_TRIPLE)-gcc
W_CXX     := $(WIN_TRIPLE)-g++
W_AR      := $(WIN_TRIPLE)-ar
W_RANLIB  := $(WIN_TRIPLE)-ranlib
W_WINDRES := $(WIN_TRIPLE)-windres
W_OBJDUMP := $(WIN_TRIPLE)-objdump
W_NM      := $(WIN_TRIPLE)-nm
# Where Fedora/Rocky's mingw64 packages put the headers and import libraries.
# anotherim-desktop's toolchain file defaults MINGW_SYSROOT to /usr/<triple>, which
# is the Debian layout; overridden per cmake call below.
W_SYSROOT ?= /usr/$(WIN_TRIPLE)/sys-root/mingw

CMAKE ?= cmake
NINJA ?= ninja

# Everything lands under one tree, host-owned so the container (which runs as
# the invoking user) leaves nothing root-owned behind. The default is inside
# the Qt client's Windows build tree, beside the app's own cmake tree, so that
# `docker/windows.sh --clean` semantics stay what they are (drop the app's
# half, keep the deps, which are the expensive half).
WIN_OUT  ?= $(TACKY_DIR)/_build/windows/deps
W_OUT    := $(abspath $(WIN_OUT))
W_PREFIX := $(W_OUT)/prefix

# anotherim-desktop's own MinGW toolchain file, reused rather than duplicated: it is
# exactly CMAKE_SYSTEM_NAME=Windows, the three compilers and the find_* root
# modes, which is all a dependency's cmake needs. CMAKE_PREFIX_PATH joins the
# find roots there, so naming $(W_PREFIX) is what lets libdatachannel's
# find_package(OpenSSL) see the LibreSSL installed below (the FindOpenSSL cache
# variables are set outright as well, as build.mk does, so nothing else can be
# found by accident).
# Defined before the simply-expanded paths below that use it (they would
# otherwise see an empty root and land under /).
W_TOOLCHAIN := $(abspath $(TACKY_DIR)/platforms/mingw-w64-toolchain.cmake)
W_CMAKE := -DCMAKE_TOOLCHAIN_FILE=$(W_TOOLCHAIN) \
           -DMINGW_TARGET=$(WIN_TRIPLE) -DMINGW_SYSROOT=$(W_SYSROOT) \
           -DCMAKE_PREFIX_PATH=$(W_PREFIX) \
           -DCMAKE_BUILD_TYPE=Release

# ---------------------------------------------------------------------------
# The sources, shared with the native and the Android builds: the same
# checkouts and the same pinned tarballs, so a cross build cannot drift from
# what the tree tests.
# The floor is under libtacky since 2026-09-24 (ROBOTS.md §10.103): the
# C library, the Tcl extensions and the Cargo workspace are its submodules.
OMEMO_DIR    := $(TACKY_DIR)/tacky-omemo
LIBOMEMO_DIR := $(OMEMO_DIR)/third_party/libomemo-c
CARGO_MANIFEST := $(TACKY_DIR)/Cargo.toml
MEDIA_DIR    := $(TACKY_DIR)/tacky-media
RTC_TP       := $(MEDIA_DIR)/third_party
LIBDC_SRC    := $(RTC_TP)/libdatachannel

LIBRESSL_VER    ?= 4.3.2
LIBRESSL_SHA256 ?= edf01aee24c65d69e6a9efcb9d44bcda682ff9d4f3bbbd95e794e1dfa90847b5
# The native build downloads it here (build.mk `libressl`) and android.mk
# reuses the copy; so does this file, fetching only when neither has run.
LIBRESSL_TAR := $(abspath $(TACKY_DIR)/_build/libressl)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SRC := $(W_OUT)/libressl-$(LIBRESSL_VER)

# SQLCipher, the source of the sqlite3 Tcl package (deps.mk: SQLCIPHER_VER,
# `sqlcipher-sources`; LOCALSTORE.md §2). Not built here: the Makefile's
# win-lib compiles the amalgamation, its tclsqlite.c and the tree's LibreSSL
# provider with MinGW against $(W_PREFIX)'s headers (libsqlite3tcl.a in its
# cross tree). The amalgamation itself is generated C, platform-neutral, so
# the cross build shares the one deps.mk generates at its default location
# -- the way the LibreSSL tarball above is shared -- rather than unpacking
# and configuring a second SQLCipher tree; the sub-make generates it there
# when it is missing. That rule runs SQLCipher's configure with a tclsh, so
# TCLSH9 is passed down as well: WIN_TCLSH, the host tclsh tcl.mk already
# runs as a build tool (see libtacky-win).
SQLCIPHER_BUILD ?= $(abspath $(TACKY_DIR)/_build/sqlcipher)

# The codec tarballs build.mk pins (same names, same checksums); build.mk only
# tells you how to fetch them, this file fetches them so a fresh clone can run.
OPUS_VER    := 1.6.1
OPUS_TAR    := $(abspath $(TACKY_DIR)/_build/dl)/opus-$(OPUS_VER).tar.gz
OPUS_SHA256 := 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
VPX_VER     := 1.15.2
VPX_TAR     := $(abspath $(TACKY_DIR)/_build/dl)/libvpx-$(VPX_VER).tar.gz
VPX_SHA256  := 26fcd3db88045dee380e581862a6ef106f49b74b6396ee95c2993a260b4636aa

W_SSL      := $(W_PREFIX)/lib/libssl.a
W_CRYPTO   := $(W_PREFIX)/lib/libcrypto.a
W_TLS      := $(W_PREFIX)/lib/libtls.a
W_LIBOMEMO := $(W_OUT)/libomemo-c/src/libomemo-c.a
W_OMEMO    := $(W_OUT)/omemo/libtacky-omemo.a
W_PROTOBUF := $(W_OUT)/omemo/libprotobuf-c-runtime.a

# libdatachannel and its three vendored dependencies, installed as a prefix of
# their own so the bindings' find_package(LibDataChannel) has a config to read.
W_LIBDC_PREFIX := $(W_OUT)/libdatachannel/prefix
W_LIBDC_BUILD  := $(W_OUT)/libdatachannel/build
W_LIBDC_CONFIG := $(W_LIBDC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
W_LIBDC        := $(W_LIBDC_PREFIX)/lib/libdatachannel.a
W_JUICE        := $(W_LIBDC_PREFIX)/lib/libjuice.a
W_SRTP         := $(W_LIBDC_PREFIX)/lib/libsrtp2.a
W_USRSCTP      := $(W_LIBDC_PREFIX)/lib/libusrsctp.a

W_OPUS_SRC := $(W_OUT)/opus-$(OPUS_VER)
W_VPX_SRC  := $(W_OUT)/libvpx-$(VPX_VER)

# The Rust staticlib. Its own target dir, so the native and cross builds never
# share one lock or one set of build-script outputs; its own CARGO_HOME under
# the build tree, as docker/in-image-appimage-qt.sh does, so the registry
# cache survives the container and nothing needs write access to the image.
W_CARGO_TARGET_DIR ?= $(W_OUT)/target
W_CARGO_HOME       ?= $(W_OUT)/.cargo
W_RUST_PROFILE     ?= release
W_RUST_FFI := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/$(W_RUST_PROFILE)/libtacky_core.a

WINDOWS_ARCHIVES := $(W_SSL) $(W_CRYPTO) $(W_TLS) $(W_LIBOMEMO) $(W_OMEMO) \
                    $(W_PROTOBUF) $(W_RUST_FFI) $(W_LIBDC) $(W_JUICE) $(W_SRTP) $(W_USRSCTP)

.PHONY: help windows-deps verify-windows clean-windows check-mingw \
        libressl-win omemo-win rust-ffi-win \
        libdatachannel-win codecs-win libtacky-win
.DEFAULT_GOAL := help
# A recipe that fails halfway must not leave its target behind as if it had
# not.
.DELETE_ON_ERROR:

help:
	@echo "windows.mk - the backend's dependencies cross-built for Windows x64 ($(WIN_TRIPLE))"
	@echo
	@echo "  windows-deps        LibreSSL, tacky-omemo, the Rust archive,"
	@echo "                      static libdatachannel, and the opus/libvpx sources"
	@echo "  verify-windows      list every archive with its size and object format"
	@echo "  libressl-win        one component at a time: also omemo-win,"
	@echo "  rust-ffi-win        rust-ffi-win, libdatachannel-win, codecs-win"
	@echo "  libtacky-win        windows-deps, then libtacky's win-lib -> dist/libtacky-win.a"
	@echo "  clean-windows       drop $(WIN_OUT)"
	@echo
	@echo "Output tree: $(W_OUT)  (WIN_OUT=... to move it)"
	@echo "Run it in libtacky's Windows image: make docker-windows (docker/in-image-windows.sh)"

check-mingw:
	@command -v $(W_CC) >/dev/null 2>&1 || { \
	  echo "windows.mk: no MinGW compiler ($(W_CC)) on PATH."; \
	  echo "  libtacky's Windows image carries it (docker/windows.Dockerfile, mingw64-gcc)."; \
	  echo "  Run this inside that image: docker/run.sh windows make -f platforms/windows.mk ..."; \
	  exit 1; }
	@test -d $(W_SYSROOT)/include || { \
	  echo "windows.mk: no MinGW sysroot at $(W_SYSROOT); W_SYSROOT=<dir> if it is elsewhere"; \
	  exit 1; }

windows-deps: check-mingw $(WINDOWS_ARCHIVES) $(W_OPUS_SRC)/CMakeLists.txt $(W_VPX_SRC)/configure
	@echo "windows-deps: $(W_PREFIX), $(W_LIBDC_PREFIX) and $(W_RUST_FFI) ready"

# What came out, checked rather than assumed: objdump -f on an archive prints
# each member's format, and one line per archive is the whole question.
verify-windows:
	@for a in $(WINDOWS_ARCHIVES); do \
	  if [ -f "$$a" ]; then \
	    fmt=$$($(W_OBJDUMP) -f "$$a" 2>/dev/null | sed -n 's/.*file format //p' | sort -u | tr '\n' ' '); \
	    printf '%10s  %-42s %s\n' "$$(stat -c %s "$$a")" "$${a#$(W_OUT)/}" "$${fmt:-not an archive}"; \
	  else \
	    printf '%10s  %-42s %s\n' - "$${a#$(W_OUT)/}" missing; \
	  fi; \
	done
	@for d in $(W_OPUS_SRC) $(W_VPX_SRC); do \
	  printf '%10s  %-42s %s\n' - "$${d#$(W_OUT)/}" "$$([ -d $$d ] && echo 'sources unpacked' || echo missing)"; \
	done

# ---------------------------------------------------------------------------
# LibreSSL. Same tarball and the same switches as the native and Android
# builds; only the toolchain differs. No -fPIC: every PE object is position
# independent already and MinGW's gcc says so on every file if asked.
$(LIBRESSL_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://ftp.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
	echo "$(LIBRESSL_SHA256)  $@.part" | sha256sum -c --quiet -
	mv $@.part $@

libressl-win: $(W_SSL)

$(W_SSL) $(W_CRYPTO) $(W_TLS) &: $(LIBRESSL_TAR) $(wildcard $(TACKY_DIR)/patches/libressl-*.patch) | check-mingw
	rm -rf $(LIBRESSL_SRC)
	mkdir -p $(W_OUT)
	tar xzf $(LIBRESSL_TAR) -C $(W_OUT)
	for p in $(sort $(wildcard $(TACKY_DIR)/patches/libressl-*.patch)); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(W_OUT)/libressl-build -G Ninja $(W_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(W_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DBUILD_SHARED_LIBS=OFF \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(W_OUT)/libressl-build -j $(JOBS) install

# What every cmake that finds OpenSSL is told: FindOpenSSL's own cache
# variables, set outright, as build.mk's LIBRESSL_CMAKE_FLAGS do.
W_SSL_CMAKE := -DOPENSSL_ROOT_DIR=$(W_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
               -DOPENSSL_INCLUDE_DIR=$(W_PREFIX)/include \
               -DOPENSSL_CRYPTO_LIBRARY=$(W_CRYPTO) -DOPENSSL_SSL_LIBRARY=$(W_SSL)

# ---------------------------------------------------------------------------
# libomemo-c (the ratchet) and tacky-omemo over it, both against the LibreSSL
# above. tacky-omemo's cmake builds the protobuf-c runtime alongside.
#
# libomemo-c's signal_protocol.c includes "Windows.h" under _WIN32, the MSVC
# spelling; MinGW's header is windows.h and this is a case-sensitive
# filesystem. A one-line shim header in the build tree, first on the include
# path, forwards it -- the file is upstream's and not ours to edit.
W_SHIM := $(W_OUT)/shim

$(W_SHIM)/Windows.h:
	mkdir -p $(@D)
	echo '#include <windows.h>' > $@

omemo-win: $(W_OMEMO)

$(W_LIBOMEMO): $(W_CRYPTO) $(W_SHIM)/Windows.h
	@test -d $(LIBOMEMO_DIR) || { \
	  echo "error: $(LIBOMEMO_DIR) is missing; init libtacky's submodules recursively"; exit 1; }
	$(CMAKE) -S $(LIBOMEMO_DIR) -B $(W_OUT)/libomemo-c -G Ninja $(W_CMAKE) \
	    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    -DCMAKE_C_FLAGS="-I$(W_SHIM) -I$(abspath $(OMEMO_DIR)/third_party/protobuf-c-runtime)" \
	    $(W_SSL_CMAKE)
	$(NINJA) -C $(W_OUT)/libomemo-c -j $(JOBS)

# The two library targets by name, not `all`: tacky-omemo's CMakeLists also
# builds its test executables unconditionally, and those link libcrypto.a
# without the -lbcrypt its getentropy needs on Windows -- and could not be run
# here if they did link. The archives are all the merge wants.
# The library's own sources are prerequisites too: without them a change
# in tacky-omemo never rebuilt this archive, and the 0.13.0-alpha1 Windows
# link failed on a binding compiled against newer headers than the library
# it was merged with (docs/ROBOTS.md §10.113).
$(W_OMEMO) $(W_PROTOBUF) &: $(W_LIBOMEMO) $(W_CRYPTO) $(OMEMO_DIR)/CMakeLists.txt \
    $(wildcard $(OMEMO_DIR)/src/*.c $(OMEMO_DIR)/src/*.h) $(OMEMO_DIR)/include/tacky_omemo.h
	$(CMAKE) -S $(OMEMO_DIR) -B $(W_OUT)/omemo -G Ninja $(W_CMAKE) \
	    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    $(W_SSL_CMAKE) \
	    -DLIBOMEMO_C_ARCHIVE=$(W_LIBOMEMO)
	$(NINJA) -C $(W_OUT)/omemo -j $(JOBS) tacky-omemo protobuf-c-runtime

# ---------------------------------------------------------------------------
# The Rust FFI archive: tacky-core, the C ABI over the keyring and the session
# (libtacky_core.a). The linker, the C compiler and the ar are named per
# target the way cargo and the `cc` crate expect; aws-lc-sys (rustls's
# backend) builds aws-lc through cmake with the same CC and nasm from the
# image. Nothing here reads the LibreSSL above: the session's TLS is rustls
# and the keyring is pure Rust. Until 2026-09-29 the storage crate compiled
# SQLCipher's amalgamation and the tree's provider inside this build
# (OPENSSL_* for libsqlite3-sys, LIBSQLITE3_FLAGS for the provider); the
# store is the sqlite3 Tcl package now, built by the Makefile's win-lib from
# the shared amalgamation (SQLCIPHER_BUILD above), so those went.
#
# `release`, as on Android: a debug Argon2 is ~20x slower.
#
# The default feature set (net, pipe): the session over the threaded runner.
# The `net` feature -- the blocking transport thread the desktop clients run
# the session on -- was written to Unix (eventfd + poll) and did not compile
# for this target until the runner's wakeup and wait moved into
# tacky-xmpp/src/wakeup.rs with a Windows form: a loopback socket
# pair and WSAPoll from windows-sys, the crate the lockfile already carried
# for rustls-native-certs. The recipe checks the result defines
# `tacky_core_open` -- the core's module exists only under `net` or
# `browser`; the keyring, XML and crypto entry points survive a build with
# neither -- so a regression to a session-less archive fails the build here
# instead of at the app's first link. Override W_RUST_FEATURES for a reduced
# archive on purpose (e.g. `--no-default-features`); the symbol check then
# reports the session missing.
W_RUST_FEATURES ?=

W_CARGO_ENV := \
  CARGO_TARGET_DIR=$(W_CARGO_TARGET_DIR) \
  CARGO_HOME=$(W_CARGO_HOME) \
  CARGO_TARGET_$(shell echo $(RUST_TRIPLE) | tr 'a-z-' 'A-Z_')_LINKER=$(W_CC) \
  CC_$(subst -,_,$(RUST_TRIPLE))=$(W_CC) \
  CXX_$(subst -,_,$(RUST_TRIPLE))=$(W_CXX) \
  AR_$(subst -,_,$(RUST_TRIPLE))=$(W_AR)

CARGO ?= cargo
# Cargo.lock is the pin (deps.mk says why); CARGO_LOCKED= to re-resolve on purpose.
CARGO_LOCKED ?= --locked

# Every Rust source in the workspace, so a change anywhere in the three crates
# this archive rolls up (tacky-core, tacky-keyring, tacky-xmpp) re-runs cargo
# (android.mk explains the failure mode without them: an archive that
# quietly keeps what it held).
W_RUST_SRCS := $(shell find $(TACKY_DIR)/tacky-core $(TACKY_DIR)/tacky-keyring \
                   $(TACKY_DIR)/tacky-xmpp -name '*.rs' -o -name 'Cargo.toml' 2>/dev/null) \
               $(CARGO_MANIFEST) $(TACKY_DIR)/Cargo.lock

define check-rust-target
	@$(CARGO) --version >/dev/null
	@rustup target list --installed 2>/dev/null | grep -qx '$(RUST_TRIPLE)' || { \
	  echo "windows.mk: rust has no $(RUST_TRIPLE) target."; \
	  echo "  rustup target add $(RUST_TRIPLE)"; \
	  echo "  (docker/windows.Dockerfile installs it; rebuild it if this is that image)"; \
	  exit 1; }
endef

rust-ffi-win: $(W_RUST_FFI)

$(W_RUST_FFI): $(W_RUST_SRCS) | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) --manifest-path $(CARGO_MANIFEST) \
	    $(if $(filter release,$(W_RUST_PROFILE)),--release,) \
	    --target $(RUST_TRIPLE) -p tacky-core $(W_RUST_FEATURES)
	@$(W_NM) --defined-only $@ 2>/dev/null | grep -q ' T tacky_core_open$$' || { \
	  echo "windows.mk: $@ does not define tacky_core_open: the session (tacky-core's"; \
	  echo "  net feature) is missing from the archive. W_RUST_FEATURES=$(W_RUST_FEATURES)"; \
	  exit 1; }

# ---------------------------------------------------------------------------
# libdatachannel as static archives, with its vendored libjuice, libsrtp2 and
# libusrsctp, over the LibreSSL above -- build.mk's `libdatachannel-static`
# switch list with the MinGW toolchain instead of the host's. The system
# libraries the archives will want (ws2_32, bcrypt, iphlpapi, and winpthread
# from mingw64-winpthreads-static) are the final link's business, which is
# `win-lib`'s; an archive records no such thing.
#
# CMAKE_POLICY_VERSION_MINIMUM in the environment rather than -D, as build.mk
# does: the libdatachannel submodules are configured as ExternalProject
# sub-builds where a -D flag would not reach, and CMake 4 refuses their
# cmake_minimum_required otherwise.
#
# ENABLE_WARNINGS_AS_ERRORS=OFF is for libsrtp, which defaults it ON and
# prints ntohl()'s result with %x: MinGW's ntohl returns u_long, a 32-bit
# `long unsigned int` that gcc's -Wformat still flags. A warning on the host
# too, an error only here.
libdatachannel-win: $(W_LIBDC_CONFIG)

$(W_LIBDC) $(W_JUICE) $(W_SRTP) $(W_USRSCTP): $(W_LIBDC_CONFIG)

# libdatachannel from a hard-linked copy of the submodule with
# patches/libdatachannel-*.patch applied, as deps.mk builds it (the stamp
# made only once every patch applied).
W_LIBDC_SRC := $(W_OUT)/libdatachannel-src
W_LIBDC_STAMP := $(W_LIBDC_SRC)/.tacky-patched
$(W_LIBDC_STAMP): $(LIBDC_SRC)/CMakeLists.txt $(wildcard $(TACKY_DIR)/patches/libdatachannel-*.patch)
	rm -rf $(W_LIBDC_SRC) $(W_LIBDC_BUILD)
	mkdir -p $(W_OUT)
	cp -al $(abspath $(LIBDC_SRC)) $(W_LIBDC_SRC)
	for p in $(sort $(wildcard $(TACKY_DIR)/patches/libdatachannel-*.patch)); do patch -p1 -s -d $(W_LIBDC_SRC) < $$p || exit 1; done
	touch $@

$(W_LIBDC_CONFIG): $(W_LIBDC_STAMP) $(W_SSL)
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
	CMAKE_POLICY_VERSION_MINIMUM=3.5 $(CMAKE) -S $(W_LIBDC_SRC) -B $(W_LIBDC_BUILD) -G Ninja $(W_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(W_LIBDC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(W_SSL_CMAKE) \
	    -DBUILD_SHARED_LIBS=OFF \
	    -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON \
	    -DENABLE_WARNINGS_AS_ERRORS=OFF -DBUILD_WITH_WARNINGS=OFF
	CMAKE_POLICY_VERSION_MINIMUM=3.5 $(NINJA) -C $(W_LIBDC_BUILD) -j $(JOBS) install
	@for a in $(W_LIBDC) $(W_JUICE) $(W_SRTP) $(W_USRSCTP); do \
	  test -f "$$a" || { echo "windows.mk: libdatachannel installed no $$a"; \
	    ls $(W_LIBDC_PREFIX)/lib; exit 1; }; done

# ---------------------------------------------------------------------------
# The codec sources, unpacked and checksummed, for the bindings phase: rtc-ma
# bundles opus and rtc-mv bundles libvpx from a source directory each
# (RTCMA_OPUS_SOURCE_DIR, RTCMV_LIBVPX_SOURCE_DIR), and compiles them with
# whatever toolchain the binding is built with -- so these are sources, not
# archives, and `win-lib` compiles them for MinGW. libvpx's x86 assembly wants
# nasm, which the image has; its configure takes --target=x86_64-win64-gcc.
codecs-win: $(W_OPUS_SRC)/CMakeLists.txt $(W_VPX_SRC)/configure

$(W_OPUS_SRC)/CMakeLists.txt: $(OPUS_TAR)
	@echo "$(OPUS_SHA256)  $(OPUS_TAR)" | sha256sum -c --quiet -
	rm -rf $(W_OPUS_SRC)
	mkdir -p $(W_OUT)
	tar xzf $(OPUS_TAR) -C $(W_OUT)
	@test -f $@ && touch $@

$(W_VPX_SRC)/configure: $(VPX_TAR)
	@echo "$(VPX_SHA256)  $(VPX_TAR)" | sha256sum -c --quiet -
	rm -rf $(W_VPX_SRC)
	mkdir -p $(W_OUT)
	tar xzf $(VPX_TAR) -C $(W_OUT)
	@test -f $@ && touch $@

# ---------------------------------------------------------------------------
# The archive itself: libtacky's win-lib, handed everything above under
# the names below -- one place for the paths, so docker/in-image-windows.sh
# names none of them. The check below dates from before that target existed
# (2026-09-22, docs/DEPLOY.md) and stays so a stale libtacky checkout fails
# here rather than with an opaque "No rule to make target".
#
# WIN_TCLSH, WIN_BUILD and WIN_DEPS_DIR are the three the script already
# passed to win-lib before this file existed and keep their meaning: the native
# tclsh tcl.mk runs as a build tool, the object tree (relative to the
# libtacky checkout, see the script), and the unpacked Tcl/tcllib sources.
# SQLCIPHER_BUILD and TCLSH9 are for the sqlite3 package's amalgamation (see
# SQLCIPHER_BUILD above): the same host tclsh generates it.
# ac_cv_path_tclsh is tcllib's autoconf cache answer: tcl.mk runs its
# configure with no --with-tclsh, and it searches <prefix>/bin first, where
# the pass has just installed the MinGW tclsh9.0 it cannot run, and then
# installs every module flat under lib/ instead of lib/tcllib2.0, where the
# zipfs image looks (android.mk found it; the workspace's windows.mk wrapper
# set it until this file ran from a clone of its own).
WIN_TCLSH    ?= /usr/local/bin/tclsh9.0
WIN_BUILD    ?= _build/windows/tacky
WIN_DEPS_DIR ?= $(abspath $(TACKY_DIR)/_build/windows/deps-src)

libtacky-win: windows-deps
	@grep -q '^win-lib:' $(TACKY_DIR)/Makefile 2>/dev/null || { \
	  echo "windows.mk: $(TACKY_DIR)/Makefile has no win-lib target yet."; \
	  echo "  The dependencies are built ($(W_OUT)); merging them into"; \
	  echo "  dist/libtacky-win.a needs libtacky at or after 2026-09-22 (docs/DEPLOY.md)."; \
	  exit 1; }
	ac_cv_path_tclsh=$(WIN_TCLSH) $(MAKE) -C $(TACKY_DIR) win-lib \
	    WIN_TCLSH=$(WIN_TCLSH) \
	    WIN_BUILD=$(WIN_BUILD) \
	    WIN_DEPS_DIR=$(WIN_DEPS_DIR) \
	    WIN_PREFIX=$(W_PREFIX) \
	    WIN_RUST_FFI=$(W_RUST_FFI) \
	    WIN_OMEMO_A=$(W_OMEMO) \
	    WIN_LIBOMEMO_A=$(W_LIBOMEMO) \
	    WIN_PROTOBUF_A=$(W_PROTOBUF) \
	    WIN_LIBDC_PREFIX=$(W_LIBDC_PREFIX) \
	    WIN_OPUS_SRC=$(W_OPUS_SRC) \
	    WIN_VPX_SRC=$(W_VPX_SRC) \
	    WIN_VPX_TARGET=x86_64-win64-gcc \
	    SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) \
	    TCLSH9=$(WIN_TCLSH)

clean-windows:
	rm -rf $(WIN_OUT)

# The opus and libvpx tarballs: deps.mk's pins and checksums, one copy (its
# media-sources fetches into MEDIA_DL; a caller moving OPUS_TAR/VPX_TAR
# names MEDIA_DL alike, as docker/in-image-windows.sh does). Until
# 2026-09-30 this file carried a second, duplicate fetch rule for each,
# which make overrode with this one and warned about on every run.
$(OPUS_TAR) $(VPX_TAR):
	$(MAKE) -C $(TACKY_DIR) media-sources
