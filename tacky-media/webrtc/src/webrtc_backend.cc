// tacky_media.h over libwebrtc. Every event libwebrtc's threads produce is
// an Item on the backend's queue (src/common.c), delivered by
// tacky_media_poll or the event thread, and every call runs under g_ops.
#include "backend.h"
#include "screen.h"
#include "recv_budget.h"
#include "test_hooks.h"
#include "transform.h"
#include "transform_queue.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <string>

#include "api/audio_options.h"
#include "api/create_modular_peer_connection_factory.h"
#include "api/enable_media_with_defaults.h"
#include "api/environment/environment_factory.h"
#include "api/jsep.h"
#include "api/make_ref_counted.h"
#include "api/set_local_description_observer_interface.h"
#include "api/set_remote_description_observer_interface.h"
#include "api/stats/rtc_stats_collector_callback.h"
#include "api/stats/rtcstats_objects.h"
#include "pc/session_description.h"
#include "rtc_base/event.h"
#include "rtc_base/message_digest.h"
#include "rtc_base/rtc_certificate.h"
#include "rtc_base/rtc_certificate_generator.h"
#include "rtc_base/ssl_fingerprint.h"
#include "rtc_base/ssl_identity.h"
#include "rtc_base/logging.h"

extern "C" {
#include "framestream.h"
}

namespace tackywebrtc {

std::mutex g_ops;

// Never destroyed: a host that exits with a backend open (or another
// library's thread still in libwebrtc) would have the engine's threads,
// factory and device module torn down by the static destructors under the
// threads still running in them. tacky_media_close stops it; at exit the
// process goes with it as it is. So with every static a libwebrtc thread
// reaches: the registry here, the camera (video.cc), the log sink
// (logging.cc).
Engine* E() {
    static Engine* engine = new Engine;
    return engine;
}

namespace {
using namespace webrtc;

// The registry: the tag every event of a pc or preview is addressed by, to
// the pc. libwebrtc calls back on its own threads, and some callbacks come
// after the pc closed (a SetLocalDescription that completes with an error,
// a send's completion), even after its backend was closed while another
// keeps the engine going; a tag leaves the registry before its pc is torn
// down, so what comes later finds nothing and is dropped.
std::mutex g_reg_mu;
std::map<uint64_t, tacky_media_pc*>& g_reg = *new std::map<uint64_t, tacky_media_pc*>;   // never destroyed (E())
uint64_t g_reg_next = 1;

uint64_t RegAdd(tacky_media_pc* pc) {
    std::lock_guard<std::mutex> guard(g_reg_mu);
    pc->tag = g_reg_next++;
    g_reg[pc->tag] = pc;
    return pc->tag;
}

void RegDel(uint64_t tag) {
    std::lock_guard<std::mutex> guard(g_reg_mu);
    g_reg.erase(tag);
}

// The receive cap every new pc's budget takes (RecvBudget::kDefaultCap);
// tacky_media_test_recv_cap lowers it so a test can reach it on loopback.
std::atomic<uint64_t> g_recv_cap{RecvBudget::kDefaultCap};

std::unique_ptr<Item> NewItem(tacky_media_event_type type) {
    return std::make_unique<Item>(type);
}

void EmitData(uint64_t tag, const uint8_t* data, size_t size,
              std::shared_ptr<RecvBudget> budget, uint64_t charge) {
    auto it = NewItem(TACKY_MEDIA_EV_DATA_MESSAGE);
    const char* bytes = it->Keep(std::string(reinterpret_cast<const char*>(data), size));
    it->ev.u.data_message.bytes = reinterpret_cast<const uint8_t*>(bytes);
    it->ev.u.data_message.size = size;
    it->budget = std::move(budget);
    it->charge = charge;
    Emit(tag, std::move(it));
}

void EmitDataChannel(uint64_t tag, tacky_media_data_state state, const std::string& label) {
    auto it = NewItem(TACKY_MEDIA_EV_DATA_CHANNEL);
    it->ev.u.data_channel.state = state;
    it->ev.u.data_channel.label = it->Keep(label);
    Emit(tag, std::move(it));
}

// Keeps the peer connection alive until the callback: tacky_media_close_peer
// may drop its reference while this is pending. Not past it, though:
// libwebrtc calls this from inside the pc's own operation chain and lets go
// of the observer on the way out, so were conn_ the pc's last reference by
// then, the pc would be destroyed inside its own callback. Let go of in a
// task of its own on the signaling thread instead (StopEngine runs what is
// posted before the thread goes).
class LocalObs : public SetLocalDescriptionObserverInterface {
 public:
    LocalObs(uint64_t tag, scoped_refptr<PeerConnectionInterface> conn)
        : tag_(tag), conn_(std::move(conn)) {}
    void OnSetLocalDescriptionComplete(RTCError error) override {
        Complete(std::move(error));
        if (Thread* t = Thread::Current()) t->PostTask([c = std::move(conn_)] {});
    }
 private:
    void Complete(RTCError error) {
        if (!error.ok()) {
            EmitError(tag_, "setLocalDescription", error.message(), true);
            return;
        }
        const SessionDescriptionInterface* desc = conn_->local_description();
        if (desc == nullptr) return;
        std::string sdp;
        desc->ToString(&sdp);
        auto it = NewItem(TACKY_MEDIA_EV_LOCAL_DESCRIPTION);
        it->ev.u.local_description.sdp = it->Keep(std::move(sdp));
        it->ev.u.local_description.sdp_type = SdpTypeToString(desc->GetType());
        Emit(tag_, std::move(it));
    }
    uint64_t tag_;
    scoped_refptr<PeerConnectionInterface> conn_;
};

class RemoteObs : public SetRemoteDescriptionObserverInterface {
 public:
    RemoteObs(uint64_t tag, SdpType type) : tag_(tag), type_(type) {}
    void OnSetRemoteDescriptionComplete(RTCError error) override {
        ok = error.ok();
        if (!ok) EmitError(tag_, "setRemoteDescription", error.message(), true,
                           TACKY_MEDIA_DEVICE_NONE, SdpTypeToString(type_));
        done.Set();
    }
    bool ok = false;
    Event done;
 private:
    uint64_t tag_;
    SdpType type_;
};

}  // namespace

// Events

void Emit(uint64_t tag, std::unique_ptr<Item> it) {
    std::lock_guard<std::mutex> guard(g_reg_mu);
    auto found = g_reg.find(tag);
    if (found == g_reg.end()) return;
    tacky_media_pc* pc = found->second;
    // One dataLow waiting is as good as several (tacky_media.h: coalesced).
    if (it->ev.type == TACKY_MEDIA_EV_DATA_LOW && pc->low_queued.exchange(true)) return;
    it->pc = pc;
    it->ev.pc = pc->id.c_str();
    it->ev.peer = pc->preview ? nullptr : pc;
    it->ev.pc_user = pc->user;
    arq_push(&pc->b->q, it.release());
}

void EmitError(uint64_t tag, const char* op, const std::string& reason, bool fatal,
               tacky_media_device_kind kind, const char* sdp_type) {
    auto it = NewItem(TACKY_MEDIA_EV_ERROR);
    it->ev.u.error.op = op;
    it->ev.u.error.reason = it->Keep(Redact(reason));
    it->ev.u.error.fatal = fatal ? 1 : 0;
    it->ev.u.error.kind = kind;
    it->ev.u.error.sdp_type = sdp_type;
    Emit(tag, std::move(it));
}

void EmitFallback(uint64_t tag, tacky_media_device_kind kind, const std::string& id,
                  const std::string& reason) {
    auto it = NewItem(TACKY_MEDIA_EV_DEVICE_FALLBACK);
    it->ev.u.device_fallback.kind = kind;
    it->ev.u.device_fallback.id = it->Keep(id);
    it->ev.u.device_fallback.reason = it->Keep(reason);
    Emit(tag, std::move(it));
}

void EmitScreenLost(uint64_t tag, const std::string& reason) {
    uint32_t abi = 0;
    {
        std::lock_guard<std::mutex> guard(g_reg_mu);
        auto found = g_reg.find(tag);
        if (found == g_reg.end()) return;
        abi = found->second->b->cfg.abi;
    }
    if ((abi & 0xffffu) < 4) {
        EmitError(tag, "attachVideoSender", reason, false);
        return;
    }
    auto it = NewItem(TACKY_MEDIA_EV_DEVICE_LOST);
    it->ev.u.device_lost.kind = TACKY_MEDIA_DEVICE_CAMERA;
    it->ev.u.device_lost.id = it->Keep(TACKY_MEDIA_SCREEN_DEVICE);
    it->ev.u.device_lost.reason = it->Keep(reason);
    Emit(tag, std::move(it));
}

void EmitVideoChannel(uint64_t tag, const std::string& track, tacky_media_video_direction dir,
                      const std::string& mid, const char* stream) {
    auto it = NewItem(TACKY_MEDIA_EV_VIDEO_CHANNEL);
    it->ev.u.video_channel.track = it->Keep(track);
    it->ev.u.video_channel.direction = dir;
    it->ev.u.video_channel.mid = it->Keep(mid);
    it->ev.u.video_channel.channel.kind = TACKY_MEDIA_CHANNEL_STREAM;
    it->ev.u.video_channel.channel.name = it->Keep(stream);
    Emit(tag, std::move(it));
}

void EmitDataLow(uint64_t tag) { Emit(tag, NewItem(TACKY_MEDIA_EV_DATA_LOW)); }

// One observer per channel. libwebrtc calls it on the signaling thread
// (OnMessage stays there too: IsOkToCallOnTheNetworkThread is left false);
// everything here queues through Emit. Each callback first asks whether it
// is still the peer's current observer: a channel that lost a glare (see
// SetChannel) can still deliver its close, and one whose registration
// crossed a replacement must say nothing for it.
class ChannelObs : public DataChannelObserver {
 public:
    ChannelObs(Peer* peer, scoped_refptr<DataChannelInterface> channel)
        : peer_(peer), channel_(std::move(channel)), budget_(peer->recv_budget()) {}

    void OnStateChange() override {
        if (!peer_->IsCurrentObserver(this)) return;
        DataChannelInterface::DataState s = channel_->state();
        if (s == DataChannelInterface::kOpen) {
            // Once: Peer::SetChannel asks too, for a channel open by the
            // time it registers, and libwebrtc may have told the same
            // observer of that open meanwhile.
            if (open_said_.exchange(true)) return;
            EmitDataChannel(peer_->tag(), TACKY_MEDIA_DATA_OPEN, channel_->label());
            // Once right after open, so a sender waiting for room is released.
            peer_->data_above = false;
            EmitDataLow(peer_->tag());
        } else if (s == DataChannelInterface::kClosed) {
            EmitDataChannel(peer_->tag(), TACKY_MEDIA_DATA_CLOSED, channel_->label());
        }
    }

    // Every message is copied to the backend's queue and counted against the
    // pc's budget until the host has had it (recv_budget.h says why the
    // cap closes the channel rather than pausing or dropping). The message
    // that goes over is not queued: the fatal error follows the ones already
    // queued, so the host sees an unbroken prefix of the stream and then the
    // failure, never a hole. The close is posted rather than called from
    // inside libwebrtc's delivery; what still arrives before it is refused.
    void OnMessage(const DataBuffer& buffer) override {
        if (!peer_->IsCurrentObserver(this)) return;
        const size_t size = buffer.data.size();
        switch (budget_->Add(size)) {
            case RecvBudget::Verdict::kQueue:
                EmitData(peer_->tag(), buffer.data.data(), size, budget_, RecvBudget::Charge(size));
                return;
            case RecvBudget::Verdict::kTrip:
                EmitError(peer_->tag(), "dataChannel",
                          "receive queue over " + std::to_string(budget_->cap()) +
                              " bytes: the host is not reading the data channel",
                          true);
                E()->signaling->PostTask([c = channel_] { c->Close(); });
                return;
            case RecvBudget::Verdict::kRefuse:
                return;
        }
    }

    // Called as sends complete. A drop below the mark after a send that left
    // the buffer above it is the one dataLow the contract asks for.
    void OnBufferedAmountChange(uint64_t) override {
        if (!peer_->IsCurrentObserver(this)) return;
        if (peer_->data_above.load() && channel_->buffered_amount() < DATA_LOW_MARK &&
            peer_->data_above.exchange(false)) {
            EmitDataLow(peer_->tag());
        }
    }

 private:
    Peer* peer_;
    scoped_refptr<DataChannelInterface> channel_;
    std::shared_ptr<RecvBudget> budget_;
    std::atomic<bool> open_said_{false};
};

namespace {

// The glare rule. Both sides may open a channel before the descriptions are
// exchanged (tacky_media.h has only the initiator open one, but nothing
// stops the other end); each side then holds one of its own and gets the
// peer's through OnDataChannel, and whatever each keeps, the two must keep
// the same one. The SCTP stream id is what both see alike -- the DTLS client
// takes the even ids, the server the odd -- so the lower id wins. An id not
// yet assigned loses to one that is; a channel already closing or closed
// never wins (a new transfer's channel replaces the last one's); with
// nothing to judge by, the newer one wins, as before.
bool IncomingWins(int incoming_id, int current_id,
                  DataChannelInterface::DataState current_state) {
    if (current_state == DataChannelInterface::kClosing ||
        current_state == DataChannelInterface::kClosed) return true;
    if (incoming_id < 0) return current_id < 0;
    if (current_id < 0) return true;
    return incoming_id < current_id;
}

}  // namespace

Peer::Peer(uint64_t tag, std::string handle, bool data)
    : tag_(tag), handle_(std::move(handle)), data_(data),
      recv_budget_(std::make_shared<RecvBudget>(g_recv_cap.load())) {}

Peer::~Peer() {
    DropChannel();
    VideoClosePeer(this);
}

// Called by the op (OpenDataChannel) and on the signaling thread
// (OnDataChannel). Every DataChannelInterface call here -- id(), state(),
// RegisterObserver, UnregisterObserver, Close -- is a proxy that blocks until
// the signaling thread runs it, and the signaling thread takes channel_mu_ on
// its way in through OnDataChannel: holding the mutex across any of them was
// a lock-order inversion (review 2026-09-28 M2, the shape of the rtc binding's
// 2026-09-25 H1), a hang of the whole client when a peer's channel arrived
// while ours was being registered. So the mutex covers only the swap, the
// registration happens with nothing held, and the registrant looks again
// afterwards: if the other thread replaced it in between, it lost and
// unregisters itself. The observer is shared so that a loser still mid-
// registration keeps its own alive until then; the winner never frees it.
void Peer::SetChannel(scoped_refptr<DataChannelInterface> channel) {
    const int incoming_id = channel->id();
    auto obs = std::make_shared<ChannelObs>(this, channel);
    scoped_refptr<DataChannelInterface> old;
    std::shared_ptr<ChannelObs> old_obs;
    bool won = false;
    for (;;) {
        scoped_refptr<DataChannelInterface> current = Channel();
        int current_id = -1;
        DataChannelInterface::DataState current_state = DataChannelInterface::kConnecting;
        if (current != nullptr) {
            current_id = current->id();
            current_state = current->state();
        }
        std::lock_guard<std::mutex> guard(channel_mu_);
        if (channel_ != current) continue;  // replaced while we asked: judge again
        if (current != nullptr && !IncomingWins(incoming_id, current_id, current_state)) break;
        old = std::move(channel_);
        old_obs = std::move(channel_obs_);
        channel_ = channel;
        channel_obs_ = obs;
        won = true;
        break;
    }
    if (!won) {
        // The one we hold loses the glare: never registered, closed quietly.
        channel->Close();
        return;
    }
    // The channel this one replaces is closed quietly (a peer that opened one
    // of its own after ours, or the last transfer's). Unregister before its
    // observer may die: the proxy blocks until the signaling thread let go.
    if (old != nullptr) {
        old->UnregisterObserver();
        old->Close();
    }
    old_obs.reset();
    channel->RegisterObserver(obs.get());
    if (!IsCurrentObserver(obs.get())) {
        // Replaced while registering (the peer's channel came through
        // OnDataChannel on the other thread and won): the winner closed this
        // channel already; the registration must not outlive the observer.
        channel->UnregisterObserver();
        channel->Close();
        return;
    }
    // The channel may already be open by the time an observer is registered
    // (the peer's channel arrives open on some paths); say so once.
    if (channel->state() == DataChannelInterface::kOpen) {
        obs->OnStateChange();
    }
}

bool Peer::IsCurrentObserver(const ChannelObs* obs) const {
    std::lock_guard<std::mutex> guard(channel_mu_);
    return channel_obs_.get() == obs;
}

scoped_refptr<DataChannelInterface> Peer::Channel() const {
    std::lock_guard<std::mutex> guard(channel_mu_);
    return channel_;
}

void Peer::DropChannel() {
    scoped_refptr<DataChannelInterface> c;
    std::shared_ptr<ChannelObs> obs;
    {
        std::lock_guard<std::mutex> guard(channel_mu_);
        c = std::move(channel_);
        obs = std::move(channel_obs_);
    }
    if (c != nullptr) {
        // Unregister before the observer dies: the proxy blocks until the
        // signaling thread has let go of it.
        c->UnregisterObserver();
        c->Close();
    }
}

// The peer's channel (signaling thread). A pc that was not made for data (a
// call's) refuses it: closed at once, never registered, so nothing of it is
// queued for a host that reads no data channel on that pc.
void Peer::OnDataChannel(scoped_refptr<DataChannelInterface> channel) {
    if (!data_) {
        RTC_LOG(LS_WARNING) << "pc " << handle_ << ": a peer's data channel on a pc that is not a data pc: closed";
        channel->Close();
        return;
    }
    SetChannel(std::move(channel));
}

namespace {

// Under remote_mu_: the source volume is set under the same lock the gain is
// kept by, so a track arriving while the gain changes gets the newer one.
void ApplyRemoteGain(MediaStreamTrackInterface* track, double gain) {
    if (gain < 0.0 || track->kind() != MediaStreamTrackInterface::kAudioKind) return;
    auto* audio = static_cast<AudioTrackInterface*>(track);
    if (audio->GetSource() != nullptr) audio->GetSource()->SetVolume(gain);
}

}  // namespace

void Peer::AddRemoteTrack(scoped_refptr<MediaStreamTrackInterface> track) {
    std::lock_guard<std::mutex> guard(remote_mu_);
    ApplyRemoteGain(track.get(), remote_gain_);
    remote_tracks_[track->id()] = std::move(track);
}

void Peer::SetRemoteAudioGain(double gain) {
    std::lock_guard<std::mutex> guard(remote_mu_);
    remote_gain_ = gain;
    for (const auto& [id, track] : remote_tracks_) ApplyRemoteGain(track.get(), gain);
}

scoped_refptr<MediaStreamTrackInterface> Peer::FindRemoteTrack(const std::string& id) const {
    std::lock_guard<std::mutex> guard(remote_mu_);
    auto it = remote_tracks_.find(id);
    return it == remote_tracks_.end() ? nullptr : it->second;
}

std::vector<scoped_refptr<MediaStreamTrackInterface>> Peer::RemoteTracks() const {
    std::lock_guard<std::mutex> guard(remote_mu_);
    std::vector<scoped_refptr<MediaStreamTrackInterface>> out;
    out.reserve(remote_tracks_.size());
    for (const auto& [id, track] : remote_tracks_) out.push_back(track);
    return out;
}

// Peer connection observer. libwebrtc's states are tacky_media.h's value for
// value (new connecting connected disconnected failed closed; new gathering
// complete).

void Peer::OnIceGatheringChange(PeerConnectionInterface::IceGatheringState s) {
    auto it = NewItem(TACKY_MEDIA_EV_GATHERING_STATE);
    it->ev.u.gathering_state.state = static_cast<tacky_media_gathering_state>(s);
    Emit(tag_, std::move(it));
}

void Peer::OnConnectionChange(PeerConnectionInterface::PeerConnectionState s) {
    auto it = NewItem(TACKY_MEDIA_EV_CONNECTION_STATE);
    it->ev.u.connection_state.state = static_cast<tacky_media_connection_state>(s);
    Emit(tag_, std::move(it));
}

void Peer::OnIceCandidate(const IceCandidate* c) {
    std::string mid = c->sdp_mid();
    if (mid.empty()) mid = "0";
    auto it = NewItem(TACKY_MEDIA_EV_ICE_CANDIDATE);
    it->ev.u.ice_candidate.candidate = it->Keep(c->ToString());
    it->ev.u.ice_candidate.mid = it->Keep(mid);
    Emit(tag_, std::move(it));
}

namespace {
void EmitTrack(uint64_t tag, const RtpTransceiverInterface& transceiver,
               const MediaStreamTrackInterface& track) {
    auto it = NewItem(TACKY_MEDIA_EV_TRACK);
    it->ev.u.track.track = it->Keep(track.id());
    it->ev.u.track.kind = track.kind() == MediaStreamTrackInterface::kVideoKind
                              ? TACKY_MEDIA_VIDEO : TACKY_MEDIA_AUDIO;
    it->ev.u.track.mid = it->Keep(transceiver.mid().value_or(""));
    Emit(tag, std::move(it));
}
}  // namespace

// Peer tracks are named by libwebrtc's track id.
void Peer::OnTrack(scoped_refptr<RtpTransceiverInterface> transceiver) {
    auto receiver = transceiver->receiver();
    if (receiver == nullptr || receiver->track() == nullptr) return;
    auto track = receiver->track();
    AddRemoteTrack(track);
    EmitTrack(tag_, *transceiver, *track);
}

namespace {

// ICE servers

int HexValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

std::string PercentDecode(const std::string& in) {
    std::string out;
    for (size_t i = 0; i < in.size(); i++) {
        if (in[i] == '%' && i + 2 < in.size() && HexValue(in[i + 1]) >= 0 &&
            HexValue(in[i + 2]) >= 0) {
            out.push_back(static_cast<char>(HexValue(in[i + 1]) * 16 + HexValue(in[i + 2])));
            i += 2;
        } else {
            out.push_back(in[i]);
        }
    }
    return out;
}

// turn:user:pass@host:port, percent-encoded; libwebrtc wants the credentials as fields.
PeerConnectionInterface::IceServer ParseIceServer(const std::string& url) {
    PeerConnectionInterface::IceServer server;
    size_t colon = url.find(':');
    size_t at = url.rfind('@');
    if (colon == std::string::npos || at == std::string::npos || at < colon) {
        server.urls.push_back(url);
        return server;
    }
    std::string userinfo = url.substr(colon + 1, at - colon - 1);
    size_t split = userinfo.find(':');
    server.username = PercentDecode(userinfo.substr(0, split));
    if (split != std::string::npos) server.password = PercentDecode(userinfo.substr(split + 1));
    server.urls.push_back(url.substr(0, colon + 1) + url.substr(at + 1));
    return server;
}

// Audio has no periodic stats in libwebrtc's log, yet its delay is what lip
// sync holds video back to. Every 10 s, one line per peer for incoming audio,
// averaged over the interval, and one for the device's playout delay.
constexpr int kAudioStatsMs = 10000;

struct AudioTotals {
    double jb_delay = 0, jb_target = 0;
    uint64_t emitted = 0, samples = 0, concealed = 0, inserted = 0, removed = 0;
    int32_t lost = 0;
};

class AudioStatsCb : public RTCStatsCollectorCallback {
 public:
    AudioStatsCb(uint64_t tag, std::string handle) : tag_(tag), handle_(std::move(handle)) {}

    // Signaling thread, as is every GetStats callback, so Prev needs no lock.
    void OnStatsDelivered(const scoped_refptr<const RTCStatsReport>& report) override {
        for (auto* s : report->GetStatsOfType<RTCInboundRtpStreamStats>()) {
            if (s->kind.value_or("") != "audio") continue;
            AudioTotals now;
            now.jb_delay = s->jitter_buffer_delay.value_or(0);
            now.jb_target = s->jitter_buffer_target_delay.value_or(0);
            now.emitted = s->jitter_buffer_emitted_count.value_or(0);
            now.samples = s->total_samples_received.value_or(0);
            now.concealed = s->concealed_samples.value_or(0);
            now.inserted = s->inserted_samples_for_deceleration.value_or(0);
            now.removed = s->removed_samples_for_acceleration.value_or(0);
            now.lost = s->packets_lost.value_or(0);
            AudioTotals& was = Prev()[{tag_, s->ssrc.value_or(0)}];
            double emitted = double(now.emitted - was.emitted);
            double samples = double(now.samples - was.samples);
            RTC_LOG(LS_INFO) << "audio in " << handle_ << " ssrc " << s->ssrc.value_or(0)
                             << ": jitter buffer " << Ms(now.jb_delay - was.jb_delay, emitted)
                             << " ms (target " << Ms(now.jb_target - was.jb_target, emitted)
                             << " ms), jitter " << int(s->jitter.value_or(0) * 1000)
                             << " ms, lost " << now.lost - was.lost << ", concealed "
                             << Pct(now.concealed - was.concealed, samples) << "%, stretched "
                             << Pct(now.inserted - was.inserted, samples) << "%, squeezed "
                             << Pct(now.removed - was.removed, samples) << "%";
            was = now;
        }
    }

    static void Forget(uint64_t tag) {
        auto& prev = Prev();
        prev.erase(prev.lower_bound({tag, 0}), prev.lower_bound({tag + 1, 0}));
    }

 private:
    // On the signaling thread, which may outlive the statics: never
    // destroyed (E()).
    static std::map<std::pair<uint64_t, uint32_t>, AudioTotals>& Prev() {
        static auto* prev = new std::map<std::pair<uint64_t, uint32_t>, AudioTotals>;
        return *prev;
    }
    static int Ms(double seconds, double n) { return n > 0 ? int(seconds / n * 1000) : 0; }
    static double Pct(uint64_t part, double whole) {
        return whole > 0 ? int(part / whole * 1000) / 10.0 : 0;
    }

    uint64_t tag_;
    std::string handle_;
};

// On the signaling thread: the device module's side stopped by itself and a
// first restart did not bring it back (audio_watch.cc). The module is the
// process's, so every pc with audio hears it: deviceLost (ABI 1.1), or an
// older caller's advisory `error op attachAudio`. The watch goes on
// restarting it; nothing for the caller to do but tell the user. g_ops is
// only tried, as in AudioStatsTick, and the try made again shortly.
// `fallback`: a picked device the sound server came back without,
// deviceFallback.
void EmitAudio(bool capture, const std::string& id, const std::string& why, bool fallback) {
    Engine* e = E();
    std::unique_lock<std::mutex> ops(g_ops, std::try_to_lock);
    if (!ops.owns_lock()) {
        TaskQueueBase::Current()->PostDelayedTask(
            [capture, id, why, fallback] { EmitAudio(capture, id, why, fallback); },
            TimeDelta::Millis(50));
        return;
    }
    auto kind = capture ? TACKY_MEDIA_DEVICE_CAPTURE : TACKY_MEDIA_DEVICE_PLAYBACK;
    RTC_LOG(LS_WARNING) << "tacky-media: " << why;
    for (tacky_media_backend* b : e->backends) {
        for (auto& pc : b->pcs) {
            if (pc->closed || pc->preview || !pc->audio) continue;
            if (fallback) {
                EmitFallback(pc->tag, kind, id, why);
                continue;
            }
            if ((b->cfg.abi & 0xffffu) < 1) {
                EmitError(pc->tag, "attachAudio", why, false, kind);
                continue;
            }
            auto it = NewItem(TACKY_MEDIA_EV_DEVICE_LOST);
            it->ev.u.device_lost.kind = kind;
            it->ev.u.device_lost.id = it->Keep(id);
            it->ev.u.device_lost.reason = it->Keep(why);
            Emit(pc->tag, std::move(it));
        }
    }
}

// On the signaling thread. g_ops is only tried: an op holding it may be
// waiting on this very thread (BlockingCall), and a tick skipped is no loss.
void AudioStatsTick() {
    Engine* e = E();
    std::unique_lock<std::mutex> ops(g_ops, std::try_to_lock);
    if (ops.owns_lock()) {
        for (tacky_media_backend* b : e->backends) {
            for (auto& pc : b->pcs) {
                if (pc->closed || pc->preview) continue;
                pc->peer->pc()->GetStats(make_ref_counted<AudioStatsCb>(pc->tag, pc->id).get());
            }
        }
        // Posted, not blocking: a device that stalls the worker must not stall us.
        if (e->live != 0 && e->adm != nullptr) {
            e->worker->PostTask([adm = e->adm] {
                uint16_t ms = 0;
                if (adm->Playing() && adm->PlayoutDelay(&ms) == 0) {
                    RTC_LOG(LS_INFO) << "audio playout: device delay " << ms << " ms";
                }
            });
        }
    }
    // Not e->signaling: StopEngine empties that before it waits for this
    // thread, and a tick running then found none.
    TaskQueueBase::Current()->PostDelayedTask(AudioStatsTick, TimeDelta::Millis(kAudioStatsMs));
}

// libwebrtc terminates the device module when its last peer connection goes,
// and the PulseAudio one cannot be initialised again: its threads quit at once
// and every start waits out a 10 s timeout. A factory keeps one module for
// life, so tacky_media_create_peer builds a new pair when the old module is spent.
bool MakeFactory() {
    Engine* e = E();
    PeerConnectionFactoryDependencies deps;
    deps.network_thread = e->network.get();
    deps.worker_thread = e->worker.get();
    deps.signaling_thread = e->signaling.get();
    deps.env = CreateEnvironment(TransformQueueFactory());
    Environment env = *deps.env;
    Thread* signaling = e->signaling.get();
    e->adm = e->worker->BlockingCall([&] {
        auto server = std::make_shared<SoundServer>();
        bool no_device = false;
        scoped_refptr<AudioDeviceModule> adm = CreateAdm(env, server, &no_device);
        E()->no_audio_device = no_device;
#if !defined(WEBRTC_ANDROID)
        // A platform module (or the rigs' null one) watched: a side that
        // stops by itself is started again (audio_watch.cc). The dummy too
        // when a sound server is only away: it may come back in the call.
        if (adm != nullptr && (!no_device || server->gone)) {
            adm = WatchAdm(adm, env, server,
                           [signaling](bool capture, const std::string& id, const std::string& why,
                                       bool fallback) {
                signaling->PostTask([capture, id, why, fallback] { EmitAudio(capture, id, why, fallback); });
            });
        }
#endif
        return adm;
    });
    if (e->adm != nullptr) e->adm_made++;
    deps.adm = e->adm;
    deps.audio_frame_processor = AudioGateProcessor();
    EnableMediaWithDefaults(deps);
    e->factory = CreateModularPeerConnectionFactory(std::move(deps));
    return e->factory != nullptr;
}

// The factory and its device module dropped, the module's watch stopped
// (no tick after this): the last pc is closed, or none was made. The module
// itself goes with the factory's last reference, which a closed pc's
// libwebrtc objects may hold a little longer; libwebrtc terminates it then.
// Under g_ops.
void DropFactory() {
    Engine* e = E();
    if (e->adm != nullptr) e->worker->BlockingCall([] { AudioWatchStop(); });
    e->factory = nullptr;
    e->adm = nullptr;
    e->no_audio_device = false;
}

// Once every pc is closed.
void StopEngine() {
    Engine* e = E();
    VideoCloseAll();
    // What the signaling thread has queued runs first: a LocalObs's
    // release of its pc among it.
    if (e->factory != nullptr) e->signaling->BlockingCall([] {});
    DropFactory();
    e->signaling.reset();
    e->worker.reset();
    e->network.reset();
    // No thread of the library is left after this: a caller may unload it.
    TransformQueuesEnd();
}

bool StartEngine() {
    Engine* e = E();
    e->network = Thread::CreateWithSocketServer();
    e->worker = Thread::Create();
    e->signaling = Thread::Create();
    // No factory yet: no device module until a pc is made (Engine).
    if (!e->network->Start() || !e->worker->Start() || !e->signaling->Start()) {
        RTC_LOG(LS_ERROR) << "the webrtc engine did not start";
        StopEngine();
        return false;
    }
    e->signaling->PostDelayedTask(AudioStatsTick, TimeDelta::Millis(kAudioStatsMs));
    return true;
}

// A transceiver from the peer's offer is sent on instead of adding one.
bool AudioAddTrack(Peer* peer, const std::string& track,
                   scoped_refptr<RtpTransceiverInterface> transceiver, std::string* err) {
    Engine* e = E();
    auto source = e->factory->CreateAudioSource(AudioOptions());
    // The peer's track already has that id.
    auto audio = e->factory->CreateAudioTrack(
        transceiver != nullptr ? "tacky-audio" : track, source.get());
    // Muted or on hold, a new line's microphone is too.
    audio->set_enabled(!peer->capture_muted);
    if (transceiver != nullptr) {
        if (!transceiver->sender()->SetTrack(audio.get())) {
            *err = "audio track could not be set";
            return false;
        }
        transceiver->sender()->SetStreams({"tacky"});
        RTCError rc = transceiver->SetDirectionWithError(RtpTransceiverDirection::kSendRecv);
        if (!rc.ok()) {
            *err = rc.message();
            return false;
        }
    } else {
        auto sender = peer->pc()->AddTrack(audio, {"tacky"});
        if (!sender.ok()) {
            *err = sender.error().message();
            return false;
        }
    }
    peer->local_tracks[track] = audio;
    AudioGate(peer);
    return true;
}

// AddTrack makes a sendrecv transceiver; another direction is set on it after.
bool SetDirection(Peer* peer, const std::string& track, tacky_media_direction direction,
                  std::string* err) {
    if (direction == TACKY_MEDIA_SENDRECV) return true;
    static const RtpTransceiverDirection dirs[] = {
        RtpTransceiverDirection::kSendRecv, RtpTransceiverDirection::kSendOnly,
        RtpTransceiverDirection::kRecvOnly, RtpTransceiverDirection::kInactive};
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->sender()->track() != peer->local_tracks[track]) continue;
        RTCError e = transceiver->SetDirectionWithError(dirs[direction]);
        if (!e.ok()) *err = e.message();
        return e.ok();
    }
    return true;
}

// An audio track of ours whose line a description stopped (rejected or
// removed in a renegotiation) is no track of the pc's any more, as a video
// one is not (VideoReap). Under g_ops.
void AudioReap(Peer* peer) {
    std::set<const MediaStreamTrackInterface*> live;
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->stopped() || transceiver->stopping()) continue;
        if (auto t = transceiver->sender()->track()) live.insert(t.get());
    }
    for (auto it = peer->local_tracks.begin(); it != peer->local_tracks.end();) {
        if (it->second->kind() == MediaStreamTrackInterface::kAudioKind && live.count(it->second.get()) == 0) {
            RTC_LOG(LS_INFO) << "tacky: audio track " << it->first << " ended by a renegotiation";
            it = peer->local_tracks.erase(it);
        } else {
            ++it;
        }
    }
    AudioGate(peer);
}

// Whether the peer's description lets us send on the line `mid`: a line it
// marks sendonly or inactive only brings its media (TACKY_MEDIA_CAP_RECVONLY_OFFER).
bool PeerTakes(Peer* peer, const std::string& mid) {
    const SessionDescriptionInterface* remote = peer->pc()->remote_description();
    if (remote == nullptr || remote->description() == nullptr) return true;
    const MediaContentDescription* line = remote->description()->GetContentDescriptionByName(mid);
    if (line == nullptr) return true;
    return line->direction() == RtpTransceiverDirection::kSendRecv ||
           line->direction() == RtpTransceiverDirection::kRecvOnly;
}

bool PeerSends(Peer* peer, const std::string& mid) {
    const SessionDescriptionInterface* remote = peer->pc()->remote_description();
    if (remote == nullptr || remote->description() == nullptr) return true;
    const MediaContentDescription* line = remote->description()->GetContentDescriptionByName(mid);
    if (line == nullptr) return true;
    return line->direction() == RtpTransceiverDirection::kSendRecv ||
           line->direction() == RtpTransceiverDirection::kSendOnly;
}

// Transceivers from a peer's offer only receive, and a callee adds no tracks.
// Send on each line the peer takes media on, as libdatachannel does, keyed
// by the peer's track id that the track event carries and attach is called
// with; no video on a pc that has none of ours. A line the peer only sends
// on (an SFU's subscriber offer: one per track it forwards) stays
// receive-only, as does a further video line once one sends our camera
// (one camera per pc): neither is an error.
void SendOnOfferedLines(Peer* peer, bool no_video) {
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->stopped() || transceiver->stopping() ||
            transceiver->sender()->track() != nullptr) {
            continue;
        }
        auto remote = transceiver->receiver()->track();
        if (remote == nullptr) continue;
        if (!PeerTakes(peer, transceiver->mid().value_or(""))) continue;
        bool ok = false;
        std::string err;
        if (remote->kind() == MediaStreamTrackInterface::kVideoKind) {
            if (no_video || VideoSending(peer)) continue;
            ok = VideoAddTrack(peer, remote->id(), transceiver);
            if (!ok) err = "video track could not be created";
        } else if (remote->kind() == MediaStreamTrackInterface::kAudioKind) {
            ok = AudioAddTrack(peer, remote->id(), transceiver, &err);
            // A line the peer only listens on (it has no microphone) brings
            // no OnTrack, and the host opens the call's audio on that.
            if (ok && !PeerSends(peer, transceiver->mid().value_or(""))) {
                EmitTrack(peer->tag(), *transceiver, *remote);
            }
        } else {
            continue;
        }
        if (!ok) {
            EmitError(peer->tag(), "setRemoteDescription",
                      "no " + remote->kind() + " sent on " +
                          transceiver->mid().value_or("?") + ": " + err,
                      false);
        }
    }
}

std::string Lower(const std::string& s) {
    std::string out;
    for (char c : s) out.push_back(c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c);
    return out;
}

// The codec order of tacky_media_set_codec_preference on every transceiver
// of a kind that has one: its names first, in order, then the others as
// libwebrtc has them (rtx, red and fec among them). Under g_ops.
void ApplyCodecPrefs(Peer* peer) {
    if (peer->codec_prefs.empty()) return;
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->stopped() || transceiver->stopping()) continue;
        int kind = transceiver->media_type() == MediaType::VIDEO ? TACKY_MEDIA_VIDEO : TACKY_MEDIA_AUDIO;
        auto pref = peer->codec_prefs.find(kind);
        if (pref == peer->codec_prefs.end()) continue;
        std::vector<RtpCodecCapability> order;
        if (!pref->second.empty()) {
            RtpCapabilities caps = E()->factory->GetRtpReceiverCapabilities(transceiver->media_type());
            std::vector<bool> taken(caps.codecs.size(), false);
            for (const std::string& name : pref->second) {
                for (size_t i = 0; i < caps.codecs.size(); i++) {
                    if (!taken[i] && Lower(caps.codecs[i].name) == name) {
                        order.push_back(caps.codecs[i]);
                        taken[i] = true;
                    }
                }
            }
            for (size_t i = 0; i < caps.codecs.size(); i++) {
                if (!taken[i]) order.push_back(caps.codecs[i]);
            }
        }
        RTCError e = transceiver->SetCodecPreferences(order);
        if (!e.ok()) {
            EmitError(peer->tag(), "setCodecPreference",
                      std::string("on ") + transceiver->mid().value_or("a new line") + ": " + e.message(),
                      false);
        }
    }
    // An empty list restored the default once; nothing to keep applying.
    for (auto it = peer->codec_prefs.begin(); it != peer->codec_prefs.end();) {
        it = it->second.empty() ? peer->codec_prefs.erase(it) : std::next(it);
    }
}

void MakeLocalDescription(Peer* peer) {
    peer->pc()->SetLocalDescription(make_ref_counted<LocalObs>(
        peer->tag(), scoped_refptr<PeerConnectionInterface>(peer->pc())));
}

// What tacky_media_pc_stats takes from one GetStats: the RTP counters, the
// audio levels (our capture's media-source, the loudest inbound audio), loss,
// jitter and the round trip (ABI 1.7), the video frames, and the selected
// candidate pair.
class StatsCb : public RTCStatsCollectorCallback {
 public:
    uint64_t sent = 0, received = 0, bytes_sent = 0, bytes_received = 0;
    double level_sent = -1, level_received = -1;
    // -1 until a stream reports one.
    int64_t lost = -1, remote_lost = -1;
    double jitter = -1, rtt = -1, rtcp_rtt = -1;  // seconds
    int64_t frames_sent = -1, frames_received = -1;
    int width = 0, height = 0;
    double fps = 0;
    std::string local, remote, local_address, remote_address;
    Event done;

    void OnStatsDelivered(const scoped_refptr<const RTCStatsReport>& report) override {
        for (auto* s : report->GetStatsOfType<RTCOutboundRtpStreamStats>()) {
            sent += s->packets_sent.value_or(0);
            bytes_sent += s->bytes_sent.value_or(0);
            if (s->kind.value_or("") == "video" && s->frames_encoded.has_value())
                frames_sent = std::max<int64_t>(frames_sent, 0) + *s->frames_encoded;
        }
        for (auto* s : report->GetStatsOfType<RTCInboundRtpStreamStats>()) {
            received += s->packets_received.value_or(0);
            bytes_received += s->bytes_received.value_or(0);
            if (s->packets_lost.has_value())
                lost = std::max<int64_t>(lost, 0) + std::max<int32_t>(*s->packets_lost, 0);
            if (s->kind.value_or("") == "audio") {
                if (s->audio_level.has_value()) level_received = std::max(level_received, *s->audio_level);
                if (s->jitter.has_value()) jitter = std::max(jitter, *s->jitter);
            } else if (s->kind.value_or("") == "video") {
                if (s->frames_decoded.has_value())
                    frames_received = std::max<int64_t>(frames_received, 0) + *s->frames_decoded;
                // The largest picture the peer sends now: an SFU's or a
                // screen's second track is a smaller one beside it.
                int w = static_cast<int>(s->frame_width.value_or(0));
                int h = static_cast<int>(s->frame_height.value_or(0));
                if (w * h > width * height) {
                    width = w, height = h;
                    fps = s->frames_per_second.value_or(0);
                }
            }
        }
        for (auto* s : report->GetStatsOfType<RTCRemoteInboundRtpStreamStats>()) {
            if (s->packets_lost.has_value())
                remote_lost = std::max<int64_t>(remote_lost, 0) + std::max<int32_t>(*s->packets_lost, 0);
            if (s->round_trip_time.has_value()) rtcp_rtt = std::max(rtcp_rtt, *s->round_trip_time);
        }
        for (auto* s : report->GetStatsOfType<RTCAudioSourceStats>()) {
            if (s->audio_level.has_value()) level_sent = std::max(level_sent, *s->audio_level);
        }
        for (auto* t : report->GetStatsOfType<RTCTransportStats>()) {
            auto* pair = report->GetAs<RTCIceCandidatePairStats>(
                t->selected_candidate_pair_id.value_or(""));
            if (pair == nullptr) continue;
            Describe(report->GetAs<RTCLocalIceCandidateStats>(pair->local_candidate_id.value_or("")),
                     &local, &local_address);
            Describe(report->GetAs<RTCRemoteIceCandidateStats>(pair->remote_candidate_id.value_or("")),
                     &remote, &remote_address);
            if (pair->current_round_trip_time.has_value()) rtt = *pair->current_round_trip_time;
            break;
        }
        if (rtt < 0) rtt = rtcp_rtt;
        done.Set();
    }

 private:
    // The candidate in its SDP attribute form, as iceCandidate carries one,
    // and host:port.
    static void Describe(const RTCIceCandidateStats* c, std::string* cand, std::string* addr) {
        if (c == nullptr) return;
        std::string ip = c->address.value_or(c->ip.value_or(""));
        std::string port = std::to_string(c->port.value_or(0));
        *cand = "candidate:" + c->foundation.value_or("0") + " 1 " + c->protocol.value_or("udp") +
                " " + std::to_string(c->priority.value_or(0)) + " " + ip + " " + port + " typ " +
                c->candidate_type.value_or("host");
        *addr = ip + ":" + port;
    }
};

tacky_media_signaling_state SignalingOf(PeerConnectionInterface::SignalingState s) {
    using S = PeerConnectionInterface::SignalingState;
    switch (s) {
        case S::kHaveLocalOffer: return TACKY_MEDIA_SIGNALING_HAVE_LOCAL_OFFER;
        case S::kHaveLocalPrAnswer: return TACKY_MEDIA_SIGNALING_HAVE_LOCAL_PRANSWER;
        case S::kHaveRemoteOffer: return TACKY_MEDIA_SIGNALING_HAVE_REMOTE_OFFER;
        case S::kHaveRemotePrAnswer: return TACKY_MEDIA_SIGNALING_HAVE_REMOTE_PRANSWER;
        case S::kStable:
        case S::kClosed: break;
    }
    return TACKY_MEDIA_SIGNALING_STABLE;
}

// The queue's dispatch (common.h): deliver each item, none of a closed pc.
int Dispatch(void* owner, arq_node* list) {
    auto* b = static_cast<tacky_media_backend*>(owner);
    int n = 0;
    while (list != nullptr) {
        std::unique_ptr<Item> it(static_cast<Item*>(list));
        list = list->next;
        tacky_media_pc* pc = it->pc;
        if (it->ev.type == TACKY_MEDIA_EV_DATA_LOW) pc->low_queued = false;
        arq_deliver_begin(&b->q);
        if (!pc->closed) {
            if (it->ev.type == TACKY_MEDIA_EV_DATA_MESSAGE) {
                pc->msgs_received++;
                pc->bytes_received += static_cast<int64_t>(it->ev.u.data_message.size);
            }
            b->cfg.on_event(b->cfg.user, &it->ev);
            n++;
        }
        arq_deliver_end(&b->q);
    }
    return n;
}

bool Empty(const char* s) { return s == nullptr || *s == '\0'; }

// A pc or preview of b that has the name now.
tacky_media_pc* FindLive(tacky_media_backend* b, const char* id) {
    for (auto& pc : b->pcs) {
        if (!pc->closed && pc->id == id) return pc.get();
    }
    return nullptr;
}

// Under g_ops (and, but on the delivering thread, the delivery lock).
void Teardown(tacky_media_pc* pc) {
    RegDel(pc->tag);
    pc->closed = true;
    if (pc->preview) {
        VideoClosePreview(pc->tag);
        return;
    }
    E()->live--;
    // The pc closed first: its senders stop with the transform still set, so
    // no frame encoded meanwhile leaves unencrypted. Then the slot cleared
    // (waiting out a call under way): no call of the caller's transform
    // once tacky_media_close_peer returns.
    pc->peer->pc()->Close();
    AudioGate(pc->peer.get(), true);
    TransformClear(pc->peer.get());
    pc->peer.reset();
    E()->signaling->PostTask([tag = pc->tag] { AudioStatsCb::Forget(tag); });
    // The last pc: no device module kept, and none watched, until the next.
    if (E()->live == 0) DropFactory();
}

// Close one pc or preview: what tacky_media_close_peer says, for both.
void Close(tacky_media_pc* pc) {
    arq* q = &pc->b->q;
    bool mine = arq_on_dispatcher(q);
    if (!mine) arq_deliver_begin(q);
    {
        std::lock_guard<std::mutex> guard(g_ops);
        if (!pc->closed) Teardown(pc);
    }
    if (!mine) arq_deliver_end(q);
}

// Every op on a pc: g_ops held, a closed pc refused.
template <typename F>
int OnPc(tacky_media_pc* pc, F op) {
    if (pc == nullptr) return TACKY_MEDIA_E_INVALID;
    std::lock_guard<std::mutex> guard(g_ops);
    if (pc->closed) return TACKY_MEDIA_E_CLOSED;
    return op(pc->peer.get());
}

uint32_t Capabilities() {
    return TACKY_MEDIA_CAP_AUDIO_DEVICES | TACKY_MEDIA_CAP_AUDIO_VOLUME | TACKY_MEDIA_CAP_CAMERAS |
           TACKY_MEDIA_CAP_VIDEO_DEVICE | TACKY_MEDIA_CAP_VIDEO_CHANNEL |
           TACKY_MEDIA_CAP_SHARED_CAPTURE | TACKY_MEDIA_CAP_PREVIEW | TACKY_MEDIA_CAP_TRICKLE_ICE |
           TACKY_MEDIA_CAP_DATA_CHANNEL | TACKY_MEDIA_CAP_ICE_RESTART |
           TACKY_MEDIA_CAP_AUDIO_CALLS | TACKY_MEDIA_CAP_VIDEO_CALLS | TACKY_MEDIA_CAP_RENEGOTIATE |
           TACKY_MEDIA_CAP_FRAME_TRANSFORM | TACKY_MEDIA_CAP_MULTI_RECEIVE |
           TACKY_MEDIA_CAP_RECVONLY_OFFER | TACKY_MEDIA_CAP_SENDONLY | TACKY_MEDIA_CAP_SIMULCAST |
           TACKY_MEDIA_CAP_CERTIFICATE |
           // The screen's own track is of use only where a screen is captured.
           (ScreenCompiled() || getenv("TACKY_MEDIA_WEBRTC_FAKE_SCREEN") != nullptr
                ? TACKY_MEDIA_CAP_SCREEN_CAPTURE | TACKY_MEDIA_CAP_SCREEN_TRACK : 0u);
}

struct DeviceIn {
    tacky_media_device_kind kind;
    const std::string& id;
    const std::string& name;
    bool is_default;
    int facing;
};

// One allocation: the array, then its strings.
int DevicesOut(const std::vector<DeviceIn>& in, tacky_media_device** out, size_t* count) {
    size_t bytes = in.size() * sizeof(tacky_media_device) + 1;
    for (const DeviceIn& d : in) bytes += d.id.size() + d.name.size() + 2;
    auto* devs = static_cast<tacky_media_device*>(malloc(bytes));
    if (devs == nullptr) return TACKY_MEDIA_E_NOMEM;
    char* p = reinterpret_cast<char*>(devs + in.size());
    auto copy = [&p](const std::string& s) {
        const char* at = static_cast<char*>(memcpy(p, s.c_str(), s.size() + 1));
        p += s.size() + 1;
        return at;
    };
    for (size_t i = 0; i < in.size(); i++) {
        devs[i].kind = in[i].kind;
        devs[i].id = copy(in[i].id);
        devs[i].name = copy(in[i].name);
        devs[i].is_default = in[i].is_default ? 1 : 0;
        devs[i].facing = in[i].facing;
    }
    *out = devs;
    *count = in.size();
    return TACKY_MEDIA_OK;
}

}  // namespace
}  // namespace tackywebrtc

using namespace tackywebrtc;

Item::~Item() {
    if (budget != nullptr) budget->Release(charge);
}

// The ABI. Validation first, so a refusal does nothing and queues nothing.

extern "C" arq* ar_queue(tacky_media_backend* b) { return &b->q; }

int tacky_media_open(const tacky_media_config* config, tacky_media_backend** out) {
    int rc = ar_open_check(config, out);
    if (rc != TACKY_MEDIA_OK) return rc;
    auto b = std::make_unique<tacky_media_backend>();
    b->cfg = *config;
    b->frame_dir = config->frame_dir != nullptr ? config->frame_dir : "";
    b->cfg.frame_dir = b->frame_dir.c_str();
    std::lock_guard<std::mutex> guard(g_ops);
    LogOpen(b.get(), config->on_log, config->log_user, config->log_level);
    Engine* e = E();
    if (e->backends.empty() && !StartEngine()) {
        LogClose(b.get());
        return TACKY_MEDIA_E_FAILURE;
    }
    rc = arq_init(&b->q, (config->flags & TACKY_MEDIA_FLAG_EVENT_THREAD) != 0, Dispatch, b.get());
    if (rc != TACKY_MEDIA_OK) {
        if (e->backends.empty()) StopEngine();
        LogClose(b.get());
        return rc;
    }
    // Streams a crashed run left in the frame directory refuse connections:
    // gone before this backend opens its own.
    if (!b->frame_dir.empty()) tfs_stream_sweep(b->frame_dir.c_str());
    e->backends.push_back(b.get());
    *out = b.release();
    return TACKY_MEDIA_OK;
}

int tacky_media_close(tacky_media_backend* b) {
    if (b == nullptr) return TACKY_MEDIA_OK;
    int rc = arq_stop(&b->q);
    if (rc != TACKY_MEDIA_OK) return rc;
    arq_deliver_begin(&b->q);
    {
        std::lock_guard<std::mutex> guard(g_ops);
        for (auto& pc : b->pcs) {
            if (!pc->closed) Teardown(pc.get());
        }
        LogClose(b);
        Engine* e = E();
        e->backends.erase(std::find(e->backends.begin(), e->backends.end(), b));
        if (e->backends.empty()) StopEngine();
    }
    arq_deliver_end(&b->q);
    // Nothing can queue now: every tag is out of the registry.
    for (arq_node* n = arq_destroy(&b->q); n != nullptr;) {
        Item* it = static_cast<Item*>(n);
        n = n->next;
        delete it;
    }
    delete b;
    return TACKY_MEDIA_OK;
}

int tacky_media_set_log_level(tacky_media_backend* b, tacky_media_log_level level) {
    if (b == nullptr || level < TACKY_MEDIA_LOG_NONE || level > TACKY_MEDIA_LOG_VERBOSE) {
        return TACKY_MEDIA_E_INVALID;
    }
    std::lock_guard<std::mutex> guard(g_ops);
    LogSetLevel(b, level);
    return TACKY_MEDIA_OK;
}

int tacky_media_capabilities(tacky_media_backend* b, uint32_t* flags) {
    if (b == nullptr || flags == nullptr) return TACKY_MEDIA_E_INVALID;
    *flags = Capabilities();
    return TACKY_MEDIA_OK;
}

int tacky_media_capability(tacky_media_backend* b, tacky_media_cap flag) {
    if (b == nullptr || tacky_media_capability_name(flag) == nullptr) return TACKY_MEDIA_E_INVALID;
    return (Capabilities() & flag) != 0 ? 1 : 0;
}

// H.264 is off in the prebuilt.
int tacky_media_codecs(tacky_media_backend* b, tacky_media_media_kind kind,
                       const char* const** names, size_t* count) {
    static const char* const audio[] = {"opus"};
    static const char* const video[] = {"vp8", "vp9", "av1"};
    if (b == nullptr || names == nullptr || count == nullptr ||
        (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO)) {
        return TACKY_MEDIA_E_INVALID;
    }
    *names = kind == TACKY_MEDIA_AUDIO ? audio : video;
    *count = kind == TACKY_MEDIA_AUDIO ? 1 : 3;
    return TACKY_MEDIA_OK;
}

// libwebrtc's own defaults; what a Muji conference is announced with. Each
// session still negotiates its ids on its own.
int tacky_media_payload_types(tacky_media_backend* b, tacky_media_media_kind kind,
                              tacky_media_payload_type** out, size_t* count) {
    static const tacky_media_payload_type audio[] = {{TACKY_MEDIA_AUDIO, 111, "opus", 48000, 2}};
    static const tacky_media_payload_type video[] = {{TACKY_MEDIA_VIDEO, 96, "VP8", 90000, 0},
                                                     {TACKY_MEDIA_VIDEO, 98, "VP9", 90000, 0},
                                                     {TACKY_MEDIA_VIDEO, 35, "AV1", 90000, 0}};
    if (b == nullptr || out == nullptr || count == nullptr ||
        (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO)) {
        return TACKY_MEDIA_E_INVALID;
    }
    // The names are static: the one allocation is the array.
    const tacky_media_payload_type* from = kind == TACKY_MEDIA_AUDIO ? audio : video;
    size_t n = kind == TACKY_MEDIA_AUDIO ? 1 : 3;
    *out = static_cast<tacky_media_payload_type*>(malloc(n * sizeof(**out)));
    if (*out == nullptr) return TACKY_MEDIA_E_NOMEM;
    memcpy(*out, from, n * sizeof(**out));
    *count = n;
    return TACKY_MEDIA_OK;
}

int tacky_media_status_get(tacky_media_backend* b, tacky_media_status* out, size_t size) {
    if (b == nullptr || out == nullptr || size == 0) return TACKY_MEDIA_E_INVALID;
    tacky_media_status s;
    memset(&s, 0, sizeof(s));
    s.abi = TACKY_MEDIA_ABI_VERSION;
    s.name = "webrtc";
    s.capabilities = Capabilities();
    s.event_thread = b->q.thread_on;
    s.frame_dir = b->frame_dir.c_str();
    {
        std::lock_guard<std::mutex> guard(g_ops);
        for (auto& pc : b->pcs) s.peers += !pc->closed && !pc->preview;
    }
    memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
    return TACKY_MEDIA_OK;
}

int tacky_media_create_peer(tacky_media_backend* b, const char* id,
                            const tacky_media_peer_config* config, tacky_media_pc** out) {
    static const tacky_media_peer_config defaults{};
    const tacky_media_peer_config* c = config != nullptr ? config : &defaults;
    if (out != nullptr) *out = nullptr;
    if (b == nullptr || Empty(id) || (c->ice_server_count != 0 && c->ice_servers == nullptr) ||
        c->role < TACKY_MEDIA_ROLE_AUTO || c->role > TACKY_MEDIA_ROLE_ANSWERER ||
        c->ice_server_count > 64) {
        return TACKY_MEDIA_E_INVALID;
    }
    for (size_t i = 0; i < c->ice_server_count; i++) {
        if (c->ice_servers[i] == nullptr) return TACKY_MEDIA_E_INVALID;
    }
    std::lock_guard<std::mutex> guard(g_ops);
    if (FindLive(b, id) != nullptr) return TACKY_MEDIA_E_EXISTS;
    Engine* e = E();
    // The first pc makes the factory and its device module (Engine); a
    // failed make leaves none, made again at the next pc.
    if (e->factory == nullptr) {
        DropFactory();
        if (!MakeFactory()) {
            DropFactory();
            return TACKY_MEDIA_E_FAILURE;
        }
    }
    // Nothing of a pc refused before it was made keeps the module.
    auto unused = [e] {
        if (e->live == 0) DropFactory();
    };
    auto pc = std::make_unique<tacky_media_pc>();
    pc->b = b;
    pc->id = id;
    pc->user = c->user;
    pc->role = c->role;
    pc->data = c->data != 0;
    pc->no_video = c->disable_video != 0;
    // libwebrtc has no bind address (tacky_media_peer_config.bind_address):
    // it gathers on every interface it uses, and ignores loopback.
    PeerConnectionInterface::RTCConfiguration cfg;
    cfg.sdp_semantics = SdpSemantics::kUnifiedPlan;
    // A renegotiation's offers may cross (both sides add video at once):
    // the peer's offer then rolls ours back, as a browser's does.
    cfg.enable_implicit_rollback = true;
    // RTCP on its own ICE component where the peer will not mux it (RFC
    // 5761 is optional in XEP-0167: Kaidan's QXmpp answers with no
    // <rtcp-mux/>), as well as muxed where it does; under libwebrtc's
    // default, require, a peer that does not mux is refused outright.
    cfg.rtcp_mux_policy = PeerConnectionInterface::kRtcpMuxPolicyNegotiate;
    for (size_t i = 0; i < c->ice_server_count; i++) {
        cfg.servers.push_back(ParseIceServer(c->ice_servers[i]));
    }
    // relay_only is 1.5's: an older caller's config ends before it.
    if ((b->cfg.abi & 0xffffu) >= 5 && c->relay_only != 0) {
        cfg.type = PeerConnectionInterface::kRelay;
    }
    // certificate is 1.9's: tacky_media_generate_certificate's PEM, the
    // certificate's block first and the key's after it.
    if ((b->cfg.abi & 0xffffu) >= 9 && !Empty(c->certificate)) {
        std::string all(c->certificate);
        static const std::string kEnd = "-----END CERTIFICATE-----";
        size_t end = all.find(kEnd);
        size_t key = end == std::string::npos ? end : all.find("-----BEGIN", end);
        scoped_refptr<RTCCertificate> cert;
        if (key != std::string::npos) {
            cert = RTCCertificate::FromPEM(RTCCertificatePEM(all.substr(key), all.substr(0, end + kEnd.size())));
        }
        if (cert == nullptr) {
            RTC_LOG(LS_ERROR) << "pc " << id << ": the certificate does not parse";
            unused();
            return TACKY_MEDIA_E_INVALID;
        }
        cfg.certificates.push_back(cert);
    }
    // Registered before the pc exists, so nothing it says is lost.
    RegAdd(pc.get());
    pc->peer = std::make_unique<Peer>(pc->tag, pc->id, pc->data);
    auto result = e->factory->CreatePeerConnectionOrError(cfg, PeerConnectionDependencies(pc->peer.get()));
    if (!result.ok()) {
        RTC_LOG(LS_ERROR) << "pc " << id << ": " << result.error().message();
        RegDel(pc->tag);
        pc->peer.reset();
        unused();
        return TACKY_MEDIA_E_FAILURE;
    }
    pc->peer->set_pc(result.MoveValue());
    e->live++;
    if (out != nullptr) *out = pc.get();
    b->pcs.push_back(std::move(pc));
    return TACKY_MEDIA_OK;
}

int tacky_media_generate_certificate(tacky_media_backend* b, char** pem, char** fingerprint) {
    if (b == nullptr || pem == nullptr || fingerprint == nullptr) return TACKY_MEDIA_E_INVALID;
    *pem = *fingerprint = nullptr;
    // ECDSA P-256, as a pc of libwebrtc's makes its own.
    scoped_refptr<RTCCertificate> cert =
        RTCCertificateGenerator::GenerateCertificate(KeyParams::ECDSA(), std::nullopt);
    if (cert == nullptr) return TACKY_MEDIA_E_FAILURE;
    std::unique_ptr<SSLFingerprint> fp = SSLFingerprint::Create(DIGEST_SHA_256, *cert->identity());
    if (fp == nullptr) return TACKY_MEDIA_E_FAILURE;
    RTCCertificatePEM out = cert->ToPEM();
    std::string all = out.certificate() + out.private_key();
    std::string f = fp->GetRfc4572Fingerprint();
    for (char& ch : f) ch = static_cast<char>(toupper(static_cast<unsigned char>(ch)));
    *pem = static_cast<char*>(malloc(all.size() + 1));
    *fingerprint = static_cast<char*>(malloc(f.size() + 1));
    if (*pem == nullptr || *fingerprint == nullptr) {
        free(*pem);
        free(*fingerprint);
        *pem = *fingerprint = nullptr;
        return TACKY_MEDIA_E_NOMEM;
    }
    memcpy(*pem, all.c_str(), all.size() + 1);
    memcpy(*fingerprint, f.c_str(), f.size() + 1);
    std::fill(all.begin(), all.end(), '\0');
    return TACKY_MEDIA_OK;
}

tacky_media_pc* tacky_media_peer(tacky_media_backend* b, const char* id) {
    if (b == nullptr || id == nullptr) return nullptr;
    std::lock_guard<std::mutex> guard(g_ops);
    tacky_media_pc* pc = FindLive(b, id);
    return pc != nullptr && !pc->preview ? pc : nullptr;
}

const char* tacky_media_peer_id(const tacky_media_pc* pc) {
    return pc != nullptr ? pc->id.c_str() : nullptr;
}

int tacky_media_close_peer(tacky_media_pc* pc) {
    if (pc == nullptr) return TACKY_MEDIA_E_INVALID;
    Close(pc);
    return TACKY_MEDIA_OK;
}

int tacky_media_add_track(tacky_media_pc* pc, const char* track, tacky_media_media_kind kind,
                          tacky_media_direction direction) {
    if (Empty(track) || (kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO) ||
        tacky_media_direction_name(direction) == nullptr) {
        return TACKY_MEDIA_E_INVALID;
    }
    return OnPc(pc, [&](Peer* peer) {
        if (peer->local_tracks.count(track) != 0) return TACKY_MEDIA_E_EXISTS;
        if (kind == TACKY_MEDIA_VIDEO && pc->no_video) return TACKY_MEDIA_E_STATE;
        std::string err;
        bool ok = kind == TACKY_MEDIA_VIDEO ? VideoAddTrack(peer, track, nullptr, pc->video_layers, pc->own_line)
                                            : AudioAddTrack(peer, track, nullptr, &err);
        if (!ok && err.empty()) err = "video track could not be created";
        if (ok) ok = SetDirection(peer, track, direction, &err);
        if (!ok) EmitError(peer->tag(), "addTrack", err, true);
        ApplyCodecPrefs(peer);
        TransformInstall(peer);
        return TACKY_MEDIA_OK;
    });
}

static bool ValidType(const char* type, bool remote) {
    if (Empty(type)) return !remote;
    return strcmp(type, "offer") == 0 || strcmp(type, "answer") == 0 ||
           (remote && strcmp(type, "pranswer") == 0);
}

// libwebrtc's implicit SetLocalDescription: offer or answer by its signaling
// state, which is what `type` would say; `sdp` is not ours to apply.
int tacky_media_set_local_description(tacky_media_pc* pc, const char* sdp, const char* type) {
    (void)sdp;
    if (!ValidType(type, false)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        // The offer of a data pc whose channel this side opened is on its way
        // already (tacky_media_open_data_channel); a second would be a second offer.
        if (pc->offered && !(type != nullptr && strcmp(type, "answer") == 0)) return TACKY_MEDIA_OK;
        // An answer asked for with no remote offer to answer (one that did
        // not apply) is nothing: implicit, it would be a new offer.
        if (type != nullptr && strcmp(type, "answer") == 0 &&
            peer->pc()->signaling_state() != PeerConnectionInterface::kHaveRemoteOffer) {
            EmitError(peer->tag(), "setLocalDescription", "no remote offer to answer", false);
            return TACKY_MEDIA_OK;
        }
        MakeLocalDescription(peer);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_remote_description(tacky_media_pc* pc, const char* sdp, const char* type) {
    if (sdp == nullptr || !ValidType(type, true)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        SdpType parsed = *SdpTypeFromString(type);
        SdpParseError err;
        std::unique_ptr<SessionDescriptionInterface> desc = CreateSessionDescription(parsed, sdp, &err);
        if (desc == nullptr) {
            EmitError(peer->tag(), "setRemoteDescription", err.description, true,
                      TACKY_MEDIA_DEVICE_NONE, SdpTypeToString(parsed));
            return TACKY_MEDIA_OK;
        }
        auto obs = make_ref_counted<RemoteObs>(peer->tag(), parsed);
        peer->pc()->SetRemoteDescription(std::move(desc), obs);
        // Before the caller asks for the answer, and before what a
        // renegotiation rejected is let go.
        if (!obs->done.Wait(TimeDelta::Seconds(5))) {
            if (parsed == SdpType::kOffer) {
                EmitError(peer->tag(), "setRemoteDescription",
                          "timed out; nothing sent on the offered lines", false);
            }
            return TACKY_MEDIA_OK;
        }
        if (!obs->ok) return TACKY_MEDIA_OK;
        // A video m-section the description rejects (port 0): its camera
        // and incoming stream go (TACKY_MEDIA_CAP_RENEGOTIATE).
        VideoReap(peer);
        AudioReap(peer);
        if (parsed == SdpType::kOffer) {
            SendOnOfferedLines(peer, pc->no_video);
            ApplyCodecPrefs(peer);   // the answer's order
        }
        TransformInstall(peer);
        return TACKY_MEDIA_OK;
    });
}

// A rejected candidate is not fatal.
int tacky_media_add_remote_candidate(tacky_media_pc* pc, const char* candidate, const char* mid) {
    if (Empty(candidate)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        SdpParseError err;
        std::unique_ptr<IceCandidate> parsed(
            IceCandidate::Create(mid != nullptr ? mid : "", 0, candidate, &err));
        if (parsed == nullptr) {
            EmitError(peer->tag(), "addRemoteCandidate", err.description, false);
            return TACKY_MEDIA_OK;
        }
        peer->pc()->AddIceCandidate(std::move(parsed), [tag = peer->tag()](RTCError e) {
            if (!e.ok()) EmitError(tag, "addRemoteCandidate", e.message(), false);
        });
        return TACKY_MEDIA_OK;
    });
}

// Data channel (tacky_media.h). The initiator opens one before its offer;
// the responder gets the peer's through OnDataChannel. Label `file`, protocol
// `xmpp-jingle`, ordered and reliable, which is DataChannelInit's default.
int tacky_media_open_data_channel(tacky_media_pc* pc, const char* label) {
    return OnPc(pc, [&](Peer* peer) {
        if (pc->role == TACKY_MEDIA_ROLE_ANSWERER) return TACKY_MEDIA_E_STATE;
        // One channel; one that closed is replaced (the next transfer's).
        auto current = peer->Channel();
        if (current != nullptr && current->state() != DataChannelInterface::kClosed) {
            return TACKY_MEDIA_OK;
        }
        DataChannelInit init;
        init.ordered = true;
        init.protocol = "xmpp-jingle";
        auto result = peer->pc()->CreateDataChannelOrError(Empty(label) ? "file" : label, &init);
        if (!result.ok()) {
            EmitError(peer->tag(), "openDataChannel", result.error().message(), true);
            return TACKY_MEDIA_OK;
        }
        peer->SetChannel(result.MoveValue());
        // libdatachannel offers by itself as a data pc's first channel is
        // made, and tacky_media.h says so; libwebrtc waits to be asked. A
        // later channel rides the SCTP association there is.
        if (pc->data && peer->pc()->local_description() == nullptr &&
            peer->pc()->signaling_state() == PeerConnectionInterface::kStable) {
            pc->offered = true;
            MakeLocalDescription(peer);
        }
        return TACKY_MEDIA_OK;
    });
}

// One message, binary on the wire. The send is queued to the network thread;
// a failure comes back as a non-fatal error since the channel itself may
// still be fine. After the send, the buffer is checked against the low mark:
// a buffer that has already drained would otherwise never report the drop.
int tacky_media_send_data(tacky_media_pc* pc, const void* bytes, size_t size) {
    if ((bytes == nullptr && size != 0) || size > INT32_MAX) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        scoped_refptr<DataChannelInterface> c = peer->Channel();
        if (c == nullptr) return TACKY_MEDIA_E_STATE;
        if (c->state() != DataChannelInterface::kOpen) {
            EmitError(peer->tag(), "sendData", "data channel is not open", false);
            return TACKY_MEDIA_OK;
        }
        static const uint8_t none = 0;
        auto* data = bytes != nullptr ? static_cast<const uint8_t*>(bytes) : &none;
        c->SendAsync(DataBuffer(CopyOnWriteBuffer(data, size), true), [tag = peer->tag()](RTCError e) {
            if (!e.ok()) EmitError(tag, "sendData", e.message(), false);
        });
        pc->msgs_sent++;
        pc->bytes_sent += static_cast<int64_t>(size);
        peer->data_above = true;
        if (c->buffered_amount() < DATA_LOW_MARK && peer->data_above.exchange(false)) {
            EmitDataLow(peer->tag());
        }
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_buffered_amount(tacky_media_pc* pc, size_t* out) {
    if (out == nullptr) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        scoped_refptr<DataChannelInterface> c = peer->Channel();
        if (c == nullptr) return TACKY_MEDIA_E_STATE;
        *out = static_cast<size_t>(c->buffered_amount());
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_close_data(tacky_media_pc* pc) {
    return OnPc(pc, [&](Peer* peer) {
        // The observer stays: the close reaches the caller as dataChannel closed.
        scoped_refptr<DataChannelInterface> c = peer->Channel();
        if (c != nullptr) c->Close();
        return TACKY_MEDIA_OK;
    });
}

// The device module is the process's and plays every remote audio track by
// itself: attaching chooses the devices and levels, and checks the track.
int tacky_media_attach_audio(tacky_media_pc* pc, const char* track,
                             const tacky_media_audio_options* options) {
    static const tacky_media_audio_options defaults = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        if (pc->audio) return TACKY_MEDIA_OK;
        if (peer->local_tracks.count(track) == 0 && peer->FindRemoteTrack(track) == nullptr) {
            EmitError(peer->tag(), "attachAudio", std::string("no such track: ") + track, true);
            return TACKY_MEDIA_OK;
        }
        pc->audio = true;
        AudioAttach(peer, options != nullptr ? *options : defaults);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_audio_device(tacky_media_pc* pc, tacky_media_device_kind kind, const char* id) {
    if (kind != TACKY_MEDIA_DEVICE_CAPTURE && kind != TACKY_MEDIA_DEVICE_PLAYBACK) {
        return TACKY_MEDIA_E_INVALID;
    }
    return OnPc(pc, [&](Peer* peer) {
        if (pc->audio) AudioSetDevice(peer, kind == TACKY_MEDIA_DEVICE_CAPTURE, id != nullptr ? id : "");
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_audio_volume(tacky_media_pc* pc, tacky_media_device_kind kind, float volume) {
    if (kind != TACKY_MEDIA_DEVICE_CAPTURE && kind != TACKY_MEDIA_DEVICE_PLAYBACK) {
        return TACKY_MEDIA_E_INVALID;
    }
    return OnPc(pc, [&](Peer* peer) {
        if (pc->audio) AudioSetVolume(peer, kind == TACKY_MEDIA_DEVICE_CAPTURE, volume);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_attach_video_sender(tacky_media_pc* pc, const char* track, const char* device_id) {
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        if (pc->no_video) return TACKY_MEDIA_E_STATE;
        VideoAttachSender(peer, track, device_id != nullptr ? device_id : "", pc->b->frame_dir);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_attach_video_receiver(tacky_media_pc* pc, const char* track) {
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        if (pc->no_video) return TACKY_MEDIA_E_STATE;
        VideoAttachReceiver(peer, track, pc->b->frame_dir);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_video_enabled(tacky_media_pc* pc, int on) {
    return OnPc(pc, [&](Peer* peer) {
        VideoSetEnabled(peer, on != 0, pc->b->frame_dir);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_video_device(tacky_media_pc* pc, const char* id) {
    return OnPc(pc, [&](Peer* peer) {
        VideoSetDevice(peer, id != nullptr ? id : "", pc->b->frame_dir);
        return TACKY_MEDIA_OK;
    });
}

// The window the screen picker comes up over (an optional symbol, resolved
// by name; libtacky 1.3.0): ScreenCast.Start's parent_window, `wayland:`
// or `x11:` and a handle of printable ASCII, or "" for none. Kept for the
// next screen the process asks for: one screen is shared by every pc.
int tacky_media_restart_ice(tacky_media_pc* pc) {
    return OnPc(pc, [&](Peer* peer) {
        peer->pc()->RestartIce();
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_republish_track(tacky_media_pc* pc, const char* track) {
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        auto local = peer->local_tracks.find(track);
        if (local == peer->local_tracks.end()) return TACKY_MEDIA_E_INVALID;
        for (auto& old : peer->pc()->GetTransceivers()) {
            auto sender = old->sender();
            if (old->stopped() || old->stopping() || sender->track() != local->second) continue;
            RtpTransceiverInit init;
            init.direction = old->direction();
            init.stream_ids = sender->stream_ids();
            RtpParameters was = sender->GetParameters();
            // Simulcast layers again; one encoding needs no naming.
            for (const RtpEncodingParameters& e : was.encodings) {
                if (was.encodings.size() < 2) break;
                RtpEncodingParameters layer;
                layer.rid = e.rid;
                layer.active = e.active;
                layer.scale_resolution_down_by = e.scale_resolution_down_by;
                init.send_encodings.push_back(layer);
            }
            sender->SetTrack(nullptr);
            auto made = peer->pc()->AddTransceiver(local->second, init);
            if (!made.ok()) {
                sender->SetTrack(local->second.get());
                return TACKY_MEDIA_E_FAILURE;
            }
            old->SetDirectionWithError(RtpTransceiverDirection::kInactive);
            VideoMoveSender(peer, sender, made.value()->sender());
            ApplyCodecPrefs(peer);
            TransformInstall(peer);
            return TACKY_MEDIA_OK;
        }
        return TACKY_MEDIA_E_INVALID;
    });
}

// ABI 1.10: the shared screen on a sender of its own beside the camera's.
int tacky_media_add_screen_track(tacky_media_pc* pc, const char* track) {
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        if ((Capabilities() & TACKY_MEDIA_CAP_SCREEN_TRACK) == 0) return TACKY_MEDIA_E_UNSUPPORTED;
        if (peer->local_tracks.count(track) != 0) return TACKY_MEDIA_E_EXISTS;
        if (pc->no_video || pc->data) return TACKY_MEDIA_E_STATE;
        // One screen per pc: on a track of its own, or on the camera's sender.
        if (VideoHasScreenTrack(peer) || VideoOnScreen(peer)) return TACKY_MEDIA_E_STATE;
        std::string err;
        if (!VideoAddScreenTrack(peer, track)) return TACKY_MEDIA_E_FAILURE;
        if (!SetDirection(peer, track, TACKY_MEDIA_SENDONLY, &err)) {
            VideoRemoveTrack(peer, track);
            return TACKY_MEDIA_E_FAILURE;
        }
        ApplyCodecPrefs(peer);
        TransformInstall(peer);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_own_line(tacky_media_pc* pc, int on) {
    return OnPc(pc, [&](Peer*) {
        pc->own_line = on != 0;
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_screen_enabled(tacky_media_pc* pc, int on) {
    return OnPc(pc, [&](Peer* peer) {
        return VideoSetScreenEnabled(peer, on != 0) ? TACKY_MEDIA_OK : TACKY_MEDIA_E_INVALID;
    });
}

int tacky_media_remove_track(tacky_media_pc* pc, const char* track) {
    if (Empty(track)) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        return VideoRemoveTrack(peer, track) ? TACKY_MEDIA_OK : TACKY_MEDIA_E_INVALID;
    });
}

int tacky_media_set_video_layers(tacky_media_pc* pc, int layers) {
    if (layers < 1 || layers > 3) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer*) {
        pc->video_layers = layers;
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_screen_parent(tacky_media_pc* pc, const char* parent_window) {
    std::string parent = parent_window != nullptr ? parent_window : "";
    if (parent.size() > 256) return TACKY_MEDIA_E_INVALID;
    if (!parent.empty() && parent.rfind("wayland:", 0) != 0 && parent.rfind("x11:", 0) != 0) {
        return TACKY_MEDIA_E_INVALID;
    }
    for (char c : parent) {
        if (c < 0x21 || c > 0x7e) return TACKY_MEDIA_E_INVALID;
    }
    return OnPc(pc, [&](Peer*) {
        VideoSetScreenParent(parent);
        return TACKY_MEDIA_OK;
    });
}

// The camera on its own, held under the preview's name the way a pc holds it.
// One that will not open has said so (error op openPreview fatal 1) and
// holds nothing; its name stays taken until tacky_media_close_preview, so the
// error reaches the caller under it.
int tacky_media_open_preview(tacky_media_backend* b, const char* name, const char* device_id,
                             void* user) {
    if (b == nullptr || Empty(name)) return TACKY_MEDIA_E_INVALID;
    std::lock_guard<std::mutex> guard(g_ops);
    if (FindLive(b, name) != nullptr) return TACKY_MEDIA_E_EXISTS;
    auto pc = std::make_unique<tacky_media_pc>();
    pc->b = b;
    pc->id = name;
    pc->user = user;
    pc->preview = true;
    RegAdd(pc.get());
    VideoOpenPreview(pc->tag, device_id != nullptr ? device_id : "", b->frame_dir);
    b->pcs.push_back(std::move(pc));
    return TACKY_MEDIA_OK;
}

// Twice is harmless.
int tacky_media_close_preview(tacky_media_backend* b, const char* name) {
    if (b == nullptr || Empty(name)) return TACKY_MEDIA_E_INVALID;
    tacky_media_pc* pc;
    {
        std::lock_guard<std::mutex> guard(g_ops);
        pc = FindLive(b, name);
    }
    if (pc != nullptr && pc->preview) Close(pc);
    return TACKY_MEDIA_OK;
}

// Neither enumeration holds g_ops while it runs: PulseAudio's round trips and
// the V4L2 scan took seconds on some systems.
int tacky_media_enumerate_audio_devices(tacky_media_backend* b, tacky_media_device** out,
                                        size_t* count) {
    if (b == nullptr || out == nullptr || count == nullptr) return TACKY_MEDIA_E_INVALID;
    *out = nullptr;
    *count = 0;
    webrtc::scoped_refptr<webrtc::AudioDeviceModule> adm;
    {
        std::lock_guard<std::mutex> guard(g_ops);
        adm = E()->adm;
    }
    // No call: a module of its own for the list (a device settings page),
    // gone again when it is read. It opens no device: a module records or
    // plays only once started.
#if defined(WEBRTC_ANDROID)
    bool own = false;  // AudioDevices names Android's one device itself
#else
    bool own = adm == nullptr;
#endif
    if (own) {
        adm = E()->worker->BlockingCall([] {
            bool no_device = false;
            return CreateAdm(webrtc::CreateEnvironment(), nullptr, &no_device);
        });
    }
    std::vector<AudioDevice> capture = AudioDevices(adm, true);
    std::vector<AudioDevice> playback = AudioDevices(adm, false);
    if (own && adm != nullptr) {
        E()->worker->BlockingCall([&adm] {
            adm->Terminate();
            adm = nullptr;
        });
    }
    std::vector<DeviceIn> in;
    for (const AudioDevice& d : capture) in.push_back({TACKY_MEDIA_DEVICE_CAPTURE, d.id, d.name, d.is_default, 0});
    for (const AudioDevice& d : playback) in.push_back({TACKY_MEDIA_DEVICE_PLAYBACK, d.id, d.name, d.is_default, 0});
    return DevicesOut(in, out, count);
}

int tacky_media_enumerate_cameras(tacky_media_backend* b, tacky_media_device** out, size_t* count) {
    if (b == nullptr || out == nullptr || count == nullptr) return TACKY_MEDIA_E_INVALID;
    *out = nullptr;
    *count = 0;
    std::vector<CameraInfo> cams = VideoEnumerate();
    std::vector<DeviceIn> in;
    for (const CameraInfo& c : cams) in.push_back({TACKY_MEDIA_DEVICE_CAMERA, c.id, c.name, false, c.facing});
    return DevicesOut(in, out, count);
}

int tacky_media_pc_stats(tacky_media_pc* pc, tacky_media_stats* out, size_t size) {
    if (out == nullptr || size == 0) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        tacky_media_stats s;
        memset(&s, 0, sizeof(s));
        webrtc::PeerConnectionInterface* conn = peer->pc();
        s.connection_state = static_cast<tacky_media_connection_state>(conn->peer_connection_state());
        s.gathering_state = static_cast<tacky_media_gathering_state>(conn->ice_gathering_state());
        s.signaling_state = SignalingOf(conn->signaling_state());
        s.rtp_packets_sent = s.rtp_bytes_sent = s.rtp_packets_received = s.rtp_bytes_received = -1;
        s.audio_level_sent = s.audio_level_received = -1;
        s.rtp_packets_lost = s.rtp_remote_packets_lost = -1;
        s.jitter_ms = s.rtt_ms = -1;
        s.video_frames_sent = s.video_frames_received = -1;
        auto cb = webrtc::make_ref_counted<StatsCb>();
        conn->GetStats(cb.get());
        // On time or not at all: a late callback writes what would be read.
        if (cb->done.Wait(webrtc::TimeDelta::Seconds(5))) {
            snprintf(s.local_candidate, sizeof(s.local_candidate), "%s", cb->local.c_str());
            snprintf(s.remote_candidate, sizeof(s.remote_candidate), "%s", cb->remote.c_str());
            snprintf(s.local_address, sizeof(s.local_address), "%s", cb->local_address.c_str());
            snprintf(s.remote_address, sizeof(s.remote_address), "%s", cb->remote_address.c_str());
            s.rtp_packets_sent = static_cast<int64_t>(cb->sent);
            s.rtp_bytes_sent = static_cast<int64_t>(cb->bytes_sent);
            s.rtp_packets_received = static_cast<int64_t>(cb->received);
            s.rtp_bytes_received = static_cast<int64_t>(cb->bytes_received);
            s.audio_level_sent = std::min(cb->level_sent, 1.0);
            s.audio_level_received = std::min(cb->level_received, 1.0);
            s.rtp_packets_lost = cb->lost;
            s.rtp_remote_packets_lost = cb->remote_lost;
            s.jitter_ms = cb->jitter < 0 ? -1 : cb->jitter * 1000;
            s.rtt_ms = cb->rtt < 0 ? -1 : cb->rtt * 1000;
            s.video_frames_sent = cb->frames_sent;
            s.video_frames_received = cb->frames_received;
            s.video_width_received = cb->width;
            s.video_height_received = cb->height;
            s.video_fps_received = cb->fps;
        }
        s.tracks = peer->local_tracks.size() + peer->RemoteTracks().size();
        // The module's sides run for every call at once; a pc that attached
        // its audio has them.
        s.audio_capture = pc->audio && AudioRunning(true);
        s.audio_playback = pc->audio && AudioRunning(false);
        bool sending = false, receiving = false;
        VideoState(peer, &sending, &receiving);
        s.video_sender = sending;
        s.video_receiver = receiving;
        if (auto c = peer->Channel()) {
            s.data_open = c->state() == webrtc::DataChannelInterface::kOpen;
            s.buffered_amount = static_cast<size_t>(c->buffered_amount());
        }
        s.data_messages_sent = pc->msgs_sent;
        s.data_bytes_sent = pc->bytes_sent;
        s.data_messages_received = pc->msgs_received;
        s.data_bytes_received = pc->bytes_received;
        memcpy(out, &s, size < sizeof(s) ? size : sizeof(s));
        return TACKY_MEDIA_OK;
    });
}

// ABI 1.6

int tacky_media_set_frame_transform(tacky_media_pc* pc, tacky_media_frame_transform_fn fn, void* ctx) {
    return OnPc(pc, [&](Peer* peer) {
        TransformSet(peer, fn, ctx);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_set_codec_preference(tacky_media_pc* pc, tacky_media_media_kind kind,
                                     const char* const* names, size_t count) {
    if ((kind != TACKY_MEDIA_AUDIO && kind != TACKY_MEDIA_VIDEO) || (count != 0 && names == nullptr)) {
        return TACKY_MEDIA_E_INVALID;
    }
    std::vector<std::string> list;
    for (size_t i = 0; i < count; i++) {
        if (Empty(names[i])) return TACKY_MEDIA_E_INVALID;
        list.push_back(Lower(names[i]));
    }
    return OnPc(pc, [&](Peer* peer) {
        peer->codec_prefs[kind] = std::move(list);
        ApplyCodecPrefs(peer);
        return TACKY_MEDIA_OK;
    });
}

// Test hooks (test_hooks.h)

int tacky_media_test_drive(tacky_media_pc* pc, const tacky_media_event* ev) {
    if (pc == nullptr || ev == nullptr) return TACKY_MEDIA_E_INVALID;
    auto it = std::make_unique<Item>(ev->type);
    auto& u = it->ev.u;
    u = ev->u;
    auto keep = [&it](const char*& s) {
        if (s != nullptr) s = it->Keep(s);
    };
    switch (ev->type) {
        case TACKY_MEDIA_EV_LOCAL_DESCRIPTION:
            keep(u.local_description.sdp);
            keep(u.local_description.sdp_type);
            break;
        case TACKY_MEDIA_EV_ICE_CANDIDATE:
            keep(u.ice_candidate.candidate);
            keep(u.ice_candidate.mid);
            break;
        case TACKY_MEDIA_EV_GATHERING_STATE:
        case TACKY_MEDIA_EV_CONNECTION_STATE:
        case TACKY_MEDIA_EV_DATA_LOW:
            break;
        case TACKY_MEDIA_EV_TRACK:
            keep(u.track.track);
            keep(u.track.mid);
            break;
        case TACKY_MEDIA_EV_VIDEO_CHANNEL:
            keep(u.video_channel.track);
            keep(u.video_channel.mid);
            keep(u.video_channel.channel.name);
            keep(u.video_channel.channel.id);
            break;
        case TACKY_MEDIA_EV_DEVICE_FALLBACK:
            keep(u.device_fallback.id);
            keep(u.device_fallback.reason);
            break;
        case TACKY_MEDIA_EV_ERROR:
            keep(u.error.op);
            keep(u.error.reason);
            keep(u.error.sdp_type);
            break;
        case TACKY_MEDIA_EV_DATA_CHANNEL:
            keep(u.data_channel.label);
            break;
        case TACKY_MEDIA_EV_DATA_MESSAGE:
            u.data_message.bytes = reinterpret_cast<const uint8_t*>(it->Keep(
                std::string(reinterpret_cast<const char*>(ev->u.data_message.bytes),
                            ev->u.data_message.bytes != nullptr ? ev->u.data_message.size : 0)));
            break;
        case TACKY_MEDIA_EV_DEVICE_LOST:
            keep(u.device_lost.id);
            keep(u.device_lost.reason);
            break;
        default:
            return TACKY_MEDIA_E_INVALID;
    }
    std::lock_guard<std::mutex> guard(g_ops);
    if (pc->closed) return TACKY_MEDIA_E_CLOSED;
    Emit(pc->tag, std::move(it));
    return TACKY_MEDIA_OK;
}

int64_t tacky_media_test_recv_cap(int64_t cap) {
    if (cap >= 0) g_recv_cap = cap > 0 ? static_cast<uint64_t>(cap) : RecvBudget::kDefaultCap;
    return static_cast<int64_t>(g_recv_cap.load());
}

void tacky_media_test_camera(tacky_media_test_camera_state* out) {
    std::lock_guard<std::mutex> guard(g_ops);
    VideoCameraState(&out->open, &out->opens, &out->users, &out->preview_frames);
}

int tacky_media_test_camera_closing(void) {
    std::lock_guard<std::mutex> guard(g_ops);
    return VideoCameraClosing() ? 1 : 0;
}

void tacky_media_test_screen(int* open, int* users) {
    if (open == nullptr || users == nullptr) return;
    std::lock_guard<std::mutex> guard(g_ops);
    VideoScreenState(open, users);
}

int tacky_media_test_add_video(tacky_media_pc* pc, const char* track, tacky_media_direction direction) {
    if (Empty(track) || tacky_media_direction_name(direction) == nullptr) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        if (peer->local_tracks.count(track) != 0) return TACKY_MEDIA_E_EXISTS;
        std::string err;
        if (!VideoAddExtra(peer, track) || !SetDirection(peer, track, direction, &err)) {
            return TACKY_MEDIA_E_FAILURE;
        }
        ApplyCodecPrefs(peer);
        TransformInstall(peer);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_test_tracks(tacky_media_pc* pc, int* audio_on, int* audio, int* video_on, int* video) {
    if (audio_on == nullptr || audio == nullptr || video_on == nullptr || video == nullptr) {
        return TACKY_MEDIA_E_INVALID;
    }
    return OnPc(pc, [&](Peer* peer) {
        *audio_on = *audio = *video_on = *video = 0;
        for (const auto& [handle, track] : peer->local_tracks) {
            bool is_audio = track->kind() == MediaStreamTrackInterface::kAudioKind;
            ++*(is_audio ? audio : video);
            if (track->enabled()) ++*(is_audio ? audio_on : video_on);
        }
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_test_streams(tacky_media_pc* pc, uint64_t* preview, uint64_t* incoming) {
    if (preview == nullptr || incoming == nullptr) return TACKY_MEDIA_E_INVALID;
    return OnPc(pc, [&](Peer* peer) {
        VideoStreamCounts(peer, preview, incoming);
        return TACKY_MEDIA_OK;
    });
}

int tacky_media_test_transform_late(int ms) {
    if (ms >= 0) TransformQueueLate(ms);
    return TransformQueuesParked();
}

void tacky_media_test_adm(int* exists, uint64_t* made) {
    std::lock_guard<std::mutex> guard(tackywebrtc::g_ops);
    if (exists != nullptr) *exists = tackywebrtc::E()->adm != nullptr ? 1 : 0;
    if (made != nullptr) *made = tackywebrtc::E()->adm_made;
}
