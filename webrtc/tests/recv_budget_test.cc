// The data channel receive budget (src/recv_budget.h): bytes queued for the host
// are counted until delivered, the message that would pass the cap trips
// it once, nothing is queued after, and a channel kept under the cap by a host
// that drains never trips however much goes through it.
//
// Plain C++17, no libwebrtc, run as a ctest like fanout_test. The last case
// has the signaling thread's adds and the polling thread's releases on two real
// threads. A failed check names itself and the program exits 1.
#include "recv_budget.h"

#include <atomic>
#include <cstdio>
#include <thread>

namespace {

using tackywebrtc::RecvBudget;
using V = RecvBudget::Verdict;

int failures = 0;

void Check(bool ok, const char* what) {
    std::printf("%s: %s\n", ok ? "ok" : "FAIL", what);
    if (!ok) failures++;
}

}  // namespace

int main() {
    {
        RecvBudget b;
        Check(b.cap() == 16ull * 1024 * 1024, "the default cap is 16 MiB");
        Check(b.queued() == 0 && !b.tripped(), "a new budget holds nothing");
        Check(b.Add(1000) == V::kQueue, "a message under the cap is queued");
        Check(b.queued() == RecvBudget::Charge(1000), "and counted with its overhead");
        b.Release(RecvBudget::Charge(1000));
        Check(b.queued() == 0, "handling it gives the bytes back");
    }
    {
        // 64 KiB messages, the size a file transfer sends, against a 1 MiB cap.
        const size_t msg = 64 * 1024;
        RecvBudget b(1024 * 1024);
        int queued = 0;
        V v = V::kQueue;
        while ((v = b.Add(msg)) == V::kQueue) queued++;
        Check(queued == 15, "a stalled host takes the messages that fit under the cap");
        Check(v == V::kTrip && b.tripped(), "the one that would pass it trips the cap");
        Check(b.queued() == 15 * RecvBudget::Charge(msg), "the tripping message is not counted");
        Check(b.queued() <= b.cap(), "the queue never passes the cap");
        Check(b.Add(1) == V::kRefuse, "after the trip nothing more is queued");
        Check(b.Add(msg) == V::kRefuse, "however small or large");
        for (int i = 0; i < queued; i++) b.Release(RecvBudget::Charge(msg));
        Check(b.queued() == 0, "the queued ones drain after the trip");
        Check(b.Add(1) == V::kRefuse, "and a drained budget stays tripped: the channel is closed");
    }
    {
        RecvBudget b(100 * RecvBudget::kPerMessage);
        int queued = 0;
        while (b.Add(0) == V::kQueue) queued++;
        Check(queued == 100, "empty messages cost their overhead, so a flood of them trips too");
    }
    {
        // Recovery: a host that falls behind and catches up again keeps the channel.
        const size_t msg = 64 * 1024;
        RecvBudget b(1024 * 1024);
        bool ok = true;
        for (int round = 0; round < 100 && ok; round++) {
            for (int i = 0; i < 15; i++) ok = ok && b.Add(msg) == V::kQueue;
            for (int i = 0; i < 15; i++) b.Release(RecvBudget::Charge(msg));
        }
        Check(ok && !b.tripped(), "a host that drains below the cap again never trips it");
        Check(b.queued() == 0, "and the count comes back to zero");
    }
    {
        // One thread adds (the signaling thread), another releases (the poller), with
        // a hand-off between them as the event queue is. 100 MiB through a
        // 16 MiB cap while the reader keeps up: no trip, nothing left over.
        const size_t msg = 64 * 1024;
        const int count = 1600;
        RecvBudget b;
        std::atomic<int> sent{0}, handled{0};
        std::atomic<bool> refused{false};
        std::thread reader([&] {
            while (handled.load() < count && !refused.load()) {
                if (handled.load() < sent.load()) {
                    b.Release(RecvBudget::Charge(msg));
                    handled++;
                } else {
                    std::this_thread::yield();
                }
            }
        });
        for (int i = 0; i < count; i++) {
            // Back off while the reader is far behind, as a sender paced by
            // its own dataLow would be.
            while (b.queued() > b.cap() / 2) std::this_thread::yield();
            if (b.Add(msg) != V::kQueue) { refused = true; break; }
            sent++;
        }
        reader.join();
        Check(!refused.load() && !b.tripped(), "100 MiB through a reader that keeps up never trips");
        Check(b.queued() == 0, "and every byte counted is given back");
    }
    if (failures != 0) {
        std::printf("%d check(s) failed\n", failures);
        return 1;
    }
    return 0;
}
