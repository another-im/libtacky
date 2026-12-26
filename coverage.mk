# The whole-tree coverage run: every language counted from every suite.
#
#     make -f deps.mk -f coverage.mk coverage-all        (COV_DIR as for deps.mk)
#
# deps.mk's three coverage targets each count one language from that
# language's own tests: the crates from `cargo test`, the C extensions from
# their extension suites, tacky/ from tests/run.tcl. But the Tcl suites drive
# the same Rust and C -- every `tacky message history` is the storage
# crate's history code through the FFI, every stanza the XML boundary in C
# -- and none of it was counted. This target builds the extensions once,
# instrumented both ways (the FFI library under -C instrument-coverage, the
# C under --coverage), runs the extension suites and then tests/run.tcl
# against that tree, and merges:
#
#   rust/  the cargo test profile exported over the test binaries and every
#          suite process's over the instrumented libtacky_core.so,
#          unioned line by line (tools/cov-union.py: each source line counts
#          once, which reads about a point above deps.mk's coverage-rust
#          summary for the same run), with missed.txt the lines neither ran;
#   c/     gcov over the .gcda the extension suites and the Tcl suites both
#          wrote into the same objects;
#   tcl/   the procedure record, as coverage-tcl writes it.
#
# The same three inputs tools/stats.py coverage reads, so REPORT.md is the one
# table either way. tests/run.tcl takes the tree from TACKY_EXT_DIR, falling
# back to _build/ext/ for what is not in it.

COV_ALL_TARGET := $(COV_DIR)/target-ext
COV_ALL_PROF   := $(COV_DIR)/rust/prof
COV_ALL_FFI_SO := $(COV_DIR)/ext/core/libtacky_core.so
# The commit the run measured, for COV_DIR/RUN (tools/stats.py dates the
# README's coverage column by it). Named on the command line where git
# cannot see the repository, as in a worktree whose .git is outside the
# container: `make coverage-all COV_COMMIT=$(git rev-parse --short HEAD)`.
COV_COMMIT ?= $(shell git -C $(TACKY_DIR) describe --always --dirty 2>/dev/null)

.PHONY: coverage-all coverage-all-build coverage-all-run coverage-all-report

coverage-all: coverage-all-build coverage-all-run coverage-all-report

# Serial, whatever -j the make was given: a target's prerequisites are not
# ordered among themselves, and every lane here is build, then run, then the
# report over what ran (the Makefile's coverage-all wrapper hands its
# MAKEFLAGS -j down, and under it the reports ran beside the suites and
# gcov found no .gcda: 2026-10-05). The work that is parallel takes JOBS
# itself: cargo, ninja -j, tests/run.tcl -j and the extension sub-make.
.NOTPARALLEL:

# The crates' own tests, then the extensions built against an instrumented
# FFI library: a target tree of its own, so the ordinary one keeps its
# uninstrumented objects. A debug one whatever the default profile: line
# counts over optimised code miss and merge lines, and the keyring's
# test-kdf keeps the suites' derivations cheap.
coverage-all-build: $(LIBRESSL_LIB)
	rm -rf $(COV_DIR)/rust $(COV_DIR)/c $(COV_DIR)/tcl $(COV_DIR)/ext
	mkdir -p $(COV_ALL_PROF) $(COV_DIR)/c $(COV_DIR)/tcl
	: > $(COV_DIR)/rust/objects.txt
	$(call cov-rust-crate,$(TACKY_KEYRING_DIR),--features fast-kdf)
	$(call cov-rust-crate,$(TACKY_CORE_DIR),--features tacky-keyring/fast-kdf)
	$(call cov-rust-crate,$(TACKY_CRYPTO_DIR),)
	$(if $(PROTO_OMEMO),$(call cov-rust-crate,$(TACKY_OMEMO_DIR),--features oracle))
	$(if $(PROTO_OLM),$(call cov-rust-crate,$(TACKY_OLM_DIR),))
	$(if $(PROTO_OPENPGP),$(call cov-rust-crate,$(TACKY_OPENPGP_DIR),))
	$(if $(PROTO_OTR),$(call cov-rust-crate,$(TACKY_OTR_DIR),))
	$(if $(PROTO_MTPROTO),$(call cov-rust-crate,$(TACKY_MTPROTO_DIR),))
	$(if $(PROTO_LIVEKIT),$(call cov-rust-crate,$(TACKY_LIVEKIT_DIR),))
	RUSTFLAGS='-C instrument-coverage' \
	LLVM_PROFILE_FILE=$(COV_ALL_PROF)/build-%p-%m.profraw \
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext \
	    CARGO_TARGET_DIR=$(COV_ALL_TARGET) CARGO_PROFILE=debug \
	    TCLEXT_CFLAGS='$(subst $(HARDEN_O2),-O0 -g --coverage,$(TCLEXT_CFLAGS))' $(COV_EXTS)
	@# Whatever the build itself ran (build scripts, a load check) is not a
	@# suite's work.
	rm -f $(COV_ALL_PROF)/build-*.profraw
	find $(COV_DIR)/ext -name '*.gcda' -delete

# A protocol binding's suite and its fault half, where it has one, against the instrumented tree (only the protocols built:
# protocols.mk); olm's reads libolm's vectors, livekit's the crate's.
cov-proto-suite = $(TCLSH9) $(abspath $(EXT_SRC))/$(1)/tests/test_$(1).tcl $(COV_DIR)/ext/$(1) \
    $(if $(filter olm,$(1)),$(abspath $(TACKY_DIR))/tests/client/fixtures/matrix) \
    $(if $(filter livekit,$(1)),$(abspath $(TACKY_LIVEKIT_DIR))/tests/vectors) \
    $(if $(wildcard $(EXT_SRC)/$(1)/tests/test_$(1)_faults.tcl),&& \
    $(FAULT_RUN) $(abspath $(EXT_SRC))/$(1)/tests/test_$(1)_faults.tcl $(COV_DIR)/ext/$(1))

# The extension suites and Tacky's, all against the instrumented tree.
coverage-all-run: tls-test-server stream-relay ws-test-server $(FAULT_SHIM)
	cd $(COV_DIR) && export LLVM_PROFILE_FILE=$(COV_ALL_PROF)/ext-%p-%m.profraw; \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_keyring.tcl $(COV_DIR)/ext/core && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_keyring_faults.tcl $(COV_DIR)/ext/core && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_xml.tcl $(COV_DIR)/ext/core && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_xml_faults.tcl $(COV_DIR)/ext/core && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_json.tcl $(COV_DIR)/ext/core && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_json_faults.tcl $(COV_DIR)/ext/core && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_tls.tcl $(COV_DIR)/ext/core $(abspath $(TLS_TEST_SERVER)) && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_tls_faults.tcl $(COV_DIR)/ext/core $(abspath $(TLS_TEST_SERVER)) && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_net.tcl $(COV_DIR)/ext/core $(abspath $(TLS_TEST_SERVER)) && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_net_faults.tcl $(COV_DIR)/ext/core && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_stream.tcl $(COV_DIR)/ext/core $(abspath $(STREAM_RELAY)) && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/core/tests/test_stream_faults.tcl $(COV_DIR)/ext/core && \
	$(TCLSH9) $(abspath $(EXT_SRC))/core/tests/test_ws.tcl $(COV_DIR)/ext/core $(abspath $(WS_TEST_SERVER)) && \
	$(MAKE) -C $(abspath $(TACKY_DIR)) -f $(abspath $(firstword $(MAKEFILE_LIST))) EXT_DIR=$(COV_DIR)/ext \
	    CARGO_TARGET_DIR=$(COV_ALL_TARGET) TACKYCRYPTO_FAULTS=$(COV_DIR)/fault/crypto \
	    TCLEXT_CFLAGS='$(subst $(HARDEN_O2),-O0 -g --coverage,$(TCLEXT_CFLAGS))' test-crypto && \
	$(foreach p,$(PROTO_EXTS),$(call cov-proto-suite,$(p)) &&) true
	@# A suite that fails still measures what it ran, and the instrumented
	@# tree is slower, so a timing test can lose under -j: the run is reported,
	@# not a gate (test-tacky is the gate).
	cd $(TACKY_DIR) && TACKY_EXT_DIR=$(COV_DIR)/ext TACKY_COVER=$(COV_DIR)/tcl \
	    LLVM_PROFILE_FILE=$(COV_ALL_PROF)/tcl-%p-%m.profraw \
	    STREAM_RELAY=$(abspath $(STREAM_RELAY)) \
	    $(TCLSH9) tests/run.tcl -j $(JOBS) || echo "coverage-all: some suites failed (above); the report counts what they ran"

# Two profiles, not one: the test binaries and the library are compiled
# apart, and merging their profiles drops a function either side counted
# differently (tools/cov-union.py says why). Each is exported over its own
# binaries and the two are unioned by line. And each test binary is exported
# alone: given several objects llvm-cov loads a function name once, from the
# first object that has it, and a #[no_mangle] function has the same name in
# every binary of its crate, so the C ABI read as whatever the crate's unit
# test binary (first in objects.txt) did with it: tacky-crypto's src/ffi.rs,
# which tests/ffi.rs runs line by line, counted 64.3 % (2026-10-21).
COV_ALL_IGNORE := '--ignore-filename-regex=(/\.cargo/|/rustc[-/]|/tests/|/target/)'

# The cargo test profiles are the ones without a lane's prefix: deps.mk's
# cov-rust-crate, which coverage-all-build shares with coverage-rust since
# 61ee893c, names them %p-%m.profraw, not cargo-%p-%m.profraw as this lane
# once did, and a cargo-*.profraw glob found none.
COV_ALL_CARGO_PROF = $(filter-out $(addprefix $(COV_ALL_PROF)/,build-% ext-% tcl-%),$(wildcard $(COV_ALL_PROF)/*.profraw))

coverage-all-report:
	$(LLVM_PROFDATA) merge -sparse $(COV_ALL_CARGO_PROF) -o $(COV_DIR)/rust/tests.profdata
	$(LLVM_PROFDATA) merge -sparse $(wildcard $(COV_ALL_PROF)/ext-*.profraw) $(wildcard $(COV_ALL_PROF)/tcl-*.profraw) \
	    -o $(COV_DIR)/rust/suites.profdata
	n=0; for o in $$(cat $(COV_DIR)/rust/objects.txt); do n=$$((n + 1)); \
	    $(LLVM_COV) export -instr-profile=$(COV_DIR)/rust/tests.profdata $(COV_ALL_IGNORE) \
	        $$o > $(COV_DIR)/rust/tests-$$n.json || exit 1; \
	done
	$(LLVM_COV) export -instr-profile=$(COV_DIR)/rust/suites.profdata $(COV_ALL_IGNORE) \
	    $(COV_ALL_FFI_SO) > $(COV_DIR)/rust/suites.json
	python3 $(TACKY_DIR)/tools/cov-union.py $(COV_DIR)/rust/summary.json $(COV_DIR)/rust/missed.txt \
	    $(COV_DIR)/rust/tests-*.json $(COV_DIR)/rust/suites.json
	printf 'date %s\ncommit %s\n' "$$(date -u +%Y-%m-%d)" "$(COV_COMMIT)" > $(COV_DIR)/RUN
	@# Every extension's .gcov line files stay beside the objects.
	for e in $(COV_EXTS); do \
	    ( cd $(COV_DIR)/ext/$$e && $(GCOV) *.gcda ) > $(COV_DIR)/c/$$e.gcov.txt 2>&1 || exit 1; \
	done
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

# The Emscripten notifier, natively (deps.mk's coverage-tclemnotify): after
# the build, which empties COV_DIR/ext, and before the summary.
ifneq (,$(filter coverage-all,$(MAKECMDGOALS)))
coverage-tclemnotify: coverage-all-build
coverage-all-report: coverage-tclemnotify
endif

# ---- lane cext: line files gcov can read ----
#
# The report's gcov loop runs gcov in the object directory, where the sources
# are not, so its .gcov files say "Cannot open source file": the annotated
# lines (##### is a line never run) go to c/<ext>.lines.gcov, gcov run from
# the directory each extension was compiled in.
.PHONY: coverage-cext-lines
coverage-all: coverage-cext-lines

coverage-cext-lines:
	for e in $(COV_EXTS); do \
	    ( cd $(TACKY_DIR) && $(GCOV) -t -o $(COV_DIR)/ext/$$e $(COV_DIR)/ext/$$e/*.gcda 2>/dev/null ) \
	      > $(COV_DIR)/c/$$e.lines.gcov || true; \
	done

# ---- coverage-embed: SQLCipher's provider, the libtacky shim, the daemon --
#
# Three files of ours that no extension suite measured:
#
#   tacky-crypto/sqlcipher/sqlcipher_tacky.c  the SQLCipher crypto provider every
#       keyed store runs on. The sqlite3 package is relinked into
#       $(COV_DIR)/ext/sqlite3 from the ordinary build's amalgamation and
#       tclsqlite.c objects (third-party, not counted) and the provider
#       compiled --coverage; tests/run.tcl takes it from there through
#       TACKY_EXT_DIR like the other instrumented extensions, so every suite
#       that opens a store counts, and its own two run beside them
#       (test_sqlite3.tcl through SQL, test_sqlite3_provider.c through the table).
#   embed/tacky.c  the archive's C ABI, through tests/embed_host.c's hooks
#       build (every case of the test; the Makefile's test-embed-host).
#   embed/tackyd.c  the daemon, through examples/tackyd-json/test.tcl and
#       tests/tackyd.tcl against a dist/tackyd-json whose own object is
#       compiled --coverage (the archive it links is the ordinary one).
#
# The last two are built by this repository's Makefile (it knows the
# archive's trees and flags), with this file included: COV_TACKY_FLAGS names
# the trees as build.mk's TACKY_MAKE_FLAGS and TACKY_FLAGS do (BUILDDIR,
# DEPSDIR, CARGO_TARGET_DIR, CARGO_PROFILE ...); the Makefile's coverage-all
# passes its own. Without it only the provider is measured. The archive is
# brought up to date first with the ordinary flags, so the instrumented
# sub-make only compiles the two objects and links against it.
#
#     make -f deps.mk -f coverage.mk coverage-embed COV_TACKY_FLAGS='BUILDDIR=... DEPSDIR=... CARGO_TARGET_DIR=...'
#
# coverage-all runs it too: the build after coverage-all-build, the gcov
# into $(COV_DIR)/c/embed-*.gcov.txt before its report.

COV_EMBED_DIR   := $(COV_DIR)/embed
COV_SQLITE3_DIR := $(COV_DIR)/ext/sqlite3
COV_TACKY_FLAGS ?=
COV_EMBED_MAKE = $(MAKE) -C $(TACKY_DIR) -f Makefile $(COV_TACKY_FLAGS) COV_DIR=$(COV_DIR)
# EMBED_CFLAGS on the command line replaces the Makefile's, so the protocol
# flags it adds (PROTO_EMBED_CFLAGS: -DTACKY_WITH_LIVEKIT, -DTACKY_WITH_MATRIXRTC, -DTACKY_WITHOUT_<P>)
# are named again, or the measured shim reports another protocol set.
COV_EMBED_VARS = EMBED_CFLAGS='--coverage $(PROTO_EMBED_CFLAGS)' 'CXX=$(CXX) --coverage' STRIP=0 \
    EMBED_HOST_HOOKS=$(COV_EMBED_DIR)/embed_host_hooks EMBED_HOST_HOOKS_OBJ=$(COV_EMBED_DIR)/embed_host_hooks.o \
    EMBED_HOST_HOOKS_SHIM=$(COV_EMBED_DIR)/tacky.o TACKYD_OBJ=$(COV_EMBED_DIR)/tackyd.o TACKYD=$(COV_EMBED_DIR)/tackyd-json

.PHONY: coverage-embed coverage-embed-build coverage-embed-run coverage-embed-report

coverage-embed: coverage-embed-build coverage-embed-run coverage-embed-report

ifneq (,$(filter coverage-all,$(MAKECMDGOALS)))
coverage-embed-build: coverage-all-build
coverage-all-run: coverage-embed-build
coverage-all-report: coverage-embed-report
endif
coverage-embed-report: coverage-embed-run

coverage-embed-build: sqlite3
	rm -rf $(COV_SQLITE3_DIR) $(COV_EMBED_DIR)
	mkdir -p $(COV_SQLITE3_DIR) $(COV_EMBED_DIR)
	$(CC) $(subst $(HARDEN_O2),,$(SQLITE3_CFLAGS)) -fvisibility=hidden -Wall -Wextra -Werror -O0 -g --coverage \
	    -c -o $(COV_SQLITE3_DIR)/sqlcipher_tacky.o $(abspath $(SQLITE3_PROVIDER))
	$(CC) -shared --coverage -o $(COV_SQLITE3_DIR)/sqlite3.so \
	    $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(COV_SQLITE3_DIR)/sqlcipher_tacky.o \
	    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL
	cp $(EXT_DIR)/sqlite3/pkgIndex.tcl $(COV_SQLITE3_DIR)/
ifneq (,$(strip $(COV_TACKY_FLAGS)))
	$(MAKE) -C $(TACKY_DIR) $(COV_TACKY_FLAGS) dist/libtacky.a
	$(COV_EMBED_MAKE) $(COV_EMBED_VARS) $(COV_EMBED_DIR)/embed_host_hooks $(COV_EMBED_DIR)/tackyd-json
else
	@echo "coverage-embed: COV_TACKY_FLAGS is empty, so the shim and the daemon are not measured"
endif
	find $(COV_SQLITE3_DIR) $(COV_EMBED_DIR) -name '*.gcda' -delete

coverage-embed-run:
	$(TCLSH9) $(EXT_SRC)/core/tests/test_sqlite3.tcl $(COV_SQLITE3_DIR) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(COV_SQLITE3_DIR)/sqlcipher_tacky.o,$(COV_EMBED_DIR)/test_sqlite3_provider,--coverage)
	$(COV_EMBED_DIR)/test_sqlite3_provider
	if [ -x $(COV_EMBED_DIR)/embed_host_hooks ]; then timeout 300 $(COV_EMBED_DIR)/embed_host_hooks; fi
	if [ -x $(COV_EMBED_DIR)/tackyd-json ]; then \
	    $(TCLSH9) $(TACKY_DIR)/examples/tackyd-json/test.tcl $(COV_EMBED_DIR)/tackyd-json && \
	    $(TCLSH9) $(TACKY_DIR)/tests/tackyd.tcl $(COV_EMBED_DIR)/tackyd-json; fi
	@# The smoke test closes the daemon's stdin without waiting for it; its
	@# counts are written when it exits after `tacky::backend destroy`.
	for i in $$(seq 1 100); do pgrep -x tackyd-json >/dev/null || break; sleep 0.2; done

# The Makefile compiles embed/ by relative name, so a link beside the
# objects lets gcov find the sources and write the line files there.
coverage-embed-report:
	mkdir -p $(COV_DIR)/c
	ln -sfn $(abspath $(TACKY_DIR))/embed $(COV_EMBED_DIR)/embed
	( cd $(COV_SQLITE3_DIR) && $(GCOV) *.gcda ) > $(COV_DIR)/c/embed-sqlite3.gcov.txt 2>&1
	if ls $(COV_EMBED_DIR)/*.gcda >/dev/null 2>&1; then \
	    ( cd $(COV_EMBED_DIR) && $(GCOV) *.gcda ) > $(COV_DIR)/c/embed-shim.gcov.txt 2>&1; fi
	@grep -h -A1 "^File '.*\(sqlcipher_tacky\|embed/[a-z_]*\)\.c'" $(COV_DIR)/c/embed-*.gcov.txt || true

# ---- the datachannel backend's C (MEDIA_BACKEND=datachannel) ------------
#
# The in-process media stack's own C -- rtc-ma (audio), rtc-mv (video) and
# libtackymedia -- is counted by tacky-media's own make (`make
# coverage COV_DIR=<dir>`, its three steps callable apart): coverage-build
# makes the instrumented trees under COV_DIR/media, coverage-run runs its
# ctest suites there, coverage-report writes
# COV_DIR/c/{rtcma,rtcmv,tacky_media}.gcov.txt, the rows tools/stats.py reads
# as tacky-media's parts. For the binding over its header (ext/media)
# between its build and run this file compiles the binding again,
# instrumented, against the instrumented libtackymedia, into
# COV_DIR/ext/media (where the Tcl suites load it from, through
# TACKY_EXT_DIR), runs the binding's suite in coverage-tacky-media-run, and
# gcov's its object into c/media.gcov.txt, a row of ours. coverage-all
# runs the three around its own: the build after coverage-all-build (which
# empties COV_DIR/ext and COV_DIR/c), the report before stats.py's, so
# REPORT.md carries the C media rows and the binding's. A webrtc build has
# none to count (libtackymedia_webrtc is C++ outside this coverage).
TACKY_MEDIA_COV_MAKE = $(TACKY_MEDIA_MAKE) COV_DIR=$(COV_DIR)
COV_TACKYMEDIA       := $(COV_DIR)/ext/media

.PHONY: coverage-tacky-media coverage-tacky-media-build coverage-tacky-media-run coverage-tacky-media-report
coverage-tacky-media: coverage-tacky-media-build coverage-tacky-media-run coverage-tacky-media-report
coverage-tacky-media-build: $(if $(MEDIA_DATACHANNEL),tacky-media-checkout) $(LIBRESSL_LIB)
ifneq (,$(MEDIA_DATACHANNEL))
	$(TACKY_MEDIA_COV_MAKE) coverage-build
	rm -rf $(COV_TACKYMEDIA)
	mkdir -p $(COV_TACKYMEDIA)
	cp -a $(COV_DIR)/media/tacky_media/libtackymedia.so* $(TACKY_MEDIA_PREFIX)/lib/libdatachannel.so* $(COV_TACKYMEDIA)/
	cd $(COV_TACKYMEDIA) && $(CC) $(subst $(HARDEN_O2),-O0 -g --coverage,$(TCLEXT_CFLAGS)) -shared \
	    -I$(TACKY_MEDIA_DIR)/include -o tackymedia.so $(abspath $(TACKYMEDIA_SRC))/media.c \
	    -L. -ltackymedia -ldl $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN'
	$(call tackymedia_pkgindex,$(COV_TACKYMEDIA))
else
	@echo "coverage-tacky-media: MEDIA_BACKEND is $(MEDIA_BACKEND), not datachannel: no C media rows"
endif
coverage-tacky-media-run: coverage-tacky-media-build $(if $(MEDIA_DATACHANNEL),tacky-media-testnull)
ifneq (,$(MEDIA_DATACHANNEL))
	$(TACKY_MEDIA_COV_MAKE) coverage-run
	RTCMV_CAMERA=test TACKYMEDIA_TESTNULL=$(TACKY_MEDIA_TESTNULL) TACKYMEDIA_NOFD=$(TACKY_MEDIA_TESTNULL_NOFD) \
	    TACKYMEDIA_OLDABI=$(TACKY_MEDIA_TESTNULL_OLDABI) \
	    $(TCLSH9) $(abspath $(TACKYMEDIA_SRC))/tests/test_media.tcl $(COV_TACKYMEDIA) \
	    || echo "coverage-tacky-media: the binding's suite failed (above); the report counts what it ran"
else
	@:
endif
coverage-tacky-media-report: coverage-tacky-media-run
ifneq (,$(MEDIA_DATACHANNEL))
	$(TACKY_MEDIA_COV_MAKE) coverage-report
	mkdir -p $(COV_DIR)/c
	( cd $(COV_TACKYMEDIA) && $(GCOV) *.gcda ) > $(COV_DIR)/c/media.gcov.txt 2>&1 || true
else
	@:
endif

ifneq (,$(filter coverage-all,$(MAKECMDGOALS)))
coverage-tacky-media-build: coverage-all-build
coverage-all-run: coverage-tacky-media-build coverage-tacky-media-run
coverage-all-report: coverage-tacky-media-report
endif
