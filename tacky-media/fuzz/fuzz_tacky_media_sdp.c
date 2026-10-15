/* tacky_media.c's reading of a peer's SDP, before libdatachannel's: the
 * m-line count tacky_media_set_remote_description caps, the audio and video
 * sections of an offer (offer_sections: mid, direction, the payload type of
 * the one codec decoded, its a= lines), the m-line pre_add_tracks writes
 * back for each (media_desc), and the sanitizer TACKY_MEDIA_FLAG_SANITIZE_SDP
 * runs over a description. fuzz.mk builds it with ASan and UBSan; a
 * sanitizer report or a failed assert is a finding.
 *
 * tacky_media.c is included, not linked, for its static functions, as
 * fuzz_rtcma_recv.c includes rtcma_track.c: nothing of the library is
 * changed and no test hook is added to it.
 *
 * Input: the SDP text, NUL-terminated in a buffer of exactly its size. */
#include "../src/tacky_media.c"

#include <assert.h>

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

static int has_line(const char *text, const char *prefix)
{
    size_t n;
    const char *after, *l;
    for (const char *p = text; (l = next_line(p, &n, &after)); p = after)
        if (line_starts(l, n, prefix)) return 1;
    return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    char *sdp = malloc(size + 1);
    if (!sdp) return 0;
    memcpy(sdp, data, size);
    sdp[size] = 0;

    const size_t mlines = count_mlines(sdp);
    assert(mlines <= size / 2 + 1);

    size_t n = 0;
    int oom = 0;
    section *s = offer_sections(sdp, &n, &oom);
    assert(n <= mlines);
    if (!oom) {
        static tacky_media_backend b;
        b.rng = 0x9e3779b97f4a7c15ull;
        for (size_t i = 0; i < n; i++) {
            assert(s[i].pt >= -1 && s[i].pt <= 127);
            assert(memchr(s[i].mid, 0, sizeof(s[i].mid)));
            assert(memchr(s[i].dir, 0, sizeof(s[i].dir)));
            assert(!strpbrk(s[i].mid, "\r\n"));
            if (s[i].pt < 0) continue;
            char *desc = media_desc(&b, s[i].video ? "video" : "audio", s[i].mid,
                                    dir_reciprocal(s[i].dir), s[i].pt,
                                    s[i].lines.s ? s[i].lines.s : "");
            if (desc) {
                /* One m-line of ours: the peer's lines never add another. */
                assert(!has_line(desc, "m="));
                free(desc);
            }
        }
    }
    free_sections(s, n);

    char *clean = sanitize_sdp(sdp);
    if (clean) {
        assert(strlen(clean) <= size);
        assert(!has_line(clean, "a=extmap:"));
        char *twice = sanitize_sdp(clean);
        assert(twice && strcmp(twice, clean) == 0);
        free(twice);
        free(clean);
    }
    free(sdp);
    return 0;
}
