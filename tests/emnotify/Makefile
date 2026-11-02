# The tests of embed/tclemnotify.c, the Tcl 9 notifier for Emscripten (its
# header comment says what it is). This Makefile builds a wasm libtcl for the
# node test and compiles the notifier natively for the other; deps.mk's
# test-tclemnotify and test-tclemnotify-native call it.
#
# Not a loadable package: an embedder compiles tclemnotify.c into its wasm
# binary beside libtcl and calls TclEm_InstallNotifier() before the first
# interpreter, linking with -sASYNCIFY. This Makefile only tests it:
#
#   make test TCL_TAR=/path/to/tcl9.0.x-src.tar.gz
#
# builds a wasm libtcl from that tarball under $(OUTDIR), links
# spike.c (an interpreter that sleeps in `after`/`vwait` and in
# `vwait forever`, left by a message from JavaScript) against it and
# tclemnotify.c (and pthread_stub.js: Tcl's select notifier, replaced
# at run time, still names pthread_kill, which a threadless Emscripten 3.1
# build does not stub), and runs test_tclemnotify.mjs under node: the timers
# fire, and a JavaScript interval keeps ticking while Tcl waits -- the thread
# really was handed back. Needs emcc, emconfigure, emmake and node.
#
#   make test-native [TCL_INCLUDE=-I/usr/include/tcl9.0] [NATIVE_TCL_LIBS=-ltcl9.0]
#
# compiles the same tclemnotify.c natively, against the machine's own Tcl 9,
# with native/emscripten.h standing in for Emscripten (its sleep
# records the slice asked for and sleeps natively), into $(OUTDIR)/native/,
# and runs test_native.c: every path of the notifier through Tcl's
# public notifier calls. No emcc needed; OPT=-O0 -g --coverage is how deps.mk's
# coverage-tclemnotify measures it.

EMCC     ?= emcc
EMCONF   ?= emconfigure
EMMAKE   ?= emmake
NODE     ?= node
OUTDIR   ?= _build
SRC      := $(abspath ../../embed)
TCL_TAR  ?=

OUT      := $(abspath $(OUTDIR))
TCL_DIRNAME := $(if $(TCL_TAR),$(shell tar -tzf $(TCL_TAR) | head -1 | cut -d/ -f1))
TCL_SRC  := $(OUT)/$(TCL_DIRNAME)
TCL_OBJ  := $(OUT)/tclwasm
TCL_LIB  := $(TCL_OBJ)/libtcl.stamp

# Debian's emscripten keeps its sysroot read-only and frozen (FROZEN_CACHE),
# so -sUSE_ZLIB=1 cannot fetch the port into it: unless the caller has set
# them, a writable cache seeded from the distribution's and a thawed config
# go under OUTDIR. (The build image's emsdk cache is writable and has the
# port, and the image sets EM_CONFIG: nothing here applies there.)
EM_SEED     ?= /usr/share/emscripten/cache
EM_DEB_CONF ?= /usr/share/emscripten/.emscripten
EM_READY    :=
ifeq ($(EM_CACHE),)
EM_CACHE_DEFAULT := $(shell em-config CACHE 2>/dev/null)
ifeq ($(shell [ -n "$(EM_CACHE_DEFAULT)" ] && [ -w "$(EM_CACHE_DEFAULT)" ] && { [ -e "$(EM_CACHE_DEFAULT)/sysroot_install.stamp" ] || [ ! -e "$(EM_SEED)/sysroot_install.stamp" ]; } && echo ok),)
export EM_CACHE := $(OUT)/.emcache
EM_READY += $(OUT)/.emcache/.seeded
endif
endif
ifeq ($(EM_CONFIG),)
ifneq ($(shell grep -qs '^FROZEN_CACHE *= *True' $(EM_DEB_CONF) && echo frozen),)
export EM_CONFIG := $(OUT)/emscripten.config
EM_READY += $(OUT)/emscripten.config
endif
endif

EMFLAGS   := -O2 -fexceptions -sUSE_ZLIB=1
EMLDFLAGS := -sASYNCIFY -sASYNCIFY_STACK_SIZE=65536 -sEXIT_RUNTIME=0 -sALLOW_MEMORY_GROWTH=1 \
             -sMODULARIZE=1 -sEXPORT_ES6=1 -sEXPORTED_RUNTIME_METHODS=ccall,cwrap,UTF8ToString,stringToNewUTF8 \
             --js-library pthread_stub.js

.PHONY: test test-native clean
test: $(OUT)/spike.mjs
	$(NODE) test_tclemnotify.mjs $(OUT)/spike.mjs

CC              ?= cc
OPT             ?= -O2
TCL_INCLUDE     ?= -I/usr/include/tcl9.0
NATIVE_TCL_LIBS ?= -ltcl9.0
NATIVE          := $(OUT)/native

test-native:
	rm -rf $(NATIVE) && mkdir -p $(NATIVE)
	$(CC) -std=c11 -D_POSIX_C_SOURCE=200809L $(OPT) -Wall -Wextra -Werror $(TCL_INCLUDE) \
	    -Inative -I$(SRC) -o $(NATIVE)/test_native test_native.c $(SRC)/tclemnotify.c $(NATIVE_TCL_LIBS)
	$(NATIVE)/test_native

$(OUT)/.emcache/.seeded:
	mkdir -p $(@D)
	if [ -e $(EM_SEED)/sysroot_install.stamp ]; then cp -a $(EM_SEED)/. $(@D)/; fi
	touch $@

$(OUT)/emscripten.config: $(EM_DEB_CONF)
	mkdir -p $(@D)
	sed 's/^FROZEN_CACHE *=.*/FROZEN_CACHE = False/' $< > $@

# Tcl's configure is told two things: take emscripten's zlib port (the bundled
# copy is only on tclZlib.c's include path), and no epoll (emscripten ships
# sys/epoll.h but not the sys/queue.h the epoll notifier wants). The select
# notifier it then compiles is replaced at run time by this one.
$(TCL_OBJ)/Makefile: $(TCL_TAR) | $(EM_READY)
	@test -n "$(TCL_TAR)" || { echo "TCL_TAR is not set: the Tcl 9.0 source tarball" >&2; exit 1; }
	mkdir -p $(OUT) $(TCL_OBJ)
	tar -xzf $(TCL_TAR) -C $(OUT)
	cd $(TCL_OBJ) && $(EMCONF) $(TCL_SRC)/unix/configure \
	    --host=wasm32-unknown-emscripten --disable-shared --disable-load --prefix=/tclwasm \
	    CFLAGS="-O2 -sUSE_ZLIB=1" LDFLAGS="-sUSE_ZLIB=1" ac_cv_header_sys_epoll_h=no

$(TCL_LIB): $(TCL_OBJ)/Makefile | $(EM_READY)
	cd $(TCL_OBJ) && $(EMMAKE) $(MAKE) libtcl9.0.a
	touch $@

$(OUT)/spike.mjs: spike.c pthread_stub.js $(SRC)/tclemnotify.c $(SRC)/tclemnotify.h $(TCL_LIB) | $(EM_READY)
	$(EMCC) $(EMFLAGS) $(EMLDFLAGS) -sEXPORT_NAME=createSpike \
	    -I$(TCL_SRC)/generic -I$(TCL_SRC)/unix -I$(TCL_OBJ) -I. \
	    -I$(SRC) spike.c $(SRC)/tclemnotify.c $(TCL_OBJ)/libtcl9.0.a -o $@

clean:
	rm -rf $(OUT)
