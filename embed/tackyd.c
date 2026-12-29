/*
 * tackyd.c - dist/tackyd-json: the backend as a daemon, a host of tacky.h
 * like any other, speaking the JSON contract over stdin and stdout.
 *
 * Both directions carry frames "<byte count>\n<payload>": the count in
 * decimal, then that many bytes of UTF-8 JSON, nothing after them. The
 * arguments go to tacky_create as they are (tacky_type's options and the
 * --debug-* flags). The end of stdin between frames, SIGTERM or SIGINT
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
 *
 * On Windows (dist/tackyd-json.exe) the same holds with what is there
 * instead: Ctrl-C, Ctrl-Break and the console's close stop it as the signals
 * do; a parent with no console ends stdin. The arguments are taken as UTF-16
 * and given on as UTF-8.
 */
#ifdef _WIN32
#include <windows.h>
#include <shellapi.h>
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#ifndef _WIN32
#include <poll.h>
#endif
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <sys/select.h>
#include <unistd.h>
#endif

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
static atomic_int stopping;         /* the loop is over: writes are bounded */

#ifdef _WIN32
/* Nothing here waits in a call that cannot be left: a ReadFile and a
 * WriteFile each have a thread of their own, and the process ends over one
 * that is still waiting. (Cancelling them is no answer: it needs a driver
 * that takes it, and hits nothing between two calls.) */
static HANDLE in_h, out_h;
static HANDLE stop_ev;              /* a console event, or the reader is done */
static HANDLE ended_ev;             /* the backend is destroyed */
static CRITICAL_SECTION send_lock;  /* the reader's tacky_send against the stop */
static int closed;                  /* under send_lock: no more tacky_send */
static int read_status;
static HANDLE out_free;             /* signalled: the writer has no frame */
static HANDLE out_full;             /* signalled: it has one */
static char *out_frame;
static size_t out_len;
static atomic_ulong out_moved;      /* the writer's pieces, to see it move */
static atomic_int out_failed;

static DWORD WINAPI write_frames(LPVOID arg) {
    (void)arg;
    for (;;) {
        size_t at = 0;

        WaitForSingleObject(out_full, INFINITE);
        while (at < out_len && !atomic_load(&out_failed)) {
            DWORD w = 0;

            if (!WriteFile(out_h, out_frame + at, out_len - at > CHUNK ? CHUNK : (DWORD)(out_len - at), &w, NULL)) {
                atomic_store(&out_failed, (int)GetLastError());
            } else if (w == 0) {
                Sleep(10);          /* a non-blocking pipe that is full */
            } else {
                atomic_fetch_add(&out_moved, 1);
            }
            at += w;
        }
        free(out_frame);
        SetEvent(out_free);
    }
    return 0;
}

/* Until the writer has no frame: 1, or 0 once, stopping, it has not moved
 * for STOP_WRITE_MS. */
static int out_ready(void) {
    unsigned long moved = atomic_load(&out_moved), now;
    int still = 0;

    while (WaitForSingleObject(out_free, 50) == WAIT_TIMEOUT) {
        now = atomic_load(&out_moved);
        still = atomic_load(&stopping) && now == moved ? still + 50 : 0;
        moved = now;
        if (still >= STOP_WRITE_MS) return 0;
    }
    return 1;
}

static void on_emit(void *ud, const char *json, size_t len) {
    char head[32];
    size_t hn = (size_t)snprintf(head, sizeof head, "%llu\n", (unsigned long long)len);
    int dead = 0, error = 0;

    (void)ud;
    pthread_mutex_lock(&out_lock);
    if (!out_dead) {
        if (!out_ready()) {
            dead = 1;
        } else if ((error = atomic_load(&out_failed)) != 0 || !(out_frame = malloc(hn + len))) {
            dead = 1;
            SetEvent(out_free);
        } else {
            memcpy(out_frame, head, hn);
            memcpy(out_frame + hn, json, len);
            out_len = hn + len;
            SetEvent(out_full);
        }
    }
    if (dead) {
        out_dead = 1;
        if (error) fprintf(stderr, "tackyd-json: writing stdout: error %d: frames to stdout are dropped from here on\n", error);
        else fprintf(stderr, "tackyd-json: %s: frames to stdout are dropped from here on\n",
                     atomic_load(&stopping) ? "stopping, and stdout takes nothing" : "out of memory");
    }
    pthread_mutex_unlock(&out_lock);
}
#else
static volatile sig_atomic_t stopped;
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
#endif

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

#ifdef _WIN32
/* Ctrl-C, Ctrl-Break, the console closed, on a thread of the system's. For
 * the last the process ends as this returns, so it waits for the backend's
 * destroy (Windows allows it about five seconds). */
static BOOL WINAPI on_console(DWORD what) {
    SetEvent(stop_ev);
    if (what != CTRL_C_EVENT && what != CTRL_BREAK_EVENT) WaitForSingleObject(ended_ev, STOP_DESTROY_MS);
    return TRUE;
}

/* The reader's thread: stdin until its end, a stream out of step, or the stop. */
static DWORD WINAPI read_stdin(LPVOID arg) {
    char *buf = NULL;
    size_t have = 0, cap = 0;

    while (read_status == 0) {
        DWORD n = 0, e = 0;
        int stop;

        if (cap - have < CHUNK && !(buf = realloc(buf, cap = 2 * cap + CHUNK))) {
            fprintf(stderr, "tackyd-json: out of memory\n");
            read_status = 1;
            break;
        }
        if (!ReadFile(in_h, buf + have, cap - have > (1u << 30) ? 1u << 30 : (DWORD)(cap - have), &n, NULL)) {
            e = GetLastError();
            n = 0;
            /* (Ctrl-C at a console ends the read under way) */
            if (e == ERROR_OPERATION_ABORTED) continue;
            if (e != ERROR_BROKEN_PIPE && e != ERROR_HANDLE_EOF) {
                fprintf(stderr, "tackyd-json: reading stdin: error %lu\n", (unsigned long)e);
                read_status = 1;
                break;
            }
        }
        if (n == 0) {  /* the end of stdin */
            if (have > 0) {
                fprintf(stderr, "tackyd-json: stdin ended inside a frame (%llu bytes of it dropped)\n",
                        (unsigned long long)have);
                read_status = 1;
            }
            break;
        }
        have += n;
        EnterCriticalSection(&send_lock);
        stop = closed;
        if (!stop) read_status = take_frames(arg, buf, &have);
        LeaveCriticalSection(&send_lock);
        if (stop) return 0;
    }
    SetEvent(stop_ev);
    return 0;
}

/* The command line's arguments but the first, as UTF-8, NULL after the last. */
static char **arguments(void) {
    int n = 0, i;
    wchar_t **w = CommandLineToArgvW(GetCommandLineW(), &n);
    char **out = w ? calloc((size_t)n + 1, sizeof *out) : NULL;

    for (i = 1; out && i < n; i++) {
        int len = WideCharToMultiByte(CP_UTF8, 0, w[i], -1, NULL, 0, NULL, NULL);
        if (len <= 0 || !(out[i - 1] = malloc((size_t)len))) return NULL;
        WideCharToMultiByte(CP_UTF8, 0, w[i], -1, out[i - 1], len, NULL, NULL);
    }
    if (w) LocalFree(w);
    return out;
}

int main(void) {
    char **args = arguments();
    HANDLE nul;
    int status;
    tacky *t;

    if (!args) { fprintf(stderr, "tackyd-json: the arguments could not be read\n"); return 1; }
    in_h = GetStdHandle(STD_INPUT_HANDLE);
    if (!in_h || in_h == INVALID_HANDLE_VALUE) {
        fprintf(stderr, "tackyd-json: stdin is not open: there is nothing to read requests from\n");
        return 1;
    }
    out_h = GetStdHandle(STD_OUTPUT_HANDLE);
    if (!out_h || out_h == INVALID_HANDLE_VALUE) {
        fprintf(stderr, "tackyd-json: stdout is not open: there is nowhere to answer\n");
        return 1;
    }
    /* The two are this file's alone. Windows holds any call on a pipe
     * (GetFileType too) until the ReadFile that waits on it returns, and
     * the backend looks at its standard handles as it starts (Tcl's
     * channels, a media DLL's C runtime): it would wait for the parent's
     * next request, and the parent for its first answer. */
    nul = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
        OPEN_EXISTING, 0, NULL);
    if (nul == INVALID_HANDLE_VALUE) nul = NULL;
    SetStdHandle(STD_INPUT_HANDLE, nul);
    SetStdHandle(STD_OUTPUT_HANDLE, nul);
    InitializeCriticalSection(&send_lock);
    stop_ev = CreateEventW(NULL, TRUE, FALSE, NULL);
    ended_ev = CreateEventW(NULL, TRUE, FALSE, NULL);
    out_free = CreateEventW(NULL, FALSE, TRUE, NULL);
    out_full = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!stop_ev || !ended_ev || !out_free || !out_full || !CreateThread(NULL, 0, write_frames, NULL, 0, NULL)) {
        fprintf(stderr, "tackyd-json: cannot start: error %lu\n", (unsigned long)GetLastError());
        return 1;
    }
    t = tacky_create((const char *const *)args, on_emit, NULL);
    if (!t) { fprintf(stderr, "tackyd-json: cannot start the backend\n"); return 1; }
    SetConsoleCtrlHandler(on_console, TRUE);
    if (!CreateThread(NULL, 0, read_stdin, t, 0, NULL)) {
        fprintf(stderr, "tackyd-json: cannot start: error %lu\n", (unsigned long)GetLastError());
        read_status = 1;
        SetEvent(stop_ev);
    }
    WaitForSingleObject(stop_ev, INFINITE);
    atomic_store(&stopping, 1);
    EnterCriticalSection(&send_lock);
    closed = 1;
    status = read_status;
    LeaveCriticalSection(&send_lock);
    tacky_destroy_wait(t, STOP_DESTROY_MS);
    /* The last frame, unless nobody takes it. */
    out_ready();
    SetEvent(ended_ev);
    fflush(stderr);
    ExitProcess((UINT)status);
}
#else
static void on_signal(int sig) {
    (void)sig;
    stopped = 1;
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
#endif
