# libtacky -- the Tcl client library, bundled by tcl.mk into libtacky.a.
#
# The hosts link that archive -- the anotherim-js Tauri shells, anotherim-swift
# and this repository's daemon dist/tackyd-json: it holds a static Tcl
# interpreter, every Tcl extension, and this script tree as an embedded zipfs
# image. `embed/tacky.c` is the shim that mounts the image and exposes the
# three-function C ABI of embed/tacky.h.

# ---------------------------------------------------------------------------
# Where make runs. Every target runs in this repository's build image, through
# docker/run.sh (the user, 2026-10-05: "In Makefile, please run *all* through
# the docker ... also do the same for libtacky"): `make <goals>` on the host
# starts the container and runs the same goals with the same command-line
# variables there -- the Linux ones through docker/in-image.sh, so their
# build trees are the gate's under _build/linux, the Windows slice's in the
# windows image. `release` comes last and in the EL9 image, for its old glibc
# (release.mk), its browser backend first in the linux one.
#
# Never from inside a container or a make: a client's build image calling
# this make (anotherim-js's `make libtacky`, its android image's slices) is
# already where it should be, and so is every sub-make. Not wrapped a
# second time: docker-windows, whose recipe already is the windows image's
# launch with all its work in there (the build image has no engine to start
# it from), and the integration runs, which launch their server's container
# and run the suites in the build image (tests/servers/in_image.sh). Really
# on the host: help, subtree-push and subtree-dry-run (git runs on the
# host; a worktree's .git is outside the container's /src), the iOS and macOS
# slices (Xcode only runs on a Mac; a container engine there runs Linux) and
# the android ones (a client's android image builds them, with its NDK),
# webrtc-macos and webrtc-android among them.
# HOST=1 runs everything here, for a machine set up to build without
# containers; on macOS it is the default, since a Mac has no build image (a
# container engine there runs Linux) and builds everything here.
ifeq ($(shell uname -s),Darwin)
HOST          ?= 1
endif
IN_CONTAINER  := $(or $(LIBTACKY_IN_CONTAINER),$(ANOTHERIM_IN_CONTAINER),$(wildcard /.dockerenv),$(wildcard /run/.containerenv))
HOST_GOALS    := help subtree-push subtree-dry-run docker-windows test-tacky-prosody test-tacky-ejabberd \
                 test-tacky-mongooseim test-tacky-openfire test-tacky-rigs gate \
                 test-integration host-swift ios-ext-libs ios-lib \
                 android-ext-libs android-lib webrtc-android webrtc-macos
WINDOWS_GOALS := win-ext-libs win-lib win-tackyd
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
	$(if $(filter-out release,$(GOALS)),@docker/run.sh docker/in-image.sh $(filter-out release,$(GOALS)) $(DELEGATE_VARS))
	$(if $(filter release,$(GOALS)),$(if $(filter 0,$(WASM)),,@docker/run.sh docker/in-image.sh release-wasm $(DELEGATE_VARS)))
	$(if $(filter release,$(GOALS)),@docker/run.sh el9 docker/in-image.sh release $(DELEGATE_VARS) WASM=$(or $(WASM),1) WASM_BUILT=1)
endif

else

LIB_NAME     := tacky
LIB_SHIM_SRC := embed/tacky.c

# Only the script tree goes into the image: embed/tacky.c boots the backend
# through tacky/core/wire.tcl. `tests/` is a development artefact, and so is
# tests/driver, the in-process driver the suites and the Tk example run
# from a checkout; the shared extensions are built under _build/ext/,
# outside SOURCES.
SOURCES      := tacky
APP_EXCLUDE  := tests dist

# What the interpreter carries besides Tcl itself (tcl.mk): the tcllib
# modules below (tclwuffs left on 2026-09-29, the user's ruling: Tacky
# decodes no images, thumbnails are the hosts'). Everything else in the
# archive is ours and is merged below: the extensions in ext/, the sqlite3
# package (SQLCipher, since 2026-09-29; its suites in ext/core/tests) and crypto
# (ext/crypto), both over tacky-crypto, omemo over the tacky-omemo
# crate, olm over the tacky-olm crate, otr over tacky-otr, mtproto over
# tacky-mtproto, and the Rust core; on a webrtc build the media binding
# ext/media with no implementation linked in, which opens
# libtackymedia_webrtc.so beside the archive by path (below). No media
# library itself: both are tacky-media's (deps.mk, MEDIA_BACKEND). No
# XML parser:
# tacky-core's stream core parses and writes the stream, and the carried elements go
# through tacky::core::xml (the package tacky::core, ext/core);
# tests/client/xmlpeer.tcl, which plays the *server*, runs against the
# checkout with the system tdom.
#
# Transitive deps are not resolved automatically, so every tcllib module backend
# requires has to be listed.
TCLLIB_INCLUDE := snit base64 control sha1 md5 uuid

# The floor: LibreSSL, tacky-crypto, the Rust FFI and ratchet archives, the media
# backend MEDIA_BACKEND names and the shared Tcl 9 extensions, with their
# suites. deps.mk builds
# all of it from this clone (README.md); the superproject's build.mk includes
# the same file with TACKY_DIR=another-tacky and hands this Makefile its build
# trees, so nothing is written twice. Included first: the archive rules below
# name its outputs.
TACKY_DIR ?= .
# deps.mk's grouped targets (&:) are GNU make 4.3's. 3.81, macOS's
# /usr/bin/make, reads them as a target named & and fails much later on a
# missing Tcl tree, so say it here.
ifeq ($(filter grouped-target,$(.FEATURES)),)
$(error GNU make 4.3 or later is needed (grouped targets); this is $(MAKE_VERSION). On macOS: brew install make, then gmake or $$(brew --prefix make)/libexec/gnubin first on PATH)
endif
include $(TACKY_DIR)/deps.mk

# What the build carries (deps.mk's MEDIA_BACKEND and WITH_* knobs), said
# once at the start of `make all`, as `make config` says it alone.
ifeq ($(MAKELEVEL),0)
ifneq ($(filter all,$(GOALS)),)
$(config-info)
endif
endif

# The native backends' Tcl half -- the adapter over the binding
# tacky::media::rtc, one file for webrtc and datachannel -- goes into an image
# only when the build carries one of them (MEDIA_BACKEND): a build with none
# has nothing of it. backend requires the adapter only when a native backend is
# asked for (tacky/xmpp/calls/media.tcl, its loaders), and the index
# registers the file only when it is there.
APP_EXCLUDE += $(if $(MEDIA_DATACHANNEL)$(MEDIA_WEBRTC),,media_native.tcl)

# The top-level make runs its own recipes in parallel too, JOBS at a time
# (deps.mk: every thread but one), unless the caller named -j itself. Before
# 2026-10-02 only the sub-builds were parallel (ninja, Tcl's make -j, ctest)
# and this file's own C objects -- the ext/ extensions, embed/,
# the coverage copies -- compiled one cc1 at a time (the user: "why cc1 is
# in single thread?"). GNU make 4.4 honours -j added here.
ifeq ($(filter -j%,$(MAKEFLAGS)),)
MAKEFLAGS += -j$(JOBS)
endif

# `make install PREFIX=/usr` (release.mk): PREFIX is also tcl.mk's name for
# the Tcl it builds under BUILDDIR, which a command-line value would move to
# /usr. A PREFIX given on the command line is the install's, INSTALL_PREFIX,
# and is kept from tcl.mk and from every make below this one.
# DESTDIR likewise: the sub-builds' own `make install` steps (LibreSSL's,
# the media stage's) read it, and would install their trees under it.
ifeq ($(origin PREFIX),command line)
INSTALL_PREFIX := $(PREFIX)
override PREFIX = $(BUILDDIR)/local
MAKEOVERRIDES := $(filter-out PREFIX=%,$(MAKEOVERRIDES)) INSTALL_PREFIX=$(INSTALL_PREFIX)
endif
ifneq ($(filter command line environment,$(origin DESTDIR)),)
INSTALL_DESTDIR := $(DESTDIR)
override DESTDIR :=
unexport DESTDIR
MAKEOVERRIDES := $(filter-out DESTDIR=%,$(MAKEOVERRIDES)) INSTALL_DESTDIR=$(INSTALL_DESTDIR)
endif

# The interpreter, the image and the archive merge (tcl.mk, this tree's own
# since 2026-09-29; another-zippy before). It defines BUILDDIR, PREFIX,
# DEPSDIR, TCLSH, the `lib` target and $(tclimage).
include $(TACKY_DIR)/tcl.mk

# tcl.mk has no default goal; this repository's is the archive and the
# shared extensions (README.md, "From this clone").
.DEFAULT_GOAL := all

# ---------------------------------------------------------------------------
# Our own Tcl extensions, bundled as static packages (embed/extensions.h).
#
# EXTRA_LIBS reaches tcl.mk's `lib` rule (its link list is recursively
# expanded, so filling the variable here, after the include, is in time). Each
# extension is compiled against the Tcl tcl.mk just built (its headers are in
# $(PREFIX)/include, not the machine's Tcl 9), archived, and merged together with
# what it links: the Rust staticlibs (the core with keyring and stream core;
# tacky-crypto's, what crypto and SQLCipher's provider call; the OMEMO
# ratchet with its own tacky-crypto; Olm and Megolm, tacky-olm over
# vodozemac; OTR and MTProto, tacky-otr and tacky-mtproto, each with its own
# tacky-crypto), the sqlite3 package (SQLCipher), and the
# static LibreSSL deps.mk builds (`libressl`; SYSLIB_DIR names its lib/) -- a
# host links only dl, z, m, rt and pthread beside the archive. There is no libzstd.a
# any more: it rode along only because Debian's libcrypto.a was built with
# zstd certificate compression, and LibreSSL has none.
# embed/extensions.h lists them, and embed/tacky.c calls each one's _Init on
# every backend interpreter.
#
# Where each piece is comes from deps.mk (its CARGO_TARGET_DIR, CARGO_PROFILE
# and LIBRESSL_BUILD, all `?=`), so a caller
# moves a build tree once and both the rules that build it and the archive
# that merges it follow. The names below stay overridable for a caller with
# an archive built elsewhere.
RUST_FFI_A   ?= $(RUST_TARGET)/libtacky_core.a
CRYPTO_A     ?= $(TACKY_CRYPTO_A)
TACKY_OMEMO_LIB_A ?= $(TACKY_OMEMO_A)
TACKY_OLM_LIB_A ?= $(TACKY_OLM_A)
TACKY_OPENPGP_LIB_A ?= $(TACKY_OPENPGP_A)
TACKY_OTR_LIB_A ?= $(TACKY_OTR_A)
TACKY_MTPROTO_LIB_A ?= $(TACKY_MTPROTO_A)
TACKY_LIVEKIT_LIB_A ?= $(TACKY_LIVEKIT_A)
SYSLIB_DIR   ?= $(LIBRESSL_PREFIX)/lib

EXT_STATIC_DIR := $(BUILDDIR)/ext-static
EXT_CFLAGS     := $(TCL_CFLAGS) -DUSE_TCL_STUBS -O2 -fPIC \
                  -fvisibility=hidden -Wall -Wextra

# sqlite3: the SQLCipher amalgamation, its tclsqlite.c and our tacky-crypto
# provider (deps.mk: SQLCIPHER_AMALG, SQLITE3_PROVIDER, SQLCIPHER_CFLAGS), the
# same three objects the shared _build/ext/sqlite3/sqlite3.so is made of, as an
# archive; tacky-crypto is merged below. -Wall -Wextra are left off
# the two SQLite files (not ours to make warning-free), on for the provider.
SQLITE3_STATIC_CFLAGS := $(filter-out -Wall -Wextra,$(EXT_CFLAGS)) -I$(SQLCIPHER_SRC) \
                         -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS)
$(EXT_STATIC_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_STATIC_CFLAGS) -Wall -Wextra -c -o $(@D)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_tacky.o

# The amalgamation's code generation wants a tclsh (deps.mk's
# SQLCIPHER_TCLSH). A machine with no Tcl 9 of its own -- a Flatpak SDK, where
# the manifests build libtacky offline -- gets the one tcl.mk builds, which
# is then a prerequisite (the 2026-09-29 review, H2: the rule named the
# machine's tclsh9.0 unconditionally, and a Flatpak build could not finish).
ifeq ($(shell command -v $(TCLSH9) 2>/dev/null),)
SQLCIPHER_TCLSH := $(abspath $(TCLSH))
$(SQLCIPHER_AMALG): $(TCLSH)
endif

# core: the binding of tacky-core, the package tacky::core (the core's
# commands, the XML boundary, JSON, the keyring and the profile lock, the net
# connect and the TLS channel) over the same Rust archive.
$(EXT_STATIC_DIR)/libtackycore.a: $(TACKYCORE_SRCS) $(TACKYCORE_HDRS) $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackycore.o $(EXT_SRC)/core/core.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackyxml.o $(EXT_SRC)/core/xml.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackyjson.o $(EXT_SRC)/core/json.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackykeyring.o $(EXT_SRC)/core/keyring.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackynet.o $(EXT_SRC)/core/net.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackytls.o $(EXT_SRC)/core/tls.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/tackyws.o $(EXT_SRC)/core/ws.c
	$(CC) $(EXT_CFLAGS) -c -o $(@D)/view.o $(EXT_SRC)/core/view.c
	rm -f $@ && $(AR) rcs $@ $(@D)/tackycore.o $(@D)/tackyxml.o $(@D)/tackyjson.o $(@D)/tackykeyring.o \
	    $(@D)/tackynet.o $(@D)/tackytls.o $(@D)/tackyws.o $(@D)/view.o

# omemo: the ratchet's commands (tacky::omemo::ratchet), over the crate's own
# archive, merged below beside the core's.
$(EXT_STATIC_DIR)/libtackyomemo.a: $(EXT_SRC)/omemo/omemo.c $(TACKY_OMEMO_DIR)/include/tacky_omemo.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyomemo.o

# olm: Olm and Megolm (tacky::olm), over tacky-olm's own archive, merged below
# beside the ratchet's.
$(EXT_STATIC_DIR)/libtackyolm.a: $(EXT_SRC)/olm/olm.c $(TACKY_OLM_DIR)/include/tacky_olm.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_OLM_DIR)/include -c -o $(@D)/tackyolm.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyolm.o

$(EXT_STATIC_DIR)/libtackyopenpgp.a: $(EXT_SRC)/openpgp/openpgp.c $(TACKY_OPENPGP_DIR)/include/tacky_openpgp.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_OPENPGP_DIR)/include -c -o $(@D)/tackyopenpgp.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyopenpgp.o

# otr and mtproto: OTR's and MTProto's commands (tacky::otr, tacky::mtproto),
# over their crates' own archives, merged below.
$(EXT_STATIC_DIR)/libtackyotr.a: $(EXT_SRC)/otr/otr.c $(TACKY_OTR_DIR)/include/tacky_otr.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_OTR_DIR)/include -c -o $(@D)/tackyotr.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackyotr.o

$(EXT_STATIC_DIR)/libtackymtproto.a: $(EXT_SRC)/mtproto/mtproto.c $(TACKY_MTPROTO_DIR)/include/tacky_mtproto.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_MTPROTO_DIR)/include -c -o $(@D)/tackymtproto.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackymtproto.o

# livekit: the LiveKit client (tacky::livekit, and tacky::matrixrtc over it
# for the MatrixRTC module), over tacky-livekit's own archive, merged below
# beside Olm's. MatrixRTC has no binding or crate of its own (PROTOCOLS
# names it; its TACKY_MATRIXRTC_LIB_A is empty).
$(EXT_STATIC_DIR)/libtackylivekit.a: $(EXT_SRC)/livekit/livekit.c $(TACKY_LIVEKIT_DIR)/include/tacky_livekit.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_LIVEKIT_DIR)/include -c -o $(@D)/tackylivekit.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackylivekit.o

$(EXT_STATIC_DIR)/libtackycrypto.a: $(EXT_SRC)/crypto/crypto.c $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $(@D)/tackycrypto.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackycrypto.o

# A protocol's binding and crate only when the build carries it (deps.mk's
# WITH_* knobs: PROTO_EXTS); the shim then calls only their Inits
# (PROTO_EMBED_CFLAGS, embed/extensions.h). The LiveKit client's binding
# joins the list as libtackylivekit.a once its crate is in the tree
# (PROTO_LIVEKIT); MatrixRTC is in no PROTO_EXTS (its package is that one's).
EXT_STATIC_LIBS := $(EXT_STATIC_DIR)/libsqlite3tcl.a \
                   $(EXT_STATIC_DIR)/libtackycore.a \
                   $(foreach p,$(PROTO_EXTS),$(EXT_STATIC_DIR)/libtacky$(p).a) \
                   $(EXT_STATIC_DIR)/libtackycrypto.a
EMBED_CFLAGS += $(PROTO_EMBED_CFLAGS)

# ---------------------------------------------------------------------------
# The media binding in the archive: on a webrtc build, ext/media
# compiled with no implementation linked in (-DTACKYMEDIA_NO_LINKED), which
# needs nothing but libdl and opens libtackymedia_webrtc.so by path, beside
# the executable where the packages put it (the webrtc backend's loader,
# tacky/xmpp/calls/media.tcl); embed/extensions.h lists it, so embed/tacky.c
# calls its Init. Its archive is libtackymedia_ext.a, not libtackymedia.a,
# which is the C library's own name in the tacky-media stage. Any other
# build compiles the shim with -DTACKY_WITHOUT_AV, as iOS's always were:
# a datachannel build's binding links libtackymedia and libdatachannel,
# shared, so a bundled host on that backend loads the shared extension, and
# `package require tacky::media::rtc` in the image finds it when the host puts
# it on auto_path, or nothing, and the backend says it is not in the build.
ifneq ($(MEDIA_WEBRTC),)
$(EXT_STATIC_DIR)/libtackymedia_ext.a: $(EXT_SRC)/media/media.c $(EXT_COMMON_H) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(EXT_CFLAGS) -DTACKYMEDIA_NO_LINKED -I$(TACKY_MEDIA_DIR)/include -c -o $(@D)/tackymedia.o $<
	rm -f $@ && $(AR) rcs $@ $(@D)/tackymedia.o
EXT_STATIC_LIBS += $(EXT_STATIC_DIR)/libtackymedia_ext.a
else
EMBED_CFLAGS += -DTACKY_WITHOUT_AV
endif

# The shim's flags name the backend (TACKY_WITHOUT_AV, hence whether
# extensions.h lists Tackymedia), and one build tree serves either
# MEDIA_BACKEND: the stamp holds the flags the shim was last compiled with
# and changes only when they do, so a build on the other backend recompiles
# it instead of merging a shim that calls the wrong set of Inits.
EMBED_FLAGS_STAMP := $(BUILDDIR)/embed-cflags
$(EMBED_FLAGS_STAMP): FORCE
	@mkdir -p $(@D)
	@echo '$(EMBED_CFLAGS)' | cmp -s - $@ || echo '$(EMBED_CFLAGS)' > $@
$(SHIM_OBJ): $(EMBED_FLAGS_STAMP)
.PHONY: FORCE
FORCE:

# Everything the archive merges besides the interpreter, named once; `lib`
# takes it through EXTRA_LIBS.
TACKY_STATIC_LIBS := $(abspath $(EXT_STATIC_LIBS)) \
                  $(abspath $(RUST_FFI_A)) $(abspath $(CRYPTO_A)) \
                  $(foreach p,$(PROTOCOLS),$(abspath $(TACKY_$(call proto-upper,$(p))_LIB_A))) \
                  $(abspath $(SYSLIB_DIR))/libssl.a $(abspath $(SYSLIB_DIR))/libcrypto.a

EXTRA_LIBS := $(TACKY_STATIC_LIBS)

# Everything merged into the archive is a prerequisite of it, and not only the
# extensions this Makefile builds itself. Without the rest, rebuilding one of
# the merged archives -- most easily tacky-core, which is Rust and rebuilt
# often -- leaves libtacky.a untouched: make reports "Nothing to be done for
# 'lib'" and the stale archive links, so the change appears to have had no
# effect. They are all required by the ar run below in any case, so naming them
# here only moves a missing one to a clearer failure.
$(LIBOUT): $(EXT_STATIC_LIBS) $(TACKY_STATIC_LIBS) $(CARGO_PROFILE_STAMP)

# The hosts' builds look for <TACKY_ROOT>/dist/libtacky.a; tcl.mk writes it
# under its BUILDDIR. A file rule, so the copy -- and the mtime the clients'
# builds relink on -- moves only when the archive did.
.PHONY: dist
dist: dist/lib$(LIB_NAME).a

# It says which tacky-core it merged: a debug one (CARGO_PROFILE=debug) is
# several times slower at sync and is not for shipping.
dist/lib$(LIB_NAME).a: $(LIBOUT)
	@mkdir -p dist
	cp -f $< $@.new && mv -f $@.new $@
	@echo "$@ ready: tacky-core $(CARGO_PROFILE) ($(RUST_FFI_A))"
	$(if $(filter release,$(CARGO_PROFILE)),,@echo "$@: a debug tacky-core, not for shipping")

# ---------------------------------------------------------------------------
# The C ABI's test: tests/embed_host.c against the archive (deps.mk's
# `test-lib` is the gate's name for it; this rule is the one that knows the
# archive's Tcl headers). Two links of the one source:
#
#   embed_host        the archive alone, so tacky.h is served by the archive's
#                     own shim member, as every host has it;
#   embed_host_hooks  the same cycles and the ones that need the stop script
#                     (`-test-stop-script`: a destroy that outlasts the reap
#                     bound, a failing stop script, a lone surrogate emitted),
#                     against embed/tacky.c compiled with -DTACKY_TEST_HOOKS.
#                     That object comes first on the link line, so the
#                     archive's shim member is never pulled in; the archive
#                     and the release are never built with the flag.
#
# Both wrap Tcl_CreateThread (-Wl,--wrap) so a case can hold tacky_create
# until the backend has emitted. The archive is built first if it is not.
EMBED_HOST            := $(BUILDDIR)/embed_host
EMBED_HOST_HOOKS      := $(BUILDDIR)/embed_host_hooks
EMBED_HOST_OBJ        := $(BUILDDIR)/embed_host.o
EMBED_HOST_HOOKS_OBJ  := $(BUILDDIR)/embed_host_hooks.o
EMBED_HOST_HOOKS_SHIM := $(BUILDDIR)/embed_host_hooks_shim.o
EMBED_HOST_CFLAGS      = $(TCL_CFLAGS) -pthread -O0 -g -Wall -Wextra -Iembed \
                         -DTACKY_EXPECT_PROTOCOLS='"$(PROTOCOLS)"'
EMBED_HOST_LDFLAGS     = -pthread -Wl,--wrap=Tcl_CreateThread $(TCL_SYSLIBS) -lrt

$(EMBED_HOST_OBJ): tests/embed_host.c embed/tacky.h $(TCLSH) $(EMBED_FLAGS_STAMP)
	mkdir -p $(@D)
	$(CC) $(EMBED_HOST_CFLAGS) -c -o $@ tests/embed_host.c
$(EMBED_HOST_HOOKS_OBJ): tests/embed_host.c embed/tacky.h $(TCLSH) $(EMBED_FLAGS_STAMP)
	mkdir -p $(@D)
	$(CC) $(EMBED_HOST_CFLAGS) -DTACKY_TEST_HOOKS -c -o $@ tests/embed_host.c
$(EMBED_HOST_HOOKS_SHIM): embed/tacky.c embed/tacky.h embed/extensions.h embed/protocols.h $(EMBED_FLAGS_STAMP) $(TCLSH)
	mkdir -p $(@D)
	$(CC) $(TCL_CFLAGS) $(EMBED_CFLAGS) -DTACKY_TEST_HOOKS -O0 -g -Wall -Wextra -c -o $@ embed/tacky.c

$(EMBED_HOST): $(EMBED_HOST_OBJ) $(LIBOUT)
	$(CXX) -o $@ $(EMBED_HOST_OBJ) $(LIBOUT) $(EMBED_HOST_LDFLAGS)
$(EMBED_HOST_HOOKS): $(EMBED_HOST_HOOKS_OBJ) $(EMBED_HOST_HOOKS_SHIM) $(LIBOUT)
	$(CXX) -o $@ $(EMBED_HOST_HOOKS_OBJ) $(EMBED_HOST_HOOKS_SHIM) $(LIBOUT) $(EMBED_HOST_LDFLAGS)

.PHONY: test-embed-host
test-embed-host: $(EMBED_HOST) $(EMBED_HOST_HOOKS)
	timeout 300 $(EMBED_HOST)
	timeout 300 $(EMBED_HOST_HOOKS)

# deps.mk's test-lib runs the above in a make of its own; the archive is
# brought up to date here first, so that make and this one (test-tackyd-json
# links the same archive) never rewrite it at the same time.
test-lib: dist/lib$(LIB_NAME).a

# ---------------------------------------------------------------------------
# What a clone of this repository builds and tests (README.md, "From this
# clone"): the archive, plus the shared extensions the suites load into the
# machine's own Tcl 9 (deps.mk `floor`). `make test` is every suite of the
# floor and of Tacky itself, the media backend's own suites included
# (test-media-webrtc, or test-media for datachannel, which a machine with no
# sound card passes on the dummy devices).
## clean: what the build made (floor-clean: the Rust targets, the extensions,
##   libtacky.a, dist/, the media, LibreSSL and SQLCipher builds), keeping the
##   Tcl toolchain and what was downloaded. distclean: all of _build too.
.PHONY: clean distclean
clean: floor-clean
distclean: floor-distclean

.PHONY: all test help coverage-all
all: floor dist

test: floor-test test-tackyd

## help: list targets
help:
	@grep -hE '^## ' $(firstword $(MAKEFILE_LIST)) $(TACKY_DIR)/deps.mk $(TACKY_DIR)/release.mk | sed 's/^## /  /'

## coverage-all: the whole-tree coverage run (coverage.mk: every language counted
##   from every suite, REPORT.md under COV_DIR); coverage.mk's own header has the
##   variables. It is `make -f deps.mk -f coverage.mk coverage-all`, which coverage.mk
##   is written for (its embed half runs this Makefile with coverage.mk again), so
##   it is not included here. COV_TACKY_FLAGS hands that half this make's trees,
##   so embed/tacky.c and embed/tackyd.c are measured too.
COV_TACKY_FLAGS ?= BUILDDIR=$(BUILDDIR) DEPSDIR=$(DEPSDIR) CARGO_TARGET_DIR=$(CARGO_TARGET_DIR) \
    CARGO_PROFILE=$(CARGO_PROFILE) LIBRESSL_BUILD=$(LIBRESSL_BUILD)
coverage-all:
	$(MAKE) -f $(TACKY_DIR)/deps.mk -f $(TACKY_DIR)/coverage.mk coverage-all COV_TACKY_FLAGS='$(COV_TACKY_FLAGS)'

## wasm: the backend for the browser, dist/wasm (platforms/wasm.mk: Tcl,
##   our packages, the ratchet, libcrypto and the Rust core for
##   wasm32-unknown-emscripten, the headers and the preloaded tree), which
##   anotherim-js's worker links
.PHONY: wasm
wasm:
	$(MAKE) -f $(TACKY_DIR)/platforms/wasm.mk TACKY_DIR=$(TACKY_DIR) wasm

## host-web: everything anotherim-js builds against, in one target --
##   dist/libtacky.a with embed/tacky.h (what the Tauri shells link),
##   dist/libtackymedia_webrtc.so (their media backend; HOST_WEB_WEBRTC=0
##   leaves it out, since it fetches the libwebrtc prebuilt) and dist/wasm (the
##   browser worker's backend, platforms/wasm.mk). The client's own build does
##   the rest (its bindings, vite, the worker's link, the Tauri bundle); its
##   `make backend` makes the same inputs from its nested tacky/.
## host-swift: everything anotherim-swift builds against, on a Mac with
##   Xcode: platforms/ios.mk's libtacky-ios (dist/ios/AnotherTacky.xcframework
##   and its Package.swift). Unexecuted: no Mac has run it. (The workspace's
##   mac-host-swift, which ran it over ssh, went with the workspace.)
HOST_WEB_WEBRTC ?= 1
.PHONY: host-web host-swift
host-web: dist $(if $(filter 1,$(HOST_WEB_WEBRTC)),webrtc) wasm

host-swift:
	$(MAKE) -f $(TACKY_DIR)/platforms/ios.mk TACKY_DIR=$(TACKY_DIR) libtacky-ios

## docker-windows: from the host, what a Windows host links and ships --
##   dist/libtacky-win.a (platforms/windows.mk: MinGW-w64),
##   dist/tackyd-json.exe (the daemon over it) and
##   dist/libtackymedia_webrtc-win.dll (tacky-media's win-webrtc:
##   clang-cl, the MSVC CRT from xwin) -- in libtacky's Windows image
##   (docker/windows.Dockerfile), every tree under _build/windows
.PHONY: docker-windows
docker-windows:
	docker/run.sh windows docker/in-image-windows.sh

## webrtc-android: libtackymedia_webrtc.so for arm64-v8a, stripped, as
##   dist/libtackymedia_webrtc-android.so with libwebrtc's own Java half as
##   dist/webrtc-android.jar (tacky-media's webrtc-android; an NDK r29
##   mounted into the image and named by ANDROID_NDK, as that goal says)
## webrtc-macos: libtackymedia_webrtc.dylib as dist/, on a Mac with Xcode's
##   command line tools (tacky-media's webrtc-macos)
.PHONY: webrtc-android webrtc-macos
webrtc-android:
	$(TACKY_MEDIA_MAKE) webrtc-android
	mkdir -p dist
	cp -f $(TACKY_MEDIA_BUILD)/webrtc-android/out/libtackymedia_webrtc.so dist/libtackymedia_webrtc-android.so
	cp -f $(TACKY_MEDIA_BUILD)/webrtc-android/out/webrtc.jar dist/webrtc-android.jar

webrtc-macos:
	$(TACKY_MEDIA_MAKE) webrtc-macos
	mkdir -p dist
	cp -f $(TACKY_MEDIA_BUILD)/webrtc-macos/libtackymedia_webrtc.dylib dist/

# ---------------------------------------------------------------------------
# tackyd-json: the backend as a daemon, JSON frames on stdin and stdout
# (embed/tackyd.c says how), for a host that spawns a process rather than
# link the archive. It is a host of tacky.h like the others and links the
# archive the release ships, so its suite (test-tackyd-json) is a test of
# the shipped shim as well. Stripped, with the symbols in a .debug sidecar
# beside it (STRIP=0 keeps them in).
STRIP       ?= 1
TACKYD      := dist/tackyd-json
TACKYD_OBJ  := $(BUILDDIR)/tackyd.o

.PHONY: tackyd-json
tackyd-json: $(TACKYD)

$(TACKYD_OBJ): embed/tackyd.c embed/tacky.h
	mkdir -p $(@D)
	$(CC) -O2 -g -Wall -Wextra $(EMBED_CFLAGS) -c -o $@ embed/tackyd.c

$(TACKYD): $(TACKYD_OBJ) dist/lib$(LIB_NAME).a
	mkdir -p $(@D)
	$(CXX) -o $@ $(TACKYD_OBJ) dist/lib$(LIB_NAME).a -pthread $(TCL_SYSLIBS) -lrt $(SIZE_LDFLAGS)
ifeq ($(STRIP),1)
	objcopy --only-keep-debug $@ $@.debug && strip -s $@ && objcopy --add-gnu-debuglink=$@.debug $@
endif
	@echo "$@ ready"

# tackyd: the same interpreter running a program written on the tacky::
# packages instead of the wire (embed/tackyd_main.c): a script, or the
# main.tcl of a zip appended to a copy of it, which is how such a program
# ships as one executable: the zip made by `zipfs mkzip` (run by tackyd),
# then `cat dist/tackyd PROGRAM.zip > PROGRAM`. Not `zipfs mkimg`, which
# takes the script tree inside tackyd's .rodata for an attached zip and cuts
# the executable there.
TACKYD_RUN     := dist/tackyd
TACKYD_RUN_OBJ := $(BUILDDIR)/tackyd_main.o

.PHONY: tackyd
tackyd: $(TACKYD_RUN)

$(TACKYD_RUN_OBJ): embed/tackyd_main.c embed/tackyd.h embed/extensions.h embed/protocols.h $(TCL_STAMPS) $(EMBED_FLAGS_STAMP)
	mkdir -p $(@D)
	$(CC) -O2 -g -Wall -Wextra $(TCL_CFLAGS) $(EMBED_CFLAGS) -c -o $@ embed/tackyd_main.c

# What a host that links the interpreter itself takes besides the archive:
# tackyd's object, for one with extensions of its own (embed/tackyd.h), and
# the flags the shim and tackyd were compiled with, for one that compiles an
# entry point over embed/extensions.h.
dist/tackyd_main.o: $(TACKYD_RUN_OBJ)
	mkdir -p $(@D)
	cp -f $< $@
dist/embed-cflags: $(EMBED_FLAGS_STAMP)
	mkdir -p $(@D)
	cp -f $< $@
lib: dist/tackyd_main.o dist/embed-cflags

$(TACKYD_RUN): $(TACKYD_RUN_OBJ) dist/lib$(LIB_NAME).a dist/tackyd_main.o
	mkdir -p $(@D)
	$(CXX) -o $@ $(TACKYD_RUN_OBJ) dist/lib$(LIB_NAME).a -pthread $(TCL_SYSLIBS) -lrt $(SIZE_LDFLAGS)
ifeq ($(STRIP),1)
	objcopy --only-keep-debug $@ $@.debug && strip -s $@ && objcopy --add-gnu-debuglink=$@.debug $@
endif
	@echo "$@ ready"

# test-tackyd: dist/tackyd runs a script and an appended program
# (tests/tackyd_program.tcl).
.PHONY: test-tackyd
test-tackyd: tackyd $(BUILDDIR)/tackyd-host
	$(TCLSH9) tests/tackyd_program.tcl $(TACKYD_RUN) $(BUILDDIR)/tackyd-host

# A host's program as tackyd.h describes it.
$(BUILDDIR)/tackyd-host: tests/tackyd_host.c embed/tackyd.h dist/tackyd_main.o dist/lib$(LIB_NAME).a
	$(CC) -O2 -g -Wall -Wextra $(TCL_CFLAGS) -Iembed -c -o $@.o tests/tackyd_host.c
	$(CXX) -o $@ $@.o dist/tackyd_main.o dist/lib$(LIB_NAME).a -pthread $(TCL_SYSLIBS) -lrt $(SIZE_LDFLAGS)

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
# The dependencies themselves (LibreSSL, the Rust FFI, tacky-crypto and
# ratchet archives) are not built here: platforms/android.mk builds them and calls
# this target with their paths. What *is* built here is our own extensions,
# against the interpreter the recursive make below produces. Media: Android
# is webrtc-only since 2026-10-05: libtackymedia_webrtc for Android is
# webrtc-android, which the apk carries and the host names with
# `-media-backend webrtc`, so the archive has the media binding
# (libtackymedia_ext.a, opening the library by name, as the desktop webrtc
# build's does) and the shim calls its Init; it carries no C++ of
# libdatachannel's. Run the whole thing with
#
#     docker/run.sh android make -f android.mk libtacky-android
#
# ANDROID_DOCKER=0 says the caller is already inside a container carrying the
# NDK, which is the only way this workspace builds it; the variable exists
# because upstream's default was to start a container of its own, which from
# inside one would need a socket mount and hand back root-owned output.
ANDROID_API    ?= 30
ANDROID_NDK    ?= /opt/android-ndk-r29
ANDROID_BUILD  ?= _build/android/tacky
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
ANDROID_CRYPTO_A   ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_crypto.a)
ANDROID_OMEMO_A  ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_omemo.a)
ANDROID_OLM_A    ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_olm.a)
ANDROID_OPENPGP_A    ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_openpgp.a)
ANDROID_OTR_A ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_otr.a)
ANDROID_MTPROTO_A ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_mtproto.a)
ANDROID_LIVEKIT_A ?= $(abspath _build/android/deps/target/aarch64-linux-android/release/libtacky_livekit.a)

# Our Tcl extensions, compiled against the *bionic* interpreter's headers.
# Same sources and same flags as the native rules above; only the compiler and
# the include root differ, which is why they cannot simply reuse EXT_CFLAGS
# (that one carries the native TCL_CFLAGS).
A_EXT_CFLAGS := -I$(A_ZPREFIX)/include -DUSE_TCL_STUBS -O2 -fPIC \
                -fvisibility=hidden -Wall -Wextra

A_EXT_LIBS := $(A_EXT_DIR)/libsqlite3tcl.a $(A_EXT_DIR)/libtackycore.a \
              $(foreach p,$(PROTO_EXTS),$(A_EXT_DIR)/libtacky$(p).a) \
              $(A_EXT_DIR)/libtackycrypto.a $(A_EXT_DIR)/libtackymedia_ext.a

# sqlite3 (SQLCipher over tacky-crypto): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(A_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(A_CC) $(filter-out -Wall -Wextra,$(A_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(A_CC) $(filter-out -Wall -Wextra,$(A_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(A_CC) $(A_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(A_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_tacky.o

$(A_EXT_DIR)/libtackycore.a: $(TACKYCORE_SRCS)
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackycore.o $(EXT_SRC)/core/core.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackyxml.o $(EXT_SRC)/core/xml.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackyjson.o $(EXT_SRC)/core/json.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackykeyring.o $(EXT_SRC)/core/keyring.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackynet.o $(EXT_SRC)/core/net.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackytls.o $(EXT_SRC)/core/tls.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/tackyws.o $(EXT_SRC)/core/ws.c
	$(A_CC) $(A_EXT_CFLAGS) -c -o $(@D)/view.o $(EXT_SRC)/core/view.c
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackycore.o $(@D)/tackyxml.o $(@D)/tackyjson.o $(@D)/tackykeyring.o \
	    $(@D)/tackynet.o $(@D)/tackytls.o $(@D)/tackyws.o $(@D)/view.o

$(A_EXT_DIR)/libtackyomemo.a: $(EXT_SRC)/omemo/omemo.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyomemo.o

$(A_EXT_DIR)/libtackyolm.a: $(EXT_SRC)/olm/olm.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_OLM_DIR)/include -c -o $(@D)/tackyolm.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyolm.o

$(A_EXT_DIR)/libtackyopenpgp.a: $(EXT_SRC)/openpgp/openpgp.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_OPENPGP_DIR)/include -c -o $(@D)/tackyopenpgp.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyopenpgp.o

$(A_EXT_DIR)/libtackyotr.a: $(EXT_SRC)/otr/otr.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_OTR_DIR)/include -c -o $(@D)/tackyotr.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackyotr.o

$(A_EXT_DIR)/libtackymtproto.a: $(EXT_SRC)/mtproto/mtproto.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_MTPROTO_DIR)/include -c -o $(@D)/tackymtproto.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackymtproto.o

$(A_EXT_DIR)/libtackylivekit.a: $(EXT_SRC)/livekit/livekit.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_LIVEKIT_DIR)/include -c -o $(@D)/tackylivekit.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackylivekit.o

$(A_EXT_DIR)/libtackycrypto.a: $(EXT_SRC)/crypto/crypto.c
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $(@D)/tackycrypto.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackycrypto.o

# The media binding, as the desktop webrtc build has it: no implementation
# linked in, libtackymedia_webrtc.so opened by name (the apk's jniLibs, which
# the activity has loaded already), so the host's `-media-backend webrtc`
# finds tacky::media::rtc in the archive.
$(A_EXT_DIR)/libtackymedia_ext.a: $(EXT_SRC)/media/media.c $(EXT_COMMON_H)
	mkdir -p $(@D)
	$(A_CC) $(A_EXT_CFLAGS) -DTACKYMEDIA_NO_LINKED -I$(TACKY_MEDIA_DIR)/include -c -o $(@D)/tackymedia.o $<
	rm -f $@ && $(A_AR) rcs $@ $(@D)/tackymedia.o

.PHONY: android-ext-libs
android-ext-libs: $(A_EXT_LIBS)

# What the bionic archive merges: the desktop archive's list (TACKY_STATIC_LIBS),
# from the cross-built copies. llvm-ar's MRI merge takes any number of input
# archives.
ANDROID_STATIC_LIBS := $(A_EXT_LIBS) \
                       $(ANDROID_RUST_FFI) $(ANDROID_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(ANDROID_$(call proto-upper,$(p))_A)) \
                       $(ANDROID_PREFIX)/lib/libssl.a $(ANDROID_PREFIX)/lib/libcrypto.a

# The arguments both recursive passes share.
ANDROID_TCL_ARGS := \
    TARGET_OS=android \
    TCLLIB_INCLUDE="$(TCLLIB_INCLUDE)" \
    SOURCES="$(SOURCES)" \
    APP_EXCLUDE="$(APP_EXCLUDE)" \
    LIB_NAME=tacky \
    LIB_SHIM_SRC=$(abspath embed/tacky.c) \
    EMBED_CFLAGS="$(PROTO_EMBED_CFLAGS)" \
    BASEDIR=$(A_BASEDIR)

# Three passes, and they have to be three: our extensions compile against
# the headers of the interpreter tcl.mk cross-builds, and that interpreter is
# produced by the same recursive make that later merges them. So pass one
# builds just the interpreter, pass two the extensions against it, and pass
# three the archive with them all named. A single
# invocation cannot express this -- the merge rule reads its library list as a
# value, so the files have to exist by then.
.PHONY: android-lib
android-lib:
	@test -x "$(A_CC)" || { \
	  echo "libtacky: no NDK compiler at $(A_CC)"; \
	  echo "  build it in the android image: docker/android.sh"; exit 1; }
	@for a in $(ANDROID_RUST_FFI) $(ANDROID_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(ANDROID_$(call proto-upper,$(p))_A)); do \
	  test -f "$$a" || { \
	    echo "libtacky: missing $$a"; \
	    echo "  the dependencies come from the workspace's android.mk:"; \
	    echo "    docker/run.sh android make -f android.mk android-deps"; \
	    exit 1; }; \
	done
	mkdir -p $(ANDROID_BUILD)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(ANDROID_TCL_ARGS) $(A_TCLSH)
	$(MAKE) android-ext-libs
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(ANDROID_TCL_ARGS) \
	    EXTRA_LIBS="$(ANDROID_STATIC_LIBS)" \
	    android-lib
	@mkdir -p dist
	@mkdir -p $(ANDROID_LIB_OUT)
	cp -f $(A_BASEDIR)/_build-android/libtacky.a $(ANDROID_LIB_OUT)/libtacky-android.a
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
# No a/v: the in-process stack is datachannel's, and on the phone media belongs to
# WebRTC.xcframework under the `host` media backend (tacky/media/media_host.tcl),
# so the shim is compiled with -DTACKY_WITHOUT_AV and the archive carries no
# C++. The dependencies (LibreSSL, the Rust FFI, tacky-crypto and ratchet
# archives) come from platforms/ios.mk, which calls this target with their paths.
#
# UNEXECUTED as of 2026-09-23 (no Xcode where this was written); tcl.mk's
# iOS recipe says what to check on the Mac.
IOS_SDK   ?= iphoneos
IOS_MIN   ?= 18.1
IOS_BUILD ?= _build/ios/$(IOS_SDK)/tacky
# Where the slice archive goes (platforms/ios.mk passes its own).
IOS_LIB_OUT ?= dist

# maccatalyst (EXPERIMENTAL): the iOS ABI on the Mac, the macosx SDK with the
# -macabi target and Rust's aarch64-apple-ios-macabi.
IOS_XCSDK   := $(if $(filter maccatalyst,$(IOS_SDK)),macosx,$(IOS_SDK))
IOS_SDKROOT := $(shell xcrun --sdk $(IOS_XCSDK) --show-sdk-path 2>/dev/null)
ifeq ($(IOS_SDK),iphonesimulator)
  IOS_TARGET := arm64-apple-ios$(IOS_MIN)-simulator
else ifeq ($(IOS_SDK),maccatalyst)
  IOS_TARGET := arm64-apple-ios$(IOS_MIN)-macabi
else
  IOS_TARGET := arm64-apple-ios$(IOS_MIN)
endif
I_CC     := xcrun --sdk $(IOS_XCSDK) clang
I_AR     := xcrun --sdk $(IOS_XCSDK) ar
I_CFLAGS := -target $(IOS_TARGET) -isysroot $(IOS_SDKROOT)

I_BASEDIR := $(abspath $(IOS_BUILD))
I_ZPREFIX := $(I_BASEDIR)/_build-ios-$(IOS_SDK)/local
I_TCLSH   := $(I_ZPREFIX)/bin/tclsh9.0
I_EXT_DIR := $(I_BASEDIR)/ext-static

# Where platforms/ios.mk installed the dependencies for this slice.
IOS_PREFIX     ?= $(abspath _build/ios/$(IOS_SDK)/prefix)
IOS_RUST_TRIPLE := $(if $(filter iphonesimulator,$(IOS_SDK)),aarch64-apple-ios-sim,$(if $(filter maccatalyst,$(IOS_SDK)),aarch64-apple-ios-macabi,aarch64-apple-ios))
IOS_RUST_FFI   ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_core.a)
IOS_CRYPTO_A   ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_crypto.a)
IOS_OMEMO_A  ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_omemo.a)
IOS_OLM_A    ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_olm.a)
IOS_OPENPGP_A    ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_openpgp.a)
IOS_OTR_A ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_otr.a)
IOS_MTPROTO_A ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_mtproto.a)
IOS_LIVEKIT_A ?= $(abspath _build/ios/target/$(IOS_RUST_TRIPLE)/release/libtacky_livekit.a)

# Our extensions against the cross interpreter's headers: the Android rules'
# flags with the iOS compiler. -fvisibility=hidden as everywhere; the
# archive's public face is the three functions of embed/tacky.h.
I_EXT_CFLAGS := $(I_CFLAGS) -I$(I_ZPREFIX)/include -DUSE_TCL_STUBS -O2 -fPIC \
                -fvisibility=hidden -Wall -Wextra

I_EXT_LIBS := $(I_EXT_DIR)/libsqlite3tcl.a $(I_EXT_DIR)/libtackycore.a \
              $(foreach p,$(PROTO_EXTS),$(I_EXT_DIR)/libtacky$(p).a) \
              $(I_EXT_DIR)/libtackycrypto.a

# sqlite3 (SQLCipher over tacky-crypto): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(I_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(I_CC) $(filter-out -Wall -Wextra,$(I_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(I_CC) $(filter-out -Wall -Wextra,$(I_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(I_CC) $(I_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(I_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_tacky.o

$(I_EXT_DIR)/libtackycore.a: $(TACKYCORE_SRCS)
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackycore.o $(EXT_SRC)/core/core.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackyxml.o $(EXT_SRC)/core/xml.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackyjson.o $(EXT_SRC)/core/json.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackykeyring.o $(EXT_SRC)/core/keyring.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackynet.o $(EXT_SRC)/core/net.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackytls.o $(EXT_SRC)/core/tls.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/tackyws.o $(EXT_SRC)/core/ws.c
	$(I_CC) $(I_EXT_CFLAGS) -c -o $(@D)/view.o $(EXT_SRC)/core/view.c
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackycore.o $(@D)/tackyxml.o $(@D)/tackyjson.o $(@D)/tackykeyring.o \
	    $(@D)/tackynet.o $(@D)/tackytls.o $(@D)/tackyws.o $(@D)/view.o

$(I_EXT_DIR)/libtackyomemo.a: $(EXT_SRC)/omemo/omemo.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyomemo.o

$(I_EXT_DIR)/libtackyolm.a: $(EXT_SRC)/olm/olm.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_OLM_DIR)/include -c -o $(@D)/tackyolm.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyolm.o

$(I_EXT_DIR)/libtackyopenpgp.a: $(EXT_SRC)/openpgp/openpgp.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_OPENPGP_DIR)/include -c -o $(@D)/tackyopenpgp.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyopenpgp.o

$(I_EXT_DIR)/libtackyotr.a: $(EXT_SRC)/otr/otr.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_OTR_DIR)/include -c -o $(@D)/tackyotr.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackyotr.o

$(I_EXT_DIR)/libtackymtproto.a: $(EXT_SRC)/mtproto/mtproto.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_MTPROTO_DIR)/include -c -o $(@D)/tackymtproto.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackymtproto.o

$(I_EXT_DIR)/libtackylivekit.a: $(EXT_SRC)/livekit/livekit.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_LIVEKIT_DIR)/include -c -o $(@D)/tackylivekit.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackylivekit.o

$(I_EXT_DIR)/libtackycrypto.a: $(EXT_SRC)/crypto/crypto.c
	mkdir -p $(@D)
	$(I_CC) $(I_EXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $(@D)/tackycrypto.o $<
	rm -f $@ && $(I_AR) rcs $@ $(@D)/tackycrypto.o

.PHONY: ios-ext-libs
ios-ext-libs: $(I_EXT_LIBS)

# What the slice's archive merges: the desktop list without the a/v stack.
IOS_STATIC_LIBS := $(I_EXT_LIBS) \
                   $(IOS_RUST_FFI) $(IOS_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(IOS_$(call proto-upper,$(p))_A)) \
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
    EMBED_CFLAGS="-DTACKY_WITHOUT_AV $(PROTO_EMBED_CFLAGS)" \
    BASEDIR=$(I_BASEDIR)

# Three passes, as android-lib explains.
.PHONY: ios-lib
ios-lib:
	@test -n "$(IOS_SDKROOT)" || { \
	  echo "libtacky: xcrun found no $(IOS_SDK) SDK"; \
	  echo "  this target runs on a Mac with Xcode; the workspace's Makefile has mac-* targets"; exit 1; }
	@for a in $(IOS_RUST_FFI) $(IOS_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(IOS_$(call proto-upper,$(p))_A)) \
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
	cp -f $(I_BASEDIR)/_build-ios-$(IOS_SDK)/libtacky.a $(IOS_LIB_OUT)/libtacky-$(IOS_SDK).a
	@echo "$(IOS_LIB_OUT)/libtacky-$(IOS_SDK).a ready"

# ---------------------------------------------------------------------------
# Windows x64 (README.md: the MinGW client's backend archive).
#
# The Android section's shape again, for the same reason: `include`ing tcl.mk
# above fixed this makefile to the native target, so the cross build is three
# recursive passes into tcl.mk with TARGET_OS=windows -- interpreter, then
# our extensions against its headers, then the merge with
# them all named through EXTRA_LIBS. tcl.mk's Windows target is the shared
# `lib` rules with the MinGW binutils; it builds Tcl from win/ out of tree
# with a *host* tclsh as its build tool, and merges a libz of its own beside
# the core (natively Tcl's install provides it).
#
# What Windows shares with Android: the dependency set and where it comes
# from (platforms/windows.mk builds LibreSSL and the Rust FFI, tacky-crypto
# and ratchet archives and calls this target with their paths, under the WIN_* names
# below), and the media binding without an implementation: Windows is
# webrtc-only since 2026-10-05, its media libtackymedia_webrtc.dll beside the
# executable (docker-windows), opened by path through tacky::media::rtc
# (ext/media/media.c with -DTACKYMEDIA_NO_LINKED, in the archive since
# anotherim-js #33, 2026-10-24; the shim no longer compiled with
# -DTACKY_WITHOUT_AV, so it registers Tackymedia_Init). Before 2026-10-05 the
# archive carried rtc, rtcma and rtcmv over a static libdatachannel.
#
# What differs:
# * MinGW-w64 by bare name (x86_64-w64-mingw32-*, the image's ccache shims
#   cover them).
# * -DSTATIC_BUILD everywhere Tcl headers are compiled. tcl.h declares its API
#   __declspec(dllimport) on Windows unless told the core is static, and a
#   static libtcl90.a then leaves every __imp_Tcl_* reference undefined. Our
#   extensions get it in W_EXT_CFLAGS. No -fPIC: PE code is position
#   independent and MinGW's gcc says so on every file.
# * What the archive reaches for outside the MinGW CRT is import libraries -- ws2_32, iphlpapi, bcrypt, crypt32,
#   netapi32, userenv, ncrypt, winpthread, ssp and ntdll (the Rust std's Nt*
#   file and pipe calls; the one the first link proof added) -- and naming
#   them is the host's business (the Tauri shell's Windows link); an archive
#   records no such thing.
# * The transfers' HTTP client is Tcl (tacky/http, in the image) over
#   tacky::core::net and its tls (in the archive), as on every other target; which backend a
#   Windows host picks is client.tcl's -transfer option's (ROBOTS.md's HTTP).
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
WIN_BUILD      ?= _build/windows/tacky
WIN_TCLSH      ?= $(shell command -v tclsh9.0 || command -v tclsh || echo /usr/local/bin/tclsh9.0)
WIN_DEPS_DIR   ?=

W_CC     := $(WIN_TRIPLE)-gcc
W_CXX    := $(WIN_TRIPLE)-g++
W_AR     := $(WIN_TRIPLE)-ar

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
WIN_CRYPTO_A     ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_crypto.a
WIN_OMEMO_A    ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_omemo.a
WIN_OLM_A      ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_olm.a
WIN_OPENPGP_A      ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_openpgp.a
WIN_OTR_A ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_otr.a
WIN_MTPROTO_A ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_mtproto.a
WIN_LIVEKIT_A ?= $(WIN_DEPS_OUT)/target/x86_64-pc-windows-gnu/release/libtacky_livekit.a

# Our Tcl extensions, compiled against the MinGW interpreter's headers.
# Same sources as the native rules above; the compiler, the include root and
# STATIC_BUILD differ (see the header), which is why they cannot reuse
# EXT_CFLAGS (that one carries the native TCL_CFLAGS).
W_EXT_CFLAGS := -I$(W_ZPREFIX)/include -DUSE_TCL_STUBS -DSTATIC_BUILD \
                -O2 -fvisibility=hidden -Wall -Wextra

W_EXT_LIBS := $(W_EXT_DIR)/libsqlite3tcl.a $(W_EXT_DIR)/libtackycore.a \
              $(foreach p,$(PROTO_EXTS),$(W_EXT_DIR)/libtacky$(p).a) \
              $(W_EXT_DIR)/libtackycrypto.a $(W_EXT_DIR)/libtackymedia_ext.a

# sqlite3 (SQLCipher over tacky-crypto): the native rule's three
# objects with the cross compiler; the amalgamation is generated once, by the
# host tclsh (deps.mk).
$(W_EXT_DIR)/libsqlite3tcl.a: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER)
	mkdir -p $(@D)
	$(W_CC) $(filter-out -Wall -Wextra,$(W_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlite3.o $(SQLCIPHER_AMALG)
	$(W_CC) $(filter-out -Wall -Wextra,$(W_EXT_CFLAGS)) -I$(SQLCIPHER_SRC) $(SQLCIPHER_CFLAGS) -c -o $(@D)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(W_CC) $(W_EXT_CFLAGS) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS) -c -o $(@D)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	rm -f $@ && $(W_AR) rcs $@ $(@D)/sqlite3.o $(@D)/tclsqlite.o $(@D)/sqlcipher_tacky.o

$(W_EXT_DIR)/libtackycore.a: $(TACKYCORE_SRCS)
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackycore.o $(EXT_SRC)/core/core.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackyxml.o $(EXT_SRC)/core/xml.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackyjson.o $(EXT_SRC)/core/json.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackykeyring.o $(EXT_SRC)/core/keyring.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackynet.o $(EXT_SRC)/core/net.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackytls.o $(EXT_SRC)/core/tls.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/tackyws.o $(EXT_SRC)/core/ws.c
	$(W_CC) $(W_EXT_CFLAGS) -c -o $(@D)/view.o $(EXT_SRC)/core/view.c
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackycore.o $(@D)/tackyxml.o $(@D)/tackyjson.o $(@D)/tackykeyring.o \
	    $(@D)/tackynet.o $(@D)/tackytls.o $(@D)/tackyws.o $(@D)/view.o

$(W_EXT_DIR)/libtackyomemo.a: $(EXT_SRC)/omemo/omemo.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_OMEMO_DIR)/include -c -o $(@D)/tackyomemo.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyomemo.o

$(W_EXT_DIR)/libtackyolm.a: $(EXT_SRC)/olm/olm.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_OLM_DIR)/include -c -o $(@D)/tackyolm.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyolm.o

$(W_EXT_DIR)/libtackyopenpgp.a: $(EXT_SRC)/openpgp/openpgp.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_OPENPGP_DIR)/include -c -o $(@D)/tackyopenpgp.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyopenpgp.o

$(W_EXT_DIR)/libtackyotr.a: $(EXT_SRC)/otr/otr.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_OTR_DIR)/include -c -o $(@D)/tackyotr.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackyotr.o

$(W_EXT_DIR)/libtackymtproto.a: $(EXT_SRC)/mtproto/mtproto.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_MTPROTO_DIR)/include -c -o $(@D)/tackymtproto.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackymtproto.o

$(W_EXT_DIR)/libtackylivekit.a: $(EXT_SRC)/livekit/livekit.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_LIVEKIT_DIR)/include -c -o $(@D)/tackylivekit.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackylivekit.o

$(W_EXT_DIR)/libtackycrypto.a: $(EXT_SRC)/crypto/crypto.c
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $(@D)/tackycrypto.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackycrypto.o

# The media binding, as Android's: no implementation linked in,
# libtackymedia_webrtc.dll opened by the path the host passes (-webrtc-lib),
# through media.c's LoadLibraryW shim; polled from a timer (Tcl has no file
# handlers on Windows). Without it `-media-backend webrtc` found no
# tacky::media::rtc (anotherim-js #33).
$(W_EXT_DIR)/libtackymedia_ext.a: $(EXT_SRC)/media/media.c $(EXT_COMMON_H)
	mkdir -p $(@D)
	$(W_CC) $(W_EXT_CFLAGS) -DTACKYMEDIA_NO_LINKED -I$(TACKY_MEDIA_DIR)/include -c -o $(@D)/tackymedia.o $<
	rm -f $@ && $(W_AR) rcs $@ $(@D)/tackymedia.o

.PHONY: win-ext-libs
win-ext-libs: $(W_EXT_LIBS)

# What the PE archive merges: TACKY_STATIC_LIBS' list, from the cross-built
# copies. Whether the Rust archive carries the stream core or only the
# keyring is platforms/windows.mk's business; what it hands over is merged.
WINDOWS_STATIC_LIBS := $(W_EXT_LIBS) \
                       $(WIN_RUST_FFI) $(WIN_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(WIN_$(call proto-upper,$(p))_A)) \
                       $(WIN_PREFIX)/lib/libssl.a $(WIN_PREFIX)/lib/libcrypto.a

# The arguments both recursive passes share; see ANDROID_TCL_ARGS.
WINDOWS_TCL_ARGS := \
    TARGET_OS=windows \
    TCLLIB_INCLUDE="$(TCLLIB_INCLUDE)" \
    SOURCES="$(SOURCES)" \
    APP_EXCLUDE="$(APP_EXCLUDE)" \
    LIB_NAME=tacky \
    LIB_SHIM_SRC=$(abspath embed/tacky.c) \
    EMBED_CFLAGS="$(PROTO_EMBED_CFLAGS)" \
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
	@for a in $(WIN_RUST_FFI) $(WIN_CRYPTO_A) $(foreach p,$(PROTOCOLS),$(WIN_$(call proto-upper,$(p))_A)) \
	          $(WIN_PREFIX)/lib/libssl.a $(WIN_PREFIX)/lib/libcrypto.a; do \
	  test -f "$$a" || { \
	    echo "libtacky: missing $$a"; \
	    echo "  the dependencies come from platforms/windows.mk:"; \
	    echo "    make docker-windows (or docker/run.sh windows make -f platforms/windows.mk libtacky-win)"; \
	    exit 1; }; \
	done
	mkdir -p $(WIN_BUILD)
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(WINDOWS_TCL_ARGS) $(W_TCL_STAMP)
	$(MAKE) win-ext-libs
	$(MAKE) -f $(TACKY_DIR)/tcl.mk $(WINDOWS_TCL_ARGS) \
	    EXTRA_LIBS="$(WINDOWS_STATIC_LIBS)" \
	    win-lib
	@mkdir -p dist
	cp -f $(W_BASEDIR)/_build-win/libtacky.a dist/libtacky-win.a
	@echo "dist/libtacky-win.a ready"

# tackyd-json for Windows: embed/tackyd.c over that archive, one file that
# needs no DLL but Windows' own (-static: libgcc, winpthread and ssp in it).
# Calls want libtackymedia_webrtc.dll, by --webrtc-lib, as everywhere.
.PHONY: win-tackyd
win-tackyd: dist/tackyd-json.exe
dist/tackyd-json.exe: embed/tackyd.c embed/tacky.h dist/libtacky-win.a
	mkdir -p $(WIN_BUILD)
	$(W_CC) -O2 -Wall -Wextra $(EMBED_CFLAGS) -c -o $(WIN_BUILD)/tackyd.o embed/tackyd.c
	$(W_CXX) -static -mconsole -s -o $@ $(WIN_BUILD)/tackyd.o dist/libtacky-win.a $(RELEASE_LIBS_PRIVATE_windows) -lshell32
	@echo "$@ ready"

# The release archives (release.mk: make release).
include $(TACKY_DIR)/release.mk

# Fuzzing and the ThreadSanitizer lane (fuzz.mk: make fuzz, make test-tsan),
# beside the gate, never in it.
include $(TACKY_DIR)/fuzz.mk

endif # DELEGATE: the rules above run in the container (or with HOST=1)
