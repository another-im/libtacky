/* common.h -- what the two implementations of another_rtc.h share: this
 * repository's (src/another_rtc.c, over libdatachannel) and the libwebrtc
 * one (webrtc/). Internal, not installed; C11, and usable from C++.
 *
 * src/common.c holds the part of the ABI no engine shows through, so a host
 * sees the same thing from either library: the version, the status texts,
 * the enum and capability names, another_rtc_free, the config check that
 * opens another_rtc_open, and the event queue behind another_rtc_poll,
 * another_rtc_poll_fd and another_rtc_wakeup -- the threading contract of
 * another_rtc.h ("Events and threading") is this one piece of code.
 *
 * The queue is intrusive and never allocates: an implementation's item
 * begins with an arq_node (in C++, a standard-layout struct with the node
 * first), and what the item means stays the implementation's. Engine
 * threads arq_push; the polling thread (another_rtc_poll) or the event
 * thread takes the whole list and hands it to the implementation's
 * dispatch function, which turns the items into events, delivers each
 * between arq_deliver_begin and arq_deliver_end, and frees them.
 *
 * Each implementation defines ar_queue() to find a backend's queue. */

#ifndef ANOTHER_RTC_COMMON_H
#define ANOTHER_RTC_COMMON_H

#include "another_rtc.h"

#include <pthread.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
/* C++ has no _Atomic before C++23. Only common.c touches these fields, so
 * C++ sees a plain object of the same size and alignment. */
#define AR_ATOMIC
#else
#define AR_ATOMIC _Atomic
#endif

/* Test seams (ANOTHER_RTC_TESTING, the test build only): with
 * another_rtc_test_alloc_fail = n > 0 the n-th allocation from now fails,
 * and each call an F_* bit of another_rtc_test_faults names fails
 * (tests/test_another_rtc.c has the same bits). */
#ifdef ANOTHER_RTC_TESTING
extern AR_ATOMIC int another_rtc_test_alloc_fail;
extern AR_ATOMIC unsigned another_rtc_test_faults;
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
#define FAULT(f) ((another_rtc_test_faults & (f)) != 0)
#else
#define FAULT(f) 0
#endif

/* another_rtc_open's checks before it allocates: *out NULL, then
 * ANOTHER_RTC_E_INVALID (no config, out or on_event; a flag another_rtc.h
 * does not define), ANOTHER_RTC_E_VERSION (another major, a later minor),
 * or ANOTHER_RTC_OK. */
int ar_open_check(const another_rtc_config *config, another_rtc_backend **out);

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
    int              thread_on;   /* ANOTHER_RTC_FLAG_EVENT_THREAD */
    pthread_mutex_t  deliver;     /* held while the callback runs */
    AR_ATOMIC int    polling, dispatching;
    pthread_t        dispatcher;
    arq_dispatch_fn  dispatch;
    void            *owner;
} arq;

/* The backend's queue: each implementation's. */
arq *ar_queue(another_rtc_backend *b);

/* Set the queue up for `owner`: its poll descriptor, or with event_thread
 * its thread, which may dispatch at once. ANOTHER_RTC_E_FAILURE (nothing
 * left to undo) or ANOTHER_RTC_OK. */
int arq_init(arq *q, int event_thread, arq_dispatch_fn dispatch, void *owner);
/* another_rtc_close's first step: ANOTHER_RTC_E_STATE from the callback or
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

/* Around each callback: another_rtc_close_peer from another thread waits
 * on `deliver`, and arq_on_dispatcher tells the callback's own thread. */
void arq_deliver_begin(arq *q);
void arq_deliver_end(arq *q);
int  arq_on_dispatcher(arq *q);

#ifdef __cplusplus
}
#endif

#endif /* ANOTHER_RTC_COMMON_H */
