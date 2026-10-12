/* rtc-ma's receive path as a peer drives it: RTP packets off the wire
 * through the payload-type demux (rtcma_parse_rtp), the opus span probe,
 * the jitter buffer's put and, on the audio clock, its get, the decode and
 * the concealment (rtcma_recv_track_pull_pcm). fuzz.mk builds it with
 * ASan and UBSan; a sanitizer report or a failed assert is a finding.
 *
 * rtcma_track.c is included, not linked, for its static on_track_message:
 * that is the callback libdatachannel calls with each packet, and the
 * harness calls it the same way. Nothing of the library is changed.
 *
 * Input: one byte of setup (bit 0 stereo, bits 1-7 the payload type's low
 * bits), then records: [op] and for a packet [len: u16 BE] [bytes]. An op
 * with bit 0 set is a packet, one with it clear a pull; bits 1-3 of a pull
 * are how many pulls. A packet record whose length runs past the end
 * takes what is left. */
#include "../rtc-ma/src/rtcma_track.c"

#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
int LLVMFuzzerInitialize(int *argc, char ***argv);

static void quiet(rtcmaLogLevel level, const char *message)
{
    (void)level; (void)message;
}

int LLVMFuzzerInitialize(int *argc, char ***argv)
{
    (void)argc; (void)argv;
    rtcmaInitLogger(RTCMA_LOG_ERROR, quiet);
    return 0;
}

static int16_t g_pcm[RTCMA_DECODE_MAX_SAMPLES * 2];

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    if (size < 1) return 0;
    const int channels = (data[0] & 1) ? 2 : 1;
    const int pt = 96 + ((data[0] >> 1) % 32);
    data++; size--;

    static RtcmaRecvTrack t;
    memset(&t, 0, sizeof(t));
    t.rtc_track_id = 1;
    t.payload_type = pt;
    t.channels = channels;
    int err = 0;
    t.dec = opus_decoder_create(RTCMA_SAMPLE_RATE, channels, &err);
    assert(t.dec && err == OPUS_OK);
    if (rtcma_jitter_init(&t.jitter, RTCMA_FRAME_SAMPLES) != 0) {
        opus_decoder_destroy(t.dec);
        return 0;
    }

    size_t off = 0;
    while (off < size) {
        const uint8_t op = data[off++];
        if (op & 1) {
            size_t n = 0;
            if (size - off >= 2) {
                n = ((size_t)data[off] << 8) | data[off + 1];
                off += 2;
            }
            if (n > size - off) n = size - off;
            /* Exact-sized, as libdatachannel's message is: a read past the
             * packet is the sanitizer's to see. */
            char *pkt = malloc(n ? n : 1);
            if (!pkt) break;
            memcpy(pkt, data + off, n);
            on_track_message(1, pkt, (int)n, &t);
            free(pkt);
            off += n;
        } else {
            const int pulls = 1 + ((op >> 1) & 7);
            for (int i = 0; i < pulls; i++) {
                const int got = rtcma_recv_track_pull_pcm(&t, g_pcm,
                                                          sizeof(g_pcm) / sizeof(g_pcm[0]));
                assert(got >= -1 && got <= RTCMA_DECODE_MAX_SAMPLES);
            }
        }
    }

    rtcma_jitter_destroy(&t.jitter);
    opus_decoder_destroy(t.dec);
    return 0;
}
