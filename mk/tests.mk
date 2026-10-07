# mk/tests.mk -- Tacky's own suite (test-tacky), the whole-tree ones
# (test-build, test-tackyd-json, test-lib, the Prosody and ejabberd
# integration suites) and the per-language coverage goals (coverage,
# coverage-rust, coverage-c, coverage-tclemnotify, coverage-tcl). Reached
# only through mk/floor.mk, last among the parts that build something, so
# its suites can use every other part's goals and variables.

# embed/tclemnotify.c, the browser notifier, is compiled into the wasm
# binary; its tests, with the Makefile that builds a wasm libtcl for them,
# are tests/emnotify.

TCLEMNOTIFY_DIR := $(TACKY_DIR)/tests/emnotify

.PHONY: test-tclemnotify test-tclemnotify-native test-tacky test-tacky-prosody \
        test-tacky-ejabberd test-integration test-tackyd-json test-lib

## test-build: the makefiles' own suite (tests/build/test_build.sh): a
##   tarball that fails its checksum is never kept, an offline build names
##   what its staging missed, the amalgamation's tclsh, REQUIRE, the pinned
##   cbindgen, the core header against the Rust, --locked, the wasm core's
##   profile. Dry runs and scratch trees only; no network.
.PHONY: test-build
test-build:
	@sh $(TACKY_DIR)/tests/build/test_build.sh

## test-tclemnotify: the Emscripten notifier under node (embed/tclemnotify.c, tests/emnotify,
##   through its own Makefile: a wasm Tcl from the pinned tarball, a test
##   program that sleeps in `after`/`vwait` and hands the thread back).
##   Skipped where emcc or node is missing, or no Tcl tarball is at hand
##   (mk/tcl.mk's download, under DEPSDIR; TCL_DEPS_DIR names another).
TCL_DEPS_DIR      ?= $(if $(DEPSDIR),$(DEPSDIR),$(TACKY_DIR)/_build/deps)
TCLEMNOTIFY_TAR   ?= $(firstword $(wildcard $(TCL_DEPS_DIR)/tcl9.0*-src.tar.gz))
TCLEMNOTIFY_BUILD ?= $(TACKY_DIR)/_build/tclemnotify
test-tclemnotify:
	@if ! command -v emcc >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then \
	    $(call skip,test-tclemnotify needs emcc and node); fi; \
	 if [ -z "$(TCLEMNOTIFY_TAR)" ]; then \
	    $(call skip,test-tclemnotify found no tcl9.0 source tarball in $(TCL_DEPS_DIR)); fi; \
	 $(MAKE) -C $(TCLEMNOTIFY_DIR) test TCL_TAR=$(abspath $(TCLEMNOTIFY_TAR)) OUTDIR=$(abspath $(TCLEMNOTIFY_BUILD))

## test-tclemnotify-native: the same notifier compiled natively against the
##   machine's Tcl 9, Emscripten's sleep stood in for (tests/emnotify/
##   native/emscripten.h), and tests/emnotify/test_native.c run over it: every slice
##   it picks, the pump, the hooks with nothing to do. Needs no emcc, so it
##   never skips; coverage-tclemnotify measures the notifier through it.
TCL9_LIBS ?= -L$(dir $(TCL9_STUB)) -ltcl9.0
TCLEMNOTIFY_NATIVE_FLAGS = TCL_INCLUDE=-I$(TCL9_INCLUDE) 'NATIVE_TCL_LIBS=$(TCL9_LIBS)'
test-tclemnotify-native:
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(abspath $(TCLEMNOTIFY_BUILD)) $(TCLEMNOTIFY_NATIVE_FLAGS)

## test-tacky: Tacky's own suite, one process per suite, under Tcl 9.
##   Green since Phase 3 (2026-09-17). `tclsh9.0 tests/run.tcl -v` in this
##   directory prints each failure's detail. The file suites transfer over
##   Tacky's own client (TRANSFER.md §8), lib/http over tackytls.
# On a webrtc build the suites that need a native backend for real run over
# WEBRTC_SO through the binding (tests/taco/helpers.tcl: TACKY_WEBRTC_LIB).
TACO_MEDIA_ENV := $(if $(MEDIA_WEBRTC),TACKY_WEBRTC_LIB=$(abspath $(WEBRTC_SO)))
# The sign-in's suites run their TLS cases over the stream core's relay
# (tests/taco/session_auth_rig.tcl): built first, named in STREAM_RELAY, and
# with REQUIRE=1 a suite that cannot find it fails rather than skipping them.
test-tacky: another-tacky stream-relay
	cd $(TACKY_DIR) && $(TACO_MEDIA_ENV) STREAM_RELAY=$(abspath $(STREAM_RELAY)) REQUIRE=$(REQUIRE) \
		$(TCLSH9) tests/run.tcl -j $(JOBS)
	cd $(TACKY_DIR) && $(TCLSH9) tests/run.tcl -j $(JOBS) -integration -load-only

# Coverage (docs/STABILIZE.md §5 in the superproject). One target per
# language and `coverage` for all three, which ends in one table,
# $(COV_DIR)/REPORT.md (tools/stats.py coverage): lines per Rust crate and per C
# file of the Tcl extensions, procedures per Tcl module. Each target builds
# into COV_DIR only, so the ordinary trees and _build/ext/ are untouched.
#
## coverage: coverage-rust, coverage-c and coverage-tcl, then the table
## coverage-rust: all four crates' tests, each by its own manifest (none is a
##   Cargo workspace member), with -C instrument-coverage (cargo's own target
##   tree under COV_DIR), merged with llvm-profdata and summarised by
##   llvm-cov export over every crate's test binaries; the image has
##   llvm-19, which is rustc 1.85's LLVM, and no cargo-llvm-cov. Measures
##   tacky-crypto and tacky-omemo too now, not only the keyring and the core.
## coverage-c: tackykeyring, tackycore, tackycrypto,
##   and tackyomemo rebuilt -O0 --coverage into COV_DIR/ext, their own
##   suites run against that tree, then gcov per object
## coverage-tcl: tests/run.tcl with TACO_COVER set: each suite records which
##   procedures of lib/ it called (tests/cov.tcl), and a procedure counts once
##   any suite called it. Procedure-level, not line-level: Nagelfar's
##   instrumenter is not in the image
COV_DIR       ?= $(TACKY_DIR)/_build/cov
override COV_DIR := $(abspath $(COV_DIR))
LLVM_PROFDATA ?= $(if $(shell command -v llvm-profdata-19 2>/dev/null),llvm-profdata-19,llvm-profdata)
LLVM_COV      ?= $(if $(shell command -v llvm-cov-19 2>/dev/null),llvm-cov-19,llvm-cov)
GCOV          ?= gcov
COV_EXTS      := tackykeyring tackycore tackycrypto tackyomemo

.PHONY: coverage coverage-rust coverage-c coverage-tcl coverage-tclemnotify

coverage: coverage-rust coverage-c coverage-tclemnotify coverage-tcl
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

# cov-rust-crate: $(call cov-rust-crate,DIR,FEATURES) runs one crate's test
# suite instrumented for coverage (one shared CARGO_TARGET_DIR and profraw
# directory, so llvm-profdata merges every crate's profiles together), and
# appends its test binaries to objects.txt for the llvm-cov export below.
define cov-rust-crate
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	LLVM_PROFILE_FILE=$(COV_DIR)/rust/prof/%p-%m.profraw \
	    $(CARGO) test --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED) $(2)
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	    $(CARGO) test --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED) $(2) \
	    --no-run --message-format=json 2>/dev/null \
	  | python3 -c 'import json,sys; [print(m["executable"]) for m in map(json.loads, sys.stdin) if m.get("reason") == "compiler-artifact" and m.get("executable") and m.get("profile", {}).get("test")]' \
	  >> $(COV_DIR)/rust/objects.txt
endef

coverage-rust:
	rm -rf $(COV_DIR)/rust && mkdir -p $(COV_DIR)/rust/prof
	: > $(COV_DIR)/rust/objects.txt
	$(call cov-rust-crate,$(TACKY_KEYRING_DIR),--features fast-kdf)
	$(call cov-rust-crate,$(TACKY_CORE_DIR),--features tacky-keyring/fast-kdf)
	$(call cov-rust-crate,$(TACKY_CRYPTO_DIR),)
	$(call cov-rust-crate,$(TACKY_OMEMO_DIR),--features oracle)
	$(LLVM_PROFDATA) merge -sparse $(COV_DIR)/rust/prof/*.profraw -o $(COV_DIR)/rust/merged.profdata
	$(LLVM_COV) export -summary-only -instr-profile=$(COV_DIR)/rust/merged.profdata \
	    '--ignore-filename-regex=(/\.cargo/|/rustc/|/tests/|/target/)' \
	    $$(sed -n '1p' $(COV_DIR)/rust/objects.txt) \
	    $$(sed -n '2,$$s/^/-object=/p' $(COV_DIR)/rust/objects.txt) \
	    > $(COV_DIR)/rust/summary.json

coverage-c: tls-test-server stream-relay $(FAULT_SHIM)
	rm -rf $(COV_DIR)/ext $(COV_DIR)/c && mkdir -p $(COV_DIR)/c
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext \
	    TCLEXT_CFLAGS='$(subst $(HARDEN_O2),-O0 -g --coverage,$(TCLEXT_CFLAGS))' $(COV_EXTS)
	$(call tackykeyring-suite,$(COV_DIR)/ext/tackykeyring)
	$(call tackycore-suite,$(COV_DIR)/ext/tackycore)
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext TACKYCRYPTO_FAULTS=$(COV_DIR)/fault/tackycrypto \
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' test-tackycrypto
	$(call tackyomemo-suite,$(COV_DIR)/ext/tackyomemo)
	for e in $(COV_EXTS); do \
	    ( cd $(COV_DIR)/ext/$$e && $(GCOV) -n *.gcda ) > $(COV_DIR)/c/$$e.gcov.txt 2>&1 || exit 1; \
	done

# The Emscripten notifier, measured natively (test-tclemnotify-native) into
# COV_DIR/emnotify: c/tclemnotify.gcov.txt the summary, its .lines.gcov
# the annotated lines. After coverage-c, which empties COV_DIR/ext and c/.
ifneq (,$(filter coverage,$(MAKECMDGOALS)))
coverage-tclemnotify: coverage-c
endif
coverage-tclemnotify:
	rm -rf $(COV_DIR)/emnotify && mkdir -p $(COV_DIR)/c
	$(MAKE) -C $(TCLEMNOTIFY_DIR) test-native OUTDIR=$(COV_DIR)/emnotify 'OPT=-O0 -g --coverage' \
	    $(TCLEMNOTIFY_NATIVE_FLAGS)
	( cd $(TACKY_DIR) && $(GCOV) -n -o $(COV_DIR)/emnotify/native/test_native-tclemnotify.gcda embed/tclemnotify.c ) \
	  > $(COV_DIR)/c/tclemnotify.gcov.txt
	( cd $(TACKY_DIR) && $(GCOV) -t -o $(COV_DIR)/emnotify/native/test_native-tclemnotify.gcda embed/tclemnotify.c ) \
	  > $(COV_DIR)/c/tclemnotify.lines.gcov

coverage-tcl: another-tacky
	rm -rf $(COV_DIR)/tcl && mkdir -p $(COV_DIR)/tcl
	cd $(TACKY_DIR) && TACO_COVER=$(COV_DIR)/tcl $(TACO_MEDIA_ENV) $(TCLSH9) tests/run.tcl -j $(JOBS)

## test-tacky-prosody / test-tacky-ejabberd: Tacky's integration suites against
##   a real server (tests/taco_integration, backported from legacy-tacky
##   2026-09-18). Opt-in and never part of `test`: each starts the server in a
##   container (podman or docker; CONTAINER_ENGINE picks), needs no root, and
##   tears everything down after. XMPP_PORT puts the server's client port
##   elsewhere than 5222 (the suites and the bot follow), so a second run, or a
##   server already on 5222, need not collide; BOT_READY_TIMEOUT (60 s) is how
##   long the bot is given to come online. The in-process peers remain the method; this
##   is the check against a server's own idiosyncrasies that no fixture can
##   stand in for (ROBOTS.md 8). Both runs also start the OMEMO echo bot
##   sidecar (tests/servers/omemo-bot), which test_omemo*.tcl talk to; its
##   image is built on first use and cached. Green 2026-09-19 with the
##   slurped-XEP suites: Prosody 73/73, ejabberd 71/73 (two skipped by
##   constraint; the container pins the Erlang distribution port, see
##   with_ejabberd.sh).
# The integration suites' tclsh: in the image through tests/servers/in_image.sh
# (host network, the server's CA and the bot's variables passed in) when make
# runs on the host, where the server launchers start their containers;
# tclsh itself when make already runs in an image.
INTEGRATION_RUN = $(if $(IN_CONTAINER)$(HOST),$(TCLSH9),tests/servers/in_image.sh tclsh9.0)
# What they need built first, in the image the same way.
INTEGRATION_TREE := $(if $(IN_CONTAINER)$(HOST),another-tacky,another-tacky-in-image)
.PHONY: another-tacky-in-image
another-tacky-in-image:
	docker/run.sh docker/in-image.sh another-tacky

test-tacky-prosody: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && tests/servers/with_prosody.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

test-tacky-ejabberd: $(INTEGRATION_TREE)
	cd $(TACKY_DIR) && tests/servers/with_ejabberd.sh \
		tests/servers/omemo-bot/with_bot.sh $(INTEGRATION_RUN) tests/run.tcl -v -integration

## test-integration: the integration suites against a server already running
##   (ARCHITECTURE.md §9.1 in the workspace: every suite stays under tests/,
##   `make test` is the ones that need no server, this is the ones that do).
##   Starts nothing: the server is named by variables, and the target refuses
##   without them --
##     INTEGRATION_SERVER   prosody or ejabberd (run.tcl's per-server constraints)
##     INTEGRATION_CA       the PEM of the server's certificate (taco -tls-ca)
##     INTEGRATION_HOST     the address to dial for the test domain, example.local
##                          (taco -connect-host; empty: the domain resolves)
##     INTEGRATION_SUITES   a glob of suite files (default: every one)
##   test_omemo*.tcl talk to the OMEMO echo bot (tests/servers/omemo-bot) and
##   skip their bot cases without it. The two targets above are the same run
##   wrapped in a server they bring up and tear down themselves. Not in the
##   default gate; `make test` only checks that every suite here loads.
INTEGRATION_SERVER ?=
INTEGRATION_CA     ?=
INTEGRATION_HOST   ?=
INTEGRATION_SUITES ?=
# The suites share the server's accounts and PEP nodes, so they run one at
# a time (tests/run.tcl -integration, 144893b: a parallel run failed 50 of
# 77); INTEGRATION_JOBS=N asks for N at once all the same.
INTEGRATION_JOBS   ?=
.PHONY: test-integration
test-integration: $(INTEGRATION_TREE)
	@case "$(INTEGRATION_SERVER)" in prosody|ejabberd) ;; \
	  *) echo "test-integration: INTEGRATION_SERVER=prosody|ejabberd names the running server" >&2; exit 2;; esac
	@test -n "$(INTEGRATION_CA)" && test -f "$(INTEGRATION_CA)" || { \
	  echo "test-integration: INTEGRATION_CA=<pem> is the server certificate's PEM" >&2; exit 2; }
	cd $(TACKY_DIR) && XMPP_SERVER=$(INTEGRATION_SERVER) SPOOF_SSL_CERT=$(abspath $(INTEGRATION_CA)) \
	    $(if $(INTEGRATION_HOST),XMPP_CONNECT_HOST=$(INTEGRATION_HOST)) \
	    $(INTEGRATION_RUN) tests/run.tcl -v $(if $(INTEGRATION_JOBS),-j $(INTEGRATION_JOBS)) -integration $(INTEGRATION_SUITES)

## test-tk-example: the reference Tk client (examples/tacky-tk, 2026-09-29) comes up
##   under Xvfb, takes an account and draws a chat with no server; skipped
##   where wish9.0 or xvfb-run is missing (the linux image has both).
test-tk-example: another-tacky
	@if ! command -v wish9.0 >/dev/null 2>&1 || ! command -v xvfb-run >/dev/null 2>&1; then \
	    $(call skip,test-tk-example needs wish9.0 and xvfb-run); fi; \
	cd $(TACKY_DIR) && timeout 120 xvfb-run -a wish9.0 examples/tacky-tk/test.tcl

## test-tackyd-json: the daemon (embed/tackyd.c over the shipped archive) boots,
##   answers and stops: examples/tackyd-json/test.tcl speaks the protocol to
##   it, tests/tackyd.tcl its ends (stdin's end and SIGTERM exit 0, a frame
##   split across writes and one larger than a read, a length line out of
##   step exits 1). Builds it first (`tackyd-json`: the Makefile's, or
##   build.mk's, which hands the Makefile its build trees), so what is tested
##   is the daemon of this checkout rather than whatever dist/tackyd-json an
##   older build left (the 2026-09-29 review, M1).
test-tackyd-json: tackyd-json
	@test -x $(TACKY_DIR)/dist/tackyd-json || { echo "test-tackyd-json: no $(TACKY_DIR)/dist/tackyd-json after building it" >&2; exit 1; }
	$(TCLSH9) $(TACKY_DIR)/examples/tackyd-json/test.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tackyd.tcl $(TACKY_DIR)/dist/tackyd-json

## test-lib: the archive's C ABI (embed/tacky.h) answers for itself
##   tests/embed_host.c against libtacky.a, linked twice (the archive's own
##   shim, and a shim with the stop-script hook): the init failure at each
##   stage, an emit before tacky_create returns, create -> account list ->
##   destroy cycles, two live handles, tacky_send from several threads in
##   order, the create -> send -> destroy churn, requests that are not JSON
##   or not UTF-8, and a destroy the backend outlasts (nothing may reach the
##   host once tacky_destroy has returned, the 2026-09-28 M3). The rule
##   itself is this repository's Makefile's (`test-embed-host`: it knows the
##   archive's Tcl headers) and builds the archive first.
##   The sub-make is told what build.mk's `libtacky` tells it (its trees),
##   so a stale archive is rebuilt the same way and never looked for in the
##   Makefile's default places.
test-lib:
	$(MAKE) -C $(TACKY_DIR) test-embed-host $(TACKY_MAKE_FLAGS) $(TACKY_FLAGS)
