// Camera capture, and video frames published into frame streams
// (framestream/).
#include "backend.h"
#include "fanout.h"
#include "screen.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "api/video/i420_buffer.h"
#include "api/video/video_frame.h"
#include "api/video/video_sink_interface.h"
#include "api/video/video_source_interface.h"
#include "modules/video_capture/video_capture.h"
#include "modules/video_capture/video_capture_factory.h"
#include "pc/video_track_source.h"
#include "rtc_base/logging.h"
#include "rtc_base/time_utils.h"

extern "C" {
#include "framestream.h"
}

namespace tackywebrtc {
namespace {
using namespace webrtc;

constexpr int kCaptureWidth = 640;
constexpr int kCaptureHeight = 480;
constexpr int kCaptureFps = 30;
// What a sender whose video is off sends (BlackSource): enough for the peer
// to have black soon, a lost frame made up for and a late viewer served.
constexpr int kBlackFps = 5;

// VideoBroadcaster has no public header in the prebuilt; fanout.h stands in
// and holds its contract (RemoveSink returns only once no delivery to that
// sink is in progress, so the encoder may die the moment it returns). Like
// VideoBroadcaster, a sink that wants black frames (a disabled track) gets
// black ones of the same size; the other VideoSinkWants are ignored, the
// camera has one capability.
class Fanout : public VideoSourceInterface<VideoFrame> {
 public:
    void AddOrUpdateSink(VideoSinkInterface<VideoFrame>* sink,
                         const VideoSinkWants& wants) override {
        fanout_.Add(sink, wants.black_frames);
    }

    void RemoveSink(VideoSinkInterface<VideoFrame>* sink) override { fanout_.Remove(sink); }

    void Broadcast(const VideoFrame& frame) {
        fanout_.Broadcast(frame, [this, &frame]() { return Black(frame); });
    }

 private:
    // Camera thread only.
    VideoFrame Black(const VideoFrame& frame) {
        if (black_ == nullptr || black_->width() != frame.width() ||
            black_->height() != frame.height()) {
            black_ = I420Buffer::Create(frame.width(), frame.height());
            I420Buffer::SetBlack(black_.get());
        }
        return VideoFrame::Builder()
            .set_video_frame_buffer(black_)
            .set_rotation(frame.rotation())
            .set_timestamp_us(frame.timestamp_us())
            .set_id(frame.id())
            .build();
    }

    FanoutOf<VideoSinkInterface<VideoFrame>, VideoFrame> fanout_;
    scoped_refptr<I420Buffer> black_;
};

class Stream {
 public:
    bool Create(const char* what, const std::string& dir) {
        what_ = what;
        stream_ = tfs_stream_create(dir.c_str());
        if (stream_ == nullptr) {
            RTC_LOG(LS_ERROR) << "tacky: " << what_ << " frame stream could not be created";
            return false;
        }
        RTC_LOG(LS_INFO) << "tacky: " << what_ << " frames on " << tfs_stream_name(stream_);
        return true;
    }

    ~Stream() { tfs_stream_destroy(stream_); }

    void Publish(const VideoFrame& frame) {
        if (stream_ == nullptr) return;
        scoped_refptr<I420BufferInterface> i420 = frame.video_frame_buffer()->ToI420();
        if (i420 == nullptr) return;
        if (frame.rotation() != kVideoRotation_0) i420 = I420Buffer::Rotate(*i420, frame.rotation());
        const int w = i420->width(), h = i420->height();
        if (tfs_stream_publish(stream_, i420->DataY(), i420->StrideY(), i420->DataU(),
                                 i420->StrideU(), i420->DataV(), i420->StrideV(),
                                 w, h, frame.timestamp_us() * 1000, 0) != 0)
            return;
        if (w != last_w_ || h != last_h_) {
            RTC_LOG(LS_INFO) << "tacky: " << what_ << " frames now " << w << "x" << h;
            last_w_ = w;
            last_h_ = h;
        }
        published_++;
    }

    uint64_t published() const { return published_.load(); }

    // What a reader connects to: videoChannel's {kind stream, name}.
    const char* name() const { return tfs_stream_name(stream_); }

 private:
    TfsStream* stream_ = nullptr;
    std::atomic<uint64_t> published_{0};
    const char* what_ = "";
    int last_w_ = 0, last_h_ = 0;
};

// The size of the pictures the camera last gave, for black ones like them.
std::atomic<int> g_camera_width{kCaptureWidth};
std::atomic<int> g_camera_height{kCaptureHeight};

void NoteCameraSize(const VideoFrame& frame) {
    const bool turned =
        frame.rotation() == kVideoRotation_90 || frame.rotation() == kVideoRotation_270;
    g_camera_width = turned ? frame.height() : frame.width();
    g_camera_height = turned ? frame.width() : frame.height();
}

// Closes a camera off g_ops: stopping one waits for its capture thread or
// the platform (a second for a V4L2 camera that gives no frames), and every
// media op, with the Tcl thread making one, would wait with it. One close at
// a time; Wait before the device is opened again, or its owner goes. Windows
// closes in place, as it always did: DirectShow's objects stay on the thread
// that made them.
class DeviceCloser {
 public:
    ~DeviceCloser() { Wait(); }

    template <typename F>
    void Run(F close) {
        Wait();
#if defined(WEBRTC_WIN)
        close();
#else
        closing_ = true;
        thread_ = std::thread([this, close] {
            close();
            closing_ = false;
        });
#endif
    }

    void Wait() {
        if (thread_.joinable()) thread_.join();
    }

    bool closing() const { return closing_; }

 private:
    std::thread thread_;
    std::atomic<bool> closing_{false};
};

#if defined(WEBRTC_ANDROID)
class CameraSource : public VideoTrackSource, public VideoSinkInterface<VideoFrame> {
 public:
    CameraSource() : VideoTrackSource(/*remote=*/false) {}
    ~CameraSource() override { closer_.Wait(); }

    VideoSourceInterface<VideoFrame>* source() override { return camera_.source(); }

    void OnFrame(const VideoFrame& frame) override {
        NoteCameraSize(frame);
        std::lock_guard<std::mutex> guard(preview_mu_);
        if (preview_ != nullptr) preview_->Publish(frame);
    }

    bool Open(const std::string& device_id) {
        closer_.Wait();
        if (!camera_.Open(device_id, kCaptureWidth, kCaptureHeight, kCaptureFps)) return false;
        SetState(kLive);
        return true;
    }

    // Returns at once, the device closed soon after (DeviceCloser).
    void Close() {
        closer_.Run([this] { camera_.Close(); });
    }
    void WaitClosed() { closer_.Wait(); }
    bool closing() const { return closer_.closing(); }

    // The sink is added and removed outside preview_mu_: the source delivers
    // frames under its own lock.
    void EnablePreview(Stream* stream) {
        bool had;
        {
            std::lock_guard<std::mutex> guard(preview_mu_);
            had = preview_ != nullptr;
            preview_ = stream;
        }
        if (source() == nullptr) return;
        if (stream != nullptr && !had) source()->AddOrUpdateSink(this, VideoSinkWants());
        if (stream == nullptr && had) source()->RemoveSink(this);
    }

    const std::string& device_id() const { return camera_.device_id(); }

 private:
    AndroidCamera camera_;
    std::mutex preview_mu_;
    Stream* preview_ = nullptr;
    DeviceCloser closer_;
};
#else
class CameraSource : public VideoTrackSource, public VideoSinkInterface<VideoFrame> {
 public:
    CameraSource() : VideoTrackSource(/*remote=*/false) {}
    ~CameraSource() override { closer_.Wait(); }

    VideoSourceInterface<VideoFrame>* source() override { return &fanout_; }

    void OnFrame(const VideoFrame& frame) override {
        NoteCameraSize(frame);
        fanout_.Broadcast(frame);
        std::lock_guard<std::mutex> guard(preview_mu_);
        if (preview_ != nullptr) preview_->Publish(frame);
    }

    bool Open(const std::string& device_id) {
        closer_.Wait();
        CloseDevice();
        // For tests: a synthetic camera, `none`, a machine with no camera, or
        // stall:<ms>, one whose close takes ms.
        const char* fake = getenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA");
        if (fake != nullptr && strcmp(fake, "none") == 0 && device_id != "test") return false;
        if (device_id == "test" || fake != nullptr) {
            RTC_LOG(LS_INFO) << "tacky: camera opened (synthetic)";
            device_id_ = device_id.empty() ? "fake" : device_id;
            fake_stall_ms_ = 0;
            if (fake != nullptr && strncmp(fake, "stall:", 6) == 0) {
                for (const char* c = fake + 6; *c >= '0' && *c <= '9' && fake_stall_ms_ < 10000; c++) {
                    fake_stall_ms_ = fake_stall_ms_ * 10 + (*c - '0');
                }
            }
            SetState(kLive);
            fake_stop_ = false;
            fake_ = std::thread([this] { FakeLoop(); });
            return true;
        }
#if defined(WEBRTC_MAC)
        // AVFoundation, and it picks the first camera itself when asked for
        // none. It logs what it opened and at what size (macos_camera.mm).
        if (!camera_.Open(device_id, kCaptureWidth, kCaptureHeight, kCaptureFps, this)) {
            return false;
        }
        device_id_ = camera_.device_id();
#else
        std::string id = device_id;
        if (id.empty()) {
            std::unique_ptr<VideoCaptureModule::DeviceInfo> info(
                VideoCaptureFactory::CreateDeviceInfo());
            if (info == nullptr || info->NumberOfDevices() == 0) return false;
            char name[256] = {0};
            char unique[256] = {0};
            if (info->GetDeviceName(0, name, sizeof(name), unique, sizeof(unique)) != 0) {
                return false;
            }
            id = unique;
        }
        capture_ = VideoCaptureFactory::Create(id.c_str());
        if (capture_ == nullptr) {
            RTC_LOG(LS_WARNING) << "tacky: camera " << id << " did not open";
            return false;
        }
        capture_->RegisterCaptureDataCallback(this);
        VideoCaptureCapability capability;
        capability.width = kCaptureWidth;
        capability.height = kCaptureHeight;
        capability.maxFPS = kCaptureFps;
        capability.videoType = VideoType::kI420;
        if (capture_->StartCapture(capability) != 0) {
            RTC_LOG(LS_WARNING) << "tacky: camera " << id << " would not start capturing";
            CloseDevice();
            return false;
        }
        RTC_LOG(LS_INFO) << "tacky: camera " << id << " capturing, asked for "
                         << kCaptureWidth << "x" << kCaptureHeight << "@" << kCaptureFps;
        device_id_ = id;
#endif
        SetState(kLive);
        return true;
    }

    // Returns at once, the device closed soon after (DeviceCloser).
    void Close() {
        closer_.Run([this] { CloseDevice(); });
    }
    void WaitClosed() { closer_.Wait(); }
    bool closing() const { return closer_.closing(); }

    void EnablePreview(Stream* stream) {
        std::lock_guard<std::mutex> guard(preview_mu_);
        preview_ = stream;
    }

    const std::string& device_id() const { return device_id_; }

 private:
#if defined(WEBRTC_MAC)
    MacCamera camera_;
#endif

    void CloseDevice() {
        if (fake_.joinable()) {
            fake_stop_ = true;
            fake_.join();
            if (fake_stall_ms_ > 0) {
                std::this_thread::sleep_for(std::chrono::milliseconds(fake_stall_ms_));
            }
        }
#if defined(WEBRTC_MAC)
        camera_.Close();
#else
        if (capture_ == nullptr) return;
        capture_->StopCapture();
        capture_->DeRegisterCaptureDataCallback();
        capture_ = nullptr;
#endif
    }

    void FakeLoop() {
        int64_t frame = 0;
        while (!fake_stop_) {
            scoped_refptr<I420Buffer> buffer =
                I420Buffer::Create(kCaptureWidth, kCaptureHeight);
            uint8_t luma = static_cast<uint8_t>(40 + (frame * 3) % 180);
            memset(buffer->MutableDataY(), luma, buffer->StrideY() * kCaptureHeight);
            memset(buffer->MutableDataU(), 128, buffer->StrideU() * ((kCaptureHeight + 1) / 2));
            memset(buffer->MutableDataV(), 128, buffer->StrideV() * ((kCaptureHeight + 1) / 2));
            int64_t now = std::chrono::duration_cast<std::chrono::microseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count();
            OnFrame(VideoFrame::Builder()
                        .set_video_frame_buffer(buffer)
                        .set_timestamp_us(now)
                        .build());
            frame++;
            std::this_thread::sleep_for(std::chrono::milliseconds(1000 / kCaptureFps));
        }
    }

    Fanout fanout_;
    scoped_refptr<VideoCaptureModule> capture_;
    std::mutex preview_mu_;
    Stream* preview_ = nullptr;
    std::string device_id_;
    std::thread fake_;
    std::atomic<bool> fake_stop_{false};
    int fake_stall_ms_ = 0;
    DeviceCloser closer_;
};

#endif

// What a sender whose video is off sends, its camera let go: a few black
// frames a second, the size the camera's were, so the peer has black and not
// the last picture for as long as the video is off, whoever else holds the
// camera, and an SFU a track with something on it. One for the process,
// ticking while a sender is on it.
class BlackSource : public VideoTrackSource {
 public:
    BlackSource() : VideoTrackSource(/*remote=*/false) { SetState(kLive); }
    ~BlackSource() override { Stop(); }

    VideoSourceInterface<VideoFrame>* source() override { return &fanout_; }

    // Ticking, the next frame at once: a sender has just come.
    void Start() {
        std::lock_guard<std::mutex> guard(mu_);
        now_ = true;
        if (!thread_.joinable()) {
            stop_ = false;
            thread_ = std::thread([this] { Loop(); });
        }
        cv_.notify_all();
    }

    void Stop() {
        {
            std::lock_guard<std::mutex> guard(mu_);
            stop_ = true;
            cv_.notify_all();
        }
        if (thread_.joinable()) thread_.join();
        thread_ = std::thread();
    }

 private:
    void Loop() {
        scoped_refptr<I420Buffer> black;
        std::unique_lock<std::mutex> lock(mu_);
        while (!stop_) {
            now_ = false;
            lock.unlock();
            const int w = g_camera_width, h = g_camera_height;
            if (black == nullptr || black->width() != w || black->height() != h) {
                black = I420Buffer::Create(w, h);
                I420Buffer::SetBlack(black.get());
            }
            fanout_.Broadcast(VideoFrame::Builder()
                                  .set_video_frame_buffer(black)
                                  .set_timestamp_us(TimeMicros())
                                  .build());
            lock.lock();
            cv_.wait_for(lock, std::chrono::milliseconds(1000 / kBlackFps),
                         [this] { return stop_ || now_; });
        }
    }

    Fanout fanout_;
    std::mutex mu_;
    std::condition_variable cv_;
    bool stop_ = false;
    bool now_ = false;
    std::thread thread_;
};

class StreamSink : public VideoSinkInterface<VideoFrame> {
 public:
    explicit StreamSink(Stream* stream) : stream_(stream) {}
    void OnFrame(const VideoFrame& frame) override { stream_->Publish(frame); }
 private:
    Stream* stream_;
};

// The camera: one for the process, as a device opens once. Every pc's video
// track is made on it; it captures while any sender whose video is on or any
// preview holds it, and its one preview stream is everyone's self-view. Under
// g_ops.
struct SharedCamera {
    scoped_refptr<CameraSource> source;  // made on first use; tracks hold it
    std::set<uint64_t> users;            // the tags of pcs and previews
    std::unique_ptr<Stream> preview;
    bool open = false;
    int opens = 0;                       // for tests
};

// Never destroyed (webrtc_backend.cc's E()): its source's capture thread
// may still deliver at exit.
SharedCamera& Cam() {
    static SharedCamera* cam = new SharedCamera;
    return *cam;
}

scoped_refptr<CameraSource> CameraSourceShared() {
    if (Cam().source == nullptr) Cam().source = make_ref_counted<CameraSource>();
    return Cam().source;
}

// Holds the camera for `user`, opening it if nobody does yet, its preview
// stream in `dir`. An id that will not open falls back to the default and
// tells `user` so.
bool AcquireCamera(uint64_t user, const std::string& device, const std::string& dir,
                   std::string* why) {
    SharedCamera& c = Cam();
    scoped_refptr<CameraSource> src = CameraSourceShared();
    if (!c.open) {
        if (!src->Open(device)) {
            if (!device.empty()) {
                EmitFallback(user, TACKY_MEDIA_DEVICE_CAMERA, device, "camera did not open");
            }
            if (device.empty() || !src->Open("")) {
                *why = "no camera could be opened";
                return false;
            }
        }
        c.open = true;
        c.opens++;
        // The camera is open again (Open restarts capture), and OnFrame
        // reaches the preview under the camera's lock: detach any old stream
        // before it is replaced, or a frame between the two lines publishes
        // into freed memory.
        src->EnablePreview(nullptr);
        c.preview = std::make_unique<Stream>();
        if (!c.preview->Create("preview", dir)) c.preview.reset();
        src->EnablePreview(c.preview.get());
    }
    c.users.insert(user);
    return true;
}

// The last holder's release ends the preview stream here and closes the
// device off g_ops.
void ReleaseCamera(uint64_t user) {
    SharedCamera& c = Cam();
    if (c.users.erase(user) == 0 || !c.users.empty() || !c.open) return;
    c.source->EnablePreview(nullptr);
    c.source->Close();
    c.preview.reset();
    c.open = false;
}

// The black source and the pcs sending it. Under g_ops.
struct SharedBlack {
    scoped_refptr<BlackSource> source;
    std::set<uint64_t> users;
};

SharedBlack& Blk() {
    static SharedBlack* b = new SharedBlack;
    return *b;
}

void AcquireBlack(uint64_t user) {
    SharedBlack& b = Blk();
    if (b.users.insert(user).second) b.source->Start();
}

void ReleaseBlack(uint64_t user) {
    SharedBlack& b = Blk();
    if (b.users.erase(user) != 0 && b.users.empty()) b.source->Stop();
}

// The shared screen (TACKY_MEDIA_SCREEN_DEVICE): a source the producer
// (screen.h) feeds, fanned out to every sender on it as the camera is, with
// a preview stream of its own.
class ScreenSource : public VideoTrackSource, public ScreenSink {
 public:
    ScreenSource() : VideoTrackSource(/*remote=*/false) {}

    VideoSourceInterface<VideoFrame>* source() override { return &fanout_; }
    // The encoder favours detail over motion.
    bool is_screencast() const override { return true; }

    void OnScreenFrame(const VideoFrame& frame) override {
        fanout_.Broadcast(frame);
        std::lock_guard<std::mutex> guard(preview_mu_);
        if (preview_ != nullptr) preview_->Publish(frame);
    }

    void OnScreenEnded(const std::string& why) override;

    void EnablePreview(Stream* stream) {
        std::lock_guard<std::mutex> guard(preview_mu_);
        preview_ = stream;
    }

    std::atomic<bool> ended{false};

 private:
    Fanout fanout_;
    std::mutex preview_mu_;
    Stream* preview_ = nullptr;
};

// What a producer delivers to: the shared source while the gate is open.
// StopScreen closes it under g_ops and leaves the producer's Stop, which
// joins the portal's thread (inside a D-Bus call of up to 25 s when
// xdg-desktop-portal does not answer), to a thread of its own: g_ops, and
// with it every media op and the Tcl thread making one, never waits on the
// portal (RVL-C L5). Nothing reaches the source once the gate is shut but a
// frame already past it.
class ScreenGate : public ScreenSink {
 public:
    explicit ScreenGate(scoped_refptr<ScreenSource> target) : target_(std::move(target)) {}
    void Shut() { open_ = false; }
    void OnScreenFrame(const VideoFrame& frame) override {
        if (open_) target_->OnScreenFrame(frame);
    }
    void OnScreenEnded(const std::string& why) override {
        if (open_) target_->OnScreenEnded(why);
    }

 private:
    const scoped_refptr<ScreenSource> target_;
    std::atomic<bool> open_{true};
};

// One for the process, under g_ops but for `notify`, which the producer's
// thread reads when the capture ends by itself.
struct SharedScreen {
    // One per capture: a pc still on a screen that ended is on that one's
    // source, so what another pc shares next never reaches it.
    scoped_refptr<ScreenSource> source;
    std::unique_ptr<ScreenGate> gate;
    std::unique_ptr<ScreenProducer> producer;
    std::set<uint64_t> users;
    std::mutex notify_mu;
    std::set<uint64_t> notify;           // users, for OnScreenEnded
    std::unique_ptr<Stream> preview;
    bool open = false;
};

SharedScreen& Scr() {
    static SharedScreen* s = new SharedScreen;
    return *s;
}

void ScreenSource::OnScreenEnded(const std::string& why) {
    ended = true;
    RTC_LOG(LS_INFO) << "tacky: screen ended: " << why;
    std::set<uint64_t> users;
    {
        std::lock_guard<std::mutex> guard(Scr().notify_mu);
        users = Scr().notify;
    }
    for (uint64_t tag : users) EmitScreenLost(tag, why);
}

void StopScreen() {
    SharedScreen& s = Scr();
    if (!s.open) return;
    if (s.gate != nullptr) s.gate->Shut();
    if (s.producer != nullptr) {
        // The producer, then the gate it delivers to, freed off g_ops. The
        // library is never unloaded (RTLD_NODELETE), so the thread may
        // outlive tacky_media_close.
        std::thread([p = std::move(s.producer), g = std::move(s.gate)]() mutable {
            p->Stop();
            p.reset();
            g.reset();
        }).detach();
    }
    s.producer.reset();
    s.gate.reset();
    s.source->EnablePreview(nullptr);
    s.preview.reset();
    s.open = false;
}

// The window the next screen picker comes up over
// (tacky_media_set_screen_parent), "" for none. Under g_ops, as the rest of
// the shared screen.
std::string g_screen_parent;

// TACKY_MEDIA_WEBRTC_FAKE_SCREEN: 1 for the suites' synthetic screen,
// end:<ms> for one that ends by itself after ms, stall:<ms> for one whose
// stop takes ms (a portal that does not answer).
std::unique_ptr<ScreenProducer> NewScreenProducer(std::string* why) {
    const char* fake = getenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN");
    if (fake != nullptr && *fake != '\0') {
        // Digits by hand: atoi is strtol, which glibc 2.38's headers turn
        // into __isoc23_strtol and the library's glibc floor with it.
        int end = 0, stall = 0;
        int* n = strncmp(fake, "end:", 4) == 0 ? &end : strncmp(fake, "stall:", 6) == 0 ? &stall : nullptr;
        if (n != nullptr) {
            for (const char* c = strchr(fake, ':') + 1; *c >= '0' && *c <= '9' && *n < 1000000; c++) {
                *n = *n * 10 + (*c - '0');
            }
        }
        return CreateFakeScreen(end, stall);
    }
    return CreatePortalScreen(g_screen_parent, why);
}

// Holds the screen for `user`, starting the capture (the user's pick) if
// nobody holds it yet or the last one ended.
bool AcquireScreen(uint64_t user, const std::string& dir, std::string* why) {
    SharedScreen& s = Scr();
    if (s.open && s.source->ended) {
        // Whoever has not let the ended screen go holds nothing of the
        // next: left a user, it would keep that one capturing for good.
        StopScreen();
        s.users.clear();
        std::lock_guard<std::mutex> guard(s.notify_mu);
        s.notify.clear();
    }
    if (!s.open) {
        s.source = make_ref_counted<ScreenSource>();
        s.producer = NewScreenProducer(why);
        if (s.producer == nullptr) return false;
        s.preview = std::make_unique<Stream>();
        if (!s.preview->Create("screen", dir)) s.preview.reset();
        s.source->EnablePreview(s.preview.get());
        s.gate = std::make_unique<ScreenGate>(s.source);
        if (!s.producer->Start(s.gate.get(), why)) {
            s.producer.reset();
            s.gate.reset();
            s.source->EnablePreview(nullptr);
            s.preview.reset();
            return false;
        }
        s.open = true;
    }
    s.users.insert(user);
    std::lock_guard<std::mutex> guard(s.notify_mu);
    s.notify.insert(user);
    return true;
}

void ReleaseScreen(uint64_t user) {
    SharedScreen& s = Scr();
    {
        std::lock_guard<std::mutex> guard(s.notify_mu);
        s.notify.erase(user);
    }
    if (s.users.erase(user) == 0 || !s.users.empty()) return;
    StopScreen();
}

// What a screen track of a pc sends (TACKY_MEDIA_CAP_SCREEN_TRACK): a source
// of its own, so the track is there, under the caller's name, before any
// screen is picked, and outlives a capture that ended. While the pc holds
// the shared screen it is one more sink of that capture's fan-out.
class ScreenRelay : public VideoTrackSource, public VideoSinkInterface<VideoFrame> {
 public:
    ScreenRelay() : VideoTrackSource(/*remote=*/false) { SetState(kLive); }
    VideoSourceInterface<VideoFrame>* source() override { return &fanout_; }
    bool is_screencast() const override { return true; }
    void OnFrame(const VideoFrame& frame) override { fanout_.Broadcast(frame); }

 private:
    Fanout fanout_;
};

}  // namespace

struct PeerVideo {
    scoped_refptr<CameraSource> camera;
    // What the sender sends now: the camera's track, the screen's, or black
    // while our video is off.
    scoped_refptr<VideoTrackInterface> local_track;
    scoped_refptr<VideoTrackInterface> camera_track;
    scoped_refptr<VideoTrackInterface> black_track;   // made when first needed
    scoped_refptr<VideoTrackInterface> screen_track;
    scoped_refptr<ScreenSource> screen_source;   // screen_track's
    bool on_screen = false;
    bool holds_screen = false;
    // The sender has neither camera nor screen (GoDark): our video is off,
    // and black is sent, or no camera opened, and nothing is until the next
    // device named opens or our video is turned off and on.
    bool dark = false;
    // Dark: the camera to open once our video is turned on
    // (VideoSetEnabled): the one it had, or the last one named meanwhile. A
    // share given up with our video off never lights a camera nobody asked
    // for.
    std::optional<std::string> next_camera;
    scoped_refptr<RtpSenderInterface> sender;
    std::string local_handle;
    bool holds_camera = false;
    // setVideoEnabled's last word (on until told otherwise). The track is
    // made disabled and follows this only once attachVideoSender holds its
    // camera or screen: the camera is the process's, so one open for
    // another pc or a preview would otherwise go out on a line the peer
    // offered before the caller asked for any video here.
    bool want_on = true;
    // The sender is on a line of our own making (VideoAddTrack with no
    // transceiver of the peer's): the one tacky_media_remove_track takes.
    bool own_line = false;
    // The peer's video, one stream per track attached (ABI 1.6,
    // TACKY_MEDIA_CAP_MULTI_RECEIVE), keyed by the name it was attached
    // with. The sink is declared after the stream it publishes into, so it
    // goes first.
    struct Incoming {
        std::unique_ptr<Stream> stream;
        std::unique_ptr<StreamSink> sink;
        scoped_refptr<VideoTrackInterface> track;   // nullptr: no such track
    };
    std::map<std::string, Incoming> incoming;
    // The shared screen on a sender of its own beside the camera's
    // (VideoAddScreenTrack): the track on its relay from the add, the
    // capture held from attachVideoSender until the track is removed, the
    // capture ends or the pc closes. `capture` is the shared source the
    // relay is a sink of.
    struct ScreenTrack {
        scoped_refptr<RtpSenderInterface> sender;
        scoped_refptr<VideoTrackInterface> track;
        scoped_refptr<ScreenRelay> relay;
        scoped_refptr<ScreenSource> capture;
        std::string handle;
        bool holds = false;
        bool want_on = true;   // tacky_media_set_screen_enabled's last word
    } screen;
};

namespace {

PeerVideo* VideoOf(Peer* peer) {
    if (peer->video == nullptr) peer->video = new PeerVideo();
    return peer->video;
}

}  // namespace

namespace {

// `track` on a line of its own. AddTrack takes any line of its kind that
// never sent, so on a pc whose peer shares its screen our camera or screen
// would have gone out on the line that only brings the peer's.
scoped_refptr<RtpSenderInterface> AddOwnLine(Peer* peer, scoped_refptr<VideoTrackInterface> track,
                                             const std::vector<RtpEncodingParameters>& encodings) {
    RtpTransceiverInit init;
    init.direction = RtpTransceiverDirection::kSendRecv;
    init.stream_ids = {"tacky"};
    init.send_encodings = encodings;
    auto made = peer->pc()->AddTransceiver(track, init);
    return made.ok() ? made.value()->sender() : nullptr;
}

// Whether AddTrack would put a new video track on a line the pc has. Where it
// would not, a camera stays with AddTrack also under tacky_media_set_own_line:
// such a track joins the peer's camera line if the two add theirs at once.
bool AddTrackWouldReuse(Peer* peer) {
    for (auto& t : peer->pc()->GetTransceivers()) {
        if (t->media_type() == MediaType::VIDEO && !t->stopped() && !t->stopping() &&
            t->sender()->track() == nullptr) {
            return true;
        }
    }
    return false;
}

}  // namespace

// The track is made on the shared camera, which opens at attachVideoSender.
// A transceiver from the peer's offer is sent on instead of adding one.
bool VideoAddTrack(Peer* peer, const std::string& track,
                   scoped_refptr<RtpTransceiverInterface> transceiver, int layers, bool own_line) {
    Engine* b = E();
    PeerVideo* v = VideoOf(peer);
    if (v->sender != nullptr) return false;
    if (v->camera == nullptr) v->camera = CameraSourceShared();
    if (v->camera->source() == nullptr) return false;
    // The peer's track already has that id.
    auto video_track = b->factory->CreateVideoTrack(
        v->camera, transceiver != nullptr ? "tacky-video" : track);
    if (video_track == nullptr) return false;
    video_track->set_enabled(v->holds_camera && v->want_on);
    if (transceiver != nullptr) {
        if (!transceiver->sender()->SetTrack(video_track.get())) return false;
        transceiver->sender()->SetStreams({"tacky"});
        if (!transceiver->SetDirectionWithError(RtpTransceiverDirection::kSendRecv).ok()) {
            return false;
        }
        v->sender = transceiver->sender();
    } else {
        // Simulcast (tacky_media_set_video_layers): the encodings
        // lowest first, rids q, h, f as LiveKit's and Element Call's
        // clients name them, each half the size of the next.
        std::vector<RtpEncodingParameters> encodings;
        if (layers > 1) {
            static const char* const kRids[] = {"q", "h", "f"};
            for (int i = 0; i < layers; i++) {
                RtpEncodingParameters e;
                e.rid = kRids[i];
                e.active = true;
                e.scale_resolution_down_by = static_cast<double>(1 << (layers - 1 - i));
                encodings.push_back(e);
            }
        }
        if (own_line && AddTrackWouldReuse(peer)) {
            v->sender = AddOwnLine(peer, video_track, encodings);
        } else {
            auto sender = encodings.empty() ? peer->pc()->AddTrack(video_track, {"tacky"})
                                            : peer->pc()->AddTrack(video_track, {"tacky"}, encodings);
            if (sender.ok()) v->sender = sender.value();
        }
        if (v->sender == nullptr) return false;
    }
    v->local_track = video_track;
    v->camera_track = video_track;
    v->on_screen = false;
    v->own_line = transceiver == nullptr;
    v->local_handle = track;
    peer->local_tracks[track] = video_track;
    return true;
}

namespace {

// The sender's track becomes `track` (RtpSender::SetTrack: no
// renegotiation), on or off as `on` says.
bool SwapTrack(Peer* peer, scoped_refptr<VideoTrackInterface> track, bool on) {
    PeerVideo* v = peer->video;
    track->set_enabled(on);
    if (!v->sender->SetTrack(track.get())) return false;
    v->local_track = track;
    peer->local_tracks[v->local_handle] = track;
    if (track != v->black_track) ReleaseBlack(peer->tag());
    return true;
}

// The sender on black. The track has the camera's id: a line made anew for
// it (tacky_media_republish_track) names our track as before.
bool SendBlack(Peer* peer) {
    PeerVideo* v = peer->video;
    if (Blk().source == nullptr) Blk().source = make_ref_counted<BlackSource>();
    if (v->black_track == nullptr) {
        v->black_track = E()->factory->CreateVideoTrack(Blk().source, v->camera_track->id());
    }
    if (v->black_track == nullptr || !SwapTrack(peer, v->black_track, false)) return false;
    AcquireBlack(peer->tag());
    return true;
}

// Our video turned off, or a switch between screen and camera that failed:
// the screen is off this sender and released whatever else did not work, so a
// share the user ended never goes on being captured or sent (another pc may
// keep the shared source running). A camera already held goes on; with none
// the sender sends black while our video is off, else nothing, until a device
// opens (VideoSetEnabled, VideoSetDevice).
void GoDark(Peer* peer) {
    PeerVideo* v = peer->video;
    if (v->screen_track != nullptr) v->screen_track->set_enabled(false);
    const bool black = !v->holds_camera && !v->want_on && SendBlack(peer);
    if (!black && v->local_track != v->camera_track && !SwapTrack(peer, v->camera_track, false)) {
        v->sender->SetTrack(nullptr);
        ReleaseBlack(peer->tag());
    }
    v->on_screen = false;
    if (v->holds_screen) ReleaseScreen(peer->tag());
    v->holds_screen = false;
    v->dark = !v->holds_camera;
    v->next_camera.reset();
    v->camera_track->set_enabled(v->holds_camera && v->want_on);
}

// The sender on the shared screen: held, its track sent, its preview shown,
// the camera let go. Errors go to `op`.
void UseScreen(Peer* peer, const std::string& dir, const char* op) {
    PeerVideo* v = peer->video;
    // No sender (its VideoAddTrack failed, or a renegotiation reaped it):
    // nothing to put the screen on, so nothing is captured.
    if (v->sender == nullptr) {
        EmitError(peer->tag(), op, "no video sender on this pc", false);
        return;
    }
    // The pc's screen track is the screen's: the camera's sender stays the
    // camera's, and what it sends is not touched.
    if (v->screen.sender != nullptr) {
        EmitError(peer->tag(), op, "this pc shares the screen on a track of its own", false);
        return;
    }
    const bool over = v->holds_screen && (v->screen_source != Scr().source || Scr().source->ended);
    if (v->on_screen && v->holds_screen && !over) return;
    std::string why;
    if (over) {
        ReleaseScreen(peer->tag());
        v->holds_screen = false;
    }
    if (!v->holds_screen) {
        if (!AcquireScreen(peer->tag(), dir, &why)) {
            GoDark(peer);
            EmitError(peer->tag(), op, "screen capture is not available: " + why, false);
            return;
        }
        v->holds_screen = true;
    }
    if (v->screen_track == nullptr || v->screen_source != Scr().source) {
        v->screen_source = Scr().source;
        v->screen_track = E()->factory->CreateVideoTrack(Scr().source, "tacky-screen");
    }
    if (v->screen_track == nullptr || !SwapTrack(peer, v->screen_track, v->want_on)) {
        GoDark(peer);
        EmitError(peer->tag(), op, "the screen could not be sent", false);
        return;
    }
    v->on_screen = true;
    v->dark = false;
    v->next_camera.reset();
    if (v->holds_camera) {
        ReleaseCamera(peer->tag());
        v->holds_camera = false;
    }
    if (Scr().preview != nullptr) {
        EmitVideoChannel(peer->tag(), v->local_handle, TACKY_MEDIA_VIDEO_PREVIEW, "video",
                         Scr().preview->name());
    }
}

// The sender on the camera `device`, from the screen or from neither; with our
// video off the device is only noted, to open when it is on. No camera to be
// had still ends a share (GoDark): the user is told their screen is no longer
// shown.
void UseCamera(Peer* peer, const std::string& device, const std::string& dir, const char* op) {
    PeerVideo* v = peer->video;
    if (v->sender == nullptr || v->camera_track == nullptr) {
        EmitError(peer->tag(), op, "no video sender on this pc", false);
        return;
    }
    if (!v->holds_camera && !v->want_on) {
        GoDark(peer);
        v->next_camera = device;
        return;
    }
    std::string why;
    if (!v->holds_camera) {
        if (!AcquireCamera(peer->tag(), device, dir, &why)) {
            GoDark(peer);
            v->next_camera = device;
            EmitError(peer->tag(), op, why, false);
            return;
        }
        v->holds_camera = true;
    }
    if (!SwapTrack(peer, v->camera_track, v->want_on)) {
        ReleaseCamera(peer->tag());
        v->holds_camera = false;
        GoDark(peer);
        EmitError(peer->tag(), op, "the camera could not be sent", false);
        return;
    }
    v->on_screen = false;
    v->dark = false;
    v->next_camera.reset();
    if (v->holds_screen) {
        ReleaseScreen(peer->tag());
        v->holds_screen = false;
    }
    if (Cam().preview != nullptr) {
        EmitVideoChannel(peer->tag(), v->local_handle, TACKY_MEDIA_VIDEO_PREVIEW, "video",
                         Cam().preview->name());
    }
}

// The screen track off the shared capture: no frame reaches it once this
// returns (the fan-out's Remove waits for a delivery under way).
void ScreenTrackRelease(Peer* peer) {
    PeerVideo::ScreenTrack& st = peer->video->screen;
    if (!st.holds) return;
    if (st.capture != nullptr) st.capture->source()->RemoveSink(st.relay.get());
    st.capture = nullptr;
    st.holds = false;
    if (st.track != nullptr) st.track->set_enabled(false);
    ReleaseScreen(peer->tag());
}

// attachVideoSender on the pc's screen track: the user's pick, or the
// capture another pc already shares. A failure is the screen lost
// (deviceLost kind camera id screen), which is what the caller ends a
// share on; the camera's sender is not touched either way.
void ScreenTrackAttach(Peer* peer, const std::string& device, const std::string& dir) {
    PeerVideo::ScreenTrack& st = peer->video->screen;
    if (device != TACKY_MEDIA_SCREEN_DEVICE) {
        EmitError(peer->tag(), "attachVideoSender", "a screen track sends the screen only", false);
        return;
    }
    // Held on a capture that ended, or that another replaced: let go first.
    if (st.holds && (st.capture != Scr().source || Scr().source->ended)) ScreenTrackRelease(peer);
    if (st.holds) return;
    std::string why;
    if (!AcquireScreen(peer->tag(), dir, &why)) {
        EmitScreenLost(peer->tag(), "screen capture is not available: " + why);
        return;
    }
    st.capture = Scr().source;
    st.holds = true;
    st.capture->source()->AddOrUpdateSink(st.relay.get(), VideoSinkWants());
    st.track->set_enabled(st.want_on);
    if (Scr().preview != nullptr) {
        EmitVideoChannel(peer->tag(), st.handle, TACKY_MEDIA_VIDEO_PREVIEW, "video",
                         Scr().preview->name());
    }
}

}  // namespace

bool VideoHasScreenTrack(Peer* peer) {
    return peer->video != nullptr && peer->video->screen.sender != nullptr;
}

bool VideoSetScreenEnabled(Peer* peer, bool on) {
    if (!VideoHasScreenTrack(peer)) return false;
    PeerVideo::ScreenTrack& st = peer->video->screen;
    st.want_on = on;
    // Off until a capture is held (ScreenTrackAttach).
    if (st.holds) st.track->set_enabled(on);
    return true;
}

bool VideoOnScreen(Peer* peer) {
    return peer->video != nullptr && (peer->video->on_screen || peer->video->holds_screen);
}

bool VideoAddScreenTrack(Peer* peer, const std::string& track) {
    PeerVideo* v = VideoOf(peer);
    if (v->screen.sender != nullptr) return false;
    auto relay = make_ref_counted<ScreenRelay>();
    auto video_track = E()->factory->CreateVideoTrack(relay, track);
    if (video_track == nullptr) return false;
    // Nothing is sent before a screen is attached.
    video_track->set_enabled(false);
    auto sender = AddOwnLine(peer, video_track, {});
    if (sender == nullptr) return false;
    v->screen.sender = sender;
    v->screen.track = video_track;
    v->screen.relay = relay;
    v->screen.handle = track;
    peer->local_tracks[track] = video_track;
    return true;
}

namespace {

// The camera's sender forgotten: what it held let go, a later VideoAddTrack
// starts afresh (a renegotiation that ended it, or its removal).
void ForgetSender(Peer* peer) {
    PeerVideo* v = peer->video;
    if (v->holds_camera) ReleaseCamera(peer->tag());
    v->holds_camera = false;
    if (v->holds_screen) ReleaseScreen(peer->tag());
    v->holds_screen = false;
    ReleaseBlack(peer->tag());
    v->on_screen = false;
    v->dark = false;
    v->own_line = false;
    peer->local_tracks.erase(v->local_handle);
    v->local_track = nullptr;
    v->camera_track = nullptr;
    v->black_track = nullptr;
    v->screen_track = nullptr;
    v->screen_source = nullptr;
    v->next_camera.reset();
    v->sender = nullptr;
    v->local_handle.clear();
}

}  // namespace

bool VideoRemoveTrack(Peer* peer, const std::string& track) {
    PeerVideo* v = peer->video;
    if (v == nullptr) return false;
    // The camera's sender on a line we added: its camera closed (unless a
    // preview or another pc holds it), the sender off the pc.
    if (v->sender != nullptr && v->own_line && v->local_handle == track) {
        auto sender = v->sender;
        ForgetSender(peer);
        v->want_on = true;
        auto gone = peer->pc()->RemoveTrackOrError(sender);
        if (!gone.ok()) {
            RTC_LOG(LS_WARNING) << "tacky: video track " << track << " not removed: "
                                << gone.message();
            sender->SetTrack(nullptr);
        }
        return true;
    }
    if (v->screen.sender == nullptr || v->screen.handle != track) return false;
    ScreenTrackRelease(peer);
    // The sender leaves the pc: its line is inactive in the next offer.
    auto gone = peer->pc()->RemoveTrackOrError(v->screen.sender);
    if (!gone.ok()) {
        RTC_LOG(LS_WARNING) << "tacky: screen track " << track << " not removed: "
                            << gone.message();
        v->screen.sender->SetTrack(nullptr);
    }
    peer->local_tracks.erase(track);
    v->screen = PeerVideo::ScreenTrack();
    return true;
}

void VideoAttachSender(Peer* peer, const std::string& track, const std::string& device,
                       const std::string& dir) {
    PeerVideo* v = VideoOf(peer);
    if (v->screen.sender != nullptr && track == v->screen.handle) {
        ScreenTrackAttach(peer, device, dir);
        return;
    }
    // The sender, not the camera: VideoAddTrack takes the camera before it
    // can fail, and a reaped sender leaves it; neither sends, so neither
    // holds the camera (or the screen) open.
    if (v->sender == nullptr) {
        EmitError(peer->tag(), "attachVideoSender", "no such track: " + track, false);
        return;
    }
    if (v->holds_camera || v->holds_screen) return;
    if (device == TACKY_MEDIA_SCREEN_DEVICE) {
        UseScreen(peer, dir, "attachVideoSender");
        return;
    }
    // Our video off already: the device is not opened before it is on.
    if (v->dark || !v->want_on) {
        UseCamera(peer, device, dir, "attachVideoSender");
        return;
    }
    std::string why;
    if (!AcquireCamera(peer->tag(), device, dir, &why)) {
        // Waiting for VideoSetDevice, or our video turned off and on.
        v->dark = true;
        v->next_camera = device;
        EmitError(peer->tag(), "attachVideoSender", why, false);
        return;
    }
    v->holds_camera = true;
    if (v->local_track != nullptr) v->local_track->set_enabled(v->want_on);
    if (Cam().preview == nullptr) {
        EmitError(peer->tag(), "attachVideoSender", "frame stream could not be created", false);
        return;
    }
    EmitVideoChannel(peer->tag(), track, TACKY_MEDIA_VIDEO_PREVIEW, "video", Cam().preview->name());
}

// The camera on its own: a self-view nothing is sending, held under the
// preview's tag the way a pc holds it.
bool VideoOpenPreview(uint64_t tag, const std::string& device, const std::string& dir) {
    std::string why;
    if (!AcquireCamera(tag, device, dir, &why)) {
        EmitError(tag, "openPreview", why, true);
        return false;
    }
    if (Cam().preview == nullptr) {
        ReleaseCamera(tag);
        EmitError(tag, "openPreview", "frame stream could not be created", true);
        return false;
    }
    EmitVideoChannel(tag, "", TACKY_MEDIA_VIDEO_PREVIEW, "", Cam().preview->name());
    return true;
}

void VideoClosePreview(uint64_t tag) { ReleaseCamera(tag); }

void VideoAttachReceiver(Peer* peer, const std::string& track, const std::string& dir) {
    PeerVideo* v = VideoOf(peer);
    // Once per track: each of the peer's video tracks gets a stream of its own.
    if (v->incoming.count(track) != 0) return;

    scoped_refptr<VideoTrackInterface> remote;
    auto found = peer->FindRemoteTrack(track);
    if (found != nullptr && found->kind() == MediaStreamTrackInterface::kVideoKind) {
        remote = scoped_refptr<VideoTrackInterface>(
            static_cast<VideoTrackInterface*>(found.get()));
    } else if (track == v->local_handle && v->sender != nullptr) {
        // Our own track: the peer's video arrives on its transceiver's receiver.
        for (auto& transceiver : peer->pc()->GetTransceivers()) {
            if (transceiver->sender() != v->sender) continue;
            auto receiver_track = transceiver->receiver()->track();
            if (receiver_track != nullptr &&
                receiver_track->kind() == MediaStreamTrackInterface::kVideoKind) {
                remote = scoped_refptr<VideoTrackInterface>(
                    static_cast<VideoTrackInterface*>(receiver_track.get()));
            }
            break;
        }
    }
    // One stream per remote track, whatever name it was attached by.
    if (remote != nullptr) {
        for (const auto& [name, in] : v->incoming) {
            if (in.track == remote) return;
        }
    }

    PeerVideo::Incoming in;
    in.stream = std::make_unique<Stream>();
    if (!in.stream->Create("incoming", dir)) {
        EmitError(peer->tag(), "attachVideoReceiver", "frame stream could not be created", false);
        return;
    }
    in.sink = std::make_unique<StreamSink>(in.stream.get());
    std::string mid = "video";
    if (remote != nullptr) {
        remote->AddOrUpdateSink(in.sink.get(), VideoSinkWants());
        in.track = remote;
        for (auto& transceiver : peer->pc()->GetTransceivers()) {
            if (transceiver->receiver()->track() == remote) {
                mid = transceiver->mid().value_or(mid);
                break;
            }
        }
        RTC_LOG(LS_INFO) << "tacky: incoming video from track " << track << " (mid " << mid
                         << ") -> stream";
    } else {
        RTC_LOG(LS_WARNING) << "tacky: attachVideoReceiver: no remote video track " << track
                            << "; its stream will stay empty";
        EmitError(peer->tag(), "attachVideoReceiver", "no such track: " + track, false);
    }
    const char* name = in.stream->name();
    v->incoming.emplace(track, std::move(in));
    EmitVideoChannel(peer->tag(), track, TACKY_MEDIA_VIDEO_INCOMING, mid, name);
}

// Off lets this pc's hold on the camera go, and the device closes unless
// another pc or a preview has it; on opens it again.
void VideoSetEnabled(Peer* peer, bool on, const std::string& dir) {
    PeerVideo* v = VideoOf(peer);
    const bool turned_on = on && !v->want_on;
    v->want_on = on;
    if (turned_on && v->next_camera.has_value()) {
        const std::string device = *v->next_camera;
        UseCamera(peer, device, dir, "setVideoDevice");
        return;
    }
    if (!on && (v->holds_camera || v->dark)) {
        // The device open now, whichever was asked for: the user sees it.
        std::optional<std::string> device = v->next_camera;
        if (v->holds_camera) device = Cam().source->device_id();
        const bool held = v->holds_camera;
        v->holds_camera = false;
        GoDark(peer);
        v->next_camera = device;
        // Last, with nothing of the camera's on the sender any more.
        if (held) ReleaseCamera(peer->tag());
        return;
    }
    // Not attached yet: the track stays off until attachVideoSender.
    if (!v->holds_camera && !v->holds_screen) return;
    if (v->local_track != nullptr) v->local_track->set_enabled(on);
}

void VideoSetDevice(Peer* peer, const std::string& id, const std::string& dir) {
    if (peer->video == nullptr || peer->video->camera == nullptr) return;
    PeerVideo* v = peer->video;
    // No sender attached yet: attachVideoSender names the device.
    if (!v->holds_camera && !v->holds_screen && !v->on_screen && !v->dark) return;
    if (id == TACKY_MEDIA_SCREEN_DEVICE) {
        UseScreen(peer, dir, "setVideoDevice");
        return;
    }
    if (v->on_screen || v->dark) {
        UseCamera(peer, id, dir, "setVideoDevice");
        return;
    }
    // The shared camera: every sender and preview moves with it.
    if (!peer->video->holds_camera || !Cam().open) return;
    std::string previous = peer->video->camera->device_id();
    if (peer->video->camera->Open(id)) return;
    EmitFallback(peer->tag(), TACKY_MEDIA_DEVICE_CAMERA, id, "camera did not open");
    peer->video->camera->Open(previous);
}

namespace {

#if !defined(WEBRTC_ANDROID) && !defined(WEBRTC_MAC)
// libwebrtc's own capture module: on Linux every /dev/video* is opened and
// asked what it is (V4L2), on Windows DirectShow.
std::vector<CameraInfo> CaptureModuleCameras() {
    std::vector<CameraInfo> out;
    std::unique_ptr<VideoCaptureModule::DeviceInfo> info(
        VideoCaptureFactory::CreateDeviceInfo());
    if (info == nullptr) return out;
    uint32_t count = info->NumberOfDevices();
    for (uint32_t i = 0; i < count; i++) {
        char name[256] = {0};
        char unique[256] = {0};
        if (info->GetDeviceName(i, name, sizeof(name), unique, sizeof(unique)) != 0) continue;
        out.push_back({name, unique, 0});
    }
    return out;
}
#endif

}  // namespace

// Synchronous, as tacky_media_enumerate_cameras is: the V4L2 scan opens every
// camera node, which took seconds on some systems, so the host calls it
// where waiting is fine (it holds no lock of ours meanwhile).
std::vector<CameraInfo> VideoEnumerate() {
#if defined(WEBRTC_ANDROID)
    return AndroidCamera::Enumerate();
#elif defined(WEBRTC_MAC)
    return MacCamera::Enumerate();
#else
    return CaptureModuleCameras();
#endif
}

bool VideoAddExtra(Peer* peer, const std::string& track) {
    auto video_track = E()->factory->CreateVideoTrack(CameraSourceShared(), track);
    if (video_track == nullptr) return false;
    auto sender = peer->pc()->AddTrack(video_track, {"tacky"});
    if (!sender.ok()) return false;
    peer->local_tracks[track] = video_track;
    return true;
}

void VideoMoveSender(Peer* peer, const scoped_refptr<RtpSenderInterface>& from,
                     const scoped_refptr<RtpSenderInterface>& to) {
    if (peer->video != nullptr && peer->video->sender == from) peer->video->sender = to;
    if (peer->video != nullptr && peer->video->screen.sender == from) peer->video->screen.sender = to;
}

bool VideoSending(Peer* peer) { return peer->video != nullptr && peer->video->sender != nullptr; }

void VideoState(Peer* peer, bool* sending, bool* receiving) {
    *sending = peer->video != nullptr && (peer->video->holds_camera || peer->video->holds_screen ||
                                          peer->video->screen.holds);
    *receiving = peer->video != nullptr && !peer->video->incoming.empty();
}

void VideoStreamCounts(Peer* peer, uint64_t* preview, uint64_t* incoming) {
    *preview = 0;
    *incoming = 0;
    if (peer->video == nullptr) return;
    if (peer->video->on_screen) {
        if (peer->video->holds_screen && Scr().preview != nullptr) {
            *preview = Scr().preview->published();
        }
    } else if (peer->video->holds_camera && Cam().preview != nullptr) {
        *preview = Cam().preview->published();
    }
    for (const auto& [name, in] : peer->video->incoming) *incoming += in.stream->published();
}

namespace {

// Whether `transceiver` is gone for media: stopped, or on its way.
bool Ended(const scoped_refptr<RtpTransceiverInterface>& transceiver) {
    return transceiver->stopped() || transceiver->stopping();
}

}  // namespace

void VideoReap(Peer* peer) {
    PeerVideo* v = peer->video;
    if (v == nullptr) return;
    // A stopped transceiver may already be out of the pc's list (libwebrtc
    // drops one once the description that stopped it is applied), so what
    // is gone is what no live transceiver still carries.
    bool sender_live = false;
    bool screen_live = false;
    std::set<const MediaStreamTrackInterface*> live_tracks;
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (Ended(transceiver)) continue;
        if (v->sender != nullptr && transceiver->sender() == v->sender) sender_live = true;
        if (v->screen.sender != nullptr && transceiver->sender() == v->screen.sender) {
            screen_live = true;
        }
        auto track = transceiver->receiver()->track();
        if (track != nullptr) live_tracks.insert(track.get());
    }
    bool sender_gone = v->sender != nullptr && !sender_live;
    if (sender_gone) {
        RTC_LOG(LS_INFO) << "tacky: video sender " << v->local_handle
                         << " ended by a renegotiation";
        ForgetSender(peer);
    }
    if (v->screen.sender != nullptr && !screen_live) {
        RTC_LOG(LS_INFO) << "tacky: screen track " << v->screen.handle
                         << " ended by a renegotiation";
        const bool held = v->screen.holds;
        ScreenTrackRelease(peer);
        peer->local_tracks.erase(v->screen.handle);
        v->screen = PeerVideo::ScreenTrack();
        // The caller still shows a share: told it is over.
        if (held) EmitScreenLost(peer->tag(), "the peer no longer takes it");
    }
    for (auto it = v->incoming.begin(); it != v->incoming.end();) {
        PeerVideo::Incoming& in = it->second;
        if (in.track == nullptr ||
            live_tracks.count(static_cast<const MediaStreamTrackInterface*>(in.track.get())) != 0) {
            ++it;
            continue;
        }
        RTC_LOG(LS_INFO) << "tacky: incoming video " << it->first << " ended by a renegotiation";
        in.track->RemoveSink(in.sink.get());
        it = v->incoming.erase(it);
    }
}

void VideoClosePeer(Peer* peer) {
    if (peer->video == nullptr) return;
    PeerVideo* v = peer->video;
    for (auto& [name, in] : v->incoming) {
        if (in.track != nullptr) in.track->RemoveSink(in.sink.get());
    }
    if (v->holds_camera) ReleaseCamera(peer->tag());
    if (v->holds_screen) ReleaseScreen(peer->tag());
    ReleaseBlack(peer->tag());
    ScreenTrackRelease(peer);
    delete v;
    peer->video = nullptr;
}

void VideoCloseAll() {
    {
        std::lock_guard<std::mutex> guard(Scr().notify_mu);
        Scr().notify.clear();
    }
    Scr().users.clear();
    StopScreen();
    SharedCamera& c = Cam();
    c.users.clear();
    if (c.open) {
        c.source->EnablePreview(nullptr);
        c.source->Close();
    }
    c.preview.reset();
    c.open = false;
    if (c.source != nullptr) c.source->WaitClosed();
    Blk().users.clear();
    if (Blk().source != nullptr) Blk().source->Stop();
    Blk().source = nullptr;
    // An Android source is bound to the signaling thread about to go.
    c.source = nullptr;
}

void VideoCameraState(int* open, int* opens, int* users, uint64_t* preview) {
    SharedCamera& c = Cam();
    *open = c.open ? 1 : 0;
    *opens = c.opens;
    *users = static_cast<int>(c.users.size());
    *preview = c.preview != nullptr ? c.preview->published() : 0;
}

bool VideoCameraClosing() { return Cam().source != nullptr && Cam().source->closing(); }

void VideoScreenState(int* open, int* users) {
    SharedScreen& s = Scr();
    *open = s.open ? 1 : 0;
    *users = static_cast<int>(s.users.size());
}

void VideoSetScreenParent(const std::string& parent_window) { g_screen_parent = parent_window; }

const std::string& VideoScreenParent() { return g_screen_parent; }

}  // namespace tackywebrtc
