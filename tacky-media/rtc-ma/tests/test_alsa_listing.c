/*
 * rtcma_enumerate_devices over an ALSA whose listing fails, played by a
 * libasound of ours (fakeasound.c, found by the ctest's LD_LIBRARY_PATH): a
 * configuration that defines no PCM is a machine with no devices, two empty
 * lists; a card that went during the listing (libasound then fails it whole
 * with the same ENOENT, ENXIO or ENODEV) is an error, not "no devices" with
 * the other cards still there; so is anything else.
 */
#define _GNU_SOURCE
#include "rtcma.h"

#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void)
{
    setenv("PULSE_SERVER", "unix:/nonexistent/rtcma-alsa-listing", 1);
    setenv("JACK_NO_START_SERVER", "1", 1);
    void *lib = dlopen("libasound.so.2", RTLD_NOW);
    void *sym = lib ? dlsym(lib, "fake_asound") : NULL;
    void (*fake)(int, int);
    memcpy(&fake, &sym, sizeof(sym));
    assert(sym);

    static const struct { int err, pcm, want; } cases[] = {
        { ENOENT, 0, 0 },
        { ENOENT, 1, -1 }, { ENXIO, 1, -1 }, { ENODEV, 1, -1 },
        { EACCES, 0, -1 }, { ENOMEM, 1, -1 },
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        RtcmaDeviceList list;
        fake(cases[i].err, cases[i].pcm);
        int rc = rtcma_enumerate_devices(&list);
        printf("%s, %s: %d (want %d), %d and %d devices\n", strerror(cases[i].err),
               cases[i].pcm ? "PCMs defined" : "no PCM defined", rc, cases[i].want,
               list.playback_count, list.capture_count);
        bad += rc != cases[i].want || list.playback_count != 0 || list.capture_count != 0;
        if (rc == 0) rtcma_device_list_free(&list);
    }
    assert(bad == 0);
    printf("ok\n");
    return 0;
}
