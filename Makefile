# libtacky -- the Tcl client library, bundled by tcl.mk into libtacky.a.
#
# anotherim-desktop links that archive: it holds a static Tcl interpreter, every Tcl
# extension, and this script tree as an embedded zipfs image. `embed/tacky.c` is
# the shim that mounts the image and exposes the three-function C ABI.

# ---------------------------------------------------------------------------
# Where make runs. Every target runs in this repository's build image, through
# docker/run.sh (the user, 2026-10-05: "In Makefile, please run *all* through
# the docker ... also do the same for libtacky"): `make <goals>` on the host
# starts the container and runs the same goals with the same command-line
# variables there -- the Linux ones through docker/in-image.sh, so their
# build trees are the gate's under _build/linux, the Windows slice's in the
# windows image.
#
# Never from inside a container or a make: a client's build image calling
# this make (anotherim-js's `make libtacky`, its android image's slices) is
# already where it should be, and so is every sub-make. Not wrapped a
# second time: docker-windows, whose recipe already is the windows image's
# launch with all its work in there (the build image has no engine to start
# it from), and the integration runs, which launch their server's container
# and run the suites in the build image (tests/servers/in_image.sh). Really
# on the host: help, the iOS and macOS
# slices (Xcode only runs on a Mac; a container engine there runs Linux) and
# the android ones (a client's android image builds them, with its NDK).
# HOST=1 runs everything here, for a machine set up to build without
# containers.
IN_CONTAINER  := $(or $(LIBTACKY_IN_CONTAINER),$(ANOTHERIM_IN_CONTAINER),$(wildcard /.dockerenv),$(wildcard /run/.containerenv))
HOST_GOALS    := help docker-windows test-tacky-prosody test-tacky-ejabberd \
                 test-integration host-swift ios-ext-libs ios-lib \
                 android-ext-libs android-av-libs android-lib
WINDOWS_GOALS := win-ext-libs win-av-libs win-lib
GOALS         := $(or $(MAKECMDGOALS),all)
DELEGATE      := $(if $(IN_CONTAINER)$(HOST)$(filter-out 0,$(MAKELEVEL)),,$(filter-out $(HOST_GOALS),$(GOALS)))

ifneq ($(DELEGATE),)
ifneq ($(filter $(HOST_GOALS),$(GOALS)),)
$(error $(filter $(HOST_GOALS),$(GOALS)) run on the host and $(DELEGATE) in the container: ask for them in two makes)
endif
ifneq ($(and $(filter $(WINDOWS_GOALS),$(GOALS)),$(filter-out $(WINDOWS_GOALS),$(GOALS))),)
$(error the windows goals ($(WINDOWS_GOALS)) run in their own image: ask for them alone)
endif
# The command line's variables, each as one quoted word.
DELEGATE_VARS := $(strip $(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $v)),'$v=$(subst ','\'',$(value $v))')))

.PHONY: $(GOALS) in-container
$(GOALS): in-container ; @:
in-container:
ifneq ($(filter $(WINDOWS_GOALS),$(GOALS)),)
	@docker/run.sh windows make $(GOALS) $(DELEGATE_VARS)
else
	@docker/run.sh docker/in-image.sh $(GOALS) $(DELEGATE_VARS)
endif

else

LIB_NAME     := tacky
LIB_SHIM_SRC := embed/tacky.c

# Only the script tree goes into the image. `embed/` is compiled, not bundled;
# `tests/` and `ext-tcl9/` are development artefacts.
SOURCES      := lib bin
APP_EXCLUDE  := tests ext-tcl9 dist

# What the interpreter carries besides Tcl itself (tcl.mk): Thread and the
# tcllib modules below (tclwuffs left on 2026-09-29, the user's ruling: Tacky
# decodes no images, thumbnails are the hosts'). Everything else in the
# archive is ours and is merged below: the extensions in ext/, the sqlite3
# package (SQLCipher over LibreSSL, ext/sqlite3, since 2026-09-29), tackyomemo
# over tacky-omemo, tclcrypto over LibreSSL, the Rust core, and
# the a/v bindings from the same pinned sources as ext-tcl9/. No XML parser:
# tacky-xmpp parses and writes the stream, and the carried elements go
# through tacky::xml (tackyxml); tests/taco/xmlpeer.tcl, which plays the
# *server*, runs against the checkout with the system tdom.
#
# Transitive deps are not resolved automatically, so every tcllib module taco
# requires has to be listed. See the `package require` scan in ROBOTS.md §9.
TCLLIB_INCLUDE := snit base64 json control sha1 md5 uuid

# The floor: LibreSSL, tacky-omemo, the Rust FFI archive, the a/v
# stack and the shared Tcl 9 extensions, with their suites. deps.mk builds
# all of it from this clone (README.md); the superproject's build.mk includes
# the same file with TACKY_DIR=another-tacky and hands this Makefile its build
# trees, so nothing is written twice. Included first: the archive rules below
# name its outputs.
TACKY_DIR ?= .
include $(TACKY_DIR)/deps.mk

# The top-level make runs its own recipes in parallel too, JOBS at a time
# (deps.mk: every thread but one), unless the caller named -j itself. Before
# 2026-10-02 only the sub-builds were parallel (ninja, Tcl's make -j, ctest)
# and this file's own C objects -- the ext/ extensions, tclcrypto, embed/,
# the coverage copies -- compiled one cc1 at a time (the user: "why cc1 is
# in single thread?"). GNU make 4.4 honours -j added here.
ifeq ($(filter -j%,$(MAKEFLAGS)),)
MAKEFLAGS += -j$(JOBS)
endif

# The interpreter, the image and the archive merge (tcl.mk, this tree's own
# since 2026-09-29; another-zippy before). It defines BUILDDIR, PREFIX,
# DEPSDIR, TCLSH, WISH, the launchers, the `lib` target and $(tclimage).
include $(TACKY_DIR)/tcl.mk

# tcl.mk has no default goal; this repository's is the archive and the
# shared extensions (README.md, "From this clone").
.DEFAULT_GOAL := all

# ---------------------------------------------------------------------------
# Our own Tcl extensions, bundled as static packages (ROBOTS.md §7.5).
#
# EXTRA_LIBS reaches tcl.mk's `lib` rule (its link list is recursively
# expanded, so filling the variable here, after the include, is in time). Each
# extension is compiled against the Tcl tcl.mk just built (its headers are in
# $(PREFIX)/include, not the machine's Tcl 9), archived, and merged together with
# what it links: the Rust staticlib (keyring and session), the OMEMO C library and its ratchet,
# the sqlite3 package (SQLCipher, whose libcrypto is the LibreSSL below),
# and the static LibreSSL deps.mk builds
# (`libressl`; SYSLIB_DIR names its lib/) -- anotherim-desktop's CMake
# links only dl, z, m, rt and pthread beside the archive. There is no libzstd.a
# any more: it rode along only because Debian's libcrypto.a was built with
# zstd certificate compression, and LibreSSL has none.
# embed/tacky.c registers each with Tcl_StaticLibrary, and lib/<pkg>/pkgIndex.tcl
# (guarded to the zipfs mount) says `load {} <Name>`.
#
# Where each piece is comes from deps.mk (its CARGO_TARGET_DIR, CARGO_PROFILE,
# OMEMO_BUILD, LIBOMEMO_BUILD and LIBRESSL_BUILD, all `?=`), so a caller
# moves a build tree once and both the rules that build it and the archive
# that merges it follow. The names below stay overridable for a caller with
# an archive built elsewhere.
RUST_FFI_A   ?= $(RUST_TARGET)/libtacky_core.a
OMEMO_A      ?= $(OMEMO_BUILD)/libtacky-omemo.a
LIBOMEMO_A   ?= $(LIBOMEMO_BUILD)/src/libomemo-c.a
PROTOBUF_A   ?= $(OMEMO_BUILD)/libprotobuf-c-runtime.a
SYSLIB_DIR   ?= $(LIBRESSL_PREFIX)/lib
# What the a/v bindings' cmake runs are told about it: FindOpenSSL's cache
# variables set outright, so a build tree configured against a distribution
# OpenSSL before the move is repointed rather than trusted.
SSL_CMAKE_FLAGS ?= $(LIBRESSL_CMAKE_FLAGS)

EXT_STATIC_DIR := $(BUILDDIR)/ext-static
EXT_CFLAGS     := $(TCL_CFLAGS) -I$(EXT_COMMON) -DUSE_TCL_STUBS -O2 -fPIC \
                  -fvisibility=hidden -Wall -Wextra

$(EXT_STATIC_DIR)/libtackykeyring.a: $(EXT_SRC)/tackykeyring/tackykeyring.c $(EXT_SRC)/tackykeyring/tackykeyring.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(EXT_SRC)/tackykeyring -c -o $(@D)/tackykeyring.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackykeyring.o

# sqlite3: the SQLCipher amalgamation, its tclsqlite.c and our LibreSSL
# provider (deps.mk: SQLCIPHER_AMALG, SQLITE3_PROVIDER, SQLCIPHER_CFLAGS), the
# same three objects the shared ext-tcl9/sqlite3/sqlite3.so is made of, as an
# archive; libcrypto is the LibreSSL merged below. -Wall -Wextra are left off
# the two SQLite files (not ours to make warning-free), on for the provider.
SQLITE3_STATIC_CFLAGS := $(filter-out -Wall -Wextra,$(EXT_CFLAGS)) -I$(SQLCIPHER_SRC) \
                         -I$(abspath $(SYSLIB_DIR)/../include) $(SQLCIPHER_CFLAGS)
$(EXT_STATIC_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(TCLSH) $(LIBRESSL_LIB)
	mkdir -p $(@D)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -Wall -Wextra -c -o $(@D)/sqlcipher_libressl.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_libressl.o

# The amalgamation's code generation wants a tclsh (deps.mk's
# SQLCIPHER_TCLSH). A machine with no Tcl 9 of its own -- a Flatpak SDK, where
# the manifests build libtacky offline -- gets the one tcl.mk builds, which
# is then a prerequisite (the 2026-09-29 review, H2: the rule named the
# machine's tclsh9.0 unconditionally, and a Flatpak build could not finish).
ifeq ($(shell command -v $(TCLSH9) 2>/dev/null),)
SQLCIPHER_TCLSH := $(abspath $(TCLSH))
$(SQLCIPHER_AMALG): $(TCLSH)
endif

$(EXT_STATIC_DIR)/libtackyxml.a: $(EXT_SRC)/tackyxml/tackyxml.c $(EXT_SRC)/tackyxml/tackyxml.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(EXT_SRC)/tackyxml -c -o $(@D)/tackyxml.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyxml.o

# tackytls: TLS as a Tcl stacked channel over the tacky_tls_* half of the
# same Rust archive (HTTP-TCL.md §2).
$(EXT_STATIC_DIR)/libtackytls.a: $(EXT_SRC)/tackytls/tackytls.c $(EXT_SRC)/tackytls/tackytls.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(EXT_SRC)/tackytls -c -o $(@D)/tackytls.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackytls.o

# tackycore: the core's two commands (tacky::core call/poll), over the
# tacky_core_* half of the same Rust archive.

$(EXT_STATIC_DIR)/libtackycore.a: $(EXT_SRC)/tackycore/tackycore.c $(EXT_SRC)/tackycore/tackycore.h $(EXT_COMMON)/atcl_json.h $(EXT_COMMON)/another_tcl.h $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(EXT_SRC)/tackycore -c -o $(@D)/tackycore.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackycore.o

$(EXT_STATIC_DIR)/libtackyomemo.a: $(TACKYOMEMO_TCL)/tackyomemo.c $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyomemo.o

$(EXT_STATIC_DIR)/libtclcrypto.a: $(TCLCRYPTO_DIR)/tclcrypto.c $(TCLSH) $(LIBRESSL_LIB)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(abspath $(SYSLIB_DIR)/../include) -c -o $(@D)/tclcrypto.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tclcrypto.o

EXT_STATIC_LIBS := $(EXT_STATIC_DIR)/libsqlite3tcl.a $(EXT_STATIC_DIR)/libtackykeyring.a \
                   $(EXT_STATIC_DIR)/libtackyxml.a $(EXT_STATIC_DIR)/libtackytls.a \
                   $(EXT_STATIC_DIR)/libtackycore.a $(EXT_STATIC_DIR)/libtackyomemo.a \
                   $(EXT_STATIC_DIR)/libtclcrypto.a

# ---------------------------------------------------------------------------
# The a/v extensions, static. Same pinned sources as the shared build in
# ext-tcl9/ (tacky-media/), built here as archives: rtc_tcl_static,
# rtcma_tcl_static and rtcmv_tcl_static are compiled *without* stubs, so their tcl.h must be the
# bundled interpreter's ($(PREFIX)/include), which is why this lives here and
# not in deps.mk. libdatachannel and its vendored juice, srtp2 and
# usrsctp come from deps.mk's `libdatachannel-static`; opus is built by
# rtc-ma's own bundle step from the tarball deps.mk unpacked. libdatachannel
# is C++, so whatever links libtacky.a needs the C++ driver -- anotherim-desktop is
# one already.
# Both bindings' test directories look for a tclsh; the one tcl.mk just
# built is named, so a machine with no Tcl of its own (a Flatpak SDK) still
# configures.
#
# The sources, the unpacked opus and libvpx, the static libdatachannel prefix,
# the find-openssl include, VPX_TARGET (empty = native, needs nasm/yasm on
# x86; generic-gnu = C only), RTC_CMAKE_ENV, CMAKE and NINJA are deps.mk's:
# MEDIA_DIR there is tacky-media/, and MEDIA_BUILD is where its
# `libdatachannel-static` installs and its tarballs unpack.
#
# Only when MEDIA_BACKENDS names datachannel (deps.mk): without it the
# archive carries no a/v natives and the shims are compiled with
# -DTACKY_WITHOUT_AV, as iOS's always is; the webrtc backend is a library of
# its own either way (platforms/webrtc.mk).

AV_STATIC_DIR := $(EXT_STATIC_DIR)/av
RTC_TCL_A     := $(AV_STATIC_DIR)/rtc/tcl/librtc_tcl.a
RTCMA_TCL_A   := $(AV_STATIC_DIR)/rtcma/tcl/librtcma_tcl.a
RTCMV_TCL_A   := $(AV_STATIC_DIR)/rtcmv/tcl/librtcmv_tcl.a

$(RTC_TCL_A): $(RTC_TCL_SRC)/CMakeLists.txt $(RTC_TCL_SRCS) $(TCLSH) $(LIBDC_STATIC_CONFIG)
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(AV_STATIC_DIR)/rtc -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DCMAKE_PREFIX_PATH=$(abspath $(LIBDC_STATIC_PREFIX)) \
	    -DCMAKE_PROJECT_INCLUDE=$(abspath $(AV_PROJECT_INCLUDE)) \
	    $(SSL_CMAKE_FLAGS) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(abspath $(PREFIX)/include) \
	    -DRTC_TCL_STUB_LIBRARY=$(abspath $(PREFIX)/lib/libtclstub.a) \
	    -DRTC_TCLSH=$(abspath $(TCLSH))
	$(RTC_CMAKE_ENV) $(NINJA) -C $(AV_STATIC_DIR)/rtc rtc_tcl_static
	touch $@

# One ninja run also produces librtcma.a and vendor/lib/libopus.a.
$(RTCMA_TCL_A): $(RTCMA_SRC)/CMakeLists.txt $(RTCMA_SRCS) $(TCLSH) $(LIBDC_STATIC_CONFIG) $(OPUS_SRC)/CMakeLists.txt
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(AV_STATIC_DIR)/rtcma -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DCMAKE_PREFIX_PATH=$(abspath $(LIBDC_STATIC_PREFIX)) \
	    -DCMAKE_PROJECT_INCLUDE=$(abspath $(AV_PROJECT_INCLUDE)) \
	    $(SSL_CMAKE_FLAGS) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(abspath $(OPUS_SRC)) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(abspath $(PREFIX)/include) \
	    -DRTCMA_TCL_STUB_LIBRARY=$(abspath $(PREFIX)/lib/libtclstub.a) \
	    -DRTCMA_TCLSH=$(abspath $(TCLSH))
	$(RTC_CMAKE_ENV) $(NINJA) -C $(AV_STATIC_DIR)/rtcma rtcma rtcma_tcl_static
	touch $@

# One ninja run also produces librtcmv.a and vendor/lib/libvpx.a.
$(RTCMV_TCL_A): $(RTCMV_SRC)/CMakeLists.txt $(RTCMV_SRCS) $(TCLSH) $(LIBDC_STATIC_CONFIG) $(VPX_SRC)/configure
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(AV_STATIC_DIR)/rtcmv -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DCMAKE_PREFIX_PATH=$(abspath $(LIBDC_STATIC_PREFIX)) \
	    -DCMAKE_PROJECT_INCLUDE=$(abspath $(AV_PROJECT_INCLUDE)) \
	    $(SSL_CMAKE_FLAGS) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(abspath $(VPX_SRC)) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    -DRTCMV_TCL_INCLUDE_DIR=$(abspath $(PREFIX)/include) \
	    -DRTCMV_TCL_STUB_LIBRARY=$(abspath $(PREFIX)/lib/libtclstub.a)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(AV_STATIC_DIR)/rtcmv rtcmv rtcmv_tcl_static
	touch $@

AV_TCL_AS      := $(if $(MEDIA_DATACHANNEL),$(RTC_TCL_A) $(RTCMA_TCL_A) $(RTCMV_TCL_A))
AV_STATIC_LIBS  = $(if $(MEDIA_DATACHANNEL),$(AV_ALL_STATIC_LIBS))
ifeq ($(MEDIA_DATACHANNEL),)
EMBED_CFLAGS += -DTACKY_WITHOUT_AV
endif
AV_ALL_STATIC_LIBS := $(RTC_TCL_A) $(RTCMA_TCL_A) $(RTCMV_TCL_A) \
                  $(AV_STATIC_DIR)/rtcma/librtcma.a \
                  $(AV_STATIC_DIR)/rtcma/vendor/lib/libopus.a \
                  $(AV_STATIC_DIR)/rtcmv/librtcmv.a \
                  $(AV_STATIC_DIR)/rtcmv/vendor/lib/libvpx.a \
                  $(LIBDC_STATIC_PREFIX)/lib/libdatachannel.a \
                  $(LIBDC_STATIC_PREFIX)/lib/libjuice.a \
                  $(LIBDC_STATIC_PREFIX)/lib/libsrtp2.a \
                  $(LIBDC_STATIC_PREFIX)/lib/libusrsctp.a

# Its side products have no recipe of their own: the ninja run above that
# leaves them, and libdatachannel's install for its four. Named as made by
# those, a parallel make waits for the run instead of stopping on "No rule
# to make target".
$(AV_STATIC_DIR)/rtcma/librtcma.a $(AV_STATIC_DIR)/rtcma/vendor/lib/libopus.a: $(RTCMA_TCL_A) ;
$(AV_STATIC_DIR)/rtcmv/librtcmv.a $(AV_STATIC_DIR)/rtcmv/vendor/lib/libvpx.a: $(RTCMV_TCL_A) ;
$(addprefix $(LIBDC_STATIC_PREFIX)/lib/,libdatachannel.a libjuice.a libsrtp2.a libusrsctp.a): $(LIBDC_STATIC_CONFIG) ;

# Everything the two embeddings merge, named once. `lib` puts it in the archive
# through EXTRA_LIBS, and the launchers tackyd-json and tacky-tk are linked
# with it, because a daemon that cannot open a store is not a daemon.
TACKY_STATIC_LIBS := $(abspath $(EXT_STATIC_LIBS)) \
                  $(abspath $(RUST_FFI_A)) \
                  $(abspath $(OMEMO_A)) $(abspath $(LIBOMEMO_A)) $(abspath $(PROTOBUF_A)) \
                  $(abspath $(AV_STATIC_LIBS)) \
                  $(abspath $(SYSLIB_DIR))/libssl.a $(abspath $(SYSLIB_DIR))/libcrypto.a

EXTRA_LIBS := $(TACKY_STATIC_LIBS)

# Everything merged into the archive is a prerequisite of it, and not only the
# extensions this Makefile builds itself. Without the rest, rebuilding one of
# the merged archives -- most easily tacky-core, which is Rust and rebuilt
# often -- leaves libtacky.a untouched: make reports "Nothing to be done for
# 'lib'" and the stale archive links, so the change appears to have had no
# effect. They are all required by the ar run below in any case, so naming them
# here only moves a missing one to a clearer failure.
$(LIBOUT): $(EXT_STATIC_LIBS) $(AV_TCL_AS) $(TACKY_STATIC_LIBS)

# anotherim-desktop looks for <TACKY_ROOT>/dist/libtacky.a; tcl.mk writes it at the
# project root. A file rule, so the copy -- and the mtime the clients' builds
# relink on -- moves only when the archive did.
.PHONY: dist
dist: dist/lib$(LIB_NAME).a

dist/lib$(LIB_NAME).a: $(LIBOUT)
	@mkdir -p dist
	cp -f $< $@
	@echo "$@ ready"

# ---------------------------------------------------------------------------
# The C ABI's test: tests/embed_host.c against the archive (deps.mk's
# `test-lib` is the gate's name for it; this rule is the one that knows the
# archive's Tcl headers and the shim's flags). The
# driver links its own copy of embed/tacky.c, compiled with TACKY_TEST_HOOKS
# so the stop event takes a script that stalls `taco destroy` past the reap
# bound (the 2026-09-28 M3 case); the object comes before the archive on the
# link line, so the archive's shim member is never pulled in. Skips when the
# archive is not built: a host Tcl cannot stand in for the interpreter the
# archive carries.
EMBED_HOST      := $(BUILDDIR)/embed_host
EMBED_HOST_SHIM := $(BUILDDIR)/embed_host_shim.o
EMBED_HOST_OBJ  := $(BUILDDIR)/embed_host.o

$(EMBED_HOST_SHIM): embed/tacky.c embed/tacky.h embed/static_pkgs.h
	mkdir -p $(@D)
	$(CC) $(TCL_CFLAGS) $(EMBED_CFLAGS) \
	    -DTACKY_TEST_HOOKS -O1 -g -Wall -Wextra -c -o $@ embed/tacky.c

$(EMBED_HOST_OBJ): tests/embed_host.c embed/tacky.h
	mkdir -p $(@D)
	$(CC) -pthread -O1 -g -Wall -Wextra -Iembed -c -o $@ tests/embed_host.c

$(EMBED_HOST): $(EMBED_HOST_OBJ) $(EMBED_HOST_SHIM) dist/lib$(LIB_NAME).a
	$(CXX) -pthread -o $@ $(EMBED_HOST_OBJ) $(EMBED_HOST_SHIM) dist/lib$(LIB_NAME).a \
	    $(TCL_SYSLIBS) -lrt

.PHONY: test-embed-host
test-embed-host:
	@test -f dist/lib$(LIB_NAME).a || $(call skip,dist/lib$(LIB_NAME).a is not built (make dist)); \
	 $(MAKE) $(EMBED_HOST) && timeout 300 $(EMBED_HOST)

# ---------------------------------------------------------------------------
# What a clone of this repository builds and tests (README.md, "From this
# clone"): the archive, plus the shared extensions the suites load into the
# machine's own Tcl 9 (deps.mk `floor`). `make test` is every suite of the
# floor and of Tacky itself, the a/v load check (test-media, which a machine
# with no sound card passes on the dummy devices) included.
.PHONY: all test help coverage-all
all: floor dist

test: floor-test

## help: list targets
help:
	@grep -hE '^## ' $(firstword $(MAKEFILE_LIST)) $(TACKY_DIR)/deps.mk | sed 's/^## /  /'

## coverage-all: the whole-tree coverage run (coverage.mk: every language counted
##   from every suite, REPORT.md under COV_DIR); coverage.mk's own header has the
##   variables. It is `make -f deps.mk -f coverage.mk coverage-all`, which coverage.mk
##   is written for (its embed half runs this Makefile with coverage.mk again), so
##   it is not included here.
coverage-all:
	$(MAKE) -f $(TACKY_DIR)/deps.mk -f $(TACKY_DIR)/coverage.mk coverage-all

## wasm: the backend for the browser, dist/wasm (platforms/wasm.mk: Tcl,
##   our packages, the ratchet, libcrypto and the Rust core for
##   wasm32-unknown-emscripten, the headers and the preloaded tree), which
##   anotherim-web's worker links
.PHONY: wasm
wasm:
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) wasm

## host-web: everything anotherim-web builds against, in one target --
##   dist/libtacky.a with embed/tacky.h (what the Tauri shells link),
##   dist/libtacky_webrtc.so (their media backend; HOST_WEB_WEBRTC=0 leaves
##   it out, since it fetches the libwebrtc prebuilt), dist/wasm (the browser
##   worker's backend, platforms/wasm.mk) and gen-api, which writes the
##   client's ui/src/protocol/generated/api.ts when anotherim-web is checked
##   out beside this repository. The client's own build does the rest (vite,
##   the worker's link, the Tauri bundle); its `make backend` makes the same
##   inputs from its nested tacky/.
## host-swift: everything anotherim-swift builds against, on a Mac with
##   Xcode: platforms/ios.mk's libtacky-ios (dist/ios/AnotherTacky.xcframework
##   and its Package.swift), then gen-api for the client's
##   AnotherIM/Tacky/Generated/TackyWire.swift when anotherim-swift is beside
##   this repository. Unexecuted: no Mac has run it. (The workspace's
##   mac-host-swift, which ran it over ssh, went with the workspace.)
HOST_WEB_WEBRTC ?= 1
.PHONY: host-web host-swift
host-web: dist $(if $(filter 1,$(HOST_WEB_WEBRTC)),webrtc) wasm gen-api

host-swift:
	$(MAKE) -f $(TACKY_DIR)/platforms/ios.mk TACKY_DIR=$(TACKY_DIR) libtacky-ios
	$(MAKE) gen-api

## docker-windows: from the host, what a Windows host links and ships --
##   dist/libtacky-win.a (platforms/windows.mk: MinGW-w64) and
##   dist/libtacky_webrtc-win.dll (platforms/webrtc.mk win-dll: clang-cl,
##   the MSVC CRT from xwin) -- in libtacky's Windows image
##   (docker/windows.Dockerfile), every tree under _build/windows
.PHONY: docker-windows
docker-windows:
	docker/run.sh windows docker/in-image-windows.sh

# ---------------------------------------------------------------------------
# tackyd-json: the standalone daemon, the *other* way a client reaches taco.
#
# anotherim-desktop links libtacky.a and runs the interpreter in-process.
# anotherim-gtk spawns this binary and speaks the same JSON protocol over its
# stdin/stdout pipes. Same backend, same wire format, different embedding.
#
# Its source is examples/tackyd-json (the user, 2026-09-29: the two example
# hosts live under examples/); lib/tackywire, the JSON wire package it
# shares with the archive's entry bin/tacky-embed.tcl, stays in lib/.
#
# tcl.mk links the launchers (embed/launcher.c as tclsh, and as wish for
# tacky-tk below) with the same archives the `lib` merge takes, plus what is
# named here: embed/tackyd_static.c, which registers our extensions from a
# constructor (the file says why it has to exist), and the C++ runtime
# libdatachannel wants. The image is then appended with $(tclimage).
.PHONY: tackyd-json
tackyd-json: dist/tackyd-json

TACKYD_STATIC_OBJ := $(BUILDDIR)/tackyd_static.o

$(TACKYD_STATIC_OBJ): embed/tackyd_static.c $(TCLSH)
	@mkdir -p $(dir $@)
	$(CC) -c -o $@ $(TCL_CFLAGS) $(EMBED_CFLAGS) $<

APP_OBJS    := $(abspath $(TACKYD_STATIC_OBJ))
APP_LDFLAGS := -lstdc++
# Everything a launcher links is its prerequisite (tcl.mk cannot know this
# list): a clone that has built nothing yet gets the crates, tacky-omemo,
# LibreSSL and the a/v archives built rather than a missing-header error, and
# a rebuilt archive relinks the launcher.
$(LAUNCHER_TCLSH) $(LAUNCHER_WISH): $(TACKYD_STATIC_OBJ) $(EXT_STATIC_LIBS) $(AV_TCL_AS) $(TACKY_STATIC_LIBS)

TACKYD_JSON_FILES := $(shell find examples/tackyd-json -type f 2>/dev/null)

dist/tackyd-json: $(LAUNCHER_TCLSH) $(TCL_STAMPS) $(TCLIMAGE) $(SCRIPT_FILES) $(TACKYD_JSON_FILES)
	@mkdir -p dist
	$(call tclimage,$@,$(LAUNCHER_TCLSH),0,lib examples/tackyd-json,examples/tackyd-json/tackyd-json.tcl,$(APP_EXCLUDE) test.tcl README.md)
	$(call copy-debug,$(LAUNCHER_TCLSH),$@)
	@echo "dist/tackyd-json ready"

# ---------------------------------------------------------------------------
# tacky-tk: the reference client (examples/tacky-tk) as one static executable, the
# way upstream tacky shipped its own -- the wish launcher with Tk built in,
# the script tree and the example bundled as the zipfs image, and the same
# static packages the daemon registers (embed/tackyd_static.c: a
# `package require tackykeyring` in the bundle resolves to the linked-in
# archive, not to ext-tcl9/, which the example's auto_path glob finds empty
# inside the image). Nothing on the machine that runs it but X11.
#
# The example's `[info script]` is //zipfs:/app/examples/tacky-tk/tacky-tk.tcl, so
# its `.. ..` root is the image's root and `lib/` is found as from a checkout.
# Its tests, test.tcl and README stay out of the image.
.PHONY: tacky-tk
tacky-tk: dist/tacky-tk

TK_EXAMPLE_FILES := $(shell find examples -type f -not -path '*/.git/*' 2>/dev/null)

dist/tacky-tk: $(LAUNCHER_WISH) $(TCL_STAMPS) $(TCLIMAGE) $(SCRIPT_FILES) $(TK_EXAMPLE_FILES)
	@mkdir -p dist
	$(call tclimage,$@,$(LAUNCHER_WISH),1,lib examples,examples/tacky-tk/tacky-tk.tcl,$(APP_EXCLUDE) test.tcl README.md)
	$(call copy-debug,$(LAUNCHER_WISH),$@)
	@echo "dist/tacky-tk ready"

# ---------------------------------------------------------------------------
# Android arm64 (README.md: the apk's backend archive).
#
# `include`ing tcl.mk above fixes this makefile to the native target, so the
# cross build is a *recursive* make into tcl.mk with TARGET_OS=android -- the
# same shape upstream tacky used for its own android and windows targets.
# tcl.mk's android target is the shared `lib` rules with the NDK's toolchain;
# everything below is about handing that build the archives this tree merges,
# cross-built for bionic.
#
# The dependencies themselves (LibreSSL, tacky-omemo, the Rust FFI
# archive, a static libdatachannel and the unpacked opus/libvpx sources) are
# not built here: platforms/android.mk builds them and calls this target with their
# paths. What *is* built here, besides our own extensions, is the a/v bindings
# (rtc, rtcma, rtcmv with opus and libvpx bundled), because like their host
# counterparts above they compile without stubs against the interpreter the
# recursive make below produces. Run the whole thing with
#
#     docker/run.sh android make -f android.mk libtacky-android
#
# ANDROID_DOCKER=0 says the caller is already inside a container carrying the
# NDK, which is the only way this workspace builds it; the variable exists
# because upstream's default was to start a container of its own, which from
# inside one would need a socket mount and hand back root-owned output.
ANDROID_API    ?= 30
ANDROID_NDK    ?= /opt/android-ndk-r29
ANDROID_BUILD  ?= build/android
# Where android-lib leaves the archive (platforms/android.mk passes its own).
ANDROID_LIB_OUT ?= dist
ANDROID_DOCKER ?= 0

ANDROID_ABI    ?= arm64-v8a

A_NDK_BIN := $(ANDROID_NDK)/toolchains/llvm/prebuilt/linux-x86_64/bin
A_CC      := $(A_NDK_BIN)/aarch64-linux-android$(ANDROID_API)-clang
A_CXX     := $(A_NDK_BIN)/aarch64-linux-android$(ANDROID_API)-clang++
A_AR      := $(A_NDK_BIN)/llvm-ar
A_NM      := $(A_NDK_BIN)/llvm-nm
A_STRIP   := $(A_NDK_BIN)/llvm-strip

# tcl.mk puts its cross tree under BASEDIR, and gives each cross target a
# build directory of its own so the native and cross objects never share one:
# BUILDDIR=$(BASEDIR)/_build-android, PREFIX=$(BUILDDIR)/local. That is where
# the bionic Tcl's headers and stub library land. Absolute, because the
# recursive make runs from elsewhere.
A_BASEDIR := $(abspath $(ANDROID_BUILD))
A_ZPREFIX := $(A_BASEDIR)/_build-android/local
A_TCLSH   := $(A_ZPREFIX)/bin/tclsh9.0
A_EXT_DIR := $(A_BASEDIR)/ext-static

# Where platforms/android.mk installed the dependencies. Named rather than derived so
# a caller can point this at a tree built elsewhere.
ANDROID_PREFIX     ?= $(abspath _build/android/deps/prefix)
ANDROID_RUST_FFI   ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_core.a)
ANDROID_OMEMO_A    ?= $(abspath _build/android/deps/omemo/libtacky-omemo.a)
ANDROID_LIBOMEMO_A ?= $(abspath _build/android/deps/libomemo-c/src/libomemo-c.a)
ANDROID_PROTOBUF_A ?= $(abspath _build/android/deps/omemo/libprotobuf-c-runtime.a)
# The a/v stack's inputs from the same tree: the static libdatachannel install
# (with libjuice, libsrtp2 and libusrsctp beside it) and the opus and libvpx
# source trees the bindings' bundle steps compile.
ANDROID_LIBDC_PREFIX ?= $(abspath _build/android/deps/libdatachannel/prefix)
ANDROID_OPUS_SRC     ?= $(abspath _build/android/deps/opus-1.6.1)
ANDROID_VPX_SRC      ?= $(abspath _build/android/deps/libvpx-1.15.2)
# A tclsh that runs *here*: the bindings' test directories look one up at
# configure time, and the bionic one just built cannot execute on the build
# machine. The android image has tclsh9.0 (tcl.mk's HOST_TCLSH).
A_HOST_TCLSH ?= $(shell command -v tclsh9.0 || command -v tclsh || echo /usr/local/bin/tclsh9.0)

# Our Tcl extensions, compiled against the *bionic* interpreter's headers.
# Same sources and same flags as the native rules above; only the compiler and
# the include root differ, which is why they cannot simply reuse EXT_CFLAGS
# (that one carries the native TCL_CFLAGS).
A_EXT_CFLAGS := -I$(A_ZPREFIX)/include -I$(EXT_COMMON) -DUSE_TCL_STUBS -O2 -fPIC \
                -fvisibility=hidden -Wall -Wextra

A_EXT_LIBS := $(A_EXT_DIR)/libsqlite3tcl.a $(A_EXT_DIR)/libtackykeyring.a $(A_EXT_DIR)/libtackyxml.a $(A_EXT_DIR)/libtackytls.a \
              $(A_EXT_DIR)/libtackycore.a $(A_EXT_DIR)/libtackyomemo.a \
              $(A_EXT_DIR)/libtclcrypto.a

$(A_EXT_DIR)/libtackykeyring.a: $(EXT_SRC)/tackykeyring/tackykeyring.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(EXT_SRC)/tackykeyring -c -o $(@D)/tackykeyring.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackykeyring.o

# sqlite3 (SQLCipher over this target's LibreSSL): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(A_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(A_CC) $(filter-out -Wall -Wextra,$(A_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(ANDROID_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(A_CC) $(filter-out -Wall -Wextra,$(A_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(ANDROID_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(A_CC) $(A_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(ANDROID_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_libressl.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(A_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_libressl.o

$(A_EXT_DIR)/libtackyxml.a: $(EXT_SRC)/tackyxml/tackyxml.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(EXT_SRC)/tackyxml -c -o $(@D)/tackyxml.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyxml.o

$(A_EXT_DIR)/libtackytls.a: $(EXT_SRC)/tackytls/tackytls.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(EXT_SRC)/tackytls -c -o $(@D)/tackytls.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackytls.o

$(A_EXT_DIR)/libtackycore.a: $(EXT_SRC)/tackycore/tackycore.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(EXT_SRC)/tackycore -c -o $(@D)/tackycore.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackycore.o

$(A_EXT_DIR)/libtackyomemo.a: $(TACKYOMEMO_TCL)/tackyomemo.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyomemo.o

$(A_EXT_DIR)/libtclcrypto.a: $(TCLCRYPTO_DIR)/tclcrypto.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(ANDROID_PREFIX)/include -c -o $(@D)/tclcrypto.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tclcrypto.o

.PHONY: android-ext-libs
android-ext-libs: $(A_EXT_LIBS)

# The a/v bindings for bionic: the three cmake runs above, retargeted. What
# differs from the host rules, and why:
#
# * The NDK toolchain file, through a wrapper of our own that sets
#   ANDROID_ABI and ANDROID_PLATFORM *inside* the file. rtc-ma's opus bundle is
#   an ExternalProject that forwards CMAKE_TOOLCHAIN_FILE to the sub-build and
#   nothing else, and the NDK's file falls back to armeabi-v7a when no ABI
#   reaches it -- a 32-bit libopus.a that llvm-ar would merge without a word
#   and the apk's linker would then reject. A wrapper carries the ABI wherever
#   the file goes.
# * LibDataChannel_DIR named outright as well as CMAKE_PREFIX_PATH: the
#   toolchain file confines find_package to the sysroot (CMAKE_FIND_ROOT_PATH_
#   MODE_PACKAGE ONLY), and the _DIR variable is the one lookup it does not
#   re-root. Likewise FindOpenSSL's cache variables, as platforms/android.mk does.
# * libvpx: --target=arm64-android-gcc, with the tools handed to its configure
#   by name (RTCMV_LIBVPX_ENV; AS has to be a clang, upstream's recipe says so).
# * RTCMV_BUILD_TK=OFF: there is no Tk on Android, and rtc-mv builds with no
#   camera there (its CMakeLists' `elseif(ANDROID)` branch): receive-only,
#   which lib/media/media_rtc.tcl handles by advertising no cameras.
# * A host tclsh for the bindings' test directories; the cross tclsh cannot run.
#
# Everything is PIC because it ends up in libtackyjni.so. The C++ inside
# (libdatachannel) means that library's link needs the C++ driver -- anotherim-desktop
# sets LINKER_LANGUAGE CXX on tackyjni and gets libc++_shared from Qt's deploy.
A_AV_DIR       := $(A_EXT_DIR)/av
A_TOOLCHAIN    := $(A_AV_DIR)/android-toolchain.cmake
A_RTC_TCL_A    := $(A_AV_DIR)/rtc/tcl/librtc_tcl.a
A_RTCMA_TCL_A  := $(A_AV_DIR)/rtcma/tcl/librtcma_tcl.a
A_RTCMV_TCL_A  := $(A_AV_DIR)/rtcmv/tcl/librtcmv_tcl.a
A_LIBDC_CONFIG := $(ANDROID_LIBDC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake

A_AV_CMAKE := -DCMAKE_TOOLCHAIN_FILE=$(A_TOOLCHAIN) \
    -DANDROID_ABI=$(ANDROID_ABI) -DANDROID_PLATFORM=android-$(ANDROID_API) \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_PREFIX_PATH=$(ANDROID_LIBDC_PREFIX) \
    -DLibDataChannel_DIR=$(dir $(A_LIBDC_CONFIG)) \
    -DCMAKE_PROJECT_INCLUDE=$(abspath $(AV_PROJECT_INCLUDE)) \
    -DOPENSSL_ROOT_DIR=$(ANDROID_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(ANDROID_PREFIX)/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(ANDROID_PREFIX)/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(ANDROID_PREFIX)/lib/libssl.a
A_VPX_ENV := CC=$(A_CC);CXX=$(A_CXX);AS=$(A_CC);LD=$(A_CC);AR=$(A_AR);NM=$(A_NM);STRIP=$(A_STRIP)

# Regenerated whenever this Makefile changes, so an ABI or API bump reaches it.
$(A_TOOLCHAIN): Makefile
	mkdir -p $(@D)
	printf '%s\n' \
	  '# Generated by another-tacky/Makefile: the NDK toolchain with the ABI and' \
	  '# platform fixed inside, so ExternalProject sub-builds that forward only' \
	  '# CMAKE_TOOLCHAIN_FILE still target the right architecture.' \
	  'set(ANDROID_ABI $(ANDROID_ABI))' \
	  'set(ANDROID_PLATFORM android-$(ANDROID_API))' \
	  'include($(ANDROID_NDK)/build/cmake/android.toolchain.cmake)' > $@

$(A_RTC_TCL_A): $(RTC_TCL_SRC)/CMakeLists.txt $(A_TOOLCHAIN) $(A_LIBDC_CONFIG) $(A_ZPREFIX)/lib/libtclstub.a
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(A_AV_DIR)/rtc -G Ninja \
	    $(A_AV_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(A_ZPREFIX)/include \
	    -DRTC_TCL_STUB_LIBRARY=$(A_ZPREFIX)/lib/libtclstub.a \
	    -DRTC_TCLSH=$(A_HOST_TCLSH)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(A_AV_DIR)/rtc rtc_tcl_static

# One ninja run also produces librtcma.a and vendor/lib/libopus.a.
$(A_RTCMA_TCL_A): $(RTCMA_SRC)/CMakeLists.txt $(A_TOOLCHAIN) $(A_LIBDC_CONFIG) $(A_ZPREFIX)/lib/libtclstub.a $(ANDROID_OPUS_SRC)/CMakeLists.txt
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(A_AV_DIR)/rtcma -G Ninja \
	    $(A_AV_CMAKE) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(ANDROID_OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(A_ZPREFIX)/include \
	    -DRTCMA_TCL_STUB_LIBRARY=$(A_ZPREFIX)/lib/libtclstub.a \
	    -DRTCMA_TCLSH=$(A_HOST_TCLSH)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(A_AV_DIR)/rtcma rtcma rtcma_tcl_static

# One ninja run also produces librtcmv.a and vendor/lib/libvpx.a.
$(A_RTCMV_TCL_A): $(RTCMV_SRC)/CMakeLists.txt $(A_TOOLCHAIN) $(A_LIBDC_CONFIG) $(A_ZPREFIX)/lib/libtclstub.a $(ANDROID_VPX_SRC)/configure
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(A_AV_DIR)/rtcmv -G Ninja \
	    $(A_AV_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUILD_TK=OFF \
	    -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(ANDROID_VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=arm64-android-gcc \
	    '-DRTCMV_LIBVPX_ENV=$(A_VPX_ENV)' \
	    -DRTCMV_TCL_INCLUDE_DIR=$(A_ZPREFIX)/include \
	    -DRTCMV_TCL_STUB_LIBRARY=$(A_ZPREFIX)/lib/libtclstub.a
	$(RTC_CMAKE_ENV) $(NINJA) -C $(A_AV_DIR)/rtcmv rtcmv rtcmv_tcl_static

# Mirrors AV_STATIC_LIBS above, member for member.
A_AV_STATIC_LIBS := $(A_RTC_TCL_A) $(A_RTCMA_TCL_A) $(A_RTCMV_TCL_A) \
                    $(A_AV_DIR)/rtcma/librtcma.a \
                    $(A_AV_DIR)/rtcma/vendor/lib/libopus.a \
                    $(A_AV_DIR)/rtcmv/librtcmv.a \
                    $(A_AV_DIR)/rtcmv/vendor/lib/libvpx.a \
                    $(ANDROID_LIBDC_PREFIX)/lib/libdatachannel.a \
                    $(ANDROID_LIBDC_PREFIX)/lib/libjuice.a \
                    $(ANDROID_LIBDC_PREFIX)/lib/libsrtp2.a \
                    $(ANDROID_LIBDC_PREFIX)/lib/libusrsctp.a

# The side products, as for AV_STATIC_LIBS.
$(A_AV_DIR)/rtcma/librtcma.a $(A_AV_DIR)/rtcma/vendor/lib/libopus.a: $(A_RTCMA_TCL_A) ;
$(A_AV_DIR)/rtcmv/librtcmv.a $(A_AV_DIR)/rtcmv/vendor/lib/libvpx.a: $(A_RTCMV_TCL_A) ;
$(addprefix $(ANDROID_LIBDC_PREFIX)/lib/,libdatachannel.a libjuice.a libsrtp2.a libusrsctp.a): $(A_LIBDC_CONFIG) ;

.PHONY: android-av-libs
android-av-libs: $(A_RTC_TCL_A) $(A_RTCMA_TCL_A) $(A_RTCMV_TCL_A)

# What the bionic archive merges: the desktop archive's list (TACKY_STATIC_LIBS),
# a/v included, from the cross-built copies. llvm-ar's MRI merge takes any
# number of input archives.
ANDROID_STATIC_LIBS := $(A_EXT_LIBS) \
                       $(ANDROID_RUST_FFI) \
                       $(ANDROID_OMEMO_A) $(ANDROID_LIBOMEMO_A) $(ANDROID_PROTOBUF_A) \
                       $(A_AV_STATIC_LIBS) \
                       $(ANDROID_PREFIX)/lib/libssl.a $(ANDROID_PREFIX)/lib/libcrypto.a

# The arguments both recursive passes share.
ANDROID_TCL_ARGS := \
    TARGET_OS=android \
    TCLLIB_INCLUDE="$(TCLLIB_INCLUDE)" \
    SOURCES="$(SOURCES)" \
    APP_EXCLUDE="$(APP_EXCLUDE)" \
    LIB_NAME=tacky \
    LIB_SHIM_SRC=$(abspath embed/tacky.c) \
    BASEDIR=$(A_BASEDIR)

# Three passes, and they have to be three: our extensions and the a/v bindings
# compile against the headers of the interpreter tcl.mk cross-builds, and
# that interpreter is produced by the same recursive make that later merges
# them. So pass one builds just the interpreter, pass two the extensions and
# bindings against it, and pass three the archive with them all named. A single
# invocation cannot express this -- the merge rule reads its library list as a
# value, so the files have to exist by then.
.PHONY: android-lib
android-lib:
	@test -x "$(A_CC)" || { \
	  echo "libtacky: no NDK compiler at $(A_CC)"; \
	  echo "  build it in the android image: docker/android.sh"; exit 1; }
	@for a in $(ANDROID_RUST_FFI) $(ANDROID_OMEMO_A) $(ANDROID_LIBOMEMO_A) \
	          $(ANDROID_PROTOBUF_A) \
	          $(A_LIBDC_CONFIG) $(ANDROID_OPUS_SRC)/CMakeLists.txt \
	          $(ANDROID_VPX_SRC)/configure; do \
	  test -f "$$a" || { \
	    echo "libtacky: missing $$a"; \
	    echo "  the dependencies come from the workspace's android.mk:"; \
	    echo "    docker/run.sh android make -f android.mk android-deps"; \
	    exit 1; }; \
	done
	mkdir -p $(ANDROID_BUILD)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(ANDROID_TCL_ARGS) $(A_TCLSH)
	$(MAKE) android-ext-libs android-av-libs
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(ANDROID_TCL_ARGS) \
	    EXTRA_LIBS="$(ANDROID_STATIC_LIBS)" \
	    android-lib
	@mkdir -p dist
	@mkdir -p $(ANDROID_LIB_OUT)
	cp -f $(A_BASEDIR)/libtacky.a $(ANDROID_LIB_OUT)/libtacky-android.a
	@echo "$(ANDROID_LIB_OUT)/libtacky-android.a ready"

# ---------------------------------------------------------------------------
# iOS (ROBOTS.md 10.47: the Swift client's backend archive, one slice at a
# time).
#
# The Android section's shape, from a Mac: `include`ing tcl.mk above fixed
# this makefile to the native target, so the cross build is three recursive
# passes into tcl.mk with TARGET_OS=ios -- the interpreter, our extensions
# against its headers, the merge with them all named through EXTRA_LIBS.
# IOS_SDK picks the slice: iphoneos (the arm64 device) or iphonesimulator (the
# arm64 simulator); each has its own tree and its own archive, and the
# platforms/ios.mk folds the two into an xcframework.
#
# No a/v: the a/v stack is libdatachannel's, and on the phone media belongs to
# WebRTC.xcframework under the `host` media backend (lib/media/media_host.tcl),
# so the shim is compiled with -DTACKY_WITHOUT_AV and the archive carries no
# C++. The dependencies (LibreSSL, tacky-omemo, the Rust FFI
# archive) come from platforms/ios.mk, which calls this target with their paths.
#
# UNEXECUTED as of 2026-09-23 (no Xcode where this was written); tcl.mk's
# iOS recipe says what to check on the Mac.
IOS_SDK   ?= iphoneos
IOS_MIN   ?= 18.1
IOS_BUILD ?= build/ios-$(IOS_SDK)
# Where the slice archive goes (platforms/ios.mk passes its own).
IOS_LIB_OUT ?= dist

IOS_SDKROOT := $(shell xcrun --sdk $(IOS_SDK) --show-sdk-path 2>/dev/null)
ifeq ($(IOS_SDK),iphonesimulator)
  IOS_TARGET := arm64-apple-ios$(IOS_MIN)-simulator
else
  IOS_TARGET := arm64-apple-ios$(IOS_MIN)
endif
I_CC     := xcrun --sdk $(IOS_SDK) clang
I_AR     := xcrun --sdk $(IOS_SDK) ar
I_CFLAGS := -target $(IOS_TARGET) -isysroot $(IOS_SDKROOT)

I_BASEDIR := $(abspath $(IOS_BUILD))
I_ZPREFIX := $(I_BASEDIR)/_build-ios-$(IOS_SDK)/local
I_TCLSH   := $(I_ZPREFIX)/bin/tclsh9.0
I_EXT_DIR := $(I_BASEDIR)/ext-static

# Where platforms/ios.mk installed the dependencies for this slice.
IOS_PREFIX     ?= $(abspath _build/ios/$(IOS_SDK)/prefix)
IOS_RUST_FFI   ?= $(abspath _build/ios/target/$(if $(filter iphonesimulator,$(IOS_SDK)),aarch64-apple-ios-sim,aarch64-apple-ios)/release/libtacky_core.a)
IOS_OMEMO_A    ?= $(abspath _build/ios/$(IOS_SDK)/omemo/libtacky-omemo.a)
IOS_LIBOMEMO_A ?= $(abspath _build/ios/$(IOS_SDK)/libomemo-c/src/libomemo-c.a)
IOS_PROTOBUF_A ?= $(abspath _build/ios/$(IOS_SDK)/omemo/libprotobuf-c-runtime.a)

# Our extensions against the cross interpreter's headers: the Android rules'
# flags with the iOS compiler. -fvisibility=hidden as everywhere; the
# archive's public face is the three functions of embed/tacky.h.
I_EXT_CFLAGS := $(I_CFLAGS) -I$(I_ZPREFIX)/include -I$(EXT_COMMON) -DUSE_TCL_STUBS -O2 -fPIC \
                -fvisibility=hidden -Wall -Wextra

I_EXT_LIBS := $(I_EXT_DIR)/libsqlite3tcl.a $(I_EXT_DIR)/libtackykeyring.a $(I_EXT_DIR)/libtackyxml.a $(I_EXT_DIR)/libtackytls.a \
              $(I_EXT_DIR)/libtackycore.a $(I_EXT_DIR)/libtackyomemo.a \
              $(I_EXT_DIR)/libtclcrypto.a

$(I_EXT_DIR)/libtackykeyring.a: $(EXT_SRC)/tackykeyring/tackykeyring.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(EXT_SRC)/tackykeyring -c -o $(@D)/tackykeyring.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackykeyring.o

# sqlite3 (SQLCipher over this target's LibreSSL): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(I_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(I_CC) $(filter-out -Wall -Wextra,$(I_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(IOS_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(I_CC) $(filter-out -Wall -Wextra,$(I_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(IOS_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(I_CC) $(I_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(IOS_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_libressl.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(I_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_libressl.o

$(I_EXT_DIR)/libtackyxml.a: $(EXT_SRC)/tackyxml/tackyxml.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(EXT_SRC)/tackyxml -c -o $(@D)/tackyxml.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyxml.o

$(I_EXT_DIR)/libtackytls.a: $(EXT_SRC)/tackytls/tackytls.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(EXT_SRC)/tackytls -c -o $(@D)/tackytls.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackytls.o

$(I_EXT_DIR)/libtackycore.a: $(EXT_SRC)/tackycore/tackycore.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(EXT_SRC)/tackycore -c -o $(@D)/tackycore.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackycore.o

$(I_EXT_DIR)/libtackyomemo.a: $(TACKYOMEMO_TCL)/tackyomemo.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyomemo.o

$(I_EXT_DIR)/libtclcrypto.a: $(TCLCRYPTO_DIR)/tclcrypto.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(IOS_PREFIX)/include -c -o $(@D)/tclcrypto.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tclcrypto.o

.PHONY: ios-ext-libs
ios-ext-libs: $(I_EXT_LIBS)

# What the slice's archive merges: the desktop list without the a/v stack.
IOS_STATIC_LIBS := $(I_EXT_LIBS) \
                   $(IOS_RUST_FFI) \
                   $(IOS_OMEMO_A) $(IOS_LIBOMEMO_A) $(IOS_PROTOBUF_A) \
                   $(IOS_PREFIX)/lib/libssl.a $(IOS_PREFIX)/lib/libcrypto.a

IOS_TCL_ARGS := \
    TARGET_OS=ios \
    IOS_SDK=$(IOS_SDK) \
    IOS_MIN=$(IOS_MIN) \
    TCLLIB_INCLUDE="$(TCLLIB_INCLUDE)" \
    SOURCES="$(SOURCES)" \
    APP_EXCLUDE="$(APP_EXCLUDE)" \
    LIB_NAME=tacky \
    LIB_SHIM_SRC=$(abspath embed/tacky.c) \
    EMBED_CFLAGS="-DTACKY_WITHOUT_AV" \
    BASEDIR=$(I_BASEDIR)

# Three passes, as android-lib explains.
.PHONY: ios-lib
ios-lib:
	@test -n "$(IOS_SDKROOT)" || { \
	  echo "libtacky: xcrun found no $(IOS_SDK) SDK"; \
	  echo "  this target runs on a Mac with Xcode; the workspace's Makefile has mac-* targets"; exit 1; }
	@for a in $(IOS_RUST_FFI) $(IOS_OMEMO_A) $(IOS_LIBOMEMO_A) $(IOS_PROTOBUF_A) \
	          $(IOS_PREFIX)/lib/libssl.a $(IOS_PREFIX)/lib/libcrypto.a; do \
	  test -f "$$a" || { \
	    echo "libtacky: missing $$a"; \
	    echo "  the dependencies come from platforms/ios.mk:"; \
	    echo "    make -f platforms/ios.mk ios-deps IOS_SDKS=$(IOS_SDK)"; \
	    exit 1; }; \
	done
	mkdir -p $(IOS_BUILD)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(IOS_TCL_ARGS) $(I_TCLSH)
	$(MAKE) ios-ext-libs IOS_SDK=$(IOS_SDK)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(IOS_TCL_ARGS) \
	    EXTRA_LIBS="$(IOS_STATIC_LIBS)" \
	    ios-lib
	@mkdir -p $(IOS_LIB_OUT)
	cp -f $(I_BASEDIR)/libtacky.a $(IOS_LIB_OUT)/libtacky-$(IOS_SDK).a
	@echo "$(IOS_LIB_OUT)/libtacky-$(IOS_SDK).a ready"

# ---------------------------------------------------------------------------
# Windows x64 (README.md: the MinGW client's backend archive).
#
# The Android section's shape again, for the same reason: `include`ing tcl.mk
# above fixed this makefile to the native target, so the cross build is three
# recursive passes into tcl.mk with TARGET_OS=windows -- interpreter, then
# our extensions and the a/v bindings against its headers, then the merge with
# them all named through EXTRA_LIBS. tcl.mk's Windows target is the shared
# `lib` rules with the MinGW binutils; it builds Tcl from win/ out of tree
# with a *host* tclsh as its build tool, and merges the thread package and a
# libz of its own beside the core (natively Tcl's make install provides both).
#
# What Windows shares with Android: the dependency set and where it comes
# from (platforms/windows.mk builds LibreSSL, tacky-omemo, the Rust FFI
# archive and a static libdatachannel, unpacks opus and libvpx, and calls this
# target with their paths, under the WIN_* names below); the a/v bindings built
# here because they compile without stubs against the cross interpreter; a
# generated toolchain wrapper so ExternalProject sub-builds that forward only
# CMAKE_TOOLCHAIN_FILE still see the right sysroot; LibDataChannel_DIR and the
# FindOpenSSL cache variables set outright; RTCMV_BUILD_TK=OFF and a
# receive-only rtc-mv (its CMakeLists' `elseif(WIN32)`: no camera backend).
#
# What differs:
# * MinGW-w64 by bare name (x86_64-w64-mingw32-*, the image's ccache shims
#   cover them), anotherim-desktop's toolchain file with MINGW_SYSROOT at Rocky's
#   /usr/<triple>/sys-root/mingw rather than the NDK's.
# * -DSTATIC_BUILD everywhere Tcl headers are compiled. tcl.h declares its API
#   __declspec(dllimport) on Windows unless told the core is static, and a
#   static libtcl90.a then leaves every __imp_Tcl_* reference undefined. Our
#   extensions get it in W_EXT_CFLAGS; the bindings' cmake through
#   CMAKE_C_FLAGS/CMAKE_CXX_FLAGS (RTC_STATIC for libdatachannel's headers
#   rides on its installed export). No -fPIC: PE code is position independent
#   and MinGW's gcc says so on every file.
# * libvpx --target=x86_64-win64-gcc: its configure finds the tools by a
#   CROSS= prefix and the x86 assembly wants nasm, which the image has.
# * No TACKY_WITHOUT_AV: the archive carries rtc, rtcma and rtcmv like the
#   desktop's. The C++ inside means the client's final link driver is g++;
#   Qt's MinGW kit is that already. What the archive reaches for outside the
#   MinGW CRT is import libraries -- ws2_32, iphlpapi, bcrypt, crypt32,
#   netapi32, userenv, ncrypt, winpthread, ssp and ntdll (the Rust std's Nt*
#   file and pipe calls; the one the first link proof added) -- and naming
#   them is the client's business (anotherim-desktop/CMakeLists.txt's WIN32
#   block); an archive records no such thing. miniaudio loads ole32/winmm and
#   its WASAPI pieces at run time, so none of those is needed.
# * The transfers' HTTP client is Tcl (lib/tackyhttp, in the image) over
#   tackytls (in the archive), as on every other target; which backend a
#   Windows host picks is TRANSFER.md §3's.
#
# Run the whole thing with
#
#     make docker-windows     (docker/run.sh windows docker/in-image-windows.sh)
#
# WIN_TCLSH, WIN_BUILD and WIN_DEPS_DIR are what platforms/windows.mk (and the
# in-image script before it) already passed: the native tclsh tcl.mk runs as
# a build tool, the object tree relative to this checkout, and the unpacked
# Tcl/tcllib sources (shared with the AppImage build's; the Windows Tcl
# builds out of tree so the two never share an object). Empty WIN_DEPS_DIR
# leaves tcl.mk its default under the object tree.
WIN_TRIPLE     ?= x86_64-w64-mingw32
WIN_BUILD      ?= build/windows
WIN_TCLSH      ?= $(shell command -v tclsh9.0 || command -v tclsh || echo /usr/local/bin/tclsh9.0)
WIN_DEPS_DIR   ?=
WIN_VPX_TARGET ?= x86_64-win64-gcc
W_SYSROOT      ?= /usr/$(WIN_TRIPLE)/sys-root/mingw

W_CC     := $(WIN_TRIPLE)-gcc
W_CXX    := $(WIN_TRIPLE)-g++
W_AR     := $(WIN_TRIPLE)-ar
W_RANLIB := $(WIN_TRIPLE)-ranlib
W_NM     := $(WIN_TRIPLE)-nm

# tcl.mk's Windows tree: BUILDDIR=$(BASEDIR)/_build-win, PREFIX under it,
# where the MinGW Tcl's headers and libtclstub.a land. Its Tcl "target" is a
# stamp file, not a tclsh: the cross-built one cannot run here. Absolute, as
# the recursive make runs from elsewhere.
W_BASEDIR   := $(abspath $(WIN_BUILD))
W_ZPREFIX   := $(W_BASEDIR)/_build-win/local
W_TCL_STAMP := $(W_ZPREFIX)/.tcl_win_installed
W_TCLSTUB   := $(W_ZPREFIX)/lib/libtclstub.a
W_TCLSH     := $(WIN_TCLSH)
W_EXT_DIR   := $(W_BASEDIR)/ext-static

# Where platforms/windows.mk installed the dependencies. Named rather than derived so
# a caller can point this at a tree built elsewhere.
WIN_DEPS_OUT     ?= $(abspath _build/windows/deps)
WIN_PREFIX       ?= $(WIN_DEPS_OUT)/prefix
WIN_RUST_FFI     ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_core.a
WIN_OMEMO_A      ?= $(WIN_DEPS_OUT)/omemo/libtacky-omemo.a
WIN_LIBOMEMO_A   ?= $(WIN_DEPS_OUT)/libomemo-c/src/libomemo-c.a
WIN_PROTOBUF_A   ?= $(WIN_DEPS_OUT)/omemo/libprotobuf-c-runtime.a
WIN_LIBDC_PREFIX ?= $(WIN_DEPS_OUT)/libdatachannel/prefix
WIN_OPUS_SRC     ?= $(WIN_DEPS_OUT)/opus-1.6.1
WIN_VPX_SRC      ?= $(WIN_DEPS_OUT)/libvpx-1.15.2
# anotherim-desktop's own MinGW toolchain file, the one its app build uses, so the
# archive and the app agree on the compiler.
W_TOOLCHAIN_SRC  ?= $(abspath platforms/mingw-w64-toolchain.cmake)

# Our Tcl extensions, compiled against the MinGW interpreter's headers.
# Same sources as the native rules above; the compiler, the include root and
# STATIC_BUILD differ (see the header), which is why they cannot reuse
# EXT_CFLAGS (that one carries the native TCL_CFLAGS).
W_EXT_CFLAGS := -I$(W_ZPREFIX)/include -I$(EXT_COMMON) -DUSE_TCL_STUBS -DSTATIC_BUILD \
                -O2 -fvisibility=hidden -Wall -Wextra

W_EXT_LIBS := $(W_EXT_DIR)/libsqlite3tcl.a $(W_EXT_DIR)/libtackykeyring.a $(W_EXT_DIR)/libtackyxml.a $(W_EXT_DIR)/libtackytls.a \
              $(W_EXT_DIR)/libtackycore.a $(W_EXT_DIR)/libtackyomemo.a \
              $(W_EXT_DIR)/libtclcrypto.a

$(W_EXT_DIR)/libtackykeyring.a: $(EXT_SRC)/tackykeyring/tackykeyring.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(EXT_SRC)/tackykeyring -c -o $(@D)/tackykeyring.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackykeyring.o

# sqlite3 (SQLCipher over this target's LibreSSL): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(W_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(W_CC) $(filter-out -Wall -Wextra,$(W_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(WIN_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(W_CC) $(filter-out -Wall -Wextra,$(W_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) -I$(WIN_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(W_CC) $(W_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(WIN_PREFIX)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_libressl.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(W_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_libressl.o

$(W_EXT_DIR)/libtackyxml.a: $(EXT_SRC)/tackyxml/tackyxml.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(EXT_SRC)/tackyxml -c -o $(@D)/tackyxml.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyxml.o

$(W_EXT_DIR)/libtackytls.a: $(EXT_SRC)/tackytls/tackytls.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(EXT_SRC)/tackytls -c -o $(@D)/tackytls.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackytls.o

$(W_EXT_DIR)/libtackycore.a: $(EXT_SRC)/tackycore/tackycore.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(EXT_SRC)/tackycore -c -o $(@D)/tackycore.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackycore.o

$(W_EXT_DIR)/libtackyomemo.a: $(TACKYOMEMO_TCL)/tackyomemo.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyomemo.o

$(W_EXT_DIR)/libtclcrypto.a: $(TCLCRYPTO_DIR)/tclcrypto.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(WIN_PREFIX)/include -c -o $(@D)/tclcrypto.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tclcrypto.o

.PHONY: win-ext-libs
win-ext-libs: $(W_EXT_LIBS)

# The a/v bindings for MinGW: the three cmake runs above, retargeted the way
# the Android ones are (the header says what differs). A host tclsh for the
# bindings' test directories, as on Android.
W_AV_DIR       := $(W_EXT_DIR)/av
W_TOOLCHAIN    := $(W_AV_DIR)/mingw-toolchain.cmake
W_RTC_TCL_A    := $(W_AV_DIR)/rtc/tcl/librtc_tcl.a
W_RTCMA_TCL_A  := $(W_AV_DIR)/rtcma/tcl/librtcma_tcl.a
W_RTCMV_TCL_A  := $(W_AV_DIR)/rtcmv/tcl/librtcmv_tcl.a
W_LIBDC_CONFIG := $(WIN_LIBDC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake

# Both prefixes on CMAKE_PREFIX_PATH, not just libdatachannel's: the toolchain
# file makes that list the find roots, and FindOpenSSL's MinGW branch ignores
# the OPENSSL_*_LIBRARY it is handed and find_library()s libcrypto again --
# re-rooted, so a LibreSSL outside the roots is "NOT found" however named.
W_AV_CMAKE := -DCMAKE_TOOLCHAIN_FILE=$(W_TOOLCHAIN) \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS=-DSTATIC_BUILD -DCMAKE_CXX_FLAGS=-DSTATIC_BUILD \
    '-DCMAKE_PREFIX_PATH=$(WIN_LIBDC_PREFIX);$(WIN_PREFIX)' \
    -DLibDataChannel_DIR=$(dir $(W_LIBDC_CONFIG)) \
    -DCMAKE_PROJECT_INCLUDE=$(abspath $(AV_PROJECT_INCLUDE)) \
    -DOPENSSL_ROOT_DIR=$(WIN_PREFIX) -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DOPENSSL_INCLUDE_DIR=$(WIN_PREFIX)/include \
    -DOPENSSL_CRYPTO_LIBRARY=$(WIN_PREFIX)/lib/libcrypto.a \
    -DOPENSSL_SSL_LIBRARY=$(WIN_PREFIX)/lib/libssl.a
# libvpx's configure derives CC/CXX/AR/LD/NM/STRIP from the CROSS prefix; the
# assembler is named so the x86 SIMD is nasm's and not left to its search.
W_VPX_ENV := CROSS=$(WIN_TRIPLE)-;AS=nasm

# Regenerated whenever this Makefile changes, so a sysroot or triple change
# reaches it. CACHE here wins over the toolchain file's own CACHE defaults
# (Debian's /usr/<triple>), in the sub-builds as much as at the top.
$(W_TOOLCHAIN): Makefile
	mkdir -p $(@D)
	printf '%s\n' \
	  '# Generated by another-tacky/Makefile: anotherim-desktop'"'"'s MinGW toolchain' \
	  '# with the triple and sysroot fixed inside, so ExternalProject sub-builds' \
	  '# that forward only CMAKE_TOOLCHAIN_FILE still find the right headers.' \
	  'set(MINGW_TARGET $(WIN_TRIPLE) CACHE STRING "MinGW-w64 toolchain triple")' \
	  'set(MINGW_SYSROOT $(W_SYSROOT) CACHE PATH "MinGW-w64 sysroot")' \
	  'include($(W_TOOLCHAIN_SRC))' > $@

$(W_RTC_TCL_A): $(RTC_TCL_SRC)/CMakeLists.txt $(W_TOOLCHAIN) $(W_LIBDC_CONFIG) $(W_TCLSTUB)
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(W_AV_DIR)/rtc -G Ninja \
	    $(W_AV_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(W_ZPREFIX)/include \
	    -DRTC_TCL_STUB_LIBRARY=$(W_TCLSTUB) \
	    -DRTC_TCLSH=$(W_TCLSH)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(W_AV_DIR)/rtc rtc_tcl_static

# One ninja run also produces librtcma.a and vendor/lib/libopus.a.
$(W_RTCMA_TCL_A): $(RTCMA_SRC)/CMakeLists.txt $(W_TOOLCHAIN) $(W_LIBDC_CONFIG) $(W_TCLSTUB) $(WIN_OPUS_SRC)/CMakeLists.txt
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(W_AV_DIR)/rtcma -G Ninja \
	    $(W_AV_CMAKE) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(WIN_OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(W_ZPREFIX)/include \
	    -DRTCMA_TCL_STUB_LIBRARY=$(W_TCLSTUB) \
	    -DRTCMA_TCLSH=$(W_TCLSH)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(W_AV_DIR)/rtcma rtcma rtcma_tcl_static

# One ninja run also produces librtcmv.a and vendor/lib/libvpx.a.
$(W_RTCMV_TCL_A): $(RTCMV_SRC)/CMakeLists.txt $(W_TOOLCHAIN) $(W_LIBDC_CONFIG) $(W_TCLSTUB) $(WIN_VPX_SRC)/configure
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(W_AV_DIR)/rtcmv -G Ninja \
	    $(W_AV_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUILD_TK=OFF \
	    -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(WIN_VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(WIN_VPX_TARGET) \
	    '-DRTCMV_LIBVPX_ENV=$(W_VPX_ENV)' \
	    -DRTCMV_TCL_INCLUDE_DIR=$(W_ZPREFIX)/include \
	    -DRTCMV_TCL_STUB_LIBRARY=$(W_TCLSTUB)
	$(RTC_CMAKE_ENV) $(NINJA) -C $(W_AV_DIR)/rtcmv rtcmv rtcmv_tcl_static

# Mirrors AV_STATIC_LIBS above, member for member.
W_AV_STATIC_LIBS := $(W_RTC_TCL_A) $(W_RTCMA_TCL_A) $(W_RTCMV_TCL_A) \
                    $(W_AV_DIR)/rtcma/librtcma.a \
                    $(W_AV_DIR)/rtcma/vendor/lib/libopus.a \
                    $(W_AV_DIR)/rtcmv/librtcmv.a \
                    $(W_AV_DIR)/rtcmv/vendor/lib/libvpx.a \
                    $(WIN_LIBDC_PREFIX)/lib/libdatachannel.a \
                    $(WIN_LIBDC_PREFIX)/lib/libjuice.a \
                    $(WIN_LIBDC_PREFIX)/lib/libsrtp2.a \
                    $(WIN_LIBDC_PREFIX)/lib/libusrsctp.a

# The side products, as for AV_STATIC_LIBS.
$(W_AV_DIR)/rtcma/librtcma.a $(W_AV_DIR)/rtcma/vendor/lib/libopus.a: $(W_RTCMA_TCL_A) ;
$(W_AV_DIR)/rtcmv/librtcmv.a $(W_AV_DIR)/rtcmv/vendor/lib/libvpx.a: $(W_RTCMV_TCL_A) ;
$(addprefix $(WIN_LIBDC_PREFIX)/lib/,libdatachannel.a libjuice.a libsrtp2.a libusrsctp.a): $(W_LIBDC_CONFIG) ;

.PHONY: win-av-libs
win-av-libs: $(W_RTC_TCL_A) $(W_RTCMA_TCL_A) $(W_RTCMV_TCL_A)

# What the PE archive merges: TACKY_STATIC_LIBS' list, a/v included, from the
# cross-built copies. Whether the Rust archive carries the session (axs_*) or
# only the store is platforms/windows.mk's business; what it hands over is merged.
WINDOWS_STATIC_LIBS := $(W_EXT_LIBS) \
                       $(WIN_RUST_FFI) \
                       $(WIN_OMEMO_A) $(WIN_LIBOMEMO_A) $(WIN_PROTOBUF_A) \
                       $(W_AV_STATIC_LIBS) \
                       $(WIN_PREFIX)/lib/libssl.a $(WIN_PREFIX)/lib/libcrypto.a

# The arguments both recursive passes share; see ANDROID_TCL_ARGS.
WINDOWS_TCL_ARGS := \
    TARGET_OS=windows \
    TCLLIB_INCLUDE="$(TCLLIB_INCLUDE)" \
    SOURCES="$(SOURCES)" \
    APP_EXCLUDE="$(APP_EXCLUDE)" \
    LIB_NAME=tacky \
    LIB_SHIM_SRC=$(abspath embed/tacky.c) \
    HOST_TCLSH=$(W_TCLSH) \
    BASEDIR=$(W_BASEDIR) \
    $(if $(WIN_DEPS_DIR),DEPSDIR=$(abspath $(WIN_DEPS_DIR)))

# Three passes, as android-lib explains.
.PHONY: win-lib
win-lib:
	@command -v $(W_CC) >/dev/null 2>&1 || { \
	  echo "libtacky: no MinGW compiler ($(W_CC)) on PATH"; \
	  echo "  libtacky's Windows image carries it: make docker-windows"; \
	  exit 1; }
	@for a in $(WIN_RUST_FFI) $(WIN_OMEMO_A) $(WIN_LIBOMEMO_A) \
	          $(WIN_PROTOBUF_A) \
	          $(WIN_PREFIX)/lib/libssl.a $(WIN_PREFIX)/lib/libcrypto.a \
	          $(W_LIBDC_CONFIG) $(WIN_OPUS_SRC)/CMakeLists.txt \
	          $(WIN_VPX_SRC)/configure $(W_TOOLCHAIN_SRC); do \
	  test -f "$$a" || { \
	    echo "libtacky: missing $$a"; \
	    echo "  the dependencies come from platforms/windows.mk:"; \
	    echo "    make docker-windows (or docker/run.sh windows make -f platforms/windows.mk libtacky-win)"; \
	    exit 1; }; \
	done
	mkdir -p $(WIN_BUILD)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(WINDOWS_TCL_ARGS) $(W_TCL_STAMP)
	$(MAKE) win-ext-libs win-av-libs
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(WINDOWS_TCL_ARGS) \
	    EXTRA_LIBS="$(WINDOWS_STATIC_LIBS)" \
	    win-lib
	@mkdir -p dist
	cp -f $(W_BASEDIR)/libtacky.a dist/libtacky-win.a
	@echo "dist/libtacky-win.a ready"

# The release archives (release.mk: make release).
include $(TACKY_DIR)/release.mk

endif # DELEGATE: the rules above run in the container (or with HOST=1)
