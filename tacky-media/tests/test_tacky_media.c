/* test_tacky_media: tacky_media.h end to end, two backends in one process.
 *
 * Built with src/tacky_media.c compiled again under TACKY_MEDIA_TESTING (its seams:
 * allocations and named engine calls that fail on demand) and linked with
 * rtc-ma's null-backend variant, so the audio runs where no sound card is:
 * the null device plays and captures, through the same data callbacks.
 * Video comes from rtc-mv's synthetic camera (device id "test").
 *
 *   names     the ABI, the status texts, every enum's name
 *   redact    common.c's ar_redact: ICE passwords in SDP, in libjuice's and
 *             JSON-ish lines, a ufrag beside one, TURN URLs' user:pass@;
 *             what is no secret left alone; the cut at the buffer
 *   open      tacky_media_open's refusals and the backend calls' argument checks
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
 *             the advisory attachAudio error instead; the camera unplugged,
 *             deviceLost of kind camera (an older caller the advisory
 *             attachVideoSender error), setVideoDevice bringing one back
 *   data      a data pc pair: the initiator's channel, open and dataLow on
 *             both sides, binary messages both ways, buffered amount, close
 *   flood     a sender flooding a data channel whose receiver does not poll:
 *             nothing of it in the receiver's queue, libdatachannel's queue
 *             bounded, the sender held back by flow control; then every
 *             message delivered, in order and intact
 *   sdp       an offer with extmaps answered with and without
 *             TACKY_MEDIA_FLAG_SANITIZE_SDP, a line with no codec of ours,
 *             a line with VP8 at two payload types sending
 *   orphans   a peer's track whose pc closes before it is polled, and one
 *             no memory takes: deleted, none left in libdatachannel
 *   errors    every refusal and every error event: bad SDP, a closed pc,
 *             duplicates, out of turn, unsupported, the engines failing,
 *             allocations failing
 *   threads   TACKY_MEDIA_FLAG_EVENT_THREAD, poll from two threads, wakeup,
 *             poll and close from inside the callback
 *   close     close in every order: pc before backend, backend with live
 *             pcs, a pc whose events are queued, from inside its own event
 *
 * Every wait is bounded; a check that fails names its line and exits 1. */

#define _GNU_SOURCE
#include "tacky_media.h"
#include "rtcma.h"
#include "rtcmv.h"
#include "../src/audio_recover.h"

#include <rtc/rtc.h>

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

/* src/tacky_media.c's seams (TACKY_MEDIA_TESTING). */
extern _Atomic int tacky_media_test_alloc_fail;
extern _Atomic unsigned tacky_media_test_faults;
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
extern void tacky_media_test_dc_error(tacky_media_pc *pc, const char *reason);
extern size_t tacky_media_test_queued_bytes(tacky_media_backend *b);
extern long tacky_media_test_dc_pending(tacky_media_pc *pc);
extern void *tacky_media_test_audio_side(tacky_media_pc *pc, tacky_media_device_kind kind);
extern void tacky_media_test_audio_recover(int confirm_ms);
extern void tacky_media_test_audio_pin(tacky_media_pc *pc, tacky_media_device_kind kind, const char *id);
/* src/common.c's (common.h). */
extern size_t ar_redact(const char *in, char *out, size_t cap);
/* rtc-ma's (rtcma_testnull, rtc-ma/src/rtcma_internal.h). */
#define RTCMA_TEST_NOTIFY_STOPPED 1
#define RTCMA_FAULT_DEVICE_START (1u << 3)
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
    tacky_media_event_type type;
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
    tacky_media_backend *b;
    side *peer;
    int route;               /* forward descriptions and candidates to peer */
    tacky_media_peer_config callee; /* what a pc the peer offers is created with */
    int auto_attach;         /* attach audio and video on a peer's track */
    const char *auto_input;  /* the capture id auto_attach asks for */
    pthread_t thread;        /* where the last event came */
    int close_in;            /* close the pc in its first event of this type */
    tacky_media_event_type close_on;
    int poll_in_cb, close_in_cb;
};

static side A = { .name = "A" }, B = { .name = "B" };

static void route(side *s, const tacky_media_event *ev)
{
    side *o = s->peer;
    if (!o || !s->route) return;
    tacky_media_pc *pc = tacky_media_peer(o->b, ev->pc);
    if (ev->type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION) {
        if (!pc && strcmp(ev->u.local_description.sdp_type, "offer") == 0)
            EQ(tacky_media_create_peer(o->b, ev->pc, &o->callee, &pc), TACKY_MEDIA_OK);
        if (pc)
            EQ(tacky_media_set_remote_description(pc, ev->u.local_description.sdp,
                                            ev->u.local_description.sdp_type), TACKY_MEDIA_OK);
    } else if (ev->type == TACKY_MEDIA_EV_ICE_CANDIDATE && pc) {
        EQ(tacky_media_add_remote_candidate(pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid),
           TACKY_MEDIA_OK);
    }
}

static _Atomic int g_t_offer;   /* the event thread's side T saw its offer */

/* The flood's messages: TACKY_MEDIA_DATA_CHUNK bytes, the first four the
 * message's number, the rest a pattern of it. */
static int g_flood_next, g_flood_bad;
static void flood_fill(uint8_t *m, uint32_t k)
{
    memcpy(m, &k, 4);
    for (size_t i = 4; i < TACKY_MEDIA_DATA_CHUNK; i++) m[i] = (uint8_t)(k * 31 + i);
}
static void flood_check(const uint8_t *m, size_t size)
{
    static uint8_t want[TACKY_MEDIA_DATA_CHUNK];
    flood_fill(want, (uint32_t)g_flood_next);
    if (size != sizeof(want) || memcmp(m, want, size) != 0) g_flood_bad++;
    g_flood_next++;
}

static void on_event(void *user, const tacky_media_event *ev)
{
    side *s = user;
    s->thread = pthread_self();
    CHECK(ev->pc && tacky_media_event_type_name(ev->type));
    CHECK(g_nrec < MAXREC);
    rec *r = &g_rec[g_nrec++];
    memset(r, 0, sizeof(*r));
    r->s = s;
    r->type = ev->type;
    snprintf(r->pc, sizeof(r->pc), "%s", ev->pc);
    CHECK(ev->peer == NULL || strcmp(tacky_media_peer_id(ev->peer), ev->pc) == 0);
    switch (ev->type) {
    case TACKY_MEDIA_EV_LOCAL_DESCRIPTION:
        r->text = strdup(ev->u.local_description.sdp);
        snprintf(r->a, sizeof(r->a), "%s", ev->u.local_description.sdp_type);
        break;
    case TACKY_MEDIA_EV_ICE_CANDIDATE:
        r->text = strdup(ev->u.ice_candidate.candidate);
        snprintf(r->a, sizeof(r->a), "%s", ev->u.ice_candidate.mid);
        break;
    case TACKY_MEDIA_EV_GATHERING_STATE:
        r->i1 = ev->u.gathering_state.state;
        break;
    case TACKY_MEDIA_EV_CONNECTION_STATE:
        r->i1 = ev->u.connection_state.state;
        break;
    case TACKY_MEDIA_EV_TRACK:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.track.track);
        snprintf(r->b, sizeof(r->b), "%s", ev->u.track.mid);
        r->i1 = ev->u.track.kind;
        break;
    case TACKY_MEDIA_EV_VIDEO_CHANNEL:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.video_channel.track);
        snprintf(r->b, sizeof(r->b), "%s", ev->u.video_channel.mid);
        r->i1 = ev->u.video_channel.direction;
        r->i2 = ev->u.video_channel.channel.kind;
        r->text = strdup(ev->u.video_channel.channel.name);
        CHECK(ev->u.video_channel.channel.id == NULL);
        break;
    case TACKY_MEDIA_EV_DEVICE_FALLBACK:
        r->i1 = ev->u.device_fallback.kind;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.device_fallback.id);
        r->text = strdup(ev->u.device_fallback.reason);
        break;
    case TACKY_MEDIA_EV_ERROR:
        snprintf(r->a, sizeof(r->a), "%s", ev->u.error.op);
        r->text = strdup(ev->u.error.reason);
        r->i1 = ev->u.error.fatal;
        r->i2 = ev->u.error.kind;
        snprintf(r->b, sizeof(r->b), "%s", ev->u.error.sdp_type ? ev->u.error.sdp_type : "");
        CHECK(*ev->u.error.reason);
        break;
    case TACKY_MEDIA_EV_DATA_CHANNEL:
        r->i1 = ev->u.data_channel.state;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.data_channel.label);
        break;
    case TACKY_MEDIA_EV_DATA_MESSAGE:
        r->size = ev->u.data_message.size;
        if (strcmp(ev->pc, "flood") == 0) {   /* checked here, not kept */
            flood_check(ev->u.data_message.bytes, r->size);
            break;
        }
        r->text = malloc(r->size + 1);
        memcpy(r->text, ev->u.data_message.bytes, r->size);
        r->text[r->size] = 0;
        break;
    case TACKY_MEDIA_EV_DATA_LOW:
        break;
    case TACKY_MEDIA_EV_DEVICE_LOST:
        r->i1 = ev->u.device_lost.kind;
        snprintf(r->a, sizeof(r->a), "%s", ev->u.device_lost.id);
        r->text = strdup(ev->u.device_lost.reason);
        break;
    }
    if (s->name[0] == 'T' && ev->type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION) atomic_store(&g_t_offer, 1);
    if (s->poll_in_cb) {
        s->poll_in_cb = 0;
        EQ(tacky_media_poll(s->b, 0), TACKY_MEDIA_E_STATE);
        EQ(tacky_media_close(s->b), TACKY_MEDIA_E_STATE);
    }
    if (s->close_in && ev->type == s->close_on) {
        s->close_in = 0;
        EQ(tacky_media_close_peer(ev->peer), TACKY_MEDIA_OK);
        return;
    }
    if (s->auto_attach && ev->type == TACKY_MEDIA_EV_TRACK) {
        if (ev->u.track.kind == TACKY_MEDIA_AUDIO) {
            tacky_media_audio_options o = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
            o.input = s->auto_input;
            EQ(tacky_media_attach_audio(ev->peer, ev->u.track.track, &o), TACKY_MEDIA_OK);
        } else {
            EQ(tacky_media_attach_video_receiver(ev->peer, ev->u.track.track), TACKY_MEDIA_OK);
        }
    }
    route(s, ev);
}

/* The n-th (0-based) record of side s, pc, type matching, from `from` on. */
static rec *find(side *s, const char *pc, tacky_media_event_type type, int from)
{
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && (!pc || strcmp(g_rec[i].pc, pc) == 0))
            return &g_rec[i];
    return NULL;
}

static int count(side *s, const char *pc, tacky_media_event_type type, int from)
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
        if ((!s || g_rec[i].s == s) && g_rec[i].type == TACKY_MEDIA_EV_ERROR &&
            strcmp(g_rec[i].pc, pc) == 0 && strcmp(g_rec[i].a, op) == 0)
            return &g_rec[i];
    return NULL;
}

static int connected(side *s, const char *pc, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_CONNECTION_STATE &&
            strcmp(g_rec[i].pc, pc) == 0 && g_rec[i].i1 == TACKY_MEDIA_CONN_CONNECTED)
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
        if (A.b) CHECK(tacky_media_poll(A.b, secs > 0 ? 5 : 0) >= 0);
        if (B.b) CHECK(tacky_media_poll(B.b, secs > 0 ? 5 : 0) >= 0);
        if (now_s() > end) return done ? done(from) : 0;
    }
}
static void settle(double secs) { pump(secs, NULL, 0); }

/* ------------------------------------------------------------------ */
/* The engines' log, for what crossed the wire                          */
/* ------------------------------------------------------------------ */

static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_cap_lines, g_cap_ok, g_jit_lines, g_jit_ok, g_recv_dec;
static int g_log_lines, g_tacky_media_lines;
/* Every line while g_keep is set, for what they must not say. */
static char **g_kept;
static int g_nkept, g_keep;

static void kept_clear(void)
{
    pthread_mutex_lock(&g_log_lock);
    for (int i = 0; i < g_nkept; i++) free(g_kept[i]);
    free(g_kept);
    g_kept = NULL;
    g_nkept = 0;
    pthread_mutex_unlock(&g_log_lock);
}

static void keep(int on)
{
    pthread_mutex_lock(&g_log_lock);
    g_keep = on;
    pthread_mutex_unlock(&g_log_lock);
}

/* The kept lines that say `needle`. */
static int kept_with(const char *needle)
{
    int n = 0;
    pthread_mutex_lock(&g_log_lock);
    for (int i = 0; i < g_nkept; i++)
        if (strstr(g_kept[i], needle)) n++;
    pthread_mutex_unlock(&g_log_lock);
    return n;
}

static void on_log(void *user, tacky_media_log_level level, const char *line)
{
    CHECK(user == &A);
    CHECK(level >= TACKY_MEDIA_LOG_FATAL && level <= TACKY_MEDIA_LOG_VERBOSE);
    unsigned long long a, b, c, d;
    const char *p;
    pthread_mutex_lock(&g_log_lock);
    g_log_lines++;
    if (g_keep) {
        char **k = realloc(g_kept, (size_t)(g_nkept + 1) * sizeof(*k));
        CHECK(k && (k[g_nkept] = strdup(line)));
        g_kept = k;
        g_nkept++;
    }
    if (strncmp(line, "datachannel: ", 13) == 0) g_tacky_media_lines++;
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

static tacky_media_backend *open_backend(side *s, uint32_t flags, int log)
{
    tacky_media_config c;
    memset(&c, 0, sizeof(c));
    c.abi = TACKY_MEDIA_ABI_VERSION;
    c.frame_dir = g_frame_dir;
    c.on_event = on_event;
    c.user = s;
    if (log) {
        c.on_log = on_log;
        c.log_user = &A;
        c.log_level = TACKY_MEDIA_LOG_INFO;
    }
    c.flags = flags;
    tacky_media_backend *b = NULL;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_OK);
    CHECK(b);
    s->b = b;
    return b;
}

static tacky_media_peer_config local_cfg(int data, tacky_media_role role)
{
    tacky_media_peer_config c;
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
    EQ(tacky_media_abi_version(), (TACKY_MEDIA_ABI_MAJOR << 16) | TACKY_MEDIA_ABI_MINOR);
    const int codes[] = { TACKY_MEDIA_OK, TACKY_MEDIA_E_INVALID, TACKY_MEDIA_E_CLOSED, TACKY_MEDIA_E_UNSUPPORTED,
                          TACKY_MEDIA_E_NOMEM, TACKY_MEDIA_E_EXISTS, TACKY_MEDIA_E_STATE, TACKY_MEDIA_E_VERSION,
                          TACKY_MEDIA_E_FAILURE };
    for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); i++)
        CHECK(strcmp(tacky_media_strerror(codes[i]), "unknown status") != 0);
    CHECK(strcmp(tacky_media_strerror(-99), "unknown status") == 0);
    CHECK(strcmp(tacky_media_strerror(5), "unknown status") == 0);

    CHECK(strcmp(tacky_media_media_kind_name(TACKY_MEDIA_VIDEO), "video") == 0);
    CHECK(tacky_media_media_kind_name(0) == NULL && tacky_media_media_kind_name(9) == NULL);
    CHECK(strcmp(tacky_media_direction_name(TACKY_MEDIA_RECVONLY), "recvonly") == 0);
    CHECK(tacky_media_direction_name(4) == NULL);
    CHECK(strcmp(tacky_media_device_kind_name(TACKY_MEDIA_DEVICE_CAMERA), "camera") == 0);
    CHECK(strcmp(tacky_media_connection_state_name(TACKY_MEDIA_CONN_DISCONNECTED), "disconnected") == 0);
    CHECK(tacky_media_connection_state_name(6) == NULL);
    CHECK(strcmp(tacky_media_gathering_state_name(TACKY_MEDIA_GATHERING_INPROGRESS), "inprogress") == 0);
    CHECK(strcmp(tacky_media_signaling_state_name(TACKY_MEDIA_SIGNALING_HAVE_REMOTE_OFFER), "have-remote-offer") == 0);
    CHECK(strcmp(tacky_media_video_direction_name(TACKY_MEDIA_VIDEO_PREVIEW), "preview") == 0);
    CHECK(strcmp(tacky_media_channel_kind_name(TACKY_MEDIA_CHANNEL_HOST), "host") == 0);
    CHECK(strcmp(tacky_media_data_state_name(TACKY_MEDIA_DATA_CLOSED), "closed") == 0);
    CHECK(strcmp(tacky_media_event_type_name(TACKY_MEDIA_EV_DATA_LOW), "dataLow") == 0);
    CHECK(strcmp(tacky_media_event_type_name(TACKY_MEDIA_EV_DEVICE_LOST), "deviceLost") == 0);
    EQ(TACKY_MEDIA_EV_DEVICE_LOST, 12);   /* appended: the values before it are 1.0's */
    CHECK(tacky_media_event_type_name(0) == NULL && tacky_media_event_type_name(13) == NULL);
    static const char *const caps[TACKY_MEDIA_CAP_COUNT] = { "audioDevices", "audioVolume", "cameras",
        "videoDevice", "videoChannel", "autoAnswer", "sdpSanitize", "trickleIce",
        "sharedCapture", "dataChannel", "audioCalls", "videoCalls", "iceRestart", "preview",
        "dataBackpressure", "renegotiate", "screenCapture", "multiReceive", "recvonlyOffer",
        "sendonly", "frameTransform", "simulcast", "certificate", "screenTrack" };
    for (int i = 0; i < TACKY_MEDIA_CAP_COUNT; i++)
        CHECK(strcmp(tacky_media_capability_name((tacky_media_cap)(1u << i)), caps[i]) == 0);
    CHECK(tacky_media_capability_name(0) == NULL);
    CHECK(tacky_media_capability_name((tacky_media_cap)3) == NULL);
    CHECK(tacky_media_capability_name((tacky_media_cap)(1u << 24)) == NULL);
}

/* ------------------------------------------------------------------ */
/* open                                                                 */
/* ------------------------------------------------------------------ */

/* ------------------------------------------------------------------ */
/* redact                                                               */
/* ------------------------------------------------------------------ */

static void redacts(const char *in, const char *want)
{
    char out[512];
    size_t n = ar_redact(in, out, sizeof(out));
    if (strcmp(out, want) != 0 || n != strlen(want)) {
        fprintf(stderr, "ar_redact(\"%s\")\n  is \"%s\"\n want \"%s\"\n", in, out, want);
        exit(1);
    }
}

static void t_redact(void)
{
    /* SDP, as libdatachannel logs a remote description at verbose */
    redacts("Setting remote description: v=0\r\na=ice-ufrag:Ab1x\r\na=ice-pwd:S3cretPwd0123456789abcd\r\n",
            "Setting remote description: v=0\r\na=ice-ufrag:***\r\na=ice-pwd:***\r\n");
    /* libjuice's lines, and libwebrtc's */
    redacts("Parsed remote description: ufrag=\"uf1\", pwd=\"pw1\", candidates=2",
            "Parsed remote description: ufrag=\"***\", pwd=\"***\", candidates=2");
    redacts("Set ICE ufrag: uf3 pwd: pw3 on transport audio",
            "Set ICE ufrag: *** pwd: *** on transport audio");
    /* libwebrtc's candidates, IPv4 and IPv6 */
    redacts("Gathered candidate: Cand[:2134748263:1:udp:2121867007:10.13.13.x:33285:host::0:mciz:"
            "3zx20YT4W1fj5OmnZB0eUn+n:3:10:0]",
            "Gathered candidate: Cand[:2134748263:1:udp:2121867007:10.13.13.x:33285:host::0:***:***:3:10:0]");
    redacts("Cand[0:1:1:udp:1:[2001:db8::1]:9:host:[::]:0:uf:pw:1:10:0], next",
            "Cand[0:1:1:udp:1:[2001:db8::1]:9:host:[::]:0:***:***:1:10:0], next");
    /* JSON-ish */
    redacts("{\"type\":\"answer\",\"ice-pwd\":\"pw2\",\"iceUfrag\": \"uf2\"}",
            "{\"type\":\"answer\",\"ice-pwd\":\"***\",\"iceUfrag\": \"***\"}");
    redacts("{\"urls\":\"turn:relay\",\"username\":\"u\",\"credential\":\"c'\"}",
            "{\"urls\":\"turn:relay\",\"username\":\"u\",\"credential\":\"***'\"}");
    redacts("ICE_PWD=x; Password = y", "ICE_PWD=***; Password = ***");
    /* TURN URLs */
    redacts("Invalid ICE server URL: turn:alice:hunter2@turn.example:3478?transport=udp",
            "Invalid ICE server URL: turn:***@turn.example:3478?transport=udp");
    redacts("turns:1696700000%3Aalice:p%40ss@[::1]:5349 refused", "turns:***@[::1]:5349 refused");
    redacts("\"TURNS://bob:pw@relay\", stun:s:p@x", "\"TURNS://***@relay\", stun:***@x");
    /* no secret: as it was */
    const char *as_is[] = {
        "a=ice-ufrag:alone", "candidate:1 1 UDP 2122 10.0.0.1 9 typ host ufrag uf",
        "stun:stun.example.org:3478", "Using TURN server \"relay.example:3478\"",
        "no pwd", "password:", "pwd= ", "cwd=/tmp", "a=ice-pwdx:y", "return:a@b",
        "mailto:a@b", "turn:@relay", "Cand[a:b:c]", "Cand[1:2:3:4:5:6", ""
    };
    for (size_t i = 0; i < sizeof(as_is) / sizeof(as_is[0]); i++) redacts(as_is[i], as_is[i]);
    /* the whole length, the text cut to the buffer */
    char small[8];
    EQ(ar_redact("a=ice-pwd:123456", small, sizeof(small)), 13);
    CHECK(strcmp(small, "a=ice-p") == 0);
    EQ(ar_redact("pwd=1", NULL, 0), 7);
    EQ(ar_redact("turn:a:b@h", small, 1), 10);
    CHECK(small[0] == 0);
}

static void t_open(void)
{
    tacky_media_config c;
    memset(&c, 0, sizeof(c));
    tacky_media_backend *b = (tacky_media_backend *)&c;
    EQ(tacky_media_open(NULL, &b), TACKY_MEDIA_E_INVALID);
    CHECK(b == NULL);
    c.abi = TACKY_MEDIA_ABI_VERSION;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_INVALID);           /* no on_event */
    c.on_event = on_event;
    c.user = &A;
    EQ(tacky_media_open(&c, NULL), TACKY_MEDIA_E_INVALID);
    c.abi = (uint32_t)(TACKY_MEDIA_ABI_MAJOR + 1) << 16;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_VERSION);
    c.abi = TACKY_MEDIA_ABI_VERSION + 1;                      /* a later minor */
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_VERSION);
    c.abi = TACKY_MEDIA_ABI_VERSION;
    c.flags = 0x80;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_INVALID);
    c.flags = 0;
    /* A sink's level is one of the levels, as set_log_level takes it. */
    c.on_log = on_log;
    c.log_user = &A;
    c.log_level = (tacky_media_log_level)7;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_INVALID);
    c.log_level = (tacky_media_log_level)-1;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_INVALID);
    c.on_log = NULL;
    c.log_user = NULL;
    c.log_level = (tacky_media_log_level)7;   /* no sink: not read */
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_OK);
    EQ(tacky_media_close(b), TACKY_MEDIA_OK);
    c.log_level = TACKY_MEDIA_LOG_NONE;
    atomic_store(&tacky_media_test_faults, F_PIPE);
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_FAILURE);
    atomic_store(&tacky_media_test_faults, F_THREAD);
    c.flags = TACKY_MEDIA_FLAG_EVENT_THREAD;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_FAILURE);
    atomic_store(&tacky_media_test_faults, 0);
    c.flags = 0;
    for (int k = 1; k <= 2; k++) {
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_NOMEM);
    }
    atomic_store(&tacky_media_test_alloc_fail, 0);
    EQ(tacky_media_close(NULL), TACKY_MEDIA_OK);

    /* A backend's calls refuse what is not theirs to take. */
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_OK);
    uint32_t flags;
    const char *const *names;
    size_t n;
    tacky_media_payload_type *pt;
    tacky_media_device *d;
    tacky_media_status st;
    EQ(tacky_media_poll(NULL, 0), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_poll(b, 0), 0);
    EQ(tacky_media_poll(b, 30), 0);                          /* the timeout */
    EQ(tacky_media_poll_fd(NULL), -1);
    CHECK(tacky_media_poll_fd(b) >= 0);
    EQ(tacky_media_wakeup(NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_log_level(NULL, TACKY_MEDIA_LOG_INFO), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_log_level(b, (tacky_media_log_level)7), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_log_level(b, (tacky_media_log_level)-1), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_log_level(b, TACKY_MEDIA_LOG_DEBUG), TACKY_MEDIA_OK); /* not the sink's owner: kept */
    EQ(tacky_media_capabilities(NULL, &flags), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_capabilities(b, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_capabilities(b, &flags), TACKY_MEDIA_OK);
    EQ(flags, TACKY_MEDIA_CAP_AUDIO_DEVICES | TACKY_MEDIA_CAP_AUDIO_VOLUME | TACKY_MEDIA_CAP_CAMERAS |
              TACKY_MEDIA_CAP_VIDEO_DEVICE | TACKY_MEDIA_CAP_VIDEO_CHANNEL | TACKY_MEDIA_CAP_AUTO_ANSWER |
              TACKY_MEDIA_CAP_SDP_SANITIZE | TACKY_MEDIA_CAP_TRICKLE_ICE | TACKY_MEDIA_CAP_DATA_CHANNEL |
              TACKY_MEDIA_CAP_AUDIO_CALLS | TACKY_MEDIA_CAP_VIDEO_CALLS | TACKY_MEDIA_CAP_DATA_BACKPRESSURE |
              TACKY_MEDIA_CAP_SHARED_CAPTURE | TACKY_MEDIA_CAP_CERTIFICATE);
    EQ(tacky_media_capability(b, TACKY_MEDIA_CAP_TRICKLE_ICE), 1);
    EQ(tacky_media_capability(b, TACKY_MEDIA_CAP_SHARED_CAPTURE), 1);
    EQ(tacky_media_capability(b, TACKY_MEDIA_CAP_ICE_RESTART), 0);
    EQ(tacky_media_capability(b, TACKY_MEDIA_CAP_PREVIEW), 0);
    EQ(tacky_media_capability(b, (tacky_media_cap)6), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_capability(NULL, TACKY_MEDIA_CAP_PREVIEW), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_codecs(b, TACKY_MEDIA_AUDIO, &names, &n), TACKY_MEDIA_OK);
    CHECK(n == 1 && strcmp(names[0], "opus") == 0);
    EQ(tacky_media_codecs(b, TACKY_MEDIA_VIDEO, &names, &n), TACKY_MEDIA_OK);
    CHECK(n == 1 && strcmp(names[0], "vp8") == 0);
    EQ(tacky_media_codecs(b, (tacky_media_media_kind)3, &names, &n), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_codecs(NULL, TACKY_MEDIA_AUDIO, &names, &n), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_payload_types(b, TACKY_MEDIA_AUDIO, &pt, &n), TACKY_MEDIA_OK);
    CHECK(n == 1 && pt->id == 111 && strcmp(pt->name, "opus") == 0 && pt->clockrate == 48000 &&
          pt->channels == 2 && pt->kind == TACKY_MEDIA_AUDIO);
    tacky_media_free(pt);
    EQ(tacky_media_payload_types(b, TACKY_MEDIA_VIDEO, &pt, &n), TACKY_MEDIA_OK);
    CHECK(n == 1 && pt->id == 96 && strcmp(pt->name, "VP8") == 0 && pt->clockrate == 90000 &&
          pt->channels == 0);
    tacky_media_free(pt);
    tacky_media_free(NULL);
    EQ(tacky_media_payload_types(b, (tacky_media_media_kind)0, &pt, &n), TACKY_MEDIA_E_INVALID);
    atomic_store(&tacky_media_test_alloc_fail, 1);
    EQ(tacky_media_payload_types(b, TACKY_MEDIA_AUDIO, &pt, &n), TACKY_MEDIA_E_NOMEM);
    EQ(tacky_media_status_get(b, &st, 0), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_status_get(NULL, &st, sizeof(st)), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_status_get(b, &st, sizeof(st)), TACKY_MEDIA_OK);
    CHECK(st.abi == TACKY_MEDIA_ABI_VERSION && strcmp(st.name, "datachannel") == 0 && st.peers == 0 &&
          st.event_thread == 0 && st.capabilities == flags && strcmp(st.frame_dir, "") == 0);
    memset(&st, 0, sizeof(st));
    EQ(tacky_media_status_get(b, &st, sizeof(uint32_t)), TACKY_MEDIA_OK);   /* an older, smaller struct */
    CHECK(st.abi == TACKY_MEDIA_ABI_VERSION && st.name == NULL);
    EQ(tacky_media_enumerate_audio_devices(NULL, &d, &n), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_enumerate_cameras(b, NULL, &n), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_open_preview(b, "self", NULL, NULL), TACKY_MEDIA_E_UNSUPPORTED);
    EQ(tacky_media_open_preview(b, "", NULL, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_close_preview(b, "self"), TACKY_MEDIA_E_UNSUPPORTED);
    EQ(tacky_media_close_preview(NULL, "self"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_create_peer(NULL, "x", NULL, NULL), TACKY_MEDIA_E_INVALID);
    CHECK(tacky_media_peer(NULL, "x") == NULL && tacky_media_peer(b, NULL) == NULL && tacky_media_peer(b, "x") == NULL);
    CHECK(tacky_media_peer_id(NULL) == NULL);
    EQ(tacky_media_close(b), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* devices                                                              */
/* ------------------------------------------------------------------ */

static void t_devices(void)
{
    tacky_media_backend *b = A.b;
    tacky_media_device *d;
    size_t n;
    EQ(tacky_media_enumerate_audio_devices(b, &d, &n), TACKY_MEDIA_OK);
    int cap = 0, pb = 0, seen_pb = 0;
    for (size_t i = 0; i < n; i++) {
        CHECK(d[i].id && d[i].name);
        if (d[i].kind == TACKY_MEDIA_DEVICE_CAPTURE) { CHECK(!seen_pb); cap++; }
        else { CHECK(d[i].kind == TACKY_MEDIA_DEVICE_PLAYBACK); seen_pb = 1; pb++; }
        printf("  audio %-8s %-24s %s%s\n", tacky_media_device_kind_name(d[i].kind), d[i].id, d[i].name,
               d[i].is_default ? " (default)" : "");
    }
    CHECK(cap >= 1 && pb >= 1);   /* the null backend's, at least */
    tacky_media_free(d);

    setenv("RTCMV_CAMERA", "test", 1);
    EQ(tacky_media_enumerate_cameras(b, &d, &n), TACKY_MEDIA_OK);
    CHECK(n >= 1 && strcmp(d[0].id, "test") == 0 && d[0].kind == TACKY_MEDIA_DEVICE_CAMERA &&
          d[0].facing == 0 && strcmp(d[0].name, "Test pattern") == 0);
    tacky_media_free(d);
    unsetenv("RTCMV_CAMERA");
    EQ(tacky_media_enumerate_cameras(b, &d, &n), TACKY_MEDIA_OK);
    for (size_t i = 0; i < n; i++) CHECK(strcmp(d[i].id, "test") != 0);
    printf("  cameras without the test one: %zu\n", n);
    tacky_media_free(d);

    atomic_store(&tacky_media_test_faults, F_ENUM_AUDIO | F_ENUM_CAMS);
    EQ(tacky_media_enumerate_audio_devices(b, &d, &n), TACKY_MEDIA_E_FAILURE);
    CHECK(d == NULL && n == 0);
    EQ(tacky_media_enumerate_cameras(b, &d, &n), TACKY_MEDIA_E_FAILURE);
    atomic_store(&tacky_media_test_faults, 0);
    for (int k = 1; k <= 2; k++) {
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_enumerate_audio_devices(b, &d, &n), TACKY_MEDIA_E_NOMEM);
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_enumerate_cameras(b, &d, &n), TACKY_MEDIA_E_NOMEM);
    }
    atomic_store(&tacky_media_test_alloc_fail, 0);
}

/* ------------------------------------------------------------------ */
/* call                                                                 */
/* ------------------------------------------------------------------ */

static int call_up(int from) { return connected(&A, "call", from) && connected(&B, "call", from); }

static void t_call(void)
{
    int from = g_nrec;
    tacky_media_pc *a = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    c.user = &A;
    EQ(tacky_media_create_peer(A.b, "call", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_create_peer(A.b, "call", &c, NULL), TACKY_MEDIA_E_EXISTS);
    CHECK(tacky_media_peer(A.b, "call") == a);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_EXISTS);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    B.auto_attach = 1;
    B.auto_input = "nosuch:microphone";   /* an id the null backend does not know */
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);   /* the role: an offer */

    /* Our side's media before the answer: rtc-ma and rtc-mv bind the
     * tracks' descriptions, which exist from addTrack on. */
    tacky_media_audio_options ao = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    ao.output = "nosuch:speaker";
    EQ(tacky_media_attach_audio(a, "mic", &ao), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);           /* one per pc */
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);

    CHECK(pump(15.0, call_up, from));
    printf("  call: connected in both directions\n");

    /* The offer, the answer, and what each side said about the tracks. */
    rec *offer = find(&A, "call", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && strcmp(offer->a, "offer") == 0);
    CHECK(strstr(offer->text, "a=rtpmap:111 opus/48000/2"));
    CHECK(strstr(offer->text, "a=rtpmap:96 VP8/90000"));
    CHECK(strstr(offer->text, "a=rtcp-fb:96 nack pli"));
    CHECK(strstr(offer->text, "cname:tacky-media"));
    rec *answer = find(&B, "call", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(answer && strcmp(answer->a, "answer") == 0);
    CHECK(strstr(answer->text, "cname:tacky-media"));   /* B's pre-added tracks announce their SSRCs */
    CHECK(find(&A, "call", TACKY_MEDIA_EV_ICE_CANDIDATE, from) && find(&B, "call", TACKY_MEDIA_EV_ICE_CANDIDATE, from));
    CHECK(find(&A, "call", TACKY_MEDIA_EV_GATHERING_STATE, from));
    EQ(count(&B, "call", TACKY_MEDIA_EV_TRACK, from), 2);
    rec *bt = find(&B, "call", TACKY_MEDIA_EV_TRACK, from);
    /* pre-added: the remote offer's tracks, before B's answer in B's events */
    CHECK(bt < answer);
    char b_audio[64] = "", b_video[64] = "";
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != TACKY_MEDIA_EV_TRACK) continue;
        if (r->i1 == TACKY_MEDIA_AUDIO) { snprintf(b_audio, sizeof(b_audio), "%s", r->a); CHECK(strcmp(r->b, "audio") == 0); }
        else { snprintf(b_video, sizeof(b_video), "%s", r->a); CHECK(strcmp(r->b, "video") == 0); }
    }
    CHECK(*b_audio && *b_video);
    EQ(count(&A, "call", TACKY_MEDIA_EV_TRACK, from), 0);
    rec *fb = find(&B, "call", TACKY_MEDIA_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == TACKY_MEDIA_DEVICE_CAPTURE && strcmp(fb->a, "nosuch:microphone") == 0);
    CHECK(find_error(&B, "call", "attachAudio", from) == NULL);
    fb = find(&A, "call", TACKY_MEDIA_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == TACKY_MEDIA_DEVICE_PLAYBACK && strcmp(fb->a, "nosuch:speaker") == 0);

    rec *pv = find(&A, "call", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    CHECK(pv && pv->i1 == TACKY_MEDIA_VIDEO_PREVIEW && pv->i2 == TACKY_MEDIA_CHANNEL_STREAM &&
          strcmp(pv->a, "cam") == 0 && strcmp(pv->b, "video") == 0);
    rec *in = find(&B, "call", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    CHECK(in && in->i1 == TACKY_MEDIA_VIDEO_INCOMING && strcmp(in->a, b_video) == 0);
    CHECK(strncmp(in->text, g_frame_dir, strlen(g_frame_dir)) == 0);

    /* Video one way: A's camera, VP8 over the wire, B's frame stream. */
    int w = 0, h = 0;
    int frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  video: %d frames %dx%d read off B's stream\n", frames, w, h);
    CHECK(frames >= 10 && w == 640 && h == 480);
    frames = read_frames(pv->text, 3, 5.0, &w, &h);
    CHECK(frames >= 3 && w == 640 && h == 480);

    /* The device, volume and enable calls. */
    tacky_media_pc *bp = tacky_media_peer(B.b, "call");
    CHECK(bp);
    int mark = g_nrec;
    EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 0.5f), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_PLAYBACK, 7.0f), TACKY_MEDIA_OK);   /* refused: advisory */
    EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAMERA, 1.0f), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_audio_device(bp, TACKY_MEDIA_DEVICE_PLAYBACK, "nosuch:speaker"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_device(bp, TACKY_MEDIA_DEVICE_CAPTURE, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_device(bp, TACKY_MEDIA_DEVICE_NONE, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(bp, 1), TACKY_MEDIA_OK);       /* no sender: a no-op */
    EQ(tacky_media_set_video_device(bp, "test"), TACKY_MEDIA_OK);   /* no sender: a no-op */
    EQ(tacky_media_set_video_device(a, "nosuch-camera"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_receiver(bp, b_video), TACKY_MEDIA_OK);  /* one per pc */
    EQ(tacky_media_attach_video_sender(bp, b_audio, NULL), TACKY_MEDIA_OK);     /* no VP8 on it */
    EQ(tacky_media_attach_video_sender(bp, "nosuch", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_receiver(a, "nosuch"), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, F_RECV_NEW);
    EQ(tacky_media_attach_video_receiver(a, "cam"), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, F_RECV_ATTACH);
    EQ(tacky_media_attach_video_receiver(a, "cam"), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, F_SENDER_NEW);
    EQ(tacky_media_attach_video_sender(bp, b_video, NULL), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    settle(0.3);
    rec *e = find_error(&A, "call", "setAudioVolume", mark);
    CHECK(e && e->i1 == 0 && e->i2 == TACKY_MEDIA_DEVICE_PLAYBACK);
    e = find_error(&B, "call", "setAudioDevice", mark);
    CHECK(e && e->i1 == 0 && e->i2 == TACKY_MEDIA_DEVICE_PLAYBACK);
    CHECK(count(&B, "call", TACKY_MEDIA_EV_ERROR, mark) == 4);   /* device, no VP8, no track, sender_new */
    fb = find(&A, "call", TACKY_MEDIA_EV_DEVICE_FALLBACK, mark);
    CHECK(fb && fb->i1 == TACKY_MEDIA_DEVICE_CAMERA && strcmp(fb->a, "nosuch-camera") == 0);
    EQ(count(&A, "call", TACKY_MEDIA_EV_DEVICE_FALLBACK, mark), 1);
    EQ(count(&A, "call", TACKY_MEDIA_EV_ERROR, mark), 4);         /* volume, no track, two receivers */
    CHECK(find_error(&A, "call", "attachVideoReceiver", mark)->i1 == 0);

    /* Video still flows after the swaps. */
    frames = read_frames(in->text, 3, 10.0, &w, &h);
    CHECK(frames >= 3);

    /* The stats. */
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(a, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.connection_state == TACKY_MEDIA_CONN_CONNECTED && s.signaling_state == TACKY_MEDIA_SIGNALING_STABLE);
    CHECK(*s.local_candidate && *s.remote_candidate && *s.local_address && *s.remote_address);
    CHECK(s.tracks == 2 && s.audio_capture && s.audio_playback && s.video_sender && !s.video_receiver);
    CHECK(s.rtp_packets_sent == -1 && s.rtp_bytes_received == -1 && s.data_open == 0);
    printf("  stats: %s <-> %s\n", s.local_address, s.remote_address);
    EQ(tacky_media_pc_stats(bp, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.tracks == 2 && s.video_receiver && !s.video_sender && s.audio_capture && s.audio_playback);
    EQ(tacky_media_pc_stats(bp, &s, 0), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_pc_stats(NULL, &s, sizeof(s)), TACKY_MEDIA_E_INVALID);
    tacky_media_status st;
    EQ(tacky_media_status_get(B.b, &st, sizeof(st)), TACKY_MEDIA_OK);
    CHECK(st.peers == 1 && strcmp(st.frame_dir, g_frame_dir) == 0);

    /* The speaker swap that failed kept B's player; back to the default. */
    EQ(tacky_media_set_audio_device(bp, TACKY_MEDIA_DEVICE_PLAYBACK, ""), TACKY_MEDIA_OK);
    EQ(tacky_media_pc_stats(bp, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.audio_playback);

    settle(1.5);   /* audio both ways for a while */

    /* Close the answerer first, then the offerer; rtc-ma counts at teardown. */
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    CHECK(tacky_media_peer(B.b, "call") == NULL);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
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

/* recover: the audio watch's decision (src/audio_recover.h) against a fake
 * device, on a clock of its own: what tests/audio_watch_test.cc holds the
 * libwebrtc backend's AudioWatch to. */
typedef struct {
    int     open, running;
    int     fail;         /* restarts that fail from now on */
    int     restarts, losts, backs;
    int64_t now;
    tm_ar   w;
} fake_side;

static void fake_tick(fake_side *f, int64_t confirm)
{
    tm_ar_verdict v = tm_ar_tick(&f->w, f->now, f->open, f->open && f->running, confirm);
    f->backs += v.back;
    if (v.lost) f->losts++;
    if (!v.restart) return;
    f->restarts++;
    f->running = f->fail > 0 ? (f->fail--, 0) : 1;
    tm_ar_restarted(&f->w, f->now);
}

/* Look every TM_AR_TICK_MS for `ms`. */
static void fake_run(fake_side *f, int64_t ms, int64_t confirm)
{
    for (int64_t end = f->now + ms; f->now < end; f->now += TM_AR_TICK_MS) fake_tick(f, confirm);
}

static void t_recover(void)
{
    EQ(tm_ar_backoff(0), 0);
    EQ(tm_ar_backoff(1), 1000);
    EQ(tm_ar_backoff(2), 2000);
    EQ(tm_ar_backoff(4), 8000);
    EQ(tm_ar_backoff(5), TM_AR_MAX_BACKOFF_MS);
    EQ(tm_ar_backoff(50), TM_AR_MAX_BACKOFF_MS);

    /* A side that runs: nothing done. */
    fake_side f = { .open = 1, .running = 1, .now = 1000 };
    fake_run(&f, 10000, 4000);
    EQ(f.restarts, 0);
    EQ(f.losts, 0);

    /* A glitch: the first restart brings it back, nothing said; back once
     * it ran on for the confirm window. */
    f.running = 0;
    fake_run(&f, TM_AR_TICK_MS, 4000);
    EQ(f.restarts, 1);
    EQ(f.losts, 0);
    CHECK(f.running);
    fake_run(&f, 3750, 4000);
    EQ(f.backs, 0);
    fake_run(&f, 500, 4000);
    EQ(f.backs, 1);
    EQ(f.w.attempts, 0);

    /* Windows after a resume: the endpoint back only at the fourth restart.
     * deviceLost once, at the second; restarts 1 s, 2 s, 4 s apart. */
    f.running = 0;
    f.fail = 3;
    int64_t t0 = f.now;
    fake_run(&f, TM_AR_TICK_MS, 4000);
    EQ(f.restarts, 2);
    EQ(f.losts, 0);
    fake_run(&f, 1000, 4000);
    EQ(f.restarts, 3);
    EQ(f.losts, 1);
    fake_run(&f, 2000, 4000);
    EQ(f.restarts, 4);
    fake_run(&f, 4000, 4000);
    EQ(f.restarts, 5);
    CHECK(f.running);
    CHECK(f.now - t0 <= 7500);
    EQ(f.losts, 1);
    fake_run(&f, 4250, 4000);
    EQ(f.backs, 2);

    /* A restart that runs but dies again before the confirm window (a
     * reopened device that delivers nothing, latched lost by rtc-ma's
     * stall watch) failed: said, once. */
    f.running = 0;
    fake_run(&f, TM_AR_TICK_MS, 4000);
    EQ(f.restarts, 6);
    EQ(f.losts, 1);
    fake_run(&f, 3000, 4000);   /* rtc-ma's stall window */
    f.running = 0;
    fake_run(&f, TM_AR_TICK_MS, 4000);
    EQ(f.restarts, 7);
    EQ(f.losts, 2);
    for (int i = 0; i < 5; i++) {
        fake_run(&f, 2000, 4000);
        f.running = 0;
    }
    EQ(f.losts, 2);
    CHECK(f.restarts > 7);

    /* Gone for good: restarts at most every TM_AR_MAX_BACKOFF_MS, one
     * deviceLost. */
    fake_side g = { .open = 1, .running = 0, .fail = 1000, .now = 0 };
    fake_run(&g, 120000, 4000);
    EQ(g.losts, 1);
    CHECK(g.restarts >= 12 && g.restarts <= 16);

    /* Closed on purpose: nothing restarted, and a next open begins afresh,
     * its first restart quiet again. */
    g.open = 0;
    int r = g.restarts;
    fake_run(&g, 5000, 4000);
    EQ(g.restarts, r);
    g.open = 1;
    g.fail = 0;
    fake_run(&g, TM_AR_TICK_MS, 4000);
    EQ(g.restarts, r + 1);
    EQ(g.losts, 1);
}

static int lost_seen(side *s, const char *pc, tacky_media_device_kind kind, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_DEVICE_LOST &&
            strcmp(g_rec[i].pc, pc) == 0 && g_rec[i].i1 == (int)kind)
            return 1;
    return 0;
}
static int lost_cap(int from) { return lost_seen(&A, "lost", TACKY_MEDIA_DEVICE_CAPTURE, from); }

static tacky_media_pc *g_lost_pc;
static int cap_runs(int from)
{
    (void)from;
    tacky_media_stats s;
    return tacky_media_pc_stats(g_lost_pc, &s, sizeof(s)) == TACKY_MEDIA_OK && s.audio_capture;
}
static int play_runs(int from)
{
    (void)from;
    tacky_media_stats s;
    return tacky_media_pc_stats(g_lost_pc, &s, sizeof(s)) == TACKY_MEDIA_OK && s.audio_playback;
}
static int cap_fallback(int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_DEVICE_FALLBACK && strcmp(g_rec[i].pc, "lost") == 0)
            return 1;
    return 0;
}

static void t_lost(void)
{
    tacky_media_pc *pc = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(A.b, "lost", &c, &pc), TACKY_MEDIA_OK);
    g_lost_pc = pc;
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    tacky_media_audio_options o = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    o.input = "null:0";   /* the null backend's own: a pinned capture device */
    EQ(tacky_media_attach_audio(pc, "a", &o), TACKY_MEDIA_OK);
    settle(0.1);
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.audio_capture && s.audio_playback);
    RtcmaCapturer *cap = tacky_media_test_audio_side(pc, TACKY_MEDIA_DEVICE_CAPTURE);
    RtcmaPlayer *play = tacky_media_test_audio_side(pc, TACKY_MEDIA_DEVICE_PLAYBACK);
    CHECK(cap && play);
    tacky_media_test_audio_recover(500);

    /* The pinned microphone stops behind rtc-ma's back (a resume, a
     * glitch) and opens again: the watch restarts it on null:0 and nothing
     * is said. */
    int from = g_nrec;
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(3.0, cap_runs, from));
    settle(0.8);   /* past the confirm window: back */
    CHECK(cap_runs(0));
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_FALLBACK, from), 0);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_ERROR, from), 0);
    printf("  lost: the capture side stopped and was restarted quietly\n");

    /* The speaker as miniaudio's notification posts it: the same. */
    from = g_nrec;
    rtcma_test_player_notify(play, RTCMA_TEST_NOTIFY_STOPPED);
    CHECK(pump(3.0, play_runs, from));
    settle(0.8);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);

    /* No device starts (Windows' endpoint not back yet after a resume):
     * the first restart fails quietly, the second says deviceLost, of the
     * id that was open, once; the restarts go on, and the side runs once a
     * device starts again. */
    from = g_nrec;
    double t0 = now_s();
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_DEVICE_START);
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(4.0, lost_cap, from));
    double t_lost_at = now_s() - t0;
    rec *r = find(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from);
    CHECK(strcmp(r->a, "null:0") == 0 && strstr(r->text, "capture device null:0 stopped"));
    printf("  lost: after %.1f s: %s\n", t_lost_at, r->text);
    CHECK(t_lost_at >= 0.9);   /* a restart, then 1 s of backoff */
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(!s.audio_capture && s.audio_playback);
    settle(2.5);   /* two more restarts that fail */
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 1);
    atomic_store(&rtcma_test_faults, 0);
    CHECK(pump(5.0, cap_runs, from));
    settle(0.8);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 1);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_ERROR, from), 0);
    /* Back, so the next loss is a new one, said again. */
    from = g_nrec;
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_DEVICE_START);
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(4.0, lost_cap, from));
    atomic_store(&rtcma_test_faults, 0);
    CHECK(pump(5.0, cap_runs, from));
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 1);
    settle(0.8);

    /* A pinned device gone for good: the restart opens the default and
     * says deviceFallback, as at attach; no deviceLost. */
    from = g_nrec;
    tacky_media_test_audio_pin(pc, TACKY_MEDIA_DEVICE_CAPTURE, "pulse:gone");
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(3.0, cap_fallback, from));
    r = find(&A, "lost", TACKY_MEDIA_EV_DEVICE_FALLBACK, from);
    CHECK(r->i1 == TACKY_MEDIA_DEVICE_CAPTURE && strcmp(r->a, "pulse:gone") == 0 &&
          strstr(r->text, "does not open again"));
    CHECK(pump(3.0, cap_runs, from));
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);
    /* The default now: a loss of it is of id "". */
    from = g_nrec;
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_DEVICE_START);
    rtcma_test_capturer_stop_device(cap);
    CHECK(pump(4.0, lost_cap, from));
    atomic_store(&rtcma_test_faults, 0);
    r = find(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from);
    CHECK(strcmp(r->a, "") == 0 && strstr(r->text, "capture device (default) stopped"));
    CHECK(pump(5.0, cap_runs, from));

    /* setAudioDevice still moves a side. */
    EQ(tacky_media_set_audio_device(pc, TACKY_MEDIA_DEVICE_CAPTURE, "null:0"), TACKY_MEDIA_OK);
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.audio_capture && s.audio_playback);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_ERROR, from), 0);

    /* A loss of a pc closed meanwhile is not restarted nor said. */
    from = g_nrec;
    cap = tacky_media_test_audio_side(pc, TACKY_MEDIA_DEVICE_CAPTURE);
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_DEVICE_START);
    rtcma_test_capturer_notify(cap, RTCMA_TEST_NOTIFY_STOPPED);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    settle(1.5);
    atomic_store(&rtcma_test_faults, 0);
    EQ(count(&A, "lost", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);
    g_lost_pc = NULL;
    tacky_media_test_audio_recover(0);

    /* A caller built against 1.0 does not know deviceLost: it hears the
     * advisory attachAudio error, with the side's kind. Its sides have no
     * watchdog (rtc-ma could not start one: said in the log), and
     * miniaudio's own notification still tells. */
    side L = { .name = "L" };
    tacky_media_config lc;
    memset(&lc, 0, sizeof(lc));
    lc.abi = (uint32_t)TACKY_MEDIA_ABI_MAJOR << 16;   /* 1.0 */
    lc.frame_dir = g_frame_dir;
    lc.on_event = on_event;
    lc.user = &L;
    tacky_media_backend *lb = NULL;
    EQ(tacky_media_open(&lc, &lb), TACKY_MEDIA_OK);
    EQ(tacky_media_create_peer(lb, "old", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    int lines = g_tacky_media_lines;
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_WATCH_THREAD);
    EQ(tacky_media_attach_audio(pc, "a", NULL), TACKY_MEDIA_OK);
    atomic_store(&rtcma_test_faults, 0);
    CHECK(g_tacky_media_lines >= lines + 2);   /* the capturer's and the player's */
    CHECK(tacky_media_poll(lb, 50) >= 0);
    from = g_nrec;
    atomic_store(&rtcma_test_faults, RTCMA_FAULT_DEVICE_START);   /* the restarts fail */
    rtcma_test_capturer_stop_device(tacky_media_test_audio_side(pc, TACKY_MEDIA_DEVICE_CAPTURE));
    rec *e = NULL;
    for (double end = now_s() + 5; now_s() < end && !(e = find_error(&L, "old", "attachAudio", from)); )
        CHECK(tacky_media_poll(lb, 10) >= 0);
    CHECK(e && e->i1 == 0 && e->i2 == TACKY_MEDIA_DEVICE_CAPTURE && strstr(e->text, "stopped"));
    EQ(count(&L, "old", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(!s.audio_capture && s.audio_playback);
    atomic_store(&rtcma_test_faults, 0);

    /* The camera unplugged mid-call (the test camera's "test:unplug=N"):
     * a caller older than 1.3 hears the advisory attachVideoSender error. */
    EQ(tacky_media_add_track(pc, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    from = g_nrec;
    EQ(tacky_media_attach_video_sender(pc, "v", "test:unplug=5"), TACKY_MEDIA_OK);
    e = NULL;
    for (double end = now_s() + 5; now_s() < end && !(e = find_error(&L, "old", "attachVideoSender", from)); )
        CHECK(tacky_media_poll(lb, 10) >= 0);
    CHECK(e && e->i1 == 0 && strstr(e->text, "unplugged"));
    EQ(count(&L, "old", TACKY_MEDIA_EV_DEVICE_LOST, from), 0);
    EQ(tacky_media_close(lb), TACKY_MEDIA_OK);

    /* A 1.3 caller: deviceLost of kind camera, its id the one open; once,
     * and tacky_media_set_video_device brings a camera back. */
    tacky_media_pc *v = NULL;
    EQ(tacky_media_create_peer(A.b, "cam", &c, &v), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(v, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    from = g_nrec;
    EQ(tacky_media_attach_video_sender(v, "v", "test:unplug=5"), TACKY_MEDIA_OK);
    rec *cl = NULL;
    for (double end = now_s() + 5; now_s() < end && !(cl = find(&A, "cam", TACKY_MEDIA_EV_DEVICE_LOST, from)); )
        settle(0.01);
    CHECK(cl && cl->i1 == TACKY_MEDIA_DEVICE_CAMERA && strcmp(cl->a, "test:unplug=5") == 0 &&
          strstr(cl->text, "unplugged"));
    printf("  lost: %s\n", cl->text);
    int mark = g_nrec;
    EQ(tacky_media_set_video_device(v, "test"), TACKY_MEDIA_OK);
    settle(0.5);
    EQ(count(&A, "cam", TACKY_MEDIA_EV_DEVICE_LOST, from), 1);
    CHECK(find_error(&A, "cam", "setVideoDevice", mark) == NULL);
    EQ(tacky_media_close_peer(v), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* data                                                                 */
/* ------------------------------------------------------------------ */

static int data_open(int from)
{
    int a = 0, b = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->type == TACKY_MEDIA_EV_DATA_CHANNEL && r->i1 == TACKY_MEDIA_DATA_OPEN && strcmp(r->pc, "file") == 0) {
            if (r->s == &A) a = 1; else b = 1;
        }
    }
    return a && b && count(&A, "file", TACKY_MEDIA_EV_DATA_LOW, from) && count(&B, "file", TACKY_MEDIA_EV_DATA_LOW, from);
}
static int g_want_msgs;
/* Both sides' last word on the channel is open, with the same label. */
static int same_channel(int from)
{
    rec *a = NULL, *b = NULL;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].type == TACKY_MEDIA_EV_DATA_CHANNEL && strcmp(g_rec[i].pc, "file") == 0)
            *(g_rec[i].s == &A ? &a : &b) = &g_rec[i];
    return a && b && a->i1 == TACKY_MEDIA_DATA_OPEN && b->i1 == TACKY_MEDIA_DATA_OPEN && strcmp(a->a, b->a) == 0;
}
#define BURST 512   /* 8 MiB in 16 KiB chunks */
static int b_got(int from) { return count(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, from) >= g_want_msgs; }
static int a_got(int from) { return count(&A, "file", TACKY_MEDIA_EV_DATA_MESSAGE, from) >= g_want_msgs; }
static int both_closed(int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].type == TACKY_MEDIA_EV_DATA_CHANNEL && g_rec[i].i1 == TACKY_MEDIA_DATA_CLOSED &&
            strcmp(g_rec[i].pc, "file") == 0) n |= g_rec[i].s == &A ? 1 : 2;
    return n == 3;
}

static void t_data(void)
{
    int from = g_nrec;
    tacky_media_pc *a = NULL;
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(A.b, "file", &c, &a), TACKY_MEDIA_OK);
    size_t amount;
    EQ(tacky_media_send_data(a, "x", 1), TACKY_MEDIA_E_STATE);         /* no channel yet */
    EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_close_data(a), TACKY_MEDIA_OK);                     /* a no-op */
    B.callee = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    /* At verbose libdatachannel logs each remote description whole and
     * libjuice each side's ufrag and pwd: kept, to look for the pwds. */
    keep(1);
    EQ(tacky_media_set_log_level(A.b, TACKY_MEDIA_LOG_VERBOSE), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(a, NULL), TACKY_MEDIA_OK);         /* the offer comes by itself */
    EQ(tacky_media_open_data_channel(a, "other"), TACKY_MEDIA_OK);      /* one channel: a no-op */
    EQ(tacky_media_set_local_description(a, NULL, "offer"), TACKY_MEDIA_OK);  /* on its way already */
    CHECK(pump(15.0, data_open, from));
    EQ(tacky_media_set_log_level(A.b, TACKY_MEDIA_LOG_INFO), TACKY_MEDIA_OK);
    keep(0);
    int pwds = 0;
    for (int i = from; i < g_nrec; i++) {
        const char *p = g_rec[i].type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION && strcmp(g_rec[i].pc, "file") == 0
                      ? strstr(g_rec[i].text, "a=ice-pwd:") : NULL;
        if (!p) continue;
        char pwd[128];
        CHECK(sscanf(p + 10, "%127[^\r\n]", pwd) == 1 && strlen(pwd) >= 22);
        EQ(kept_with(pwd), 0);
        pwds++;
    }
    EQ(pwds, 2);   /* the offer's and the answer's */
    CHECK(kept_with("a=ice-pwd:***") > 0 && kept_with("pwd=\"***\"") > 0);
    kept_clear();
    EQ(count(&A, "file", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from), 1);
    rec *o = find(&A, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    CHECK(strcmp(o->a, "file") == 0);
    o = find(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    CHECK(strcmp(o->a, "file") == 0);
    printf("  data: open on both sides\n");

    /* Binary both ways, NULs and all. */
    tacky_media_pc *b = tacky_media_peer(B.b, "file");
    static char big[40000];
    for (size_t i = 0; i < sizeof(big); i++) big[i] = (char)(i * 7);
    int mark = g_nrec;
    EQ(tacky_media_send_data(a, "a\0b", 3), TACKY_MEDIA_OK);
    EQ(tacky_media_send_data(a, big, sizeof(big)), TACKY_MEDIA_OK);
    EQ(tacky_media_send_data(a, NULL, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_send_data(a, NULL, 5), TACKY_MEDIA_E_INVALID);
    g_want_msgs = 3;
    CHECK(pump(10.0, b_got, mark));
    rec *m = find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark);
    CHECK(m->size == 3 && memcmp(m->text, "a\0b", 3) == 0);
    m = find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, (int)(m - g_rec) + 1);
    CHECK(m->size == sizeof(big) && memcmp(m->text, big, sizeof(big)) == 0);
    m = find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, (int)(m - g_rec) + 1);
    CHECK(m->size == 0);
    /* The sends left the buffer low: one dataLow of ours, coalesced. */
    EQ(count(&A, "file", TACKY_MEDIA_EV_DATA_LOW, mark), 1);
    EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_OK);
    CHECK(amount <= TACKY_MEDIA_DATA_LOW);
    EQ(tacky_media_buffered_amount(a, NULL), TACKY_MEDIA_E_INVALID);
    mark = g_nrec;
    for (int i = 0; i < 5; i++) {
        char msg[16];
        int n = snprintf(msg, sizeof(msg), "pong %d", i);
        EQ(tacky_media_send_data(b, msg, (size_t)n), TACKY_MEDIA_OK);
    }
    g_want_msgs = 5;
    CHECK(pump(10.0, a_got, mark));
    int k = 0;
    for (int i = mark; i < g_nrec; i++) {
        if (g_rec[i].s != &A || g_rec[i].type != TACKY_MEDIA_EV_DATA_MESSAGE) continue;
        char want[16];
        snprintf(want, sizeof(want), "pong %d", k++);
        CHECK(strcmp(g_rec[i].text, want) == 0);   /* in order */
    }
    /* No memory for a message as it is pulled: it waits in libdatachannel,
     * said in the log, and comes in the next round. */
    for (int k = 1; k <= 2; k++) {   /* the item, its bytes */
        mark = g_nrec;
        int lines = g_tacky_media_lines;
        EQ(tacky_media_send_data(a, "late", 4), TACKY_MEDIA_OK);
        for (double t = now_s() + 0.3; now_s() < t; ) CHECK(tacky_media_poll(A.b, 5) >= 0);
        atomic_store(&tacky_media_test_alloc_fail, k);
        CHECK(tacky_media_poll(B.b, 0) >= 0);
        atomic_store(&tacky_media_test_alloc_fail, 0);
        EQ(count(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark), 0);
        CHECK(g_tacky_media_lines > lines);
        g_want_msgs = 1;
        CHECK(pump(5.0, b_got, mark));
        CHECK(strcmp(find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark)->text, "late") == 0);
    }
    /* A window's worth at once: the buffer fills, and the drain is the
     * engine's own dataLow. */
    mark = g_nrec;
    for (int i = 0; i < BURST; i++)
        EQ(tacky_media_send_data(a, big, TACKY_MEDIA_DATA_CHUNK), TACKY_MEDIA_OK);
    EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_OK);
    printf("  data: %d chunks at once, %zu bytes buffered\n", BURST, amount);
    CHECK(amount > TACKY_MEDIA_DATA_LOW);   /* full: the dataLow that follows is the engine's */
    g_want_msgs = BURST;
    CHECK(pump(30.0, b_got, mark));
    CHECK(count(&A, "file", TACKY_MEDIA_EV_DATA_LOW, mark) >= 1);
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(a, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.data_open && s.data_messages_sent == 3 + 2 + BURST &&
          s.data_messages_received == 5 && s.data_bytes_received == 5 * 6);
    EQ(tacky_media_pc_stats(b, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.data_messages_received == 3 + 2 + BURST && s.tracks == 0);

    /* A channel error (libdatachannel's, through the seam): fatal. */
    mark = g_nrec;
    tacky_media_test_dc_error(a, "boom");
    settle(0.1);
    rec *e = find_error(&A, "file", "dataChannel", mark);
    CHECK(e && e->i1 == 1 && strcmp(e->text, "boom") == 0);

    /* Close: both sides hear it; a send after is refused by libdatachannel. */
    mark = g_nrec;
    EQ(tacky_media_close_data(a), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_closed, mark));
    EQ(tacky_media_send_data(a, "late", 4), TACKY_MEDIA_OK);
    settle(0.1);
    e = find_error(&A, "file", "sendData", mark);
    CHECK(e && e->i1 == 0);
    printf("  data: closed on both sides\n");

    /* The next transfer's channel, over the same association: A's closed
     * one is replaced, and B takes the new one in place of its closed one. */
    mark = g_nrec;
    EQ(tacky_media_open_data_channel(a, "again"), TACKY_MEDIA_OK);
    CHECK(pump(10.0, data_open, mark));
    CHECK(strcmp(find(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, mark)->a, "again") == 0);
    EQ(tacky_media_send_data(a, "re", 2), TACKY_MEDIA_OK);
    g_want_msgs = 1;
    CHECK(pump(10.0, b_got, mark));
    /* Both sides open the next one at once (glare): both keep the channel
     * with the lower stream id, and it carries messages both ways. */
    mark = g_nrec;
    EQ(tacky_media_close_data(a), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_closed, mark));
    mark = g_nrec;
    EQ(tacky_media_open_data_channel(a, "glare-a"), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(b, "glare-b"), TACKY_MEDIA_OK);
    settle(1.0);
    CHECK(same_channel(mark));
    int sent = g_nrec;
    EQ(tacky_media_send_data(a, "ga", 2), TACKY_MEDIA_OK);
    EQ(tacky_media_send_data(b, "gb", 2), TACKY_MEDIA_OK);
    g_want_msgs = 1;
    CHECK(pump(5.0, a_got, sent) && pump(5.0, b_got, sent));
    CHECK(strcmp(find(&A, "file", TACKY_MEDIA_EV_DATA_MESSAGE, sent)->text, "gb") == 0);
    CHECK(strcmp(find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, sent)->text, "ga") == 0);
    for (int i = mark; i < g_nrec; i++)   /* the channel dropped is dropped quietly */
        CHECK(g_rec[i].type != TACKY_MEDIA_EV_DATA_CHANNEL || g_rec[i].i1 == TACKY_MEDIA_DATA_OPEN);
    printf("  data: glare: %d channel events, one channel kept\n", count(NULL, "file", TACKY_MEDIA_EV_DATA_CHANNEL, mark));

    /* The offerer goes first this time, then the answerer's backend. */
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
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
        if (r->type == TACKY_MEDIA_EV_DATA_CHANNEL && r->i1 == TACKY_MEDIA_DATA_OPEN && strcmp(r->pc, "flood") == 0) {
            if (r->s == &A) a = 1; else b = 1;
        }
    }
    return a && b;
}

#define FLOOD 4096   /* 64 MiB in TACKY_MEDIA_DATA_CHUNK messages */
/* What may wait for a receiver that does not poll: libdatachannel's
 * receive queue, 1024 messages (RECV_QUEUE_LIMIT), and nothing of ours. */
#define FLOOD_HELD (1024L * TACKY_MEDIA_DATA_CHUNK)

static void t_flood(void)
{
    int from = g_nrec;
    tacky_media_pc *a = NULL;
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(A.b, "flood", &c, &a), TACKY_MEDIA_OK);
    B.callee = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_open_data_channel(a, NULL), TACKY_MEDIA_OK);
    CHECK(pump(15.0, flood_open, from));
    tacky_media_pc *b = tacky_media_peer(B.b, "flood");
    CHECK(b);
    g_flood_next = g_flood_bad = 0;

    /* A sends as fast as its window lets it; B does not poll. A is held
     * back once B's side is full: its buffer stays over the window for a
     * second, with most of the flood unsent. */
    static uint8_t m[TACKY_MEDIA_DATA_CHUNK];
    int sent = 0;
    double held_since = 0, end = now_s() + 30;
    while (now_s() < end && sent < FLOOD) {
        size_t amount;
        EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_OK);
        if (amount < TACKY_MEDIA_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
            sent++;
            held_since = 0;
            continue;
        }
        if (held_since == 0) held_since = now_s();
        else if (now_s() - held_since > 1.0) break;
        CHECK(tacky_media_poll(A.b, 5) >= 0);
    }
    size_t ours = tacky_media_test_queued_bytes(B.b);
    long theirs = tacky_media_test_dc_pending(b);
    printf("  flood: B not polling: A sent %d of %d chunks (%.1f MiB), B holds %zu bytes in its queue, "
           "%.1f MiB in libdatachannel's\n", sent, FLOOD, sent * (double)TACKY_MEDIA_DATA_CHUNK / 1048576.0,
           ours, theirs / 1048576.0);
    CHECK(held_since != 0 && sent < FLOOD);   /* flow control held A back */
    EQ(ours, 0);                              /* no message is copied into B's queue */
    CHECK(theirs > 0 && theirs <= FLOOD_HELD);
    EQ(count(&B, "flood", TACKY_MEDIA_EV_DATA_MESSAGE, from), 0);

    /* B drains, A sends the rest: every message, in order and intact. */
    end = now_s() + 120;
    while (now_s() < end && g_flood_next < FLOOD) {
        size_t amount;
        EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_OK);
        while (sent < FLOOD && amount < TACKY_MEDIA_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
            sent++;
            amount += sizeof(m);
        }
        CHECK(tacky_media_poll(A.b, 0) >= 0);
        CHECK(tacky_media_poll(B.b, 5) >= 0);
        CHECK(tacky_media_test_queued_bytes(B.b) == 0);
    }
    printf("  flood: B received %d of %d, %d bad\n", g_flood_next, FLOOD, g_flood_bad);
    EQ(g_flood_next, FLOOD);
    EQ(g_flood_bad, 0);
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(b, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.data_messages_received == FLOOD && s.data_bytes_received == (int64_t)FLOOD * TACKY_MEDIA_DATA_CHUNK);

    /* What A sends right before it closes the channel reaches B before
     * the close, though B polls only after both arrived. */
    from = g_nrec;
    for (int i = 0; i < 8; i++) {
        flood_fill(m, (uint32_t)(FLOOD + i));
        EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
    }
    EQ(tacky_media_close_data(a), TACKY_MEDIA_OK);
    for (double t = now_s() + 2; now_s() < t; ) CHECK(tacky_media_poll(A.b, 5) >= 0);
    CHECK(tacky_media_test_dc_pending(b) > 0);   /* they wait in libdatachannel */
    for (double t = now_s() + 5; now_s() < t && !find(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from); )
        settle(0.01);
    rec *closed = find(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    CHECK(closed && closed->i1 == TACKY_MEDIA_DATA_CLOSED);
    EQ(count(&B, "flood", TACKY_MEDIA_EV_DATA_MESSAGE, from), 8);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_DATA_MESSAGE && strcmp(g_rec[i].pc, "flood") == 0)
            CHECK(&g_rec[i] < closed);
    EQ(g_flood_next, FLOOD + 8);
    EQ(g_flood_bad, 0);

    /* The next channel flooded until A is held back, then both pcs closed
     * with B's side full (libdatachannel's SCTP thread waiting for room):
     * the close does not wait on it. */
    from = g_nrec;
    EQ(tacky_media_open_data_channel(a, "again"), TACKY_MEDIA_OK);
    CHECK(pump(10.0, flood_open, from));
    g_flood_next = 0;
    sent = 0;
    held_since = 0;
    end = now_s() + 30;
    while (now_s() < end && sent < FLOOD) {
        size_t amount;
        EQ(tacky_media_buffered_amount(a, &amount), TACKY_MEDIA_OK);
        if (amount < TACKY_MEDIA_DATA_WINDOW) {
            flood_fill(m, (uint32_t)sent);
            EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
            sent++;
            held_since = 0;
            continue;
        }
        if (held_since == 0) held_since = now_s();
        else if (now_s() - held_since > 1.0) break;
        CHECK(tacky_media_poll(A.b, 5) >= 0);
    }
    CHECK(held_since != 0 && tacky_media_test_dc_pending(b) > 0);
    double t0 = now_s();
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    printf("  flood: closed full in %.0f ms\n", (now_s() - t0) * 1000);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* sdp                                                                  */
/* ------------------------------------------------------------------ */

static char *offer_of(side *s, const char *id, int video, int *from_out)
{
    int from = g_nrec;
    tacky_media_pc *pc = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(s->b, id, &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    if (video) EQ(tacky_media_add_track(pc, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_RECVONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, "", ""), TACKY_MEDIA_OK);
    rec *r = NULL;
    for (int i = 0; i < 400 && !(r = find(s, id, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from)); i++) settle(0.01);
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
     * echoed as they are, and stripped under TACKY_MEDIA_FLAG_SANITIZE_SDP. */
    char *offer = offer_of(&A, "x1", 0, NULL);
    char *o2 = insert_after(offer, "a=rtpmap:111",
        "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\n"
        "a=extmap-allow-mixed\r\n"
        "a=rtcp-fb:111 transport-cc\r\n");
    tacky_media_backend *keep = B.b;
    side S = { .name = "S" };
    tacky_media_backend *sb = open_backend(&S, TACKY_MEDIA_FLAG_SANITIZE_SDP, 0);
    EQ(tacky_media_capability(sb, TACKY_MEDIA_CAP_SDP_SANITIZE), 0);
    for (int sanitize = 0; sanitize < 2; sanitize++) {
        tacky_media_backend *b = sanitize ? sb : keep;
        side *sd = sanitize ? &S : &B;
        int from = g_nrec;
        tacky_media_pc *pc = NULL;
        tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_ANSWERER);
        EQ(tacky_media_create_peer(b, "x1", &c, &pc), TACKY_MEDIA_OK);
        EQ(tacky_media_set_remote_description(pc, o2, "offer"), TACKY_MEDIA_OK);
        rec *r = NULL;
        for (int i = 0; i < 400 && !(r = find(sd, "x1", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from)); i++) {
            settle(0.0);
            CHECK(tacky_media_poll(sb, 5) >= 0);
        }
        CHECK(r && strcmp(r->a, "answer") == 0);
        int has = strstr(r->text, "a=extmap:") != NULL || strstr(r->text, "transport-cc") != NULL;
        printf("  sdp: answer %s extmap/transport-cc%s\n", has ? "keeps" : "has no",
               sanitize ? " (sanitized)" : "");
        CHECK(has == !sanitize);
        /* one line: libdatachannel's own track, reported by it */
        EQ(count(sd, "x1", TACKY_MEDIA_EV_TRACK, from), 1);
        EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    }
    free(o2);
    free(offer);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, "x1")), TACKY_MEDIA_OK);

    /* A two-line offer whose video is H264 only: no track of ours for that
     * line (nothing we decode), nor for the audio line, which a track of
     * ours has already. */
    int from;
    offer = offer_of(&A, "x2", 1, &from);
    char *h2 = replace_all(offer, "VP8/90000", "H264/90000");
    from = g_nrec;
    tacky_media_pc *pc = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(B.b, "x2", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "mine", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);  /* has mid "audio" */
    EQ(tacky_media_set_remote_description(pc, h2, "offer"), TACKY_MEDIA_OK);
    settle(0.3);
    printf("  sdp: H264-only video line: %d track events\n", count(&B, "x2", TACKY_MEDIA_EV_TRACK, from));
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[i].pc, "x2") == 0)
            CHECK(g_rec[i].i1 == TACKY_MEDIA_VIDEO);   /* libdatachannel's, not ours: ours was "mine" */
    free(h2);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);

    /* The same offer to a pc with video off: the video line gets no track
     * of ours, the audio line one. */
    from = g_nrec;
    c.disable_video = 1;
    EQ(tacky_media_create_peer(B.b, "x2", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_attach_video_sender(pc, "v", NULL), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_attach_video_receiver(pc, "v"), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_set_remote_description(pc, offer, "offer"), TACKY_MEDIA_OK);
    settle(0.3);
    rec *t = find(&B, "x2", TACKY_MEDIA_EV_TRACK, from);
    CHECK(t && t->i1 == TACKY_MEDIA_AUDIO);   /* ours, pre-added, before libdatachannel's video */
    free(offer);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, "x2")), TACKY_MEDIA_OK);
    EQ(tacky_media_close(sb), TACKY_MEDIA_OK);

    /* A video line with VP8 at two payload types, as libwebrtc offers it
     * (with and without a profile): a sender attaches, on the first. */
    from = g_nrec;
    tacky_media_peer_config vc = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *va = NULL;
    EQ(tacky_media_create_peer(A.b, "x3", &vc, &va), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(va, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(va, "", ""), TACKY_MEDIA_OK);
    rec *r = NULL;
    for (int i = 0; i < 400 && !(r = find(&A, "x3", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from)); i++) settle(0.01);
    CHECK(r && strstr(r->text, "UDP/TLS/RTP/SAVPF 96\r\n"));
    char *v2 = replace_all(r->text, "UDP/TLS/RTP/SAVPF 96\r\n", "UDP/TLS/RTP/SAVPF 96 98\r\n");
    char *v3 = insert_after(v2, "a=rtpmap:96", "a=rtpmap:98 VP8/90000\r\n");
    tacky_media_pc *vb = NULL;
    EQ(tacky_media_create_peer(B.b, "x3", &vc, &vb), TACKY_MEDIA_OK);
    EQ(tacky_media_set_remote_description(vb, v3, "offer"), TACKY_MEDIA_OK);
    rec *t3 = NULL;
    for (int i = 0; i < 100 && !(t3 = find(&B, "x3", TACKY_MEDIA_EV_TRACK, from)); i++) settle(0.01);
    CHECK(t3 && t3->i1 == TACKY_MEDIA_VIDEO);
    int mark = g_nrec;
    EQ(tacky_media_attach_video_sender(vb, t3->a, "test"), TACKY_MEDIA_OK);
    settle(0.2);
    CHECK(find_error(&B, "x3", "attachVideoSender", mark) == NULL);
    rec *pv = find(&B, "x3", TACKY_MEDIA_EV_VIDEO_CHANNEL, mark);
    CHECK(pv && pv->i1 == TACKY_MEDIA_VIDEO_PREVIEW);
    printf("  sdp: VP8 at 96 and 98: the sender attaches\n");
    free(v3);
    free(v2);
    EQ(tacky_media_close_peer(vb), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(va), TACKY_MEDIA_OK);

    /* An offer of 65 audio lines, past the 64 m-lines a description may
     * carry: refused whole, as a fatal setRemoteDescription error, before
     * a track of ours or of libdatachannel's is made for any of them. */
    offer = offer_of(&A, "x4", 0, NULL);
    const char *m = strstr(offer, "m=audio");
    const char *mid = strstr(offer, "a=mid:");
    CHECK(m && mid && mid > m);
    size_t midlen = strcspn(mid, "\r\n");
    size_t sect = strlen(m), cap = (size_t)(m - offer) + 65 * (sect + 16) + 1;
    char *big = malloc(cap), *o = big;
    o += sprintf(o, "%.*s", (int)(m - offer), offer);
    for (int k = 0; k < 65; k++)
        o += sprintf(o, "%.*sa=mid:l%d%s", (int)(mid - m), m, k, mid + midlen);
    from = g_nrec;
    tacky_media_peer_config xc = local_cfg(0, TACKY_MEDIA_ROLE_ANSWERER);
    EQ(tacky_media_create_peer(B.b, "x4", &xc, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_set_remote_description(pc, big, "offer"), TACKY_MEDIA_OK);
    settle(0.2);
    rec *e4 = find_error(&B, "x4", "setRemoteDescription", from);
    CHECK(e4 && e4->i1 == 1 && strstr(e4->text, "65 m-lines"));
    EQ(count(&B, "x4", TACKY_MEDIA_EV_TRACK, from), 0);
    printf("  sdp: 65 m-lines: %s\n", e4 ? e4->text : "(no error)");
    free(big);
    free(offer);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, "x4")), TACKY_MEDIA_OK);

    /* A payload type past 127 names no codec: a two-line offer whose VP8
     * rtpmap says 1000 gets no track of ours for its video line, rather
     * than one at an RTP payload type that cannot be (whose m-line, in the
     * answer, would carry it). */
    offer = offer_of(&A, "x5", 1, NULL);
    CHECK(strstr(offer, "a=rtpmap:96 VP8/90000"));
    char *p5 = replace_all(offer, "a=rtpmap:96 VP8/90000", "a=rtpmap:1000 VP8/90000");
    from = g_nrec;
    xc = local_cfg(0, TACKY_MEDIA_ROLE_ANSWERER);
    EQ(tacky_media_create_peer(B.b, "x5", &xc, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_set_remote_description(pc, p5, "offer"), TACKY_MEDIA_OK);
    settle(0.3);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "x5") == 0)
            printf("  sdp: PT 1000: error %s: %s\n", g_rec[i].a, g_rec[i].text);
    CHECK(find_error(&B, "x5", "setRemoteDescription", from) == NULL);
    int audio = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[i].pc, "x5") == 0)
            audio += g_rec[i].i1 == TACKY_MEDIA_AUDIO;
    EQ(audio, 1);
    rec *a5 = NULL;
    for (int i = 0; i < 400 && !(a5 = find(&B, "x5", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from)); i++) settle(0.01);
    CHECK(a5 && strcmp(a5->a, "answer") == 0);
    CHECK(strstr(a5->text, "SAVPF 1000") == NULL);
    printf("  sdp: VP8 at payload type 1000: no track of ours for it\n");
    free(p5);
    free(offer);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, "x5")), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* orphans                                                              */
/* ------------------------------------------------------------------ */

/* An id libdatachannel has just given out: the ones after it are newer. */
static int ldc_id_now(void)
{
    rtcConfiguration rc;
    memset(&rc, 0, sizeof(rc));
    int id = rtcCreatePeerConnection(&rc);
    CHECK(id >= 0);
    rtcDeletePeerConnection(id);
    return id;
}

/* The tracks libdatachannel holds with ids between lo and hi. */
static int ldc_tracks(int lo, int hi)
{
    int n = 0;
    char mid[64];
    for (int id = lo + 1; id < hi; id++) n += rtcGetTrackMid(id, mid, sizeof(mid)) >= 0;
    return n;
}

/* B offered one audio line, so libdatachannel makes B's track and says so
 * (cb_track); A's pc is closed already. */
static tacky_media_pc *orphan_offer(const char *id, int *from)
{
    char *offer = offer_of(&A, id, 0, NULL);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, id)), TACKY_MEDIA_OK);
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_ANSWERER);
    tacky_media_pc *pc = NULL;
    EQ(tacky_media_create_peer(B.b, id, &c, &pc), TACKY_MEDIA_OK);
    *from = g_nrec;
    EQ(tacky_media_set_remote_description(pc, offer, "offer"), TACKY_MEDIA_OK);
    free(offer);
    usleep(300 * 1000);   /* libdatachannel's track callback, queued */
    return pc;
}

static void t_orphans(void)
{
    /* The pc closes with the track's item queued: the track goes with it. */
    int from, lo = ldc_id_now();
    tacky_media_pc *pc = orphan_offer("o1", &from);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(count(&B, "o1", TACKY_MEDIA_EV_TRACK, from), 0);
    EQ(ldc_tracks(lo, ldc_id_now()), 0);

    /* No memory to make it the pc's: no event, and the track deleted then
     * (the pc's teardown only knows its own). */
    lo = ldc_id_now();
    pc = orphan_offer("o2", &from);
    int lines = g_tacky_media_lines;
    atomic_store(&tacky_media_test_faults, F_TRACK_OOM);
    settle(0.1);
    atomic_store(&tacky_media_test_faults, 0);
    EQ(count(&B, "o2", TACKY_MEDIA_EV_TRACK, from), 0);
    CHECK(g_tacky_media_lines > lines);   /* "out of memory: an event of o2 is lost" */
    CHECK(tacky_media_peer(B.b, "o2") == pc);
    EQ(ldc_tracks(lo, ldc_id_now()), 0);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    printf("  orphans: no peer track left in libdatachannel\n");
}

/* ------------------------------------------------------------------ */
/* errors                                                               */
/* ------------------------------------------------------------------ */

static void t_errors(void)
{
    tacky_media_backend *b = A.b;
    tacky_media_pc *pc = NULL, *x = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    const char *bad_url[] = { "foo://bar" };
    const char *null_url[] = { NULL };

    /* create_peer's refusals */
    EQ(tacky_media_create_peer(b, "", &c, &pc), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_create_peer(b, NULL, &c, &pc), TACKY_MEDIA_E_INVALID);
    c.ice_server_count = 1;
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_INVALID);       /* no array */
    c.ice_servers = null_url;
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_INVALID);
    c.ice_servers = bad_url;
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_FAILURE);       /* libdatachannel refuses it */
    /* A TURN URL it will not parse: its error line, and ours with the
     * reason, say the URL without the credentials. */
    const char *turn_url[] = { "turn:alice:hunter2@:3478" };
    c.ice_servers = turn_url;
    keep(1);
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_FAILURE);
    keep(0);
    CHECK(kept_with("rtc: ") > 0 && kept_with("datachannel: pc e: ") > 0);
    CHECK(kept_with("turn:***@:3478") >= 2);
    EQ(kept_with("hunter2"), 0);
    kept_clear();
    c.ice_server_count = 0;
    c.role = (tacky_media_role)9;
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_INVALID);
    c.role = TACKY_MEDIA_ROLE_AUTO;
    for (int k = 1; k <= 2; k++) {
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_E_NOMEM);
    }
    atomic_store(&tacky_media_test_alloc_fail, 0);
    EQ(tacky_media_create_peer(b, "e", NULL, &pc), TACKY_MEDIA_OK);            /* the defaults */
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);

    int from = g_nrec;
    EQ(tacky_media_create_peer(b, "e", &c, &pc), TACKY_MEDIA_OK);

    /* argument checks */
    EQ(tacky_media_add_track(NULL, "t", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_track(pc, "", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_track(pc, "t", (tacky_media_media_kind)0, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_track(pc, "t", TACKY_MEDIA_AUDIO, (tacky_media_direction)9), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_local_description(pc, NULL, "rollback"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_local_description(NULL, NULL, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_remote_description(pc, NULL, "offer"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_remote_description(pc, "v=0", NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_remote_description(pc, "v=0", "bogus"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_remote_candidate(pc, "", NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_attach_audio(pc, NULL, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_attach_video_sender(pc, "", NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_attach_video_receiver(pc, NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_audio_volume(pc, TACKY_MEDIA_DEVICE_NONE, 1.0f), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_send_data(pc, "x", (size_t)INT32_MAX + 1), TACKY_MEDIA_E_INVALID);
    /* before attach: no-ops */
    EQ(tacky_media_set_audio_device(pc, TACKY_MEDIA_DEVICE_CAPTURE, "x"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_volume(pc, TACKY_MEDIA_DEVICE_CAPTURE, 0.3f), TACKY_MEDIA_OK);

    /* error events */
    EQ(tacky_media_set_remote_description(pc, "not an sdp", "offer"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, "answer"), TACKY_MEDIA_OK);  /* no offer to answer */
    EQ(tacky_media_add_remote_candidate(pc, "candidate:garbage", "audio"), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 127.0.0.1 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(pc, "nosuch", NULL), TACKY_MEDIA_OK);          /* fatal: no such track */
    EQ(tacky_media_attach_audio(pc, "v", NULL), TACKY_MEDIA_OK);               /* fatal: no Opus on it */
    atomic_store(&tacky_media_test_faults, F_START);
    EQ(tacky_media_attach_audio(pc, "a", NULL), TACKY_MEDIA_OK);               /* both sides advisory */
    atomic_store(&tacky_media_test_faults, 0);
    /* the sides left closed open now, at the volume asked meanwhile */
    EQ(tacky_media_set_audio_volume(pc, TACKY_MEDIA_DEVICE_PLAYBACK, 0.25f), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_device(pc, TACKY_MEDIA_DEVICE_CAPTURE, "nosuch:mic"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_device(pc, TACKY_MEDIA_DEVICE_PLAYBACK, NULL), TACKY_MEDIA_OK);
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.audio_capture && s.audio_playback);
    EQ(tacky_media_attach_video_sender(pc, "v", "nosuch-camera"), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(pc, "chan"), TACKY_MEDIA_OK);   /* not a data pc: allowed */
    settle(0.2);
    rec *e = find_error(&A, "e", "setRemoteDescription", from);
    CHECK(e && e->i1 == 1 && strcmp(e->b, "offer") == 0);
    printf("  errors: bad sdp: %s\n", e->text);
    e = find_error(&A, "e", "setLocalDescription", from);
    CHECK(e && e->i1 == 1);
    e = find_error(&A, "e", "addRemoteCandidate", from);
    CHECK(e && e->i1 == 0 && e->i2 == TACKY_MEDIA_DEVICE_NONE);
    int fatal = 0, capture = 0, playback = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &A || r->type != TACKY_MEDIA_EV_ERROR || strcmp(r->a, "attachAudio") != 0) continue;
        if (r->i1) fatal++;
        else if (r->i2 == TACKY_MEDIA_DEVICE_CAPTURE) capture++;
        else if (r->i2 == TACKY_MEDIA_DEVICE_PLAYBACK) playback++;
    }
    EQ(fatal, 2);
    EQ(capture, 1);
    EQ(playback, 1);
    rec *fb = find(&A, "e", TACKY_MEDIA_EV_DEVICE_FALLBACK, from);
    CHECK(fb && fb->i1 == TACKY_MEDIA_DEVICE_CAPTURE && strcmp(fb->a, "nosuch:mic") == 0);
    /* the camera: unknown, then the default (none in a container) or kept */
    e = find_error(&A, "e", "attachVideoSender", from);
    fb = find(&A, "e", TACKY_MEDIA_EV_DEVICE_FALLBACK, (int)(fb - g_rec) + 1);
    CHECK((e && e->i1 == 0) || (fb && fb->i1 == TACKY_MEDIA_DEVICE_CAMERA));
    CHECK(find(&A, "e", TACKY_MEDIA_EV_VIDEO_CHANNEL, from));          /* the preview stream is there */
    if (e) {
        /* no camera at all: the sender waits; a swap to one that opens
         * works, and one to an unknown camera after keeps it */
        int m = g_nrec;
        EQ(tacky_media_set_video_device(pc, "nosuch-camera-2"), TACKY_MEDIA_OK);   /* none, nothing kept */
        settle(0.1);
        CHECK(find_error(&A, "e", "setVideoDevice", m));
        /* the same with the video off, then on: said once, and one chosen
         * while off opens when it is on */
        m = g_nrec;
        EQ(tacky_media_set_video_enabled(pc, 0), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_enabled(pc, 1), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_enabled(pc, 1), TACKY_MEDIA_OK);
        settle(0.1);
        EQ(count(&A, "e", TACKY_MEDIA_EV_ERROR, m), 1);
        CHECK(find_error(&A, "e", "setVideoDevice", m)->i1 == 0);
        EQ(count(&A, "e", TACKY_MEDIA_EV_VIDEO_CHANNEL, m), 0);
        m = g_nrec;
        EQ(tacky_media_set_video_enabled(pc, 0), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_device(pc, "test"), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_enabled(pc, 1), TACKY_MEDIA_OK);
        settle(0.1);
        EQ(count(&A, "e", TACKY_MEDIA_EV_ERROR, m), 0);
        EQ(count(&A, "e", TACKY_MEDIA_EV_VIDEO_CHANNEL, m), 1);
        m = g_nrec;
        EQ(tacky_media_set_video_device(pc, "test"), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_device(pc, "nosuch-camera"), TACKY_MEDIA_OK);
        settle(0.1);
        fb = find(&A, "e", TACKY_MEDIA_EV_DEVICE_FALLBACK, m);
        CHECK(fb && fb->i1 == TACKY_MEDIA_DEVICE_CAMERA);   /* kept "test" */
        CHECK(!find_error(&A, "e", "setVideoDevice", m));
    }
    tacky_media_close_peer(pc);

    /* a closed pc answers TACKY_MEDIA_E_CLOSED to everything but close */
    size_t amount;
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(NULL), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_track(pc, "t", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_local_description(pc, NULL, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_remote_description(pc, "v=0", "offer"), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:x", NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_open_data_channel(pc, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_send_data(pc, "x", 1), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_buffered_amount(pc, &amount), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_close_data(pc), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_attach_audio(pc, "a", NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_audio_device(pc, TACKY_MEDIA_DEVICE_CAPTURE, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_audio_volume(pc, TACKY_MEDIA_DEVICE_CAPTURE, 1.0f), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_attach_video_sender(pc, "v", NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_attach_video_receiver(pc, "v"), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_video_enabled(pc, 1), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_video_device(pc, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_E_CLOSED);
    CHECK(strcmp(tacky_media_peer_id(pc), "e") == 0);   /* the memory stays */
    EQ(tacky_media_create_peer(b, "e", &c, &x), TACKY_MEDIA_OK);   /* the id is free */
    CHECK(x != pc && tacky_media_peer(b, "e") == x);

    /* out of turn */
    tacky_media_pc *ans = NULL;
    tacky_media_peer_config ac = local_cfg(1, TACKY_MEDIA_ROLE_ANSWERER);
    EQ(tacky_media_create_peer(b, "ans", &ac, &ans), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(ans, NULL), TACKY_MEDIA_E_STATE);
    from = g_nrec;
    atomic_store(&tacky_media_test_faults, F_CREATE_DC);
    EQ(tacky_media_open_data_channel(x, NULL), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    settle(0.1);
    e = find_error(&A, "e", "openDataChannel", from);
    CHECK(e && e->i1 == 1);
    atomic_store(&tacky_media_test_alloc_fail, 1);
    EQ(tacky_media_open_data_channel(x, NULL), TACKY_MEDIA_E_NOMEM);
    EQ(tacky_media_add_track(x, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_alloc_fail, 1);
    EQ(tacky_media_add_track(x, "b", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_NOMEM);
    atomic_store(&tacky_media_test_alloc_fail, 2);
    EQ(tacky_media_add_track(x, "c", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_NOMEM);
    atomic_store(&tacky_media_test_alloc_fail, 3);   /* the track's name, after libdatachannel took it */
    EQ(tacky_media_add_track(x, "d", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_NOMEM);
    atomic_store(&tacky_media_test_alloc_fail, 0);
    from = g_nrec;
    atomic_store(&tacky_media_test_faults, F_ADD_TRACK);
    EQ(tacky_media_add_track(x, "f", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    settle(0.05);
    e = find_error(&A, "e", "addTrack", from);
    CHECK(e && e->i1 == 1);
    /* the same mid twice: libdatachannel's call, an error event if it refuses */
    from = g_nrec;
    EQ(tacky_media_add_track(x, "a2", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    settle(0.1);
    printf("  errors: a second audio line: %s\n",
           find_error(&A, "e", "addTrack", from) ? "refused" : "taken");

    /* allocations failing in the events: each lost, and said in the log */
    for (int k = 1; k <= 3; k++) {   /* the item, its op, its reason */
        int lines = g_tacky_media_lines;
        from = g_nrec;
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_attach_audio(x, "nosuch", NULL), TACKY_MEDIA_OK);
        atomic_store(&tacky_media_test_alloc_fail, 0);
        settle(0.05);
        CHECK(count(&A, "e", TACKY_MEDIA_EV_ERROR, from) == 0 && g_tacky_media_lines > lines);
    }
    EQ(tacky_media_close_peer(x), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(ans), TACKY_MEDIA_OK);

    /* No audio device at all: both sides advisory, the pc goes on. */
    from = g_nrec;
    EQ(tacky_media_create_peer(b, "nodev", &c, &x), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(x, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, F_NO_DEVICE);
    EQ(tacky_media_attach_audio(x, "a", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_device(x, TACKY_MEDIA_DEVICE_CAPTURE, "nosuch:mic"), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    settle(0.05);
    EQ(count(&A, "nodev", TACKY_MEDIA_EV_ERROR, from), 3);
    e = find_error(&A, "nodev", "attachAudio", from);
    CHECK(e && e->i1 == 0 && e->i2 == TACKY_MEDIA_DEVICE_CAPTURE && strstr(e->text, "no capture device"));
    CHECK(find_error(&A, "nodev", "setAudioDevice", from)->i2 == TACKY_MEDIA_DEVICE_CAPTURE);
    EQ(count(&A, "nodev", TACKY_MEDIA_EV_DEVICE_FALLBACK, from), 0);

    /* Events lost to memory in translation: dropped, and said. */
    int lines = g_tacky_media_lines;
    from = g_nrec;
    atomic_store(&tacky_media_test_faults, F_EVENT_OOM);
    EQ(tacky_media_set_local_description(x, NULL, NULL), TACKY_MEDIA_OK);
    usleep(200000);
    settle(0.1);
    atomic_store(&tacky_media_test_faults, 0);
    EQ(count(&A, "nodev", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from), 0);
    CHECK(g_tacky_media_lines > lines);
    EQ(tacky_media_close_peer(x), TACKY_MEDIA_OK);

    /* A two-line offer: libdatachannel refusing our tracks for it is
     * advisory (the offer still applies); allocations failing anywhere in
     * it lose what they must and nothing else. */
    char *offer = offer_of(&A, "two", 1, NULL);
    from = g_nrec;
    EQ(tacky_media_create_peer(B.b, "two", &c, &x), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, F_ADD_TRACK);
    EQ(tacky_media_set_remote_description(x, offer, "offer"), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    settle(0.2);
    int adv = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].a, "setRemoteDescription") == 0 &&
            g_rec[i].i1 == 0 && strstr(g_rec[i].text, "track for ")) adv++;
    EQ(adv, 2);
    CHECK(find(&B, "two", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from));   /* answered all the same */
    EQ(tacky_media_close_peer(x), TACKY_MEDIA_OK);
    int answered = 0;
    for (int k = 1; k <= 24; k++) {
        char id[16];
        snprintf(id, sizeof(id), "two%d", k);
        EQ(tacky_media_create_peer(B.b, id, &c, &x), TACKY_MEDIA_OK);
        from = g_nrec;
        atomic_store(&tacky_media_test_alloc_fail, k);
        EQ(tacky_media_set_remote_description(x, offer, "offer"), TACKY_MEDIA_OK);
        atomic_store(&tacky_media_test_alloc_fail, 0);
        settle(0.05);
        answered += find(&B, id, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL;
        EQ(tacky_media_close_peer(x), TACKY_MEDIA_OK);
    }
    printf("  errors: two-line offer, an allocation failing: %d of 24 answered\n", answered);
    free(offer);
    EQ(tacky_media_close_peer(tacky_media_peer(A.b, "two")), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* threads                                                              */
/* ------------------------------------------------------------------ */

static void *poll_forever(void *arg)
{
    side *s = arg;
    long n = tacky_media_poll(s->b, -1);
    return (void *)n;
}

static void *poll_long(void *arg)
{
    side *s = arg;
    long n = tacky_media_poll(s->b, 400);
    return (void *)n;
}

static void t_threads(void)
{
    /* tacky-media's own thread delivers; tacky_media_poll is refused. */
    side T = { .name = "T" };
    tacky_media_backend *tb = open_backend(&T, TACKY_MEDIA_FLAG_EVENT_THREAD, 0);
    EQ(tacky_media_poll(tb, 0), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_poll_fd(tb), -1);
    tacky_media_status st;
    EQ(tacky_media_status_get(tb, &st, sizeof(st)), TACKY_MEDIA_OK);
    CHECK(st.event_thread == 1);
    tacky_media_pc *pc = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    int from = g_nrec;
    EQ(tacky_media_create_peer(tb, "t", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, "offer"), TACKY_MEDIA_OK);
    double end = now_s() + 5;
    while (now_s() < end && !atomic_load(&g_t_offer)) usleep(1000);
    CHECK(atomic_load(&g_t_offer));
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);   /* from this thread, while that one may deliver */
    /* events still coming from libdatachannel go to the closed pc: dropped */
    EQ(tacky_media_create_peer(tb, "t2", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_close(tb), TACKY_MEDIA_OK);         /* with a live pc and the thread busy */
    /* The thread is joined: its events can be read now. */
    CHECK(find(&T, "t", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from));
    CHECK(!pthread_equal(T.thread, pthread_self()));

    /* Two threads may not poll one backend at once; close waits for none. */
    pthread_t th;
    CHECK(pthread_create(&th, NULL, poll_long, &A) == 0);
    usleep(100000);
    EQ(tacky_media_poll(A.b, 0), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_close(A.b), TACKY_MEDIA_E_STATE);
    void *rv;
    pthread_join(th, &rv);
    CHECK((long)rv >= 0);

    /* A poll that waits for ever is woken. */
    CHECK(pthread_create(&th, NULL, poll_forever, &A) == 0);
    usleep(100000);
    EQ(tacky_media_wakeup(A.b), TACKY_MEDIA_OK);
    pthread_join(th, &rv);
    EQ((long)rv, 0);
    /* and the descriptor shows a wakeup, then drains */
    EQ(tacky_media_wakeup(A.b), TACKY_MEDIA_OK);
    struct pollfd p = { tacky_media_poll_fd(A.b), POLLIN, 0 };
    EQ(poll(&p, 1, 0), 1);
    EQ(tacky_media_poll(A.b, 0), 0);
    EQ(poll(&p, 1, 0), 0);

    /* The log level, the sink's owner's (A). */
    EQ(tacky_media_set_log_level(A.b, TACKY_MEDIA_LOG_WARNING), TACKY_MEDIA_OK);
    EQ(tacky_media_set_log_level(A.b, TACKY_MEDIA_LOG_INFO), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* close                                                                */
/* ------------------------------------------------------------------ */

static void t_close(void)
{
    /* A pc whose events are queued, closed before they are delivered. */
    tacky_media_pc *pc = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(A.b, "q", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(pc, "nosuch", NULL), TACKY_MEDIA_OK);   /* an error event queued */
    EQ(tacky_media_set_local_description(pc, NULL, NULL), TACKY_MEDIA_OK);
    usleep(100000);
    int from = g_nrec;
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(count(NULL, "q", TACKY_MEDIA_EV_ERROR, from) + count(NULL, "q", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from), 0);

    /* Poll and close refused from inside the callback; close_peer inside
     * the pc's own event stops its later events of the same round. A data
     * pc pair: B's channel arrives open, an item of two events (open,
     * dataLow), and B closes its pc in the first. */
    from = g_nrec;
    A.route = B.route = 1;
    B.callee = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    A.poll_in_cb = 1;
    B.close_in = 1;
    B.close_on = TACKY_MEDIA_EV_DATA_CHANNEL;
    EQ(tacky_media_create_peer(A.b, "file", &(tacky_media_peer_config){ .data = 1, .bind_address = "127.0.0.1" }, &pc),
       TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(pc, "file"), TACKY_MEDIA_OK);
    double end = now_s() + 10;
    while (now_s() < end && !find(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from)) settle(0.01);
    settle(0.3);
    CHECK(A.poll_in_cb == 0 && B.close_in == 0);
    rec *open = find(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    CHECK(open && open->i1 == TACKY_MEDIA_DATA_OPEN);
    EQ(count(&B, "file", TACKY_MEDIA_EV_DATA_LOW, from), 0);   /* the second event of the item */
    CHECK(tacky_media_peer(B.b, "file") == NULL);
    A.route = B.route = 0;

    /* Volumes: one out of range is said, as setAudioVolume says it, and
     * the side opens at full volume; one the device refuses is logged, and
     * the side starts all the same. */
    tacky_media_pc *v = NULL;
    from = g_nrec;
    EQ(tacky_media_create_peer(A.b, "vol", &c, &v), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(v, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    tacky_media_audio_options ao = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    ao.input_volume = 2.0f;
    ao.output_volume = NAN;
    int lines = g_tacky_media_lines;
    atomic_store(&tacky_media_test_faults, F_VOLUME);
    EQ(tacky_media_attach_audio(v, "a", &ao), TACKY_MEDIA_OK);
    atomic_store(&tacky_media_test_faults, 0);
    CHECK(g_tacky_media_lines >= lines + 2);   /* "the capturer's volume 1 does not set", the player's */
    EQ(tacky_media_set_audio_volume(v, TACKY_MEDIA_DEVICE_CAPTURE, -1.0f), TACKY_MEDIA_OK);
    settle(0.1);
    int said[3] = { 0, 0, 0 };
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->type != TACKY_MEDIA_EV_ERROR || strcmp(r->pc, "vol") != 0) continue;
        CHECK(r->i1 == 0 && strstr(r->text, "is not in 0..1"));
        if (strcmp(r->a, "attachAudio") == 0) said[r->i2]++;
        else if (strcmp(r->a, "setAudioVolume") == 0 && r->i2 == TACKY_MEDIA_DEVICE_CAPTURE) said[0]++;
    }
    CHECK(said[TACKY_MEDIA_DEVICE_CAPTURE] == 1 && said[TACKY_MEDIA_DEVICE_PLAYBACK] == 1 && said[0] == 1);
    tacky_media_stats vs;
    EQ(tacky_media_pc_stats(v, &vs, sizeof(vs)), TACKY_MEDIA_OK);
    CHECK(vs.audio_capture && vs.audio_playback);
    EQ(tacky_media_close_peer(v), TACKY_MEDIA_OK);

    /* The backend with live pcs, B's first, then A's. */
    tacky_media_pc *p2 = NULL;
    EQ(tacky_media_create_peer(B.b, "live", &c, &p2), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(p2, "v", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(p2, "v", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_receiver(p2, "v"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(p2, NULL, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_close(B.b), TACKY_MEDIA_OK);
    B.b = NULL;
    EQ(tacky_media_close(A.b), TACKY_MEDIA_OK);
    A.b = NULL;
}

/* ------------------------------------------------------------------ */
/* the peer's candidates and the ICE URLs                               */
/* ------------------------------------------------------------------ */

/* Errors of `op` on `pc` since `from` whose text has `needle`. */
static int errors_with(const char *pc, const char *op, const char *needle, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, pc) == 0 &&
            strcmp(g_rec[i].a, op) == 0 && g_rec[i].text && strstr(g_rec[i].text, needle))
            n++;
    return n;
}

static void t_candidates(void)
{
    tacky_media_backend *b = A.b;
    tacky_media_pc *pc = NULL, *relay = NULL;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);

    /* An ICE URL past 1024 bytes never reaches libdatachannel's regex. */
    static char longurl[1200];
    snprintf(longurl, sizeof(longurl), "stun:%01090d.example.org:3478", 0);
    const char *urls[] = { longurl };
    c.ice_servers = urls;
    c.ice_server_count = 1;
    EQ(tacky_media_create_peer(b, "cand", &c, &pc), TACKY_MEDIA_E_INVALID);
    c.ice_servers = NULL;
    c.ice_server_count = 0;

    EQ(tacky_media_create_peer(b, "cand", &c, &pc), TACKY_MEDIA_OK);
    c.relay_only = 1;
    EQ(tacky_media_create_peer(b, "relay", &c, &relay), TACKY_MEDIA_OK);
    int from = g_nrec;
    /* a host name: never looked up; an mDNS name only off relay-only; IP
     * literals pass (libdatachannel may refuse them for its own reasons) */
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 leak.example.com 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "a=candidate:1 1 UDP 1 leak2.example.com 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 192.0.2.300 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 0e7b5f6c-1d2e.local 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 192.0.2.1 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(pc, "candidate:1 1 UDP 1 2001:db8::1 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(relay, "candidate:1 1 UDP 1 0e7b5f6c-1d2e.local 9 typ host", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_remote_candidate(relay, "candidate:1 1 UDP 1 203.0.113.9 9 typ relay", NULL), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(errors_with("cand", "addRemoteCandidate", "host name is not looked up", from), 3);
    EQ(errors_with("relay", "addRemoteCandidate", "relay-only pc is not looked up", from), 1);
    EQ(errors_with("relay", "addRemoteCandidate", "host name", from), 0);
    /* the pc's 256 candidates, then no more: what is left of its count
     * (the two IP literals and the mDNS name above took three) */
    from = g_nrec;
    char cand[96];
    for (int i = 0; i < 300; i++) {
        snprintf(cand, sizeof(cand), "candidate:%d 1 UDP 1 192.0.2.%d %d typ host", i, i % 250 + 1, 1000 + i);
        EQ(tacky_media_add_remote_candidate(pc, cand, NULL), TACKY_MEDIA_OK);
    }
    settle(0.2);
    EQ(errors_with("cand", "addRemoteCandidate", "more candidates from the peer", from), 300 - (256 - 3));
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(relay), TACKY_MEDIA_OK);
    printf("  candidates: no host name looked up, %d at most\n", 256);
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    unsetenv("RTCMV_CAMERA");
    snprintf(g_frame_dir, sizeof(g_frame_dir), "%s/tacky-media-test-XXXXXX",
             getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    CHECK(mkdtemp(g_frame_dir));
    A.peer = &B;
    B.peer = &A;

    printf("names\n");   t_names();
    printf("redact\n");  t_redact();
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
    printf("recover\n"); t_recover();
    printf("lost\n");    t_lost();
    printf("data\n");    t_data();
    printf("flood\n");   t_flood();
    printf("sdp\n");     t_sdp();
    printf("orphans\n"); t_orphans();
    printf("errors\n");  t_errors();
    printf("candidates\n"); t_candidates();
    printf("threads\n"); t_threads();
    printf("close\n");   t_close();

    for (int i = 0; i < g_nrec; i++) free(g_rec[i].text);
    rmdir(g_frame_dir);
    printf("test_tacky_media: ok (%d events, %d log lines)\n", g_nrec, g_log_lines);
    return 0;
}
