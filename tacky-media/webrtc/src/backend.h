// Shared state of the libwebrtc implementation of tacky_media.h.
#ifndef TACKY_MEDIA_WEBRTC_BACKEND_H
#define TACKY_MEDIA_WEBRTC_BACKEND_H

#include "tacky_media.h"
#include "common.h"
#include "pulse_guard.h"

#include <atomic>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "api/audio/audio_device.h"
#include "api/audio/audio_frame_processor.h"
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
struct TransformSlot;
}

// A pc of the caller's, or the name of an open preview (tacky_media_open_preview),
// which has no Peer and is addressed by events the same way. The memory stays
// until tacky_media_close, so a handle the caller still holds after
// tacky_media_close_peer answers TACKY_MEDIA_E_CLOSED instead of being freed.
struct tacky_media_pc {
    tacky_media_backend* b = nullptr;
    std::string id;
    void* user = nullptr;
    uint64_t tag = 0;                     // the registry's key (Emit)
    bool preview = false;
    std::atomic<bool> closed{false};
    std::unique_ptr<tackywebrtc::Peer> peer;
    tacky_media_role role = TACKY_MEDIA_ROLE_AUTO;
    bool data = false;
    bool no_video = false;
    int video_layers = 1;                 // tacky_media_set_video_layers: the next video track's
    bool own_line = false;                // tacky_media_set_own_line: the next video tracks'
    bool audio = false;                   // tacky_media_attach_audio done
    bool offered = false;                 // a data pc whose channel made our offer
    std::atomic<bool> low_queued{false};  // a dataLow waits for delivery
    std::atomic<int64_t> msgs_sent{0}, bytes_sent{0}, msgs_received{0}, bytes_received{0};
};

// One event on its way to the caller, with the strings and bytes it points
// to. An arq_node first, so common.c's queue carries it as it is.
struct Item : arq_node {
    tacky_media_pc* pc = nullptr;
    tacky_media_event ev{};
    std::deque<std::string> strs;  // a deque: what ev points to never moves
    // A data message's receive budget and its charge, given back once the
    // item is delivered or dropped.
    std::shared_ptr<tackywebrtc::RecvBudget> budget;
    uint64_t charge = 0;

    explicit Item(tacky_media_event_type type) : arq_node{} { ev.type = type; }
    ~Item();
    const char* Keep(std::string s) {
        strs.push_back(std::move(s));
        return strs.back().c_str();
    }
};

struct tacky_media_backend {
    arq q{};
    tacky_media_config cfg{};
    std::string frame_dir;
    // Every pc and preview opened, live or closed, until tacky_media_close.
    std::vector<std::unique_ptr<tacky_media_pc>> pcs;
};

namespace tackywebrtc {

// Every tacky_media_* call that touches a pc or the engine holds this, so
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
    // `data`: the pc was made for data (tacky_media_peer_config.data); one
    // that was not refuses the peer's channels (OnDataChannel).
    Peer(uint64_t tag, std::string handle, bool data);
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

    // The microphone muted (capture volume 0: mute or hold), and until
    // attach_audio has said whether it is: every audio track of ours is
    // disabled, the ones a renegotiation adds later too (AudioAddTrack).
    // Under g_ops.
    bool capture_muted = true;

    // Tracks the peer added, under libwebrtc's own track id. OnTrack adds them
    // on the signaling thread while the ops look them up, so they are
    // reached through these.
    void AddRemoteTrack(webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> track);
    webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> FindRemoteTrack(
        const std::string& id) const;
    std::vector<webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> RemoteTracks() const;
    // The playback gain (the peer's audio tracks' source volume): set on
    // every audio track the peer has and kept for those it adds later
    // (AddRemoteTrack), so a renegotiation's new line is not heard at full
    // volume on hold.
    void SetRemoteAudioGain(double gain);

    PeerVideo* video = nullptr;  // owned by video.cc

    // The frame transform (transform.h): none until one is set, then the
    // slot every transformer of the pc shares, and the senders and
    // receivers given one (held, so an address is never taken for another).
    std::shared_ptr<TransformSlot> transform;
    std::map<const void*, webrtc::scoped_refptr<webrtc::RefCountInterface>> transformed;

    // tacky_media_set_codec_preference: per kind, the codec names first, as
    // given; applied to every transceiver of that kind the pc has and gets.
    std::map<int, std::vector<std::string>> codec_prefs;

    // The one data channel of a data pc (tacky_media.h): the one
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
    // The receive budget every channel of this pc charges (recv_budget.h):
    // one per pc, so a channel that replaces a closed one starts from what
    // the closed one's messages still hold, not from nothing.
    const std::shared_ptr<tackywebrtc::RecvBudget>& recv_budget() const { return recv_budget_; }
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
    const bool data_;
    const std::shared_ptr<tackywebrtc::RecvBudget> recv_budget_;
    webrtc::scoped_refptr<webrtc::PeerConnectionInterface> pc_;
    mutable std::mutex remote_mu_;
    std::map<std::string, webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> remote_tracks_;
    double remote_gain_ = -1.0;  // under remote_mu_; < 0: never set, libwebrtc's own
    mutable std::mutex channel_mu_;
    webrtc::scoped_refptr<webrtc::DataChannelInterface> channel_;
    std::shared_ptr<ChannelObs> channel_obs_;
};

// dataLow fires when the send buffer falls below this many bytes (§2).
constexpr uint64_t DATA_LOW_MARK = TACKY_MEDIA_DATA_LOW;

// libwebrtc's threads, device module and factory: one for the process.
// The threads are started by the first tacky_media_open and stopped by the
// last tacky_media_close; the factory and its device module only while a pc
// is open (tacky_media_create_peer makes them, the last pc's close drops
// them), so a client with no call holds no audio device and nothing polls
// one. Under g_ops.
struct Engine {
    std::unique_ptr<webrtc::Thread> network, worker, signaling;
    webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm;
    uint64_t adm_made = 0;  // factories' device modules made, for the test hook
    // No platform module opened: adm is libwebrtc's dummy, which moves no
    // audio, and every attachAudio says so.
    // Until the sound server it wanted is there (audio_watch.cc, which
    // clears this on the worker thread).
    std::atomic<bool> no_audio_device{false};
    webrtc::scoped_refptr<webrtc::PeerConnectionFactoryInterface> factory;
    std::vector<tacky_media_backend*> backends;  // open
    size_t live = 0;                             // pcs open, of every backend
};

Engine* E();

// Queue an event for the pc or preview `tag` names; from any thread. Dropped
// once that is closed (its tag left the registry).
void Emit(uint64_t tag, std::unique_ptr<Item> it);
void EmitError(uint64_t tag, const char* op, const std::string& reason, bool fatal,
               tacky_media_device_kind kind = TACKY_MEDIA_DEVICE_NONE,
               const char* sdp_type = nullptr);
void EmitFallback(uint64_t tag, tacky_media_device_kind kind, const std::string& id,
                  const std::string& reason);
void EmitVideoChannel(uint64_t tag, const std::string& track, tacky_media_video_direction dir,
                      const std::string& mid, const char* stream);
void EmitDataLow(uint64_t tag);
// The shared screen ended by itself: deviceLost kind camera, id
// TACKY_MEDIA_SCREEN_DEVICE (ABI 1.4; an older caller's advisory error).
// Any thread.
void EmitScreenLost(uint64_t tag, const std::string& reason);

// audio.cc
struct AudioDevice {
    std::string name;
    std::string id;
    bool is_default;
    // The module gives this device no id (libwebrtc's PulseAudio one, any):
    // `id` is its place in the list, another device's once the list changes.
    bool by_place = false;
};
// The platform's module, initialised, or null; `server` is told of its
// connection to the sound server, where it makes one.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreatePlatformAdm(
    const webrtc::Environment& env, const std::shared_ptr<SoundServer>& server);
// That one, or a test rig's, or libwebrtc's dummy when none opens.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateAdm(const webrtc::Environment& env,
                                                           const std::shared_ptr<SoundServer>& server,
                                                           bool* no_device);
// null_adm.cc: the module of TACKY_MEDIA_WEBRTC_DUMMY_AUDIO, silence on a 10 ms clock.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateNullAdm(int tone_hz = 0);
void AudioAttach(Peer* peer, const tacky_media_audio_options& o);
void AudioSetDevice(Peer* peer, bool capture, const std::string& id);
void AudioSetVolume(Peer* peer, bool capture, float volume);
// Whether the pc has the microphone on, told to the capture's gate
// (mic_gate.h) after its audio tracks or its mute changed; `closing`, it has
// not. Under g_ops.
void AudioGate(const Peer* peer, bool closing = false);
// That gate, for the factory: every frame of the microphone goes through it.
std::unique_ptr<webrtc::AudioFrameProcessor> AudioGateProcessor();
// The devices `adm` has, on the engine's worker thread; without g_ops.
std::vector<AudioDevice> AudioDevices(webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm,
                                      bool capture);
// Whether the device module records or plays now.
bool AudioRunning(bool capture);
// The index of device `id` among `adm`'s (its id, the part after another
// backend's `<backend>:`, or its name), or -1; with a `name`, of the one so
// named (AudioWatchPin). On the thread `adm` is used on
// (the worker, but for a module not in use yet).
int AudioDeviceIndex(webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm, bool capture,
                     const std::string& id, const std::string& name);

// audio_watch.cc: a side of the device module that stopped by itself and did
// not come back at a first restart (audio_watch.h): its kind, the device the
// caller picked ("" the default) and why. From the worker thread.
// Or, `fallback`, a picked device the sound server came back without: the
// side is on the default.
using AudioTellFn =
    std::function<void(bool capture, const std::string& id, const std::string& why, bool fallback)>;
// `inner` watched, on the worker thread (desktop; not the dummy module,
// unless it stands in for one whose sound server is away). When `server`
// goes, a new platform module, of `env`, takes its place once one is back.
webrtc::scoped_refptr<webrtc::AudioDeviceModule> WatchAdm(
    webrtc::scoped_refptr<webrtc::AudioDeviceModule> inner, const webrtc::Environment& env,
    std::shared_ptr<SoundServer> server, AudioTellFn tell);
// The sound server of the module watched is gone, and not back yet: what the
// module is asked for is noted, and done then. On the worker thread.
bool AudioWatchAway();
// On the worker thread, before the watched module is let go: no look after.
void AudioWatchStop();
// The device the caller picked for a side ("" the default), which a restart
// opens again, and its name where the id is only a place in a list; from any
// thread.
void AudioWatchPin(bool capture, const std::string& id, const std::string& name);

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
// the host's on_log. Process-wide: the last open with an on_log owns it; its
// close hands it to the newest other one, and set_log_level on one takes it.
void LogOpen(const tacky_media_backend* owner, tacky_media_log_fn fn, void* user,
             tacky_media_log_level level);
void LogSetLevel(const tacky_media_backend* owner, tacky_media_log_level level);
void LogClose(const tacky_media_backend* owner);
// A log line or an error event's reason with its ICE passwords and TURN
// credentials out of sight (src/common.c's ar_redact).
std::string Redact(const std::string& text);

// video.cc. `dir` is the frame directory the streams listen in.
// `layers` 2 or 3: simulcast (a track of our own offer only, no transceiver).
// `own_line`: never a line the pc has (tacky_media_set_own_line).
bool VideoAddTrack(Peer* peer, const std::string& track,
                   webrtc::scoped_refptr<webrtc::RtpTransceiverInterface> transceiver = nullptr,
                   int layers = 1, bool own_line = false);
void VideoAttachSender(Peer* peer, const std::string& track, const std::string& device,
                       const std::string& dir);
void VideoAttachReceiver(Peer* peer, const std::string& track, const std::string& dir);
// Off lets the camera go (the device closes with its last holder), on opens
// the one last chosen again: `dir` as VideoSetDevice's.
void VideoSetEnabled(Peer* peer, bool on, const std::string& dir);
// `id` TACKY_MEDIA_SCREEN_DEVICE: the shared screen; a camera id from the
// screen: back to the camera. `dir` for a preview stream it makes.
void VideoSetDevice(Peer* peer, const std::string& id, const std::string& dir);
std::vector<CameraInfo> VideoEnumerate();
// The preview `tag` names holds the camera; false when it said why not.
bool VideoOpenPreview(uint64_t tag, const std::string& device, const std::string& dir);
void VideoClosePreview(uint64_t tag);
void VideoClosePeer(Peer* peer);
// After a description is applied: a sender or receiver whose transceiver
// stopped (its m-section rejected or removed in a renegotiation) lets its
// camera, its track and its incoming stream go, so a later video m-section
// starts afresh. Under g_ops.
void VideoReap(Peer* peer);
// Drops the shared camera; before the engine's threads go.
void VideoCloseAll();
// The shared screen on a sender of its own beside the camera's (ABI 1.10):
// a send-only track `track`, which attachVideoSender puts on the screen;
// false when the pc has one. Under g_ops.
bool VideoAddScreenTrack(Peer* peer, const std::string& track);
// That track off the pc, its capture let go; or the camera's sender on a
// line of our own making, its camera let go; false for another track.
bool VideoRemoveTrack(Peer* peer, const std::string& track);
bool VideoHasScreenTrack(Peer* peer);
// Its picture sent, or black with the capture kept; false without the track.
bool VideoSetScreenEnabled(Peer* peer, bool on);
// Whether the camera's sender is on the screen (tacky_media_set_video_device).
bool VideoOnScreen(Peer* peer);
// tacky_media_test_add_video: a video track on the shared camera beside
// the pc's sender.
bool VideoAddExtra(Peer* peer, const std::string& track);
// The sender of a video track published anew (tacky_media_republish_track).
void VideoMoveSender(Peer* peer, const webrtc::scoped_refptr<webrtc::RtpSenderInterface>& from,
                     const webrtc::scoped_refptr<webrtc::RtpSenderInterface>& to);
// Whether the pc has a video sender of ours (one per pc).
bool VideoSending(Peer* peer);
// Whether the peer sends its camera and receives video.
void VideoState(Peer* peer, bool* sending, bool* receiving);
// Frames published into this peer's preview and incoming streams, for tests.
void VideoStreamCounts(Peer* peer, uint64_t* preview, uint64_t* incoming);
// The shared camera, for tests: open now, times opened, holders, preview frames.
void VideoCameraState(int* open, int* opens, int* users, uint64_t* preview);
// The device let go last is still being closed, for tests.
bool VideoCameraClosing();
// The shared screen, for tests: capturing now, holders.
void VideoScreenState(int* open, int* users);
// The window the next screen picker comes up over (ScreenCast.Start's
// parent_window: `wayland:<handle>`, `x11:<XID>`, "" for none). Under g_ops.
void VideoSetScreenParent(const std::string& parent_window);
const std::string& VideoScreenParent();

}  // namespace tackywebrtc

#endif  // TACKY_MEDIA_WEBRTC_BACKEND_H
