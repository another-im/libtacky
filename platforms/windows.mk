# platforms/windows.mk -- libtacky's Windows x64 archive (MinGW-w64): the
# dependencies cross-built, then the Makefile's win-lib merges them.
#
#   make docker-windows                           from the host: this file and
#                                                 tacky-media's win-webrtc
#                                                 in docker/windows.Dockerfile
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
# Moved here from the workspace's windows.mk on 2026-09-29 (the backend is
# self-contained): the paths are inside this repository, the build tree is
# _build/windows/ (WIN_OUT), the MinGW toolchain file is
# platforms/mingw-w64-toolchain.cmake (a copy of the one in
# anotherim-desktop/cmake).
#
# Webrtc-only since 2026-10-05 (the user: "when the webrtc is available
# (android, ios, windows etc) we use webrtc"): media on Windows is
# libtackymedia_webrtc.dll, tacky-media's `win-webrtc` (clang-cl over
# the MSVC CRT), beside the executable under the `webrtc` backend. The static
# libdatachannel and the opus/libvpx sources this file built for the
# archive's rtc, rtcma and rtcmv bindings went with that stack to the
# tacky-media. Since 2026-10-24 (anotherim-js #33) the archive carries the
# DLL's binding, tacky::media::rtc (ext/media compiled with
# -DTACKYMEDIA_NO_LINKED, the Makefile's win-lib, as Android's is), and the
# shim calls its Init; until then it carried no a/v and `-media-backend
# webrtc` found no binding. Nothing of the media stack is cross-built here.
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
#   Rust FFI          libtacky_core.a                     cargo --target x86_64-pc-windows-gnu
#   tacky-crypto      libtacky_crypto.a                   cargo --target x86_64-pc-windows-gnu
#   OMEMO ratchet     libtacky_omemo.a                  the same, its own workspace (with tacky-crypto)
#   Olm and Megolm    libtacky_olm.a                    the same, its own workspace (vodozemac)
#   OTR               libtacky_otr.a                    the same, its own workspace (with tacky-crypto)
#   MTProto           libtacky_mtproto.a                the same, its own workspace (with tacky-crypto)
#   MLS               libtacky_mls.a                    the same, its own workspace (OpenMLS), WITH_MLS=1
#
# WHAT IS NOT HERE: the archive itself. libtacky's `win-lib` (since
# 2026-09-22) takes every path below the way `android-lib`
# takes android.mk's, compiles the Tcl extensions against the MinGW Tcl
# tcl.mk builds, and merges the lot into
# another-tacky/dist/libtacky-win.a. Nothing in this file runs libtacky's
# make. The webrtc media DLL is tacky-media's `win-webrtc`, a different
# toolchain altogether (clang-cl over the MSVC CRT), and is not merged either.
#
# The Rust FFI archive is tacky-core's: the keyring and the stream core (its
# `net` feature, with the Windows wakeup and wait of
# src/stream/wakeup.rs); see "The Rust FFI archive" below for what is checked. The
# store is not in it: since 2026-09-29 it is the sqlite3 Tcl
# package, SQLCipher over tacky-crypto, which the Makefile's win-lib
# compiles from the shared amalgamation -- see SQLCIPHER_BUILD below.

WIN_TRIPLE  ?= x86_64-w64-mingw32
RUST_TRIPLE ?= x86_64-pc-windows-gnu
JOBS        ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))

# The cross toolchain, by bare name: the image's ccache shims sit first on
# PATH and cover x86_64-w64-mingw32-gcc/g++ as well, which is wanted.
# Defined before every simply-expanded path (:=) below: they would otherwise
# see an empty root and land under /.
TACKY_DIR    ?= .
# The protocols the archive carries (WITH_OMEMO and the rest).
include $(dir $(lastword $(MAKEFILE_LIST)))../protocols.mk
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
# find roots there, so naming $(W_PREFIX) is what lets a dependency's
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
# The floor is under libtacky since 2026-09-24: the
# C library, the Tcl extensions and the Rust crates are its submodules. No
# crate is a Cargo workspace member since 2026-10-07: each stands alone with
# its own Cargo.lock (deps.mk says why), so this names tacky-core's own manifest.
CARGO_MANIFEST := $(TACKY_DIR)/tacky-core/Cargo.toml
TACKY_OMEMO_DIR    := $(TACKY_DIR)/tacky-omemo
TACKY_OLM_DIR      := $(TACKY_DIR)/tacky-olm
TACKY_OTR_DIR      := $(TACKY_DIR)/tacky-otr
TACKY_MTPROTO_DIR  := $(TACKY_DIR)/tacky-mtproto
TACKY_LIVEKIT_DIR := $(TACKY_DIR)/tacky-livekit
TACKY_MLS_DIR      := $(TACKY_DIR)/tacky-mls

LIBRESSL_VER    ?= 4.4.0
LIBRESSL_SHA256 ?= 7d02522ad5070b9adb32eb253ecabce181184a3750cf65abac0675ee908687c1
# The native build downloads it here (build.mk `libressl`) and android.mk
# reuses the copy; so does this file, fetching only when neither has run.
LIBRESSL_TAR := $(abspath $(TACKY_DIR)/_build/libressl)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SRC := $(W_OUT)/libressl-$(LIBRESSL_VER)

# SQLCipher, the source of the sqlite3 Tcl package (deps.mk: SQLCIPHER_VER,
# `sqlcipher-sources`). Not built here: the Makefile's
# win-lib compiles the amalgamation, its tclsqlite.c and the tree's
# tacky-crypto provider with MinGW (libsqlite3tcl.a in its cross tree). The amalgamation itself is generated C, platform-neutral, so
# the cross build shares the one deps.mk generates at its default location
# -- the way the LibreSSL tarball above is shared -- rather than unpacking
# and configuring a second SQLCipher tree; the sub-make generates it there
# when it is missing. That rule runs SQLCipher's configure with a tclsh, so
# TCLSH9 is passed down as well: WIN_TCLSH, the host tclsh tcl.mk already
# runs as a build tool (see libtacky-win).
SQLCIPHER_BUILD ?= $(abspath $(TACKY_DIR)/_build/sqlcipher)

W_SSL      := $(W_PREFIX)/lib/libssl.a
W_CRYPTO   := $(W_PREFIX)/lib/libcrypto.a
W_TLS      := $(W_PREFIX)/lib/libtls.a

# The Rust staticlib. Its own target dir, so the native and cross builds never
# share one lock or one set of build-script outputs; its own CARGO_HOME under
# the build tree, as docker/in-image-appimage-qt.sh does, so the registry
# cache survives the container and nothing needs write access to the image.
W_CARGO_TARGET_DIR ?= $(W_OUT)/target
W_CARGO_HOME       ?= $(W_OUT)/.cargo
W_RUST_PROFILE     ?= release
W_RUST_FFI := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/$(W_RUST_PROFILE)/libtacky_core.a
# tacky-crypto, always release (deps.mk says why).
W_TACKY_CRYPTO := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_crypto.a
# The OMEMO ratchet (with tacky-crypto), a workspace of its own (its
# Cargo.toml says why), always release; the same target tree as the two
# above, since it is one CARGO_TARGET_DIR now, not a tree of its own.
W_OMEMO_TARGET_DIR ?= $(W_CARGO_TARGET_DIR)
W_OMEMO := $(W_OMEMO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_omemo.a
# Olm and Megolm (tacky-olm, over vodozemac), its own workspace, always
# release, in the same target tree.
W_OLM := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_olm.a
# OTR and MTProto (tacky-otr, tacky-mtproto, each with tacky-crypto by
# path), workspaces of their own, always release, in the same target tree.
W_OTR := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_otr.a
W_MTPROTO := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_mtproto.a
# The LiveKit client (tacky-livekit, over tacky-crypto), the same way.
W_LIVEKIT := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_livekit.a
# MLS (tacky-mls, over OpenMLS and RustCrypto), the same way; only with
# WITH_MLS=1 (WINDOWS_ARCHIVES).
W_MLS := $(W_CARGO_TARGET_DIR)/$(RUST_TRIPLE)/release/libtacky_mls.a

# A protocol's crate only when the build carries it (protocols.mk).
WINDOWS_ARCHIVES := $(W_SSL) $(W_CRYPTO) $(W_TLS) $(W_RUST_FFI) $(W_TACKY_CRYPTO) \
                    $(foreach p,$(PROTOCOLS),$(W_$(call proto-upper,$(p))))

.PHONY: help windows-deps verify-windows clean-windows check-mingw \
        libressl-win rust-ffi-win omemo-win olm-win otr-win mtproto-win livekit-win mls-win libtacky-win
.DEFAULT_GOAL := help
# A recipe that fails halfway must not leave its target behind as if it had
# not.
.DELETE_ON_ERROR:

help:
	@echo "windows.mk - the backend's dependencies cross-built for Windows x64 ($(WIN_TRIPLE))"
	@echo
	@echo "  windows-deps        LibreSSL and the Rust archives"
	@echo "  verify-windows      list every archive with its size and object format"
	@echo "  libressl-win        one component at a time: also rust-ffi-win,"
	@echo "  omemo-win         omemo-win, olm-win, otr-win, mtproto-win, livekit-win, mls-win"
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

windows-deps: check-mingw $(WINDOWS_ARCHIVES)
	@echo "windows-deps: $(W_PREFIX) and $(W_RUST_FFI) ready"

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

# ---------------------------------------------------------------------------
# LibreSSL. Same tarball and the same switches as the native and Android
# builds; only the toolchain differs. No -fPIC: every PE object is position
# independent already and MinGW's gcc says so on every file if asked.
$(LIBRESSL_TAR):
	mkdir -p $(@D)
	curl -fsSL -o $@.part https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
	echo "$(LIBRESSL_SHA256)  $@.part" | sha256sum -c --quiet -
	mv $@.part $@

libressl-win: $(W_SSL)

$(W_SSL) $(W_CRYPTO) $(W_TLS) &: $(LIBRESSL_TAR) $(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch) | check-mingw
	rm -rf $(LIBRESSL_SRC) $(W_OUT)/libressl-build
	mkdir -p $(W_OUT)
	tar xzf $(LIBRESSL_TAR) -C $(W_OUT)
	for p in $(sort $(wildcard $(TACKY_DIR)/tacky-media/patches/libressl-*.patch)); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(W_OUT)/libressl-build -G Ninja $(W_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(W_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DBUILD_SHARED_LIBS=OFF \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(W_OUT)/libressl-build -j $(JOBS) install

# ---------------------------------------------------------------------------
# The Rust FFI archive: tacky-core, the C ABI over the keyring and the stream
# core (libtacky_core.a). The linker, the C compiler and the ar are named per
# target the way cargo and the `cc` crate expect; aws-lc-sys (rustls's
# backend) builds aws-lc through cmake with the same CC and nasm from the
# image. Nothing here reads the LibreSSL above: the stream's TLS is rustls
# and the keyring is pure Rust. Until 2026-09-29 the storage crate compiled
# SQLCipher's amalgamation and the tree's provider inside this build
# (OPENSSL_* for libsqlite3-sys, LIBSQLITE3_FLAGS for the provider); the
# store is the sqlite3 Tcl package now, built by the Makefile's win-lib from
# the shared amalgamation (SQLCIPHER_BUILD above), so those went.
#
# `release`, as on Android: a debug Argon2 is ~20x slower.
#
# The default feature set (net): the stream core over its I/O thread. The
# `net` feature -- the blocking I/O thread per connection -- was written to
# Unix (eventfd + poll) and did not compile for this target until its wakeup
# and wait (tacky-core/src/stream/wakeup.rs) got a Windows form: a
# loopback socket pair and WSAPoll from windows-sys, the crate the lockfile
# already carried for rustls-native-certs. The recipe checks the result
# defines `tacky_stream_new` -- the stream's module exists only under `net`
# or `browser`; the keyring, XML and TLS entry points survive a build with
# neither -- so a regression to a stream-less archive fails the build here
# instead of at the app's first link. Override W_RUST_FEATURES for a reduced
# archive on purpose (e.g. `--no-default-features`); the symbol check then
# reports the stream core missing.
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

# Every Rust source either crate has, so a change anywhere in the two
# crates this archive rolls up (tacky-core, tacky-keyring, the latter
# through the former's path dependency) re-runs cargo
# (android.mk explains the failure mode without them: an archive that
# quietly keeps what it held).
W_RUST_SRCS := $(shell find $(TACKY_DIR)/tacky-core $(TACKY_DIR)/tacky-keyring \
                   -name '*.rs' -o -name 'Cargo.toml' 2>/dev/null) \
               $(CARGO_MANIFEST) $(TACKY_DIR)/tacky-core/Cargo.lock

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
	    --target $(RUST_TRIPLE) $(W_RUST_FEATURES)
	@$(W_NM) --defined-only $@ 2>/dev/null | grep -q ' T tacky_stream_new$$' || { \
	  echo "windows.mk: $@ does not define tacky_stream_new: the stream core (tacky-core's"; \
	  echo "  net feature) is missing from the archive. W_RUST_FEATURES=$(W_RUST_FEATURES)"; \
	  exit 1; }

# tacky-crypto: a workspace of its own (tacky-crypto/Cargo.toml), so
# its manifest is named; pure Rust, so the linker is all it needs.
W_TACKY_CRYPTO_DIR := $(TACKY_DIR)/tacky-crypto
$(W_TACKY_CRYPTO): $(wildcard $(W_TACKY_CRYPTO_DIR)/src/*.rs) $(W_TACKY_CRYPTO_DIR)/Cargo.toml $(W_TACKY_CRYPTO_DIR)/Cargo.lock | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) --manifest-path $(W_TACKY_CRYPTO_DIR)/Cargo.toml $(TACKY_CRYPTO_FEATURES) \
	    --release --lib --target $(RUST_TRIPLE)

# The OMEMO ratchet: tacky-omemo with tacky-crypto by path, pure Rust.
omemo-win: $(W_OMEMO)

$(W_OMEMO): $(shell find $(TACKY_OMEMO_DIR)/src $(TACKY_DIR)/tacky-crypto/src -name '*.rs' 2>/dev/null) \
              $(TACKY_OMEMO_DIR)/Cargo.toml $(TACKY_OMEMO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OMEMO_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

# Olm and Megolm: tacky-olm over vodozemac, pure Rust.
olm-win: $(W_OLM)

$(W_OLM): $(wildcard $(TACKY_OLM_DIR)/src/*.rs) $(TACKY_OLM_DIR)/Cargo.toml $(TACKY_OLM_DIR)/Cargo.lock | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OLM_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

# OTR and MTProto: tacky-otr and tacky-mtproto with tacky-crypto by path,
# pure Rust.
otr-win: $(W_OTR)
mtproto-win: $(W_MTPROTO)

$(W_OTR): $(wildcard $(TACKY_OTR_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
            $(TACKY_OTR_DIR)/Cargo.toml $(TACKY_OTR_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_OTR_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

$(W_MTPROTO): $(wildcard $(TACKY_MTPROTO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                $(TACKY_MTPROTO_DIR)/Cargo.toml $(TACKY_MTPROTO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_MTPROTO_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

# The LiveKit client: tacky-livekit over tacky-crypto, pure Rust.
livekit-win: $(W_LIVEKIT)

$(W_LIVEKIT): $(wildcard $(TACKY_LIVEKIT_DIR)/src/*.rs $(TACKY_LIVEKIT_DIR)/src/*/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) $(TACKY_LIVEKIT_DIR)/Cargo.toml $(TACKY_LIVEKIT_DIR)/Cargo.lock | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_LIVEKIT_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

# MLS: tacky-mls over OpenMLS and RustCrypto, pure Rust.
mls-win: $(W_MLS)

$(W_MLS): $(wildcard $(TACKY_MLS_DIR)/src/*.rs) $(TACKY_MLS_DIR)/Cargo.toml $(TACKY_MLS_DIR)/Cargo.lock | check-mingw
	$(check-rust-target)
	mkdir -p $(W_CARGO_HOME)
	env $(W_CARGO_ENV) $(CARGO) build $(CARGO_LOCKED) \
	    --manifest-path $(TACKY_MLS_DIR)/Cargo.toml --release --target $(RUST_TRIPLE) --lib

# ---------------------------------------------------------------------------
# The archive itself: libtacky's win-lib, handed everything above under
# the names below -- one place for the paths, so docker/in-image-windows.sh
# names none of them. The check below dates from before that target existed
# (2026-09-22) and stays so a stale libtacky checkout fails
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
	  echo "  dist/libtacky-win.a needs libtacky at or after 2026-09-22."; \
	  exit 1; }
	ac_cv_path_tclsh=$(WIN_TCLSH) $(MAKE) -C $(TACKY_DIR) win-lib \
	    WIN_TCLSH=$(WIN_TCLSH) \
	    WIN_BUILD=$(WIN_BUILD) \
	    WIN_DEPS_DIR=$(WIN_DEPS_DIR) \
	    WIN_PREFIX=$(W_PREFIX) \
	    WIN_RUST_FFI=$(W_RUST_FFI) \
	    WIN_CRYPTO_A=$(W_TACKY_CRYPTO) \
	    WIN_OMEMO_A=$(W_OMEMO) \
	    WIN_OLM_A=$(W_OLM) \
	    WIN_OTR_A=$(W_OTR) \
	    WIN_MTPROTO_A=$(W_MTPROTO) \
	    WIN_LIVEKIT_A=$(W_LIVEKIT) \
	    WIN_MLS_A=$(W_MLS) \
	    WITH_OMEMO=$(WITH_OMEMO) WITH_OLM=$(WITH_OLM) WITH_OTR=$(WITH_OTR) \
	    WITH_MTPROTO=$(WITH_MTPROTO) WITH_LIVEKIT=$(WITH_LIVEKIT) WITH_MATRIXRTC=$(WITH_MATRIXRTC) \
	    WITH_MLS=$(WITH_MLS) \
	    SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) \
	    TCLSH9=$(WIN_TCLSH)

clean-windows:
	rm -rf $(WIN_OUT)
