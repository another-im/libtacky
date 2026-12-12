// The device module watched (audio_watch.h says why): the platform's module
// behind one that forwards every call to it, counts the audio callbacks it
// makes each way, and, on the engine's worker thread, starts a side again
// that stopped by itself. Desktop only: Android routes and restarts its own
// audio (android.cc), and libwebrtc's dummy module moves nothing to watch.
#include "audio_watch.h"
#include "backend.h"
#include "test_hooks.h"

#include <atomic>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>

#include "api/make_ref_counted.h"
#include "api/task_queue/task_queue_base.h"
#include "api/units/time_delta.h"
#include "rtc_base/logging.h"
#include "rtc_base/time_utils.h"

namespace tackywebrtc {
using namespace webrtc;

namespace {

// tacky_media_test_audio_watch: 0 the default stall, > 0 another, < 0 off.
std::atomic<int> g_test_stall_ms{0};

class WatchedAdm;
// The module watched now, for the pin and the test hooks; set and cleared
// on the worker thread, read under the lock from the caller's.
std::mutex g_current_mu;
WatchedAdm* g_current = nullptr;

// The callbacks to libwebrtc's transport, counted on their way.
class CountingTransport : public AudioTransport {
 public:
    std::atomic<AudioTransport*> target{nullptr};
    std::atomic<uint64_t> recorded{0}, played{0};

    int32_t RecordedDataIsAvailable(const void* samples, size_t n, size_t bytes, size_t channels,
                                    uint32_t rate, uint32_t delay, int32_t drift, uint32_t level,
                                    bool key, uint32_t& new_level) override {
        recorded.fetch_add(1, std::memory_order_relaxed);
        AudioTransport* t = target.load();
        if (t == nullptr) {
            new_level = level;
            return 0;
        }
        return t->RecordedDataIsAvailable(samples, n, bytes, channels, rate, delay, drift, level,
                                          key, new_level);
    }
    int32_t RecordedDataIsAvailable(const void* samples, size_t n, size_t bytes, size_t channels,
                                    uint32_t rate, uint32_t delay, int32_t drift, uint32_t level,
                                    bool key, uint32_t& new_level,
                                    std::optional<int64_t> capture_ns) override {
        recorded.fetch_add(1, std::memory_order_relaxed);
        AudioTransport* t = target.load();
        if (t == nullptr) {
            new_level = level;
            return 0;
        }
        return t->RecordedDataIsAvailable(samples, n, bytes, channels, rate, delay, drift, level,
                                          key, new_level, capture_ns);
    }
    int32_t NeedMorePlayData(size_t n, size_t bytes, size_t channels, uint32_t rate, void* samples,
                             size_t& out, int64_t* elapsed, int64_t* ntp) override {
        played.fetch_add(1, std::memory_order_relaxed);
        AudioTransport* t = target.load();
        if (t == nullptr) {
            memset(samples, 0, n * bytes);
            out = n;
            if (elapsed != nullptr) *elapsed = -1;
            if (ntp != nullptr) *ntp = -1;
            return 0;
        }
        return t->NeedMorePlayData(n, bytes, channels, rate, samples, out, elapsed, ntp);
    }
    void PullRenderData(int bits, int rate, size_t channels, size_t frames, void* data,
                        int64_t* elapsed, int64_t* ntp) override {
        AudioTransport* t = target.load();
        if (t != nullptr) t->PullRenderData(bits, rate, channels, frames, data, elapsed, ntp);
    }
};

class WatchedAdm : public AudioDeviceModule {
 public:
    WatchedAdm(scoped_refptr<AudioDeviceModule> inner, AudioLostFn on_lost)
        : inner_(std::move(inner)), on_lost_(std::move(on_lost)) {}

    // On the worker thread: the first look is a tick from now.
    void Start() {
        queue_ = TaskQueueBase::Current();
        {
            std::lock_guard<std::mutex> guard(g_current_mu);
            g_current = this;
        }
        Schedule();
    }

    // On the worker thread: no tick runs after this, and none says anything.
    void Stop() {
        stopped_ = true;
        std::lock_guard<std::mutex> guard(g_current_mu);
        if (g_current == this) g_current = nullptr;
    }

    void Pin(bool capture, const std::string& id) {
        std::lock_guard<std::mutex> guard(pin_mu_);
        (capture ? pin_rec_ : pin_play_) = id;
    }

    void TestState(bool capture, tacky_media_test_audio_side* out) const {
        int s = capture ? 1 : 0;
        out->beats = capture ? counter_.recorded.load() : counter_.played.load();
        out->wanted = want_[s].load() ? 1 : 0;
        out->running = (capture ? inner_->Recording() : inner_->Playing()) ? 1 : 0;
        out->restarts = restarts_[s].load();
        out->lost = losts_[s].load();
        out->polls = polls_[s].load();
    }

    // -- the module: forwarded, the transport counted and the sides'
    // starts and stops noted (what libwebrtc wants running)
    int32_t RegisterAudioCallback(AudioTransport* transport) override {
        if (transport != nullptr) counter_.target.store(transport);
        int32_t rc = inner_->RegisterAudioCallback(transport != nullptr ? &counter_ : nullptr);
        if (transport == nullptr) counter_.target.store(nullptr);
        return rc;
    }
    int32_t StartPlayout() override {
        want_[0] = true;
        return inner_->StartPlayout();
    }
    int32_t StopPlayout() override {
        want_[0] = false;
        return inner_->StopPlayout();
    }
    int32_t StartRecording() override {
        want_[1] = true;
        return inner_->StartRecording();
    }
    int32_t StopRecording() override {
        want_[1] = false;
        return inner_->StopRecording();
    }
    int32_t Terminate() override {
        want_[0] = want_[1] = false;
        return inner_->Terminate();
    }

    int32_t ActiveAudioLayer(AudioLayer* layer) const override { return inner_->ActiveAudioLayer(layer); }
    int32_t Init() override { return inner_->Init(); }
    bool Initialized() const override { return inner_->Initialized(); }
    int16_t PlayoutDevices() override { return inner_->PlayoutDevices(); }
    int16_t RecordingDevices() override { return inner_->RecordingDevices(); }
    int32_t PlayoutDeviceName(uint16_t i, char name[kAdmMaxDeviceNameSize],
                              char guid[kAdmMaxGuidSize]) override {
        return inner_->PlayoutDeviceName(i, name, guid);
    }
    int32_t RecordingDeviceName(uint16_t i, char name[kAdmMaxDeviceNameSize],
                                char guid[kAdmMaxGuidSize]) override {
        return inner_->RecordingDeviceName(i, name, guid);
    }
    int32_t SetPlayoutDevice(uint16_t i) override { return inner_->SetPlayoutDevice(i); }
    int32_t SetPlayoutDevice(WindowsDeviceType d) override { return inner_->SetPlayoutDevice(d); }
    int32_t SetRecordingDevice(uint16_t i) override { return inner_->SetRecordingDevice(i); }
    int32_t SetRecordingDevice(WindowsDeviceType d) override { return inner_->SetRecordingDevice(d); }
    int32_t PlayoutIsAvailable(bool* a) override { return inner_->PlayoutIsAvailable(a); }
    int32_t InitPlayout() override { return inner_->InitPlayout(); }
    bool PlayoutIsInitialized() const override { return inner_->PlayoutIsInitialized(); }
    int32_t RecordingIsAvailable(bool* a) override { return inner_->RecordingIsAvailable(a); }
    int32_t InitRecording() override { return inner_->InitRecording(); }
    bool RecordingIsInitialized() const override { return inner_->RecordingIsInitialized(); }
    bool Playing() const override { return inner_->Playing(); }
    bool Recording() const override { return inner_->Recording(); }
    int32_t InitSpeaker() override { return inner_->InitSpeaker(); }
    bool SpeakerIsInitialized() const override { return inner_->SpeakerIsInitialized(); }
    int32_t InitMicrophone() override { return inner_->InitMicrophone(); }
    bool MicrophoneIsInitialized() const override { return inner_->MicrophoneIsInitialized(); }
    int32_t SpeakerVolumeIsAvailable(bool* a) override { return inner_->SpeakerVolumeIsAvailable(a); }
    int32_t SetSpeakerVolume(uint32_t v) override { return inner_->SetSpeakerVolume(v); }
    int32_t SpeakerVolume(uint32_t* v) const override { return inner_->SpeakerVolume(v); }
    int32_t MaxSpeakerVolume(uint32_t* v) const override { return inner_->MaxSpeakerVolume(v); }
    int32_t MinSpeakerVolume(uint32_t* v) const override { return inner_->MinSpeakerVolume(v); }
    int32_t MicrophoneVolumeIsAvailable(bool* a) override { return inner_->MicrophoneVolumeIsAvailable(a); }
    int32_t SetMicrophoneVolume(uint32_t v) override { return inner_->SetMicrophoneVolume(v); }
    int32_t MicrophoneVolume(uint32_t* v) const override { return inner_->MicrophoneVolume(v); }
    int32_t MaxMicrophoneVolume(uint32_t* v) const override { return inner_->MaxMicrophoneVolume(v); }
    int32_t MinMicrophoneVolume(uint32_t* v) const override { return inner_->MinMicrophoneVolume(v); }
    int32_t SpeakerMuteIsAvailable(bool* a) override { return inner_->SpeakerMuteIsAvailable(a); }
    int32_t SetSpeakerMute(bool e) override { return inner_->SetSpeakerMute(e); }
    int32_t SpeakerMute(bool* e) const override { return inner_->SpeakerMute(e); }
    int32_t MicrophoneMuteIsAvailable(bool* a) override { return inner_->MicrophoneMuteIsAvailable(a); }
    int32_t SetMicrophoneMute(bool e) override { return inner_->SetMicrophoneMute(e); }
    int32_t MicrophoneMute(bool* e) const override { return inner_->MicrophoneMute(e); }
    int32_t StereoPlayoutIsAvailable(bool* a) const override { return inner_->StereoPlayoutIsAvailable(a); }
    int32_t SetStereoPlayout(bool e) override { return inner_->SetStereoPlayout(e); }
    int32_t StereoPlayout(bool* e) const override { return inner_->StereoPlayout(e); }
    int32_t StereoRecordingIsAvailable(bool* a) const override { return inner_->StereoRecordingIsAvailable(a); }
    int32_t SetStereoRecording(bool e) override { return inner_->SetStereoRecording(e); }
    int32_t StereoRecording(bool* e) const override { return inner_->StereoRecording(e); }
    int32_t PlayoutDelay(uint16_t* ms) const override { return inner_->PlayoutDelay(ms); }
    bool BuiltInAECIsAvailable() const override { return inner_->BuiltInAECIsAvailable(); }
    bool BuiltInAGCIsAvailable() const override { return inner_->BuiltInAGCIsAvailable(); }
    bool BuiltInNSIsAvailable() const override { return inner_->BuiltInNSIsAvailable(); }
    int32_t EnableBuiltInAEC(bool e) override { return inner_->EnableBuiltInAEC(e); }
    int32_t EnableBuiltInAGC(bool e) override { return inner_->EnableBuiltInAGC(e); }
    int32_t EnableBuiltInNS(bool e) override { return inner_->EnableBuiltInNS(e); }
    int32_t GetPlayoutUnderrunCount() const override { return inner_->GetPlayoutUnderrunCount(); }
    std::optional<Stats> GetStats() const override { return inner_->GetStats(); }

 private:
    void Schedule() {
        scoped_refptr<WatchedAdm> self(this);
        queue_->PostDelayedTask([self] { self->Tick(); }, TimeDelta::Millis(AudioWatch::kTickMs));
    }

    void Tick() {
        if (stopped_) return;
        int stall = g_test_stall_ms.load();
        if (stall >= 0) {
            for (int s = 0; s < 2; s++) Look(s == 1, stall);
        }
        Schedule();
    }

    void Look(bool capture, int stall) {
        int s = capture ? 1 : 0;
        AudioWatch& w = watch_[s];
        w.set_stall_ms(stall > 0 ? stall : AudioWatch::kStallMs);
        uint64_t beats = capture ? counter_.recorded.load() : counter_.played.load();
        // A side libwebrtc has not started is not asked about: the module
        // is left alone (and its log quiet) until a call starts it.
        bool wanted = want_[s].load();
        bool running = false;
        if (wanted) {
            polls_[s]++;
            running = capture ? inner_->Recording() : inner_->Playing();
        }
        AudioWatch::Verdict v = w.Tick(TimeMillis(), wanted, running, beats);
        const char* what = capture ? "recording" : "playout";
        if (v.back) RTC_LOG(LS_WARNING) << "tacky-media: audio " << what << " is back";
        if (!v.restart) return;
        std::string id = Pinned(capture);
        bool ok = Restart(capture, id);
        restarts_[s]++;
        w.Restarted(TimeMillis());
        int attempt = w.attempts();
        // Every restart of a loss's first few said, then one in ten.
        if (attempt <= 3 || attempt % 10 == 0) {
            RTC_LOG(LS_WARNING) << "tacky-media: audio " << what << " stopped by itself ("
                                << (running ? "no audio from the device" : "the device stopped")
                                << "), restart " << attempt << (ok ? " made" : " failed");
        }
        if (v.lost) {
            losts_[s]++;
            if (on_lost_) {
                on_lost_(capture, id,
                         std::string("the ") + (capture ? "capture" : "playback") + " device " +
                             (id.empty() ? "(default)" : id) + " stopped" +
                             (running ? " delivering audio" : "") + "; reopening it");
            }
        }
    }

    std::string Pinned(bool capture) {
        std::lock_guard<std::mutex> guard(pin_mu_);
        return capture ? pin_rec_ : pin_play_;
    }

    // The side stopped, its device chosen again (the one the caller picked,
    // else the system's default as it is now: a resume may have changed it),
    // initialised and started. On the worker thread, beside libwebrtc's own
    // calls to the module.
    bool Restart(bool capture, const std::string& id) {
        if (capture) {
            inner_->StopRecording();
            Choose(true, id);
            return inner_->InitRecording() == 0 && inner_->StartRecording() == 0;
        }
        inner_->StopPlayout();
        Choose(false, id);
        return inner_->InitPlayout() == 0 && inner_->StartPlayout() == 0;
    }

    void Choose(bool capture, const std::string& id) {
        int index = id.empty() ? -1 : AudioDeviceIndex(inner_, capture, id);
        if (index >= 0) {
            if (capture) inner_->SetRecordingDevice(static_cast<uint16_t>(index));
            else inner_->SetPlayoutDevice(static_cast<uint16_t>(index));
            return;
        }
#if defined(WEBRTC_WIN)
        // What libwebrtc's own start chose (adm_helpers): the endpoint
        // Windows has for communications, resolved again at the init.
        if (capture) inner_->SetRecordingDevice(AudioDeviceModule::kDefaultCommunicationDevice);
        else inner_->SetPlayoutDevice(AudioDeviceModule::kDefaultCommunicationDevice);
#else
        if (capture) inner_->SetRecordingDevice(0);
        else inner_->SetPlayoutDevice(0);
#endif
    }

    scoped_refptr<AudioDeviceModule> inner_;
    AudioLostFn on_lost_;
    TaskQueueBase* queue_ = nullptr;
    std::atomic<bool> stopped_{false};
    mutable CountingTransport counter_;
    std::atomic<bool> want_[2] = {false, false};  // [0] playout, [1] recording
    AudioWatch watch_[2];
    std::atomic<int> restarts_[2] = {0, 0}, losts_[2] = {0, 0}, polls_[2] = {0, 0};
    std::mutex pin_mu_;
    std::string pin_play_, pin_rec_;
};

}  // namespace

scoped_refptr<AudioDeviceModule> WatchAdm(scoped_refptr<AudioDeviceModule> inner, AudioLostFn on_lost) {
    auto watched = make_ref_counted<WatchedAdm>(std::move(inner), std::move(on_lost));
    watched->Start();
    return watched;
}

void AudioWatchStop() {
    WatchedAdm* w;
    {
        std::lock_guard<std::mutex> guard(g_current_mu);
        w = g_current;
    }
    if (w != nullptr) w->Stop();
}

void AudioWatchPin(bool capture, const std::string& id) {
    std::lock_guard<std::mutex> guard(g_current_mu);
    if (g_current != nullptr) g_current->Pin(capture, id);
}

}  // namespace tackywebrtc

void tacky_media_test_audio_watch(int stall_ms) { tackywebrtc::g_test_stall_ms.store(stall_ms); }

int tacky_media_test_audio(int capture, tacky_media_test_audio_side* out) {
    if (out == nullptr) return TACKY_MEDIA_E_INVALID;
    std::lock_guard<std::mutex> guard(tackywebrtc::g_current_mu);
    if (tackywebrtc::g_current == nullptr) return TACKY_MEDIA_E_FAILURE;
    tackywebrtc::g_current->TestState(capture != 0, out);
    return TACKY_MEDIA_OK;
}
