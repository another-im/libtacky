/* test_fartc_shared: libfartc.so through fartc.h alone, as a program
 * outside this repository links it: the ABI, the names, the capabilities,
 * the codecs and payload types, enumeration (the shipped rtc-ma has no
 * null backend: a container has no audio device, and that is success), a
 * pc's offer delivered by fartc_poll and signalled on the poll descriptor,
 * and every handle closed. The loopback call is test_fartc's. */

#include "fartc.h"

#include <assert.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>

static int g_offers, g_candidates, g_other;
static char g_sdp_type[16];

static void on_event(void *user, const fartc_event *ev)
{
    assert(user == &g_offers);
    assert(strcmp(ev->pc, "p") == 0 && ev->peer != NULL && ev->pc_user == &g_candidates);
    if (ev->type == FARTC_EV_LOCAL_DESCRIPTION) {
        g_offers++;
        snprintf(g_sdp_type, sizeof(g_sdp_type), "%s", ev->u.local_description.sdp_type);
        assert(strstr(ev->u.local_description.sdp, "m=audio 9 UDP/TLS/RTP/SAVPF 111"));
        assert(strstr(ev->u.local_description.sdp, "a=rtpmap:111 opus/48000/2"));
    } else if (ev->type == FARTC_EV_ICE_CANDIDATE) {
        g_candidates++;
    } else {
        g_other++;
    }
}

int main(void)
{
    assert(fartc_abi_version() == FARTC_ABI_VERSION);
    assert(strcmp(fartc_strerror(FARTC_E_UNSUPPORTED), "not supported by this backend") == 0);
    assert(strcmp(fartc_capability_name(FARTC_CAP_TRICKLE_ICE), "trickleIce") == 0);

    fartc_config cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.abi = FARTC_ABI_VERSION;
    cfg.on_event = on_event;
    cfg.user = &g_offers;
    fartc_backend *b = NULL;
    assert(fartc_open(&cfg, &b) == FARTC_OK && b);

    uint32_t caps = 0;
    assert(fartc_capabilities(b, &caps) == FARTC_OK);
    assert(caps & FARTC_CAP_AUTO_ANSWER);
    assert(!(caps & FARTC_CAP_PREVIEW));
    const char *const *names;
    size_t n;
    assert(fartc_codecs(b, FARTC_VIDEO, &names, &n) == FARTC_OK && n == 1 && strcmp(names[0], "vp8") == 0);
    fartc_payload_type *pt;
    assert(fartc_payload_types(b, FARTC_AUDIO, &pt, &n) == FARTC_OK && n == 1 && pt[0].id == 111);
    fartc_free(pt);

    fartc_device *devs;
    assert(fartc_enumerate_audio_devices(b, &devs, &n) == FARTC_OK);
    printf("audio devices: %zu\n", n);
    fartc_free(devs);
    assert(fartc_enumerate_cameras(b, &devs, &n) == FARTC_OK);
    printf("cameras: %zu\n", n);
    fartc_free(devs);

    fartc_peer_config pcfg;
    memset(&pcfg, 0, sizeof(pcfg));
    pcfg.bind_address = "127.0.0.1";
    pcfg.user = &g_candidates;
    pcfg.role = FARTC_ROLE_OFFERER;
    fartc_pc *pc = NULL;
    assert(fartc_create_peer(b, "p", &pcfg, &pc) == FARTC_OK && pc);
    assert(fartc_add_track(pc, "a", FARTC_AUDIO, FARTC_SENDRECV) == FARTC_OK);
    assert(fartc_set_local_description(pc, NULL, NULL) == FARTC_OK);

    int fd = fartc_poll_fd(b);
    assert(fd >= 0);
    for (int i = 0; i < 100 && g_offers == 0; i++) {
        struct pollfd p = { fd, POLLIN, 0 };
        if (poll(&p, 1, 100) > 0) assert(fartc_poll(b, 0) > 0);
    }
    assert(g_offers == 1 && strcmp(g_sdp_type, "offer") == 0);
    for (int i = 0; i < 20 && g_candidates == 0; i++) fartc_poll(b, 100);
    assert(g_candidates > 0);

    assert(fartc_close_peer(pc) == FARTC_OK);
    assert(fartc_add_track(pc, "b", FARTC_AUDIO, FARTC_SENDRECV) == FARTC_E_CLOSED);
    assert(fartc_close(b) == FARTC_OK);
    printf("test_fartc_shared: ok (%d candidates)\n", g_candidates);
    return 0;
}
