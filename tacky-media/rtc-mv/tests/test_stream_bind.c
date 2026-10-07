/* A frame stream's socket is never reachable by another user, not even
 * for the moment between bind() and the chmod: under a umask of 0, in a
 * directory anyone may enter (as /tmp is, the fallback), bind() leaves a
 * socket file at mode 0777 until it is changed, and another local user
 * could connect in that window and receive the decoded far-end video.
 *
 * bind() is wrapped here: the stream code is linked statically into this
 * binary, so its call lands in this definition, which binds through the
 * real one and then looks at what it made -- the socket's own mode and
 * its directory's -- before the stream code gets to do anything else. */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "rtcmv_internal.h"

#include <assert.h>
#include <dirent.h>
#include <dlfcn.h>
#include <libgen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static int g_binds, g_exposed;

int bind(int fd, const struct sockaddr *addr, socklen_t len)
{
    int (*real)(int, const struct sockaddr *, socklen_t) =
        (int (*)(int, const struct sockaddr *, socklen_t))dlsym(RTLD_NEXT, "bind");
    const int rc = real(fd, addr, len);
    if (rc == 0 && addr->sa_family == AF_UNIX) {
        const struct sockaddr_un *u = (const struct sockaddr_un *)addr;
        char path[sizeof(u->sun_path) + 1];
        snprintf(path, sizeof(path), "%s", u->sun_path);
        struct stat sock, dir;
        assert(stat(path, &sock) == 0);
        assert(stat(dirname(path), &dir) == 0);
        /* Reachable by others: the socket is open to them and so is the
         * directory it is in. */
        if ((sock.st_mode & 077) && (dir.st_mode & 011)) g_exposed++;
        g_binds++;
    }
    return rc;
}

int main(void)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);
    char tmpl[] = "/tmp/rtcmv-bind-XXXXXX";
    char *dir = mkdtemp(tmpl);
    assert(dir);
    assert(chmod(dir, 01777) == 0);          /* a /tmp of its own */
    umask(0);

    RtcmvStream *s = rtcmv_stream_create(dir);
    assert(s);
    assert(g_binds == 1);
    assert(g_exposed == 0);
    const char *name = rtcmv_stream_name(s);
    struct stat st;
    assert(stat(name, &st) == 0 && S_ISSOCK(st.st_mode));
    assert((st.st_mode & 0777) == 0600);
    assert(strncmp(name, dir, strlen(dir)) == 0);
    const intptr_t c = rtcmv_stream_connect(name);
    assert(c >= 0);
    close((int)c);
    printf("stream %s bound out of reach, 0600 at its name\n", name);

    /* The private directory it was bound in is gone again: the stream's
     * name is the only entry left. */
    DIR *d = opendir(dir);
    int entries = 0;
    for (struct dirent *e; (e = readdir(d)) != NULL; )
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) entries++;
    closedir(d);
    assert(entries == 1);

    rtcmv_stream_destroy(s);
    assert(rmdir(dir) == 0);
    printf("test_stream_bind: OK\n");
    return 0;
}
