# platforms/android.mk -- libtacky's Android arm64 archive: the dependencies
# cross-built for bionic, then the Makefile's android-lib merges them.
#
#   make -f platforms/android.mk libtacky-android    (in an image with the NDK)
#
# Moved here from the workspace's android.mk on 2026-09-29 (the backend is
# self-contained, ARCHITECTURE.md §9.2 there): every path is inside this
# repository, the build tree is _build/android/ (ANDROID_OUT moves it), and
# the workspace's android.mk now calls this file. The a/v inputs are
# tacky-media's; opus and libvpx are the checksummed tarballs deps.mk fetches
# (media-sources). Not run in this repository's own image, which has no NDK:
# the workspace's android image is where it has been verified.
#
# android.mk - the backend's dependencies, cross-built for Android arm64.
#
#   make -f android.mk android-deps     # every archive libtacky-android.a merges
#   make -f android.mk libtacky-android # those, then libtacky's android-lib
#
# Run it in the android toolchain image (docker/android.sh drives that);
# nothing here builds on a host without an NDK, and nothing here is meant to.
#
# WHY A FILE OF ITS OWN, rather than targets in build.mk. build.mk `export`s
# OPENSSL_ROOT_DIR, OPENSSL_LIB_DIR, PKG_CONFIG_PATH and friends at the top
# level, pointing at the *host* LibreSSL, because every native recipe wants
# them. A cross build has to point the same names somewhere else, and an
# exported variable is global to the makefile: the two cannot coexist without
# per-recipe overrides on every rule. A separate file inherits none of it, so
# each recipe below states its own environment and there is no chance of a
# host header reaching a bionic object.
#
# WHAT IS HERE: the same backend the desktop archive carries, calls included.
# LibreSSL, libomemo-c/tacky-omemo and the Rust FFI archive (tacky-core: the
# keyring and the session; the store itself is the sqlite3 Tcl package,
# SQLCipher over the LibreSSL built here, which the Makefile's android-lib
# compiles from the shared amalgamation -- see SQLCIPHER_BUILD below), and
# since 2026-09-22 the a/v stack's libraries as well: a static libdatachannel
# with its vendored libjuice, libsrtp2 and libusrsctp over the LibreSSL above,
# and the opus and libvpx sources unpacked from the pinned tarballs so that the
# rtc, rtcma and rtcmv bindings (built by libtacky's `android-av-libs`,
# against the bionic Tcl's headers) can bundle the codecs the way the host
# rules do. `package require rtc|rtcma|rtcmv` therefore resolves in the apk
# exactly as on the desktop, and the `rtc` media backend exists beside the
# libwebrtc one (webrtc.mk).
#
# THE CAMERA CAVEAT: rtc-mv has no Android camera backend (its CMakeLists'
# `elseif(ANDROID)` branch adds no capture source), so on the rtc backend a
# call from a phone is audio both ways and video *receive* only; rtc-ma's
# miniaudio dlopens AAudio/OpenSL ES at run time and needs nothing linked.
# Sending video from Android is the webrtc backend's job. The browser build
# (anotherim-web/worker) is still the reduced one without any of this.

ANDROID_API    ?= 30
ANDROID_ABI    ?= arm64-v8a
ANDROID_TRIPLE ?= aarch64-linux-android
ANDROID_NDK    ?= /opt/android-ndk-r29
JOBS           ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))

# Defined before every simply-expanded path (:=) below: they would otherwise
# see an empty root and land under /.
TACKY_DIR    ?= .
NDK_TC  := $(ANDROID_NDK)/toolchains/llvm/prebuilt/linux-x86_64
NDK_BIN := $(NDK_TC)/bin

# The API-versioned wrappers, by absolute path: the NDK's bin/ is deliberately
# kept off PATH in the image (it carries ld, clang and the llvm binutils, which
# would shadow the native and MinGW toolchains the common image provides).
A_CC     := $(NDK_BIN)/$(ANDROID_TRIPLE)$(ANDROID_API)-clang
A_CXX    := $(NDK_BIN)/$(ANDROID_TRIPLE)$(ANDROID_API)-clang++
A_AR     := $(NDK_BIN)/llvm-ar
A_RANLIB := $(NDK_BIN)/llvm-ranlib
A_STRIP  := $(NDK_BIN)/llvm-strip

CMAKE ?= cmake
NINJA ?= ninja

# The NDK's own toolchain file rather than a hand-rolled one: it is what sets
# the sysroot, the ABI flags and the find_* roots that every dependency's cmake
# then resolves against.
A_CMAKE := -DCMAKE_TOOLCHAIN_FILE=$(ANDROID_NDK)/build/cmake/android.toolchain.cmake \
           -DANDROID_ABI=$(ANDROID_ABI) \
           -DANDROID_PLATFORM=android-$(ANDROID_API) \
           -DCMAKE_BUILD_TYPE=Release

# Everything lands under one tree, host-owned so the container (which runs as
# the invoking user) leaves nothing root-owned behind.
ANDROID_OUT ?= $(TACKY_DIR)/_build/android/deps
A_OUT       := $(abspath $(ANDROID_OUT))
A_PREFIX    := $(A_OUT)/prefix

# ---------------------------------------------------------------------------
# The sources, shared with the native build: the same checkouts and the same
# pinned tarballs, so a cross build cannot drift from what the tree tests.
# The floor is under libtacky since 2026-09-24 (ROBOTS.md §10.103): the
# C library, the Tcl extensions and the Cargo workspace are its submodules.
OMEMO_DIR    := $(TACKY_DIR)/tacky-omemo
LIBOMEMO_DIR := $(OMEMO_DIR)/third_party/libomemo-c
CARGO_MANIFEST := $(TACKY_DIR)/Cargo.toml

LIBRESSL_VER    ?= 4.3.2
LIBRESSL_SHA256 ?= edf01aee24c65d69e6a9efcb9d44bcda682ff9d4f3bbbd95e794e1dfa90847b5
# The native build downloads it here; reuse that copy rather than fetching a
# second one, and fall back to fetching when only the cross build has ever run.
LIBRESSL_TAR := $(abspath $(TACKY_DIR)/_build/libressl)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SRC := $(A_OUT)/libressl-$(LIBRESSL_VER)

# SQLCipher, the source of the sqlite3 Tcl package (deps.mk: SQLCIPHER_VER,
# `sqlcipher-sources`; LOCALSTORE.md §2). Not built here: the Makefile's
# android-lib compiles the amalgamation, its tclsqlite.c and the tree's
# LibreSSL provider with the NDK clang against $(A_PREFIX)'s headers
# (libsqlite3tcl.a in its cross tree). The amalgamation itself is generated
# C, platform-neutral, so the cross build shares the one deps.mk generates at
# its default location -- the way the LibreSSL tarball above is shared --
# rather than unpacking and configuring a second SQLCipher tree; the sub-make
# generates it there when it is missing. That rule runs SQLCipher's configure
# with a tclsh that runs on the build machine, so TCLSH9 is passed down as
# well, named by absolute path: the recursive make's PATH starts with the
# NDK's bin/, and the image's tclsh9.0 is the one wanted.
SQLCIPHER_BUILD ?= $(abspath $(TACKY_DIR)/_build/sqlcipher)
HOST_TCLSH      ?= $(shell command -v tclsh9.0 || echo tclsh9.0)

A_SSL      := $(A_PREFIX)/lib/libssl.a
A_CRYPTO   := $(A_PREFIX)/lib/libcrypto.a
A_LIBOMEMO := $(A_OUT)/libomemo-c/src/libomemo-c.a
A_OMEMO    := $(A_OUT)/omemo/libtacky-omemo.a
A_PROTOBUF := $(A_OUT)/omemo/libprotobuf-c-runtime.a

# The Rust staticlib. Its own target dir, so the native and cross builds never
# share one lock or one set of build-script outputs.
A_CARGO_TARGET_DIR ?= $(A_OUT)/target
A_RUST_PROFILE     ?= release
A_RUST_FFI := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/$(A_RUST_PROFILE)/libtacky_core.a

# The a/v stack's libraries. libdatachannel and its vendored deps are cmake
# projects and cross-build here; opus and libvpx are only *unpacked* here, from
# the tarballs build.mk pins (same files, same checksums), because the bindings'
# own bundle steps compile them (rtc-ma's opus_external, rtc-mv's vpx_external)
# and those want a source tree, not an install.
MEDIA_DIR    := $(TACKY_DIR)/tacky-media
RTC_TP       := $(MEDIA_DIR)/third_party
LIBDC_SRC    := $(RTC_TP)/libdatachannel
OPUS_VER     := 1.6.1
OPUS_TAR     := $(abspath $(TACKY_DIR)/_build/dl)/opus-$(OPUS_VER).tar.gz
OPUS_SHA256  := 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
VPX_VER      := 1.15.2
VPX_TAR      := $(abspath $(TACKY_DIR)/_build/dl)/libvpx-$(VPX_VER).tar.gz
VPX_SHA256   := 26fcd3db88045dee380e581862a6ef106f49b74b6396ee95c2993a260b4636aa

A_LIBDC_PREFIX := $(A_OUT)/libdatachannel/prefix
A_LIBDC_CONFIG := $(A_LIBDC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
A_LIBDC_LIBS   := $(A_LIBDC_PREFIX)/lib/libdatachannel.a $(A_LIBDC_PREFIX)/lib/libjuice.a \
                  $(A_LIBDC_PREFIX)/lib/libsrtp2.a $(A_LIBDC_PREFIX)/lib/libusrsctp.a
A_OPUS_SRC     := $(A_OUT)/opus-$(OPUS_VER)
A_VPX_SRC      := $(A_OUT)/libvpx-$(VPX_VER)

ANDROID_ARCHIVES := $(A_SSL) $(A_CRYPTO) $(A_LIBOMEMO) $(A_OMEMO) \
                    $(A_PROTOBUF) $(A_RUST_FFI) $(A_LIBDC_LIBS)
ANDROID_AV_SRCS  := $(A_OPUS_SRC)/CMakeLists.txt $(A_VPX_SRC)/configure

.PHONY: help android-deps libtacky-android clean-android check-ndk
.DEFAULT_GOAL := help

help:
	@echo "android.mk - the backend cross-built for Android $(ANDROID_ABI), API $(ANDROID_API)"
	@echo
	@echo "  android-deps       LibreSSL, tacky-omemo, the Rust archive,"
	@echo "                     a static libdatachannel and the opus/libvpx sources"
	@echo "  libtacky-android   those, then ANDROID_LIB_OUT/libtacky-android.a (dist/ by default)"
	@echo "  clean-android      drop $(ANDROID_OUT)"
	@echo
	@echo "Run it in the android image: docker/run.sh android make -f android.mk ..."

check-ndk:
	@test -x "$(A_CC)" || { \
	  echo "android.mk: no NDK compiler at $(A_CC)"; \
	  echo "  \$$ANDROID_NDK is $(ANDROID_NDK); the android image sets it."; \
	  echo "  Run this inside that image: docker/run.sh android make -f android.mk ..."; \
	  exit 1; }

android-deps: check-ndk $(ANDROID_ARCHIVES) $(ANDROID_AV_SRCS)
	@echo "android-deps: $(A_PREFIX), $(A_RUST_FFI) and $(A_LIBDC_PREFIX) ready"

# ---------------------------------------------------------------------------
# LibreSSL. Same tarball and the same switches as the native build; only the
# toolchain file differs.
$(LIBRESSL_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://ftp.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
	echo "$(LIBRESSL_SHA256)  $@.part" | sha256sum -c --quiet -
	mv $@.part $@

$(A_SSL) $(A_CRYPTO) &: $(LIBRESSL_TAR) $(wildcard $(TACKY_DIR)/patches/libressl-*.patch) | check-ndk
	rm -rf $(LIBRESSL_SRC)
	mkdir -p $(A_OUT)
	tar xzf $(LIBRESSL_TAR) -C $(A_OUT)
	for p in $(sort $(wildcard $(TACKY_DIR)/patches/libressl-*.patch)); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(A_OUT)/libressl-build -G Ninja $(A_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(A_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(A_OUT)/libressl-build -j $(JOBS) install

# ---------------------------------------------------------------------------
# libomemo-c (the ratchet) and tacky-omemo over it, both against the LibreSSL
# above. tacky-omemo's cmake builds the protobuf-c runtime alongside.
$(A_LIBOMEMO): $(A_CRYPTO)
	@test -d $(LIBOMEMO_DIR) || { \
	  echo "error: $(LIBOMEMO_DIR) is missing; init libtacky's submodules recursively"; exit 1; }
	$(CMAKE) -S $(LIBOMEMO_DIR) -B $(A_OUT)/libomemo-c -G Ninja $(A_CMAKE) \
	    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    -DCMAKE_C_FLAGS="-I$(abspath $(OMEMO_DIR)/third_party/protobuf-c-runtime)" \
	    -DOPENSSL_ROOT_DIR=$(A_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
	    -DOPENSSL_INCLUDE_DIR=$(A_PREFIX)/include \
	    -DOPENSSL_CRYPTO_LIBRARY=$(A_CRYPTO) -DOPENSSL_SSL_LIBRARY=$(A_SSL)
	$(NINJA) -C $(A_OUT)/libomemo-c -j $(JOBS)

# The library's own sources are prerequisites too: without them a change
# in tacky-omemo never rebuilt this archive, and the 0.13.0-alpha1 Windows
# link failed on a binding compiled against newer headers than the library
# it was merged with (docs/ROBOTS.md §10.113).
$(A_OMEMO) $(A_PROTOBUF) &: $(A_LIBOMEMO) $(A_CRYPTO) $(OMEMO_DIR)/CMakeLists.txt \
    $(wildcard $(OMEMO_DIR)/src/*.c $(OMEMO_DIR)/src/*.h) $(OMEMO_DIR)/include/tacky_omemo.h
	$(CMAKE) -S $(OMEMO_DIR) -B $(A_OUT)/omemo -G Ninja $(A_CMAKE) \
	    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    -DOPENSSL_ROOT_DIR=$(A_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
	    -DOPENSSL_INCLUDE_DIR=$(A_PREFIX)/include \
	    -DOPENSSL_CRYPTO_LIBRARY=$(A_CRYPTO) -DOPENSSL_SSL_LIBRARY=$(A_SSL) \
	    -DLIBOMEMO_C_ARCHIVE=$(A_LIBOMEMO)
	$(NINJA) -C $(A_OUT)/omemo -j $(JOBS)

# ---------------------------------------------------------------------------
# libdatachannel, static, with its vendored libjuice, libsrtp2 and libusrsctp:
# build.mk's `libdatachannel-static` switch for switch, over the LibreSSL above
# and under the NDK toolchain file. Position-independent because it ends up in
# libtackyjni.so. FindOpenSSL's cache variables are set outright rather than
# searched for: the toolchain file confines find_library to the sysroot, where
# there is no LibreSSL. find-openssl.cmake runs find_package(OpenSSL) after
# every project() call, as the host's binding builds have it, so the export
# that names OpenSSL::SSL resolves in every sub-project too.
# libdatachannel from a hard-linked copy of the submodule with
# patches/libdatachannel-*.patch applied, as deps.mk builds it (the stamp
# made only once every patch applied).
A_LIBDC_SRC := $(A_OUT)/libdatachannel-src
A_LIBDC_STAMP := $(A_LIBDC_SRC)/.tacky-patched
$(A_LIBDC_STAMP): $(LIBDC_SRC)/CMakeLists.txt $(wildcard $(TACKY_DIR)/patches/libdatachannel-*.patch)
	rm -rf $(A_LIBDC_SRC) $(A_OUT)/libdatachannel/build
	mkdir -p $(A_OUT)
	cp -al $(abspath $(LIBDC_SRC)) $(A_LIBDC_SRC)
	for p in $(sort $(wildcard $(TACKY_DIR)/patches/libdatachannel-*.patch)); do patch -p1 -s -d $(A_LIBDC_SRC) < $$p || exit 1; done
	touch $@

$(A_LIBDC_LIBS) &: $(A_LIBDC_STAMP) $(A_SSL) $(A_CRYPTO)
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
	CMAKE_POLICY_VERSION_MINIMUM=3.5 \
	$(CMAKE) -S $(A_LIBDC_SRC) -B $(A_OUT)/libdatachannel/build -G Ninja $(A_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(A_LIBDC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DCMAKE_PROJECT_INCLUDE=$(abspath $(MEDIA_DIR)/find-openssl.cmake) \
	    -DOPENSSL_ROOT_DIR=$(A_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
	    -DOPENSSL_INCLUDE_DIR=$(A_PREFIX)/include \
	    -DOPENSSL_CRYPTO_LIBRARY=$(A_CRYPTO) -DOPENSSL_SSL_LIBRARY=$(A_SSL) \
	    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON
	CMAKE_POLICY_VERSION_MINIMUM=3.5 \
	$(NINJA) -C $(A_OUT)/libdatachannel/build -j $(JOBS) install

# opus and libvpx sources, checksummed and unpacked. The bindings compile them.
$(A_OPUS_SRC)/CMakeLists.txt: $(OPUS_TAR)
	@echo "$(OPUS_SHA256)  $(OPUS_TAR)" | sha256sum -c --quiet -
	rm -rf $(A_OPUS_SRC)
	mkdir -p $(A_OUT)
	tar xzf $(OPUS_TAR) -C $(A_OUT)
	touch $@

$(A_VPX_SRC)/configure: $(VPX_TAR)
	@echo "$(VPX_SHA256)  $(VPX_TAR)" | sha256sum -c --quiet -
	rm -rf $(A_VPX_SRC)
	mkdir -p $(A_OUT)
	tar xzf $(VPX_TAR) -C $(A_OUT)
	touch $@

$(OPUS_TAR) $(VPX_TAR):
	@echo "error: $@ is missing; build.mk says where to fetch it and its checksum"; exit 1

# ---------------------------------------------------------------------------
# The Rust FFI archive: tacky-core, the C ABI over the keyring and the session
# (libtacky_core.a). The linker and the ar are named per target the way cargo
# expects, and the C compiler for the `cc` crate (aws-lc-sys, rustls's
# backend, builds its C through it). Nothing here reads the LibreSSL above:
# the session's TLS is rustls and the keyring is pure Rust. Until 2026-09-29
# the storage crate compiled SQLCipher's amalgamation inside this build
# (OPENSSL_* for libsqlite3-sys, LIBSQLITE3_FLAGS for the provider); the
# store is the sqlite3 Tcl package now, built by the Makefile's android-lib
# from the shared amalgamation (SQLCIPHER_BUILD above), so those went.
#
# --crate-type staticlib is already what the crate declares; a plain build is
# enough. `release` rather than debug: a debug Argon2 is ~20x slower, which on
# a phone is the difference between an unlock and a hang.
A_CARGO_ENV := \
  CARGO_TARGET_DIR=$(A_CARGO_TARGET_DIR) \
  CARGO_TARGET_$(shell echo $(ANDROID_TRIPLE) | tr 'a-z-' 'A-Z_')_LINKER=$(A_CC) \
  CC_$(ANDROID_TRIPLE)=$(A_CC) \
  CXX_$(ANDROID_TRIPLE)=$(A_CXX) \
  AR_$(ANDROID_TRIPLE)=$(A_AR)

CARGO ?= cargo
# Cargo.lock is the pin (deps.mk says why); CARGO_LOCKED= to re-resolve on purpose.
CARGO_LOCKED ?= --locked

# Every Rust source in the workspace, so a change anywhere in the three crates
# this archive rolls up (tacky-core, tacky-keyring, tacky-xmpp) re-runs cargo.
# Without them the rule has no prerequisite that changes, and make skips
# cargo entirely after a source change -- the archive then links with
# whatever it held, and the first symptom is an undefined symbol from a
# module that was added upstream.
A_RUST_SRCS := $(shell find $(TACKY_DIR)/tacky-core $(TACKY_DIR)/tacky-keyring \
                   $(TACKY_DIR)/tacky-xmpp -name '*.rs' -o -name 'Cargo.toml' 2>/dev/null) \
               $(CARGO_MANIFEST) $(TACKY_DIR)/Cargo.lock

$(A_RUST_FFI): $(A_RUST_SRCS)
	@$(CARGO) --version >/dev/null
	@rustup target list --installed 2>/dev/null | grep -qx '$(ANDROID_TRIPLE)' || { \
	  echo "android.mk: rust has no $(ANDROID_TRIPLE) target."; \
	  echo "  rustup target add $(ANDROID_TRIPLE)"; \
	  echo "  (the android image installs it; rebuild it if this is that image)"; \
	  exit 1; }
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) --manifest-path $(CARGO_MANIFEST) \
	    $(if $(filter release,$(A_RUST_PROFILE)),--release,) \
	    --target $(ANDROID_TRIPLE) -p tacky-core

# ---------------------------------------------------------------------------
# The archive itself: libtacky's android-lib, handed everything above.
# ANDROID_DOCKER=0 because we are already inside the image that carries the NDK.
# PATH carries the NDK's toolchain directory for this recipe only. tcl.mk's
# Android target invokes the API-versioned wrappers by bare name
# (aarch64-linux-android30-clang), so they have to be findable -- but that same
# directory also holds ld, clang and the llvm binutils, which would shadow the
# native and MinGW toolchains the image inherits from the common one. Confining
# it to the recursive make keeps it where it is wanted; every recipe above names
# its compiler by absolute path and is unaffected either way.
# Where the archive lands: dist/ in the checkout by default, elsewhere for a
# host that builds the nested checkout read-only (the iOS slices do the same).
ANDROID_LIB_OUT ?= $(abspath $(TACKY_DIR)/dist)

libtacky-android: android-deps
	PATH="$(NDK_BIN):$$PATH" $(MAKE) -C $(TACKY_DIR) android-lib \
	    ANDROID_DOCKER=0 ANDROID_LIB_OUT=$(ANDROID_LIB_OUT) \
	    ANDROID_API=$(ANDROID_API) \
	    ANDROID_NDK=$(ANDROID_NDK) \
	    ANDROID_PREFIX=$(A_PREFIX) \
	    ANDROID_RUST_FFI=$(A_RUST_FFI) \
	    ANDROID_OMEMO_A=$(A_OMEMO) \
	    ANDROID_LIBOMEMO_A=$(A_LIBOMEMO) \
	    ANDROID_PROTOBUF_A=$(A_PROTOBUF) \
	    ANDROID_LIBDC_PREFIX=$(A_LIBDC_PREFIX) \
	    ANDROID_OPUS_SRC=$(A_OPUS_SRC) \
	    ANDROID_VPX_SRC=$(A_VPX_SRC) \
	    SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) \
	    TCLSH9=$(HOST_TCLSH) \
	    $(if $(ANDROID_BUILD),ANDROID_BUILD=$(ANDROID_BUILD),)

# ---------------------------------------------------------------------------
# No OpenSSL for Qt in the apk any more (TRANSFER.md §8, 2026-09-27). From
# 0.16.0 to 0.16.2 the client moved tacky's bytes over QNetworkAccessManager
# and fetched KDAB's prebuilt libssl_3/libcrypto_3 pair here for Qt's
# qopensslbackend to dlopen. Tacky moves its own bytes now, over the TLS it
# carries for the account's connection, and the client makes no https request
# of its own, so the archive's crypto (the LibreSSL above) is the only one in
# the apk.

clean-android:
	rm -rf $(ANDROID_OUT)

# The opus and libvpx tarballs: deps.mk's pins and checksums, one copy.
$(OPUS_TAR) $(VPX_TAR):
	$(MAKE) -C $(TACKY_DIR) media-sources
