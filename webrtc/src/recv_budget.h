// How many bytes of a data channel's incoming messages wait on the Tcl
// thread's queue, and when that is too many, for webrtc_backend.cc's channel
// observer. Header-only and free of libwebrtc so that tests/recv_budget_test.cc
// can hold it to its contract without the prebuilt.
#ifndef TACKY_WEBRTC_RECV_BUDGET_H
#define TACKY_WEBRTC_RECV_BUDGET_H

#include <atomic>
#include <cstddef>
#include <cstdint>

namespace tackywebrtc {

// libwebrtc hands every SCTP message to the observer as soon as it arrives
// and the observer copies it into an event on the Tcl thread's queue, so the
// SCTP window never pushes back on the peer: a sender faster than the host
// drains (a long Tcl callback, disk writes, a paused event loop) grew memory
// by the wire rate times the stall, without limit (review 2026-10-05
// media-webrtc L5). Pausing delivery is not possible: DataChannelObserver
// has no flow control and dcSCTP no pause, so the receiver cannot simply stop
// reading. Dropping a message is not possible either: the Jingle file
// transfer is a byte stream and cannot survive a hole. So past the cap the
// channel is closed with a fatal error the host sees, after the messages
// already queued, and nothing more of it is queued.
//
// One budget per channel. Charge is called on one thread only (the signaling
// thread, where OnMessage runs); Release on another (the Tcl thread, once the
// event has been handled). The counter is atomic for that pair; the cap
// check is not a compare-and-swap because nothing else adds.
class RecvBudget {
 public:
    // 16 MiB: the order of libwebrtc's own send queue (kMaxQueuedSendDataBytes
    // is 16 MiB), so the receiver holds at most what a sender may have in
    // flight on its side, about 1.3 s of stall at 100 Mbit/s. A transfer is
    // paced by the sender's dataLow, never by this; reaching it means the host
    // has stopped reading for good, or nearly.
    static constexpr uint64_t kDefaultCap = 16ull * 1024 * 1024;
    // What an event costs beyond its payload (the Tcl_Event, the heap strings
    // for handle, type, key and bytes, the Kv): a flood of one-byte messages
    // must hit the cap too, not grow by hundreds of bytes per byte counted.
    static constexpr uint64_t kPerMessage = 256;

    enum class Verdict {
        kQueue,   // under the cap: queue it, and Release(Charge) once handled
        kTrip,    // this one went over: close the channel with the error, once
        kRefuse,  // tripped before: the channel is closing, queue nothing
    };

    explicit RecvBudget(uint64_t cap = kDefaultCap) : cap_(cap) {}

    static uint64_t Charge(size_t bytes) { return static_cast<uint64_t>(bytes) + kPerMessage; }

    // A message of `bytes` arrived. On kQueue its charge is counted.
    Verdict Add(size_t bytes) {
        if (tripped_.load()) return Verdict::kRefuse;
        const uint64_t charge = Charge(bytes);
        if (queued_.load() + charge > cap_) {
            tripped_.store(true);
            return Verdict::kTrip;
        }
        queued_.fetch_add(charge);
        return Verdict::kQueue;
    }

    // An event that Add let through was handled (or dropped) on the Tcl thread.
    void Release(uint64_t charge) { queued_.fetch_sub(charge); }

    uint64_t queued() const { return queued_.load(); }
    uint64_t cap() const { return cap_; }
    bool tripped() const { return tripped_.load(); }

 private:
    const uint64_t cap_;
    std::atomic<uint64_t> queued_{0};
    std::atomic<bool> tripped_{false};
};

}  // namespace tackywebrtc

#endif
