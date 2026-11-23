// The shared screen on Linux: xdg-desktop-portal's ScreenCast interface
// over the session bus (CreateSession, SelectSources, Start -- where the
// user picks a screen or a window -- and OpenPipeWireRemote), then the
// PipeWire node it names consumed as raw RGB frames, converted to I420 for
// the sender. Inside a Flatpak the portal is the only way to a screen, and
// it needs no extra permission.
//
// libdbus-1 and libpipewire-0.3 are loaded with dlopen when a screen is
// first asked for, their few functions by name: the library links and runs
// without them (an AppImage on a system with neither, the build container),
// and asking then answers why not. Their structs and constants are written
// out in screen_pod.h and below, from their stable ABIs.
#include "screen.h"

#if defined(WEBRTC_LINUX) && !defined(WEBRTC_ANDROID)

#include <dlfcn.h>
#include <sys/mman.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

#include "api/video/i420_buffer.h"
#include "rtc_base/logging.h"
#include "rtc_base/time_utils.h"
#include "screen_pod.h"
#include "third_party/libyuv/include/libyuv/convert.h"

namespace tackywebrtc {
namespace {
using namespace webrtc;

// ---- libdbus-1 -------------------------------------------------------------

struct DBusError {
    const char* name;
    const char* message;
    unsigned int dummy;
    void* padding1;
};
// DBusMessageIter is 72 bytes on LP64; room to spare, aligned for pointers.
struct DBusIter {
    alignas(void*) unsigned char opaque[128];
};
typedef struct DBusConnection DBusConnection;
typedef struct DBusMessage DBusMessage;

constexpr int kBusSession = 0;
constexpr int kTypeString = 's';
constexpr int kTypeObjectPath = 'o';
constexpr int kTypeUint32 = 'u';
constexpr int kTypeBoolean = 'b';
constexpr int kTypeVariant = 'v';
constexpr int kTypeArray = 'a';
constexpr int kTypeStruct = 'r';
constexpr int kTypeDictEntry = 'e';
constexpr int kTypeUnixFd = 'h';

struct Dbus {
    void* lib = nullptr;
    int (*threads_init_default)();
    void (*error_init)(DBusError*);
    unsigned (*error_is_set)(const DBusError*);
    void (*error_free)(DBusError*);
    DBusConnection* (*bus_get_private)(int, DBusError*);
    const char* (*bus_get_unique_name)(DBusConnection*);
    void (*bus_add_match)(DBusConnection*, const char*, DBusError*);
    void (*connection_set_exit_on_disconnect)(DBusConnection*, unsigned);
    DBusMessage* (*connection_send_with_reply_and_block)(DBusConnection*, DBusMessage*, int,
                                                         DBusError*);
    unsigned (*connection_read_write)(DBusConnection*, int);
    DBusMessage* (*connection_pop_message)(DBusConnection*);
    void (*connection_close)(DBusConnection*);
    void (*connection_unref)(DBusConnection*);
    DBusMessage* (*message_new_method_call)(const char*, const char*, const char*, const char*);
    void (*message_unref)(DBusMessage*);
    unsigned (*message_is_signal)(DBusMessage*, const char*, const char*);
    const char* (*message_get_path)(DBusMessage*);
    void (*message_iter_init_append)(DBusMessage*, DBusIter*);
    unsigned (*message_iter_append_basic)(DBusIter*, int, const void*);
    unsigned (*message_iter_open_container)(DBusIter*, int, const char*, DBusIter*);
    unsigned (*message_iter_close_container)(DBusIter*, DBusIter*);
    unsigned (*message_iter_init)(DBusMessage*, DBusIter*);
    int (*message_iter_get_arg_type)(DBusIter*);
    void (*message_iter_get_basic)(DBusIter*, void*);
    void (*message_iter_recurse)(DBusIter*, DBusIter*);
    unsigned (*message_iter_next)(DBusIter*);
};

// ---- libpipewire-0.3 -------------------------------------------------------

struct spa_chunk {
    uint32_t offset;
    uint32_t size;
    int32_t stride;
    int32_t flags;
};
struct spa_data {
    uint32_t type;
    uint32_t flags;
    int64_t fd;
    uint32_t mapoffset;
    uint32_t maxsize;
    void* data;
    spa_chunk* chunk;
};
struct spa_buffer {
    uint32_t n_metas;
    uint32_t n_datas;
    void* metas;
    spa_data* datas;
};
struct pw_buffer {
    spa_buffer* buffer;
    void* user_data;
    uint64_t size;
    uint64_t requested;
    uint64_t time;
};
struct pw_stream_events {
    uint32_t version;
    void (*destroy)(void*);
    void (*state_changed)(void*, int old, int state, const char* error);
    void (*control_info)(void*, uint32_t, const void*);
    void (*io_changed)(void*, uint32_t, void*, uint32_t);
    void (*param_changed)(void*, uint32_t id, const void* param);
    void (*add_buffer)(void*, pw_buffer*);
    void (*remove_buffer)(void*, pw_buffer*);
    void (*process)(void*);
    void (*drained)(void*);
    void (*command)(void*, const void*);
    void (*trigger_done)(void*);
};
// struct spa_hook: a list link, the callbacks, removed and priv: six
// pointers. Room to spare.
struct spa_hook {
    void* opaque[12];
};
constexpr uint32_t kStreamEventsVersion = 2;
constexpr int kDirectionInput = 0;
constexpr uint32_t kFlagAutoconnect = 1u << 0;
constexpr uint32_t kFlagMapBuffers = 1u << 2;
constexpr int kStreamStateError = -1;
constexpr int kStreamStateUnconnected = 0;

struct Pipewire {
    void* lib = nullptr;
    void (*init)(int*, char***);
    void* (*thread_loop_new)(const char*, const void*);
    void* (*thread_loop_get_loop)(void*);
    int (*thread_loop_start)(void*);
    void (*thread_loop_stop)(void*);
    void (*thread_loop_lock)(void*);
    void (*thread_loop_unlock)(void*);
    void (*thread_loop_destroy)(void*);
    void* (*context_new)(void*, void*, size_t);
    void (*context_destroy)(void*);
    void* (*context_connect_fd)(void*, int, void*, size_t);
    int (*core_disconnect)(void*);
    void* (*properties_new)(const char*, ...);
    void* (*stream_new)(void*, const char*, void*);
    void (*stream_add_listener)(void*, spa_hook*, const pw_stream_events*, void*);
    int (*stream_connect)(void*, int, uint32_t, uint32_t, const void**, uint32_t);
    int (*stream_disconnect)(void*);
    void (*stream_destroy)(void*);
    pw_buffer* (*stream_dequeue_buffer)(void*);
    int (*stream_queue_buffer)(void*, pw_buffer*);
};

template <typename F>
bool Sym(void* lib, const char* name, F* out, std::string* why) {
    *out = reinterpret_cast<F>(dlsym(lib, name));
    if (*out == nullptr) {
        *why = std::string("no ") + name + " in it";
        return false;
    }
    return true;
}

// Loaded once for the process, never unloaded (a thread of theirs may
// outlive a producer).
std::mutex g_load_mu;

bool LoadDbus(Dbus* d, std::string* why) {
    std::lock_guard<std::mutex> guard(g_load_mu);
    if (d->lib != nullptr) return true;
    void* lib = dlopen("libdbus-1.so.3", RTLD_NOW | RTLD_LOCAL);
    if (lib == nullptr) {
        *why = "libdbus-1.so.3 is not installed";
        return false;
    }
#define S(field, name) if (!Sym(lib, name, &d->field, why)) { dlclose(lib); return false; }
    S(threads_init_default, "dbus_threads_init_default")
    S(error_init, "dbus_error_init")
    S(error_is_set, "dbus_error_is_set")
    S(error_free, "dbus_error_free")
    S(bus_get_private, "dbus_bus_get_private")
    S(bus_get_unique_name, "dbus_bus_get_unique_name")
    S(bus_add_match, "dbus_bus_add_match")
    S(connection_set_exit_on_disconnect, "dbus_connection_set_exit_on_disconnect")
    S(connection_send_with_reply_and_block, "dbus_connection_send_with_reply_and_block")
    S(connection_read_write, "dbus_connection_read_write")
    S(connection_pop_message, "dbus_connection_pop_message")
    S(connection_close, "dbus_connection_close")
    S(connection_unref, "dbus_connection_unref")
    S(message_new_method_call, "dbus_message_new_method_call")
    S(message_unref, "dbus_message_unref")
    S(message_is_signal, "dbus_message_is_signal")
    S(message_get_path, "dbus_message_get_path")
    S(message_iter_init_append, "dbus_message_iter_init_append")
    S(message_iter_append_basic, "dbus_message_iter_append_basic")
    S(message_iter_open_container, "dbus_message_iter_open_container")
    S(message_iter_close_container, "dbus_message_iter_close_container")
    S(message_iter_init, "dbus_message_iter_init")
    S(message_iter_get_arg_type, "dbus_message_iter_get_arg_type")
    S(message_iter_get_basic, "dbus_message_iter_get_basic")
    S(message_iter_recurse, "dbus_message_iter_recurse")
    S(message_iter_next, "dbus_message_iter_next")
#undef S
    d->threads_init_default();
    d->lib = lib;
    return true;
}

bool LoadPipewire(Pipewire* p, std::string* why) {
    std::lock_guard<std::mutex> guard(g_load_mu);
    if (p->lib != nullptr) return true;
    void* lib = dlopen("libpipewire-0.3.so.0", RTLD_NOW | RTLD_LOCAL);
    if (lib == nullptr) {
        *why = "libpipewire-0.3.so.0 is not installed";
        return false;
    }
#define S(field, name) if (!Sym(lib, name, &p->field, why)) { dlclose(lib); return false; }
    S(init, "pw_init")
    S(thread_loop_new, "pw_thread_loop_new")
    S(thread_loop_get_loop, "pw_thread_loop_get_loop")
    S(thread_loop_start, "pw_thread_loop_start")
    S(thread_loop_stop, "pw_thread_loop_stop")
    S(thread_loop_lock, "pw_thread_loop_lock")
    S(thread_loop_unlock, "pw_thread_loop_unlock")
    S(thread_loop_destroy, "pw_thread_loop_destroy")
    S(context_new, "pw_context_new")
    S(context_destroy, "pw_context_destroy")
    S(context_connect_fd, "pw_context_connect_fd")
    S(core_disconnect, "pw_core_disconnect")
    S(properties_new, "pw_properties_new")
    S(stream_new, "pw_stream_new")
    S(stream_add_listener, "pw_stream_add_listener")
    S(stream_connect, "pw_stream_connect")
    S(stream_disconnect, "pw_stream_disconnect")
    S(stream_destroy, "pw_stream_destroy")
    S(stream_dequeue_buffer, "pw_stream_dequeue_buffer")
    S(stream_queue_buffer, "pw_stream_queue_buffer")
#undef S
    p->init(nullptr, nullptr);
    p->lib = lib;
    return true;
}

Dbus& D() {
    static Dbus* d = new Dbus;
    return *d;
}
Pipewire& P() {
    static Pipewire* p = new Pipewire;
    return *p;
}

constexpr const char* kPortal = "org.freedesktop.portal.Desktop";
constexpr const char* kPortalPath = "/org/freedesktop/portal/desktop";
constexpr const char* kScreenCast = "org.freedesktop.portal.ScreenCast";
constexpr int kCallTimeoutMs = 25000;
// SelectSources' types: a monitor or a window.
constexpr uint32_t kSourceMonitor = 1;
constexpr uint32_t kSourceWindow = 2;

std::atomic<uint32_t> g_token{0};

// One a{sv} entry of a string, a uint32 or a boolean.
struct Opt {
    const char* key;
    int type;
    const char* s;
    uint32_t u;
};

void AppendOptions(DBusIter* it, const std::vector<Opt>& opts) {
    Dbus& d = D();
    DBusIter dict;
    d.message_iter_open_container(it, kTypeArray, "{sv}", &dict);
    for (const Opt& o : opts) {
        DBusIter entry, var;
        d.message_iter_open_container(&dict, kTypeDictEntry, nullptr, &entry);
        d.message_iter_append_basic(&entry, kTypeString, &o.key);
        char sig[2] = {static_cast<char>(o.type), 0};
        d.message_iter_open_container(&entry, kTypeVariant, sig, &var);
        if (o.type == kTypeString) {
            d.message_iter_append_basic(&var, kTypeString, &o.s);
        } else {
            uint32_t v = o.u;
            d.message_iter_append_basic(&var, o.type, &v);
        }
        d.message_iter_close_container(&entry, &var);
        d.message_iter_close_container(&dict, &entry);
    }
    d.message_iter_close_container(it, &dict);
}

class PortalScreen : public ScreenProducer {
 public:
    explicit PortalScreen(std::string parent_window) : parent_window_(std::move(parent_window)) {}
    ~PortalScreen() override { Stop(); }

    bool Start(ScreenSink* sink, std::string* why) override {
        if (!LoadDbus(&D(), why) || !LoadPipewire(&P(), why)) return false;
        Dbus& d = D();
        DBusError err;
        d.error_init(&err);
        conn_ = d.bus_get_private(kBusSession, &err);
        if (conn_ == nullptr) {
            *why = std::string("no session bus: ") +
                   (d.error_is_set(&err) && err.message ? err.message : "unknown");
            d.error_free(&err);
            return false;
        }
        d.connection_set_exit_on_disconnect(conn_, 0);
        sink_ = sink;
        stop_ = false;
        thread_ = std::thread([this] { Run(); });
        return true;
    }

    void Stop() override {
        stop_ = true;
        if (thread_.joinable()) thread_.join();
        Dbus& d = D();
        if (conn_ != nullptr) {
            d.connection_close(conn_);
            d.connection_unref(conn_);
            conn_ = nullptr;
        }
    }

 private:
    // ---- the portal, on this producer's thread -----------------------------

    void Run() {
        std::string why;
        if (Negotiate(&why) && OpenStream(&why)) {
            Watch(&why);
        }
        CloseStream();
        CloseSession();
        if (!stop_) sink_->OnScreenEnded(why.empty() ? "the screen share ended" : why);
    }

    // A method call on the portal; the reply or null with `why`.
    DBusMessage* Call(DBusMessage* m, std::string* why) {
        Dbus& d = D();
        DBusError err;
        d.error_init(&err);
        DBusMessage* reply = d.connection_send_with_reply_and_block(conn_, m, kCallTimeoutMs, &err);
        d.message_unref(m);
        if (reply == nullptr) {
            *why = std::string("the screen portal said: ") +
                   (d.error_is_set(&err) && err.message ? err.message : "no reply");
            d.error_free(&err);
        }
        return reply;
    }

    std::string NewToken() { return "tacky" + std::to_string(++g_token); }

    void Match(const std::string& rule) {
        Dbus& d = D();
        DBusError err;
        d.error_init(&err);
        d.bus_add_match(conn_, rule.c_str(), &err);
        d.error_free(&err);
    }

    void MatchResponse(const std::string& path) {
        Match("type='signal',interface='org.freedesktop.portal.Request',member='Response',path='" +
              path + "'");
    }

    // A request's Response(u response, a{sv} results): its results, or
    // false with `why` (refused, cancelled, stopped).
    bool AwaitResponse(const std::string& path, DBusMessage** results, std::string* why) {
        Dbus& d = D();
        while (!stop_) {
            d.connection_read_write(conn_, 200);
            DBusMessage* m;
            while ((m = d.connection_pop_message(conn_)) != nullptr) {
                const char* mp = d.message_get_path(m);
                if (!d.message_is_signal(m, "org.freedesktop.portal.Request", "Response") ||
                    mp == nullptr || path != mp) {
                    d.message_unref(m);
                    continue;
                }
                DBusIter it;
                uint32_t code = 2;
                if (d.message_iter_init(m, &it) && d.message_iter_get_arg_type(&it) == kTypeUint32) {
                    d.message_iter_get_basic(&it, &code);
                }
                if (code != 0) {
                    *why = code == 1 ? "the screen share was cancelled"
                                     : "the screen portal refused the screen share";
                    d.message_unref(m);
                    return false;
                }
                *results = m;
                return true;
            }
        }
        return false;
    }

    // In a Response's results (a{sv}, its second argument): the entry `key`,
    // `it` left on its variant's value.
    bool FindResult(DBusMessage* m, const char* key, DBusIter* value) {
        Dbus& d = D();
        DBusIter it, dict;
        if (!d.message_iter_init(m, &it) || !d.message_iter_next(&it) ||
            d.message_iter_get_arg_type(&it) != kTypeArray) {
            return false;
        }
        d.message_iter_recurse(&it, &dict);
        while (d.message_iter_get_arg_type(&dict) == kTypeDictEntry) {
            DBusIter entry, var;
            d.message_iter_recurse(&dict, &entry);
            const char* k = nullptr;
            if (d.message_iter_get_arg_type(&entry) == kTypeString) {
                d.message_iter_get_basic(&entry, &k);
            }
            if (k != nullptr && strcmp(k, key) == 0 && d.message_iter_next(&entry) &&
                d.message_iter_get_arg_type(&entry) == kTypeVariant) {
                d.message_iter_recurse(&entry, &var);
                *value = var;
                return true;
            }
            d.message_iter_next(&dict);
        }
        return false;
    }

    // One ScreenCast request: `method` with an object path first (the
    // session, or none for CreateSession), its options, and a handle_token
    // whose Response is awaited.
    bool Request(const char* method, std::vector<Opt> opts, bool parent_window,
                 DBusMessage** results, std::string* why) {
        Dbus& d = D();
        std::string token = NewToken();
        std::string expect = PortalRequestPath(d.bus_get_unique_name(conn_), token);
        MatchResponse(expect);
        DBusMessage* m = d.message_new_method_call(kPortal, kPortalPath, kScreenCast, method);
        DBusIter it;
        d.message_iter_init_append(m, &it);
        if (!session_.empty()) {
            const char* s = session_.c_str();
            d.message_iter_append_basic(&it, kTypeObjectPath, &s);
        }
        if (parent_window) {
            // The window the picker is modal to and placed over; "" leaves
            // it on its own (GNOME then logs "Failed to associate portal
            // window with parent window").
            const char* parent = parent_window_.c_str();
            d.message_iter_append_basic(&it, kTypeString, &parent);
        }
        opts.push_back({"handle_token", kTypeString, token.c_str(), 0});
        AppendOptions(&it, opts);
        DBusMessage* reply = Call(m, why);
        if (reply == nullptr) return false;
        // An older portal names the request itself.
        std::string path = expect;
        DBusIter r;
        if (d.message_iter_init(reply, &r) && d.message_iter_get_arg_type(&r) == kTypeObjectPath) {
            const char* p = nullptr;
            d.message_iter_get_basic(&r, &p);
            if (p != nullptr && expect != p) {
                path = p;
                MatchResponse(path);
            }
        }
        d.message_unref(reply);
        return AwaitResponse(path, results, why);
    }

    bool Negotiate(std::string* why) {
        Dbus& d = D();
        DBusMessage* res = nullptr;
        std::string stoken = NewToken();
        if (!Request("CreateSession", {{"session_handle_token", kTypeString, stoken.c_str(), 0}},
                     false, &res, why)) {
            return false;
        }
        DBusIter v;
        const char* handle = nullptr;
        if (FindResult(res, "session_handle", &v) &&
            (d.message_iter_get_arg_type(&v) == kTypeString ||
             d.message_iter_get_arg_type(&v) == kTypeObjectPath)) {
            d.message_iter_get_basic(&v, &handle);
        }
        if (handle != nullptr) session_ = handle;
        d.message_unref(res);
        if (session_.empty()) {
            *why = "the screen portal gave no session";
            return false;
        }
        Match("type='signal',interface='org.freedesktop.portal.Session',member='Closed',path='" +
              session_ + "'");
        if (!Request("SelectSources",
                     {{"types", kTypeUint32, nullptr, kSourceMonitor | kSourceWindow},
                      {"multiple", kTypeBoolean, nullptr, 0}},
                     false, &res, why)) {
            return false;
        }
        d.message_unref(res);
        // Where the user picks.
        if (!Request("Start", {}, true, &res, why)) return false;
        // streams: a(ua{sv}), the first one's PipeWire node.
        bool found = false;
        if (FindResult(res, "streams", &v) && d.message_iter_get_arg_type(&v) == kTypeArray) {
            DBusIter arr, st;
            d.message_iter_recurse(&v, &arr);
            if (d.message_iter_get_arg_type(&arr) == kTypeStruct) {
                d.message_iter_recurse(&arr, &st);
                if (d.message_iter_get_arg_type(&st) == kTypeUint32) {
                    d.message_iter_get_basic(&st, &node_);
                    found = true;
                }
            }
        }
        d.message_unref(res);
        if (!found) {
            *why = "the screen portal gave no stream";
            return false;
        }
        DBusMessage* m = d.message_new_method_call(kPortal, kPortalPath, kScreenCast,
                                                   "OpenPipeWireRemote");
        DBusIter it;
        d.message_iter_init_append(m, &it);
        const char* s = session_.c_str();
        d.message_iter_append_basic(&it, kTypeObjectPath, &s);
        AppendOptions(&it, {});
        DBusMessage* reply = Call(m, why);
        if (reply == nullptr) return false;
        DBusIter r;
        if (d.message_iter_init(reply, &r) && d.message_iter_get_arg_type(&r) == kTypeUnixFd) {
            d.message_iter_get_basic(&r, &fd_);   // a dup, ours to close
        }
        d.message_unref(reply);
        if (fd_ < 0) {
            *why = "the screen portal gave no PipeWire connection";
            return false;
        }
        return true;
    }

    void CloseSession() {
        if (session_.empty()) return;
        Dbus& d = D();
        DBusMessage* m = d.message_new_method_call(kPortal, session_.c_str(),
                                                   "org.freedesktop.portal.Session", "Close");
        std::string ignored;
        DBusMessage* reply = Call(m, &ignored);
        if (reply != nullptr) d.message_unref(reply);
        session_.clear();
    }

    // Until stopped, the session closed or the stream gone.
    void Watch(std::string* why) {
        Dbus& d = D();
        while (!stop_) {
            if (ended_) {
                std::lock_guard<std::mutex> guard(why_mu_);
                *why = stream_why_;
                return;
            }
            d.connection_read_write(conn_, 200);
            DBusMessage* m;
            while ((m = d.connection_pop_message(conn_)) != nullptr) {
                bool closed = d.message_is_signal(m, "org.freedesktop.portal.Session", "Closed");
                d.message_unref(m);
                if (closed) {
                    session_.clear();
                    *why = "the screen share was stopped";
                    return;
                }
            }
        }
    }

    // ---- PipeWire ----------------------------------------------------------

    bool OpenStream(std::string* why) {
        Pipewire& p = P();
        loop_ = p.thread_loop_new("tacky-screen", nullptr);
        if (loop_ == nullptr) {
            *why = "PipeWire: no thread loop";
            close(fd_);
            fd_ = -1;
            return false;
        }
        p.thread_loop_lock(loop_);
        context_ = p.context_new(p.thread_loop_get_loop(loop_), nullptr, 0);
        if (context_ != nullptr) core_ = p.context_connect_fd(context_, fd_, nullptr, 0);
        fd_ = -1;   // the core's now, or closed by a failed connect
        if (core_ == nullptr) {
            p.thread_loop_unlock(loop_);
            *why = "PipeWire: no connection to the portal's remote";
            return false;
        }
        void* props = p.properties_new("media.type", "Video", "media.category", "Capture",
                                       "media.role", "Screen", nullptr);
        stream_ = p.stream_new(core_, "tacky-screen", props);
        if (stream_ == nullptr) {
            p.thread_loop_unlock(loop_);
            *why = "PipeWire: no stream";
            return false;
        }
        events_ = {};
        events_.version = kStreamEventsVersion;
        events_.state_changed = &PortalScreen::OnState;
        events_.param_changed = &PortalScreen::OnParam;
        events_.process = &PortalScreen::OnProcess;
        hook_ = {};
        p.stream_add_listener(stream_, &hook_, &events_, this);
        std::vector<uint32_t> fmt = spa::VideoEnumFormat();
        const void* params[1] = {fmt.data()};
        int rc = p.stream_connect(stream_, kDirectionInput, node_, kFlagAutoconnect | kFlagMapBuffers,
                                  params, 1);
        if (rc < 0 || p.thread_loop_start(loop_) < 0) {
            p.thread_loop_unlock(loop_);
            *why = "PipeWire: the stream would not connect to node " + std::to_string(node_);
            return false;
        }
        p.thread_loop_unlock(loop_);
        RTC_LOG(LS_INFO) << "tacky: screen from PipeWire node " << node_;
        return true;
    }

    void CloseStream() {
        Pipewire& p = P();
        if (fd_ >= 0) {
            close(fd_);
            fd_ = -1;
        }
        if (loop_ == nullptr) return;
        p.thread_loop_stop(loop_);
        if (stream_ != nullptr) {
            p.stream_disconnect(stream_);
            p.stream_destroy(stream_);
            stream_ = nullptr;
        }
        if (core_ != nullptr) {
            p.core_disconnect(core_);
            core_ = nullptr;
        }
        if (context_ != nullptr) {
            p.context_destroy(context_);
            context_ = nullptr;
        }
        p.thread_loop_destroy(loop_);
        loop_ = nullptr;
    }

    void End(const std::string& why) {
        {
            std::lock_guard<std::mutex> guard(why_mu_);
            if (ended_) return;
            stream_why_ = why;
        }
        ended_ = true;
    }

    // PipeWire's thread from here on.
    static void OnState(void* data, int, int state, const char* error) {
        auto* self = static_cast<PortalScreen*>(data);
        if (state == kStreamStateError) {
            self->End(std::string("PipeWire: ") + (error ? error : "the stream failed"));
        } else if (state == kStreamStateUnconnected) {
            self->End("the screen share was stopped");
        }
    }

    static void OnParam(void* data, uint32_t id, const void* param) {
        auto* self = static_cast<PortalScreen*>(data);
        if (id != spa::kParamFormat || param == nullptr) return;
        uint32_t format = 0, w = 0, h = 0;
        if (!spa::ParseVideoFormat(param, 1 << 16, &format, &w, &h)) return;
        self->format_ = format;
        self->width_ = static_cast<int>(w);
        self->height_ = static_cast<int>(h);
        RTC_LOG(LS_INFO) << "tacky: screen frames " << w << "x" << h << " format " << format;
    }

    static void OnProcess(void* data) {
        auto* self = static_cast<PortalScreen*>(data);
        Pipewire& p = P();
        pw_buffer* b = p.stream_dequeue_buffer(self->stream_);
        if (b == nullptr) return;
        self->Convert(b);
        p.stream_queue_buffer(self->stream_, b);
    }

    void Convert(pw_buffer* b) {
        if (b->buffer == nullptr || b->buffer->n_datas < 1) return;
        spa_data& d = b->buffer->datas[0];
        // A buffer PipeWire did not map (DmaBuf, which is not asked for).
        if (d.data == nullptr || d.chunk == nullptr) return;
        size_t off = 0;
        int stride = 0;
        if (!spa::FrameInBuffer(d.maxsize, d.chunk->offset, d.chunk->size, d.chunk->stride,
                                width_, height_, &off, &stride)) {
            return;
        }
        const uint8_t* src = static_cast<const uint8_t*>(d.data) + off;
        scoped_refptr<I420Buffer> i420 = I420Buffer::Create(width_, height_);
        int rc;
        // libyuv's ARGB is B,G,R,A in memory (BGRx/BGRA); its ABGR R,G,B,A.
        if (format_ == spa::kVideoBGRx || format_ == spa::kVideoBGRA) {
            rc = libyuv::ARGBToI420(src, stride, i420->MutableDataY(), i420->StrideY(),
                                    i420->MutableDataU(), i420->StrideU(), i420->MutableDataV(),
                                    i420->StrideV(), width_, height_);
        } else if (format_ == spa::kVideoRGBx || format_ == spa::kVideoRGBA) {
            rc = libyuv::ABGRToI420(src, stride, i420->MutableDataY(), i420->StrideY(),
                                    i420->MutableDataU(), i420->StrideU(), i420->MutableDataV(),
                                    i420->StrideV(), width_, height_);
        } else {
            return;
        }
        if (rc != 0) return;
        sink_->OnScreenFrame(VideoFrame::Builder()
                                 .set_video_frame_buffer(i420)
                                 .set_timestamp_us(TimeMicros())
                                 .build());
    }

    ScreenSink* sink_ = nullptr;
    DBusConnection* conn_ = nullptr;
    std::thread thread_;
    std::atomic<bool> stop_{false};
    std::atomic<bool> ended_{false};
    std::mutex why_mu_;
    std::string stream_why_;
    std::string session_;
    const std::string parent_window_;
    uint32_t node_ = 0;
    int fd_ = -1;
    void* loop_ = nullptr;
    void* context_ = nullptr;
    void* core_ = nullptr;
    void* stream_ = nullptr;
    pw_stream_events events_{};
    spa_hook hook_{};
    std::atomic<uint32_t> format_{0};
    std::atomic<int> width_{0}, height_{0};
};

}  // namespace

std::unique_ptr<ScreenProducer> CreatePortalScreen(const std::string& parent_window, std::string*) {
    return std::make_unique<PortalScreen>(parent_window);
}

bool ScreenCompiled() { return true; }

}  // namespace tackywebrtc

#else  // not desktop Linux

namespace tackywebrtc {

std::unique_ptr<ScreenProducer> CreatePortalScreen(const std::string&, std::string* why) {
    *why = "screen capture is not available on this platform";
    return nullptr;
}

bool ScreenCompiled() { return false; }

}  // namespace tackywebrtc

#endif
