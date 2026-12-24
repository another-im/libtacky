// The device module watched (audio_watch.h says why): the platform's module
// behind one that forwards every call to it, counts the audio callbacks it
// makes each way, and, on the engine's worker thread, starts a side again
// that stopped by itself. Desktop only: Android routes and restarts its own
// audio (android.cc), and libwebrtc's dummy module moves nothing to watch.
//
// A sound server that restarts (Linux) takes the module's one connection to
// it, and every stream, with it, and restarting a side of that module brings
// nothing back. The module is replaced then: a thread of its own waits for a
// server that answers, makes a new module connected to it, and hands that to
// the worker thread, which puts it in the old one's place: the devices
// picked, the microphone's level, and the sides libwebrtc has running. To
// libwebrtc it is one module throughout. Until then nothing of ours waits
// for a server: a side started or stopped meanwhile is only noted.
#include "audio_watch.h"
#include "backend.h"
#include "test_hooks.h"

#include <atomic>
#include <cstring>
#include <algorithm>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <utility>

#include "api/environment/environment.h"
#include "api/make_ref_counted.h"
#include "api/task_queue/task_queue_base.h"
#include "api/units/time_delta.h"
#include "rtc_base/event.h"
#include "rtc_base/logging.h"
#include "rtc_base/platform_thread.h"
#include "rtc_base/time_utils.h"

namespace tackywebrtc {
using namespace webrtc;

namespace {

// tacky_media_test_audio_watch: 0 the default stall, > 0 another, < 0 off.
std::atomic<int> g_test_stall_ms{0};

// Asking for the sound server again: at once, then 500 ms doubling to this.
constexpr int64_t kMaxAskMs = 3000;
// A server that went again this soon after it came back is not asked at once.
constexpr int64_t kSteadyMs = 10000;
// How long a server that is back may take to list its devices, the ones
// picked among them: it answers before its sound cards are there, PipeWire a
// second or so.
constexpr int kDeviceWaitMs = 3000;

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
    WatchedAdm(scoped_refptr<AudioDeviceModule> inner, const Environment& env,
               std::shared_ptr<SoundServer> server, AudioTellFn tell)
        : inner_(std::move(inner)), server_(std::move(server)), env_(env), tell_(std::move(tell)),
          never_served_(server_->gone) {}
    ~WatchedAdm() override { Quit(); }

    // On the worker thread: the first look is a tick from now.
    void Start() {
        queue_ = TaskQueueBase::Current();
        {
            std::lock_guard<std::mutex> guard(g_current_mu);
            g_current = this;
        }
        Schedule();
    }

    // On the worker thread: no tick runs after this, and none says anything,
    // and no server is waited for.
    void Stop() {
        stopped_ = true;
        Quit();
        wait_.Finalize();
        std::lock_guard<std::mutex> guard(g_current_mu);
        if (g_current == this) g_current = nullptr;
    }

    // The device the caller picked: its id, "" the default, and its name
    // where the id would be another device's on the next sound server.
    struct Picked {
        std::string id, name;
    };
    void Pin(bool capture, Picked picked) {
        std::lock_guard<std::mutex> guard(pin_mu_);
        pin_[capture ? 1 : 0] = std::move(picked);
    }

    // The module's sound server is gone, and no new module here yet. On the
    // worker thread, as every call to the module.
    bool Away() const { return server_->gone; }

    void TestState(bool capture, tacky_media_test_audio_side* out) const {
        std::lock_guard<std::mutex> guard(inner_mu_);
        int s = capture ? 1 : 0;
        out->beats = capture ? counter_.recorded.load() : counter_.played.load();
        out->wanted = want_[s].load() ? 1 : 0;
        out->running = !Away() && (capture ? inner_->Recording() : inner_->Playing()) ? 1 : 0;
        out->restarts = restarts_[s].load();
        out->lost = losts_[s].load();
        out->polls = polls_[s].load();
    }

    // -- the module: forwarded, the transport counted and the sides'
    // starts and stops noted (what libwebrtc wants running)
    int32_t RegisterAudioCallback(AudioTransport* transport) override {
        if (transport != nullptr) counter_.target.store(transport);
        registered_ = transport != nullptr;
        int32_t rc = inner_->RegisterAudioCallback(registered_ ? &counter_ : nullptr);
        if (transport == nullptr) counter_.target.store(nullptr);
        return rc;
    }
    // Without its sound server an init and a start succeed and are made on
    // the next module: libwebrtc starts no side whose init failed, and does
    // not ask a second time.
    int32_t InitPlayout() override { return Inited(0, Away() ? 0 : inner_->InitPlayout()); }
    int32_t InitRecording() override { return Inited(1, Away() ? 0 : inner_->InitRecording()); }
    int32_t StartPlayout() override {
        want_[0] = true;
        return Away() ? 0 : inner_->StartPlayout();
    }
    int32_t StopPlayout() override {
        want_[0] = init_[0] = false;
        int32_t rc = inner_->StopPlayout();
        return Away() ? 0 : rc;
    }
    int32_t StartRecording() override {
        want_[1] = true;
        return Away() ? 0 : inner_->StartRecording();
    }
    int32_t StopRecording() override {
        want_[1] = init_[1] = false;
        int32_t rc = inner_->StopRecording();
        return Away() ? 0 : rc;
    }
    bool PlayoutIsInitialized() const override { return Away() ? init_[0] : inner_->PlayoutIsInitialized(); }
    bool RecordingIsInitialized() const override {
        return Away() ? init_[1] : inner_->RecordingIsInitialized();
    }
    bool Playing() const override { return Away() ? want_[0].load() : inner_->Playing(); }
    bool Recording() const override { return Away() ? want_[1].load() : inner_->Recording(); }
    int32_t Terminate() override {
        want_[0] = want_[1] = init_[0] = init_[1] = false;
        return inner_->Terminate();
    }

    // The microphone's level: the last one set is kept, and set on the next
    // module when the sound server is not there to take it.
    int32_t MicrophoneVolumeIsAvailable(bool* a) override {
        if (!Away()) return inner_->MicrophoneVolumeIsAvailable(a);
        *a = true;
        return 0;
    }
    int32_t MinMicrophoneVolume(uint32_t* v) const override {
        if (!Away()) return inner_->MinMicrophoneVolume(v);
        *v = 0;
        return 0;
    }
    int32_t MaxMicrophoneVolume(uint32_t* v) const override {
        if (!Away()) return inner_->MaxMicrophoneVolume(v);
        *v = kFullLevel;
        return 0;
    }
    int32_t SetMicrophoneVolume(uint32_t v) override {
        level_ = v;
        int32_t rc = Away() ? 0 : inner_->SetMicrophoneVolume(v);
        level_due_ = Away();
        return level_due_ ? 0 : rc;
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
    int32_t RecordingIsAvailable(bool* a) override { return inner_->RecordingIsAvailable(a); }
    int32_t InitSpeaker() override { return inner_->InitSpeaker(); }
    bool SpeakerIsInitialized() const override { return inner_->SpeakerIsInitialized(); }
    int32_t InitMicrophone() override { return inner_->InitMicrophone(); }
    bool MicrophoneIsInitialized() const override { return inner_->MicrophoneIsInitialized(); }
    int32_t SpeakerVolumeIsAvailable(bool* a) override { return inner_->SpeakerVolumeIsAvailable(a); }
    int32_t SetSpeakerVolume(uint32_t v) override { return inner_->SetSpeakerVolume(v); }
    int32_t SpeakerVolume(uint32_t* v) const override { return inner_->SpeakerVolume(v); }
    int32_t MaxSpeakerVolume(uint32_t* v) const override { return inner_->MaxSpeakerVolume(v); }
    int32_t MinSpeakerVolume(uint32_t* v) const override { return inner_->MinSpeakerVolume(v); }
    int32_t MicrophoneVolume(uint32_t* v) const override { return inner_->MicrophoneVolume(v); }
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
    // PA_VOLUME_NORM, the most libwebrtc's module sets.
    static constexpr uint32_t kFullLevel = 0x10000;

    // The answer to libwebrtc's init of a side: one the sound server's end
    // broke is made again on the next module.
    int32_t Inited(int s, int32_t rc) {
        if (rc != 0 && Away()) rc = 0;
        init_[s] = rc == 0;
        return rc;
    }

    void Schedule() {
        scoped_refptr<WatchedAdm> self(this);
        queue_->PostDelayedTask([self] { self->Tick(); }, TimeDelta::Millis(AudioWatch::kTickMs));
    }

    void Tick() {
        if (stopped_) return;
        int stall = g_test_stall_ms.load();
        if (stall >= 0) {
            if (Away() && !waiting_) Await();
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
            running = capture ? Recording() : Playing();
        }
        bool away = Away();
        AudioWatch::Verdict v = w.Tick(TimeMillis(), wanted, running, beats);
        const char* what = capture ? "recording" : "playout";
        if (v.back) RTC_LOG(LS_WARNING) << "tacky-media: audio " << what << " is back";
        if (!v.restart) return;
        const Picked picked = Pinned(capture);
        // Without a sound server there is nothing to restart the side on:
        // the look only counts, for deviceLost.
        bool ok = !away && Restart(capture, picked);
        if (!away) restarts_[s]++;
        w.Restarted(TimeMillis());
        int attempt = w.attempts();
        // Every restart of a loss's first few said, then one in ten.
        if (!away && (attempt <= 3 || attempt % 10 == 0)) {
            RTC_LOG(LS_WARNING) << "tacky-media: audio " << what << " stopped by itself ("
                                << (running ? "no audio from the device" : "the device stopped")
                                << "), restart " << attempt << (ok ? " made" : " failed");
        }
        // A call that began without the sound server was told so at attach.
        if (v.lost && !never_served_) {
            losts_[s]++;
            tell_(capture, picked.id,
                  Named(capture, picked) + " stopped" +
                      (away ? ": the sound server is gone" : running ? " delivering audio" : "") +
                      "; reopening it",
                  false);
        }
    }

    static std::string Named(bool capture, const Picked& p) {
        return std::string("the ") + (capture ? "capture" : "playback") + " device " +
               (p.id.empty() ? "(default)" : p.name.empty() ? p.id : p.name);
    }

    // The waiting thread's end: its own waits, and the module's it is making,
    // which has none of its own when a server hangs just after it answered.
    void Quit() {
        quit_.Set();
        std::shared_ptr<SoundServer> next;
        {
            std::lock_guard<std::mutex> guard(next_mu_);
            next = next_;
        }
        if (next != nullptr) next->End();
    }

    void SetNext(std::shared_ptr<SoundServer> server) {
        std::lock_guard<std::mutex> guard(next_mu_);
        next_ = std::move(server);
    }

    // The sound server is gone: a thread waits for the next. One at a time.
    void Await() {
        waiting_ = true;
        gone_at_ = TimeMillis();
        soon_ = back_at_ != 0 && gone_at_ - back_at_ < kSteadyMs ? soon_ + 1 : 0;
        int64_t wait = soon_ == 0 ? 0 : std::min<int64_t>(500 << std::min(soon_, 3), kMaxAskMs);
        RTC_LOG(LS_WARNING) << "tacky-media: the sound server is gone; waiting for it";
        wait_.Finalize();
        wait_ = PlatformThread::SpawnJoinable([this, wait] { AwaitServer(wait); }, "tacky_sound_server");
    }

    // On the waiting thread, which Stop ends and joins, so `this` is there:
    // a module connected to the server that answers, handed to the worker.
    // It gives up only with the call. Stop's join is short: Quit ends every
    // wait here.
    void AwaitServer(int64_t wait) {
        auto quit = [this] { return quit_.Wait(TimeDelta::Zero()); };
        for (int tries = 1; !quit_.Wait(TimeDelta::Millis(wait)); tries++) {
            wait = std::min(std::max<int64_t>(500, wait * 2), kMaxAskMs);
            if (!SoundServerAnswers(quit) || quit()) continue;
            auto server = std::make_shared<SoundServer>();
            SetNext(server);
            if (quit()) break;   // a Quit from now on sees `server`
            scoped_refptr<AudioDeviceModule> adm = CreatePlatformAdm(env_, server);
            if (adm == nullptr) continue;
            for (int waited = 0; waited < kDeviceWaitMs && !server->gone && !Listed(adm); waited += 250) {
                if (quit_.Wait(TimeDelta::Millis(250))) break;
            }
            if (server->gone || quit()) {
                adm->Terminate();
                continue;
            }
            SetNext(nullptr);
            scoped_refptr<WatchedAdm> self(this);
            queue_->PostTask([self = std::move(self), adm = std::move(adm), server, tries]() mutable {
                self->Replace(std::move(adm), std::move(server), tries);
            });
            return;
        }
    }

    // Whether `adm` has the devices picked, or, where none is, any.
    bool Listed(const scoped_refptr<AudioDeviceModule>& adm) {
        for (bool capture : {false, true}) {
            if (!Any(adm, capture)) return false;
            const Picked p = Pinned(capture);
            if (!p.id.empty() && AudioDeviceIndex(adm, capture, p.id, p.name) < 0) return false;
        }
        return true;
    }

    // Whether it has a device at all: the first in its list is "the default",
    // whether there is one or not.
    static bool Any(const scoped_refptr<AudioDeviceModule>& adm, bool capture) {
        return (capture ? adm->RecordingDevices() : adm->PlayoutDevices()) > 1;
    }

    // On the worker thread: `next` in the place of the module whose sound
    // server went. That one waits for nothing now, its connection being dead.
    void Replace(scoped_refptr<AudioDeviceModule> next, std::shared_ptr<SoundServer> server, int tries) {
        if (stopped_) {
            next->Terminate();
            return;
        }
        inner_->StopRecording();
        inner_->StopPlayout();
        inner_->Terminate();
        {
            std::lock_guard<std::mutex> guard(inner_mu_);
            inner_ = std::move(next);
            server_ = std::move(server);
        }
        waiting_ = false;
        never_served_ = false;
        E()->no_audio_device = false;
        back_at_ = TimeMillis();
        RTC_LOG(LS_WARNING) << "tacky-media: the sound server is back after " << back_at_ - gone_at_
                            << " ms, asked " << tries << " times";
        if (registered_) inner_->RegisterAudioCallback(&counter_);
        for (bool capture : {false, true}) Reopen(capture);
    }

    // One side of a module just put in place, as libwebrtc sets one up at
    // its start (adm_helpers.cc), then as far on as the old one's was.
    void Reopen(bool capture) {
        int s = capture ? 1 : 0;
        const Picked picked = Pinned(capture);
        if (!Choose(capture, picked) && !Away()) {
            tell_(capture, picked.id, Named(capture, picked) + " is not there since the sound server restarted", true);
        }
        bool stereo = false;
        if (capture) {
            inner_->InitMicrophone();
            inner_->StereoRecordingIsAvailable(&stereo);
            inner_->SetStereoRecording(stereo);
            RestoreLevel();
        } else {
            inner_->InitSpeaker();
            inner_->StereoPlayoutIsAvailable(&stereo);
            inner_->SetStereoPlayout(stereo);
        }
        bool want = want_[s];
        if (init_[s] || want) capture ? inner_->InitRecording() : inner_->InitPlayout();
        if (!want) return;
        capture ? inner_->StartRecording() : inner_->StartPlayout();
        restarts_[s]++;
        watch_[s].Reopened(TimeMillis());
    }

    // The microphone's level: one set while the server was away, and the
    // last one set before when the server came back with the source at full,
    // remembering nothing. One that remembers has the user's last word, who
    // may have moved it since in the system's own mixer.
    // Without a microphone yet it waits for one (Restart).
    void RestoreLevel() {
        if (!level_) return;
        if (!Any(inner_, true)) {
            level_due_ = true;
            return;
        }
        uint32_t now = 0;
        if (level_due_ || (inner_->MicrophoneVolume(&now) == 0 && now == kFullLevel && *level_ != now)) {
            inner_->SetMicrophoneVolume(*level_);
        }
        level_due_ = Away();
    }

    Picked Pinned(bool capture) {
        std::lock_guard<std::mutex> guard(pin_mu_);
        return pin_[capture ? 1 : 0];
    }

    // The side stopped, its device chosen again (the one the caller picked,
    // else the system's default as it is now: a resume may have changed it),
    // initialised and started. On the worker thread, beside libwebrtc's own
    // calls to the module.
    bool Restart(bool capture, const Picked& picked) {
        if (capture) {
            inner_->StopRecording();
            Choose(true, picked);
            if (inner_->InitRecording() != 0) return false;
            if (level_due_) RestoreLevel();
            return inner_->StartRecording() == 0;
        }
        inner_->StopPlayout();
        Choose(false, picked);
        return inner_->InitPlayout() == 0 && inner_->StartPlayout() == 0;
    }

    // False when the device picked is not there.
    bool Choose(bool capture, const Picked& p) {
        int index = p.id.empty() ? -1 : AudioDeviceIndex(inner_, capture, p.id, p.name);
        if (index >= 0) {
            if (capture) inner_->SetRecordingDevice(static_cast<uint16_t>(index));
            else inner_->SetPlayoutDevice(static_cast<uint16_t>(index));
            return true;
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
        return p.id.empty();
    }

    scoped_refptr<AudioDeviceModule> inner_;
    std::shared_ptr<SoundServer> server_;      // inner_'s; both changed on the worker thread alone
    mutable std::mutex inner_mu_;              // and under this, for the test hook
    const Environment env_;
    AudioTellFn tell_;
    TaskQueueBase* queue_ = nullptr;
    std::atomic<bool> stopped_{false};
    // The rest of the worker thread's own: a server being waited for, since
    // when, the last one's return, how many in a row went again soon.
    bool waiting_ = false;
    bool never_served_;                        // the dummy stands in since the start
    int64_t gone_at_ = 0, back_at_ = 0;
    int soon_ = 0;
    bool registered_ = false;
    bool init_[2] = {false, false};            // the sides libwebrtc has initialised
    std::optional<uint32_t> level_;            // the microphone's, as last set
    bool level_due_ = false;                   // and not taken by a server yet
    mutable CountingTransport counter_;
    std::atomic<bool> want_[2] = {false, false};  // [0] playout, [1] recording
    AudioWatch watch_[2];
    std::atomic<int> restarts_[2] = {0, 0}, losts_[2] = {0, 0}, polls_[2] = {0, 0};
    std::mutex pin_mu_;
    Picked pin_[2];
    Event quit_{/*manual_reset=*/true, /*initially_signaled=*/false};
    std::mutex next_mu_;
    std::shared_ptr<SoundServer> next_;        // of the module being made
    PlatformThread wait_;                      // last: joined first
};

}  // namespace

scoped_refptr<AudioDeviceModule> WatchAdm(scoped_refptr<AudioDeviceModule> inner, const Environment& env,
                                          std::shared_ptr<SoundServer> server, AudioTellFn tell) {
    auto watched = make_ref_counted<WatchedAdm>(std::move(inner), env, std::move(server), std::move(tell));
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

bool AudioWatchAway() {
    std::lock_guard<std::mutex> guard(g_current_mu);
    return g_current != nullptr && g_current->Away();
}

void AudioWatchPin(bool capture, const std::string& id, const std::string& name) {
    std::lock_guard<std::mutex> guard(g_current_mu);
    if (g_current != nullptr) g_current->Pin(capture, {id, name});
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
