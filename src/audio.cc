// Audio devices and gain. The device module is process-global.
#include "backend.h"
#include "mic_gain.h"

#include <string>
#include <vector>

#include "api/audio/create_audio_device_module.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

struct Device {
    std::string name;
    std::string id;
    bool is_default;
};

std::vector<Device> List(bool capture) {
    std::vector<Device> out;
    Backend* b = B();
    if (b->adm == nullptr) return out;
#if defined(WEBRTC_ANDROID)
    // Android routes audio itself; its device module has no device names.
    out.push_back({"Default", "default", true});
    return out;
#endif
    b->worker->BlockingCall([&] {
        int16_t count = capture ? b->adm->RecordingDevices() : b->adm->PlayoutDevices();
        for (int16_t i = 0; i < count; i++) {
            char name[kAdmMaxDeviceNameSize] = {0};
            char guid[kAdmMaxGuidSize] = {0};
            int32_t rc = capture ? b->adm->RecordingDeviceName(i, name, guid)
                                 : b->adm->PlayoutDeviceName(i, name, guid);
            if (rc != 0) continue;
            std::string id = guid[0] != '\0' ? std::string(guid) : std::to_string(i);
            out.push_back({name, id, i == 0});
        }
    });
    return out;
}

// libwebrtc addresses devices by index; -1 when the id is unknown.
//
// The id may be another backend's. The preferred device is one setting for
// the process (audio_output_device), and the rtc backend's rtcma writes it as
// `<backend>:<name>` -- `pulse:alsa_output.pci-0000_00_1f.3.analog-stereo`
// -- where this module's guid is the bare PulseAudio sink or source name. A
// user who picked a speaker on the one backend keeps it on the other, so the
// part after the colon is matched too, and the human-readable name last: the
// alternative was "output device unavailable, using default" on every call
// after switching backends, for a device that is right there.
int IndexOf(bool capture, const std::string& id) {
    if (id.empty()) return -1;
    std::vector<Device> devices = List(capture);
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

// Switching device needs the stream stopped and rebuilt around it. A device
// that will not open gives way to the default (index 0) so the stream comes
// back either way; false says the fallback happened.
bool UseDevice(bool capture, int index) {
    Backend* b = B();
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

// An unknown id, or one that will not open, keeps the default device.
void SelectDevice(const std::string& handle, bool capture, const std::string& id) {
    if (id.empty()) return;
    const char* kind = capture ? "capture" : "playback";
    int index = IndexOf(capture, id);
    if (index < 0) {
        Emit(handle, "deviceFallback",
             {{"kind", kind}, {"id", id}, {"reason", "no such device in this backend"}});
        return;
    }
    if (!UseDevice(capture, index)) {
        Emit(handle, "deviceFallback",
             {{"kind", kind}, {"id", id}, {"reason", "device could not be opened"}});
    }
}

// Called from the Tcl thread only (AudioAttach, AudioSetVolume), so the
// policy needs no lock. Process-wide like the device and its level: a new call
// at the level already written does not write it again.
MicGainPolicy mic_gain_policy;

// Mute and hold reach here as volume 0 and stop at the policy; see mic_gain.h
// for why the OS level is written only for a new positive level.
void SetMicrophoneGain(double volume) {
    Backend* b = B();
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

// Playback gain is the remote source's volume.
void SetPlaybackGain(Peer* peer, double gain) {
    for (const auto& track : peer->RemoteTracks()) {
        if (track->kind() != MediaStreamTrackInterface::kAudioKind) continue;
        auto* audio = static_cast<AudioTrackInterface*>(track.get());
        if (audio->GetSource() != nullptr) audio->GetSource()->SetVolume(gain);
    }
}

// Volume 0 disables the track, so nothing is sent.
void MuteLocalAudio(Peer* peer, bool muted) {
    for (auto& [handle, track] : peer->local_tracks) {
        if (track->kind() == MediaStreamTrackInterface::kAudioKind) {
            track->set_enabled(!muted);
        }
    }
}

Tcl_Obj* DeviceList(const std::vector<Device>& devices) {
    Tcl_Obj* list = Tcl_NewListObj(0, nullptr);
    for (const Device& d : devices) {
        Tcl_Obj* item = Tcl_NewDictObj();
        Tcl_DictObjPut(nullptr, item, Tcl_NewStringObj("name", -1),
                       Tcl_NewStringObj(d.name.c_str(), -1));
        Tcl_DictObjPut(nullptr, item, Tcl_NewStringObj("id", -1),
                       Tcl_NewStringObj(d.id.c_str(), -1));
        Tcl_DictObjPut(nullptr, item, Tcl_NewStringObj("default", -1),
                       Tcl_NewBooleanObj(d.is_default));
        Tcl_ListObjAppendElement(nullptr, list, item);
    }
    return list;
}

}  // namespace

// The dummy module stands in when no audio backend opens.
scoped_refptr<AudioDeviceModule> CreateAdm(const Environment& env) {
    if (getenv("TACKY_WEBRTC_DUMMY_AUDIO") != nullptr) {
        auto dummy = CreateAudioDeviceModule(env, AudioDeviceModule::kDummyAudio);
        if (dummy != nullptr) dummy->Init();
        return dummy;
    }
#if defined(WEBRTC_ANDROID)
    scoped_refptr<AudioDeviceModule> adm = CreateJavaAdm(env);
#else
    auto adm = CreateAudioDeviceModule(env, AudioDeviceModule::kPlatformDefaultAudio);
#endif
    if (adm == nullptr || adm->Init() != 0) {
        adm = CreateAudioDeviceModule(env, AudioDeviceModule::kDummyAudio);
        if (adm != nullptr) adm->Init();
    }
    return adm;
}

void AudioAttach(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    SelectDevice(handle, true, Opt(objc, objv, 4, "-input"));
    SelectDevice(handle, false, Opt(objc, objv, 4, "-output"));
    double in = OptDouble(objc, objv, 4, "-input-volume", 1.0);
    double out = OptDouble(objc, objv, 4, "-output-volume", 1.0);
    MuteLocalAudio(peer, in <= 0.0);
    SetMicrophoneGain(in);
    SetPlaybackGain(peer, out);
}

void AudioSetDevice(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    if (Find(handle) == nullptr) return;
    SelectDevice(handle, Opt(objc, objv, 3, "-kind") == "capture", Opt(objc, objv, 3, "-id"));
}

void AudioSetVolume(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    double volume = OptDouble(objc, objv, 3, "-volume", 1.0);
    if (Opt(objc, objv, 3, "-kind") == "capture") {
        MuteLocalAudio(peer, volume <= 0.0);
        SetMicrophoneGain(volume);
    } else {
        SetPlaybackGain(peer, volume);
    }
}

// The devices are listed on the worker thread, which owns the device module,
// and answered on the Tcl thread when they are in: PulseAudio's round trips
// took seconds on some systems, and the Tcl thread -- every request of every
// account -- waited for them (the user, 2026-10-05: the first chat after a
// cold start "hangs on a/v devices enumerate"). Elsewhere, as before.
void AudioEnumerate(int objc, Tcl_Obj* const objv[]) {
    std::string command = Opt(objc, objv, 2, "-command");
#if defined(WEBRTC_LINUX)
    Backend* b = B();
    if (b->adm != nullptr && b->worker != nullptr) {
        b->worker->PostTask([command] {
            std::vector<Device> capture = List(true);
            std::vector<Device> playback = List(false);
            OnTclThread([command, capture, playback] {
                Tcl_Obj* answer = Tcl_NewDictObj();
                Tcl_DictObjPut(nullptr, answer, Tcl_NewStringObj("capture", -1), DeviceList(capture));
                Tcl_DictObjPut(nullptr, answer, Tcl_NewStringObj("playback", -1), DeviceList(playback));
                CallWithResult(command, answer);
            });
        });
        return;
    }
#endif
    Tcl_Obj* answer = Tcl_NewDictObj();
    Tcl_DictObjPut(nullptr, answer, Tcl_NewStringObj("capture", -1), DeviceList(List(true)));
    Tcl_DictObjPut(nullptr, answer, Tcl_NewStringObj("playback", -1), DeviceList(List(false)));
    CallWithResult(command, answer);
}


}  // namespace tackywebrtc
