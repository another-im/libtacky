// The sound server a device module of ours is connected to, for audio.cc and
// audio_watch.cc. Only Linux has one, PulseAudio or PipeWire's stand-in for
// it (pulse_guard.cc); on other platforms a module never asks for a server.
#ifndef TACKY_WEBRTC_PULSE_GUARD_H
#define TACKY_WEBRTC_PULSE_GUARD_H

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>

namespace tackywebrtc {

// One module's connection. libwebrtc's PulseAudio module connects once, in
// its Init, and never again: once `gone`, that module is spent.
struct SoundServer {
    std::atomic<bool> asked{false};  // the module tried to connect: libpulse is here
    std::atomic<bool> gone{false};   // it could not, or the connection has ended

    // The connection ended from another thread, now or as soon as the module
    // makes one: whatever the module waits for of a server that hangs, with
    // no end of its own, is over, as when a server goes.
    void End();

    // pulse_guard.cc's.
    std::atomic<bool> ended{false};
    std::mutex loop_mu;       // `loop` is not freed while this is held
    void* loop = nullptr;     // the module's main loop
    void* context = nullptr;  // under that loop's lock
};

#if defined(WEBRTC_LINUX) && !defined(WEBRTC_ANDROID)

// While it lives, a connection a module makes on this thread is `server`'s.
class SoundServerScope {
 public:
    explicit SoundServerScope(std::shared_ptr<SoundServer> server);
    ~SoundServerScope();
};

// Whether a sound server takes a connection now, asked by one of our own that
// is closed again. Up to 10 s for a server that hangs, nothing for none at
// all; `stop`, asked every 50 ms, ends it early. Any thread, one that may wait.
bool SoundServerAnswers(const std::function<bool()>& stop);

#else

inline void SoundServer::End() {}

class SoundServerScope {
 public:
    explicit SoundServerScope(std::shared_ptr<SoundServer>) {}
};
inline bool SoundServerAnswers(const std::function<bool()>&) { return false; }

#endif

}  // namespace tackywebrtc

#endif
