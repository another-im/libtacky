/*
 * With no audio backend able to open a device, enumeration answers two
 * empty lists (a machine with no sound card is not an error), and Player
 * and Capturer creation must fail. miniaudio's null backend would otherwise accept
 * the device and the call would run in silence with no error; rtcma is
 * built MA_NO_NULL, and the call reports the side it could not open.
 *
 * Every real Linux backend is starved through its environment before
 * miniaudio first loads it: an empty ALSA config defines no PCMs, the
 * Pulse server address points nowhere, and JACK may not start a server.
 */

#define _GNU_SOURCE
#include "rtcma.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(void)
{
    char conf[] = "/tmp/rtcma-no-backend-XXXXXX";
    int fd = mkstemp(conf);
    assert(fd >= 0);
    close(fd);

    setenv("ALSA_CONFIG_PATH", conf, 1);
    setenv("PULSE_SERVER", "unix:/nonexistent/rtcma-no-backend", 1);
    setenv("JACK_NO_START_SERVER", "1", 1);

    /* miniaudio's per-backend failure reasons, for a failing run. */
    rtcmaInitLogger(RTCMA_LOG_DEBUG, NULL);

    RtcmaDeviceList list;
    int erc = rtcma_enumerate_devices(&list);
    int pb_count = list.playback_count, cap_count = list.capture_count;
    if (erc == 0) rtcma_device_list_free(&list);

    RtcmaPlayerConfig pcfg = { .channels = 2 };
    RtcmaPlayer *p = rtcma_player_new(&pcfg);
    if (p) rtcma_player_destroy(p);

    RtcmaCapturerConfig ccfg = { .channels = 2 };
    RtcmaCapturer *c = rtcma_capturer_new(&ccfg);
    if (c) rtcma_capturer_destroy(c);

    unlink(conf);
    assert(erc == 0);
    assert(pb_count == 0 && cap_count == 0);
    assert(p == NULL);
    assert(c == NULL);
    printf("ok\n");
    return 0;
}
