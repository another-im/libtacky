# mk/rust.mk -- the four Rust crates libtacky builds: the keyring
# (tacky-keyring), the stream core (tacky-core, whose `ffi` module is the C
# ABI every host links), tacky-crypto and the OMEMO ratchet (tacky-omemo).
# None is a Cargo workspace member; each builds by its own manifest into the
# one shared CARGO_TARGET_DIR. Reached only through mk/floor.mk, after its
# own variables and before mk/ext.mk, whose extensions link these archives.

# No crate here is a Cargo workspace member: since the restructure of
# 2026-10-07 there is no root Cargo.toml, and each crate is its own
# workspace root (every Cargo.toml says so). Every cargo call names its own
# crate's manifest (cargo-in, below); the target tree is CARGO_TARGET_DIR,
# shared by all four crates and exported absolute so the extension and
# archive rules and cargo agree on it wherever make runs.
# --locked on every cargo call: each crate's Cargo.lock is its pin, and a
# manifest edit that would re-resolve it inside a build (the gate's
# included) is an error rather than a lockfile quietly rewritten (the
# 2026-09-29 review, M5). CARGO_LOCKED= for the one run that means to
# update it.
CARGO_LOCKED  ?= --locked
# cargo-in: $(call cargo-in,DIR) -> --manifest-path DIR/Cargo.toml plus
# --locked, for one crate's own cargo calls.
cargo-in       = --manifest-path $(1)/Cargo.toml $(CARGO_LOCKED)

# The four crates are directories of this repository (plain directories with
# their history since 2026-09-29, ARCHITECTURE.md §9.1): the keyring (what
# remains of the storage crate since Tcl took SQLite, LOCALSTORE.md) and the
# core, the stream core whose `ffi` module (src/ffi/, the crate
# another-xmpp-ffi until then) is the C ABI every host links, one Rust
# library: libtacky_core.a and libtacky_core.so. The XMPP session was the
# crate tacky-xmpp until 2026-10-07; it is Tcl's now (lib/taco/session).
TACKY_KEYRING_DIR := $(TACKY_DIR)/tacky-keyring
TACKY_CORE_DIR    := $(TACKY_DIR)/tacky-core
TACKY_CORE_CARGO     := $(call cargo-in,$(TACKY_CORE_DIR))
TACKY_KEYRING_CARGO  := $(call cargo-in,$(TACKY_KEYRING_DIR))
FFI_DIR           := $(TACKY_CORE_DIR)

# The C ABI header, generated from the Rust by `headers` and checked in.
FFI_HEADER    := $(FFI_DIR)/include/tacky_ffi.h

# tacky-crypto is a workspace of its own too (its Cargo.toml says why), and
# builds into the same CARGO_TARGET_DIR, always in release whatever
# CARGO_PROFILE says: SQLCipher runs 256,000 rounds of PBKDF2 on every
# passphrase open, a second in a debug build.
TACKY_CRYPTO_DIR  := $(TACKY_DIR)/tacky-crypto
TACKY_CRYPTO_CARGO   := $(call cargo-in,$(TACKY_CRYPTO_DIR))

# CARGO_PROFILE picks the Rust build the extensions and the archive link:
# debug for iteration, release for a shippable _build/ext/ and libtacky.a.
CARGO_PROFILE ?= debug
CARGO_TARGET_DIR ?= $(TACKY_DIR)/_build/target
override CARGO_TARGET_DIR := $(abspath $(CARGO_TARGET_DIR))
export CARGO_TARGET_DIR
RUST_TARGET   := $(CARGO_TARGET_DIR)/$(CARGO_PROFILE)
CARGO_FLAGS   := $(if $(filter release,$(CARGO_PROFILE)),--release,)

# tacky-crypto's static library and what a link of it needs beside libc (its
# `--print native-static-libs`, less what every link has).
TACKY_CRYPTO_A    := $(CARGO_TARGET_DIR)/release/libtacky_crypto.a
TACKY_CRYPTO_LIBS := $(TACKY_CRYPTO_A) -lpthread -ldl -lm

RUST_FFI_SO   := $(RUST_TARGET)/libtacky_core.so
RUST_FFI_SRCS := $(wildcard $(TACKY_CORE_DIR)/src/*.rs $(TACKY_CORE_DIR)/src/*/*.rs $(TACKY_CORE_DIR)/src/*/*/*.rs) \
                 $(wildcard $(TACKY_KEYRING_DIR)/src/*.rs) \
                 $(TACKY_CORE_DIR)/Cargo.toml $(TACKY_KEYRING_DIR)/Cargo.toml \
                 $(TACKY_CORE_DIR)/Cargo.lock

$(RUST_TARGET)/libtacky_core.a $(RUST_FFI_SO) &: $(RUST_FFI_SRCS)
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS)

# tacky-omemo is a workspace root of its own (tacky-omemo/
# Cargo.toml), with tacky-crypto beside it by path, which cargo builds along
# into the same archive; hence its own manifest and lock, but the one shared
# CARGO_TARGET_DIR, not a target tree of its own. Always release: a debug
# ratchet is slow enough to matter to the suites, and there is no debug
# build of it anyone steps through from here.
TACKY_OMEMO_DIR        := $(TACKY_DIR)/tacky-omemo
TACKY_OMEMO_A          := $(CARGO_TARGET_DIR)/release/libtacky_omemo.a
TACKY_OMEMO_SRCS       := $(wildcard $(TACKY_OMEMO_DIR)/src/*.rs $(TACKY_DIR)/tacky-crypto/src/*.rs) \
                      $(TACKY_OMEMO_DIR)/Cargo.toml $(TACKY_OMEMO_DIR)/Cargo.lock $(TACKY_DIR)/tacky-crypto/Cargo.toml

$(TACKY_OMEMO_A): $(TACKY_OMEMO_SRCS)
	$(CARGO) build --manifest-path $(TACKY_OMEMO_DIR)/Cargo.toml $(CARGO_LOCKED) --release --lib
	touch $@

.PHONY: rust tacky-crypto tls-test-server stream-relay test-rust test-rust-full \
        headers check-headers check-native-neutral doc

## rust: the keyring and core crates (the core is the stream core and the C ABI)
##   Pure Rust and rustls: nothing here reads the LibreSSL prefix since the
##   storage crate went (2026-09-29). Each by its own manifest: neither is a
##   Cargo workspace member.
rust:
	$(CARGO) build $(TACKY_KEYRING_CARGO)
	$(CARGO) build $(TACKY_CORE_CARGO)

## tacky-crypto: the crypto crate's static library, release -> $(TACKY_CRYPTO_A)
##   What the tackycrypto package and SQLCipher's provider link. The OMEMO
##   ratchet takes the same crate by path and builds it into its own archive
##   (TACKY_OMEMO_A below), so it does not depend on this one.
tacky-crypto: $(TACKY_CRYPTO_A)

$(TACKY_CRYPTO_A): $(wildcard $(TACKY_CRYPTO_DIR)/src/*.rs) $(TACKY_CRYPTO_DIR)/Cargo.toml $(TACKY_CRYPTO_DIR)/Cargo.lock
	$(CARGO) build $(TACKY_CRYPTO_CARGO) --release --lib

## tls-test-server: the HTTPS peer of the tackytls and tackyhttp suites (the
##   latter is tests/taco/test_tackyhttp.tcl, lib/http's)
##   (tacky-core/examples/tls_test_server.rs) -> $(TLS_TEST_SERVER). Run as
##   `tls-test-server --cert PEM`: it writes its certificate to PEM, prints
##   `port N`, and exits when its stdin ends.
TLS_TEST_SERVER := $(RUST_TARGET)/examples/tls-test-server
tls-test-server:
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) --example tls-test-server

## stream-relay: the stream core's TLS and WebSocket relay
##   (tacky-core/examples/stream_relay.rs) -> $(STREAM_RELAY): the
##   server end of the tacky::stream suites (`--echo`) and the TLS in front of
##   the Tcl peer (`--peer HOST:PORT`). Run as `stream-relay --mode
##   plain|starttls|direct|ws|wss (--echo | --peer HOST:PORT) [--cert PEM]`:
##   it prints `port N` and exits when its stdin ends.
STREAM_RELAY := $(RUST_TARGET)/examples/stream-relay
stream-relay:
	$(CARGO) build $(TACKY_CORE_CARGO) $(CARGO_FLAGS) --example stream-relay

## test-rust: the short suite -- all four crates, each by its own manifest
##   (none is a Cargo workspace member), with the keyring crate's key
##   derivation at the test cost (`fast-kdf`: Argon2id 8 MiB x 1 instead of
##   64 MiB x 3, which in a debug build is a second per derivation and dozens of
##   derivations per suite). tacky-omemo's `oracle` feature holds it against
##   the vendored picomemo, so its suite needs a C compiler (the build images
##   have one). Every code path runs; only a guess is cheaper. The gate runs
##   this one.
## test-rust-full: the same at the shipped cost. Run it for a change to the
##   keyring, the backups, the portable backup or the Argon2 parameters -- what
##   would break a file a shipped build wrote -- and before a release.
##   tacky-omemo keeps `oracle`: the interop suite is the point of running it.
test-rust:
	$(CARGO) test $(TACKY_KEYRING_CARGO) --features fast-kdf
	$(CARGO) test $(TACKY_CORE_CARGO) --features tacky-keyring/fast-kdf
	$(CARGO) test $(TACKY_CRYPTO_CARGO)
	$(CARGO) test $(call cargo-in,$(TACKY_OMEMO_DIR)) --features oracle

test-rust-full:
	$(CARGO) test $(TACKY_KEYRING_CARGO)
	$(CARGO) test $(TACKY_CORE_CARGO)
	$(CARGO) test $(TACKY_CRYPTO_CARGO)
	$(CARGO) test $(call cargo-in,$(TACKY_OMEMO_DIR)) --features oracle

## headers: regenerate tacky-core/include/tacky_ffi.h with cbindgen
##   The C ABI header is derived from the Rust doc comments and signatures,
##   never edited. ext/*/*.h only forward to it. cbindgen is handed the
##   crate's own directory (no Cargo workspace to look for since 2026-10-07)
##   and its name.
## cbindgen: the pinned cbindgen (CBINDGEN_VER), `cargo install --locked` into
##   CBINDGEN_ROOT (CARGO_HOME, else ~/.cargo) when it is not there: another
##   version formats the header differently, so the check is only
##   reproducible against this one. The build images carry none; the gate's
##   cargo home keeps the one this installs (build-linux/.cargo).
CBINDGEN_VER  := 0.29.4
CBINDGEN_ROOT ?= $(if $(CARGO_HOME),$(CARGO_HOME),$(HOME)/.cargo)
CBINDGEN      ?= $(CBINDGEN_ROOT)/bin/cbindgen
.PHONY: cbindgen check-cbindgen
cbindgen: $(CBINDGEN)

$(CBINDGEN):
	$(CARGO) install --locked --version $(CBINDGEN_VER) --root $(CBINDGEN_ROOT) cbindgen

check-cbindgen: $(CBINDGEN)
	@v=$$($(CBINDGEN) --version 2>/dev/null); [ "$$v" = "cbindgen $(CBINDGEN_VER)" ] || { \
	   echo "$(CBINDGEN) is '$$v', not cbindgen $(CBINDGEN_VER): the header would be formatted by another version" >&2; \
	   echo "  CBINDGEN= a $(CBINDGEN_VER), or make cbindgen CBINDGEN_ROOT=<dir>" >&2; exit 1; }

headers: check-cbindgen
	mkdir -p $(dir $(FFI_HEADER))
	$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output $(FFI_HEADER) $(FFI_DIR)

## check-headers: fail if a checked-in C header no longer matches the Rust:
##   tacky_ffi.h against what the pinned cbindgen generates, the
##   hand-written tacky_stream.h against the `extern "C" fn tacky_stream_*`
##   and `tacky_xml_*` it declares (tools/check-core-header.py: the
##   functions both ways, every parameter's and return's C type), and the
##   two headers compiled together as C11 with -Werror. embed/tacky.h is C over C
##   (embed/tacky.c includes it, and tests/embed_host.c compiles against it),
##   so its compiler is its check.
check-headers: check-cbindgen
	@$(CBINDGEN) --config $(FFI_DIR)/cbindgen.toml --crate tacky-core --output .ffi-header.tmp $(FFI_DIR) 2>/dev/null; \
	if cmp -s .ffi-header.tmp $(FFI_HEADER); then rm -f .ffi-header.tmp; echo "$(FFI_HEADER) is up to date"; \
	else diff -u $(FFI_HEADER) .ffi-header.tmp | head -40; rm -f .ffi-header.tmp; \
	     echo "$(FFI_HEADER) is stale: run 'make headers'" >&2; exit 1; fi
	@python3 $(TACKY_DIR)/tools/check-core-header.py $(FFI_DIR)/include/tacky_stream.h $(FFI_DIR)/src
	@printf '#include "tacky_ffi.h"\n#include "tacky_stream.h"\n' | \
	 $(CC) -std=c11 -Wall -Wextra -Wpedantic -Werror -fsyntax-only -I$(FFI_DIR)/include -x c - && \
	 echo "tacky_ffi.h and tacky_stream.h compile as C11 with -Werror"

## check-native-neutral: nothing under a tacky-*/ directory knows Tcl: no
##   file includes tcl.h or tk.h or names a Tcl_ or Tk_ identifier, and no
##   Rust, C or TOML source names a path under ext/ or lib/, comments
##   included (a README may point to the bindings). What is Tcl lives in
##   ext/ and lib/. The submodules (.gitmodules) are other repositories,
##   under their own rules; nothing else is left out (tacky-media/webrtc has
##   no Tcl since the media merge, and the old C OMEMO glue over libomemo-c
##   went with the ratchet's arrival).
check-native-neutral:
	@cd $(TACKY_DIR) && \
	 prune=$$(for d in $$(sed -n 's/^[[:space:]]*path = //p' .gitmodules); do \
	          printf -- '-path %s -prune -o ' "$$d"; done); \
	 files=$$(find $$(ls -d tacky-*/ | sed 's:/$$::') $$prune -type f -print); \
	 hits=$$( { printf '%s\n' $$files | xargs -r grep -InE '#[[:space:]]*include[[:space:]]*[<"]([^>"]*/)?(tcl|tk)\.h[>"]|\b(Tcl|Tk)_[A-Za-z]'; \
	           printf '%s\n' $$files | grep -E '\.(rs|c|h|cc|cpp|hpp|toml)$$' | \
	             xargs -r grep -InE '(^|[^A-Za-z0-9_./-])(\.\./)*(ext|lib)/[A-Za-z_]'; } ); \
	 if [ -n "$$hits" ]; then printf '%s\n' "$$hits"; \
	     echo "check-native-neutral: a tacky-*/ directory must not know Tcl (tcl.h, Tcl_*, or a path into ext/ or lib/)" >&2; exit 1; fi; \
	 echo "check-native-neutral: nothing under a tacky-*/ directory knows Tcl"

## doc: API documentation for the two Rust crates (rustdoc, all features)
##   Neither is a Cargo workspace member, so this is two runs, one per
##   manifest, with the same flags. Warnings are errors: a broken intra-doc
##   link or an undocumented public item fails the build. Entry points
##   afterwards, under CARGO_TARGET_DIR:
##     doc/tacky_keyring/index.html
##     doc/tacky_core/index.html
##   The C side of the FFI is tacky-core/include/tacky_ffi.h,
##   generated from the same doc comments; `doc` checks it is current.
doc: check-headers
	RUSTDOCFLAGS="-D warnings" $(CARGO) doc $(TACKY_KEYRING_CARGO) --no-deps --all-features
	RUSTDOCFLAGS="-D warnings" $(CARGO) doc $(TACKY_CORE_CARGO) --no-deps --all-features
	@echo
	@echo "open $(CARGO_TARGET_DIR)/doc/tacky_keyring/index.html (keyring), .../tacky_core (the stream core and its C ABI, module ffi)"
