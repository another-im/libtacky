// A shared screen as a video source (TACKY_MEDIA_SCREEN_DEVICE): what
// produces its frames. video.cc owns the source and its senders; a producer
// only captures.
#ifndef TACKY_MEDIA_WEBRTC_SCREEN_H
#define TACKY_MEDIA_WEBRTC_SCREEN_H

#include <memory>
#include <string>

#include "api/video/video_frame.h"

namespace tackywebrtc {

// Where a producer's frames and its end go, from its own threads.
class ScreenSink {
 public:
    virtual ~ScreenSink() = default;
    virtual void OnScreenFrame(const webrtc::VideoFrame& frame) = 0;
    // The capture is over by itself: the user cancelled the picker or
    // stopped sharing, the compositor or PipeWire went. Once, and no frame
    // after it.
    virtual void OnScreenEnded(const std::string& why) = 0;
};

class ScreenProducer {
 public:
    virtual ~ScreenProducer() = default;
    // Starts capturing into `sink`. False with `why` when it cannot start at
    // all (no portal, no PipeWire, no session bus); a later failure, the
    // picker among it, is OnScreenEnded.
    virtual bool Start(ScreenSink* sink, std::string* why) = 0;
    // Stops and waits for its threads: no call into the sink after it.
    // Never from the sink's own callbacks.
    virtual void Stop() = 0;
};

// The platform's producer: the desktop portal and PipeWire on Linux
// (screen_portal.cc), none elsewhere (nullptr, `why` saying so).
// `parent_window` is the window the picker comes up over, as
// ScreenCast.Start names it (`wayland:<xdg-foreign handle>`,
// `x11:<XID in hex>`), or "" for none.
std::unique_ptr<ScreenProducer> CreatePortalScreen(const std::string& parent_window, std::string* why);

// Synthetic frames for the suites (TACKY_MEDIA_WEBRTC_FAKE_SCREEN): a moving
// pattern at 1280x720; with `end_after_ms` > 0 it ends by itself then, as a
// user stopping the share does.
// With `stall_ms` > 0 its Stop takes that long, as a portal that does not
// answer makes PortalScreen's.
std::unique_ptr<ScreenProducer> CreateFakeScreen(int end_after_ms, int stall_ms = 0);

// Whether this build has a screen to offer (TACKY_MEDIA_CAP_SCREEN_CAPTURE).
bool ScreenCompiled();

}  // namespace tackywebrtc

#endif  // TACKY_MEDIA_WEBRTC_SCREEN_H
