/* test_contract: what tacky_media.h promises, held against each implementation.
 *
 * One program over the header alone, built once per implementation
 * (test_contract on libdatachannel, test_contract_webrtc on libwebrtc), so a
 * promise one keeps and the other does not fails here rather than in a
 * host. Two backends in one process, A calling B over loopback. The devices
 * are each implementation's stand-ins: rtc-ma's null backend and rtc-mv's
 * test camera, libwebrtc's dummy audio module (TACKY_MEDIA_WEBRTC_DUMMY_AUDIO) and
 * its synthetic camera; both name the camera "test". Where the header lets
 * them differ the test asks the capability (autoAnswer: who makes the
 * answer; preview: one preview stream for every sender) rather than
 * assume either.
 *
 *   open      tacky_media_open's refusals; an older minor accepted
 *   caps      capabilities, codecs, payload types and status agree
 *   handles   a live id is taken, a closed pc refuses, its id is free
 *             again, an unknown one is NULL; an ANSWERER opens no channel
 *   preview   one preview stream per sender, one for all under preview,
 *             alive for the pc left after another closes
 *   ice       ICE server URLs as libtacky builds them (TURN credentials
 *             percent-encoded, IPv6) accepted, one nobody parses refused
 *   relay     relay_only (1.5) with a STUN server and no TURN one: no
 *             candidate gathered, none in the offer
 *   certificate (ABI 1.9) a certificate made before the pc: the pc made
 *             with it offers its fingerprint, another pc does not, one
 *             that does not parse is refused
 *   call      audio both ways and video A -> B: offer and answer, trickle
 *             ICE, track and videoChannel events, frames read off B's
 *             stream, the stats
 *   transform (ABI 1.6) a toy frame cipher on both pcs of a call: every
 *             encoded frame through it both ways, named by its track, the
 *             video decoding only through both; cleared, and closed, it is
 *             never called again; refused where it is not the backend's
 *   multi     (ABI 1.6) an SFU's subscriber offer: one audio and two video
 *             lines it only sends on, received on one pc, a stream per
 *             video track; sendonly lines bring nothing back; two more
 *             lines while up (webrtc only: a second video line is a hook)
 *   codecs    (ABI 1.6) a codec named first leads the offer and the
 *             answer, and decodes; none named is the default again on a
 *             line not negotiated yet
 *   glare     both sides open a data channel, before the answer and on
 *             connect: one channel kept, the same on both sides, messages
 *             both ways
 *   repeat    three calls in a row on the same backends: each connects
 *             quickly, and no pc or descriptor outlives its call
 *   redact    the log at debug through a call and TURN URLs with
 *             credentials: neither side's ICE pwd nor a TURN password in it
 *   logsink   the process-wide sink outlives its owner: closing the
 *             backend that holds it hands it to the other one opened with
 *             an on_log, and set_log_level on that one takes it back
 *   callback  close and poll refused inside the callback; no event of a
 *             pc closed with events on their way
 *   refused   a data pc's channel to the peer's pc made without data:
 *             refused there, the opener told it closed, the other host
 *             nothing
 *   camera_off our video off ends the preview stream and sends nothing of
 *             the camera, on brings both back with no new description, also
 *             fast, over and over, and with the camera changed meanwhile;
 *             off before the attach opens nothing
 *   camera_hold (test_contract_webrtc only) the device behind it: closed,
 *             kept for another holder, gone and back, slow to close
 *   idle      (test_contract_webrtc only, first) no device module while
 *             no pc is open, nor any watch asking one; the device list's
 *             own module dropped after it; a pc's watch asks nothing of a
 *             side no call started; the last pc's close drops the module
 *   quiet     (test_contract_webrtc only) libwebrtc's info reaches the
 *             host as debug: none at info through a call's setup
 *   hooks     (test_contract_webrtc only, through webrtc/src/test_hooks.h)
 *             the shared camera opened once for every sender and held while
 *             one is left; the receive cap's prefix, error and close, and
 *             the cap the pc's across a closed channel and its replacement
 *   muted     (test_contract_webrtc only) the peer's renegotiation adds an
 *             audio and a video line to a muted call with the camera open
 *             for a preview: neither new track of ours sends until the
 *             volume and attach_video_sender say so
 *   audio_resume (test_contract_webrtc only) the device module's playout,
 *             then its recording, dead while it says it runs: silent for
 *             good unwatched; watched, back by itself at the first restart
 *             with nothing said, or, with the endpoint back only at the
 *             fourth init, said deviceLost once on every pc with audio and
 *             back after
 *   exit      a process that exits with a backend open, a pc sending
 *             audio and video on it, exits cleanly: no engine torn down by
 *             the static destructors under its own threads
 *   flood     a receiver that does not poll while the sender keeps to the
 *             window: under 16 MiB everything arrives; past it, as
 *             dataBackpressure says (dataMessage): 1, the sender is held
 *             back and nothing is lost; 0, an unbroken prefix, one fatal
 *             dataChannel error, the channel closed, nothing after
 *
 * Every wait is bounded; a check that fails names its line and exits 1. */

#define _GNU_SOURCE
#include "tacky_media.h"
#include "rtcmv.h"   /* the frame stream reader: both write rtc-mv's wire format */
#ifdef TEST_WEBRTC_HOOKS
#include "test_hooks.h"
#endif

#include <dirent.h>
#include <dlfcn.h>
#include <poll.h>
#include <signal.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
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
    tacky_media_backend *b;
    side *peer;
    int route;                      /* pass descriptions and candidates to peer */
    tacky_media_peer_config callee; /* a pc the peer's offer creates */
    const char *glare_label;        /* the callee opens a channel of its own ... */
    int glare_on_connect;           /* ... on connected, else before its answer */
    int in_callback_checks;         /* once: close and poll from the callback */
    tacky_media_frame_transform_fn xf;  /* given to a pc the peer's offer creates */
    void *xf_ctx;
    int callee_muted;               /* that pc with its microphone at 0 */
};
static side A = { .name = "A" }, B = { .name = "B" };
static int g_auto_answer;           /* the implementation answers by itself */
static char g_frame_dir[256];

typedef struct {
    side *s;
    tacky_media_event_type type;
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
    for (size_t i = 4; i < TACKY_MEDIA_DATA_CHUNK; i++) m[i] = (uint8_t)(k * 31 + i);
}
static void flood_check(const uint8_t *m, size_t size)
{
    static uint8_t want[TACKY_MEDIA_DATA_CHUNK];
    flood_fill(want, (uint32_t)g_flood_next++);
    if (size != sizeof(want) || memcmp(m, want, size) != 0) g_flood_bad++;
}

static void route(side *s, const tacky_media_event *ev)
{
    side *o = s->peer;
    tacky_media_pc *pc = tacky_media_peer(o->b, ev->pc);
    if (ev->type == TACKY_MEDIA_EV_ICE_CANDIDATE && pc) {
        EQ(tacky_media_add_remote_candidate(pc, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid),
           TACKY_MEDIA_OK);
        return;
    }
    if (ev->type != TACKY_MEDIA_EV_LOCAL_DESCRIPTION) return;
    int offer = strcmp(ev->u.local_description.sdp_type, "offer") == 0;
    if (!pc && offer) {
        EQ(tacky_media_create_peer(o->b, ev->pc, &o->callee, &pc), TACKY_MEDIA_OK);
        if (o->xf) EQ(tacky_media_set_frame_transform(pc, o->xf, o->xf_ctx), TACKY_MEDIA_OK);
    }
    if (!pc) return;
    EQ(tacky_media_set_remote_description(pc, ev->u.local_description.sdp,
                                          ev->u.local_description.sdp_type), TACKY_MEDIA_OK);
    if (!offer) return;
    if (o->glare_label && !o->glare_on_connect)
        EQ(tacky_media_open_data_channel(pc, o->glare_label), TACKY_MEDIA_OK);
    /* Without autoAnswer the callee asks for its answer itself. */
    if (!g_auto_answer) EQ(tacky_media_set_local_description(pc, NULL, "answer"), TACKY_MEDIA_OK);
}

static void on_event(void *user, const tacky_media_event *ev)
{
    side *s = user;
    CHECK(ev->pc && tacky_media_event_type_name(ev->type));
    CHECK(ev->peer == NULL || strcmp(tacky_media_peer_id(ev->peer), ev->pc) == 0);
    CHECK(g_nrec < MAXREC);
    rec *r = &g_rec[g_nrec++];
    memset(r, 0, sizeof(*r));
    r->s = s;
    r->type = ev->type;
    r->t = now_s();
    snprintf(r->pc, sizeof(r->pc), "%s", ev->pc);
    const char *a = NULL, *text = NULL;
    switch (ev->type) {
    case TACKY_MEDIA_EV_LOCAL_DESCRIPTION:
        a = ev->u.local_description.sdp_type; text = ev->u.local_description.sdp; break;
    case TACKY_MEDIA_EV_ICE_CANDIDATE:
        a = ev->u.ice_candidate.mid; text = ev->u.ice_candidate.candidate; break;
    case TACKY_MEDIA_EV_GATHERING_STATE: r->i1 = ev->u.gathering_state.state; break;
    case TACKY_MEDIA_EV_CONNECTION_STATE: r->i1 = ev->u.connection_state.state; break;
    case TACKY_MEDIA_EV_TRACK:
        a = ev->u.track.track; text = ev->u.track.mid; r->i1 = ev->u.track.kind; break;
    case TACKY_MEDIA_EV_VIDEO_CHANNEL:
        a = ev->u.video_channel.track;
        r->i1 = ev->u.video_channel.direction;
        r->i2 = ev->u.video_channel.channel.kind;
        text = r->i2 == TACKY_MEDIA_CHANNEL_STREAM ? ev->u.video_channel.channel.name
                                                   : ev->u.video_channel.channel.id;
        break;
    case TACKY_MEDIA_EV_DEVICE_FALLBACK:
        a = ev->u.device_fallback.id; text = ev->u.device_fallback.reason; r->i1 = ev->u.device_fallback.kind;
        break;
    case TACKY_MEDIA_EV_ERROR:
        a = ev->u.error.op; text = ev->u.error.reason; r->i1 = ev->u.error.fatal; r->i2 = ev->u.error.kind;
        fprintf(stderr, "  %s %s: error op %s fatal %d: %s\n", s->name, ev->pc, a, r->i1, text);
        break;
    case TACKY_MEDIA_EV_DATA_CHANNEL:
        a = ev->u.data_channel.label; r->i1 = ev->u.data_channel.state; break;
    case TACKY_MEDIA_EV_DATA_MESSAGE:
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
    case TACKY_MEDIA_EV_DATA_LOW:
        if (strcmp(ev->pc, "flood") == 0) g_flood_outstanding = 0;
        break;
    case TACKY_MEDIA_EV_DEVICE_LOST:
        a = ev->u.device_lost.id; text = ev->u.device_lost.reason; r->i1 = ev->u.device_lost.kind; break;
    }
    if (a) snprintf(r->a, sizeof(r->a), "%s", a);
    if (text) r->text = strdup(text);

    if (s->in_callback_checks) {
        s->in_callback_checks = 0;
        EQ(tacky_media_close(s->b), TACKY_MEDIA_E_STATE);
        EQ(tacky_media_poll(s->b, 0), TACKY_MEDIA_E_STATE);
    }
    /* What a host does with the peer's tracks: hear the audio, show the video. */
    if (ev->type == TACKY_MEDIA_EV_TRACK) {
        if (ev->u.track.kind == TACKY_MEDIA_AUDIO) {
            tacky_media_audio_options m = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
            m.input_volume = 0.0f;
            EQ(tacky_media_attach_audio(ev->peer, ev->u.track.track, s->callee_muted ? &m : NULL), TACKY_MEDIA_OK);
        }
        else
            EQ(tacky_media_attach_video_receiver(ev->peer, ev->u.track.track), TACKY_MEDIA_OK);
    }
    if (ev->type == TACKY_MEDIA_EV_CONNECTION_STATE && ev->u.connection_state.state == TACKY_MEDIA_CONN_CONNECTED &&
        s->glare_label && s->glare_on_connect)
        EQ(tacky_media_open_data_channel(ev->peer, s->glare_label), TACKY_MEDIA_OK);
    if (s->route) route(s, ev);
}

/* The first record of side s (NULL: either), pc, type, from `from` on. */
static rec *find(side *s, const char *pc, tacky_media_event_type type, int from)
{
    for (int i = from; i < g_nrec; i++)
        if ((!s || g_rec[i].s == s) && g_rec[i].type == type && strcmp(g_rec[i].pc, pc) == 0)
            return &g_rec[i];
    return NULL;
}

static rec *find_last(side *s, const char *pc, tacky_media_event_type type, int from)
{
    for (int i = g_nrec - 1; i >= from; i--)
        if (g_rec[i].s == s && g_rec[i].type == type && strcmp(g_rec[i].pc, pc) == 0)
            return &g_rec[i];
    return NULL;
}

static int count(side *s, const char *pc, tacky_media_event_type type, int from)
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
        if (g_rec[i].type == TACKY_MEDIA_EV_ERROR && g_rec[i].i1 && strcmp(g_rec[i].pc, pc) == 0) n++;
    return n;
}

static int connected(side *s, const char *pc, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_CONNECTION_STATE &&
            g_rec[i].i1 == TACKY_MEDIA_CONN_CONNECTED && strcmp(g_rec[i].pc, pc) == 0)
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
        if (A.b) CHECK(tacky_media_poll(A.b, 5) >= 0);
        if (B.b) CHECK(tacky_media_poll(B.b, 5) >= 0);
        if (now_s() > end) return done ? done(from) : 0;
    }
}
static void settle(double secs) { pump(secs, NULL, 0); }
static int both_up(int from) { return connected(&A, g_pc, from) && connected(&B, g_pc, from); }

static tacky_media_backend *open_backend(side *s)
{
    tacky_media_config c;
    memset(&c, 0, sizeof(c));
    c.abi = TACKY_MEDIA_ABI_VERSION;
    c.frame_dir = g_frame_dir;
    c.on_event = on_event;
    c.user = s;
    EQ(tacky_media_open(&c, &s->b), TACKY_MEDIA_OK);
    CHECK(s->b);
    return s->b;
}

static tacky_media_peer_config local_cfg(int data, tacky_media_role role)
{
    tacky_media_peer_config c;
    memset(&c, 0, sizeof(c));
    c.data = data;
    c.role = role;
    c.bind_address = "127.0.0.1";   /* loopback only: no other interface's candidates */
    return c;
}

static size_t live_peers(tacky_media_backend *b)
{
    tacky_media_status st;
    EQ(tacky_media_status_get(b, &st, sizeof(st)), TACKY_MEDIA_OK);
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
/* Frames read off a stream's open connection within `secs`, the last
 * one's size; its end fails the check. */
static int read_on(intptr_t fd, RtcmvFrameReader *r, int want, double secs, int *w, int *h)
{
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
    return frames;
}

static int read_frames(const char *name, int want, double secs, int *w, int *h)
{
    intptr_t fd = rtcmv_stream_connect(name);
    CHECK(fd >= 0);
    RtcmvFrameReader *r = rtcmv_frame_reader_new();
    CHECK(r);
    int frames = read_on(fd, r, want, secs, w, h);
    rtcmv_frame_reader_free(r);
    close((int)fd);
    return frames;
}

/* ------------------------------------------------------------------ */
/* open                                                                 */
/* ------------------------------------------------------------------ */

static void t_open(void)
{
    EQ(tacky_media_abi_version(), TACKY_MEDIA_ABI_VERSION);
    tacky_media_config c;
    memset(&c, 0, sizeof(c));
    tacky_media_backend *b = (tacky_media_backend *)&c;
    EQ(tacky_media_open(NULL, &b), TACKY_MEDIA_E_INVALID);
    CHECK(b == NULL);
    c.abi = TACKY_MEDIA_ABI_VERSION;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_INVALID);             /* no on_event */
    c.on_event = on_event;
    c.user = &A;
    EQ(tacky_media_open(&c, NULL), TACKY_MEDIA_E_INVALID);
    c.abi = (uint32_t)(TACKY_MEDIA_ABI_MAJOR + 1) << 16;
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_VERSION);
    c.abi = TACKY_MEDIA_ABI_VERSION + 1;                             /* a later minor */
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_E_VERSION);
    c.abi = (uint32_t)TACKY_MEDIA_ABI_MAJOR << 16;                   /* 1.0: still served */
    EQ(tacky_media_open(&c, &b), TACKY_MEDIA_OK);
    EQ(tacky_media_close(b), TACKY_MEDIA_OK);
    EQ(tacky_media_close(NULL), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* caps                                                                 */
/* ------------------------------------------------------------------ */

static int has_codec(tacky_media_backend *b, tacky_media_media_kind kind, const char *name)
{
    const char *const *names;
    size_t n;
    EQ(tacky_media_codecs(b, kind, &names, &n), TACKY_MEDIA_OK);
    for (size_t i = 0; i < n; i++)
        if (strcmp(names[i], name) == 0) return 1;
    return 0;
}

static void t_caps(void)
{
    tacky_media_backend *b = A.b;
    uint32_t caps;
    EQ(tacky_media_capabilities(b, &caps), TACKY_MEDIA_OK);
    EQ(caps >> TACKY_MEDIA_CAP_COUNT, 0);
    printf("  capabilities:");
    for (int i = 0; i < TACKY_MEDIA_CAP_COUNT; i++) {
        tacky_media_cap f = (tacky_media_cap)(1u << i);
        EQ(tacky_media_capability(b, f), (caps & f) != 0);
        if (caps & f) printf(" %s", tacky_media_capability_name(f));
    }
    printf("\n");
    /* What this suite needs of an implementation, all of it in the header. */
    uint32_t need = TACKY_MEDIA_CAP_TRICKLE_ICE | TACKY_MEDIA_CAP_DATA_CHANNEL | TACKY_MEDIA_CAP_AUDIO_CALLS |
                    TACKY_MEDIA_CAP_VIDEO_CALLS | TACKY_MEDIA_CAP_VIDEO_CHANNEL;
    EQ(caps & need, need);
    if (caps & TACKY_MEDIA_CAP_PREVIEW) CHECK(caps & TACKY_MEDIA_CAP_SHARED_CAPTURE);
    else EQ(tacky_media_open_preview(b, "self", "test", NULL), TACKY_MEDIA_E_UNSUPPORTED);
    g_auto_answer = (caps & TACKY_MEDIA_CAP_AUTO_ANSWER) != 0;

    tacky_media_status st;
    EQ(tacky_media_status_get(b, &st, sizeof(st)), TACKY_MEDIA_OK);
    CHECK(st.abi == TACKY_MEDIA_ABI_VERSION && st.name && *st.name && st.capabilities == caps &&
          st.peers == 0 && st.event_thread == 0 && strcmp(st.frame_dir, g_frame_dir) == 0);
    printf("  backend: %s\n", st.name);

    /* Each payload type sent is a codec decoded; opus and VP8 are both's. */
    CHECK(has_codec(b, TACKY_MEDIA_AUDIO, "opus") && has_codec(b, TACKY_MEDIA_VIDEO, "vp8"));
    for (tacky_media_media_kind k = TACKY_MEDIA_AUDIO; k <= TACKY_MEDIA_VIDEO; k++) {
        tacky_media_payload_type *pt;
        size_t n;
        int opus = 0, vp8 = 0;
        EQ(tacky_media_payload_types(b, k, &pt, &n), TACKY_MEDIA_OK);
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
        CHECK(k == TACKY_MEDIA_AUDIO ? opus : vp8);
        tacky_media_free(pt);
    }
}

/* ------------------------------------------------------------------ */
/* handles                                                              */
/* ------------------------------------------------------------------ */

static void t_handles(void)
{
    tacky_media_backend *b = A.b;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *p = NULL, *again = NULL;
    tacky_media_stats s;
    EQ(tacky_media_create_peer(b, "p", &c, &p), TACKY_MEDIA_OK);
    CHECK(p && tacky_media_peer(b, "p") == p && strcmp(tacky_media_peer_id(p), "p") == 0);
    EQ(tacky_media_create_peer(b, "p", &c, &again), TACKY_MEDIA_E_EXISTS);
    CHECK(tacky_media_peer(B.b, "p") == NULL);        /* ids are per backend */
    CHECK(tacky_media_peer(b, "nosuch") == NULL && tacky_media_peer_id(NULL) == NULL);
    EQ(tacky_media_create_peer(b, NULL, &c, &again), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_track(NULL, "t", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_INVALID);
    EQ(live_peers(b), 1);

    EQ(tacky_media_close_peer(p), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(p), TACKY_MEDIA_OK);     /* again: a no-op */
    CHECK(tacky_media_peer(b, "p") == NULL);
    EQ(live_peers(b), 0);
    EQ(tacky_media_add_track(p, "t", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_set_local_description(p, NULL, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_open_data_channel(p, NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_attach_audio(p, "t", NULL), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_pc_stats(p, &s, sizeof(s)), TACKY_MEDIA_E_CLOSED);

    EQ(tacky_media_create_peer(b, "p", &c, &again), TACKY_MEDIA_OK);   /* the id is free */
    CHECK(tacky_media_peer(b, "p") == again);
    EQ(tacky_media_pc_stats(again, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.tracks == 0 && !s.data_open);
    EQ(tacky_media_close_peer(again), TACKY_MEDIA_OK);

    c = local_cfg(1, TACKY_MEDIA_ROLE_ANSWERER);       /* the channel is the initiator's */
    EQ(tacky_media_create_peer(b, "ans", &c, &p), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(p, NULL), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_close_peer(p), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* preview                                                              */
/* ------------------------------------------------------------------ */

static int g_previews_want;
static int previews(int from)
{
    return count(&A, "p", TACKY_MEDIA_EV_VIDEO_CHANNEL, from) + count(&A, "q", TACKY_MEDIA_EV_VIDEO_CHANNEL, from)
           >= g_previews_want;
}

static void t_preview(void)
{
    int from = g_nrec;
    /* Both share one camera (sharedCapture); a backend with a preview of
     * its own (webrtc) also shows it on one stream, libtackymedia on one
     * per sender. */
    int shared = tacky_media_capability(A.b, TACKY_MEDIA_CAP_PREVIEW) == 1;
    CHECK(tacky_media_capability(A.b, TACKY_MEDIA_CAP_SHARED_CAPTURE) == 1);
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *p, *q;
    EQ(tacky_media_create_peer(A.b, "p", &c, &p), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(p, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(p, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(p, "cam", "test"), TACKY_MEDIA_OK);   /* one per pc: a no-op */
    EQ(tacky_media_create_peer(A.b, "q", &c, &q), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(q, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(q, "cam", "test"), TACKY_MEDIA_OK);
    g_previews_want = 2;
    CHECK(pump(10.0, previews, from));
    settle(0.3);
    EQ(count(&A, "p", TACKY_MEDIA_EV_VIDEO_CHANNEL, from), 1);
    EQ(count(&A, "q", TACKY_MEDIA_EV_VIDEO_CHANNEL, from), 1);
    rec *pv = find(&A, "p", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    rec *qv = find(&A, "q", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    CHECK(pv->i1 == TACKY_MEDIA_VIDEO_PREVIEW && pv->i2 == TACKY_MEDIA_CHANNEL_STREAM && strcmp(pv->a, "cam") == 0);
    CHECK(qv->i1 == TACKY_MEDIA_VIDEO_PREVIEW && qv->i2 == TACKY_MEDIA_CHANNEL_STREAM);
    /* preview: one stream for every sender; else one each. */
    EQ(strcmp(pv->text, qv->text) == 0, shared);
    printf("  preview: p %s, q %s\n", pv->text, qv->text);

    /* Closing one sender leaves the other's stream alive. */
    EQ(tacky_media_close_peer(p), TACKY_MEDIA_OK);
    int w = 0, h = 0;
    int frames = read_frames(qv->text, 3, 10.0, &w, &h);
    printf("  preview: %d frames %dx%d after p closed\n", frames, w, h);
    CHECK(frames >= 3 && w > 0 && h > 0);
    EQ(tacky_media_close_peer(q), TACKY_MEDIA_OK);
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
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *pc = NULL;
    int refused = 0;
    for (size_t i = 0; i <= n; i++) {
        c.ice_servers = i < n ? &urls[i] : urls;
        c.ice_server_count = i < n ? 1 : n;
        int rc = tacky_media_create_peer(A.b, "ice", &c, &pc);
        if (rc != TACKY_MEDIA_OK) {
            printf("  ice: %s refused: %s\n", i < n ? urls[i] : "all of them", tacky_media_strerror(rc));
            refused++;
        } else {
            EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
        }
    }
    EQ(refused, 0);
    const char *bad[] = { "foo://bar" };
    c.ice_servers = bad;
    c.ice_server_count = 1;
    EQ(tacky_media_create_peer(A.b, "ice", &c, &pc), TACKY_MEDIA_E_FAILURE);
    CHECK(tacky_media_peer(A.b, "ice") == NULL);
}

/* relay_only: only a TURN server's relayed candidates, so with none (a STUN
 * server alone, which relay never asks) nothing is gathered and the offer
 * names no address. libwebrtc says nothing of a gathering that has nothing
 * to gather, so the wait is for the offer, then a few seconds of quiet. */
static int described(int from)
{
    return find(&A, g_pc, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL;
}

static void t_relay(void)
{
    static const char *const stun[] = { "stun:127.0.0.1:3478" };
    int from = g_nrec;
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    c.ice_servers = stun;
    c.ice_server_count = 1;
    c.relay_only = 1;
    tacky_media_pc *pc;
    EQ(tacky_media_create_peer(A.b, "relay", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_open_data_channel(pc, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, "offer"), TACKY_MEDIA_OK);
    g_pc = "relay";
    CHECK(pump(15.0, described, from));
    settle(3.0);
    EQ(count(&A, "relay", TACKY_MEDIA_EV_ICE_CANDIDATE, from), 0);
    rec *ld = find_last(&A, "relay", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(ld && ld->text);
    CHECK(strstr(ld->text, "a=candidate:") == NULL);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
}

/* ABI 1.9: a certificate made before the pc, and the pc made with it
 * offers exactly its fingerprint (a call binds that fingerprint in its
 * signalling before the pc exists); another pc's own is another one, and
 * one that does not parse fails create_peer. */
static void t_certificate(void)
{
    uint32_t caps = 0;
    EQ(tacky_media_capabilities(A.b, &caps), TACKY_MEDIA_OK);
    CHECK(caps & TACKY_MEDIA_CAP_CERTIFICATE);
    char *pem = NULL, *fp = NULL;
    EQ(tacky_media_generate_certificate(A.b, &pem, &fp), TACKY_MEDIA_OK);
    CHECK(pem && fp && strstr(pem, "BEGIN CERTIFICATE") && strstr(pem, "PRIVATE KEY") && strlen(fp) == 95);
    char want[160];
    snprintf(want, sizeof(want), "a=fingerprint:sha-256 %s", fp);
    int from = g_nrec;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    c.certificate = pem;
    tacky_media_pc *pc, *other;
    EQ(tacky_media_create_peer(A.b, "cert", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, "offer"), TACKY_MEDIA_OK);
    g_pc = "cert";
    CHECK(pump(15.0, described, from));
    rec *ld = find_last(&A, "cert", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(ld && ld->text);
    printf("  certificate: %s, in the offer: %d\n", fp, strcasestr(ld->text, want) != NULL);
    CHECK(strcasestr(ld->text, want) != NULL);
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    tacky_media_peer_config d = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    int f2 = g_nrec;
    EQ(tacky_media_create_peer(A.b, "cert2", &d, &other), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(other, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(other, NULL, "offer"), TACKY_MEDIA_OK);
    g_pc = "cert2";
    CHECK(pump(15.0, described, f2));
    ld = find_last(&A, "cert2", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, f2);
    CHECK(ld && ld->text && strcasestr(ld->text, want) == NULL);
    EQ(tacky_media_close_peer(other), TACKY_MEDIA_OK);
    c.certificate = "-----BEGIN CERTIFICATE-----\nnot one\n-----END CERTIFICATE-----\n-----BEGIN PRIVATE KEY-----\nno\n-----END PRIVATE KEY-----\n";
    CHECK(tacky_media_create_peer(A.b, "cert3", &c, &other) != TACKY_MEDIA_OK);
    memset(pem, 0, strlen(pem));
    tacky_media_free(pem);
    tacky_media_free(fp);
}

/* ------------------------------------------------------------------ */
/* call                                                                 */
/* ------------------------------------------------------------------ */

/* A counter a backend does not keep is -1; one it keeps has counted. */
#define COUNTED(v) ((v) == -1 || (v) > 0)
/* An audio level: not measured (-1), or 0 to 1. */
#define LEVEL(v) ((v) == -1 || ((v) >= 0 && (v) <= 1))
/* ABI 1.7's fields: -1 (not kept) or a value that can be one. */
#define MEASURE_ABI17(s) (((s)->rtp_packets_lost >= -1) && ((s)->rtp_remote_packets_lost >= -1) && \
                          ((s)->jitter_ms == -1 || (s)->jitter_ms >= 0) && ((s)->rtt_ms == -1 || (s)->rtt_ms >= 0) && \
                          ((s)->video_frames_sent >= -1) && ((s)->video_frames_received >= -1) && \
                          (s)->video_width_received >= 0 && (s)->video_height_received >= 0 && \
                          (s)->video_fps_received >= 0)

/* The header's promise for an audio side: it runs, or no device could
 * serve it and the host was told (error op attachAudio kind <k> fatal 0). */
static int audio_side_ok(side *sd, const char *pc, tacky_media_device_kind kind, int running, int from)
{
    if (running) return 1;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s == sd && r->type == TACKY_MEDIA_EV_ERROR && strcmp(r->pc, pc) == 0 &&
            strcmp(r->a, "attachAudio") == 0 && r->i2 == (int)kind && r->i1 == 0)
            return 1;
    }
    printf("  %s %s: the %s side does not run, and no attachAudio error said so\n", sd->name, pc,
           tacky_media_device_kind_name(kind));
    return 0;
}

static void print_stats(const char *who, const tacky_media_stats *s)
{
    printf("  stats %s: %s <-> %s, tracks %zu, audio capture %d playback %d, video sender %d receiver %d, "
           "rtp sent %lld received %lld, audio level sent %.3f received %.3f\n", who, s->local_address,
           s->remote_address, s->tracks, s->audio_capture, s->audio_playback, s->video_sender,
           s->video_receiver, (long long)s->rtp_packets_sent, (long long)s->rtp_packets_received,
           s->audio_level_sent, s->audio_level_received);
}

static void t_call(void)
{
    int from = g_nrec;
    g_pc = "call";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "call", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_E_EXISTS);
    /* Our media before the answer, as a caller does. */
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);   /* the role: an offer */
    CHECK(pump(20.0, both_up, from));
    tacky_media_pc *bp = tacky_media_peer(B.b, "call");
    CHECK(bp);
    printf("  call: connected both ways\n");

    rec *offer = find(&A, "call", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && strcmp(offer->a, "offer") == 0);
    CHECK(strstr(offer->text, "m=audio ") && strstr(offer->text, "m=video "));
    rec *answer = find(&B, "call", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(answer && strcmp(answer->a, "answer") == 0);
    EQ(count(&B, "call", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from), 1);
    CHECK(find(&A, "call", TACKY_MEDIA_EV_ICE_CANDIDATE, from) && find(&B, "call", TACKY_MEDIA_EV_ICE_CANDIDATE, from));

    /* B heard A's two tracks, one of each kind. */
    char b_video[64] = "";
    int b_audio = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != TACKY_MEDIA_EV_TRACK) continue;
        CHECK(*r->a && r->text && *r->text);
        if (r->i1 == TACKY_MEDIA_AUDIO) b_audio++;
        else { CHECK(!*b_video); snprintf(b_video, sizeof(b_video), "%s", r->a); }
    }
    CHECK(b_audio == 1 && *b_video);

    /* Video A -> B: A's preview, B's incoming stream, frames on it. */
    rec *pv = find(&A, "call", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    CHECK(pv && pv->i1 == TACKY_MEDIA_VIDEO_PREVIEW && pv->i2 == TACKY_MEDIA_CHANNEL_STREAM && strcmp(pv->a, "cam") == 0);
    rec *in = NULL;
    for (int i = from; i < g_nrec && !in; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "call") == 0)
            in = &g_rec[i];
    CHECK(in && in->i1 == TACKY_MEDIA_VIDEO_INCOMING && in->i2 == TACKY_MEDIA_CHANNEL_STREAM &&
          strcmp(in->a, b_video) == 0);
    CHECK(strncmp(in->text, g_frame_dir, strlen(g_frame_dir)) == 0);   /* in the frame directory */
    int w = 0, h = 0;
    int frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  video: %d frames %dx%d read off B's stream\n", frames, w, h);
    CHECK(frames >= 10 && w > 0 && h > 0);
    /* Another backend opening on the same frame directory sweeps it: the
     * stream's reader keeps its picture (the sweep's probe is no reader). */
    intptr_t fd = rtcmv_stream_connect(in->text);
    CHECK(fd >= 0);
    RtcmvFrameReader *rr = rtcmv_frame_reader_new();
    CHECK(rr && read_on(fd, rr, 2, 10.0, &w, &h) >= 2);
    side C = { .name = "C" };
    open_backend(&C);
    EQ(tacky_media_close(C.b), TACKY_MEDIA_OK);
    CHECK(read_on(fd, rr, 5, 10.0, &w, &h) >= 5);
    rtcmv_frame_reader_free(rr);
    close((int)fd);
    printf("  video: the reader kept its stream through another backend's sweep\n");

    settle(1.5);   /* audio both ways for a while */
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(a, &s, sizeof(s)), TACKY_MEDIA_OK);
    print_stats("A", &s);
    CHECK(s.connection_state == TACKY_MEDIA_CONN_CONNECTED && s.signaling_state == TACKY_MEDIA_SIGNALING_STABLE);
    CHECK(*s.local_candidate && *s.remote_candidate && *s.local_address && *s.remote_address);
    CHECK(s.tracks >= 2 && s.video_sender && !s.data_open);
    CHECK(audio_side_ok(&A, "call", TACKY_MEDIA_DEVICE_CAPTURE, s.audio_capture, from));
    CHECK(audio_side_ok(&A, "call", TACKY_MEDIA_DEVICE_PLAYBACK, s.audio_playback, from));
    CHECK(COUNTED(s.rtp_packets_sent) && COUNTED(s.rtp_packets_received));
    CHECK(LEVEL(s.audio_level_sent) && LEVEL(s.audio_level_received));
    /* Counted RTP means a measuring backend (libwebrtc): audio flows both
     * ways, so the peer's level is known. */
    if (s.rtp_packets_received > 0) CHECK(s.audio_level_received >= 0);
    CHECK(MEASURE_ABI17(&s));
    /* A measuring backend has the round trip from the pair's STUN checks
     * and RTCP's word on loss and jitter by now; one that counts nothing
     * keeps none of them. */
    if (s.rtp_packets_received > 0) CHECK(s.rtt_ms >= 0 && s.jitter_ms >= 0 && s.rtp_packets_lost >= 0);
    else CHECK(s.rtt_ms == -1 && s.jitter_ms == -1 && s.rtp_packets_lost == -1);
    EQ(tacky_media_pc_stats(bp, &s, sizeof(s)), TACKY_MEDIA_OK);
    print_stats("B", &s);
    CHECK(s.connection_state == TACKY_MEDIA_CONN_CONNECTED && s.tracks >= 2 && s.video_receiver);
    CHECK(audio_side_ok(&B, "call", TACKY_MEDIA_DEVICE_CAPTURE, s.audio_capture, from));
    CHECK(audio_side_ok(&B, "call", TACKY_MEDIA_DEVICE_PLAYBACK, s.audio_playback, from));
    CHECK(COUNTED(s.rtp_packets_sent) && COUNTED(s.rtp_packets_received));
    CHECK(LEVEL(s.audio_level_sent) && LEVEL(s.audio_level_received));
    if (s.rtp_packets_received > 0) CHECK(s.audio_level_received >= 0);
    CHECK(MEASURE_ABI17(&s));
    /* B receives A's camera: a measuring backend has decoded frames of it. */
    if (s.rtp_packets_received > 0)
        CHECK(s.video_frames_received > 0 && s.video_width_received > 0 && s.video_height_received > 0);
    EQ(fatal_errors("call", from), 0);
    EQ(live_peers(A.b), 1);
    EQ(live_peers(B.b), 1);

    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* transform                                                            */
/* ------------------------------------------------------------------ */

/* A toy frame cipher, as a frame-encryption library would plug in: the
 * header bytes LiveKit's frame E2EE leaves in clear stay (10 of a VP8 key
 * frame, 3 of a delta, 1 of Opus), the rest XORed, and a four-byte trailer
 * appended on the way out, checked and stripped on the way in. It counts
 * what it sees per direction and kind. */
typedef struct {
    atomic_int frames[2][3];        /* [direction][kind] */
    atomic_int keyframes[2];        /* video key frames seen, per direction */
    atomic_int bad;                 /* a frame not as the header promises */
    atomic_int foreign;             /* a received frame without our trailer */
    atomic_int on;                  /* calls are allowed (0: one is a bug) */
    atomic_int late;                /* calls while not allowed */
    atomic_int loud;                /* the longest Opus frame sent */
    pthread_mutex_t mu;
    char send_tracks[128], recv_tracks[128];   /* names seen, space-separated */
} toy_xform;

static void toy_name(toy_xform *x, char *list, size_t cap, const char *track)
{
    char want[72];
    snprintf(want, sizeof(want), " %s ", track);
    pthread_mutex_lock(&x->mu);
    if (!strstr(list, want) && strlen(list) + strlen(track) + 3 < cap) {
        if (!*list) strcat(list, " ");
        strcat(list, track);
        strcat(list, " ");
    }
    pthread_mutex_unlock(&x->mu);
}

static int toy_transform(void *ctx, int direction, const char *track, tacky_media_frame *f)
{
    toy_xform *x = ctx;
    if (!atomic_load(&x->on)) atomic_fetch_add(&x->late, 1);
    if (f->abi != TACKY_MEDIA_FRAME_ABI || (direction != TACKY_MEDIA_FRAME_SEND && direction != TACKY_MEDIA_FRAME_RECV) ||
        !track || !*track || (f->kind != TACKY_MEDIA_AUDIO && f->kind != TACKY_MEDIA_VIDEO) || !f->in ||
        !f->out || f->out_cap < f->in_len + TACKY_MEDIA_FRAME_SLACK || f->out_len != 0 ||
        f->codec != (f->kind == TACKY_MEDIA_AUDIO ? TACKY_MEDIA_CODEC_OPUS : TACKY_MEDIA_CODEC_VP8) ||
        (f->kind == TACKY_MEDIA_AUDIO && f->keyframe) || f->ssrc == 0) {
        atomic_fetch_add(&x->bad, 1);
        return 1;
    }
    atomic_fetch_add(&x->frames[direction][f->kind], 1);
    if (direction == TACKY_MEDIA_FRAME_SEND && f->kind == TACKY_MEDIA_AUDIO && (int)f->in_len > atomic_load(&x->loud))
        atomic_store(&x->loud, (int)f->in_len);
    if (f->keyframe) atomic_fetch_add(&x->keyframes[direction], 1);
    if (direction == TACKY_MEDIA_FRAME_SEND) toy_name(x, x->send_tracks, sizeof(x->send_tracks), track);
    else toy_name(x, x->recv_tracks, sizeof(x->recv_tracks), track);
    size_t clear = f->kind == TACKY_MEDIA_AUDIO ? 1 : f->keyframe ? 10 : 3;
    size_t body = f->in_len;
    if (direction == TACKY_MEDIA_FRAME_RECV) {
        if (f->in_len < 4 || memcmp(f->in + f->in_len - 4, "TKY!", 4) != 0) {
            atomic_fetch_add(&x->foreign, 1);
            return -1;   /* not ours: dropped, as a cipher drops what it cannot open */
        }
        body -= 4;
    }
    if (clear > body) clear = body;
    memcpy(f->out, f->in, clear);
    for (size_t i = clear; i < body; i++) f->out[i] = f->in[i] ^ 0x5a;
    f->out_len = body;
    if (direction == TACKY_MEDIA_FRAME_SEND) {
        memcpy(f->out + body, "TKY!", 4);
        f->out_len += 4;
    }
    return 0;
}

static void toy_init(toy_xform *x)
{
    memset(x, 0, sizeof(*x));
    pthread_mutex_init(&x->mu, NULL);
    atomic_store(&x->on, 1);
}

static int toy_total(toy_xform *x)
{
    int n = 0;
    for (int d = 0; d < 2; d++)
        for (int k = 1; k < 3; k++) n += atomic_load(&x->frames[d][k]);
    return n;
}

static int g_xf_want;
static toy_xform g_xa, g_xb;
static int xf_flowing(int from)
{
    (void)from;
    return atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_VIDEO]) >= g_xf_want &&
           atomic_load(&g_xb.frames[TACKY_MEDIA_FRAME_RECV][TACKY_MEDIA_VIDEO]) >= g_xf_want &&
           atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_AUDIO]) >= g_xf_want &&
           atomic_load(&g_xb.frames[TACKY_MEDIA_FRAME_RECV][TACKY_MEDIA_AUDIO]) >= g_xf_want &&
           atomic_load(&g_xb.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_AUDIO]) >= g_xf_want &&
           atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_RECV][TACKY_MEDIA_AUDIO]) >= g_xf_want;
}

/* A call with a frame transform on both pcs (ABI 1.6): every encoded frame
 * goes through it both ways, B decodes A's video only because B's transform
 * undoes A's, the tracks are named as the caller and the track events name
 * them, and once cleared (and once the pc is closed) it is never called
 * again. A backend without the capability refuses it. */
static void t_transform(void)
{
    int from = g_nrec;
    g_pc = "xf";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "xf", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_set_frame_transform(NULL, toy_transform, &g_xa), TACKY_MEDIA_E_INVALID);
    if (tacky_media_capability(A.b, TACKY_MEDIA_CAP_FRAME_TRANSFORM) != 1) {
        EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_E_UNSUPPORTED);
        EQ(tacky_media_set_frame_transform(a, NULL, NULL), TACKY_MEDIA_E_UNSUPPORTED);
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
        printf("  transform: not this backend's (unsupported)\n");
        return;
    }
    toy_init(&g_xa);
    toy_init(&g_xb);
    /* Set before the tracks: the ones added later get it too. */
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    B.xf = toy_transform;
    B.xf_ctx = &g_xb;
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    tacky_media_pc *bp = tacky_media_peer(B.b, "xf");
    CHECK(bp);
    rec *in = NULL;
    for (int i = from; i < g_nrec && !in; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "xf") == 0)
            in = &g_rec[i];
    CHECK(in && in->i1 == TACKY_MEDIA_VIDEO_INCOMING);
    int w = 0, h = 0;
    int frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  transform: %d frames %dx%d decoded on B through both transforms\n", frames, w, h);
    CHECK(frames >= 10 && w > 0 && h > 0);
    g_xf_want = 20;
    CHECK(pump(10.0, xf_flowing, from));
    printf("  transform: A sent %d audio %d video (%d key), received %d audio; "
           "B received %d audio %d video (%d key), sent %d audio\n",
           atomic_load(&g_xa.frames[0][TACKY_MEDIA_AUDIO]), atomic_load(&g_xa.frames[0][TACKY_MEDIA_VIDEO]),
           atomic_load(&g_xa.keyframes[0]), atomic_load(&g_xa.frames[1][TACKY_MEDIA_AUDIO]),
           atomic_load(&g_xb.frames[1][TACKY_MEDIA_AUDIO]), atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]),
           atomic_load(&g_xb.keyframes[1]), atomic_load(&g_xb.frames[0][TACKY_MEDIA_AUDIO]));
    CHECK(atomic_load(&g_xa.keyframes[0]) >= 1 && atomic_load(&g_xb.keyframes[1]) >= 1);
    EQ(atomic_load(&g_xa.bad) + atomic_load(&g_xb.bad), 0);
    EQ(atomic_load(&g_xa.foreign) + atomic_load(&g_xb.foreign), 0);
    /* A names its tracks as it added them; B the peer's as its track events did. */
    printf("  transform: A sends on [%s], B receives on [%s]\n", g_xa.send_tracks, g_xb.recv_tracks);
    CHECK(strcmp(g_xa.send_tracks, " mic cam ") == 0 || strcmp(g_xa.send_tracks, " cam mic ") == 0);
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != TACKY_MEDIA_EV_TRACK || strcmp(r->pc, "xf") != 0) continue;
        char want[72];
        snprintf(want, sizeof(want), " %s ", r->a);
        CHECK(strstr(g_xb.recv_tracks, want));
    }

    /* Cleared on B: B's transform is not called again while A's still is.
     * Cleared on A too: plain frames, B's video decodes again. */
    EQ(tacky_media_set_frame_transform(bp, NULL, NULL), TACKY_MEDIA_OK);
    atomic_store(&g_xb.on, 0);
    int xb = toy_total(&g_xb), xa = toy_total(&g_xa);
    settle(1.0);
    EQ(toy_total(&g_xb), xb);
    EQ(atomic_load(&g_xb.late), 0);
    CHECK(toy_total(&g_xa) > xa);
    EQ(tacky_media_set_frame_transform(a, NULL, NULL), TACKY_MEDIA_OK);
    atomic_store(&g_xa.on, 0);
    xa = toy_total(&g_xa);
    frames = read_frames(in->text, 10, 15.0, &w, &h);
    printf("  transform: cleared on both, %d frames decoded on B\n", frames);
    CHECK(frames >= 10);
    EQ(toy_total(&g_xa), xa);
    EQ(atomic_load(&g_xa.late), 0);

    /* Set again, then the pc closed: no call after close_peer returns. */
    atomic_store(&g_xa.on, 1);
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
    g_xf_want = 0;
    xa = atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_VIDEO]);
    double end = now_s() + 5.0;
    while (atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_VIDEO]) < xa + 5 && now_s() < end) settle(0.05);
    CHECK(atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_VIDEO]) >= xa + 5);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    atomic_store(&g_xa.on, 0);
    settle(0.5);
    EQ(atomic_load(&g_xa.late), 0);
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_E_CLOSED);
    EQ(fatal_errors("xf", from), 0);
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    A.route = B.route = 0;
    B.xf = NULL;
    B.xf_ctx = NULL;
}

/* ------------------------------------------------------------------ */
/* multi                                                                */
/* ------------------------------------------------------------------ */

#ifdef TEST_WEBRTC_HOOKS
static int g_multi_video;   /* incoming videoChannels B must have */
static int multi_streams(int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "multi") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO_INCOMING)
            n++;
    return n >= g_multi_video;
}
static int multi_answered(int from)
{
    return find(&B, "multi", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL;
}
static int b_tracks(tacky_media_media_kind kind, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[i].pc, "multi") == 0 &&
            g_rec[i].i1 == (int)kind)
            n++;
    return n;
}
/* The SDP's lines with this attribute (a=sendonly, ...), counted. */
static int sdp_count(const char *sdp, const char *line)
{
    int n = 0;
    size_t len = strlen(line);
    for (const char *p = strstr(sdp, line); p; p = strstr(p + len, line))
        if ((p == sdp || p[-1] == '\n') && (p[len] == '\r' || p[len] == '\n')) n++;
    return n;
}
#endif

/* What an SFU's subscriber pc is (ABI 1.6): the peer's offer carries several
 * lines it only sends on, one audio and two video, all through one pc. B
 * answers each recvonly without sending or complaining (recvonlyOffer),
 * names each a track (multiReceive), gets a stream per video track with its
 * own mid, and frames on both; A's sendonly lines bring A nothing back
 * (sendonly). Then the call grows by another audio and another video line
 * while it is up (audio renegotiated as video is), and B gets those too. */
static void t_multi(void)
{
#ifndef TEST_WEBRTC_HOOKS
    printf("  multi: needs the webrtc test hooks (a second video line)\n");
#else
    uint32_t need = TACKY_MEDIA_CAP_MULTI_RECEIVE | TACKY_MEDIA_CAP_RECVONLY_OFFER | TACKY_MEDIA_CAP_SENDONLY;
    uint32_t caps = 0;
    EQ(tacky_media_capabilities(A.b, &caps), TACKY_MEDIA_OK);
    EQ(caps & need, need);
    int from = g_nrec;
    g_pc = "multi";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "multi", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_test_add_video(a, "cam2", TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_test_add_video(a, "cam2", TACKY_MEDIA_SENDONLY), TACKY_MEDIA_E_EXISTS);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    g_multi_video = 2;
    CHECK(pump(10.0, multi_streams, from));
    tacky_media_pc *bp = tacky_media_peer(B.b, "multi");
    CHECK(bp);
    rec *offer = find(&A, "multi", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    rec *answer = find(&B, "multi", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && answer && strcmp(answer->a, "answer") == 0);
    EQ(sdp_count(offer->text, "a=sendonly"), 3);
    EQ(sdp_count(answer->text, "a=recvonly"), 3);
    EQ(b_tracks(TACKY_MEDIA_AUDIO, from), 1);
    EQ(b_tracks(TACKY_MEDIA_VIDEO, from), 2);
    EQ(count(&A, "multi", TACKY_MEDIA_EV_TRACK, from), 0);

    /* Each video track its stream, its mid, its frames. */
    char names[2][256], mids[2][64];
    int k = 0;
    for (int i = from; i < g_nrec && k < 2; i++) {
        rec *r = &g_rec[i];
        if (r->s != &B || r->type != TACKY_MEDIA_EV_VIDEO_CHANNEL || strcmp(r->pc, "multi") != 0 ||
            r->i1 != TACKY_MEDIA_VIDEO_INCOMING)
            continue;
        snprintf(names[k], sizeof(names[k]), "%s", r->text);
        mids[k][0] = 0;
        for (int j = from; j < g_nrec; j++)
            if (g_rec[j].s == &B && g_rec[j].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[j].pc, "multi") == 0 &&
                strcmp(g_rec[j].a, r->a) == 0)
                snprintf(mids[k], sizeof(mids[k]), "%s", g_rec[j].text);
        k++;
    }
    EQ(k, 2);
    CHECK(strcmp(names[0], names[1]) != 0 && *mids[0] && *mids[1] && strcmp(mids[0], mids[1]) != 0);
    for (k = 0; k < 2; k++) {
        int w = 0, h = 0;
        int frames = read_frames(names[k], 5, 15.0, &w, &h);
        printf("  multi: video mid %s: %d frames %dx%d\n", mids[k], frames, w, h);
        CHECK(frames >= 5 && w > 0);
    }
    /* Attached twice is one stream. */
    int vc = count(&B, "multi", TACKY_MEDIA_EV_VIDEO_CHANNEL, from);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[i].pc, "multi") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO)
            EQ(tacky_media_attach_video_receiver(bp, g_rec[i].a), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(count(&B, "multi", TACKY_MEDIA_EV_VIDEO_CHANNEL, from), vc);
    uint64_t pv = 0, inc = 0;
    EQ(tacky_media_test_streams(bp, &pv, &inc), TACKY_MEDIA_OK);
    CHECK(inc >= 10);
    for (int i = from; i < g_nrec; i++)
        CHECK(!(g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "multi") == 0));

    /* While up: one more audio and one more video line, one new offer. */
    int r0 = g_nrec;
    EQ(tacky_media_add_track(a, "mic2", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_test_add_video(a, "cam3", TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, multi_answered, r0));
    g_multi_video = 1;
    CHECK(pump(10.0, multi_streams, r0));
    rec *reoffer = find(&A, "multi", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r0);
    CHECK(reoffer && strcmp(reoffer->a, "offer") == 0 && sdp_count(reoffer->text, "a=sendonly") == 5);
    EQ(b_tracks(TACKY_MEDIA_AUDIO, r0), 1);
    EQ(b_tracks(TACKY_MEDIA_VIDEO, r0), 1);
    tacky_media_stats st;
    EQ(tacky_media_pc_stats(bp, &st, sizeof(st)), TACKY_MEDIA_OK);
    print_stats("B", &st);
    CHECK(st.connection_state == TACKY_MEDIA_CONN_CONNECTED && st.video_receiver && st.tracks >= 5);
    EQ(fatal_errors("multi", from), 0);
    for (int i = from; i < g_nrec; i++)
        CHECK(!(g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "multi") == 0));
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
#endif
}

/* ------------------------------------------------------------------ */
/* codecs                                                               */
/* ------------------------------------------------------------------ */

/* The payload type an m= line of `kind` lists first, by its rtpmap name. */
static void first_codec(const char *sdp, const char *kind, char *name, size_t cap)
{
    char mline[16];
    snprintf(mline, sizeof(mline), "m=%s ", kind);
    const char *m = strstr(sdp, mline);
    CHECK(m);
    int pt = -1;
    CHECK(sscanf(m, "m=%*s %*d %*s %d", &pt) == 1);
    char want[32];
    snprintf(want, sizeof(want), "a=rtpmap:%d ", pt);
    const char *r = strstr(m, want);
    CHECK(r);
    snprintf(name, cap, "%s", r + strlen(want));
    name[strcspn(name, "/\r\n")] = 0;
}

static int codecs2_offered(int from) { return find(&A, "codecs2", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL; }

/* tacky_media_set_codec_preference (ABI 1.6): VP9 named first leads the
 * offer's video line, opus stays the audio's, and a call made so decodes;
 * none named is the backend's own order again. One codec per kind is a
 * refusal. */
static void t_codecs(void)
{
    int from = g_nrec;
    g_pc = "codecs";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    static const char *const vp9[] = { "vp9" }, *const bogus[] = { "nonesuch", "VP9" };
    EQ(tacky_media_create_peer(A.b, "codecs", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_set_codec_preference(NULL, TACKY_MEDIA_VIDEO, vp9, 1), TACKY_MEDIA_E_INVALID);
    if (!has_codec(A.b, TACKY_MEDIA_VIDEO, "vp9")) {
        EQ(tacky_media_set_codec_preference(a, TACKY_MEDIA_VIDEO, vp9, 1), TACKY_MEDIA_E_UNSUPPORTED);
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
        printf("  codecs: one codec per kind here (unsupported)\n");
        return;
    }
    EQ(tacky_media_set_codec_preference(a, (tacky_media_media_kind)7, vp9, 1), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_codec_preference(a, TACKY_MEDIA_VIDEO, NULL, 1), TACKY_MEDIA_E_INVALID);
    /* An unknown name is skipped, a known one's case does not matter. */
    EQ(tacky_media_set_codec_preference(a, TACKY_MEDIA_VIDEO, bogus, 2), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    rec *offer = find(&A, "codecs", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    rec *answer = find(&B, "codecs", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && answer);
    char v[32], au[32], av[32];
    first_codec(offer->text, "video", v, sizeof(v));
    first_codec(offer->text, "audio", au, sizeof(au));
    first_codec(answer->text, "video", av, sizeof(av));
    printf("  codecs: offer leads with %s and %s, the answer with %s\n", v, au, av);
    CHECK(strcmp(v, "VP9") == 0 && strcmp(au, "opus") == 0 && strcmp(av, "VP9") == 0);
    rec *in = NULL;
    for (int i = from; i < g_nrec && !in; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "codecs") == 0)
            in = &g_rec[i];
    CHECK(in);
    int w = 0, h = 0;
    CHECK(read_frames(in->text, 5, 15.0, &w, &h) >= 5);
    /* The default again, on a pc not negotiated yet (a negotiated line
     * keeps the order it was negotiated with, as JSEP has it). */
    int r0 = g_nrec;
    tacky_media_pc *a2;
    EQ(tacky_media_create_peer(A.b, "codecs2", &c, &a2), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a2, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_codec_preference(a2, TACKY_MEDIA_VIDEO, vp9, 1), TACKY_MEDIA_OK);
    EQ(tacky_media_set_codec_preference(a2, TACKY_MEDIA_VIDEO, NULL, 0), TACKY_MEDIA_OK);
    A.route = B.route = 0;
    EQ(tacky_media_set_local_description(a2, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, codecs2_offered, r0));
    offer = find(&A, "codecs2", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r0);
    first_codec(offer->text, "video", v, sizeof(v));
    printf("  codecs: by default the offer leads with %s\n", v);
    CHECK(strcmp(v, "VP8") == 0);
    EQ(tacky_media_close_peer(a2), TACKY_MEDIA_OK);
    settle(0.5);
    EQ(fatal_errors("codecs", from), 0);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "codecs")), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
}

/* ------------------------------------------------------------------ */
/* glare                                                                */
/* ------------------------------------------------------------------ */

/* Both sides' last word on the channel is open, and nothing has been said
 * of it for 300 ms: a glare is decided within moments of the second. */
static int channel_settled(int from)
{
    rec *a = find_last(&A, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    rec *b = find_last(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return a && b && a->i1 == TACKY_MEDIA_DATA_OPEN && b->i1 == TACKY_MEDIA_DATA_OPEN &&
           now_s() - a->t > 0.3 && now_s() - b->t > 0.3;
}
static int messages_both(int from)
{
    return count(&A, "file", TACKY_MEDIA_EV_DATA_MESSAGE, from) && count(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, from);
}

static void dc_history(side *s, int from)
{
    printf("    %s:", s->name);
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_DATA_CHANNEL && strcmp(g_rec[i].pc, "file") == 0)
            printf(" %s %s", g_rec[i].a, tacky_media_data_state_name(g_rec[i].i1));
    printf("\n");
}

static void glare_round(int round, int on_connect)
{
    int from = g_nrec;
    const char *shape = on_connect ? "on connect" : "before the answer";
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "file", &c, &a), TACKY_MEDIA_OK);
    B.callee = c;
    B.glare_label = "glare-b";
    B.glare_on_connect = on_connect;
    A.route = B.route = 1;
    EQ(tacky_media_open_data_channel(a, "glare-a"), TACKY_MEDIA_OK);
    /* A no-op where the channel brought its offer (libdatachannel), the
     * offer where it did not. */
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    int ok = pump(15.0, channel_settled, from);
    if (!ok) {
        printf("  glare round %d (%s): no channel open on both sides\n", round, shape);
        dc_history(&A, from);
        dc_history(&B, from);
    }
    CHECK(ok);
    rec *ac = find_last(&A, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    rec *bc = find_last(&B, "file", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    CHECK(strcmp(ac->a, bc->a) == 0);   /* one channel, the same on both sides */
    /* A channel is said open once, with one dataLow after it. */
    for (side *sd = &A; sd; sd = sd == &A ? &B : NULL) {
        rec *last = NULL;
        for (int i = from; i < g_nrec; i++) {
            rec *r = &g_rec[i];
            if (r->s != sd || strcmp(r->pc, "file") != 0 || r->type != TACKY_MEDIA_EV_DATA_CHANNEL) continue;
            CHECK(!last || !(last->i1 == TACKY_MEDIA_DATA_OPEN && r->i1 == TACKY_MEDIA_DATA_OPEN &&
                             strcmp(last->a, r->a) == 0));
            last = r;
        }
    }
    tacky_media_pc *b = tacky_media_peer(B.b, "file");
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(a, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.data_open);
    EQ(tacky_media_pc_stats(b, &s, sizeof(s)), TACKY_MEDIA_OK);
    CHECK(s.data_open);

    int mark = g_nrec;
    EQ(tacky_media_send_data(a, "from a", 6), TACKY_MEDIA_OK);
    EQ(tacky_media_send_data(b, "from b", 6), TACKY_MEDIA_OK);
    CHECK(pump(5.0, messages_both, mark));
    settle(0.1);
    EQ(count(&A, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark), 1);
    EQ(count(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark), 1);
    CHECK(strcmp(find(&A, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark)->text, "from b") == 0);
    CHECK(strcmp(find(&B, "file", TACKY_MEDIA_EV_DATA_MESSAGE, mark)->text, "from a") == 0);
    EQ(fatal_errors("file", from), 0);
    printf("  glare round %d (%s): kept %s\n", round, shape, ac->a);

    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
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
        tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
        tacky_media_pc *a;
        EQ(tacky_media_create_peer(A.b, "rep", &c, &a), TACKY_MEDIA_OK);
        EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
        EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
        B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
        A.route = B.route = 1;
        EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
        CHECK(pump(15.0, both_up, from));
        double ms = (now_s() - t0) * 1000.0;
        printf("  call %d: connected in %.0f ms\n", i, ms);
        CHECK(ms < 5000);   /* loopback is well under a second; a stuck device module is 10 s */
        settle(0.5);
        tacky_media_stats s;
        EQ(tacky_media_pc_stats(a, &s, sizeof(s)), TACKY_MEDIA_OK);
        if (i == 1) print_stats("A", &s);
        CHECK(audio_side_ok(&A, "rep", TACKY_MEDIA_DEVICE_CAPTURE, s.audio_capture, from));
        CHECK(audio_side_ok(&A, "rep", TACKY_MEDIA_DEVICE_PLAYBACK, s.audio_playback, from));
        /* Audio alone on this call: a side that says it runs has moved
         * packets, where the backend counts them. */
        CHECK(!s.audio_capture || COUNTED(s.rtp_packets_sent));
        CHECK(!s.audio_playback || COUNTED(s.rtp_packets_received));
        EQ(fatal_errors("rep", from), 0);
        EQ(tacky_media_close_peer(tacky_media_peer(B.b, "rep")), TACKY_MEDIA_OK);
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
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
/* redact                                                               */
/* ------------------------------------------------------------------ */

static pthread_mutex_t g_log_mu = PTHREAD_MUTEX_INITIALIZER;
static char **g_lines;
static int g_nlines;

static void on_log(void *user, tacky_media_log_level level, const char *line)
{
    (void)user;
    (void)level;
    pthread_mutex_lock(&g_log_mu);
    char **l = realloc(g_lines, (size_t)(g_nlines + 1) * sizeof(*l));
    CHECK(l && (l[g_nlines] = strdup(line)));
    g_lines = l;
    g_nlines++;
    pthread_mutex_unlock(&g_log_mu);
}

static int lines_with(const char *needle)
{
    int n = 0;
    pthread_mutex_lock(&g_log_mu);
    for (int i = 0; i < g_nlines; i++)
        if (strstr(g_lines[i], needle)) {
            if (!n) fprintf(stderr, "  log line with %s: %s\n", needle, g_lines[i]);
            n++;
        }
    pthread_mutex_unlock(&g_log_mu);
    return n;
}

static void t_redact(void)
{
    /* The sink is process-wide: a third backend's, at debug, hears both. */
    side L = { .name = "L" };
    tacky_media_config cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.abi = TACKY_MEDIA_ABI_VERSION;
    cfg.frame_dir = g_frame_dir;
    cfg.on_event = on_event;
    cfg.user = &L;
    cfg.on_log = on_log;
    cfg.log_level = TACKY_MEDIA_LOG_DEBUG;
    EQ(tacky_media_open(&cfg, &L.b), TACKY_MEDIA_OK);

    /* TURN URLs with credentials, as t_ice has them, and one nobody parses. */
    static const char *const urls[] = {
        "turn:1789622312%3Aabc:c2VjcmV0%2B%2F%3D@192.0.2.1:3478?transport=udp",
        "turns:user%40example:pa%3Ass@turn.example.com:5349?transport=tcp",
        "turn:alice:hunter2@:3478",
    };
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    for (size_t i = 0; i < sizeof(urls) / sizeof(urls[0]); i++) {
        c.ice_servers = &urls[i];
        c.ice_server_count = 1;
        if (tacky_media_create_peer(A.b, "rd", &c, &a) == TACKY_MEDIA_OK)
            EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    }

    /* A call: each side's ICE ufrag and pwd, set and sent. */
    int from = g_nrec;
    g_pc = "rd";
    c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    EQ(tacky_media_create_peer(A.b, "rd", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(15.0, both_up, from));
    settle(0.3);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "rd")), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
    EQ(tacky_media_close(L.b), TACKY_MEDIA_OK);

    int pwds = 0;
    for (int i = from; i < g_nrec; i++) {
        const char *p = g_rec[i].type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION && strcmp(g_rec[i].pc, "rd") == 0
                      ? strstr(g_rec[i].text, "a=ice-pwd:") : NULL;
        if (!p) continue;
        char pwd[128];
        CHECK(sscanf(p + 10, "%127[^\r\n]", pwd) == 1 && strlen(pwd) >= 22);
        EQ(lines_with(pwd), 0);
        pwds++;
    }
    CHECK(pwds >= 2);   /* the offer's and the answer's */
    EQ(lines_with("c2VjcmV0"), 0);
    EQ(lines_with("pa%3Ass"), 0);
    EQ(lines_with("hunter2"), 0);
    CHECK(g_nlines > 0);
    printf("  redact: %d log lines, no ICE pwd or TURN password in them\n", g_nlines);
    for (int i = 0; i < g_nlines; i++) free(g_lines[i]);
    free(g_lines);
    g_lines = NULL;
    g_nlines = 0;
}

/* ------------------------------------------------------------------ */
/* callback                                                             */
/* ------------------------------------------------------------------ */

static int checks_done(int from) { (void)from; return !A.in_callback_checks; }

static void t_callback(void)
{
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *pc;
    EQ(tacky_media_create_peer(A.b, "cb", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    A.in_callback_checks = 1;   /* on_event: close and poll answer E_STATE there */
    EQ(tacky_media_set_local_description(pc, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, checks_done, 0));
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);

    /* No event reaches the host before the call that causes it returns,
     * and none of a pc after its close: this one's offer never comes. */
    int from = g_nrec;
    EQ(tacky_media_create_peer(A.b, "gone", &c, &pc), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(pc, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, NULL), TACKY_MEDIA_OK);
    EQ(g_nrec, from);
    usleep(300 * 1000);   /* its offer and candidates queue meanwhile */
    EQ(tacky_media_close_peer(pc), TACKY_MEDIA_OK);
    settle(0.5);
    EQ(count(&A, "gone", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) + count(&A, "gone", TACKY_MEDIA_EV_ICE_CANDIDATE, from), 0);
    for (int i = from; i < g_nrec; i++) CHECK(strcmp(g_rec[i].pc, "gone") != 0);
}

/* ------------------------------------------------------------------ */
/* hooks (libwebrtc's)                                                  */
/* ------------------------------------------------------------------ */

static int b_closed_flood(int from)
{
    rec *r = find_last(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return r && r->i1 == TACKY_MEDIA_DATA_CLOSED;
}
static int flood_open(int from)
{
    rec *a = find_last(&A, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    rec *b = find_last(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return a && b && a->i1 == TACKY_MEDIA_DATA_OPEN && b->i1 == TACKY_MEDIA_DATA_OPEN;
}

/* A data pc pair "flood", open on both sides. */
static tacky_media_pc *flood_pair(int from)
{
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "flood", &c, &a), TACKY_MEDIA_OK);
    B.callee = c;
    A.route = B.route = 1;
    EQ(tacky_media_open_data_channel(a, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(15.0, flood_open, from));
    A.route = B.route = 0;
    g_flood_next = g_flood_bad = 0;
    g_flood_outstanding = 0;
    return a;
}

static int errors_on(const char *pc, const char *op, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, pc) == 0 &&
            strcmp(g_rec[i].a, op) == 0 && g_rec[i].i1 == 0)
            n++;
    return n;
}

/* The brightest luma of the pictures on a stream over `secs`, -1 for none. */
static int brightest(const char *name, double secs)
{
    static uint8_t buf[1 << 20];
    intptr_t fd = rtcmv_stream_connect(name);
    CHECK(fd >= 0);
    RtcmvFrameReader *r = rtcmv_frame_reader_new();
    CHECK(r);
    int most = -1;
    double end = now_s() + secs;
    while (now_s() < end) {
        struct pollfd p = { (int)fd, POLLIN, 0 };
        if (poll(&p, 1, 20) <= 0) continue;
        ssize_t n = read((int)fd, buf, sizeof(buf));
        CHECK(n > 0);
        CHECK(rtcmv_frame_reader_feed(r, buf, (size_t)n) >= 0);
        RtcmvFrameMeta m;
        for (const uint8_t *y; (y = rtcmv_frame_reader_take(r, &m)) != NULL;)
            for (size_t i = 0; i < (size_t)m.width * m.height; i++)
                if (y[i] > most) most = y[i];
    }
    rtcmv_frame_reader_free(r);
    close((int)fd);
    return most;
}

/* Our video off lets the camera go and on opens it again (issue #166), on
 * both implementations and without a renegotiation: the preview stream ends,
 * a new one comes, the peer sees the camera again. */
static int g_off_want;
static rec *g_off_last;
static int off_count(const char *pc, int from)   /* A's previews, not the peer's stream */
{
    int n = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s != &A || r->type != TACKY_MEDIA_EV_VIDEO_CHANNEL || r->i1 != TACKY_MEDIA_VIDEO_PREVIEW
            || strcmp(r->pc, pc) != 0) continue;
        g_off_last = r;
        n++;
    }
    return n;
}
static int off_previews(int from) { return off_count(g_pc, from) >= g_off_want; }
static int off_incoming(int from) { return find(&B, g_pc, TACKY_MEDIA_EV_VIDEO_CHANNEL, from) != NULL; }
static int stream_there(const char *name)
{
    intptr_t fd = rtcmv_stream_connect(name);
    if (fd < 0) return 0;
    close((int)fd);
    return 1;
}
/* A preview stream that comes (`want` in all since `from`), its name. */
static const char *off_preview(int from, int want)
{
    g_off_want = want;
    CHECK(pump(5.0, off_previews, from));
    settle(0.2);
    EQ(off_count(g_pc, from), want);
    return g_off_last->text;
}
/* Nothing of the camera's on the peer's stream: black, or no new picture at
 * all (libtackymedia; a reader that connects is shown the last one). */
static int off_dark(const char *in)
{
    int w = 0, h = 0;
    return g_auto_answer ? read_frames(in, 3, 1.5, &w, &h) < 3 : brightest(in, 1.5) < 32;
}
static int sends_video(tacky_media_pc *pc)
{
    tacky_media_stats s;
    EQ(tacky_media_pc_stats(pc, &s, sizeof(s)), TACKY_MEDIA_OK);
    return s.video_sender;
}

/* A's camera on "cam" of a call with B that is up, off when `attached` is 0:
 * then nothing is opened by the attach. */
static tacky_media_pc *off_call(const char *id, int attached, const char *device, int from)
{
    g_pc = id;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, id, &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    if (!attached) EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", device), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    CHECK(pump(10.0, off_incoming, from));
    A.route = B.route = 0;
    return a;
}

static void t_camera_off(void)
{
    int from = g_nrec, w = 0, h = 0;
    tacky_media_pc *a = off_call("off", 1, "test", from);
    const char *in = find(&B, "off", TACKY_MEDIA_EV_VIDEO_CHANNEL, from)->text;
    const char *view = off_preview(from, 1);
    CHECK(read_frames(in, 5, 15.0, &w, &h) >= 5);
    CHECK(read_frames(view, 3, 5.0, &w, &h) >= 3);
    CHECK(sends_video(a));
    int descriptions = count(&A, "off", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, 0);

    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    settle(0.3);
    CHECK(!stream_there(view));
    CHECK(!sends_video(a));
    CHECK(off_dark(in));
    const char *again;
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    again = off_preview(from, 2);
    CHECK(read_frames(again, 3, 5.0, &w, &h) >= 3);
    settle(0.5);
    CHECK(brightest(in, 1.5) > 32);
    CHECK(sends_video(a));

    /* Off and on fast, over and over. */
    int r0 = g_nrec;
    for (int i = 0; i < 10; i++) {
        EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
        EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    }
    again = off_preview(r0, 10);
    CHECK(read_frames(again, 3, 5.0, &w, &h) >= 3);
    settle(0.5);
    CHECK(brightest(in, 1.5) > 32);

    /* The camera changed while off: opened with the video, not before. */
    int r1 = g_nrec;
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, "test"), TACKY_MEDIA_OK);
    settle(0.3);
    EQ(off_count("off", r1), 0);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CHECK(read_frames(off_preview(r1, 1), 3, 5.0, &w, &h) >= 3);
    EQ(count(&A, "off", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, 0), descriptions);
    EQ(errors_on("off", "setVideoDevice", from) + errors_on("off", "attachVideoSender", from), 0);

    /* Closed while off. */
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "off")), TACKY_MEDIA_OK);

    /* A call joined with the camera off: no preview, nothing of it sent,
     * until it is on. */
    int r2 = g_nrec;
    a = off_call("off-first", 0, "test", r2);
    in = find(&B, "off-first", TACKY_MEDIA_EV_VIDEO_CHANNEL, r2)->text;
    CHECK(off_dark(in));
    CHECK(!sends_video(a));
    EQ(off_count("off-first", r2), 0);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CHECK(read_frames(off_preview(r2, 1), 3, 5.0, &w, &h) >= 3);
    settle(0.5);
    CHECK(brightest(in, 1.5) > 32);
    EQ(fatal_errors("off", from) + fatal_errors("off-first", from), 0);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "off-first")), TACKY_MEDIA_OK);
}

#ifdef TEST_WEBRTC_HOOKS
/* A's last word on "flood" is closed, or open. */
static int a_flood_closed(int from)
{
    rec *r = find_last(&A, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return r && r->i1 == TACKY_MEDIA_DATA_CLOSED;
}
static int a_flood_open(int from)
{
    rec *r = find_last(&A, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return r && r->i1 == TACKY_MEDIA_DATA_OPEN;
}

/* The answer with its video line rejected (port 0, its mid out of the
 * BUNDLE group), as a peer that renegotiates the video away sends it. */
static char *reject_video(const char *sdp)
{
    size_t n = strlen(sdp);
    char *out = malloc(n + 64), *copy = strdup(sdp), mid[32] = "";
    CHECK(out && copy);
    /* The video section's mid first. */
    const char *v = strstr(sdp, "m=video ");
    CHECK(v);
    const char *m = v ? strstr(v, "a=mid:") : NULL;
    if (m) sscanf(m + 6, "%31[^\r\n]", mid);
    CHECK(*mid);
    *out = 0;
    int in_video = 0;
    for (char *save = NULL, *line = strtok_r(copy, "\r\n", &save); line; line = strtok_r(NULL, "\r\n", &save)) {
        char buf[1024];
        if (strncmp(line, "m=", 2) == 0) in_video = strncmp(line, "m=video ", 8) == 0;
        if (in_video && strncmp(line, "m=video ", 8) == 0) {
            const char *rest = strchr(line + 8, ' ');
            snprintf(buf, sizeof(buf), "m=video 0%s", rest ? rest : "");
        } else if (strncmp(line, "a=group:BUNDLE", 14) == 0) {
            snprintf(buf, sizeof(buf), "a=group:BUNDLE");
            char *gsave = NULL;
            for (char *t = strtok_r(line + 14, " ", &gsave); t; t = strtok_r(NULL, " ", &gsave))
                if (strcmp(t, mid) != 0) { strncat(buf, " ", sizeof(buf) - strlen(buf) - 1); strncat(buf, t, sizeof(buf) - strlen(buf) - 1); }
        } else {
            snprintf(buf, sizeof(buf), "%s", line);
        }
        strcat(out, buf);
        strcat(out, "\r\n");
    }
    free(copy);
    return out;
}
static int reap_offered(int from) { return find(&A, "reap", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL; }
static int reap_answered(int from) { return find(&B, "reap", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL; }
/* An SFU publisher's track taken down and let in again
 * (tacky_media_republish_track, issue #105): on a line of its own under a
 * new SSRC, for the SFU to see a new track, the old line inactive; the
 * camera's too, its sender still following the device ops; and through the
 * same frame transform: nothing goes out unencrypted after it. */
static unsigned long ssrc_of(const char *sdp, const char *media)   /* of the last such line */
{
    char m[16];
    snprintf(m, sizeof(m), "\nm=%s ", media);
    const char *at = NULL;
    for (const char *p = strstr(sdp, m); p; p = strstr(p + 1, m)) at = p;
    CHECK(at);
    const char *next = strstr(at + 1, "\nm="), *ssrc = strstr(at, "a=ssrc:");
    if (!ssrc || (next && ssrc > next)) return 0;
    return strtoul(ssrc + 7, NULL, 10);
}

static int offers_and_answers(int from)
{
    return find(&A, "again", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) &&
           find(&B, "again", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
}

static void t_republish(void)
{
    int from = g_nrec;
    g_pc = "again";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    toy_init(&g_xa);
    toy_init(&g_xb);
    EQ(tacky_media_create_peer(A.b, "again", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_republish_track(a, "none"), TACKY_MEDIA_E_INVALID);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    B.xf = toy_transform;
    B.xf_ctx = &g_xb;
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    settle(1.0);
    rec *offer = find(&A, "again", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    unsigned long mic = ssrc_of(offer->text, "audio"), cam = ssrc_of(offer->text, "video");
    CHECK(mic && cam);

    int on = g_nrec;
    EQ(tacky_media_republish_track(a, "mic"), TACKY_MEDIA_OK);
    EQ(tacky_media_republish_track(a, "cam"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, "offer"), TACKY_MEDIA_OK);
    CHECK(pump(10.0, offers_and_answers, on));
    offer = find(&A, "again", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, on);
    unsigned long mic2 = ssrc_of(offer->text, "audio"), cam2 = ssrc_of(offer->text, "video");
    settle(0.5);
    int got = atomic_load(&g_xb.frames[1][TACKY_MEDIA_AUDIO]), video = atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]);
    settle(2.0);
    printf("  republish: mic %lu then %lu, cam %lu then %lu; %d audio and %d video frames after\n", mic, mic2, cam, cam2,
           atomic_load(&g_xb.frames[1][TACKY_MEDIA_AUDIO]) - got, atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]) - video);
    CHECK(mic2 && mic2 != mic && cam2 && cam2 != cam);
    CHECK(atomic_load(&g_xb.frames[1][TACKY_MEDIA_AUDIO]) > got + 20);
    CHECK(atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]) > video + 5);
    EQ(atomic_load(&g_xa.bad) + atomic_load(&g_xb.bad), 0);
    EQ(atomic_load(&g_xb.foreign), 0);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    int aon = -1, an = -1, von = -1, vn = -1;
    EQ(tacky_media_test_tracks(a, &aon, &an, &von, &vn), TACKY_MEDIA_OK);
    CHECK(aon == 1 && an == 1 && von == 0 && vn == 1);

    EQ(fatal_errors("again", from), 0);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "again")), TACKY_MEDIA_OK);
    A.route = B.route = 0;
    B.xf = NULL;
    B.xf_ctx = NULL;
}

/* A call closed while transformed frames of its video still wait on the
 * thread libwebrtc sends them from: the last of them lets that thread's
 * queue go on the thread itself, and libwebrtc aborted the process there
 * (pthread_join on itself; seen 2026-12-24 as a suite that ended with no
 * result, src/transform_queue.cc). Three calls, so that the thread of one is
 * ended by the next, and the last one's by the backends' close. */
static void t_transform_close(void)
{
    int before = tacky_media_test_transform_late(40), parked = before;
    for (int k = 0; k < 3; k++) {
        static const char *const ids[] = { "late0", "late1", "late2" };
        int from = g_nrec;
        g_pc = ids[k];
        tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
        tacky_media_pc *a;
        toy_init(&g_xa);
        toy_init(&g_xb);
        EQ(tacky_media_create_peer(A.b, ids[k], &c, &a), TACKY_MEDIA_OK);
        EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
        EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
        EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
        B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
        B.xf = toy_transform;
        B.xf_ctx = &g_xb;
        A.route = B.route = 1;
        EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
        CHECK(pump(20.0, both_up, from));
        for (int i = 0; i < 200 && atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]) < 10; i++) settle(0.1);
        CHECK(atomic_load(&g_xb.frames[1][TACKY_MEDIA_VIDEO]) >= 10);
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
        for (int i = 0; i < 100 && tacky_media_test_transform_late(-1) == parked; i++) settle(0.05);
        printf("  transform_close: call %d closed, %d queues let go by their own last frame\n", k + 1,
               tacky_media_test_transform_late(-1) - before);
        parked = tacky_media_test_transform_late(-1);
        EQ(tacky_media_close_peer(tacky_media_peer(B.b, ids[k])), TACKY_MEDIA_OK);
    }
    CHECK(parked > before);
    tacky_media_test_transform_late(0);
    A.route = B.route = 0;
    B.xf = NULL;
    B.xf_ctx = NULL;
}

/* libwebrtc's PulseAudio module against a libpulse of ours
 * (webrtc/tests/fakepulse.c, found by the ctest's LD_LIBRARY_PATH; skipped
 * without it): a microphone or speaker whose stream the sound server refuses
 * or fails. The module waited for such a stream to become ready for ever,
 * holding its lock, and with it libwebrtc's worker thread and the next call
 * into this library: the backend never answered again after Leave (issue
 * #106). Now the call goes on without the device, says it is lost, closes at
 * once, and has audio again when the server lets the stream in, or, gone, is
 * there again. */
static int pulse_lost(int from)
{
    int kinds = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_DEVICE_LOST) kinds |= 1 << g_rec[i].i1;
    return (kinds & (1 << TACKY_MEDIA_DEVICE_CAPTURE)) && (kinds & (1 << TACKY_MEDIA_DEVICE_PLAYBACK));
}

/* An audio call of A's to B, up. */
static tacky_media_pc *pulse_call(const char *id, int from)
{
    g_pc = id;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, id, &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    return a;
}

static void pulse_heard(tacky_media_test_audio_side *mic, tacky_media_test_audio_side *spk)
{
    uint64_t m = 0, s = 0;
    for (int i = 0; i < 200; i++) {
        EQ(tacky_media_test_audio(1, mic), TACKY_MEDIA_OK);
        EQ(tacky_media_test_audio(0, spk), TACKY_MEDIA_OK);
        if (i == 0) { m = mic->beats; s = spk->beats; }
        if (mic->beats >= m + 50 && spk->beats >= s + 50) return;
        settle(0.1);
    }
    CHECK(!"audio runs both ways");
}

static void t_pulse(void)
{
    void *lib = dlopen("libpulse.so.0", RTLD_NOW);
    void (*set_mode)(int) = NULL;
    void *sym = lib ? dlsym(lib, "fake_pulse_mode") : NULL;
    memcpy(&set_mode, &sym, sizeof(sym));
    if (!set_mode || getenv("TACKY_MEDIA_WEBRTC_DUMMY_AUDIO")) {
        printf("  pulse: not with this libpulse (test_contract_webrtc_pulse runs it)\n");
        return;
    }
    static const char *const ids[] = { "", "refused", "failed", "gone", "none", "after", "hung", "hung2" };
    /* The server refusing, then failing, each stream; gone in the call; no
     * device at all; a call after all that; and a server that comes back and
     * hangs as the next connection is made, or its first question asked. */
    for (int mode = 1; mode <= 7; mode++) {
        int from = g_nrec;
        /* A hang is this test's failure: the process ends then. */
        alarm(90);
        set_mode(mode == 3 || mode >= 5 ? 0 : mode);
        tacky_media_pc *a = pulse_call(ids[mode], from);
        tacky_media_test_audio_side mic, spk;
        if (mode == 3) {
            pulse_heard(&mic, &spk);
            set_mode(3);
            /* Before the watch's first restart (2 s): the mixer still has
             * its source open, and libpulse aborted the process here. */
            settle(0.3);
            EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 0.7f), TACKY_MEDIA_OK);
        }
        if (mode < 5) {
            CHECK(pump(20.0, pulse_lost, from));
            EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 0.1f * (float)mode), TACKY_MEDIA_OK);
            EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_PLAYBACK, 0.5f), TACKY_MEDIA_OK);
            EQ(tacky_media_test_audio(1, &mic), TACKY_MEDIA_OK);
            EQ(tacky_media_test_audio(0, &spk), TACKY_MEDIA_OK);
            if (mode != 3) CHECK(mic.beats == 0 && spk.beats == 0);
        }
        /* In the same call once the server lets the stream in. */
        if (mode == 2) set_mode(0);
        if (mode == 2 || mode >= 5) pulse_heard(&mic, &spk);
        /* And in the same call when the server that went is there again, on
         * a new connection to it, however often. The real thing is
         * test_sound_server's, which the build image has no server for. */
        for (int i = 0; mode == 3 && i < 3; i++) {
            set_mode(0);
            pulse_heard(&mic, &spk);
            CHECK(mic.running && spk.running);
            set_mode(3);
            settle(0.4 * i);
        }
        if (mode > 5) {
            set_mode(3);
            settle(1.0);
            set_mode(mode - 1);
            settle(4.0);   /* past the next question, 3 s at most */
        }
        double t0 = now_s();
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
        EQ(tacky_media_close_peer(tacky_media_peer(B.b, ids[mode])), TACKY_MEDIA_OK);
        double took = now_s() - t0;
        printf("  pulse: %s: %d and %d restarts, %llu and %llu beats, closed in %.3f s\n", ids[mode],
               mic.restarts, spk.restarts, (unsigned long long)mic.beats, (unsigned long long)spk.beats, took);
        CHECK(took < 5.0);
        A.route = B.route = 0;
        alarm(0);
    }
}

/* A video sender a renegotiation took away (the answer rejects its line):
 * the camera goes with it, and attaching again or moving to the screen is
 * an error that holds nothing open -- before, attach held the camera with
 * nothing sending and the screen then went through a NULL sender. */
static void t_reap(void)
{
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    int from = g_nrec;
    A.route = B.route = 0;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a, *b;
    EQ(tacky_media_create_peer(A.b, "reap", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, reap_offered, from));
    rec *offer = find(&A, "reap", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && strcmp(offer->a, "offer") == 0);
    tacky_media_peer_config callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    EQ(tacky_media_create_peer(B.b, "reap", &callee, &b), TACKY_MEDIA_OK);
    EQ(tacky_media_set_remote_description(b, offer->text, "offer"), TACKY_MEDIA_OK);
    if (!g_auto_answer) EQ(tacky_media_set_local_description(b, NULL, "answer"), TACKY_MEDIA_OK);
    CHECK(pump(10.0, reap_answered, from));
    rec *answer = find(&B, "reap", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(answer && strcmp(answer->a, "answer") == 0);
    tacky_media_test_camera_state cam;
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    char *rejected = reject_video(answer->text);
    EQ(tacky_media_set_remote_description(a, rejected, "answer"), TACKY_MEDIA_OK);
    free(rejected);
    settle(0.5);
    tacky_media_test_camera(&cam);
    printf("  reap: camera open %d users %d after the answer took the video\n", cam.open, cam.users);
    CHECK(cam.open == 0 && cam.users == 0);

    int e0 = g_nrec;
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    settle(0.5);
    int open = -1, users = -1;
    tacky_media_test_camera(&cam);
    tacky_media_test_screen(&open, &users);
    printf("  reap: attach again: %d errors, camera users %d, screen open %d users %d\n",
           errors_on("reap", "attachVideoSender", e0), cam.users, open, users);
    EQ(errors_on("reap", "attachVideoSender", e0), 2);
    CHECK(cam.open == 0 && cam.users == 0 && open == 0 && users == 0);
    EQ(fatal_errors("reap", from), 0);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
}

/* A screen whose stop takes 1.5 s (a portal that does not answer): the op
 * that lets it go returns at once, the stop finishing off the ops lock, and
 * another op is not held behind it. Before, ReleaseScreen joined the portal
 * under g_ops for as long as the stop took. */
static void t_screen_stop(void)
{
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "stall:1500", 1);
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    int open = -1, users = -1;
    EQ(tacky_media_create_peer(A.b, "stall", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 1);
    double t0 = now_s();
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    double took = now_s() - t0;
    printf("  screen stop: close and the next op took %.3f s, screen open %d users %d\n", took, open, users);
    CHECK(took < 1.0);
    CHECK(open == 0 && users == 0);
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
    settle(2.0);
}

/* The screen given up for a camera nobody can open (none, or held by another
 * program): the screen leaves this pc's sender and is released all the same.
 * A second pc keeps the shared screen capturing meanwhile, so a track left
 * on the sender would go on being fed (issue #139: the peer went on getting
 * the screen). The next device named, the screen or a camera, is sent. */
static uint64_t frames_in(tacky_media_pc *pc)
{
    uint64_t preview = 0, incoming = 0;
    EQ(tacky_media_test_streams(pc, &preview, &incoming), TACKY_MEDIA_OK);
    return incoming;
}

static uint64_t frames_during(tacky_media_pc *pc, double secs)
{
    uint64_t before = frames_in(pc);
    settle(secs);
    return frames_in(pc) - before;
}

static void t_screen_camera_gone(void)
{
    const char *was = getenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA");
    char *keep = was ? strdup(was) : NULL;
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", "none", 1);
    int from = g_nrec, open = -1, users = -1;
    g_pc = "gone";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a, *other;
    EQ(tacky_media_create_peer(A.b, "gone", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    A.route = B.route = 0;
    tacky_media_pc *b = tacky_media_peer(B.b, "gone");
    CHECK(b);
    EQ(tacky_media_create_peer(A.b, "gone-other", &c, &other), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(other, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(other, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    for (int i = 0; i < 50 && frames_in(b) == 0; i++) settle(0.2);
    CHECK(frames_during(b, 1.0) > 0);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 2);

    int e0 = g_nrec;
    EQ(tacky_media_set_video_device(a, ""), TACKY_MEDIA_OK);
    settle(0.7);                                  /* what was on its way */
    tacky_media_test_screen(&open, &users);
    uint64_t after = frames_during(b, 1.5);
    printf("  gone: %d errors, screen open %d users %d, %llu frames after\n",
           errors_on("gone", "setVideoDevice", e0), open, users, (unsigned long long)after);
    EQ(errors_on("gone", "setVideoDevice", e0), 1);
    CHECK(open == 1 && users == 1);
    CHECK(after == 0);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CHECK(frames_during(b, 1.0) == 0);

    /* The screen again, then a camera that opens. */
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(users == 2);
    CHECK(frames_during(b, 1.5) > 0);
    EQ(tacky_media_set_video_device(a, ""), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(other), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    EQ(tacky_media_set_video_device(a, "test"), TACKY_MEDIA_OK);
    tacky_media_test_camera_state cam;
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    CHECK(frames_during(b, 1.5) > 0);

    /* A screen that ended by itself, its next pick refused (no portal in
     * the build image): this pc is off the shared source, so the screen
     * another pc shares later is not sent here. */
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "end:300", 1);
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    settle(1.0);
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    EQ(tacky_media_create_peer(A.b, "gone-other", &c, &other), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(other, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(other, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 1);
    settle(0.7);
    after = frames_during(b, 1.5);
    printf("  gone: another pc's screen: %llu frames here\n", (unsigned long long)after);
    CHECK(after == 0);
    EQ(tacky_media_close_peer(other), TACKY_MEDIA_OK);

    /* A screen that ended by itself and that nobody let go here: another
     * pc's next one is not sent on it, muted or not, and that pc's end is
     * the capture's, this one no user of it. */
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "end:300", 1);
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    settle(1.0);
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    EQ(tacky_media_create_peer(A.b, "gone-other", &c, &other), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(other, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(other, "cam", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    settle(0.7);
    after = frames_during(b, 1.5);
    tacky_media_test_screen(&open, &users);
    printf("  gone: another pc's screen after ours ended: %llu frames here, %d users\n",
           (unsigned long long)after, users);
    CHECK(after == 0);
    CHECK(open == 1 && users == 1);
    EQ(tacky_media_close_peer(other), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    /* Shared here again: a new capture, seen by the peer. Given up with the
     * video off, no camera opens until it is on. */
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    CHECK(frames_during(b, 1.5) > 0);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, "test"), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    tacky_media_test_camera(&cam);
    CHECK(open == 0 && users == 0 && cam.open == 0);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    CHECK(frames_during(b, 1.5) > 0);
    /* The video turned off during a share while a preview keeps the one
     * camera open: frames may come, as a muted WebRTC track sends them, but
     * black ones, neither the screen's nor the camera's. */
    rec *in = NULL;
    for (int i = from; i < g_nrec && !in; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "gone") == 0)
            in = &g_rec[i];
    CHECK(in);
    EQ(tacky_media_open_preview(A.b, "gone-view", "test", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    settle(1.0);
    int shared = brightest(in->text, 2.0);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_device(a, ""), TACKY_MEDIA_OK);
    settle(1.0);
    int off = brightest(in->text, 2.0);
    printf("  gone: brightest luma %d shared, %d with the video off and the camera open elsewhere\n", shared, off);
    CHECK(shared > 100 && off < 32);
    EQ(tacky_media_close_preview(A.b, "gone-view"), TACKY_MEDIA_OK);

    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
    if (keep) setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", keep, 1);
    else unsetenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA");
    free(keep);
}

/* The device behind it (issue #166): closed while our video is off and never
 * opened by a call joined so; kept for another pc or a preview that holds it,
 * and nothing of it sent here then; one that does not open again said, the
 * call going on; and a close that takes long holds no op up. */
static void cam_is(int open, int users, int line)
{
    tacky_media_test_camera_state c;
    tacky_media_test_camera(&c);
    if (c.open != open || c.users != users) {
        fprintf(stderr, "%s:%d: camera open %d users %d, want %d %d\n", __FILE__, line, c.open, c.users, open, users);
        exit(1);
    }
}
#define CAM(o, u) cam_is(o, u, __LINE__)
static int cam_opens(void)
{
    tacky_media_test_camera_state c;
    tacky_media_test_camera(&c);
    return c.opens;
}

static int off_offered(int from) { return find(&A, g_pc, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL; }
static void t_camera_hold(void)
{
    const char *was = getenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA");
    char *keep = was ? strdup(was) : NULL;
    int from = g_nrec, opens = cam_opens(), w = 0, h = 0;
    setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", "1", 1);
    CAM(0, 0);
    tacky_media_pc *a = off_call("hold", 0, "cam0", from);
    const char *in = find(&B, "hold", TACKY_MEDIA_EV_VIDEO_CHANNEL, from)->text;
    CAM(0, 0);
    EQ(cam_opens(), opens);
    /* The peer has black, not nothing, and has it soon. */
    uint64_t black = frames_during(tacky_media_peer(B.b, "hold"), 3.0);
    printf("  hold: joined off: camera opened %d times, %llu black frames in 3 s\n", cam_opens() - opens,
           (unsigned long long)black);
    CHECK(black >= 5 && black < 30);
    CHECK(brightest(in, 1.0) < 32);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CAM(1, 1);
    EQ(cam_opens(), opens + 1);

    /* Another holder: open for it, black here. */
    int r0 = g_nrec;
    EQ(tacky_media_open_preview(A.b, "hold-view", "test", NULL), TACKY_MEDIA_OK);
    CAM(1, 2);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    CAM(1, 1);
    settle(0.7);
    CHECK(brightest(in, 1.5) < 32);
    rec *view = find(&A, "hold-view", TACKY_MEDIA_EV_VIDEO_CHANNEL, r0);
    CHECK(view && read_frames(view->text, 3, 5.0, &w, &h) >= 3);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CAM(1, 2);
    EQ(cam_opens(), opens + 1);
    settle(0.7);
    CHECK(brightest(in, 1.5) > 32);
    EQ(tacky_media_close_preview(A.b, "hold-view"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    CAM(0, 0);

    /* No camera any more: said once, the call up, black; then there again. */
    setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", "none", 1);
    int r1 = g_nrec;
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    settle(0.3);
    CAM(0, 0);
    EQ(errors_on("hold", "setVideoDevice", r1), 1);
    EQ(fatal_errors("hold", from), 0);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    CHECK(frames_during(tacky_media_peer(B.b, "hold"), 2.0) > 0);
    setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", "stall:1200", 1);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CAM(1, 1);
    settle(0.7);
    CHECK(brightest(in, 1.0) > 32);

    /* A device that takes 1.2 s to close: off and the next op are quick, on
     * waits for it. */
    double t0 = now_s();
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    CAM(0, 0);
    double off = now_s() - t0;
    EQ(tacky_media_test_camera_closing(), 1);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    double on = now_s() - t0;
    printf("  hold: a slow device: off took %.3f s, on again after %.3f s\n", off, on);
    CHECK(off < 0.6 && on > 1.0);
    CAM(1, 1);
    setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", "1", 1);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    for (int i = 0; i < 40 && tacky_media_test_camera_closing(); i++) settle(0.1);
    EQ(tacky_media_test_camera_closing(), 0);

    /* Published again while off, on the new line's own track id. */
    A.route = B.route = 1;
    int r2 = g_nrec;
    EQ(tacky_media_republish_track(a, "cam"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, "offer"), TACKY_MEDIA_OK);
    CHECK(pump(10.0, off_offered, r2));
    CHECK(strstr(find(&A, "hold", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r2)->text, " cam\r\n"));
    CAM(0, 0);
    settle(0.5);
    A.route = B.route = 0;

    /* The camera's line removed while off. */
    EQ(tacky_media_remove_track(a, "cam"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CAM(0, 0);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "hold")), TACKY_MEDIA_OK);
    if (keep) setenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA", keep, 1);
    else unsetenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA");
    free(keep);
}

/* ABI 1.10, TACKY_MEDIA_CAP_SCREEN_TRACK: the camera and the screen at the
 * same time (issue #101). A call up with the camera gets the screen on a
 * track of its own in a new offer: B has two pictures, the camera's 640x480
 * and the screen's 1280x720, each on its stream; the camera off leaves the
 * screen flowing; the screen removed lets the capture go, its line inactive,
 * and leaves the camera flowing; shared again it is a new line; one that
 * ends by itself is deviceLost on the pc and the camera goes on. What is not
 * the screen's is refused without touching either sender. A frame transform
 * is on both pcs throughout, as in an encrypted call: the screen's frames go
 * through it under the track's name, and B sees the screen only because its
 * transform undoes A's on that track too. */
static int g_both_video;
static int both_streams(int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "both") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO_INCOMING)
            n++;
    return n >= g_both_video;
}
static int both_answered(int from) { return find(&B, "both", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from) != NULL; }
static int both_lost(int from) { return find(&A, "both", TACKY_MEDIA_EV_DEVICE_LOST, from) != NULL; }
static rec *both_stream(int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "both") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO_INCOMING)
            return &g_rec[i];
    return NULL;
}
/* Frames of `w` pixels' width on a stream within `secs`: the stream's first
 * ones may be the size before. */
static int frames_wide(const char *name, int want_w, double secs)
{
    double end = now_s() + secs;
    int w = 0, h = 0, frames = 0;
    while (now_s() < end) {
        frames = read_frames(name, 3, 2.0, &w, &h);
        if (frames >= 3 && w == want_w) return frames;
    }
    fprintf(stderr, "  both: %s: %d frames, %dx%d, wanted width %d\n", name, frames, w, h, want_w);
    return 0;
}

static void t_screen_track(void)
{
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    uint32_t need = TACKY_MEDIA_CAP_SCREEN_TRACK | TACKY_MEDIA_CAP_SCREEN_CAPTURE | TACKY_MEDIA_CAP_RENEGOTIATE |
                    TACKY_MEDIA_CAP_SENDONLY;
    uint32_t caps = 0;
    EQ(tacky_media_capabilities(A.b, &caps), TACKY_MEDIA_OK);
    EQ(caps & need, need);
    int from = g_nrec, open = -1, users = -1;
    g_pc = "both";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "both", &c, &a), TACKY_MEDIA_OK);
    toy_init(&g_xa);
    toy_init(&g_xb);
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
    B.xf = toy_transform;
    B.xf_ctx = &g_xb;
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    g_both_video = 1;
    CHECK(pump(10.0, both_streams, from));
    tacky_media_pc *bp = tacky_media_peer(B.b, "both");
    CHECK(bp);
    rec *cam_in = both_stream(from);
    CHECK(cam_in && frames_wide(cam_in->text, 640, 15.0));

    /* The screen beside it, the call up. */
    int r0 = g_nrec;
    EQ(tacky_media_remove_track(a, "mic"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_add_screen_track(a, "cam"), TACKY_MEDIA_E_EXISTS);
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_OK);
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_E_EXISTS);
    EQ(tacky_media_add_screen_track(a, "screen2"), TACKY_MEDIA_E_STATE);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);                /* nothing captured before the attach */
    EQ(tacky_media_attach_video_sender(a, "screen", "test"), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(errors_on("both", "attachVideoSender", r0), 1);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    EQ(tacky_media_attach_video_sender(a, "screen", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 1);
    tacky_media_test_camera_state cam;
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    /* The camera's sender is not the screen's. */
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    settle(0.2);
    EQ(errors_on("both", "setVideoDevice", r0), 1);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    /* The screen's preview under its track's name. */
    int previews = 0;
    for (int i = r0; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, "both") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO_PREVIEW && strcmp(g_rec[i].a, "screen") == 0)
            previews++;
    EQ(previews, 1);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_answered, r0));
    g_both_video = 1;
    CHECK(pump(10.0, both_streams, r0));
    rec *reoffer = find(&A, "both", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r0);
    CHECK(reoffer && strcmp(reoffer->a, "offer") == 0);
    EQ(sdp_count(reoffer->text, "a=sendonly"), 3);
    CHECK(strstr(reoffer->text, "a=msid:tacky screen\r\n") != NULL);
    CHECK(strstr(reoffer->text, "a=msid:tacky cam\r\n") != NULL);
    rec *scr_in = both_stream(r0);
    CHECK(scr_in && strcmp(scr_in->text, cam_in->text) != 0);
    CHECK(frames_wide(scr_in->text, 1280, 15.0));
    CHECK(frames_wide(cam_in->text, 640, 5.0));
    pthread_mutex_lock(&g_xa.mu);
    printf("  both: camera 640 and screen 1280 wide on two streams; transformed on send:%s\n", g_xa.send_tracks);
    CHECK(strstr(g_xa.send_tracks, " screen ") && strstr(g_xa.send_tracks, " cam "));
    pthread_mutex_unlock(&g_xa.mu);
    EQ(atomic_load(&g_xa.bad) + atomic_load(&g_xb.bad) + atomic_load(&g_xb.foreign), 0);

    /* The camera off: the screen goes on; on again. */
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 1);
    CAM(0, 0);
    CHECK(frames_wide(scr_in->text, 1280, 5.0));
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    CAM(1, 1);

    /* The screen off: its capture let go, its line inactive, the camera on. */
    int r1 = g_nrec;
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_answered, r1));
    reoffer = find(&A, "both", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r1);
    CHECK(reoffer && strcmp(reoffer->a, "offer") == 0);
    EQ(sdp_count(reoffer->text, "a=sendonly"), 2);
    EQ(sdp_count(reoffer->text, "a=inactive"), 1);
    settle(0.7);
    int w = 0, h = 0;
    CHECK(read_frames(scr_in->text, 3, 1.5, &w, &h) <= 1);      /* at most the one a reader is met with */
    CHECK(frames_wide(cam_in->text, 640, 5.0));
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);

    /* Shared again: a new line, a new stream at the peer. */
    int r2 = g_nrec;
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "screen", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_answered, r2));
    g_both_video = 1;
    CHECK(pump(10.0, both_streams, r2));
    rec *scr2 = both_stream(r2);
    CHECK(scr2 && frames_wide(scr2->text, 1280, 15.0));
    CHECK(frames_wide(cam_in->text, 640, 5.0));
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_OK);

    /* A screen that ends by itself: deviceLost camera `screen` on the pc,
     * the camera untouched; removed, nothing holds the capture. */
    int r3 = g_nrec;
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "end:300", 1);
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "screen", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    CHECK(pump(5.0, both_lost, r3));
    rec *lost = find(&A, "both", TACKY_MEDIA_EV_DEVICE_LOST, r3);
    CHECK(lost && lost->i1 == TACKY_MEDIA_DEVICE_CAMERA && strcmp(lost->a, TACKY_MEDIA_SCREEN_DEVICE) == 0);
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    /* And one that cannot be captured at all (no portal in the build image). */
    int r4 = g_nrec;
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_OK);
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
    EQ(tacky_media_attach_video_sender(a, "screen", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    CHECK(pump(5.0, both_lost, r4));
    EQ(tacky_media_remove_track(a, "screen"), TACKY_MEDIA_OK);
    CHECK(frames_wide(cam_in->text, 640, 5.0));
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);

    /* A camera not wanted after all (added to a pc that is up, its offer
     * not taken): removed, the device closed, its line inactive, and the
     * same name added again is a new line that sends. */
    int r5 = g_nrec;
    EQ(tacky_media_remove_track(a, "cam"), TACKY_MEDIA_OK);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 0 && cam.users == 0);
    EQ(tacky_media_remove_track(a, "cam"), TACKY_MEDIA_E_INVALID);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_answered, r5));
    reoffer = find(&A, "both", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r5);
    CHECK(reoffer && sdp_count(reoffer->text, "a=sendonly") == 1);
    int r6 = g_nrec;
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, both_answered, r6));
    g_both_video = 1;
    CHECK(pump(10.0, both_streams, r6));
    cam_in = both_stream(r6);
    CHECK(cam_in && frames_wide(cam_in->text, 640, 15.0));

    /* The camera's sender on the screen (the one-sender way): no second. */
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    EQ(tacky_media_set_video_device(a, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_E_STATE);
    EQ(tacky_media_set_video_device(a, "test"), TACKY_MEDIA_OK);
    /* A screen track held when the pc closes lets the capture go. */
    EQ(tacky_media_add_screen_track(a, "screen"), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "screen", TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 1 && users == 1);
    EQ(fatal_errors("both", from), 0);
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    tacky_media_test_screen(&open, &users);
    CHECK(open == 0 && users == 0);
    A.route = B.route = 0;
    B.xf = NULL;
    B.xf_ctx = NULL;
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
}

/* Both sides of one call share their screens (issue #101, one-to-one calls):
 * a side's screen, or a camera added later, goes on a line of its own and
 * never on the one that only brings the peer's, which AddTrack would take;
 * and tacky_media_set_screen_enabled (ABI 1.11) blackens a side's screen
 * alone. */
static rec *two_in(side *s, const char *pc, int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_VIDEO_CHANNEL && strcmp(g_rec[i].pc, pc) == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO_INCOMING)
            return &g_rec[i];
    return NULL;
}
static side *g_two_side;
static int two_shown(int from) { return two_in(g_two_side, g_pc, from) != NULL; }
static void two_share(side *s, tacky_media_pc *pc, const char *track)
{
    EQ(tacky_media_add_screen_track(pc, track), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(pc, track, TACKY_MEDIA_SCREEN_DEVICE), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(pc, NULL, "offer"), TACKY_MEDIA_OK);
    (void)s;
}

static void t_two_shares(void)
{
    setenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN", "1", 1);
    int open = -1, users = -1;
    A.route = B.route = 1;
    for (int video = 1; video >= 0; video--) {
        int from = g_nrec;
        g_pc = video ? "two" : "two-audio";
        tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
        tacky_media_pc *a, *b;
        EQ(tacky_media_create_peer(A.b, g_pc, &c, &a), TACKY_MEDIA_OK);
        EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
        EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
        if (video) {
            EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
            EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
        }
        B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
        EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
        CHECK(pump(20.0, both_up, from));
        b = tacky_media_peer(B.b, g_pc);
        CHECK(b);
        EQ(tacky_media_set_screen_enabled(a, 0), TACKY_MEDIA_E_INVALID);

        /* A's screen, then B's. */
        int r0 = g_nrec;
        two_share(&A, a, "screen-a");
        g_two_side = &B;
        CHECK(pump(10.0, two_shown, r0));
        rec *of_a = two_in(&B, g_pc, r0);
        CHECK(frames_wide(of_a->text, 1280, 15.0));
        int r1 = g_nrec;
        two_share(&B, b, "screen-b");
        g_two_side = &A;
        CHECK(pump(10.0, two_shown, r1));
        rec *of_b = two_in(&A, g_pc, r1);
        CHECK(frames_wide(of_b->text, 1280, 15.0));
        rec *offer = find(&B, g_pc, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r1);
        CHECK(offer && strcmp(offer->a, "offer") == 0);
        printf("  two: B's offer: %d video lines, %d sendonly, %d recvonly\n", sdp_count(offer->text, "a=rtcp-rsize"),
               sdp_count(offer->text, "a=sendonly"), sdp_count(offer->text, "a=recvonly"));
        EQ(sdp_count(offer->text, "a=sendonly"), 1);
        EQ(sdp_count(offer->text, "a=recvonly"), 1);
        tacky_media_test_screen(&open, &users);
        CHECK(open == 1 && users == 2);

        if (!video) {
            /* A voice call with a screen each way: B's camera is a line of
             * its own too. */
            int r2 = g_nrec;
            EQ(tacky_media_set_own_line(b, 1), TACKY_MEDIA_OK);
            EQ(tacky_media_add_track(b, "cam-b", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
            EQ(tacky_media_attach_video_sender(b, "cam-b", "test"), TACKY_MEDIA_OK);
            EQ(tacky_media_set_local_description(b, NULL, "offer"), TACKY_MEDIA_OK);
            CHECK(pump(10.0, two_shown, r2));
            offer = find(&B, g_pc, TACKY_MEDIA_EV_LOCAL_DESCRIPTION, r2);
            CHECK(offer && sdp_count(offer->text, "a=recvonly") == 1 && sdp_count(offer->text, "a=sendonly") == 1);
            CHECK(frames_wide(two_in(&A, g_pc, r2)->text, 640, 15.0));
            CHECK(frames_wide(of_b->text, 1280, 5.0));
        } else {
            /* A on hold: its screen black, B's as it was, the capture kept. */
            int was = brightest(of_a->text, 1.0);
            EQ(tacky_media_set_screen_enabled(a, 0), TACKY_MEDIA_OK);
            settle(1.0);
            int off = brightest(of_a->text, 1.5), other = brightest(of_b->text, 1.0);
            printf("  two: brightest luma %d shared, %d disabled, the other side's %d\n", was, off, other);
            CHECK(was > 100 && off < 32 && other > 100);
            tacky_media_test_screen(&open, &users);
            CHECK(open == 1 && users == 2);
            EQ(tacky_media_set_screen_enabled(a, 1), TACKY_MEDIA_OK);
            settle(1.0);
            CHECK(brightest(of_a->text, 1.5) > 100);
        }

        EQ(errors_on(g_pc, "setRemoteDescription", from), 0);
        EQ(fatal_errors(g_pc, from), 0);
        EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
        EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
        tacky_media_test_screen(&open, &users);
        CHECK(open == 0 && users == 0);
    }
    A.route = B.route = 0;
    unsetenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
}

/* The peer's renegotiation adds an audio and a video line to a call whose
 * microphone and speaker are at 0 (mute, hold) and that sends no video,
 * while the shared camera is open for a preview: A's answer sends on both
 * lines, the new audio track disabled as the first one is and the video
 * one disabled until attach_video_sender (the audit of 2026-12-07, H1 and
 * H3: both went out live). The volume and the attach bring them up. */
static int muted_answered(int from)
{
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION &&
            strcmp(g_rec[i].pc, "muted") == 0 && strcmp(g_rec[i].a, "answer") == 0)
            return 1;
    return 0;
}

static void t_muted(void)
{
    int from = g_nrec;
    g_pc = "muted";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "muted", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    tacky_media_audio_options o = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    o.input_volume = 0.0f;
    o.output_volume = 0.0f;
    EQ(tacky_media_attach_audio(a, "mic", &o), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    EQ(tacky_media_open_preview(A.b, "muted-view", "test", NULL), TACKY_MEDIA_OK);
    tacky_media_test_camera_state cam;
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1);

    tacky_media_pc *b = tacky_media_peer(B.b, "muted");
    CHECK(b);
    int r0 = g_nrec;
    EQ(tacky_media_add_track(b, "mic2", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(b, "cam2", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(b, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(10.0, muted_answered, r0));
    int aon = -1, an = -1, von = -1, vn = -1;
    EQ(tacky_media_test_tracks(a, &aon, &an, &von, &vn), TACKY_MEDIA_OK);
    printf("  muted: after the peer's lines: audio %d of %d on, video %d of %d on\n", aon, an, von, vn);
    EQ(an, 2);
    EQ(aon, 0);
    EQ(vn, 1);
    EQ(von, 0);

    const char *vtrack = NULL;
    for (int i = r0; i < g_nrec && !vtrack; i++)
        if (g_rec[i].s == &A && g_rec[i].type == TACKY_MEDIA_EV_TRACK && strcmp(g_rec[i].pc, "muted") == 0 &&
            g_rec[i].i1 == TACKY_MEDIA_VIDEO)
            vtrack = g_rec[i].a;
    CHECK(vtrack);
    EQ(tacky_media_set_video_enabled(a, 1), TACKY_MEDIA_OK);
    EQ(tacky_media_test_tracks(a, &aon, &an, &von, &vn), TACKY_MEDIA_OK);
    EQ(von, 0);
    EQ(tacky_media_attach_video_sender(a, vtrack, "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 1.0f), TACKY_MEDIA_OK);
    EQ(tacky_media_test_tracks(a, &aon, &an, &von, &vn), TACKY_MEDIA_OK);
    printf("  muted: attached and unmuted: audio %d of %d on, video %d of %d on\n", aon, an, von, vn);
    EQ(aon, 2);
    EQ(von, 1);
    EQ(tacky_media_set_video_enabled(a, 0), TACKY_MEDIA_OK);
    EQ(tacky_media_test_tracks(a, &aon, &an, &von, &vn), TACKY_MEDIA_OK);
    EQ(von, 0);

    EQ(fatal_errors("muted", from), 0);
    EQ(tacky_media_close_preview(A.b, "muted-view"), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
}

/* A call that comes up with the microphone at 0 sends nothing of it, its
 * first frame included (libtacky #191: libwebrtc's fade of a stream that
 * starts muted let some milliseconds out). Told by the length of the Opus
 * frames: over a tone (TACKY_MEDIA_WEBRTC_TONE_AUDIO, the ctest
 * test_contract_webrtc_muted; the other runs record silence) one that holds any of it
 * is far longer than one of silence. */
static int sent_audio(int from)
{
    (void)from;
    return atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_AUDIO]) >= g_xf_want;
}
static tacky_media_pc *muted_call(const char *id, tacky_media_frame_transform_fn xf)
{
    int from = g_nrec;
    g_pc = id;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, id, &c, &a), TACKY_MEDIA_OK);
    if (xf) EQ(tacky_media_set_frame_transform(a, xf, &g_xa), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    tacky_media_audio_options o = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    o.input_volume = 0.0f;
    EQ(tacky_media_attach_audio(a, "mic", &o), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    return a;
}
static void close_both(const char *id)
{
    tacky_media_pc *a = tacky_media_peer(A.b, id), *b = tacky_media_peer(B.b, id);
    CHECK(a && b);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
}
static void t_muted_join(void)
{
    int from = g_nrec;
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    B.callee_muted = 1;
    A.route = B.route = 1;
    /* Another muted call keeps the microphone recording, as the other legs of
     * a group call do: what a new stream gets first is sound. */
    muted_call("mfirst", NULL);
    for (int k = 0; k < 3; k++) {
        toy_init(&g_xa);
        toy_init(&g_xb);
        B.xf = toy_transform;
        B.xf_ctx = &g_xb;
        tacky_media_pc *a = muted_call("mjoin", toy_transform);
        g_xf_want = 25;
        CHECK(pump(10.0, sent_audio, from));
        int muted = atomic_load(&g_xa.loud), peer = atomic_load(&g_xb.loud);
        EQ(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 1.0f), TACKY_MEDIA_OK);
        g_xf_want = atomic_load(&g_xa.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_AUDIO]) + 25;
        CHECK(pump(10.0, sent_audio, from));
        int heard = atomic_load(&g_xa.loud);
        printf("  muted_join: the longest Opus frame: muted %d and %d bytes, then unmuted %d\n", muted, peer, heard);
        if (getenv("TACKY_MEDIA_WEBRTC_TONE_AUDIO")) {
            CHECK(muted <= 40 && peer <= 40);
            CHECK(heard > 60);
        }
        close_both("mjoin");
    }
    close_both("mfirst");
    EQ(fatal_errors("mjoin", from), 0);
    A.route = B.route = 0;
    B.xf = NULL;
    B.callee_muted = 0;
}

/* A caller with no microphone offers a line it only listens on: the one who
 * answers is told of the track as ever, opens the audio on it, and is heard. */
static int peer_sent_audio(int from)
{
    (void)from;
    return atomic_load(&g_xb.frames[TACKY_MEDIA_FRAME_SEND][TACKY_MEDIA_AUDIO]) >= g_xf_want;
}
static void t_listener(void)
{
    int from = g_nrec;
    g_pc = "listener";
    toy_init(&g_xa);
    toy_init(&g_xb);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    B.xf = toy_transform;
    B.xf_ctx = &g_xb;
    A.route = B.route = 1;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "listener", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_set_frame_transform(a, toy_transform, &g_xa), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_RECVONLY), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    rec *offer = find(&A, "listener", TACKY_MEDIA_EV_LOCAL_DESCRIPTION, from);
    CHECK(offer && sdp_count(offer->text, "a=recvonly") == 1);
    EQ(count(&B, "listener", TACKY_MEDIA_EV_TRACK, from), 1);
    g_xf_want = 25;
    CHECK(pump(10.0, peer_sent_audio, from));
    int heard = atomic_load(&g_xb.loud);
    printf("  listener: the longest Opus frame sent to it: %d bytes\n", heard);
    if (getenv("TACKY_MEDIA_WEBRTC_TONE_AUDIO")) CHECK(heard > 60);
    close_both("listener");
    EQ(fatal_errors("listener", from), 0);
    A.route = B.route = 0;
    B.xf = NULL;
}

/* audio_resume: the device module's side that stops by itself (Windows
 * after a resume: the render thread ended, Playing() still true) comes back
 * by itself (src/audio_watch.cc), quietly when a first restart heals it,
 * said once as deviceLost when the endpoint takes longer to come back. */
static int g_aside;
static uint64_t g_amark;
static int audio_flows(int from)
{
    (void)from;
    tacky_media_test_audio_side s;
    if (tacky_media_test_audio(g_aside, &s) != TACKY_MEDIA_OK) return 0;
    return s.wanted && s.beats > g_amark + 50;   /* half a second of callbacks */
}
static int losts(side *sd, const char *pc, tacky_media_device_kind kind, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++) {
        rec *r = &g_rec[i];
        if (r->s == sd && r->type == TACKY_MEDIA_EV_DEVICE_LOST && strcmp(r->pc, pc) == 0 && r->i1 == (int)kind)
            n++;
    }
    return n;
}
static int a_heard_lost(int from) { return losts(&A, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, from) > 0; }

static uint64_t audio_beats(int capture, tacky_media_test_audio_side *s)
{
    EQ(tacky_media_test_audio(capture, s), TACKY_MEDIA_OK);
    return s->beats;
}

static void t_audio_resume(void)
{
    int from = g_nrec;
    g_pc = "resume";
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "resume", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(20.0, both_up, from));
    tacky_media_pc *bp = tacky_media_peer(B.b, "resume");
    CHECK(bp);
    tacky_media_test_audio_side s;
    for (g_aside = 0; g_aside < 2; g_aside++) {
        g_amark = audio_beats(g_aside, &s);
        CHECK(s.wanted && s.running);
        CHECK(pump(5.0, audio_flows, from));
    }

    /* The watch off, as before: the dead device stays dead, the module
     * saying all along that it plays. */
    tacky_media_test_audio_watch(-1);
    tacky_media_test_audio_fault(0, 1, 0);
    settle(0.3);
    uint64_t mark = audio_beats(0, &s);
    settle(1.5);
    EQ(audio_beats(0, &s), mark);
    CHECK(s.wanted && s.running);
    printf("  audio_resume: unwatched, the playout stays silent (%llu callbacks)\n", (unsigned long long)mark);

    /* Watched: back by itself at the first restart, nothing said. */
    int restarts = s.restarts;
    int r0 = g_nrec;
    tacky_media_test_audio_watch(400);
    g_aside = 0;
    g_amark = mark;
    CHECK(pump(5.0, audio_flows, r0));
    audio_beats(0, &s);
    EQ(s.restarts, restarts + 1);
    EQ(losts(&A, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, r0), 0);
    printf("  audio_resume: watched, the playout restarted once and plays\n");

    /* The endpoint back only at the fourth init: said lost once, on every
     * pc with audio, and the sound back by itself after. */
    int r1 = g_nrec;
    restarts = s.restarts;
    tacky_media_test_audio_fault(0, 1, 3);
    settle(0.3);
    g_amark = audio_beats(0, &s);
    CHECK(pump(10.0, a_heard_lost, r1));
    CHECK(pump(20.0, audio_flows, r1));
    audio_beats(0, &s);
    printf("  audio_resume: the endpoint gone for three inits: %d restarts, lost said %d/%d (A/B)\n",
           s.restarts - restarts, losts(&A, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, r1),
           losts(&B, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, r1));
    EQ(s.restarts - restarts, 4);
    EQ(losts(&A, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, r1), 1);
    EQ(losts(&B, "resume", TACKY_MEDIA_DEVICE_PLAYBACK, r1), 1);
    rec *l = find(&A, "resume", TACKY_MEDIA_EV_DEVICE_LOST, r1);
    CHECK(l && strcmp(l->a, "") == 0 && l->text && strstr(l->text, "playback"));

    /* The microphone the same. */
    int r2 = g_nrec;
    tacky_media_test_audio_fault(1, 1, 0);
    settle(0.3);
    g_aside = 1;
    g_amark = audio_beats(1, &s);
    CHECK(pump(5.0, audio_flows, r2));
    EQ(losts(&A, "resume", TACKY_MEDIA_DEVICE_CAPTURE, r2), 0);
    printf("  audio_resume: the recording restarted and records\n");

    tacky_media_test_audio_watch(0);
    EQ(fatal_errors("resume", from), 0);
    EQ(tacky_media_close_peer(bp), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    A.route = B.route = 0;
}

/* idle: no call, no device module. A backend open (the client started)
 * holds none and nothing polls one; the device list makes one of its own
 * and drops it; a pc makes the factory's, whose watch asks nothing about a
 * side no call started; the last pc's close drops it and stops the watch,
 * and the next pc makes a fresh one. */
static void t_idle(void)
{
    int exists;
    uint64_t made0, made;
    tacky_media_test_audio_side s;
    tacky_media_test_adm(&exists, &made0);
    EQ(exists, 0);
    EQ(tacky_media_test_audio(0, &s), TACKY_MEDIA_E_FAILURE);   /* nothing watched */
    settle(0.8);                                                /* three of the watch's ticks */
    tacky_media_test_adm(&exists, &made);
    EQ(exists, 0);
    EQ(made, made0);
    EQ(tacky_media_test_audio(1, &s), TACKY_MEDIA_E_FAILURE);

    tacky_media_device *devs = NULL;
    size_t n = 0;
    EQ(tacky_media_enumerate_audio_devices(A.b, &devs, &n), TACKY_MEDIA_OK);
    CHECK(n >= 2);   /* the null module's one device each way */
    tacky_media_free(devs);
    tacky_media_test_adm(&exists, &made);
    EQ(exists, 0);
    EQ(made, made0);
    EQ(tacky_media_test_audio(0, &s), TACKY_MEDIA_E_FAILURE);

    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "idle", &c, &a), TACKY_MEDIA_OK);
    tacky_media_test_adm(&exists, &made);
    EQ(exists, 1);
    EQ(made, made0 + 1);
    settle(0.8);
    for (int side = 0; side < 2; side++) {
        EQ(tacky_media_test_audio(side, &s), TACKY_MEDIA_OK);
        EQ(s.wanted, 0);
        EQ(s.polls, 0);   /* not started: the module is not asked */
    }
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    tacky_media_test_adm(&exists, &made);
    EQ(exists, 0);
    EQ(tacky_media_test_audio(0, &s), TACKY_MEDIA_E_FAILURE);

    EQ(tacky_media_create_peer(A.b, "idle", &c, &a), TACKY_MEDIA_OK);
    tacky_media_test_adm(&exists, &made);
    EQ(exists, 1);
    EQ(made, made0 + 2);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    tacky_media_test_adm(&exists, NULL);
    EQ(exists, 0);
    printf("  idle: no device module without a pc, a fresh one per call\n");
}

/* Lines at each level, by the level they came at. */
static atomic_int g_level_lines[TACKY_MEDIA_LOG_VERBOSE + 1];
static void level_log(void *user, tacky_media_log_level level, const char *line)
{
    (void)user;
    (void)line;
    if (level >= TACKY_MEDIA_LOG_NONE && level <= TACKY_MEDIA_LOG_VERBOSE)
        atomic_fetch_add(&g_level_lines[level], 1);
}

/* quiet: libwebrtc's info is the host's debug. A host at info gets none of
 * it through a call's setup (its gathering, its device module); at debug it
 * gets those lines, as debug, never as info. */
static void t_quiet(void)
{
    static side Q = { .name = "Q" };   /* its events stay in g_rec: outlives the test */
    tacky_media_config cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.abi = TACKY_MEDIA_ABI_VERSION;
    cfg.frame_dir = g_frame_dir;
    cfg.on_event = on_event;
    cfg.user = &Q;
    cfg.on_log = level_log;
    cfg.log_level = TACKY_MEDIA_LOG_INFO;
    EQ(tacky_media_open(&cfg, &Q.b), TACKY_MEDIA_OK);
    for (int round = 0; round < 2; round++) {
        for (int i = 0; i <= TACKY_MEDIA_LOG_VERBOSE; i++) atomic_store(&g_level_lines[i], 0);
        tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
        tacky_media_pc *q;
        EQ(tacky_media_create_peer(Q.b, "quiet", &c, &q), TACKY_MEDIA_OK);
        EQ(tacky_media_add_track(q, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
        EQ(tacky_media_attach_audio(q, "mic", NULL), TACKY_MEDIA_OK);
        EQ(tacky_media_set_local_description(q, NULL, NULL), TACKY_MEDIA_OK);
        double end = now_s() + 1.0;
        while (now_s() < end) CHECK(tacky_media_poll(Q.b, 5) >= 0);
        EQ(tacky_media_close_peer(q), TACKY_MEDIA_OK);
        EQ(atomic_load(&g_level_lines[TACKY_MEDIA_LOG_INFO]), 0);
        if (round == 0) {
            EQ(atomic_load(&g_level_lines[TACKY_MEDIA_LOG_DEBUG]), 0);
            EQ(tacky_media_set_log_level(Q.b, TACKY_MEDIA_LOG_DEBUG), TACKY_MEDIA_OK);
        } else {
            CHECK(atomic_load(&g_level_lines[TACKY_MEDIA_LOG_DEBUG]) > 0);
        }
    }
    EQ(tacky_media_close(Q.b), TACKY_MEDIA_OK);
    printf("  quiet: libwebrtc's info is debug, none at info\n");
}

/* pump with A alone polled: B's events stay queued, as a host that does not
 * read leaves them. */
static int a_only(double secs, int (*done)(int), int from)
{
    double end = now_s() + secs;
    while (!done(from)) {
        if (now_s() > end) return 0;
        CHECK(tacky_media_poll(A.b, 5) >= 0);
    }
    return 1;
}

static void t_hooks(void)
{
    /* One camera for every sender: a second attach on a pc and a second
     * pc's sender open it no more; it stays open while one holds it. */
    tacky_media_test_camera_state cam;
    tacky_media_test_camera(&cam);
    EQ(cam.open, 0);
    int opens = cam.opens;
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *p, *q;
    EQ(tacky_media_create_peer(A.b, "p", &c, &p), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(p, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(p, "cam", "test"), TACKY_MEDIA_OK);
    settle(0.5);
    EQ(tacky_media_attach_video_sender(p, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_create_peer(A.b, "q", &c, &q), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(q, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(q, "cam", "test"), TACKY_MEDIA_OK);
    settle(0.5);
    tacky_media_test_camera(&cam);
    printf("  camera: open %d opens %d users %d\n", cam.open, cam.opens - opens, cam.users);
    CHECK(cam.open == 1 && cam.opens == opens + 1 && cam.users == 2);
    EQ(tacky_media_close_peer(p), TACKY_MEDIA_OK);
    uint64_t before, after, incoming;
    EQ(tacky_media_test_streams(p, &before, &incoming), TACKY_MEDIA_E_CLOSED);
    EQ(tacky_media_test_streams(q, &before, &incoming), TACKY_MEDIA_OK);
    settle(0.5);
    EQ(tacky_media_test_streams(q, &after, &incoming), TACKY_MEDIA_OK);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 1 && cam.users == 1 && after > before);   /* alive for q */
    EQ(tacky_media_close_peer(q), TACKY_MEDIA_OK);
    tacky_media_test_camera(&cam);
    CHECK(cam.open == 0 && cam.users == 0);

    /* The receive cap: past it B hears an unbroken prefix of the stream,
     * then error op dataChannel fatal 1, then its channel closed. */
    int64_t cap = 1 << 20;
    EQ(tacky_media_test_recv_cap(cap), cap);
    int from = g_nrec;
    tacky_media_pc *a = flood_pair(from);
    static uint8_t m[TACKY_MEDIA_DATA_CHUNK];
    for (uint32_t k = 0; k < 256; k++) {   /* 4 MiB, B not polled */
        flood_fill(m, k);
        EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
        CHECK(tacky_media_poll(A.b, 0) >= 0);
    }
    usleep(1000 * 1000);
    CHECK(pump(10.0, b_closed_flood, from));
    rec *e = NULL;
    for (int i = from; i < g_nrec && !e; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0) e = &g_rec[i];
    printf("  recv cap: B took %d of 256, then: %s\n", g_flood_next, e ? e->text : "(no error)");
    CHECK(e && strcmp(e->a, "dataChannel") == 0 && e->i1 == 1 && strstr(e->text, "receive queue over 1048576 bytes"));
    CHECK(g_flood_next > 0 && g_flood_next < 256 && g_flood_bad == 0);
    CHECK(count(&B, "flood", TACKY_MEDIA_EV_DATA_MESSAGE, (int)(e - g_rec)) == 0);   /* nothing after it */
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "flood")), TACKY_MEDIA_OK);
    EQ(tacky_media_test_recv_cap(0), tacky_media_test_recv_cap(-1));
    CHECK(tacky_media_test_recv_cap(-1) > cap);

    /* The cap is the pc's, not each channel's: three quarters of it on one
     * channel, that channel closed and another opened, three quarters more
     * on the new one, B polled by nobody all along -- B trips. With a
     * budget per channel each started from nothing and B queued it all. */
    EQ(tacky_media_test_recv_cap(cap), cap);
    from = g_nrec;
    a = flood_pair(from);
    uint32_t k = 0;
    for (; k < 48; k++) {   /* 768 KiB */
        flood_fill(m, k);
        EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
        CHECK(tacky_media_poll(A.b, 0) >= 0);
    }
    int mark = g_nrec;
    EQ(tacky_media_close_data(a), TACKY_MEDIA_OK);
    CHECK(a_only(10.0, a_flood_closed, mark));
    mark = g_nrec;
    EQ(tacky_media_open_data_channel(a, "again"), TACKY_MEDIA_OK);
    CHECK(a_only(10.0, a_flood_open, mark));
    for (; k < 96; k++) {   /* 768 KiB more, on the new channel */
        flood_fill(m, k);
        EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
        CHECK(tacky_media_poll(A.b, 0) >= 0);
    }
    usleep(1000 * 1000);
    settle(2.0);
    e = NULL;
    for (int i = from; i < g_nrec && !e; i++)
        if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0) e = &g_rec[i];
    printf("  recv cap across channels: B took %d of 96, then: %s\n", g_flood_next, e ? e->text : "(no error)");
    CHECK(e && strcmp(e->a, "dataChannel") == 0 && e->i1 == 1 && strstr(e->text, "receive queue over 1048576 bytes"));
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(tacky_media_peer(B.b, "flood")), TACKY_MEDIA_OK);
    EQ(tacky_media_test_recv_cap(0), tacky_media_test_recv_cap(-1));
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
static void flood_send(tacky_media_pc *a, uint32_t *sent, uint32_t upto, double secs)
{
    static uint8_t m[TACKY_MEDIA_DATA_CHUNK];
    double last = now_s();
    do {
        while (*sent < upto && g_flood_outstanding + sizeof(m) <= TACKY_MEDIA_DATA_WINDOW) {
            flood_fill(m, (*sent)++);
            EQ(tacky_media_send_data(a, m, sizeof(m)), TACKY_MEDIA_OK);
            g_flood_outstanding += sizeof(m);
            last = now_s();
        }
        CHECK(tacky_media_poll(A.b, secs > 0 ? 5 : 0) >= 0);
    } while (*sent < upto && now_s() - last < secs);
}

static int flood_errors(side *s, int fatal, int from)
{
    int n = 0;
    for (int i = from; i < g_nrec; i++)
        if (g_rec[i].s == s && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0 &&
            g_rec[i].i1 == fatal) n++;
    return n;
}

/* B polls (and A, sending what is left) until B has `want`, B's channel
 * closes (since record `from`) or `secs` pass. */
static void flood_drain(tacky_media_pc *a, uint32_t *sent, uint32_t upto, int want, double secs, int from)
{
    double end = now_s() + secs;
    while (g_flood_next < want && now_s() < end && !b_closed_flood(from)) {
        flood_send(a, sent, upto, 0);
        CHECK(tacky_media_poll(B.b, 5) >= 0);
    }
}

static void t_flood(void)
{
    int from = g_nrec;
    int bp = tacky_media_capability(A.b, TACKY_MEDIA_CAP_DATA_BACKPRESSURE);
    CHECK(bp == 0 || bp == 1);
    tacky_media_pc *a = flood_pair(from);
    tacky_media_pc *b = tacky_media_peer(B.b, "flood");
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
    EQ(tacky_media_buffered_amount(a, &buffered), TACKY_MEDIA_OK);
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
        tacky_media_stats s;
        EQ(tacky_media_pc_stats(b, &s, sizeof(s)), TACKY_MEDIA_OK);
        CHECK(s.data_open);
    } else {
        /* Past the backend's queue: an unbroken prefix, one fatal error,
         * the channel closed, nothing after. */
        CHECK(pump(15.0, b_closed_flood, mark));
        settle(0.3);
        rec *e = NULL;
        for (int i = mark; i < g_nrec && !e; i++)
            if (g_rec[i].s == &B && g_rec[i].type == TACKY_MEDIA_EV_ERROR && strcmp(g_rec[i].pc, "flood") == 0)
                e = &g_rec[i];
        printf("  flood: B received %d of %d, %d damaged, then: %s\n", g_flood_next, FLOOD_MSGS, g_flood_bad,
               e ? e->text : "(no error)");
        CHECK(e && strcmp(e->a, "dataChannel") == 0 && e->i1 == 1);
        EQ(flood_errors(&B, 1, mark), 1);
        EQ(flood_errors(&B, 0, mark), 0);
        EQ(flood_errors(&A, 1, mark), 0);   /* A's late sends: advisory sendData only */
        CHECK(g_flood_next > FLOOD_SMALL && g_flood_next < FLOOD_MSGS && g_flood_bad == 0);
        int ei = (int)(e - g_rec);
        EQ(count(&B, "flood", TACKY_MEDIA_EV_DATA_MESSAGE, ei), 0);
        rec *closed = find_last(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, ei);
        CHECK(closed && closed->i1 == TACKY_MEDIA_DATA_CLOSED);
        EQ(count(&B, "flood", TACKY_MEDIA_EV_DATA_CHANNEL, ei), 1);
    }
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
}

/* ------------------------------------------------------------------ */
/* exit                                                                 */
/* ------------------------------------------------------------------ */

#define EXIT_CHILD "--exit-with-a-backend-open"

/* The child: a backend, a pc with its devices and an offer on the way,
 * never closed; then exit(), with the engines' threads running. */
static int exit_child(void)
{
    open_backend(&A);
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "exit", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_audio(a, "mic", NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_attach_video_sender(a, "cam", "test"), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    double end = now_s() + 0.5;
    while (now_s() < end) CHECK(tacky_media_poll(A.b, 10) >= 0);
    exit(0);
}

static void t_exit(void)
{
    pid_t pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        execl("/proc/self/exe", "test_contract", EXIT_CHILD, g_frame_dir, (char *)NULL);
        _exit(127);
    }
    int status = 0;
    pid_t got = 0;
    for (double end = now_s() + 30; (got = waitpid(pid, &status, WNOHANG)) == 0 && now_s() < end; )
        usleep(20 * 1000);
    if (got == 0) { kill(pid, SIGKILL); waitpid(pid, &status, 0); }
    printf("  exit: the child %s\n", got == 0 ? "hung at exit" :
           WIFEXITED(status) ? "exited" : "was killed by a signal");
    CHECK(got == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

/* ------------------------------------------------------------------ */
/* logsink                                                              */
/* ------------------------------------------------------------------ */

static atomic_int g_sink_lines[3];

static void count_log(void *user, tacky_media_log_level level, const char *line)
{
    (void)level;
    (void)line;
    atomic_fetch_add((atomic_int *)user, 1);
}

static void open_logging(side *s, int i)
{
    tacky_media_config c;
    memset(&c, 0, sizeof(c));
    c.abi = TACKY_MEDIA_ABI_VERSION;
    c.frame_dir = g_frame_dir;
    c.on_event = on_event;
    c.user = s;
    c.on_log = count_log;
    c.log_user = &g_sink_lines[i];
    c.log_level = TACKY_MEDIA_LOG_DEBUG;
    EQ(tacky_media_open(&c, &s->b), TACKY_MEDIA_OK);
}

/* Lines from the engines: a pc made, its offer and its gathering. */
static void some_lines(void)
{
    for (int i = 0; i < 3; i++) atomic_store(&g_sink_lines[i], 0);
    tacky_media_peer_config c = local_cfg(0, TACKY_MEDIA_ROLE_OFFERER);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "ls", &c, &a), TACKY_MEDIA_OK);
    EQ(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    settle(1.0);
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    settle(0.2);
}

static void t_logsink(void)
{
    side L0 = { .name = "L0" }, L1 = { .name = "L1" }, L2 = { .name = "L2" };
    open_logging(&L0, 0);
    open_logging(&L1, 1);              /* the newest: it holds the sink */
    EQ(tacky_media_close(L1.b), TACKY_MEDIA_OK);
    some_lines();
    CHECK(atomic_load(&g_sink_lines[0]) > 0);   /* handed to L0, not silenced */
    EQ(atomic_load(&g_sink_lines[1]), 0);
    open_logging(&L2, 2);              /* L2 holds it now */
    EQ(tacky_media_set_log_level(L0.b, TACKY_MEDIA_LOG_DEBUG), TACKY_MEDIA_OK);
    some_lines();
    CHECK(atomic_load(&g_sink_lines[0]) > 0);   /* L0 took it back */
    EQ(atomic_load(&g_sink_lines[2]), 0);
    EQ(tacky_media_close(L2.b), TACKY_MEDIA_OK);
    EQ(tacky_media_close(L0.b), TACKY_MEDIA_OK);
    printf("  logsink: the sink passed on at close and taken by set_log_level\n");
}

/* refused: a data pc's channel to a pc of the peer's made without data (a
 * call's) is refused there: the opener hears it closed, and the other host
 * is told nothing. A call's pc reads no channel, and one left to the engine
 * filled (libdatachannel: a pool thread blocked for good) or was queued for
 * a host that reads none (libwebrtc). */
static int refused_closed(int from)
{
    rec *r = find_last(&A, "nodata", TACKY_MEDIA_EV_DATA_CHANNEL, from);
    return r && r->i1 == TACKY_MEDIA_DATA_CLOSED;
}

static void t_refused(void)
{
    int from = g_nrec;
    tacky_media_peer_config c = local_cfg(1, TACKY_MEDIA_ROLE_AUTO);
    tacky_media_pc *a;
    EQ(tacky_media_create_peer(A.b, "nodata", &c, &a), TACKY_MEDIA_OK);
    B.callee = local_cfg(0, TACKY_MEDIA_ROLE_AUTO);
    A.route = B.route = 1;
    EQ(tacky_media_open_data_channel(a, NULL), TACKY_MEDIA_OK);
    EQ(tacky_media_set_local_description(a, NULL, NULL), TACKY_MEDIA_OK);
    CHECK(pump(15.0, refused_closed, from));
    settle(0.3);
    EQ(count(&B, "nodata", TACKY_MEDIA_EV_DATA_CHANNEL, from), 0);
    EQ(count(&B, "nodata", TACKY_MEDIA_EV_DATA_MESSAGE, from), 0);
    A.route = B.route = 0;
    EQ(tacky_media_close_peer(a), TACKY_MEDIA_OK);
    tacky_media_pc *b = tacky_media_peer(B.b, "nodata");
    CHECK(b);
    EQ(tacky_media_close_peer(b), TACKY_MEDIA_OK);
}

/* Each test in order; `test_contract name...` runs only those (after open
 * and caps, which every other one needs). */
static const struct { const char *name; void (*fn)(void); } tests[] = {
#ifdef TEST_WEBRTC_HOOKS
    { "idle", t_idle }, { "quiet", t_quiet },
#endif
    { "handles", t_handles }, { "preview", t_preview }, { "ice", t_ice }, { "relay", t_relay },
    { "certificate", t_certificate },
    { "call", t_call }, { "transform", t_transform }, { "multi", t_multi }, { "codecs", t_codecs },
    { "glare", t_glare }, { "repeat", t_repeat }, { "redact", t_redact }, { "logsink", t_logsink },
    { "callback", t_callback }, { "refused", t_refused }, { "camera_off", t_camera_off },
#ifdef TEST_WEBRTC_HOOKS
    { "hooks", t_hooks }, { "republish", t_republish }, { "transform_close", t_transform_close },
    { "pulse", t_pulse }, { "reap", t_reap }, { "screen_stop", t_screen_stop },
    { "camera_hold", t_camera_hold }, { "screen_camera_gone", t_screen_camera_gone }, { "screen_track", t_screen_track }, { "two_shares", t_two_shares },
    { "muted", t_muted }, { "muted_join", t_muted_join },
    { "listener", t_listener },
    { "audio_resume", t_audio_resume },
#endif
    { "exit", t_exit }, { "flood", t_flood },
};

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    snprintf(g_frame_dir, sizeof(g_frame_dir), "%s/tacky-media-contract-XXXXXX",
             getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    A.peer = &B;
    B.peer = &A;
    if (argc > 2 && strcmp(argv[1], EXIT_CHILD) == 0) {   /* t_exit's child, in its frame directory */
        snprintf(g_frame_dir, sizeof(g_frame_dir), "%s", argv[2]);
        return exit_child();
    }
    CHECK(mkdtemp(g_frame_dir));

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

    EQ(tacky_media_close(A.b), TACKY_MEDIA_OK);
    EQ(tacky_media_close(B.b), TACKY_MEDIA_OK);
    for (int i = 0; i < g_nrec; i++) free(g_rec[i].text);
    rmdir(g_frame_dir);
    printf("test_contract: ok (%d events)\n", g_nrec);
    return 0;
}
