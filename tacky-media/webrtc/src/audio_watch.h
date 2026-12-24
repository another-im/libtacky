// When the device module's playout or recording has stopped by itself and is
// to be started again, for audio_watch.cc. Header-only and free of libwebrtc
// so that tests/audio_watch_test.cc can hold it to its contract without the
// prebuilt.
//
// libwebrtc's platform modules say nothing when their device goes. On
// Windows (AudioDeviceWindowsCore) a resume from sleep invalidates the
// endpoint (AUDCLNT_E_DEVICE_INVALIDATED): the render or capture thread logs
// the error and ends, Playing() and Recording() stay true, and the call has
// no sound until it ends, though its video comes back (a report of
// 2026-12-07, Windows 11). A headset unplugged, a monitor's speakers gone
// with the display, a PulseAudio stream killed: the same silence. One
// AudioWatch per side looks, a few times a second, at whether libwebrtc wants
// the side running (it started it and has not stopped it), whether the
// module says it runs, and how many audio callbacks it has made; a side
// wanted but not running, or whose callbacks stopped for stall_ms, is
// restarted (stopped, its device chosen again, initialised and started).
// A first restart is quiet: a device that comes straight back is a glitch.
// One that did not bring the callbacks back is a lost device, said once
// (deviceLost), and the restarts go on, further and further apart up to
// kMaxBackoffMs, for as long as the side is wanted: the endpoint usually
// comes back a few seconds after the resume, and the sound with it.
#ifndef TACKY_WEBRTC_AUDIO_WATCH_H
#define TACKY_WEBRTC_AUDIO_WATCH_H

#include <cstdint>

namespace tackywebrtc {

class AudioWatch {
 public:
    // A side whose callbacks stopped this long is stalled: long enough that a
    // busy machine's late callback is not one, short enough that a call
    // hears its sound back within seconds.
    static constexpr int64_t kStallMs = 2000;
    // How often the watch looks (audio_watch.cc's tick).
    static constexpr int64_t kTickMs = 250;
    static constexpr int64_t kMaxBackoffMs = 10000;

    struct Verdict {
        bool restart = false;  // stop, choose, init and start the side now
        bool lost = false;     // say deviceLost (once per loss)
        bool back = false;     // the callbacks came back after a restart
    };

    explicit AudioWatch(int64_t stall_ms = kStallMs) : stall_ms_(stall_ms) {}

    void set_stall_ms(int64_t ms) { stall_ms_ = ms; }

    // The wait before the restart after `attempts` restarts that did not
    // bring the side back: 0, then 1 s doubling to kMaxBackoffMs.
    static int64_t Backoff(int attempts) {
        if (attempts <= 0) return 0;
        int64_t ms = 1000;
        for (int i = 1; i < attempts && ms < kMaxBackoffMs; i++) ms *= 2;
        return ms < kMaxBackoffMs ? ms : kMaxBackoffMs;
    }

    // One look, at `now` (monotonic ms): libwebrtc wants the side `wanted`,
    // the module says it is `running`, and has made `beats` callbacks so far.
    Verdict Tick(int64_t now, bool wanted, bool running, uint64_t beats) {
        Verdict v;
        if (!wanted) {
            // Stopped on purpose (the call ended, a device being changed):
            // nothing to watch, and a next start begins afresh.
            Reset();
            return v;
        }
        if (!seen_) {
            seen_ = true;
            last_beats_ = beats;
            last_beat_at_ = now;
            idle_ticks_ = 0;
            return v;
        }
        if (beats != last_beats_) {
            last_beats_ = beats;
            last_beat_at_ = now;
            idle_ticks_ = 0;
            if (attempts_ > 0) v.back = true;
            attempts_ = 0;
            lost_said_ = false;
            next_try_ = 0;
            return v;
        }
        idle_ticks_++;
        // Two looks in a row with nothing new, so the first look after a
        // resume (the watch's thread woke before the audio's) is no stall.
        bool stalled = !running || (idle_ticks_ >= 2 && now - last_beat_at_ >= stall_ms_);
        if (!stalled || now < next_try_) return v;
        v.restart = true;
        if (attempts_ > 0 && !lost_said_) {
            v.lost = true;
            lost_said_ = true;
        }
        attempts_++;
        next_try_ = now + Backoff(attempts_);
        return v;
    }

    // A restart was made at `now`: the callbacks get stall_ms from now to
    // come back before the side is stalled again.
    void Restarted(int64_t now) {
        last_beat_at_ = now;
        idle_ticks_ = 0;
    }

    // The side was opened at `now` on a sound server that came back: its
    // next restart, if it needs one, is a second away and not a whole
    // backoff, and a loss already said is not said again.
    void Reopened(int64_t now) {
        Restarted(now);
        if (attempts_ > 1) attempts_ = 1;
        next_try_ = now + Backoff(1);
    }

    int attempts() const { return attempts_; }
    bool lost() const { return lost_said_; }

 private:
    void Reset() {
        seen_ = false;
        attempts_ = 0;
        lost_said_ = false;
        next_try_ = 0;
        idle_ticks_ = 0;
    }

    int64_t stall_ms_;
    bool seen_ = false;
    uint64_t last_beats_ = 0;
    int64_t last_beat_at_ = 0;
    int idle_ticks_ = 0;
    int attempts_ = 0;
    bool lost_said_ = false;
    int64_t next_try_ = 0;
};

}  // namespace tackywebrtc

#endif
