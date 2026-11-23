# platforms/ios.mk -- libtacky's iOS archives (device and simulator) and the
# xcframework: the dependencies built with Xcode's toolchains, then the
# Makefile's ios-lib per slice.
#
#   make -f platforms/ios.mk libtacky-ios     (on a Mac with Xcode)
#
# Moved here from the workspace's ios.mk on 2026-09-29 (the backend is
# self-contained): the paths are inside this repository, the build tree is
# _build/ios/ (IOS_OUT). The workspace's ios.mk is a wrapper over this file
# (as its android.mk, windows.mk and webrtc.mk are over theirs), and
# anotherim-swift's own Makefile runs it into that client's build/backend
# (its `backend`), where its project.yml links the package from. iOS runs calls on
# the host backend, so the archive carries no a/v natives.
#
# ios.mk - the backend's dependencies cross-built for iOS, the archive per
# slice, the xcframework the Swift client links, and the client itself.
#
#   make -f ios.mk ios-deps          # LibreSSL and the Rust archives: both slices
#   make -f ios.mk libtacky-ios      # those, then libtacky's ios-lib per slice, then the xcframework
#   make -f ios.mk another-im-swift     # xcodegen + xcodebuild of anotherim-swift for the simulator
#   make -f ios.mk ios-check         # what each archive is (lipo, nm), for the eye
#   make -f ios.mk help
#
# Runs on a Mac with Xcode and Homebrew's tcl-tk, cmake, ninja, rust (with the
# two iOS targets) and xcodegen; nothing here builds anywhere else, and the
# workspace's Makefile has mac-* targets that run it on one over ssh
# (mac/run.sh). IOS_SDKS lists the slices; the default is both, since an
# xcframework wants the device and the simulator apart.
#
# WHY A FILE OF ITS OWN: the reason android.mk and windows.mk give. build.mk
# exports OPENSSL_ROOT_DIR and friends pointing at the host LibreSSL; a cross
# build has to point the same names elsewhere per slice.
#
# WHAT IS HERE: the desktop archive's set minus the a/v stack. On the phone
# media belongs to WebRTC.xcframework under Tacky's `host` media backend --
# the app starts tacky with `-media-backend host`, the one backend an iOS
# build has (anotherim-swift/TACKY-MIGRATION.md) -- so
# none of the in-process stack (libdatachannel, rtc-ma, rtc-mv, Opus and
# libvpx: tacky-media's libtackymedia) is built, and the archive
# carries no C++. Android and Windows are webrtc-only the same way since
# then (platforms/android.mk, platforms/windows.mk).
#
#   LibreSSL          libssl.a libcrypto.a      cmake, CMAKE_SYSTEM_NAME=iOS
#   Rust FFI          libtacky_core.a           cargo --target aarch64-apple-ios[-sim],
#                                               --features bundled-roots (see below)
#   tacky-crypto      libtacky_crypto.a         cargo --target aarch64-apple-ios[-sim]
#   OMEMO ratchet     libtacky_omemo.a        cargo, its own workspace (with tacky-crypto)
#   Olm and Megolm    libtacky_olm.a          cargo, its own workspace (vodozemac)
#   OTR               libtacky_otr.a          cargo, its own workspace (with tacky-crypto)
#   MTProto           libtacky_mtproto.a      cargo, its own workspace (with tacky-crypto)
#   MLS               libtacky_mls.a          cargo, its own workspace (OpenMLS), WITH_MLS=1
#
# The store is none of these: it is the sqlite3 Tcl package (deps.mk's
# sqlite3), SQLCipher over tacky-crypto, which the Makefile's ios-lib
# compiles per slice from the shared amalgamation -- see SQLCIPHER_BUILD
# below. The Rust archive is tacky-core: the keyring and the stream core.
#
# TLS ROOTS: rustls-native-certs has no iOS backend, so the stream core is
# built with the `bundled-roots` feature of tacky-core -- Mozilla's store
# compiled into the core, the way an embedded CA set is on a
# platform with no usable system store. -tls-ca still adds a private CA on
# top.
#
# UNEXECUTED as of 2026-09-23: written on a Linux machine with no Xcode, from
# android.mk (which runs) and Apple's documented flags. Expect the first run
# on a Mac to correct it; ROBOTS.md 10.47 lists where. "CHECK ON THE MAC"
# marks the places most likely to need a hand.

IOS_MIN  ?= 18.1
IOS_SDKS ?= iphoneos iphonesimulator
JOBS     ?= $(shell n=$$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))
CMAKE    ?= cmake
NINJA    ?= ninja
CARGO    ?= cargo
# Cargo.lock is the pin (deps.mk says why); CARGO_LOCKED= to re-resolve on purpose.
CARGO_LOCKED ?= --locked

# Everything lands under one tree: build-ios/<sdk>/ per slice, build-ios/target
# for cargo (its own target dir, so the native build never shares a lock with
# it), build-ios/dist for the xcframework's staging.
IOS_OUT ?= $(TACKY_DIR)/_build/ios
# Defined before every simply-expanded path (:=) below: they would otherwise
# see an empty root and land under /.
TACKY_DIR    ?= .
# The protocols the slices carry (WITH_OMEMO and the rest).
include $(dir $(lastword $(MAKEFILE_LIST)))../protocols.mk
I_OUT   := $(abspath $(IOS_OUT))
# Where ios-lib leaves each slice's libtacky-<sdk>.a; dist/ in the checkout by
# default, elsewhere for a host that builds the nested checkout read-only.
IOS_LIB_OUT ?= $(abspath $(TACKY_DIR)/dist)

# The floor is under libtacky since 2026-09-24: the
# C library, the Tcl extensions and the Rust crates (with the FFI crate
# this build takes) are its submodules. No crate is a Cargo workspace
# member since 2026-10-07: each stands alone with its own Cargo.lock
# (deps.mk says why), so this names tacky-core's own manifest.
CARGO_MANIFEST := $(TACKY_DIR)/tacky-core/Cargo.toml
TACKY_OMEMO_DIR    := $(TACKY_DIR)/tacky-omemo
TACKY_OLM_DIR      := $(TACKY_DIR)/tacky-olm
TACKY_OTR_DIR      := $(TACKY_DIR)/tacky-otr
TACKY_MTPROTO_DIR  := $(TACKY_DIR)/tacky-mtproto
TACKY_LIVEKIT_DIR := $(TACKY_DIR)/tacky-livekit
TACKY_MLS_DIR      := $(TACKY_DIR)/tacky-mls

LIBRESSL_VER    ?= 4.4.0
LIBRESSL_SHA256 ?= 7d02522ad5070b9adb32eb253ecabce181184a3750cf65abac0675ee908687c1
LIBRESSL_TAR := $(abspath $(TACKY_DIR)/_build/libressl)/libressl-$(LIBRESSL_VER).tar.gz
SHA256SUM    := shasum -a 256

# SQLCipher, the source of the sqlite3 Tcl package (deps.mk: SQLCIPHER_VER,
# `sqlcipher-sources`). Not built here: the Makefile's ios-lib compiles the
# amalgamation, its tclsqlite.c and the tree's tacky-crypto provider per
# slice. The amalgamation is generated C, platform-
# neutral, so every slice shares the one deps.mk generates at its default
# location (as the LibreSSL tarball above is shared). It is generated *here*,
# once, before any slice (deps.mk's sqlcipher-sources, with a tclsh: HOST_TCLSH
# passed down as TCLSH9), and each slice's archive depends on it: left to the
# slices' sub-makes, two of them under -j both found it missing, and one's
# `rm -rf` of the source tree ran while the other was generating sqlite3.h
# (`couldn't open .../ext/fts5/fts5.h`, anotherim-swift on Xcode 27,
# 2026-10-10). The tarball is fetched *here* too, with
# shasum: deps.mk's own fetch rule checks it with sha256sum, which a Mac has
# only from coreutils. Same version and checksum as deps.mk, read from it so
# the two cannot drift.
SQLCIPHER_BUILD  ?= $(abspath $(TACKY_DIR)/_build/sqlcipher)
SQLCIPHER_VER    := $(shell sed -n 's/^SQLCIPHER_VER *:= *//p' $(TACKY_DIR)/deps.mk)
SQLCIPHER_SHA256 := $(shell sed -n 's/^SQLCIPHER_SHA256 *:= *//p' $(TACKY_DIR)/deps.mk)
SQLCIPHER_TAR    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER).tar.gz
SQLCIPHER_AMALG  := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER)/sqlite3.c
HOST_TCLSH       ?= $(shell command -v tclsh9.0 || echo tclsh9.0)

# Per-slice names, as functions of the SDK. The Rust target differs between
# the device and the simulator; the clang target triple carries `-simulator`.
# maccatalyst (EXPERIMENTAL, not in the default IOS_SDKS) is the iOS ABI on the
# Mac: xcrun's macosx SDK, the -macabi clang target, Rust's
# aarch64-apple-ios-macabi; IOS_SDKS='iphoneos iphonesimulator maccatalyst'
# adds it to the xcframework.
xcsdk = $(if $(filter maccatalyst,$(1)),macosx,$(1))
rust_triple = $(if $(filter iphonesimulator,$(1)),aarch64-apple-ios-sim,$(if $(filter maccatalyst,$(1)),aarch64-apple-ios-macabi,aarch64-apple-ios))
clang_target = $(if $(filter iphonesimulator,$(1)),arm64-apple-ios$(IOS_MIN)-simulator,$(if $(filter maccatalyst,$(1)),arm64-apple-ios$(IOS_MIN)-macabi,arm64-apple-ios$(IOS_MIN)))
sdkroot = $(shell xcrun --sdk $(call xcsdk,$(1)) --show-sdk-path 2>/dev/null)
prefix_of = $(I_OUT)/$(1)/prefix
rust_ffi_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_core.a
tacky_crypto_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_crypto.a
omemo_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_omemo.a
olm_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_olm.a
otr_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_otr.a
mtproto_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_mtproto.a
livekit_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_livekit.a
mls_of = $(I_OUT)/target/$(call rust_triple,$(1))/release/libtacky_mls.a
# MatrixRTC has no crate of its own (tacky-livekit's binding carries it).
matrixrtc_of =
# The protocol crates a slice links: those the build carries (protocols.mk).
protocols_of = $(foreach p,$(PROTOCOLS),$(call $(p)_of,$(1)))

# cmake for one slice. CMAKE_SYSTEM_NAME=iOS makes cmake pick the SDK by
# CMAKE_OSX_SYSROOT and target it; the try-compile type is a static library
# because an iOS executable try-compile wants a signing identity.
# Catalyst is cmake's Darwin with the macosx sysroot and the -macabi target in
# the flags (no CMAKE_OSX_DEPLOYMENT_TARGET: it would add -mmacosx-version-min).
cmake_flags = $(if $(filter maccatalyst,$(1)), \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_OSX_SYSROOT=$(call sdkroot,$(1)) \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    '-DCMAKE_C_FLAGS=-target $(call clang_target,$(1))' '-DCMAKE_ASM_FLAGS=-target $(call clang_target,$(1))', \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$(1) \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$(IOS_MIN)) \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DBUILD_SHARED_LIBS=OFF
openssl_flags = -DOPENSSL_ROOT_DIR=$(call prefix_of,$(1)) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(call prefix_of,$(1))/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(call prefix_of,$(1))/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(call prefix_of,$(1))/lib/libssl.a

ALL_ARCHIVES := $(foreach s,$(IOS_SDKS),$(call prefix_of,$(s))/lib/libssl.a \
    $(call rust_ffi_of,$(s)) $(call tacky_crypto_of,$(s)) $(call protocols_of,$(s)))

.PHONY: help check-xcode ios-deps libtacky-ios xcframework ios-check clean-ios FORCE
FORCE:
.DEFAULT_GOAL := help

help:
	@echo "ios.mk - the backend cross-built for iOS (slices: $(IOS_SDKS), min $(IOS_MIN))"
	@echo
	@echo "  ios-deps        LibreSSL and the Rust archives, per slice"
	@echo "  libtacky-ios    those, libtacky's archive per slice, then"
	@echo "                  another-tacky/dist/ios/AnotherTacky.xcframework and its Swift package"
	@echo "  ios-check       lipo/nm over every archive built"
	@echo "  clean-ios       drop $(IOS_OUT)"
	@echo
	@echo "Runs on a Mac with Xcode. From elsewhere: make mac-libtacky-ios (mac/run.sh)."

check-xcode:
	@[ "$$(uname -s)" = Darwin ] || { echo "ios.mk: this runs on macOS only; from elsewhere: make mac-libtacky-ios (mac/run.sh)" >&2; exit 1; }
	@command -v xcrun >/dev/null 2>&1 || { echo "ios.mk: no xcrun; this runs on a Mac with Xcode" >&2; exit 1; }
	@for s in $(foreach s,$(IOS_SDKS),$(call xcsdk,$(s))); do xcrun --sdk $$s --show-sdk-path >/dev/null 2>&1 || { echo "ios.mk: no $$s SDK" >&2; exit 1; }; done
	@command -v $(CMAKE) >/dev/null 2>&1 || { echo "ios.mk: no cmake (brew install cmake)" >&2; exit 1; }
	@command -v $(NINJA) >/dev/null 2>&1 || { echo "ios.mk: no ninja (brew install ninja)" >&2; exit 1; }
	@command -v $(CARGO) >/dev/null 2>&1 || { echo "ios.mk: no cargo (rustup)" >&2; exit 1; }
	@for t in $(foreach s,$(IOS_SDKS),$(call rust_triple,$(s))); do rustup target list --installed 2>/dev/null | grep -qx "$$t" \
	    || { echo "ios.mk: rust has no $$t target: rustup target add $$t" >&2; exit 1; }; done

ios-deps: check-xcode $(ALL_ARCHIVES) $(SQLCIPHER_AMALG)
	@echo "ios-deps: $(foreach s,$(IOS_SDKS),$(call prefix_of,$(s))) and the Rust archives ready"

# ---------------------------------------------------------------------------
# Sources: the same tarballs the native build pins, fetched into its cache.
$(LIBRESSL_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
	echo '$(LIBRESSL_SHA256)  $@.part' | $(SHA256SUM) -c --quiet
	mv $@.part $@

$(SQLCIPHER_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://github.com/sqlcipher/sqlcipher/archive/refs/tags/v$(SQLCIPHER_VER).tar.gz
	echo '$(SQLCIPHER_SHA256)  $@.part' | $(SHA256SUM) -c --quiet
	mv $@.part $@

# The amalgamation, once for every slice (see SQLCIPHER_BUILD above).
$(SQLCIPHER_AMALG): $(SQLCIPHER_TAR)
	$(MAKE) -C $(TACKY_DIR) sqlcipher-sources SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) TCLSH9=$(HOST_TCLSH)

# ---------------------------------------------------------------------------
# One slice's recipes, instantiated per SDK below with $(eval $(call slice,SDK)).
define slice
# LibreSSL. CHECK ON THE MAC: LibreSSL's cmake probes for getentropy and
# arc4random; the iOS SDK has both, so nothing should need forcing.
$(call prefix_of,$(1))/lib/libssl.a $(call prefix_of,$(1))/lib/libcrypto.a &: $(LIBRESSL_TAR) $(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch) | check-xcode
	rm -rf $(I_OUT)/$(1)/libressl-$(LIBRESSL_VER) $(I_OUT)/$(1)/libressl-build
	mkdir -p $(I_OUT)/$(1)
	tar xzf $(LIBRESSL_TAR) -C $(I_OUT)/$(1)
	for p in $$(sort $$(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch)); do patch -p1 -s -d $(I_OUT)/$(1)/libressl-$(LIBRESSL_VER) < $$$$p || exit 1; done
	$(CMAKE) -S $(I_OUT)/$(1)/libressl-$(LIBRESSL_VER) -B $(I_OUT)/$(1)/libressl-build -G Ninja \
	    $(call cmake_flags,$(1)) \
	    -DCMAKE_INSTALL_PREFIX=$(call prefix_of,$(1)) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(I_OUT)/$(1)/libressl-build -j $(JOBS) install

# The Rust FFI archive for the slice (tacky-core: the keyring and the
# stream core), with bundled roots. Nothing in it reads the LibreSSL above: the
# stream's TLS is rustls and the keyring is pure Rust (until 2026-09-29 the
# storage crate compiled SQLCipher here, with OPENSSL_* and LIBSQLITE3_FLAGS
# pointing it at the slice's LibreSSL; the store is the sqlite3 Tcl package
# now, ios-lib's). SDKROOT and the deployment target reach cc-rs and
# aws-lc-sys, which build C for the target through them. CHECK ON THE MAC:
# aws-lc-sys cross-builds for iOS through cmake; if it balks, `rustls`'s
# `ring` backend is the fallback.
$(call rust_ffi_of,$(1)): $(RUST_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(CARGO_MANIFEST) --release --target $(call rust_triple,$(1)) \
	    --features bundled-roots

# tacky-crypto for the slice: a workspace of its own, so its manifest is
# named; always release (deps.mk says why).
$(call tacky_crypto_of,$(1)): $(CRYPTO_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_DIR)/tacky-crypto/Cargo.toml $(TACKY_CRYPTO_FEATURES) \
	    --release --lib --target $(call rust_triple,$(1))

# The OMEMO ratchet for the slice: pure Rust, nothing to point at the SDK
# but what cc-rs would read, and nothing of the LibreSSL above.
$(call omemo_of,$(1)): $(TACKY_OMEMO_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OMEMO_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

# Olm and Megolm for the slice: pure Rust as well.
$(call olm_of,$(1)): $(TACKY_OLM_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OLM_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

# OTR and MTProto for the slice: pure Rust, with tacky-crypto by path.
$(call otr_of,$(1)): $(TACKY_OTR_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OTR_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

$(call mtproto_of,$(1)): $(TACKY_MTPROTO_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_MTPROTO_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

# The LiveKit client for the slice: pure Rust as well.
$(call livekit_of,$(1)): $(TACKY_LIVEKIT_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_LIVEKIT_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

# MLS for the slice (tacky-mls over OpenMLS and RustCrypto): pure Rust, its
# randomness getrandom's as tacky-crypto's, so SecRandomCopyBytes, whose
# framework is linked already. Only with WITH_MLS=1 (protocols_of).
$(call mls_of,$(1)): $(TACKY_MLS_SRCS)
	env CARGO_TARGET_DIR=$(I_OUT)/target \
	    SDKROOT=$(call sdkroot,$(1)) IPHONEOS_DEPLOYMENT_TARGET=$(IOS_MIN) \
	  $(CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_MLS_DIR)/Cargo.toml --release --target $(call rust_triple,$(1)) --lib

# libtacky's archive for the slice. FORCE: this file cannot see the Tcl
# scripts, the shim or the interpreter that go into it, so it always asks ios-lib, whose
# own passes are incremental (android.mk's libtacky-android does the same).
$(IOS_LIB_OUT)/libtacky-$(1).a: $(call prefix_of,$(1))/lib/libssl.a $(call rust_ffi_of,$(1)) $(call tacky_crypto_of,$(1)) \
        $(call protocols_of,$(1)) $(SQLCIPHER_AMALG) FORCE
	$$(MAKE) -C $(TACKY_DIR) ios-lib IOS_LIB_OUT=$(IOS_LIB_OUT) \
	    IOS_SDK=$(1) IOS_MIN=$(IOS_MIN) \
	    IOS_PREFIX=$(call prefix_of,$(1)) \
	    IOS_RUST_FFI=$(call rust_ffi_of,$(1)) \
	    IOS_CRYPTO_A=$(call tacky_crypto_of,$(1)) \
	    IOS_OMEMO_A=$(call omemo_of,$(1)) \
	    IOS_OLM_A=$(call olm_of,$(1)) \
	    IOS_OTR_A=$(call otr_of,$(1)) \
	    IOS_MTPROTO_A=$(call mtproto_of,$(1)) \
	    IOS_LIVEKIT_A=$(call livekit_of,$(1)) \
	    IOS_MLS_A=$(call mls_of,$(1)) \
	    WITH_OMEMO=$(WITH_OMEMO) WITH_OLM=$(WITH_OLM) WITH_OTR=$(WITH_OTR) \
	    WITH_MTPROTO=$(WITH_MTPROTO) WITH_LIVEKIT=$(WITH_LIVEKIT) WITH_MATRIXRTC=$(WITH_MATRIXRTC) \
	    WITH_MLS=$(WITH_MLS) \
	    SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) \
	    TCLSH9=$(HOST_TCLSH)
endef

RUST_SRCS := $(shell find $(TACKY_DIR)/tacky-core $(TACKY_DIR)/tacky-keyring \
                 -name '*.rs' -o -name 'Cargo.toml' 2>/dev/null) \
             $(CARGO_MANIFEST) $(TACKY_DIR)/tacky-core/Cargo.lock
CRYPTO_SRCS := $(wildcard $(TACKY_DIR)/tacky-crypto/src/*.rs) \
               $(TACKY_DIR)/tacky-crypto/Cargo.toml $(TACKY_DIR)/tacky-crypto/Cargo.lock
TACKY_OMEMO_SRCS := $(shell find $(TACKY_OMEMO_DIR)/src $(TACKY_DIR)/tacky-crypto/src -name '*.rs' 2>/dev/null) \
                $(TACKY_OMEMO_DIR)/Cargo.toml $(TACKY_OMEMO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
TACKY_OLM_SRCS := $(wildcard $(TACKY_OLM_DIR)/src/*.rs) $(TACKY_OLM_DIR)/Cargo.toml $(TACKY_OLM_DIR)/Cargo.lock
TACKY_OTR_SRCS := $(wildcard $(TACKY_OTR_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                $(TACKY_OTR_DIR)/Cargo.toml $(TACKY_OTR_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
TACKY_MTPROTO_SRCS := $(wildcard $(TACKY_MTPROTO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                $(TACKY_MTPROTO_DIR)/Cargo.toml $(TACKY_MTPROTO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
TACKY_MLS_SRCS := $(wildcard $(TACKY_MLS_DIR)/src/*.rs) $(TACKY_MLS_DIR)/Cargo.toml $(TACKY_MLS_DIR)/Cargo.lock
TACKY_LIVEKIT_SRCS := $(wildcard $(TACKY_LIVEKIT_DIR)/src/*.rs $(TACKY_LIVEKIT_DIR)/src/*/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) $(TACKY_LIVEKIT_DIR)/Cargo.toml $(TACKY_LIVEKIT_DIR)/Cargo.lock

$(foreach s,$(IOS_SDKS),$(eval $(call slice,$(s))))

# ---------------------------------------------------------------------------
# The xcframework: one slice per SDK plus the header, then a Swift package
# around it that also names what the archive needs from the system (zlib,
# CoreFoundation, and SystemConfiguration for the resolver configuration of
# tacky-core's SRV lookup since 1.2.11), which a binaryTarget alone cannot say.
# XC_DIR: where the package lands (anotherim-swift names its build/backend).
XC_DIR   ?= $(TACKY_DIR)/dist/ios
XC_OUT   := $(XC_DIR)/AnotherTacky.xcframework
XC_HDRS  := $(I_OUT)/dist/headers
XC_PKG   := $(XC_DIR)/Package.swift

libtacky-ios: ios-deps $(foreach s,$(IOS_SDKS),$(IOS_LIB_OUT)/libtacky-$(s).a) xcframework

xcframework: $(XC_OUT) $(XC_PKG)

$(XC_HDRS)/module.modulemap: $(TACKY_DIR)/embed/tacky.h
	mkdir -p $(XC_HDRS)
	cp -f $(TACKY_DIR)/embed/tacky.h $(XC_HDRS)/tacky.h
	printf 'module CTacky {\n    header "tacky.h"\n    export *\n}\n' > $@

$(XC_OUT): $(foreach s,$(IOS_SDKS),$(IOS_LIB_OUT)/libtacky-$(s).a) $(XC_HDRS)/module.modulemap
	rm -rf $@
	mkdir -p $(XC_DIR)
	xcodebuild -create-xcframework \
	    $(foreach s,$(IOS_SDKS),-library $(abspath $(IOS_LIB_OUT)/libtacky-$(s).a) -headers $(XC_HDRS)) \
	    -output $@
	@echo "$@ ready"

# The package: `CTacky` is the binary target with the C header; `AnotherTacky`
# wraps it so the linker settings ride along -- a Swift target depending on
# `AnotherTacky` gets the archive, zlib, CoreFoundation and SystemConfiguration. The one source
# file exists because SwiftPM wants a target to have one.
$(XC_PKG): $(lastword $(MAKEFILE_LIST))
	mkdir -p $(XC_DIR)/Sources/AnotherTacky
	printf '%s\n' \
	  '// The archive is C; this target carries the link settings and re-exports' \
	  '// the header module, so `import CTacky` works in a target that depends on' \
	  '// the AnotherTacky product alone.' \
	  '@_exported import CTacky' > $(XC_DIR)/Sources/AnotherTacky/AnotherTacky.swift
	printf '%s\n' \
	  '// swift-tools-version: 6.0' \
	  '// Generated by another-tacky/platforms/ios.mk: the Tacky backend for iOS as a Swift package.' \
	  '// The xcframework beside this file is built by `make -f platforms/ios.mk libtacky-ios`.' \
	  'import PackageDescription' \
	  '' \
	  'let package = Package(' \
	  '    name: "AnotherTacky",' \
	  '    platforms: [.iOS(.v18), .macCatalyst(.v18)],' \
	  '    products: [.library(name: "AnotherTacky", targets: ["AnotherTacky"])],' \
	  '    targets: [' \
	  '        .binaryTarget(name: "CTacky", path: "AnotherTacky.xcframework"),' \
	  '        .target(' \
	  '            name: "AnotherTacky",' \
	  '            dependencies: ["CTacky"],' \
	  '            path: "Sources/AnotherTacky",' \
	  '            linkerSettings: [' \
	  '                .linkedLibrary("z"),' \
	  '                .linkedFramework("CoreFoundation"),' \
	  '                .linkedFramework("SystemConfiguration"),' \
	  '            ]' \
	  '        ),' \
	  '    ]' \
	  ')' > $@
	@echo "$@ ready"

ios-check:
	@for a in $(foreach s,$(IOS_SDKS),$(IOS_LIB_OUT)/libtacky-$(s).a) $(ALL_ARCHIVES); do \
	  if [ -f "$$a" ]; then printf '%-70s %s\n' "$$a" "$$(lipo -archs "$$a" 2>/dev/null || echo '(not a Mach-O archive)')"; \
	  else printf '%-70s missing\n' "$$a"; fi; done
	@if [ -f $(IOS_LIB_OUT)/libtacky-iphoneos.a ]; then \
	  echo "exports (should be the four of tacky.h):"; \
	  nm -gU $(IOS_LIB_OUT)/libtacky-iphoneos.a 2>/dev/null | grep ' _tacky_' | sort -u; fi

clean-ios:
	rm -rf $(IOS_OUT)
