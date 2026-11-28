# protocols.mk -- the end-to-end encryption protocols a build carries.
#
# Included by deps.mk (so by the Makefile) and by platforms/*.mk, whose
# cross and browser builds take the same knobs: one place that says which
# protocols are on, what each one's crate and binding are called, and what
# the shim is compiled with. Nothing here builds anything.
#
TACKY_DIR ?= .

# The end-to-end encryption protocols, each its own knob
# (the user, 2026-11-11: "make all the e2ee protocols optional ... during
# configuration/building, and it should report enabled protocols"), all on
# by default:
#
#   WITH_OMEMO      OMEMO (XEP-0384): tacky-omemo, ext/omemo
#   WITH_OLM        Matrix's Olm and Megolm (through a gateway): tacky-olm, ext/olm
#   WITH_OTR        OTR version 3 secret chats: tacky-otr, ext/otr
#   WITH_MTPROTO    MTProto 2.0 secret chats: tacky-mtproto, ext/mtproto
#   WITH_LIVEKIT    a LiveKit client, for calls on a LiveKit SFU (since
#                   1.3.0, split out of tacky-matrixrtc): tacky-livekit,
#                   ext/livekit (the package tacky::livekit). MatrixRTC's
#                   calls and a MUX voice channel's run on it. Built only
#                   once the crate and its binding are in the tree
#                   (LIVEKIT_IN_TREE); until then it is reported absent.
#   WITH_MATRIXRTC  MatrixRTC calls (the matrixrtc module) over the LiveKit
#                   client: no crate or binding of its own since 1.3.0, but
#                   ext/livekit's second package, tacky::matrixrtc, which
#                   only a build with it registers. Needs Olm (its keys go
#                   over Olm's to-device messages) and LiveKit, so it
#                   follows WITH_OLM and WITH_LIVEKIT unless named;
#                   WITH_MATRIXRTC=1 with WITH_OLM=0 or WITH_LIVEKIT=0 is an
#                   error. WITH_LIVEKIT=1 WITH_MATRIXRTC=0 keeps the LiveKit
#                   client (MUX voice channels) without Matrix calls.
#   WITH_MLS        MLS (RFC 9420) for group chats (since 1.3.0): tacky-mls,
#                   ext/mls. On by default from 1.3.0-rc1, off by default
#                   since the OM round (2026-11-28: MUX channels are OMEMO
#                   channels); WITH_MLS=1 builds it in every lane (native,
#                   Android, iOS, Windows and the browser's, which takes
#                   OpenMLS's `js` feature on wasm32).
#
# A protocol at 0 is not built at all: its crate is not compiled, its
# binding not built (and its _build/ext/ directory removed, so nothing on
# a suite's auto_path finds a stale one), nothing of either is linked into
# libtacky.a, the cross archives or the browser build, the shim does not
# call its Init (EMBED_CFLAGS: -DTACKY_WITHOUT_<P>), and its suites are
# skipped. The Tcl modules stay and answer as a client without the
# protocol would (tacky/core/build.tcl); the schema is the same in every
# build. tacky-crypto and SQLCipher are not optional. `make config` prints
# what a build carries; `tacky_protocols()` (embed/tacky.h) and `library
# version` answer it from the library.
WITH_OMEMO     ?= 1
WITH_OLM       ?= 1
WITH_OTR       ?= 1
WITH_MTPROTO   ?= 1
WITH_LIVEKIT   ?= 1
WITH_MATRIXRTC ?= $(if $(filter 11,$(WITH_OLM)$(WITH_LIVEKIT)),1,0)
# WITH_OPENPGP: OpenPGP (the Delta Chat gateway's chatmail and XEP-0373,
# since 1.3.0), on by default. Not one of PROTOCOLS_KNOWN: it has no crate
# or binding of its own but is tacky-crypto's feature `openpgp` and the
# tacky::crypto::openpgp ensemble in ext/crypto; the library reports it as
# the protocol `openpgp` all the same (PROTOCOLS_REPORTED below). At 0, tacky-crypto is
# built without the feature (TACKY_CRYPTO_FEATURES, which deps.mk and the
# cross builds pass to its cargo), so no rPGP is compiled or linked, and
# every subcommand of the ensemble answers {TACKY OPENPGP NOT_BUILT}
# (`tacky::crypto::openpgp available` says 0).
WITH_OPENPGP   ?= 1
ifneq ($(filter-out 0 1,$(WITH_OPENPGP)),)
$(error WITH_OPENPGP=$(WITH_OPENPGP): 1 builds OpenPGP, 0 leaves it out)
endif
TACKY_CRYPTO_FEATURES := $(if $(filter 1,$(WITH_OPENPGP)),,--no-default-features --features capi)
# MLS (RFC 9420) for group chats: tacky-mls over OpenMLS, ext/mls; on in
# every build from 1.3.0-rc1, off by default since the OM round
# (2026-11-28, the user's ruling: MLS off for now, MUX channels are OMEMO
# channels); WITH_MLS=1 builds it.
WITH_MLS       ?= 0
PROTOCOLS_KNOWN := omemo olm otr mtproto livekit matrixrtc mls
$(foreach p,OMEMO OLM OTR MTPROTO LIVEKIT MATRIXRTC MLS,$(if $(filter-out 0 1,$(WITH_$(p))),\
    $(error WITH_$(p)=$(WITH_$(p)): 1 builds the protocol, 0 leaves it out)))
ifeq ($(WITH_MATRIXRTC)$(WITH_OLM),10)
$(error WITH_MATRIXRTC=1 needs WITH_OLM=1: MatrixRTC's call keys go to the other devices over Olm (to-device), so a build without Olm has no MatrixRTC -- say WITH_OLM=1, or WITH_MATRIXRTC=0 too)
endif
ifeq ($(WITH_MATRIXRTC)$(WITH_LIVEKIT),10)
$(error WITH_MATRIXRTC=1 needs WITH_LIVEKIT=1: MatrixRTC's calls run on the LiveKit client (tacky-livekit) -- say WITH_LIVEKIT=1, or WITH_MATRIXRTC=0 too)
endif
# The LiveKit client's wiring point: until its crate and its binding are in
# the tree it is absent whatever WITH_LIVEKIT says, and MatrixRTC with it;
# once they are, their rules hang on PROTO_LIVEKIT like the others' on
# PROTO_<P>. MatrixRTC has no crate or binding of its own: PROTO_MATRIXRTC
# says whether ext/livekit's tacky::matrixrtc is registered.
proto-upper = $(subst a,A,$(subst c,C,$(subst e,E,$(subst i,I,$(subst k,K,$(subst l,L,$(subst m,M,$(subst o,O,$(subst p,P,$(subst r,R,$(subst s,S,$(subst t,T,$(subst v,V,$(subst x,X,$(1)))))))))))))))
LIVEKIT_IN_TREE := $(and $(wildcard $(TACKY_DIR)/tacky-livekit/Cargo.toml),$(wildcard $(TACKY_DIR)/ext/livekit/livekit.c))
PROTO_OMEMO     := $(filter 1,$(WITH_OMEMO))
PROTO_OLM       := $(filter 1,$(WITH_OLM))
PROTO_OTR       := $(filter 1,$(WITH_OTR))
PROTO_MTPROTO   := $(filter 1,$(WITH_MTPROTO))
PROTO_LIVEKIT   := $(if $(LIVEKIT_IN_TREE),$(filter 1,$(WITH_LIVEKIT)))
PROTO_MATRIXRTC := $(if $(PROTO_LIVEKIT),$(filter 1,$(WITH_MATRIXRTC)))
PROTO_MLS       := $(filter 1,$(WITH_MLS))
# The protocols built, and the ones left out, in PROTOCOLS_KNOWN's order;
# PROTO_EXTS are their bindings' names under ext/ and _build/ext/ (all but
# matrixrtc, whose _build/ext/matrixrtc/ holds only the pkgIndex.tcl
# ext/livekit's rule writes for it). PROTO_EXTS_OFF is pruned from
# _build/ext/: matrixrtc's directory too when it is left out.
PROTOCOLS     := $(strip $(foreach p,$(PROTOCOLS_KNOWN),$(if $(PROTO_$(call proto-upper,$(p))),$(p))))
PROTOCOLS_OFF := $(filter-out $(PROTOCOLS),$(PROTOCOLS_KNOWN))
PROTO_EXTS    := $(filter-out matrixrtc,$(PROTOCOLS))
PROTO_EXTS_OFF := $(strip $(filter-out livekit,$(PROTOCOLS_OFF)) $(if $(LIVEKIT_IN_TREE),$(filter livekit,$(PROTOCOLS_OFF))))
# What the shim and the other C of embed/ are compiled with: the Init of a
# protocol left out is not called (embed/extensions.h), and tacky_protocols()
# answers the set (embed/tacky.c).
PROTO_EMBED_CFLAGS := $(strip $(foreach p,omemo olm otr mtproto,$(if $(filter $(p),$(PROTOCOLS)),,-DTACKY_WITHOUT_$(call proto-upper,$(p)))) \
                      $(if $(PROTO_LIVEKIT),-DTACKY_WITH_LIVEKIT) \
                      $(if $(PROTO_MATRIXRTC),-DTACKY_WITH_MATRIXRTC) \
                      $(if $(PROTO_MLS),-DTACKY_WITH_MLS) \
                      $(if $(filter 1,$(WITH_OPENPGP)),,-DTACKY_WITHOUT_OPENPGP))
# What the library reports as built (`library version`, tacky_protocols()):
# PROTOCOLS and OpenPGP, which is tacky-crypto's feature rather than a crate
# and binding of its own, last (tacky/core/build.tcl's known order).
PROTOCOLS_REPORTED := $(strip $(PROTOCOLS) $(if $(filter 1,$(WITH_OPENPGP)),openpgp))
