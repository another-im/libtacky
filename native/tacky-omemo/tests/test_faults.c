/* Every allocation that can fail, failing: the library under memory pressure.
 *
 * The program is linked with --wrap for malloc, calloc, realloc, free,
 * reallocarray, strdup, strndup and RAND_bytes, so every allocation the
 * library, libomemo-c and LibreSSL make -- all three are linked in
 * statically -- goes through the wrappers below. A sweep runs one operation
 * over and over on a fresh fixture, the n-th allocation of the operation
 * failing on the n-th run, until a run makes it through with no failure
 * injected; each run is a child process of its own, a batch of them side by
 * side. Each run must come back (no crash), and must leave nothing allocated
 * once the fixture is freed: an error path that leaks or double-frees shows
 * up here, where the ordinary suites never take it, named by the call chain
 * that allocated the block (read from the program's own symbol table). The
 * RNG sweep does the same with RAND_bytes failing from its k-th call on, and
 * there every run that was refused randomness must fail.
 *
 * A few allocations inside libomemo-c and LibreSSL are reached but not
 * failed (`unchecked` says which and why): those libraries crash or leak on
 * them before this library sees a status, and they are not this library's
 * to fix.
 *
 * Nothing in the library is compiled differently for this: the seam is the
 * link, so the code measured is the code shipped.
 */
#define _GNU_SOURCE   /* reallocarray, strnlen */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <elf.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include <openssl/err.h>
#include <openssl/evp.h>

#include "tacky_omemo.h"
#include "internal.h"
#include "record.h"
#include "store.h"
#include "crypto.h"

#include "signal_protocol.h"
#include "session_pre_key.h"
#include "curve.h"

static int failures = 0;

static void check(const char *what, int ok) {
    if (!ok) failures++;
    printf("  %-4s %s\n", ok ? "ok" : "FAIL", what);
}

/* ---- names for a call chain ---------------------------------------------- */

/* The program's own symbol table, static and hidden functions included (the
 * dynamic one has neither), read once from /proc/self/exe: a call chain is
 * named exactly, LibreSSL's internals and libomemo-c's static helpers too. */
struct sym { uintptr_t lo, hi; const char *name; };
static struct sym *syms;
static size_t nsyms;

static int sym_cmp(const void *a, const void *b) {
    const struct sym *x = a, *y = b;
    return x->lo < y->lo ? -1 : x->lo > y->lo;
}

int main(void);

static void load_symbols(void) {
    int fd = open("/proc/self/exe", O_RDONLY);
    if (fd < 0) return;
    struct stat st;
    if (fstat(fd, &st) != 0) { close(fd); return; }
    const uint8_t *map = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (map == MAP_FAILED) return;
    const Elf64_Ehdr *eh = (const Elf64_Ehdr *)map;
    const Elf64_Shdr *sh = (const Elf64_Shdr *)(map + eh->e_shoff);
    for (size_t i = 0; i < eh->e_shnum; i++) {
        if (sh[i].sh_type != SHT_SYMTAB) continue;
        const Elf64_Sym *s = (const Elf64_Sym *)(map + sh[i].sh_offset);
        size_t n = sh[i].sh_size / sizeof *s;
        const char *str = (const char *)(map + sh[sh[i].sh_link].sh_offset);
        syms = mmap(NULL, n * sizeof *syms, PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (syms == MAP_FAILED) { syms = NULL; return; }
        uintptr_t base = 0;
        for (size_t k = 0; k < n; k++) {
            if (ELF64_ST_TYPE(s[k].st_info) != STT_FUNC || !s[k].st_value) continue;
            const char *name = str + s[k].st_name;
            if (!strcmp(name, "main")) base = (uintptr_t)&main - s[k].st_value;
            syms[nsyms].lo = s[k].st_value;
            syms[nsyms].hi = s[k].st_value + (s[k].st_size ? s[k].st_size : 1);
            /* LibreSSL defines a function as _lcry_<name> under its aliases. */
            syms[nsyms].name = !strncmp(name, "_lcry_", 6) ? name + 6 : name;
            nsyms++;
        }
        for (size_t k = 0; k < nsyms; k++) { syms[k].lo += base; syms[k].hi += base; }
        qsort(syms, nsyms, sizeof *syms, sym_cmp);
        return;
    }
}

static const char *name_of(void *ret) {
    /* A return address: the call is the byte before it. */
    uintptr_t a = (uintptr_t)ret - 1;
    size_t lo = 0, hi = nsyms;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (syms[mid].lo <= a) lo = mid + 1; else hi = mid;
    }
    if (lo == 0 || a >= syms[lo - 1].hi) return "?";
    return syms[lo - 1].name;
}

/* Where the chain proper starts: past the wrappers (and whatever called
 * them from in here). */
static int past_wrappers(void *const *frames, int n) {
    int start = 0;
    for (int i = 0; i < n; i++) {
        if (!strncmp(name_of(frames[i]), "__wrap_", 7)) start = i + 1;
    }
    return start;
}

static int ours(const char *name) {
    return !strncmp(name, "ao_", 3) || !strncmp(name, "op_", 3);
}

/* The names of a call chain, innermost first, up to the first of ours. */
static void chain(char *out, size_t cap, void *const *frames, int n, int skip) {
    size_t len = 0;
    out[0] = '\0';
    for (int i = skip; i < n && len + 2 < cap; i++) {
        const char *name = name_of(frames[i]);
        int w = snprintf(out + len, cap - len, "%s%s", i > skip ? " < " : "", name);
        if (w < 0) break;
        len += (size_t)w;
        if (ours(name)) break;
    }
}

/* ---- the seam ------------------------------------------------------------ */

void *__real_malloc(size_t n);
void *__real_calloc(size_t n, size_t m);
void *__real_realloc(void *p, size_t n);
void __real_free(void *p);
void *__wrap_realloc(void *p, size_t n);
void *__wrap_malloc(size_t n);
int __real_RAND_bytes(unsigned char *buf, int num);

static long fault_at;     /* 0: off; n: the n-th allocation from arming fails */
static long fault_count;
static int fault_hit;
static int fault_spared;  /* the n-th allocation was reached but is one we may not fail */
static long rand_left = -1; /* RAND_bytes calls let through before it fails; -1: never */
static int rand_refused;    /* it failed one since this was last cleared */
static long live;         /* allocations made through the wrappers, not yet freed */

/* Allocations of libomemo-c and LibreSSL whose failure they do not survive:
 * they crash or leak on it, before anything of ours sees a status. They are
 * reached but not failed. Each names the function the allocation is made in
 * (`at`) and the one that called it (`by`, any when NULL): as the
 * allocation's direct caller, or, `within`, anywhere in the chain from the
 * allocation up to our own code. */
static const struct { const char *at, *by; int within; } unchecked[] = {
    /* libomemo-c, session_pre_key_bundle_create: the signature's buffer is
     * read before it is checked. */
    { "signal_buffer_create", "session_pre_key_bundle_create", 1 },
    /* libomemo-c, signal_protocol_session_load_session: the fresh record for
     * an address with none is used without a check. */
    { "session_record_create", "signal_protocol_session_load_session", 1 },
    /* libomemo-c, signal_message_get_mac: the Ed25519 forms of the identity
     * keys a :2 MAC covers are used without a check. */
    { "ec_public_key_get_ed", "signal_message_get_mac", 1 },
    /* libomemo-c: a session state or record that fails to serialise leaks
     * what it had already serialised. */
    { "session_state_serialize_prepare", NULL, 1 },
    { "session_record_serialize", NULL, 1 },
    { "session_state_serialize", NULL, 1 },
    /* libomemo-c, session_cipher_create: the cipher's own allocation failing
     * leaks the session builder made just before it. */
    { "session_cipher_create", NULL, 0 },
    /* LibreSSL, EVP_CipherInit_ex: a GCM context whose cipher data could not
     * be allocated keeps the cipher, and freeing it runs the GCM cleanup
     * over the missing data. */
    { "EVP_CipherInit_ex", "gcm_seal", 0 },
    { "EVP_CipherInit_ex", "gcm_open", 0 },
};

static int spared(void) {
    void *frames[24];
    int n = backtrace(frames, 24);
    int start = past_wrappers(frames, n);
    for (int i = start; i < n; i++) {
        const char *name = name_of(frames[i]);
        if (ours(name)) return 0;   /* our own frame: fail it */
        const char *up = i + 1 < n ? name_of(frames[i + 1]) : "";
        for (size_t k = 0; k < sizeof unchecked / sizeof *unchecked; k++) {
            if (!unchecked[k].within && i != start) continue;
            if (!strcmp(name, unchecked[k].at) &&
                (!unchecked[k].by || !strcmp(up, unchecked[k].by))) return 1;
        }
    }
    return 0;
}

static void *fault_frames[24];
static int fault_depth;

static int inject(void) {
    if (!fault_at) return 0;
    if (++fault_count != fault_at) return 0;
    if (spared()) { fault_spared = 1; return 0; }
    fault_hit = 1;
    fault_depth = backtrace(fault_frames, 24);
    return 1;
}

/* While an operation runs (in the child of a sweep), every block it
 * allocates is remembered with the call chain that made it, so a block left
 * over can be named. Open addressing over the pointer; a tombstone is
 * (void *)1. */
#define TRACK_SLOTS 16384
#define TRACK_DEPTH 12
struct tracked { void *p; void *frames[TRACK_DEPTH]; int n; };
static struct tracked *track;
static int tracking;

static size_t slot_of(void *p) { return ((uintptr_t)p >> 4) * 2654435761u % TRACK_SLOTS; }

static void track_add(void *p) {
    if (!tracking || !track) return;
    for (size_t i = slot_of(p), k = 0; k < TRACK_SLOTS; k++, i = (i + 1) % TRACK_SLOTS) {
        if (track[i].p == NULL || track[i].p == (void *)1) {
            track[i].p = p;
            track[i].n = backtrace(track[i].frames, TRACK_DEPTH);
            return;
        }
    }
}

static void track_del(void *p) {
    if (!track) return;
    for (size_t i = slot_of(p), k = 0; k < TRACK_SLOTS; k++, i = (i + 1) % TRACK_SLOTS) {
        if (track[i].p == p) { track[i].p = (void *)1; return; }
        if (track[i].p == NULL) break;
    }
}

void *__wrap_malloc(size_t n) {
    if (inject()) return NULL;
    void *p = __real_malloc(n);
    if (p) { live++; track_add(p); }
    return p;
}

void *__wrap_calloc(size_t n, size_t m) {
    if (inject()) return NULL;
    void *p = __real_calloc(n, m);
    if (p) { live++; track_add(p); }
    return p;
}

void *__wrap_realloc(void *p, size_t n) {
    if (inject()) return NULL;
    void *q = __real_realloc(p, n);
    if (q && !p) live++;
    if (!q && p && n == 0) live--;
    if (q && q != p) { if (p) track_del(p); track_add(q); }
    return q;
}

void __wrap_free(void *p) {
    if (p) { live--; track_del(p); }
    __real_free(p);
}

/* glibc's own would allocate with the malloc it calls inside itself, which
 * the link does not wrap, and the block would come back to the wrapped free. */
void *__wrap_reallocarray(void *p, size_t n, size_t m) {
    if (m && n > SIZE_MAX / m) return NULL;
    return __wrap_realloc(p, n * m);
}

char *__wrap_strdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *d = __wrap_malloc(n);
    if (d) memcpy(d, s, n);
    return d;
}

char *__wrap_strndup(const char *s, size_t max) {
    size_t n = strnlen(s, max);
    char *d = __wrap_malloc(n + 1);
    if (d) { memcpy(d, s, n); d[n] = '\0'; }
    return d;
}

int __wrap_RAND_bytes(unsigned char *buf, int num) {
    if (rand_left == 0) { rand_refused = 1; return 0; }
    if (rand_left > 0) rand_left--;
    return __real_RAND_bytes(buf, num);
}

/* ---- fixtures ------------------------------------------------------------ */

#define ALICE "alice@example.com"
#define BOB   "bob@example.com"
#define CAROL "carol@example.com"

struct row { char *key; uint8_t *value; size_t len; };
struct kv { struct row *rows; size_t count, cap; };

static void kv_put(struct kv *kv, const char *key, const uint8_t *value, size_t len) {
    for (size_t i = 0; i < kv->count; i++) {
        if (!strcmp(kv->rows[i].key, key)) {
            uint8_t *p = malloc(len ? len : 1);
            memcpy(p, value, len);
            free(kv->rows[i].value);
            kv->rows[i].value = p;
            kv->rows[i].len = len;
            return;
        }
    }
    if (kv->count == kv->cap) {
        kv->cap = kv->cap ? kv->cap * 2 : 16;
        kv->rows = realloc(kv->rows, kv->cap * sizeof *kv->rows);
    }
    size_t kl = strlen(key) + 1;
    kv->rows[kv->count].key = malloc(kl);
    memcpy(kv->rows[kv->count].key, key, kl);
    uint8_t *p = malloc(len ? len : 1);
    memcpy(p, value, len);
    kv->rows[kv->count].value = p;
    kv->rows[kv->count].len = len;
    kv->count++;
}

static void kv_del(struct kv *kv, const char *key) {
    for (size_t i = 0; i < kv->count; i++) {
        if (strcmp(kv->rows[i].key, key)) continue;
        free(kv->rows[i].key);
        free(kv->rows[i].value);
        kv->rows[i] = kv->rows[--kv->count];
        return;
    }
}

static void kv_free(struct kv *kv) {
    for (size_t i = 0; i < kv->count; i++) { free(kv->rows[i].key); free(kv->rows[i].value); }
    free(kv->rows);
    memset(kv, 0, sizeof *kv);
}

static void drain_session(ao_session_ctx *c, struct kv *kv) {
    for (size_t i = 0; i < ao_session_pending_count(c); i++) {
        const ao_record *r = ao_session_pending_at(c, i);
        if (r->deleted) kv_del(kv, r->key);
        else kv_put(kv, r->key, r->value, r->value_len);
    }
    ao_session_pending_clear(c);
}

static void drain_account(ao_account *a, struct kv *kv) {
    for (size_t i = 0; i < ao_account_pending_count(a); i++) {
        const ao_record *r = ao_account_pending_at(a, i);
        if (r->deleted) kv_del(kv, r->key);
        else kv_put(kv, r->key, r->value, r->value_len);
    }
    ao_account_pending_clear(a);
}

/* Everything an operation might leave behind, freed whatever happened. */
struct fx {
    ao_profile p;
    ao_session_ctx *sa, *sb;
    ao_account *a, *b, *c;
    ao_bundle bundle;
    ao_encrypted enc, out;
    ao_encrypt_result res, res2;
    ao_decrypt_result dec;
    uint8_t *buf;
    size_t len;
    int kex;
    struct kv kv;
};

static void fx_free(struct fx *f) {
    ao_session_ctx_free(f->sa);
    ao_session_ctx_free(f->sb);
    ao_account_free(f->a);
    ao_account_free(f->b);
    ao_account_free(f->c);
    ao_bundle_free(&f->bundle);
    ao_encrypted_free(&f->enc);
    ao_encrypted_free(&f->out);
    ao_encrypt_result_free(&f->res);
    ao_encrypt_result_free(&f->res2);
    ao_decrypt_result_free(&f->dec);
    free(f->buf);
    kv_free(&f->kv);
}

/* Moves an encrypt result's element into `dst`, leaving the result empty of it. */
static void take_enc(ao_encrypt_result *r, ao_encrypted *dst) {
    *dst = r->enc;
    memset(&r->enc, 0, sizeof r->enc);
}

typedef void (*fx_fn)(struct fx *);
typedef ao_status (*op_fn)(struct fx *);

/* What a run's child tells the sweep. */
struct outcome {
    int status, hit, spared;
    long leaked;
    char where[512];   /* the chain of a leaked block, or of the crash */
    char failed[512];  /* the chain of the allocation that was failed */
};

static int report_fd = -1;

static void on_crash(int sig) {
    struct outcome o;
    memset(&o, 0, sizeof o);
    o.status = -sig;
    void *frames[TRACK_DEPTH + 4];
    int n = backtrace(frames, TRACK_DEPTH + 4);
    chain(o.where, sizeof o.where, frames, n, 2);
    if (fault_hit) chain(o.failed, sizeof o.failed, fault_frames, fault_depth,
                            past_wrappers(fault_frames, fault_depth));
    if (write(report_fd, &o, sizeof o) < 0) _exit(98);
    _exit(99);
}

/* One run, in a child: a crash or a leak stays the run's. */
struct run { pid_t pid; int fd; };

static struct run run_start(ao_profile p, fx_fn setup, op_fn op, long n) {
    struct run r = { -1, -1 };
    struct outcome o;
    memset(&o, 0, sizeof o);
    int fds[2];
    if (pipe(fds) != 0) return r;
    fflush(stdout);
    pid_t pid = fork();
    if (pid == 0) {
        close(fds[0]);
        report_fd = fds[1];
        signal(SIGSEGV, on_crash);
        signal(SIGABRT, on_crash);
        signal(SIGBUS, on_crash);
        struct fx f;
        memset(&f, 0, sizeof f);
        f.p = p;
        long start = live;
        if (setup) setup(&f);
        track = calloc(TRACK_SLOTS, sizeof *track);
        fault_count = 0;
        fault_hit = 0;
        fault_spared = 0;
        tracking = 1;
        fault_at = n;
        o.status = op(&f);
        fault_at = 0;
        o.hit = fault_hit;
        o.spared = fault_spared;
        tracking = 0;
        /* What the fixture held before the operation goes with it. */
        fx_free(&f);
        o.leaked = live - start - 1;   /* less the table itself */
        if (fault_hit) chain(o.failed, sizeof o.failed, fault_frames, fault_depth,
                            past_wrappers(fault_frames, fault_depth));
        /* A leaked block is one the operation allocated and nothing freed. */
        for (size_t i = 0; o.leaked > 0 && i < TRACK_SLOTS; i++) {
            if (track[i].p && track[i].p != (void *)1) {
                chain(o.where, sizeof o.where, track[i].frames, track[i].n,
                      past_wrappers(track[i].frames, track[i].n));
                break;
            }
        }
        if (write(fds[1], &o, sizeof o) < 0) _exit(98);
        exit(0);
    }
    close(fds[1]);
    r.pid = pid;
    r.fd = fds[0];
    return r;
}

static struct outcome run_finish(struct run r) {
    struct outcome o;
    memset(&o, 0, sizeof o);
    ssize_t got = r.fd >= 0 ? read(r.fd, &o, sizeof o) : -1;
    if (r.fd >= 0) close(r.fd);
    int ws = 0;
    if (r.pid > 0) waitpid(r.pid, &ws, 0);
    if (got != (ssize_t)sizeof o) { memset(&o, 0, sizeof o); o.status = -2000; }
    return o;
}

/* Runs `op` with the n-th allocation failing, for every n the operation
 * reaches, each run in a child of its own. `want` is the status of the run
 * with nothing injected. */
#define MAX_JOBS 32
static int jobs = 1;      /* runs side by side: the processors there are */

static void sweep(const char *what, ao_profile p, fx_fn setup, op_fn op, ao_status want) {
    long n;
    int leaks = 0, silent = 0, finished = 0, hits = 0, crashes = 0;
    struct outcome o;
    memset(&o, 0, sizeof o);
    struct outcome batch[MAX_JOBS];
    int have = 0, next = 0;
    for (n = 1; n < 1000000; n++) {
        if (next == have) {
            /* The next batch: runs n .. n+jobs-1, side by side. Those
             * past the operation's last allocation are spare and ignored. */
            struct run runs[MAX_JOBS];
            for (int j = 0; j < jobs; j++) runs[j] = run_start(p, setup, op, n + j);
            for (int j = 0; j < jobs; j++) batch[j] = run_finish(runs[j]);
            have = jobs;
            next = 0;
        }
        o = batch[next++];
        if (o.status < 0) {
            if (crashes++ < 3) printf("       %s: run %ld crashes (signal %d) in %s\n"
                                      "         the failed allocation: %s\n",
                                      what, n, -o.status, o.where, o.failed);
            continue;
        }
        if (o.leaked) {
            if (leaks++ < 3) printf("       %s: run %ld (%s) leaves %ld blocks, one from %s\n"
                                    "         the failed allocation: %s\n",
                                    what, n, ao_status_str((ao_status)o.status), o.leaked,
                                    o.where, o.failed);
        }
        if (o.spared) continue;
        if (!o.hit) { finished = 1; break; }
        hits++;
        /* A failure the operation cannot absorb has to be reported. Those it
         * can (a pre-key that could not be generated on a refill, a throttle
         * stamp that could not be kept) come back AO_OK by design, so the
         * count is printed rather than required to be zero. */
        if (o.status == AO_OK) silent++;
    }
    char line[256];
    snprintf(line, sizeof line, "%s: %d allocation failures, %d absorbed, then %s",
             what, hits, silent, ao_status_str((ao_status)o.status));
    check(line, finished && hits > 0 && o.status == (int)want && leaks == 0 && crashes == 0);
}

/* ---- session fixtures and operations ------------------------------------- */

static void s_one(struct fx *f) {
    ao_session_ctx_new(&f->sa, 1111, 4, 0);
}

static void s_pair(struct fx *f) {
    ao_session_ctx_new(&f->sa, 1111, 4, 0);
    ao_session_ctx_new(&f->sb, 2222, 4, 0);
    ao_session_bundle(f->sb, f->p, &f->bundle);
}

static void s_started(struct fx *f) {
    s_pair(f);
    ao_session_start(f->sa, BOB, 2222, &f->bundle, 0);
}

static void s_wrapped(struct fx *f) {
    s_started(f);
    static const uint8_t key[32] = { 1, 2, 3 };
    ao_session_encrypt_key(f->sa, f->p, BOB, 2222, key, sizeof key, &f->buf, &f->len, &f->kex);
}

/* A context whose records a host holds, restored from them: with the signed
 * pre-key as a store written before :2 signatures were kept has it (no
 * XEdDSA signature over the 32-byte form), and, for the migration, the
 * identity without AO_FLAG_SESSIONS_BY_PROFILE. */
static void old_records(struct kv *kv, int strip_spk, int old_sessions) {
    signal_context *g = NULL;
    signal_context_create(&g, NULL);
    for (size_t i = 0; i < kv->count; i++) {
        struct row *r = &kv->rows[i];
        ao_rec_view v;
        if (ao_rec_decode(r->value, r->len, &v) != AO_OK) continue;
        uint8_t *b = NULL;
        size_t n = 0;
        if (v.kind == AO_REC_SIGNED_PRE_KEY && strip_spk) {
            session_signed_pre_key *spk = NULL, *old = NULL;
            session_signed_pre_key_deserialize(&spk, v.data, v.data_len, g);
            session_signed_pre_key_create(&old, session_signed_pre_key_get_id(spk),
                                          session_signed_pre_key_get_timestamp(spk),
                                          session_signed_pre_key_get_key_pair(spk),
                                          session_signed_pre_key_get_signature(spk),
                                          session_signed_pre_key_get_signature_len(spk),
                                          NULL, 0);
            signal_buffer *ser = NULL;
            session_signed_pre_key_serialize(&ser, old);
            ao_rec_encode_keyed(AO_REC_SIGNED_PRE_KEY, v.id, signal_buffer_data(ser),
                                signal_buffer_len(ser), &b, &n);
            signal_buffer_free(ser);
            SIGNAL_UNREF(old);
            SIGNAL_UNREF(spk);
        } else if (v.kind == AO_REC_IDENTITY && old_sessions) {
            ao_rec_identity id = { .device_id = v.device_id, .spk_id = v.spk_id,
                                   .next_pre_key_id = v.next_pre_key_id,
                                   .flags = v.flags & ~AO_FLAG_SESSIONS_BY_PROFILE,
                                   .spk_rotated_at = v.spk_rotated_at,
                                   .pub = v.pub, .pub_len = v.pub_len,
                                   .prv = v.prv, .prv_len = v.prv_len };
            ao_rec_encode_identity(&id, &b, &n);
        } else if (v.kind == AO_REC_SESSION && old_sessions) {
            const char *slash = memchr(v.name, '/', v.name_len);
            size_t off = slash ? (size_t)(slash + 1 - v.name) : 0;
            ao_rec_encode_addressed(AO_REC_SESSION, v.name + off, v.name_len - off, v.device,
                                    v.data, v.data_len, &b, &n);
        }
        if (b) { free(r->value); r->value = b; r->len = n; }
    }
    signal_context_destroy(g);
}

static ao_status restore_session(struct fx *f) {
    ao_status st = ao_session_ctx_open(&f->sb);
    for (size_t i = 0; st == AO_OK && i < f->kv.count; i++) {
        st = ao_session_restore(f->sb, f->kv.rows[i].value, f->kv.rows[i].len);
    }
    if (st == AO_OK) st = ao_session_restore_finish(f->sb);
    return st;
}

static void s_old_spk(struct fx *f) {
    ao_session_ctx *c = NULL;
    ao_session_ctx_new(&c, 3333, 2, 0);
    drain_session(c, &f->kv);
    ao_session_ctx_free(c);
    old_records(&f->kv, 1, 0);
    restore_session(f);
}

/* Alice's records once she has a session with Bob, as a host would hold
 * them; with `old`, from before sessions were kept per profile. */
static void s_records(struct fx *f, int old) {
    s_wrapped(f);
    drain_session(f->sa, &f->kv);
    old_records(&f->kv, 0, old);
    ao_session_ctx_free(f->sa);
    ao_session_ctx_free(f->sb);
    f->sa = f->sb = NULL;
    ao_bundle_free(&f->bundle);
    free(f->buf);
    f->buf = NULL;
}
static void s_records_now(struct fx *f) { s_records(f, 0); }
static void s_records_old(struct fx *f) { s_records(f, 1); }

static ao_status op_ctx_new(struct fx *f) { return ao_session_ctx_new(&f->sa, 0, 4, 0); }
static ao_status op_bundle(struct fx *f) { return ao_session_bundle(f->sa, f->p, &f->bundle); }
static ao_status op_bundle_upgrade(struct fx *f) {
    return ao_session_bundle(f->sb, AO_PROFILE_V2, &f->bundle);
}
static ao_status op_start(struct fx *f) {
    return ao_session_start(f->sa, BOB, 2222, &f->bundle, 0);
}
static ao_status op_verify_bundle(struct fx *f) {
    return ao_session_verify_bundle(f->sa, &f->bundle);
}
static ao_status op_encrypt_key(struct fx *f) {
    static const uint8_t key[32] = { 1, 2, 3 };
    return ao_session_encrypt_key(f->sa, f->p, BOB, 2222, key, sizeof key,
                                  &f->buf, &f->len, &f->kex);
}
static ao_status op_decrypt_key(struct fx *f) {
    uint8_t *out = NULL;
    size_t n = 0;
    ao_status st = ao_session_decrypt_key(f->sb, f->p, ALICE, 1111, f->kex, f->buf, f->len,
                                          &out, &n);
    free(out);
    return st;
}
static ao_status op_rotate(struct fx *f) { return ao_session_rotate_signed_pre_key(f->sa, 1000); }
static ao_status op_refill(struct fx *f) {
    unsigned added = 0;
    return ao_session_refill_pre_keys(f->sa, 8, &added);
}
static ao_status op_sign(struct fx *f) {
    uint8_t sig[AO_SIGNATURE_LEN];
    return ao_session_sign(f->sa, (const uint8_t *)"label", 5, sig);
}
static ao_status op_record_peer(struct fx *f) {
    uint8_t key[AO_IDENTITY_KEY_LEN];
    memset(key, 7, sizeof key);
    key[0] = 0x05;
    return ao_session_record_peer_identity(f->sa, BOB, 2222, key, sizeof key);
}
static ao_status op_restore(struct fx *f) { return restore_session(f); }
static ao_status op_kex_identity(struct fx *f) {
    uint8_t ik[AO_IDENTITY_KEY_LEN];
    return ao_session_key_exchange_identity(f->sb, f->p, f->buf, f->len, ik);
}
static ao_status op_kex_base_key(struct fx *f) {
    uint8_t bk[AO_BASE_KEY_LEN];
    return ao_session_key_exchange_base_key(f->sb, f->p, f->buf, f->len, bk);
}
static ao_status op_forget_peer(struct fx *f) { return ao_session_forget_peer(f->sa, BOB, 2222); }
static ao_status op_peer_meta(struct fx *f) {
    return ao_peer_mark_profile(f->sa, BOB, 2222, f->p, 1) ? AO_OK : AO_E_NOMEM;
}

/* libomemo-c's own call for every session of a name, which this library
 * never makes but installs the store callback for. */
static ao_status op_delete_all(struct fx *f) {
    ao_store *s = ao_session_store(f->sa);
    signal_context *g = NULL;
    signal_protocol_store_context *sc = NULL;
    ao_status st = AO_E_NOMEM;
    if (signal_context_create(&g, NULL) < 0) return AO_E_NOMEM;
    if (signal_protocol_store_context_create(&sc, g) == 0 && ao_store_install(s, sc) == 0) {
        char *name = ao_session_address_name(f->p, BOB);
        if (name) {
            int rc = signal_protocol_session_delete_all_sessions(sc, name, strlen(name));
            st = rc == 1 ? AO_OK : rc == SG_ERR_NOMEM ? AO_E_NOMEM : AO_E_CRYPTO;
            free(name);
        }
    }
    if (sc) signal_protocol_store_context_destroy(sc);
    signal_context_destroy(g);
    return st;
}

/* Audit 2026-10-05, H1: each store call is all or nothing. Under any one
 * allocation failing, a put or remove either happened, journaled, or left
 * both the record and the journal as they were: a record in memory the
 * journal never saw, or a consumed pre-key without its tombstone, is what
 * mutating before journaling used to leave. A run that breaks this aborts,
 * which the sweep counts as a crash. */
static const uint8_t TXN_OLD[] = "old ratchet", TXN_NEW[] = "new ratchet, longer";

static void s_store_txn(struct fx *f) {
    s_one(f);
    ao_store *s = ao_session_store(f->sa);
    ao_store_put_session(s, "legacy/a@x", 10, 1, TXN_OLD, sizeof TXN_OLD);
    ao_store_pending_clear(s);
}

static int txn_session_is(ao_store *s, const char *name, int32_t dev,
                          const uint8_t *want, size_t want_len) {
    const uint8_t *got = NULL;
    size_t n = 0;
    if (ao_store_get_session(s, name, strlen(name), dev, &got, &n) != 0) return want == NULL;
    return want && n == want_len && !memcmp(got, want, n);
}

static size_t txn_pending(ao_store *s, const char *key, int deleted) {
    size_t k = 0;
    for (size_t i = 0; i < ao_store_pending_count(s); i++) {
        const ao_record *r = ao_store_pending_at(s, i);
        if (!strcmp(r->key, key) && r->deleted == deleted) k++;
    }
    return k;
}

static ao_status op_store_txn(struct fx *f) {
    ao_store *s = ao_session_store(f->sa);
    ao_status st = AO_OK;
    size_t before = ao_store_pending_count(s);

    /* A session replaced. */
    int rc = ao_store_put_session(s, "legacy/a@x", 10, 1, TXN_NEW, sizeof TXN_NEW);
    if (rc == 0 ? !(txn_session_is(s, "legacy/a@x", 1, TXN_NEW, sizeof TXN_NEW) &&
                    txn_pending(s, "session/legacy/a@x/1", 0) == 1)
                : !(txn_session_is(s, "legacy/a@x", 1, TXN_OLD, sizeof TXN_OLD) &&
                    ao_store_pending_count(s) == before)) abort();
    if (rc != 0) st = AO_E_NOMEM;
    before = ao_store_pending_count(s);

    /* A session at a new address. */
    rc = ao_store_put_session(s, "legacy/b@x", 10, 2, TXN_NEW, sizeof TXN_NEW);
    if (rc == 0 ? !(txn_session_is(s, "legacy/b@x", 2, TXN_NEW, sizeof TXN_NEW) &&
                    txn_pending(s, "session/legacy/b@x/2", 0) == 1)
                : !(txn_session_is(s, "legacy/b@x", 2, NULL, 0) &&
                    ao_store_pending_count(s) == before)) abort();
    if (rc != 0) st = AO_E_NOMEM;
    before = ao_store_pending_count(s);

    /* A one-time pre-key consumed: gone with its tombstone, or still there. */
    uint32_t id = 0;
    const uint8_t *rec = NULL;
    size_t len = 0;
    if (!ao_store_pre_key_at(s, 0, &id, &rec, &len)) abort();
    char key[32];
    snprintf(key, sizeof key, "prekey/%u", id);
    rc = ao_store_remove_pre_key(s, id);
    if (rc == 1 ? !(!ao_store_has_pre_key(s, id) && txn_pending(s, key, 1) == 1)
                : !(rc == -1 && ao_store_has_pre_key(s, id) &&
                    ao_store_pending_count(s) == before)) abort();
    if (rc != 1) st = AO_E_NOMEM;
    before = ao_store_pending_count(s);

    /* A session removed. */
    rc = ao_store_remove_session(s, "legacy/a@x", 10, 1);
    if (rc == 1 ? !(txn_session_is(s, "legacy/a@x", 1, NULL, 0) &&
                    txn_pending(s, "session/legacy/a@x/1", 1) == 1)
                : !(rc == -1 && ao_store_has_session(s, "legacy/a@x", 10, 1) &&
                    ao_store_pending_count(s) == before)) abort();
    if (rc != 1) st = AO_E_NOMEM;
    return st;
}

/* ---- account fixtures and operations ------------------------------------- */

static void learn(ao_account *to, ao_account *from, const char *from_jid, ao_profile p) {
    uint32_t d = ao_account_device_id(from);
    ao_account_set_device_list(to, from_jid, p, &d, 1);
    ao_bundle b;
    if (ao_account_bundle(from, p, &b) == AO_OK) {
        ao_account_set_bundle(to, from_jid, d, &b);
        ao_bundle_free(&b);
    }
}

static void own_list(ao_account *a, ao_profile p) {
    uint32_t d = ao_account_device_id(a);
    ao_account_set_device_list(a, ao_account_jid(a), p, &d, 1);
}

static void a_one(struct fx *f) {
    ao_account_new(&f->a, ALICE, 1111, AO_PRE_KEY_TARGET, 0);
}

/* Alice and Bob, each knowing the other's list and bundle under f->p. */
static void a_pair(struct fx *f) {
    ao_account_new(&f->a, ALICE, 1111, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->b, BOB, 2222, AO_PRE_KEY_TARGET, 0);
    own_list(f->a, f->p);
    own_list(f->b, f->p);
    learn(f->a, f->b, BOB, f->p);
    learn(f->b, f->a, ALICE, f->p);
}

/* ... and Alice's first message to Bob in f->enc. */
static void a_sent(struct fx *f) {
    a_pair(f);
    const char *to[] = { BOB };
    if (ao_account_encrypt(f->a, f->p, to, 1, (const uint8_t *)"hello", 5, &f->res) == AO_OK)
        take_enc(&f->res, &f->enc);
    ao_encrypt_result_free(&f->res);
    memset(&f->res, 0, sizeof f->res);
}

/* ... Bob has read it and answered, and Alice's second message is in f->enc:
 * an ordinary ratchet message, no key exchange. */
static void a_talking(struct fx *f) {
    a_sent(f);
    ao_decrypt_result d;
    ao_account_decrypt(f->b, ALICE, &f->enc, &d);
    ao_decrypt_result_free(&d);
    ao_encrypted_free(&f->enc);
    const char *to_a[] = { ALICE };
    ao_encrypt_result r;
    if (ao_account_encrypt(f->b, f->p, to_a, 1, (const uint8_t *)"hi", 2, &r) == AO_OK) {
        ao_account_decrypt(f->a, BOB, &r.enc, &d);
        ao_decrypt_result_free(&d);
    }
    ao_encrypt_result_free(&r);
    const char *to_b[] = { BOB };
    if (ao_account_encrypt(f->a, f->p, to_b, 1, (const uint8_t *)"again", 5, &r) == AO_OK)
        take_enc(&r, &f->enc);
    ao_encrypt_result_free(&r);
}

/* Alice's own second device (f->c), on her list, sends to Bob: the message
 * carries a key for device 1111, read as a message from oneself. */
static void a_own_device(struct fx *f) {
    ao_account_new(&f->a, ALICE, 1111, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->c, ALICE, 1112, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->b, BOB, 2222, AO_PRE_KEY_TARGET, 0);
    uint32_t both[] = { 1111, 1112 };
    ao_account_set_device_list(f->a, ALICE, f->p, both, 2);
    ao_account_set_device_list(f->c, ALICE, f->p, both, 2);
    learn(f->c, f->a, ALICE, f->p);
    learn(f->c, f->b, BOB, f->p);
    learn(f->a, f->c, ALICE, f->p);
    const char *to[] = { BOB };
    ao_encrypt_result r;
    if (ao_account_encrypt(f->c, f->p, to, 1, (const uint8_t *)"mine", 4, &r) == AO_OK)
        take_enc(&r, &f->enc);
    ao_encrypt_result_free(&r);
}

/* Alice with a session with Bob and a fresh bundle of his to heal it from. */
static void a_healable(struct fx *f) {
    a_sent(f);
    learn(f->a, f->b, BOB, f->p);
}

/* Alice on :2 with Bob, Carol on a legacy list only, sessions with both
 * already running: what a double envelope saves and puts back. */
static void a_dual(struct fx *f) {
    ao_account_new(&f->a, ALICE, 1111, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->b, BOB, 2222, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->c, CAROL, 3333, AO_PRE_KEY_TARGET, 0);
    own_list(f->a, AO_PROFILE_V2);
    own_list(f->a, AO_PROFILE_LEGACY);
    learn(f->a, f->b, BOB, AO_PROFILE_V2);
    learn(f->a, f->c, CAROL, AO_PROFILE_LEGACY);
    /* Bob publishes no legacy list's devices, Carol no :2 ones. */
    ao_account_set_device_list(f->a, BOB, AO_PROFILE_LEGACY, NULL, 0);
    ao_account_set_device_list(f->a, CAROL, AO_PROFILE_V2, NULL, 0);
    const char *to[] = { BOB, CAROL };
    ao_encrypt_result v2, lg;
    ao_account_encrypt_dual(f->a, to, 2, (const uint8_t *)"a", 1, (const uint8_t *)"b", 1,
                            &v2, &lg);
    ao_encrypt_result_free(&v2);
    ao_encrypt_result_free(&lg);
}

/* Bob's device proven to speak :2 at Alice's, and on both of his lists: a
 * legacy message to him leaves it out (the downgrade rule). */
static void a_downgrade(struct fx *f) {
    f->p = AO_PROFILE_V2;
    a_pair(f);
    own_list(f->a, AO_PROFILE_LEGACY);
    learn(f->a, f->b, BOB, AO_PROFILE_LEGACY);
    learn(f->b, f->a, ALICE, AO_PROFILE_V2);
    const char *to[] = { ALICE };
    ao_encrypt_result r;
    if (ao_account_encrypt(f->b, AO_PROFILE_V2, to, 1, (const uint8_t *)"x", 1, &r) == AO_OK) {
        ao_decrypt_result d;
        ao_account_decrypt(f->a, BOB, &r.enc, &d);
        ao_decrypt_result_free(&d);
    }
    ao_encrypt_result_free(&r);
    f->p = AO_PROFILE_LEGACY;
}

/* Alice's records with sessions, trust rows and peer identities in them. */
static void a_records(struct fx *f) {
    a_talking(f);
    drain_account(f->a, &f->kv);
}

static ao_status op_account_new(struct fx *f) { return ao_account_new(&f->a, ALICE, 0, AO_PRE_KEY_TARGET, 0); }
static ao_status op_encrypt(struct fx *f) {
    const char *to[] = { BOB };
    return ao_account_encrypt(f->a, f->p, to, 1, (const uint8_t *)"hello", 5, &f->res);
}
/* Bob's list is known and his bundle is not; Carol's list is unknown. */
static void a_half_known(struct fx *f) {
    a_one(f);
    uint32_t d = 4444;
    ao_account_set_device_list(f->a, BOB, f->p, &d, 1);
}
static ao_status op_encrypt_carol(struct fx *f) {
    const char *to[] = { BOB, CAROL };
    return ao_account_encrypt(f->a, f->p, to, 2, (const uint8_t *)"hello", 5, &f->res);
}
static ao_status op_encrypt_downgraded(struct fx *f) {
    const char *to[] = { BOB };
    return ao_account_encrypt(f->a, AO_PROFILE_LEGACY, to, 1, (const uint8_t *)"x", 1, &f->res);
}
static ao_status op_key_transport(struct fx *f) {
    const char *to[] = { BOB };
    uint8_t key[32];
    return ao_account_key_transport(f->a, f->p, to, 1, key, sizeof key, &f->res);
}
static ao_status op_encrypt_dual(struct fx *f) {
    const char *to[] = { BOB, CAROL };
    return ao_account_encrypt_dual(f->a, to, 2, (const uint8_t *)"v2", 2,
                                   (const uint8_t *)"lg", 2, &f->res, &f->res2);
}
static ao_status op_decrypt_bob(struct fx *f) {
    return ao_account_decrypt(f->b, ALICE, &f->enc, &f->dec);
}
static ao_status op_decrypt_own(struct fx *f) {
    return ao_account_decrypt(f->a, ALICE, &f->enc, &f->dec);
}
static ao_status op_heal(struct fx *f) { return ao_account_heal(f->a, f->p, BOB, 2222, 1000, &f->out); }
static ao_status op_heartbeat(struct fx *f) {
    return ao_account_heartbeat(f->a, f->p, BOB, 2222, &f->out);
}
static ao_status op_maintain(struct fx *f) {
    int changed = 0;
    return ao_account_maintain(f->a, 100000000, &changed);
}
static ao_status op_set_list(struct fx *f) {
    uint32_t d[] = { 7, 8, 9 };
    return ao_account_set_device_list(f->a, BOB, f->p, d, 3);
}
static ao_status op_set_bundle(struct fx *f) {
    return ao_account_set_bundle(f->a, BOB, 2222, &f->bundle);
}
static void a_with_bob_bundle(struct fx *f) {
    ao_account_new(&f->a, ALICE, 1111, AO_PRE_KEY_TARGET, 0);
    ao_account_new(&f->b, BOB, 2222, AO_PRE_KEY_TARGET, 0);
    ao_account_bundle(f->b, f->p, &f->bundle);
}
static ao_status op_bundle_failed(struct fx *f) {
    return ao_account_bundle_failed(f->a, BOB, 2222, f->p);
}
static ao_status op_account_bundle(struct fx *f) { return ao_account_bundle(f->a, f->p, &f->bundle); }
static ao_status op_set_trust(struct fx *f) {
    return ao_account_set_trust(f->a, BOB, 2222, AO_TRUST_TRUSTED);
}
static ao_status op_note_seen(struct fx *f) {
    size_t n = 0;
    return ao_account_note_seen(f->a, BOB, 5000, &n);
}
static ao_status op_peer_devices(struct fx *f) {
    ao_peer_device *devs = NULL;
    size_t n = 0;
    ao_status st = ao_account_peer_devices(f->a, BOB, &devs, &n);
    free(devs);
    return st;
}
static ao_status op_own_list(struct fx *f) {
    ao_device_list l;
    memset(&l, 0, sizeof l);
    int publish = 0;
    ao_status st = ao_account_own_device_list(f->a, f->p, &l, &publish);
    ao_device_list_free(&l);
    return st;
}
static ao_status op_forget_device(struct fx *f) {
    return ao_account_forget_device(f->a, BOB, 2222, NULL);
}
static ao_status op_account_restore(struct fx *f) {
    ao_account *a = NULL;
    ao_status st = ao_account_open(&a, ALICE);
    for (size_t i = 0; st == AO_OK && i < f->kv.count; i++) {
        st = ao_account_restore(a, f->kv.rows[i].value, f->kv.rows[i].len);
    }
    if (st == AO_OK) st = ao_account_restore_finish(a);
    ao_account_free(a);
    return st;
}

/* ---- the crypto provider's SHA-512 ------------------------------------- */

/* libomemo-c reaches the provider's SHA-512 only for fingerprints this
 * library does not make, so it is driven here as libomemo-c would: init,
 * update, final, and a second message on the same context (final leaves it
 * reinitialised). */
static ao_status sha512_twice(int switched) {
    signal_crypto_provider pr = ao_crypto_provider();
    void *ctx = NULL;
    signal_buffer *one = NULL, *two = NULL;
    int rc = pr.sha512_digest_init_func(&ctx, pr.user_data);
    /* A context left on another digest (as OpenSSL 3 leaves one to re-fetch
     * on every init): reinitialising it after final has to allocate again. */
    if (rc == 0 && switched && EVP_DigestInit_ex(ctx, EVP_sha256(), NULL) != 1) rc = SG_ERR_NOMEM;
    if (rc == 0) rc = pr.sha512_digest_update_func(ctx, (const uint8_t *)"abc", 3, pr.user_data);
    if (rc == 0) rc = pr.sha512_digest_final_func(ctx, &one, pr.user_data);
    if (rc == 0) rc = pr.sha512_digest_update_func(ctx, (const uint8_t *)"abc", 3, pr.user_data);
    if (rc == 0) rc = pr.sha512_digest_final_func(ctx, &two, pr.user_data);
    int same = rc == 0 && signal_buffer_len(two) == 64;
    signal_buffer_free(one);
    signal_buffer_free(two);
    pr.sha512_digest_cleanup_func(ctx, pr.user_data);
    if (rc == SG_ERR_NOMEM) return AO_E_NOMEM;
    if (rc != 0) return AO_E_CRYPTO;
    return same ? AO_OK : AO_E_CRYPTO;
}
static ao_status op_sha512(struct fx *f) { (void)f; return sha512_twice(0); }

/* ao_sha256 has no status: a digest that could not be made is all zeros,
 * which no real input digests to (and so matches nothing it is compared
 * with). */
static ao_status op_sha256(struct fx *f) {
    uint8_t d[32];
    (void)f;
    ao_sha256((const uint8_t *)"abc", 3, d);
    static const uint8_t zero[32];
    return memcmp(d, zero, sizeof d) ? AO_OK : AO_E_CRYPTO;
}
static ao_status op_sha512_switched(struct fx *f) { (void)f; return sha512_twice(1); }

/* ---- RNG failure --------------------------------------------------------- */

/* Runs `op` with RAND_bytes failing from its k-th call on, for every k the
 * operation reaches. Every run whose randomness was refused must fail: an
 * operation that went on would have made predictable keys, IVs or ids. */
static void rng_sweep(const char *what, ao_profile p, fx_fn setup, op_fn op) {
    int refusals = 0, quiet = 0, finished = 0;
    ao_status st = AO_OK;
    for (long k = 0; k < 10000; k++) {
        struct fx f;
        memset(&f, 0, sizeof f);
        f.p = p;
        if (setup) setup(&f);
        rand_refused = 0;
        rand_left = k;
        st = op(&f);
        rand_left = -1;
        fx_free(&f);
        if (!rand_refused) { finished = 1; break; }
        refusals++;
        if (st == AO_OK) quiet++;
    }
    char line[256];
    snprintf(line, sizeof line, "%s: %d refusals, %d not reported, then %s",
             what, refusals, quiet, ao_status_str(st));
    check(line, finished && refusals > 0 && quiet == 0 && st == AO_OK);
}

static ao_status op_random(struct fx *f) {
    uint8_t b[16];
    (void)f;
    return ao_random_bytes(b, sizeof b);
}
static ao_status op_media(struct fx *f) {
    uint8_t *ct = NULL, key[AO_MEDIA_KEY_LEN], iv[AO_MEDIA_IV_LEN];
    size_t n = 0;
    (void)f;
    ao_status st = ao_media_encrypt((const uint8_t *)"file", 4, key, iv, &ct, &n);
    free(ct);
    return st;
}

static void rng(void) {
    puts("a random number generator that fails");
    rng_sweep("random bytes", AO_PROFILE_V2, NULL, op_random);
    rng_sweep("a file encrypted", AO_PROFILE_V2, NULL, op_media);
    rng_sweep("a new context", AO_PROFILE_V2, NULL, op_ctx_new);
    rng_sweep("the signed pre-key rotated", AO_PROFILE_V2, s_one, op_rotate);
    rng_sweep("pre-keys refilled", AO_PROFILE_V2, s_one, op_refill);
    static const ao_profile both[] = { AO_PROFILE_LEGACY, AO_PROFILE_V2 };
    for (size_t i = 0; i < 2; i++) {
        ao_profile p = both[i];
        char what[160];
        const char *pn = p == AO_PROFILE_V2 ? ":2" : "legacy";
        snprintf(what, sizeof what, "%s: a session started", pn);
        rng_sweep(what, p, s_pair, op_start);
        snprintf(what, sizeof what, "%s: a first message", pn);
        rng_sweep(what, p, a_pair, op_encrypt);
        snprintf(what, sizeof what, "%s: a key transport", pn);
        rng_sweep(what, p, a_sent, op_key_transport);
        snprintf(what, sizeof what, "%s: a heal", pn);
        rng_sweep(what, p, a_healable, op_heal);
        if (p == AO_PROFILE_LEGACY) {
            /* :2's empty message is 32 zero bytes and no IV: nothing to draw */
            snprintf(what, sizeof what, "%s: a heartbeat", pn);
            rng_sweep(what, p, a_sent, op_heartbeat);
        }
    }
}

int main(void) {
    static const ao_profile both[] = { AO_PROFILE_LEGACY, AO_PROFILE_V2 };
    setvbuf(stdout, NULL, _IOLBF, 0);
    load_symbols();
    {
        void *warm[2];
        backtrace(warm, 2);   /* loads the unwinder before anything is counted */
    }

    /* Whatever LibreSSL and libomemo-c set up once per process, set up before
     * anything is counted: LibreSSL's error queue (the first error any run
     * raises would make it) among them. */
    ERR_put_error(ERR_LIB_EVP, 0, ERR_R_MALLOC_FAILURE, __FILE__, __LINE__);
    ERR_clear_error();
    long cpus = sysconf(_SC_NPROCESSORS_ONLN);
    jobs = cpus < 1 ? 1 : cpus > MAX_JOBS ? MAX_JOBS : (int)cpus;
    {
        struct fx f;
        memset(&f, 0, sizeof f);
        f.p = AO_PROFILE_V2;
        a_talking(&f);
        fx_free(&f);
    }

    rng();

    puts("session under allocation failure");
    sweep("a new context", AO_PROFILE_V2, NULL, op_ctx_new, AO_OK);
    sweep("a restored context whose signed pre-key predates :2 signs it for its bundle",
          AO_PROFILE_V2, s_old_spk, op_bundle_upgrade, AO_OK);
    sweep("a context restored from its records", AO_PROFILE_V2, s_records_now, op_restore, AO_OK);
    sweep("a context restored from a store that predates per-profile sessions",
          AO_PROFILE_V2, s_records_old, op_restore, AO_OK);
    for (size_t k = 0; k < 2; k++) {
        ao_profile p = both[k];
        const char *pn = p == AO_PROFILE_V2 ? ":2" : "legacy";
        char what[160];
#define SWEEP(text, setup, op, want) \
        snprintf(what, sizeof what, "%s: %s", pn, text); sweep(what, p, setup, op, want)
        SWEEP("the bundle", s_one, op_bundle, AO_OK);
        SWEEP("a session started from a bundle", s_pair, op_start, AO_OK);
        SWEEP("a bundle's signature checked", s_pair, op_verify_bundle, AO_OK);
        SWEEP("a key wrapped", s_started, op_encrypt_key, AO_OK);
        SWEEP("a key exchange unwrapped", s_wrapped, op_decrypt_key, AO_OK);
        SWEEP("a key exchange's identity read", s_wrapped, op_kex_identity, AO_OK);
        SWEEP("a key exchange's base key read", s_wrapped, op_kex_base_key, AO_OK);
        SWEEP("a peer forgotten", s_started, op_forget_peer, AO_OK);
        SWEEP("a peer's profile marked", s_one, op_peer_meta, AO_OK);
        SWEEP("every session of a name deleted", s_started, op_delete_all, AO_OK);
    }
    sweep("the signed pre-key rotated", AO_PROFILE_V2, s_one, op_rotate, AO_OK);
    sweep("pre-keys refilled", AO_PROFILE_V2, s_one, op_refill, AO_OK);
    sweep("bytes signed with the identity key", AO_PROFILE_V2, s_one, op_sign, AO_OK);
    sweep("the provider's SHA-512, twice on one context", AO_PROFILE_V2, NULL, op_sha512, AO_OK);
    sweep("a SHA-256 digest", AO_PROFILE_V2, NULL, op_sha256, AO_OK);
    sweep("the provider's SHA-512 on a context left on another digest", AO_PROFILE_V2, NULL,
          op_sha512_switched, AO_OK);
    sweep("a peer identity recorded", AO_PROFILE_V2, s_one, op_record_peer, AO_OK);
    sweep("store puts and removes, each all or nothing", AO_PROFILE_V2, s_store_txn,
          op_store_txn, AO_OK);

    puts("account under allocation failure");
    sweep("a new account", AO_PROFILE_V2, NULL, op_account_new, AO_OK);
    sweep("an account restored from its records", AO_PROFILE_V2, a_records, op_account_restore, AO_OK);
    sweep("a double envelope", AO_PROFILE_V2, a_dual, op_encrypt_dual, AO_OK);
    sweep("a legacy message past a device proven on :2", AO_PROFILE_LEGACY, a_downgrade,
          op_encrypt_downgraded, AO_E_NO_RECIPIENTS);
    sweep("a maintenance pass that rotates and refills", AO_PROFILE_V2, a_one, op_maintain, AO_OK);
    for (size_t k = 0; k < 2; k++) {
        ao_profile p = both[k];
        const char *pn = p == AO_PROFILE_V2 ? ":2" : "legacy";
        char what[160];
        SWEEP("a first message, its sessions built from bundles", a_pair, op_encrypt, AO_OK);
        SWEEP("a message not ready: a list and a bundle missing", a_half_known, op_encrypt_carol,
              AO_E_NOT_READY);
        SWEEP("a key transport", a_pair, op_key_transport, AO_OK);
        SWEEP("a key exchange read", a_sent, op_decrypt_bob, AO_OK);
        SWEEP("a ratchet message read", a_talking, op_decrypt_bob, AO_OK);
        SWEEP("a message from an own device read", a_own_device, op_decrypt_own, AO_OK);
        SWEEP("a heal", a_healable, op_heal, AO_OK);
        SWEEP("a heartbeat", a_sent, op_heartbeat, AO_OK);
        SWEEP("a device list set", a_one, op_set_list, AO_OK);
        SWEEP("a bundle set", a_with_bob_bundle, op_set_bundle, AO_OK);
        SWEEP("a bundle marked failed", a_one, op_bundle_failed, AO_OK);
        SWEEP("the own bundle", a_one, op_account_bundle, AO_OK);
        SWEEP("the own device list", a_one, op_own_list, AO_OK);
        SWEEP("a trust decision", a_talking, op_set_trust, AO_OK);
        SWEEP("a peer's devices seen", a_talking, op_note_seen, AO_OK);
        SWEEP("a peer's devices listed", a_talking, op_peer_devices, AO_OK);
        SWEEP("a device forgotten", a_talking, op_forget_device, AO_OK);
#undef SWEEP
    }

    printf("%s: %d failure(s)\n", failures ? "FAIL" : "ok", failures);
    return failures ? 1 : 0;
}
