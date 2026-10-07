# mk/media.mk -- the one native media backend MEDIA_BACKEND names
# (tacky-media's libtackymedia_webrtc or libtackymedia, under the one
# binding ext/tackymedia), and LibreSSL, which since tacky-crypto arrived is
# only libdatachannel's crypto library (TACKY_MEDIA_MAKE hands it the
# prefix). Reached only through mk/floor.mk, after mk/ext.mk, whose EXT_DIR
# and EXT_SRC the media binding builds into, and before mk/tests.mk, whose
# test-tacky needs WEBRTC_SO.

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

.PHONY: libressl test-media test-media-webrtc test-libressl

## media: the one media backend MEDIA_BACKEND names, under the one binding
##   ext/tackymedia in _build/ext/tackymedia -- webrtc: libtackymedia_webrtc.so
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
TACKYMEDIA_SRC         := $(EXT_SRC)/tackymedia
TACKYMEDIA_DIR         := $(EXT_DIR)/tackymedia
# Tk 9's headers and stub library, for tackymedia::view (the Tk photo sink):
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
	 || { echo "mk/media.mk: $(TACKY_MEDIA_LIBDC) is not checked out (libtackymedia's libdatachannel); on the host:"; \
	      echo "    git submodule update --init --recursive $(TACKY_MEDIA_LIBDC)"; exit 1; }

## tacky-media: the binding tackymedia::rtc (ext/tackymedia/tackymedia.c)
##   into _build/ext/tackymedia (MEDIA_BACKEND=datachannel's `media`):
##   tacky-media's `install` first, through its own make, against the
##   tree's LibreSSL (its make decides what of that is up to date); the
##   binding is linked against the libtackymedia it staged, which lands
##   beside it with its libdatachannel (RUNPATH $ORIGIN, so the directory
##   moves as a unit). tackymedia::view, the Tk viewer of a frame stream,
##   where Tk's headers are. The directory is made afresh: a webrtc build's
##   binding is another file of the same name.
tacky-media: tacky-media-checkout $(LIBRESSL_LIB)
	$(TACKY_MEDIA_MAKE) install PREFIX=$(TACKY_MEDIA_STAGE)
	rm -rf $(TACKYMEDIA_DIR) && mkdir -p $(TACKYMEDIA_DIR)
	cp -a $(TACKY_MEDIA_STAGE)/lib/libtackymedia.so* $(TACKY_MEDIA_STAGE)/lib/libdatachannel.so* $(TACKYMEDIA_DIR)/
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_MEDIA_STAGE)/include -o $(TACKYMEDIA_DIR)/tackymedia.so \
	    $(TACKYMEDIA_SRC)/tackymedia.c -L$(TACKY_MEDIA_STAGE)/lib -ltackymedia -ldl $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN'
	$(if $(TACKYMEDIA_VIEW),$(CC) $(TCLEXT_CFLAGS) -DUSE_TK_STUBS -shared -I$(TK9_INCLUDE) \
	    -I$(TACKY_MEDIA_DIR)/rtc-mv/include -o $(TACKYMEDIA_VIEW) $(TACKYMEDIA_SRC)/view.c \
	    $(TACKY_MEDIA_RTCMV_TREE)/librtcmv.a $(TK9_STUB) $(TCL9_STUB) -lpthread,\
	    @echo "tacky-media: no $(TK9_INCLUDE)/tk.h: tackymedia::view (the Tk viewer) is not built")
	$(call tackymedia_pkgindex,$(TACKYMEDIA_DIR))

# A tackymedia directory's index: the viewer only where it was built.
#   $(call tackymedia_pkgindex,DIR)
define tackymedia_pkgindex
	printf '%s\n' \
	    'package ifneeded tackymedia::rtc 0.1 [list load [file join $$dir tackymedia[info sharedlibextension]] Tackymedia]' \
	    'if {[file exists [file join $$dir tackymedia_view[info sharedlibextension]]]} {' \
	    '    package ifneeded tackymedia::view 0.1 [list load [file join $$dir tackymedia_view[info sharedlibextension]] Tackymediaview]' \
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

## webrtc: MEDIA_BACKEND=webrtc's `media`: tacky-media's webrtc lane
##   (its webrtc.mk: the pinned libwebrtc prebuilt, Chromium's clang and the
##   libc++ sources fetched by checksum into WEBRTC_DIR/<release>, staged,
##   webrtc/ built), its library copied to WEBRTC_SO and described
##   (webrtc-verify: its exports, what it needs, its glibc floor); then the
##   binding with no implementation linked in (-DTACKYMEDIA_NO_LINKED: every
##   open names the library by path) into _build/ext/tackymedia, made
##   afresh as `tacky-media` makes it. libtacky.a merges the same binding
##   (the Makefile). Nothing on another build, where it would put this
##   binding in place of the one linked against libtackymedia.
WEBRTC_SO ?= $(TACKY_DIR)/dist/libtackymedia_webrtc.so
ifeq ($(MEDIA_WEBRTC),)
webrtc:
	@echo "webrtc: MEDIA_BACKEND is $(MEDIA_BACKEND), not webrtc"
else
webrtc:
	$(TACKY_MEDIA_MAKE) webrtc
	mkdir -p $(dir $(WEBRTC_SO))
	cp -f $(TACKY_MEDIA_BUILD)/webrtc/libtackymedia_webrtc.so $(WEBRTC_SO)
	$(TACKY_MEDIA_MAKE) webrtc-verify
	rm -rf $(TACKYMEDIA_DIR) && mkdir -p $(TACKYMEDIA_DIR)
	$(CC) $(TCLEXT_CFLAGS) -DTACKYMEDIA_NO_LINKED -shared -I$(TACKY_MEDIA_DIR)/include \
	    -o $(TACKYMEDIA_DIR)/tackymedia.so $(TACKYMEDIA_SRC)/tackymedia.c -ldl $(TCL9_STUB)
	$(call tackymedia_pkgindex,$(TACKYMEDIA_DIR))
endif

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
	        echo "  An archive from another compiler mislinks into executables (mk/media.mk, libressl-toolchain-check)."; \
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

## test-media: MEDIA_BACKEND=tacky-media's suites -- tacky-media's
##   `make test` (its C ctest programs, against the same build tree: the
##   engines on rtc-ma's null backend and rtc-mv's test camera,
##   libtackymedia's loopback and the header's contract), then the
##   binding's (ext/tackymedia/tests/test_tackymedia.tcl: every command and
##   every event's shape over the linked libtackymedia, a loopback call
##   over the null-backend build loaded by path, the refusals, and paths
##   that are not an implementation), on the test camera (RTCMV_CAMERA=test),
##   and the Tk viewer's under xvfb-run where the viewer was built. The Tcl
##   media suites under tests/taco (test-tacky) run against the same
##   extension.
XVFB_RUN := $(shell command -v xvfb-run 2>/dev/null)
test-media: tacky-media tacky-media-testnull
	$(TACKY_MEDIA_MAKE) test
	RTCMV_CAMERA=test TACKYMEDIA_TESTNULL=$(TACKY_MEDIA_TESTNULL) \
	    $(TCLSH9) $(TACKYMEDIA_SRC)/tests/test_tackymedia.tcl $(TACKYMEDIA_DIR)
	$(if $(and $(TACKYMEDIA_VIEW),$(XVFB_RUN)),RTCMV_CAMERA=test $(XVFB_RUN) -a wish9.0 \
	    $(TACKYMEDIA_SRC)/tests/test_view.tcl $(TACKYMEDIA_DIR),\
	    @echo "test-media: the Tk viewer's suite needs tackymedia::view built (Tk's headers) and xvfb-run")

## test-media-webrtc: MEDIA_BACKEND=webrtc's suites -- tacky-media's
##   test-webrtc: webrtc/'s C++ unit tests (the camera fan-out, the
##   microphone gain, the receive budget), then test_contract_webrtc and
##   test_tacky_media_shared_webrtc, the header's contract program that
##   test-media runs against libtackymedia, here against
##   libtackymedia_webrtc.so on libwebrtc's dummy audio and synthetic
##   camera. Those programs are built in libtackymedia's CMake project, so
##   the goal builds libtackymedia too (libdatachannel checked out, against
##   the tree's LibreSSL). The Tcl media suites under tests/taco (test-tacky)
##   then run over the same library through the binding. Skips with a note
##   when WEBRTC_SO is not built (`make webrtc` fetches the pinned libwebrtc
##   and its clang: not something a test should start).
test-media-webrtc:
	@test -f $(WEBRTC_SO) || $(call skip,$(WEBRTC_SO) is not built (make webrtc)); \
	 set -e; \
	 $(MAKE) -f $(firstword $(MAKEFILE_LIST)) tacky-media-checkout libressl; \
	 $(TACKY_MEDIA_MAKE) test-webrtc

## test-libressl: what patches/libressl-*.patch fix, against the LibreSSL the
##   tree links (tests/c/test_libressl_dtls_mtu.c: a DTLS handshake nobody
##   answers, with a BIO like libdatachannel's, outlives its third retransmission;
##   unpatched, LibreSSL _exit(1)s the process there). About 7 s of timers.
test-libressl: $(LIBRESSL_LIB)
	mkdir -p $(LIBRESSL_BUILD)/tests
	$(CC) -o $(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu $(TACKY_DIR)/tests/c/test_libressl_dtls_mtu.c \
	    -I$(LIBRESSL_PREFIX)/include $(LIBRESSL_PREFIX)/lib/libssl.a $(LIBRESSL_PREFIX)/lib/libcrypto.a -lpthread
	$(LIBRESSL_BUILD)/tests/test_libressl_dtls_mtu
