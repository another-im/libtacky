/* Every way creating a frame stream can fail, and that each one leaves
 * nothing behind - no socket name, no private directory, no thread:
 *
 *   - a directory so long the bound socket's path, or the name it is
 *     linked to, does not fit a sockaddr_un;
 *   - socket(), bind(), chmod(), link() (other than EEXIST), listen() and
 *     pipe() refusing;
 *   - link() finding every one of its eight random names taken;
 *   - /dev/urandom unreadable (the names come from rand() instead);
 *   - send() to a reader failing (EPIPE): that reader is dropped;
 *   - the writer thread's poll() failing for good (EBADF after an EINTR):
 *     it stops, and destroy still joins it.
 *
 * As in test_stream_bind, the stream code is linked statically into this
 * binary, so its calls to these land in the definitions here, which fail
 * when asked and otherwise pass through to the real ones. */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "rtcmv_internal.h"

#include <assert.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

/* ---- the interposed calls ------------------------------------------- */

static int g_fail_socket, g_fail_bind, g_fail_chmod, g_fail_listen,
           g_fail_pipe, g_fail_urandom;
static int g_link_errno;          /* link fails with this, 0: does not */
static int g_link_calls;
static atomic_int g_poll_fail;    /* polls left to fail: EBADF, then EINTR */
static atomic_int g_poll_failed;

#define REAL(name, type) ((type)dlsym(RTLD_NEXT, name))

int socket(int domain, int type, int proto)
{
    if (g_fail_socket) { errno = EMFILE; return -1; }
    return REAL("socket", int (*)(int, int, int))(domain, type, proto);
}

int bind(int fd, const struct sockaddr *a, socklen_t len)
{
    if (g_fail_bind) { errno = EADDRINUSE; return -1; }
    return REAL("bind", int (*)(int, const struct sockaddr *, socklen_t))(fd, a, len);
}

int chmod(const char *path, mode_t mode)
{
    if (g_fail_chmod) { errno = EPERM; return -1; }
    return REAL("chmod", int (*)(const char *, mode_t))(path, mode);
}

int link(const char *from, const char *to)
{
    g_link_calls++;
    if (g_link_errno) { errno = g_link_errno; return -1; }
    return REAL("link", int (*)(const char *, const char *))(from, to);
}

int listen(int fd, int backlog)
{
    if (g_fail_listen) { errno = EOPNOTSUPP; return -1; }
    return REAL("listen", int (*)(int, int))(fd, backlog);
}

int pipe(int fds[2])
{
    if (g_fail_pipe) { errno = EMFILE; return -1; }
    return REAL("pipe", int (*)(int *))(fds);
}

int open(const char *path, int flags, ...)
{
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (g_fail_urandom && strcmp(path, "/dev/urandom") == 0) { errno = ENOENT; return -1; }
    return REAL("open", int (*)(const char *, int, ...))(path, flags, mode);
}

static atomic_int g_fail_send, g_send_failed;
ssize_t send(int fd, const void *buf, size_t len, int flags)
{
    if (atomic_load(&g_fail_send)) {
        atomic_fetch_add(&g_send_failed, 1);
        errno = EPIPE;
        return -1;
    }
    return REAL("send", ssize_t (*)(int, const void *, size_t, int))(fd, buf, len, flags);
}

int poll(struct pollfd *p, nfds_t n, int timeout)
{
    const int left = atomic_load(&g_poll_fail);
    if (left > 0) {
        atomic_fetch_sub(&g_poll_fail, 1);
        atomic_fetch_add(&g_poll_failed, 1);
        errno = left > 1 ? EINTR : EBADF;
        return -1;
    }
    return REAL("poll", int (*)(struct pollfd *, nfds_t, int))(p, n, timeout);
}

/* ---- helpers --------------------------------------------------------- */

static char g_base[64];

/* Entries in dir, "." and ".." not counted. */
static int entries(const char *dir)
{
    DIR *d = opendir(dir);
    assert(d);
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)))
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) n++;
    closedir(d);
    return n;
}

/* A directory under g_base whose path is exactly len characters. */
static void long_dir(char *out, size_t cap, size_t len)
{
    const size_t bl = strlen(g_base);
    assert(len > bl + 1 && len < cap);
    memcpy(out, g_base, bl);
    out[bl] = '/';
    memset(out + bl + 1, 'd', len - bl - 1);
    out[len] = 0;
    assert(mkdir(out, 0700) == 0);
}

/* A create that must fail and leave dir as empty as it was. */
static void must_fail(const char *dir, const char *why)
{
    RtcmvStream *s = rtcmv_stream_create(dir);
    if (s) {
        fprintf(stderr, "stream_create succeeded despite %s\n", why);
        abort();
    }
    assert(entries(dir) == 0);
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_DEBUG, NULL);
    snprintf(g_base, sizeof(g_base), "/tmp/rtcmv-se-XXXXXX");
    assert(mkdtemp(g_base));

    /* Too long for the bound socket's path (dir + "/.tv-XXXXXX/s" past
     * 107 characters), and long enough for that but not for the name it
     * is linked to (dir + "/tv-<16 hex>.sock"). */
    char d1[128], d2[128];
    long_dir(d1, sizeof(d1), 100);
    must_fail(d1, "a bound path past sun_path");
    long_dir(d2, sizeof(d2), 90);
    must_fail(d2, "a name past sun_path");
    rmdir(d1);
    rmdir(d2);

    g_fail_socket = 1; must_fail(g_base, "socket failing"); g_fail_socket = 0;
    g_fail_bind = 1;   must_fail(g_base, "bind failing");   g_fail_bind = 0;
    g_fail_chmod = 1;  must_fail(g_base, "chmod failing");  g_fail_chmod = 0;

    g_link_errno = EPERM;          /* a filesystem without hard links */
    g_link_calls = 0;
    must_fail(g_base, "link failing");
    assert(g_link_calls == 1);     /* not retried: only a taken name is */
    g_link_errno = EEXIST;         /* every name taken: eight tries */
    g_link_calls = 0;
    must_fail(g_base, "every name taken");
    assert(g_link_calls == 8);
    g_link_errno = 0;

    g_fail_listen = 1; must_fail(g_base, "listen failing"); g_fail_listen = 0;
    g_fail_pipe = 1;   must_fail(g_base, "pipe failing");   g_fail_pipe = 0;

    /* No /dev/urandom: a name all the same, and a working stream. */
    g_fail_urandom = 1;
    RtcmvStream *s = rtcmv_stream_create(g_base);
    g_fail_urandom = 0;
    assert(s);
    const char *name = rtcmv_stream_name(s);
    assert(strncmp(name, g_base, strlen(g_base)) == 0 && strstr(name, "/tv-"));
    const intptr_t fd = rtcmv_stream_connect(name);
    assert(fd >= 0);
    close((int)fd);
    rtcmv_stream_destroy(s);
    assert(entries(g_base) == 0);

    /* A reader the writer cannot send to (EPIPE) is dropped: it sees the
     * stream end. */
    s = rtcmv_stream_create(g_base);
    assert(s);
    const intptr_t rfd = rtcmv_stream_connect(rtcmv_stream_name(s));
    assert(rfd >= 0);
    atomic_store(&g_fail_send, 1);
    static uint8_t px[16 * 16 * 3 / 2];
    for (int i = 0; i < 500 && !atomic_load(&g_send_failed); i++) {
        assert(rtcmv_stream_publish(s, px, 16, px + 256, 8, px + 320, 8,
                                    16, 16, i, 1) == 0);
        usleep(2000);
    }
    assert(atomic_load(&g_send_failed) >= 1);
    char c;
    assert(read((int)rfd, &c, 1) == 0);           /* closed by the writer */
    atomic_store(&g_fail_send, 0);
    close((int)rfd);
    rtcmv_stream_destroy(s);
    assert(entries(g_base) == 0);

    /* The writer's poll failing for good: the thread stops (after riding
     * out an EINTR); destroy still joins it and removes the name. */
    atomic_store(&g_poll_fail, 2);
    s = rtcmv_stream_create(g_base);
    assert(s);
    for (int i = 0; i < 500 && atomic_load(&g_poll_failed) < 2; i++) usleep(2000);
    assert(atomic_load(&g_poll_failed) == 2);
    rtcmv_stream_destroy(s);
    assert(entries(g_base) == 0);

    assert(rmdir(g_base) == 0);
    puts("test_stream_errors: ok");
    return 0;
}
