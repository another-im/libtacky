// The suites' screen: synthetic frames on a thread of their own
// (TACKY_MEDIA_WEBRTC_FAKE_SCREEN), so a container with no compositor proves
// the screen's path through the sender, the preview and the peer.
#include "screen.h"

#include <atomic>
#include <chrono>
#include <cstring>
#include <thread>

#include "api/video/i420_buffer.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

constexpr int kWidth = 1280;
constexpr int kHeight = 720;
constexpr int kFps = 15;

class FakeScreen : public ScreenProducer {
 public:
    FakeScreen(int end_after_ms, int stall_ms) : end_after_ms_(end_after_ms), stall_ms_(stall_ms) {}
    ~FakeScreen() override { Stop(); }

    bool Start(ScreenSink* sink, std::string*) override {
        sink_ = sink;
        stop_ = false;
        thread_ = std::thread([this] { Run(); });
        return true;
    }

    void Stop() override {
        stop_ = true;
        if (stall_ms_ > 0 && thread_.joinable()) {
            std::this_thread::sleep_for(std::chrono::milliseconds(stall_ms_));
        }
        if (thread_.joinable()) thread_.join();
    }

 private:
    void Run() {
        auto start = std::chrono::steady_clock::now();
        int64_t n = 0;
        while (!stop_) {
            if (end_after_ms_ > 0 &&
                std::chrono::steady_clock::now() - start >
                    std::chrono::milliseconds(end_after_ms_)) {
                sink_->OnScreenEnded("the screen share was stopped");
                return;
            }
            scoped_refptr<I420Buffer> b = I420Buffer::Create(kWidth, kHeight);
            // Bars that move, unlike the fake camera's flat field.
            for (int y = 0; y < kHeight; y++) {
                uint8_t* row = b->MutableDataY() + y * b->StrideY();
                for (int x = 0; x < kWidth; x++) {
                    row[x] = static_cast<uint8_t>(((x + n * 8) / 64 % 2) ? 200 : 40);
                }
            }
            memset(b->MutableDataU(), 128, b->StrideU() * ((kHeight + 1) / 2));
            memset(b->MutableDataV(), 128, b->StrideV() * ((kHeight + 1) / 2));
            int64_t now = std::chrono::duration_cast<std::chrono::microseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count();
            sink_->OnScreenFrame(
                VideoFrame::Builder().set_video_frame_buffer(b).set_timestamp_us(now).build());
            n++;
            std::this_thread::sleep_for(std::chrono::milliseconds(1000 / kFps));
        }
    }

    const int end_after_ms_;
    const int stall_ms_;
    ScreenSink* sink_ = nullptr;
    std::atomic<bool> stop_{false};
    std::thread thread_;
};

}  // namespace

std::unique_ptr<ScreenProducer> CreateFakeScreen(int end_after_ms, int stall_ms) {
    return std::make_unique<FakeScreen>(end_after_ms, stall_ms);
}

}  // namespace tackywebrtc
