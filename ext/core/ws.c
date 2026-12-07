/*
 * ws.c - the WebSocket commands of the `tacky::core` package (the
 * tackycore extension), over tacky-core's client (tacky_net_ws_*,
 * src/ffi/net/ws.rs): a generic RFC 6455 client for a host's own protocol,
 * event-driven like net::socket. ::tacky::core::net's third child, beside
 * socket (net.c) and tls (tls.c).
 *
 *   tacky::core::net::ws::connect URL ?-headers DICT? ?-protocols LIST?
 *        ?-timeout MS? ?-proxy P? ?-cafile PATH? ?-overrides LIST?
 *        -command CB ?-event CB?                                   -> H
 *   $H send -text STRING | -binary BYTES
 *   $H ping ?BYTES?
 *   $H close ?CODE? ?REASON?
 *   $H destroy
 *
 * `connect` answers at once with H, a command in ::tacky::core::net::ws,
 * and dials URL (ws:// or wss://, no user or password in it) in the
 * background: natively by the stream core's resolve and dial (through the
 * SOCKS5 proxy P, the -proxy dict of net::socket::connect, when one is
 * named: it is asked for the URL's host and resolves it), TLS by the
 * stream core's rustls and trust -- the platform's roots, -cafile's PEM
 * anchors beside them, and -overrides, the user's pins and exceptions as
 * the stream's config takes them (a list of {host H ?sha256 HEX?
 * ?ignore_until SECONDS? ?ignore_sha256 HEX?}) -- then the HTTP Upgrade
 * with -headers (a dict of extra request headers; not the ones the client
 * writes itself) and -protocols (the subprotocols offered, in order).
 * -timeout bounds all of it, in milliseconds (30000 when not given; 0 is
 * the same). No compression is offered. In the browser build the page's
 * own WebSocket does it, and -headers, -proxy, -cafile, -overrides and
 * `ping` are refused (UNAVAILABLE): a page sets no header and sends no
 * ping, and the browser proxies and checks certificates itself.
 *
 * CB is called once, from the event loop and never inside `connect`:
 *
 *   {*}CB H {ok 1 protocol P peer IP port N tls 0|1 exception 0|1 pinned 0|1}
 *   {*}CB H {ok 0 kind resolve|refused|timeout|tls|handshake|io|cancelled error TEXT}
 *
 * P is the subprotocol the server chose ("" none); IP and N the address
 * reached (the proxy's through one; "" in the browser); `exception` and
 * `pinned` say the certificate passed only by the user's exception (so
 * possibly anyone's) or by a pin, as the stream's link does. After ok 0, H
 * is gone. After ok 1 the connection's events go to the -event prefix (CB
 * when there is none):
 *
 *   {*}EV H {type text data STRING}
 *   {*}EV H {type binary data BYTES}
 *   {*}EV H {type pong data BYTES}
 *   {*}EV H {type error error TEXT}            what ended it, when a failure
 *   {*}EV H {type close code C reason R clean 0|1}
 *
 * `close` is always the last, and H is gone once it is delivered: the
 * server's code and reason, 1005 for a close frame without a code, 1006
 * for a connection that ended without one (the server dropped it, the
 * socket failed), 1009 for a message past 1 MiB, 1002 for a server that
 * broke the protocol; `clean` 1 when both close frames were exchanged.
 * `send` takes a message of at most 1 MiB once ok 1 came (STATE before,
 * and after a close or the end; FULL while 8 MiB wait to be written);
 * `ping` a payload of at most 125 bytes, its pong an event; `close` starts
 * the close handshake with CODE (1000 when not given; 1000 or 3000 to
 * 4999) and REASON (at most 123 bytes), its `close` event within 5 s.
 * `destroy` (or `rename H {}`) ends the connection at once, with no close
 * frame and no further callback. Deleting the interpreter destroys every
 * connection it made. An error in a callback is a background error.
 *
 * Errors raise {TACKY tacky::core::net::ws <code> <NAME>} with the codes
 * of tacky_ffi.h: ARG, STATE, IO, PANIC, UNAVAILABLE, FULL, OTHER.
 *
 * Delivery is net.c's and the stream's: the library's wake (on the
 * connection's thread, or the page's callback) marks the connection and
 * alerts the interpreter's thread through a mutex-guarded id table; each
 * connection is an event source whose check proc queues one Tcl_Event,
 * which delivers at most 16 events and leaves the rest to the next check,
 * so timers and file events are served between batches. A callback that
 * destroys H ends the batch.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../common.h"
#include "core.h"
#include "view.h"

#define PKG "tacky::core::net::ws"
#define WS_BATCH 16

typedef struct tw_conn {
    tacky_net_ws_t *s;
    Tcl_Interp *interp;
    Tcl_ThreadId thread;
    Tcl_Obj *command;           /* CB */
    Tcl_Obj *event;             /* EV */
    Tcl_Obj *name;              /* H, fully qualified */
    Tcl_Command token;          /* H's command; NULL once deleted */
    uintptr_t id;
    int more;                   /* woken, not yet queued; g_mutex */
    int queued;                 /* a Tcl_Event is queued; g_mutex */
    struct tw_conn *next;
} tw_conn;

TCL_DECLARE_MUTEX(g_mutex)
static tw_conn *g_conns = NULL;
static uintptr_t g_next_id = 1;

static tw_conn *
find_locked(uintptr_t id)
{
    tw_conn *p;
    for (p = g_conns; p; p = p->next) {
        if (p->id == id) return p;
    }
    return NULL;
}

static void
table_add(tw_conn *n)
{
    Tcl_MutexLock(&g_mutex);
    n->id = g_next_id++;
    n->next = g_conns;
    g_conns = n;
    Tcl_MutexUnlock(&g_mutex);
}

static void
table_remove(tw_conn *n)
{
    tw_conn **pp;
    Tcl_MutexLock(&g_mutex);
    for (pp = &g_conns; *pp; pp = &(*pp)->next) {
        if (*pp == n) { *pp = n->next; break; }
    }
    Tcl_MutexUnlock(&g_mutex);
}

typedef struct {
    Tcl_Event ev;
    uintptr_t id;
} tw_event;

static int Deliver(Tcl_Event *evPtr, int flags);

static void
SourceSetup(void *cd, int flags)
{
    static const Tcl_Time zero = {0, 0};
    tw_conn *n;
    int due;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) cd);
    due = n && n->more && !n->queued;
    Tcl_MutexUnlock(&g_mutex);
    if (due) Tcl_SetMaxBlockTime(&zero);
}

static void
SourceCheck(void *cd, int flags)
{
    tw_conn *n;
    tw_event *e;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) cd);
    if (n && n->more && !n->queued) {
        n->more = 0;
        n->queued = 1;
        e = (tw_event *) Tcl_Alloc(sizeof *e);
        e->ev.proc = Deliver;
        e->ev.nextPtr = NULL;
        e->id = n->id;
        Tcl_QueueEvent(&e->ev, TCL_QUEUE_TAIL);
    }
    Tcl_MutexUnlock(&g_mutex);
}

/* The library's wake: the mark and the alert, nothing else. */
static void
tw_wake(void *ud)
{
    tw_conn *n;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) ud);
    if (n) {
        n->more = 1;
        Tcl_ThreadAlert(n->thread);
    }
    Tcl_MutexUnlock(&g_mutex);
}

static atcl_handles *conn_handles(Tcl_Interp *interp);

/* Out of every table, its command deleted, the library's connection
 * destroyed (at once, no close frame), the struct freed. */
static void
conn_free(tw_conn *n)
{
    Tcl_Command token = n->token;
    table_remove(n);
    Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) n->id);
    if (n->name) (void) atcl_handle_take(conn_handles(n->interp), n->name);
    n->token = NULL;
    if (token) Tcl_DeleteCommandFromToken(n->interp, token);
    if (n->s) tacky_net_ws_destroy(n->s);
    Tcl_DecrRefCount(n->command);
    if (n->event) Tcl_DecrRefCount(n->event);
    if (n->name) Tcl_DecrRefCount(n->name);
    Tcl_Free((char *) n);
}

/* H's delete proc: `rename H {}`, `destroy`, the namespace's deletion. */
static void
conn_cmd_deleted(void *cd)
{
    tw_conn *n = (tw_conn *) cd;
    if (n->token == NULL) return;      /* conn_free deleting it */
    n->token = NULL;
    conn_free(n);
}

/* The handle table's closer, at the interpreter's deletion. */
static void
conn_close(void *p)
{
    tw_conn *n = (tw_conn *) p;
    /* The table is going: nothing to take the name out of. */
    if (n->name) { Tcl_DecrRefCount(n->name); n->name = NULL; }
    conn_free(n);
}

static atcl_handles *
conn_handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, "tackyws", "ws", conn_close);
}

static const char *
kind_name(int kind)
{
    switch (kind) {
    case TACKY_NET_WS_K_RESOLVE:   return "resolve";
    case TACKY_NET_WS_K_REFUSED:   return "refused";
    case TACKY_NET_WS_K_TIMEOUT:   return "timeout";
    case TACKY_NET_WS_K_TLS:       return "tls";
    case TACKY_NET_WS_K_HANDSHAKE: return "handshake";
    case TACKY_NET_WS_K_CANCELLED: return "cancelled";
    default:                       return "io";
    }
}

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_NET_WS_E_ARG:         return "ARG";
    case TACKY_NET_WS_E_STATE:       return "STATE";
    case TACKY_NET_WS_E_IO:          return "IO";
    case TACKY_NET_WS_E_PANIC:       return "PANIC";
    case TACKY_NET_WS_E_UNAVAILABLE: return "UNAVAILABLE";
    case TACKY_NET_WS_E_FULL:        return "FULL";
    default:                         return "OTHER";
    }
}

static int
ws_fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, code_name(rc), tacky_net_ws_last_error());
}

static int
ws_arg(Tcl_Interp *interp, const char *msg)
{
    return atcl_error(interp, PKG, TACKY_NET_WS_E_ARG, "ARG", msg);
}

static void
put(Tcl_Obj *d, const char *k, Tcl_Obj *v)
{
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(k, -1), v);
}

static Tcl_Obj *
bytes_obj(const tacky_net_ws_event_t *ev)
{
    return Tcl_NewByteArrayObj(ev->data, (Tcl_Size) ev->len);
}

/* A text message as it came, a NUL in it included (view_str would make
 * one U+FFFD: a message is the peer's data, not a name to show). The
 * library hands UTF-8 proper. */
static Tcl_Obj *
text_obj(const tacky_net_ws_event_t *ev)
{
    Tcl_DString ds;
    Tcl_Obj *o;
    Tcl_Encoding utf8;
    if (ev->len == 0) return Tcl_NewObj();
    utf8 = Tcl_GetEncoding(NULL, "utf-8");
    (void) Tcl_ExternalToUtfDStringEx(NULL, utf8, (const char *) ev->data, (Tcl_Size) ev->len,
                                      TCL_ENCODING_PROFILE_REPLACE, &ds, NULL);
    Tcl_FreeEncoding(utf8);
    o = Tcl_NewStringObj(Tcl_DStringValue(&ds), Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    return o;
}

/* {*}PREFIX H DATA, evaluated at the global level; an error is a
 * background error. */
static void
call(Tcl_Interp *interp, Tcl_Obj *prefix, Tcl_Obj *name, Tcl_Obj *data)
{
    Tcl_Obj *cmd = Tcl_DuplicateObj(prefix);
    int rc;
    Tcl_IncrRefCount(cmd);
    Tcl_ListObjAppendElement(NULL, cmd, name);
    Tcl_ListObjAppendElement(NULL, cmd, data);
    rc = Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL);
    if (rc != TCL_OK) Tcl_BackgroundException(interp, rc);
    Tcl_DecrRefCount(cmd);
}

/* A batch of events: OPEN and FAILED to CB, the rest to EV; FAILED and
 * CLOSE free the connection before their callback. */
static int
Deliver(Tcl_Event *evPtr, int flags)
{
    tw_event *e = (tw_event *) evPtr;
    uintptr_t id = e->id;
    tw_conn *n;
    int i;

    if (!(flags & TCL_FILE_EVENTS)) return 0;
    Tcl_MutexLock(&g_mutex);
    n = find_locked(id);
    if (n) n->queued = 0;
    Tcl_MutexUnlock(&g_mutex);
    if (!n) return 1;

    for (i = 0; i < WS_BATCH; i++) {
        tacky_net_ws_event_t ev;
        Tcl_Interp *interp;
        Tcl_Obj *d, *prefix, *name;
        int last = 0, rc;

        Tcl_MutexLock(&g_mutex);
        n = find_locked(id);
        Tcl_MutexUnlock(&g_mutex);
        if (!n) return 1;              /* a callback destroyed it */
        interp = n->interp;

        memset(&ev, 0, sizeof ev);
        rc = tacky_net_ws_poll(n->s, &ev);
        d = Tcl_NewDictObj();
        if (rc != TACKY_NET_WS_OK) {
            /* A poll that failed would never bring the end: it is here. */
            put(d, "type", Tcl_NewStringObj("close", -1));
            put(d, "code", Tcl_NewIntObj(1006));
            put(d, "reason", Tcl_ObjPrintf("poll failed: %s", tacky_net_ws_last_error()));
            put(d, "clean", Tcl_NewIntObj(0));
            last = 1;
        } else {
            switch (ev.type) {
            case TACKY_NET_WS_EV_NONE:
                Tcl_DecrRefCount(d);
                return 1;
            case TACKY_NET_WS_EV_OPEN:
                put(d, "ok", Tcl_NewIntObj(1));
                put(d, "protocol", view_str(ev.text));
                put(d, "peer", view_str(ev.peer));
                put(d, "port", Tcl_NewIntObj(ev.port));
                put(d, "tls", Tcl_NewIntObj(ev.tls != 0));
                put(d, "exception", Tcl_NewIntObj(ev.exception != 0));
                put(d, "pinned", Tcl_NewIntObj(ev.pinned != 0));
                break;
            case TACKY_NET_WS_EV_FAILED:
                put(d, "ok", Tcl_NewIntObj(0));
                put(d, "kind", Tcl_NewStringObj(kind_name(ev.kind), -1));
                put(d, "error", view_str(ev.text));
                last = 1;
                break;
            case TACKY_NET_WS_EV_TEXT:
                put(d, "type", Tcl_NewStringObj("text", -1));
                put(d, "data", text_obj(&ev));
                break;
            case TACKY_NET_WS_EV_BINARY:
                put(d, "type", Tcl_NewStringObj("binary", -1));
                put(d, "data", bytes_obj(&ev));
                break;
            case TACKY_NET_WS_EV_PONG:
                put(d, "type", Tcl_NewStringObj("pong", -1));
                put(d, "data", bytes_obj(&ev));
                break;
            case TACKY_NET_WS_EV_ERROR:
                put(d, "type", Tcl_NewStringObj("error", -1));
                put(d, "error", view_str(ev.text));
                break;
            default: /* CLOSE */
                put(d, "type", Tcl_NewStringObj("close", -1));
                put(d, "code", Tcl_NewIntObj(ev.code));
                put(d, "reason", view_str(ev.text));
                put(d, "clean", Tcl_NewIntObj(ev.clean != 0));
                last = 1;
                break;
            }
        }
        tacky_net_ws_release(n->s);
        prefix = (ev.type == TACKY_NET_WS_EV_OPEN || ev.type == TACKY_NET_WS_EV_FAILED || n->event == NULL)
            ? n->command : n->event;
        Tcl_IncrRefCount(prefix);
        name = n->name;
        Tcl_IncrRefCount(name);
        Tcl_IncrRefCount(d);
        if (last) conn_free(n);
        Tcl_Preserve(interp);
        call(interp, prefix, name, d);
        Tcl_Release(interp);
        Tcl_DecrRefCount(d);
        Tcl_DecrRefCount(name);
        Tcl_DecrRefCount(prefix);
        if (last) return 1;
    }
    /* More may wait: the next batch comes from the check proc. */
    Tcl_MutexLock(&g_mutex);
    n = find_locked(id);
    if (n) {
        n->more = 1;
        Tcl_ThreadAlert(n->thread);
    }
    Tcl_MutexUnlock(&g_mutex);
    return 1;
}

/* OBJ as UTF-8 proper into DS (initialised here, freed by the caller): no
 * Tcl-internal C0 80, no lone surrogate. `nul` 0 refuses a NUL. 0 when
 * it is not. */
static int
strict_utf8(Tcl_Obj *obj, Tcl_DString *ds, int nul)
{
    Tcl_Size len;
    const char *s = Tcl_GetStringFromObj(obj, &len);
    Tcl_Encoding utf8 = Tcl_GetEncoding(NULL, "utf-8");
    int ok = Tcl_UtfToExternalDStringEx(NULL, utf8, s, len, TCL_ENCODING_PROFILE_STRICT, ds, NULL) == TCL_OK
        && (nul || memchr(Tcl_DStringValue(ds), 0, (size_t) Tcl_DStringLength(ds)) == NULL);
    Tcl_FreeEncoding(utf8);
    return ok;
}

static tacky_str_t
ds_str(Tcl_DString *ds)
{
    tacky_str_t r;
    r.p = Tcl_DStringValue(ds);
    r.len = (size_t) Tcl_DStringLength(ds);
    return r;
}

/* The strings connect hands the library, kept until it has read them. Each
 * Tcl_DString is its own allocation: a short one points into itself
 * (staticSpace), so the strings handed out stay put only if the DStrings
 * never move; the array that grows holds pointers to them. */
typedef struct {
    Tcl_DString **ds;
    int n, cap;
} strs;

static tacky_str_t
strs_add(strs *a, Tcl_Obj *o, int *bad)
{
    Tcl_DString *d;
    if (a->n == a->cap) {
        a->cap = a->cap ? 2 * a->cap : 16;
        a->ds = (Tcl_DString **) Tcl_Realloc((char *) a->ds, (size_t) a->cap * sizeof *a->ds);
    }
    d = (Tcl_DString *) Tcl_Alloc(sizeof *d);
    a->ds[a->n++] = d;
    Tcl_DStringInit(d);
    if (!strict_utf8(o, d, 0)) *bad = 1;
    return ds_str(d);
}

static void
strs_free(strs *a)
{
    int i;
    for (i = 0; i < a->n; i++) {
        /* A proxy's login is among them: gone from memory with the call. */
        memset(Tcl_DStringValue(a->ds[i]), 0, (size_t) Tcl_DStringLength(a->ds[i]));
        Tcl_DStringFree(a->ds[i]);
        Tcl_Free((char *) a->ds[i]);
    }
    if (a->ds) Tcl_Free((char *) a->ds);
}

static int ConnObjCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[]);

/* tacky::core::net::ws::connect URL ?options? -command CB ?-event CB? */
static int
ConnectCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *command = NULL, *event = NULL, *headers = NULL, *protocols = NULL, *proxy = NULL;
    Tcl_Obj *cafile = NULL, *overrides = NULL;
    Tcl_WideInt timeout = 0;
    tacky_net_ws_config_t cfg;
    tacky_str_t *hs = NULL, *ps = NULL;
    tacky_trust_override_t *ov = NULL;
    strs keep = {NULL, 0, 0};
    const char *why = NULL;
    char msg[200];
    Tcl_Size i, n;
    tw_conn *c;
    int rc, bad = 0;
    (void) cd;

    if (objc < 4 || (objc - 2) % 2 != 0) {
        return atcl_wrong_args(interp, 1, objv,
            "url ?-headers dict? ?-protocols list? ?-timeout ms? ?-proxy proxy? ?-cafile path? ?-overrides list? -command cb ?-event cb?");
    }
    for (i = 2; i < objc; i += 2) {
        const char *opt = Tcl_GetString(objv[i]);
        Tcl_Obj *v = objv[i + 1];
        if (strcmp(opt, "-command") == 0) command = v;
        else if (strcmp(opt, "-event") == 0) event = v;
        else if (strcmp(opt, "-headers") == 0) headers = v;
        else if (strcmp(opt, "-protocols") == 0) protocols = v;
        else if (strcmp(opt, "-proxy") == 0) proxy = v;
        else if (strcmp(opt, "-cafile") == 0) cafile = v;
        else if (strcmp(opt, "-overrides") == 0) overrides = v;
        else if (strcmp(opt, "-timeout") == 0) {
            if (Tcl_GetWideIntFromObj(NULL, v, &timeout) != TCL_OK || timeout < 0 || timeout > 4294967295LL) {
                return ws_arg(interp, "-timeout takes milliseconds, 0 to 4294967295");
            }
        } else {
            snprintf(msg, sizeof msg, "unknown option \"%.80s\": must be -headers, -protocols, -timeout, -proxy, "
                     "-cafile, -overrides, -command or -event", opt);
            return ws_arg(interp, msg);
        }
    }
    if (command == NULL) return ws_arg(interp, "-command is required");
    if (Tcl_ListObjLength(NULL, command, &n) != TCL_OK || n == 0) return ws_arg(interp, "-command takes a command prefix");
    if (event && (Tcl_ListObjLength(NULL, event, &n) != TCL_OK || n == 0)) {
        return ws_arg(interp, "-event takes a command prefix");
    }

    memset(&cfg, 0, sizeof cfg);
    cfg.timeout_ms = (uint32_t) timeout;
    cfg.url = strs_add(&keep, objv[1], &bad);
    if (bad) { why = "the URL must be text"; goto out; }

    if (headers) {
        Tcl_Obj **el;
        if (Tcl_ListObjGetElements(NULL, headers, &n, &el) != TCL_OK || n % 2 != 0) {
            why = "-headers takes a dict of names and values"; goto out;
        }
        if (n > 0) {
            hs = (tacky_str_t *) Tcl_Alloc((size_t) n * sizeof *hs);
            for (i = 0; i < n; i++) hs[i] = strs_add(&keep, el[i], &bad);
            if (bad) { why = "a header's name and value must be text"; goto out; }
            cfg.headers = hs;
            cfg.n_headers = (size_t) n / 2;
        }
    }
    if (protocols) {
        Tcl_Obj **el;
        if (Tcl_ListObjGetElements(NULL, protocols, &n, &el) != TCL_OK) {
            why = "-protocols takes a list"; goto out;
        }
        if (n > 0) {
            ps = (tacky_str_t *) Tcl_Alloc((size_t) n * sizeof *ps);
            for (i = 0; i < n; i++) ps[i] = strs_add(&keep, el[i], &bad);
            if (bad) { why = "a subprotocol must be text"; goto out; }
            cfg.protocols = ps;
            cfg.n_protocols = (size_t) n;
        }
    }
    if (proxy && Tcl_GetCharLength(proxy) > 0) {
        Tcl_Obj *v;
        Tcl_WideInt port;
        if (atcl_dict_get(NULL, proxy, "host", &v) != TCL_OK || v == NULL || Tcl_GetCharLength(v) == 0) {
            why = "-proxy takes a dict with a host and a port"; goto out;
        }
        cfg.proxy_host = strs_add(&keep, v, &bad);
        if (atcl_dict_get(NULL, proxy, "port", &v) != TCL_OK || v == NULL
            || Tcl_GetWideIntFromObj(NULL, v, &port) != TCL_OK || port < 1 || port > 65535) {
            why = "-proxy's port must be 1 to 65535"; goto out;
        }
        cfg.proxy_port = (uint16_t) port;
        if (atcl_dict_get(NULL, proxy, "username", &v) == TCL_OK && v) cfg.proxy_username = strs_add(&keep, v, &bad);
        if (atcl_dict_get(NULL, proxy, "password", &v) == TCL_OK && v) cfg.proxy_password = strs_add(&keep, v, &bad);
        if (bad) { why = "-proxy's host, username and password must be text"; goto out; }
    }
    if (cafile) {
        cfg.ca_file = strs_add(&keep, cafile, &bad);
        if (bad) { why = "-cafile must be a path"; goto out; }
    }
    if (overrides) {
        Tcl_Obj **el;
        if (Tcl_ListObjGetElements(NULL, overrides, &n, &el) != TCL_OK) {
            why = "-overrides takes a list of dicts"; goto out;
        }
        if (n > 0) {
            ov = (tacky_trust_override_t *) Tcl_Alloc((size_t) n * sizeof *ov);
            memset(ov, 0, (size_t) n * sizeof *ov);
            for (i = 0; i < n && why == NULL; i++) {
                Tcl_DictSearch search;
                Tcl_Obj *k, *v;
                int done;
                if (Tcl_DictObjFirst(NULL, el[i], &search, &k, &v, &done) != TCL_OK) {
                    why = "-overrides takes a list of dicts"; break;
                }
                for (; !done && why == NULL; Tcl_DictObjNext(&search, &k, &v, &done)) {
                    const char *key = Tcl_GetString(k);
                    if (strcmp(key, "host") == 0) ov[i].host = strs_add(&keep, v, &bad);
                    else if (strcmp(key, "sha256") == 0 || strcmp(key, "sha256_hex") == 0) ov[i].sha256_hex = strs_add(&keep, v, &bad);
                    else if (strcmp(key, "ignore_sha256") == 0) ov[i].ignore_sha256_hex = strs_add(&keep, v, &bad);
                    else if (strcmp(key, "ignore_until") == 0) {
                        Tcl_WideInt w = 0;
                        if (Tcl_GetCharLength(v) > 0 && Tcl_GetWideIntFromObj(NULL, v, &w) != TCL_OK) {
                            why = "-overrides: ignore_until takes seconds";
                        }
                        ov[i].ignore_until = (int64_t) w;
                    } else {
                        snprintf(msg, sizeof msg, "-overrides: unknown key \"%.80s\"", key);
                        why = msg;
                    }
                }
                Tcl_DictObjDone(&search);
                if (bad && why == NULL) why = "-overrides' values must be text";
            }
            cfg.overrides = ov;
            cfg.n_overrides = (size_t) n;
        }
    }
    if (why) goto out;

    c = (tw_conn *) Tcl_Alloc(sizeof *c);
    memset(c, 0, sizeof *c);
    c->interp = interp;
    c->thread = Tcl_GetCurrentThread();
    c->command = command;
    Tcl_IncrRefCount(command);
    if (event) { c->event = event; Tcl_IncrRefCount(event); }
    table_add(c);
    Tcl_CreateEventSource(SourceSetup, SourceCheck, (void *) c->id);
    rc = tacky_net_ws_new(&cfg, tw_wake, (void *) c->id, &c->s);
    if (rc != TACKY_NET_WS_OK) {
        rc = ws_fail(interp, rc);
        c->s = NULL;
        conn_free(c);
        goto done;
    }
    {
        /* H is a command; the handle table holds its full name, which the
         * callbacks pass, for the interpreter's deletion. */
        atcl_handles *hs = conn_handles(interp);
        Tcl_HashEntry *he;
        int isnew;
        c->name = Tcl_ObjPrintf("::tacky::core::net::ws::ws%lu", ++hs->next);
        Tcl_IncrRefCount(c->name);
        he = Tcl_CreateHashEntry(&hs->table, Tcl_GetString(c->name), &isnew);
        Tcl_SetHashValue(he, c);
    }
    c->token = Tcl_CreateObjCommand2(interp, Tcl_GetString(c->name), ConnObjCmd, c, conn_cmd_deleted);
    Tcl_SetObjResult(interp, c->name);
    rc = TCL_OK;
    goto done;

out:
    rc = ws_arg(interp, why);
done:
    strs_free(&keep);
    if (hs) Tcl_Free((char *) hs);
    if (ps) Tcl_Free((char *) ps);
    if (ov) Tcl_Free((char *) ov);
    return rc;
}

/* $H send|ping|close|destroy ... */
static int
ConnObjCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const subs[] = {"send", "ping", "close", "destroy", NULL};
    enum { SEND, PING, CLOSE, DESTROY };
    tw_conn *c = (tw_conn *) cd;
    int idx, rc;

    if (objc < 2) return atcl_wrong_args(interp, 1, objv, "send|ping|close|destroy ?arg ...?");
    if (Tcl_GetIndexFromObj(interp, objv[1], subs, "subcommand", 0, &idx) != TCL_OK) return TCL_ERROR;
    switch (idx) {
    case SEND: {
        const char *how;
        if (objc != 4) return atcl_wrong_args(interp, 2, objv, "-text string | -binary bytes");
        how = Tcl_GetString(objv[2]);
        if (strcmp(how, "-binary") == 0) {
            Tcl_Size len;
            const unsigned char *b = Tcl_GetBytesFromObj(NULL, objv[3], &len);
            if (b == NULL) return ws_arg(interp, "-binary takes bytes");
            rc = tacky_net_ws_send(c->s, 1, b, (size_t) len);
        } else if (strcmp(how, "-text") == 0) {
            Tcl_DString ds;
            Tcl_DStringInit(&ds);
            if (!strict_utf8(objv[3], &ds, 1)) {
                Tcl_DStringFree(&ds);
                return ws_arg(interp, "-text takes text");
            }
            rc = tacky_net_ws_send(c->s, 0, (const uint8_t *) Tcl_DStringValue(&ds), (size_t) Tcl_DStringLength(&ds));
            Tcl_DStringFree(&ds);
        } else {
            return ws_arg(interp, "send takes -text or -binary");
        }
        return rc == TACKY_NET_WS_OK ? TCL_OK : ws_fail(interp, rc);
    }
    case PING: {
        Tcl_Size len = 0;
        const unsigned char *b = (const unsigned char *) "";
        if (objc > 3) return atcl_wrong_args(interp, 2, objv, "?bytes?");
        if (objc == 3 && (b = Tcl_GetBytesFromObj(NULL, objv[2], &len)) == NULL) return ws_arg(interp, "ping takes bytes");
        rc = tacky_net_ws_ping(c->s, b, (size_t) len);
        return rc == TACKY_NET_WS_OK ? TCL_OK : ws_fail(interp, rc);
    }
    case CLOSE: {
        Tcl_WideInt code = 1000;
        Tcl_DString ds;
        if (objc > 4) return atcl_wrong_args(interp, 2, objv, "?code? ?reason?");
        if (objc >= 3 && (Tcl_GetWideIntFromObj(NULL, objv[2], &code) != TCL_OK || code < 1 || code > 65535)) {
            return ws_arg(interp, "close's code is 1000, or 3000 to 4999");
        }
        Tcl_DStringInit(&ds);
        if (objc == 4 && !strict_utf8(objv[3], &ds, 0)) {
            Tcl_DStringFree(&ds);
            return ws_arg(interp, "close's reason must be text");
        }
        rc = tacky_net_ws_close(c->s, (uint16_t) code, ds_str(&ds));
        Tcl_DStringFree(&ds);
        return rc == TACKY_NET_WS_OK ? TCL_OK : ws_fail(interp, rc);
    }
    default: /* DESTROY */
        if (objc != 2) return atcl_wrong_args(interp, 2, objv, "");
        conn_free(c);
        return TCL_OK;
    }
}

/* The WebSocket commands, created from Tackycore_Init (core.h); in every
 * build, the browser's too. */
int
tackyws_init(Tcl_Interp *interp)
{
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::ws::connect", ConnectCmd, NULL, NULL);
    return TCL_OK;
}
