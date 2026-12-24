# platforms/wasm.mk -- the backend for the browser: everything a WebAssembly
# host links and preloads, compiled with Emscripten, into one directory.
#
#   make -f platforms/wasm.mk wasm      -> dist/wasm/   (WASM_OUT moves it)
#   make -f platforms/wasm.mk help
#
# The host is anotherim-js's worker (worker/Makefile there): it compiles
# its own three entry points (src/spike.c, src/tclboot.c, src/tacky.c), adds
# its stand-in packages (tcl/stubs) to the staged tree and links. Everything
# else it used to build itself from this checkout's sources until
# 2026-09-29 and now takes from here, so the backend's pins, flags and
# source lists live in the backend, as android.mk's and ios.mk's do:
#
#   WASM_OUT/lib/libtcl9.0.a        Tcl 9 for wasm32-unknown-emscripten, static,
#                                   no loading (tcl.mk's pinned tarball)
#   WASM_OUT/lib/libtacky-wasm.a    our C, as static packages without stubs:
#                                   core (tacky::core with the
#                                   keyring's commands, without
#                                   tacky::core::net: the core here
#                                   has no TLS and no sockets of
#                                   its own),
#                                   omemo, crypto (ext/crypto), otr
#                                   (ext/otr), mtproto (ext/mtproto),
#                                   olm (ext/olm), openpgp
#                                   (ext/openpgp), livekit
#                                   (ext/livekit: tacky::livekit, and
#                                   tacky::matrixrtc over it, with the
#                                   frame transform's wasm entry
#                                   tacky_wasm_frame_transform),
#                                   the sqlite3 package
#                                   (SQLCipher's amalgamation and tclsqlite.c
#                                   WITHOUT the codec: see "The sqlite3
#                                   package without the codec" below) and the
#                                   Emscripten notifier
#                                   (tclemnotify)
#   WASM_OUT/lib/libtacky_omemo.a the OMEMO ratchet (tacky-omemo with
#                                   tacky-crypto), -C panic=abort, WASM_PROFILE
#   WASM_OUT/lib/libtacky_crypto.a  tacky-crypto, what crypto calls,
#                                   -C panic=abort, WASM_PROFILE
#   WASM_OUT/lib/libtacky_otr.a     tacky-otr (with tacky-crypto), what otr
#                                   calls, -C panic=abort, WASM_PROFILE
#   WASM_OUT/lib/libtacky_mtproto.a tacky-mtproto (with tacky-crypto), what
#                                   mtproto calls, -C panic=abort, WASM_PROFILE
#                                   (both tacky-crypto's until 1.3: a host
#                                   that registers Tackycrypto_Init registers
#                                   Tackyotr_Init and Tackymtproto_Init too
#                                   and links these two archives)
#   WASM_OUT/lib/libtacky_olm.a     tacky-olm (vodozemac), what olm calls,
#                                   -C panic=abort, WASM_PROFILE
#   WASM_OUT/lib/libtacky_openpgp.a tacky-openpgp (rPGP), what openpgp calls,
#                                   -C panic=abort: 3 MB of a page's module
#                                   (0.9 compressed), and only of a host that
#                                   registers Tackyopenpgp_Init
#   WASM_OUT/lib/libtacky_livekit.a tacky-livekit (with tacky-crypto's
#                                   primitives), what livekit calls,
#                                   -C panic=abort, WASM_PROFILE
#   WASM_OUT/lib/libtacky_core.a    tacky-core with the stream core over
#                                   the page's WebSocket (src/stream/browser)
#                                   and the keyring, -C panic=abort,
#                                   WASM_PROFILE (release unless told debug)
#   WASM_OUT/include/               tcl.h and the headers it includes,
#                                   tclemnotify.h, tacky_build.h (the
#                                   protocols built: OMEMO, Olm, OTR,
#                                   MTProto, LiveKit, MatrixRTC and OpenPGP are build
#                                   options, protocols.mk, and
#                                   their objects and archives above are
#                                   only there when built; VERSION's
#                                   `protocols` line says the same)
#   WASM_OUT/fs/                    the interpreter's filesystem, for emcc's
#                                   --preload-file: tcl/library (what the
#                                   backend reads of Tcl's script library:
#                                   see OUT_FS), tcl/tcllib/<module> (the
#                                   modules TCLLIB_MODULES names),
#                                   tcl/tacky (tacky/), tcl/bin/tacky-embed.tcl
#                                   (the worker's entry, written here: see OUT_FS)
#   WASM_OUT/VERSION                the checkout's commit and the pins
#
# Link order does not matter (wasm-ld resolves archives lazily), and the
# host's link line is `-sUSE_ZLIB=1` plus the archives: Tcl takes zlib from
# Emscripten's port.
#
# Nothing here writes into the checkout outside WASM_OUT and WASM_BUILD
# (default dist/wasm and _build/wasm), so a host may build a read-only nested
# checkout by naming both under its own tree. The source tarballs come
# through the backend's own make -- tcl.mk's DEPSDIR for Tcl and tcllib,
# deps.mk's LIBRESSL_BUILD and deps.mk's SQLCIPHER_BUILD for LibreSSL and SQLCipher --
# with their checksums; a caller names those trees the way it names them for
# the native build, and one copy serves both.
#
# Needs emcc (emsdk's 6.0.13 is what the build images carry since 1.2.0;
# Debian's 3.1.69 before), node for nothing, and a Rust with the
# wasm32-unknown-emscripten std (1.99.1 in the images, the crates' floor
# 1.91; with Debian's 3.1.69 only up to 1.85.1, whose std still links
# against its binaryen 120): WASM_CARGO / WASM_RUSTC, or
# ANOTHER_IM_WASM_CARGO / ANOTHER_IM_WASM_RUSTC in the environment, which is
# how the build images name theirs (a distribution rustc has no such std).

TACKY_DIR ?= .
# The protocols the browser build carries: all those the knobs build
# (WITH_OMEMO and the rest, protocols.mk). Olm and MatrixRTC since 1.3.0;
# MatrixRTC's media there is the page's (the `remote` backend), its frames
# encrypted by the page's cryptor or through tacky_wasm_frame_transform.
# MatrixRTC has no object or archive of its own since 1.3.0: the LiveKit
# client's (tackylivekit.o, libtacky_livekit.a) carry it, Tackymatrixrtc_Init
# beside Tackylivekit_Init (WASM_PROTO_EXTS leaves it out).
include $(dir $(lastword $(MAKEFILE_LIST)))../protocols.mk
WASM_PROTOCOLS := $(filter omemo olm otr mtproto livekit matrixrtc openpgp chatmail,$(PROTOCOLS))
WASM_PROTO_EXTS := $(filter-out matrixrtc chatmail,$(WASM_PROTOCOLS))
override TACKY_DIR := $(abspath $(TACKY_DIR))

WASM_OUT   ?= $(TACKY_DIR)/dist/wasm
WASM_BUILD ?= $(TACKY_DIR)/_build/wasm
override WASM_OUT   := $(abspath $(WASM_OUT))
override WASM_BUILD := $(abspath $(WASM_BUILD))

# The source trees, the backend's defaults unless a caller moves them (the
# containers put all three under build-linux/, anotherim-js's standalone
# build under its build/backend/).
DEPSDIR         ?= $(TACKY_DIR)/_build/deps
LIBRESSL_BUILD  ?= $(TACKY_DIR)/_build/libressl
SQLCIPHER_BUILD ?= $(TACKY_DIR)/_build/sqlcipher
override DEPSDIR         := $(abspath $(DEPSDIR))
override LIBRESSL_BUILD  := $(abspath $(LIBRESSL_BUILD))
override SQLCIPHER_BUILD := $(abspath $(SQLCIPHER_BUILD))

# The pins, read from the files that own them so the two cannot drift.
pin = $(shell sed -n 's/^$(1) *:= *//p' $(TACKY_DIR)/$(2))
TCL_VER          := $(call pin,TCL_VER,tcl.mk)
TCLLIB_VER       := $(call pin,TCLLIB_VER,tcl.mk)
LIBRESSL_VER     := $(call pin,LIBRESSL_VER,deps.mk)
SQLCIPHER_VER    := $(call pin,SQLCIPHER_VER,deps.mk)

EMCC    ?= emcc
EMAR    ?= emar
EMCONF  ?= emconfigure
EMCMAKE ?= emcmake
EMMAKE  ?= emmake
CMAKE   ?= cmake
CARGO   ?= cargo
JOBS    ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))

# The Rust half. WASM_PROFILE=debug for a build that keeps debug assertions
# and overflow checks (the browser's worker dies on one, panic=abort); what
# ships is release (the review of 2026-09-29, M4: the worker had built debug).
WASM_PROFILE    ?= release
WASM_CARGO      ?= $(if $(ANOTHER_IM_WASM_CARGO),$(ANOTHER_IM_WASM_CARGO),$(CARGO))
WASM_RUSTC      ?= $(ANOTHER_IM_WASM_RUSTC)
WASM_TARGET_DIR ?= $(WASM_BUILD)/target
override WASM_TARGET_DIR := $(abspath $(WASM_TARGET_DIR))
CARGO_LOCKED    ?= --locked
RUST_TGT        := wasm32-unknown-emscripten
RUST_A          := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_core.a
TACKY_OMEMO_A       := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_omemo.a
CRYPTO_A        := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_crypto.a
TACKY_OTR_A     := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_otr.a
TACKY_MTPROTO_A := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_mtproto.a
TACKY_OLM_A     := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_olm.a
TACKY_OPENPGP_A     := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_openpgp.a
TACKY_LIVEKIT_A := $(WASM_TARGET_DIR)/$(RUST_TGT)/$(WASM_PROFILE)/libtacky_livekit.a

EXT       := $(TACKY_DIR)/ext
EXT_COMMON_H := $(EXT)/common.h
FFI       := $(TACKY_DIR)/tacky-core
KEYRING   := $(TACKY_DIR)/tacky-keyring
TACKY_OMEMO   := $(TACKY_DIR)/tacky-omemo
TACKYCRYPTO := $(TACKY_DIR)/ext/crypto
CRYPTO_RS := $(TACKY_DIR)/tacky-crypto
TACKY_OTR := $(TACKY_DIR)/tacky-otr
TACKY_MTPROTO := $(TACKY_DIR)/tacky-mtproto
TACKY_OLM := $(TACKY_DIR)/tacky-olm
TACKY_OPENPGP := $(TACKY_DIR)/tacky-openpgp
TACKY_LIVEKIT := $(TACKY_DIR)/tacky-livekit
NOTIFY    := $(TACKY_DIR)/embed
RUST_SRCS := $(shell find $(FFI)/src $(KEYRING)/src -name '*.rs' 2>/dev/null) \
             $(FFI)/Cargo.toml $(KEYRING)/Cargo.toml \
             $(FFI)/Cargo.lock
TACKY_OMEMO_SRCS := $(shell find $(TACKY_OMEMO)/src $(TACKY_DIR)/tacky-crypto/src -name '*.rs' 2>/dev/null) \
                $(TACKY_OMEMO)/Cargo.toml $(TACKY_OMEMO)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
TACKY_OTR_SRCS := $(wildcard $(TACKY_OTR)/src/*.rs $(CRYPTO_RS)/src/*.rs) \
                $(TACKY_OTR)/Cargo.toml $(TACKY_OTR)/Cargo.lock $(CRYPTO_RS)/Cargo.toml
TACKY_MTPROTO_SRCS := $(wildcard $(TACKY_MTPROTO)/src/*.rs $(CRYPTO_RS)/src/*.rs) \
                $(TACKY_MTPROTO)/Cargo.toml $(TACKY_MTPROTO)/Cargo.lock $(CRYPTO_RS)/Cargo.toml
TACKY_OLM_SRCS := $(wildcard $(TACKY_OLM)/src/*.rs) $(TACKY_OLM)/Cargo.toml $(TACKY_OLM)/Cargo.lock
TACKY_OPENPGP_SRCS := $(wildcard $(TACKY_OPENPGP)/src/*.rs) $(TACKY_OPENPGP)/Cargo.toml $(TACKY_OPENPGP)/Cargo.lock
TACKY_LIVEKIT_SRCS := $(wildcard $(TACKY_LIVEKIT)/src/*.rs $(TACKY_LIVEKIT)/src/*/*.rs $(CRYPTO_RS)/src/*.rs) \
                $(TACKY_LIVEKIT)/Cargo.toml $(TACKY_LIVEKIT)/Cargo.lock $(CRYPTO_RS)/Cargo.toml

# Tcl, from the tarball tcl.mk downloads, extracted and configured here:
# that tree carries the native build's objects, and a second architecture's
# must not land beside them.
TCL_TAR    := $(DEPSDIR)/tcl$(TCL_VER)-src.tar.gz
TCLLIB_DIR := $(DEPSDIR)/tcllib-$(TCLLIB_VER)
TCL_SRC    := $(WASM_BUILD)/tcl$(TCL_VER)
TCL_OBJ    := $(WASM_BUILD)/tclwasm
TCL_LIB    := $(TCL_OBJ)/libtcl9.0.a

# Only the tcllib modules the Tcl tree requires (`grep -rhoE 'package require
# +[A-Za-z0-9_:.-]+' tacky/ bin/`): all of tcllib is 56 MB, these under 1.5.
TCLLIB_MODULES ?= snit base64 sha1 control

SSL_TAR := $(LIBRESSL_BUILD)/libressl-$(LIBRESSL_VER).tar.gz
SSL_SRC := $(WASM_BUILD)/libressl-$(LIBRESSL_VER)
SSL_OBJ := $(WASM_BUILD)/libressl
SSL_LIB := $(SSL_OBJ)/crypto/libcrypto.a

OBJ          := $(WASM_BUILD)/obj

# The sqlite3 package without the codec: deps.mk's SQLCIPHER_CFLAGS minus
# SQLITE_HAS_CODEC, EXTRA_INIT and the provider; THREADSAFE=0 (one thread,
# no pthreads), OMIT_LOAD_EXTENSION (nothing to dlopen). A `PRAGMA key`
# against it is an unknown pragma, which tacky::core::storage refuses up front.
SQLCIPHER_SRC    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER)
SQLCIPHER_AMALG  := $(SQLCIPHER_SRC)/sqlite3.c
SQLCIPHER_TCLSRC := $(SQLCIPHER_SRC)/src/tclsqlite.c
SQLITE_CFLAGS := -DSQLITE_TEMP_STORE=2 -DSQLITE_THREADSAFE=0 -DSQLITE_DQS=0 -DSQLITE_ENABLE_FTS5 \
                 -DSQLITE_OMIT_LOAD_EXTENSION -DHAVE_STDINT_H=1

# -fexceptions: Tcl's and the extensions' objects meet Rust's panic=abort
# archive and emcc's exception runtime in one link. No -DUSE_TCL_STUBS: there
# is no loading, and Tcl_InitStubs is then Tcl_PkgInitStubsCheck, which
# libtcl9.0.a provides.
EMFLAGS  := -O2 -fexceptions -sUSE_ZLIB=1
INCLUDES := -I$(TCL_SRC)/generic -I$(TCL_SRC)/unix -I$(TCL_OBJ) -I$(NOTIFY)
EXT_INCLUDES := -I$(EXT)/core

PKG_OBJS := $(OBJ)/keyring.o $(OBJ)/xml.o $(OBJ)/json.o $(OBJ)/core.o $(OBJ)/ws.o $(OBJ)/view.o \
            $(foreach p,$(WASM_PROTO_EXTS),$(OBJ)/tacky$(p).o) \
            $(OBJ)/tackycrypto.o $(OBJ)/sqlite3.o $(OBJ)/tclsqlite.o \
            $(OBJ)/tclemnotify.o

OUT_LIBS := $(WASM_OUT)/lib/libtcl9.0.a $(WASM_OUT)/lib/libtacky-wasm.a \
            $(WASM_OUT)/lib/libtacky_core.a $(WASM_OUT)/lib/libtacky_crypto.a \
            $(foreach p,$(WASM_PROTO_EXTS),$(WASM_OUT)/lib/libtacky_$(p).a)
OUT_HDRS := $(WASM_OUT)/include/.stamp
OUT_FS   := $(WASM_OUT)/fs/.stamp
STAGED_SRCS := $(shell find $(TACKY_DIR)/tacky -type f 2>/dev/null)

# Emscripten's cache, where its sysroot and ports live (zlib, for Tcl).
# The build images carry emsdk's, writable with the zlib port prebuilt, and
# set EM_CONFIG, so nothing below applies there. It is for a host with
# Debian's emscripten, which keeps a prebuilt, read-only and frozen cache
# under /usr/share (FROZEN_CACHE), so `-sUSE_ZLIB=1` dies fetching the port
# into it, and a user's own cache elsewhere starts empty: unless the caller
# has set them, a cache that is not writable, or empty where a seed exists,
# is replaced by a copy under WASM_BUILD seeded from the distribution's, and
# a frozen config by the same config thawed.
EM_SEED     ?= /usr/share/emscripten/cache
EM_DEB_CONF ?= /usr/share/emscripten/.emscripten
EM_READY    :=
ifeq ($(EM_CACHE),)
EM_CACHE_DEFAULT := $(shell em-config CACHE 2>/dev/null)
ifeq ($(shell [ -n "$(EM_CACHE_DEFAULT)" ] && [ -w "$(EM_CACHE_DEFAULT)" ] && { [ -e "$(EM_CACHE_DEFAULT)/sysroot_install.stamp" ] || [ ! -e "$(EM_SEED)/sysroot_install.stamp" ]; } && echo ok),)
export EM_CACHE := $(WASM_BUILD)/.emcache
EM_READY += $(WASM_BUILD)/.emcache/.seeded
endif
endif
ifeq ($(EM_CONFIG),)
ifneq ($(shell grep -qs '^FROZEN_CACHE *= *True' $(EM_DEB_CONF) && echo frozen),)
export EM_CONFIG := $(WASM_BUILD)/emscripten.config
EM_READY += $(WASM_BUILD)/emscripten.config
endif
endif

.PHONY: help wasm wasm-toolchain wasm-sources wasm-clean
.DEFAULT_GOAL := help

help:
	@echo "platforms/wasm.mk - the backend for wasm32-unknown-emscripten, into $(WASM_OUT)"
	@echo
	@echo "  wasm            lib/ (Tcl, our packages, the ratchet, the Rust core, tacky-crypto,"
	@echo "                  tacky-olm, tacky-otr, tacky-mtproto, tacky-livekit, tacky-openpgp),"
	@echo "                  include/, fs/ (the preloaded tree) and VERSION"
	@echo "  wasm-sources    only fetch the source tarballs (through the backend's make)"
	@echo "  wasm-toolchain  say what is missing: emcc, a Rust with the $(RUST_TGT) std"
	@echo "  wasm-clean      drop $(WASM_OUT) and $(WASM_BUILD)"
	@echo
	@echo "WASM_PROFILE=$(WASM_PROFILE) (release|debug), WASM_OUT, WASM_BUILD, DEPSDIR,"
	@echo "LIBRESSL_BUILD, SQLCIPHER_BUILD, WASM_CARGO, WASM_RUSTC, WASM_TARGET_DIR."

## wasm: everything a browser host links and preloads, into WASM_OUT
wasm: wasm-toolchain $(OUT_LIBS) $(OUT_HDRS) $(OUT_FS) $(WASM_OUT)/VERSION
	@echo "$(WASM_OUT) ready ($(WASM_PROFILE) Rust core)"

wasm-sources: $(TCL_TAR) $(TCLLIB_DIR) $(SSL_TAR) $(SQLCIPHER_AMALG)

wasm-toolchain:
	@command -v $(EMCC) >/dev/null 2>&1 || { \
	    echo "emcc not found: the wasm backend is compiled with Emscripten."; \
	    echo "    sudo apt install emscripten   # or emsdk, then EMCC=<path>"; exit 1; }
	@rustc="$(if $(WASM_RUSTC),$(WASM_RUSTC),rustc)"; \
	 sysroot=$$("$$rustc" --print sysroot 2>/dev/null) && [ -d "$$sysroot/lib/rustlib/$(RUST_TGT)" ] || { \
	    echo "no Rust standard library for $(RUST_TGT) ($$rustc: $${sysroot:-not found})."; \
	    echo "    rustup target add $(RUST_TGT), or WASM_CARGO=<cargo> WASM_RUSTC=<rustc>"; exit 1; }

wasm-clean:
	rm -rf $(WASM_OUT) $(WASM_BUILD)

$(WASM_BUILD)/.emcache/.seeded:
	mkdir -p $(@D)
	if [ -e $(EM_SEED)/sysroot_install.stamp ]; then cp -a $(EM_SEED)/. $(@D)/; fi
	touch $@

$(WASM_BUILD)/emscripten.config: $(EM_DEB_CONF)
	mkdir -p $(@D)
	sed 's/^FROZEN_CACHE *=.*/FROZEN_CACHE = False/' $< > $@

# ---------------------------------------------------------------------------
# The sources, through the backend's own make (the Makefile includes tcl.mk
# and deps.mk): their pins and checksums, one copy of each. MAKEOVERRIDES is
# emptied so this file's command line (WASM_OUT=..., a caller's own names)
# does not reach that make, where it would mean nothing or something else;
# the trees it needs are passed by name.
$(TCL_TAR) $(TCLLIB_DIR) $(SSL_TAR) $(SQLCIPHER_AMALG): MAKEOVERRIDES :=
$(TCL_TAR) $(TCLLIB_DIR):
	$(MAKE) -C $(TACKY_DIR) DEPSDIR=$(DEPSDIR) $@
$(SSL_TAR):
	$(MAKE) -C $(TACKY_DIR) LIBRESSL_BUILD=$(LIBRESSL_BUILD) $@
$(SQLCIPHER_AMALG):
	$(MAKE) -C $(TACKY_DIR) SQLCIPHER_BUILD=$(SQLCIPHER_BUILD) $@

# ---------------------------------------------------------------------------
# Tcl. Two things configure has to be told, both found by running it:
# USE_ZLIB (Tcl's bundled zlib is only on tclZlib.c's include path, so
# tclEvent.c fails with "zlib.h not found" once configure picks it; the port
# gives a system header), and no sys/epoll.h (emscripten ships one, the epoll
# notifier then wants sys/queue.h, which it does not; the select notifier
# compiles and tclemnotify replaces it at run time).
$(TCL_SRC)/unix/configure: $(TCL_TAR)
	mkdir -p $(WASM_BUILD)
	tar -xzf $(TCL_TAR) -C $(WASM_BUILD)
	touch $@

$(TCL_OBJ)/Makefile: $(TCL_SRC)/unix/configure | $(EM_READY)
	mkdir -p $(TCL_OBJ)
	cd $(TCL_OBJ) && $(EMCONF) $(TCL_SRC)/unix/configure \
	    --host=wasm32-unknown-emscripten \
	    --disable-shared --disable-load --prefix=/tclwasm \
	    CFLAGS="-O2 -sUSE_ZLIB=1" LDFLAGS="-sUSE_ZLIB=1" \
	    ac_cv_header_sys_epoll_h=no

$(TCL_LIB): $(TCL_OBJ)/Makefile $(TCL_OBJ)/tclExecute.o | $(EM_READY)
	cd $(TCL_OBJ) && $(EMMAKE) $(MAKE) libtcl9.0.a

# Tcl's bytecode engine (TEBCresume, tclExecute.c) kept out of
# JavaScriptCore's optimizing tier. WebKit tiers a hot wasm function up to
# OMG only while its body is at most maximumOMGCandidateCost bytes (100000);
# at -O2 the engine is 49 KB here and 78 KB after the host's Asyncify, just
# under it, and every page load spent over a minute of a core and 1.5-2.5 GB
# of the tab compiling it (Safari on an iPhone: "A problem repeatedly
# occurred", 2026-12-12). TEBC_CFLAGS inlines every static helper into it,
# which puts it over that with room to spare, so it stays in the baseline
# tier (BBQ). TEBC_MIN is checked on the object, before Asyncify grows it
# further (tools/wasm-func-size.py): the build fails if a Tcl update or a
# compiler change shrinks it below.
TEBC_CFLAGS ?= -O1 -mllvm -inline-threshold=100000
TEBC_MIN    ?= 75000
$(TCL_OBJ)/tclExecute.o: $(TCL_OBJ)/Makefile $(TACKY_DIR)/platforms/wasm.mk $(TACKY_DIR)/tools/wasm-func-size.py | $(EM_READY)
	rm -f $@
	cd $(TCL_OBJ) && $(EMMAKE) $(MAKE) tclExecute.o EXTRA_CFLAGS='$(TEBC_CFLAGS)'
	python3 $(TACKY_DIR)/tools/wasm-func-size.py $@ --top 3 --min TEBCresume=$(TEBC_MIN) || { rm -f $@; exit 1; }

# LibreSSL's libcrypto: its cmake knows Emscripten (no assembly), only the
# crypto target (nothing here needs TLS).
$(SSL_LIB): $(SSL_TAR) | $(EM_READY)
	mkdir -p $(WASM_BUILD)
	rm -rf $(SSL_SRC) $(SSL_OBJ)
	tar -xzf $(SSL_TAR) -C $(WASM_BUILD)
	$(EMCMAKE) $(CMAKE) -S $(SSL_SRC) -B $(SSL_OBJ) \
	    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
	    -DBUILD_SHARED_LIBS=OFF -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF \
	    -DENABLE_ASM=OFF -DCMAKE_C_FLAGS="-O2 -fexceptions"
	$(CMAKE) --build $(SSL_OBJ) --target crypto -j $(JOBS)

# Our packages, for the interpreter above.
$(OBJ)/tackyomemo.o: $(EXT)/omemo/omemo.c $(TACKY_OMEMO)/include/tacky_omemo.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_OMEMO)/include -c $< -o $@

$(OBJ)/tackycrypto.o: $(TACKYCRYPTO)/crypto.c $(CRYPTO_RS)/include/tacky_crypto.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(CRYPTO_RS)/include -c $< -o $@

$(OBJ)/tackyotr.o: $(EXT)/otr/otr.c $(TACKY_OTR)/include/tacky_otr.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_OTR)/include -c $< -o $@

$(OBJ)/tackymtproto.o: $(EXT)/mtproto/mtproto.c $(TACKY_MTPROTO)/include/tacky_mtproto.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_MTPROTO)/include -c $< -o $@

$(OBJ)/tackyolm.o: $(EXT)/olm/olm.c $(TACKY_OLM)/include/tacky_olm.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_OLM)/include -c $< -o $@

$(OBJ)/tackyopenpgp.o: $(EXT)/openpgp/openpgp.c $(TACKY_OPENPGP)/include/tacky_openpgp.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_OPENPGP)/include -c $< -o $@

$(OBJ)/tackylivekit.o: $(EXT)/livekit/livekit.c $(TACKY_LIVEKIT)/include/tacky_livekit.h $(EXT_COMMON_H) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -I$(TACKY_LIVEKIT)/include -c $< -o $@

# SQLite's two big loops kept out of WebKit's optimizing wasm tier too (as
# Tcl's TEBCresume, above): sqlite3VdbeExec (48 KB here, 84 KB after
# Asyncify) and the parser (yy_reduce, which the link inlines into
# sqlite3RunParser: 70 KB) each cost about 1 GB of the tab when Safari
# compiled them at sign-in. Each is marked flatten, every call in it
# inlined, in a copy of the amalgamation, which puts both over the 100000
# bytes with room to spare (SQLITE_MIN: checked on the object, and the
# build fails when an SQLite update no longer matches the two lines).
SQLITE_MIN     ?= sqlite3VdbeExec=75000 yy_reduce=100000
$(OBJ)/sqlite3-wasm.c: $(SQLCIPHER_AMALG) $(TACKY_DIR)/platforms/wasm.mk
	mkdir -p $(@D)
	sed -e 's/^SQLITE_PRIVATE int sqlite3VdbeExec($$/SQLITE_PRIVATE __attribute__((flatten)) int sqlite3VdbeExec(/' \
	    -e 's/^static YYACTIONTYPE yy_reduce($$/__attribute__((flatten)) static YYACTIONTYPE yy_reduce(/' $< > $@.tmp
	test $$(grep -c '__attribute__((flatten))' $@.tmp) -eq 2 || { echo "$@: SQLite's sqlite3VdbeExec or yy_reduce line changed"; exit 1; }
	mv $@.tmp $@
$(OBJ)/sqlite3.o: $(OBJ)/sqlite3-wasm.c $(TACKY_DIR)/tools/wasm-func-size.py | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(SQLITE_CFLAGS) -w -c $< -o $@
	python3 $(TACKY_DIR)/tools/wasm-func-size.py $@ --top 3 $(foreach m,$(SQLITE_MIN),--min $(m)) || { rm -f $@; exit 1; }

$(OBJ)/tclsqlite.o: $(SQLCIPHER_AMALG) $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(SQLITE_CFLAGS) $(INCLUDES) -I$(SQLCIPHER_SRC) -c $(SQLCIPHER_TCLSRC) -o $@

# ext/core without tls.c and net.c: the browser's core is built without
# `net` and has no tacky_net_tls_* and no tacky_net_socket_*, so
# TACKY_WITHOUT_TLS keeps Tackycore_Init from providing the TLS commands and
# __EMSCRIPTEN__ the socket commands, and nothing else. ws.c is here: its
# client is the page's WebSocket (tacky-core's src/net/ws/browser.rs). The tacky::core::stream commands
# are here: the core's stream is the page's WebSocket (tacky-core's
# src/stream/browser), and view.c serves them and tackyxml. keyring.c is
# the keyring's commands (tacky::core::keyring::native), the object
# tackykeyring.o of an extension of its own until 2026-10-07.
$(OBJ)/core.o $(OBJ)/xml.o $(OBJ)/json.o $(OBJ)/keyring.o $(OBJ)/ws.o $(OBJ)/view.o: $(OBJ)/%.o: $(EXT)/core/%.c $(EXT)/core/core.h \
        $(EXT)/core/view.h $(EXT)/core/keyring.h $(FFI)/include/tacky_core.h \
        $(EXT_COMMON_H) $(FFI)/include/tacky_ffi.h $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) -DTACKY_WITHOUT_TLS $(INCLUDES) $(EXT_INCLUDES) -c $< -o $@

$(OBJ)/tclemnotify.o: $(NOTIFY)/tclemnotify.c $(NOTIFY)/tclemnotify.h $(TCL_LIB) | $(EM_READY)
	mkdir -p $(@D)
	$(EMCC) $(EMFLAGS) $(INCLUDES) -c $< -o $@

# The Rust half as one static archive. `cargo rustc --crate-type staticlib`
# rather than `cargo build`: the crate also declares a cdylib, and a cdylib
# for wasm has to be a position-independent side module; everything here
# links into one binary. `--no-default-features --features browser` is the
# stream core over the page's
# WebSocket, XMLHttpRequest and timers, whose callbacks wake the host:
# no rustls, tungstenite, hickory or I/O thread. `-C
# panic=abort` is not a size tweak: Rust's emscripten target unwinds with
# the wasm exception proposal, which leaves __cpp_exception undefined against
# the runtime emcc links, and a browser backend has no thread boundary for a
# panic to stop at. `--lib`: the crate has examples too (its test servers).
$(RUST_A): $(RUST_SRCS) | $(EM_READY)
	cd $(FFI) && CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) rustc $(CARGO_LOCKED) --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release) \
	    --no-default-features --features browser --crate-type staticlib

# tacky-crypto the same way: its own workspace, so its manifest is named;
# panic=abort for the reason above.
$(CRYPTO_A): $(wildcard $(CRYPTO_RS)/src/*.rs) $(CRYPTO_RS)/Cargo.toml $(CRYPTO_RS)/Cargo.lock | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) rustc $(CARGO_LOCKED) --manifest-path $(CRYPTO_RS)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release) --crate-type staticlib

# The OMEMO ratchet, a workspace of its own (tacky-crypto beside it by
# path), with the same panic=abort, into the same shared target tree as the
# two above; it declares no cdylib, so a plain build.
$(TACKY_OMEMO_A): $(TACKY_OMEMO_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OMEMO)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

# OTR and MTProto, workspaces of their own with tacky-crypto beside them by
# path, as the ratchet is, into the same shared target tree.
$(TACKY_OTR_A): $(TACKY_OTR_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OTR)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

$(TACKY_MTPROTO_A): $(TACKY_MTPROTO_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_MTPROTO)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

# Olm (vodozemac; its randomness is getrandom's, on this target Emscripten's
# getentropy, the page's crypto.getRandomValues, as tacky-crypto's is) and
# the LiveKit client (tacky-crypto's primitives beside it by path), the same way.
$(TACKY_OLM_A): $(TACKY_OLM_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OLM)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

$(TACKY_OPENPGP_A): $(TACKY_OPENPGP_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_OPENPGP)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

$(TACKY_LIVEKIT_A): $(TACKY_LIVEKIT_SRCS) | $(EM_READY)
	CARGO_TARGET_DIR=$(WASM_TARGET_DIR) \
	    $(if $(WASM_RUSTC),RUSTC=$(WASM_RUSTC)) RUSTFLAGS="-C panic=abort" \
	    $(WASM_CARGO) build $(CARGO_LOCKED) --manifest-path $(TACKY_LIVEKIT)/Cargo.toml --lib --target $(RUST_TGT) \
	    $(if $(filter release,$(WASM_PROFILE)),--release)

# ---------------------------------------------------------------------------
# What a host takes.
$(WASM_OUT)/lib/libtacky-wasm.a: $(PKG_OBJS)
	mkdir -p $(@D)
	rm -f $@
	$(EMAR) rcs $@ $(PKG_OBJS)

$(WASM_OUT)/lib/libtcl9.0.a: $(TCL_LIB)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_omemo.a: $(TACKY_OMEMO_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_core.a: $(RUST_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_crypto.a: $(CRYPTO_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_otr.a: $(TACKY_OTR_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_mtproto.a: $(TACKY_MTPROTO_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_olm.a: $(TACKY_OLM_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_openpgp.a: $(TACKY_OPENPGP_A)
	mkdir -p $(@D)
	cp -f $< $@
$(WASM_OUT)/lib/libtacky_livekit.a: $(TACKY_LIVEKIT_A)
	mkdir -p $(@D)
	cp -f $< $@

$(OUT_HDRS): $(TCL_LIB) $(NOTIFY)/tclemnotify.h $(WASM_BUILD)/protocols.stamp
	rm -rf $(@D)
	mkdir -p $(@D)
	cp $(TCL_SRC)/generic/tcl.h $(TCL_SRC)/generic/tclDecls.h $(TCL_SRC)/generic/tclPlatDecls.h $(@D)/
	cp $(NOTIFY)/tclemnotify.h $(@D)/
	{ echo '/* tacky_build.h - written by platforms/wasm.mk: the end-to-end encryption'; \
	  echo ' * protocols this browser build carries (protocols.mk), so a worker registers'; \
	  echo ' * the Inits and links the archives of these and no others. */'; \
	  echo '#ifndef TACKY_BUILD_H'; echo '#define TACKY_BUILD_H'; \
	  $(foreach p,omemo olm otr mtproto livekit matrixrtc openpgp chatmail,echo '#define TACKY_BUILD_$(call proto-upper,$(p)) $(if $(filter $(p),$(WASM_PROTOCOLS)),1,0)';) \
	  echo '#define TACKY_BUILD_PROTOCOLS "$(WASM_PROTOCOLS)"'; echo '#endif'; } > $(@D)/tacky_build.h
	touch $@

# The protocol set the headers and VERSION were written for: rewritten, and
# so a dependency changed, only when the set changes.
$(WASM_BUILD)/protocols.stamp: FORCE
	@mkdir -p $(@D)
	@echo '$(WASM_PROTOCOLS)' | cmp -s - $@ 2>/dev/null || echo '$(WASM_PROTOCOLS)' > $@
.PHONY: FORCE
FORCE:

# The interpreter's tree, copied rather than symlinked: emcc's file packager
# follows what it is given, and the checkout stays read-only. Of Tcl's
# library only what the backend reads goes in, since a page downloads all of
# it (3.1 MB of 10.3 before 1.2.0): of the encodings the single-byte tables
# (an `S` on the file's second line: cp125x, koi8-*, iso8859-*, mac*, ...,
# which linkmeta's decode_page takes from a page's <meta charset>, so a
# legacy Cyrillic or Central European preview still reads) but none of the
# double-byte, multi-byte and escape ones (the CJK sets, 1.4 MB: a page in
# one decodes as UTF-8, as for any charset Tcl lacks), no tzdata (the
# backend formats in :localtime, which is C, and :UTC, which clock.tcl
# defines itself), no msgs (clock's locales; the backend formats in the C
# locale, and msgcat, which clock.tcl requires, stays), and none of the
# tcltest, http and cookiejar packages (nothing in tacky/ requires them).
$(OUT_FS): $(TCL_SRC)/unix/configure $(TCLLIB_DIR) $(STAGED_SRCS)
	rm -rf $(@D)
	mkdir -p $(@D)/tcl/tcllib $(@D)/tcl/bin
	cp -r $(TCL_SRC)/library $(@D)/tcl/library
	rm -rf $(addprefix $(@D)/tcl/library/,tzdata msgs tcltest http cookiejar)
	for f in $(@D)/tcl/library/encoding/*.enc; do \
	    [ "$$(sed -n 2p $$f | cut -c1)" = S ] || rm -f $$f; done
	for e in ascii iso8859-1 cp1251 cp1252 koi8-r koi8-u iso8859-2 iso8859-5; do \
	    test -f $(@D)/tcl/library/encoding/$$e.enc || { echo "wasm fs: $$e.enc not staged" >&2; exit 1; }; done
	for m in $(TCLLIB_MODULES); do cp -r $(TCLLIB_DIR)/modules/$$m $(@D)/tcl/tcllib/$$m; done
	cp -r $(TACKY_DIR)/tacky $(@D)/tcl/tacky
	# The browser runs on `remote`: nothing of the datachannel backend's Tcl
	# half (its adapter over the native binding) goes in.
	rm -f $(@D)/tcl/tacky/media/media_native.tcl
	# The entry the worker sources before it calls tacky_embed_init: the
	# name and path it has always had, so anotherim-js needs no change; the
	# boot is the one libtacky.a runs (tacky/core/wire.tcl, ::tacky::core::wire::boot).
	printf '%s\n' \
	    '# Written by platforms/wasm.mk: the worker boots the backend as libtacky.a does.' \
	    'package require tacky::core::wire' \
	    'proc tacky_embed_init {args} { ::tacky::core::wire::boot tacky_native_emit {*}$$args }' \
	    > $(@D)/tcl/bin/tacky-embed.tcl
	touch $@

$(WASM_OUT)/VERSION: $(OUT_LIBS) $(OUT_FS) $(WASM_BUILD)/protocols.stamp
	{ echo "commit $$(git -C $(TACKY_DIR) rev-parse HEAD 2>/dev/null || echo unknown)"; \
	  echo "tcl $(TCL_VER)"; echo "tcllib $(TCLLIB_VER)"; echo "libressl $(LIBRESSL_VER)"; \
	  echo "sqlcipher $(SQLCIPHER_VER) (without the codec)"; echo "rust $(WASM_PROFILE)"; \
	  echo "protocols $(or $(WASM_PROTOCOLS),none)"; } > $@
