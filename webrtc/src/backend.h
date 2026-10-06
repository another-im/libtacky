// Shared state for the webrtc backend.
#ifndef TACKY_WEBRTC_BACKEND_H
#define TACKY_WEBRTC_BACKEND_H

#include <tcl.h>

#include <functional>
#include <atomic>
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

using Kv = std::vector<std::pair<std::string, std::string>>;

struct PeerVideo;
class ChannelObs;

class Peer : public webrtc::PeerConnectionObserver {
 public:
    // Out of line: the channel observer is a complete type only in
    // webrtc_backend.cc, and an inline constructor would instantiate the
    // member's destructor in every file that includes this header.
    explicit Peer(std::string handle);
    ~Peer() override;

    const std::string& handle() const { return handle_; }
    webrtc::PeerConnectionInterface* pc() { return pc_.get(); }
    void set_pc(webrtc::scoped_refptr<webrtc::PeerConnectionInterface> pc) {
        pc_ = std::move(pc);
    }

    // Tracks the caller added, under the handle it chose. Tcl thread only.
    std::map<std::string, webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> local_tracks;

    // Tracks the peer added, under libwebrtc's own track id. OnTrack adds them
    // on the signaling thread while the Tcl thread looks them up, so they are
    // reached through these.
    void AddRemoteTrack(webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> track);
    webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface> FindRemoteTrack(
        const std::string& id) const;
    std::vector<webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> RemoteTracks() const;

    PeerVideo* video = nullptr;  // owned by video.cc

    // The one data channel of a `-data 1` pc (JINGLE-FT.md §2.5): the one
    // OpenDataChannel created, or the peer's, whichever SetChannel's glare
    // rule keeps. Set on the Tcl thread by the op or on the signaling thread
    // by OnDataChannel; read by SendData/CloseData on the Tcl thread, so it
    // is reached through the lock. The lock covers the fields only: never a
    // call on the channel (every one is a blocking proxy to the signaling
    // thread, which takes this lock itself, see SetChannel).
    bool data_only = false;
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
    std::string handle_;
    webrtc::scoped_refptr<webrtc::PeerConnectionInterface> pc_;
    mutable std::mutex remote_mu_;
    std::map<std::string, webrtc::scoped_refptr<webrtc::MediaStreamTrackInterface>> remote_tracks_;
    mutable std::mutex channel_mu_;
    webrtc::scoped_refptr<webrtc::DataChannelInterface> channel_;
    std::shared_ptr<ChannelObs> channel_obs_;
};

// dataLow fires when the send buffer falls below this many bytes (§2).
constexpr uint64_t DATA_LOW_MARK = 64 * 1024;

// One process-global backend: tacky::media opens exactly one.
struct Backend {
    Tcl_Interp* interp = nullptr;
    Tcl_ThreadId tcl_thread = nullptr;
    std::unique_ptr<webrtc::Thread> network, worker, signaling;
    webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm;
    webrtc::scoped_refptr<webrtc::PeerConnectionFactoryInterface> factory;
    std::map<std::string, std::unique_ptr<Peer>> peers;
    std::string frame_dir;   // where video frame streams listen
    bool open = false;
};

Backend* B();
Peer* Find(const std::string& handle);

// Queue an event to the Tcl thread; safe from any libwebrtc thread.
void Emit(const std::string& pc, const std::string& type, Kv kv);
// Emit on the current thread; only correct when already on the Tcl thread.
void EmitNow(const std::string& pc, const std::string& type, const Kv& kv);
// As Emit, with one more field carried as a Tcl byte array rather than a
// string: a data channel message is bytes, and Tcl_NewStringObj would stop at
// the first NUL. Safe from any thread.
void EmitBytes(const std::string& pc, const std::string& type, Kv kv,
               const std::string& key, std::string bytes);
void EmitNowBytes(const std::string& pc, const std::string& type, const Kv& kv,
                  const std::string& key, const std::string& bytes);
void EmitError(const std::string& pc, const std::string& op, const std::string& reason,
               bool fatal, Kv extra = {});
// Invoke a Tcl command prefix with one argument, at global level.
void CallWithResult(const std::string& cmd_prefix, Tcl_Obj* arg);
// Run fn on the Tcl thread, from any thread: what a slow piece of work done
// elsewhere (the device enumerations) answers through. Dropped once the
// backend has no Tcl thread.
void OnTclThread(std::function<void()> fn);

std::string Opt(int objc, Tcl_Obj* const objv[], int from, const char* name,
                const std::string& dflt = "");
double OptDouble(int objc, Tcl_Obj* const objv[], int from, const char* name, double dflt);

// audio.cc
webrtc::scoped_refptr<webrtc::AudioDeviceModule> CreateAdm(const webrtc::Environment& env);
void AudioAttach(int objc, Tcl_Obj* const objv[]);
void AudioSetDevice(int objc, Tcl_Obj* const objv[]);
void AudioSetVolume(int objc, Tcl_Obj* const objv[]);
void AudioEnumerate(int objc, Tcl_Obj* const objv[]);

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

// logging.cc
int LogSetLevelCmd(void* cd, Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]);
void LogDetach();

// video.cc
bool VideoAddTrack(Peer* peer, const std::string& track,
                   webrtc::scoped_refptr<webrtc::RtpTransceiverInterface> transceiver = nullptr);
void VideoAttachSender(int objc, Tcl_Obj* const objv[]);
void VideoAttachReceiver(int objc, Tcl_Obj* const objv[]);
void VideoSetEnabled(int objc, Tcl_Obj* const objv[]);
void VideoSetDevice(int objc, Tcl_Obj* const objv[]);
void VideoEnumerate(int objc, Tcl_Obj* const objv[]);
void VideoOpenPreview(int objc, Tcl_Obj* const objv[]);
void VideoClosePreview(const std::string& name);
void VideoClosePeer(Peer* peer);
// Drops the shared camera; before the backend's threads go.
void VideoCloseAll();
// Frames published into this peer's preview and incoming streams, for tests.
void VideoStreamCounts(Peer* peer, uint64_t* preview, uint64_t* incoming);
// The shared camera, for tests: open now, times opened, holders, preview frames.
void VideoCameraState(int* open, int* opens, int* users, uint64_t* preview);

}  // namespace tackywebrtc

#endif  // TACKY_WEBRTC_BACKEND_H
