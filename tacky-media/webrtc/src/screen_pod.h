// The bits of PipeWire's and the desktop portal's wire formats the screen
// producer needs (screen_portal.cc), written out here so the library builds
// without their headers and loads libpipewire-0.3 and libdbus-1 only when a
// screen is asked for. Plain C++ over the standard library: tests/
// screen_pod_test.cc runs it as a ctest.
//
// The SPA numbers are PipeWire 0.3's ABI (spa/utils/type.h, spa/param/
// format.h, spa/param/video/raw.h, spa/pod/pod.h), stable since 0.3.0.
#ifndef TACKY_MEDIA_WEBRTC_SCREEN_POD_H
#define TACKY_MEDIA_WEBRTC_SCREEN_POD_H

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace tackywebrtc {
namespace spa {

// spa/utils/type.h
constexpr uint32_t kTypeId = 3;
constexpr uint32_t kTypeRectangle = 10;
constexpr uint32_t kTypeFraction = 11;
constexpr uint32_t kTypeObject = 15;
constexpr uint32_t kTypeChoice = 19;
constexpr uint32_t kTypeObjectFormat = 0x40003;
// spa/param/param.h
constexpr uint32_t kParamEnumFormat = 3;
constexpr uint32_t kParamFormat = 4;
// spa/param/format.h
constexpr uint32_t kFormatMediaType = 1;
constexpr uint32_t kFormatMediaSubtype = 2;
constexpr uint32_t kFormatVideoFormat = 0x20001;
constexpr uint32_t kFormatVideoSize = 0x20003;
constexpr uint32_t kFormatVideoFramerate = 0x20004;
constexpr uint32_t kMediaTypeVideo = 2;
constexpr uint32_t kMediaSubtypeRaw = 1;
// spa/param/video/raw.h
constexpr uint32_t kVideoRGBx = 7;
constexpr uint32_t kVideoBGRx = 8;
constexpr uint32_t kVideoRGBA = 11;
constexpr uint32_t kVideoBGRA = 12;
// spa/pod/pod.h
constexpr uint32_t kChoiceRange = 1;
constexpr uint32_t kChoiceEnum = 3;

// A POD under construction: 32-bit words, each value padded to 8 bytes.
class Builder {
 public:
    void Word(uint32_t w) { words_.push_back(w); }
    size_t Mark() const { return words_.size(); }
    void Pad() {
        if (words_.size() % 2) words_.push_back(0);
    }
    // Open a pod of `type`; Close writes its body size.
    size_t Open(uint32_t type) {
        size_t at = words_.size();
        Word(0);
        Word(type);
        return at;
    }
    void Close(size_t at) {
        words_[at] = static_cast<uint32_t>((words_.size() - at - 2) * 4);
        Pad();
    }
    void Id(uint32_t v) {
        Word(4);
        Word(kTypeId);
        Word(v);
        Pad();
    }
    // A choice of `kind` over values of `child_type`, each `words` long.
    void Choice(uint32_t kind, uint32_t child_type, const std::vector<uint32_t>& values,
                uint32_t words) {
        size_t at = Open(kTypeChoice);
        Word(kind);
        Word(0);                  // flags
        Word(words * 4);          // the child pod: one value's size and type
        Word(child_type);
        for (uint32_t v : values) Word(v);
        words_[at] = static_cast<uint32_t>((words_.size() - at - 2) * 4);
        Pad();
    }
    void Prop(uint32_t key) {
        Word(key);
        Word(0);
    }
    const std::vector<uint32_t>& words() const { return words_; }

 private:
    std::vector<uint32_t> words_;
};

// The EnumFormat a screen stream offers: raw video in the 32-bit RGB layouts
// compositors give (BGRx first), any size, up to 60 frames a second.
inline std::vector<uint32_t> VideoEnumFormat() {
    Builder b;
    size_t obj = b.Open(kTypeObject);
    b.Word(kTypeObjectFormat);
    b.Word(kParamEnumFormat);
    b.Prop(kFormatMediaType);
    b.Id(kMediaTypeVideo);
    b.Prop(kFormatMediaSubtype);
    b.Id(kMediaSubtypeRaw);
    b.Prop(kFormatVideoFormat);
    b.Choice(kChoiceEnum, kTypeId,
             {kVideoBGRx, kVideoBGRx, kVideoRGBx, kVideoBGRA, kVideoRGBA}, 1);
    b.Prop(kFormatVideoSize);
    b.Choice(kChoiceRange, kTypeRectangle, {1920, 1080, 1, 1, 8192, 8192}, 2);
    b.Prop(kFormatVideoFramerate);
    b.Choice(kChoiceRange, kTypeFraction, {15, 1, 0, 1, 60, 1}, 2);
    b.Close(obj);
    return b.words();
}

// The video format, width and height of a negotiated Format object; false
// when it is not one or lacks them. A value given as a choice counts by its
// first (default) value.
inline bool ParseVideoFormat(const void* pod, size_t max, uint32_t* format, uint32_t* width,
                             uint32_t* height) {
    auto word = [](const uint8_t* p) {
        uint32_t w;
        memcpy(&w, p, 4);
        return w;
    };
    const uint8_t* p = static_cast<const uint8_t*>(pod);
    if (max < 16) return false;
    uint32_t size = word(p), type = word(p + 4);
    if (type != kTypeObject || size < 8 || size + 8 > max) return false;
    if (word(p + 8) != kTypeObjectFormat) return false;
    const uint8_t* end = p + 8 + size;
    const uint8_t* q = p + 16;
    bool have_format = false, have_size = false;
    while (q + 16 <= end) {
        uint32_t key = word(q);
        uint32_t vsize = word(q + 8), vtype = word(q + 12);
        const uint8_t* body = q + 16;
        if (body + vsize > end) return false;
        // A choice: its child's type, and the first value.
        if (vtype == kTypeChoice && vsize >= 16) {
            vtype = word(body + 12);
            vsize -= 16;
            body += 16;
        }
        if (key == kFormatVideoFormat && vtype == kTypeId && vsize >= 4) {
            *format = word(body);
            have_format = true;
        } else if (key == kFormatVideoSize && vtype == kTypeRectangle && vsize >= 8) {
            *width = word(body);
            *height = word(body + 4);
            have_size = true;
        }
        uint32_t full = word(q + 8);
        q += 16 + ((full + 7) & ~7u);
    }
    return have_format && have_size;
}

// Where a whole frame of `width` x `height` 4-byte pixels lies in a mapped
// buffer of `maxsize` bytes whose chunk says `offset`, `size` (0: not said)
// and `stride` (0 or less: packed rows): the first row's offset and the row
// step, or false when the frame does not fit -- a row shorter than its
// pixels (the converter reads width*4 bytes from each row start), a side
// past the 8192 the offer allows, or rows past the chunk or the buffer.
inline bool FrameInBuffer(uint32_t maxsize, uint32_t offset, uint32_t size, int32_t stride,
                          int width, int height, size_t* start, int* step) {
    if (width <= 0 || height <= 0 || width > 8192 || height > 8192 || maxsize == 0) return false;
    int64_t row = int64_t{width} * 4;
    int64_t s = stride > 0 ? stride : row;
    if (s < row) return false;
    uint64_t need = static_cast<uint64_t>(s) * static_cast<uint64_t>(height);
    if (size != 0 && size < need) return false;
    uint64_t off = offset % maxsize;
    if (off + need > maxsize) return false;
    *start = static_cast<size_t>(off);
    *step = static_cast<int>(s);
    return true;
}

}  // namespace spa

// The portal's request object for a handle token (org.freedesktop.portal.
// Request): /org/freedesktop/portal/desktop/request/SENDER/TOKEN, SENDER the
// connection's unique name without its ':' and with '.' as '_'.
inline std::string PortalRequestPath(const std::string& unique_name, const std::string& token) {
    std::string sender;
    for (char c : unique_name) {
        if (c == ':') continue;
        sender.push_back(c == '.' ? '_' : c);
    }
    return "/org/freedesktop/portal/desktop/request/" + sender + "/" + token;
}

}  // namespace tackywebrtc

#endif  // TACKY_MEDIA_WEBRTC_SCREEN_POD_H
