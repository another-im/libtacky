// Shared state of the libwebrtc implementation of another_rtc.h.
#ifndef ANOTHER_RTC_WEBRTC_BACKEND_H
#define ANOTHER_RTC_WEBRTC_BACKEND_H

#include "another_rtc.h"
#include "common.h"

#include <atomic>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "api/audio/audio_device.h"
#include "api/data_channel_interface.h"
#include "api/environment/environment.h"
#include "api/media_stream_interface.h"
#include "api/peer_connection_interface.h"
#include "api/rtp_transceiver_interface.h"
#include "rtc_base/thread.h"

#if defined(WEBRTC_ANDROID)
#include <jni.h>

#include "sdk/android/native_api/video/video_source.h"
#endif

#include "api/video/video_frame.h"
#include "api/video/video_sink_interface.h"

namespace tackywebrtc {
class Peer;
class RecvBudget;
}

// A pc of the caller's, or the name of an open preview (another_rtc_open_preview),
// which has no Peer and is addressed by events the same way. The memory stays
// until another_rtc_close, so a handle the caller still holds after
// another_rtc_close_peer answers ANOTHER_RTC_E_CLOSED instead of being freed.
struct another_rtc_pc {
    another_rtc_backend* b = nullptr;
    std::string id;
    void* user = nullptr;
    uint64_t tag = 0;                     // the registry's key (Emit)
    bool preview = false;
    std::atomic<bool> closed{false};
    std::unique_ptr<tackywebrtc::Peer> peer;
    another_rtc_role role = ANOTHER_RTC_ROLE_AUTO;
    bool data = false;
    bool no_video = false;
    bool audio = false;                   // another_rtc_attach_audio done
    bool offered = false;                 // a data pc whose channel made our offer
    std::atomic<bool> low_queued{false};  // a dataLow waits for delivery
    std::atomic<int64_t> msgs_sent{0}, bytes_sent{0}, msgs_received{0}, bytes_received{0};
};

// One event on its way to the caller, with the strings and bytes it points
// to. An arq_node first, so common.c's queue carries it as it is.
struct Item : arq_node {
    another_rtc_pc* pc = nullptr;
    another_rtc_event ev{};
    std::deque<std::string> strs;  // a deque: what ev points to never moves
    // A data message's receive budget and its charge, given back once the
    // item is delivered or dropped.
    std::shared_ptr<tackywebrtc::RecvBudget> budget;
    uint64_t charge = 0;

    explicit Item(another_rtc_event_type type) : arq_node{} { ev.type = type; }
    ~Item();
    const char* Keep(std::string s) {
        strs.push_back(std::move(s));
        return strs.back().c_str();
    }
};

struct another_rtc_backend {
    arq q{};
    another_rtc_config cfg{};
    std::string frame_dir;
    // Every pc and preview opened, live or closed, until another_rtc_close.
    std::vector<std::unique_ptr<another_rtc_pc>> pcs;
};

namespace tackywebrtc {

// Every another_rtc_* call that touches a pc or the engine holds this, so
// they run one at a time whatever thread the host calls from: the engine and
// the camera are the process's, so the lock is too. Never held while the event callback runs,
// and never taken on a libwebrtc thread (they only queue), so an op may wait
// on one (BlockingCall) while holding it.
extern std::mutex g_ops;

struct PeerVideo;
class ChannelObs;

class Peer : public webrtc::PeerConnectionObserver {
 public:
    // Out of line: the channel observer is a complete type only in
    // webrtc_backend.cc, and an inline constructor would instantiate the
    // member's destructor in every file that includes this header.
    Peer(uint64_t tag, std::string handle);
    ~Peer() override;

    // What its events are addressed by (Emit), and the caller's id, for logs.
    uint64_t tag() const { return tag_; }
    const std::string& handle() const { return handle_; }
    webrtc::PeerConnectionInterface* pc() { return pc_.get(); }
    void set_pc(webrtc::scoped_refptr<webrtc::PeerConnectionInterface> pc) {
        pc_ = std::move(pc);
    }

    // Tracks the caller added, under the handle it chose. Under g_ops.
    std::map<std::string, webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> local_tracks;

    // Tracks the peer added, under libwebrtc's own track id. OnTrack adds them
    // on the signaling thread while the ops look them up, so they are
    // reached through these.
    void AddRemoteTrack(webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> track);
    webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> FindRemoteTrack(
        const std::string& id) const;
    std::vector<webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> RemoteTracks() const;

    PeerVideo* video = nullptr;  // owned by video.cc

    // The one data channel of a data pc (JINGLE-FT.md §2.5): the one
    // OpenDataChannel created, or the peer's, whichever SetChannel's glare
    // rule keeps. Set by the op or on the signaling thread by OnDataChannel;
    // read by the ops, so it is reached through the lock. The lock covers the
    // fields only: never a call on the channel (every one is a blocking proxy
    // to the signaling thread, which takes this lock itself, see SetChannel).
    void SetChannel(webrtc::scoped_refptr<webrtc::DataChannelInterface> channel);
    webrtc::scoped_refptr<webrtc::DataChannelInterface> Channel() const;
    void DropChannel();
    // Whether this observer is the current channel's; the observer's callbacks
    // ask before emitting (signaling thread).
    bool IsCurrentObserver(const ChannelObs* obs) const;
    // The send-side low-water mark: true while more than DATA_LOW_MARK bytes
    // were buffered at the last send, so the next drop below it is a dataLow.
    std::atomic<bool> data_above{false};

    void OnSignalingChange(webrtc::PeerConnectionInterface::SignalingState) override {}
    void OnDataChannel(webrtc::scoped_refptr<webrtc::DataChannelInterface>) override;
    void OnIceGatheringChange(webrtc::PeerConnectionInterface::IceGatheringState) override;
    void OnConnectionChange(webrtc::PeerConnectionInterface::PeerConnectionState) override;
    void OnIceCandidate(const webrtc::IceCandidate*) override;
    void OnTrack(webrtc::scoped_refptr<webrtc::RtpTransceiverInterface>) override;

 private:
    const uint64_t tag_;
    std::string handle_;
    webrtc::scoped_refptr<webrtc::PeerConnectionInterface> pc_;
    mutable std::mutex remote_mu_;
    std::map<std::string, webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> remote_tracks_;
    mutable std::mutex channel_mu_;
    webrtc::scoped_refptr<webrtc::DataChannelInterface> channel_;
    std::shared_ptr<ChannelObs> channel_obs_;
};

// dataLow fires when the send buffer falls below this many bytes (§2).
constexpr uint64_t DATA_LOW_MARK = ANOTHER_RTC_DATA_LOW;

// libwebrtc's threads, device module and factory: one for the process,
// started by the first another_rtc_open and stopped by the last
// another_rtc_close. Under g_ops.
struct Engine {
    std::unique_ptr<webrtc::Thread> network, worker, signaling;
    webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm;
    // No platform module opened: adm is libwebrtc's dummy, which moves no
    // audio, and every attachAudio says so.
    bool no_audio_device = false;
    webrtc::scoped_refptr<webrtc::PeerConnectionFactoryInterface> factory;
    std::vector<another_rtc_backend*> backends;  // open
    size_t live = 0;                             // pcs open, of every backend
};

Engine* E();

// Queue an event for the pc or preview `tag` names; from any thread. Dropped
// once that is closed (its tag left the registry).
void Emit(uint64_t tag, std::unique_ptr<Item> it);
void EmitError(uint64_t tag, const char* op, const std::string& reason, bool fatal,
               another_rtc_device_kind kind = ANOTHER_RTC_DEVICE_NONE,
               const char* sdp_type = nullptr);
void EmitFallback(uint64_t tag, another_rtc_device_kind kind, const std::string& id,
                  const std::string& reason);
void EmitVideoChannel(uint64_t tag, const std::string& track, another_rtc_video_direction dir,
                      const std::string& mid, const char* stream);
void EmitDataLow(uint64_t tag);

// audio.cc
struct AudioDevice {
    std::string name;
    std::string id;
    bool is_default;
};
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateAdm(const webrtc::Environment& env);
// null_adm.cc: the module of ANOTHER_RTC_WEBRTC_DUMMY_AUDIO, silence on a 10 ms clock.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateNullAdm();
void AudioAttach(Peer* peer, const another_rtc_audio_options& o);
void AudioSetDevice(Peer* peer, bool capture, const std::string& id);
void AudioSetVolume(Peer* peer, bool capture, float volume);
// The devices `adm` has, on the engine's worker thread; without g_ops.
std::vector<AudioDevice> AudioDevices(webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm,
                                      bool capture);
// Whether the device module records or plays now.
bool AudioRunning(bool capture);

// facing: 0 unknown, 1 front, 2 back, as in rtc-mv.
struct CameraInfo {
    std::string name;
    std::string id;
    int facing;
};

#if defined(WEBRTC_ANDROID)
// android.cc. Null or empty until the app has loaded the library through Java.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateJavaAdm(const webrtc::Environment& env);

// Camera2 through libwebrtc's Java capturer. Frames arrive as GPU textures.
class AndroidCamera {
 public:
    static std::vector<CameraInfo> Enumerate();
    AndroidCamera();
    ~AndroidCamera();
    webrtc::VideoSourceInterface<webrtc::VideoFrame>* source() { return source_.get(); }
    bool Open(const std::string& device_id, int width, int height, int fps);
    void Close();
    const std::string& device_id() const { return device_id_; }

 private:
    webrtc::scoped_refptr<webrtc::JavaVideoTrackSourceInterface> source_;
    jobject egl_ = nullptr;
    jobject helper_ = nullptr;
    jobject capturer_ = nullptr;
    std::string device_id_;
};
#endif

#if defined(WEBRTC_MAC)
// macos_camera.mm. AVFoundation, because libwebrtc's modules/video_capture is
// a null factory on this platform -- CreateDeviceInfo() returns nothing and
// there is no camera at all through its own API.
//
// Unlike the Android one, which hands over a source, this drives a sink: the
// frames arrive NV12 on a queue of its own and go straight to whoever asked,
// which is how the VideoCaptureModule feeds the same CameraSource elsewhere.
class MacCamera {
 public:
    static std::vector<CameraInfo> Enumerate();
    MacCamera() = default;
    ~MacCamera();
    bool Open(const std::string& device_id, int width, int height, int fps,
              webrtc::VideoSinkInterface<webrtc::VideoFrame>* sink);
    void Close();
    const std::string& device_id() const { return device_id_; }

 private:
    // An AVCaptureSession, its output, the sample-buffer delegate and the
    // serial queue the delegate runs on, each retained. void* rather than id:
    // this header is read by C++ translation units. The queue is kept so that
    // Close() can wait for a callback already running on it.
    void* session_ = nullptr;
    void* output_ = nullptr;
    void* delegate_ = nullptr;
    void* queue_ = nullptr;
    std::string device_id_;
};
#endif

// logging.cc: libwebrtc's log (and the frame stream writer's, through it) to
// the host's on_log. Process-wide: the last open with an on_log owns it.
void LogOpen(const another_rtc_backend* owner, another_rtc_log_fn fn, void* user,
             another_rtc_log_level level);
void LogSetLevel(const another_rtc_backend* owner, another_rtc_log_level level);
void LogClose(const another_rtc_backend* owner);

// video.cc. `dir` is the frame directory the streams listen in.
bool VideoAddTrack(Peer* peer, const std::string& track,
                   webrtc::scoped_refptr<webrtc::RtpTransceiverInterface> transceiver = nullptr);
void VideoAttachSender(Peer* peer, const std::string& track, const std::string& device,
                       const std::string& dir);
void VideoAttachReceiver(Peer* peer, const std::string& track, const std::string& dir);
void VideoSetEnabled(Peer* peer, bool on);
void VideoSetDevice(Peer* peer, const std::string& id);
std::vector<CameraInfo> VideoEnumerate();
// The preview `tag` names holds the camera; false when it said why not.
bool VideoOpenPreview(uint64_t tag, const std::string& device, const std::string& dir);
void VideoClosePreview(uint64_t tag);
void VideoClosePeer(Peer* peer);
// Drops the shared camera; before the engine's threads go.
void VideoCloseAll();
// Whether the peer sends its camera and receives video.
void VideoState(Peer* peer, bool* sending, bool* receiving);
// Frames published into this peer's preview and incoming streams, for tests.
void VideoStreamCounts(Peer* peer, uint64_t* preview, uint64_t* incoming);
// The shared camera, for tests: open now, times opened, holders, preview frames.
void VideoCameraState(int* open, int* opens, int* users, uint64_t* preview);

}  // namespace tackywebrtc

#endif  // ANOTHER_RTC_WEBRTC_BACKEND_H
