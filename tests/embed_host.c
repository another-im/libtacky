/*
 * embed_host.c - the C ABI's own test (embed/tacky.h): a host in C linking
 * libtacky.a, as the Tauri shells and anotherim-swift do.
 *
 * Built and run twice by the Makefile's test-embed-host (deps.mk's
 * test-lib): embed_host links the archive alone, so tacky.h is served by the
 * archive's own shim; embed_host_hooks is this file compiled with
 * TACKY_TEST_HOOKS and linked with a shim compiled the same way, and adds
 * the cases that need the stop event's script. Both are linked with
 * -Wl,--wrap=Tcl_CreateThread, so a case can make the thread fail to start
 * or hold tacky_create until the backend has emitted.
 *
 * The init failure cases come first and take the process's zipfs mount in
 * hand: the image is mounted once per process, so this test mounts it itself
 * at the shim's root, //zipfs:/libtacky (the shim's mount then fails), and
 * swaps zips of its own in there (Tcl_Init and the boot then find what the
 * case wants). A host's own mount at //zipfs:/app, Tcl's app root, is left
 * to the host: a backend boots beside it.
 */
#define _GNU_SOURCE  /* memmem */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <tcl.h>

#include "tacky.h"

#define MAX_REPLIES 1024
/* embed/tacky.c's TACKY_ZIPFS_ROOT. */
#define IMAGE_ROOT "//zipfs:/libtacky"

struct ctx {
    pthread_mutex_t lock;
    pthread_cond_t  cond;
    int  returned;           /* tacky_create has returned */
    int  early;              /* an emit came before it had */
    int  destroyed;          /* tacky_destroy has returned: no emit may come */
    int  after;              /* emits that came anyway */
    int  emits;
    int  replies[MAX_REPLIES];  /* tokens of results and errors, in arrival order */
    int  nreplies;
    char frame[16][512];     /* the frame answering token n, for n < 16 */
    int  dead_ev;
    char dead[8192];         /* the Dead event */
    int  late, wrongargs;    /* the hook cases' events */
    char order[16];          /* N for NestedDone, S for StopRan, as they came */
    char surrogate[256];
    size_t surrogate_len;
};

/* Fires on the backend thread: record and signal, nothing more. */
static void on_emit(void *ud, const char *json, size_t len) {
    struct ctx *c = (struct ctx *)ud;
    int tok;

    pthread_mutex_lock(&c->lock);
    c->emits++;
    if (!c->returned) c->early = 1;
    if (c->destroyed) {
        c->after++;
        fprintf(stderr, "FAIL: emit after tacky_destroy returned: %.*s\n", (int)len, json);
    }
    if ((sscanf(json, "[\"result\",%d,", &tok) == 1 || sscanf(json, "[\"error\",%d,", &tok) == 1)
        && c->nreplies < MAX_REPLIES) {
        c->replies[c->nreplies++] = tok;
        if (tok >= 0 && tok < 16) snprintf(c->frame[tok], sizeof c->frame[tok], "%.*s", (int)len, json);
    }
    if (strncmp(json, "[\"event\",\"backend\",\"Dead\",", 26) == 0) {
        snprintf(c->dead, sizeof c->dead, "%.*s", (int)len, json);
        c->dead_ev = 1;
    }
    if (strstr(json, "\"Late\"")) c->late = 1;
    if (strstr(json, "\"NestedDone\"") && strlen(c->order) < sizeof c->order - 1) strcat(c->order, "N");
    if (strstr(json, "\"StopRan\"") && strlen(c->order) < sizeof c->order - 1) strcat(c->order, "S");
    if (strstr(json, "\"WrongArgs\"")) c->wrongargs = 1;
    if (strstr(json, "\"Surrogate\"") && len < sizeof c->surrogate) {
        memcpy(c->surrogate, json, len);
        c->surrogate_len = len;
    }
    pthread_cond_broadcast(&c->cond);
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

static int seen(struct ctx *c, int tok) {
    for (int i = 0; i < c->nreplies; i++) {
        if (c->replies[i] == tok) return 1;
    }
    return 0;
}

/* Wait until `*flag` is set (flag != NULL) or token `tok` is answered, for
 * at most `ms`. */
static int wait_for(struct ctx *c, int *flag, int tok, int ms) {
    struct timespec deadline;
    int rc = 0, got;

    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += ms / 1000;
    deadline.tv_nsec += (long)(ms % 1000) * 1000000L;
    if (deadline.tv_nsec >= 1000000000L) { deadline.tv_sec++; deadline.tv_nsec -= 1000000000L; }
    pthread_mutex_lock(&c->lock);
    while (!(got = flag ? *flag : seen(c, tok)) && rc == 0) {
        rc = pthread_cond_timedwait(&c->cond, &c->lock, &deadline);
    }
    pthread_mutex_unlock(&c->lock);
    return got;
}

/* ---- Tcl_CreateThread, wrapped (-Wl,--wrap) ---- */

int __real_Tcl_CreateThread(Tcl_ThreadId *, Tcl_ThreadCreateProc *, void *, TCL_HASH_TYPE, int);

static int g_fail_thread;     /* the next backend thread does not start */
static struct ctx *g_hold;    /* tacky_create returns only once this ctx has an emit */

int __wrap_Tcl_CreateThread(Tcl_ThreadId *id, Tcl_ThreadCreateProc *proc, void *cd,
                            TCL_HASH_TYPE stack, int flags) {
    int rc;

    if (g_fail_thread) return TCL_ERROR;
    rc = __real_Tcl_CreateThread(id, proc, cd, stack, flags);
    if (g_hold) wait_for(g_hold, &g_hold->emits, 0, 20000);
    return rc;
}

/* ---- the host side of a case ---- */

static char g_dir[128], g_dir2[160];

/* A NULL-terminated argv: backend's options for a transient profile under
 * `dir`, after `extra` (NULL-terminated, may be NULL). Valid until the
 * next call; tacky_create copies it. */
static const char **make_args(const char *dir, const char *const *extra) {
    static const char *argv[32];
    int n = 0;

    for (; extra && *extra; extra++) argv[n++] = *extra;
    const char *base[] = { "-transient", "1", "-media-backend", "remote",
                           "-data-dir", dir, "-cache-dir", dir, "-config-dir", dir, NULL };
    for (int i = 0; base[i]; i++) argv[n++] = base[i];
    argv[n] = NULL;
    return argv;
}

static tacky *start(struct ctx *c, const char *const *argv) {
    tacky *t = tacky_create(argv, on_emit, c);
    pthread_mutex_lock(&c->lock);
    c->returned = 1;
    pthread_mutex_unlock(&c->lock);
    return t;
}

static void send_str(tacky *t, const char *json) {
    tacky_send(t, json, strlen(json));
}

/* Destroy and mark the ctx: every emit from now on is a failure. Returns
 * how long tacky_destroy took, in ms. */
static double stop(struct ctx *c, tacky *t) {
    double t0 = now_ms(), took;

    tacky_destroy(t);
    took = now_ms() - t0;
    pthread_mutex_lock(&c->lock);
    c->destroyed = 1;
    pthread_mutex_unlock(&c->lock);
    return took;
}

#define CHECK(cond, ...) do { if (!(cond)) { fprintf(stderr, "FAIL: " __VA_ARGS__); fprintf(stderr, "\n"); return 0; } } while (0)

/* ---- init failures, one per stage ---- */

extern const unsigned char _binary_scripts_zip_start[];
extern const unsigned char _binary_scripts_zip_end[];

static int mount_image(void) {
    return TclZipfs_MountBuffer(NULL, _binary_scripts_zip_start,
                                (size_t)(_binary_scripts_zip_end - _binary_scripts_zip_start),
                                IMAGE_ROOT, 0) == TCL_OK;
}

/* Put at `root`, instead of what is there, a zip of g_dir/<name> holding
 * `file` with `content`. */
static int zip_at(const char *root, const char *name, const char *file, const char *content) {
    char dir[256], path[384], script[1024];
    Tcl_Interp *interp;
    FILE *f;
    int ok;

    snprintf(dir, sizeof dir, "%s/%s", g_dir, name);
    snprintf(path, sizeof path, "%s/%s", dir, file);
    snprintf(script, sizeof script, "file mkdir [file dirname {%s}]", path);
    interp = Tcl_CreateInterp();
    ok = Tcl_Eval(interp, script) == TCL_OK && (f = fopen(path, "w")) != NULL;
    if (ok) {
        fputs(content, f);
        fclose(f);
        snprintf(script, sizeof script,
                 "catch {zipfs unmount %s}; zipfs mkzip {%s.zip} {%s} {%s}; zipfs mount {%s.zip} %s",
                 root, dir, dir, dir, dir, root);
        ok = Tcl_Eval(interp, script) == TCL_OK;
    }
    if (!ok) fprintf(stderr, "zip_at %s: %s\n", name, Tcl_GetStringResult(interp));
    Tcl_DeleteInterp(interp);
    return ok;
}

static int swap_in(const char *name, const char *file, const char *content) {
    return zip_at(IMAGE_ROOT, name, file, content);
}

/* One backend that dies at boot: its Dead event names `stage`, a request
 * to it is never answered, and its destroy is prompt. */
static int dies_at(const char *stage, const char *const *argv, struct ctx *c) {
    char head[128];
    tacky *t = start(c, argv);
    double took;

    CHECK(t, "%s: tacky_create returned NULL", stage);
    CHECK(wait_for(c, &c->dead_ev, 0, 20000), "%s: no Dead event", stage);
    send_str(t, "[\"account\",\"list\",{},1]");
    usleep(300000);
    took = stop(c, t);
    printf("  dead: %.200s\n", c->dead);
    snprintf(head, sizeof head, "[\"event\",\"backend\",\"Dead\",{\"error\":\"%s failed: ", stage);
    CHECK(strncmp(c->dead, head, strlen(head)) == 0, "the Dead event does not name %s", stage);
    CHECK(strcmp(c->dead + strlen(c->dead) - 3, "\"}]") == 0, "%s: the Dead event is not closed", stage);
    CHECK(!seen(c, 1), "%s: a dead backend answered", stage);
    CHECK(took < 1900, "%s: destroying a dead backend took %.0f ms", stage, took);
    return 1;
}

static int init_failures(void) {
    struct ctx c;
    static const char *const bad_option[] = { "-no-such\t\"opt\\ion", "1", NULL };

    printf("init failures\n");

    /* Held until the backend has emitted, so the Dead event comes while
     * tacky_create has not returned: the callback must be armed by then. */
    ctx_init(&c);
    CHECK(mount_image(), "the test could not mount the image itself");
    g_hold = &c;
    if (!dies_at("TclZipfs_MountBuffer", make_args(g_dir, NULL), &c)) return 0;
    g_hold = NULL;
    CHECK(c.early, "the Dead event did not come before tacky_create returned");
    CHECK(strstr(c.dead, "already mounted"), "the mount failed for another reason");

    /* The shim mounts it this time; backend's constructor refuses the option,
     * whose name carries each character the Dead event escapes by hand. */
    CHECK(TclZipfs_Unmount(NULL, IMAGE_ROOT) == TCL_OK, "unmount");
    ctx_init(&c);
    if (!dies_at("::tacky::core::wire::boot", make_args(g_dir, bad_option), &c)) return 0;
    CHECK(strstr(c.dead, "-no-such\\u0009\\\"opt\\\\ion"), "the error is not escaped as JSON");

    ctx_init(&c);
    CHECK(swap_in("no-library", "README", "no tcl_library here\n"), "swap");
    if (!dies_at("Tcl_Init", make_args(g_dir, NULL), &c)) return 0;

    ctx_init(&c);
    CHECK(swap_in("no-tacky-wire", "tcl_library/init.tcl", "# usable, and nothing else\n"), "swap");
    if (!dies_at("package require tacky::core::wire", make_args(g_dir, NULL), &c)) return 0;

    CHECK(TclZipfs_Unmount(NULL, IMAGE_ROOT) == TCL_OK && mount_image(), "the image back");

    g_fail_thread = 1;
    tacky *t = tacky_create(make_args(g_dir, NULL), on_emit, &c);
    g_fail_thread = 0;
    CHECK(t == NULL, "tacky_create returned a handle with no thread behind it");
    printf("init failures: ok\n");
    return 1;
}

/* ---- the backend at work ---- */

/* create -> account list -> destroy, several times: per-create global
 * state (the mount, the thread's notifier) must not leak into the next. */
static int cycles(void) {
    for (int n = 1; n <= 3; n++) {
        struct ctx c;
        ctx_init(&c);
        tacky *t = start(&c, make_args(g_dir, NULL));
        CHECK(t, "tacky_create returned NULL");
        send_str(t, "[\"account\",\"list\",{},1]");
        int got = wait_for(&c, NULL, 1, 20000);
        double took = stop(&c, t);
        CHECK(got, "cycle %d: no reply", n);
        CHECK(took < 1900, "cycle %d: tacky_destroy took %.0f ms", n, took);
        printf("cycle %d: ok (destroy %.0f ms)\n", n, took);
    }
    return 1;
}

/* Two live backends: two threads, one image, each answering its own host. */
static int two_handles(void) {
    struct ctx a, b;
    ctx_init(&a);
    ctx_init(&b);
    tacky *ta = start(&a, make_args(g_dir, NULL));
    const char *const *argv_b = make_args(g_dir2, NULL);
    tacky *tb = start(&b, argv_b);

    CHECK(ta && tb, "tacky_create returned NULL");
    send_str(ta, "[\"account\",\"list\",{},1]");
    send_str(tb, "[\"account\",\"list\",{},2]");
    int got = wait_for(&a, NULL, 1, 20000) && wait_for(&b, NULL, 2, 20000);
    stop(&a, ta);
    stop(&b, tb);
    CHECK(got, "both backends did not answer");
    CHECK(!seen(&a, 2) && !seen(&b, 1), "a reply reached the other host");
    printf("two handles: ok\n");
    return 1;
}

/* tacky_send from several threads at once: every request is answered, and
 * each thread's in the order it sent them. */
#define SENDERS 4
#define PER_SENDER 50

struct sender { tacky *t; int id; };

static void *send_many(void *arg) {
    struct sender *s = (struct sender *)arg;
    char req[64];
    for (int k = 0; k < PER_SENDER; k++) {
        snprintf(req, sizeof req, "[\"account\",\"list\",{},%d]", 100 * (s->id + 1) + k);
        send_str(s->t, req);
    }
    return NULL;
}

static int fifo(void) {
    struct ctx c;
    pthread_t th[SENDERS];
    struct sender s[SENDERS];

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, NULL));
    CHECK(t, "tacky_create returned NULL");
    for (int i = 0; i < SENDERS; i++) {
        s[i] = (struct sender){ t, i };
        pthread_create(&th[i], NULL, send_many, &s[i]);
    }
    for (int i = 0; i < SENDERS; i++) pthread_join(th[i], NULL);
    int got = 1;
    for (int i = 0; i < SENDERS && got; i++) got = wait_for(&c, NULL, 100 * (i + 1) + PER_SENDER - 1, 20000);
    stop(&c, t);
    CHECK(got && c.nreplies == SENDERS * PER_SENDER, "%d of %d replies", c.nreplies, SENDERS * PER_SENDER);
    for (int i = 0; i < SENDERS; i++) {
        int next = 100 * (i + 1);
        for (int r = 0; r < c.nreplies; r++) {
            if (c.replies[r] / 100 != i + 1) continue;
            CHECK(c.replies[r] == next, "sender %d: reply %d came where %d was due", i, c.replies[r], next);
            next++;
        }
    }
    printf("fifo: ok (%d senders x %d)\n", SENDERS, PER_SENDER);
    return 1;
}

/* create -> send -> destroy with no wait: the destroy may come while the
 * backend is still booting, and whatever it emits after must find the
 * callback disarmed. */
static int churn(void) {
    struct ctx c;
    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, NULL));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    stop(&c, t);
    usleep(1500000);
    CHECK(!c.after, "%d emit(s) after destroy", c.after);
    printf("churn: ok\n");
    return 1;
}

/* A host with a zipfs mount of its own at //zipfs:/app (Tcl's app root,
 * where a wrapped executable's own scripts are): a backend boots beside
 * it and answers. */
static int host_mount(void) {
    struct ctx c;
    ctx_init(&c);
    CHECK(zip_at("//zipfs:/app", "host-app", "main.tcl", "# the host's own\n"), "the host's mount");
    tacky *t = start(&c, make_args(g_dir, NULL));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    int got = wait_for(&c, NULL, 1, 20000);
    stop(&c, t);
    CHECK(TclZipfs_Unmount(NULL, "//zipfs:/app") == TCL_OK, "unmount the host's");
    CHECK(!c.dead_ev, "the backend died beside the host's mount: %s", c.dead);
    CHECK(got, "no reply beside the host's mount");
    printf("host mount: ok\n");
    return 1;
}

/* Requests the backend cannot take -- not JSON (bgerror), a module that
 * does not exist (an error reply), bytes that are not UTF-8 (U+FFFD) --
 * and the loop goes on answering. */
static int bad_requests(void) {
    struct ctx c;
    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, NULL));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "this is not json {[");
    send_str(t, "[\"nosuch\",\"method\",{},3]");
    send_str(t, "[\"setting\",\"set\",{\"key\":\"embed_host\",\"value\":\"a\xff" "b\"}]");
    send_str(t, "[\"setting\",\"get\",{\"key\":\"embed_host\"},4]");
    int got = wait_for(&c, NULL, 3, 20000) && wait_for(&c, NULL, 4, 20000);
    stop(&c, t);
    CHECK(got, "the loop stopped answering after a bad request");
    CHECK(strncmp(c.frame[3], "[\"error\",3,", 11) == 0, "no error for the unknown module: %s", c.frame[3]);
    CHECK(strstr(c.frame[4], "a\xEF\xBF\xBD" "b"), "the invalid byte is not U+FFFD: %s", c.frame[4]);
    printf("bad requests: ok\n");
    return 1;
}

/* The protocols built in (since 1.3.0): tacky_protocols() and the wire's
 * `library version` say the same set, and it is the set the archive was
 * built with (TACKY_EXPECT_PROTOCOLS, the Makefile's: protocols.mk's WITH_*). */
static int protocols(void) {
    static const struct { unsigned int bit; const char *name; } known[] = {
        {TACKY_PROTOCOL_OMEMO, "omemo"}, {TACKY_PROTOCOL_OLM, "olm"}, {TACKY_PROTOCOL_OTR, "otr"},
        {TACKY_PROTOCOL_MTPROTO, "mtproto"}, {TACKY_PROTOCOL_LIVEKIT, "livekit"},
        {TACKY_PROTOCOL_MATRIXRTC, "matrixrtc"}, {TACKY_PROTOCOL_OPENPGP, "openpgp"},
        {TACKY_PROTOCOL_CHATMAIL, "chatmail"},
    };
    char want[128] = "", wire[160];
    unsigned int bits = tacky_protocols();
    struct ctx c;

    for (size_t i = 0; i < sizeof known / sizeof known[0]; i++) {
        if (!(bits & known[i].bit)) continue;
        snprintf(want + strlen(want), sizeof want - strlen(want), "%s\"%s\"", *want ? "," : "", known[i].name);
    }
    CHECK(!(bits & ~0x1ffu), "tacky_protocols() sets a bit no protocol has: %#x", bits);
#ifdef TACKY_EXPECT_PROTOCOLS
    {
        char expect[128] = "", list[] = TACKY_EXPECT_PROTOCOLS;
        for (char *w = strtok(list, " "); w; w = strtok(NULL, " ")) {
            snprintf(expect + strlen(expect), sizeof expect - strlen(expect), "%s\"%s\"", *expect ? "," : "", w);
        }
        CHECK(strcmp(want, expect) == 0, "tacky_protocols() is [%s], the build's set [%s]", want, expect);
    }
#endif
    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, NULL));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"library\",\"version\",{},5]");
    int got = wait_for(&c, NULL, 5, 20000);
    stop(&c, t);
    CHECK(got, "no answer to library version");
    snprintf(wire, sizeof wire, "\"protocols\":[%s]", want);
    CHECK(strstr(c.frame[5], wire), "library version does not say %s: %s", wire, c.frame[5]);
    printf("protocols: ok (%s)\n", *want ? want : "none");
    return 1;
}

#ifdef TACKY_TEST_HOOKS
/* ---- the cases that need the stop event's script ---- */

/* stop with tacky_destroy_wait's own bound (0: until the backend is done). */
static double stop_wait(struct ctx *c, tacky *t, unsigned int max_ms) {
    double t0 = now_ms(), took;

    tacky_destroy_wait(t, max_ms);
    took = now_ms() - t0;
    pthread_mutex_lock(&c->lock);
    c->destroyed = 1;
    pthread_mutex_unlock(&c->lock);
    return took;
}

/* A destroy that outlasts the reap bound and emits on its way out, as a
 * `tacky::backend destroy` held up by a network would: tacky_destroy returns at the
 * bound, and the late emit reaches nothing. */
static int stall(void) {
    static struct ctx c;  /* outlives the leaked backend */
    static const char *const hook[] = {
        "-test-stop-script", "after 3000; tacky_native_emit {[\"event\",\"test\",\"Late\",{}]}", NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    double took = stop(&c, t);
    CHECK(took >= 1900 && took <= 2900, "expected the 2 s reap bound, got %.0f ms", took);
    usleep(3500000);  /* past the late emit, and the backend's own end */
    pthread_mutex_lock(&c.lock);
    int after = c.after, late = c.late;
    pthread_mutex_unlock(&c.lock);
    CHECK(!after && !late, "%d emit(s) reached the host after destroy", after);
    printf("stall: ok (destroy %.0f ms)\n", took);
    return 1;
}

/* The same destroy with the host's own bound, as a host about to end its
 * process asks for it (a desktop app's exit handlers tore the store's last
 * commit down under the 2 s bound): tacky_destroy_wait returns once the
 * backend has finished, the late emit having reached the host before it
 * did, and nothing after. A bound past the stall, then none at all. */
static int stall_waited_case(unsigned int max_ms, const char *name) {
    static struct ctx c;
    static const char *const hook[] = {
        "-test-stop-script", "after 3000; tacky_native_emit {[\"event\",\"test\",\"Late\",{}]}", NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    double took = stop_wait(&c, t, max_ms);
    CHECK(took >= 2900 && took <= 5500, "%s: expected the 3 s destroy waited for, got %.0f ms", name, took);
    pthread_mutex_lock(&c.lock);
    int late = c.late;
    pthread_mutex_unlock(&c.lock);
    CHECK(late, "%s: the destroy's own emit did not reach the host before it returned", name);
    usleep(500000);
    pthread_mutex_lock(&c.lock);
    int after = c.after;
    pthread_mutex_unlock(&c.lock);
    CHECK(!after, "%s: %d emit(s) reached the host after destroy", name, after);
    printf("%s: ok (destroy %.0f ms)\n", name, took);
    return 1;
}

static int stall_waited(void) { return stall_waited_case(6000, "stall waited"); }
static int stall_unbounded(void) { return stall_waited_case(0, "stall unbounded"); }

/* The same stall under a bound of the host's that it reaches: the call
 * returns at the bound, not at the backend's end, and the late emit
 * reaches nothing. */
static int stall_bounded(void) {
    static struct ctx c;  /* outlives the leaked backend */
    static const char *const hook[] = {
        "-test-stop-script", "after 3000; tacky_native_emit {[\"event\",\"test\",\"Late\",{}]}", NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    double took = stop_wait(&c, t, 500);
    CHECK(took >= 450 && took <= 1400, "expected the 500 ms bound, got %.0f ms", took);
    usleep(3500000);  /* past the late emit, and the backend's own end */
    pthread_mutex_lock(&c.lock);
    int after = c.after, late = c.late;
    pthread_mutex_unlock(&c.lock);
    CHECK(!after && !late, "%d emit(s) reached the host after destroy", after);
    printf("stall bounded: ok (destroy %.0f ms)\n", took);
    return 1;
}

/* A destroy that emits as it goes and then takes 1.5 s, well inside the
 * 2 s bound: tacky_destroy waits it out. Every emit wakes the reap's wait,
 * and a bound counted in wake-ups (100 ms each) ran out after twenty of
 * them and returned at once, the late emit lost. */
static int chatty_destroy(void) {
    static struct ctx c;  /* outlives the backend, were it leaked */
    static const char *const hook[] = {
        "-test-stop-script",
        "for {set i 0} {$i < 30} {incr i} { tacky_native_emit {[\"event\",\"test\",\"Chat\",{}]}; after 5 }; "
        "after 1500; tacky_native_emit {[\"event\",\"test\",\"Late\",{}]}", NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    double took = stop(&c, t);
    pthread_mutex_lock(&c.lock);
    int late = c.late;
    pthread_mutex_unlock(&c.lock);
    CHECK(took >= 1400 && late, "expected the 1.6 s destroy waited for, got %.0f ms (late emit %s)",
          took, late ? "seen" : "lost");
    usleep(500000);
    pthread_mutex_lock(&c.lock);
    int after = c.after;
    pthread_mutex_unlock(&c.lock);
    CHECK(!after, "%d emit(s) reached the host after destroy", after);
    printf("chatty destroy: ok (destroy %.0f ms)\n", took);
    return 1;
}

/* The stop script calls tacky_native_emit wrong (the command's own usage
 * error) and then fails: reported, and `tacky::backend destroy` runs regardless. */
static int failing_stop_script(void) {
    struct ctx c;
    static const char *const hook[] = {
        "-test-stop-script",
        "if {[catch {tacky_native_emit} m] && [string match {wrong # args*} $m]} {"
        " tacky_native_emit {[\"event\",\"test\",\"WrongArgs\",{}]} }; error {stop script boom}",
        NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    double took = stop(&c, t);
    CHECK(c.wrongargs, "tacky_native_emit with no argument was not an error");
    CHECK(took < 1900, "a failing stop script held destroy for %.0f ms", took);
    printf("failing stop script: ok\n");
    return 1;
}

/* A request whose handler runs a nested event loop (a vwait, as tacky::core::wire
 * and backend do) while tacky_destroy is called: `tacky::backend destroy` runs once the
 * request has returned, not underneath it. The init script wraps the
 * dispatch so one request waits 400 ms in vwait; the stop script says when
 * the stop event ran. */
static int nested_stop(void) {
    struct ctx c;
    static const char *const hook[] = {
        "-test-init-script",
        "rename ::tacky::core::wire::dispatch ::tacky::core::wire::Dispatch0\n"
        "proc ::tacky::core::wire::dispatch {json} {\n"
        "    if {$json ne \"nested\"} { return [::tacky::core::wire::Dispatch0 $json] }\n"
        "    after 400 {set ::nestedDone 1}\n"
        "    vwait ::nestedDone\n"
        "    tacky_native_emit {[\"event\",\"test\",\"NestedDone\",{}]}\n"
        "}",
        "-test-stop-script", "tacky_native_emit {[\"event\",\"test\",\"StopRan\",{}]}",
        NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    send_str(t, "nested");
    usleep(100000);  /* the request is in its vwait */
    double took = stop(&c, t);
    CHECK(strcmp(c.order, "NS") == 0, "the stop ran under the request: events %s", c.order);
    CHECK(took < 1900, "destroy took %.0f ms", took);
    printf("nested stop: ok (destroy %.0f ms)\n", took);
    return 1;
}

/* Whether bytes are well-formed UTF-8 (RFC 3629). */
static int valid_utf8(const unsigned char *p, size_t n) {
    for (size_t i = 0; i < n;) {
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

/* An emitted string holding a lone surrogate (Tcl keeps it as ED A0 80)
 * reaches the host as UTF-8, with U+FFFD in its place. */
static int surrogate(void) {
    struct ctx c;
    static const char *const hook[] = {
        "-test-stop-script",
        "tacky_native_emit [format {[\"event\",\"test\",\"Surrogate\",{\"s\":\"a%cb\"}]} 0xD800]", NULL };

    ctx_init(&c);
    tacky *t = start(&c, make_args(g_dir, hook));
    CHECK(t, "tacky_create returned NULL");
    send_str(t, "[\"account\",\"list\",{},1]");
    CHECK(wait_for(&c, NULL, 1, 20000), "no reply");
    stop(&c, t);
    CHECK(c.surrogate_len, "no Surrogate event");
    CHECK(valid_utf8((const unsigned char *)c.surrogate, c.surrogate_len), "the frame is not UTF-8");
    CHECK(memmem(c.surrogate, c.surrogate_len, "a\xEF\xBF\xBD" "b", 5), "the surrogate is not U+FFFD");
    printf("surrogate: ok\n");
    return 1;
}
#endif

/* A backend that calls `exit` would end this process with status 0 from
 * under the host, which would read as a pass. */
static int g_finished;
static void exit_guard(void) {
    if (!g_finished) {
        fprintf(stderr, "FAIL: the process exited from under the host (a backend `exit`?)\n");
        _exit(3);
    }
}

int main(void) {
    char cmd[192];
    int ok;

    snprintf(g_dir, sizeof g_dir, "/tmp/embed_host-%ld", (long)getpid());
    snprintf(g_dir2, sizeof g_dir2, "%s/second", g_dir);
    if (mkdir(g_dir, 0700) != 0 || mkdir(g_dir2, 0700) != 0) {
        perror("mkdir");
        return 1;
    }
    atexit(exit_guard);
    Tcl_FindExecutable(NULL);

    /* A NULL handle is a no-op for both. */
    tacky_send(NULL, "[]", 2);
    tacky_destroy(NULL);

    ok = init_failures() && cycles() && two_handles() && fifo() && churn() && bad_requests()
         && host_mount() && protocols();
#ifdef TACKY_TEST_HOOKS
    ok = ok && stall() && stall_waited() && stall_unbounded() && stall_bounded() && chatty_destroy() && failing_stop_script() && surrogate() && nested_stop();
#endif
    snprintf(cmd, sizeof cmd, "rm -rf %s", g_dir);
    if (system(cmd) != 0) fprintf(stderr, "  (could not remove %s)\n", g_dir);
    g_finished = 1;
    if (!ok) return 1;
    printf("PASS: all cases ok\n");
    return 0;
}
