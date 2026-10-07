# mk/ext.mk -- the Tcl 9 extensions in _build/ext/: the sqlite3 package
# (SQLCipher over tacky-crypto), tackykeyring, tackycore, tackycrypto and
# tackyomemo, the fault shim their fault suites run under, and the load
# check (another-tacky) that puts them all on a tclsh's auto_path. Each
# extension's own suite sits beside the rules it tests. Reached only
# through mk/floor.mk, after mk/rust.mk, whose archives these extensions
# link, and before mk/media.mk, whose tackymedia binding lands in EXT_DIR
# beside them.

# Tcl extensions of our own (ROBOTS.md §7.1; ARCHITECTURE.md §9 for where
# each lives since 2026-09-29), all stubs-linked:
#   ext/<name>        the bindings of this repository's own components --
#                     tackycore (with its tackyxml and tackytls packages),
#                     tackykeyring -- over the FFI, and tackyomemo over the
#                     ratchet's, on the shared header layer in ext/common.h;
#   ext/tackycrypto   the `tackycrypto` package over tacky-crypto;
#   ext/sqlite3       the `sqlite3` Tcl package itself: SQLCipher's
#                     amalgamation and tclsqlite.c from the pinned tarball,
#                     with our tacky-crypto provider (LOCALSTORE.md §2);
#   ext/tackymedia    tackymedia::rtc, the binding of tacky-media's C
#                     ABI (tacky_media.h), for either backend (`media`), and
#                     tackymedia::view, the Tk viewer of a frame stream
#                     (datachannel's).

EXT_SRC         := $(TACKY_DIR)/ext
EXT_COMMON_H    := $(EXT_SRC)/common.h

EXT_DIR         := $(TACKY_DIR)/_build/ext

TCLEXT_CFLAGS := -std=c11 $(HARDEN_O2) -fPIC -fvisibility=hidden -DUSE_TCL_STUBS \
                 -I$(TCL9_INCLUDE) -Wall -Wextra -Werror

# SQLCipher (`sqlite3`), pinned the way LibreSSL is: the release tarball by
# version and checksum, fetched into SQLCIPHER_BUILD when missing (the
# superproject's tools/flatpak-sources.py stages it for the offline builds).
# It is the whole SQLite tree as SQLCipher forks it, so src/tclsqlite.c is in
# it and `make sqlite3.c` (a tclsh generates it: TCLSH9) produces the
# amalgamation with the codec. 4.14.0 is the release
# tacky-crypto/sqlcipher/sqlcipher_tacky.c was read against -- its provider
# table is that release's crypto.h -- and the amalgamation rule refuses another. The
# variables are named up here for the same reason LibreSSL's are: the
# Makefile's static rules list the amalgamation as a prerequisite.
SQLCIPHER_VER    := 4.14.0
SQLCIPHER_SHA256 := 67fb27e967a4a6968c0905691c89c908e7250dddc581b887c19ef981c737e473
SQLCIPHER_URL    := https://github.com/sqlcipher/sqlcipher/archive/refs/tags/v$(SQLCIPHER_VER).tar.gz
SQLCIPHER_BUILD  ?= $(TACKY_DIR)/_build/sqlcipher
override SQLCIPHER_BUILD := $(abspath $(SQLCIPHER_BUILD))
SQLCIPHER_TAR    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER).tar.gz
SQLCIPHER_SRC    := $(SQLCIPHER_BUILD)/sqlcipher-$(SQLCIPHER_VER)
SQLCIPHER_AMALG  := $(SQLCIPHER_SRC)/sqlite3.c
SQLCIPHER_TCLSRC := $(SQLCIPHER_SRC)/src/tclsqlite.c
SQLITE3_PROVIDER := $(TACKY_CRYPTO_DIR)/sqlcipher/sqlcipher_tacky.c
# What the amalgamation, tclsqlite.c and the provider are compiled with, in
# every build of the package (the shared object here, the static archives in
# the Makefile, native and cross); the wasm worker compiles the same two
# files without the codec and the provider (LOCALSTORE.md §2).
#   SQLITE_HAS_CODEC, TEMP_STORE=2, THREADSAFE=1, EXTRA_INIT/EXTRA_SHUTDOWN:
#     what SQLCipher 4.14 #errors without.
#   SQLCIPHER_CRYPTO_CUSTOM: our provider fills the table (no OpenSSL 3 EVP_MAC).
#   SQLITE_OMIT_CODEC_FROM_TCL: tclsqlite.c's `-key` option and `rekey`
#     method go; they keyed every `sqlite3 db` (an error log on each
#     plaintext open) and read the key into an int under Tcl 9 (an 8-byte
#     store into 4). The key is `PRAGMA key` / `PRAGMA rekey`, LOCALSTORE §2.
#   SQLCIPHER_OMIT_DEFAULT_LOGGING: nothing on stderr unless a connection
#     asks (`PRAGMA cipher_log_level`); the store reports a wrong key itself.
#   SQLITE_DQS=0: no double-quoted string literals. FTS5 for the history.
#   HAVE_STDINT_H: SQLCipher's xoshiro uses uint64_t and the amalgamation
#     includes <stdint.h> only when told (its own configure does).
SQLCIPHER_CFLAGS := -DSQLITE_HAS_CODEC -DSQLITE_TEMP_STORE=2 -DSQLITE_THREADSAFE=1 -DSQLITE_DQS=0 \
                    -DSQLITE_ENABLE_FTS5 \
                    -DSQLITE_EXTRA_INIT=sqlcipher_extra_init -DSQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown \
                    -DSQLCIPHER_CRYPTO_CUSTOM=sqlcipher_tacky_setup \
                    -DSQLITE_OMIT_CODEC_FROM_TCL -DSQLCIPHER_OMIT_DEFAULT_LOGGING -DHAVE_STDINT_H=1

.PHONY: sqlite3 sqlcipher-sources tackykeyring tackycore tackycrypto tackyomemo libtacky \
        test-sqlite3 test-tackykeyring test-tackycore test-tackycrypto test-tackyomemo

## sqlite3: the `sqlite3` Tcl package, SQLCipher over tacky-crypto -> _build/ext/sqlite3/
##   Tcl owns SQLite (the user's ruling, 2026-09-29; LOCALSTORE.md §2): the
##   SQLCipher amalgamation and its tclsqlite.c from the pinned tarball,
##   compiled with SQLCIPHER_CFLAGS and our provider
##   tacky-crypto/sqlcipher/sqlcipher_tacky.c against tacky_crypto.h, into one
##   shared object that depends on nothing but the Tcl stubs and the C
##   runtime (libtacky_crypto.a is linked in and its symbols hidden; Rust's
##   unwinder brings libgcc_s). The package version is the
##   amalgamation's SQLITE_VERSION, as tclsqlite.c provides it. Tcl's own
##   tarball ships a plain pkgs/sqlite3 (no codec); the interpreter build
##   leaves it out, and this is the only `sqlite3` package anywhere.
##   The key is `PRAGMA key = "x'<64 hex>'"`; `-key` is compiled out (see
##   SQLCIPHER_CFLAGS).
sqlite3: $(EXT_DIR)/sqlite3/sqlite3.so

## sqlcipher-sources: fetch and unpack SQLCipher and generate the amalgamation
##   without building the package (what the offline builds stage)
sqlcipher-sources: $(SQLCIPHER_AMALG)

$(SQLCIPHER_TAR):
	$(call fetch,$(SQLCIPHER_URL),$(SQLCIPHER_SHA256))

# configure is SQLCipher's autosetup: it wants a full tclsh path for the code
# generation, and the tempstore and fts5 switches only shape the Makefile it
# writes (which nothing here uses beyond `sqlite3.c`); the flags that matter
# are SQLCIPHER_CFLAGS at compile time. The version check is the provider's
# pin: a bump of SQLCIPHER_VER is a re-read of sqlcipher_tacky.c against
# the new crypto.h, not a silent layout mismatch.
# SQLCIPHER_TCLSH is the tclsh that runs the code generation: the machine's
# Tcl 9 here; the Makefile hands it the one mk/tcl.mk builds when the machine has
# none (a Flatpak SDK: the 2026-09-29 review, H2), and names that one as a
# prerequisite then.
SQLCIPHER_TCLSH ?= $(TCLSH9)
$(SQLCIPHER_AMALG): $(SQLCIPHER_TAR)
	rm -rf $(SQLCIPHER_SRC)
	tar xzf $(SQLCIPHER_TAR) -C $(SQLCIPHER_BUILD)
	cd $(SQLCIPHER_SRC) && ./configure --with-tclsh=$$(command -v $(SQLCIPHER_TCLSH)) \
	    --with-tempstore=yes --fts5 > configure.log
	$(MAKE) -C $(SQLCIPHER_SRC) sqlite3.c > $(SQLCIPHER_SRC)/amalgamation.log
	@grep -q '^#define CIPHER_VERSION_NUMBER $(SQLCIPHER_VER)$$' $@ || { \
	    echo "sqlcipher: $@ is not SQLCipher $(SQLCIPHER_VER); tacky-crypto/sqlcipher/sqlcipher_tacky.c is written against that release's crypto.h"; \
	    rm -f $@; exit 1; }

SQLITE3_TCL9_OBJ := $(SQLCIPHER_BUILD)/tcl9
# -std=c11 -O2 -fPIC and the Tcl stubs as TCLEXT_CFLAGS, without its
# -Wall -Wextra -Werror (the amalgamation is not ours to make warning-free)
# and without -fvisibility=hidden for tclsqlite.c, whose Sqlite3_Init is
# declared with Tcl's EXTERN (plain `extern` for a stubs build) and has to
# stay exported; the amalgamation and the provider are hidden, and the
# linker hides everything from the archives (--exclude-libs), so the .so
# exports the package's entry points and nothing of tacky-crypto.
SQLITE3_CFLAGS := -std=c11 $(HARDEN_O2) -fPIC -DUSE_TCL_STUBS -I$(TCL9_INCLUDE) -I$(SQLCIPHER_SRC) \
                  -I$(TACKY_CRYPTO_DIR)/include $(SQLCIPHER_CFLAGS)

$(EXT_DIR)/sqlite3/sqlite3.so: $(SQLCIPHER_AMALG) $(SQLITE3_PROVIDER) $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(TACKY_CRYPTO_A)
	mkdir -p $(EXT_DIR)/sqlite3 $(SQLITE3_TCL9_OBJ)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -c -o $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLCIPHER_AMALG)
	$(CC) $(SQLITE3_CFLAGS) -c -o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLCIPHER_TCLSRC)
	$(CC) $(SQLITE3_CFLAGS) -fvisibility=hidden -Wall -Wextra -Werror -c -o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o $(SQLITE3_PROVIDER)
	$(CC) -shared -o $@ $(SQLITE3_TCL9_OBJ)/sqlite3.o $(SQLITE3_TCL9_OBJ)/tclsqlite.o $(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o \
	    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL
	printf 'package ifneeded sqlite3 %s [list load [file join $$dir sqlite3[info sharedlibextension]] Sqlite3]\n' \
	    "$$(sed -n 's/^#define SQLITE_VERSION *"\([^"]*\)".*/\1/p' $(SQLCIPHER_AMALG))" \
	    > $(EXT_DIR)/sqlite3/pkgIndex.tcl

## tackykeyring: the `tackykeyring` Tcl 9 extension over tacky-keyring -> _build/ext/tackykeyring/
##   The keyring's C ABI (tacky_keyring_call: one stateless JSON call per
##   method, LOCALSTORE.md §3) as a Tcl command. See ext/tackykeyring/
##   tackykeyring.c and tacky-core/src/ffi/keyring.rs. Replaces
##   tackystorage (2026-09-29): the store itself is the sqlite3 package.
##
##   The Rust-backed extensions (tackykeyring, tackycore) link ONE shared copy of the FFI
##   crate, the cdylib cargo already emits, kept beside tackykeyring.so with an
##   $ORIGIN RUNPATH. Statically linking the .a into each .so gave the process
##   two copies of the Rust library, and a handle boxed by one was read
##   through the other's layout: a segfault the first time a session took -store.
##   The bundled libtacky.a build merges the .a once and has no such split.
tackykeyring: $(EXT_DIR)/tackykeyring/tackykeyring.so

$(EXT_DIR)/tackykeyring/libtacky_core.so: $(RUST_FFI_SO)
	mkdir -p $(EXT_DIR)/tackykeyring
	cp -f $< $@

# The C ABI header the Rust-backed extensions include is checked in
# and not a prerequisite here: naming it would run `headers` (cbindgen, which
# the build images lack) whenever a .rs file is newer, and `check-headers` is
# the guard that it matches the Rust.
# lib/keyring/pkgIndex.tcl registers the *static* package and is inert outside a
# zipfs image, so a checkout needs an index of its own -- as every other
# extension here has (the one tackystorage lacked until 2026-09-18, when a
# `make clean && make all` could not produce a loadable tree).

$(EXT_DIR)/tackykeyring/tackykeyring.so: $(EXT_SRC)/tackykeyring/tackykeyring.c $(EXT_SRC)/tackykeyring/tackykeyring.h $(EXT_COMMON_H) $(EXT_DIR)/tackykeyring/libtacky_core.so
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(EXT_SRC)/tackykeyring -o $@ $(EXT_SRC)/tackykeyring/tackykeyring.c \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN'
	printf 'package ifneeded tackykeyring 0.1 [list load [file join $$dir tackykeyring[info sharedlibextension]] Tackykeyring]\n' \
	    > $(EXT_DIR)/tackykeyring/pkgIndex.tcl

## tackycore: the `tackycore` Tcl 9 extension, the binding of tacky-core -> _build/ext/tackycore/
##   One shared object, three packages from its one Init (ext/tackycore/):
##   `tackycore`, the stream core's connections (`tacky::stream`, over
##   tacky_stream.h, the elements crossing as the C view view.c reads and
##   builds, the events delivered on the Tcl event loop); `tackyxml`, the XML
##   fragments (tacky::xml::parse / tacky::xml::write: the XML a stanza
##   carries, over tacky_xml_*); `tackytls`, TLS as a Tcl
##   stacked channel (tacky::tls::import/socket/handshake/status,
##   HTTP-TCL.md §2) over the sans-io rustls object, the transport of
##   lib/http's https with the XMPP connection's roots. The last two
##   were extensions of their own until 2026-10-07. The C ABI (tacky_stream_*,
##   tacky_xml_*, tacky_tls_*) is in the same shared Rust library as
##   tackykeyring (RUNPATH $ORIGIN/../tackykeyring), headers
##   tacky-core/include/tacky_stream.h and tacky_ffi.h.
TACKYCORE_SRCS := $(addprefix $(EXT_SRC)/tackycore/,tackycore.c tackyxml.c tackytls.c view.c)
tackycore: $(EXT_DIR)/tackycore/tackycore.so

$(EXT_DIR)/tackycore/tackycore.so: $(TACKYCORE_SRCS) $(EXT_SRC)/tackycore/tackycore.h $(EXT_SRC)/tackycore/view.h \
                                   $(FFI_DIR)/include/tacky_stream.h $(FFI_DIR)/include/tacky_ffi.h $(EXT_COMMON_H) \
                                   $(EXT_DIR)/tackykeyring/libtacky_core.so
	mkdir -p $(EXT_DIR)/tackycore
	$(CC) $(TCLEXT_CFLAGS) -shared -o $@ $(TACKYCORE_SRCS) \
	    -L$(EXT_DIR)/tackykeyring -ltacky_core $(TCL9_STUB) '-Wl,-rpath,$$ORIGIN/../tackykeyring'
	printf 'package ifneeded %s 0.1 [list load [file join $$dir tackycore[info sharedlibextension]] Tackycore]\n' \
	    tackycore tackyxml tackytls > $(EXT_DIR)/tackycore/pkgIndex.tcl

## tackycrypto: the `tackycrypto` Tcl 9 package over tacky-crypto -> _build/ext/tackycrypto/
##   ext/tackycrypto/tackycrypto.c: the push envelope's X25519/HKDF-SHA256/
##   AES-256-GCM, the boxes, AEAD, random bytes, XEP-0158's hashcash, digests,
##   HMAC, PBKDF2 and a constant-time comparison, bytes in and bytes out, with
##   libtacky_crypto.a linked in and its symbols hidden, so the .so depends
##   only on the Tcl stubs and the C runtime (libgcc_s for Rust's unwinder).
##   Named `tackycrypto` until 2026-10-07 (ext/tackycrypto over LibreSSL;
##   `axcrypto` over the FFI's Rust crypto until 2026-09-29): push.tcl,
##   register.tcl, keypair.tcl, chatsync.tcl and file.tcl require it. One object, linked
##   twice: here, and with tests/crypto_faults.c for the fault suite
##   (TACKYCRYPTO_FAULTS), so a coverage build counts both runs in one place.
tackycrypto: $(EXT_DIR)/tackycrypto/tackycrypto.so

TACKYCRYPTO_OBJ := $(EXT_DIR)/tackycrypto/tackycrypto.o
# $(1) the .so, $(2) what it links besides the object and tacky-crypto.
tackycrypto-link = $(CC) $(TCLEXT_CFLAGS) -shared -o $(1) $(TACKYCRYPTO_OBJ) $(2) \
    $(TACKY_CRYPTO_LIBS) $(TCL9_STUB) -Wl,--exclude-libs,ALL && \
    printf 'package ifneeded tackycrypto 0.2 [list load [file join $$dir tackycrypto[info sharedlibextension]] Tackycrypto]\n' \
        > $(dir $(1))pkgIndex.tcl

$(TACKYCRYPTO_OBJ): $(EXT_SRC)/tackycrypto/tackycrypto.c $(TACKY_CRYPTO_DIR)/include/tacky_crypto.h $(EXT_COMMON_H)
	mkdir -p $(@D)
	$(CC) $(TCLEXT_CFLAGS) -I$(TACKY_CRYPTO_DIR)/include -c -o $@ $<

$(EXT_DIR)/tackycrypto/tackycrypto.so: $(TACKYCRYPTO_OBJ) $(TACKY_CRYPTO_A)
	$(call tackycrypto-link,$@,)

## tackyomemo: the `tackyomemo` Tcl 9 extension over tacky-omemo -> _build/ext/tackyomemo/
##   One command per function of the ratchet's C ABI (ext/tackyomemo/README.md);
##   OMEMO above the ratchet is lib/taco/modules/omemo.tcl. The crate is linked
##   in statically: no handle crosses to another extension, so the reason the
##   others share libtacky_core.so does not apply.
tackyomemo: $(EXT_DIR)/tackyomemo/tackyomemo.so

# The version script exports the init and the ABI and hides the crate's
# Rust runtime. The ABI stays exported, and called through the PLT, so the
# fault shim preloaded under test-tackyomemo answers it; the soname is how
# the shim finds the real functions in an object Tcl loaded RTLD_LOCAL.
$(EXT_DIR)/tackyomemo/tackyomemo.so: $(EXT_SRC)/tackyomemo/tackyomemo.c $(TACKY_OMEMO_DIR)/include/tacky_omemo.h $(EXT_COMMON_H) $(TACKY_OMEMO_A)
	mkdir -p $(EXT_DIR)/tackyomemo
	printf '{ global: Tackyomemo_Init; tacky_omemo_*; local: *; };\n' > $(EXT_DIR)/tackyomemo/exports.map
	$(CC) $(TCLEXT_CFLAGS) -shared -I$(TACKY_OMEMO_DIR)/include -o $@ $(EXT_SRC)/tackyomemo/tackyomemo.c \
	    $(TACKY_OMEMO_A) $(TCL9_STUB) -lpthread -ldl -lm \
	    -Wl,-soname,tackyomemo.so -Wl,--version-script,$(EXT_DIR)/tackyomemo/exports.map
	printf 'package ifneeded tackyomemo 0.2 [list load [file join $$dir tackyomemo[info sharedlibextension]] Tackyomemo]\n' \
	    > $(EXT_DIR)/tackyomemo/pkgIndex.tcl

## libtacky: Tcl library -- verify every package loads
##   Needs the sqlite3, tackykeyring and tackyomemo extensions: taco requires them at load time.
# The extensions mk/ext.mk builds, by name: the load check puts these on
# auto_path and nothing else, so a directory a removed extension left in
# _build/ext/ (tackystorage, tclwuffs, the C tackyhttp: the 2026-09-29 review,
# L2) cannot answer a `package require` here that libtacky.a would fail.
EXT_NAMES := sqlite3 tackykeyring tackycore tackycrypto tackyomemo $(if $(MEDIA_DATACHANNEL)$(MEDIA_WEBRTC),tackymedia)

another-tacky: rust sqlite3 tackykeyring tackycore tackycrypto tackyomemo
	@printf 'lappend auto_path [file normalize %s/lib]\n' \
	    "$(TACKY_DIR)" > .tacky-load.tcl
	@printf 'foreach e {$(EXT_NAMES)} { if {[file isdirectory [file join %s $$e]]} { lappend auto_path [file normalize [file join %s $$e]] } }\n' \
	    "$(EXT_DIR)" "$(EXT_DIR)" >> .tacky-load.tcl
	@printf 'set bad 0\n' >> .tacky-load.tcl
	@printf 'foreach p {xmpp taco tackywire} {\n' >> .tacky-load.tcl
	@printf '  if {[catch {package require $$p} e]} { puts "FAIL $$p: $$e"; incr bad } \\\n' >> .tacky-load.tcl
	@printf '  else { puts "ok   $$p" }\n}\n' >> .tacky-load.tcl
	@printf 'exit $$bad\n' >> .tacky-load.tcl
	@$(TCLSH9) .tacky-load.tcl; rc=$$?; rm -f .tacky-load.tcl; exit $$rc

## fault-shim: tests/c/fault_shim.c -> $(FAULT_SHIM), the library
##   the extensions' fault suites (ext/<name>/tests/test_<name>_faults.tcl)
##   run under (LD_PRELOAD): it answers an FFI call, or flock, that
##   ::env(TACKY_FAULT) names with the code given there, so a suite reaches
##   the binding's answer to a panic below it, a code it does not know, a
##   failed allocation or lock. Built for the tests only; nothing ships it.
FAULT_SHIM ?= $(TACKY_DIR)/_build/fault/libtackyfault.so
FAULT_RUN   = LD_PRELOAD=$(abspath $(FAULT_SHIM)) $(TCLSH9)
fault-shim: $(FAULT_SHIM)
$(FAULT_SHIM): $(TACKY_DIR)/tests/c/fault_shim.c $(FFI_DIR)/include/tacky_stream.h $(FFI_DIR)/include/tacky_ffi.h $(TACKY_OMEMO_DIR)/include/tacky_omemo.h
	mkdir -p $(dir $@)
	$(CC) -std=c11 -O2 -fPIC -shared -Wall -Wextra -Werror -o $@ $< -ldl

## test-sqlite3: the sqlite3 package under the machine's tclsh
##   (ext/sqlite3/tests): it loads and reports SQLCipher's version, a raw
##   key writes a file the wrong key and no key cannot read ("file is not a
##   database") and the right key reads back, PRAGMA rekey, WAL, FTS5,
##   DQS off, the provider's name; SQLCipher's reference databases of every
##   major format (the tarball's sqlcipher-resources/) and two files the
##   LibreSSL provider wrote (tests/fixtures/) as known answers, the
##   three digests and page sizes. Then test_provider.c: the provider's table
##   called directly, against the RFC and NIST vectors and the inputs
##   SQLCipher never passes.
test-sqlite3: sqlite3
	$(TCLSH9) $(EXT_SRC)/sqlite3/tests/test_sqlite3.tcl $(abspath $(EXT_DIR)/sqlite3) $(SQLCIPHER_SRC)
	$(call sqlite3-provider-test,$(SQLITE3_TCL9_OBJ)/sqlcipher_tacky.o,$(SQLITE3_TCL9_OBJ)/test_provider,)
	$(SQLITE3_TCL9_OBJ)/test_provider

# $(1) the provider's object, $(2) the test binary, $(3) extra flags (mk/coverage.mk:
# --coverage). The amalgamation's object brings sqlcipher_log. The
# tacky-crypto calls whose status the provider checks are wrapped, so the
# test can make one fail (test_provider.c's fail_next); a wrapper passes
# every other call to the real function.
SQLITE3_PROVIDER_WRAP := $(foreach f,random hmac_new hmac_finish pbkdf2 aes_encrypt aes_decrypt,-Wl,--wrap=tacky_crypto_$(f))
define sqlite3-provider-test
$(CC) -std=c11 -O0 -g -Wall -Wextra -Werror $(3) -I$(SQLCIPHER_SRC) -I$(TACKY_CRYPTO_DIR)/include \
    -o $(2) $(EXT_SRC)/sqlite3/tests/test_provider.c $(1) $(SQLITE3_TCL9_OBJ)/sqlite3.o \
    $(TACKY_CRYPTO_LIBS) $(SQLITE3_PROVIDER_WRAP)
endef

## test-tackykeyring: the keyring extension and the Tcl store over it
##   test_tackykeyring.tcl covers the C binding, test_tackykeyring_faults.tcl
##   (under the fault shim) its answers to a panic, an unknown code, an OK
##   with no document and a refused flock; then the store's suites,
##   which ran under test-tackystorage until 2026-09-29: test_tackystorage.tcl
##   the typed Tcl API over sqlite3, test_boot.tcl boots taco itself
##   (accounts, settings, surviving a restart), test_profile_lock.tcl holds
##   one profile against a second process, and test_tackydriver.tcl drives the
##   whole stack through the in-process driver (tests/driver).
# tackykeyring-suite: $(call tackykeyring-suite,DIR) runs the binding's own
# suite and its fault half against the tackykeyring built in DIR; mk/tests.mk's
# coverage-c calls it a second time, against the instrumented tree, so the two
# never drift apart.
define tackykeyring-suite
	$(TCLSH9) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/tackykeyring/tests/test_tackykeyring_faults.tcl $(1)
endef

test-tackykeyring: tackykeyring sqlite3 tackyomemo $(FAULT_SHIM)
	$(call tackykeyring-suite,$(abspath $(EXT_DIR)/tackykeyring))
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_tackystorage.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_boot.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_profile_lock.tcl
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_tackydriver.tcl

## test-tackycore: the binding of tacky-core and the sessions on it. Its
##   three suites, each followed by its fault suite under the fault shim
##   (the codes no input makes the FFI answer), all in ext/tackycore/tests:
##   the XML boundary both ways (test_tackyxml.tcl); the TLS channel against
##   tls-test-server (test_tackytls.tcl: the commands, handshakes blocking
##   and not, verification failures as channel errors, truncation against
##   close_notify, the http package over tacky::tls::socket, a channel below
##   that stalls, takes part, fails or is a pipe); the stream commands
##   (test_tackystream.tcl: the handle table, connect's config, a
##   connection's events and their shapes, the element view both ways and
##   its refusals, delivery on the Tcl event loop in batches with the
##   loop's timers served, destroy with events queued, `now`, against a
##   Tcl socket server for `tls none` and the stream core's relay
##   ($(STREAM_RELAY)) for TLS and WebSocket; under the shim, a stream that cannot be
##   made and connect's codes no config produces). Then Tacky's
##   (tests/tcl/test_session.tcl over tests/taco/fakepeer.tcl): a session as
##   connection.tcl drives it -- SCRAM, bind, SM, acks, drop and resume,
##   backoff, bare mode, suspend, CSI, interpreter teardown. No network.
# tackycore-suite: $(call tackycore-suite,DIR) runs the binding's three
# suites and their fault halves against the tackycore built in DIR;
# mk/tests.mk's coverage-c calls it a second time, against the instrumented
# tree, so the two never drift apart.
define tackycore-suite
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackyxml.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackyxml_faults.tcl $(1)
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackytls.tcl $(1) $(TLS_TEST_SERVER)
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackytls_faults.tcl $(1) $(TLS_TEST_SERVER)
	$(TCLSH9) $(EXT_SRC)/tackycore/tests/test_tackystream.tcl $(1) $(STREAM_RELAY)
	$(FAULT_RUN) $(EXT_SRC)/tackycore/tests/test_tackystream_faults.tcl $(1)
endef

test-tackycore: tackycore tackykeyring tls-test-server stream-relay $(FAULT_SHIM)
	$(call tackycore-suite,$(abspath $(EXT_DIR)/tackycore))
	$(TCLSH9) $(TACKY_DIR)/tests/tcl/test_session.tcl

## test-tackyomemo: the ratchet's extension (ext/tackyomemo/tests): every
##   command and every refusal, Alice and Bob from a bundle through accept,
##   replies, a heartbeat, both stores and sessions put away and restored,
##   through the Tcl commands alone; then, under the fault shim, the codes no
##   input makes the ratchet say (RANDOM, NULL, LENGTH, one it does not know).
# tackyomemo-suite: $(call tackyomemo-suite,DIR) runs the ratchet's own
# suite and its fault half against the tackyomemo built in DIR; mk/tests.mk's
# coverage-c calls it a second time, against the instrumented tree, so the
# two never drift apart.
define tackyomemo-suite
	$(TCLSH9) $(EXT_SRC)/tackyomemo/tests/test_tackyomemo.tcl $(1)
	$(FAULT_RUN) $(EXT_SRC)/tackyomemo/tests/test_tackyomemo_faults.tcl $(1)
endef

test-tackyomemo: tackyomemo $(FAULT_SHIM)
	$(call tackyomemo-suite,$(abspath $(EXT_DIR)/tackyomemo))

## test-tackycrypto: the tackycrypto package (ext/tackycrypto/tests): keypair
##   shape, a fixed real-envelope vector decrypts, and the failure paths
##   (short/wrong-version envelope, wrong key, tampered ciphertext/tag) all
##   fail closed with the right -errorcode; the hashcash against tcllib's
##   SHA-256; HMAC and PBKDF2 against RFC 4231, 2202 and 6070; `equal`. Then
##   tacky-crypto failing (no entropy, a key derivation, GCM, a digest, HMAC,
##   PBKDF2) under the fault link: the same object with tests/crypto_faults.c
##   and the calls it wraps, in TACKYCRYPTO_FAULTS, which no auto_path
##   reaches (its index provides tackycrypto too).
TACKYCRYPTO_FAULTS ?= $(TACKY_DIR)/_build/fault/tackycrypto
TACKYCRYPTO_FAULT_WRAP := $(foreach f,random hkdf_sha256 aes_gcm_seal aes_gcm_open digest hmac pbkdf2,-Wl,--wrap=tacky_crypto_$(f))
test-tackycrypto: tackycrypto
	$(TCLSH9) $(EXT_SRC)/tackycrypto/tests/test_tackycrypto.tcl $(abspath $(EXT_DIR)/tackycrypto)
	mkdir -p $(TACKYCRYPTO_FAULTS)
	$(call tackycrypto-link,$(TACKYCRYPTO_FAULTS)/tackycrypto.so,-I$(TACKY_CRYPTO_DIR)/include \
	    $(EXT_SRC)/tackycrypto/tests/crypto_faults.c $(TACKYCRYPTO_FAULT_WRAP))
	$(TCLSH9) $(EXT_SRC)/tackycrypto/tests/test_tackycrypto_faults.tcl $(abspath $(TACKYCRYPTO_FAULTS))
