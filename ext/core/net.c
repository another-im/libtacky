/*
 * net.c - the socket commands of the `tacky::core` package (the tackycore
 * extension): a TCP connect done by tacky-core's net subsystem
 * (tacky_net_socket_*, src/ffi/net/socket.rs) and handed to Tcl as an
 * ordinary socket. ::tacky::core::net has two children: socket (this
 * file) and tls (tls.c, the TLS channel stacked on such a socket). HTTP is
 * the Tcl library tacky::http (tacky/http/), which dials with
 * socket::connect and wraps the socket with tls::import for https.
 *
 *   tacky::core::net::socket::connect HOST PORT ?-timeout MS? ?-proxy P? ?-remote BOOL? ?-public BOOL? -command CB  -> TOKEN
 *   tacky::core::net::socket::cancel TOKEN                       (no-op when done)
 *
 * `connect` starts resolving HOST (a name or a literal IPv4 or IPv6
 * address, with or without brackets) and connecting to PORT (1 to 65535)
 * by the stream core's own resolve and RFC 8305 staggered attempts, and
 * answers a token at once. -timeout bounds the resolve and the connect
 * together, in milliseconds (30000 when not given; 0 is the same default).
 * -proxy P, a dict {host H port N ?username U? ?password W?} ("" none),
 * puts a SOCKS5 proxy in front: H is dialled and asked for HOST, which it
 * resolves itself and which is never looked up here, the login RFC
 * 1929's; nothing falls back to a direct connect, and the peer reported
 * is the proxy's. -remote 1 is for an address a peer names: of the
 * addresses HOST resolves to, this device's own (the loopback or the
 * unspecified address, however spelt, IPv4-mapped included) are never
 * connected to, and a HOST with no other address fails as kind resolve
 * (tacky_net_socket_new_remote). It takes no -proxy: through a proxy the
 * proxy resolves, and what it reaches is its own host's. -public 1 is for
 * a fetch nobody asked for (an automatic sticker download): of the
 * addresses HOST resolves to, only those of the public internet are
 * connected to -- never this device's, a private (10/8, 172.16/12,
 * 192.168/16), shared (100.64/10), link-local, unique-local, multicast or
 * reserved one, IPv4-mapped or NAT64 included -- and a HOST with none
 * fails as kind resolve (tacky_net_socket_new_public). It takes no -proxy
 * and no -remote.
 * CB is a command prefix, called exactly once, from the event loop and
 * never inside `connect`:
 *
 *   {*}CB TOKEN {ok 1 channel CHAN peer IP port N}
 *   {*}CB TOKEN {ok 0 kind resolve|refused|timeout|io|cancelled error TEXT}
 *
 * CHAN is a Tcl TCP client channel (Tcl_MakeTcpClientChannel) over the
 * socket the library connected, registered in the interpreter and left at
 * Tcl's defaults, blocking among them (the library hands the socket over
 * non-blocking; it is made blocking here so the channel and its descriptor
 * agree): the caller configures it and may stack TLS with
 * `tacky::core::net::tls::import CHAN -servername HOST`. IP and N are the
 * address and port reached. An error in CB is a background error.
 *
 * `cancel` ends a connect still running: its CB is called with kind
 * cancelled (from the event loop, as always), and a socket the library had
 * already connected is closed by it. A token whose CB has run, or that
 * never was, is nothing to cancel. Deleting the interpreter cancels every
 * connect it started, and their CBs are not called.
 *
 * Errors (argument errors only; a connect's own failure is its CB's):
 * {TACKY tacky::core::net::socket <code> <NAME>}, ARG for a bad host,
 * port, -timeout, -proxy, -remote, -public or -command, IO when the library cannot start the connect
 * (no thread), and STATE, PANIC or OTHER (a code this file does not know)
 * from a cancel the library refuses.
 *
 * Delivery is core.c's: the library's wake (on the connect's thread) marks
 * the connect and alerts the interpreter's thread through a mutex-guarded
 * id table, so a connect finished or freed meanwhile is simply not found;
 * each connect is an event source of its thread whose check proc queues
 * the one Tcl_Event that polls it and calls CB. A poll that fails (a panic
 * caught below) ends the connect as kind io, "poll failed: ...".
 *
 * There are no sockets in the browser build: under __EMSCRIPTEN__ this
 * file is empty, platforms/wasm.mk does not compile it, and core.c does
 * not register the commands.
 */
#ifndef __EMSCRIPTEN__

#if !defined(_WIN32) && !defined(__APPLE__)
#  define _POSIX_C_SOURCE 200809L
#endif

#ifdef _WIN32
#include <winsock2.h>
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <fcntl.h>
#include <unistd.h>
#endif

#include "../common.h"
#include "core.h"
#include "view.h"

#define PKG "tacky::core::net::socket"

typedef struct tn_conn {
    tacky_net_socket_t *s;     /* the library's connect */
    Tcl_Interp *interp;
    Tcl_ThreadId thread;
    Tcl_Obj *command;          /* CB */
    Tcl_Obj *name;             /* the token */
    uintptr_t id;
    int more;                  /* woken, not yet queued; g_mutex */
    int queued;                /* a Tcl_Event for it is queued; g_mutex */
    struct tn_conn *next;
} tn_conn;

TCL_DECLARE_MUTEX(g_mutex)
static tn_conn *g_conns = NULL;
static uintptr_t g_next_id = 1;

static tn_conn *
find_locked(uintptr_t id)
{
    tn_conn *p;
    for (p = g_conns; p; p = p->next) {
        if (p->id == id) return p;
    }
    return NULL;
}

static void
table_add(tn_conn *n)
{
    Tcl_MutexLock(&g_mutex);
    n->id = g_next_id++;
    n->next = g_conns;
    g_conns = n;
    Tcl_MutexUnlock(&g_mutex);
}

static void
table_remove(tn_conn *n)
{
    tn_conn **pp;
    Tcl_MutexLock(&g_mutex);
    for (pp = &g_conns; *pp; pp = &(*pp)->next) {
        if (*pp == n) { *pp = n->next; break; }
    }
    Tcl_MutexUnlock(&g_mutex);
}

typedef struct {
    Tcl_Event ev;
    uintptr_t id;
} tn_event;

static int DeliverDone(Tcl_Event *evPtr, int flags);

/* The event source's setup proc: a mark means the notifier must not block. */
static void
SourceSetup(void *cd, int flags)
{
    static const Tcl_Time zero = {0, 0};
    tn_conn *n;
    int due;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) cd);
    due = n && n->more && !n->queued;
    Tcl_MutexUnlock(&g_mutex);
    if (due) Tcl_SetMaxBlockTime(&zero);
}

/* The check proc: the mark becomes the one queued event. */
static void
SourceCheck(void *cd, int flags)
{
    tn_conn *n;
    tn_event *e;
    if (!(flags & TCL_FILE_EVENTS)) return;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) cd);
    if (n && n->more && !n->queued) {
        n->more = 0;
        n->queued = 1;
        e = (tn_event *) Tcl_Alloc(sizeof *e);
        e->ev.proc = DeliverDone;
        e->ev.nextPtr = NULL;
        e->id = n->id;
        Tcl_QueueEvent(&e->ev, TCL_QUEUE_TAIL);
    }
    Tcl_MutexUnlock(&g_mutex);
}

/* The library's wake, on the connect's thread: the mark and the alert,
 * nothing else. */
static void
tn_wake(void *ud)
{
    tn_conn *n;
    Tcl_MutexLock(&g_mutex);
    n = find_locked((uintptr_t) ud);
    if (n) {
        n->more = 1;
        Tcl_ThreadAlert(n->thread);
    }
    Tcl_MutexUnlock(&g_mutex);
}

/* Out of the id table and the event loop, the library's connect destroyed
 * (which cancels one in flight without joining and closes a socket nobody
 * polled), the connect freed. Not out of the interpreter's token table:
 * the caller's. */
static void
conn_free(tn_conn *n)
{
    table_remove(n);
    Tcl_DeleteEventSource(SourceSetup, SourceCheck, (void *) n->id);
    if (n->s) tacky_net_socket_destroy(n->s);
    Tcl_DecrRefCount(n->command);
    if (n->name) Tcl_DecrRefCount(n->name);
    Tcl_Free((char *) n);
}

/* The token table's closer, at the interpreter's deletion: no CB. */
static void
conn_close(void *p)
{
    conn_free((tn_conn *) p);
}

static atcl_handles *
conn_handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, "tackysocket", "tackysocket", conn_close);
}

static const char *
kind_name(int kind)
{
    switch (kind) {
    case TACKY_NET_K_RESOLVE:   return "resolve";
    case TACKY_NET_K_REFUSED:   return "refused";
    case TACKY_NET_K_TIMEOUT:   return "timeout";
    case TACKY_NET_K_CANCELLED: return "cancelled";
    default:                    return "io";
    }
}

static Tcl_Obj *
failure(const char *kind, Tcl_Obj *error)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("ok", 2), Tcl_NewIntObj(0));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("kind", 4), Tcl_NewStringObj(kind, -1));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("error", 5), error);
    return d;
}

/* The socket of a DONE that connected, as a registered channel, and its
 * dict. */
static Tcl_Obj *
success(Tcl_Interp *interp, const tacky_net_socket_event_t *ev)
{
    Tcl_Channel chan;
    Tcl_Obj *d;
#ifndef _WIN32
    /* Tcl's defaults are a blocking channel, and Tcl's TCP driver takes the
     * descriptor to be in the channel's mode: the library's non-blocking
     * socket would answer a blocking read EAGAIN. Windows' driver keeps
     * its sockets non-blocking itself. */
    int fl = fcntl((int) ev->fd, F_GETFL);
    if (fl != -1) (void) fcntl((int) ev->fd, F_SETFL, fl & ~O_NONBLOCK);
#endif
    /* Never NULL: Tcl's TCP drivers make the channel of any socket. */
    chan = Tcl_MakeTcpClientChannel((void *) (intptr_t) ev->fd);
    Tcl_RegisterChannel(interp, chan);
    d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("ok", 2), Tcl_NewIntObj(1));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("channel", 7), Tcl_NewStringObj(Tcl_GetChannelName(chan), -1));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("peer", 4), view_str(ev->peer));
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("port", 4), Tcl_NewIntObj(ev->port));
    return d;
}

/* The connect's one Tcl_Event: poll; on DONE the connect leaves every
 * table (a cancel from CB is a no-op, its token is gone) and then CB. */
static int
DeliverDone(Tcl_Event *evPtr, int flags)
{
    tn_event *e = (tn_event *) evPtr;
    tn_conn *n;
    tacky_net_socket_event_t ev;
    Tcl_Interp *interp;
    Tcl_Obj *data, *cmd;
    int rc;

    /* Serviced with file events, as the stream's deliveries are. */
    if (!(flags & TCL_FILE_EVENTS)) return 0;
    Tcl_MutexLock(&g_mutex);
    n = find_locked(e->id);
    if (n) n->queued = 0;
    Tcl_MutexUnlock(&g_mutex);
    if (!n) return 1;
    interp = n->interp;

    memset(&ev, 0, sizeof ev);
    rc = tacky_net_socket_poll(n->s, &ev);
    if (rc != TACKY_NET_OK) {
        /* A poll that failed would never answer DONE: the connect ends
         * here, as an io failure with the library's words. */
        data = failure("io", Tcl_ObjPrintf("poll failed: %s", tacky_net_last_error()));
    } else if (!ev.done) {
        return 1;              /* a wake with nothing yet: the next brings it */
    } else if (ev.ok) {
        data = success(interp, &ev);
    } else {
        data = failure(kind_name(ev.kind), view_str(ev.error));
    }

    (void) atcl_handle_take(conn_handles(interp), n->name);
    cmd = Tcl_DuplicateObj(n->command);
    Tcl_IncrRefCount(cmd);
    Tcl_ListObjAppendElement(NULL, cmd, n->name);
    Tcl_ListObjAppendElement(NULL, cmd, data);
    conn_free(n);

    Tcl_Preserve(interp);
    rc = Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL);
    if (rc != TCL_OK) Tcl_BackgroundException(interp, rc);
    Tcl_Release(interp);
    Tcl_DecrRefCount(cmd);
    return 1;
}

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_NET_E_ARG:   return "ARG";
    case TACKY_NET_E_STATE: return "STATE";
    case TACKY_NET_E_IO:    return "IO";
    case TACKY_NET_E_PANIC: return "PANIC";
    default:                return "OTHER";
    }
}

static int
net_arg(Tcl_Interp *interp, const char *msg)
{
    return atcl_error(interp, PKG, TACKY_NET_E_ARG, "ARG", msg);
}

/* OBJ as UTF-8 proper into DS (initialised here, freed by the caller): no
 * Tcl-internal C0 80, no lone surrogate, no NUL. 0 when it is not. */
static int
strict_utf8(Tcl_Obj *obj, Tcl_DString *ds)
{
    Tcl_Size len;
    const char *s = Tcl_GetStringFromObj(obj, &len);
    Tcl_Encoding utf8 = Tcl_GetEncoding(NULL, "utf-8");
    int ok = Tcl_UtfToExternalDStringEx(NULL, utf8, s, len, TCL_ENCODING_PROFILE_STRICT, ds, NULL) == TCL_OK
        && memchr(Tcl_DStringValue(ds), 0, (size_t) Tcl_DStringLength(ds)) == NULL;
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

/* -proxy P read into its three strings and its port: NULL, or the reason
 * it is refused. The strings are initialised either way; the caller frees
 * them (and wipes the login, a secret). */
static const char *
proxy_parts(Tcl_Obj *proxy, Tcl_DString *phost, Tcl_WideInt *pport, Tcl_DString *puser, Tcl_DString *ppass)
{
    Tcl_Obj *v;
    Tcl_DStringInit(phost);
    Tcl_DStringInit(puser);
    Tcl_DStringInit(ppass);
    *pport = 0;
    if (proxy == NULL || Tcl_GetCharLength(proxy) == 0) return NULL;
    Tcl_DStringFree(phost);
    if (atcl_dict_get(NULL, proxy, "host", &v) != TCL_OK || v == NULL
        || !strict_utf8(v, phost) || Tcl_DStringLength(phost) == 0) {
        return "-proxy takes a dict with a host and a port";
    }
    if (atcl_dict_get(NULL, proxy, "port", &v) != TCL_OK || v == NULL
        || Tcl_GetWideIntFromObj(NULL, v, pport) != TCL_OK || *pport < 1 || *pport > 65535) {
        return "-proxy's port must be 1 to 65535";
    }
    Tcl_DStringFree(puser);
    Tcl_DStringFree(ppass);
    if (atcl_dict_get(NULL, proxy, "username", &v) == TCL_OK && v != NULL && !strict_utf8(v, puser)) {
        return "-proxy's username must be text";
    }
    if (atcl_dict_get(NULL, proxy, "password", &v) == TCL_OK && v != NULL && !strict_utf8(v, ppass)) {
        return "-proxy's password must be text";
    }
    return NULL;
}

static void
proxy_free(Tcl_DString *phost, Tcl_DString *puser, Tcl_DString *ppass)
{
    /* The login is a secret: gone from memory with the call. */
    memset(Tcl_DStringValue(puser), 0, (size_t) Tcl_DStringLength(puser));
    memset(Tcl_DStringValue(ppass), 0, (size_t) Tcl_DStringLength(ppass));
    Tcl_DStringFree(phost);
    Tcl_DStringFree(puser);
    Tcl_DStringFree(ppass);
}

/* tacky::core::net::socket::connect HOST PORT ?-timeout MS? ?-proxy P? ?-remote BOOL? ?-public BOOL? -command CB */
static int
ConnectCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_Obj *command = NULL, *proxy = NULL;
    Tcl_WideInt port, timeout = 30000, pport = 0;
    Tcl_DString phost, puser, ppass;
    Tcl_Encoding utf8;
    Tcl_DString host;
    const char *s;
    Tcl_Size len, i, n;
    tacky_str_t h;
    tn_conn *c;
    int bad, remote = 0, public = 0;
    (void) cd;

    if (objc < 5 || (objc - 3) % 2 != 0) {
        return atcl_wrong_args(interp, 1, objv, "host port ?-timeout ms? ?-proxy proxy? ?-remote bool? ?-public bool? -command cb");
    }
    for (i = 3; i < objc; i += 2) {
        const char *opt = Tcl_GetString(objv[i]);
        if (strcmp(opt, "-command") == 0) {
            command = objv[i + 1];
        } else if (strcmp(opt, "-timeout") == 0) {
            if (Tcl_GetWideIntFromObj(NULL, objv[i + 1], &timeout) != TCL_OK
                || timeout < 0 || timeout > 4294967295LL) {
                return net_arg(interp, "-timeout takes milliseconds, 0 to 4294967295");
            }
        } else if (strcmp(opt, "-proxy") == 0) {
            proxy = objv[i + 1];
        } else if (strcmp(opt, "-remote") == 0) {
            if (Tcl_GetBooleanFromObj(NULL, objv[i + 1], &remote) != TCL_OK) {
                return net_arg(interp, "-remote takes a boolean");
            }
        } else if (strcmp(opt, "-public") == 0) {
            if (Tcl_GetBooleanFromObj(NULL, objv[i + 1], &public) != TCL_OK) {
                return net_arg(interp, "-public takes a boolean");
            }
        } else {
            char msg[160];
            snprintf(msg, sizeof msg, "unknown option \"%.80s\": must be -timeout, -proxy, -remote, -public or -command", opt);
            return net_arg(interp, msg);
        }
    }
    if (command == NULL) return net_arg(interp, "-command is required");
    if (remote && proxy != NULL && Tcl_GetCharLength(proxy) > 0) {
        return net_arg(interp, "-remote takes no -proxy: the proxy resolves the host");
    }
    if (public && proxy != NULL && Tcl_GetCharLength(proxy) > 0) {
        return net_arg(interp, "-public takes no -proxy: the proxy resolves the host");
    }
    if (public && remote) {
        return net_arg(interp, "-public takes no -remote");
    }
    if (Tcl_ListObjLength(NULL, command, &n) != TCL_OK || n == 0) {
        return net_arg(interp, "-command takes a command prefix");
    }
    if (Tcl_GetWideIntFromObj(NULL, objv[2], &port) != TCL_OK || port < 1 || port > 65535) {
        return net_arg(interp, "port must be 1 to 65535");
    }
    /* The host as UTF-8 proper (Tcl's own form writes U+0000 as C0 80 and
     * may hold a lone surrogate), with no NUL in it: a name or an address
     * never has one. */
    s = Tcl_GetStringFromObj(objv[1], &len);
    utf8 = Tcl_GetEncoding(NULL, "utf-8");
    bad = Tcl_UtfToExternalDStringEx(NULL, utf8, s, len, TCL_ENCODING_PROFILE_STRICT, &host, NULL) != TCL_OK
        || Tcl_DStringLength(&host) == 0
        || memchr(Tcl_DStringValue(&host), 0, (size_t) Tcl_DStringLength(&host)) != NULL;
    Tcl_FreeEncoding(utf8);
    if (bad) {
        Tcl_DStringFree(&host);
        return net_arg(interp, "host must be a name or an address");
    }

    {
        const char *why = proxy_parts(proxy, &phost, &pport, &puser, &ppass);
        if (why != NULL) {
            Tcl_DStringFree(&host);
            proxy_free(&phost, &puser, &ppass);
            return net_arg(interp, why);
        }
    }

    c = (tn_conn *) Tcl_Alloc(sizeof *c);
    memset(c, 0, sizeof *c);
    c->interp = interp;
    c->thread = Tcl_GetCurrentThread();
    c->command = command;
    Tcl_IncrRefCount(command);
    table_add(c);
    Tcl_CreateEventSource(SourceSetup, SourceCheck, (void *) c->id);

    h.p = Tcl_DStringValue(&host);
    h.len = (size_t) Tcl_DStringLength(&host);
    c->s = public
        ? tacky_net_socket_new_public(h, (uint16_t) port, (uint32_t) timeout, tn_wake, (void *) c->id)
        : remote
        ? tacky_net_socket_new_remote(h, (uint16_t) port, (uint32_t) timeout, tn_wake, (void *) c->id)
        : tacky_net_socket_new_via(h, (uint16_t) port, ds_str(&phost), (uint16_t) pport, ds_str(&puser),
                                   ds_str(&ppass), (uint32_t) timeout, tn_wake, (void *) c->id);
    Tcl_DStringFree(&host);
    proxy_free(&phost, &puser, &ppass);
    if (c->s == NULL) {
        /* The host and the port were checked here: what is left is a
         * thread that would not start. */
        const char *why = tacky_net_last_error();
        char msg[300];
        snprintf(msg, sizeof msg, "cannot start the connect: %s", why && *why ? why : "no thread");
        conn_free(c);
        return atcl_error(interp, PKG, TACKY_NET_E_IO, "IO", msg);
    }
    c->name = atcl_handle_new(conn_handles(interp), c);
    Tcl_IncrRefCount(c->name);
    Tcl_SetObjResult(interp, c->name);
    return TCL_OK;
}

/* tacky::core::net::socket::cancel TOKEN */
static int
CancelCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_HashEntry *e;
    tn_conn *c;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "token");
    e = Tcl_FindHashEntry(&conn_handles(interp)->table, Tcl_GetString(objv[1]));
    if (e == NULL) return TCL_OK;
    c = (tn_conn *) Tcl_GetHashValue(e);
    /* DONE then says cancelled, through the event loop as any DONE. */
    rc = tacky_net_socket_cancel(c->s);
    if (rc != TACKY_NET_OK) return atcl_error(interp, PKG, rc, code_name(rc), tacky_net_last_error());
    return TCL_OK;
}

/* tls.c's `socket -proxy P` (core.h): HOST:PORT through the proxy, dialled
 * by tacky_net_socket_new_via as connect dials it and waited for here (the
 * library's own bound, 30 s), its socket a registered channel as connect's
 * CB hands it. An empty P is a direct dial by the same core. */
int
tackynet_dial(Tcl_Interp *interp, Tcl_Obj *host, Tcl_Obj *port, Tcl_Obj *proxy, Tcl_Channel *chan)
{
    Tcl_DString h, phost, puser, ppass;
    Tcl_WideInt p, pport;
    tacky_net_socket_t *s;
    tacky_net_socket_event_t ev;
    const char *why;
    int rc;
    if (Tcl_GetWideIntFromObj(NULL, port, &p) != TCL_OK || p < 1 || p > 65535) {
        return net_arg(interp, "port must be 1 to 65535");
    }
    Tcl_DStringInit(&h);
    if (!strict_utf8(host, &h) || Tcl_DStringLength(&h) == 0) {
        Tcl_DStringFree(&h);
        return net_arg(interp, "host must be a name or an address");
    }
    if ((why = proxy_parts(proxy, &phost, &pport, &puser, &ppass)) != NULL) {
        Tcl_DStringFree(&h);
        proxy_free(&phost, &puser, &ppass);
        return net_arg(interp, why);
    }
    s = tacky_net_socket_new_via(ds_str(&h), (uint16_t) p, ds_str(&phost), (uint16_t) pport,
                                 ds_str(&puser), ds_str(&ppass), 0, NULL, NULL);
    Tcl_DStringFree(&h);
    proxy_free(&phost, &puser, &ppass);
    if (s == NULL) {
        const char *e = tacky_net_last_error();
        return atcl_error(interp, PKG, TACKY_NET_E_IO, "IO",
                          Tcl_GetString(Tcl_ObjPrintf("cannot start the connect: %s", e && *e ? e : "no thread")));
    }
    for (;;) {
        memset(&ev, 0, sizeof ev);
        rc = tacky_net_socket_poll(s, &ev);
        if (rc != TACKY_NET_OK || ev.done) break;
        Tcl_Sleep(5);
    }
    if (rc != TACKY_NET_OK) {
        rc = atcl_error(interp, PKG, TACKY_NET_E_IO, "IO",
                        Tcl_GetString(Tcl_ObjPrintf("poll failed: %s", tacky_net_last_error())));
    } else if (!ev.ok) {
        Tcl_Obj *msg = Tcl_ObjPrintf("couldn't open socket: %s (%s)", Tcl_GetString(view_str(ev.error)),
                                     kind_name(ev.kind));
        Tcl_IncrRefCount(msg);
        rc = atcl_error(interp, PKG, TACKY_NET_E_IO, "IO", Tcl_GetString(msg));
        Tcl_DecrRefCount(msg);
    } else {
        Tcl_Obj *d = success(interp, &ev);
        Tcl_Obj *name;
        Tcl_IncrRefCount(d);
        (void) atcl_dict_get(NULL, d, "channel", &name);
        *chan = Tcl_GetChannel(interp, Tcl_GetString(name), NULL);
        Tcl_DecrRefCount(d);
        rc = TCL_OK;
    }
    tacky_net_socket_destroy(s);
    return rc;
}

/* The socket commands, created from Tackycore_Init (core.h). */
int
tackynet_init(Tcl_Interp *interp)
{
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::socket::connect", ConnectCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::socket::cancel",  CancelCmd,  NULL, NULL);
    return TCL_OK;
}

#endif /* __EMSCRIPTEN__ */
