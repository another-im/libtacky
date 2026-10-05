// The fan-out's contract (src/fanout.h): Remove returns only once no delivery
// to the removed sink is in progress, and the sink is never called again.
//
// Plain C++17 over a stand-in sink and frame, no libwebrtc: it builds and runs
// wherever a compiler does (CMake's ctest here, `make -f platforms/webrtc.mk
// test-linux`). Each check is a sentence; a failed one names itself and the
// program exits 1.
//
// The race it holds the fan-out to is the one PeerConnection::Close runs:
// the capture thread is inside Broadcast, delivering to the encoder, while
// the worker thread calls RemoveSink and then destroys that encoder. The
// delivery is made to block on a flag, so the outcome is decided by the lock
// alone and not by timing: with the lock held across delivery, Remove cannot
// return while OnFrame is still inside; with the list copied and the lock
// dropped first (the shape until 2026-10-02), Remove returns at once.
#include "fanout.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <mutex>
#include <thread>

namespace {

struct Frame {
    int n = 0;
};

struct Sink {
    std::atomic<int> frames{0};
    std::atomic<int> last{0};
    std::atomic<bool> in_delivery{false};
    std::atomic<bool> removed{false};
    std::atomic<bool> called_after_removal{false};
    // When set, OnFrame holds the delivery open until released.
    std::atomic<bool> hold{false};
    std::mutex mu;
    std::condition_variable cv;
    bool entered = false;
    bool release = false;

    void OnFrame(const Frame& frame) {
        if (removed) called_after_removal = true;
        in_delivery = true;
        frames++;
        last = frame.n;
        if (hold) {
            std::unique_lock<std::mutex> lock(mu);
            entered = true;
            cv.notify_all();
            cv.wait(lock, [&] { return release; });
        }
        in_delivery = false;
    }
};

using Fanout = tackywebrtc::FanoutOf<Sink, Frame>;

int failures = 0;

void Check(bool ok, const char* sentence) {
    std::printf("%s %s\n", ok ? "ok  " : "FAIL", sentence);
    if (!ok) failures++;
}

// Remove, called from another thread while Broadcast is inside the sink's
// OnFrame, does not return until that OnFrame has.
void RemoveWaitsForTheDeliveryInProgress() {
    Fanout fanout;
    Sink sink;
    sink.hold = true;
    fanout.Add(&sink);

    std::thread capture([&] { fanout.Broadcast(Frame{1}); });
    {
        std::unique_lock<std::mutex> lock(sink.mu);
        sink.cv.wait(lock, [&] { return sink.entered; });
    }
    // The delivery is now open and blocked. Remove from a third thread, as
    // the worker thread does, and record what the sink was doing when it
    // returned.
    std::atomic<bool> remove_returned{false};
    std::atomic<bool> in_delivery_at_return{false};
    std::thread worker([&] {
        fanout.Remove(&sink);
        in_delivery_at_return = sink.in_delivery.load();
        remove_returned = true;
        sink.removed = true;
    });
    // Give a Remove that does not wait every chance to come back early.
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    bool returned_early = remove_returned.load();
    {
        std::lock_guard<std::mutex> lock(sink.mu);
        sink.release = true;
    }
    sink.cv.notify_all();
    capture.join();
    worker.join();

    Check(!returned_early, "Remove does not return while a delivery to the sink is in progress");
    Check(!in_delivery_at_return, "when Remove returns the sink is no longer inside OnFrame");

    // And once Remove has returned, nothing reaches the sink any more.
    sink.hold = false;
    for (int i = 0; i < 100; i++) fanout.Broadcast(Frame{i});
    Check(sink.frames == 1, "a removed sink gets no later frame");
    Check(!sink.called_after_removal, "the sink is never called after Remove returned");
}

// Under a constant stream of frames, a sink removed from another thread is
// never called after its Remove returned (the shape of closing a call while
// the camera runs), many times over.
void RemoveUnderLoadNeverLetsACallThrough() {
    Fanout fanout;
    std::atomic<bool> stop{false};
    std::thread capture([&] {
        int n = 0;
        while (!stop) fanout.Broadcast(Frame{n++});
    });
    bool late_call = false;
    for (int round = 0; round < 2000 && !late_call; round++) {
        Sink sink;
        fanout.Add(&sink);
        std::this_thread::yield();
        fanout.Remove(&sink);
        sink.removed = true;
        // The sink goes out of scope here, as the encoder does after
        // RemoveSink; a late call would read freed memory, so it is caught
        // on the flag while the sink still exists.
        std::this_thread::yield();
        if (sink.called_after_removal || sink.in_delivery) late_call = true;
    }
    stop = true;
    capture.join();
    Check(!late_call, "across 2000 add-remove rounds under load no sink is called after its Remove");
}

// The list itself: a sink added twice is delivered to once, removing one
// leaves the others, removing an unknown sink is nothing.
void TheSinkListIsASet() {
    Fanout fanout;
    Sink a, b, c;
    fanout.Add(&a);
    fanout.Add(&a);
    fanout.Add(&b);
    fanout.Broadcast(Frame{1});
    Check(a.frames == 1 && b.frames == 1, "a sink added twice is delivered to once");
    fanout.Remove(&a);
    fanout.Remove(&c);
    fanout.Broadcast(Frame{2});
    Check(a.frames == 1 && b.frames == 2 && c.frames == 0,
          "removing one sink, or one never added, leaves the others delivered to");
}

// A sink that asks for black frames gets the maker's frame, the others the
// frame itself; the maker runs once per frame and only when some sink wants it,
// and asking again with false switches a sink back.
void BlackFramesGoOnlyToTheSinksThatAskForThem() {
    Fanout fanout;
    Sink plain, dark;
    int made = 0;
    auto black = [&made]() {
        made++;
        return Frame{-1};
    };
    fanout.Add(&plain);
    fanout.Broadcast(Frame{1}, black);
    Check(made == 0 && plain.last == 1, "with no sink wanting black, no black frame is made");
    fanout.Add(&dark, true);
    fanout.Broadcast(Frame{2}, black);
    Check(plain.last == 2 && dark.last == -1 && made == 1,
          "the black frame goes to the sink that asked for it, made once");
    fanout.Add(&dark, false);
    fanout.Broadcast(Frame{3}, black);
    Check(dark.last == 3 && dark.frames == 2 && made == 1,
          "adding the sink again with false switches it back, without adding it twice");
}

}  // namespace

int main() {
    RemoveWaitsForTheDeliveryInProgress();
    RemoveUnderLoadNeverLetsACallThrough();
    TheSinkListIsASet();
    BlackFramesGoOnlyToTheSinksThatAskForThem();
    if (failures != 0) {
        std::printf("FAILURES: %d\n", failures);
        return 1;
    }
    std::printf("OK\n");
    return 0;
}
