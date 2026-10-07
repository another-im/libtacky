/*
 * tackyd.c - dist/tackyd-json: the backend as a daemon, a host of tacky.h
 * like any other, speaking the JSON contract over stdin and stdout.
 *
 * Both directions carry frames "<byte count>\n<payload>": the count in
 * decimal, then that many bytes of UTF-8 JSON, nothing after them. The
 * arguments go to tacky_create as they are (tacky_type's options, the
 * --debug-* flags, the -directory secret files; the boot reads its
 * environment too). The end of stdin, SIGTERM or SIGINT stops the backend
 * (tacky::backend destroy closes every session politely) and exits 0. A length line
 * that is not a byte count means the stream is out of step and nothing
 * after it can be framed: that ends it too, with 1.
 */
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <unistd.h>

#include "tacky.h"

#define MAX_FRAME (256u * 1024 * 1024)
#define MAX_DIGITS 12
#define CHUNK (1u << 16)

/* A frame is written as two pieces; the lock keeps them together. */
static pthread_mutex_t out_lock = PTHREAD_MUTEX_INITIALIZER;
static volatile sig_atomic_t stopped;

static void on_emit(void *ud, const char *json, size_t len) {
    (void)ud;
    pthread_mutex_lock(&out_lock);
    fprintf(stdout, "%zu\n", len);
    fwrite(json, 1, len, stdout);
    fflush(stdout);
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
    memmove(buf, buf + at, *have - at);
    *have -= at;
    return 0;
}

int main(int argc, char **argv) {
    struct sigaction sa = { .sa_handler = on_signal };  /* no SA_RESTART */
    sigset_t term, unblocked;
    char *buf = NULL;
    size_t have = 0, cap = 0;
    int status = 0;
    tacky *t;

    (void)argc;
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
        if (pselect(1, &in, NULL, NULL, NULL, &unblocked) < 0) continue;  /* EINTR: a signal */
        if (cap - have < CHUNK && !(buf = realloc(buf, cap = 2 * cap + CHUNK))) { perror("tackyd-json"); status = 1; break; }
        n = read(0, buf + have, cap - have);
        if (n <= 0) break;  /* the end of stdin */
        have += (size_t)n;
        status = take_frames(t, buf, &have);
    }
    tacky_destroy(t);
    free(buf);
    return status;
}
