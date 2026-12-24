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
#include <mutex>
#include <set>

#include <dlfcn.h>
#include <string.h>

#include "rtc_base/logging.h"

extern "C" {
void* __real_dlsym(void* handle, const char* name);
void* __wrap_dlsym(void* handle, const char* name);
}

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

size_t WritableSize(void* stream) { return Dead(stream) ? 0 : g_writable_size(stream); }

// pa_operation_state_t's DONE.
int OperationState(void* operation) { return operation == nullptr ? 1 : g_operation_state(operation); }

void OperationUnref(void* operation) {
    if (operation != nullptr) g_operation_unref(operation);
}

template <typename F>
void* Swap(F* real, void* found, F ours) {
    memcpy(real, &found, sizeof(found));
    void* out;
    memcpy(&out, &ours, sizeof(out));
    return out;
}

}  // namespace

// Every dlsym of the library's comes here; only these of libpulse's are swapped.
void* __wrap_dlsym(void* handle, const char* name) {
    void* found = __real_dlsym(handle, name);
    if (found == nullptr || name == nullptr || strncmp(name, "pa_", 3) != 0) return found;
    if (strcmp(name, "pa_stream_get_state") == 0) return Swap(&g_get_state, found, &GetState);
    if (strcmp(name, "pa_stream_connect_playback") == 0) {
        return Swap(&g_connect_playback, found, &ConnectPlayback);
    }
    if (strcmp(name, "pa_stream_connect_record") == 0) return Swap(&g_connect_record, found, &ConnectRecord);
    if (strcmp(name, "pa_stream_disconnect") == 0) return Swap(&g_disconnect, found, &Disconnect);
    if (strcmp(name, "pa_stream_writable_size") == 0) return Swap(&g_writable_size, found, &WritableSize);
    if (strcmp(name, "pa_operation_get_state") == 0) return Swap(&g_operation_state, found, &OperationState);
    if (strcmp(name, "pa_operation_unref") == 0) return Swap(&g_operation_unref, found, &OperationUnref);
    return found;
}
