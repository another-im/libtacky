# nanortc -- the in-process media stack: libdatachannel (patched, shared),
# Opus and libvpx (fetched by checksum, bundled statically), the audio engine
# rtc-ma, the video engine rtc-mv and the libdatachannel Tcl binding tcl/,
# built into three Tcl 9 extensions:
#
#   EXT_DIR/rtc/{rtc.so,pkgIndex.tcl,libdatachannel.so*}  tackymedia::datachannel::rtc
#   EXT_DIR/rtcma/{rtcma.so,pkgIndex.tcl}                 tackymedia::datachannel::audio
#   EXT_DIR/rtcmv/{rtcmv.so,pkgIndex.tcl}                 tackymedia::datachannel::video
#
# rtc.so's RUNPATH is $ORIGIN and rtcma.so's and rtcmv.so's $ORIGIN/../rtc,
# so the three directories load from wherever EXT_DIR ends up. libtacky
# builds them through this file when MEDIA_BACKEND=nanortc (README.md).
#
#   make help        the goals and the variables

NANORTC_DIR   := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# ---- what a caller sets --------------------------------------------------
# Every tree is a `?=` a caller may move, made absolute here: cmake and the
# copy steps run in other directories, and make matches a prerequisite to a
# rule by its text.
BUILD_DIR     ?= $(NANORTC_DIR)/_build
override BUILD_DIR := $(abspath $(BUILD_DIR))
EXT_DIR       ?= $(BUILD_DIR)/ext
override EXT_DIR := $(abspath $(EXT_DIR))
DL_DIR        ?= $(BUILD_DIR)/dl
override DL_DIR := $(abspath $(DL_DIR))
COV_DIR       ?= $(BUILD_DIR)/cov
override COV_DIR := $(abspath $(COV_DIR))
# The crypto library libdatachannel's DTLS-SRTP is built against: a prefix
# with lib/libssl.a, lib/libcrypto.a and include/ (libtacky passes its
# LibreSSL). Empty: cmake's own find_package(OpenSSL), the system's.
LIBRESSL_PREFIX ?=
override LIBRESSL_PREFIX := $(if $(LIBRESSL_PREFIX),$(abspath $(LIBRESSL_PREFIX)))
# Tcl 9: headers, the stub library and an interpreter for the tests and the
# generator. The another-im build images name theirs in the environment.
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)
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
# libdatachannel is the submodule third_party/libdatachannel (v0.24.3);
# Opus and libvpx are release tarballs, fetched by version and checksum.
LIBDC_SRC     := $(NANORTC_DIR)/third_party/libdatachannel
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

# ---- our sources ---------------------------------------------------------
RTC_TCL_SRC   := $(NANORTC_DIR)/tcl
RTCMA_SRC     := $(NANORTC_DIR)/rtc-ma
RTCMV_SRC     := $(NANORTC_DIR)/rtc-mv
# So an edit rebuilds the extension: cmake's own graph only helps once make
# has decided to run it at all.
RTC_TCL_SRCS  := $(wildcard $(RTC_TCL_SRC)/*.c $(RTC_TCL_SRC)/*/*.c $(RTC_TCL_SRC)/*/*.h)
RTCMA_SRCS    := $(wildcard $(RTCMA_SRC)/*/*.c $(RTCMA_SRC)/*/*.h)
RTCMV_SRCS    := $(wildcard $(RTCMV_SRC)/*/*.c $(RTCMV_SRC)/*/*.h)
LIBDC_PATCHES := $(sort $(wildcard $(NANORTC_DIR)/patches/libdatachannel-*.patch))

# ---- the build tree ------------------------------------------------------
RTC_PREFIX    := $(BUILD_DIR)/prefix
LIBDC_CONFIG  := $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_STATIC_PREFIX := $(BUILD_DIR)/static/prefix
LIBDC_STATIC_CONFIG := $(LIBDC_STATIC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake
LIBDC_BUILD_SRC   := $(BUILD_DIR)/libdatachannel-src
LIBDC_BUILD_STAMP := $(LIBDC_BUILD_SRC)/.nanortc-patched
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
# The test binaries carry no RUNPATH; libdatachannel is shared from the prefix.
TEST_LDPATH    = LD_LIBRARY_PATH=$(RTC_PREFIX)/lib$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH))

.DEFAULT_GOAL := help
.PHONY: help sources tcl-ext rtc rtcma rtcmv libdatachannel libdatachannel-static codecs \
        test test-load test-rtc test-audio test-video \
        coverage coverage-build coverage-run coverage-report \
        generate check-generated clean distclean

## help: this list
help:
	@echo "nanortc -- libtacky's optional native media backend (MEDIA_BACKEND=nanortc)"
	@echo
	@echo "goals:"
	@sed -n 's/^## \{0,1\}/  /p' $(firstword $(MAKEFILE_LIST))
	@echo
	@echo "variables (now):"
	@echo "  BUILD_DIR=$(BUILD_DIR)"
	@echo "  EXT_DIR=$(EXT_DIR)"
	@echo "  DL_DIR=$(DL_DIR)"
	@echo "  COV_DIR=$(COV_DIR)"
	@echo "  LIBRESSL_PREFIX=$(if $(LIBRESSL_PREFIX),$(LIBRESSL_PREFIX),(empty: the system's OpenSSL))"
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
	    echo "nanortc: OFFLINE=1, but $@ is not there: the offline build's sources lack it" >&2; exit 1; fi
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
	 echo "    git -C $(NANORTC_DIR) submodule update --init --recursive third_party/libdatachannel"; \
	 exit 1

ifneq (,$(LIBRESSL_PREFIX))
$(LIBRESSL_LIB):
	@echo "error: LIBRESSL_PREFIX=$(LIBRESSL_PREFIX) has no lib/libssl.a"; exit 1
endif

# The tree libdatachannel is compiled from: the submodule hard-linked into
# BUILD_DIR and patches/libdatachannel-*.patch applied there (each says what
# it fixes; patch replaces a file rather than writing through the link, so
# the submodule stays clean). A new patch rebuilds it, and the libraries
# configured from it start their cmake trees afresh. The stamp is made only
# once every patch applied, so a failed or partial patch leaves no target
# make would take as up to date.
$(LIBDC_BUILD_STAMP): $(LIBDC_SRC)/CMakeLists.txt $(LIBDC_PATCHES)
	rm -rf $(LIBDC_BUILD_SRC) $(BUILD_DIR)/libdatachannel $(BUILD_DIR)/static/libdatachannel
	mkdir -p $(BUILD_DIR)
	cp -al $(LIBDC_SRC) $(LIBDC_BUILD_SRC)
	for p in $(LIBDC_PATCHES); do patch -p1 -s -d $(LIBDC_BUILD_SRC) < $$p || exit 1; done
	touch $@

define LIBDC_DEPS_CHECK
	@test -f $(LIBDC_SRC)/deps/libjuice/CMakeLists.txt || { \
	   echo "error: libdatachannel's own submodules are not checked out:"; \
	   echo "  git -C $(LIBDC_SRC) submodule update --init --depth 1"; exit 1; }
endef

# ---- the extensions ------------------------------------------------------
##
## tcl-ext: libdatachannel, Opus, libvpx and the three Tcl 9 extensions,
##   installed as EXT_DIR/rtc, EXT_DIR/rtcma and EXT_DIR/rtcmv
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

## rtc: the libdatachannel binding (tcl/) -> EXT_DIR/rtc/, RUNPATH $ORIGIN
rtc: $(EXT_DIR)/rtc/rtc.so

# On the installed config file, not the PHONY `libdatachannel`: a PHONY
# prerequisite would re-run the copy step on every make.
$(EXT_DIR)/rtc/rtc.so: $(RTC_TCL_SRC)/CMakeLists.txt $(RTC_TCL_SRCS) $(LIBDC_CONFIG)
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

$(EXT_DIR)/rtcma/rtcma.so: $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(OPUS_SRC)/CMakeLists.txt $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(BUILD_DIR)/rtcma -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    $(TCLSH_CMAKE) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtcma -j $(JOBS) rtcma_tcl
	mkdir -p $(EXT_DIR)/rtcma
	cp $(BUILD_DIR)/rtcma/tcl/rtcma.so $(BUILD_DIR)/rtcma/tcl/pkgIndex.tcl $(EXT_DIR)/rtcma/
	touch $@

## rtcmv: the video engine's binding (rtc-mv, libvpx bundled) -> EXT_DIR/rtcmv/,
##   RUNPATH $ORIGIN/../rtc
rtcmv: $(EXT_DIR)/rtcmv/rtcmv.so

$(EXT_DIR)/rtcmv/rtcmv.so: $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(VPX_SRC)/configure $(LIBDC_CONFIG)
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(BUILD_DIR)/rtcmv -G Ninja \
	    -DCMAKE_BUILD_TYPE=$(BUILD_TYPE) \
	    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    -DRTCMV_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    $(TCLSH_CMAKE) \
	    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtcmv -j $(JOBS) rtcmv_tcl
	mkdir -p $(EXT_DIR)/rtcmv
	cp $(BUILD_DIR)/rtcmv/tcl/rtcmv.so $(BUILD_DIR)/rtcmv/tcl/pkgIndex.tcl $(EXT_DIR)/rtcmv/
	touch $@

# ---- tests ---------------------------------------------------------------
##
## test: everything below, against the trees tcl-ext configured
test: test-load test-rtc test-audio test-video

## test-load: the three extensions load from EXT_DIR under TCLSH9, rtcma
##   enumerates audio devices and rtcmv cameras (a machine may have none)
test-load: tcl-ext
	$(call load_check,$(EXT_DIR))

# $(call load_check,EXT): the load check over the extensions in EXT. A
# script file, not stdin: tclsh exits 0 on stdin errors.
define load_check
	@f=$(BUILD_DIR)/.load-test.tcl; mkdir -p $(BUILD_DIR); \
	 printf '%s\n' \
	   'lappend auto_path [file join $$::env(EXT) rtc] [file join $$::env(EXT) rtcma] [file join $$::env(EXT) rtcmv]' \
	   'set bad 0' \
	   'foreach pkgName {tackymedia::datachannel::rtc tackymedia::datachannel::audio tackymedia::datachannel::video} {' \
	   '  if {[catch {package require $$pkgName} e]} { puts "FAIL $$pkgName: $$e"; incr bad } else { puts "ok   $$pkgName $$e" }' \
	   '}' \
	   'if {!$$bad} { if {[catch {tacky::media::datachannel::audio::enumerate-devices} d]} { puts "FAIL enumerate-devices: $$d"; incr bad } else { puts "ok   enumerate-devices: [llength $$d] entries" } }' \
	   'if {!$$bad} { if {[catch {tacky::media::datachannel::video::enumerate-cameras} d]} { puts "FAIL enumerate-cameras: $$d"; incr bad } else { puts "ok   enumerate-cameras: [llength $$d] entries" } }' \
	   'exit $$bad' > $$f; \
	 EXT=$(1) $(TCLSH9) $$f; rc=$$?; rm -f $$f; exit $$rc
endef

## test-rtc: the binding's tcltest suites (ctest over BUILD_DIR/rtc)
test-rtc: rtc
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(BUILD_DIR)/rtc $(TCLSH_CMAKE)
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtc -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/rtc --output-on-failure -j $(JOBS)

## test-audio: rtc-ma's ctest suite, the `audible` label (a real device)
##   left out; the headless tests run on rtcma_testnull, miniaudio's null
##   backend, which RTCMA_TEST_NULL_BACKEND=ON builds beside the extension
##   (rtcma.so itself never carries it)
test-audio: rtcma
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(BUILD_DIR)/rtcma -DRTCMA_TEST_NULL_BACKEND=ON $(TCLSH_CMAKE)
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtcma -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/rtcma -LE audible --output-on-failure -j $(JOBS)

## test-video: rtc-mv's ctest suite whole, on the synthetic camera
##   (RTCMV_CAMERA=test)
test-video: rtcmv
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/rtcmv -j $(JOBS)
	$(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(BUILD_DIR)/rtcmv --output-on-failure -j $(JOBS)

# ---- coverage ------------------------------------------------------------
# Our C (rtc-ma, rtc-mv and the rtc binding), each configured as tcl-ext
# does it, in a tree of its own under COV_DIR/media with --coverage on our
# targets only (CMAKE_C_FLAGS does not reach the bundled Opus and libvpx,
# which stay Release; libdatachannel is the ordinary prefix). Built with the
# tests, installed into COV_DIR/ext/{rtc,rtcma,rtcmv} so a host's own suites
# can load the instrumented copies between coverage-build and
# coverage-report, and run through the three ctest suites (rtc-ma's
# `audible` left out and its null-backend tests built, rtc-mv on
# RTCMV_CAMERA=test with RTCMV_TESTING=ON, the seams its fake V4L2 device,
# libvpx failures and held decode thread need) and the load check. gcov over
# every object the extensions and the tests link (not the *_static archives,
# which nothing runs) writes COV_DIR/c/media-<tree>.gcov.txt; a source built
# into two objects is one row (tools/gcov-union.py, which also writes the
# lines no object ran to COV_DIR/c/media-<tree>.missed), and
# tools/coverage-report.py prints the per-file table.
COV_MEDIA       := $(COV_DIR)/media
COV_MEDIA_TREES := rtc rtcma rtcmv
COV_CMAKE := -G Ninja -DCMAKE_BUILD_TYPE=Release \
    '-DCMAKE_C_FLAGS_RELEASE=-O0 -g -DNDEBUG' -DCMAKE_C_FLAGS=--coverage \
    -DCMAKE_EXE_LINKER_FLAGS=--coverage -DCMAKE_MODULE_LINKER_FLAGS=--coverage \
    -DCMAKE_SHARED_LINKER_FLAGS=--coverage \
    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON $(TCLSH_CMAKE)

##
## coverage: coverage-build, coverage-run and coverage-report in turn
coverage: coverage-build coverage-run coverage-report

## coverage-build: the instrumented trees in COV_DIR/media, installed into
##   COV_DIR/ext/{rtc,rtcma,rtcmv}
coverage-build: $(LIBDC_CONFIG) $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure
	$(CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(COV_MEDIA)/rtc $(COV_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN'
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(COV_MEDIA)/rtcma $(COV_CMAKE) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TEST_NULL_BACKEND=ON \
	    -DRTCMA_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(COV_MEDIA)/rtcmv $(COV_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_TESTING=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    -DRTCMV_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	for t in $(COV_MEDIA_TREES); do $(CMAKE_ENV) $(NINJA) -C $(COV_MEDIA)/$$t -j $(JOBS) || exit 1; done
	rm -rf $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	mkdir -p $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	cp -a $(RTC_PREFIX)/lib/libdatachannel.so* $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtc/tcl/rtc.so $(COV_MEDIA)/rtc/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtcma/tcl/rtcma.so $(COV_MEDIA)/rtcma/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcma/
	cp $(COV_MEDIA)/rtcmv/tcl/rtcmv.so $(COV_MEDIA)/rtcmv/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcmv/
	find $(COV_MEDIA) -name '*.gcda' -delete

## coverage-run: the three ctest suites and the load check over the
##   instrumented build. A failing test still measures what it ran: reported,
##   not a gate (`make test` is).
coverage-run:
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtc --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtc ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtcma -LE audible --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcma ctest failed (above)"
	cd $(COV_MEDIA) && $(TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(COV_MEDIA)/rtcmv --output-on-failure -j $(JOBS) \
	    || echo "coverage: rtcmv ctest failed (above)"
	-$(call load_check,$(COV_DIR)/ext)

## coverage-report: gcov into COV_DIR/c/media-{rtc,rtcma,rtcmv}.gcov.txt and
##   .missed, then the per-file table (tools/coverage-report.py)
coverage-report:
	mkdir -p $(COV_DIR)/c
	for t in $(COV_MEDIA_TREES); do \
	    rm -rf $(COV_MEDIA)/gcov-$$t && mkdir -p $(COV_MEDIA)/gcov-$$t && \
	    ( cd $(COV_MEDIA)/gcov-$$t && find $(COV_MEDIA)/$$t -name '*.gcno' -not -path '*_static.dir/*' \
	        -not -path '*/_opus/*' -not -path '*/_vpx/*' | sort | xargs $(GCOV) -p ) \
	      > $(COV_DIR)/c/media-$$t.gcov.txt 2>&1 || exit 1; \
	    $(PYTHON3) $(NANORTC_DIR)/tools/gcov-union.py $(COV_DIR)/c/media-$$t.gcov.txt $(COV_MEDIA)/gcov-$$t || exit 1; \
	done
	$(PYTHON3) $(NANORTC_DIR)/tools/coverage-report.py --root $(NANORTC_DIR) $(addprefix $(COV_DIR)/c/media-,$(addsuffix .gcov.txt,$(COV_MEDIA_TREES)))

# ---- the binding's generator ---------------------------------------------
# tcl/tools/gen.tcl writes tcl/tcl/rtc_generated.{c,h} from libdatachannel's
# rtc.h (the submodule's); the hand-written rest is tcl/tcl/rtc_special.c.
GEN_HEADER    := $(LIBDC_SRC)/include/rtc/rtc.h

##
## generate: regenerate tcl/tcl/rtc_generated.{c,h} from the submodule's rtc.h
##   (after moving the submodule; review and commit the diff)
generate: $(LIBDC_SRC)/CMakeLists.txt
	cd $(RTC_TCL_SRC) && $(TCLSH9) tools/gen.tcl -h $(GEN_HEADER) -o tcl/rtc_generated.c

## check-generated: the checked-in rtc_generated.{c,h} are what generate
##   would write now
check-generated: $(LIBDC_SRC)/CMakeLists.txt
	@d=$$(mktemp -d); trap 'rm -rf $$d' EXIT; mkdir -p $$d/tcl; \
	 cd $$d && $(TCLSH9) $(RTC_TCL_SRC)/tools/gen.tcl -h $(GEN_HEADER) -o tcl/rtc_generated.c 2>/dev/null && \
	 diff -u $(RTC_TCL_SRC)/tcl/rtc_generated.c tcl/rtc_generated.c && \
	 diff -u $(RTC_TCL_SRC)/tcl/rtc_generated.h tcl/rtc_generated.h && \
	 echo "check-generated: tcl/tcl/rtc_generated.{c,h} are current"

# ---- cleaning ------------------------------------------------------------
##
## clean: the cmake trees, the patched libdatachannel copy, the prefixes and
##   the installed extensions (not DL_DIR's tarballs)
clean:
	rm -rf $(BUILD_DIR)/rtc $(BUILD_DIR)/rtcma $(BUILD_DIR)/rtcmv \
	       $(BUILD_DIR)/libdatachannel $(BUILD_DIR)/static $(LIBDC_BUILD_SRC) $(RTC_PREFIX) \
	       $(OPUS_SRC) $(VPX_SRC) $(COV_MEDIA) \
	       $(EXT_DIR)/rtc $(EXT_DIR)/rtcma $(EXT_DIR)/rtcmv

## distclean: clean, and the downloaded tarballs
distclean: clean
	rm -f $(OPUS_TAR) $(VPX_TAR)
