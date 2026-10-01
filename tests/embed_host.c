/*
 * embed_host.c - the C ABI's own test (embed/tacky.h), a host app in C:
 * dist/libtacky.a links and answers a request end-to-end with no Qt and no
 * launcher. Runs the create -> account list -> destroy cycle several times
 * to catch per-create global-state bugs, the create -> send -> destroy
 * churn, and the reap's disarm: a backend whose destroy outlasts
 * tacky_destroy's wait must not call the host's emit callback after
 * tacky_destroy returned (review 2026-09-28 M3). Then the paths a host meets
 * when things go wrong: a NULL handle, requests that are not JSON or name
 * nothing, a backend whose script fails at boot (the Dead event, a request
 * to it, its destroy) and a stop event whose script fails.
 *
 * Built and run by `make test-embed-host` (deps.mk's `test-lib` calls it),
 * which links this against the archive with its own copy of embed/tacky.c
 * compiled with TACKY_TEST_HOOKS: the stall case needs a
 * `-test-stop-script` the archive's shim does not take. By hand, from the
 * libtacky root:
 *   cc -pthread -DTACKY_TEST_HOOKS -I embed -I _build/local/include \
 *      -c -o _build/embed_host_shim.o embed/tacky.c
 *   c++ -pthread -I embed -o _build/embed_host tests/embed_host.c \
 *       _build/embed_host_shim.o dist/libtacky.a -ldl -lz -lm -lrt
 * (the object's tacky_* definitions come first, so the archive's shim member
 * is never pulled in).
 */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <unistd.h>

#include "tacky.h"

/* The shim's TACKY_TEST_HOOKS counter (embed/tacky.c). */
int tacky_test_dropped(tacky *t);

struct ctx {
    pthread_mutex_t lock;
    pthread_cond_t  cond;
    int             got;      /* saw the result for token 1 */
    int             late;     /* saw the test's Late event (before destroy) */
    int             dead;     /* tacky_destroy has returned: no emit may come */
    int             after;    /* emits that came anyway */
    int             quiet;    /* print nothing per emit */
    int             err3;     /* saw the error reply for token 3 */
    int             wrongargs;/* the stop script saw tacky_native_emit's usage error */
    int             dead_ev;  /* saw backend <Dead> */
    char            dead_json[8192]; /* ... and its bytes */
    int             surrogate;/* saw the test's Surrogate event */
    char            surrogate_json[256]; /* ... and its bytes */
    size_t          surrogate_len;
};

/* Fires on the backend thread; copy nothing lasting, just check + signal. */
static void on_emit(void *ud, const char *json, size_t len) {
    struct ctx *c = (struct ctx *)ud;
    if (!c->quiet) printf("  emit: %.*s\n", (int)len, json);
    pthread_mutex_lock(&c->lock);
    if (c->dead) {
        c->after++;
        fprintf(stderr, "FAIL: emit after tacky_destroy returned: %.*s\n", (int)len, json);
    }
    if (strncmp(json, "[\"result\",1,", 12) == 0) c->got = 1;
    if (strstr(json, "\"Late\"") != NULL) c->late = 1;
    if (strncmp(json, "[\"error\",3,", 11) == 0) c->err3 = 1;
    if (strstr(json, "\"WrongArgs\"") != NULL) c->wrongargs = 1;
    if (strstr(json, "\"Surrogate\"") != NULL && len < sizeof c->surrogate_json) {
        memcpy(c->surrogate_json, json, len);
        c->surrogate_len = len;
        c->surrogate = 1;
    }
    if (strncmp(json, "[\"event\",\"backend\",\"Dead\",", 26) == 0) {
        snprintf(c->dead_json, sizeof c->dead_json, "%.*s", (int)len, json);
        c->dead_ev = 1;
    }
    pthread_cond_signal(&c->cond);
    pthread_mutex_unlock(&c->lock);
}

static void ctx_init(struct ctx *c) {
    memset(c, 0, sizeof *c);
    pthread_mutex_init(&c->lock, NULL);
    pthread_cond_init(&c->cond, NULL);
}

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec * 1000.0 + (double)t.tv_nsec / 1e6;
}

/* Wait until `*flag` is set or `ms` have passed. */
static int wait_flag(struct ctx *c, int *flag, int ms) {
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += ms / 1000;
    deadline.tv_nsec += (long)(ms % 1000) * 1000000L;
    if (deadline.tv_nsec >= 1000000000L) { deadline.tv_sec++; deadline.tv_nsec -= 1000000000L; }
    pthread_mutex_lock(&c->lock);
    int rc = 0;
    while (!*flag && rc == 0) rc = pthread_cond_timedwait(&c->cond, &c->lock, &deadline);
    int got = *flag;
    pthread_mutex_unlock(&c->lock);
    return got;
}

static char g_dir[128];

/* Set when main has run every cycle. A backend that calls `exit` ends this
 * process with status 0 from under the host -- which would read as a pass;
 * the handler turns an exit before the end into a failure. */
static int g_finished;
static void exit_guard(void) {
    if (!g_finished) {
        fprintf(stderr, "FAIL: the process exited from under the host (a backend `exit`?)\n");
        fflush(stderr);
        _exit(3);
    }
}

/* taco's constructor arguments: a transient profile under a directory of
 * this run's own, the in-process rtc media backend (statically linked), as
 * examples/tackyd-json/test.tcl passes to the daemon. */
static const char *base_args[] = {
    "-transient", "1", "-media-backend", "datachannel",
    "-data-dir", g_dir, "-cache-dir", g_dir, "-config-dir", g_dir,
    NULL
};

/* One create -> account list -> destroy cycle. Returns 1 on success. */
static int one_cycle(int n) {
    struct ctx c;
    ctx_init(&c);

    printf("cycle %d: create\n", n);
    tacky *t = tacky_create(base_args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }

    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    int got = wait_flag(&c, &c.got, 20000);

    double t0 = now_ms();
    tacky_destroy(t);
    double took = now_ms() - t0;
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);

    if (!got) {
        fprintf(stderr, "cycle %d: FAIL timed out waiting for the reply\n", n);
        return 0;
    }
    /* A destroy that hit the reap bound would mean the backend did not
     * finish its destructor: not this test's stall, a real one. */
    if (took >= 1900) {
        fprintf(stderr, "cycle %d: FAIL tacky_destroy took %.0f ms\n", n, took);
        return 0;
    }
    printf("cycle %d: ok (destroy %.0f ms)\n", n, took);
    return 1;
}

/* create -> send -> destroy with no wait: teardown while the backend may
 * still be initializing must not hang or crash. */
static int churn_cycle(int n) {
    struct ctx c;
    ctx_init(&c);

    printf("cycle %d: create+destroy churn\n", n);
    tacky *t = tacky_create(base_args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    tacky_destroy(t);
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);
    /* The backend's init may still be running (destroy is queued behind it,
     * and reap gives up after its bound): whatever it emits afterwards --
     * the reply, a Dead -- must find the callback disarmed. */
    usleep(1500000);
    if (c.after) {
        fprintf(stderr, "cycle %d: FAIL %d emit(s) after destroy\n", n, c.after);
        return 0;
    }
    printf("cycle %d: ok\n", n);
    return 1;
}

/* A destroy that outlasts the reap's wait, emitting on the way: the stop
 * script sleeps 3 s (past the 2 s bound) and then emits a Late event, as a
 * client destructor's presence clear or a background error would during a
 * `taco destroy` held up by a network. tacky_destroy must return at the
 * bound, and the emit that follows must reach nothing -- the ctx here is
 * marked dead the moment destroy returns, and any call after that is the
 * host use-after-free M3 described. Needs the TACKY_TEST_HOOKS shim. */
static int stall_cycle(int n) {
    static struct ctx c;   /* outlives the leaked backend: an unfixed emit is caught, not a crash */
    ctx_init(&c);
    c.quiet = 1;

    const char *args[] = {
        "-test-stop-script",
        "after 3000; tacky_native_emit {[\"event\",\"test\",\"Late\",{}]}",
        "-transient", "1", "-media-backend", "datachannel",
        "-data-dir", g_dir, "-cache-dir", g_dir, "-config-dir", g_dir,
        NULL
    };
    printf("cycle %d: destroy with a stalled backend, then a late emit\n", n);
    tacky *t = tacky_create(args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    if (!wait_flag(&c, &c.got, 20000)) {
        fprintf(stderr, "cycle %d: FAIL timed out waiting for the reply\n", n);
        return 0;
    }

    double t0 = now_ms();
    tacky_destroy(t);
    double took = now_ms() - t0;
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);
    printf("  tacky_destroy returned after %.0f ms\n", took);
    if (took < 1900 || took > 2900) {
        fprintf(stderr, "cycle %d: FAIL expected the 2 s reap bound, got %.0f ms\n", n, took);
        return 0;
    }
    if (c.late) {
        fprintf(stderr, "cycle %d: FAIL the Late event came before destroy returned: no stall\n", n);
        return 0;
    }
    /* The backend emits at 3 s and finishes its destroy after; give it well
     * past that (this process must not exit under a live interpreter). */
    usleep(3500000);
    pthread_mutex_lock(&c.lock);
    int after = c.after, late = c.late;
    pthread_mutex_unlock(&c.lock);
    if (after || late) {
        fprintf(stderr, "cycle %d: FAIL %d emit(s) reached the host after destroy\n", n, after);
        return 0;
    }
    printf("cycle %d: ok (no emit after destroy)\n", n);
    return 1;
}

/* Requests the backend cannot take: bytes that are not JSON (::tacky::wire::dispatch
 * throws, DispatchEventProc hands it to bgerror) and a tokened call of a
 * module that does not exist (answered with an error). Neither may stop the
 * loop: a good request after them is still answered. */
static int bad_request_cycle(int n) {
    struct ctx c;
    ctx_init(&c);

    printf("cycle %d: requests that are not JSON or name nothing\n", n);
    tacky *t = tacky_create(base_args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *junk = "this is not json {[";
    const char *nosuch = "[\"nosuch\",\"method\",{},3]";
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, junk, strlen(junk));
    tacky_send(t, nosuch, strlen(nosuch));
    tacky_send(t, req, strlen(req));
    int got = wait_flag(&c, &c.got, 20000);
    int err3 = wait_flag(&c, &c.err3, 5000);
    tacky_destroy(t);
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);
    if (!err3) {
        fprintf(stderr, "cycle %d: FAIL no error reply for the unknown module\n", n);
        return 0;
    }
    if (!got) {
        fprintf(stderr, "cycle %d: FAIL the loop stopped answering after a bad request\n", n);
        return 0;
    }
    printf("cycle %d: ok\n", n);
    return 1;
}

/* ["tackyd","shutdown",{}] is the daemon's way out (it exits its process);
 * inside the host's process that would end the host. The embedded backend
 * answers it with an error instead, and the host is still here to ask the
 * next question and to destroy the backend itself. */
static int shutdown_refused_cycle(int n) {
    struct ctx c;
    ctx_init(&c);

    printf("cycle %d: tackyd shutdown is refused, not an exit\n", n);
    tacky *t = tacky_create(base_args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *bye = "[\"tackyd\",\"shutdown\",{},3]";
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, bye, strlen(bye));
    int err3 = wait_flag(&c, &c.err3, 20000);
    tacky_send(t, req, strlen(req));
    int got = wait_flag(&c, &c.got, 20000);
    tacky_destroy(t);
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);
    if (!err3) {
        fprintf(stderr, "cycle %d: FAIL no error reply for tackyd shutdown\n", n);
        return 0;
    }
    if (!got) {
        fprintf(stderr, "cycle %d: FAIL the backend stopped answering after tackyd shutdown\n", n);
        return 0;
    }
    printf("cycle %d: ok\n", n);
    return 1;
}

/* A backend whose script fails at boot: taco's constructor refuses an
 * option, BackendInit fails at tacky_embed_init and the host gets
 * ["event","backend","Dead",{"error":...}] with the message escaped by hand
 * -- the option's name carries a quote, a backslash and a tab so each of the
 * escapes is taken. A request to the dead backend is never answered, and
 * the handle is still destroyed (tacky.h), at once. The backend thread
 * outlives the Dead event until that destroy and drops the request itself:
 * it used to exit at once, leaving the request's event (and the destroy's)
 * queued to a thread id no notifier served any more, or served by another
 * Tcl thread that had been given the same id. */
static int boot_failure_cycle(int n) {
    struct ctx c;
    ctx_init(&c);
    const char *args[] = {
        "-no-such\t\"opt\\ion", "1",
        "-data-dir", g_dir, "-cache-dir", g_dir, "-config-dir", g_dir,
        NULL
    };

    printf("cycle %d: a backend that fails at boot\n", n);
    tacky *t = tacky_create(args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    if (!wait_flag(&c, &c.dead_ev, 20000)) {
        fprintf(stderr, "cycle %d: FAIL no backend Dead event\n", n);
        tacky_destroy(t);
        return 0;
    }
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    int got = wait_flag(&c, &c.got, 500);
    int dropped = 0;
    for (int i = 0; i < 100 && !(dropped = tacky_test_dropped(t)); i++) usleep(10000);
    double t0 = now_ms();
    tacky_destroy(t);
    double took = now_ms() - t0;
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);

    printf("  dead: %s\n", c.dead_json);
    const char *head = "[\"event\",\"backend\",\"Dead\",{\"error\":\"tacky_embed_init failed: ";
    if (strncmp(c.dead_json, head, strlen(head)) != 0) {
        fprintf(stderr, "cycle %d: FAIL the Dead event does not name the failed stage\n", n);
        return 0;
    }
    if (!strstr(c.dead_json, "-no-such\\u0009\\\"opt\\\\ion") || strcmp(c.dead_json + strlen(c.dead_json) - 3, "\"}]") != 0) {
        fprintf(stderr, "cycle %d: FAIL the error is not escaped as JSON\n", n);
        return 0;
    }
    if (got) {
        fprintf(stderr, "cycle %d: FAIL a dead backend answered\n", n);
        return 0;
    }
    if (dropped != 1) {
        fprintf(stderr, "cycle %d: FAIL the dead backend's thread did not take the request (%d dropped)\n", n, dropped);
        return 0;
    }
    if (took >= 1900) {
        fprintf(stderr, "cycle %d: FAIL destroying a dead backend took %.0f ms\n", n, took);
        return 0;
    }
    printf("cycle %d: ok (destroy %.0f ms)\n", n, took);
    return 1;
}

/* The stop event's script (TACKY_TEST_HOOKS) calls tacky_native_emit wrong
 * -- its usage error is the command's own -- and then fails: the failure is
 * reported on stderr and `taco destroy` runs regardless, inside the reap's
 * bound. The WrongArgs event is emitted from the stop script, before
 * tacky_destroy returns, so it has to arrive. */
static int stop_script_cycle(int n) {
    struct ctx c;
    ctx_init(&c);
    const char *args[] = {
        "-test-stop-script",
        "if {[catch {tacky_native_emit} m] && [string match {wrong # args*} $m]} {"
        " tacky_native_emit {[\"event\",\"test\",\"WrongArgs\",{}]} }; error {stop script boom}",
        "-transient", "1", "-media-backend", "datachannel",
        "-data-dir", g_dir, "-cache-dir", g_dir, "-config-dir", g_dir,
        NULL
    };

    printf("cycle %d: a stop script that misuses the emit command and fails\n", n);
    tacky *t = tacky_create(args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    if (!wait_flag(&c, &c.got, 20000)) {
        fprintf(stderr, "cycle %d: FAIL timed out waiting for the reply\n", n);
        tacky_destroy(t);
        return 0;
    }
    double t0 = now_ms();
    tacky_destroy(t);
    double took = now_ms() - t0;
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    int wrongargs = c.wrongargs;
    pthread_mutex_unlock(&c.lock);
    if (!wrongargs) {
        fprintf(stderr, "cycle %d: FAIL tacky_native_emit with no argument was not an error\n", n);
        return 0;
    }
    if (took >= 1900) {
        fprintf(stderr, "cycle %d: FAIL a failing stop script held destroy for %.0f ms\n", n, took);
        return 0;
    }
    printf("cycle %d: ok (destroy %.0f ms)\n", n, took);
    return 1;
}

/* Whether bytes are well-formed UTF-8 (RFC 3629: no surrogates, no
 * overlongs, nothing past U+10FFFF). */
static int valid_utf8(const unsigned char *p, size_t n) {
    size_t i = 0;
    while (i < n) {
        unsigned char b = p[i];
        size_t k;
        unsigned cp;
        if (b < 0x80) { i++; continue; }
        if (b >= 0xC2 && b <= 0xDF) { k = 1; cp = b & 0x1F; }
        else if (b >= 0xE0 && b <= 0xEF) { k = 2; cp = b & 0x0F; }
        else if (b >= 0xF0 && b <= 0xF4) { k = 3; cp = b & 0x07; }
        else return 0;
        if (i + k >= n) return 0;
        for (size_t j = 1; j <= k; j++) {
            if ((p[i + j] & 0xC0) != 0x80) return 0;
            cp = (cp << 6) | (p[i + j] & 0x3F);
        }
        if ((k == 2 && cp < 0x800) || (k == 3 && (cp < 0x10000 || cp > 0x10FFFF))) return 0;
        if (cp >= 0xD800 && cp <= 0xDFFF) return 0;
        i += k + 1;
    }
    return 1;
}

/* What the backend emits is UTF-8 whatever its string holds: a frame with
 * a lone surrogate (which Tcl's internal encoding keeps as ED A0 80) used
 * to reach the host in that form, and every host's strict decoder refused
 * the frame. The stop script emits one; the host must get U+FFFD in its
 * place. */
static int surrogate_cycle(int n) {
    struct ctx c;
    ctx_init(&c);
    const char *args[] = {
        "-test-stop-script",
        "tacky_native_emit [format {[\"event\",\"test\",\"Surrogate\",{\"s\":\"a%cb\"}]} 0xD800]",
        "-transient", "1", "-media-backend", "datachannel",
        "-data-dir", g_dir, "-cache-dir", g_dir, "-config-dir", g_dir,
        NULL
    };

    printf("cycle %d: an emitted frame holding a lone surrogate\n", n);
    tacky *t = tacky_create(args, on_emit, &c);
    if (!t) {
        fprintf(stderr, "cycle %d: FAIL tacky_create returned NULL\n", n);
        return 0;
    }
    const char *req = "[\"account\",\"list\",{},1]";
    tacky_send(t, req, strlen(req));
    if (!wait_flag(&c, &c.got, 20000)) {
        fprintf(stderr, "cycle %d: FAIL timed out waiting for the reply\n", n);
        tacky_destroy(t);
        return 0;
    }
    tacky_destroy(t);
    pthread_mutex_lock(&c.lock);
    c.dead = 1;
    pthread_mutex_unlock(&c.lock);
    if (!c.surrogate) {
        fprintf(stderr, "cycle %d: FAIL no Surrogate event\n", n);
        return 0;
    }
    if (!valid_utf8((const unsigned char *)c.surrogate_json, c.surrogate_len)) {
        fprintf(stderr, "cycle %d: FAIL the frame is not UTF-8\n", n);
        return 0;
    }
    int replaced = 0;
    for (size_t i = 0; i + 5 <= c.surrogate_len && !replaced; i++) {
        replaced = memcmp(c.surrogate_json + i, "a\xEF\xBF\xBD" "b", 5) == 0;
    }
    if (!replaced) {
        fprintf(stderr, "cycle %d: FAIL the surrogate is not U+FFFD\n", n);
        return 0;
    }
    printf("cycle %d: ok\n", n);
    return 1;
}

int main(void) {
    snprintf(g_dir, sizeof g_dir, "/tmp/embed_host-%ld", (long)getpid());
    if (mkdir(g_dir, 0700) != 0) {
        perror("mkdir");
        return 1;
    }
    atexit(exit_guard);
    /* A NULL handle is a no-op for both calls (tacky_create's NULL). */
    tacky_send(NULL, "[]", 2);
    tacky_destroy(NULL);
    int ok = 1;
    for (int i = 1; i <= 3 && ok; i++) ok = one_cycle(i);
    if (ok) ok = churn_cycle(4);
    if (ok) ok = stall_cycle(5);
    if (ok) ok = bad_request_cycle(6);
    if (ok) ok = shutdown_refused_cycle(9);
    if (ok) ok = boot_failure_cycle(7);
    if (ok) ok = stop_script_cycle(8);
    if (ok) ok = surrogate_cycle(10);
    {
        char cmd[192];
        snprintf(cmd, sizeof cmd, "rm -rf %s", g_dir);
        if (system(cmd) != 0) fprintf(stderr, "  (could not remove %s)\n", g_dir);
    }
    g_finished = 1;
    if (!ok) return 1;
    printf("PASS: all cycles ok\n");
    return 0;
}
