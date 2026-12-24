/* test_sound_server: a call whose sound server goes and comes back, over a
 * real one (sound_server.sh: PulseAudio's, then PipeWire's, private to the
 * test). Through the header alone, once per implementation, as
 * test_tacky_media_shared is; two backends in this process call each other,
 * so one microphone and one speaker serve the call: speech is played into
 * the microphone, sent, received, decoded and played, and the speaker's
 * monitor is recorded. Sound there is sound both ways.
 *
 *   restart    the server killed for a second, three times in one call: the
 *              call stays up, the video goes on, no call of ours waits, and
 *              the sound is back within seconds of the server
 *   away       killed for longer than any backoff's start
 *   chosen     the devices picked are used again; not there any more, the
 *              defaults are, said as deviceFallback
 *   switch     devices picked while the server is away are the ones used,
 *              and the server going at the very moment of a switch
 *   unlisted   an id from before this process, picked with no list asked for,
 *              is the same device after a restart that orders them anew; one
 *              picked without a server, which could be any device, is not
 *              taken: the default, said as deviceFallback
 *   level      a mute and the microphone's level hold across a restart, and
 *              so does a level set while the server is away
 *   late       the server is away when the call begins, and goes as it rings
 *   hung       a socket that takes connections and never answers, then the
 *              server; and a hang-up while it does not answer
 *   frozen     a server that comes back, answers and freezes, hung up on
 *   hangup     hang-ups at every point of a restart, a new call after each
 *
 * unlisted, switch, late, hung and frozen are libtackymedia_webrtc's alone: the other
 * library keeps a side's old device when the one picked does not open, and
 * leaves one closed that did not open at attach (tacky_media.h, Devices).
 *
 * Every wait is bounded; a check that fails names its line and exits 1. */
#define _GNU_SOURCE
#include "tacky_media.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define CHECK(c) do { if (!(c)) { \
    fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)
#define OK(c) do { int _rc = (c); if (_rc != TACKY_MEDIA_OK) { \
    fprintf(stderr, "%s:%d: %s: %s\n", __FILE__, __LINE__, #c, tacky_media_strerror(_rc)); exit(1); } } while (0)

/* How long the sound may take to be back once the server is: "a few
 * seconds", with room for a loaded machine. */
static double g_patience = 8.0;
static double g_slow = 1.0;   /* SOUND_SLOW, under valgrind: every bound this much longer */
static int g_verbose;

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

/* -- the server ------------------------------------------------------- */

static void ctl(const char *what)
{
    char cmd[512];
    snprintf(cmd, sizeof(cmd), "\"$SOUND_CTL\" %s", what);
    CHECK(system(cmd) == 0);
}

static void ask(const char *what, char *out, size_t size)
{
    char cmd[512];
    snprintf(cmd, sizeof(cmd), "\"$SOUND_CTL\" %s", what);
    FILE *p = popen(cmd, "r");
    CHECK(p);
    if (!fgets(out, (int)size, p)) out[0] = 0;
    pclose(p);
    out[strcspn(out, "\n")] = 0;
}

/* Speech as an echo canceller and a noise suppressor know it: syllables of
 * many pitches and lengths, with pauses, never repeating within a minute. */
static void make_voice(void)
{
    char path[512];
    snprintf(path, sizeof(path), "%s/voice.raw", getenv("SOUND_DIR"));
    FILE *f = fopen(path, "wb");
    CHECK(f);
    unsigned r = 1;
    double phase = 0;
    for (long n = 0; n < 60L * 48000;) {
        r = r * 1103515245u + 12345u;
        int len = 4800 + (int)((r >> 8) % 7200), pause = (r >> 4) % 4 == 0 ? 4800 : 960;
        double hz = 110.0 + (r >> 16) % 180, form = 3 + (r >> 20) % 12;
        for (int i = 0; i < len + pause; i++, n++) {
            double s = 0, env = i < len ? sin(M_PI * i / len) : 0;
            phase += 2 * M_PI * hz * (1 + 0.1 * i / len) / 48000;
            for (int h = 1; h <= 20; h++) s += sin(h * phase) / (1 + fabs(h - form));
            int16_t v = (int16_t)(6000 * env * s);
            fwrite(&v, 2, 1, f);
        }
    }
    CHECK(fclose(f) == 0);
}

/* -- the call --------------------------------------------------------- */

typedef struct side { const char *name; tacky_media_backend *b; struct side *peer; } side;
static side A = { .name = "A" }, B = { .name = "B" };
static int g_up, g_down, g_lost, g_fallback, g_auto_answer, g_webrtc, g_video;

static void on_event(void *user, const tacky_media_event *ev)
{
    side *s = user;
    tacky_media_pc *o = tacky_media_peer(s->peer->b, ev->pc);
    switch (ev->type) {
    case TACKY_MEDIA_EV_LOCAL_DESCRIPTION: {
        const char *type = ev->u.local_description.sdp_type;
        if (!o) {
            tacky_media_peer_config c = { .role = TACKY_MEDIA_ROLE_AUTO };
            OK(tacky_media_create_peer(s->peer->b, ev->pc, &c, &o));
        }
        OK(tacky_media_set_remote_description(o, ev->u.local_description.sdp, type));
        if (strcmp(type, "offer") == 0 && !g_auto_answer) OK(tacky_media_set_local_description(o, NULL, "answer"));
        break;
    }
    case TACKY_MEDIA_EV_ICE_CANDIDATE:
        if (o) tacky_media_add_remote_candidate(o, ev->u.ice_candidate.candidate, ev->u.ice_candidate.mid);
        break;
    case TACKY_MEDIA_EV_TRACK:
        if (ev->u.track.kind == TACKY_MEDIA_AUDIO) OK(tacky_media_attach_audio(ev->peer, ev->u.track.track, NULL));
        else OK(tacky_media_attach_video_receiver(ev->peer, ev->u.track.track));
        break;
    case TACKY_MEDIA_EV_CONNECTION_STATE:
        if (ev->u.connection_state.state == TACKY_MEDIA_CONN_CONNECTED) g_up++;
        else if (ev->u.connection_state.state != TACKY_MEDIA_CONN_CONNECTING) g_down++;
        break;
    case TACKY_MEDIA_EV_DEVICE_LOST:
        if (s == &A) g_lost |= 1 << ev->u.device_lost.kind;
        printf("    %s: device lost: %s\n", s->name, ev->u.device_lost.reason);
        break;
    case TACKY_MEDIA_EV_DEVICE_FALLBACK:
        if (s == &A) g_fallback |= 1 << ev->u.device_fallback.kind;
        printf("    %s: device fallback: %s: %s\n", s->name, ev->u.device_fallback.id, ev->u.device_fallback.reason);
        break;
    case TACKY_MEDIA_EV_ERROR:
        printf("    %s: error %s fatal %d: %s\n", s->name, ev->u.error.op, ev->u.error.fatal, ev->u.error.reason);
        CHECK(!ev->u.error.fatal);
        break;
    default:
        break;
    }
}

static void on_log(void *user, tacky_media_log_level level, const char *line)
{
    (void)user;
    (void)level;
    if (g_verbose || strstr(line, "tacky-media")) fprintf(stderr, "      [%.3f] %s\n", now_s(), line);
}

static void settle(double secs)
{
    for (double end = now_s() + secs; now_s() < end;) {
        CHECK(tacky_media_poll(A.b, 5) >= 0);
        CHECK(tacky_media_poll(B.b, 5) >= 0);
    }
}

#define BOTH ((1 << TACKY_MEDIA_DEVICE_CAPTURE) | (1 << TACKY_MEDIA_DEVICE_PLAYBACK))
static char g_id[16];
static int g_calls;

static tacky_media_pc *ring(void)
{
    snprintf(g_id, sizeof(g_id), "call%d", ++g_calls);
    g_up = g_down = g_lost = g_fallback = 0;
    tacky_media_peer_config c = { .role = TACKY_MEDIA_ROLE_OFFERER };
    tacky_media_pc *a;
    OK(tacky_media_create_peer(A.b, g_id, &c, &a));
    OK(tacky_media_add_track(a, "mic", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV));
    OK(tacky_media_attach_audio(a, "mic", NULL));
    if (g_video) {
        OK(tacky_media_add_track(a, "cam", TACKY_MEDIA_VIDEO, TACKY_MEDIA_SENDRECV));
        OK(tacky_media_attach_video_sender(a, "cam", "test"));
    }
    return a;
}

static void answer(tacky_media_pc *a)
{
    OK(tacky_media_set_local_description(a, NULL, NULL));
    for (double end = now_s() + 20 * g_slow; g_up < 2; settle(0.05)) CHECK(now_s() < end);
}

static tacky_media_pc *call(void)
{
    tacky_media_pc *a = ring();
    answer(a);
    return a;
}

/* Both sides, timed: a hang-up waits for nobody. */
static void hang_up(void)
{
    double t0 = now_s();
    OK(tacky_media_close_peer(tacky_media_peer(A.b, g_id)));
    tacky_media_pc *b = tacky_media_peer(B.b, g_id);
    if (b) OK(tacky_media_close_peer(b));
    double took = now_s() - t0;
    if (took > 0.5) printf("    the hang-up took %.3f s\n", took);
    CHECK(took < 2.0 * g_slow);
}

static tacky_media_stats stats(tacky_media_pc *pc)
{
    tacky_media_stats st;
    double t0 = now_s();
    memset(&st, 0, sizeof(st));
    OK(tacky_media_pc_stats(pc, &st, sizeof(st)));
    CHECK(now_s() - t0 < 2.0 * g_slow);
    return st;
}

/* The loudness, RMS of full scale, of half a second of a speaker's monitor. */
static double loudness(const char *sink)
{
    char cmd[256];
    static int16_t pcm[24000];
    snprintf(cmd, sizeof(cmd), "timeout 5 parec -d %s.monitor --raw --format=s16le --rate=48000 --channels=1 "
             "--latency-msec=20 2>/dev/null", sink);
    FILE *p = popen(cmd, "r");
    CHECK(p);
    size_t n = fread(pcm, 2, 24000, p);
    pclose(p);
    double e = 0;
    for (size_t i = 0; i < n; i++) e += (double)pcm[i] * pcm[i];
    return n ? sqrt(e / (double)n) / 32768 : 0;
}

/* Sound on the speaker `sink`, both sides running, within g_patience. */
static void heard(tacky_media_pc *a, const char *sink)
{
    double t0 = now_s(), l = 0;
    for (;;) {
        settle(0.1);
        l = loudness(sink);
        tacky_media_stats st = stats(a);
        if (l > 0.003 && st.audio_capture && st.audio_playback) break;
        if (g_verbose)
            printf("    %.1f s: loudness %.4f capture %d playback %d\n", now_s() - t0, l, st.audio_capture,
                   st.audio_playback);
        if (now_s() - t0 < g_patience) continue;
        fprintf(stderr, "    nothing heard on %s in %.1f s (loudness %.4f, capture %d, playback %d)\n", sink,
                now_s() - t0, l, st.audio_capture, st.audio_playback);
        exit(1);
    }
    printf("    heard on %s within %.1f s\n", sink, now_s() - t0);
}

static void where_is(const char *want)
{
    char got[128];
    for (int i = 0; i < 10; i++) {
        ask("where", got, sizeof(got));
        if (strcmp(got, want) == 0) return;
        settle(0.2);
    }
    fprintf(stderr, "    the call is on \"%s\", want \"%s\"\n", got, want);
    exit(1);
}

/* -- the cases -------------------------------------------------------- */

static void t_restart(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    heard(a, "spk");
    for (int i = 0; i < 3; i++) {
        tacky_media_stats was = stats(a);
        ctl("stop");
        double worst = 0;
        for (double t0 = now_s(); now_s() - t0 < 1.0; settle(0.05)) {
            double t = now_s();
            OK(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_PLAYBACK, 0.9f));
            worst = fmax(worst, now_s() - t);
        }
        printf("    no server: %.3f s the longest call of ours\n", worst);
        CHECK(worst < 1.0 * g_slow);
        if (g_video) CHECK(stats(a).video_frames_received - was.video_frames_received > 5);
        ctl("start");
        heard(a, "spk");
        where_is("spk mic");
    }
    CHECK(g_down == 0);
    hang_up();
    ctl("stop");
}

static void t_away(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    heard(a, "spk");
    ctl("stop");
    settle(15);
    CHECK(g_lost == BOTH && !stats(a).audio_capture && !stats(a).audio_playback);
    ctl("start");
    heard(a, "spk");
    CHECK(g_down == 0);
    hang_up();
    ctl("stop");
}

/* The devices of both sides, which libtackymedia opens for each of its own. */
static void pick(tacky_media_pc *a, const char *spk, const char *mic)
{
    double t0 = now_s();
    tacky_media_pc *both[] = { a, tacky_media_peer(B.b, g_id) };
    for (int i = 0; i < 2; i++) {
        OK(tacky_media_set_audio_device(both[i], TACKY_MEDIA_DEVICE_PLAYBACK, spk));
        OK(tacky_media_set_audio_device(both[i], TACKY_MEDIA_DEVICE_CAPTURE, mic));
    }
    double took = now_s() - t0;
    if (took > 0.5) printf("    the switch took %.3f s\n", took);
    CHECK(took < 3.0 * g_slow);
}

static void t_chosen(void)
{
    char id[2][256] = { "", "" };
    ctl("start");
    tacky_media_device *d;
    size_t n;
    OK(tacky_media_enumerate_audio_devices(A.b, &d, &n));
    for (size_t i = 0; i < n; i++) {
        if (strcmp(d[i].name, "Speaker2") == 0) snprintf(id[0], 256, "%s", d[i].id);
        if (strcmp(d[i].name, "Microphone2") == 0) snprintf(id[1], 256, "%s", d[i].id);
    }
    tacky_media_free(d);
    CHECK(id[0][0] && id[1][0]);
    tacky_media_pc *a = call();
    pick(a, id[0], id[1]);
    heard(a, "spk2");
    where_is("spk2 mic2");
    /* In another order: an id may be no more than a place in the list. */
    ctl("stop");
    settle(1);
    ctl("start swapped");
    heard(a, "spk2");
    where_is("spk2 mic2");
    CHECK(g_fallback == 0);
    /* Both gone with the next one. */
    ctl("stop");
    settle(1);
    ctl("start one");
    heard(a, "spk");
    where_is("spk mic");
    settle(0.5);
    /* PipeWire plays a stream for a device it does not have on the default
     * and says nothing, nor then does libtackymedia, which asks by name. */
    if (g_webrtc) CHECK(g_fallback == BOTH);
    hang_up();
    ctl("stop");
}

/* The ids are places in the list: 0 the default, then ours as made. */
static void t_unlisted(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    /* The second microphone by its place: 0 the default, mic, mic2. */
    OK(tacky_media_set_audio_device(a, TACKY_MEDIA_DEVICE_CAPTURE, "2"));
    heard(a, "spk");
    where_is("spk mic2");
    ctl("stop");
    settle(1);
    ctl("start swapped");
    heard(a, "spk");
    where_is("spk mic2");
    settle(0.5);
    CHECK(g_fallback == 0);
    ctl("stop");
    settle(1);
    OK(tacky_media_set_audio_device(a, TACKY_MEDIA_DEVICE_CAPTURE, "1"));
    ctl("start swapped");
    heard(a, "spk");
    where_is("spk mic");
    settle(0.5);
    CHECK(g_fallback == 1 << TACKY_MEDIA_DEVICE_CAPTURE);
    hang_up();
    ctl("stop");
}

static void t_switch(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    heard(a, "spk");
    ctl("stop");
    settle(0.6);
    pick(a, "Speaker2", "Microphone2");
    ctl("start");
    heard(a, "spk2");
    where_is("spk2 mic2");
    CHECK(g_fallback == 0);
    for (int i = 0; i < 6; i++) {
        char cmd[128];
        snprintf(cmd, sizeof(cmd), "sleep 0.0%d; \"$SOUND_CTL\" stop", i * 9 % 10);
        FILE *p = popen(cmd, "r");
        CHECK(p);
        pick(a, i % 2 ? "Speaker2" : "Speaker", i % 2 ? "Microphone2" : "Microphone");
        CHECK(pclose(p) == 0);
        settle(0.5);
        ctl("start");
        heard(a, i % 2 ? "spk2" : "spk");
        where_is(i % 2 ? "spk2 mic2" : "spk mic");
    }
    hang_up();
    ctl("stop");
}

static void level_is(int want)
{
    char got[32] = "";
    for (int i = 0; i < 20; i++) {
        ask("mic-level", got, sizeof(got));
        if (abs(atoi(got) - want) <= 1) return;
        settle(0.2);
    }
    fprintf(stderr, "    the microphone is at \"%s\" %%, want %d\n", got, want);
    exit(1);
}

/* The microphone's volume on both sides: both send it. */
static void mic_volume(tacky_media_pc *a, float v)
{
    double t0 = now_s();
    OK(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, v));
    OK(tacky_media_set_audio_volume(tacky_media_peer(B.b, g_id), TACKY_MEDIA_DEVICE_CAPTURE, v));
    CHECK(now_s() - t0 < 1.0 * g_slow);
}

static void t_level(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    heard(a, "spk");
    mic_volume(a, 0.6f);
    if (g_webrtc) level_is(60);   /* libtackymedia's level is its own, not the source's */
    mic_volume(a, 0.0f);
    ctl("stop");
    settle(1);
    ctl("start");
    /* Muted still: the devices run, and nothing is heard. */
    double t0 = now_s();
    for (tacky_media_stats st = stats(a); !st.audio_capture || !st.audio_playback; st = stats(a)) {
        CHECK(now_s() - t0 < g_patience);
        settle(0.1);
    }
    if (g_webrtc) level_is(60);
    settle(4 * g_slow);   /* PulseAudio's null sink renders 2 s ahead */
    double l = loudness("spk");
    printf("    muted: loudness %.5f\n", l);
    CHECK(l < 0.0005);
    mic_volume(a, 0.6f);
    heard(a, "spk");
    ctl("stop");
    settle(1);
    mic_volume(a, 0.8f);
    ctl("start");
    heard(a, "spk");
    if (g_webrtc) level_is(80);
    hang_up();
    ctl("stop");
}

static void t_late(void)
{
    tacky_media_pc *a = call();
    settle(2);
    ctl("start");
    heard(a, "spk");
    hang_up();
    /* Rung with the server there, answered without it. */
    a = ring();
    settle(0.5);
    ctl("stop");
    settle(0.5);
    answer(a);
    ctl("start");
    heard(a, "spk");
    hang_up();
    ctl("stop");
}

/* A sound server's socket with nobody behind it. */
static int deaf_socket(void)
{
    struct sockaddr_un u = { .sun_family = AF_UNIX };
    snprintf(u.sun_path, sizeof(u.sun_path), "%s/pulse/native", getenv("XDG_RUNTIME_DIR"));
    unlink(u.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(fd >= 0 && bind(fd, (struct sockaddr *)&u, sizeof(u)) == 0 && listen(fd, 16) == 0);
    return fd;
}

static void t_hung(void)
{
    ctl("start");
    tacky_media_pc *a = call();
    heard(a, "spk");
    ctl("stop");
    int fd = deaf_socket();
    settle(3);
    double t0 = now_s();
    OK(tacky_media_set_audio_volume(a, TACKY_MEDIA_DEVICE_CAPTURE, 0.7f));
    CHECK(now_s() - t0 < 1.0 * g_slow);
    close(fd);
    ctl("start");
    heard(a, "spk");
    ctl("stop");
    fd = deaf_socket();
    settle(1);
    hang_up();
    close(fd);
}

static void t_frozen(void)
{
    for (int i = 0; i < 6; i++) {
        ctl("start");
        call();
        settle(0.5);
        ctl("stop");
        settle(0.5);
        /* With no device to be had it is asked for them for 3 s. */
        ctl("start bare");
        settle(0.2 * i);
        ctl("freeze");
        settle(0.6);
        hang_up();
        ctl("stop");
    }
}

static void t_hangup(void)
{
    ctl("start");
    for (int i = 0; i < 24; i++) {
        call();
        settle(0.3);
        /* The hang-up from 0 to 1.2 s after the crash, the server back
         * after half a second. */
        ctl("stop");
        FILE *p = popen("sleep 0.5; \"$SOUND_CTL\" start", "r");
        CHECK(p);
        settle(0.05 * i);
        hang_up();
        CHECK(pclose(p) == 0);
    }
    settle(2);
    tacky_media_pc *a = call();
    heard(a, "spk");
    hang_up();
    ctl("stop");
}

int main(int argc, char **argv)
{
    static const struct { const char *name; void (*fn)(void); int webrtc_only; } cases[] = {
        { "unlisted", t_unlisted, 1 },   /* first: no list asked for in the process yet */
        { "restart", t_restart, 0 }, { "away", t_away, 0 }, { "chosen", t_chosen, 0 }, { "level", t_level, 0 },
        { "switch", t_switch, 1 }, { "late", t_late, 1 }, { "hung", t_hung, 1 },
        { "frozen", t_frozen, 1 }, { "hangup", t_hangup, 0 },
    };
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!getenv("SOUND_CTL") || !getenv("SOUND_DIR")) {
        fprintf(stderr, "test_sound_server: run by sound_server.sh\n");
        return 2;
    }
    g_verbose = getenv("SOUND_VERBOSE") != NULL;
    if (getenv("SOUND_SLOW")) g_slow = atof(getenv("SOUND_SLOW"));
    g_patience *= g_slow;
    make_voice();
    A.peer = &B;
    B.peer = &A;
    for (int i = 0; i < 2; i++) {
        tacky_media_config c;
        memset(&c, 0, sizeof(c));
        c.abi = TACKY_MEDIA_ABI_VERSION;
        c.on_event = on_event;
        c.on_log = on_log;
        c.log_level = g_verbose ? TACKY_MEDIA_LOG_INFO : TACKY_MEDIA_LOG_WARNING;
        c.user = i ? &B : &A;
        OK(tacky_media_open(&c, i ? &B.b : &A.b));
    }
    uint32_t caps = 0;
    OK(tacky_media_capabilities(A.b, &caps));
    g_auto_answer = (caps & TACKY_MEDIA_CAP_AUTO_ANSWER) != 0;
    /* libtackymedia_webrtc, with its synthetic camera. */
    g_webrtc = (caps & TACKY_MEDIA_CAP_MULTI_RECEIVE) != 0;
    g_video = g_webrtc && !getenv("SOUND_NO_VIDEO");   /* its encoder is all there is under valgrind */
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        int run = argc < 2;
        for (int j = 1; j < argc; j++) run |= strcmp(argv[j], cases[i].name) == 0;
        if (!run || (cases[i].webrtc_only && !g_webrtc)) continue;
        printf("  %s\n", cases[i].name);
        alarm((unsigned)(400 * g_slow));   /* a hang is a failure: the process ends */
        double t0 = now_s();
        cases[i].fn();
        printf("  %s: ok (%.1f s)\n", cases[i].name, now_s() - t0);
    }
    OK(tacky_media_close(A.b));
    OK(tacky_media_close(B.b));
    printf("test_sound_server: ok\n");
    return 0;
}
