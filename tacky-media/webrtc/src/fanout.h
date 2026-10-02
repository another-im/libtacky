// One source's frames fanned out to its sinks, for video.cc. Header-only and
// free of libwebrtc so that tests/fanout_test.cc can hold it to its contract
// without the prebuilt.
#ifndef TACKY_WEBRTC_FANOUT_H
#define TACKY_WEBRTC_FANOUT_H

#include <mutex>
#include <vector>

namespace tackywebrtc {

// What libwebrtc's VideoBroadcaster does (the prebuilt has no public header
// for it): Sink is anything with OnFrame(const Frame&), Broadcast calls it on
// every sink added and not yet removed, in order of adding.
//
// The contract, which is VideoBroadcaster's own: delivery happens under the
// same lock Add and Remove take, so Remove returns only once no OnFrame on
// the removed sink is in progress on any thread, and never lets another
// begin. A sink may therefore be destroyed the moment Remove returns.
// libwebrtc counts on that -- PeerConnection::Close detaches its
// VideoStreamEncoder from the source (RemoveSink) and destroys it straight
// after, while the capture thread is still broadcasting. Until 2026-10-02
// Broadcast copied the sink list and delivered with the lock released, so
// closing a video call while a frame was on its way to the encoder was a
// use-after-free.
//
// Holding the lock across delivery costs nothing: the encoder's OnFrame only
// posts the frame to its own queue. It does mean no sink may add or remove a
// sink from inside OnFrame -- the mutex is not recursive -- which none does.
template <typename Sink, typename Frame>
class FanoutOf {
 public:
    void Add(Sink* sink) {
        std::lock_guard<std::mutex> guard(mu_);
        for (Sink* s : sinks_) {
            if (s == sink) return;
        }
        sinks_.push_back(sink);
    }

    void Remove(Sink* sink) {
        std::lock_guard<std::mutex> guard(mu_);
        for (size_t i = 0; i < sinks_.size(); i++) {
            if (sinks_[i] == sink) {
                sinks_.erase(sinks_.begin() + i);
                return;
            }
        }
    }

    void Broadcast(const Frame& frame) {
        std::lock_guard<std::mutex> guard(mu_);
        for (Sink* s : sinks_) s->OnFrame(frame);
    }

 private:
    std::mutex mu_;
    std::vector<Sink*> sinks_;
};

}  // namespace tackywebrtc

#endif  // TACKY_WEBRTC_FANOUT_H
