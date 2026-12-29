// What the microphone gives while no call of the process sends it: zeros.
//
// A muted call's track is disabled (audio.cc MuteLocalAudio), but libwebrtc
// fades the first frame of a send stream that starts muted from full to
// nothing, as if the frame before it had been heard: a few milliseconds of the
// microphone went out as a call joined muted came up (libtacky #191). So
// what the streams get is silent while no pc has the microphone on. A pc that comes up muted beside one that is heard
// still sends that fade.
//
// Header-only and free of libwebrtc, for tests/mic_gate_test.cc.
#ifndef TACKY_WEBRTC_MIC_GATE_H
#define TACKY_WEBRTC_MIC_GATE_H

#include <atomic>
#include <cstddef>
#include <cstdint>

namespace tackywebrtc {

class MicGate {
 public:
    // From the ops, one at a time: whether any pc has its microphone on.
    // `cut`: the last that had is closed, not muted. Nobody hears the click
    // then, and a call that comes up at once would hear the fade.
    void Open(bool open, bool cut = false) {
        if (open) state_ = kOpen;
        else if (cut) state_ = kCut;
        else if (state_ == kOpen) state_ = kMuted;
    }

    // For each 10 ms of the microphone, at `now_ms`, on one thread at a time:
    // whether they pass as they are. Where not, Process silences them. A mute
    // while the capture runs fades the first such frame out, that no click
    // is heard; closed from the capture's start, or since before a pause of
    // it, they are silent from the first sample.
    bool Passes(int64_t now_ms) {
        const State state = state_;
        const bool open = state == kOpen;
        fade_ = state == kMuted && heard_ && now_ms - last_ms_ < kPauseMs;
        heard_ = open;
        last_ms_ = now_ms;
        return open;
    }

    // `samples`: `n_frames` of `n_channels`, interleaved.
    void Process(int16_t* samples, size_t n_channels, size_t n_frames) const {
        for (size_t i = 0; i < n_frames; i++) {
            for (size_t c = 0; c < n_channels; c++) {
                int16_t& s = samples[i * n_channels + c];
                s = fade_ ? static_cast<int16_t>(static_cast<int64_t>(s) * static_cast<int64_t>(n_frames - 1 - i) /
                                                 static_cast<int64_t>(n_frames))
                          : int16_t{0};
            }
        }
    }

 private:
    static constexpr int64_t kPauseMs = 50;
    enum State { kCut, kMuted, kOpen };
    std::atomic<State> state_{kCut};
    // The capture's own.
    bool heard_ = false, fade_ = false;
    int64_t last_ms_ = 0;
};

}  // namespace tackywebrtc

#endif
