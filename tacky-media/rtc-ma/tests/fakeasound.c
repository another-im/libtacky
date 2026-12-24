/* A libasound.so.2 for test_alsa_listing: what miniaudio's device listing and
 * rtcma's look at the configuration call. fake_asound says the errno the
 * listing fails with and whether the configuration defines a PCM. */
#include <errno.h>

static int listing_errno, has_pcm, node;
void *snd_config = &node;

void fake_asound(int err, int pcm) { listing_errno = err; has_pcm = pcm; }

int snd_device_name_hint(int card, const char *iface, void ***hints)
{
    (void)card; (void)iface; (void)hints;
    return -listing_errno;
}
int snd_config_update(void) { return 0; }
int snd_config_update_free_global(void) { return 0; }
int snd_config_search(void *top, const char *key, void **out)
{
    (void)top; (void)key;
    if (!has_pcm) return -ENOENT;
    *out = &node;
    return 0;
}
