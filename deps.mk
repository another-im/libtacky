# another-tacky/deps.mk -- the floor under libtacky.a, buildable from this clone.
#
# Everything the archive merges that is not a Tcl script: the crypto library
# (LibreSSL, from a pinned tarball), tacky-crypto (the Rust crate that is
# replacing it), the sqlite3 Tcl package (SQLCipher, from a pinned tarball,
# over tacky-crypto), libomemo-c and tacky-omemo, the Rust
# FFI archive (the keyring and session crates), the one native media backend
# MEDIA_BACKEND names (webrtc: platforms/webrtc.mk's library; another-rtc: the
# another-rtc repository's three Tcl extensions), and the shared Tcl 9
# extensions in _build/ext/ that the test suites load into the machine's own
# tclsh. Plus those suites.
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
# Two crypto libraries while the one replaces the other (the user's plan of
# 2026-10-07: LibreSSL leaves the tree). tacky-crypto (native/tacky-crypto,
# Rust over the RustCrypto crates, a C ABI) is what the tclcrypto package
# (ext/tackycrypto) and the sqlite3 package's SQLCipher
# (ext/sqlite3/sqlcipher_tacky.c) run on since then. LibreSSL, built here for
# every build alike since no distribution we build on packages it, is left to
# tacky-omemo, which uses it directly, and to another-rtc's libdatachannel,
# built against it for DTLS-SRTP (ANOTHER_RTC_MAKE hands it the prefix). The
# XMPP stream's TLS is rustls inside
# tacky-xmpp. OpenSSL left on 2026-09-19 (ROBOTS.md 10.41), and
# the builtin transfer backend's client (lib/tackyhttp, Tcl) runs its https
# over tackytls, the same rustls.
# Nothing here needs mbedtls.

TACKY_DIR     ?= .
# The media library: native/tacky-media/, a directory of this repository since
# 2026-09-29 (it was a repository then named another-rtc, not today's
# another-rtc below). What is left of it is the libwebrtc
# wrapper (webrtc/, which platforms/webrtc.mk builds, with its own frame
# stream writer in webrtc/framestream/: a webrtc build needs nothing of
# another-rtc). The
# in-process stack -- the libdatachannel binding, rtc-ma, rtc-mv's codec and
# camera halves, the pinned libdatachannel, Opus and libvpx -- is the
# another-rtc repository since 2026-10-05 (the user's ruling: the stack
# separated into a repository of its own, webrtc or another-rtc selectable per
# build, not both).
MEDIA_DIR     := $(TACKY_DIR)/native/tacky-media

# MEDIA_BACKEND: the one native media backend this build carries, never two
# (lib/taco/modules/media.tcl: one per build, no fallback between them):
#
#   webrtc   libwebrtc: the library libtacky_webrtc.so beside the archive,
#            loaded rather than linked (platforms/webrtc.mk builds it; `make
#            webrtc`). The default, and what every build that bundles
#            libwebrtc uses: Android, iOS and Windows are webrtc-only
#            (platforms/*.mk), the desktop packages ship the library.
#   another-rtc  the another-rtc repository's in-process stack, for a build without
#            libwebrtc (optional): its `make tcl-ext` installs the three Tcl 9
#            extensions in EXT_DIR/{rtc,rtcma,rtcmv} (the packages
#            another_rtc::{rtc,audio,video}) against this
#            tree's LibreSSL and Tcl 9 (ANOTHER_RTC_MAKE below), and its `make
#            test` runs behind test-media. Not merged into libtacky.a: the
#            archive is built with -DTACKY_WITHOUT_AV whichever backend is
#            named, and a bundled host on another-rtc loads the shared extensions
#            (another-rtc's libdatachannel-static and codecs targets are there
#            for a static merge, which this tree does not do since the move).
#   none     neither: calls run on the host's or the page's stack (the host
#            and remote backends), or nowhere.
#
# MEDIA_BACKENDS, the list this replaced on 2026-10-05, is read once more for
# one release: a single `datachannel` is another-rtc (with a warning), a single
# `webrtc` is webrtc; naming two, or anything else, is an error. The
# another-rtc backend's earlier values of MEDIA_BACKEND itself
# (MEDIA_BACKEND_OLD: its first name, before the repository was renamed, and
# `datachannel`) are read as another-rtc the same way, for one release.
comma         := ,
MEDIA_BACKEND ?= webrtc
ifneq ($(origin MEDIA_BACKENDS),undefined)
MEDIA_BACKENDS_LIST := $(sort $(subst $(comma), ,$(MEDIA_BACKENDS)))
ifneq ($(words $(MEDIA_BACKENDS_LIST)),1)
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) names $(words $(MEDIA_BACKENDS_LIST)) backends: a build carries one native media backend since 2026-10-05, never both -- say MEDIA_BACKEND=webrtc, another-rtc or none (MEDIA_BACKENDS is gone; the in-process stack is the another-rtc repository))
endif
ifeq ($(MEDIA_BACKENDS_LIST),datachannel)
$(warning MEDIA_BACKENDS=datachannel is MEDIA_BACKEND=another-rtc since 2026-10-05 (the stack moved to the another-rtc repository); read so for this release)
override MEDIA_BACKEND := another-rtc
else ifeq ($(MEDIA_BACKENDS_LIST),webrtc)
$(warning MEDIA_BACKENDS=webrtc is MEDIA_BACKEND=webrtc since 2026-10-05; read so for this release)
override MEDIA_BACKEND := webrtc
else
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) is not a backend: MEDIA_BACKENDS is gone since 2026-10-05, say MEDIA_BACKEND=webrtc, another-rtc or none)
endif
endif
MEDIA_BACKEND_OLD := fartc datachannel
ifeq ($(words $(MEDIA_BACKEND)),1)
ifneq ($(filter $(MEDIA_BACKEND_OLD),$(MEDIA_BACKEND)),)
$(warning MEDIA_BACKEND=$(MEDIA_BACKEND) is MEDIA_BACKEND=another-rtc (the in-process stack is the another-rtc repository); read so for this release)
override MEDIA_BACKEND := another-rtc
endif
endif
ifneq ($(words $(MEDIA_BACKEND)),1)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND): one backend, never both -- webrtc, another-rtc or none)
endif
ifeq ($(filter webrtc another-rtc none,$(MEDIA_BACKEND)),)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND) is not a media backend: webrtc, another-rtc or none)
endif
MEDIA_ANOTHER_RTC := $(filter another-rtc,$(MEDIA_BACKEND))
MEDIA_WEBRTC  := $(filter webrtc,$(MEDIA_BACKEND))

# another-rtc, when MEDIA_BACKEND=another-rtc: the submodule another-rtc/ (the another-rtc
# repository, https://dev.another.im/another-im/another-rtc.git), which no clone
# checks out by default -- .gitmodules marks it `update = none`, so a webrtc
# build, the default, never fetches it or the libdatachannel submodule inside
# it. An another-rtc build checks it out once:
#
#     git submodule update --init --checkout --recursive native/tacky-media/another-rtc
#
# ANOTHER_RTC_DIR names another checkout instead (the workspace's ../another-rtc, a
# branch of it). The build image mounts only this checkout (docker/run.sh),
# so one outside it is made visible with a bind mount and named by its path
# inside; ../another-rtc beside the checkout is /another-rtc there:
#
#     LIBTACKY_RUN_ARGS="-v $PWD/../another-rtc:/another-rtc" \
#         docker/run.sh docker/in-image.sh all test MEDIA_BACKEND=another-rtc ANOTHER_RTC_DIR=/another-rtc
#
# (a `make ... MEDIA_BACKEND=another-rtc ANOTHER_RTC_DIR=/another-rtc` from the host
# delegates the same way: LIBTACKY_RUN_ARGS reaches docker/run.sh, the
# variables the make inside).
ANOTHER_RTC_DIR   ?= $(TACKY_DIR)/native/tacky-media/another-rtc
override ANOTHER_RTC_DIR := $(abspath $(ANOTHER_RTC_DIR))
# Its build tree and its downloads (Opus and libvpx, fetched by checksum):
# another-rtc's own objects (libdatachannel, the codecs and the three extensions)
# under this tree's build root, as every other dependency's are, so a
# container run never meets a host one (docker/in-image.sh moves the tree
# under _build/linux; the tarballs stay shared).
ANOTHER_RTC_BUILD ?= $(TACKY_DIR)/_build/another-rtc
override ANOTHER_RTC_BUILD := $(abspath $(ANOTHER_RTC_BUILD))
ANOTHER_RTC_DL    ?= $(TACKY_DIR)/_build/dl
override ANOTHER_RTC_DL := $(abspath $(ANOTHER_RTC_DL))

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
TACKY_KEYRING_DIR := $(TACKY_DIR)/native/tacky-keyring
TACKY_XMPP_DIR    := $(TACKY_DIR)/native/tacky-xmpp
TACKY_CORE_DIR    := $(TACKY_DIR)/native/tacky-core
FFI_DIR           := $(TACKY_CORE_DIR)
# tacky-crypto is a workspace of its own (its Cargo.toml says why), so its
# cargo calls name its manifest; it builds into the same CARGO_TARGET_DIR,
# always in release whatever CARGO_PROFILE says: SQLCipher runs 256,000
# rounds of PBKDF2 on every passphrase open, a second in a debug build.
TACKY_CRYPTO_DIR  := $(TACKY_DIR)/native/tacky-crypto
TACKY_CRYPTO_WS   := --manifest-path $(TACKY_CRYPTO_DIR)/Cargo.toml $(CARGO_LOCKED)
OMEMO_DIR     := $(TACKY_DIR)/native/tacky-omemo
LIBOMEMO_DIR  := $(OMEMO_DIR)/third_party/libomemo-c
# Tcl extensions of our own (ROBOTS.md §7.1; ARCHITECTURE.md §9 for where
# each lives since 2026-09-29), all stubs-linked:
#   ext/<name>        the bindings of this repository's own components --
#                     tackycore, tackykeyring, tackyxml, tackytls -- over the
#                     FFI, on the shared header layer in ext/common;
#   ext/tackycrypto   the `tclcrypto` package over tacky-crypto;
#   ext/sqlite3       the `sqlite3` Tcl package itself: SQLCipher's
#                     amalgamation and tclsqlite.c from the pinned tarball,
#                     with our tacky-crypto provider (LOCALSTORE.md §2);
#   native/tacky-omemo/tcl   tackyomemo, the binding beside the C library it binds;
#   ext/tclemnotify/  a general-purpose extension, a directory with its own
#                     Makefile and suite that needs nothing of Tacky's (a
#                     future repository of its own); built here through that
#                     Makefile.
EXT_SRC         := $(TACKY_DIR)/ext
EXT_COMMON      := $(EXT_SRC)/common
TACKYOMEMO_TCL  := $(TACKY_DIR)/native/tacky-omemo/tcl
TCLEMNOTIFY_DIR := $(TACKY_DIR)/ext/tclemnotify
EXT_DIR         := $(TACKY_DIR)/_build/ext
# The C ABI header, generated from the Rust by `headers` and checked in.
FFI_HEADER    := $(FFI_DIR)/include/tacky_ffi.h

# The machine's Tcl 9, for the shared extensions and the suites (the archive's
# interpreter is the one tcl.mk builds, and is not this). The build
# images state theirs in the environment (docker/linux.Dockerfile:
# ANOTHER_IM_TCLSH9 and the two beside it), so a plain `make` there finds
# Debian's 9.0, which is also the default: the one interpreter (ROBOTS.md §2.2).
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)

# CARGO_PROFILE picks the Rust build the extensions and the archive link:
# debug for iteration, release for a shippable _build/ext/ and libtacky.a.
CARGO_PROFILE ?= debug
CARGO_TARGET_DIR ?= $(TACKY_DIR)/target
override CARGO_TARGET_DIR := $(abspath $(CARGO_TARGET_DIR))
export CARGO_TARGET_DIR
RUST_TARGET   := $(CARGO_TARGET_DIR)/$(CARGO_PROFILE)
CARGO_FLAGS   := $(if $(filter release,$(CARGO_PROFILE)),--release,)
TCLEXT_CFLAGS := -std=c11 -O2 -fPIC -fvisibility=hidden -DUSE_TCL_STUBS \
                 -I$(TCL9_INCLUDE) -I$(EXT_COMMON) -Wall -Wextra -Werror
# tacky-crypto's static library and what a link of it needs beside libc (its
# `--print native-static-libs`, less what every link has).
TACKY_CRYPTO_A    := $(CARGO_TARGET_DIR)/release/libtacky_crypto.a
TACKY_CRYPTO_LIBS := $(TACKY_CRYPTO_A) -lpthread -ldl -lm

# Every build tree below is overridable, and that is what lets a containerised
# build run over this same checkout without meeting a host-native build in it:
# CMake refuses a cache whose source directory differs from the one it was
# created in, and objects of two glibcs must not mix. docker/in-image-linux.sh
# points all of them into build-linux/. What stays shared, because neither
# tcl.mk nor the Makefile can place it elsewhere, is
# {libtacky.a,dist/,_build/ext/}; a container run therefore replaces those, and
# the next host build remakes them.
OMEMO_BUILD    ?= $(OMEMO_DIR)/build
LIBOMEMO_BUILD ?= $(LIBOMEMO_DIR)/build
# Absolute, like CARGO_TARGET_DIR: the archive rules name these outputs
# through $(abspath), and make matches a prerequisite to a rule by its text.
override OMEMO_BUILD    := $(abspath $(OMEMO_BUILD))
override LIBOMEMO_BUILD := $(abspath $(LIBOMEMO_BUILD))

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
# ext/sqlite3/sqlcipher_tacky.c was read against -- its provider table is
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
SQLITE3_PROVIDER := $(EXT_SRC)/sqlite3/sqlcipher_tacky.c
# What the amalgamation, tclsqlite.c and the provider are compiled with, in
# every build of the package (the shared object here, the static archives in
# the Makefile, native and cross); the wasm worker compiles the same two
# files without the codec and the provider (LOCALSTORE.md §2).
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
                    -DSQLCIPHER_CRYPTO_CUSTOM=sqlcipher_tacky_setup \
                    -DSQLITE_OMIT_CODEC_FROM_TCL -DSQLCIPHER_OMIT_DEFAULT_LOGGING -DHAVE_STDINT_H=1

.PHONY: rust omemo libomemo \
        tacky-crypto sqlite3 tackykeyring tackyxml tackytls tls-test-server tackycore tackycrypto tackyomemo libressl sqlcipher-sources libtacky \
        floor floor-test floor-clean floor-distclean \
        test-rust test-rust-full test-omemo test-media test-media-webrtc test-sqlite3 test-tackykeyring test-tackyxml test-tackytls test-tackycore \
        test-tackycrypto test-libressl test-tackyomemo test-tclemnotify test-tclemnotify-native \
        test-tacky test-tacky-prosody test-tacky-ejabberd test-integration test-tackyd-json test-lib \
        headers check-headers doc check-api gen-api

## floor: everything under the archive that a machine's own Tcl can load --
##   the crates, tacky-omemo, the media backend MEDIA_BACKEND names, the
##   shared extensions in _build/ext/, and the load check. What build.mk's `all` and this
##   repository's `make` build before the archive itself.
floor: rust tacky-crypto omemo media sqlite3 tackykeyring tackyxml tackytls tackycore tackycrypto tackyomemo another-tacky

## rust: the keyring, session and core crates
##   Pure Rust and rustls: nothing here reads the LibreSSL prefix since the
##   storage crate went (2026-09-29).
rust:
	$(CARGO) build $(CARGO_WS) --workspace

## tacky-crypto: the crypto crate's static library, release -> $(TACKY_CRYPTO_A)
##   What the tclcrypto package and SQLCipher's provider link (and, once
##   tacky-omemo moves, everything that takes LibreSSL's libcrypto today).
tacky-crypto: $(TACKY_CRYPTO_A)

$(TACKY_CRYPTO_A): $(wildcard $(TACKY_CRYPTO_DIR)/src/*.rs) $(TACKY_CRYPTO_DIR)/Cargo.toml $(TACKY_CRYPTO_DIR)/Cargo.lock
	$(CARGO) build $(TACKY_CRYPTO_WS) --release --lib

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

## media: the one media backend MEDIA_BACKEND names -- webrtc: its library,
##   dist/libtacky_webrtc.so (`webrtc` below); another-rtc: the three Tcl
##   extensions of ext/another_rtc over another-rtc's engines, into
##   _build/ext/another_rtc/{rtc,audio,video}; none: nothing. Never both, and
##   nothing of the other one is fetched or built.
.PHONY: media another-rtc another-rtc-checkout
media: $(if $(MEDIA_ANOTHER_RTC),another-rtc) $(if $(MEDIA_WEBRTC),webrtc)

# another-rtc's make with what its interface takes (another-rtc's README): its
# build tree and downloads, the LibreSSL prefix it builds libdatachannel's
# DTLS against, and the parallelism. No Tcl: since its v0.2 another-rtc is C
# alone, and the Tcl bindings are ext/another_rtc here (below).
ANOTHER_RTC_MAKE = $(MAKE) -C $(ANOTHER_RTC_DIR) BUILD_DIR=$(ANOTHER_RTC_BUILD) \
    DL_DIR=$(ANOTHER_RTC_DL) LIBRESSL_PREFIX=$(LIBRESSL_PREFIX) JOBS=$(JOBS)
# What its `engines` and `libdatachannel` leave in that tree, which the
# bindings' CMake project (ext/another_rtc/CMakeLists.txt) is handed.
ANOTHER_RTC_PREFIX     := $(ANOTHER_RTC_BUILD)/prefix
ANOTHER_RTC_RTCMA_TREE := $(ANOTHER_RTC_BUILD)/rtcma
ANOTHER_RTC_RTCMV_TREE := $(ANOTHER_RTC_BUILD)/rtcmv
ANOTHER_RTC_TCL_SRC    := $(TACKY_DIR)/ext/another_rtc
ANOTHER_RTC_TCL_BUILD  ?= $(ANOTHER_RTC_BUILD)/tcl
ANOTHER_RTC_TCL_SRCS   := $(ANOTHER_RTC_TCL_SRC)/CMakeLists.txt $(wildcard $(ANOTHER_RTC_TCL_SRC)/*/*.c $(ANOTHER_RTC_TCL_SRC)/*/*.h $(ANOTHER_RTC_TCL_SRC)/*/pkgIndex.tcl)
# Tk 9's headers and stub library, for another_rtc::view (the Tk photo
# sink): built when the headers are there, left out with a note otherwise
# (the Linux image has Tk's library for the Tk example but not its headers).
TK9_INCLUDE   ?= $(if $(ANOTHER_IM_TK9_INCLUDE),$(ANOTHER_IM_TK9_INCLUDE),/usr/include/tk9.0)
TK9_STUB      ?= $(if $(ANOTHER_IM_TK9_STUB),$(ANOTHER_IM_TK9_STUB),/usr/lib/x86_64-linux-gnu/libtkstub9.0.a)
# $(call another_rtc_tcl_configure,BUILD,INSTALL_PREFIX,RTCMA_TREE,RTCMV_TREE,EXTRA)
define another_rtc_tcl_configure
	$(CMAKE) -S $(ANOTHER_RTC_TCL_SRC) -B $(1) -G Ninja -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(ANOTHER_RTC_PREFIX) -DCMAKE_INSTALL_PREFIX=$(abspath $(2)) \
	    -DANOTHER_RTC_DIR=$(ANOTHER_RTC_DIR) -DANOTHER_RTC_RTCMA_TREE=$(3) -DANOTHER_RTC_RTCMV_TREE=$(4) \
	    -DTCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DTCL_STUB_LIBRARY=$(TCL9_STUB) -DTCLSH=$$(command -v $(TCLSH9)) \
	    -DTK_INCLUDE_DIR=$(TK9_INCLUDE) -DTK_STUB_LIBRARY=$(TK9_STUB) $(5)
endef

# The checkout is there, or the build stops with the command that makes it.
another-rtc-checkout:
	@test -f $(ANOTHER_RTC_DIR)/Makefile || { \
	   echo "deps.mk: another-rtc is not checked out at $(ANOTHER_RTC_DIR) (MEDIA_BACKEND=another-rtc):"; \
	   echo "    git submodule update --init --checkout --recursive native/tacky-media/another-rtc"; \
	   echo "  or ANOTHER_RTC_DIR=<a checkout of it> (deps.mk, MEDIA_BACKEND)"; exit 1; }

## another-rtc: the three Tcl 9 extensions of ext/another_rtc (another_rtc::rtc,
##   ::audio, ::video, and ::view where Tk's headers are) into
##   _build/ext/another_rtc/{rtc,audio,video} (MEDIA_BACKEND=another-rtc's
##   `media`): another-rtc's `engines` and `libdatachannel` first, through its
##   own make, from the submodule another-rtc/ or ANOTHER_RTC_DIR, against the
##   tree's LibreSSL (its make decides what of that is up to date), then the
##   bindings' CMake project over what those left. `another-rtc-generate`
##   rewrites ext/another_rtc/rtc/rtc_generated.{c,h} from the submodule's
##   libdatachannel header, `another-rtc-check-generated` checks them.
another-rtc: another-rtc-checkout $(LIBRESSL_LIB)
	$(ANOTHER_RTC_MAKE) engines libdatachannel
	$(call another_rtc_tcl_configure,$(ANOTHER_RTC_TCL_BUILD),$(EXT_DIR),$(ANOTHER_RTC_RTCMA_TREE),$(ANOTHER_RTC_RTCMV_TREE),)
	$(NINJA) -C $(ANOTHER_RTC_TCL_BUILD) -j $(JOBS)
	$(CMAKE) --install $(ANOTHER_RTC_TCL_BUILD)

.PHONY: another-rtc-generate another-rtc-check-generated
ANOTHER_RTC_RTC_H := $(ANOTHER_RTC_DIR)/third_party/libdatachannel/include/rtc/rtc.h
another-rtc-generate: another-rtc-checkout
	$(TCLSH9) $(ANOTHER_RTC_TCL_SRC)/rtc/gen.tcl -h $(ANOTHER_RTC_RTC_H) -o $(ANOTHER_RTC_TCL_SRC)/rtc/rtc_generated.c
another-rtc-check-generated: another-rtc-checkout
	@d=$$(mktemp -d); trap 'rm -rf $$d' EXIT; \
	 $(TCLSH9) $(ANOTHER_RTC_TCL_SRC)/rtc/gen.tcl -h $(ANOTHER_RTC_RTC_H) -o $$d/rtc_generated.c 2>/dev/null && \
	 diff -u $(ANOTHER_RTC_TCL_SRC)/rtc/rtc_generated.c $$d/rtc_generated.c && \
	 diff -u $(ANOTHER_RTC_TCL_SRC)/rtc/rtc_generated.h $$d/rtc_generated.h && \
	 echo "another-rtc-check-generated: ext/another_rtc/rtc/rtc_generated.{c,h} are current"

## webrtc: the webrtc backend's library, dist/libtacky_webrtc.so, when
##   MEDIA_BACKEND is webrtc (platforms/webrtc.mk linux-so: the pinned
##   libwebrtc prebuilt and Chromium's clang are fetched by checksum, the
##   wrapper is compiled against the bundled interpreter's prefix)
.PHONY: webrtc
# That file's variables (WEBRTC_PREBUILT, WEBRTC_BUILD, ...) reach it from
# the command line; WEBRTC_TCL_PREFIX also from the Makefile, which names
# tcl.mk's prefix (the interpreter libtacky.a carries) and builds it first.
webrtc:
	$(if $(MEDIA_WEBRTC),$(MAKE) -C $(TACKY_DIR) -f platforms/webrtc.mk linux-so JOBS=$(JOBS) $(if $(WEBRTC_TCL_PREFIX),WEBRTC_TCL_PREFIX=$(WEBRTC_TCL_PREFIX)),@echo "webrtc: MEDIA_BACKEND is $(MEDIA_BACKEND), not webrtc")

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

## sqlite3: the `sqlite3` Tcl package, SQLCipher over tacky-crypto -> _build/ext/sqlite3/
##   Tcl owns SQLite (the user's ruling, 2026-09-29; LOCALSTORE.md §2): the
##   SQLCipher amalgamation and its tclsqlite.c from the pinned tarball,
##   compiled with SQLCIPHER_CFLAGS and our provider
##   ext/sqlite3/sqlcipher_tacky.c against tacky_crypto.h, into one
##   shared object that depends on nothing but the Tcl stubs and the C
##   runtime (libtacky_crypto.a is linked in and its symbols hidden; Rust's
##   unwinder brings libgcc_s). The package version is the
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
# pin: a bump of SQLCIPHER_VER is a re-read of sqlcipher_tacky.c against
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
	    echo "sqlcipher: $@ is not SQLCipher $(SQLCIPHER_VER); ext/sqlite3/sqlcipher_tacky.c is written against that release's crypto.h"; \
	    rm -f $@; exit 1; }

SQLITE3_TCL9_OBJ := $(SQLCIPHER_BUILD)/tcl9
# -std=c11 -O2 -fPIC and the Tcl stubs as TCLEXT_CFLAGS, without its
# -Wall -Wextra -Werror (the amalgamation is not ours to make warning-free)
# and without -fvisibility=hidden for tclsqlite.c, whose Sqlite3_Init is
# declared with Tcl's EXTERN (plain `extern` for a stubs build) and has to
# stay exported; the amalgamation and the provider are hidden, and the
# linker hides everything from the archives (--exclude-libs), so the .so
# exports the package's entry points and nothing of tacky-crypto.
SQLITE3_CFLAGS := -std=c11 -O2 -fPIC -DUSE_TCL_STUBS -I$(TCL9_INCLUDE) -I$(SQLCIPHER_SRC) \
                  -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS)

$(EXT_DIR)/sqlite3/sqlite3.so: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(TACKY_CRYPTO_A)
	mkdir -p $(EXT_DIR)/sqlite3 $(SQLITE3_TCL9_OBJ)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -c -o $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_CFLAGS) -c -o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -Wall -Wextra -Werror -c -o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	$(CC) -shared -o $@ $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o \
	    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL
	printf 'package ifneeded sqlite3 %s [list load [file join $$dir sqlite3[info sharedlibextension]] Sqlite3]\n' \
	    "$$(sed -n 's/^#define SQLITE_VERSION *"\([^"]*\)".*/\1/p' $(SQLCIPHER_AMALG))" \
	    > $(EXT_DIR)/sqlite3/pkgIndex.tcl

## tackykeyring: the `tackykeyring` Tcl 9 extension over tacky-keyring -> _build/ext/tackykeyring/
##   The keyring's C ABI (tacky_keyring_call: one stateless JSON call per
##   method, LOCALSTORE.md §3) as a Tcl command. See ext/tackykeyring/
##   tackykeyring.c and native/tacky-core/src/ffi/keyring.rs. Replaces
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

## tackyxml: the `tackyxml` Tcl 9 extension -> _build/ext/tackyxml/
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

## tackytls: the `tackytls` Tcl 9 extension -> _build/ext/tackytls/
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
##   (native/tacky-core/examples/tls_test_server.rs) -> $(TLS_TEST_SERVER). Run as
##   `tls-test-server --cert PEM`: it writes its certificate to PEM, prints
##   `port N`, and exits when its stdin ends.
TLS_TEST_SERVER := $(RUST_TARGET)/examples/tls-test-server
tls-test-server:
	$(CARGO) build $(CARGO_WS) $(CARGO_FLAGS) -p tacky-core --example tls-test-server

## tackycore: the `tackycore` Tcl 9 extension over the core -> _build/ext/tackycore/
##   tacky-core's frames through two commands (`tacky::core call` and
##   `tacky::core poll`, plus open/destroy/store and the settings, tree and
##   decode conversions), the notify delivered on the Tcl event loop. What
##   lib/taco's conn drives since 2026-09-29. The core's C ABI (tacky_core_*) is in the same
##   shared Rust library as tackykeyring (RUNPATH $ORIGIN/../tackykeyring), header
##   native/tacky-core/include/tacky_core.h. See ext/tackycore/.
tackycore: $(EXT_DIR)/tackycore/tackycore.so

$(EXT_DIR)/tackycore/tackycore.so: $(EXT_SRC)/tackycore/tackycore.c $(EXT_SRC)/tackycore/tackycore.h \
                                   $(FFI_DIR)/include/tacky_core.h $(EXT_COMMON)/another_tcl.h $(EXT_COMMON)/atcl_json.h \
                                   $(EXT_DIR)/tackykeyring/libtacky_core.so
	mkdir -p $(EXT_DIR)/tackycore
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackycore -o $@ $(EXT_SRC)/tackycore/tackycore.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN/../tackykeyring'
	printf 'package ifneeded tackycore 0.1 [list load [file join $$dir tackycore[info sharedlibextension]] Tackycore]\n' \
	    > $(EXT_DIR)/tackycore/pkgIndex.tcl

## tackycrypto: the `tclcrypto` Tcl 9 package over tacky-crypto -> _build/ext/tackycrypto/
##   ext/tackycrypto/tackycrypto.c: the push envelope's X25519/HKDF-SHA256/
##   AES-256-GCM, the boxes, AEAD, random bytes, XEP-0158's hashcash, digests,
##   HMAC, PBKDF2 and a constant-time comparison, bytes in and bytes out, with
##   libtacky_crypto.a linked in and its symbols hidden, so the .so depends
##   only on the Tcl stubs and the C runtime (libgcc_s for Rust's unwinder).
##   The package keeps the name it had as
##   ext/tclcrypto over LibreSSL until 2026-10-07 (`axcrypto` over the FFI's
##   Rust crypto until 2026-09-29): push.tcl, register.tcl, keypair.tcl,
##   chatsync.tcl and file.tcl require it as `tclcrypto`. One object, linked
##   twice: here, and with tests/crypto_faults.c for the fault suite
##   (TACKYCRYPTO_FAULTS), so a coverage build counts both runs in one place.
tackycrypto: $(EXT_DIR)/tackycrypto/tackycrypto.so

TACKYCRYPTO_OBJ := $(EXT_DIR)/tackycrypto/tackycrypto.o
# $(1) the .so, $(2) what it links besides the object and tacky-crypto.
tackycrypto-link = $(CC) $(TCLEXT_CFLAGS) -shared -o $(1) $(TACKYCRYPTO_OBJ) $(2) \
    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL && \
    printf 'package ifneeded tclcrypto 0.2 [list load [file join $$dir tackycrypto[info sharedlibextension]] Tclcrypto]\n' \
        > $(dir $(1))pkgIndex.tcl

$(TACKYCRYPTO_OBJ): $(EXT_SRC)/tackycrypto/tackycrypto.c $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(EXT_COMMON)/another_tcl.h
	mkdir -p $(@D)
	$(CC) $(TCLEXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $@ $<

$(EXT_DIR)/tackycrypto/tackycrypto.so: $(TACKYCRYPTO_OBJ) $(TACKY_CRYPTO_A)
	$(call tackycrypto-link,$@,)

## tackyomemo: the `tackyomemo` Tcl 9 extension over tacky-omemo -> _build/ext/tackyomemo/
##   native/tacky-omemo/tcl since 2026-09-29: the binding lives with the library.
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
# _build/ext/ (tackystorage, tclwuffs, the C tackyhttp: the 2026-09-29 review,
# L2) cannot answer a `package require` here that libtacky.a would fail.
EXT_NAMES := sqlite3 tackykeyring tackyxml tackytls tackycore tackycrypto tackyomemo $(if $(MEDIA_ANOTHER_RTC),another_rtc/rtc another_rtc/audio another_rtc/video)

another-tacky: rust omemo sqlite3 tackykeyring tackyxml tackytls tackycore tackycrypto tackyomemo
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
# test-media (MEDIA_BACKEND=another-rtc) enumerates audio devices and cameras; a
# container reports dummy ones, which is enough.

## floor-test: every suite of the floor and of Tacky itself (what `make test`
##   in this repository runs; build.mk's `test` adds the superproject's own)
##   REQUIRE=1 (the gate sets it): a suite whose prerequisite is missing
##   fails instead of printing `skip:` and passing -- test-media-webrtc
##   without dist/libtacky_webrtc.so (MEDIA_BACKEND=webrtc), test-tk-example without wish9.0 or
##   xvfb-run, test-tclemnotify without emcc, node or the Tcl tarball,
##   test-lib without dist/libtacky.a.
floor-test: test-rust test-omemo test-sqlite3 test-libressl test-tackykeyring test-tackyxml test-tackytls test-tackycore test-tackycrypto \
            test-tackyomemo test-tclemnotify test-tclemnotify-native \
            $(if $(MEDIA_ANOTHER_RTC),test-media) \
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
##   README sections rewritten between their markers and nowhere else; and
##   tools/doap.py's (tools/test_doap.py): the status mapping, a row's
##   version, the rows that are not XEPs left out, --check
.PHONY: test-stats
test-stats:
	@python3 $(TACKY_DIR)/tools/test_stats.py
	@python3 $(TACKY_DIR)/tools/test_doap.py

## check-api: schema/tacky.schema.json against the Tcl modules, tackywire's
##   reply table, every client checkout it can see and the files generated
##   from it (tools/api/check.py). A client is seen beside this checkout
##   (the workspace layout) or where API_FLAGS names it (--client
##   anotherim-js=DIR); from a clone of this repository alone there are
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
	$(CARGO) test $(TACKY_CRYPTO_WS)

test-rust-full:
	$(CARGO) test $(CARGO_WS) --workspace

test-omemo: omemo
	$(CTEST) --test-dir $(OMEMO_BUILD) --output-on-failure

## test-media: MEDIA_BACKEND=another-rtc's suites -- another-rtc's own `make test`
##   (its C ctest programs, against the same build tree), the bindings' suites
##   (ctest over ext/another_rtc's tree: the rtc binding's tcltest files, the
##   audio binding on the null backend, the video binding, the viewer under
##   xvfb-run where there is one; the `audible` label, a real device, left
##   out as another-rtc leaves it), then the three extensions load from
##   _build/ext/another_rtc under the machine's tclsh, rtcma sees audio devices
##   and rtcmv answers for cameras (a machine may have none). A script file,
##   not stdin: tclsh exits 0 on stdin errors (ROBOTS.md §9). The Tcl media
##   suites under tests/taco (test-tacky) run against the same extensions.
##   The rtc-ma and rtc-mv ctest runs were test-media-audio and
##   test-media-video here until 2026-10-05.
XVFB_RUN := $(shell command -v xvfb-run 2>/dev/null)
test-media: another-rtc
	$(ANOTHER_RTC_MAKE) test
	$(if $(XVFB_RUN),$(XVFB_RUN) -a) $(CTEST) --test-dir $(ANOTHER_RTC_TCL_BUILD) -LE audible --output-on-failure -j $(JOBS)
	@printf 'lappend auto_path [file normalize %s/another_rtc/rtc] [file normalize %s/another_rtc/audio] [file normalize %s/another_rtc/video]\n' \
	    "$(EXT_DIR)" "$(EXT_DIR)" "$(EXT_DIR)" > .rtc-load.tcl
	@printf 'set bad 0\n' >> .rtc-load.tcl
	@printf 'foreach pkgName {another_rtc::rtc another_rtc::audio another_rtc::video} {\n' >> .rtc-load.tcl
	@printf '  if {[catch {package require $$pkgName} e]} { puts "FAIL $$pkgName: $$e"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   $$pkgName $$e" }\n}\n' >> .rtc-load.tcl
	@printf 'if {!$$bad} { if {[catch {another_rtc::audio::enumerate-devices} d]} { puts "FAIL enumerate-devices: $$d"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   enumerate-devices: [llength $$d] entries" } }\n' >> .rtc-load.tcl
	@printf 'if {!$$bad} { if {[catch {another_rtc::video::enumerate-cameras} d]} { puts "FAIL enumerate-cameras: $$d"; incr bad } \\\n' >> .rtc-load.tcl
	@printf '  else { puts "ok   enumerate-cameras: [llength $$d] entries" } }\n' >> .rtc-load.tcl
	@printf 'exit $$bad\n' >> .rtc-load.tcl
	@$(TCLSH9) .rtc-load.tcl; rc=$$?; rm -f .rtc-load.tcl; exit $$rc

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
##   major format (the tarball's sqlcipher-resources/) and two files the
##   LibreSSL provider wrote (tests/fixtures/) as known answers, the
##   three digests and page sizes. Then test_provider.c: the provider's table
##   called directly, against the RFC and NIST vectors and the inputs
##   SQLCipher never passes.
test-sqlite3: sqlite3
	$(TCLSH9) $(EXT_SRC)/sqlite3/tests/test_sqlite3.tcl $(abspath $(EXT_DIR)/sqlite3) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o,$(SQLITE3_TCL9_OBJ)/test_provider,)
	$(SQLITE3_TCL9_OBJ)/test_provider

# $(1) the provider's object, $(2) the test binary, $(3) extra flags (coverage.mk:
# --coverage). The amalgamation's object brings sqlcipher_log. The
# tacky-crypto calls whose status the provider checks are wrapped, so the
# test can make one fail (test_provider.c's fail_next); a wrapper passes
# every other call to the real function.
SQLITE3_PROVIDER_WRAP := $(foreach f,random hmac_new hmac_finish pbkdf2 aes_encrypt aes_decrypt,-Wl,--wrap=tacky_crypto_$(f))
define sqlite3-provider-test
$(CC) -std=c11 -O0 -g -Wall -Wextra -Werror $(3) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include \
    -o $(2) $(EXT_SRC)/sqlite3/tests/test_provider.c $(1) $(SQLITE3_TCL9_OBJ)/sqlite3.o \
    $(TACKY_CRYPTO_LIBS) $(SQLITE3_PROVIDER_WRAP)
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
##   answers, with a BIO like libdatachannel's, outlives its third retransmission;
##   unpatched, LibreSSL _exit(1)s the process there). About 7 s of timers.
test-libressl: $(LIBRESSL_LIB)
	mkdir -p $(LIBRESSL_BUILD)/tests
	$(CC) -o $(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu $(TACKY_DIR)/tests/c/test_libressl_dtls_mtu.c \
	    -I$(LIBRESSL_PREFIX)/include $(LIBRESSL_PREFIX)/lib/libssl.a $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread
	$(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu

## test-tackycrypto: the tclcrypto package (ext/tackycrypto/tests): keypair
##   shape, a fixed real-envelope vector decrypts, and the failure paths
##   (short/wrong-version envelope, wrong key, tampered ciphertext/tag) all
##   fail closed with the right -errorcode; the hashcash against tcllib's
##   SHA-256; HMAC and PBKDF2 against RFC 4231, 2202 and 6070; `equal`. Then
##   tacky-crypto failing (no entropy, a key derivation, GCM, a digest, HMAC,
##   PBKDF2) under the fault link: the same object with tests/crypto_faults.c
##   and the calls it wraps, in TACKYCRYPTO_FAULTS, which no auto_path
##   reaches (its index provides tclcrypto too).
TACKYCRYPTO_FAULTS ?= $(TACKY_DIR)/_build/fault/tackycrypto
TACKYCRYPTO_FAULT_WRAP := $(foreach f,random hkdf_sha256 aes_gcm_seal aes_gcm_open digest hmac pbkdf2,-Wl,--wrap=tacky_crypto_$(f))
test-tackycrypto: tackycrypto
	$(TCLSH9) $(EXT_SRC)/tackycrypto/tests/test_tackycrypto.tcl $(abspath $(EXT_DIR)/tackycrypto)
	mkdir -p $(TACKYCRYPTO_FAULTS)
	$(call tackycrypto-link,$(TACKYCRYPTO_FAULTS)/tackycrypto.so,-I$(TACKY_CRYPTO_DIR)/include \
	    $(EXT_SRC)/tackycrypto/tests/crypto_faults.c $(TACKYCRYPTO_FAULT_WRAP))
	$(TCLSH9) $(EXT_SRC)/tackycrypto/tests/test_tackycrypto_faults.tcl $(abspath $(TACKYCRYPTO_FAULTS))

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
# into COV_DIR only, so the ordinary trees and _build/ext/ are untouched.
#
## coverage: coverage-rust, coverage-c and coverage-tcl, then the table
## coverage-rust: the workspace's tests with -C instrument-coverage (cargo's
##   own target tree under COV_DIR), merged with llvm-profdata and summarised
##   by llvm-cov export over every test binary; the image has llvm-19, which
##   is rustc 1.85's LLVM, and no cargo-llvm-cov
## coverage-c: tackykeyring, tackyxml, tackytls, tackycore, tackycrypto,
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
COV_EXTS      := tackykeyring tackyxml tackytls tackycore tackycrypto tackyomemo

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
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' $(COV_EXTS)
	$(TCLSH9) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring.tcl $(COV_DIR)/ext/tackykeyring
	$(FAULT_RUN) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring_faults.tcl $(COV_DIR)/ext/tackykeyring
	$(TCLSH9) $(EXT_SRC)/tackyxml/tests/test_tackyxml.tcl $(COV_DIR)/ext/tackyxml
	$(FAULT_RUN) $(EXT_SRC)/tackyxml/tests/test_tackyxml_faults.tcl $(COV_DIR)/ext/tackyxml
	$(TCLSH9) $(EXT_SRC)/tackytls/tests/test_tackytls.tcl $(COV_DIR)/ext/tackytls $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/tackytls/tests/test_tackytls_faults.tcl $(COV_DIR)/ext/tackytls $(TLS_TEST_SERVER)
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackycore.tcl $(COV_DIR)/ext/tackycore
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackycore_faults.tcl $(COV_DIR)/ext/tackycore
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext TACKYCRYPTO_FAULTS=$(COV_DIR)/fault/tackycrypto \
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' test-tackycrypto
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
##   container (podman or docker; CONTAINER_ENGINE picks), needs no root, and
##   tears everything down after. XMPP_PORT puts the server's client port
##   elsewhere than 5222 (the suites and the bot follow), so a second run, or a
##   server already on 5222, need not collide; BOT_READY_TIMEOUT (60 s) is how
##   long the bot is given to come online. The in-process peers remain the method; this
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

## headers: regenerate native/tacky-core/include/tacky_ffi.h with cbindgen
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
##   The C side of the FFI is native/tacky-core/include/tacky_ffi.h,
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
## docs: every generated document at once -- gen-api (docs/API.md, HANDBOOK.md, the
##   dispatch table, the surfaces, the bindings of each client beside this
##   checkout), doc (rustdoc of the three crates into
##   $(CARGO_TARGET_DIR)/doc, never committed; it checks tacky_ffi.h first)
##   and stats. Generated files are never edited by hand. docs/API.md is
##   held to the schema by check-api, in the gate; README.md's counts move
##   with every change to the code, so they are refreshed by `make docs` for
##   a release or a docs commit (tools/stats.py --readme --check says whether
##   they are current) and are not a gate
## doap: schema/tacky.doap (XEP-0453), generated from README.md's feature
##   table by tools/doap.py; `python3 tools/doap.py --check` says whether it
##   is current. Part of `docs`; like stats, not a gate
STATS_COV ?=
.PHONY: stats doap docs
stats:
	python3 $(TACKY_DIR)/tools/stats.py --readme $(if $(STATS_COV),--cov $(abspath $(STATS_COV))) $(TACKY_DIR)

doap:
	python3 $(TACKY_DIR)/tools/doap.py $(TACKY_DIR) > $(TACKY_DIR)/schema/tacky.doap.tmp
	mv $(TACKY_DIR)/schema/tacky.doap.tmp $(TACKY_DIR)/schema/tacky.doap

docs: gen-api doc stats doap


## floor-clean: remove what the floor builds, keep what it fetched
##   Cargo's target tree, the OMEMO and another-rtc build trees, every extension in
##   _build/ext/, libtacky.a and dist/ (the engine with it), the LibreSSL
##   build, the SQLCipher tree and objects, and the zipfs image. Kept: tcl.mk's
##   Tcl toolchain and its downloaded sources under _build/{local,deps} (a long
##   rebuild), the LibreSSL and SQLCipher tarballs, the Go build cache, and the
##   pinned third_party/ clones. `floor-distclean` drops those too.
floor-clean:
	$(CARGO) clean $(CARGO_WS) 2>/dev/null || true
	rm -rf $(OMEMO_BUILD) $(OMEMO_DIR)/build-asan
	rm -rf $(ANOTHER_RTC_BUILD)
	@# Every extension directory, not only today's names: one a removed
	@# extension left behind stays on the suites' auto_path otherwise
	@# (tests/run.tcl globs _build/ext/*). Nothing there is source.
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
