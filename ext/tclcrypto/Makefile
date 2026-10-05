# tclcrypto -- X25519 keypairs, a push envelope's decrypt and XEP-0158
# hashcash for Tcl 9, over libcrypto (LibreSSL or OpenSSL 3).
#
#   make                 -> $(OUTDIR)/tclcrypto.so and $(OUTDIR)/pkgIndex.tcl
#   make test            the suite in tests/ against that build
#   make test-faults     tests/test_tclcrypto_faults.tcl: libcrypto failing
#   make clean
#
# Tcl is found through a Tcl 9 tclConfig.sh (TCLCONFIG=/path overrides the
# search), or given outright with TCL_INCLUDE / TCL_STUB_LIB, which is how an
# embedding build drives it. libcrypto comes from pkg-config unless
# CRYPTO_CFLAGS / CRYPTO_LIBS say otherwise (a static libcrypto.a keeps the
# .so free of any dependency but the Tcl stubs).

VERSION   := 0.1
CC        ?= cc
OUTDIR    ?= .
OPT       ?= -O2
TCLSH     ?= tclsh9.0

TCL_CANDIDATES := /usr/local/lib/tclConfig.sh /usr/lib/tclConfig.sh /usr/lib64/tclConfig.sh \
                  /usr/lib/tcl9.0/tclConfig.sh /opt/homebrew/lib/tclConfig.sh
TCLCONFIG ?= $(shell for f in $(TCL_CANDIDATES); do [ -f "$$f" ] || continue; \
  v=$$(. "$$f" 2>/dev/null; echo $$TCL_VERSION); \
  if [ "$${v#9.}" != "$$v" ]; then echo "$$f"; exit 0; fi; done)
ifneq ($(wildcard $(TCLCONFIG)),)
  TCL_INCLUDE  ?= $(shell . $(TCLCONFIG); echo $$TCL_INCLUDE_SPEC)
  TCL_STUB_LIB ?= $(shell . $(TCLCONFIG); echo $$TCL_STUB_LIB_SPEC)
endif
CRYPTO_CFLAGS ?= $(shell pkg-config --cflags libcrypto 2>/dev/null)
CRYPTO_LIBS   ?= $(shell pkg-config --libs libcrypto 2>/dev/null || echo -lcrypto)

CFLAGS_ALL := -std=c11 $(OPT) -fPIC -fvisibility=hidden -Wall -Wextra -DUSE_TCL_STUBS \
              $(TCL_INCLUDE) $(CRYPTO_CFLAGS) $(CFLAGS)

SO  := $(OUTDIR)/tclcrypto.so
OBJ := $(OUTDIR)/tclcrypto.o

.PHONY: all test faults test-faults clean
all: $(SO) $(OUTDIR)/pkgIndex.tcl

$(OBJ): tclcrypto.c Makefile
	mkdir -p $(OUTDIR)
	$(CC) $(CFLAGS_ALL) -c -o $@ tclcrypto.c

$(SO): $(OBJ)
	$(CC) $(OPT) -shared -o $@ $(OBJ) $(CRYPTO_LIBS) $(TCL_STUB_LIB) $(LDFLAGS)

$(OUTDIR)/pkgIndex.tcl: Makefile
	mkdir -p $(OUTDIR)
	printf 'package ifneeded tclcrypto $(VERSION) [list load [file join $$dir tclcrypto[info sharedlibextension]] Tclcrypto]\n' > $@

test: all
	$(TCLSH) tests/test_tclcrypto.tcl $(abspath $(OUTDIR))

# The same object linked again, beside tests/crypto_faults.c, with the
# libcrypto calls no input makes fail wrapped (-Wl,--wrap): a tclcrypto.so
# in $(FAULTS) whose RAND_bytes, EVP_CIPHER_CTX_new and EVP_Digest fail
# while ::env(TCLCRYPTO_FAULT) names them. For the tests only; a coverage
# build's counts land in the one object both links share. Its pkgIndex.tcl
# provides tclcrypto too, so an embedding build puts FAULTS outside any
# directory on auto_path (deps.mk: _build/fault/tclcrypto).
FAULTS     ?= $(OUTDIR)/faults
FAULT_WRAP := -Wl,--wrap=RAND_bytes -Wl,--wrap=EVP_CIPHER_CTX_new -Wl,--wrap=EVP_Digest

faults: $(OBJ)
	mkdir -p $(FAULTS)
	$(CC) -std=c11 -O2 -fPIC -Wall -Wextra $(CRYPTO_CFLAGS) $(CFLAGS) -c -o $(FAULTS)/crypto_faults.o tests/crypto_faults.c
	$(CC) $(OPT) -shared -o $(FAULTS)/tclcrypto.so $(OBJ) $(FAULTS)/crypto_faults.o $(FAULT_WRAP) \
	    $(CRYPTO_LIBS) $(TCL_STUB_LIB) $(LDFLAGS)
	printf 'package ifneeded tclcrypto $(VERSION) [list load [file join $$dir tclcrypto[info sharedlibextension]] Tclcrypto]\n' > $(FAULTS)/pkgIndex.tcl

test-faults: faults
	$(TCLSH) tests/test_tclcrypto_faults.tcl $(abspath $(FAULTS))

clean:
	rm -f $(SO) $(OBJ) $(OUTDIR)/pkgIndex.tcl $(OUTDIR)/*.gcda $(OUTDIR)/*.gcno
	rm -rf $(FAULTS)
