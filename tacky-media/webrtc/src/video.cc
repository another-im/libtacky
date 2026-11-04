// Camera capture, and video frames published into frame streams
// (framestream/).
#include "backend.h"
#include "fanout.h"

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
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

extern "C" {
#include "framestream.h"
}

namespace tackywebrtc {
namespace {
using namespace webrtc;

constexpr int kCaptureWidth = 640;
constexpr int kCaptureHeight = 480;
constexpr int kCaptureFps = 30;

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

#if defined(WEBRTC_ANDROID)
class CameraSource : public VideoTrackSource, public VideoSinkInterface<VideoFrame> {
 public:
    CameraSource() : VideoTrackSource(/*remote=*/false) {}

    VideoSourceInterface<VideoFrame>* source() override { return camera_.source(); }

    void OnFrame(const VideoFrame& frame) override {
        std::lock_guard<std::mutex> guard(preview_mu_);
        if (preview_ != nullptr) preview_->Publish(frame);
    }

    bool Open(const std::string& device_id) {
        if (!camera_.Open(device_id, kCaptureWidth, kCaptureHeight, kCaptureFps)) return false;
        SetState(kLive);
        return true;
    }

    void Close() { camera_.Close(); }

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
};
#else
class CameraSource : public VideoTrackSource, public VideoSinkInterface<VideoFrame> {
 public:
    CameraSource() : VideoTrackSource(/*remote=*/false) {}

    VideoSourceInterface<VideoFrame>* source() override { return &fanout_; }

    void OnFrame(const VideoFrame& frame) override {
        fanout_.Broadcast(frame);
        std::lock_guard<std::mutex> guard(preview_mu_);
        if (preview_ != nullptr) preview_->Publish(frame);
    }

    bool Open(const std::string& device_id) {
        Close();
        // Synthetic camera for tests.
        if (device_id == "test" || getenv("TACKY_MEDIA_WEBRTC_FAKE_CAMERA") != nullptr) {
            RTC_LOG(LS_INFO) << "tacky: camera opened (synthetic)";
            device_id_ = "test";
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
            Close();
            return false;
        }
        RTC_LOG(LS_INFO) << "tacky: camera " << id << " capturing, asked for "
                         << kCaptureWidth << "x" << kCaptureHeight << "@" << kCaptureFps;
        device_id_ = id;
#endif
        SetState(kLive);
        return true;
    }

    void Close() {
        if (fake_.joinable()) {
            fake_stop_ = true;
            fake_.join();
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

    void EnablePreview(Stream* stream) {
        std::lock_guard<std::mutex> guard(preview_mu_);
        preview_ = stream;
    }

    const std::string& device_id() const { return device_id_; }

 private:
#if defined(WEBRTC_MAC)
    MacCamera camera_;
#endif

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
};

#endif

class StreamSink : public VideoSinkInterface<VideoFrame> {
 public:
    explicit StreamSink(Stream* stream) : stream_(stream) {}
    void OnFrame(const VideoFrame& frame) override { stream_->Publish(frame); }
 private:
    Stream* stream_;
};

// The camera: one for the process, as a device opens once. Every pc's video
// track is made on it; it captures while any sender or preview holds it, and
// its one preview stream is everyone's self-view. Under g_ops.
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

void ReleaseCamera(uint64_t user) {
    SharedCamera& c = Cam();
    if (c.users.erase(user) == 0 || !c.users.empty() || !c.open) return;
    c.source->EnablePreview(nullptr);
    c.source->Close();
    c.preview.reset();
    c.open = false;
}

}  // namespace

struct PeerVideo {
    scoped_refptr<CameraSource> camera;
    scoped_refptr<VideoTrackInterface> local_track;
    scoped_refptr<RtpSenderInterface> sender;
    std::string local_handle;
    bool holds_camera = false;
    std::unique_ptr<Stream> incoming;
    std::unique_ptr<StreamSink> sink;
    scoped_refptr<VideoTrackInterface> remote_track;
};

namespace {

PeerVideo* VideoOf(Peer* peer) {
    if (peer->video == nullptr) peer->video = new PeerVideo();
    return peer->video;
}

}  // namespace

// The track is made on the shared camera, which opens at attachVideoSender.
// A transceiver from the peer's offer is sent on instead of adding one.
bool VideoAddTrack(Peer* peer, const std::string& track,
                   scoped_refptr<RtpTransceiverInterface> transceiver) {
    Engine* b = E();
    PeerVideo* v = VideoOf(peer);
    if (v->sender != nullptr) return false;
    if (v->camera == nullptr) v->camera = CameraSourceShared();
    if (v->camera->source() == nullptr) return false;
    // The peer's track already has that id.
    auto video_track = b->factory->CreateVideoTrack(
        v->camera, transceiver != nullptr ? "tacky-video" : track);
    if (video_track == nullptr) return false;
    if (transceiver != nullptr) {
        if (!transceiver->sender()->SetTrack(video_track.get())) return false;
        transceiver->sender()->SetStreams({"tacky"});
        if (!transceiver->SetDirectionWithError(RtpTransceiverDirection::kSendRecv).ok()) {
            return false;
        }
        v->sender = transceiver->sender();
    } else {
        auto sender = peer->pc()->AddTrack(video_track, {"tacky"});
        if (!sender.ok()) return false;
        v->sender = sender.value();
    }
    v->local_track = video_track;
    v->local_handle = track;
    peer->local_tracks[track] = video_track;
    return true;
}

void VideoAttachSender(Peer* peer, const std::string& track, const std::string& device,
                       const std::string& dir) {
    PeerVideo* v = VideoOf(peer);
    if (v->camera == nullptr) {
        EmitError(peer->tag(), "attachVideoSender", "no such track: " + track, false);
        return;
    }
    if (v->holds_camera) return;
    std::string why;
    if (!AcquireCamera(peer->tag(), device, dir, &why)) {
        EmitError(peer->tag(), "attachVideoSender", why, false);
        return;
    }
    v->holds_camera = true;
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
    if (v->incoming != nullptr) return;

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

    v->incoming = std::make_unique<Stream>();
    if (!v->incoming->Create("incoming", dir)) {
        v->incoming.reset();
        EmitError(peer->tag(), "attachVideoReceiver", "frame stream could not be created", false);
        return;
    }
    v->sink = std::make_unique<StreamSink>(v->incoming.get());
    if (remote != nullptr) {
        remote->AddOrUpdateSink(v->sink.get(), VideoSinkWants());
        v->remote_track = remote;
        RTC_LOG(LS_INFO) << "tacky: incoming video from track " << track << " -> stream";
    } else {
        RTC_LOG(LS_WARNING) << "tacky: attachVideoReceiver: no remote video track " << track
                            << "; its stream will stay empty";
        EmitError(peer->tag(), "attachVideoReceiver", "no such track: " + track, false);
    }
    EmitVideoChannel(peer->tag(), track, TACKY_MEDIA_VIDEO_INCOMING, "video", v->incoming->name());
}

void VideoSetEnabled(Peer* peer, bool on) {
    if (peer->video == nullptr) return;
    if (peer->video->local_track != nullptr) peer->video->local_track->set_enabled(on);
}

void VideoSetDevice(Peer* peer, const std::string& id) {
    if (peer->video == nullptr || peer->video->camera == nullptr) return;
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

void VideoState(Peer* peer, bool* sending, bool* receiving) {
    *sending = peer->video != nullptr && peer->video->holds_camera;
    *receiving = peer->video != nullptr && peer->video->incoming != nullptr;
}

void VideoStreamCounts(Peer* peer, uint64_t* preview, uint64_t* incoming) {
    *preview = 0;
    *incoming = 0;
    if (peer->video == nullptr) return;
    if (peer->video->holds_camera && Cam().preview != nullptr) {
        *preview = Cam().preview->published();
    }
    if (peer->video->incoming != nullptr) *incoming = peer->video->incoming->published();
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
    bool sender_live = false, receiver_live = false;
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (Ended(transceiver)) continue;
        if (v->sender != nullptr && transceiver->sender() == v->sender) sender_live = true;
        if (v->remote_track != nullptr &&
            transceiver->receiver()->track() == v->remote_track) {
            receiver_live = true;
        }
    }
    bool sender_gone = v->sender != nullptr && !sender_live;
    bool receiver_gone = v->remote_track != nullptr && !receiver_live;
    if (sender_gone) {
        RTC_LOG(LS_INFO) << "tacky: video sender " << v->local_handle
                         << " ended by a renegotiation";
        if (v->holds_camera) ReleaseCamera(peer->tag());
        v->holds_camera = false;
        peer->local_tracks.erase(v->local_handle);
        v->local_track = nullptr;
        v->sender = nullptr;
        v->local_handle.clear();
    }
    if (receiver_gone) {
        RTC_LOG(LS_INFO) << "tacky: incoming video ended by a renegotiation";
        if (v->sink != nullptr) v->remote_track->RemoveSink(v->sink.get());
        v->remote_track = nullptr;
        v->sink.reset();
        v->incoming.reset();
    }
}

void VideoClosePeer(Peer* peer) {
    if (peer->video == nullptr) return;
    PeerVideo* v = peer->video;
    if (v->remote_track != nullptr && v->sink != nullptr) {
        v->remote_track->RemoveSink(v->sink.get());
    }
    if (v->holds_camera) ReleaseCamera(peer->tag());
    delete v;
    peer->video = nullptr;
}

void VideoCloseAll() {
    SharedCamera& c = Cam();
    c.users.clear();
    if (c.open) {
        c.source->EnablePreview(nullptr);
        c.source->Close();
    }
    c.preview.reset();
    c.open = false;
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

}  // namespace tackywebrtc
