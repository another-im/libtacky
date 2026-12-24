/* A libpulse.so.0 for one suite (test_contract's `pulse`): what libwebrtc's
 * PulseAudio device module (audio_device_pulse_linux.cc, loaded by dlopen)
 * calls, over a threaded main loop of its own, with streams that do as
 * fake_pulse_mode says. Modes, for each connect from then on:
 *   0  the stream becomes ready and audio runs both ways
 *   1  the connect is refused at once (a dead context)
 *   2  the stream is created and fails (no such source or sink, the server
 *      gone), told through its state callback as libpulse tells it
 *   3  the server is gone: every stream fails, and the context, dead, gives
 *      no operation and no stream (NULL)
 *   4  as 2, and no source or sink to ask about
 * As libpulse, it aborts on an operation that is NULL and on a volume of no
 * channels.
 * The structs are libpulse's own up to the last field the module reads. */
#define _GNU_SOURCE
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct { int format; uint32_t rate; uint8_t channels; } pa_sample_spec;
typedef struct { uint8_t channels; int map[32]; } pa_channel_map;
typedef struct { uint8_t channels; uint32_t values[32]; } pa_cvolume;
typedef struct {
    const char *user_name, *host_name, *server_version, *server_name;
    pa_sample_spec sample_spec;
    const char *default_sink_name, *default_source_name;
    uint32_t cookie;
    pa_channel_map channel_map;
} pa_server_info;
/* pa_sink_info and pa_source_info begin alike. */
typedef struct {
    const char *name;
    uint32_t index;
    const char *description;
    pa_sample_spec sample_spec;
    pa_channel_map channel_map;
    uint32_t owner_module;
    pa_cvolume volume;
    int mute;
    uint32_t monitor;                  /* a source's monitor_of_sink: none, or it is no microphone */
    char rest[512];
} device_info;
typedef struct {
    uint32_t index;
    const char *name;
    uint32_t owner_module, client, sink;
    pa_sample_spec sample_spec;
    pa_channel_map channel_map;
    pa_cvolume volume;
    char rest[512];
} sink_input_info;

typedef struct { int state, refs; } pa_operation;      /* RUNNING 0, DONE 1 */
typedef struct pa_context { int state; void (*cb)(struct pa_context *, void *); void *ud; } pa_context;
typedef struct pa_stream {
    int state, record;                                 /* UNCONNECTED 0 CREATING 1 READY 2 FAILED 3 */
    pa_sample_spec spec;
    void (*state_cb)(struct pa_stream *, void *); void *state_ud;
    void (*read_cb)(struct pa_stream *, size_t, void *); void *read_ud;
    void (*write_cb)(struct pa_stream *, size_t, void *); void *write_ud;
    size_t avail;
    struct pa_stream *next;
} pa_stream;

typedef struct job { void (*fn)(struct job *); void *a, *b, *ud; int n; pa_operation *op; struct job *next; } job;

static pthread_mutex_t lock;
static pthread_cond_t cond;
static pthread_t loop;
static int running, mode;
static job *jobs;
static pa_stream *streams;
static int16_t tone[4800];

void fake_pulse_mode(int m) { __atomic_store_n(&mode, m, __ATOMIC_SEQ_CST); }

static void push(job j)
{
    job *n = malloc(sizeof *n), **at = &jobs;
    *n = j;
    n->next = NULL;
    while (*at) at = &(*at)->next;
    *at = n;
}

static int gone(void) { return __atomic_load_n(&mode, __ATOMIC_SEQ_CST) == 3; }

static void *run(void *arg)
{
    (void)arg;
    pthread_mutex_lock(&lock);
    while (running) {
        while (jobs) {
            job *j = jobs;
            jobs = j->next;
            j->fn(j);
            if (j->op) { j->op->state = 1; if (--j->op->refs == 0) free(j->op); }
            free(j);
        }
        for (pa_stream *s = streams, *next; s; s = next) {
            next = s->next;
            if (s->state == 2 && gone()) {
                s->state = 3;
                if (s->state_cb) s->state_cb(s, s->state_ud);
            }
            if (s->state != 2) continue;
            size_t chunk = s->spec.rate / 100 * 2 * s->spec.channels;
            if (s->avail < 4 * chunk) s->avail += chunk;
            if (s->record && s->read_cb) s->read_cb(s, s->avail, s->read_ud);
            else if (!s->record && s->write_cb) s->write_cb(s, s->avail, s->write_ud);
        }
        pthread_mutex_unlock(&lock);
        nanosleep(&(struct timespec){0, 10000000}, NULL);
        pthread_mutex_lock(&lock);
    }
    pthread_mutex_unlock(&lock);
    return NULL;
}

/* -- the main loop -- */
void *pa_threaded_mainloop_new(void)
{
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&lock, &a);
    pthread_cond_init(&cond, NULL);
    return &lock;
}
void pa_threaded_mainloop_free(void *m) { (void)m; }
int pa_threaded_mainloop_start(void *m) { (void)m; running = 1; return -pthread_create(&loop, NULL, run, NULL); }
void pa_threaded_mainloop_stop(void *m)
{
    (void)m;
    pthread_mutex_lock(&lock);
    running = 0;
    pthread_mutex_unlock(&lock);
    pthread_join(loop, NULL);
}
void pa_threaded_mainloop_lock(void *m) { (void)m; pthread_mutex_lock(&lock); }
void pa_threaded_mainloop_unlock(void *m) { (void)m; pthread_mutex_unlock(&lock); }
void pa_threaded_mainloop_wait(void *m) { (void)m; pthread_cond_wait(&cond, &lock); }
void pa_threaded_mainloop_signal(void *m, int accept) { (void)m; (void)accept; pthread_cond_broadcast(&cond); }
void *pa_threaded_mainloop_get_api(void *m) { return m; }

/* -- the context -- */
static pa_operation *op_new(void) { pa_operation *o = calloc(1, sizeof *o); o->refs = 2; return o; }
int pa_operation_get_state(pa_operation *o) { if (!o) abort(); return o->state; }
void pa_operation_unref(pa_operation *o) { if (!o) abort(); if (--o->refs == 0) free(o); }
pa_context *pa_context_new(void *api, const char *name) { (void)api; (void)name; return calloc(1, sizeof(pa_context)); }
void pa_context_unref(pa_context *c) { free(c); }
void pa_context_disconnect(pa_context *c) { c->state = 6; }
int pa_context_errno(pa_context *c) { (void)c; return 15; }
const char *pa_strerror(int e) { (void)e; return "fake"; }
int pa_context_get_state(pa_context *c) { return c->state; }
uint32_t pa_context_get_protocol_version(pa_context *c) { (void)c; return 35; }
void pa_context_set_state_callback(pa_context *c, void (*cb)(pa_context *, void *), void *ud) { c->cb = cb; c->ud = ud; }
static void ready(job *j) { pa_context *c = j->a; c->state = 4; if (c->cb) c->cb(c, c->ud); }
int pa_context_connect(pa_context *c, const char *server, int flags, void *api)
{
    (void)server; (void)flags; (void)api;
    c->state = 1;
    push((job){ .fn = ready, .a = c });
    return 0;
}

typedef void (*info_cb)(pa_context *, const void *, int, void *);
static void server_info(job *j)
{
    pa_server_info i = { "u", "h", "15.0", "fake", { 3, 48000, 2 }, "sink", "source", 1, { 2, { 1, 2 } } };
    ((void (*)(pa_context *, const pa_server_info *, void *))j->b)(j->a, &i, j->ud);
}
static void device(job *j)
{
    device_info i;
    memset(&i, 0, sizeof i);
    i.name = i.description = j->n ? "source" : "sink";
    i.sample_spec = (pa_sample_spec){ 3, 48000, 2 };
    i.channel_map.channels = i.volume.channels = 2;
    i.volume.values[0] = i.volume.values[1] = 0x10000;
    i.monitor = UINT32_MAX;
    if (__atomic_load_n(&mode, __ATOMIC_SEQ_CST) != 4) ((info_cb)j->b)(j->a, &i, 0, j->ud);
    ((info_cb)j->b)(j->a, NULL, 1, j->ud);
}
static void input(job *j)
{
    sink_input_info i;
    memset(&i, 0, sizeof i);
    i.name = "input";
    i.volume.channels = 2;
    ((info_cb)j->b)(j->a, &i, 0, j->ud);
    ((info_cb)j->b)(j->a, NULL, 1, j->ud);
}
static pa_operation *ask(void (*fn)(job *), pa_context *c, void *cb, void *ud, int n)
{
    if (gone()) return NULL;
    pa_operation *o = op_new();
    push((job){ .fn = fn, .a = c, .b = cb, .ud = ud, .n = n, .op = o });
    return o;
}
pa_operation *pa_context_get_server_info(pa_context *c, void *cb, void *ud) { return ask(server_info, c, cb, ud, 0); }
pa_operation *pa_context_get_sink_info_list(pa_context *c, void *cb, void *ud) { return ask(device, c, cb, ud, 0); }
pa_operation *pa_context_get_source_info_list(pa_context *c, void *cb, void *ud) { return ask(device, c, cb, ud, 1); }
pa_operation *pa_context_get_sink_info_by_index(pa_context *c, uint32_t i, void *cb, void *ud) { (void)i; return ask(device, c, cb, ud, 0); }
pa_operation *pa_context_get_source_info_by_index(pa_context *c, uint32_t i, void *cb, void *ud) { (void)i; return ask(device, c, cb, ud, 1); }
pa_operation *pa_context_get_sink_info_by_name(pa_context *c, const char *n, void *cb, void *ud) { (void)n; return ask(device, c, cb, ud, 0); }
pa_operation *pa_context_get_source_info_by_name(pa_context *c, const char *n, void *cb, void *ud) { (void)n; return ask(device, c, cb, ud, 1); }
pa_operation *pa_context_get_sink_input_info(pa_context *c, uint32_t i, void *cb, void *ud) { (void)i; return ask(input, c, cb, ud, 0); }
static void nothing(job *j) { (void)j; }
pa_operation *pa_context_set_sink_input_volume(pa_context *c, uint32_t i, const void *v, void *cb, void *ud) { (void)i; (void)v; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_sink_input_mute(pa_context *c, uint32_t i, int m, void *cb, void *ud) { (void)i; (void)m; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_source_volume_by_index(pa_context *c, uint32_t i, const void *v, void *cb, void *ud) { (void)i; (void)v; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_source_mute_by_index(pa_context *c, uint32_t i, int m, void *cb, void *ud) { (void)i; (void)m; return ask(nothing, c, cb, ud, 0); }
pa_cvolume *pa_cvolume_set(pa_cvolume *v, unsigned ch, uint32_t x) { if (!ch || ch > 32) abort(); v->channels = (uint8_t)ch; for (unsigned i = 0; i < ch && i < 32; i++) v->values[i] = x; return v; }
size_t pa_bytes_per_second(const pa_sample_spec *s) { return s->rate * 2u * s->channels; }

/* -- streams -- */
pa_stream *pa_stream_new(pa_context *c, const char *name, const pa_sample_spec *spec, const void *map)
{
    (void)c; (void)name; (void)map;
    if (gone()) return NULL;
    pa_stream *s = calloc(1, sizeof *s);
    s->spec = *spec;
    pthread_mutex_lock(&lock);
    s->next = streams;
    streams = s;
    pthread_mutex_unlock(&lock);
    return s;
}
void pa_stream_unref(pa_stream *s)
{
    for (pa_stream **at = &streams; *at; at = &(*at)->next)
        if (*at == s) { *at = s->next; break; }
    for (job *j = jobs; j; j = j->next)
        if (j->a == s) j->fn = nothing;
    free(s);
}
int pa_stream_get_state(pa_stream *s) { return s->state; }
static void settled(job *j) { pa_stream *s = j->a; s->state = j->n; if (s->state_cb) s->state_cb(s, s->state_ud); }
static int start(pa_stream *s, int record)
{
    int m = __atomic_load_n(&mode, __ATOMIC_SEQ_CST);
    s->record = record;
    if (m == 1 || m == 3) return -15;
    s->state = 1;
    push((job){ .fn = settled, .a = s, .n = m == 2 || m == 4 ? 3 : 2 });
    return 0;
}
int pa_stream_connect_record(pa_stream *s, const char *dev, const void *attr, int flags) { (void)dev; (void)attr; (void)flags; return start(s, 1); }
int pa_stream_connect_playback(pa_stream *s, const char *dev, const void *attr, int flags, const void *v, pa_stream *sync)
{ (void)dev; (void)attr; (void)flags; (void)v; (void)sync; return start(s, 0); }
int pa_stream_disconnect(pa_stream *s) { if (s->state != 1 && s->state != 2) return -15; s->state = 4; return 0; }
const pa_sample_spec *pa_stream_get_sample_spec(pa_stream *s) { return &s->spec; }
uint32_t pa_stream_get_index(pa_stream *s) { (void)s; return 0; }
uint32_t pa_stream_get_device_index(pa_stream *s) { (void)s; return 0; }
int pa_stream_get_latency(pa_stream *s, uint64_t *us, int *neg) { (void)s; *us = 20000; *neg = 0; return s->state == 2 ? 0 : -15; }
void *pa_stream_set_buffer_attr(pa_stream *s, const void *a, void *cb, void *ud) { (void)s; (void)a; (void)cb; (void)ud; return NULL; }
void pa_stream_set_state_callback(pa_stream *s, void *cb, void *ud) { s->state_cb = cb; s->state_ud = ud; }
void pa_stream_set_read_callback(pa_stream *s, void *cb, void *ud) { s->read_cb = cb; s->read_ud = ud; }
void pa_stream_set_write_callback(pa_stream *s, void *cb, void *ud) { s->write_cb = cb; s->write_ud = ud; }
void pa_stream_set_underflow_callback(pa_stream *s, void *cb, void *ud) { (void)s; (void)cb; (void)ud; }
void pa_stream_set_overflow_callback(pa_stream *s, void *cb, void *ud) { (void)s; (void)cb; (void)ud; }
size_t pa_stream_readable_size(pa_stream *s) { return s->state == 2 ? s->avail : (size_t)-1; }
size_t pa_stream_writable_size(pa_stream *s) { return s->state == 2 ? s->avail : (size_t)-1; }
int pa_stream_peek(pa_stream *s, const void **data, size_t *n)
{
    if (s->state != 2) return -15;
    *data = tone;
    *n = s->avail < sizeof tone ? s->avail : sizeof tone;
    return 0;
}
int pa_stream_drop(pa_stream *s) { if (s->state != 2) return -15; s->avail = 0; return 0; }
int pa_stream_write(pa_stream *s, const void *d, size_t n, void *f, int64_t off, int seek)
{
    (void)d; (void)f; (void)off; (void)seek;
    if (s->state != 2) return -15;
    s->avail = s->avail > n ? s->avail - n : 0;
    return 0;
}
