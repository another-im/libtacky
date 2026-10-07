// When a capture volume from backend becomes a write of the operating system's
// microphone level, for audio.cc. Header-only and free of libwebrtc so that
// tests/mic_gain_test.cc can hold it to its contract without the prebuilt.
#ifndef TACKY_WEBRTC_MIC_GAIN_H
#define TACKY_WEBRTC_MIC_GAIN_H

#include <optional>

namespace tackywebrtc {

// The device module's SetMicrophoneVolume is not ours: on PulseAudio it is the
// source's system volume, the slider every other application reads. A
// host's call module mutes and holds a call by sending capture volume 0
// (tacky_media_set_audio_volume, or attach_audio's capture volume) and
// unmutes by sending the preference again.
// Until 2026-10-05 each of those went to the OS, so a call that ended muted,
// or a crash while muted, left the microphone at 0 % for every program, and
// holding one call silenced another. Mute is the disabled track
// (MuteLocalAudio); the OS level is written only for a positive volume that
// differs from the last one written, which is the user choosing a new level.
// Unmute and resume repeat the level already written and touch nothing.
class MicGainPolicy {
 public:
    // The gain in (0, 1] to write now, or nothing to leave the OS level be.
    std::optional<double> Decide(double volume) {
        if (!(volume > 0.0)) return std::nullopt;  // mute, hold, or NaN
        if (volume > 1.0) volume = 1.0;
        if (last_ && *last_ == volume) return std::nullopt;
        last_ = volume;
        return volume;
    }

 private:
    std::optional<double> last_;
};

}  // namespace tackywebrtc

#endif
