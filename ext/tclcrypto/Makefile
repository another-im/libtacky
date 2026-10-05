# tclcrypto -- X25519 keypairs, a push envelope's decrypt and XEP-0158
# hashcash for Tcl 9, over libcrypto (LibreSSL or OpenSSL 3).
#
#   make                 -> $(OUTDIR)/tclcrypto.so and $(OUTDIR)/pkgIndex.tcl
#   make test            the suite in tests/ against that build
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

.PHONY: all test clean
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

clean:
	rm -f $(SO) $(OBJ) $(OUTDIR)/pkgIndex.tcl $(OUTDIR)/*.gcda $(OUTDIR)/*.gcno
