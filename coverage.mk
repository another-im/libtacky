# The whole-tree coverage run: every language counted from every suite.
#
#     make -f deps.mk -f coverage.mk coverage-all        (COV_DIR as for deps.mk)
#
# deps.mk's three coverage targets each count one language from that
# language's own tests: the crates from `cargo test`, the C extensions from
# their extension suites, lib/ from tests/run.tcl. But the Tcl suites drive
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
# table either way. tests/run.tcl takes the tree from TACO_EXT_DIR, falling
# back to ext-tcl9/ for what is not in it (the a/v three), which
# stay uninstrumented.

COV_ALL_TARGET := $(COV_DIR)/target-ext
COV_ALL_PROF   := $(COV_DIR)/rust/prof
COV_ALL_FFI_SO := $(COV_DIR)/ext/tackykeyring/libtacky_core.so
# The commit the run measured, for COV_DIR/RUN (tools/stats.py dates the
# README's coverage column by it). Named on the command line where git
# cannot see the repository, as in a worktree whose .git is outside the
# container: `make coverage-all COV_COMMIT=$(git rev-parse --short HEAD)`.
COV_COMMIT ?= $(shell git -C $(TACKY_DIR) describe --always --dirty 2>/dev/null)

.PHONY: coverage-all coverage-all-build coverage-all-run coverage-all-report

coverage-all: coverage-all-build coverage-all-run coverage-all-report

# The crates' own tests, then the extensions built against an instrumented
# FFI library: a target tree of its own, so the ordinary one keeps its
# uninstrumented objects.
coverage-all-build: $(LIBRESSL_LIB)
	rm -rf $(COV_DIR)/rust $(COV_DIR)/c $(COV_DIR)/tcl $(COV_DIR)/ext
	mkdir -p $(COV_ALL_PROF) $(COV_DIR)/c $(COV_DIR)/tcl
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	LLVM_PROFILE_FILE=$(COV_ALL_PROF)/cargo-%p-%m.profraw \
	    $(CARGO) test $(CARGO_WS) --workspace --features tacky-keyring/fast-kdf
	RUSTFLAGS='-C instrument-coverage' CARGO_TARGET_DIR=$(COV_DIR)/target \
	    $(CARGO) test $(CARGO_WS) --workspace --features tacky-keyring/fast-kdf \
	    --no-run --message-format=json 2>/dev/null \
	  | python3 -c 'import json,sys; [print(m["executable"]) for m in map(json.loads, sys.stdin) if m.get("reason") == "compiler-artifact" and m.get("executable") and m.get("profile", {}).get("test")]' \
	  > $(COV_DIR)/rust/objects.txt
	RUSTFLAGS='-C instrument-coverage' \
	LLVM_PROFILE_FILE=$(COV_ALL_PROF)/build-%p-%m.profraw \
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext \
	    CARGO_TARGET_DIR=$(COV_ALL_TARGET) \
	    TCLEXT_CFLAGS='$(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS))' \
	    TCLEXT_OPT='-O0 -g --coverage' $(COV_EXTS)
	@# Whatever the build itself ran (build scripts, a load check) is not a
	@# suite's work.
	rm -f $(COV_ALL_PROF)/build-*.profraw
	find $(COV_DIR)/ext -name '*.gcda' -delete

# The extension suites and Tacky's, all against the instrumented tree.
coverage-all-run: tls-test-server $(FAULT_SHIM)
	cd $(COV_DIR) && export LLVM_PROFILE_FILE=$(COV_ALL_PROF)/ext-%p-%m.profraw; \
	$(TCLSH9) $(abspath $(EXT_SRC))/tackykeyring/tests/test_tackykeyring.tcl $(COV_DIR)/ext/tackykeyring && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/tackykeyring/tests/test_tackykeyring_faults.tcl $(COV_DIR)/ext/tackykeyring && \
	$(TCLSH9) $(abspath $(EXT_SRC))/tackyxml/tests/test_tackyxml.tcl $(COV_DIR)/ext/tackyxml && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/tackyxml/tests/test_tackyxml_faults.tcl $(COV_DIR)/ext/tackyxml && \
	$(TCLSH9) $(abspath $(EXT_SRC))/tackytls/tests/test_tackytls.tcl $(COV_DIR)/ext/tackytls $(abspath $(TLS_TEST_SERVER)) && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/tackytls/tests/test_tackytls_faults.tcl $(COV_DIR)/ext/tackytls $(abspath $(TLS_TEST_SERVER)) && \
	$(TCLSH9) $(abspath $(EXT_SRC))/tackycore/tests/test_tackycore.tcl $(COV_DIR)/ext/tackycore && \
	$(FAULT_RUN) $(abspath $(EXT_SRC))/tackycore/tests/test_tackycore_faults.tcl $(COV_DIR)/ext/tackycore && \
	$(TCLSH9) $(abspath $(TCLCRYPTO_DIR))/tests/test_tclcrypto.tcl $(COV_DIR)/ext/tclcrypto && \
	$(MAKE) -C $(abspath $(TCLCRYPTO_DIR)) test-faults OUTDIR=$(COV_DIR)/ext/tclcrypto FAULTS=$(COV_DIR)/fault/tclcrypto \
	    $(TCLEXT_MAKE_FLAGS) 'OPT=-O0 -g --coverage' && \
	$(TCLSH9) $(abspath $(TACKYOMEMO_TCL))/tests/test_tackyomemo.tcl $(COV_DIR)/ext/tackyomemo
	@# A suite that fails still measures what it ran, and the instrumented
	@# tree is slower, so a timing test can lose under -j: the run is reported,
	@# not a gate (test-tacky is the gate).
	cd $(TACKY_DIR) && TACO_EXT_DIR=$(COV_DIR)/ext TACO_COVER=$(COV_DIR)/tcl \
	    LLVM_PROFILE_FILE=$(COV_ALL_PROF)/tcl-%p-%m.profraw \
	    $(TCLSH9) tests/run.tcl -j $(JOBS) || echo "coverage-all: some suites failed (above); the report counts what they ran"

# Two profiles, not one: the test binaries and the library are compiled
# apart, and merging their profiles drops a function either side counted
# differently (tools/cov-union.py says why). Each is exported over its own
# binaries and the two are unioned by line.
COV_ALL_IGNORE := '--ignore-filename-regex=(/\.cargo/|/rustc[-/]|/tests/|/target/)'

coverage-all-report:
	$(LLVM_PROFDATA) merge -sparse $(COV_ALL_PROF)/cargo-*.profraw -o $(COV_DIR)/rust/tests.profdata
	$(LLVM_PROFDATA) merge -sparse $(wildcard $(COV_ALL_PROF)/ext-*.profraw) $(wildcard $(COV_ALL_PROF)/tcl-*.profraw) \
	    -o $(COV_DIR)/rust/suites.profdata
	$(LLVM_COV) export -instr-profile=$(COV_DIR)/rust/tests.profdata $(COV_ALL_IGNORE) \
	    $$(sed -n '1p' $(COV_DIR)/rust/objects.txt) \
	    $$(sed -n '2,$$s/^/-object=/p' $(COV_DIR)/rust/objects.txt) \
	    > $(COV_DIR)/rust/tests.json
	$(LLVM_COV) export -instr-profile=$(COV_DIR)/rust/suites.profdata $(COV_ALL_IGNORE) \
	    $(COV_ALL_FFI_SO) > $(COV_DIR)/rust/suites.json
	python3 $(TACKY_DIR)/tools/cov-union.py $(COV_DIR)/rust/summary.json $(COV_DIR)/rust/missed.txt \
	    $(COV_DIR)/rust/tests.json $(COV_DIR)/rust/suites.json
	printf 'date %s\ncommit %s\n' "$$(date -u +%Y-%m-%d)" "$(COV_COMMIT)" > $(COV_DIR)/RUN
	@# gcov names a source as it was compiled: the standalone extensions'
	@# own Makefiles compile by bare name, so their directory is put back
	@# for the summary, and every extension's .gcov line files stay beside
	@# the objects.
	for e in $(COV_EXTS); do \
	    ( cd $(COV_DIR)/ext/$$e && $(GCOV) *.gcda ) 2>&1 \
	      | sed -E "s|^File '([^/']+\.c)'|File 'ext/$$e/\1'|" > $(COV_DIR)/c/$$e.gcov.txt || exit 1; \
	done
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

# ---- coverage-omemo: tacky-omemo's C library (src/*.c) -------------------
#
# The extension rebuilds above instrument tackyomemo.c only: the library it
# links, tacky-omemo/src, comes from OMEMO_BUILD's uninstrumented archive,
# so none of its lines were counted. This block builds the library -O0
# --coverage in a cmake tree of its own (COV_DIR/omemo), runs its ctest
# suite there, relinks COV_DIR/ext/tackyomemo/tackyomemo.so over that
# archive when the extension tree exists (so the binding suite and the Tcl
# suites that coverage-all-run starts write into the same objects), and
# gcov's the library's objects into c/omemo-lib.gcov.txt. coverage-all
# picks it up through the two prerequisites below: the build after the
# extensions are made and before the suites, the gcov before the summary.
# `make -f deps.mk -f coverage.mk coverage-omemo` alone is the ctest part.

OMEMO_COV_BUILD := $(COV_DIR)/omemo

.PHONY: coverage-omemo coverage-omemo-build coverage-omemo-report

coverage-omemo: coverage-omemo-build coverage-omemo-report

coverage-omemo-build: $(LIBOMEMO_BUILD)/src/libomemo-c.a $(LIBRESSL_LIB)
	rm -rf $(OMEMO_COV_BUILD)
	$(CMAKE) -S $(OMEMO_DIR) -B $(OMEMO_COV_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=Debug \
	    -DCMAKE_C_FLAGS='-O0 -g --coverage' -DCMAKE_EXE_LINKER_FLAGS=--coverage \
	    $(LIBRESSL_CMAKE_FLAGS) \
	    -DLIBOMEMO_C_ARCHIVE=$(abspath $(LIBOMEMO_BUILD))/src/libomemo-c.a
	$(NINJA) -C $(OMEMO_COV_BUILD) -j $(JOBS)
	$(CTEST) --test-dir $(OMEMO_COV_BUILD) -j $(JOBS) --output-on-failure \
	    || echo "coverage-omemo: some ctest cases failed (above); the report counts what they ran"
	if [ -d $(COV_DIR)/ext/tackyomemo ]; then \
	    $(CC) $(subst -O2,-O0 -g --coverage,$(TCLEXT_CFLAGS)) -shared -I$(OMEMO_DIR)/include \
	        -o $(COV_DIR)/ext/tackyomemo/tackyomemo.so $(TACKYOMEMO_TCL)/tackyomemo.c \
	        $(subst $(OMEMO_BUILD)/,$(OMEMO_COV_BUILD)/,$(AOMEMO_LIBS)) $(TCL9_STUB) && \
	    rm -f $(COV_DIR)/ext/tackyomemo/*.gcda; \
	fi

coverage-omemo-report:
	mkdir -p $(COV_DIR)/c
	( cd $(OMEMO_COV_BUILD)/CMakeFiles/tacky-omemo.dir/src && $(GCOV) *.gcda ) \
	    > $(COV_DIR)/c/omemo-lib.gcov.txt 2>&1

coverage-all-run: coverage-omemo-build
coverage-all-report: coverage-omemo-report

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
	    case $$e in tclcrypto) src=$(TCLCRYPTO_DIR) ;; *) src=$(TACKY_DIR) ;; esac; \
	    ( cd $$src && $(GCOV) -t -o $(COV_DIR)/ext/$$e $(COV_DIR)/ext/$$e/*.gcda 2>/dev/null ) \
	      > $(COV_DIR)/c/$$e.lines.gcov || true; \
	done

# ---- coverage-embed: SQLCipher's provider, the libtacky shim, the launcher --
#
# Three files of ours that no extension suite measured:
#
#   ext/sqlite3/sqlcipher_libressl.c  the SQLCipher crypto provider every
#       keyed store runs on. The sqlite3 package is relinked into
#       $(COV_DIR)/ext/sqlite3 from the ordinary build's amalgamation and
#       tclsqlite.c objects (third-party, not counted) and the provider
#       compiled --coverage; tests/run.tcl takes it from there through
#       TACO_EXT_DIR like the other instrumented extensions, so every suite
#       that opens a store counts, and its own two run beside them
#       (test_sqlite3.tcl through SQL, test_provider.c through the table).
#   embed/tacky.c  the archive's C ABI, driven by tests/embed_host.c.
#   embed/launcher.c, embed/tackyd_static.c  the one-file executables' main
#       and registrations, through examples/tackyd-json/test.tcl against a
#       tackyd-json whose launcher is linked --coverage (a relink, the
#       interpreter archives are the ordinary ones). The WITH_TK compile of
#       launcher.c (tacky-tk) is not measured: its test runs the script
#       under the machine's wish9.0, not the binary.
#
# The last two are built by this repository's Makefile (it knows the
# archive's trees and flags), with this file included for the image rule
# below: COV_TACKY_FLAGS names the trees as build.mk's TACKY_MAKE_FLAGS and
# TACKY_FLAGS do (BUILDDIR, DEPSDIR, CARGO_TARGET_DIR, CARGO_PROFILE ...).
# Without it only the provider is measured. The archive is brought up to
# date first with the ordinary flags, so the instrumented sub-make relinks
# and never rebuilds a shared tree with --coverage.
#
#     make -f deps.mk -f coverage.mk coverage-embed COV_TACKY_FLAGS='BUILDDIR=... DEPSDIR=... CARGO_TARGET_DIR=...'
#
# coverage-all runs it too: the build after coverage-all-build, the gcov
# into $(COV_DIR)/c/embed-*.gcov.txt before its report.

COV_EMBED_DIR   := $(COV_DIR)/embed
COV_SQLITE3_DIR := $(COV_DIR)/ext/sqlite3
COV_TACKY_FLAGS ?=
COV_EMBED_MAKE = $(MAKE) -C $(TACKY_DIR) -f Makefile -f coverage.mk $(COV_TACKY_FLAGS) COV_DIR=$(COV_DIR)
COV_EMBED_VARS = EMBED_CFLAGS=--coverage 'CXX=$(CXX) --coverage' STRIP=0 \
    EMBED_HOST=$(COV_EMBED_DIR)/shim/embed_host EMBED_HOST_SHIM=$(COV_EMBED_DIR)/shim/embed_host_shim.o \
    EMBED_HOST_OBJ=$(COV_EMBED_DIR)/shim/embed_host.o \
    LAUNCHER_TCLSH=$(COV_EMBED_DIR)/launcher/launcher_tclsh TACKYD_STATIC_OBJ=$(COV_EMBED_DIR)/launcher/tackyd_static.o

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
	mkdir -p $(COV_SQLITE3_DIR) $(COV_EMBED_DIR)/shim $(COV_EMBED_DIR)/launcher
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -Wall -Wextra -Werror -O0 -g --coverage \
	    -c -o $(COV_SQLITE3_DIR)/sqlcipher_libressl.o $(abspath $(SQLITE3_PROVIDER))
	$(CC) -shared --coverage -o $(COV_SQLITE3_DIR)/sqlite3.so \
	    $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(COV_SQLITE3_DIR)/sqlcipher_libressl.o \
	    $(LIBRESSL_PREFIX)/lib/libcrypto.a $(TCL9_STUB) -lpthread -lm -ldl -Wl,--exclude-libs,ALL
	cp $(EXT_DIR)/sqlite3/pkgIndex.tcl $(COV_SQLITE3_DIR)/
ifneq (,$(strip $(COV_TACKY_FLAGS)))
	$(MAKE) -C $(TACKY_DIR) $(COV_TACKY_FLAGS) dist/libtacky.a
	$(COV_EMBED_MAKE) $(COV_EMBED_VARS) $(COV_EMBED_DIR)/shim/embed_host $(COV_EMBED_DIR)/launcher/tackyd-json
else
	@echo "coverage-embed: COV_TACKY_FLAGS is empty, so the shim and the launcher are not measured"
endif
	find $(COV_SQLITE3_DIR) $(COV_EMBED_DIR) -name '*.gcda' -delete

coverage-embed-run:
	$(TCLSH9) $(EXT_SRC)/sqlite3/tests/test_sqlite3.tcl $(COV_SQLITE3_DIR) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(COV_SQLITE3_DIR)/sqlcipher_libressl.o,$(COV_EMBED_DIR)/test_provider,--coverage)
	$(COV_EMBED_DIR)/test_provider
	if [ -x $(COV_EMBED_DIR)/shim/embed_host ]; then timeout 300 $(COV_EMBED_DIR)/shim/embed_host; fi
	if [ -x $(COV_EMBED_DIR)/launcher/tackyd-json ]; then \
	    $(TCLSH9) $(TACKY_DIR)/examples/tackyd-json/test.tcl $(COV_EMBED_DIR)/launcher/tackyd-json; fi
	@# The smoke test closes the daemon's stdin without waiting for it; its
	@# counts are written when it exits after `taco destroy`.
	for i in $$(seq 1 100); do pgrep -x tackyd-json >/dev/null || break; sleep 0.2; done

# The Makefile compiles embed/ by relative name, so a link beside the
# objects lets gcov find the sources and write the line files there.
coverage-embed-report:
	mkdir -p $(COV_DIR)/c
	for d in shim launcher; do ln -sfn $(abspath $(TACKY_DIR))/embed $(COV_EMBED_DIR)/$$d/embed; done
	( cd $(COV_SQLITE3_DIR) && $(GCOV) *.gcda ) > $(COV_DIR)/c/embed-sqlite3.gcov.txt 2>&1
	if ls $(COV_EMBED_DIR)/shim/*.gcda >/dev/null 2>&1; then \
	    ( cd $(COV_EMBED_DIR)/shim && $(GCOV) *.gcda ) > $(COV_DIR)/c/embed-shim.gcov.txt 2>&1; fi
	if ls $(COV_EMBED_DIR)/launcher/*.gcda >/dev/null 2>&1; then \
	    ( cd $(COV_EMBED_DIR)/launcher && $(GCOV) *.gcda ) > $(COV_DIR)/c/embed-launcher.gcov.txt 2>&1; fi
	@grep -h -A1 "^File '.*\(sqlcipher_libressl\|embed/[a-z_]*\)\.c'" $(COV_DIR)/c/embed-*.gcov.txt || true

# In the Makefile's context (COV_EMBED_MAKE): tackyd-json's image on the
# instrumented launcher, as the Makefile's dist/tackyd-json rule appends it.
ifdef LAUNCHER_TCLSH
$(COV_EMBED_DIR)/launcher/tackyd-json: $(LAUNCHER_TCLSH) $(TCL_STAMPS) $(TCLIMAGE)
	$(call tclimage,$@,$(LAUNCHER_TCLSH),0,lib examples/tackyd-json,examples/tackyd-json/tackyd-json.tcl,$(APP_EXCLUDE) test.tcl README.md)
endif

# ---- coverage-media (the a/v three) -----------------------------------
#
#     make -f deps.mk -f coverage.mk coverage-media      (MEDIA_BUILD as for deps.mk)
#
# tacky-media's own C: rtc-ma (audio), rtc-mv (video) and tcl/ (the
# libdatachannel binding), each configured by cmake the way deps.mk's media
# rules do it, in a tree of its own under COV_DIR/media with --coverage on
# our targets only (CMAKE_C_FLAGS is not forwarded to the bundled opus and
# libvpx, which stay Release; libdatachannel is the ordinary prefix). Built
# with the tests, installed into COV_DIR/ext/{rtc,rtcma,rtcmv} so
# tests/run.tcl's calls and media suites load the instrumented copies, and
# run through the three ctest suites (rtc-ma's `audible` left out, rtc-mv on
# RTCMV_CAMERA=test) and test-media's load check. gcov over every object the
# extensions and the tests link (not the *_static archives, which nothing
# runs) writes COV_DIR/c/media-<tree>.gcov.txt, a never-run source counting
# as 0% rather than missing. coverage-all builds and runs these before its
# Tcl suites and reports them with the rest.

COV_MEDIA := $(COV_DIR)/media
COV_MEDIA_TREES := rtc rtcma rtcmv
COV_MEDIA_CMAKE := -G Ninja -DCMAKE_BUILD_TYPE=Release \
    '-DCMAKE_C_FLAGS_RELEASE=-O0 -g -DNDEBUG' -DCMAKE_C_FLAGS=--coverage \
    -DCMAKE_EXE_LINKER_FLAGS=--coverage -DCMAKE_MODULE_LINKER_FLAGS=--coverage \
    -DCMAKE_SHARED_LINKER_FLAGS=--coverage \
    -DCMAKE_PREFIX_PATH=$(RTC_PREFIX) -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON

.PHONY: coverage-media coverage-media-build coverage-media-run coverage-media-report

coverage-media: coverage-media-build coverage-media-run coverage-media-report
	python3 $(TACKY_DIR)/tools/stats.py coverage $(COV_DIR) $(TACKY_DIR)

coverage-media-build: $(RTC_PREFIX)/lib/cmake/LibDataChannel/LibDataChannelConfig.cmake $(OPUS_SRC)/CMakeLists.txt $(VPX_SRC)/configure
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTC_TCL_SRC) -B $(COV_MEDIA)/rtc $(COV_MEDIA_CMAKE) \
	    -DRTC_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTC_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTC_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN'
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMA_SRC) -B $(COV_MEDIA)/rtcma $(COV_MEDIA_CMAKE) \
	    -DRTCMA_BUILD_TCL=ON -DRTCMA_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMA_BUNDLE_OPUS=ON -DRTCMA_OPUS_SOURCE_DIR=$(OPUS_SRC) \
	    -DRTCMA_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMA_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	$(RTC_CMAKE_ENV) $(CMAKE) -S $(RTCMV_SRC) -B $(COV_MEDIA)/rtcmv $(COV_MEDIA_CMAKE) \
	    -DRTCMV_CORE_ONLY=OFF -DRTCMV_BUILD_TCL=ON -DRTCMV_BUNDLE_LIBDATACHANNEL=OFF \
	    -DRTCMV_BUNDLE_LIBVPX=ON -DRTCMV_LIBVPX_SOURCE_DIR=$(VPX_SRC) \
	    -DRTCMV_LIBVPX_TARGET=$(VPX_TARGET) \
	    -DRTCMV_TCL_INCLUDE_DIR=$(TCL9_INCLUDE) -DRTCMV_TCL_STUB_LIBRARY=$(TCL9_STUB) \
	    '-DCMAKE_INSTALL_RPATH=$$ORIGIN/../rtc'
	for t in $(COV_MEDIA_TREES); do $(RTC_CMAKE_ENV) $(NINJA) -C $(COV_MEDIA)/$$t -j $(JOBS) || exit 1; done
	rm -rf $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	mkdir -p $(COV_DIR)/ext/rtc $(COV_DIR)/ext/rtcma $(COV_DIR)/ext/rtcmv
	cp -a $(RTC_PREFIX)/lib/libdatachannel.so* $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtc/tcl/rtc.so $(COV_MEDIA)/rtc/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtc/
	cp $(COV_MEDIA)/rtcma/tcl/rtcma.so $(COV_MEDIA)/rtcma/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcma/
	cp $(COV_MEDIA)/rtcmv/tcl/rtcmv.so $(COV_MEDIA)/rtcmv/tcl/pkgIndex.tcl $(COV_DIR)/ext/rtcmv/
	find $(COV_MEDIA) -name '*.gcda' -delete

# A failing test still measures what it ran: reported, not a gate
# (test-media-audio and test-media-video are).
coverage-media-run:
	cd $(COV_MEDIA) && $(RTC_TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtc --output-on-failure -j $(JOBS) \
	    || echo "coverage-media: rtc ctest failed (above)"
	cd $(COV_MEDIA) && $(RTC_TEST_LDPATH) $(CTEST) --test-dir $(COV_MEDIA)/rtcma -LE audible --output-on-failure -j $(JOBS) \
	    || echo "coverage-media: rtcma ctest failed (above)"
	cd $(COV_MEDIA) && $(RTC_TEST_LDPATH) RTCMV_CAMERA=test $(CTEST) --test-dir $(COV_MEDIA)/rtcmv --output-on-failure -j $(JOBS) \
	    || echo "coverage-media: rtcmv ctest failed (above)"
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) EXT_DIR=$(COV_DIR)/ext test-media \
	    || echo "coverage-media: test-media failed (above)"

coverage-media-report:
	mkdir -p $(COV_DIR)/c
	for t in $(COV_MEDIA_TREES); do \
	    rm -rf $(COV_MEDIA)/gcov-$$t && mkdir -p $(COV_MEDIA)/gcov-$$t && \
	    ( cd $(COV_MEDIA)/gcov-$$t && find $(COV_MEDIA)/$$t -name '*.gcno' -not -path '*_static.dir/*' \
	        -not -path '*/_opus/*' -not -path '*/_vpx/*' | sort | xargs $(GCOV) -p ) \
	      > $(COV_DIR)/c/media-$$t.gcov.txt 2>&1 || exit 1; \
	done

# In coverage-all: built and run after coverage-all-build (which clears
# COV_DIR/ext) and before the Tcl suites, reported before the summary.
coverage-all-run: coverage-media-build coverage-media-run
coverage-all-report: coverage-media-report
