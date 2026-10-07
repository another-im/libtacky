/*
 * tclemnotify.h - the Emscripten notifier's two entry points.
 *
 * A Tcl 9 notifier for Emscripten. A browser thread, a Web Worker's included,
 * cannot block, yet an event-driven Tcl program ends in `vwait forever`.
 * Where a Unix notifier would block in select, this one calls
 * emscripten_sleep, which under Asyncify unwinds the C stack, hands the
 * thread back to the JavaScript event loop, and rewinds it later. Installed
 * with Tcl_SetNotifier, so Tcl itself is not patched.
 *
 * Not a loadable package (no Init, no pkgIndex.tcl), which is why it sits
 * here with the rest of the embedding layer: an embedder compiles
 * tclemnotify.c into its wasm binary beside libtcl9.0.a, links with
 * -sASYNCIFY, and calls TclEm_InstallNotifier() before the first interpreter
 * and, if it has anything JavaScript queued to hand in, TclEm_SetPump().
 * platforms/wasm.mk does this for the browser build; tests/emnotify holds
 * its tests (mk/tests.mk's test-tclemnotify under node, test-tclemnotify-native
 * against the machine's Tcl).
 */
#ifndef TCLEMNOTIFY_H
#define TCLEMNOTIFY_H

/*
 * Called on the interpreter's own stack after every wait, so the host can move
 * whatever JavaScript has queued into Tcl. See the long comment in
 * tclemnotify.c: JS cannot call into a suspended interpreter, so this is the
 * only safe direction.
 */
typedef void TclEm_PumpProc(void *clientData);

/* Install the notifier. Call before the first interpreter is created. */
void TclEm_InstallNotifier(void);

/* Install the pump. May be called at any time; NULL removes it. */
void TclEm_SetPump(TclEm_PumpProc *proc, void *clientData);

#endif /* TCLEMNOTIFY_H */
