/* common.h -- what the two implementations of tacky_media.h share: this
 * repository's (src/tacky_media.c, over libdatachannel) and the libwebrtc
 * one (webrtc/). Internal, not installed; C11, and usable from C++.
 *
 * src/common.c holds the part of the ABI no engine shows through, so a host
 * sees the same thing from either library: the version, the status texts,
 * the enum and capability names, tacky_media_free, the config check that
 * opens tacky_media_open, and the event queue behind tacky_media_poll,
 * tacky_media_poll_fd and tacky_media_wakeup -- the threading contract of
 * tacky_media.h ("Events and threading") is this one piece of code.
 *
 * The queue is intrusive and never allocates: an implementation's item
 * begins with an arq_node (in C++, a standard-layout struct with the node
 * first), and what the item means stays the implementation's. Engine
 * threads arq_push; the polling thread (tacky_media_poll) or the event
 * thread takes the whole list and hands it to the implementation's
 * dispatch function, which turns the items into events, delivers each
 * between arq_deliver_begin and arq_deliver_end, and frees them.
 *
 * Each implementation defines ar_queue() to find a backend's queue. */

#ifndef TACKY_MEDIA_COMMON_H
#define TACKY_MEDIA_COMMON_H

#include "tacky_media.h"

#include "tm_thread.h"
#include <stdint.h>
#include <time.h>

#ifdef __cplusplus
extern "C" {
/* C++ has no _Atomic before C++23. Only common.c touches these fields, so
 * C++ sees a plain object of the same size and alignment. */
#define AR_ATOMIC
#else
#define AR_ATOMIC _Atomic
#endif

/* Test seams (TACKY_MEDIA_TESTING, the test build only): with
 * tacky_media_test_alloc_fail = n > 0 the n-th allocation from now fails,
 * and each call an F_* bit of tacky_media_test_faults names fails
 * (tests/test_tacky_media.c has the same bits). */
#ifdef TACKY_MEDIA_TESTING
extern AR_ATOMIC int tacky_media_test_alloc_fail;
extern AR_ATOMIC unsigned tacky_media_test_faults;
#define F_PIPE        (1u << 0)
#define F_THREAD      (1u << 1)
#define F_CREATE_DC   (1u << 2)
#define F_ENUM_AUDIO  (1u << 3)
#define F_ENUM_CAMS   (1u << 4)
#define F_SENDER_NEW  (1u << 5)
#define F_RECV_NEW    (1u << 6)
#define F_RECV_ATTACH (1u << 7)
#define F_START       (1u << 8)
#define F_ADD_TRACK   (1u << 9)
#define F_NO_DEVICE   (1u << 10)
#define F_EVENT_OOM   (1u << 11)
#define F_TRACK_OOM   (1u << 12)
#define F_VOLUME      (1u << 13)
#define FAULT(f) ((tacky_media_test_faults & (f)) != 0)
#else
#define FAULT(f) 0
#endif

/* tacky_media_open's checks before it allocates: *out NULL, then
 * TACKY_MEDIA_E_INVALID (no config, out or on_event; a flag tacky_media.h
 * does not define; an on_log with a level that is none), TACKY_MEDIA_E_VERSION (another major, a later minor),
 * or TACKY_MEDIA_OK. */
int ar_open_check(const tacky_media_config *config, tacky_media_backend **out);

/* `in` with what would let a reader of the log into a call put out of
 * sight, for a log line or an error text from an engine: the value of an
 * ICE password (a=ice-pwd:, ice_pwd=, "icePwd":, pwd="..."), of a password
 * or credential, of an ICE ufrag on a line that also has a password, the
 * ufrag and pwd of a candidate as libwebrtc logs it (Cand[...]), and the
 * user:pass@ of a STUN or TURN URL (turn:user:pass@host,
 * turns://user:pass@host), each as "***". Written to `out`, NUL-ended and
 * cut to `cap` bytes; returns the length the whole text takes, as snprintf
 * does: never more than strlen(in) plus 6 per secret. */
size_t ar_redact(const char *in, char *out, size_t cap);

typedef struct arq_node {
    struct arq_node *next;
    uint64_t         seq;   /* the order of arq_push; arq_insert's mark */
} arq_node;

/* Deliver the items of `list` (oldest first) and free them; returns the
 * number of events delivered. */
typedef int (*arq_dispatch_fn)(void *owner, arq_node *list);

typedef struct arq {
    pthread_mutex_t  lock;        /* the list and the flags below it */
    pthread_cond_t   cond;
    arq_node        *head, *tail;
    uint64_t         seq;
    int              wake, stop;
    int              pipe_r, pipe_w;  /* readable while items wait; -1 with the thread */
    pthread_t        thread;
    int              thread_on;   /* TACKY_MEDIA_FLAG_EVENT_THREAD */
    pthread_mutex_t  deliver;     /* held while the callback runs */
    AR_ATOMIC int    polling, dispatching;
    pthread_t        dispatcher;
    arq_dispatch_fn  dispatch;
    void            *owner;
} arq;

/* A condition waited on with a deadline on CLOCK_MONOTONIC (the wall clock
 * may jump), and that wait: 0, or ETIMEDOUT once `dl` has passed. */
void tm_cond_init_monotonic(pthread_cond_t *c);
int  tm_cond_wait_until(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *dl);

/* The backend's queue: each implementation's. */
arq *ar_queue(tacky_media_backend *b);

/* Set the queue up for `owner`: its poll descriptor, or with event_thread
 * its thread, which may dispatch at once. TACKY_MEDIA_E_FAILURE (nothing
 * left to undo) or TACKY_MEDIA_OK. */
int arq_init(arq *q, int event_thread, arq_dispatch_fn dispatch, void *owner);
/* tacky_media_close's first step: TACKY_MEDIA_E_STATE from the callback or
 * while a thread polls (nothing done), else the event thread joined. */
int arq_stop(arq *q);
/* Its last, once nothing can push: the queue gone, what it still held
 * returned for the owner to free. */
arq_node *arq_destroy(arq *q);

void     arq_push(arq *q, arq_node *n);
/* The newest item now, for arq_insert. */
uint64_t arq_mark(arq *q);
/* Put `list` before the first item newer than `mark`: what an op says after
 * an engine call goes before what that call queued meanwhile. */
void     arq_insert(arq *q, uint64_t mark, arq_node *list);

/* Around each callback: tacky_media_close_peer from another thread waits
 * on `deliver`, and arq_on_dispatcher tells the callback's own thread. */
void arq_deliver_begin(arq *q);
void arq_deliver_end(arq *q);
int  arq_on_dispatcher(arq *q);

#ifdef __cplusplus
}
#endif

#endif /* TACKY_MEDIA_COMMON_H */
