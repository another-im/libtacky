# release.mk -- libtacky as a versioned, relocatable distribution (included
# by the Makefile): what a front-end builds against instead of building this
# tree, and what a distribution package installs.
#
#   make release      -> dist/release/
#   make install      -> $(DESTDIR)$(PREFIX) (PREFIX=/usr/local, LIBDIR=$(PREFIX)/lib)
#   make fetch        every download the build makes, ahead of it (OFFLINE=1 builds with none)
#   make vendor       dist/release/libtacky-<ver>-vendor.tar.zst: those downloads, for an offline build
#
# dist/release/ holds, <ver> being the tree's LibraryVersion
# (tacky/xmpp/modules/disco.tcl) and <platform> linux-x86_64:
#
#   libtacky-<ver>-<platform>/       the tree tools/release/stage.py lays out,
#   libtacky-<ver>-<platform>.tar.zst  a prefix: include/tacky/ (tacky.h, the
#                        host ABI, and the Rust core's tacky_core.h and
#                        tacky_ffi.h), lib/libtacky.a (release profile: the
#                        interpreter, the script tree as a zipfs image, every
#                        extension, the Rust crates, LibreSSL),
#                        lib/libtacky/libtackymedia_webrtc.so (MEDIA_BACKEND
#                        =webrtc: the media library the archive's binding
#                        opens by path, which a host ships beside its
#                        executable), lib/pkgconfig/libtacky.pc,
#                        lib/cmake/libtacky/, share/libtacky/ (manifest.json,
#                        VERSION, tacky.schema.json, the script tree tcl/,
#                        the browser backend wasm/ when built, SHA256SUMS)
#                        and share/doc/libtacky/
#   libtacky-<ver>-wasm.tar.zst        the browser backend alone, the same
#                        prefix with share/libtacky/wasm/ (platforms/wasm.mk's
#                        lib/, include/, fs/ -- what anotherim-js's worker links)
#   tackyd-json-<ver>-<platform>       the daemon, one static executable
#   SHA256SUMS                         of the files above
#
# manifest.json says what the tree is: version, commit, describe, platform,
# abi (embed/tacky.h's TACKY_ABI_VERSION), wire (schema/tacky.schema.json's
# version), the build switches (MEDIA_BACKEND, CARGO_PROFILE, WITH_*, the
# protocols, the rustc) and where each part lies. A front-end pins version, abi and
# wire (anotherim-js: LIBTACKY_VERSION, LIBTACKY_PREBUILT).
#
# The Linux binaries run on glibc RELEASE_GLIBC_MAX and later. A binary's
# floor is the glibc it was built on, so `make release` runs in the EL9 image
# (docker/el9.Dockerfile, glibc 2.34; the Makefile's in-container rule), after
# `release-wasm` built the browser backend in the linux image, which has
# emcc. It fails when a file asks for more, as one built on Debian would.
#
# `dist` stays what it has always been, the archive alone (dist/libtacky.a,
# which the clients' builds link from a checkout), and keeps the profile
# deps.mk defaults to; the release archive is the release profile, built by
# a make of its own into $(BUILDDIR)/release, so the two never stand in for
# each other. The browser backend joins when emcc is there (the build image
# has it; WASM=0 leaves it out, WASM=1 insists). The Android and Windows
# archives are built in their own images (android-lib with webrtc-android,
# docker-windows); `make release-android` and `make release-windows` package
# what they left in dist/ the same way.

RELEASE_DIR      ?= dist/release
RELEASE_VERSION  ?= $(shell sed -n 's/^namespace eval ::tacky { variable LibraryVersion \([^ }]*\) }.*/\1/p' $(TACKY_DIR)/tacky/xmpp/modules/disco.tcl | head -n 1)
# In the container git cannot see a worktree's git directory: docker/run.sh
# hands in what git says on the host (LIBTACKY_COMMIT, LIBTACKY_DESCRIBE).
RELEASE_COMMIT   ?= $(or $(LIBTACKY_COMMIT),$(shell git -C $(TACKY_DIR) rev-parse HEAD 2>/dev/null),unknown)
RELEASE_DESCRIBE ?= $(or $(LIBTACKY_DESCRIBE),$(shell git -C $(TACKY_DIR) describe --tags --long --always --dirty 2>/dev/null),unknown)
RELEASE_PLATFORM ?= linux-$(shell uname -m)
RELEASE_ABI      := $(shell sed -n 's/^\#define TACKY_ABI_VERSION *\([0-9][0-9]*\).*/\1/p' $(TACKY_DIR)/embed/tacky.h)
RELEASE_WIRE     := $(shell sed -n 's/^  "version": *\([0-9][0-9]*\).*/\1/p' $(TACKY_DIR)/schema/tacky.schema.json | head -n 1)
RELEASE_STAGE    := $(abspath _build/release-stage)
RELEASE_GLIBC_MAX ?= 2.34
RELEASE_HEADERS  := embed/tacky.h $(TACKY_CORE_DIR)/include/tacky_core.h $(TACKY_CORE_DIR)/include/tacky_ffi.h
RELEASE_DOCS     := LICENSE HANDBOOK.md CHANGELOG.md
# The browser's backend: one recipe for it, platforms/wasm.mk's, which
# anotherim-js's worker runs too.
RELEASE_WASM     := $(abspath _build/release-wasm)
WASM             ?= $(if $(shell command -v emcc 2>/dev/null),1,0)
# 1: RELEASE_WASM is there already (release-wasm, in the linux image).
WASM_BUILT       ?= 0
# The release archive, apart from dist/'s (above).
RELEASE_BUILD    := $(abspath $(BUILDDIR))/release
RELEASE_LIB      := $(RELEASE_BUILD)/lib$(LIB_NAME).a
RELEASE_TACKYD   := $(RELEASE_BUILD)/tackyd-json
# What a host links beside the archive (embed/tacky.h's hosts, the .pc's
# Libs.private).
RELEASE_LIBS_PRIVATE_linux   := -lpthread -ldl -lz -lm -lrt
RELEASE_LIBS_PRIVATE_windows := -lws2_32 -ladvapi32 -lcrypt32 -lnetapi32 -luserenv -liphlpapi -lbcrypt -lncrypt -lwinpthread -lssp -lntdll
RELEASE_LIBS_PRIVATE_android := -ldl -lz -lm -llog

# The Rust that built the archive's crates: a Linux host written in Rust
# links its own std beside the archive's, which works when both are the one
# toolchain (anotherim-js's build.rs says why), so the manifest says which.
RELEASE_RUSTC := $(shell rustc --version 2>/dev/null)
# The build switches the manifest records.
RELEASE_SWITCHES = --build MEDIA_BACKEND=$(MEDIA_BACKEND) --build CARGO_PROFILE=release \
    $(foreach w,OMEMO OLM OTR MTPROTO LIVEKIT MATRIXRTC,--build WITH_$(w)=$(WITH_$(w))) \
    --build 'PROTOCOLS=$(PROTOCOLS)' --build 'RUSTC=$(RELEASE_RUSTC)'
RELEASE_STAGE_ARGS = --version '$(RELEASE_VERSION)' --commit '$(RELEASE_COMMIT)' \
    --describe '$(RELEASE_DESCRIBE)' --abi '$(RELEASE_ABI)' --wire '$(RELEASE_WIRE)'
STAGE_PY = $(PYTHON3) $(TACKY_DIR)/tools/release/stage.py
PYTHON3 ?= python3
# DIR as DIR.tar.zst in its parent (tools/release/tarzst.py: zstd, or libzstd
# where the image has no zstd program).
TARZST = $(PYTHON3) $(TACKY_DIR)/tools/release/tarzst.py

.PHONY: release release-build release-wasm release-glibc release-android release-windows install fetch vendor wasm-core

## wasm-core: only tacky-core for wasm32-unknown-emscripten, release
##   (platforms/wasm.mk's lib/libtacky_core.a under dist/wasm)
wasm-core:
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) $(abspath dist/wasm)/lib/libtacky_core.a

# The parts, each a make of its own: the archive with the release profile
# into RELEASE_BUILD, the media library (webrtc), the browser backend.
release-build:
	@test -n '$(RELEASE_VERSION)' || { echo "release: no LibraryVersion in tacky/xmpp/modules/disco.tcl" >&2; exit 1; }
	@test -n '$(RELEASE_ABI)' -a -n '$(RELEASE_WIRE)' || { echo "release: no TACKY_ABI_VERSION in embed/tacky.h or no version in the schema" >&2; exit 1; }
	mkdir -p $(RELEASE_BUILD)
	$(MAKE) CARGO_PROFILE=release LIBOUT=$(RELEASE_LIB) lib
	$(MAKE) $(TACKYD_OBJ)
	$(CXX) -o $(RELEASE_TACKYD) $(TACKYD_OBJ) $(RELEASE_LIB) -pthread $(TCL_SYSLIBS) -lrt $(SIZE_LDFLAGS)
	strip -s $(RELEASE_TACKYD)
	$(if $(MEDIA_WEBRTC),$(MAKE) webrtc-lib)
	$(if $(filter 1,$(WASM)),$(if $(filter 1,$(WASM_BUILT)),,$(MAKE) release-wasm))

# The browser backend alone, which `make release` builds in the linux image
# before the rest in the EL9 one.
release-wasm:
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) WASM_OUT=$(RELEASE_WASM) WASM_PROFILE=release wasm

# The glibc the Linux files ask for, no newer than RELEASE_GLIBC_MAX.
release-glibc: release-build
	LIBS='$(RELEASE_LIBS_PRIVATE_linux)' $(TACKY_DIR)/tools/release/glibc-floor.sh $(RELEASE_GLIBC_MAX) \
	    $(RELEASE_TACKYD) $(RELEASE_LIB) $(if $(MEDIA_WEBRTC),$(WEBRTC_SO))

## release: the release packages and their SHA256SUMS in dist/release/ (the
##   header of release.mk lists them; WASM=0 without the browser backend),
##   the Linux ones built in the EL9 image and refused when they need a glibc
##   newer than RELEASE_GLIBC_MAX (2.34)
release: release-build release-glibc handbook
	rm -rf $(RELEASE_STAGE) $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-$(RELEASE_PLATFORM) $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-wasm
	mkdir -p $(RELEASE_DIR) $(RELEASE_STAGE)
	$(STAGE_PY) --root $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-$(RELEASE_PLATFORM) \
	    --platform $(RELEASE_PLATFORM) $(RELEASE_STAGE_ARGS) $(RELEASE_SWITCHES) \
	    --archive $(RELEASE_LIB) $(addprefix --header ,$(RELEASE_HEADERS)) \
	    $(if $(MEDIA_WEBRTC),--private $(WEBRTC_SO)) \
	    --schema schema/tacky.schema.json --scripts tacky \
	    $(if $(filter 1,$(WASM)),--wasm $(RELEASE_WASM)) \
	    $(addprefix --doc ,$(RELEASE_DOCS)) \
	    --libs-private '$(RELEASE_LIBS_PRIVATE_linux)'
	$(if $(filter 1,$(WASM)),$(STAGE_PY) --root $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-wasm \
	    --platform wasm32-emscripten $(RELEASE_STAGE_ARGS) $(RELEASE_SWITCHES) \
	    --schema schema/tacky.schema.json --wasm $(RELEASE_WASM) \
	    $(addprefix --doc ,$(RELEASE_DOCS)))
	for d in libtacky-$(RELEASE_VERSION)-$(RELEASE_PLATFORM) $(if $(filter 1,$(WASM)),libtacky-$(RELEASE_VERSION)-wasm); do \
	    $(TARZST) $(RELEASE_DIR) $$d $(RELEASE_DIR)/$$d.tar.zst || exit 1; done
	cp -f $(RELEASE_TACKYD) $(RELEASE_DIR)/tackyd-json-$(RELEASE_VERSION)-$(RELEASE_PLATFORM)
	cd $(RELEASE_DIR) && sha256sum $$(ls *.tar.zst tackyd-json-* 2>/dev/null) > SHA256SUMS
	@echo "$(RELEASE_DIR):"; ls -l $(RELEASE_DIR); cat $(RELEASE_DIR)/SHA256SUMS

## release-android, release-windows: the same package for the archive and
##   media library android-lib + webrtc-android, or docker-windows, left in
##   dist/ (libtacky-<ver>-android-arm64 / -windows-x86_64 and .tar.zst)
release-android:
	@for f in dist/libtacky-android.a dist/libtackymedia_webrtc-android.so dist/webrtc-android.jar; do \
	    test -f $$f || { echo "release-android: no $$f (make android-lib webrtc-android in the android image)" >&2; exit 1; }; done
	rm -rf $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-android-arm64
	$(STAGE_PY) --root $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-android-arm64 \
	    --platform android-arm64 $(RELEASE_STAGE_ARGS) $(RELEASE_SWITCHES) \
	    --archive dist/libtacky-android.a $(addprefix --header ,$(RELEASE_HEADERS)) \
	    --private dist/libtackymedia_webrtc-android.so --private dist/webrtc-android.jar \
	    --schema schema/tacky.schema.json $(addprefix --doc ,$(RELEASE_DOCS)) \
	    --libs-private '$(RELEASE_LIBS_PRIVATE_android)'
	$(TARZST) $(RELEASE_DIR) libtacky-$(RELEASE_VERSION)-android-arm64 $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-android-arm64.tar.zst
	cd $(RELEASE_DIR) && sha256sum $$(ls *.tar.zst tackyd-json-* 2>/dev/null) > SHA256SUMS

release-windows:
	@for f in dist/libtacky-win.a dist/libtackymedia_webrtc-win.dll; do \
	    test -f $$f || { echo "release-windows: no $$f (make docker-windows)" >&2; exit 1; }; done
	rm -rf $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-windows-x86_64
	$(STAGE_PY) --root $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-windows-x86_64 \
	    --platform windows-x86_64 $(RELEASE_STAGE_ARGS) $(RELEASE_SWITCHES) \
	    --archive dist/libtacky-win.a $(addprefix --header ,$(RELEASE_HEADERS)) \
	    --private dist/libtackymedia_webrtc-win.dll \
	    --schema schema/tacky.schema.json $(addprefix --doc ,$(RELEASE_DOCS)) \
	    --libs-private '$(RELEASE_LIBS_PRIVATE_windows)'
	$(TARZST) $(RELEASE_DIR) libtacky-$(RELEASE_VERSION)-windows-x86_64 $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-windows-x86_64.tar.zst
	cd $(RELEASE_DIR) && sha256sum $$(ls *.tar.zst tackyd-json-* 2>/dev/null) > SHA256SUMS

# ---------------------------------------------------------------------------
# Installing: the same tree as the package, under DESTDIR into PREFIX, with
# the .pc and the CMake file naming PREFIX. PREFIX is tcl.mk's own name
# for the Tcl it builds under BUILDDIR, so the Makefile takes a PREFIX given
# on the command line for this one (INSTALL_PREFIX) and keeps it from every
# make below it; DESTDIR the same way (INSTALL_DESTDIR), which the
# sub-builds' own install steps would read. LIBDIR is $(PREFIX)/lib unless given (/usr/lib64 on a
# multilib distribution); it has to be under PREFIX.
INSTALL_PREFIX ?= /usr/local
LIBDIR         ?= $(INSTALL_PREFIX)/lib
INSTALL_DESTDIR ?=

## install: build what is missing (the release archive, the media library;
##   the browser backend with WASM=1), then install it into
##   $(DESTDIR)$(PREFIX) (PREFIX=/usr/local, LIBDIR=$(PREFIX)/lib); a
##   distribution's package runs `make release-build` and then this
install: release-build
	$(STAGE_PY) --root '$(INSTALL_DESTDIR)$(INSTALL_PREFIX)' --prefix '$(INSTALL_PREFIX)' --libdir '$(LIBDIR)' \
	    --platform $(RELEASE_PLATFORM) $(RELEASE_STAGE_ARGS) $(RELEASE_SWITCHES) \
	    --archive $(RELEASE_LIB) $(addprefix --header ,$(RELEASE_HEADERS)) \
	    $(if $(MEDIA_WEBRTC),--private $(WEBRTC_SO)) \
	    --schema schema/tacky.schema.json --scripts tacky \
	    $(if $(filter 1,$(WASM)),--wasm $(RELEASE_WASM)) \
	    $(addprefix --doc ,$(RELEASE_DOCS)) --libs-private '$(RELEASE_LIBS_PRIVATE_linux)'
	@echo "libtacky $(RELEASE_VERSION) installed into $(INSTALL_DESTDIR)$(INSTALL_PREFIX)"

# ---------------------------------------------------------------------------
# Building with no network. Every download the build makes is a pinned,
# checksummed file: Tcl and tcllib (tcl.mk, DEPSDIR), LibreSSL and SQLCipher
# (deps.mk), the crates of every Cargo.lock (CARGO_HOME), and on a webrtc
# build the libwebrtc prebuilt, Chromium's clang and the libc++ sources
# (tacky-media's webrtc.mk, WEBRTC_DIR). `make fetch` makes all of them;
# OFFLINE=1 then turns a missing one into a named error (TCL_OFFLINE) and
# keeps cargo off the network (CARGO_NET_OFFLINE). The browser backend
# needs emsdk, a toolchain, not a download.

## fetch: every download the build makes, ahead of it (into DEPSDIR, the
##   LibreSSL and SQLCipher trees, CARGO_HOME and WEBRTC_DIR); then
##   OFFLINE=1 builds with no network
FETCH_CRATES := $(sort $(dir $(wildcard $(TACKY_DIR)/tacky-*/Cargo.lock)) $(TACKY_DIR)/tools/api/rust/)
fetch:
	$(MAKE) -f $(TACKY_DIR)/tcl.mk download
	$(MAKE) $(LIBRESSL_TAR) $(SQLCIPHER_TAR)
	for d in $(FETCH_CRATES); do $(CARGO) fetch --locked --manifest-path $$d/Cargo.toml || exit 1; done
	$(if $(MEDIA_WEBRTC),$(TACKY_MEDIA_MAKE) webrtc-fetch)

## vendor: dist/release/libtacky-<ver>-vendor.tar.zst -- what `fetch`
##   downloaded, laid out as a build from this clone (HOST=1) looks for it:
##   unpacked over a source tree, `make HOST=1 OFFLINE=1 CARGO_HOME=$$PWD/_build/cargo release-build`
##   needs no network (the webrtc prebuilt's tarballs and the libc++ trees
##   gitiles serves unpacked, about 400 MB; VENDOR_WEBRTC=0 leaves them out)
VENDOR_WEBRTC ?= 1
VENDOR_STAGE  := $(abspath _build/vendor-stage)
vendor: fetch
	rm -rf $(VENDOR_STAGE) && mkdir -p $(VENDOR_STAGE)/_build/deps $(VENDOR_STAGE)/_build/libressl $(VENDOR_STAGE)/_build/sqlcipher $(VENDOR_STAGE)/_build/cargo
	cp $(DEPSDIR)/*.tar.gz $(VENDOR_STAGE)/_build/deps/
	cp $(LIBRESSL_TAR) $(VENDOR_STAGE)/_build/libressl/
	cp $(SQLCIPHER_TAR) $(VENDOR_STAGE)/_build/sqlcipher/
	cp -R $${CARGO_HOME:-$$HOME/.cargo}/registry $(VENDOR_STAGE)/_build/cargo/
	rm -rf $(VENDOR_STAGE)/_build/cargo/registry/src
	$(if $(and $(MEDIA_WEBRTC),$(filter 1,$(VENDOR_WEBRTC))),set -e; for r in $(WEBRTC_DIR)/*/download; do \
	    r=$${r%/download}; v=$(VENDOR_STAGE)/_build/webrtc/$${r##*/}; mkdir -p $$v; \
	    for d in download libcxx libcxxabi buildtools-libcxx; do cp -R $$r/$$d $$v/; done; done)
	mkdir -p $(RELEASE_DIR)
	$(TARZST) $(VENDOR_STAGE) _build $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-vendor.tar.zst
	rm -rf $(VENDOR_STAGE)
	cd $(RELEASE_DIR) && sha256sum $$(ls *.tar.zst tackyd-json-* 2>/dev/null) > SHA256SUMS
	@ls -l $(RELEASE_DIR)/libtacky-$(RELEASE_VERSION)-vendor.tar.zst
