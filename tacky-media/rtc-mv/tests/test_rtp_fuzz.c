/* Coverage-guided fuzz target for the inbound RTP path:
 *   rtp_hdr_parse -> rtcmv_rtp_parse -> rtcmv_reasm_push
 *
 * Built two ways from this one file:
 *
 *   clang, -DRTCMV_FUZZ=ON   -> `fuzz_rtp`, a real libFuzzer binary
 *                               (-fsanitize=fuzzer,address,undefined).
 *   anything else            -> `test_rtp_fuzz`, an ordinary ctest that
 *                               drives the same entry point with a
 *                               deterministic generator, or replays the
 *                               files named on its command line.
 *
 * The second mode exists so a plain gcc `ctest` run keeps the coverage
 * the hand-rolled loop in test_fuzz.c used to provide. Seed a libFuzzer
 * corpus from it with `./test_rtp_fuzz --emit-corpus <dir>`.
 *
 * Input format: a sequence of packets, each prefixed with a two-byte
 * big-endian length, so one input can drive a whole packet sequence
 * through the reassembler. Trailing bytes past the last complete record
 * are fed as a final packet.
 *
 * This is the net under the live crash that motivated it: rtcmv_rtp_parse
 * computing a VP8-descriptor length past the packet end, underflowing
 * payload_len, and walking memcpy off the map.
 */

#include "rtcmv_internal.h"
#include "rtp_hdr.h"

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The reassembler is deliberately persistent across inputs: its bugs
 * live in the transitions between packets, not inside one. */
static RtcmvReasm *g_reasm;

static void fz_emit(const uint8_t *f, size_t n, int kf, uint32_t ts, void *ud)
{
    (void)kf; (void)ts; (void)ud;
    assert(n > 0 && n <= RTCMV_REASM_MAX_FRAME);
    volatile uint8_t sink = 0;
    for (size_t i = 0; i < n; i++) sink ^= f[i];
    (void)sink;
}
static void fz_key(void *ud) { (void)ud; }

/* Outcome tallies, so the standalone driver can fail loudly if the
 * generator ever stops reaching one of the paths. */
static unsigned long g_accept, g_reject;

static void one_packet(const uint8_t *data, size_t size)
{
    /* Exact-sized allocation: a read one byte past the packet is an
     * ASan report, not a silent pass into adjacent bytes. */
    uint8_t *pkt = malloc(size ? size : 1);
    if (!pkt) return;
    memcpy(pkt, data, size);

    /* The bare header parse must agree with itself about bounds. */
    RtpHdr h;
    if (rtp_hdr_parse(pkt, size, &h) == 0) {
        assert(h.payload_len > 0);
        assert(h.payload_off <= size);
        assert(h.payload_len <= size - h.payload_off);
    }

    RtcmvRtpView v;
    memset(&v, 0xEE, sizeof(v));
    const int rc = rtcmv_rtp_parse(pkt, size, &v);
    assert(rc == 0 || rc == -1);

    if (rc == 0) {
        g_accept++;
        assert(v.payload >= pkt);
        assert(v.payload <= pkt + size);
        assert(v.payload_len > 0);
        assert(v.payload_len <= (size_t)((pkt + size) - v.payload));
        assert(v.payload_len <= RTCMV_RTP_MAX_PKT);
        volatile uint8_t sink = 0;
        for (size_t k = 0; k < v.payload_len; k++) sink ^= v.payload[k];
        (void)sink;

        rtcmv_reasm_push(g_reasm, &v);
    } else {
        g_reject++;
    }
    free(pkt);
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    if (!g_reasm) {
        RtcmvReasmSink sink = { fz_emit, fz_key, NULL };
        g_reasm = rtcmv_reasm_new(&sink);
        assert(g_reasm);
    }

    size_t off = 0;
    while (size - off >= 2) {
        const size_t n = ((size_t)data[off] << 8) | data[off + 1];
        off += 2;
        if (n > size - off) break;
        one_packet(data + off, n);
        off += n;
    }
    if (off < size) one_packet(data + off, size - off);
    return 0;
}

#ifndef RTCMV_LIBFUZZER

/* -- standalone driver ------------------------------------------------ */

static uint64_t g_rng = 0x123456789abcdef0ULL;
static uint32_t rnd(void)
{
    g_rng ^= g_rng << 13; g_rng ^= g_rng >> 7; g_rng ^= g_rng << 17;
    return (uint32_t)(g_rng >> 32);
}
static uint32_t rnd_max(uint32_t n) { return n ? rnd() % n : 0; }

/* One plausible-ish RTP/VP8 packet with an adversarial descriptor, or
 * pure noise. Returns the length written. */
static size_t gen_packet(uint8_t *pkt, size_t cap, int noise)
{
    if (noise) {
        const size_t len = rnd_max(64);
        for (size_t j = 0; j < len; j++) pkt[j] = (uint8_t)rnd();
        return len;
    }

    const int cc = (int)rnd_max(16);
    const int x  = (int)rnd_max(2);
    const int p  = (int)rnd_max(2);
    const size_t hdr = 12 + (size_t)cc * 4;

    size_t len = hdr + (x ? 4 + (size_t)rnd_max(4) * 4 : 0);
    /* Descriptor bytes are sometimes fewer than the flags demand. */
    const uint8_t b0 = (uint8_t)(0x80 * rnd_max(2) | 0x10 * rnd_max(2)
                                 | rnd_max(8));
    const uint8_t b1 = (uint8_t)rnd();
    len += 1 + ((b0 & 0x80) ? 1 + rnd_max(6) : 0);
    len += rnd_max(1600);
    if (len > cap) len = cap;

    for (size_t j = 0; j < len; j++) pkt[j] = (uint8_t)rnd();
    pkt[0] = (uint8_t)(0x80 | (p << 5) | (x << 4) | cc);
    pkt[1] = (uint8_t)rnd();
    if (len > hdr)     pkt[hdr]     = b0;
    if (len > hdr + 1) pkt[hdr + 1] = b1;
    return len;
}

/* A whole input: 1-4 length-prefixed packets. */
static size_t gen_input(uint8_t *buf, size_t cap, int i)
{
    const int packets = 1 + (int)rnd_max(4);
    size_t off = 0;
    for (int k = 0; k < packets && cap - off > 2050; k++) {
        const size_t n = gen_packet(buf + off + 2, 2048, (i + k) % 3 == 0);
        buf[off]     = (uint8_t)(n >> 8);
        buf[off + 1] = (uint8_t)(n & 0xFF);
        off += 2 + n;
    }
    return off;
}

static int replay_file(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", path); return -1; }
    static uint8_t buf[1 << 16];
    const size_t n = fread(buf, 1, sizeof(buf), f);
    fclose(f);
    LLVMFuzzerTestOneInput(buf, n);
    return 0;
}

static int emit_corpus(const char *dir)
{
    enum { SEEDS = 64 };
    static uint8_t buf[1 << 16];
    char path[1024];

    for (int i = 0; i < SEEDS; i++) {
        const size_t n = gen_input(buf, sizeof(buf), i);
        if (snprintf(path, sizeof(path), "%s/seed%03d.bin", dir, i)
                >= (int)sizeof(path))
            return -1;
        FILE *f = fopen(path, "wb");
        if (!f) { fprintf(stderr, "cannot write %s\n", path); return -1; }
        fwrite(buf, 1, n, f);
        fclose(f);
    }
    printf("wrote %d seeds to %s\n", SEEDS, dir);
    return 0;
}

int main(int argc, char **argv)
{
    rtcmvInitLogger(RTCMV_LOG_NONE, NULL);

    if (argc == 3 && strcmp(argv[1], "--emit-corpus") == 0)
        return emit_corpus(argv[2]) == 0 ? 0 : 1;

    if (argc > 1) {
        for (int i = 1; i < argc; i++)
            if (replay_file(argv[i]) != 0) return 1;
        printf("test_rtp_fuzz: replayed %d input(s), OK\n", argc - 1);
        return 0;
    }

    enum { N = 120000 };
    static uint8_t buf[1 << 16];
    for (int i = 0; i < N; i++) {
        const size_t n = gen_input(buf, sizeof(buf), i);
        LLVMFuzzerTestOneInput(buf, n);
    }

    RtcmvReasmStats st;
    rtcmv_reasm_stats(g_reasm, &st);
    printf("test_rtp_fuzz: %d inputs, packets accept=%lu reject=%lu, "
           "frames emitted=%llu abandoned=%llu keyreq=%llu, "
           "no escaping payloads\n", N, g_accept, g_reject,
           (unsigned long long)st.frames_emitted,
           (unsigned long long)st.frames_abandoned,
           (unsigned long long)st.keyframe_requests);
    assert(g_accept > 0 && g_reject > 0);
    assert(st.frames_emitted > 0);
    rtcmv_reasm_free(g_reasm);
    printf("test_rtp_fuzz: OK\n");
    return 0;
}

#endif /* !RTCMV_LIBFUZZER */
