# webrtc.mk -- the second implementation of include/tacky_media.h:
# libtackymedia_webrtc.so, the C++ under webrtc/ over a pinned prebuilt
# libwebrtc, exporting the same tacky_media_* symbols as libtackymedia.
# Included by the Makefile (its BUILD_DIR, JOBS, OFFLINE and `fetch` apply).
#
# Opt-in: nothing in `lib`, `test` or `coverage` reaches it, because the
# first `make webrtc` downloads 1.4 GB (the prebuilt, Chromium's clang, the
# libc++ sources). The library has no soname: a host loads it by path,
# instead of libtackymedia.so.1 and never beside it.
#
# WHY THE PREBUILT AND ITS COMPILER. A libwebrtc build from source is a
# depot_tools checkout of some 30 GB and hours of compiling, so we take the
# static libwebrtc.a shiguredo-webrtc-build publishes per platform from an
# unmodified upstream checkout (BSD-3-Clause). That archive carries its own
# libc++, built with Chromium's __config_site (namespace std::__Cr, ABI v2,
# hardening on): every std::string crossing between webrtc/'s objects and the
# archive's has that layout, so webrtc/ is compiled by the same clang against
# the same libc++ headers and __config_site, and linked -nostdlib++ so the
# archive's libc++ is the only one. Built with the image's gcc it does not
# link; with another libc++ of the same name it links and miscompiles. The
# result needs no libstdc++, so it loads beside Qt's.
#
# Pinned by release and by checksum: the release stops the version moving,
# the checksum catches it moving anyway. A new pin:
#
#   curl -s https://api.github.com/repos/shiguredo-webrtc-build/webrtc-build/releases/latest \
#     | jq -r '.tag_name, (.assets[]|"\(.name) \(.digest)")'
#
# The Linux asset is the oldest Ubuntu they publish for x86_64, deliberately:
# a function the archive calls that is missing from an older glibc would
# raise the floor of everything that loads it (libtacky's AppImage holds
# glibc 2.34; `webrtc-verify` prints the floor).
WEBRTC_RELEASE        ?= m154.8037.1.1
WEBRTC_BASE_URL       ?= https://github.com/shiguredo-webrtc-build/webrtc-build/releases/download/$(WEBRTC_RELEASE)
WEBRTC_LINUX_ASSET    ?= webrtc.ubuntu-22.04_x86_64.tar.gz
WEBRTC_LINUX_SHA256   ?= e750206be6eed2b8b3dd91bd497112eb104a77fa9fafde6fa8d1fb126b8b2201
WEBRTC_ANDROID_ASSET  ?= webrtc.android.tar.gz
WEBRTC_ANDROID_SHA256 ?= 4bd95b1d850613d54921e4daeddce5a248c8dc68e1570d1f1f65fa94f2fc48df
# clang-cl with the static MSVC runtime and STL (/MT); webrtc/ is built the same way.
WEBRTC_WINDOWS_ASSET  ?= webrtc.windows_x86_64.zip
WEBRTC_WINDOWS_SHA256 ?= 7ed43bad348830f8d70e8d2be414274aa5bd07c0838cb8086162990c8c8671c9
WEBRTC_MACOS_ASSET    ?= webrtc.macos_arm64.tar.gz
WEBRTC_MACOS_SHA256   ?= ece889e21009d7c545d61bfcd5f86a73b632744c5c398501a9a18421c1bd94b3

# Chromium's clang, the compiler libwebrtc.a was built with: one package per
# Chromium toolchain revision, per host, since it runs where the build runs.
WEBRTC_CLANG_PKG      ?= clang-llvmorg-24-init-3796-g20e97c4b-2.tar.xz
ifeq ($(HOST_OS),Darwin)
WEBRTC_CLANG_HOST     ?= Mac_arm64
WEBRTC_CLANG_SHA256   ?= 50946ba4d9fef901a4a5f7cbf3893103ef4c82c569d088082f5497c7ae038515
else
WEBRTC_CLANG_HOST     ?= Linux_x64
WEBRTC_CLANG_SHA256   ?= 86d53b33007a35695645e3867589a20f6f8aeedd146331e1a2ec8fd371e05ea2
endif
WEBRTC_CLANG_URL      ?= https://commondatastorage.googleapis.com/chromium-browser-clang/$(WEBRTC_CLANG_HOST)/$(WEBRTC_CLANG_PKG)

# One directory per release, so a new pin cannot half-update a tree. Not under
# BUILD_DIR: the linux and windows images (_build/linux, _build/windows)
# share one copy, as they share DL_DIR. Any existing directory of this layout
# will do (libtacky's _build/webrtc/<release>, say); in the container it has
# to be inside the checkout or mounted (TACKY_MEDIA_RUN_ARGS), since the
# links `webrtc-stage` makes are followed there.
WEBRTC_PREBUILT ?= $(TACKY_MEDIA_DIR)/_build/webrtc/$(WEBRTC_RELEASE)
override WEBRTC_PREBUILT := $(abspath $(WEBRTC_PREBUILT))
WEBRTC_DL          := $(WEBRTC_PREBUILT)/download
WEBRTC_CLANG_DIR   := $(WEBRTC_PREBUILT)/clang
WEBRTC_LINUX_DIR   := $(WEBRTC_PREBUILT)/linux-x86_64
WEBRTC_ANDROID_DIR := $(WEBRTC_PREBUILT)/android
WEBRTC_WINDOWS_DIR := $(WEBRTC_PREBUILT)/windows-x86_64
WEBRTC_MACOS_DIR   := $(WEBRTC_PREBUILT)/macos-arm64
WEBRTC_LIBCXX_DIR    := $(WEBRTC_PREBUILT)/libcxx
WEBRTC_LIBCXXABI_DIR := $(WEBRTC_PREBUILT)/libcxxabi
WEBRTC_BTLIBCXX_DIR  := $(WEBRTC_PREBUILT)/buildtools-libcxx
WEBRTC_LINUX_LIB   := $(WEBRTC_LINUX_DIR)/lib/libwebrtc.a
WEBRTC_ANDROID_LIB := $(WEBRTC_ANDROID_DIR)/lib/arm64-v8a/libwebrtc.a
WEBRTC_ANDROID_JAR := $(WEBRTC_ANDROID_DIR)/jar/webrtc.jar
WEBRTC_WINDOWS_LIB := $(WEBRTC_WINDOWS_DIR)/lib/webrtc.lib
WEBRTC_MACOS_LIB   := $(WEBRTC_MACOS_DIR)/lib/libwebrtc.a
WEBRTC_CLANG       := $(WEBRTC_CLANG_DIR)/bin/clang++

# The CMake project, and extra -D flags for it. Its build trees, one per
# toolchain: objects of two must not mix.
WEBRTC_SRC         ?= $(TACKY_MEDIA_DIR)/webrtc
override WEBRTC_SRC := $(abspath $(WEBRTC_SRC))
WEBRTC_CMAKE_FLAGS ?=
WEBRTC_TREE         = $(BUILD_DIR)/webrtc
WEBRTC_ANDROID_TREE = $(BUILD_DIR)/webrtc-android
WEBRTC_WINDOWS_TREE = $(WIN_BUILD_DIR)/webrtc
WEBRTC_MACOS_TREE   = $(BUILD_DIR)/webrtc-macos
WEBRTC_LIBNAME     := libtackymedia_webrtc

# Android: the NDK supplies the sysroot only (the compiler is Chromium's
# clang, for the libc++ reason above). No image here carries one: mount it.
ANDROID_NDK ?=

# Windows: the MSVC CRT and Windows SDK, laid down by xwin (in the windows
# image) from Microsoft's feed at build time, never baked into an image:
# --accept-license accepts Microsoft's Visual Studio licence on your behalf,
# which is what running `win-webrtc` means. Pinned to what xwin 0.10.0's
# manifest 17 resolved to on 2026-09-22 (`xwin --arch x86_64 list` for a new
# pin), so "latest" cannot move under a release build.
XWIN             ?= xwin
XWIN_CRT_VERSION ?= 14.44.17.14
XWIN_SDK_VERSION ?= 10.0.26100
WEBRTC_XWIN_DIR  := $(WEBRTC_PREBUILT)/xwin

.PHONY: webrtc-fetch webrtc-stage webrtc test-webrtc webrtc-verify webrtc-clean \
        webrtc-android-fetch webrtc-android-stage webrtc-android \
        win-webrtc-fetch win-webrtc-stage win-webrtc \
        webrtc-macos-fetch webrtc-macos-stage webrtc-macos

# ---- fetching ------------------------------------------------------------
# The tarballs through the Makefile's `fetch` (checked before they are kept),
# kept after unpacking so a checksum can be re-run against the bytes that
# were verified; every unpack checks again first.
$(WEBRTC_DL)/$(WEBRTC_LINUX_ASSET):
	$(call fetch,$(WEBRTC_BASE_URL)/$(WEBRTC_LINUX_ASSET),$(WEBRTC_LINUX_SHA256))
$(WEBRTC_DL)/$(WEBRTC_ANDROID_ASSET):
	$(call fetch,$(WEBRTC_BASE_URL)/$(WEBRTC_ANDROID_ASSET),$(WEBRTC_ANDROID_SHA256))
$(WEBRTC_DL)/$(WEBRTC_WINDOWS_ASSET):
	$(call fetch,$(WEBRTC_BASE_URL)/$(WEBRTC_WINDOWS_ASSET),$(WEBRTC_WINDOWS_SHA256))
$(WEBRTC_DL)/$(WEBRTC_MACOS_ASSET):
	$(call fetch,$(WEBRTC_BASE_URL)/$(WEBRTC_MACOS_ASSET),$(WEBRTC_MACOS_SHA256))
$(WEBRTC_DL)/$(WEBRTC_CLANG_PKG):
	$(call fetch,$(WEBRTC_CLANG_URL),$(WEBRTC_CLANG_SHA256))

#   $(call webrtc_check,SHA256,FILE)
webrtc_check = echo "$(1)  $(2)" | sha256sum -c -

# The archives keep everything under a top-level webrtc/; the layout webrtc/
# looks for starts at include/ and lib/. The touch: tar keeps the archive's
# dates, older than the tarball.
#   $(call webrtc_untar,SHA256,TARBALL,DIR,EXTRA_TAR_FLAGS)
define webrtc_untar
	@$(call webrtc_check,$(1),$(2))
	rm -rf $(3)
	mkdir -p $(3)
	tar xf $(2) -C $(3) --strip-components=1 $(4)
	@test -f $@ || { echo "tacky-media: $(notdir $(2)) has no $(@:$(3)/%=%): the package layout changed"; exit 1; }
	touch $@
endef

$(WEBRTC_LINUX_LIB): $(WEBRTC_DL)/$(WEBRTC_LINUX_ASSET)
	$(call webrtc_untar,$(WEBRTC_LINUX_SHA256),$<,$(WEBRTC_LINUX_DIR))
$(WEBRTC_ANDROID_LIB): $(WEBRTC_DL)/$(WEBRTC_ANDROID_ASSET)
	$(call webrtc_untar,$(WEBRTC_ANDROID_SHA256),$<,$(WEBRTC_ANDROID_DIR))
# Frameworks/WebRTC.xcframework is the same libwebrtc again for an Xcode app,
# 700 MB of it; webrtc/ links lib/libwebrtc.a as on every other platform.
$(WEBRTC_MACOS_LIB): $(WEBRTC_DL)/$(WEBRTC_MACOS_ASSET)
	$(call webrtc_untar,$(WEBRTC_MACOS_SHA256),$<,$(WEBRTC_MACOS_DIR),--exclude '*/Frameworks/*')
# A zip: its top-level webrtc/ is lifted by hand.
$(WEBRTC_WINDOWS_LIB): $(WEBRTC_DL)/$(WEBRTC_WINDOWS_ASSET)
	@$(call webrtc_check,$(WEBRTC_WINDOWS_SHA256),$<)
	rm -rf $(WEBRTC_WINDOWS_DIR)
	mkdir -p $(WEBRTC_WINDOWS_DIR)
	unzip -q $< -d $(WEBRTC_WINDOWS_DIR)
	if [ -d $(WEBRTC_WINDOWS_DIR)/webrtc ]; then mv $(WEBRTC_WINDOWS_DIR)/webrtc/* $(WEBRTC_WINDOWS_DIR)/ && rmdir $(WEBRTC_WINDOWS_DIR)/webrtc; fi
	@test -f $@ || { echo "tacky-media: $(WEBRTC_WINDOWS_ASSET) has no lib/webrtc.lib: the package layout changed"; exit 1; }
	touch $@

# Chromium's own storage, a package that unpacks into bin/ and lib/ as is.
$(WEBRTC_CLANG): $(WEBRTC_DL)/$(WEBRTC_CLANG_PKG)
	@$(call webrtc_check,$(WEBRTC_CLANG_SHA256),$<)
	rm -rf $(WEBRTC_CLANG_DIR)
	mkdir -p $(WEBRTC_CLANG_DIR)
	tar xJf $< -C $(WEBRTC_CLANG_DIR)
	touch $@

# The libc++ sources libwebrtc.a was built against, at the commits its own
# VERSIONS file names, so a new WEBRTC_RELEASE moves them with it. gitiles
# serves a tarball per commit and path; its bytes are generated per request
# and not stable, so there is no checksum: the commit is the pin, and the
# check is that the files webrtc/ needs came out. Every package carries the
# same VERSIONS; whichever is unpacked is read, else the host's own is
# fetched for it. Order-only: the trees live under the release's own
# directory, so a VERSIONS unpacked again later (an offline build over
# libtacky's vendor tarball, which carries these trees and not the unpacked
# archive) is no reason to fetch them again.
WEBRTC_VERSIONS := $(firstword $(wildcard $(WEBRTC_LINUX_DIR)/VERSIONS $(WEBRTC_ANDROID_DIR)/VERSIONS \
                     $(WEBRTC_MACOS_DIR)/VERSIONS) $(if $(filter Darwin,$(HOST_OS)),$(WEBRTC_MACOS_DIR),$(WEBRTC_LINUX_DIR))/VERSIONS)
$(WEBRTC_LINUX_DIR)/VERSIONS: $(WEBRTC_LINUX_LIB)
$(WEBRTC_ANDROID_DIR)/VERSIONS: $(WEBRTC_ANDROID_LIB)
$(WEBRTC_MACOS_DIR)/VERSIONS: $(WEBRTC_MACOS_LIB)

#   $(call webrtc_gitiles,URL_KEY,COMMIT_KEY,DIR,PATH_IN_REPO)
define webrtc_gitiles
	@if [ "$(OFFLINE)" = 1 ]; then echo "tacky-media: OFFLINE=1, but $@ is not there" >&2; exit 1; fi
	@set -eu; url=$$(sed -n 's/^$(1)=//p' $(WEBRTC_VERSIONS)); commit=$$(sed -n 's/^$(2)=//p' $(WEBRTC_VERSIONS)); \
	[ -n "$$url" ] && [ -n "$$commit" ] || { echo "tacky-media: no $(1)/$(2) in $(WEBRTC_VERSIONS)"; exit 1; }; \
	echo "$(3) <- $${url%.git} @ $$commit $(4)"; \
	rm -rf $(3); mkdir -p $(3); \
	curl -fsSL "$${url%.git}/+archive/$$commit$(4).tar.gz" | tar xz -C $(3); \
	test -e $@ || { echo "tacky-media: $@ did not come out of that archive"; exit 1; }
endef

$(WEBRTC_LIBCXX_DIR)/include/__config: | $(WEBRTC_VERSIONS)
	$(call webrtc_gitiles,WEBRTC_SRC_THIRD_PARTY_LIBCXX_SRC_URL,WEBRTC_SRC_THIRD_PARTY_LIBCXX_SRC_COMMIT,$(WEBRTC_LIBCXX_DIR))
$(WEBRTC_LIBCXXABI_DIR)/include/cxxabi.h: | $(WEBRTC_VERSIONS)
	$(call webrtc_gitiles,WEBRTC_SRC_THIRD_PARTY_LIBCXXABI_SRC_URL,WEBRTC_SRC_THIRD_PARTY_LIBCXXABI_SRC_COMMIT,$(WEBRTC_LIBCXXABI_DIR))
# Only buildtools' third_party/libc++ (the __config_site), URL-escaped.
$(WEBRTC_BTLIBCXX_DIR)/__config_site: | $(WEBRTC_VERSIONS)
	$(call webrtc_gitiles,WEBRTC_SRC_BUILDTOOLS_URL,WEBRTC_SRC_BUILDTOOLS_COMMIT,$(WEBRTC_BTLIBCXX_DIR),/third_party/libc%2B%2B)

WEBRTC_TOOLCHAIN := $(WEBRTC_CLANG) $(WEBRTC_LIBCXX_DIR)/include/__config \
                    $(WEBRTC_LIBCXXABI_DIR)/include/cxxabi.h $(WEBRTC_BTLIBCXX_DIR)/__config_site

##
## webrtc-fetch: the Linux x86_64 prebuilt libwebrtc (shiguredo webrtc-build
##   WEBRTC_RELEASE), Chromium's clang and the libc++ sources the archive was
##   built against, into WEBRTC_PREBUILT (1.4 GB unpacked); an existing one
##   is kept, its tarballs' sha256 checked again
webrtc-fetch: $(WEBRTC_LINUX_LIB) $(WEBRTC_TOOLCHAIN)
	@$(call webrtc_check,$(WEBRTC_LINUX_SHA256),$(WEBRTC_DL)/$(WEBRTC_LINUX_ASSET))
	@$(call webrtc_check,$(WEBRTC_CLANG_SHA256),$(WEBRTC_DL)/$(WEBRTC_CLANG_PKG))

# ---- staging -------------------------------------------------------------
# webrtc/CMakeLists.txt finds everything under its own third_party/ (gitignored
# by webrtc/.gitignore), so what was fetched is linked in under the names it
# looks for, rather than taught a variable per tree. Absolute links, which
# are /src/... when staged in the container and followed there.
#   $(call webrtc_link,TARGET,NAME)
webrtc_link = ln -sfn $(1) $(WEBRTC_SRC)/third_party/$(2)
define webrtc_stage_toolchain
	mkdir -p $(WEBRTC_SRC)/third_party
	$(call webrtc_link,$(WEBRTC_CLANG_DIR),clang)
	$(call webrtc_link,$(WEBRTC_LIBCXX_DIR),libcxx)
	$(call webrtc_link,$(WEBRTC_LIBCXXABI_DIR),libcxxabi)
	$(call webrtc_link,$(WEBRTC_BTLIBCXX_DIR),buildtools-libcxx)
endef

## webrtc-stage: link them into WEBRTC_SRC/third_party/{webrtc,clang,libcxx,
##   libcxxabi,buildtools-libcxx}
webrtc-stage: webrtc-fetch
	$(webrtc_stage_toolchain)
	$(call webrtc_link,$(WEBRTC_LINUX_DIR),webrtc)

# ---- building ------------------------------------------------------------
# Configured every time (seconds; the project globs its sources), then ninja.
# No build type: webrtc/'s flags are complete and Chromium's, not CMake's.
##
## webrtc: libtackymedia_webrtc.so, webrtc/ built with the pinned clang into
##   BUILD_DIR/webrtc (no soname: loaded by path), after webrtc-stage;
##   WEBRTC_CMAKE_FLAGS adds -D flags
webrtc: webrtc-stage
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_TREE) -G Ninja $(WEBRTC_CMAKE_FLAGS)
	$(NINJA) -C $(WEBRTC_TREE) -j $(JOBS)
	@test -f $(WEBRTC_TREE)/$(WEBRTC_LIBNAME).so || { \
	  echo "tacky-media: $(WEBRTC_TREE) built, but has no $(WEBRTC_LIBNAME).so"; exit 1; }
	@ls -l $(WEBRTC_TREE)/$(WEBRTC_LIBNAME).so

## test-webrtc: the ctest suite of BUILD_DIR/webrtc (the three C++ unit
##   tests), then the contract tests of BUILD_DIR/tacky_media against
##   libtackymedia_webrtc.so (test_contract_webrtc, test_tacky_media_shared_webrtc:
##   the root project's tests block, given the library by path), the same
##   programs test-tacky-media runs against the libdatachannel implementation
test-webrtc: webrtc lib
	LD_LIBRARY_PATH=$(WEBRTC_TREE)$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH)) \
	    $(CTEST) --test-dir $(WEBRTC_TREE) --output-on-failure -j $(JOBS)
	$(call tacky_media_configure,$(BUILD_DIR)/tacky_media,$(RTCMA_TREE),$(RTCMV_TREE),-DCMAKE_BUILD_TYPE=$(BUILD_TYPE) -DTACKY_MEDIA_WEBRTC_LIBRARY=$(WEBRTC_TREE)/$(WEBRTC_LIBNAME).so)
	$(CMAKE_ENV) $(NINJA) -C $(BUILD_DIR)/tacky_media -j $(JOBS)
	$(TEST_LDPATH) $(CTEST) --test-dir $(BUILD_DIR)/tacky_media -R _webrtc --output-on-failure -j $(JOBS)

## webrtc-verify: what libtackymedia_webrtc.so is: its exports (tacky_media_*
##   alone), what it needs (no libstdc++, no libc++), its glibc floor (no
##   higher than WEBRTC_GLIBC_MAX, by default the building machine's glibc)
# The floor is held to the glibc the library was built on, because a
# distribution can carry a newer symbol under its newer version name: EL9's
# 2.34 has _dl_find_object as GLIBC_2.35, and its libgcc_eh.a calls it, which
# is how a library built on Rocky 9 once asked for 2.35 and did not load on
# Rocky 9.3. A release lane names its own floor (libtacky's webrtc-el9: 2.34).
WEBRTC_GLIBC_MAX ?= $(shell getconf GNU_LIBC_VERSION 2>/dev/null | sed -n 's/^glibc //p')
webrtc-verify:
	@so=$(WEBRTC_TREE)/$(WEBRTC_LIBNAME).so; file -L $$so; \
	 echo "exported:"; nm -D --defined-only $$so | awk '{print "  " $$NF}' | sort; \
	 echo "needs:"; readelf -d $$so | sed -n 's/.*(NEEDED).*\[\(.*\)\]/  \1/p'; \
	 floor=$$(objdump -T $$so | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -Vu | tail -1); \
	 echo "glibc floor: GLIBC_$$floor$(if $(WEBRTC_GLIBC_MAX), (at most $(WEBRTC_GLIBC_MAX)))"; \
	 if [ -n "$(WEBRTC_GLIBC_MAX)" ] && [ "$$(printf '%s\n' "$$floor" "$(WEBRTC_GLIBC_MAX)" | sort -V | tail -1)" != "$(WEBRTC_GLIBC_MAX)" ]; then \
	   echo "tacky-media: needs glibc above $(WEBRTC_GLIBC_MAX):"; \
	   objdump -T $$so | awk '/GLIBC_[0-9]/ { v = $$0; sub(/.*GLIBC_/, "", v); sub(/[^0-9.].*/, "", v); print v, $$NF }' \
	     | while read v sym; do \
	       [ "$$(printf '%s\n' "$$v" "$(WEBRTC_GLIBC_MAX)" | sort -V | tail -1)" = "$(WEBRTC_GLIBC_MAX)" ] || echo "  $$sym (GLIBC_$$v)"; done; \
	   exit 1; \
	 fi; \
	 ! nm -D --defined-only $$so | awk '{print $$NF}' | grep -v '^tacky_media_' | grep . \
	   || { echo "tacky-media: exports beyond tacky_media_* (above)"; exit 1; }; \
	 ! readelf -d $$so | grep -q 'NEEDED.*lib\(std\)\{0,1\}c++' \
	   || { echo "tacky-media: links a C++ runtime; the archive's libc++ is meant to be the only one"; exit 1; }

## webrtc-clean: drop the webrtc build trees (not WEBRTC_PREBUILT)
webrtc-clean:
	rm -rf $(WEBRTC_TREE) $(WEBRTC_ANDROID_TREE) $(WEBRTC_WINDOWS_TREE) $(WEBRTC_MACOS_TREE)

# ---- Android arm64-v8a ---------------------------------------------------
# In the linux image with an NDK mounted (r29, the one libtacky's Android
# build uses: two NDKs' runtimes in one process are a trap that shows only at
# run time). No NDK toolchain file: webrtc/'s CMakeLists sets the target
# triple itself and takes the sysroot from WEBRTC_ANDROID_NDK. The stripped
# copy is what an apk ships: the Gradle plugin does not strip a jniLib staged
# as is, and libwebrtc's DWARF is most of the file (79 MB of it, 14 MB code);
# webrtc.jar is libwebrtc's Java half (org.webrtc's camera, audio and JNI
# classes the library calls back into), from the package unchanged.
##
## webrtc-android-fetch, webrtc-android-stage: the Android prebuilt (and
##   webrtc.jar), linked in as third_party/webrtc-android with the toolchain
webrtc-android-fetch: $(WEBRTC_ANDROID_LIB) $(WEBRTC_TOOLCHAIN)
	@$(call webrtc_check,$(WEBRTC_ANDROID_SHA256),$(WEBRTC_DL)/$(WEBRTC_ANDROID_ASSET))
webrtc-android-stage: webrtc-android-fetch
	$(webrtc_stage_toolchain)
	$(call webrtc_link,$(WEBRTC_ANDROID_DIR),webrtc-android)

## webrtc-android: libtackymedia_webrtc.so for arm64-v8a into
##   BUILD_DIR/webrtc-android, a stripped copy and webrtc.jar into its out/
##   (ANDROID_NDK=<ndk>, mounted with TACKY_MEDIA_RUN_ARGS)
webrtc-android: webrtc-android-stage
	@test -d "$(ANDROID_NDK)/toolchains/llvm/prebuilt/linux-x86_64/sysroot" || { \
	  echo "tacky-media: ANDROID_NDK=$(ANDROID_NDK) is not an NDK; no image here carries one:"; \
	  echo "  TACKY_MEDIA_RUN_ARGS='-v /opt/android-ndk-r29:/opt/android-ndk-r29:ro' \\"; \
	  echo "      make webrtc-android ANDROID_NDK=/opt/android-ndk-r29"; exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_ANDROID_TREE) -G Ninja \
	    -DWEBRTC_ANDROID_NDK=$(ANDROID_NDK) $(WEBRTC_CMAKE_FLAGS)
	$(NINJA) -C $(WEBRTC_ANDROID_TREE) -j $(JOBS)
	mkdir -p $(WEBRTC_ANDROID_TREE)/out
	$(WEBRTC_CLANG_DIR)/bin/llvm-strip --strip-debug -o $(WEBRTC_ANDROID_TREE)/out/$(WEBRTC_LIBNAME).so \
	    $(WEBRTC_ANDROID_TREE)/$(WEBRTC_LIBNAME).so
	cp -f $(WEBRTC_ANDROID_JAR) $(WEBRTC_ANDROID_TREE)/out/webrtc.jar
	@ls -l $(WEBRTC_ANDROID_TREE)/out

# ---- Windows x64 ---------------------------------------------------------
# In the windows image, beside win-lib: Chromium's clang as clang-cl with
# lld-link over the MSVC CRT and SDK from xwin, the runtime linked statically
# as in webrtc.lib. Not MinGW: MinGW's libstdc++ is not the STL the archive's
# std::string is. No toolchain file: webrtc/'s CMakeLists sets the system,
# the compilers and the /imsvc and /libpath flags from WEBRTC_WINDOWS_SDK.
# No libc++ sources either: the MSVC STL is the archive's.
##
## win-webrtc-fetch, win-webrtc-stage: the Windows prebuilt, the clang, and
##   the MSVC CRT and Windows SDK (xwin splat, Microsoft's licence accepted),
##   linked in as third_party/{webrtc-windows,xwin,clang} (windows image)
win-webrtc-fetch: $(WEBRTC_WINDOWS_LIB) $(WEBRTC_CLANG)
	@$(call webrtc_check,$(WEBRTC_WINDOWS_SHA256),$(WEBRTC_DL)/$(WEBRTC_WINDOWS_ASSET))
	@if [ -d $(WEBRTC_XWIN_DIR)/crt/lib/x86_64 ] && [ -d $(WEBRTC_XWIN_DIR)/sdk/lib/um/x86_64 ]; then \
	  echo "xwin: $(WEBRTC_XWIN_DIR) present"; \
	else \
	  set -x; $(XWIN) --accept-license --arch x86_64 --cache-dir $(WEBRTC_PREBUILT)/xwin-cache \
	    --crt-version $(XWIN_CRT_VERSION) --sdk-version $(XWIN_SDK_VERSION) \
	    splat --output $(WEBRTC_XWIN_DIR); \
	fi
win-webrtc-stage: win-webrtc-fetch
	mkdir -p $(WEBRTC_SRC)/third_party
	$(call webrtc_link,$(WEBRTC_CLANG_DIR),clang)
	$(call webrtc_link,$(WEBRTC_WINDOWS_DIR),webrtc-windows)
	$(call webrtc_link,$(WEBRTC_XWIN_DIR),xwin)

## win-webrtc: libtackymedia_webrtc.dll (clang-cl, /MT) into
##   WIN_BUILD_DIR/webrtc, after win-webrtc-stage (windows image)
win-webrtc: win-webrtc-stage
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_WINDOWS_TREE) -G Ninja \
	    -DWEBRTC_WINDOWS_SDK=$(WEBRTC_XWIN_DIR) $(WEBRTC_CMAKE_FLAGS)
	$(NINJA) -C $(WEBRTC_WINDOWS_TREE) -j $(JOBS)
	@ls -l $(WEBRTC_WINDOWS_TREE)/$(WEBRTC_LIBNAME).dll

# ---- macOS arm64 ---------------------------------------------------------
# On the Mac itself (Makefile: a Darwin host runs everything there): the
# camera is Objective-C++ against AVFoundation and wants the SDK the command
# line tools install; Chromium's clang (the Mac_arm64 package) still compiles.
##
## webrtc-macos-fetch, webrtc-macos-stage: the macOS prebuilt and the toolchain,
##   linked in as third_party/webrtc-macos (on a Mac)
webrtc-macos-fetch: $(WEBRTC_MACOS_LIB) $(WEBRTC_TOOLCHAIN)
	@$(call webrtc_check,$(WEBRTC_MACOS_SHA256),$(WEBRTC_DL)/$(WEBRTC_MACOS_ASSET))
webrtc-macos-stage: webrtc-macos-fetch
	$(webrtc_stage_toolchain)
	$(call webrtc_link,$(WEBRTC_MACOS_DIR),webrtc-macos)

## webrtc-macos: libtackymedia_webrtc.dylib into BUILD_DIR/webrtc-macos (on a Mac)
webrtc-macos: webrtc-macos-stage
	@xcrun --show-sdk-path >/dev/null 2>&1 || { \
	  echo "tacky-media: no macOS SDK (xcrun --show-sdk-path failed): xcode-select --install"; exit 1; }
	$(CMAKE) -S $(WEBRTC_SRC) -B $(WEBRTC_MACOS_TREE) -G Ninja -DWEBRTC_MACOS=ON $(WEBRTC_CMAKE_FLAGS)
	$(NINJA) -C $(WEBRTC_MACOS_TREE) -j $(JOBS)
	@ls -l $(WEBRTC_MACOS_TREE)/$(WEBRTC_LIBNAME).dylib
