/* test_another_rtc_shared: a shared library of another_rtc.h through the header
 * alone, as a program outside this repository links it; built once per
 * implementation (libanother_rtc.so, and libanother_rtc_webrtc.so as
 * test_another_rtc_shared_webrtc), so it says only what the header says of
 * both: the ABI, the names, the capabilities, the codecs and payload types,
 * enumeration (a container has no audio device or camera, and that is
 * success), a pc's offer delivered by another_rtc_poll and signalled on the
 * poll descriptor, and every handle closed. The loopback call is
 * test_contract's. */

#include "another_rtc.h"

#include <assert.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>

static int g_offers, g_candidates, g_other;
static char g_sdp_type[16];
static char g_rtpmap[64];   /* "a=rtpmap:<id> opus/48000/2", the id the library sends */

static void on_event(void *user, const another_rtc_event *ev)
{
    assert(user == &g_offers);
    assert(strcmp(ev->pc, "p") == 0 && ev->peer != NULL && ev->pc_user == &g_candidates);
    if (ev->type == ANOTHER_RTC_EV_LOCAL_DESCRIPTION) {
        g_offers++;
        snprintf(g_sdp_type, sizeof(g_sdp_type), "%s", ev->u.local_description.sdp_type);
        assert(strstr(ev->u.local_description.sdp, "m=audio "));
        assert(strstr(ev->u.local_description.sdp, g_rtpmap));
    } else if (ev->type == ANOTHER_RTC_EV_ICE_CANDIDATE) {
        g_candidates++;
    } else {
        g_other++;
    }
}

int main(void)
{
    assert(another_rtc_abi_version() == ANOTHER_RTC_ABI_VERSION);
    assert(strcmp(another_rtc_strerror(ANOTHER_RTC_E_UNSUPPORTED), "unknown status") != 0);
    assert(strcmp(another_rtc_capability_name(ANOTHER_RTC_CAP_TRICKLE_ICE), "trickleIce") == 0);

    another_rtc_config cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.abi = ANOTHER_RTC_ABI_VERSION;
    cfg.on_event = on_event;
    cfg.user = &g_offers;
    another_rtc_backend *b = NULL;
    assert(another_rtc_open(&cfg, &b) == ANOTHER_RTC_OK && b);

    uint32_t caps = 0;
    assert(another_rtc_capabilities(b, &caps) == ANOTHER_RTC_OK);
    assert(caps & ANOTHER_RTC_CAP_AUDIO_CALLS);
    assert(!(caps & ANOTHER_RTC_CAP_PREVIEW) || (caps & ANOTHER_RTC_CAP_SHARED_CAPTURE));
    const char *const *names;
    size_t n;
    assert(another_rtc_codecs(b, ANOTHER_RTC_VIDEO, &names, &n) == ANOTHER_RTC_OK && n >= 1);
    int vp8 = 0;
    for (size_t i = 0; i < n; i++) vp8 |= strcmp(names[i], "vp8") == 0;
    assert(vp8);
    another_rtc_payload_type *pt;
    assert(another_rtc_payload_types(b, ANOTHER_RTC_AUDIO, &pt, &n) == ANOTHER_RTC_OK && n >= 1);
    assert(strcmp(pt[0].name, "opus") == 0 && pt[0].clockrate == 48000 && pt[0].channels == 2);
    snprintf(g_rtpmap, sizeof(g_rtpmap), "a=rtpmap:%d opus/48000/2", pt[0].id);
    another_rtc_free(pt);

    another_rtc_device *devs;
    assert(another_rtc_enumerate_audio_devices(b, &devs, &n) == ANOTHER_RTC_OK);
    printf("audio devices: %zu\n", n);
    another_rtc_free(devs);
    assert(another_rtc_enumerate_cameras(b, &devs, &n) == ANOTHER_RTC_OK);
    printf("cameras: %zu\n", n);
    another_rtc_free(devs);

    another_rtc_peer_config pcfg;
    memset(&pcfg, 0, sizeof(pcfg));
    pcfg.bind_address = "127.0.0.1";
    pcfg.user = &g_candidates;
    pcfg.role = ANOTHER_RTC_ROLE_OFFERER;
    another_rtc_pc *pc = NULL;
    assert(another_rtc_create_peer(b, "p", &pcfg, &pc) == ANOTHER_RTC_OK && pc);
    assert(another_rtc_add_track(pc, "a", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV) == ANOTHER_RTC_OK);
    assert(another_rtc_set_local_description(pc, NULL, NULL) == ANOTHER_RTC_OK);

    int fd = another_rtc_poll_fd(b);
    assert(fd >= 0);
    for (int i = 0; i < 100 && g_offers == 0; i++) {
        struct pollfd p = { fd, POLLIN, 0 };
        if (poll(&p, 1, 100) > 0) assert(another_rtc_poll(b, 0) > 0);
    }
    assert(g_offers == 1 && strcmp(g_sdp_type, "offer") == 0);
    for (int i = 0; i < 20 && g_candidates == 0; i++) another_rtc_poll(b, 100);
    assert(g_candidates > 0);

    assert(another_rtc_close_peer(pc) == ANOTHER_RTC_OK);
    assert(another_rtc_add_track(pc, "b", ANOTHER_RTC_AUDIO, ANOTHER_RTC_SENDRECV) == ANOTHER_RTC_E_CLOSED);
    assert(another_rtc_close(b) == ANOTHER_RTC_OK);
    printf("test_another_rtc_shared: ok (%d candidates)\n", g_candidates);
    return 0;
}
