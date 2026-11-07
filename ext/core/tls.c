/*
 * tls.c - the TLS commands of the `tacky::core` package (the tackycore
 * extension), under its net part: TLS as a stacked channel, over
 * tacky-core's sans-io rustls object (tacky_net_tls_*, src/ffi/net/tls.rs;
 * tacky_tls_* until 2026-10-07). The https of the HTTP library
 * tacky::http (tacky/http/), which wraps the socket
 * tacky::core::net::socket::connect hands it (net.c) through its -tls plug: the
 * XMPP connection's own roots and anchors, from Tcl.
 *
 *   tacky::core::net::tls::import CHAN -servername HOST ?-cafile PATH? ?-pin SHA256?
 *                           ?-ignore-until SECONDS? ?-ignore-sha256 SHA256?
 *                           ?-close-wait-ms MS? ?-handshake-wait-ms MS? -> CHAN
 *   tacky::core::net::tls::socket ?-cafile PATH? ?-servername HOST? ?-proxy P?
 *                      ?-pin SHA256? ?-ignore-until SECONDS? ?-ignore-sha256 SHA256?
 *                      ?-close-wait-ms MS? ?-handshake-wait-ms MS?
 *                      ?socket options...? HOST PORT                -> CHAN
 *   tacky::core::net::tls::handshake CHAN   -> 1 done, 0 in progress; raises on failure
 *   tacky::core::net::tls::status CHAN      -> dict {handshake done|pending protocol
 *                                   cipher alpn server_name peer_closed error
 *                                   exception pinned certificate}
 *
 * -pin, -ignore-until and -ignore-sha256 are the certificates the user
 * accepted for HOST although they do not verify (CERTPIN;
 * tacky_net_tls_new_trusting): the SHA-256 of the one leaf pinned, and/or
 * the moment until which the one leaf -ignore-sha256 names is accepted (an
 * -ignore-until without it accepts nothing). They are consulted only after the normal verification
 * refused, and the handshake signature is checked as always. `exception`
 * and `pinned` in the status say which of them let the certificate
 * through, as the stream's link does under the same names (booleans, 0
 * before the handshake): with `exception` and not `pinned` the certificate
 * may be anyone's, and tacky::http sends no credential over it. `certificate`
 * in the status is "" or, after a refusal, the refused leaf's report: a
 * dict {host reason sha256 subject issuer not_before not_after detail}.
 * Both cross as structs, no JSON: the pin and the exception as one
 * tacky_trust_override_t, the status as the tacky_net_tls_info_t
 * tacky_net_tls_info fills, its certificate read by view.c (tacky_core.h
 * declares the three; JSON until 2026-10-07).
 *
 * `socket` is `::socket` (options passed through, -async included) and then
 * `import -servername HOST`: what `http::register https 443
 * tacky::core::net::tls::socket` calls. `-server` is refused: this is a client.
 * `-proxy P` (the dict net::socket::connect takes, "" none) dials through
 * that SOCKS5 proxy instead, by tacky-core's own connect: the proxy is asked
 * for HOST, which is never looked up here, and nothing falls back to a direct
 * connect. Such a dial blocks until it is made (30 s at most; -async is
 * accepted and changes nothing), and takes no other socket option. A host
 * whose account goes through a proxy registers `http::register https 443
 * [list tacky::core::net::tls::socket -proxy $P]`: without it the HTTPS
 * request would reach the server, and its name the resolver, directly.
 * `-close-wait-ms` is how long a close waits for the channel below to take
 * the ciphertext still held here (CLOSE_FLUSH_MS, 3 s, when not given; 0 to
 * 600000): a test sets it short so the bound, not the clock, is what it
 * checks. `-handshake-wait-ms` is the same for a handshake driven on a
 * blocking stack (HANDSHAKE_WAIT_MS, 30 s, when not given; 1 to 600000):
 * see Blocking below.
 *
 * The channel. A transform in the manner of `zlib push` and tcltls: the
 * layer below is any byte channel, normally a TCP socket. The input proc
 * reads ciphertext below with Tcl_ReadRaw, feeds it and answers plaintext;
 * the output proc hands plaintext to rustls and writes what it produced
 * below with Tcl_WriteRaw. The handshake is driven by I/O: a first read or
 * write, `tacky::core::net::tls::handshake`, or (with an interest registered) the
 * readable events below. Non-blocking mode works: EAGAIN is EAGAIN, and
 * ciphertext the socket would not take waits here, watched for writable.
 *
 * Blocking. A stack left blocking (as net::socket::connect hands its
 * channel out) never blocks the event loop on the handshake: a readable
 * event below reads what is there with the channel below made
 * non-blocking for the step (its driver's own mode, restored after), or,
 * where that mode cannot be set, reads it once. A handshake a blocking
 * read, write or `handshake` drives waits for the server, with the
 * channel below non-blocking and a poll on its descriptor (short sleeps
 * for a channel with none), at most -handshake-wait-ms per call; a server
 * still silent then fails it as a TLS error ("the handshake did not
 * finish within ..."). A channel below whose mode cannot be set is read
 * blocking there, as before.
 *
 * Re-entry. A channel below that is Tcl script (a reflected channel, a
 * `chan push` transform) runs that script inside this layer's raw read or
 * write. I/O on the TLS channel from there is refused (EINVAL), not spun
 * on; a close from there frees the layer only once the outer call is
 * done (Tcl_Preserve), and that call then ends with EBADF.
 *
 * Events. The watch proc forwards the interest from above, plus writable
 * while ciphertext waits and readable while the handshake does; the handler
 * proc (the events below) flushes, advances a handshake, and passes up only
 * what is true above: readable when there is or may be plaintext (or an
 * error or the end to report), writable when a write would be taken.
 * Plaintext rustls already holds raises no event below, so a zero-length
 * timer announces it, as zlib's transform does for its buffered output.
 * An event from below that arrives while this layer is inside its own raw
 * read or write (a TCP socket notifies from there when an async connect
 * ends) is not passed up then: the script's handlers would run nested in
 * that call, and a close among them would free the layer under it. It is
 * recorded and handled by the same timer, from the event loop. The timer
 * belongs to the thread that armed it, so a channel moved to another
 * thread (thread::transfer) takes it along (TlsThreadAction).
 *
 * Errors. A TLS failure (a certificate that does not verify, a bad record,
 * an alert, a truncated stream) is a channel error whose message names the
 * reason and whose -errorcode is {TACKY tacky::core::net::tls 2 TLS}: `read`,
 * `gets`, `puts` and `flush` raise it, and the http package reports it as
 * the transfer's error. The commands raise with -errorcode
 * {TACKY tacky::core::net::tls <code> <NAME>}: ARG, TLS, PANIC, UNAVAILABLE, IO (the
 * channel below failed, errno's message), BAD_CHANNEL (not a TLS channel).
 *
 * Close. A full close queues close_notify and writes it below behind any
 * ciphertext still held here, waiting for the socket at most CLOSE_FLUSH_MS
 * (a non-blocking write is done once rustls has its plaintext, so a close
 * right after one must still send it), then the whole stack closes. The
 * bound holds on a blocking stack too: the channel below is made
 * non-blocking for that wait (its driver's own mode, restored after), so
 * a peer that stopped reading cannot hold a blocking write past it. A
 * channel still open at exit is closed the same way, each with its bound,
 * as Tcl itself flushes a channel at exit in blocking mode.
 * Half-closes are refused (EINVAL), as `zlib push` refuses them.
 *
 * Its own extension until 2026-10-07, then the package `tackytls` beside
 * `tackycore` from the same Init, with the commands ::tacky::tls::* and the
 * errorcode {ATCL tackytls ...}, until the rename later that day; now part
 * of the one package `tacky::core` Tackycore_Init provides (core.c). The
 * commands were `tacky::core::tls::*`, with the errorcode
 * {TACKY tacky::core ...}, until 2026-10-07, when TLS moved under net.
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <poll.h>
#endif

#include "../common.h"
#include "core.h"
#include "view.h"

#define PKG "tacky::core::net::tls"

/* One read below: a whole TLS record (16 KiB and its overhead) fits. */
#define READ_CHUNK 18432
/* Non-blocking backpressure: ciphertext waiting for the socket, and
 * plaintext held for a handshake still running, beyond which a write
 * answers EAGAIN. */
#define OUT_HIGH (256 * 1024)
#define HS_HIGH (64 * 1024)
/* How long a close waits for the socket to take what this layer holds,
 * unless -close-wait-ms said otherwise (tls_chan.close_wait_ms). */
#define CLOSE_FLUSH_MS 3000
#define CLOSE_WAIT_MAX_MS 600000
/* How long a blocking call waits for the server's part of the handshake,
 * unless -handshake-wait-ms said otherwise (tls_chan.hs_wait_ms). */
#define HANDSHAKE_WAIT_MS 30000

typedef struct {
    Tcl_Channel self;          /* this layer */
    Tcl_Channel parent;        /* the channel below */
    tacky_net_tls_t *tls;
    int upmask;                /* the interest from above */
    int nonblocking;
    int below_eof;             /* the channel below reached its end */
    int failed;                /* a TLS failure stands; message in error */
    int below_errno;           /* a write below failed: the errno stands */
    Tcl_Obj *error;
    unsigned char *out;        /* ciphertext the channel below has not taken */
    size_t out_off, out_len, out_cap;
    size_t hs_plain;           /* plaintext written while handshaking */
    int busy;                  /* inside a raw read or write below */
    int pending_below;         /* events from below while busy, for the timer */
    int rehome;                /* the timer was armed when the thread let go */
    int close_wait_ms;         /* the close's bound (-close-wait-ms) */
    int hs_wait_ms;            /* a blocking handshake's bound (-handshake-wait-ms) */
    int closed;                /* closed from inside a raw call: freed once out */
    Tcl_TimerToken timer;
} tls_chan;

static const Tcl_ChannelType TlsChannelType;

/* ------------------------------------------------------------------------- */
/* Errors                                                                      */

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_NET_TLS_E_ARG:         return "ARG";
    case TACKY_NET_TLS_E_TLS:         return "TLS";
    case TACKY_NET_TLS_E_PANIC:       return "PANIC";
    case TACKY_NET_TLS_E_UNAVAILABLE: return "UNAVAILABLE";
    default:                      return "OTHER";
    }
}

static int
tls_fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, code_name(rc), tacky_net_tls_last_error());
}

/* Record the standing failure: the message is the library's last error. */
static void
set_failed(tls_chan *c)
{
    if (c->failed) return;
    c->failed = 1;
    c->error = Tcl_NewStringObj(tacky_net_tls_last_error(), -1);
    Tcl_IncrRefCount(c->error);
}

static void
set_failed_msg(tls_chan *c, const char *msg)
{
    if (c->failed) return;
    c->failed = 1;
    c->error = Tcl_NewStringObj(msg, -1);
    Tcl_IncrRefCount(c->error);
}

/* The failure as the channel's error (the message a read or write raises,
 * with the TACKY errorcode), and -1 with EIO for the generic layer. Only
 * from inside a driver proc. */
static int
report_failure(tls_chan *c, int *errorCodePtr)
{
    Tcl_Obj *opts = Tcl_NewListObj(0, NULL);
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TACKY", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(PKG, -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewIntObj(TACKY_NET_TLS_E_TLS));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TLS", -1));
    Tcl_ListObjAppendElement(NULL, opts, Tcl_NewStringObj("-code", -1));
    Tcl_ListObjAppendElement(NULL, opts, Tcl_NewIntObj(TCL_ERROR));
    Tcl_ListObjAppendElement(NULL, opts, Tcl_NewStringObj("-level", -1));
    Tcl_ListObjAppendElement(NULL, opts, Tcl_NewIntObj(0));
    Tcl_ListObjAppendElement(NULL, opts, Tcl_NewStringObj("-errorcode", -1));
    Tcl_ListObjAppendElement(NULL, opts, ec);
    Tcl_ListObjAppendElement(NULL, opts, c->error ? c->error : Tcl_NewStringObj("tls: failed", -1));
    Tcl_SetChannelError(c->self, opts);
    *errorCodePtr = EIO;
    return -1;
}

/* ------------------------------------------------------------------------- */
/* Ciphertext out and in                                                      */

/* Move what rustls has to send into c->out. */
static void
take_all(tls_chan *c)
{
    uint8_t *p = NULL;
    size_t n = 0;
    if (tacky_net_tls_take(c->tls, &p, &n) != TACKY_NET_TLS_OK || p == NULL) return;
    /* out_off == out_len only when both are 0: flush_below resets them
     * the moment everything is written, and returns early only with some
     * left. */
    if (c->out_len + n > c->out_cap) {
        size_t cap = c->out_cap ? c->out_cap : 16384;
        if (c->out_off > 0) {
            memmove(c->out, c->out + c->out_off, c->out_len - c->out_off);
            c->out_len -= c->out_off;
            c->out_off = 0;
        }
        while (cap < c->out_len + n) cap *= 2;
        if (cap != c->out_cap) {
            c->out = (unsigned char *) Tcl_Realloc(c->out, cap);
            c->out_cap = cap;
        }
    }
    memcpy(c->out + c->out_len, p, n);
    c->out_len += n;
    tacky_net_tls_free(p, n);
}

static size_t
out_pending(const tls_chan *c)
{
    return c->out_len - c->out_off;
}

/* Write the waiting ciphertext below. 1 all written, 0 the channel below
 * would block (the rest waits), -1 it failed (*err its errno). */
static int
flush_below(tls_chan *c, int *err)
{
    /* The channel below can notify from inside a raw call (a TCP socket
     * finishing its async connect does), which reaches this layer's handler
     * and would write the same bytes again: a nested call does nothing. */
    if (c->busy) return 0;
    if (c->below_errno) { *err = c->below_errno; return -1; }
    take_all(c);
    while (out_pending(c) > 0) {
        size_t want = out_pending(c);
        Tcl_Size n;
        c->busy = 1;
        n = Tcl_WriteRaw(c->parent, (const char *) c->out + c->out_off,
                         (Tcl_Size) (want > (1u << 30) ? (1u << 30) : want));
        c->busy = 0;
        /* A script below closed this channel from inside the write: the
         * stack is gone, nothing more goes to it. */
        if (c->closed) { *err = EBADF; return -1; }
        if (n < 0) {
            int e = Tcl_GetErrno();
            if (e == EAGAIN || e == EWOULDBLOCK) return 0;
            /* A signal interrupted the write before anything went (Tcl's
             * socket driver hands EINTR up): written again. */
            if (e == EINTR) continue;
            /* It stands: the ciphertext can never go out, and an event
             * handler that dropped it kept asking for writable on a socket
             * in an error state, which is writable every pass. */
            c->below_errno = e ? e : EIO;
            *err = c->below_errno;
            return -1;
        }
        if (n == 0) return 0;
        c->out_off += (size_t) n;
    }
    c->out_off = c->out_len = 0;
    return 1;
}

/* One read below, fed to rustls. 1 something was fed, 0 nothing there yet,
 * 2 the channel below is at its end (and rustls has been told), -1 a
 * failure: *err an errno from below, or c->failed for TLS. */
static int
read_below(tls_chan *c, int *err)
{
    char buf[READ_CHUNK];
    Tcl_Size n;
    if (c->below_eof) return 2;
    if (c->busy) return 0;     /* nested, as in flush_below */
    c->busy = 1;
    n = Tcl_ReadRaw(c->parent, buf, (Tcl_Size) sizeof buf);
    c->busy = 0;
    if (c->closed) { *err = EBADF; return -1; }   /* as in flush_below */
    if (n < 0) {
        int e = Tcl_GetErrno();
        /* EINTR, a signal before anything came, is nothing there yet: a
         * blocking caller reads again, a polling one waits again. It was
         * the stream failing. */
        if (e == EAGAIN || e == EWOULDBLOCK || e == EINTR) return 0;
        *err = e ? e : EIO;
        return -1;
    }
    if (n == 0) {
        if (!Tcl_Eof(c->parent)) return 0;
        c->below_eof = 1;
        if (tacky_net_tls_eof(c->tls) != TACKY_NET_TLS_OK) {
            /* Named as this branch's, apart from a truncation the next read
             * would report. */
            Tcl_Obj *m = Tcl_ObjPrintf("tls: the end of the stream was refused: %s",
                                       tacky_net_tls_last_error());
            Tcl_IncrRefCount(m);
            set_failed_msg(c, Tcl_GetString(m));
            Tcl_DecrRefCount(m);
            *err = EIO;
            return -1;
        }
        return 2;
    }
    if (tacky_net_tls_feed(c->tls, (const uint8_t *) buf, (size_t) n) != TACKY_NET_TLS_OK) {
        int ignored;
        set_failed(c);
        (void) flush_below(c, &ignored);   /* the alert, if the socket takes it */
        *err = EIO;
        return -1;
    }
    return 1;
}

static int
handshaking(const tls_chan *c)
{
    int st = tacky_net_tls_state(c->tls);
    return st >= 0 && (st & TACKY_NET_TLS_HANDSHAKING);
}

static Tcl_WideInt now_us(void);

/* The driver of the channel below set to non-blocking (1) or back to
 * blocking (0), for a wait this layer bounds itself; Tcl keeps the stack's
 * own mode. 1 when it took. A scripted channel below runs Tcl here, which
 * can close this layer: busy for the call, as a raw call is, and 0 when it
 * did (the caller holds `c`, Tcl_Preserve, and checks `closed`). */
static int
below_mode(tls_chan *c, int nonblocking)
{
    Tcl_DriverBlockModeProc *mode = Tcl_ChannelBlockModeProc(Tcl_GetChannelType(c->parent));
    int was = c->busy, r;
    if (!mode) return 0;
    c->busy = 1;
    r = mode(Tcl_GetChannelInstanceData(c->parent),
             nonblocking ? TCL_MODE_NONBLOCKING : TCL_MODE_BLOCKING) == 0;
    c->busy = was;
    return r && !c->closed;
}

/* Wait, at most `left` microseconds (and 100 ms), for the channel below to
 * have something to read, or to take what waits here: a poll on its
 * descriptors, or a short sleep for a channel with none. */
static void
wait_below(tls_chan *c, Tcl_WideInt left)
{
#ifndef _WIN32
    struct pollfd p[2];
    void *h = NULL;
    int n = 0, ms = (int) (left / 1000) + 1;
    if (ms > 100) ms = 100;
    if (Tcl_GetChannelHandle(c->parent, TCL_READABLE, &h) == TCL_OK) {
        p[n].fd = (int) (intptr_t) h;
        p[n].events = POLLIN;
        p[n++].revents = 0;
    }
    if (out_pending(c) > 0 && Tcl_GetChannelHandle(c->parent, TCL_WRITABLE, &h) == TCL_OK) {
        if (n > 0 && p[0].fd == (int) (intptr_t) h) {
            p[0].events |= POLLOUT;
        } else {
            p[n].fd = (int) (intptr_t) h;
            p[n].events = POLLOUT;
            p[n++].revents = 0;
        }
    }
    if (n > 0) {
        (void) poll(p, (nfds_t) n, ms);
        return;
    }
#else
    (void) c;
    (void) left;
#endif
    Tcl_Sleep(10);
}

/* How a handshake step treats the channel below. */
enum {
    DRIVE_POLL,     /* read until it has nothing (non-blocking below) */
    DRIVE_ONCE,     /* read it once: a readable event's worth on a channel
                     * below still blocking */
    DRIVE_BLOCK     /* read it blocking, to the end */
};

/* Advance the handshake: 1 done, 0 still running (nothing more to read
 * now), -1 failed (*err, or c->failed). */
static int
drive_step(tls_chan *c, int how, int *err)
{
    for (;;) {
        int r;
        if (c->failed) { *err = EIO; return -1; }
        if (flush_below(c, err) < 0) return -1;
        if (!handshaking(c)) return 1;
        r = read_below(c, err);
        if (r < 0) return -1;
        if (r == 2) {
            set_failed_msg(c, "tls: the connection closed during the handshake");
            *err = EIO;
            return -1;
        }
        if (how == DRIVE_ONCE) {
            /* What the read fed may have an answer to go out now. */
            if (flush_below(c, err) < 0) return -1;
            return handshaking(c) ? 0 : 1;
        }
        if (r == 0 && how == DRIVE_POLL) return 0;
    }
}

/* Advance the handshake as far as the channel below allows without
 * blocking: from an event, or for a non-blocking caller. On a blocking
 * stack the channel below is non-blocking for the step. */
static int
drive_handshake_now(tls_chan *c, int *err)
{
    int r;
    if (c->nonblocking) return drive_step(c, DRIVE_POLL, err);
    if (!below_mode(c, 1)) {
        if (c->closed) { *err = EBADF; return -1; }
        return drive_step(c, DRIVE_ONCE, err);
    }
    r = drive_step(c, DRIVE_POLL, err);
    if (!c->closed) (void) below_mode(c, 0);
    if (c->closed) { *err = EBADF; return -1; }
    return r;
}

/* Run the handshake to its end for a blocking caller, waiting for the
 * server at most hs_wait_ms: 1 done, -1 failed (*err, or c->failed). A
 * channel below whose mode cannot be set is read blocking, unbounded, as
 * a blocking read of it would be. */
static int
drive_handshake_wait(tls_chan *c, int *err)
{
    Tcl_WideInt deadline, left;
    int r;
    if (!below_mode(c, 1)) {
        if (c->closed) { *err = EBADF; return -1; }
        return drive_step(c, DRIVE_BLOCK, err);
    }
    deadline = now_us() + (Tcl_WideInt) c->hs_wait_ms * 1000;
    for (;;) {
        r = drive_step(c, DRIVE_POLL, err);
        if (r != 0) break;
        left = deadline - now_us();
        if (left <= 0) {
            Tcl_Obj *m = Tcl_ObjPrintf("tls: the handshake did not finish within %d ms", c->hs_wait_ms);
            Tcl_IncrRefCount(m);
            set_failed_msg(c, Tcl_GetString(m));
            Tcl_DecrRefCount(m);
            *err = ETIMEDOUT;
            r = -1;
            break;
        }
        wait_below(c, left);
    }
    if (!c->closed) (void) below_mode(c, 0);
    if (c->closed) { *err = EBADF; return -1; }
    return r;
}

/* Advance the handshake: 1 done, 0 still running (non-blocking and nothing
 * more to read), -1 failed (*err, or c->failed). Blocking, it runs to the
 * end, or to its bound. */
static int
drive_handshake(tls_chan *c, int blocking, int *err)
{
    return blocking ? drive_handshake_wait(c, err) : drive_handshake_now(c, err);
}

/* ------------------------------------------------------------------------- */
/* Events                                                                      */

static void
timer_kill(tls_chan *c)
{
    if (c->timer) {
        Tcl_DeleteTimerHandler(c->timer);
        c->timer = NULL;
    }
}

/* Whether a read above has something to say without the channel below:
 * plaintext rustls holds, a failure, or the end. */
static int
readable_held(const tls_chan *c)
{
    int st = tacky_net_tls_state(c->tls);
    if (st < 0) st = 0;
    return (c->upmask & TCL_READABLE)
        && ((st & (TACKY_NET_TLS_HAS_PLAINTEXT | TACKY_NET_TLS_FAILED)) || c->failed || c->below_eof
            || c->below_errno);
}

static int TlsHandler(void *cd, int mask);

/* The zero-length timer: the events from below that came inside a raw call,
 * handled now, and what this layer holds already, passed up. Nothing
 * touches `c` after the notification, whose handlers may close it. */
static void
timer_run(void *cd)
{
    tls_chan *c = (tls_chan *) cd;
    int below = c->pending_below, up = 0;
    c->timer = NULL;
    c->pending_below = 0;
    Tcl_Preserve(c);
    if (below) up = TlsHandler(c, below);
    if (!c->closed) {
        if (readable_held(c)) up |= TCL_READABLE;
        up &= c->upmask;
        if (up) Tcl_NotifyChannel(c->self, up);
    }
    Tcl_Release(c);
}

/* Tell the channel below what this layer needs from it, and arm the timer
 * for what it holds already. */
static void
update_watch(tls_chan *c)
{
    int st = tacky_net_tls_state(c->tls);
    int below = 0;
    Tcl_DriverWatchProc *watch;
    if (c->closed) return;
    if (st < 0) st = 0;
    if (c->upmask & TCL_READABLE) below |= TCL_READABLE;
    if ((st & TACKY_NET_TLS_HANDSHAKING) && c->upmask) below |= TCL_READABLE;
    if (!c->below_errno && (out_pending(c) > 0 || (st & TACKY_NET_TLS_WANTS_WRITE))) below |= TCL_WRITABLE;
    if ((c->upmask & TCL_WRITABLE) && !c->below_errno) {
        if (!(st & TACKY_NET_TLS_HANDSHAKING) || c->hs_plain < HS_HIGH) {
            below |= TCL_WRITABLE;
        } else {
            below |= TCL_READABLE;
        }
    }
    watch = Tcl_ChannelWatchProc(Tcl_GetChannelType(c->parent));
    if (watch) {
        /* A scripted channel below runs Tcl here, which can close this
         * layer: busy for the call, and nothing more once it did (every
         * caller holds `c`, Tcl_Preserve). */
        int was = c->busy;
        c->busy = 1;
        watch(Tcl_GetChannelInstanceData(c->parent), below);
        c->busy = was;
        if (c->closed) return;
    }
    if (c->pending_below || readable_held(c)) {
        if (!c->timer) c->timer = Tcl_CreateTimerHandler(0, timer_run, c);
    } else {
        timer_kill(c);
    }
}

static void
TlsWatch(void *cd, int mask)
{
    tls_chan *c = (tls_chan *) cd;
    c->upmask = mask & (TCL_READABLE | TCL_WRITABLE | TCL_EXCEPTION);
    Tcl_Preserve(c);
    update_watch(c);
    Tcl_Release(c);
}

/* An event from below: flush, advance a handshake, pass up what is true. */
static int
TlsHandler(void *cd, int mask)
{
    tls_chan *c = (tls_chan *) cd;
    int err = 0, up = 0, st;
    if (c->closed) return 0;
    if (c->busy) {
        /* From inside a raw call below: nothing passes up now (a handler
         * run here would run inside that call, and could close this layer
         * under it). The timer handles it once the call is over. */
        c->pending_below |= mask;
        if (!c->timer) c->timer = Tcl_CreateTimerHandler(0, timer_run, c);
        return 0;
    }
    timer_kill(c);
    Tcl_Preserve(c);
    /* What came inside a raw call and has not been handled yet. */
    mask |= c->pending_below;
    c->pending_below = 0;
    if (mask & TCL_WRITABLE) (void) flush_below(c, &err);
    /* The handshake's records are read here, so a host that waits for
     * readable to call tacky::core::net::tls::handshake still hears of each step (its
     * read answers EAGAIN meanwhile), and one waiting for writable hears
     * of the end. Never blocking, whatever the stack's mode: an event
     * handler that waited for the server's next flight would hold the
     * thread's whole event loop. */
    if (!c->closed && (mask & TCL_READABLE) && !c->failed && handshaking(c)) {
        int r = drive_handshake(c, 0, &err);
        if (r < 0) {
            up |= c->upmask & (TCL_READABLE | TCL_WRITABLE);
        } else if (r == 1) {
            up |= c->upmask & TCL_WRITABLE;
        }
    }
    if (c->closed) {
        Tcl_Release(c);
        return 0;
    }
    st = tacky_net_tls_state(c->tls);
    if (st < 0) st = 0;
    if ((mask & TCL_READABLE) && (c->upmask & TCL_READABLE)) up |= TCL_READABLE;
    if ((mask & TCL_WRITABLE) && (c->upmask & TCL_WRITABLE)
        && (!(st & TACKY_NET_TLS_HANDSHAKING) || c->hs_plain < HS_HIGH)
        && out_pending(c) < OUT_HIGH) {
        up |= TCL_WRITABLE;
    }
    if (c->failed || c->below_errno) up |= c->upmask & (TCL_READABLE | TCL_WRITABLE);
    up |= mask & c->upmask & TCL_EXCEPTION;
    update_watch(c);
    Tcl_Release(c);
    return up;
}

/* ------------------------------------------------------------------------- */
/* The driver                                                                  */

static int tls_input(tls_chan *c, char *buf, int toRead, int *errorCodePtr);
static int tls_output(tls_chan *c, const char *buf, int toWrite, int *errorCodePtr);

static int
TlsInput(void *cd, char *buf, int toRead, int *errorCodePtr)
{
    tls_chan *c = (tls_chan *) cd;
    int n;
    *errorCodePtr = 0;
    if (toRead <= 0) return 0;
    if (c->busy) {
        /* From a script below, inside this layer's own raw call. */
        *errorCodePtr = EINVAL;
        return -1;
    }
    if (c->below_errno) {
        *errorCodePtr = c->below_errno;
        return -1;
    }
    Tcl_Preserve(c);
    n = tls_input(c, buf, toRead, errorCodePtr);
    Tcl_Release(c);
    return n;
}

static int
tls_input(tls_chan *c, char *buf, int toRead, int *errorCodePtr)
{
    /* A blocking read that meets the handshake waits for it within its
     * bound, as a blocking write or `handshake` does. */
    if (!c->nonblocking && !c->failed && handshaking(c)) {
        int err = 0;
        if (drive_handshake(c, 1, &err) < 0) {
            if (c->closed) { *errorCodePtr = EBADF; return -1; }
            if (c->failed) return report_failure(c, errorCodePtr);
            *errorCodePtr = err;
            return -1;
        }
    }
    for (;;) {
        size_t got = 0;
        int err = 0, r;
        int rc = tacky_net_tls_read(c->tls, (uint8_t *) buf, (size_t) toRead, &got);
        if (rc == TACKY_NET_TLS_OK) return (int) got;
        if (rc == TACKY_NET_TLS_EOF) return 0;
        if (rc != TACKY_NET_TLS_WOULDBLOCK) {
            set_failed(c);
            return report_failure(c, errorCodePtr);
        }
        if (c->failed) return report_failure(c, errorCodePtr);
        if (c->below_eof) {
            /* The end below was told and the library still has nothing to
             * say about it: no close_notify came, and nothing more will.
             * Reading again would only spin. */
            set_failed_msg(c, "tls: the connection closed without close_notify (truncated)");
            return report_failure(c, errorCodePtr);
        }
        /* Nothing yet: what is owed goes out first (the handshake's
         * answers), then the channel below is read. */
        if (flush_below(c, &err) < 0) {
            *errorCodePtr = err;
            return -1;
        }
        r = read_below(c, &err);
        if (r < 0) {
            if (c->closed) { *errorCodePtr = EBADF; return -1; }
            if (c->failed) return report_failure(c, errorCodePtr);
            *errorCodePtr = err;
            return -1;
        }
        if (r == 0 && c->nonblocking) {
            (void) flush_below(c, &err);
            update_watch(c);
            *errorCodePtr = EAGAIN;
            return -1;
        }
        /* 1: fed, read again; 2: the end, the next read says how it ended. */
    }
}

static int
TlsOutput(void *cd, const char *buf, int toWrite, int *errorCodePtr)
{
    tls_chan *c = (tls_chan *) cd;
    int n;
    *errorCodePtr = 0;
    if (c->busy) {
        /* From a script below, inside this layer's own raw call: the
         * blocking loops below would spin on a flush that cannot start. */
        *errorCodePtr = EINVAL;
        return -1;
    }
    Tcl_Preserve(c);
    n = tls_output(c, buf, toWrite, errorCodePtr);
    Tcl_Release(c);
    return n;
}

static int
tls_output(tls_chan *c, const char *buf, int toWrite, int *errorCodePtr)
{
    int err = 0, was_hs;
    if (c->failed) return report_failure(c, errorCodePtr);
    if (c->below_errno) {
        *errorCodePtr = c->below_errno;
        return -1;
    }
    if (toWrite <= 0) return 0;
    if (handshaking(c)) {
        int r = drive_handshake(c, !c->nonblocking, &err);
        if (r < 0) {
            if (c->closed) { *errorCodePtr = EBADF; return -1; }
            if (c->failed) return report_failure(c, errorCodePtr);
            *errorCodePtr = err;
            return -1;
        }
        if (r == 0 && c->hs_plain >= HS_HIGH) {
            update_watch(c);
            *errorCodePtr = EAGAIN;
            return -1;
        }
    }
    if (c->nonblocking && out_pending(c) >= OUT_HIGH) {
        if (flush_below(c, &err) < 0) {
            if (c->closed) { *errorCodePtr = EBADF; return -1; }
            *errorCodePtr = err;
            return -1;
        }
        if (out_pending(c) >= OUT_HIGH) {
            update_watch(c);
            *errorCodePtr = EAGAIN;
            return -1;
        }
    }
    was_hs = handshaking(c);
    if (tacky_net_tls_write(c->tls, (const uint8_t *) buf, (size_t) toWrite) != TACKY_NET_TLS_OK) {
        set_failed(c);
        return report_failure(c, errorCodePtr);
    }
    if (was_hs) c->hs_plain += (size_t) toWrite;
    for (;;) {
        int r = flush_below(c, &err);
        if (r < 0) {
            *errorCodePtr = err;
            return -1;
        }
        if (r == 1 || c->nonblocking) break;
    }
    update_watch(c);
    return toWrite;
}

/* The ciphertext this layer holds when the stack closes: a non-blocking
 * write answers once its plaintext is in rustls, so up to OUT_HIGH of it
 * can still be here, and Tcl's background flush only knows the generic
 * buffer -- one try and a free cut the stream short. It goes out now,
 * waiting for the socket below (poll on its fd, or short sleeps for a
 * channel with none) for at most CLOSE_FLUSH_MS, so a peer that stopped
 * reading costs a bounded wait and not a hang. */
static Tcl_WideInt
now_us(void)
{
    Tcl_Time t;
    Tcl_GetTime(&t);
    return (Tcl_WideInt) t.sec * 1000000 + t.usec;
}

static void
flush_on_close(tls_chan *c)
{
    Tcl_WideInt deadline = now_us() + (Tcl_WideInt) c->close_wait_ms * 1000;
    int err = 0;
    /* A blocking stack's raw write below would block with no regard for
     * the bound: the driver below is non-blocking for the wait. */
    Tcl_DriverBlockModeProc *mode = Tcl_ChannelBlockModeProc(Tcl_GetChannelType(c->parent));
    void *below = Tcl_GetChannelInstanceData(c->parent);
    int switched = !c->nonblocking && mode && mode(below, TCL_MODE_NONBLOCKING) == 0;
#ifndef _WIN32
    void *h = NULL;
    int fd = -1;
    if (Tcl_GetChannelHandle(c->parent, TCL_WRITABLE, &h) == TCL_OK) fd = (int) (intptr_t) h;
#endif
    for (;;) {
        Tcl_WideInt left;
        if (flush_below(c, &err) != 0) break;
        left = deadline - now_us();
        if (left <= 0) break;
#ifndef _WIN32
        if (fd >= 0) {
            struct pollfd p = { fd, POLLOUT, 0 };
            int ms = (int) (left / 1000) + 1;
            if (poll(&p, 1, ms > 100 ? 100 : ms) < 0 && errno != EINTR) break;
            continue;
        }
#endif
        Tcl_Sleep(10);
    }
    if (switched) (void) mode(below, TCL_MODE_BLOCKING);
}

static void
tls_free(void *cd)
{
    tls_chan *c = (tls_chan *) cd;
    tacky_net_tls_destroy(c->tls);
    if (c->error) Tcl_DecrRefCount(c->error);
    if (c->out) Tcl_Free(c->out);
    Tcl_Free(c);
}

static int
TlsClose2(void *cd, Tcl_Interp *interp, int flags)
{
    tls_chan *c = (tls_chan *) cd;
    (void) interp;
    if ((flags & (TCL_CLOSE_READ | TCL_CLOSE_WRITE)) != 0) return EINVAL;
    timer_kill(c);
    if (!c->failed) {
        /* close_notify behind whatever ciphertext is still here. */
        (void) tacky_net_tls_close(c->tls);
    }
    /* Closed by a script below from inside this layer's raw call (N1):
     * nothing can be written below from here, and the wait would only run
     * out its bound. The outer call sees `closed` and ends. */
    if (!c->busy) flush_on_close(c);
    /* An event from below during that flush armed the timer again. */
    timer_kill(c);
    c->closed = 1;
    /* Freed now, or when the outermost call into this layer that holds it
     * (Tcl_Preserve) returns. */
    Tcl_EventuallyFree(c, tls_free);
    return 0;
}

/* The channel moves between threads (Tcl_CutChannel, Tcl_SpliceChannel):
 * the timer, which is the thread's, is cancelled in the one it leaves and
 * armed again in the one it joins. */
static void
TlsThreadAction(void *cd, int action)
{
    tls_chan *c = (tls_chan *) cd;
    if (action == TCL_CHANNEL_THREAD_REMOVE) {
        c->rehome = c->timer != NULL;
        timer_kill(c);
    } else if (c->rehome) {
        c->rehome = 0;
        if (!c->timer) c->timer = Tcl_CreateTimerHandler(0, timer_run, c);
    }
}

static int
TlsBlockMode(void *cd, int mode)
{
    tls_chan *c = (tls_chan *) cd;
    /* Tcl sets the mode of every layer of the stack itself. */
    c->nonblocking = (mode == TCL_MODE_NONBLOCKING);
    return 0;
}

static int
TlsSetOption(void *cd, Tcl_Interp *interp, const char *name, const char *value)
{
    tls_chan *c = (tls_chan *) cd;
    Tcl_DriverSetOptionProc *p = Tcl_ChannelSetOptionProc(Tcl_GetChannelType(c->parent));
    if (p) return p(Tcl_GetChannelInstanceData(c->parent), interp, name, value);
    return Tcl_BadChannelOption(interp, name, "");
}

/* Every driver option is the one below's (-peername, -sockname, -error,
 * ...): what the http package asks of a socket. */
static int
TlsGetOption(void *cd, Tcl_Interp *interp, const char *name, Tcl_DString *ds)
{
    tls_chan *c = (tls_chan *) cd;
    Tcl_DriverGetOptionProc *p = Tcl_ChannelGetOptionProc(Tcl_GetChannelType(c->parent));
    if (p) return p(Tcl_GetChannelInstanceData(c->parent), interp, name, ds);
    if (name == NULL) return TCL_OK;
    return Tcl_BadChannelOption(interp, name, "");
}

static const Tcl_ChannelType TlsChannelType = {
    "tackytls",
    TCL_CHANNEL_VERSION_5,
    NULL,                 /* closeProc: close2Proc only */
    TlsInput,
    TlsOutput,
    NULL,                 /* seekProc */
    TlsSetOption,
    TlsGetOption,
    TlsWatch,
    NULL,                 /* getHandleProc: Tcl_GetChannelHandle asks the
                           * bottom of a stack, never this layer */
    TlsClose2,
    TlsBlockMode,
    NULL,                 /* flushProc */
    TlsHandler,
    NULL,                 /* wideSeekProc */
    TlsThreadAction,
    NULL,                 /* truncateProc */
};

/* ------------------------------------------------------------------------- */
/* Commands                                                                    */

/* The TLS layer of the channel named by obj (the top or any layer below
 * it), or NULL with a BAD_CHANNEL error. */
static tls_chan *
find_layer(Tcl_Interp *interp, Tcl_Obj *obj)
{
    int mode;
    Tcl_Channel ch = Tcl_GetChannel(interp, Tcl_GetString(obj), &mode);
    if (!ch) return NULL;
    /* Tcl_GetChannel answers the bottom of a stack. */
    for (ch = Tcl_GetTopChannel(ch); ch; ch = Tcl_GetStackedChannel(ch)) {
        if (Tcl_GetChannelType(ch) == &TlsChannelType) {
            return (tls_chan *) Tcl_GetChannelInstanceData(ch);
        }
    }
    atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "BAD_CHANNEL", "not a TLS channel");
    return NULL;
}

/* Stack a TLS client layer on `ch` for `server` (with `cafile`, or NULL).
 * TCL_OK with the channel's name as the result. */
/* The options import and socket share: the certificates the user accepted
 * (-pin, -ignore-until and -ignore-sha256) and the close's bound
 * (-close-wait-ms). */
typedef struct { const char *pin, *until, *close_wait, *hs_wait, *ignore_pin; } trust_opts;

static int
trust_opt(const char *opt, Tcl_Obj *val, trust_opts *t)
{
    if (strcmp(opt, "-pin") == 0) { t->pin = Tcl_GetString(val); return 1; }
    if (strcmp(opt, "-ignore-until") == 0) { t->until = Tcl_GetString(val); return 1; }
    if (strcmp(opt, "-ignore-sha256") == 0) { t->ignore_pin = Tcl_GetString(val); return 1; }
    if (strcmp(opt, "-close-wait-ms") == 0) { t->close_wait = Tcl_GetString(val); return 1; }
    if (strcmp(opt, "-handshake-wait-ms") == 0) { t->hs_wait = Tcl_GetString(val); return 1; }
    return 0;
}

/* -close-wait-ms, or CLOSE_FLUSH_MS when not given. */
static int
close_wait_ms(Tcl_Interp *interp, const trust_opts *t, int *ms)
{
    Tcl_WideInt v;
    Tcl_Obj *o;
    int ok;
    *ms = CLOSE_FLUSH_MS;
    if (!t->close_wait || !*t->close_wait) return TCL_OK;
    o = Tcl_NewStringObj(t->close_wait, -1);
    Tcl_IncrRefCount(o);
    ok = Tcl_GetWideIntFromObj(NULL, o, &v) == TCL_OK && v >= 0 && v <= CLOSE_WAIT_MAX_MS;
    Tcl_DecrRefCount(o);
    if (!ok) {
        return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "-close-wait-ms takes milliseconds, 0 to 600000");
    }
    *ms = (int) v;
    return TCL_OK;
}

/* -handshake-wait-ms, or HANDSHAKE_WAIT_MS when not given. */
static int
handshake_wait_ms(Tcl_Interp *interp, const trust_opts *t, int *ms)
{
    Tcl_WideInt v;
    Tcl_Obj *o;
    int ok;
    *ms = HANDSHAKE_WAIT_MS;
    if (!t->hs_wait || !*t->hs_wait) return TCL_OK;
    o = Tcl_NewStringObj(t->hs_wait, -1);
    Tcl_IncrRefCount(o);
    ok = Tcl_GetWideIntFromObj(NULL, o, &v) == TCL_OK && v >= 1 && v <= CLOSE_WAIT_MAX_MS;
    Tcl_DecrRefCount(o);
    if (!ok) {
        return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "-handshake-wait-ms takes milliseconds, 1 to 600000");
    }
    *ms = (int) v;
    return TCL_OK;
}

/* The one-entry overrides array for `server`: *n 0 for none. The strings
 * point at the options' own, valid for the call. */
static int
trust_entry(Tcl_Interp *interp, const char *server, const trust_opts *t,
            tacky_trust_override_t *o, size_t *n)
{
    Tcl_WideInt secs;
    Tcl_Obj *obj;
    int has_pin = t->pin && *t->pin, has_until = t->until && *t->until;
    int has_ignore_pin = t->ignore_pin && *t->ignore_pin;
    *n = 0;
    memset(o, 0, sizeof *o);
    if (!has_pin && !has_until && !has_ignore_pin) return TCL_OK;
    o->host.p = server;
    o->host.len = strlen(server);
    if (has_pin) {
        o->sha256_hex.p = t->pin;
        o->sha256_hex.len = strlen(t->pin);
    }
    if (has_until) {
        obj = Tcl_NewStringObj(t->until, -1);
        Tcl_IncrRefCount(obj);
        if (Tcl_GetWideIntFromObj(NULL, obj, &secs) != TCL_OK || secs < 0) {
            Tcl_DecrRefCount(obj);
            return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "-ignore-until takes seconds since the epoch");
        }
        Tcl_DecrRefCount(obj);
        o->ignore_until = (int64_t) secs;
    }
    if (has_ignore_pin) {
        o->ignore_sha256_hex.p = t->ignore_pin;
        o->ignore_sha256_hex.len = strlen(t->ignore_pin);
    }
    *n = 1;
    return TCL_OK;
}

static int
do_import(Tcl_Interp *interp, Tcl_Channel ch, const char *server, const char *cafile, const trust_opts *trust)
{
    tacky_net_tls_t *t = NULL;
    tls_chan *c;
    Tcl_DString ds;
    tacky_trust_override_t ov;
    size_t nov;
    Tcl_Channel top;
    int mode;
    int rc, wait_ms, hs_ms;
    /* The layer this one goes on: the current top (Tcl_GetChannel answers
     * the bottom). */
    ch = Tcl_GetTopChannel(ch);
    mode = Tcl_GetChannelMode(ch) & (TCL_READABLE | TCL_WRITABLE);
    if (mode != (TCL_READABLE | TCL_WRITABLE)) {
        return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "the channel must be readable and writable");
    }
    if (close_wait_ms(interp, trust, &wait_ms) != TCL_OK) return TCL_ERROR;
    if (handshake_wait_ms(interp, trust, &hs_ms) != TCL_OK) return TCL_ERROR;
    if (trust_entry(interp, server, trust, &ov, &nov) != TCL_OK) return TCL_ERROR;
    rc = tacky_net_tls_new_trusting(server, cafile, nov ? &ov : NULL, nov, &t);
    if (rc != TACKY_NET_TLS_OK) return tls_fail(interp, rc);
    c = (tls_chan *) Tcl_Alloc(sizeof *c);
    memset(c, 0, sizeof *c);
    c->tls = t;
    c->parent = ch;
    c->close_wait_ms = wait_ms;
    c->hs_wait_ms = hs_ms;
    Tcl_DStringInit(&ds);
    if (Tcl_GetChannelOption(NULL, ch, "-blocking", &ds) == TCL_OK) {
        c->nonblocking = strcmp(Tcl_DStringValue(&ds), "0") == 0;
    }
    Tcl_DStringFree(&ds);
    top = Tcl_StackChannel(interp, &TlsChannelType, c, mode, ch);
    if (!top) {
        tacky_net_tls_destroy(t);
        Tcl_Free(c);
        return TCL_ERROR;
    }
    c->self = top;
    Tcl_SetObjResult(interp, Tcl_NewStringObj(Tcl_GetChannelName(top), -1));
    return TCL_OK;
}

static int
ImportCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const char *server = NULL, *cafile = NULL;
    trust_opts trust = {NULL, NULL, NULL, NULL, NULL};
    Tcl_Channel ch;
    int mode;
    Tcl_Size i;
    (void) cd;
    if (objc < 2 || objc % 2 != 0) {
        Tcl_WrongNumArgs(interp, 1, objv, "channel -servername host ?-cafile path? ?-pin sha256? ?-ignore-until seconds? ?-ignore-sha256 sha256? ?-close-wait-ms ms? ?-handshake-wait-ms ms?");
        return TCL_ERROR;
    }
    for (i = 2; i < objc; i += 2) {
        const char *opt = Tcl_GetString(objv[i]);
        if (strcmp(opt, "-servername") == 0) {
            server = Tcl_GetString(objv[i + 1]);
        } else if (strcmp(opt, "-cafile") == 0) {
            cafile = Tcl_GetString(objv[i + 1]);
        } else if (trust_opt(opt, objv[i + 1], &trust)) {
            continue;
        } else {
            char msg[240];
            snprintf(msg, sizeof msg, "unknown option \"%.100s\": must be -servername, -cafile, -pin, -ignore-until, -ignore-sha256, -close-wait-ms or -handshake-wait-ms", opt);
            return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", msg);
        }
    }
    if (!server || !*server) {
        return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "-servername is required");
    }
    ch = Tcl_GetChannel(interp, Tcl_GetString(objv[1]), &mode);
    if (!ch) return TCL_ERROR;
    return do_import(interp, ch, server, cafile, &trust);
}

static int
SocketCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const char *server = NULL, *cafile = NULL;
    trust_opts trust = {NULL, NULL, NULL, NULL, NULL};
    Tcl_Obj *cmd, *proxy = NULL;
    Tcl_Channel ch;
    Tcl_Size i, passed = 0;
    int mode, code;
    (void) cd;
    if (objc < 3) {
        Tcl_WrongNumArgs(interp, 1, objv, "?-cafile path? ?-servername host? ?-proxy proxy? ?-pin sha256? ?-ignore-until seconds? ?-ignore-sha256 sha256? ?-close-wait-ms ms? ?-handshake-wait-ms ms? ?options...? host port");
        return TCL_ERROR;
    }
    cmd = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(cmd);
    Tcl_ListObjAppendElement(NULL, cmd, Tcl_NewStringObj("::socket", -1));
    for (i = 1; i < objc - 2; i++) {
        const char *opt = Tcl_GetString(objv[i]);
        if ((strcmp(opt, "-cafile") == 0 || strcmp(opt, "-servername") == 0) && i + 1 < objc - 2) {
            if (opt[1] == 'c') cafile = Tcl_GetString(objv[i + 1]);
            else server = Tcl_GetString(objv[i + 1]);
            i++;
        } else if (strcmp(opt, "-proxy") == 0 && i + 1 < objc - 2) {
            proxy = objv[++i];
        } else if (i + 1 < objc - 2 && trust_opt(opt, objv[i + 1], &trust)) {
            i++;
        } else if (strcmp(opt, "-server") == 0) {
            Tcl_DecrRefCount(cmd);
            return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG", "tacky::core::net::tls::socket is a client: no -server");
        } else {
            if (strcmp(opt, "-async") != 0) passed++;
            Tcl_ListObjAppendElement(NULL, cmd, objv[i]);
        }
    }
    if (!server) server = Tcl_GetString(objv[objc - 2]);
    if (proxy != NULL && Tcl_GetCharLength(proxy) > 0) {
        /* Through the proxy, by tacky-core's dial as net::socket::connect
         * makes it: ::socket would resolve and connect around it. */
        Tcl_DecrRefCount(cmd);
        if (passed > 0) {
            return atcl_error(interp, PKG, TACKY_NET_TLS_E_ARG, "ARG",
                              "-proxy takes no socket options but -async: the proxy is dialled, not HOST");
        }
        if (tackynet_dial(interp, objv[objc - 2], objv[objc - 1], proxy, &ch) != TCL_OK) return TCL_ERROR;
    } else {
        Tcl_ListObjAppendElement(NULL, cmd, objv[objc - 2]);
        Tcl_ListObjAppendElement(NULL, cmd, objv[objc - 1]);
        code = Tcl_EvalObjEx(interp, cmd, TCL_EVAL_DIRECT);
        Tcl_DecrRefCount(cmd);
        if (code != TCL_OK) return code;
        ch = Tcl_GetChannel(interp, Tcl_GetString(Tcl_GetObjResult(interp)), &mode);
        if (!ch) return TCL_ERROR;
    }
    if (do_import(interp, ch, server, cafile, &trust) != TCL_OK) {
        Tcl_Obj *saved = Tcl_GetObjResult(interp);
        Tcl_Obj *opts;
        Tcl_IncrRefCount(saved);
        opts = Tcl_GetReturnOptions(interp, TCL_ERROR);
        Tcl_IncrRefCount(opts);
        Tcl_UnregisterChannel(interp, ch);
        Tcl_SetObjResult(interp, saved);
        Tcl_SetReturnOptions(interp, opts);
        Tcl_DecrRefCount(saved);
        Tcl_DecrRefCount(opts);
        return TCL_ERROR;
    }
    return TCL_OK;
}

static int
HandshakeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tls_chan *c;
    int err = 0, r;
    (void) cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "channel");
        return TCL_ERROR;
    }
    c = find_layer(interp, objv[1]);
    if (!c) return TCL_ERROR;
    if (c->busy) {
        /* From a script below, inside this layer's own raw call. */
        err = EINVAL;
        Tcl_SetErrno(err);
        return atcl_error(interp, PKG, err, "IO", Tcl_ErrnoMsg(err));
    }
    Tcl_Preserve(c);
    r = drive_handshake(c, !c->nonblocking, &err);
    update_watch(c);
    if (r < 0) {
        int code;
        if (c->closed) err = EBADF;
        if (!c->closed && c->failed) {
            code = atcl_error(interp, PKG, TACKY_NET_TLS_E_TLS, "TLS", Tcl_GetString(c->error));
        } else {
            Tcl_SetErrno(err);
            code = atcl_error(interp, PKG, err, "IO", Tcl_ErrnoMsg(err));
        }
        Tcl_Release(c);
        return code;
    }
    Tcl_Release(c);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(r == 1));
    return TCL_OK;
}

static void
status_put(Tcl_Obj *d, const char *key, Tcl_Obj *v)
{
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(key, -1), v);
}

static int
StatusCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tls_chan *c;
    tacky_net_tls_info_t info;
    Tcl_Obj *d, *error;
    int rc;
    (void) cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "channel");
        return TCL_ERROR;
    }
    c = find_layer(interp, objv[1]);
    if (!c) return TCL_ERROR;
    memset(&info, 0, sizeof info);
    rc = tacky_net_tls_info(c->tls, &info);
    if (rc != TACKY_NET_TLS_OK) return tls_fail(interp, rc);
    /* A failure found at this layer (a cut during the handshake) that the
     * library did not see. */
    error = info.error.len == 0 && c->failed && c->error ? c->error : view_str(info.error);
    /* The keys in the order the JSON object had them, so the dict reads as
     * it did. */
    d = Tcl_NewDictObj();
    status_put(d, "alpn", view_str(info.alpn));
    status_put(d, "certificate", info.certificate ? view_cert(info.certificate) : Tcl_NewObj());
    status_put(d, "cipher", view_str(info.cipher));
    status_put(d, "error", error);
    status_put(d, "exception", Tcl_NewBooleanObj(info.exception));
    status_put(d, "handshake", Tcl_NewStringObj(info.handshaking ? "pending" : "done", -1));
    status_put(d, "peer_closed", Tcl_NewBooleanObj(info.peer_closed));
    status_put(d, "pinned", Tcl_NewBooleanObj(info.pinned));
    status_put(d, "protocol", view_str(info.protocol));
    status_put(d, "server_name", view_str(info.server_name));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

int
tackytls_init(Tcl_Interp *interp)
{
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::tls::import",    ImportCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::tls::socket",    SocketCmd,    NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::tls::handshake", HandshakeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::net::tls::status",    StatusCmd,    NULL, NULL);
    return TCL_OK;
}
