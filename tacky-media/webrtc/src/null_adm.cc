// The audio device module TACKY_MEDIA_WEBRTC_DUMMY_AUDIO puts in place of the
// platform's: no device, but a clock. libwebrtc's own kDummyAudio never
// calls its AudioTransport and says it neither records nor plays, so a call
// over it moves no audio at all; this one, like rtc-ma's null backend, hands
// libwebrtc 10 ms of silence and takes 10 ms of playout every 10 ms while
// started, so the RTP flows and Recording()/Playing() are the truth. One
// device each way, "null". The prebuilt has TestAudioDeviceModule's header
// but not its code, hence this. With TACKY_MEDIA_WEBRTC_TONE_AUDIO=HZ (a
// test rig's, since 1.3.0-rc7) what it records is a sine of HZ at a quarter
// of full scale instead of silence: a native sender whose sound a receiver
// can tell from nothing (an encrypted call's frames decoded, not concealed).
#include "backend.h"
#include "test_hooks.h"

#include <atomic>
#include <cmath>
#include <chrono>
#include <cstring>
#include <mutex>
#include <thread>

#include "api/make_ref_counted.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

// tacky_media_test_audio_fault, per side ([0] playout, [1] recording): the
// callbacks stopped while the side still says it runs, and inits to refuse.
std::atomic<bool> g_dead[2] = {false, false};
std::atomic<int> g_refuse_inits[2] = {0, 0};

// An init of side `s`: refused while refusals are left, else the side's
// device back.
int32_t FaultInit(int s) {
    int left = g_refuse_inits[s].load();
    while (left > 0) {
        if (g_refuse_inits[s].compare_exchange_weak(left, left - 1)) return -1;
    }
    g_dead[s] = false;
    return 0;
}

class NullAdm : public AudioDeviceModule {
 public:
    explicit NullAdm(int tone_hz) : tone_hz_(tone_hz) {}
    ~NullAdm() override { Terminate(); }

    int32_t RegisterAudioCallback(AudioTransport* transport) override {
        std::lock_guard<std::mutex> guard(mu_);
        transport_ = transport;
        return 0;
    }

    int32_t Init() override {
        if (!clock_.joinable()) {
            stop_ = false;
            clock_ = std::thread([this] { Run(); });
        }
        return 0;
    }
    int32_t Terminate() override {
        recording_ = playing_ = false;
        if (clock_.joinable()) {
            stop_ = true;
            clock_.join();
        }
        return 0;
    }
    bool Initialized() const override { return clock_.joinable(); }

    int32_t StartPlayout() override { playing_ = true; return 0; }
    int32_t StopPlayout() override { playing_ = false; return 0; }
    bool Playing() const override { return playing_; }
    int32_t StartRecording() override { recording_ = true; return 0; }
    int32_t StopRecording() override { recording_ = false; return 0; }
    bool Recording() const override { return recording_; }

    int16_t PlayoutDevices() override { return 1; }
    int16_t RecordingDevices() override { return 1; }
    int32_t PlayoutDeviceName(uint16_t, char name[kAdmMaxDeviceNameSize],
                              char guid[kAdmMaxGuidSize]) override { return Name(name, guid); }
    int32_t RecordingDeviceName(uint16_t, char name[kAdmMaxDeviceNameSize],
                                char guid[kAdmMaxGuidSize]) override { return Name(name, guid); }

    // What libwebrtc asks along the way, answered as a device that has
    // nothing to set.
    int32_t ActiveAudioLayer(AudioLayer* layer) const override { *layer = kDummyAudio; return 0; }
    int32_t SetPlayoutDevice(uint16_t) override { return 0; }
    int32_t SetPlayoutDevice(WindowsDeviceType) override { return 0; }
    int32_t SetRecordingDevice(uint16_t) override { return 0; }
    int32_t SetRecordingDevice(WindowsDeviceType) override { return 0; }
    int32_t PlayoutIsAvailable(bool* available) override { *available = true; return 0; }
    int32_t InitPlayout() override { return FaultInit(0); }
    bool PlayoutIsInitialized() const override { return true; }
    int32_t RecordingIsAvailable(bool* available) override { *available = true; return 0; }
    int32_t InitRecording() override { return FaultInit(1); }
    bool RecordingIsInitialized() const override { return true; }
    int32_t InitSpeaker() override { return 0; }
    bool SpeakerIsInitialized() const override { return true; }
    int32_t InitMicrophone() override { return 0; }
    bool MicrophoneIsInitialized() const override { return true; }
    int32_t SpeakerVolumeIsAvailable(bool* available) override { *available = false; return 0; }
    int32_t SetSpeakerVolume(uint32_t) override { return -1; }
    int32_t SpeakerVolume(uint32_t*) const override { return -1; }
    int32_t MaxSpeakerVolume(uint32_t*) const override { return -1; }
    int32_t MinSpeakerVolume(uint32_t*) const override { return -1; }
    int32_t MicrophoneVolumeIsAvailable(bool* available) override { *available = false; return 0; }
    int32_t SetMicrophoneVolume(uint32_t) override { return -1; }
    int32_t MicrophoneVolume(uint32_t*) const override { return -1; }
    int32_t MaxMicrophoneVolume(uint32_t*) const override { return -1; }
    int32_t MinMicrophoneVolume(uint32_t*) const override { return -1; }
    int32_t SpeakerMuteIsAvailable(bool* available) override { *available = false; return 0; }
    int32_t SetSpeakerMute(bool) override { return -1; }
    int32_t SpeakerMute(bool*) const override { return -1; }
    int32_t MicrophoneMuteIsAvailable(bool* available) override { *available = false; return 0; }
    int32_t SetMicrophoneMute(bool) override { return -1; }
    int32_t MicrophoneMute(bool*) const override { return -1; }
    int32_t StereoPlayoutIsAvailable(bool* available) const override { *available = false; return 0; }
    int32_t SetStereoPlayout(bool enable) override { return enable ? -1 : 0; }
    int32_t StereoPlayout(bool* enabled) const override { *enabled = false; return 0; }
    int32_t StereoRecordingIsAvailable(bool* available) const override { *available = false; return 0; }
    int32_t SetStereoRecording(bool enable) override { return enable ? -1 : 0; }
    int32_t StereoRecording(bool* enabled) const override { *enabled = false; return 0; }
    int32_t PlayoutDelay(uint16_t* ms) const override { *ms = 0; return 0; }
    bool BuiltInAECIsAvailable() const override { return false; }
    bool BuiltInAGCIsAvailable() const override { return false; }
    bool BuiltInNSIsAvailable() const override { return false; }
    int32_t EnableBuiltInAEC(bool) override { return -1; }
    int32_t EnableBuiltInAGC(bool) override { return -1; }
    int32_t EnableBuiltInNS(bool) override { return -1; }

 private:
    static constexpr uint32_t kRate = 48000;
    // M_PI is POSIX, not C++: MinGW's <cmath> has none without _USE_MATH_DEFINES.
    static constexpr double kPi = 3.14159265358979323846;
    static constexpr size_t kFrame = kRate / 100;  // 10 ms, mono, 16 bit

    static int32_t Name(char* name, char* guid) {
        strcpy(name, "null");
        strcpy(guid, "null");
        return 0;
    }

    // On a fixed schedule rather than sleeping 10 ms after each frame, so the
    // clock does not drift by the time the callbacks take.
    void Run() {
        int16_t silence[kFrame] = {};
        int16_t played[kFrame];
        auto next = std::chrono::steady_clock::now();
        while (!stop_) {
            next += std::chrono::milliseconds(10);
            std::this_thread::sleep_until(next);
            std::lock_guard<std::mutex> guard(mu_);
            if (transport_ == nullptr) continue;
            if (recording_ && !g_dead[1]) {
                uint32_t level = 0;
                if (tone_hz_ > 0) {
                    for (size_t i = 0; i < kFrame; i++, phase_++) {
                        silence[i] = static_cast<int16_t>(
                            8192.0 * std::sin(2.0 * kPi * tone_hz_ * static_cast<double>(phase_) / kRate));
                    }
                    phase_ %= kRate;
                }
                transport_->RecordedDataIsAvailable(silence, kFrame, 2, 1, kRate, 0, 0, 0, false,
                                                    level);
            }
            if (playing_ && !g_dead[0]) {
                size_t got = 0;
                int64_t elapsed = 0, ntp = 0;
                transport_->NeedMorePlayData(kFrame, 2, 1, kRate, played, got, &elapsed, &ntp);
            }
        }
    }

    const int tone_hz_;
    uint64_t phase_ = 0;
    std::mutex mu_;  // transport_ against the clock thread
    AudioTransport* transport_ = nullptr;
    std::atomic<bool> recording_{false}, playing_{false}, stop_{false};
    std::thread clock_;
};

}  // namespace

scoped_refptr<AudioDeviceModule> CreateNullAdm(int tone_hz) { return make_ref_counted<NullAdm>(tone_hz); }

}  // namespace tackywebrtc

void tacky_media_test_audio_fault(int capture, int dead, int refuse_inits) {
    int s = capture ? 1 : 0;
    tackywebrtc::g_refuse_inits[s] = refuse_inits > 0 ? refuse_inits : 0;
    tackywebrtc::g_dead[s] = dead != 0;
}
