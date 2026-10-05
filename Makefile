# another-rtc -- a WebRTC media stack as a C library: libdatachannel
# (patched, shared), Opus and libvpx (fetched by checksum, bundled
# statically), the audio engine rtc-ma and the video engine rtc-mv, behind
# include/another_rtc.h:
#
#   make lib         libanother_rtc.so.1 and libanother_rtc.a into BUILD_DIR/another_rtc
#   make install     PREFIX=... : the library, libdatachannel, another_rtc.h, another_rtc.pc
#   make test        the engines' ctest suites and libanother_rtc's
#
# Nothing above needs Tcl. With Tcl 9 (TCL=1, the default when tcl.h is
# under TCL9_INCLUDE) the same engines are also built into three Tcl
# extensions, which is how libtacky loads them (MEDIA_BACKEND=another-rtc):
#
#   EXT_DIR/rtc/{rtc.so,pkgIndex.tcl,libdatachannel.so*}  another_rtc::rtc
#   EXT_DIR/rtcma/{rtcma.so,pkgIndex.tcl}                 another_rtc::audio
#   EXT_DIR/rtcmv/{rtcmv.so,pkgIndex.tcl}                 another_rtc::video
#
# rtc.so's RUNPATH is $ORIGIN and rtcma.so's and rtcmv.so's $ORIGIN/../rtc,
# so the three directories load from wherever EXT_DIR ends up. win-tcl-ext
# cross-builds the same three as Windows x64 DLLs (MinGW-w64) into
# WIN_EXT_DIR/{rtc,rtcma,rtcmv}.
#
#   make help        the goals, the variables and where each goal runs

ANOTHER_RTC_DIR   := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# ---------------------------------------------------------------------------
# Where make runs (the user, 2026-10-05: "the another-rtc should be built also in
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
# docker/run.sh starts (ANOTHER_RTC_IN_CONTAINER). Really on the host: help, and
# everything on macOS (uname Darwin: a container engine there runs Linux,
# and the Mac's extensions are the Mac's). HOST=1 runs everything here, for a
# Linux machine set up to build without containers.
IN_CONTAINER  := $(or $(ANOTHER_RTC_IN_CONTAINER),$(LIBTACKY_IN_CONTAINER),$(ANOTHERIM_IN_CONTAINER),$(wildcard /.dockerenv),$(wildcard /run/.containerenv))
HOST_OS       := $(shell uname -s 2>/dev/null)
HOST_GOALS    := help docs
WINDOWS_GOALS := win-tcl-ext win-libressl win-tclstub win-libdatachannel win-codecs win-verify win-clean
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
	@$(ANOTHER_RTC_DIR)/docker/run.sh windows docker/in-image.sh $(GOALS) $(DELEGATE_VARS)
else
	@$(ANOTHER_RTC_DIR)/docker/run.sh docker/in-image.sh $(GOALS) $(DELEGATE_VARS)
endif

else

# ---- what a caller sets --------------------------------------------------
# Every tree is a `?=` a caller may move, made absolute here: cmake and the
# copy steps run in other directories, and make matches a prerequisite to a
# rule by its text.
BUILD_DIR     ?= $(ANOTHER_RTC_DIR)/_build
override BUILD_DIR := $(abspath $(BUILD_DIR))
EXT_DIR       ?= $(BUILD_DIR)/ext
override EXT_DIR := $(abspath $(EXT_DIR))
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
LIBRESSL_PREFIX ?= $(if $(ANOTHER_RTC_IN_CONTAINER),own)
override LIBRESSL_PREFIX := $(if $(filter own,$(LIBRESSL_PREFIX)),$(LIBRESSL_OWN_PREFIX),$(if $(LIBRESSL_PREFIX),$(abspath $(LIBRESSL_PREFIX))))
# Tcl 9: headers, the stub library and an interpreter for the tests and the
# generator. The another-im build images name theirs in the environment.
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)
# Tcl is optional. TCL=1: the engines' trees also build their Tcl bindings,
# and tcl-ext, the Tcl suites and the generator are available; TCL=0: the C
# library alone, and those goals are refused with a message. The default is
# what the machine has: tcl.h under TCL9_INCLUDE.
TCL           ?= $(if $(wildcard $(TCL9_INCLUDE)/tcl.h),1,0)
TCL_ON        := $(if $(filter 1,$(TCL)),ON,OFF)
JOBS          ?= $(shell n=$$(nproc 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))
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
LIBDC_SRC     := $(ANOTHER_RTC_DIR)/third_party/libdatachannel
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
LIBRESSL_VER    := 4.3.2
LIBRESSL_URL    := https://ftp.openbsd.org/pub/OpenBSD/LibreSSL/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_TAR    := $(DL_DIR)/libressl-$(LIBRESSL_VER).tar.gz
LIBRESSL_SHA256 := edf01aee24c65d69e6a9efcb9d44bcda682ff9d4f3bbbd95e794e1dfa90847b5
LIBRESSL_PATCHES := $(sort $(wildcard $(ANOTHER_RTC_DIR)/patches/libressl-*.patch))

# ---- our sources ---------------------------------------------------------
# The engines, and the Tcl bindings under ext/ (ext/rtc the libdatachannel
# binding, its own CMake project; ext/rtcma and ext/rtcmv built by the
# engines' trees when TCL=1).
RTC_TCL_SRC   := $(ANOTHER_RTC_DIR)/ext/rtc
RTCMA_SRC     := $(ANOTHER_RTC_DIR)/rtc-ma
RTCMV_SRC     := $(ANOTHER_RTC_DIR)/rtc-mv
EXT_DIR_SRC   := $(ANOTHER_RTC_DIR)/ext
# So an edit rebuilds the extension: cmake's own graph only helps once make
# has decided to run it at all.
RTC_TCL_SRCS  := $(wildcard $(RTC_TCL_SRC)/*.c $(RTC_TCL_SRC)/*/*.c $(RTC_TCL_SRC)/*/*.h)
RTCMA_SRCS    := $(wildcard $(RTCMA_SRC)/*/*.c $(RTCMA_SRC)/*/*.h $(EXT_DIR_SRC)/rtcma/*.c $(EXT_DIR_SRC)/rtcma/*.h $(EXT_DIR_SRC)/rtcma/CMakeLists.txt)
RTCMV_SRCS    := $(wildcard $(RTCMV_SRC)/*/*.c $(RTCMV_SRC)/*/*.h $(EXT_DIR_SRC)/rtcmv/*.c $(EXT_DIR_SRC)/rtcmv/*.h $(EXT_DIR_SRC)/rtcmv/CMakeLists.txt)
ANOTHER_RTC_SRCS    := $(ANOTHER_RTC_DIR)/CMakeLists.txt $(wildcard $(ANOTHER_RTC_DIR)/src/*.c $(ANOTHER_RTC_DIR)/include/*.h $(ANOTHER_RTC_DIR)/cmake/*)
LIBDC_PATCHES := $(sort $(wildcard $(ANOTHER_RTC_DIR)/patches/libdatachannel-*.patch))

# ---- the build tree ------------------------------------------------------
# The engines' cmake trees, configured once each (the stamp carries the TCL
# switch in its name, so flipping it reconfigures), and what comes out of
# them: the archives libanother_rtc links, and with TCL=1 the extensions.
RTCMA_TREE    := $(BUILD_DIR)/rtcma
RTCMV_TREE    := $(BUILD_DIR)/rtcmv
RTCMA_LIB     := $(RTCMA_TREE)/librtcma.a
RTCMV_LIB     := $(RTCMV_TREE)/librtcmv.a
RTCMA_STAMP   := $(RTCMA_TREE)/.configured-tcl$(TCL)
RTCMV_STAMP   := $(RTCMV_TREE)/.configured-tcl$(TCL)
RTC_PREFIX    := $(BUILD_DIR)/prefix
LIBDC_CONFIG  := $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_STATIC_PREFIX := $(BUILD_DIR)/static/prefix
LIBDC_STATIC_CONFIG := $(LIBDC_STATIC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_BUILD_SRC   := $(BUILD_DIR)/libdatachannel-src
LIBDC_BUILD_STAMP := $(LIBDC_BUILD_SRC)/.another-rtc-patched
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

# The interpreter the Tcl tests run under, by path (ctest runs what cmake
# was given; find_program would take the first tclsh on PATH instead).
TCLSH9_PATH    = $(shell command -v $(TCLSH9) 2>/dev/null)
TCLSH_CMAKE    = $(if $(TCLSH9_PATH),-DRTC_TCLSH=$(TCLSH9_PATH) -DRTCMA_TCLSH=$(TCLSH9_PATH) -DRTCMV_TCLSH=$(TCLSH9_PATH))
# What the engines' trees are told about Tcl: the switch, and the headers
# and stub library only when it is on (an unused -D is a cmake warning).
RTCMA_TCL_CMAKE = -DRTCMA_BUILD_TCL=$(TCL_ON) $(if $(filter 1,$(TCL)),-DRTCMA_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(TCL9_STUB))
RTCMV_TCL_CMAKE = -DRTCMV_BUILD_TCL=$(TCL_ON) $(if $(filter 1,$(TCL)),-DRTCMV_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(TCL9_STUB))
# The first line of every recipe that needs Tcl.
define NEED_TCL
	@[ "$(TCL)" = 1 ] || { echo "another-rtc: $@ needs Tcl 9, and TCL=$(TCL): no tcl.h under TCL9_INCLUDE=$(TCL9_INCLUDE)." >&2; \
	   echo "  Set TCL9_INCLUDE and TCL9_STUB (or TCL=1 to insist); make lib, install and test need none of it." >&2; exit 1; }
endef
# The test binaries carry no RUNPATH; libdatachannel is shared from the prefix.
TEST_LDPATH    = LD_LIBRARY_PATH=$(RTC_PREFIX)/lib$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH))

.DEFAULT_GOAL := help
.PHONY: help sources engines tcl-ext rtc rtcma rtcmv libdatachannel libdatachannel-static codecs libressl \
        lib install test test-load test-rtc test-audio test-video test-another-rtc \
        coverage coverage-build coverage-run coverage-report \
        generate check-generated docs clean distclean

## help: this list (always on the host)
## docs: README.md's generated tables -- the components' code, test and
##   coverage figures and the test suites (tools/stats.py --readme); with
##   COV=<dir> the coverage column is taken from that `make coverage` run
##   (e.g. COV=_build/linux/cov), else the README's last figures are kept.
##   Always on the host; DOCS_CHECK=1 only checks that README.md is current
docs:
	$(PYTHON3) $(ANOTHER_RTC_DIR)/tools/stats.py --readme $(if $(COV),--cov $(COV)) $(if $(DOCS_CHECK),--check) $(ANOTHER_RTC_DIR)
help:
	@echo "another-rtc -- a WebRTC media stack as a C library (libanother_rtc, another_rtc.h)"
	@echo "               and, with Tcl 9, its Tcl extensions (TCL=$(TCL) now)"
	@echo
	@echo "where the goals run:"
	@echo "  Linux host   every goal but help in this repository's build image another-rtc-build:linux"
	@echo "               (docker/run.sh docker/in-image.sh <goal>, the tree under _build/linux);"
	@echo "               the win-* goals in another-rtc-build:windows (docker/run.sh windows,"
	@echo "               the tree under _build/windows). HOST=1 runs them here instead."
	@echo "  macOS host   every goal here, on the host (Xcode's toolchain)"
	@echo "  a container, or a make called by another make (libtacky's): every goal here"
	@echo "  now: $(if $(ON_HOST),$(if $(IN_CONTAINER),in a container,$(if $(filter Darwin,$(HOST_OS)),on the macOS host,$(if $(HOST),on the host (HOST=1),on the host (a sub-make)))),on a $(HOST_OS) host: goals go to the container)"
	@echo
	@echo "goals:"
	@sed -n 's/^## \{0,1\}/  /p' $(firstword $(MAKEFILE_LIST))
	@echo
	@echo "variables (now):"
	@echo "  BUILD_DIR=$(BUILD_DIR)"
	@echo "  EXT_DIR=$(EXT_DIR)"
	@echo "  DL_DIR=$(DL_DIR)"
	@echo "  COV_DIR=$(COV_DIR)"
	@echo "  LIBRESSL_PREFIX=$(if $(LIBRESSL_PREFIX),$(LIBRESSL_PREFIX)$(if $(filter $(LIBRESSL_OWN_PREFIX),$(LIBRESSL_PREFIX)), (own: make libressl)),(empty: the system's OpenSSL))"
	@echo "  WIN_BUILD_DIR=$(WIN_BUILD_DIR) WIN_EXT_DIR=$(WIN_EXT_DIR)"
	@echo "  TCL=$(TCL)$(if $(filter 1,$(TCL)), (the Tcl extensions are built), (no Tcl: the C library alone))"
	@echo "  TCL9_INCLUDE=$(TCL9_INCLUDE)"
	@echo "  TCL9_STUB=$(TCL9_STUB)"
	@echo "  TCLSH9=$(TCLSH9)"
	@echo "  JOBS=$(JOBS) BUILD_TYPE=$(BUILD_TYPE) VPX_TARGET=$(if $(VPX_TARGET),$(VPX_TARGET),(native))"
	@echo "  CMAKE=$(CMAKE) NINJA=$(NINJA) CTEST=$(CTEST) GCOV=$(GCOV)"

# ---- sources -------------------------------------------------------------
# Every download one way: curl -f, into <target>.part, checked, and only then
# moved to the name the unpack rules look for, so a download that fails its
# checksum never becomes a tarball the next run builds.
#   $(call fetch,URL,SHA256)
define fetch
	@if [ "$(OFFLINE)" = 1 ]; then \
	    echo "another-rtc: OFFLINE=1, but $@ is not there: the offline build's sources lack it" >&2; exit 1; fi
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
	 echo "    git -C $(ANOTHER_RTC_DIR) submodule update --init --recursive third_party/libdatachannel"; \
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
##   archives libanother_rtc links (and, with TCL=1, their Tcl bindings' targets)
engines: $(RTCMA_LIB) $(RTCMV_LIB)

# One configure per tree. RTCMA_TEST_NULL_BACKEND builds rtcma_testnull,
# rtc-ma on miniaudio's null backend, beside the engine: the headless tests
# and libanother_rtc's suite link it, nothing shipped does. The install RPATHs
# are the extensions' ($ORIGIN/../rtc: libdatachannel.so sits in EXT_DIR/rtc).
$(RTCMA_STAMP): $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(RTCMA_TREE) -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON \
	    $(RTCMA_TCL_CMAKE) $(TCLSH_CMAKE) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	touch $@

$(RTCMV_STAMP): $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(RTCMV_TREE) -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    $(RTCMV_TCL_CMAKE) $(TCLSH_CMAKE) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	touch $@

$(RTCMA_LIB): $(RTCMA_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMA_TREE) -j $(JOBS) rtcma rtcma_testnull
	touch $@

$(RTCMV_LIB): $(RTCMV_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMV_TREE) -j $(JOBS) rtcmv
	touch $@

# ---- the Tcl extensions (TCL=1) ------------------------------------------
##
## tcl-ext: the three Tcl 9 extensions over the engines and libdatachannel,
##   installed as EXT_DIR/rtc, EXT_DIR/rtcma and EXT_DIR/rtcmv (needs Tcl)
tcl-ext: rtc rtcma rtcmv

## libdatachannel: the shared library, installed to BUILD_DIR/prefix (its
##   .so is copied beside rtc.so; rtcma and rtcmv link the same copy)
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
##   a host that links the bindings into one archive (libtacky.a)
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

## rtc: the libdatachannel binding (ext/rtc) -> EXT_DIR/rtc/, RUNPATH $ORIGIN
rtc: $(EXT_DIR)/rtc/rtc.so

# On the installed config file, not the PHONY `libdatachannel`: a PHONY
# prerequisite would re-run the copy step on every make.
$(EXT_DIR)/rtc/rtc.so: $(RTC_TCL_SRC)/CMakeLists.txt $(RTC_TCL_SRCS) $(LIBDC_CONFIG)
	$(NEED_TCL)
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(BUILD_DIR)/rtc -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    $(TCLSH_CMAKE) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN'
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtc -j $(JOBS) rtc_tcl
	mkdir -p $(EXT_DIR)/rtc
	rm -f $(EXT_DIR)/rtc/libdatachannel.so*
	cp -a $(RTC_PREFIX)/lib/libdatachannel.so* $(EXT_DIR)/rtc/
	cp $(BUILD_DIR)/rtc/tcl/rtc.so $(BUILD_DIR)/rtc/tcl/pkgIndex.tcl $(EXT_DIR)/rtc/
	touch $@

## rtcma: the audio engine's binding (rtc-ma, Opus bundled) -> EXT_DIR/rtcma/,
##   RUNPATH $ORIGIN/../rtc
rtcma: $(EXT_DIR)/rtcma/rtcma.so

$(EXT_DIR)/rtcma/rtcma.so: $(RTCMA_STAMP)
	$(NEED_TCL)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMA_TREE) -j $(JOBS) rtcma_tcl
	mkdir -p $(EXT_DIR)/rtcma
	cp $(RTCMA_TREE)/tcl/rtcma.so $(RTCMA_TREE)/tcl/pkgIndex.tcl $(EXT_DIR)/rtcma/
	touch $@

## rtcmv: the video engine's binding (rtc-mv, libvpx bundled) -> EXT_DIR/rtcmv/,
##   RUNPATH $ORIGIN/../rtc
rtcmv: $(EXT_DIR)/rtcmv/rtcmv.so

$(EXT_DIR)/rtcmv/rtcmv.so: $(RTCMV_STAMP)
	$(NEED_TCL)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMV_TREE) -j $(JOBS) rtcmv_tcl
	mkdir -p $(EXT_DIR)/rtcmv
	cp $(RTCMV_TREE)/tcl/rtcmv.so $(RTCMV_TREE)/tcl/pkgIndex.tcl $(EXT_DIR)/rtcmv/
	touch $@

# ---- libanother_rtc --------------------------------------------------------
# The CMake project at the top of this repository (CMakeLists.txt) builds
# include/another_rtc.h's library from src/another_rtc.c and the engines'
# archives (the trees above, with the Opus and libvpx they bundled). No Tcl
# anywhere in it.
#   $(call another_rtc_configure,TREE,RTCMA_TREE,RTCMV_TREE,EXTRA_CMAKE_ARGS)
define another_rtc_configure
	$(CMAKE_ENV) $(CMAKE) -S $(ANOTHER_RTC_DIR) -B $(1) -G Ninja \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DANOTHER_RTC_RTCMA_LIBRARY=$(2)/librtcma.a \
	    -DANOTHER_RTC_RTCMA_TESTNULL_LIBRARY=$(2)/librtcma_testnull.a \
	    -DANOTHER_RTC_OPUS_LIBRARY=$(2)/vendor/lib/libopus.a \
	    -DANOTHER_RTC_RTCMV_LIBRARY=$(3)/librtcmv.a \
	    -DANOTHER_RTC_VPX_LIBRARY=$(3)/vendor/lib/libvpx.a $(4)
endef

##
## lib: libanother_rtc, the C library of include/another_rtc.h, shared (libanother_rtc.so.1,
##   rtc-ma, rtc-mv, Opus and libvpx inside, linking libdatachannel.so) and
##   static (libanother_rtc.a, the same objects merged), into BUILD_DIR/another_rtc
lib: $(BUILD_DIR)/another_rtc/libanother_rtc.a

$(BUILD_DIR)/another_rtc/libanother_rtc.a: $(ANOTHER_RTC_SRCS) $(RTCMA_LIB) $(RTCMV_LIB)
	$(call another_rtc_configure,$(BUILD_DIR)/another_rtc,$(RTCMA_TREE),$(RTCMV_TREE),-DCMAKE_BUILD_TYPE=$(BUILD_TYPE))
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/another_rtc -j $(JOBS) another_rtc another_rtc_static
	touch $@

## install: libanother_rtc.so*, libanother_rtc.a, the libdatachannel.so* they link,
##   include/another_rtc.h and lib/pkgconfig/another_rtc.pc into PREFIX (in the container
##   only this checkout is mounted: a PREFIX under it, or HOST=1)
PREFIX ?= /usr/local
install: lib
	$(CMAKE) --install $(BUILD_DIR)/another_rtc --prefix $(abspath $(PREFIX))

# ---- tests ---------------------------------------------------------------
##
## test: the engines' ctest suites and libanother_rtc's; with TCL=1 also the
##   extensions' load check and the rtc binding's tcltest suites
test: test-audio test-video test-another-rtc $(if $(filter 1,$(TCL)),test-load test-rtc)

## test-load: the three extensions load from EXT_DIR under TCLSH9, rtcma
##   enumerates audio devices and rtcmv cameras (a machine may have none)
test-load: tcl-ext
	$(NEED_TCL)
	$(call load_check,$(EXT_DIR))

# $(call load_check,EXT): the load check over the extensions in EXT. A
# script file, not stdin: tclsh exits 0 on stdin errors.
define load_check
	@f=$(BUILD_DIR)/.load-test.tcl; mkdir -p $(BUILD_DIR); \
	 printf '%s\n' \
	   'lappend auto_path [file join $$::env(EXT) rtc] [file join $$::env(EXT) rtcma] [file join $$::env(EXT) rtcmv]' \
	   'set bad 0' \
	   'foreach pkgName {another_rtc::rtc another_rtc::audio another_rtc::video} {' \
	   '  if {[catch {package require $$pkgName} e]} { puts "FAIL $$pkgName: $$e"; incr bad } else { puts "ok   $$pkgName $$e" }' \
	   '}' \
	   'if {!$$bad} { if {[catch {another_rtc::audio::enumerate-devices} d]} { puts "FAIL enumerate-devices: $$d"; incr bad } else { puts "ok   enumerate-devices: [llength $$d] entries" } }' \
	   'if {!$$bad} { if {[catch {another_rtc::video::enumerate-cameras} d]} { puts "FAIL enumerate-cameras: $$d"; incr bad } else { puts "ok   enumerate-cameras: [llength $$d] entries" } }' \
	   'exit $$bad' > $$f; \
	 EXT=$(1) $(TCLSH9) $$f; rc=$$?; rm -f $$f; exit $$rc
endef

## test-rtc: the binding's tcltest suites (ctest over BUILD_DIR/rtc)
test-rtc: rtc
	$(NEED_TCL)
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(BUILD_DIR)/rtc $(TCLSH_CMAKE)
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtc -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/rtc --output-on-failure -j $(JOBS)

## test-audio: rtc-ma's ctest suite, the `audible` label (a real device)
##   left out; the headless tests run on rtcma_testnull, miniaudio's null
##   backend, built beside the engine (the engine itself never carries it);
##   with TCL=1 the suite includes its Tcl binding's tests
test-audio: $(RTCMA_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMA_TREE) -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(RTCMA_TREE) -LE audible --output-on-failure -j $(JOBS)

## test-video: rtc-mv's ctest suite whole, on the synthetic camera
##   (RTCMV_CAMERA=test); with TCL=1 including its Tcl binding's test
test-video: $(RTCMV_STAMP)
	$(CMAKE_ENV) $(NINJA) -C $(RTCMV_TREE) -j $(JOBS)
	$(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(RTCMV_TREE) --output-on-failure -j $(JOBS)

## test-another-rtc: libanother_rtc's C tests: test_another_rtc (a loopback call between two
##   backends in one process on rtc-ma's null backend and rtc-mv's test
##   camera, the data channel, every error path) and test_another_rtc_shared
##   (the shared library through another_rtc.h alone)
test-another-rtc: lib
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/another_rtc -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/another_rtc --output-on-failure -j $(JOBS)

# ---- coverage ------------------------------------------------------------
# Our C (rtc-ma, rtc-mv, libanother_rtc and, with TCL=1, the rtc binding),
# each configured as the build does it, in a tree of its own under
# COV_DIR/media with --coverage on our targets only (CMAKE_C_FLAGS does not
# reach the bundled Opus and libvpx, which stay Release; libdatachannel is
# the ordinary prefix). Built with the tests; with TCL=1 the extensions are
# installed into COV_DIR/ext/{rtc,rtcma,rtcmv} so a host's own suites can
# load the instrumented copies between coverage-build and coverage-report.
# Run through the ctest suites (rtc-ma's `audible` left out and its
# null-backend tests built, rtc-mv on RTCMV_CAMERA=test with
# RTCMV_TESTING=ON, the seams its fake V4L2 device, libvpx failures and held
# decode thread need) and, with Tcl, the load check. gcov over every object
# the libraries, extensions and tests link (not the *_static archives, which
# nothing runs) writes COV_DIR/c/<tree>.gcov.txt; a source built into two
# objects is one row (tools/gcov-union.py, which also writes the lines no
# object ran to COV_DIR/c/<tree>.missed), and tools/coverage-report.py
# prints the per-file table.
COV_MEDIA       := $(COV_DIR)/media
COV_MEDIA_TREES := rtcma rtcmv another_rtc $(if $(filter 1,$(TCL)),rtc)
COV_CMAKE := -G Ninja -DCMAKE_BUILD_TYPE=Release \
    '-DCMAKE_C_FLAGS_RELEASE=-O0 -g -DNDEBUG' -DCMAKE_C_FLAGS=--coverage \
    -DCMAKE_EXE_LINKER_FLAGS=--coverage -DCMAKE_MODULE_LINKER_FLAGS=--coverage \
    -DCMAKE_SHARED_LINKER_FLAGS=--coverage \
    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON $(TCLSH_CMAKE)

##
## coverage: coverage-build, coverage-run and coverage-report in turn
coverage: coverage-build coverage-run coverage-report

## coverage-build: the instrumented trees in COV_DIR/media; with TCL=1 the
##   extensions installed into COV_DIR/ext/{rtc,rtcma,rtcmv}
coverage-build: $(LIBDC_CONFIG) $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(COV_MEDIA)/rtcma $(COV_CMAKE) \
	    -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON \
	    $(RTCMA_TCL_CMAKE) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(COV_MEDIA)/rtcmv $(COV_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_TESTING=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    $(RTCMV_TCL_CMAKE) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(call another_rtc_configure,$(COV_MEDIA)/another_rtc,$(COV_MEDIA)/rtcma,$(COV_MEDIA)/rtcmv,$(COV_CMAKE))
ifeq ($(TCL),1)
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(COV_MEDIA)/rtc $(COV_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN'
endif
	for t in $(COV_MEDIA_TREES); do $(CMAKE_ENV) $(NINJA) -C $(COV_MEDIA)/$$t -j $(JOBS) || exit 1; done
ifeq ($(TCL),1)
	rm -rf $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	mkdir -p $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	cp -a $(RTC_PREFIX)/lib/libdatachannel.so* $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtc/tcl/rtc.so $(COV_MEDIA)/rtc/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtcma/tcl/rtcma.so $(COV_MEDIA)/rtcma/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcma/
	cp $(COV_MEDIA)/rtcmv/tcl/rtcmv.so $(COV_MEDIA)/rtcmv/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcmv/
endif
	find $(COV_MEDIA) -name '*.gcda' -delete

## coverage-run: the ctest suites (and, with TCL=1, the load check) over the
##   instrumented build. A failing test still measures what it ran: reported,
##   not a gate (`make test` is).
coverage-run:
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtcma -LE audible --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcma ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(COV_MEDIA)/rtcmv --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcmv ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/another_rtc --output-on-failure -j $(JOBS) \
	    || echo "coverage: another-rtc ctest failed (above)"
ifeq ($(TCL),1)
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtc --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtc ctest failed (above)"
	-$(call load_check,$(COV_DIR)/ext)
endif

## coverage-report: gcov into COV_DIR/c/{rtcma,rtcmv,another_rtc,rtc}.gcov.txt
##   and .missed, then the per-file table (tools/coverage-report.py)
coverage-report:
	mkdir -p $(COV_DIR)/c
	for t in $(COV_MEDIA_TREES); do \
	    rm -rf $(COV_MEDIA)/gcov-$$t && mkdir -p $(COV_MEDIA)/gcov-$$t && \
	    ( cd $(COV_MEDIA)/gcov-$$t && find $(COV_MEDIA)/$$t -name '*.gcno' -not -path '*_static.dir/*' \
	        -not -path '*/_opus/*' -not -path '*/_vpx/*' | sort | xargs $(GCOV) -p ) \
	      > $(COV_DIR)/c/$$t.gcov.txt 2>&1 || exit 1; \
	    $(PYTHON3) $(ANOTHER_RTC_DIR)/tools/gcov-union.py $(COV_DIR)/c/$$t.gcov.txt $(COV_MEDIA)/gcov-$$t || exit 1; \
	done
	$(PYTHON3) $(ANOTHER_RTC_DIR)/tools/coverage-report.py --root $(ANOTHER_RTC_DIR) $(addprefix $(COV_DIR)/c/,$(addsuffix .gcov.txt,$(COV_MEDIA_TREES)))

# ---- the binding's generator ---------------------------------------------
# ext/rtc/tools/gen.tcl writes ext/rtc/tcl/rtc_generated.{c,h} from
# libdatachannel's rtc.h (the submodule's); the hand-written rest is
# ext/rtc/tcl/rtc_special.c.
GEN_HEADER    := $(LIBDC_SRC)/include/rtc/rtc.h

##
## generate: regenerate ext/rtc/tcl/rtc_generated.{c,h} from the submodule's rtc.h
##   (after moving the submodule; review and commit the diff)
generate: $(LIBDC_SRC)/CMakeLists.txt
	$(NEED_TCL)
	cd $(RTC_TCL_SRC) && $(TCLSH9) tools/gen.tcl -h $(GEN_HEADER) -o tcl/rtc_generated.c

## check-generated: the checked-in rtc_generated.{c,h} are what generate
##   would write now
check-generated: $(LIBDC_SRC)/CMakeLists.txt
	$(NEED_TCL)
	@d=$$(mktemp -d); trap 'rm -rf $$d' EXIT; mkdir -p $$d/tcl; \
	 cd $$d && $(TCLSH9) $(RTC_TCL_SRC)/tools/gen.tcl -h $(GEN_HEADER) -o tcl/rtc_generated.c 2>/dev/null && \
	 diff -u $(RTC_TCL_SRC)/tcl/rtc_generated.c tcl/rtc_generated.c && \
	 diff -u $(RTC_TCL_SRC)/tcl/rtc_generated.h tcl/rtc_generated.h && \
	 echo "check-generated: ext/rtc/tcl/rtc_generated.{c,h} are current"

# ---- Windows x64 (MinGW-w64) ---------------------------------------------
# The three extensions as Windows DLLs, cross-built in the windows image
# (docker/windows.Dockerfile, another-rtc-build:windows: Fedora's mingw64
# toolchain on Rocky, nasm, a native tclsh9.0): `make win-tcl-ext` from a
# Linux host, which docker/run.sh windows runs as docker/in-image.sh
# win-tcl-ext with every tree under _build/windows. libtacky's platforms/windows.mk and its win-lib cross-build
# the same sources for its static archive (libtacky-win.a); this is the
# loadable form of the same thing, ported from there:
#
#   win-libressl        LibreSSL, static, into WIN_BUILD_DIR/prefix
#   win-tclstub         libtclstub.a from Tcl's own win/configure, for MinGW
#                       (the image's tclsh is a native one), and Tcl's
#                       headers from the same tarball (TCL_VER, checksummed)
#   win-libdatachannel  the patched libdatachannel, a DLL over that LibreSSL,
#                       into WIN_BUILD_DIR/prefix (bin/libdatachannel.dll)
#   win-tcl-ext         the three bindings against those, installed as
#                       WIN_EXT_DIR/{rtc,rtcma,rtcmv}/<name>.dll + pkgIndex.tcl,
#                       then win-verify
#
# Every DLL links its GCC runtime statically (-static: libgcc, libstdc++,
# winpthread), so the only non-system DLL any of them imports is
# libdatachannel.dll; a copy sits in each of the three directories (Tcl's
# `load` searches the loaded DLL's own directory, and Windows takes a module
# already loaded under the same name, so the three share one instance in
# whatever order they load). The libdatachannel source is the native rules'
# patched copy (BUILD_DIR/libdatachannel-src), and Opus and libvpx their
# unpacked trees, compiled here by the bindings with the cross compilers.
# rtc-mv has no Windows camera backend yet: receive-only, as in libtacky.
WIN_TRIPLE     ?= x86_64-w64-mingw32
WIN_SYSROOT    ?= /usr/$(WIN_TRIPLE)/sys-root/mingw
WIN_BUILD_DIR  ?= $(BUILD_DIR)/windows
override WIN_BUILD_DIR := $(abspath $(WIN_BUILD_DIR))
WIN_EXT_DIR    ?= $(WIN_BUILD_DIR)/ext
override WIN_EXT_DIR := $(abspath $(WIN_EXT_DIR))
WIN_VPX_TARGET ?= x86_64-win64-gcc
# A native tclsh for the bindings' test directories' configure (nothing runs
# a Windows test here: no Windows to run it on).
WIN_TCLSH      ?= $(TCLSH9)

# Tcl, for the MinGW stub library and the headers: the windows image's own
# native Tcl's pin.
TCL_VER        := 9.0.3
TCL_URL        := https://prdownloads.sourceforge.net/tcl/tcl$(TCL_VER)-src.tar.gz
TCL_TAR        := $(DL_DIR)/tcl$(TCL_VER)-src.tar.gz
TCL_SHA256     := 2537ba0c86112c8c953f7c09d33f134dd45c0fb3a71f2d7f7691fd301d2c33a6

W_PREFIX       := $(WIN_BUILD_DIR)/prefix
W_TOOLCHAIN    := $(WIN_BUILD_DIR)/mingw-toolchain.cmake
W_SSL          := $(W_PREFIX)/lib/libssl.a
W_TCL_SRC      := $(WIN_BUILD_DIR)/tcl$(TCL_VER)
W_TCL_INCLUDE  := $(W_TCL_SRC)/generic
W_TCLSTUB      := $(WIN_BUILD_DIR)/tclstub/libtclstub.a
W_LIBDC_CONFIG := $(W_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
W_OBJDUMP      := $(WIN_TRIPLE)-objdump
W_STRIP        := $(WIN_TRIPLE)-strip
W_DLLS         := $(WIN_EXT_DIR)/rtc/rtc.dll $(WIN_EXT_DIR)/rtcma/rtcma.dll $(WIN_EXT_DIR)/rtcmv/rtcmv.dll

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

.PHONY: win-tcl-ext win-libressl win-tclstub win-libdatachannel win-codecs win-verify win-clean

# The toolchain: libtacky's platforms/mingw-w64-toolchain.cmake, with the
# triple and sysroot fixed inside, so ExternalProject sub-builds that forward
# only CMAKE_TOOLCHAIN_FILE find the same headers. Rewritten when this
# Makefile changes.
$(W_TOOLCHAIN): $(ANOTHER_RTC_DIR)/Makefile
	mkdir -p $(@D)
	printf '%s\n' \
	  '# Generated by another-rtc/Makefile: the MinGW-w64 cross toolchain.' \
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
	  echo "another-rtc: no MinGW compiler ($(WIN_TRIPLE)-gcc) on PATH: the win-* goals"; \
	  echo "  run in the windows image (make win-tcl-ext from a Linux host)"; exit 1; }
endef

##
## win-tcl-ext: the three extensions as Windows x64 DLLs (MinGW-w64), into
##   WIN_EXT_DIR/{rtc,rtcma,rtcmv}, each beside a libdatachannel.dll; then
##   win-verify. In the windows image (the tree under _build/windows)
win-tcl-ext: $(W_DLLS)
	$(win_verify)

## win-libressl, win-tclstub, win-libdatachannel, win-codecs: its parts
win-libressl: $(W_SSL)
win-tclstub: $(W_TCLSTUB)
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

$(TCL_TAR):
	$(call fetch,$(TCL_URL),$(TCL_SHA256))

$(W_TCL_INCLUDE)/tcl.h: $(TCL_TAR)
	@echo "$(TCL_SHA256)  $(TCL_TAR)" | sha256sum -c --quiet -
	rm -rf $(W_TCL_SRC)
	mkdir -p $(WIN_BUILD_DIR)
	tar xzf $(TCL_TAR) -C $(WIN_BUILD_DIR)
	touch $@

# Tcl's win/configure for the MinGW host and its own stub-library rule, so
# the objects get exactly the defines Tcl's build gives them. Its make runs
# with this make's command-line variables cleared: Tcl's win/Makefile has a
# BUILD_DIR of its own, which ours would override.
$(W_TCLSTUB): $(W_TCL_INCLUDE)/tcl.h
	$(W_CHECK_MINGW)
	rm -rf $(@D)
	mkdir -p $(@D)
	cd $(@D) && $(W_TCL_SRC)/win/configure --host=$(WIN_TRIPLE) --enable-64bit \
	    --prefix=$(@D)/prefix >configure.log
	cd $(@D) && env -u MAKEFLAGS -u MFLAGS -u MAKEOVERRIDES -u MAKELEVEL \
	    make -j $(JOBS) $$(sed -n 's/^TCL_STUB_LIB_FILE[ \t]*=[ \t]*//p' Makefile)
	cp $(@D)/$$(sed -n 's/^TCL_STUB_LIB_FILE[ \t]*=[ \t]*//p' $(@D)/Makefile) $@.tmp
	mv $@.tmp $@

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

W_BIND_DEPS := $(W_TOOLCHAIN) $(W_LIBDC_CONFIG) $(W_TCLSTUB)
# $(call w_install,TREE,NAME): the DLL and its pkgIndex.tcl into
# WIN_EXT_DIR/TREE, beside a copy of libdatachannel.dll, both stripped (the
# build trees keep the symbols: libdatachannel.dll is 20 MB with them, most
# of it the static libstdc++'s).
define w_install
	mkdir -p $(WIN_EXT_DIR)/$(1)
	cp $(W_PREFIX)/bin/libdatachannel.dll $(WIN_EXT_DIR)/$(1)/
	cp $(WIN_BUILD_DIR)/$(1)/tcl/$(2).dll $(WIN_BUILD_DIR)/$(1)/tcl/pkgIndex.tcl $(WIN_EXT_DIR)/$(1)/
	$(W_STRIP) --strip-unneeded $(WIN_EXT_DIR)/$(1)/libdatachannel.dll $(WIN_EXT_DIR)/$(1)/$(2).dll
endef

$(WIN_EXT_DIR)/rtc/rtc.dll: $(RTC_TCL_SRC)/CMakeLists.txt $(RTC_TCL_SRCS) $(W_BIND_DEPS)
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(WIN_BUILD_DIR)/rtc $(W_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(W_TCL_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(W_TCLSTUB) \
	    -DRTC_TCLSH=$(WIN_TCLSH)
	$(CMAKE_ENV) $(NINJA) -C $(WIN_BUILD_DIR)/rtc -j $(JOBS) rtc_tcl
	$(call w_install,rtc,rtc)

$(WIN_EXT_DIR)/rtcma/rtcma.dll: $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(W_BIND_DEPS)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(WIN_BUILD_DIR)/rtcma $(W_CMAKE) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(W_TCL_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(W_TCLSTUB) \
	    -DRTCMA_TCLSH=$(WIN_TCLSH)
	$(CMAKE_ENV) $(NINJA) -C $(WIN_BUILD_DIR)/rtcma -j $(JOBS) rtcma_tcl
	$(call w_install,rtcma,rtcma)

# libvpx's configure derives CC/CXX/AR/LD/NM/STRIP from the CROSS prefix; the
# assembler is named so the x86 SIMD is nasm's and not left to its search.
$(WIN_EXT_DIR)/rtcmv/rtcmv.dll: $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(W_BIND_DEPS)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(WIN_BUILD_DIR)/rtcmv $(W_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUILD_TK=OFF \
	    -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(WIN_VPX_TARGET) \
	    '-DRTCMV_LIBVPX_ENV=CROSS=$(WIN_TRIPLE)-;AS=nasm' \
	    -DRTCMV_TCL_INCLUDE_DIR=$(W_TCL_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(W_TCLSTUB) \
	    -DRTCMV_TCLSH=$(WIN_TCLSH)
	$(CMAKE_ENV) $(NINJA) -C $(WIN_BUILD_DIR)/rtcmv -j $(JOBS) rtcmv_tcl
	$(call w_install,rtcmv,rtcmv)

## win-verify: every DLL under WIN_EXT_DIR is PE32+ x86-64 and imports
##   nothing but Windows' own DLLs and libdatachannel.dll (no Tcl DLL: the
##   extensions are stubs-linked; no MinGW runtime DLL: linked statically)
win-verify:
	$(win_verify)

W_ALLOWED_DLLS := libdatachannel.dll kernel32.dll user32.dll gdi32.dll advapi32.dll \
    ws2_32.dll bcrypt.dll iphlpapi.dll ole32.dll oleaut32.dll shell32.dll \
    winmm.dll crypt32.dll msvcrt.dll ucrtbase.dll
define win_verify
	@bad=0; for d in $(WIN_EXT_DIR)/*/*.dll; do \
	  fmt=$$($(W_OBJDUMP) -f $$d | sed -n 's/.*file format //p'); \
	  imp=$$($(W_OBJDUMP) -p $$d | sed -n 's/^[ \t]*DLL Name: //p' | tr 'A-Z' 'a-z' | sort -u | tr '\n' ' '); \
	  printf '%-40s %-12s %8s bytes  imports: %s\n' "$${d#$(WIN_EXT_DIR)/}" "$$fmt" "$$(stat -c %s $$d)" "$$imp"; \
	  [ "$$fmt" = pei-x86-64 ] || { echo "  not a PE32+ x86-64 DLL"; bad=1; }; \
	  for i in $$imp; do case " $(W_ALLOWED_DLLS) " in *" $$i "*) ;; \
	    api-ms-win-*) ;; *) echo "  unexpected import $$i"; bad=1 ;; esac; done; \
	 done; exit $$bad
endef

## win-clean: drop WIN_BUILD_DIR
win-clean:
	rm -rf $(WIN_BUILD_DIR)

# ---- cleaning ------------------------------------------------------------
##
## clean: the cmake trees, the patched libdatachannel copy, the prefixes
##   (the own LibreSSL's too) and the installed extensions (not DL_DIR's
##   tarballs, nor WIN_BUILD_DIR: win-clean)
clean:
	rm -rf $(BUILD_DIR)/rtc $(BUILD_DIR)/rtcma $(BUILD_DIR)/rtcmv $(BUILD_DIR)/another_rtc \
	       $(BUILD_DIR)/libdatachannel $(BUILD_DIR)/static $(LIBDC_BUILD_SRC) $(RTC_PREFIX) \
	       $(OPUS_SRC) $(VPX_SRC) $(COV_MEDIA) $(BUILD_DIR)/libressl \
	       $(EXT_DIR)/rtc $(EXT_DIR)/rtcma $(EXT_DIR)/rtcmv

## distclean: clean, and the downloaded tarballs
distclean: clean
	rm -f $(OPUS_TAR) $(VPX_TAR) $(LIBRESSL_TAR) $(TCL_TAR)

endif # DELEGATE
