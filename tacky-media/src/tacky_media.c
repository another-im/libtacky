/* tacky_media.c -- tacky_media.h over libdatachannel's C API, rtc-ma and rtc-mv.
 *
 * The m-lines, payload types and SSRC announcements, the pre-added tracks for
 * a multi-line offer, the device fallback, the data-channel pacing and the
 * teardown order are those of the host-side adapter this was ported from,
 * which bound the same engines from a scripting language; what that adapter
 * got from its host's event loop -- libdatachannel's callbacks arriving on
 * one thread, an idle callback -- is the backend's queue, common.c's arq,
 * which the libwebrtc implementation of tacky_media.h shares (common.h).
 *
 * Threads. libdatachannel calls back on its own threads. Those callbacks
 * only copy what they were given into an item and append it to the
 * backend's queue; they never take the backend's lock and never touch a pc.
 * They find the backend through the registry: the user pointer of every
 * libdatachannel pc and data channel of ours is a tag (a number, never a
 * pointer), looked up under the registry lock, and a pc's tag leaves the
 * registry before the pc is torn down, so a late callback finds nothing.
 * tacky_media_poll (or the event thread) takes the queue, turns each item into
 * its events under the backend's lock (the one step that reads and changes
 * the pc), and delivers them with no lock
 * held but the delivery lock, which tacky_media_close_peer from another thread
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
 * host that does not poll is bounded by those two, per channel: 1024
 * messages plus 1 MiB, nothing dropped. In bytes that is the peer's
 * message size times 1024: 16 MiB for the 16 KiB chunks of
 * TACKY_MEDIA_DATA_CHUNK, which the clients we know send, and 256 MiB for
 * a peer sending the largest message libdatachannel takes (its local
 * max-message-size, 256 KiB). Advertising a smaller max-message-size would
 * cap it, at the cost of refusing a peer whose chunks are larger.
 * Switching to pull mode only past a cap, the other way to do it, would
 * have to clear the message callback from inside that callback, which
 * destroys libdatachannel's std::function while it runs. */

#define _GNU_SOURCE
#include "tacky_media.h"
#include "common.h"
#include "audio_recover.h"

#include <rtc/rtc.h>
#include "rtcma.h"
#include "rtcmv.h"

#include <ctype.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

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
/* Test seams (TACKY_MEDIA_TESTING, the test build only)                      */
/* ------------------------------------------------------------------ */

/* The seams themselves (tacky_media_test_alloc_fail, FAULT) are in common.h. */
#ifdef TACKY_MEDIA_TESTING
static void *xmalloc(size_t n)
{
    int k = atomic_load(&tacky_media_test_alloc_fail);
    if (k > 0 && atomic_fetch_sub(&tacky_media_test_alloc_fail, 1) == 1) return NULL;
    return malloc(n);
}
#else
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
/* Logging (process-wide, as the engines' loggers are)                  */
/* ------------------------------------------------------------------ */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static tacky_media_log_fn    g_log_fn;
static void           *g_log_user;
static tacky_media_backend  *g_log_owner;
/* Every open backend, newest first (log_next), for the one the sink passes
 * to when its owner closes: the newest other opened with an on_log. */
static tacky_media_backend  *g_log_backends;
/* Written under g_log_lock, read without it first: a line above the level
 * (most of them) never takes the lock. */
static _Atomic int     g_log_level;
static int             g_ldc_logger;   /* libdatachannel's logger is ours */
/* The last error libdatachannel logged on this thread: its C API returns a
 * bare code, and says why only in the log. Redacted (ar_redact): it becomes
 * an error event's reason. */
static _Thread_local char t_ldc_error[256];

/* Every line is redacted (ar_redact: ICE passwords, TURN credentials) and
 * formatted before the lock; only the sink's call is under it, which is
 * what makes tacky_media_close wait for a line in progress before its
 * caller frees what the sink writes to. */
static void log_line(int level, const char *prefix, const char *msg)
{
    if (level <= 0 || level > atomic_load(&g_log_level)) return;
    char buf[1024];
    size_t p = (size_t)snprintf(buf, sizeof(buf) / 2, "%s", prefix);
    if (p >= sizeof(buf) / 2) p = sizeof(buf) / 2 - 1;
    ar_redact(msg, buf + p, sizeof(buf) - p);   /* the whole text, then cut */
    pthread_mutex_lock(&g_log_lock);
    if (g_log_fn && level <= atomic_load(&g_log_level))
        g_log_fn(g_log_user, (tacky_media_log_level)level, buf);
    pthread_mutex_unlock(&g_log_lock);
}

static void flog(int level, const char *fmt, ...)
{
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    log_line(level, "datachannel: ", buf);
}

static void RTC_API ldc_log(rtcLogLevel level, const char *message)
{
    if (level <= RTC_LOG_ERROR) {
        /* plog's "function@line: text": the text is the reason. */
        const char *m = strstr(message, ": ");
        ar_redact(m ? m + 2 : message, t_ldc_error, sizeof(t_ldc_error));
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
    int ldc = level < TACKY_MEDIA_LOG_ERROR ? TACKY_MEDIA_LOG_ERROR : level;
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

struct tacky_media_pc {
    tacky_media_pc      *next;      /* every pc of the backend, live or closed */
    tacky_media_backend *b;
    char          *id;
    void          *user;
    uintptr_t      tag;
    int            pc;        /* libdatachannel's id */
    _Atomic int    closed;
    int            data;
    tacky_media_role     role;
    int            no_video;
    int            relay_only;
    unsigned       remote_cands;  /* the peer's candidates taken (TM_MAX_REMOTE_CANDIDATES) */
    track_ent     *tracks;
    size_t         ntracks, captracks;
    /* audio: rtc-ma puts both ends on one track */
    int            audio;
    int            audio_tr;
    RtcmaCapturer *cap;
    RtcmaPlayer   *play;
    char          *cap_id, *play_id;  /* the device each side has open, "" the default */
    float          vol_cap, vol_play;
    tm_ar          ar[2];         /* the restarts of a side that stopped: [0] capture, [1] playback */
    char          *lost_why[2];   /* why rtc-ma said it stopped, for deviceLost */
    /* video */
    RtcmvSender   *vsend;
    char          *vdev;      /* the camera the sender has open, or opens when video is on, "" the default */
    char          *vname;     /* its track, for the preview's videoChannel */
    int            vtr;
    int            voff;      /* tacky_media_set_video_enabled's last word: off, no camera held */
    RtcmvReceiver *vrecv;
    /* the data channel */
    int            dc;
    char          *dc_label;
    int            dc_open_said;
    int            low_pending;
    int64_t        dmsg_tx, dbytes_tx, dmsg_rx, dbytes_rx;
    /* what the events said */
    tacky_media_connection_state cs;
    tacky_media_gathering_state  gs;
    tacky_media_signaling_state  ss;
};

struct tacky_media_backend {
    tacky_media_config    cfg;
    char           *frame_dir;     /* "" for the default */
    pthread_mutex_t lock;          /* ops and items -> events */
    arq             q;             /* items, from any thread (common.c) */
    tacky_media_pc       *pcs;
    size_t          live;
    uint64_t        rng;
    tacky_media_backend *log_next; /* g_log_backends (g_log_lock) */
    /* The audio watch (audio_recover.h): a thread of the backend's own,
     * started by the first attachAudio, that looks every TM_AR_TICK_MS
     * while a pc has audio and sleeps while none has. aw_lock is a leaf
     * (taken under `lock`, never held while the watch takes `lock`). */
    pthread_mutex_t aw_lock;
    pthread_cond_t  aw_cond;
    pthread_t       aw_thread;
    int             aw_on, aw_quit, aw_active, aw_kick;
};

/* ------------------------------------------------------------------ */
/* Items                                                                */
/* ------------------------------------------------------------------ */

enum {
    IT_EVENT = 0,        /* built by an op: ev[0] is ready */
    IT_LOCAL_DESC, IT_CANDIDATE, IT_GATHERING, IT_STATE, IT_SIGNALING, IT_TRACK,
    IT_DATA_CHANNEL, IT_DC_OPEN, IT_DC_CLOSED, IT_DC_ERROR, IT_DC_AVAILABLE, IT_DC_LOW,
    IT_MAYBE_LOW,        /* once the queue is next taken: is the buffer still low? */
    IT_AUDIO_STOPPED,    /* rtc-ma: a side's device stopped by itself (ival: the kind) */
    IT_CAMERA_LOST       /* rtc-mv: the sender's camera stopped by itself */
};

#define ITEM_STRS 8

struct item {
    arq_node    n;       /* first: the queue's link */
    int         kind;
    tacky_media_pc   *pc;
    int         id;      /* the track or data channel it is about */
    int         ival;    /* a state */
    char       *s1, *s2;
    uint8_t    *bytes;
    size_t      size;
    tacky_media_event ev[2];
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

/* ------------------------------------------------------------------ */
/* The registry: libdatachannel's user pointers -> pcs                  */
/* ------------------------------------------------------------------ */

typedef struct { uintptr_t tag; tacky_media_pc *pc; } reg_ent;
static pthread_mutex_t g_reg_lock = PTHREAD_MUTEX_INITIALIZER;
static reg_ent  *g_reg;
static size_t    g_reg_n, g_reg_cap;
static uintptr_t g_reg_next = 1;

static int reg_add(tacky_media_pc *pc)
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
            arq_push(&it->pc->b->q, &it->n);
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
    rtcSetBufferedAmountLowThreshold(dc, TACKY_MEDIA_DATA_LOW);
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

/* A peer's channel on a pc that is not a data pc (a call's): deleted as it
 * arrives. With no callback libdatachannel parks it unread, and once its
 * receive queue (1024 messages) is full the SCTP thread pushing into it
 * blocks -- one of the process-wide pool's threads, for good: closing the
 * channel does not stop that queue, only deleting it does, and the pc's
 * teardown would wait on that thread too. */
static void RTC_API cb_data_channel_refused(int pc, int dc, void *ptr)
{
    (void)pc;
    (void)ptr;
    flog(TACKY_MEDIA_LOG_WARNING, "a peer's data channel on a pc that is not a data pc: deleted");
    dc_destroy(dc);
}

#ifdef TACKY_MEDIA_TESTING
/* What libdatachannel does when the pc's channel fails, which a test cannot
 * make it do. */
TACKY_MEDIA_API void tacky_media_test_dc_error(tacky_media_pc *pc, const char *reason)
{
    cb_dc_error(pc->dc, reason, (void *)pc->tag);
}

/* The bytes of data messages in the backend's queue (none since M1: they
 * wait in libdatachannel), and what libdatachannel holds for the pc's
 * channel (-1: no channel). */
TACKY_MEDIA_API size_t tacky_media_test_queued_bytes(tacky_media_backend *b)
{
    size_t n = 0;
    pthread_mutex_lock(&b->q.lock);
    for (arq_node *i = b->q.head; i; i = i->next) n += ((item *)i)->size;
    pthread_mutex_unlock(&b->q.lock);
    return n;
}

TACKY_MEDIA_API long tacky_media_test_dc_pending(tacky_media_pc *pc)
{
    pthread_mutex_lock(&pc->b->lock);
    long n = pc->dc >= 0 ? (long)rtcGetAvailableAmount(pc->dc) : -1;
    pthread_mutex_unlock(&pc->b->lock);
    return n;
}

#endif

/* How long a restarted side must run on to be back (audio_recover.h): rtc-ma's
 * stall window and a second. */
static _Atomic int64_t g_ar_confirm_ms = RTCMA_DEVICE_STALL_MS + 1000;

#ifdef TACKY_MEDIA_TESTING
/* The audio watch's confirm window; 0: the default. */
TACKY_MEDIA_API void tacky_media_test_audio_recover(int confirm_ms)
{
    atomic_store(&g_ar_confirm_ms, confirm_ms > 0 ? (int64_t)confirm_ms : (int64_t)RTCMA_DEVICE_STALL_MS + 1000);
}

static void set_side_id(tacky_media_pc *pc, int capture, const char *id);

/* The id a side has open, as if it had opened `id`: a pinned device that
 * has gone away since, for the watch's fallback to the default. */
TACKY_MEDIA_API void tacky_media_test_audio_pin(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id)
{
    pthread_mutex_lock(&pc->b->lock);
    set_side_id(pc, kind == TACKY_MEDIA_DEVICE_CAPTURE, id);
    pthread_mutex_unlock(&pc->b->lock);
}

/* A pc's rtc-ma capturer (CAPTURE) or player (PLAYBACK), for rtc-ma's
 * seams; NULL when that side is not open. */
TACKY_MEDIA_API void *tacky_media_test_audio_side(tacky_media_pc *pc, tacky_media_device_kind kind)
{
    pthread_mutex_lock(&pc->b->lock);
    void *h = kind == TACKY_MEDIA_DEVICE_CAPTURE ? (void *)pc->cap : (void *)pc->play;
    pthread_mutex_unlock(&pc->b->lock);
    return h;
}
#endif

/* ------------------------------------------------------------------ */
/* Events made by the ops                                               */
/* ------------------------------------------------------------------ */

static item *ev_new(tacky_media_pc *pc, tacky_media_event_type type)
{
    item *it = xcalloc(sizeof(*it));
    if (!it) return NULL;
    it->kind = IT_EVENT;
    it->pc = pc;
    it->nev = 1;
    it->ev[0].type = type;
    return it;
}

/* Queue it, or with `list` keep it for arq_insert. One that could not be
 * made whole is dropped and said in the log. */
static void ev_queue(item *it, arq_node **list)
{
    if (!it) { flog(TACKY_MEDIA_LOG_ERROR, "out of memory: an event is lost"); return; }
    if (it->oom) {
        flog(TACKY_MEDIA_LOG_ERROR, "out of memory: a %s event of %s is lost",
             tacky_media_event_type_name(it->ev[0].type), it->pc->id);
        item_free(it);
        return;
    }
    if (list) {
        it->n.next = NULL;
        while (*list) list = &(*list)->next;
        *list = &it->n;
    } else {
        arq_push(&it->pc->b->q, &it->n);
    }
}

static void emit_error(tacky_media_pc *pc, const char *op, const char *reason, int fatal,
                       tacky_media_device_kind kind, const char *sdp_type)
{
    item *it = ev_new(pc, TACKY_MEDIA_EV_ERROR);
    if (it) {
        it->ev[0].u.error.op = item_str(it, op);
        it->ev[0].u.error.reason = item_str(it, reason);
        it->ev[0].u.error.fatal = fatal;
        it->ev[0].u.error.kind = kind;
        it->ev[0].u.error.sdp_type = item_str(it, sdp_type);
    }
    ev_queue(it, NULL);
}

static void emit_fallback(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id, const char *reason)
{
    item *it = ev_new(pc, TACKY_MEDIA_EV_DEVICE_FALLBACK);
    if (it) {
        it->ev[0].u.device_fallback.kind = kind;
        it->ev[0].u.device_fallback.id = item_str(it, id ? id : "");
        it->ev[0].u.device_fallback.reason = item_str(it, reason);
    }
    ev_queue(it, NULL);
}

static void emit_video_channel(tacky_media_pc *pc, const char *track, tacky_media_video_direction dir,
                               int tr, const char *stream)
{
    char mid[64] = "";
    if (rtcGetTrackMid(tr, mid, sizeof(mid)) < 0) snprintf(mid, sizeof(mid), "%s", MID_VIDEO);
    item *it = ev_new(pc, TACKY_MEDIA_EV_VIDEO_CHANNEL);
    if (it) {
        it->ev[0].u.video_channel.track = item_str(it, track);
        it->ev[0].u.video_channel.direction = dir;
        it->ev[0].u.video_channel.mid = item_str(it, mid);
        it->ev[0].u.video_channel.channel.kind = TACKY_MEDIA_CHANNEL_STREAM;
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
 * "SDP sanitization"): TACKY_MEDIA_FLAG_SANITIZE_SDP. NULL when out of memory. */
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

static uint32_t new_ssrc(tacky_media_backend *b)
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
static char *media_desc(tacky_media_backend *b, const char *kind, const char *mid, const char *dir,
                        int pt, const char *codec_lines)
{
    sbuf s = {0};
    sb_fmt(&s, "%s 9 UDP/TLS/RTP/SAVPF %d\r\na=mid:%s\r\na=%s\r\n", kind, pt, mid, dir);
    sb_str(&s, codec_lines);
    sb_fmt(&s, "a=ssrc:%u cname:tacky-media", new_ssrc(b));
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
            /* An RTP payload type is 7 bits: one past 127 is no codec of
             * this line, and the search goes on. */
            if (digits && v <= 127 && i < n && l[i] == ' ' && ci_prefix(l + i + 1, n - i - 1, codec)) s->pt = v;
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

/* The most m-lines a remote description may carry. A call is one audio and
 * one video line, a data pc one application line; the cap is far above
 * any of those and keeps an offer from making a track and an event per
 * line by the thousand, each line's mid checked against every track
 * (have_mid), under the backend's lock. */
#define TM_MAX_MLINES 64
/* The most candidates of the peer's one pc takes (tacky_media.h). */
#define TM_MAX_REMOTE_CANDIDATES 256
/* The longest ICE server URL a pc takes: libdatachannel parses each with a
 * std::regex, whose recursion grows with the input. */
#define TM_MAX_ICE_URL 1024

static size_t count_mlines(const char *sdp)
{
    size_t n, k = 0;
    const char *after, *l;
    for (const char *p = sdp; (l = next_line(p, &n, &after)); p = after)
        k += line_starts(l, n, "m=");
    return k;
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

static int track_find(tacky_media_pc *pc, const char *name)
{
    for (size_t i = 0; i < pc->ntracks; i++)
        if (strcmp(pc->tracks[i].name, name) == 0) return pc->tracks[i].tr;
    return -1;
}

static int track_add(tacky_media_pc *pc, const char *name, int tr)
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
static int have_mid(tacky_media_pc *pc, const char *mid)
{
    char m[128];
    for (size_t i = 0; i < pc->ntracks; i++)
        if (rtcGetTrackMid(pc->tracks[i].tr, m, sizeof(m)) >= 0 && strcmp(m, mid) == 0) return 1;
    return 0;
}

static item *track_event(tacky_media_pc *pc, int tr, int video, const char *mid)
{
    char name[16];
    snprintf(name, sizeof(name), "%d", tr);
    item *it = ev_new(pc, TACKY_MEDIA_EV_TRACK);
    if (it) {
        it->ev[0].u.track.track = item_str(it, name);
        it->ev[0].u.track.kind = video ? TACKY_MEDIA_VIDEO : TACKY_MEDIA_AUDIO;
        it->ev[0].u.track.mid = item_str(it, mid);
    }
    return it;
}

/* ------------------------------------------------------------------ */
/* Items -> events (under the backend's lock)                           */
/* ------------------------------------------------------------------ */

static void drop_dc(tacky_media_pc *pc);
static void item_orphan(item *it);

static void tr_track(tacky_media_pc *pc, item *it)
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
    if (FAULT(F_TRACK_OOM) || track_add(pc, name, it->id) != 0) {
        /* Not the pc's, so not pc_teardown's to delete. */
        item_orphan(it);
        it->oom = 1;
        return;
    }
    it->ev[0].type = TACKY_MEDIA_EV_TRACK;
    it->ev[0].u.track.track = item_str(it, name);
    it->ev[0].u.track.kind = video ? TACKY_MEDIA_VIDEO : TACKY_MEDIA_AUDIO;
    it->ev[0].u.track.mid = item_str(it, mid);
    it->nev = 1;
}

static void dc_open_events(tacky_media_pc *pc, item *it)
{
    if (pc->dc_open_said) return;
    pc->dc_open_said = 1;
    it->ev[0].type = TACKY_MEDIA_EV_DATA_CHANNEL;
    it->ev[0].u.data_channel.state = TACKY_MEDIA_DATA_OPEN;
    it->ev[0].u.data_channel.label = item_str(it, pc->dc_label);
    /* A sender that started waiting before the channel opened is released. */
    it->ev[1].type = TACKY_MEDIA_EV_DATA_LOW;
    it->nev = 2;
}

/* The peer's channel. One channel is the contract: one that arrives after
 * ours closed replaces it (the next transfer's), and a glare -- both sides
 * opened one -- keeps the lower SCTP stream id on both sides, the other
 * dropped quietly, as the libwebrtc implementation does (IncomingWins).
 * Closing one channel each, as this did, reset both streams and left none.
 * Ours with no stream yet loses, as there. */
static void tr_data_channel(tacky_media_pc *pc, item *it)
{
    int dc = it->id;
    int ours = pc->dc >= 0 && !rtcIsClosed(pc->dc) ? rtcGetDataChannelStream(pc->dc) : -1;
    if (ours >= 0 && ours < rtcGetDataChannelStream(dc)) {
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

static void aw_wake(tacky_media_backend *b);

/* A side's device stopped by itself (rtc-ma's stopped callback): the
 * headset unplugged, the stream killed or stalled, a resume from sleep.
 * Nothing to do if the side is gone or up again since (detached, reopened,
 * resumed). Else the reason is kept for deviceLost and the audio watch
 * looks now: it restarts the side (audio_recover.h), quietly the first
 * time, and says the loss (aw_lost) only when a restart did not bring it
 * back. */
static void tr_audio_stopped(tacky_media_backend *b, tacky_media_pc *pc, item *it)
{
    tacky_media_device_kind kind = (tacky_media_device_kind)it->ival;
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
    if (capture ? !pc->cap || rtcma_capturer_running(pc->cap)
                : !pc->play || rtcma_player_running(pc->play))
        return;
    const char *id = capture ? pc->cap_id : pc->play_id;
    if (!id) id = "";
    flog(TACKY_MEDIA_LOG_WARNING, "pc %s: the %s device %s stopped: %s", pc->id, tacky_media_device_kind_name(kind),
         *id ? id : "(default)", it->s1 ? it->s1 : "");
    char **why = &pc->lost_why[capture ? 0 : 1];
    if (it->s1) {
        free(*why);
        *why = xstrdup(it->s1);
    }
    aw_wake(b);
}

/* What an item that will never be translated holds of libdatachannel's: a
 * track or a channel the peer created, which only its translation makes
 * the pc's (and pc_teardown delete). Its pc closed before the item was
 * taken, or the backend closed with it queued: deleted here, or it would
 * live in libdatachannel's maps, its handler chains with it, for the life
 * of the process. Under the lock, or with nothing else left to run. */
static void item_orphan(item *it)
{
    if (it->kind == IT_TRACK && it->id >= 0) rtcDeleteTrack(it->id);
    else if (it->kind == IT_DATA_CHANNEL && it->id >= 0) dc_destroy(it->id);
    it->id = -1;
}

/* The video sender's camera stopped by itself (rtc-mv's on_camera_lost):
 * unplugged. Nothing to say if the sender is gone or has a camera again
 * since (tacky_media_set_video_device). A caller that knows deviceLost of
 * a camera (ABI 1.3) gets it; an older one the advisory error. */
static void tr_camera_lost(tacky_media_backend *b, tacky_media_pc *pc, item *it)
{
    if (!pc->vsend || !rtcmv_sender_camera_failed(pc->vsend)) return;
    const char *id = pc->vdev ? pc->vdev : "";
    char why[384];
    snprintf(why, sizeof(why), "the camera %s stopped: %s", *id ? id : "(default)",
             it->s1 ? it->s1 : "");
    flog(TACKY_MEDIA_LOG_WARNING, "pc %s: %s", pc->id, why);
    tacky_media_event *ev = &it->ev[0];
    if ((b->cfg.abi & 0xffffu) >= 3) {
        ev->type = TACKY_MEDIA_EV_DEVICE_LOST;
        ev->u.device_lost.kind = TACKY_MEDIA_DEVICE_CAMERA;
        ev->u.device_lost.id = item_str(it, id);
        ev->u.device_lost.reason = item_str(it, why);
    } else {
        ev->type = TACKY_MEDIA_EV_ERROR;
        ev->u.error.op = "attachVideoSender";
        ev->u.error.reason = item_str(it, why);
        ev->u.error.fatal = 0;
        ev->u.error.kind = TACKY_MEDIA_DEVICE_NONE;
    }
    it->nev = 1;
}

static void translate(tacky_media_backend *b, item *it)
{
    tacky_media_pc *pc = it->pc;
    tacky_media_event *ev = &it->ev[0];
    if (atomic_load(&pc->closed)) { item_orphan(it); it->nev = 0; return; }
    switch (it->kind) {
    case IT_EVENT:
        break;
    case IT_LOCAL_DESC:
        if (b->cfg.flags & TACKY_MEDIA_FLAG_SANITIZE_SDP) {
            char *clean = sanitize_sdp(it->s1);
            if (!clean) { it->oom = 1; break; }
            free(it->s1);
            it->s1 = clean;
        }
        ev->type = TACKY_MEDIA_EV_LOCAL_DESCRIPTION;
        ev->u.local_description.sdp = it->s1;
        ev->u.local_description.sdp_type = it->s2;
        it->nev = 1;
        break;
    case IT_CANDIDATE:
        /* SDP attribute form, as the API carries it; no mid is the bundle's
         * audio line. */
        ev->type = TACKY_MEDIA_EV_ICE_CANDIDATE;
        ev->u.ice_candidate.candidate = it->s1;
        ev->u.ice_candidate.mid = empty(it->s2) ? MID_AUDIO : it->s2;
        it->nev = 1;
        break;
    case IT_GATHERING:
        pc->gs = (tacky_media_gathering_state)it->ival;
        ev->type = TACKY_MEDIA_EV_GATHERING_STATE;
        ev->u.gathering_state.state = pc->gs;
        it->nev = 1;
        break;
    case IT_STATE:
        pc->cs = (tacky_media_connection_state)it->ival;
        ev->type = TACKY_MEDIA_EV_CONNECTION_STATE;
        ev->u.connection_state.state = pc->cs;
        it->nev = 1;
        break;
    case IT_SIGNALING:
        pc->ss = (tacky_media_signaling_state)it->ival;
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
    case IT_CAMERA_LOST:
        tr_camera_lost(b, pc, it);
        break;
    default:
        /* The rest is about the data channel, and only the current one. */
        if (pc->dc < 0 || (it->kind != IT_MAYBE_LOW && it->id != pc->dc)) break;
        switch (it->kind) {
        case IT_DC_OPEN:
            dc_open_events(pc, it);
            break;
        case IT_DC_CLOSED:
            ev->type = TACKY_MEDIA_EV_DATA_CHANNEL;
            ev->u.data_channel.state = TACKY_MEDIA_DATA_CLOSED;
            ev->u.data_channel.label = item_str(it, pc->dc_label);
            it->nev = 1;
            break;
        case IT_DC_ERROR:
            ev->type = TACKY_MEDIA_EV_ERROR;
            ev->u.error.op = "dataChannel";
            ev->u.error.reason = it->s1 ? it->s1 : "";
            ev->u.error.fatal = 1;
            it->nev = 1;
            break;
        case IT_DC_AVAILABLE:
            break;   /* dispatch pulls the messages */
        case IT_DC_LOW:
            ev->type = TACKY_MEDIA_EV_DATA_LOW;
            it->nev = 1;
            break;
        default: /* IT_MAYBE_LOW */
            pc->low_pending = 0;
            if (rtcGetBufferedAmount(pc->dc) <= TACKY_MEDIA_DATA_LOW) {
                ev->type = TACKY_MEDIA_EV_DATA_LOW;
                it->nev = 1;
            }
            break;
        }
    }
    if (it->oom || FAULT(F_EVENT_OOM)) {
        flog(TACKY_MEDIA_LOG_ERROR, "out of memory: an event of %s is lost", pc->id);
        it->nev = 0;
    }
    for (int i = 0; i < it->nev; i++) {
        it->ev[i].pc = pc->id;
        it->ev[i].peer = pc;
        it->ev[i].pc_user = pc->user;
    }
}

/* Deliver an item's events, none once its pc is closed. */
static int deliver(tacky_media_backend *b, item *it)
{
    int n = 0;
    arq_deliver_begin(&b->q);
    for (int i = 0; i < it->nev && !atomic_load(&it->pc->closed); i++) {
        b->cfg.on_event(b->cfg.user, &it->ev[i]);
        n++;
    }
    arq_deliver_end(&b->q);
    return n;
}

/* Data messages pulled per channel per round, at most: 1 MiB of 16 KiB
 * chunks (16 MiB of the largest a peer may send). A host slower than the wire still gets back to its loop, and
 * the rest waits in libdatachannel, holding the peer back. */
#define PULL_BUDGET 64

/* Pull the channel's messages again in a later round: libdatachannel's
 * available callback comes only when its queue was empty. */
static void dc_pull_later(tacky_media_pc *pc, int dc)
{
    item *it = xcalloc(sizeof(*it));
    if (!it) { flog(TACKY_MEDIA_LOG_ERROR, "out of memory: the data messages of %s wait", pc->id); return; }
    it->kind = IT_DC_AVAILABLE;
    it->pc = pc;
    it->id = dc;
    arq_push(&pc->b->q, &it->n);
}

/* The next message of channel `dc`, the pc's, out of libdatachannel as a
 * dataMessage item; NULL when none waits, the channel is not the pc's any
 * more, or (*oom) there is no memory for it, which leaves it waiting.
 * Under the lock. */
static item *dc_pull_one(tacky_media_pc *pc, int dc, int *oom)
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
    it->ev[0].type = TACKY_MEDIA_EV_DATA_MESSAGE;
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
static int dc_deliver_pulled(tacky_media_backend *b, tacky_media_pc *pc, int dc, int budget)
{
    int n = 0;
    for (int k = 0; budget <= 0 || k < budget; k++) {
        int oom = 0;
        pthread_mutex_lock(&b->lock);
        item *m = dc_pull_one(pc, dc, &oom);
        if (!m && oom) {
            flog(TACKY_MEDIA_LOG_ERROR, "out of memory: a data message of %s waits", pc->id);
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
static int dispatch(void *owner, arq_node *list)
{
    tacky_media_backend *b = owner;
    int n = 0;
    while (list) {
        item *it = (item *)list;
        list = list->next;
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

/* ------------------------------------------------------------------ */
/* The backend                                                          */
/* ------------------------------------------------------------------ */

static uint32_t caps_of(const tacky_media_backend *b)
{
    uint32_t c = TACKY_MEDIA_CAP_AUDIO_DEVICES | TACKY_MEDIA_CAP_AUDIO_VOLUME | TACKY_MEDIA_CAP_CAMERAS |
                 TACKY_MEDIA_CAP_VIDEO_DEVICE | TACKY_MEDIA_CAP_VIDEO_CHANNEL | TACKY_MEDIA_CAP_AUTO_ANSWER |
                 TACKY_MEDIA_CAP_TRICKLE_ICE | TACKY_MEDIA_CAP_DATA_CHANNEL | TACKY_MEDIA_CAP_AUDIO_CALLS |
                 TACKY_MEDIA_CAP_VIDEO_CALLS | TACKY_MEDIA_CAP_DATA_BACKPRESSURE |
                 TACKY_MEDIA_CAP_SHARED_CAPTURE | TACKY_MEDIA_CAP_CERTIFICATE;
    if (!(b->cfg.flags & TACKY_MEDIA_FLAG_SANITIZE_SDP)) c |= TACKY_MEDIA_CAP_SDP_SANITIZE;
    return c;
}

int tacky_media_open(const tacky_media_config *config, tacky_media_backend **out)
{
    int rc = ar_open_check(config, out);
    if (rc != TACKY_MEDIA_OK) return rc;
    tacky_media_backend *b = xcalloc(sizeof(*b));
    if (!b) return TACKY_MEDIA_E_NOMEM;
    b->cfg = *config;
    if (!(b->frame_dir = xstrdup(config->frame_dir))) { free(b); return TACKY_MEDIA_E_NOMEM; }
    b->cfg.frame_dir = b->frame_dir;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    b->rng = ((uint64_t)ts.tv_sec << 32) ^ (uint64_t)ts.tv_nsec ^ (uint64_t)(uintptr_t)b;
    if (!b->rng) b->rng = 0x9e3779b97f4a7c15ull;
    pthread_mutex_init(&b->lock, NULL);
    pthread_mutex_init(&b->aw_lock, NULL);
    tm_cond_init_monotonic(&b->aw_cond);
    rc = arq_init(&b->q, (config->flags & TACKY_MEDIA_FLAG_EVENT_THREAD) != 0, dispatch, b);
    if (rc != TACKY_MEDIA_OK) {
        pthread_mutex_destroy(&b->aw_lock);
        pthread_cond_destroy(&b->aw_cond);
        pthread_mutex_destroy(&b->lock);
        free(b->frame_dir);
        free(b);
        return rc;
    }
    /* Streams a crashed run left in the frame directory refuse connections:
     * gone before this backend opens its own, as the libwebrtc one does. */
    if (*b->frame_dir) rtcmv_stream_sweep(b->frame_dir);
    pthread_mutex_lock(&g_log_lock);
    b->log_next = g_log_backends;
    g_log_backends = b;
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
    return TACKY_MEDIA_OK;
}

static void pc_teardown(tacky_media_pc *pc);
static void aw_stop(tacky_media_backend *b);

int tacky_media_close(tacky_media_backend *b)
{
    if (!b) return TACKY_MEDIA_OK;
    if (arq_stop(&b->q) != TACKY_MEDIA_OK) return TACKY_MEDIA_E_STATE;
    aw_stop(b);
    pthread_mutex_lock(&b->q.deliver);
    pthread_mutex_lock(&b->lock);
    for (tacky_media_pc *pc = b->pcs; pc; pc = pc->next)
        if (!atomic_load(&pc->closed)) pc_teardown(pc);
    pthread_mutex_unlock(&b->lock);
    pthread_mutex_unlock(&b->q.deliver);
    /* Nothing can queue now: every tag is out of the registry. */
    arq_node *left = arq_destroy(&b->q);
    while (left) { item *it = (item *)left; left = left->next; item_orphan(it); item_free(it); }
    while (b->pcs) {
        tacky_media_pc *pc = b->pcs;
        b->pcs = pc->next;
        free(pc->id);
        free(pc);
    }
    /* The sink of a closing owner passes to the newest other backend
     * opened with an on_log, at the level set: closing one backend must
     * not silence the others' engines (the sink is process-wide). With no
     * such backend left it is silenced, as before. */
    pthread_mutex_lock(&g_log_lock);
    for (tacky_media_backend **pp = &g_log_backends; *pp; pp = &(*pp)->log_next) {
        if (*pp == b) { *pp = b->log_next; break; }
    }
    int owner = g_log_owner == b;
    if (owner) {
        tacky_media_backend *heir = g_log_backends;
        while (heir && !heir->cfg.on_log) heir = heir->log_next;
        g_log_fn = heir ? heir->cfg.on_log : NULL;
        g_log_user = heir ? heir->cfg.log_user : NULL;
        g_log_owner = heir;
        if (!heir) g_log_level = TACKY_MEDIA_LOG_NONE;
    }
    int level = g_log_level, sink = g_log_fn != NULL;
    pthread_mutex_unlock(&g_log_lock);
    if (owner) apply_log_level(level, sink);
    pthread_mutex_destroy(&b->aw_lock);
    pthread_cond_destroy(&b->aw_cond);
    pthread_mutex_destroy(&b->lock);
    free(b->frame_dir);
    free(b);
    return TACKY_MEDIA_OK;
}

/* tacky_media_poll, _poll_fd and _wakeup are common.c's, over this. */
arq *ar_queue(tacky_media_backend *b) { return &b->q; }

int tacky_media_set_log_level(tacky_media_backend *b, tacky_media_log_level level)
{
    if (!b || (int)level < TACKY_MEDIA_LOG_NONE || level > TACKY_MEDIA_LOG_VERBOSE) return TACKY_MEDIA_E_INVALID;
    /* A backend opened with an on_log takes the sink if another holds it
     * (or none does): the level is meant for the sink the caller gave. */
    pthread_mutex_lock(&g_log_lock);
    int owner = g_log_owner == b;
    if (!owner && b->cfg.on_log) {
        g_log_fn = b->cfg.on_log;
        g_log_user = b->cfg.log_user;
        g_log_owner = b;
        owner = 1;
    }
    if (owner) g_log_level = (int)level;
    pthread_mutex_unlock(&g_log_lock);
    if (owner) apply_log_level((int)level, 1);
    return TACKY_MEDIA_OK;
}

int tacky_media_capabilities(tacky_media_backend *b, uint32_t *flags)
{
    if (!b || !flags) return TACKY_MEDIA_E_INVALID;
    *flags = caps_of(b);
    return TACKY_MEDIA_OK;
}

int tacky_media_generate_certificate(tacky_media_backend *b, char **pem, char **fingerprint)
{
    enum { CRT = 4096, KEY = 4096, FP = 160 };
    if (!b || !pem || !fingerprint) return TACKY_MEDIA_E_INVALID;
    *pem = *fingerprint = NULL;
    char *buf = xcalloc(CRT + KEY), *fp = xcalloc(FP);
    if (!buf || !fp) {
        free(buf);
        free(fp);
        return TACKY_MEDIA_E_NOMEM;
    }
    ldc_clear();
    int r = rtcGenerateCertificatePem(buf, CRT, buf + CRT, KEY, fp, FP);
    if (r < 0) {
        flog(TACKY_MEDIA_LOG_ERROR, "certificate: %s", ldc_reason(r));
        free(buf);
        free(fp);
        return r == RTC_ERR_NOT_AVAIL ? TACKY_MEDIA_E_UNSUPPORTED : TACKY_MEDIA_E_FAILURE;
    }
    /* One PEM: the certificate's block, then the key's. */
    size_t cl = strlen(buf), kl = strlen(buf + CRT);
    memmove(buf + cl, buf + CRT, kl + 1);
    memset(buf + cl + kl + 1, 0, CRT + KEY - (cl + kl + 1));
    for (char *p = fp; *p; p++)
        if (*p >= 'a' && *p <= 'f') *p = (char)(*p - 'a' + 'A');
    *pem = buf;
    *fingerprint = fp;
    return TACKY_MEDIA_OK;
}

int tacky_media_capability(tacky_media_backend *b, tacky_media_cap flag)
{
    if (!b || !tacky_media_capability_name(flag)) return TACKY_MEDIA_E_INVALID;
    return (caps_of(b) & (uint32_t)flag) ? 1 : 0;
}

int tacky_media_codecs(tacky_media_backend *b, tacky_media_media_kind kind, const char *const **names, size_t *count)
{
    static const char *const audio[] = { "opus" };
    static const char *const video[] = { "vp8" };
    if (!b || !names || !count || (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO)) return TACKY_MEDIA_E_INVALID;
    *names = kind == TACKY_MEDIA_AUDIO ? audio : video;
    *count = 1;
    return TACKY_MEDIA_OK;
}

int tacky_media_payload_types(tacky_media_backend *b, tacky_media_media_kind kind, tacky_media_payload_type **out,
                        size_t *count)
{
    if (!b || !out || !count || (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO)) return TACKY_MEDIA_E_INVALID;
    tacky_media_payload_type *p = xmalloc(sizeof(*p) + 8);
    if (!p) return TACKY_MEDIA_E_NOMEM;
    char *name = (char *)(p + 1);
    p->kind = kind;
    if (kind == TACKY_MEDIA_AUDIO) {
        p->id = AUDIO_PT; p->clockrate = 48000; p->channels = AUDIO_CHANNELS;
        strcpy(name, "opus");
    } else {
        p->id = VIDEO_PT; p->clockrate = VIDEO_CLOCK; p->channels = 0;
        strcpy(name, "VP8");
    }
    p->name = name;
    *out = p;
    *count = 1;
    return TACKY_MEDIA_OK;
}

int tacky_media_status_get(tacky_media_backend *b, tacky_media_status *out, size_t size)
{
    if (!b || !out || size == 0) return TACKY_MEDIA_E_INVALID;
    tacky_media_status s;
    memset(&s, 0, sizeof(s));
    pthread_mutex_lock(&b->lock);
    s.abi = TACKY_MEDIA_ABI_VERSION;
    s.name = "datachannel";
    s.capabilities = caps_of(b);
    s.peers = b->live;
    s.event_thread = b->q.thread_on;
    s.frame_dir = b->frame_dir;
    pthread_mutex_unlock(&b->lock);
    memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
    return TACKY_MEDIA_OK;
}

/* ------------------------------------------------------------------ */
/* Peer connections                                                     */
/* ------------------------------------------------------------------ */

static tacky_media_pc *find_live(tacky_media_backend *b, const char *id)
{
    for (tacky_media_pc *pc = b->pcs; pc; pc = pc->next)
        if (!atomic_load(&pc->closed) && strcmp(pc->id, id) == 0) return pc;
    return NULL;
}

int tacky_media_create_peer(tacky_media_backend *b, const char *id, const tacky_media_peer_config *config,
                      tacky_media_pc **out)
{
    static const tacky_media_peer_config defaults;
    const tacky_media_peer_config *c = config ? config : &defaults;
    if (out) *out = NULL;
    if (!b || empty(id) || (c->ice_server_count && !c->ice_servers) ||
        (unsigned)c->role > TACKY_MEDIA_ROLE_ANSWERER || c->ice_server_count > 64)
        return TACKY_MEDIA_E_INVALID;
    for (size_t i = 0; i < c->ice_server_count; i++)
        if (!c->ice_servers[i] || strlen(c->ice_servers[i]) > TM_MAX_ICE_URL) return TACKY_MEDIA_E_INVALID;
    pthread_mutex_lock(&b->lock);
    int rc = TACKY_MEDIA_OK;
    tacky_media_pc *pc = NULL;
    if (find_live(b, id)) { rc = TACKY_MEDIA_E_EXISTS; goto out; }
    pc = xcalloc(sizeof(*pc));
    if (pc) pc->b = b;
    if (!pc || !(pc->id = xstrdup(id)) || reg_add(pc) != 0) {
        if (pc) free(pc->id);
        free(pc);
        pc = NULL;
        rc = TACKY_MEDIA_E_NOMEM;
        goto out;
    }
    pc->user = c->user;
    pc->data = c->data ? 1 : 0;
    pc->role = c->role;
    pc->no_video = c->disable_video ? 1 : 0;
    pc->relay_only = (b->cfg.abi & 0xffffu) >= 5 && c->relay_only;
    pc->dc = -1;
    pc->audio_tr = -1;
    pc->vol_cap = pc->vol_play = 1.0f;
    rtcConfiguration cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.iceServers = (const char **)c->ice_servers;
    cfg.iceServersCount = (int)c->ice_server_count;
    cfg.bindAddress = empty(c->bind_address) ? NULL : c->bind_address;
    /* relay_only is 1.5's: an older caller's config ends before it. */
    if ((b->cfg.abi & 0xffffu) >= 5 && c->relay_only)
        cfg.iceTransportPolicy = RTC_TRANSPORT_POLICY_RELAY;
    /* certificate is 1.9's: tacky_media_generate_certificate's PEM, the
     * certificate's block first and the key's after it, handed to
     * libdatachannel apart (patches/libdatachannel-capi-certificate.patch). */
    char *crt_pem = NULL;
    if ((b->cfg.abi & 0xffffu) >= 9 && !empty(c->certificate)) {
        const char *k = strstr(c->certificate, "-----END CERTIFICATE-----");
        if (k) k = strstr(k, "-----BEGIN");
        if (!k || !(crt_pem = xstrdup(c->certificate))) {
            reg_del(pc->tag);
            free(pc->id);
            free(pc);
            pc = NULL;
            rc = k ? TACKY_MEDIA_E_NOMEM : TACKY_MEDIA_E_INVALID;
            goto out;
        }
        crt_pem[k - c->certificate] = '\0';
        cfg.certificatePem = crt_pem;
        cfg.keyPem = k;
    }
    ldc_clear();
    pc->pc = rtcCreatePeerConnection(&cfg);
    free(crt_pem);
    if (pc->pc < 0) {
        flog(TACKY_MEDIA_LOG_ERROR, "pc %s: %s", id, ldc_reason(pc->pc));
        reg_del(pc->tag);
        free(pc->id);
        free(pc);
        pc = NULL;
        rc = TACKY_MEDIA_E_FAILURE;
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
     * side of the data channel above, tacky_media.h); a call's pc has no use
     * for one and deletes it (cb_data_channel_refused). */
    rtcSetDataChannelCallback(pc->pc, pc->data ? cb_data_channel : cb_data_channel_refused);
    pc->next = b->pcs;
    b->pcs = pc;
    b->live++;
out:
    pthread_mutex_unlock(&b->lock);
    if (out) *out = pc;
    return rc;
}

tacky_media_pc *tacky_media_peer(tacky_media_backend *b, const char *id)
{
    if (!b || !id) return NULL;
    pthread_mutex_lock(&b->lock);
    tacky_media_pc *pc = find_live(b, id);
    pthread_mutex_unlock(&b->lock);
    return pc;
}

const char *tacky_media_peer_id(const tacky_media_pc *pc) { return pc ? pc->id : NULL; }

static void drop_audio(tacky_media_pc *pc)
{
    if (pc->cap) rtcma_capturer_destroy(pc->cap);
    if (pc->play) rtcma_player_destroy(pc->play);
    pc->cap = NULL;
    pc->play = NULL;
    free(pc->cap_id);
    free(pc->play_id);
    pc->cap_id = pc->play_id = NULL;
    for (int i = 0; i < 2; i++) {
        free(pc->lost_why[i]);
        pc->lost_why[i] = NULL;
    }
    memset(pc->ar, 0, sizeof(pc->ar));
    pc->audio = 0;
}

/* The callbacks go first, then the channel. */
static void drop_dc(tacky_media_pc *pc)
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
static void pc_teardown(tacky_media_pc *pc)
{
    reg_del(pc->tag);
    atomic_store(&pc->closed, 1);
    if (pc->vsend) rtcmv_sender_destroy(pc->vsend);
    if (pc->vrecv) rtcmv_receiver_destroy(pc->vrecv);
    pc->vsend = NULL;
    pc->vrecv = NULL;
    free(pc->vdev);
    pc->vdev = NULL;
    free(pc->vname);
    pc->vname = NULL;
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

int tacky_media_close_peer(tacky_media_pc *pc)
{
    if (!pc) return TACKY_MEDIA_E_INVALID;
    tacky_media_backend *b = pc->b;
    int mine = arq_on_dispatcher(&b->q);
    if (!mine) pthread_mutex_lock(&b->q.deliver);
    pthread_mutex_lock(&b->lock);
    if (!atomic_load(&pc->closed)) pc_teardown(pc);
    pthread_mutex_unlock(&b->lock);
    if (!mine) pthread_mutex_unlock(&b->q.deliver);
    return TACKY_MEDIA_OK;
}

/* Every op on a pc: lock, and refuse a closed one. */
#define PC_ENTER(pc)                                                    \
    if (!(pc)) return TACKY_MEDIA_E_INVALID;                                  \
    tacky_media_backend *b = (pc)->b;                                         \
    pthread_mutex_lock(&b->lock);                                       \
    if (atomic_load(&(pc)->closed)) { pthread_mutex_unlock(&b->lock); return TACKY_MEDIA_E_CLOSED; }
#define PC_LEAVE(rc) do { pthread_mutex_unlock(&b->lock); return (rc); } while (0)

int tacky_media_add_track(tacky_media_pc *pc, const char *track, tacky_media_media_kind kind, tacky_media_direction direction)
{
    if (empty(track) || (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO) ||
        !tacky_media_direction_name(direction))
        return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (track_find(pc, track) >= 0) PC_LEAVE(TACKY_MEDIA_E_EXISTS);
    if (kind == TACKY_MEDIA_VIDEO && pc->no_video) PC_LEAVE(TACKY_MEDIA_E_STATE);
    int video = kind == TACKY_MEDIA_VIDEO;
    char *desc = media_desc(b, video ? "video" : "audio", video ? MID_VIDEO : MID_AUDIO,
                            tacky_media_direction_name(direction), video ? VIDEO_PT : AUDIO_PT,
                            video ? VIDEO_LINES : AUDIO_LINES);
    if (!desc) PC_LEAVE(TACKY_MEDIA_E_NOMEM);
    ldc_clear();
    int tr = FAULT(F_ADD_TRACK) ? RTC_ERR_FAILURE : rtcAddTrack(pc->pc, desc);
    free(desc);
    if (tr < 0) {
        emit_error(pc, "addTrack", ldc_reason(tr), 1, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    if (track_add(pc, track, tr) != 0) {
        rtcDeleteTrack(tr);
        PC_LEAVE(TACKY_MEDIA_E_NOMEM);
    }
    PC_LEAVE(TACKY_MEDIA_OK);
}

static int valid_type(const char *type, int remote)
{
    if (empty(type)) return !remote;
    return strcmp(type, "offer") == 0 || strcmp(type, "answer") == 0 ||
           (remote && strcmp(type, "pranswer") == 0);
}

int tacky_media_set_local_description(tacky_media_pc *pc, const char *sdp, const char *type)
{
    (void)sdp;
    if (!valid_type(type, 0)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (empty(type))
        type = pc->role == TACKY_MEDIA_ROLE_OFFERER ? "offer"
             : pc->role == TACKY_MEDIA_ROLE_ANSWERER ? "answer" : NULL;
    /* The offer of a data pc whose channel this side opened is on its way
     * already (tacky_media_open_data_channel); a second would be a second offer. */
    if (pc->data && pc->dc >= 0 && !(type && strcmp(type, "answer") == 0)) PC_LEAVE(TACKY_MEDIA_OK);
    ldc_clear();
    int rc = rtcSetLocalDescription(pc->pc, type);
    if (rc < 0) emit_error(pc, "setLocalDescription", ldc_reason(rc), 1, TACKY_MEDIA_DEVICE_NONE, NULL);
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* Each line of a multi-line offer this backend decodes gets a track of
 * ours before the offer is applied (see tacky_media_set_remote_description in
 * tacky_media.h): the peer's line cut to the one codec, direction mirrored, an
 * SSRC of ours. libdatachannel keeps a track already there for a mid, and
 * announces nothing it did not create, so the tracks are returned as
 * events for after. A single-line offer is libdatachannel's alone: both
 * sides then have one line, and the shortcut applies. */
static arq_node *pre_add_tracks(tacky_media_pc *pc, const char *sdp)
{
    size_t n = 0;
    int oom = 0;
    arq_node *added = NULL;
    section *s = offer_sections(sdp, &n, &oom);
    if (oom) {
        emit_error(pc, "setRemoteDescription", "out of memory: no tracks of ours on the offer",
                   0, TACKY_MEDIA_DEVICE_NONE, NULL);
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
            emit_error(pc, "setRemoteDescription", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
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

int tacky_media_set_remote_description(tacky_media_pc *pc, const char *sdp, const char *type)
{
    if (!sdp || !valid_type(type, 1)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    const size_t mlines = count_mlines(sdp);
    if (mlines > TM_MAX_MLINES) {
        char why[96];
        snprintf(why, sizeof(why), "%zu m-lines, more than the %d taken", mlines, TM_MAX_MLINES);
        emit_error(pc, "setRemoteDescription", why, 1, TACKY_MEDIA_DEVICE_NONE, type);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    arq_node *added = strcmp(type, "offer") == 0 ? pre_add_tracks(pc, sdp) : NULL;
    uint64_t mark = arq_mark(&b->q);
    ldc_clear();
    int rc = rtcSetRemoteDescription(pc->pc, sdp, type);
    if (rc < 0) {
        /* The type goes with it: rejecting an offer and rejecting an answer
         * mean very different things to a caller. */
        emit_error(pc, "setRemoteDescription", ldc_reason(rc), 1, TACKY_MEDIA_DEVICE_NONE, type);
        while (added) { item *it = (item *)added; added = added->next; item_free(it); }
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    arq_insert(&b->q, mark, added);
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* An IPv4 literal: four decimal numbers 0-255, dotted. */
static int is_ipv4(const char *a, size_t n)
{
    int parts = 0, digits = 0, v = 0;
    for (size_t i = 0; i <= n; i++) {
        if (i == n || a[i] == '.') {
            if (!digits || v > 255) return 0;
            parts++;
            digits = v = 0;
        } else if (a[i] >= '0' && a[i] <= '9') {
            if (++digits > 3) return 0;
            v = v * 10 + (a[i] - '0');
        } else {
            return 0;
        }
    }
    return parts == 4;
}

/* An IPv6 literal as a candidate writes it: hex digits, colons and an
 * IPv4 tail's dots, at least one colon, no zone. */
static int is_ipv6(const char *a, size_t n)
{
    int colon = 0;
    if (n == 0 || n > 45) return 0;
    for (size_t i = 0; i < n; i++) {
        if (a[i] == ':') colon = 1;
        else if (!isxdigit((unsigned char)a[i]) && a[i] != '.') return 0;
    }
    return colon;
}

/* An mDNS name: one label of letters, digits and hyphens, then ".local". */
static int is_mdns(const char *a, size_t n)
{
    static const char suffix[] = ".local";
    const size_t sl = sizeof(suffix) - 1;
    if (n <= sl || n - sl > 63) return 0;
    for (size_t i = 0; i < sl; i++)
        if (tolower((unsigned char)a[n - sl + i]) != suffix[i]) return 0;
    for (size_t i = 0; i < n - sl; i++)
        if (!isalnum((unsigned char)a[i]) && a[i] != '-') return 0;
    return 1;
}

/* Why the peer's candidate is not handed to the ICE agent, NULL when it is:
 * its address (the fifth word, after an optional "a=" and "candidate:")
 * must be an IP literal, or an mDNS name on a pc that is not relay-only.
 * libjuice resolves any other name, which tells the resolver whom the call
 * is with, and does so on a thread of its own per name. A candidate with
 * fewer words is libdatachannel's to refuse. */
static const char *candidate_refused(const tacky_media_pc *pc, const char *cand)
{
    if (strncmp(cand, "a=", 2) == 0) cand += 2;
    if (strncmp(cand, "candidate:", 10) == 0) cand += 10;
    const char *p = cand;
    for (int word = 0; *p; word++) {
        while (*p == ' ' || *p == '\t') p++;
        const char *start = p;
        while (*p && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') p++;
        if (p == start) break;
        if (word == 4) {
            size_t n = (size_t)(p - start);
            if (is_ipv4(start, n) || is_ipv6(start, n)) return NULL;
            if (!is_mdns(start, n)) return "a candidate whose address is a host name is not looked up";
            return pc->relay_only ? "an mDNS candidate on a relay-only pc is not looked up" : NULL;
        }
    }
    return NULL;
}

int tacky_media_add_remote_candidate(tacky_media_pc *pc, const char *candidate, const char *mid)
{
    if (empty(candidate)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    const char *why = candidate_refused(pc, candidate);
    if (!why && pc->remote_cands >= TM_MAX_REMOTE_CANDIDATES) why = "more candidates from the peer than a pc takes";
    if (why) {
        emit_error(pc, "addRemoteCandidate", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    pc->remote_cands++;
    ldc_clear();
    int rc = rtcAddRemoteCandidate(pc->pc, candidate, empty(mid) ? NULL : mid);
    /* Stale, duplicate, another ufrag: the others may still connect. */
    if (rc < 0) emit_error(pc, "addRemoteCandidate", ldc_reason(rc), 0, TACKY_MEDIA_DEVICE_NONE, NULL);
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* The data channel                                                     */
/* ------------------------------------------------------------------ */

int tacky_media_open_data_channel(tacky_media_pc *pc, const char *label)
{
    PC_ENTER(pc);
    if (pc->role == TACKY_MEDIA_ROLE_ANSWERER) PC_LEAVE(TACKY_MEDIA_E_STATE);
    /* One channel; one that closed is replaced (the next transfer's). */
    if (pc->dc >= 0 && !rtcIsClosed(pc->dc)) PC_LEAVE(TACKY_MEDIA_OK);
    if (empty(label)) label = "file";
    char *l = xstrdup(label);
    if (!l) PC_LEAVE(TACKY_MEDIA_E_NOMEM);
    ldc_clear();
    int dc = FAULT(F_CREATE_DC) ? RTC_ERR_FAILURE : rtcCreateDataChannel(pc->pc, label);
    if (dc < 0) {
        free(l);
        emit_error(pc, "openDataChannel", ldc_reason(dc), 1, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    drop_dc(pc);
    dc_wire(dc, pc->tag);
    pc->dc = dc;
    pc->dc_label = l;
    pc->dc_open_said = 0;
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_send_data(tacky_media_pc *pc, const void *bytes, size_t size)
{
    static const char none[1];
    if ((!bytes && size) || size > (size_t)INT32_MAX) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (pc->dc < 0) PC_LEAVE(TACKY_MEDIA_E_STATE);
    ldc_clear();
    /* Binary: a byte count keeps libdatachannel off its string path. */
    int rc = rtcSendMessage(pc->dc, bytes ? (const char *)bytes : none, (int)size);
    if (rc < 0) {
        emit_error(pc, "sendData", ldc_reason(rc), 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    pc->dmsg_tx++;
    pc->dbytes_tx += (int64_t)size;
    /* libdatachannel's buffered amount counts what it could not hand to SCTP
     * at once, and its low-water callback fires only when that crosses the
     * threshold downwards: a channel that never queues never fires it. So a
     * send that left the buffer low is followed by one dataLow of ours,
     * coalesced over what is sent before the queue is next taken; a send
     * that filled the buffer waits for the real callback. */
    if (!pc->low_pending && rtcGetBufferedAmount(pc->dc) <= TACKY_MEDIA_DATA_LOW) {
        item *it = xcalloc(sizeof(*it));
        if (it) {
            it->kind = IT_MAYBE_LOW;
            it->pc = pc;
            pc->low_pending = 1;
            arq_push(&b->q, &it->n);
        }
    }
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_buffered_amount(tacky_media_pc *pc, size_t *out)
{
    if (!out) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (pc->dc < 0) PC_LEAVE(TACKY_MEDIA_E_STATE);
    int n = rtcGetBufferedAmount(pc->dc);
    *out = n > 0 ? (size_t)n : 0;
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_close_data(tacky_media_pc *pc)
{
    PC_ENTER(pc);
    /* The callbacks stay: the close reaches the caller as dataChannel. */
    if (pc->dc >= 0) rtcClose(pc->dc);
    PC_LEAVE(TACKY_MEDIA_OK);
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
static void *open_device(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id,
                         const char **opened)
{
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
    const char *dev = empty(id) ? NULL : id;
    void *h = new_side(capture, dev);
    *opened = dev ? dev : "";
    if (h || !dev) return h;
    *opened = "";
    h = new_side(capture, NULL);
    if (h) {
        char why[384];
        snprintf(why, sizeof(why), "the %s device %s does not open", tacky_media_device_kind_name(kind), id);
        emit_fallback(pc, kind, id, why);
    }
    return h;
}

/* rtc-ma, from its device's or its watchdog's thread: a side's device
 * stopped by itself. */
static void cb_capture_stopped(void *user, const char *reason)
{ raw_push(user, IT_AUDIO_STOPPED, -1, TACKY_MEDIA_DEVICE_CAPTURE, reason, NULL); }
static void cb_playback_stopped(void *user, const char *reason)
{ raw_push(user, IT_AUDIO_STOPPED, -1, TACKY_MEDIA_DEVICE_PLAYBACK, reason, NULL); }

/* The id a side has open, after it opened or moved. */
static void set_side_id(tacky_media_pc *pc, int capture, const char *id)
{
    char **at = capture ? &pc->cap_id : &pc->play_id;
    free(*at);
    *at = xstrdup(id ? id : "");   /* none: said as the default */
}

/* Open, attach, start and level one side at the volume last asked for that
 * kind, its loss reported (cb_*_stopped). 0, or -1 (the device: *why), or
 * -2 (the attach: the track is broken). */
static int open_side(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id, char *why, size_t whylen)
{
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
    const char *which = capture ? "capturer" : "player";
    const char *opened = "";
    void *h = open_device(pc, kind, id, &opened);
    if (!h) {
        snprintf(why, whylen, "no %s device opens", tacky_media_device_kind_name(kind));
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
        flog(TACKY_MEDIA_LOG_WARNING, "pc %s: the %s's watchdog did not start", pc->id, which);
    /* Levelled before the start too: a muted microphone sends no first
     * frames at full volume. The volume was checked, so a refusal is the
     * device's, and the side goes on at its own level. */
    float vol = capture ? pc->vol_cap : pc->vol_play;
    if ((FAULT(F_VOLUME) ? -1 : capture ? rtcma_capturer_set_volume(h, vol) : rtcma_player_set_volume(h, vol)) != 0)
        flog(TACKY_MEDIA_LOG_WARNING, "pc %s: the %s's volume %g does not set", pc->id, which, (double)vol);
    rc = FAULT(F_START) ? -1 : capture ? rtcma_capturer_start(h) : rtcma_player_start(h);
    if (rc != 0) {
        if (capture) rtcma_capturer_destroy(h); else rtcma_player_destroy(h);
        snprintf(why, whylen, "%s start failed", which);
        return -1;
    }
    set_side_id(pc, capture, opened);
    if (capture) pc->cap = h; else pc->play = h;
    return 0;
}

/* rtc-ma's range, which refuses NaN too. */
static int volume_ok(float v) { return v >= 0.0f && v <= 1.0f; }

int tacky_media_attach_audio(tacky_media_pc *pc, const char *track, const tacky_media_audio_options *options)
{
    static const tacky_media_audio_options defaults = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    const tacky_media_audio_options *o = options ? options : &defaults;
    if (empty(track)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (pc->audio) PC_LEAVE(TACKY_MEDIA_OK);
    int tr = track_find(pc, track);
    if (tr < 0) {
        char why[300];
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachAudio", why, 1, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    pc->audio = 1;
    pc->audio_tr = tr;
    /* A volume out of range is said, as setAudioVolume says it, and that
     * side opens at full volume. */
    for (int i = 0; i < 2; i++) {
        float v = i == 0 ? o->input_volume : o->output_volume;
        if (!volume_ok(v)) {
            char why[96];
            snprintf(why, sizeof(why), "volume %g is not in 0..1", (double)v);
            emit_error(pc, "attachAudio", why, 0, i == 0 ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK,
                       NULL);
            v = 1.0f;
        }
        if (i == 0) pc->vol_cap = v; else pc->vol_play = v;
    }
    /* A device id this backend cannot open falls back to the default; a side
     * not even the default opens is left closed and advisory, and the call
     * goes on with the other; only a track that will not attach is fatal. */
    char why[2][128];
    int bad[2] = { 0, 0 };
    for (int i = 0; i < 2; i++) {
        tacky_media_device_kind kind = i == 0 ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK;
        int rc = open_side(pc, kind, i == 0 ? o->input : o->output, why[i], sizeof(why[i]));
        if (rc == -2) {
            drop_audio(pc);
            emit_error(pc, "attachAudio", why[i], 1, TACKY_MEDIA_DEVICE_NONE, NULL);
            PC_LEAVE(TACKY_MEDIA_OK);
        }
        bad[i] = rc != 0;
    }
    for (int i = 0; i < 2; i++)
        if (bad[i])
            emit_error(pc, "attachAudio", why[i], 0,
                       i == 0 ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK, NULL);
    aw_wake(b);
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_set_audio_device(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id)
{
    if (kind != TACKY_MEDIA_DEVICE_CAPTURE && kind != TACKY_MEDIA_DEVICE_PLAYBACK) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (!pc->audio) PC_LEAVE(TACKY_MEDIA_OK);
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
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
                 tacky_media_device_kind_name(kind), empty(id) ? "(default)" : id);
        if (rc == 0) set_side_id(pc, capture, empty(id) ? "" : id);
    }
    if (rc != 0) emit_error(pc, "setAudioDevice", why, 0, kind, NULL);
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_set_audio_volume(tacky_media_pc *pc, tacky_media_device_kind kind, float volume)
{
    if (kind != TACKY_MEDIA_DEVICE_CAPTURE && kind != TACKY_MEDIA_DEVICE_PLAYBACK) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (!pc->audio) PC_LEAVE(TACKY_MEDIA_OK);
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
    /* Kept for a side not open yet, which open_side levels when it opens. */
    if (volume_ok(volume)) { if (capture) pc->vol_cap = volume; else pc->vol_play = volume; }
    void *dev = capture ? (void *)pc->cap : (void *)pc->play;
    if (!dev && volume_ok(volume)) PC_LEAVE(TACKY_MEDIA_OK);
    /* rtc-ma changes the mixer factor atomically, with no clicks, and
     * refuses an out-of-range or NaN value. */
    int rc = !dev ? -1 : capture ? rtcma_capturer_set_volume(dev, volume) : rtcma_player_set_volume(dev, volume);
    if (rc != 0) {
        char why[96];
        snprintf(why, sizeof(why), "volume %g is not in 0..1", (double)volume);
        emit_error(pc, "setAudioVolume", why, 0, kind, NULL);
    }
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* The audio watch (audio_recover.h)                                    */
/* ------------------------------------------------------------------ */

static int64_t mono_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int side_running(tacky_media_pc *pc, int capture)
{
    return capture ? rtcma_capturer_running(pc->cap) : rtcma_player_running(pc->play);
}

/* Reopen a side on `dev` (NULL: the default) and start it. rtc-ma's reopen
 * leaves a device that opened but did not start installed and stopped,
 * which the start retries. 0 once it runs. */
static int side_reopen(tacky_media_pc *pc, int capture, const char *dev)
{
    int rc = capture ? rtcma_capturer_reopen(pc->cap, dev) : rtcma_player_reopen(pc->play, dev);
    if (rc == 0 && !side_running(pc, capture))
        rc = capture ? rtcma_capturer_start(pc->cap) : rtcma_player_start(pc->play);
    return rc == 0 && side_running(pc, capture) ? 0 : -1;
}

/* A side that stopped by itself, restarted: on the device it had open, else
 * (a pinned device gone) on the default, which is deviceFallback as at
 * attach. 0 once it runs. Under the lock. */
static int restart_side(tacky_media_pc *pc, tacky_media_device_kind kind)
{
    int capture = kind == TACKY_MEDIA_DEVICE_CAPTURE;
    const char *id = capture ? pc->cap_id : pc->play_id;
    if (side_reopen(pc, capture, empty(id) ? NULL : id) == 0) return 0;
    if (empty(id) || side_reopen(pc, capture, NULL) != 0) return -1;
    char why[384];
    snprintf(why, sizeof(why), "the %s device %s stopped and does not open again",
             tacky_media_device_kind_name(kind), id);
    emit_fallback(pc, kind, id, why);
    set_side_id(pc, capture, "");
    return 0;
}

/* A side a restart did not bring back: deviceLost to a caller that knows it
 * (ABI 1.1), and to one built against 1.0 what it knows for a side no
 * device serves, the advisory `error op attachAudio kind <k> fatal 0`. */
static void aw_lost(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id, const char *why)
{
    item *it;
    if ((pc->b->cfg.abi & 0xffffu) >= 1) {
        it = ev_new(pc, TACKY_MEDIA_EV_DEVICE_LOST);
        if (it) {
            it->ev[0].u.device_lost.kind = kind;
            it->ev[0].u.device_lost.id = item_str(it, id);
            it->ev[0].u.device_lost.reason = item_str(it, why);
        }
    } else {
        it = ev_new(pc, TACKY_MEDIA_EV_ERROR);
        if (it) {
            it->ev[0].u.error.op = "attachAudio";
            it->ev[0].u.error.reason = item_str(it, why);
            it->ev[0].u.error.fatal = 0;
            it->ev[0].u.error.kind = kind;
        }
    }
    ev_queue(it, NULL);
}

/* One look at every pc's audio at `now`; 1 while a pc has audio. Under the
 * lock: rtc-ma's reopen and start run here as in setAudioDevice. */
static int aw_look(tacky_media_backend *b, int64_t now)
{
    int any = 0;
    int64_t confirm = atomic_load(&g_ar_confirm_ms);
    for (tacky_media_pc *pc = b->pcs; pc; pc = pc->next) {
        if (atomic_load(&pc->closed) || !pc->audio) continue;
        any = 1;
        for (int i = 0; i < 2; i++) {
            int capture = i == 0;
            tacky_media_device_kind kind = capture ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK;
            const char *what = tacky_media_device_kind_name(kind);
            int have = capture ? pc->cap != NULL : pc->play != NULL;
            int running = have && side_running(pc, capture);
            tm_ar_verdict v = tm_ar_tick(&pc->ar[i], now, have, running, confirm);
            if (v.back) flog(TACKY_MEDIA_LOG_WARNING, "pc %s: the %s device is back", pc->id, what);
            if (!v.restart) continue;
            const char *was = capture ? pc->cap_id : pc->play_id;
            char id[256];
            snprintf(id, sizeof(id), "%s", was ? was : "");
            int ok = restart_side(pc, kind) == 0;
            tm_ar_restarted(&pc->ar[i], mono_ms());
            int attempt = pc->ar[i].attempts;
            /* Every restart of a loss's first few said, then one in ten. */
            if (attempt <= 3 || attempt % 10 == 0)
                flog(TACKY_MEDIA_LOG_WARNING, "pc %s: the %s device %s stopped by itself, restart %d %s", pc->id,
                     what, *id ? id : "(default)", attempt, ok ? "made" : "failed");
            if (v.lost) {
                const char *cause = pc->lost_why[i];
                char why[512];
                snprintf(why, sizeof(why), "the %s device %s stopped%s%s; reopening it", what, *id ? id : "(default)",
                         cause ? ": " : "", cause ? cause : "");
                aw_lost(pc, kind, id, why);
            }
        }
    }
    return any;
}

static void *aw_main(void *arg)
{
    tacky_media_backend *b = arg;
    pthread_mutex_lock(&b->aw_lock);
    while (!b->aw_quit) {
        if (!b->aw_kick) {
            if (!b->aw_active) {
                pthread_cond_wait(&b->aw_cond, &b->aw_lock);
            } else {
                struct timespec dl;
                clock_gettime(CLOCK_MONOTONIC, &dl);
                dl.tv_nsec += (long)TM_AR_TICK_MS * 1000000L;
                if (dl.tv_nsec >= 1000000000L) { dl.tv_sec++; dl.tv_nsec -= 1000000000L; }
                tm_cond_wait_until(&b->aw_cond, &b->aw_lock, &dl);
            }
        }
        if (b->aw_quit) break;
        b->aw_kick = 0;
        pthread_mutex_unlock(&b->aw_lock);
        pthread_mutex_lock(&b->lock);
        int any = aw_look(b, mono_ms());
        pthread_mutex_unlock(&b->lock);
        pthread_mutex_lock(&b->aw_lock);
        /* A pc's audio attached meanwhile kicked: looked at next round. */
        if (!b->aw_kick) b->aw_active = any;
    }
    pthread_mutex_unlock(&b->aw_lock);
    return NULL;
}

/* The watch to look now, started first if it is not. Under the lock. A
 * watch that will not start leaves a lost side to the host (setAudioDevice),
 * as before 2026-12-08. */
static void aw_wake(tacky_media_backend *b)
{
    pthread_mutex_lock(&b->aw_lock);
    if (!b->aw_on && !b->aw_quit) {
        if (!FAULT(F_THREAD) && pthread_create(&b->aw_thread, NULL, aw_main, b) == 0)
            b->aw_on = 1;
        else
            flog(TACKY_MEDIA_LOG_WARNING, "the audio watch did not start: a device lost stays lost until one is picked");
    }
    b->aw_active = 1;
    b->aw_kick = 1;
    pthread_cond_signal(&b->aw_cond);
    pthread_mutex_unlock(&b->aw_lock);
}

/* tacky_media_close's: the watch gone (it may be in a look: waited for). */
static void aw_stop(tacky_media_backend *b)
{
    pthread_mutex_lock(&b->aw_lock);
    b->aw_quit = 1;
    int on = b->aw_on;
    b->aw_on = 0;
    pthread_cond_signal(&b->aw_cond);
    pthread_mutex_unlock(&b->aw_lock);
    if (on) pthread_join(b->aw_thread, NULL);
}

/* ------------------------------------------------------------------ */
/* Video                                                                */
/* ------------------------------------------------------------------ */

/* Open camera `id` on the sender, else the default, else `keep` (the one
 * it had); deviceFallback when it is not `id` that opened. 0, or -1 with
 * no camera open. */
static int open_camera(tacky_media_pc *pc, const char *id, const char *keep)
{
    char why[384];
    const char *got = NULL;
    if (rtcmv_sender_reopen(pc->vsend, empty(id) ? "" : id) == 0) got = empty(id) ? "" : id;
    else if (!empty(id) && rtcmv_sender_reopen(pc->vsend, "") == 0) got = "";
    else if (keep && strcmp(keep, empty(id) ? "" : id) != 0 && rtcmv_sender_reopen(pc->vsend, keep) == 0) got = keep;
    /* None: the one asked for, tried again when video is turned off and on. */
    char *d = xstrdup(got ? got : empty(id) ? "" : id);
    free(pc->vdev);
    pc->vdev = d;
    if (!got) return -1;
    if (got != id && !(empty(id) && empty(got))) {
        snprintf(why, sizeof(why), "camera %s does not open", empty(id) ? "(default)" : id);
        emit_fallback(pc, TACKY_MEDIA_DEVICE_CAMERA, id, why);
    }
    return 0;
}

/* The sender's preview stream, when it has one. */
static void emit_preview(tacky_media_pc *pc)
{
    const char *pv = rtcmv_sender_preview_stream(pc->vsend);
    if (pv) emit_video_channel(pc, pc->vname ? pc->vname : "", TACKY_MEDIA_VIDEO_PREVIEW, pc->vtr, pv);
}

/* rtc-mv, from the camera's capture thread: it stopped by itself. */
static void cb_camera_lost(void *user, const char *why)
{ raw_push(user, IT_CAMERA_LOST, -1, 0, why, NULL); }

/* Camera -> VP8 -> RTP, the camera also to a preview stream. */
int tacky_media_attach_video_sender(tacky_media_pc *pc, const char *track, const char *device_id)
{
    if (empty(track)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (pc->no_video) PC_LEAVE(TACKY_MEDIA_E_STATE);
    if (pc->vsend) PC_LEAVE(TACKY_MEDIA_OK);
    int tr = track_find(pc, track);
    char why[300];
    if (tr < 0) {
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachVideoSender", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    /* However many payload types VP8 has on it (libwebrtc offers it with
     * and without a profile): rtc-mv sends on the first. */
    if (rtcGetTrackPayloadTypesForCodec(tr, "VP8", NULL, 0) <= 0) {
        snprintf(why, sizeof(why), "no VP8 on track %s", track);
        emit_error(pc, "attachVideoSender", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    RtcmvSenderConfig c;
    memset(&c, 0, sizeof(c));
    c.want_preview = 1;
    c.stream_dir = b->frame_dir;
    c.on_camera_lost = cb_camera_lost;
    c.camera_lost_user = (void *)pc->tag;
    c.no_camera = pc->voff;
    RtcmvSender *s = FAULT(F_SENDER_NEW) ? NULL : rtcmv_sender_new(&c);
    if (!s) {
        emit_error(pc, "attachVideoSender", "rtcmv_sender_new failed", 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    pc->vsend = s;
    free(pc->vname);
    pc->vname = xstrdup(track);
    pc->vtr = tr;
    if (pc->voff) {
        /* Video off already: the camera is not opened before it is on. */
        free(pc->vdev);
        pc->vdev = xstrdup(empty(device_id) ? "" : device_id);
        rtcmv_sender_set_enabled(s, 0);
        rtcmv_sender_attach(s, tr);
        rtcmv_sender_start(s);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    /* The camera opens before the attach, which opens none of its own then:
     * once, and knowing whether it did. The attach cannot fail now: the
     * track has VP8, and the sender is new. */
    int cam = open_camera(pc, device_id, NULL);
    rtcmv_sender_attach(s, tr);
    if (cam != 0)
        emit_error(pc, "attachVideoSender", "no camera opens", 0, TACKY_MEDIA_DEVICE_NONE, NULL);
    rtcmv_sender_start(s);
    emit_preview(pc);
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* RTP -> VP8 -> I420 into a frame stream the front end connects to. */
int tacky_media_attach_video_receiver(tacky_media_pc *pc, const char *track)
{
    if (empty(track)) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    if (pc->no_video) PC_LEAVE(TACKY_MEDIA_E_STATE);
    if (pc->vrecv) PC_LEAVE(TACKY_MEDIA_OK);
    int tr = track_find(pc, track);
    char why[300];
    if (tr < 0) {
        snprintf(why, sizeof(why), "no such track: %s", track);
        emit_error(pc, "attachVideoReceiver", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    RtcmvReceiverConfig c = { b->frame_dir };
    RtcmvReceiver *r = FAULT(F_RECV_NEW) ? NULL : rtcmv_receiver_new(&c);
    if (!r || FAULT(F_RECV_ATTACH) || rtcmv_receiver_attach(r, tr) != 0) {
        rtcmv_receiver_destroy(r);
        snprintf(why, sizeof(why), "no receiver on track %s", track);
        emit_error(pc, "attachVideoReceiver", why, 0, TACKY_MEDIA_DEVICE_NONE, NULL);
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    rtcmv_receiver_start(r);
    pc->vrecv = r;
    emit_video_channel(pc, track, TACKY_MEDIA_VIDEO_INCOMING, tr, rtcmv_receiver_stream(r));
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_set_video_enabled(tacky_media_pc *pc, int on)
{
    PC_ENTER(pc);
    if (pc->no_video) PC_LEAVE(TACKY_MEDIA_OK);
    const int was = !pc->voff;
    pc->voff = !on;
    if (!pc->vsend) PC_LEAVE(TACKY_MEDIA_OK);
    rtcmv_sender_set_enabled(pc->vsend, on ? 1 : 0);
    if (!on) rtcmv_sender_release_camera(pc->vsend);
    if (!on || was) PC_LEAVE(TACKY_MEDIA_OK);
    char *id = xstrdup(pc->vdev ? pc->vdev : "");
    if (open_camera(pc, id, NULL) != 0)
        emit_error(pc, "setVideoDevice", "no camera opens", 0, TACKY_MEDIA_DEVICE_NONE, NULL);
    free(id);
    emit_preview(pc);
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_set_video_device(tacky_media_pc *pc, const char *id)
{
    PC_ENTER(pc);
    if (!pc->vsend) PC_LEAVE(TACKY_MEDIA_OK);
    if (pc->voff) {
        /* Opened when video is on again. */
        char *d = xstrdup(empty(id) ? "" : id);
        if (!d) PC_LEAVE(TACKY_MEDIA_E_NOMEM);
        free(pc->vdev);
        pc->vdev = d;
        PC_LEAVE(TACKY_MEDIA_OK);
    }
    char *keep = pc->vdev ? xstrdup(pc->vdev) : NULL;
    if (pc->vdev && !keep) PC_LEAVE(TACKY_MEDIA_E_NOMEM);
    const int had = rtcmv_sender_preview_stream(pc->vsend) != NULL;
    if (open_camera(pc, id, keep) != 0)
        emit_error(pc, "setVideoDevice", "no camera opens", 0, TACKY_MEDIA_DEVICE_NONE, NULL);
    free(keep);
    if (!had) emit_preview(pc);   /* none since a camera that did not open again */
    PC_LEAVE(TACKY_MEDIA_OK);
}

int tacky_media_open_preview(tacky_media_backend *b, const char *name, const char *device_id, void *user)
{
    (void)device_id;
    (void)user;
    if (!b || empty(name)) return TACKY_MEDIA_E_INVALID;
    return TACKY_MEDIA_E_UNSUPPORTED;
}

int tacky_media_close_preview(tacky_media_backend *b, const char *name)
{
    if (!b || empty(name)) return TACKY_MEDIA_E_INVALID;
    return TACKY_MEDIA_E_UNSUPPORTED;
}

/* ------------------------------------------------------------------ */
/* Devices                                                              */
/* ------------------------------------------------------------------ */

/* One allocation: the array, then its strings. */
typedef struct { tacky_media_device_kind kind; const char *id; const char *name; int is_default; int facing; } dev_in;

static int devices_out(const dev_in *in, size_t n, tacky_media_device **out, size_t *count)
{
    size_t bytes = n * sizeof(tacky_media_device) + 1;
    for (size_t i = 0; i < n; i++) bytes += strlen(in[i].id) + strlen(in[i].name) + 2;
    tacky_media_device *d = xmalloc(bytes);
    if (!d) return TACKY_MEDIA_E_NOMEM;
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
    return TACKY_MEDIA_OK;
}

int tacky_media_enumerate_audio_devices(tacky_media_backend *b, tacky_media_device **out, size_t *count)
{
    if (!b || !out || !count) return TACKY_MEDIA_E_INVALID;
    *out = NULL;
    *count = 0;
    RtcmaDeviceList l;
    if (FAULT(F_ENUM_AUDIO) || rtcma_enumerate_devices(&l) != 0) return TACKY_MEDIA_E_FAILURE;
    size_t n = (size_t)l.capture_count + (size_t)l.playback_count;
    dev_in *in = xcalloc(n * sizeof(*in) + 1);
    int rc = TACKY_MEDIA_E_NOMEM;
    if (in) {
        size_t k = 0;
        for (int i = 0; i < l.capture_count; i++, k++) {
            in[k] = (dev_in){ TACKY_MEDIA_DEVICE_CAPTURE, l.capture[i].id ? l.capture[i].id : "",
                              l.capture[i].name, l.capture[i].is_default, 0 };
        }
        for (int i = 0; i < l.playback_count; i++, k++) {
            in[k] = (dev_in){ TACKY_MEDIA_DEVICE_PLAYBACK, l.playback[i].id ? l.playback[i].id : "",
                              l.playback[i].name, l.playback[i].is_default, 0 };
        }
        rc = devices_out(in, n, out, count);
        free(in);
    }
    rtcma_device_list_free(&l);
    return rc;
}

int tacky_media_enumerate_cameras(tacky_media_backend *b, tacky_media_device **out, size_t *count)
{
    if (!b || !out || !count) return TACKY_MEDIA_E_INVALID;
    *out = NULL;
    *count = 0;
    RtcmvCameraList l;
    if (FAULT(F_ENUM_CAMS) || rtcmv_enumerate_cameras(&l) < 0) return TACKY_MEDIA_E_FAILURE;
    dev_in *in = xcalloc((size_t)l.count * sizeof(*in) + 1);
    int rc = TACKY_MEDIA_E_NOMEM;
    if (in) {
        for (int i = 0; i < l.count; i++)
            in[i] = (dev_in){ TACKY_MEDIA_DEVICE_CAMERA, l.items[i].id ? l.items[i].id : "",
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

int tacky_media_pc_stats(tacky_media_pc *pc, tacky_media_stats *out, size_t size)
{
    if (!out || size == 0) return TACKY_MEDIA_E_INVALID;
    PC_ENTER(pc);
    tacky_media_stats s;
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
    s.video_sender = pc->vsend != NULL && !pc->voff;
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
    s.audio_level_sent = s.audio_level_received = -1;   /* not measured */
    /* ABI 1.7: rtc-ma and rtc-mv keep no RTCP reports nor frame counts. */
    s.rtp_packets_lost = s.rtp_remote_packets_lost = -1;
    s.jitter_ms = s.rtt_ms = -1;
    s.video_frames_sent = s.video_frames_received = -1;
    memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
    PC_LEAVE(TACKY_MEDIA_OK);
}

/* ABI 1.6. libdatachannel's media is hand-built RTP over rtc-ma and rtc-mv,
 * with no frame seam exposed yet and one codec per kind: neither is here. */
int tacky_media_set_frame_transform(tacky_media_pc *pc, tacky_media_frame_transform_fn fn, void *ctx)
{
    (void)fn;
    (void)ctx;
    return pc ? TACKY_MEDIA_E_UNSUPPORTED : TACKY_MEDIA_E_INVALID;
}

int tacky_media_set_codec_preference(tacky_media_pc *pc, tacky_media_media_kind kind,
                                     const char *const *names, size_t count)
{
    (void)kind;
    (void)names;
    (void)count;
    return pc ? TACKY_MEDIA_E_UNSUPPORTED : TACKY_MEDIA_E_INVALID;
}
