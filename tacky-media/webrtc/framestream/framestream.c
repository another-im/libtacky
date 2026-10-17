/* Frame stream writer: one reader at a time on a Unix socket (POSIX) or
 * a named pipe (Windows). publish() only fills a mailbox; a writer
 * thread sends whole frames, so a slow or absent reader never blocks the
 * decode / capture thread - it just skips to the newest frame. */

#define _GNU_SOURCE
#define _CRT_RAND_S
#include "framestream_internal.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <sddl.h>
/* Native threads: the MSVC-runtime builds (clang-cl) have no pthreads. */
typedef CRITICAL_SECTION lock_t;
#define lock_init(l)    InitializeCriticalSection(l)
#define lock_free(l)    DeleteCriticalSection(l)
#define lock_take(l)    EnterCriticalSection(l)
#define lock_give(l)    LeaveCriticalSection(l)
#define THREAD_FN       DWORD WINAPI
#define THREAD_RETURN   return 0
#else
#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
typedef pthread_mutex_t lock_t;
#define lock_init(l)    pthread_mutex_init(l, NULL)
#define lock_free(l)    pthread_mutex_destroy(l)
#define lock_take(l)    pthread_mutex_lock(l)
#define lock_give(l)    pthread_mutex_unlock(l)
#define THREAD_FN       void *
#define THREAD_RETURN   return NULL
#endif

#ifdef MSG_NOSIGNAL
#define SEND_FLAGS MSG_NOSIGNAL
#else
#define SEND_FLAGS 0             /* SO_NOSIGPIPE on the socket instead */
#endif

static void fill_rand_hex(char *dst, int hexchars)
{
    static const char hx[] = "0123456789abcdef";
    unsigned char rnd[32];
    int n = (hexchars + 1) / 2;
    if (n > (int)sizeof(rnd)) n = sizeof(rnd);
    int got = 0;
#ifdef _WIN32
    for (unsigned int r; got < n && rand_s(&r) == 0; got++) rnd[got] = (unsigned char)r;
#else
    int rf = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (rf >= 0) { got = (int)read(rf, rnd, n); close(rf); }
#endif
    if (got != n) {                       /* fallback - not crypto here */
        for (int i = 0; i < n; i++) rnd[i] = (unsigned char)(rand() ^ (i * 131));
    }
    for (int i = 0; i < hexchars; i++)
        dst[i] = hx[(rnd[i / 2] >> (4 * (1 - (i & 1)))) & 0xF];
    dst[hexchars] = 0;
}

/* One frame in wire form. */

typedef struct {
    uint8_t *buf;
    size_t   len, cap;
} Frame;

static void put_u16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put_u32(uint8_t *p, uint32_t v)
{
    for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}
static void put_u64(uint8_t *p, uint64_t v)
{
    for (int i = 0; i < 8; i++) p[i] = (uint8_t)(v >> (8 * i));
}

static void copy_plane(uint8_t *dst, const uint8_t *src, int src_stride, int w, int h)
{
    if (src_stride == w) { memcpy(dst, src, (size_t)w * h); return; }
    for (int row = 0; row < h; row++)
        memcpy(dst + (size_t)row * w, src + (size_t)row * src_stride, (size_t)w);
}

static int frame_fill(Frame *f,
                      const uint8_t *y, int sy, const uint8_t *u, int su,
                      const uint8_t *v, int sv, int w, int h,
                      int64_t pts_ns, int keyframe)
{
    const size_t payload = tfs_i420_bytes(w, h);
    if (payload == 0 || payload > TFS_FRAME_MAX_PAYLOAD) return -1;   /* 0: a size out of range */
    const size_t need = TFS_FRAME_HEADER_BYTES + payload;
    if (need > f->cap) {
        uint8_t *nb = realloc(f->buf, need);
        if (!nb) return -1;
        f->buf = nb;
        f->cap = need;
    }
    uint8_t *p = f->buf;
    put_u32(p + 0,  TFS_FRAME_MAGIC);
    put_u16(p + 4,  TFS_FRAME_VERSION);
    put_u16(p + 6,  TFS_FRAME_HEADER_BYTES);
    put_u32(p + 8,  TFS_FMT_I420);
    put_u32(p + 12, keyframe ? 1u : 0u);
    put_u32(p + 16, (uint32_t)w);
    put_u32(p + 20, (uint32_t)h);
    put_u32(p + 24, (uint32_t)payload);
    put_u32(p + 28, 0);
    put_u64(p + 32, (uint64_t)pts_ns);

    const int cw = (w + 1) / 2, ch = (h + 1) / 2;
    uint8_t *dst = p + TFS_FRAME_HEADER_BYTES;
    copy_plane(dst, y, sy, w, h);
    dst += (size_t)w * h;
    copy_plane(dst, u, su, cw, ch);
    dst += (size_t)cw * ch;
    copy_plane(dst, v, sv, cw, ch);
    f->len = need;
    return 0;
}

/* The stream. */

struct TfsStream {
    char            name[128];
#ifdef _WIN32
    HANDLE          th;
#else
    pthread_t       th;
#endif
    int             have_thread;
    atomic_int      stop;

    lock_t          mu;
    Frame           mbox;        /* newest unsent frame, under mu        */
    int             mbox_full;
    Frame           send;        /* writer thread only                   */

#ifdef _WIN32
    HANDLE               wake;   /* auto-reset                           */
    HANDLE               listen; /* the instance awaiting a reader       */
    PSECURITY_DESCRIPTOR sd;
#else
    int             lfd;
    int             wake[2];
#endif
};

const char *tfs_stream_name(const TfsStream *s)
{
    return s ? s->name : NULL;
}

/* Swap the mailbox into the send buffer. Returns 1 when there was one. */
static int take_mailbox(TfsStream *s)
{
    int got = 0;
    lock_take(&s->mu);
    if (s->mbox_full) {
        Frame t = s->send;
        s->send = s->mbox;
        s->mbox = t;
        s->mbox_full = 0;
        got = 1;
    }
    lock_give(&s->mu);
    return got;
}

static void wake_writer(TfsStream *s);

int tfs_stream_publish(TfsStream *s,
                         const uint8_t *y, int sy,
                         const uint8_t *u, int su,
                         const uint8_t *v, int sv,
                         int w, int h, int64_t pts_ns, int keyframe)
{
    if (!s || !y || !u || !v || w <= 0 || h <= 0) return -1;
    lock_take(&s->mu);
    const int rc = frame_fill(&s->mbox, y, sy, u, su, v, sv, w, h, pts_ns, keyframe);
    if (rc == 0) s->mbox_full = 1;
    lock_give(&s->mu);
    if (rc == 0) wake_writer(s);
    return rc;
}

#ifndef _WIN32

/* POSIX: a Unix socket. */

static void set_flags(int fd, int nonblock)
{
    fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC);
    if (nonblock) fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
}

static void wake_writer(TfsStream *s)
{
    const char b = 1;
    ssize_t r = write(s->wake[1], &b, 1);     /* full pipe = already woken */
    (void)r;
}

static int make_addr(const char *path, struct sockaddr_un *a)
{
    if (strlen(path) >= sizeof(a->sun_path)) return -1;
    memset(a, 0, sizeof(*a));
    a->sun_family = AF_UNIX;
    memcpy(a->sun_path, path, strlen(path) + 1);
    return 0;
}

/* A connection while a reader is served is held back this long before it
 * replaces the reader: what connects only to see whether the stream is
 * alive (a sweep, another backend's on the same frame directory) goes
 * before that, and the reader it would have cut off keeps its picture. A
 * real newcomer waits that much for its first frame. */
#define PENDING_MS 150

static int64_t mono_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static THREAD_FN writer_main(void *arg)
{
    TfsStream *s = arg;
    int    client = -1;
    int    sending = 0;
    int    replay = 0;       /* a new reader gets the last frame again */
    int    have_last = 0;
    size_t off = 0;
    int    pending = -1;     /* a second connection, not the reader yet */
    int64_t pending_since = 0;

    while (!atomic_load(&s->stop)) {
        if (client >= 0 && !sending) {
            if (take_mailbox(s)) {
                have_last = 1;
                sending = 1;
            } else if (replay && have_last) {
                sending = 1;
            }
            replay = 0;
            off = 0;
        }

        /* poll() leaves out a negative descriptor: no reader, none held. */
        struct pollfd p[4] = {
            { s->wake[0], POLLIN, 0 },
            { s->lfd, POLLIN, 0 },
            { client, (short)(POLLIN | (sending ? POLLOUT : 0)), 0 },
            { pending, POLLIN, 0 },
        };
        int64_t wait = -1;
        if (pending >= 0) {
            wait = PENDING_MS - (mono_ms() - pending_since);
            if (wait < 0) wait = 0;
        }
        if (poll(p, 4, (int)wait) < 0) {
            if (errno == EINTR) continue;
            TFS_ERR("stream %s: poll: %s", s->name, strerror(errno));
            break;
        }
        if (p[0].revents) {
            char junk[64];
            while (read(s->wake[0], junk, sizeof(junk)) > 0) {}
        }
        if (p[1].revents & POLLIN) {
            const int c = accept(s->lfd, NULL, NULL);
            if (c >= 0) {
                set_flags(c, 1);
#ifdef SO_NOSIGPIPE
                const int one = 1;
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
                const int sndbuf = 1 << 20;
                setsockopt(c, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));
                if (client < 0) {
                    client = c;
                    sending = 0;
                    replay = 1;
                } else {
                    /* Held back: the newest of them replaces the reader
                     * once it has kept quiet for PENDING_MS. */
                    if (pending >= 0) close(pending);
                    pending = c;
                    pending_since = mono_ms();
                }
                continue;        /* p[2], p[3] described the old ones */
            }
        }
        if (pending >= 0 && p[3].revents) {
            /* A reader never writes nor goes this soon: a sweep's probe. */
            close(pending);
            pending = -1;
        } else if (pending >= 0 && mono_ms() - pending_since >= PENDING_MS) {
            TFS_INFO("stream %s: a new reader replaces the current one", s->name);
            if (client >= 0) close(client);
            client = pending;
            pending = -1;
            sending = 0;
            replay = 1;
            continue;
        }
        if (client < 0 || !p[2].revents) continue;

        if (p[2].revents & (POLLIN | POLLHUP | POLLERR)) {
            char junk[256];
            const ssize_t r = recv(client, junk, sizeof(junk), 0);
            if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
                close(client);
                client = -1;
                sending = 0;
                continue;
            }
        }
        if (sending && (p[2].revents & POLLOUT)) {
            const ssize_t n = send(client, s->send.buf + off, s->send.len - off, SEND_FLAGS);
            if (n > 0) {
                off += (size_t)n;
                if (off == s->send.len) sending = 0;
            } else if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                close(client);
                client = -1;
                sending = 0;
            }
        }
    }
    if (client >= 0) close(client);
    if (pending >= 0) close(pending);
    THREAD_RETURN;
}

TfsStream *tfs_stream_create(const char *dir)
{
    if (!dir || !*dir) {
        dir = getenv("TMPDIR");
        if (!dir || !*dir) dir = "/tmp";
    }
    TfsStream *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->lfd = -1;
    s->wake[0] = s->wake[1] = -1;
    lock_init(&s->mu);

    /* The socket is bound inside a private 0700 directory and made 0600
     * there before it gets its name: bound straight at its name, it would
     * sit at the umask's mode until the chmod, and in a directory others
     * can reach (/tmp, the TMPDIR fallback) another local user could
     * connect in that window and receive the decoded far-end video. The
     * name is then a hard link to the bound inode, which connect resolves
     * like the bound path, and link() fails rather than replace a name
     * already taken.
     *
     * Android's SELinux policy denies apps link() on their own files
     * (`neverallow all_untrusted_apps file_type:file link`, and the default
     * create_file_perms carry no link since 2015), so there every stream
     * failed and a call had no video (the user's Pixel 9, 2026-10-17:
     * "avc: denied { link } ... tclass=sock_file"). There the bound socket
     * is renamed to its name instead, which those perms do allow: the same
     * inode, already 0600, moved out of the private directory. rename()
     * would replace a name already taken, so a name that exists is passed
     * over first; in a sticky /tmp another user's file cannot be replaced
     * anyway. */
    struct sockaddr_un a;
    char priv[sizeof(s->name)], bound[sizeof(s->name) + 2];
    if (snprintf(priv, sizeof(priv), "%s/.tv-XXXXXX", dir) >= (int)sizeof(priv)
            || !mkdtemp(priv)) {
        TFS_ERR("stream_create: private directory under %s: %s", dir, strerror(errno));
        goto fail;
    }
    snprintf(bound, sizeof(bound), "%s/s", priv);
    if (make_addr(bound, &a) != 0) {
        TFS_ERR("stream_create: socket path too long: %s", bound);
        rmdir(priv);
        goto fail;
    }
    s->lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (s->lfd < 0) {
        TFS_ERR("stream_create: socket: %s", strerror(errno));
        rmdir(priv);
        goto fail;
    }
    set_flags(s->lfd, 1);
    if (bind(s->lfd, (struct sockaddr *)&a, sizeof(a)) != 0 || chmod(bound, 0600) != 0) {
        TFS_ERR("stream_create: bind %s: %s", bound, strerror(errno));
        unlink(bound);
        rmdir(priv);
        goto fail;
    }
    int named = 0;
    for (int attempt = 0; attempt < 8 && !named; attempt++) {
        char h[17];
        fill_rand_hex(h, 16);
        snprintf(s->name, sizeof(s->name), "%s/tv-%s.sock", dir, h);
        struct sockaddr_un na;
        if (make_addr(s->name, &na) != 0) {
            TFS_ERR("stream_create: socket path too long: %s", s->name);
            break;
        }
        if (link(bound, s->name) == 0) {
            named = 1;
        } else if (errno == EACCES || errno == EPERM) {
            struct stat st;
            if (lstat(s->name, &st) == 0) continue;
            if (rename(bound, s->name) == 0) {
                named = 1;
            } else {
                TFS_ERR("stream_create: rename %s: %s", s->name, strerror(errno));
                break;
            }
        } else if (errno != EEXIST) {
            TFS_ERR("stream_create: link %s: %s", s->name, strerror(errno));
            break;
        }
    }
    unlink(bound);
    rmdir(priv);
    if (!named) goto fail;
    if (listen(s->lfd, 4) != 0) {
        TFS_ERR("stream_create: %s: %s", s->name, strerror(errno));
        goto fail_unlink;
    }
    if (pipe(s->wake) != 0) goto fail_unlink;
    set_flags(s->wake[0], 1);
    set_flags(s->wake[1], 1);

    if (pthread_create(&s->th, NULL, writer_main, s) != 0) goto fail_unlink;
    s->have_thread = 1;
    TFS_INFO("stream %s serving", s->name);
    return s;

fail_unlink:
    unlink(s->name);
fail:
    s->name[0] = 0;
    tfs_stream_destroy(s);
    return NULL;
}

void tfs_stream_destroy(TfsStream *s)
{
    if (!s) return;
    if (s->have_thread) {
        atomic_store(&s->stop, 1);
        wake_writer(s);
        pthread_join(s->th, NULL);
    }
    if (s->lfd >= 0) close(s->lfd);
    if (s->name[0]) unlink(s->name);
    if (s->wake[0] >= 0) close(s->wake[0]);
    if (s->wake[1] >= 0) close(s->wake[1]);
    lock_free(&s->mu);
    free(s->mbox.buf);
    free(s->send.buf);
    free(s);
}

intptr_t tfs_stream_connect(const char *name)
{
    struct sockaddr_un a;
    if (!name || make_addr(name, &a) != 0) return -1;
    const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    set_flags(fd, 0);
#ifdef SO_NOSIGPIPE
    const int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    if (connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

int tfs_stream_sweep(const char *dir)
{
    if (!dir || !*dir) return 0;
    DIR *d = opendir(dir);
    if (!d) return 0;
    int removed = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        const size_t n = strlen(e->d_name);
        if (n < 8 || strncmp(e->d_name, "tv-", 3) != 0 ||
            strcmp(e->d_name + n - 5, ".sock") != 0)
            continue;
        char path[512];
        snprintf(path, sizeof(path), "%s/%s", dir, e->d_name);
        struct stat st;
        if (lstat(path, &st) != 0 || !S_ISSOCK(st.st_mode)) continue;
        struct sockaddr_un a;
        if (make_addr(path, &a) != 0) continue;
        const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) continue;
        const int dead = connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0 &&
                         errno == ECONNREFUSED;
        close(fd);
        if (dead && unlink(path) == 0) removed++;
    }
    closedir(d);
    return removed;
}

#else

/* Windows: a named pipe. */

static void wake_writer(TfsStream *s)
{
    SetEvent(s->wake);
}

/* Only the current user may connect; the default DACL lets anyone read. */
static PSECURITY_DESCRIPTOR owner_only_sd(void)
{
    HANDLE tok = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &tok)) return NULL;
    DWORD n = 0;
    GetTokenInformation(tok, TokenUser, NULL, 0, &n);
    TOKEN_USER *tu = n ? malloc(n) : NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    LPSTR sid = NULL;
    if (tu && GetTokenInformation(tok, TokenUser, tu, n, &n) &&
        ConvertSidToStringSidA(tu->User.Sid, &sid)) {
        char sddl[256];
        snprintf(sddl, sizeof(sddl), "D:P(A;;GA;;;%s)", sid);
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorA(sddl, SDDL_REVISION_1, &sd, NULL))
            sd = NULL;
        LocalFree(sid);
    }
    free(tu);
    CloseHandle(tok);
    return sd;
}

static HANDLE new_instance(TfsStream *s, int first)
{
    SECURITY_ATTRIBUTES sa = { sizeof(sa), s->sd, FALSE };
    return CreateNamedPipeA(s->name,
        PIPE_ACCESS_OUTBOUND | FILE_FLAG_OVERLAPPED |
            (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0),
        PIPE_TYPE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_UNLIMITED_INSTANCES, 1 << 20, 0, 0, &sa);
}

/* Begin waiting for a reader on s->listen. Returns 1 when one had already
 * connected (no I/O is pending then, so there is no result to fetch). */
static int start_connect(TfsStream *s, OVERLAPPED *ov)
{
    ResetEvent(ov->hEvent);
    if (ConnectNamedPipe(s->listen, ov)) return 0;
    const DWORD e = GetLastError();
    if (e == ERROR_IO_PENDING) return 0;
    SetEvent(ov->hEvent);             /* other errors surface as a failed connect */
    return e == ERROR_PIPE_CONNECTED;
}

static void drop_client(HANDLE *client, int *writing, OVERLAPPED *wov)
{
    if (*writing) {
        DWORD n;
        CancelIoEx(*client, wov);
        GetOverlappedResult(*client, wov, &n, TRUE);
        *writing = 0;
    }
    ResetEvent(wov->hEvent);
    DisconnectNamedPipe(*client);
    CloseHandle(*client);
    *client = INVALID_HANDLE_VALUE;
}

static THREAD_FN writer_main(void *arg)
{
    TfsStream *s = arg;
    OVERLAPPED cov, wov;
    memset(&cov, 0, sizeof(cov));
    memset(&wov, 0, sizeof(wov));
    cov.hEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
    wov.hEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
    HANDLE client = INVALID_HANDLE_VALUE;
    int writing = 0, replay = 0, have_last = 0;

    int early = start_connect(s, &cov);
    while (!atomic_load(&s->stop)) {
        if (client != INVALID_HANDLE_VALUE && !writing) {
            int go = 0;
            if (take_mailbox(s)) { have_last = 1; go = 1; }
            else if (replay && have_last) go = 1;
            replay = 0;
            if (go) {
                ResetEvent(wov.hEvent);
                if (WriteFile(client, s->send.buf, (DWORD)s->send.len, NULL, &wov) ||
                    GetLastError() == ERROR_IO_PENDING)
                    writing = 1;
                else
                    drop_client(&client, &writing, &wov);
            }
        }

        HANDLE hs[3] = { s->wake, cov.hEvent, wov.hEvent };
        const DWORD r = WaitForMultipleObjects(writing ? 3 : 2, hs, FALSE, INFINITE);
        if (r == WAIT_OBJECT_0 + 1) {
            DWORD n;
            const BOOL ok = early || GetOverlappedResult(s->listen, &cov, &n, FALSE);
            if (ok) {
                if (client != INVALID_HANDLE_VALUE) {
                    TFS_INFO("stream %s: a new reader replaces the current one", s->name);
                    drop_client(&client, &writing, &wov);
                }
                client = s->listen;
                replay = 1;
                s->listen = new_instance(s, 0);
                if (s->listen == INVALID_HANDLE_VALUE) {
                    TFS_ERR("stream %s: CreateNamedPipe: error %lu", s->name, GetLastError());
                    ResetEvent(cov.hEvent);
                    continue;
                }
            } else {
                DisconnectNamedPipe(s->listen);
            }
            early = start_connect(s, &cov);
        } else if (r == WAIT_OBJECT_0 + 2) {
            DWORD n;
            if (GetOverlappedResult(client, &wov, &n, FALSE)) {
                writing = 0;
                ResetEvent(wov.hEvent);
            } else {
                writing = 0;
                drop_client(&client, &writing, &wov);
            }
        } else if (r != WAIT_OBJECT_0) {
            TFS_ERR("stream %s: wait: error %lu", s->name, GetLastError());
            break;
        }
    }
    if (client != INVALID_HANDLE_VALUE) drop_client(&client, &writing, &wov);
    if (s->listen != INVALID_HANDLE_VALUE) {
        DWORD n;
        CancelIoEx(s->listen, &cov);
        GetOverlappedResult(s->listen, &cov, &n, TRUE);
    }
    CloseHandle(cov.hEvent);
    CloseHandle(wov.hEvent);
    THREAD_RETURN;
}

TfsStream *tfs_stream_create(const char *dir)
{
    (void)dir;
    TfsStream *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->listen = INVALID_HANDLE_VALUE;
    lock_init(&s->mu);
    s->wake = CreateEventA(NULL, FALSE, FALSE, NULL);
    s->sd = owner_only_sd();
    if (!s->wake || !s->sd) {
        TFS_ERR("stream_create: setup failed: error %lu", GetLastError());
        goto fail;
    }
    for (int attempt = 0; attempt < 8 && s->listen == INVALID_HANDLE_VALUE; attempt++) {
        char h[25];
        fill_rand_hex(h, 24);
        snprintf(s->name, sizeof(s->name), "\\\\.\\pipe\\tv-%s", h);
        s->listen = new_instance(s, 1);
        if (s->listen == INVALID_HANDLE_VALUE && GetLastError() != ERROR_ACCESS_DENIED) {
            TFS_ERR("stream_create: CreateNamedPipe(%s): error %lu", s->name, GetLastError());
            goto fail;
        }
    }
    if (s->listen == INVALID_HANDLE_VALUE) goto fail;
    s->th = CreateThread(NULL, 0, writer_main, s, 0, NULL);
    if (!s->th) goto fail;
    s->have_thread = 1;
    TFS_INFO("stream %s serving", s->name);
    return s;

fail:
    tfs_stream_destroy(s);
    return NULL;
}

void tfs_stream_destroy(TfsStream *s)
{
    if (!s) return;
    if (s->have_thread) {
        atomic_store(&s->stop, 1);
        wake_writer(s);
        WaitForSingleObject(s->th, INFINITE);
        CloseHandle(s->th);
    }
    if (s->listen != INVALID_HANDLE_VALUE) CloseHandle(s->listen);
    if (s->wake) CloseHandle(s->wake);
    if (s->sd) LocalFree(s->sd);
    lock_free(&s->mu);
    free(s->mbox.buf);
    free(s->send.buf);
    free(s);
}

intptr_t tfs_stream_connect(const char *name)
{
    if (!name || !*name) return -1;
    for (int attempt = 0; attempt < 2; attempt++) {
        HANDLE h = CreateFileA(name, GENERIC_READ, 0, NULL, OPEN_EXISTING, 0, NULL);
        if (h != INVALID_HANDLE_VALUE) return (intptr_t)h;
        if (GetLastError() != ERROR_PIPE_BUSY || !WaitNamedPipeA(name, 1000)) break;
    }
    return -1;
}

int tfs_stream_sweep(const char *dir)
{
    (void)dir;                   /* a pipe goes with its last handle */
    return 0;
}

#endif
