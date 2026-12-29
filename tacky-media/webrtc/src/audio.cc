// Audio devices and gain. The device module is process-global.
#include "backend.h"
#include "mic_gain.h"
#include "mic_gate.h"

#include <cstdlib>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include "api/audio/audio_frame.h"
#include "api/audio/audio_frame_processor.h"
#include "api/audio/create_audio_device_module.h"
#include "rtc_base/logging.h"
#include "rtc_base/time_utils.h"

namespace tackywebrtc {
using namespace webrtc;

namespace {

// On the calling thread.
std::vector<AudioDevice> ListDevices(AudioDeviceModule* adm, bool capture) {
    std::vector<AudioDevice> out;
#if defined(WEBRTC_ANDROID)
    // Android routes audio itself; its device module has no device names,
    // and none is needed to say so.
    (void)adm;
    (void)capture;
    out.push_back({"Default", "default", true});
    return out;
#endif
    if (adm == nullptr) return out;
    int16_t count = capture ? adm->RecordingDevices() : adm->PlayoutDevices();
    for (int16_t i = 0; i < count; i++) {
        char name[kAdmMaxDeviceNameSize] = {0};
        char guid[kAdmMaxGuidSize] = {0};
        int32_t rc = capture ? adm->RecordingDeviceName(i, name, guid)
                             : adm->PlayoutDeviceName(i, name, guid);
        if (rc != 0) continue;
        std::string id = guid[0] != '\0' ? std::string(guid) : std::to_string(i);
        out.push_back({name, id, i == 0, guid[0] == '\0'});
    }
    return out;
}

// The lists AudioDevices answered last, [1] capture.
std::mutex listed_mu;
std::vector<AudioDevice> listed[2];

}  // namespace

std::vector<AudioDevice> AudioDevices(scoped_refptr<AudioDeviceModule> adm, bool capture) {
#if defined(WEBRTC_ANDROID)
    return ListDevices(adm.get(), capture);
#endif
    if (adm == nullptr) return {};
    std::vector<AudioDevice> out =
        E()->worker->BlockingCall([&] { return ListDevices(adm.get(), capture); });
    std::lock_guard<std::mutex> guard(listed_mu);
    listed[capture ? 1 : 0] = out;
    return out;
}

bool AudioRunning(bool capture) {
    Engine* e = E();
    if (e->adm == nullptr) return false;
    return e->worker->BlockingCall(
        [&] { return !AudioWatchAway() && (capture ? e->adm->Recording() : e->adm->Playing()); });
}

namespace {

// The name to know a device by from now on where its id is only a place in
// a list. Not the default's: that is whichever is the default then.
std::string NameToKeep(const AudioDevice& d) { return d.by_place && !d.is_default ? d.name : ""; }

// The name device `id` had in the list the caller last got from
// AudioDevices, or "".
std::string ListedName(bool capture, const std::string& id) {
    std::lock_guard<std::mutex> guard(listed_mu);
    for (const AudioDevice& d : listed[capture ? 1 : 0]) {
        if (d.id == id) return NameToKeep(d);
    }
    return "";
}

}  // namespace

namespace {

// libwebrtc addresses devices by index; -1 when the device is not there.
//
// With a `name`, the device so named. Without, by `id`, and the id may be
// another backend's: the preferred device is one setting for the process
// (audio_output_device), and rtcma writes it as `<backend>:<device>`, so
// the part after the colon is matched too, and the name last. On Linux
// neither helps with rtcma's `pulse:<sink>`: libwebrtc's PulseAudio module
// gives no id at all and names a device by its description, so its ids here
// are places in the list (AudioDevice::by_place) and such a preference is
// deviceFallback.
int FindDevice(const std::vector<AudioDevice>& devices, const std::string& id, const std::string& name) {
    if (!name.empty()) {
        // In its old place if it is still there: two may have one name.
        int found = -1;
        for (size_t i = 0; i < devices.size(); i++) {
            if (devices[i].name == name && (found < 0 || devices[i].id == id)) found = static_cast<int>(i);
        }
        return found;
    }
    if (id.empty()) return -1;
    for (size_t i = 0; i < devices.size(); i++) {
        if (devices[i].id == id) return static_cast<int>(i);
    }
    size_t colon = id.find(':');
    if (colon != std::string::npos && colon + 1 < id.size()) {
        std::string bare = id.substr(colon + 1);
        for (size_t i = 0; i < devices.size(); i++) {
            if (devices[i].id == bare) return static_cast<int>(i);
        }
    }
    for (size_t i = 0; i < devices.size(); i++) {
        if (devices[i].name == id) return static_cast<int>(i);
    }
    return -1;
}

// Whether `id` can only be a place in a list, and not the default's.
bool OnlyAPlace(const std::string& id) {
    return id != "0" && !id.empty() && id.find_first_not_of("0123456789") == std::string::npos;
}

}  // namespace

int AudioDeviceIndex(scoped_refptr<AudioDeviceModule> adm, bool capture, const std::string& id,
                     const std::string& name) {
    return id.empty() ? -1 : FindDevice(ListDevices(adm.get(), capture), id, name);
}

namespace {

// Switching device needs the stream stopped and rebuilt around it. A device
// that will not open gives way to the default (index 0) so the stream comes
// back either way; false says the fallback happened.
bool UseDevice(bool capture, int index) {
    Engine* b = E();
    if (b->adm == nullptr || index < 0) return false;
    return b->worker->BlockingCall([&] {
        if (capture) {
            bool was = b->adm->Recording();
            if (was) b->adm->StopRecording();
            bool ok = b->adm->SetRecordingDevice(index) == 0 && b->adm->InitRecording() == 0;
            if (!ok) {
                b->adm->SetRecordingDevice(0);
                b->adm->InitRecording();
            }
            if (was) b->adm->StartRecording();
            return ok;
        }
        bool was = b->adm->Playing();
        if (was) b->adm->StopPlayout();
        bool ok = b->adm->SetPlayoutDevice(index) == 0 && b->adm->InitPlayout() == 0;
        if (!ok) {
            b->adm->SetPlayoutDevice(0);
            b->adm->InitPlayout();
        }
        if (was) b->adm->StartPlayout();
        return ok;
    });
}

// An unknown id, or one that will not open, keeps the default device. The
// device module is the process's, so this moves every call's audio.
void SelectDevice(uint64_t tag, bool capture, const std::string& id) {
    if (id.empty()) return;
    auto kind = capture ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK;
    // Looked up and used in one go on the worker: a sound server back in
    // between numbers its devices anew.
    std::string name = ListedName(capture, id);
    const char* why = E()->worker->BlockingCall([&]() -> const char* {
        int index = -1;
        if (!AudioWatchAway()) {
            std::vector<AudioDevice> devices = ListDevices(E()->adm.get(), capture);
            index = FindDevice(devices, id, name);
            // The caller may have an id from before this process, and no list.
            if (index >= 0) name = NameToKeep(devices[index]);
        }
        bool ok = index >= 0 && UseDevice(capture, index);
        // What a restart of the side opens again (audio_watch.cc), and what
        // a sound server that is away, or went just now, is asked for when
        // it is back; but not a mere place in a list nobody has seen, which
        // could be any device's then, another microphone's too.
        bool keep = ok || (AudioWatchAway() && (!name.empty() || !OnlyAPlace(id)));
        AudioWatchPin(capture, keep ? id : "", name);
        if (keep) return nullptr;
        return index < 0 ? "no such device in this backend" : "device could not be opened";
    });
    if (why != nullptr) EmitFallback(tag, kind, id, why);
}

// Called under g_ops only (AudioAttach, AudioSetVolume), so the policy needs
// no lock of its own. Process-wide like the device and its level: a new call
// at the level already written does not write it again.
MicGainPolicy mic_gain_policy;

// Mute and hold reach here as volume 0 and stop at the policy; see mic_gain.h
// for why the OS level is written only for a new positive level.
void SetMicrophoneGain(double volume) {
    Engine* b = E();
    if (b->adm == nullptr) return;
    std::optional<double> decided = mic_gain_policy.Decide(volume);
    if (!decided) return;
    const double gain = *decided;
    b->worker->BlockingCall([&] {
        bool available = false;
        if (b->adm->MicrophoneVolumeIsAvailable(&available) != 0 || !available) return;
        uint32_t min = 0, max = 0;
        if (b->adm->MinMicrophoneVolume(&min) != 0 || b->adm->MaxMicrophoneVolume(&max) != 0) {
            return;
        }
        b->adm->SetMicrophoneVolume(min + static_cast<uint32_t>((max - min) * gain));
    });
}

// Playback gain is the remote source's volume, kept for the peer's tracks
// to come.
void SetPlaybackGain(Peer* peer, double gain) { peer->SetRemoteAudioGain(gain); }

// Volume 0 disables the track, so nothing is sent; a track added later
// (AudioAddTrack) starts the same.
void MuteLocalAudio(Peer* peer, bool muted) {
    peer->capture_muted = muted;
    for (auto& [handle, track] : peer->local_tracks) {
        if (track->kind() == MediaStreamTrackInterface::kAudioKind) {
            track->set_enabled(!muted);
        }
    }
    AudioGate(peer);
}

MicGate mic_gate;
// The pcs with the microphone on. Under g_ops.
std::set<const Peer*> heard;

// The gate, between libwebrtc's capture processing and the send streams: the
// echo canceller goes on learning the room while muted. (A capture
// post-processing step would be no place for it: libwebrtc leaves that out
// while every stream is muted.)
class GateProcessor : public AudioFrameProcessor {
 public:
    void Process(std::unique_ptr<AudioFrame> frame) override {
        std::lock_guard<std::mutex> guard(mu_);
        if (sink_ == nullptr) return;
        if (!mic_gate.Passes(TimeMillis())) {
            mic_gate.Process(frame->mutable_data(), frame->num_channels(), frame->samples_per_channel());
        }
        sink_(std::move(frame));
    }
    void SetSink(OnAudioFrameCallback sink) override {
        std::lock_guard<std::mutex> guard(mu_);
        sink_ = std::move(sink);
    }

 private:
    std::mutex mu_;
    OnAudioFrameCallback sink_;
};

}  // namespace

void AudioGate(const Peer* peer, bool closing) {
    bool on = false;
    if (!closing && !peer->capture_muted) {
        for (const auto& [handle, track] : peer->local_tracks) {
            if (track->kind() == MediaStreamTrackInterface::kAudioKind) on = true;
        }
    }
    if (on) heard.insert(peer);
    else heard.erase(peer);
    mic_gate.Open(!heard.empty(), closing);
}

std::unique_ptr<AudioFrameProcessor> AudioGateProcessor() { return std::make_unique<GateProcessor>(); }

scoped_refptr<AudioDeviceModule> CreatePlatformAdm(const Environment& env,
                                                   const std::shared_ptr<SoundServer>& server) {
#if defined(WEBRTC_ANDROID)
    scoped_refptr<AudioDeviceModule> adm = CreateJavaAdm(env);
#else
    auto adm = CreateAudioDeviceModule(env, AudioDeviceModule::kPlatformDefaultAudio);
#endif
    SoundServerScope scope(server);
    if (adm != nullptr && adm->Init() == 0) return adm;
    if (server != nullptr && server->asked) server->gone = true;
    return nullptr;
}

// libwebrtc's dummy module stands in when no platform module opens, so a
// call still connects; it moves no audio (*no_device set), and AudioAttach
// says so.
scoped_refptr<AudioDeviceModule> CreateAdm(const Environment& env,
                                           const std::shared_ptr<SoundServer>& server, bool* no_device) {
    *no_device = false;
    const char* tone = getenv("TACKY_MEDIA_WEBRTC_TONE_AUDIO");
    if (getenv("TACKY_MEDIA_WEBRTC_DUMMY_AUDIO") != nullptr || tone != nullptr) {
        // A test rig's switches: the microphone is never opened. Nothing in
        // libtacky or an app sets either; said in the log, so one left in a
        // user's environment by hand is seen there.
        RTC_LOG(LS_WARNING) << "tacky-media: no microphone, "
                            << (tone != nullptr ? "a test tone" : "silence")
                            << " recorded (TACKY_MEDIA_WEBRTC_"
                            << (tone != nullptr ? "TONE" : "DUMMY") << "_AUDIO)";
        auto null = CreateNullAdm(tone != nullptr ? atoi(tone) : 0);
        null->Init();
        return null;
    }
    scoped_refptr<AudioDeviceModule> adm = CreatePlatformAdm(env, server);
    if (adm != nullptr) return adm;
    *no_device = true;
    adm = CreateAudioDeviceModule(env, AudioDeviceModule::kDummyAudio);
    if (adm != nullptr) adm->Init();
    return adm;
}

void AudioAttach(Peer* peer, const tacky_media_audio_options& o) {
    // A side no device serves is advisory (tacky_media.h, Devices): the call
    // goes on, and the stats say the side does not run.
    if (E()->no_audio_device) {
        for (auto kind : {TACKY_MEDIA_DEVICE_CAPTURE, TACKY_MEDIA_DEVICE_PLAYBACK}) {
            EmitError(peer->tag(), "attachAudio",
                      std::string("no ") + tacky_media_device_kind_name(kind) + " device opens",
                      false, kind);
        }
    }
    SelectDevice(peer->tag(), true, o.input ? o.input : "");
    SelectDevice(peer->tag(), false, o.output ? o.output : "");
    MuteLocalAudio(peer, o.input_volume <= 0.0f);
    SetMicrophoneGain(o.input_volume);
    SetPlaybackGain(peer, o.output_volume);
}

// "" is the default device (index 0): the caller moving back to it, where
// attach's "" keeps whatever another call chose for the process's module.
void AudioSetDevice(Peer* peer, bool capture, const std::string& id) {
    if (!id.empty()) {
        SelectDevice(peer->tag(), capture, id);
        return;
    }
    AudioWatchPin(capture, "", "");
    UseDevice(capture, 0);
}

void AudioSetVolume(Peer* peer, bool capture, float volume) {
    if (!(volume >= 0.0f && volume <= 1.0f)) {
        EmitError(peer->tag(), "setAudioVolume", "volume " + std::to_string(volume) +
                  " is not in 0..1", false,
                  capture ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK);
        return;
    }
    if (capture) {
        MuteLocalAudio(peer, volume <= 0.0f);
        SetMicrophoneGain(volume);
    } else {
        SetPlaybackGain(peer, volume);
    }
}

}  // namespace tackywebrtc
