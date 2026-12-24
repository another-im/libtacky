/*
 * tacky.c - libtacky's C ABI (tacky.h): the backend's Tcl interpreter on a
 * thread of its own, fed JSON requests and emitting JSON back.
 *
 * The backend thread owns the interpreter and is the only thread that
 * touches it. tacky_send and tacky_destroy reach it as Tcl events queued to
 * that thread (Tcl_ThreadQueueEvent); the Tcl side emits through the command
 * tacky_native_emit, which calls the host's callback on the backend thread.
 * Requests go to ::tacky::core::wire::dispatch and the backend comes up
 * through ::tacky::core::wire::boot: the JSON contract is
 * tacky/core/wire.tcl's, this file only carries it across the thread
 * boundary.
 */
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#include <tcl.h>

#include "tacky.h"
#include "extensions.h"

#define DECLARE_INIT(name) extern int name##_Init(Tcl_Interp *);
TACKY_EXTENSIONS(DECLARE_INIT)

/* The script tree as a zip, parked in .rodata by tcl.mk (ld -b binary)
 * and mounted from there without a copy. */
extern const unsigned char _binary_scripts_zip_start[];
extern const unsigned char _binary_scripts_zip_end[];

/* How long tacky_destroy waits for the backend to finish `tacky::backend destroy`
 * before it returns without it (reap); tacky_destroy_wait takes its own. */
#ifndef TACKY_REAP_MS
#define TACKY_REAP_MS 2000
#endif

/* Where the image is mounted: a root of libtacky's own, so a host with a
 * zipfs mount of its own (Tcl's app hook mounts //zipfs:/app) keeps it and
 * the backend still finds its scripts. //zipfs:/app until 2026-10-07. */
#define TACKY_ZIPFS_ROOT "//zipfs:/libtacky"

/* The protocols built in (extensions.h, from the Makefile's
 * TACKY_WITHOUT_<P>), by their wire names: what tacky::core::build reads
 * (tacky/core/build.tcl), so `library version` and tacky_protocols() say
 * the same. */
static const char *const ProtocolNames[] = {
#ifndef TACKY_WITHOUT_OMEMO
    "omemo",
#endif
#ifndef TACKY_WITHOUT_OLM
    "olm",
#endif
#ifndef TACKY_WITHOUT_OTR
    "otr",
#endif
#ifndef TACKY_WITHOUT_MTPROTO
    "mtproto",
#endif
#ifdef TACKY_WITH_LIVEKIT
    "livekit",
#endif
#ifdef TACKY_WITH_MATRIXRTC
    "matrixrtc",
#endif
#ifndef TACKY_WITHOUT_OPENPGP
    "openpgp",
#endif
#ifndef TACKY_WITHOUT_CHATMAIL
    "chatmail",
#endif
    NULL
};

unsigned int tacky_protocols(void) {
    return TACKY_PROTOCOLS;
}

/* ::tacky::core::build::compiled, the list above, before anything loads
 * tacky::core::build. */
static int SetProtocols(Tcl_Interp *interp) {
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    for (const char *const *p = ProtocolNames; *p; p++) {
        Tcl_ListObjAppendElement(NULL, list, Tcl_NewStringObj(*p, -1));
    }
    if (Tcl_EvalEx(interp, "namespace eval ::tacky::core::build {}", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        Tcl_DecrRefCount(list);
        return TCL_ERROR;
    }
    return Tcl_ObjSetVar2(interp, Tcl_NewStringObj("::tacky::core::build::compiled", -1), NULL, list,
                          TCL_GLOBAL_ONLY | TCL_LEAVE_ERR_MSG) ? TCL_OK : TCL_ERROR;
}

struct tacky {
    Tcl_ThreadId  tid;
    Tcl_DString   boot;       /* ::tacky::core::wire::boot tacky_native_emit {*}backend_args */
#ifdef TACKY_TEST_HOOKS
    Tcl_DString   testStop;   /* Tcl the stop event runs before `tacky::backend destroy` */
    Tcl_DString   testInit;   /* Tcl run after the boot */
#endif

    /* Backend thread only. */
    Tcl_Interp   *interp;     /* NULL once the backend is dead */
    Tcl_Encoding  utf8;
    int           stop;       /* the stop event ran: leave the loop */
    int           depth;      /* requests on the stack (a nested event loop) */

    /* Guarded by lock. An emit takes the callback out under it and counts
     * itself in flight (emitting), then calls the host without it, so a
     * callback that is slow to return holds up no reap: once reap has
     * cleared emit and seen emitting fall to 0, no call into the host is in
     * flight or still to come. */
    Tcl_Mutex     lock;
    Tcl_Condition cond;
    tacky_emit_fn emit;
    void         *ud;
    int           emitting;   /* a call into the host in flight (0 or 1) */
    int           ready;      /* the backend thread can take events */
    int           done;       /* the backend thread is finished with *t */
};

/* ---- emitting, on the backend thread ---- */

/* Tcl's internal string form is not UTF-8 (a lone surrogate is ED A0 80
 * there, which no host's decoder takes); converted with the replace profile
 * it reaches the host as U+FFFD. */
static void Emit(tacky *t, const char *s, Tcl_Size len) {
    Tcl_DString ds;
    tacky_emit_fn emit;
    void *ud;

    Tcl_UtfToExternalDStringEx(NULL, t->utf8, s, len, TCL_ENCODING_PROFILE_REPLACE, &ds, NULL);
    Tcl_MutexLock(&t->lock);
    emit = t->emit;
    ud = t->ud;
    if (emit) t->emitting = 1;
    Tcl_MutexUnlock(&t->lock);
    if (emit) {
        emit(ud, Tcl_DStringValue(&ds), (size_t)Tcl_DStringLength(&ds));
        Tcl_MutexLock(&t->lock);
        t->emitting = 0;
        Tcl_ConditionNotify(&t->cond);
        Tcl_MutexUnlock(&t->lock);
    }
    Tcl_DStringFree(&ds);
}

/* tacky_native_emit json: what tacky/core/wire.tcl's sink calls with one
 * message. */
static int EmitCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    Tcl_Size len;
    const char *s;

    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "json");
        return TCL_ERROR;
    }
    s = Tcl_GetStringFromObj(objv[1], &len);
    Emit((tacky *)cd, s, len);
    return TCL_OK;
}

/* ["event","backend","Dead",{"error":"<stage> failed: <why>"}], escaped by
 * hand: the interpreter that failed is not trusted to build it. */
static void EmitDead(tacky *t, const char *stage) {
    const char *why = Tcl_GetStringResult(t->interp);
    Tcl_DString msg, json;
    const char *p;
    char esc[8];

    fprintf(stderr, "tacky: %s failed: %s\n", stage, why);
    Tcl_DStringInit(&msg);
    Tcl_DStringAppend(&msg, stage, -1);
    Tcl_DStringAppend(&msg, " failed: ", -1);
    Tcl_DStringAppend(&msg, why, -1);
    Tcl_DStringInit(&json);
    Tcl_DStringAppend(&json, "[\"event\",\"backend\",\"Dead\",{\"error\":\"", -1);
    for (p = Tcl_DStringValue(&msg); *p; p++) {
        if (*p == '"' || *p == '\\') Tcl_DStringAppend(&json, "\\", 1);
        if ((unsigned char)*p < 0x20) {
            snprintf(esc, sizeof esc, "\\u%04x", (unsigned char)*p);
            Tcl_DStringAppend(&json, esc, 6);
        } else {
            Tcl_DStringAppend(&json, p, 1);
        }
    }
    Tcl_DStringAppend(&json, "\"}]", 3);
    Emit(t, Tcl_DStringValue(&json), Tcl_DStringLength(&json));
    Tcl_DStringFree(&json);
    Tcl_DStringFree(&msg);
}

/* ---- events queued to the backend thread ---- */

typedef struct {
    Tcl_Event header;
    tacky    *t;
    size_t    len;
    char      json[];  /* len bytes, not terminated */
} DispatchEvent;

typedef struct {
    Tcl_Event header;
    tacky    *t;
} StopEvent;

static int DispatchEventProc(Tcl_Event *evPtr, int flags) {
    DispatchEvent *ev = (DispatchEvent *)evPtr;
    tacky *t = ev->t;
    Tcl_DString ds;
    Tcl_Obj *cmd[2];

    (void)flags;
    if (!t->interp) {
        return 1;  /* dead: no request is answered (tacky.h) */
    }
    /* The host's bytes are UTF-8; invalid sequences become U+FFFD. */
    Tcl_ExternalToUtfDStringEx(NULL, t->utf8, ev->json, (Tcl_Size)ev->len,
                               TCL_ENCODING_PROFILE_REPLACE, &ds, NULL);
    cmd[0] = Tcl_NewStringObj("::tacky::core::wire::dispatch", -1);
    cmd[1] = Tcl_NewStringObj(Tcl_DStringValue(&ds), Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    Tcl_IncrRefCount(cmd[0]);
    Tcl_IncrRefCount(cmd[1]);
    /* A request it cannot take (not JSON, say) goes to bgerror, and so to
     * the log; the loop keeps serving the next one. */
    t->depth++;
    if (Tcl_EvalObjv(t->interp, 2, cmd, TCL_EVAL_GLOBAL) != TCL_OK) {
        Tcl_BackgroundException(t->interp, TCL_ERROR);
    }
    t->depth--;
    Tcl_DecrRefCount(cmd[0]);
    Tcl_DecrRefCount(cmd[1]);
    return 1;
}

static int StopEventProc(Tcl_Event *evPtr, int flags) {
    tacky *t = ((StopEvent *)evPtr)->t;

    (void)flags;
    /* A request on the stack runs a nested event loop (a vwait in
     * tacky::core::wire or backend): `tacky::backend destroy` is not run underneath it. The
     * event stays queued (0: not handled) and runs once that request has
     * returned to the loop. */
    if (t->depth > 0) return 0;
    if (t->interp) {
#ifdef TACKY_TEST_HOOKS
        /* tests/embed_host.c: a destroy that outlasts the reap bound and
         * emits on its way out, or misuses the emit command. */
        if (Tcl_EvalEx(t->interp, Tcl_DStringValue(&t->testStop), -1, TCL_EVAL_GLOBAL) != TCL_OK) {
            fprintf(stderr, "tacky: test stop script failed: %s\n", Tcl_GetStringResult(t->interp));
        }
#endif
        Tcl_EvalEx(t->interp, "catch {::tacky::backend destroy}", -1, TCL_EVAL_GLOBAL);
    }
    t->stop = 1;
    return 1;
}

/* ---- the backend thread ---- */

/* zipfs mounts are process-wide: the first backend mounts the image, and
 * every later one, alongside it or after a destroy, finds it there. A
 * failed mount is tried again by the next backend. */
static Tcl_Mutex mountLock;
static int mounted;

static int MountImage(Tcl_Interp *interp) {
    int rc = TCL_OK;

    Tcl_MutexLock(&mountLock);
    if (!mounted) {
        rc = TclZipfs_MountBuffer(interp, _binary_scripts_zip_start,
                                  (size_t)(_binary_scripts_zip_end - _binary_scripts_zip_start),
                                  TACKY_ZIPFS_ROOT, 0);
        mounted = (rc == TCL_OK);
    }
    Tcl_MutexUnlock(&mountLock);
    return rc;
}

/* Bring the backend up. Returns NULL, or the stage that failed with the
 * reason in the interpreter's result. */
static const char *BackendInit(tacky *t) {
    Tcl_Interp *interp = t->interp = Tcl_CreateInterp();

    if (MountImage(interp) != TCL_OK) return "TclZipfs_MountBuffer";
    Tcl_SetVar2(interp, "tcl_library", NULL, TACKY_ZIPFS_ROOT "/tcl_library", TCL_GLOBAL_ONLY);
    /* And the environment, which an interpreter created later reads instead
     * (snit compiles its types in one): without it a child looks in the
     * default places, which hold an installed Tcl on a build machine and
     * nothing on a host's. The variable is the process's; the image is too. */
    Tcl_SetVar2(interp, "env", "TCL_LIBRARY", TACKY_ZIPFS_ROOT "/tcl_library", TCL_GLOBAL_ONLY);
    if (Tcl_Init(interp) != TCL_OK) return "Tcl_Init";
    /* Each provides its package, so the image needs no index for them. */
#define INIT(name) if (name##_Init(interp) != TCL_OK) return #name "_Init";
    TACKY_EXTENSIONS(INIT)
#undef INIT
    if (SetProtocols(interp) != TCL_OK) return "the protocols built in";
    /* Before the boot: backend's constructor emits for the accounts it knows. */
    Tcl_CreateObjCommand(interp, "tacky_native_emit", EmitCmd, t, NULL);
    if (Tcl_EvalEx(interp, "package require tacky::core::wire", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return "package require tacky::core::wire";
    }
    /* A list, so each argument is one word whatever it holds. */
    if (Tcl_EvalEx(interp, Tcl_DStringValue(&t->boot), -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return "::tacky::core::wire::boot";
    }
#ifdef TACKY_TEST_HOOKS
    /* tests/embed_host.c: a request that runs a nested event loop. */
    if (Tcl_EvalEx(interp, Tcl_DStringValue(&t->testInit), -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return "the test init script";
    }
#endif
    return NULL;
}

static Tcl_ThreadCreateType BackendThread(void *cd) {
    tacky *t = (tacky *)cd;
    const char *failed;

    /* This thread's notifier, before ready: an event queued to a thread
     * that has none is dropped. */
    Tcl_InitSubsystems();
    t->utf8 = Tcl_GetEncoding(NULL, "utf-8");
    Tcl_MutexLock(&t->lock);
    t->ready = 1;
    Tcl_ConditionNotify(&t->cond);
    Tcl_MutexUnlock(&t->lock);

    /* Requests queued meanwhile wait in this thread's queue and run in
     * order once the loop starts. */
    failed = BackendInit(t);
    if (failed) {
        EmitDead(t, failed);
        Tcl_DeleteInterp(t->interp);
        t->interp = NULL;
    }
    /* Dead or alive, the thread serves its queue until the stop event: the
     * host may still send and must still destroy, and an event queued to a
     * thread that has exited would be run by whichever Tcl thread is given
     * its id next, against a handle that is gone. */
    while (!t->stop) {
        Tcl_DoOneEvent(TCL_ALL_EVENTS);
    }
    if (t->interp) {
        Tcl_DeleteInterp(t->interp);
    }
    Tcl_FreeEncoding(t->utf8);

    /* The thread is detached; done, raised under the lock, is the join:
     * after this unlock nothing here touches *t, which reap may free. */
    Tcl_MutexLock(&t->lock);
    t->done = 1;
    Tcl_ConditionNotify(&t->cond);
    Tcl_MutexUnlock(&t->lock);

    /* Release this thread's Tcl data (its notifier, encodings): without it
     * every create/destroy leaks a notifier, and after a few a new backend's
     * loop stops being woken by queued events. */
    Tcl_FinalizeThread();
    TCL_THREAD_CREATE_RETURN;
}

/* ---- the ABI ---- */

static void FreeHandle(tacky *t) {
    Tcl_DStringFree(&t->boot);
#ifdef TACKY_TEST_HOOKS
    Tcl_DStringFree(&t->testStop);
    Tcl_DStringFree(&t->testInit);
#endif
    Tcl_Free(t);
}

/* Wait for the backend to report done and free the handle; or, after
 * `max_ms` (a destroy held up by a network, a wedged interpreter; 0 for no
 * bound), disarm the callback and leak the handle rather than free it under
 * a thread that still runs. Whatever that thread emits later finds no
 * callback: the host frees `ud` as soon as tacky_destroy returns. A call
 * into the host already in flight at the bound is waited for (it returns
 * promptly, as tacky.h asks), so none is running when this returns. */
static void Reap(tacky *t, unsigned int max_ms) {
    int done;
    Tcl_Time start, now;

    /* The bound is the clock's, not a count of wake-ups: every emit
     * notifies cond, and a destroy that emits as it goes would otherwise
     * use up the bound in a fraction of it. */
    Tcl_GetTime(&start);
    Tcl_MutexLock(&t->lock);
    while (!t->done) {
        Tcl_Time slice = { 0, 100000 };

        if (max_ms) {
            Tcl_WideInt left;

            Tcl_GetTime(&now);
            left = (Tcl_WideInt)max_ms * 1000
                 - ((Tcl_WideInt)(now.sec - start.sec) * 1000000 + (now.usec - start.usec));
            if (left <= 0) break;
            if (left < slice.usec) slice.usec = (long)left;
        }
        Tcl_ConditionWait(&t->cond, &t->lock, &slice);
    }
    done = t->done;
    if (!done) {
        t->emit = NULL;
        t->ud = NULL;
        while (t->emitting) {
            Tcl_Time slice = { 0, 100000 };
            Tcl_ConditionWait(&t->cond, &t->lock, &slice);
        }
    }
    Tcl_MutexUnlock(&t->lock);
    if (done) {
        Tcl_MutexFinalize(&t->lock);
        Tcl_ConditionFinalize(&t->cond);
        FreeHandle(t);
    }
}

tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud) {
    tacky *t;

    /* Tcl's process-wide setup (notifier, threads, encodings) before its
     * first allocation, thread or mutex. Idempotent. Tcl_Alloc panics
     * rather than return NULL, as every allocation of the backend's does. */
    Tcl_FindExecutable(NULL);

    t = (tacky *)Tcl_Alloc(sizeof *t);
    memset(t, 0, sizeof *t);
    t->emit = emit;
    t->ud = ud;
    Tcl_DStringInit(&t->boot);
    Tcl_DStringAppendElement(&t->boot, "::tacky::core::wire::boot");
    Tcl_DStringAppendElement(&t->boot, "tacky_native_emit");
#ifdef TACKY_TEST_HOOKS
    Tcl_DStringInit(&t->testStop);
    Tcl_DStringInit(&t->testInit);
#endif
    for (size_t i = 0; backend_args && backend_args[i]; i++) {
#ifdef TACKY_TEST_HOOKS
        if (strcmp(backend_args[i], "-test-stop-script") == 0 && backend_args[i + 1]) {
            Tcl_DStringAppend(&t->testStop, backend_args[++i], -1);
            continue;
        }
        if (strcmp(backend_args[i], "-test-init-script") == 0 && backend_args[i + 1]) {
            Tcl_DStringAppend(&t->testInit, backend_args[++i], -1);
            continue;
        }
#endif
        Tcl_DStringAppendElement(&t->boot, backend_args[i]);
    }

    /* Detached: Reap synchronises on done instead of joining. */
    if (Tcl_CreateThread(&t->tid, BackendThread, t, TCL_THREAD_STACK_DEFAULT, TCL_THREAD_NOFLAGS) != TCL_OK) {
        FreeHandle(t);
        return NULL;
    }
    Tcl_MutexLock(&t->lock);
    while (!t->ready) {
        Tcl_ConditionWait(&t->cond, &t->lock, NULL);
    }
    Tcl_MutexUnlock(&t->lock);
    return t;
}

void tacky_send(tacky *t, const char *json, size_t len) {
    DispatchEvent *ev;

    if (!t) return;
    ev = (DispatchEvent *)Tcl_Alloc(sizeof *ev + len);
    ev->header.proc = DispatchEventProc;
    ev->t = t;
    ev->len = len;
    memcpy(ev->json, json, len);
    Tcl_ThreadQueueEvent(t->tid, &ev->header, TCL_QUEUE_TAIL | TCL_QUEUE_ALERT_IF_EMPTY);
}

void tacky_destroy_wait(tacky *t, unsigned int max_ms) {
    StopEvent *ev;

    if (!t) return;
    ev = (StopEvent *)Tcl_Alloc(sizeof *ev);
    ev->header.proc = StopEventProc;
    ev->t = t;
    Tcl_ThreadQueueEvent(t->tid, &ev->header, TCL_QUEUE_TAIL | TCL_QUEUE_ALERT_IF_EMPTY);
    Reap(t, max_ms);
}

void tacky_destroy(tacky *t) {
    tacky_destroy_wait(t, TACKY_REAP_MS);
}
