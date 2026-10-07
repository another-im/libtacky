/*
 * tacky.c - libtacky shim: runs the tacky/taco Tcl backend on a private thread
 * and exposes the JSON contract over a small C ABI (see tacky.h).
 *
 * Layout of the two threads:
 *   - caller thread: tacky_create / tacky_send / tacky_destroy
 *   - backend thread: owns the Tcl_Interp, runs the event loop, and is the only
 *     thread that ever touches the interpreter. Requests cross over as queued
 *     Tcl_Events (Tcl_ThreadQueueEvent); replies/events cross back out through
 *     the emit callback, which therefore fires on THIS backend thread.
 *
 * The Tcl side is the same tackywire JSON contract the tackyd-json daemon
 * speaks; embed/tacky-embed.tcl just swaps the transport ends: it calls the C
 * command `tacky_native_emit {json}` to emit, and is fed requests by our
 * calling `::tacky::wire::dispatch {json}`.
 */
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#include <tcl.h>

#include "tacky.h"
#include "static_pkgs.h"

/* Our own extensions, merged into libtacky.a beside the interpreter's (ROBOTS.md §7.5).
 * Registered the same lazy, process-global way; lib/<pkg>/pkgIndex.tcl in the
 * bundled tree resolves `package require` through `load {} <Name>`. */
extern int Sqlite3_Init(Tcl_Interp *);
extern int Tackykeyring_Init(Tcl_Interp *);
extern int Tackyxml_Init(Tcl_Interp *);
extern int Tackytls_Init(Tcl_Interp *);
extern int Tackycore_Init(Tcl_Interp *);
extern int Tackyomemo_Init(Tcl_Interp *);
extern int Tclcrypto_Init(Tcl_Interp *);
/* The another-rtc backend's extensions, static. Every archive libtacky builds
 * defines TACKY_WITHOUT_AV since 2026-10-05, when that stack left for the
 * another-rtc repository (the Makefile says why): `package require
 * another_rtc::rtc` then finds another-rtc's shared extension when
 * the host puts it on auto_path, or the stub in lib/stubs, and only the call
 * paths notice. The registrations stay for an embedder that links another-rtc's
 * static archives into its own build. */
#ifndef TACKY_WITHOUT_AV
extern int Anotherrtc_Init(Tcl_Interp *);
extern int Anotherrtcaudio_Init(Tcl_Interp *);
extern int Anotherrtcvideo_Init(Tcl_Interp *);
#endif

/* The bundled script tree, parked in .rodata by the `lib` build target
 * (ld -r -b binary scripts.zip + objcopy). Mounted read-only, no copy. */
extern const unsigned char _binary_scripts_zip_start[];
extern const unsigned char _binary_scripts_zip_end[];

/* How long tacky_destroy waits for the backend to finish `taco destroy` and
 * report done before it gives up, leaks *c and returns with the emit callback
 * disarmed (reap). A host may set its own at compile time. */
#ifndef TACKY_REAP_MS
#define TACKY_REAP_MS 2000
#endif

struct tacky {
    Tcl_ThreadId  tid;      /* backend thread */
    Tcl_Interp   *interp;   /* backend-thread-owned */
    /* The emit callback and its user data, read and called under `lock`
     * (EmitCmd, emit_dead) and cleared under it by reap when the wait gives
     * up: after tacky_destroy returns the host has freed `ud`, and a backend
     * still winding down must find nothing to call (review 2026-09-28 M3). */
    tacky_emit_fn emit;
    void         *ud;
    char        **args;     /* NULL-terminated copy of backend_args */
    char         *err;      /* init failure message for the <Dead> event */
    Tcl_Encoding  utf8;     /* backend-thread-owned: what EmitCmd converts to */
#ifdef TACKY_TEST_HOOKS
    char         *test_stop;  /* Tcl run by the stop event before `taco destroy` */
    int           dropped;    /* requests a dead backend dropped (under lock) */
#endif

    /* create()/teardown handshake (lock+cond guard ready, then done), and
     * the guard of every emit: the callback runs with it held, so no emit is
     * in flight when reap disarms. The callback may not re-enter tacky
     * (tacky.h), so holding it through the call cannot deadlock. */
    Tcl_Mutex     lock;
    Tcl_Condition cond;
    int           ready;    /* backend thread registered its notifier */

    int           stop;     /* backend-only: set by the stop event */
    int           done;     /* backend loop exited + interp deleted; safe to free */
};

/* ---- events crossing into the backend thread ---- */

typedef struct {
    Tcl_Event     header;
    tacky *t;
    size_t        len;
    char          json[1];  /* flexible; allocated with len+1 trailing bytes */
} DispatchEvent;

typedef struct {
    Tcl_Event     header;
    tacky *t;
} StopEvent;

static int DispatchEventProc(Tcl_Event *evPtr, int flags) {
    (void)flags;
    DispatchEvent *ev = (DispatchEvent *)evPtr;
    Tcl_Interp *interp = ev->t->interp;
    Tcl_Obj *objv[2];

    if (!interp) {
        /* A dead backend (init failed, <Dead> sent): never answered. */
#ifdef TACKY_TEST_HOOKS
        Tcl_MutexLock(&ev->t->lock);
        ev->t->dropped++;
        Tcl_MutexUnlock(&ev->t->lock);
#endif
        return 1;
    }

    objv[0] = Tcl_NewStringObj("::tacky::wire::dispatch", -1);
    objv[1] = Tcl_NewStringObj(ev->json, (Tcl_Size)ev->len);
    Tcl_IncrRefCount(objv[0]);
    Tcl_IncrRefCount(objv[1]);
    if (Tcl_EvalObjv(interp, 2, objv, TCL_EVAL_GLOBAL) != TCL_OK) {
        /* A malformed request must not kill the loop - route to bgerror. */
        Tcl_BackgroundException(interp, TCL_ERROR);
    }
    Tcl_DecrRefCount(objv[0]);
    Tcl_DecrRefCount(objv[1]);
    return 1;  /* handled; the notifier frees evPtr */
}

static int StopEventProc(Tcl_Event *evPtr, int flags) {
    (void)flags;
    StopEvent *ev = (StopEvent *)evPtr;
    if (!ev->t->interp) {
        /* Dead: nothing to destroy, only the loop to end. */
        ev->t->stop = 1;
        return 1;
    }
#ifdef TACKY_TEST_HOOKS
    /* The embed host test's stand-in for a destroy that takes longer than reap waits
     * and emits on the way (a client destructor's presence clear, a
     * background error): tests/embed_host.c hands a script that sleeps past
     * TACKY_REAP_MS and then emits. Compiled into tests/embed_host.c's own
     * copy of this file only; the archive's shim has no such path. */
    if (ev->t->test_stop) {
        if (Tcl_Eval(ev->t->interp, ev->t->test_stop) != TCL_OK) {
            fprintf(stderr, "tacky: test stop script failed: %s\n",
                    Tcl_GetStringResult(ev->t->interp));
        }
    }
#endif
    Tcl_Eval(ev->t->interp, "catch {taco destroy}");
    ev->t->stop = 1;
    return 1;
}

/* ---- the C command the Tcl side calls to emit a message out ---- */

static int EmitCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    tacky *c = (tacky *)cd;
    Tcl_Size len;
    const char *s;

    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "json");
        return TCL_ERROR;
    }
    s = Tcl_GetStringFromObj(objv[1], &len);
    /* That is Tcl's internal encoding, not UTF-8: a lone UTF-16 surrogate
     * (a \ud800 escape that reached a string) is ED A0 80 there, which no
     * host's UTF-8 decoder takes -- Rust's from_utf8 in the Tauri shell,
     * QString::fromUtf8, Swift's String(validating:). Converted to real
     * UTF-8 with the replace profile, it arrives as U+FFFD. */
    Tcl_DString ds;
    Tcl_DStringInit(&ds);
    if (c->utf8 && Tcl_UtfToExternalDStringEx(NULL, c->utf8, s, len, TCL_ENCODING_PROFILE_REPLACE,
                                              &ds, NULL) == TCL_OK) {
        s = Tcl_DStringValue(&ds);
        len = Tcl_DStringLength(&ds);
    }
    /* Under the lock through the call: reap disarms under the same lock, so
     * an emit either completes before tacky_destroy returns or finds nothing
     * to call (never the host's freed `ud`). */
    Tcl_MutexLock(&c->lock);
    if (c->emit) {
        c->emit(c->ud, s, (size_t)len);
    }
    Tcl_MutexUnlock(&c->lock);
    Tcl_DStringFree(&ds);
    return TCL_OK;
}

/* ---- backend thread ---- */

static int fail(tacky *c, const char *stage) {
    const char *msg = Tcl_GetStringResult(c->interp);
    size_t n = strlen(stage) + strlen(msg) + 16;

    fprintf(stderr, "tacky: %s failed: %s\n", stage, msg);
    free(c->err);
    c->err = (char *)malloc(n);
    if (c->err) {
        snprintf(c->err, n, "%s failed: %s", stage, msg);
    }
    return TCL_ERROR;
}

/* Emit ["event","backend","Dead",{"error":"..."}] when init failed. The
 * message is JSON-escaped by hand; the interp may already be unusable. */
static void emit_dead(tacky *c) {
    const char *msg = c->err ? c->err : "backend init failed";
    size_t n = strlen(msg), w, i;
    char *buf;

    buf = (char *)malloc(n * 6 + 64);
    if (!buf) return;
    w = (size_t)sprintf(buf, "[\"event\",\"backend\",\"Dead\",{\"error\":\"");
    for (i = 0; i < n; i++) {
        unsigned char ch = (unsigned char)msg[i];
        if (ch == '"' || ch == '\\') {
            buf[w++] = '\\';
            buf[w++] = (char)ch;
        } else if (ch < 0x20) {
            w += (size_t)sprintf(buf + w, "\\u%04x", ch);
        } else {
            buf[w++] = (char)ch;
        }
    }
    w += (size_t)sprintf(buf + w, "\"}]");
    /* As EmitCmd: a tacky_destroy that gave up waiting on a slow, failing
     * BackendInit has disarmed this by the time it fires. */
    Tcl_MutexLock(&c->lock);
    if (c->emit) {
        c->emit(c->ud, buf, w);
    }
    Tcl_MutexUnlock(&c->lock);
    free(buf);
}

/* Process-global guard for the shared //zipfs:/app mount (see BackendInit).
 * A static Tcl_Mutex is self-initialising on first Tcl_MutexLock. */
static Tcl_Mutex g_mount_lock;
static int       g_mounted = 0;

/* Bring up the interpreter and construct taco. Returns TCL_OK on success. */
static int BackendInit(tacky *c) {
    Tcl_Interp *interp = Tcl_CreateInterp();
    size_t ziplen = (size_t)(_binary_scripts_zip_end - _binary_scripts_zip_start);
    Tcl_Obj **objv;
    Tcl_Size n, i, rc;

    c->interp = interp;
    /* NULL, not `interp`: a non-NULL interp makes Tcl_StaticLibrary run every
     * init proc immediately (before Tcl_Init/mount). NULL registers them
     * process-globally and lazily, so `load {} <Name>` resolves on demand -
     * matching how the launcher (embed/launcher.c) registers them. */
    Tacky_RegisterBundledPackages(NULL);
    /* The sqlite3 package (SQLCipher over tacky-crypto, ext/sqlite3) and the
     * keyring binding: the store is Tcl's since 2026-09-29 (LOCALSTORE.md). */
    Tcl_StaticLibrary(NULL, "Sqlite3",   Sqlite3_Init,   NULL);
    Tcl_StaticLibrary(NULL, "Tackykeyring", Tackykeyring_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackyxml",  Tackyxml_Init,  NULL);
    /* TLS as a stacked channel: what lib/tackyhttp (Tcl, the builtin
     * transfer backend's client) loads at its first https request. */
    Tcl_StaticLibrary(NULL, "Tackytls",  Tackytls_Init,  NULL);
    Tcl_StaticLibrary(NULL, "Tackycore", Tackycore_Init, NULL);
    Tcl_StaticLibrary(NULL, "Tackyomemo",   Tackyomemo_Init,   NULL);
    /* tclcrypto, ext/tackycrypto over tacky-crypto. */
    Tcl_StaticLibrary(NULL, "Tclcrypto", Tclcrypto_Init, NULL);
#ifndef TACKY_WITHOUT_AV
    /* The another-rtc extensions, static archives from the same sources the
     * shared _build/ext/ build uses (see the externs above). */
    Tcl_StaticLibrary(NULL, "Anotherrtc",    Anotherrtc_Init,    NULL);
    Tcl_StaticLibrary(NULL, "Anotherrtcaudio",  Anotherrtcaudio_Init,  NULL);
    Tcl_StaticLibrary(NULL, "Anotherrtcvideo",  Anotherrtcvideo_Init,  NULL);
#endif

    /* Mount the script tree before Tcl_Init so init.tcl loads from the zip.
     * The zipfs mount is process-global (shared across interps), not per-interp,
     * so mount exactly once: a second tacky_create in the same process (restart,
     * or more than one instance) would otherwise fail with "already mounted". The
     * guard is under a global mutex; the mount outlives any single interp. */
    Tcl_MutexLock(&g_mount_lock);
    if (!g_mounted) {
        if (TclZipfs_MountBuffer(interp, _binary_scripts_zip_start, ziplen,
                                 "//zipfs:/app", 0) != TCL_OK) {
            Tcl_MutexUnlock(&g_mount_lock);
            return fail(c, "TclZipfs_MountBuffer");
        }
        g_mounted = 1;
    }
    Tcl_MutexUnlock(&g_mount_lock);
    Tcl_SetVar2Ex(interp, "tcl_library", NULL,
                  Tcl_NewStringObj("//zipfs:/app/tcl_library", -1), TCL_GLOBAL_ONLY);
    if (Tcl_Init(interp) != TCL_OK) {
        return fail(c, "Tcl_Init");
    }

    /* Must exist before taco is constructed: the constructor may emit for
     * already-known accounts, and `tacky emit` funnels through this command. */
    c->utf8 = Tcl_GetEncoding(NULL, "utf-8");
    Tcl_CreateObjCommand(interp, "tacky_native_emit", EmitCmd, c, NULL);

    if (Tcl_EvalFile(interp, "//zipfs:/app/embed/tacky-embed.tcl") != TCL_OK) {
        return fail(c, "source tacky-embed.tcl");
    }

    /* tacky_embed_init {*}$args  -> taco_type create taco {*}$args */
    for (n = 0; c->args && c->args[n]; n++) { /* count */ }
    objv = (Tcl_Obj **)Tcl_Alloc(sizeof(Tcl_Obj *) * (size_t)(n + 1));
    objv[0] = Tcl_NewStringObj("tacky_embed_init", -1);
    for (i = 0; i < n; i++) {
        objv[i + 1] = Tcl_NewStringObj(c->args[i], -1);
    }
    for (i = 0; i <= n; i++) { Tcl_IncrRefCount(objv[i]); }
    rc = Tcl_EvalObjv(interp, n + 1, objv, TCL_EVAL_GLOBAL);
    for (i = 0; i <= n; i++) { Tcl_DecrRefCount(objv[i]); }
    Tcl_Free((char *)objv);

    return (rc == TCL_OK) ? TCL_OK : fail(c, "tacky_embed_init");
}

static Tcl_ThreadCreateType BackendThreadProc(void *cd) {
    tacky *c = (tacky *)cd;
    int rc;

    /* Register this thread's notifier before signalling ready: until it is
     * registered, Tcl_ThreadQueueEvent to this thread silently drops the
     * event. Idempotent - Tcl_CreateInterp would do the same later. */
    Tcl_InitSubsystems();

    Tcl_MutexLock(&c->lock);
    c->ready = 1;
    Tcl_ConditionNotify(&c->cond);
    Tcl_MutexUnlock(&c->lock);

    /* tacky_create has returned; requests queue on this thread's event queue
     * during init and drain in order once the loop starts. */
    rc = BackendInit(c);
    if (rc == TCL_OK) {
        while (!c->stop) {
            Tcl_DoOneEvent(TCL_ALL_EVENTS);
        }
    } else {
        emit_dead(c);
        /* Dead, but the thread lives until tacky_destroy's stop event: the
         * host may still tacky_send, and must tacky_destroy (tacky.h), and
         * both queue events to this thread's id. Exiting here left them to
         * a thread id that no longer had a notifier -- or, once the id was
         * reused, to another Tcl thread of the process, which then ran our
         * event procs against a deleted interp or a reaped *c. The events
         * run here instead and find no interp (DispatchEventProc drops the
         * request, StopEventProc ends the loop). */
        if (c->interp) {
            Tcl_DeleteInterp(c->interp);
            c->interp = NULL;
        }
        while (!c->stop) {
            Tcl_DoOneEvent(TCL_ALL_EVENTS);
        }
    }
    if (c->interp) {
        Tcl_DeleteInterp(c->interp);
        c->interp = NULL;
    }
    if (c->utf8) {
        Tcl_FreeEncoding(c->utf8);
        c->utf8 = NULL;
    }

    /* Final act: report completion so the reaper (tacky_destroy / a failed
     * tacky_create) can release *c. Raised under the lock, like ready, so once
     * the reaper observes done and re-acquires the lock it knows this thread has
     * stopped touching *c and the lock/cond - the detached-thread stand-in for a
     * join. After the unlock below nothing here dereferences *c again. */
    Tcl_MutexLock(&c->lock);
    c->done = 1;
    Tcl_ConditionNotify(&c->cond);
    Tcl_MutexUnlock(&c->lock);

    /* Release this thread's Tcl thread-specific data (notifier registration,
     * encodings, ...) before it exits. Without this, each create/destroy cycle
     * leaks per-thread notifier state and, after a few cycles, a fresh backend
     * thread's Tcl_DoOneEvent stops servicing queued events (replies never fire).
     * Must be the last Tcl call on this thread; it touches only this thread's
     * data, not *c, so it is safe even if reap() has already freed the handle. */
    Tcl_FinalizeThread();
    TCL_THREAD_CREATE_RETURN;
}

#ifdef TACKY_TEST_HOOKS
/* tests/embed_host.c: how many requests a dead backend has dropped. */
int tacky_test_dropped(tacky *c) {
    int n;
    Tcl_MutexLock(&c->lock);
    n = c->dropped;
    Tcl_MutexUnlock(&c->lock);
    return n;
}
#endif

/* ---- public ABI ---- */

static void free_args(char **args) {
    if (!args) return;
    for (size_t i = 0; args[i]; i++) free(args[i]);
    free(args);
}

/* Reclaim *c once the backend thread is finished with it - the replacement for
 * Tcl_JoinThread (whose thread-handle wait wedged under wine). The backend
 * raises c->done under c->lock as its last act; observing it under the lock
 * guarantees the thread has stopped touching *c and the lock/cond, so we can
 * finalize and free them. The thread is detached, so there is no handle to
 * join - the OS reaps it on return. Bounded wait: if the backend has not
 * reported done after TACKY_REAP_MS (a destroy waiting on a network, a
 * wedged interp), leak *c rather than free it under a live thread -- and
 * disarm the emit callback first, under the lock, so that whatever the
 * backend still emits on its way out (a destructor's presence clear, a
 * background error, Dead after a slow failing init) finds no callback and
 * no `ud`: the host frees both the moment tacky_destroy returns. The lock
 * is held through every emit, so none is in flight when this returns. */
static void reap(tacky *c) {
    int done, waited_ms = 0;

    Tcl_MutexLock(&c->lock);
    while (!c->done && waited_ms < TACKY_REAP_MS) {
        Tcl_Time t = { 0, 100000 };   /* wait in 100 ms slices */
        Tcl_ConditionWait(&c->cond, &c->lock, &t);
        waited_ms += 100;
    }
    done = c->done;
    if (!done) {
        c->emit = NULL;
        c->ud = NULL;
    }
    Tcl_MutexUnlock(&c->lock);

    if (!done) return;   /* backend still running; leaking beats a use-after-free */

    Tcl_MutexFinalize(&c->lock);
    Tcl_ConditionFinalize(&c->cond);
    free_args(c->args);
    free(c->err);
#ifdef TACKY_TEST_HOOKS
    free(c->test_stop);
#endif
    free(c);
}

tacky *tacky_create(const char *const *backend_args,
                           tacky_emit_fn emit, void *ud) {
    tacky *c;
    size_t n = 0, i;

    /* Initialise the Tcl library (notifier, threads, encodings) before the
     * first Tcl_CreateThread / mutex call. Idempotent; safe to repeat. */
    Tcl_FindExecutable(NULL);

    c = (tacky *)calloc(1, sizeof *c);
    if (!c) return NULL;
    c->emit = emit;
    c->ud = ud;

    if (backend_args) { while (backend_args[n]) n++; }
    c->args = (char **)calloc(n + 1, sizeof(char *));
    if (!c->args) { free(c); return NULL; }
    {
        size_t k = 0;
        for (i = 0; i < n; i++) {
#ifdef TACKY_TEST_HOOKS
            /* `-test-stop-script <tcl>`: taken out of the backend's args and
             * run by the stop event (StopEventProc). */
            if (strcmp(backend_args[i], "-test-stop-script") == 0 && i + 1 < n) {
                free(c->test_stop);
                c->test_stop = strdup(backend_args[i + 1]);
                i++;
                continue;
            }
#endif
            c->args[k] = strdup(backend_args[i]);
            if (!c->args[k]) { free_args(c->args); free(c); return NULL; }
            k++;
        }
    }

    /* Detached (NOFLAGS), not joinable: teardown synchronises on c->done via
     * reap() instead of Tcl_JoinThread, so nothing waits on the thread handle. */
    if (Tcl_CreateThread(&c->tid, BackendThreadProc, c,
                         TCL_THREAD_STACK_DEFAULT, TCL_THREAD_NOFLAGS) != TCL_OK) {
        free_args(c->args); free(c);
        return NULL;
    }

    /* Near-instant: only until the backend thread can queue requests. Init
     * itself runs on after this returns; failure arrives as backend <Dead>. */
    Tcl_MutexLock(&c->lock);
    while (!c->ready) { Tcl_ConditionWait(&c->cond, &c->lock, NULL); }
    Tcl_MutexUnlock(&c->lock);

    return c;
}

void tacky_send(tacky *c, const char *json, size_t len) {
    DispatchEvent *ev;
    if (!c) return;

    ev = (DispatchEvent *)Tcl_Alloc(offsetof(DispatchEvent, json) + len + 1);
    ev->header.proc = DispatchEventProc;
    ev->header.nextPtr = NULL;
    ev->t = c;
    ev->len = len;
    memcpy(ev->json, json, len);
    ev->json[len] = '\0';

    Tcl_ThreadQueueEvent(c->tid, (Tcl_Event *)ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(c->tid);
}

void tacky_destroy(tacky *c) {
    StopEvent *ev;
    if (!c) return;

    ev = (StopEvent *)Tcl_Alloc(sizeof *ev);
    ev->header.proc = StopEventProc;
    ev->header.nextPtr = NULL;
    ev->t = c;
    Tcl_ThreadQueueEvent(c->tid, (Tcl_Event *)ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(c->tid);

    /* Wait for the backend to run the stop event, delete its interp and report
     * done, then finalize and free *c. Replaces Tcl_JoinThread. */
    reap(c);
}
