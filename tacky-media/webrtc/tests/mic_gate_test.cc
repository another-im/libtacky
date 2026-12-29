// The microphone's gate (src/mic_gate.h): nothing of the microphone before a
// call is first heard, a fade and no click at a mute, nothing left over for
// the next call. Plain C++17, no libwebrtc, run as a ctest like mic_gain_test.
#include "mic_gate.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>

namespace {

int failures = 0;
void Check(bool ok, const char* what) {
    std::printf("%s: %s\n", ok ? "ok" : "FAIL", what);
    if (!ok) failures++;
}

constexpr size_t kN = 480;
int16_t pcm[2 * kN];

// One frame at 10000 through the gate; its loudest sample.
int Peak(tackywebrtc::MicGate& g, int64_t now) {
    for (int16_t& s : pcm) s = 10000;
    if (!g.Passes(now)) g.Process(pcm, 2, kN);
    int peak = 0;
    for (int16_t s : pcm) peak = std::max(peak, std::abs(static_cast<int>(s)));
    return peak;
}

}  // namespace

int main() {
    tackywebrtc::MicGate g;
    Check(Peak(g, 0) == 0 && Peak(g, 10) == 0, "a call that starts muted: silent from the first frame");
    g.Open(true);
    Check(Peak(g, 20) == 10000 && pcm[0] == 10000 && pcm[2 * kN - 1] == 10000, "unmuted: untouched");
    g.Open(false);
    Check(Peak(g, 30) > 9000 && pcm[2 * kN - 1] == 0 && pcm[kN] < 5100, "muted: faded out in one frame");
    Check(Peak(g, 40) == 0, "then silent");
    g.Open(true);
    Peak(g, 50);
    g.Open(false);
    Check(Peak(g, 5000) == 0, "the next call, muted, after one that ended heard: silent from the first frame");
    g.Open(true);
    Peak(g, 5010);
    g.Open(false, true);
    g.Open(false);
    Check(Peak(g, 5020) == 0, "a call closed while heard, the next one muted: no fade either");
    return failures == 0 ? 0 : 1;
}
