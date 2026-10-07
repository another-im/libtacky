/*
 * tackycore.c - the `tackycore` Tcl 9 extension, the binding of tacky-core:
 * the stream core and the core's frames through the commands here, and two
 * more of the crate's C ABIs as packages of their own from the same Init --
 * `tackyxml` (tackyxml.c, the XML fragments) and `tackytls` (tackytls.c,
 * the TLS channel) -- so a `package require` of any of the three loads the
 * one shared object and provides all three. view.c converts the element
 * view and the reports for all of them.
 *
 *   tacky::stream new -command PREFIX                 -> handle
 *   tacky::stream connect HANDLE CONFIG
 *   tacky::stream open HANDLE ATTRS                   header; restart
 *   tacky::stream send HANDLE NODE                    -> wire bytes
 *   tacky::stream close HANDLE ?polite?
 *   tacky::stream binding HANDLE exporter|tls12-exporter|end-point -> bytes
 *   tacky::stream info HANDLE                         -> link dict
 *   tacky::stream stats HANDLE                        -> counters dict
 *   tacky::stream destroy HANDLE
 *   tacky::stream now                                 -> monotonic ms
 *
 * One handle is one connection of the stream core (tacky_stream.h): CONFIG
 * is tacky_stream_config_t as a dict (domain, endpoint srv|tcp|websocket,
 * host, port, url, direct_tls, tls required|prefer|none, ca_pem, overrides
 * as a list of {host sha256 ignore_until} dicts, discover_websocket,
 * step_timeout_ms), ATTRS the header's attribute dict, NODE the
 * {tag ns attrs children body tail} dict, which crosses as the element view
 * (view.c), never as text. Events are delivered as
 *   {*}PREFIX HANDLE KIND DATA
 * KIND one of open (DATA the link dict), header and element (a node),
 * footer (a node or ""), cert (the report dict), log {level L text T},
 * trace {dir in|out text T}, closed {reason R text T}; DATA is built from
 * the core's view in the delivery pass, and the view is released at once
 * (an element may carry a token). A poll that fails (a panic caught below)
 * is a background error with the core's message and then the stream's
 * closed {reason io text "poll failed: ..."}; the handle is polled no more.
 * Events arrive between callbacks, never inside one: a callback that runs
 * `vwait` or `update` gets no further event of its own stream until it
 * returns (the delivery pass it runs in is that stream's), though other
 * handles' events and the loop's timers do run.
 * Errors raise {ATCL tackycore <code> <NAME>} with the header's codes and
 * names: ARG, STATE, CLOSED, LENGTH, UNAVAILABLE, PANIC, OTHER, and
 * BAD_HANDLE. Every build has them, the browser's too: its core is the
 * stream core over the page's WebSocket (TACKY_WITHOUT_TLS leaves out only
 * the tackytls package, tackytls.c).
 *
 * The frame commands below stay until the Tcl session replaces the Rust one
 * (the stream design's milestone 4), and with them this file's use of
 * ../common/atcl_json.h:
 *
 *   tacky::core open ?-command PREFIX?                -> handle
 *   tacky::core call HANDLE FRAME                     -> reply frame | ""
 *   tacky::core poll HANDLE                           -> frame | ""
 *   tacky::core destroy HANDLE
 *   tacky::core durable HANDLE                         release the acks
 *   tacky::core settings ?-domain D ...?               -> settings JSON
 *   tacky::core tree NODE                              -> tree JSON
 *   tacky::core decode FRAME                           -> Tcl list
 *
 * (also reachable as ::tacky::core::open and so on; ::tacky::core is an
 * ensemble over them.)
 *
 * FRAME is a request of ARCHITECTURE.md §2.1 as JSON text, for the module
 * "core": ["core","method",{args}] (a notify) or ["core","method",{args},tok].
 * `call` returns the reply frame, "" for a notify; `poll` returns the next
 * event frame, "" when there is none. The methods and events
 * are tacky-core's (its src/host.rs module docs). Nothing here parses JSON:
 * the frames cross as text, converted to and from UTF-8 at the boundary.
 *
 * Delivery, of frames and of stream events alike. With -command, the
 * core's notify or the stream's wake (which may run on a transport thread)
 * marks the handle as having frames and alerts the interpreter's
 * thread (Tcl_ThreadAlert), through a mutex-guarded id table, so a handle
 * destroyed while a wakeup is in flight is simply not found. Each handle is
 * an event source of that thread: its check proc turns the mark into a
 * Tcl_Event, and the event proc drains tacky_core_poll there, calling
 *   {*}PREFIX HANDLE FRAME   for each frame, a batch of 16 at a time.
 * A batch that stops short marks the handle again instead of queueing the
 * next event itself: the next batch is queued by the check proc, which Tcl
 * runs only once the queue is empty, after the notifier's poll -- so the
 * timer handlers that came due and the file events that came in meanwhile
 * are queued ahead of it and served between two batches. An event that
 * queued its successor at the tail starved them for as long as frames kept
 * coming (Tcl_DoOneEvent services a queued event before it asks any event
 * source), which held an `after` timer -- taco's durable fallback, a
 * browser host's store sync -- and an in-process peer's socket until the
 * whole flood was in. Idle callbacks still wait for the backlog: an event
 * is pending whenever frames are. Without -command nothing is delivered and
 * the script polls.
 *
 * `durable` is the ack contract of docs/LOCALSTORE.md §4: the core defers
 * the <a/> for every inbound stanza the host has reported `handled` until
 * the host says everything handed to it so far is on disk, which this
 * call says for every account of the core at once (tacky_core_durable).
 * The host calls it after each batch of inbound stanzas its modules have
 * handled (taco's client.tcl); nothing is acked without it.
 *
 * The other three are the conversions a Tcl caller needs to speak frames
 * (../common/atcl_json.h's, which nothing else in ext/ uses any more):
 *   settings  the XMPP account settings object (account.add's `config`,
 *             account.configure's) from the options lib/taco's conn type
 *             speaks -- -domain -host -port -tls -url -username -password
 *             -resource -mode -autoreconnect -connect-timeout -backoff
 *             -ack-timeout -probe-grace -resume-timeout -ping-interval
 *             -allow-plain -tls-ca-pem -user-agent-id
 *             -device-name -software -fast-token -fast-token-mechanism
 *             -fast-token-count -fast-token-expiry -fast-token-invalidate
 *             -fast-request-mechanism -oauth-token -oauth-discover --
 *             checked as the session extension's configure checked them
 *             until 2026-09-29, raising ARG with the same words;
 *   tree      a node dict {tag ns attrs children body tail} as the JSON tree
 *             `send`'s `node` takes;
 *   decode    a frame out of `call` or `poll` as a list: objects become
 *             dicts, arrays lists, null "" and true/false 1/0, and for the
 *             core's own events the trees become node dicts -- `node` of a
 *             Stanza, every element of `stanzas` of an Acked -- so a
 *             handler reads ["event","core","Stanza",{acc h node}] as
 *             {event core Stanza {acc A h N node NODE}}.
 *
 * The frame commands' errors raise with -errorcode
 * {ATCL tackycore <code> <NAME>}: ARG, PANIC, BAD_HANDLE.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ROBOTS.md §7.1).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "another_tcl.h"
#include "atcl_json.h"
#include "tackycore.h"
#include "view.h"

#define PKG "tackycore"
#define PKG_VERSION "0.1"

/* How many frames one wakeup delivers before yielding the thread. */
#define TC_DELIVER_BATCH 16

typedef struct tc_handle {
    TackyCore *c;              /* a tacky::core handle's core, or NULL */
    tacky_stream_t *s;         /* a tacky::stream handle's stream, or NULL */
    Tcl_Interp *interp;
    Tcl_ThreadId thread;
    Tcl_Obj *command;          /* prefix, or NULL */
    Tcl_Obj *name;
    uintptr_t id;
    int wake_pending;          /* a DeliverFrames event is queued; g_mutex */
    int more;                  /* frames may be waiting; g_mutex */
    int failed;                /* a stream whose poll failed: its closed
                                * went out, nothing more is polled (the
                                * host thread only) */
    struct tc_handle *next;
} tc_handle;

TCL_DECLARE_MUTEX(g_mutex)
static tc_handle *g_handles = NULL;
static uintptr_t g_next_id = 1;

static tc_handle *
find_locked(uintptr_t id)
{
    tc_handle *p;
    for (p = g_handles; p; p = p->next) {
        if (p->id == id) return p;
    }
    return NULL;
}

static void
table_add(tc_handle *h)
{
    Tcl_MutexLock(&g_mutex);
    h->id = g_next_id++;
    h->next = g_handles;
    g_handles = h;
    Tcl_MutexUnlock(&g_mutex);
}

static void
table_remove(tc_handle *h)
{
    tc_handle **pp;
    Tcl_MutexLock(&g_mutex);
    for (pp = &g_handles; *pp; pp = &(*pp)->next) {
        if (*pp == h) { *pp = h->next; break; }
    }
    Tcl_MutexUnlock(&g_mutex);
}

typedef struct {
    Tcl_Event ev;
    uintptr_t id;
} tc_event;

static int DeliverFrames(Tcl_Event *evPtr, int flags);

/* Whether the check proc has an event to queue for h. */
static int
wake_due_locked(tc_handle *h)
{
    return h->more && !h->wake_pending && h->command != NULL;
}

/* The event source's setup proc, on the handle's thread: frames waiting
 * mean the notifier must not block. File events only, as DeliverFrames. */
static void
SourceSetup(void *cd, int flags)
{
    static const Tcl_Time zero = {0, 0};
    tc_handle *h;
    int due;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    h = find_locked((uintptr_t) cd);
    due = h && wake_due_locked(h);
    Tcl_MutexUnlock(&g_mutex);
    if (due) Tcl_SetMaxBlockTime(&zero);
}

/* The check proc: queue the delivery the mark asks for, behind whatever
 * the other sources have just queued. */
static void
SourceCheck(void *cd, int flags)
{
    tc_handle *h;
    tc_event *e;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    h = find_locked((uintptr_t) cd);
    if (h && wake_due_locked(h)) {
        h->more = 0;
        h->wake_pending = 1;
        e = (tc_event *) Tcl_Alloc(sizeof *e);
        e->ev.proc = DeliverFrames;
        e->ev.nextPtr = NULL;
        e->id = h->id;
        Tcl_QueueEvent(&e->ev, TCL_QUEUE_TAIL);
    }
    Tcl_MutexUnlock(&g_mutex);
}

/* The notify. Any thread. Nothing but a wakeup: the mark, and the alert
 * that has the thread's notifier return and run the check procs. */
static void
tc_notify(void *ud)
{
    uintptr_t id = (uintptr_t) ud;
    tc_handle *h;
    Tcl_MutexLock(&g_mutex);
    h = find_locked(id);
    if (h && h->command != NULL) {
        h->more = 1;
        Tcl_ThreadAlert(h->thread);
    }
    Tcl_MutexUnlock(&g_mutex);
}

static const char *
tc_code_name(int rc)
{
    switch (rc) {
    case TACKY_CORE_E_ARG:   return "ARG";
    case TACKY_CORE_E_PANIC: return "PANIC";
    default:                 return "OTHER";
    }
}

static int
tc_fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, tc_code_name(rc), tacky_core_last_error());
}

static void
handle_free(void *p)
{
    tc_handle *h = (tc_handle *) p;
    /* Out of the table first: a notify from here on finds nothing. Then the
     * core, whose destroy waits for a notify already running. */
    table_remove(h);
    /* A no-op on another thread than the one that opened it; the source
     * left behind finds no handle by its id and does nothing. */
    Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) h->id);
    /* The stream's destroy cuts without joining, and its wake never runs
     * once it has returned. */
    if (h->s) tacky_stream_destroy(h->s);
    else tacky_core_destroy(h->c);
    if (h->command) Tcl_DecrRefCount(h->command);
    Tcl_DecrRefCount(h->name);
    Tcl_Free((char *) h);
}

static atcl_handles *
handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG, "tackycore", handle_free);
}

/* Frame text in: the value as UTF-8 proper (Tcl's own encoding writes NUL
 * as C0 80). */
static void
frame_in(Tcl_Obj *obj, Tcl_DString *ds)
{
    Tcl_Size len;
    const char *s = Tcl_GetStringFromObj(obj, &len);
    Tcl_Encoding utf8 = Tcl_GetEncoding(NULL, "utf-8");
    Tcl_DStringInit(ds);
    Tcl_UtfToExternalDString(utf8, s, len, ds);
    Tcl_FreeEncoding(utf8);
}

/* Frame text out, freeing the buffer the core handed over. */
static Tcl_Obj *
frame_out(uint8_t *p, size_t len)
{
    Tcl_DString ds;
    Tcl_Obj *o;
    Tcl_Encoding utf8 = Tcl_GetEncoding(NULL, "utf-8");
    Tcl_DStringInit(&ds);
    Tcl_ExternalToUtfDString(utf8, (const char *) p, (Tcl_Size) len, &ds);
    Tcl_FreeEncoding(utf8);
    tacky_core_free(p, len);
    o = Tcl_NewStringObj(Tcl_DStringValue(&ds), Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    return o;
}

/* One tacky::stream event as {*}PREFIX H KIND DATA's KIND and DATA, built
 * from the view before the next poll drops it; NULL for a kind this file
 * does not know (skipped). */
static Tcl_Obj *
stream_event(const tacky_stream_event_t *ev, const char **kind)
{
    static const char *const levels[] = {"", "error", "warn", "info", "debug"};
    static const char *const reasons[] = {"", "io", "tls", "cert", "timeout", "resolve", "eof", "refused"};
    Tcl_Obj *d;
    switch (ev->kind) {
    case TACKY_STREAM_EV_OPEN:
        *kind = "open";
        return ev->link ? view_link(ev->link) : Tcl_NewDictObj();
    case TACKY_STREAM_EV_HEADER:
        *kind = "header";
        return ev->node ? view_node(ev->node) : Tcl_NewDictObj();
    case TACKY_STREAM_EV_ELEMENT:
        *kind = "element";
        return ev->node ? view_node(ev->node) : Tcl_NewDictObj();
    case TACKY_STREAM_EV_FOOTER:
        *kind = "footer";
        return ev->node ? view_node(ev->node) : Tcl_NewObj();
    case TACKY_STREAM_EV_CERT:
        *kind = "cert";
        return ev->cert ? view_cert(ev->cert) : Tcl_NewDictObj();
    case TACKY_STREAM_EV_LOG:
        *kind = "log";
        d = Tcl_NewDictObj();
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("level", 5), ev->code >= 1 && ev->code <= 4
                       ? Tcl_NewStringObj(levels[ev->code], -1) : Tcl_NewIntObj(ev->code));
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("text", 4), view_str(ev->text));
        return d;
    case TACKY_STREAM_EV_TRACE:
        *kind = "trace";
        d = Tcl_NewDictObj();
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("dir", 3),
                       Tcl_NewStringObj(ev->code == TACKY_STREAM_TRACE_OUT ? "out" : "in", -1));
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("text", 4), view_str(ev->text));
        return d;
    case TACKY_STREAM_EV_CLOSED:
        *kind = "closed";
        d = Tcl_NewDictObj();
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("reason", 6), ev->code >= 1 && ev->code <= 7
                       ? Tcl_NewStringObj(reasons[ev->code], -1) : Tcl_NewIntObj(ev->code));
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("text", 4), view_str(ev->text));
        return d;
    default:
        return NULL;
    }
}

static int ts_fail(Tcl_Interp *interp, int rc);

/* The next delivery of handle h's core or stream as the arguments to append
 * to the prefix: KIND DATA for a stream, FRAME for a core. 1 with them set,
 * 0 when nothing waits, -1 when a stream's poll failed (*rc its code, the
 * message in tacky_stream_last_error()). */
static int
next_delivery(TackyCore *c, tacky_stream_t *s, Tcl_Obj **a1, Tcl_Obj **a2, int *rc)
{
    *a1 = *a2 = NULL;
    if (s) {
        for (;;) {
            tacky_stream_event_t ev;
            const char *kind = NULL;
            Tcl_Obj *data;
            memset(&ev, 0, sizeof ev);
            *rc = tacky_stream_poll(s, &ev);
            if (*rc != TACKY_STREAM_OK) return -1;
            if (ev.kind == TACKY_STREAM_EV_NONE) return 0;
            data = stream_event(&ev, &kind);
            /* Copied: the view (an element may carry a token) goes now,
             * not at the next poll. */
            tacky_stream_release(s);
            if (data == NULL) continue;
            *a1 = Tcl_NewStringObj(kind, -1);
            *a2 = data;
            return 1;
        }
    } else {
        uint8_t *out = NULL;
        size_t outLen = 0;
        if (tacky_core_poll(c, &out, &outLen) != TACKY_CORE_OK || out == NULL) return 0;
        *a1 = frame_out(out, outLen);
        return 1;
    }
}

static int
DeliverFrames(Tcl_Event *evPtr, int flags)
{
    tc_event *e = (tc_event *) evPtr;
    tc_handle *h;
    Tcl_Interp *interp = NULL;
    TackyCore *c = NULL;
    tacky_stream_t *s = NULL;
    Tcl_Obj *command = NULL, *name = NULL;
    uintptr_t id = e->id;

    /* Serviced with file events: `vwait` and `update` deliver, `update
     * idletasks` does not. */
    if (!(flags & TCL_FILE_EVENTS)) return 0;

    Tcl_MutexLock(&g_mutex);
    h = find_locked(id);
    if (h) {
        h->wake_pending = 0;
        interp = h->interp;
        c = h->c;
        s = h->s;
        /* Never NULL: SourceCheck queues nothing for a handle
         * without a command, and a handle's command is fixed at open. */
        command = h->command;
        name = h->name;
        Tcl_IncrRefCount(command);
        Tcl_IncrRefCount(name);
    }
    Tcl_MutexUnlock(&g_mutex);
    if (!h) return 1;

    Tcl_Preserve(interp);
    for (int delivered = 0;; delivered++) {
        Tcl_Obj *cmd, *a1, *a2;
        int rc, got, prc = 0;

        /* The script may have destroyed the handle from inside the previous
         * callback: look it up again before touching it. */
        Tcl_MutexLock(&g_mutex);
        h = find_locked(id);
        if (h && delivered >= TC_DELIVER_BATCH) {
            /* The rest after the other sources have had a turn: see the
             * header. */
            h->more = 1;
            Tcl_MutexUnlock(&g_mutex);
            break;
        }
        Tcl_MutexUnlock(&g_mutex);
        if (!h || Tcl_InterpDeleted(interp)) break;

        if (h->failed) break;
        got = next_delivery(c, s, &a1, &a2, &prc);
        if (got == 0) break;
        if (got < 0) {
            /* A poll that failed (a panic caught below; the handle stays
             * valid) answered no "nothing waiting", so no wake would come
             * again and the stream would go silent for good. The script
             * hears of it twice: a background error with the core's
             * message, and the stream's end, closed {reason io}; nothing
             * is polled on this handle after it. */
            Tcl_Obj *d = Tcl_NewDictObj();
            char text[300];
            snprintf(text, sizeof text, "poll failed: %s", tacky_stream_last_error());
            h->failed = 1;
            (void) ts_fail(interp, prc);
            Tcl_BackgroundException(interp, TCL_ERROR);
            Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("reason", 6), Tcl_NewStringObj("io", 2));
            Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("text", 4), Tcl_NewStringObj(text, -1));
            a1 = Tcl_NewStringObj("closed", 6);
            a2 = d;
        }
        cmd = Tcl_DuplicateObj(command);
        Tcl_IncrRefCount(cmd);
        Tcl_ListObjAppendElement(NULL, cmd, name);
        Tcl_ListObjAppendElement(NULL, cmd, a1);
        if (a2) Tcl_ListObjAppendElement(NULL, cmd, a2);
        rc = Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL);
        Tcl_DecrRefCount(cmd);
        if (rc != TCL_OK) Tcl_BackgroundException(interp, rc);
    }
    Tcl_Release(interp);
    Tcl_DecrRefCount(command);
    Tcl_DecrRefCount(name);
    return 1;
}

static tc_handle *
get_handle(Tcl_Interp *interp, Tcl_Obj *nameObj)
{
    return (tc_handle *) atcl_handle_get(interp, handles(interp), nameObj, PKG);
}

/* tacky::core open ?-command PREFIX? */
static int
OpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *command = NULL;
    tc_handle *h;
    Tcl_Size i;
    (void) cd;

    if ((objc % 2) != 1) {
        return atcl_wrong_args(interp, 1, objv, "?-command prefix?");
    }
    for (i = 1; i + 1 < objc; i += 2) {
        const char *opt = Tcl_GetString(objv[i]);
        if (strcmp(opt, "-command") == 0) {
            command = objv[i + 1];
        } else {
            return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "expected -command");
        }
    }
    if (command != NULL && Tcl_GetCharLength(command) == 0) command = NULL;
    /* The prefix gets the event name and the frame appended at each delivery;
     * one that is not a list refused that silently, leaked the frame and ran
     * the callback with no arguments. Refused here, with Tcl's own error. */
    if (command != NULL) {
        Tcl_Size n;
        if (Tcl_ListObjLength(interp, command, &n) != TCL_OK) return TCL_ERROR;
    }

    h = (tc_handle *) Tcl_Alloc(sizeof *h);
    memset(h, 0, sizeof *h);
    h->interp = interp;
    h->thread = Tcl_GetCurrentThread();
    h->command = command;
    if (command) Tcl_IncrRefCount(command);
    table_add(h);
    Tcl_CreateEventSource(SourceSetup, SourceCheck, (void *) h->id);

    h->c = tacky_core_open(tc_notify, (void *) h->id);
    if (h->c == NULL) {
        int rc = tc_fail(interp, TACKY_CORE_E_PANIC);
        table_remove(h);
        Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) h->id);
        if (command) Tcl_DecrRefCount(command);
        Tcl_Free((char *) h);
        return rc;
    }
    h->name = atcl_handle_new(handles(interp), h);
    Tcl_IncrRefCount(h->name);
    Tcl_SetObjResult(interp, h->name);
    return TCL_OK;
}

/* tacky::core call HANDLE FRAME */
static int
CallCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    Tcl_DString ds;
    uint8_t *out = NULL;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle frame");
    if ((h = get_handle(interp, objv[1])) == NULL) return TCL_ERROR;
    frame_in(objv[2], &ds);
    rc = tacky_core_call(h->c, (const uint8_t *) Tcl_DStringValue(&ds),
                         (size_t) Tcl_DStringLength(&ds), &out, &outLen);
    /* An account.add frame carries the password (review 2026-09-29, c L8). */
    atcl_dstring_wipe_free(&ds);
    if (rc != TACKY_CORE_OK) return tc_fail(interp, rc);
    if (out) Tcl_SetObjResult(interp, frame_out(out, outLen));
    return TCL_OK;
}

/* tacky::core poll HANDLE */
static int
PollCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    uint8_t *out = NULL;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((h = get_handle(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_core_poll(h->c, &out, &outLen);
    if (rc != TACKY_CORE_OK) return tc_fail(interp, rc);
    if (out) Tcl_SetObjResult(interp, frame_out(out, outLen));
    return TCL_OK;
}

/* tacky::core destroy HANDLE */
static int
DestroyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    atcl_handles *hs = handles(interp);
    tc_handle *h;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (atcl_handle_get(interp, hs, objv[1], PKG) == NULL) return TCL_ERROR;
    h = (tc_handle *) atcl_handle_take(hs, objv[1]);
    handle_free(h);
    return TCL_OK;
}

/* tacky::core durable HANDLE -- everything handed to the host is on disk:
 * release the deferred acks of every account (LOCALSTORE.md §4). */
static int
DurableCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((h = get_handle(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_core_durable(h->c);
    if (rc != TACKY_CORE_OK) return tc_fail(interp, rc);
    return TCL_OK;
}

/* Which of the liveness options `opt` is, or -1. The table is the command's
 * own (it points at its locals), hence a helper that takes it. */
struct liveness_opt { const char *opt, *key; Tcl_WideInt *val; };

static int
liveness_opt(const char *opt, const void *table, size_t n)
{
    const struct liveness_opt *t = table;
    size_t i;
    for (i = 0; i < n; i++) {
        if (strcmp(opt, t[i].opt) == 0) return (int) i;
    }
    return -1;
}

/* -tls-overrides: a list of dicts {host H ?sha256 HEX? ?ignore_until S?},
 * the certificates the user accepted although they do not verify (CERTPIN;
 * tacky-core's tls_overrides), appended as `,"tls_overrides":[...]`. The
 * fingerprint is checked by the core, which refuses one that is not 32
 * bytes of hex; here only the shape: a dict with a host, a whole
 * ignore_until. */
static int
tls_overrides_json(Tcl_Interp *interp, Tcl_Obj *list, Tcl_DString *ds)
{
    Tcl_Size n, j;
    Tcl_Obj **elems;
    char num[48];
    if (Tcl_ListObjGetElements(interp, list, &n, &elems) != TCL_OK) return TCL_ERROR;
    if (n == 0) return TCL_OK;
    Tcl_DStringAppend(ds, ",\"tls_overrides\":[", -1);
    for (j = 0; j < n; j++) {
        Tcl_Obj *host = NULL, *sha = NULL, *until = NULL;
        Tcl_WideInt secs;
        if (dict_get_or_empty(interp, elems[j], "host", &host) != TCL_OK ||
            dict_get_or_empty(interp, elems[j], "sha256", &sha) != TCL_OK ||
            dict_get_or_empty(interp, elems[j], "ignore_until", &until) != TCL_OK) {
            return TCL_ERROR;
        }
        if (host == NULL || Tcl_GetCharLength(host) == 0) {
            return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-tls-overrides: an entry names no host");
        }
        Tcl_DStringAppend(ds, j ? ",{\"host\":" : "{\"host\":", -1);
        json_string(ds, host);
        if (sha != NULL && Tcl_GetCharLength(sha) > 0) {
            Tcl_DStringAppend(ds, ",\"sha256\":", -1);
            json_string(ds, sha);
        }
        if (until != NULL && Tcl_GetCharLength(until) > 0) {
            if (Tcl_GetWideIntFromObj(interp, until, &secs) != TCL_OK) return TCL_ERROR;
            if (secs < 0) {
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-tls-overrides: ignore_until must be >= 0");
            }
            snprintf(num, sizeof num, ",\"ignore_until\":%lld", (long long) secs);
            Tcl_DStringAppend(ds, num, -1);
        }
        Tcl_DStringAppend(ds, "}", 1);
    }
    Tcl_DStringAppend(ds, "]", 1);
    return TCL_OK;
}

/* tacky::core settings -domain D ... -> JSON
 *
 * The XMPP account settings object account.add/account.configure take
 * (tacky-core's ConfigArg), from the options the conn type has always
 * spoken: the vocabulary the session extension's configure had, checked the same way, with the
 * same words for what is wrong. */
static int
SettingsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *domain = NULL, *host = NULL, *url = NULL, *username = NULL,
            *password = NULL, *resource = NULL, *backoff = NULL, *caPem = NULL,
            *userAgentId = NULL, *deviceName = NULL, *software = NULL, *fastToken = NULL,
            *fastMechanism = NULL, *fastRequest = NULL, *overrides = NULL, *oauthToken = NULL,
            *fastExpiry = NULL;
    const char *tls = "starttls", *mode = "client";
    int port = 5222, autoreconnect = 0, allowPlain = 0, fastInvalidate = 0, oauthDiscover = 0;
    /* The token's count (XEP-0484 §3.3), -1 for none given. */
    Tcl_WideInt fastCount = -1;
    Tcl_WideInt connectTimeout = -1;
    /* The liveness knobs (LIVENESS.md §3), ms; -1 leaves the session's
     * default in place, as connectTimeout does. */
    Tcl_WideInt ackTimeout = -1, probeGrace = -1, resumeTimeout = -1, pingInterval = -1;
    struct liveness_opt liveness[] = {
        {"-ack-timeout",    "ack_timeout_ms",    &ackTimeout},
        {"-probe-grace",    "probe_grace_ms",    &probeGrace},
        {"-resume-timeout", "resume_timeout_ms", &resumeTimeout},
        {"-ping-interval",  "ping_interval_ms",  &pingInterval},
    };
    size_t k;
    int which;
    Tcl_Size i;
    Tcl_DString ds;
    char num[48];
    (void) cd;

    if ((objc % 2) != 1) {
        return atcl_wrong_args(interp, 1, objv,
            "-domain D ?-host H? ?-port P? ?-tls starttls|direct? ?-url U? "
            "?-username U? ?-password P? ?-resource R? ?-mode client|bare|component? "
            "?-autoreconnect 0|1? ?-connect-timeout MS? ?-backoff {MS ...}? "
            "?-ack-timeout MS? ?-probe-grace MS? ?-resume-timeout MS? ?-ping-interval MS? "
            "?-allow-plain 0|1? ?-tls-ca-pem TEXT? ?-tls-overrides {{host H sha256 S ignore_until N} ...}? ?-user-agent-id UUID? ?-device-name NAME? ?-software NAME? "
            "?-fast-token T? ?-fast-token-mechanism M? ?-fast-token-count N? "
            "?-fast-token-expiry TIME? ?-fast-token-invalidate 0|1? ?-fast-request-mechanism M? "
            "?-oauth-token T? ?-oauth-discover 0|1?");
    }
    for (i = 1; i + 1 < objc; i += 2) {
        const char *opt = Tcl_GetString(objv[i]);
        Tcl_Obj *val = objv[i + 1];
        if (strcmp(opt, "-domain") == 0) domain = val;
        else if (strcmp(opt, "-host") == 0) host = val;
        else if (strcmp(opt, "-url") == 0) url = val;
        else if (strcmp(opt, "-username") == 0) username = val;
        else if (strcmp(opt, "-password") == 0) password = val;
        else if (strcmp(opt, "-resource") == 0) resource = val;
        else if (strcmp(opt, "-backoff") == 0) backoff = val;
        else if (strcmp(opt, "-tls-ca-pem") == 0) caPem = val;
        else if (strcmp(opt, "-tls-overrides") == 0) overrides = val;
        else if (strcmp(opt, "-user-agent-id") == 0) userAgentId = val;
        else if (strcmp(opt, "-device-name") == 0) deviceName = val;
        else if (strcmp(opt, "-software") == 0) software = val;
        else if (strcmp(opt, "-fast-token") == 0) fastToken = val;
        else if (strcmp(opt, "-fast-token-mechanism") == 0) fastMechanism = val;
        else if (strcmp(opt, "-fast-request-mechanism") == 0) fastRequest = val;
        else if (strcmp(opt, "-oauth-token") == 0) oauthToken = val;
        else if (strcmp(opt, "-oauth-discover") == 0) {
            if (Tcl_GetBooleanFromObj(interp, val, &oauthDiscover) != TCL_OK) return TCL_ERROR;
        }
        else if (strcmp(opt, "-fast-token-expiry") == 0) fastExpiry = val;
        else if (strcmp(opt, "-fast-token-invalidate") == 0) {
            if (Tcl_GetBooleanFromObj(interp, val, &fastInvalidate) != TCL_OK) return TCL_ERROR;
        } else if (strcmp(opt, "-fast-token-count") == 0) {
            /* "" is the account column's "none", as for the other FAST
             * fields: a token never presented. */
            if (Tcl_GetCharLength(val) == 0) {
                fastCount = -1;
            } else {
                if (Tcl_GetWideIntFromObj(interp, val, &fastCount) != TCL_OK) return TCL_ERROR;
                if (fastCount < 0 || fastCount > 4294967295LL) {
                    return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG",
                                      "-fast-token-count must be a count from 0 to 4294967295");
                }
            }
        }
        else if (strcmp(opt, "-port") == 0) {
            if (Tcl_GetIntFromObj(interp, val, &port) != TCL_OK) return TCL_ERROR;
            if (port < 1 || port > 65535) {
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-port out of range");
            }
        } else if (strcmp(opt, "-autoreconnect") == 0) {
            if (Tcl_GetBooleanFromObj(interp, val, &autoreconnect) != TCL_OK) return TCL_ERROR;
        } else if (strcmp(opt, "-allow-plain") == 0) {
            if (Tcl_GetBooleanFromObj(interp, val, &allowPlain) != TCL_OK) return TCL_ERROR;
        } else if (strcmp(opt, "-connect-timeout") == 0) {
            if (Tcl_GetWideIntFromObj(interp, val, &connectTimeout) != TCL_OK) return TCL_ERROR;
            if (connectTimeout < 0) {
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-connect-timeout must be >= 0");
            }
        } else if ((which = liveness_opt(opt, liveness, sizeof liveness / sizeof liveness[0])) >= 0) {
            if (Tcl_GetWideIntFromObj(interp, val, liveness[which].val) != TCL_OK) return TCL_ERROR;
            if (*liveness[which].val < 0) {
                char msg[96];
                snprintf(msg, sizeof msg, "%s must be >= 0", opt);
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", msg);
            }
        } else if (strcmp(opt, "-tls") == 0) {
            tls = Tcl_GetString(val);
            if (strcmp(tls, "starttls") != 0 && strcmp(tls, "direct") != 0) {
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-tls must be starttls or direct");
            }
        } else if (strcmp(opt, "-mode") == 0) {
            mode = Tcl_GetString(val);
            if (strcmp(mode, "client") != 0 && strcmp(mode, "bare") != 0 &&
                strcmp(mode, "component") != 0) {
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG",
                                  "-mode must be client, bare or component");
            }
        } else {
            char msg[128];
            snprintf(msg, sizeof msg, "unknown option %s", opt);
            return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", msg);
        }
    }
    if (domain == NULL || Tcl_GetCharLength(domain) == 0) {
        return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-domain is required");
    }
    Tcl_DStringInit(&ds);
    Tcl_DStringAppend(&ds, "{\"domain\":", -1);
    json_string(&ds, domain);
    Tcl_DStringAppend(&ds, ",\"endpoint\":{\"kind\":", -1);
    if (url != NULL) {
        Tcl_DStringAppend(&ds, "\"websocket\",\"url\":", -1);
        json_string(&ds, url);
    } else if (host == NULL) {
        /* Nothing named: the session resolves the domain (src/srv.rs in
         * tacky-xmpp) and falls back to it on 5222. */
        Tcl_DStringAppend(&ds, "\"srv\"", -1);
    } else {
        Tcl_DStringAppend(&ds, strcmp(tls, "direct") == 0 ? "\"directtls\"" : "\"starttls\"", -1);
        Tcl_DStringAppend(&ds, ",\"host\":", -1);
        json_string(&ds, host);
        snprintf(num, sizeof num, ",\"port\":%d", port);
        Tcl_DStringAppend(&ds, num, -1);
    }
    Tcl_DStringAppend(&ds, "},\"username\":", -1);
    if (username) json_string(&ds, username); else Tcl_DStringAppend(&ds, "\"\"", 2);
    Tcl_DStringAppend(&ds, ",\"password\":", -1);
    if (password) json_string(&ds, password); else Tcl_DStringAppend(&ds, "\"\"", 2);
    Tcl_DStringAppend(&ds, ",\"resource\":", -1);
    if (resource) json_string(&ds, resource); else Tcl_DStringAppend(&ds, "null", 4);
    Tcl_DStringAppend(&ds, ",\"mode\":\"", -1);
    Tcl_DStringAppend(&ds, mode, -1);
    Tcl_DStringAppend(&ds, "\",\"auto_reconnect\":", -1);
    Tcl_DStringAppend(&ds, autoreconnect ? "true" : "false", -1);
    Tcl_DStringAppend(&ds, ",\"allow_plain\":", -1);
    Tcl_DStringAppend(&ds, allowPlain ? "true" : "false", -1);
    if (connectTimeout >= 0) {
        snprintf(num, sizeof num, ",\"connect_timeout_ms\":%lld", (long long) connectTimeout);
        Tcl_DStringAppend(&ds, num, -1);
    }
    for (k = 0; k < sizeof liveness / sizeof liveness[0]; k++) {
        if (*liveness[k].val < 0) continue;
        snprintf(num, sizeof num, ",\"%s\":%lld", liveness[k].key, (long long) *liveness[k].val);
        Tcl_DStringAppend(&ds, num, -1);
    }
    if (backoff != NULL) {
        Tcl_Size n, k;
        Tcl_Obj **elems;
        if (Tcl_ListObjGetElements(interp, backoff, &n, &elems) != TCL_OK) {
            Tcl_DStringFree(&ds);
            return TCL_ERROR;
        }
        Tcl_DStringAppend(&ds, ",\"backoff_ms\":[", -1);
        for (k = 0; k < n; k++) {
            Tcl_WideInt ms;
            if (Tcl_GetWideIntFromObj(interp, elems[k], &ms) != TCL_OK || ms < 0) {
                Tcl_DStringFree(&ds);
                return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG", "-backoff takes non-negative milliseconds");
            }
            snprintf(num, sizeof num, "%s%lld", k ? "," : "", (long long) ms);
            Tcl_DStringAppend(&ds, num, -1);
        }
        Tcl_DStringAppend(&ds, "]", 1);
    }
    if (caPem != NULL && Tcl_GetCharLength(caPem) > 0) {
        Tcl_DStringAppend(&ds, ",\"tls_extra_roots_pem\":", -1);
        json_string(&ds, caPem);
    }
    if (overrides != NULL && tls_overrides_json(interp, overrides, &ds) != TCL_OK) {
        Tcl_DStringFree(&ds);
        return TCL_ERROR;
    }
    /* An empty value is the Tcl side's "none" for each of these, as it is
     * for the account columns they come from; the FFI treats an empty
     * string the same way, so omitting them here is only tidiness. A token
     * without its mechanism is not sent at all: it could not be presented. */
    if (userAgentId != NULL && Tcl_GetCharLength(userAgentId) > 0) {
        Tcl_DStringAppend(&ds, ",\"user_agent_id\":", -1);
        json_string(&ds, userAgentId);
    }
    if (deviceName != NULL && Tcl_GetCharLength(deviceName) > 0) {
        Tcl_DStringAppend(&ds, ",\"device_name\":", -1);
        json_string(&ds, deviceName);
    }
    if (software != NULL && Tcl_GetCharLength(software) > 0) {
        Tcl_DStringAppend(&ds, ",\"software\":", -1);
        json_string(&ds, software);
    }
    if (fastToken != NULL && Tcl_GetCharLength(fastToken) > 0 &&
        fastMechanism != NULL && Tcl_GetCharLength(fastMechanism) > 0) {
        Tcl_DStringAppend(&ds, ",\"fast_token\":", -1);
        json_string(&ds, fastToken);
        Tcl_DStringAppend(&ds, ",\"fast_token_mechanism\":", -1);
        json_string(&ds, fastMechanism);
        if (fastCount >= 0) {
            snprintf(num, sizeof num, ",\"fast_token_count\":%lld", (long long) fastCount);
            Tcl_DStringAppend(&ds, num, -1);
        }
        if (fastExpiry != NULL && Tcl_GetCharLength(fastExpiry) > 0) {
            Tcl_DStringAppend(&ds, ",\"fast_token_expiry\":", -1);
            json_string(&ds, fastExpiry);
        }
        if (fastInvalidate) {
            Tcl_DStringAppend(&ds, ",\"fast_token_invalidate\":true", -1);
        }
    }
    if (fastRequest != NULL && Tcl_GetCharLength(fastRequest) > 0) {
        Tcl_DStringAppend(&ds, ",\"fast_request_mechanism\":", -1);
        json_string(&ds, fastRequest);
    }
    /* XEP-0493: a bearer token to sign in with, or a dial that only asks
     * where the authorization server is. */
    if (oauthToken != NULL && Tcl_GetCharLength(oauthToken) > 0) {
        Tcl_DStringAppend(&ds, ",\"oauth_token\":", -1);
        json_string(&ds, oauthToken);
    }
    if (oauthDiscover) {
        Tcl_DStringAppend(&ds, ",\"oauth_discover\":true", -1);
    }
    Tcl_DStringAppend(&ds, "}", 1);

    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}


/* tacky::core tree NODE -> JSON */
static int
TreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "node");
    Tcl_DStringInit(&ds);
    /* A node that is not one raises as the session extension's send raised: the message
     * ("node has no tag", "stanza tree too deep") or Tcl's own error for
     * attrs that are not a dict, children that are not a list. */
    if (node_to_json(interp, objv[1], &ds, 0) != TCL_OK) {
        Tcl_DStringFree(&ds);
        return TCL_ERROR;
    }
    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}

/* One key of an event's args, a tree or a list of them, as node dicts. */
static int
decode_trees(Tcl_Interp *interp, Tcl_Obj *args, const char *key, int many)
{
    Tcl_Obj *v, *k;
    if (dict_get_or_empty(interp, args, key, &v) != TCL_OK) return TCL_ERROR;
    if (v == NULL) return TCL_OK;
    k = Tcl_NewStringObj(key, -1);
    Tcl_IncrRefCount(k);
    if (many) {
        Tcl_Size n, i;
        Tcl_Obj **elems;
        Tcl_Obj *list;
        if (Tcl_ListObjGetElements(interp, v, &n, &elems) != TCL_OK) goto fail;
        list = Tcl_NewListObj(0, NULL);
        for (i = 0; i < n; i++) {
            Tcl_Obj *node = tree_to_node(interp, elems[i]);
            if (!node) { Tcl_DecrRefCount(list); goto fail; }
            Tcl_ListObjAppendElement(NULL, list, node);
        }
        Tcl_DictObjPut(NULL, args, k, list);
    } else {
        Tcl_Obj *node = tree_to_node(interp, v);
        if (!node) goto fail;
        Tcl_DictObjPut(NULL, args, k, node);
    }
    Tcl_DecrRefCount(k);
    return TCL_OK;
fail:
    Tcl_DecrRefCount(k);
    return TCL_ERROR;
}

/* tacky::core decode FRAME -> list */
static int
DecodeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *f, *args;
    Tcl_Size n;
    Tcl_Obj **elems;
    const char *text;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "frame");
    text = Tcl_GetStringFromObj(objv[1], &len);
    f = json_parse(interp, (const uint8_t *) text, (size_t) len);
    if (f == NULL) {
        return atcl_error(interp, PKG, TACKY_CORE_E_ARG, "ARG",
                          Tcl_GetString(Tcl_GetObjResult(interp)));
    }
    Tcl_IncrRefCount(f);
    if (Tcl_ListObjGetElements(NULL, f, &n, &elems) == TCL_OK && n == 4
        && strcmp(Tcl_GetString(elems[0]), "event") == 0
        && strcmp(Tcl_GetString(elems[1]), "core") == 0) {
        const char *name = Tcl_GetString(elems[2]);
        int stanza = strcmp(name, "Stanza") == 0, acked = strcmp(name, "Acked") == 0;
        if (stanza || acked) {
            /* f is json_parse's own, held once: unshared, so replaced in
             * place. */
            args = Tcl_DuplicateObj(elems[3]);
            Tcl_IncrRefCount(args);
            if (decode_trees(interp, args, stanza ? "node" : "stanzas", acked) != TCL_OK) {
                Tcl_DecrRefCount(args);
                Tcl_DecrRefCount(f);
                return TCL_ERROR;
            }
            Tcl_ListObjReplace(NULL, f, 3, 1, 1, &args);
            Tcl_DecrRefCount(args);
        }
    }
    Tcl_SetObjResult(interp, f);
    Tcl_DecrRefCount(f);
    return TCL_OK;
}

/* ------------------------------------------------------------------------- */
/* tacky::stream: one connection of the stream core per handle               */

static const char *
ts_code_name(int rc)
{
    switch (rc) {
    case TACKY_STREAM_E_ARG:         return "ARG";
    case TACKY_STREAM_E_STATE:       return "STATE";
    case TACKY_STREAM_E_CLOSED:      return "CLOSED";
    case TACKY_STREAM_E_LENGTH:      return "LENGTH";
    case TACKY_STREAM_E_UNAVAILABLE: return "UNAVAILABLE";
    case TACKY_STREAM_E_PANIC:       return "PANIC";
    default:                         return "OTHER";
    }
}

static int
ts_fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, ts_code_name(rc), tacky_stream_last_error());
}

static int
ts_arg(Tcl_Interp *interp, const char *msg)
{
    return atcl_error(interp, PKG, TACKY_STREAM_E_ARG, "ARG", msg);
}

static atcl_handles *
stream_handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, "tackystream", "tackystream", handle_free);
}

static tc_handle *
get_stream(Tcl_Interp *interp, Tcl_Obj *nameObj)
{
    return (tc_handle *) atcl_handle_get(interp, stream_handles(interp), nameObj, PKG);
}

/* tacky::stream new -command PREFIX */
static int
StreamNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *command;
    tc_handle *h;
    Tcl_Size n;
    (void) cd;
    if (objc != 3 || strcmp(Tcl_GetString(objv[1]), "-command") != 0) {
        return atcl_wrong_args(interp, 1, objv, "-command prefix");
    }
    command = objv[2];
    /* The prefix gets the handle, the kind and the data appended at each
     * delivery: it must be a list, and something. */
    if (Tcl_ListObjLength(interp, command, &n) != TCL_OK) return TCL_ERROR;
    if (n == 0) return ts_arg(interp, "-command is required");

    h = (tc_handle *) Tcl_Alloc(sizeof *h);
    memset(h, 0, sizeof *h);
    h->interp = interp;
    h->thread = Tcl_GetCurrentThread();
    h->command = command;
    Tcl_IncrRefCount(command);
    table_add(h);
    Tcl_CreateEventSource(SourceSetup, SourceCheck, (void *) h->id);

    h->s = tacky_stream_new(tc_notify, (void *) h->id);
    if (h->s == NULL) {
        /* NULL is out of memory, and leaves no message of its own: the
         * slot may hold an older call's. */
        int rc = atcl_error(interp, PKG, TACKY_STREAM_E_PANIC, "PANIC",
                            "tacky_stream_new: out of memory");
        table_remove(h);
        Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) h->id);
        Tcl_DecrRefCount(command);
        Tcl_Free((char *) h);
        return rc;
    }
    h->name = atcl_handle_new(stream_handles(interp), h);
    Tcl_IncrRefCount(h->name);
    Tcl_SetObjResult(interp, h->name);
    return TCL_OK;
}

static tacky_str_t
ts_str(Tcl_Obj *o)
{
    tacky_str_t s;
    Tcl_Size n;
    s.p = Tcl_GetStringFromObj(o, &n);
    s.len = (size_t) n;
    return s;
}

/* One entry of connect's `overrides`: a dict {host H ?sha256 HEX?
 * ?ignore_until SECONDS?} (the -tls-overrides entries lib/taco keeps;
 * sha256_hex is taken for sha256 too). The fingerprint and the host are the
 * core's to check. */
static int
ts_override(Tcl_Interp *interp, Tcl_Obj *entry, tacky_trust_override_t *o)
{
    Tcl_DictSearch search;
    Tcl_Obj *k, *v;
    int done;
    memset(o, 0, sizeof *o);
    if (Tcl_DictObjFirst(interp, entry, &search, &k, &v, &done) != TCL_OK) return TCL_ERROR;
    for (; !done; Tcl_DictObjNext(&search, &k, &v, &done)) {
        const char *key = Tcl_GetString(k);
        if (strcmp(key, "host") == 0) {
            o->host = ts_str(v);
        } else if (strcmp(key, "sha256") == 0 || strcmp(key, "sha256_hex") == 0) {
            o->sha256_hex = ts_str(v);
        } else if (strcmp(key, "ignore_until") == 0) {
            Tcl_WideInt w = 0;
            if (Tcl_GetCharLength(v) > 0 && Tcl_GetWideIntFromObj(interp, v, &w) != TCL_OK) {
                Tcl_DictObjDone(&search);
                return TCL_ERROR;
            }
            o->ignore_until = (int64_t) w;
        } else {
            char msg[160];
            snprintf(msg, sizeof msg, "overrides: unknown key \"%.80s\"", key);
            Tcl_DictObjDone(&search);
            return ts_arg(interp, msg);
        }
    }
    Tcl_DictObjDone(&search);
    return TCL_OK;
}

/* tacky::stream connect H DICT
 *
 * DICT's keys are tacky_stream_config_t's: domain, endpoint srv|tcp|
 * websocket, host, port, url, direct_tls, tls required|prefer|none, ca_pem,
 * overrides, discover_websocket, step_timeout_ms; absent is the zeroed
 * config's (SRV, TLS required). */
static int
StreamConnectCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    tacky_stream_config_t cfg;
    tacky_trust_override_t *ov = NULL;
    Tcl_DictSearch search;
    Tcl_Obj *k, *v;
    int done, rc = TCL_OK;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle config");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    memset(&cfg, 0, sizeof cfg);
    if (Tcl_DictObjFirst(interp, objv[2], &search, &k, &v, &done) != TCL_OK) return TCL_ERROR;
    for (; !done && rc == TCL_OK; Tcl_DictObjNext(&search, &k, &v, &done)) {
        const char *key = Tcl_GetString(k), *val;
        int b;
        Tcl_WideInt w;
        if (strcmp(key, "domain") == 0) cfg.domain = ts_str(v);
        else if (strcmp(key, "host") == 0) cfg.host = ts_str(v);
        else if (strcmp(key, "url") == 0) cfg.url = ts_str(v);
        else if (strcmp(key, "ca_pem") == 0) cfg.ca_pem = ts_str(v);
        else if (strcmp(key, "endpoint") == 0) {
            val = Tcl_GetString(v);
            if (strcmp(val, "srv") == 0) cfg.endpoint = TACKY_STREAM_ENDPOINT_SRV;
            else if (strcmp(val, "tcp") == 0) cfg.endpoint = TACKY_STREAM_ENDPOINT_TCP;
            else if (strcmp(val, "websocket") == 0) cfg.endpoint = TACKY_STREAM_ENDPOINT_WEBSOCKET;
            else rc = ts_arg(interp, "endpoint must be srv, tcp or websocket");
        } else if (strcmp(key, "tls") == 0) {
            val = Tcl_GetString(v);
            if (strcmp(val, "required") == 0) cfg.tls = TACKY_STREAM_TLS_REQUIRED;
            else if (strcmp(val, "prefer") == 0) cfg.tls = TACKY_STREAM_TLS_PREFER;
            else if (strcmp(val, "none") == 0) cfg.tls = TACKY_STREAM_TLS_NONE;
            else rc = ts_arg(interp, "tls must be required, prefer or none");
        } else if (strcmp(key, "port") == 0) {
            if (Tcl_GetWideIntFromObj(interp, v, &w) != TCL_OK) rc = TCL_ERROR;
            else if (w < 0 || w > 65535) rc = ts_arg(interp, "port must be 0 to 65535");
            else cfg.port = (uint16_t) w;
        } else if (strcmp(key, "step_timeout_ms") == 0) {
            if (Tcl_GetWideIntFromObj(interp, v, &w) != TCL_OK) rc = TCL_ERROR;
            else if (w < 0 || w > 4294967295LL) rc = ts_arg(interp, "step_timeout_ms must be 0 to 4294967295");
            else cfg.step_timeout_ms = (uint32_t) w;
        } else if (strcmp(key, "direct_tls") == 0) {
            if (Tcl_GetBooleanFromObj(interp, v, &b) != TCL_OK) rc = TCL_ERROR;
            else cfg.direct_tls = b;
        } else if (strcmp(key, "discover_websocket") == 0) {
            if (Tcl_GetBooleanFromObj(interp, v, &b) != TCL_OK) rc = TCL_ERROR;
            else cfg.discover_websocket = b;
        } else if (strcmp(key, "overrides") == 0) {
            Tcl_Size n, i;
            Tcl_Obj **elems;
            if (Tcl_ListObjGetElements(interp, v, &n, &elems) != TCL_OK) {
                rc = TCL_ERROR;
            } else if (n > 0) {
                if (ov) Tcl_Free((char *) ov);
                ov = (tacky_trust_override_t *) Tcl_Alloc((size_t) n * sizeof *ov);
                for (i = 0; i < n && rc == TCL_OK; i++) rc = ts_override(interp, elems[i], &ov[i]);
                cfg.overrides = ov;
                cfg.n_overrides = (size_t) n;
            }
        } else {
            char msg[160];
            snprintf(msg, sizeof msg, "unknown config key \"%.80s\"", key);
            rc = ts_arg(interp, msg);
        }
    }
    Tcl_DictObjDone(&search);
    if (rc == TCL_OK) {
        int r = tacky_stream_connect(h->s, &cfg);
        if (r != TACKY_STREAM_OK) rc = ts_fail(interp, r);
    }
    if (ov) Tcl_Free((char *) ov);
    return rc;
}

/* tacky::stream open H ATTRS -- the header (to from id version xml:lang
 * xmlns), first and at every restart */
static int
StreamOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    view_buf vb;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle attrs");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (view_header(interp, objv[2], &vb) != TCL_OK) return TCL_ERROR;
    rc = tacky_stream_open(h->s, vb.root);
    view_buf_free(&vb);
    return rc == TACKY_STREAM_OK ? TCL_OK : ts_fail(interp, rc);
}

/* tacky::stream send H NODE -> the bytes it took on the wire */
static int
StreamSendCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    view_buf vb;
    size_t wire = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle node");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (view_from_node(interp, objv[2], &vb) != TCL_OK) return TCL_ERROR;
    rc = tacky_stream_send(h->s, vb.root, &wire);
    view_buf_free(&vb);
    if (rc != TACKY_STREAM_OK) return ts_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) wire));
    return TCL_OK;
}

/* tacky::stream close H ?polite? -- polite (the default) writes the footer
 * and waits for the server's; 0 cuts at once */
static int
StreamCloseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    int polite = 1, rc;
    (void) cd;
    if (objc != 2 && objc != 3) return atcl_wrong_args(interp, 1, objv, "handle ?polite?");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (objc == 3 && Tcl_GetBooleanFromObj(interp, objv[2], &polite) != TCL_OK) return TCL_ERROR;
    rc = tacky_stream_close(h->s, polite);
    return rc == TACKY_STREAM_OK ? TCL_OK : ts_fail(interp, rc);
}

/* tacky::stream binding H exporter|tls12-exporter|end-point -> bytes */
static int
StreamBindingCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const types[] = {"exporter", "tls12-exporter", "end-point", NULL};
    static const int codes[] = {TACKY_STREAM_CB_EXPORTER, TACKY_STREAM_CB_TLS12_EXPORTER,
                                TACKY_STREAM_CB_END_POINT};
    tc_handle *h;
    uint8_t buf[64], *out = buf;
    size_t len = 0, cap = sizeof buf;
    int which, rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle type");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[2], types, "type", 0, &which) != TCL_OK) return TCL_ERROR;
    rc = tacky_stream_binding(h->s, codes[which], buf, sizeof buf, &len);
    if (rc == TACKY_STREAM_E_LENGTH) {
        /* A hash longer than SHA-512's (end-point over an unusual
         * signature): ask again with room. */
        cap = len ? len : 1;
        out = (uint8_t *) Tcl_Alloc(cap);
        rc = tacky_stream_binding(h->s, codes[which], out, cap, &len);
    }
    if (rc == TACKY_STREAM_OK) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    /* The bytes are key material: the copies here go zeroed, the whole
     * buffer (a second call may have answered another length). */
    memset(out, 0, cap);
    if (out != buf) Tcl_Free((char *) out);
    return rc == TACKY_STREAM_OK ? TCL_OK : ts_fail(interp, rc);
}

/* tacky::stream info H -> the link dict */
static int
StreamInfoCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    const tacky_stream_link_t *link = NULL;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_stream_info(h->s, &link);
    if (rc != TACKY_STREAM_OK) return ts_fail(interp, rc);
    Tcl_SetObjResult(interp, link ? view_link(link) : Tcl_NewDictObj());
    return TCL_OK;
}

/* tacky::stream stats H -> {bytes_in bytes_out last_read_ms queued_out} */
static int
StreamStatsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    tacky_stream_stats_t st;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    memset(&st, 0, sizeof st);
    rc = tacky_stream_stats(h->s, &st);
    if (rc != TACKY_STREAM_OK) return ts_fail(interp, rc);
    Tcl_SetObjResult(interp, view_stats(&st));
    return TCL_OK;
}

/* tacky::stream destroy H */
static int
StreamDestroyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    atcl_handles *hs = stream_handles(interp);
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (atcl_handle_get(interp, hs, objv[1], PKG) == NULL) return TCL_ERROR;
    handle_free(atcl_handle_take(hs, objv[1]));
    return TCL_OK;
}

/* tacky::stream now -> ms on a monotonic clock */
static int
StreamNowCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_stream_now_ms()));
    return TCL_OK;
}

#ifdef _WIN32
#define TC_EXPORT __declspec(dllexport)
#else
#define TC_EXPORT __attribute__((visibility("default")))
#endif

TC_EXPORT int
Tackycore_Init(Tcl_Interp *interp)
{
    ATCL_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::core::open",    OpenCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::call",    CallCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::poll",    PollCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::destroy", DestroyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::durable", DurableCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::settings", SettingsCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::tree",    TreeCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::decode",  DecodeCmd,  NULL, NULL);
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::core {"
            " namespace export open call poll destroy durable settings tree decode;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    Tcl_CreateObjCommand2(interp, "::tacky::stream::new",     StreamNewCmd,     NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::connect", StreamConnectCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::open",    StreamOpenCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::send",    StreamSendCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::close",   StreamCloseCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::binding", StreamBindingCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::info",    StreamInfoCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::stats",   StreamStatsCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::destroy", StreamDestroyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::stream::now",     StreamNowCmd,     NULL, NULL);
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::stream {"
            " namespace export new connect open send close binding info stats destroy now;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    if (tackyxml_init(interp) != TCL_OK) return TCL_ERROR;
#ifndef TACKY_WITHOUT_TLS
    if (tackytls_init(interp) != TCL_OK) return TCL_ERROR;
#endif
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
