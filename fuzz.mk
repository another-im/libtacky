# Fuzzing and the ThreadSanitizer lane: two checks beside the gate, never in
# it (`make test` and `docker/in-image.sh all test REQUIRE=1` run neither).
#
#   make fuzz                     every target below, FUZZ_SECONDS each, at once
#   make fuzz-<target>            one of them (make fuzz-list names them)
#   make fuzz-build               build them all, run nothing
#   make fuzz-regress             replay every fuzz/regressions/<target>/ input
#   make fuzz-seeds               write the checked-in seed corpora again
#   make test-tsan                tacky-media's C tests under ThreadSanitizer
#
# Everything lands in FUZZ_DIR (_build/fuzz): bin/ the fuzzers,
# corpus/<target>/ what each found (seeded from the checked-in corpus, never
# written back into it), artifacts/<target>/ the crashes, leaks and timeouts libFuzzer saved, logs/
# each run's output. A finding is minimised by hand
# (`bin/<target> -minimize_crash=1 -runs=10000 <artifact>`) and kept in the
# target's fuzz/regressions/<target>/ beside its crate or library, which
# fuzz-regress replays.
#
# The toolchain is the image's and nothing is fetched: clang-19 with
# compiler-rt (libFuzzer, ASan, UBSan, TSan: docker/linux.Dockerfile's
# libclang-rt-19-dev), and the image's stable rustc (1.99.1 since 1.2.0; a
# newer LLVM than the clang's, which SanitizerCoverage's callbacks into
# libFuzzer do not mind; until then Debian's 1.85, LLVM 19), which has no
# -Zsanitizer and no cargo-fuzz. So a Rust target is
# a staticlib of its crate's fuzz/ package exporting `tacky_fuzz_<target>`,
# instrumented by SanitizerCoverage through LLVM's own flags
# (FUZZ_RUSTFLAGS: what cargo-fuzz passes, without its nightly-only
# -Zsanitizer), linked by clang -fsanitize=fuzzer,address under
# tools/fuzz/shim.c. Rust's own code is not ASan-instrumented (that needs
# -Zsanitizer=address and a nightly or bootstrap compiler); its heap is,
# through the interposed malloc, and every target is built with
# debug-assertions and overflow-checks, and panic=abort, so a panic, an
# overflow or a failed assertion is a crash libFuzzer reports. The C targets
# are built with ASan and UBSan (no recovery: the first report ends the run).

FUZZ_DIR       ?= $(abspath $(TACKY_DIR))/_build/fuzz
override FUZZ_DIR := $(abspath $(FUZZ_DIR))
FUZZ_SECONDS   ?= 60
# libFuzzer flags for every run: a hang of 25 s is a finding, so is 2 GiB.
FUZZ_FLAGS     ?= -timeout=25 -rss_limit_mb=2048 -print_final_stats=1
# Parallel jobs per target (libFuzzer -fork); 1 is one process.
FUZZ_FORK      ?= 1
FUZZ_CC        ?= clang-19
FUZZ_CFLAGS    ?= -g -O1 -fno-omit-frame-pointer -UNDEBUG \
                  -fsanitize=fuzzer,address,undefined -fno-sanitize-recover=all
FUZZ_TARGET_DIR := $(FUZZ_DIR)/target
FUZZ_RUSTFLAGS ?= -C debuginfo=1 -C force-frame-pointers=yes \
                  -C passes=sancov-module \
                  -C llvm-args=-sanitizer-coverage-level=4 \
                  -C llvm-args=-sanitizer-coverage-inline-8bit-counters \
                  -C llvm-args=-sanitizer-coverage-pc-table \
                  -C llvm-args=-sanitizer-coverage-trace-compares
# Named outright so RUSTFLAGS reach the target's crates and not the build
# scripts cargo compiles for the host (which would then need libFuzzer's
# coverage callbacks to link).
FUZZ_RUST_TRIPLE ?= x86_64-unknown-linux-gnu
# What a Rust staticlib needs from the system at the final link.
FUZZ_RUST_LIBS := -lpthread -ldl -lm -lgcc_s -lrt -lutil

# ---- the targets ----------------------------------------------------------
# Rust: <crate>_<what> (or <crate> alone, a crate with one target), the crate
# tacky-<crate>, the function tacky_fuzz_<target>.
# A protocol's targets only when the build carries it (protocols.mk):
# omemo_*, olm, openpgp, otr (tacky-otr's) and mtproto (tacky-mtproto's; both were
# crypto_otr and crypto_mtproto, tacky-crypto's, until 1.3).
FUZZ_RUST_TARGETS := \
    $(if $(PROTO_OMEMO),omemo_protobuf omemo_wire omemo_store omemo_session_record omemo_decrypt) \
    core_xml_reader core_xml_stream core_xml_element core_hostmeta core_srv core_ws \
    keyring_file keyring_envelope \
    crypto_ffi \
    $(if $(PROTO_OTR),otr) $(if $(PROTO_MTPROTO),mtproto) \
    $(if $(PROTO_OLM),olm) $(if $(PROTO_OPENPGP),openpgp) \
    $(if $(PROTO_LIVEKIT),livekit_signal livekit_frame)
# C: tacky-media/fuzz/fuzz_<target>.c, all of them against tacky-media's
# build tree (the `tacky-media` goal's: libdatachannel, Opus, libvpx).
FUZZ_C_TARGETS := rtcmv_rtp rtcmv_frame_reader rtcma_sdp rtcma_recv tacky_media_sdp
FUZZ_TARGETS   := $(FUZZ_RUST_TARGETS) $(FUZZ_C_TARGETS)

fuzz-crate  = tacky-$(firstword $(subst _, ,$(1)))
fuzz-home   = $(if $(filter $(1),$(FUZZ_C_TARGETS)),$(TACKY_MEDIA_DIR)/fuzz,$(abspath $(TACKY_DIR))/$(call fuzz-crate,$(1))/fuzz)
fuzz-lib    = $(FUZZ_TARGET_DIR)/$(FUZZ_RUST_TRIPLE)/release/lib$(subst -,_,$(call fuzz-crate,$(1)))_fuzz.a

.PHONY: fuzz fuzz-build fuzz-list fuzz-regress fuzz-rust-libs $(addprefix fuzz-,$(FUZZ_TARGETS)) \
        $(addprefix fuzz-build-,$(FUZZ_TARGETS))

## fuzz: every fuzz target for FUZZ_SECONDS (default 60) each, in parallel
##   (fuzz.mk; not part of the gate). fuzz-<target> runs one, fuzz-list
##   names them, fuzz-regress replays the kept reproducers
fuzz: $(addprefix fuzz-,$(FUZZ_TARGETS))

fuzz-build: $(addprefix fuzz-build-,$(FUZZ_TARGETS))

fuzz-list:
	@for t in $(FUZZ_TARGETS); do echo $$t; done

# The fuzz staticlibs, one cargo build each into the one target tree
# (cargo's lock on it serialises them). --locked --offline: each fuzz/
# Cargo.lock is its crate's with the fuzz package added, and every crate in
# it is in CARGO_HOME's registry already.
FUZZ_CRATES := $(sort $(foreach t,$(FUZZ_RUST_TARGETS),$(call fuzz-crate,$(t))))
fuzz-rust-libs:
	for c in $(FUZZ_CRATES); do \
	    RUSTFLAGS='$(FUZZ_RUSTFLAGS)' $(CARGO) build --release --locked --offline --target $(FUZZ_RUST_TRIPLE) \
	        --manifest-path $(abspath $(TACKY_DIR))/$$c/fuzz/Cargo.toml \
	        --target-dir $(FUZZ_TARGET_DIR) || exit 1; \
	done

# tacky-media's trees, as deps.mk's `tacky-media` leaves them.
FUZZ_MEDIA_INC := -I$(TACKY_MEDIA_DIR)/include -I$(TACKY_MEDIA_DIR)/src \
    -I$(TACKY_MEDIA_DIR)/rtc-ma/include -I$(TACKY_MEDIA_DIR)/rtc-ma/src \
    -I$(TACKY_MEDIA_DIR)/rtc-ma/src/speexdsp \
    -I$(TACKY_MEDIA_DIR)/rtc-mv/include -I$(TACKY_MEDIA_DIR)/rtc-mv/src \
    -I$(TACKY_MEDIA_RTCMA_TREE)/vendor/include -I$(TACKY_MEDIA_PREFIX)/include
FUZZ_LIBDC := -L$(TACKY_MEDIA_PREFIX)/lib -ldatachannel '-Wl,-rpath,$(TACKY_MEDIA_PREFIX)/lib'
FUZZ_RTCMA := $(TACKY_MEDIA_DIR)/rtc-ma/src
FUZZ_RTCMV := $(TACKY_MEDIA_DIR)/rtc-mv/src
FUZZ_SRC    = $(TACKY_MEDIA_DIR)/fuzz

# Each C target's sources and libraries.
FUZZ_C_rtcmv_rtp := -DRTCMV_LIBFUZZER $(TACKY_MEDIA_DIR)/rtc-mv/tests/test_rtp_fuzz.c \
    $(FUZZ_RTCMV)/rtcmv_rtp.c $(FUZZ_RTCMV)/rtcmv_log.c $(FUZZ_SRC)/rtcmv_clock.c -lm
FUZZ_C_rtcmv_frame_reader := $(FUZZ_SRC)/fuzz_rtcmv_frame_reader.c \
    $(FUZZ_RTCMV)/rtcmv_stream_reader.c $(FUZZ_RTCMV)/rtcmv_log.c -lm
FUZZ_C_rtcma_sdp := $(FUZZ_SRC)/fuzz_rtcma_sdp.c $(FUZZ_RTCMA)/rtcma_sdp.c
# speexdsp's jitter.c is compiled apart, with the definitions and -fwrapv
# rtc-ma's CMakeLists.txt gives it (its RTP timestamp arithmetic wraps on
# purpose): one compiler call for everything would hand -fwrapv to our own
# code and hide its signed overflows from UBSan.
FUZZ_C_rtcma_recv := $(FUZZ_SRC)/fuzz_rtcma_recv.c $(FUZZ_RTCMA)/rtcma_jitter.c $(FUZZ_RTCMA)/rtcma_sdp.c \
    $(FUZZ_RTCMA)/rtcma_log.c $(FUZZ_DIR)/obj/speex_jitter.o \
    $(TACKY_MEDIA_RTCMA_TREE)/vendor/lib/libopus.a $(FUZZ_LIBDC) -lpthread -lm
FUZZ_C_tacky_media_sdp := -DTACKY_MEDIA_BUILDING $(FUZZ_SRC)/fuzz_tacky_media_sdp.c \
    $(TACKY_MEDIA_DIR)/src/common.c \
    $(TACKY_MEDIA_RTCMA_TREE)/librtcma.a $(TACKY_MEDIA_RTCMA_TREE)/vendor/lib/libopus.a \
    $(TACKY_MEDIA_RTCMV_TREE)/librtcmv.a $(TACKY_MEDIA_RTCMV_TREE)/vendor/lib/libvpx.a \
    $(FUZZ_LIBDC) -lpthread -ldl -lm
FUZZ_C_NEEDS_MEDIA := rtcma_recv tacky_media_sdp

$(FUZZ_DIR)/obj/speex_jitter.o: $(FUZZ_RTCMA)/speexdsp/jitter.c
	mkdir -p $(@D)
	$(FUZZ_CC) $(filter-out -fsanitize=fuzzer%,$(FUZZ_CFLAGS)) -fsanitize=fuzzer-no-link,address,undefined \
	    -fwrapv -DFLOATING_POINT -DEXPORT= -DDISABLE_WARNINGS -I$(FUZZ_RTCMA)/speexdsp -c $< -o $@

# One target's build and run.
#   $(call fuzz-rules,TARGET)
define fuzz-rules
ifneq ($(filter $(1),$(FUZZ_RUST_TARGETS)),)
fuzz-build-$(1): fuzz-rust-libs
	mkdir -p $(FUZZ_DIR)/bin
	$(FUZZ_CC) -g -fsanitize=fuzzer,address -DFUZZ_TARGET=tacky_fuzz_$(1) \
	    $(abspath $(TACKY_DIR))/tools/fuzz/shim.c $(call fuzz-lib,$(1)) $(FUZZ_RUST_LIBS) \
	    -o $(FUZZ_DIR)/bin/$(1)
else
fuzz-build-$(1): $(if $(filter $(1),$(FUZZ_C_NEEDS_MEDIA)),tacky-media) $(if $(filter rtcma_recv,$(1)),$(FUZZ_DIR)/obj/speex_jitter.o)
	mkdir -p $(FUZZ_DIR)/bin
	$(FUZZ_CC) $(FUZZ_CFLAGS) $(FUZZ_MEDIA_INC) $(FUZZ_C_$(1)) -o $(FUZZ_DIR)/bin/$(1)
endif

# The corpus libFuzzer writes to is FUZZ_DIR's; the checked-in seeds are
# read beside it and never written. A dictionary is used when the target
# has one (fuzz/<target>.dict).
fuzz-$(1): fuzz-build-$(1)
	mkdir -p $(FUZZ_DIR)/corpus/$(1) $(FUZZ_DIR)/artifacts/$(1) $(FUZZ_DIR)/logs
	cd $(FUZZ_DIR)/artifacts/$(1) && $(FUZZ_DIR)/bin/$(1) $(FUZZ_FLAGS) \
	    -max_total_time=$(FUZZ_SECONDS) -artifact_prefix=$(FUZZ_DIR)/artifacts/$(1)/ \
	    $(if $(filter-out 1,$(FUZZ_FORK)),-fork=$(FUZZ_FORK) -ignore_crashes=1 -ignore_timeouts=1 -ignore_ooms=1) \
	    $(if $(wildcard $(call fuzz-home,$(1))/$(1).dict),-dict=$(call fuzz-home,$(1))/$(1).dict) \
	    $(FUZZ_DIR)/corpus/$(1) $(wildcard $(call fuzz-home,$(1))/corpus/$(1)) \
	    > $(FUZZ_DIR)/logs/$(1).log 2>&1; rc=$$$$?; \
	 tail -n 25 $(FUZZ_DIR)/logs/$(1).log; \
	 echo "fuzz-$(1): exit $$$$rc, log $(FUZZ_DIR)/logs/$(1).log"; exit $$$$rc
endef
$(foreach t,$(FUZZ_TARGETS),$(eval $(call fuzz-rules,$(t))))

# The checked-in seed corpora (tools/fuzz/seeds.py says where each comes
# from), written again: the fixtures' and the hand-made ones, the keyring
# files tacky-keyring itself writes, and rtc-mv's own RTP generator's.
.PHONY: fuzz-seeds
fuzz-seeds:
	python3 $(abspath $(TACKY_DIR))/tools/fuzz/seeds.py
	FUZZ_SEED_DIR=$(abspath $(TACKY_DIR))/tacky-keyring/fuzz/corpus/keyring_file \
	    $(CARGO) test --release --locked --offline \
	    --manifest-path $(abspath $(TACKY_DIR))/tacky-keyring/fuzz/Cargo.toml \
	    --target-dir $(FUZZ_DIR)/target-seeds -- --ignored seeds
	mkdir -p $(FUZZ_DIR)/obj $(TACKY_MEDIA_DIR)/fuzz/corpus/rtcmv_rtp
	$(CC) -O1 -I$(FUZZ_RTCMV) -I$(TACKY_MEDIA_DIR)/rtc-mv/include $(TACKY_MEDIA_DIR)/rtc-mv/tests/test_rtp_fuzz.c \
	    $(FUZZ_RTCMV)/rtcmv_rtp.c $(FUZZ_RTCMV)/rtcmv_log.c $(FUZZ_SRC)/rtcmv_clock.c -lm -o $(FUZZ_DIR)/obj/rtp_seeds
	$(FUZZ_DIR)/obj/rtp_seeds --emit-corpus $(TACKY_MEDIA_DIR)/fuzz/corpus/rtcmv_rtp

# Every kept reproducer, run once each by its target (a fixed bug's input
# passes; one whose bug is open still crashes, and says which), with
# TACKY_FUZZ_STRICT set: a harness that steps around an open finding so the
# fuzzing can go on past it checks it again here.
fuzz-regress: fuzz-build
	@fail=0; for t in $(FUZZ_TARGETS); do \
	    case " $(FUZZ_C_TARGETS) " in *" $$t "*) home=$(TACKY_MEDIA_DIR)/fuzz ;; \
	      *) home=$(abspath $(TACKY_DIR))/tacky-$${t%%_*}/fuzz ;; esac; \
	    [ -d $$home/regressions/$$t ] || continue; \
	    for f in $$home/regressions/$$t/*; do \
	        [ -f "$$f" ] || continue; \
	        if TACKY_FUZZ_STRICT=1 $(FUZZ_DIR)/bin/$$t -runs=1 "$$f" > $(FUZZ_DIR)/regress.log 2>&1; \
	        then echo "pass  $$t $${f##*/}"; \
	        else echo "FAIL  $$t $${f##*/}"; fail=1; fi; \
	    done; \
	 done; exit $$fail

# ---- ThreadSanitizer --------------------------------------------------------
## test-tsan: tacky-media's C tests (rtc-ma, rtc-mv and libtackymedia on the
##   datachannel backend) built and run under ThreadSanitizer, libdatachannel
##   itself built with it too, in TSAN_DIR (fuzz.mk; not part of the gate);
##   tacky-media's tsan.supp names the third-party reports suppressed
TSAN_DIR ?= $(abspath $(TACKY_DIR))/_build/tsan
override TSAN_DIR := $(abspath $(TSAN_DIR))
.PHONY: test-tsan
test-tsan: tacky-media-checkout $(LIBRESSL_LIB)
	$(TACKY_MEDIA_MAKE) test-tsan TSAN_DIR=$(TSAN_DIR)
