/*
 * nofd.c - libtackymedia_nofd.so, a test implementation of tacky_media.h
 * with no poll descriptor: test_media.tcl opens it with `open -lib` so the
 * binding polls it from its timer (media.c's OnTimer), the path a library
 * whose tacky_media_poll_fd answers -1 takes.
 *
 * It defines that one function and is linked against
 * libtackymedia_testnull.so (deps.mk's tacky-media-testnull), so the
 * binding's dlsym of every other name, which searches this library and then
 * what it needs, finds testnull's. Not part of any build that ships.
 */
#include "tacky_media.h"

TACKY_MEDIA_API int
tacky_media_poll_fd(tacky_media_backend *b)
{
    (void) b;
    return -1;
}
