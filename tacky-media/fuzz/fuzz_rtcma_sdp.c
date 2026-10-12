/* rtc-ma's SDP probe (rtcma_sdp.c): the opus fmtp parameters of a peer's
 * media description, which libdatachannel hands over as the peer wrote
 * them. fuzz.mk builds it with ASan and UBSan.
 *
 * Input: [pt] then the SDP text, NUL-terminated in a buffer of exactly its
 * size. The results stay in the ranges rtcma_internal.h documents. */
#include "rtcma_internal.h"

#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    if (size < 1) return 0;
    const int pt = data[0] & 0x7f;
    char *sdp = malloc(size);
    if (!sdp) return 0;
    memcpy(sdp, data + 1, size - 1);
    sdp[size - 1] = 0;

    RtcmaOpusParams p;
    memset(&p, 0xEE, sizeof(p));
    rtcma_opus_params_from_sdp(sdp, pt, &p);
    assert(p.channels == 1 || p.channels == 2);
    assert(p.useinbandfec == 0 || p.useinbandfec == 1);
    assert(p.usedtx == 0 || p.usedtx == 1);
    assert(p.cbr == 0 || p.cbr == 1);
    assert(p.maxplaybackrate >= 0 && p.maxaveragebitrate >= 0 && p.minptime >= 0);
    const int ch = rtcma_opus_channels_from_sdp(sdp, pt);
    assert(ch == p.channels);
    free(sdp);
    return 0;
}
