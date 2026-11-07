// screen_pod.h: the EnumFormat a screen stream offers PipeWire, word by word
// as spa_pod_builder lays it out (SPA_POD_Id, SPA_POD_CHOICE_ENUM_Id,
// SPA_POD_CHOICE_RANGE_Rectangle, SPA_POD_CHOICE_RANGE_Fraction), the
// negotiated Format read back, and the portal's request path.
#include "screen_pod.h"

#include <cstdio>
#include <vector>

using namespace tackywebrtc;

static int failures = 0;
#define CHECK(c)                                                       \
    do {                                                               \
        if (!(c)) {                                                    \
            fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #c);    \
            failures++;                                                \
        }                                                              \
    } while (0)

int main() {
    std::vector<uint32_t> w = spa::VideoEnumFormat();
    const std::vector<uint32_t> want = {
        // object: body size, SPA_TYPE_Object; Format, EnumFormat
        224, 15, 0x40003, 3,
        // mediaType: Id video
        1, 0, 4, 3, 2, 0,
        // mediaSubtype: Id raw
        2, 0, 4, 3, 1, 0,
        // format: Choice Enum of Id, BGRx (default) BGRx RGBx BGRA RGBA, padded
        0x20001, 0, 36, 19, 3, 0, 4, 3, 8, 8, 7, 12, 11, 0,
        // size: Choice Range of Rectangle, 1920x1080 1x1 8192x8192
        0x20003, 0, 40, 19, 1, 0, 8, 10, 1920, 1080, 1, 1, 8192, 8192,
        // framerate: Choice Range of Fraction, 15/1 0/1 60/1
        0x20004, 0, 40, 19, 1, 0, 8, 11, 15, 1, 0, 1, 60, 1,
    };
    CHECK(w == want);
    CHECK(w.size() * 4 == w[0] + 8);

    // The pod as the compositor fixes it: plain values, no choices.
    spa::Builder b;
    size_t obj = b.Open(spa::kTypeObject);
    b.Word(spa::kTypeObjectFormat);
    b.Word(spa::kParamFormat);
    b.Prop(spa::kFormatMediaType);
    b.Id(spa::kMediaTypeVideo);
    b.Prop(spa::kFormatVideoFormat);
    b.Id(spa::kVideoRGBx);
    b.Prop(spa::kFormatVideoSize);
    b.Word(8);
    b.Word(spa::kTypeRectangle);
    b.Word(2560);
    b.Word(1440);
    b.Close(obj);
    uint32_t format = 0, width = 0, height = 0;
    CHECK(spa::ParseVideoFormat(b.words().data(), b.words().size() * 4, &format, &width, &height));
    CHECK(format == spa::kVideoRGBx && width == 2560 && height == 1440);

    // The offer itself parses: its defaults.
    CHECK(spa::ParseVideoFormat(w.data(), w.size() * 4, &format, &width, &height));
    CHECK(format == spa::kVideoBGRx && width == 1920 && height == 1080);

    // Truncated, or another object: no.
    CHECK(!spa::ParseVideoFormat(w.data(), 12, &format, &width, &height));
    std::vector<uint32_t> other = w;
    other[2] = 0x40004;
    CHECK(!spa::ParseVideoFormat(other.data(), other.size() * 4, &format, &width, &height));

    // A frame's place in the buffer: packed, padded rows, an offset that
    // wraps; refused when a row is shorter than its pixels, the chunk or the
    // buffer short by a byte, a side out of range.
    size_t start = 1;
    int step = 0;
    CHECK(spa::FrameInBuffer(640 * 480 * 4, 0, 0, 0, 640, 480, &start, &step));
    CHECK(start == 0 && step == 640 * 4);
    CHECK(spa::FrameInBuffer(704 * 480 * 4 + 64, 64, 704 * 480 * 4, 704 * 4, 640, 480, &start,
                             &step));
    CHECK(start == 64 && step == 704 * 4);
    CHECK(spa::FrameInBuffer(640 * 480 * 4, 640 * 480 * 4, 0, 0, 640, 480, &start, &step));
    CHECK(start == 0);
    CHECK(!spa::FrameInBuffer(640 * 480 * 4, 0, 0, 640 * 4 - 4, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(640 * 480 * 4, 0, 0, 1, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(640 * 480 * 4 - 1, 0, 0, 0, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(640 * 480 * 4, 0, 640 * 480 * 4 - 1, 0, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(640 * 480 * 4, 4, 0, 0, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(0, 0, 0, 0, 640, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(1u << 31, 0, 0, 0, 0, 480, &start, &step));
    CHECK(!spa::FrameInBuffer(1u << 31, 0, 0, 0, 640, -1, &start, &step));
    CHECK(!spa::FrameInBuffer(0xffffffffu, 0, 0, 0, 8193, 16, &start, &step));
    CHECK(!spa::FrameInBuffer(0xffffffffu, 0, 0, 0x7fffffff, 8192, 8192, &start, &step));

    CHECK(PortalRequestPath(":1.42", "tacky7") ==
          "/org/freedesktop/portal/desktop/request/1_42/tacky7");

    if (failures == 0) printf("screen_pod: ok\n");
    return failures == 0 ? 0 : 1;
}
