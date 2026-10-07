# release.mk -- the release archives of libtacky (included by the Makefile).
#
#   make release      -> dist/release/: what a frontend may consume instead of
#                        building (ARCHITECTURE.md §9.1 in the workspace)
#
#   libtacky-<ver>-linux-x86_64.tar.gz  lib/libtacky.a (the interpreter, the
#                        script tree as a zipfs image, every extension, the
#                        Rust core, OMEMO and LibreSSL; on a webrtc build the
#                        media binding too) and include/ (tacky.h, the
#                        three-function host ABI; tacky_stream.h and
#                        tacky_ffi.h, the Rust core's C ABI) and, on a
#                        MEDIA_BACKEND=webrtc build (the default, whose
#                        `media` builds it), lib/libtackymedia_webrtc.so,
#                        the media library the archive's binding opens
#                        beside the executable; a datachannel build's
#                        binding (_build/ext/tackymedia, with
#                        libtackymedia) is not in it; HANDBOOK.md beside
#                        LICENSE
#   tackyd-json-<ver>-linux-x86_64      the daemon, one static executable
#   libtacky-<ver>-wasm.tar.gz          the backend for the browser, as
#                        platforms/wasm.mk builds it (dist/wasm): lib/ (Tcl,
#                        our packages with the sqlite3 package *without* the
#                        codec, the ratchet, libcrypto, the release Rust core
#                        with its browser stream, panic=abort), include/, fs/
#                        (the preloaded tree), VERSION and HANDBOOK.md -- the
#                        same directory anotherim-js's worker links
#   SHA256SUMS                          of the three
#
# `dist` stays what it has always been, the archive alone (dist/libtacky.a,
# which the clients' builds link), so a client build does not pay for the
# daemon and the wasm floor; `release` is the step a release job runs.
# The Android, iOS and Windows archives are platforms/*.mk's (android-lib,
# ios-lib, win-lib) and join a release from the images that build them.

RELEASE_DIR     ?= dist/release
RELEASE_VERSION ?= $(shell git -C $(TACKY_DIR) describe --tags --always --dirty 2>/dev/null || echo unknown)
RELEASE_STAGE   := $(abspath _build/release-stage)

RELEASE_HEADERS := embed/tacky.h $(TACKY_CORE_DIR)/include/tacky_stream.h $(TACKY_CORE_DIR)/include/tacky_ffi.h
# The browser's backend: one recipe for it, platforms/wasm.mk's, which
# anotherim-js's worker runs too (until 2026-09-29 this file built its own
# release core and the worker a debug one: two recipes for one artifact).
RELEASE_WASM    := $(abspath _build/release-wasm)

.PHONY: release wasm-core

## wasm-core: only tacky-core for wasm32-unknown-emscripten, release
##   (platforms/wasm.mk's lib/libtacky_core.a under dist/wasm)
wasm-core:
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) $(abspath dist/wasm)/lib/libtacky_core.a

## release: the release archives and their SHA256SUMS in dist/release/
release: dist/lib$(LIB_NAME).a dist/tackyd-json handbook
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) WASM_OUT=$(RELEASE_WASM) WASM_PROFILE=release wasm
	rm -rf $(RELEASE_STAGE) $(RELEASE_DIR)
	mkdir -p $(RELEASE_DIR)
	@set -e; v=$(RELEASE_VERSION); \
	 n=libtacky-$$v-linux-x86_64; d=$(RELEASE_STAGE)/$$n; \
	 mkdir -p $$d/lib $$d/include; \
	 cp dist/lib$(LIB_NAME).a $$d/lib/; cp $(RELEASE_HEADERS) $$d/include/; \
	 if [ -f $(WEBRTC_SO) ]; then cp $(WEBRTC_SO) $$d/lib/; fi; \
	 cp LICENSE dist/HANDBOOK.md $$d/; \
	 tar -C $(RELEASE_STAGE) --sort=name --owner=0 --group=0 --numeric-owner -czf $(RELEASE_DIR)/$$n.tar.gz $$n; \
	 cp dist/tackyd-json $(RELEASE_DIR)/tackyd-json-$$v-linux-x86_64; \
	 n=libtacky-$$v-wasm; d=$(RELEASE_STAGE)/$$n; \
	 mkdir -p $$d; cp -R $(RELEASE_WASM)/. $$d/; cp LICENSE dist/HANDBOOK.md $$d/; \
	 tar -C $(RELEASE_STAGE) --sort=name --owner=0 --group=0 --numeric-owner -czf $(RELEASE_DIR)/$$n.tar.gz $$n
	cd $(RELEASE_DIR) && sha256sum * > SHA256SUMS
	@echo "$(RELEASE_DIR):"; ls -l $(RELEASE_DIR); cat $(RELEASE_DIR)/SHA256SUMS
