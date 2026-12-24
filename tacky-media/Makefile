# tacky-media -- a WebRTC media stack as a C library: libdatachannel
# (patched, shared), Opus and libvpx (fetched by checksum, bundled
# statically), the audio engine rtc-ma and the video engine rtc-mv, behind
# include/tacky_media.h:
#
#   make lib         libtackymedia.so.1 and libtackymedia.a into BUILD_DIR/tacky_media
#   make install     PREFIX=... : the library, libdatachannel, tacky_media.h, tacky_media.pc
#   make test        the engines' ctest suites and libtackymedia's
#   make webrtc      libtackymedia_webrtc.so, tacky_media.h over a prebuilt
#                    libwebrtc (webrtc.mk; opt-in: it fetches 1.4 GB)
#
# A host binds tacky_media.h once, against what `install` stages, and loads
# either implementation by path.
# win-lib cross-builds libtackymedia as a Windows x64 DLL (MinGW-w64).
#
#   make help        the goals, the variables and where each goal runs

TACKY_MEDIA_DIR   := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# ---------------------------------------------------------------------------
# Where make runs (the user, 2026-10-05: "the tacky-media should be built also in
# containers for anything but mac"), as libtacky's own Makefile does it. On a
# Linux host, `make <goals>` starts this repository's build image
# (docker/linux.Dockerfile, built by docker/run.sh when it is missing or
# stale) and runs the same goals with the same command-line variables there,
# through docker/in-image.sh (one make per goal, the tree under
# _build/linux); the win-* goals go to the windows image
# (docker/windows.Dockerfile) instead, the tree under _build/windows.
# README.md, "Building", says more.
#
# Never from inside a container or a make: libtacky's build calling this
# make from its own image (LIBTACKY_IN_CONTAINER) or as a sub-make
# (MAKELEVEL > 0) is already where it should be, and so is every make
# docker/run.sh starts (TACKY_MEDIA_IN_CONTAINER). Really on the host: help, and
# everything on macOS (uname Darwin: a container engine there runs Linux,
# and the Mac's extensions are the Mac's). HOST=1 runs everything here, for a
# Linux machine set up to build without containers.
IN_CONTAINER  := $(or $(TACKY_MEDIA_IN_CONTAINER),$(LIBTACKY_IN_CONTAINER),$(ANOTHERIM_IN_CONTAINER),$(wildcard /.dockerenv),$(wildcard /run/.containerenv))
HOST_OS       := $(shell uname -s 2>/dev/null)
HOST_GOALS    := help docs
WINDOWS_GOALS := win-lib win-engines win-libressl win-libdatachannel win-codecs win-verify win-clean \
                 win-webrtc win-webrtc-stage win-webrtc-fetch
GOALS         := $(or $(MAKECMDGOALS),help)
ON_HOST       := $(or $(IN_CONTAINER),$(HOST),$(filter Darwin,$(HOST_OS)),$(filter-out 0,$(MAKELEVEL)))
DELEGATE      := $(if $(ON_HOST),,$(filter-out $(HOST_GOALS),$(GOALS)))

ifneq ($(DELEGATE),)
ifneq ($(and $(filter $(WINDOWS_GOALS),$(GOALS)),$(filter-out $(WINDOWS_GOALS),$(GOALS))),)
$(error the windows goals ($(filter $(WINDOWS_GOALS),$(GOALS))) run in their own image: ask for them alone)
endif
# The command line's variables, each as one quoted word.
DELEGATE_VARS := $(strip $(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $v)),'$v=$(subst ','\'',$(value $v))')))

.PHONY: $(GOALS) in-container
$(GOALS): in-container ; @:
in-container:
ifneq ($(filter $(WINDOWS_GOALS),$(GOALS)),)
	@$(TACKY_MEDIA_DIR)/docker/run.sh windows docker/in-image.sh $(GOALS) $(DELEGATE_VARS)
else
	@$(TACKY_MEDIA_DIR)/docker/run.sh docker/in-image.sh $(GOALS) $(DELEGATE_VARS)
endif

else

# ---- what a caller sets --------------------------------------------------
# Every tree is a `?=` a caller may move, made absolute here: cmake and the
# copy steps run in other directories, and make matches a prerequisite to a
# rule by its text.
BUILD_DIR     ?= $(TACKY_MEDIA_DIR)/_build
override BUILD_DIR := $(abspath $(BUILD_DIR))
DL_DIR        ?= $(BUILD_DIR)/dl
override DL_DIR := $(abspath $(DL_DIR))
COV_DIR       ?= $(BUILD_DIR)/cov
override COV_DIR := $(abspath $(COV_DIR))
# The crypto library libdatachannel's DTLS-SRTP is built against: a prefix
# with lib/libssl.a, lib/libcrypto.a and include/ (libtacky passes its
# LibreSSL). `own`: LibreSSL built here from its pinned tarball (`make
# libressl`, into BUILD_DIR/libressl/prefix) -- the default in the container,
# whose image carries no OpenSSL. Empty (the default on the host): cmake's
# own find_package(OpenSSL), the system's.
LIBRESSL_OWN_PREFIX := $(BUILD_DIR)/libressl/prefix
LIBRESSL_PREFIX ?= $(if $(TACKY_MEDIA_IN_CONTAINER),own)
override LIBRESSL_PREFIX := $(if $(filter own,$(LIBRESSL_PREFIX)),$(LIBRESSL_OWN_PREFIX),$(if $(LIBRESSL_PREFIX),$(abspath $(LIBRESSL_PREFIX))))
JOBS          ?= $(shell nproc 2>/dev/null || echo 4)
CMAKE         ?= cmake
NINJA         ?= ninja
CTEST         ?= ctest
GCOV          ?= gcov
PYTHON3       ?= python3
BUILD_TYPE    ?= Release
# OFFLINE=1 (or libtacky's TCL_OFFLINE=1): a tarball missing from DL_DIR is
# a named error, not a download.
OFFLINE       ?= $(TCL_OFFLINE)

# ---- the pinned sources --------------------------------------------------
# libdatachannel is the submodule third_party/libdatachannel (v0.24.6);
# Opus and libvpx are release tarballs, fetched by version and checksum.
LIBDC_SRC     := $(TACKY_MEDIA_DIR)/third_party/libdatachannel
OPUS_VER      := 1.6.1
OPUS_URL      := https://downloads.xiph.org/releases/opus/opus-$(OPUS_VER).tar.gz
OPUS_TAR      := $(DL_DIR)/opus-$(OPUS_VER).tar.gz
OPUS_SHA256   := 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
# libvpx (VP8) for rtc-mv. Its configure wants nasm or yasm for the x86
# assembly; without either the C-only `generic-gnu` target builds, slower.
VPX_VER       := 1.15.2
VPX_URL       := https://github.com/webmproject/libvpx/archive/refs/tags/v$(VPX_VER).tar.gz
VPX_TAR       := $(DL_DIR)/libvpx-$(VPX_VER).tar.gz
VPX_SHA256    := 26fcd3db88045dee380e581862a6ef106f49b74b6396ee95c2993a260b4636aa
VPX_TARGET    ?= $(if $(shell command -v nasm yasm 2>/dev/null),,generic-gnu)

# LibreSSL, for LIBRESSL_PREFIX=own and for the Windows build: libtacky's
# pin, and its patch (patches/libressl-*.patch).
LIBRESSL_VER    := 4.4.1
LIBRESSL_URL    := https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_TAR    := $(DL_DIR)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SHA256 := 290cdf1b53c086255dc302f118b98602a444e9ae6d11e9bfdd8c9b1b60aa3a22
LIBRESSL_PATCHES := $(sort $(wildcard $(TACKY_MEDIA_DIR)/patches/libressl-*.patch))

# ---- our sources ---------------------------------------------------------
# The engines. So an edit rebuilds them: cmake's own graph only helps once
# make has decided to run it at all.
RTCMA_SRC     := $(TACKY_MEDIA_DIR)/rtc-ma
RTCMV_SRC     := $(TACKY_MEDIA_DIR)/rtc-mv
RTCMA_SRCS    := $(wildcard $(RTCMA_SRC)/*/*.c $(RTCMA_SRC)/*/*.h)
RTCMV_SRCS    := $(wildcard $(RTCMV_SRC)/*/*.c $(RTCMV_SRC)/*/*.h)
TACKY_MEDIA_SRCS    := $(TACKY_MEDIA_DIR)/CMakeLists.txt $(wildcard $(TACKY_MEDIA_DIR)/src/*.c $(TACKY_MEDIA_DIR)/include/*.h $(TACKY_MEDIA_DIR)/cmake/*)
LIBDC_PATCHES := $(sort $(wildcard $(TACKY_MEDIA_DIR)/patches/libdatachannel-*.patch))

# ---- the build tree ------------------------------------------------------
# The engines' cmake trees, configured once each, and what comes out of
# them: the archives libtackymedia links.
RTCMA_TREE    := $(BUILD_DIR)/rtcma
RTCMV_TREE    := $(BUILD_DIR)/rtcmv
RTCMA_LIB     := $(RTCMA_TREE)/librtcma.a
RTCMV_LIB     := $(RTCMV_TREE)/librtcmv.a
RTCMA_STAMP   := $(RTCMA_TREE)/.configured
RTCMV_STAMP   := $(RTCMV_TREE)/.configured
RTC_PREFIX    := $(BUILD_DIR)/prefix
LIBDC_CONFIG  := $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_STATIC_PREFIX := $(BUILD_DIR)/static/prefix
LIBDC_STATIC_CONFIG := $(LIBDC_STATIC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_BUILD_SRC   := $(BUILD_DIR)/libdatachannel-src
LIBDC_BUILD_STAMP := $(LIBDC_BUILD_SRC)/.tacky-media-patched
OPUS_SRC      := $(BUILD_DIR)/opus-$(OPUS_VER)
VPX_SRC       := $(BUILD_DIR)/libvpx-$(VPX_VER)

# CMake 4 refuses projects whose cmake_minimum_required predates 3.5, and the
# libdatachannel submodules and opus do. The env form reaches the
# ExternalProject sub-builds too, where a -D flag would not.
CMAKE_ENV     := CMAKE_POLICY_VERSION_MINIMUM=3.5

# The crypto library, as FindOpenSSL's own cache variables, set outright: with
# OPENSSL_ROOT_DIR alone a tree configured earlier keeps the paths it cached.
ifneq (,$(LIBRESSL_PREFIX))
LIBRESSL_LIB  := $(LIBRESSL_PREFIX)/lib/libssl.a
SSL_CMAKE_FLAGS := -DOPENSSL_ROOT_DIR=$(LIBRESSL_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(LIBRESSL_PREFIX)/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(LIBRESSL_PREFIX)/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(LIBRESSL_PREFIX)/lib/libssl.a
export OPENSSL_ROOT_DIR    := $(LIBRESSL_PREFIX)
export OPENSSL_LIB_DIR     := $(LIBRESSL_PREFIX)/lib
export OPENSSL_INCLUDE_DIR := $(LIBRESSL_PREFIX)/include
export PKG_CONFIG_PATH     := $(LIBRESSL_PREFIX)/lib/pkgconfig$(if $(PKG_CONFIG_PATH),:$(PKG_CONFIG_PATH))
endif

# The test binaries carry no RUNPATH; libdatachannel is shared from the prefix.
TEST_LDPATH    = LD_LIBRARY_PATH=$(RTC_PREFIX)/lib$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH))

.DEFAULT_GOAL := help
.PHONY: help sources engines libdatachannel libdatachannel-static codecs libressl \
        lib install test test-audio test-video test-tacky-media \
        coverage coverage-build coverage-run coverage-report \
        docs clean distclean

## help: this list (always on the host)
## docs: README.md's generated tables -- the components' code, test and
##   coverage figures and the test suites (tools/stats.py --readme); with
##   COV=<dir> the coverage column is taken from that `make coverage` run
##   (e.g. COV=_build/linux/cov), else the README's last figures are kept.
##   Always on the host; DOCS_CHECK=1 only checks that README.md is current
docs:
	$(PYTHON3) $(TACKY_MEDIA_DIR)/tools/stats.py --readme $(if $(COV),--cov $(COV)) $(if $(DOCS_CHECK),--check) $(TACKY_MEDIA_DIR)
help:
	@echo "tacky-media -- a WebRTC media stack as a C library (libtackymedia, tacky_media.h)"
	@echo
	@echo "where the goals run:"
	@echo "  Linux host   every goal but help in this repository's build image tacky-media-build:linux"
	@echo "               (docker/run.sh docker/in-image.sh <goal>, the tree under _build/linux);"
	@echo "               the win-* goals in tacky-media-build:windows (docker/run.sh windows,"
	@echo "               the tree under _build/windows). HOST=1 runs them here instead."
	@echo "  macOS host   every goal here, on the host (Xcode's toolchain)"
	@echo "  a container, or a make called by another make (libtacky's): every goal here"
	@echo "  now: $(if $(ON_HOST),$(if $(IN_CONTAINER),in a container,$(if $(filter Darwin,$(HOST_OS)),on the macOS host,$(if $(HOST),on the host (HOST=1),on the host (a sub-make)))),on a $(HOST_OS) host: goals go to the container)"
	@echo
	@echo "goals:"
	@sed -n 's/^## \{0,1\}/  /p' $(TACKY_MEDIA_DIR)/Makefile $(TACKY_MEDIA_DIR)/webrtc.mk
	@echo
	@echo "variables (now):"
	@echo "  BUILD_DIR=$(BUILD_DIR)"
	@echo "  DL_DIR=$(DL_DIR)"
	@echo "  COV_DIR=$(COV_DIR)"
	@echo "  LIBRESSL_PREFIX=$(if $(LIBRESSL_PREFIX),$(LIBRESSL_PREFIX)$(if $(filter $(LIBRESSL_OWN_PREFIX),$(LIBRESSL_PREFIX)), (own: make libressl)),(empty: the system's OpenSSL))"
	@echo "  WIN_BUILD_DIR=$(WIN_BUILD_DIR) W_LIB_DIR=$(W_LIB_DIR)"
	@echo "  JOBS=$(JOBS) BUILD_TYPE=$(BUILD_TYPE) VPX_TARGET=$(if $(VPX_TARGET),$(VPX_TARGET),(native))"
	@echo "  CMAKE=$(CMAKE) NINJA=$(NINJA) CTEST=$(CTEST) GCOV=$(GCOV)"
	@echo "  WEBRTC_PREBUILT=$(WEBRTC_PREBUILT)"
	@echo "  WEBRTC_SRC=$(WEBRTC_SRC) WEBRTC_CMAKE_FLAGS=$(WEBRTC_CMAKE_FLAGS)"

# ---- sources -------------------------------------------------------------
# Every download one way: curl -f, into <target>.part, checked, and only then
# moved to the name the unpack rules look for, so a download that fails its
# checksum never becomes a tarball the next run builds.
#   $(call fetch,URL,SHA256)
define fetch
	@if [ "$(OFFLINE)" = 1 ]; then \
	    echo "tacky-media: OFFLINE=1, but $@ is not there: the offline build's sources lack it" >&2; exit 1; fi
	mkdir -p $(@D)
	rm -f $@.part
	curl -fsSL -o $@.part $(1)
	echo "$(2)  $@.part" | sha256sum -c --quiet - || { rm -f $@.part; exit 1; }
	mv $@.part $@
endef

##
## sources: fetch the Opus and libvpx tarballs into DL_DIR, checksum checked
sources: $(OPUS_TAR) $(VPX_TAR)

$(OPUS_TAR):
	$(call fetch,$(OPUS_URL),$(OPUS_SHA256))
$(VPX_TAR):
	$(call fetch,$(VPX_URL),$(VPX_SHA256))

## codecs: unpack Opus and libvpx into BUILD_DIR (checked again first)
codecs: $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure

$(OPUS_SRC)/CMakeLists.txt: $(OPUS_TAR)
	@echo "$(OPUS_SHA256)  $(OPUS_TAR)" | sha256sum -c --quiet -
	rm -rf $(OPUS_SRC)
	mkdir -p $(BUILD_DIR)
	tar xzf $(OPUS_TAR) -C $(BUILD_DIR)
	touch $@

$(VPX_SRC)/configure: $(VPX_TAR)
	@echo "$(VPX_SHA256)  $(VPX_TAR)" | sha256sum -c --quiet -
	rm -rf $(VPX_SRC)
	mkdir -p $(BUILD_DIR)
	tar xzf $(VPX_TAR) -C $(BUILD_DIR)
	touch $@

# libdatachannel is the pinned submodule; a clone that skipped it gets the
# command rather than a cmake error three directories deep.
$(LIBDC_SRC)/CMakeLists.txt:
	@echo "error: $@ is missing: libdatachannel is the submodule third_party/libdatachannel."; \
	 echo "    git -C $(TACKY_MEDIA_DIR) submodule update --init --recursive third_party/libdatachannel"; \
	 exit 1

##
## libressl: LibreSSL (static, PIC, patches/libressl-*.patch applied) into
##   BUILD_DIR/libressl/prefix, what LIBRESSL_PREFIX=own builds against
libressl: $(LIBRESSL_OWN_PREFIX)/lib/libssl.a

$(LIBRESSL_TAR):
	$(call fetch,$(LIBRESSL_URL),$(LIBRESSL_SHA256))

$(LIBRESSL_OWN_PREFIX)/lib/libssl.a: $(LIBRESSL_TAR) $(LIBRESSL_PATCHES)
	@echo "$(LIBRESSL_SHA256)  $(LIBRESSL_TAR)" | sha256sum -c --quiet -
	rm -rf $(BUILD_DIR)/libressl
	mkdir -p $(BUILD_DIR)/libressl
	tar xzf $(LIBRESSL_TAR) -C $(BUILD_DIR)/libressl
	for p in $(LIBRESSL_PATCHES); do patch -p1 -s -d $(BUILD_DIR)/libressl/libressl-$(LIBRESSL_VER) < $$p || exit 1; done
	$(CMAKE) -S $(BUILD_DIR)/libressl/libressl-$(LIBRESSL_VER) -B $(BUILD_DIR)/libressl/build -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$(LIBRESSL_OWN_PREFIX) \
	    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
	    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(BUILD_DIR)/libressl/build -j $(JOBS) install

ifneq (,$(LIBRESSL_PREFIX))
ifneq ($(LIBRESSL_PREFIX),$(LIBRESSL_OWN_PREFIX))
$(LIBRESSL_LIB):
	@echo "error: LIBRESSL_PREFIX=$(LIBRESSL_PREFIX) has no lib/libssl.a"; exit 1
endif
endif

# The tree libdatachannel is compiled from: the submodule hard-linked into
# BUILD_DIR -- copied when BUILD_DIR is on another filesystem, as it is when
# libtacky's container mounts this checkout and its own build tree apart --
# and patches/libdatachannel-*.patch applied there (each says what it fixes;
# patch replaces a file rather than writing through the link, so the
# submodule stays clean). A new patch rebuilds it, and the libraries
# configured from it start their cmake trees afresh. The stamp is made only
# once every patch applied, so a failed or partial patch leaves no target
# make would take as up to date.
$(LIBDC_BUILD_STAMP): $(LIBDC_SRC)/CMakeLists.txt $(LIBDC_PATCHES)
	rm -rf $(LIBDC_BUILD_SRC) $(BUILD_DIR)/libdatachannel $(BUILD_DIR)/static/libdatachannel
	mkdir -p $(BUILD_DIR)
	cp -al $(LIBDC_SRC) $(LIBDC_BUILD_SRC) 2>/dev/null || { rm -rf $(LIBDC_BUILD_SRC); cp -a $(LIBDC_SRC) $(LIBDC_BUILD_SRC); }
	for p in $(LIBDC_PATCHES); do patch -p1 -s -d $(LIBDC_BUILD_SRC) < $$p || exit 1; done
	touch $@

define LIBDC_DEPS_CHECK
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel's own submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
endef

# ---- the engines ---------------------------------------------------------
##
## engines: rtc-ma and rtc-mv, each configured in its own cmake tree with
##   Opus or libvpx bundled (BUILD_DIR/rtcma, BUILD_DIR/rtcmv), built as the
##   archives libtackymedia links
engines: $(RTCMA_LIB) $(RTCMV_LIB)

# One configure per tree. RTCMA_TEST_NULL_BACKEND builds rtcma_testnull,
# rtc-ma on miniaudio's null backend, beside the engine: the headless tests,
# libtackymedia's suite and a host's own suites link it, nothing
# shipped does.
$(RTCMA_STAMP): $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(RTCMA_TREE) -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON
	touch $@

$(RTCMV_STAMP): $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(RTCMV_TREE) -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET)
	touch $@

$(RTCMA_LIB): $(RTCMA_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMA_TREE) -j $(JOBS) rtcma rtcma_testnull
	touch $@

$(RTCMV_LIB): $(RTCMV_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMV_TREE) -j $(JOBS) rtcmv
	touch $@

# ---- libdatachannel ------------------------------------------------------
##
## libdatachannel: the shared library, installed to BUILD_DIR/prefix (its
##   .so goes beside libtackymedia.so)
libdatachannel: $(LIBDC_CONFIG)

$(LIBDC_CONFIG): $(LIBDC_BUILD_STAMP) $(LIBRESSL_LIB)
	$(LIBDC_DEPS_CHECK)
	$(CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(BUILD_DIR)/libdatachannel -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_INSTALL_PREFIX=$(RTC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(SSL_CMAKE_FLAGS) \
	    -DBUILD_SHARED_LIBS=ON -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/libdatachannel -j $(JOBS) install
	# cmake leaves an unchanged config file's stamp alone, which would keep
	# what links the library (the rtc binding's copy) from seeing a rebuild.
	touch $@

## libdatachannel-static: the same library as position-independent static
##   archives (with juice, srtp2 and usrsctp) in BUILD_DIR/static/prefix, for
##   a host that links everything into one archive
libdatachannel-static: $(LIBDC_STATIC_CONFIG)

$(LIBDC_STATIC_CONFIG): $(LIBDC_BUILD_STAMP) $(LIBRESSL_LIB)
	$(LIBDC_DEPS_CHECK)
	$(CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(BUILD_DIR)/static/libdatachannel -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_INSTALL_PREFIX=$(LIBDC_STATIC_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(SSL_CMAKE_FLAGS) \
	    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	    -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/static/libdatachannel -j $(JOBS) install
	touch $@

# ---- libtackymedia --------------------------------------------------------
# The CMake project at the top of this repository (CMakeLists.txt) builds
# include/tacky_media.h's library from src/tacky_media.c, src/common.c and
# the engines' archives (the trees above, with the Opus and libvpx they
# bundled).
#   $(call tacky_media_configure,TREE,RTCMA_TREE,RTCMV_TREE,EXTRA_CMAKE_ARGS)
define tacky_media_configure
	$(CMAKE_ENV) $(CMAKE) -S $(TACKY_MEDIA_DIR) -B $(1) -G Ninja \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DTACKY_MEDIA_RTCMA_LIBRARY=$(2)/librtcma.a \
	    -DTACKY_MEDIA_RTCMA_TESTNULL_LIBRARY=$(2)/librtcma_testnull.a \
	    -DTACKY_MEDIA_OPUS_LIBRARY=$(2)/vendor/lib/libopus.a \
	    -DTACKY_MEDIA_RTCMV_LIBRARY=$(3)/librtcmv.a \
	    -DTACKY_MEDIA_VPX_LIBRARY=$(3)/vendor/lib/libvpx.a $(4)
endef

##
## lib: libtackymedia, the C library of include/tacky_media.h, shared (libtackymedia.so.1,
##   rtc-ma, rtc-mv, Opus and libvpx inside, linking libdatachannel.so) and
##   static (libtackymedia.a, the same objects merged), into BUILD_DIR/tacky_media
lib: $(BUILD_DIR)/tacky_media/libtackymedia.a

$(BUILD_DIR)/tacky_media/libtackymedia.a: $(TACKY_MEDIA_SRCS) $(RTCMA_LIB) $(RTCMV_LIB)
	$(call tacky_media_configure,$(BUILD_DIR)/tacky_media,$(RTCMA_TREE),$(RTCMV_TREE),-DCMAKE_BUILD_TYPE=$(BUILD_TYPE))
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/tacky_media -j $(JOBS) tacky_media tacky_media_static
	touch $@

## install: libtackymedia.so*, libtackymedia.a, the libdatachannel.so* they link,
##   include/tacky_media.h and lib/pkgconfig/tacky_media.pc into PREFIX (in the container
##   only this checkout is mounted: a PREFIX under it, or HOST=1)
PREFIX ?= /usr/local
install: lib
	$(CMAKE) --install $(BUILD_DIR)/tacky_media --prefix $(abspath $(PREFIX))

# ---- tests ---------------------------------------------------------------
##
## test: the engines' ctest suites and libtackymedia's (libtacky's binding
##   suites are its test-media, over the same trees)
test: test-audio test-video test-tacky-media

## test-audio: rtc-ma's ctest suite, the `audible` label (a real device)
##   left out; the headless tests run on rtcma_testnull, miniaudio's null
##   backend, built beside the engine (the engine itself never carries it)
test-audio: $(RTCMA_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMA_TREE) -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(RTCMA_TREE) -LE audible --output-on-failure -j $(JOBS)

## test-video: rtc-mv's ctest suite whole, on the synthetic camera
##   (RTCMV_CAMERA=test)
test-video: $(RTCMV_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMV_TREE) -j $(JOBS)
	$(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(RTCMV_TREE) --output-on-failure -j $(JOBS)

## test-tacky-media: libtackymedia's C tests: test_tacky_media (a loopback call between two
##   backends in one process on rtc-ma's null backend and rtc-mv's test
##   camera, the data channel, every error path), test_tacky_media_shared
##   (the shared library through tacky_media.h alone) and test_contract (the
##   header's contract, the program test-webrtc runs against the other
##   implementation too; the _webrtc twins are left to that goal)
test-tacky-media: lib
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/tacky_media -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/tacky_media -E _webrtc --output-on-failure -j $(JOBS)

# ---- coverage ------------------------------------------------------------
# Our C (rtc-ma, rtc-mv, libtackymedia), each configured as the build does
# it, in a tree of its own under COV_DIR/media with --coverage on our
# targets only (CMAKE_C_FLAGS does not reach the bundled Opus and libvpx,
# which stay Release; libdatachannel is the ordinary prefix). Built with the
# tests; a host (libtacky) builds its bindings against these instrumented
# archives between coverage-build and coverage-report, so its own suites
# count into them. Run through the ctest suites (rtc-ma's `audible` left out
# and its null-backend tests built, rtc-mv on RTCMV_CAMERA=test with
# RTCMV_TESTING=ON, the seams its fake V4L2 device, libvpx failures and held
# decode thread need). gcov over every object the libraries and tests link
# (not the *_static archives, which nothing runs) writes
# COV_DIR/c/<tree>.gcov.txt; a source built into two
# objects is one row (tools/gcov-union.py, which also writes the lines no
# object ran to COV_DIR/c/<tree>.missed), and tools/coverage-report.py
# prints the per-file table.
COV_MEDIA       := $(COV_DIR)/media
COV_MEDIA_TREES := rtcma rtcmv tacky_media
COV_CMAKE := -G Ninja -DCMAKE_BUILD_TYPE=Release \
    '-DCMAKE_C_FLAGS_RELEASE=-O0 -g -DNDEBUG' -DCMAKE_C_FLAGS=--coverage \
    -DCMAKE_EXE_LINKER_FLAGS=--coverage -DCMAKE_MODULE_LINKER_FLAGS=--coverage \
    -DCMAKE_SHARED_LINKER_FLAGS=--coverage \
    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX)

##
## coverage: coverage-build, coverage-run and coverage-report in turn
coverage: coverage-build coverage-run coverage-report

## coverage-build: the instrumented trees in COV_DIR/media
coverage-build: $(LIBDC_CONFIG) $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(COV_MEDIA)/rtcma $(COV_CMAKE) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(COV_MEDIA)/rtcmv $(COV_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_TESTING=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET)
	$(call tacky_media_configure,$(COV_MEDIA)/tacky_media,$(COV_MEDIA)/rtcma,$(COV_MEDIA)/rtcmv,$(COV_CMAKE))
	for t in $(COV_MEDIA_TREES); do $(CMAKE_ENV) $(NINJA) -C $(COV_MEDIA)/$$t -j $(JOBS) || exit 1; done
	find $(COV_MEDIA) -name '*.gcda' -delete

## coverage-run: the ctest suites over the instrumented build. A failing test still measures what it ran: reported,
##   not a gate (`make test` is).
coverage-run:
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtcma -LE audible --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcma ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(COV_MEDIA)/rtcmv --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcmv ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/tacky_media --output-on-failure -j $(JOBS) \
	    || echo "coverage: tacky-media ctest failed (above)"

## coverage-report: gcov into COV_DIR/c/{rtcma,rtcmv,tacky_media}.gcov.txt
##   and .missed, then the per-file table (tools/coverage-report.py)
coverage-report:
	mkdir -p $(COV_DIR)/c
	for t in $(COV_MEDIA_TREES); do \
	    rm -rf $(COV_MEDIA)/gcov-$$t && mkdir -p $(COV_MEDIA)/gcov-$$t && \
	    ( cd $(COV_MEDIA)/gcov-$$t && find $(COV_MEDIA)/$$t -name '*.gcno' -not -path '*_static.dir/*' \
	        -not -path '*/_opus/*' -not -path '*/_vpx/*' | sort | xargs $(GCOV) -p ) \
	      > $(COV_DIR)/c/$$t.gcov.txt 2>&1 || exit 1; \
	    $(PYTHON3) $(TACKY_MEDIA_DIR)/tools/gcov-union.py $(COV_DIR)/c/$$t.gcov.txt $(COV_MEDIA)/gcov-$$t || exit 1; \
	done
	$(PYTHON3) $(TACKY_MEDIA_DIR)/tools/coverage-report.py --root $(TACKY_MEDIA_DIR) $(addprefix $(COV_DIR)/c/,$(addsuffix .gcov.txt,$(COV_MEDIA_TREES)))

# ---- ThreadSanitizer -----------------------------------------------------
# The C tests again, every one of our trees and libdatachannel itself built
# with -fsanitize=thread by clang (the image's clang-19 and its compiler-rt),
# in TSAN_DIR: libdatachannel's threads (its poll loop, the SCTP and DTLS
# transports, its callbacks into rtc-ma, rtc-mv and libtackymedia) are where
# the races would be, and TSan sees through an uninstrumented library's
# mutexes but not its atomics, so it is instrumented too (its own
# submodules, libjuice, usrsctp and libsrtp, are subdirectories of its
# CMake project and take the same flags). LibreSSL is the ordinary static
# one; the bundled Opus and libvpx are built as the engines' ExternalProjects
# build them. tsan.supp names each report suppressed and why (third-party
# code only). Not part of `make test`: libtacky's `make test-tsan` runs it,
# beside the gate. The webrtc backend is not covered: libwebrtc is a prebuilt
# of Chromium's, and a TSan build of it is a Chromium build.
TSAN_DIR    ?= $(BUILD_DIR)/tsan
override TSAN_DIR := $(abspath $(TSAN_DIR))
TSAN_CC     ?= clang-19
TSAN_CXX    ?= clang++-19
TSAN_FLAGS  := -fsanitize=thread -g -O1 -fno-omit-frame-pointer
TSAN_PREFIX := $(TSAN_DIR)/prefix
# The runtime as a shared library, one for the process: libtackymedia.so
# and libdatachannel.so link with --no-undefined, which the static runtime
# (linked into executables alone) would leave them failing.
TSAN_LINK   := -fsanitize=thread -shared-libsan
TSAN_RTDIR  ?= $(shell $(TSAN_CC) -print-resource-dir 2>/dev/null)/lib/linux
TSAN_CMAKE  := -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER=$(TSAN_CC) -DCMAKE_CXX_COMPILER=$(TSAN_CXX) \
    '-DCMAKE_C_FLAGS_RELEASE=-DNDEBUG' '-DCMAKE_CXX_FLAGS_RELEASE=-DNDEBUG' \
    '-DCMAKE_C_FLAGS=$(TSAN_FLAGS)' '-DCMAKE_CXX_FLAGS=$(TSAN_FLAGS)' \
    '-DCMAKE_EXE_LINKER_FLAGS=$(TSAN_LINK)' '-DCMAKE_SHARED_LINKER_FLAGS=$(TSAN_LINK)' \
    '-DCMAKE_MODULE_LINKER_FLAGS=$(TSAN_LINK)'
# history_size: the deepest the runtime keeps, so the other access of a
# report has its stack; exitcode 66 is TSan's own, which ctest counts as a
# failure, and halt_on_error=0 lets one test report every race it meets.
TSAN_OPTIONS_RUN := TSAN_OPTIONS='suppressions=$(TACKY_MEDIA_DIR)/tsan.supp history_size=7 halt_on_error=0 exitcode=66 second_deadlock_stack=1'
TSAN_LDPATH := LD_LIBRARY_PATH=$(TSAN_PREFIX)/lib:$(TSAN_RTDIR)

.PHONY: tsan-build test-tsan

## tsan-build: libdatachannel, rtc-ma, rtc-mv and libtackymedia with their
##   tests, built with ThreadSanitizer in TSAN_DIR (not part of `make test`)
tsan-build: $(LIBDC_BUILD_STAMP) $(LIBRESSL_LIB) $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure
	$(LIBDC_DEPS_CHECK)
	$(CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(TSAN_DIR)/libdatachannel $(TSAN_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(TSAN_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(SSL_CMAKE_FLAGS) \
	    -DBUILD_SHARED_LIBS=ON -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON -DWARNINGS_AS_ERRORS=OFF
	$(CMAKE_ENV) $(NINJA) -C $(TSAN_DIR)/libdatachannel -j $(JOBS) install
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(TSAN_DIR)/rtcma $(TSAN_CMAKE) \
	    -DCMAKE_PREFIX_PATH=$(TSAN_PREFIX) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(TSAN_DIR)/rtcmv $(TSAN_CMAKE) \
	    -DCMAKE_PREFIX_PATH=$(TSAN_PREFIX) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET)
	$(call tacky_media_configure,$(TSAN_DIR)/tacky_media,$(TSAN_DIR)/rtcma,$(TSAN_DIR)/rtcmv,$(TSAN_CMAKE) -DCMAKE_PREFIX_PATH=$(TSAN_PREFIX))
	for t in rtcma rtcmv tacky_media; do $(CMAKE_ENV) $(NINJA) -C $(TSAN_DIR)/$$t -j $(JOBS) || exit 1; done

## test-tsan: tsan-build, then the three ctest suites as `make test` runs
##   them (rtc-ma's `audible` left out, rtc-mv on the test camera,
##   libtackymedia's without the _webrtc twins); every suite runs whatever
##   an earlier one reported, and the goal fails if any did
test-tsan: tsan-build
	@fail=0; \
	 $(TSAN_LDPATH) $(TSAN_OPTIONS_RUN) $(CTEST) --test-dir $(TSAN_DIR)/rtcma -LE audible --output-on-failure -j $(JOBS) || fail=1; \
	 $(TSAN_LDPATH) $(TSAN_OPTIONS_RUN) RTCMV_CAMERA=test $(CTEST) --test-dir $(TSAN_DIR)/rtcmv --output-on-failure -j $(JOBS) || fail=1; \
	 $(TSAN_LDPATH) $(TSAN_OPTIONS_RUN) $(CTEST) --test-dir $(TSAN_DIR)/tacky_media -E _webrtc --output-on-failure -j $(JOBS) || fail=1; \
	 exit $$fail

# ---- Windows x64 (MinGW-w64) ---------------------------------------------
# libtackymedia as a Windows DLL, cross-built in the windows image
# (docker/windows.Dockerfile, tacky-media-build:windows: Fedora's mingw64
# toolchain on Rocky, nasm): `make win-lib` from a Linux host, which
# docker/run.sh windows runs as docker/in-image.sh win-lib with every tree
# under _build/windows:
#
#   win-libressl        LibreSSL, static, into WIN_BUILD_DIR/prefix
#   win-libdatachannel  the patched libdatachannel, a DLL over that LibreSSL,
#                       into WIN_BUILD_DIR/prefix (bin/libdatachannel.dll)
#   win-codecs          the unpacked Opus and libvpx (the native rules' trees)
#   win-engines         rtc-ma and rtc-mv as archives, Opus and libvpx bundled,
#                       in WIN_BUILD_DIR/{rtcma,rtcmv}
#   win-lib             libtackymedia.dll (and libtackymedia.a, the merged
#                       archive) over them, with libdatachannel.dll and
#                       tacky_media.h copied into W_LIB_DIR, then win-verify
#
# The DLL links its GCC runtime statically (-static: libgcc, libstdc++,
# winpthread), so the only non-system DLL it imports is libdatachannel.dll,
# which sits beside it. rtc-mv has no Windows camera backend yet:
# receive-only video. Nothing runs here: there is no Windows in the image.
WIN_TRIPLE     ?= x86_64-w64-mingw32
WIN_SYSROOT    ?= /usr/$(WIN_TRIPLE)/sys-root/mingw
WIN_BUILD_DIR  ?= $(BUILD_DIR)/windows
override WIN_BUILD_DIR := $(abspath $(WIN_BUILD_DIR))
W_LIB_DIR      ?= $(WIN_BUILD_DIR)/lib
override W_LIB_DIR := $(abspath $(W_LIB_DIR))
WIN_VPX_TARGET ?= x86_64-win64-gcc

W_PREFIX       := $(WIN_BUILD_DIR)/prefix
W_TOOLCHAIN    := $(WIN_BUILD_DIR)/mingw-toolchain.cmake
W_SSL          := $(W_PREFIX)/lib/libssl.a
W_LIBDC_CONFIG := $(W_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
W_OBJDUMP      := $(WIN_TRIPLE)-objdump
W_STRIP        := $(WIN_TRIPLE)-strip
W_RTCMA_TREE   := $(WIN_BUILD_DIR)/rtcma
W_RTCMV_TREE   := $(WIN_BUILD_DIR)/rtcmv
W_RTCMA_LIB    := $(W_RTCMA_TREE)/librtcma.a
W_RTCMV_LIB    := $(W_RTCMV_TREE)/librtcmv.a

# What every cross cmake run is told. LibreSSL's static libcrypto wants
# bcrypt (its arc4random) and ws2_32 at the final link, after the archives:
# CMAKE_*_STANDARD_LIBRARIES (MinGW's defaults, with those two) is the one
# list that lands there.
W_STDLIBS      := -lbcrypt -lws2_32 -liphlpapi -lkernel32 -luser32 -lgdi32 -lwinspool -lshell32 -lole32 -loleaut32 -luuid -lcomdlg32 -ladvapi32
W_CMAKE        := -G Ninja -DCMAKE_TOOLCHAIN_FILE=$(W_TOOLCHAIN) \
    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) -DCMAKE_PREFIX_PATH=$(W_PREFIX) \
    -DCMAKE_SHARED_LINKER_FLAGS=-static -DCMAKE_MODULE_LINKER_FLAGS=-static \
    '-DCMAKE_C_STANDARD_LIBRARIES=$(W_STDLIBS)' '-DCMAKE_CXX_STANDARD_LIBRARIES=$(W_STDLIBS)'
W_SSL_CMAKE    := -DOPENSSL_ROOT_DIR=$(W_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(W_PREFIX)/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(W_PREFIX)/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(W_SSL)

.PHONY: win-lib win-engines win-libressl win-libdatachannel win-codecs win-verify win-clean

# The toolchain: libtacky's platforms/mingw-w64-toolchain.cmake, with the
# triple and sysroot fixed inside, so ExternalProject sub-builds that forward
# only CMAKE_TOOLCHAIN_FILE find the same headers. Rewritten when this
# Makefile changes.
$(W_TOOLCHAIN): $(TACKY_MEDIA_DIR)/Makefile
	mkdir -p $(@D)
	printf '%s\n' \
	  '# Generated by tacky-media/Makefile: the MinGW-w64 cross toolchain.' \
	  'set(CMAKE_SYSTEM_NAME Windows)' \
	  'set(CMAKE_SYSTEM_PROCESSOR x86_64)' \
	  'set(CMAKE_C_COMPILER $(WIN_TRIPLE)-gcc)' \
	  'set(CMAKE_CXX_COMPILER $(WIN_TRIPLE)-g++)' \
	  'set(CMAKE_RC_COMPILER $(WIN_TRIPLE)-windres)' \
	  'set(CMAKE_FIND_ROOT_PATH $(WIN_SYSROOT) $${CMAKE_PREFIX_PATH})' \
	  'set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)' \
	  'set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)' \
	  'set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)' \
	  'set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)' > $@

define W_CHECK_MINGW
	@command -v $(WIN_TRIPLE)-gcc >/dev/null 2>&1 || { \
	  echo "tacky-media: no MinGW compiler ($(WIN_TRIPLE)-gcc) on PATH: the win-* goals"; \
	  echo "  run in the windows image (make win-lib from a Linux host)"; exit 1; }
endef

##
## win-lib: libtackymedia.dll and libtackymedia.a (MinGW-w64), with
##   libdatachannel.dll and tacky_media.h, into W_LIB_DIR; then win-verify.
##   In the windows image (the tree under _build/windows)
win-lib: $(W_LIB_DIR)/libtackymedia.dll
	$(win_verify)

## win-engines, win-libressl, win-libdatachannel, win-codecs: its parts: the
##   engines' archives for MinGW, LibreSSL for MinGW, libdatachannel.dll, the
##   unpacked codecs
win-engines: $(W_RTCMA_LIB) $(W_RTCMV_LIB)
win-libressl: $(W_SSL)
win-libdatachannel: $(W_LIBDC_CONFIG)
win-codecs: $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure

$(W_SSL): $(LIBRESSL_TAR) $(LIBRESSL_PATCHES) $(W_TOOLCHAIN)
	$(W_CHECK_MINGW)
	@echo "$(LIBRESSL_SHA256)  $(LIBRESSL_TAR)" | sha256sum -c --quiet -
	rm -rf $(WIN_BUILD_DIR)/libressl
	mkdir -p $(WIN_BUILD_DIR)/libressl
	tar xzf $(LIBRESSL_TAR) -C $(WIN_BUILD_DIR)/libressl
	for p in $(LIBRESSL_PATCHES); do patch -p1 -s -d $(WIN_BUILD_DIR)/libressl/libressl-$(LIBRESSL_VER) < $$p || exit 1; done
	$(CMAKE) -S $(WIN_BUILD_DIR)/libressl/libressl-$(LIBRESSL_VER) -B $(WIN_BUILD_DIR)/libressl/build $(W_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(W_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    -DBUILD_SHARED_LIBS=OFF -DLIBRESSL_APPS=OFF -DLIBRESSL_TESTS=OFF
	$(NINJA) -C $(WIN_BUILD_DIR)/libressl/build -j $(JOBS) install

$(W_LIBDC_CONFIG): $(LIBDC_BUILD_STAMP) $(W_SSL) $(W_TOOLCHAIN)
	$(LIBDC_DEPS_CHECK)
	$(CMAKE_ENV) $(CMAKE) -S $(LIBDC_BUILD_SRC) -B $(WIN_BUILD_DIR)/libdatachannel $(W_CMAKE) \
	    -DCMAKE_INSTALL_PREFIX=$(W_PREFIX) -DCMAKE_INSTALL_LIBDIR=lib \
	    $(W_SSL_CMAKE) \
	    -DBUILD_SHARED_LIBS=ON -DUSE_MBEDTLS=OFF -DUSE_GNUTLS=OFF -DUSE_NICE=OFF \
	    -DNO_EXAMPLES=ON -DNO_TESTS=ON \
	    -DENABLE_WARNINGS_AS_ERRORS=OFF -DBUILD_WITH_WARNINGS=OFF
	$(CMAKE_ENV) $(NINJA) -C $(WIN_BUILD_DIR)/libdatachannel -j $(JOBS) install
	touch $@

# The engines, cross-built as the native rules build them (RTCMA_STAMP,
# RTCMV_STAMP), under W_CMAKE's toolchain. libvpx's configure derives
# CC/CXX/AR/LD/NM/STRIP from the CROSS prefix; the assembler is named so the
# x86 SIMD is nasm's and not left to its search.
$(W_RTCMA_LIB): $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(W_TOOLCHAIN) $(W_LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(W_RTCMA_TREE) $(W_CMAKE) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC)
	$(CMAKE_ENV) $(NINJA) -C $(W_RTCMA_TREE) -j $(JOBS) rtcma
	touch $@

$(W_RTCMV_LIB): $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(W_TOOLCHAIN) $(W_LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(W_RTCMV_TREE) $(W_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(WIN_VPX_TARGET) \
	    '-DRTCMV_LIBVPX_ENV=CROSS=$(WIN_TRIPLE)-;AS=nasm'
	$(CMAKE_ENV) $(NINJA) -C $(W_RTCMV_TREE) -j $(JOBS) rtcmv
	touch $@

# libtackymedia over them, the same CMake project as `lib` under the cross
# toolchain (W_CMAKE's -DCMAKE_PREFIX_PATH comes after the configure
# macro's and wins), without its test programs: nothing could run them.
# The DLL, the merged archive, the libdatachannel.dll it imports and the
# header go to W_LIB_DIR, the two DLLs stripped (the build trees keep the
# symbols: libdatachannel.dll is 20 MB with them, most of it the static
# libstdc++'s).
$(W_LIB_DIR)/libtackymedia.dll: $(TACKY_MEDIA_SRCS) $(W_RTCMA_LIB) $(W_RTCMV_LIB)
	$(call tacky_media_configure,$(WIN_BUILD_DIR)/tacky_media,$(W_RTCMA_TREE),$(W_RTCMV_TREE),$(W_CMAKE) -DTACKY_MEDIA_BUILD_TESTS=OFF)
	$(CMAKE_ENV) $(NINJA) -C $(WIN_BUILD_DIR)/tacky_media -j $(JOBS) tacky_media tacky_media_static
	mkdir -p $(W_LIB_DIR)
	cp $(WIN_BUILD_DIR)/tacky_media/libtackymedia.dll $(WIN_BUILD_DIR)/tacky_media/libtackymedia.a \
	   $(W_PREFIX)/bin/libdatachannel.dll $(TACKY_MEDIA_DIR)/include/tacky_media.h $(W_LIB_DIR)/
	$(W_STRIP) --strip-unneeded $(W_LIB_DIR)/libtackymedia.dll $(W_LIB_DIR)/libdatachannel.dll
	touch $@

## win-verify: every DLL under W_LIB_DIR is PE32+ x86-64 and imports
##   nothing but Windows' own DLLs and libdatachannel.dll (no MinGW runtime
##   DLL: linked statically)
win-verify:
	$(win_verify)

W_ALLOWED_DLLS := libdatachannel.dll kernel32.dll user32.dll gdi32.dll advapi32.dll \
    ws2_32.dll bcrypt.dll iphlpapi.dll ole32.dll oleaut32.dll shell32.dll \
    winmm.dll crypt32.dll msvcrt.dll ucrtbase.dll
define win_verify
	@bad=0; for d in $(W_LIB_DIR)/*.dll; do \
	  fmt=$$($(W_OBJDUMP) -f $$d | sed -n 's/.*file format //p'); \
	  imp=$$($(W_OBJDUMP) -p $$d | sed -n 's/^[ \t]*DLL Name: //p' | tr 'A-Z' 'a-z' | sort -u | tr '\n' ' '); \
	  printf '%-40s %-12s %8s bytes  imports: %s\n' "$${d#$(W_LIB_DIR)/}" "$$fmt" "$$(stat -c %s $$d)" "$$imp"; \
	  [ "$$fmt" = pei-x86-64 ] || { echo "  not a PE32+ x86-64 DLL"; bad=1; }; \
	  for i in $$imp; do case " $(W_ALLOWED_DLLS) " in *" $$i "*) ;; \
	    api-ms-win-*) ;; *) echo "  unexpected import $$i"; bad=1 ;; esac; done; \
	 done; exit $$bad
endef

## win-clean: drop WIN_BUILD_DIR
win-clean:
	rm -rf $(WIN_BUILD_DIR)

# ---- libtackymedia_webrtc ------------------------------------------------
# The other implementation of tacky_media.h, over libwebrtc: webrtc.mk.
include $(TACKY_MEDIA_DIR)/webrtc.mk

# ---- cleaning ------------------------------------------------------------
##
## clean: the cmake trees, the patched libdatachannel copy and the prefixes
##   (the own LibreSSL's too) (not DL_DIR's tarballs, nor WIN_BUILD_DIR:
##   win-clean)
clean:
	rm -rf $(BUILD_DIR)/rtcma $(BUILD_DIR)/rtcmv $(BUILD_DIR)/tacky_media \
	       $(BUILD_DIR)/libdatachannel $(BUILD_DIR)/static $(LIBDC_BUILD_SRC) $(RTC_PREFIX) \
	       $(OPUS_SRC) $(VPX_SRC) $(COV_MEDIA) $(BUILD_DIR)/libressl

## distclean: clean, and the downloaded tarballs
distclean: clean
	rm -f $(OPUS_TAR) $(VPX_TAR) $(LIBRESSL_TAR)

endif # DELEGATE
