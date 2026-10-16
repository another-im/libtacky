/*
 * tackyd.c - dist/tackyd-json: the backend as a daemon, a host of tacky.h
 * like any other, speaking the JSON contract over stdin and stdout.
 *
 * Both directions carry frames "<byte count>\n<payload>": the count in
 * decimal, then that many bytes of UTF-8 JSON, nothing after them. The
 * arguments go to tacky_create as they are (tacky_type's options, the
 * --debug-* flags, the -directory secret files; the boot reads its
 * environment too). The end of stdin between frames, SIGTERM or SIGINT
 * stops the backend (tacky::backend destroy closes every session politely) and exits
 * 0. A length line that is not a byte count means the stream is out of step
 * and nothing after it can be framed: that ends it too, with 1; so does the
 * end of stdin inside a frame (the part is dropped), a stdin that fails or
 * was never open, each said on stderr.
 *
 * Writes to stdout never block for good. Each waits for the pipe in poll,
 * a piece at most PIPE_BUF long (which a pipe that polls writable takes
 * without blocking): while the daemon runs, as long as the reader needs;
 * once it is stopping, at most STOP_WRITE_MS a wait, after which the frame
 * and every later one are dropped. So a parent that stopped reading and
 * then sends SIGTERM still sees the daemon exit, the backend's closing
 * events notwithstanding: tacky_destroy waits for a callback in flight, and
 * this one returns. A reader gone (EPIPE; SIGPIPE is ignored) drops the
 * frames too.
 */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <unistd.h>

#include "tacky.h"

#define MAX_FRAME (256u * 1024 * 1024)
#define MAX_DIGITS 12
#define CHUNK (1u << 16)
/* How long a write to stdout may wait once the daemon is stopping. */
#define STOP_WRITE_MS 500
/* How long the stop waits for the backend's destroy (main, at the end). */
#define STOP_DESTROY_MS 15000

/* A frame is written as two pieces; the lock keeps them together. */
static pthread_mutex_t out_lock = PTHREAD_MUTEX_INITIALIZER;
static int out_dead;                /* under out_lock: frames are dropped */
static volatile sig_atomic_t stopped;
static atomic_int stopping;         /* the loop is over: writes are bounded */
static int wake[2] = { -1, -1 };    /* written once stopping: a wait ends */

/* n bytes to stdout: 0, or -1 when it failed or, stopping, waited too long. */
static int put(const char *p, size_t n) {
    while (n > 0) {
        struct pollfd fds[2] = { { 1, POLLOUT, 0 }, { wake[0], POLLIN, 0 } };
        int bounded = atomic_load(&stopping);
        int r = poll(fds, bounded ? 1 : 2, bounded ? STOP_WRITE_MS : -1);
        ssize_t w;

        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;                     /* stopping, and no room came */
        if (!fds[0].revents) continue;             /* woken: wait again, bounded */
        w = write(1, p, n > PIPE_BUF ? PIPE_BUF : n);
        if (w < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            return -1;
        }
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

static void on_emit(void *ud, const char *json, size_t len) {
    char head[32];
    int hn = snprintf(head, sizeof head, "%zu\n", len);

    (void)ud;
    pthread_mutex_lock(&out_lock);
    if (!out_dead && (put(head, (size_t)hn) < 0 || put(json, len) < 0)) {
        out_dead = 1;
        fprintf(stderr, "tackyd-json: %s: frames to stdout are dropped from here on\n",
                atomic_load(&stopping) ? "stopping, and stdout takes nothing" : strerror(errno));
    }
    pthread_mutex_unlock(&out_lock);
}

static void on_signal(int sig) {
    (void)sig;
    stopped = 1;
}

/* Hands every whole frame in buf[0..*have) to the backend and keeps the
 * rest. Returns 0, or 1 when the stream is out of step. */
static int take_frames(tacky *t, char *buf, size_t *have) {
    size_t at = 0;

    for (;;) {
        size_t avail = *have - at, digits, i = 0;
        char *line = buf + at, *nl = memchr(line, '\n', avail < MAX_DIGITS + 1 ? avail : MAX_DIGITS + 1);
        unsigned long long len = 0;

        if (!nl && avail <= MAX_DIGITS) break;  /* the length line is still coming */
        if (!nl) nl = line + MAX_DIGITS;        /* no length line is that long */
        digits = (size_t)(nl - line);
        while (i < digits && line[i] >= '0' && line[i] <= '9') len = len * 10 + (unsigned)(line[i++] - '0');
        if (digits == 0 || i < digits || *nl != '\n' || len > MAX_FRAME) {
            fprintf(stderr, "tackyd-json: bad length line \"%.*s\" (not a byte count in 0..%u): "
                    "the stream is out of step, reading stops\n", (int)digits, line, MAX_FRAME);
            return 1;
        }
        if (avail - digits - 1 < len) break;
        tacky_send(t, nl + 1, (size_t)len);
        at += digits + 1 + (size_t)len;
    }
    /* Only when a frame was taken: a frame arriving over many reads is not
     * copied down once per read. */
    if (at > 0) {
        memmove(buf, buf + at, *have - at);
        *have -= at;
    }
    return 0;
}

int main(int argc, char **argv) {
    struct sigaction sa = { .sa_handler = on_signal };  /* no SA_RESTART */
    struct sigaction ign = { .sa_handler = SIG_IGN };
    sigset_t term, unblocked;
    char *buf = NULL;
    size_t have = 0, cap = 0;
    int status = 0;
    tacky *t;

    (void)argc;
    /* Before anything opens a descriptor, which would take fd 0's number. */
    if (fcntl(0, F_GETFD) < 0) {
        fprintf(stderr, "tackyd-json: stdin is not open: there is nothing to read requests from\n");
        return 1;
    }
    if (fcntl(1, F_GETFD) < 0) {
        fprintf(stderr, "tackyd-json: stdout is not open: there is nowhere to answer\n");
        return 1;
    }
    if (pipe(wake) < 0) { perror("tackyd-json"); return 1; }
    fcntl(wake[0], F_SETFD, FD_CLOEXEC);
    fcntl(wake[1], F_SETFD, FD_CLOEXEC);
    sigaction(SIGPIPE, &ign, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    /* Blocked everywhere (the backend's threads inherit the mask) and let
     * through only inside pselect, so a signal always wakes the reader and
     * never lands between its check and a read. */
    sigemptyset(&term);
    sigaddset(&term, SIGTERM);
    sigaddset(&term, SIGINT);
    pthread_sigmask(SIG_BLOCK, &term, &unblocked);

    t = tacky_create((const char *const *)argv + 1, on_emit, NULL);
    if (!t) { fprintf(stderr, "tackyd-json: cannot start the backend\n"); return 1; }
    while (!stopped && status == 0) {
        fd_set in;
        ssize_t n;

        FD_ZERO(&in);
        FD_SET(0, &in);
        if (pselect(1, &in, NULL, NULL, NULL, &unblocked) < 0) {
            if (errno == EINTR) continue;  /* a signal: the loop's test says which */
            perror("tackyd-json: waiting for stdin");
            status = 1;
            break;
        }
        if (cap - have < CHUNK && !(buf = realloc(buf, cap = 2 * cap + CHUNK))) { perror("tackyd-json"); status = 1; break; }
        n = read(0, buf + have, cap - have);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            perror("tackyd-json: reading stdin");
            status = 1;
            break;
        }
        if (n == 0) {  /* the end of stdin */
            if (have > 0) {
                fprintf(stderr, "tackyd-json: stdin ended inside a frame (%zu bytes of it dropped)\n", have);
                status = 1;
            }
            break;
        }
        have += (size_t)n;
        status = take_frames(t, buf, &have);
    }
    /* From here a write to stdout waits STOP_WRITE_MS at most, and one
     * waiting already is woken to wait that long only. */
    atomic_store(&stopping, 1);
    if (write(wake[1], "x", 1) < 0) { /* the wait ends at its own pace */ }
    /* The process ends as this returns, so the destroy gets longer than
     * tacky_destroy's two seconds: an exit under a backend still closing
     * its stores tears the last commit down. Bounded all the same, so a
     * destroy that never ends still lets SIGTERM end the daemon. */
    tacky_destroy_wait(t, STOP_DESTROY_MS);
    free(buf);
    return status;
}
