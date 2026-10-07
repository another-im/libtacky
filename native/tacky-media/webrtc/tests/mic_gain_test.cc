// The microphone-gain decision (src/mic_gain.h): mute and hold never reach the
// operating system's microphone level, a new positive level does once.
//
// Plain C++17, no libwebrtc, run as a ctest like fanout_test. The sequences are
// the ones calls.tcl sends to setAudioVolume/attachAudio -kind capture: the
// preference while the call may send, 0.0 while it is muted or held. A failed
// check names itself and the program exits 1.
#include "mic_gain.h"

#include <cstdio>
#include <limits>

namespace {

int failures = 0;

void Check(bool ok, const char* what) {
    std::printf("%s: %s\n", ok ? "ok" : "FAIL", what);
    if (!ok) failures++;
}

bool Writes(tackywebrtc::MicGainPolicy& p, double volume, double expect) {
    auto g = p.Decide(volume);
    return g && *g == expect;
}

bool Skips(tackywebrtc::MicGainPolicy& p, double volume) { return !p.Decide(volume); }

}  // namespace

int main() {
    {
        tackywebrtc::MicGainPolicy p;
        Check(Skips(p, 0.0), "a call attached muted or held leaves the OS level alone");
        Check(Skips(p, -1.0), "a negative volume is a mute, not a write");
        Check(Skips(p, std::numeric_limits<double>::quiet_NaN()), "NaN is not a write");
    }
    {
        tackywebrtc::MicGainPolicy p;
        Check(Writes(p, 0.8, 0.8), "the first positive level is written");
        Check(Skips(p, 0.0), "mute after it does not write");
        Check(Skips(p, 0.8), "unmute to the same level does not write");
        Check(Skips(p, 0.0), "hold does not write");
        Check(Skips(p, 0.8), "resume does not write");
        Check(Skips(p, 0.8), "a second call at the same level does not write");
        Check(Writes(p, 0.5, 0.5), "the user choosing a new level writes it");
        Check(Writes(p, 2.0, 1.0), "a level above 1 is written as 1");
        Check(Skips(p, 1.0), "and 1 after it is the same level");
    }
    if (failures != 0) {
        std::printf("%d check(s) failed\n", failures);
        return 1;
    }
    return 0;
}
