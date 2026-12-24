/* common.c -- the backend-neutral part of tacky_media.h, linked by both
 * implementations (common.h says what and why): the names, the config
 * check, and the event queue with its poll descriptor and event thread. */

#define _GNU_SOURCE
#include "common.h"

#include <ctype.h>
#include <errno.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#define strncasecmp _strnicmp
#else
#include <strings.h>
#include <fcntl.h>
#include <unistd.h>
#endif

#ifdef TACKY_MEDIA_TESTING
TACKY_MEDIA_API _Atomic int tacky_media_test_alloc_fail;
TACKY_MEDIA_API _Atomic unsigned tacky_media_test_faults;
#endif

/* ------------------------------------------------------------------ */
/* Names                                                                */
/* ------------------------------------------------------------------ */

#define NAME(arr, v) (((unsigned)(v) < sizeof(arr) / sizeof(arr[0])) ? arr[(unsigned)(v)] : NULL)

uint32_t tacky_media_abi_version(void) { return TACKY_MEDIA_ABI_VERSION; }

const char *tacky_media_strerror(int status)
{
    static const char *const s[] = {
        "ok", "invalid argument", "closed", "not supported by this backend",
        "out of memory", "already exists", "not now", "ABI version mismatch",
        "the engine refused"
    };
    return (status <= 0 && -status < (int)(sizeof(s) / sizeof(s[0]))) ? s[-status] : "unknown status";
}

const char *tacky_media_media_kind_name(tacky_media_media_kind k)
{
    static const char *const n[] = { NULL, "audio", "video" };
    return NAME(n, k);
}
const char *tacky_media_direction_name(tacky_media_direction d)
{
    static const char *const n[] = { "sendrecv", "sendonly", "recvonly", "inactive" };
    return NAME(n, d);
}
const char *tacky_media_device_kind_name(tacky_media_device_kind k)
{
    static const char *const n[] = { NULL, "capture", "playback", "camera" };
    return NAME(n, k);
}
const char *tacky_media_connection_state_name(tacky_media_connection_state s)
{
    static const char *const n[] = { "new", "connecting", "connected", "disconnected", "failed", "closed" };
    return NAME(n, s);
}
const char *tacky_media_gathering_state_name(tacky_media_gathering_state s)
{
    static const char *const n[] = { "new", "inprogress", "complete" };
    return NAME(n, s);
}
const char *tacky_media_signaling_state_name(tacky_media_signaling_state s)
{
    static const char *const n[] = { "stable", "have-local-offer", "have-remote-offer",
                                     "have-local-pranswer", "have-remote-pranswer" };
    return NAME(n, s);
}
const char *tacky_media_video_direction_name(tacky_media_video_direction d)
{
    static const char *const n[] = { NULL, "incoming", "preview" };
    return NAME(n, d);
}
const char *tacky_media_channel_kind_name(tacky_media_channel_kind k)
{
    static const char *const n[] = { NULL, "stream", "host" };
    return NAME(n, k);
}
const char *tacky_media_data_state_name(tacky_media_data_state s)
{
    static const char *const n[] = { NULL, "open", "closed" };
    return NAME(n, s);
}
const char *tacky_media_event_type_name(tacky_media_event_type t)
{
    static const char *const n[] = { NULL, "localDescription", "iceCandidate", "gatheringState",
        "connectionState", "track", "videoChannel", "deviceFallback", "error",
        "dataChannel", "dataMessage", "dataLow", "deviceLost" };
    return NAME(n, t);
}
const char *tacky_media_capability_name(tacky_media_cap flag)
{
    static const char *const n[TACKY_MEDIA_CAP_COUNT] = { "audioDevices", "audioVolume", "cameras",
        "videoDevice", "videoChannel", "autoAnswer", "sdpSanitize", "trickleIce",
        "sharedCapture", "dataChannel", "audioCalls", "videoCalls", "iceRestart", "preview",
        "dataBackpressure", "renegotiate", "screenCapture", "multiReceive", "recvonlyOffer",
        "sendonly", "frameTransform", "simulcast", "certificate", "screenTrack" };
    unsigned f = (unsigned)flag;
    if (f == 0 || (f & (f - 1)) != 0) return NULL;
    for (int i = 0; i < TACKY_MEDIA_CAP_COUNT; i++)
        if (f == 1u << i) return n[i];
    return NULL;
}

void tacky_media_free(void *p) { free(p); }

int ar_open_check(const tacky_media_config *config, tacky_media_backend **out)
{
    if (out) *out = NULL;
    if (!config || !out || !config->on_event) return TACKY_MEDIA_E_INVALID;
    if ((config->abi >> 16) != TACKY_MEDIA_ABI_MAJOR || (config->abi & 0xffffu) > TACKY_MEDIA_ABI_MINOR)
        return TACKY_MEDIA_E_VERSION;
    if (config->flags & ~(TACKY_MEDIA_FLAG_EVENT_THREAD | TACKY_MEDIA_FLAG_SANITIZE_SDP)) return TACKY_MEDIA_E_INVALID;
    /* As tacky_media_set_log_level takes it; without a sink it is not read. */
    if (config->on_log && ((int)config->log_level < TACKY_MEDIA_LOG_NONE || config->log_level > TACKY_MEDIA_LOG_VERBOSE))
        return TACKY_MEDIA_E_INVALID;
    return TACKY_MEDIA_OK;
}

/* ------------------------------------------------------------------ */
/* Redaction                                                            */
/* ------------------------------------------------------------------ */

/* The keys whose value is a secret, and those (an ICE ufrag) that are one
 * only beside a password: with the pwd, the ufrag is the credential. */
static const char *const R_PWD[] = {
    "ice-pwd", "ice_pwd", "icepwd", "pwd", "passwd", "password", "credential", NULL
};
static const char *const R_UFRAG[] = {
    "ice-ufrag", "ice_ufrag", "iceufrag", "ufrag", "usernamefragment", NULL
};

static int r_word(char c) { return isalnum((unsigned char)c) || c == '_' || c == '-'; }
static int r_end(char c) { return !c || isspace((unsigned char)c) || strchr("\"',;}])<>&", c); }

/* At s[i], one of `keys` (any case, a whole word) with its separator (":",
 * "=", JSON's '":"'): the length up to its value, 0 when there is none. */
static size_t r_key(const char *s, size_t i, const char *const *keys)
{
    if (i > 0 && r_word(s[i - 1])) return 0;
    for (; *keys; keys++) {
        size_t j = i + strlen(*keys);
        if (strncasecmp(s + i, *keys, j - i) != 0 || r_word(s[j])) continue;
        if (s[j] == '"' || s[j] == '\'') j++;
        while (s[j] == ' ' || s[j] == '\t') j++;
        if (s[j] != ':' && s[j] != '=') continue;
        j++;
        while (s[j] == ' ' || s[j] == '\t') j++;
        if (s[j] == '"' || s[j] == '\'') j++;
        if (!r_end(s[j])) return j - i;
    }
    return 0;
}

/* At s[i], a STUN or TURN URL with credentials (turn:user:pass@host,
 * turns://user:pass@host): the length of the scheme, and in *at where its
 * last '@' is; 0 when it is not one. */
static size_t r_url(const char *s, size_t i, size_t *at)
{
    static const char *const schemes[] = { "turns:", "turn:", "stuns:", "stun:", NULL };
    if (i > 0 && isalnum((unsigned char)s[i - 1])) return 0;
    for (const char *const *k = schemes; *k; k++) {
        size_t j = i + strlen(*k);
        if (strncasecmp(s + i, *k, j - i) != 0) continue;
        if (s[j] == '/' && s[j + 1] == '/') j += 2;
        size_t last = 0;
        for (size_t e = j; !r_end(s[e]); e++)
            if (s[e] == '@') last = e;
        if (last <= j) return 0;
        *at = last;
        return j - i;
    }
    return 0;
}

/* At s[i], libwebrtc's candidate as it logs one (Candidate::ToString:
 * Cand[<transport>:<foundation>:...:<ufrag>:<pwd>:<network id>:<cost>:
 * <generation>], its addresses perhaps IPv6 in brackets): where its ufrag
 * starts (*u), its pwd (*p) and what follows the pwd (*rest), counted from
 * the closing bracket; 0 when it is not one. */
static int r_cand(const char *s, size_t i, size_t *u, size_t *p, size_t *rest)
{
    if (strncmp(s + i, "Cand[", 5) != 0) return 0;
    size_t close = 0, colon[5];
    int k = 0;
    for (size_t e = i + 5; s[e] && !isspace((unsigned char)s[e]); e++)
        if (s[e] == ']') close = e;
    for (size_t j = close; j > i + 5 && k < 5; j--)
        if (s[j - 1] == ':') colon[k++] = j - 1;
    if (!close || k < 5) return 0;
    *u = colon[4] + 1;
    *p = colon[3] + 1;
    *rest = colon[2];
    return 1;
}

size_t ar_redact(const char *in, char *out, size_t cap)
{
    static const char mark[] = "***";
    size_t n = 0, i = 0, k, at, u, p, rest;
    int paired = 0;
    for (size_t p = 0; in[p] && !paired; p++) paired = r_key(in, p, R_PWD) != 0;
#define PUT(c) do { if (n + 1 < cap) out[n] = (c); n++; } while (0)
    while (in[i]) {
        if (r_cand(in, i, &u, &p, &rest)) {
            for (; i < u; i++) PUT(in[i]);
            for (const char *m = mark; *m; m++) PUT(*m);
            PUT(':');
            for (const char *m = mark; *m; m++) PUT(*m);
            i = rest;
        } else if ((k = r_key(in, i, R_PWD)) || (paired && (k = r_key(in, i, R_UFRAG)))) {
            for (size_t e = i + k; i < e; i++) PUT(in[i]);
            for (const char *m = mark; *m; m++) PUT(*m);
            while (!r_end(in[i])) i++;
        } else if ((k = r_url(in, i, &at))) {
            for (size_t e = i + k; i < e; i++) PUT(in[i]);
            for (const char *m = mark; *m; m++) PUT(*m);
            i = at;
        } else {
            PUT(in[i]);
            i++;
        }
    }
#undef PUT
    if (cap) out[n < cap ? n : cap - 1] = 0;
    return n;
}

/* ------------------------------------------------------------------ */
/* The queue                                                            */
/* ------------------------------------------------------------------ */

static void wake_fd(arq *q)
{
#ifndef _WIN32
    if (q->pipe_w >= 0) {
        char c = 1;
        ssize_t r = write(q->pipe_w, &c, 1);
        (void)r;   /* full: it is readable already */
    }
#else
    (void)q;
#endif
}

static void drain_fd(arq *q)
{
#ifndef _WIN32
    char buf[64];
    if (q->pipe_r >= 0)
        while (read(q->pipe_r, buf, sizeof(buf)) > 0) {}
#else
    (void)q;
#endif
}

void arq_push(arq *q, arq_node *n)
{
    pthread_mutex_lock(&q->lock);
    n->seq = ++q->seq;
    n->next = NULL;
    if (q->tail) q->tail->next = n; else q->head = n;
    q->tail = n;
    if (n == q->head) wake_fd(q);
    pthread_cond_signal(&q->cond);
    pthread_mutex_unlock(&q->lock);
}

uint64_t arq_mark(arq *q)
{
    pthread_mutex_lock(&q->lock);
    uint64_t s = q->seq;
    pthread_mutex_unlock(&q->lock);
    return s;
}

void arq_insert(arq *q, uint64_t mark, arq_node *list)
{
    if (!list) return;
    arq_node *last = list;
    while (last->next) last = last->next;
    pthread_mutex_lock(&q->lock);
    arq_node **at = &q->head;
    arq_node *prev = NULL;
    while (*at && (*at)->seq <= mark) { prev = *at; at = &(*at)->next; }
    for (arq_node *i = list; i; i = i->next) i->seq = mark;
    last->next = *at;
    if (!*at) q->tail = last;
    *at = list;
    if (!prev) wake_fd(q);
    pthread_cond_signal(&q->cond);
    pthread_mutex_unlock(&q->lock);
}

void tm_cond_init_monotonic(pthread_cond_t *c)
{
    pthread_condattr_t ca;
    pthread_condattr_init(&ca);
#ifndef __APPLE__
    pthread_condattr_setclock(&ca, CLOCK_MONOTONIC);
#endif
    pthread_cond_init(c, &ca);
    pthread_condattr_destroy(&ca);
}

int tm_cond_wait_until(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *dl)
{
#ifdef __APPLE__
    /* macOS has no pthread_condattr_setclock: its relative wait takes the
     * time left, measured on the same monotonic clock. */
    struct timespec now, left;
    clock_gettime(CLOCK_MONOTONIC, &now);
    left.tv_sec = dl->tv_sec - now.tv_sec;
    left.tv_nsec = dl->tv_nsec - now.tv_nsec;
    if (left.tv_nsec < 0) { left.tv_sec--; left.tv_nsec += 1000000000L; }
    if (left.tv_sec < 0) return ETIMEDOUT;
    return pthread_cond_timedwait_relative_np(c, m, &left);
#else
    return pthread_cond_timedwait(c, m, dl);
#endif
}

/* Wait on the queue until `dl`, a CLOCK_MONOTONIC time. */
static int wait_until(arq *q, const struct timespec *dl) { return tm_cond_wait_until(&q->cond, &q->lock, dl); }

/* Take what is queued, waiting up to timeout_ms (< 0: for ever) for it. */
static arq_node *take(arq *q, int timeout_ms)
{
    pthread_mutex_lock(&q->lock);
    if (timeout_ms < 0) {
        while (!q->head && !q->wake && !q->stop) pthread_cond_wait(&q->cond, &q->lock);
    } else if (timeout_ms > 0) {
        struct timespec dl;
        clock_gettime(CLOCK_MONOTONIC, &dl);
        dl.tv_sec += timeout_ms / 1000;
        dl.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
        if (dl.tv_nsec >= 1000000000L) { dl.tv_sec++; dl.tv_nsec -= 1000000000L; }
        while (!q->head && !q->wake)
            if (wait_until(q, &dl) == ETIMEDOUT) break;
    }
    arq_node *list = q->head;
    q->head = q->tail = NULL;
    q->wake = 0;
    drain_fd(q);
    pthread_mutex_unlock(&q->lock);
    return list;
}

static void *event_thread(void *arg)
{
    arq *q = arg;
    for (;;) {
        q->dispatch(q->owner, take(q, -1));
        pthread_mutex_lock(&q->lock);
        int stop = q->stop;
        pthread_mutex_unlock(&q->lock);
        if (stop) return NULL;
    }
}

static void destroy_locks(arq *q)
{
    pthread_mutex_destroy(&q->lock);
    pthread_mutex_destroy(&q->deliver);
    pthread_cond_destroy(&q->cond);
}

int arq_init(arq *q, int event_thread_on, arq_dispatch_fn dispatch, void *owner)
{
    q->dispatch = dispatch;
    q->owner = owner;
    q->pipe_r = q->pipe_w = -1;
    pthread_mutex_init(&q->lock, NULL);
    pthread_mutex_init(&q->deliver, NULL);
    /* The poll timeout is a duration: the wall clock may jump. */
    tm_cond_init_monotonic(&q->cond);
#ifndef _WIN32
    if (!event_thread_on) {
        int fds[2];
        if (FAULT(F_PIPE) || pipe(fds) != 0) { destroy_locks(q); return TACKY_MEDIA_E_FAILURE; }
        for (int i = 0; i < 2; i++) {
            fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
            fcntl(fds[i], F_SETFD, FD_CLOEXEC);
        }
        q->pipe_r = fds[0];
        q->pipe_w = fds[1];
    }
#endif
    if (event_thread_on) {
        if (FAULT(F_THREAD) || pthread_create(&q->thread, NULL, event_thread, q) != 0) {
            destroy_locks(q);
            return TACKY_MEDIA_E_FAILURE;
        }
        q->thread_on = 1;
    }
    return TACKY_MEDIA_OK;
}

int arq_stop(arq *q)
{
    if (arq_on_dispatcher(q) || atomic_load(&q->polling)) return TACKY_MEDIA_E_STATE;
    if (q->thread_on) {
        pthread_mutex_lock(&q->lock);
        q->stop = 1;
        pthread_cond_signal(&q->cond);
        pthread_mutex_unlock(&q->lock);
        pthread_join(q->thread, NULL);
    }
    return TACKY_MEDIA_OK;
}

arq_node *arq_destroy(arq *q)
{
#ifndef _WIN32
    if (q->pipe_r >= 0) close(q->pipe_r);
    if (q->pipe_w >= 0) close(q->pipe_w);
#endif
    destroy_locks(q);
    return q->head;
}

void arq_deliver_begin(arq *q)
{
    pthread_mutex_lock(&q->deliver);
    q->dispatcher = pthread_self();
    atomic_store(&q->dispatching, 1);
}

void arq_deliver_end(arq *q)
{
    atomic_store(&q->dispatching, 0);
    pthread_mutex_unlock(&q->deliver);
}

int arq_on_dispatcher(arq *q)
{
    return atomic_load(&q->dispatching) && pthread_equal(q->dispatcher, pthread_self());
}

/* ------------------------------------------------------------------ */
/* Polling                                                              */
/* ------------------------------------------------------------------ */

int tacky_media_poll(tacky_media_backend *b, int timeout_ms)
{
    if (!b) return TACKY_MEDIA_E_INVALID;
    arq *q = ar_queue(b);
    if (q->thread_on || arq_on_dispatcher(q)) return TACKY_MEDIA_E_STATE;
    if (atomic_exchange(&q->polling, 1)) return TACKY_MEDIA_E_STATE;
    int n = q->dispatch(q->owner, take(q, timeout_ms));
    atomic_store(&q->polling, 0);
    return n;
}

int tacky_media_poll_fd(tacky_media_backend *b)
{
    return b ? ar_queue(b)->pipe_r : -1;
}

int tacky_media_wakeup(tacky_media_backend *b)
{
    if (!b) return TACKY_MEDIA_E_INVALID;
    arq *q = ar_queue(b);
    pthread_mutex_lock(&q->lock);
    q->wake = 1;
    wake_fd(q);
    pthread_cond_signal(&q->cond);
    pthread_mutex_unlock(&q->lock);
    return TACKY_MEDIA_OK;
}
