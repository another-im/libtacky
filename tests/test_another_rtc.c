/* test_another_rtc: another_rtc.h end to end, two backends in one process.
 *
 * Built with src/another_rtc.c compiled again under ANOTHER_RTC_TESTING (its seams:
 * allocations and named engine calls that fail on demand) and linked with
 * rtc-ma's null-backend variant, so the audio runs where no sound card is:
 * the null device plays and captures, through the same data callbacks.
 * Video comes from rtc-mv's synthetic camera (device id "test").
 *
 *   names     the ABI, the status texts, every enum's name
 *   open      another_rtc_open's refusals and the backend calls' argument checks
 *   devices   audio devices (the null backend's), cameras with and without
 *             the test camera listed, the engines failing
 *   call      a loopback call A -> B: offer/answer and trickle ICE through
 *             the events, both sides' tracks (B's pre-added for A's two-line
 *             offer), audio both ways (read back from rtc-ma's own counters
 *             at teardown), video A -> B into a frame stream read back here,
 *             A's preview stream, an unknown capture id and an unknown
 *             camera answering deviceFallback, the device, volume and
 *             enable calls, the stats, the advisory and fatal errors
 *   lost      an audio side's device stopping by itself (rtc-ma's seams):
 *             deviceLost with the side's kind and id, the stats saying it
 *             no longer runs, setAudioDevice bringing it back, a loss that
 *             is over before the host hears it, and a 1.0 caller told with
 *             the advisory attachAudio error instead
 *   data      a data pc pair: the initiator's channel, open and dataLow on
 *             both sides, binary messages both ways, buffered amount, close
 *   flood     a sender flooding a data channel whose receiver does not poll:
 *             nothing of it in the receiver's queue, libdatachannel's queue
 *             bounded, the sender held back by flow control; then every
 *             message delivered, in order and intact
 *   sdp       an offer with extmaps answered with and without
 *             ANOTHER_RTC_FLAG_SANITIZE_SDP, a line with no codec of ours
 *   errors    every refusal and every error event: bad SDP, a closed pc,
 *             duplicates, out of turn, unsupported, the engines failing,
 *             allocations failing
 *   threads   ANOTHER_RTC_FLAG_EVENT_THREAD, poll from two threads, wakeup,
 *             poll and close from inside the callback
 *   close     close in every order: pc before backend, backend with live
 *             pcs, a pc whose events are queued, from inside its own event
 *
 * Every wait is bounded; a check that fails names its line and exits 1. */

#define _GNU_SOURCE
#include "another_rtc.h"
#include "rtcma.h"
#include "rtcmv.h"

#include <errno.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

/* src/another_rtc.c's seams (ANOTHER_RTC_TESTING). */
extern _Atomic int another_rtc_test_alloc_fail;
extern _Atomic unsigned another_rtc_test_faults;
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
extern void another_rtc_test_dc_error(another_rtc_pc *pc, const char *reason);
extern size_t another_rtc_test_queued_bytes(another_rtc_backend *b);
extern long another_rtc_test_dc_pending(another_rtc_pc *pc);
extern void *another_rtc_test_audio_side(another_rtc_pc *pc, another_rtc_device_kind kind);
/* rtc-ma's (rtcma_testnull, rtc-ma/src/rtcma_internal.h). */
#define RTCMA_TEST_NOTIFY_STOPPED 1
#define RTCMA_FAULT_WATCH_THREAD (1u << 10)
extern _Atomic unsigned rtcma_test_faults;
extern void rtcma_test_player_notify(RtcmaPlayer *p, int type);
extern void rtcma_test_capturer_notify(RtcmaCapturer *c, int type);
extern void rtcma_test_capturer_stop_device(RtcmaCapturer *c);

#define CHECK(c) do { if (!(c)) { \
    fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)
#define EQ(a, b) do { long long _a = (long long)(a), _b = (long long)(b); if (_a != _b) { \
    fprintf(stderr, "%s:%d: %s == %lld, want %s == %lld\n", __FILE__, __LINE__, #a, _a, #b, _b); \
    exit(1); } } while (0)

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

/* ------------------------------------------------------------------ */
/* The event log                                                        */
/* ------------------------------------------------------------------ */

typedef struct side side;

typedef struct {
    side *s;
    another_rtc_event_type type;
    char pc[32];
    char *text;       /* sdp, candidate, reason, stream name, message bytes */
    char a[64], b[64], c[64];
    int i1, i2;
    size_t size;
} rec;

#define MAXREC 20000
static rec g_rec[MAXREC];
static int g_nrec;

struct side {
    const char *name;
    another_rtc_backend *b;
    side *peer;
    int route;               /* forward descriptions and candidates to peer */
    another_rtc_peer_config callee; /* what a pc the peer offers is created with */
    int auto_attach;         /* attach audio and video on a peer's track */
    const char *auto_input;  /* the capture id auto_attach asks for */
    pthread_t thread;        /* where the last event came */
    int close_in;            /* close the pc in its first event of this type */
    another_rtc_event_type close_on;
    int poll_in_cb, close_in_cb;
};

static side A = { .name = "A" }, B = { .name = "B" };

static void route(side *s, const another_rtc_event *ev)
{
    side *o = s->peer;
    if (!o || !s->route) return;
    another_rtc_pc *pc = another_rtc_peer(o->b, ev->pc);
    if (ev->type == ANOTHER_RTC_EV_LOCAL_DESCRIPTION) {
        if (!pc && strcmp(ev->u.local_description.sdp_type, "offer") == 0)
            EQ(another_rtc_create_peer(o->b, ev->pc, &o->callee, &pc), ANOTHER_RTC_OK);
        if (pc)
            EQ(another_rtc_set_remote_description(pc, ev->u.local_description.sdp,
                                            ev->u.local_description.sdp_type), ANOTHER_RTC_OK);
    } else if (ev->type == ANOTHER_RTC_EV_ICE_CANDIDATE && pc) {
        EQ(another_rtc_add_remote_candidate(pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid),
           ANOTHER_RTC_OK);
    }
}

static _Atomic int g_t_offer;   /* the event thread's side T saw its offer */

/* The flood's messages: ANOTHER_RTC_DATA_CHUNK bytes, the first four the
 * message's number, the rest a pattern of it. */
static int g_flood_next, g_flood_bad;
static void flood_fill(uint8_t *m, uint32_t k)
{
    memcpy(m, &k, 4);
    for (size_t i = 4; i < ANOTHER_RTC_DATA_CHUNK; i++) m[i] = (uint8_t)(k * 31 + i);
}
static void flood_check(const uint8_t *m, size_t size)
{
    static uint8_t want[ANOTHER_RTC_DATA_CHUNK];
    flood_fill(want, (uint32_t)g_flood_next);
    if (size != sizeof(want) || memcmp(m, want, size) != 0) g_flood_bad++;
    g_flood_next++;
}

static void on_event(void *user, const another_rtc_event *ev)
{
    side *s = user;
    s->thread = pthread_self();
    CHECK(ev->pc && another_rtc_event_type_name(ev->type));
    CHECK(g_nrec < MAXREC);
    rec *r = &g_rec[g_nrec++];
    memset(r, 0, sizeof(*r));
    r->s = s;
    r->type = ev->type;
    snprintf(r->pc, sizeof(r->pc), "%s", ev->pc);
    CHECK(ev->peer == NULL || strcmp(another_rtc_peer_id(ev->peer), ev->pc) == 0);
    switch (ev->type) {
    case ANOTHER_RTC_EV_LOCAL_DESCRIPTION:
        r->text = strdup(ev->u.local_description.sdp);
        snprintf(r->a, sizeof(r->a), "%s", ev->u.local_description.sdp_type);
        break;
    case ANOTHER_RTC_EV_ICE_CANDIDATE:
        r->text = strdup(ev->u.ice_candidate.candidate);
        snprintf(r->a, sizeof(r->a), "%s", ev->u.ice_candidate.mid);
        break;
    case ANOTHER_RTC_EV_GATHERING_STATE:
        r->i1 = ev->u.gathering_state.state;
        break;
    case ANOTHER_RTC_EV_CONNECTION_STATE:
        r->i1 = ev->u.connection_state.state;
        break;
    case ANOTHER_RTC_EV_TRACK:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.track.track);
        snprintf(r->b, sizeof(r->b), "%s", ev->u.track.mid);
        r->i1 = ev->u.track.kind;
        break;
    case ANOTHER_RTC_EV_VIDEO_CHANNEL:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.video_channel.track);
        snprintf(r->b, sizeof(r->b), "%s", ev->u.video_channel.mid);
        r->i1 = ev->u.video_channel.direction;
        r->i2 = ev->u.video_channel.channel.kind;
        r->text = strdup(ev->u.video_channel.channel.name);
        CHECK(ev->u.video_channel.channel.id == NULL);
        break;
    case ANOTHER_RTC_EV_DEVICE_FALLBACK:
        r->i1 = ev->u.device_fallback.kind;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.device_fallback.id);
        r->text = strdup(ev->u.device_fallback.reason);
        break;
    case ANOTHER_RTC_EV_ERROR:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.error.op);
        r->text = strdup(ev->u.error.reason);
        r->i1 = ev->u.error.fatal;
        r->i2 = ev->u.error.kind;
        snprintf(r->b, sizeof(r->b), "%s", ev->u.error.sdp_type ? ev->u.error.sdp_type : "");
        CHECK(*ev->u.error.reason);
        break;
    case ANOTHER_RTC_EV_DATA_CHANNEL:
        r->i1 = ev->u.data_channel.state;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.data_channel.label);
        break;
    case ANOTHER_RTC_EV_DATA_MESSAGE:
        r->size = ev->u.data_message.size;
        if (strcmp(ev->pc, "flood") == 0) {   /* checked here, not kept */
            flood_check(ev->u.data_message.bytes, r->size);
            break;
        }
        r->text = malloc(r->size + 1);
        memcpy(r->text, ev->u.data_message.bytes, r->size);
        r->text[r->size] = 0;
        break;
    case ANOTHER_RTC_EV_DATA_LOW:
        break;
    case ANOTHER_RTC_EV_DEVICE_LOST:
        r->i1 = ev->u.device_lost.kind;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.device_lost.id);
        r->text = strdup(ev->u.device_lost.reason);
        break;
    }
    if (s->name[0] == 'T' && ev->type == ANOTHER_RTC_EV_LOCAL_DESCRIPTION) atomic_store(&g_t_offer, 1);
    if (s->poll_in_cb) {
        s->poll_in_cb = 0;
        EQ(another_rtc_poll(s->b, 0), ANOTHER_RTC_E_STATE);
        EQ(another_rtc_close(s->b), ANOTHER_RTC_E_STATE);
    }
    if (s->close_in && ev->type == s->close_on) {
        s->close_in = 0;
        EQ(another_rtc_close_peer(ev->peer), ANOTHER_RTC_OK);
        return;
    }
    if (s->auto_attach && ev->type == ANOTHER_RTC_EV_TRACK) {
        if (ev->u.track.kind == ANOTHER_RTC_AUDIO) {
            another_rtc_audio_options o = ANOTHER_RTC_AUDIO_OPTIONS_INIT;
            o.input = s->auto_input;
            EQ(another_rtc_attach_audio(ev->peer, ev->u.track.track, &o), ANOTHER_RTC_OK);
        } else {
            EQ(another_rtc_attach_video_receiver(ev->peer, ev->u.track.track), ANOTHER_RTC_OK);
        }
    }
    route(s, ev);
}

/* The n-th (0-based) record of side s, pc, type matching, from `from` on. */
static rec *find(side *s, const char *pc, another_rtc_event_type type, int from)
{
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && (!pc || strcmp(g_rec[i].pc, pc) == 0))
            return &g_rec[i];
    return NULL;
}

static int count(side *s, const char *pc, another_rtc_event_type type, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && (!pc || strcmp(g_rec[i].pc, pc) == 0))
            n++;
    return n;
}

static rec *find_error(side *s, const char *pc, const char *op, int from)
{
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == ANOTHER_RTC_EV_ERROR &&
            strcmp(g_rec[i].pc, pc) == 0 && strcmp(g_rec[i].a, op) == 0)
            return &g_rec[i];
    return NULL;
}

static int connected(side *s, const char *pc, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == ANOTHER_RTC_EV_CONNECTION_STATE &&
            strcmp(g_rec[i].pc, pc) == 0 && g_rec[i].i1 == ANOTHER_RTC_CONN_CONNECTED)
            return 1;
    return 0;
}

/* Poll both until `done` holds or `secs` pass; returns whether it held. */
typedef int (*pred)(int from);
static int pump(double secs, pred done, int from)
{
    double end = now_s() + secs;
    for (;;) {
        if (done && done(from)) return 1;
        if (A.b) CHECK(another_rtc_poll(A.b, secs > 0 ? 5 : 0) >= 0);
        if (B.b) CHECK(another_rtc_poll(B.b, secs > 0 ? 5 : 0) >= 0);
        if (now_s() > end) return done ? done(from) : 0;
    }
}
static void settle(double secs) { pump(secs, NULL, 0); }

/* ------------------------------------------------------------------ */
/* The engines' log, for what crossed the wire                          */
/* ------------------------------------------------------------------ */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_cap_lines, g_cap_ok, g_jit_lines, g_jit_ok, g_recv_dec;
static int g_log_lines, g_another_rtc_lines;

static void on_log(void *user, another_rtc_log_level level, const char *line)
{
    CHECK(user == &A);
    CHECK(level >= ANOTHER_RTC_LOG_FATAL && level <= ANOTHER_RTC_LOG_VERBOSE);
    unsigned long long a, b, c, d;
    const char *p;
    pthread_mutex_lock(&g_log_lock);
    g_log_lines++;
    if (strncmp(line, "another-rtc: ", 13) == 0) g_another_rtc_lines++;
    if ((p = strstr(line, "capturer stats: ")) &&
        sscanf(p, "capturer stats: cap_frames=%llu cap_drops=%llu send_ok=%llu send_fail=%llu",
               &a, &b, &c, &d) == 4) {
        g_cap_lines++;
        if (c > 10) g_cap_ok++;
        printf("  audio out: %s\n", line);
    } else if ((p = strstr(line, "recv jitter stats: ")) &&
               sscanf(p, "recv jitter stats: put=%llu reject=%llu full=%llu frame=%llu",
                      &a, &b, &c, &d) == 4) {
        g_jit_lines++;
        if (a > 10) g_jit_ok++;
        printf("  audio in:  %s\n", line);
    } else if ((p = strstr(line, "receiver stats: ")) &&
               sscanf(p, "receiver stats: frames_in=%llu frames_dec=%llu", &a, &b) == 2) {
        if (b > (unsigned long long)g_recv_dec) g_recv_dec = (int)b;
        printf("  video in:  %s\n", line);
    }
    pthread_mutex_unlock(&g_log_lock);
}

/* ------------------------------------------------------------------ */
/* Helpers                                                              */
/* ------------------------------------------------------------------ */

static char g_frame_dir[256];

static another_rtc_backend *open_backend(side *s, uint32_t flags, int log)
{
    another_rtc_config c;
    memset(&c, 0, sizeof(c));
    c.abi = ANOTHER_RTC_ABI_VERSION;
    c.frame_dir = g_frame_dir;
    c.on_event = on_event;
    c.user = s;
    if (log) {
        c.on_log = on_log;
        c.log_user = &A;
        c.log_level = ANOTHER_RTC_LOG_INFO;
    }
    c.flags = flags;
    another_rtc_backend *b = NULL;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_OK);
    CHECK(b);
    s->b = b;
    return b;
}

static another_rtc_peer_config local_cfg(int data, another_rtc_role role)
{
    another_rtc_peer_config c;
    memset(&c, 0, sizeof(c));
    c.data = data;
    c.role = role;
    c.bind_address = "127.0.0.1";
    return c;
}

/* Frames read off a stream within `secs`; the last one's size. */
static int read_frames(const char *name, int want, double secs, int *w, int *h)
{
    intptr_t fd = rtcmv_stream_connect(name);
    CHECK(fd >= 0);
    RtcmvFrameReader *r = rtcmv_frame_reader_new();
    CHECK(r);
    static uint8_t buf[1 << 20];
    int frames = 0;
    double end = now_s() + secs;
    while (frames < want && now_s() < end) {
        settle(0.0);  /* keep both backends' events moving */
        struct pollfd p = { (int)fd, POLLIN, 0 };
        if (poll(&p, 1, 20) <= 0) continue;
        ssize_t n = read((int)fd, buf, sizeof(buf));
        CHECK(n > 0);
        CHECK(rtcmv_frame_reader_feed(r, buf, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        while (rtcmv_frame_reader_take(r, &m)) {
            frames++;
            *w = m.width;
            *h = m.height;
            CHECK(m.format == RTCMV_FMT_I420);
        }
    }
    rtcmv_frame_reader_free(r);
    close((int)fd);
    return frames;
}

/* ------------------------------------------------------------------ */
/* names                                                                */
/* ------------------------------------------------------------------ */

static void t_names(void)
{
    EQ(another_rtc_abi_version(), (ANOTHER_RTC_ABI_MAJOR << 16) | ANOTHER_RTC_ABI_MINOR);
    const int codes[] = { ANOTHER_RTC_OK, ANOTHER_RTC_E_INVALID, ANOTHER_RTC_E_CLOSED, ANOTHER_RTC_E_UNSUPPORTED,
                          ANOTHER_RTC_E_NOMEM, ANOTHER_RTC_E_EXISTS, ANOTHER_RTC_E_STATE, ANOTHER_RTC_E_VERSION,
                          ANOTHER_RTC_E_FAILURE };
    for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); i++)
        CHECK(strcmp(another_rtc_strerror(codes[i]), "unknown status") != 0);
    CHECK(strcmp(another_rtc_strerror(-99), "unknown status") == 0);
    CHECK(strcmp(another_rtc_strerror(5), "unknown status") == 0);

    CHECK(strcmp(another_rtc_media_kind_name(ANOTHER_RTC_VIDEO), "video") == 0);
    CHECK(another_rtc_media_kind_name(0) == NULL && another_rtc_media_kind_name(9) == NULL);
    CHECK(strcmp(another_rtc_direction_name(ANOTHER_RTC_RECVONLY), "recvonly") == 0);
    CHECK(another_rtc_direction_name(4) == NULL);
    CHECK(strcmp(another_rtc_device_kind_name(ANOTHER_RTC_DEVICE_CAMERA), "camera") == 0);
    CHECK(strcmp(another_rtc_connection_state_name(ANOTHER_RTC_CONN_DISCONNECTED), "disconnected") == 0);
    CHECK(another_rtc_connection_state_name(6) == NULL);
    CHECK(strcmp(another_rtc_gathering_state_name(ANOTHER_RTC_GATHERING_INPROGRESS), "inprogress") == 0);
    CHECK(strcmp(another_rtc_signaling_state_name(ANOTHER_RTC_SIGNALING_HAVE_REMOTE_OFFER), "have-remote-offer") == 0);
    CHECK(strcmp(another_rtc_video_direction_name(ANOTHER_RTC_VIDEO_PREVIEW), "preview") == 0);
    CHECK(strcmp(another_rtc_channel_kind_name(ANOTHER_RTC_CHANNEL_HOST), "host") == 0);
    CHECK(strcmp(another_rtc_data_state_name(ANOTHER_RTC_DATA_CLOSED), "closed") == 0);
    CHECK(strcmp(another_rtc_event_type_name(ANOTHER_RTC_EV_DATA_LOW), "dataLow") == 0);
    CHECK(strcmp(another_rtc_event_type_name(ANOTHER_RTC_EV_DEVICE_LOST), "deviceLost") == 0);
    EQ(ANOTHER_RTC_EV_DEVICE_LOST, 12);   /* appended: the values before it are 1.0's */
    CHECK(another_rtc_event_type_name(0) == NULL && another_rtc_event_type_name(13) == NULL);
    static const char *const caps[ANOTHER_RTC_CAP_COUNT] = { "audioDevices", "audioVolume", "cameras",
        "videoDevice", "videoChannel", "autoAnswer", "sdpSanitize", "trickleIce",
        "sharedCapture", "dataChannel", "audioCalls", "videoCalls", "iceRestart", "preview",
        "dataBackpressure" };
    for (int i = 0; i < ANOTHER_RTC_CAP_COUNT; i++)
        CHECK(strcmp(another_rtc_capability_name((another_rtc_cap)(1u << i)), caps[i]) == 0);
    CHECK(another_rtc_capability_name(0) == NULL);
    CHECK(another_rtc_capability_name((another_rtc_cap)3) == NULL);
    CHECK(another_rtc_capability_name((another_rtc_cap)(1u << 20)) == NULL);
}

/* ------------------------------------------------------------------ */
/* open                                                                 */
/* ------------------------------------------------------------------ */

static void t_open(void)
{
    another_rtc_config c;
    memset(&c, 0, sizeof(c));
    another_rtc_backend *b = (another_rtc_backend *)&c;
    EQ(another_rtc_open(NULL, &b), ANOTHER_RTC_E_INVALID);
    CHECK(b == NULL);
    c.abi = ANOTHER_RTC_ABI_VERSION;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_INVALID);           /* no on_event */
    c.on_event = on_event;
    c.user = &A;
    EQ(another_rtc_open(&c, NULL), ANOTHER_RTC_E_INVALID);
    c.abi = (uint32_t)(ANOTHER_RTC_ABI_MAJOR + 1) << 16;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_VERSION);
    c.abi = ANOTHER_RTC_ABI_VERSION + 1;                      /* a later minor */
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_VERSION);
    c.abi = ANOTHER_RTC_ABI_VERSION;
    c.flags = 0x80;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_INVALID);
    c.flags = 0;
    atomic_store(&another_rtc_test_faults, F_PIPE);
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_FAILURE);
    atomic_store(&another_rtc_test_faults, F_THREAD);
    c.flags = ANOTHER_RTC_FLAG_EVENT_THREAD;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_FAILURE);
    atomic_store(&another_rtc_test_faults, 0);
    c.flags = 0;
    for (int k = 1; k <= 2; k++) {
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_NOMEM);
    }
    atomic_store(&another_rtc_test_alloc_fail, 0);
    EQ(another_rtc_close(NULL), ANOTHER_RTC_OK);

    /* A backend's calls refuse what is not theirs to take. */
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_OK);
    uint32_t flags;
    const char *const *names;
    size_t n;
    another_rtc_payload_type *pt;
    another_rtc_device *d;
    another_rtc_status st;
    EQ(another_rtc_poll(NULL, 0), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_poll(b, 0), 0);
    EQ(another_rtc_poll(b, 30), 0);                          /* the timeout */
    EQ(another_rtc_poll_fd(NULL), -1);
    CHECK(another_rtc_poll_fd(b) >= 0);
    EQ(another_rtc_wakeup(NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_log_level(NULL, ANOTHER_RTC_LOG_INFO), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_log_level(b, (another_rtc_log_level)7), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_log_level(b, (another_rtc_log_level)-1), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_log_level(b, ANOTHER_RTC_LOG_DEBUG), ANOTHER_RTC_OK); /* not the sink's owner: kept */
    EQ(another_rtc_capabilities(NULL, &flags), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_capabilities(b, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_capabilities(b, &flags), ANOTHER_RTC_OK);
    EQ(flags, ANOTHER_RTC_CAP_AUDIO_DEVICES | ANOTHER_RTC_CAP_AUDIO_VOLUME | ANOTHER_RTC_CAP_CAMERAS |
              ANOTHER_RTC_CAP_VIDEO_DEVICE | ANOTHER_RTC_CAP_VIDEO_CHANNEL | ANOTHER_RTC_CAP_AUTO_ANSWER |
              ANOTHER_RTC_CAP_SDP_SANITIZE | ANOTHER_RTC_CAP_TRICKLE_ICE | ANOTHER_RTC_CAP_DATA_CHANNEL |
              ANOTHER_RTC_CAP_AUDIO_CALLS | ANOTHER_RTC_CAP_VIDEO_CALLS | ANOTHER_RTC_CAP_DATA_BACKPRESSURE);
    EQ(another_rtc_capability(b, ANOTHER_RTC_CAP_TRICKLE_ICE), 1);
    EQ(another_rtc_capability(b, ANOTHER_RTC_CAP_SHARED_CAPTURE), 0);
    EQ(another_rtc_capability(b, ANOTHER_RTC_CAP_ICE_RESTART), 0);
    EQ(another_rtc_capability(b, ANOTHER_RTC_CAP_PREVIEW), 0);
    EQ(another_rtc_capability(b, (another_rtc_cap)6), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_capability(NULL, ANOTHER_RTC_CAP_PREVIEW), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_codecs(b, ANOTHER_RTC_AUDIO, &names, &n), ANOTHER_RTC_OK);
    CHECK(n == 1 && strcmp(names[0], "opus") == 0);
    EQ(another_rtc_codecs(b, ANOTHER_RTC_VIDEO, &names, &n), ANOTHER_RTC_OK);
    CHECK(n == 1 && strcmp(names[0], "vp8") == 0);
    EQ(another_rtc_codecs(b, (another_rtc_media_kind)3, &names, &n), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_codecs(NULL, ANOTHER_RTC_AUDIO, &names, &n), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_payload_types(b, ANOTHER_RTC_AUDIO, &pt, &n), ANOTHER_RTC_OK);
    CHECK(n == 1 && pt->id == 111 && strcmp(pt->name, "opus") == 0 && pt->clockrate == 48000 &&
          pt->channels == 2 && pt->kind == ANOTHER_RTC_AUDIO);
    another_rtc_free(pt);
    EQ(another_rtc_payload_types(b, ANOTHER_RTC_VIDEO, &pt, &n), ANOTHER_RTC_OK);
    CHECK(n == 1 && pt->id == 96 && strcmp(pt->name, "VP8") == 0 && pt->clockrate == 90000 &&
          pt->channels == 0);
    another_rtc_free(pt);
    another_rtc_free(NULL);
    EQ(another_rtc_payload_types(b, (another_rtc_media_kind)0, &pt, &n), ANOTHER_RTC_E_INVALID);
    atomic_store(&another_rtc_test_alloc_fail, 1);
    EQ(another_rtc_payload_types(b, ANOTHER_RTC_AUDIO, &pt, &n), ANOTHER_RTC_E_NOMEM);
    EQ(another_rtc_status_get(b, &st, 0), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_status_get(NULL, &st, sizeof(st)), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_status_get(b, &st, sizeof(st)), ANOTHER_RTC_OK);
    CHECK(st.abi == ANOTHER_RTC_ABI_VERSION && strcmp(st.name, "another-rtc") == 0 && st.peers == 0 &&
          st.event_thread == 0 && st.capabilities == flags && strcmp(st.frame_dir, "") == 0);
    memset(&st, 0, sizeof(st));
    EQ(another_rtc_status_get(b, &st, sizeof(uint32_t)), ANOTHER_RTC_OK);   /* an older, smaller struct */
    CHECK(st.abi == ANOTHER_RTC_ABI_VERSION && st.name == NULL);
    EQ(another_rtc_enumerate_audio_devices(NULL, &d, &n), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_enumerate_cameras(b, NULL, &n), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_open_preview(b, "self", NULL, NULL), ANOTHER_RTC_E_UNSUPPORTED);
    EQ(another_rtc_open_preview(b, "", NULL, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_close_preview(b, "self"), ANOTHER_RTC_E_UNSUPPORTED);
    EQ(another_rtc_close_preview(NULL, "self"), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_create_peer(NULL, "x", NULL, NULL), ANOTHER_RTC_E_INVALID);
    CHECK(another_rtc_peer(NULL, "x") == NULL && another_rtc_peer(b, NULL) == NULL && another_rtc_peer(b, "x") == NULL);
    CHECK(another_rtc_peer_id(NULL) == NULL);
    EQ(another_rtc_close(b), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* devices                                                              */
/* ------------------------------------------------------------------ */

static void t_devices(void)
{
    another_rtc_backend *b = A.b;
    another_rtc_device *d;
    size_t n;
    EQ(another_rtc_enumerate_audio_devices(b, &d, &n), ANOTHER_RTC_OK);
    int cap = 0, pb = 0, seen_pb = 0;
    for (size_t i = 0; i < n; i++) {
        CHECK(d[i].id && d[i].name);
        if (d[i].kind == ANOTHER_RTC_DEVICE_CAPTURE) { CHECK(!seen_pb); cap++; }
        else { CHECK(d[i].kind == ANOTHER_RTC_DEVICE_PLAYBACK); seen_pb = 1; pb++; }
        printf("  audio %-8s %-24s %s%s\n", another_rtc_device_kind_name(d[i].kind), d[i].id, d[i].name,
               d[i].is_default ? " (default)" : "");
    }
    CHECK(cap >= 1 && pb >= 1);   /* the null backend's, at least */
    another_rtc_free(d);

    setenv("RTCMV_CAMERA", "test", 1);
    EQ(another_rtc_enumerate_cameras(b, &d, &n), ANOTHER_RTC_OK);
    CHECK(n >= 1 && strcmp(d[0].id, "test") == 0 && d[0].kind == ANOTHER_RTC_DEVICE_CAMERA &&
          d[0].facing == 0 && strcmp(d[0].name, "Test pattern") == 0);
    another_rtc_free(d);
    unsetenv("RTCMV_CAMERA");
    EQ(another_rtc_enumerate_cameras(b, &d, &n), ANOTHER_RTC_OK);
    for (size_t i = 0; i < n; i++) CHECK(strcmp(d[i].id, "test") != 0);
    printf("  cameras without the test one: %zu\n", n);
    another_rtc_free(d);

    atomic_store(&another_rtc_test_faults, F_ENUM_AUDIO | F_ENUM_CAMS);
    EQ(another_rtc_enumerate_audio_devices(b, &d, &n), ANOTHER_RTC_E_FAILURE);
    CHECK(d == NULL && n == 0);
    EQ(another_rtc_enumerate_cameras(b, &d, &n), ANOTHER_RTC_E_FAILURE);
    atomic_store(&another_rtc_test_faults, 0);
    for (int k = 1; k <= 2; k++) {
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_enumerate_audio_devices(b, &d, &n), ANOTHER_RTC_E_NOMEM);
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_enumerate_cameras(b, &d, &n), ANOTHER_RTC_E_NOMEM);
    }
    atomic_store(&another_rtc_test_alloc_fail, 0);
}

/* ------------------------------------------------------------------ */
/* call                                                                 */
/* ------------------------------------------------------------------ */

static int call_up(int from) { return connected(&A, "call", from) && connected(&B, "call", from); }

static void t_call(void)
{
    int from = g_nrec;
    another_rtc_pc *a = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
    c.user = &A;
    EQ(another_rtc_create_peer(A.b, "call", &c, &a), ANOTHER_RTC_OK);
    EQ(another_rtc_create_peer(A.b, "call", &c, NULL), ANOTHER_RTC_E_EXISTS);
    CHECK(another_rtc_peer(A.b, "call") == a);
    EQ(another_rtc_add_track(a, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(a, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(a, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_EXISTS);
    B.callee = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    B.auto_attach = 1;
    B.auto_input = "nosuch:microphone";   /* an id the null backend does not know */
    A.route = B.route = 1;
    EQ(another_rtc_set_local_description(a, NULL, NULL), ANOTHER_RTC_OK);   /* the role: an offer */

    /* Our side's media before the answer: rtc-ma and rtc-mv bind the
     * tracks' descriptions, which exist from addTrack on. */
    another_rtc_audio_options ao = ANOTHER_RTC_AUDIO_OPTIONS_INIT;
    ao.output = "nosuch:speaker";
    EQ(another_rtc_attach_audio(a, "mic", &ao), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_audio(a, "mic", NULL), ANOTHER_RTC_OK);           /* one per pc */
    EQ(another_rtc_attach_video_sender(a, "cam", "test"), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(a, "cam", "test"), ANOTHER_RTC_OK);

    CHECK(pump(15.0, call_up, from));
    printf("  call: connected in both directions\n");

    /* The offer, the answer, and what each side said about the tracks. */
    rec *offer = find(&A, "call", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && strcmp(offer->a, "offer") == 0);
    CHECK(strstr(offer->text, "a=rtpmap:111 opus/48000/2"));
    CHECK(strstr(offer->text, "a=rtpmap:96 VP8/90000"));
    CHECK(strstr(offer->text, "a=rtcp-fb:96 nack pli"));
    CHECK(strstr(offer->text, "cname:another-rtc"));
    rec *answer = find(&B, "call", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from);
    CHECK(answer && strcmp(answer->a, "answer") == 0);
    CHECK(strstr(answer->text, "cname:another-rtc"));   /* B's pre-added tracks announce their SSRCs */
    CHECK(find(&A, "call", ANOTHER_RTC_EV_ICE_CANDIDATE, from) && find(&B, "call", ANOTHER_RTC_EV_ICE_CANDIDATE, from));
    CHECK(find(&A, "call", ANOTHER_RTC_EV_GATHERING_STATE, from));
    EQ(count(&B, "call", ANOTHER_RTC_EV_TRACK, from), 2);
    rec *bt = find(&B, "call", ANOTHER_RTC_EV_TRACK, from);
    /* pre-added: before B's answer in B's events, as media_another_rtc.tcl's emit was */
    CHECK(bt < answer);
    char b_audio[64] = "", b_video[64] = "";
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != ANOTHER_RTC_EV_TRACK) continue;
        if (r->i1 == ANOTHER_RTC_AUDIO) { snprintf(b_audio, sizeof(b_audio), "%s", r->a); CHECK(strcmp(r->b, "audio") == 0); }
        else { snprintf(b_video, sizeof(b_video), "%s", r->a); CHECK(strcmp(r->b, "video") == 0); }
    }
    CHECK(*b_audio && *b_video);
    EQ(count(&A, "call", ANOTHER_RTC_EV_TRACK, from), 0);
    rec *fb = find(&B, "call", ANOTHER_RTC_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == ANOTHER_RTC_DEVICE_CAPTURE && strcmp(fb->a, "nosuch:microphone") == 0);
    CHECK(find_error(&B, "call", "attachAudio", from) == NULL);
    fb = find(&A, "call", ANOTHER_RTC_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == ANOTHER_RTC_DEVICE_PLAYBACK && strcmp(fb->a, "nosuch:speaker") == 0);

    rec *pv = find(&A, "call", ANOTHER_RTC_EV_VIDEO_CHANNEL, from);
    CHECK(pv && pv->i1 == ANOTHER_RTC_VIDEO_PREVIEW && pv->i2 == ANOTHER_RTC_CHANNEL_STREAM &&
          strcmp(pv->a, "cam") == 0 && strcmp(pv->b, "video") == 0);
    rec *in = find(&B, "call", ANOTHER_RTC_EV_VIDEO_CHANNEL, from);
    CHECK(in && in->i1 == ANOTHER_RTC_VIDEO_INCOMING && strcmp(in->a, b_video) == 0);
    CHECK(strncmp(in->text, g_frame_dir, strlen(g_frame_dir)) == 0);

    /* Video one way: A's camera, VP8 over the wire, B's frame stream. */
    int w = 0, h = 0;
    int frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  video: %d frames %dx%d read off B's stream\n", frames, w, h);
    CHECK(frames >= 10 && w == 640 && h == 480);
    frames = read_frames(pv->text, 3, 5.0, &w, &h);
    CHECK(frames >= 3 && w == 640 && h == 480);

    /* The device, volume and enable calls. */
    another_rtc_pc *bp = another_rtc_peer(B.b, "call");
    CHECK(bp);
    int mark = g_nrec;
    EQ(another_rtc_set_audio_volume(a, ANOTHER_RTC_DEVICE_CAPTURE, 0.5f), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_volume(a, ANOTHER_RTC_DEVICE_PLAYBACK, 7.0f), ANOTHER_RTC_OK);   /* refused: advisory */
    EQ(another_rtc_set_audio_volume(a, ANOTHER_RTC_DEVICE_CAMERA, 1.0f), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_audio_device(bp, ANOTHER_RTC_DEVICE_PLAYBACK, "nosuch:speaker"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_device(bp, ANOTHER_RTC_DEVICE_CAPTURE, NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_device(bp, ANOTHER_RTC_DEVICE_NONE, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_video_enabled(a, 0), ANOTHER_RTC_OK);
    EQ(another_rtc_set_video_enabled(a, 1), ANOTHER_RTC_OK);
    EQ(another_rtc_set_video_enabled(bp, 1), ANOTHER_RTC_OK);       /* no sender: a no-op */
    EQ(another_rtc_set_video_device(bp, "test"), ANOTHER_RTC_OK);   /* no sender: a no-op */
    EQ(another_rtc_set_video_device(a, "nosuch-camera"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_video_device(a, "test"), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_receiver(bp, b_video), ANOTHER_RTC_OK);  /* one per pc */
    EQ(another_rtc_attach_video_sender(bp, b_audio, NULL), ANOTHER_RTC_OK);     /* no VP8 on it */
    EQ(another_rtc_attach_video_sender(bp, "nosuch", NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_receiver(a, "nosuch"), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, F_RECV_NEW);
    EQ(another_rtc_attach_video_receiver(a, "cam"), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, F_RECV_ATTACH);
    EQ(another_rtc_attach_video_receiver(a, "cam"), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, F_SENDER_NEW);
    EQ(another_rtc_attach_video_sender(bp, b_video, NULL), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, 0);
    settle(0.3);
    rec *e = find_error(&A, "call", "setAudioVolume", mark);
    CHECK(e && e->i1 == 0 && e->i2 == ANOTHER_RTC_DEVICE_PLAYBACK);
    e = find_error(&B, "call", "setAudioDevice", mark);
    CHECK(e && e->i1 == 0 && e->i2 == ANOTHER_RTC_DEVICE_PLAYBACK);
    CHECK(count(&B, "call", ANOTHER_RTC_EV_ERROR, mark) == 4);   /* device, no VP8, no track, sender_new */
    fb = find(&A, "call", ANOTHER_RTC_EV_DEVICE_FALLBACK, mark);
    CHECK(fb && fb->i1 == ANOTHER_RTC_DEVICE_CAMERA && strcmp(fb->a, "nosuch-camera") == 0);
    EQ(count(&A, "call", ANOTHER_RTC_EV_DEVICE_FALLBACK, mark), 1);
    EQ(count(&A, "call", ANOTHER_RTC_EV_ERROR, mark), 4);         /* volume, no track, two receivers */
    CHECK(find_error(&A, "call", "attachVideoReceiver", mark)->i1 == 0);

    /* Video still flows after the swaps. */
    frames = read_frames(in->text, 3, 10.0, &w, &h);
    CHECK(frames >= 3);

    /* The stats. */
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(a, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.connection_state == ANOTHER_RTC_CONN_CONNECTED && s.signaling_state == ANOTHER_RTC_SIGNALING_STABLE);
    CHECK(*s.local_candidate && *s.remote_candidate && *s.local_address && *s.remote_address);
    CHECK(s.tracks == 2 && s.audio_capture && s.audio_playback && s.video_sender && !s.video_receiver);
    CHECK(s.rtp_packets_sent == -1 && s.rtp_bytes_received == -1 && s.data_open == 0);
    printf("  stats: %s <-> %s\n", s.local_address, s.remote_address);
    EQ(another_rtc_pc_stats(bp, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.tracks == 2 && s.video_receiver && !s.video_sender && s.audio_capture && s.audio_playback);
    EQ(another_rtc_pc_stats(bp, &s, 0), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_pc_stats(NULL, &s, sizeof(s)), ANOTHER_RTC_E_INVALID);
    another_rtc_status st;
    EQ(another_rtc_status_get(B.b, &st, sizeof(st)), ANOTHER_RTC_OK);
    CHECK(st.peers == 1 && strcmp(st.frame_dir, g_frame_dir) == 0);

    /* The speaker swap that failed kept B's player; back to the default. */
    EQ(another_rtc_set_audio_device(bp, ANOTHER_RTC_DEVICE_PLAYBACK, ""), ANOTHER_RTC_OK);
    EQ(another_rtc_pc_stats(bp, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_playback);

    settle(1.5);   /* audio both ways for a while */

    /* Close the answerer first, then the offerer; rtc-ma counts at teardown. */
    EQ(another_rtc_close_peer(bp), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(bp), ANOTHER_RTC_OK);
    CHECK(another_rtc_peer(B.b, "call") == NULL);
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    pthread_mutex_lock(&g_log_lock);
    printf("  audio: %d capturers sent, %d players received; video decoded %d frames\n",
           g_cap_ok, g_jit_ok, g_recv_dec);
    CHECK(g_cap_lines >= 2 && g_cap_ok >= 2 && g_jit_lines >= 2 && g_jit_ok >= 2 && g_recv_dec >= 10);
    pthread_mutex_unlock(&g_log_lock);
    A.route = B.route = 0;
    B.auto_attach = 0;
}

/* ------------------------------------------------------------------ */
/* lost                                                                 */
/* ------------------------------------------------------------------ */

static int lost_seen(side *s, const char *pc, another_rtc_device_kind kind, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == ANOTHER_RTC_EV_DEVICE_LOST &&
            strcmp(g_rec[i].pc, pc) == 0 && g_rec[i].i1 == (int)kind)
            return 1;
    return 0;
}
static int lost_cap(int from) { return lost_seen(&A, "lost", ANOTHER_RTC_DEVICE_CAPTURE, from); }
static int lost_play(int from) { return lost_seen(&A, "lost", ANOTHER_RTC_DEVICE_PLAYBACK, from); }

static void t_lost(void)
{
    another_rtc_pc *pc = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(A.b, "lost", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    another_rtc_audio_options o = ANOTHER_RTC_AUDIO_OPTIONS_INIT;
    o.input = "null:0";   /* the null backend's own: a pinned capture device */
    EQ(another_rtc_attach_audio(pc, "a", &o), ANOTHER_RTC_OK);
    settle(0.1);
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_capture && s.audio_playback);
    RtcmaCapturer *cap = another_rtc_test_audio_side(pc, ANOTHER_RTC_DEVICE_CAPTURE);
    RtcmaPlayer *play = another_rtc_test_audio_side(pc, ANOTHER_RTC_DEVICE_PLAYBACK);
    CHECK(cap && play);

    /* The pinned microphone goes away: its device stops behind rtc-ma's
     * back, the null backend notifies, and the host hears deviceLost. */
    int from = g_nrec;
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(5.0, lost_cap, from));
    rec *r = find(&A, "lost", ANOTHER_RTC_EV_DEVICE_LOST, from);
    CHECK(strcmp(r->a, "null:0") == 0 && strstr(r->text, "capture device null:0 stopped"));
    printf("  lost: %s\n", r->text);
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(!s.audio_capture && s.audio_playback);
    /* Brought back on the default; heard once. */
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_CAPTURE, ""), ANOTHER_RTC_OK);
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_capture && s.audio_playback);
    settle(0.2);
    EQ(count(&A, "lost", ANOTHER_RTC_EV_DEVICE_LOST, from), 1);
    EQ(count(&A, "lost", ANOTHER_RTC_EV_ERROR, from), 0);

    /* The speaker (miniaudio's notification, as a backend posts it): the
     * default's id is "". */
    from = g_nrec;
    rtcma_test_player_notify(play, RTCMA_TEST_NOTIFY_STOPPED);
    CHECK(pump(5.0, lost_play, from));
    r = find(&A, "lost", ANOTHER_RTC_EV_DEVICE_LOST, from);
    CHECK(strcmp(r->a, "") == 0 && strstr(r->text, "playback device (default) stopped"));
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_capture && !s.audio_playback);
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_PLAYBACK, NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_playback);

    /* A loss that is over before the host polls (brought back meanwhile)
     * is not said; nor is one of a pc closed meanwhile. */
    from = g_nrec;
    cap = another_rtc_test_audio_side(pc, ANOTHER_RTC_DEVICE_CAPTURE);
    rtcma_test_capturer_notify(cap, RTCMA_TEST_NOTIFY_STOPPED);
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_CAPTURE, NULL), ANOTHER_RTC_OK);
    settle(0.2);
    EQ(count(&A, "lost", ANOTHER_RTC_EV_DEVICE_LOST, from), 0);
    rtcma_test_capturer_notify(cap, RTCMA_TEST_NOTIFY_STOPPED);
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    settle(0.2);
    EQ(count(&A, "lost", ANOTHER_RTC_EV_DEVICE_LOST, from), 0);

    /* A caller built against 1.0 does not know deviceLost: it hears the
     * advisory attachAudio error, with the side's kind. Its sides have no
     * watchdog (rtc-ma could not start one: said in the log), and
     * miniaudio's own notification still tells. */
    side L = { .name = "L" };
    another_rtc_config lc;
    memset(&lc, 0, sizeof(lc));
    lc.abi = (uint32_t)ANOTHER_RTC_ABI_MAJOR << 16;   /* 1.0 */
    lc.frame_dir = g_frame_dir;
    lc.on_event = on_event;
    lc.user = &L;
    another_rtc_backend *lb = NULL;
    EQ(another_rtc_open(&lc, &lb), ANOTHER_RTC_OK);
    EQ(another_rtc_create_peer(lb, "old", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    int lines = g_another_rtc_lines;
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_WATCH_THREAD);
    EQ(another_rtc_attach_audio(pc, "a", NULL), ANOTHER_RTC_OK);
    atomic_store(&rtcma_test_faults, 0);
    CHECK(g_another_rtc_lines >= lines + 2);   /* the capturer's and the player's */
    CHECK(another_rtc_poll(lb, 50) >= 0);
    from = g_nrec;
    rtcma_test_capturer_stop_device(another_rtc_test_audio_side(pc, ANOTHER_RTC_DEVICE_CAPTURE));
    rec *e = NULL;
    for (double end = now_s() + 5; now_s() < end && !(e = find_error(&L, "old", "attachAudio", from)); )
        CHECK(another_rtc_poll(lb, 10) >= 0);
    CHECK(e && e->i1 == 0 && e->i2 == ANOTHER_RTC_DEVICE_CAPTURE && strstr(e->text, "stopped"));
    EQ(count(&L, "old", ANOTHER_RTC_EV_DEVICE_LOST, from), 0);
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(!s.audio_capture && s.audio_playback);
    EQ(another_rtc_close(lb), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* data                                                                 */
/* ------------------------------------------------------------------ */

static int data_open(int from)
{
    int a = 0, b = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->type == ANOTHER_RTC_EV_DATA_CHANNEL && r->i1 == ANOTHER_RTC_DATA_OPEN && strcmp(r->pc, "file") == 0) {
            if (r->s == &A) a = 1; else b = 1;
        }
    }
    return a && b && count(&A, "file", ANOTHER_RTC_EV_DATA_LOW, from) && count(&B, "file", ANOTHER_RTC_EV_DATA_LOW, from);
}
static int g_want_msgs;
/* Both sides' last word on the channel is open, with the same label. */
static int same_channel(int from)
{
    rec *a = NULL, *b = NULL;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].type == ANOTHER_RTC_EV_DATA_CHANNEL && strcmp(g_rec[i].pc, "file") == 0)
            *(g_rec[i].s == &A ? &a : &b) = &g_rec[i];
    return a && b && a->i1 == ANOTHER_RTC_DATA_OPEN && b->i1 == ANOTHER_RTC_DATA_OPEN && strcmp(a->a, b->a) == 0;
}
#define BURST 512   /* 8 MiB in 16 KiB chunks */
static int b_got(int from) { return count(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, from) >= g_want_msgs; }
static int a_got(int from) { return count(&A, "file", ANOTHER_RTC_EV_DATA_MESSAGE, from) >= g_want_msgs; }
static int both_closed(int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].type == ANOTHER_RTC_EV_DATA_CHANNEL && g_rec[i].i1 == ANOTHER_RTC_DATA_CLOSED &&
            strcmp(g_rec[i].pc, "file") == 0) n |= g_rec[i].s == &A ? 1 : 2;
    return n == 3;
}

static void t_data(void)
{
    int from = g_nrec;
    another_rtc_pc *a = NULL;
    another_rtc_peer_config c = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(A.b, "file", &c, &a), ANOTHER_RTC_OK);
    size_t amount;
    EQ(another_rtc_send_data(a, "x", 1), ANOTHER_RTC_E_STATE);         /* no channel yet */
    EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_close_data(a), ANOTHER_RTC_OK);                     /* a no-op */
    B.callee = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(another_rtc_open_data_channel(a, NULL), ANOTHER_RTC_OK);         /* the offer comes by itself */
    EQ(another_rtc_open_data_channel(a, "other"), ANOTHER_RTC_OK);      /* one channel: a no-op */
    EQ(another_rtc_set_local_description(a, NULL, "offer"), ANOTHER_RTC_OK);  /* on its way already */
    CHECK(pump(15.0, data_open, from));
    EQ(count(&A, "file", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from), 1);
    rec *o = find(&A, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    CHECK(strcmp(o->a, "file") == 0);
    o = find(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    CHECK(strcmp(o->a, "file") == 0);
    printf("  data: open on both sides\n");

    /* Binary both ways, NULs and all. */
    another_rtc_pc *b = another_rtc_peer(B.b, "file");
    static char big[40000];
    for (size_t i = 0; i < sizeof(big); i++) big[i] = (char)(i * 7);
    int mark = g_nrec;
    EQ(another_rtc_send_data(a, "a\0b", 3), ANOTHER_RTC_OK);
    EQ(another_rtc_send_data(a, big, sizeof(big)), ANOTHER_RTC_OK);
    EQ(another_rtc_send_data(a, NULL, 0), ANOTHER_RTC_OK);
    EQ(another_rtc_send_data(a, NULL, 5), ANOTHER_RTC_E_INVALID);
    g_want_msgs = 3;
    CHECK(pump(10.0, b_got, mark));
    rec *m = find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark);
    CHECK(m->size == 3 && memcmp(m->text, "a\0b", 3) == 0);
    m = find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, (int)(m - g_rec) + 1);
    CHECK(m->size == sizeof(big) && memcmp(m->text, big, sizeof(big)) == 0);
    m = find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, (int)(m - g_rec) + 1);
    CHECK(m->size == 0);
    /* The sends left the buffer low: one dataLow of ours, coalesced. */
    EQ(count(&A, "file", ANOTHER_RTC_EV_DATA_LOW, mark), 1);
    EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_OK);
    CHECK(amount <= ANOTHER_RTC_DATA_LOW);
    EQ(another_rtc_buffered_amount(a, NULL), ANOTHER_RTC_E_INVALID);
    mark = g_nrec;
    for (int i = 0; i < 5; i++) {
        char msg[16];
        int n = snprintf(msg, sizeof(msg), "pong %d", i);
        EQ(another_rtc_send_data(b, msg, (size_t)n), ANOTHER_RTC_OK);
    }
    g_want_msgs = 5;
    CHECK(pump(10.0, a_got, mark));
    int k = 0;
    for (int i = mark; i < g_nrec; i++) {
        if (g_rec[i].s != &A || g_rec[i].type != ANOTHER_RTC_EV_DATA_MESSAGE) continue;
        char want[16];
        snprintf(want, sizeof(want), "pong %d", k++);
        CHECK(strcmp(g_rec[i].text, want) == 0);   /* in order */
    }
    /* No memory for a message as it is pulled: it waits in libdatachannel,
     * said in the log, and comes in the next round. */
    for (int k = 1; k <= 2; k++) {   /* the item, its bytes */
        mark = g_nrec;
        int lines = g_another_rtc_lines;
        EQ(another_rtc_send_data(a, "late", 4), ANOTHER_RTC_OK);
        for (double t = now_s() + 0.3; now_s() < t; ) CHECK(another_rtc_poll(A.b, 5) >= 0);
        atomic_store(&another_rtc_test_alloc_fail, k);
        CHECK(another_rtc_poll(B.b, 0) >= 0);
        atomic_store(&another_rtc_test_alloc_fail, 0);
        EQ(count(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark), 0);
        CHECK(g_another_rtc_lines > lines);
        g_want_msgs = 1;
        CHECK(pump(5.0, b_got, mark));
        CHECK(strcmp(find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark)->text, "late") == 0);
    }
    /* A window's worth at once: the buffer fills, and the drain is the
     * engine's own dataLow. */
    mark = g_nrec;
    for (int i = 0; i < BURST; i++)
        EQ(another_rtc_send_data(a, big, ANOTHER_RTC_DATA_CHUNK), ANOTHER_RTC_OK);
    EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_OK);
    printf("  data: %d chunks at once, %zu bytes buffered\n", BURST, amount);
    CHECK(amount > ANOTHER_RTC_DATA_LOW);   /* full: the dataLow that follows is the engine's */
    g_want_msgs = BURST;
    CHECK(pump(30.0, b_got, mark));
    CHECK(count(&A, "file", ANOTHER_RTC_EV_DATA_LOW, mark) >= 1);
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(a, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.data_open && s.data_messages_sent == 3 + 2 + BURST &&
          s.data_messages_received == 5 && s.data_bytes_received == 5 * 6);
    EQ(another_rtc_pc_stats(b, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.data_messages_received == 3 + 2 + BURST && s.tracks == 0);

    /* A channel error (libdatachannel's, through the seam): fatal. */
    mark = g_nrec;
    another_rtc_test_dc_error(a, "boom");
    settle(0.1);
    rec *e = find_error(&A, "file", "dataChannel", mark);
    CHECK(e && e->i1 == 1 && strcmp(e->text, "boom") == 0);

    /* Close: both sides hear it; a send after is refused by libdatachannel. */
    mark = g_nrec;
    EQ(another_rtc_close_data(a), ANOTHER_RTC_OK);
    CHECK(pump(10.0, both_closed, mark));
    EQ(another_rtc_send_data(a, "late", 4), ANOTHER_RTC_OK);
    settle(0.1);
    e = find_error(&A, "file", "sendData", mark);
    CHECK(e && e->i1 == 0);
    printf("  data: closed on both sides\n");

    /* The next transfer's channel, over the same association: A's closed
     * one is replaced, and B takes the new one in place of its closed one. */
    mark = g_nrec;
    EQ(another_rtc_open_data_channel(a, "again"), ANOTHER_RTC_OK);
    CHECK(pump(10.0, data_open, mark));
    CHECK(strcmp(find(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, mark)->a, "again") == 0);
    EQ(another_rtc_send_data(a, "re", 2), ANOTHER_RTC_OK);
    g_want_msgs = 1;
    CHECK(pump(10.0, b_got, mark));
    /* Both sides open the next one at once (glare): both keep the channel
     * with the lower stream id, and it carries messages both ways. */
    mark = g_nrec;
    EQ(another_rtc_close_data(a), ANOTHER_RTC_OK);
    CHECK(pump(10.0, both_closed, mark));
    mark = g_nrec;
    EQ(another_rtc_open_data_channel(a, "glare-a"), ANOTHER_RTC_OK);
    EQ(another_rtc_open_data_channel(b, "glare-b"), ANOTHER_RTC_OK);
    settle(1.0);
    CHECK(same_channel(mark));
    int sent = g_nrec;
    EQ(another_rtc_send_data(a, "ga", 2), ANOTHER_RTC_OK);
    EQ(another_rtc_send_data(b, "gb", 2), ANOTHER_RTC_OK);
    g_want_msgs = 1;
    CHECK(pump(5.0, a_got, sent) && pump(5.0, b_got, sent));
    CHECK(strcmp(find(&A, "file", ANOTHER_RTC_EV_DATA_MESSAGE, sent)->text, "gb") == 0);
    CHECK(strcmp(find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, sent)->text, "ga") == 0);
    for (int i = mark; i < g_nrec; i++)   /* the channel dropped is dropped quietly */
        CHECK(g_rec[i].type != ANOTHER_RTC_EV_DATA_CHANNEL || g_rec[i].i1 == ANOTHER_RTC_DATA_OPEN);
    printf("  data: glare: %d channel events, one channel kept\n", count(NULL, "file", ANOTHER_RTC_EV_DATA_CHANNEL, mark));

    /* The offerer goes first this time, then the answerer's backend. */
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(b), ANOTHER_RTC_OK);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* flood                                                                */
/* ------------------------------------------------------------------ */

static int flood_open(int from)
{
    int a = 0, b = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->type == ANOTHER_RTC_EV_DATA_CHANNEL && r->i1 == ANOTHER_RTC_DATA_OPEN && strcmp(r->pc, "flood") == 0) {
            if (r->s == &A) a = 1; else b = 1;
        }
    }
    return a && b;
}

#define FLOOD 4096   /* 64 MiB in ANOTHER_RTC_DATA_CHUNK messages */
/* What may wait for a receiver that does not poll: libdatachannel's
 * receive queue, 1024 messages (RECV_QUEUE_LIMIT), and nothing of ours. */
#define FLOOD_HELD (1024L * ANOTHER_RTC_DATA_CHUNK)

static void t_flood(void)
{
    int from = g_nrec;
    another_rtc_pc *a = NULL;
    another_rtc_peer_config c = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(A.b, "flood", &c, &a), ANOTHER_RTC_OK);
    B.callee = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(another_rtc_open_data_channel(a, NULL), ANOTHER_RTC_OK);
    CHECK(pump(15.0, flood_open, from));
    another_rtc_pc *b = another_rtc_peer(B.b, "flood");
    CHECK(b);
    g_flood_next = g_flood_bad = 0;

    /* A sends as fast as its window lets it; B does not poll. A is held
     * back once B's side is full: its buffer stays over the window for a
     * second, with most of the flood unsent. */
    static uint8_t m[ANOTHER_RTC_DATA_CHUNK];
    int sent = 0;
    double held_since = 0, end = now_s() + 30;
    while (now_s() < end && sent < FLOOD) {
        size_t amount;
        EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_OK);
        if (amount < ANOTHER_RTC_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
            sent++;
            held_since = 0;
            continue;
        }
        if (held_since == 0) held_since = now_s();
        else if (now_s() - held_since > 1.0) break;
        CHECK(another_rtc_poll(A.b, 5) >= 0);
    }
    size_t ours = another_rtc_test_queued_bytes(B.b);
    long theirs = another_rtc_test_dc_pending(b);
    printf("  flood: B not polling: A sent %d of %d chunks (%.1f MiB), B holds %zu bytes in its queue, "
           "%.1f MiB in libdatachannel's\n", sent, FLOOD, sent * (double)ANOTHER_RTC_DATA_CHUNK / 1048576.0,
           ours, theirs / 1048576.0);
    CHECK(held_since != 0 && sent < FLOOD);   /* flow control held A back */
    EQ(ours, 0);                              /* no message is copied into B's queue */
    CHECK(theirs > 0 && theirs <= FLOOD_HELD);
    EQ(count(&B, "flood", ANOTHER_RTC_EV_DATA_MESSAGE, from), 0);

    /* B drains, A sends the rest: every message, in order and intact. */
    end = now_s() + 120;
    while (now_s() < end && g_flood_next < FLOOD) {
        size_t amount;
        EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_OK);
        while (sent < FLOOD && amount < ANOTHER_RTC_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
            sent++;
            amount += sizeof(m);
        }
        CHECK(another_rtc_poll(A.b, 0) >= 0);
        CHECK(another_rtc_poll(B.b, 5) >= 0);
        CHECK(another_rtc_test_queued_bytes(B.b) == 0);
    }
    printf("  flood: B received %d of %d, %d bad\n", g_flood_next, FLOOD, g_flood_bad);
    EQ(g_flood_next, FLOOD);
    EQ(g_flood_bad, 0);
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(b, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.data_messages_received == FLOOD && s.data_bytes_received == (int64_t)FLOOD * ANOTHER_RTC_DATA_CHUNK);

    /* What A sends right before it closes the channel reaches B before
     * the close, though B polls only after both arrived. */
    from = g_nrec;
    for (int i = 0; i < 8; i++) {
        flood_fill(m, (uint32_t)(FLOOD + i));
        EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
    }
    EQ(another_rtc_close_data(a), ANOTHER_RTC_OK);
    for (double t = now_s() + 2; now_s() < t; ) CHECK(another_rtc_poll(A.b, 5) >= 0);
    CHECK(another_rtc_test_dc_pending(b) > 0);   /* they wait in libdatachannel */
    for (double t = now_s() + 5; now_s() < t && !find(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, from); )
        settle(0.01);
    rec *closed = find(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    CHECK(closed && closed->i1 == ANOTHER_RTC_DATA_CLOSED);
    EQ(count(&B, "flood", ANOTHER_RTC_EV_DATA_MESSAGE, from), 8);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_DATA_MESSAGE && strcmp(g_rec[i].pc, "flood") == 0)
            CHECK(&g_rec[i] < closed);
    EQ(g_flood_next, FLOOD + 8);
    EQ(g_flood_bad, 0);

    /* The next channel flooded until A is held back, then both pcs closed
     * with B's side full (libdatachannel's SCTP thread waiting for room):
     * the close does not wait on it. */
    from = g_nrec;
    EQ(another_rtc_open_data_channel(a, "again"), ANOTHER_RTC_OK);
    CHECK(pump(10.0, flood_open, from));
    g_flood_next = 0;
    sent = 0;
    held_since = 0;
    end = now_s() + 30;
    while (now_s() < end && sent < FLOOD) {
        size_t amount;
        EQ(another_rtc_buffered_amount(a, &amount), ANOTHER_RTC_OK);
        if (amount < ANOTHER_RTC_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
            sent++;
            held_since = 0;
            continue;
        }
        if (held_since == 0) held_since = now_s();
        else if (now_s() - held_since > 1.0) break;
        CHECK(another_rtc_poll(A.b, 5) >= 0);
    }
    CHECK(held_since != 0 && another_rtc_test_dc_pending(b) > 0);
    double t0 = now_s();
    EQ(another_rtc_close_peer(b), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    printf("  flood: closed full in %.0f ms\n", (now_s() - t0) * 1000);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* sdp                                                                  */
/* ------------------------------------------------------------------ */

static char *offer_of(side *s, const char *id, int video, int *from_out)
{
    int from = g_nrec;
    another_rtc_pc *pc = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(s->b, id, &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDONLY), ANOTHER_RTC_OK);
    if (video) EQ(another_rtc_add_track(pc, "v", ANOTHER_RTC_VIDEO, ANOTHER_RTC_RECVONLY), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(pc, "", ""), ANOTHER_RTC_OK);
    rec *r = NULL;
    for (int i = 0; i < 400 && !(r = find(s, id, ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from)); i++) settle(0.01);
    CHECK(r);
    if (from_out) *from_out = from;
    return strdup(r->text);
}

/* Insert `add` after the first line starting with `after`. */
static char *insert_after(const char *sdp, const char *after, const char *add)
{
    const char *p = strstr(sdp, after);
    CHECK(p);
    p = strstr(p, "\r\n");
    CHECK(p);
    p += 2;
    size_t n = strlen(sdp) + strlen(add) + 1;
    char *out = malloc(n);
    snprintf(out, n, "%.*s%s%s", (int)(p - sdp), sdp, add, p);
    return out;
}

static char *replace_all(const char *s, const char *a, const char *b)
{
    size_t n = strlen(s) * 2 + 64;
    char *out = malloc(n), *o = out;
    while (*s) {
        if (strncmp(s, a, strlen(a)) == 0) { o += sprintf(o, "%s", b); s += strlen(a); }
        else *o++ = *s++;
    }
    *o = 0;
    return out;
}

static void t_sdp(void)
{
    /* B answers an offer with extmaps and transport-cc, as libwebrtc makes:
     * echoed as they are, and stripped under ANOTHER_RTC_FLAG_SANITIZE_SDP. */
    char *offer = offer_of(&A, "x1", 0, NULL);
    char *o2 = insert_after(offer, "a=rtpmap:111",
        "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\n"
        "a=extmap-allow-mixed\r\n"
        "a=rtcp-fb:111 transport-cc\r\n");
    another_rtc_backend *keep = B.b;
    side S = { .name = "S" };
    another_rtc_backend *sb = open_backend(&S, ANOTHER_RTC_FLAG_SANITIZE_SDP, 0);
    EQ(another_rtc_capability(sb, ANOTHER_RTC_CAP_SDP_SANITIZE), 0);
    for (int sanitize = 0; sanitize < 2; sanitize++) {
        another_rtc_backend *b = sanitize ? sb : keep;
        side *sd = sanitize ? &S : &B;
        int from = g_nrec;
        another_rtc_pc *pc = NULL;
        another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_ANSWERER);
        EQ(another_rtc_create_peer(b, "x1", &c, &pc), ANOTHER_RTC_OK);
        EQ(another_rtc_set_remote_description(pc, o2, "offer"), ANOTHER_RTC_OK);
        rec *r = NULL;
        for (int i = 0; i < 400 && !(r = find(sd, "x1", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from)); i++) {
            settle(0.0);
            CHECK(another_rtc_poll(sb, 5) >= 0);
        }
        CHECK(r && strcmp(r->a, "answer") == 0);
        int has = strstr(r->text, "a=extmap:") != NULL || strstr(r->text, "transport-cc") != NULL;
        printf("  sdp: answer %s extmap/transport-cc%s\n", has ? "keeps" : "has no",
               sanitize ? " (sanitized)" : "");
        CHECK(has == !sanitize);
        /* one line: libdatachannel's own track, reported by it */
        EQ(count(sd, "x1", ANOTHER_RTC_EV_TRACK, from), 1);
        EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    }
    free(o2);
    free(offer);
    EQ(another_rtc_close_peer(another_rtc_peer(A.b, "x1")), ANOTHER_RTC_OK);

    /* A two-line offer whose video is H264 only: no track of ours for that
     * line (nothing we decode), nor for the audio line, which a track of
     * ours has already. */
    int from;
    offer = offer_of(&A, "x2", 1, &from);
    char *h2 = replace_all(offer, "VP8/90000", "H264/90000");
    from = g_nrec;
    another_rtc_pc *pc = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(B.b, "x2", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "mine", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);  /* has mid "audio" */
    EQ(another_rtc_set_remote_description(pc, h2, "offer"), ANOTHER_RTC_OK);
    settle(0.3);
    printf("  sdp: H264-only video line: %d track events\n", count(&B, "x2", ANOTHER_RTC_EV_TRACK, from));
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_TRACK && strcmp(g_rec[i].pc, "x2") == 0)
            CHECK(g_rec[i].i1 == ANOTHER_RTC_VIDEO);   /* libdatachannel's, not ours: ours was "mine" */
    free(h2);
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);

    /* The same offer to a pc with video off: the video line gets no track
     * of ours, the audio line one. */
    from = g_nrec;
    c.disable_video = 1;
    EQ(another_rtc_create_peer(B.b, "x2", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "v", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_attach_video_sender(pc, "v", NULL), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_attach_video_receiver(pc, "v"), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_set_remote_description(pc, offer, "offer"), ANOTHER_RTC_OK);
    settle(0.3);
    rec *t = find(&B, "x2", ANOTHER_RTC_EV_TRACK, from);
    CHECK(t && t->i1 == ANOTHER_RTC_AUDIO);   /* ours, pre-added, before libdatachannel's video */
    free(offer);
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(another_rtc_peer(A.b, "x2")), ANOTHER_RTC_OK);
    EQ(another_rtc_close(sb), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* errors                                                               */
/* ------------------------------------------------------------------ */

static void t_errors(void)
{
    another_rtc_backend *b = A.b;
    another_rtc_pc *pc = NULL, *x = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    const char *bad_url[] = { "foo://bar" };
    const char *null_url[] = { NULL };

    /* create_peer's refusals */
    EQ(another_rtc_create_peer(b, "", &c, &pc), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_create_peer(b, NULL, &c, &pc), ANOTHER_RTC_E_INVALID);
    c.ice_server_count = 1;
    EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_E_INVALID);       /* no array */
    c.ice_servers = null_url;
    EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_E_INVALID);
    c.ice_servers = bad_url;
    EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_E_FAILURE);       /* libdatachannel refuses it */
    c.ice_server_count = 0;
    c.role = (another_rtc_role)9;
    EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_E_INVALID);
    c.role = ANOTHER_RTC_ROLE_AUTO;
    for (int k = 1; k <= 2; k++) {
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_E_NOMEM);
    }
    atomic_store(&another_rtc_test_alloc_fail, 0);
    EQ(another_rtc_create_peer(b, "e", NULL, &pc), ANOTHER_RTC_OK);            /* the defaults */
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);

    int from = g_nrec;
    EQ(another_rtc_create_peer(b, "e", &c, &pc), ANOTHER_RTC_OK);

    /* argument checks */
    EQ(another_rtc_add_track(NULL, "t", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_track(pc, "", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_track(pc, "t", (another_rtc_media_kind)0, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_track(pc, "t", ANOTHER_RTC_AUDIO, (another_rtc_direction)9), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_local_description(pc, NULL, "rollback"), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_local_description(NULL, NULL, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_remote_description(pc, NULL, "offer"), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_remote_description(pc, "v=0", NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_remote_description(pc, "v=0", "bogus"), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_remote_candidate(pc, "", NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_attach_audio(pc, NULL, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_attach_video_sender(pc, "", NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_attach_video_receiver(pc, NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_set_audio_volume(pc, ANOTHER_RTC_DEVICE_NONE, 1.0f), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_send_data(pc, "x", (size_t)INT32_MAX + 1), ANOTHER_RTC_E_INVALID);
    /* before attach: no-ops */
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_CAPTURE, "x"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_volume(pc, ANOTHER_RTC_DEVICE_CAPTURE, 0.3f), ANOTHER_RTC_OK);

    /* error events */
    EQ(another_rtc_set_remote_description(pc, "not an sdp", "offer"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(pc, NULL, "answer"), ANOTHER_RTC_OK);  /* no offer to answer */
    EQ(another_rtc_add_remote_candidate(pc, "candidate:garbage", "audio"), ANOTHER_RTC_OK);
    EQ(another_rtc_add_remote_candidate(pc, "candidate:1 1 UDP 1 127.0.0.1 9 typ host", NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "v", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_audio(pc, "nosuch", NULL), ANOTHER_RTC_OK);          /* fatal: no such track */
    EQ(another_rtc_attach_audio(pc, "v", NULL), ANOTHER_RTC_OK);               /* fatal: no Opus on it */
    atomic_store(&another_rtc_test_faults, F_START);
    EQ(another_rtc_attach_audio(pc, "a", NULL), ANOTHER_RTC_OK);               /* both sides advisory */
    atomic_store(&another_rtc_test_faults, 0);
    /* the sides left closed open now, at the volume asked meanwhile */
    EQ(another_rtc_set_audio_volume(pc, ANOTHER_RTC_DEVICE_PLAYBACK, 0.25f), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_CAPTURE, "nosuch:mic"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_PLAYBACK, NULL), ANOTHER_RTC_OK);
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.audio_capture && s.audio_playback);
    EQ(another_rtc_attach_video_sender(pc, "v", "nosuch-camera"), ANOTHER_RTC_OK);
    EQ(another_rtc_open_data_channel(pc, "chan"), ANOTHER_RTC_OK);   /* not a data pc: allowed */
    settle(0.2);
    rec *e = find_error(&A, "e", "setRemoteDescription", from);
    CHECK(e && e->i1 == 1 && strcmp(e->b, "offer") == 0);
    printf("  errors: bad sdp: %s\n", e->text);
    e = find_error(&A, "e", "setLocalDescription", from);
    CHECK(e && e->i1 == 1);
    e = find_error(&A, "e", "addRemoteCandidate", from);
    CHECK(e && e->i1 == 0 && e->i2 == ANOTHER_RTC_DEVICE_NONE);
    int fatal = 0, capture = 0, playback = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &A || r->type != ANOTHER_RTC_EV_ERROR || strcmp(r->a, "attachAudio") != 0) continue;
        if (r->i1) fatal++;
        else if (r->i2 == ANOTHER_RTC_DEVICE_CAPTURE) capture++;
        else if (r->i2 == ANOTHER_RTC_DEVICE_PLAYBACK) playback++;
    }
    EQ(fatal, 2);
    EQ(capture, 1);
    EQ(playback, 1);
    rec *fb = find(&A, "e", ANOTHER_RTC_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == ANOTHER_RTC_DEVICE_CAPTURE && strcmp(fb->a, "nosuch:mic") == 0);
    /* the camera: unknown, then the default (none in a container) or kept */
    e = find_error(&A, "e", "attachVideoSender", from);
    fb = find(&A, "e", ANOTHER_RTC_EV_DEVICE_FALLBACK, (int)(fb - g_rec) + 1);
    CHECK((e && e->i1 == 0) || (fb && fb->i1 == ANOTHER_RTC_DEVICE_CAMERA));
    CHECK(find(&A, "e", ANOTHER_RTC_EV_VIDEO_CHANNEL, from));          /* the preview stream is there */
    if (e) {
        /* no camera at all: the sender waits; a swap to one that opens
         * works, and one to an unknown camera after keeps it */
        int m = g_nrec;
        EQ(another_rtc_set_video_device(pc, "nosuch-camera-2"), ANOTHER_RTC_OK);   /* none, nothing kept */
        settle(0.1);
        CHECK(find_error(&A, "e", "setVideoDevice", m));
        m = g_nrec;
        EQ(another_rtc_set_video_device(pc, "test"), ANOTHER_RTC_OK);
        EQ(another_rtc_set_video_device(pc, "nosuch-camera"), ANOTHER_RTC_OK);
        settle(0.1);
        fb = find(&A, "e", ANOTHER_RTC_EV_DEVICE_FALLBACK, m);
        CHECK(fb && fb->i1 == ANOTHER_RTC_DEVICE_CAMERA);   /* kept "test" */
        CHECK(!find_error(&A, "e", "setVideoDevice", m));
    }
    another_rtc_close_peer(pc);

    /* a closed pc answers ANOTHER_RTC_E_CLOSED to everything but close */
    size_t amount;
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(NULL), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_track(pc, "t", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_local_description(pc, NULL, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_remote_description(pc, "v=0", "offer"), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_add_remote_candidate(pc, "candidate:x", NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_open_data_channel(pc, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_send_data(pc, "x", 1), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_buffered_amount(pc, &amount), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_close_data(pc), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_attach_audio(pc, "a", NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_audio_device(pc, ANOTHER_RTC_DEVICE_CAPTURE, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_audio_volume(pc, ANOTHER_RTC_DEVICE_CAPTURE, 1.0f), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_attach_video_sender(pc, "v", NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_attach_video_receiver(pc, "v"), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_video_enabled(pc, 1), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_video_device(pc, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_pc_stats(pc, &s, sizeof(s)), ANOTHER_RTC_E_CLOSED);
    CHECK(strcmp(another_rtc_peer_id(pc), "e") == 0);   /* the memory stays */
    EQ(another_rtc_create_peer(b, "e", &c, &x), ANOTHER_RTC_OK);   /* the id is free */
    CHECK(x != pc && another_rtc_peer(b, "e") == x);

    /* out of turn */
    another_rtc_pc *ans = NULL;
    another_rtc_peer_config ac = local_cfg(1, ANOTHER_RTC_ROLE_ANSWERER);
    EQ(another_rtc_create_peer(b, "ans", &ac, &ans), ANOTHER_RTC_OK);
    EQ(another_rtc_open_data_channel(ans, NULL), ANOTHER_RTC_E_STATE);
    from = g_nrec;
    atomic_store(&another_rtc_test_faults, F_CREATE_DC);
    EQ(another_rtc_open_data_channel(x, NULL), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, 0);
    settle(0.1);
    e = find_error(&A, "e", "openDataChannel", from);
    CHECK(e && e->i1 == 1);
    atomic_store(&another_rtc_test_alloc_fail, 1);
    EQ(another_rtc_open_data_channel(x, NULL), ANOTHER_RTC_E_NOMEM);
    EQ(another_rtc_add_track(x, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_alloc_fail, 1);
    EQ(another_rtc_add_track(x, "b", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_NOMEM);
    atomic_store(&another_rtc_test_alloc_fail, 2);
    EQ(another_rtc_add_track(x, "c", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_NOMEM);
    atomic_store(&another_rtc_test_alloc_fail, 3);   /* the track's name, after libdatachannel took it */
    EQ(another_rtc_add_track(x, "d", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_NOMEM);
    atomic_store(&another_rtc_test_alloc_fail, 0);
    from = g_nrec;
    atomic_store(&another_rtc_test_faults, F_ADD_TRACK);
    EQ(another_rtc_add_track(x, "f", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, 0);
    settle(0.05);
    e = find_error(&A, "e", "addTrack", from);
    CHECK(e && e->i1 == 1);
    /* the same mid twice: libdatachannel's call, an error event if it refuses */
    from = g_nrec;
    EQ(another_rtc_add_track(x, "a2", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    settle(0.1);
    printf("  errors: a second audio line: %s\n",
           find_error(&A, "e", "addTrack", from) ? "refused" : "taken");

    /* allocations failing in the events: each lost, and said in the log */
    for (int k = 1; k <= 3; k++) {   /* the item, its op, its reason */
        int lines = g_another_rtc_lines;
        from = g_nrec;
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_attach_audio(x, "nosuch", NULL), ANOTHER_RTC_OK);
        atomic_store(&another_rtc_test_alloc_fail, 0);
        settle(0.05);
        CHECK(count(&A, "e", ANOTHER_RTC_EV_ERROR, from) == 0 && g_another_rtc_lines > lines);
    }
    EQ(another_rtc_close_peer(x), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(ans), ANOTHER_RTC_OK);

    /* No audio device at all: both sides advisory, the pc goes on. */
    from = g_nrec;
    EQ(another_rtc_create_peer(b, "nodev", &c, &x), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(x, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, F_NO_DEVICE);
    EQ(another_rtc_attach_audio(x, "a", NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_set_audio_device(x, ANOTHER_RTC_DEVICE_CAPTURE, "nosuch:mic"), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, 0);
    settle(0.05);
    EQ(count(&A, "nodev", ANOTHER_RTC_EV_ERROR, from), 3);
    e = find_error(&A, "nodev", "attachAudio", from);
    CHECK(e && e->i1 == 0 && e->i2 == ANOTHER_RTC_DEVICE_CAPTURE && strstr(e->text, "no capture device"));
    CHECK(find_error(&A, "nodev", "setAudioDevice", from)->i2 == ANOTHER_RTC_DEVICE_CAPTURE);
    EQ(count(&A, "nodev", ANOTHER_RTC_EV_DEVICE_FALLBACK, from), 0);

    /* Events lost to memory in translation: dropped, and said. */
    int lines = g_another_rtc_lines;
    from = g_nrec;
    atomic_store(&another_rtc_test_faults, F_EVENT_OOM);
    EQ(another_rtc_set_local_description(x, NULL, NULL), ANOTHER_RTC_OK);
    usleep(200000);
    settle(0.1);
    atomic_store(&another_rtc_test_faults, 0);
    EQ(count(&A, "nodev", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from), 0);
    CHECK(g_another_rtc_lines > lines);
    EQ(another_rtc_close_peer(x), ANOTHER_RTC_OK);

    /* A two-line offer: libdatachannel refusing our tracks for it is
     * advisory (the offer still applies); allocations failing anywhere in
     * it lose what they must and nothing else. */
    char *offer = offer_of(&A, "two", 1, NULL);
    from = g_nrec;
    EQ(another_rtc_create_peer(B.b, "two", &c, &x), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, F_ADD_TRACK);
    EQ(another_rtc_set_remote_description(x, offer, "offer"), ANOTHER_RTC_OK);
    atomic_store(&another_rtc_test_faults, 0);
    settle(0.2);
    int adv = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_ERROR && strcmp(g_rec[i].a, "setRemoteDescription") == 0 &&
            g_rec[i].i1 == 0 && strstr(g_rec[i].text, "track for ")) adv++;
    EQ(adv, 2);
    CHECK(find(&B, "two", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from));   /* answered all the same */
    EQ(another_rtc_close_peer(x), ANOTHER_RTC_OK);
    int answered = 0;
    for (int k = 1; k <= 24; k++) {
        char id[16];
        snprintf(id, sizeof(id), "two%d", k);
        EQ(another_rtc_create_peer(B.b, id, &c, &x), ANOTHER_RTC_OK);
        from = g_nrec;
        atomic_store(&another_rtc_test_alloc_fail, k);
        EQ(another_rtc_set_remote_description(x, offer, "offer"), ANOTHER_RTC_OK);
        atomic_store(&another_rtc_test_alloc_fail, 0);
        settle(0.05);
        answered += find(&B, id, ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from) != NULL;
        EQ(another_rtc_close_peer(x), ANOTHER_RTC_OK);
    }
    printf("  errors: two-line offer, an allocation failing: %d of 24 answered\n", answered);
    free(offer);
    EQ(another_rtc_close_peer(another_rtc_peer(A.b, "two")), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* threads                                                              */
/* ------------------------------------------------------------------ */

static void *poll_forever(void *arg)
{
    side *s = arg;
    long n = another_rtc_poll(s->b, -1);
    return (void *)n;
}

static void *poll_long(void *arg)
{
    side *s = arg;
    long n = another_rtc_poll(s->b, 400);
    return (void *)n;
}

static void t_threads(void)
{
    /* another-rtc's own thread delivers; another_rtc_poll is refused. */
    side T = { .name = "T" };
    another_rtc_backend *tb = open_backend(&T, ANOTHER_RTC_FLAG_EVENT_THREAD, 0);
    EQ(another_rtc_poll(tb, 0), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_poll_fd(tb), -1);
    another_rtc_status st;
    EQ(another_rtc_status_get(tb, &st, sizeof(st)), ANOTHER_RTC_OK);
    CHECK(st.event_thread == 1);
    another_rtc_pc *pc = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    int from = g_nrec;
    EQ(another_rtc_create_peer(tb, "t", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(pc, NULL, "offer"), ANOTHER_RTC_OK);
    double end = now_s() + 5;
    while (now_s() < end && !atomic_load(&g_t_offer)) usleep(1000);
    CHECK(atomic_load(&g_t_offer));
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);   /* from this thread, while that one may deliver */
    /* events still coming from libdatachannel go to the closed pc: dropped */
    EQ(another_rtc_create_peer(tb, "t2", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(pc, NULL, NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_close(tb), ANOTHER_RTC_OK);         /* with a live pc and the thread busy */
    /* The thread is joined: its events can be read now. */
    CHECK(find(&T, "t", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from));
    CHECK(!pthread_equal(T.thread, pthread_self()));

    /* Two threads may not poll one backend at once; close waits for none. */
    pthread_t th;
    CHECK(pthread_create(&th, NULL, poll_long, &A) == 0);
    usleep(100000);
    EQ(another_rtc_poll(A.b, 0), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_close(A.b), ANOTHER_RTC_E_STATE);
    void *rv;
    pthread_join(th, &rv);
    CHECK((long)rv >= 0);

    /* A poll that waits for ever is woken. */
    CHECK(pthread_create(&th, NULL, poll_forever, &A) == 0);
    usleep(100000);
    EQ(another_rtc_wakeup(A.b), ANOTHER_RTC_OK);
    pthread_join(th, &rv);
    EQ((long)rv, 0);
    /* and the descriptor shows a wakeup, then drains */
    EQ(another_rtc_wakeup(A.b), ANOTHER_RTC_OK);
    struct pollfd p = { another_rtc_poll_fd(A.b), POLLIN, 0 };
    EQ(poll(&p, 1, 0), 1);
    EQ(another_rtc_poll(A.b, 0), 0);
    EQ(poll(&p, 1, 0), 0);

    /* The log level, the sink's owner's (A). */
    EQ(another_rtc_set_log_level(A.b, ANOTHER_RTC_LOG_WARNING), ANOTHER_RTC_OK);
    EQ(another_rtc_set_log_level(A.b, ANOTHER_RTC_LOG_INFO), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* close                                                                */
/* ------------------------------------------------------------------ */

static void t_close(void)
{
    /* A pc whose events are queued, closed before they are delivered. */
    another_rtc_pc *pc = NULL;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    EQ(another_rtc_create_peer(A.b, "q", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_audio(pc, "nosuch", NULL), ANOTHER_RTC_OK);   /* an error event queued */
    EQ(another_rtc_set_local_description(pc, NULL, NULL), ANOTHER_RTC_OK);
    usleep(100000);
    int from = g_nrec;
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    settle(0.2);
    EQ(count(NULL, "q", ANOTHER_RTC_EV_ERROR, from) + count(NULL, "q", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from), 0);

    /* Poll and close refused from inside the callback; close_peer inside
     * the pc's own event stops its later events of the same round. A data
     * pc pair: B's channel arrives open, an item of two events (open,
     * dataLow), and B closes its pc in the first. */
    from = g_nrec;
    A.route = B.route = 1;
    B.callee = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    A.poll_in_cb = 1;
    B.close_in = 1;
    B.close_on = ANOTHER_RTC_EV_DATA_CHANNEL;
    EQ(another_rtc_create_peer(A.b, "file", &(another_rtc_peer_config){ .data = 1, .bind_address = "127.0.0.1" }, &pc),
       ANOTHER_RTC_OK);
    EQ(another_rtc_open_data_channel(pc, "file"), ANOTHER_RTC_OK);
    double end = now_s() + 10;
    while (now_s() < end && !find(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from)) settle(0.01);
    settle(0.3);
    CHECK(A.poll_in_cb == 0 && B.close_in == 0);
    rec *open = find(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    CHECK(open && open->i1 == ANOTHER_RTC_DATA_OPEN);
    EQ(count(&B, "file", ANOTHER_RTC_EV_DATA_LOW, from), 0);   /* the second event of the item */
    CHECK(another_rtc_peer(B.b, "file") == NULL);
    A.route = B.route = 0;

    /* The backend with live pcs, B's first, then A's. */
    another_rtc_pc *p2 = NULL;
    EQ(another_rtc_create_peer(B.b, "live", &c, &p2), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(p2, "v", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(p2, "v", "test"), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_receiver(p2, "v"), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(p2, NULL, NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_close(B.b), ANOTHER_RTC_OK);
    B.b = NULL;
    EQ(another_rtc_close(A.b), ANOTHER_RTC_OK);
    A.b = NULL;
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    unsetenv("RTCMV_CAMERA");
    snprintf(g_frame_dir, sizeof(g_frame_dir), "%s/another-rtc-test-XXXXXX",
             getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    CHECK(mkdtemp(g_frame_dir));
    A.peer = &B;
    B.peer = &A;

    printf("names\n");   t_names();
    printf("open\n");    t_open();
    /* A frame stream a crashed run left behind: bound, never unlinked, so
     * it refuses connections. The first open sweeps it. */
    struct sockaddr_un sa = { .sun_family = AF_UNIX };
    CHECK(snprintf(sa.sun_path, sizeof(sa.sun_path), "%s/tv-stale.sock", g_frame_dir) < (int)sizeof(sa.sun_path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    CHECK(fd >= 0 && bind(fd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    close(fd);
    CHECK(access(sa.sun_path, F_OK) == 0);
    open_backend(&A, 0, 1);
    CHECK(access(sa.sun_path, F_OK) != 0);
    open_backend(&B, 0, 0);
    printf("devices\n"); t_devices();
    printf("call\n");    t_call();
    printf("lost\n");    t_lost();
    printf("data\n");    t_data();
    printf("flood\n");   t_flood();
    printf("sdp\n");     t_sdp();
    printf("errors\n");  t_errors();
    printf("threads\n"); t_threads();
    printf("close\n");   t_close();

    for (int i = 0; i < g_nrec; i++) free(g_rec[i].text);
    rmdir(g_frame_dir);
    printf("test_another_rtc: ok (%d events, %d log lines)\n", g_nrec, g_log_lines);
    return 0;
}
