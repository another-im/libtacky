/*
 * oldabi.c - libtackymedia_oldabi.so, a test implementation of
 * tacky_media.h at ABI 1.1: test_media.tcl opens it with `open -lib` to
 * hold the binding to what an older minor's library answers. It defines
 * the two functions an older library answers differently --
 * tacky_media_abi_version (1.1) and tacky_media_capability_name, which
 * knows no name for DATA_BACKPRESSURE (1.2's) and answers NULL for it --
 * and is linked against libtackymedia_testnull.so as nofd.c is, so the
 * binding's dlsym of every other name finds testnull's. Not part of any
 * build that ships.
 */
#include <stddef.h>

#include "tacky_media.h"

TACKY_MEDIA_API uint32_t
tacky_media_abi_version(void)
{
    return (1u << 16) | 1u;
}

TACKY_MEDIA_API const char *
tacky_media_capability_name(tacky_media_cap flag)
{
    static const char *const n[14] = {
        "audioDevices", "audioVolume", "cameras", "videoDevice", "videoChannel",
        "autoAnswer", "sdpSanitize", "trickleIce", "sharedCapture", "dataChannel",
        "audioCalls", "videoCalls", "iceRestart", "preview"
    };
    int i;
    for (i = 0; i < 14; i++) {
        if ((unsigned) flag == 1u << i) return n[i];
    }
    return NULL;
}
