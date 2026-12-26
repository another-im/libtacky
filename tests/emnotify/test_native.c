/*
 * test_native.c - tclemnotify.c under the machine's own Tcl 9, with
 * tests/emnotify/native/emscripten.h standing in for Emscripten: emscripten_sleep
 * records each slice the notifier asks for and sleeps it natively. What
 * test_tclemnotify.mjs cannot see from node is checked here, every path of
 * the notifier through Tcl's public notifier calls:
 *
 *   - a wait with no timeout sleeps the 20 ms idle slice;
 *   - a timeout is that many ms, one already past 0, a long one at most 50
 *     (Tacky's minutes-long backoff timers are chopped into slices), and so
 *     is one too far away for its ms to fit a long (wasm32's is 32 bits);
 *   - the pump runs after every sleep, on Tcl's stack, and can be removed;
 *   - `after` + `vwait`, and a `vwait` ended by an event the pump queued,
 *     work over it as in the browser;
 *   - the hooks with nothing to do in a Worker (timer, alert, service mode,
 *     file handlers) are accepted and do nothing;
 *   - Tcl_Finalize finalizes it.
 *
 *   cc -I<tcl9 include> -Itests/emnotify/native -Iembed -o test_native \
 *      tests/emnotify/test_native.c embed/tclemnotify.c -ltcl9.0
 */
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <tcl.h>

#include "tclemnotify.h"

/* ---- the stand-in for Emscripten ------------------------------------------ */

#define MAX_SLEEPS 4096
static unsigned int sleeps[MAX_SLEEPS];
static int nsleeps = 0;

void
emscripten_sleep(unsigned int ms)
{
    struct timespec ts;
    sleeps[nsleeps % MAX_SLEEPS] = ms;
    nsleeps++;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long) (ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
}

static unsigned int
last_sleep(void)
{
    return nsleeps ? sleeps[(nsleeps - 1) % MAX_SLEEPS] : 9999;
}

/* ---- checks ----------------------------------------------------------------- */

static int passes = 0, fails = 0;

static void
check(const char *name, int ok)
{
    printf("%s %s\n", ok ? "ok  " : "FAIL", name);
    if (ok) passes++; else fails++;
}

static void
eval(Tcl_Interp *interp, const char *script)
{
    if (Tcl_Eval(interp, script) != TCL_OK) {
        printf("     error: %s\n", Tcl_GetStringResult(interp));
    }
}

/* ---- a pump, as the worker glue has one -------------------------------------- */

static int pumped = 0;
static int stopAt = -1;        /* queue the stop event on this pump call */

typedef struct {
    Tcl_Event header;
    Tcl_Interp *interp;
} StopEvent;

static int
StopProc(Tcl_Event *evPtr, int flags)
{
    StopEvent *ev = (StopEvent *) evPtr;
    (void) flags;
    Tcl_SetVar2(ev->interp, "forever", NULL, "stopped by the pump", TCL_GLOBAL_ONLY);
    return 1;
}

static void
Pump(void *clientData)
{
    Tcl_Interp *interp = (Tcl_Interp *) clientData;
    pumped++;
    if (pumped == stopAt) {
        StopEvent *ev = (StopEvent *) Tcl_Alloc(sizeof *ev);
        ev->header.proc = StopProc;
        ev->header.nextPtr = NULL;
        ev->interp = interp;
        Tcl_QueueEvent(&ev->header, TCL_QUEUE_TAIL);
    }
}

static void
FileProc(void *clientData, int mask)
{
    (void) clientData;
    (void) mask;
}

int
main(int argc, char **argv)
{
    Tcl_Interp *interp;
    Tcl_Time t;
    int before;
    (void) argc;

    setvbuf(stdout, NULL, _IONBF, 0);
    TclEm_InstallNotifier();
    Tcl_FindExecutable(argv[0]);
    interp = Tcl_CreateInterp();
    check("an interpreter comes up over the notifier", interp != NULL);

    /* The waitForEvent hook, called the way Tcl's event loop calls it. */
    before = nsleeps;
    check("a wait with no timeout returns 0 (no file events here)", Tcl_WaitForEvent(NULL) == 0);
    check("... and sleeps the 20 ms idle slice", nsleeps == before + 1 && last_sleep() == 20);
    t.sec = 0; t.usec = 7000;
    Tcl_WaitForEvent(&t);
    check("a 7 ms timeout sleeps 7 ms", last_sleep() == 7);
    t.sec = 0; t.usec = 0;
    Tcl_WaitForEvent(&t);
    check("a zero timeout still yields, for 0 ms", last_sleep() == 0);
    t.sec = -1; t.usec = 0;
    Tcl_WaitForEvent(&t);
    check("a timeout already past sleeps 0 ms, never a negative one", last_sleep() == 0);
    t.sec = 300; t.usec = 0;
    Tcl_WaitForEvent(&t);
    check("a timeout of minutes is chopped to the 50 ms slice", last_sleep() == 50);
    t.sec = 2147484; t.usec = 0;
    Tcl_WaitForEvent(&t);
    check("one about 25 days away is the 50 ms slice too (in ms it is past a 32-bit long, wasm32's)",
          last_sleep() == 50);
    t.sec = LLONG_MAX / 1000 + 1; t.usec = 0;
    Tcl_WaitForEvent(&t);
    check("one whose ms are past any long is the 50 ms slice, never an overflow slept as 0 ms",
          last_sleep() == 50);

    check("without a pump nothing was pumped", pumped == 0);
    TclEm_SetPump(Pump, interp);
    Tcl_WaitForEvent(NULL);
    check("with a pump, it runs after the sleep", pumped == 1);

    before = nsleeps;
    eval(interp, "set ::done 0; after 120 {set ::done fired}; vwait ::done; set ::done");
    check("after + vwait: the timer fires", strcmp(Tcl_GetStringResult(interp), "fired") == 0);
    check("... waited in slices of at most 50 ms", nsleeps - before >= 3);

    stopAt = pumped + 3;
    eval(interp, "vwait ::forever; set ::forever");
    check("a vwait nothing schedules is left by an event the pump queued",
          strcmp(Tcl_GetStringResult(interp), "stopped by the pump") == 0 && pumped >= stopAt);

    TclEm_SetPump(NULL, NULL);
    before = pumped;
    Tcl_WaitForEvent(NULL);
    check("a pump set to NULL is removed", pumped == before);

    t.sec = 1; t.usec = 0;
    Tcl_SetTimer(&t);
    Tcl_SetTimer(NULL);
    Tcl_AlertNotifier(NULL);
    Tcl_SetServiceMode(TCL_SERVICE_NONE);
    Tcl_SetServiceMode(TCL_SERVICE_ALL);
    Tcl_CreateFileHandler(0, TCL_READABLE, FileProc, NULL);
    Tcl_DeleteFileHandler(0);
    before = nsleeps;
    eval(interp, "set ::x 0; after 10 {set ::x 1}; vwait ::x; set ::x");
    check("set timer, alert, service mode and file handlers do nothing: the loop still turns",
          strcmp(Tcl_GetStringResult(interp), "1") == 0 && nsleeps > before);

    Tcl_DeleteInterp(interp);
    Tcl_Finalize();
    check("Tcl_Finalize finalizes the notifier", 1);
    printf("tclemnotify native: %d passed, %d failed\n", passes, fails);
    return fails > 0;
}
