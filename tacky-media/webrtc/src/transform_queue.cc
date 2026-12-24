// A video sender with a frame transform has a task queue of its own in
// libwebrtc ("VideoFrameTransformerQueue"), owned by the delegate between
// the transform and the sender (RTPSenderVideoFrameTransformerDelegate, in
// the prebuilt archive), and each transformed frame is a task there that
// holds a reference to the delegate. When the sender goes (the pc closed,
// the track taken off) while such a task is queued or running, the task's
// reference is the last one: the delegate, and with it the queue, is
// deleted on the queue's own thread. TaskQueueBase::Delete is not to be
// called there, and the platform's queue joins its thread from itself:
//
//     Check failed: 0 == pthread_join(*handle_, nullptr) (0 vs. 35)
//
// and the process is aborted, at the end of a call whose video goes through
// tacky_media_set_frame_transform (every encrypted call through an SFU).
//
// So the engine's Environment makes that queue as one of ours in front of
// the platform's. Deleted from elsewhere it is as before. Deleted from
// itself it is parked, its thread idle, and ended by the next such queue
// made or by the engine's stop.
#include "transform_queue.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <utility>
#include <vector>

#include "absl/functional/any_invocable.h"
#include "absl/strings/string_view.h"
#include "api/task_queue/default_task_queue_factory.h"
#include "api/task_queue/task_queue_base.h"
#include "api/units/time_delta.h"
#include "rtc_base/logging.h"
#include "rtc_base/thread.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

using QueuePtr = std::unique_ptr<TaskQueueBase, TaskQueueDeleter>;

constexpr absl::string_view kName = "VideoFrameTransformerQueue";

std::atomic<int> g_late_ms{0};
std::atomic<int> g_parked{0};

struct Queues {
    std::mutex mu;
    std::condition_variable gone;
    int live = 0;                    // made and not deleted
    std::vector<QueuePtr> parked;    // deleted from their own thread
};
// Never destroyed: a queue's thread may outlive the statics (E()).
Queues* Q() {
    static Queues* queues = new Queues;
    return queues;
}

// Joins the parked queues' threads. Never on one of them.
void EndParked() {
    std::vector<QueuePtr> parked;
    {
        std::lock_guard<std::mutex> guard(Q()->mu);
        parked.swap(Q()->parked);
    }
}

class TransformQueue : public TaskQueueBase {
 public:
    explicit TransformQueue(QueuePtr inner) : inner_(std::move(inner)) {
        std::lock_guard<std::mutex> guard(Q()->mu);
        Q()->live++;
    }

    absl::string_view queue_name() const override { return kName; }

    void Delete() override {
        const bool own = IsCurrent();
        // Off its thread: ended here, as the platform's own is.
        if (!own) inner_ = nullptr;
        {
            std::lock_guard<std::mutex> guard(Q()->mu);
            if (own) {
                Q()->parked.push_back(std::move(inner_));
                g_parked++;
            }
            Q()->live--;
            Q()->gone.notify_all();
        }
        delete this;
    }

 protected:
    void PostTaskImpl(absl::AnyInvocable<void() &&> task, const PostTaskTraits&,
                      const Location& location) override {
        inner_->PostTask(Ours(std::move(task)), location);
    }
    void PostDelayedTaskImpl(absl::AnyInvocable<void() &&> task, TimeDelta delay,
                             const PostDelayedTaskTraits& traits, const Location& location) override {
        inner_->PostDelayedTaskWithPrecision(
            traits.high_precision ? DelayPrecision::kHigh : DelayPrecision::kLow,
            Ours(std::move(task)), delay, location);
    }

 private:
    // The task run and let go with this queue as the current one. Letting
    // it go may delete the queue: nothing of `this` is touched after.
    absl::AnyInvocable<void() &&> Ours(absl::AnyInvocable<void() &&> task) {
        return [this, task = std::move(task)]() mutable {
            CurrentTaskQueueSetter current(this);
            if (int ms = g_late_ms.load()) Thread::SleepMs(ms);
            std::move(task)();
            task = nullptr;
        };
    }

    QueuePtr inner_;
};

class Factory : public TaskQueueFactory {
 public:
    QueuePtr CreateTaskQueue(absl::string_view name, Priority priority) const override {
        QueuePtr inner = platform_->CreateTaskQueue(name, priority);
        if (name != kName || inner == nullptr) return inner;
        EndParked();
        return QueuePtr(new TransformQueue(std::move(inner)));
    }

 private:
    const std::unique_ptr<TaskQueueFactory> platform_ = CreateDefaultTaskQueueFactory();
};

}  // namespace

std::unique_ptr<TaskQueueFactory> TransformQueueFactory() { return std::make_unique<Factory>(); }

void TransformQueuesEnd() {
    {
        std::unique_lock<std::mutex> lock(Q()->mu);
        if (!Q()->gone.wait_for(lock, std::chrono::seconds(5), [] { return Q()->live == 0; })) {
            RTC_LOG(LS_ERROR) << "tacky-media: " << Q()->live << " frame transform queues outlive the engine";
        }
    }
    EndParked();
}

void TransformQueueLate(int ms) { g_late_ms = ms; }
int TransformQueuesParked() { return g_parked; }

}  // namespace tackywebrtc
