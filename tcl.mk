# tcl.mk -- the embeddable interpreter, built here (ARCHITECTURE.md §9.1).
#
# What it produces: a static Tcl 9 with Thread and a tcllib whitelist, the
# script tree as a zipfs image, and the two ways the pair ships:
#
#   lib   libtacky.a -- the shim (LIB_SHIM_SRC, embed/tacky.c), the image parked
#         in .rodata, and every static archive merged into one file a host
#         links: the interpreter's, this file's, and the ones the Makefile
#         names in EXTRA_LIBS (our extensions, the Rust core, OMEMO, a/v,
#         LibreSSL).
#   app   one executable -- the launcher (embed/launcher.c, tclsh or wish) with
#         the image appended; the Makefile's tackyd-json and tacky-tk rules
#         call $(tclimage) on a launcher this file links.
#
# Where it runs: included by the Makefile for the machine's own target (linux,
# or macos on a Mac), and driven recursively with TARGET_OS=windows|android|ios
# by the Makefile's win-lib, android-lib and ios-lib, which pass this file the
# cross-built archives through EXTRA_LIBS. The cross targets produce `lib`
# only: a phone does not exec a tclsh, and the Windows and Android clients link
# the archive.
#
# Until 2026-09-29 this was another-zippy, the general-purpose Tcl/Tk bundler
# (pounceandmiss/zippy), included as a submodule. Everything below is what this
# tree used of it and nothing it did not: no Img, tkdnd, tdom, source patches
# or per-DEPS combinations. The recipes are zippy's, kept line for line where
# they touch configure, since those are the lines a platform build breaks on.
#
# Inputs (the Makefile sets them before the include, or a recursive make on
# its command line):
#   SOURCES         directories bundled into the image at their relative paths
#   APP_EXCLUDE     names left out of the image, at any depth
#   TCLLIB_INCLUDE  tcllib modules bundled (all of tcllib when empty)
#   LIB_NAME        lib$(LIB_NAME).a at $(BASEDIR)
#   LIB_SHIM_SRC    the shim the archive carries
#   EXTRA_LIBS      archives merged into `lib` and linked into the launchers
#   EMBED_CFLAGS    preprocessor flags for the shim and the launchers
#   APP_OBJS / APP_LDFLAGS   objects and flags the launchers link besides
#   TCL_OFFLINE=1   fail with a message instead of fetching (the Flatpaks)
#   STRIP=0         keep the launchers' symbols (default 1: a .debug sidecar)
#   HOST_TCLSH      a tclsh 9.0 that runs on the build machine, for a cross
#                   target's image (the cross-built one cannot run)

# ==== Paths ====
TCLMK_DIR := $(abspath $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST)))))
BASEDIR   ?= $(CURDIR)

# ==== Host tools ====
# macOS ships a BSD sha256sum and a BSD sed; select by host.
ifeq ($(shell uname -s),Darwin)
  SHA256SUM := shasum -a 256
else
  SHA256SUM := $(shell command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum -a 256)
endif
SED_INPLACE_FLAG := $(shell sed --version >/dev/null 2>&1 && echo -i || echo "-i ''")
TCL_JOBS ?= $(or $(JOBS),$(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4))

# ==== Target ====
# TARGET_OS follows the build host unless told otherwise; windows, android and
# ios are cross builds (CROSS_OVERLAY) with a build tree of their own, so a
# native and a cross build in one checkout never share an object. macos is
# native: the interpreter runs on the machine that built it.
ifeq ($(shell uname -s),Darwin)
  TARGET_OS ?= macos
else
  TARGET_OS ?= linux
endif

ifeq ($(TARGET_OS),windows)
  WIN           := 1
  CROSS_OVERLAY := 1
  CROSS         := x86_64-w64-mingw32
  CROSS_BUILD   := x86_64-pc-linux-gnu
  BUILDDIR      := $(BASEDIR)/_build-win
else ifeq ($(TARGET_OS),android)
  ANDROID       := 1
  CROSS_OVERLAY := 1
  CROSS         := aarch64-linux-android
  CROSS_BUILD   := x86_64-pc-linux-gnu
  BUILDDIR      := $(BASEDIR)/_build-android
else ifeq ($(TARGET_OS),ios)
  MACOS         := 1
  IOS           := 1
  CROSS_OVERLAY := 1
  IOS_SDK       ?= iphoneos
  # The host must differ from the build as a *string*: autoconf decides it is
  # cross compiling only when the two aliases differ, and on an Apple silicon
  # Mac aarch64-apple-darwin is the build itself -- configure then tries to
  # run an iOS binary and stops. arm64 is the same cpu to config.sub.
  CROSS         := arm64-apple-darwin
  CROSS_BUILD   := $(shell uname -m | sed 's/^arm64$$/aarch64/')-apple-darwin
  BUILDDIR      := $(BASEDIR)/_build-ios-$(IOS_SDK)
else ifeq ($(TARGET_OS),macos)
  MACOS         := 1
  BUILDDIR      := $(BASEDIR)/_build
else
  BUILDDIR      := $(BASEDIR)/_build
endif

PREFIX  := $(BUILDDIR)/local
# The fetched sources are platform-neutral and shared by every target of a
# checkout; a caller (the containers, the Flatpaks) names another.
DEPSDIR ?= $(BASEDIR)/_build/deps

SOURCES      ?= lib bin
APP_EXCLUDE  ?=
LIB_NAME     ?= tacky
LIB_SHIM_SRC ?= $(TCLMK_DIR)/embed/tacky.c
EXTRA_LIBS   ?=
EMBED_CFLAGS ?=
APP_OBJS     ?=
APP_LDFLAGS  ?=
STRIP        ?= 1

# ==== Pins ====
TCL_VER      := 9.0.3
TK_VER       := 9.0.3
TCLLIB_VER   := 2.0
TCL_BVER     := 9.0
TK_BVER      := 9.0
THREAD_VER   := 3.0.4

TCL_TAR    := tcl$(TCL_VER)-src.tar.gz
TK_TAR     := tk$(TK_VER)-src.tar.gz
TCLLIB_TAR := tcllib-$(TCLLIB_VER).tar.gz

TCL_URL    := https://prdownloads.sourceforge.net/tcl/$(TCL_TAR)
TK_URL     := https://prdownloads.sourceforge.net/tcl/$(TK_TAR)
TCLLIB_URL := https://core.tcl-lang.org/tcllib/uv/$(TCLLIB_TAR)

TCL_SHA256    := 2537ba0c86112c8c953f7c09d33f134dd45c0fb3a71f2d7f7691fd301d2c33a6
TK_SHA256     := bf344efadb618babb7933f69275620f72454d1c8220130da93e3f7feb0efbf9b
TCLLIB_SHA256 := 590263de0832ac801255501d003441a85fb180b8ba96265d50c4a9f92fde2534

TCL_SRC    := $(DEPSDIR)/tcl$(TCL_VER)
TK_SRC     := $(DEPSDIR)/tk$(TK_VER)
TCLLIB_SRC := $(DEPSDIR)/tcllib-$(TCLLIB_VER)

# ==== Flags shared by every target ====
# Per-function sections in every archive so a launcher link can drop what it
# never references (both halves are needed: the flag at link time alone does
# nothing for archives compiled without them).
SIZE_CFLAGS  := -ffunction-sections -fdata-sections
ifdef MACOS
  SIZE_LDFLAGS := -Wl,-dead_strip
else
  SIZE_LDFLAGS := -Wl,--gc-sections
endif
# Reproducible builds, opt-in through SOURCE_DATE_EPOCH (the image's entry
# mtimes follow it in tclimage.tcl). DEPSDIR before BUILDDIR: it nests inside
# by default and the compiler takes the first matching prefix.
ifdef SOURCE_DATE_EPOCH
  export SOURCE_DATE_EPOCH
  SIZE_CFLAGS += -ffile-prefix-map=$(DEPSDIR)=/tacky/deps \
                 -ffile-prefix-map=$(BUILDDIR)=/tacky/build \
                 -ffile-prefix-map=$(BASEDIR)=/tacky/src
endif

# ==== The toolchain, per target ====
# Everything a recipe below varies on: the compilers, the binutils that make
# the archive, where Tcl's install leaves its stamps and archives, the system
# libraries a launcher needs, and a tclsh that runs *here* for the image.
TCLSH        := $(PREFIX)/bin/tclsh$(TCL_BVER)
WISH         := $(PREFIX)/bin/wish$(TK_BVER)
TCL_CORE_A   := $(PREFIX)/lib/libtcl$(TCL_BVER).a
TCL_STUB_A   := $(PREFIX)/lib/libtclstub.a
TK_CORE_A    := $(PREFIX)/lib/libtcl9tk$(TK_BVER).a
TK_STUB_A    := $(PREFIX)/lib/libtkstub.a
THREAD_A     := $(PREFIX)/lib/thread$(THREAD_VER)/libtcl9thread$(THREAD_VER).a
TCL_CFLAGS   := -I$(PREFIX)/include
TCL_SYSLIBS  := -lpthread -ldl -lz -lm
TCL_TC       :=
IMAGE_TCLSH   = $(TCLSH)
# The archive's binutils: the blob (ld -b binary + objcopy) and the merge (ar -M).
KIT_LD       ?= ld
KIT_OBJCOPY  ?= objcopy
KIT_AR       ?= $(AR)
KIT_CC       ?= $(CC)
SHIM_CC      := $(CC)
LAUNCHER_LD  := $(CC)
OBJCOPY      ?= objcopy
STRIP_BIN    ?= strip
LINK_GROUP_START := -Wl,--start-group
LINK_GROUP_END   := -Wl,--end-group
# Tk 9 statically pulls in X11, Xft/fontconfig and Xss; CUPS is configured out.
TK_SYSLIBS   := -lX11 -lXss -lXext -lXft -lfontconfig
TK_CONFIGURE_EXTRA := --disable-libcups

ifdef MACOS
  # Tcl's own notifier (CFRunLoop) needs CoreFoundation, so tclsh links it too;
  # ld64 re-scans archives to a fixed point and rejects --start-group.
  TCL_SYSLIBS := $(TCL_SYSLIBS) -framework CoreFoundation
  LINK_GROUP_START :=
  LINK_GROUP_END   :=
  TK_SYSLIBS := -framework Cocoa -framework Carbon -framework IOKit \
      -framework QuartzCore -framework Security -framework CoreGraphics \
      -weak_framework UniformTypeIdentifiers
  TK_CONFIGURE_EXTRA := --enable-aqua
endif

ifdef WIN
  # A cross build: the host never runs what it makes, and the win/ build
  # installs tclsh90.exe, so the completion marker is a stamp. The win/ build
  # names archives without dots (libtcl90.a), builds no thread package of its
  # own (a TEA cross-build below does) and leaves zlib's symbols unexported
  # (a standalone libz.a is built and merged).
  TCL_FLAT      := $(subst .,,$(TCL_BVER))
  THREAD_FLAT   := $(subst .,,$(THREAD_VER))
  TCLSH         := $(PREFIX)/.tcl_win_installed
  TCL_CORE_A    := $(PREFIX)/lib/libtcl$(TCL_FLAT).a
  TCL_WIN_BUILD := $(BUILDDIR)/tcl
  THREAD_BUILD  := $(BUILDDIR)/thread
  THREAD_A      := $(THREAD_BUILD)/libtcl9thread$(THREAD_FLAT).a
  WIN_LIBZ      := $(PREFIX)/lib/libz.a
  # tcl.h declares its API dllimport on Windows unless told the core is
  # static. The win/ headers split across two directories: generated ones
  # (tclUuid.h) in the build tree, checked-in ones (tclWinPort.h) in source.
  TCL_CFLAGS    := -I$(PREFIX)/include -I$(TCL_WIN_BUILD) -I$(TCL_SRC)/win -DSTATIC_BUILD
  TCL_TC        := CC=$(CROSS)-gcc AR=$(CROSS)-ar RANLIB=$(CROSS)-ranlib
  SHIM_CC       := $(CROSS)-gcc
  KIT_LD        := $(CROSS)-ld
  KIT_OBJCOPY   := $(CROSS)-objcopy
  KIT_AR        := $(CROSS)-ar
  HOST_TCLSH    ?= tclsh$(TCL_BVER)
  IMAGE_TCLSH    = $(HOST_TCLSH)
endif

ifdef ANDROID
  # arm64-v8a against the API-versioned NDK clang wrappers and the unified
  # llvm binutils, all on PATH in the android image. bionic folds pthread and
  # dl into libc. The NDK ships no GNU ld/ar: the blob wraps through ld.lld
  # (-m, since raw binary input has no target to infer) and the merge runs
  # under llvm-ar. A native tclsh for the image and for the zip steps in
  # Tcl's own package sub-makes -- absolute, since those prepend TCL_BIN_DIR
  # to PATH, where a bare tclsh9.0 would resolve to the cross-built binary.
  ANDROID_API ?= 30
  ANDROID_CC  := $(CROSS)$(ANDROID_API)-clang
  ANDROID_CXX := $(CROSS)$(ANDROID_API)-clang++
  TCL_TC      := CC=$(ANDROID_CC) CXX=$(ANDROID_CXX) AR=llvm-ar RANLIB=llvm-ranlib
  TCL_SYSLIBS := -lz -lm
  SHIM_CC     := $(ANDROID_CC)
  KIT_LD      := ld.lld -m aarch64linux
  KIT_OBJCOPY := llvm-objcopy
  KIT_AR      := llvm-ar
  OBJCOPY     := llvm-objcopy
  STRIP_BIN   := llvm-strip
  HOST_TCLSH  ?= $(shell command -v tclsh$(TCL_BVER) || echo /usr/local/bin/tclsh$(TCL_BVER))
  IMAGE_TCLSH  = $(HOST_TCLSH)
endif

ifdef IOS
  # One slice per tree: iphoneos (the arm64 device) or iphonesimulator (the
  # arm64 simulator). xcrun finds the selected Xcode's SDK; -target rather than
  # -miphoneos-version-min spells the simulator apart from the device. The
  # deployment target matches anotherim-swift's project.yml.
  IOS_MIN     ?= 18.1
  IOS_SDKROOT := $(shell xcrun --sdk $(IOS_SDK) --show-sdk-path 2>/dev/null)
  ifeq ($(IOS_SDK),iphonesimulator)
    IOS_TARGET := arm64-apple-ios$(IOS_MIN)-simulator
  else
    IOS_TARGET := arm64-apple-ios$(IOS_MIN)
  endif
  IOS_CC      := xcrun --sdk $(IOS_SDK) clang
  IOS_CFLAGS  := -target $(IOS_TARGET) -isysroot $(IOS_SDKROOT) -fPIC
  TCL_TC      := CC="$(IOS_CC) $(IOS_CFLAGS)" CXX="xcrun --sdk $(IOS_SDK) clang++ $(IOS_CFLAGS)" \
                 AR="xcrun --sdk $(IOS_SDK) ar" RANLIB="xcrun --sdk $(IOS_SDK) ranlib" \
                 LD="$(IOS_CC) $(IOS_CFLAGS)"
  TCL_SYSLIBS := -lz -lm -framework CoreFoundation
  SHIM_CC     := $(IOS_CC) $(IOS_CFLAGS)
  KIT_CC      := $(IOS_CC) $(IOS_CFLAGS)
  HOST_TCLSH  ?= $(shell command -v tclsh9.0 || command -v tclsh || echo /opt/homebrew/bin/tclsh9.0)
  IMAGE_TCLSH  = $(HOST_TCLSH)
endif

# What every launcher and the merge carry, in link order: Thread,
# the project's archives, then the core and its stub library (and, on
# Windows, the zlib the core does not export). Recursively expanded: the
# Makefile fills EXTRA_LIBS after the include.
TCL_LINK_LIBS   = $(THREAD_A) $(EXTRA_LIBS) $(TCL_CORE_A) $(TCL_STUB_A) $(WIN_LIBZ)
TK_LINK_LIBS    = $(THREAD_A) $(EXTRA_LIBS) $(TK_CORE_A) $(TCL_CORE_A) $(TK_STUB_A) $(TCL_STUB_A)
# What the image, the launchers and the archive wait for besides the
# interpreter. Natively Tcl's own install leaves the Thread archive behind
# (the empty rule below says so); Windows builds it, and a libz, itself.
TCL_STAMPS := $(PREFIX)/.tcllib_installed $(THREAD_A) $(WIN_LIBZ)
ifndef WIN
$(THREAD_A): $(TCLSH)
endif

# ==== Download ====
# The only phase that touches the network; content-addressed, so a populated
# DEPSDIR is all a build needs. TCL_OFFLINE=1 (the Flatpak manifests) turns a
# missing tarball into a named error rather than a curl failure later.
# https and curl -f, into <tarball>.part, checked, then moved (the 2026-09-29
# review, M2): the download went straight to the tarball's name over plain
# http, so one that failed its checksum stayed, and the next run unpacked and
# built it -- an error page, or whatever a network in between served.
TAR_DEPS := TCL TK TCLLIB

define fetch-tar
$$(DEPSDIR)/$$($(1)_TAR):
ifeq ($(TCL_OFFLINE),1)
	@echo "tcl.mk: TCL_OFFLINE=1, but $$@ is not in DEPSDIR=$$(DEPSDIR)" >&2; \
	 echo "  seed it with 'make -f tcl.mk download' (needs network)" >&2; exit 1
else
	mkdir -p $$(DEPSDIR)
	rm -f $$@.part
	curl -fL -o $$@.part "$$($(1)_URL)"
	echo "$$($(1)_SHA256)  $$@.part" | $$(SHA256SUM) -c || { rm -f $$@.part; exit 1; }
	mv $$@.part $$@
endif
endef
$(foreach d,$(TAR_DEPS),$(eval $(call fetch-tar,$(d))))

.PHONY: download flatpak-sources tcl-clean tcl-distclean lib win-lib android-lib ios-lib
download: $(foreach d,$(TAR_DEPS),$(DEPSDIR)/$($(d)_TAR))

# The pin table as a flatpak `sources:` list, for tools/flatpak-sources.py,
# so the manifests never carry a hand-synced copy.
FLATPAK_DEPS_DIR ?= _build/deps
flatpak-sources:
	@$(foreach d,$(TAR_DEPS), \
	    printf '      - type: file\n'                              ; \
	    printf '        url: %s\n'            '$($(d)_URL)'        ; \
	    printf '        sha256: %s\n'         '$($(d)_SHA256)'     ; \
	    printf '        dest: %s\n'           '$(FLATPAK_DEPS_DIR)'; \
	    printf '        dest-filename: %s\n'  '$($(d)_TAR)'        ; )

# ==== Extract ====
# Tcl ships a sqlite3 package under pkgs/; nothing here wants it, and left in
# place Tcl's own install would build it and leave a pkgIndex.tcl pointing at
# a library no link ever saw.
$(TCL_SRC): $(DEPSDIR)/$(TCL_TAR)
	rm -rf $@
	tar xzf $< -C $(DEPSDIR)
	rm -rf $@/pkgs/sqlite3.*
	touch $@

$(TK_SRC): $(DEPSDIR)/$(TK_TAR)
	rm -rf $@
	tar xzf $< -C $(DEPSDIR)
	touch $@

$(TCLLIB_SRC): $(DEPSDIR)/$(TCLLIB_TAR)
	rm -rf $@
	tar xzf $< -C $(DEPSDIR)
	touch $@

# ==== Tcl ====
# The sed turns the bundled packages' sub-configures (thread, itcl, tdbc) to
# --disable-shared, so Thread comes out as the static archive THREAD_A names.
# A cross build adds --host and its toolchain, and hands the package
# sub-makes a tclsh that runs here (TCLSH_PROG) for their zipfs steps.
ifndef CROSS_OVERLAY
$(TCLSH): $(TCL_SRC)
	cd $(TCL_SRC)/unix && \
		CFLAGS="$(SIZE_CFLAGS)" CXXFLAGS="$(SIZE_CFLAGS)" \
		./configure --prefix=$(PREFIX) --enable-zipfs --disable-shared --with-system-libtommath=no && \
		sed $(SED_INPLACE_FLAG) 's/--enable-shared; ) || exit/--disable-shared; ) || exit/g' Makefile && \
		$(MAKE) -j$(TCL_JOBS) && \
		$(MAKE) install && \
		$(MAKE) install-libraries

# Tk, for tacky-tk's wish launcher; X11 here, Aqua on a Mac.
$(WISH): $(TK_SRC) $(TCLSH)
	cd $(TK_SRC)/unix && \
		CFLAGS="$(SIZE_CFLAGS)" CXXFLAGS="$(SIZE_CFLAGS)" \
		./configure --prefix=$(PREFIX) --with-tcl=$(PREFIX)/lib --enable-zipfs --disable-shared $(TK_CONFIGURE_EXTRA) && \
		sed $(SED_INPLACE_FLAG) 's/--enable-shared; ) || exit/--disable-shared; ) || exit/g' Makefile && \
		$(MAKE) -j$(TCL_JOBS) && \
		$(MAKE) install && \
		$(MAKE) install-libraries
endif

ifdef ANDROID
$(TCLSH): $(TCL_SRC)
	cd $(TCL_SRC)/unix && \
		$(TCL_TC) CFLAGS="$(SIZE_CFLAGS)" CXXFLAGS="$(SIZE_CFLAGS)" \
		./configure --host=$(CROSS) --build=$(CROSS_BUILD) \
			--prefix=$(PREFIX) --enable-zipfs --disable-shared --with-system-libtommath=no && \
		sed $(SED_INPLACE_FLAG) 's/--enable-shared; ) || exit/--disable-shared; ) || exit/g' Makefile && \
		$(MAKE) -j$(TCL_JOBS) TCLSH_PROG=$(HOST_TCLSH) && \
		$(MAKE) install TCLSH_PROG=$(HOST_TCLSH) && \
		$(MAKE) install-libraries TCLSH_PROG=$(HOST_TCLSH)
endif

ifdef IOS
# --disable-load: iOS has no NSModule API and an app may not load code at run
# time; tclLoadNone takes its place, and `load {} Name` of the packages
# registered with Tcl_StaticLibrary is generic code that still works.
# --disable-framework: the plain archive, not a bundle.
$(TCLSH): $(TCL_SRC)
	@test -n "$(IOS_SDKROOT)" || { echo "tcl.mk: xcrun found no $(IOS_SDK) SDK; is Xcode installed and selected?" >&2; exit 1; }
	cd $(TCL_SRC)/unix && \
		$(TCL_TC) CFLAGS="$(SIZE_CFLAGS) $(IOS_CFLAGS)" CXXFLAGS="$(SIZE_CFLAGS) $(IOS_CFLAGS)" \
		./configure --host=$(CROSS) --build=$(CROSS_BUILD) \
			--prefix=$(PREFIX) --enable-zipfs --disable-shared --with-system-libtommath=no \
			--disable-framework --disable-load && \
		sed $(SED_INPLACE_FLAG) 's/--enable-shared; ) || exit/--disable-shared; ) || exit/g' Makefile && \
		$(MAKE) -j$(TCL_JOBS) TCLSH_PROG=$(HOST_TCLSH) && \
		$(MAKE) install TCLSH_PROG=$(HOST_TCLSH) && \
		$(MAKE) install-libraries TCLSH_PROG=$(HOST_TCLSH)
endif

ifdef WIN
# Out of tree under BUILDDIR: the source is the shared DEPSDIR, and an in-tree
# build would leave one toolchain's PE objects where another's build reads
# them through VPATH. `binaries` and INSTALL_PACKAGE_TARGETS= skip Tcl's
# bundled-package pass, which builds each one as a DLL a static PE cannot
# load out of a zipfs; Thread is cross-built as an archive below instead.
define clean-stale-intree
	rm -rf $(1)/pkgs
	rm -f $(1)/*.o $(1)/*.a $(1)/*.exe $(1)/*.dll $(1)/*.zip \
		$(1)/Makefile $(1)/config.status $(1)/config.cache \
		$(1)/tclConfig.sh $(1)/tkConfig.sh $(1)/tclUuid.h
endef

$(TCLSH): $(TCL_SRC)
	$(call clean-stale-intree,$(TCL_SRC)/win)
	mkdir -p $(TCL_WIN_BUILD)
	cd $(TCL_WIN_BUILD) && \
		CFLAGS="$(SIZE_CFLAGS)" \
		$(TCL_SRC)/win/configure --host=$(CROSS) --build=$(CROSS_BUILD) \
			--prefix=$(PREFIX) --enable-zipfs --disable-shared \
			--with-system-libtommath=no && \
		$(MAKE) -j$(TCL_JOBS) binaries && \
		$(MAKE) install TCL_EXE=$(HOST_TCLSH) INSTALL_PACKAGE_TARGETS= && \
		$(MAKE) install-libraries TCL_EXE=$(HOST_TCLSH)
	touch $@

# Thread through its TEA configure against the win/ tclConfig.sh, in a copy
# (the source tree is shared and object-free).
$(THREAD_A): $(TCLSH)
	rm -rf $(THREAD_BUILD)
	mkdir -p $(THREAD_BUILD)
	cp -a $(TCL_SRC)/pkgs/thread$(THREAD_VER)/. $(THREAD_BUILD)/
	rm -f $(THREAD_BUILD)/*.o $(THREAD_BUILD)/*.a \
		$(THREAD_BUILD)/config.status $(THREAD_BUILD)/config.cache $(THREAD_BUILD)/Makefile
	cd $(THREAD_BUILD) && \
		./configure --host=$(CROSS) --build=$(CROSS_BUILD) \
			--with-tcl=$(TCL_WIN_BUILD) --prefix=$(PREFIX) \
			--disable-shared --enable-threads && \
		$(MAKE) -j$(TCL_JOBS) TCLSH_PROG=$(HOST_TCLSH)

# Tcl's bundled zlib is not exported by the static core, so the link needs a
# libz.a of its own, from Tcl's compat copy.
$(WIN_LIBZ): $(TCL_SRC)
	rm -rf $(BUILDDIR)/zlib
	mkdir -p $(BUILDDIR)/zlib
	cp -a $(TCL_SRC)/compat/zlib/. $(BUILDDIR)/zlib/
	rm -f $(BUILDDIR)/zlib/*.o $(BUILDDIR)/zlib/*.a
	cd $(BUILDDIR)/zlib && \
		CC=$(CROSS)-gcc AR=$(CROSS)-ar RANLIB=$(CROSS)-ranlib \
		./configure --static && \
		$(MAKE) -j$(TCL_JOBS) libz.a
	mkdir -p $(PREFIX)/lib
	cp $(BUILDDIR)/zlib/libz.a $@
endif

# ==== tcllib ====
# Natively `make install` (which also builds the critcl accelerators where
# critcl exists); a cross build installs the pure-Tcl modules only, with a
# tclsh that runs here.
$(PREFIX)/.tcllib_installed: $(TCLLIB_SRC) $(TCLSH)
ifdef CROSS_OVERLAY
	cd $(TCLLIB_SRC) && \
		./configure --prefix=$(PREFIX) --with-tclsh=$(HOST_TCLSH) && \
		$(MAKE) install-tcl TCLSH_PROG=$(HOST_TCLSH)
else
	cd $(TCLLIB_SRC) && \
		./configure --prefix=$(PREFIX) && \
		$(MAKE) install
endif
	touch $@

# ==== The image ====
# tclimage.tcl stages Tcl's script library (and Tk's, for a wish), the tcllib
# modules, the synthesized index of the static packages, and SOURCES, then
# writes a bare zip (for the archive: TclZipfs_MountBuffer wants the zip
# bytes) or an executable image appended to a launcher.
#
#   $(call tclimage,<out>,<launcher or empty>,<tk 0|1>,<sources>,<entry>,<excludes>)
TCLIMAGE    := $(TCLMK_DIR)/embed/tclimage.tcl
STATIC_PKGS := Thread:Thread:$(THREAD_VER)
BUNDLED_LIB_DIRS = $(if $(strip $(TCLLIB_INCLUDE)),\
    $(foreach m,$(TCLLIB_INCLUDE),$(PREFIX)/lib/tcllib$(TCLLIB_VER)/$(m)),\
    $(PREFIX)/lib/tcllib$(TCLLIB_VER))
define tclimage
$(IMAGE_TCLSH) $(TCLIMAGE) --prefix $(PREFIX) --tclver $(TCL_BVER) --root $(TCLMK_DIR) --out $(1) \
    $(if $(2),--base $(2)) $(if $(filter 1,$(3)),--tk) \
    --static-pkgs '$(STATIC_PKGS)' --libs '$(BUNDLED_LIB_DIRS)' \
    --sources '$(4)' --entry '$(5)' --excludes '$(6)'
endef

# Every file of the tree, so an image is remade when a script changes and not
# only when a C source does.
SCRIPT_FILES := $(shell cd $(TCLMK_DIR) && find $(SOURCES) -type f -not -path '*/.git/*' 2>/dev/null | sed 's|^|$(TCLMK_DIR)/|')

# ==== Launchers (native only) ====
# tclsh and wish with the static set linked, for the one-file executables the
# Makefile makes from them. Stripped before the image is appended -- strip
# rewrites the section layout, which would invalidate the appended zip's
# offsets -- with the symbols kept in a .debug sidecar the Makefile copies
# next to the shipped binary.
LAUNCHER_TCLSH := $(BUILDDIR)/launcher_tclsh
LAUNCHER_WISH  := $(BUILDDIR)/launcher_wish
LAUNCHER_SRC   := $(TCLMK_DIR)/embed/launcher.c
STATIC_PKGS_H  := $(TCLMK_DIR)/embed/static_pkgs.h

ifdef MACOS
define strip-launcher
$(if $(filter 1,$(STRIP)),dsymutil $(1) -o $(1).debug && $(STRIP_BIN) -S $(1),true)
endef
else
define strip-launcher
$(if $(filter 1,$(STRIP)),$(OBJCOPY) --only-keep-debug $(1) $(1).debug && $(STRIP_BIN) -s $(1),true)
endef
endif
define copy-debug
$(if $(filter 1,$(STRIP)),cp -R $(1).debug $(2).debug,true)
endef

ifndef CROSS_OVERLAY
$(LAUNCHER_TCLSH): $(LAUNCHER_SRC) $(STATIC_PKGS_H) $(TCLSH) $(TCL_STAMPS)
	mkdir -p $(@D)
	$(LAUNCHER_LD) $(TCL_CFLAGS) $(SIZE_CFLAGS) $(EMBED_CFLAGS) -o $@ $< $(APP_OBJS) \
		$(LINK_GROUP_START) $(TCL_LINK_LIBS) $(LINK_GROUP_END) \
		$(TCL_SYSLIBS) $(APP_LDFLAGS) $(SIZE_LDFLAGS)
	$(call strip-launcher,$@)

$(LAUNCHER_WISH): $(LAUNCHER_SRC) $(STATIC_PKGS_H) $(WISH) $(TCL_STAMPS)
	mkdir -p $(@D)
	$(LAUNCHER_LD) $(TCL_CFLAGS) $(SIZE_CFLAGS) -DWITH_TK $(EMBED_CFLAGS) -o $@ $< $(APP_OBJS) \
		$(LINK_GROUP_START) $(TK_LINK_LIBS) $(LINK_GROUP_END) \
		$(TCL_SYSLIBS) $(TK_SYSLIBS) $(APP_LDFLAGS) $(SIZE_LDFLAGS)
	$(call strip-launcher,$@)
endif

# ==== The archive ====
# lib$(LIB_NAME).a = the shim + the image in .rodata + every static archive,
# merged into one file so GNU ld re-scans it without --start-group.
SCRIPTS_ZIP := $(BUILDDIR)/scripts.zip
SCRIPTS_OBJ := $(BUILDDIR)/scripts.o
SHIM_OBJ    := $(BUILDDIR)/shim.o
LIBOUT      := $(BASEDIR)/lib$(LIB_NAME).a

$(SCRIPTS_ZIP): $(TCL_STAMPS) $(TCLIMAGE) $(SCRIPT_FILES)
	mkdir -p $(@D)
	$(call tclimage,$@,,0,$(SOURCES),,$(APP_EXCLUDE))

ifdef MACOS
# ld64 has neither `-b binary` nor an objcopy: assemble the zip into
# __TEXT,__const and define the symbols `ld -b binary` would have. Mach-O
# prefixes C symbols with an underscore, hence the doubled one.
$(SCRIPTS_OBJ): $(SCRIPTS_ZIP)
	printf '.section __TEXT,__const\n.p2align 4\n.globl __binary_scripts_zip_start\n__binary_scripts_zip_start:\n.incbin "%s"\n.globl __binary_scripts_zip_end\n__binary_scripts_zip_end:\n' "$(<F)" > $(@D)/scripts_blob.s
	cd $(@D) && $(KIT_CC) -c scripts_blob.s -o $(@F)
else
# `ld -b binary` names its symbols after the input file name, so run it from
# the build directory on a bare name: _binary_scripts_zip_{start,end}. The
# section is moved to .rodata: demand-paged, read-only.
$(SCRIPTS_OBJ): $(SCRIPTS_ZIP)
	cd $(@D) && $(KIT_LD) -r -b binary -o $(@F) $(<F)
	$(KIT_OBJCOPY) --rename-section .data=.rodata,alloc,load,readonly,data,contents $@
endif

$(SHIM_OBJ): $(LIB_SHIM_SRC) $(STATIC_PKGS_H) $(TCLSH)
	mkdir -p $(@D)
	$(SHIM_CC) $(TCL_CFLAGS) -O2 $(SIZE_CFLAGS) $(EMBED_CFLAGS) -c -o $@ $(LIB_SHIM_SRC)

lib: $(LIBOUT)
# The cross passes' names for it (the Makefile's win-lib, android-lib and
# ios-lib drive this file recursively and ask for these). Only there: in the
# native include the same names are the Makefile's own targets, and a
# prerequisite here would make them build the host archive first.
ifdef CROSS_OVERLAY
win-lib android-lib ios-lib: lib
endif

# EXTRA_LIBS among the prerequisites: a cross pass names them on its command
# line, so they are known here; the Makefile's native build adds its own
# after the include.
ifdef MACOS
# Apple's ar has no MRI scripting; `libtool -static` folds objects and
# archives into one .a, and ld64 re-scans a single archive to a fixed point.
$(LIBOUT): $(SHIM_OBJ) $(SCRIPTS_OBJ) $(TCL_STAMPS) $(EXTRA_LIBS)
	rm -f $@
	libtool -static -no_warning_for_no_symbols -o $@ \
	    $(SHIM_OBJ) $(SCRIPTS_OBJ) $(TCL_LINK_LIBS)
else
$(LIBOUT): $(SHIM_OBJ) $(SCRIPTS_OBJ) $(TCL_STAMPS) $(EXTRA_LIBS)
	rm -f $@
	{ echo 'create $@'; \
	  echo 'addmod $(SHIM_OBJ)'; \
	  echo 'addmod $(SCRIPTS_OBJ)'; \
	  $(foreach a,$(TCL_LINK_LIBS),echo 'addlib $(a)';) \
	  echo 'save'; echo 'end'; } | $(KIT_AR) -M
endif

# ==== Clean ====
# tcl-clean drops this target's build tree (the interpreter with it, a long
# rebuild); tcl-distclean the fetched sources too. The Makefile's floor-clean
# removes only what is quick to remake.
tcl-clean:
	rm -rf $(BUILDDIR)
tcl-distclean: tcl-clean
	rm -rf $(DEPSDIR)
