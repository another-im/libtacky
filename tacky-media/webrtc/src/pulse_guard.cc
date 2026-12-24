// libwebrtc's PulseAudio device module (audio_device_pulse_linux.cc, in the
// prebuilt archive) starts a side on its audio thread and waits there for
// the stream to become ready, holding the module's lock:
//
//     while (pa_stream_get_state(stream) != PA_STREAM_READY) pa_threaded_mainloop_wait(..);
//
// A stream the sound server refuses or fails (no source or sink left, the
// server gone or restarting) never becomes ready, so the thread waits for
// ever; the worker thread gives up after 10 s, asks for the lock, and waits
// for ever too; and the next call that needs the worker (closing a pc, the
// Leave of issue #106) never returns, the host's backend thread with it.
//
// The module loads libpulse with dlopen and dlsym, so the library is linked
// with --wrap=dlsym and hands it functions of ours in place of some of
// libpulse's. A stream that failed or was refused reads as ready: the wait
// ends, the side counts as started and moves nothing, and audio_watch.cc
// does what it does for any device that stopped: it starts the side again,
// backing off, and says the device is lost. To the module such a stream
// takes no more playback (libpulse says (size_t)-1, which it reads as
// room), and disconnecting it, already done, succeeds.
//
// And on the dead context of a sound server that is gone libpulse
// gives no operation, NULL, and its assertions abort the process that asks
// for the state of that one or lets it go, which the module's mixer does
// (a change of the microphone's level): NULL is an operation done, with
// nothing to let go.
//
// A server just up may have no source or sink yet, so no default one: the
// module copies the default's name from NULL, and asks libpulse for a volume
// of no channels, an assertion too. It gets an empty name and one channel.
//
// The module peeks at a recording's data in libpulse's thread and drops it,
// which gives it back, in its own, under the main loop's lock. A server that
// goes in between has libpulse wait, holding that lock, for the shared memory
// the data is in to be given back: neither thread goes on, nor then does the
// worker. The data is copied and dropped at the peek.
//
// The module connects once, in its Init, and a server that restarts leaves
// it dead for good: the connection's end is noted here (SoundServer), for
// audio_watch.cc to put a new module in its place.
#include "pulse_guard.h"

#include <map>
#include <mutex>
#include <set>
#include <utility>
#include <vector>

#include <dlfcn.h>
#include <stdint.h>
#include <string.h>

#include "rtc_base/logging.h"

extern "C" {
void* __real_dlsym(void* handle, const char* name);
void* __wrap_dlsym(void* handle, const char* name);
}

using tackywebrtc::SoundServer;

namespace {

// pa_stream_state_t.
enum { kUnconnected = 0, kCreating = 1, kReady = 2, kFailed = 3, kTerminated = 4 };

int (*g_get_state)(void*);
int (*g_connect_playback)(void*, const char*, const void*, int, const void*, void*);
int (*g_connect_record)(void*, const char*, const void*, int);
int (*g_disconnect)(void*);
size_t (*g_writable_size)(void*);
int (*g_operation_state)(void*);
void (*g_operation_unref)(void*);

// The streams whose connect was refused: libpulse leaves them unconnected.
// Until their disconnect, which the module makes before it lets one go.
std::mutex g_mu;
std::set<void*>& Refused() {
    static auto* refused = new std::set<void*>;   // never destroyed
    return *refused;
}

bool Dead(void* stream) {
    int state = g_get_state(stream);
    if (state == kFailed || state == kTerminated) return true;
    std::lock_guard<std::mutex> guard(g_mu);
    return state == kUnconnected && Refused().count(stream) != 0;
}

int Connected(void* stream, int rc) {
    if (rc != 0) RTC_LOG(LS_WARNING) << "tacky-media: the sound server refused an audio stream";
    std::lock_guard<std::mutex> guard(g_mu);
    if (rc != 0) Refused().insert(stream);
    else Refused().erase(stream);
    return rc;
}

int GetState(void* stream) { return Dead(stream) ? static_cast<int>(kReady) : g_get_state(stream); }

int ConnectPlayback(void* stream, const char* device, const void* attr, int flags, const void* volume,
                    void* sync) {
    return Connected(stream, g_connect_playback(stream, device, attr, flags, volume, sync));
}

int ConnectRecord(void* stream, const char* device, const void* attr, int flags) {
    return Connected(stream, g_connect_record(stream, device, attr, flags));
}

int Disconnect(void* stream) {
    if (!Dead(stream)) return g_disconnect(stream);
    std::lock_guard<std::mutex> guard(g_mu);
    Refused().erase(stream);
    return 0;
}

int (*g_peek)(void*, const void**, size_t*);
int (*g_drop)(void*);
void (*g_stream_unref)(void*);

// What each recording was last peeked at, under g_mu; the module reads it
// until its next peek of that stream or the stream's end.
std::map<void*, std::vector<char>>& Peeked() {
    static auto* peeked = new std::map<void*, std::vector<char>>;   // never destroyed
    return *peeked;
}

// Under the main loop's lock.
int Peek(void* stream, const void** data, size_t* size) {
    int rc = g_peek(stream, data, size);
    if (rc != 0 || *size == 0) return rc;
    {
        std::lock_guard<std::mutex> guard(g_mu);
        std::vector<char>& copy = Peeked()[stream];
        // NULL is a hole in the recording: silence.
        if (*data == nullptr) copy.assign(*size, 0);
        else copy.assign(static_cast<const char*>(*data), static_cast<const char*>(*data) + *size);
        *data = copy.data();
    }
    g_drop(stream);
    return 0;
}

int Drop(void*) { return 0; }

void StreamUnref(void* stream) {
    {
        std::lock_guard<std::mutex> guard(g_mu);
        Peeked().erase(stream);
    }
    g_stream_unref(stream);
}

// A module's context and the state callback it set, which ours goes before.
struct Context {
    std::shared_ptr<SoundServer> server;
    void (*cb)(void*, void*);
    void* arg;
};
thread_local std::shared_ptr<SoundServer> t_server;   // SoundServerScope's
std::map<void*, Context>& Contexts() {                // under g_mu
    static auto* contexts = new std::map<void*, Context>;   // never destroyed
    return *contexts;
}

// pa_context_state_t's READY, FAILED and TERMINATED.
enum { kContextReady = 4, kContextFailed = 5, kContextTerminated = 6 };

int (*g_context_state)(void*);
void (*g_set_context_callback)(void*, void (*)(void*, void*), void*);
void (*g_context_unref)(void*);
void* g_libpulse;   // the module's handle of it

void OnContextState(void* context, void*) {
    Context c;
    {
        std::lock_guard<std::mutex> guard(g_mu);
        auto it = Contexts().find(context);
        if (it == Contexts().end()) return;
        c = it->second;
    }
    // Noted before the module hears of it, which wakes whoever waits.
    if (g_context_state(context) >= kContextFailed) c.server->gone = true;
    if (c.cb != nullptr) c.cb(context, c.arg);
}

// The main loops of modules with a SoundServer, under g_mu.
std::map<void*, std::shared_ptr<SoundServer>>& Loops() {
    static auto* loops = new std::map<void*, std::shared_ptr<SoundServer>>;   // never destroyed
    return *loops;
}

void* (*g_loop_new)();
void (*g_loop_free)(void*);
void (*g_loop_lock)(void*);
void (*g_loop_unlock)(void*);
int (*g_context_connect)(void*, const char*, int, const void*);
void (*g_context_disconnect)(void*);

void* LoopNew() {
    void* loop = g_loop_new();
    if (loop == nullptr || t_server == nullptr) return loop;
    {
        std::lock_guard<std::mutex> guard(t_server->loop_mu);
        t_server->loop = loop;
    }
    std::lock_guard<std::mutex> guard(g_mu);
    Loops()[loop] = t_server;
    return loop;
}

void LoopFree(void* loop) {
    std::shared_ptr<SoundServer> server;
    {
        std::lock_guard<std::mutex> guard(g_mu);
        auto it = Loops().find(loop);
        if (it != Loops().end()) {
            server = std::move(it->second);
            Loops().erase(it);
        }
    }
    if (server != nullptr) {
        // An End under way is let finish.
        std::lock_guard<std::mutex> guard(server->loop_mu);
        server->loop = nullptr;
    }
    g_loop_free(loop);
}

// The module's next three calls are made under its loop's lock.
int ContextConnect(void* context, const char* name, int flags, const void* api) {
    {
        std::lock_guard<std::mutex> guard(g_mu);
        auto it = Contexts().find(context);
        if (it != Contexts().end() && it->second.server->ended) return -1;
    }
    return g_context_connect(context, name, flags, api);
}

void SetContextCallback(void* context, void (*cb)(void*, void*), void* arg) {
    if (t_server == nullptr) {
        g_set_context_callback(context, cb, arg);
        return;
    }
    t_server->asked = true;
    t_server->context = context;
    {
        std::lock_guard<std::mutex> guard(g_mu);
        Contexts()[context] = Context{t_server, cb, arg};
    }
    g_set_context_callback(context, &OnContextState, nullptr);
}

void ContextUnref(void* context) {
    {
        std::lock_guard<std::mutex> guard(g_mu);
        auto it = Contexts().find(context);
        if (it != Contexts().end()) {
            it->second.server->context = nullptr;
            Contexts().erase(it);
        }
    }
    g_context_unref(context);
}

size_t WritableSize(void* stream) { return Dead(stream) ? 0 : g_writable_size(stream); }

// pa_operation_state_t's DONE.
int OperationState(void* operation) { return operation == nullptr ? 1 : g_operation_state(operation); }

void OperationUnref(void* operation) {
    if (operation != nullptr) g_operation_unref(operation);
}

// pa_server_info.
struct ServerInfo {
    const char *user_name, *host_name, *server_version, *server_name;
    struct { int format; uint32_t rate; uint8_t channels; } sample_spec;
    const char *default_sink_name, *default_source_name;
    uint32_t cookie;
    struct { uint8_t channels; int map[32]; } channel_map;
};
using ServerInfoFn = void (*)(void*, const ServerInfo*, void*);
void* (*g_server_info)(void*, ServerInfoFn, void*);
std::atomic<ServerInfoFn> g_on_server_info{nullptr};   // the module's one callback

void OnServerInfo(void* context, const ServerInfo* info, void* arg) {
    ServerInfo named = *info;
    if (named.default_sink_name == nullptr) named.default_sink_name = "";
    if (named.default_source_name == nullptr) named.default_source_name = "";
    g_on_server_info.load()(context, &named, arg);
}

void* GetServerInfo(void* context, ServerInfoFn cb, void* arg) {
    g_on_server_info = cb;
    return g_server_info(context, &OnServerInfo, arg);
}

void* (*g_cvolume_set)(void*, unsigned, uint32_t);
void* CvolumeSet(void* volumes, unsigned channels, uint32_t volume) {
    return g_cvolume_set(volumes, channels == 0 ? 1 : channels, volume);
}

template <typename F>
void* Swap(F* real, void* found, F ours) {
    memcpy(real, &found, sizeof(found));
    void* out;
    memcpy(&out, &ours, sizeof(out));
    return out;
}

template <typename F>
bool Find(F* fn, const char* name) {
    void* found = __real_dlsym(g_libpulse, name);
    memcpy(fn, &found, sizeof(found));
    return found != nullptr;
}

}  // namespace

namespace tackywebrtc {

SoundServerScope::SoundServerScope(std::shared_ptr<SoundServer> server) { t_server = std::move(server); }
SoundServerScope::~SoundServerScope() { t_server = nullptr; }

// The module waits on its loop's condition, which gives the lock up; libpulse
// ends every operation of a context that is disconnected and tells the
// module, whose waits all look again then. Ended before the module connects,
// it does not (ContextConnect, under the same lock).
void SoundServer::End() {
    ended = true;
    std::lock_guard<std::mutex> guard(loop_mu);
    if (loop == nullptr) return;
    g_loop_lock(loop);
    if (context != nullptr) g_context_disconnect(context);
    g_loop_unlock(loop);
}

// On a main loop run right here, so that no wait of it is without end, as
// each of the module's own is; and quiet, where every failed Init of the
// module is three errors in the host's log.
bool SoundServerAnswers(const std::function<bool()>& stop) {
    void* (*loop_new)();
    void* (*loop_api)(void*);
    int (*loop_prepare)(void*, int);
    int (*loop_poll)(void*);
    int (*loop_dispatch)(void*);
    void (*loop_free)(void*);
    void* (*context_new)(void*, const char*);
    if (g_libpulse == nullptr || !Find(&loop_new, "pa_mainloop_new") ||
        !Find(&loop_api, "pa_mainloop_get_api") || !Find(&loop_prepare, "pa_mainloop_prepare") ||
        !Find(&loop_poll, "pa_mainloop_poll") || !Find(&loop_dispatch, "pa_mainloop_dispatch") ||
        !Find(&loop_free, "pa_mainloop_free") || !Find(&context_new, "pa_context_new")) {
        return false;
    }
    void* loop = loop_new();
    if (loop == nullptr) return false;
    void* context = context_new(loop_api(loop), "tacky-media");
    int state = kContextFailed;
    if (context != nullptr) {
        const int kNoAutospawn = 1, kPollUs = 50000;
        if (g_context_connect(context, nullptr, kNoAutospawn, nullptr) >= 0) {
            for (int waited = 0; waited < 10 * 1000 * 1000; waited += kPollUs) {
                state = g_context_state(context);
                if (state >= kContextReady || stop()) break;
                // Each step waits kPollUs at most; one that something
                // happened in counts as that long too.
                if (loop_prepare(loop, kPollUs) < 0 || loop_poll(loop) < 0 || loop_dispatch(loop) < 0) break;
            }
        }
        g_context_disconnect(context);
        g_context_unref(context);
    }
    loop_free(loop);
    return state == kContextReady;
}

}  // namespace tackywebrtc

// Every dlsym of the library's comes here; only these of libpulse's are swapped.
void* __wrap_dlsym(void* handle, const char* name) {
    void* found = __real_dlsym(handle, name);
    if (found == nullptr || name == nullptr || strncmp(name, "pa_", 3) != 0) return found;
    g_libpulse = handle;
    if (strcmp(name, "pa_context_get_state") == 0) {
        memcpy(&g_context_state, &found, sizeof(found));
        return found;
    }
    if (strcmp(name, "pa_threaded_mainloop_lock") == 0) {
        memcpy(&g_loop_lock, &found, sizeof(found));
        return found;
    }
    if (strcmp(name, "pa_threaded_mainloop_unlock") == 0) {
        memcpy(&g_loop_unlock, &found, sizeof(found));
        return found;
    }
    if (strcmp(name, "pa_context_disconnect") == 0) {
        memcpy(&g_context_disconnect, &found, sizeof(found));
        return found;
    }
    if (strcmp(name, "pa_threaded_mainloop_new") == 0) return Swap(&g_loop_new, found, &LoopNew);
    if (strcmp(name, "pa_threaded_mainloop_free") == 0) return Swap(&g_loop_free, found, &LoopFree);
    if (strcmp(name, "pa_context_connect") == 0) return Swap(&g_context_connect, found, &ContextConnect);
    if (strcmp(name, "pa_context_set_state_callback") == 0) {
        return Swap(&g_set_context_callback, found, &SetContextCallback);
    }
    if (strcmp(name, "pa_context_unref") == 0) return Swap(&g_context_unref, found, &ContextUnref);
    if (strcmp(name, "pa_context_get_server_info") == 0) return Swap(&g_server_info, found, &GetServerInfo);
    if (strcmp(name, "pa_cvolume_set") == 0) return Swap(&g_cvolume_set, found, &CvolumeSet);
    if (strcmp(name, "pa_stream_get_state") == 0) return Swap(&g_get_state, found, &GetState);
    if (strcmp(name, "pa_stream_connect_playback") == 0) {
        return Swap(&g_connect_playback, found, &ConnectPlayback);
    }
    if (strcmp(name, "pa_stream_connect_record") == 0) return Swap(&g_connect_record, found, &ConnectRecord);
    if (strcmp(name, "pa_stream_disconnect") == 0) return Swap(&g_disconnect, found, &Disconnect);
    if (strcmp(name, "pa_stream_peek") == 0) return Swap(&g_peek, found, &Peek);
    if (strcmp(name, "pa_stream_drop") == 0) return Swap(&g_drop, found, &Drop);
    if (strcmp(name, "pa_stream_unref") == 0) return Swap(&g_stream_unref, found, &StreamUnref);
    if (strcmp(name, "pa_stream_writable_size") == 0) return Swap(&g_writable_size, found, &WritableSize);
    if (strcmp(name, "pa_operation_get_state") == 0) return Swap(&g_operation_state, found, &OperationState);
    if (strcmp(name, "pa_operation_unref") == 0) return Swap(&g_operation_unref, found, &OperationUnref);
    return found;
}
