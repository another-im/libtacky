// The frame transform of a pc (tacky_media_set_frame_transform): transform.cc.
#ifndef TACKY_MEDIA_WEBRTC_TRANSFORM_H
#define TACKY_MEDIA_WEBRTC_TRANSFORM_H

#include "tacky_media.h"

#include <mutex>

namespace tackywebrtc {

class Peer;

// The caller's function and context, one per pc, shared by its
// transformers. `mu` is held across every call of fn, and by whoever
// changes it, so a change waits for the call in progress.
struct TransformSlot {
    std::mutex mu;
    tacky_media_frame_transform_fn fn = nullptr;
    void* ctx = nullptr;
};

// fn (NULL: none) for every frame of the pc from now on. Under g_ops.
void TransformSet(Peer* peer, tacky_media_frame_transform_fn fn, void* ctx);
// A transformer on every sender with a track and every receiver the pc has
// and was not given one yet; a no-op on a pc never given a transform. Under
// g_ops, after anything that adds a transceiver or a sender's track.
void TransformInstall(Peer* peer);
// None any more, and none running once it returns: the pc is closing.
void TransformClear(Peer* peer);

}  // namespace tackywebrtc

#endif
