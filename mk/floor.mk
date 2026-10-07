# mk/floor.mk -- the floor under libtacky.a, buildable from this clone.
#
# Everything the archive merges that is not a Tcl script: the crypto library
# (LibreSSL, from a pinned tarball), tacky-crypto (the Rust crate that is
# replacing it), the sqlite3 Tcl package (SQLCipher, from a pinned tarball,
# over tacky-crypto), the Rust FFI archive (the keyring and session crates),
# the OMEMO ratchet's archive (tacky-omemo), the one native media backend
# MEDIA_BACKEND names (tacky-media's libtackymedia_webrtc or
# libtackymedia, under the one binding ext/tackymedia), and the shared Tcl 9
# extensions in _build/ext/ that the test suites load into the machine's own
# tclsh. Plus those suites.
#
# libtacky's own Makefile includes this file, with TACKY_DIR=. -- a clone of
# this repository builds dist/libtacky.a with `make` and runs `make test`
# (README.md, "From this clone"). Every path here is relative to TACKY_DIR,
# and every build tree is a `?=` a caller may move (the containers put them
# all under build-<profile>/).
#
# The floor is in parts, reached only through this file, which defines what
# every part shares before including them in dependency order: mk/rust.mk
# (the four Rust crates), mk/ext.mk (the Tcl 9 extensions in _build/ext/),
# mk/media.mk (the media backend and LibreSSL) and mk/tests.mk (Tacky's own
# suites and the coverage goals), then mk/docs.mk (the generated
# documentation). Nothing includes a part directly.
#
# Two crypto libraries while the one replaces the other (the user's plan of
# 2026-10-07: LibreSSL leaves the tree). tacky-crypto (
# Rust over the RustCrypto crates, a C ABI) is what the tackycrypto package
# (ext/tackycrypto), the sqlite3 package's SQLCipher
# (tacky-crypto/sqlcipher/sqlcipher_tacky.c) and the OMEMO ratchet (tacky-omemo)
# run on since then. LibreSSL, built here for every build alike since no
# distribution we build on packages it, is left to tacky-media's
# libdatachannel, built against it for DTLS-SRTP (TACKY_MEDIA_MAKE hands it
# the prefix). The
# XMPP stream's TLS is rustls inside
# tacky-core's stream core. OpenSSL left on 2026-09-19 (ROBOTS.md 10.41), and
# the builtin transfer backend's client (lib/http, Tcl) runs its https
# over tackytls, the same rustls.
# Nothing here needs mbedtls.

TACKY_DIR     ?= .

# MEDIA_BACKEND: the one native media backend this build carries, never two
# (lib/taco/modules/media.tcl: one per build, no fallback between them):
#
#   webrtc   libwebrtc: tacky-media's libtackymedia_webrtc.so (its
#            webrtc.mk: tacky_media.h over a pinned prebuilt libwebrtc) in
#            dist/ beside the archive, loaded by path rather than linked
#            (`make webrtc`), under the binding ext/tackymedia built with no
#            implementation linked in, which libtacky.a merges. The default,
#            and what every build that bundles libwebrtc uses: Android, iOS
#            and Windows are webrtc-only (platforms/*.mk), the desktop
#            packages ship the library.
#   datachannel  tacky-media's in-process stack, for a build without
#            libwebrtc (optional): its `make install` puts libtackymedia
#            (tacky_media.h's library, over libdatachannel, rtc-ma and rtc-mv)
#            and the libdatachannel it links into TACKY_MEDIA_BUILD/stage,
#            built against this tree's LibreSSL (TACKY_MEDIA_MAKE below), and
#            the binding is linked against it into EXT_DIR/tackymedia with
#            both libraries beside it; its `make test` runs behind
#            test-media. Not merged into libtacky.a: a bundled host on
#            datachannel loads the shared extension.
#   none     neither: calls run on the host's or the page's stack (the host
#            and remote backends), or nowhere.
#
# MEDIA_BACKENDS, the list this replaced on 2026-10-05, is read once more for
# one release: a single `datachannel` is datachannel (with a warning), a single
# `webrtc` is webrtc; naming two, or anything else, is an error. The
# datachannel backend's earlier values of MEDIA_BACKEND itself
# (MEDIA_BACKEND_OLD: its first name, before the repository was renamed, and
# `another-rtc`, its name until 2026-10-07) are read as datachannel the same
# way, for one release.
comma         := ,
MEDIA_BACKEND ?= webrtc
ifneq ($(origin MEDIA_BACKENDS),undefined)
MEDIA_BACKENDS_LIST := $(sort $(subst $(comma), ,$(MEDIA_BACKENDS)))
ifneq ($(words $(MEDIA_BACKENDS_LIST)),1)
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) names $(words $(MEDIA_BACKENDS_LIST)) backends: a build carries one native media backend since 2026-10-05, never both -- say MEDIA_BACKEND=webrtc, datachannel or none (MEDIA_BACKENDS is gone))
endif
ifeq ($(MEDIA_BACKENDS_LIST),datachannel)
$(warning MEDIA_BACKENDS=datachannel is MEDIA_BACKEND=datachannel since 2026-10-05; read so for this release)
override MEDIA_BACKEND := datachannel
else ifeq ($(MEDIA_BACKENDS_LIST),webrtc)
$(warning MEDIA_BACKENDS=webrtc is MEDIA_BACKEND=webrtc since 2026-10-05; read so for this release)
override MEDIA_BACKEND := webrtc
else
$(error MEDIA_BACKENDS=$(MEDIA_BACKENDS) is not a backend: MEDIA_BACKENDS is gone since 2026-10-05, say MEDIA_BACKEND=webrtc, datachannel or none)
endif
endif
MEDIA_BACKEND_OLD := fartc another-rtc
ifeq ($(words $(MEDIA_BACKEND)),1)
ifneq ($(filter $(MEDIA_BACKEND_OLD),$(MEDIA_BACKEND)),)
$(warning MEDIA_BACKEND=$(MEDIA_BACKEND) is MEDIA_BACKEND=datachannel; read so for this release)
override MEDIA_BACKEND := datachannel
endif
endif
ifneq ($(words $(MEDIA_BACKEND)),1)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND): one backend, never both -- webrtc, datachannel or none)
endif
ifeq ($(filter webrtc datachannel none,$(MEDIA_BACKEND)),)
$(error MEDIA_BACKEND=$(MEDIA_BACKEND) is not a media backend: webrtc, datachannel or none)
endif
MEDIA_DATACHANNEL := $(filter datachannel,$(MEDIA_BACKEND))
MEDIA_WEBRTC  := $(filter webrtc,$(MEDIA_BACKEND))

# Every build tree below is overridable, and that is what lets a containerised
# build run over this same checkout without meeting a host-native build in it:
# CMake refuses a cache whose source directory differs from the one it was
# created in, and objects of two glibcs must not mix. docker/in-image-linux.sh
# points all of them into build-linux/. What stays shared, because neither
# mk/tcl.mk nor the Makefile can place it elsewhere, is
# {libtacky.a,dist/,_build/ext/}; a container run therefore replaces those, and
# the next host build remakes them.
CARGO         ?= cargo
CMAKE         ?= cmake
NINJA         ?= ninja
CTEST         ?= ctest
BUILD_TYPE    ?= Release
JOBS          ?= $(shell nproc 2>/dev/null || echo 4)  # every thread, for every build and test (the user, 2026-10-07; every thread but one until then)

# The machine's Tcl 9, for the shared extensions and the suites (the archive's
# interpreter is the one mk/tcl.mk builds, and is not this). The build
# images state theirs in the environment (docker/linux.Dockerfile:
# ANOTHER_IM_TCLSH9 and the two beside it), so a plain `make` there finds
# Debian's 9.0, which is also the default: the one interpreter (ROBOTS.md §2.2).
TCLSH9        ?= $(if $(ANOTHER_IM_TCLSH9),$(ANOTHER_IM_TCLSH9),tclsh9.0)
TCL9_INCLUDE  ?= $(if $(ANOTHER_IM_TCL9_INCLUDE),$(ANOTHER_IM_TCL9_INCLUDE),/usr/include/tcl9.0)
TCL9_STUB     ?= $(if $(ANOTHER_IM_TCL9_STUB),$(ANOTHER_IM_TCL9_STUB),/usr/lib/x86_64-linux-gnu/libtclstub9.0.a)

# Our own native C is built hardened; coverage swaps HARDEN_O2 for -O0, which
# _FORTIFY_SOURCE refuses.
HARDEN_O2     := -O2 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=2 -fstack-protector-strong

# Every tarball this file downloads, one way (the 2026-09-29 review, M2 and
# H2): curl -f, so an HTTP error page is a failure and not a file; into
# <target>.part, checked, and only then moved to the name the unpack rules
# look for, so a download that fails its checksum never becomes a tarball the
# next run builds. TCL_OFFLINE=1 -- mk/tcl.mk's switch, which the Flatpak
# manifests set -- turns a missing tarball into a named error rather than a
# curl failure inside a sandbox with no network: the staging
# (tools/flatpak-sources.py in the superproject) missed a pin.
#   $(call fetch,URL,SHA256)
define fetch
	@if [ "$(TCL_OFFLINE)" = 1 ]; then \
	    echo "mk/floor.mk: TCL_OFFLINE=1, but $@ is not there: the offline build's sources lack it" >&2; exit 1; fi
	mkdir -p $(@D)
	rm -f $@.part
	curl -fsSL -o $@.part $(1)
	echo "$(2)  $@.part" | sha256sum -c --quiet - || { rm -f $@.part; exit 1; }
	mv $@.part $@
endef

# A suite's skip: `skip: <why>` and success, or with REQUIRE=1 a failure
# (the 2026-09-29 review, M1: two gate suites skipped and counted as passes).
#   $(call skip,<why>)   in a recipe's shell, as its last word on the line
REQUIRE ?=
skip = { if [ "$(REQUIRE)" = 1 ]; then echo "FAIL (REQUIRE=1): $(1)" >&2; exit 1; fi; echo "skip: $(1)"; exit 0; }

# `make -f mk/floor.mk` alone builds the floor, as deps.mk did when its
# first rule was `floor`; the parts' rules come first now, so it is said
# here (the Makefile names its own default after including this file).
.DEFAULT_GOAL := floor

# The parts, in dependency order: each uses variables the ones before it
# define (mk/ext.mk's EXT_DIR holds mk/media.mk's tackymedia binding; every
# part but mk/docs.mk needs mk/rust.mk's crate directories and archives).
# They are found beside this file rather than under TACKY_DIR, so a make
# that points TACKY_DIR at another tree (test_build.sh's checkout that has
# none) still reads the whole floor, as it read the one deps.mk.
MK_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
include $(MK_DIR)rust.mk
include $(MK_DIR)ext.mk
include $(MK_DIR)media.mk
include $(MK_DIR)tests.mk
include $(MK_DIR)docs.mk

.PHONY: floor floor-test floor-clean floor-distclean

## floor: everything under the archive that a machine's own Tcl can load --
##   the crates, the media backend MEDIA_BACKEND names, the
##   shared extensions in _build/ext/, and the load check. What this repository's `make`
##   builds before the archive itself.
floor: rust tacky-crypto media sqlite3 tackykeyring tackycore tackycrypto tackyomemo another-tacky

# ---------------------------------------------------------------------------
# The suites. Every one runs in-process and needs no network (ROBOTS.md §8);
# the media suites run on each implementation's stand-in devices (rtc-ma's
# null backend and rtc-mv's test camera; libwebrtc's dummy audio module and
# its synthetic camera), so a container without a sound card or a camera
# runs them all.

## floor-test: every suite of the floor and of Tacky itself (what `make test`
##   in this repository runs; build.mk's `test` adds the superproject's own)
##   REQUIRE=1 (the gate sets it): a suite whose prerequisite is missing
##   fails instead of printing `skip:` and passing -- test-media-webrtc
##   without WEBRTC_SO (MEDIA_BACKEND=webrtc), test-tk-example without wish9.0 or
##   xvfb-run, test-tclemnotify without emcc, node or the Tcl tarball,
##   test-lib without dist/libtacky.a.
floor-test: test-rust test-sqlite3 test-libressl test-tackykeyring test-tackycore test-tackycrypto \
            test-tackyomemo test-tclemnotify test-tclemnotify-native \
            $(if $(MEDIA_DATACHANNEL),test-media) \
            $(if $(MEDIA_WEBRTC),test-media-webrtc) \
            test-tacky test-tackyd-json test-lib test-tk-example check-api check-headers check-native-neutral \
            test-build

## floor-clean: remove what the floor builds, keep what it fetched
##   The one shared Cargo target tree (CARGO_TARGET_DIR: no crate here has a
##   tree of its own), the tacky-media build tree, every extension in
##   _build/ext/, libtacky.a and dist/ (the engine with it), the LibreSSL
##   build, the SQLCipher tree and objects, and the zipfs image. Kept: mk/tcl.mk's
##   Tcl toolchain and its downloaded sources under _build/{local,deps} (a long
##   rebuild), the LibreSSL and SQLCipher tarballs, the Go build cache, and the
##   pinned third_party/ clones. `floor-distclean` drops those too.
floor-clean:
	rm -rf $(CARGO_TARGET_DIR)
	rm -rf $(TACKY_MEDIA_BUILD)
	@# Every extension directory, not only today's names: one a removed
	@# extension left behind stays on the suites' auto_path otherwise
	@# (tests/run.tcl globs _build/ext/*). Nothing there is source.
	rm -rf $(wildcard $(EXT_DIR)/*/)
	rm -rf $(TACKY_DIR)/dist $(TACKY_DIR)/libtacky.a $(TACKY_DIR)/libtacky.a.debug \
	       $(TACKY_DIR)/tacky $(TACKY_DIR)/tacky.debug $(TACKY_DIR)/tackyd-json $(TACKY_DIR)/tackyd-json.debug
	rm -rf $(TACKY_DIR)/_build/scripts.o $(TACKY_DIR)/_build/scripts.zip $(TACKY_DIR)/_build/shim.o \
	       $(TACKY_DIR)/_build/ext-static $(TACKY_DIR)/_build/tackyd.o
	rm -rf $(LIBRESSL_SRC) $(LIBRESSL_BUILD)/build $(LIBRESSL_PREFIX)
	rm -rf $(SQLCIPHER_SRC) $(SQLITE3_TCL9_OBJ)
	rm -f .tacky-load.tcl .rtc-load.tcl $(TACKY_DIR)/tests/.run-one.tcl

## floor-distclean: floor-clean, then also the rebuilt-from-source dependencies
##   mk/tcl.mk's whole _build (its Tcl 9.0 toolchain, the downloaded
##   Tcl/tcllib sources, the LibreSSL tarball and the Go cache). The next
##   build downloads and compiles all of it again.
floor-distclean: floor-clean
	rm -rf $(TACKY_DIR)/_build
