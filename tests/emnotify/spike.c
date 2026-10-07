/*
 * spike.c - the stage-5 event-loop spike.
 *
 * One question, asked in the smallest program that can ask it: **can Tcl's
 * event loop run in a browser thread without blocking it?**
 *
 * `vwait` is the hard case, because it is a C-stack loop over `Tcl_DoOneEvent`
 * that only ends when a variable is written. If `vwait` can run while
 * JavaScript keeps running -- timers firing, messages arriving -- then Tacky's
 * `vwait forever` can too, and the rest of plan stage 5 is a build problem
 * rather than a research one.
 *
 * The test JavaScript wraps this checks three things:
 *
 *   1. `after` fires, so the timer queue works;
 *   2. `vwait` returns when its variable is written, so the event loop turns;
 *   3. a JS interval keeps ticking *while* `vwait` is running, which is what
 *      "does not block the thread" actually means. A busy-wait would pass (1)
 *      and (2) and fail (3), which is why (3) is the one that matters.
 *
 * Deliberately no `Tcl_Init`: `after` and `vwait` are C commands registered by
 * `Tcl_CreateInterp`, so the spike needs none of Tcl's script library and the
 * result cannot be blamed on a missing init.tcl.
 */

#include <emscripten.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tcl.h>

#include "tclemnotify.h"

static Tcl_Interp *interp = NULL;

/* Milliseconds since the epoch, from JS, so both sides read one clock. */
EM_JS(double, spike_now, (void), { return Date.now(); });

/*
 * Take one queued message from JS, or NULL when the queue is empty.
 *
 * The string is malloc'd on the wasm heap by `stringToNewUTF8`; the caller
 * frees it. This is the only way in: JavaScript cannot call the interpreter
 * while it is waiting (see tclemnotify.c), so it leaves messages here and the
 * pump collects them.
 */
EM_JS(char *, spike_take_message, (void), {
    const q = globalThis.spikeQueue;
    if (!q || q.length === 0) {
        return 0;
    }
    return stringToNewUTF8(q.shift());
});

/* Hand a line to the JS side, which decides what to do with it. */
EM_JS(void, spike_report, (const char *text), {
    const s = UTF8ToString(text);
    if (typeof globalThis.spikeReport === 'function') {
        globalThis.spikeReport(s);
    } else {
        console.log(s);
    }
});

static void
report(const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    spike_report(buf);
}

/* Create the interpreter. Separate from the run so JS can time each. */
/*
 * One queued message, as a Tcl event.
 *
 * **It has to be an event, not just a write.** `Tcl_DoOneEvent` in blocking
 * mode does not return until it has processed something, and `vwait` only
 * re-tests its variable between calls to it. A pump that merely did
 * `Tcl_SetVar2` therefore set the variable while `Tcl_DoOneEvent` sat inside
 * its own loop, and `vwait forever` never came back -- which is exactly what
 * the first version of this spike did. Queueing an event makes
 * `Tcl_DoOneEvent` return, and `vwait` notices.
 *
 * This is the same shape a Tcl extension uses to deliver stanzas
 * from the transport thread, minus the thread.
 */
typedef struct {
    Tcl_Event header;
    Tcl_Interp *interp;
    char *text; /* malloc'd by stringToNewUTF8 */
} SpikeMessageEvent;

static int
SpikeMessageProc(Tcl_Event *evPtr, int flags)
{
    SpikeMessageEvent *ev = (SpikeMessageEvent *)evPtr;

    if (!(flags & TCL_ALL_EVENTS)) {
        return 0; /* not now; Tcl will offer it again */
    }
    report("ok event delivered: %s", ev->text);
    if (strcmp(ev->text, "stop") == 0) {
        Tcl_SetVar2(ev->interp, "forever", NULL, "stopped from JS", TCL_GLOBAL_ONLY);
    }
    free(ev->text);
    return 1; /* done with it; Tcl frees the event */
}

/*
 * Drain the JS queue into Tcl's event queue. Runs on Tcl's stack, from the
 * notifier, between waits -- the only place it can safely run.
 *
 * The spike understands one message, `stop`, because that is all it needs to
 * show the mechanism. The real worker will parse a lenpipe frame here and hand
 * it to `::tacky::core::wire::dispatch` instead.
 */
static void
SpikePump(void *clientData)
{
    Tcl_Interp *ip = (Tcl_Interp *)clientData;
    char *msg;

    while ((msg = spike_take_message()) != NULL) {
        SpikeMessageEvent *ev = (SpikeMessageEvent *)Tcl_Alloc(sizeof(*ev));

        report("ok pump took %s", msg);
        ev->header.proc = SpikeMessageProc;
        ev->header.nextPtr = NULL;
        ev->interp = ip;
        ev->text = msg;
        Tcl_QueueEvent(&ev->header, TCL_QUEUE_TAIL);
    }
}

EMSCRIPTEN_KEEPALIVE
int
spike_init(void)
{
    TclEm_InstallNotifier();
    if (Tcl_FindExecutable(NULL), (interp = Tcl_CreateInterp()) == NULL) {
        report("FAIL could not create an interpreter");
        return 1;
    }
    TclEm_SetPump(SpikePump, interp);
    report("ok interpreter created, Tcl %s", Tcl_GetString(Tcl_GetVar2Ex(
        interp, "tcl_patchLevel", NULL, TCL_GLOBAL_ONLY)));
    return 0;
}

/* Evaluate a script and report its result. */
EMSCRIPTEN_KEEPALIVE
int
spike_eval(const char *script)
{
    int code;

    if (interp == NULL) {
        report("FAIL spike_eval before spike_init");
        return 1;
    }
    code = Tcl_Eval(interp, script);
    if (code != TCL_OK) {
        report("FAIL %s", Tcl_GetString(Tcl_GetObjResult(interp)));
        return code;
    }
    report("ok %s", Tcl_GetString(Tcl_GetObjResult(interp)));
    return 0;
}

/*
 * The test itself: schedule a write for 300ms from now, then wait for it.
 *
 * The elapsed time is measured with JS's clock and reported, so the JS side
 * can assert that the wait really lasted about 300ms -- a `vwait` that
 * returned immediately would be just as wrong as one that never returned.
 */
EMSCRIPTEN_KEEPALIVE
int
spike_after_vwait(int delayMs)
{
    char script[256];
    double started;
    int code;

    if (interp == NULL) {
        report("FAIL spike_after_vwait before spike_init");
        return 1;
    }
    snprintf(script, sizeof(script),
             "set ::done 0\n"
             "after %d {set ::done fired}\n"
             "vwait ::done\n"
             "set ::done",
             delayMs);

    started = spike_now();
    code = Tcl_Eval(interp, script);
    if (code != TCL_OK) {
        report("FAIL vwait: %s", Tcl_GetString(Tcl_GetObjResult(interp)));
        return code;
    }
    report("ok vwait returned %s after %.0fms",
           Tcl_GetString(Tcl_GetObjResult(interp)), spike_now() - started);
    return 0;
}

/*
 * `vwait forever` with an escape hatch, which is the shape the daemon's `main` has (examples/tackyd-json).
 *
 * Nothing in Tcl ever writes ::forever; the JS side calls `spike_stop` from a
 * timer, and the write reaches Tcl through the event queue. If this returns,
 * a Tacky worker can run its real main loop and still be told to stop.
 */
EMSCRIPTEN_KEEPALIVE
int
spike_forever(void)
{
    int code;

    if (interp == NULL) {
        return 1;
    }
    report("ok entering vwait forever");
    code = Tcl_Eval(interp, "vwait ::forever\nset ::forever");
    if (code != TCL_OK) {
        report("FAIL vwait forever: %s", Tcl_GetString(Tcl_GetObjResult(interp)));
        return code;
    }
    report("ok left vwait forever with %s", Tcl_GetString(Tcl_GetObjResult(interp)));
    return 0;
}

/*
 * Kept, and deliberately unused by the test, as the thing that does not work.
 *
 * Calling this from a JS timer while `spike_forever` is on the stack looks
 * like the obvious way to stop the loop, and it hangs: the interpreter is
 * suspended mid-Asyncify and the call never reaches it. The queue plus the
 * pump is the way. Anything wiring a real worker should read this note before
 * reaching for `ccall`.
 */
EMSCRIPTEN_KEEPALIVE
void
spike_stop_the_wrong_way(const char *why)
{
    if (interp != NULL) {
        Tcl_SetVar2(interp, "forever", NULL, why, TCL_GLOBAL_ONLY);
    }
}

int
main(void)
{
    /* Everything is driven from JS; main only keeps the runtime alive. */
    return 0;
}
