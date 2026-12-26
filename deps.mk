# deps.mk -- the floor under libtacky.a, buildable from this clone.
#
# Everything the archive merges that is not a Tcl script: the crypto library
# (LibreSSL, from a pinned tarball), tacky-crypto (the Rust crate that is
# replacing it), the sqlite3 Tcl package (SQLCipher, from a pinned tarball,
# over tacky-crypto), the Rust FFI archive (the keyring and session crates),
# the OMEMO ratchet's archive (tacky-omemo), Olm and Megolm's (tacky-olm,
# over vodozemac), OTR's (tacky-otr) and MTProto's (tacky-mtproto), the one
# native media backend
# MEDIA_BACKEND names (tacky-media's libtackymedia_webrtc or
# libtackymedia, under the one binding ext/media), and the shared Tcl 9
# extensions in _build/ext/ that the test suites load into the machine's own
# tclsh. Plus those suites.
#
# libtacky's own Makefile includes this file, with TACKY_DIR=. -- a clone of
# this repository builds dist/libtacky.a with `make` and runs `make test`
# (README.md, "From this clone"). Every path here is relative to TACKY_DIR,
# and every build tree is a `?=` a caller may move (the containers put them
# all under build-<profile>/).
#
# After what every part shares come the goals that tie it together (floor,
# floor-test, the cleans), then one section per part, in the order their
# variables need: the Rust crates, the Tcl extensions in _build/ext/, the
# media backend and LibreSSL, Tacky's own suites with the coverage goals, and
# the generated documentation.
#
# Two crypto libraries while the one replaces the other (the user's plan of
# 2026-10-07: LibreSSL leaves the tree). tacky-crypto (
# Rust over the RustCrypto crates, a C ABI) is what the tacky::crypto package
# (ext/crypto), the sqlite3 package's SQLCipher
# (tacky-crypto/sqlcipher/sqlcipher_tacky.c) and the OMEMO ratchet (tacky-omemo)
# run on since then. LibreSSL, built here for every build alike since no
# distribution we build on packages it, is left to tacky-media's
# libdatachannel, built against it for DTLS-SRTP (TACKY_MEDIA_MAKE hands it
# the prefix). The
# XMPP stream's TLS is rustls inside
# tacky-core's stream core. OpenSSL left on 2026-09-19 (ROBOTS.md 10.41), and
# the builtin transfer backend's client (tacky/http, Tcl) runs its https
# over tacky::core::net::tls, the same rustls.
# Nothing here needs mbedtls.

TACKY_DIR     ?= .

# MEDIA_BACKEND: the one native media backend this build carries, never two
# (tacky/xmpp/calls/media.tcl: one per build, no fallback between them):
#
#   webrtc   libwebrtc: tacky-media's libtackymedia_webrtc.so (its
#            webrtc.mk: tacky_media.h over a pinned prebuilt libwebrtc) in
#            dist/ beside the archive, loaded by path rather than linked
#            (`make webrtc`), under the binding ext/media built with no
#            implementation linked in, which libtacky.a merges. The default,
#            and what every build that bundles libwebrtc uses: Android, iOS
#            and Windows are webrtc-only (platforms/*.mk), the desktop
#            packages ship the library.
#   datachannel  tacky-media's in-process stack, for a build without
#            libwebrtc (optional): its `make install` puts libtackymedia
#            (tacky_media.h's library, over libdatachannel, rtc-ma and rtc-mv)
#            and the libdatachannel it links into TACKY_MEDIA_BUILD/stage,
#            built against this tree's LibreSSL (TACKY_MEDIA_MAKE below), and
#            the binding is linked against it into EXT_DIR/media with
#            both libraries beside it; its `make test` runs behind
#            test-media. Not merged into libtacky.a: a bundled host on
#            datachannel loads the shared extension.
#   none     neither: calls run on the host's or the page's stack (the host
#            and remote backends), or nowhere.
#
# MEDIA_BACKENDS, the list this replaced on 2026-10-05, is read once more for
# one release: a single `datachannel` is datachannel (with a warning), a single
# `webrtc` is webrtc; naming two, or anything else, is an error. The
# datachannel backend's earlier values of MEDIA_BACKEND itself
# (MEDIA_BACKEND_OLD: its first name, before the repository was renamed, and
# `another-rtc`, its name until 2026-10-07) are read as datachannel the same
# way, for one release.
comma         := ,
MEDIA_BACKEND ?= webrtc
ifneq ($(origin MEDIA_BACKENDS),undefined)
MEDIA_BACKENDS_LIST := $(sort $(subst $(comma), ,$(MEDIA_BACKENDS)))
ifneq ($(words $(MEDIA_BACKENDS_LIST)),1)
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) names $(words $(MEDIA_BACKENDS_LIST)) backends: a build carries one native media backend since 2026-10-05, never both -- say MEDIA_BACKEND=webrtc, datachannel or none (MEDIA_BACKENDS is gone))
endif
ifeq ($(MEDIA_BACKENDS_LIST),datachannel)
$(warning MEDIA_BACKENDS=datachannel is MEDIA_BACKEND=datachannel since 2026-10-05; read so for this release)
override MEDIA_BACKEND := datachannel
else ifeq ($(MEDIA_BACKENDS_LIST),webrtc)
$(warning MEDIA_BACKENDS=webrtc is MEDIA_BACKEND=webrtc since 2026-10-05; read so for this release)
override MEDIA_BACKEND := webrtc
else
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) is not a backend: MEDIA_BACKENDS is gone since 2026-10-05, say MEDIA_BACKEND=webrtc, datachannel or none)
endif
endif
MEDIA_BACKEND_OLD := fartc another-rtc
ifeq ($(words $(MEDIA_BACKEND)),1)
ifneq ($(filter $(MEDIA_BACKEND_OLD),$(MEDIA_BACKEND)),)
$(warning MEDIA_BACKEND=$(MEDIA_BACKEND) is MEDIA_BACKEND=datachannel; read so for this release)
override MEDIA_BACKEND := datachannel
endif
endif
ifneq ($(words $(MEDIA_BACKEND)),1)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND): one backend, never both -- webrtc, datachannel or none)
endif
ifeq ($(filter webrtc datachannel none,$(MEDIA_BACKEND)),)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND) is not a media backend: webrtc, datachannel or none)
endif
MEDIA_DATACHANNEL := $(filter datachannel,$(MEDIA_BACKEND))
MEDIA_WEBRTC  := $(filter webrtc,$(MEDIA_BACKEND))

# The end-to-end encryption protocols this build carries (WITH_OMEMO,
# WITH_OLM, WITH_OTR, WITH_MTPROTO, WITH_MATRIXRTC, WITH_OPENPGP, on by default):
# protocols.mk, which platforms/*.mk include too.
# Beside this file, wherever TACKY_DIR points (a scratch tree of test-build's).
include $(dir $(lastword $(MAKEFILE_LIST)))protocols.mk

# Every build tree below is overridable, and that is what lets a containerised
# build run over this same checkout without meeting a host-native build in it:
# CMake refuses a cache whose source directory differs from the one it was
# created in, and objects of two glibcs must not mix. docker/in-image.sh
# points all of them into _build/linux/, BUILDDIR and with it the archive
# included. What stays shared, because neither tcl.mk nor the Makefile can
# place it elsewhere, is {dist/,_build/ext/}; a container run therefore
# replaces those, and the next host build remakes them.
CARGO         ?= cargo
CMAKE         ?= cmake
NINJA         ?= ninja
CTEST         ?= ctest
BUILD_TYPE    ?= Release
JOBS          ?= $(shell nproc 2>/dev/null || echo 4)  # every thread, for every build and test (the user, 2026-10-07; every thread but one until then)

# The machine's Tcl 9, for the shared extensions and the suites (the archive's
# interpreter is the one tcl.mk builds, and is not this). The build
# images state theirs in the environment (docker/linux.Dockerfile:
# ANOTHER_IM_TCLSH9 and the two beside it), so a plain `make` there finds
# Debian's 9.0, which is also the default: the one interpreter.
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)

# Our own native C is built hardened; coverage swaps HARDEN_O2 for -O0, which
# _FORTIFY_SOURCE refuses.
HARDEN_O2     := -O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 -fstack-protector-strong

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

# A suite's skip: `skip: <why>` and success, or with REQUIRE=1 a failure
# (the 2026-09-29 review, M1: two gate suites skipped and counted as passes).
#   $(call skip,<why>)   in a recipe's shell, as its last word on the line
REQUIRE ?=
skip = { if [ "$(REQUIRE)" = 1 ]; then echo "FAIL (REQUIRE=1): $(1)" >&2; exit 1; fi; echo "skip: $(1)"; exit 0; }

.PHONY: floor floor-test floor-clean floor-distclean

## floor: everything under the archive that a machine's own Tcl can load --
##   the crates, the media backend MEDIA_BACKEND names, the
##   shared extensions in _build/ext/, and the load check. What this repository's `make`
##   builds before the archive itself.
floor: rust tacky-crypto media sqlite3 core crypto $(PROTO_EXTS) another-tacky

## config: what this build carries, as `make all` prints it first: the
##   media backend, each end-to-end encryption protocol on or off (the
##   WITH_* knobs above) and the crates' versions
.PHONY: config prune-off-exts
crate-version = $(shell sed -n 's/^version *= *"\(.*\)"/\1/p' $(TACKY_DIR)/$(1)/Cargo.toml 2>/dev/null | head -1)
proto-crate = $(if $(filter matrixrtc,$(1)),tacky-livekit,$(if $(filter chatmail,$(1)),tacky-openpgp,tacky-$(1)))
proto-state = $(if $(filter $(1),$(PROTOCOLS)),on   $(if $(filter matrixrtc chatmail,$(1)),over )$(call proto-crate,$(1)) $(call crate-version,$(call proto-crate,$(1))),$(if $(and $(filter livekit matrixrtc,$(1)),$(if $(LIVEKIT_IN_TREE),,x)),absent (not built: no tacky-livekit in this tree),off  (WITH_$(call proto-upper,$(1))=0)))
media-version := $(shell awk '/^project.tacky_media VERSION/ { print $$3; exit }' $(TACKY_DIR)/tacky-media/CMakeLists.txt 2>/dev/null)
config-line = $(info $(shell printf '  %-15s %s' '$(1)' '$(2)'))
define config-info
$(info libtacky build configuration (deps.mk; make config))
$(call config-line,media backend,$(MEDIA_BACKEND)$(if $(MEDIA_DATACHANNEL)$(MEDIA_WEBRTC), (tacky-media $(media-version))))
$(foreach p,$(PROTOCOLS_KNOWN),$(call config-line,$(p),$(call proto-state,$(p))))
$(call config-line,core crates,$(foreach c,tacky-core tacky-keyring tacky-crypto,$(c) $(call crate-version,$(c))))
$(call config-line,protocols,$(or $(PROTOCOLS),none))
endef
config:
	@:$(config-info)

# A protocol left out leaves no binding in _build/ext/: tests/run.tcl and
# the suites put every directory there on auto_path, and one an earlier
# build with the protocol left behind would answer their `package require`.
prune-off-exts:
	$(if $(PROTO_EXTS_OFF),rm -rf $(addprefix $(EXT_DIR)/,$(PROTO_EXTS_OFF)))

# ---------------------------------------------------------------------------
# The suites. Every one runs in-process and needs no network (ROBOTS.md, rule 2);
# the media suites run on each implementation's stand-in devices (rtc-ma's
# null backend and rtc-mv's test camera; libwebrtc's dummy audio module and
# its synthetic camera), so a container without a sound card or a camera
# runs them all.

## floor-test: every suite of the floor and of Tacky itself (what `make test`
##   in this repository runs; build.mk's `test` adds the superproject's own)
##   REQUIRE=1 (the gate sets it): a suite whose prerequisite is missing
##   fails instead of printing `skip:` and passing -- test-media-webrtc
##   without WEBRTC_SO (MEDIA_BACKEND=webrtc), test-tk-example without wish9.0 or
##   xvfb-run, test-tclemnotify without emcc, node or the Tcl tarball,
##   test-wasm-random without emcc, node or the wasm Rust std,
##   test-lib without dist/libtacky.a.
floor-test: test-rust test-sqlite3 test-libressl test-core test-crypto \
            $(addprefix test-,$(PROTO_EXTS)) test-tclemnotify test-tclemnotify-native test-wasm-random \
            $(if $(MEDIA_DATACHANNEL),test-media) \
            $(if $(MEDIA_WEBRTC),test-media-webrtc) \
            test-tacky test-tackyd-json test-lib test-tk-example check-api test-api-rust check-headers check-native-neutral \
            test-build

## floor-clean: remove what the floor builds, keep what it fetched
##   The one shared Cargo target tree (CARGO_TARGET_DIR: no crate here has a
##   tree of its own), the tacky-media build tree, every extension in
##   _build/ext/, libtacky.a and dist/ (the engine with it), the LibreSSL
##   build, the SQLCipher tree and objects, and the zipfs image. Kept: tcl.mk's
##   Tcl toolchain and its downloaded sources under _build/{local,deps} (a long
##   rebuild), the LibreSSL and SQLCipher tarballs, the Go build cache, and the
##   pinned third_party/ clones. `floor-distclean` drops those too.
floor-clean:
	rm -rf $(CARGO_TARGET_DIR)
	rm -rf $(TACKY_MEDIA_BUILD)
	@# Every extension directory, not only today's names: one a removed
	@# extension left behind stays on the suites' auto_path otherwise
	@# (tests/run.tcl globs _build/ext/*). Nothing there is source.
	rm -rf $(wildcard $(EXT_DIR)/*/)
	@# The archive and its objects are tcl.mk's, under its BUILDDIR (the
	@# Makefile's; _build when this file is read alone).
	rm -rf $(TACKY_DIR)/dist $(addprefix $(or $(BUILDDIR),$(TACKY_DIR)/_build)/,libtacky.a \
	       scripts.o scripts.zip shim.o ext-static tackyd.o tackyd_main.o)
	rm -rf $(LIBRESSL_SRC) $(LIBRESSL_BUILD)/build $(LIBRESSL_PREFIX)
	rm -rf $(SQLCIPHER_SRC) $(SQLITE3_TCL9_OBJ)
	rm -f .tacky-load.tcl .rtc-load.tcl $(TACKY_DIR)/tests/.run-one.tcl

## floor-distclean: floor-clean, then also the rebuilt-from-source dependencies
##   tcl.mk's whole _build (its Tcl 9.0 toolchain, the downloaded
##   Tcl/tcllib sources, the LibreSSL tarball and the Go cache). The next
##   build downloads and compiles all of it again.
floor-distclean: floor-clean
	rm -rf $(TACKY_DIR)/_build

# ---------------------------------------------------------------------------
# The eight Rust crates: the keyring (tacky-keyring), the stream core
# (tacky-core, whose `ffi` module is the C ABI every host links),
# tacky-crypto (the primitives), the OMEMO ratchet (tacky-omemo), Olm and
# Megolm (tacky-olm), OTR (tacky-otr), MTProto (tacky-mtproto) and
# the LiveKit client (tacky-livekit, MatrixRTC's and MUX voice's), each
# built by its own manifest into the one shared CARGO_TARGET_DIR.

# No crate here is a Cargo workspace member: since the restructure of
# 2026-10-07 there is no root Cargo.toml, and each crate is its own
# workspace root (every Cargo.toml says so). Every cargo call names its own
# crate's manifest (cargo-in, below); the target tree is CARGO_TARGET_DIR,
# shared by all four crates and exported absolute so the extension and
# archive rules and cargo agree on it wherever make runs.
# --locked on every cargo call: each crate's Cargo.lock is its pin, and a
# manifest edit that would re-resolve it inside a build (the gate's
# included) is an error rather than a lockfile quietly rewritten (the
# 2026-09-29 review, M5). CARGO_LOCKED= for the one run that means to
# update it.
CARGO_LOCKED  ?= --locked
# OFFLINE=1 (release.mk: after `make fetch`, or over a vendor tarball): no
# cargo call reaches the network; the crates come from CARGO_HOME.
ifeq ($(OFFLINE),1)
export CARGO_NET_OFFLINE := true
endif
# cargo-in: $(call cargo-in,DIR) -> --manifest-path DIR/Cargo.toml plus
# --locked, for one crate's own cargo calls.
cargo-in       = --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED)

# The four crates are directories of this repository (plain directories with
# their history since 2026-09-29, ROBOTS.md's "The shape"): the keyring (what
# remains of the storage crate since Tcl took SQLite, tacky-keyring/README.md) and the
# core, the stream core whose `ffi` module (src/ffi/, the crate
# another-xmpp-ffi until then) is the C ABI every host links, one Rust
# library: libtacky_core.a and libtacky_core.so. The XMPP session was the
# crate tacky-xmpp until 2026-10-07; it is Tcl's now (tacky/xmpp/session).
TACKY_KEYRING_DIR := $(TACKY_DIR)/tacky-keyring
TACKY_CORE_DIR    := $(TACKY_DIR)/tacky-core
TACKY_CORE_CARGO     := $(call cargo-in,$(TACKY_CORE_DIR))
TACKY_KEYRING_CARGO  := $(call cargo-in,$(TACKY_KEYRING_DIR))
FFI_DIR           := $(TACKY_CORE_DIR)

# The C ABI header, generated from the Rust by `headers` and checked in.
FFI_HEADER    := $(FFI_DIR)/include/tacky_ffi.h

# tacky-crypto is a workspace of its own too (its Cargo.toml says why), and
# builds into the same CARGO_TARGET_DIR, always in release whatever
# CARGO_PROFILE says: SQLCipher runs 256,000 rounds of PBKDF2 on every
# passphrase open, a second in a debug build.
TACKY_CRYPTO_DIR  := $(TACKY_DIR)/tacky-crypto
TACKY_CRYPTO_CARGO   := $(call cargo-in,$(TACKY_CRYPTO_DIR))

# CARGO_PROFILE picks the Rust build the extensions and the archive link:
# release by default, so a plain `make` gives a shippable _build/ext/ and
# libtacky.a; debug (CARGO_PROFILE=debug) for stepping through tacky-core.
# The default was debug until 1.3.0: hosts that built libtacky without
# naming the profile shipped a debug tacky-core, and sync and the UI were
# slow for it twice (2026-10-30, and the Slint port's Android builds).
# Each profile builds into its own RUST_TARGET; CARGO_PROFILE_STAMP below
# relinks what merges or copies tacky-core when the profile changes.
CARGO_PROFILE ?= release
CARGO_TARGET_DIR ?= $(TACKY_DIR)/_build/target
override CARGO_TARGET_DIR := $(abspath $(CARGO_TARGET_DIR))
export CARGO_TARGET_DIR
RUST_TARGET   := $(CARGO_TARGET_DIR)/$(CARGO_PROFILE)
CARGO_FLAGS   := $(if $(filter release,$(CARGO_PROFILE)),--release,)
# The profile what links tacky-core (_build/ext/core's copy of the library,
# libtacky.a) was last made with: the stamp changes only when CARGO_PROFILE
# does, so switching profiles relinks them instead of keeping the other
# profile's copy, whose time may well be newer than this profile's library.
CARGO_PROFILE_STAMP := $(CARGO_TARGET_DIR)/cargo-profile
$(CARGO_PROFILE_STAMP): FORCE
	@mkdir -p $(@D)
	@echo '$(CARGO_PROFILE)' | cmp -s - $@ || echo '$(CARGO_PROFILE)' > $@
# FORCE is the Makefile's too; deps.mk is also run alone (coverage.mk's
# `make -f deps.mk`), so it names its own.
.PHONY: FORCE
FORCE:
# A debug tacky-core takes the keyring's `test-kdf`: new slots derive with the
# Argon2id parameters TACKY_TEST_ARGON2 names when it is set (tests/run.tcl
# sets 8,1,1 for every suite), and with the full ones when it is not. The
# storage and backup suites derive some 680 times between them; at the full
# cost (134 ms a derivation in this build) they took 201 s, at 8,1,1 105 s
# (2026-11-03, -j 4). Every debug build of the crate gets the same features, so the
# library, the archive and the examples never stand at two feature sets in
# one target tree; a release build never gets it (tacky-keyring refuses), so
# the suites over the default release tree derive at the full cost;
# CARGO_PROFILE=debug buys the cheap one back.
TACKY_CORE_FEATURES := $(if $(filter release,$(CARGO_PROFILE)),,--features tacky-keyring/test-kdf)

# tacky-crypto's static library and what a link of it needs beside libc (its
# `--print native-static-libs`, less what every link has).
TACKY_CRYPTO_A    := $(CARGO_TARGET_DIR)/release/libtacky_crypto.a
TACKY_CRYPTO_LIBS := $(TACKY_CRYPTO_A) -lpthread -ldl -lm

RUST_FFI_SO   := $(RUST_TARGET)/libtacky_core.so
RUST_FFI_SRCS := $(wildcard $(TACKY_CORE_DIR)/src/*.rs $(TACKY_CORE_DIR)/src/*/*.rs $(TACKY_CORE_DIR)/src/*/*/*.rs) \
                 $(wildcard $(TACKY_KEYRING_DIR)/src/*.rs) \
                 $(TACKY_CORE_DIR)/Cargo.toml $(TACKY_KEYRING_DIR)/Cargo.toml \
                 $(TACKY_CORE_DIR)/Cargo.lock

$(RUST_TARGET)/libtacky_core.a $(RUST_FFI_SO) &: $(RUST_FFI_SRCS)
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) $(TACKY_CORE_FEATURES)

# tacky-omemo is a workspace root of its own (tacky-omemo/
# Cargo.toml), with tacky-crypto beside it by path, which cargo builds along
# into the same archive; hence its own manifest and lock, but the one shared
# CARGO_TARGET_DIR, not a target tree of its own. Always release: a debug
# ratchet is slow enough to matter to the suites, and there is no debug
# build of it anyone steps through from here.
TACKY_OMEMO_DIR        := $(TACKY_DIR)/tacky-omemo
TACKY_OMEMO_A          := $(CARGO_TARGET_DIR)/release/libtacky_omemo.a
TACKY_OMEMO_SRCS       := $(wildcard $(TACKY_OMEMO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                      $(TACKY_OMEMO_DIR)/Cargo.toml $(TACKY_OMEMO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml

$(TACKY_OMEMO_A): $(TACKY_OMEMO_SRCS)
	$(CARGO) build --manifest-path $(TACKY_OMEMO_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

# tacky-olm, Olm and Megolm over vodozemac (Matrix's end-to-end encryption),
# a workspace root of its own like tacky-omemo, into the same
# CARGO_TARGET_DIR, always release for the same reason. It shares no crate of
# ours: vodozemac brings its own RustCrypto stack.
TACKY_OLM_DIR          := $(TACKY_DIR)/tacky-olm
TACKY_OPENPGP_DIR      := $(TACKY_DIR)/tacky-openpgp
TACKY_OLM_A            := $(CARGO_TARGET_DIR)/release/libtacky_olm.a
TACKY_OPENPGP_A        := $(CARGO_TARGET_DIR)/release/libtacky_openpgp.a
TACKY_OLM_SRCS         := $(wildcard $(TACKY_OLM_DIR)/src/*.rs) $(TACKY_OLM_DIR)/Cargo.toml $(TACKY_OLM_DIR)/Cargo.lock
TACKY_OPENPGP_SRCS     := $(wildcard $(TACKY_OPENPGP_DIR)/src/*.rs) $(TACKY_OPENPGP_DIR)/Cargo.toml $(TACKY_OPENPGP_DIR)/Cargo.lock

$(TACKY_OLM_A): $(TACKY_OLM_SRCS)
	$(CARGO) build --manifest-path $(TACKY_OLM_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

$(TACKY_OPENPGP_A): $(TACKY_OPENPGP_SRCS)
	$(CARGO) build --manifest-path $(TACKY_OPENPGP_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

# tacky-otr (OTR version 3's cryptography) and tacky-mtproto (MTProto 2.0's
# end-to-end encryption), tacky-crypto's modules until 1.3: workspace roots
# of their own like tacky-omemo, with tacky-crypto beside them by path
# (without its C ABI), into the same CARGO_TARGET_DIR, always release (SMP's,
# DSA's and the D-H's exponentiations are slow unoptimised).
TACKY_OTR_DIR          := $(TACKY_DIR)/tacky-otr
TACKY_OTR_A            := $(CARGO_TARGET_DIR)/release/libtacky_otr.a
TACKY_OTR_SRCS         := $(wildcard $(TACKY_OTR_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                          $(TACKY_OTR_DIR)/Cargo.toml $(TACKY_OTR_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml
TACKY_MTPROTO_DIR      := $(TACKY_DIR)/tacky-mtproto
TACKY_MTPROTO_A        := $(CARGO_TARGET_DIR)/release/libtacky_mtproto.a
TACKY_MTPROTO_SRCS     := $(wildcard $(TACKY_MTPROTO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                          $(TACKY_MTPROTO_DIR)/Cargo.toml $(TACKY_MTPROTO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml

$(TACKY_OTR_A): $(TACKY_OTR_SRCS)
	$(CARGO) build --manifest-path $(TACKY_OTR_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

$(TACKY_MTPROTO_A): $(TACKY_MTPROTO_SRCS)
	$(CARGO) build --manifest-path $(TACKY_MTPROTO_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

# tacky-livekit, the LiveKit client (LiveKit's signalling, its frame
# encryption, the key policy; split out of tacky-matrixrtc in 1.3.0, whose
# Matrix side is Tcl), a workspace root of its own over tacky-crypto by path
# like tacky-omemo, into the same CARGO_TARGET_DIR, always release (a debug
# AES-GCM per frame is slow enough to matter).
TACKY_LIVEKIT_DIR      := $(TACKY_DIR)/tacky-livekit
TACKY_LIVEKIT_A        := $(CARGO_TARGET_DIR)/release/libtacky_livekit.a
TACKY_LIVEKIT_SRCS     := $(wildcard $(TACKY_LIVEKIT_DIR)/src/*.rs $(TACKY_LIVEKIT_DIR)/src/*/*.rs \
                          $(TACKY_DIR)/tacky-crypto/src/*.rs) $(TACKY_LIVEKIT_DIR)/Cargo.toml \
                          $(TACKY_LIVEKIT_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml

$(TACKY_LIVEKIT_A): $(TACKY_LIVEKIT_SRCS)
	$(CARGO) build --manifest-path $(TACKY_LIVEKIT_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

.PHONY: rust tacky-crypto tls-test-server stream-relay ws-test-server test-rust test-rust-full \
        headers check-headers check-native-neutral doc

## rust: the keyring and core crates (the core is the stream core and the C ABI)
##   Pure Rust and rustls: nothing here reads the LibreSSL prefix since the
##   storage crate went (2026-09-29). Each by its own manifest: neither is a
##   Cargo workspace member.
rust:
	$(CARGO) build $(TACKY_KEYRING_CARGO) $(CARGO_FLAGS)
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) $(TACKY_CORE_FEATURES)

## tacky-crypto: the crypto crate's static library, release -> $(TACKY_CRYPTO_A)
##   What the tacky::crypto package and SQLCipher's provider link. The OMEMO
##   ratchet takes the same crate by path and builds it into its own archive
##   (TACKY_OMEMO_A below), so it does not depend on this one.
tacky-crypto: $(TACKY_CRYPTO_A)

$(TACKY_CRYPTO_A): $(wildcard $(TACKY_CRYPTO_DIR)/src/*.rs) $(TACKY_CRYPTO_DIR)/Cargo.toml $(TACKY_CRYPTO_DIR)/Cargo.lock
	$(CARGO) build $(TACKY_CRYPTO_CARGO) --release --lib
	@# cargo hands back an archive it built earlier with that build's
	@# time: touched, so the extensions relink and the next make leaves it be.
	@touch $@


## tls-test-server: the HTTPS peer of the tacky::core::net::tls and tacky::http suites (the
##   latter are tests/client/test_https.tcl and tests/http/)
##   (tacky-core/examples/tls_test_server.rs) -> $(TLS_TEST_SERVER). Run as
##   `tls-test-server --cert PEM`: it writes its certificate to PEM, prints
##   `port N`, and exits when its stdin ends.
TLS_TEST_SERVER := $(RUST_TARGET)/examples/tls-test-server
tls-test-server:
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) $(TACKY_CORE_FEATURES) --example tls-test-server

## stream-relay: the stream core's TLS and WebSocket relay
##   (tacky-core/examples/stream_relay.rs) -> $(STREAM_RELAY): the
##   server end of the tacky::core::stream suites (`--echo`) and the TLS in front of
##   the Tcl peer (`--peer HOST:PORT`). Run as `stream-relay --mode
##   plain|starttls|direct|ws|wss (--echo | --peer HOST:PORT) [--cert PEM]`:
##   it prints `port N` and exits when its stdin ends.
STREAM_RELAY := $(RUST_TARGET)/examples/stream-relay
stream-relay:
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) $(TACKY_CORE_FEATURES) --example stream-relay

## ws-test-server: the WebSocket peer of the tacky::core::net::ws suite
##   (tacky-core/examples/ws_test_server.rs) -> $(WS_TEST_SERVER). Run as
##   `ws-test-server --cert PEM`: it writes its certificate to PEM, prints
##   `port N tls M`, and exits when its stdin ends.
WS_TEST_SERVER := $(RUST_TARGET)/examples/ws-test-server
ws-test-server:
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) $(TACKY_CORE_FEATURES) --example ws-test-server

## test-rust: the short suite -- all eight crates, each by its own manifest
##   (none is a Cargo workspace member), with the keyring crate's key
##   derivation at the test cost (`fast-kdf`: Argon2id 8 MiB x 1 instead of
##   64 MiB x 3, which in a debug build is a second per derivation and dozens of
##   derivations per suite). tacky-omemo's `oracle` feature holds it against
##   the vendored picomemo, so its suite needs a C compiler (the build images
##   have one). Every code path runs; only a guess is cheaper. The gate runs
##   this one.
## test-rust-full: the same at the shipped cost. Run it for a change to the
##   keyring, the backups, the portable backup or the Argon2 parameters -- what
##   would break a file a shipped build wrote -- and before a release.
##   tacky-omemo keeps `oracle`: the interop suite is the point of running it.
test-rust:
	$(CARGO) test $(TACKY_KEYRING_CARGO) --features fast-kdf
	$(CARGO) test $(TACKY_CORE_CARGO) --features tacky-keyring/fast-kdf
	$(CARGO) test $(TACKY_CRYPTO_CARGO)
	$(if $(PROTO_OMEMO),$(CARGO) test $(call cargo-in,$(TACKY_OMEMO_DIR)) --features oracle)
	$(if $(PROTO_OLM),$(CARGO) test $(call cargo-in,$(TACKY_OLM_DIR)))
	$(if $(PROTO_OPENPGP),$(CARGO) test $(call cargo-in,$(TACKY_OPENPGP_DIR)))
	$(if $(PROTO_OTR),$(CARGO) test $(call cargo-in,$(TACKY_OTR_DIR)))
	$(if $(PROTO_MTPROTO),$(CARGO) test $(call cargo-in,$(TACKY_MTPROTO_DIR)))
	$(if $(PROTO_LIVEKIT),$(CARGO) test $(call cargo-in,$(TACKY_LIVEKIT_DIR)))

test-rust-full:
	$(CARGO) test $(TACKY_KEYRING_CARGO)
	$(CARGO) test $(TACKY_CORE_CARGO)
	$(CARGO) test $(TACKY_CRYPTO_CARGO)
	$(if $(PROTO_OMEMO),$(CARGO) test $(call cargo-in,$(TACKY_OMEMO_DIR)) --features oracle)
	$(if $(PROTO_OLM),$(CARGO) test $(call cargo-in,$(TACKY_OLM_DIR)))
	$(if $(PROTO_OPENPGP),$(CARGO) test $(call cargo-in,$(TACKY_OPENPGP_DIR)))
	$(if $(PROTO_OTR),$(CARGO) test $(call cargo-in,$(TACKY_OTR_DIR)))
	$(if $(PROTO_MTPROTO),$(CARGO) test $(call cargo-in,$(TACKY_MTPROTO_DIR)))
	$(if $(PROTO_LIVEKIT),$(CARGO) test $(call cargo-in,$(TACKY_LIVEKIT_DIR)))

## headers: regenerate tacky-core/include/tacky_ffi.h with cbindgen
##   The C ABI header is derived from the Rust doc comments and signatures,
##   never edited. ext/*/*.h only forward to it. cbindgen is handed the
##   crate's own directory (no Cargo workspace to look for since 2026-10-07)
##   and its name.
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
	$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output $(FFI_HEADER) $(FFI_DIR)

## check-headers: fail if a checked-in C header no longer matches the Rust:
##   tacky_ffi.h against what the pinned cbindgen generates, the
##   hand-written tacky_core.h against the `extern "C" fn tacky_stream_*`
##   and `tacky_xml_*` it declares (tools/check-core-header.py: the
##   functions both ways, every parameter's and return's C type), and the
##   two headers compiled together as C11 with -Werror, and tacky_ffi.h's
##   build conditions (tacky_net_socket_* declared natively, not under
##   __EMSCRIPTEN__, the browser build that does not define it). embed/tacky.h is C over C
##   (embed/tacky.c includes it, and tests/embed_host.c compiles against it),
##   so its compiler is its check. tacky_livekit.h is held to its crate the
##   same way, and compiled with tacky_media.h in one unit both ways round
##   (the frame transform's struct and type are in both, behind one guard).
check-headers: check-cbindgen
	@$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output .ffi-header.tmp $(FFI_DIR) 2>/dev/null; \
	if cmp -s .ffi-header.tmp $(FFI_HEADER); then rm -f .ffi-header.tmp; echo "$(FFI_HEADER) is up to date"; \
	else diff -u $(FFI_HEADER) .ffi-header.tmp | head -40; rm -f .ffi-header.tmp; \
	     echo "$(FFI_HEADER) is stale: run 'make headers'" >&2; exit 1; fi
	@python3 $(TACKY_DIR)/tools/check-core-header.py $(FFI_DIR)/include/tacky_core.h $(FFI_DIR)/src
	@printf '#include "tacky_ffi.h"\n#include "tacky_core.h"\n' | \
	 $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -fsyntax-only -I$(FFI_DIR)/include -x c - && \
	 echo "tacky_ffi.h and tacky_core.h compile as C11 with -Werror"
	@printf '#include "tacky_ffi.h"\n#if defined(TACKY_NET_OK) || !defined(TACKY_NET_TLS_OK)\n#error the browser build declares the socket, or not the TLS client\n#endif\n' | \
	 $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -D__EMSCRIPTEN__ -fsyntax-only -I$(FFI_DIR)/include -x c - && \
	 printf '#include "tacky_ffi.h"\n#if !defined(TACKY_NET_OK)\n#error a native build lacks the socket\n#endif\n' | \
	 $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -fsyntax-only -I$(FFI_DIR)/include -x c - && \
	 echo "tacky_ffi.h declares tacky_net_socket_* natively and not under __EMSCRIPTEN__"
	@python3 $(TACKY_DIR)/tools/check-core-header.py $(TACKY_LIVEKIT_DIR)/include/tacky_livekit.h \
	     $(TACKY_LIVEKIT_DIR)/src 'tacky_livekit_'
	@printf '#include "tacky_livekit.h"\n' | \
	 $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -fsyntax-only -I$(TACKY_LIVEKIT_DIR)/include -x c - && \
	 echo "tacky_livekit.h compiles as C11 with -Werror"
	@for order in 'tacky_media.h tacky_livekit.h' 'tacky_livekit.h tacky_media.h'; do \
	   set -- $$order; \
	   printf '#include "%s"\n#include "%s"\nstatic tacky_media_frame_transform_fn f = tacky_livekit_frame_transform;\nint g(void) { return f != 0 && TACKY_MEDIA_FRAME_SLACK == 64 && TACKY_MEDIA_CODEC_AV1 == 5; }\n' $$1 $$2 | \
	   $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -fsyntax-only -I$(TACKY_LIVEKIT_DIR)/include \
	     -I$(TACKY_DIR)/tacky-media/include -x c - || exit 1; done && \
	 echo "tacky_media.h and tacky_livekit.h compile together, either first, one frame transform type"

## check-native-neutral: nothing under a tacky-*/ directory knows Tcl: no
##   file includes tcl.h or tk.h or names a Tcl_ or Tk_ identifier, and no
##   Rust, C or TOML source names a path under ext/ or tacky/, comments
##   included (a README may point to the bindings). What is Tcl lives in
##   ext/ and tacky/. The submodules (.gitmodules) are other repositories,
##   under their own rules; nothing else is left out (tacky-media/webrtc has
##   no Tcl since the media merge, and the old C OMEMO glue over libomemo-c
##   went with the ratchet's arrival).
check-native-neutral:
	@cd $(TACKY_DIR) && \
	 prune=$$(for d in $$(sed -n 's/^[[:space:]]*path = //p' .gitmodules); do \
	          printf -- '-path %s -prune -o ' "$$d"; done); \
	 files=$$(find $$(ls -d tacky-*/ | sed 's:/$$::') $$prune -type f -print); \
	 hits=$$( { printf '%s\n' $$files | xargs -r grep -InE '#[[:space:]]*include[[:space:]]*[<"]([^>"]*/)?(tcl|tk)\.h[>"]|\b(Tcl|Tk)_[A-Za-z]'; \
	           printf '%s\n' $$files | grep -E '\.(rs|c|h|cc|cpp|hpp|toml)$$' | \
	             xargs -r grep -InE '(^|[^A-Za-z0-9_./-])(\.\./)*(ext|tacky)/[A-Za-z_]'; } ); \
	 if [ -n "$$hits" ]; then printf '%s\n' "$$hits"; \
	     echo "check-native-neutral: a tacky-*/ directory must not know Tcl (tcl.h, Tcl_*, or a path into ext/ or tacky/)" >&2; exit 1; fi; \
	 echo "check-native-neutral: nothing under a tacky-*/ directory knows Tcl"

## doc: API documentation for the two Rust crates (rustdoc, all features)
##   Neither is a Cargo workspace member, so this is two runs, one per
##   manifest, with the same flags. Warnings are errors: a broken intra-doc
##   link or an undocumented public item fails the build. Entry points
##   afterwards, under CARGO_TARGET_DIR:
##     doc/tacky_keyring/index.html
##     doc/tacky_core/index.html
##   The C side of the FFI is tacky-core/include/tacky_ffi.h,
##   generated from the same doc comments; `doc` checks it is current.
doc: check-headers
	RUSTDOCFLAGS="-D warnings" $(CARGO) doc $(TACKY_KEYRING_CARGO) --no-deps --all-features
	RUSTDOCFLAGS="-D warnings" $(CARGO) doc $(TACKY_CORE_CARGO) --no-deps --all-features
	@echo
	@echo "open $(CARGO_TARGET_DIR)/doc/tacky_keyring/index.html (keyring), .../tacky_core (the stream core and its C ABI, module ffi)"

# ---------------------------------------------------------------------------
# The Tcl 9 extensions in _build/ext/: the sqlite3 package (SQLCipher over
# tacky-crypto), core, crypto, omemo, olm, otr and mtproto, the
# fault shim their fault suites run under, and the load check
# (another-tacky). Each extension's own suite sits beside the rules it
# tests.

# Tcl extensions of our own (ROBOTS.md's "Where things are" and "The shape"
# for where each lives since 2026-09-29), all stubs-linked:
#   ext/<name>        the bindings of this repository's own components --
#                     core (the package tacky::core, the keyring's commands
#                     with it) over the FFI, and omemo over the
#                     ratchet's, olm over tacky-olm's, otr over
#                     tacky-otr's and mtproto over tacky-mtproto's, on the
#                     shared header layer in ext/common.h;
#                     ext/core/tests also holds the sqlite3 package's suites;
#   ext/crypto   the `tacky::crypto` package over tacky-crypto;
#   sqlite3           the `sqlite3` Tcl package itself, with no directory
#                     under ext/ (its suites are in ext/core/tests): SQLCipher's
#                     amalgamation and tclsqlite.c from the pinned tarball,
#                     with our tacky-crypto provider (## sqlite3 below);
#   ext/media    tacky::media::rtc, the binding of tacky-media's C
#                     ABI (tacky_media.h), for either backend (`media`), and
#                     tacky::media::view, the Tk viewer of a frame stream
#                     (datachannel's).

EXT_SRC         := $(TACKY_DIR)/ext
EXT_COMMON_H    := $(EXT_SRC)/common.h

EXT_DIR         := $(TACKY_DIR)/_build/ext
# A library a running process has mapped is replaced by rename, never
# rewritten in place: `cp -f` and a linker's `-o` truncate the inode, the
# kernel then drops every mapping's pages of it (copy-on-write ones
# included), and the process's next call through a relocated slot jumps to
# the file's unrelocated address -- the tclsh segfaults at tiny addresses
# of 2026-10-19..22, each from a second build (another rig's tree, another
# lane, another session) in a checkout whose tests were running. So every
# .so and archive below is written as $@.new and moved over $@: the old
# inode lives on for whoever mapped it, and a load sees one file or the
# other, never a truncated one.

TCLEXT_CFLAGS := -std=c11 $(HARDEN_O2) -fPIC -fvisibility=hidden -DUSE_TCL_STUBS \
                 -I$(TCL9_INCLUDE) -Wall -Wextra -Werror

# SQLCipher (`sqlite3`), pinned the way LibreSSL is: the release tarball by
# version and checksum, fetched into SQLCIPHER_BUILD when missing (the
# superproject's tools/flatpak-sources.py stages it for the offline builds).
# It is the whole SQLite tree as SQLCipher forks it, so src/tclsqlite.c is in
# it and `make sqlite3.c` (a tclsh generates it: TCLSH9) produces the
# amalgamation with the codec. 4.20.0 is the release
# tacky-crypto/sqlcipher/sqlcipher_tacky.c was read against (re-read at the
# bump from 4.14.0: the provider table and its constants are unchanged) -- its
# provider table is that release's crypto.h -- and the amalgamation rule refuses another. The
# variables are named up here for the same reason LibreSSL's are: the
# Makefile's static rules list the amalgamation as a prerequisite.
SQLCIPHER_VER    := 4.20.0
SQLCIPHER_SHA256 := 38705f51b61ac0636a5fd064f9a77fafabc7227b2aa2513f1b14c8bb1102affc
SQLCIPHER_URL    := https://github.com/sqlcipher/sqlcipher/archive/refs/tags/v$(SQLCIPHER_VER).tar.gz
SQLCIPHER_BUILD  ?= $(TACKY_DIR)/_build/sqlcipher
override SQLCIPHER_BUILD := $(abspath $(SQLCIPHER_BUILD))
SQLCIPHER_TAR    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER).tar.gz
SQLCIPHER_SRC    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER)
SQLCIPHER_AMALG  := $(SQLCIPHER_SRC)/sqlite3.c
SQLCIPHER_TCLSRC := $(SQLCIPHER_SRC)/src/tclsqlite.c
SQLITE3_PROVIDER := $(TACKY_CRYPTO_DIR)/sqlcipher/sqlcipher_tacky.c
# What the amalgamation, tclsqlite.c and the provider are compiled with, in
# every build of the package (the shared object here, the static archives in
# the Makefile, native and cross); the wasm worker compiles the same two
# files without the codec and the provider (platforms/wasm.mk).
#   SQLITE_HAS_CODEC, TEMP_STORE=2, THREADSAFE=1, EXTRA_INIT/EXTRA_SHUTDOWN:
#     what SQLCipher 4.20 #errors without.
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

.PHONY: sqlite3 sqlcipher-sources core crypto omemo olm otr mtproto livekit openpgp libtacky \
        test-sqlite3 test-core test-crypto test-omemo test-olm test-otr test-mtproto test-livekit test-openpgp

## sqlite3: the `sqlite3` Tcl package, SQLCipher over tacky-crypto -> _build/ext/sqlite3/
##   Tcl owns SQLite (the user's ruling, 2026-09-29): the
##   SQLCipher amalgamation and its tclsqlite.c from the pinned tarball,
##   compiled with SQLCIPHER_CFLAGS and our provider
##   tacky-crypto/sqlcipher/sqlcipher_tacky.c against tacky_crypto.h, into one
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
	    echo "sqlcipher: $@ is not SQLCipher $(SQLCIPHER_VER); tacky-crypto/sqlcipher/sqlcipher_tacky.c is written against that release's crypto.h"; \
	    rm -f $@; exit 1; }

SQLITE3_TCL9_OBJ := $(SQLCIPHER_BUILD)/tcl9
# -std=c11 -O2 -fPIC and the Tcl stubs as TCLEXT_CFLAGS, without its
# -Wall -Wextra -Werror (the amalgamation is not ours to make warning-free)
# and without -fvisibility=hidden for tclsqlite.c, whose Sqlite3_Init is
# declared with Tcl's EXTERN (plain `extern` for a stubs build) and has to
# stay exported; the amalgamation and the provider are hidden, and the
# linker hides everything from the archives (--exclude-libs), so the .so
# exports the package's entry points and nothing of tacky-crypto.
SQLITE3_CFLAGS := -std=c11 $(HARDEN_O2) -fPIC -DUSE_TCL_STUBS -I$(TCL9_INCLUDE) -I$(SQLCIPHER_SRC) \
                  -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS)

$(EXT_DIR)/sqlite3/sqlite3.so: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(TACKY_CRYPTO_A)
	mkdir -p $(EXT_DIR)/sqlite3 $(SQLITE3_TCL9_OBJ)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -c -o $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_CFLAGS) -c -o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -Wall -Wextra -Werror -c -o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	$(CC) -shared -o $@.new $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o \
	    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL && mv -f $@.new $@
	printf 'package ifneeded sqlite3 %s [list load [file join $$dir sqlite3[info sharedlibextension]] Sqlite3]\n' \
	    "$$(sed -n 's/^#define SQLITE_VERSION *"\([^"]*\)".*/\1/p' $(SQLCIPHER_AMALG))" \
	    > $(EXT_DIR)/sqlite3/pkgIndex.tcl

## core: the `tackycore` Tcl 9 extension, the binding of tacky-core -> _build/ext/core/
##   One shared object, one package `tacky::core` from its one Init
##   (ext/core/): the stream core's connections (`tacky::core::stream`,
##   over tacky_core.h, the elements crossing as the C view view.c reads
##   and builds, the events delivered on the Tcl event loop); the XML
##   fragments (tacky::core::xml::parse / write: the XML a stanza carries,
##   over tacky_xml_*); a TCP connect handed over as a Tcl socket
##   (tacky::core::net::socket::connect / cancel, net.c, over tacky_net_socket_*:
##   the stream core's resolve and RFC 8305 dial; not in the browser build);
##   TLS as a Tcl stacked channel
##   (tacky::core::net::tls::import/socket/handshake/status, ROBOTS.md's HTTP;
##   tacky::core::tls until 2026-10-07) over
##   the sans-io rustls object, the transport of tacky/http's https with the
##   XMPP connection's roots. The XML and TLS halves were extensions of their
##   own until 2026-10-07, then the packages tackyxml and tackytls beside
##   tackycore until the rename that day. The keyring (keyring.c:
##   tacky::core::keyring::native::<method>, one command per call of the
##   typed tacky_keyring_* ABI, tacky-keyring/README.md -- one JSON call, `call`
##   over tacky_keyring_call, until 2026-10-08 -- and the profile lock,
##   lock_profile and unlock_profile) was the extension
##   tacky::keyring::native, tackykeyring.so in _build/ext/keyring/, until the
##   core/net regrouping later that day; it provides no package of its own.
##   The C ABI (tacky_stream_*, tacky_xml_*, tacky_net_socket_*, tacky_net_tls_*, tacky_keyring_*)
##   is the shared Rust library libtacky_core.so beside tackycore.so
##   (RUNPATH $ORIGIN), headers tacky-core/include/tacky_core.h and
##   tacky_ffi.h.
##
##   The binding links the cdylib cargo already emits, not the .a: when the
##   keyring was an extension of its own, statically linking the .a into
##   each .so gave the process two copies of the Rust library, and a handle
##   boxed by one was read through the other's layout (a segfault the first
##   time a session took -store). One .so keeps it so for whatever else ever
##   links the crate; the bundled libtacky.a build merges the .a once and has
##   no such split.
TACKYCORE_SRCS := $(addprefix $(EXT_SRC)/core/,core.c xml.c json.c keyring.c net.c tls.c ws.c view.c)
TACKYCORE_HDRS := $(addprefix $(EXT_SRC)/core/,core.h view.h keyring.h)
core: $(EXT_DIR)/core/tackycore.so

$(EXT_DIR)/core/libtacky_core.so: $(RUST_FFI_SO) $(CARGO_PROFILE_STAMP)
	mkdir -p $(EXT_DIR)/core
	cp -f $< $@.new && mv -f $@.new $@

# The C ABI header the binding includes is checked in and not a prerequisite
# of the Rust here: naming it would run `headers` (cbindgen, which the build
# images lack) whenever a .rs file is newer, and `check-headers` is the guard
# that it matches the Rust.
$(EXT_DIR)/core/tackycore.so: $(TACKYCORE_SRCS) $(TACKYCORE_HDRS) \
                                   $(FFI_DIR)/include/tacky_core.h $(FFI_DIR)/include/tacky_ffi.h $(EXT_COMMON_H) \
                                   $(EXT_DIR)/core/libtacky_core.so
	mkdir -p $(EXT_DIR)/core
	$(CC) $(TCLEXT_CFLAGS) -shared -o $@.new $(TACKYCORE_SRCS) \
	    -L$(EXT_DIR)/core -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN' && mv -f $@.new $@
	printf 'package ifneeded tacky::core 0.1 [list load [file join $$dir tackycore[info sharedlibextension]] Tackycore]\n' \
	    > $(EXT_DIR)/core/pkgIndex.tcl

## crypto: the `tacky::crypto` Tcl 9 package over tacky-crypto -> _build/ext/crypto/
##   ext/crypto/crypto.c: the push envelope's X25519/HKDF-SHA256/
##   AES-256-GCM, the boxes, AEAD, random bytes, XEP-0158's hashcash, digests,
##   HMAC, PBKDF2 and a constant-time comparison, bytes in and bytes out, with
##   libtacky_crypto.a linked in and its symbols hidden, so the .so depends
##   only on the Tcl stubs and the C runtime (libgcc_s for Rust's unwinder).
##   Named `tackycrypto` until 2026-10-07 (ext/tackycrypto over LibreSSL;
##   `axcrypto` over the FFI's Rust crypto until 2026-09-29): push.tcl,
##   register.tcl, keypair.tcl, mute.tcl and file.tcl require it. One object, linked
##   twice: here, and with tests/crypto_faults.c for the fault suite
##   (TACKYCRYPTO_FAULTS), so a coverage build counts both runs in one place.
crypto: $(EXT_DIR)/crypto/tackycrypto.so

TACKYCRYPTO_OBJ := $(EXT_DIR)/crypto/tackycrypto.o
# $(1) the .so, $(2) what it links besides the object and tacky-crypto.
tackycrypto-link = $(CC) $(TCLEXT_CFLAGS) -shared -o $(1).new $(TACKYCRYPTO_OBJ) $(2) \
    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL && mv -f $(1).new $(1) && \
    printf 'package ifneeded tacky::crypto 0.2 [list load [file join $$dir tackycrypto[info sharedlibextension]] Tackycrypto]\n' \
        > $(dir $(1))pkgIndex.tcl

$(TACKYCRYPTO_OBJ): $(EXT_SRC)/crypto/crypto.c $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(EXT_COMMON_H)
	mkdir -p $(@D)
	$(CC) $(TCLEXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $@ $<

$(EXT_DIR)/crypto/tackycrypto.so: $(TACKYCRYPTO_OBJ) $(TACKY_CRYPTO_A)
	$(call tackycrypto-link,$@,)

## omemo: the `tackyomemo` Tcl 9 extension over tacky-omemo -> _build/ext/omemo/
##   One command per function of the ratchet's C ABI (ext/omemo/README.md);
##   OMEMO above the ratchet is tacky/xmpp/encryption/omemo/omemo.tcl. The crate is linked
##   in statically: no handle crosses to another extension, so the reason the
##   others share libtacky_core.so does not apply.
omemo: $(EXT_DIR)/omemo/tackyomemo.so

# The version script exports the init and the ABI and hides the crate's
# Rust runtime. The ABI stays exported, and called through the PLT, so the
# fault shim preloaded under test-omemo answers it; the soname is how
# the shim finds the real functions in an object Tcl loaded RTLD_LOCAL.
$(EXT_DIR)/omemo/tackyomemo.so: $(EXT_SRC)/omemo/omemo.c $(TACKY_OMEMO_DIR)/include/tacky_omemo.h $(EXT_COMMON_H) $(TACKY_OMEMO_A)
	mkdir -p $(EXT_DIR)/omemo
	printf '{ global: Tackyomemo_Init; tacky_omemo_*; local: *; };\n' > $(EXT_DIR)/omemo/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_OMEMO_DIR)/include -o $@.new $(EXT_SRC)/omemo/omemo.c \
	    $(TACKY_OMEMO_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackyomemo.so -Wl,--version-script,$(EXT_DIR)/omemo/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::omemo 0.2 [list load [file join $$dir tackyomemo[info sharedlibextension]] Tackyomemo]\n' \
	    > $(EXT_DIR)/omemo/pkgIndex.tcl

## olm: the `tackyolm` Tcl 9 extension over tacky-olm -> _build/ext/olm/
##   One command per function of tacky-olm's C ABI (ext/olm/README.md): Olm
##   and Megolm for the Matrix chats; Matrix above the ratchets is
##   tacky/xmpp/encryption/olm/olm-protocol.tcl's. Linked statically like omemo, its ABI exported
##   for the fault shim (test-olm) by the soname.
olm: $(EXT_DIR)/olm/tackyolm.so

## openpgp: the `tackyopenpgp` Tcl 9 extension over tacky-openpgp -> _build/ext/openpgp/
##   OpenPGP over rPGP (ext/openpgp/README.md), the package tacky::openpgp;
##   the protocol above it is tacky/xmpp/encryption/openpgp/openpgp.tcl's.
##   With Delta Chat (PROTO_CHATMAIL) also _build/ext/chatmail/pkgIndex.tcl:
##   the package tacky::chatmail, by which a program over the shared
##   extensions knows the build has it (tacky/core/build.tcl).
openpgp: $(EXT_DIR)/openpgp/tackyopenpgp.so $(if $(PROTO_CHATMAIL),$(EXT_DIR)/chatmail/pkgIndex.tcl)

$(EXT_DIR)/olm/tackyolm.so: $(EXT_SRC)/olm/olm.c $(TACKY_OLM_DIR)/include/tacky_olm.h $(EXT_COMMON_H) $(TACKY_OLM_A)
	mkdir -p $(EXT_DIR)/olm
	printf '{ global: Tackyolm_Init; tacky_olm_*; local: *; };\n' > $(EXT_DIR)/olm/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_OLM_DIR)/include -o $@.new $(EXT_SRC)/olm/olm.c \
	    $(TACKY_OLM_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackyolm.so -Wl,--version-script,$(EXT_DIR)/olm/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::olm 0.1 [list load [file join $$dir tackyolm[info sharedlibextension]] Tackyolm]\n' \
	    > $(EXT_DIR)/olm/pkgIndex.tcl

$(EXT_DIR)/openpgp/tackyopenpgp.so: $(EXT_SRC)/openpgp/openpgp.c $(TACKY_OPENPGP_DIR)/include/tacky_openpgp.h $(EXT_COMMON_H) $(TACKY_OPENPGP_A)
	mkdir -p $(EXT_DIR)/openpgp
	printf '{ global: Tackyopenpgp_Init; tacky_openpgp_*; local: *; };\n' > $(EXT_DIR)/openpgp/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_OPENPGP_DIR)/include -o $@.new $(EXT_SRC)/openpgp/openpgp.c \
	    $(TACKY_OPENPGP_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackyopenpgp.so -Wl,--version-script,$(EXT_DIR)/openpgp/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::openpgp 0.1 [list load [file join $$dir tackyopenpgp[info sharedlibextension]] Tackyopenpgp]\n' \
	    > $(EXT_DIR)/openpgp/pkgIndex.tcl

$(EXT_DIR)/chatmail/pkgIndex.tcl: $(EXT_DIR)/openpgp/tackyopenpgp.so
	mkdir -p $(EXT_DIR)/chatmail
	printf 'package ifneeded tacky::chatmail 0.1 {package require tacky::openpgp; package provide tacky::chatmail 0.1}\n' \
	    > $@

## otr: the `tackyotr` Tcl 9 extension over tacky-otr -> _build/ext/otr/
##   OTR version 3's cryptography (ext/otr/README.md), the commands
##   tacky::crypto::otr::* were until 1.3; the protocol above it is
##   tacky/xmpp/encryption/otr/otr-protocol.tcl's. Linked statically like olm, its ABI exported for
##   the fault shim (test-otr) by the soname.
otr: $(EXT_DIR)/otr/tackyotr.so

$(EXT_DIR)/otr/tackyotr.so: $(EXT_SRC)/otr/otr.c $(TACKY_OTR_DIR)/include/tacky_otr.h $(EXT_COMMON_H) $(TACKY_OTR_A)
	mkdir -p $(EXT_DIR)/otr
	printf '{ global: Tackyotr_Init; tacky_otr_*; local: *; };\n' > $(EXT_DIR)/otr/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_OTR_DIR)/include -o $@.new $(EXT_SRC)/otr/otr.c \
	    $(TACKY_OTR_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackyotr.so -Wl,--version-script,$(EXT_DIR)/otr/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::otr 0.1 [list load [file join $$dir tackyotr[info sharedlibextension]] Tackyotr]\n' \
	    > $(EXT_DIR)/otr/pkgIndex.tcl

## mtproto: the `tackymtproto` Tcl 9 extension over tacky-mtproto -> _build/ext/mtproto/
##   MTProto 2.0's end-to-end encryption (ext/mtproto/README.md), the
##   commands tacky::crypto::mtproto::* were until 1.3; the protocol above it
##   is tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl's. Linked statically like olm, its ABI
##   exported for the fault shim (test-mtproto) by the soname.
mtproto: $(EXT_DIR)/mtproto/tackymtproto.so

$(EXT_DIR)/mtproto/tackymtproto.so: $(EXT_SRC)/mtproto/mtproto.c $(TACKY_MTPROTO_DIR)/include/tacky_mtproto.h $(EXT_COMMON_H) $(TACKY_MTPROTO_A)
	mkdir -p $(EXT_DIR)/mtproto
	printf '{ global: Tackymtproto_Init; tacky_mtproto_*; local: *; };\n' > $(EXT_DIR)/mtproto/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_MTPROTO_DIR)/include -o $@.new $(EXT_SRC)/mtproto/mtproto.c \
	    $(TACKY_MTPROTO_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackymtproto.so -Wl,--version-script,$(EXT_DIR)/mtproto/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::mtproto 0.1 [list load [file join $$dir tackymtproto[info sharedlibextension]] Tackymtproto]\n' \
	    > $(EXT_DIR)/mtproto/pkgIndex.tcl

## livekit: the `tackylivekit` Tcl 9 extension over tacky-livekit -> _build/ext/livekit/
##   The LiveKit client (ext/livekit/README.md): LiveKit's signalling state
##   machine, the frame cryptor and the key policy; the calls above them are
##   tacky/xmpp's (matrixrtc.tcl, muxvoice.tcl). Linked statically like
##   olm, its ABI exported for the fault shim (test-livekit) by the soname.
##   With MatrixRTC (PROTO_MATRIXRTC) also _build/ext/matrixrtc/pkgIndex.tcl:
##   the package tacky::matrixrtc, the same library's commands again
##   (tacky::livekit's internal Matrixrtc; Tcl loads one file under one
##   prefix per interpreter); MatrixRTC has no binding of its own since 1.3.0.
livekit: $(EXT_DIR)/livekit/tackylivekit.so $(if $(PROTO_MATRIXRTC),$(EXT_DIR)/matrixrtc/pkgIndex.tcl)

$(EXT_DIR)/livekit/tackylivekit.so: $(EXT_SRC)/livekit/livekit.c $(TACKY_LIVEKIT_DIR)/include/tacky_livekit.h $(EXT_COMMON_H) $(TACKY_LIVEKIT_A)
	mkdir -p $(EXT_DIR)/livekit
	printf '{ global: Tackylivekit_Init; Tackymatrixrtc_Init; tacky_livekit_*; local: *; };\n' > $(EXT_DIR)/livekit/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_LIVEKIT_DIR)/include -o $@.new $(EXT_SRC)/livekit/livekit.c \
	    $(TACKY_LIVEKIT_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackylivekit.so -Wl,--version-script,$(EXT_DIR)/livekit/exports.map && mv -f $@.new $@
	printf 'package ifneeded tacky::livekit 0.1 [list load [file join $$dir tackylivekit[info sharedlibextension]] Tackylivekit]\n' \
	    > $(EXT_DIR)/livekit/pkgIndex.tcl

$(EXT_DIR)/matrixrtc/pkgIndex.tcl: $(EXT_DIR)/livekit/tackylivekit.so
	mkdir -p $(EXT_DIR)/matrixrtc
	printf 'package ifneeded tacky::matrixrtc 0.1 {package require tacky::livekit 0.1; ::tacky::livekit::Matrixrtc}\n' \
	    > $@

## libtacky: Tcl library -- verify every package loads
##   Needs the sqlite3, core and omemo extensions: backend requires them at load time.
# The extensions deps.mk builds, by name: the load check puts these on
# auto_path and nothing else, so a directory a removed extension left in
# _build/ext/ (tackystorage, tclwuffs, the C tackyhttp: the 2026-09-29 review,
# L2) cannot answer a `package require` here that libtacky.a would fail.
# Its script is written in EXT_DIR: the gate's lanes share the source tree, and
# two of them wrote one file over the other's there.
EXT_NAMES := sqlite3 core crypto $(PROTO_EXTS) $(if $(MEDIA_DATACHANNEL)$(MEDIA_WEBRTC),media)

another-tacky: rust sqlite3 core crypto $(PROTO_EXTS) prune-off-exts
	@printf 'lappend auto_path [file normalize %s/tacky]\n' \
	    "$(TACKY_DIR)" > $(EXT_DIR)/.tacky-load.tcl
	@printf 'foreach e {$(EXT_NAMES)} { if {[file isdirectory [file join %s $$e]]} { lappend auto_path [file normalize [file join %s $$e]] } }\n' \
	    "$(EXT_DIR)" "$(EXT_DIR)" >> $(EXT_DIR)/.tacky-load.tcl
	@printf 'set bad 0\n' >> $(EXT_DIR)/.tacky-load.tcl
	@printf 'foreach p {tacky::xmpp tacky::xmpp::client tacky::core::wire} {\n' >> $(EXT_DIR)/.tacky-load.tcl
	@printf '  if {[catch {package require $$p} e]} { puts "FAIL $$p: $$e"; incr bad } \\\n' >> $(EXT_DIR)/.tacky-load.tcl
	@printf '  else { puts "ok   $$p" }\n}\n' >> $(EXT_DIR)/.tacky-load.tcl
	@printf 'exit $$bad\n' >> $(EXT_DIR)/.tacky-load.tcl
	@$(TCLSH9) $(EXT_DIR)/.tacky-load.tcl; rc=$$?; rm -f $(EXT_DIR)/.tacky-load.tcl; exit $$rc

## fault-shim: tests/c/fault_shim.c -> $(FAULT_SHIM), the library
##   the extensions' fault suites (ext/<name>/tests/test_<name>_faults.tcl)
##   run under (LD_PRELOAD): it answers an FFI call, or flock, that
##   ::env(TACKY_FAULT) names with the code given there, so a suite reaches
##   the binding's answer to a panic below it, a code it does not know, a
##   failed allocation or lock. Built for the tests only; nothing ships it.
FAULT_SHIM ?= $(TACKY_DIR)/_build/fault/libtackyfault.so
FAULT_RUN   = LD_PRELOAD=$(abspath $(FAULT_SHIM)) $(TCLSH9)
fault-shim: $(FAULT_SHIM)
$(FAULT_SHIM): $(TACKY_DIR)/tests/c/fault_shim.c $(FFI_DIR)/include/tacky_core.h $(FFI_DIR)/include/tacky_ffi.h $(TACKY_OMEMO_DIR)/include/tacky_omemo.h \
               $(TACKY_OLM_DIR)/include/tacky_olm.h $(TACKY_OTR_DIR)/include/tacky_otr.h \
               $(TACKY_MTPROTO_DIR)/include/tacky_mtproto.h \
               $(TACKY_LIVEKIT_DIR)/include/tacky_livekit.h
	mkdir -p $(dir $@)
	$(CC) -std=c11 -O2 -fPIC -shared -Wall -Wextra -Werror -o $@.new $< -ldl && mv -f $@.new $@

## test-sqlite3: the sqlite3 package under the machine's tclsh
##   (its suites live in ext/core/tests since 2026-10-07: test_sqlite3.tcl,
##   test_sqlite3_provider.c, fixtures/; the package is still built into
##   _build/ext/sqlite3/ by `sqlite3`): it loads and reports SQLCipher's version, a raw
##   key writes a file the wrong key and no key cannot read ("file is not a
##   database") and the right key reads back, PRAGMA rekey, WAL, FTS5,
##   DQS off, the provider's name; SQLCipher's reference databases of every
##   major format (the tarball's sqlcipher-resources/) and two files the
##   LibreSSL provider wrote (fixtures/) as known answers, the
##   three digests and page sizes. Then test_sqlite3_provider.c: the provider's table
##   called directly, against the RFC and NIST vectors and the inputs
##   SQLCipher never passes.
test-sqlite3: sqlite3
	$(TCLSH9) $(EXT_SRC)/core/tests/test_sqlite3.tcl $(abspath $(EXT_DIR)/sqlite3) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o,$(SQLITE3_TCL9_OBJ)/test_sqlite3_provider,)
	$(SQLITE3_TCL9_OBJ)/test_sqlite3_provider

# $(1) the provider's object, $(2) the test binary, $(3) extra flags (coverage.mk:
# --coverage). The amalgamation's object brings sqlcipher_log. The
# tacky-crypto calls whose status the provider checks are wrapped, so the
# test can make one fail (test_sqlite3_provider.c's fail_next); a wrapper passes
# every other call to the real function.
SQLITE3_PROVIDER_WRAP := $(foreach f,random hmac_new hmac_finish pbkdf2 aes_encrypt aes_decrypt,-Wl,--wrap=tacky_crypto_$(f))
define sqlite3-provider-test
$(CC) -std=c11 -O0 -g -Wall -Wextra -Werror $(3) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include \
    -o $(2) $(EXT_SRC)/core/tests/test_sqlite3_provider.c $(1) $(SQLITE3_TCL9_OBJ)/sqlite3.o \
    $(TACKY_CRYPTO_LIBS) $(SQLITE3_PROVIDER_WRAP)
endef

## test-core: the binding of tacky-core and the sessions and the store on
##   it. Its suites, each followed by its fault suite under the fault shim
##   (the codes no input makes the FFI answer), all in ext/core/tests:
##   the XML boundary both ways (test_xml.tcl); JSON read and written
##   (test_json.tcl); the keyring (test_keyring.tcl: the binding's commands
##   and the typed Tcl layer over them, the keyring file through every
##   secret kind, the autolock policy, the primitives, the profile lock; its
##   fault half a panic, an unknown code, an OK with no buffer and a refused
##   flock --
##   test-keyring's until 2026-10-07); the TLS channel against
##   tls-test-server (test_tls.tcl: the commands, handshakes blocking
##   and not, verification failures as channel errors, truncation against
##   close_notify, the http package over tacky::core::net::tls::socket, a channel below
##   that stalls, takes part, fails or is a pipe); the connect (test_net.tcl:
##   its arguments, a loopback listener by IPv4, IPv6 and localhost, a
##   refused port, a timeout, cancel, the channel carrying a line and TLS
##   stacked on it against tls-test-server; under the shim, a connect that
##   cannot start and a poll that fails); the stream commands
##   (test_stream.tcl: the handle table, connect's config, a
##   connection's events and their shapes, the element view both ways and
##   its refusals, delivery on the Tcl event loop in batches with the
##   loop's timers served, destroy with events queued, `now`, against a
##   Tcl socket server for `tls none` and the stream core's relay
##   ($(STREAM_RELAY)) for TLS and WebSocket; under the shim, a stream that cannot be
##   made and connect's codes no config produces); the WebSocket client
##   (test_ws.tcl: connect's arguments, text and binary both ways, pings,
##   close codes, a dropped connection, a message past 1 MiB, wss under
##   the server's anchor, a SOCKS5 proxy, a refused Upgrade, against
##   $(WS_TEST_SERVER)). Then Tacky's
##   (tests/tcl/test_session.tcl over tests/client/fakepeer.tcl): a session as
##   connection.tcl drives it -- SCRAM, bind, SM, acks, drop and resume,
##   backoff, bare mode, suspend, CSI, interpreter teardown. No network.
##   Then the store's suites, which test-keyring ran until 2026-10-07:
##   test_storage_package.tcl the typed Tcl API over sqlite3, test_boot.tcl
##   boots the backend itself (accounts, settings, surviving a restart),
##   test_profile_lock.tcl holds one profile against a second process, and
##   test_driver.tcl drives the whole stack through the in-process driver
##   (tests/driver).
# tackycore-suite: $(call tackycore-suite,DIR) runs the binding's
# suites and their fault halves against the core built in DIR;
# deps.mk's coverage-c calls it a second time, against the instrumented
# tree, so the two never drift apart.
define tackycore-suite
	$(TCLSH9) $(EXT_SRC)/core/tests/test_xml.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_xml_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_json.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_json_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_keyring.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_keyring_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_tls.tcl $(1) $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_tls_faults.tcl $(1) $(TLS_TEST_SERVER)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_net.tcl $(1) $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_net_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_stream.tcl $(1) $(STREAM_RELAY)
	$(FAULT_RUN) $(EXT_SRC)/core/tests/test_stream_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/core/tests/test_ws.tcl $(1) $(WS_TEST_SERVER)
endef

test-core: core sqlite3 $(filter omemo,$(PROTO_EXTS)) tls-test-server stream-relay ws-test-server $(FAULT_SHIM)
	$(call tackycore-suite,$(abspath $(EXT_DIR)/core))
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_session.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_storage_package.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_boot.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_profile_lock.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_driver.tcl

## test-omemo: the ratchet's extension (ext/omemo/tests): every
##   command and every refusal, Alice and Bob from a bundle through accept,
##   replies, a heartbeat, both stores and sessions put away and restored,
##   through the Tcl commands alone; then, under the fault shim, the codes no
##   input makes the ratchet say (RANDOM, NULL, LENGTH, one it does not know).
# tackyomemo-suite: $(call tackyomemo-suite,DIR) runs the ratchet's own
# suite and its fault half against the omemo built in DIR; deps.mk's
# coverage-c calls it a second time, against the instrumented tree, so the
# two never drift apart.
define tackyomemo-suite
	$(TCLSH9) $(EXT_SRC)/omemo/tests/test_omemo.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/omemo/tests/test_omemo_faults.tcl $(1)
endef

test-omemo: omemo $(FAULT_SHIM)
	$(call tackyomemo-suite,$(abspath $(EXT_DIR)/omemo))

## test-olm: Olm and Megolm's extension (ext/olm/tests): every command and
##   every refusal, an Olm conversation both ways, a Megolm session shared,
##   exported and imported, a SAS between two handles, the cross-signing
##   keypairs, every handle put away and restored, libolm's vectors
##   (tests/client/fixtures/matrix) through the Tcl commands alone; then,
##   under the fault shim, the statuses no input makes the ABI give.
# tackyolm-suite: $(call tackyolm-suite,DIR), as tackyomemo-suite.
define tackyolm-suite
	$(TCLSH9) $(EXT_SRC)/olm/tests/test_olm.tcl $(1) $(abspath $(TACKY_DIR)/tests/client/fixtures/matrix)
	$(FAULT_RUN) $(EXT_SRC)/olm/tests/test_olm_faults.tcl $(1)
endef

test-olm: olm $(FAULT_SHIM)
	$(call tackyolm-suite,$(abspath $(EXT_DIR)/olm))

## test-openpgp: OpenPGP's extension (ext/openpgp/tests): every subcommand of
##   tacky::openpgp and every error it raises.
define tackyopenpgp-suite
	$(TCLSH9) $(EXT_SRC)/openpgp/tests/test_openpgp.tcl $(1)
endef

test-openpgp: openpgp
	$(call tackyopenpgp-suite,$(abspath $(EXT_DIR)/openpgp))

## test-otr: OTR's extension (ext/otr/tests): an AKE between two handles,
##   data both ways, SMP with one secret and with two, every refusal, every
##   handle freed, through the Tcl commands alone; then, under the fault
##   shim, a panic caught below (INTERNAL) and no randomness, said so.
# tackyotr-suite: $(call tackyotr-suite,DIR), as tackyomemo-suite.
define tackyotr-suite
	$(TCLSH9) $(EXT_SRC)/otr/tests/test_otr.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/otr/tests/test_otr_faults.tcl $(1)
endef

test-otr: otr $(FAULT_SHIM)
	$(call tackyotr-suite,$(abspath $(EXT_DIR)/otr))

## test-mtproto: MTProto's extension (ext/mtproto/tests): the D-H checks,
##   the agreement, fingerprints, sealing and opening, IGE in pieces against
##   a second implementation's vectors (tests/client/fixtures/mtproto), every
##   refusal; then, under the fault shim, a panic caught below as INTERNAL,
##   never a key mismatch or a bad group.
# tackymtproto-suite: $(call tackymtproto-suite,DIR), as tackyomemo-suite.
define tackymtproto-suite
	$(TCLSH9) $(EXT_SRC)/mtproto/tests/test_mtproto.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/mtproto/tests/test_mtproto_faults.tcl $(1)
endef

test-mtproto: mtproto $(FAULT_SHIM)
	$(call tackymtproto-suite,$(abspath $(EXT_DIR)/mtproto))

## test-livekit: the LiveKit client's extension (ext/livekit/tests): every
##   command and refusal, a LiveKit join against a scripted server, a call's
##   keys from the policy into two cryptors and frames between them, LiveKit's
##   own frame vectors (tacky-livekit/tests/vectors) through the commands, the
##   tacky::matrixrtc prefix over the same library; then,
##   under the fault shim, the statuses no input makes the ABI give.
define tackylivekit-suite
	$(TCLSH9) $(EXT_SRC)/livekit/tests/test_livekit.tcl $(1) $(abspath $(TACKY_LIVEKIT_DIR)/tests/vectors)
	$(FAULT_RUN) $(EXT_SRC)/livekit/tests/test_livekit_faults.tcl $(1)
endef

test-livekit: livekit $(FAULT_SHIM)
	$(call tackylivekit-suite,$(abspath $(EXT_DIR)/livekit))

## test-crypto: the tacky::crypto package (ext/crypto/tests): keypair
##   shape, a fixed real-envelope vector decrypts, and the failure paths
##   (short/wrong-version envelope, wrong key, tampered ciphertext/tag) all
##   fail closed with the right -errorcode; the hashcash against tcllib's
##   SHA-256; HMAC and PBKDF2 against RFC 4231, 2202 and 6070; `equal`. Then
##   tacky-crypto failing (no entropy, a key derivation, GCM, a digest in one
##   call or streamed, HMAC, PBKDF2) under the fault link: the same object with tests/crypto_faults.c
##   and the calls it wraps, in TACKYCRYPTO_FAULTS, which no auto_path
##   reaches (its index provides tacky::crypto too).
TACKYCRYPTO_FAULTS ?= $(TACKY_DIR)/_build/fault/crypto
TACKYCRYPTO_FAULT_WRAP := $(foreach f,random hkdf_sha256 aes_gcm_seal aes_gcm_open aes_encrypt aes_decrypt digest digest_new digest_copy digest_finish hmac pbkdf2,-Wl,--wrap=tacky_crypto_$(f))
test-crypto: crypto
	$(TCLSH9) $(EXT_SRC)/crypto/tests/test_crypto.tcl $(abspath $(EXT_DIR)/crypto)
	mkdir -p $(TACKYCRYPTO_FAULTS)
	$(call tackycrypto-link,$(TACKYCRYPTO_FAULTS)/tackycrypto.so,-I$(TACKY_CRYPTO_DIR)/include \
	    $(EXT_SRC)/crypto/tests/crypto_faults.c $(TACKYCRYPTO_FAULT_WRAP))
	$(TCLSH9) $(EXT_SRC)/crypto/tests/test_crypto_faults.tcl $(abspath $(TACKYCRYPTO_FAULTS))

## test-otr-interop: the OTR v3 engine (tacky/xmpp/encryption/otr/otr-protocol.tcl over tacky::otr)
##   against independent implementations, tests/otr-interop/interop.py: libotr
##   4.1.1 (C, the reference; libotr_peer.c, built here) and AG Projects'
##   python3-otr 2.1 (pure Python) through the AKE from either side,
##   fingerprints and the ssid, data both ways, a re-key across many messages,
##   fragments both ways, SMP from either side with and without a question,
##   failing on a wrong secret, aborted, and the session ended from either
##   side; python-potr 1.0.2, which speaks OTR v2 only, for the refusal both
##   ways. Runs in the otr image, after `make crypto otr` in the build image:
##       docker/run.sh make crypto otr && docker/run.sh otr make test-otr-interop
##   Not part of the gate (its peers are not in the build image).
OTR_INTEROP_DIR := $(TACKY_DIR)/_build/otr-interop
.PHONY: test-otr-interop
test-otr-interop:
	mkdir -p $(OTR_INTEROP_DIR)
	$(CC) -O1 -g -Wall -Werror -o $(OTR_INTEROP_DIR)/libotr_peer $(TACKY_DIR)/tests/otr-interop/libotr_peer.c \
	    $$(pkg-config --cflags --libs libotr)
	python3 $(TACKY_DIR)/tests/otr-interop/interop.py --root $(abspath $(TACKY_DIR)) --peer libotr \
	    --cmd $(OTR_INTEROP_DIR)/libotr_peer
	python3 $(TACKY_DIR)/tests/otr-interop/interop.py --root $(abspath $(TACKY_DIR)) --peer pyotr \
	    --cmd 'python3 $(abspath $(TACKY_DIR))/tests/otr-interop/pyotr_peer.py'
	python3 $(TACKY_DIR)/tests/otr-interop/interop.py --root $(abspath $(TACKY_DIR)) --peer potr \
	    --cmd 'python3 $(abspath $(TACKY_DIR))/tests/otr-interop/potr_peer.py'

# ---------------------------------------------------------------------------
# The one native media backend MEDIA_BACKEND names (tacky-media's
# libtackymedia_webrtc or libtackymedia, under the one binding
# ext/media), and LibreSSL, which since tacky-crypto arrived is only
# libdatachannel's crypto library (TACKY_MEDIA_MAKE hands it the prefix).

# The media library: tacky-media, both implementations of its one
# header include/tacky_media.h with their own Makefile, which this file
# calls (TACKY_MEDIA_MAKE below; its README says what each goal does).
# libtackymedia's libdatachannel is the submodule
# tacky-media/third_party/libdatachannel, with submodules of its own:
# a datachannel build checks it out (tacky-media-checkout), a webrtc one
# needs none of it for `media`.
TACKY_MEDIA_DIR   := $(abspath $(TACKY_DIR)/tacky-media)
# (under TACKY_DIR, as git names it)
TACKY_MEDIA_LIBDC := tacky-media/third_party/libdatachannel
# Its build tree and its downloads (Opus and libvpx, fetched by checksum)
# under this tree's build root, as every other dependency's are, so a
# container run never meets a host one (docker/in-image.sh moves the tree
# under _build/linux; the tarballs stay shared). The libwebrtc prebuilt and
# its toolchain, 1.4 GB, go to WEBRTC_DIR/<release>, shared by the build
# trees of every image as the tarballs are.
TACKY_MEDIA_BUILD ?= $(TACKY_DIR)/_build/tacky-media
override TACKY_MEDIA_BUILD := $(abspath $(TACKY_MEDIA_BUILD))
TACKY_MEDIA_DL    ?= $(TACKY_DIR)/_build/dl
override TACKY_MEDIA_DL := $(abspath $(TACKY_MEDIA_DL))
WEBRTC_DIR        ?= $(TACKY_DIR)/_build/webrtc
override WEBRTC_DIR := $(abspath $(WEBRTC_DIR))

# The crypto library (`libressl`), named up here because rules above its
# section list it as a prerequisite, and make expands a prerequisite list
# where it reads it.
LIBRESSL_VER    := 4.4.1
LIBRESSL_SHA256 := 290cdf1b53c086255dc302f118b98602a444e9ae6d11e9bfdd8c9b1b60aa3a22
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

.PHONY: libressl test-media test-media-webrtc test-libressl

## media: the one media backend MEDIA_BACKEND names, under the one binding
##   ext/media in _build/ext/media -- webrtc: libtackymedia_webrtc.so
##   into dist/ (`webrtc` below); datachannel: libtackymedia beside the
##   binding (`tacky-media`); none: nothing. Never both, and nothing of the
##   other one is fetched or built.
.PHONY: media tacky-media tacky-media-checkout tacky-media-testnull webrtc
media: $(if $(MEDIA_DATACHANNEL),tacky-media) $(if $(MEDIA_WEBRTC),webrtc)

# tacky-media's make with what its interface takes (its README,
# "From libtacky"): its build tree and downloads, the LibreSSL prefix it
# builds libdatachannel's DTLS against, where the libwebrtc prebuilt is
# (WEBRTC_RELEASE is its own, read in that make), and the parallelism. A
# sub-make, so it builds here and never starts a container of its own.
TACKY_MEDIA_MAKE = $(MAKE) -C $(TACKY_MEDIA_DIR) BUILD_DIR=$(TACKY_MEDIA_BUILD) \
    DL_DIR=$(TACKY_MEDIA_DL) LIBRESSL_PREFIX=$(LIBRESSL_PREFIX) JOBS=$(JOBS) \
    'WEBRTC_PREBUILT=$(WEBRTC_DIR)/$$(WEBRTC_RELEASE)'
# What its `install` leaves (lib/libtackymedia.so*, lib/libdatachannel.so*,
# include/tacky_media.h), and its engine trees, whose rtc-mv archive carries
# the frame stream's reader the Tk viewer links and whose rtc-ma tree the
# null-backend implementation the suites load.
TACKY_MEDIA_STAGE      := $(TACKY_MEDIA_BUILD)/stage
TACKY_MEDIA_PREFIX     := $(TACKY_MEDIA_BUILD)/prefix
TACKY_MEDIA_RTCMA_TREE := $(TACKY_MEDIA_BUILD)/rtcma
TACKY_MEDIA_RTCMV_TREE := $(TACKY_MEDIA_BUILD)/rtcmv
TACKYMEDIA_SRC         := $(EXT_SRC)/media
TACKYMEDIA_DIR         := $(EXT_DIR)/media
# Tk 9's headers and stub library, for tacky::media::view (the Tk photo sink):
# built when the headers are there, left out with a note otherwise (the Linux
# image has Tk's library for the Tk example but not its headers).
TK9_INCLUDE   ?= $(if $(ANOTHER_IM_TK9_INCLUDE),$(ANOTHER_IM_TK9_INCLUDE),/usr/include/tk9.0)
TK9_STUB      ?= $(if $(ANOTHER_IM_TK9_STUB),$(ANOTHER_IM_TK9_STUB),/usr/lib/x86_64-linux-gnu/libtkstub9.0.a)
TACKYMEDIA_VIEW := $(if $(wildcard $(TK9_INCLUDE)/tk.h),$(TACKYMEDIA_DIR)/tackymedia_view.so)

# libdatachannel and its own submodules are there, checked out here when
# they are not (git, where the checkout's history is reachable: not in the
# container, which mounts the worktree alone), or the build stops with the
# command that does it.
tacky-media-checkout:
	@test -f $(TACKY_DIR)/$(TACKY_MEDIA_LIBDC)/deps/libjuice/CMakeLists.txt \
	 || git -C $(TACKY_DIR) submodule update --init --recursive $(TACKY_MEDIA_LIBDC) \
	 || { echo "deps.mk: $(TACKY_MEDIA_LIBDC) is not checked out (libtackymedia's libdatachannel); on the host:"; \
	      echo "    git submodule update --init --recursive $(TACKY_MEDIA_LIBDC)"; exit 1; }

## tacky-media: the binding tacky::media::rtc (ext/media/media.c)
##   into _build/ext/media (MEDIA_BACKEND=datachannel's `media`):
##   tacky-media's `install` first, through its own make, against the
##   tree's LibreSSL (its make decides what of that is up to date); the
##   binding is linked against the libtackymedia it staged, which lands
##   beside it with its libdatachannel (RUNPATH $ORIGIN, so the directory
##   moves as a unit). tacky::media::view, the Tk viewer of a frame stream,
##   where Tk's headers are. The directory is made afresh: a webrtc build's
##   binding is another file of the same name.
tacky-media: tacky-media-checkout $(LIBRESSL_LIB)
	$(TACKY_MEDIA_MAKE) install PREFIX=$(TACKY_MEDIA_STAGE)
	rm -rf $(TACKYMEDIA_DIR) && mkdir -p $(TACKYMEDIA_DIR)
	cp -a $(TACKY_MEDIA_STAGE)/lib/libtackymedia.so* $(TACKY_MEDIA_STAGE)/lib/libdatachannel.so* $(TACKYMEDIA_DIR)/
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_MEDIA_STAGE)/include -o $(TACKYMEDIA_DIR)/tackymedia.so \
	    $(TACKYMEDIA_SRC)/media.c -L$(TACKY_MEDIA_STAGE)/lib -ltackymedia -ldl $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN'
	$(if $(TACKYMEDIA_VIEW),$(CC) $(TCLEXT_CFLAGS) -DUSE_TK_STUBS -shared -I$(TK9_INCLUDE) \
	    -I$(TACKY_MEDIA_DIR)/rtc-mv/include -o $(TACKYMEDIA_VIEW) $(TACKYMEDIA_SRC)/view.c \
	    $(TACKY_MEDIA_RTCMV_TREE)/librtcmv.a $(TK9_STUB) $(TCL9_STUB) -lpthread,\
	    @echo "tacky-media: no $(TK9_INCLUDE)/tk.h: tacky::media::view (the Tk viewer) is not built")
	$(call tackymedia_pkgindex,$(TACKYMEDIA_DIR))

# A media directory's index: the viewer only where it was built.
#   $(call tackymedia_pkgindex,DIR)
define tackymedia_pkgindex
	printf '%s\n' \
	    'package ifneeded tacky::media::rtc 0.1 [list load [file join $$dir tackymedia[info sharedlibextension]] Tackymedia]' \
	    'if {[file exists [file join $$dir tackymedia_view[info sharedlibextension]]]} {' \
	    '    package ifneeded tacky::media::view 0.1 [list load [file join $$dir tackymedia_view[info sharedlibextension]] Tackymediaview]' \
	    '}' > $(1)/pkgIndex.tcl
endef

# The suites' implementation of tacky_media.h: libtackymedia's source again
# (src/tacky_media.c with src/common.c, the part of the header both
# implementations share), linked with rtc-ma's null backend
# (librtcma_testnull.a, which the shipped library never carries) so audio
# opens and plays with no sound card, as tacky-media's own
# test_tacky_media does. The binding loads it by path (`open -lib`), which
# is what makes it the suite of that path too. -Bsymbolic: its calls of its
# own tacky_media_* functions stay inside it rather than binding to the
# libtackymedia the binding loaded first.
TACKY_MEDIA_TESTNULL := $(TACKY_MEDIA_BUILD)/testnull/libtackymedia_testnull.so
# And the same implementation with no poll descriptor
# (ext/media/tests/nofd.c, its one tacky_media_poll_fd answering -1, the
# rest found in testnull through its DT_NEEDED, kept with --no-as-needed
# though no symbol of it is used), which the binding polls
# from its timer.
TACKY_MEDIA_TESTNULL_NOFD := $(TACKY_MEDIA_BUILD)/testnull/libtackymedia_nofd.so
# And the same implementation as an ABI 1.1 library answers
# (ext/media/tests/oldabi.c: its version and capability names, the rest
# testnull's as for nofd), for the binding's older-minor path.
TACKY_MEDIA_TESTNULL_OLDABI := $(TACKY_MEDIA_BUILD)/testnull/libtackymedia_oldabi.so
# And a toy frame transform as a Tcl extension (ext/media/tests/toyxform.c),
# handed to set-frame-transform as two integers (ABI 1.6).
TACKY_MEDIA_TOYXFORM := $(TACKY_MEDIA_BUILD)/testnull/libtoyxform.so
tacky-media-testnull: tacky-media
	mkdir -p $(dir $(TACKY_MEDIA_TESTNULL))
	$(CC) -std=gnu11 -O2 -fPIC -fvisibility=hidden -shared -DTACKY_MEDIA_BUILDING \
	    -I$(TACKY_MEDIA_DIR)/include -I$(TACKY_MEDIA_DIR)/src -I$(TACKY_MEDIA_DIR)/rtc-ma/include \
	    -I$(TACKY_MEDIA_DIR)/rtc-mv/include -I$(TACKY_MEDIA_PREFIX)/include -o $(TACKY_MEDIA_TESTNULL) \
	    $(TACKY_MEDIA_DIR)/src/tacky_media.c $(TACKY_MEDIA_DIR)/src/common.c \
	    $(TACKY_MEDIA_RTCMA_TREE)/librtcma_testnull.a $(TACKY_MEDIA_RTCMA_TREE)/vendor/lib/libopus.a \
	    $(TACKY_MEDIA_RTCMV_TREE)/librtcmv.a $(TACKY_MEDIA_RTCMV_TREE)/vendor/lib/libvpx.a \
	    -L$(TACKY_MEDIA_PREFIX)/lib -ldatachannel -lpthread -ldl -lm \
	    -Wl,-Bsymbolic -Wl,--exclude-libs,ALL '-Wl,-rpath,$(TACKY_MEDIA_PREFIX)/lib'
	$(CC) -std=gnu11 -O2 -fPIC -fvisibility=hidden -shared -I$(TACKY_MEDIA_DIR)/include \
	    -o $(TACKY_MEDIA_TESTNULL_NOFD) $(TACKYMEDIA_SRC)/tests/nofd.c -Wl,--no-as-needed $(TACKY_MEDIA_TESTNULL)
	$(CC) -std=gnu11 -O2 -fPIC -fvisibility=hidden -shared -I$(TACKY_MEDIA_DIR)/include \
	    -o $(TACKY_MEDIA_TESTNULL_OLDABI) $(TACKYMEDIA_SRC)/tests/oldabi.c -Wl,--no-as-needed $(TACKY_MEDIA_TESTNULL)
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_MEDIA_DIR)/include \
	    -o $(TACKY_MEDIA_TOYXFORM) $(TACKYMEDIA_SRC)/tests/toyxform.c $(TCL9_STUB)

## webrtc: MEDIA_BACKEND=webrtc's `media`: tacky-media's webrtc lane
##   (its webrtc.mk: the pinned libwebrtc prebuilt, Chromium's clang and the
##   libc++ sources fetched by checksum into WEBRTC_DIR/<release>, staged,
##   webrtc/ built), its library copied to WEBRTC_SO and described
##   (webrtc-verify: its exports, what it needs, its glibc floor); then the
##   binding with no implementation linked in (-DTACKYMEDIA_NO_LINKED: every
##   open names the library by path) into _build/ext/media, made
##   afresh as `tacky-media` makes it. libtacky.a merges the same binding
##   (the Makefile). Nothing on another build, where it would put this
##   binding in place of the one linked against libtackymedia.
## webrtc-lib: the library alone, WEBRTC_SO, without the binding for the
##   machine's Tcl 9 (release.mk's release-build: a package needs no system
##   Tcl)
WEBRTC_SO ?= $(TACKY_DIR)/dist/libtackymedia_webrtc.so
.PHONY: webrtc-lib
ifeq ($(MEDIA_WEBRTC),)
webrtc webrtc-lib:
	@echo "$@: MEDIA_BACKEND is $(MEDIA_BACKEND), not webrtc"
else
webrtc-lib:
	$(TACKY_MEDIA_MAKE) webrtc
	mkdir -p $(dir $(WEBRTC_SO))
	cp -f $(TACKY_MEDIA_BUILD)/webrtc/libtackymedia_webrtc.so $(WEBRTC_SO).new && mv -f $(WEBRTC_SO).new $(WEBRTC_SO)
	$(TACKY_MEDIA_MAKE) webrtc-verify $(if $(WEBRTC_GLIBC_MAX),WEBRTC_GLIBC_MAX=$(WEBRTC_GLIBC_MAX))

# A machine with no Tcl 9 headers (an EL9 image, say) gets the library and a
# note instead of a compile error halfway.
ifeq ($(wildcard $(TCL9_INCLUDE)/tcl.h),)
webrtc: webrtc-lib
	@echo "webrtc: no $(TCL9_INCLUDE)/tcl.h, so no binding tacky::media::rtc; $(WEBRTC_SO) is built"
else
webrtc: webrtc-lib
	rm -rf $(TACKYMEDIA_DIR) && mkdir -p $(TACKYMEDIA_DIR)
	$(CC) $(TCLEXT_CFLAGS) -DTACKYMEDIA_NO_LINKED -shared -I$(TACKY_MEDIA_DIR)/include \
	    -o $(TACKYMEDIA_DIR)/tackymedia.so $(TACKYMEDIA_SRC)/media.c -ldl $(TCL9_STUB)
	$(call tackymedia_pkgindex,$(TACKYMEDIA_DIR))
endif
endif

## webrtc-el9: the library for the EL9 desktop lane (the AppImage), run in a
##   Rocky Linux 9 image: webrtc-lib from a build tree of its own
##   (_build/el9/tacky-media) into dist/el9/libtackymedia_webrtc.so, so the
##   Debian build's dist/libtackymedia_webrtc.so and its objects are never
##   touched, and no Tcl binding (the AppImage's host takes it from
##   libtacky.a). Refused when the library needs a glibc symbol newer than
##   WEBRTC_EL9_GLIBC_MAX, EL9's 2.34.
WEBRTC_EL9_SO        := $(TACKY_DIR)/dist/el9/libtackymedia_webrtc.so
WEBRTC_EL9_GLIBC_MAX := 2.34
.PHONY: webrtc-el9
webrtc-el9:
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) webrtc-lib MEDIA_BACKEND=webrtc \
	    TACKY_MEDIA_BUILD=$(TACKY_DIR)/_build/el9/tacky-media WEBRTC_SO=$(WEBRTC_EL9_SO) \
	    WEBRTC_GLIBC_MAX=$(WEBRTC_EL9_GLIBC_MAX)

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
# the OTR engine's AKE died in the C suite. A shared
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
	        echo "  rm -rf $(LIBRESSL_BUILD)/prefix $(LIBRESSL_BUILD)/build && make libressl"; exit 1 ;; esac; \
	 elif [ "$$have" != "$$want" ]; then \
	   echo "libressl: $(LIBRESSL_PREFIX) was built with '$$have', this build compiles with '$$want'."; \
	   echo "  rm -rf $(LIBRESSL_BUILD)/prefix $(LIBRESSL_BUILD)/build && make libressl"; exit 1; \
	 fi

$(LIBRESSL_TAR):
	$(call fetch,https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz,$(LIBRESSL_SHA256))

# The patches under tacky-media/patches/libressl-*.patch fix what LibreSSL
# gets wrong for us (each says what); a new one rebuilds the library. The
# same copy tacky-media's own Makefile applies: one patch set, since both
# builds compile the same LibreSSL source.
LIBRESSL_PATCHES := $(sort $(wildcard $(TACKY_MEDIA_DIR)/patches/libressl-*.patch))
# The CMake tree goes with the source: one configured for another release
# refuses the new one ("does not match the source ... used to generate cache").
$(LIBRESSL_LIB): $(LIBRESSL_TAR) $(LIBRESSL_PATCHES)
	rm -rf $(LIBRESSL_SRC) $(LIBRESSL_BUILD)/build
	tar xzf $(LIBRESSL_TAR) -C $(LIBRESSL_BUILD)
	for p in $(LIBRESSL_PATCHES); do patch -p1 -s -d $(LIBRESSL_SRC) < $$p || exit 1; done
	$(CMAKE) -S $(LIBRESSL_SRC) -B $(LIBRESSL_BUILD)/build -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$(LIBRESSL_PREFIX) \
	    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
	    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF >/dev/null
	$(NINJA) -C $(LIBRESSL_BUILD)/build -j $(JOBS) install >/dev/null
	$(CC) --version | head -1 > $(LIBRESSL_TOOLCHAIN)

## test-media: MEDIA_BACKEND=tacky-media's suites -- tacky-media's
##   `make test` (its C ctest programs, against the same build tree: the
##   engines on rtc-ma's null backend and rtc-mv's test camera,
##   libtackymedia's loopback and the header's contract), then the
##   binding's (ext/media/tests/test_media.tcl: every command and
##   every event's shape over the linked libtackymedia, a loopback call
##   over the null-backend build loaded by path, the refusals, and paths
##   that are not an implementation), on the test camera (RTCMV_CAMERA=test),
##   and the Tk viewer's under xvfb-run where the viewer was built. The Tcl
##   media suites under tests/client (test-tacky) run against the same
##   extension.
XVFB_RUN := $(shell command -v xvfb-run 2>/dev/null)
test-media: tacky-media tacky-media-testnull
	$(TACKY_MEDIA_MAKE) test
	RTCMV_CAMERA=test TACKYMEDIA_TESTNULL=$(TACKY_MEDIA_TESTNULL) \
	    TACKYMEDIA_NOFD=$(TACKY_MEDIA_TESTNULL_NOFD) TACKYMEDIA_OLDABI=$(TACKY_MEDIA_TESTNULL_OLDABI) \
	    TACKYMEDIA_TOYXFORM=$(TACKY_MEDIA_TOYXFORM) \
	    $(TCLSH9) $(TACKYMEDIA_SRC)/tests/test_media.tcl $(TACKYMEDIA_DIR)
	$(if $(and $(TACKYMEDIA_VIEW),$(XVFB_RUN)),RTCMV_CAMERA=test $(XVFB_RUN) -a wish9.0 \
	    $(TACKYMEDIA_SRC)/tests/test_view.tcl $(TACKYMEDIA_DIR),\
	    @echo "test-media: the Tk viewer's suite needs tacky::media::view built (Tk's headers) and xvfb-run")

## test-media-webrtc: MEDIA_BACKEND=webrtc's suites -- tacky-media's
##   test-webrtc: webrtc/'s C++ unit tests (the camera fan-out, the
##   microphone gain, the receive budget), then test_contract_webrtc and
##   test_tacky_media_shared_webrtc, the header's contract program that
##   test-media runs against libtackymedia, here against
##   libtackymedia_webrtc.so on libwebrtc's dummy audio and synthetic
##   camera. Those programs are built in libtackymedia's CMake project, so
##   the goal builds libtackymedia too (libdatachannel checked out, against
##   the tree's LibreSSL). The Tcl media suites under tests/client (test-tacky)
##   then run over the same library through the binding. Skips with a note
##   when WEBRTC_SO is not built (`make webrtc` fetches the pinned libwebrtc
##   and its clang: not something a test should start). When the same make
##   also builds webrtc (make all test, make media test), the suite waits
##   for it: tacky-media's test-webrtc configures and builds the same CMake
##   tree, and two of those at once in one directory lose the library
##   between them (seen twice on 2026-10-07 and 10-08 under -j). First, when
##   dist/el9/libtackymedia_webrtc.so is there (webrtc-el9), fails if it
##   needs a glibc symbol newer than 2.34.
test-media-webrtc: | $(if $(filter all dist media webrtc,$(MAKECMDGOALS)),webrtc)
	@if [ -f $(WEBRTC_EL9_SO) ]; then \
	   floor=$$(objdump -T $(WEBRTC_EL9_SO) | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -Vu | tail -1); \
	   [ "$$(printf '%s\n' "$$floor" $(WEBRTC_EL9_GLIBC_MAX) | sort -V | tail -1)" = $(WEBRTC_EL9_GLIBC_MAX) ] \
	     || { echo "test-media-webrtc: $(WEBRTC_EL9_SO) needs GLIBC_$$floor, above the EL9 lane's $(WEBRTC_EL9_GLIBC_MAX)"; exit 1; }; \
	 fi
	@test -f $(WEBRTC_SO) || $(call skip,$(WEBRTC_SO) is not built (make webrtc)); \
	 set -e; \
	 $(MAKE) -f $(firstword $(MAKEFILE_LIST)) tacky-media-checkout libressl; \
	 $(TACKY_MEDIA_MAKE) test-webrtc

## test-sound-server: calls over a real sound server, PulseAudio's and then
##   PipeWire's, private to the test, that is killed and started again under
##   them: the sound back in the same call, on the devices picked, muted or
##   not, with a hang-up or a switch at every point of it
##   (tacky-media/tests/test_sound_server.c), for each media library built.
##   Runs in the sound image, after test-media-webrtc in the build image has
##   built it (about 5 min a library):
##       docker/run.sh make test-media-webrtc && docker/run.sh sound make test-sound-server
##   Not part of the gate (there is no sound server in the build image).
.PHONY: test-sound-server
test-sound-server:
	@set -e; for t in $(wildcard $(TACKY_MEDIA_BUILD)/tacky_media/test_sound_server $(TACKY_MEDIA_BUILD)/tacky_media/test_sound_server_webrtc); do \
	   echo "-- $$t"; $(TACKY_MEDIA_DIR)/tests/sound_server.sh run $$t; done

## test-libressl: what tacky-media/patches/libressl-*.patch fix, against the LibreSSL the
##   tree links (tests/c/test_libressl_dtls_mtu.c: a DTLS handshake nobody
##   answers, with a BIO like libdatachannel's, outlives its third retransmission;
##   unpatched, LibreSSL _exit(1)s the process there). About 7 s of timers.
test-libressl: $(LIBRESSL_LIB)
	mkdir -p $(LIBRESSL_BUILD)/tests
	$(CC) -o $(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu $(TACKY_DIR)/tests/c/test_libressl_dtls_mtu.c \
	    -I$(LIBRESSL_PREFIX)/include $(LIBRESSL_PREFIX)/lib/libssl.a $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread
	$(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu

# ---------------------------------------------------------------------------
# Tacky's own suite (test-tacky), the whole-tree ones (test-build,
# test-tackyd-json, test-lib, the Prosody and ejabberd integration suites)
# and the per-language coverage goals.

# embed/tclemnotify.c, the browser notifier, is compiled into the wasm
# binary; its tests, with the Makefile that builds a wasm libtcl for them,
# are tests/emnotify.

TCLEMNOTIFY_DIR := $(TACKY_DIR)/tests/emnotify

.PHONY: test-tclemnotify test-tclemnotify-native test-wasm-random test-tacky test-tacky-prosody \
        test-tacky-ejabberd test-tacky-mongooseim test-tacky-openfire test-integration test-tackyd-json test-lib

## test-build: the makefiles' own suite (tests/build/test_build.sh): a
##   tarball that fails its checksum is never kept, an offline build names
##   what its staging missed, the amalgamation's tclsh, REQUIRE, the pinned
##   cbindgen, the core header against the Rust, --locked, the wasm core's
##   profile. Dry runs and scratch trees only; no network.
.PHONY: test-build
test-build:
	@sh $(TACKY_DIR)/tests/build/test_build.sh

## test-tclemnotify: the Emscripten notifier under node (embed/tclemnotify.c, tests/emnotify,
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

## test-wasm-random: tacky-crypto's generator tests (src/random.rs, and the
##   C ABI's in src/ffi.rs: every test whose path names `random`) built for
##   wasm32-unknown-emscripten and run under node. The browser worker's
##   randomness is getrandom over Emscripten's getentropy (the page's
##   crypto.getRandomValues), so a stubbed or misconfigured backend there
##   (zeros, one block repeated, a fill cut short) fails here, not in a key.
##   Skipped where emcc, node or a Rust with that target's std is missing
##   (platforms/wasm.mk's toolchain: WASM_CARGO, WASM_RUSTC).
WASM_TEST_CARGO := $(or $(WASM_CARGO),$(ANOTHER_IM_WASM_CARGO),$(CARGO))
WASM_TEST_RUSTC := $(or $(WASM_RUSTC),$(ANOTHER_IM_WASM_RUSTC),rustc)
test-wasm-random:
	@if ! command -v emcc >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then \
	    $(call skip,test-wasm-random needs emcc and node); fi; \
	 sysroot=$$("$(WASM_TEST_RUSTC)" --print sysroot 2>/dev/null); \
	 if [ ! -d "$$sysroot/lib/rustlib/wasm32-unknown-emscripten" ]; then \
	    $(call skip,test-wasm-random needs a Rust with the wasm32-unknown-emscripten std); fi; \
	 CARGO_TARGET_DIR=$(or $(WASM_TARGET_DIR),$(TACKY_DIR)/_build/wasm/target) RUSTC="$(WASM_TEST_RUSTC)" \
	    CARGO_TARGET_WASM32_UNKNOWN_EMSCRIPTEN_RUNNER=node \
	    $(WASM_TEST_CARGO) test $(TACKY_CRYPTO_CARGO) --lib \
	    --target wasm32-unknown-emscripten -- random

## test-tclemnotify-native: the same notifier compiled natively against the
##   machine's Tcl 9, Emscripten's sleep stood in for (tests/emnotify/
##   native/emscripten.h), and tests/emnotify/test_native.c run over it: every slice
##   it picks, the pump, the hooks with nothing to do. Needs no emcc, so it
##   never skips; coverage-tclemnotify measures the notifier through it.
TCL9_LIBS ?= -L$(dir $(TCL9_STUB)) -ltcl9.0
TCLEMNOTIFY_NATIVE_FLAGS = TCL_INCLUDE=-I$(TCL9_INCLUDE) 'NATIVE_TCL_LIBS=$(TCL9_LIBS)'
test-tclemnotify-native:
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(abspath $(TCLEMNOTIFY_BUILD)) $(TCLEMNOTIFY_NATIVE_FLAGS)

## test-tacky: Tacky's own suite, one process per suite, under Tcl 9.
##   Green since Phase 3 (2026-09-17). `tclsh9.0 tests/run.tcl -v` in this
##   directory prints each failure's detail. The file suites transfer over
##   Tacky's own client (tacky/http/README.md), tacky/http over tacky::core::net.
# On a webrtc build the suites that need a native backend for real run over
# WEBRTC_SO through the binding (tests/client/helpers.tcl: TACKY_WEBRTC_LIB).
TACKY_MEDIA_ENV := $(if $(MEDIA_WEBRTC),TACKY_WEBRTC_LIB=$(abspath $(WEBRTC_SO)))
# TACKY_EXPECT_PROTOCOLS is the protocol set this make built (WITH_*), which
# test_build_protocols.tcl holds `library version` to; the suites of a
# protocol left out are not run (tests/run.tcl, `# protocols:`).
# The sign-in's suites run their TLS cases over the stream core's relay
# (tests/client/session_auth_rig.tcl): built first, named in STREAM_RELAY, and
# with REQUIRE=1 a suite that cannot find it fails rather than skipping them.
test-tacky: another-tacky stream-relay
	cd $(TACKY_DIR) && $(TACKY_MEDIA_ENV) STREAM_RELAY=$(abspath $(STREAM_RELAY)) REQUIRE=$(REQUIRE) \
		TACKY_EXPECT_PROTOCOLS='$(PROTOCOLS)' $(TCLSH9) tests/run.tcl -v -j $(JOBS)
	cd $(TACKY_DIR) && $(TCLSH9) tests/run.tcl -j $(JOBS) -integration -load-only

# Coverage. One target per
# language and `coverage` for all three, which ends in one table,
# $(COV_DIR)/REPORT.md (tools/stats.py coverage): lines per Rust crate and per C
# file of the Tcl extensions, procedures per Tcl module. Each target builds
# into COV_DIR only, so the ordinary trees and _build/ext/ are untouched.
#
## coverage: coverage-rust, coverage-c and coverage-tcl, then the table
## coverage-rust: all eight crates' tests, each by its own manifest (none is a
##   Cargo workspace member), with -C instrument-coverage (cargo's own target
##   tree under COV_DIR), merged with llvm-profdata and summarised by
##   llvm-cov export over every crate's test binaries; the image has
##   the toolchain's own llvm-tools (ANOTHER_IM_RUST_LLVM_BIN, rustc's LLVM;
##   llvm-19 where it is not set) and no cargo-llvm-cov. Measures
##   tacky-crypto, tacky-omemo, tacky-olm, tacky-otr, tacky-mtproto and
##   tacky-livekit too
##   now, not only the keyring and the core.
## coverage-c: core, crypto, omemo, olm, otr,
##   mtproto and livekit rebuilt -O0 --coverage into COV_DIR/ext, their own
##   suites run against that tree, then gcov per object
## coverage-tcl: tests/run.tcl with TACKY_COVER set: each suite records which
##   procedures of tacky/ it called (tests/cov.tcl), and a procedure counts once
##   any suite called it. Procedure-level, not line-level: Nagelfar's
##   instrumenter is not in the image
COV_DIR       ?= $(TACKY_DIR)/_build/cov
override COV_DIR := $(abspath $(COV_DIR))
# The profiles are written by rustc's LLVM, so its own tools read them: the
# image's rustup llvm-tools (ANOTHER_IM_RUST_LLVM_BIN), else llvm-19's, else
# whatever is on PATH.
LLVM_PROFDATA ?= $(firstword $(wildcard $(ANOTHER_IM_RUST_LLVM_BIN)/llvm-profdata) $(if $(shell command -v llvm-profdata-19 2>/dev/null),llvm-profdata-19,llvm-profdata))
LLVM_COV      ?= $(firstword $(wildcard $(ANOTHER_IM_RUST_LLVM_BIN)/llvm-cov) $(if $(shell command -v llvm-cov-19 2>/dev/null),llvm-cov-19,llvm-cov))
GCOV          ?= gcov
COV_EXTS      := core crypto $(PROTO_EXTS)

.PHONY: coverage coverage-rust coverage-c coverage-tcl coverage-tclemnotify

coverage: coverage-rust coverage-c coverage-tclemnotify coverage-tcl
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

# cov-rust-crate: $(call cov-rust-crate,DIR,FEATURES) runs one crate's test
# suite instrumented for coverage (one shared CARGO_TARGET_DIR and profraw
# directory, so llvm-profdata merges every crate's profiles together), and
# appends its test binaries to objects.txt for the llvm-cov export below.
define cov-rust-crate
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	LLVM_PROFILE_FILE=$(COV_DIR)/rust/prof/%p-%m.profraw \
	    $(CARGO) test --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED) $(2)
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	    $(CARGO) test --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED) $(2) \
	    --no-run --message-format=json 2>/dev/null \
	  | python3 -c 'import json,sys; [print(m["executable"]) for m in map(json.loads, sys.stdin) if m.get("reason") == "compiler-artifact" and m.get("executable") and m.get("profile", {}).get("test")]' \
	  >> $(COV_DIR)/rust/objects.txt
endef

coverage-rust:
	rm -rf $(COV_DIR)/rust && mkdir -p $(COV_DIR)/rust/prof
	: > $(COV_DIR)/rust/objects.txt
	$(call cov-rust-crate,$(TACKY_KEYRING_DIR),--features fast-kdf)
	$(call cov-rust-crate,$(TACKY_CORE_DIR),--features tacky-keyring/fast-kdf)
	$(call cov-rust-crate,$(TACKY_CRYPTO_DIR),)
	$(if $(PROTO_OMEMO),$(call cov-rust-crate,$(TACKY_OMEMO_DIR),--features oracle))
	$(if $(PROTO_OLM),$(call cov-rust-crate,$(TACKY_OLM_DIR),))
	$(if $(PROTO_OPENPGP),$(call cov-rust-crate,$(TACKY_OPENPGP_DIR),))
	$(if $(PROTO_OTR),$(call cov-rust-crate,$(TACKY_OTR_DIR),))
	$(if $(PROTO_MTPROTO),$(call cov-rust-crate,$(TACKY_MTPROTO_DIR),))
	$(if $(PROTO_LIVEKIT),$(call cov-rust-crate,$(TACKY_LIVEKIT_DIR),))
	$(LLVM_PROFDATA) merge -sparse $(COV_DIR)/rust/prof/*.profraw -o $(COV_DIR)/rust/merged.profdata
	$(LLVM_COV) export -summary-only -instr-profile=$(COV_DIR)/rust/merged.profdata \
	    '--ignore-filename-regex=(/\.cargo/|/rustc/|/tests/|/target/)' \
	    $$(sed -n '1p' $(COV_DIR)/rust/objects.txt) \
	    $$(sed -n '2,$$s/^/-object=/p' $(COV_DIR)/rust/objects.txt) \
	    > $(COV_DIR)/rust/summary.json

coverage-c: tls-test-server stream-relay ws-test-server $(FAULT_SHIM)
	rm -rf $(COV_DIR)/ext $(COV_DIR)/c && mkdir -p $(COV_DIR)/c
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext \
	    TCLEXT_CFLAGS='$(subst $(HARDEN_O2),-O0 -g --coverage,$(TCLEXT_CFLAGS))' $(COV_EXTS)
	$(call tackycore-suite,$(COV_DIR)/ext/core)
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext TACKYCRYPTO_FAULTS=$(COV_DIR)/fault/crypto \
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' test-crypto
	$(if $(PROTO_OMEMO),$(call tackyomemo-suite,$(COV_DIR)/ext/omemo))
	$(if $(PROTO_OLM),$(call tackyolm-suite,$(COV_DIR)/ext/olm))
	$(if $(PROTO_OPENPGP),$(call tackyopenpgp-suite,$(COV_DIR)/ext/openpgp))
	$(if $(PROTO_OTR),$(call tackyotr-suite,$(COV_DIR)/ext/otr))
	$(if $(PROTO_MTPROTO),$(call tackymtproto-suite,$(COV_DIR)/ext/mtproto))
	$(if $(PROTO_LIVEKIT),$(call tackylivekit-suite,$(COV_DIR)/ext/livekit))
	for e in $(COV_EXTS); do \
	    ( cd $(COV_DIR)/ext/$$e && $(GCOV) -n *.gcda ) > $(COV_DIR)/c/$$e.gcov.txt 2>&1 || exit 1; \
	done

# The Emscripten notifier, measured natively (test-tclemnotify-native) into
# COV_DIR/emnotify: c/tclemnotify.gcov.txt the summary, its .lines.gcov
# the annotated lines. After coverage-c, which empties COV_DIR/ext and c/.
ifneq (,$(filter coverage,$(MAKECMDGOALS)))
coverage-tclemnotify: coverage-c
endif
coverage-tclemnotify:
	rm -rf $(COV_DIR)/emnotify && mkdir -p $(COV_DIR)/c
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(COV_DIR)/emnotify 'OPT=-O0 -g --coverage' \
	    $(TCLEMNOTIFY_NATIVE_FLAGS)
	( cd $(TACKY_DIR) && $(GCOV) -n -o $(COV_DIR)/emnotify/native/test_native-tclemnotify.gcda embed/tclemnotify.c ) \
	  > $(COV_DIR)/c/tclemnotify.gcov.txt
	( cd $(TACKY_DIR) && $(GCOV) -t -o $(COV_DIR)/emnotify/native/test_native-tclemnotify.gcda embed/tclemnotify.c ) \
	  > $(COV_DIR)/c/tclemnotify.lines.gcov

coverage-tcl: another-tacky
	rm -rf $(COV_DIR)/tcl && mkdir -p $(COV_DIR)/tcl
	cd $(TACKY_DIR) && TACKY_COVER=$(COV_DIR)/tcl $(TACKY_MEDIA_ENV) $(TCLSH9) tests/run.tcl -j $(JOBS)

## test-tacky-prosody / test-tacky-ejabberd (/ test-tacky-mongooseim, -openfire, below): Tacky's integration suites against
##   a real server (tests/integration, backported from legacy-tacky
##   2026-09-18). Opt-in and never part of `test`: each starts the server in a
##   container (podman or docker; CONTAINER_ENGINE picks), needs no root, and
##   tears everything down after. XMPP_PORT puts the server's client port
##   elsewhere than 5222 (the suites and the bot follow), so a second run, or a
##   server already on 5222, need not collide; XMPP_HTTP_PORT (5280) and
##   XMPP_COMPONENT_PORT (5347, the XEP-0114 listener) likewise; BOT_READY_TIMEOUT (60 s) is how
##   long the bot is given to come online. The in-process peers remain the method; this
##   is the check against a server's own idiosyncrasies that no fixture can
##   stand in for (ROBOTS.md 8). Both runs also start the OMEMO echo bot
##   sidecar (tests/servers/omemo-bot: legacy, v2 and dual bots), which test_omemo*.tcl talk to; its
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

## test-tacky-mongooseim: the same suites against MongooseIM 6.10.0
##   (tests/servers/with_mongooseim.sh: the server built from its source tag
##   on first use, beside PostgreSQL and an S3 store for XEP-0363, in one
##   network namespace whose ports alone reach the host). Its own ports by
##   default, 17222/17280/17347 (and 17443 for the uploads), so it runs
##   beside the Prosody and ejabberd rigs; XMPP_PORT and friends move it.
MONGOOSEIM_PORTS = XMPP_PORT=$${XMPP_PORT:-17222} XMPP_HTTP_PORT=$${XMPP_HTTP_PORT:-17280} \
	XMPP_COMPONENT_PORT=$${XMPP_COMPONENT_PORT:-17347}
test-tacky-mongooseim: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && $(MONGOOSEIM_PORTS) tests/servers/with_mongooseim.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

## test-tacky-openfire: the same suites against Openfire 5.1.2
##   (tests/servers/with_openfire.sh: the server from its release tarball
##   with the monitoring, httpfileupload, pushnotification and restAPI
##   plugins, set up once at image build, in a network namespace of its own
##   whose ports alone reach the host). Its own ports by default,
##   18222/18280/18347 (and 18443 for the uploads), so it runs beside the
##   other rigs; XMPP_PORT and friends move it.
OPENFIRE_PORTS = XMPP_PORT=$${XMPP_PORT:-18222} XMPP_HTTP_PORT=$${XMPP_HTTP_PORT:-18280} \
	XMPP_COMPONENT_PORT=$${XMPP_COMPONENT_PORT:-18347}
test-tacky-openfire: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && $(OPENFIRE_PORTS) tests/servers/with_openfire.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

## test-tacky-rigs: the integration suites on Prosody, ejabberd and Openfire
##   at once (the gating servers; MongooseIM is test-tacky-mongooseim, apart),
##   SHARDS rigs of each (default 3; tests/servers/sharded.sh), every rig its
##   own server, OMEMO bot and ports (from PORT_BASE, default 20000, a block
##   of a thousand per rig), the suites split between the rigs of a server by
##   their earlier times and the results merged. Every suite still runs alone
##   on a server of its own, once.
SHARDS    ?= 3
PORT_BASE ?= 20000
.PHONY: test-tacky-rigs gate
test-tacky-rigs: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && SHARDS=$(SHARDS) PORT_BASE=$(PORT_BASE) \
	    tests/servers/sharded.sh prosody ejabberd openfire

## gate: the release gate from the host (docker/gate.sh): both MEDIA_BACKEND
##   lanes at once, each in its own container and build tree (webrtc in
##   _build, datachannel in _build-dc), `all test` with REQUIRE=1 (and wasm in
##   the webrtc lane), then test-tacky-rigs; logs in _build/gate/ and
##   _build/shards/. GATE_RIGS=0 leaves out the rigs.
gate:
	cd $(TACKY_DIR) && SHARDS=$(SHARDS) PORT_BASE=$(PORT_BASE) docker/gate.sh

## test-integration: the integration suites against a server already running
##   (every suite stays under tests/,
##   `make test` is the ones that need no server, this is the ones that do).
##   Starts nothing: the server is named by variables, and the target refuses
##   without them --
##     INTEGRATION_SERVER   prosody, ejabberd, mongoose or openfire (run.tcl's per-server constraints)
##     INTEGRATION_CA       the PEM of the server's certificate (backend -tls-ca)
##     INTEGRATION_HOST     the address to dial for the test domain, example.local
##                          (backend -connect-host; empty: the domain resolves)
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
	@case "$(INTEGRATION_SERVER)" in prosody|ejabberd|mongoose|openfire) ;; \
	  *) echo "test-integration: INTEGRATION_SERVER=prosody|ejabberd|mongoose|openfire names the running server" >&2; exit 2;; esac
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

## test-tackyd-json: the daemon (embed/tackyd.c over the shipped archive) boots,
##   answers and stops: examples/tackyd-json/test.tcl speaks the protocol to
##   it, tests/tackyd.tcl its ends (stdin's end and SIGTERM exit 0, a frame
##   split across writes and one larger than a read, a length line out of
##   step exits 1). Builds it first (`tackyd-json`: the Makefile's, or
##   build.mk's, which hands the Makefile its build trees), so what is tested
##   is the daemon of this checkout rather than whatever dist/tackyd-json an
##   older build left (the 2026-09-29 review, M1).
test-tackyd-json: tackyd-json
	@test -x $(TACKY_DIR)/dist/tackyd-json || { echo "test-tackyd-json: no $(TACKY_DIR)/dist/tackyd-json after building it" >&2; exit 1; }
	$(TCLSH9) $(TACKY_DIR)/examples/tackyd-json/test.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tackyd.tcl $(TACKY_DIR)/dist/tackyd-json

## test-lib: the archive's C ABI (embed/tacky.h) answers for itself
##   tests/embed_host.c against libtacky.a, linked twice (the archive's own
##   shim, and a shim with the stop-script hook): the init failure at each
##   stage, an emit before tacky_create returns, create -> account list ->
##   destroy cycles, two live handles, tacky_send from several threads in
##   order, the create -> send -> destroy churn, requests that are not JSON
##   or not UTF-8, and a destroy the backend outlasts (nothing may reach the
##   host once tacky_destroy has returned, the 2026-09-28 M3). The rule
##   itself is this repository's Makefile's (`test-embed-host`: it knows the
##   archive's Tcl headers) and builds the archive first.
##   The sub-make is told what build.mk's `libtacky` tells it (its trees),
##   so a stale archive is rebuilt the same way and never looked for in the
##   Makefile's default places.
test-lib:
	$(MAKE) -C $(TACKY_DIR) test-embed-host $(TACKY_MAKE_FLAGS) $(TACKY_FLAGS)

# ---------------------------------------------------------------------------
# The generated documentation: check-api and gen-api, stats (README.md's
# generated sections), doap (schema/tacky.doap) and handbook
# (HANDBOOK.md), with docs the one goal that runs all of them and doc.

.PHONY: check-api gen-api test-api-rust

## check-api: schema/tacky.schema.json against the Tcl modules, tacky::core::wire's
##   reply table and tacky/core/methods.tcl, the file generated from it
##   (tools/api/api.py check); and docs/out-of-standard.md against the
##   https://ns.another.im/ names in the code (tools/out-of-standard.py)
## gen-api: rewrite tacky/core/methods.tcl from the schema. A program
##   embedding libtacky writes its own bindings with
##   `tools/api/api.py gen --ts FILE`, `--swift FILE` or `--rust FILE`.
check-api:
	@python3 $(TACKY_DIR)/tools/api/api.py check
	@python3 $(TACKY_DIR)/tools/out-of-standard.py

gen-api:
	@python3 $(TACKY_DIR)/tools/api/api.py gen

## test-api-rust: the Rust bindings (`api.py gen --rust FILE`) written to
##   _build/api-rust/api.rs, compiled with warnings as errors and driven by
##   tools/api/rust's tests (every method in the table with its kind, every
##   event its own variant, lenient reading, arguments as hosts send them)
API_RUST_OUT := $(abspath $(or $(BUILDDIR),$(TACKY_DIR)/_build))/api-rust/api.rs
test-api-rust:
	@python3 $(TACKY_DIR)/tools/api/api.py gen --rust $(API_RUST_OUT)
	TACKY_API_RS=$(API_RUST_OUT) TACKY_SCHEMA=$(abspath $(TACKY_DIR))/schema/tacky.schema.json \
	    $(CARGO) test $(call cargo-in,$(TACKY_DIR)/tools/api/rust) -q

## audit: every Cargo.lock of the crates (tacky-*/ and their fuzz/
##   workspaces) against the RustSec advisory database, fetched afresh into
##   _build/advisory-db (tools/cargo-audit.sh; cargo-audit pinned in the
##   build image). A vulnerability fails, unmaintained, unsound and yanked
##   warn; audit.toml is the allow-list, each entry with a reason and a date.
##   A database that cannot be fetched fails; AUDIT_OFFLINE=1 uses the cached
##   one. In the gate (docker/gate.sh), before the lanes
.PHONY: audit
audit:
	@cd $(TACKY_DIR) && tools/cargo-audit.sh \
	    $$(find tacky-* tools/api/rust -name Cargo.lock -not -path '*/third_party/*' -not -path '*/target/*' | sort)

## stats: README.md's generated sections (tools/stats.py --readme): the
##   lines of code by part and the test cases the tree defines, always; the
##   coverage section only from a finished run named by STATS_COV (e.g.
##   `make stats STATS_COV=_build/cov` after coverage-all), so a tree whose
##   README is current is left unchanged whatever an old COV_DIR holds.
##   docs/rigs.md's matrix of the integration suites per server comes with
##   it (tools/rig-matrix.py), its measured part from the sharded.sh logs
##   RIG_LOGS names (`make stats RIG_LOGS=_build/shards`), else kept
## docs: every generated document at once -- gen-api (tacky/core/methods.tcl),
##   doc (rustdoc of the three crates into $(CARGO_TARGET_DIR)/doc, never
##   committed; it checks tacky_ffi.h first), stats, doap and handbook.
##   Generated files are never edited by hand. tacky/core/methods.tcl is held
##   to the schema by check-api, in the gate; README.md's counts move with
##   every change to the code, so they are refreshed by `make docs` for a
##   release or a docs commit (tools/stats.py --readme --check says whether
##   they are current) and are not a gate
## doap: schema/tacky.doap (XEP-0453), generated from docs/features.md's feature
##   table, the README's version and tools/xep-versions.tsv (each XEP's
##   version, `tools/doap.py --refresh XEPLIST` from xmpp.org's xeplist.xml)
##   by tools/doap.py; `python3 tools/doap.py --check` says whether it is
##   current. Part of `docs`; like stats, not a gate
## handbook: HANDBOOK.md at the root, the schema's methods and events with
##   the prose under docs/ (tools/api/api.py handbook); generated but
##   committed, so the README can link it. Like stats, refreshed by `make
##   docs` for a release or a docs commit, and not a gate
STATS_COV ?=
RIG_LOGS ?=
.PHONY: stats doap docs handbook
stats:
	python3 $(TACKY_DIR)/tools/stats.py --readme $(if $(STATS_COV),--cov $(abspath $(STATS_COV))) $(if $(RIG_LOGS),--rig-logs $(abspath $(RIG_LOGS))) $(TACKY_DIR)

doap:
	python3 $(TACKY_DIR)/tools/doap.py $(TACKY_DIR)

handbook:
	python3 $(TACKY_DIR)/tools/api/api.py handbook $(TACKY_DIR)/HANDBOOK.md

docs: gen-api doc stats doap handbook

## subtree-push: publish tacky-core, tacky-crypto, tacky-keyring, tacky-omemo,
##   tacky-otr, tacky-mtproto and tacky-media as standalone repositories (tools/subtree.sh): each is
##   split out with `git subtree split` into the local branch split/<crate>
##   and pushed to $(SUBTREE_REMOTE)/<crate>.git as main, forced with a lease
##   on that main only. The mirrors are made here, never committed to. On the
##   host, from a clean tree; SUBTREE_CRATES names a subset
## subtree-dry-run: the same splits, nothing pushed: prints each split's head
SUBTREE_REMOTE ?= ssh://git@dev.another.im:3022/another-im
SUBTREE_CRATES ?=
.PHONY: subtree-push subtree-dry-run
subtree-push:
	SUBTREE_REMOTE=$(SUBTREE_REMOTE) sh $(TACKY_DIR)/tools/subtree.sh $(SUBTREE_CRATES)

subtree-dry-run:
	SUBTREE_REMOTE=$(SUBTREE_REMOTE) sh $(TACKY_DIR)/tools/subtree.sh --dry-run $(SUBTREE_CRATES)
