/*
 * core.c - the `tackycore` Tcl 9 extension, the binding of tacky-core,
 * which provides the one package `tacky::core`: the stream core through the
 * commands here (::tacky::core::stream), and more of the crate's C ABIs
 * from the same Init -- ::tacky::core::xml (xml.c, the XML fragments),
 * ::tacky::core::json (json.c, JSON read through the crate's parser and
 * written by quoting), ::tacky::core::keyring::native (keyring.c, the
 * keyring's one call and the profile lock), ::tacky::core::net::socket
 * (net.c, a TCP connect handed over as a Tcl socket; not in the browser
 * build), ::tacky::core::net::ws (ws.c, a WebSocket client; in the browser
 * build the page's) and ::tacky::core::net::tls (tls.c, the TLS channel;
 * ::tacky::core::tls until 2026-10-07). view.c converts the
 * element view and the reports for all of them. Until 2026-10-07 these were
 * the packages `tackycore`, `tackyxml` and `tackytls`, with the commands
 * ::tacky::stream, ::tacky::xml and ::tacky::tls and the errorcode word ATCL;
 * the keyring was the extension `tacky::keyring::native` (tackykeyring.so)
 * until the core/net regrouping that day.
 *
 *   tacky::core::stream new -command PREFIX                 -> handle
 *   tacky::core::stream connect HANDLE CONFIG
 *   tacky::core::stream open HANDLE ATTRS                   header; restart
 *   tacky::core::stream send HANDLE NODE                    -> wire bytes
 *   tacky::core::stream limit HANDLE BYTES                  XEP-0478 max-bytes; 0 none
 *   tacky::core::stream close HANDLE ?polite?
 *   tacky::core::stream binding HANDLE exporter|tls12-exporter|end-point -> bytes
 *   tacky::core::stream info HANDLE                         -> link dict
 *   tacky::core::stream stats HANDLE                        -> counters dict
 *   tacky::core::stream finish HANDLE MS                    -> 1 done, 0 at the bound
 *   tacky::core::stream destroy HANDLE
 *   tacky::core::stream now                                 -> monotonic ms
 *
 * One handle is one connection of the stream core (tacky_core.h): CONFIG
 * is tacky_stream_config_t as a dict (domain, endpoint srv|tcp|websocket,
 * host, port, url, direct_tls, tls required|prefer|none, ca_pem, overrides
 * as a list of {host sha256 ignore_until ignore_sha256} dicts, discover_websocket,
 * happy_eyeballs, public_only, step_timeout_ms, lang), ATTRS the header's attribute dict,
 * NODE the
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
 * Errors raise {TACKY tacky::core <code> <NAME>} with the header's codes and
 * names: ARG, STATE, CLOSED, LENGTH, UNAVAILABLE, PANIC, OTHER, and
 * BAD_HANDLE. Every build has them, the browser's too: its core is the
 * stream core over the page's WebSocket (TACKY_WITHOUT_TLS leaves out only
 * the TLS commands, tls.c, and __EMSCRIPTEN__ the net commands, net.c).
 *
 * Delivery. The stream's wake (which runs on the stream's I/O thread)
 * marks the handle as having events and alerts the interpreter's thread
 * (Tcl_ThreadAlert), through a mutex-guarded id table, so a handle
 * destroyed while a wakeup is in flight is simply not found. Each handle
 * is an event source of that thread: its check proc turns the mark into a
 * Tcl_Event, and the event proc drains tacky_stream_poll there, calling
 * the prefix for each event, a batch of 16 at a time. A batch that stops
 * short marks the handle again instead of queueing the next event itself:
 * the next batch is queued by the check proc, which Tcl runs only once the
 * queue is empty, after the notifier's poll -- so the timer handlers that
 * came due and the file events that came in meanwhile are queued ahead of
 * it and served between two batches. An event that queued its successor
 * at the tail starved them for as long as events kept coming
 * (Tcl_DoOneEvent services a queued event before it asks any event
 * source), which held an `after` timer -- backend's durable fallback, a
 * browser host's store sync -- and an in-process peer's socket until the
 * whole flood was in. Idle callbacks still wait for the backlog: an event
 * is pending whenever the stream has one.
 *
 * Until 2026-10-07 the same delivery carried the frames of `tacky::core`,
 * the Rust session's commands, which went with that session.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../common.h"
#include "core.h"
#include "view.h"

#define PKG "tacky::core"
#define PKG_VERSION "0.1"

/* How many events one wakeup delivers before yielding the thread. */
#define TC_DELIVER_BATCH 16

typedef struct tc_handle {
    tacky_stream_t *s;         /* the handle's stream */
    Tcl_Interp *interp;
    Tcl_ThreadId thread;
    Tcl_Obj *command;          /* prefix, or NULL */
    Tcl_Obj *name;
    uintptr_t id;
    int wake_pending;          /* a DeliverEvents event is queued; g_mutex */
    int more;                  /* events may be waiting; g_mutex */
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

static int DeliverEvents(Tcl_Event *evPtr, int flags);

/* Whether the check proc has an event to queue for h. */
static int
wake_due_locked(tc_handle *h)
{
    return h->more && !h->wake_pending && h->command != NULL;
}

/* The event source's setup proc, on the handle's thread: events waiting
 * mean the notifier must not block. File events only, as DeliverEvents. */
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
        e->ev.proc = DeliverEvents;
        e->ev.nextPtr = NULL;
        e->id = h->id;
        Tcl_QueueEvent(&e->ev, TCL_QUEUE_TAIL);
    }
    Tcl_MutexUnlock(&g_mutex);
}

/* The stream's wake. Any thread. Nothing but a wakeup: the mark, and the alert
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

static void
handle_free(void *p)
{
    tc_handle *h = (tc_handle *) p;
    /* Out of the table first: a wake from here on finds nothing. Then the
     * stream, whose destroy waits for a wake already running. */
    table_remove(h);
    /* A no-op on another thread than the one that opened it; the source
     * left behind finds no handle by its id and does nothing. */
    Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) h->id);
    /* The stream's destroy cuts without joining, and its wake never runs
     * once it has returned. */
    tacky_stream_destroy(h->s);
    if (h->command) Tcl_DecrRefCount(h->command);
    Tcl_DecrRefCount(h->name);
    Tcl_Free((char *) h);
}

/* One tacky::core::stream event as {*}PREFIX H KIND DATA's KIND and DATA, built
 * from the view before the next poll drops it; NULL for a kind this file
 * does not know (skipped). */
static Tcl_Obj *
stream_event(const tacky_stream_event_t *ev, const char **kind)
{
    static const char *const levels[] = {"", "error", "warn", "info", "debug"};
    static const char *const reasons[] = {"", "io", "tls", "cert", "timeout", "resolve", "eof", "refused", "oversize"};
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
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("reason", 6), ev->code >= 1 && ev->code <= 8
                       ? Tcl_NewStringObj(reasons[ev->code], -1) : Tcl_NewIntObj(ev->code));
        Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("text", 4), view_str(ev->text));
        return d;
    default:
        return NULL;
    }
}

static int ts_fail(Tcl_Interp *interp, int rc);

/* The next event of stream s as the arguments to append to the prefix,
 * KIND and DATA: 1 with them set, 0 when nothing waits, -1 when the poll
 * failed (*rc its code, the message in tacky_stream_last_error()). */
static int
next_delivery(tacky_stream_t *s, Tcl_Obj **a1, Tcl_Obj **a2, int *rc)
{
    *a1 = *a2 = NULL;
    for (;;) {
        tacky_stream_event_t ev;
        const char *kind = NULL;
        Tcl_Obj *data;
        memset(&ev, 0, sizeof ev);
        *rc = tacky_stream_poll(s, &ev);
        if (*rc != TACKY_STREAM_OK) return -1;
        if (ev.kind == TACKY_STREAM_EV_NONE) return 0;
        data = stream_event(&ev, &kind);
        /* Copied: the view (an element may carry a token) goes now, not at
         * the next poll. */
        tacky_stream_release(s);
        if (data == NULL) continue;
        *a1 = Tcl_NewStringObj(kind, -1);
        *a2 = data;
        return 1;
    }
}

static int
DeliverEvents(Tcl_Event *evPtr, int flags)
{
    tc_event *e = (tc_event *) evPtr;
    tc_handle *h;
    Tcl_Interp *interp = NULL;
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
        got = next_delivery(s, &a1, &a2, &prc);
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
        Tcl_ListObjAppendElement(NULL, cmd, a2);
        rc = Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL);
        Tcl_DecrRefCount(cmd);
        if (rc != TCL_OK) Tcl_BackgroundException(interp, rc);
    }
    Tcl_Release(interp);
    Tcl_DecrRefCount(command);
    Tcl_DecrRefCount(name);
    return 1;
}

/* ------------------------------------------------------------------------- */
/* tacky::core::stream: one connection of the stream core per handle               */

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

/* tacky::core::stream new -command PREFIX */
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

/* ts_str of a value nested inside one of the config's values (an
 * override's field, the proxy's), kept alive in `pins` until connect has
 * read it: a later key handed the same Tcl value may re-type it (a list
 * read as a dict drops a duplicate key's element, a dict read as an
 * integer frees its values), and the borrowed string would go with the
 * element that held it (RVL-C L2). The config's own values are the dict's
 * and live through the call. */
static tacky_str_t
ts_pinned(Tcl_Obj *o, Tcl_Obj *pins)
{
    Tcl_ListObjAppendElement(NULL, pins, o);
    return ts_str(o);
}

/* One entry of connect's `overrides`: a dict {host H ?sha256 HEX?
 * ?ignore_until SECONDS? ?ignore_sha256 HEX?} (the -tls-overrides entries
 * tacky/xmpp/client keeps; sha256_hex is taken for sha256 too). The fingerprint and the host are the
 * core's to check. */
static int
ts_override(Tcl_Interp *interp, Tcl_Obj *entry, tacky_trust_override_t *o, Tcl_Obj *pins)
{
    Tcl_DictSearch search;
    Tcl_Obj *k, *v;
    int done;
    memset(o, 0, sizeof *o);
    if (Tcl_DictObjFirst(interp, entry, &search, &k, &v, &done) != TCL_OK) return TCL_ERROR;
    for (; !done; Tcl_DictObjNext(&search, &k, &v, &done)) {
        const char *key = Tcl_GetString(k);
        if (strcmp(key, "host") == 0) {
            o->host = ts_pinned(v, pins);
        } else if (strcmp(key, "sha256") == 0 || strcmp(key, "sha256_hex") == 0) {
            o->sha256_hex = ts_pinned(v, pins);
        } else if (strcmp(key, "ignore_sha256") == 0) {
            o->ignore_sha256_hex = ts_pinned(v, pins);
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

/* tacky::core::stream connect H DICT
 *
 * DICT's keys are tacky_stream_config_t's: domain, endpoint srv|tcp|
 * websocket, host, port, url, direct_tls, tls required|prefer|none, ca_pem,
 * overrides, discover_websocket, happy_eyeballs (since 1.2.0), public_only
 * (since 1.3.8),
 * step_timeout_ms, proxy, lang (since 1.3.0); absent is the
 * zeroed config's (SRV, TLS required). proxy is "" or a dict {host H port
 * N ?username U? ?password W?}: a SOCKS5 proxy every candidate goes
 * through (tacky_core.h, proxy_host). */
static int
StreamConnectCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    tacky_stream_config_t cfg;
    tacky_trust_override_t *ov = NULL;
    Tcl_DictSearch search;
    Tcl_Obj *k, *v, *pins;
    int done, rc = TCL_OK;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle config");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    memset(&cfg, 0, sizeof cfg);
    if (Tcl_DictObjFirst(interp, objv[2], &search, &k, &v, &done) != TCL_OK) return TCL_ERROR;
    pins = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(pins);
    for (; !done && rc == TCL_OK; Tcl_DictObjNext(&search, &k, &v, &done)) {
        const char *key = Tcl_GetString(k), *val;
        int b;
        Tcl_WideInt w;
        if (strcmp(key, "domain") == 0) cfg.domain = ts_str(v);
        else if (strcmp(key, "host") == 0) cfg.host = ts_str(v);
        else if (strcmp(key, "url") == 0) cfg.url = ts_str(v);
        else if (strcmp(key, "ca_pem") == 0) cfg.ca_pem = ts_str(v);
        else if (strcmp(key, "lang") == 0) cfg.lang = ts_str(v);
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
        } else if (strcmp(key, "happy_eyeballs") == 0) {
            if (Tcl_GetBooleanFromObj(interp, v, &b) != TCL_OK) rc = TCL_ERROR;
            else cfg.happy_eyeballs = b;
        } else if (strcmp(key, "public_only") == 0) {
            if (Tcl_GetBooleanFromObj(interp, v, &b) != TCL_OK) rc = TCL_ERROR;
            else cfg.public_only = b;
        } else if (strcmp(key, "proxy") == 0) {
            Tcl_Obj *pv;
            if (Tcl_GetCharLength(v) == 0) continue;
            if (atcl_dict_get(interp, v, "host", &pv) != TCL_OK) {
                rc = TCL_ERROR;
            } else if (pv == NULL || Tcl_GetCharLength(pv) == 0) {
                rc = ts_arg(interp, "proxy takes a dict with a host and a port");
            } else {
                cfg.proxy_host = ts_pinned(pv, pins);
                if (atcl_dict_get(interp, v, "port", &pv) != TCL_OK) rc = TCL_ERROR;
                else if (pv == NULL || Tcl_GetWideIntFromObj(NULL, pv, &w) != TCL_OK || w < 1 || w > 65535)
                    rc = ts_arg(interp, "proxy's port must be 1 to 65535");
                else cfg.proxy_port = (uint16_t) w;
                if (rc == TCL_OK && atcl_dict_get(interp, v, "username", &pv) == TCL_OK && pv)
                    cfg.proxy_username = ts_pinned(pv, pins);
                if (rc == TCL_OK && atcl_dict_get(interp, v, "password", &pv) == TCL_OK && pv)
                    cfg.proxy_password = ts_pinned(pv, pins);
            }
        } else if (strcmp(key, "overrides") == 0) {
            Tcl_Size n, i;
            Tcl_Obj **elems;
            if (Tcl_ListObjGetElements(interp, v, &n, &elems) != TCL_OK) {
                rc = TCL_ERROR;
            } else if (n > 0) {
                if (ov) Tcl_Free((char *) ov);
                ov = (tacky_trust_override_t *) Tcl_Alloc((size_t) n * sizeof *ov);
                for (i = 0; i < n && rc == TCL_OK; i++) rc = ts_override(interp, elems[i], &ov[i], pins);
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
    Tcl_DecrRefCount(pins);
    return rc;
}

/* tacky::core::stream open H ATTRS -- the header (to from id version xml:lang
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

/* tacky::core::stream send H NODE -> the bytes it took on the wire */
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

/* tacky::core::stream limit H BYTES -- the most one element may take on the
 * wire from now on (the server's XEP-0478 max-bytes); 0 none beyond the
 * writer's own 1 MiB. A longer send is then ARG, nothing written. */
static int
StreamLimitCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    Tcl_WideInt n;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle bytes");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(NULL, objv[2], &n) != TCL_OK || n < 0) {
        return ts_arg(interp, "limit: bytes must be a count, 0 for none");
    }
    if ((Tcl_WideUInt) n > (Tcl_WideUInt) SIZE_MAX) n = (Tcl_WideInt) SIZE_MAX;
    rc = tacky_stream_set_max_bytes(h->s, (size_t) n);
    return rc == TACKY_STREAM_OK ? TCL_OK : ts_fail(interp, rc);
}

/* tacky::core::stream close H ?polite? -- polite (the default) writes the footer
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

/* tacky::core::stream binding H exporter|tls12-exporter|end-point -> bytes */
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

/* tacky::core::stream info H -> the link dict */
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

/* tacky::core::stream stats H -> {bytes_in bytes_out last_read_ms queued_out} */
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

/* tacky::core::stream destroy H */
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

/* tacky::core::stream finish H MS -> 1|0 -- let a polite close under way
 * finish before the destroy (tacky_stream_finish): blocks MS at most;
 * 1 when it has finished or none was under way, 0 at the bound */
static int
StreamFinishCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tc_handle *h;
    Tcl_WideInt ms;
    int finished = 1, rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle ms");
    if ((h = get_stream(interp, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(NULL, objv[2], &ms) != TCL_OK || ms < 0) {
        return ts_arg(interp, "finish: ms must be a count of milliseconds");
    }
    if (ms > (Tcl_WideInt) UINT32_MAX) ms = (Tcl_WideInt) UINT32_MAX;
    rc = tacky_stream_finish(h->s, (uint32_t) ms, &finished);
    if (rc != TACKY_STREAM_OK) return ts_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(finished));
    return TCL_OK;
}

/* tacky::core::stream now -> ms on a monotonic clock */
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
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::new",     StreamNewCmd,     NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::connect", StreamConnectCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::open",    StreamOpenCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::send",    StreamSendCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::limit",   StreamLimitCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::close",   StreamCloseCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::binding", StreamBindingCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::info",    StreamInfoCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::stats",   StreamStatsCmd,   NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::finish",  StreamFinishCmd,  NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::destroy", StreamDestroyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::stream::now",     StreamNowCmd,     NULL, NULL);
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::core::stream {"
            " namespace export new connect open send limit close binding info stats finish destroy now;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    if (tackyxml_init(interp) != TCL_OK) return TCL_ERROR;
    if (tackyjson_init(interp) != TCL_OK) return TCL_ERROR;
    if (tackykeyring_init(interp) != TCL_OK) return TCL_ERROR;
    if (tackyws_init(interp) != TCL_OK) return TCL_ERROR;
#ifndef __EMSCRIPTEN__
    if (tackynet_init(interp) != TCL_OK) return TCL_ERROR;
#endif
#ifndef TACKY_WITHOUT_TLS
    if (tackytls_init(interp) != TCL_OK) return TCL_ERROR;
#endif
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
