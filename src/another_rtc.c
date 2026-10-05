/* another_rtc.c -- another_rtc.h over libdatachannel's C API, rtc-ma and rtc-mv.
 *
 * The m-lines, payload types and SSRC announcements, the pre-added tracks for
 * a multi-line offer, the device fallback, the data-channel pacing and the
 * teardown order are those of the Tcl adapter this was ported from
 * (libtacky's media_another_rtc.tcl, which binds the same engines through
 * their Tcl extensions); what that adapter got from Tcl's event loop --
 * libdatachannel's callbacks arriving on one thread, `after idle` -- is the
 * queue below.
 *
 * Threads. libdatachannel calls back on its own threads. Those callbacks
 * only copy what they were given into an item and append it to the
 * backend's queue; they never take the backend's lock and never touch a pc.
 * They find the backend through the registry: the user pointer of every
 * libdatachannel pc and data channel of ours is a tag (a number, never a
 * pointer), looked up under the registry lock, and a pc's tag leaves the
 * registry before the pc is torn down, so a late callback finds nothing.
 * another_rtc_poll (or the event thread) takes the queue, turns each item into
 * its events under the backend's lock (the one step that reads and changes
 * the pc), and delivers them with no lock
 * held but the delivery lock, which another_rtc_close_peer from another thread
 * waits on, so no event of a pc is delivered after it returns.
 *
 * Lock order: deliver -> lock -> registry -> queue -> log. libdatachannel is
 * called with at most `deliver` and `lock` held, never the registry or the
 * queue lock, which its own threads take on the way in.
 *
 * Data-channel messages are the exception to "callbacks copy": they stay
 * in libdatachannel until the polling thread pulls them (dc_deliver_pulled),
 * one at a time as they are delivered. Copying them into the queue as they
 * came, as this did until audit M1, let a peer grow our memory by its wire
 * rate for as long as the host did not poll (a gigabyte per ten seconds on
 * a LAN): libdatachannel's queue stayed empty, so SCTP never closed its
 * window. Pulled, the channel is libdatachannel's pull mode -- no message
 * callback, rtcReceiveMessage -- and its receive queue (RECV_QUEUE_LIMIT,
 * 1024 messages) fills while the host is busy; then its SCTP thread waits,
 * usrsctp's receive buffer (1 MiB) fills and the window closes: the peer's
 * buffered amount grows and its own pacing holds it back. What waits for a
 * host that does not poll is bounded by those two, 16 MiB plus 1 MiB for
 * the 16 KiB chunks of ANOTHER_RTC_DATA_CHUNK, and nothing is dropped.
 * Switching to pull mode only past a cap, the other way to do it, would
 * have to clear the message callback from inside that callback, which
 * destroys libdatachannel's std::function while it runs. */

#define _GNU_SOURCE
#include "another_rtc.h"

#include <rtc/rtc.h>
#include "rtcma.h"
#include "rtcmv.h"

#include <ctype.h>
#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef _WIN32
#include <fcntl.h>
#include <unistd.h>
#endif

/* The m-line labels this backend builds its tracks with; they double as the
 * mid a caller sees on its own tracks. */
#define MID_AUDIO "audio"
#define MID_VIDEO "video"
/* Opus stereo at 48 kHz, rtc-ma's fixed pipeline; VP8 at 90 kHz, rtc-mv's
 * (no rtx: rtc-mv recovers loss with a keyframe request). */
#define AUDIO_PT       111
#define AUDIO_CHANNELS 2
#define VIDEO_PT       96
#define VIDEO_CLOCK    90000

/* ------------------------------------------------------------------ */
/* Test seams (ANOTHER_RTC_TESTING, the test build only)                      */
/* ------------------------------------------------------------------ */

#ifdef ANOTHER_RTC_TESTING
/* another_rtc_test_alloc_fail = n > 0: the n-th allocation from now fails.
 * another_rtc_test_faults: ANOTHER_RTC_TEST_F_* bits, each call it names fails. */
ANOTHER_RTC_API _Atomic int another_rtc_test_alloc_fail;
ANOTHER_RTC_API _Atomic unsigned another_rtc_test_faults;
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
#define FAULT(f) ((atomic_load(&another_rtc_test_faults) & (f)) != 0)
static void *xmalloc(size_t n)
{
    int k = atomic_load(&another_rtc_test_alloc_fail);
    if (k > 0 && atomic_fetch_sub(&another_rtc_test_alloc_fail, 1) == 1) return NULL;
    return malloc(n);
}
#else
#define FAULT(f) 0
#define xmalloc malloc
#endif

static void *xcalloc(size_t n)
{
    void *p = xmalloc(n);
    if (p) memset(p, 0, n);
    return p;
}

static char *xstrdup(const char *s)
{
    size_t n = strlen(s ? s : "") + 1;
    char *d = xmalloc(n);
    if (d) memcpy(d, s ? s : "", n);
    return d;
}

static int empty(const char *s) { return !s || !*s; }

/* ------------------------------------------------------------------ */
/* Names                                                                */
/* ------------------------------------------------------------------ */

#define NAME(arr, v) (((unsigned)(v) < sizeof(arr) / sizeof(arr[0])) ? arr[(unsigned)(v)] : NULL)

uint32_t another_rtc_abi_version(void) { return ANOTHER_RTC_ABI_VERSION; }

const char *another_rtc_strerror(int status)
{
    static const char *const s[] = {
        "ok", "invalid argument", "closed", "not supported by this backend",
        "out of memory", "already exists", "not now", "ABI version mismatch",
        "the engine refused"
    };
    return (status <= 0 && -status < (int)(sizeof(s) / sizeof(s[0]))) ? s[-status] : "unknown status";
}

const char *another_rtc_media_kind_name(another_rtc_media_kind k)
{
    static const char *const n[] = { NULL, "audio", "video" };
    return NAME(n, k);
}
const char *another_rtc_direction_name(another_rtc_direction d)
{
    static const char *const n[] = { "sendrecv", "sendonly", "recvonly", "inactive" };
    return NAME(n, d);
}
const char *another_rtc_device_kind_name(another_rtc_device_kind k)
{
    static const char *const n[] = { NULL, "capture", "playback", "camera" };
    return NAME(n, k);
}
const char *another_rtc_connection_state_name(another_rtc_connection_state s)
{
    static const char *const n[] = { "new", "connecting", "connected", "disconnected", "failed", "closed" };
    return NAME(n, s);
}
const char *another_rtc_gathering_state_name(another_rtc_gathering_state s)
{
    static const char *const n[] = { "new", "inprogress", "complete" };
    return NAME(n, s);
}
const char *another_rtc_signaling_state_name(another_rtc_signaling_state s)
{
    static const char *const n[] = { "stable", "have-local-offer", "have-remote-offer",
                                     "have-local-pranswer", "have-remote-pranswer" };
    return NAME(n, s);
}
const char *another_rtc_video_direction_name(another_rtc_video_direction d)
{
    static const char *const n[] = { NULL, "incoming", "preview" };
    return NAME(n, d);
}
const char *another_rtc_channel_kind_name(another_rtc_channel_kind k)
{
    static const char *const n[] = { NULL, "stream", "host" };
    return NAME(n, k);
}
const char *another_rtc_data_state_name(another_rtc_data_state s)
{
    static const char *const n[] = { NULL, "open", "closed" };
    return NAME(n, s);
}
const char *another_rtc_event_type_name(another_rtc_event_type t)
{
    static const char *const n[] = { NULL, "localDescription", "iceCandidate", "gatheringState",
        "connectionState", "track", "videoChannel", "deviceFallback", "error",
        "dataChannel", "dataMessage", "dataLow", "deviceLost" };
    return NAME(n, t);
}
const char *another_rtc_capability_name(another_rtc_cap flag)
{
    static const char *const n[ANOTHER_RTC_CAP_COUNT] = { "audioDevices", "audioVolume", "cameras",
        "videoDevice", "videoChannel", "autoAnswer", "sdpSanitize", "trickleIce",
        "sharedCapture", "dataChannel", "audioCalls", "videoCalls", "iceRestart", "preview" };
    unsigned f = (unsigned)flag;
    if (f == 0 || (f & (f - 1)) != 0) return NULL;
    for (int i = 0; i < ANOTHER_RTC_CAP_COUNT; i++)
        if (f == 1u << i) return n[i];
    return NULL;
}

/* ------------------------------------------------------------------ */
/* Logging (process-wide, as the engines' loggers are)                  */
/* ------------------------------------------------------------------ */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static another_rtc_log_fn    g_log_fn;
static void           *g_log_user;
static another_rtc_backend  *g_log_owner;
static int             g_log_level;
static int             g_ldc_logger;   /* libdatachannel's logger is ours */
/* The last error libdatachannel logged on this thread: its C API returns a
 * bare code, and says why only in the log. */
static _Thread_local char t_ldc_error[256];

static void log_line(int level, const char *prefix, const char *msg)
{
    pthread_mutex_lock(&g_log_lock);
    if (g_log_fn && level > 0 && level <= g_log_level) {
        char buf[1024];
        snprintf(buf, sizeof(buf), "%s%s", prefix, msg);
        g_log_fn(g_log_user, (another_rtc_log_level)level, buf);
    }
    pthread_mutex_unlock(&g_log_lock);
}

static void flog(int level, const char *fmt, ...)
{
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    log_line(level, "another-rtc: ", buf);
}

static void RTC_API ldc_log(rtcLogLevel level, const char *message)
{
    if (level <= RTC_LOG_ERROR) {
        /* plog's "function@line: text": the text is the reason. */
        const char *m = strstr(message, ": ");
        snprintf(t_ldc_error, sizeof(t_ldc_error), "%s", m ? m + 2 : message);
    }
    log_line((int)level, "rtc: ", message);
}
static void ma_log(rtcmaLogLevel level, const char *message) { log_line((int)level, "", message); }
static void mv_log(rtcmvLogLevel level, const char *message) { log_line((int)level, "", message); }

/* Call before a libdatachannel call whose failure is reported. */
static void ldc_clear(void) { t_ldc_error[0] = 0; }
static const char *ldc_reason(int rc)
{
    return t_ldc_error[0] ? t_ldc_error
         : rc == RTC_ERR_INVALID ? "invalid argument"
         : rc == RTC_ERR_NOT_AVAIL ? "not available" : "libdatachannel failure";
}

/* libdatachannel's level is the caller's, but never below error: its
 * errors are the reasons of our error events. rtc-ma and rtc-mv log only
 * to a sink. Called without g_log_lock: an engine may log as it is set. */
static void apply_log_level(int level, int sink)
{
    int ldc = level < ANOTHER_RTC_LOG_ERROR ? ANOTHER_RTC_LOG_ERROR : level;
    rtcInitLogger((rtcLogLevel)ldc, ldc_log);
    rtcmaInitLogger((rtcmaLogLevel)(sink ? level : 0), sink ? ma_log : NULL);
    rtcmvInitLogger((rtcmvLogLevel)(sink ? level : 0), sink ? mv_log : NULL);
}

/* ------------------------------------------------------------------ */
/* Structures                                                           */
/* ------------------------------------------------------------------ */

typedef struct item item;

typedef struct {
    char *name;   /* the caller's, or a peer's track's libdatachannel id */
    int   tr;
} track_ent;

struct another_rtc_pc {
    another_rtc_pc      *next;      /* every pc of the backend, live or closed */
    another_rtc_backend *b;
    char          *id;
    void          *user;
    uintptr_t      tag;
    int            pc;        /* libdatachannel's id */
    _Atomic int    closed;
    int            data;
    another_rtc_role     role;
    int            no_video;
    track_ent     *tracks;
    size_t         ntracks, captracks;
    /* audio: rtc-ma puts both ends on one track */
    int            audio;
    int            audio_tr;
    RtcmaCapturer *cap;
    RtcmaPlayer   *play;
    char          *cap_id, *play_id;  /* the device each side has open, "" the default */
    float          vol_cap, vol_play;
    /* video */
    RtcmvSender   *vsend;
    char          *vdev;      /* the camera the sender has open, "" the default */
    RtcmvReceiver *vrecv;
    /* the data channel */
    int            dc;
    char          *dc_label;
    int            dc_open_said;
    int            low_pending;
    int64_t        dmsg_tx, dbytes_tx, dmsg_rx, dbytes_rx;
    /* what the events said */
    another_rtc_connection_state cs;
    another_rtc_gathering_state  gs;
    another_rtc_signaling_state  ss;
};

struct another_rtc_backend {
    another_rtc_config    cfg;
    char           *frame_dir;     /* "" for the default */
    pthread_mutex_t lock;          /* ops and items -> events */
    pthread_mutex_t deliver;       /* held while the callback runs */
    pthread_mutex_t qlock;
    pthread_cond_t  qcond;
    item           *qhead, *qtail;
    uint64_t        qseq;
    int             wake;
    int             pipe_r, pipe_w;
    pthread_t       thread;
    int             thread_on;
    int             stop;
    _Atomic int     polling;
    _Atomic int     dispatching;
    pthread_t       dispatcher;
    another_rtc_pc       *pcs;
    size_t          live;
    uint64_t        rng;
};

/* ------------------------------------------------------------------ */
/* Items and the queue                                                  */
/* ------------------------------------------------------------------ */

enum {
    IT_EVENT = 0,        /* built by an op: ev[0] is ready */
    IT_LOCAL_DESC, IT_CANDIDATE, IT_GATHERING, IT_STATE, IT_SIGNALING, IT_TRACK,
    IT_DATA_CHANNEL, IT_DC_OPEN, IT_DC_CLOSED, IT_DC_ERROR, IT_DC_AVAILABLE, IT_DC_LOW,
    IT_MAYBE_LOW,        /* `after idle`: is the buffer still low? */
    IT_AUDIO_STOPPED     /* rtc-ma: a side's device stopped by itself (ival: the kind) */
};

#define ITEM_STRS 8

struct item {
    item       *next;
    uint64_t    seq;
    int         kind;
    another_rtc_pc   *pc;
    int         id;      /* the track or data channel it is about */
    int         ival;    /* a state */
    char       *s1, *s2;
    uint8_t    *bytes;
    size_t      size;
    another_rtc_event ev[2];
    int         nev;
    char       *str[ITEM_STRS];
    int         nstr;
    int         oom;
};

static void item_free(item *it)
{
    if (!it) return;
    free(it->s1);
    free(it->s2);
    free(it->bytes);
    for (int i = 0; i < it->nstr; i++) free(it->str[i]);
    free(it);
}

/* A string the item's events point to. */
static const char *item_str(item *it, const char *s)
{
    if (!s) return NULL;
    char *d = it->nstr < ITEM_STRS ? xstrdup(s) : NULL;
    if (!d) { it->oom = 1; return ""; }
    it->str[it->nstr++] = d;
    return d;
}

static void wake_fd(another_rtc_backend *b)
{
#ifndef _WIN32
    if (b->pipe_w >= 0) {
        char c = 1;
        ssize_t r = write(b->pipe_w, &c, 1);
        (void)r;   /* full: it is readable already */
    }
#else
    (void)b;
#endif
}

static void drain_fd(another_rtc_backend *b)
{
#ifndef _WIN32
    char buf[64];
    if (b->pipe_r >= 0)
        while (read(b->pipe_r, buf, sizeof(buf)) > 0) {}
#else
    (void)b;
#endif
}

static void q_push(another_rtc_backend *b, item *it)
{
    pthread_mutex_lock(&b->qlock);
    it->seq = ++b->qseq;
    it->next = NULL;
    if (b->qtail) b->qtail->next = it; else b->qhead = it;
    b->qtail = it;
    if (it == b->qhead) wake_fd(b);
    pthread_cond_signal(&b->qcond);
    pthread_mutex_unlock(&b->qlock);
}

static uint64_t q_mark(another_rtc_backend *b)
{
    pthread_mutex_lock(&b->qlock);
    uint64_t s = b->qseq;
    pthread_mutex_unlock(&b->qlock);
    return s;
}

/* Put `list` before the first queued item newer than `mark`: the events an
 * op makes after a libdatachannel call go before what that call queued (a
 * synchronous report comes before the asynchronous ones it caused). */
static void q_insert(another_rtc_backend *b, uint64_t mark, item *list)
{
    if (!list) return;
    item *last = list;
    while (last->next) last = last->next;
    pthread_mutex_lock(&b->qlock);
    item **at = &b->qhead;
    item *prev = NULL;
    while (*at && (*at)->seq <= mark) { prev = *at; at = &(*at)->next; }
    for (item *i = list; i; i = i->next) i->seq = mark;
    last->next = *at;
    if (!*at) b->qtail = last;
    *at = list;
    if (!prev) wake_fd(b);
    pthread_cond_signal(&b->qcond);
    pthread_mutex_unlock(&b->qlock);
}

/* ------------------------------------------------------------------ */
/* The registry: libdatachannel's user pointers -> pcs                  */
/* ------------------------------------------------------------------ */

typedef struct { uintptr_t tag; another_rtc_pc *pc; } reg_ent;
static pthread_mutex_t g_reg_lock = PTHREAD_MUTEX_INITIALIZER;
static reg_ent  *g_reg;
static size_t    g_reg_n, g_reg_cap;
static uintptr_t g_reg_next = 1;

static int reg_add(another_rtc_pc *pc)
{
    int rc = 0;
    pthread_mutex_lock(&g_reg_lock);
    if (g_reg_n == g_reg_cap) {
        size_t cap = g_reg_cap ? g_reg_cap * 2 : 16;
        reg_ent *n = xmalloc(cap * sizeof(*n));
        if (!n) { rc = -1; goto out; }
        if (g_reg_n) memcpy(n, g_reg, g_reg_n * sizeof(*n));
        free(g_reg);
        g_reg = n;
        g_reg_cap = cap;
    }
    pc->tag = g_reg_next++;
    g_reg[g_reg_n].tag = pc->tag;
    g_reg[g_reg_n].pc = pc;
    g_reg_n++;
out:
    pthread_mutex_unlock(&g_reg_lock);
    return rc;
}

static void reg_del(uintptr_t tag)
{
    pthread_mutex_lock(&g_reg_lock);
    for (size_t i = 0; i < g_reg_n; i++)
        if (g_reg[i].tag == tag) { g_reg[i] = g_reg[--g_reg_n]; break; }
    pthread_mutex_unlock(&g_reg_lock);
}

/* From libdatachannel's and rtc-ma's threads: one item for the pc tagged
 * `ptr`, if it is still registered. */
static void raw_push(void *ptr, int kind, int id, int ival, const char *s1, const char *s2)
{
    item *it = xcalloc(sizeof(*it));
    if (!it) return;
    it->kind = kind;
    it->id = id;
    it->ival = ival;
    if ((s1 && !(it->s1 = xstrdup(s1))) || (s2 && !(it->s2 = xstrdup(s2)))) goto drop;
    pthread_mutex_lock(&g_reg_lock);
    for (size_t i = 0; i < g_reg_n; i++) {
        if (g_reg[i].tag == (uintptr_t)ptr) {
            it->pc = g_reg[i].pc;
            q_push(it->pc->b, it);
            it = NULL;
            break;
        }
    }
    pthread_mutex_unlock(&g_reg_lock);
drop:
    item_free(it);
}

static void RTC_API cb_local_description(int pc, const char *sdp, const char *type, void *ptr)
{ (void)pc; raw_push(ptr, IT_LOCAL_DESC, -1, 0, sdp, type); }
static void RTC_API cb_local_candidate(int pc, const char *cand, const char *mid, void *ptr)
{ (void)pc; raw_push(ptr, IT_CANDIDATE, -1, 0, cand, mid); }
static void RTC_API cb_state(int pc, rtcState state, void *ptr)
{ (void)pc; raw_push(ptr, IT_STATE, -1, (int)state, NULL, NULL); }
static void RTC_API cb_gathering(int pc, rtcGatheringState state, void *ptr)
{ (void)pc; raw_push(ptr, IT_GATHERING, -1, (int)state, NULL, NULL); }
static void RTC_API cb_signaling(int pc, rtcSignalingState state, void *ptr)
{ (void)pc; raw_push(ptr, IT_SIGNALING, -1, (int)state, NULL, NULL); }
static void RTC_API cb_track(int pc, int tr, void *ptr)
{ (void)pc; raw_push(ptr, IT_TRACK, tr, 0, NULL, NULL); }
static void RTC_API cb_dc_open(int dc, void *ptr)
{ raw_push(ptr, IT_DC_OPEN, dc, 0, NULL, NULL); }
static void RTC_API cb_dc_closed(int dc, void *ptr)
{ raw_push(ptr, IT_DC_CLOSED, dc, 0, NULL, NULL); }
static void RTC_API cb_dc_error(int dc, const char *err, void *ptr)
{ raw_push(ptr, IT_DC_ERROR, dc, 0, err, NULL); }
/* The channel's receive queue went from empty to one message (pull mode). */
static void RTC_API cb_dc_available(int dc, void *ptr)
{ raw_push(ptr, IT_DC_AVAILABLE, dc, 0, NULL, NULL); }
static void RTC_API cb_dc_low(int dc, void *ptr)
{ raw_push(ptr, IT_DC_LOW, dc, 0, NULL, NULL); }

/* A channel's callbacks, its user pointer the pc's tag. Set here on our
 * own channel and in cb_data_channel on the peer's, at once: what arrives
 * on it before then waits in libdatachannel. */
static void dc_wire(int dc, uintptr_t tag)
{
    rtcSetUserPointer(dc, (void *)tag);
    rtcSetOpenCallback(dc, cb_dc_open);
    rtcSetClosedCallback(dc, cb_dc_closed);
    rtcSetErrorCallback(dc, cb_dc_error);
    rtcSetAvailableCallback(dc, cb_dc_available);   /* no message callback: pull mode */
    rtcSetBufferedAmountLowThreshold(dc, ANOTHER_RTC_DATA_LOW);
    rtcSetBufferedAmountLowCallback(dc, cb_dc_low);
}

static void dc_unwire(int dc)
{
    rtcSetOpenCallback(dc, NULL);
    rtcSetClosedCallback(dc, NULL);
    rtcSetErrorCallback(dc, NULL);
    rtcSetAvailableCallback(dc, NULL);
    rtcSetBufferedAmountLowCallback(dc, NULL);
}

/* Throw away what the channel's receive queue holds. Its SCTP thread may
 * be waiting for room in a full queue; once the channel is closed, the
 * message it brings is the last (libdatachannel ignores what comes to a
 * closed channel), so after this nothing waits on it and the pc can be
 * deleted. */
static void dc_discard(int dc)
{
    int size = 0;
    while (rtcReceiveMessage(dc, NULL, &size) == RTC_ERR_SUCCESS) {
        int n = size < 0 ? -size : size;
        char *buf = malloc(n ? (size_t)n : 1);
        if (!buf) break;
        int got = n ? n : 1;
        int rc = rtcReceiveMessage(dc, buf, &got);
        free(buf);
        if (rc != RTC_ERR_SUCCESS) break;
        size = 0;
    }
}

/* A channel of ours gone for good: callbacks first, then the channel. */
static void dc_destroy(int dc)
{
    dc_unwire(dc);
    rtcClose(dc);
    dc_discard(dc);
    rtcDelete(dc);
}

static void RTC_API cb_data_channel(int pc, int dc, void *ptr)
{
    (void)pc;
    dc_wire(dc, (uintptr_t)ptr);
    raw_push(ptr, IT_DATA_CHANNEL, dc, 0, NULL, NULL);
}

#ifdef ANOTHER_RTC_TESTING
/* What libdatachannel does when the pc's channel fails, which a test cannot
 * make it do. */
ANOTHER_RTC_API void another_rtc_test_dc_error(another_rtc_pc *pc, const char *reason)
{
    cb_dc_error(pc->dc, reason, (void *)pc->tag);
}

/* The bytes of data messages in the backend's queue (none since M1: they
 * wait in libdatachannel), and what libdatachannel holds for the pc's
 * channel (-1: no channel). */
ANOTHER_RTC_API size_t another_rtc_test_queued_bytes(another_rtc_backend *b)
{
    size_t n = 0;
    pthread_mutex_lock(&b->qlock);
    for (item *it = b->qhead; it; it = it->next) n += it->size;
    pthread_mutex_unlock(&b->qlock);
    return n;
}

ANOTHER_RTC_API long another_rtc_test_dc_pending(another_rtc_pc *pc)
{
    pthread_mutex_lock(&pc->b->lock);
    long n = pc->dc >= 0 ? (long)rtcGetAvailableAmount(pc->dc) : -1;
    pthread_mutex_unlock(&pc->b->lock);
    return n;
}

/* A pc's rtc-ma capturer (CAPTURE) or player (PLAYBACK), for rtc-ma's
 * seams; NULL when that side is not open. */
ANOTHER_RTC_API void *another_rtc_test_audio_side(another_rtc_pc *pc, another_rtc_device_kind kind)
{
    pthread_mutex_lock(&pc->b->lock);
    void *h = kind == ANOTHER_RTC_DEVICE_CAPTURE ? (void *)pc->cap : (void *)pc->play;
    pthread_mutex_unlock(&pc->b->lock);
    return h;
}
#endif

/* ------------------------------------------------------------------ */
/* Events made by the ops                                               */
/* ------------------------------------------------------------------ */

static item *ev_new(another_rtc_pc *pc, another_rtc_event_type type)
{
    item *it = xcalloc(sizeof(*it));
    if (!it) return NULL;
    it->kind = IT_EVENT;
    it->pc = pc;
    it->nev = 1;
    it->ev[0].type = type;
    return it;
}

/* Queue it, or with `list` keep it for q_insert. One that could not be
 * made whole is dropped and said in the log. */
static void ev_queue(item *it, item **list)
{
    if (!it) { flog(ANOTHER_RTC_LOG_ERROR, "out of memory: an event is lost"); return; }
    if (it->oom) {
        flog(ANOTHER_RTC_LOG_ERROR, "out of memory: a %s event of %s is lost",
             another_rtc_event_type_name(it->ev[0].type), it->pc->id);
        item_free(it);
        return;
    }
    if (list) {
        it->next = NULL;
        while (*list) list = &(*list)->next;
        *list = it;
    } else {
        q_push(it->pc->b, it);
    }
}

static void emit_error(another_rtc_pc *pc, const char *op, const char *reason, int fatal,
                       another_rtc_device_kind kind, const char *sdp_type)
{
    item *it = ev_new(pc, ANOTHER_RTC_EV_ERROR);
    if (it) {
        it->ev[0].u.error.op = item_str(it, op);
        it->ev[0].u.error.reason = item_str(it, reason);
        it->ev[0].u.error.fatal = fatal;
        it->ev[0].u.error.kind = kind;
        it->ev[0].u.error.sdp_type = item_str(it, sdp_type);
    }
    ev_queue(it, NULL);
}

static void emit_fallback(another_rtc_pc *pc, another_rtc_device_kind kind, const char *id, const char *reason)
{
    item *it = ev_new(pc, ANOTHER_RTC_EV_DEVICE_FALLBACK);
    if (it) {
        it->ev[0].u.device_fallback.kind = kind;
        it->ev[0].u.device_fallback.id = item_str(it, id ? id : "");
        it->ev[0].u.device_fallback.reason = item_str(it, reason);
    }
    ev_queue(it, NULL);
}

static void emit_video_channel(another_rtc_pc *pc, const char *track, another_rtc_video_direction dir,
                               int tr, const char *stream)
{
    char mid[64] = "";
    if (rtcGetTrackMid(tr, mid, sizeof(mid)) < 0) snprintf(mid, sizeof(mid), "%s", MID_VIDEO);
    item *it = ev_new(pc, ANOTHER_RTC_EV_VIDEO_CHANNEL);
    if (it) {
        it->ev[0].u.video_channel.track = item_str(it, track);
        it->ev[0].u.video_channel.direction = dir;
        it->ev[0].u.video_channel.mid = item_str(it, mid);
        it->ev[0].u.video_channel.channel.kind = ANOTHER_RTC_CHANNEL_STREAM;
        it->ev[0].u.video_channel.channel.name = item_str(it, stream);
    }
    ev_queue(it, NULL);
}

/* ------------------------------------------------------------------ */
/* SDP                                                                  */
/* ------------------------------------------------------------------ */

/* A growing string. */
typedef struct { char *s; size_t n, cap; int oom; } sbuf;

static void sb_add(sbuf *b, const char *s, size_t n)
{
    if (b->oom) return;
    if (b->n + n + 1 > b->cap) {
        size_t cap = (b->n + n + 1) * 2;
        char *p = xmalloc(cap);
        if (!p) { b->oom = 1; return; }
        if (b->n) memcpy(p, b->s, b->n);
        free(b->s);
        b->s = p;
        b->cap = cap;
    }
    memcpy(b->s + b->n, s, n);
    b->n += n;
    b->s[b->n] = 0;
}
static void sb_str(sbuf *b, const char *s) { sb_add(b, s, strlen(s)); }
static void sb_fmt(sbuf *b, const char *fmt, ...)
{
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    sb_add(b, buf, n < (int)sizeof(buf) ? (size_t)n : sizeof(buf) - 1);
}

/* The next line of `p` (CR, LF or CRLF ended): its length in *len, the
 * start of the one after as the return value, NULL at the end. */
static const char *next_line(const char *p, size_t *len, const char **after)
{
    if (!*p) return NULL;
    size_t n = strcspn(p, "\r\n");
    *len = n;
    const char *q = p + n;
    if (*q == '\r') q++;
    if (*q == '\n') q++;
    *after = q;
    return p;
}

static int line_is(const char *l, size_t n, const char *s) { return strlen(s) == n && memcmp(l, s, n) == 0; }
static int line_starts(const char *l, size_t n, const char *s) { size_t k = strlen(s); return n >= k && memcmp(l, s, k) == 0; }

/* "a=rtcp-fb:<digits> transport-cc" */
static int is_transport_cc(const char *l, size_t n)
{
    if (!line_starts(l, n, "a=rtcp-fb:")) return 0;
    size_t i = 10;
    if (i >= n || !isdigit((unsigned char)l[i])) return 0;
    while (i < n && isdigit((unsigned char)l[i])) i++;
    return n - i == 13 && memcmp(l + i, " transport-cc", 13) == 0;
}

/* The local SDP without what rtc-ma and rtc-mv cannot honour (rtcma.h,
 * "SDP sanitization"): ANOTHER_RTC_FLAG_SANITIZE_SDP. NULL when out of memory. */
static char *sanitize_sdp(const char *sdp)
{
    sbuf out = {0};
    size_t n;
    const char *after, *l, *p = sdp;
    sb_str(&out, "");
    while ((l = next_line(p, &n, &after))) {
        if (!line_starts(l, n, "a=extmap:") && !line_is(l, n, "a=extmap-allow-mixed")
            && !is_transport_cc(l, n))
            sb_add(&out, l, (size_t)(after - l));
        p = after;
    }
    if (out.oom) { free(out.s); return NULL; }
    return out.s;
}

static const char *dir_reciprocal(const char *d)
{
    if (strcmp(d, "sendonly") == 0) return "recvonly";
    if (strcmp(d, "recvonly") == 0) return "sendonly";
    return d;
}

static uint32_t new_ssrc(another_rtc_backend *b)
{
    /* RFC 3550 wants it random; nothing but the peer's demuxer reads it. */
    uint64_t x = b->rng;
    x ^= x << 13; x ^= x >> 7; x ^= x << 17;
    b->rng = x;
    return (uint32_t)(x % 2147483646u) + 1;
}

/* libdatachannel's media-description fragment for one m-line, what follows
 * "m=". Every line of ours announces the SSRC its sender uses: once a pc
 * has two lines libdatachannel hands a packet to the track whose SSRC a
 * description announced, and to nothing else. */
static char *media_desc(another_rtc_backend *b, const char *kind, const char *mid, const char *dir,
                        int pt, const char *codec_lines)
{
    sbuf s = {0};
    sb_fmt(&s, "%s 9 UDP/TLS/RTP/SAVPF %d\r\na=mid:%s\r\na=%s\r\n", kind, pt, mid, dir);
    sb_str(&s, codec_lines);
    sb_fmt(&s, "a=ssrc:%u cname:another-rtc", new_ssrc(b));
    if (s.oom) { free(s.s); return NULL; }
    return s.s;
}

/* Fixed so a responder mirroring the offer gets the codec config from it. */
static const char AUDIO_LINES[] =
    "a=rtpmap:111 opus/48000/2\r\n"
    "a=fmtp:111 minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1\r\n";
/* nack/pli/ccm feedback, so libwebrtc peers send PLIs, which rtc-mv turns
 * into keyframes; rtc-mv needs no header extensions. */
static const char VIDEO_LINES[] =
    "a=rtpmap:96 VP8/90000\r\n"
    "a=rtcp-fb:96 nack\r\n"
    "a=rtcp-fb:96 nack pli\r\n"
    "a=rtcp-fb:96 ccm fir\r\n"
    "a=rtcp-fb:96 goog-remb\r\n";

/* One audio or video m-section of an offer: the peer's payload type for the
 * one codec this backend decodes in that kind (-1 if none) and the a= lines
 * about it, verbatim. */
typedef struct {
    int   video;
    char  mid[128];
    char  dir[16];
    int   pt;
    sbuf  lines;
} section;

static int ci_prefix(const char *l, size_t n, const char *s)
{
    size_t k = strlen(s);
    if (n < k) return 0;
    for (size_t i = 0; i < k; i++)
        if (tolower((unsigned char)l[i]) != tolower((unsigned char)s[i])) return 0;
    return 1;
}

/* "a=<attr>:<pt>" followed by the end or a non-word character. */
static int is_pt_line(const char *l, size_t n, const char *attr, int pt)
{
    char pre[32];
    int k = snprintf(pre, sizeof(pre), "a=%s:%d", attr, pt);
    if (!line_starts(l, n, pre)) return 0;
    return (size_t)k == n || !(isalnum((unsigned char)l[k]) || l[k] == '_');
}

static void finish_section(section *s, const char *start, const char *end)
{
    const char *codec = s->video ? "VP8/90000" : "opus/48000";
    size_t n;
    const char *after, *l, *p;
    snprintf(s->dir, sizeof(s->dir), "sendrecv");
    s->pt = -1;
    for (p = start; p < end && (l = next_line(p, &n, &after)); p = after) {
        if (line_starts(l, n, "a=mid:") && n > 6) {
            size_t a = 6, z = n;
            while (a < z && isspace((unsigned char)l[a])) a++;
            while (z > a && isspace((unsigned char)l[z - 1])) z--;
            snprintf(s->mid, sizeof(s->mid), "%.*s", (int)(z - a), l + a);
        }
        if (line_is(l, n, "a=sendrecv") || line_is(l, n, "a=sendonly") ||
            line_is(l, n, "a=recvonly") || line_is(l, n, "a=inactive"))
            snprintf(s->dir, sizeof(s->dir), "%.*s", (int)(n - 2), l + 2);
        if (s->pt < 0 && line_starts(l, n, "a=rtpmap:")) {
            size_t i = 9;
            int v = 0, digits = 0;
            while (i < n && isdigit((unsigned char)l[i]) && digits < 4) { v = v * 10 + (l[i] - '0'); i++; digits++; }
            if (digits && i < n && l[i] == ' ' && ci_prefix(l + i + 1, n - i - 1, codec)) s->pt = v;
        }
    }
    if (s->pt < 0) return;
    for (p = start; p < end && (l = next_line(p, &n, &after)); p = after) {
        if (is_pt_line(l, n, "rtpmap", s->pt) || is_pt_line(l, n, "fmtp", s->pt) ||
            is_pt_line(l, n, "rtcp-fb", s->pt)) {
            sb_add(&s->lines, l, n);
            sb_str(&s->lines, "\r\n");
        }
    }
}

/* The audio and video m-sections of an SDP; *count of them. */
static section *offer_sections(const char *sdp, size_t *count, int *oom)
{
    section *v = NULL;
    size_t nv = 0, cap = 0;
    const char *cur = NULL;
    size_t n;
    const char *after, *l, *p = sdp;
    *oom = 0;
    for (;;) {
        l = next_line(p, &n, &after);
        if (!l || line_starts(l, n, "m=")) {
            if (cur) finish_section(&v[nv - 1], cur, l ? l : p);
            cur = NULL;
            if (!l) break;
            int video = line_starts(l, n, "m=video ");
            if (video || line_starts(l, n, "m=audio ")) {
                if (nv == cap) {
                    cap = cap ? cap * 2 : 4;
                    section *g = xcalloc(cap * sizeof(*g));
                    if (!g) { *oom = 1; break; }
                    if (nv) memcpy(g, v, nv * sizeof(*g));
                    free(v);
                    v = g;
                }
                memset(&v[nv], 0, sizeof(v[nv]));
                v[nv].video = video;
                nv++;
                cur = after;
            }
        }
        p = after;
    }
    for (size_t i = 0; i < nv; i++) *oom |= v[i].lines.oom;
    *count = nv;
    return v;
}

static void free_sections(section *v, size_t n)
{
    for (size_t i = 0; i < n; i++) free(v[i].lines.s);
    free(v);
}

/* ------------------------------------------------------------------ */
/* Tracks of a pc                                                       */
/* ------------------------------------------------------------------ */

static int track_find(another_rtc_pc *pc, const char *name)
{
    for (size_t i = 0; i < pc->ntracks; i++)
        if (strcmp(pc->tracks[i].name, name) == 0) return pc->tracks[i].tr;
    return -1;
}

static int track_add(another_rtc_pc *pc, const char *name, int tr)
{
    if (pc->ntracks == pc->captracks) {
        size_t cap = pc->captracks ? pc->captracks * 2 : 4;
        track_ent *n = xmalloc(cap * sizeof(*n));
        if (!n) return -1;
        if (pc->ntracks) memcpy(n, pc->tracks, pc->ntracks * sizeof(*n));
        free(pc->tracks);
        pc->tracks = n;
        pc->captracks = cap;
    }
    char *d = xstrdup(name);
    if (!d) return -1;
    pc->tracks[pc->ntracks].name = d;
    pc->tracks[pc->ntracks].tr = tr;
    pc->ntracks++;
    return 0;
}

/* A track on the pc for the peer's mid already? Ours are named by the
 * caller and a peer's by libdatachannel, so ask the tracks. */
static int have_mid(another_rtc_pc *pc, const char *mid)
{
    char m[128];
    for (size_t i = 0; i < pc->ntracks; i++)
        if (rtcGetTrackMid(pc->tracks[i].tr, m, sizeof(m)) >= 0 && strcmp(m, mid) == 0) return 1;
    return 0;
}

static item *track_event(another_rtc_pc *pc, int tr, int video, const char *mid)
{
    char name[16];
    snprintf(name, sizeof(name), "%d", tr);
    item *it = ev_new(pc, ANOTHER_RTC_EV_TRACK);
    if (it) {
        it->ev[0].u.track.track = item_str(it, name);
        it->ev[0].u.track.kind = video ? ANOTHER_RTC_VIDEO : ANOTHER_RTC_AUDIO;
        it->ev[0].u.track.mid = item_str(it, mid);
    }
    return it;
}

/* ------------------------------------------------------------------ */
/* Items -> events (under the backend's lock)                           */
/* ------------------------------------------------------------------ */

static void drop_dc(another_rtc_pc *pc);

static void tr_track(another_rtc_pc *pc, item *it)
{
    /* By media type, not mid: a real peer's offer has its own BUNDLE mids. */
    char mid[128] = "";
    rtcGetTrackMid(it->id, mid, sizeof(mid));
    int n = rtcGetTrackDescription(it->id, NULL, 0);
    char *desc = n > 0 ? xmalloc((size_t)n) : NULL;
    if (desc && rtcGetTrackDescription(it->id, desc, n) < 0) desc[0] = 0;
    int video = desc && desc[0] ? strncmp(desc, "m=video ", 8) == 0 : strcmp(mid, MID_VIDEO) == 0;
    free(desc);
    char name[16];
    snprintf(name, sizeof(name), "%d", it->id);
    if (track_add(pc, name, it->id) != 0) { it->oom = 1; return; }
    it->ev[0].type = ANOTHER_RTC_EV_TRACK;
    it->ev[0].u.track.track = item_str(it, name);
    it->ev[0].u.track.kind = video ? ANOTHER_RTC_VIDEO : ANOTHER_RTC_AUDIO;
    it->ev[0].u.track.mid = item_str(it, mid);
    it->nev = 1;
}

static void dc_open_events(another_rtc_pc *pc, item *it)
{
    if (pc->dc_open_said) return;
    pc->dc_open_said = 1;
    it->ev[0].type = ANOTHER_RTC_EV_DATA_CHANNEL;
    it->ev[0].u.data_channel.state = ANOTHER_RTC_DATA_OPEN;
    it->ev[0].u.data_channel.label = item_str(it, pc->dc_label);
    /* A sender that started waiting before the channel opened is released. */
    it->ev[1].type = ANOTHER_RTC_EV_DATA_LOW;
    it->nev = 2;
}

/* The peer's channel. Whichever arrives is the channel; a second one while
 * ours is not closed is closed (one channel is the contract), one after
 * ours closed replaces it (the next transfer's). */
static void tr_data_channel(another_rtc_pc *pc, item *it)
{
    int dc = it->id;
    if (pc->dc >= 0 && !rtcIsClosed(pc->dc)) {
        dc_destroy(dc);
        return;
    }
    drop_dc(pc);
    char label[256] = "";
    rtcGetDataChannelLabel(dc, label, sizeof(label));
    char *l = xstrdup(label);
    if (!l) { it->oom = 1; dc_destroy(dc); return; }
    pc->dc = dc;
    pc->dc_label = l;
    pc->dc_open_said = 0;
    /* libdatachannel reports the peer's channels open: the open callback
     * is not always going to come. */
    if (rtcIsOpen(dc)) dc_open_events(pc, it);
}

/* A side's device stopped by itself (rtc-ma's stopped callback): the
 * headset unplugged, the stream killed. Nothing to say if the side is gone
 * or up again since (detached, reopened, resumed). A caller that knows
 * deviceLost (ABI 1.1) gets it; one built against 1.0, which would not
 * know the event, gets what it knows for a side no device serves: the
 * advisory `error op attachAudio kind <k> fatal 0`. Either way
 * another_rtc_set_audio_device brings the side back. */
static void tr_audio_stopped(another_rtc_backend *b, another_rtc_pc *pc, item *it)
{
    another_rtc_device_kind kind = (another_rtc_device_kind)it->ival;
    int capture = kind == ANOTHER_RTC_DEVICE_CAPTURE;
    if (capture ? !pc->cap || rtcma_capturer_running(pc->cap)
                : !pc->play || rtcma_player_running(pc->play))
        return;
    const char *id = capture ? pc->cap_id : pc->play_id;
    if (!id) id = "";
    char why[384];
    snprintf(why, sizeof(why), "the %s device %s stopped: %s", another_rtc_device_kind_name(kind),
             *id ? id : "(default)", it->s1 ? it->s1 : "");
    flog(ANOTHER_RTC_LOG_WARNING, "pc %s: %s", pc->id, why);
    another_rtc_event *ev = &it->ev[0];
    if ((b->cfg.abi & 0xffffu) >= 1) {
        ev->type = ANOTHER_RTC_EV_DEVICE_LOST;
        ev->u.device_lost.kind = kind;
        ev->u.device_lost.id = item_str(it, id);
        ev->u.device_lost.reason = item_str(it, why);
    } else {
        ev->type = ANOTHER_RTC_EV_ERROR;
        ev->u.error.op = "attachAudio";
        ev->u.error.reason = item_str(it, why);
        ev->u.error.fatal = 0;
        ev->u.error.kind = kind;
    }
    it->nev = 1;
}

static void translate(another_rtc_backend *b, item *it)
{
    another_rtc_pc *pc = it->pc;
    another_rtc_event *ev = &it->ev[0];
    if (atomic_load(&pc->closed)) { it->nev = 0; return; }
    switch (it->kind) {
    case IT_EVENT:
        break;
    case IT_LOCAL_DESC:
        if (b->cfg.flags & ANOTHER_RTC_FLAG_SANITIZE_SDP) {
            char *clean = sanitize_sdp(it->s1);
            if (!clean) { it->oom = 1; break; }
            free(it->s1);
            it->s1 = clean;
        }
        ev->type = ANOTHER_RTC_EV_LOCAL_DESCRIPTION;
        ev->u.local_description.sdp = it->s1;
        ev->u.local_description.sdp_type = it->s2;
        it->nev = 1;
        break;
    case IT_CANDIDATE:
        /* SDP attribute form, as the API carries it; no mid is the bundle's
         * audio line. */
        ev->type = ANOTHER_RTC_EV_ICE_CANDIDATE;
        ev->u.ice_candidate.candidate = it->s1;
        ev->u.ice_candidate.mid = empty(it->s2) ? MID_AUDIO : it->s2;
        it->nev = 1;
        break;
    case IT_GATHERING:
        pc->gs = (another_rtc_gathering_state)it->ival;
        ev->type = ANOTHER_RTC_EV_GATHERING_STATE;
        ev->u.gathering_state.state = pc->gs;
        it->nev = 1;
        break;
    case IT_STATE:
        pc->cs = (another_rtc_connection_state)it->ival;
        ev->type = ANOTHER_RTC_EV_CONNECTION_STATE;
        ev->u.connection_state.state = pc->cs;
        it->nev = 1;
        break;
    case IT_SIGNALING:
        pc->ss = (another_rtc_signaling_state)it->ival;
        break;
    case IT_TRACK:
        tr_track(pc, it);
        break;
    case IT_DATA_CHANNEL:
        tr_data_channel(pc, it);
        break;
    case IT_AUDIO_STOPPED:
        tr_audio_stopped(b, pc, it);
        break;
    default:
        /* The rest is about the data channel, and only the current one. */
        if (pc->dc < 0 || (it->kind != IT_MAYBE_LOW && it->id != pc->dc)) break;
        switch (it->kind) {
        case IT_DC_OPEN:
            dc_open_events(pc, it);
            break;
        case IT_DC_CLOSED:
            ev->type = ANOTHER_RTC_EV_DATA_CHANNEL;
            ev->u.data_channel.state = ANOTHER_RTC_DATA_CLOSED;
            ev->u.data_channel.label = item_str(it, pc->dc_label);
            it->nev = 1;
            break;
        case IT_DC_ERROR:
            ev->type = ANOTHER_RTC_EV_ERROR;
            ev->u.error.op = "dataChannel";
            ev->u.error.reason = it->s1 ? it->s1 : "";
            ev->u.error.fatal = 1;
            it->nev = 1;
            break;
        case IT_DC_AVAILABLE:
            break;   /* dispatch pulls the messages */
        case IT_DC_LOW:
            ev->type = ANOTHER_RTC_EV_DATA_LOW;
            it->nev = 1;
            break;
        default: /* IT_MAYBE_LOW */
            pc->low_pending = 0;
            if (rtcGetBufferedAmount(pc->dc) <= ANOTHER_RTC_DATA_LOW) {
                ev->type = ANOTHER_RTC_EV_DATA_LOW;
                it->nev = 1;
            }
            break;
        }
    }
    if (it->oom || FAULT(F_EVENT_OOM)) {
        flog(ANOTHER_RTC_LOG_ERROR, "out of memory: an event of %s is lost", pc->id);
        it->nev = 0;
    }
    for (int i = 0; i < it->nev; i++) {
        it->ev[i].pc = pc->id;
        it->ev[i].peer = pc;
        it->ev[i].pc_user = pc->user;
    }
}

/* Deliver an item's events, none once its pc is closed. */
static int deliver(another_rtc_backend *b, item *it)
{
    int n = 0;
    pthread_mutex_lock(&b->deliver);
    b->dispatcher = pthread_self();
    atomic_store(&b->dispatching, 1);
    for (int i = 0; i < it->nev && !atomic_load(&it->pc->closed); i++) {
        b->cfg.on_event(b->cfg.user, &it->ev[i]);
        n++;
    }
    atomic_store(&b->dispatching, 0);
    pthread_mutex_unlock(&b->deliver);
    return n;
}

/* Data messages pulled per channel per round, at most: 1 MiB of 16 KiB
 * chunks. A host slower than the wire still gets back to its loop, and
 * the rest waits in libdatachannel, holding the peer back. */
#define PULL_BUDGET 64

/* Pull the channel's messages again in a later round: libdatachannel's
 * available callback comes only when its queue was empty. */
static void dc_pull_later(another_rtc_pc *pc, int dc)
{
    item *it = xcalloc(sizeof(*it));
    if (!it) { flog(ANOTHER_RTC_LOG_ERROR, "out of memory: the data messages of %s wait", pc->id); return; }
    it->kind = IT_DC_AVAILABLE;
    it->pc = pc;
    it->id = dc;
    q_push(pc->b, it);
}

/* The next message of channel `dc`, the pc's, out of libdatachannel as a
 * dataMessage item; NULL when none waits, the channel is not the pc's any
 * more, or (*oom) there is no memory for it, which leaves it waiting.
 * Under the lock. */
static item *dc_pull_one(another_rtc_pc *pc, int dc, int *oom)
{
    int size = 0;
    if (atomic_load(&pc->closed) || pc->dc != dc || dc < 0 ||
        rtcReceiveMessage(dc, NULL, &size) != RTC_ERR_SUCCESS)
        return NULL;
    size_t cap = (size_t)(size < 0 ? -size : size);   /* a text message's counts its NUL */
    item *it = xcalloc(sizeof(*it));
    uint8_t *buf = it ? xmalloc(cap ? cap : 1) : NULL;
    if (!buf) { free(it); *oom = 1; return NULL; }
    int got = (int)(cap ? cap : 1);
    if (rtcReceiveMessage(dc, (char *)buf, &got) != RTC_ERR_SUCCESS) { free(buf); free(it); return NULL; }
    it->kind = IT_EVENT;
    it->pc = pc;
    it->id = dc;
    it->bytes = buf;
    it->size = got < 0 ? (size_t)(-got - 1) : (size_t)got;
    it->nev = 1;
    it->ev[0].type = ANOTHER_RTC_EV_DATA_MESSAGE;
    it->ev[0].u.data_message.bytes = buf;
    it->ev[0].u.data_message.size = it->size;
    it->ev[0].pc = pc->id;
    it->ev[0].peer = pc;
    it->ev[0].pc_user = pc->user;
    pc->dmsg_rx++;
    pc->dbytes_rx += (int64_t)it->size;
    return it;
}

/* Deliver what libdatachannel holds for channel `dc` of the pc, one
 * message at a time: all of it (budget 0: a closed channel, which takes no
 * more) or up to `budget`, the rest pulled in a later round. */
static int dc_deliver_pulled(another_rtc_backend *b, another_rtc_pc *pc, int dc, int budget)
{
    int n = 0;
    for (int k = 0; budget <= 0 || k < budget; k++) {
        int oom = 0;
        pthread_mutex_lock(&b->lock);
        item *m = dc_pull_one(pc, dc, &oom);
        if (!m && oom) {
            flog(ANOTHER_RTC_LOG_ERROR, "out of memory: a data message of %s waits", pc->id);
            dc_pull_later(pc, dc);
        }
        pthread_mutex_unlock(&b->lock);
        if (!m) return n;
        n += deliver(b, m);
        item_free(m);
    }
    int size = 0;
    pthread_mutex_lock(&b->lock);
    if (!atomic_load(&pc->closed) && pc->dc == dc && rtcReceiveMessage(dc, NULL, &size) == RTC_ERR_SUCCESS)
        dc_pull_later(pc, dc);
    pthread_mutex_unlock(&b->lock);
    return n;
}

/* Turn each item into its events and deliver them. A channel's messages
 * are pulled where libdatachannel said they wait, after it opened, and all
 * of them before its close: what the peer sent before closing arrives
 * before the close. */
static int dispatch(another_rtc_backend *b, item *list)
{
    int n = 0;
    while (list) {
        item *it = list;
        list = it->next;
        if (it->kind == IT_DC_CLOSED) n += dc_deliver_pulled(b, it->pc, it->id, 0);
        pthread_mutex_lock(&b->lock);
        translate(b, it);
        pthread_mutex_unlock(&b->lock);
        n += deliver(b, it);
        if (it->kind == IT_DC_AVAILABLE || it->kind == IT_DC_OPEN || it->kind == IT_DATA_CHANNEL)
            n += dc_deliver_pulled(b, it->pc, it->id, PULL_BUDGET);
        item_free(it);
    }
    return n;
}

static int on_dispatcher(another_rtc_backend *b)
{
    return atomic_load(&b->dispatching) && pthread_equal(b->dispatcher, pthread_self());
}

/* Take what is queued, waiting up to timeout_ms (< 0: for ever) for it. */
static item *q_take(another_rtc_backend *b, int timeout_ms)
{
    pthread_mutex_lock(&b->qlock);
    if (timeout_ms < 0) {
        while (!b->qhead && !b->wake && !b->stop) pthread_cond_wait(&b->qcond, &b->qlock);
    } else if (timeout_ms > 0) {
        struct timespec dl;
        clock_gettime(CLOCK_MONOTONIC, &dl);
        dl.tv_sec += timeout_ms / 1000;
        dl.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
        if (dl.tv_nsec >= 1000000000L) { dl.tv_sec++; dl.tv_nsec -= 1000000000L; }
        while (!b->qhead && !b->wake)
            if (pthread_cond_timedwait(&b->qcond, &b->qlock, &dl) == ETIMEDOUT) break;
    }
    item *list = b->qhead;
    b->qhead = b->qtail = NULL;
    b->wake = 0;
    drain_fd(b);
    pthread_mutex_unlock(&b->qlock);
    return list;
}

static void *event_thread(void *arg)
{
    another_rtc_backend *b = arg;
    for (;;) {
        item *list = q_take(b, -1);
        dispatch(b, list);
        pthread_mutex_lock(&b->qlock);
        int stop = b->stop;
        pthread_mutex_unlock(&b->qlock);
        if (stop) return NULL;
    }
}

/* ------------------------------------------------------------------ */
/* The backend                                                          */
/* ------------------------------------------------------------------ */

static uint32_t caps_of(const another_rtc_backend *b)
{
    uint32_t c = ANOTHER_RTC_CAP_AUDIO_DEVICES | ANOTHER_RTC_CAP_AUDIO_VOLUME | ANOTHER_RTC_CAP_CAMERAS |
                 ANOTHER_RTC_CAP_VIDEO_DEVICE | ANOTHER_RTC_CAP_VIDEO_CHANNEL | ANOTHER_RTC_CAP_AUTO_ANSWER |
                 ANOTHER_RTC_CAP_TRICKLE_ICE | ANOTHER_RTC_CAP_DATA_CHANNEL | ANOTHER_RTC_CAP_AUDIO_CALLS |
                 ANOTHER_RTC_CAP_VIDEO_CALLS;
    if (!(b->cfg.flags & ANOTHER_RTC_FLAG_SANITIZE_SDP)) c |= ANOTHER_RTC_CAP_SDP_SANITIZE;
    return c;
}

int another_rtc_open(const another_rtc_config *config, another_rtc_backend **out)
{
    if (out) *out = NULL;
    if (!config || !out || !config->on_event) return ANOTHER_RTC_E_INVALID;
    if ((config->abi >> 16) != ANOTHER_RTC_ABI_MAJOR || (config->abi & 0xffffu) > ANOTHER_RTC_ABI_MINOR)
        return ANOTHER_RTC_E_VERSION;
    if (config->flags & ~(ANOTHER_RTC_FLAG_EVENT_THREAD | ANOTHER_RTC_FLAG_SANITIZE_SDP)) return ANOTHER_RTC_E_INVALID;
    another_rtc_backend *b = xcalloc(sizeof(*b));
    if (!b) return ANOTHER_RTC_E_NOMEM;
    b->cfg = *config;
    b->pipe_r = b->pipe_w = -1;
    if (!(b->frame_dir = xstrdup(config->frame_dir))) { free(b); return ANOTHER_RTC_E_NOMEM; }
    b->cfg.frame_dir = b->frame_dir;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    b->rng = ((uint64_t)ts.tv_sec << 32) ^ (uint64_t)ts.tv_nsec ^ (uint64_t)(uintptr_t)b;
    if (!b->rng) b->rng = 0x9e3779b97f4a7c15ull;
    pthread_mutex_init(&b->lock, NULL);
    pthread_mutex_init(&b->deliver, NULL);
    pthread_mutex_init(&b->qlock, NULL);
    pthread_condattr_t ca;
    pthread_condattr_init(&ca);
    pthread_condattr_setclock(&ca, CLOCK_MONOTONIC);
    pthread_cond_init(&b->qcond, &ca);
    pthread_condattr_destroy(&ca);
    int rc = ANOTHER_RTC_OK;
#ifndef _WIN32
    if (!(config->flags & ANOTHER_RTC_FLAG_EVENT_THREAD)) {
        int fds[2];
        if (FAULT(F_PIPE) || pipe(fds) != 0) { rc = ANOTHER_RTC_E_FAILURE; goto fail; }
        for (int i = 0; i < 2; i++) {
            fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL) | O_NONBLOCK);
            fcntl(fds[i], F_SETFD, FD_CLOEXEC);
        }
        b->pipe_r = fds[0];
        b->pipe_w = fds[1];
    }
#endif
    if (config->flags & ANOTHER_RTC_FLAG_EVENT_THREAD) {
        if (FAULT(F_THREAD) || pthread_create(&b->thread, NULL, event_thread, b) != 0) {
            rc = ANOTHER_RTC_E_FAILURE;
            goto fail;
        }
        b->thread_on = 1;
    }
    pthread_mutex_lock(&g_log_lock);
    int apply = config->on_log || !g_ldc_logger;
    if (config->on_log) {
        g_log_fn = config->on_log;
        g_log_user = config->log_user;
        g_log_owner = b;
        g_log_level = (int)config->log_level;
    }
    g_ldc_logger = 1;
    int level = g_log_level, sink = g_log_fn != NULL;
    pthread_mutex_unlock(&g_log_lock);
    if (apply) apply_log_level(level, sink);
    *out = b;
    return ANOTHER_RTC_OK;
fail:
    pthread_mutex_destroy(&b->lock);
    pthread_mutex_destroy(&b->deliver);
    pthread_mutex_destroy(&b->qlock);
    pthread_cond_destroy(&b->qcond);
    free(b->frame_dir);
    free(b);
    return rc;
}

static void pc_teardown(another_rtc_pc *pc);

int another_rtc_close(another_rtc_backend *b)
{
    if (!b) return ANOTHER_RTC_OK;
    if (on_dispatcher(b) || atomic_load(&b->polling)) return ANOTHER_RTC_E_STATE;
    if (b->thread_on) {
        pthread_mutex_lock(&b->qlock);
        b->stop = 1;
        pthread_cond_signal(&b->qcond);
        pthread_mutex_unlock(&b->qlock);
        pthread_join(b->thread, NULL);
    }
    pthread_mutex_lock(&b->deliver);
    pthread_mutex_lock(&b->lock);
    for (another_rtc_pc *pc = b->pcs; pc; pc = pc->next)
        if (!atomic_load(&pc->closed)) pc_teardown(pc);
    pthread_mutex_unlock(&b->lock);
    pthread_mutex_unlock(&b->deliver);
    /* Nothing can queue now: every tag is out of the registry. */
    item *it = b->qhead;
    while (it) { item *n = it->next; item_free(it); it = n; }
    while (b->pcs) {
        another_rtc_pc *pc = b->pcs;
        b->pcs = pc->next;
        free(pc->id);
        free(pc);
    }
#ifndef _WIN32
    if (b->pipe_r >= 0) close(b->pipe_r);
    if (b->pipe_w >= 0) close(b->pipe_w);
#endif
    pthread_mutex_lock(&g_log_lock);
    int owner = g_log_owner == b;
    if (owner) {
        g_log_fn = NULL;
        g_log_user = NULL;
        g_log_owner = NULL;
        g_log_level = ANOTHER_RTC_LOG_NONE;
    }
    pthread_mutex_unlock(&g_log_lock);
    if (owner) apply_log_level(ANOTHER_RTC_LOG_NONE, 0);
    pthread_mutex_destroy(&b->lock);
    pthread_mutex_destroy(&b->deliver);
    pthread_mutex_destroy(&b->qlock);
    pthread_cond_destroy(&b->qcond);
    free(b->frame_dir);
    free(b);
    return ANOTHER_RTC_OK;
}

int another_rtc_poll(another_rtc_backend *b, int timeout_ms)
{
    if (!b) return ANOTHER_RTC_E_INVALID;
    if (b->thread_on || on_dispatcher(b)) return ANOTHER_RTC_E_STATE;
    if (atomic_exchange(&b->polling, 1)) return ANOTHER_RTC_E_STATE;
    int n = dispatch(b, q_take(b, timeout_ms));
    atomic_store(&b->polling, 0);
    return n;
}

int another_rtc_poll_fd(another_rtc_backend *b)
{
    return b ? b->pipe_r : -1;
}

int another_rtc_wakeup(another_rtc_backend *b)
{
    if (!b) return ANOTHER_RTC_E_INVALID;
    pthread_mutex_lock(&b->qlock);
    b->wake = 1;
    wake_fd(b);
    pthread_cond_signal(&b->qcond);
    pthread_mutex_unlock(&b->qlock);
    return ANOTHER_RTC_OK;
}

int another_rtc_set_log_level(another_rtc_backend *b, another_rtc_log_level level)
{
    if (!b || (int)level < ANOTHER_RTC_LOG_NONE || level > ANOTHER_RTC_LOG_VERBOSE) return ANOTHER_RTC_E_INVALID;
    pthread_mutex_lock(&g_log_lock);
    int owner = g_log_owner == b;
    if (owner) g_log_level = (int)level;
    pthread_mutex_unlock(&g_log_lock);
    if (owner) apply_log_level((int)level, 1);
    return ANOTHER_RTC_OK;
}

int another_rtc_capabilities(another_rtc_backend *b, uint32_t *flags)
{
    if (!b || !flags) return ANOTHER_RTC_E_INVALID;
    *flags = caps_of(b);
    return ANOTHER_RTC_OK;
}

int another_rtc_capability(another_rtc_backend *b, another_rtc_cap flag)
{
    if (!b || !another_rtc_capability_name(flag)) return ANOTHER_RTC_E_INVALID;
    return (caps_of(b) & (uint32_t)flag) ? 1 : 0;
}

int another_rtc_codecs(another_rtc_backend *b, another_rtc_media_kind kind, const char *const **names, size_t *count)
{
    static const char *const audio[] = { "opus" };
    static const char *const video[] = { "vp8" };
    if (!b || !names || !count || (kind != ANOTHER_RTC_AUDIO && kind != ANOTHER_RTC_VIDEO)) return ANOTHER_RTC_E_INVALID;
    *names = kind == ANOTHER_RTC_AUDIO ? audio : video;
    *count = 1;
    return ANOTHER_RTC_OK;
}

int another_rtc_payload_types(another_rtc_backend *b, another_rtc_media_kind kind, another_rtc_payload_type **out,
                        size_t *count)
{
    if (!b || !out || !count || (kind != ANOTHER_RTC_AUDIO && kind != ANOTHER_RTC_VIDEO)) return ANOTHER_RTC_E_INVALID;
    another_rtc_payload_type *p = xmalloc(sizeof(*p) + 8);
    if (!p) return ANOTHER_RTC_E_NOMEM;
    char *name = (char *)(p + 1);
    p->kind = kind;
    if (kind == ANOTHER_RTC_AUDIO) {
        p->id = AUDIO_PT; p->clockrate = 48000; p->channels = AUDIO_CHANNELS;
        strcpy(name, "opus");
    } else {
        p->id = VIDEO_PT; p->clockrate = VIDEO_CLOCK; p->channels = 0;
        strcpy(name, "VP8");
    }
    p->name = name;
    *out = p;
    *count = 1;
    return ANOTHER_RTC_OK;
}

int another_rtc_status_get(another_rtc_backend *b, another_rtc_status *out, size_t size)
{
    if (!b || !out || size == 0) return ANOTHER_RTC_E_INVALID;
    another_rtc_status s;
    memset(&s, 0, sizeof(s));
    pthread_mutex_lock(&b->lock);
    s.abi = ANOTHER_RTC_ABI_VERSION;
    s.name = "another-rtc";
    s.capabilities = caps_of(b);
    s.peers = b->live;
    s.event_thread = b->thread_on;
    s.frame_dir = b->frame_dir;
    pthread_mutex_unlock(&b->lock);
    memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
    return ANOTHER_RTC_OK;
}

void another_rtc_free(void *p) { free(p); }

/* ------------------------------------------------------------------ */
/* Peer connections                                                     */
/* ------------------------------------------------------------------ */

static another_rtc_pc *find_live(another_rtc_backend *b, const char *id)
{
    for (another_rtc_pc *pc = b->pcs; pc; pc = pc->next)
        if (!atomic_load(&pc->closed) && strcmp(pc->id, id) == 0) return pc;
    return NULL;
}

int another_rtc_create_peer(another_rtc_backend *b, const char *id, const another_rtc_peer_config *config,
                      another_rtc_pc **out)
{
    static const another_rtc_peer_config defaults;
    const another_rtc_peer_config *c = config ? config : &defaults;
    if (out) *out = NULL;
    if (!b || empty(id) || (c->ice_server_count && !c->ice_servers) ||
        (unsigned)c->role > ANOTHER_RTC_ROLE_ANSWERER || c->ice_server_count > 64)
        return ANOTHER_RTC_E_INVALID;
    for (size_t i = 0; i < c->ice_server_count; i++)
        if (!c->ice_servers[i]) return ANOTHER_RTC_E_INVALID;
    pthread_mutex_lock(&b->lock);
    int rc = ANOTHER_RTC_OK;
    another_rtc_pc *pc = NULL;
    if (find_live(b, id)) { rc = ANOTHER_RTC_E_EXISTS; goto out; }
    pc = xcalloc(sizeof(*pc));
    if (pc) pc->b = b;
    if (!pc || !(pc->id = xstrdup(id)) || reg_add(pc) != 0) {
        if (pc) free(pc->id);
        free(pc);
        pc = NULL;
        rc = ANOTHER_RTC_E_NOMEM;
        goto out;
    }
    pc->user = c->user;
    pc->data = c->data ? 1 : 0;
    pc->role = c->role;
    pc->no_video = c->disable_video ? 1 : 0;
    pc->dc = -1;
    pc->audio_tr = -1;
    pc->vol_cap = pc->vol_play = 1.0f;
    rtcConfiguration cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.iceServers = (const char **)c->ice_servers;
    cfg.iceServersCount = (int)c->ice_server_count;
    cfg.bindAddress = empty(c->bind_address) ? NULL : c->bind_address;
    ldc_clear();
    pc->pc = rtcCreatePeerConnection(&cfg);
    if (pc->pc < 0) {
        flog(ANOTHER_RTC_LOG_ERROR, "pc %s: %s", id, ldc_reason(pc->pc));
        reg_del(pc->tag);
        free(pc->id);
        free(pc);
        pc = NULL;
        rc = ANOTHER_RTC_E_FAILURE;
        goto out;
    }
    rtcSetUserPointer(pc->pc, (void *)pc->tag);
    rtcSetLocalDescriptionCallback(pc->pc, cb_local_description);
    rtcSetLocalCandidateCallback(pc->pc, cb_local_candidate);
    rtcSetGatheringStateChangeCallback(pc->pc, cb_gathering);
    rtcSetStateChangeCallback(pc->pc, cb_state);
    rtcSetSignalingStateChangeCallback(pc->pc, cb_signaling);
    rtcSetTrackCallback(pc->pc, cb_track);
    /* A data pc takes the peer's channel as it arrives (the responder's
     * side of JINGLE-FT.md §2); a call's pc has no use for one. */
    if (pc->data) rtcSetDataChannelCallback(pc->pc, cb_data_channel);
    pc->next = b->pcs;
    b->pcs = pc;
    b->live++;
out:
    pthread_mutex_unlock(&b->lock);
    if (out) *out = pc;
    return rc;
}

another_rtc_pc *another_rtc_peer(another_rtc_backend *b, const char *id)
{
    if (!b || !id) return NULL;
    pthread_mutex_lock(&b->lock);
    another_rtc_pc *pc = find_live(b, id);
    pthread_mutex_unlock(&b->lock);
    return pc;
}

const char *another_rtc_peer_id(const another_rtc_pc *pc) { return pc ? pc->id : NULL; }

static void drop_audio(another_rtc_pc *pc)
{
    if (pc->cap) rtcma_capturer_destroy(pc->cap);
    if (pc->play) rtcma_player_destroy(pc->play);
    pc->cap = NULL;
    pc->play = NULL;
    free(pc->cap_id);
    free(pc->play_id);
    pc->cap_id = pc->play_id = NULL;
    pc->audio = 0;
}

/* The callbacks go first, then the channel. */
static void drop_dc(another_rtc_pc *pc)
{
    pc->low_pending = 0;
    if (pc->dc < 0) return;
    dc_destroy(pc->dc);
    pc->dc = -1;
    free(pc->dc_label);
    pc->dc_label = NULL;
}

/* The order matters: rtc-ma and rtc-mv own their tracks' message callback
 * and user pointer, so they go before the tracks; libdatachannel's
 * rtcDeletePeerConnection leaves the tracks in its map, so each is deleted
 * after it, or every call would keep its Track objects and handler chains
 * (a video send track's NACK store of up to 512 packets among them) for the
 * life of the process. The tag leaves the registry first, so what
 * libdatachannel still calls back with is dropped. Under the lock. */
static void pc_teardown(another_rtc_pc *pc)
{
    reg_del(pc->tag);
    atomic_store(&pc->closed, 1);
    if (pc->vsend) rtcmv_sender_destroy(pc->vsend);
    if (pc->vrecv) rtcmv_receiver_destroy(pc->vrecv);
    pc->vsend = NULL;
    pc->vrecv = NULL;
    free(pc->vdev);
    pc->vdev = NULL;
    drop_audio(pc);
    drop_dc(pc);
    rtcSetLocalDescriptionCallback(pc->pc, NULL);
    rtcSetLocalCandidateCallback(pc->pc, NULL);
    rtcSetGatheringStateChangeCallback(pc->pc, NULL);
    rtcSetStateChangeCallback(pc->pc, NULL);
    rtcSetSignalingStateChangeCallback(pc->pc, NULL);
    rtcSetTrackCallback(pc->pc, NULL);
    if (pc->data) rtcSetDataChannelCallback(pc->pc, NULL);
    rtcClosePeerConnection(pc->pc);
    rtcDeletePeerConnection(pc->pc);
    for (size_t i = 0; i < pc->ntracks; i++) {
        int dup = 0;
        for (size_t j = 0; j < i; j++) dup |= pc->tracks[j].tr == pc->tracks[i].tr;
        if (!dup) rtcDeleteTrack(pc->tracks[i].tr);
        free(pc->tracks[i].name);
    }
    free(pc->tracks);
    pc->tracks = NULL;
    pc->ntracks = pc->captracks = 0;
    pc->b->live--;
}

int another_rtc_close_peer(another_rtc_pc *pc)
{
    if (!pc) return ANOTHER_RTC_E_INVALID;
    another_rtc_backend *b = pc->b;
    int mine = on_dispatcher(b);
    if (!mine) pthread_mutex_lock(&b->deliver);
    pthread_mutex_lock(&b->lock);
    if (!atomic_load(&pc->closed)) pc_teardown(pc);
    pthread_mutex_unlock(&b->lock);
    if (!mine) pthread_mutex_unlock(&b->deliver);
    return ANOTHER_RTC_OK;
}

/* Every op on a pc: lock, and refuse a closed one. */
#define PC_ENTER(pc)                                                    \
    if (!(pc)) return ANOTHER_RTC_E_INVALID;                                  \
    another_rtc_backend *b = (pc)->b;                                         \
    pthread_mutex_lock(&b->lock);                                       \
    if (atomic_load(&(pc)->closed)) { pthread_mutex_unlock(&b->lock); return ANOTHER_RTC_E_CLOSED; }
#define PC_LEAVE(rc) do { pthread_mutex_unlock(&b->lock); return (rc); } while (0)

int another_rtc_add_track(another_rtc_pc *pc, const char *track, another_rtc_media_kind kind, another_rtc_direction direction)
{
    if (empty(track) || (kind != ANOTHER_RTC_AUDIO && kind != ANOTHER_RTC_VIDEO) ||
        !another_rtc_direction_name(direction))
        return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (track_find(pc, track) >= 0) PC_LEAVE(ANOTHER_RTC_E_EXISTS);
    if (kind == ANOTHER_RTC_VIDEO && pc->no_video) PC_LEAVE(ANOTHER_RTC_E_STATE);
    int video = kind == ANOTHER_RTC_VIDEO;
    char *desc = media_desc(b, video ? "video" : "audio", video ? MID_VIDEO : MID_AUDIO,
                            another_rtc_direction_name(direction), video ? VIDEO_PT : AUDIO_PT,
                            video ? VIDEO_LINES : AUDIO_LINES);
    if (!desc) PC_LEAVE(ANOTHER_RTC_E_NOMEM);
    ldc_clear();
    int tr = FAULT(F_ADD_TRACK) ? RTC_ERR_FAILURE : rtcAddTrack(pc->pc, desc);
    free(desc);
    if (tr < 0) {
        emit_error(pc, "addTrack", ldc_reason(tr), 1, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    if (track_add(pc, track, tr) != 0) {
        rtcDeleteTrack(tr);
        PC_LEAVE(ANOTHER_RTC_E_NOMEM);
    }
    PC_LEAVE(ANOTHER_RTC_OK);
}

static int valid_type(const char *type, int remote)
{
    if (empty(type)) return !remote;
    return strcmp(type, "offer") == 0 || strcmp(type, "answer") == 0 ||
           (remote && strcmp(type, "pranswer") == 0);
}

int another_rtc_set_local_description(another_rtc_pc *pc, const char *sdp, const char *type)
{
    (void)sdp;
    if (!valid_type(type, 0)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (empty(type))
        type = pc->role == ANOTHER_RTC_ROLE_OFFERER ? "offer"
             : pc->role == ANOTHER_RTC_ROLE_ANSWERER ? "answer" : NULL;
    /* The offer of a data pc whose channel this side opened is on its way
     * already (another_rtc_open_data_channel); a second would be a second offer. */
    if (pc->data && pc->dc >= 0 && !(type && strcmp(type, "answer") == 0)) PC_LEAVE(ANOTHER_RTC_OK);
    ldc_clear();
    int rc = rtcSetLocalDescription(pc->pc, type);
    if (rc < 0) emit_error(pc, "setLocalDescription", ldc_reason(rc), 1, ANOTHER_RTC_DEVICE_NONE, NULL);
    PC_LEAVE(ANOTHER_RTC_OK);
}

/* Each line of a multi-line offer this backend decodes gets a track of
 * ours before the offer is applied (see another_rtc_set_remote_description in
 * another_rtc.h): the peer's line cut to the one codec, direction mirrored, an
 * SSRC of ours. libdatachannel keeps a track already there for a mid, and
 * announces nothing it did not create, so the tracks are returned as
 * events for after. A single-line offer is libdatachannel's alone: both
 * sides then have one line, and the shortcut applies. */
static item *pre_add_tracks(another_rtc_pc *pc, const char *sdp)
{
    size_t n = 0;
    int oom = 0;
    item *added = NULL;
    section *s = offer_sections(sdp, &n, &oom);
    if (oom) {
        emit_error(pc, "setRemoteDescription", "out of memory: no tracks of ours on the offer",
                   0, ANOTHER_RTC_DEVICE_NONE, NULL);
        free_sections(s, n);
        return NULL;
    }
    for (size_t i = 0; n >= 2 && i < n; i++) {
        if (s[i].pt < 0 || have_mid(pc, s[i].mid) || (s[i].video && pc->no_video)) continue;
        char *desc = media_desc(pc->b, s[i].video ? "video" : "audio", s[i].mid,
                                dir_reciprocal(s[i].dir), s[i].pt,
                                s[i].lines.s ? s[i].lines.s : "");
        ldc_clear();
        int tr = desc && !FAULT(F_ADD_TRACK) ? rtcAddTrack(pc->pc, desc) : RTC_ERR_FAILURE;
        free(desc);
        char why[384];
        if (tr < 0) {
            snprintf(why, sizeof(why), "track for %s: %s", s[i].mid,
                     desc ? ldc_reason(tr) : "out of memory");
            emit_error(pc, "setRemoteDescription", why, 0, ANOTHER_RTC_DEVICE_NONE, NULL);
            continue;
        }
        char name[16];
        snprintf(name, sizeof(name), "%d", tr);
        item *ev = NULL;
        if (track_add(pc, name, tr) != 0 || !(ev = track_event(pc, tr, s[i].video, s[i].mid))) {
            rtcDeleteTrack(tr);
            ev_queue(NULL, NULL);
            continue;
        }
        ev_queue(ev, &added);
    }
    free_sections(s, n);
    return added;
}

int another_rtc_set_remote_description(another_rtc_pc *pc, const char *sdp, const char *type)
{
    if (!sdp || !valid_type(type, 1)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    item *added = strcmp(type, "offer") == 0 ? pre_add_tracks(pc, sdp) : NULL;
    uint64_t mark = q_mark(b);
    ldc_clear();
    int rc = rtcSetRemoteDescription(pc->pc, sdp, type);
    if (rc < 0) {
        /* The type goes with it: rejecting an offer and rejecting an answer
         * mean very different things to a caller. */
        emit_error(pc, "setRemoteDescription", ldc_reason(rc), 1, ANOTHER_RTC_DEVICE_NONE, type);
        while (added) { item *n = added->next; item_free(added); added = n; }
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    q_insert(b, mark, added);
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_add_remote_candidate(another_rtc_pc *pc, const char *candidate, const char *mid)
{
    if (empty(candidate)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    ldc_clear();
    int rc = rtcAddRemoteCandidate(pc->pc, candidate, empty(mid) ? NULL : mid);
    /* Stale, duplicate, another ufrag: the others may still connect. */
    if (rc < 0) emit_error(pc, "addRemoteCandidate", ldc_reason(rc), 0, ANOTHER_RTC_DEVICE_NONE, NULL);
    PC_LEAVE(ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* The data channel                                                     */
/* ------------------------------------------------------------------ */

int another_rtc_open_data_channel(another_rtc_pc *pc, const char *label)
{
    PC_ENTER(pc);
    if (pc->role == ANOTHER_RTC_ROLE_ANSWERER) PC_LEAVE(ANOTHER_RTC_E_STATE);
    /* One channel; one that closed is replaced (the next transfer's). */
    if (pc->dc >= 0 && !rtcIsClosed(pc->dc)) PC_LEAVE(ANOTHER_RTC_OK);
    if (empty(label)) label = "file";
    char *l = xstrdup(label);
    if (!l) PC_LEAVE(ANOTHER_RTC_E_NOMEM);
    ldc_clear();
    int dc = FAULT(F_CREATE_DC) ? RTC_ERR_FAILURE : rtcCreateDataChannel(pc->pc, label);
    if (dc < 0) {
        free(l);
        emit_error(pc, "openDataChannel", ldc_reason(dc), 1, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    drop_dc(pc);
    dc_wire(dc, pc->tag);
    pc->dc = dc;
    pc->dc_label = l;
    pc->dc_open_said = 0;
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_send_data(another_rtc_pc *pc, const void *bytes, size_t size)
{
    static const char none[1];
    if ((!bytes && size) || size > (size_t)INT32_MAX) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (pc->dc < 0) PC_LEAVE(ANOTHER_RTC_E_STATE);
    ldc_clear();
    /* Binary: a byte count keeps libdatachannel off its string path. */
    int rc = rtcSendMessage(pc->dc, bytes ? (const char *)bytes : none, (int)size);
    if (rc < 0) {
        emit_error(pc, "sendData", ldc_reason(rc), 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    pc->dmsg_tx++;
    pc->dbytes_tx += (int64_t)size;
    /* libdatachannel's buffered amount counts what it could not hand to SCTP
     * at once, and its low-water callback fires only when that crosses the
     * threshold downwards: a channel that never queues never fires it. So a
     * send that left the buffer low is followed by one dataLow of ours,
     * coalesced over what is sent before the queue is next taken; a send
     * that filled the buffer waits for the real callback. */
    if (!pc->low_pending && rtcGetBufferedAmount(pc->dc) <= ANOTHER_RTC_DATA_LOW) {
        item *it = xcalloc(sizeof(*it));
        if (it) {
            it->kind = IT_MAYBE_LOW;
            it->pc = pc;
            pc->low_pending = 1;
            q_push(b, it);
        }
    }
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_buffered_amount(another_rtc_pc *pc, size_t *out)
{
    if (!out) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (pc->dc < 0) PC_LEAVE(ANOTHER_RTC_E_STATE);
    int n = rtcGetBufferedAmount(pc->dc);
    *out = n > 0 ? (size_t)n : 0;
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_close_data(another_rtc_pc *pc)
{
    PC_ENTER(pc);
    /* The callbacks stay: the close reaches the caller as dataChannel. */
    if (pc->dc >= 0) rtcClose(pc->dc);
    PC_LEAVE(ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* Audio                                                                */
/* ------------------------------------------------------------------ */

/* An rtc-ma capturer or player on `dev` (NULL: the default). */
static void *new_side(int capture, const char *dev)
{
    if (FAULT(F_NO_DEVICE)) return NULL;
    if (capture) {
        RtcmaCapturerConfig c = { 0, dev, 0 };
        return rtcma_capturer_new(&c);
    }
    RtcmaPlayerConfig c = { 0, dev, 0 };
    return rtcma_player_new(&c);
}

/* A side of rtc-ma on device `id`, or its default when `id` will not open
 * (deviceFallback); *opened the id that did, "" the default. NULL when not
 * even the default opens. */
static void *open_device(another_rtc_pc *pc, another_rtc_device_kind kind, const char *id,
                         const char **opened)
{
    int capture = kind == ANOTHER_RTC_DEVICE_CAPTURE;
    const char *dev = empty(id) ? NULL : id;
    void *h = new_side(capture, dev);
    *opened = dev ? dev : "";
    if (h || !dev) return h;
    *opened = "";
    h = new_side(capture, NULL);
    if (h) {
        char why[384];
        snprintf(why, sizeof(why), "the %s device %s does not open", another_rtc_device_kind_name(kind), id);
        emit_fallback(pc, kind, id, why);
    }
    return h;
}

/* rtc-ma, from its device's or its watchdog's thread: a side's device
 * stopped by itself. */
static void cb_capture_stopped(void *user, const char *reason)
{ raw_push(user, IT_AUDIO_STOPPED, -1, ANOTHER_RTC_DEVICE_CAPTURE, reason, NULL); }
static void cb_playback_stopped(void *user, const char *reason)
{ raw_push(user, IT_AUDIO_STOPPED, -1, ANOTHER_RTC_DEVICE_PLAYBACK, reason, NULL); }

/* The id a side has open, after it opened or moved. */
static void set_side_id(another_rtc_pc *pc, int capture, const char *id)
{
    char **at = capture ? &pc->cap_id : &pc->play_id;
    free(*at);
    *at = xstrdup(id ? id : "");   /* none: said as the default */
}

/* Open, attach, start and level one side at the volume last asked for that
 * kind, its loss reported (cb_*_stopped). 0, or -1 (the device: *why), or
 * -2 (the attach: the track is broken). */
static int open_side(another_rtc_pc *pc, another_rtc_device_kind kind, const char *id, char *why, size_t whylen)
{
    int capture = kind == ANOTHER_RTC_DEVICE_CAPTURE;
    const char *which = capture ? "capturer" : "player";
    const char *opened = "";
    void *h = open_device(pc, kind, id, &opened);
    if (!h) {
        snprintf(why, whylen, "no %s device opens", another_rtc_device_kind_name(kind));
        return -1;
    }
    int rc = capture ? rtcma_capturer_attach(h, pc->audio_tr) : rtcma_player_attach(h, pc->audio_tr);
    if (rc != 0) {
        if (capture) rtcma_capturer_destroy(h); else rtcma_player_destroy(h);
        snprintf(why, whylen, "%s attach failed", which);
        return -2;
    }
    /* Before the start, so no loss goes unheard; a watchdog that will not
     * start leaves miniaudio's own notifications. */
    void *tag = (void *)pc->tag;
    if ((capture ? rtcma_capturer_set_stopped_callback(h, cb_capture_stopped, tag)
                 : rtcma_player_set_stopped_callback(h, cb_playback_stopped, tag)) != 0)
        flog(ANOTHER_RTC_LOG_WARNING, "pc %s: the %s's watchdog did not start", pc->id, which);
    rc = FAULT(F_START) ? -1 : capture ? rtcma_capturer_start(h) : rtcma_player_start(h);
    if (rc != 0) {
        if (capture) rtcma_capturer_destroy(h); else rtcma_player_destroy(h);
        snprintf(why, whylen, "%s start failed", which);
        return -1;
    }
    set_side_id(pc, capture, opened);
    if (capture) {
        rtcma_capturer_set_volume(h, pc->vol_cap);
        pc->cap = h;
    } else {
        rtcma_player_set_volume(h, pc->vol_play);
        pc->play = h;
    }
    return 0;
}

int another_rtc_attach_audio(another_rtc_pc *pc, const char *track, const another_rtc_audio_options *options)
{
    static const another_rtc_audio_options defaults = ANOTHER_RTC_AUDIO_OPTIONS_INIT;
    const another_rtc_audio_options *o = options ? options : &defaults;
    if (empty(track)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (pc->audio) PC_LEAVE(ANOTHER_RTC_OK);
    int tr = track_find(pc, track);
    if (tr < 0) {
        char why[300];
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachAudio", why, 1, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    pc->audio = 1;
    pc->audio_tr = tr;
    pc->vol_cap = o->input_volume;
    pc->vol_play = o->output_volume;
    /* A device id this backend cannot open falls back to the default; a side
     * not even the default opens is left closed and advisory, and the call
     * goes on with the other; only a track that will not attach is fatal. */
    char why[2][128];
    int bad[2] = { 0, 0 };
    for (int i = 0; i < 2; i++) {
        another_rtc_device_kind kind = i == 0 ? ANOTHER_RTC_DEVICE_CAPTURE : ANOTHER_RTC_DEVICE_PLAYBACK;
        int rc = open_side(pc, kind, i == 0 ? o->input : o->output, why[i], sizeof(why[i]));
        if (rc == -2) {
            drop_audio(pc);
            emit_error(pc, "attachAudio", why[i], 1, ANOTHER_RTC_DEVICE_NONE, NULL);
            PC_LEAVE(ANOTHER_RTC_OK);
        }
        bad[i] = rc != 0;
    }
    for (int i = 0; i < 2; i++)
        if (bad[i])
            emit_error(pc, "attachAudio", why[i], 0,
                       i == 0 ? ANOTHER_RTC_DEVICE_CAPTURE : ANOTHER_RTC_DEVICE_PLAYBACK, NULL);
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_set_audio_device(another_rtc_pc *pc, another_rtc_device_kind kind, const char *id)
{
    if (kind != ANOTHER_RTC_DEVICE_CAPTURE && kind != ANOTHER_RTC_DEVICE_PLAYBACK) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (!pc->audio) PC_LEAVE(ANOTHER_RTC_OK);
    int capture = kind == ANOTHER_RTC_DEVICE_CAPTURE;
    void *dev = capture ? (void *)pc->cap : (void *)pc->play;
    char why[128];
    int rc;
    if (!dev) {
        /* Left closed at attach: opened now. */
        rc = open_side(pc, kind, id, why, sizeof(why));
    } else {
        /* Reopened on the new device; the old one stays when that fails. */
        rc = capture ? rtcma_capturer_reopen(dev, empty(id) ? NULL : id)
                     : rtcma_player_reopen(dev, empty(id) ? NULL : id);
        snprintf(why, sizeof(why), "the %s device %s does not open",
                 another_rtc_device_kind_name(kind), empty(id) ? "(default)" : id);
        if (rc == 0) set_side_id(pc, capture, empty(id) ? "" : id);
    }
    if (rc != 0) emit_error(pc, "setAudioDevice", why, 0, kind, NULL);
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_set_audio_volume(another_rtc_pc *pc, another_rtc_device_kind kind, float volume)
{
    if (kind != ANOTHER_RTC_DEVICE_CAPTURE && kind != ANOTHER_RTC_DEVICE_PLAYBACK) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (!pc->audio) PC_LEAVE(ANOTHER_RTC_OK);
    int capture = kind == ANOTHER_RTC_DEVICE_CAPTURE;
    /* Kept for a side not open yet, which open_side levels when it opens. */
    if (capture) pc->vol_cap = volume; else pc->vol_play = volume;
    void *dev = capture ? (void *)pc->cap : (void *)pc->play;
    if (!dev) PC_LEAVE(ANOTHER_RTC_OK);
    /* rtc-ma changes the mixer factor atomically, with no clicks, and
     * refuses an out-of-range or NaN value. */
    int rc = capture ? rtcma_capturer_set_volume(dev, volume) : rtcma_player_set_volume(dev, volume);
    if (rc != 0) {
        char why[96];
        snprintf(why, sizeof(why), "volume %g is not in 0..1", (double)volume);
        emit_error(pc, "setAudioVolume", why, 0, kind, NULL);
    }
    PC_LEAVE(ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* Video                                                                */
/* ------------------------------------------------------------------ */

/* Open camera `id` on the sender, else the default, else `keep` (the one
 * it had); deviceFallback when it is not `id` that opened. 0, or -1 with
 * no camera open. */
static int open_camera(another_rtc_pc *pc, const char *id, const char *keep)
{
    char why[384];
    const char *got = NULL;
    if (rtcmv_sender_reopen(pc->vsend, empty(id) ? "" : id) == 0) got = empty(id) ? "" : id;
    else if (!empty(id) && rtcmv_sender_reopen(pc->vsend, "") == 0) got = "";
    else if (keep && strcmp(keep, empty(id) ? "" : id) != 0 && rtcmv_sender_reopen(pc->vsend, keep) == 0) got = keep;
    char *d = got ? xstrdup(got) : NULL;
    free(pc->vdev);
    pc->vdev = d;
    if (!got) return -1;
    if (got != id && !(empty(id) && empty(got))) {
        snprintf(why, sizeof(why), "camera %s does not open", empty(id) ? "(default)" : id);
        emit_fallback(pc, ANOTHER_RTC_DEVICE_CAMERA, id, why);
    }
    return 0;
}

/* Camera -> VP8 -> RTP, the camera also to a preview stream. */
int another_rtc_attach_video_sender(another_rtc_pc *pc, const char *track, const char *device_id)
{
    if (empty(track)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (pc->no_video) PC_LEAVE(ANOTHER_RTC_E_STATE);
    if (pc->vsend) PC_LEAVE(ANOTHER_RTC_OK);
    int tr = track_find(pc, track);
    char why[300];
    if (tr < 0) {
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachVideoSender", why, 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    int pt;
    if (rtcGetTrackPayloadTypesForCodec(tr, "VP8", &pt, 1) <= 0) {
        snprintf(why, sizeof(why), "no VP8 on track %s", track);
        emit_error(pc, "attachVideoSender", why, 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    RtcmvSenderConfig c;
    memset(&c, 0, sizeof(c));
    c.want_preview = 1;
    c.stream_dir = b->frame_dir;
    RtcmvSender *s = FAULT(F_SENDER_NEW) ? NULL : rtcmv_sender_new(&c);
    if (!s) {
        emit_error(pc, "attachVideoSender", "rtcmv_sender_new failed", 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    pc->vsend = s;
    /* The camera opens before the attach, which opens none of its own then:
     * once, and knowing whether it did. The attach cannot fail now: the
     * track has VP8, and the sender is new. */
    int cam = open_camera(pc, device_id, NULL);
    rtcmv_sender_attach(s, tr);
    if (cam != 0)
        emit_error(pc, "attachVideoSender", "no camera opens", 0, ANOTHER_RTC_DEVICE_NONE, NULL);
    rtcmv_sender_start(s);
    const char *pv = rtcmv_sender_preview_stream(s);
    if (pv) emit_video_channel(pc, track, ANOTHER_RTC_VIDEO_PREVIEW, tr, pv);
    PC_LEAVE(ANOTHER_RTC_OK);
}

/* RTP -> VP8 -> I420 into a frame stream the front end connects to. */
int another_rtc_attach_video_receiver(another_rtc_pc *pc, const char *track)
{
    if (empty(track)) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    if (pc->no_video) PC_LEAVE(ANOTHER_RTC_E_STATE);
    if (pc->vrecv) PC_LEAVE(ANOTHER_RTC_OK);
    int tr = track_find(pc, track);
    char why[300];
    if (tr < 0) {
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachVideoReceiver", why, 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    RtcmvReceiverConfig c = { b->frame_dir };
    RtcmvReceiver *r = FAULT(F_RECV_NEW) ? NULL : rtcmv_receiver_new(&c);
    if (!r || FAULT(F_RECV_ATTACH) || rtcmv_receiver_attach(r, tr) != 0) {
        rtcmv_receiver_destroy(r);
        snprintf(why, sizeof(why), "no receiver on track %s", track);
        emit_error(pc, "attachVideoReceiver", why, 0, ANOTHER_RTC_DEVICE_NONE, NULL);
        PC_LEAVE(ANOTHER_RTC_OK);
    }
    rtcmv_receiver_start(r);
    pc->vrecv = r;
    emit_video_channel(pc, track, ANOTHER_RTC_VIDEO_INCOMING, tr, rtcmv_receiver_stream(r));
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_set_video_enabled(another_rtc_pc *pc, int on)
{
    PC_ENTER(pc);
    if (pc->vsend) rtcmv_sender_set_enabled(pc->vsend, on ? 1 : 0);
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_set_video_device(another_rtc_pc *pc, const char *id)
{
    PC_ENTER(pc);
    if (!pc->vsend) PC_LEAVE(ANOTHER_RTC_OK);
    char *keep = pc->vdev ? xstrdup(pc->vdev) : NULL;
    if (pc->vdev && !keep) PC_LEAVE(ANOTHER_RTC_E_NOMEM);
    if (open_camera(pc, id, keep) != 0)
        emit_error(pc, "setVideoDevice", "no camera opens", 0, ANOTHER_RTC_DEVICE_NONE, NULL);
    free(keep);
    PC_LEAVE(ANOTHER_RTC_OK);
}

int another_rtc_open_preview(another_rtc_backend *b, const char *name, const char *device_id, void *user)
{
    (void)device_id;
    (void)user;
    if (!b || empty(name)) return ANOTHER_RTC_E_INVALID;
    return ANOTHER_RTC_E_UNSUPPORTED;
}

int another_rtc_close_preview(another_rtc_backend *b, const char *name)
{
    if (!b || empty(name)) return ANOTHER_RTC_E_INVALID;
    return ANOTHER_RTC_E_UNSUPPORTED;
}

/* ------------------------------------------------------------------ */
/* Devices                                                              */
/* ------------------------------------------------------------------ */

/* One allocation: the array, then its strings. */
typedef struct { another_rtc_device_kind kind; const char *id; const char *name; int is_default; int facing; } dev_in;

static int devices_out(const dev_in *in, size_t n, another_rtc_device **out, size_t *count)
{
    size_t bytes = n * sizeof(another_rtc_device) + 1;
    for (size_t i = 0; i < n; i++) bytes += strlen(in[i].id) + strlen(in[i].name) + 2;
    another_rtc_device *d = xmalloc(bytes);
    if (!d) return ANOTHER_RTC_E_NOMEM;
    char *p = (char *)(d + n);
    for (size_t i = 0; i < n; i++) {
        d[i].kind = in[i].kind;
        d[i].is_default = in[i].is_default;
        d[i].facing = in[i].facing;
        d[i].id = strcpy(p, in[i].id);
        p += strlen(p) + 1;
        d[i].name = strcpy(p, in[i].name);
        p += strlen(p) + 1;
    }
    *out = d;
    *count = n;
    return ANOTHER_RTC_OK;
}

int another_rtc_enumerate_audio_devices(another_rtc_backend *b, another_rtc_device **out, size_t *count)
{
    if (!b || !out || !count) return ANOTHER_RTC_E_INVALID;
    *out = NULL;
    *count = 0;
    RtcmaDeviceList l;
    if (FAULT(F_ENUM_AUDIO) || rtcma_enumerate_devices(&l) != 0) return ANOTHER_RTC_E_FAILURE;
    size_t n = (size_t)l.capture_count + (size_t)l.playback_count;
    dev_in *in = xcalloc(n * sizeof(*in) + 1);
    int rc = ANOTHER_RTC_E_NOMEM;
    if (in) {
        size_t k = 0;
        for (int i = 0; i < l.capture_count; i++, k++) {
            in[k] = (dev_in){ ANOTHER_RTC_DEVICE_CAPTURE, l.capture[i].id ? l.capture[i].id : "",
                              l.capture[i].name, l.capture[i].is_default, 0 };
        }
        for (int i = 0; i < l.playback_count; i++, k++) {
            in[k] = (dev_in){ ANOTHER_RTC_DEVICE_PLAYBACK, l.playback[i].id ? l.playback[i].id : "",
                              l.playback[i].name, l.playback[i].is_default, 0 };
        }
        rc = devices_out(in, n, out, count);
        free(in);
    }
    rtcma_device_list_free(&l);
    return rc;
}

int another_rtc_enumerate_cameras(another_rtc_backend *b, another_rtc_device **out, size_t *count)
{
    if (!b || !out || !count) return ANOTHER_RTC_E_INVALID;
    *out = NULL;
    *count = 0;
    RtcmvCameraList l;
    if (FAULT(F_ENUM_CAMS) || rtcmv_enumerate_cameras(&l) < 0) return ANOTHER_RTC_E_FAILURE;
    dev_in *in = xcalloc((size_t)l.count * sizeof(*in) + 1);
    int rc = ANOTHER_RTC_E_NOMEM;
    if (in) {
        for (int i = 0; i < l.count; i++)
            in[i] = (dev_in){ ANOTHER_RTC_DEVICE_CAMERA, l.items[i].id ? l.items[i].id : "",
                              l.items[i].name, 0, l.items[i].facing };
        rc = devices_out(in, (size_t)l.count, out, count);
        free(in);
    }
    rtcmv_camera_list_free(&l);
    return rc;
}

/* ------------------------------------------------------------------ */
/* Stats                                                                */
/* ------------------------------------------------------------------ */

int another_rtc_pc_stats(another_rtc_pc *pc, another_rtc_stats *out, size_t size)
{
    if (!out || size == 0) return ANOTHER_RTC_E_INVALID;
    PC_ENTER(pc);
    another_rtc_stats s;
    memset(&s, 0, sizeof(s));
    s.connection_state = pc->cs;
    s.gathering_state = pc->gs;
    s.signaling_state = pc->ss;
    if (rtcGetSelectedCandidatePair(pc->pc, s.local_candidate, sizeof(s.local_candidate),
                                    s.remote_candidate, sizeof(s.remote_candidate)) < 0)
        s.local_candidate[0] = s.remote_candidate[0] = 0;
    if (rtcGetLocalAddress(pc->pc, s.local_address, sizeof(s.local_address)) < 0) s.local_address[0] = 0;
    if (rtcGetRemoteAddress(pc->pc, s.remote_address, sizeof(s.remote_address)) < 0) s.remote_address[0] = 0;
    s.tracks = pc->ntracks;
    /* Open and running: a side whose device was lost is 0 until it is
     * brought back (deviceLost). */
    s.audio_capture = pc->cap != NULL && rtcma_capturer_running(pc->cap);
    s.audio_playback = pc->play != NULL && rtcma_player_running(pc->play);
    s.video_sender = pc->vsend != NULL;
    s.video_receiver = pc->vrecv != NULL;
    if (pc->dc >= 0) {
        s.data_open = rtcIsOpen(pc->dc);
        int n = rtcGetBufferedAmount(pc->dc);
        s.buffered_amount = n > 0 ? (size_t)n : 0;
    }
    s.data_messages_sent = pc->dmsg_tx;
    s.data_bytes_sent = pc->dbytes_tx;
    s.data_messages_received = pc->dmsg_rx;
    s.data_bytes_received = pc->dbytes_rx;
    s.rtp_packets_sent = s.rtp_bytes_sent = -1;
    s.rtp_packets_received = s.rtp_bytes_received = -1;
    memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
    PC_LEAVE(ANOTHER_RTC_OK);
}
