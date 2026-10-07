/* test_tacky_media_shared: a shared library of tacky_media.h through the header
 * alone, as a program outside this repository links it; built once per
 * implementation (libtackymedia.so, and libtackymedia_webrtc.so as
 * test_tacky_media_shared_webrtc), so it says only what the header says of
 * both: the ABI, the names, the capabilities, the codecs and payload types,
 * enumeration (a container has no audio device or camera, and that is
 * success), a pc's offer delivered by tacky_media_poll and signalled on the
 * poll descriptor, and every handle closed. The loopback call is
 * test_contract's. */

#include "tacky_media.h"

#include <assert.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>

static int g_offers, g_candidates, g_other;
static char g_sdp_type[16];
static char g_rtpmap[64];   /* "a=rtpmap:<id> opus/48000/2", the id the library sends */

static void on_event(void *user, const tacky_media_event *ev)
{
    assert(user == &g_offers);
    assert(strcmp(ev->pc, "p") == 0 && ev->peer != NULL && ev->pc_user == &g_candidates);
    if (ev->type == TACKY_MEDIA_EV_LOCAL_DESCRIPTION) {
        g_offers++;
        snprintf(g_sdp_type, sizeof(g_sdp_type), "%s", ev->u.local_description.sdp_type);
        assert(strstr(ev->u.local_description.sdp, "m=audio "));
        assert(strstr(ev->u.local_description.sdp, g_rtpmap));
    } else if (ev->type == TACKY_MEDIA_EV_ICE_CANDIDATE) {
        g_candidates++;
    } else {
        g_other++;
    }
}

int main(void)
{
    assert(tacky_media_abi_version() == TACKY_MEDIA_ABI_VERSION);
    assert(strcmp(tacky_media_strerror(TACKY_MEDIA_E_UNSUPPORTED), "unknown status") != 0);
    assert(strcmp(tacky_media_capability_name(TACKY_MEDIA_CAP_TRICKLE_ICE), "trickleIce") == 0);

    tacky_media_config cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.abi = TACKY_MEDIA_ABI_VERSION;
    cfg.on_event = on_event;
    cfg.user = &g_offers;
    tacky_media_backend *b = NULL;
    assert(tacky_media_open(&cfg, &b) == TACKY_MEDIA_OK && b);

    uint32_t caps = 0;
    assert(tacky_media_capabilities(b, &caps) == TACKY_MEDIA_OK);
    assert(caps & TACKY_MEDIA_CAP_AUDIO_CALLS);
    assert(!(caps & TACKY_MEDIA_CAP_PREVIEW) || (caps & TACKY_MEDIA_CAP_SHARED_CAPTURE));
    const char *const *names;
    size_t n;
    assert(tacky_media_codecs(b, TACKY_MEDIA_VIDEO, &names, &n) == TACKY_MEDIA_OK && n >= 1);
    int vp8 = 0;
    for (size_t i = 0; i < n; i++) vp8 |= strcmp(names[i], "vp8") == 0;
    assert(vp8);
    tacky_media_payload_type *pt;
    assert(tacky_media_payload_types(b, TACKY_MEDIA_AUDIO, &pt, &n) == TACKY_MEDIA_OK && n >= 1);
    assert(strcmp(pt[0].name, "opus") == 0 && pt[0].clockrate == 48000 && pt[0].channels == 2);
    snprintf(g_rtpmap, sizeof(g_rtpmap), "a=rtpmap:%d opus/48000/2", pt[0].id);
    tacky_media_free(pt);

    tacky_media_device *devs;
    assert(tacky_media_enumerate_audio_devices(b, &devs, &n) == TACKY_MEDIA_OK);
    printf("audio devices: %zu\n", n);
    tacky_media_free(devs);
    assert(tacky_media_enumerate_cameras(b, &devs, &n) == TACKY_MEDIA_OK);
    printf("cameras: %zu\n", n);
    tacky_media_free(devs);

    tacky_media_peer_config pcfg;
    memset(&pcfg, 0, sizeof(pcfg));
    pcfg.bind_address = "127.0.0.1";
    pcfg.user = &g_candidates;
    pcfg.role = TACKY_MEDIA_ROLE_OFFERER;
    tacky_media_pc *pc = NULL;
    assert(tacky_media_create_peer(b, "p", &pcfg, &pc) == TACKY_MEDIA_OK && pc);
    assert(tacky_media_add_track(pc, "a", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV) == TACKY_MEDIA_OK);
    assert(tacky_media_set_local_description(pc, NULL, NULL) == TACKY_MEDIA_OK);

    int fd = tacky_media_poll_fd(b);
    assert(fd >= 0);
    for (int i = 0; i < 100 && g_offers == 0; i++) {
        struct pollfd p = { fd, POLLIN, 0 };
        if (poll(&p, 1, 100) > 0) assert(tacky_media_poll(b, 0) > 0);
    }
    assert(g_offers == 1 && strcmp(g_sdp_type, "offer") == 0);
    for (int i = 0; i < 20 && g_candidates == 0; i++) tacky_media_poll(b, 100);
    assert(g_candidates > 0);

    assert(tacky_media_close_peer(pc) == TACKY_MEDIA_OK);
    assert(tacky_media_add_track(pc, "b", TACKY_MEDIA_AUDIO, TACKY_MEDIA_SENDRECV) == TACKY_MEDIA_E_CLOSED);
    assert(tacky_media_close(b) == TACKY_MEDIA_OK);
    printf("test_tacky_media_shared: ok (%d candidates)\n", g_candidates);
    return 0;
}
