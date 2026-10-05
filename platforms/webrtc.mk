# platforms/webrtc.mk -- the webrtc media backend, libtacky_webrtc, as a
# library beside libtacky.a (native/tacky-media/webrtc over a pinned libwebrtc).
#
#   make webrtc                               (deps.mk: linux-so here)
#   make -f platforms/webrtc.mk help          every target, and what it needs
#
# Moved here from the workspace's webrtc.mk on 2026-09-29 (the backend is
# self-contained, ARCHITECTURE.md §9.2 there; the media library is
# native/tacky-media/): every path is inside this repository -- the downloads and
# build trees under _build/webrtc/, the interpreter prefix under _build/ --
# and the workspace's webrtc.mk now calls this file. The package the library
# provides is tackymedia::webrtc (load prefix Tackymediawebrtc; Tackywebrtc
# until 2026-09-29). It is the build's one native media backend when
# deps.mk's MEDIA_BACKEND is webrtc (the default); a build carries webrtc or
# another-rtc, never both, and neither falls back to the other at run time
# (lib/taco/modules/media.tcl, since 2026-10-05).
#
TACKY_DIR ?= .
# webrtc.mk - the libwebrtc media backend, as a library beside libtacky.a.
#
#   make -f webrtc.mk help            # every target, and what it needs
#   make -f webrtc.mk status          # what is present and what is missing
#   make -f webrtc.mk fetch-linux     # the prebuilt libwebrtc, x86_64
#   make -f webrtc.mk fetch-android   # the prebuilt libwebrtc, arm64-v8a
#   make -f webrtc.mk fetch-windows   # the prebuilt libwebrtc, Windows x64
#   make -f webrtc.mk fetch-macos     # the prebuilt libwebrtc, macOS arm64
#   make -f webrtc.mk xwin            # the MSVC CRT and Windows SDK, via xwin
#   make -f webrtc.mk linux-so        # another-tacky/dist/libtacky_webrtc.so
#   make -f webrtc.mk android         # dist/libtacky_webrtc-android.so + .jar
#   make -f webrtc.mk win-dll         # dist/libtacky_webrtc-win.dll
#   make -f webrtc.mk macos-dylib     # dist/libtacky_webrtc.dylib   [on a Mac]
#
# Run it in a toolchain image, never on the host:
#
#   docker/run.sh common  make -f webrtc.mk linux-so
#   docker/run.sh android make -f webrtc.mk android
#   docker/run.sh common  make -f webrtc.mk win-dll
#
# The one exception is macOS, which has no image: `macos-dylib` runs on the Mac
# itself, against the Tcl prefix `make -f build.mk libtacky` leaves there and
# with the AVFoundation camera the wrapper compiles only for that platform.
#
# WHAT THIS BUILDS, AND WHY IT IS A SEPARATE LIBRARY. Tacky has two media
# stacks, one per build. `another-rtc` -- libdatachannel with rtc-ma and rtc-mv,
# the another-rtc repository since 2026-10-05 (linked into libtacky.a until
# then) -- carries Opus and VP8, for a build without libwebrtc. `webrtc` is libwebrtc
# whole: its codecs, its echo cancellation, its ICE. It is an order of magnitude
# larger than everything else in the archive put together, it brings its own
# libc++, and it is not wanted on every platform -- so it is loaded rather than
# linked. another-tacky/lib/taco/modules/media.tcl `load`s it by path
# (`-webrtc-lib`, default `libtacky_webrtc[info sharedlibextension]` beside the
# executable) under the load prefix Tackymediawebrtc (package tackymedia::webrtc), and the library registers
# itself through `tacky::media register`.
#
# WHICH CLIENTS NEED IT is decided per edition at compile time, not at run
# time (2026-09-24, ROBOTS.md §10.82): the Qt client (both editions, AppImage,
# Windows, Android) and the Tauri shell (AppImage, Windows, macOS, Android)
# are built for `webrtc` and pass `-media-backend webrtc` on every start; iOS
# is Tacky's `host` backend. There is no chooser -- no setting, no flag, no fallback -- and a
# build without the library is not a build: anotherim-desktop's CMakeLists.txt
# stops with FATAL_ERROR, the Tauri packaging scripts refuse to stage, and
# tacky itself refuses to start when the file is missing at run time. So the
# targets here are prerequisites of the packaging scripts, not an option:
# docker/in-image-appimage-qt.sh runs `linux-so`, docker/in-image-windows.sh
# `win-dll`, docker/in-image-android.sh `android`, each in the image it
# already runs in; the Tauri scripts (tauri image, which lacks the Tcl prefix
# below) require the files to exist and name the target to run.
#
# THE FOUR PIECES, and where each one comes from:
#
#   1. libwebrtc itself. A prebuilt static archive; see "Where libwebrtc comes
#      from" below. Fetched and checksummed here.
#   2. The toolchain libwebrtc was built with: Chromium's clang, and the libc++
#      sources at the commits the archive names. Fetched here too; see "The
#      wrapper, and what it is built against" for why the image's compiler
#      will not do.
#   3. rtc-mv's frame stream the video path writes into. Ours, in
#      native/tacky-media/framestream (RTCMV_SRC below).
#   4. native/tacky-media/webrtc, the wrapper: the C++ that implements the media API of
#      lib/media/media.tcl over libwebrtc's PeerConnection API and exposes it
#      as a Tcl extension. Ours, at native/tacky-media/webrtc/ (it was its own
#      repository, rtc-webrtc, until 2026-09-23, then webrtc/ of the media
#      repository then named another-rtc, tacky-media since 2026-09-29). Its
#      CMakeLists.txt defines TCL_PREFIX, RTCMV_SRC and WEBRTC_ANDROID_NDK, and
#      `linux-so` / `android-so` here call it with those and nothing else.
#
# `stage-*` symlinks 1 and 2 into the wrapper's third_party/, which is where its
# CMakeLists looks and which its own .gitignore excludes, so the submodule
# checkout stays clean and a fresh clone needs no downloads of its own.
#
# WHY A FILE OF ITS OWN rather than targets in build.mk, for the same reason
# android.mk is one: nothing here is part of `all`, none of it builds on a host,
# and each half runs in a different image. A workspace that never runs this
# file can run every test suite (the suites name rtc), and can package none
# of the Qt or Tauri clients.

# ---------------------------------------------------------------------------
# Where libwebrtc comes from.
#
# Not from source. A libwebrtc build is a depot_tools checkout of some 30 GB and
# hours of compilation, it insists on its own clang and its own libc++, and it
# is not something a toolchain image can do as a layer. Every project that links
# libwebrtc outside Chromium takes a prebuilt, and so do we.
#
# The build used here is shiguredo-webrtc-build/webrtc-build, which publishes a
# static libwebrtc.a per platform from an unmodified upstream checkout, under
# WebRTC's own BSD-3-Clause licence (compatible with GPL-3.0: we are the ones
# combining, and the terms of the combination are ours). It is the build upstream
# tacky's layout was written against -- lib/arm64-v8a/libwebrtc.a with
# jar/webrtc.jar beside it is that project's Android package verbatim.
#
# Pinned by release *and* by checksum, as everything in docker/ is: the release
# stops the version moving, the checksum catches it moving anyway. A new pin:
#
#   curl -s https://api.github.com/repos/shiguredo-webrtc-build/webrtc-build/releases/latest \
#     | jq -r '.tag_name, (.assets[]|select(.name|test("android|ubuntu-22.04_x86_64"))|"\(.name) \(.digest)")'
#
# The desktop asset is the *oldest* Ubuntu they publish for x86_64, deliberately.
# The AppImage's floor is glibc 2.34 (Rocky 9, docker/common.Dockerfile), and
# while a static archive takes its glibc versions from whoever links it, a
# function that simply did not exist in 2.34 would break the floor check in
# docker/in-image-appimage-qt.sh. The oldest build is the least likely to call
# one. Verified on 2026-09-22: the linux-so this file produces asks for nothing
# above GLIBC_2.34 (pthread_create and friends, which moved into libc in 2.34).
# If the floor check ever fails naming a symbol from libwebrtc, this is the
# line to come back to.
#
# The release the wrapper is written against. Not the newest one: the wrapper
# compiles against this archive's headers and links its libc++, and its
# README names this release and these checksums. Bumping it means bumping it
# there first, with the libc++ commits in the archive's own VERSIONS file.
WEBRTC_RELEASE ?= m154.8037.1.1

WEBRTC_LINUX_ASSET  ?= webrtc.ubuntu-22.04_x86_64.tar.gz
WEBRTC_LINUX_SHA256 ?= e750206be6eed2b8b3dd91bd497112eb104a77fa9fafde6fa8d1fb126b8b2201

WEBRTC_ANDROID_ASSET  ?= webrtc.android.tar.gz
WEBRTC_ANDROID_SHA256 ?= 4bd95b1d850613d54921e4daeddce5a248c8dc68e1570d1f1f65fa94f2fc48df

# clang-cl, the static MSVC runtime and STL (/MT); the wrapper is compiled
# the same way, see "Windows" below.
WEBRTC_WINDOWS_ASSET  ?= webrtc.windows_x86_64.zip
WEBRTC_WINDOWS_SHA256 ?= 7ed43bad348830f8d70e8d2be414274aa5bd07c0838cb8086162990c8c8671c9

# macOS arm64, for `macos-dylib`, which runs on a Mac and nowhere else (the
# Tauri .app and a native anotherim-desktop load it; docs/DEPLOY.md "macOS").
WEBRTC_MACOS_ASSET  ?= webrtc.macos_arm64.tar.gz
WEBRTC_MACOS_SHA256 ?= ece889e21009d7c545d61bfcd5f86a73b632744c5c398501a9a18421c1bd94b3

# Chromium's own clang, the compiler libwebrtc.a was built with. The wrapper
# insists on it (third_party/clang/bin/clang++): its libc++ ABI has to match
# the archive's, which the distribution's clang does not guarantee. One
# package name per Chromium toolchain revision, published per host platform:
# Linux_x64 is what the images run, Mac_arm64 what `macos-dylib` runs on.
WEBRTC_CLANG_PKG    ?= clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz
WEBRTC_HOST_OS      := $(shell uname -s)
ifeq ($(WEBRTC_HOST_OS),Darwin)
WEBRTC_CLANG_HOST   ?= Mac_arm64
WEBRTC_CLANG_SHA256 ?= 50946ba4d9fef901a4a5f7cbf3893103ef4c82c569d088082f5497c7ae038515
else
WEBRTC_CLANG_HOST   ?= Linux_x64
WEBRTC_CLANG_SHA256 ?= 86d53b33007a35695645e3867589a20f6f8aeedd146331e1a2ec8fd371e05ea2
endif
WEBRTC_CLANG_URL    ?= https://commondatastorage.googleapis.com/chromium-browser-clang/$(WEBRTC_CLANG_HOST)/$(WEBRTC_CLANG_PKG)

WEBRTC_BASE_URL ?= https://github.com/shiguredo-webrtc-build/webrtc-build/releases/download/$(WEBRTC_RELEASE)

# One directory per release, so bumping the pin cannot half-update a tree and
# the old one can be deleted when nothing wants it. Gitignored: this is a
# quarter of a gigabyte of downloaded third-party binary.
WEBRTC_PREBUILT ?= $(TACKY_DIR)/_build/webrtc/$(WEBRTC_RELEASE)
WEBRTC_DL       := $(WEBRTC_PREBUILT)/download

WEBRTC_CLANG_DIR   := $(WEBRTC_PREBUILT)/clang
WEBRTC_LINUX_DIR   := $(WEBRTC_PREBUILT)/linux-x86_64
WEBRTC_ANDROID_DIR := $(WEBRTC_PREBUILT)/android
WEBRTC_WINDOWS_DIR := $(WEBRTC_PREBUILT)/windows-x86_64
WEBRTC_MACOS_DIR   := $(WEBRTC_PREBUILT)/macos-arm64

WEBRTC_LINUX_LIB   := $(WEBRTC_LINUX_DIR)/lib/libwebrtc.a
WEBRTC_MACOS_LIB   := $(WEBRTC_MACOS_DIR)/lib/libwebrtc.a
WEBRTC_ANDROID_ABI ?= arm64-v8a
WEBRTC_ANDROID_LIB := $(WEBRTC_ANDROID_DIR)/lib/$(WEBRTC_ANDROID_ABI)/libwebrtc.a
WEBRTC_ANDROID_JAR := $(WEBRTC_ANDROID_DIR)/jar/webrtc.jar
WEBRTC_WINDOWS_LIB := $(WEBRTC_WINDOWS_DIR)/lib/webrtc.lib

# ---------------------------------------------------------------------------
# The wrapper, and what it is built against.
#
# WEBRTC_SRC is the wrapper's directory: a CMake project taking TCL_PREFIX and
# RTCMV_SRC, finding libwebrtc, a clang and the libc++ sources under its own
# third_party/. It is a first-party repository and a submodule of this
# workspace, beside the other another-im checkouts rather than under
# third_party/, because we write it. `stage-*` below fills its third_party/
# from what we fetched.
WEBRTC_SRC ?= $(TACKY_DIR)/native/tacky-media/webrtc

# WHY CHROMIUM'S CLANG AND NOT THE IMAGE'S. libwebrtc.a is not a plain C++
# archive: it carries its own libc++, compiled with Chromium's __config_site,
# which renames the std namespace to std::__Cr, picks ABI version 2 and turns
# on extensive hardening. Every std::string and std::vector crossing between
# the wrapper's objects and the archive's has that layout, so the wrapper is
# compiled -nostdinc++ against the same libc++ headers at the same commits,
# with the same __config_site, by the same clang, and linked -nostdlib++ so the
# libc++ inside the archive is the only one. Built with the image's gcc and
# libstdc++ it would not link (every std::string in libwebrtc's API is a
# different mangled name); built with a libc++ of the same name but another
# __config_site it would link and disagree with the archive about object
# layout at run time. The result depends on no libstdc++ at all (libc, libm,
# libgcc_s), which is also what lets it load next to Qt's. The wrapper's
# CMakeLists refuses to configure without the four trees.

# rtc-mv's video frame stream, which the wrapper compiles in so that a frame
# from libwebrtc reaches the same channel the another-rtc backend writes and the
# clients already read: native/tacky-media/framestream, the writer's files from
# rtc-mv under their own names (include/rtcmv.h, src/rtcmv_stream.c,
# src/rtcmv_log.c), kept here since rtc-mv left for the another-rtc repository
# on 2026-10-05 so the webrtc build needs no another-rtc checkout. Its format is
# shared with another-rtc's copy and changes in both (its README).
RTCMV_SRC ?= $(TACKY_DIR)/native/tacky-media/framestream

# The interpreter the library will be loaded into, which is the one libtacky.a
# carries: tcl.mk installs it at <BUILDDIR>/local, and the AppImage build
# (docker/in-image-appimage-qt.sh) sets BUILDDIR to anotherim-desktop/build-appimage/tacky.
# A wrapper compiled against another Tcl's headers is a stubs table mismatch
# that shows up as a crash on load, so this is not a detail to leave to a
# system tclsh.
WEBRTC_TCL_PREFIX ?= $(TACKY_DIR)/_build/local

# macOS: there is no image and no packaging script, so the interpreter is the
# one `make -f build.mk libtacky` has just built on this Mac -- tcl.mk's
# default BUILDDIR, another-tacky/_build, with the prefix under local/. A Mac
# that builds the client at all has been through that target first.
WEBRTC_MACOS_TCL_PREFIX ?= $(TACKY_DIR)/_build/local

# Android: the bionic interpreter is the one android.mk builds for the apk.
# docker/in-image-android.sh runs it with ANDROID_BUILD pointing inside the Qt
# client's build tree, and libtacky's Makefile installs the prefix at
# <ANDROID_BUILD>/_build-android/local -- so this is the path, not
# another-tacky/build/android/. The NDK is the image's -- r29, the one
# libtacky-android.a is built against -- and supplies the sysroot only: the
# compiler is Chromium's clang for the reason above. Mixing two NDKs in one
# .so is the trap the pin below is for.
ANDROID_NDK ?= /opt/android-ndk-r29
ANDROID_API ?= 30
WEBRTC_ANDROID_TCL_PREFIX ?= $(TACKY_DIR)/_build/android/tacky/_build-android/local
NDK_BIN := $(ANDROID_NDK)/toolchains/llvm/prebuilt/linux-x86_64/bin

# Windows. webrtc.lib was built by clang-cl against the MSVC CRT and the
# Windows SDK with the runtime linked statically, so the wrapper is too: the
# same Chromium clang as above in its clang-cl guise, with lld-link, over a CRT
# and SDK that `xwin splat` lays down from Microsoft's package feed. Not MinGW
# -- MinGW's libstdc++ is not the STL the archive's std::string has -- which
# is why this DLL is built by this file and not merged into the MinGW archive
# windows.mk feeds (another-tacky/Makefile's win-lib). It imports system DLLs
# only and talks to Tcl through the stubs table, so the MinGW-built
# interpreter loads it like any other extension.
#
# The stubs library is compiled in from Tcl's own source (generic/tclStubLib.c,
# tclStubLibTbl.c) rather than taken from the MinGW Tcl's libtclstub.a: a
# MinGW archive wants MinGW's printf and libgcc, which an lld-link DLL has no
# business resolving. The source tree is the one the AppImage build unpacks
# (docker/in-image-appimage-qt.sh's DEPSDIR), and any Tcl 9.0 tree will do.
WEBRTC_TCL_SRC ?= $(TACKY_DIR)/_build/deps/tcl9.0.3

# The MSVC CRT and Windows SDK, from xwin (docker/common.Dockerfile pins the
# binary). It is licensed material -- Microsoft's Visual Studio licence, which
# `--accept-license` accepts on your behalf, is what `xwin splat` prints
# otherwise -- so it is downloaded into the workspace at build time and never
# baked into an image or committed; ~1 GB unpacked, gitignored under
# third_party/. xwin verifies every package against the sha256 in Microsoft's
# manifest; what this file pins is *which* CRT and SDK, below, so the
# ``latest in the manifest'' default cannot move under a release build. The
# two are what xwin 0.10.0's manifest 17 (VS 2022, release channel) resolved
# to on 2026-09-22, when the first win-dll was built: MSVC 14.44 (17.14) and
# the Windows 11 SDK 10.0.26100. A new pin: `xwin --arch x86_64 list`, and
# copy the versions its package names carry; `list` also validates a pin
# before anything is downloaded.
WEBRTC_XWIN_DIR   := $(WEBRTC_PREBUILT)/xwin
WEBRTC_XWIN_CACHE := $(WEBRTC_PREBUILT)/xwin-cache
XWIN              ?= xwin
XWIN_CRT_VERSION  ?= 14.44.17.14
XWIN_SDK_VERSION  ?= 10.0.26100

# Build trees, named away from every other one for the reason docs/DEPLOY.md
# gives: CMake refuses a cache whose source directory has moved, and objects of
# two toolchains must not mix.
WEBRTC_BUILD         ?= $(TACKY_DIR)/_build/webrtc/linux
WEBRTC_ANDROID_BUILD ?= $(TACKY_DIR)/_build/webrtc/android
WEBRTC_WINDOWS_BUILD ?= $(TACKY_DIR)/_build/webrtc/windows
WEBRTC_MACOS_BUILD   ?= $(TACKY_DIR)/_build/webrtc/macos

DIST  := $(TACKY_DIR)/dist
CMAKE ?= cmake
# nproc is coreutils, which a Mac has only if Homebrew put it there; sysctl is
# the platform's own answer and `macos-dylib` is the target that runs there.
JOBS  ?= $(shell n=$$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4); echo $$(( n > 1 ? n - 1 : 1 )))
# The same question for the checksums. macOS 26 does ship a coreutils-shaped
# sha256sum (in /sbin), earlier ones ship none; shasum is perl and has always
# been there, and takes the same `-c -` on stdin. ios.mk made the same choice.
SHA256SUM ?= $(shell command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum -a 256)

LINUX_SO    := $(DIST)/libtacky_webrtc.so
ANDROID_SO  := $(DIST)/libtacky_webrtc-android.so
ANDROID_JAR := $(DIST)/webrtc-android.jar
# The name anotherim-desktop's CMakeLists stages on WIN32 (TACKY_WEBRTC_LIB).
WIN_DLL     := $(DIST)/libtacky_webrtc-win.dll
# And on APPLE, where the suffix is the platform's rather than the target's:
# CMAKE_SHARED_LIBRARY_SUFFIX and Tcl's [info sharedlibextension] agree on it.
MACOS_DYLIB := $(DIST)/libtacky_webrtc.dylib

.PHONY: help status fetch fetch-linux fetch-android fetch-windows fetch-macos \
        xwin libcxx stage stage-linux stage-android stage-windows stage-macos \
        linux-so android android-so android-jar win-dll macos-dylib \
        test-linux verify-linux verify-android verify-windows verify-macos \
        verify-macos-dylib \
        floor-check link-check check-wrapper check-ndk \
        check-mingw-objdump clean-webrtc
.DEFAULT_GOAL := help

help:
	@echo "webrtc.mk - the libwebrtc media backend ($(WEBRTC_RELEASE))"
	@echo
	@echo "  fetch-linux     the prebuilt libwebrtc for x86_64  -> $(WEBRTC_LINUX_DIR)"
	@echo "  fetch-android   the prebuilt libwebrtc for $(WEBRTC_ANDROID_ABI) -> $(WEBRTC_ANDROID_DIR)"
	@echo "  fetch-windows   the prebuilt libwebrtc for Windows x64 -> $(WEBRTC_WINDOWS_DIR)"
	@echo "  fetch-macos     the prebuilt libwebrtc for macOS arm64 -> $(WEBRTC_MACOS_DIR)"
	@echo "  fetch           the three the images build for (not macOS)"
	@echo "  libcxx          the libc++ sources the archive was built against"
	@echo "  xwin            the MSVC CRT and Windows SDK -> $(WEBRTC_XWIN_DIR)  (Microsoft's licence)"
	@echo "  stage-linux     link the above, and Chromium's clang, into \$$WEBRTC_SRC/third_party"
	@echo "  stage-android   the same for Android"
	@echo "  stage-windows   the same for Windows (webrtc-windows, xwin, clang)"
	@echo "  stage-macos     the same for macOS (webrtc-macos, clang, libcxx)"
	@echo "  linux-so        $(LINUX_SO)          [common image]"
	@echo "  android-so      $(ANDROID_SO)  [android image]"
	@echo "  android-jar     $(ANDROID_JAR)          [prebuilt, unchanged]"
	@echo "  android         android-so and android-jar"
	@echo "  win-dll         $(WIN_DLL)     [common image]"
	@echo "  macos-dylib     $(MACOS_DYLIB)       [on a Mac]"
	@echo "  test-linux      the wrapper's own ctest suite in $(WEBRTC_BUILD) (the fan-out's contract)"
	@echo "  verify-linux    what the desktop archive is, and for which libc"
	@echo "  verify-android  that the archive is $(WEBRTC_ANDROID_ABI) and the jar is a jar"
	@echo "  verify-windows  the DLL's format, exports and imports"
	@echo "  verify-macos    what the macOS archive is"
	@echo "  verify-macos-dylib  the dylib's format, export and what it links"
	@echo "  floor-check     link the whole desktop archive, report its glibc floor"
	@echo "  link-check      link the Android archive under the NDK, report the ELF"
	@echo "  status          what is present and what is missing"
	@echo "  clean-webrtc    drop the build trees (keeps the downloads)"
	@echo
	@echo "In an image, never on the host:"
	@echo "  docker/run.sh common  make -f webrtc.mk linux-so"
	@echo "  docker/run.sh android make -f webrtc.mk android"
	@echo "  docker/run.sh common  make -f webrtc.mk win-dll"
	@echo
	@echo "On a Mac, directly -- there is no image with Xcode:"
	@echo "  make -f webrtc.mk macos-dylib"
	@echo
	@echo "The wrapper is native/tacky-media/webrtc, built from $(WEBRTC_SRC); see docs/DEPLOY.md."

status:
	@printf '%-21s%s\n' release "$(WEBRTC_RELEASE)"
	@printf '%-21s%s\n' "libwebrtc x86_64" "$$([ -f $(WEBRTC_LINUX_LIB) ] \
	    && du -h $(WEBRTC_LINUX_LIB) | cut -f1 || echo 'missing  (make -f webrtc.mk fetch-linux)')"
	@printf '%-21s%s\n' "libwebrtc $(WEBRTC_ANDROID_ABI)" "$$([ -f $(WEBRTC_ANDROID_LIB) ] \
	    && du -h $(WEBRTC_ANDROID_LIB) | cut -f1 || echo 'missing  (make -f webrtc.mk fetch-android)')"
	@printf '%-21s%s\n' webrtc.jar "$$([ -f $(WEBRTC_ANDROID_JAR) ] \
	    && du -h $(WEBRTC_ANDROID_JAR) | cut -f1 || echo 'missing  (make -f webrtc.mk fetch-android)')"
	@printf '%-21s%s\n' "webrtc.lib (win x64)" "$$([ -f $(WEBRTC_WINDOWS_LIB) ] \
	    && du -h $(WEBRTC_WINDOWS_LIB) | cut -f1 || echo 'missing  (make -f webrtc.mk fetch-windows)')"
	@printf '%-21s%s\n' "libwebrtc arm64 (mac)" "$$([ -f $(WEBRTC_MACOS_LIB) ] \
	    && du -h $(WEBRTC_MACOS_LIB) | cut -f1 || echo 'missing  (make -f webrtc.mk fetch-macos)')"
	@printf '%-21s%s\n' "msvc crt + sdk" "$$([ -d $(WEBRTC_XWIN_DIR)/crt/lib/x86_64 ] \
	    && echo "$(WEBRTC_XWIN_DIR)" || echo 'missing  (make -f webrtc.mk xwin)')"
	@printf '%-21s%s\n' clang "$$([ -x $(WEBRTC_CLANG_DIR)/bin/clang++ ] \
	    && echo "$(WEBRTC_CLANG_PKG)" || echo 'missing  (staged by stage-linux / stage-android)')"
	@printf '%-21s%s\n' "libc++ sources" "$$([ -f $(WEBRTC_BTLIBCXX_DIR)/__config_site ] \
	    && echo '$(WEBRTC_PREBUILT)/{libcxx,libcxxabi,buildtools-libcxx}' \
	    || echo 'missing  (make -f webrtc.mk libcxx)')"
	@printf '%-21s%s\n' "wrapper (native/tacky-media/webrtc)" "$$([ -f $(WEBRTC_SRC)/CMakeLists.txt ] \
	    && echo "$(WEBRTC_SRC) @ $$(git -C $(WEBRTC_SRC) rev-parse --short HEAD 2>/dev/null)" \
	    || echo 'missing  (git submodule update --init $(WEBRTC_SRC))')"
	@printf '%-21s%s\n' "frame stream" "$$([ -f $(RTCMV_SRC)/src/rtcmv_stream.c ] \
	    && echo "$(RTCMV_SRC)" \
	    || echo 'missing or pre-frame-stream  (native/tacky-media/framestream, RTCMV_SRC)')"
	@printf '%-21s%s\n' "tcl (desktop)" "$$([ -f $(WEBRTC_TCL_PREFIX)/include/tcl.h ] \
	    && echo "$(WEBRTC_TCL_PREFIX)" || echo 'missing  (docker/appimage-qt.sh builds it)')"
	@printf '%-21s%s\n' "tcl (android)" "$$([ -f $(WEBRTC_ANDROID_TCL_PREFIX)/include/tcl.h ] \
	    && echo "$(WEBRTC_ANDROID_TCL_PREFIX)" || echo 'missing  (docker/android.sh builds it)')"
	@printf '%-21s%s\n' "tcl (macos)" "$$([ -f $(WEBRTC_MACOS_TCL_PREFIX)/include/tcl.h ] \
	    && echo "$(WEBRTC_MACOS_TCL_PREFIX)" || echo 'missing  (make -f build.mk libtacky)')"
	@printf '%-21s%s\n' "tcl (source, win)" "$$([ -f $(WEBRTC_TCL_SRC)/generic/tclStubLib.c ] \
	    && echo "$(WEBRTC_TCL_SRC)" || echo 'missing  (docker/appimage-qt.sh unpacks it)')"
	@printf '%-21s%s\n' artifacts "$$(ls -1 $(LINUX_SO) $(ANDROID_SO) $(ANDROID_JAR) $(WIN_DLL) $(MACOS_DYLIB) \
	    2>/dev/null | tr '\n' ' ' | grep . || echo none)"

# ---------------------------------------------------------------------------
# Fetching. Download, check, unpack, and nothing else: the tarballs are kept so
# that a re-unpack costs nothing and a checksum can be re-run against the exact
# bytes that were verified.
#
# --fail so an error page is not saved as a tarball, -L because a release asset
# is a redirect to object storage, and the checksum before the unpack so a
# truncated download cannot half-populate the tree.
#
# The engine's network, not the host's: this runs inside the image like
# everything else.

$(WEBRTC_DL)/$(WEBRTC_LINUX_ASSET):
	mkdir -p $(@D)
	curl -fsSL -o $@.part $(WEBRTC_BASE_URL)/$(WEBRTC_LINUX_ASSET)
	printf '%s  %s\n' "$(WEBRTC_LINUX_SHA256)" "$@.part" | $(SHA256SUM) -c -
	mv -f $@.part $@

# Chromium's clang. Its own storage, not a release asset, so no -L dance; the
# package unpacks straight into the directory the wrapper expects.
# libwebrtc.a was compiled against a particular libc++, and the wrapper's
# translation units have to agree with it: the same headers and the same
# __config_site, or the two disagree about the layout of a std::string and the
# result miscompiles rather than failing to link.
#
# The commits are not pinned here. They are in the archive's own VERSIONS file,
# so bumping WEBRTC_RELEASE moves them with it and the two cannot drift apart.
# gitiles serves a tarball per commit, which is one download rather than a
# clone of llvm's history; no checksum, because the archive is generated on
# request and its bytes are not stable, so the check is that the files the
# wrapper names came out. This is the one unpinned fetch in the file: the
# commit is pinned, the bytes it is served as are not.
#
# Both packages carry the same VERSIONS (one release, one toolchain), so the
# rule reads whichever is unpacked and fetches the desktop one only when
# neither is -- an Android-only run does not download 115 MB for a text file.
WEBRTC_LIBCXX_DIR    := $(WEBRTC_PREBUILT)/libcxx
WEBRTC_LIBCXXABI_DIR := $(WEBRTC_PREBUILT)/libcxxabi
WEBRTC_BTLIBCXX_DIR  := $(WEBRTC_PREBUILT)/buildtools-libcxx

#
# The fallback, when nothing is unpacked yet, is the host's own package: on a
# Mac the desktop archive is the macOS one and fetching the Linux build to read
# a text file would cost 700 MB of someone else's platform.
ifeq ($(WEBRTC_HOST_OS),Darwin)
WEBRTC_VERSIONS_DEFAULT := $(WEBRTC_MACOS_DIR)/VERSIONS
else
WEBRTC_VERSIONS_DEFAULT := $(WEBRTC_LINUX_DIR)/VERSIONS
endif
WEBRTC_VERSIONS := $(firstword $(wildcard $(WEBRTC_LINUX_DIR)/VERSIONS \
                                          $(WEBRTC_ANDROID_DIR)/VERSIONS \
                                          $(WEBRTC_MACOS_DIR)/VERSIONS) \
                               $(WEBRTC_VERSIONS_DEFAULT))
$(WEBRTC_LINUX_DIR)/VERSIONS: $(WEBRTC_LINUX_LIB)
$(WEBRTC_ANDROID_DIR)/VERSIONS: $(WEBRTC_ANDROID_LIB)
$(WEBRTC_MACOS_DIR)/VERSIONS: $(WEBRTC_MACOS_LIB)

# $(1) the VERSIONS key holding the URL, $(2) the one holding the commit,
# $(3) the directory, $(4) a path inside the repository or empty, $(5) a file
# that must exist afterwards.
define fetch-gitiles
	@set -eu; v=$(WEBRTC_VERSIONS); \
	url=$$(sed -n "s/^$(1)=//p" $$v); commit=$$(sed -n "s/^$(2)=//p" $$v); \
	[ -n "$$url" ] && [ -n "$$commit" ] || { \
	  echo "webrtc.mk: $(1)/$(2) missing from $$v"; exit 1; }; \
	url=$${url%.git}; \
	echo "  $(3) <- $$url @ $$commit $(4)"; \
	rm -rf $(3); mkdir -p $(3); \
	curl -fsSL "$$url/+archive/$$commit$(4).tar.gz" | tar xz -C $(3); \
	test -e $(5) || { echo "webrtc.mk: $(5) did not come out of that archive"; exit 1; }
endef

$(WEBRTC_LIBCXX_DIR)/include/__config: $(WEBRTC_VERSIONS)
	$(call fetch-gitiles,WEBRTC_SRC_THIRD_PARTY_LIBCXX_SRC_URL,WEBRTC_SRC_THIRD_PARTY_LIBCXX_SRC_COMMIT,$(WEBRTC_LIBCXX_DIR),,$@)

$(WEBRTC_LIBCXXABI_DIR)/include/cxxabi.h: $(WEBRTC_VERSIONS)
	$(call fetch-gitiles,WEBRTC_SRC_THIRD_PARTY_LIBCXXABI_SRC_URL,WEBRTC_SRC_THIRD_PARTY_LIBCXXABI_SRC_COMMIT,$(WEBRTC_LIBCXXABI_DIR),,$@)

# Only one file is wanted out of buildtools, so only that directory is asked
# for. `libc++` is URL-escaped: gitiles takes the path verbatim otherwise.
$(WEBRTC_BTLIBCXX_DIR)/__config_site: $(WEBRTC_VERSIONS)
	$(call fetch-gitiles,WEBRTC_SRC_BUILDTOOLS_URL,WEBRTC_SRC_BUILDTOOLS_COMMIT,$(WEBRTC_BTLIBCXX_DIR),/third_party/libc%2B%2B,$@)

WEBRTC_LIBCXX_FILES := $(WEBRTC_LIBCXX_DIR)/include/__config \
                       $(WEBRTC_LIBCXXABI_DIR)/include/cxxabi.h \
                       $(WEBRTC_BTLIBCXX_DIR)/__config_site

# The libc++ sources this release's libwebrtc.a was built against.
libcxx: $(WEBRTC_LIBCXX_FILES)

$(WEBRTC_DL)/$(WEBRTC_CLANG_PKG):
	mkdir -p $(@D)
	curl -fsSL -o $@.part $(WEBRTC_CLANG_URL)
	printf '%s  %s\n' "$(WEBRTC_CLANG_SHA256)" "$@.part" | $(SHA256SUM) -c -
	mv -f $@.part $@

$(WEBRTC_CLANG_DIR)/bin/clang++: $(WEBRTC_DL)/$(WEBRTC_CLANG_PKG)
	rm -rf $(WEBRTC_CLANG_DIR)
	mkdir -p $(WEBRTC_CLANG_DIR)
	tar xJf $< -C $(WEBRTC_CLANG_DIR)
	@test -f $@ || { echo "webrtc.mk: $(WEBRTC_CLANG_PKG) has no bin/clang++"; exit 1; }
	@touch $@

$(WEBRTC_DL)/$(WEBRTC_ANDROID_ASSET):
	mkdir -p $(@D)
	curl -fsSL -o $@.part $(WEBRTC_BASE_URL)/$(WEBRTC_ANDROID_ASSET)
	printf '%s  %s\n' "$(WEBRTC_ANDROID_SHA256)" "$@.part" | $(SHA256SUM) -c -
	mv -f $@.part $@

# --strip-components=1: the archives carry everything under a top-level webrtc/,
# and the layout the wrapper looks for starts at include/ and lib/.
$(WEBRTC_LINUX_LIB): $(WEBRTC_DL)/$(WEBRTC_LINUX_ASSET)
	rm -rf $(WEBRTC_LINUX_DIR)
	mkdir -p $(WEBRTC_LINUX_DIR)
	tar xzf $< -C $(WEBRTC_LINUX_DIR) --strip-components=1
	@test -f $@ || { echo "webrtc.mk: $(WEBRTC_LINUX_ASSET) has no lib/libwebrtc.a;"; \
	  echo "  the upstream package layout has changed. Unpacked tree:"; \
	  find $(WEBRTC_LINUX_DIR) -maxdepth 2 | head -20; exit 1; }
	@touch $@

$(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR): $(WEBRTC_DL)/$(WEBRTC_ANDROID_ASSET)
	rm -rf $(WEBRTC_ANDROID_DIR)
	mkdir -p $(WEBRTC_ANDROID_DIR)
	tar xzf $< -C $(WEBRTC_ANDROID_DIR) --strip-components=1
	@for f in $(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR); do \
	  test -f "$$f" || { echo "webrtc.mk: $(WEBRTC_ANDROID_ASSET) has no $$f;"; \
	    echo "  the upstream package layout has changed. Unpacked tree:"; \
	    find $(WEBRTC_ANDROID_DIR) -maxdepth 2 | head -20; exit 1; }; \
	done
	@touch $(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR)

$(WEBRTC_DL)/$(WEBRTC_WINDOWS_ASSET):
	mkdir -p $(@D)
	curl -fsSL -o $@.part $(WEBRTC_BASE_URL)/$(WEBRTC_WINDOWS_ASSET)
	printf '%s  %s\n' "$(WEBRTC_WINDOWS_SHA256)" "$@.part" | $(SHA256SUM) -c -
	mv -f $@.part $@

# A zip, not a tarball, so no --strip-components: the package's top-level
# webrtc/ is lifted by hand when it is there, and the layout the wrapper looks
# for (lib/webrtc.lib, include/) is asserted either way.
$(WEBRTC_WINDOWS_LIB): $(WEBRTC_DL)/$(WEBRTC_WINDOWS_ASSET)
	rm -rf $(WEBRTC_WINDOWS_DIR)
	mkdir -p $(WEBRTC_WINDOWS_DIR)
	unzip -q $< -d $(WEBRTC_WINDOWS_DIR)
	@if [ -d $(WEBRTC_WINDOWS_DIR)/webrtc ] && [ ! -d $(WEBRTC_WINDOWS_DIR)/lib ]; then \
	  mv $(WEBRTC_WINDOWS_DIR)/webrtc/* $(WEBRTC_WINDOWS_DIR)/ && rmdir $(WEBRTC_WINDOWS_DIR)/webrtc; fi
	@test -f $@ && test -d $(WEBRTC_WINDOWS_DIR)/include || { \
	  echo "webrtc.mk: $(WEBRTC_WINDOWS_ASSET) has no lib/webrtc.lib and include/;"; \
	  echo "  the upstream package layout has changed. Unpacked tree:"; \
	  find $(WEBRTC_WINDOWS_DIR) -maxdepth 2 | head -20; exit 1; }
	@touch $@

$(WEBRTC_DL)/$(WEBRTC_MACOS_ASSET):
	mkdir -p $(@D)
	curl -fsSL -o $@.part $(WEBRTC_BASE_URL)/$(WEBRTC_MACOS_ASSET)
	printf '%s  %s\n' "$(WEBRTC_MACOS_SHA256)" "$@.part" | $(SHA256SUM) -c -
	mv -f $@.part $@

# Frameworks/WebRTC.xcframework is dropped: it is the same libwebrtc built as a
# framework for an Xcode app to embed, some 700 MB of it, and the wrapper links
# the static lib/libwebrtc.a with the headers as it does on every other
# platform. (An iOS client would want the xcframework; ios.mk is where that
# would go.)
$(WEBRTC_MACOS_LIB): $(WEBRTC_DL)/$(WEBRTC_MACOS_ASSET)
	rm -rf $(WEBRTC_MACOS_DIR)
	mkdir -p $(WEBRTC_MACOS_DIR)
	tar xzf $< -C $(WEBRTC_MACOS_DIR) --strip-components=1 --exclude '*/Frameworks/*'
	@test -f $@ || { echo "webrtc.mk: $(WEBRTC_MACOS_ASSET) has no lib/libwebrtc.a;"; \
	  echo "  the upstream package layout has changed. Unpacked tree:"; \
	  find $(WEBRTC_MACOS_DIR) -maxdepth 2 | head -20; exit 1; }
	@touch $@

fetch-linux: $(WEBRTC_LINUX_LIB)
	@echo "fetch-linux: $(WEBRTC_LINUX_DIR) ready"

fetch-android: $(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR)
	@echo "fetch-android: $(WEBRTC_ANDROID_DIR) ready"

fetch-windows: $(WEBRTC_WINDOWS_LIB)
	@echo "fetch-windows: $(WEBRTC_WINDOWS_DIR) ready"

fetch-macos: $(WEBRTC_MACOS_LIB)
	@echo "fetch-macos: $(WEBRTC_MACOS_DIR) ready"

# Not fetch-macos: `fetch` is what an image runs to have everything it can
# build, and no image builds for a Mac.
fetch: fetch-linux fetch-android fetch-windows

# The MSVC CRT and Windows SDK. Idempotent: a splat that is already there is
# left alone, and the download cache under third_party/ means a re-splat after
# `rm -rf` of the output costs no network. --accept-license: see the note at
# WEBRTC_XWIN_DIR -- this is Microsoft's licence for the Visual Studio Build
# Tools and the Windows SDK, and running this target is accepting it.
xwin:
	@if [ -d $(WEBRTC_XWIN_DIR)/crt/lib/x86_64 ] && [ -d $(WEBRTC_XWIN_DIR)/sdk/lib/um/x86_64 ]; then \
	  echo "xwin: $(WEBRTC_XWIN_DIR) present"; \
	else \
	  command -v $(XWIN) >/dev/null 2>&1 || { \
	    echo "webrtc.mk: no xwin on PATH; the common image carries it (docker/common.Dockerfile)"; \
	    exit 1; }; \
	  mkdir -p $(WEBRTC_XWIN_CACHE); \
	  set -x; $(XWIN) --accept-license --arch x86_64 --cache-dir $(WEBRTC_XWIN_CACHE) \
	    $(if $(XWIN_CRT_VERSION),--crt-version $(XWIN_CRT_VERSION),) \
	    $(if $(XWIN_SDK_VERSION),--sdk-version $(XWIN_SDK_VERSION),) \
	    splat --output $(WEBRTC_XWIN_DIR); \
	fi

# What we got, checked rather than assumed. `file` on an archive reports its
# first member, which is exactly the question for a cross-built one.
verify-linux: $(WEBRTC_LINUX_LIB)
	@ls -l $(WEBRTC_LINUX_LIB)
	@file $(WEBRTC_LINUX_LIB)
	@sed -n '1,20p' $(WEBRTC_LINUX_DIR)/VERSIONS 2>/dev/null || true

verify-android: $(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR)
	@ls -l $(WEBRTC_ANDROID_LIB) $(WEBRTC_ANDROID_JAR)
	@obj=$$($(NDK_BIN)/llvm-ar t $(WEBRTC_ANDROID_LIB) 2>/dev/null | head -1); \
	 $(NDK_BIN)/llvm-ar p $(WEBRTC_ANDROID_LIB) "$$obj" > /tmp/webrtc-member.o; \
	 $(NDK_BIN)/llvm-readelf -h /tmp/webrtc-member.o | sed -n '1,12p'; \
	 rm -f /tmp/webrtc-member.o
	@unzip -l $(WEBRTC_ANDROID_JAR) | head -15
	@sed -n '1,20p' $(WEBRTC_ANDROID_DIR)/VERSIONS 2>/dev/null || true

verify-macos: $(WEBRTC_MACOS_LIB)
	@ls -l $(WEBRTC_MACOS_LIB)
	@file $(WEBRTC_MACOS_LIB)
	@sed -n '1,20p' $(WEBRTC_MACOS_DIR)/VERSIONS 2>/dev/null || true

# ---------------------------------------------------------------------------
# Staging into the wrapper checkout. The wrapper finds libwebrtc, clang and the
# libc++ sources under its own third_party/ (its CMakeLists names exactly these
# paths and its README says to unpack them by hand), so rather than teach it a
# variable per tree we put what we fetched where it already looks. Symlinks:
# two copies of a 700 MB archive in one tree is not a saving of anything, and
# a link makes it obvious which release is in use. Absolute targets, which are
# /src/... inside the image: the links are made and followed there.
#
# The toolchain half is the same for both platforms -- Android is compiled by
# the same Chromium clang against the same libc++ sources, with the NDK
# supplying the sysroot -- so both stage targets link it.
WEBRTC_TOOLCHAIN := $(WEBRTC_CLANG_DIR)/bin/clang++ $(WEBRTC_LIBCXX_FILES)

define stage-toolchain
	mkdir -p $(WEBRTC_SRC)/third_party
	ln -sfn $(abspath $(WEBRTC_CLANG_DIR)) $(WEBRTC_SRC)/third_party/clang
	ln -sfn $(abspath $(WEBRTC_LIBCXX_DIR)) $(WEBRTC_SRC)/third_party/libcxx
	ln -sfn $(abspath $(WEBRTC_LIBCXXABI_DIR)) $(WEBRTC_SRC)/third_party/libcxxabi
	ln -sfn $(abspath $(WEBRTC_BTLIBCXX_DIR)) $(WEBRTC_SRC)/third_party/buildtools-libcxx
endef

stage-linux: $(WEBRTC_LINUX_LIB) $(WEBRTC_TOOLCHAIN) check-wrapper
	$(stage-toolchain)
	ln -sfn $(abspath $(WEBRTC_LINUX_DIR)) $(WEBRTC_SRC)/third_party/webrtc
	@echo "stage-linux: $(WEBRTC_SRC)/third_party/{webrtc,clang,libcxx,libcxxabi,buildtools-libcxx} -> $(WEBRTC_PREBUILT)"

stage-android: $(WEBRTC_ANDROID_LIB) $(WEBRTC_TOOLCHAIN) check-wrapper
	$(stage-toolchain)
	ln -sfn $(abspath $(WEBRTC_ANDROID_DIR)) $(WEBRTC_SRC)/third_party/webrtc-android
	@echo "stage-android: $(WEBRTC_SRC)/third_party/{webrtc-android,clang,libcxx,libcxxabi,buildtools-libcxx} -> $(WEBRTC_PREBUILT)"

# macOS takes the same toolchain half as Linux and Android -- the clang package
# is the Mac_arm64 one (WEBRTC_CLANG_HOST above), the libc++ sources are the
# same commits -- with the macOS archive beside it.
stage-macos: $(WEBRTC_MACOS_LIB) $(WEBRTC_TOOLCHAIN) check-wrapper
	$(stage-toolchain)
	ln -sfn $(abspath $(WEBRTC_MACOS_DIR)) $(WEBRTC_SRC)/third_party/webrtc-macos
	@echo "stage-macos: $(WEBRTC_SRC)/third_party/{webrtc-macos,clang,libcxx,libcxxabi,buildtools-libcxx} -> $(WEBRTC_PREBUILT)"

# Windows needs the clang (for clang-cl and lld-link) but none of the libc++
# sources: the wrapper's WIN32 branch uses the MSVC STL from xwin, as the
# archive does.
stage-windows: $(WEBRTC_WINDOWS_LIB) $(WEBRTC_CLANG_DIR)/bin/clang++ xwin check-wrapper
	mkdir -p $(WEBRTC_SRC)/third_party
	ln -sfn $(abspath $(WEBRTC_CLANG_DIR)) $(WEBRTC_SRC)/third_party/clang
	ln -sfn $(abspath $(WEBRTC_WINDOWS_DIR)) $(WEBRTC_SRC)/third_party/webrtc-windows
	ln -sfn $(abspath $(WEBRTC_XWIN_DIR)) $(WEBRTC_SRC)/third_party/xwin
	@echo "stage-windows: $(WEBRTC_SRC)/third_party/{webrtc-windows,xwin,clang} -> $(WEBRTC_PREBUILT)"

stage: stage-linux stage-android stage-windows

# ---------------------------------------------------------------------------
# The wrapper build. Everything below stops with a named command when something
# it needs is absent -- a cmake error out of an empty source directory is how an
# hour goes missing.

check-wrapper:
	@test -f $(WEBRTC_SRC)/CMakeLists.txt || { \
	  echo "webrtc.mk: no wrapper sources at $(WEBRTC_SRC)"; \
	  echo; \
	  echo "  native/tacky-media/webrtc -- the C++ that puts libwebrtc behind the media API of"; \
	  echo "  another-tacky/lib/media/media.tcl -- is a submodule of this"; \
	  echo "  workspace, and an uninitialised one is an empty directory:"; \
	  echo "      git submodule update --init $(WEBRTC_SRC)"; \
	  echo "  A checkout elsewhere: WEBRTC_SRC=<path>. docs/DEPLOY.md has the rest."; \
	  exit 1; }
	@test -f $(RTCMV_SRC)/include/rtcmv.h || { \
	  echo "webrtc.mk: no frame-stream sources at $(RTCMV_SRC) (native/tacky-media/framestream,"; \
	  echo "  or RTCMV_SRC=<an rtc-mv with include/rtcmv.h and src/rtcmv_stream.c>)"; \
	  exit 1; }
	@test -f $(RTCMV_SRC)/src/rtcmv_stream.c || { \
	  echo "webrtc.mk: $(RTCMV_SRC) has no src/rtcmv_stream.c"; \
	  echo "  The wrapper publishes frames into rtc-mv frame streams and needs the"; \
	  echo "  writer that has them (native/tacky-media/framestream; rtc-mv 5dfa7c7 or later)."; \
	  exit 1; }

# Desktop Linux, in the common image so the result matches the AppImage's
# glibc 2.34 floor and the Qt client's own objects.
linux-so: check-wrapper stage-linux
	@test -f $(WEBRTC_TCL_PREFIX)/include/tcl.h || { \
	  echo "webrtc.mk: no Tcl headers at $(WEBRTC_TCL_PREFIX)"; \
	  echo "  The library loads into the interpreter libtacky.a carries, so it"; \
	  echo "  is built against that one's headers. Build it first:"; \
	  echo "      docker/appimage-qt.sh"; \
	  echo "  or point WEBRTC_TCL_PREFIX at tcl.mk's prefix in your tree."; \
	  exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_BUILD) -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DTCL_PREFIX=$(abspath $(WEBRTC_TCL_PREFIX)) \
	    -DRTCMV_SRC=$(abspath $(RTCMV_SRC))
	$(CMAKE) --build $(WEBRTC_BUILD) -j $(JOBS)
	mkdir -p $(DIST)
	cp -f $(WEBRTC_BUILD)/libtacky_webrtc.so $(LINUX_SO)
	@ls -l $(LINUX_SO)

# The wrapper's own tests, which linux-so built beside the library: a plain
# C++ program holding src/fanout.h to its contract (tests/fanout_test.cc), run
# by ctest. deps.mk's test-media-webrtc runs it before the Tcl scripts.
test-linux:
	@test -f $(WEBRTC_BUILD)/CTestTestfile.cmake || { \
	  echo "webrtc.mk: no test tree at $(WEBRTC_BUILD); build the library first (linux-so)"; \
	  exit 1; }
	ctest --test-dir $(WEBRTC_BUILD) --output-on-failure

# macOS arm64, on the Mac itself -- there is no image with Xcode, and the
# wrapper's camera is Objective-C++ against AVFoundation, which needs the macOS
# SDK the command line tools install. Chromium's clang still does the
# compiling, for the libc++ reason above; it takes the SDK from `xcrun
# --show-sdk-path`, which the wrapper's CMakeLists asks for.
#
# The interpreter is this workspace's own (`make -f build.mk libtacky`), not a
# Homebrew tclsh: stubs are a table of offsets and two Tcl 9.0 builds do not
# have to agree on it.
macos-dylib: check-wrapper stage-macos
	@test -f $(WEBRTC_MACOS_TCL_PREFIX)/include/tcl.h || { \
	  echo "webrtc.mk: no Tcl headers at $(WEBRTC_MACOS_TCL_PREFIX)"; \
	  echo "  The library loads into the interpreter libtacky.a carries, so it"; \
	  echo "  is built against that one's headers. Build it first:"; \
	  echo "      make -f build.mk libtacky"; \
	  echo "  or point WEBRTC_MACOS_TCL_PREFIX at tcl.mk's prefix in your tree."; \
	  exit 1; }
	@xcrun --show-sdk-path >/dev/null 2>&1 || { \
	  echo "webrtc.mk: no macOS SDK (xcrun --show-sdk-path failed)"; \
	  echo "      xcode-select --install"; \
	  exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_MACOS_BUILD) -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DWEBRTC_MACOS=ON \
	    -DTCL_PREFIX=$(abspath $(WEBRTC_MACOS_TCL_PREFIX)) \
	    -DRTCMV_SRC=$(abspath $(RTCMV_SRC))
	$(CMAKE) --build $(WEBRTC_MACOS_BUILD) -j $(JOBS)
	mkdir -p $(DIST)
	cp -f $(WEBRTC_MACOS_BUILD)/libtacky_webrtc.dylib $(MACOS_DYLIB)
	@ls -l $(MACOS_DYLIB)

# What the dylib is: a Mach-O arm64 shared library exporting Tackymediawebrtc_Init
# and nothing else, linked against system frameworks and libSystem only -- no
# libc++.dylib, because the libc++ inside libwebrtc.a is the only one in it.
verify-macos-dylib: $(MACOS_DYLIB)
	@ls -l $(MACOS_DYLIB)
	@file $(MACOS_DYLIB)
	@echo "-- exported:"
	@nm -gU $(MACOS_DYLIB) | sed -n '1,10p'
	@echo "-- linked against:"
	@otool -L $(MACOS_DYLIB) | sed -n '2,40p'
	@otool -L $(MACOS_DYLIB) | grep -q 'libc++' && { \
	  echo "webrtc.mk: the dylib links a system libc++; the archive's own is the only one it may have"; \
	  exit 1; } || true

check-ndk:
	@test -x $(NDK_BIN)/llvm-ar || { \
	  echo "webrtc.mk: no NDK at $(ANDROID_NDK)"; \
	  echo "  Run this in the android image, which carries r29:"; \
	  echo "      docker/run.sh android make -f webrtc.mk android"; \
	  exit 1; }

# Android arm64-v8a. The NDK, the API level and the interpreter are the ones
# libtacky-android.a is built with; a second NDK's libc++ in the same process is
# the kind of trap that only shows up at run time. The wrapper's own libc++ is
# the archive's, hidden behind its version script along with everything but
# Tackymediawebrtc_Init, JNI_OnLoad and the Java_* natives webrtc.jar calls by name.
#
# No -DANDROID_ABI or -DANDROID_PLATFORM: the wrapper is not built through the
# NDK's toolchain file. Its CMakeLists sets the target triple itself
# (aarch64-linux-android30, which is $(WEBRTC_ANDROID_ABI) at API $(ANDROID_API))
# and takes only the sysroot from WEBRTC_ANDROID_NDK; the two variables here
# feed check-ndk, verify-android and link-check.
# --strip-debug, not --strip-unneeded: the DWARF of libwebrtc's members is
# most of the file (79 MB of it, 14 MB of code), and the Android Gradle
# plugin does NOT strip a library staged into libs/ as a plain jniLib --
# the 0.2.1 apk was measured carrying all of it. The dynamic symbols stay:
# Tackymediawebrtc_Init, JNI_OnLoad and the Java_* natives are what the loader
# and the jar's classes look up.
android-so: check-wrapper check-ndk stage-android
	@test -f $(WEBRTC_ANDROID_TCL_PREFIX)/include/tcl.h || { \
	  echo "webrtc.mk: no bionic Tcl headers at $(WEBRTC_ANDROID_TCL_PREFIX)"; \
	  echo "  That prefix is the apk's interpreter, built on the way to the apk:"; \
	  echo "      docker/android.sh --debug"; \
	  echo "  or point WEBRTC_ANDROID_TCL_PREFIX at another android.mk run's"; \
	  echo "  <ANDROID_BUILD>/_build-android/local."; \
	  exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_ANDROID_BUILD) -G Ninja \
	    -DCMAKE_BUILD_TYPE=Release \
	    -DWEBRTC_ANDROID_NDK=$(ANDROID_NDK) \
	    -DTCL_PREFIX=$(abspath $(WEBRTC_ANDROID_TCL_PREFIX)) \
	    -DRTCMV_SRC=$(abspath $(RTCMV_SRC))
	$(CMAKE) --build $(WEBRTC_ANDROID_BUILD) -j $(JOBS)
	mkdir -p $(DIST)
	$(NDK_BIN)/llvm-strip --strip-debug -o $(ANDROID_SO) $(WEBRTC_ANDROID_BUILD)/libtacky_webrtc.so
	@ls -l $(ANDROID_SO)

# The jar is libwebrtc's own Java half -- org.webrtc's camera, audio device and
# JNI classes, which the native library calls back into. It is taken from the
# prebuilt package unchanged and needs no wrapper, so this target works today
# and is the one half of Android that does. anotherim-desktop copies it into the
# package as libs/webrtc.jar next to libs/arm64-v8a/libtacky_webrtc.so; it is
# dead weight without that .so, which is why `android` builds both.
$(ANDROID_JAR): $(WEBRTC_ANDROID_JAR)
	mkdir -p $(DIST)
	cp -f $< $@
	chmod 644 $@

android-jar: $(ANDROID_JAR)
	@ls -l $(ANDROID_JAR)

android: android-so android-jar

# Windows x64, in the common image: the clang-cl build described at
# WEBRTC_TCL_SRC. No toolchain file -- the wrapper's CMakeLists sets
# CMAKE_SYSTEM_NAME, the compilers and the /imsvc and /libpath flags itself
# from WEBRTC_WINDOWS_SDK, before project().
win-dll: check-wrapper stage-windows
	@test -f $(WEBRTC_TCL_SRC)/generic/tclStubLib.c || { \
	  echo "webrtc.mk: no Tcl source tree at $(WEBRTC_TCL_SRC)"; \
	  echo "  The DLL compiles Tcl's stubs library from source (see WEBRTC_TCL_SRC)."; \
	  echo "  docker/appimage-qt.sh unpacks one at anotherim-desktop/build-deps/tcl9.0.3, or"; \
	  echo "  point WEBRTC_TCL_SRC at any Tcl 9.0 source tree."; \
	  exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_WINDOWS_BUILD) -G Ninja \
	    -DWEBRTC_WINDOWS_SDK=$(abspath $(WEBRTC_XWIN_DIR)) \
	    -DTCL_SRC=$(abspath $(WEBRTC_TCL_SRC)) \
	    -DRTCMV_SRC=$(abspath $(RTCMV_SRC))
	$(CMAKE) --build $(WEBRTC_WINDOWS_BUILD) -j $(JOBS)
	mkdir -p $(DIST)
	cp -f $(WEBRTC_WINDOWS_BUILD)/libtacky_webrtc.dll $(WIN_DLL)
	@ls -l $(WIN_DLL)

# What the DLL is: a PE32+ for x86-64 that exports Tackymediawebrtc_Init and
# imports system DLLs only -- no msvcp*/vcruntime*, because the MSVC runtime
# is linked statically (/MT) as in webrtc.lib itself; the ucrt (api-ms-win-*)
# is part of Windows 10. MinGW's objdump reads PE as well as anything.
check-mingw-objdump:
	@command -v x86_64-w64-mingw32-objdump >/dev/null 2>&1 || { \
	  echo "webrtc.mk: no x86_64-w64-mingw32-objdump; run this in the common image"; exit 1; }

verify-windows: check-mingw-objdump
	@test -f $(WIN_DLL) || { echo "webrtc.mk: no $(WIN_DLL); make -f webrtc.mk win-dll"; exit 1; }
	@ls -l $(WIN_DLL)
	@sha256sum $(WIN_DLL)
	@x86_64-w64-mingw32-objdump -f $(WIN_DLL) | sed -n '/file format/p'
	@echo "exports:"
	@x86_64-w64-mingw32-objdump -p $(WIN_DLL) | sed -n '/Ordinal\/Name Pointer/,/^$$/p' \
	    | grep -E '^\s+\[ *[0-9]+\]' | awk '{print "  " $$NF}'
	@x86_64-w64-mingw32-objdump -p $(WIN_DLL) | grep -q 'Tackymediawebrtc_Init' || { \
	  echo "webrtc.mk: the DLL does not export Tackymediawebrtc_Init"; exit 1; }
	@echo "imports:"
	@x86_64-w64-mingw32-objdump -p $(WIN_DLL) | sed -n 's/^\s*DLL Name: /  /p' | sort -u
	@! x86_64-w64-mingw32-objdump -p $(WIN_DLL) | grep -iq 'DLL Name: \(msvcp\|vcruntime\|libstdc++\|libgcc\|libwinpthread\)' || { \
	  echo "webrtc.mk: the DLL imports a C++ or C runtime DLL; it is meant to carry its own"; exit 1; }

# ---------------------------------------------------------------------------
# Checks on the prebuilt itself. They predate the wrapper build and answer
# "would this archive be usable at all" without it, which is the question after
# bumping WEBRTC_RELEASE and before moving the wrapper to the new one.
#
# The translation unit is generated rather than kept as a file: it is a probe,
# not code of ours, and a probe that lives on disk is a thing someone later
# mistakes for the backend.
define WEBRTC_PROBE_SRC
#include "rtc_base/logging.h"
#include "api/task_queue/default_task_queue_factory.h"
#include "api/environment/environment_factory.h"
extern "C" int tacky_webrtc_probe(void) {
    webrtc::LogMessage::LogToDebug(webrtc::LS_INFO);
    auto env = webrtc::CreateEnvironment();
    auto f = webrtc::CreateDefaultTaskQueueFactory();
    return f ? 1 : 0;
}
endef
export WEBRTC_PROBE_SRC

WEBRTC_PROBE_DIR := build-webrtc/probe

# Does the desktop archive keep the AppImage's glibc floor? --whole-archive so
# the answer covers the whole of libwebrtc and not only the parts this probe
# happens to reference; --allow-multiple-definition because the archive carries
# a few build-tool objects that each define main; --unresolved-symbols because
# a shared object of half a stack has no business resolving X11 and friends.
#
# Verified on 2026-09-20 in the common image: nothing above GLIBC_2.34, which
# is the floor docker/in-image-appimage-qt.sh enforces.
floor-check: $(WEBRTC_LINUX_LIB)
	mkdir -p $(WEBRTC_PROBE_DIR)
	echo "$$WEBRTC_PROBE_SRC" > $(WEBRTC_PROBE_DIR)/probe.cc
	g++ -std=c++20 -fPIC -c -O2 -DWEBRTC_POSIX -DWEBRTC_LINUX -DNDEBUG \
	    -isystem $(WEBRTC_LINUX_DIR)/include \
	    -isystem $(WEBRTC_LINUX_DIR)/include/third_party/abseil-cpp \
	    -isystem $(WEBRTC_LINUX_DIR)/include/third_party/boringssl/src/include \
	    $(WEBRTC_PROBE_DIR)/probe.cc -o $(WEBRTC_PROBE_DIR)/probe.o
	g++ -shared -o $(WEBRTC_PROBE_DIR)/libprobe.so $(WEBRTC_PROBE_DIR)/probe.o \
	    -Wl,--whole-archive $(WEBRTC_LINUX_LIB) -Wl,--no-whole-archive \
	    -Wl,--unresolved-symbols=ignore-all -Wl,--allow-multiple-definition \
	    -ldl -lpthread -lm
	@floor=$$(objdump -T $(WEBRTC_PROBE_DIR)/libprobe.so \
	    | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1); \
	 echo "libwebrtc asks for at most $$floor"; \
	 [ "$$(printf '%s\nGLIBC_2.34\n' "$$floor" | sort -V | tail -1)" = GLIBC_2.34 ] || { \
	   echo "webrtc.mk: this build of libwebrtc needs $$floor, above the AppImage's"; \
	   echo "  GLIBC_2.34 floor. Pin an older WEBRTC_LINUX_ASSET."; exit 1; }

# The same question for Android, where the floor is the NDK's and the answer
# that matters is whether the archive links under it at all: the prebuilt is
# built with its own clang and its own libc++, and the .so this produces is
# compiled with the NDK's. Verified on 2026-09-20 with r29: it links, and the
# result is an aarch64 shared object.
#
# The libc++ headers in the package are NOT usable -- the top-level ones
# (`__config`, `vector`, `string`) are missing from both packages, so
# `-nostdinc++ -isystem .../libc++/src/include` stops at the first include.
# The NDK's own libc++ is what works for a probe that shares no std:: object
# with the archive, which is the flag set below; the wrapper proper cannot
# take that shortcut and uses the sources `libcxx` fetches.
link-check: check-ndk $(WEBRTC_ANDROID_LIB)
	mkdir -p $(WEBRTC_PROBE_DIR)
	echo "$$WEBRTC_PROBE_SRC" > $(WEBRTC_PROBE_DIR)/probe.cc
	$(NDK_BIN)/aarch64-linux-android$(ANDROID_API)-clang++ \
	    -std=c++20 -fPIC -shared -O2 \
	    -DWEBRTC_POSIX -DWEBRTC_ANDROID -DWEBRTC_LINUX -DNDEBUG \
	    -isystem $(WEBRTC_ANDROID_DIR)/include \
	    -isystem $(WEBRTC_ANDROID_DIR)/include/third_party/abseil-cpp \
	    -isystem $(WEBRTC_ANDROID_DIR)/include/third_party/boringssl/src/include \
	    $(WEBRTC_PROBE_DIR)/probe.cc -o $(WEBRTC_PROBE_DIR)/libprobe-android.so \
	    $(WEBRTC_ANDROID_LIB) -llog -lOpenSLES -lEGL -lGLESv2
	@$(NDK_BIN)/llvm-readelf -h $(WEBRTC_PROBE_DIR)/libprobe-android.so \
	    | sed -n '/Class\|Machine\|Type/p'
	@ls -l $(WEBRTC_PROBE_DIR)/libprobe-android.so

clean-webrtc:
	rm -rf $(WEBRTC_BUILD) $(WEBRTC_ANDROID_BUILD) $(WEBRTC_WINDOWS_BUILD) $(WEBRTC_MACOS_BUILD)
	@echo "clean-webrtc: build trees dropped; $(WEBRTC_PREBUILT) kept (xwin and its cache too)"
