/*
 * pthread_kill, for a build with no threads.
 *
 * Tcl 9 is always built threaded, and its select notifier (tclSelectNotfy.c)
 * wakes its helper thread with pthread_kill. That notifier is compiled in --
 * configure picks it, see the Makefile -- and replaced at runtime by
 * tclemnotify, so the call is never made; but the reference is in the object
 * and the link has to resolve it. Emscripten 4 answers it with a stub of its
 * own in a single-threaded build; Emscripten 3.1 (Debian stable's) does not,
 * and wasm-ld stops with `undefined symbol: pthread_kill`.
 *
 * Returning 0 is the stub Emscripten 4 has. A JS-library definition only
 * fills an import the native libraries left undefined, so where the toolchain
 * provides the function this one is never used.
 */
addToLibrary({
    pthread_kill: (thread, sig) => 0,
});
