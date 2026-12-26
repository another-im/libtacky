/*
 * emscripten.h - the one call tclemnotify.c makes of Emscripten, for the
 * native build of tests/emnotify/test_native.c (the Makefile's `test-native`): the
 * notifier's logic -- the slice it chooses for each wait, the pump after it,
 * the hooks Tcl calls -- is the same C on any platform, so it is tested and
 * its lines measured (deps.mk's coverage-tclemnotify) under the machine's
 * own Tcl, which Emscripten's wasm build cannot be measured in. Only the
 * sleep differs: test_native.c's records the slice asked for and sleeps that
 * long with nanosleep, where Asyncify's hands the thread back to JavaScript;
 * tests/emnotify/test_tclemnotify.mjs proves that part, in node.
 */
#ifndef TCLEMNOTIFY_NATIVE_EMSCRIPTEN_H
#define TCLEMNOTIFY_NATIVE_EMSCRIPTEN_H

void emscripten_sleep(unsigned int ms);

#endif
