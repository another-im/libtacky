/*
 * rtc_runtime.c - see rtc_runtime.h for design notes.
 */

#include "rtc_runtime.h"
#include "rtc_generated.h"

#include <rtc/rtc.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define RTC_PKG_NAME "another_rtc::rtc"

/* -- global registry -------------------------------------------------
 * Keyed by rtc int id. Each entry pins the interp + thread that
 * registered the first callback for that id; all later registrations
 * for the same id must come from the same thread (typical use).
 *
 * The libdatachannel user pointer is NOT used by this runtime - C
 * consumers holding the int id own that slot for their own state.
 * -------------------------------------------------------------------- */

typedef struct {
    Tcl_Interp     *interp;
    Tcl_ThreadId    thread;
    /* one cmd-prefix per slot; NULL if no script is registered */
    Tcl_Obj       **scripts;   /* length = RTC_SLOT_MAX, lazily allocated */
    /* bit per slot whose trampoline is in libdatachannel's handler chain */
    unsigned        chained;
    /* Inbound messages (RTC_SLOT_ID_MESSAGE) copied into this thread's
     * event queue and not dispatched yet, in payload bytes; the most it
     * has been; whether the channel was switched to pull mode (see
     * "receive backpressure" below) and whether a drain event is queued. */
    size_t          rx_queued;
    size_t          rx_peak;
    int             rx_pull;
    int             rx_drain_pending;
} RtcSlotEntry;

static Tcl_Mutex     g_mutex = NULL;
static Tcl_HashTable g_registry;
static int           g_inited = 0;

static void EnsureRegistry(void) {
    Tcl_MutexLock(&g_mutex);
    if (!g_inited) {
        Tcl_InitHashTable(&g_registry, TCL_ONE_WORD_KEYS);
        g_inited = 1;
    }
    Tcl_MutexUnlock(&g_mutex);
}

static RtcSlotEntry *FindEntry_locked(int id) {
    Tcl_HashEntry *he = Tcl_FindHashEntry(&g_registry, (void *)(intptr_t)id);
    return he ? (RtcSlotEntry *)Tcl_GetHashValue(he) : NULL;
}

static RtcSlotEntry *GetOrCreateEntry_locked(int id,
                                             Tcl_Interp *interp,
                                             Tcl_ThreadId thread) {
    int isNew;
    Tcl_HashEntry *he = Tcl_CreateHashEntry(&g_registry, (void *)(intptr_t)id, &isNew);
    RtcSlotEntry *ent;
    if (isNew) {
        ent = (RtcSlotEntry *)ckalloc(sizeof(*ent));
        ent->interp  = interp;
        ent->thread  = thread;
        ent->chained = 0;
        ent->rx_queued = 0;
        ent->rx_peak   = 0;
        ent->rx_pull   = 0;
        ent->rx_drain_pending = 0;
        ent->scripts = (Tcl_Obj **)ckalloc(sizeof(Tcl_Obj *) * (size_t)RTC_SLOT_MAX);
        memset(ent->scripts, 0, sizeof(Tcl_Obj *) * (size_t)RTC_SLOT_MAX);
        Tcl_SetHashValue(he, ent);
    } else {
        ent = (RtcSlotEntry *)Tcl_GetHashValue(he);
        /* Last-writer-wins on (interp, thread). Realistic use is single
         * interp per process, so this is a defensive update. */
        ent->interp = interp;
        ent->thread = thread;
    }
    return ent;
}

/* -- return-value helpers ------------------------------------------ */

static const char *err_code_for(int rc) {
    switch (rc) {
        case -1: return "invalid";
        case -2: return "failure";
        case -3: return "not-avail";
        case -4: return "too-small";
        default: return "rtc";
    }
}

int RtcReturnInt(Tcl_Interp *interp, int rc) {
    if (rc < 0) {
        const char *code = err_code_for(rc);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("rtc error: %s", code));
        Tcl_SetErrorCode(interp, "RTC", code, (char *)NULL);
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(rc));
    return TCL_OK;
}

int RtcCmd_OutString(Tcl_Interp *interp,
                     int (*fn)(int, char *, int),
                     int id) {
    int sz = fn(id, NULL, 0);
    if (sz < 0) return RtcReturnInt(interp, sz);
    /* libdatachannel returns the size INCLUDING the NUL terminator. The
     * probe and the read are two calls, and for rtcCreateOffer and
     * rtcCreateAnswer each call makes the description afresh: the second
     * can come out longer than the first measured (a longer o= session
     * id), and libdatachannel refuses it as too small. So the read is
     * retried into a buffer twice the size, a few times. */
    for (int attempt = 0; ; attempt++) {
        char *buf = (char *)ckalloc((size_t)sz + 1);
        int rc = fn(id, buf, sz);
        if (rc >= 0) {
            Tcl_SetObjResult(interp, Tcl_NewStringObj(buf, -1));
            ckfree(buf);
            return TCL_OK;
        }
        ckfree(buf);
        if (rc != RTC_ERR_TOO_SMALL || attempt >= 3) return RtcReturnInt(interp, rc);
        sz *= 2;
    }
}

/* -- receive backpressure ------------------------------------------
 * libdatachannel calls the message trampoline on its own thread, and the
 * trampoline copies the message into the Tcl thread's event queue and
 * returns at once. Left at that, libdatachannel's receive queue never
 * fills, SCTP never closes its window, and a peer sending faster than the
 * Tcl event loop dispatches (or a loop stalled on disk, a slow handler, a
 * debugger) grows this process by the wire rate times the stall, with no
 * ceiling: about 1 GB per 10 s of stall on a LAN.
 *
 * So the bytes a channel has queued are counted (RtcEnqueueBytes adds,
 * DispatchBytes takes away), and once they pass RTC_RX_QUEUE_CAP the
 * channel is switched to pull mode: the message that crossed the cap is
 * still queued (nothing is ever dropped), the message callback is cleared
 * with rtcSetMessageCallback(id, NULL), and libdatachannel's available
 * callback is pointed at PullAvailableTramp. From then on messages stay in
 * libdatachannel's own receive queue - bounded at RECV_QUEUE_LIMIT
 * messages, past which its SCTP thread stops reading and the peer's window
 * closes - and the Tcl thread takes them with rtcReceiveMessage in drain
 * events (DispatchDrain), which run behind the messages already queued, so
 * the script sees every message once and in order. A channel stays in pull
 * mode until it is deleted: going back would mean reinstalling the
 * callback while libdatachannel's thread may be flushing too, two poppers
 * whose deliveries can swap. The script's on-message and on-available
 * keep working as before; the switch is invisible to it.
 *
 * 16 MiB is 64 messages of libdatachannel's default 256 KiB maximum and
 * 1024 of the 16 KiB chunks a file transfer sends: a healthy loop never
 * gets near it (100 ms of stall at 100 Mbit/s is 1.25 MiB), and a stalled
 * one costs at most that plus one message here, the rest of the flood
 * waiting at the peer. */
#define RTC_RX_QUEUE_CAP   ((size_t)16 * 1024 * 1024)
/* One drain event dispatches at most this much, then queues the next one
 * at the tail, so the script's other events interleave with a backlog. */
#define RTC_RX_DRAIN_BUDGET ((size_t)1024 * 1024)

static void RxPostDrain(int id);
static void PullAvailableTramp(int id, void *ptr);

/* -- callback registration ----------------------------------------- */

/* Registrations are serialised by g_setter_mutex, never by g_mutex.
 *
 * The trampolines take g_mutex (thread_for) from inside libdatachannel's
 * callback invocation, which holds the callback's own recursive mutex for
 * the whole call; rtcSet*Callback takes that same mutex to install or
 * clear the callback. Holding g_mutex across the setter therefore ordered
 * the two locks one way on the interpreter thread (g_mutex, then the
 * callback mutex) and the other way on the worker (callback mutex, then
 * g_mutex): clearing a slot while an event for it was being delivered
 * deadlocked both threads - a hang-up during ICE gathering, which clears
 * every pc slot while candidates are still flowing, hit exactly that.
 *
 * So the slot is written under g_mutex, g_mutex is released, and only
 * then is the setter called. g_setter_mutex keeps two concurrent
 * registrations from installing their trampolines in an order that
 * inverts the slot writes, and nothing takes it from a callback. Lock
 * order, outermost first: g_setter_mutex, libdatachannel's callback
 * mutex, g_mutex. */
static Tcl_Mutex g_setter_mutex = NULL;

int RtcRegisterCallback(Tcl_Interp *interp,
                        int id, int slot,
                        Tcl_Obj *script,
                        RtcSetterFn setter,
                        void (*trampoline)(void)) {
    EnsureRegistry();

    Tcl_Size slen = 0;
    if (script) (void)Tcl_GetStringFromObj(script, &slen);
    int clearing = (slen == 0);

    /* rtcChainPliHandler and rtcChainRembHandler append a handler to the
     * track's chain, which nothing takes out again: the trampoline is
     * chained once, on the first set, and stays (dispatch drops what
     * arrives for a cleared slot). Chaining on every set would call the
     * script once per set, and a clear would chain a null function. */
    int chain = (slot == RTC_SLOT_TR_PLI || slot == RTC_SLOT_TR_REMB);
    int call_setter = 1;
    /* A channel in pull mode keeps its message callback cleared and its
     * available callback on PullAvailableTramp whatever the script sets:
     * see "receive backpressure". */
    int msg_slot   = (slot == RTC_SLOT_ID_MESSAGE);
    int avail_slot = (slot == RTC_SLOT_ID_AVAILABLE);
    int pull = 0;

    Tcl_Obj *prev = NULL;
    int applied = 0;
    int rc;
    Tcl_MutexLock(&g_setter_mutex);

    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = clearing
        ? FindEntry_locked(id)
        : GetOrCreateEntry_locked(id, interp, Tcl_GetCurrentThread());
    if (ent && slot >= 0 && slot < RTC_SLOT_MAX) {
        prev = ent->scripts[slot];
        if (clearing) {
            ent->scripts[slot] = NULL;
        } else {
            Tcl_IncrRefCount(script);
            ent->scripts[slot] = script;
        }
        applied = 1;
        if (chain && (clearing || (ent->chained & (1u << slot)))) call_setter = 0;
        pull = ent->rx_pull;
    }
    if (chain && !ent) call_setter = 0;
    Tcl_MutexUnlock(&g_mutex);

    /* g_mutex is not held here: the setter may block on an in-flight
     * invocation of this very slot, whose trampoline needs g_mutex. */
    if (msg_slot && pull) {
        /* The callback stays cleared; a new script gets the backlog from
         * a drain. The id is still checked, as a setter would. */
        rc = rtcGetAvailableAmount(id);
        if (rc >= 0) {
            rc = RTC_ERR_SUCCESS;
            if (!clearing) RxPostDrain(id);
        }
    } else if (avail_slot && pull) {
        rc = setter(id, (void (*)(void))PullAvailableTramp);
    } else if (call_setter) {
        rc = setter(id, clearing ? NULL : trampoline);
        if (rc >= 0 && (msg_slot || avail_slot) && !(msg_slot && clearing)) {
            /* The trampoline may have switched the channel to pull mode
             * while the setter ran (it runs outside g_mutex), and this
             * call has just undone half of that: redo it. */
            int now = 0;
            Tcl_MutexLock(&g_mutex);
            ent = FindEntry_locked(id);
            if (ent) now = ent->rx_pull;
            Tcl_MutexUnlock(&g_mutex);
            if (now && msg_slot) rtcSetMessageCallback(id, NULL);
            if (now && avail_slot) rtcSetAvailableCallback(id, PullAvailableTramp);
        }
    } else {
        /* Nothing to chain; the id is still checked, as a setter would. */
        rc = rtcGetTrackMid(id, NULL, 0);
        if (rc > 0) rc = RTC_ERR_SUCCESS;
    }
    if (chain && call_setter && rc >= 0) {
        Tcl_MutexLock(&g_mutex);
        ent = FindEntry_locked(id);
        if (ent) ent->chained |= 1u << slot;
        Tcl_MutexUnlock(&g_mutex);
    }

    if (rc < 0 && applied) {
        /* libdatachannel refused; put the previous script back so the
         * registry keeps describing what the library will actually
         * call. The entry is looked up again rather than reused: it may
         * have been dropped meanwhile, in which case its scripts were
         * already released and there is nothing to restore into. */
        Tcl_MutexLock(&g_mutex);
        ent = FindEntry_locked(id);
        if (ent) {
            Tcl_Obj *cur = ent->scripts[slot];
            ent->scripts[slot] = prev;
            prev = cur;
        }
        Tcl_MutexUnlock(&g_mutex);
    }
    Tcl_MutexUnlock(&g_setter_mutex);

    /* Decref outside every mutex: this may run free hooks. */
    if (prev) Tcl_DecrRefCount(prev);

    return RtcReturnInt(interp, rc);
}

/* -- event dispatching ---------------------------------------------- */

typedef struct { Tcl_Event ev; int rtcId; int slot; } EvNoArgs;
typedef struct { Tcl_Event ev; int rtcId; int slot; int i1; } EvInt;
typedef struct { Tcl_Event ev; int rtcId; int slot; char *s1; } EvString;
typedef struct { Tcl_Event ev; int rtcId; int slot; char *s1; char *s2; } EvTwoStr;
typedef struct { Tcl_Event ev; int rtcId; int slot; char *data; int size; int is_text; } EvBytes;

/* Look up the registered script for (rtcId, slot) under mutex, bumping
 * its refcount. Returns NULL if absent. */
static Tcl_Obj *acquire_script(int rtcId, int slot, Tcl_Interp **out_interp) {
    Tcl_Obj *s = NULL;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(rtcId);
    if (ent && slot >= 0 && slot < RTC_SLOT_MAX) {
        s = ent->scripts[slot];
        if (s) {
            Tcl_IncrRefCount(s);
            if (out_interp) *out_interp = ent->interp;
        }
    }
    Tcl_MutexUnlock(&g_mutex);
    return s;
}

static int eval_with_args(Tcl_Interp *interp, Tcl_Obj *script,
                          int rtcId, Tcl_Obj **extra, int n_extra) {
    Tcl_Obj **prefix;
    Tcl_Size  prefix_n;
    if (Tcl_ListObjGetElements(NULL, script, &prefix_n, &prefix) != TCL_OK) {
        /* Treat the script as a single command word. */
        prefix_n = 1;
        prefix = &script;
    }
    int total = (int)prefix_n + 1 + n_extra;
    Tcl_Obj **argv = (Tcl_Obj **)ckalloc(sizeof(Tcl_Obj *) * (size_t)total);
    for (int i = 0; i < prefix_n; i++) {
        argv[i] = prefix[i];
        Tcl_IncrRefCount(argv[i]);
    }
    argv[prefix_n] = Tcl_NewIntObj(rtcId);
    Tcl_IncrRefCount(argv[prefix_n]);
    for (int i = 0; i < n_extra; i++) {
        argv[prefix_n + 1 + i] = extra[i];
        Tcl_IncrRefCount(argv[prefix_n + 1 + i]);
    }
    int rc = Tcl_EvalObjv(interp, total, argv, TCL_EVAL_GLOBAL);
    if (rc == TCL_ERROR) Tcl_BackgroundError(interp);
    for (int i = 0; i < total; i++) Tcl_DecrRefCount(argv[i]);
    ckfree((char *)argv);
    return rc;
}

static int DispatchNoArgs(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvNoArgs *e = (EvNoArgs *)evPtr;
    Tcl_Interp *interp = NULL;
    Tcl_Obj *s = acquire_script(e->rtcId, e->slot, &interp);
    if (s && interp) {
        eval_with_args(interp, s, e->rtcId, NULL, 0);
        Tcl_DecrRefCount(s);
    }
    return 1;
}

static int DispatchInt(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvInt *e = (EvInt *)evPtr;
    Tcl_Interp *interp = NULL;
    Tcl_Obj *s = acquire_script(e->rtcId, e->slot, &interp);
    if (s && interp) {
        Tcl_Obj *args[1] = { Tcl_NewIntObj(e->i1) };
        eval_with_args(interp, s, e->rtcId, args, 1);
        Tcl_DecrRefCount(s);
    }
    return 1;
}

static int DispatchString(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvString *e = (EvString *)evPtr;
    Tcl_Interp *interp = NULL;
    Tcl_Obj *s = acquire_script(e->rtcId, e->slot, &interp);
    if (s && interp) {
        Tcl_Obj *args[1] = { Tcl_NewStringObj(e->s1 ? e->s1 : "", -1) };
        eval_with_args(interp, s, e->rtcId, args, 1);
        Tcl_DecrRefCount(s);
    }
    if (e->s1) ckfree(e->s1);
    return 1;
}

static int DispatchTwoStr(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvTwoStr *e = (EvTwoStr *)evPtr;
    Tcl_Interp *interp = NULL;
    Tcl_Obj *s = acquire_script(e->rtcId, e->slot, &interp);
    if (s && interp) {
        Tcl_Obj *args[2] = {
            Tcl_NewStringObj(e->s1 ? e->s1 : "", -1),
            Tcl_NewStringObj(e->s2 ? e->s2 : "", -1)
        };
        eval_with_args(interp, s, e->rtcId, args, 2);
        Tcl_DecrRefCount(s);
    }
    if (e->s1) ckfree(e->s1);
    if (e->s2) ckfree(e->s2);
    return 1;
}

static int DispatchBytes(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvBytes *e = (EvBytes *)evPtr;
    Tcl_Interp *interp = NULL;
    /* Leaves the receive count before the script runs: a script that
     * enters the event loop is draining. */
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(e->rtcId);
    if (ent) {
        size_t n = (size_t)e->size;
        ent->rx_queued = ent->rx_queued > n ? ent->rx_queued - n : 0;
    }
    Tcl_MutexUnlock(&g_mutex);
    Tcl_Obj *s = acquire_script(e->rtcId, e->slot, &interp);
    if (s && interp) {
        Tcl_Obj *arg = e->is_text
            ? Tcl_NewStringObj(e->data ? e->data : "", e->size)
            : Tcl_NewByteArrayObj((unsigned char *)(e->data ? e->data : ""),
                                  e->size);
        Tcl_Obj *args[1] = { arg };
        eval_with_args(interp, s, e->rtcId, args, 1);
        Tcl_DecrRefCount(s);
    }
    if (e->data) ckfree(e->data);
    return 1;
}

/* A channel in pull mode: hands the script what libdatachannel's receive
 * queue holds, up to RTC_RX_DRAIN_BUDGET bytes, then queues the next drain
 * behind whatever arrived meanwhile. Messages wait in libdatachannel while
 * no on-message script is registered, as they would with no callback. */
static int DispatchDrain(Tcl_Event *evPtr, int flags) {
    (void)flags;
    EvNoArgs *e = (EvNoArgs *)evPtr;
    int id = e->rtcId;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(id);
    /* Cleared first: an available callback from now on queues another. */
    if (ent) ent->rx_drain_pending = 0;
    Tcl_MutexUnlock(&g_mutex);
    if (!ent) return 1;

    size_t done = 0;
    for (;;) {
        Tcl_Interp *interp = NULL;
        Tcl_Obj *s = acquire_script(id, RTC_SLOT_ID_MESSAGE, &interp);
        if (!s) break;
        if (!interp) { Tcl_DecrRefCount(s); break; }
        Tcl_Obj *msg = NULL;
        int n = 0;
        if (RtcReceiveMessageObj(id, &msg, &n) != RTC_ERR_SUCCESS) {
            Tcl_DecrRefCount(s);
            break;
        }
        Tcl_Obj *args[1] = { msg };
        eval_with_args(interp, s, id, args, 1);
        Tcl_DecrRefCount(s);
        done += (size_t)n + 1;
        if (done >= RTC_RX_DRAIN_BUDGET) {
            RxPostDrain(id);
            break;
        }
    }
    return 1;
}

/* Predicate for Tcl_DeleteEvents in RtcUnregisterAllCallbacks: matches
 * any of our events whose rtcId equals *(int*)cd, frees any auxiliary
 * payload (since the dispatch proc that normally frees it will not run
 * when the event is removed), and returns 1 to drop the event. */
static int MatchEventForId(Tcl_Event *ev, void *cd) {
    int target = (int)(intptr_t)cd;
    if (ev->proc == DispatchNoArgs || ev->proc == DispatchDrain) {
        return ((EvNoArgs *)ev)->rtcId == target;
    } else if (ev->proc == DispatchInt) {
        return ((EvInt *)ev)->rtcId == target;
    } else if (ev->proc == DispatchString) {
        EvString *e = (EvString *)ev;
        if (e->rtcId != target) return 0;
        if (e->s1) ckfree(e->s1);
        return 1;
    } else if (ev->proc == DispatchTwoStr) {
        EvTwoStr *e = (EvTwoStr *)ev;
        if (e->rtcId != target) return 0;
        if (e->s1) ckfree(e->s1);
        if (e->s2) ckfree(e->s2);
        return 1;
    } else if (ev->proc == DispatchBytes) {
        EvBytes *e = (EvBytes *)ev;
        if (e->rtcId != target) return 0;
        if (e->data) ckfree(e->data);
        return 1;
    }
    return 0;
}

void RtcUnregisterAllCallbacks(int id) {
    if (!g_inited) return;

    /* Drain any pending events for this id from the registered thread's
     * queue before tearing down the registry entry. libdatachannel has
     * already promised (via its rtcDelete*) not to fire new callbacks
     * for this id, so once we drain the queue here no event can reach
     * a future entry that recycles the same int id. Tcl_DeleteEvents
     * operates on the current thread's queue only, so this is a no-op
     * if the caller is not the registered thread - that case can't race
     * because dispatch wouldn't run there either. */
    Tcl_DeleteEvents(MatchEventForId, (void *)(intptr_t)id);

    Tcl_Obj **scripts = NULL;
    Tcl_MutexLock(&g_mutex);
    Tcl_HashEntry *he = Tcl_FindHashEntry(&g_registry, (void *)(intptr_t)id);
    if (he) {
        RtcSlotEntry *ent = (RtcSlotEntry *)Tcl_GetHashValue(he);
        scripts = ent->scripts;
        Tcl_DeleteHashEntry(he);
        ckfree(ent);
    }
    Tcl_MutexUnlock(&g_mutex);
    /* Decref outside the mutex - Tcl_DecrRefCount can run arbitrary
     * free hooks if the script is the last reference. */
    if (scripts) {
        for (int i = 0; i < RTC_SLOT_MAX; i++) {
            if (scripts[i]) Tcl_DecrRefCount(scripts[i]);
        }
        ckfree((char *)scripts);
    }
}

/* -- Post helpers --------------------------------------------------- */

static char *xstrdup_ck(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = (char *)ckalloc(n + 1);
    memcpy(p, s, n + 1);
    return p;
}

static Tcl_ThreadId thread_for(int id) {
    Tcl_ThreadId t = 0;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(id);
    if (ent) t = ent->thread;
    Tcl_MutexUnlock(&g_mutex);
    return t;
}

void RtcEnqueueNoArgs(int rtcId, int slot) {
    Tcl_ThreadId t = thread_for(rtcId);
    if (!t) return;
    EvNoArgs *e = (EvNoArgs *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchNoArgs;
    e->ev.nextPtr = NULL;
    e->rtcId = rtcId;
    e->slot  = slot;
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
    /* In pull mode a message arriving in an empty receive queue is the
     * cue to drain it. */
    if (slot == RTC_SLOT_ID_AVAILABLE) RxPostDrain(rtcId);
}

/* Queues a drain event for a channel in pull mode unless one is queued. */
static void RxPostDrain(int id) {
    Tcl_ThreadId t = 0;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(id);
    if (ent && ent->rx_pull && !ent->rx_drain_pending) {
        ent->rx_drain_pending = 1;
        t = ent->thread;
    }
    Tcl_MutexUnlock(&g_mutex);
    if (!t) return;
    EvNoArgs *e = (EvNoArgs *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchDrain;
    e->ev.nextPtr = NULL;
    e->rtcId = id;
    e->slot  = RTC_SLOT_ID_MESSAGE;
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
}

/* libdatachannel's available callback while a channel is in pull mode:
 * the script's on-available event, if it has one, and a drain. */
static void PullAvailableTramp(int id, void *ptr) {
    (void)ptr;
    RtcEnqueueNoArgs(id, RTC_SLOT_ID_AVAILABLE);
}

void RtcEnqueueInt(int rtcId, int slot, int i1) {
    Tcl_ThreadId t = thread_for(rtcId);
    if (!t) return;
    EvInt *e = (EvInt *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchInt;
    e->ev.nextPtr = NULL;
    e->rtcId = rtcId;
    e->slot  = slot;
    e->i1    = i1;
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
}

void RtcEnqueueString(int rtcId, int slot, const char *s1) {
    Tcl_ThreadId t = thread_for(rtcId);
    if (!t) return;
    EvString *e = (EvString *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchString;
    e->ev.nextPtr = NULL;
    e->rtcId = rtcId;
    e->slot  = slot;
    e->s1    = xstrdup_ck(s1);
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
}

void RtcEnqueueTwoStr(int rtcId, int slot, const char *s1, const char *s2) {
    Tcl_ThreadId t = thread_for(rtcId);
    if (!t) return;
    EvTwoStr *e = (EvTwoStr *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchTwoStr;
    e->ev.nextPtr = NULL;
    e->rtcId = rtcId;
    e->slot  = slot;
    e->s1    = xstrdup_ck(s1);
    e->s2    = xstrdup_ck(s2);
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
}

void RtcEnqueueBytes(int rtcId, int slot, const char *data, int size) {
    Tcl_ThreadId t = thread_for(rtcId);
    if (!t) return;
    EvBytes *e = (EvBytes *)ckalloc(sizeof(*e));
    e->ev.proc = DispatchBytes;
    e->ev.nextPtr = NULL;
    e->rtcId = rtcId;
    e->slot  = slot;
    /* libdatachannel signals string-mode messages with size < 0; the
     * payload is a NUL-terminated UTF-8 string and |size| includes the
     * trailing NUL. Strip the NUL and remember the text/binary kind so
     * DispatchBytes can hand the script a Tcl string vs byte array. */
    if (data && size < 0) {
        int n = -size - 1;
        if (n < 0) n = 0;
        e->data = (char *)ckalloc((size_t)n + 1);
        memcpy(e->data, data, (size_t)n);
        e->data[n] = '\0';
        e->size = n;
        e->is_text = 1;
    } else if (data && size > 0) {
        e->data = (char *)ckalloc((size_t)size);
        memcpy(e->data, data, (size_t)size);
        e->size = size;
        e->is_text = 0;
    } else {
        e->data = NULL;
        e->size = 0;
        e->is_text = (size < 0);
    }

    /* Counted, and the thread looked up again, under one lock: the entry
     * may have gone while the payload was copied. */
    int pause = 0, drain = 0;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(rtcId);
    t = ent ? ent->thread : 0;
    if (ent && slot == RTC_SLOT_ID_MESSAGE) {
        ent->rx_queued += (size_t)e->size;
        if (ent->rx_queued > ent->rx_peak) ent->rx_peak = ent->rx_queued;
        if (ent->rx_pull) {
            /* Only a registration racing the switch reinstalls the
             * callback; clear it again. */
            pause = 1;
        } else if (ent->rx_queued > RTC_RX_QUEUE_CAP) {
            ent->rx_pull = 1;
            pause = 1;
            if (!ent->rx_drain_pending) {
                ent->rx_drain_pending = 1;
                drain = 1;
            }
        }
    }
    Tcl_MutexUnlock(&g_mutex);
    if (!t) {
        if (e->data) ckfree(e->data);
        ckfree((char *)e);
        return;
    }
    /* This message is queued whatever happens: past the cap the channel
     * changes how it delivers, it never loses one. */
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    if (drain) {
        EvNoArgs *d = (EvNoArgs *)ckalloc(sizeof(*d));
        d->ev.proc = DispatchDrain;
        d->ev.nextPtr = NULL;
        d->rtcId = rtcId;
        d->slot  = RTC_SLOT_ID_MESSAGE;
        Tcl_ThreadQueueEvent(t, &d->ev, TCL_QUEUE_TAIL);
    }
    Tcl_ThreadAlert(t);
    if (pause) {
        /* Outside g_mutex, as every setter is. This runs inside
         * libdatachannel's message callback, whose mutex is recursive:
         * clearing it from here is what its own flush loop expects (it
         * stops at once), and the available callback is a slot of its
         * own. */
        rtcSetAvailableCallback(rtcId, PullAvailableTramp);
        rtcSetMessageCallback(rtcId, NULL);
    }
}

/* Takes one message off libdatachannel's receive queue for `id` as a Tcl
 * value (a string for a text message, a byte array for binary). Returns
 * RTC_ERR_SUCCESS with *out (refcount 0) and *nbytes set, RTC_ERR_NOT_AVAIL
 * when the queue is empty, or libdatachannel's error.
 *
 * Probe: NULL buffer returns RTC_ERR_SUCCESS with the size required.
 * Positive = binary byte count; negative = string mode, |size| includes
 * the trailing NUL. The read after the probe fails only when something
 * else took the message in between (another thread of the process on the
 * same id; ids are process-wide); that failure is reported as the empty
 * queue it found. */
int RtcReceiveMessageObj(int id, Tcl_Obj **out, int *nbytes) {
    char *buf = NULL;
    int sz = 0;
    int rc = rtcReceiveMessage(id, NULL, &sz);
    if (rc >= 0) {
        int cap = sz < 0 ? -sz : sz;
        /* An empty binary message probes as size 0, and only a call with
         * a buffer takes a message off the queue: it is received into a
         * byte of room like any other, or it would stay at the head for
         * good and every later receive would answer empty. */
        if (cap <= 0) cap = 1;
        buf = (char *)ckalloc((size_t)cap);
        sz = cap;   /* libdatachannel abs()'s the input; sign is restored on output */
        rc = rtcReceiveMessage(id, buf, &sz);
    }
    if (rc < 0) {
        if (buf) ckfree(buf);
        return rc;
    }
    if (sz < 0) {
        int slen = -sz - 1;
        if (slen < 0) slen = 0;
        *out = Tcl_NewStringObj(buf, slen);
        if (nbytes) *nbytes = slen;
    } else {
        *out = Tcl_NewByteArrayObj((unsigned char *)buf, sz);
        if (nbytes) *nbytes = sz;
    }
    ckfree(buf);
    return RTC_ERR_SUCCESS;
}

/* ::another_rtc::rtc::common::receive-queue id: what the receive
 * backpressure knows of a channel, as a dict: queued (bytes in this
 * thread's event queue now), peak (the most they have been), pull (1 once
 * the channel was switched to pull mode) and cap (RTC_RX_QUEUE_CAP). An id
 * with no callback registered answers zeros. */
static int Cmd_common_receive_queue(void *cd, Tcl_Interp *interp, int objc,
                                    Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "id");
        return TCL_ERROR;
    }
    int id;
    if (Tcl_GetIntFromObj(interp, objv[1], &id) != TCL_OK) return TCL_ERROR;
    Tcl_WideInt queued = 0, peak = 0;
    int pull = 0;
    Tcl_MutexLock(&g_mutex);
    RtcSlotEntry *ent = FindEntry_locked(id);
    if (ent) {
        queued = (Tcl_WideInt)ent->rx_queued;
        peak   = (Tcl_WideInt)ent->rx_peak;
        pull   = ent->rx_pull;
    }
    Tcl_MutexUnlock(&g_mutex);
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("queued", -1), Tcl_NewWideIntObj(queued));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("peak", -1),   Tcl_NewWideIntObj(peak));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("pull", -1),   Tcl_NewIntObj(pull));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("cap", -1),
                   Tcl_NewWideIntObj((Tcl_WideInt)RTC_RX_QUEUE_CAP));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* -- interpreter deletion ------------------------------------------- */

/* The interpreter that registered callbacks is going away. Every entry
 * that names it is dropped under the registry lock, so no trampoline will
 * queue another event for it (thread_for finds nothing) and no event
 * already queued will evaluate in it (acquire_script finds nothing): the
 * entries kept a raw Tcl_Interp* and thread id that a late libdatachannel
 * callback would otherwise have dispatched to after the interp was freed
 * and, once the thread id was reused, to whatever thread had it next. The
 * scripts are released and the queued events dropped outside the lock,
 * as in RtcUnregisterAllCallbacks, and the logger - whose entry is one of
 * these - is handed back to stderr. The libdatachannel objects themselves
 * stay as they are: they are process handles, and their trampolines are
 * harmless with no entry to find. Runs on the interp's own thread. */
static void RtcInterpDeleted(void *cd, Tcl_Interp *interp) {
    (void)cd;
    if (!g_inited) return;

    int        n   = 0, cap = 0;
    int       *ids = NULL;
    Tcl_Obj  **scripts_of = NULL;

    Tcl_MutexLock(&g_mutex);
    Tcl_HashSearch search;
    for (Tcl_HashEntry *he = Tcl_FirstHashEntry(&g_registry, &search);
         he; he = Tcl_NextHashEntry(&search)) {
        RtcSlotEntry *ent = (RtcSlotEntry *)Tcl_GetHashValue(he);
        if (ent->interp != interp) continue;
        if (n == cap) {
            cap = cap ? cap * 2 : 8;
            ids        = (int *)ckrealloc((char *)ids, sizeof(int) * (size_t)cap);
            scripts_of = (Tcl_Obj **)ckrealloc((char *)scripts_of,
                                               sizeof(Tcl_Obj *) * (size_t)cap * (size_t)RTC_SLOT_MAX);
        }
        ids[n] = (int)(intptr_t)Tcl_GetHashKey(&g_registry, he);
        memcpy(scripts_of + (size_t)n * (size_t)RTC_SLOT_MAX, ent->scripts,
               sizeof(Tcl_Obj *) * (size_t)RTC_SLOT_MAX);
        ckfree((char *)ent->scripts);
        ckfree((char *)ent);
        Tcl_DeleteHashEntry(he);
        n++;
    }
    Tcl_MutexUnlock(&g_mutex);

    int logger = 0;
    for (int k = 0; k < n; k++) {
        Tcl_DeleteEvents(MatchEventForId, (void *)(intptr_t)ids[k]);
        Tcl_Obj **scripts = scripts_of + (size_t)k * (size_t)RTC_SLOT_MAX;
        for (int i = 0; i < RTC_SLOT_MAX; i++) {
            if (scripts[i]) Tcl_DecrRefCount(scripts[i]);
        }
        if (ids[k] == RTC_LOG_ID) logger = 1;
    }
    if (ids)        ckfree((char *)ids);
    if (scripts_of) ckfree((char *)scripts_of);
    if (logger) RtcLoggerDetach();
}

/* -- module init --------------------------------------------------- */

DLLEXPORT int Anotherrtc_Init(Tcl_Interp *interp);

static void register_commands(Tcl_Interp *interp) {
    /* Pre-create the namespaces so empty ones (e.g. ::another_rtc::rtc::wsserver
     * before any command is created in it) are still navigable. */
    static const char *namespaces[] = {
        "::another_rtc::rtc", "::another_rtc::rtc::pc", "::another_rtc::rtc::track", "::another_rtc::rtc::dc",
        "::another_rtc::rtc::common", "::another_rtc::rtc::ws", "::another_rtc::rtc::wsserver", NULL
    };
    for (const char **ns = namespaces; *ns; ns++) {
        Tcl_CreateNamespace(interp, *ns, NULL, NULL);
    }
    Tcl_ResetResult(interp);
    for (const RtcCommand *c = RtcGeneratedCommands; c->name; c++) {
        Tcl_CreateObjCommand(interp, c->name, c->proc, NULL, NULL);
    }
    for (const RtcCommand *c = RtcSpecialCommands; c->name; c++) {
        /* Specials override anything the generator emitted under the same name. */
        Tcl_CreateObjCommand(interp, c->name, c->proc, NULL, NULL);
    }
    Tcl_CreateObjCommand(interp, "::another_rtc::rtc::common::receive-queue",
                         Cmd_common_receive_queue, NULL, NULL);
}

int Anotherrtc_Init(Tcl_Interp *interp) {
    if (Tcl_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
    EnsureRegistry();
    Tcl_CallWhenDeleted(interp, RtcInterpDeleted, NULL);
    register_commands(interp);
    if (Tcl_PkgProvide(interp, RTC_PKG_NAME, RTC_PACKAGE_VERSION) != TCL_OK) {
        return TCL_ERROR;
    }
    return TCL_OK;
}
