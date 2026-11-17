# platforms/android.mk -- libtacky's Android arm64 archive: the dependencies
# cross-built for bionic, then the Makefile's android-lib merges them.
#
#   make -f platforms/android.mk libtacky-android    (in an image with the NDK)
#
# Moved here from the workspace's android.mk on 2026-09-29 (the backend is
# self-contained): every path is inside this
# repository, the build tree is _build/android/ (ANDROID_OUT moves it), and
# the workspace's android.mk now calls this file. Not run in this
# repository's own image, which has no NDK: the workspace's android image is
# where it has been verified.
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
# WHAT IS HERE: the same backend the desktop archive carries. LibreSSL, the
# Rust FFI archive (tacky-core: the keyring and the stream core), tacky-crypto's
# (what the tacky::crypto package and SQLCipher's provider call) and the OMEMO
# ratchet's (tacky-omemo with its own tacky-crypto), Olm and Megolm's
# (tacky-olm, over vodozemac), and OTR's and MTProto's (tacky-otr and
# tacky-mtproto, each with its own tacky-crypto). The store itself is the
# sqlite3 Tcl package, which the Makefile's android-lib compiles from the
# shared amalgamation (see SQLCIPHER_BUILD below).
#
# MEDIA: Android is webrtc-only, like iOS (platforms/ios.mk), since
# 2026-10-05 (the user: "when the webrtc is available (android, ios, windows
# etc) we use webrtc"): libtackymedia_webrtc for Android (the Makefile's
# webrtc-android), which the apk carries in its jniLibs, under
# `-media-backend webrtc`. Since 2026-10-10 the archive carries its binding,
# tacky::media::rtc (ext/media compiled with -DTACKYMEDIA_NO_LINKED, as the
# desktop webrtc build's is: no implementation linked in, the library opened
# by name, which the dynamic linker finds in the apk), and the shim calls its
# Init (no -DTACKY_WITHOUT_AV; the Makefile's android-lib). The binding is
# plain C over libdl, so nothing of the media stack is cross-built here.
# Until then the archive carried no media natives and a host naming webrtc
# could not boot; the app's own org.webrtc under the `host` backend
# (tacky/media/media_host.tcl) stays possible. From 2026-09-22 until
# 2026-10-05 this file also
# cross-built a static libdatachannel with libjuice, libsrtp2 and libusrsctp
# and unpacked Opus and libvpx for the rtc, rtcma and rtcmv bindings; that
# stack is tacky-media's now and none of it is built for Android.
# The browser build (anotherim-js/worker) has no native media either.

ANDROID_API    ?= 30
ANDROID_ABI    ?= arm64-v8a
ANDROID_TRIPLE ?= aarch64-linux-android
ANDROID_NDK    ?= /opt/android-ndk-r29
JOBS           ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))

# Defined before every simply-expanded path (:=) below: they would otherwise
# see an empty root and land under /.
TACKY_DIR    ?= .
# The protocols the archive carries (WITH_OMEMO and the rest).
include $(dir $(lastword $(MAKEFILE_LIST)))../protocols.mk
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
# The floor is under libtacky since 2026-09-24: the
# C library, the Tcl extensions and the Rust crates are its submodules. No
# crate is a Cargo workspace member since 2026-10-07: each stands alone with
# its own Cargo.lock (deps.mk says why), so this names tacky-core's own manifest.
CARGO_MANIFEST := $(TACKY_DIR)/tacky-core/Cargo.toml
TACKY_OMEMO_DIR    := $(TACKY_DIR)/tacky-omemo
TACKY_OLM_DIR      := $(TACKY_DIR)/tacky-olm
TACKY_OTR_DIR      := $(TACKY_DIR)/tacky-otr
TACKY_MTPROTO_DIR  := $(TACKY_DIR)/tacky-mtproto
TACKY_MATRIXRTC_DIR := $(TACKY_DIR)/tacky-matrixrtc
TACKY_MLS_DIR      := $(TACKY_DIR)/tacky-mls

LIBRESSL_VER    ?= 4.4.0
LIBRESSL_SHA256 ?= 7d02522ad5070b9adb32eb253ecabce181184a3750cf65abac0675ee908687c1
# The native build downloads it here; reuse that copy rather than fetching a
# second one, and fall back to fetching when only the cross build has ever run.
LIBRESSL_TAR := $(abspath $(TACKY_DIR)/_build/libressl)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SRC := $(A_OUT)/libressl-$(LIBRESSL_VER)

# SQLCipher, the source of the sqlite3 Tcl package (deps.mk: SQLCIPHER_VER,
# `sqlcipher-sources`). Not built here: the Makefile's
# android-lib compiles the amalgamation, its tclsqlite.c and the tree's
# tacky-crypto provider with the NDK clang (libsqlite3tcl.a in its cross
# tree). The amalgamation itself is generated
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

# The Rust staticlib. Its own target dir, so the native and cross builds never
# share one lock or one set of build-script outputs.
A_CARGO_TARGET_DIR ?= $(A_OUT)/target
A_RUST_PROFILE     ?= release
A_RUST_FFI := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/$(A_RUST_PROFILE)/libtacky_core.a
# tacky-crypto, always release (deps.mk says why).
A_TACKY_CRYPTO := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_crypto.a
# The OMEMO ratchet (with tacky-crypto), a workspace of its own (its
# Cargo.toml says why), always release; the same target tree as the two
# above, since it is one CARGO_TARGET_DIR now, not a tree of its own.
A_OMEMO_TARGET_DIR ?= $(A_CARGO_TARGET_DIR)
A_OMEMO := $(A_OMEMO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_omemo.a
# Olm and Megolm (tacky-olm, over vodozemac), a workspace of its own too,
# always release, in the same target tree.
A_OLM := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_olm.a
# OTR and MTProto (tacky-otr, tacky-mtproto, each with tacky-crypto),
# workspaces of their own, always release, in the same target tree.
A_OTR := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_otr.a
A_MTPROTO := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_mtproto.a
# MatrixRTC's media side (tacky-matrixrtc, over tacky-crypto), the same way.
A_MATRIXRTC := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_matrixrtc.a
# MLS for rooms (tacky-mls, over OpenMLS and RustCrypto, pure Rust), only
# with WITH_MLS=1 (protocols.mk), the same way.
A_MLS := $(A_CARGO_TARGET_DIR)/$(ANDROID_TRIPLE)/release/libtacky_mls.a

# A protocol's crate only when the build carries it (protocols.mk).
ANDROID_ARCHIVES := $(A_SSL) $(A_CRYPTO) $(A_RUST_FFI) $(A_TACKY_CRYPTO) \
                    $(foreach p,$(PROTOCOLS),$(A_$(call proto-upper,$(p))))

.PHONY: help android-deps libtacky-android clean-android check-ndk
.DEFAULT_GOAL := help

help:
	@echo "android.mk - the backend cross-built for Android $(ANDROID_ABI), API $(ANDROID_API)"
	@echo
	@echo "  android-deps       LibreSSL and the Rust archives"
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

android-deps: check-ndk $(ANDROID_ARCHIVES)
	@echo "android-deps: $(A_PREFIX) and $(A_RUST_FFI) ready"

# ---------------------------------------------------------------------------
# LibreSSL. Same tarball and the same switches as the native build; only the
# toolchain file differs.
$(LIBRESSL_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
	echo "$(LIBRESSL_SHA256)  $@.part" | sha256sum -c --quiet -
	mv $@.part $@

$(A_SSL) $(A_CRYPTO) &: $(LIBRESSL_TAR) $(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch) | check-ndk
	rm -rf $(LIBRESSL_SRC) $(A_OUT)/libressl-build
	mkdir -p $(A_OUT)
	tar xzf $(LIBRESSL_TAR) -C $(A_OUT)
	for p in $(sort $(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch)); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(A_OUT)/libressl-build -G Ninja $(A_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(A_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(A_OUT)/libressl-build -j $(JOBS) install

# ---------------------------------------------------------------------------
# The Rust FFI archive: tacky-core, the C ABI over the keyring and the stream
# core (libtacky_core.a). The linker and the ar are named per target the way cargo
# expects, and the C compiler for the `cc` crate (aws-lc-sys, rustls's
# backend, builds its C through it). Nothing here reads the LibreSSL above:
# the stream's TLS is rustls and the keyring is pure Rust. Until 2026-09-29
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

# Every Rust source either crate has, so a change anywhere in the two
# crates this archive rolls up (tacky-core, tacky-keyring, the latter
# through the former's path dependency) re-runs cargo.
# Without them the rule has no prerequisite that changes, and make skips
# cargo entirely after a source change -- the archive then links with
# whatever it held, and the first symptom is an undefined symbol from a
# module that was added upstream.
A_RUST_SRCS := $(shell find $(TACKY_DIR)/tacky-core $(TACKY_DIR)/tacky-keyring \
                   -name '*.rs' -o -name 'Cargo.toml' 2>/dev/null) \
               $(CARGO_MANIFEST) $(TACKY_DIR)/tacky-core/Cargo.lock

$(A_RUST_FFI): $(A_RUST_SRCS)
	@$(CARGO) --version >/dev/null
	@rustup target list --installed 2>/dev/null | grep -qx '$(ANDROID_TRIPLE)' || { \
	  echo "android.mk: rust has no $(ANDROID_TRIPLE) target."; \
	  echo "  rustup target add $(ANDROID_TRIPLE)"; \
	  echo "  (the android image installs it; rebuild it if this is that image)"; \
	  exit 1; }
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) --manifest-path $(CARGO_MANIFEST) \
	    $(if $(filter release,$(A_RUST_PROFILE)),--release,) \
	    --target $(ANDROID_TRIPLE)

# tacky-crypto: a workspace of its own (tacky-crypto/Cargo.toml), so
# its manifest is named; pure Rust, so nothing but the linker is needed.
A_TACKY_CRYPTO_DIR := $(TACKY_DIR)/tacky-crypto
$(A_TACKY_CRYPTO): $(wildcard $(A_TACKY_CRYPTO_DIR)/src/*.rs) $(A_TACKY_CRYPTO_DIR)/Cargo.toml $(A_TACKY_CRYPTO_DIR)/Cargo.lock
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) --manifest-path $(A_TACKY_CRYPTO_DIR)/Cargo.toml $(TACKY_CRYPTO_FEATURES) \
	    --release --lib --target $(ANDROID_TRIPLE)

$(A_OMEMO): $(shell find $(TACKY_OMEMO_DIR)/src $(TACKY_DIR)/tacky-crypto/src -name '*.rs' 2>/dev/null) \
              $(TACKY_OMEMO_DIR)/Cargo.toml $(TACKY_OMEMO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OMEMO_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

$(A_OLM): $(wildcard $(TACKY_OLM_DIR)/src/*.rs) $(TACKY_OLM_DIR)/Cargo.toml $(TACKY_OLM_DIR)/Cargo.lock
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OLM_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

$(A_OTR): $(wildcard $(TACKY_OTR_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
            $(TACKY_OTR_DIR)/Cargo.toml $(TACKY_OTR_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OTR_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

$(A_MTPROTO): $(wildcard $(TACKY_MTPROTO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                $(TACKY_MTPROTO_DIR)/Cargo.toml $(TACKY_MTPROTO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_MTPROTO_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

$(A_MLS): $(wildcard $(TACKY_MLS_DIR)/src/*.rs) $(TACKY_MLS_DIR)/Cargo.toml $(TACKY_MLS_DIR)/Cargo.lock
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_MLS_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

$(A_MATRIXRTC): $(wildcard $(TACKY_MATRIXRTC_DIR)/src/*.rs $(TACKY_MATRIXRTC_DIR)/src/*/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) $(TACKY_MATRIXRTC_DIR)/Cargo.toml $(TACKY_MATRIXRTC_DIR)/Cargo.lock
	env $(A_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_MATRIXRTC_DIR)/Cargo.toml --release --target $(ANDROID_TRIPLE) --lib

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
	    ANDROID_CRYPTO_A=$(A_TACKY_CRYPTO) \
	    ANDROID_OMEMO_A=$(A_OMEMO) \
	    ANDROID_OLM_A=$(A_OLM) \
	    ANDROID_OTR_A=$(A_OTR) \
	    ANDROID_MTPROTO_A=$(A_MTPROTO) \
	    ANDROID_MATRIXRTC_A=$(A_MATRIXRTC) \
	    ANDROID_MLS_A=$(A_MLS) \
	    WITH_OMEMO=$(WITH_OMEMO) WITH_OLM=$(WITH_OLM) WITH_OTR=$(WITH_OTR) \
	    WITH_MTPROTO=$(WITH_MTPROTO) WITH_MATRIXRTC=$(WITH_MATRIXRTC) WITH_MLS=$(WITH_MLS) \
	    SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) \
	    TCLSH9=$(HOST_TCLSH) \
	    $(if $(ANDROID_BUILD),ANDROID_BUILD=$(ANDROID_BUILD),)

# ---------------------------------------------------------------------------
# No OpenSSL for Qt in the apk any more (2026-09-27; tacky/http/README.md). From
# 0.16.0 to 0.16.2 the client moved tacky's bytes over QNetworkAccessManager
# and fetched KDAB's prebuilt libssl_3/libcrypto_3 pair here for Qt's
# qopensslbackend to dlopen. Tacky moves its own bytes now, over the TLS it
# carries for the account's connection, and the client makes no https request
# of its own, so the archive's crypto (the LibreSSL above) is the only one in
# the apk.

clean-android:
	rm -rf $(ANDROID_OUT)
