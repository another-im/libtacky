/* A libpulse.so.0 for one suite (test_contract's `pulse`): what libwebrtc's
 * PulseAudio device module (audio_device_pulse_linux.cc, loaded by dlopen)
 * calls, over a threaded main loop of its own, with streams that do as
 * fake_pulse_mode says. Modes, for each connect from then on:
 *   0  the stream becomes ready and audio runs both ways
 *   1  the connect is refused at once (a dead context)
 *   2  the stream is created and fails (no such source or sink, the server
 *      gone), told through its state callback as libpulse tells it
 *   3  the server is gone: every stream and context fails, and a dead context
 *      gives no operation and no stream (NULL), then and whenever a server is
 *      there again: only a new one connects. A recording still gets what the
 *      server sent last, and ends once that is given back (dropped): libpulse
 *      waits for its shared memory with the loop's lock held
 *   4  as 2, and no source or sink to ask about, nor a default one (NULL)
 *   5  the server answers a plain main loop (pulse_guard.cc's question) and
 *      hangs then: a threaded one's context never connects
 *   6  as 5, one step on: it connects, and no operation ends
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

typedef struct { int state, refs; } pa_operation;      /* RUNNING 0, DONE 1, CANCELLED 2 */
typedef struct loop loop;
typedef struct pa_context {
    int state;                                         /* READY 4 FAILED 5 TERMINATED 6 */
    void (*cb)(struct pa_context *, void *); void *ud;
    loop *l;
    struct pa_context *next;
} pa_context;
typedef struct pa_stream {
    int state, record, peeked;                         /* UNCONNECTED 0 CREATING 1 READY 2 FAILED 3 */
    pa_sample_spec spec;
    void (*state_cb)(struct pa_stream *, void *); void *state_ud;
    void (*read_cb)(struct pa_stream *, size_t, void *); void *read_ud;
    void (*write_cb)(struct pa_stream *, size_t, void *); void *write_ud;
    size_t avail;
    pa_context *c;
    struct pa_stream *next;
} pa_stream;

typedef struct job { void (*fn)(struct job *); void *a, *b, *ud; int n; pa_operation *op; struct job *next; } job;

/* A main loop, a threaded one or the plain one its caller runs. */
struct loop {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    pthread_t thread;
    int running, threaded;
    job *jobs;
    pa_context *contexts;
    pa_stream *streams;
};
static int mode;
static int16_t tone[4800];

void fake_pulse_mode(int m) { __atomic_store_n(&mode, m, __ATOMIC_SEQ_CST); }

static void push(loop *l, job j)
{
    job *n = malloc(sizeof *n), **at = &l->jobs;
    *n = j;
    n->next = NULL;
    while (*at) at = &(*at)->next;
    *at = n;
}

static int gone(void) { return __atomic_load_n(&mode, __ATOMIC_SEQ_CST) == 3; }

static void turn(loop *l)
{
    int m = __atomic_load_n(&mode, __ATOMIC_SEQ_CST);
    for (job **at = &l->jobs, *j; (j = *at);) {
        if (l->threaded && (m == 5 || (m == 6 && j->op))) { at = &j->next; continue; }
        *at = j->next;
        j->fn(j);
        if (j->op) { j->op->state = 1; if (--j->op->refs == 0) free(j->op); }
        free(j);
    }
    for (pa_stream *s = l->streams, *next; s; s = next) {
        next = s->next;
        if (s->state == 2 && gone()) {
            if (s->record && s->read_cb) { s->avail = s->spec.rate / 100 * 2 * s->spec.channels; s->read_cb(s, s->avail, s->read_ud); }
            while (__atomic_load_n(&s->peeked, __ATOMIC_SEQ_CST)) nanosleep(&(struct timespec){0, 10000000}, NULL);
            s->state = 3;
            if (s->state_cb) s->state_cb(s, s->state_ud);
        }
        if (s->state != 2) continue;
        size_t chunk = s->spec.rate / 100 * 2 * s->spec.channels;
        if (s->avail < 4 * chunk) s->avail += chunk;
        if (s->record && s->read_cb) s->read_cb(s, s->avail, s->read_ud);
        else if (!s->record && s->write_cb) s->write_cb(s, s->avail, s->write_ud);
    }
    for (pa_context *c = l->contexts, *next; c; c = next) {
        next = c->next;
        if (c->state != 4 || !gone()) continue;
        c->state = 5;
        if (c->cb) c->cb(c, c->ud);
    }
}

static void *run(void *arg)
{
    loop *l = arg;
    pthread_mutex_lock(&l->lock);
    while (l->running) {
        turn(l);
        pthread_mutex_unlock(&l->lock);
        nanosleep(&(struct timespec){0, 10000000}, NULL);
        pthread_mutex_lock(&l->lock);
    }
    pthread_mutex_unlock(&l->lock);
    return NULL;
}

/* -- the main loop -- */
loop *pa_threaded_mainloop_new(void)
{
    loop *l = calloc(1, sizeof *l);
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&l->lock, &a);
    pthread_cond_init(&l->cond, NULL);
    return l;
}
void pa_threaded_mainloop_free(loop *l)
{
    for (job *j; (j = l->jobs); free(j)) l->jobs = j->next;
    free(l);
}
int pa_threaded_mainloop_start(loop *l) { l->running = l->threaded = 1; return -pthread_create(&l->thread, NULL, run, l); }
void pa_threaded_mainloop_stop(loop *l)
{
    pthread_mutex_lock(&l->lock);
    l->running = 0;
    pthread_mutex_unlock(&l->lock);
    pthread_join(l->thread, NULL);
}
void pa_threaded_mainloop_lock(loop *l) { pthread_mutex_lock(&l->lock); }
void pa_threaded_mainloop_unlock(loop *l) { pthread_mutex_unlock(&l->lock); }
void pa_threaded_mainloop_wait(loop *l) { pthread_cond_wait(&l->cond, &l->lock); }
void pa_threaded_mainloop_signal(loop *l, int accept) { (void)accept; pthread_cond_broadcast(&l->cond); }
void *pa_threaded_mainloop_get_api(loop *l) { return l; }
loop *pa_mainloop_new(void) { return pa_threaded_mainloop_new(); }
void pa_mainloop_free(loop *l) { pa_threaded_mainloop_free(l); }
void *pa_mainloop_get_api(loop *l) { return l; }
int pa_mainloop_prepare(loop *l, int timeout) { (void)l; (void)timeout; return 0; }
int pa_mainloop_poll(loop *l) { (void)l; nanosleep(&(struct timespec){0, 10000000}, NULL); return 0; }
int pa_mainloop_dispatch(loop *l) { turn(l); return 0; }

/* -- the context -- */
static pa_operation *op_new(void) { pa_operation *o = calloc(1, sizeof *o); o->refs = 2; return o; }
int pa_operation_get_state(pa_operation *o) { if (!o) abort(); return o->state; }
void pa_operation_unref(pa_operation *o) { if (!o) abort(); if (--o->refs == 0) free(o); }
pa_context *pa_context_new(void *api, const char *name)
{
    (void)name;
    pa_context *c = calloc(1, sizeof *c);
    c->l = api;
    c->next = c->l->contexts;
    c->l->contexts = c;
    return c;
}
static void nothing(job *j) { (void)j; }
void pa_context_unref(pa_context *c)
{
    for (pa_context **at = &c->l->contexts; *at; at = &(*at)->next)
        if (*at == c) { *at = c->next; break; }
    for (job *j = c->l->jobs; j; j = j->next)
        if (j->a == c) j->fn = nothing;
    free(c);
}
void pa_context_disconnect(pa_context *c)
{
    if (c->state < 1 || c->state >= 5) return;
    c->state = 6;
    if (c->cb) c->cb(c, c->ud);
    for (job *j = c->l->jobs; j; j = j->next) {      /* its operations, cancelled */
        if (j->a != c || !j->op) continue;
        j->op->state = 2;
        if (--j->op->refs == 0) free(j->op);
        j->op = NULL;
        j->fn = nothing;
    }
}
int pa_context_errno(pa_context *c) { (void)c; return 15; }
const char *pa_strerror(int e) { (void)e; return "fake"; }
int pa_context_get_state(pa_context *c) { return c->state; }
uint32_t pa_context_get_protocol_version(pa_context *c) { (void)c; return 35; }
void pa_context_set_state_callback(pa_context *c, void (*cb)(pa_context *, void *), void *ud) { c->cb = cb; c->ud = ud; }
static void ready(job *j) { pa_context *c = j->a; c->state = gone() ? 5 : 4; if (c->cb) c->cb(c, c->ud); }
int pa_context_connect(pa_context *c, const char *server, int flags, void *api)
{
    (void)server; (void)flags; (void)api;
    c->state = 1;
    push(c->l, (job){ .fn = ready, .a = c });
    return 0;
}

typedef void (*info_cb)(pa_context *, const void *, int, void *);
static int none(void) { return __atomic_load_n(&mode, __ATOMIC_SEQ_CST) == 4; }
static void server_info(job *j)
{
    pa_server_info i = { "u", "h", "15.0", "fake", { 3, 48000, 2 }, "sink", "source", 1, { 2, { 1, 2 } } };
    if (none()) i.default_sink_name = i.default_source_name = NULL;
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
    if (!none()) ((info_cb)j->b)(j->a, &i, 0, j->ud);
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
    if (gone() || c->state != 4) return NULL;
    pa_operation *o = op_new();
    push(c->l, (job){ .fn = fn, .a = c, .b = cb, .ud = ud, .n = n, .op = o });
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
pa_operation *pa_context_set_sink_input_volume(pa_context *c, uint32_t i, const void *v, void *cb, void *ud) { (void)i; (void)v; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_sink_input_mute(pa_context *c, uint32_t i, int m, void *cb, void *ud) { (void)i; (void)m; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_source_volume_by_index(pa_context *c, uint32_t i, const void *v, void *cb, void *ud) { (void)i; (void)v; return ask(nothing, c, cb, ud, 0); }
pa_operation *pa_context_set_source_mute_by_index(pa_context *c, uint32_t i, int m, void *cb, void *ud) { (void)i; (void)m; return ask(nothing, c, cb, ud, 0); }
pa_cvolume *pa_cvolume_set(pa_cvolume *v, unsigned ch, uint32_t x) { if (!ch || ch > 32) abort(); v->channels = (uint8_t)ch; for (unsigned i = 0; i < ch && i < 32; i++) v->values[i] = x; return v; }
size_t pa_bytes_per_second(const pa_sample_spec *s) { return s->rate * 2u * s->channels; }

/* -- streams -- */
pa_stream *pa_stream_new(pa_context *c, const char *name, const pa_sample_spec *spec, const void *map)
{
    (void)name; (void)map;
    if (gone() || c->state != 4) return NULL;
    pa_stream *s = calloc(1, sizeof *s);
    s->spec = *spec;
    s->c = c;
    pthread_mutex_lock(&c->l->lock);
    s->next = c->l->streams;
    c->l->streams = s;
    pthread_mutex_unlock(&c->l->lock);
    return s;
}
void pa_stream_unref(pa_stream *s)
{
    for (pa_stream **at = &s->c->l->streams; *at; at = &(*at)->next)
        if (*at == s) { *at = s->next; break; }
    for (job *j = s->c->l->jobs; j; j = j->next)
        if (j->a == s) j->fn = nothing;
    free(s);
}
int pa_stream_get_state(pa_stream *s) { return s->state; }
static void settled(job *j) { pa_stream *s = j->a; s->state = j->n; if (s->state_cb) s->state_cb(s, s->state_ud); }
static int start(pa_stream *s, int record)
{
    int m = __atomic_load_n(&mode, __ATOMIC_SEQ_CST);
    s->record = record;
    if (m == 1 || m == 3 || s->c->state != 4) return -15;
    s->state = 1;
    push(s->c->l, (job){ .fn = settled, .a = s, .n = m == 2 || m == 4 ? 3 : 2 });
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
    __atomic_store_n(&s->peeked, 1, __ATOMIC_SEQ_CST);
    return 0;
}
int pa_stream_drop(pa_stream *s) { if (s->state != 2) return -15; s->avail = 0; __atomic_store_n(&s->peeked, 0, __ATOMIC_SEQ_CST); return 0; }
int pa_stream_write(pa_stream *s, const void *d, size_t n, void *f, int64_t off, int seek)
{
    (void)d; (void)f; (void)off; (void)seek;
    if (s->state != 2) return -15;
    s->avail = s->avail > n ? s->avail - n : 0;
    return 0;
}
