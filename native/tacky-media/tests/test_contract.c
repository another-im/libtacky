/* test_contract: what another_rtc.h promises, held against each implementation.
 *
 * One program over the header alone, built once per implementation
 * (test_contract on libdatachannel, test_contract_webrtc on libwebrtc), so a
 * promise one keeps and the other does not fails here rather than in a
 * host. Two backends in one process, A calling B over loopback. The devices
 * are each implementation's stand-ins: rtc-ma's null backend and rtc-mv's
 * test camera, libwebrtc's dummy audio module (ANOTHER_RTC_WEBRTC_DUMMY_AUDIO) and
 * its synthetic camera; both name the camera "test". Where the header lets
 * them differ the test asks the capability (autoAnswer: who makes the
 * answer; sharedCapture: one preview stream for every sender) rather than
 * assume either.
 *
 *   open      another_rtc_open's refusals; an older minor accepted
 *   caps      capabilities, codecs, payload types and status agree
 *   handles   a live id is taken, a closed pc refuses, its id is free
 *             again, an unknown one is NULL; an ANSWERER opens no channel
 *   preview   one preview stream per sender, shared under sharedCapture,
 *             alive for the pc left after another closes
 *   ice       ICE server URLs as libtacky builds them (TURN credentials
 *             percent-encoded, IPv6) accepted, one nobody parses refused
 *   call      audio both ways and video A -> B: offer and answer, trickle
 *             ICE, track and videoChannel events, frames read off B's
 *             stream, the stats
 *   glare     both sides open a data channel, before the answer and on
 *             connect: one channel kept, the same on both sides, messages
 *             both ways
 *   repeat    three calls in a row on the same backends: each connects
 *             quickly, and no pc or descriptor outlives its call
 *   callback  close and poll refused inside the callback; no event of a
 *             pc closed with events on their way
 *   hooks     (test_contract_webrtc only, through webrtc/src/test_hooks.h)
 *             the shared camera opened once for every sender and held while
 *             one is left; the receive cap's prefix, error and close
 *   flood     a receiver that does not poll while the sender keeps to the
 *             window: under 16 MiB everything arrives; past it, as
 *             dataBackpressure says (dataMessage): 1, the sender is held
 *             back and nothing is lost; 0, an unbroken prefix, one fatal
 *             dataChannel error, the channel closed, nothing after
 *
 * Every wait is bounded; a check that fails names its line and exits 1. */

#define _GNU_SOURCE
#include "another_rtc.h"
#include "rtcmv.h"   /* the frame stream reader: both write rtc-mv's wire format */
#ifdef TEST_WEBRTC_HOOKS
#include "test_hooks.h"
#endif

#include <dirent.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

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
/* Two sides and their events                                           */
/* ------------------------------------------------------------------ */

typedef struct side side;
struct side {
    const char *name;
    another_rtc_backend *b;
    side *peer;
    int route;                      /* pass descriptions and candidates to peer */
    another_rtc_peer_config callee; /* a pc the peer's offer creates */
    const char *glare_label;        /* the callee opens a channel of its own ... */
    int glare_on_connect;           /* ... on connected, else before its answer */
    int in_callback_checks;         /* once: close and poll from the callback */
};
static side A = { .name = "A" }, B = { .name = "B" };
static int g_auto_answer;           /* the implementation answers by itself */
static char g_frame_dir[256];

typedef struct {
    side *s;
    another_rtc_event_type type;
    char pc[32];
    char a[64];       /* sdp_type, mid, track, op, label, device id */
    char *text;       /* sdp, candidate, stream name, reason, message */
    int i1, i2;       /* state, kind, direction, fatal */
    size_t size;
    double t;
} rec;

#define MAXREC 40000
static rec g_rec[MAXREC];
static int g_nrec;

/* The flood's messages: a chunk each, numbered in the first four bytes, the
 * rest a pattern of the number; checked as they come, not kept. */
static int g_flood_next, g_flood_bad;
static size_t g_flood_outstanding;   /* sent since the last dataLow */
static void flood_fill(uint8_t *m, uint32_t k)
{
    memcpy(m, &k, 4);
    for (size_t i = 4; i < ANOTHER_RTC_DATA_CHUNK; i++) m[i] = (uint8_t)(k * 31 + i);
}
static void flood_check(const uint8_t *m, size_t size)
{
    static uint8_t want[ANOTHER_RTC_DATA_CHUNK];
    flood_fill(want, (uint32_t)g_flood_next++);
    if (size != sizeof(want) || memcmp(m, want, size) != 0) g_flood_bad++;
}

static void route(side *s, const another_rtc_event *ev)
{
    side *o = s->peer;
    another_rtc_pc *pc = another_rtc_peer(o->b, ev->pc);
    if (ev->type == ANOTHER_RTC_EV_ICE_CANDIDATE && pc) {
        EQ(another_rtc_add_remote_candidate(pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid),
           ANOTHER_RTC_OK);
        return;
    }
    if (ev->type != ANOTHER_RTC_EV_LOCAL_DESCRIPTION) return;
    int offer = strcmp(ev->u.local_description.sdp_type, "offer") == 0;
    if (!pc && offer) EQ(another_rtc_create_peer(o->b, ev->pc, &o->callee, &pc), ANOTHER_RTC_OK);
    if (!pc) return;
    EQ(another_rtc_set_remote_description(pc, ev->u.local_description.sdp,
                                          ev->u.local_description.sdp_type), ANOTHER_RTC_OK);
    if (!offer) return;
    if (o->glare_label && !o->glare_on_connect)
        EQ(another_rtc_open_data_channel(pc, o->glare_label), ANOTHER_RTC_OK);
    /* Without autoAnswer the callee asks for its answer itself. */
    if (!g_auto_answer) EQ(another_rtc_set_local_description(pc, NULL, "answer"), ANOTHER_RTC_OK);
}

static void on_event(void *user, const another_rtc_event *ev)
{
    side *s = user;
    CHECK(ev->pc && another_rtc_event_type_name(ev->type));
    CHECK(ev->peer == NULL || strcmp(another_rtc_peer_id(ev->peer), ev->pc) == 0);
    CHECK(g_nrec < MAXREC);
    rec *r = &g_rec[g_nrec++];
    memset(r, 0, sizeof(*r));
    r->s = s;
    r->type = ev->type;
    r->t = now_s();
    snprintf(r->pc, sizeof(r->pc), "%s", ev->pc);
    const char *a = NULL, *text = NULL;
    switch (ev->type) {
    case ANOTHER_RTC_EV_LOCAL_DESCRIPTION:
        a = ev->u.local_description.sdp_type; text = ev->u.local_description.sdp; break;
    case ANOTHER_RTC_EV_ICE_CANDIDATE:
        a = ev->u.ice_candidate.mid; text = ev->u.ice_candidate.candidate; break;
    case ANOTHER_RTC_EV_GATHERING_STATE: r->i1 = ev->u.gathering_state.state; break;
    case ANOTHER_RTC_EV_CONNECTION_STATE: r->i1 = ev->u.connection_state.state; break;
    case ANOTHER_RTC_EV_TRACK:
        a = ev->u.track.track; text = ev->u.track.mid; r->i1 = ev->u.track.kind; break;
    case ANOTHER_RTC_EV_VIDEO_CHANNEL:
        a = ev->u.video_channel.track;
        r->i1 = ev->u.video_channel.direction;
        r->i2 = ev->u.video_channel.channel.kind;
        text = r->i2 == ANOTHER_RTC_CHANNEL_STREAM ? ev->u.video_channel.channel.name
                                                   : ev->u.video_channel.channel.id;
        break;
    case ANOTHER_RTC_EV_DEVICE_FALLBACK:
        a = ev->u.device_fallback.id; text = ev->u.device_fallback.reason; r->i1 = ev->u.device_fallback.kind;
        break;
    case ANOTHER_RTC_EV_ERROR:
        a = ev->u.error.op; text = ev->u.error.reason; r->i1 = ev->u.error.fatal; r->i2 = ev->u.error.kind;
        fprintf(stderr, "  %s %s: error op %s fatal %d: %s\n", s->name, ev->pc, a, r->i1, text);
        break;
    case ANOTHER_RTC_EV_DATA_CHANNEL:
        a = ev->u.data_channel.label; r->i1 = ev->u.data_channel.state; break;
    case ANOTHER_RTC_EV_DATA_MESSAGE:
        r->size = ev->u.data_message.size;
        if (strcmp(ev->pc, "flood") == 0) {
            flood_check(ev->u.data_message.bytes, r->size);
            break;
        }
        r->text = malloc(r->size + 1);
        CHECK(r->text);
        memcpy(r->text, ev->u.data_message.bytes, r->size);
        r->text[r->size] = 0;
        break;
    case ANOTHER_RTC_EV_DATA_LOW:
        if (strcmp(ev->pc, "flood") == 0) g_flood_outstanding = 0;
        break;
    case ANOTHER_RTC_EV_DEVICE_LOST:
        a = ev->u.device_lost.id; text = ev->u.device_lost.reason; r->i1 = ev->u.device_lost.kind; break;
    }
    if (a) snprintf(r->a, sizeof(r->a), "%s", a);
    if (text) r->text = strdup(text);

    if (s->in_callback_checks) {
        s->in_callback_checks = 0;
        EQ(another_rtc_close(s->b), ANOTHER_RTC_E_STATE);
        EQ(another_rtc_poll(s->b, 0), ANOTHER_RTC_E_STATE);
    }
    /* What a host does with the peer's tracks: hear the audio, show the video. */
    if (ev->type == ANOTHER_RTC_EV_TRACK) {
        if (ev->u.track.kind == ANOTHER_RTC_AUDIO)
            EQ(another_rtc_attach_audio(ev->peer, ev->u.track.track, NULL), ANOTHER_RTC_OK);
        else
            EQ(another_rtc_attach_video_receiver(ev->peer, ev->u.track.track), ANOTHER_RTC_OK);
    }
    if (ev->type == ANOTHER_RTC_EV_CONNECTION_STATE && ev->u.connection_state.state == ANOTHER_RTC_CONN_CONNECTED &&
        s->glare_label && s->glare_on_connect)
        EQ(another_rtc_open_data_channel(ev->peer, s->glare_label), ANOTHER_RTC_OK);
    if (s->route) route(s, ev);
}

/* The first record of side s (NULL: either), pc, type, from `from` on. */
static rec *find(side *s, const char *pc, another_rtc_event_type type, int from)
{
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && strcmp(g_rec[i].pc, pc) == 0)
            return &g_rec[i];
    return NULL;
}

static rec *find_last(side *s, const char *pc, another_rtc_event_type type, int from)
{
    for (int i = g_nrec - 1; i >= from; i--)
        if (g_rec[i].s == s && g_rec[i].type == type && strcmp(g_rec[i].pc, pc) == 0)
            return &g_rec[i];
    return NULL;
}

static int count(side *s, const char *pc, another_rtc_event_type type, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && strcmp(g_rec[i].pc, pc) == 0) n++;
    return n;
}

static int fatal_errors(const char *pc, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].type == ANOTHER_RTC_EV_ERROR && g_rec[i].i1 && strcmp(g_rec[i].pc, pc) == 0) n++;
    return n;
}

static int connected(side *s, const char *pc, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == ANOTHER_RTC_EV_CONNECTION_STATE &&
            g_rec[i].i1 == ANOTHER_RTC_CONN_CONNECTED && strcmp(g_rec[i].pc, pc) == 0)
            return 1;
    return 0;
}

/* Poll both backends until done(from) holds or secs pass. */
static const char *g_pc;   /* the pc the predicates look at */
static int pump(double secs, int (*done)(int), int from)
{
    double end = now_s() + secs;
    for (;;) {
        if (done && done(from)) return 1;
        if (A.b) CHECK(another_rtc_poll(A.b, 5) >= 0);
        if (B.b) CHECK(another_rtc_poll(B.b, 5) >= 0);
        if (now_s() > end) return done ? done(from) : 0;
    }
}
static void settle(double secs) { pump(secs, NULL, 0); }
static int both_up(int from) { return connected(&A, g_pc, from) && connected(&B, g_pc, from); }

static another_rtc_backend *open_backend(side *s)
{
    another_rtc_config c;
    memset(&c, 0, sizeof(c));
    c.abi = ANOTHER_RTC_ABI_VERSION;
    c.frame_dir = g_frame_dir;
    c.on_event = on_event;
    c.user = s;
    EQ(another_rtc_open(&c, &s->b), ANOTHER_RTC_OK);
    CHECK(s->b);
    return s->b;
}

static another_rtc_peer_config local_cfg(int data, another_rtc_role role)
{
    another_rtc_peer_config c;
    memset(&c, 0, sizeof(c));
    c.data = data;
    c.role = role;
    c.bind_address = "127.0.0.1";   /* loopback only: no other interface's candidates */
    return c;
}

static size_t live_peers(another_rtc_backend *b)
{
    another_rtc_status st;
    EQ(another_rtc_status_get(b, &st, sizeof(st)), ANOTHER_RTC_OK);
    return st.peers;
}

static int open_fds(void)
{
    DIR *d = opendir("/proc/self/fd");
    CHECK(d);
    int n = 0;
    while (readdir(d)) n++;
    closedir(d);
    return n;
}

/* I420 frames read off a stream within `secs` (both backends kept polling);
 * the last one's size. */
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
        pump(0, NULL, 0);
        struct pollfd p = { (int)fd, POLLIN, 0 };
        if (poll(&p, 1, 20) <= 0) continue;
        ssize_t n = read((int)fd, buf, sizeof(buf));
        CHECK(n > 0);
        CHECK(rtcmv_frame_reader_feed(r, buf, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        while (rtcmv_frame_reader_take(r, &m)) {
            CHECK(m.format == RTCMV_FMT_I420);
            frames++;
            *w = m.width;
            *h = m.height;
        }
    }
    rtcmv_frame_reader_free(r);
    close((int)fd);
    return frames;
}

/* ------------------------------------------------------------------ */
/* open                                                                 */
/* ------------------------------------------------------------------ */

static void t_open(void)
{
    EQ(another_rtc_abi_version(), ANOTHER_RTC_ABI_VERSION);
    another_rtc_config c;
    memset(&c, 0, sizeof(c));
    another_rtc_backend *b = (another_rtc_backend *)&c;
    EQ(another_rtc_open(NULL, &b), ANOTHER_RTC_E_INVALID);
    CHECK(b == NULL);
    c.abi = ANOTHER_RTC_ABI_VERSION;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_INVALID);             /* no on_event */
    c.on_event = on_event;
    c.user = &A;
    EQ(another_rtc_open(&c, NULL), ANOTHER_RTC_E_INVALID);
    c.abi = (uint32_t)(ANOTHER_RTC_ABI_MAJOR + 1) << 16;
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_VERSION);
    c.abi = ANOTHER_RTC_ABI_VERSION + 1;                             /* a later minor */
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_E_VERSION);
    c.abi = (uint32_t)ANOTHER_RTC_ABI_MAJOR << 16;                   /* 1.0: still served */
    EQ(another_rtc_open(&c, &b), ANOTHER_RTC_OK);
    EQ(another_rtc_close(b), ANOTHER_RTC_OK);
    EQ(another_rtc_close(NULL), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* caps                                                                 */
/* ------------------------------------------------------------------ */

static int has_codec(another_rtc_backend *b, another_rtc_media_kind kind, const char *name)
{
    const char *const *names;
    size_t n;
    EQ(another_rtc_codecs(b, kind, &names, &n), ANOTHER_RTC_OK);
    for (size_t i = 0; i < n; i++)
        if (strcmp(names[i], name) == 0) return 1;
    return 0;
}

static void t_caps(void)
{
    another_rtc_backend *b = A.b;
    uint32_t caps;
    EQ(another_rtc_capabilities(b, &caps), ANOTHER_RTC_OK);
    EQ(caps >> ANOTHER_RTC_CAP_COUNT, 0);
    printf("  capabilities:");
    for (int i = 0; i < ANOTHER_RTC_CAP_COUNT; i++) {
        another_rtc_cap f = (another_rtc_cap)(1u << i);
        EQ(another_rtc_capability(b, f), (caps & f) != 0);
        if (caps & f) printf(" %s", another_rtc_capability_name(f));
    }
    printf("\n");
    /* What this suite needs of an implementation, all of it in the header. */
    uint32_t need = ANOTHER_RTC_CAP_TRICKLE_ICE | ANOTHER_RTC_CAP_DATA_CHANNEL | ANOTHER_RTC_CAP_AUDIO_CALLS |
                    ANOTHER_RTC_CAP_VIDEO_CALLS | ANOTHER_RTC_CAP_VIDEO_CHANNEL;
    EQ(caps & need, need);
    if (caps & ANOTHER_RTC_CAP_PREVIEW) CHECK(caps & ANOTHER_RTC_CAP_SHARED_CAPTURE);
    else EQ(another_rtc_open_preview(b, "self", "test", NULL), ANOTHER_RTC_E_UNSUPPORTED);
    g_auto_answer = (caps & ANOTHER_RTC_CAP_AUTO_ANSWER) != 0;

    another_rtc_status st;
    EQ(another_rtc_status_get(b, &st, sizeof(st)), ANOTHER_RTC_OK);
    CHECK(st.abi == ANOTHER_RTC_ABI_VERSION && st.name && *st.name && st.capabilities == caps &&
          st.peers == 0 && st.event_thread == 0 && strcmp(st.frame_dir, g_frame_dir) == 0);
    printf("  backend: %s\n", st.name);

    /* Each payload type sent is a codec decoded; opus and VP8 are both's. */
    CHECK(has_codec(b, ANOTHER_RTC_AUDIO, "opus") && has_codec(b, ANOTHER_RTC_VIDEO, "vp8"));
    for (another_rtc_media_kind k = ANOTHER_RTC_AUDIO; k <= ANOTHER_RTC_VIDEO; k++) {
        another_rtc_payload_type *pt;
        size_t n;
        int opus = 0, vp8 = 0;
        EQ(another_rtc_payload_types(b, k, &pt, &n), ANOTHER_RTC_OK);
        CHECK(n >= 1);
        for (size_t i = 0; i < n; i++) {
            char lower[32];
            size_t j = 0;
            for (; pt[i].name[j] && j < sizeof(lower) - 1; j++) lower[j] = (char)(pt[i].name[j] | 0x20);
            lower[j] = 0;
            CHECK(pt[i].kind == k && pt[i].id >= 0 && pt[i].id < 128 && has_codec(b, k, lower));
            opus |= strcmp(lower, "opus") == 0 && pt[i].clockrate == 48000 && pt[i].channels == 2;
            vp8 |= strcmp(lower, "vp8") == 0 && pt[i].clockrate == 90000 && pt[i].channels == 0;
        }
        CHECK(k == ANOTHER_RTC_AUDIO ? opus : vp8);
        another_rtc_free(pt);
    }
}

/* ------------------------------------------------------------------ */
/* handles                                                              */
/* ------------------------------------------------------------------ */

static void t_handles(void)
{
    another_rtc_backend *b = A.b;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    another_rtc_pc *p = NULL, *again = NULL;
    another_rtc_stats s;
    EQ(another_rtc_create_peer(b, "p", &c, &p), ANOTHER_RTC_OK);
    CHECK(p && another_rtc_peer(b, "p") == p && strcmp(another_rtc_peer_id(p), "p") == 0);
    EQ(another_rtc_create_peer(b, "p", &c, &again), ANOTHER_RTC_E_EXISTS);
    CHECK(another_rtc_peer(B.b, "p") == NULL);        /* ids are per backend */
    CHECK(another_rtc_peer(b, "nosuch") == NULL && another_rtc_peer_id(NULL) == NULL);
    EQ(another_rtc_create_peer(b, NULL, &c, &again), ANOTHER_RTC_E_INVALID);
    EQ(another_rtc_add_track(NULL, "t", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_INVALID);
    EQ(live_peers(b), 1);

    EQ(another_rtc_close_peer(p), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(p), ANOTHER_RTC_OK);     /* again: a no-op */
    CHECK(another_rtc_peer(b, "p") == NULL);
    EQ(live_peers(b), 0);
    EQ(another_rtc_add_track(p, "t", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_set_local_description(p, NULL, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_open_data_channel(p, NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_attach_audio(p, "t", NULL), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_pc_stats(p, &s, sizeof(s)), ANOTHER_RTC_E_CLOSED);

    EQ(another_rtc_create_peer(b, "p", &c, &again), ANOTHER_RTC_OK);   /* the id is free */
    CHECK(another_rtc_peer(b, "p") == again);
    EQ(another_rtc_pc_stats(again, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.tracks == 0 && !s.data_open);
    EQ(another_rtc_close_peer(again), ANOTHER_RTC_OK);

    c = local_cfg(1, ANOTHER_RTC_ROLE_ANSWERER);       /* the channel is the initiator's */
    EQ(another_rtc_create_peer(b, "ans", &c, &p), ANOTHER_RTC_OK);
    EQ(another_rtc_open_data_channel(p, NULL), ANOTHER_RTC_E_STATE);
    EQ(another_rtc_close_peer(p), ANOTHER_RTC_OK);
}

/* ------------------------------------------------------------------ */
/* preview                                                              */
/* ------------------------------------------------------------------ */

static int g_previews_want;
static int previews(int from)
{
    return count(&A, "p", ANOTHER_RTC_EV_VIDEO_CHANNEL, from) + count(&A, "q", ANOTHER_RTC_EV_VIDEO_CHANNEL, from)
           >= g_previews_want;
}

static void t_preview(void)
{
    int from = g_nrec;
    int shared = another_rtc_capability(A.b, ANOTHER_RTC_CAP_SHARED_CAPTURE) == 1;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
    another_rtc_pc *p, *q;
    EQ(another_rtc_create_peer(A.b, "p", &c, &p), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(p, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(p, "cam", "test"), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(p, "cam", "test"), ANOTHER_RTC_OK);   /* one per pc: a no-op */
    EQ(another_rtc_create_peer(A.b, "q", &c, &q), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(q, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(q, "cam", "test"), ANOTHER_RTC_OK);
    g_previews_want = 2;
    CHECK(pump(10.0, previews, from));
    settle(0.3);
    EQ(count(&A, "p", ANOTHER_RTC_EV_VIDEO_CHANNEL, from), 1);
    EQ(count(&A, "q", ANOTHER_RTC_EV_VIDEO_CHANNEL, from), 1);
    rec *pv = find(&A, "p", ANOTHER_RTC_EV_VIDEO_CHANNEL, from);
    rec *qv = find(&A, "q", ANOTHER_RTC_EV_VIDEO_CHANNEL, from);
    CHECK(pv->i1 == ANOTHER_RTC_VIDEO_PREVIEW && pv->i2 == ANOTHER_RTC_CHANNEL_STREAM && strcmp(pv->a, "cam") == 0);
    CHECK(qv->i1 == ANOTHER_RTC_VIDEO_PREVIEW && qv->i2 == ANOTHER_RTC_CHANNEL_STREAM);
    /* sharedCapture: one camera, one stream for every sender; else one each. */
    EQ(strcmp(pv->text, qv->text) == 0, shared);
    printf("  preview: p %s, q %s\n", pv->text, qv->text);

    /* Closing one sender leaves the other's stream alive. */
    EQ(another_rtc_close_peer(p), ANOTHER_RTC_OK);
    int w = 0, h = 0;
    int frames = read_frames(qv->text, 3, 10.0, &w, &h);
    printf("  preview: %d frames %dx%d after p closed\n", frames, w, h);
    CHECK(frames >= 3 && w > 0 && h > 0);
    EQ(another_rtc_close_peer(q), ANOTHER_RTC_OK);
    EQ(fatal_errors("p", from) + fatal_errors("q", from), 0);
}

/* ------------------------------------------------------------------ */
/* ice                                                                  */
/* ------------------------------------------------------------------ */

static void t_ice(void)
{
    /* As a host builds them from XEP-0215 external services (TURN
     * credentials percent-encoded, IPv6 in brackets): each alone, then all
     * on one pc. */
    static const char *const urls[] = {
        "stun:192.0.2.1:3478",
        "turn:1789622312%3Aabc:c2VjcmV0%2B%2F%3D@192.0.2.1:3478?transport=udp",
        "stun:[2001:db8::1]:3478",
        "turn:u:p@[2001:db8::1]:3478?transport=udp",
        "turns:user%40example:pa%3Ass@turn.example.com:5349?transport=tcp",
    };
    const size_t n = sizeof(urls) / sizeof(urls[0]);
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    another_rtc_pc *pc = NULL;
    int refused = 0;
    for (size_t i = 0; i <= n; i++) {
        c.ice_servers = i < n ? &urls[i] : urls;
        c.ice_server_count = i < n ? 1 : n;
        int rc = another_rtc_create_peer(A.b, "ice", &c, &pc);
        if (rc != ANOTHER_RTC_OK) {
            printf("  ice: %s refused: %s\n", i < n ? urls[i] : "all of them", another_rtc_strerror(rc));
            refused++;
        } else {
            EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
        }
    }
    EQ(refused, 0);
    const char *bad[] = { "foo://bar" };
    c.ice_servers = bad;
    c.ice_server_count = 1;
    EQ(another_rtc_create_peer(A.b, "ice", &c, &pc), ANOTHER_RTC_E_FAILURE);
    CHECK(another_rtc_peer(A.b, "ice") == NULL);
}

/* ------------------------------------------------------------------ */
/* call                                                                 */
/* ------------------------------------------------------------------ */

/* A counter a backend does not keep is -1; one it keeps has counted. */
#define COUNTED(v) ((v) == -1 || (v) > 0)

/* The header's promise for an audio side: it runs, or no device could
 * serve it and the host was told (error op attachAudio kind <k> fatal 0). */
static int audio_side_ok(side *sd, const char *pc, another_rtc_device_kind kind, int running, int from)
{
    if (running) return 1;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s == sd && r->type == ANOTHER_RTC_EV_ERROR && strcmp(r->pc, pc) == 0 &&
            strcmp(r->a, "attachAudio") == 0 && r->i2 == (int)kind && r->i1 == 0)
            return 1;
    }
    printf("  %s %s: the %s side does not run, and no attachAudio error said so\n", sd->name, pc,
           another_rtc_device_kind_name(kind));
    return 0;
}

static void print_stats(const char *who, const another_rtc_stats *s)
{
    printf("  stats %s: %s <-> %s, tracks %zu, audio capture %d playback %d, video sender %d receiver %d, "
           "rtp sent %lld received %lld\n", who, s->local_address, s->remote_address, s->tracks,
           s->audio_capture, s->audio_playback, s->video_sender, s->video_receiver,
           (long long)s->rtp_packets_sent, (long long)s->rtp_packets_received);
}

static void t_call(void)
{
    int from = g_nrec;
    g_pc = "call";
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
    another_rtc_pc *a;
    EQ(another_rtc_create_peer(A.b, "call", &c, &a), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(a, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(a, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(a, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_E_EXISTS);
    /* Our media before the answer, as a caller does. */
    EQ(another_rtc_attach_audio(a, "mic", NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(a, "cam", "test"), ANOTHER_RTC_OK);
    B.callee = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(another_rtc_set_local_description(a, NULL, NULL), ANOTHER_RTC_OK);   /* the role: an offer */
    CHECK(pump(20.0, both_up, from));
    another_rtc_pc *bp = another_rtc_peer(B.b, "call");
    CHECK(bp);
    printf("  call: connected both ways\n");

    rec *offer = find(&A, "call", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && strcmp(offer->a, "offer") == 0);
    CHECK(strstr(offer->text, "m=audio ") && strstr(offer->text, "m=video "));
    rec *answer = find(&B, "call", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from);
    CHECK(answer && strcmp(answer->a, "answer") == 0);
    EQ(count(&B, "call", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from), 1);
    CHECK(find(&A, "call", ANOTHER_RTC_EV_ICE_CANDIDATE, from) && find(&B, "call", ANOTHER_RTC_EV_ICE_CANDIDATE, from));

    /* B heard A's two tracks, one of each kind. */
    char b_video[64] = "";
    int b_audio = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != ANOTHER_RTC_EV_TRACK) continue;
        CHECK(*r->a && r->text && *r->text);
        if (r->i1 == ANOTHER_RTC_AUDIO) b_audio++;
        else { CHECK(!*b_video); snprintf(b_video, sizeof(b_video), "%s", r->a); }
    }
    CHECK(b_audio == 1 && *b_video);

    /* Video A -> B: A's preview, B's incoming stream, frames on it. */
    rec *pv = find(&A, "call", ANOTHER_RTC_EV_VIDEO_CHANNEL, from);
    CHECK(pv && pv->i1 == ANOTHER_RTC_VIDEO_PREVIEW && pv->i2 == ANOTHER_RTC_CHANNEL_STREAM && strcmp(pv->a, "cam") == 0);
    rec *in = NULL;
    for (int i = from; i < g_nrec && !in; i++)
        if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "call") == 0)
            in = &g_rec[i];
    CHECK(in && in->i1 == ANOTHER_RTC_VIDEO_INCOMING && in->i2 == ANOTHER_RTC_CHANNEL_STREAM &&
          strcmp(in->a, b_video) == 0);
    CHECK(strncmp(in->text, g_frame_dir, strlen(g_frame_dir)) == 0);   /* in the frame directory */
    int w = 0, h = 0;
    int frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  video: %d frames %dx%d read off B's stream\n", frames, w, h);
    CHECK(frames >= 10 && w > 0 && h > 0);

    settle(1.5);   /* audio both ways for a while */
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(a, &s, sizeof(s)), ANOTHER_RTC_OK);
    print_stats("A", &s);
    CHECK(s.connection_state == ANOTHER_RTC_CONN_CONNECTED && s.signaling_state == ANOTHER_RTC_SIGNALING_STABLE);
    CHECK(*s.local_candidate && *s.remote_candidate && *s.local_address && *s.remote_address);
    CHECK(s.tracks >= 2 && s.video_sender && !s.data_open);
    CHECK(audio_side_ok(&A, "call", ANOTHER_RTC_DEVICE_CAPTURE, s.audio_capture, from));
    CHECK(audio_side_ok(&A, "call", ANOTHER_RTC_DEVICE_PLAYBACK, s.audio_playback, from));
    CHECK(COUNTED(s.rtp_packets_sent) && COUNTED(s.rtp_packets_received));
    EQ(another_rtc_pc_stats(bp, &s, sizeof(s)), ANOTHER_RTC_OK);
    print_stats("B", &s);
    CHECK(s.connection_state == ANOTHER_RTC_CONN_CONNECTED && s.tracks >= 2 && s.video_receiver);
    CHECK(audio_side_ok(&B, "call", ANOTHER_RTC_DEVICE_CAPTURE, s.audio_capture, from));
    CHECK(audio_side_ok(&B, "call", ANOTHER_RTC_DEVICE_PLAYBACK, s.audio_playback, from));
    CHECK(COUNTED(s.rtp_packets_sent) && COUNTED(s.rtp_packets_received));
    EQ(fatal_errors("call", from), 0);
    EQ(live_peers(A.b), 1);
    EQ(live_peers(B.b), 1);

    EQ(another_rtc_close_peer(bp), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* glare                                                                */
/* ------------------------------------------------------------------ */

/* Both sides' last word on the channel is open, and nothing has been said
 * of it for 300 ms: a glare is decided within moments of the second. */
static int channel_settled(int from)
{
    rec *a = find_last(&A, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    rec *b = find_last(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    return a && b && a->i1 == ANOTHER_RTC_DATA_OPEN && b->i1 == ANOTHER_RTC_DATA_OPEN &&
           now_s() - a->t > 0.3 && now_s() - b->t > 0.3;
}
static int messages_both(int from)
{
    return count(&A, "file", ANOTHER_RTC_EV_DATA_MESSAGE, from) && count(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, from);
}

static void dc_history(side *s, int from)
{
    printf("    %s:", s->name);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == ANOTHER_RTC_EV_DATA_CHANNEL && strcmp(g_rec[i].pc, "file") == 0)
            printf(" %s %s", g_rec[i].a, another_rtc_data_state_name(g_rec[i].i1));
    printf("\n");
}

static void glare_round(int round, int on_connect)
{
    int from = g_nrec;
    const char *shape = on_connect ? "on connect" : "before the answer";
    another_rtc_peer_config c = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    another_rtc_pc *a;
    EQ(another_rtc_create_peer(A.b, "file", &c, &a), ANOTHER_RTC_OK);
    B.callee = c;
    B.glare_label = "glare-b";
    B.glare_on_connect = on_connect;
    A.route = B.route = 1;
    EQ(another_rtc_open_data_channel(a, "glare-a"), ANOTHER_RTC_OK);
    /* A no-op where the channel brought its offer (libdatachannel), the
     * offer where it did not. */
    EQ(another_rtc_set_local_description(a, NULL, NULL), ANOTHER_RTC_OK);
    int ok = pump(15.0, channel_settled, from);
    if (!ok) {
        printf("  glare round %d (%s): no channel open on both sides\n", round, shape);
        dc_history(&A, from);
        dc_history(&B, from);
    }
    CHECK(ok);
    rec *ac = find_last(&A, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    rec *bc = find_last(&B, "file", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    CHECK(strcmp(ac->a, bc->a) == 0);   /* one channel, the same on both sides */
    another_rtc_pc *b = another_rtc_peer(B.b, "file");
    another_rtc_stats s;
    EQ(another_rtc_pc_stats(a, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.data_open);
    EQ(another_rtc_pc_stats(b, &s, sizeof(s)), ANOTHER_RTC_OK);
    CHECK(s.data_open);

    int mark = g_nrec;
    EQ(another_rtc_send_data(a, "from a", 6), ANOTHER_RTC_OK);
    EQ(another_rtc_send_data(b, "from b", 6), ANOTHER_RTC_OK);
    CHECK(pump(5.0, messages_both, mark));
    settle(0.1);
    EQ(count(&A, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark), 1);
    EQ(count(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark), 1);
    CHECK(strcmp(find(&A, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark)->text, "from b") == 0);
    CHECK(strcmp(find(&B, "file", ANOTHER_RTC_EV_DATA_MESSAGE, mark)->text, "from a") == 0);
    EQ(fatal_errors("file", from), 0);
    printf("  glare round %d (%s): kept %s\n", round, shape, ac->a);

    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(b), ANOTHER_RTC_OK);
    A.route = B.route = 0;
    B.glare_label = NULL;
}

static void t_glare(void)
{
    for (int round = 1; round <= 4; round++) glare_round(round, round % 2 == 0);
}

/* ------------------------------------------------------------------ */
/* repeat                                                               */
/* ------------------------------------------------------------------ */

static void t_repeat(void)
{
    int fds_after_first = 0;
    g_pc = "rep";
    for (int i = 1; i <= 3; i++) {
        int from = g_nrec;
        double t0 = now_s();
        another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
        another_rtc_pc *a;
        EQ(another_rtc_create_peer(A.b, "rep", &c, &a), ANOTHER_RTC_OK);
        EQ(another_rtc_add_track(a, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
        EQ(another_rtc_attach_audio(a, "mic", NULL), ANOTHER_RTC_OK);
        B.callee = local_cfg(0, ANOTHER_RTC_ROLE_AUTO);
        A.route = B.route = 1;
        EQ(another_rtc_set_local_description(a, NULL, NULL), ANOTHER_RTC_OK);
        CHECK(pump(15.0, both_up, from));
        double ms = (now_s() - t0) * 1000.0;
        printf("  call %d: connected in %.0f ms\n", i, ms);
        CHECK(ms < 5000);   /* loopback is well under a second; a stuck device module is 10 s */
        settle(0.5);
        another_rtc_stats s;
        EQ(another_rtc_pc_stats(a, &s, sizeof(s)), ANOTHER_RTC_OK);
        if (i == 1) print_stats("A", &s);
        CHECK(audio_side_ok(&A, "rep", ANOTHER_RTC_DEVICE_CAPTURE, s.audio_capture, from));
        CHECK(audio_side_ok(&A, "rep", ANOTHER_RTC_DEVICE_PLAYBACK, s.audio_playback, from));
        /* Audio alone on this call: a side that says it runs has moved
         * packets, where the backend counts them. */
        CHECK(!s.audio_capture || COUNTED(s.rtp_packets_sent));
        CHECK(!s.audio_playback || COUNTED(s.rtp_packets_received));
        EQ(fatal_errors("rep", from), 0);
        EQ(another_rtc_close_peer(another_rtc_peer(B.b, "rep")), ANOTHER_RTC_OK);
        EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
        A.route = B.route = 0;
        settle(0.3);   /* the engines' threads let go of what they held */
        EQ(live_peers(A.b), 0);
        EQ(live_peers(B.b), 0);
        int fds = open_fds();
        printf("  call %d: %d descriptors open after it\n", i, fds);
        if (i == 1) fds_after_first = fds;
        else CHECK(fds <= fds_after_first);
    }
}

/* ------------------------------------------------------------------ */
/* callback                                                             */
/* ------------------------------------------------------------------ */

static int checks_done(int from) { (void)from; return !A.in_callback_checks; }

static void t_callback(void)
{
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
    another_rtc_pc *pc;
    EQ(another_rtc_create_peer(A.b, "cb", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    A.in_callback_checks = 1;   /* on_event: close and poll answer E_STATE there */
    EQ(another_rtc_set_local_description(pc, NULL, NULL), ANOTHER_RTC_OK);
    CHECK(pump(10.0, checks_done, 0));
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);

    /* No event reaches the host before the call that causes it returns,
     * and none of a pc after its close: this one's offer never comes. */
    int from = g_nrec;
    EQ(another_rtc_create_peer(A.b, "gone", &c, &pc), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(pc, "mic", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(pc, NULL, NULL), ANOTHER_RTC_OK);
    EQ(g_nrec, from);
    usleep(300 * 1000);   /* its offer and candidates queue meanwhile */
    EQ(another_rtc_close_peer(pc), ANOTHER_RTC_OK);
    settle(0.5);
    EQ(count(&A, "gone", ANOTHER_RTC_EV_LOCAL_DESCRIPTION, from) + count(&A, "gone", ANOTHER_RTC_EV_ICE_CANDIDATE, from), 0);
    for (int i = from; i < g_nrec; i++) CHECK(strcmp(g_rec[i].pc, "gone") != 0);
}

/* ------------------------------------------------------------------ */
/* hooks (libwebrtc's)                                                  */
/* ------------------------------------------------------------------ */

static int b_closed_flood(int from)
{
    rec *r = find_last(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    return r && r->i1 == ANOTHER_RTC_DATA_CLOSED;
}
static int flood_open(int from)
{
    rec *a = find_last(&A, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    rec *b = find_last(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, from);
    return a && b && a->i1 == ANOTHER_RTC_DATA_OPEN && b->i1 == ANOTHER_RTC_DATA_OPEN;
}

/* A data pc pair "flood", open on both sides. */
static another_rtc_pc *flood_pair(int from)
{
    another_rtc_peer_config c = local_cfg(1, ANOTHER_RTC_ROLE_AUTO);
    another_rtc_pc *a;
    EQ(another_rtc_create_peer(A.b, "flood", &c, &a), ANOTHER_RTC_OK);
    B.callee = c;
    A.route = B.route = 1;
    EQ(another_rtc_open_data_channel(a, NULL), ANOTHER_RTC_OK);
    EQ(another_rtc_set_local_description(a, NULL, NULL), ANOTHER_RTC_OK);
    CHECK(pump(15.0, flood_open, from));
    A.route = B.route = 0;
    g_flood_next = g_flood_bad = 0;
    g_flood_outstanding = 0;
    return a;
}

#ifdef TEST_WEBRTC_HOOKS
static void t_hooks(void)
{
    /* One camera for every sender: a second attach on a pc and a second
     * pc's sender open it no more; it stays open while one holds it. */
    another_rtc_test_camera_state cam;
    another_rtc_test_camera(&cam);
    EQ(cam.open, 0);
    int opens = cam.opens;
    another_rtc_peer_config c = local_cfg(0, ANOTHER_RTC_ROLE_OFFERER);
    another_rtc_pc *p, *q;
    EQ(another_rtc_create_peer(A.b, "p", &c, &p), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(p, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(p, "cam", "test"), ANOTHER_RTC_OK);
    settle(0.5);
    EQ(another_rtc_attach_video_sender(p, "cam", "test"), ANOTHER_RTC_OK);
    EQ(another_rtc_create_peer(A.b, "q", &c, &q), ANOTHER_RTC_OK);
    EQ(another_rtc_add_track(q, "cam", ANOTHER_RTC_VIDEO, ANOTHER_RTC_SENDRECV), ANOTHER_RTC_OK);
    EQ(another_rtc_attach_video_sender(q, "cam", "test"), ANOTHER_RTC_OK);
    settle(0.5);
    another_rtc_test_camera(&cam);
    printf("  camera: open %d opens %d users %d\n", cam.open, cam.opens - opens, cam.users);
    CHECK(cam.open == 1 && cam.opens == opens + 1 && cam.users == 2);
    EQ(another_rtc_close_peer(p), ANOTHER_RTC_OK);
    uint64_t before, after, incoming;
    EQ(another_rtc_test_streams(p, &before, &incoming), ANOTHER_RTC_E_CLOSED);
    EQ(another_rtc_test_streams(q, &before, &incoming), ANOTHER_RTC_OK);
    settle(0.5);
    EQ(another_rtc_test_streams(q, &after, &incoming), ANOTHER_RTC_OK);
    another_rtc_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1 && after > before);   /* alive for q */
    EQ(another_rtc_close_peer(q), ANOTHER_RTC_OK);
    another_rtc_test_camera(&cam);
    CHECK(cam.open == 0 && cam.users == 0);

    /* The receive cap: past it B hears an unbroken prefix of the stream,
     * then error op dataChannel fatal 1, then its channel closed. */
    int64_t cap = 1 << 20;
    EQ(another_rtc_test_recv_cap(cap), cap);
    int from = g_nrec;
    another_rtc_pc *a = flood_pair(from);
    static uint8_t m[ANOTHER_RTC_DATA_CHUNK];
    for (uint32_t k = 0; k < 256; k++) {   /* 4 MiB, B not polled */
        flood_fill(m, k);
        EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
        CHECK(another_rtc_poll(A.b, 0) >= 0);
    }
    usleep(1000 * 1000);
    CHECK(pump(10.0, b_closed_flood, from));
    rec *e = NULL;
    for (int i = from; i < g_nrec && !e; i++)
        if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0) e = &g_rec[i];
    printf("  recv cap: B took %d of 256, then: %s\n", g_flood_next, e ? e->text : "(no error)");
    CHECK(e && strcmp(e->a, "dataChannel") == 0 && e->i1 == 1 && strstr(e->text, "receive queue over 1048576 bytes"));
    CHECK(g_flood_next > 0 && g_flood_next < 256 && g_flood_bad == 0);
    CHECK(count(&B, "flood", ANOTHER_RTC_EV_DATA_MESSAGE, (int)(e - g_rec)) == 0);   /* nothing after it */
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(another_rtc_peer(B.b, "flood")), ANOTHER_RTC_OK);
    EQ(another_rtc_test_recv_cap(0), another_rtc_test_recv_cap(-1));
    CHECK(another_rtc_test_recv_cap(-1) > cap);
}
#endif

/* ------------------------------------------------------------------ */
/* flood                                                                */
/* ------------------------------------------------------------------ */

#define FLOOD_MSGS 2048   /* 32 MiB in 16 KiB chunks: more than any queue holds */
#define FLOOD_SMALL 512   /* 8 MiB: under every backend's limit */

/* A sends, keeping to the window (no more than DATA_WINDOW past the last
 * dataLow), up to `upto` chunks, while only A is polled: B stalls. Stops
 * when A has sent them or has been held back for `secs`. */
static void flood_send(another_rtc_pc *a, uint32_t *sent, uint32_t upto, double secs)
{
    static uint8_t m[ANOTHER_RTC_DATA_CHUNK];
    double last = now_s();
    do {
        while (*sent < upto && g_flood_outstanding + sizeof(m) <= ANOTHER_RTC_DATA_WINDOW) {
            flood_fill(m, (*sent)++);
            EQ(another_rtc_send_data(a, m, sizeof(m)), ANOTHER_RTC_OK);
            g_flood_outstanding += sizeof(m);
            last = now_s();
        }
        CHECK(another_rtc_poll(A.b, secs > 0 ? 5 : 0) >= 0);
    } while (*sent < upto && now_s() - last < secs);
}

static int flood_errors(side *s, int fatal, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == ANOTHER_RTC_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0 &&
            g_rec[i].i1 == fatal) n++;
    return n;
}

/* B polls (and A, sending what is left) until B has `want`, B's channel
 * closes (since record `from`) or `secs` pass. */
static void flood_drain(another_rtc_pc *a, uint32_t *sent, uint32_t upto, int want, double secs, int from)
{
    double end = now_s() + secs;
    while (g_flood_next < want && now_s() < end && !b_closed_flood(from)) {
        flood_send(a, sent, upto, 0);
        CHECK(another_rtc_poll(B.b, 5) >= 0);
    }
}

static void t_flood(void)
{
    int from = g_nrec;
    int bp = another_rtc_capability(A.b, ANOTHER_RTC_CAP_DATA_BACKPRESSURE);
    CHECK(bp == 0 || bp == 1);
    another_rtc_pc *a = flood_pair(from);
    another_rtc_pc *b = another_rtc_peer(B.b, "flood");
    uint32_t sent = 0;
    size_t buffered = 0;

    /* Under 16 MiB not yet delivered, every backend keeps all of it. */
    flood_send(a, &sent, FLOOD_SMALL, 3.0);
    EQ(sent, FLOOD_SMALL);
    flood_drain(a, &sent, FLOOD_SMALL, FLOOD_SMALL, 30.0, from);
    printf("  flood: %d chunks sent with B stalled, %d received after, %d damaged\n",
           FLOOD_SMALL, g_flood_next, g_flood_bad);
    EQ(g_flood_next, FLOOD_SMALL);
    EQ(g_flood_bad, 0);
    EQ(fatal_errors("flood", from), 0);

    /* Then more than any queue holds, B stalled again. */
    int mark = g_nrec;
    flood_send(a, &sent, FLOOD_MSGS, 3.0);
    EQ(another_rtc_buffered_amount(a, &buffered), ANOTHER_RTC_OK);
    printf("  flood: dataBackpressure %d: A sent %u of %d chunks with B stalled, %zu bytes buffered\n",
           bp, sent, FLOOD_MSGS, buffered);
    if (bp) {
        /* The engine holds the peer back: A cannot finish, its buffer grows. */
        CHECK(sent < FLOOD_MSGS && buffered > 0);
        flood_drain(a, &sent, FLOOD_MSGS, FLOOD_MSGS, 60.0, mark);
        printf("  flood: B received %d of %d, %d damaged\n", g_flood_next, FLOOD_MSGS, g_flood_bad);
        EQ(g_flood_next, FLOOD_MSGS);
        EQ(g_flood_bad, 0);
        EQ(fatal_errors("flood", from), 0);
        another_rtc_stats s;
        EQ(another_rtc_pc_stats(b, &s, sizeof(s)), ANOTHER_RTC_OK);
        CHECK(s.data_open);
    } else {
        /* Past the backend's queue: an unbroken prefix, one fatal error,
         * the channel closed, nothing after. */
        CHECK(pump(15.0, b_closed_flood, mark));
        settle(0.3);
        rec *e = NULL;
        for (int i = mark; i < g_nrec && !e; i++)
            if (g_rec[i].s == &B && g_rec[i].type == ANOTHER_RTC_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0)
                e = &g_rec[i];
        printf("  flood: B received %d of %d, %d damaged, then: %s\n", g_flood_next, FLOOD_MSGS, g_flood_bad,
               e ? e->text : "(no error)");
        CHECK(e && strcmp(e->a, "dataChannel") == 0 && e->i1 == 1);
        EQ(flood_errors(&B, 1, mark), 1);
        EQ(flood_errors(&B, 0, mark), 0);
        EQ(flood_errors(&A, 1, mark), 0);   /* A's late sends: advisory sendData only */
        CHECK(g_flood_next > FLOOD_SMALL && g_flood_next < FLOOD_MSGS && g_flood_bad == 0);
        int ei = (int)(e - g_rec);
        EQ(count(&B, "flood", ANOTHER_RTC_EV_DATA_MESSAGE, ei), 0);
        rec *closed = find_last(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, ei);
        CHECK(closed && closed->i1 == ANOTHER_RTC_DATA_CLOSED);
        EQ(count(&B, "flood", ANOTHER_RTC_EV_DATA_CHANNEL, ei), 1);
    }
    EQ(another_rtc_close_peer(a), ANOTHER_RTC_OK);
    EQ(another_rtc_close_peer(b), ANOTHER_RTC_OK);
}

/* Each test in order; `test_contract name...` runs only those (after open
 * and caps, which every other one needs). */
static const struct { const char *name; void (*fn)(void); } tests[] = {
    { "handles", t_handles }, { "preview", t_preview }, { "ice", t_ice }, { "call", t_call },
    { "glare", t_glare }, { "repeat", t_repeat }, { "callback", t_callback },
#ifdef TEST_WEBRTC_HOOKS
    { "hooks", t_hooks },
#endif
    { "flood", t_flood },
};

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    snprintf(g_frame_dir, sizeof(g_frame_dir), "%s/another-rtc-contract-XXXXXX",
             getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    CHECK(mkdtemp(g_frame_dir));
    A.peer = &B;
    B.peer = &A;

    printf("open\n");
    t_open();
    open_backend(&A);
    open_backend(&B);
    printf("caps\n");
    t_caps();
    for (size_t i = 0; i < sizeof(tests) / sizeof(tests[0]); i++) {
        int run = argc < 2;
        for (int k = 1; k < argc; k++) run |= strcmp(argv[k], tests[i].name) == 0;
        if (!run) continue;
        printf("%s\n", tests[i].name);
        tests[i].fn();
    }

    EQ(another_rtc_close(A.b), ANOTHER_RTC_OK);
    EQ(another_rtc_close(B.b), ANOTHER_RTC_OK);
    for (int i = 0; i < g_nrec; i++) free(g_rec[i].text);
    rmdir(g_frame_dir);
    printf("test_contract: ok (%d events)\n", g_nrec);
    return 0;
}
