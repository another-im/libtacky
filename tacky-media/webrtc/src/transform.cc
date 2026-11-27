// tacky_media_set_frame_transform over libwebrtc's encoded-frame seam
// (FrameTransformerInterface, the one insertable streams use): one
// transformer per sender and per receiver of a pc, each handing every
// frame to the pc's slot, which holds the caller's function and context.
// The slot's lock is held across the call, so a set or clear (and the pc's
// close) returns only once no call of the old function is running.
#include "backend.h"
#include "transform.h"

#include <cctype>
#include <cstring>
#include <map>
#include <variant>
#include <vector>

#include "api/frame_transformer_interface.h"
#include "api/make_ref_counted.h"
#include "rtc_base/logging.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

int CodecOf(const std::string& mime) {
    std::string m;
    for (char c : mime) m.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
    size_t slash = m.find('/');
    std::string name = slash == std::string::npos ? m : m.substr(slash + 1);
    if (name == "opus") return TACKY_MEDIA_CODEC_OPUS;
    if (name == "vp8") return TACKY_MEDIA_CODEC_VP8;
    if (name == "vp9") return TACKY_MEDIA_CODEC_VP9;
    if (name == "h264") return TACKY_MEDIA_CODEC_H264;
    if (name == "av1") return TACKY_MEDIA_CODEC_AV1;
    return TACKY_MEDIA_CODEC_UNKNOWN;
}

class FrameTransform : public FrameTransformerInterface {
 public:
    FrameTransform(std::shared_ptr<TransformSlot> slot, int direction, std::string track)
        : slot_(std::move(slot)), direction_(direction), track_(std::move(track)) {}

    // On the encoder's queue (send) or the receive stream's thread.
    void Transform(std::unique_ptr<TransformableFrameInterface> frame) override {
        if (!Run(frame.get())) return;   // dropped
        scoped_refptr<TransformedFrameCallback> cb = Callback(frame->GetSsrc());
        if (cb != nullptr) cb->OnTransformedFrame(std::move(frame));
    }

    void RegisterTransformedFrameCallback(scoped_refptr<TransformedFrameCallback> cb) override {
        std::lock_guard<std::mutex> guard(cb_mu_);
        cb_ = std::move(cb);
    }
    void RegisterTransformedFrameSinkCallback(scoped_refptr<TransformedFrameCallback> cb,
                                              uint32_t ssrc) override {
        std::lock_guard<std::mutex> guard(cb_mu_);
        sinks_[ssrc] = std::move(cb);
    }
    void UnregisterTransformedFrameCallback() override {
        std::lock_guard<std::mutex> guard(cb_mu_);
        cb_ = nullptr;
    }
    void UnregisterTransformedFrameSinkCallback(uint32_t ssrc) override {
        std::lock_guard<std::mutex> guard(cb_mu_);
        sinks_.erase(ssrc);
    }

 private:
    scoped_refptr<TransformedFrameCallback> Callback(uint32_t ssrc) {
        std::lock_guard<std::mutex> guard(cb_mu_);
        auto it = sinks_.find(ssrc);
        if (it != sinks_.end()) return it->second;
        if (cb_ != nullptr) return cb_;
        // One sink and another ssrc (a receiver's stream re-keyed): its only one.
        if (sinks_.size() == 1) return sinks_.begin()->second;
        return nullptr;
    }

    // False: the caller's function dropped the frame.
    bool Run(TransformableFrameInterface* frame) {
        std::lock_guard<std::mutex> guard(slot_->mu);
        if (slot_->fn == nullptr) return true;
        std::span<const uint8_t> data = frame->GetData();
        std::string mime = frame->GetMimeType();
        tacky_media_frame f;
        memset(&f, 0, sizeof(f));
        f.abi = TACKY_MEDIA_FRAME_ABI;
        const bool video = mime.compare(0, 6, "video/") == 0;
        f.kind = video ? TACKY_MEDIA_VIDEO : TACKY_MEDIA_AUDIO;
        f.codec = CodecOf(mime);
        // An audio frame whose codec is not one the cryptor knows by name is
        // Opus's: LiveKit's audio is Opus, wrapped as RED (audio/red) when
        // the SFU negotiates redundancy, and a frame of this libwebrtc may
        // name no MIME type at all. Each was dropped as an unknown codec, so
        // every audio frame we sent in an encrypted SFU call was (lane CE,
        // 2026-11-27); the page's glue (anotherim-js worker/web/frames.js)
        // takes them as Opus too, so both ends agree.
        if (f.codec == TACKY_MEDIA_CODEC_UNKNOWN && !video) f.codec = TACKY_MEDIA_CODEC_OPUS;
        f.keyframe = video && static_cast<TransformableVideoFrameInterface*>(frame)->IsKeyFrame() ? 1 : 0;
        f.ssrc = frame->GetSsrc();
        f.rtp_timestamp = std::visit([](auto t) { return t.value; }, frame->GetRtpTimestampInfo());
        f.in = data.data();
        f.in_len = data.size();
        // Per thread: the encoder's queue and each receive stream's thread
        // reach here one frame at a time, and a frame's out is set before
        // the next one starts on that thread.
        thread_local std::vector<uint8_t> out;
        if (out.size() < data.size() + TACKY_MEDIA_FRAME_SLACK) out.resize(data.size() + TACKY_MEDIA_FRAME_SLACK);
        f.out = out.data();
        f.out_cap = out.size();
        int rc = slot_->fn(slot_->ctx, direction_, track_.c_str(), &f);
        if (rc == 1) return true;
        if (rc < 0 || f.out_len > f.out_cap) return false;
        frame->SetData(std::span<const uint8_t>(out.data(), f.out_len));
        return true;
    }

    const std::shared_ptr<TransformSlot> slot_;
    const int direction_;
    const std::string track_;
    std::mutex cb_mu_;
    scoped_refptr<TransformedFrameCallback> cb_;
    std::map<uint32_t, scoped_refptr<TransformedFrameCallback>> sinks_;
};

// The caller's name for the track a sender sends: the handle it was added
// under (or the peer's track id, for a line of the peer's offer we send on).
std::string SenderHandle(Peer* peer, const scoped_refptr<RtpSenderInterface>& sender) {
    auto track = sender->track();
    if (track == nullptr) return "";
    for (const auto& [handle, t] : peer->local_tracks) {
        if (t == track) return handle;
    }
    return track->id();
}

}  // namespace

void TransformInstall(Peer* peer) {
    if (peer->transform == nullptr) return;
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->stopped()) continue;
        auto sender = transceiver->sender();
        // A sender is named by its track, so one with none yet (a line we
        // only receive on) is left for a later install, after it got one.
        std::string handle = sender != nullptr ? SenderHandle(peer, sender) : "";
        if (!handle.empty() && peer->transformed.count(sender.get()) == 0) {
            peer->transformed[sender.get()] = sender;
            sender->SetFrameTransformer(make_ref_counted<FrameTransform>(
                peer->transform, TACKY_MEDIA_FRAME_SEND, handle));
        }
        auto receiver = transceiver->receiver();
        if (receiver != nullptr && receiver->track() != nullptr &&
            peer->transformed.count(receiver.get()) == 0) {
            peer->transformed[receiver.get()] = receiver;
            receiver->SetFrameTransformer(make_ref_counted<FrameTransform>(
                peer->transform, TACKY_MEDIA_FRAME_RECV, receiver->track()->id()));
        }
    }
}

void TransformSet(Peer* peer, tacky_media_frame_transform_fn fn, void* ctx) {
    if (peer->transform == nullptr) {
        if (fn == nullptr) return;
        peer->transform = std::make_shared<TransformSlot>();
    }
    {
        std::lock_guard<std::mutex> guard(peer->transform->mu);
        peer->transform->fn = fn;
        peer->transform->ctx = ctx;
    }
    if (fn != nullptr) TransformInstall(peer);
}

void TransformClear(Peer* peer) {
    if (peer->transform == nullptr) return;
    std::lock_guard<std::mutex> guard(peer->transform->mu);
    peer->transform->fn = nullptr;
    peer->transform->ctx = nullptr;
}

}  // namespace tackywebrtc
