// The audio device watch's decisions (src/audio_watch.h): a side whose
// callbacks stop is restarted, quietly the first time, said lost once when
// that did not help, retried further apart while it stays wanted, and
// forgotten when libwebrtc stops it.
//
// Plain C++17, no libwebrtc, run as a ctest like mic_gain_test. Time is the
// test's: one Tick per AudioWatch::kTickMs, the beats advanced while the
// device "plays". A failed check names itself and the program exits 1.
#include "audio_watch.h"

#include <cstdio>

namespace {

using tackywebrtc::AudioWatch;

int failures = 0;

void Check(bool ok, const char* what) {
    std::printf("%s: %s\n", ok ? "ok" : "FAIL", what);
    if (!ok) failures++;
}

struct Rig {
    AudioWatch w;
    int64_t now = 0;
    uint64_t beats = 0;
    bool wanted = true, running = true, playing = true;
    int restarts = 0, losts = 0, backs = 0;
    int64_t last_restart = -1, restart_gap = 0;
    // What a restart does to the device: true, it plays again.
    bool restart_heals = true;

    // `ms` of ticks; the device makes 25 callbacks a tick while playing.
    void Run(int64_t ms) {
        for (int64_t t = 0; t < ms; t += AudioWatch::kTickMs) {
            now += AudioWatch::kTickMs;
            if (wanted && playing) beats += 25;
            AudioWatch::Verdict v = w.Tick(now, wanted, running, beats);
            if (v.lost) losts++;
            if (v.back) backs++;
            if (v.restart) {
                restarts++;
                if (last_restart >= 0) restart_gap = now - last_restart;
                last_restart = now;
                if (restart_heals) {
                    playing = true;
                    running = true;
                }
                w.Restarted(now);
            }
        }
    }
};

}  // namespace

int main() {
    {
        Rig r;
        r.Run(60000);
        Check(r.restarts == 0 && r.losts == 0, "a device that plays is left alone");
    }
    {
        // Windows after a resume: the render thread ended, Playing() still true.
        Rig r;
        r.Run(5000);
        r.playing = false;
        r.Run(AudioWatch::kStallMs - AudioWatch::kTickMs);
        Check(r.restarts == 0, "no restart before the callbacks have stopped for kStallMs");
        r.Run(2 * AudioWatch::kTickMs);
        Check(r.restarts == 1, "callbacks stopped for kStallMs: restarted");
        r.Run(10000);
        Check(r.restarts == 1 && r.losts == 0, "a restart that healed it: nothing said");
        Check(r.backs == 1 && r.w.attempts() == 0, "the callbacks back: the loss is over");
    }
    {
        // The module itself says it stopped (Playing() false).
        Rig r;
        r.Run(1000);
        r.running = false;
        r.playing = false;
        r.Run(AudioWatch::kTickMs);
        Check(r.restarts == 1, "wanted but not running: restarted at the next look");
    }
    {
        // The endpoint gone for a while (the display asleep with its speakers,
        // the USB headset still enumerating after the resume).
        Rig r;
        r.restart_heals = false;
        r.Run(2000);
        r.playing = false;
        r.Run(AudioWatch::kStallMs + 2 * AudioWatch::kTickMs);
        Check(r.restarts == 1 && r.losts == 0, "the first restart is quiet");
        r.Run(AudioWatch::kStallMs + 1000);
        Check(r.restarts == 2 && r.losts == 1, "a second restart: the device is said lost");
        r.Run(120000);
        Check(r.losts == 1, "said lost once, however long it stays gone");
        Check(r.restarts > 3 && r.restarts < 20, "restarts go on, further apart");
        Check(r.restart_gap >= AudioWatch::kMaxBackoffMs &&
                  r.restart_gap <= AudioWatch::kMaxBackoffMs + AudioWatch::kTickMs,
              "backed off: one restart per kMaxBackoffMs");
        // The endpoint back: the next restart heals it.
        r.restart_heals = true;
        r.Run(AudioWatch::kMaxBackoffMs + AudioWatch::kStallMs + 2000);
        Check(r.playing && r.backs == 1, "the device back: the sound comes back by itself");
        Check(!r.w.lost() && r.w.attempts() == 0, "and the loss is forgotten");
        int after = r.restarts;
        r.playing = false;
        r.restart_heals = false;
        r.Run(AudioWatch::kStallMs + 2 * AudioWatch::kTickMs);
        Check(r.restarts == after + 1, "a new loss starts again with a quick, quiet restart");
        r.Run(AudioWatch::kStallMs + 1000);
        Check(r.losts == 2, "and is said lost on its own");
    }
    {
        // Stopped on purpose: the call ended, the device being changed.
        Rig r;
        r.Run(2000);
        r.wanted = false;
        r.Run(30000);
        Check(r.restarts == 0, "a side libwebrtc stopped is not restarted");
        r.wanted = true;
        r.playing = true;
        r.Run(5000);
        Check(r.restarts == 0, "started again: watched afresh, no stale stall");
    }
    {
        // A resume: the watch's first look comes before the audio's thread ran.
        Rig r;
        r.Run(2000);
        r.now += 3600 * 1000;  // an hour asleep; no tick ran
        r.playing = false;     // the audio's thread not run yet
        r.Run(AudioWatch::kTickMs);
        r.playing = true;
        r.Run(5000);
        Check(r.restarts == 0, "the first look after a sleep is not a stall");
    }
    {
        Check(AudioWatch::Backoff(0) == 0, "no wait before the first restart");
        Check(AudioWatch::Backoff(1) == 1000 && AudioWatch::Backoff(2) == 2000 &&
                  AudioWatch::Backoff(3) == 4000, "then 1 s doubling");
        Check(AudioWatch::Backoff(10) == AudioWatch::kMaxBackoffMs &&
                  AudioWatch::Backoff(1000) == AudioWatch::kMaxBackoffMs, "up to kMaxBackoffMs");
    }
    if (failures != 0) {
        std::printf("%d check(s) failed\n", failures);
        return 1;
    }
    return 0;
}
