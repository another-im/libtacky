// libwebrtc's log to the host's on_log (tacky_media_config). The frame stream
// writer (framestream/) logs into it too. Process-wide, as libwebrtc's log
// is: the last tacky_media_open with an on_log owns the sink, and closing that
// backend hands it to the newest other backend opened with an on_log (at the
// level set), or silences it when there is none. tacky_media_set_log_level on
// a backend opened with an on_log takes the sink over.
#include "backend.h"

#include <algorithm>
#include <mutex>
#include <string>
#include <vector>

#include "rtc_base/logging.h"

extern "C" {
#include "framestream.h"
}

namespace tackywebrtc {
namespace {
using namespace webrtc;

// libwebrtc's info is its engine's chatter (every device module query, each
// candidate, each codec), not a host's info: debug, as its verbose is.
tacky_media_log_level LevelOf(LoggingSeverity severity) {
    switch (severity) {
        case LS_VERBOSE:
        case LS_INFO: return TACKY_MEDIA_LOG_DEBUG;
        case LS_WARNING: return TACKY_MEDIA_LOG_WARNING;
        case LS_ERROR: return TACKY_MEDIA_LOG_ERROR;
        case LS_NONE: return TACKY_MEDIA_LOG_NONE;
    }
    return TACKY_MEDIA_LOG_DEBUG;
}

// The least severe of libwebrtc's lines a host at `level` is given, as
// LevelOf maps them: at info only its warnings and errors (its info is our
// debug), at debug its info, at verbose everything. Fatal is its error.
LoggingSeverity SeverityOf(tacky_media_log_level level) {
    switch (level) {
        case TACKY_MEDIA_LOG_NONE: return LS_NONE;
        case TACKY_MEDIA_LOG_FATAL:
        case TACKY_MEDIA_LOG_ERROR: return LS_ERROR;
        case TACKY_MEDIA_LOG_WARNING:
        case TACKY_MEDIA_LOG_INFO: return LS_WARNING;
        case TACKY_MEDIA_LOG_DEBUG: return LS_INFO;
        case TACKY_MEDIA_LOG_VERBOSE: return LS_VERBOSE;
    }
    return LS_NONE;
}

// libwebrtc calls OnLogMessage with its logging lock held, so mu_ is never
// held across a call into libwebrtc's logging (AddLogToStream takes that
// lock): only the host's function and its argument are under it, which is
// also what makes LogClose wait for a line in progress.
class HostLogSink : public LogSink {
 public:
    void Set(tacky_media_log_fn fn, void* user) {
        std::lock_guard<std::mutex> guard(mu_);
        fn_ = fn;
        user_ = user;
    }

    void OnLogMessage(const std::string& message) override { Relay(message, LS_INFO); }

    void OnLogMessage(const std::string& message, LoggingSeverity severity) override {
        Relay(message, severity);
    }

    void OnLogMessage(const std::string& message, LoggingSeverity severity,
                      const char* tag) override {
        Relay(tag != nullptr ? std::string(tag) + ": " + message : message, severity);
    }

 private:
    void Relay(const std::string& message, LoggingSeverity severity) {
        // One line, no newline (tacky_media.h).
        std::string text = "webrtc: " + Redact(message);
        while (!text.empty() && (text.back() == '\n' || text.back() == '\r')) text.pop_back();
        std::lock_guard<std::mutex> guard(mu_);
        if (fn_ != nullptr) fn_(user_, LevelOf(severity), text.c_str());
    }

    std::mutex mu_;
    tacky_media_log_fn fn_ = nullptr;
    void* user_ = nullptr;
};

// Never destroyed (webrtc_backend.cc's E()): libwebrtc's threads log until
// the process is gone.
HostLogSink* Sink() {
    static HostLogSink* sink = new HostLogSink;
    return sink;
}

// Under g_ops, as are all three entry points below.
const tacky_media_backend* g_owner = nullptr;
tacky_media_log_level g_level = TACKY_MEDIA_LOG_NONE;
bool g_attached = false;

// Every open backend that gave an on_log, oldest first: the heirs of the sink.
struct SinkOf {
    const tacky_media_backend* backend;
    tacky_media_log_fn fn;
    void* user;
};
std::vector<SinkOf>& Sinks() {
    static std::vector<SinkOf>* sinks = new std::vector<SinkOf>;
    return *sinks;
}

// The frame stream writer logs through its own hook; its levels are ours.
void TfsToWebrtcLog(tfsLogLevel level, const char* message) {
    LoggingSeverity sev;
    switch (static_cast<tacky_media_log_level>(level)) {
        case TACKY_MEDIA_LOG_FATAL:
        case TACKY_MEDIA_LOG_ERROR: sev = LS_ERROR; break;
        case TACKY_MEDIA_LOG_WARNING: sev = LS_WARNING; break;
        case TACKY_MEDIA_LOG_VERBOSE: sev = LS_VERBOSE; break;
        default: sev = LS_INFO; break;
    }
    RTC_LOG_V(sev) << "framestream: " << (message ? message : "");
}

// Never stderr, which a library has no business writing to: libwebrtc's
// default debug output goes, and only the sink is left.
void Apply() {
    LoggingSeverity severity = g_owner != nullptr ? SeverityOf(g_level) : LS_NONE;
    LogMessage::LogToDebug(LS_NONE);
    LogMessage::SetLogToStderr(false);
    if (g_attached) LogMessage::RemoveLogToStream(Sink());
    g_attached = severity != LS_NONE;
    if (g_attached) LogMessage::AddLogToStream(Sink(), severity);
    tfsInitLogger(g_attached ? static_cast<tfsLogLevel>(g_level) : TFS_LOG_NONE,
                  TfsToWebrtcLog);
}

}  // namespace

// The line with its secrets out of sight (src/common.c's ar_redact): at
// info libwebrtc logs the ICE ufrag and pwd it sets, and an ICE server's
// URL with its TURN credentials.
std::string Redact(const std::string& message) {
    std::string out(message.size() + 1, '\0');
    size_t n = ar_redact(message.c_str(), &out[0], out.size());
    if (n >= out.size()) {
        out.assign(n + 1, '\0');
        ar_redact(message.c_str(), &out[0], out.size());
    }
    out.resize(n);
    return out;
}

void LogOpen(const tacky_media_backend* owner, tacky_media_log_fn fn, void* user,
             tacky_media_log_level level) {
    if (fn != nullptr) {
        Sinks().push_back({owner, fn, user});
        g_owner = owner;
        g_level = level;
        Sink()->Set(fn, user);
    }
    Apply();
}

void LogSetLevel(const tacky_media_backend* owner, tacky_media_log_level level) {
    if (owner != g_owner) {
        auto& sinks = Sinks();
        auto it = std::find_if(sinks.begin(), sinks.end(),
                               [owner](const SinkOf& s) { return s.backend == owner; });
        if (it == sinks.end()) return;
        g_owner = owner;
        Sink()->Set(it->fn, it->user);
    }
    g_level = level;
    Apply();
}

void LogClose(const tacky_media_backend* owner) {
    auto& sinks = Sinks();
    sinks.erase(std::remove_if(sinks.begin(), sinks.end(),
                               [owner](const SinkOf& s) { return s.backend == owner; }),
                sinks.end());
    if (owner != g_owner) return;
    if (!sinks.empty()) {
        g_owner = sinks.back().backend;
        Sink()->Set(sinks.back().fn, sinks.back().user);
        Apply();
        return;
    }
    g_owner = nullptr;
    g_level = TACKY_MEDIA_LOG_NONE;
    Apply();
    Sink()->Set(nullptr, nullptr);
}

}  // namespace tackywebrtc
