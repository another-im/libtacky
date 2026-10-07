# tclemnotify

A Tcl 9 notifier for Emscripten. A browser thread, a Web Worker's included,
cannot block, yet an event-driven Tcl program ends in `vwait forever`. Where
a Unix notifier would block in `select`, this one calls `emscripten_sleep`,
which under Asyncify unwinds the C stack, hands the thread back to the
JavaScript event loop, and rewinds it later. Installed with
`Tcl_SetNotifier`, so Tcl itself is not patched.

Not a loadable package (no `Init`, no `pkgIndex.tcl`), which is why it lives
under `embed/emnotify` with the rest of the embedding layer rather than under
`ext/` with the bindings (moved 2026-10-07; the directory is named without the
`tcl`, which everything under embed/ is about): an embedder compiles
`tclemnotify.c` into its wasm binary beside `libtcl9.0.a`, links with
`-sASYNCIFY`, and calls

```c
TclEm_InstallNotifier();              /* before the first interpreter */
TclEm_SetPump(pump, clientData);      /* optional: move what JS queued into Tcl */
```

JavaScript cannot call into an interpreter suspended in Asyncify, so the pump
is the way in: it runs on the interpreter's own stack after every wait, and
the host queues Tcl events from it (`Tcl_QueueEvent`).

## Test

```sh
make test TCL_TAR=/path/to/tcl9.0.x-src.tar.gz
```

builds a wasm `libtcl` from that tarball under `_build/` (`OUTDIR=`), links
`tests/spike.c` against it and this notifier, and runs
`tests/test_tclemnotify.mjs` under node: `after` fires, `vwait` returns, a
JavaScript interval keeps ticking while Tcl waits, and a message from
JavaScript ends a `vwait forever`. Needs emcc, emconfigure, emmake and node.

GPL-3.0, see LICENSE.
