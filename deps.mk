# another-tacky/deps.mk -- the floor under libtacky.a, buildable from this clone.
#
# Everything the archive merges that is not a Tcl script: the crypto library
# (LibreSSL, from a pinned tarball), the sqlite3 Tcl package (SQLCipher, from
# a pinned tarball, over LibreSSL), libomemo-c and tacky-omemo, the Rust
# FFI archive (the keyring and session crates), the a/v stack from
# tacky-media (libdatachannel, opus, libvpx, the three bindings), and the
# shared Tcl 9 extensions in ext-tcl9/ that the test suites load into the
# machine's own tclsh. Plus those suites.
#
# Two makefiles include this one and nothing here knows which:
#
#   * libtacky's own Makefile, with TACKY_DIR=. -- a clone of this
#     repository builds dist/libtacky.a with `make` and runs `make test`
#     (README.md, "From this clone");
#   * the superproject's build.mk, with TACKY_DIR=another-tacky, which then
#     delegates `libtacky` to `make -C
#     libtacky dist` with its build trees passed down (README.md,
#     "From the superproject").
#
# So every path is relative to TACKY_DIR, every build tree is a
# `?=` a caller may move (the containers put them all under build-<profile>/),
# and no rule names build.mk or the Makefile. Target names are the ones
# build.mk has had since the beginning, so its callers (docker/in-image-*.sh,
# the clients' Flatpak manifests, DEPLOY.md) are unchanged.
#
# One crypto library for the whole tree: LibreSSL, built here for every build
# alike, since no distribution we build on packages it. tacky-omemo uses it
# directly, libdatachannel is built against it for DTLS-SRTP, the sqlite3
# package's SQLCipher runs on it (ext/sqlite3/sqlcipher_libressl.c), and the
# XMPP stream's TLS is rustls inside
# tacky-xmpp. OpenSSL left on 2026-09-19 (ROBOTS.md 10.41), and
# the builtin transfer backend's client (lib/tackyhttp, Tcl) runs its https
# over tackytls, the same rustls.
# Nothing here needs mbedtls.

TACKY_DIR     ?= .
# The media library: tacky-media/, a directory of this repository since
# 2026-09-29 (the user: the a/v stack cannot be used apart from tacky, so it
# is not a repository of its own; it was another-rtc). Our code is there --
# the libdatachannel binding (tcl/), the audio and video engines (rtc-ma/,
# rtc-mv/), the libwebrtc wrapper (webrtc/) -- and the one third-party
# source kept as a pinned submodule,
# third_party/libdatachannel. Opus and libvpx are fetched by checksum, as
# LibreSSL is (MEDIA_DL below).
MEDIA_DIR     := $(TACKY_DIR)/tacky-media

# MEDIA_BACKENDS: which media backends this build compiles, a comma or space
# list out of `datachannel` (libdatachannel with rtc-ma and rtc-mv: the
# native extensions tackymedia::datachannel::{rtc,audio,video}, in ext-tcl9/
# for the suites and merged into libtacky.a) and `webrtc` (libwebrtc: the
# library libtacky_webrtc.so beside the archive, loaded rather than linked --
# platforms/webrtc.mk builds it). Default both, where the toolchain allows:
# the Android, iOS and Windows builds pick what they can (platforms/*.mk).
# At run time the configured backend is the primary and the other one
# compiled in is the fallback (lib/taco/modules/media.tcl).
comma         := ,
MEDIA_BACKENDS ?= datachannel webrtc
MEDIA_BACKEND_LIST := $(sort $(subst $(comma), ,$(MEDIA_BACKENDS)))
ifneq (,$(filter-out datachannel webrtc,$(MEDIA_BACKEND_LIST)))
$(error MEDIA_BACKENDS names $(filter-out datachannel webrtc,$(MEDIA_BACKEND_LIST)): the backends are datachannel and webrtc)
endif
MEDIA_DATACHANNEL := $(filter datachannel,$(MEDIA_BACKEND_LIST))
MEDIA_WEBRTC      := $(filter webrtc,$(MEDIA_BACKEND_LIST))

# The Cargo workspace is this repository's root (Cargo.toml here, the three
# crates as submodules). Every cargo call names its manifest; the target tree
# is CARGO_TARGET_DIR, exported absolute so the extension and archive rules
# and cargo agree on it wherever make runs.
CARGO_MANIFEST := $(TACKY_DIR)/Cargo.toml
# --locked on every cargo call: Cargo.lock is the pin, and a manifest edit
# that would re-resolve it inside a build (the gate's included) is an error
# rather than a lockfile quietly rewritten (the 2026-09-29 review, M5).
# CARGO_LOCKED= for the one run that means to update it.
CARGO_LOCKED  ?= --locked
CARGO_WS      := --manifest-path $(CARGO_MANIFEST) $(CARGO_LOCKED)
# The three crates are directories of this repository (plain directories with
# their history since 2026-09-29, ARCHITECTURE.md §9.1): the keyring (what
# remains of the storage crate since Tcl took SQLite, LOCALSTORE.md), the
# session (tacky-xmpp, another-xmpp-session until then) and the core, whose
# `ffi` module (src/ffi/, the crate another-xmpp-ffi until then) is the C ABI
# every host links, one Rust library: libtacky_core.a and libtacky_core.so.
TACKY_KEYRING_DIR := $(TACKY_DIR)/tacky-keyring
TACKY_XMPP_DIR    := $(TACKY_DIR)/tacky-xmpp
TACKY_CORE_DIR    := $(TACKY_DIR)/tacky-core
FFI_DIR           := $(TACKY_CORE_DIR)
OMEMO_DIR     := $(TACKY_DIR)/tacky-omemo
LIBOMEMO_DIR  := $(OMEMO_DIR)/third_party/libomemo-c
# Tcl extensions of our own (ROBOTS.md §7.1; ARCHITECTURE.md §9 for where
# each lives since 2026-09-29), all stubs-linked:
#   ext/<name>        the bindings of this repository's own components --
#                     tackycore, tackykeyring, tackyxml, tackytls -- over the
#                     FFI, on the shared header layer in ext/common;
#   ext/sqlite3       the `sqlite3` Tcl package itself: SQLCipher's
#                     amalgamation and tclsqlite.c from the pinned tarball,
#                     with our LibreSSL provider (LOCALSTORE.md §2);
#   tacky-omemo/tcl   tackyomemo, the binding beside the C library it binds;
#   tacky-media/tcl   rtc, the libdatachannel binding, beside the a/v stack;
#   ext/tclcrypto/ ext/tclemnotify/
#                     general-purpose extensions, each a directory with its own
#                     Makefile and suite that needs nothing of Tacky's (future
#                     repositories of their own); built here through those
#                     Makefiles.
EXT_SRC         := $(TACKY_DIR)/ext
EXT_COMMON      := $(EXT_SRC)/common
TACKYOMEMO_TCL  := $(TACKY_DIR)/tacky-omemo/tcl
TCLCRYPTO_DIR   := $(TACKY_DIR)/ext/tclcrypto
TCLEMNOTIFY_DIR := $(TACKY_DIR)/ext/tclemnotify
EXT_DIR         := $(TACKY_DIR)/ext-tcl9
# The C ABI header, generated from the Rust by `headers` and checked in.
FFI_HEADER    := $(FFI_DIR)/include/tacky_ffi.h

# a/v. tacky-media's sources and the pinned upstreams (see its README),
# built into ext-tcl9/{rtc,rtcma,rtcmv}. These are Tcl 9 extensions and use
# the Tcl 9 headers and stub library, like the whole tree (ROBOTS.md §9). The
# bindings' own find_library(tclstub) cannot see a versioned libtclstub9.0.a,
# hence the explicit paths.
RTC_TP        := $(MEDIA_DIR)/third_party
LIBDC_SRC     := $(RTC_TP)/libdatachannel
# The libdatachannel binding is ours (ROBOTS.md §10.113): tacky-media/tcl,
# beside the libdatachannel it binds, its own CMake project; the audio and
# video engines beside it (both were submodules of another-rtc until
# 2026-09-29, and are directories with their history now).
RTC_TCL_SRC   := $(MEDIA_DIR)/tcl
RTCMA_SRC     := $(MEDIA_DIR)/rtc-ma
RTCMV_SRC     := $(MEDIA_DIR)/rtc-mv
# Their sources, so an edit under tacky-media/ rebuilds the extension: cmake's
# own graph only helps once make has decided to run it at all.
RTC_TCL_SRCS  := $(wildcard $(RTC_TCL_SRC)/*.c $(RTC_TCL_SRC)/*/*.c $(RTC_TCL_SRC)/*/*.h)
RTCMA_SRCS    := $(wildcard $(RTCMA_SRC)/*/*.c $(RTCMA_SRC)/*/*.h)
RTCMV_SRCS    := $(wildcard $(RTCMV_SRC)/*/*.c $(RTCMV_SRC)/*/*.h)
# The two third-party tarballs, fetched by checksum into MEDIA_DL the way
# LibreSSL is (they were checked in under another-rtc/third_party until
# 2026-09-29).
MEDIA_DL      ?= $(TACKY_DIR)/_build/dl
override MEDIA_DL := $(abspath $(MEDIA_DL))
OPUS_VER      := 1.6.1
OPUS_URL      := https://downloads.xiph.org/releases/opus/opus-$(OPUS_VER).tar.gz
OPUS_TAR      := $(MEDIA_DL)/opus-$(OPUS_VER).tar.gz
OPUS_SHA256   := 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
# libvpx (VP8) for rtc-mv, bundled statically the way opus is into rtcma.
# Its configure wants nasm or yasm for the x86 assembly; a machine without
# either gets the C-only `generic-gnu` target, which encodes slower but builds.
VPX_VER       := 1.15.2
VPX_URL       := https://github.com/webmproject/libvpx/archive/refs/tags/v$(VPX_VER).tar.gz
VPX_TAR       := $(MEDIA_DL)/libvpx-$(VPX_VER).tar.gz
VPX_SHA256    := 26fcd3db88045dee380e581862a6ef106f49b74b6396ee95c2993a260b4636aa
VPX_TARGET    ?= $(if $(shell command -v nasm yasm 2>/dev/null),,generic-gnu)
# The media build tree (another-rtc/build until 2026-09-29; the old RTC_BUILD
# name is not read, so a tree configured against the old sources is never
# handed to cmake again).
MEDIA_BUILD   ?= $(TACKY_DIR)/_build/media
# (made absolute below, with the other build trees)
RTC_PREFIX    := $(abspath $(MEDIA_BUILD)/prefix)
OPUS_SRC      := $(abspath $(MEDIA_BUILD)/opus-$(OPUS_VER))
VPX_SRC       := $(abspath $(MEDIA_BUILD)/libvpx-$(VPX_VER))
# libdatachannel's export names OpenSSL::SSL without finding it; this runs
# find_package(OpenSSL) after each binding's project() (see the file).
AV_PROJECT_INCLUDE := $(abspath $(MEDIA_DIR)/find-openssl.cmake)

# The machine's Tcl 9, for the shared extensions and the suites (the archive's
# interpreter is the one tcl.mk builds, and is not this). The build
# images state theirs in the environment (docker/linux.Dockerfile:
# ANOTHER_IM_TCLSH9 and the two beside it), so a plain `make` there finds
# Debian's 9.0, which is also the default: the one interpreter (ROBOTS.md §2.2).
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)

# CARGO_PROFILE picks the Rust build the extensions and the archive link:
# debug for iteration, release for a shippable ext-tcl9/ and libtacky.a.
CARGO_PROFILE ?= debug
CARGO_TARGET_DIR ?= $(TACKY_DIR)/target
override CARGO_TARGET_DIR := $(abspath $(CARGO_TARGET_DIR))
export CARGO_TARGET_DIR
RUST_TARGET   := $(CARGO_TARGET_DIR)/$(CARGO_PROFILE)
CARGO_FLAGS   := $(if $(filter release,$(CARGO_PROFILE)),--release,)
TCLEXT_CFLAGS := -std=c11 -O2 -fPIC -fvisibility=hidden -DUSE_TCL_STUBS \
                 -I$(TCL9_INCLUDE) -I$(EXT_COMMON) -Wall -Wextra -Werror
# The optimisation the standalone extensions' Makefiles are handed (their
# OPT); coverage-c replaces it.
TCLEXT_OPT    ?= -O2
# CMake 4 refuses projects whose cmake_minimum_required predates 3.5, and the
# libdatachannel submodules and opus do. The env form reaches the
# ExternalProject sub-builds too, where a -D flag would not.
RTC_CMAKE_ENV := CMAKE_POLICY_VERSION_MINIMUM=3.5

# Every build tree below is overridable, and that is what lets a containerised
# build run over this same checkout without meeting a host-native build in it:
# CMake refuses a cache whose source directory differs from the one it was
# created in, and objects of two glibcs must not mix. docker/in-image-linux.sh
# points all of them into build-linux/. What stays shared, because neither
# tcl.mk nor the Makefile can place it elsewhere, is
# {libtacky.a,dist/,ext-tcl9/}; a container run therefore replaces those, and
# the next host build remakes them.
OMEMO_BUILD    ?= $(OMEMO_DIR)/build
LIBOMEMO_BUILD ?= $(LIBOMEMO_DIR)/build
# Absolute, like CARGO_TARGET_DIR: the archive rules name these outputs
# through $(abspath), and make matches a prerequisite to a rule by its text.
override OMEMO_BUILD    := $(abspath $(OMEMO_BUILD))
override LIBOMEMO_BUILD := $(abspath $(LIBOMEMO_BUILD))
override MEDIA_BUILD    := $(abspath $(MEDIA_BUILD))

CARGO         ?= cargo
CMAKE         ?= cmake
NINJA         ?= ninja
CTEST         ?= ctest
BUILD_TYPE    ?= Release
JOBS          ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))  # every thread but one, for every build and test (the user, 2026-09-25)

# The crypto library (`libressl`), named up here because rules above its
# section list it as a prerequisite, and make expands a prerequisite list
# where it reads it.
LIBRESSL_VER    := 4.3.2
LIBRESSL_SHA256 := edf01aee24c65d69e6a9efcb9d44bcda682ff9d4f3bbbd95e794e1dfa90847b5
LIBRESSL_BUILD  ?= $(TACKY_DIR)/_build/libressl
override LIBRESSL_BUILD := $(abspath $(LIBRESSL_BUILD))
LIBRESSL_PREFIX := $(LIBRESSL_BUILD)/prefix
LIBRESSL_TAR    := $(LIBRESSL_BUILD)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SRC    := $(LIBRESSL_BUILD)/libressl-$(LIBRESSL_VER)
LIBRESSL_LIB    := $(LIBRESSL_PREFIX)/lib/libssl.a
# What every cmake that finds OpenSSL is told. The INCLUDE_DIR and the two
# LIBRARY entries are FindOpenSSL's own cache variables, set outright: with
# OPENSSL_ROOT_DIR alone, a build tree configured before the move keeps the
# distribution's paths it cached, compiles against OpenSSL 3's headers and
# links LibreSSL -- a tackyomemo.so that will not load, "undefined symbol:
# EVP_PKEY_CTX_set1_hkdf_salt", a function in OpenSSL 3 and a macro here.
LIBRESSL_CMAKE_FLAGS := -DOPENSSL_ROOT_DIR=$(LIBRESSL_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(LIBRESSL_PREFIX)/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(LIBRESSL_PREFIX)/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(LIBRESSL_PREFIX)/lib/libssl.a
# Exported for every cmake run below whose find_package(OpenSSL) goes
# through pkg-config or the root variable. Not for the cross archives
# (android-lib, ios-lib, win-lib in the Makefile): those take their LibreSSL
# from the caller's android.mk, ios.mk or windows.mk, which is why each of
# those is a file of its own rather than targets in build.mk. No Rust crate
# links LibreSSL since the storage crate went (2026-09-29): the session's TLS
# is rustls, the keyring is pure Rust.
ifeq (,$(filter android-lib ios-lib win-lib,$(MAKECMDGOALS)))
export OPENSSL_ROOT_DIR    := $(LIBRESSL_PREFIX)
export OPENSSL_LIB_DIR     := $(LIBRESSL_PREFIX)/lib
export OPENSSL_INCLUDE_DIR := $(LIBRESSL_PREFIX)/include
export PKG_CONFIG_PATH     := $(LIBRESSL_PREFIX)/lib/pkgconfig$(if $(PKG_CONFIG_PATH),:$(PKG_CONFIG_PATH))
endif

# SQLCipher (`sqlite3`), pinned the way LibreSSL is: the release tarball by
# version and checksum, fetched into SQLCIPHER_BUILD when missing (the
# superproject's tools/flatpak-sources.py stages it for the offline builds).
# It is the whole SQLite tree as SQLCipher forks it, so src/tclsqlite.c is in
# it and `make sqlite3.c` (a tclsh generates it: TCLSH9) produces the
# amalgamation with the codec. 4.14.0 is the release
# ext/sqlite3/sqlcipher_libressl.c was read against -- its provider table is
# that release's crypto.h -- and the amalgamation rule refuses another. The
# variables are named up here for the same reason LibreSSL's are: the
# Makefile's static rules list the amalgamation as a prerequisite.
SQLCIPHER_VER    := 4.14.0
SQLCIPHER_SHA256 := 67fb27e967a4a6968c0905691c89c908e7250dddc581b887c19ef981c737e473
SQLCIPHER_URL    := https://github.com/sqlcipher/sqlcipher/archive/refs/tags/v$(SQLCIPHER_VER).tar.gz
SQLCIPHER_BUILD  ?= $(TACKY_DIR)/_build/sqlcipher
override SQLCIPHER_BUILD := $(abspath $(SQLCIPHER_BUILD))
SQLCIPHER_TAR    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER).tar.gz
SQLCIPHER_SRC    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER)
SQLCIPHER_AMALG  := $(SQLCIPHER_SRC)/sqlite3.c
SQLCIPHER_TCLSRC := $(SQLCIPHER_SRC)/src/tclsqlite.c
SQLITE3_PROVIDER := $(EXT_SRC)/sqlite3/sqlcipher_libressl.c
# What the amalgamation, tclsqlite.c and the provider are compiled with, in
# every build of the package (the shared object here, the static archives in
# the Makefile, native and cross); the wasm worker compiles the same two
# files without the codec, the provider and LibreSSL (LOCALSTORE.md §2).
#   SQLITE_HAS_CODEC, TEMP_STORE=2, THREADSAFE=1, EXTRA_INIT/EXTRA_SHUTDOWN:
#     what SQLCipher 4.14 #errors without.
#   SQLCIPHER_CRYPTO_CUSTOM: our provider fills the table (no OpenSSL 3 EVP_MAC).
#   SQLITE_OMIT_CODEC_FROM_TCL: tclsqlite.c's `-key` option and `rekey`
#     method go; they keyed every `sqlite3 db` (an error log on each
#     plaintext open) and read the key into an int under Tcl 9 (an 8-byte
#     store into 4). The key is `PRAGMA key` / `PRAGMA rekey`, LOCALSTORE §2.
#   SQLCIPHER_OMIT_DEFAULT_LOGGING: nothing on stderr unless a connection
#     asks (`PRAGMA cipher_log_level`); the store reports a wrong key itself.
#   SQLITE_DQS=0: no double-quoted string literals. FTS5 for the history.
#   HAVE_STDINT_H: SQLCipher's xoshiro uses uint64_t and the amalgamation
#     includes <stdint.h> only when told (its own configure does).
SQLCIPHER_CFLAGS := -DSQLITE_HAS_CODEC -DSQLITE_TEMP_STORE=2 -DSQLITE_THREADSAFE=1 -DSQLITE_DQS=0 \
                    -DSQLITE_ENABLE_FTS5 \
                    -DSQLITE_EXTRA_INIT=sqlcipher_extra_init -DSQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown \
                    -DSQLCIPHER_CRYPTO_CUSTOM=sqlcipher_libressl_setup \
                    -DSQLITE_OMIT_CODEC_FROM_TCL -DSQLCIPHER_OMIT_DEFAULT_LOGGING -DHAVE_STDINT_H=1

.PHONY: rust omemo libomemo av libdatachannel libdatachannel-static rtc rtcma rtcmv \
        sqlite3 tackykeyring tackyxml tackytls tls-test-server tackycore tclcrypto tackyomemo libressl sqlcipher-sources libtacky \
        floor floor-test floor-clean floor-distclean \
        test-rust test-rust-full test-omemo test-media test-rtc test-media-audio test-media-video test-media-webrtc test-sqlite3 test-tackykeyring test-tackyxml test-tackytls test-tackycore \
        test-tclcrypto test-libressl test-tackyomemo test-tclemnotify test-tclemnotify-native \
        test-tacky test-tacky-prosody test-tacky-ejabberd test-integration test-tackyd-json test-lib \
        headers check-headers doc check-api gen-api

## floor: everything under the archive that a machine's own Tcl can load --
##   the crates, tacky-omemo, the a/v stack, the shared extensions in
##   ext-tcl9/, and the load check. What build.mk's `all` and this
##   repository's `make` build before the archive itself.
floor: rust omemo media sqlite3 tackykeyring tackyxml tackytls tackycore tclcrypto tackyomemo another-tacky

## rust: the keyring, session and core crates
##   Pure Rust and rustls: nothing here reads the LibreSSL prefix since the
##   storage crate went (2026-09-29).
rust:
	$(CARGO) build $(CARGO_WS) --workspace

## libomemo: the ratchet backend, vendored
libomemo: $(LIBOMEMO_BUILD)/src/libomemo-c.a

$(LIBOMEMO_BUILD)/src/libomemo-c.a:
	@test -d $(LIBOMEMO_DIR) || { \
	  echo "error: $(LIBOMEMO_DIR) is missing. Clone it:"; \
	  echo "  git clone --depth 1 --branch v0.5.1 \\"; \
	  echo "      https://github.com/dino/libomemo-c.git $(LIBOMEMO_DIR)"; \
	  exit 1; }
	$(CMAKE) -S $(LIBOMEMO_DIR) -B $(LIBOMEMO_BUILD) -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    -DCMAKE_C_FLAGS="-I$(abspath $(OMEMO_DIR)/third_party/protobuf-c-runtime)"
	$(NINJA) -C $(LIBOMEMO_BUILD) -j $(JOBS)
	# ninja leaves an unchanged archive's mtime alone, so make saw it older
	# than a prerequisite for ever and every recursive make rebuilt it again,
	# racing a parallel one; the touch records that the rule ran.
	touch $@

## omemo: dual-stack OMEMO (needs libomemo)
omemo: $(OMEMO_BUILD)/libtacky-omemo.a

# One cmake tree, two archives the extensions and libtacky.a merge (the
# library and the vendored protobuf-c runtime), hence the grouped target.
# LibreSSL among the inputs, so a tree whose archive predates the crypto
# library is reconfigured over it (with LIBRESSL_CMAKE_FLAGS) rather than
# kept.
$(OMEMO_BUILD)/libtacky-omemo.a $(OMEMO_BUILD)/libprotobuf-c-runtime.a &: $(OMEMO_DIR)/CMakeLists.txt $(wildcard $(OMEMO_DIR)/src/*.c) $(wildcard $(OMEMO_DIR)/src/*.h) $(OMEMO_DIR)/include/tacky_omemo.h $(LIBOMEMO_BUILD)/src/libomemo-c.a $(LIBRESSL_LIB)
	$(CMAKE) -S $(OMEMO_DIR) -B $(OMEMO_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    $(LIBRESSL_CMAKE_FLAGS) \
	    -DLIBOMEMO_C_ARCHIVE=$(abspath $(LIBOMEMO_BUILD))/src/libomemo-c.a
	$(NINJA) -C $(OMEMO_BUILD) -j $(JOBS)
	touch $(OMEMO_BUILD)/libtacky-omemo.a $(OMEMO_BUILD)/libprotobuf-c-runtime.a

## media: the media backends MEDIA_BACKENDS names that build here -- for
##   datachannel, libdatachannel and then the three native extensions in
##   ext-tcl9/{rtc,rtcma,rtcmv}; webrtc is platforms/webrtc.mk's (`make webrtc`)
.PHONY: media media-datachannel media-sources
media: $(if $(MEDIA_DATACHANNEL),media-datachannel)
media-datachannel: rtc rtcma rtcmv
# The old name of `media-datachannel`, kept for the scripts that say it.
av: media-datachannel

# libdatachannel is the pinned submodule; a clone that skipped it gets the
# command rather than a cmake error three directories deep.
define MEDIA_MISSING
	@echo "error: $(1) is missing: libdatachannel is the submodule tacky-media/third_party/libdatachannel."; \
	 echo "    git submodule update --init --recursive tacky-media/third_party/libdatachannel"; \
	 exit 1
endef
$(LIBDC_SRC)/CMakeLists.txt:
	$(call MEDIA_MISSING,$@)

# The tree the native builds compile: the submodule hard-linked into
# MEDIA_BUILD and patches/libdatachannel-*.patch applied there (each says
# what it fixes; patch replaces a file rather than writing through the link,
# so the submodule stays clean). A new patch rebuilds it, and the libraries
# configured from it start their cmake build trees afresh. The stamp
# .tacky-patched is made only once every patch applied, so a failed or
# partial patch leaves no target make would take as up to date (the copied
# CMakeLists.txt is the submodule's own inode and keeps its mtime).
LIBDC_PATCHES   := $(sort $(wildcard $(TACKY_DIR)/patches/libdatachannel-*.patch))
LIBDC_BUILD_SRC := $(abspath $(MEDIA_BUILD))/libdatachannel-src
LIBDC_BUILD_STAMP := $(LIBDC_BUILD_SRC)/.tacky-patched
$(LIBDC_BUILD_STAMP): $(LIBDC_SRC)/CMakeLists.txt $(LIBDC_PATCHES)
	rm -rf $(LIBDC_BUILD_SRC) $(MEDIA_BUILD)/libdatachannel $(MEDIA_BUILD)/static/libdatachannel
	mkdir -p $(MEDIA_BUILD)
	cp -al $(abspath $(LIBDC_SRC)) $(LIBDC_BUILD_SRC)
	for p in $(LIBDC_PATCHES); do patch -p1 -s -d $(LIBDC_BUILD_SRC) < $$p || exit 1; done
	touch $@

## webrtc: the webrtc backend's library, dist/libtacky_webrtc.so, when
##   MEDIA_BACKENDS names webrtc (platforms/webrtc.mk linux-so: the pinned
##   libwebrtc prebuilt and Chromium's clang are fetched by checksum, the
##   wrapper is compiled against the bundled interpreter's prefix)
.PHONY: webrtc
# That file's variables (WEBRTC_PREBUILT, WEBRTC_TCL_PREFIX, WEBRTC_BUILD, ...)
# reach it from the command line, as the gate passes them.
webrtc:
	$(if $(MEDIA_WEBRTC),$(MAKE) -C $(TACKY_DIR) -f platforms/webrtc.mk linux-so JOBS=$(JOBS),@echo "webrtc: MEDIA_BACKENDS does not name webrtc")

# Every tarball this file downloads, one way (the 2026-09-29 review, M2 and
# H2): curl -f, so an HTTP error page is a failure and not a file; into
# <target>.part, checked, and only then moved to the name the unpack rules
# look for, so a download that fails its checksum never becomes a tarball the
# next run builds. TCL_OFFLINE=1 -- tcl.mk's switch, which the Flatpak
# manifests set -- turns a missing tarball into a named error rather than a
# curl failure inside a sandbox with no network: the staging
# (tools/flatpak-sources.py in the superproject) missed a pin.
#   $(call fetch,URL,SHA256)
define fetch
	@if [ "$(TCL_OFFLINE)" = 1 ]; then \
	    echo "deps.mk: TCL_OFFLINE=1, but $@ is not there: the offline build's sources lack it" >&2; exit 1; fi
	mkdir -p $(@D)
	rm -f $@.part
	curl -fsSL -o $@.part $(1)
	echo "$(2)  $@.part" | sha256sum -c --quiet - || { rm -f $@.part; exit 1; }
	mv $@.part $@
endef

## media-sources: fetch the opus and libvpx tarballs by checksum into MEDIA_DL
##   (a prerequisite of whatever unpacks them; the cross builds and the
##   Flatpak staging ask for it by name)
media-sources: $(OPUS_TAR) $(VPX_TAR)

$(VPX_TAR):
	$(call fetch,$(VPX_URL),$(VPX_SHA256))
$(OPUS_TAR):
	$(call fetch,$(OPUS_URL),$(OPUS_SHA256))

## libdatachannel: WebRTC core, shared, against the tree's LibreSSL
##   Installed to MEDIA_BUILD/prefix so the two bindings find it via
##   find_package(LibDataChannel); the .so is then copied beside rtc.so.
libdatachannel: $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake

$(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake: $(LIBDC_BUILD_STAMP) $(LIBRESSL_LIB)
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(MEDIA_BUILD)/libdatachannel -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_INSTALL_PREFIX=$(RTC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(LIBRESSL_CMAKE_FLAGS) \
	    -DBUILD_SHARED_LIBS=ON -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/libdatachannel -j $(JOBS) install
	# cmake leaves an unchanged config file's stamp alone, which would keep
	# what links the library (the rtc binding's copy) from seeing a rebuild.
	touch $@

## libdatachannel-static: the same library as static archives, for libtacky.a
##   The bundled interpreter cannot dlopen anything, so the a/v extensions go
##   into the archive as static packages (ROBOTS.md §7.5), and that needs
##   libdatachannel and its vendored juice, srtp2 and usrsctp as .a files.
##   Position-independent, because anotherim-desktop is a PIE. Same LibreSSL as the
##   shared build; the archive already carries its libssl.a and libcrypto.a.
LIBDC_STATIC_PREFIX := $(abspath $(MEDIA_BUILD)/static/prefix)
LIBDC_STATIC_CONFIG := $(LIBDC_STATIC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
libdatachannel-static: $(LIBDC_STATIC_CONFIG)

$(LIBDC_STATIC_CONFIG): $(LIBDC_BUILD_STAMP) $(LIBRESSL_LIB)
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(MEDIA_BUILD)/static/libdatachannel -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_INSTALL_PREFIX=$(LIBDC_STATIC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(LIBRESSL_CMAKE_FLAGS) \
	    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/static/libdatachannel -j $(JOBS) install
	# cmake leaves an unchanged config file's stamp alone, which would keep
	# what links the library (the rtc binding's copy) from seeing a rebuild.
	touch $@

## rtc: the `rtc` Tcl 9 extension (tacky-media/tcl, the libdatachannel binding) -> ext-tcl9/rtc/
##   RUNPATH is $ORIGIN, so libdatachannel.so is found beside rtc.so wherever
##   the directory ends up, instead of at the absolute path it was built from.
rtc: $(EXT_DIR)/rtc/rtc.so

# Depends on the installed config file, not the PHONY `libdatachannel`: a PHONY
# prerequisite forces the copy step to re-run on every make.
$(EXT_DIR)/rtc/rtc.so: $(RTC_TCL_SRC)/CMakeLists.txt $(RTC_TCL_SRCS) $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(MEDIA_BUILD)/rtc -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN'
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/rtc -j $(JOBS) rtc_tcl
	mkdir -p $(EXT_DIR)/rtc
	rm -f $(EXT_DIR)/rtc/libdatachannel.so*
	cp -a $(RTC_PREFIX)/lib/libdatachannel.so* $(EXT_DIR)/rtc/
	cp $(MEDIA_BUILD)/rtc/tcl/rtc.so $(MEDIA_BUILD)/rtc/tcl/pkgIndex.tcl $(EXT_DIR)/rtc/
	touch $@

## rtcma: the `rtcma` Tcl 9 extension (rtc-ma, Opus bundled) -> ext-tcl9/rtcma/
##   Also links libdatachannel, so its RUNPATH is $ORIGIN/../rtc.
rtcma: $(EXT_DIR)/rtcma/rtcma.so

$(OPUS_SRC)/CMakeLists.txt: $(OPUS_TAR)
	@echo "$(OPUS_SHA256)  $(OPUS_TAR)" | sha256sum -c --quiet -
	mkdir -p $(MEDIA_BUILD)
	tar xzf $(OPUS_TAR) -C $(MEDIA_BUILD)
	touch $@

$(EXT_DIR)/rtcma/rtcma.so: $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(MEDIA_BUILD)/rtcma -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/rtcma -j $(JOBS) rtcma_tcl
	mkdir -p $(EXT_DIR)/rtcma
	cp $(MEDIA_BUILD)/rtcma/tcl/rtcma.so $(MEDIA_BUILD)/rtcma/tcl/pkgIndex.tcl $(EXT_DIR)/rtcma/
	touch $@

## rtcmv: the `rtcmv` Tcl 9 extension (rtc-mv, libvpx bundled) -> ext-tcl9/rtcmv/
##   VP8 video to go with rtcma's audio: camera (V4L2) -> encode -> RTP, and
##   RTP -> decode -> a frame stream (Unix socket) the front end connects to.
##   libdatachannel is shared beside rtc.so, so RUNPATH is $ORIGIN/../rtc as
##   for rtcma.
rtcmv: $(EXT_DIR)/rtcmv/rtcmv.so

$(VPX_SRC)/configure: $(VPX_TAR)
	@echo "$(VPX_SHA256)  $(VPX_TAR)" | sha256sum -c --quiet -
	mkdir -p $(MEDIA_BUILD)
	tar xzf $(VPX_TAR) -C $(MEDIA_BUILD)
	touch $@

$(EXT_DIR)/rtcmv/rtcmv.so: $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(MEDIA_BUILD)/rtcmv -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    -DRTCMV_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/rtcmv -j $(JOBS) rtcmv_tcl
	mkdir -p $(EXT_DIR)/rtcmv
	cp $(MEDIA_BUILD)/rtcmv/tcl/rtcmv.so $(MEDIA_BUILD)/rtcmv/tcl/pkgIndex.tcl $(EXT_DIR)/rtcmv/
	touch $@

## sqlite3: the `sqlite3` Tcl package, SQLCipher over LibreSSL -> ext-tcl9/sqlite3/
##   Tcl owns SQLite (the user's ruling, 2026-09-29; LOCALSTORE.md §2): the
##   SQLCipher amalgamation and its tclsqlite.c from the pinned tarball,
##   compiled with SQLCIPHER_CFLAGS and our provider
##   ext/sqlite3/sqlcipher_libressl.c against the LibreSSL prefix, into one
##   shared object that depends on nothing but the Tcl stubs (libcrypto.a is
##   linked in and its symbols hidden). The package version is the
##   amalgamation's SQLITE_VERSION, as tclsqlite.c provides it. Tcl's own
##   tarball ships a plain pkgs/sqlite3 (no codec); the interpreter build
##   leaves it out, and this is the only `sqlite3` package anywhere.
##   The key is `PRAGMA key = "x'<64 hex>'"`; `-key` is compiled out (see
##   SQLCIPHER_CFLAGS).
sqlite3: $(EXT_DIR)/sqlite3/sqlite3.so

## sqlcipher-sources: fetch and unpack SQLCipher and generate the amalgamation
##   without building the package (what the offline builds stage)
sqlcipher-sources: $(SQLCIPHER_AMALG)

$(SQLCIPHER_TAR):
	$(call fetch,$(SQLCIPHER_URL),$(SQLCIPHER_SHA256))

# configure is SQLCipher's autosetup: it wants a full tclsh path for the code
# generation, and the tempstore and fts5 switches only shape the Makefile it
# writes (which nothing here uses beyond `sqlite3.c`); the flags that matter
# are SQLCIPHER_CFLAGS at compile time. The version check is the provider's
# pin: a bump of SQLCIPHER_VER is a re-read of sqlcipher_libressl.c against
# the new crypto.h, not a silent layout mismatch.
# SQLCIPHER_TCLSH is the tclsh that runs the code generation: the machine's
# Tcl 9 here; the Makefile hands it the one tcl.mk builds when the machine has
# none (a Flatpak SDK: the 2026-09-29 review, H2), and names that one as a
# prerequisite then.
SQLCIPHER_TCLSH ?= $(TCLSH9)
$(SQLCIPHER_AMALG): $(SQLCIPHER_TAR)
	rm -rf $(SQLCIPHER_SRC)
	tar xzf $(SQLCIPHER_TAR) -C $(SQLCIPHER_BUILD)
	cd $(SQLCIPHER_SRC) && ./configure --with-tclsh=$$(command -v $(SQLCIPHER_TCLSH)) \
	    --with-tempstore=yes --fts5 > configure.log
	$(MAKE) -C $(SQLCIPHER_SRC) sqlite3.c > $(SQLCIPHER_SRC)/amalgamation.log
	@grep -q '^#define CIPHER_VERSION_NUMBER $(SQLCIPHER_VER)$$' $@ || { \
	    echo "sqlcipher: $@ is not SQLCipher $(SQLCIPHER_VER); ext/sqlite3/sqlcipher_libressl.c is written against that release's crypto.h"; \
	    rm -f $@; exit 1; }

SQLITE3_TCL9_OBJ := $(SQLCIPHER_BUILD)/tcl9
# -std=c11 -O2 -fPIC and the Tcl stubs as TCLEXT_CFLAGS, without its
# -Wall -Wextra -Werror (the amalgamation is not ours to make warning-free)
# and without -fvisibility=hidden for tclsqlite.c, whose Sqlite3_Init is
# declared with Tcl's EXTERN (plain `extern` for a stubs build) and has to
# stay exported; the amalgamation and the provider are hidden, and the
# linker hides everything from the archives (--exclude-libs), so the .so
# exports the package's entry points and nothing of libcrypto.
SQLITE3_CFLAGS := -std=c11 -O2 -fPIC -DUSE_TCL_STUBS -I$(TCL9_INCLUDE) -I$(SQLCIPHER_SRC) \
                  -I$(LIBRESSL_PREFIX)/include $(SQLCIPHER_CFLAGS)

$(EXT_DIR)/sqlite3/sqlite3.so: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(LIBRESSL_LIB)
	mkdir -p $(EXT_DIR)/sqlite3 $(SQLITE3_TCL9_OBJ)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -c -o $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_CFLAGS) -c -o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -Wall -Wextra -Werror -c -o $(SQLITE3_TCL9_OBJ)/sqlcipher_libressl.o $(SQLITE3_PROVIDER)
	$(CC) -shared -o $@ $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLITE3_TCL9_OBJ)/sqlcipher_libressl.o \
	    $(LIBRESSL_PREFIX)/lib/libcrypto.a $(TCL9_STUB) -lpthread -lm -ldl -Wl,--exclude-libs,ALL
	printf 'package ifneeded sqlite3 %s [list load [file join $$dir sqlite3[info sharedlibextension]] Sqlite3]\n' \
	    "$$(sed -n 's/^#define SQLITE_VERSION *"\([^"]*\)".*/\1/p' $(SQLCIPHER_AMALG))" \
	    > $(EXT_DIR)/sqlite3/pkgIndex.tcl

## tackykeyring: the `tackykeyring` Tcl 9 extension over tacky-keyring -> ext-tcl9/tackykeyring/
##   The keyring's C ABI (tacky_keyring_call: one stateless JSON call per
##   method, LOCALSTORE.md §3) as a Tcl command. See ext/tackykeyring/
##   tackykeyring.c and tacky-core/src/ffi/keyring.rs. Replaces
##   tackystorage (2026-09-29): the store itself is the sqlite3 package.
##
##   The Rust-backed extensions (tackykeyring, tackyxml, tackytls, tackycore) link ONE shared copy of the FFI
##   crate, the cdylib cargo already emits, kept beside tackykeyring.so with an
##   $ORIGIN RUNPATH. Statically linking the .a into each .so gave the process
##   two copies of the Rust library, and a handle boxed by one was read
##   through the other's layout: a segfault the first time a session took -store.
##   The bundled libtacky.a build merges the .a once and has no such split.
tackykeyring: $(EXT_DIR)/tackykeyring/tackykeyring.so

RUST_FFI_SO   := $(RUST_TARGET)/libtacky_core.so
RUST_FFI_SRCS := $(wildcard $(TACKY_CORE_DIR)/src/*.rs $(TACKY_CORE_DIR)/src/ffi/*.rs) $(wildcard $(TACKY_KEYRING_DIR)/src/*.rs) \
                 $(wildcard $(TACKY_XMPP_DIR)/src/*.rs $(TACKY_XMPP_DIR)/src/*/*.rs) \
                 $(TACKY_CORE_DIR)/Cargo.toml $(TACKY_XMPP_DIR)/Cargo.toml $(TACKY_KEYRING_DIR)/Cargo.toml \
                 $(CARGO_MANIFEST) $(TACKY_DIR)/Cargo.lock

$(RUST_TARGET)/libtacky_core.a $(RUST_FFI_SO) &: $(RUST_FFI_SRCS)
	$(CARGO) build $(CARGO_WS) $(CARGO_FLAGS) -p tacky-core

$(EXT_DIR)/tackykeyring/libtacky_core.so: $(RUST_FFI_SO)
	mkdir -p $(EXT_DIR)/tackykeyring
	cp -f $< $@

# The C ABI header the Rust-backed extensions include is checked in
# and not a prerequisite here: naming it would run `headers` (cbindgen, which
# the build images lack) whenever a .rs file is newer, and `check-headers` is
# the guard that it matches the Rust.
# lib/tackykeyring/pkgIndex.tcl registers the *static* package and is inert outside a
# zipfs image, so a checkout needs an index of its own -- as every other
# extension here has (the one tackystorage lacked until 2026-09-18, when a
# `make clean && make all` could not produce a loadable tree).
$(EXT_DIR)/tackykeyring/tackykeyring.so: $(EXT_SRC)/tackykeyring/tackykeyring.c $(EXT_SRC)/tackykeyring/tackykeyring.h $(EXT_COMMON)/another_tcl.h $(EXT_COMMON)/atcl_json.h $(EXT_DIR)/tackykeyring/libtacky_core.so
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackykeyring -o $@ $(EXT_SRC)/tackykeyring/tackykeyring.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN'
	printf 'package ifneeded tackykeyring 0.1 [list load [file join $$dir tackykeyring[info sharedlibextension]] Tackykeyring]\n' \
	    > $(EXT_DIR)/tackykeyring/pkgIndex.tcl

## tackyxml: the `tackyxml` Tcl 9 extension -> ext-tcl9/tackyxml/
##   The XML boundary, tacky::xml::parse / tacky::xml::write: the XML a
##   stanza carries, through the minidom the wire uses. Same shared Rust
##   library as tackykeyring (RUNPATH $ORIGIN/../tackykeyring). See
##   ext/tackyxml/tackyxml.c. Half of the `axs` extension until 2026-09-29.
tackyxml: $(EXT_DIR)/tackyxml/tackyxml.so

$(EXT_DIR)/tackyxml/tackyxml.so: $(EXT_SRC)/tackyxml/tackyxml.c $(EXT_SRC)/tackyxml/tackyxml.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(EXT_DIR)/tackykeyring/libtacky_core.so
	mkdir -p $(EXT_DIR)/tackyxml
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackyxml -o $@ $(EXT_SRC)/tackyxml/tackyxml.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN/../tackykeyring'
	printf 'package ifneeded tackyxml 0.1 [list load [file join $$dir tackyxml[info sharedlibextension]] Tackyxml]\n' \
	    > $(EXT_DIR)/tackyxml/pkgIndex.tcl

## tackytls: the `tackytls` Tcl 9 extension -> ext-tcl9/tackytls/
##   TLS as a Tcl stacked channel (tacky::tls::import/socket/handshake/
##   status, HTTP-TCL.md §2) over tacky-core's sans-io rustls object
##   (tacky_tls_*, src/ffi/tls.rs): the transport of lib/tackyhttp's https,
##   with the XMPP connection's roots. Same shared Rust library (RUNPATH
##   $ORIGIN/../tackykeyring). See ext/tackytls/tackytls.c.
tackytls: $(EXT_DIR)/tackytls/tackytls.so

$(EXT_DIR)/tackytls/tackytls.so: $(EXT_SRC)/tackytls/tackytls.c $(EXT_SRC)/tackytls/tackytls.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(EXT_DIR)/tackykeyring/libtacky_core.so
	mkdir -p $(EXT_DIR)/tackytls
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackytls -o $@ $(EXT_SRC)/tackytls/tackytls.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN/../tackykeyring'
	printf 'package ifneeded tackytls 0.1 [list load [file join $$dir tackytls[info sharedlibextension]] Tackytls]\n' \
	    > $(EXT_DIR)/tackytls/pkgIndex.tcl

## tls-test-server: the HTTPS peer of the tackytls and tackyhttp suites (the
##   latter is tests/taco/test_tackyhttp.tcl, lib/tackyhttp's)
##   (tacky-core/examples/tls_test_server.rs) -> $(TLS_TEST_SERVER). Run as
##   `tls-test-server --cert PEM`: it writes its certificate to PEM, prints
##   `port N`, and exits when its stdin ends.
TLS_TEST_SERVER := $(RUST_TARGET)/examples/tls-test-server
tls-test-server:
	$(CARGO) build $(CARGO_WS) $(CARGO_FLAGS) -p tacky-core --example tls-test-server

## tackycore: the `tackycore` Tcl 9 extension over the core -> ext-tcl9/tackycore/
##   tacky-core's frames through two commands (`tacky::core call` and
##   `tacky::core poll`, plus open/destroy/store and the settings, tree and
##   decode conversions), the notify delivered on the Tcl event loop. What
##   lib/taco's conn drives since 2026-09-29. The core's C ABI (tacky_core_*) is in the same
##   shared Rust library as tackykeyring (RUNPATH $ORIGIN/../tackykeyring), header
##   tacky-core/include/tacky_core.h. See ext/tackycore/.
tackycore: $(EXT_DIR)/tackycore/tackycore.so

$(EXT_DIR)/tackycore/tackycore.so: $(EXT_SRC)/tackycore/tackycore.c $(EXT_SRC)/tackycore/tackycore.h \
                                   $(FFI_DIR)/include/tacky_core.h $(EXT_COMMON)/another_tcl.h $(EXT_COMMON)/atcl_json.h \
                                   $(EXT_DIR)/tackykeyring/libtacky_core.so
	mkdir -p $(EXT_DIR)/tackycore
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackycore -o $@ $(EXT_SRC)/tackycore/tackycore.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN/../tackykeyring'
	printf 'package ifneeded tackycore 0.1 [list load [file join $$dir tackycore[info sharedlibextension]] Tackycore]\n' \
	    > $(EXT_DIR)/tackycore/pkgIndex.tcl

## tclcrypto: the `tclcrypto` Tcl 9 extension -> ext-tcl9/tclcrypto/
##   ext/tclcrypto/ (standalone, its own Makefile): the push envelope's
##   X25519/HKDF-SHA256/AES-256-GCM and XEP-0158's hashcash, C over
##   LibreSSL's libcrypto, bytes in and bytes out, linked statically so the
##   .so depends only on the Tcl stubs. push.tcl and register.tcl are the
##   callers. It was `axcrypto`, over the FFI's Rust crypto, until
##   2026-09-29.
tclcrypto: $(EXT_DIR)/tclcrypto/tclcrypto.so

# What the standalone Makefiles are told: the Tcl 9 headers and stubs, the
# tree's LibreSSL, and an OPT a coverage build replaces.
TCLEXT_MAKE_FLAGS = TCL_INCLUDE=-I$(TCL9_INCLUDE) TCL_STUB_LIB=$(TCL9_STUB) TCLSH=$(TCLSH9) \
                    CRYPTO_CFLAGS=-I$(LIBRESSL_PREFIX)/include \
                    'CRYPTO_LIBS=$(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread' \
                    'OPT=$(TCLEXT_OPT)'

$(EXT_DIR)/tclcrypto/tclcrypto.so: $(TCLCRYPTO_DIR)/tclcrypto.c $(TCLCRYPTO_DIR)/Makefile $(LIBRESSL_LIB)
	$(MAKE) -C $(TCLCRYPTO_DIR) OUTDIR=$(abspath $(EXT_DIR)/tclcrypto) $(TCLEXT_MAKE_FLAGS)

## tackyomemo: the `tackyomemo` Tcl 9 extension over tacky-omemo -> ext-tcl9/tackyomemo/
##   tacky-omemo/tcl since 2026-09-29: the binding lives with the library.
##   One command per library call, no policy (ROBOTS.md §7.2). Links the C
##   library, libomemo-c, the vendored protobuf-c runtime and LibreSSL's
##   libcrypto statically, so the .so depends only on the Tcl stubs.
tackyomemo: $(EXT_DIR)/tackyomemo/tackyomemo.so

AOMEMO_LIBS   = $(OMEMO_BUILD)/libtacky-omemo.a \
                 $(LIBOMEMO_BUILD)/src/libomemo-c.a \
                 $(OMEMO_BUILD)/libprotobuf-c-runtime.a \
                 $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread

$(EXT_DIR)/tackyomemo/tackyomemo.so: $(TACKYOMEMO_TCL)/tackyomemo.c $(OMEMO_DIR)/include/tacky_omemo.h $(OMEMO_BUILD)/libtacky-omemo.a
	mkdir -p $(EXT_DIR)/tackyomemo
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(OMEMO_DIR)/include -o $@ $(TACKYOMEMO_TCL)/tackyomemo.c \
	    $(AOMEMO_LIBS) $(TCL9_STUB)
	printf 'package ifneeded tackyomemo 0.1 [list load [file join $$dir tackyomemo[info sharedlibextension]] Tackyomemo]\n' \
	    > $(EXT_DIR)/tackyomemo/pkgIndex.tcl

## libtacky: Tcl library -- verify every package loads
##   Needs the sqlite3, tackykeyring and tackyomemo extensions: taco requires them at load time.
# The extensions deps.mk builds, by name: the load check puts these on
# auto_path and nothing else, so a directory a removed extension left in
# ext-tcl9/ (tackystorage, tclwuffs, the C tackyhttp: the 2026-09-29 review,
# L2) cannot answer a `package require` here that libtacky.a would fail.
EXT_NAMES := sqlite3 tackykeyring tackyxml tackytls tackycore tclcrypto tackyomemo rtc rtcma rtcmv

another-tacky: rust omemo sqlite3 tackykeyring tackyxml tackytls tackycore tclcrypto tackyomemo
	@printf 'lappend auto_path [file normalize %s/lib] [file normalize %s/lib/stubs]\n' \
	    "$(TACKY_DIR)" "$(TACKY_DIR)" > .tacky-load.tcl
	@printf 'foreach e {$(EXT_NAMES)} { if {[file isdirectory [file join %s $$e]]} { lappend auto_path [file normalize [file join %s $$e]] } }\n' \
	    "$(EXT_DIR)" "$(EXT_DIR)" >> .tacky-load.tcl
	@printf 'set bad 0\n' >> .tacky-load.tcl
	@printf 'foreach p {jid xmppnode taco tackywire} {\n' >> .tacky-load.tcl
	@printf '  if {[catch {package require $$p} e]} { puts "FAIL $$p: $$e"; incr bad } \\\n' >> .tacky-load.tcl
	@printf '  else { puts "ok   $$p" }\n}\n' >> .tacky-load.tcl
	@printf 'exit $$bad\n' >> .tacky-load.tcl
	@$(TCLSH9) .tacky-load.tcl; rc=$$?; rm -f .tacky-load.tcl; exit $$rc

## libressl: the tree's crypto library, static, into _build/libressl/prefix
##   A prerequisite of everything that links crypto, so it is rarely asked for
##   by name; a Flatpak SDK, which ships no static TLS library at all, runs it
##   the same way as everyone else.
# LibreSSL comes as a plain cmake project and installs static libcrypto.a,
# libssl.a and libtls.a with headers, pkg-config files and a LibreSSLConfig.cmake
# under one prefix; everything that used to say `find_package(OpenSSL)` finds it
# there through OPENSSL_ROOT_DIR, exported above for every cmake this file and
# the Makefile run. -fPIC throughout: anotherim-desktop is a PIE and the .so
# extensions merge the same archives. The tarball is fetched by checksum
# when missing; the superproject's tools/flatpak-sources.py stages it for the
# offline builds.
libressl: $(LIBRESSL_LIB) libressl-toolchain-check
# The same install leaves libcrypto.a; named as made by it, so a parallel
# make that wants it waits for the install instead of finding no rule.
$(LIBRESSL_PREFIX)/lib/libcrypto.a: $(LIBRESSL_LIB) ;

# The archive must come from the compiler that links it. One built on the host
# by GCC 16 (2026-09-19, before every build moved into the containers) was
# linked by the image's ld 2.44 into every executable with its GOTPCRELX
# pushes relaxed into calls, so AES-CTR/CFB/OFB ran off a garbage `num` and
# the OTR engine's AKE died in the C suite (ROBOTS.md §10.113). A shared
# object was fine, which is why every Tcl suite stayed green. The prefix
# records who built it; a mismatch is refused with the way out.
LIBRESSL_TOOLCHAIN := $(LIBRESSL_PREFIX)/.toolchain
libressl-toolchain-check: $(LIBRESSL_LIB)
	@want="$$($(CC) --version | head -1)"; \
	 have="$$(cat $(LIBRESSL_TOOLCHAIN) 2>/dev/null)"; \
	 if [ -z "$$have" ]; then \
	   built="$$(readelf -p .comment $(LIBRESSL_PREFIX)/lib/libcrypto.a 2>/dev/null | grep -o 'GCC: ([^)]*) [0-9.]*' | sort -u | tr '\n' ' ')"; \
	   case "$$built" in *"$$(echo "$$want" | grep -o '[0-9]*\.[0-9]*\.[0-9]*' | head -1)"*) echo "$$want" > $(LIBRESSL_TOOLCHAIN) ;; \
	     *) echo "libressl: $(LIBRESSL_PREFIX) was built by $$built, this build compiles with $$want."; \
	        echo "  An archive from another compiler mislinks into executables (deps.mk, libressl-toolchain-check)."; \
	        echo "  rm -rf $(LIBRESSL_BUILD)/prefix $(LIBRESSL_BUILD)/build && make -f build.mk libressl"; exit 1 ;; esac; \
	 elif [ "$$have" != "$$want" ]; then \
	   echo "libressl: $(LIBRESSL_PREFIX) was built with '$$have', this build compiles with '$$want'."; \
	   echo "  rm -rf $(LIBRESSL_BUILD)/prefix $(LIBRESSL_BUILD)/build && make -f build.mk libressl"; exit 1; \
	 fi

$(LIBRESSL_TAR):
	$(call fetch,https://ftp.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz,$(LIBRESSL_SHA256))

# The patches under patches/libressl-*.patch fix what LibreSSL gets wrong for
# us (each says what); a new one rebuilds the library.
LIBRESSL_PATCHES := $(sort $(wildcard $(TACKY_DIR)/patches/libressl-*.patch))
$(LIBRESSL_LIB): $(LIBRESSL_TAR) $(LIBRESSL_PATCHES)
	rm -rf $(LIBRESSL_SRC)
	tar xzf $(LIBRESSL_TAR) -C $(LIBRESSL_BUILD)
	for p in $(LIBRESSL_PATCHES); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(LIBRESSL_BUILD)/build -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$(LIBRESSL_PREFIX) \
	    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
	    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF >/dev/null
	$(NINJA) -C $(LIBRESSL_BUILD)/build -j $(JOBS) install >/dev/null
	$(CC) --version | head -1 > $(LIBRESSL_TOOLCHAIN)

# ---------------------------------------------------------------------------
# The suites. Every one runs in-process and needs no network (ROBOTS.md §8);
# test-media enumerates audio devices and cameras; a container reports dummy
# ones, which is enough.

## floor-test: every suite of the floor and of Tacky itself (what `make test`
##   in this repository runs; build.mk's `test` adds the superproject's own)
##   REQUIRE=1 (the gate sets it): a suite whose prerequisite is missing
##   fails instead of printing `skip:` and passing -- test-media-webrtc
##   without dist/libtacky_webrtc.so, test-tk-example without wish9.0 or
##   xvfb-run, test-tclemnotify without emcc, node or the Tcl tarball,
##   test-lib without dist/libtacky.a.
floor-test: test-rust test-omemo test-sqlite3 test-libressl test-tackykeyring test-tackyxml test-tackytls test-tackycore test-tclcrypto \
            test-tackyomemo test-tclemnotify test-tclemnotify-native \
            $(if $(MEDIA_DATACHANNEL),test-media test-media-audio test-media-video) \
            $(if $(MEDIA_WEBRTC),test-media-webrtc) \
            test-tacky test-tackyd-json test-lib test-tk-example check-api check-headers test-build test-stats

# A suite's skip: `skip: <why>` and success, or with REQUIRE=1 a failure
# (the 2026-09-29 review, M1: two gate suites skipped and counted as passes).
#   $(call skip,<why>)   in a recipe's shell, as its last word on the line
REQUIRE ?=
skip = { if [ "$(REQUIRE)" = 1 ]; then echo "FAIL (REQUIRE=1): $(1)" >&2; exit 1; fi; echo "skip: $(1)"; exit 0; }

## test-build: the makefiles' own suite (tests/build/test_build.sh): a
##   tarball that fails its checksum is never kept, an offline build names
##   what its staging missed, the amalgamation's tclsh, REQUIRE, the pinned
##   cbindgen, the core header against the Rust, --locked, the wasm core's
##   profile. Dry runs and scratch trees only; no network.
.PHONY: test-build
test-build:
	@sh $(TACKY_DIR)/tests/build/test_build.sh

## test-stats: tools/stats.py's own suite (tools/test_stats.py): the line
##   count on a scratch checkout (code, comments, tests and the Rust
##   #[cfg(test)] modules, generated and vendored files apart), the test
##   cases per family, the coverage report from a scratch run, and the
##   README sections rewritten between their markers and nowhere else
.PHONY: test-stats
test-stats:
	@python3 $(TACKY_DIR)/tools/test_stats.py

## check-api: api/tacky.schema.json against the Tcl modules, tackywire's
##   reply table, every client checkout it can see and the files generated
##   from it (tools/api/check.py). A client is seen beside this checkout
##   (the workspace layout) or where API_FLAGS names it (--client
##   anotherim-web=DIR); from a clone of this repository alone there are
##   none, and the Tcl and reply-table checks are the whole of it.
## gen-api: rewrite every generated file the schema reaches the same way
API_FLAGS ?=
check-api:
	@python3 $(TACKY_DIR)/tools/api/check.py $(API_FLAGS)
	@python3 $(TACKY_DIR)/tools/api/test_tools.py

gen-api:
	@python3 $(TACKY_DIR)/tools/api/generate.py $(API_FLAGS)

## test-rust: the short suite -- the whole workspace, with the keyring crate's
##   key derivation at the test cost (`fast-kdf`: Argon2id 8 MiB x 1 instead of
##   64 MiB x 3, which in a debug build is a second per derivation and dozens of
##   derivations per suite). Every code path runs; only a guess is cheaper.
##   The gate runs this one.
## test-rust-full: the same at the shipped cost. Run it for a change to the
##   keyring, the backups, the portable backup or the Argon2 parameters -- what
##   would break a file a shipped build wrote -- and before a release.
test-rust:
	$(CARGO) test $(CARGO_WS) --workspace --features tacky-keyring/fast-kdf

test-rust-full:
	$(CARGO) test $(CARGO_WS) --workspace

test-omemo: omemo
	$(CTEST) --test-dir $(OMEMO_BUILD) --output-on-failure

## test-media: the three a/v extensions load under the machine's tclsh, rtcma sees
##   audio devices and rtcmv answers for cameras (a machine may have none).
##   A script file, not stdin: tclsh exits 0 on stdin errors (ROBOTS.md §9).
test-media: media-datachannel
	@printf 'lappend auto_path [file normalize %s/rtc] [file normalize %s/rtcma] [file normalize %s/rtcmv]\n' \
	    "$(EXT_DIR)" "$(EXT_DIR)" "$(EXT_DIR)" > .rtc-load.tcl
	@printf 'set bad 0\n' >> .rtc-load.tcl
	@printf 'foreach pkgName {tackymedia::datachannel::rtc tackymedia::datachannel::audio tackymedia::datachannel::video} {\n' >> .rtc-load.tcl
	@printf '  if {[catch {package require $$pkgName} e]} { puts "FAIL $$pkgName: $$e"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   $$pkgName $$e" }\n}\n' >> .rtc-load.tcl
	@printf 'if {!$$bad} { if {[catch {tacky::media::datachannel::audio::enumerate-devices} d]} { puts "FAIL enumerate-devices: $$d"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   enumerate-devices: [llength $$d] entries" } }\n' >> .rtc-load.tcl
	@printf 'if {!$$bad} { if {[catch {tacky::media::datachannel::video::enumerate-cameras} d]} { puts "FAIL enumerate-cameras: $$d"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   enumerate-cameras: [llength $$d] entries" } }\n' >> .rtc-load.tcl
	@printf 'exit $$bad\n' >> .rtc-load.tcl
	@$(TCLSH9) .rtc-load.tcl; rc=$$?; rm -f .rtc-load.tcl; exit $$rc

# The old name, for the scripts that say it.
test-rtc: test-media

## test-media-audio / test-media-video: rtc-ma's and rtc-mv's own ctest suites,
##   built in the cmake trees the extensions were configured in (which build
##   only the extension target; this builds the tests beside it).
##   libdatachannel is shared from the prefix and the test binaries carry no
##   RUNPATH, so the loader is told where it is. rtc-ma's tests labelled
##   `audible` open a real device and are left out; everything else, jitter
##   to the attach/detach race, runs on no hardware: the headless ones on
##   rtcma_testnull, which RTCMA_TEST_NULL_BACKEND=ON builds beside the
##   extension with miniaudio's null backend that rtcma.so and librtcma.a
##   never carry (MA_NO_NULL). rtc-mv's suite runs
##   whole with RTCMV_CAMERA=test, the synthetic camera its Tcl test asks for
##   (test_camera_enumerate is happy with none). The superproject's
##   test-rtcma and test-rtcmv until 2026-09-29.
RTC_TEST_LDPATH = LD_LIBRARY_PATH=$(RTC_PREFIX)/lib$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH))
test-media-audio: rtcma
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(MEDIA_BUILD)/rtcma -DRTCMA_TEST_NULL_BACKEND=ON
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/rtcma -j $(JOBS)
	$(RTC_TEST_LDPATH) $(CTEST) --test-dir $(MEDIA_BUILD)/rtcma -LE audible --output-on-failure -j $(JOBS)

test-media-video: rtcmv
	$(RTC_CMAKE_ENV) $(NINJA) -C $(MEDIA_BUILD)/rtcmv -j $(JOBS)
	$(RTC_TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(MEDIA_BUILD)/rtcmv --output-on-failure -j $(JOBS)

## test-media-webrtc: the libwebrtc backend's own ctest (the camera fan-out's
##   contract, platforms/webrtc.mk test-linux: RemoveSink returns only once no
##   delivery to that sink is in progress), its loopback -- two peer
##   connections through tacky::media, audio and video both ways over the test
##   camera and dummy audio -- its peer handles and preview re-attach (a second
##   createPeer under a live handle is refused; attachVideoSender twice keeps
##   publishing), its data-channel glare (both sides opening a channel, 30
##   rounds under a timeout: a hung round is the 2026-09-28 M2 deadlock), and
##   its ICE-server parsing, against the shared library platforms/webrtc.mk
##   makes (`make webrtc`, which fetches the pinned libwebrtc and its clang:
##   not something a test should start). Skips with a note when the library
##   is not there. The superproject's test-webrtc until 2026-09-29.
WEBRTC_SO ?= $(TACKY_DIR)/dist/libtacky_webrtc.so
WEBRTC_GLARE_ROUNDS ?= 30
test-media-webrtc:
	@test -f $(WEBRTC_SO) || $(call skip,$(WEBRTC_SO) is not built (make webrtc)); \
	 set -e; export TACKY_LIB=$(abspath $(TACKY_DIR)/lib); \
	 $(MAKE) -C $(TACKY_DIR) -f platforms/webrtc.mk test-linux; \
	 TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 \
	    $(TCLSH9) $(MEDIA_DIR)/webrtc/tests/loopback.tcl $(abspath $(WEBRTC_SO)); \
	 TACKY_WEBRTC_FAKE_CAMERA=1 TACKY_WEBRTC_DUMMY_AUDIO=1 \
	    $(TCLSH9) $(MEDIA_DIR)/webrtc/tests/peer_handles.tcl $(abspath $(WEBRTC_SO)); \
	 TACKY_WEBRTC_DUMMY_AUDIO=1 timeout 300 \
	    $(TCLSH9) $(MEDIA_DIR)/webrtc/tests/datachannel_glare.tcl $(abspath $(WEBRTC_SO)) $(WEBRTC_GLARE_ROUNDS); \
	 $(TCLSH9) $(MEDIA_DIR)/webrtc/tests/ice_servers.tcl $(abspath $(WEBRTC_SO))

## test-sqlite3: the sqlite3 package under the machine's tclsh
##   (ext/sqlite3/tests): it loads and reports SQLCipher's version, a raw
##   key writes a file the wrong key and no key cannot read ("file is not a
##   database") and the right key reads back, PRAGMA rekey, WAL, FTS5,
##   DQS off, the provider's name; SQLCipher's reference databases of every
##   major format (the tarball's sqlcipher-resources/) as known answers, the
##   three digests and page sizes. Then test_provider.c: the provider's table
##   called directly, against the RFC and NIST vectors and the inputs
##   SQLCipher never passes.
test-sqlite3: sqlite3
	$(TCLSH9) $(EXT_SRC)/sqlite3/tests/test_sqlite3.tcl $(abspath $(EXT_DIR)/sqlite3) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(SQLITE3_TCL9_OBJ)/sqlcipher_libressl.o,$(SQLITE3_TCL9_OBJ)/test_provider,)
	$(SQLITE3_TCL9_OBJ)/test_provider

# $(1) the provider's object, $(2) the test binary, $(3) extra flags (coverage.mk:
# --coverage). The amalgamation's object brings sqlcipher_mutex and
# sqlcipher_log. The libcrypto calls the provider checks are wrapped, so the
# test can make one fail (test_provider.c's fail_next); a wrapper passes
# every other call to the real function.
SQLITE3_PROVIDER_WRAP := $(foreach f,RAND_bytes HMAC_CTX_new HMAC_Update HMAC_Final \
                           EVP_CIPHER_CTX_new EVP_CipherInit_ex EVP_CIPHER_CTX_set_padding,-Wl,--wrap=$(f))
define sqlite3-provider-test
$(CC) -std=c11 -O0 -g -Wall -Wextra -Werror $(3) -I$(SQLCIPHER_SRC) -I$(LIBRESSL_PREFIX)/include \
    -o $(2) $(EXT_SRC)/sqlite3/tests/test_provider.c $(1) $(SQLITE3_TCL9_OBJ)/sqlite3.o \
    $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread -lm -ldl $(SQLITE3_PROVIDER_WRAP)
endef

## test-tackykeyring: the keyring extension and the Tcl store over it
##   test_tackykeyring.tcl covers the C binding, test_tackykeyring_faults.tcl
##   (under the fault shim) its answers to a panic, an unknown code, an OK
##   with no document and a refused flock; then the store's suites,
##   which ran under test-tackystorage until 2026-09-29: test_tackystorage.tcl
##   the typed Tcl API over sqlite3, test_boot.tcl boots taco itself
##   (accounts, settings, surviving a restart), test_profile_lock.tcl holds
##   one profile against a second process, and test_libtacky.tcl drives the
##   whole stack through the real GUI-side router.
test-tackykeyring: tackykeyring sqlite3 tackyomemo $(FAULT_SHIM)
	$(TCLSH9) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring.tcl $(abspath $(EXT_DIR)/tackykeyring)
	$(FAULT_RUN) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring_faults.tcl $(abspath $(EXT_DIR)/tackykeyring)
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_tackystorage.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_boot.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_profile_lock.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_libtacky.tcl

## fault-shim: ext/common/tests/fault_shim.c -> $(FAULT_SHIM), the library
##   the extensions' fault suites (ext/<name>/tests/test_<name>_faults.tcl)
##   run under (LD_PRELOAD): it answers an FFI call, or flock, that
##   ::env(TACKY_FAULT) names with the code given there, so a suite reaches
##   the binding's answer to a panic below it, a code it does not know, a
##   failed allocation or lock. Built for the tests only; nothing ships it.
FAULT_SHIM ?= $(TACKY_DIR)/_build/fault/libtackyfault.so
FAULT_RUN   = LD_PRELOAD=$(abspath $(FAULT_SHIM)) $(TCLSH9)
fault-shim: $(FAULT_SHIM)
$(FAULT_SHIM): $(EXT_COMMON)/tests/fault_shim.c $(FFI_DIR)/include/tacky_ffi.h $(FFI_DIR)/include/tacky_core.h
	mkdir -p $(dir $@)
	$(CC) -std=c11 -O2 -fPIC -shared -Wall -Wextra -Werror -o $@ $< -ldl

## test-tackyxml: the XML boundary both ways (ext/tackyxml/tests), then the
##   codes no input makes the FFI answer, under the fault shim
test-tackyxml: tackyxml $(FAULT_SHIM)
	$(TCLSH9) $(EXT_SRC)/tackyxml/tests/test_tackyxml.tcl $(abspath $(EXT_DIR)/tackyxml)
	$(FAULT_RUN) $(EXT_SRC)/tackyxml/tests/test_tackyxml_faults.tcl $(abspath $(EXT_DIR)/tackyxml)

## test-tackytls: the TLS channel against tls-test-server (ext/tackytls/tests):
##   the commands, handshakes blocking and not, verification failures as
##   channel errors, truncation against close_notify, the http package over
##   tacky::tls::socket, a channel below that stalls, takes part, fails or is
##   a pipe; then, under the fault shim, what no peer makes the library say.
test-tackytls: tackytls tackykeyring tls-test-server $(FAULT_SHIM)
	$(TCLSH9) $(EXT_SRC)/tackytls/tests/test_tackytls.tcl $(abspath $(EXT_DIR)/tackytls) $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/tackytls/tests/test_tackytls_faults.tcl $(abspath $(EXT_DIR)/tackytls) $(TLS_TEST_SERVER)

## test-tackycore: the core's extension and the sessions on it, no network.
##   First the binding (ext/tackycore/tests/test_tackycore.tcl):
##   the commands and the lifecycle, frames both ways, the settings object
##   and the node tree (the checks the old session commands had),
##   delivery on the Tcl event loop, and XMPP accounts against the Tcl peer
##   beside it (tests/peer.tcl); under the fault shim, a core that cannot
##   open and the call's codes no frame produces. Then Tacky's (tests/tcl/test_session.tcl
##   over tests/taco/fakepeer.tcl): a session as connection.tcl drives it --
##   SCRAM, bind, SM, acks, drop and resume, backoff, bare mode, suspend,
##   CSI, interpreter teardown.
test-tackycore: tackycore tackykeyring tackyxml $(FAULT_SHIM)
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackycore.tcl $(abspath $(EXT_DIR)/tackycore)
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackycore_faults.tcl $(abspath $(EXT_DIR)/tackycore)
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_session.tcl

## test-tackyomemo: the OMEMO extension -- two accounts talk through the binding,
##   both profiles, trust, identity change, restore from records.
test-tackyomemo: tackyomemo
	$(TCLSH9) $(TACKYOMEMO_TCL)/tests/test_tackyomemo.tcl $(abspath $(EXT_DIR)/tackyomemo)

## test-libressl: what patches/libressl-*.patch fix, against the LibreSSL the
##   tree links (tests/c/test_libressl_dtls_mtu.c: a DTLS handshake nobody
##   answers, with libdatachannel's BIO, outlives its third retransmission;
##   unpatched, LibreSSL _exit(1)s the process there). About 7 s of timers.
test-libressl: $(LIBRESSL_LIB)
	mkdir -p $(LIBRESSL_BUILD)/tests
	$(CC) -o $(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu $(TACKY_DIR)/tests/c/test_libressl_dtls_mtu.c \
	    -I$(LIBRESSL_PREFIX)/include $(LIBRESSL_PREFIX)/lib/libssl.a $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread
	$(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu

## test-tclcrypto: keypair shape, a fixed real-envelope vector decrypts, and
##   the failure paths (short/wrong-version envelope, wrong key, tampered
##   ciphertext/tag) all fail closed with the right -errorcode; the hashcash
##   against tcllib's SHA-256. Then libcrypto failing (no entropy, an
##   allocation refused, a digest), through the Makefile's test-faults.
test-tclcrypto: tclcrypto
	$(TCLSH9) $(TCLCRYPTO_DIR)/tests/test_tclcrypto.tcl $(abspath $(EXT_DIR)/tclcrypto)
	$(MAKE) -C $(TCLCRYPTO_DIR) test-faults OUTDIR=$(abspath $(EXT_DIR)/tclcrypto) \
	    FAULTS=$(abspath $(TACKY_DIR)/_build/fault/tclcrypto) $(TCLEXT_MAKE_FLAGS)

## test-tclemnotify: the Emscripten notifier under node (ext/tclemnotify/tests,
##   through its own Makefile: a wasm Tcl from the pinned tarball, a test
##   program that sleeps in `after`/`vwait` and hands the thread back).
##   Skipped where emcc or node is missing, or no Tcl tarball is at hand
##   (tcl.mk's download, under DEPSDIR; TCL_DEPS_DIR names another).
TCL_DEPS_DIR      ?= $(if $(DEPSDIR),$(DEPSDIR),$(TACKY_DIR)/_build/deps)
TCLEMNOTIFY_TAR   ?= $(firstword $(wildcard $(TCL_DEPS_DIR)/tcl9.0*-src.tar.gz))
TCLEMNOTIFY_BUILD ?= $(TACKY_DIR)/_build/tclemnotify
test-tclemnotify:
	@if ! command -v emcc >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then \
	    $(call skip,test-tclemnotify needs emcc and node); fi; \
	 if [ -z "$(TCLEMNOTIFY_TAR)" ]; then \
	    $(call skip,test-tclemnotify found no tcl9.0 source tarball in $(TCL_DEPS_DIR)); fi; \
	 $(MAKE) -C $(TCLEMNOTIFY_DIR) test TCL_TAR=$(abspath $(TCLEMNOTIFY_TAR)) OUTDIR=$(abspath $(TCLEMNOTIFY_BUILD))

## test-tclemnotify-native: the same notifier compiled natively against the
##   machine's Tcl 9, Emscripten's sleep stood in for (ext/tclemnotify/tests/
##   native/emscripten.h), and tests/test_native.c run over it: every slice
##   it picks, the pump, the hooks with nothing to do. Needs no emcc, so it
##   never skips; coverage-tclemnotify measures the notifier through it.
TCL9_LIBS ?= -L$(dir $(TCL9_STUB)) -ltcl9.0
TCLEMNOTIFY_NATIVE_FLAGS = TCL_INCLUDE=-I$(TCL9_INCLUDE) 'NATIVE_TCL_LIBS=$(TCL9_LIBS)'
test-tclemnotify-native:
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(abspath $(TCLEMNOTIFY_BUILD)) $(TCLEMNOTIFY_NATIVE_FLAGS)

## test-tacky: Tacky's own suite, one process per suite, under Tcl 9.
##   Green since Phase 3 (2026-09-17). `tclsh9.0 tests/run.tcl -v` in this
##   directory prints each failure's detail. The file suites transfer over
##   Tacky's own client (TRANSFER.md §8), lib/tackyhttp over tackytls.
test-tacky: another-tacky
	cd $(TACKY_DIR) && $(TCLSH9) tests/run.tcl -j $(JOBS)
	cd $(TACKY_DIR) && $(TCLSH9) tests/run.tcl -j $(JOBS) -integration -load-only

# ---------------------------------------------------------------------------
# Coverage (docs/STABILIZE.md §5 in the superproject). One target per
# language and `coverage` for all three, which ends in one table,
# $(COV_DIR)/REPORT.md (tools/stats.py coverage): lines per Rust crate and per C
# file of the Tcl extensions, procedures per Tcl module. Each target builds
# into COV_DIR only, so the ordinary trees and ext-tcl9/ are untouched.
#
## coverage: coverage-rust, coverage-c and coverage-tcl, then the table
## coverage-rust: the workspace's tests with -C instrument-coverage (cargo's
##   own target tree under COV_DIR), merged with llvm-profdata and summarised
##   by llvm-cov export over every test binary; the image has llvm-19, which
##   is rustc 1.85's LLVM, and no cargo-llvm-cov
## coverage-c: tackykeyring, tackyxml, tackytls, tackycore, tclcrypto,
##   and tackyomemo rebuilt -O0 --coverage into COV_DIR/ext, their own
##   suites run against that tree, then gcov per object
## coverage-tcl: tests/run.tcl with TACO_COVER set: each suite records which
##   procedures of lib/ it called (tests/cov.tcl), and a procedure counts once
##   any suite called it. Procedure-level, not line-level: Nagelfar's
##   instrumenter is not in the image
COV_DIR       ?= $(TACKY_DIR)/_build/cov
override COV_DIR := $(abspath $(COV_DIR))
LLVM_PROFDATA ?= $(if $(shell command -v llvm-profdata-19 2>/dev/null),llvm-profdata-19,llvm-profdata)
LLVM_COV      ?= $(if $(shell command -v llvm-cov-19 2>/dev/null),llvm-cov-19,llvm-cov)
GCOV          ?= gcov
COV_EXTS      := tackykeyring tackyxml tackytls tackycore tclcrypto tackyomemo

.PHONY: coverage coverage-rust coverage-c coverage-tcl coverage-tclemnotify

coverage: coverage-rust coverage-c coverage-tclemnotify coverage-tcl
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

coverage-rust:
	rm -rf $(COV_DIR)/rust && mkdir -p $(COV_DIR)/rust/prof
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	LLVM_PROFILE_FILE=$(COV_DIR)/rust/prof/%p-%m.profraw \
	    $(CARGO) test $(CARGO_WS) --workspace --features tacky-keyring/fast-kdf
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	    $(CARGO) test $(CARGO_WS) --workspace --features tacky-keyring/fast-kdf \
	    --no-run --message-format=json 2>/dev/null \
	  | python3 -c 'import json,sys; [print(m["executable"]) for m in map(json.loads, sys.stdin) if m.get("reason") == "compiler-artifact" and m.get("executable") and m.get("profile", {}).get("test")]' \
	  > $(COV_DIR)/rust/objects.txt
	$(LLVM_PROFDATA) merge -sparse $(COV_DIR)/rust/prof/*.profraw -o $(COV_DIR)/rust/merged.profdata
	$(LLVM_COV) export -summary-only -instr-profile=$(COV_DIR)/rust/merged.profdata \
	    '--ignore-filename-regex=(/\.cargo/|/rustc/|/tests/|/target/)' \
	    $$(sed -n '1p' $(COV_DIR)/rust/objects.txt) \
	    $$(sed -n '2,$$s/^/-object=/p' $(COV_DIR)/rust/objects.txt) \
	    > $(COV_DIR)/rust/summary.json

coverage-c: tls-test-server $(FAULT_SHIM)
	rm -rf $(COV_DIR)/ext $(COV_DIR)/c && mkdir -p $(COV_DIR)/c
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext \
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' \
	    TCLEXT_OPT='-O0 -g --coverage' $(COV_EXTS)
	$(TCLSH9) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring.tcl $(COV_DIR)/ext/tackykeyring
	$(FAULT_RUN) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring_faults.tcl $(COV_DIR)/ext/tackykeyring
	$(TCLSH9) $(EXT_SRC)/tackyxml/tests/test_tackyxml.tcl $(COV_DIR)/ext/tackyxml
	$(FAULT_RUN) $(EXT_SRC)/tackyxml/tests/test_tackyxml_faults.tcl $(COV_DIR)/ext/tackyxml
	$(TCLSH9) $(EXT_SRC)/tackytls/tests/test_tackytls.tcl $(COV_DIR)/ext/tackytls $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/tackytls/tests/test_tackytls_faults.tcl $(COV_DIR)/ext/tackytls $(TLS_TEST_SERVER)
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackycore.tcl $(COV_DIR)/ext/tackycore
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackycore_faults.tcl $(COV_DIR)/ext/tackycore
	$(TCLSH9) $(TCLCRYPTO_DIR)/tests/test_tclcrypto.tcl $(COV_DIR)/ext/tclcrypto
	$(MAKE) -C $(TCLCRYPTO_DIR) test-faults OUTDIR=$(COV_DIR)/ext/tclcrypto FAULTS=$(COV_DIR)/fault/tclcrypto \
	    $(TCLEXT_MAKE_FLAGS) 'OPT=-O0 -g --coverage'
	$(TCLSH9) $(TACKYOMEMO_TCL)/tests/test_tackyomemo.tcl $(COV_DIR)/ext/tackyomemo
	for e in $(COV_EXTS); do \
	    ( cd $(COV_DIR)/ext/$$e && $(GCOV) -n *.gcda ) > $(COV_DIR)/c/$$e.gcov.txt 2>&1 || exit 1; \
	done

# The Emscripten notifier, measured natively (test-tclemnotify-native) into
# COV_DIR/ext/tclemnotify: c/tclemnotify.gcov.txt the summary, its .lines.gcov
# the annotated lines. After coverage-c, which empties COV_DIR/ext and c/.
ifneq (,$(filter coverage,$(MAKECMDGOALS)))
coverage-tclemnotify: coverage-c
endif
coverage-tclemnotify:
	rm -rf $(COV_DIR)/ext/tclemnotify && mkdir -p $(COV_DIR)/c
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(COV_DIR)/ext/tclemnotify 'OPT=-O0 -g --coverage' \
	    $(TCLEMNOTIFY_NATIVE_FLAGS)
	( cd $(TCLEMNOTIFY_DIR) && $(GCOV) -n -o $(COV_DIR)/ext/tclemnotify/native/test_native-tclemnotify.gcda tclemnotify.c ) \
	  | sed -E "s|^File 'tclemnotify\.c'|File 'ext/tclemnotify/tclemnotify.c'|" > $(COV_DIR)/c/tclemnotify.gcov.txt
	( cd $(TCLEMNOTIFY_DIR) && $(GCOV) -t -o $(COV_DIR)/ext/tclemnotify/native/test_native-tclemnotify.gcda tclemnotify.c ) \
	  > $(COV_DIR)/c/tclemnotify.lines.gcov

coverage-tcl: another-tacky
	rm -rf $(COV_DIR)/tcl && mkdir -p $(COV_DIR)/tcl
	cd $(TACKY_DIR) && TACO_COVER=$(COV_DIR)/tcl $(TCLSH9) tests/run.tcl -j $(JOBS)

## test-tacky-prosody / test-tacky-ejabberd: Tacky's integration suites against
##   a real server (tests/taco_integration, backported from legacy-tacky
##   2026-09-18). Opt-in and never part of `test`: each starts the server in a
##   container (podman or docker; CONTAINER_RUNTIME picks), needs no root, and
##   tears everything down after. The in-process peers remain the method; this
##   is the check against a server's own idiosyncrasies that no fixture can
##   stand in for (ROBOTS.md 8). Both runs also start the OMEMO echo bot
##   sidecar (tests/servers/omemo-bot), which test_omemo*.tcl talk to; its
##   image is built on first use and cached. Green 2026-09-19 with the
##   slurped-XEP suites: Prosody 73/73, ejabberd 71/73 (two skipped by
##   constraint; the container pins the Erlang distribution port, see
##   with_ejabberd.sh).
# The integration suites' tclsh: in the image through tests/servers/in_image.sh
# (host network, the server's CA and the bot's variables passed in) when make
# runs on the host, where the server launchers start their containers;
# tclsh itself when make already runs in an image.
INTEGRATION_RUN = $(if $(IN_CONTAINER)$(HOST),$(TCLSH9),tests/servers/in_image.sh tclsh9.0)
# What they need built first, in the image the same way.
INTEGRATION_TREE := $(if $(IN_CONTAINER)$(HOST),another-tacky,another-tacky-in-image)
.PHONY: another-tacky-in-image
another-tacky-in-image:
	docker/run.sh docker/in-image.sh another-tacky

test-tacky-prosody: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && tests/servers/with_prosody.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

test-tacky-ejabberd: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && tests/servers/with_ejabberd.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

## test-integration: the integration suites against a server already running
##   (ARCHITECTURE.md §9.1 in the workspace: every suite stays under tests/,
##   `make test` is the ones that need no server, this is the ones that do).
##   Starts nothing: the server is named by variables, and the target refuses
##   without them --
##     INTEGRATION_SERVER   prosody or ejabberd (run.tcl's per-server constraints)
##     INTEGRATION_CA       the PEM of the server's certificate (taco -tls-ca)
##     INTEGRATION_HOST     the address to dial for the test domain, example.local
##                          (taco -connect-host; empty: the domain resolves)
##     INTEGRATION_SUITES   a glob of suite files (default: every one)
##   test_omemo*.tcl talk to the OMEMO echo bot (tests/servers/omemo-bot) and
##   skip their bot cases without it. The two targets above are the same run
##   wrapped in a server they bring up and tear down themselves. Not in the
##   default gate; `make test` only checks that every suite here loads.
INTEGRATION_SERVER ?=
INTEGRATION_CA     ?=
INTEGRATION_HOST   ?=
INTEGRATION_SUITES ?=
# The suites share the server's accounts and PEP nodes, so they run one at
# a time (tests/run.tcl -integration, 144893b: a parallel run failed 50 of
# 77); INTEGRATION_JOBS=N asks for N at once all the same.
INTEGRATION_JOBS   ?=
.PHONY: test-integration
test-integration: $(INTEGRATION_TREE)
	@case "$(INTEGRATION_SERVER)" in prosody|ejabberd) ;; \
	  *) echo "test-integration: INTEGRATION_SERVER=prosody|ejabberd names the running server" >&2; exit 2;; esac
	@test -n "$(INTEGRATION_CA)" && test -f "$(INTEGRATION_CA)" || { \
	  echo "test-integration: INTEGRATION_CA=<pem> is the server certificate's PEM" >&2; exit 2; }
	cd $(TACKY_DIR) && XMPP_SERVER=$(INTEGRATION_SERVER) SPOOF_SSL_CERT=$(abspath $(INTEGRATION_CA)) \
	    $(if $(INTEGRATION_HOST),XMPP_CONNECT_HOST=$(INTEGRATION_HOST)) \
	    $(INTEGRATION_RUN) tests/run.tcl -v $(if $(INTEGRATION_JOBS),-j $(INTEGRATION_JOBS)) -integration $(INTEGRATION_SUITES)

## test-tk-example: the reference Tk client (examples/tacky-tk, 2026-09-29) comes up
##   under Xvfb, takes an account and draws a chat with no server; skipped
##   where wish9.0 or xvfb-run is missing (the linux image has both).
test-tk-example: another-tacky
	@if ! command -v wish9.0 >/dev/null 2>&1 || ! command -v xvfb-run >/dev/null 2>&1; then \
	    $(call skip,test-tk-example needs wish9.0 and xvfb-run); fi; \
	cd $(TACKY_DIR) && timeout 120 xvfb-run -a wish9.0 examples/tacky-tk/test.tcl

## test-tackyd-json: the standalone daemon boots and answers
##   Builds it first (`tackyd-json`: the Makefile's, or build.mk's, which
##   hands the Makefile its build trees), so what is tested is the daemon of
##   this checkout rather than whatever dist/tackyd-json an older build left
##   (the 2026-09-29 review, M1); the test script's own skip for a missing
##   binary can then not happen.
test-tackyd-json: tackyd-json
	@test -x $(TACKY_DIR)/dist/tackyd-json || { echo "test-tackyd-json: no $(TACKY_DIR)/dist/tackyd-json after building it" >&2; exit 1; }
	$(TCLSH9) $(TACKY_DIR)/examples/tackyd-json/test.tcl

## test-lib: the archive's C ABI (embed/tacky.h) answers for itself
##   tests/embed_host.c against dist/libtacky.a: three create -> account
##   list -> destroy cycles, the create -> send -> destroy churn, and a
##   destroy the backend outlasts (a stop script sleeps past the reap bound
##   and then emits: nothing may reach the host once tacky_destroy has
##   returned, the 2026-09-28 M3). The rule itself is this repository's
##   Makefile's (`test-embed-host`: it knows the archive's Tcl headers and
##   the shim's flags); skips when the archive is not built, as
##   test-tackyd-json does.
##   The sub-make is told what build.mk's `libtacky` tells it (its trees),
##   so a stale archive is rebuilt the same way and never looked for in the
##   Makefile's default places.
test-lib:
	$(MAKE) -C $(TACKY_DIR) test-embed-host $(TACKY_MAKE_FLAGS) $(TACKY_FLAGS)

## headers: regenerate tacky-core/include/tacky_ffi.h with cbindgen
##   The C ABI header is derived from the Rust doc comments and signatures,
##   never edited. ext/*/*.h only forward to it. cbindgen is handed the
##   workspace directory and the crate's name.
## cbindgen: the pinned cbindgen (CBINDGEN_VER), `cargo install --locked` into
##   CBINDGEN_ROOT (CARGO_HOME, else ~/.cargo) when it is not there: another
##   version formats the header differently, so the check is only
##   reproducible against this one. The build images carry none; the gate's
##   cargo home keeps the one this installs (build-linux/.cargo).
CBINDGEN_VER  := 0.29.4
CBINDGEN_ROOT ?= $(if $(CARGO_HOME),$(CARGO_HOME),$(HOME)/.cargo)
CBINDGEN      ?= $(CBINDGEN_ROOT)/bin/cbindgen
.PHONY: cbindgen check-cbindgen
cbindgen: $(CBINDGEN)

$(CBINDGEN):
	$(CARGO) install --locked --version $(CBINDGEN_VER) --root $(CBINDGEN_ROOT) cbindgen

check-cbindgen: $(CBINDGEN)
	@v=$$($(CBINDGEN) --version 2>/dev/null); [ "$$v" = "cbindgen $(CBINDGEN_VER)" ] || { \
	   echo "$(CBINDGEN) is '$$v', not cbindgen $(CBINDGEN_VER): the header would be formatted by another version" >&2; \
	   echo "  CBINDGEN= a $(CBINDGEN_VER), or make cbindgen CBINDGEN_ROOT=<dir>" >&2; exit 1; }

headers: check-cbindgen
	mkdir -p $(dir $(FFI_HEADER))
	$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output $(FFI_HEADER) $(TACKY_DIR)

## check-headers: fail if a checked-in C header no longer matches the Rust:
##   tacky_ffi.h against what the pinned cbindgen generates, and the
##   hand-written tacky_core.h against the `extern "C" fn tacky_core_*` it
##   declares (tools/check-core-header.py: the functions both ways, every
##   parameter's and return's C type). embed/tacky.h is C over C
##   (embed/tacky.c includes it, and tests/embed_host.c compiles against it),
##   so its compiler is its check.
check-headers: check-cbindgen
	@$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output .ffi-header.tmp $(TACKY_DIR) 2>/dev/null; \
	if cmp -s .ffi-header.tmp $(FFI_HEADER); then rm -f .ffi-header.tmp; echo "$(FFI_HEADER) is up to date"; \
	else diff -u $(FFI_HEADER) .ffi-header.tmp | head -40; rm -f .ffi-header.tmp; \
	     echo "$(FFI_HEADER) is stale: run 'make headers'" >&2; exit 1; fi
	@python3 $(TACKY_DIR)/tools/check-core-header.py $(FFI_DIR)/include/tacky_core.h $(FFI_DIR)/src

## doc: API documentation for the three Rust crates (rustdoc, all features)
##   Warnings are errors: a broken intra-doc link or an undocumented public
##   item fails the build. Entry points afterwards, under CARGO_TARGET_DIR:
##     doc/tacky_keyring/index.html
##     doc/tacky_xmpp/index.html
##     doc/tacky_core/index.html
##   The C side of the FFI is tacky-core/include/tacky_ffi.h,
##   generated from the same doc comments; `doc` checks it is current.
doc: check-headers
	RUSTDOCFLAGS="-D warnings" $(CARGO) doc $(CARGO_WS) --workspace --no-deps --all-features
	@echo
	@echo "open $(CARGO_TARGET_DIR)/doc/tacky_keyring/index.html (keyring), .../tacky_xmpp (session), .../tacky_core (the core and its C ABI, module ffi)"

## stats: README.md's generated sections (tools/stats.py --readme): the
##   lines of code by part and the test cases the tree defines, always; the
##   coverage section only from a finished run named by STATS_COV (e.g.
##   `make stats STATS_COV=_build/cov` after coverage-all), so a tree whose
##   README is current is left unchanged whatever an old COV_DIR holds
## docs: every generated document at once -- gen-api (docs/API.md, the
##   dispatch table, the surfaces, the bindings of each client beside this
##   checkout), doc (rustdoc of the three crates into
##   $(CARGO_TARGET_DIR)/doc, never committed; it checks tacky_ffi.h first)
##   and stats. Generated files are never edited by hand. docs/API.md is
##   held to the schema by check-api, in the gate; README.md's counts move
##   with every change to the code, so they are refreshed by `make docs` for
##   a release or a docs commit (tools/stats.py --readme --check says whether
##   they are current) and are not a gate
STATS_COV ?=
.PHONY: stats docs
stats:
	python3 $(TACKY_DIR)/tools/stats.py --readme $(if $(STATS_COV),--cov $(abspath $(STATS_COV))) $(TACKY_DIR)

docs: gen-api doc stats


## floor-clean: remove what the floor builds, keep what it fetched
##   Cargo's target tree, the OMEMO and a/v build trees, every extension in
##   ext-tcl9/, libtacky.a and dist/ (the engine with it), the LibreSSL
##   build, the SQLCipher tree and objects, and the zipfs image. Kept: tcl.mk's
##   Tcl toolchain and its downloaded sources under _build/{local,deps} (a long
##   rebuild), the LibreSSL and SQLCipher tarballs, the Go build cache, and the
##   pinned third_party/ clones. `floor-distclean` drops those too.
floor-clean:
	$(CARGO) clean $(CARGO_WS) 2>/dev/null || true
	rm -rf $(OMEMO_BUILD) $(OMEMO_DIR)/build-asan
	rm -rf $(MEDIA_BUILD)
	@# Every extension directory, not only today's names: one a removed
	@# extension left behind stays on the suites' auto_path otherwise
	@# (tests/run.tcl globs ext-tcl9/*). README.md is the one file there.
	rm -rf $(wildcard $(EXT_DIR)/*/)
	rm -rf $(TACKY_DIR)/dist $(TACKY_DIR)/libtacky.a $(TACKY_DIR)/libtacky.a.debug \
	       $(TACKY_DIR)/tacky $(TACKY_DIR)/tacky.debug $(TACKY_DIR)/tackyd-json $(TACKY_DIR)/tackyd-json.debug
	rm -rf $(TACKY_DIR)/_build/scripts.o $(TACKY_DIR)/_build/scripts.zip $(TACKY_DIR)/_build/shim.o \
	       $(TACKY_DIR)/_build/ext-static $(TACKY_DIR)/_build/launcher_tclsh* $(TACKY_DIR)/_build/launcher_wish* \
	       $(TACKY_DIR)/_build/tclwuffs $(TACKY_DIR)/_build/tackyd_static.o
	rm -rf $(LIBRESSL_SRC) $(LIBRESSL_BUILD)/build $(LIBRESSL_PREFIX)
	rm -rf $(SQLCIPHER_SRC) $(SQLITE3_TCL9_OBJ)
	rm -f .tacky-load.tcl .rtc-load.tcl $(TACKY_DIR)/tests/.run-one.tcl

## floor-distclean: floor-clean, then also the rebuilt-from-source dependencies
##   tcl.mk's whole _build (its Tcl 9.0 toolchain, the downloaded
##   Tcl/tcllib sources, the LibreSSL tarball and the Go cache) and
##   libomemo-c's build. The next build downloads and compiles all of it again.
floor-distclean: floor-clean
	rm -rf $(LIBOMEMO_BUILD)
	rm -rf $(TACKY_DIR)/_build
