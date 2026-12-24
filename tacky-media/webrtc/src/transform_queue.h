// The queue libwebrtc's video senders put transformed frames on:
// transform_queue.cc.
#ifndef TACKY_MEDIA_WEBRTC_TRANSFORM_QUEUE_H
#define TACKY_MEDIA_WEBRTC_TRANSFORM_QUEUE_H

#include <memory>

#include "api/task_queue/task_queue_factory.h"

namespace tackywebrtc {

// The platform's task queues, that one made safe to delete from its own
// thread. For the engine's Environment.
std::unique_ptr<webrtc::TaskQueueFactory> TransformQueueFactory();

// Waits (five seconds at most) until no such queue runs a task, and ends
// the threads of those that were deleted from themselves. Once every pc is
// closed and the engine's threads are gone, before the library may be
// unloaded.
void TransformQueuesEnd();

// For tests (test_hooks.h): every task of such a queue runs this much late.
void TransformQueueLate(int ms);
// How many were deleted from their own thread since the process started.
int TransformQueuesParked();

}  // namespace tackywebrtc

#endif
