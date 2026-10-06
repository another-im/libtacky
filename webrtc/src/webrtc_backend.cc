// tacky::media backend over libwebrtc, as a Tcl stubs extension.
#include "backend.h"
#include "recv_budget.h"

#include <map>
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
#include "rtc_base/event.h"
#include "rtc_base/logging.h"

extern "C" {
#include "framestream.h"
}

#include <functional>

namespace tackywebrtc {
namespace {
using namespace webrtc;

struct EmitEvent {
    Tcl_Event header;
    std::string* pc;
    std::string* type;
    Kv* kv;
    std::string* bin_key;  // null for a plain event
    std::string* bin;
    // A data channel message's budget and what this event was charged to it,
    // released once the host has handled it; null for every other event.
    std::shared_ptr<RecvBudget>* budget;
    uint64_t charge;
};

// A piece of work handed to the Tcl thread from another one (OnTclThread).
struct CallEvent {
    Tcl_Event header;
    std::function<void()>* fn;
};

int CallEventProc(Tcl_Event* ev, int flags) {
    (void)flags;
    auto* e = reinterpret_cast<CallEvent*>(ev);
    (*e->fn)();
    delete e->fn;
    return 1;
}

int EmitEventProc(Tcl_Event* ev, int flags) {
    (void)flags;
    auto* e = reinterpret_cast<EmitEvent*>(ev);
    if (e->bin_key == nullptr) {
        EmitNow(*e->pc, *e->type, *e->kv);
    } else {
        EmitNowBytes(*e->pc, *e->type, *e->kv, *e->bin_key, *e->bin);
    }
    delete e->pc;
    delete e->type;
    delete e->kv;
    delete e->bin_key;
    delete e->bin;
    if (e->budget != nullptr) {
        (*e->budget)->Release(e->charge);
        delete e->budget;
    }
    return 1;
}

// The receive cap every new channel's budget takes (RecvBudget::kDefaultCap);
// the test-recv-cap hook lowers it so a test can reach it on loopback.
std::atomic<uint64_t> g_recv_cap{RecvBudget::kDefaultCap};

// A data channel message to the Tcl thread, charged to the channel's budget
// (defined with Queue below).
void QueueData(const std::string& pc, std::string bytes,
               std::shared_ptr<RecvBudget> budget, uint64_t charge);

const char* StateName(PeerConnectionInterface::PeerConnectionState s) {
    using S = PeerConnectionInterface::PeerConnectionState;
    switch (s) {
        case S::kNew: return "new";
        case S::kConnecting: return "connecting";
        case S::kConnected: return "connected";
        case S::kDisconnected: return "disconnected";
        case S::kFailed: return "failed";
        case S::kClosed: return "closed";
    }
    return "new";
}

const char* GatheringName(PeerConnectionInterface::IceGatheringState s) {
    using S = PeerConnectionInterface::IceGatheringState;
    switch (s) {
        case S::kIceGatheringNew: return "new";
        case S::kIceGatheringGathering: return "inprogress";
        case S::kIceGatheringComplete: return "complete";
    }
    return "new";
}

// Keeps the peer connection alive until the callback: ClosePeer may drop the
// Tcl side's reference while this is pending.
class LocalObs : public SetLocalDescriptionObserverInterface {
 public:
    LocalObs(std::string pc, scoped_refptr<PeerConnectionInterface> conn)
        : pc_(std::move(pc)), conn_(std::move(conn)) {}
    void OnSetLocalDescriptionComplete(RTCError error) override {
        if (!error.ok()) {
            EmitError(pc_, "setLocalDescription", error.message(), true);
            return;
        }
        const SessionDescriptionInterface* desc = conn_->local_description();
        if (desc == nullptr) return;
        std::string sdp;
        desc->ToString(&sdp);
        Emit(pc_, "localDescription",
             {{"sdp", sdp}, {"sdpType", SdpTypeToString(desc->GetType())}});
    }
 private:
    std::string pc_;
    scoped_refptr<PeerConnectionInterface> conn_;
};

class RemoteObs : public SetRemoteDescriptionObserverInterface {
 public:
    RemoteObs(std::string pc, std::string type)
        : pc_(std::move(pc)), type_(std::move(type)) {}
    void OnSetRemoteDescriptionComplete(RTCError error) override {
        ok = error.ok();
        if (!ok) {
            EmitError(pc_, "setRemoteDescription", error.message(), true,
                      {{"sdpType", type_}});
        }
        done.Set();
    }
    bool ok = false;
    Event done;
 private:
    std::string pc_;
    std::string type_;
};

}  // namespace

// Backend state and events

Backend* B() {
    static Backend backend;
    return &backend;
}

Peer* Find(const std::string& handle) {
    auto it = B()->peers.find(handle);
    return it == B()->peers.end() ? nullptr : it->second.get();
}

// One observer per channel. libwebrtc calls it on the signaling thread
// (OnMessage stays there too: IsOkToCallOnTheNetworkThread is left false);
// everything here queues to the Tcl thread through Emit. Each callback first
// asks whether it is still the peer's current observer: a channel that lost
// a glare (see SetChannel) can still deliver its close, and one whose
// registration crossed a replacement must say nothing for it.
class ChannelObs : public DataChannelObserver {
 public:
    ChannelObs(Peer* peer, scoped_refptr<DataChannelInterface> channel)
        : peer_(peer), channel_(std::move(channel)),
          budget_(std::make_shared<RecvBudget>(g_recv_cap.load())) {}

    void OnStateChange() override {
        if (!peer_->IsCurrentObserver(this)) return;
        DataChannelInterface::DataState s = channel_->state();
        if (s == DataChannelInterface::kOpen) {
            Emit(peer_->handle(), "dataChannel",
                 {{"state", "open"}, {"label", channel_->label()}});
            // Once right after open, so a sender waiting for room is released.
            peer_->data_above = false;
            Emit(peer_->handle(), "dataLow", {});
        } else if (s == DataChannelInterface::kClosed) {
            Emit(peer_->handle(), "dataChannel",
                 {{"state", "closed"}, {"label", channel_->label()}});
        }
    }

    // Every message is copied to the Tcl thread's queue and counted against
    // the channel's budget until the host has handled it (recv_budget.h says
    // why the cap closes the channel rather than pausing or dropping). The
    // message that goes over is not queued: the fatal error follows the ones
    // already queued, so the host sees an unbroken prefix of the stream and
    // then the failure, never a hole. The close is posted rather than called
    // from inside libwebrtc's delivery; what still arrives before it is refused.
    void OnMessage(const DataBuffer& buffer) override {
        if (!peer_->IsCurrentObserver(this)) return;
        const size_t size = buffer.data.size();
        switch (budget_->Add(size)) {
            case RecvBudget::Verdict::kQueue:
                QueueData(peer_->handle(),
                          std::string(reinterpret_cast<const char*>(buffer.data.data()), size),
                          budget_, RecvBudget::Charge(size));
                return;
            case RecvBudget::Verdict::kTrip:
                EmitError(peer_->handle(), "dataChannel",
                          "receive queue over " + std::to_string(budget_->cap()) +
                              " bytes: the host is not reading the data channel",
                          true);
                B()->signaling->PostTask([c = channel_] { c->Close(); });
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
            Emit(peer_->handle(), "dataLow", {});
        }
    }

 private:
    Peer* peer_;
    scoped_refptr<DataChannelInterface> channel_;
    std::shared_ptr<RecvBudget> budget_;
};

namespace {

// The glare rule. Both sides may open a channel before the descriptions are
// exchanged (JINGLE-FT.md §2.5 has only the initiator open one, but nothing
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

Peer::Peer(std::string handle) : handle_(std::move(handle)) {}

Peer::~Peer() {
    DropChannel();
    VideoClosePeer(this);
}

// Called on the Tcl thread (OpenDataChannel) and on the signaling thread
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

// The peer's channel (signaling thread). A pc that was not made for data still
// takes it: the caller decides what to do with the event.
void Peer::OnDataChannel(scoped_refptr<DataChannelInterface> channel) {
    SetChannel(std::move(channel));
}

void Peer::AddRemoteTrack(scoped_refptr<MediaStreamTrackInterface> track) {
    std::lock_guard<std::mutex> guard(remote_mu_);
    remote_tracks_[track->id()] = std::move(track);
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

namespace {

// The event as a command; `bin_key` names a field carried as a byte array.
void EmitNowWith(const std::string& pc, const std::string& type, const Kv& kv,
                 const std::string* bin_key, const std::string* bin) {
    Tcl_Interp* ip = B()->interp;
    if (ip == nullptr) return;
    Tcl_Obj* cmd = Tcl_NewListObj(0, nullptr);
    Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj("::tacky::media::emit", -1));
    Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj(pc.c_str(), -1));
    Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj(type.c_str(), -1));
    for (const auto& [k, v] : kv) {
        Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj(k.c_str(), -1));
        Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj(v.c_str(), -1));
    }
    if (bin_key != nullptr) {
        Tcl_ListObjAppendElement(ip, cmd, Tcl_NewStringObj(bin_key->c_str(), -1));
        Tcl_ListObjAppendElement(ip, cmd, Tcl_NewByteArrayObj(
            reinterpret_cast<const unsigned char*>(bin->data()),
            static_cast<Tcl_Size>(bin->size())));
    }
    Tcl_IncrRefCount(cmd);
    if (Tcl_GlobalEvalObj(ip, cmd) != TCL_OK) Tcl_BackgroundException(ip, TCL_ERROR);
    Tcl_DecrRefCount(cmd);
}

void Queue(const std::string& pc, const std::string& type, Kv kv,
           std::string* bin_key, std::string* bin,
           std::shared_ptr<RecvBudget>* budget = nullptr, uint64_t charge = 0) {
    Backend* b = B();
    if (b->tcl_thread == nullptr) {
        delete bin_key;
        delete bin;
        if (budget != nullptr) {
            (*budget)->Release(charge);
            delete budget;
        }
        return;
    }
    auto* ev = reinterpret_cast<EmitEvent*>(Tcl_Alloc(sizeof(EmitEvent)));
    ev->header.proc = EmitEventProc;
    ev->header.nextPtr = nullptr;
    ev->pc = new std::string(pc);
    ev->type = new std::string(type);
    ev->kv = new Kv(std::move(kv));
    ev->bin_key = bin_key;
    ev->bin = bin;
    ev->budget = budget;
    ev->charge = charge;
    Tcl_ThreadQueueEvent(b->tcl_thread, &ev->header, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(b->tcl_thread);
}

void QueueData(const std::string& pc, std::string bytes,
               std::shared_ptr<RecvBudget> budget, uint64_t charge) {
    Queue(pc, "dataMessage", {}, new std::string("bytes"), new std::string(std::move(bytes)),
          new std::shared_ptr<RecvBudget>(std::move(budget)), charge);
}

}  // namespace

void EmitNow(const std::string& pc, const std::string& type, const Kv& kv) {
    EmitNowWith(pc, type, kv, nullptr, nullptr);
}

void EmitNowBytes(const std::string& pc, const std::string& type, const Kv& kv,
                  const std::string& key, const std::string& bytes) {
    EmitNowWith(pc, type, kv, &key, &bytes);
}

void Emit(const std::string& pc, const std::string& type, Kv kv) {
    Queue(pc, type, std::move(kv), nullptr, nullptr);
}

void OnTclThread(std::function<void()> fn) {
    Backend* b = B();
    if (b->tcl_thread == nullptr) return;
    auto* ev = reinterpret_cast<CallEvent*>(Tcl_Alloc(sizeof(CallEvent)));
    ev->header.proc = CallEventProc;
    ev->header.nextPtr = nullptr;
    ev->fn = new std::function<void()>(std::move(fn));
    Tcl_ThreadQueueEvent(b->tcl_thread, &ev->header, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(b->tcl_thread);
}

void EmitBytes(const std::string& pc, const std::string& type, Kv kv,
               const std::string& key, std::string bytes) {
    Queue(pc, type, std::move(kv), new std::string(key), new std::string(std::move(bytes)));
}

void EmitError(const std::string& pc, const std::string& op, const std::string& reason,
               bool fatal, Kv extra) {
    Kv kv{{"op", op}, {"reason", reason}, {"fatal", fatal ? "1" : "0"}};
    for (auto& e : extra) kv.push_back(std::move(e));
    Emit(pc, "error", std::move(kv));
}

void CallWithResult(const std::string& cmd_prefix, Tcl_Obj* arg) {
    Tcl_Interp* ip = B()->interp;
    if (ip == nullptr || cmd_prefix.empty()) return;
    Tcl_Obj* cmd = Tcl_NewStringObj(cmd_prefix.c_str(), -1);
    Tcl_IncrRefCount(cmd);
    Tcl_Obj* full = Tcl_DuplicateObj(cmd);
    Tcl_ListObjAppendElement(ip, full, arg);
    Tcl_IncrRefCount(full);
    if (Tcl_GlobalEvalObj(ip, full) != TCL_OK) Tcl_BackgroundException(ip, TCL_ERROR);
    Tcl_DecrRefCount(full);
    Tcl_DecrRefCount(cmd);
}

std::string Opt(int objc, Tcl_Obj* const objv[], int from, const char* name,
                const std::string& dflt) {
    for (int i = from; i + 1 < objc; i += 2) {
        if (std::string(Tcl_GetString(objv[i])) == name) return Tcl_GetString(objv[i + 1]);
    }
    return dflt;
}

double OptDouble(int objc, Tcl_Obj* const objv[], int from, const char* name, double dflt) {
    std::string s = Opt(objc, objv, from, name);
    char* end = nullptr;
    double v = strtod(s.c_str(), &end);
    return end == s.c_str() ? dflt : v;
}

// Peer connection observer

void Peer::OnIceGatheringChange(PeerConnectionInterface::IceGatheringState s) {
    Emit(handle_, "gatheringState", {{"state", GatheringName(s)}});
}

void Peer::OnConnectionChange(PeerConnectionInterface::PeerConnectionState s) {
    Emit(handle_, "connectionState", {{"state", StateName(s)}});
}

void Peer::OnIceCandidate(const IceCandidate* c) {
    std::string mid = c->sdp_mid();
    if (mid.empty()) mid = "0";
    Emit(handle_, "iceCandidate", {{"candidate", c->ToString()}, {"mid", mid}});
}

// Peer tracks are named by libwebrtc's track id.
void Peer::OnTrack(scoped_refptr<RtpTransceiverInterface> transceiver) {
    auto receiver = transceiver->receiver();
    if (receiver == nullptr || receiver->track() == nullptr) return;
    auto track = receiver->track();
    AddRemoteTrack(track);
    Emit(handle_, "track", {{"track", track->id()},
                            {"kind", track->kind()},
                            {"mid", transceiver->mid().value_or("")}});
}

namespace {

// Verbs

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
    explicit AudioStatsCb(std::string handle) : handle_(std::move(handle)) {}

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
            AudioTotals& was = Prev()[handle_ + "/" + std::to_string(s->ssrc.value_or(0))];
            double emitted = double(now.emitted - was.emitted);
            double samples = double(now.samples - was.samples);
            RTC_LOG(LS_INFO) << "tacky: audio in " << handle_ << " ssrc " << s->ssrc.value_or(0)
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

    static void Forget(const std::string& handle) {
        auto& prev = Prev();
        for (auto it = prev.begin(); it != prev.end();) {
            it = it->first.rfind(handle + "/", 0) == 0 ? prev.erase(it) : std::next(it);
        }
    }

 private:
    static std::map<std::string, AudioTotals>& Prev() {
        static std::map<std::string, AudioTotals> prev;
        return prev;
    }
    static int Ms(double seconds, double n) { return n > 0 ? int(seconds / n * 1000) : 0; }
    static double Pct(uint64_t part, double whole) {
        return whole > 0 ? int(part / whole * 1000) / 10.0 : 0;
    }

    std::string handle_;
};

Tcl_TimerToken g_audio_stats = nullptr;

void AudioStatsTick(void*) {
    Backend* b = B();
    g_audio_stats = nullptr;
    if (!b->open) return;
    for (auto& [handle, peer] : b->peers) {
        if (peer->pc() != nullptr) peer->pc()->GetStats(make_ref_counted<AudioStatsCb>(handle).get());
    }
    // Posted, not blocking: a device that stalls the worker must not stall Tcl.
    if (!b->peers.empty() && b->adm != nullptr) {
        b->worker->PostTask([adm = b->adm] {
            uint16_t ms = 0;
            if (adm->Playing() && adm->PlayoutDelay(&ms) == 0) {
                RTC_LOG(LS_INFO) << "tacky: audio playout: device delay " << ms << " ms";
            }
        });
    }
    g_audio_stats = Tcl_CreateTimerHandler(kAudioStatsMs, AudioStatsTick, nullptr);
}

// libwebrtc terminates the device module when its last peer connection goes,
// and the PulseAudio one cannot be initialised again: its threads quit at once
// and every start waits out a 10 s timeout. A factory keeps one module for
// life, so OpCreatePeer builds a new pair when the old module is spent.
bool MakeFactory() {
    Backend* b = B();
    PeerConnectionFactoryDependencies deps;
    deps.network_thread = b->network.get();
    deps.worker_thread = b->worker.get();
    deps.signaling_thread = b->signaling.get();
    deps.env = CreateEnvironment();
    Environment env = *deps.env;
    b->adm = b->worker->BlockingCall([&] { return CreateAdm(env); });
    deps.adm = b->adm;
    EnableMediaWithDefaults(deps);
    b->factory = CreateModularPeerConnectionFactory(std::move(deps));
    return b->factory != nullptr;
}

int OpOpen(Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]) {
    Backend* b = B();
    b->frame_dir = Opt(objc, objv, 2, "-frame-dir");
    if (b->open) return TCL_OK;
    // Streams a crashed run left in the frame directory refuse connections:
    // gone before this run opens its own (the backend's, as the directory's
    // streams are; taco only makes the directory).
    if (!b->frame_dir.empty()) tfs_stream_sweep(b->frame_dir.c_str());
    b->network = Thread::CreateWithSocketServer();
    b->worker = Thread::Create();
    b->signaling = Thread::Create();
    if (!b->network->Start() || !b->worker->Start() || !b->signaling->Start()) {
        Tcl_SetResult(ip, const_cast<char*>("webrtc threads failed to start"), TCL_STATIC);
        return TCL_ERROR;
    }
    if (!MakeFactory()) {
        Tcl_SetResult(ip, const_cast<char*>("peer connection factory failed"), TCL_STATIC);
        return TCL_ERROR;
    }
    b->open = true;
    g_audio_stats = Tcl_CreateTimerHandler(kAudioStatsMs, AudioStatsTick, nullptr);
    return TCL_OK;
}

void OpClose() {
    Backend* b = B();
    if (!b->open) return;
    if (g_audio_stats != nullptr) Tcl_DeleteTimerHandler(g_audio_stats);
    g_audio_stats = nullptr;
    for (auto& [handle, peer] : b->peers) {
        if (peer->pc() != nullptr) peer->pc()->Close();
    }
    b->peers.clear();
    VideoCloseAll();
    b->factory = nullptr;
    b->adm = nullptr;
    b->signaling.reset();
    b->worker.reset();
    b->network.reset();
    b->open = false;
}

int OpCreatePeer(Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]) {
    Backend* b = B();
    if (!b->open) {
        Tcl_SetResult(ip, const_cast<char*>("webrtc backend is not open"), TCL_STATIC);
        return TCL_ERROR;
    }
    // A failed rebuild leaves no factory: made again, whatever the ADM says.
    if (b->factory == nullptr ||
        (b->peers.empty() && b->adm != nullptr &&
         !b->worker->BlockingCall([&] { return b->adm->Initialized(); }))) {
        b->factory = nullptr;
        b->adm = nullptr;
        if (!MakeFactory()) {
            Tcl_SetResult(ip, const_cast<char*>("peer connection factory failed"), TCL_STATIC);
            return TCL_ERROR;
        }
    }
    std::string handle = Tcl_GetString(objv[2]);
    // A second peer under a live handle used to replace the first in the
    // map, destroying a Peer whose connection was never closed while
    // libwebrtc could still call it back: refused instead.
    if (b->peers.count(handle) != 0) {
        Tcl_SetObjResult(ip, Tcl_ObjPrintf("peer %s already exists; close it first",
                                           handle.c_str()));
        return TCL_ERROR;
    }
    auto peer = std::make_unique<Peer>(handle);

    // A data-only pc (JINGLE-FT.md §2.5): no transceivers are added; the
    // SCTP transport comes with the channel, and libwebrtc writes the
    // m=application line by itself.
    peer->data_only = Opt(objc, objv, 3, "-data", "0") == "1";

    PeerConnectionInterface::RTCConfiguration cfg;
    cfg.sdp_semantics = SdpSemantics::kUnifiedPlan;
    for (int i = 3; i + 1 < objc; i += 2) {
        if (std::string(Tcl_GetString(objv[i])) != "-ice-servers") continue;
        Tcl_Size n = 0;
        Tcl_Obj** items = nullptr;
        if (Tcl_ListObjGetElements(ip, objv[i + 1], &n, &items) != TCL_OK) continue;
        for (Tcl_Size j = 0; j < n; j++) {
            cfg.servers.push_back(ParseIceServer(Tcl_GetString(items[j])));
        }
    }

    Peer* raw = peer.get();
    auto result = b->factory->CreatePeerConnectionOrError(
        cfg, PeerConnectionDependencies(raw));
    if (!result.ok()) {
        Tcl_SetResult(ip, const_cast<char*>(result.error().message()), TCL_VOLATILE);
        return TCL_ERROR;
    }
    peer->set_pc(result.MoveValue());
    b->peers[handle] = std::move(peer);
    return TCL_OK;
}

void OpClosePeer(const std::string& handle) {
    Backend* b = B();
    auto it = b->peers.find(handle);
    if (it == b->peers.end()) return;
    if (it->second->pc() != nullptr) it->second->pc()->Close();
    b->peers.erase(it);
    b->signaling->PostTask([handle] { AudioStatsCb::Forget(handle); });
}

// A transceiver from the peer's offer is sent on instead of adding one.
bool AudioAddTrack(Peer* peer, const std::string& track,
                   scoped_refptr<RtpTransceiverInterface> transceiver, std::string* err) {
    Backend* b = B();
    auto source = b->factory->CreateAudioSource(AudioOptions());
    // The peer's track already has that id.
    auto audio = b->factory->CreateAudioTrack(
        transceiver != nullptr ? "tacky-audio" : track, source.get());
    if (transceiver != nullptr) {
        if (!transceiver->sender()->SetTrack(audio.get())) {
            *err = "audio track could not be set";
            return false;
        }
        transceiver->sender()->SetStreams({"tacky"});
        RTCError e = transceiver->SetDirectionWithError(RtpTransceiverDirection::kSendRecv);
        if (!e.ok()) {
            *err = e.message();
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
    return true;
}

void OpAddTrack(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    std::string track = Tcl_GetString(objv[3]);
    std::string kind = Opt(objc, objv, 4, "-kind", "audio");
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    if (kind == "video") {
        if (!VideoAddTrack(peer, track)) {
            EmitError(handle, "addTrack", "video track could not be created", true);
        }
        return;
    }
    std::string err;
    if (!AudioAddTrack(peer, track, nullptr, &err)) {
        EmitError(handle, "addTrack", err, true);
    }
}

// Transceivers from a peer's offer only receive, and taco's callee adds no
// tracks. Send on each, as libdatachannel does, keyed by the peer's track id
// that the track event carries and attach is called with.
void SendOnOfferedLines(Peer* peer) {
    for (auto& transceiver : peer->pc()->GetTransceivers()) {
        if (transceiver->stopped() || transceiver->sender()->track() != nullptr) continue;
        auto remote = transceiver->receiver()->track();
        if (remote == nullptr) continue;
        bool ok = false;
        std::string err;
        if (remote->kind() == MediaStreamTrackInterface::kVideoKind) {
            ok = VideoAddTrack(peer, remote->id(), transceiver);
            if (!ok) err = "video track could not be created";
        } else if (remote->kind() == MediaStreamTrackInterface::kAudioKind) {
            ok = AudioAddTrack(peer, remote->id(), transceiver, &err);
        } else {
            continue;
        }
        if (!ok) {
            EmitError(peer->handle(), "setRemoteDescription",
                      "no " + remote->kind() + " sent on " +
                          transceiver->mid().value_or("?") + ": " + err,
                      false);
        }
    }
}

// Without -type libwebrtc picks offer or answer.
void OpSetLocalDescription(const std::string& handle) {
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    peer->pc()->SetLocalDescription(
        make_ref_counted<LocalObs>(handle, scoped_refptr<PeerConnectionInterface>(peer->pc())));
}

void OpSetRemoteDescription(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    std::string sdp = Opt(objc, objv, 3, "-sdp");
    std::string type = Opt(objc, objv, 3, "-type");
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    std::optional<SdpType> parsed = SdpTypeFromString(type);
    if (!parsed.has_value()) {
        EmitError(handle, "setRemoteDescription", "unknown sdp type: " + type, true,
                  {{"sdpType", type}});
        return;
    }
    SdpParseError err;
    std::unique_ptr<SessionDescriptionInterface> desc =
        CreateSessionDescription(*parsed, sdp, &err);
    if (desc == nullptr) {
        EmitError(handle, "setRemoteDescription", err.description, true, {{"sdpType", type}});
        return;
    }
    auto obs = make_ref_counted<RemoteObs>(handle, type);
    peer->pc()->SetRemoteDescription(std::move(desc), obs);
    // Before the caller asks for the answer.
    if (*parsed != SdpType::kOffer) return;
    if (!obs->done.Wait(TimeDelta::Seconds(5))) {
        EmitError(handle, "setRemoteDescription", "timed out; nothing sent on the offered lines",
                  false);
        return;
    }
    if (!obs->ok) return;
    SendOnOfferedLines(peer);
}

// A rejected candidate is not fatal.
void OpAddRemoteCandidate(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    std::string cand = Opt(objc, objv, 3, "-candidate");
    std::string mid = Opt(objc, objv, 3, "-mid");
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    SdpParseError err;
    std::unique_ptr<IceCandidate> parsed(IceCandidate::Create(mid, 0, cand, &err));
    if (parsed == nullptr) {
        EmitError(handle, "addRemoteCandidate", err.description, false);
        return;
    }
    peer->pc()->AddIceCandidate(std::move(parsed), [handle](RTCError e) {
        if (!e.ok()) EmitError(handle, "addRemoteCandidate", e.message(), false);
    });
}

// Data channel (JINGLE-FT.md §2.5). The initiator opens one before its offer;
// the responder gets the peer's through OnDataChannel. Label `file`, protocol
// `xmpp-jingle`, ordered and reliable, which is DataChannelInit's default.
void OpOpenDataChannel(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    std::string label = Opt(objc, objv, 3, "-label", "file");
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    DataChannelInit init;
    init.ordered = true;
    init.protocol = "xmpp-jingle";
    auto result = peer->pc()->CreateDataChannelOrError(label, &init);
    if (!result.ok()) {
        EmitError(handle, "openDataChannel", result.error().message(), true);
        return;
    }
    peer->SetChannel(result.MoveValue());
}

// One message. Bytes go as they are (a Tcl byte array, binary on the wire).
// The send is queued to the network thread; a failure comes back as a
// non-fatal error since the channel itself may still be fine. After the
// send, the buffer is checked against the low mark: a buffer that has
// already drained would otherwise never report the drop.
void OpSendData(int objc, Tcl_Obj* const objv[]) {
    std::string handle = Tcl_GetString(objv[2]);
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    if (objc < 4) {
        EmitError(handle, "sendData", "no bytes", false);
        return;
    }
    scoped_refptr<DataChannelInterface> c = peer->Channel();
    if (c == nullptr || c->state() != DataChannelInterface::kOpen) {
        EmitError(handle, "sendData", "data channel is not open", false);
        return;
    }
    Tcl_Size len = 0;
    // Tcl 9's Tcl_GetByteArrayFromObj answers NULL and no length for a value
    // with a character outside a byte; that used to go out as an empty
    // message with nothing said (review 2026-09-28 L7).
    const unsigned char* bytes = Tcl_GetBytesFromObj(nullptr, objv[3], &len);
    if (bytes == nullptr) {
        EmitError(handle, "sendData", "not a byte array", false);
        return;
    }
    DataBuffer buffer(CopyOnWriteBuffer(bytes, static_cast<size_t>(len)), true);
    c->SendAsync(std::move(buffer), [handle](RTCError e) {
        if (!e.ok()) EmitError(handle, "sendData", e.message(), false);
    });
    peer->data_above = true;
    if (c->buffered_amount() < DATA_LOW_MARK && peer->data_above.exchange(false)) {
        Emit(handle, "dataLow", {});
    }
}

void OpCloseData(const std::string& handle) {
    Peer* peer = Find(handle);
    if (peer == nullptr) return;
    scoped_refptr<DataChannelInterface> c = peer->Channel();
    if (c == nullptr) return;
    // The observer stays: the close reaches Tcl as `dataChannel closed`.
    c->Close();
}

// Test hook: emit one synthetic event, as mock_rtc.tcl does for rtc.
int OpTestDrive(Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]) {
    if (objc < 4) {
        Tcl_WrongNumArgs(ip, 2, objv, "pc what ?arg ...?");
        return TCL_ERROR;
    }
    std::string pc = Tcl_GetString(objv[2]);
    std::string what = Tcl_GetString(objv[3]);
    auto arg = [&](int i) -> std::string { return objc > i ? Tcl_GetString(objv[i]) : ""; };
    if (what == "localDescription") {
        EmitNow(pc, "localDescription", {{"sdp", arg(4)}, {"sdpType", arg(5)}});
    } else if (what == "iceCandidate") {
        std::string mid = arg(5);
        if (mid.empty()) mid = "0";
        EmitNow(pc, "iceCandidate", {{"candidate", arg(4)}, {"mid", mid}});
    } else if (what == "connectionState") {
        EmitNow(pc, "connectionState", {{"state", arg(4)}});
    } else if (what == "gatheringState") {
        EmitNow(pc, "gatheringState", {{"state", arg(4)}});
    } else if (what == "remoteTrack") {
        static int seq = 0;
        std::string id = "wt" + std::to_string(++seq);
        EmitNow(pc, "track",
                {{"track", id}, {"kind", arg(4)}, {"mid", std::to_string(seq)}});
        Tcl_SetObjResult(ip, Tcl_NewStringObj(id.c_str(), -1));
    } else if (what == "dataChannel") {
        EmitNow(pc, "dataChannel", {{"state", arg(4)}, {"label", "file"}});
    } else if (what == "dataMessage") {
        std::string bytes;
        if (objc > 4) {
            Tcl_Size len = 0;
            const unsigned char* raw = Tcl_GetByteArrayFromObj(objv[4], &len);
            if (raw != nullptr) bytes.assign(reinterpret_cast<const char*>(raw), static_cast<size_t>(len));
        }
        EmitNowBytes(pc, "dataMessage", {}, "bytes", bytes);
    } else if (what == "dataLow") {
        EmitNow(pc, "dataLow", {});
    } else {
        Tcl_SetResult(ip, const_cast<char*>("cannot drive that"), TCL_STATIC);
        return TCL_ERROR;
    }
    return TCL_OK;
}

// Test hooks: RTP counters and frame stream counts.
class StatsCb : public RTCStatsCollectorCallback {
 public:
    uint64_t sent = 0, received = 0, bytes_sent = 0, bytes_received = 0;
    Event done;
    void OnStatsDelivered(const scoped_refptr<const RTCStatsReport>& report) override {
        for (auto* s : report->GetStatsOfType<RTCOutboundRtpStreamStats>()) {
            sent += s->packets_sent.value_or(0);
            bytes_sent += s->bytes_sent.value_or(0);
        }
        for (auto* s : report->GetStatsOfType<RTCInboundRtpStreamStats>()) {
            received += s->packets_received.value_or(0);
            bytes_received += s->bytes_received.value_or(0);
        }
        done.Set();
    }
};

int OpTestStats(Tcl_Interp* ip, const std::string& handle) {
    Peer* peer = Find(handle);
    if (peer == nullptr) return TCL_OK;
    auto cb = make_ref_counted<StatsCb>();
    peer->pc()->GetStats(cb.get());
    cb->done.Wait(TimeDelta::Seconds(5));
    Tcl_SetObjResult(ip, Tcl_ObjPrintf(
        "packets_sent %llu packets_received %llu bytes_sent %llu bytes_received %llu",
        (unsigned long long)cb->sent, (unsigned long long)cb->received,
        (unsigned long long)cb->bytes_sent, (unsigned long long)cb->bytes_received));
    return TCL_OK;
}

int OpTestStreams(Tcl_Interp* ip, const std::string& handle) {
    Peer* peer = Find(handle);
    if (peer == nullptr) return TCL_OK;
    uint64_t preview = 0, incoming = 0;
    VideoStreamCounts(peer, &preview, &incoming);
    Tcl_SetObjResult(ip, Tcl_ObjPrintf("preview %llu incoming %llu",
                                       (unsigned long long)preview,
                                       (unsigned long long)incoming));
    return TCL_OK;
}

int OpCmd(void*, Tcl_Interp* ip, int objc, Tcl_Obj* const objv[]) {
    if (objc < 2) {
        Tcl_WrongNumArgs(ip, 1, objv, "op ?arg ...?");
        return TCL_ERROR;
    }
    std::string op = Tcl_GetString(objv[1]);

    if (op == "Open") return OpOpen(ip, objc, objv);
    if (op == "Close") { OpClose(); return TCL_OK; }
    if (op == "Capabilities") {
        Tcl_SetObjResult(ip, Tcl_NewStringObj(
            "audioDevices 1 audioVolume 1 cameras 1 videoDevice 1 videoChannel 1 "
            "sharedCapture 1 preview 1 autoAnswer 0 sdpSanitize 0 trickleIce 1 dataChannel 1 "
            "iceRestart 1 audioCalls 1 videoCalls 1", -1));
        return TCL_OK;
    }
    if (op == "Codecs") {
        // H.264 is off in the prebuilt.
        Tcl_SetObjResult(ip, Tcl_NewStringObj("audio opus video {vp8 vp9 av1}", -1));
        return TCL_OK;
    }
    if (op == "PayloadTypes") {
        // libwebrtc's own defaults; what a Muji conference is announced with.
        // Each session still negotiates its ids on its own.
        Tcl_SetObjResult(ip, Tcl_NewStringObj(
            "audio {{id 111 name opus clockrate 48000 channels 2}} "
            "video {{id 96 name VP8 clockrate 90000} {id 98 name VP9 clockrate 90000} "
            "{id 35 name AV1 clockrate 90000}}", -1));
        return TCL_OK;
    }
    if (op == "test-drive") return OpTestDrive(ip, objc, objv);
    if (op == "EnumerateAudioDevices") { AudioEnumerate(objc, objv); return TCL_OK; }
    if (op == "EnumerateCameras") { VideoEnumerate(objc, objv); return TCL_OK; }
    if (op == "test-recv-cap") {
        // Test hook: the receive cap of channels made from now on (default
        // RecvBudget::kDefaultCap); answers the cap in force.
        if (objc > 2) {
            Tcl_WideInt cap = 0;
            if (Tcl_GetWideIntFromObj(ip, objv[2], &cap) != TCL_OK) return TCL_ERROR;
            g_recv_cap = cap > 0 ? static_cast<uint64_t>(cap) : RecvBudget::kDefaultCap;
        }
        Tcl_SetObjResult(ip, Tcl_NewWideIntObj(static_cast<Tcl_WideInt>(g_recv_cap.load())));
        return TCL_OK;
    }
    if (op == "test-camera") {
        int open = 0, opens = 0, users = 0;
        uint64_t preview = 0;
        VideoCameraState(&open, &opens, &users, &preview);
        Tcl_SetObjResult(ip, Tcl_ObjPrintf("open %d opens %d users %d preview %llu", open,
                                           opens, users, (unsigned long long)preview));
        return TCL_OK;
    }

    if (objc < 3) {
        Tcl_WrongNumArgs(ip, 1, objv, "op handle ?arg ...?");
        return TCL_ERROR;
    }
    std::string handle = Tcl_GetString(objv[2]);
    // These three read the track from objv[3] unchecked; without it they read
    // past the arguments (review 2026-10-05 L3).
    if ((op == "AddTrack" || op == "AttachVideoSender" || op == "AttachVideoReceiver") &&
        objc < 4) {
        Tcl_WrongNumArgs(ip, 1, objv, "op handle track ?-option value ...?");
        return TCL_ERROR;
    }

    if (op == "test-stats") return OpTestStats(ip, handle);
    if (op == "test-streams") return OpTestStreams(ip, handle);
    if (op == "CreatePeer") return OpCreatePeer(ip, objc, objv);
    if (op == "ClosePeer") { OpClosePeer(handle); return TCL_OK; }
    if (op == "AddTrack") { OpAddTrack(objc, objv); return TCL_OK; }
    if (op == "SetLocalDescription") { OpSetLocalDescription(handle); return TCL_OK; }
    if (op == "SetRemoteDescription") { OpSetRemoteDescription(objc, objv); return TCL_OK; }
    if (op == "AddRemoteCandidate") { OpAddRemoteCandidate(objc, objv); return TCL_OK; }
    if (op == "OpenDataChannel") { OpOpenDataChannel(objc, objv); return TCL_OK; }
    if (op == "SendData") { OpSendData(objc, objv); return TCL_OK; }
    if (op == "CloseData") { OpCloseData(handle); return TCL_OK; }
    if (op == "AttachAudio") { AudioAttach(objc, objv); return TCL_OK; }
    if (op == "SetAudioDevice") { AudioSetDevice(objc, objv); return TCL_OK; }
    if (op == "SetAudioVolume") { AudioSetVolume(objc, objv); return TCL_OK; }
    if (op == "AttachVideoSender") { VideoAttachSender(objc, objv); return TCL_OK; }
    if (op == "AttachVideoReceiver") { VideoAttachReceiver(objc, objv); return TCL_OK; }
    if (op == "SetVideoEnabled") { VideoSetEnabled(objc, objv); return TCL_OK; }
    if (op == "SetVideoDevice") { VideoSetDevice(objc, objv); return TCL_OK; }
    if (op == "OpenPreview") { VideoOpenPreview(objc, objv); return TCL_OK; }
    if (op == "ClosePreview") { VideoClosePreview(handle); return TCL_OK; }

    Tcl_SetObjResult(ip, Tcl_ObjPrintf("unknown media op: %s", op.c_str()));
    return TCL_ERROR;
}

void BackendDeleted(void*) {
    LogDetach();
    OpClose();
}

}  // namespace
}  // namespace tackywebrtc

#if defined(_WIN32)
extern "C" __declspec(dllexport)
#else
extern "C" __attribute__((visibility("default")))
#endif
int Tackymediawebrtc_Init(Tcl_Interp* ip) {
    if (Tcl_InitStubs(ip, "9.0", 0) == nullptr) return TCL_ERROR;
    // Silent until set-log-level asks for more; on Android it would go to logcat.
    webrtc::LogMessage::LogToDebug(webrtc::LS_NONE);
    webrtc::LogMessage::SetLogToStderr(false);
    tackywebrtc::B()->interp = ip;
    tackywebrtc::B()->tcl_thread = Tcl_GetCurrentThread();
    Tcl_CreateNamespace(ip, "::tacky::media::webrtc", nullptr, nullptr);
    Tcl_CreateObjCommand(ip, "::tacky::media::webrtc::Op", tackywebrtc::OpCmd, nullptr,
                         tackywebrtc::BackendDeleted);
    Tcl_CreateObjCommand(ip, "::tacky::media::webrtc::set-log-level",
                         tackywebrtc::LogSetLevelCmd, nullptr, nullptr);
    if (Tcl_GlobalEval(ip, "::tacky::media register webrtc ::tacky::media::webrtc::Op")
            != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_PkgProvide(ip, "tackymedia::webrtc", "0.1");
}
